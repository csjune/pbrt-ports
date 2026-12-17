; lib/integrators/ao_simple.ll -- AmbientOcclusion, SimplePath, RandomWalk,
; and LightPath Integrators (exact port of pbrt-v4 CPU integrators).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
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
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.BDPTCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f }
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32 }
%struct.AoRenderCtx = type { ptr, i32 }
%struct.LightPathCtx = type { ptr, ptr, float, i32 }

declare float @llvm.fabs.f32(float)
declare float @llvm.floor.f32(float)
declare i1 @llvm.expect.i1(i1, i1)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare i64 @lml_time_now_ns()
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @pbrt_exr_set_render_time(float)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Frame @pbrt_frame_from_z(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f) memory(none)

declare %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f) memory(none)
declare float @pbrt_cosine_hemisphere_pdf(float) memory(none)
declare %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f) memory(none)
declare %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f) memory(none)

declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float) memory(none)
declare i32 @pbrt_spec_is_black(<4 x float>) memory(none)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr readonly captures(none), <4 x float>) memory(read)
declare ptr @pbrt_colorspace_srgb() memory(read)

declare %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f)
declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)

declare i32 @pbrt_mat_is_pure_delta(ptr, i32, i32)
declare void @pbrt_apply_bump_map(ptr, i32, ptr, ptr)
declare i32 @pbrt_resolve_mix_material(ptr, i32, i32, ptr, ptr)
declare <4 x float> @pbrt_bsdf_f_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

declare <4 x float> @pbrt_light_le_ray(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare i32 @pbrt_light_sampler_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)

declare %struct.Vec2f @pbrt_filter_sample(ptr, %struct.Vec2f, ptr)
declare void @pbrt_film_alloc_splats(ptr)
declare ptr @pbrt_film_sensor_lut(ptr)
declare %struct.Vec3f @pbrt_swl_to_lut4(ptr noalias captures(none), <4 x float>, %struct.SampledWavelengths) memory(read)
declare void @pbrt_film_add_splat_f(ptr, %struct.Vec2f, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare i32 @pbrt_image_write(ptr, ptr)
declare void @lml_img_free(ptr)

; Shared helpers from lib/integrators/bdpt.ll
declare i32 @pbrt_bdpt_camera_sample_wi(ptr, %struct.Vec3f, %struct.Vec2f, ptr)
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare void @pbrt_film_scale_splats(ptr, float)
declare i32 @pbrt_scene_has_interface(ptr)
declare i32 @pbrt_shadow_occluded_ex(ptr, %struct.Vec3f, %struct.Vec3f, float, i32)

define internal i32 @ao_safe_fptosi_clamped(float %v, float %lo, float %hi) nounwind memory(none) alwaysinline {
entry:
  %ge = fcmp oge float %v, %lo
  %v1 = select i1 %ge, float %v, float %lo
  %le = fcmp ole float %v1, %hi
  %v2 = select i1 %le, float %v1, float %hi
  %iv = fptosi float %v2 to i32
  ret i32 %iv
}

define internal float @ao_correct_shading_normal(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.Vec3f %ng, %struct.Vec3f %ns) nounwind memory(none) alwaysinline {
entry:
  %won = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wo, %struct.Vec3f %ns)
  %wig = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wi, %struct.Vec3f %ng)
  %wog = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wo, %struct.Vec3f %ng)
  %win = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wi, %struct.Vec3f %ns)
  %num = fmul float %won, %wig
  %den = fmul float %wog, %win
  %ok = fcmp ogt float %den, 0.0
  %q = fdiv float %num, %den
  %r = select i1 %ok, float %q, float 0.0
  ret float %r
}

define internal <4 x float> @splat4(float %v) nounwind memory(none) alwaysinline {
entry:
  %a = insertelement <4 x float> poison, float %v, i32 0
  %b = shufflevector <4 x float> %a, <4 x float> poison, <4 x i32> zeroinitializer
  ret <4 x float> %b
}

define internal i32 @ao_mat_is_pure_delta_fast(ptr readonly captures(none) %mats, i32 %n_mats, i32 %mat_id, i32 %mk) nounwind memory(read) alwaysinline {
entry:
  switch i32 %mk, label %ret0 [
    i32 1, label %slow
    i32 2, label %slow
    i32 8, label %ret1
    i32 9, label %slow
  ]
slow:
  %r = call i32 @pbrt_mat_is_pure_delta(ptr %mats, i32 %n_mats, i32 %mat_id)
  ret i32 %r
ret1:
  ret i32 1
ret0:
  ret i32 0
}

define internal <4 x float> @ao_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight, float %ir, float %mc) nounwind memory(read) alwaysinline {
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

define internal %struct.Vec3f @make_pos_err(%struct.Vec3f %p) nounwind memory(none) alwaysinline {
entry:
  %px = extractvalue %struct.Vec3f %p, 0
  %py = extractvalue %struct.Vec3f %p, 1
  %pz = extractvalue %struct.Vec3f %p, 2
  %ax = call float @llvm.fabs.f32(float %px)
  %ay = call float @llvm.fabs.f32(float %py)
  %az = call float @llvm.fabs.f32(float %pz)
  %ex0 = fadd float %ax, 1.0
  %ey0 = fadd float %ay, 1.0
  %ez0 = fadd float %az, 1.0
  %ex = fmul float %ex0, 0x3F1A36E2E0000000
  %ey = fmul float %ey0, 0x3F1A36E2E0000000
  %ez = fmul float %ez0, 0x3F1A36E2E0000000
  %res = call %struct.Vec3f @pbrt_vec3_make(float %ex, float %ey, float %ez)
  ret %struct.Vec3f %res
}

define internal i32 @write_film_out(ptr %sc, ptr %out_override) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %iok = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  %ok_im = icmp ne i32 %iok, 0
  br i1 %ok_im, label %write_out, label %fail
write_out:
  %has_ov = icmp ne ptr %out_override, null
  %sc_ofp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %sc_of = load ptr, ptr %sc_ofp, align 8
  %out_p = select i1 %has_ov, ptr %out_override, ptr %sc_of
  %wok = call i32 @pbrt_image_write(ptr %out_p, ptr %img)
  call void @lml_img_free(ptr %img)
  ret i32 %wok
fail:
  ret i32 0
}

; ============================================================================
; 1. Ambient Occlusion Integrator (AOIntegrator)
;    extra_int == 0 -> cosine hemisphere sampling (default), 1 -> uniform
;    extra_float > 0 -> maxDist, else +Inf (default)
; ============================================================================

define internal <4 x float> @ao_li_ex(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp, i32 %has_iface) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd_z = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_z, label %ret0, label %ao_init
ao_init:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ef_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 35
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %extra_i = load i32, ptr %ei_p, align 4
  %extra_f = load float, ptr %ef_p, align 4
  %has_md = fcmp ogt float %extra_f, 0.0
  %max_dist = select i1 %has_md, float %extra_f, float 0x7FF0000000000000
  %use_cos = icmp eq i32 %extra_i, 0
  br label %retry

