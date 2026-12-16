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
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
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
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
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
  float, i32, i32, i32, i32, i32, i32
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
  %struct.PbrtSampler
}
%struct.WfRayItem = type { i32, %struct.Vec3f, %struct.Vec3f, i32 }
%struct.WfHitItem = type { i32, %struct.Vec3f, %struct.Vec3f, i32, i32, %struct.SurfaceInteraction }
%struct.WfShadowItem = type {
  i32, %struct.Vec3f, %struct.Vec3f, float, i32,
  %struct.Vec3f, <4 x float>, <4 x float>, float, float, i32
}
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.WfPoolCtx = type { ptr, i32, i32, i32, i32, i32, i32, i32, i32, ptr, float, %struct.PbrtCamMinDiff }

declare float @llvm.sqrt.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare void @llvm.memset.p0.i64(ptr writeonly captures(none), i8, i64, i1 immarg)
declare void @llvm.memcpy.p0.p0.i64(ptr noalias writeonly captures(none), ptr noalias readonly captures(none), i64, i1 immarg)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare <4 x float> @lml_fast_exp4f(<4 x float>) memory(none)
declare float @pbrt_fast_logf(float) nounwind memory(none)
declare ptr @pbrt_os_mmap(i64)
declare void @pbrt_os_munmap(ptr, i64)
declare i64 @lml_time_now_ns()
declare i64 @lml_hash_u64(i64, i64) memory(none)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare float @lml_rng_uniform_f32(ptr)
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)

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

declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare %struct.Vec2f @pbrt_filter_sample(ptr, %struct.Vec2f, ptr)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare ptr @pbrt_film_sensor_lut(ptr)
declare %struct.Vec3f @pbrt_swl_to_lut4(ptr readonly captures(none), <4 x float>, %struct.SampledWavelengths) memory(read)
declare void @pbrt_film_add_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare i32 @pbrt_image_write(ptr, ptr)
declare void @lml_img_free(ptr)
declare void @pbrt_exr_set_render_time(float)

declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare i32 @pbrt_scene_has_interface(ptr)
declare i32 @pbrt_shadow_occluded_ex(ptr, %struct.Vec3f, %struct.Vec3f, float, i32)
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)

declare i32 @pbrt_mat_is_pure_delta_reg(ptr, i32, i32, i32)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, <4 x float>)
declare i32 @pbrt_resolve_mix_material(ptr, i32, i32, ptr, ptr)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare float @pbrt_camera_diff_scale(i32) memory(none)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare <4 x float> @pbrt_si_compute_uv_diffs_approx(ptr, ptr, float, ptr) memory(read)

declare i32 @pbrt_light_sampler_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32)
declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)

declare void @pbrt_medium_nvdb_accs_init(ptr, ptr, ptr)
declare void @pbrt_medium_iter_init_cached(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, i32)
declare <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr)
declare %struct.MediumProps @pbrt_medium_sample_point_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr, ptr, ptr)
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr)
declare i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, float, float, float, ptr, ptr, ptr)
declare i32 @pbrt_medium_nvdb_delta_track_achrom(ptr, %struct.Vec3f, %struct.Vec3f, float, float, ptr, ptr, ptr, ptr, ptr)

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
  %dt_lt = fcmp olt float %dt_in, 0x47EFFFFFE0000000
  %dt = select i1 %dt_lt, float %dt_in, float 0x47EFFFFFE0000000
  %ndt = fneg float %dt
  %vndt = call <4 x float> @wf_splat4(float %ndt)
  %is_z = fcmp ole <4 x float> %s, zeroinitializer
  %prod = fmul contract nsz <4 x float> %s, %vndt
  %arg = select <4 x i1> %is_z, <4 x float> zeroinitializer, <4 x float> %prod
  %res = call <4 x float> @lml_fast_exp4f(<4 x float> %arg)
  ret <4 x float> %res
}

define internal float @wf_sample_exp_inv(float %u, float %inv_a) nounwind memory(none) alwaysinline {
entry:
  %u_lt = fcmp olt float %u, 0x3FEFFFFFE0000000
  %u_c = select i1 %u_lt, float %u, float 0x3FEFFFFFE0000000
  %om = fsub contract nsz float 1.0, %u_c
  %l = call float @pbrt_fast_logf(float %om)
  %nl = fneg float %l
  %t = fmul contract nsz float %nl, %inv_a
  ret float %t
}

define internal i32 @wf_mat_is_pure_delta_fast(ptr readonly captures(none) %mats, i32 %n_mats, i32 %mat_id, i32 %mk, i32 %do_reg) nounwind memory(read) alwaysinline {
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

define internal i64 @wf_hash_vec3(%struct.Vec3f %v) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %bx = bitcast float %x to i32
  %by = bitcast float %y to i32
  %bz = bitcast float %z to i32
  %ux = zext i32 %bx to i64
  %uy = zext i32 %by to i64
  %uz = zext i32 %bz to i64
  %h0 = call i64 @lml_hash_u64(i64 %ux, i64 %uy)
  %h1 = call i64 @lml_hash_u64(i64 %h0, i64 %uz)
  ret i64 %h1
}

; ============================================================================
; Stage 1: GenerateCameraRays -> RayQueue
; ============================================================================

define internal i32 @wf_stage_gen_rays(ptr noalias readonly captures(none) %sc, i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %s_idx, ptr noalias captures(none) %states, ptr noalias writeonly captures(none) %ray_q) nounwind {
entry:
  %fw_a = alloca float, align 4
  %cam = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %flt = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %one4 = call <4 x float> @wf_splat4(float 1.0)
  br label %y_loop

y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %idx_y = phi i32 [ 0, %entry ], [ %idx_x, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %y_prep

y_prep:
  %pyf = sitofp i32 %py to float
  %fy0 = fadd contract nsz float %pyf, 0.5
  br label %x_loop

x_loop:
  %px = phi i32 [ %x0, %y_prep ], [ %px1, %x_step ]
  %idx_x = phi i32 [ %idx_y, %y_prep ], [ %idx1, %x_step ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %x_step

x_step:
  %i64 = sext i32 %idx_x to i64
  %st = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %i64
  %samp = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 15
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s_idx, i32 0)

  %u_lu = call float @pbrt_sampler_get_1d(ptr %samp)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u_lu)
  %u_f = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %f_off = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_f, ptr %fw_a)
  %fw = load float, ptr %fw_a, align 4

  %pxf = sitofp i32 %px to float
  %ox = extractvalue %struct.Vec2f %f_off, 0
  %oy = extractvalue %struct.Vec2f %f_off, 1
  %fx0 = fadd contract nsz float %pxf, 0.5
  %fx = fadd contract nsz float %fx0, %ox
  %fy = fadd contract nsz float %fy0, %oy
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time)
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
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

  %rq = getelementptr inbounds %struct.WfRayItem, ptr %ray_q, i64 %i64
  %r0 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 0
  %r1 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 1
  %r2 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 2
  %r3 = getelementptr inbounds %struct.WfRayItem, ptr %rq, i64 0, i32 3
  store i32 %idx_x, ptr %r0, align 4
  store %struct.Vec3f %ro, ptr %r1, align 4
  store %struct.Vec3f %rd, ptr %r2, align 4
  store i32 %rmed, ptr %r3, align 4

  %idx1 = add nuw nsw i32 %idx_x, 1
  %px1 = add nsw i32 %px, 1
  br label %x_loop

y_next:
  %py1 = add nsw i32 %py, 1
  br label %y_loop

done:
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
  %hit_m = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %m5)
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
  %hit_n = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %h5)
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

define internal void @wf_stage_sample_medium(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %states, ptr noalias readonly captures(none) %med_q, i32 %n_med, ptr noalias writeonly captures(none) %miss_q, ptr noalias captures(none) %n_miss_p, ptr noalias writeonly captures(none) %hit_q, ptr noalias captures(none) %n_hit_p, ptr noalias writeonly captures(none) %sh_q, ptr noalias captures(none) %n_sh_p, ptr noalias writeonly captures(none) %next_q, ptr noalias captures(none) %n_next_p, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med) nounwind {
entry:
  %iter = alloca %struct.MajorantIter, align 16
  %mcache = alloca %struct.MedRayCache, align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %wi_ph_a = alloca %struct.Vec3f, align 4
  %p_l_a = alloca float, align 4
  %dt_t_a = alloca float, align 4
  %dt_rl_a = alloca float, align 4
  %dt_g_a = alloca float, align 4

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
  %tmax0 = select i1 %is_hit, float %si_t, float 0x7FF0000000000000
  %rd_len_sq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd)
  %rd_bad = fcmp ule float %rd_len_sq, 0.0
  %mid_ok0 = icmp sge i32 %med_id, 0
  %mid_ok1 = icmp slt i32 %med_id, %n_media
  %mid_ok2 = icmp ne ptr %media, null
  %mid_ok01 = and i1 %mid_ok0, %mid_ok1
  %mid_ok = and i1 %mid_ok01, %mid_ok2
  %mid_bad = xor i1 %mid_ok, true
  %skip_item = or i1 %rd_bad, %mid_bad
  br i1 %skip_item, label %item_next, label %item_go
