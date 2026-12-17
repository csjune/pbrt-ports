; lib/integrators/path.ll -- Unbiased Spectral Path Tracing Integrator
; Matches pbrt-v4 PathIntegrator: 4-wavelength hero spectral transport,
; NEE with PowerHeuristic MIS, LightBVH/Power/Uniform light sampling,
; exact etaScale Russian Roulette, and 16x16 tile ParallelFor2D.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtRNG = type { i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32
}
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter
}
%struct.PbrtCamera = type {
  i32, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32
}
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32
}
%struct.PbrtLightSampler = type {
  i32, i32, ptr, %struct.PiecewiseConstant1D,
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
  ptr, i32, i32, ptr
}
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float]
}
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f ; shading dndu, dndv
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.TrowbridgeReitz = type { float, float }
%struct.PbrtPreparedBSDF = type {
  i32, i32, float, float,
  %struct.Frame, %struct.Vec3f,
  %struct.TrowbridgeReitz, %struct.TrowbridgeReitz,
  <4 x float>, <4 x float>, <4 x float>,
  ptr
}
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PathRenderCtx = type { ptr, i32, float, %struct.PbrtCamMinDiff }
; Outlined BSSRDF step result: 0:L_out, 1:beta_sw, 2:sw_wi, 3:sw_pdf, 4:ok
%struct.PathSssOut = type { <4 x float>, <4 x float>, %struct.Vec3f, float, i32 }

declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare i64 @lml_time_now_ns()
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_render_time(float)

declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float) memory(none)
declare void @pbrt_swl_terminate_secondary_ptr(ptr captures(none))
declare i32 @pbrt_spec_is_black(<4 x float>) memory(none)
declare float @pbrt_spec_avg(<4 x float>) memory(none)

declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f) memory(read)
declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare i32 @pbrt_scene_has_interface(ptr) memory(read)
declare i32 @pbrt_shadow_occluded_ex(ptr, %struct.Vec3f, %struct.Vec3f, float, i32)

declare i32 @pbrt_mat_is_pure_delta_reg(ptr, i32, i32, i32) memory(read)
declare i32 @pbrt_dielectric_is_smooth_reg(ptr, i32) memory(read)
declare <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, float, i32, ptr)
declare %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, i32, float, i32)
declare i32 @pbrt_bssrdf_probe_sample(ptr, ptr, i32, ptr, ptr, <4 x float>, float, %struct.Vec2f, float, ptr, ptr, ptr)
declare <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f, %struct.Vec3f, float, ptr)
declare %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f, %struct.Vec2f, float)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, <4 x float>)
declare i32 @pbrt_resolve_mix_material(ptr, i32, i32, ptr, ptr)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare float @pbrt_bsdf_prepared_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare { <4 x float>, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare i1 @pbrt_specular_ray_diffs(ptr, ptr, <4 x float>, %struct.Vec3f, i32, float) memory(argmem: readwrite)
declare <4 x float> @pbrt_si_compute_uv_diffs_approx(ptr, ptr, float, ptr) memory(read)

declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32)
declare i32 @pbrt_light_sampler_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)

declare %struct.Vec2f @pbrt_filter_sample(ptr, %struct.Vec2f, ptr)
declare ptr @pbrt_film_sensor_lut(ptr)
declare %struct.Vec3f @pbrt_swl_to_lut4(ptr noalias captures(none), <4 x float>, %struct.SampledWavelengths) memory(read)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare i32 @pbrt_image_write(ptr, ptr)
declare void @lml_img_free(ptr)

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