retry:
  %ro = phi %struct.Vec3f [ %ro0, %ao_init ], [ %iro, %iface_pass ]
  %null_cnt = phi i32 [ 0, %ao_init ], [ %null_cnt1, %iface_pass ]
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd0, float 0x7FF0000000000000, ptr %si)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %chk_mat, label %ret0

chk_mat:
  %mp_id = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %mat_id = load i32, ptr %mp_id, align 4
  %mok0 = icmp ne ptr %mats, null
  %mok1 = icmp sge i32 %mat_id, 0
  %mok2 = icmp slt i32 %mat_id, %n_mats
  %mok01 = and i1 %mok0, %mok1
  %mok = and i1 %mok01, %mok2
  br i1 %mok, label %chk_mk, label %chk_nc
chk_mk:
  %m64 = sext i32 %mat_id to i64
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64
  %mk = load i32, ptr %mp, align 4
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %chk_nc, label %eval_ao
chk_nc:
  %can_null = icmp slt i32 %null_cnt, 64
  br i1 %can_null, label %iface_pass, label %ret0

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd0)
  %iro = extractvalue %struct.Ray %iray, 0
  %null_cnt1 = add i32 %null_cnt, 1
  br label %retry

eval_ao:
  %n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %ng = load %struct.Vec3f, ptr %n_p, align 4
  %nrd = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd0)
  %n = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %ng, %struct.Vec3f %nrd)
  %u = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  br i1 %use_cos, label %samp_cos, label %samp_unif

samp_cos:
  %wi_c = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %wzc = extractvalue %struct.Vec3f %wi_c, 2
  %awzc = call float @llvm.fabs.f32(float %wzc)
  %pdf_c = call float @pbrt_cosine_hemisphere_pdf(float %awzc)
  br label %test_occ

samp_unif:
  %wi_u = call %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f %u)
  br label %test_occ

test_occ:
  %wi_loc = phi %struct.Vec3f [ %wi_c, %samp_cos ], [ %wi_u, %samp_unif ]
  %pdf = phi float [ %pdf_c, %samp_cos ], [ 0x3FC45F3060000000, %samp_unif ] ; 1/(2*pi)
  %pdf_ok = fcmp ogt float %pdf, 0.0
  br i1 %pdf_ok, label %trace_ao, label %ret0

trace_ao:
  %fr = call %struct.Frame @pbrt_frame_from_z(%struct.Vec3f %n)
  %wi = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %wi_loc)
  %ao_ray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %wi)
  %ao_o = extractvalue %struct.Ray %ao_ray, 0
  %ao_d = extractvalue %struct.Ray %ao_ray, 1
  %no_if = icmp eq i32 %has_iface, 0
  %no_if_e = call i1 @llvm.expect.i1(i1 %no_if, i1 true)
  br i1 %no_if_e, label %ao_vis_fast, label %ao_vis_slow
ao_vis_fast:
  %occ_f = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ao_o, %struct.Vec3f %ao_d, float %max_dist)
  br label %ao_vis_join
ao_vis_slow:
  %occ_s = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %ao_o, %struct.Vec3f %ao_d, float %max_dist, i32 %has_iface)
  br label %ao_vis_join
ao_vis_join:
  %occ = phi i32 [ %occ_f, %ao_vis_fast ], [ %occ_s, %ao_vis_slow ]
  %vis = icmp eq i32 %occ, 0
  br i1 %vis, label %unocc, label %ret0

unocc:
  %cos_t = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %n)
  %pos_c = fcmp ogt float %cos_t, 0.0
  br i1 %pos_c, label %eval_illum, label %ret0

eval_illum:
  %cs = call ptr @pbrt_colorspace_srgb()
  %il_p = getelementptr inbounds %struct.RGBColorSpace, ptr %cs, i64 0, i32 6
  %il = load ptr, ptr %il_p, align 8
  %vil = call <4 x float> @pbrt_densely_sampled_eval4(ptr %il, <4 x float> %lams)

  ; illumScale * illuminant(lambda) * dot(wi, n) / (pi * pdf)
  %pi_pdf = fmul contract nsz float 0x400921FB60000000, %pdf
  %w0 = fdiv float %cos_t, %pi_pdf
  %w = fmul contract nsz float %w0, 0x3F832A7320000000 ; 1 / CIE_Y_integral (106.856895)
  %vw = call <4 x float> @splat4(float %w)
  %res = fmul contract nsz <4 x float> %vil, %vw
  ret <4 x float> %res

ret0:
  ret <4 x float> zeroinitializer
}

define dso_local <4 x float> @pbrt_ao_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %r = call <4 x float> @ao_li_ex(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp, i32 %hi)
  ret <4 x float> %r
}

define internal void @ao_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %fw_a = alloca float, align 4
  %sc_p = getelementptr inbounds %struct.AoRenderCtx, ptr %vctx, i64 0, i32 0
  %hi_p = getelementptr inbounds %struct.AoRenderCtx, ptr %vctx, i64 0, i32 1
  %sc = load ptr, ptr %sc_p, align 8
  %has_iface = load i32, ptr %hi_p, align 4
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
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time)
  %L = call <4 x float> @ao_li_ex(ptr %sc, %struct.Ray %ray, %struct.SampledWavelengths %swl, ptr %samp, i32 %has_iface)
  br i1 %pix_ok_e, label %s_acc, label %s_join
s_acc:
  %acc_new = call <4 x float> @ao_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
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