item_go:
  %rd_len = call float @llvm.sqrt.f32(float %rd_len_sq)
  %rl_bad = fcmp ule float %rd_len, 0.0
  br i1 %rl_bad, label %item_next, label %item_go2
item_go2:
  %inv_rl = fdiv float 1.0, %rd_len
  %rd_n = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %inv_rl)
  %tmax_m = fmul contract nsz float %tmax0, %rd_len

  %uh0 = call float @pbrt_sampler_get_1d(ptr %samp)
  %uh1 = call float @pbrt_sampler_get_1d(ptr %samp)
  %bh0 = bitcast float %uh0 to i32
  %bh1 = bitcast float %uh1 to i32
  %z0 = zext i32 %bh0 to i64
  %z1 = zext i32 %bh1 to i64
  %sq0 = call i64 @lml_hash_u64(i64 %z0, i64 1315423911)
  %sq1 = call i64 @lml_hash_u64(i64 %z1, i64 2654435761)
  call void @lml_rng_set_sequence(ptr %rng, i64 %sq0, i64 %sq1)
  %um0 = call float @pbrt_sampler_get_1d(ptr %samp)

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
  ; Fast path: fused register-resident achromatic non-emissive NanoVDB delta tracker
  %b_pre_blk = call i32 @pbrt_spec_is_black(<4 x float> %b0)
  %ru_pre_blk = call i32 @pbrt_spec_is_black(<4 x float> %ru0)
  %pre_dead0 = or i32 %b_pre_blk, %ru_pre_blk
  %pre_dead = icmp ne i32 %pre_dead0, 0
  br i1 %pre_dead, label %m_gen_init, label %m_try_nvdb

m_try_nvdb:
  %nv_dt_rc = call i32 @pbrt_medium_nvdb_delta_track_achrom(ptr %med_ptr, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, float %um0, ptr %tile_acc_d, ptr %rng, ptr %dt_t_a, ptr %dt_rl_a, ptr %dt_g_a)
  switch i32 %nv_dt_rc, label %m_gen_init [
    i32 0, label %m_nv_unsc
    i32 1, label %m_nv_sca
    i32 2, label %item_next
  ]

m_nv_unsc:
  %rl_nv_sc = load float, ptr %dt_rl_a, align 4
  %vrl_nv_sc = call <4 x float> @wf_splat4(float %rl_nv_sc)
  %rl_nv_unsc = fmul contract nsz <4 x float> %rl0, %vrl_nv_sc
  store <4 x float> %rl_nv_unsc, ptr %rl_p, align 16
  br i1 %is_hit, label %unsc_hit, label %unsc_miss

m_nv_sca:
  %hit_md_nv = icmp sge i32 %depth, %max_depth
  br i1 %hit_md_nv, label %item_next, label %m_nv_sca_ok
m_nv_sca_ok:
  %d1_nv = add nsw i32 %depth, 1
  %mt_nv = load float, ptr %dt_t_a, align 4
  %g_nv = load float, ptr %dt_g_a, align 4
  br label %sca_nee

m_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_ptr, %struct.Vec3f %ro, %struct.Vec3f %rd_n, float %tmax_m, <4 x float> %lams, ptr %iter, ptr %mcache, i32 1)
  br label %seg_loop

seg_loop:
  %Tm_s = phi <4 x float> [ %one4, %m_gen_init ], [ %Tm_z, %zero_maj ], [ %Tm_end, %seg_end ]
  %tm_unif_s = phi i1 [ true, %m_gen_init ], [ %tm_unif_z, %zero_maj ], [ %tm_unif_end, %seg_end ]
  %L_s = phi <4 x float> [ %L0, %m_gen_init ], [ %L_s, %zero_maj ], [ %L_in, %seg_end ]
  %b_s = phi <4 x float> [ %b0, %m_gen_init ], [ %b_s, %zero_maj ], [ %b_in, %seg_end ]
  %ru_s = phi <4 x float> [ %ru0, %m_gen_init ], [ %ru_s, %zero_maj ], [ %ru_in, %seg_end ]
  %rl_s = phi <4 x float> [ %rl0, %m_gen_init ], [ %rl_s, %zero_maj ], [ %rl_in, %seg_end ]
  %um_s = phi float [ %um0, %m_gen_init ], [ %um_s, %zero_maj ], [ %um_n, %seg_end ]

  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %st0 = extractvalue %struct.MajorantSeg %seg, 0
  %st1 = extractvalue %struct.MajorantSeg %seg, 1
  %smaj = extractvalue %struct.MajorantSeg %seg, 2
  %sv = extractvalue %struct.MajorantSeg %seg, 3
  %sok = icmp ne i32 %sv, 0
  br i1 %sok, label %chk_maj, label %unscattered

chk_maj:
  %mj0 = extractelement <4 x float> %smaj, i32 0
  %m_achrom = call i1 @wf_spec4_is_achrom(<4 x float> %smaj)
  %mjz = fcmp ole float %mj0, 0.0
  br i1 %mjz, label %zero_maj_chk, label %seg_prep

zero_maj_chk:
  br i1 %m_achrom, label %zero_maj, label %zero_maj_chr
zero_maj_chr:
  %dtz = fsub contract nsz float %st1, %st0
  %ez = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dtz)
  %Tm_zc = fmul contract nsz <4 x float> %Tm_s, %ez
  br label %zero_maj
zero_maj:
  %Tm_z = phi <4 x float> [ %Tm_s, %zero_maj_chk ], [ %Tm_zc, %zero_maj_chr ]
  %tm_unif_z = phi i1 [ %tm_unif_s, %zero_maj_chk ], [ false, %zero_maj_chr ]
  br label %seg_loop

seg_prep:
  %inv_mj0 = fdiv float 1.0, %mj0
  br label %in_loop

in_loop:
  %tc = phi float [ %st0, %seg_prep ], [ %tn, %null_cont ]
  %Tm_in = phi <4 x float> [ %Tm_s, %seg_prep ], [ %one4, %null_cont ]
  %tm_unif_in = phi i1 [ %tm_unif_s, %seg_prep ], [ true, %null_cont ]
  %L_in = phi <4 x float> [ %L_s, %seg_prep ], [ %L_em, %null_cont ]
  %b_in = phi <4 x float> [ %b_s, %seg_prep ], [ %b_nl, %null_cont ]
  %ru_in = phi <4 x float> [ %ru_s, %seg_prep ], [ %ru_nl, %null_cont ]
  %rl_in = phi <4 x float> [ %rl_s, %seg_prep ], [ %rl_nl, %null_cont ]
  %uin = phi float [ %um_s, %seg_prep ], [ %um_n, %null_cont ]

  %dt = call float @wf_sample_exp_inv(float %uin, float %inv_mj0)
  %tn = fadd contract nsz float %tc, %dt
  %um_n = call float @lml_rng_uniform_f32(ptr %rng)
  %in_s = fcmp olt float %tn, %st1
  br i1 %in_s, label %ev, label %seg_end_chk

ev:
  %bblk = call i32 @pbrt_spec_is_black(<4 x float> %b_in)
  %is_bb = icmp ne i32 %bblk, 0
  br i1 %is_bb, label %term_Lin, label %ev_tm

term_Lin:
  store <4 x float> %L_in, ptr %L_p, align 16
  br label %item_next

ev_tm:
  br i1 %m_achrom, label %sample_pt, label %ev_exp
ev_exp:
  %dta = fsub contract nsz float %tn, %tc
  %ea = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dta)
  %Tm_ev_c = fmul contract nsz <4 x float> %Tm_in, %ea
  br label %sample_pt

sample_pt:
  %Tm_ev = phi <4 x float> [ %Tm_in, %ev_tm ], [ %Tm_ev_c, %ev_exp ]
  %ev_unif = and i1 %m_achrom, %tm_unif_in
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
  br i1 %do_em, label %add_em, label %pick_ev

add_em:
  br i1 %ev_unif, label %em_fast, label %em_gen