define internal float @power_heuristic(float %f, float %g) nounwind memory(none) alwaysinline {
entry:
  %f2 = fmul contract nsz float %f, %f
  %g2 = fmul contract nsz float %g, %g
  %sum = fadd contract nsz float %f2, %g2
  %z = fcmp ole float %sum, 0.0
  %q = fdiv float %f2, %sum
  %r = select i1 %z, float 0.0, float %q
  ret float %r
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

; Fast inline pure-delta check: resolves Diffuse/DiffuseTrans/Coated/Hair/SSS/Measured -> 0,
; ThinDielectric(8) -> 1 without external call; delegates Conductor(1)/Dielectric(2)/Mix(9).
define internal i32 @path_mat_is_pure_delta_fast(ptr readonly captures(none) %mats, i32 %n_mats, i32 %mat_id, i32 %mk, i32 %do_reg) nounwind memory(read) alwaysinline {
entry:
  switch i32 %mk, label %ret0 [
    i32 1, label %chk_c
    i32 2, label %slow
    i32 8, label %ret1
    i32 9, label %slow
  ]
chk_c:
  %is_r = icmp ne i32 %do_reg, 0
  br i1 %is_r, label %ret0, label %slow
slow:
  %r = call i32 @pbrt_mat_is_pure_delta_reg(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %do_reg)
  ret i32 %r
ret1:
  ret i32 1
ret0:
  ret i32 0
}

; Per-pixel register film accumulator matching pbrt_film_add_sample bit-for-bit (Sensor RGB space, no premature sRGB/negative clamp)
define internal <4 x float> @path_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight, float %ir, float %mc) nounwind memory(read) alwaysinline {
entry:
  %sw_chk = fsub float %weight, %weight
  %w_ok = fcmp oeq float %sw_chk, 0.0
  %w_ok_e = call i1 @llvm.expect.i1(i1 %w_ok, i1 true)
  br i1 %w_ok_e, label %chk_blk, label %done
chk_blk:
  %lz = fcmp oeq <4 x float> %L, zeroinitializer
  %lzb = bitcast <4 x i1> %lz to i4
  %is_blk = icmp eq i4 %lzb, -1
  br i1 %is_blk, label %add_blk, label %eval_rgb
add_blk:
  %wa = insertelement <4 x float> zeroinitializer, float %weight, i32 3
  %acc_blk = fadd contract nsz <4 x float> %acc, %wa
  ret <4 x float> %acc_blk
eval_rgb:
  %rgb = call %struct.Vec3f @pbrt_swl_to_lut4(ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl)
  %r_raw = extractvalue %struct.Vec3f %rgb, 0
  %g_raw = extractvalue %struct.Vec3f %rgb, 1
  %b_raw = extractvalue %struct.Vec3f %rgb, 2
  %r0 = fmul contract nsz float %r_raw, %ir
  %g0 = fmul contract nsz float %g_raw, %ir
  %b0 = fmul contract nsz float %b_raw, %ir
  %sr = fsub float %r0, %r0
  %sg = fsub float %g0, %g0
  %sb = fsub float %b0, %b0
  %ok_r = fcmp oeq float %sr, 0.0
  %ok_g = fcmp oeq float %sg, 0.0
  %ok_b = fcmp oeq float %sb, 0.0
  %ok0 = and i1 %ok_r, %ok_g
  %ok = and i1 %ok0, %ok_b
  %ok_e = call i1 @llvm.expect.i1(i1 %ok, i1 true)
  br i1 %ok_e, label %accum, label %done
accum:
  %c_gb = fcmp ogt float %g0, %b0
  %gb_max = select i1 %c_gb, float %g0, float %b0
  %c_m = fcmp ogt float %r0, %gb_max
  %m = select i1 %c_m, float %r0, float %gb_max
  %gt_mc = fcmp ogt float %m, %mc
  %m_pos = fcmp ogt float %m, 0.0
  %need_sc = and i1 %gt_mc, %m_pos
  %need_sc_e = call i1 @llvm.expect.i1(i1 %need_sc, i1 false)
  br i1 %need_sc_e, label %do_scale, label %clamp_neg
do_scale:
  %sc = fdiv float %mc, %m
  %r_sc = fmul contract nsz float %r0, %sc
  %g_sc = fmul contract nsz float %g0, %sc
  %b_sc = fmul contract nsz float %b0, %sc
  br label %clamp_neg
clamp_neg:
  %r = phi float [ %r0, %accum ], [ %r_sc, %do_scale ]
  %g = phi float [ %g0, %accum ], [ %g_sc, %do_scale ]
  %b = phi float [ %b0, %accum ], [ %b_sc, %do_scale ]
  %v0 = insertelement <4 x float> poison, float %r, i32 0
  %v1 = insertelement <4 x float> %v0, float %g, i32 1
  %v2 = insertelement <4 x float> %v1, float %b, i32 2
  %v3 = insertelement <4 x float> %v2, float 1.0, i32 3
  %wvec = call <4 x float> @splat4(float %weight)
  %next = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %wvec, <4 x float> %v3, <4 x float> %acc)
  ret <4 x float> %next
done:
  ret <4 x float> %acc
}

; ============================================================================
; Outlined Cold Subsurface BSSRDF Probe Step (keeps 112B pi_si off hot stack)
; ============================================================================

define internal void @path_sss_step(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %mp_chk, i32 %mat_id, ptr noalias captures(none) %si, <4 x float> %lams, ptr noalias captures(none) %samp, i32 %has_iface, <4 x float> %L_after_nee, <4 x float> %beta_up, ptr noalias writeonly captures(none) %out) nounwind noinline cold {
entry:
  %pi_si = alloca %struct.SurfaceInteraction, align 16
  %sss_wt = alloca <4 x float>, align 16
  %sss_ru_sc = alloca <4 x float>, align 16
  %sw_pdf_a = alloca float, align 4
  %p_l_a = alloca float, align 4
  %stmax_a = alloca float, align 4

  %meshes_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %lights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %lsamp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4

  %u_p1 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_p2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %u_pres = call float @pbrt_sampler_get_1d(ptr %samp)
  %p_ok = call i32 @pbrt_bssrdf_probe_sample(ptr %bvh, ptr %mp_chk, i32 %mat_id, ptr %textures, ptr %si, <4 x float> %lams, float %u_p1, %struct.Vec2f %u_p2, float %u_pres, ptr %pi_si, ptr %sss_wt, ptr %sss_ru_sc)
  %got_pi = icmp ne i32 %p_ok, 0
  br i1 %got_pi, label %sss_eval_exit, label %ret_fail_entry

sss_eval_exit:
  %wt_raw = load <4 x float>, ptr %sss_wt, align 16
  %ru_sc_v = load <4 x float>, ptr %sss_ru_sc, align 16
  %ru_sc_avg = call float @pbrt_spec_avg(<4 x float> %ru_sc_v)
  %vru_avg = call <4 x float> @splat4(float %ru_sc_avg)
  %wt_v = fdiv <4 x float> %wt_raw, %vru_avg
  %beta_sss = fmul contract nsz <4 x float> %beta_up, %wt_v
  %pi_p_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %pi_si, i64 0, i32 0
  %pi_ns_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %pi_si, i64 0, i32 4
  %pi_p = load %struct.Vec3f, ptr %pi_p_ptr, align 4
  %pi_ns = load %struct.Vec3f, ptr %pi_ns_ptr, align 4
  %sss_etap = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 9
  %sss_eta = load float, ptr %sss_etap, align 4
  %hl0 = icmp sgt i32 %n_lights, 0
  %hl1 = icmp ne ptr %lights, null
  %has_lights = and i1 %hl0, %hl1
  br i1 %has_lights, label %sss_nee_sample, label %sss_after_nee

sss_nee_sample:
  %u_ls2 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l22 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %lid2 = call i32 @pbrt_light_sampler_sample(ptr %lsamp, %struct.Vec3f %pi_p, %struct.Vec3f %pi_ns, float %u_ls2, ptr %p_l_a)
  %p_l2 = load float, ptr %p_l_a, align 4
  %l2_ok0 = icmp sge i32 %lid2, 0
  %l2_ok1 = icmp slt i32 %lid2, %n_lights
  %pl2_ok = fcmp ogt float %p_l2, 0.0
  %l2_ok01 = and i1 %l2_ok0, %l2_ok1
  %ok_ls2 = and i1 %l2_ok01, %pl2_ok
  br i1 %ok_ls2, label %sss_nee_li, label %sss_after_nee

sss_nee_li:
  %lid2_64 = sext i32 %lid2 to i64
  %lt2 = getelementptr inbounds %struct.PbrtLight, ptr %lights, i64 %lid2_64
  %lt2_k = load i32, ptr %lt2, align 4
  %lt2_is_a = icmp eq i32 %lt2_k, 3
  br i1 %lt2_is_a, label %sss_nee_ult, label %sss_nee_go
sss_nee_ult:
  %u_lt2_a = call float @pbrt_sampler_get_1d(ptr %samp)
  br label %sss_nee_go
sss_nee_go:
  %u_lt2 = phi float [ 0.0, %sss_nee_li ], [ %u_lt2_a, %sss_nee_ult ]
  %ls2 = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt2, ptr %meshes, %struct.Vec3f %pi_p, %struct.Vec3f %pi_ns, %struct.Vec2f %u_l22, float %u_lt2, <4 x float> %lams, i32 1)
  %ls2_L = extractvalue %struct.LightLiSample %ls2, 0
  %ls2_wi = extractvalue %struct.LightLiSample %ls2, 1
  %ls2_pdf = extractvalue %struct.LightLiSample %ls2, 2
  %ls2_pl = extractvalue %struct.LightLiSample %ls2, 3
  %ls2_delta = extractvalue %struct.LightLiSample %ls2, 4
  %ls2_valid = extractvalue %struct.LightLiSample %ls2, 5
  %v2_ok = icmp ne i32 %ls2_valid, 0
  %lp2_ok = fcmp ogt float %ls2_pdf, 0.0
  %lb2 = call i32 @pbrt_spec_is_black(<4 x float> %ls2_L)
  %nlb2 = icmp eq i32 %lb2, 0
  %ls2_ok0 = and i1 %v2_ok, %lp2_ok
  %ls2_ok = and i1 %ls2_ok0, %nlb2
  br i1 %ls2_ok, label %sss_nee_sw, label %sss_after_nee