define dso_local float @pbrt_render_ao_film(ptr %sc) nounwind {
entry:
  %ctx = alloca %struct.AoRenderCtx, align 8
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
  %c0 = getelementptr %struct.AoRenderCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.AoRenderCtx, ptr %ctx, i64 0, i32 1
  store ptr %sc, ptr %c0, align 8
  store i32 %hi, ptr %c1, align 4
  %t0 = call i64 @lml_time_now_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @ao_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_now_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_render_time(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_ao(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_ao_film(ptr %sc)
  %ok = call i32 @write_film_out(ptr %sc, ptr %out_override)
  ret i32 %ok
}

; ============================================================================
; 2. SimplePath Integrator (SimplePathIntegrator)
;    extra_int bit 0: 0 -> sampleLights=true (default), 1 -> false
;    extra_int bit 1: 0 -> sampleBSDF=true (default), 1 -> uniform sphere
; ============================================================================

define internal <4 x float> @simplepath_li_ex(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp, i32 %has_iface) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %stmax_a = alloca float, align 4
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd_z = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_z, label %ret_zero, label %sp_init
ret_zero:
  ret <4 x float> zeroinitializer
sp_init:
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %max_depth = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %ei = load i32, ptr %ei_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4

  %b0_i = and i32 %ei, 1
  %b1_i = and i32 %ei, 2
  %sample_lights = icmp eq i32 %b0_i, 0
  %sample_bsdf = icmp eq i32 %b1_i, 0
  %not_sl = xor i1 %sample_lights, true
  %one4 = call <4 x float> @splat4(float 1.0)
  br label %bounce_loop

bounce_loop:
  %depth = phi i32 [ 0, %sp_init ], [ %depth_next, %next_bounce ], [ %depth, %iface_pass ]
  %null_cnt = phi i32 [ 0, %sp_init ], [ 0, %next_bounce ], [ %null_cnt1, %iface_pass ]
  %L = phi <4 x float> [ zeroinitializer, %sp_init ], [ %L_after_nee, %next_bounce ], [ %L_after_emit, %iface_pass ]
  %beta = phi <4 x float> [ %one4, %sp_init ], [ %beta_next, %next_bounce ], [ %beta, %iface_pass ]
  %spec_b = phi i32 [ 1, %sp_init ], [ %spec_b_next, %next_bounce ], [ %spec_b, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %sp_init ], [ %nro, %next_bounce ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %rd0, %sp_init ], [ %nrd, %next_bounce ], [ %rd, %iface_pass ]

  %b_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta)
  %is_bblk = icmp ne i32 %b_blk, 0
  br i1 %is_bblk, label %ret_cur, label %trace

ret_cur:
  ret <4 x float> %L

trace:
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %si)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  %is_sp_m = icmp ne i32 %spec_b, 0
  %add_inf = or i1 %not_sl, %is_sp_m
  %has_inf0 = icmp sgt i32 %n_inf, 0
  %has_inf1 = icmp ne ptr %inf_ids, null
  %has_inf2 = icmp ne ptr %lights, null
  %has_inf01 = and i1 %has_inf0, %has_inf1
  %has_inf = and i1 %has_inf01, %has_inf2
  %do_inf = and i1 %add_inf, %has_inf
  br i1 %do_inf, label %inf_loop, label %ret_cur

inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ %L, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %ret_inf, label %inf_step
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
  %Le_i = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %ci = fmul <4 x float> %beta, %Le_i
  %L_inf_a = fadd <4 x float> %L_inf, %ci
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf_a, %inf_eval ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop
ret_inf:
  ret <4 x float> %L_inf

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_al_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %al_id = load i32, ptr %si_al_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %has_al0 = icmp sge i32 %al_id, 0
  %has_al1 = icmp slt i32 %al_id, %n_lights
  %has_al2 = icmp ne ptr %lights, null
  %has_al01 = and i1 %has_al0, %has_al1
  %has_al = and i1 %has_al01, %has_al2
  %is_sp_h = icmp ne i32 %spec_b, 0
  %want_e = or i1 %not_sl, %is_sp_h
  %do_e = and i1 %has_al, %want_e
  br i1 %do_e, label %eval_al, label %after_emit
eval_al:
  %al64 = sext i32 %al_id to i64
  %alt = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %Le_a = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec3f %si_wo, <4 x float> %lams)
  %ca = fmul <4 x float> %beta, %Le_a
  %L_al = fadd <4 x float> %L, %ca
  br label %after_emit
after_emit:
  %L_after_emit = phi <4 x float> [ %L, %on_hit ], [ %L_al, %eval_al ]

  ; Skip Interface material (or out-of-range mat_id)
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
  br i1 %is_mix, label %resolve_mix, label %after_mix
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
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %chk_nc, label %chk_depth
chk_nc:
  %can_null = icmp slt i32 %null_cnt, 64
  br i1 %can_null, label %iface_pass, label %ret_emit

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %null_cnt1 = add i32 %null_cnt, 1
  br label %bounce_loop

chk_depth:
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %ret_emit, label %do_nee_chk
ret_emit:
  ret <4 x float> %L_after_emit

do_nee_chk:
  %f17_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17 = load i32, ptr %f17_p, align 4
  %bm_bits = and i32 %f17, -16
  %has_bm = icmp ne i32 %bm_bits, 0
  %has_bm_e = call i1 @llvm.expect.i1(i1 %has_bm, i1 false)
  br i1 %has_bm_e, label %sp_do_bump, label %sp_after_bump
sp_do_bump:
  call void @pbrt_apply_bump_map(ptr %mats, i32 %n_mats, ptr %textures, ptr %si)
  br label %sp_after_bump
sp_after_bump:
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %depth_next = add nuw nsw i32 %depth, 1
  %has_lights0 = icmp sgt i32 %n_lights, 0
  %has_lights1 = icmp ne ptr %lights, null
  %has_lights = and i1 %has_lights0, %has_lights1
  %is_d_i = call i32 @ao_mat_is_pure_delta_fast(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %mk)
  %not_d = icmp eq i32 %is_d_i, 0
  %nee0 = and i1 %sample_lights, %has_lights
  %do_nee = and i1 %nee0, %not_d
  br i1 %do_nee, label %nee_samp, label %after_nee

nee_samp:
  ; UniformLightSampler: pick uniform light index (NaN-safe fptosi)
  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_l2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %u_lt = call float @pbrt_sampler_get_1d(ptr %samp)
  %nlf = sitofp i32 %n_lights to float
  %nlm1 = sub i32 %n_lights, 1
  %nlm1f = sitofp i32 %nlm1 to float
  %uf = fmul float %u_ls, %nlf
  %lid = call i32 @ao_safe_fptosi_clamped(float %uf, float 0.0, float %nlm1f)
  %p_l = fdiv float 1.0, %nlf
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %ls = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr %meshes, %struct.Vec3f %si_p, %struct.Vec3f %si_ns, %struct.Vec2f %u_l2, float %u_lt, <4 x float> %lams, i32 0)
  %ls_L = extractvalue %struct.LightLiSample %ls, 0
  %ls_wi = extractvalue %struct.LightLiSample %ls, 1
  %ls_pdf = extractvalue %struct.LightLiSample %ls, 2
  %ls_pl = extractvalue %struct.LightLiSample %ls, 3
  %ls_v = extractvalue %struct.LightLiSample %ls, 5
  %v_ok = icmp ne i32 %ls_v, 0
  %p_ok = fcmp ogt float %ls_pdf, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %ls_L)
  %nlblk = icmp eq i32 %lblk, 0
  %ls_g0 = and i1 %v_ok, %p_ok
  %ls_g = and i1 %ls_g0, %nlblk
  br i1 %ls_g, label %nee_f, label %after_nee

nee_f:
  %f_n = call <4 x float> @pbrt_bsdf_f_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, %struct.Vec3f %ls_wi, <4 x float> %lams, i32 0)
  %cos_n = call float @pbrt_vec3_abs_dot(%struct.Vec3f %ls_wi, %struct.Vec3f %si_ns)
  %vcos_n = call <4 x float> @splat4(float %cos_n)
  %fcos = fmul <4 x float> %f_n, %vcos_n
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %nfblk = icmp eq i32 %fblk, 0
  br i1 %nfblk, label %nee_vis, label %after_nee