em_fast:
  %re_avg_f = call float @pbrt_spec_avg(<4 x float> %ru_in)
  %reok_f = fcmp ogt float %re_avg_f, 0.0
  br i1 %reok_f, label %em_fast_acc, label %pick_ev
em_fast_acc:
  %em_sc_f = fdiv float %inv_mj0, %re_avg_f
  %vem_sc_f = call <4 x float> @wf_splat4(float %em_sc_f)
  %em0_f = fmul contract nsz <4 x float> %b_in, %sa
  %em1_f = fmul contract nsz <4 x float> %em0_f, %le
  %em2_f = fmul contract nsz <4 x float> %em1_f, %vem_sc_f
  %L_em_f = fadd contract nsz <4 x float> %L_in, %em2_f
  br label %pick_ev
em_gen:
  %tme0 = extractelement <4 x float> %Tm_ev, i32 0
  %pem = fmul contract nsz float %mj0, %tme0
  %peok = fcmp ogt float %pem, 0.0
  br i1 %peok, label %em_calc, label %pick_ev
em_calc:
  %vpem = call <4 x float> @wf_splat4(float %pem)
  %bp0 = fmul contract nsz <4 x float> %b_in, %Tm_ev
  %bp = fdiv <4 x float> %bp0, %vpem
  %re0 = fmul contract nsz <4 x float> %ru_in, %smaj
  %re1 = fmul contract nsz <4 x float> %re0, %Tm_ev
  %re = fdiv <4 x float> %re1, %vpem
  %re_avg = call float @pbrt_spec_avg(<4 x float> %re)
  %reok = fcmp ogt float %re_avg, 0.0
  br i1 %reok, label %em_acc, label %pick_ev
em_acc:
  %vre = call <4 x float> @wf_splat4(float %re_avg)
  %em0 = fmul contract nsz <4 x float> %bp, %sa
  %em1 = fmul contract nsz <4 x float> %em0, %le
  %em2 = fdiv <4 x float> %em1, %vre
  %L_em_v = fadd contract nsz <4 x float> %L_in, %em2
  br label %pick_ev

pick_ev:
  %L_em = phi <4 x float> [ %L_in, %sample_pt ], [ %L_in, %em_fast ], [ %L_em_f, %em_fast_acc ], [ %L_in, %em_gen ], [ %L_in, %em_calc ], [ %L_em_v, %em_acc ]
  %sa0 = extractelement <4 x float> %sa, i32 0
  %ss0 = extractelement <4 x float> %ss, i32 0
  %pa = fmul contract nsz float %sa0, %inv_mj0
  %ps = fmul contract nsz float %ss0, %inv_mj0
  %pas = fadd contract nsz float %pa, %ps
  %pn0 = fsub contract nsz float 1.0, %pas
  %pn_pos = fcmp ogt float %pn0, 0.0
  %pn = select i1 %pn_pos, float %pn0, float 0.0
  %ptot = fadd contract nsz float %pas, %pn
  %uev = call float @lml_rng_uniform_f32(ptr %rng)
  %usc = fmul contract nsz float %uev, %ptot

  %is_abs = fcmp olt float %usc, %pa
  br i1 %is_abs, label %term_Lem, label %chk_sca

term_Lem:
  store <4 x float> %L_em, ptr %L_p, align 16
  br label %item_next

chk_sca:
  %is_sca = fcmp olt float %usc, %pas
  br i1 %is_sca, label %do_sca, label %do_null

do_sca:
  store <4 x float> %L_em, ptr %L_p, align 16
  %hmd = icmp sge i32 %depth, %max_depth
  br i1 %hmd, label %item_next, label %sca_ok
sca_ok:
  %d1 = add nsw i32 %depth, 1
  br i1 %ev_unif, label %sca_fast, label %sca_gen
sca_fast:
  %ss0_ok = fcmp ogt float %ss0, 0.0
  br i1 %ss0_ok, label %sca_fast_ok, label %item_next
sca_fast_ok:
  %inv_ss0 = fdiv float 1.0, %ss0
  %viss0 = call <4 x float> @wf_splat4(float %inv_ss0)
  %srat_f = fmul contract nsz <4 x float> %ss, %viss0
  br label %sca_upd
sca_gen:
  %tms0 = extractelement <4 x float> %Tm_ev, i32 0
  %psc = fmul contract nsz float %tms0, %ss0
  %psok = fcmp ogt float %psc, 0.0
  br i1 %psok, label %sca_gen_ok, label %item_next
sca_gen_ok:
  %vpsc = call <4 x float> @wf_splat4(float %psc)
  %tmss = fmul contract nsz <4 x float> %Tm_ev, %ss
  %srat_g = fdiv <4 x float> %tmss, %vpsc
  br label %sca_upd
sca_upd:
  %srat = phi <4 x float> [ %srat_f, %sca_fast_ok ], [ %srat_g, %sca_gen_ok ]
  %b_sc = fmul contract nsz <4 x float> %b_in, %srat
  %ru_sc = fmul contract nsz <4 x float> %ru_in, %srat
  %bsb = call i32 @pbrt_spec_is_black(<4 x float> %b_sc)
  %rsb = call i32 @pbrt_spec_is_black(<4 x float> %ru_sc)
  %dead0 = or i32 %bsb, %rsb
  %dead = icmp ne i32 %dead0, 0
  br i1 %dead, label %item_next, label %sca_nee

sca_nee:
  %mt_sca = phi float [ %tn, %sca_upd ], [ %mt_nv, %m_nv_sca_ok ]
  %gm_sca = phi float [ %gm, %sca_upd ], [ %g_nv, %m_nv_sca_ok ]
  %b_sc_f = phi <4 x float> [ %b_sc, %sca_upd ], [ %b0, %m_nv_sca_ok ]
  %ru_sc_f = phi <4 x float> [ %ru_sc, %sca_upd ], [ %ru0, %m_nv_sca_ok ]
  %d1_f = phi i32 [ %d1, %sca_upd ], [ %d1_nv, %m_nv_sca_ok ]
  %mdp_s = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd_n, float %mt_sca)
  %mpt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %mdp_s)
  %wo_m = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd_n)
  %has_l0 = icmp sgt i32 %n_lights, 0
  %has_l1 = icmp ne ptr %lights, null
  %has_l = and i1 %has_l0, %has_l1
  br i1 %has_l, label %med_nee_q, label %med_phase

med_nee_q:
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %lid = call i32 @pbrt_light_sampler_sample(ptr %lsamp, %struct.Vec3f %mpt, %struct.Vec3f zeroinitializer, float %u_ls, ptr %p_l_a)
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
  %lt_k = load i32, ptr %lt, align 4
  %lt_is_a = icmp eq i32 %lt_k, 3
  br i1 %lt_is_a, label %med_nee_ult, label %med_nee_go
med_nee_ult:
  %u_lt_a = call float @pbrt_sampler_get_1d(ptr %samp)
  br label %med_nee_go
med_nee_go:
  %u_lt = phi float [ 0.0, %med_nee_li ], [ %u_lt_a, %med_nee_ult ]
  %ls = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %mpt, %struct.Vec3f zeroinitializer, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, i32 1)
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
  %num0 = fmul contract nsz <4 x float> %b_sc_f, %vphv
  %num = fmul contract nsz <4 x float> %num0, %ls_L
  %pl_tot = fmul contract nsz float %p_l, %ls_pdf
  %srd = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ls_pl, %struct.Vec3f %mpt)
  %nsh = load i32, ptr %n_sh_p, align 4
  %nsh1 = add nuw nsw i32 %nsh, 1
  store i32 %nsh1, ptr %n_sh_p, align 4
  %nsh64 = sext i32 %nsh to i64
  %sh = getelementptr inbounds %struct.WfShadowItem, ptr %sh_q, i64 %nsh64
  %f0 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 3
  %f4 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 4
  %f5 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 5
  %f6 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 6
  %f7 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 7
  %f8 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 8
  %f9 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 9
  %f10 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 10
  store i32 %pid, ptr %f0, align 4
  store %struct.Vec3f %mpt, ptr %f1, align 4
  store %struct.Vec3f %srd, ptr %f2, align 4
  store float 0x3FEFFF2E40000000, ptr %f3, align 4
  store i32 %med_id, ptr %f4, align 4
  store %struct.Vec3f %ls_pl, ptr %f5, align 4
  store <4 x float> %num, ptr %f6, align 16
  store <4 x float> %ru_sc_f, ptr %f7, align 16
  store float %pl_tot, ptr %f8, align 4
  store float %phv, ptr %f9, align 4
  store i32 %ls_dl, ptr %f10, align 4
  br label %med_phase

