; lib/integrators/volpath.ll -- Unbiased Spectral Volumetric Path Integrator
; Exact port of pbrt-v4 VolPathIntegrator: hero-wavelength null-scattering
; delta/ratio tracking (r_u, r_l, T_maj), volumetric emission, HG phase NEE,
; medium-boundary interface pass-through, and 16x16 tile ParallelFor2D.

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
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float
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
  ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, %struct.PbrtBVH, ptr, i32
}
%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32 }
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
; 192-byte (3 cache lines, zero false sharing) per-worker persistent NanoVDB accessor state across tiles!
%struct.VolpathWorkerAcc = type { %struct.PbrtNanoVDBAccessor, %struct.PbrtNanoVDBAccessor, i32, [44 x i8] }
%struct.VolpathRenderCtx = type { ptr, i32, float, %struct.PbrtCamMinDiff, ptr }
; Outlined BSSRDF step result: 0:L_out, 1:beta_sw, 2:ru_sss, 3:rl_sw, 4:sw_wi, 5:ok
%struct.VolpathSssOut = type { <4 x float>, <4 x float>, <4 x float>, <4 x float>, %struct.Vec3f, i32 }

declare float @llvm.sqrt.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @pbrt_clampf(float, float, float) memory(none)
declare <4 x float> @lml_exp4f(<4 x float>) memory(none)
declare i64 @lml_time_now_ns()
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_render_time(float)

declare void @lml_rng_set_sequence(ptr, i64, i64)
declare float @lml_rng_uniform_f32(ptr)
declare i64 @lml_hash_u64(i64, i64) memory(none)

declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)

declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare void @pbrt_swl_terminate_secondary_ptr(ptr captures(none))
declare i32 @pbrt_spec_is_black(<4 x float>)
declare float @pbrt_spec_avg(<4 x float>)
declare <4 x float> @pbrt_spec_clamp_zero(<4 x float>)

declare float @pbrt_hg_p(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)

declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare i32 @pbrt_scene_has_interface(ptr)

declare %struct.MediumProps @pbrt_medium_sample_point(ptr, %struct.Vec3f, <4 x float>)
declare void @pbrt_medium_nvdb_accs_init(ptr, ptr, ptr)
declare %struct.MediumProps @pbrt_medium_sample_point_cached(ptr, %struct.Vec3f, <4 x float>, ptr, ptr)
declare <4 x float> @pbrt_medium_sample_sigma_t_cached(ptr, %struct.Vec3f, <4 x float>, ptr)
declare void @pbrt_medium_iter_init(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr)
declare void @pbrt_medium_iter_init_cached(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, i32)
declare <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr)
declare %struct.MediumProps @pbrt_medium_sample_point_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, ptr)
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr)
declare i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, float, float, float, ptr, ptr, ptr)
declare i32 @pbrt_medium_nvdb_delta_track_achrom(ptr, %struct.Vec3f, %struct.Vec3f, float, float, ptr, ptr, ptr, ptr, ptr)

declare i32 @pbrt_mat_is_pure_delta_reg(ptr, i32, i32, i32)
declare i32 @pbrt_dielectric_is_smooth_reg(ptr, i32)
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
  %a = insertelement <4 x float> undef, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> undef, <4 x i32> zeroinitializer
  ret <4 x float> %b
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

; Safe exp(-dt * sigma_maj) avoiding 0 * +inf = NaN
define internal <4 x float> @safe_exp_neg_dt(<4 x float> %sig, float %dt_in) nounwind memory(none) alwaysinline {
entry:
  %dt_lt = fcmp olt float %dt_in, 0x47EFFFFFE0000000
  %dt = select i1 %dt_lt, float %dt_in, float 0x47EFFFFFE0000000 ; clamp to FLT_MAX
  %ndt = fneg float %dt
  %vndt = call <4 x float> @splat4(float %ndt)
  %is_z = fcmp ole <4 x float> %sig, zeroinitializer
  %prod = fmul contract nsz <4 x float> %sig, %vndt
  %arg = select <4 x i1> %is_z, <4 x float> zeroinitializer, <4 x float> %prod
  %res = call <4 x float> @lml_exp4f(<4 x float> %arg)
  ret <4 x float> %res
}

declare float @pbrt_sample_exponential_inv(float, float) nounwind memory(none)

define internal i32 @volpath_mat_is_pure_delta_fast(ptr readonly captures(none) %mats, i32 %n_mats, i32 %mat_id, i32 %mk, i32 %do_reg) nounwind memory(read) alwaysinline {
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

define internal <4 x float> @volpath_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight, float %ir, float %mc) nounwind memory(read) alwaysinline {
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

define internal i64 @hash_vec3(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %xi = bitcast float %x to i32
  %yi = bitcast float %y to i32
  %zi = bitcast float %z to i32
  %x64 = zext i32 %xi to i64
  %y64 = zext i32 %yi to i64
  %z64 = zext i32 %zi to i64
  %xy0 = shl i64 %y64, 32
  %xy = or i64 %x64, %xy0
  %h = call i64 @lml_hash_u64(i64 %xy, i64 %z64)
  ret i64 %h
}

; ============================================================================
; Volumetric NEE with Ratio-Tracking Transmittance: @pbrt_volpath_sample_ld
; si_ptr != null -> surface interaction; si_ptr == null -> medium at (p_med, wo_med, med_id, g_med)
; ============================================================================

define internal <4 x float> @volpath_sample_ld_ex(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %si_ptr, <4 x float> %uv_diffs, %struct.Vec3f %p_med, %struct.Vec3f %wo_med, i32 %med_id, float %g_med, <4 x float> %lams, ptr noalias captures(none) %samp, <4 x float> %beta, <4 x float> %r_p, i32 %has_iface, i32 %bsdf_mode, i32 %do_reg, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med, ptr readonly captures(none) %prep_bsdf) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %sp_a = alloca float, align 4
  %ltmax_a = alloca float, align 4
  %rt_tr_a = alloca float, align 4
  %rt_rl_a = alloca float, align 4
  %rt_ru_a = alloca float, align 4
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
  %sdu_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 5
  %suv_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 7
  %sm_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 9
  %stri_p = getelementptr %struct.SurfaceInteraction, ptr %si_ptr, i64 0, i32 12
  %ref_p_s = load %struct.Vec3f, ptr %sp_p, align 4
  %wo_s = load %struct.Vec3f, ptr %sw_p, align 4
  %ns_s = load %struct.Vec3f, ptr %sn_p, align 4
  %dpdu_s = load %struct.Vec3f, ptr %sdu_p, align 4
  %uv_s = load %struct.Vec2f, ptr %suv_p, align 4
  %mat_s = load i32, ptr %sm_p, align 4
  %tri_s = load i32, ptr %stri_p, align 4
  br label %pick_light
ctx_med:
  br label %pick_light

pick_light:
  %ref_p = phi %struct.Vec3f [ %ref_p_s, %ctx_surf ], [ %p_med, %ctx_med ]
  %ref_wo = phi %struct.Vec3f [ %wo_s, %ctx_surf ], [ %wo_med, %ctx_med ]
  %ref_ns = phi %struct.Vec3f [ %ns_s, %ctx_surf ], [ zeroinitializer, %ctx_med ]
  %ref_dpdu = phi %struct.Vec3f [ %dpdu_s, %ctx_surf ], [ zeroinitializer, %ctx_med ]
  %ref_uv = phi %struct.Vec2f [ %uv_s, %ctx_surf ], [ zeroinitializer, %ctx_med ]
  %ref_mat = phi i32 [ %mat_s, %ctx_surf ], [ -1, %ctx_med ]
  %ref_tri = phi i32 [ %tri_s, %ctx_surf ], [ -1, %ctx_med ]

  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %lid = call i32 @pbrt_light_sampler_sample(ptr %lsamp, %struct.Vec3f %ref_p, %struct.Vec3f %ref_ns, float %u_ls, ptr %p_l_a)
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
  %lt_kind = load i32, ptr %lt, align 4
  %is_area_lt = icmp eq i32 %lt_kind, 3
  br i1 %is_area_lt, label %sample_li_ult, label %sample_li_go
sample_li_ult:
  %u_lt_a = call float @pbrt_sampler_get_1d(ptr %samp)
  br label %sample_li_go
sample_li_go:
  %u_lt = phi float [ 0.0, %sample_li ], [ %u_lt_a, %sample_li_ult ]
  %ls = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %ref_p, %struct.Vec3f %ref_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, i32 1)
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
  %rm_ok0 = icmp ne ptr %mats, null
  %rm_ok1 = icmp sge i32 %ref_mat, 0
  %rm_ok2 = icmp slt i32 %ref_mat, %n_mats
  %rm_ok01 = and i1 %rm_ok0, %rm_ok1
  %rm_ok = and i1 %rm_ok01, %rm_ok2
  br i1 %rm_ok, label %eval_bsdf_ok, label %ret0