nee_vis:
  %sray = call %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %ls_pl, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  %no_if_sp = icmp eq i32 %has_iface, 0
  %no_if_sp_e = call i1 @llvm.expect.i1(i1 %no_if_sp, i1 true)
  br i1 %no_if_sp_e, label %sp_vis_fast, label %sp_vis_slow
sp_vis_fast:
  %occl_f = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax)
  br label %sp_vis_join
sp_vis_slow:
  %occl_s = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, i32 %has_iface)
  br label %sp_vis_join
sp_vis_join:
  %occl = phi i32 [ %occl_f, %sp_vis_fast ], [ %occl_s, %sp_vis_slow ]
  %vis = icmp eq i32 %occl, 0
  br i1 %vis, label %nee_add, label %after_nee

nee_add:
  %denom = fmul contract nsz float %p_l, %ls_pdf
  %inv_d = fdiv float 1.0, %denom
  %vid = call <4 x float> @splat4(float %inv_d)
  %t0 = fmul contract nsz <4 x float> %beta, %fcos
  %t1 = fmul contract nsz <4 x float> %t0, %ls_L
  %t2 = fmul contract nsz <4 x float> %t1, %vid
  %L_nee = fadd contract nsz <4 x float> %L_after_emit, %t2
  br label %after_nee

after_nee:
  %L_after_nee = phi <4 x float> [ %L_after_emit, %sp_after_bump ], [ %L_after_emit, %nee_samp ], [ %L_after_emit, %nee_f ], [ %L_after_emit, %sp_vis_join ], [ %L_nee, %nee_add ]
  br i1 %sample_bsdf, label %do_bsdf, label %do_unif_dir

do_bsdf:
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 0)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf_blk = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf_blk
  br i1 %bs_g, label %bsdf_ok, label %ret_done
bsdf_ok:
  %cos_b = call float @pbrt_vec3_abs_dot(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %fac_b = fdiv float %cos_b, %bs_pdf
  %vfac_b = call <4 x float> @splat4(float %fac_b)
  %b0 = fmul <4 x float> %beta, %bs_f
  %beta_b = fmul <4 x float> %b0, %vfac_b
  %sp_bit = and i32 %bs_fl, 4
  %is_sp_b = icmp ne i32 %sp_bit, 0
  %sp_next_b = zext i1 %is_sp_b to i32
  br label %next_bounce

do_unif_dir:
  %u_un = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %wi_un = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u_un)
  %f_un = call <4 x float> @pbrt_bsdf_f_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, %struct.Vec3f %wi_un, <4 x float> %lams, i32 0)
  %cos_un = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wi_un, %struct.Vec3f %si_ns)
  %fac_un = fmul float %cos_un, 0x402921FB60000000 ; 4 * pi
  %vfac_un = call <4 x float> @splat4(float %fac_un)
  %bu0 = fmul <4 x float> %beta, %f_un
  %beta_un = fmul <4 x float> %bu0, %vfac_un
  br label %next_bounce

next_bounce:
  %beta_next = phi <4 x float> [ %beta_b, %bsdf_ok ], [ %beta_un, %do_unif_dir ]
  %spec_b_next = phi i32 [ %sp_next_b, %bsdf_ok ], [ 0, %do_unif_dir ]
  %wi_next = phi %struct.Vec3f [ %bs_wi, %bsdf_ok ], [ %wi_un, %do_unif_dir ]
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %wi_next)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  br label %bounce_loop

ret_done:
  ret <4 x float> %L_after_nee
}

define dso_local <4 x float> @pbrt_simplepath_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)
  %r = call <4 x float> @simplepath_li_ex(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp, i32 %hi)
  ret <4 x float> %r
}

define internal void @simplepath_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %fw_a = alloca float, align 4
  %sc_p = getelementptr inbounds %struct.AoRenderCtx, ptr %vctx, i64 0, i32 0
  %hi_p = getelementptr inbounds %struct.AoRenderCtx, ptr %vctx, i64 0, i32 1
  %sc = load ptr, ptr %sc_p, align 8
  %has_iface = load i32, ptr %hi_p, align 4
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
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time)
  %L = call <4 x float> @simplepath_li_ex(ptr %sc, %struct.Ray %ray, %struct.SampledWavelengths %swl, ptr %samp, i32 %has_iface)
  br i1 %pix_ok_e, label %s_acc, label %s_join
s_acc:
  %acc_new = call <4 x float> @ao_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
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

define dso_local float @pbrt_render_simplepath_film(ptr %sc) nounwind {
entry:
  %ctx = alloca %struct.AoRenderCtx, align 8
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
  %c0 = getelementptr %struct.AoRenderCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.AoRenderCtx, ptr %ctx, i64 0, i32 1
  store ptr %sc, ptr %c0, align 8
  store i32 %hi, ptr %c1, align 4
  %t0 = call i64 @lml_time_now_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @simplepath_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_now_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_render_time(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_simplepath(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_simplepath_film(ptr %sc)
  %ok = call i32 @write_film_out(ptr %sc, ptr %out_override)
  ret i32 %ok
}

; ============================================================================
; 3. RandomWalk Integrator (RandomWalkIntegrator)
; ============================================================================

define dso_local <4 x float> @pbrt_randomwalk_li(ptr %sc, %struct.Ray %ray0, %struct.SampledWavelengths %swl, ptr %samp) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ro0 = extractvalue %struct.Ray %ray0, 0
  %rd0 = extractvalue %struct.Ray %ray0, 1
  %rd_lsq = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd0)
  %rd_z = fcmp ule float %rd_lsq, 0.0
  br i1 %rd_z, label %ret_zero, label %rw_init
ret_zero:
  ret <4 x float> zeroinitializer
rw_init:
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %inf_ids_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 39
  %n_inf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 40

  %max_depth = load i32, ptr %md_p, align 4
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %inf_ids = load ptr, ptr %inf_ids_p, align 8
  %n_inf = load i32, ptr %n_inf_p, align 4
  %one4 = call <4 x float> @splat4(float 1.0)
  br label %walk_loop

walk_loop:
  %depth = phi i32 [ 0, %rw_init ], [ %depth_next, %step_dir ], [ %depth, %iface_pass ]
  %null_cnt = phi i32 [ 0, %rw_init ], [ 0, %step_dir ], [ %null_cnt1, %iface_pass ]
  %L = phi <4 x float> [ zeroinitializer, %rw_init ], [ %L_after_emit, %step_dir ], [ %L_after_emit, %iface_pass ]
  %beta = phi <4 x float> [ %one4, %rw_init ], [ %beta_next, %step_dir ], [ %beta, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro0, %rw_init ], [ %nro, %step_dir ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %rd0, %rw_init ], [ %nrd, %step_dir ], [ %rd, %iface_pass ]

  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %si)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %on_miss