sss_nee_sw:
  %f_sw = call <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f %pi_ns, %struct.Vec3f %ls2_wi, float %sss_eta, ptr %sw_pdf_a)
  %cos_sw = call float @pbrt_vec3_abs_dot(%struct.Vec3f %ls2_wi, %struct.Vec3f %pi_ns)
  %vcos_sw = call <4 x float> @splat4(float %cos_sw)
  %fsw_cos = fmul contract nsz <4 x float> %f_sw, %vcos_sw
  %fsw_blk = call i32 @pbrt_spec_is_black(<4 x float> %fsw_cos)
  %not_fsw = icmp eq i32 %fsw_blk, 0
  br i1 %not_fsw, label %sss_nee_vis, label %sss_after_nee

sss_nee_vis:
  %sray2 = call %struct.Ray @pbrt_spawn_ray_to(ptr %pi_si, %struct.Vec3f %ls2_pl, ptr %stmax_a)
  %sro2 = extractvalue %struct.Ray %sray2, 0
  %srd2 = extractvalue %struct.Ray %sray2, 1
  %stmax2 = load float, ptr %stmax_a, align 4
  %no_if2 = icmp eq i32 %has_iface, 0
  br i1 %no_if2, label %sss_vis_fast, label %sss_vis_slow
sss_vis_fast:
  %occl2_f = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %sro2, %struct.Vec3f %srd2, float %stmax2)
  br label %sss_vis_join
sss_vis_slow:
  %occl2_s = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %sro2, %struct.Vec3f %srd2, float %stmax2, i32 %has_iface)
  br label %sss_vis_join
sss_vis_join:
  %occl2 = phi i32 [ %occl2_f, %sss_vis_fast ], [ %occl2_s, %sss_vis_slow ]
  %vis2 = icmp eq i32 %occl2, 0
  br i1 %vis2, label %sss_nee_acc, label %sss_after_nee

sss_nee_acc:
  %p_light2 = fmul contract nsz float %p_l2, %ls2_pdf
  %is_dl2 = icmp ne i32 %ls2_delta, 0
  %sw_bpdf = load float, ptr %sw_pdf_a, align 4
  %wn2_m = call float @power_heuristic(float %p_light2, float %sw_bpdf)
  %wn2 = select i1 %is_dl2, float 1.0, float %wn2_m
  %sc2 = fdiv float %wn2, %p_light2
  %vsc2 = call <4 x float> @splat4(float %sc2)
  %st0 = fmul contract nsz <4 x float> %beta_sss, %fsw_cos
  %st1 = fmul contract nsz <4 x float> %st0, %ls2_L
  %st2 = fmul contract nsz <4 x float> %st1, %vsc2
  %L_sss_add = fadd contract nsz <4 x float> %L_after_nee, %st2
  br label %sss_after_nee