eval_bsdf_ok:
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
  %f_b_std = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 %ref_mat, ptr %textures, %struct.Vec3f %ref_p, i32 %ref_tri, %struct.Vec3f %ref_ns, %struct.Vec3f %ref_dpdu, %struct.Vec2f %ref_uv, <4 x float> %uv_diffs, %struct.Vec3f %ref_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, i32 %do_reg, ptr %sp_a)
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
  %cos_b = call float @pbrt_vec3_abs_dot(%struct.Vec3f %ls_wi, %struct.Vec3f %ref_ns)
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
  br i1 %is_surf, label %sh_surf, label %sh_med
sh_surf:
  %sr_s = call %struct.Ray @pbrt_spawn_ray_to(ptr %si_ptr, %struct.Vec3f %ls_pl, ptr %ltmax_a)
  %sro_s = extractvalue %struct.Ray %sr_s, 0
  %srd_s = extractvalue %struct.Ray %sr_s, 1
  %smed_s = extractvalue %struct.Ray %sr_s, 3
  %stm_s = load float, ptr %ltmax_a, align 4
  br label %sh_start
sh_med:
  %srd_m = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ls_pl, %struct.Vec3f %p_med)
  br label %sh_start

sh_start:
  %lro0 = phi %struct.Vec3f [ %sro_s, %sh_surf ], [ %p_med, %sh_med ]
  %lrd0 = phi %struct.Vec3f [ %srd_s, %sh_surf ], [ %srd_m, %sh_med ]
  %lmed0 = phi i32 [ %smed_s, %sh_surf ], [ %med_id, %sh_med ]
  %ltm0 = phi float [ %stm_s, %sh_surf ], [ 0x3FEFFF2E40000000, %sh_med ]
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
  %occ_f = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %lro0, %struct.Vec3f %lrd0, float %ltm0)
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
  %tr_cnt = phi i32 [ 0, %sh_start ], [ %tr_cnt1, %tr_adv_spawn ]
  %rng_ready = phi i1 [ false, %sh_start ], [ %rng_after_med, %tr_adv_spawn ]

  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %lrd)
  %d_ok = fcmp ogt float %d2, 0.0
  %cnt_ok = icmp slt i32 %tr_cnt, 64
  %go_tr = and i1 %d_ok, %cnt_ok
  br i1 %go_tr, label %tr_isect, label %tr_done

tr_isect:
  %shit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %lro, %struct.Vec3f %lrd, float %ltm, ptr %s_si)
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
  %dlen = call float @llvm.sqrt.f32(float %d2)
  %dlen_bad = fcmp ule float %dlen, 0.0
  br i1 %dlen_bad, label %ret0, label %rt_med_ok
rt_med_ok:
  br i1 %rng_ready, label %rt_rng_ok, label %rt_seed_rng
rt_seed_rng:
  %ho = call i64 @hash_vec3(%struct.Vec3f %lro0)
  %hd = call i64 @hash_vec3(%struct.Vec3f %lrd0)
  call void @lml_rng_set_sequence(ptr %rng, i64 %ho, i64 %hd)
  br label %rt_rng_ok
rt_rng_ok:
  %inv_dl = fdiv float 1.0, %dlen
  %lrd_unit = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lrd, float %inv_dl)
  %seg_tmax_n = fmul float %seg_tmax_raw, %dlen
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
  ; Fast path: fused register-resident achromatic NanoVDB ratio tracker (skips iter_init_cached!)
  %tr_ach = call i1 @spec4_is_achrom(<4 x float> %T_ray)
  %rl_ach = call i1 @spec4_is_achrom(<4 x float> %rl_t)
  %ru_ach = call i1 @spec4_is_achrom(<4 x float> %ru_t)
  %ach0 = and i1 %tr_ach, %rl_ach
  %ach_all = and i1 %ach0, %ru_ach
  br i1 %ach_all, label %rt_try_nvdb, label %rt_gen_init
rt_try_nvdb:
  %tr0_in = extractelement <4 x float> %T_ray, i32 0
  %rl0_in = extractelement <4 x float> %rl_t, i32 0
  %ru0_in = extractelement <4 x float> %ru_t, i32 0
  %nv_rt_rc = call i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_unit, float %seg_tmax_n, ptr %tile_acc_d, ptr %rng, float %tr0_in, float %rl0_in, float %ru0_in, ptr %rt_tr_a, ptr %rt_rl_a, ptr %rt_ru_a)
  %nv_rt_ok = icmp ne i32 %nv_rt_rc, 0
  br i1 %nv_rt_ok, label %rt_nvdb_done, label %rt_gen_init
rt_nvdb_done:
  %tr_nv_s = load float, ptr %rt_tr_a, align 4
  %tr_nv_alive = fcmp ogt float %tr_nv_s, 0.0
  br i1 %tr_nv_alive, label %rt_nvdb_splat, label %ret0
rt_nvdb_splat:
  %rl_nv_s = load float, ptr %rt_rl_a, align 4
  %ru_nv_s = load float, ptr %rt_ru_a, align 4
  %Tr_nv = call <4 x float> @splat4(float %tr_nv_s)
  %rl_nv = call <4 x float> @splat4(float %rl_nv_s)
  %ru_nv = call <4 x float> @splat4(float %ru_nv_s)
  br label %tr_after_med
rt_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_unit, float %seg_tmax_n, <4 x float> %lams, ptr %iter, ptr %mcache, i32 0)
  %u_rt0 = call float @lml_rng_uniform_f32(ptr %rng)
  br label %rt_seg_loop

rt_seg_loop:
  %T_maj_s = phi <4 x float> [ %one4, %rt_gen_init ], [ %T_maj_z, %rt_zero_maj ], [ %T_maj_end, %rt_seg_end ]
  %tm_unif_s = phi i1 [ true, %rt_gen_init ], [ %tm_unif_z, %rt_zero_maj ], [ %tm_unif_end, %rt_seg_end ]
  %Tr_s = phi <4 x float> [ %T_ray, %rt_gen_init ], [ %Tr_s, %rt_zero_maj ], [ %Tr_in, %rt_seg_end ]
  %rl_s = phi <4 x float> [ %rl_t, %rt_gen_init ], [ %rl_s, %rt_zero_maj ], [ %rl_in, %rt_seg_end ]
  %ru_s = phi <4 x float> [ %ru_t, %rt_gen_init ], [ %ru_s, %rt_zero_maj ], [ %ru_in, %rt_seg_end ]
  %u_rt_s = phi float [ %u_rt0, %rt_gen_init ], [ %u_rt_s, %rt_zero_maj ], [ %u_rt_n, %rt_seg_end ]

  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %seg_t0 = extractvalue %struct.MajorantSeg %seg, 0
  %seg_t1 = extractvalue %struct.MajorantSeg %seg, 1
  %seg_maj = extractvalue %struct.MajorantSeg %seg, 2
  %seg_v = extractvalue %struct.MajorantSeg %seg, 3
  %seg_ok = icmp ne i32 %seg_v, 0
  br i1 %seg_ok, label %rt_chk_maj, label %rt_fin

rt_chk_maj:
  %maj0 = extractelement <4 x float> %seg_maj, i32 0
  %is_achrom = call i1 @spec4_is_achrom(<4 x float> %seg_maj)
  %maj_z = fcmp ole float %maj0, 0.0
  br i1 %maj_z, label %rt_zero_maj_chk, label %rt_seg_prep

rt_zero_maj_chk:
  br i1 %is_achrom, label %rt_zero_maj, label %rt_zero_maj_chr
rt_zero_maj_chr:
  %dt_z = fsub float %seg_t1, %seg_t0
  %ez = call <4 x float> @safe_exp_neg_dt(<4 x float> %seg_maj, float %dt_z)
  %T_maj_zc = fmul <4 x float> %T_maj_s, %ez
  br label %rt_zero_maj
rt_zero_maj:
  %T_maj_z = phi <4 x float> [ %T_maj_s, %rt_zero_maj_chk ], [ %T_maj_zc, %rt_zero_maj_chr ]
  %tm_unif_z = phi i1 [ %tm_unif_s, %rt_zero_maj_chk ], [ false, %rt_zero_maj_chr ]
  br label %rt_seg_loop