on_miss:
  %has_inf0 = icmp sgt i32 %n_inf, 0
  %has_inf1 = icmp ne ptr %inf_ids, null
  %has_inf2 = icmp ne ptr %lights, null
  %has_inf01 = and i1 %has_inf0, %has_inf1
  %has_inf = and i1 %has_inf01, %has_inf2
  br i1 %has_inf, label %inf_loop, label %ret_cur
ret_cur:
  ret <4 x float> %L
inf_loop:
  %ii = phi i32 [ 0, %on_miss ], [ %ii1, %inf_next ]
  %L_inf = phi <4 x float> [ %L, %on_miss ], [ %L_inf1, %inf_next ]
  %idone = icmp sge i32 %ii, %n_inf
  br i1 %idone, label %ret_inf, label %inf_step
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
  %Le_i = call <4 x float> @pbrt_light_le_ray(ptr %ilt, %struct.Vec3f %ro, %struct.Vec3f %rd, <4 x float> %lams)
  %ci = fmul <4 x float> %beta, %Le_i
  %L_inf_a = fadd <4 x float> %L_inf, %ci
  br label %inf_next
inf_next:
  %L_inf1 = phi <4 x float> [ %L_inf, %inf_step ], [ %L_inf_a, %inf_eval ]
  %ii1 = add i32 %ii, 1
  br label %inf_loop
ret_inf:
  ret <4 x float> %L_inf

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_al_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12

  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %al_id = load i32, ptr %si_al_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

  %has_al0 = icmp sge i32 %al_id, 0
  %has_al1 = icmp slt i32 %al_id, %n_lights
  %has_al2 = icmp ne ptr %lights, null
  %has_al01 = and i1 %has_al0, %has_al1
  %has_al = and i1 %has_al01, %has_al2
  br i1 %has_al, label %eval_al, label %after_emit
eval_al:
  %al64 = sext i32 %al_id to i64
  %alt = getelementptr %struct.PbrtLight, ptr %lights, i64 %al64
  %Le_a = call <4 x float> @pbrt_light_area_l(ptr %alt, %struct.Vec3f %si_n, %struct.Vec3f %si_wo, <4 x float> %lams)
  %ca = fmul <4 x float> %beta, %Le_a
  %L_al = fadd <4 x float> %L, %ca
  br label %after_emit
after_emit:
  %L_after_emit = phi <4 x float> [ %L, %on_hit ], [ %L_al, %eval_al ]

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
  br i1 %is_mix, label %resolve_mix, label %after_mix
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
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %chk_nc, label %chk_depth
chk_nc:
  %can_null = icmp slt i32 %null_cnt, 64
  br i1 %can_null, label %iface_pass, label %ret_emit

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %null_cnt1 = add i32 %null_cnt, 1
  br label %walk_loop

chk_depth:
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %ret_emit, label %samp_sph

samp_sph:
  %f17_p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17 = load i32, ptr %f17_p, align 4
  %bm_bits = and i32 %f17, -16
  %has_bm = icmp ne i32 %bm_bits, 0
  %has_bm_e = call i1 @llvm.expect.i1(i1 %has_bm, i1 false)
  br i1 %has_bm_e, label %rw_do_bump, label %rw_after_bump
rw_do_bump:
  call void @pbrt_apply_bump_map(ptr %mats, i32 %n_mats, ptr %textures, ptr %si)
  br label %rw_after_bump
rw_after_bump:
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %u = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %wp = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u)
  %f = call <4 x float> @pbrt_bsdf_f_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, %struct.Vec3f %wp, <4 x float> %lams, i32 0)
  %cos_w = call float @pbrt_vec3_abs_dot(%struct.Vec3f %wp, %struct.Vec3f %si_ns)
  %vcos = call <4 x float> @splat4(float %cos_w)
  %fcos = fmul <4 x float> %f, %vcos
  %fblk = call i32 @pbrt_spec_is_black(<4 x float> %fcos)
  %is_fblk = icmp ne i32 %fblk, 0
  br i1 %is_fblk, label %ret_emit, label %step_dir

step_dir:
  %fourpi = call <4 x float> @splat4(float 0x402921FB60000000) ; 4*pi = 1 / UniformSpherePDF
  %b0 = fmul <4 x float> %beta, %fcos
  %beta_next = fmul <4 x float> %b0, %fourpi
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %wp)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  %depth_next = add i32 %depth, 1
  br label %walk_loop

ret_emit:
  ret <4 x float> %L_after_emit
}

define internal void @randomwalk_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr readonly captures(none) %sc) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %fw_a = alloca float, align 4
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
  %pf0 = insertvalue %struct.Vec2f poison, float %fx, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %fy, 1
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %u_lens, float %u_time)
  %L = call <4 x float> @pbrt_randomwalk_li(ptr %sc, %struct.Ray %ray, %struct.SampledWavelengths %swl, ptr %samp)
  br i1 %pix_ok_e, label %s_acc, label %s_join
s_acc:
  %acc_new = call <4 x float> @ao_film_accum_sample(<4 x float> %acc, ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %fw, float %ir, float %mc)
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