sss_after_nee:
  %L_after_sss_nee = phi <4 x float> [ %L_after_nee, %sss_eval_exit ], [ %L_after_nee, %sss_nee_sample ], [ %L_after_nee, %sss_nee_go ], [ %L_after_nee, %sss_nee_sw ], [ %L_after_nee, %sss_vis_join ], [ %L_sss_add, %sss_nee_acc ]
  %u_sw = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %sw_s = call %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f %pi_ns, %struct.Vec2f %u_sw, float %sss_eta)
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
  %cos_swi = call float @pbrt_vec3_abs_dot(%struct.Vec3f %sw_wi, %struct.Vec3f %pi_ns)
  %fac_sw = fdiv float %cos_swi, %sw_pdf
  %vfac_sw = call <4 x float> @splat4(float %fac_sw)
  %bsw0 = fmul contract nsz <4 x float> %beta_sss, %sw_f
  %beta_sw = fmul contract nsz <4 x float> %bsw0, %vfac_sw
  ; Copy pi_si into caller's %si so next_bounce always spawns from %si
  %si_sz_p = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %si_sz = ptrtoint ptr %si_sz_p to i64
  call void @llvm.memcpy.p0.p0.i64(ptr align 16 %si, ptr align 16 %pi_si, i64 %si_sz, i1 false)
  %o0 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 0
  %o1 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 1
  %o2 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 2
  %o3 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 3
  %o4 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 4
  store <4 x float> %L_after_sss_nee, ptr %o0, align 16
  store <4 x float> %beta_sw, ptr %o1, align 16
  store %struct.Vec3f %sw_wi, ptr %o2, align 4
  store float %sw_pdf, ptr %o3, align 4
  store i32 1, ptr %o4, align 4
  ret void

ret_fail_entry:
  %oe0 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 0
  %oe4 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 4
  store <4 x float> %L_after_nee, ptr %oe0, align 16
  store i32 0, ptr %oe4, align 4
  ret void

ret_fail_sss:
  %os0 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 0
  %os4 = getelementptr inbounds %struct.PathSssOut, ptr %out, i64 0, i32 4
  store <4 x float> %L_after_sss_nee, ptr %os0, align 16
  store i32 0, ptr %os4, align 4
  ret void
}

; ============================================================================
; Path Radiance Estimator: @pbrt_path_li (+ internal @path_li_ex with precomputed has_iface)
; ============================================================================

define internal <4 x float> @path_li_ex(ptr noalias readonly captures(none) %sc, %struct.Ray %ray0, ptr noalias captures(none) %swl_p, ptr noalias captures(none) %samp, i32 %has_iface, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, float %diff_scale, ptr readonly captures(none) %cam_md) nounwind {
entry:
  %ray_diff = alloca %struct.PbrtRayDiff, align 4
  %si = alloca %struct.SurfaceInteraction, align 16
  %prep_bsdf = alloca %struct.PbrtPreparedBSDF, align 16
  %sss_out = alloca %struct.PathSssOut, align 16
  %p_l_a = alloca float, align 4
  %stmax_a = alloca float, align 4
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
  %no_if = icmp eq i32 %has_iface, 0
  %one4 = call <4 x float> @splat4(float 1.0)
  %scene_tex = icmp ne ptr %textures, null
  %enable_diffs = and i1 %has_diffs_cfg, %scene_tex
  br label %bounce_loop

bounce_loop:
  %live_diff = phi i1 [ %enable_diffs, %entry ], [ %live_diff, %iface_pass ], [ %keep_diff, %diff_next ]
  %depth = phi i32 [ 0, %entry ], [ %depth_next, %diff_next ], [ %depth, %iface_pass ]
  %null_cnt = phi i32 [ 0, %entry ], [ 0, %diff_next ], [ %null_cnt1, %iface_pass ]
  %L = phi <4 x float> [ zeroinitializer, %entry ], [ %L_cur_b, %diff_next ], [ %L_after_emit, %iface_pass ]
  %beta = phi <4 x float> [ %one4, %entry ], [ %beta_next, %diff_next ], [ %beta, %iface_pass ]
  %eta_sc = phi float [ 1.0, %entry ], [ %eta_sc_next, %diff_next ], [ %eta_sc, %iface_pass ]
  %spec_b = phi i32 [ 0, %entry ], [ %spec_b_cur, %diff_next ], [ %spec_b, %iface_pass ]
  %any_ns = phi i32 [ 0, %entry ], [ %any_ns_cur, %diff_next ], [ %any_ns, %iface_pass ]
  %prev_pdf = phi float [ 0.0, %entry ], [ %prev_pdf_next, %diff_next ], [ %prev_pdf, %iface_pass ]
  %prev_p = phi %struct.Vec3f [ %ro0, %entry ], [ %cur_p, %diff_next ], [ %prev_p, %iface_pass ]
  %prev_n = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %cur_ns, %diff_next ], [ %prev_n, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %entry ], [ %nro, %diff_next ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %rd0, %entry ], [ %nrd, %diff_next ], [ %rd, %iface_pass ]

  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %si)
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
  %lpdf_i = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1)
  %pdfl_i = fmul contract nsz float %pl_i, %lpdf_i
  %w_i = call float @power_heuristic(float %prev_pdf, float %pdfl_i)
  br label %inf_add
inf_add:
  %wi_f = phi float [ 1.0, %inf_w ], [ %w_i, %inf_mis ]
  %vwi = call <4 x float> @splat4(float %wi_f)
  %c_i0 = fmul contract nsz <4 x float> %beta, %Le_inf
  %c_i = fmul contract nsz <4 x float> %c_i0, %vwi
  %L_ia = fadd contract nsz <4 x float> %L_inf, %c_i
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
  %Le_al = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec3f %si_wo, <4 x float> %lams)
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
  %lpdf_a = call float @pbrt_light_pdf_li(ptr %alt, %struct.Vec3f %prev_p, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec3f %rd, i32 1)
  %pdfl_a = fmul contract nsz float %pl_a, %lpdf_a
  %w_a = call float @power_heuristic(float %prev_pdf, float %pdfl_a)
  br label %al_add
al_add:
  %wa_f = phi float [ 1.0, %al_w ], [ %w_a, %al_mis ]
  %vwa = call <4 x float> @splat4(float %wa_f)
  %c_a0 = fmul contract nsz <4 x float> %beta, %Le_al
  %c_a = fmul contract nsz <4 x float> %c_a0, %vwa
  %L_al = fadd contract nsz <4 x float> %L, %c_a
  br label %after_emit