rt_seg_prep:
  %inv_maj0 = fdiv float 1.0, %maj0
  %v_inv_maj0 = call <4 x float> @splat4(float %inv_maj0)
  br label %rt_in_loop

rt_in_loop:
  %t_cur = phi float [ %seg_t0, %rt_seg_prep ], [ %t_next, %rt_step_cont ]
  %T_maj_in = phi <4 x float> [ %T_maj_s, %rt_seg_prep ], [ %one4, %rt_step_cont ]
  %tm_unif_in = phi i1 [ %tm_unif_s, %rt_seg_prep ], [ true, %rt_step_cont ]
  %Tr_in = phi <4 x float> [ %Tr_s, %rt_seg_prep ], [ %Tr_rr, %rt_step_cont ]
  %rl_in = phi <4 x float> [ %rl_s, %rt_seg_prep ], [ %rl_up, %rt_step_cont ]
  %ru_in = phi <4 x float> [ %ru_s, %rt_seg_prep ], [ %ru_up, %rt_step_cont ]
  %u_in = phi float [ %u_rt_s, %rt_seg_prep ], [ %u_rt_n, %rt_step_cont ]

  %dt_step = call float @pbrt_sample_exponential_inv(float %u_in, float %inv_maj0)
  %t_next = fadd float %t_cur, %dt_step
  %u_rt_n = call float @lml_rng_uniform_f32(ptr %rng)
  %in_seg = fcmp olt float %t_next, %seg_t1
  br i1 %in_seg, label %rt_sample, label %rt_seg_end_chk

rt_sample:
  %st_r = call <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_unit, float %t_next, <4 x float> %lams, ptr %tile_acc_d, ptr %mcache)
  %sn_r0 = fsub <4 x float> %seg_maj, %st_r
  %sn_r = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn_r0)
  %fast_rt = and i1 %is_achrom, %tm_unif_in
  br i1 %fast_rt, label %rt_upd_fast, label %rt_upd_gen

rt_upd_fast:
  ; Achromatic majorant with uniform T_maj: exp(-maj*dt) cancels identically in T_maj / pdf_rt!
  %r_sn_f = fmul <4 x float> %sn_r, %v_inv_maj0
  %Tr_up_f = fmul <4 x float> %Tr_in, %r_sn_f
  %ru_up_f = fmul <4 x float> %ru_in, %r_sn_f
  br label %rt_rr_start

rt_upd_gen:
  br i1 %is_achrom, label %rt_gen_math, label %rt_gen_exp
rt_gen_exp:
  %dt_a = fsub float %t_next, %t_cur
  %ea = call <4 x float> @safe_exp_neg_dt(<4 x float> %seg_maj, float %dt_a)
  %Tm_hit_e = fmul <4 x float> %T_maj_in, %ea
  br label %rt_gen_math
rt_gen_math:
  %Tm_hit = phi <4 x float> [ %T_maj_in, %rt_upd_gen ], [ %Tm_hit_e, %rt_gen_exp ]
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
  %Tr_up_g = fmul <4 x float> %Tr_in, %r_sn_g
  %rl_up_g = fmul <4 x float> %rl_in, %r_mj_g
  %ru_up_g = fmul <4 x float> %ru_in, %r_sn_g
  br label %rt_rr_start

rt_rr_start:
  %Tr_up = phi <4 x float> [ %Tr_up_f, %rt_upd_fast ], [ %Tr_up_g, %rt_gen_upd ]
  %rl_up = phi <4 x float> [ %rl_in, %rt_upd_fast ], [ %rl_up_g, %rt_gen_upd ]
  %ru_up = phi <4 x float> [ %ru_up_f, %rt_upd_fast ], [ %ru_up_g, %rt_gen_upd ]

  ; Ratio-tracking Russian Roulette (division-free: max(Tr) < 0.05 * avg)
  %rlru = fadd <4 x float> %rl_up, %ru_up
  %avg_rr = call float @pbrt_spec_avg(<4 x float> %rlru)
  %avg_pos = fcmp ogt float %avg_rr, 0.0
  br i1 %avg_pos, label %rt_rr_chk, label %ret0
rt_rr_chk:
  %tr_max = call float @spec4_max(<4 x float> %Tr_up)
  %rr_thr = fmul float 0x3FA99999A0000000, %avg_rr ; 0.05 * avg_rr
  %do_rr = fcmp olt float %tr_max, %rr_thr
  br i1 %do_rr, label %rt_rr, label %rt_chk_alive
rt_rr:
  %u_rr = call float @lml_rng_uniform_f32(ptr %rng)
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

rt_seg_end_chk:
  br i1 %is_achrom, label %rt_seg_end, label %rt_seg_end_chr
rt_seg_end_chr:
  %dt_e = fsub float %seg_t1, %t_cur
  %ee = call <4 x float> @safe_exp_neg_dt(<4 x float> %seg_maj, float %dt_e)
  %T_maj_end_c = fmul <4 x float> %T_maj_in, %ee
  br label %rt_seg_end
rt_seg_end:
  %T_maj_end = phi <4 x float> [ %T_maj_in, %rt_seg_end_chk ], [ %T_maj_end_c, %rt_seg_end_chr ]
  %tm_unif_end = phi i1 [ %tm_unif_in, %rt_seg_end_chk ], [ false, %rt_seg_end_chr ]
  br label %rt_seg_loop

rt_fin:
  br i1 %tm_unif_s, label %rt_fin_fast, label %rt_fin_chr
rt_fin_fast:
  br label %tr_after_med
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
  %T_after_med = phi <4 x float> [ %T_ray, %chk_sh_med ], [ %Tr_nv, %rt_nvdb_splat ], [ %Tr_s, %rt_fin_fast ], [ %Tr_fm, %rt_fin_div ]
  %rl_after_med = phi <4 x float> [ %rl_t, %chk_sh_med ], [ %rl_nv, %rt_nvdb_splat ], [ %rl_s, %rt_fin_fast ], [ %rl_fm, %rt_fin_div ]
  %ru_after_med = phi <4 x float> [ %ru_t, %chk_sh_med ], [ %ru_nv, %rt_nvdb_splat ], [ %ru_s, %rt_fin_fast ], [ %ru_fm, %rt_fin_div ]
  %rng_after_med = phi i1 [ %rng_ready, %chk_sh_med ], [ true, %rt_nvdb_splat ], [ true, %rt_fin_fast ], [ true, %rt_fin_div ]
  %tb_m = call i32 @pbrt_spec_is_black(<4 x float> %T_after_med)
  %is_tbm = icmp ne i32 %tb_m, 0
  br i1 %is_tbm, label %ret0, label %chk_tr_end
chk_tr_end:
  br i1 %is_shit, label %tr_adv, label %tr_done
tr_adv:
  ; Propagate active shadow medium if interface hit had no MediumInterface (in_m < 0 && out_m < 0)
  %sh_inm_p = getelementptr %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 13
  %sh_outm_p = getelementptr %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 14
  %sh_inm = load i32, ptr %sh_inm_p, align 4
  %sh_outm = load i32, ptr %sh_outm_p, align 4
  %sh_in_neg = icmp slt i32 %sh_inm, 0
  %sh_out_neg = icmp slt i32 %sh_outm, 0
  %sh_no_mi = and i1 %sh_in_neg, %sh_out_neg
  br i1 %sh_no_mi, label %tr_adv_prop, label %tr_adv_spawn
tr_adv_prop:
  store i32 %lmed, ptr %sh_inm_p, align 4
  store i32 %lmed, ptr %sh_outm_p, align 4
  br label %tr_adv_spawn
tr_adv_spawn:
  %nr_sh = call %struct.Ray @pbrt_spawn_ray_to(ptr %s_si, %struct.Vec3f %ls_pl, ptr %ltmax_a)
  %lro_n = extractvalue %struct.Ray %nr_sh, 0
  %lrd_n = extractvalue %struct.Ray %nr_sh, 1
  %lmed_n = extractvalue %struct.Ray %nr_sh, 3
  %ltm_n = load float, ptr %ltmax_a, align 4
  %tr_cnt1 = add i32 %tr_cnt, 1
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
  %sp_fb = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %ref_mat, ptr %textures, %struct.Vec3f %ref_p, i32 %ref_tri, %struct.Vec3f %ref_ns, %struct.Vec3f %ref_dpdu, %struct.Vec2f %ref_uv, <4 x float> %uv_diffs, %struct.Vec3f %ref_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 %do_reg)
  br label %tr_mis_go