define dso_local float @pbrt_render_randomwalk_film(ptr %sc) nounwind {
entry:
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %t0 = call i64 @lml_time_now_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @randomwalk_tile_worker, ptr %sc)
  %t1 = call i64 @lml_time_now_ns()
  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_render_time(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_randomwalk(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_randomwalk_film(ptr %sc)
  %ok = call i32 @write_film_out(ptr %sc, ptr %out_override)
  ret i32 %ok
}

; ============================================================================
; 4. LightPath Integrator (LightPathIntegrator — pure light-tracing splats)
; ============================================================================

define internal void @lightpath_eval_sample(ptr %sc, ptr %power_ls, float %crop_scale, i32 %has_iface, ptr %samp) nounwind {
entry:
  %p_l_a = alloca float, align 4
  %les = alloca %struct.LightLeSample, align 16
  %cs = alloca %struct.BDPTCameraWiSample, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %stmax_a = alloca float, align 4

  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %md_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 5
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21

  %n_lights = load i32, ptr %nlights_p, align 4
  %lights = load ptr, ptr %lights_p, align 8
  %nol0 = icmp sle i32 %n_lights, 0
  %nol1 = icmp eq ptr %lights, null
  %nol = or i1 %nol0, %nol1
  br i1 %nol, label %done, label %start_lp

start_lp:
  %max_depth = load i32, ptr %md_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %textures = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %n_mats = load i32, ptr %nmats_p, align 4

  %u_lam = call float @pbrt_sampler_get_1d(ptr %samp)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u_lam)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  %u_ls = call float @pbrt_sampler_get_1d(ptr %samp)
  %lid = call i32 @pbrt_light_sampler_sample(ptr %power_ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %u_ls, ptr %p_l_a)
  %p_l = load float, ptr %p_l_a, align 4
  %l_ok0 = icmp sge i32 %lid, 0
  %l_ok0b = icmp slt i32 %lid, %n_lights
  %l_ok1 = fcmp ogt float %p_l, 0.0
  %l_ok0a = and i1 %l_ok0, %l_ok0b
  %l_ok = and i1 %l_ok0a, %l_ok1
  br i1 %l_ok, label %sample_le, label %done

sample_le:
  %u_time = call float @pbrt_sampler_get_1d(ptr %samp)
  %ul0 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ul1 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %u_tri = call float @pbrt_sampler_get_1d(ptr %samp)
  %l64 = sext i32 %lid to i64
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %l64
  %ok_le = call i32 @pbrt_light_sample_le(ptr %lt, ptr %meshes, %struct.Vec2f %ul0, %struct.Vec2f %ul1, float %u_tri, <4 x float> %lams, ptr %les)
  %le_b = icmp ne i32 %ok_le, 0
  br i1 %le_b, label %chk_le, label %done

chk_le:
  %le_L_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 0
  %le_p_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 1
  %le_d_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 2
  %le_n_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 3
  %le_pp_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 4
  %le_pd_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 5
  %le_hn_p = getelementptr %struct.LightLeSample, ptr %les, i64 0, i32 6

  %le_L = load <4 x float>, ptr %le_L_p, align 16
  %le_p = load %struct.Vec3f, ptr %le_p_p, align 4
  %le_d = load %struct.Vec3f, ptr %le_d_p, align 4
  %le_n = load %struct.Vec3f, ptr %le_n_p, align 4
  %le_pp = load float, ptr %le_pp_p, align 4
  %le_pd = load float, ptr %le_pd_p, align 4
  %le_hn = load i32, ptr %le_hn_p, align 4

  %pp_pos = fcmp ogt float %le_pp, 0.0
  %pd_pos = fcmp ogt float %le_pd, 0.0
  %lblk = call i32 @pbrt_spec_is_black(<4 x float> %le_L)
  %nlblk = icmp eq i32 %lblk, 0
  %lg0 = and i1 %pp_pos, %pd_pos
  %lg = and i1 %lg0, %nlblk
  br i1 %lg, label %direct_vis_chk, label %done

; --- Directly visible area light (s=1, t=1 equivalent in LightPath) ---
direct_vis_chk:
  %perr = call %struct.Vec3f @make_pos_err(%struct.Vec3f %le_p)
  %has_n = icmp ne i32 %le_hn, 0
  br i1 %has_n, label %direct_vis, label %start_trace

direct_vis:
  %u_c0 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ok_c0 = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, %struct.Vec3f %le_p, %struct.Vec2f %u_c0, ptr %cs)
  %c0_b = icmp ne i32 %ok_c0, 0
  br i1 %c0_b, label %dv_eval, label %start_trace
dv_eval:
  %c0_wi = load float, ptr %cs, align 4
  %c0_dir_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 1
  %c0_pdf_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 2
  %c0_pr_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 3
  %c0_pl_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 4
  %c0_dir = load %struct.Vec3f, ptr %c0_dir_p, align 4
  %c0_pdf = load float, ptr %c0_pdf_p, align 4
  %c0_pr = load %struct.Vec2f, ptr %c0_pr_p, align 4
  %c0_pl = load %struct.Vec3f, ptr %c0_pl_p, align 4
  %c0_pok = fcmp ogt float %c0_pdf, 0.0
  br i1 %c0_pok, label %dv_pdf, label %start_trace
dv_pdf:
  %nc0_dir = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %c0_dir)
  %pdf_li = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %c0_pl, %struct.Vec3f %le_p, %struct.Vec3f %le_n, %struct.Vec3f %nc0_dir, i32 0)
  %pli_ok = fcmp ogt float %pdf_li, 0.0
  br i1 %pli_ok, label %dv_emit, label %start_trace
dv_emit:
  %Le_dv = call <4 x float> @pbrt_light_area_l(ptr %lt, %struct.Vec3f %le_n, %struct.Vec3f %c0_dir, <4 x float> %lams)
  %dv_blk = call i32 @pbrt_spec_is_black(<4 x float> %Le_dv)
  %dv_nb = icmp eq i32 %dv_blk, 0
  br i1 %dv_nb, label %dv_vis, label %start_trace
dv_vis:
  %dv_o = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %le_p, %struct.Vec3f %perr, %struct.Vec3f %le_n, %struct.Vec3f %c0_dir)
  %dv_d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %c0_pl, %struct.Vec3f %dv_o)
  %no_if_dv = icmp eq i32 %has_iface, 0
  %no_if_dv_e = call i1 @llvm.expect.i1(i1 %no_if_dv, i1 true)
  br i1 %no_if_dv_e, label %dv_vis_fast, label %dv_vis_slow
dv_vis_fast:
  %dv_occ_f = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %dv_o, %struct.Vec3f %dv_d, float 0x3FEFFF2E40000000)
  br label %dv_vis_join
dv_vis_slow:
  %dv_occ_s = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %dv_o, %struct.Vec3f %dv_d, float 0x3FEFFF2E40000000, i32 %has_iface)
  br label %dv_vis_join
dv_vis_join:
  %dv_occ = phi i32 [ %dv_occ_f, %dv_vis_fast ], [ %dv_occ_s, %dv_vis_slow ]
  %dv_ok = icmp eq i32 %dv_occ, 0
  br i1 %dv_ok, label %dv_splat, label %start_trace
dv_splat:
  %diff_dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %c0_pl, %struct.Vec3f %le_p)
  %d2_dv = call float @pbrt_vec3_len_sq(%struct.Vec3f %diff_dv)
  %num_dv0 = fmul contract nsz float %d2_dv, %c0_wi
  %num_dv = fmul contract nsz float %num_dv0, %crop_scale
  %den_dv0 = fmul contract nsz float %p_l, %pdf_li
  %den_dv = fmul contract nsz float %den_dv0, %c0_pdf
  %den_dv_ok = fcmp ogt float %den_dv, 0.0
  br i1 %den_dv_ok, label %dv_splat_ok, label %start_trace
dv_splat_ok:
  %sc_dv = fdiv float %num_dv, %den_dv
  %vsc_dv = call <4 x float> @splat4(float %sc_dv)
  %L_dv = fmul contract nsz <4 x float> %Le_dv, %vsc_dv
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %c0_pr, <4 x float> %L_dv, %struct.SampledWavelengths %swl)
  br label %start_trace

; --- Follow light path bounces ---
start_trace:
  br i1 %has_n, label %area_ro, label %plain_ro
area_ro:
  %acos_a = call float @pbrt_vec3_abs_dot(%struct.Vec3f %le_n, %struct.Vec3f %le_d)
  %ro_a = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %le_p, %struct.Vec3f %perr, %struct.Vec3f %le_n, %struct.Vec3f %le_d)
  br label %init_walk
plain_ro:
  br label %init_walk