med_phase:
  %u_ph = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %pdf_ph = call float @pbrt_hg_sample(%struct.Vec3f %wo_m, float %gm_sca, %struct.Vec2f %u_ph, ptr %wi_ph_a)
  %ok_ph = fcmp ogt float %pdf_ph, 0.0
  br i1 %ok_ph, label %med_push_next, label %item_next

med_push_next:
  %wi_sc = load %struct.Vec3f, ptr %wi_ph_a, align 4
  %vph = call <4 x float> @wf_splat4(float %pdf_ph)
  %rl_sc = fdiv <4 x float> %ru_sc_f, %vph
  store <4 x float> %b_sc_f, ptr %b_p, align 16
  store <4 x float> %ru_sc_f, ptr %ru_p, align 16
  store <4 x float> %rl_sc, ptr %rl_p, align 16
  store i32 2, ptr %sp_p, align 4 ; spec_b=0, any_non_spec=1 (bit 1)
  store i32 %d1_f, ptr %dp_p, align 4
  store i32 0, ptr %nc_p, align 4
  store %struct.Vec3f %mpt, ptr %pp_p, align 4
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
  %stn = fadd contract nsz <4 x float> %sa, %ss
  br i1 %ev_unif, label %null_fast, label %null_gen
null_fast:
  ; Zero-density null step with uniform T_maj & achromatic majorant: b/r_u/r_l unchanged!
  %st_eq0 = fcmp oeq <4 x float> %stn, zeroinitializer
  %st_eq0_b = bitcast <4 x i1> %st_eq0 to i4
  %st_all0 = icmp eq i4 %st_eq0_b, -1
  br i1 %st_all0, label %null_chk_alive, label %null_fast_nz
null_fast_nz:
  %sn_f0 = fsub contract nsz <4 x float> %smaj, %stn
  %sn_f = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn_f0)
  %sn0_f = extractelement <4 x float> %sn_f, i32 0
  %sn0_ok = fcmp ogt float %sn0_f, 0.0
  br i1 %sn0_ok, label %null_fast_upd, label %term_Lem
null_fast_upd:
  %inv_sn0 = fdiv float 1.0, %sn0_f
  %visn0 = call <4 x float> @wf_splat4(float %inv_sn0)
  %rsn_f = fmul contract nsz <4 x float> %sn_f, %visn0
  %mj_sn_sc = fmul contract nsz float %mj0, %inv_sn0
  %vmj_sn = call <4 x float> @wf_splat4(float %mj_sn_sc)
  %b_nl_f = fmul contract nsz <4 x float> %b_in, %rsn_f
  %ru_nl_f = fmul contract nsz <4 x float> %ru_in, %rsn_f
  %rl_nl_f = fmul contract nsz <4 x float> %rl_in, %vmj_sn
  br label %null_chk_alive

null_gen:
  %sn0 = fsub contract nsz <4 x float> %smaj, %stn
  %sn = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn0)
  %tmn0 = extractelement <4 x float> %Tm_ev, i32 0
  %sn_c0 = extractelement <4 x float> %sn, i32 0
  %pnl = fmul contract nsz float %tmn0, %sn_c0
  %pnlok = fcmp ogt float %pnl, 0.0
  br i1 %pnlok, label %null_upd, label %term_Lem
null_upd:
  %vpnl = call <4 x float> @wf_splat4(float %pnl)
  %tmsn = fmul contract nsz <4 x float> %Tm_ev, %sn
  %tmmj = fmul contract nsz <4 x float> %Tm_ev, %smaj
  %rsn = fdiv <4 x float> %tmsn, %vpnl
  %rmj = fdiv <4 x float> %tmmj, %vpnl
  %b_nl_g = fmul contract nsz <4 x float> %b_in, %rsn
  %ru_nl_g = fmul contract nsz <4 x float> %ru_in, %rsn
  %rl_nl_g = fmul contract nsz <4 x float> %rl_in, %rmj
  br label %null_chk_alive

null_chk_alive:
  %b_nl = phi <4 x float> [ %b_in, %null_fast ], [ %b_nl_f, %null_fast_upd ], [ %b_nl_g, %null_upd ]
  %ru_nl = phi <4 x float> [ %ru_in, %null_fast ], [ %ru_nl_f, %null_fast_upd ], [ %ru_nl_g, %null_upd ]
  %rl_nl = phi <4 x float> [ %rl_in, %null_fast ], [ %rl_nl_f, %null_fast_upd ], [ %rl_nl_g, %null_upd ]
  %bnb = call i32 @pbrt_spec_is_black(<4 x float> %b_nl)
  %rnb = call i32 @pbrt_spec_is_black(<4 x float> %ru_nl)
  %nd0 = or i32 %bnb, %rnb
  %nd = icmp ne i32 %nd0, 0
  br i1 %nd, label %term_Lem, label %null_cont
null_cont:
  br label %in_loop

seg_end_chk:
  br i1 %m_achrom, label %seg_end, label %seg_end_chr
seg_end_chr:
  %dte = fsub contract nsz float %st1, %tc
  %ee = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dte)
  %Tm_end_c = fmul contract nsz <4 x float> %Tm_in, %ee
  br label %seg_end
seg_end:
  %Tm_end = phi <4 x float> [ %Tm_in, %seg_end_chk ], [ %Tm_end_c, %seg_end_chr ]
  %tm_unif_end = phi i1 [ %tm_unif_in, %seg_end_chk ], [ false, %seg_end_chr ]
  br label %seg_loop

unscattered:
  store <4 x float> %L_s, ptr %L_p, align 16
  br i1 %tm_unif_s, label %unsc_fast, label %unsc_chr

unsc_fast:
  store <4 x float> %b_s, ptr %b_p, align 16
  store <4 x float> %ru_s, ptr %ru_p, align 16
  store <4 x float> %rl_s, ptr %rl_p, align 16
  br i1 %is_hit, label %unsc_hit, label %unsc_miss

unsc_chr:
  %tmu0 = extractelement <4 x float> %Tm_s, i32 0
  %tmuz = fcmp ule float %tmu0, 0.0
  br i1 %tmuz, label %item_next, label %unsc_upd

unsc_upd:
  %vtmu = call <4 x float> @wf_splat4(float %tmu0)
  %urat = fdiv <4 x float> %Tm_s, %vtmu
  %bu = fmul contract nsz <4 x float> %b_s, %urat
  %ruu = fmul contract nsz <4 x float> %ru_s, %urat
  %rlu = fmul contract nsz <4 x float> %rl_s, %urat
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
  %rd = load %struct.Vec3f, ptr %rd_p, align 4
  br label %inf_loop

inf_loop:
  %ii = phi i32 [ 0, %step ], [ %ii1, %inf_next ]
  %Lc = phi <4 x float> [ %L0, %step ], [ %Lc1, %inf_next ]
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
  %Le = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %rd, <4 x float> %lams)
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
  %lpdf = call float @pbrt_light_pdf_li(ptr %ilt, %struct.Vec3f %prev_p, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n, %struct.Vec3f %rd, i32 1)
  %pdfl = fmul float %pl, %lpdf
  %vpl = call <4 x float> @wf_splat4(float %pdfl)
  %rlw = fmul <4 x float> %rl, %vpl
  %rsum = fadd <4 x float> %ru, %rlw
  %den1 = call float @pbrt_spec_avg(<4 x float> %rsum)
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
  store <4 x float> %Lc, ptr %L_p, align 16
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

define internal void @wf_stage_eval_materials(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %states, ptr noalias captures(none) %hit_q, i32 %n_hit, ptr noalias writeonly captures(none) %sh_q, ptr noalias captures(none) %n_sh_p, ptr noalias writeonly captures(none) %next_q, ptr noalias captures(none) %n_next_p, float %diff_scale, ptr readonly captures(none) %cam_md) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %stmax_a = alloca float, align 4
  %spdf_a = alloca float, align 4
  %b_counts = alloca [12 x i32], align 16
  %h_kinds = alloca [64 x i8], align 16
  %h_order = alloca [64 x i32], align 16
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

  ; Propagate incoming ray's active medium if hit surface had no MediumInterface (in_m < 0 && out_m < 0)
  %si_inm_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 13
  %si_outm_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 14
  %si_inm = load i32, ptr %si_inm_p, align 4
  %si_outm = load i32, ptr %si_outm_p, align 4
  %inm_neg = icmp slt i32 %si_inm, 0
  %outm_neg = icmp slt i32 %si_outm, 0
  %no_mi_hit = and i1 %inm_neg, %outm_neg
  br i1 %no_mi_hit, label %hit_prop_med, label %hit_med_ready