tr_mis_go:
  %scat_pdf_fin = phi float [ %scat_pdf, %tr_done ], [ %sp_fb_p, %tr_eval_pdf_prep ], [ %sp_fb, %tr_eval_pdf_unprep ]
  %vpl = call <4 x float> @splat4(float %p_light)
  %vsp = call <4 x float> @splat4(float %scat_pdf_fin)
  %rl_p0 = fmul <4 x float> %rl_fin0, %r_p
  %rl_fin = fmul <4 x float> %rl_p0, %vpl
  %ru_p0 = fmul <4 x float> %ru_fin0, %r_p
  %ru_fin = fmul <4 x float> %ru_p0, %vsp

  %rl_sum = fadd <4 x float> %rl_fin, %ru_fin
  %mis_vec = select i1 %is_dl, <4 x float> %rl_fin, <4 x float> %rl_sum
  %denom = call float @pbrt_spec_avg(<4 x float> %mis_vec)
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
  %r = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr %si_ptr, <4 x float> zeroinitializer, %struct.Vec3f %p_med, %struct.Vec3f %wo_med, i32 %med_id, float %g_med, <4 x float> %lams, ptr %samp, <4 x float> %beta, <4 x float> %r_p, i32 %hi, i32 0, i32 0, ptr %acc_d, ptr %acc_t, ptr %acc_med, ptr null)
  ret <4 x float> %r
}

; ============================================================================
; Outlined Cold Subsurface BSSRDF Probe Step (keeps 112B pi_si off hot stack)
; ============================================================================

define internal void @volpath_sss_step(ptr noalias readonly captures(none) %sc, ptr readonly captures(none) %mp_chk, i32 %mat_id, ptr noalias captures(none) %si, i32 %med_id, <4 x float> %lams, ptr noalias captures(none) %samp, i32 %has_iface, <4 x float> %L_after_nee, <4 x float> %beta_up, <4 x float> %ru_post, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med, ptr noalias writeonly captures(none) %out) nounwind noinline cold {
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
  %u_pres = call float @pbrt_sampler_get_1d(ptr %samp)
  %p_ok = call i32 @pbrt_bssrdf_probe_sample(ptr %bvh, ptr %mp_chk, i32 %mat_id, ptr %textures, ptr %si, <4 x float> %lams, float %u_p1, %struct.Vec2f %u_p2, float %u_pres, ptr %pi_si, ptr %sss_wt, ptr %sss_ru_sc)
  %got_pi = icmp ne i32 %p_ok, 0
  br i1 %got_pi, label %sss_eval_exit, label %ret_fail_entry

sss_eval_exit:
  ; Propagate ambient medium onto pi_si if pi_si had no MediumInterface
  %pi_inm_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %pi_si, i64 0, i32 13
  %pi_outm_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %pi_si, i64 0, i32 14
  %pi_inm = load i32, ptr %pi_inm_p, align 4
  %pi_outm = load i32, ptr %pi_outm_p, align 4
  %pi_in_neg = icmp slt i32 %pi_inm, 0
  %pi_out_neg = icmp slt i32 %pi_outm, 0
  %pi_no_mi = and i1 %pi_in_neg, %pi_out_neg
  br i1 %pi_no_mi, label %sss_prop_med, label %sss_after_prop
sss_prop_med:
  store i32 %med_id, ptr %pi_inm_p, align 4
  store i32 %med_id, ptr %pi_outm_p, align 4
  br label %sss_after_prop
sss_after_prop:
  %wt_v = load <4 x float>, ptr %sss_wt, align 16
  %ru_sc_v = load <4 x float>, ptr %sss_ru_sc, align 16
  %beta_sss = fmul contract nsz <4 x float> %beta_up, %wt_v
  %ru_sss = fmul contract nsz <4 x float> %ru_post, %ru_sc_v
  %pi_ns_ptr = getelementptr inbounds %struct.SurfaceInteraction, ptr %pi_si, i64 0, i32 4
  %pi_ns = load %struct.Vec3f, ptr %pi_ns_ptr, align 4
  %sss_etap = getelementptr inbounds %struct.PbrtMaterial, ptr %mp_chk, i64 0, i32 9
  %sss_eta = load float, ptr %sss_etap, align 4
  %hl0 = icmp sgt i32 %n_lights, 0
  %hl1 = icmp ne ptr %lights, null
  %has_lights = and i1 %hl0, %hl1
  br i1 %has_lights, label %sss_call_nee, label %sss_after_nee
sss_call_nee:
  %Ld_sw = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr %pi_si, <4 x float> zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 -1, float 0.0, <4 x float> %lams, ptr %samp, <4 x float> %beta_sss, <4 x float> %ru_sss, i32 %has_iface, i32 2, i32 0, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr null)
  %L_sss_nee = fadd contract nsz <4 x float> %L_after_nee, %Ld_sw
  br label %sss_after_nee
sss_after_nee:
  %L_after_sss_nee = phi <4 x float> [ %L_after_nee, %sss_after_prop ], [ %L_sss_nee, %sss_call_nee ]
  %u_sw1 = call float @pbrt_sampler_get_1d(ptr %samp)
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
  %vsw_p = call <4 x float> @splat4(float %sw_pdf)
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

define internal <4 x float> @volpath_li_ex(ptr noalias readonly captures(none) %sc, %struct.Ray %ray0, ptr noalias captures(none) %swl_p, ptr noalias captures(none) %samp, i32 %has_iface, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, float %diff_scale, ptr readonly captures(none) %cam_md) nounwind {
entry:
  %ray_diff = alloca %struct.PbrtRayDiff, align 4
  %si = alloca %struct.SurfaceInteraction, align 16
  %prep_bsdf = alloca %struct.PbrtPreparedBSDF, align 16
  %sss_out = alloca %struct.VolpathSssOut, align 16
  %iter = alloca %struct.MajorantIter, align 16
  %mcache = alloca %struct.MedRayCache, align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %wi_ph_a = alloca %struct.Vec3f, align 4
  %dt_t_a = alloca float, align 4
  %dt_rl_a = alloca float, align 4
  %dt_g_a = alloca float, align 4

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
  %enable_diffs = and i1 %has_diffs_cfg, %scene_tex
  br label %bounce_loop

bounce_loop:
  %live_diff = phi i1 [ %enable_diffs, %entry ], [ %live_diff, %iface_pass ], [ %keep_diff, %diff_next ], [ false, %med_scatter_next ]
  %depth = phi i32 [ 0, %entry ], [ %depth_med_f, %med_scatter_next ], [ %depth, %iface_pass ], [ %depth_surf, %diff_next ]
  %null_cnt = phi i32 [ 0, %entry ], [ 0, %med_scatter_next ], [ %null_cnt1, %iface_pass ], [ 0, %diff_next ]
  %L = phi <4 x float> [ zeroinitializer, %entry ], [ %L_med_sc, %med_scatter_next ], [ %L_after_al, %iface_pass ], [ %L_cur_surf, %diff_next ]
  %beta = phi <4 x float> [ %one4, %entry ], [ %beta_med_sc_f, %med_scatter_next ], [ %beta_post, %iface_pass ], [ %beta_surf, %diff_next ]
  %r_u = phi <4 x float> [ %one4, %entry ], [ %ru_med_sc_f, %med_scatter_next ], [ %ru_post, %iface_pass ], [ %ru_cur_surf, %diff_next ]
  %r_l = phi <4 x float> [ %one4, %entry ], [ %rl_med_sc, %med_scatter_next ], [ %rl_post, %iface_pass ], [ %rl_cur_surf, %diff_next ]
  %eta_sc = phi float [ 1.0, %entry ], [ %eta_sc, %med_scatter_next ], [ %eta_sc, %iface_pass ], [ %eta_sc_surf, %diff_next ]
  %spec_b = phi i32 [ 0, %entry ], [ 0, %med_scatter_next ], [ %spec_b, %iface_pass ], [ %spec_b_cur, %diff_next ]
  %any_ns = phi i32 [ 0, %entry ], [ 1, %med_scatter_next ], [ %any_ns, %iface_pass ], [ %any_ns_cur, %diff_next ]
  %prev_p = phi %struct.Vec3f [ %ro0, %entry ], [ %mpt, %med_scatter_next ], [ %prev_p, %iface_pass ], [ %cur_p_surf, %diff_next ]
  %prev_n = phi %struct.Vec3f [ zeroinitializer, %entry ], [ zeroinitializer, %med_scatter_next ], [ %prev_n, %iface_pass ], [ %cur_ns_surf, %diff_next ]
  %ro = phi %struct.Vec3f [ %ro0, %entry ], [ %mpt, %med_scatter_next ], [ %iro, %iface_pass ], [ %nro_surf, %diff_next ]
  %rd = phi %struct.Vec3f [ %rd0, %entry ], [ %wi_med_sc, %med_scatter_next ], [ %rd, %iface_pass ], [ %nrd_surf, %diff_next ]
  %med_id = phi i32 [ %med0, %entry ], [ %med_id, %med_scatter_next ], [ %imed_next, %iface_pass ], [ %nmed_surf, %diff_next ]

  %rd_len_sq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd)
  %rd_bad = fcmp ule float %rd_len_sq, 0.0
  br i1 %rd_bad, label %ret_cur_L, label %trace_ray