init_walk:
  %acos = phi float [ %acos_a, %area_ro ], [ 1.0, %plain_ro ]
  %ro_init = phi %struct.Vec3f [ %ro_a, %area_ro ], [ %le_p, %plain_ro ]
  %den_i0 = fmul float %p_l, %le_pp
  %den_i = fmul float %den_i0, %le_pd
  %den_i_ok = fcmp ogt float %den_i, 0.0
  br i1 %den_i_ok, label %init_walk_ok, label %done
init_walk_ok:
  %bsc_i = fdiv float %acos, %den_i
  %vbsc_i = call <4 x float> @splat4(float %bsc_i)
  %beta0 = fmul <4 x float> %le_L, %vbsc_i
  br label %walk_loop

walk_loop:
  %depth = phi i32 [ 0, %init_walk_ok ], [ %depth_next, %next_b ], [ %depth, %iface_pass ]
  %null_cnt = phi i32 [ 0, %init_walk_ok ], [ 0, %next_b ], [ %null_cnt1, %iface_pass ]
  %beta = phi <4 x float> [ %beta0, %init_walk_ok ], [ %beta_next, %next_b ], [ %beta, %iface_pass ]
  %ro = phi %struct.Vec3f [ %ro_init, %init_walk_ok ], [ %nro, %next_b ], [ %iro, %iface_pass ]
  %rd = phi %struct.Vec3f [ %le_d, %init_walk_ok ], [ %nrd, %next_b ], [ %rd, %iface_pass ]

  %b_blk = call i32 @pbrt_spec_is_black(<4 x float> %beta)
  %is_bblk = icmp ne i32 %b_blk, 0
  br i1 %is_bblk, label %done, label %trace_lp

trace_lp:
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0x7FF0000000000000, ptr %si)
  %is_hit = icmp ne i32 %hit, 0
  br i1 %is_hit, label %on_hit, label %done

on_hit:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_uv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_tri_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_n = load %struct.Vec3f, ptr %si_n_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %mat_id0 = load i32, ptr %si_mat_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4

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
  br i1 %is_mix, label %resolve_mix, label %after_mix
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
  %is_iface = icmp eq i32 %mk, 6
  br i1 %is_iface, label %chk_nc, label %chk_d
chk_nc:
  %can_null = icmp slt i32 %null_cnt, 64
  br i1 %can_null, label %iface_pass, label %done

iface_pass:
  %iray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd)
  %iro = extractvalue %struct.Ray %iray, 0
  %null_cnt1 = add i32 %null_cnt, 1
  br label %walk_loop

chk_d:
  %hit_max = icmp sge i32 %depth, %max_depth
  br i1 %hit_max, label %done, label %connect_cam

connect_cam:
  %f17_lp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17_l = load i32, ptr %f17_lp, align 4
  %bm_l = and i32 %f17_l, -16
  %has_bm_l = icmp ne i32 %bm_l, 0
  %has_bm_le = call i1 @llvm.expect.i1(i1 %has_bm_l, i1 false)
  br i1 %has_bm_le, label %lp_do_bump, label %lp_after_bump
lp_do_bump:
  call void @pbrt_apply_bump_map(ptr %mats, i32 %n_mats, ptr %textures, ptr %si)
  br label %lp_after_bump
lp_after_bump:
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dp_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_dp = load %struct.Vec3f, ptr %si_dp_p, align 4
  %depth_next = add nuw nsw i32 %depth, 1
  %is_d = call i32 @ao_mat_is_pure_delta_fast(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %mk)
  %not_d = icmp eq i32 %is_d, 0
  br i1 %not_d, label %try_cam, label %sample_next

try_cam:
  %u_c = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ok_c = call i32 @pbrt_bdpt_camera_sample_wi(ptr %cam, %struct.Vec3f %si_p, %struct.Vec2f %u_c, ptr %cs)
  %cb = icmp ne i32 %ok_c, 0
  br i1 %cb, label %cam_eval, label %sample_next
cam_eval:
  %c_wi = load float, ptr %cs, align 4
  %c_dir_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 1
  %c_pdf_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 2
  %c_pr_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 3
  %c_pl_p = getelementptr %struct.BDPTCameraWiSample, ptr %cs, i64 0, i32 4
  %c_dir = load %struct.Vec3f, ptr %c_dir_p, align 4
  %c_pdf = load float, ptr %c_pdf_p, align 4
  %c_pr = load %struct.Vec2f, ptr %c_pr_p, align 4
  %c_pl = load %struct.Vec3f, ptr %c_pl_p, align 4
  %cp_ok = fcmp ogt float %c_pdf, 0.0
  br i1 %cp_ok, label %cam_f, label %sample_next
cam_f:
  %f_c = call <4 x float> @pbrt_bsdf_f_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, %struct.Vec3f %c_dir, <4 x float> %lams, i32 1)
  %csn_c = call float @ao_correct_shading_normal(%struct.Vec3f %si_wo, %struct.Vec3f %c_dir, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
  %cos_c = call float @pbrt_vec3_abs_dot(%struct.Vec3f %c_dir, %struct.Vec3f %si_ns)
  %cos_csn_c = fmul float %cos_c, %csn_c
  %wc0 = fmul float %cos_csn_c, %c_wi
  %wc1 = fmul float %wc0, %crop_scale
  %wc = fdiv float %wc1, %c_pdf
  %vwc = call <4 x float> @splat4(float %wc)
  %L_c0 = fmul <4 x float> %beta, %f_c
  %L_c = fmul <4 x float> %L_c0, %vwc
  %c_blk = call i32 @pbrt_spec_is_black(<4 x float> %L_c)
  %c_nb = icmp eq i32 %c_blk, 0
  br i1 %c_nb, label %cam_vis, label %sample_next
cam_vis:
  %sray = call %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %c_pl, ptr %stmax_a)
  %sro = extractvalue %struct.Ray %sray, 0
  %srd = extractvalue %struct.Ray %sray, 1
  %stmax = load float, ptr %stmax_a, align 4
  %no_if_lp = icmp eq i32 %has_iface, 0
  %no_if_lp_e = call i1 @llvm.expect.i1(i1 %no_if_lp, i1 true)
  br i1 %no_if_lp_e, label %lp_vis_fast, label %lp_vis_slow
lp_vis_fast:
  %occ_f = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax)
  br label %lp_vis_join
lp_vis_slow:
  %occ_s = call i32 @pbrt_shadow_occluded_ex(ptr %sc, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stmax, i32 %has_iface)
  br label %lp_vis_join
lp_vis_join:
  %occ = phi i32 [ %occ_f, %lp_vis_fast ], [ %occ_s, %lp_vis_slow ]
  %vis = icmp eq i32 %occ, 0
  br i1 %vis, label %cam_splat, label %sample_next
cam_splat:
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %c_pr, <4 x float> %L_c, %struct.SampledWavelengths %swl)
  br label %sample_next