hit_prop_med:
  store i32 %hit_med, ptr %si_inm_p, align 4
  store i32 %hit_med, ptr %si_outm_p, align 4
  br label %hit_med_ready
hit_med_ready:

  %pid64 = sext i32 %pid to i64
  %st = getelementptr %struct.WfPathState, ptr %states, i64 %pid64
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
  %null_cnt = load i32, ptr %nc_p, align 4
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
  %mat_id0 = load i32, ptr %simat_p, align 4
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
  %Le_al = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec3f %si_wo, <4 x float> %lams)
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
  %prev_n_al = load %struct.Vec3f, ptr %pn_p, align 4
  %pla = call float @pbrt_light_sampler_pmf(ptr %lsamp, %struct.Vec3f %prev_p, %struct.Vec3f %prev_n_al, i32 %al_id)
  %lpdfa = call float @pbrt_light_pdf_li(ptr %alt, %struct.Vec3f %prev_p, %struct.Vec3f %si_p, %struct.Vec3f %si_n, %struct.Vec3f %rd, i32 1)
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
  %mok1 = icmp sge i32 %mat_id0, 0
  %mok2 = icmp slt i32 %mat_id0, %n_mats
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %chk_mk, label %chk_nc
chk_mk:
  %m64_0 = sext i32 %mat_id0 to i64
  %mp0 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_0
  %mk0 = load i32, ptr %mp0, align 4
  %is_mix = icmp eq i32 %mk0, 9
  %is_mix_e = call i1 @llvm.expect.i1(i1 %is_mix, i1 false)
  br i1 %is_mix_e, label %resolve_mix, label %after_mix
resolve_mix:
  %mat_id_rm = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 %n_mats, i32 %mat_id0, ptr %textures, ptr %si)
  %rm_ok0 = icmp sge i32 %mat_id_rm, 0
  %rm_ok1 = icmp slt i32 %mat_id_rm, %n_mats
  %rm_ok = and i1 %rm_ok0, %rm_ok1
  br i1 %rm_ok, label %resolve_mix_ok, label %chk_nc
resolve_mix_ok:
  %m64_rm = sext i32 %mat_id_rm to i64
  %mp_rm = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64_rm
  %mk_rm = load i32, ptr %mp_rm, align 4
  br label %after_mix
after_mix:
  %mat_id = phi i32 [ %mat_id0, %chk_mk ], [ %mat_id_rm, %resolve_mix_ok ]
  %mp = phi ptr [ %mp0, %chk_mk ], [ %mp_rm, %resolve_mix_ok ]
  %mk = phi i32 [ %mk0, %chk_mk ], [ %mk_rm, %resolve_mix_ok ]
  %is_if = icmp eq i32 %mk, 6
  br i1 %is_if, label %chk_nc, label %chk_depth
chk_nc:
  %nc_ok = icmp slt i32 %null_cnt, 64
  br i1 %nc_ok, label %iface_push, label %next
iface_push:
  %nc1 = add i32 %null_cnt, 1
  store i32 %nc1, ptr %nc_p, align 4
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
  %has_tex = or i1 %ht012, %has_bmp0
  %want_uvd = and i1 %has_tex, %has_wf_diffs
  br i1 %want_uvd, label %wf_calc_uvd, label %wf_after_uvd
wf_calc_uvd:
  %uvd_w = call <4 x float> @pbrt_si_compute_uv_diffs_approx(ptr %cam_wf, ptr %cam_md, float %diff_scale, ptr %si)
  br label %wf_after_uvd
wf_after_uvd:
  %uv_diffs = phi <4 x float> [ zeroinitializer, %wf_after_term_sec ], [ %uvd_w, %wf_calc_uvd ]
  %has_bmp = call i1 @llvm.expect.i1(i1 %has_bmp0, i1 false)
  br i1 %has_bmp, label %do_bump, label %after_bump
do_bump:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, <4 x float> %uv_diffs)
  br label %after_bump
after_bump:
  %sins_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %sidu_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_ns = load %struct.Vec3f, ptr %sins_p, align 4
  %si_dpdu = load %struct.Vec3f, ptr %sidu_p, align 4
  %depth1 = add nsw i32 %depth, 1
  %hl0 = icmp sgt i32 %n_lights, 0
  %hl1 = icmp ne ptr %lights, null
  %hl = and i1 %hl0, %hl1
  %isd_i = call i32 @wf_mat_is_pure_delta_fast(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %mk, i32 %do_reg)
  %notd = icmp eq i32 %isd_i, 0
  %rnee = and i1 %hl, %notd
  br i1 %rnee, label %nee_sample, label %do_bsdf

nee_sample:
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %lid = call i32 @pbrt_light_sampler_sample(ptr %lsamp, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, float %u_ls, ptr %p_l_a)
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
  %lt_k = load i32, ptr %lt, align 4
  %lt_is_a = icmp eq i32 %lt_k, 3
  br i1 %lt_is_a, label %nee_ult, label %nee_go
nee_ult:
  %u_lt_a = call float @pbrt_sampler_get_1d(ptr %samp)
  br label %nee_go
nee_go:
  %u_lt = phi float [ 0.0, %nee_li ], [ %u_lt_a, %nee_ult ]
  %ls = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, i32 1)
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
  %fb = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0, i32 %do_reg, ptr %spdf_a)
  %cosb = call float @pbrt_vec3_abs_dot(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcb = call <4 x float> @wf_splat4(float %cosb)
  %fhat = fmul <4 x float> %fb, %vcb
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
  %spdf1 = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 %do_reg)
  br label %nee_push
nee_push:
  %spdf = phi float [ 0.0, %nee_pdf_chk ], [ %spdf0, %nee_pdf_load ], [ %spdf1, %nee_pdf_fb ]
  %sray = call %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %ls_pl, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %smed = extractvalue %struct.Ray %sray, 3
  %stm = load float, ptr %stmax_a, align 4
  %num0 = fmul <4 x float> %beta, %fhat
  %num = fmul <4 x float> %num0, %ls_L
  %pl_tot = fmul float %p_l, %ls_pdf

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
  %sf5 = getelementptr %struct.WfShadowItem, ptr %sh, i64 0, i32 5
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
  store %struct.Vec3f %ls_pl, ptr %sf5, align 4
  store <4 x float> %num, ptr %sf6, align 16
  store <4 x float> %ru, ptr %sf7, align 16
  store float %pl_tot, ptr %sf8, align 4
  store float %spdf, ptr %sf9, align 4
  store i32 %ls_dl, ptr %sf10, align 4
  br label %do_bsdf

do_bsdf:
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0, i32 %do_reg)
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
  %cosw = call float @pbrt_vec3_abs_dot(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %fac = fdiv float %cosw, %bs_pdf
  %vfac = call <4 x float> @wf_splat4(float %fac)
  %bu0 = fmul contract nsz <4 x float> %beta, %bs_f
  %beta_up = fmul contract nsz <4 x float> %bu0, %vfac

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
  %mpdf_p = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dpdu, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, <4 x float> %lams, i32 %do_reg)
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
  %eta2 = fmul contract nsz float %bs_eta, %bs_eta
  %es_tr = fmul contract nsz float %eta_sc, %eta2
  %es_new = select i1 %istr, float %es_tr, float %eta_sc

  ; Russian Roulette (keep u_rr sampler draw unconditional for stream parity)
  %u_rr = call float @pbrt_sampler_get_1d(ptr %samp)
  %gtd1 = icmp sgt i32 %depth1, 1
  br i1 %gtd1, label %rr_chk_ru, label %push_surf
rr_chk_ru:
  %ru_avg = call float @pbrt_spec_avg(<4 x float> %ru)
  %rupos = fcmp ogt float %ru_avg, 0.0
  br i1 %rupos, label %chk_rr, label %push_surf
chk_rr:
  %rrsc = fdiv float %es_new, %ru_avg
  %vrrsc = call <4 x float> @wf_splat4(float %rrsc)
  %rrb = fmul contract nsz <4 x float> %beta_up, %vrrsc
  %rrmax = call float @wf_spec4_max(<4 x float> %rrb)
  %dorr = fcmp olt float %rrmax, 1.0
  br i1 %dorr, label %run_rr, label %push_surf
run_rr:
  %q0 = fsub contract nsz float 1.0, %rrmax
  %q_ge0 = fcmp oge float %q0, 0.0
  %q1 = select i1 %q_ge0, float %q0, float 0.0
  %q_le1 = fcmp ole float %q1, 1.0
  %q = select i1 %q_le1, float %q1, float 1.0
  %kill = fcmp ult float %u_rr, %q
  br i1 %kill, label %next, label %surv_rr