after_emit:
  %L_after_emit = phi <4 x float> [ %L, %on_hit ], [ %L, %eval_al ], [ %L_al, %al_add ]

  ; Generate on the first surface hit (including a null interface), not
  ; at every bounce or only at the first *textured* material.
  %first_step = or i32 %depth, %null_cnt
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
  br i1 %mat_ok_e, label %chk_mat_kind, label %chk_null_cnt

chk_mat_kind:
  %m64_chk0 = zext nneg i32 %mat_id0 to i64
  %mp_chk0 = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64_chk0
  %mk_chk0 = load i32, ptr %mp_chk0, align 4
  %is_mix = icmp eq i32 %mk_chk0, 9
  %is_mix_e = call i1 @llvm.expect.i1(i1 %is_mix, i1 false)
  br i1 %is_mix_e, label %resolve_mix, label %after_mix

resolve_mix:
  %mat_id_rm = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si)
  %rm_ok0 = icmp sge i32 %mat_id_rm, 0
  %rm_ok1 = icmp slt i32 %mat_id_rm, %n_mats
  %rm_ok = and i1 %rm_ok0, %rm_ok1
  br i1 %rm_ok, label %resolve_mix_ok, label %chk_null_cnt
resolve_mix_ok:
  %m64_rm = zext nneg i32 %mat_id_rm to i64
  %mp_rm = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix

after_mix:
  %mat_id = phi i32 [ %mat_id0, %chk_mat_kind ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp_chk = phi ptr [ %mp_chk0, %chk_mat_kind ], [ %mp_rm, %resolve_mix_ok ]
  %mk_chk = phi i32 [ %mk_chk0, %chk_mat_kind ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk_chk, 6
  %is_iface_e = call i1 @llvm.expect.i1(i1 %is_iface, i1 false)
  br i1 %is_iface_e, label %chk_null_cnt, label %chk_depth

chk_null_cnt:
  %can_null = icmp slt i32 %null_cnt, 64
  br i1 %can_null, label %iface_diffs, label %ret_hit_done

iface_diffs:
  br i1 %live_diff, label %skip_diffs, label %iface_pass
skip_diffs:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %iface_pass
iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %null_cnt1 = add nuw nsw i32 %null_cnt, 1
  br label %bounce_loop

chk_depth:
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %ret_hit_done, label %do_nee_chk

ret_hit_done:
  ret <4 x float> %L_after_emit

; --- Direct Lighting (NEE) ---
do_nee_chk:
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
  %has_tex = or i1 %ht012, %has_bm
  br i1 %live_diff, label %project_diffs, label %uvd_approx
project_diffs:
  %projected = call { <4 x float>, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %ray_diff)
  %uvd_p = extractvalue { <4 x float>, i1 } %projected, 0
  %proj_ok = extractvalue { <4 x float>, i1 } %projected, 1
  br i1 %proj_ok, label %after_uvd, label %uvd_approx
uvd_approx:
  %has_md = icmp ne ptr %cam_md, null
  %want_uvd = and i1 %has_tex, %has_diffs_cfg
  %approx = and i1 %want_uvd, %has_md
  br i1 %approx, label %uvd_approx_go, label %after_uvd
uvd_approx_go:
  %uvd_a = call <4 x float> @pbrt_si_compute_uv_diffs_approx(ptr %cam_li, ptr %cam_md, float %diff_scale, ptr %si)
  br label %after_uvd
after_uvd:
  %uv_diffs = phi <4 x float> [ %uvd_p, %project_diffs ], [ zeroinitializer, %uvd_approx ], [ %uvd_a, %uvd_approx_go ]
  %can_carry = phi i1 [ true, %project_diffs ], [ false, %uvd_approx ], [ false, %uvd_approx_go ]
  %has_bm_e = call i1 @llvm.expect.i1(i1 %has_bm, i1 false)
  br i1 %has_bm_e, label %do_bump, label %after_bump
do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, <4 x float> %uv_diffs)
  br label %after_bump
after_bump:
  %si_ns_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dpdu_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_ns = load %struct.Vec3f, ptr %si_ns_ptr, align 4
  %si_dpdu = load %struct.Vec3f, ptr %si_dpdu_ptr, align 4
  %depth_next = add nuw nsw i32 %depth, 1
  %is_sss = icmp eq i32 %mk_chk, 10
  %is_sss_e = call i1 @llvm.expect.i1(i1 %is_sss, i1 false)
  br i1 %is_sss_e, label %chk_delta_sss, label %chk_delta_std
chk_delta_sss:
  %id_sss = call i32 @pbrt_dielectric_is_smooth_reg(ptr %mp_chk, i32 %do_reg)
  br label %after_delta_chk
chk_delta_std:
  %id_std = call i32 @path_mat_is_pure_delta_fast(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %mk_chk, i32 %do_reg)
  br label %after_delta_chk
after_delta_chk:
  %is_delta_i = phi i32 [ %id_sss, %chk_delta_sss ], [ %id_std, %chk_delta_std ]
  %not_delta = icmp eq i32 %is_delta_i, 0
  %do_nee = and i1 %has_lights, %not_delta
  ; LL3: Prepare BSDF shading state once per surface hit when reused across NEE/sample/MIS PDF
  %is_cd_p = icmp eq i32 %mk_chk, 4
  %is_cc_p = icmp eq i32 %mk_chk, 5
  %is_coat_p = or i1 %is_cd_p, %is_cc_p
  %want_prep0 = or i1 %do_nee, %is_coat_p
  %not_sss_p = xor i1 %is_sss, true
  %try_prep = and i1 %want_prep0, %not_sss_p
  br i1 %try_prep, label %do_prep_bsdf, label %after_prep_bsdf
do_prep_bsdf:
  %prep_ok_i = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, <4 x float> %lams, i32 %do_reg, ptr %prep_bsdf)
  %prep_ok = icmp ne i32 %prep_ok_i, 0
  br label %after_prep_bsdf