ret_cur_L:
  ret <4 x float> %L

trace_ray:
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %si)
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
  %tmax_m0 = select i1 %is_hit, float %si_t, float 0x7FF0000000000000
  %rd_len = call float @llvm.sqrt.f32(float %rd_len_sq)
  %rl_bad = fcmp ule float %rd_len, 0.0
  br i1 %rl_bad, label %ret_cur_L, label %sample_med_ok
sample_med_ok:
  %inv_rl = fdiv float 1.0, %rd_len
  %rd_n = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %inv_rl)
  %tmax_m = fmul float %tmax_m0, %rd_len

  %u_h0 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_h1 = call float @pbrt_sampler_get_1d(ptr %samp)
  %b_h0 = bitcast float %u_h0 to i32
  %b_h1 = bitcast float %u_h1 to i32
  %h0_64 = zext i32 %b_h0 to i64
  %h1_64 = zext i32 %b_h1 to i64
  %seq0 = call i64 @lml_hash_u64(i64 %h0_64, i64 1315423911)
  %seq1 = call i64 @lml_hash_u64(i64 %h1_64, i64 2654435761)
  call void @lml_rng_set_sequence(ptr %rng, i64 %seq0, i64 %seq1)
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
  ; Fast path: fused register-resident achromatic non-emissive NanoVDB delta tracker (skips iter_init_cached!)
  %b_pre_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta)
  %ru_pre_blk = call i32 @pbrt_spec_is_black(<4 x float> %r_u)
  %pre_dead0 = or i32 %b_pre_blk, %ru_pre_blk
  %pre_dead = icmp ne i32 %pre_dead0, 0
  br i1 %pre_dead, label %m_gen_init, label %m_try_nvdb

m_try_nvdb:
  %nv_dt_rc = call i32 @pbrt_medium_nvdb_delta_track_achrom(ptr %med_p, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, float %u_maj0, ptr %tile_acc_d, ptr %rng, ptr %dt_t_a, ptr %dt_rl_a, ptr %dt_g_a)
  switch i32 %nv_dt_rc, label %m_gen_init [
    i32 0, label %m_nv_unsc
    i32 1, label %m_nv_sca
    i32 2, label %ret_cur_L
  ]

m_nv_unsc:
  %rl_nv_sc = load float, ptr %dt_rl_a, align 4
  %vrl_nv_sc = call <4 x float> @splat4(float %rl_nv_sc)
  %rl_nv_unsc = fmul <4 x float> %r_l, %vrl_nv_sc
  br label %post_med

m_nv_sca:
  %hit_md_nv = icmp sge i32 %depth, %max_depth
  br i1 %hit_md_nv, label %ret_cur_L, label %m_nv_sca_ok
m_nv_sca_ok:
  %depth_med_nv = add i32 %depth, 1
  %mt_nv = load float, ptr %dt_t_a, align 4
  %g_nv = load float, ptr %dt_g_a, align 4
  br label %m_sca_nee

m_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_p, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, <4 x float> %lams, ptr %iter, ptr %mcache, i32 1)
  br label %m_seg_loop

m_seg_loop:
  %Tm_s = phi <4 x float> [ %one4, %m_gen_init ], [ %Tm_z, %m_zero_maj ], [ %Tm_end, %m_seg_end ]
  %tm_unif_s = phi i1 [ true, %m_gen_init ], [ %tm_unif_z, %m_zero_maj ], [ %tm_unif_end, %m_seg_end ]
  %L_ms = phi <4 x float> [ %L, %m_gen_init ], [ %L_ms, %m_zero_maj ], [ %L_in, %m_seg_end ]
  %b_ms = phi <4 x float> [ %beta, %m_gen_init ], [ %b_ms, %m_zero_maj ], [ %b_in, %m_seg_end ]
  %ru_ms = phi <4 x float> [ %r_u, %m_gen_init ], [ %ru_ms, %m_zero_maj ], [ %ru_in, %m_seg_end ]
  %rl_ms = phi <4 x float> [ %r_l, %m_gen_init ], [ %rl_ms, %m_zero_maj ], [ %rl_in, %m_seg_end ]
  %um_s = phi float [ %u_maj0, %m_gen_init ], [ %um_s, %m_zero_maj ], [ %u_maj_n, %m_seg_end ]

  %mseg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %ms_t0 = extractvalue %struct.MajorantSeg %mseg, 0
  %ms_t1 = extractvalue %struct.MajorantSeg %mseg, 1
  %ms_maj = extractvalue %struct.MajorantSeg %mseg, 2
  %ms_v = extractvalue %struct.MajorantSeg %mseg, 3
  %ms_ok = icmp ne i32 %ms_v, 0
  br i1 %ms_ok, label %m_chk_maj, label %m_unscattered

m_chk_maj:
  %mm0 = extractelement <4 x float> %ms_maj, i32 0
  %m_achrom = call i1 @spec4_is_achrom(<4 x float> %ms_maj)
  %mm_z = fcmp ole float %mm0, 0.0
  br i1 %mm_z, label %m_zero_maj_chk, label %m_seg_prep

m_zero_maj_chk:
  br i1 %m_achrom, label %m_zero_maj, label %m_zero_maj_chr
m_zero_maj_chr:
  %mdt_z = fsub float %ms_t1, %ms_t0
  %mez = call <4 x float> @safe_exp_neg_dt(<4 x float> %ms_maj, float %mdt_z)
  %Tm_zc = fmul <4 x float> %Tm_s, %mez
  br label %m_zero_maj
m_zero_maj:
  %Tm_z = phi <4 x float> [ %Tm_s, %m_zero_maj_chk ], [ %Tm_zc, %m_zero_maj_chr ]
  %tm_unif_z = phi i1 [ %tm_unif_s, %m_zero_maj_chk ], [ false, %m_zero_maj_chr ]
  br label %m_seg_loop

m_seg_prep:
  %inv_mm0 = fdiv float 1.0, %mm0
  br label %m_in_loop

m_in_loop:
  %mt_cur = phi float [ %ms_t0, %m_seg_prep ], [ %mt_next, %m_null_cont ]
  %Tm_in = phi <4 x float> [ %Tm_s, %m_seg_prep ], [ %one4, %m_null_cont ]
  %tm_unif_in = phi i1 [ %tm_unif_s, %m_seg_prep ], [ true, %m_null_cont ]
  %L_in = phi <4 x float> [ %L_ms, %m_seg_prep ], [ %L_em, %m_null_cont ]
  %b_in = phi <4 x float> [ %b_ms, %m_seg_prep ], [ %b_null, %m_null_cont ]
  %ru_in = phi <4 x float> [ %ru_ms, %m_seg_prep ], [ %ru_null, %m_null_cont ]
  %rl_in = phi <4 x float> [ %rl_ms, %m_seg_prep ], [ %rl_null, %m_null_cont ]
  %u_in_m = phi float [ %um_s, %m_seg_prep ], [ %u_maj_n, %m_null_cont ]

  %mdt_st = call float @pbrt_sample_exponential_inv(float %u_in_m, float %inv_mm0)
  %mt_next = fadd float %mt_cur, %mdt_st
  %u_maj_n = call float @lml_rng_uniform_f32(ptr %rng)
  %m_in = fcmp olt float %mt_next, %ms_t1
  br i1 %m_in, label %m_event, label %m_seg_end_chk

m_event:
  %b_blk = call i32 @pbrt_spec_is_black(<4 x float> %b_in)
  %is_bblk = icmp ne i32 %b_blk, 0
  br i1 %is_bblk, label %ret_L_in, label %m_event_tm

ret_L_in:
  ret <4 x float> %L_in

m_event_tm:
  br i1 %m_achrom, label %m_sample_pt, label %m_event_exp

m_event_exp:
  %mdt_a = fsub float %mt_next, %mt_cur
  %mea = call <4 x float> @safe_exp_neg_dt(<4 x float> %ms_maj, float %mdt_a)
  %Tm_ev_c = fmul <4 x float> %Tm_in, %mea
  br label %m_sample_pt