surv_rr:
  %omq = fsub contract nsz float 1.0, %q
  %omq_bad = fcmp ule float %omq, 0.0
  br i1 %omq_bad, label %next, label %surv_rr_ok
surv_rr_ok:
  %iomq = fdiv float 1.0, %omq
  %vomq = call <4 x float> @wf_splat4(float %iomq)
  %beta_rr = fmul contract nsz <4 x float> %beta_up, %vomq
  br label %push_surf

push_surf:
  %beta_fin = phi <4 x float> [ %beta_up, %aft_rl ], [ %beta_up, %rr_chk_ru ], [ %beta_up, %chk_rr ], [ %beta_rr, %surv_rr_ok ]
  store <4 x float> %beta_fin, ptr %b_p, align 16
  store <4 x float> %rl_new, ptr %rl_p, align 16
  store float %es_new, ptr %es_p, align 4
  store i32 %sp_new, ptr %sp_p, align 4
  store i32 %depth1, ptr %dp_p, align 4
  store i32 0, ptr %nc_p, align 4
  store %struct.Vec3f %si_p, ptr %pp_p, align 4
  store %struct.Vec3f %si_ns, ptr %pn_p, align 4

  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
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

define internal void @wf_stage_trace_shadows(ptr noalias readonly captures(none) %sc, ptr noalias captures(none) %states, ptr noalias readonly captures(none) %sh_q, i32 %n_sh, i32 %has_iface, ptr noalias captures(none) %tile_acc_d, ptr noalias captures(none) %tile_acc_t, ptr noalias captures(none) %tile_acc_med) nounwind {
entry:
  %s_si = alloca %struct.SurfaceInteraction, align 16
  %iter = alloca %struct.MajorantIter, align 16
  %mcache = alloca %struct.MedRayCache, align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %ltmax_a = alloca float, align 4
  %rt_tr_a = alloca float, align 4
  %rt_rl_a = alloca float, align 4
  %rt_ru_a = alloca float, align 4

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
  %f5 = getelementptr inbounds %struct.WfShadowItem, ptr %sh, i64 0, i32 5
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
  %ls_pl = load %struct.Vec3f, ptr %f5, align 4
  %Ld_num = load <4 x float>, ptr %f6, align 16
  %r_p = load <4 x float>, ptr %f7, align 16
  %p_light = load float, ptr %f8, align 4
  %scat_pdf = load float, ptr %f9, align 4
  %is_dl_i = load i32, ptr %f10, align 4

  %pid64 = sext i32 %pid to i64
  %st = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %pid64
  %swl_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 3
  %L_p = getelementptr inbounds %struct.WfPathState, ptr %st, i64 0, i32 4
  %swl = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  br i1 %has_media, label %vol_sh, label %fast_sh

; --- Fast Surface-Only Shadow Path (direct BVH when has_iface == 0) ---
fast_sh:
  br i1 %no_iface, label %fast_sh_bvh, label %fast_sh_if
fast_sh_bvh:
  %occ_b = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %lro0, %struct.Vec3f %lrd0, float %ltm0)
  br label %fast_sh_join
fast_sh_if:
  %occ_i = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %lro0, %struct.Vec3f %lrd0, float %ltm0, i32 %has_iface)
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
  %ltm = phi float [ %ltm0, %vol_sh ], [ %ltm_n, %tr_adv_spawn ]
  %T_ray = phi <4 x float> [ %one4, %vol_sh ], [ %T_after_med, %tr_adv_spawn ]
  %rl_t = phi <4 x float> [ %one4, %vol_sh ], [ %rl_after_med, %tr_adv_spawn ]
  %ru_t = phi <4 x float> [ %one4, %vol_sh ], [ %ru_after_med, %tr_adv_spawn ]
  %tr_cnt = phi i32 [ 0, %vol_sh ], [ %tr_cnt1, %tr_adv_spawn ]
  %rng_ok = phi i1 [ false, %vol_sh ], [ %rng_after_med, %tr_adv_spawn ]

  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %lrd)
  %dok = fcmp ogt float %d2, 0.0
  %cok = icmp slt i32 %tr_cnt, 64
  %gotr = and i1 %dok, %cok
  br i1 %gotr, label %tr_isect, label %tr_done

tr_isect:
  %shit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %lro, %struct.Vec3f %lrd, float %ltm, ptr %s_si)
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
  %st_fp = getelementptr inbounds %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 8
  %st_hit = load float, ptr %st_fp, align 4
  %seg_tmax_r = select i1 %is_shit, float %st_hit, float %ltm
  %dlen = call float @llvm.sqrt.f32(float %d2)
  %dlen_bad = fcmp ule float %dlen, 0.0
  br i1 %dlen_bad, label %next, label %rt_med_ok
rt_med_ok:
  br i1 %rng_ok, label %rt_med_go, label %rt_seed_rng
rt_seed_rng:
  %ho = call i64 @wf_hash_vec3(%struct.Vec3f %lro0)
  %hd = call i64 @wf_hash_vec3(%struct.Vec3f %lrd0)
  call void @lml_rng_set_sequence(ptr %rng, i64 %ho, i64 %hd)
  br label %rt_med_go
rt_med_go:
  %inv_dl = fdiv float 1.0, %dlen
  %lrd_u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lrd, float %inv_dl)
  %seg_tmax = fmul contract nsz float %seg_tmax_r, %dlen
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
  ; Fast path: fused register-resident achromatic NanoVDB ratio tracker
  %tr_ach = call i1 @wf_spec4_is_achrom(<4 x float> %T_ray)
  %rl_ach = call i1 @wf_spec4_is_achrom(<4 x float> %rl_t)
  %ru_ach = call i1 @wf_spec4_is_achrom(<4 x float> %ru_t)
  %ach0 = and i1 %tr_ach, %rl_ach
  %ach_all = and i1 %ach0, %ru_ach
  br i1 %ach_all, label %rt_try_nvdb, label %rt_gen_init
rt_try_nvdb:
  %tr0_in = extractelement <4 x float> %T_ray, i32 0
  %rl0_in = extractelement <4 x float> %rl_t, i32 0
  %ru0_in = extractelement <4 x float> %ru_t, i32 0
  %nv_rt_rc = call i32 @pbrt_medium_nvdb_ratio_track_achrom(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_u, float %seg_tmax, ptr %tile_acc_d, ptr %rng, float %tr0_in, float %rl0_in, float %ru0_in, ptr %rt_tr_a, ptr %rt_rl_a, ptr %rt_ru_a)
  %nv_rt_ok = icmp ne i32 %nv_rt_rc, 0
  br i1 %nv_rt_ok, label %rt_nvdb_done, label %rt_gen_init
rt_nvdb_done:
  %tr_nv_s = load float, ptr %rt_tr_a, align 4
  %tr_nv_alive = fcmp ogt float %tr_nv_s, 0.0
  br i1 %tr_nv_alive, label %rt_nvdb_splat, label %next
rt_nvdb_splat:
  %rl_nv_s = load float, ptr %rt_rl_a, align 4
  %ru_nv_s = load float, ptr %rt_ru_a, align 4
  %Tr_nv = call <4 x float> @wf_splat4(float %tr_nv_s)
  %rl_nv = call <4 x float> @wf_splat4(float %rl_nv_s)
  %ru_nv = call <4 x float> @wf_splat4(float %ru_nv_s)
  br label %tr_after_med
rt_gen_init:
  call void @pbrt_medium_iter_init_cached(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_u, float %seg_tmax, <4 x float> %lams, ptr %iter, ptr %mcache, i32 0)
  %u_rt0 = call float @lml_rng_uniform_f32(ptr %rng)
  br label %rt_seg

rt_seg:
  %Tm_s = phi <4 x float> [ %one4, %rt_gen_init ], [ %Tm_z, %rt_zmaj ], [ %Tm_end, %rt_send ]
  %tm_unif_s = phi i1 [ true, %rt_gen_init ], [ %tm_unif_z, %rt_zmaj ], [ %tm_unif_end, %rt_send ]
  %Tr_s = phi <4 x float> [ %T_ray, %rt_gen_init ], [ %Tr_s, %rt_zmaj ], [ %Tr_in, %rt_send ]
  %rl_s = phi <4 x float> [ %rl_t, %rt_gen_init ], [ %rl_s, %rt_zmaj ], [ %rl_in, %rt_send ]
  %ru_s = phi <4 x float> [ %ru_t, %rt_gen_init ], [ %ru_s, %rt_zmaj ], [ %ru_in, %rt_send ]
  %urt_s = phi float [ %u_rt0, %rt_gen_init ], [ %urt_s, %rt_zmaj ], [ %urt_n, %rt_send ]

  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %st0 = extractvalue %struct.MajorantSeg %seg, 0
  %st1 = extractvalue %struct.MajorantSeg %seg, 1
  %smaj = extractvalue %struct.MajorantSeg %seg, 2
  %sv = extractvalue %struct.MajorantSeg %seg, 3
  %sok = icmp ne i32 %sv, 0
  br i1 %sok, label %rt_cmaj, label %rt_fin