after_prep_bsdf:
  %is_prep = phi i1 [ false, %after_delta_chk ], [ %prep_ok, %do_prep_bsdf ]
  br i1 %do_nee, label %nee_sample, label %after_nee

nee_sample:
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %lid = call i32 @pbrt_light_sampler_sample(ptr %lsamp, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, float %u_ls, ptr %p_l_a)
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
  %lt_nk = load i32, ptr %lt_n, align 4
  %lt_nis_a = icmp eq i32 %lt_nk, 3
  br i1 %lt_nis_a, label %nee_ult, label %nee_go
nee_ult:
  %u_lt_a = call float @pbrt_sampler_get_1d(ptr %samp)
  br label %nee_go
nee_go:
  %u_lt = phi float [ 0.0, %nee_li ], [ %u_lt_a, %nee_ult ]
  %ls = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt_n, ptr %meshes, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, i32 1)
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
  %f_nee_s = call <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr %mp_chk, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, i32 0, float %lam0, i32 %do_reg, ptr %nee_bpdf_a)
  br label %nee_f_done
nee_f_std:
  br i1 %is_prep, label %nee_f_prep, label %nee_f_unprep
nee_f_prep:
  %f_nee_p = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, ptr %nee_bpdf_a)
  br label %nee_f_done
nee_f_unprep:
  %f_nee_d = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, i32 %do_reg, ptr %nee_bpdf_a)
  br label %nee_f_done
nee_f_done:
  %f_nee = phi <4 x float> [ %f_nee_s, %nee_f_sss ], [ %f_nee_p, %nee_f_prep ], [ %f_nee_d, %nee_f_unprep ]
  %cos_n = call float @pbrt_vec3_abs_dot(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcos_n = call <4 x float> @splat4(float %cos_n)
  %fcos = fmul contract nsz <4 x float> %f_nee, %vcos_n
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %not_fblk = icmp eq i32 %fblk, 0
  br i1 %not_fblk, label %nee_vis, label %after_nee

nee_vis:
  %sray = call %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %ls_pl, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  %no_if_e = call i1 @llvm.expect.i1(i1 %no_if, i1 true)
  br i1 %no_if_e, label %nee_vis_fast, label %nee_vis_slow
nee_vis_fast:
  %occl_f = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax)
  br label %nee_vis_join
nee_vis_slow:
  %occl_s = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, i32 %has_iface)
  br label %nee_vis_join
nee_vis_join:
  %occl = phi i32 [ %occl_f, %nee_vis_fast ], [ %occl_s, %nee_vis_slow ]
  %vis = icmp eq i32 %occl, 0
  br i1 %vis, label %nee_accum, label %after_nee

nee_accum:
  %p_light = fmul contract nsz float %p_l, %ls_pdf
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
  %bpdf_fb = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 %do_reg)
  br label %nee_mis_calc
nee_mis_calc:
  %bpdf_n = phi float [ %bpdf_0, %nee_mis ], [ %bpdf_fb_p, %nee_mis_def_prep ], [ %bpdf_fb, %nee_mis_def_unprep ]
  %wn_m = call float @power_heuristic(float %p_light, float %bpdf_n)
  br label %nee_add
nee_add:
  %wn = phi float [ 1.0, %nee_accum ], [ %wn_m, %nee_mis_calc ]
  %scale_n = fdiv float %wn, %p_light
  %vsc_n = call <4 x float> @splat4(float %scale_n)
  %t0_n = fmul contract nsz <4 x float> %beta, %fcos
  %t1_n = fmul contract nsz <4 x float> %t0_n, %ls_L
  %t2_n = fmul contract nsz <4 x float> %t1_n, %vsc_n
  %L_nee = fadd contract nsz <4 x float> %L_after_emit, %t2_n
  br label %after_nee

after_nee:
  %L_after_nee = phi <4 x float> [ %L_after_emit, %after_prep_bsdf ], [ %L_after_emit, %nee_sample ], [ %L_after_emit, %nee_go ], [ %L_after_emit, %nee_bsdf ], [ %L_after_emit, %nee_f_done ], [ %L_after_emit, %nee_vis_join ], [ %L_nee, %nee_add ]

  ; --- BSDF Bounce ---
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  br i1 %is_sss_e, label %bs_samp_sss, label %bs_samp_std
bs_samp_sss:
  %bs_s = call %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr %mp_chk, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, i32 0, float %lam0, i32 %do_reg)
  br label %bs_samp_done
bs_samp_std:
  br i1 %is_prep, label %bs_samp_prep, label %bs_samp_unprep
bs_samp_prep:
  %bs_p = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep_bsdf, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0)
  br label %bs_samp_done
bs_samp_unprep:
  %bs_d = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0, i32 %do_reg)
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
  %cos_b = call float @pbrt_vec3_abs_dot(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %fac_b = fdiv float %cos_b, %bs_pdf
  %vfac_b = call <4 x float> @splat4(float %fac_b)
  %b0 = fmul contract nsz <4 x float> %beta, %bs_f
  %beta_up = fmul contract nsz <4 x float> %b0, %vfac_b

  %sp_bit = and i32 %bs_fl, 4
  %is_sp = icmp ne i32 %sp_bit, 0
  %spec_b_next = zext i1 %is_sp to i32
  %not_sp_b = xor i1 %is_sp, true
  %not_sp_i = zext i1 %not_sp_b to i32
  %any_ns_next = or i32 %any_ns, %not_sp_i

  %tr_bit = and i32 %bs_fl, 2
  %is_tr = icmp ne i32 %tr_bit, 0
  %eta2 = fmul contract nsz float %bs_eta, %bs_eta
  %es_tr = fmul contract nsz float %eta_sc, %eta2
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
  %pdf_mis_p = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 %do_reg)
  br label %after_mis_pdf