m_sample_pt:
  %Tm_ev = phi <4 x float> [ %Tm_in, %m_event_tm ], [ %Tm_ev_c, %m_event_exp ]
  %m_ev_unif = and i1 %m_achrom, %tm_unif_in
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
  br i1 %do_em, label %m_add_em, label %m_pick_ev

m_add_em:
  br i1 %m_ev_unif, label %m_em_fast, label %m_em_gen
m_em_fast:
  %re_avg_f = call float @pbrt_spec_avg(<4 x float> %ru_in)
  %re_ok_f = fcmp ogt float %re_avg_f, 0.0
  br i1 %re_ok_f, label %m_em_fast_st, label %m_pick_ev
m_em_fast_st:
  %em_sc_f = fdiv float %inv_mm0, %re_avg_f
  %vem_sc_f = call <4 x float> @splat4(float %em_sc_f)
  %em0_f = fmul <4 x float> %b_in, %sa_m
  %em1_f = fmul <4 x float> %em0_f, %le_m
  %em2_f = fmul <4 x float> %em1_f, %vem_sc_f
  %L_em_f = fadd <4 x float> %L_in, %em2_f
  br label %m_pick_ev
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
  %L_em = phi <4 x float> [ %L_in, %m_sample_pt ], [ %L_in, %m_em_fast ], [ %L_em_f, %m_em_fast_st ], [ %L_in, %m_em_gen ], [ %L_in, %m_em_calc ], [ %L_em_v, %m_em_store ]
  %sa0 = extractelement <4 x float> %sa_m, i32 0
  %ss0 = extractelement <4 x float> %ss_m, i32 0
  %p_abs = fmul float %sa0, %inv_mm0
  %p_sca = fmul float %ss0, %inv_mm0
  %p_as = fadd float %p_abs, %p_sca
  %p_nul0 = fsub float 1.0, %p_as
  %p_nul_pos = fcmp ogt float %p_nul0, 0.0
  %p_nul = select i1 %p_nul_pos, float %p_nul0, float 0.0
  %p_tot = fadd float %p_as, %p_nul
  %um_ev = call float @lml_rng_uniform_f32(ptr %rng)
  %um_sc = fmul float %um_ev, %p_tot

  %is_abs = fcmp olt float %um_sc, %p_abs
  br i1 %is_abs, label %ret_L_em, label %m_chk_sca

ret_L_em:
  ret <4 x float> %L_em

m_chk_sca:
  %is_sca = fcmp olt float %um_sc, %p_as
  br i1 %is_sca, label %m_do_sca, label %m_do_null

m_do_sca:
  %hit_md_m = icmp sge i32 %depth, %max_depth
  br i1 %hit_md_m, label %ret_L_em, label %m_sca_ok
m_sca_ok:
  %depth_med = add i32 %depth, 1
  br i1 %m_ev_unif, label %m_sca_fast, label %m_sca_gen
m_sca_fast:
  %ss0_ok = fcmp ogt float %ss0, 0.0
  br i1 %ss0_ok, label %m_sca_fast_ok, label %ret_L_em
m_sca_fast_ok:
  %inv_ss0 = fdiv float 1.0, %ss0
  %viss0 = call <4 x float> @splat4(float %inv_ss0)
  %sc_rat_f = fmul <4 x float> %ss_m, %viss0
  br label %m_sca_upd
m_sca_gen:
  %tm_s0 = extractelement <4 x float> %Tm_ev, i32 0
  %pdf_sc = fmul float %tm_s0, %ss0
  %ps_ok = fcmp ogt float %pdf_sc, 0.0
  br i1 %ps_ok, label %m_sca_gen_ok, label %ret_L_em
m_sca_gen_ok:
  %vpsc = call <4 x float> @splat4(float %pdf_sc)
  %tm_ss = fmul <4 x float> %Tm_ev, %ss_m
  %sc_rat_g = fdiv <4 x float> %tm_ss, %vpsc
  br label %m_sca_upd
m_sca_upd:
  %sc_rat = phi <4 x float> [ %sc_rat_f, %m_sca_fast_ok ], [ %sc_rat_g, %m_sca_gen_ok ]
  %beta_med_sc = fmul <4 x float> %b_in, %sc_rat
  %ru_med_sc = fmul <4 x float> %ru_in, %sc_rat
  %bs_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta_med_sc)
  %rs_blk = call i32 @pbrt_spec_is_black(<4 x float> %ru_med_sc)
  %ms_dead0 = or i32 %bs_blk, %rs_blk
  %ms_dead = icmp ne i32 %ms_dead0, 0
  br i1 %ms_dead, label %ret_L_em, label %m_sca_nee

m_sca_nee:
  %mt_sca = phi float [ %mt_next, %m_sca_upd ], [ %mt_nv, %m_nv_sca_ok ]
  %g_sca = phi float [ %g_m, %m_sca_upd ], [ %g_nv, %m_nv_sca_ok ]
  %L_sca_in = phi <4 x float> [ %L_em, %m_sca_upd ], [ %L, %m_nv_sca_ok ]
  %beta_med_sc_f = phi <4 x float> [ %beta_med_sc, %m_sca_upd ], [ %beta, %m_nv_sca_ok ]
  %ru_med_sc_f = phi <4 x float> [ %ru_med_sc, %m_sca_upd ], [ %r_u, %m_nv_sca_ok ]
  %depth_med_f = phi i32 [ %depth_med, %m_sca_upd ], [ %depth_med_nv, %m_nv_sca_ok ]
  %mdp = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd_n, float %mt_sca)
  %mpt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %mdp)
  %wo_m = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd_n)
  %Ld_med = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr null, <4 x float> zeroinitializer, %struct.Vec3f %mpt, %struct.Vec3f %wo_m, i32 %med_id, float %g_sca, <4 x float> %lams, ptr %samp, <4 x float> %beta_med_sc_f, <4 x float> %ru_med_sc_f, i32 %has_iface, i32 0, i32 0, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr null)
  %L_med_sc = fadd <4 x float> %L_sca_in, %Ld_med
  %u_ph = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %pdf_ph = call float @pbrt_hg_sample(%struct.Vec3f %wo_m, float %g_sca, %struct.Vec2f %u_ph, ptr %wi_ph_a)
  %ph_ok = fcmp ogt float %pdf_ph, 0.0
  br i1 %ph_ok, label %med_scatter_next, label %ret_L_med_sc
ret_L_med_sc:
  ret <4 x float> %L_med_sc
med_scatter_next:
  %wi_med_sc = load %struct.Vec3f, ptr %wi_ph_a, align 4
  %inv_ph = fdiv float 1.0, %pdf_ph
  %viph = call <4 x float> @splat4(float %inv_ph)
  %rl_med_sc = fmul <4 x float> %ru_med_sc_f, %viph
  br label %bounce_loop

m_do_null:
  %st_n = fadd <4 x float> %sa_m, %ss_m
  br i1 %m_ev_unif, label %m_null_fast, label %m_null_gen

m_null_fast:
  ; Zero-density null step with uniform T_maj & achromatic majorant: b/r_u/r_l unchanged!
  %st_eq0 = fcmp oeq <4 x float> %st_n, zeroinitializer
  %st_eq0_b = bitcast <4 x i1> %st_eq0 to i4
  %st_all0 = icmp eq i4 %st_eq0_b, -1
  br i1 %st_all0, label %m_null_chk_alive, label %m_null_fast_nz
m_null_fast_nz:
  %sn_mf0 = fsub <4 x float> %ms_maj, %st_n
  %sn_mf = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn_mf0)
  %sn0_f = extractelement <4 x float> %sn_mf, i32 0
  %sn0_ok = fcmp ogt float %sn0_f, 0.0
  br i1 %sn0_ok, label %m_null_fast_upd, label %ret_L_em
m_null_fast_upd:
  %inv_sn0 = fdiv float 1.0, %sn0_f
  %visn0 = call <4 x float> @splat4(float %inv_sn0)
  %r_sn_mf = fmul <4 x float> %sn_mf, %visn0
  %mj_sn_sc = fmul float %mm0, %inv_sn0
  %vmj_sn = call <4 x float> @splat4(float %mj_sn_sc)
  %b_null_f = fmul <4 x float> %b_in, %r_sn_mf
  %ru_null_f = fmul <4 x float> %ru_in, %r_sn_mf
  %rl_null_f = fmul <4 x float> %rl_in, %vmj_sn
  br label %m_null_chk_alive

m_null_gen:
  %sn_m0 = fsub <4 x float> %ms_maj, %st_n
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
  br label %m_null_chk_alive