rt_cmaj:
  %mj0 = extractelement <4 x float> %smaj, i32 0
  %is_achrom = call i1 @wf_spec4_is_achrom(<4 x float> %smaj)
  %mjz = fcmp ole float %mj0, 0.0
  br i1 %mjz, label %rt_zmaj_chk, label %rt_seg_prep

rt_zmaj_chk:
  br i1 %is_achrom, label %rt_zmaj, label %rt_zmaj_chr
rt_zmaj_chr:
  %dtz = fsub contract nsz float %st1, %st0
  %ez = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dtz)
  %Tm_zc = fmul contract nsz <4 x float> %Tm_s, %ez
  br label %rt_zmaj
rt_zmaj:
  %Tm_z = phi <4 x float> [ %Tm_s, %rt_zmaj_chk ], [ %Tm_zc, %rt_zmaj_chr ]
  %tm_unif_z = phi i1 [ %tm_unif_s, %rt_zmaj_chk ], [ false, %rt_zmaj_chr ]
  br label %rt_seg

rt_seg_prep:
  %inv_mj0 = fdiv float 1.0, %mj0
  %v_inv_mj0 = call <4 x float> @wf_splat4(float %inv_mj0)
  br label %rt_in

rt_in:
  %tc = phi float [ %st0, %rt_seg_prep ], [ %tn, %rt_cont ]
  %Tm_in = phi <4 x float> [ %Tm_s, %rt_seg_prep ], [ %one4, %rt_cont ]
  %tm_unif_in = phi i1 [ %tm_unif_s, %rt_seg_prep ], [ true, %rt_cont ]
  %Tr_in = phi <4 x float> [ %Tr_s, %rt_seg_prep ], [ %Tr_rr, %rt_cont ]
  %rl_in = phi <4 x float> [ %rl_s, %rt_seg_prep ], [ %rl_up, %rt_cont ]
  %ru_in = phi <4 x float> [ %ru_s, %rt_seg_prep ], [ %ru_up, %rt_cont ]
  %uin = phi float [ %urt_s, %rt_seg_prep ], [ %urt_n, %rt_cont ]

  %dt = call float @wf_sample_exp_inv(float %uin, float %inv_mj0)
  %tn = fadd contract nsz float %tc, %dt
  %urt_n = call float @lml_rng_uniform_f32(ptr %rng)
  %ins = fcmp olt float %tn, %st1
  br i1 %ins, label %rt_samp, label %rt_send_chk

rt_samp:
  %st_tot = call <4 x float> @pbrt_medium_sample_sigma_t_ray(ptr %med_ptr, %struct.Vec3f %lro, %struct.Vec3f %lrd_u, float %tn, <4 x float> %lams, ptr %tile_acc_d, ptr %mcache)
  %sn0 = fsub contract nsz <4 x float> %smaj, %st_tot
  %sn = call <4 x float> @pbrt_spec_clamp_zero(<4 x float> %sn0)
  %fast_rt = and i1 %is_achrom, %tm_unif_in
  br i1 %fast_rt, label %rt_upd_fast, label %rt_upd_gen

rt_upd_fast:
  %rsn_f = fmul contract nsz <4 x float> %sn, %v_inv_mj0
  %Tr_up_f = fmul contract nsz <4 x float> %Tr_in, %rsn_f
  %ru_up_f = fmul contract nsz <4 x float> %ru_in, %rsn_f
  br label %rt_rr_start

rt_upd_gen:
  br i1 %is_achrom, label %rt_gen_math, label %rt_gen_exp
rt_gen_exp:
  %dta = fsub contract nsz float %tn, %tc
  %ea = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dta)
  %Tm_he = fmul contract nsz <4 x float> %Tm_in, %ea
  br label %rt_gen_math
rt_gen_math:
  %Tm_h = phi <4 x float> [ %Tm_in, %rt_upd_gen ], [ %Tm_he, %rt_gen_exp ]
  %tm0 = extractelement <4 x float> %Tm_h, i32 0
  %prt = fmul contract nsz float %tm0, %mj0
  %pz = fcmp ule float %prt, 0.0
  br i1 %pz, label %next, label %rt_upd

rt_upd:
  %vprt = call <4 x float> @wf_splat4(float %prt)
  %tmsn = fmul contract nsz <4 x float> %Tm_h, %sn
  %tmmj = fmul contract nsz <4 x float> %Tm_h, %smaj
  %rsn = fdiv <4 x float> %tmsn, %vprt
  %rmj = fdiv <4 x float> %tmmj, %vprt
  %Tr_up_g = fmul contract nsz <4 x float> %Tr_in, %rsn
  %rl_up_g = fmul contract nsz <4 x float> %rl_in, %rmj
  %ru_up_g = fmul contract nsz <4 x float> %ru_in, %rsn
  br label %rt_rr_start

rt_rr_start:
  %Tr_up = phi <4 x float> [ %Tr_up_f, %rt_upd_fast ], [ %Tr_up_g, %rt_upd ]
  %rl_up = phi <4 x float> [ %rl_in, %rt_upd_fast ], [ %rl_up_g, %rt_upd ]
  %ru_up = phi <4 x float> [ %ru_up_f, %rt_upd_fast ], [ %ru_up_g, %rt_upd ]

  ; Division-free Ratio-tracking Russian Roulette: max(Tr) < 0.05 * avg
  %rlru = fadd contract nsz <4 x float> %rl_up, %ru_up
  %avgr = call float @pbrt_spec_avg(<4 x float> %rlru)
  %avgr_ok = fcmp ogt float %avgr, 0.0
  br i1 %avgr_ok, label %rt_rr_chk, label %next
rt_rr_chk:
  %trm = call float @wf_spec4_max(<4 x float> %Tr_up)
  %rr_thr = fmul contract nsz float 0x3FA99999A0000000, %avgr
  %drr = fcmp olt float %trm, %rr_thr
  br i1 %drr, label %rt_rr, label %rt_alive
rt_rr:
  %urr = call float @lml_rng_uniform_f32(ptr %rng)
  %krr = fcmp olt float %urr, 0.75
  br i1 %krr, label %next, label %rt_rrs
rt_rrs:
  %v4s = call <4 x float> @wf_splat4(float 4.0)
  %Tr_sc = fmul contract nsz <4 x float> %Tr_up, %v4s
  br label %rt_alive
rt_alive:
  %Tr_rr = phi <4 x float> [ %Tr_up, %rt_rr_chk ], [ %Tr_sc, %rt_rrs ]
  %tbr = call i32 @pbrt_spec_is_black(<4 x float> %Tr_rr)
  %istb = icmp ne i32 %tbr, 0
  br i1 %istb, label %next, label %rt_cont
rt_cont:
  br label %rt_in

rt_send_chk:
  br i1 %is_achrom, label %rt_send, label %rt_send_chr
rt_send_chr:
  %dte = fsub contract nsz float %st1, %tc
  %ee = call <4 x float> @wf_exp_neg_dt(<4 x float> %smaj, float %dte)
  %Tm_end_c = fmul contract nsz <4 x float> %Tm_in, %ee
  br label %rt_send
rt_send:
  %Tm_end = phi <4 x float> [ %Tm_in, %rt_send_chk ], [ %Tm_end_c, %rt_send_chr ]
  %tm_unif_end = phi i1 [ %tm_unif_in, %rt_send_chk ], [ false, %rt_send_chr ]
  br label %rt_seg

rt_fin:
  br i1 %tm_unif_s, label %rt_fin_fast, label %rt_fin_chr
rt_fin_fast:
  br label %tr_after_med
rt_fin_chr:
  %tmf0 = extractelement <4 x float> %Tm_s, i32 0
  %tmfz = fcmp ule float %tmf0, 0.0
  br i1 %tmfz, label %next, label %rt_fdiv
rt_fdiv:
  %vtmf = call <4 x float> @wf_splat4(float %tmf0)
  %trat = fdiv <4 x float> %Tm_s, %vtmf
  %Tr_fm = fmul contract nsz <4 x float> %Tr_s, %trat
  %rl_fm = fmul contract nsz <4 x float> %rl_s, %trat
  %ru_fm = fmul contract nsz <4 x float> %ru_s, %trat
  br label %tr_after_med