sample_next:
  %uc = call float @pbrt_sampler_get_1d(ptr %samp)
  %u_bs = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec3f %si_ns, %struct.Vec3f %si_dp, %struct.Vec2f %si_uv, %struct.Vec3f %si_wo, float %uc, %struct.Vec2f %u_bs, <4 x float> %lams, i32 1)
  %bs_f = extractvalue %struct.BSDFSample %bs, 0
  %bs_wi = extractvalue %struct.BSDFSample %bs, 1
  %bs_pdf = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %fl_ok = icmp ne i32 %bs_fl, 0
  %bp_ok = fcmp ogt float %bs_pdf, 0.0
  %bf_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %nbf_blk = icmp eq i32 %bf_blk, 0
  %bs_g0 = and i1 %fl_ok, %bp_ok
  %bs_g = and i1 %bs_g0, %nbf_blk
  br i1 %bs_g, label %next_b, label %done

next_b:
  %csn_b = call float @ao_correct_shading_normal(%struct.Vec3f %si_wo, %struct.Vec3f %bs_wi, %struct.Vec3f %si_n, %struct.Vec3f %si_ns)
  %cos_b = call float @pbrt_vec3_abs_dot(%struct.Vec3f %bs_wi, %struct.Vec3f %si_ns)
  %cos_csn_b = fmul float %cos_b, %csn_b
  %fac_b = fdiv float %cos_csn_b, %bs_pdf
  %vfac_b = call <4 x float> @splat4(float %fac_b)
  %b0 = fmul <4 x float> %beta, %bs_f
  %beta_next = fmul <4 x float> %b0, %vfac_b
  %nray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %bs_wi)
  %nro = extractvalue %struct.Ray %nray, 0
  %nrd = extractvalue %struct.Ray %nray, 1
  br label %walk_loop

done:
  ret void
}

define internal void @lightpath_tile_worker(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr %vctx) nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %sc_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 0
  %pls_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 1
  %csc_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 2
  %hi_p = getelementptr %struct.LightPathCtx, ptr %vctx, i64 0, i32 3
  %sc = load ptr, ptr %sc_p, align 8
  %power_ls = load ptr, ptr %pls_p, align 8
  %crop_sc = load float, ptr %csc_p, align 4
  %has_iface = load i32, ptr %hi_p, align 4

  %sk_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %seed_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %sk = load i32, ptr %sk_p, align 4
  %spp = load i32, ptr %spp_p, align 4
  %seed = load i32, ptr %seed_p, align 4
  call void @pbrt_sampler_init(ptr %samp, i32 %sk, i32 %spp, i32 %seed)
  br label %y_loop
y_loop:
  %py = phi i32 [ %y0, %entry ], [ %py1, %y_next ]
  %ydone = icmp sge i32 %py, %y1
  br i1 %ydone, label %done, label %x_loop
x_loop:
  %px = phi i32 [ %x0, %y_loop ], [ %px1, %x_next ]
  %xdone = icmp sge i32 %px, %x1
  br i1 %xdone, label %y_next, label %s_loop
s_loop:
  %s = phi i32 [ 0, %x_loop ], [ %s1, %s_step ]
  %sdone = icmp sge i32 %s, %spp
  br i1 %sdone, label %x_next, label %s_step
s_step:
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %s, i32 0)
  call void @lightpath_eval_sample(ptr %sc, ptr %power_ls, float %crop_sc, i32 %has_iface, ptr %samp)
  %s1 = add i32 %s, 1
  br label %s_loop
x_next:
  %px1 = add i32 %px, 1
  br label %x_loop
y_next:
  %py1 = add i32 %py, 1
  br label %y_loop
done:
  ret void
}

define dso_local float @pbrt_render_lightpath_film(ptr %sc) nounwind {
entry:
  %power_ls = alloca %struct.PbrtLightSampler, align 8
  %ctx = alloca %struct.LightPathCtx, align 8

  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  call void @pbrt_film_alloc_splats(ptr %film)

  %lights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %nlights_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %meshes_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights = load ptr, ptr %lights_p, align 8
  %n_lights = load i32, ptr %nlights_p, align 4
  %meshes = load ptr, ptr %meshes_p, align 8
  %lsz_p = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %power_ls, i8 0, i64 %lsz, i1 false)
  call void @pbrt_light_sampler_init(ptr %power_ls, i32 1, ptr %lights, i32 %n_lights, ptr %meshes)

  %fw = load i32, ptr %film, align 4
  %fh_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %x0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %y0p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %x1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %y1p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %fh = load i32, ptr %fh_p, align 4
  %x0 = load i32, ptr %x0p, align 4
  %y0 = load i32, ptr %y0p, align 4
  %x1 = load i32, ptr %x1p, align 4
  %y1 = load i32, ptr %y1p, align 4
  %cw = sub i32 %x1, %x0
  %ch = sub i32 %y1, %y0
  %fwf = sitofp i32 %fw to float
  %fhf = sitofp i32 %fh to float
  %cwf = sitofp i32 %cw to float
  %chf = sitofp i32 %ch to float
  %fa = fmul float %fwf, %fhf
  %ca = fmul float %cwf, %chf
  %ca_ok = fcmp ogt float %ca, 0.0
  %crop_sc0 = fdiv float %fa, %ca
  %crop_sc = select i1 %ca_ok, float %crop_sc0, float 1.0
  %hi = call i32 @pbrt_scene_has_interface(ptr %sc)

  %c0 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr %struct.LightPathCtx, ptr %ctx, i64 0, i32 3
  store ptr %sc, ptr %c0, align 8
  store ptr %power_ls, ptr %c1, align 8
  store float %crop_sc, ptr %c2, align 4
  store i32 %hi, ptr %c3, align 4

  %t0 = call i64 @lml_time_now_ns()
  call void @lml_parallel_for_2d(i32 %x0, i32 %y0, i32 %x1, i32 %y1, ptr @lightpath_tile_worker, ptr %ctx)
  %t1 = call i64 @lml_time_now_ns()

  call void @pbrt_light_sampler_free(ptr %power_ls)

  %spp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %spp = load i32, ptr %spp_p, align 4
  %spp_ok = icmp sgt i32 %spp, 0
  %spp_eff = select i1 %spp_ok, i32 %spp, i32 1
  %sppf = sitofp i32 %spp_eff to float
  %inv_spp = fdiv float 1.0, %sppf
  call void @pbrt_film_scale_splats(ptr %film, float %inv_spp)

  %dt = sub i64 %t1, %t0
  %dt_d = sitofp i64 %dt to double
  %sec_d = fdiv double %dt_d, 1.0e9
  %sec = fptrunc double %sec_d to float
  call void @pbrt_exr_set_render_time(float %sec)
  ret float %sec
}

define dso_local i32 @pbrt_render_lightpath(ptr %sc, ptr %out_override) nounwind {
entry:
  %sec = call float @pbrt_render_lightpath_film(ptr %sc)
  %ok = call i32 @write_film_out(ptr %sc, ptr %out_override)
  ret i32 %ok
}