m_null_chk_alive:
  %b_null = phi <4 x float> [ %b_in, %m_null_fast ], [ %b_null_f, %m_null_fast_upd ], [ %b_null_g, %m_null_gen_upd ]
  %ru_null = phi <4 x float> [ %ru_in, %m_null_fast ], [ %ru_null_f, %m_null_fast_upd ], [ %ru_null_g, %m_null_gen_upd ]
  %rl_null = phi <4 x float> [ %rl_in, %m_null_fast ], [ %rl_null_f, %m_null_fast_upd ], [ %rl_null_g, %m_null_gen_upd ]
  %bn_blk = call i32 @pbrt_spec_is_black(<4 x float> %b_null)
  %rn_blk = call i32 @pbrt_spec_is_black(<4 x float> %ru_null)
  %nl_dead0 = or i32 %bn_blk, %rn_blk
  %nl_dead = icmp ne i32 %nl_dead0, 0
  br i1 %nl_dead, label %ret_L_em, label %m_null_cont
m_null_cont:
  br label %m_in_loop

m_seg_end_chk:
  br i1 %m_achrom, label %m_seg_end, label %m_seg_end_chr
m_seg_end_chr:
  %mdt_e = fsub float %ms_t1, %mt_cur
  %mee = call <4 x float> @safe_exp_neg_dt(<4 x float> %ms_maj, float %mdt_e)
  %Tm_end_c = fmul <4 x float> %Tm_in, %mee
  br label %m_seg_end
m_seg_end:
  %Tm_end = phi <4 x float> [ %Tm_in, %m_seg_end_chk ], [ %Tm_end_c, %m_seg_end_chr ]
  %tm_unif_end = phi i1 [ %tm_unif_in, %m_seg_end_chk ], [ false, %m_seg_end_chr ]
  br label %m_seg_loop

m_unscattered:
  br i1 %tm_unif_s, label %m_unsc_fast, label %m_unsc_chr
m_unsc_fast:
  br label %post_med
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
  %L_post = phi <4 x float> [ %L, %trace_ray ], [ %L, %m_nv_unsc ], [ %L_ms, %m_unsc_fast ], [ %L_ms, %m_unsc_div ]
  %beta_post = phi <4 x float> [ %beta, %trace_ray ], [ %beta, %m_nv_unsc ], [ %b_ms, %m_unsc_fast ], [ %b_unsc, %m_unsc_div ]
  %ru_post = phi <4 x float> [ %r_u, %trace_ray ], [ %r_u, %m_nv_unsc ], [ %ru_ms, %m_unsc_fast ], [ %ru_unsc, %m_unsc_div ]
  %rl_post = phi <4 x float> [ %r_l, %trace_ray ], [ %rl_nv_unsc, %m_nv_unsc ], [ %rl_ms, %m_unsc_fast ], [ %rl_unsc, %m_unsc_div ]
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
  %lpdf_i = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1)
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
  ; Propagate incoming ray's active medium if hit surface had no MediumInterface (in_m < 0 && out_m < 0)
  %si_inm_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %si_outm_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  %si_inm = load i32, ptr %si_inm_p, align 4
  %si_outm = load i32, ptr %si_outm_p, align 4
  %inm_neg = icmp slt i32 %si_inm, 0
  %outm_neg = icmp slt i32 %si_outm, 0
  %no_mi_hit = and i1 %inm_neg, %outm_neg
  br i1 %no_mi_hit, label %on_hit_prop_med, label %on_hit_go
on_hit_prop_med:
  store i32 %med_id, ptr %si_inm_p, align 4
  store i32 %med_id, ptr %si_outm_p, align 4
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
  %Le_al = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec3f %si_wo, <4 x float> %lams)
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
  %lpdf_a = call float @pbrt_light_pdf_li(ptr %alt, %struct.Vec3f %prev_p, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec3f %rd, i32 1)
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
  %first_step = or i32 %depth, %null_cnt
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
  br i1 %mat_ok, label %chk_mat_iface, label %chk_null_cnt
chk_mat_iface:
  %m64_chk0 = sext i32 %mat_id0 to i64
  %mp_chk0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_chk0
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
  %m64_rm = sext i32 %mat_id_rm to i64
  %mp_rm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix
after_mix:
  %mat_id = phi i32 [ %mat_id0, %chk_mat_iface ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp_chk = phi ptr [ %mp_chk0, %chk_mat_iface ], [ %mp_rm, %resolve_mix_ok ]
  %mk_chk = phi i32 [ %mk_chk0, %chk_mat_iface ], [ %mk_rm, %resolve_mix_ok ]
  %is_iface = icmp eq i32 %mk_chk, 6
  br i1 %is_iface, label %chk_null_cnt, label %chk_depth
chk_null_cnt:
  %can_null = icmp slt i32 %null_cnt, 64
  br i1 %can_null, label %iface_diffs, label %ret_al_done

iface_diffs:
  br i1 %live_diff, label %skip_diffs, label %iface_pass
skip_diffs:
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %ray_diff)
  br label %iface_pass
iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %imed_next = extractvalue %struct.Ray %iray, 3
  %null_cnt1 = add i32 %null_cnt, 1
  br label %bounce_loop

chk_depth:
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %ret_al_done, label %do_nee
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
  %depth_surf = add nuw nsw i32 %depth, 1
  %has_lights0 = icmp sgt i32 %n_lights, 0
  %has_lights1 = icmp ne ptr %lights, null
  %has_lights = and i1 %has_lights0, %has_lights1
  %is_sss = icmp eq i32 %mk_chk, 10
  %is_sss_e = call i1 @llvm.expect.i1(i1 %is_sss, i1 false)
  br i1 %is_sss_e, label %chk_delta_sss, label %chk_delta_std
chk_delta_sss:
  %id_sss = call i32 @pbrt_dielectric_is_smooth_reg(ptr %mp_chk, i32 %do_reg)
  br label %after_delta_chk
chk_delta_std:
  %id_std = call i32 @volpath_mat_is_pure_delta_fast(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %mk_chk, i32 %do_reg)
  br label %after_delta_chk
after_delta_chk:
  %is_delta_i = phi i32 [ %id_sss, %chk_delta_sss ], [ %id_std, %chk_delta_std ]
  %not_delta = icmp eq i32 %is_delta_i, 0
  %run_nee = and i1 %has_lights, %not_delta
  ; LL3: Prepare BSDF shading state once per surface hit when reused across NEE/sample/MIS PDF
  %is_cd_p = icmp eq i32 %mk_chk, 4
  %is_cc_p = icmp eq i32 %mk_chk, 5
  %is_coat_p = or i1 %is_cd_p, %is_cc_p
  %want_prep0 = or i1 %run_nee, %is_coat_p
  %not_sss_p = xor i1 %is_sss, true
  %try_prep = and i1 %want_prep0, %not_sss_p
  br i1 %try_prep, label %do_prep_bsdf, label %after_prep_bsdf
do_prep_bsdf:
  %prep_ok_i = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, <4 x float> %lams, i32 %do_reg, ptr %prep_bsdf)
  %prep_ok = icmp ne i32 %prep_ok_i, 0
  br label %after_prep_bsdf
after_prep_bsdf:
  %is_prep = phi i1 [ false, %after_delta_chk ], [ %prep_ok, %do_prep_bsdf ]
  %prep_arg = select i1 %is_prep, ptr %prep_bsdf, ptr null
  br i1 %run_nee, label %call_nee, label %after_nee
call_nee:
  %nee_mode = zext i1 %is_sss to i32
  %Ld_s = call <4 x float> @volpath_sample_ld_ex(ptr %sc, ptr %si, <4 x float> %uv_diffs, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 -1, float 0.0, <4 x float> %lams, ptr %samp, <4 x float> %beta_post, <4 x float> %ru_post, i32 %has_iface, i32 %nee_mode, i32 %do_reg, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr %prep_arg)
  %L_nee = fadd <4 x float> %L_after_al, %Ld_s
  br label %after_nee
after_nee:
  %L_after_nee = phi <4 x float> [ %L_after_al, %after_prep_bsdf ], [ %L_nee, %call_nee ]

  ; Sample BSDF
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  br i1 %is_sss, label %bs_samp_sss, label %bs_samp_std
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
  br i1 %bs_ok, label %upd_surf, label %ret_done_entry

upd_surf:
  %cos_b = call float @pbrt_vec3_abs_dot(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %fac_b = fdiv float %cos_b, %bs_pdf
  %vfac_b = call <4 x float> @splat4(float %fac_b)
  %b0 = fmul <4 x float> %beta_post, %bs_f
  %beta_up = fmul <4 x float> %b0, %vfac_b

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
  %pdf_mis_p = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 %do_reg)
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
  %eta2 = fmul contract nsz float %bs_eta, %bs_eta
  %es_tr = fmul contract nsz float %eta_sc, %eta2
  %eta_sc_surf = select i1 %is_tr, float %es_tr, float %eta_sc

  %do_sss = and i1 %is_sss, %is_tr
  %do_sss_e = call i1 @llvm.expect.i1(i1 %do_sss, i1 false)
  br i1 %do_sss_e, label %sss_call, label %pre_rr