after_mis_pdf:
  %mis_pdf_b = phi float [ %bs_pdf, %update_path ], [ %pdf_mis_pp, %recomp_pdf_prep ], [ %pdf_mis_p, %recomp_pdf_unprep ]
  %do_sss = and i1 %is_sss, %is_tr
  %do_sss_e = call i1 @llvm.expect.i1(i1 %do_sss, i1 false)
  br i1 %do_sss_e, label %sss_call, label %pre_rr

; --- Cold Outlined BSSRDF Probe Call ---
sss_call:
  call void @path_sss_step(ptr %sc, ptr %mp_chk, i32 %mat_id, ptr %si, <4 x float> %lams, ptr %samp, i32 %has_iface, <4 x float> %L_after_nee, <4 x float> %beta_up, ptr %sss_out)
  %so0 = getelementptr inbounds %struct.PathSssOut, ptr %sss_out, i64 0, i32 0
  %so4 = getelementptr inbounds %struct.PathSssOut, ptr %sss_out, i64 0, i32 4
  %L_after_sss = load <4 x float>, ptr %so0, align 16
  %sss_ok_i = load i32, ptr %so4, align 4
  %sss_ok = icmp ne i32 %sss_ok_i, 0
  br i1 %sss_ok, label %sss_cont, label %ret_done_sss

sss_cont:
  %so1 = getelementptr inbounds %struct.PathSssOut, ptr %sss_out, i64 0, i32 1
  %so2 = getelementptr inbounds %struct.PathSssOut, ptr %sss_out, i64 0, i32 2
  %so3 = getelementptr inbounds %struct.PathSssOut, ptr %sss_out, i64 0, i32 3
  %beta_sw = load <4 x float>, ptr %so1, align 16
  %sw_wi = load %struct.Vec3f, ptr %so2, align 4
  %sw_pdf = load float, ptr %so3, align 4
  %pi_p = load %struct.Vec3f, ptr %si_p_ptr, align 4
  %pi_ns = load %struct.Vec3f, ptr %si_ns_ptr, align 4
  br label %pre_rr

pre_rr:
  %cur_p = phi %struct.Vec3f [ %si_p, %after_mis_pdf ], [ %pi_p, %sss_cont ]
  %cur_ns = phi %struct.Vec3f [ %si_ns, %after_mis_pdf ], [ %pi_ns, %sss_cont ]
  %cur_wi = phi %struct.Vec3f [ %bs_wi, %after_mis_pdf ], [ %sw_wi, %sss_cont ]
  %L_cur_b = phi <4 x float> [ %L_after_nee, %after_mis_pdf ], [ %L_after_sss, %sss_cont ]
  %beta_cur = phi <4 x float> [ %beta_up, %after_mis_pdf ], [ %beta_sw, %sss_cont ]
  %spec_b_cur = phi i32 [ %spec_b_next, %after_mis_pdf ], [ 0, %sss_cont ]
  %any_ns_cur = phi i32 [ %any_ns_next, %after_mis_pdf ], [ 1, %sss_cont ]
  %mis_pdf_cur = phi float [ %mis_pdf_b, %after_mis_pdf ], [ %sw_pdf, %sss_cont ]

  ; Russian Roulette (exact pbrt-v4 rule; skip rr_beta + spec4_max for depth_next <= 1)
  %gt1 = icmp sgt i32 %depth_next, 1
  br i1 %gt1, label %rr_chk, label %next_bounce

rr_chk:
  %ves = call <4 x float> @splat4(float %eta_sc_next)
  %rr_beta = fmul contract nsz <4 x float> %beta_cur, %ves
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
  %inv_omq = fdiv float 1.0, %omq
  %viomq = call <4 x float> @splat4(float %inv_omq)
  %beta_rr = fmul contract nsz <4 x float> %beta_cur, %viomq
  br label %next_bounce

next_bounce:
  %beta_next = phi <4 x float> [ %beta_cur, %pre_rr ], [ %beta_cur, %rr_chk ], [ %beta_rr, %rr_survive_ok ]
  %prev_pdf_next = phi float [ %mis_pdf_cur, %pre_rr ], [ %mis_pdf_cur, %rr_chk ], [ %mis_pdf_cur, %rr_survive_ok ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %cur_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  ; Only a specular surface sample can continue the camera differential.
  ; spec_b_cur also excludes paths resampled by the BSSRDF.
  %delta_bounce = icmp ne i32 %spec_b_cur, 0
  %propagate = and i1 %can_carry, %delta_bounce
  br i1 %propagate, label %spawn_diffs, label %diff_next
spawn_diffs:
  %spawned = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %ray_diff, <4 x float> %uv_diffs, %struct.Vec3f %bs_wi, i32 %bs_fl, float %bs_eta)
  br label %diff_next
diff_next:
  %keep_diff = phi i1 [ false, %next_bounce ], [ %spawned, %spawn_diffs ]
  br label %bounce_loop

ret_done_entry:
  ret <4 x float> %L_after_nee
ret_done_sss:
  ret <4 x float> %L_after_sss
ret_done_rr:
  ret <4 x float> %L_cur_b
}

define dso_local <4 x float> @pbrt_path_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %swl_a = alloca %struct.SampledWavelengths, align 16
  store %struct.SampledWavelengths %swl, ptr %swl_a, align 16
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %r = call <4 x float> @path_li_ex(ptr %sc, %struct.Ray %ray0, ptr %swl_a, ptr %samp, i32 %hi, %struct.Vec2f zeroinitializer, %struct.Vec2f zeroinitializer, float 0.0, float 0.0, ptr null)
  ret <4 x float> %r
}