tr_after_med:
  %T_after_med = phi <4 x float> [ %T_ray, %chk_sh_med ], [ %Tr_nv, %rt_nvdb_splat ], [ %Tr_s, %rt_fin_fast ], [ %Tr_fm, %rt_fdiv ]
  %rl_after_med = phi <4 x float> [ %rl_t, %chk_sh_med ], [ %rl_nv, %rt_nvdb_splat ], [ %rl_s, %rt_fin_fast ], [ %rl_fm, %rt_fdiv ]
  %ru_after_med = phi <4 x float> [ %ru_t, %chk_sh_med ], [ %ru_nv, %rt_nvdb_splat ], [ %ru_s, %rt_fin_fast ], [ %ru_fm, %rt_fdiv ]
  %rng_after_med = phi i1 [ %rng_ok, %chk_sh_med ], [ true, %rt_nvdb_splat ], [ true, %rt_fin_fast ], [ true, %rt_fdiv ]
  %tbm = call i32 @pbrt_spec_is_black(<4 x float> %T_after_med)
  %istbm = icmp ne i32 %tbm, 0
  br i1 %istbm, label %next, label %chk_tr_end
chk_tr_end:
  br i1 %is_shit, label %tr_adv, label %tr_done
tr_adv:
  %sh_inm_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 13
  %sh_outm_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %s_si, i64 0, i32 14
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
  %tr_cnt1 = add nuw nsw i32 %tr_cnt, 1
  br label %tr_loop

tr_done:
  %T_fin = phi <4 x float> [ %one4, %fast_sh_join ], [ %T_ray, %tr_loop ], [ %T_after_med, %chk_tr_end ]
  %rl_f0 = phi <4 x float> [ %one4, %fast_sh_join ], [ %rl_t, %tr_loop ], [ %rl_after_med, %chk_tr_end ]
  %ru_f0 = phi <4 x float> [ %one4, %fast_sh_join ], [ %ru_t, %tr_loop ], [ %ru_after_med, %chk_tr_end ]

  %vpl = call <4 x float> @wf_splat4(float %p_light)
  %vsp = call <4 x float> @wf_splat4(float %scat_pdf)
  %rlp0 = fmul contract nsz <4 x float> %rl_f0, %r_p
  %rl_f = fmul contract nsz <4 x float> %rlp0, %vpl
  %rup0 = fmul contract nsz <4 x float> %ru_f0, %r_p
  %ru_f = fmul contract nsz <4 x float> %rup0, %vsp

  %is_dl = icmp ne i32 %is_dl_i, 0
  %rsum = fadd contract nsz <4 x float> %rl_f, %ru_f
  %mvec = select i1 %is_dl, <4 x float> %rl_f, <4 x float> %rsum
  %den = call float @pbrt_spec_avg(<4 x float> %mvec)
  %dok_f = fcmp ogt float %den, 0.0
  br i1 %dok_f, label %acc_ld, label %next

acc_ld:
  %vden = call <4 x float> @wf_splat4(float %den)
  %num_t = fmul contract nsz <4 x float> %Ld_num, %T_fin
  %ld_c = fdiv <4 x float> %num_t, %vden
  %L_old = load <4 x float>, ptr %L_p, align 16
  %L_new = fadd contract nsz <4 x float> %L_old, %ld_c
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

define internal <4 x float> @wf_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight, float %ir, float %mc) nounwind memory(read) alwaysinline {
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
  %wvec = call <4 x float> @wf_splat4(float %weight)
  %next = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %wvec, <4 x float> %v3, <4 x float> %acc)
  ret <4 x float> %next
done:
  ret <4 x float> %acc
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
  %fw = load float, ptr %p2, align 4
  %swl = load %struct.SampledWavelengths, ptr %p3, align 16
  %L = load <4 x float>, ptr %p4, align 16
  %px64 = zext nneg i32 %px to i64
  %py64 = zext nneg i32 %py to i64
  %row = mul nuw nsw i64 %py64, %fw64
  %pidx = add nuw nsw i64 %row, %px64
  %cell = getelementptr inbounds <4 x float>, ptr %film_pix, i64 %pidx
  %old_v = load <4 x float>, ptr %cell, align 4
  %new_v = call <4 x float> @wf_film_accum_sample(<4 x float> %old_v, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
  store <4 x float> %new_v, ptr %cell, align 4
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
  %raw_sq = mul i64 %cap64, ptrtoint (ptr getelementptr (%struct.WfShadowItem, ptr null, i64 1) to i64)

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
  %md_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %seed_p = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %film_w = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %fw_p = getelementptr inbounds %struct.PbrtFilm, ptr %film_w, i64 0, i32 0
  %fh_p = getelementptr inbounds %struct.PbrtFilm, ptr %film_w, i64 0, i32 1
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %max_depth = load i32, ptr %md_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  %fw_sr = load i32, ptr %fw_p, align 4
  %fh_sr = load i32, ptr %fh_p, align 4
  %max_iters = add nsw i32 %max_depth, 128
  br label %init_samp_loop

; Initialize per-lane samplers ONCE per worker (pbrt_sampler_start_pixel only updates fields 4..9)
init_samp_loop:
  %si_idx = phi i64 [ 0, %slab_ok ], [ %si_next, %init_samp_step ]
  %si_done = icmp sge i64 %si_idx, %cap64
  br i1 %si_done, label %claim_tile, label %init_samp_step
init_samp_step:
  %st_init = getelementptr inbounds %struct.WfPathState, ptr %states, i64 %si_idx
  %samp_init = getelementptr inbounds %struct.WfPathState, ptr %st_init, i64 0, i32 15
  call void @pbrt_sampler_init(ptr %samp_init, i32 %sk, i32 %spp, i32 %seed)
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
  %n_init = call i32 @wf_stage_gen_rays(ptr %sc, i32 %bx0, i32 %by0, i32 %bx1, i32 %by1, i32 %s_idx, ptr %states, ptr %ray_q0)
  br label %wf_loop

wf_loop:
  %iter_n = phi i32 [ 0, %s_start ], [ %iter1, %wf_swap ]
  %cur_q = phi ptr [ %ray_q0, %s_start ], [ %nxt_q, %wf_swap ]
  %nxt_q = phi ptr [ %ray_q1, %s_start ], [ %cur_q, %wf_swap ]
  %n_cur = phi i32 [ %n_init, %s_start ], [ %n_nxt, %wf_swap ]

  %has_r = icmp sgt i32 %n_cur, 0
  %under_c = icmp slt i32 %iter_n, %max_iters
  %go = and i1 %has_r, %under_c
  br i1 %go, label %wf_step, label %s_finish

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
  call void @wf_stage_sample_medium(ptr %sc, ptr %states, ptr %med_q, i32 %n_med, ptr %miss_q, ptr %n_miss_a, ptr %hit_q, ptr %n_hit_a, ptr %sh_q, ptr %n_sh_a, ptr %nxt_q, ptr %n_next_a, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med)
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
  call void @wf_stage_eval_materials(ptr %sc, ptr %states, ptr %hit_q, i32 %n_hit, ptr %sh_q, ptr %n_sh_a, ptr %nxt_q, ptr %n_next_a, float %diff_scale, ptr %cam_md)
  br label %aft_hit

aft_hit:
  %n_sh = load i32, ptr %n_sh_a, align 4
  %do_sh = icmp sgt i32 %n_sh, 0
  br i1 %do_sh, label %run_sh, label %wf_swap
run_sh:
  call void @wf_stage_trace_shadows(ptr %sc, ptr %states, ptr %sh_q, i32 %n_sh, i32 %has_iface, ptr %tile_acc_d, ptr %tile_acc_t, ptr %tile_acc_med)
  br label %wf_swap

wf_swap:
  %n_nxt = load i32, ptr %n_next_a, align 4
  %iter1 = add i32 %iter_n, 1
  br label %wf_loop

s_finish:
  call void @wf_stage_update_film(ptr %sc, ptr %states, i32 %n_init)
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
  %spp_wfp = getelementptr inbounds %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp_wfr = load i32, ptr %spp_wfp, align 4
  %ds_wfr = call float @pbrt_camera_diff_scale(i32 %spp_wfr)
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
  %img = alloca %struct.PbrtImage, align 8
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1

  %t0 = call i64 @lml_time_now_ns()
  call void @pbrt_render_wavefront_film(ptr %sc)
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