; --- Cold Outlined Subsurface BSSRDF Probe Call ---
sss_call:
  call void @volpath_sss_step(ptr %sc, ptr %mp_chk, i32 %mat_id, ptr %si, i32 %med_id, <4 x float> %lams, ptr %samp, i32 %has_iface, <4 x float> %L_after_nee, <4 x float> %beta_up, <4 x float> %ru_post, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, ptr %sss_out)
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
  br label %pre_rr

pre_rr:
  %cur_p_surf = phi %struct.Vec3f [ %si_p, %after_rl ], [ %pi_p, %sss_cont ]
  %cur_ns_surf = phi %struct.Vec3f [ %si_ns, %after_rl ], [ %pi_ns, %sss_cont ]
  %cur_wi_surf = phi %struct.Vec3f [ %bs_wi, %after_rl ], [ %sw_wi, %sss_cont ]
  %L_cur_surf = phi <4 x float> [ %L_after_nee, %after_rl ], [ %L_after_sss_nee, %sss_cont ]
  %beta_cur_surf = phi <4 x float> [ %beta_up, %after_rl ], [ %beta_sw, %sss_cont ]
  %ru_cur_surf = phi <4 x float> [ %ru_post, %after_rl ], [ %ru_sss, %sss_cont ]
  %rl_cur_surf = phi <4 x float> [ %rl_surf, %after_rl ], [ %rl_sw, %sss_cont ]
  %spec_b_cur = phi i32 [ %spec_b_surf, %after_rl ], [ 0, %sss_cont ]
  %any_ns_cur = phi i32 [ %any_ns_surf, %after_rl ], [ 1, %sss_cont ]

  ; Russian roulette: rrBeta = beta * etaScale / r_u.Average()
  ; Only draw u_rr when depth_surf > 1 && rr_max < 1.0 (matches pbrt-v4)
  %gt_d1 = icmp sgt i32 %depth_surf, 1
  br i1 %gt_d1, label %chk_rr_ru, label %spawn_surf
chk_rr_ru:
  %ru_avg = call float @pbrt_spec_avg(<4 x float> %ru_cur_surf)
  %ru_pos = fcmp ogt float %ru_avg, 0.0
  br i1 %ru_pos, label %chk_rr, label %spawn_surf
chk_rr:
  %rr_sc = fdiv float %eta_sc_surf, %ru_avg
  %b_surf_max = call float @spec4_max(<4 x float> %beta_cur_surf)
  %rr_max = fmul float %b_surf_max, %rr_sc
  %do_rr_s = fcmp olt float %rr_max, 1.0
  br i1 %do_rr_s, label %run_rr, label %spawn_surf
run_rr:
  %q0 = fsub float 1.0, %rr_max
  %q_ge0 = fcmp oge float %q0, 0.0
  %q1 = select i1 %q_ge0, float %q0, float 0.0
  %q_le1 = fcmp ole float %q1, 1.0
  %q = select i1 %q_le1, float %q1, float 1.0
  %u_rr_s = call float @pbrt_sampler_get_1d(ptr %samp)
  %kill = fcmp ult float %u_rr_s, %q
  br i1 %kill, label %ret_done_rr, label %surv_rr
surv_rr:
  %omq = fsub float 1.0, %q
  %omq_bad = fcmp ule float %omq, 0.0
  br i1 %omq_bad, label %ret_done_rr, label %surv_rr_ok
surv_rr_ok:
  %inv_omq = fdiv float 1.0, %omq
  %vomq = call <4 x float> @splat4(float %inv_omq)
  %beta_rr = fmul <4 x float> %beta_cur_surf, %vomq
  br label %spawn_surf

spawn_surf:
  %beta_surf = phi <4 x float> [ %beta_cur_surf, %pre_rr ], [ %beta_cur_surf, %chk_rr_ru ], [ %beta_cur_surf, %chk_rr ], [ %beta_rr, %surv_rr_ok ]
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
  %spawned = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %ray_diff, <4 x float> %uv_diffs, %struct.Vec3f %bs_wi, i32 %bs_fl, float %bs_eta)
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
  %r = call <4 x float> @volpath_li_ex(ptr %sc, %struct.Ray %ray0, ptr %swl_a, ptr %samp, i32 %hi, ptr %acc_d, ptr %acc_t, ptr %acc_med, %struct.Vec2f zeroinitializer, %struct.Vec2f zeroinitializer, float 0.0, float 0.0, ptr null)
  ret <4 x float> %r
}

; ============================================================================
; Parallel Tile Render Loop: @pbrt_render_volpath
; ============================================================================

define internal void @volpath_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %fw_a = alloca float, align 4
  %swl_a = alloca %struct.SampledWavelengths, align 16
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
  %py = phi i32 [ %y0, %acc_ready ], [ %py1, %y_next ]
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
  %si_idx = phi i32 [ 0, %x_prep ], [ 0, %x_load_pix ], [ %si1, %s_join ]
  %acc = phi <4 x float> [ zeroinitializer, %x_prep ], [ %acc_init, %x_load_pix ], [ %acc_next, %s_join ]
  %cell_p = phi ptr [ null, %x_prep ], [ %pix_cell, %x_load_pix ], [ %cell_p, %s_join ]
  %sdone = icmp sge i32 %si_idx, %spp
  br i1 %sdone, label %x_flush, label %s_step

s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %si_idx, i32 0)
  %u_lu = call float @pbrt_sampler_get_1d(ptr %samp)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u_lu)
  %u_f = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %f_off = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_f, ptr %fw_a)
  %fw = load float, ptr %fw_a, align 4
  %ox = extractvalue %struct.Vec2f %f_off, 0
  %oy = extractvalue %struct.Vec2f %f_off, 1
  %fx = fadd contract nsz float %fx0, %ox
  %fy = fadd contract nsz float %fy0, %oy
  %pfilm0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pfilm = insertvalue %struct.Vec2f %pfilm0, float %fy, 1
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pfilm, %struct.Vec2f %u_lens, float %u_time)
  store %struct.SampledWavelengths %swl, ptr %swl_a, align 16
  %L = call <4 x float> @volpath_li_ex(ptr %sc, %struct.Ray %ray, ptr %swl_a, ptr %samp, i32 %has_iface, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med, %struct.Vec2f %pfilm, %struct.Vec2f %u_lens, float %u_time, float %diff_scale, ptr %cam_md)
  br i1 %pix_ok_e, label %s_acc, label %s_join

s_acc:
  %swl_out = load %struct.SampledWavelengths, ptr %swl_a, align 16
  %acc_new = call <4 x float> @volpath_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl_out, float %fw, float %ir, float %mc)
  br label %s_join

s_join:
  %acc_next = phi <4 x float> [ %acc, %s_step ], [ %acc_new, %s_acc ]
  %si1 = add nuw nsw i32 %si_idx, 1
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

define dso_local void @pbrt_render_volpath_film(ptr %sc) nounwind {
entry:
  %ctx = alloca %struct.VolpathRenderCtx, align 8
  %worker_accs = alloca [128 x %struct.VolpathWorkerAcc], align 64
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
  %ds_r = call float @pbrt_camera_diff_scale(i32 %spp_r)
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
  ret void
}

define dso_local i32 @pbrt_render_volpath(ptr %sc, ptr %out_override) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1

  %t0 = call i64 @lml_time_now_ns()
  call void @pbrt_render_volpath_film(ptr %sc)
  %t1 = call i64 @lml_time_now_ns()
  %dt_ns = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt_ns to double
  %dt_s = fmul double %dt_d, 1.0e-9
  %dt_f = fptrunc double %dt_s to float
  call void @pbrt_exr_set_render_time(float %dt_f)

  %ok_img = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  %img_ok = icmp ne i32 %ok_img, 0
  br i1 %img_ok, label %write_out, label %fail

write_out:
  %has_ov = icmp ne ptr %out_override, null
  %sc_out_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %sc_out = load ptr, ptr %sc_out_p, align 8
  %dst = select i1 %has_ov, ptr %out_override, ptr %sc_out
  %wok = call i32 @pbrt_image_write(ptr %dst, ptr %img)
  call void @lml_img_free(ptr %img)
  ret i32 %wok

fail:
  ret i32 0
}