; ============================================================================
; Parallel Tile Worker & Render Entrypoints
; ============================================================================

define internal void @path_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %fw_a = alloca float, align 4
  %swl_a = alloca %struct.SampledWavelengths, align 16

  %sc_p = getelementptr inbounds %struct.PathRenderCtx, ptr %vctx, i64 0, i32 0
  %hi_p = getelementptr inbounds %struct.PathRenderCtx, ptr %vctx, i64 0, i32 1
  %ds_p = getelementptr inbounds %struct.PathRenderCtx, ptr %vctx, i64 0, i32 2
  %cam_md = getelementptr inbounds %struct.PathRenderCtx, ptr %vctx, i64 0, i32 3
  %sc = load ptr, ptr %sc_p, align 8
  %has_iface = load i32, ptr %hi_p, align 4
  %diff_scale = load float, ptr %ds_p, align 4

  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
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

  call void @pbrt_sampler_init(ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 %fw_sr, i32 %fh_sr)
  br label %y_loop

y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep

y_prep:
  %pyf = sitofp i32 %py to float
  %fy0 = fadd contract nsz float %pyf, 0.5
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
  %fx0 = fadd contract nsz float %pxf, 0.5
  %x_ge0 = icmp sge i32 %px, 0
  %x_lt = icmp slt i32 %px, %fw_sr
  %x_in = and i1 %x_ge0, %x_lt
  %pix_ok = and i1 %y_ok, %x_in
  %pix_ok_e = call i1 @llvm.expect.i1(i1 %pix_ok, i1 true)
  br i1 %pix_ok_e, label %x_load_pix, label %s_loop

x_load_pix:
  %px64 = zext nneg i32 %px to i64
  %pidx = add nuw nsw i64 %row_off, %px64
  %pix_cell = getelementptr inbounds <4 x float>, ptr %film_pix, i64 %pidx
  %acc_init = load <4 x float>, ptr %pix_cell, align 4
  br label %s_loop

s_loop:
  %s = phi i32 [ 0, %x_prep ], [ 0, %x_load_pix ], [ %s1, %s_join ]
  %acc = phi <4 x float> [ zeroinitializer, %x_prep ], [ %acc_init, %x_load_pix ], [ %acc_next, %s_join ]
  %cell_p = phi ptr [ null, %x_prep ], [ %pix_cell, %x_load_pix ], [ %cell_p, %s_join ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %x_flush, label %s_step

s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  %u_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u_lam)
  %u_flt = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %foff = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_flt, ptr %fw_a)
  %fw = load float, ptr %fw_a, align 4
  %ox = extractvalue %struct.Vec2f %foff, 0
  %oy = extractvalue %struct.Vec2f %foff, 1
  %fx = fadd contract nsz float %fx0, %ox
  %fy = fadd contract nsz float %fy0, %oy
  %p_film0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %p_film = insertvalue %struct.Vec2f %p_film0, float %fy, 1

  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time)

  store %struct.SampledWavelengths %swl, ptr %swl_a, align 16
  %L = call <4 x float> @path_li_ex(ptr %sc, %struct.Ray %ray, ptr %swl_a, ptr %samp, i32 %has_iface, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, float %diff_scale, ptr %cam_md)
  br i1 %pix_ok_e, label %s_acc, label %s_join

s_acc:
  %swl_out = load %struct.SampledWavelengths, ptr %swl_a, align 16
  %acc_new = call <4 x float> @path_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl_out, float %fw, float %ir, float %mc)
  br label %s_join

s_join:
  %acc_next = phi <4 x float> [ %acc, %s_step ], [ %acc_new, %s_acc ]
  %s1 = add nuw nsw i32 %s, 1
  br label %s_loop

x_flush:
  br i1 %pix_ok_e, label %x_store, label %x_next

x_store:
  store <4 x float> %acc, ptr %cell_p, align 4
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

  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %cam_r = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %spp_rp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp_r = load i32, ptr %spp_rp, align 4
  %ds_r = call float @pbrt_camera_diff_scale(i32 %spp_r)
  %c0 = getelementptr inbounds %struct.PathRenderCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.PathRenderCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.PathRenderCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.PathRenderCtx, ptr %ctx, i64 0, i32 3
  store ptr %sc, ptr %c0, align 8
  store i32 %hi, ptr %c1, align 4
  store float %ds_r, ptr %c2, align 4
  call void @pbrt_camera_find_min_diffs(ptr %cam_r, ptr %c3)

  %t0 = call i64 @lml_time_now_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @path_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_now_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_render_time(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_path(ptr %sc, ptr %out_path_override) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %sec = call float @pbrt_render_path_film(ptr %sc)
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %spp_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp_raw = load i32, ptr %spp_p, align 4
  %spp_ok = icmp sgt i32 %spp_raw, 0
  %spp = select i1 %spp_ok, i32 %spp_raw, i32 1
  %sppf = sitofp i32 %spp to float
  %splat_sc = fdiv float 1.0, %sppf
  %iok = call i32 @pbrt_film_to_image(ptr %film, float %splat_sc, ptr %img)
  %ok_im = icmp ne i32 %iok, 0
  br i1 %ok_im, label %write_out, label %fail
write_out:
  %has_ov = icmp ne ptr %out_path_override, null
  %sc_ofp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %sc_of = load ptr, ptr %sc_ofp, align 8
  %out_p = select i1 %has_ov, ptr %out_path_override, ptr %sc_of
  %wok = call i32 @pbrt_image_write(ptr %out_p, ptr %img)
  call void @lml_img_free(ptr %img)
  ret i32 %wok
fail:
  ret i32 0
}
