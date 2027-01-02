; SPDX-License-Identifier: Apache-2.0

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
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
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
}
%struct.PbrtTriMeshData = type { i32, i32, ptr, ptr, ptr, ptr }
%struct.ImageMapping = type { %struct.SquareMatrix4, %struct.Vec3f, %struct.Vec3f, i32 }
%struct.PbrtProcTexData = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.ImageMapping                             ; 12: textureFromRender, planar axes and mapping kind
}
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtCurve = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32, ptr
}
%struct.PbrtProto = type {
  ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, %struct.PbrtBVH, ptr, i32, ptr, i32, i32
}
%struct.PbrtSceneAux = type { ptr, i32, i32, ptr, i32, i32, ptr, i32, ptr, [3 x ptr] }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.PbrtInstance = type { ptr, %struct.Transform, i32, ptr }
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32, [3 x ptr],
  i32, i32, i32, i32, i32,
  [2 x { i32, i32, float }], i32, ptr
}
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float],
  i64, i64, [64 x i64]
}
%struct.PbrtPlArena = type { ptr, i64, i64, ptr, i32, i32 }
%struct.PbrtLex = type { ptr, i64, i64, i32, i32, ptr, i32, i32 }
%struct.PbrtParamList = type { ptr, i32, i32 }
%struct.PbrtPtex = type { ptr, i64, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, ptr, ptr, ptr, ptr, ptr, ptr, ptr }
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr], ptr, ptr
}

declare void @lml_test_record(ptr, i32)
declare void @pbrt_colorspace_init_builtins()
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare float @llvm.fabs.f32(float)
declare i1 @llvm.vector.reduce.and.v4i1(<4 x i1>)
declare void @pbrt_light_preprocess(ptr, ptr, %struct.Bounds3f)
declare float @lml_next_float_down(float) nounwind memory(none)
declare i32 @pbrt_light_is_delta(ptr) nounwind memory(read)
declare float @pbrt_sample_area_pdf(ptr, ptr, %struct.Vec2f, float, ptr, ptr, ptr, ptr)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare void @pbrt_light_pdf_le(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, ptr, ptr, %struct.Vec2f)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare i32 @pbrt_light_sampler_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)
declare void @pbrt_light_sampler_free(ptr)
declare i1 @pbrt_simplevol_supported_lights(ptr)
declare i32 @pbrt_medium_event_mode(float, float, float, float)
declare i32 @pbrt_fast_owen_scramble(i32, i32)
declare float @pbrt_vec3_abs_dot(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_eval_spectrum_pairs_clamped(ptr, i32, float)
declare float @pbrt_densely_sampled_eval(ptr, float)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr, <4 x float>)
declare <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f)
declare <4 x float> @pbrt_rgb_poly4_eval(<4 x float>, <4 x float>)
declare <4 x float> @pbrt_rgb_poly4_illum_eval(<4 x float>, <4 x float>)
declare ptr @pbrt_colorspace_for_image(i32)

declare void @pbrt_apply_bump_map(ptr, i32, ptr, ptr)

declare i32 @pbrt_dielectric_is_smooth(ptr)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_f_and_pdf_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_f_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare float @pbrt_bsdf_pdf_diff(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_bsdf_pdf_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_sample_full(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)
declare <4 x float> @pbrt_bsdf_f_mode(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_mode(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

declare void @pbrt_xform_identity(ptr)
declare void @pbrt_camera_init(ptr, i32, ptr, float, i32, i32, float, float, float, float, i32, i32, float, float, float, float)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)

declare i32 @pbrt_aperture_kind(ptr)
declare i32 @pbrt_realistic_lens_load_mask(ptr, float, float, float, ptr)
declare void @pbrt_realistic_lens_release(i32)
declare %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr, i32, %struct.Vec2f, %struct.Vec2f, float, i32, ptr)
declare %struct.Ray @pbrt_realistic_generate_ray(ptr, i32, %struct.Vec2f, %struct.Vec2f, float, i32)

declare ptr @pbrt_scene_begin_proto(ptr, ptr)
declare ptr @pbrt_scene_find_proto(ptr, ptr)
declare i32 @pbrt_scene_add_curve(ptr, ptr)
declare i32 @pbrt_proto_add_curve(ptr, ptr)
declare i32 @pbrt_scene_add_instance(ptr, ptr, ptr, i32)
declare i32 @pbrt_scene_finalize(ptr)

declare %struct.Vec2f @pbrt_pc2d_sample(ptr, %struct.Vec2f, ptr)
declare float @pbrt_pc2d_pdf(ptr, %struct.Vec2f)
declare void @pbrt_light_free(ptr)
declare void @pbrt_image_convert_to_srgb(ptr)

declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare void @pbrt_film_free(ptr)
declare void @pbrt_film_set_sensor(ptr, ptr)
declare ptr @pbrt_film_sensor_lut(ptr)
declare void @pbrt_film_alloc_splats(ptr)
declare void @pbrt_film_set_imaging_ratio(ptr, float)
declare void @pbrt_film_add_splat(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths)
declare %struct.Vec3f @pbrt_spectrum_to_sensor_rgb(<4 x float>, %struct.SampledWavelengths)
declare double @llvm.fabs.f64(double)

declare i32 @pbrt_bvh_build(ptr, ptr, i32)
declare i32 @pbrt_bvh_build_ex(ptr, ptr, i32, ptr, i32, ptr, i32, ptr, i32, ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare void @pbrt_bvh_free(ptr)
declare void @pbrt_xform_scale(float, float, float, ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare void @pbrt_xform_mul(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)

declare ptr @pbrt_read_entire_file(ptr, ptr)
declare i32 @pbrt_write_entire_file(ptr, ptr, i64)

declare i32 @lml_fs_remove(ptr)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare i32 @pbrt_image_init(ptr, i32, i32, i32, i32, i32)
declare void @pbrt_image_free(ptr)
declare void @pbrt_image_set_channel(ptr, i32, i32, i32, float)
declare float @pbrt_image_bilerp(ptr, float, float, i32, i32)
declare float @pbrt_image_bilerp_channel(ptr, float, float, i32, i32)
declare %struct.Vec3f @pbrt_image_bilerp_rgb(ptr, float, float, i32)
declare i32 @pbrt_image_has_nonfinite(ptr)
declare float @pbrt_aces_filmic_fit(float)
declare void @pbrt_exr_dwa_idct8x8_inplace(ptr, i32)
declare i32 @pbrt_ply_read_buf(ptr, i64, ptr)
declare i32 @pbrt_ply_read_file(ptr, ptr)
declare i32 @pbrt_ply_write_file(ptr, ptr)
declare void @pbrt_ply_free(ptr)

declare i32 @pbrt_measured_bsdf_load(ptr)
declare <4 x float> @pbrt_measured_bsdf_f(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_measured_bsdf_pdf(ptr, %struct.Vec3f, %struct.Vec3f)
declare %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr, %struct.Vec3f, %struct.Vec2f, <4 x float>)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)

declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float)
declare void @pbrt_si_position_diffs(ptr, ptr, float, ptr, ptr, float)

%struct.CameraSample = type { %struct.Vec2f, float, float, %struct.Vec2f }
declare ptr @pbrt_instance_motion_new(ptr, ptr, float, float)
declare ptr @pbrt_instance_transform_at(ptr, ptr, float, ptr)
declare i1 @pbrt_transforms_differ(ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.CameraSample @pbrt_scene_camera_sample(ptr, ptr, ptr)
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)

declare i32 @lml_str_eq(ptr, ptr)
declare void @pbrt_lex_init(ptr, ptr, i64)
declare void @pbrt_lex_free(ptr)
declare void @pbrt_pl_arena_init(ptr)
declare void @pbrt_pl_arena_reset(ptr)
declare void @pbrt_pl_arena_free(ptr)
declare ptr @pbrt_pl_arena_dup(ptr, ptr)
declare void @pbrt_pl_parse_arena(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr, ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)

declare void @pbrt_mat3_identity(ptr)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)
declare void @pbrt_xform_perspective_fov_deg(float, float, float, ptr)
declare void @pbrt_cpu_sincosf(float, ptr, ptr)
declare { float, float } @pbrt_cpu_sincos_pairf(float)
declare float @pbrt_cpu_safe_asinf(float)
declare float @pbrt_cpu_safe_acosf(float)
declare float @pbrt_cpu_cbrtf(float)
declare float @pbrt_cpu_erfinvf(float)
declare <4 x float> @pbrt_cpu_log4f(<4 x float>)
declare <4 x float> @pbrt_cpu_exp4f(<4 x float>)

declare i32 @pbrt_ptex_open(ptr, ptr)
declare void @pbrt_ptex_free(ptr)
declare i32 @pbrt_ptex_num_faces(ptr)
declare i32 @pbrt_ptex_num_channels(ptr)
declare i32 @pbrt_ptex_face_is_constant(ptr, i32)
declare float @pbrt_ptex_eval_scalar(ptr, i32, float, float, float, float, float, float)
declare %struct.Vec3f @pbrt_proc_tex_eval_rgb_face(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32)
declare float @pbrt_proc_tex_eval_float_face(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32)
declare %struct.Vec3f @pbrt_eval_texture_rgb(ptr, i32, %struct.Vec3f, %struct.Vec2f)
declare %struct.Vec3f @pbrt_eval_texture_rgb_full(ptr, i32, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f)

declare i32 @test_write_scene(ptr, ptr)
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_render_space_for_name(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_parse_scene_in_space(ptr, ptr, i32)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)

declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
declare void @pbrt_film_add_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)
declare i32 @pbrt_image_read_meta(ptr, ptr, ptr)
declare float @pbrt_image_get_channel(ptr, i32, i32, i32, i32)

declare <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, ptr)
declare void @pbrt_sort_edges(ptr, i32)

declare float @pbrt_tri_area(ptr, i32)

; At 8:1 spacing the first 30 splits peel off one point at a time.
; The balanced fallback divides the last 16 points at depths 30..33.
; Check every CDF midpoint, including right turns above bit 31.
define internal i1 @deep_light_tree() nounwind {
entry:
  %ls = alloca %struct.PbrtLightSampler, align 16
  %mass = alloca float, align 4
  %end = getelementptr %struct.PbrtLight, ptr null, i64 46
  %size = ptrtoint ptr %end to i64
  %points = call ptr @lml_alloc_zero(i64 %size)
  %allocated = icmp ne ptr %points, null
  br i1 %allocated, label %fill, label %failed
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %x = phi float [ f0x17000000, %entry ], [ %larger, %fill ] ; 2^-81
  %rgb = getelementptr %struct.PbrtLight, ptr %points, i32 %i, i32 2
  %scale = getelementptr %struct.PbrtLight, ptr %points, i32 %i, i32 3
  %pos = getelementptr %struct.PbrtLight, ptr %points, i32 %i, i32 4
  %one = insertvalue %struct.Vec3f zeroinitializer, float %x, 0
  %xy = insertvalue %struct.Vec3f %one, float %x, 1
  %next = add nuw nsw i32 %i, 1
  %power = uitofp i32 %next to float
  store %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, ptr %rgb, align 4
  store float %power, ptr %scale, align 4
  store %struct.Vec3f %xy, ptr %pos, align 4
  %light = getelementptr %struct.PbrtLight, ptr %points, i32 %i
  call void @pbrt_light_preprocess(ptr %light, ptr null, %struct.Bounds3f { %struct.Vec3f zeroinitializer, %struct.Vec3f { float 18014398509481984.0, float 18014398509481984.0, float 0.0 } })
  %larger = fmul float %x, 8.0
  %more = icmp ult i32 %next, 46
  br i1 %more, label %fill, label %build
build:
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %points, i32 46, ptr null)
  %tp = getelementptr %struct.PbrtLightSampler, ptr %ls, i32 0, i32 8
  %dp = getelementptr %struct.PbrtLightSampler, ptr %ls, i32 0, i32 9
  %trails = load ptr, ptr %tp, align 8
  %depths = load ptr, ptr %dp, align 8
  %t = icmp ne ptr %trails, null
  %d = icmp ne ptr %depths, null
  %ready = and i1 %t, %d
  %q = insertvalue %struct.Vec3f zeroinitializer, float 18014398509481984.0, 2
  br i1 %ready, label %sample, label %free
sample:
  %j = phi i32 [ 0, %build ], [ %after, %advance ]
  %sum = phi float [ 0.0, %build ], [ %cdf, %advance ]
  %seen = phi i1 [ false, %build ], [ %high, %advance ]
  %pmf = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %q, %struct.Vec3f zeroinitializer, i32 %j)
  %half = fmul float %pmf, 0.5
  %mid = fadd float %sum, %half
  %selected = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %q, %struct.Vec3f zeroinitializer, float %mid, ptr %mass)
  %actual = load float, ptr %mass, align 4
  %id = icmp eq i32 %selected, %j
  %nonzero = fcmp ogt float %pmf, 0.0
  %same = fcmp oeq float %actual, %pmf
  %supported = and i1 %nonzero, %same
  %valid = and i1 %id, %supported
  br i1 %valid, label %advance, label %free
advance:
  %a = getelementptr i64, ptr %trails, i32 %j
  %b = getelementptr i32, ptr %depths, i32 %j
  %trail = load i64, ptr %a, align 8
  %depth = load i32, ptr %b, align 4
  %bit = and i64 %trail, 8589934592
  %right = icmp ne i64 %bit, 0
  %deep = icmp sge i32 %depth, 34
  %used = and i1 %deep, %right
  %high = or i1 %seen, %used
  %cdf = fadd float %sum, %pmf
  %after = add nuw nsw i32 %j, 1
  %last = icmp eq i32 %after, 46
  br i1 %last, label %finish, label %sample
finish:
  %diff = fsub float %cdf, 1.0
  %err = call float @llvm.fabs.f32(float %diff)
  %close = fcmp olt float %err, f0x3727C5AC
  %pass = and i1 %close, %high
  br label %free
free:
  %result = phi i1 [ false, %build ], [ false, %sample ], [ %pass, %finish ]
  call void @pbrt_light_sampler_free(ptr %ls)
  call void @lml_free(ptr %points)
  ret i1 %result
failed:
  ret i1 false
}

; Area and infinite lights are valid in SimpleVolPath. A constant
; zero-alpha area source (bit 1) is a delta light on either side.
define internal i1 @delta_lights() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %light = alloca %struct.PbrtLight, align 32
  store %struct.PbrtLight zeroinitializer, ptr %light, align 32
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 18
  %np = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 19
  store ptr %light, ptr %lp, align 8
  store i32 1, ptr %np, align 4
  br label %kind
kind:
  %k = phi i32 [ 0, %entry ], [ %next, %step ]
  store i32 %k, ptr %light, align 4
  %valid = call i1 @pbrt_simplevol_supported_lights(ptr %sc)
  %shifted = sub i32 %k, 3
  %basic = icmp ult i32 %shifted, 3
  %portal = icmp eq i32 %k, 8
  %allowed = or i1 %basic, %portal
  %same = icmp eq i1 %valid, %allowed
  br i1 %same, label %step, label %failed
step:
  %next = add nuw nsw i32 %k, 1
  %more = icmp ult i32 %next, 9
  br i1 %more, label %kind, label %area
area:
  store i32 3, ptr %light, align 4
  %flags = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 9
  store i32 1, ptr %flags, align 4
  %two = call i1 @pbrt_simplevol_supported_lights(ptr %sc)
  store i32 2, ptr %flags, align 4
  %one_zero = call i1 @pbrt_simplevol_supported_lights(ptr %sc)
  store i32 3, ptr %flags, align 4
  %two_zero = call i1 @pbrt_simplevol_supported_lights(ptr %sc)
  %any = or i1 %one_zero, %two_zero
  %neither = xor i1 %any, true
  %ok = and i1 %two, %neither
  ret i1 %ok
failed:
  ret i1 false
}

define internal i1 @delta_intervals() nounwind {
entry:
  %v0 = call i32 @pbrt_medium_event_mode(float 0.25, float 0.5, float 1.0, float 0.0)
  %c0 = icmp eq i32 %v0, 0
  %v1 = call i32 @pbrt_medium_event_mode(float 0.25, float 0.5, float 1.0, float 0.25)
  %c1 = icmp eq i32 %v1, 1
  %v2 = call i32 @pbrt_medium_event_mode(float 0.25, float 0.5, float 1.0, float 0.75)
  %c2 = icmp eq i32 %v2, 2
  %v3 = call i32 @pbrt_medium_event_mode(float 0.0, float 0.0, float 1.0, float 0.0)
  %c3 = icmp eq i32 %v3, 2
  %v4 = call i32 @pbrt_medium_event_mode(float 0.5, float 0.75, float 1.0, float f0x3ECCCCCD)
  %c4 = icmp eq i32 %v4, 1
  %v5 = call i32 @pbrt_medium_event_mode(float 0.5, float 0.5, float 1.0, float 1.0)
  %c5 = icmp eq i32 %v5, 1
  %ok1 = and i1 %c0, %c1
  %ok2 = and i1 %ok1, %c2
  %ok3 = and i1 %ok2, %c3
  %ok4 = and i1 %ok3, %c4
  %ok5 = and i1 %ok4, %c5
  ret i1 %ok5
}

define internal i1 @absolute_dot() nounwind {
entry:
  %v0 = call float @pbrt_vec3_abs_dot(%struct.Vec3f { float 1.0, float -2.0, float 3.0 }, %struct.Vec3f { float -4.0, float 1.0, float 1.0 })
  %c0 = fcmp oeq float %v0, 3.0
  %v1 = call float @pbrt_vec3_abs_dot(%struct.Vec3f { float -4.0, float 1.0, float 1.0 }, %struct.Vec3f { float 1.0, float -2.0, float 3.0 })
  %c1 = fcmp oeq float %v1, 3.0
  %v2 = call float @pbrt_vec3_abs_dot(%struct.Vec3f { float 1.0, float -2.0, float 3.0 }, %struct.Vec3f { float 1.0, float -2.0, float 3.0 })
  %c2 = fcmp oeq float %v2, 14.0
  %ok1 = and i1 %c0, %c1
  %ok2 = and i1 %ok1, %c2
  ret i1 %ok2
}

; Exact 32-bit permutations from v4's FastOwenScrambler.
define internal i1 @fast_owen() nounwind {
entry:
  %v0 = call i32 @pbrt_fast_owen_scramble(i32 0, i32 17)
  %c0 = icmp eq i32 %v0, -651002447
  %v1 = call i32 @pbrt_fast_owen_scramble(i32 -1431655766, i32 305419896)
  %c1 = icmp eq i32 %v1, -1203589609
  %v2 = call i32 @pbrt_fast_owen_scramble(i32 -559038737, i32 -19088744)
  %c2 = icmp eq i32 %v2, -1003703702
  %v3 = call i32 @pbrt_fast_owen_scramble(i32 305419896, i32 0)
  %c3 = icmp eq i32 %v3, 362466969
  %v4 = call i32 @pbrt_fast_owen_scramble(i32 -1, i32 -1)
  %c4 = icmp eq i32 %v4, 348117882
  %ok1 = and i1 %c0, %c1
  %ok2 = and i1 %ok1, %c2
  %ok3 = and i1 %ok2, %c3
  %ok4 = and i1 %ok3, %c4
  ret i1 %ok4
}

@pairs = private constant [6 x float] [float 400.0, float 0.25, float 500.0, float 0.75, float 700.0, float 0.5]

define internal i1 @clamped_pairs() nounwind {
entry:
  %v0 = call float @pbrt_eval_spectrum_pairs_clamped(ptr @pairs, i32 6, float 350.0)
  %c0 = fcmp oeq float %v0, 0.25
  %v1 = call float @pbrt_eval_spectrum_pairs_clamped(ptr @pairs, i32 6, float 425.0)
  %c1 = fcmp oeq float %v1, 0.375
  %v2 = call float @pbrt_eval_spectrum_pairs_clamped(ptr @pairs, i32 6, float 500.0)
  %c2 = fcmp oeq float %v2, 0.75
  %v3 = call float @pbrt_eval_spectrum_pairs_clamped(ptr @pairs, i32 6, float 600.0)
  %c3 = fcmp oeq float %v3, 0.625
  %v4 = call float @pbrt_eval_spectrum_pairs_clamped(ptr @pairs, i32 6, float 810.0)
  %c4 = fcmp oeq float %v4, 0.5
  %v5 = call float @pbrt_eval_spectrum_pairs_clamped(ptr @pairs, i32 2, float 810.0)
  %c5 = fcmp oeq float %v5, 0.25
  %ok1 = and i1 %c0, %c1
  %ok2 = and i1 %ok1, %c2
  %ok3 = and i1 %ok2, %c3
  %ok4 = and i1 %ok3, %c4
  %ok5 = and i1 %ok4, %c5
  ret i1 %ok5
}

; Scalar and vector binning round before testing the support.
define internal i1 @dense_bins() nounwind {
entry:
  %bins = alloca [472 x float], align 32
  store float 1.0, ptr %bins, align 8
  %second = getelementptr float, ptr %bins, i32 1
  %last = getelementptr float, ptr %bins, i32 470
  %past = getelementptr float, ptr %bins, i32 471
  store float 2.0, ptr %second, align 4
  store float 3.0, ptr %last, align 4
  store float 4.0, ptr %past, align 4
  %v = call <4 x float> @pbrt_densely_sampled_eval4(ptr %bins, <4 x float> <float 359.5, float 360.5, float 830.25, float 830.5>)
  %cmp = fcmp oeq <4 x float> %v, <float 1.0, float 2.0, float 3.0, float 0.0>
  %all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %cmp)
  %v0 = call float @pbrt_densely_sampled_eval(ptr %bins, float 359.25)
  %c0 = fcmp oeq float %v0, 0.0
  %v1 = call float @pbrt_densely_sampled_eval(ptr %bins, float 359.5)
  %c1 = fcmp oeq float %v1, 1.0
  %v2 = call float @pbrt_densely_sampled_eval(ptr %bins, float 360.5)
  %c2 = fcmp oeq float %v2, 2.0
  %v3 = call float @pbrt_densely_sampled_eval(ptr %bins, float 830.25)
  %c3 = fcmp oeq float %v3, 3.0
  %v4 = call float @pbrt_densely_sampled_eval(ptr %bins, float 830.5)
  %c4 = fcmp oeq float %v4, 0.0
  %ok1 = and i1 %all, %c0
  %ok2 = and i1 %ok1, %c1
  %ok3 = and i1 %ok2, %c2
  %ok4 = and i1 %ok3, %c3
  %ok5 = and i1 %ok4, %c4
  ret i1 %ok5
}

define internal i1 @check_bump_frame(ptr %mat, ptr %textures, %struct.Vec3f %n, %struct.Vec3f %du, %struct.Vec3f %dv) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %x = insertvalue %struct.Vec3f zeroinitializer, float 2.0, 0
  %y = insertvalue %struct.Vec3f zeroinitializer, float 3.0, 1
  %s0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f %z, 3
  %s1 = insertvalue %struct.SurfaceInteraction %s0, %struct.Vec3f %z, 4
  %s2 = insertvalue %struct.SurfaceInteraction %s1, %struct.Vec3f %x, 5
  %s3 = insertvalue %struct.SurfaceInteraction %s2, %struct.Vec3f %y, 6
  %s4 = insertvalue %struct.SurfaceInteraction %s3, %struct.Vec3f %x, 17
  %s5 = insertvalue %struct.SurfaceInteraction %s4, %struct.Vec3f %y, 18
  store %struct.SurfaceInteraction %s5, ptr %si, align 32
  call void @pbrt_apply_bump_map(ptr %mat, i32 1, ptr %textures, ptr %si)
  %hit = load %struct.SurfaceInteraction, ptr %si, align 32
  %hit.z = extractvalue %struct.SurfaceInteraction %hit, 3
  %same.z = call i1 @near3(%struct.Vec3f %hit.z, %struct.Vec3f %z)
  %hit.n = extractvalue %struct.SurfaceInteraction %hit, 4
  %same.n = call i1 @near3(%struct.Vec3f %hit.n, %struct.Vec3f %n)
  %hit.x = extractvalue %struct.SurfaceInteraction %hit, 5
  %same.x = call i1 @near3(%struct.Vec3f %hit.x, %struct.Vec3f %x)
  %hit.y = extractvalue %struct.SurfaceInteraction %hit, 6
  %same.y = call i1 @near3(%struct.Vec3f %hit.y, %struct.Vec3f %y)
  %hit.du = extractvalue %struct.SurfaceInteraction %hit, 17
  %same.du = call i1 @near3(%struct.Vec3f %hit.du, %struct.Vec3f %du)
  %hit.dv = extractvalue %struct.SurfaceInteraction %hit, 18
  %same.dv = call i1 @near3(%struct.Vec3f %hit.dv, %struct.Vec3f %dv)
  %ok1 = and i1 %same.z, %same.n
  %ok2 = and i1 %ok1, %same.x
  %ok3 = and i1 %ok2, %same.y
  %ok4 = and i1 %ok3, %same.du
  %ok5 = and i1 %ok4, %same.dv
  ret i1 %ok5
}

define internal i1 @bump_maps() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %textures = alloca [2 x %struct.PbrtTexture], align 16
  %corners = alloca %struct.PbrtProcTexData, align 16
  ; A bilinear height u + 2v gives (2,0,1) x (0,3,2) = (-3,-4,6).
  %h0 = insertvalue %struct.PbrtProcTexData zeroinitializer, %struct.Vec3f { float 2.0, float 2.0, float 2.0 }, 5
  %h1 = insertvalue %struct.PbrtProcTexData %h0, %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, 6
  %height = insertvalue %struct.PbrtProcTexData %h1, %struct.Vec3f { float 3.0, float 3.0, float 3.0 }, 7
  store %struct.PbrtProcTexData %height, ptr %corners, align 16
  %r0 = insertvalue %struct.PbrtTexture zeroinitializer, i32 2, 0
  %r1 = insertvalue %struct.PbrtTexture %r0, float 1.0, 3
  %r2 = insertvalue %struct.PbrtTexture %r1, float 1.0, 4
  %ramp = insertvalue %struct.PbrtTexture %r2, ptr %corners, 8
  store %struct.PbrtTexture %ramp, ptr %textures, align 16
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %flags = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 17
  store i32 16, ptr %flags, align 4
  %slope = call i1 @check_bump_frame(ptr %mat, ptr %textures, %struct.Vec3f { float f0xBEC4AA26, float f0xBF031C1A, float f0x3F44AA26 }, %struct.Vec3f { float 2.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 3.0, float 2.0 })
  ; A normal map takes precedence, preserving the two tangent lengths.
  store i32 524304, ptr %flags, align 4
  %map = getelementptr %struct.PbrtTexture, ptr %textures, i64 1
  %tilt = insertvalue %struct.PbrtTexture zeroinitializer, %struct.Vec3f { float 0.875, float 0.5, float 1.0 }, 2
  store %struct.PbrtTexture %tilt, ptr %map, align 8
  %priority = call i1 @check_bump_frame(ptr %mat, ptr %textures, %struct.Vec3f { float f0x3F19999A, float 0.0, float f0x3F4CCCCD }, %struct.Vec3f { float f0x3FCCCCCD, float 0.0, float f0xBF99999A }, %struct.Vec3f { float 0.0, float 3.0, float 0.0 })
  ; A zero tangent-space normal must leave the original frame intact.
  %zero = insertvalue %struct.PbrtTexture zeroinitializer, %struct.Vec3f { float 0.5, float 0.5, float 0.5 }, 2
  store %struct.PbrtTexture %zero, ptr %map, align 8
  %degenerate = call i1 @check_bump_frame(ptr %mat, ptr %textures, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 2.0, float 0.0, float 0.0 }, %struct.Vec3f { float 0.0, float 3.0, float 0.0 })
  %ok1 = and i1 %slope, %priority
  %ok2 = and i1 %ok1, %degenerate
  ret i1 %ok2
}

define internal i1 @all_channels(<4 x float> %v, float %expected) nounwind memory(none) {
entry:
  %x = insertelement <4 x float> poison, float %expected, i32 0
  %ref = shufflevector <4 x float> %x, <4 x float> poison, <4 x i32> zeroinitializer
  %cmp = fcmp oeq <4 x float> %v, %ref
  %ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %cmp)
  ret i1 %ok
}

; At 60 degrees the cosine PDF and the grey Lambertian BRDF are 1/(2 pi).
define internal i1 @diffuse_dispatch() nounwind {
entry:
  %pdf = alloca float, align 8
  %mat = alloca %struct.PbrtMaterial, align 16
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  store i32 0, ptr %mat, align 4
  %tid = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  store i32 -1, ptr %tid, align 4
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %t = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %uv = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %wl = insertelement <4 x float> <float 420.0, float 505.0, float 590.0, float poison>, float 675.0, i32 3
  %rgb = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  store %struct.Vec3f { float 0.5, float 0.5, float 0.5 }, ptr %rgb, align 4
  %wi = insertvalue %struct.Vec3f { float poison, float 0.0, float 0.5 }, float f0x3F5DB3D7, 0
  %back = insertvalue %struct.Vec3f zeroinitializer, float -1.0, 2
  store float -1.0, ptr %pdf, align 4
  %a = call <4 x float> @pbrt_bsdf_f_and_pdf_diff(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 0, ptr %pdf)
  %pa = load float, ptr %pdf, align 4
  store float -1.0, ptr %pdf, align 4
  %b = call <4 x float> @pbrt_bsdf_f_and_pdf_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 1, ptr %pdf)
  %pb = load float, ptr %pdf, align 4
  %c = call <4 x float> @pbrt_bsdf_f_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 0)
  %da = call float @pbrt_bsdf_pdf_diff(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl)
  %db = call float @pbrt_bsdf_pdf_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl)
  %target.lo = fcmp ogt float %pa, f0x3E22F981
  %target.hi = fcmp olt float %pa, f0x3E22F986
  %target = and i1 %target.lo, %target.hi
  %p1 = fcmp oeq float %pa, %pb
  %p2 = fcmp oeq float %pa, %da
  %p3 = fcmp oeq float %pa, %db
  %f1 = call i1 @all_channels(<4 x float> %a, float %pa)
  %f2 = call i1 @all_channels(<4 x float> %b, float %pa)
  %f3 = call i1 @all_channels(<4 x float> %c, float %pa)
  %off = call <4 x float> @pbrt_bsdf_f_and_pdf_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, %struct.Vec3f %back, <4 x float> %wl, i32 0, ptr %pdf)
  %poff = load float, ptr %pdf, align 4
  %zero = fcmp oeq float %poff, 0.0
  %black = call i1 @all_channels(<4 x float> %off, float 0.0)
  %sample = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, float 0.25, %struct.Vec2f %uv, <4 x float> %wl, i32 0)
  %twice = fadd float %pa, %pa
  %valid = call i1 @sample_matches(%struct.BSDFSample %sample, float 1.0, float %twice, float %pa, i32 1, float 1.0)
  %ok1 = and i1 %target, %p1
  %ok2 = and i1 %ok1, %p2
  %ok3 = and i1 %ok2, %p3
  %ok4 = and i1 %ok3, %f1
  %ok5 = and i1 %ok4, %f2
  %ok6 = and i1 %ok5, %f3
  %ok7 = and i1 %ok6, %zero
  %ok8 = and i1 %ok7, %black
  %ok9 = and i1 %ok8, %valid
  ret i1 %ok9
}

define internal i1 @sample_matches(%struct.BSDFSample %s, float %z, float %pdf, float %value, i32 %flags, float %eta) nounwind {
entry:
  %f = extractvalue %struct.BSDFSample %s, 0
  %x = extractvalue %struct.BSDFSample %s, 1, 0
  %y = extractvalue %struct.BSDFSample %s, 1, 1
  %wz = extractvalue %struct.BSDFSample %s, 1, 2
  %p = extractvalue %struct.BSDFSample %s, 2
  %bits = extractvalue %struct.BSDFSample %s, 3
  %ior = extractvalue %struct.BSDFSample %s, 4
  %a = call i1 @all_channels(<4 x float> %f, float %value)
  %b = fcmp oeq float %x, 0.0
  %c = fcmp oeq float %y, 0.0
  %d = fcmp oeq float %wz, %z
  %e = fcmp oeq float %p, %pdf
  %fok = icmp eq i32 %bits, %flags
  %g = fcmp oeq float %ior, %eta
  %ok1 = and i1 %a, %b
  %ok2 = and i1 %ok1, %c
  %ok3 = and i1 %ok2, %d
  %ok4 = and i1 %ok3, %e
  %ok5 = and i1 %ok4, %fok
  %ok6 = and i1 %ok5, %g
  ret i1 %ok6
}

; A thin sheet at normal incidence reflects 1/13 after summing all
; internal reflections, and transmits 12/13 without changing eta.
define internal i1 @thin_sheet() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  store i32 8, ptr %mat, align 4
  %tid = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  store i32 -1, ptr %tid, align 4
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %t = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %uv = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %wl = insertelement <4 x float> <float 420.0, float 505.0, float 590.0, float poison>, float 675.0, i32 3
  %eta = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  store float 1.5, ptr %eta, align 4
  %r = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, float 0.0, %struct.Vec2f %uv, <4 x float> %wl, i32 0)
  %s = call %struct.BSDFSample @pbrt_bsdf_sample_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, float 0.5, %struct.Vec2f %uv, <4 x float> %wl, i32 0)
  %rp = extractvalue %struct.BSDFSample %r, 2
  %tp = fsub float 1.0, %rp
  %expected.lo = fcmp ogt float %rp, f0x3D9D89D6
  %expected.hi = fcmp olt float %rp, f0x3D9D89DC
  %expected = and i1 %expected.lo, %expected.hi
  %reflected = call i1 @sample_matches(%struct.BSDFSample %r, float 1.0, float %rp, float %rp, i32 5, float 1.0)
  %transmitted = call i1 @sample_matches(%struct.BSDFSample %s, float -1.0, float %tp, float %tp, i32 6, float 1.0)
  store i32 2, ptr %mat, align 4
  %a = call i32 @pbrt_dielectric_is_smooth(ptr %mat)
  %u = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %v = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  store float 0.25, ptr %u, align 4
  store float 0.5, ptr %v, align 4
  %b = call i32 @pbrt_dielectric_is_smooth(ptr %mat)
  store float 1.0, ptr %eta, align 4
  %c = call i32 @pbrt_dielectric_is_smooth(ptr %mat)
  %smooth = icmp eq i32 %a, 1
  %rough = icmp eq i32 %b, 0
  %matched = icmp eq i32 %c, 1
  %ok1 = and i1 %expected, %reflected
  %ok2 = and i1 %ok1, %transmitted
  %ok3 = and i1 %ok2, %smooth
  %ok4 = and i1 %ok3, %rough
  %ok5 = and i1 %ok4, %matched
  ret i1 %ok5
}

; Radiance and importance differ by eta^2 across a dielectric boundary.
define internal i1 @transport_modes() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  store i32 2, ptr %mat, align 4
  %tid = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  store i32 -1, ptr %tid, align 4
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %t = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %uv = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %wl = insertelement <4 x float> <float 420.0, float 505.0, float 590.0, float poison>, float 675.0, i32 3
  %eta = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  store float 1.5, ptr %eta, align 4
  %rad = call %struct.BSDFSample @pbrt_bsdf_sample_mode(ptr %mat, i32 0, ptr null, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, float 0.5, %struct.Vec2f %uv, <4 x float> %wl, i32 0)
  %imp = call %struct.BSDFSample @pbrt_bsdf_sample_mode(ptr %mat, i32 0, ptr null, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, float 0.5, %struct.Vec2f %uv, <4 x float> %wl, i32 1)
  %wi = extractvalue %struct.BSDFSample %imp, 1
  %pdf = extractvalue %struct.BSDFSample %imp, 2
  %delta = call <4 x float> @pbrt_bsdf_f_mode(ptr %mat, i32 0, ptr null, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 1)
  %expected.lo = fcmp ogt float %pdf, f0x3F75C28E
  %expected.hi = fcmp olt float %pdf, f0x3F75C291
  %expected = and i1 %expected.lo, %expected.hi
  %ft = fdiv float %pdf, 2.25
  %radiance = call i1 @sample_matches(%struct.BSDFSample %rad, float -1.0, float %pdf, float %ft, i32 6, float 1.5)
  %importance = call i1 @sample_matches(%struct.BSDFSample %imp, float -1.0, float %pdf, float %pdf, i32 6, float 1.5)
  %black = call i1 @all_channels(<4 x float> %delta, float 0.0)
  %ok1 = and i1 %expected, %radiance
  %ok2 = and i1 %ok1, %importance
  %ok3 = and i1 %ok2, %black
  ret i1 %ok3
}

define internal i1 @spherical_differentials() nounwind {
entry:
  %cam = alloca %struct.PbrtCamera, align 32
  %xf = alloca %struct.Transform, align 32
  %aux = alloca %struct.PbrtRayDiff, align 16
  call void @pbrt_xform_identity(ptr %xf)
  call void @pbrt_camera_init(ptr %cam, i32 2, ptr %xf, float -1.0, i32 16, i32 8, float 0.0, float 1.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  ; Keep CameraBase's binary32 offset in both precisions. A reciprocal
  ; multiply instead of a division changes the x derivative at this pixel.
  %eps = fdiv float 13421773.0, 268435456.0
  %px = fadd float 3.75, %eps
  %py = fadd float 2.25, %eps
  %pf = insertvalue %struct.Vec2f { float 3.75, float poison }, float 2.25, 1
  %pfx = insertvalue %struct.Vec2f %pf, float %px, 0
  %pfy = insertvalue %struct.Vec2f %pf, float %py, 1
  %r = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.5)
  %rx = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pfx, %struct.Vec2f zeroinitializer, float 0.5)
  %ry = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pfy, %struct.Vec2f zeroinitializer, float 0.5)
  %o = extractvalue %struct.Ray %r, 0
  %d = extractvalue %struct.Ray %r, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.5, float 1.0, %struct.Vec3f %o, %struct.Vec3f %d, ptr %aux)
  %diff = load %struct.PbrtRayDiff, ptr %aux, align 16
  %dx = extractvalue %struct.Vec3f %d, 0
  %rx.d = extractvalue %struct.Ray %rx, 1, 0
  %x.delta = fsub float %rx.d, %dx
  %x.slope = fdiv float %x.delta, %eps
  %x.ray = fadd float %dx, %x.slope
  %x.sign = fcmp olt float %x.ray, 0.0
  %x.off = fsub float %x.ray, %dx
  %x.ref = fadd float %dx, %x.off
  %x.actual = extractvalue %struct.PbrtRayDiff %diff, 2, 0
  %x.matches = fcmp oeq float %x.ref, %x.actual
  %dy = extractvalue %struct.Vec3f %d, 1
  %ry.d = extractvalue %struct.Ray %ry, 1, 1
  %y.delta = fsub float %ry.d, %dy
  %y.slope = fdiv float %y.delta, %eps
  %y.ray = fadd float %dy, %y.slope
  %y.sign = fcmp ogt float %y.ray, 0.0
  %y.off = fsub float %y.ray, %dy
  %y.ref = fadd float %dy, %y.off
  %y.actual = extractvalue %struct.PbrtRayDiff %diff, 3, 1
  %y.matches = fcmp oeq float %y.ref, %y.actual
  %ok1 = and i1 %x.sign, %x.matches
  %ok2 = and i1 %ok1, %y.sign
  %ok3 = and i1 %ok2, %y.matches
  ret i1 %ok3
}

@star_path = private unnamed_addr constant [24 x i8] c"build/test_tmp/star.dat\00"
@star_lens = private unnamed_addr constant [11 x i8] c"0 45 0 16\0A\00"
@aperture_gaussian = private unnamed_addr constant [9 x i8] c"gaussian\00"
@aperture_square = private unnamed_addr constant [7 x i8] c"square\00"
@aperture_pentagon = private unnamed_addr constant [9 x i8] c"pentagon\00"
@aperture_star = private unnamed_addr constant [5 x i8] c"star\00"
@aperture_external = private unnamed_addr constant [13 x i8] c"external.exr\00"
define internal i1 @star_stop() nounwind {
entry:
  %aperture_gaussian = call i32 @pbrt_aperture_kind(ptr @aperture_gaussian)
  %aperture_gaussian.ok = icmp eq i32 %aperture_gaussian, 1
  %aperture_square = call i32 @pbrt_aperture_kind(ptr @aperture_square)
  %aperture_square.ok = icmp eq i32 %aperture_square, 2
  %aperture_pentagon = call i32 @pbrt_aperture_kind(ptr @aperture_pentagon)
  %aperture_pentagon.ok = icmp eq i32 %aperture_pentagon, 5
  %aperture_star = call i32 @pbrt_aperture_kind(ptr @aperture_star)
  %aperture_star.ok = icmp eq i32 %aperture_star, 10
  %aperture_external = call i32 @pbrt_aperture_kind(ptr @aperture_external)
  %aperture_external.ok = icmp eq i32 %aperture_external, 0
  %xf = alloca %struct.Transform, align 32
  %cam = alloca %struct.PbrtCamera, align 32
  %w = alloca float, align 8
  %written = call i32 @test_write_scene(ptr @star_path, ptr @star_lens)
  %saved = icmp ne i32 %written, 0
  br i1 %saved, label %load, label %failed
load:
  %id = call i32 @pbrt_realistic_lens_load_mask(ptr @star_path, float 16.0, float 2.0, float 35.0, ptr @aperture_star)
  call i32 @lml_fs_remove(ptr @star_path)
  %valid = icmp sge i32 %id, 0
  br i1 %valid, label %trace, label %failed
failed:
  ret i1 false
trace:
  call void @pbrt_xform_identity(ptr %xf)
  %kind = add i32 %id, 3
  call void @pbrt_camera_init(ptr %cam, i32 %kind, ptr %xf, float 45.0, i32 64, i32 64, float 0.0, float 2.0, float 0.0, float 1.0, i32 7, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  ; With one planar stop there is no refraction. The star has a tip on
  ; the negative x axis and a notch on the positive x axis.
  %left = call %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr %cam, i32 %id, %struct.Vec2f { float 32.0, float 32.0 }, %struct.Vec2f { float 0.125, float 0.5 }, float 0.25, i32 7, ptr %w)
  %wl = load float, ptr %w, align 8
  %plain = call %struct.Ray @pbrt_realistic_generate_ray(ptr %cam, i32 %id, %struct.Vec2f { float 32.0, float 32.0 }, %struct.Vec2f { float 0.125, float 0.5 }, float 0.25, i32 7)
  %right = call %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr %cam, i32 %id, %struct.Vec2f { float 32.0, float 32.0 }, %struct.Vec2f { float 0.875, float 0.5 }, float 0.25, i32 7, ptr %w)
  %wr = load float, ptr %w, align 8
  call void @pbrt_realistic_lens_release(i32 %id)
  %o = extractvalue %struct.Ray %left, 0
  %d = extractvalue %struct.Ray %left, 1
  %ox = extractvalue %struct.Vec3f %o, 0
  %oz = extractvalue %struct.Vec3f %o, 2
  %dx = extractvalue %struct.Vec3f %d, 0
  %dz = extractvalue %struct.Vec3f %d, 2
  %slope = fdiv float %ox, %oz
  %predicted = fmul float %slope, %dz
  %delta = fsub float %predicted, %dx
  %err = call float @llvm.fabs.f32(float %delta)
  %op = extractvalue %struct.Ray %plain, 0
  %dp = extractvalue %struct.Ray %plain, 1
  %blocked = extractvalue %struct.Ray %right, 1
  %time = extractvalue %struct.Ray %right, 2
  %medium = extractvalue %struct.Ray %right, 3
  %transmission = fcmp ogt float %wl, 0.25
  %normalized = fcmp olt float %wl, 0.375
  %through = fcmp olt float %dx, -0.125
  %forward = fcmp ogt float %dz, 0.96875
  %distance = fsub float %oz, f0x3D3851EC
  %distance.err = call float @llvm.fabs.f32(float %distance)
  %plane = fcmp olt float %distance.err, f0x358637BD
  %ray = fcmp olt float %err, f0x358637BD
  %same.o = call i1 @near3(%struct.Vec3f %op, %struct.Vec3f %o)
  %same.d = call i1 @near3(%struct.Vec3f %dp, %struct.Vec3f %d)
  %dark = fcmp oeq float %wr, 0.0
  %zero = call i1 @near3(%struct.Vec3f %blocked, %struct.Vec3f zeroinitializer)
  %timestamp = fcmp oeq float %time, 0.25
  %medium.id = icmp eq i32 %medium, 7
  %ok1 = and i1 %aperture_gaussian.ok, %aperture_square.ok
  %ok2 = and i1 %ok1, %aperture_pentagon.ok
  %ok3 = and i1 %ok2, %aperture_star.ok
  %ok4 = and i1 %ok3, %aperture_external.ok
  %ok5 = and i1 %ok4, %transmission
  %ok6 = and i1 %ok5, %normalized
  %ok7 = and i1 %ok6, %through
  %ok8 = and i1 %ok7, %forward
  %ok9 = and i1 %ok8, %plane
  %ok10 = and i1 %ok9, %ray
  %ok11 = and i1 %ok10, %same.o
  %ok12 = and i1 %ok11, %same.d
  %ok13 = and i1 %ok12, %dark
  %ok14 = and i1 %ok13, %zero
  %ok15 = and i1 %ok14, %timestamp
  %ok16 = and i1 %ok15, %medium.id
  ret i1 %ok16
}

@curve_name = private unnamed_addr constant [7 x i8] c"strand\00"
; A negative face index identifies a strand sampled at its center.
define internal i1 @target_at(ptr %tree, %struct.Vec3f %expected, i32 %face) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %ro = insertvalue %struct.Vec3f %expected, float 0.0, 2
  %rd = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %z = extractvalue %struct.Vec3f %expected, 2
  %short = fsub float %z, 0.25
  %long = fadd float %z, 0.25
  %early = call i32 @pbrt_bvh_intersect(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float %short, ptr %si)
  %late = call i32 @pbrt_bvh_intersect(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float %long, ptr %si)
  %shadow.short = call i32 @pbrt_bvh_intersect_p(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float %short)
  %shadow.long = call i32 @pbrt_bvh_intersect_p(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float %long)
  %miss = icmp eq i32 %early, 0
  %hit = icmp ne i32 %late, 0
  %clear = icmp eq i32 %shadow.short, 0
  %blocked = icmp ne i32 %shadow.long, 0
  %closest = and i1 %miss, %hit
  %shadow = and i1 %clear, %blocked
  %valid = and i1 %closest, %shadow
  br i1 %valid, label %check, label %failed
failed:
  ret i1 false
check:
  %surface = load %struct.SurfaceInteraction, ptr %si, align 32
  %p = extractvalue %struct.SurfaceInteraction %surface, 0
  %t = extractvalue %struct.SurfaceInteraction %surface, 8
  %u = extractvalue %struct.SurfaceInteraction %surface, 7, 0
  %v = extractvalue %struct.SurfaceInteraction %surface, 7, 1
  %delta = fsub float %t, %z
  %err = call float @llvm.fabs.f32(float %delta)
  %dist = fcmp olt float %err, f0x3727C5AC
  %point = call i1 @near3(%struct.Vec3f %p, %struct.Vec3f %expected)
  %center.u = fcmp oeq float %u, 0.5
  %center.v = fcmp oeq float %v, 0.5
  %center = and i1 %center.u, %center.v
  %id = extractvalue %struct.SurfaceInteraction %surface, 12
  %mapped = icmp eq i32 %id, %face
  %strand = icmp slt i32 %face, 0
  %target = select i1 %strand, i1 %center, i1 %mapped
  %position = and i1 %dist, %point
  %ok = and i1 %position, %target
  ret i1 %ok
}

define internal void @make_strand(ptr captures(none) %cv, float %y) nounwind memory(argmem: write) {
entry:
  %p0 = insertvalue %struct.Vec3f { float -0.75, float 0.0, float 2.0 }, float %y, 1
  %p1 = insertvalue %struct.Vec3f { float -0.25, float 0.0, float 2.0 }, float %y, 1
  %p2 = insertvalue %struct.Vec3f { float 0.25, float 0.0, float 2.0 }, float %y, 1
  %p3 = insertvalue %struct.Vec3f { float 0.75, float 0.0, float 2.0 }, float %y, 1
  %c0 = insertvalue %struct.PbrtCurve zeroinitializer, %struct.Vec3f %p0, 0
  %c1 = insertvalue %struct.PbrtCurve %c0, %struct.Vec3f %p1, 1
  %c2 = insertvalue %struct.PbrtCurve %c1, %struct.Vec3f %p2, 2
  %c3 = insertvalue %struct.PbrtCurve %c2, %struct.Vec3f %p3, 3
  %c4 = insertvalue %struct.PbrtCurve %c3, float 0.25, 4
  %c5 = insertvalue %struct.PbrtCurve %c4, float 0.25, 5
  %c6 = insertvalue %struct.PbrtCurve %c5, float 1.0, 7
  %curve = insertvalue %struct.PbrtCurve %c6, i32 -1, 14
  store %struct.PbrtCurve %curve, ptr %cv, align 8
  ret void
}

define internal i1 @curve_instances() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %xf = alloca %struct.Transform, align 32
  %cv = alloca %struct.PbrtCurve, align 16
  call void @pbrt_scene_init(ptr %sc)
  %proto = call ptr @pbrt_scene_begin_proto(ptr %sc, ptr @curve_name)
  %found = call ptr @pbrt_scene_find_proto(ptr %sc, ptr @curve_name)
  %exists = icmp ne ptr %proto, null
  %same = icmp eq ptr %proto, %found
  %named = and i1 %exists, %same
  br i1 %named, label %build, label %free
build:
  call void @make_strand(ptr %cv, float 0.0)
  %world = call i32 @pbrt_scene_add_curve(ptr %sc, ptr %cv)
  %local = call i32 @pbrt_proto_add_curve(ptr %proto, ptr %cv)
  call void @pbrt_xform_translate(%struct.Vec3f { float 4.0, float 0.0, float 3.0 }, ptr %xf)
  %id = call i32 @pbrt_scene_add_instance(ptr %sc, ptr %proto, ptr %xf, i32 0)
  %world.ok = icmp eq i32 %world, 0
  %local.ok = icmp eq i32 %local, 0
  %id.ok = icmp eq i32 %id, 0
  %curves = and i1 %world.ok, %local.ok
  %added = and i1 %curves, %id.ok
  br i1 %added, label %finalize, label %free
finalize:
  ; Invalidate the caller's storage before the scene builds either BVH.
  store %struct.PbrtCurve zeroinitializer, ptr %cv, align 16
  call void @pbrt_xform_identity(ptr %xf)
  %w = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 0
  %h = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 1
  %x1 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 4
  %y1 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 5
  store i32 1, ptr %w, align 4
  store i32 1, ptr %h, align 4
  store i32 1, ptr %x1, align 4
  store i32 1, ptr %y1, align 4
  %rc = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %rc, 0
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 42
  %aux = load ptr, ptr %ap, align 8
  %present = icmp ne ptr %aux, null
  %valid = and i1 %ready, %present
  br i1 %valid, label %inspect, label %free
inspect:
  %ip = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 0
  %np = getelementptr %struct.PbrtSceneAux, ptr %aux, i64 0, i32 1
  %inst = load ptr, ptr %ip, align 8
  %n = load i32, ptr %np, align 4
  %one = icmp eq i32 %n, 1
  %live = icmp ne ptr %inst, null
  %good = and i1 %one, %live
  br i1 %good, label %trace, label %free
trace:
  %pp = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 0
  %mp = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 3
  %root = load ptr, ptr %pp, align 8
  %motion = load ptr, ptr %mp, align 8
  %expected = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 10
  %matches = icmp eq ptr %root, %expected
  %stationary = icmp eq ptr %motion, null
  %child = and i1 %matches, %stationary
  %tree = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %a = call i1 @target_at(ptr %tree, %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, i32 -1)
  %b = call i1 @target_at(ptr %tree, %struct.Vec3f { float 4.0, float 0.0, float 5.0 }, i32 -1)
  %hits = and i1 %a, %b
  %ok = and i1 %child, %hits
  br label %free
free:
  %result = phi i1 [ false, %entry ], [ false, %build ], [ false, %finalize ], [ false, %inspect ], [ %ok, %trace ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %result
}

@parallel_prototypes_path = private unnamed_addr constant [36 x i8] c"tests/data/parallel-prototypes.pbrt\00"
define internal i1 @parallel_prototypes() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  call void @lml_parallel_init(i32 2)
  %rc = call i32 @pbrt_parse_scene_file(ptr @parallel_prototypes_path, ptr %sc)
  call void @lml_parallel_cleanup()
  %parsed = icmp ne i32 %rc, 0
  br i1 %parsed, label %build, label %free
build:
  %built = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %built, 0
  br i1 %ready, label %trace, label %free
trace:
  %tree = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %d = call i1 @target_at(ptr %tree, %struct.Vec3f { float 0.0, float 0.0, float 5.0 }, i32 13)
  %b = call i1 @target_at(ptr %tree, %struct.Vec3f { float 3.0, float 0.0, float 3.0 }, i32 11)
  %a = call i1 @target_at(ptr %tree, %struct.Vec3f { float 6.0, float 0.0, float 2.0 }, i32 10)
  %c = call i1 @target_at(ptr %tree, %struct.Vec3f { float 9.0, float 0.0, float 4.0 }, i32 12)
  %ab = and i1 %a, %b
  %cd = and i1 %c, %d
  %all = and i1 %ab, %cd
  br label %free
free:
  %valid = phi i1 [ false, %entry ], [ false, %build ], [ %all, %trace ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %valid
}

; One horizontal strand per row. Cross the parallel fill threshold by one
; and check both sides of each 4096-strand batch, including the last row.
define internal i1 @parallel_curves() nounwind {
entry:
  %tree = alloca %struct.PbrtBVH, align 32
  %curves = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.PbrtCurve, ptr null, i64 32769) to i64))
  %have = icmp ne ptr %curves, null
  br i1 %have, label %fill, label %failed
failed:
  ret i1 false
fill:
  %i = phi i64 [ 0, %entry ], [ %next, %fill ]
  %y = uitofp i64 %i to float
  %cv = getelementptr %struct.PbrtCurve, ptr %curves, i64 %i
  call void @make_strand(ptr %cv, float %y)
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, 32769
  br i1 %more, label %fill, label %build
build:
  store %struct.PbrtBVH zeroinitializer, ptr %tree, align 32
  call void @lml_parallel_init(i32 2)
  %rc = call i32 @pbrt_bvh_build_ex(ptr %tree, ptr null, i32 0, ptr null, i32 0, ptr %curves, i32 32769, ptr null, i32 0, ptr null)
  call void @lml_parallel_cleanup()
  %ready = icmp ne i32 %rc, 0
  %np = getelementptr %struct.PbrtBVH, ptr %tree, i64 0, i32 3
  %n = load i32, ptr %np, align 4
  %complete = icmp eq i32 %n, 32769
  %ok = and i1 %ready, %complete
  br i1 %ok, label %trace, label %free
trace:
  %row = phi i32 [ 0, %build ], [ %inc, %advance ]
  %v = uitofp i32 %row to float
  %target = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, float %v, 1
  %hit = call i1 @target_at(ptr %tree, %struct.Vec3f %target, i32 -1)
  br i1 %hit, label %advance, label %free
advance:
  %odd = and i32 %row, 1
  %last = icmp ne i32 %odd, 0
  %step = select i1 %last, i32 1, i32 4095
  %inc = add i32 %row, %step
  %again = icmp ult i32 %inc, 32769
  br i1 %again, label %trace, label %free
free:
  %valid = phi i1 [ false, %build ], [ false, %trace ], [ true, %advance ]
  call void @pbrt_bvh_free(ptr %tree)
  call void @lml_free(ptr %curves)
  ret i1 %valid
}

define internal i1 @distribution_sample(ptr %table, %struct.Vec2f %u, %struct.Vec2f %expected, float %density) nounwind {
entry:
  %pdf = alloca float, align 4
  store float -1.0, ptr %pdf, align 4
  %p = call %struct.Vec2f @pbrt_pc2d_sample(ptr %table, %struct.Vec2f %u, ptr %pdf)
  %x = extractvalue %struct.Vec2f %p, 0
  %y = extractvalue %struct.Vec2f %p, 1
  %ex = extractvalue %struct.Vec2f %expected, 0
  %ey = extractvalue %struct.Vec2f %expected, 1
  %dx = fsub float %x, %ex
  %dy = fsub float %y, %ey
  %ax = call float @llvm.fabs.f32(float %dx)
  %ay = call float @llvm.fabs.f32(float %dy)
  %xok = fcmp olt float %ax, f0x358637BD
  %yok = fcmp olt float %ay, f0x358637BD
  %mass = load float, ptr %pdf, align 4
  %rev = call float @pbrt_pc2d_pdf(ptr %table, %struct.Vec2f %p)
  %forward = fcmp oeq float %mass, %density
  %reverse = fcmp oeq float %rev, %mass
  %ok1 = and i1 %xok, %yok
  %ok2 = and i1 %ok1, %forward
  %ok3 = and i1 %ok2, %reverse
  ret i1 %ok3
}

; Clipping negative channels before averaging gives weights 5 and 1.
; The opposite alpha pattern must not contribute to radiance.
define internal i1 @environment(i32 %format) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 16
  %light = alloca %struct.PbrtLight, align 16
  %rc = call i32 @pbrt_image_init(ptr %img, i32 128, i32 128, i32 4, i32 %format, i32 0)
  %valid = icmp ne i32 %rc, 0
  br i1 %valid, label %fill, label %fail
fail:
  ret i1 false
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %x = and i32 %i, 127
  %y = lshr i32 %i, 7
  %left = icmp ult i32 %x, 64
  %top = icmp ult i32 %y, 64
  %bright = and i1 %left, %top
  %r = select i1 %bright, float 4.0, float -2.0
  %g = select i1 %bright, float 5.0, float 1.0
  %b = select i1 %bright, float 6.0, float 2.0
  %a = select i1 %bright, float 0.0, float 1.0
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 0, float %r)
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 1, float %g)
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 2, float %b)
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 3, float %a)
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, 16384
  br i1 %more, label %fill, label %build
build:
  store %struct.PbrtLight zeroinitializer, ptr %light, align 16
  store i32 5, ptr %light, align 4
  %rgb = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %scale = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %aux = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %fp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  %cp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  store %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, ptr %rgb, align 4
  store float 1.0, ptr %scale, align 4
  store ptr %img, ptr %aux, align 8
  call void @pbrt_light_preprocess(ptr %light, ptr null, %struct.Bounds3f { %struct.Vec3f zeroinitializer, %struct.Vec3f { float 2.0, float 2.0, float 2.0 } })
  %full = load ptr, ptr %fp, align 8
  %comp = load ptr, ptr %cp, align 8
  %f = icmp ne ptr %full, null
  %c = icmp ne ptr %comp, null
  %both = and i1 %f, %c
  %distinct = icmp ne ptr %full, %comp
  %ready = and i1 %both, %distinct
  br i1 %ready, label %sample, label %cleanup
sample:
  ; (2.5 + 3 * 0.5) / 4 = 1. Compensation removes all dark texels.
  %high = call i1 @distribution_sample(ptr %full, %struct.Vec2f { float 0.625, float 0.375 }, %struct.Vec2f { float 0.375, float 0.25 }, float 2.5)
  %low = call i1 @distribution_sample(ptr %full, %struct.Vec2f { float 0.9375, float 0.875 }, %struct.Vec2f { float 0.9375, float 0.75 }, float 0.5)
  %only = call i1 @distribution_sample(ptr %comp, %struct.Vec2f { float 0.5, float 0.5 }, %struct.Vec2f { float 0.25, float 0.25 }, float 4.0)
  %dark = call float @pbrt_pc2d_pdf(ptr %comp, %struct.Vec2f { float 0.9375, float 0.75 })
  %zero = fcmp oeq float %dark, 0.0
  %all = and i1 %high, %low
  %filtered = and i1 %only, %zero
  %correct = and i1 %all, %filtered
  br label %cleanup
cleanup:
  %result = phi i1 [ false, %build ], [ %correct, %sample ]
  call void @pbrt_light_free(ptr %light)
  call void @pbrt_image_free(ptr %img)
  ret i1 %result
}

define internal i1 @compensated_environment() nounwind {
entry:
  call void @lml_parallel_init(i32 2)
  %full = call i1 @environment(i32 2)
  %half = call i1 @environment(i32 1)
  call void @lml_parallel_cleanup()
  %both = and i1 %full, %half
  ret i1 %both
}

define internal i1 @rgb_primary(ptr %img, i32 %coord, %struct.Vec3f %expected, float %alpha) nounwind {
entry:
  %v0 = call float @pbrt_image_get_channel(ptr %img, i32 %coord, i32 %coord, i32 0, i32 0)
  %e0 = extractvalue %struct.Vec3f %expected, 0
  %d0 = fsub float %v0, %e0
  %a0 = call float @llvm.fabs.f32(float %d0)
  %ch0 = fcmp olt float %a0, f0x358637BD
  %v1 = call float @pbrt_image_get_channel(ptr %img, i32 %coord, i32 %coord, i32 1, i32 0)
  %e1 = extractvalue %struct.Vec3f %expected, 1
  %d1 = fsub float %v1, %e1
  %a1 = call float @llvm.fabs.f32(float %d1)
  %ch1 = fcmp olt float %a1, f0x358637BD
  %v2 = call float @pbrt_image_get_channel(ptr %img, i32 %coord, i32 %coord, i32 2, i32 0)
  %e2 = extractvalue %struct.Vec3f %expected, 2
  %d2 = fsub float %v2, %e2
  %a2 = call float @llvm.fabs.f32(float %d2)
  %ch2 = fcmp olt float %a2, f0x358637BD
  %v3 = call float @pbrt_image_get_channel(ptr %img, i32 %coord, i32 %coord, i32 3, i32 0)
  %ch3 = fcmp oeq float %v3, %alpha
  %ok1 = and i1 %ch0, %ch1
  %ok2 = and i1 %ok1, %ch2
  %ok3 = and i1 %ok2, %ch3
  ret i1 %ok3
}

define internal i1 @convert_image(i32 %space, i32 %size, %struct.Vec3f %red, %struct.Vec3f %blue) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 16
  %rc = call i32 @pbrt_image_init(ptr %img, i32 %size, i32 %size, i32 4, i32 2, i32 0)
  %valid = icmp ne i32 %rc, 0
  br i1 %valid, label %fill, label %fail
fail:
  ret i1 false
fill:
  %end = sub nsw i32 %size, 1
  %tag = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 5
  store i32 %space, ptr %tag, align 4
  call void @pbrt_image_set_channel(ptr %img, i32 0, i32 0, i32 0, float 1.0)
  call void @pbrt_image_set_channel(ptr %img, i32 0, i32 0, i32 3, float 0.25)
  call void @pbrt_image_set_channel(ptr %img, i32 %end, i32 %end, i32 2, float 1.0)
  call void @pbrt_image_set_channel(ptr %img, i32 %end, i32 %end, i32 3, float 0.75)
  call void @pbrt_image_convert_to_srgb(ptr %img)
  %value = load i32, ptr %tag, align 4
  %srgb = icmp eq i32 %value, 1
  %r = call i1 @rgb_primary(ptr %img, i32 0, %struct.Vec3f %red, float 0.25)
  %b = call i1 @rgb_primary(ptr %img, i32 %end, %struct.Vec3f %blue, float 0.75)
  call void @pbrt_image_convert_to_srgb(ptr %img)
  %r2 = call i1 @rgb_primary(ptr %img, i32 0, %struct.Vec3f %red, float 0.25)
  %b2 = call i1 @rgb_primary(ptr %img, i32 %end, %struct.Vec3f %blue, float 0.75)
  call void @pbrt_image_free(ptr %img)
  %ok1 = and i1 %srgb, %r
  %ok2 = and i1 %ok1, %b
  %ok3 = and i1 %ok2, %r2
  %ok4 = and i1 %ok3, %b2
  ret i1 %ok4
}

define internal i1 @convert_primaries() nounwind {
entry:
  call void @lml_parallel_init(i32 2)
  %p3 = call i1 @convert_image(i32 2, i32 2, %struct.Vec3f { float f0x3F9CC984, float f0xBD2C4AAC, float f0xBCA0EE22 }, %struct.Vec3f { float f0x00000000, float f0x00000000, float f0x3F8C950C })
  %rec2020 = call i1 @convert_image(i32 3, i32 128, %struct.Vec3f { float f0x3FD486AF, float f0xBDFF1B4E, float f0xBC94BD5C }, %struct.Vec3f { float f0xBD9523DC, float f0xBC08C536, float f0x3F8F337B })
  %aces = call i1 @convert_image(i32 4, i32 2, %struct.Vec3f { float f0x4023B56F, float f0xBE8E54AA, float f0xBC8CB1F5 }, %struct.Vec3f { float f0xBEC892C0, float f0xBDBF76F3, float f0x3F8A66FF })
  call void @lml_parallel_cleanup()
  %ok1 = and i1 %p3, %rec2020
  %ok2 = and i1 %ok1, %aces
  ret i1 %ok2
}

@sensor_nikon = private unnamed_addr constant [11 x i8] c"nikon_d850\00"
@sensor_cie = private unnamed_addr constant [8 x i8] c"cie1931\00"

define internal i1 @box_sensor_splats() nounwind {
entry:
  %film = alloca %struct.PbrtFilm, align 16
  %filter = alloca %struct.PbrtFilter, align 8
  store %struct.PbrtFilter { i32 0, float 0.5, float 0.5, float 0.0, float 0.0 }, ptr %filter, align 8
  %init = call i32 @pbrt_film_init(ptr %film, i32 2, i32 1, i32 1, i32 0, i32 2, i32 1, float 1.5, ptr %filter)
  %ready = icmp ne i32 %init, 0
  br i1 %ready, label %sensors, label %failed
sensors:
  %flags = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 10
  call void @pbrt_film_set_sensor(ptr %film, ptr @sensor_nikon)
  %named = call ptr @pbrt_film_sensor_lut(ptr %film)
  %flags0 = load i32, ptr %flags, align 4
  %sid0 = and i32 %flags0, 496
  %nikon = icmp eq i32 %sid0, 208
  %present = icmp ne ptr %named, null
  call void @pbrt_film_set_sensor(ptr %film, ptr @sensor_cie)
  %cie = call ptr @pbrt_film_sensor_lut(ptr %film)
  %flags1 = load i32, ptr %flags, align 4
  %sid1 = and i32 %flags1, 496
  %reset = icmp eq i32 %sid1, 0
  %changed = icmp ne ptr %cie, %named
  call void @pbrt_film_alloc_splats(ptr %film)
  %sums = load ptr, ptr %slot, align 8
  %allocated = icmp ne ptr %sums, null
  br i1 %allocated, label %splats, label %free
splats:
  ; CIE XYZ at 555 nm is (0.5120501, 1, 0.005749999). The standalone
  ; sRGB conversion preserves its negative blue component.
  %swl = insertvalue %struct.SampledWavelengths { <4 x float> splat (float 555.0), <4 x float> poison }, <4 x float> splat (float 1.0), 1
  %rgb = call %struct.Vec3f @pbrt_spectrum_to_sensor_rgb(<4 x float> splat (float 1.0), %struct.SampledWavelengths %swl)
  %c0 = extractvalue %struct.Vec3f %rgb, 0
  %delta0 = fsub float %c0, f0x3DF44F5D
  %abs0 = call float @llvm.fabs.f32(float %delta0)
  %color0 = fcmp olt float %abs0, f0x3A83126F
  %c1 = extractvalue %struct.Vec3f %rgb, 1
  %delta1 = fsub float %c1, f0x3FB0A0E4
  %abs1 = call float @llvm.fabs.f32(float %delta1)
  %color1 = fcmp olt float %abs1, f0x3A83126F
  %c2 = extractvalue %struct.Vec3f %rgb, 2
  %delta2 = fsub float %c2, f0xBE2D7BA6
  %abs2 = call float @llvm.fabs.f32(float %delta2)
  %color2 = fcmp olt float %abs2, f0x3A83126F
  ; Pixel zero is outside the crop. The two center splats contribute
  ; min(2 * 1, 1.5) + min(2 * 0.25, 1.5) = 2 times the CIE triplet.
  call void @pbrt_film_set_imaging_ratio(ptr %film, float 2.0)
  call void @pbrt_film_add_splat(ptr %film, i32 0, i32 0, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl)
  call void @pbrt_film_add_splat(ptr %film, i32 1, i32 0, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl)
  call void @pbrt_film_add_splat(ptr %film, i32 1, i32 0, <4 x float> splat (float 0.25), %struct.SampledWavelengths %swl)
  %p0 = getelementptr double, ptr %sums, i32 0
  %v0 = load double, ptr %p0, align 8
  %sum0 = fcmp oeq double %v0, 0.0
  %p1 = getelementptr double, ptr %sums, i32 1
  %v1 = load double, ptr %p1, align 8
  %sum1 = fcmp oeq double %v1, 0.0
  %p2 = getelementptr double, ptr %sums, i32 2
  %v2 = load double, ptr %p2, align 8
  %sum2 = fcmp oeq double %v2, 0.0
  %p3 = getelementptr double, ptr %sums, i32 3
  %v3 = load double, ptr %p3, align 8
  %d3 = fsub double %v3, f0x3FF062B6E42D3BA2
  %e3 = call double @llvm.fabs.f64(double %d3)
  %sum3 = fcmp olt double %e3, f0x3E8AD7F29ABCAF48
  %p4 = getelementptr double, ptr %sums, i32 4
  %v4 = load double, ptr %p4, align 8
  %sum4 = fcmp oeq double %v4, 2.0
  %p5 = getelementptr double, ptr %sums, i32 5
  %v5 = load double, ptr %p5, align 8
  %d5 = fsub double %v5, f0x3F878D4F9A8334BA
  %e5 = call double @llvm.fabs.f64(double %d5)
  %sum5 = fcmp olt double %e5, f0x3E212E0BE826D695
  %ok1 = and i1 %nikon, %present
  %ok2 = and i1 %ok1, %reset
  %ok3 = and i1 %ok2, %changed
  %ok4 = and i1 %ok3, %color0
  %ok5 = and i1 %ok4, %color1
  %ok6 = and i1 %ok5, %color2
  %ok7 = and i1 %ok6, %sum0
  %ok8 = and i1 %ok7, %sum1
  %ok9 = and i1 %ok8, %sum2
  %ok10 = and i1 %ok9, %sum3
  %ok11 = and i1 %ok10, %sum4
  %ok12 = and i1 %ok11, %sum5
  br label %free
free:
  %valid = phi i1 [ false, %sensors ], [ %ok12, %splats ]
  call void @pbrt_film_free(ptr %film)
  ret i1 %valid
failed:
  ret i1 false
}

define internal i1 @near3(%struct.Vec3f %a, %struct.Vec3f %b) nounwind {
entry:
  %v = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %b)
  %d = call float @pbrt_vec3_dot(%struct.Vec3f %v, %struct.Vec3f %v)
  %ok = fcmp olt float %d, f0x2EDBE6FF
  ret i1 %ok
}

define internal i1 @hit_frame(ptr %tree, %struct.Vec3f %p, %struct.Vec3f %du, %struct.Vec3f %dv, %struct.Vec3f %n) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %z = extractvalue %struct.Vec3f %p, 2
  %above = fadd float %z, 1.0
  %ro = insertvalue %struct.Vec3f %p, float %above, 2
  %hit = call i32 @pbrt_bvh_intersect(ptr %tree, %struct.Vec3f %ro, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, float 2.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  br i1 %found, label %inspect, label %failed
inspect:
  %uvp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %uv = load %struct.Vec2f, ptr %uvp, align 4
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %uok = fcmp oeq float %u, 0.25
  %vok = fcmp oeq float %v, 0.25
  %ep = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %e = load %struct.Vec3f, ptr %ep, align 4
  %ex = extractvalue %struct.Vec3f %e, 0
  %ey = extractvalue %struct.Vec3f %e, 1
  %ez = extractvalue %struct.Vec3f %e, 2
  %xok = fcmp oge float %ex, 0.0
  %yok = fcmp oge float %ey, 0.0
  %zok = fcmp ogt float %ez, 0.0
  %point.slot = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %point = load %struct.Vec3f, ptr %point.slot, align 4
  %point.ok = call i1 @near3(%struct.Vec3f %point, %struct.Vec3f %p)
  %wo.slot = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %wo = load %struct.Vec3f, ptr %wo.slot, align 4
  %wo.ok = call i1 @near3(%struct.Vec3f %wo, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %normal.slot = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %normal = load %struct.Vec3f, ptr %normal.slot, align 4
  %normal.ok = call i1 @near3(%struct.Vec3f %normal, %struct.Vec3f %n)
  %shading.slot = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %shading = load %struct.Vec3f, ptr %shading.slot, align 4
  %shading.ok = call i1 @near3(%struct.Vec3f %shading, %struct.Vec3f %n)
  %dpdu.slot = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %dpdu = load %struct.Vec3f, ptr %dpdu.slot, align 4
  %dpdu.ok = call i1 @near3(%struct.Vec3f %dpdu, %struct.Vec3f %du)
  %dpdv.slot = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 6
  %dpdv = load %struct.Vec3f, ptr %dpdv.slot, align 4
  %dpdv.ok = call i1 @near3(%struct.Vec3f %dpdv, %struct.Vec3f %dv)
  %ok1 = and i1 %uok, %vok
  %ok2 = and i1 %ok1, %xok
  %ok3 = and i1 %ok2, %yok
  %ok4 = and i1 %ok3, %zok
  %ok5 = and i1 %ok4, %point.ok
  %ok6 = and i1 %ok5, %wo.ok
  %ok7 = and i1 %ok6, %normal.ok
  %ok8 = and i1 %ok7, %shading.ok
  %ok9 = and i1 %ok8, %dpdu.ok
  %ok10 = and i1 %ok9, %dpdv.ok
  ret i1 %ok10
failed:
  ret i1 false
}

@tilted = private constant [3 x %struct.Vec3f] [
  %struct.Vec3f { float 0.0, float 0.0, float 1.0 },
  %struct.Vec3f { float 2.0, float 0.0, float 2.0 },
  %struct.Vec3f { float 0.0, float 2.0, float 1.0 }
], align 16
@domain = private constant [3 x %struct.Vec2f] [
  %struct.Vec2f zeroinitializer,
  %struct.Vec2f { float 1.0, float 0.0 },
  %struct.Vec2f { float 0.0, float 1.0 }
], align 16
@triangle = private constant [3 x i32] [i32 0, i32 1, i32 2], align 4

; A second instance applies the exact inverse to the first hit's entire
; surface interaction. Translation affects the point alone, nonuniform
; scale affects the tangent and normal by different factors.
define internal i1 @instance_frame_round_trip() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 16
  %base = alloca %struct.PbrtBVH, align 16
  %shifted = alloca %struct.PbrtBVH, align 16
  %nested = alloca %struct.PbrtBVH, align 16
  %inst = alloca %struct.PbrtInstance, align 32
  %inverse = alloca %struct.PbrtInstance, align 32
  %s = alloca %struct.Transform, align 32
  %t = alloca %struct.Transform, align 32
  store %struct.PbrtTriMesh { i32 3, i32 1, ptr @tilted, ptr null, ptr @domain, ptr @triangle, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %mesh, align 16
  %rc = call i32 @pbrt_bvh_build(ptr %base, ptr %mesh, i32 1)
  %ready = icmp ne i32 %rc, 0
  br i1 %ready, label %transform, label %failed
transform:
  store %struct.PbrtInstance zeroinitializer, ptr %inst, align 32
  store %struct.PbrtInstance zeroinitializer, ptr %inverse, align 32
  store ptr %base, ptr %inst, align 8
  store ptr %shifted, ptr %inverse, align 8
  %xf = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 1
  %inv = getelementptr %struct.PbrtInstance, ptr %inverse, i64 0, i32 1
  call void @pbrt_xform_scale(float 2.0, float 4.0, float 0.5, ptr %s)
  call void @pbrt_xform_translate(%struct.Vec3f { float 4.0, float -3.0, float 2.0 }, ptr %t)
  call void @pbrt_xform_mul(ptr %t, ptr %s, ptr %xf)
  %mi = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %im = getelementptr %struct.Transform, ptr %inv, i64 0, i32 1
  %fwd = load %struct.SquareMatrix4, ptr %xf, align 16
  %rev = load %struct.SquareMatrix4, ptr %mi, align 16
  store %struct.SquareMatrix4 %rev, ptr %inv, align 16
  store %struct.SquareMatrix4 %fwd, ptr %im, align 16
  %p = insertvalue %struct.Vec3f { float 0.5, float 0.5, float poison }, float 1.25, 2
  %q = insertvalue %struct.Vec3f { float 5.0, float -1.0, float poison }, float 2.625, 2
  %back = call %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr %inv, %struct.Vec3f %q)
  %point = call i1 @near3(%struct.Vec3f %back, %struct.Vec3f %p)
  %local = call i1 @hit_frame(ptr %base, %struct.Vec3f %p, %struct.Vec3f { float 2.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 2.0, float 0.0 }, %struct.Vec3f { float f0xBEE4F92E, float 0.0, float f0x3F64F92E })
  %rc1 = call i32 @pbrt_bvh_build_ex(ptr %shifted, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr %inst, i32 1, ptr null)
  %valid1 = icmp ne i32 %rc1, 0
  br i1 %valid1, label %first, label %free_base
first:
  %world = call i1 @hit_frame(ptr %shifted, %struct.Vec3f %q, %struct.Vec3f { float 4.0, float 0.0, float 0.5 }, %struct.Vec3f { float 0.0, float 8.0, float 0.0 }, %struct.Vec3f { float f0xBDFE05EC, float 0.0, float f0x3F7E05EC })
  %rc2 = call i32 @pbrt_bvh_build_ex(ptr %nested, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr %inverse, i32 1, ptr null)
  %valid2 = icmp ne i32 %rc2, 0
  br i1 %valid2, label %second, label %free_shifted
second:
  %round = call i1 @hit_frame(ptr %nested, %struct.Vec3f %p, %struct.Vec3f { float 2.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 2.0, float 0.0 }, %struct.Vec3f { float f0xBEE4F92E, float 0.0, float f0x3F64F92E })
  %a = and i1 %point, %local
  %b = and i1 %world, %round
  %pass = and i1 %a, %b
  call void @pbrt_bvh_free(ptr %nested)
  br label %free_shifted
free_shifted:
  %both = phi i1 [ %pass, %second ], [ false, %first ]
  call void @pbrt_bvh_free(ptr %shifted)
  br label %free_base
free_base:
  %result = phi i1 [ %both, %free_shifted ], [ false, %transform ]
  call void @pbrt_bvh_free(ptr %base)
  ret i1 %result
failed:
  ret i1 false
}

@gzip_fixture = private unnamed_addr constant [32 x i8] c"tests/data/gzip-members.pbrt.gz\00"
@gzip_child = private unnamed_addr constant [34 x i8] c"build/test_tmp/gzip-input.pbrt.gz\00"
@gzip_root = private unnamed_addr constant [30 x i8] c"build/test_tmp/gzip-root.pbrt\00"
@gzip_include = private unnamed_addr constant [30 x i8] c"Include \22gzip-input.pbrt.gz\22\0A\00"
@gzip_name = private unnamed_addr constant [15 x i8] c"split-name.exr\00"

define internal i1 @gzip_scene(ptr %path, i32 %expected_lights) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %status = call i32 @pbrt_parse_scene_file(ptr %path, ptr %sc)
  %parsed = icmp ne i32 %status, 0
  %negative = icmp slt i32 %expected_lights, 0
  br i1 %parsed, label %name, label %free
name:
  %filename = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 7
  %file = load ptr, ptr %filename, align 8
  %missing = icmp eq ptr %file, null
  %invalid = or i1 %negative, %missing
  br i1 %invalid, label %free, label %inspect
inspect:
  %equal = call i32 @lml_str_eq(ptr %file, ptr @gzip_name)
  %named = icmp ne i32 %equal, 0
  %wp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 0
  %hp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1, i32 1
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %s = load i32, ptr %sp, align 4
  %l = load i32, ptr %lp, align 4
  %width = icmp eq i32 %w, 7
  %height = icmp eq i32 %h, 5
  %sphere = icmp eq i32 %s, 1
  %lights = icmp eq i32 %l, %expected_lights
  %size = and i1 %width, %height
  %film = and i1 %size, %named
  %world = and i1 %sphere, %lights
  %same = and i1 %film, %world
  br label %free
free:
  %valid = phi i1 [ %negative, %entry ], [ false, %name ], [ %same, %inspect ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %valid
}

define internal i1 @gzip_case(ptr %data, i64 %n, i32 %lights) nounwind {
entry:
  %r = call i32 @pbrt_write_entire_file(ptr @gzip_child, ptr %data, i64 %n)
  %wrote = icmp ne i32 %r, 0
  br i1 %wrote, label %parse, label %failed
parse:
  %direct = call i1 @gzip_scene(ptr @gzip_child, i32 %lights)
  %included = call i1 @gzip_scene(ptr @gzip_root, i32 %lights)
  %valid = and i1 %direct, %included
  ret i1 %valid
failed:
  ret i1 false
}

; The first three members (84, 20, 56 bytes) split the Film filename
; across an empty member and form a valid scene with one sphere.
; The final 56-byte member adds a light. Damage must invalidate the scene.
define internal i1 @gzip_members() nounwind {
entry:
  %count = alloca i64, align 8
  %data = call ptr @pbrt_read_entire_file(ptr @gzip_fixture, ptr %count)
  %read = icmp ne ptr %data, null
  br i1 %read, label %write, label %failed
write:
  %n = load i64, ptr %count, align 8
  %length_ok = icmp eq i64 %n, 216
  %rc = call i32 @test_write_scene(ptr @gzip_root, ptr @gzip_include)
  %wrote = icmp ne i32 %rc, 0
  %ready = and i1 %length_ok, %wrote
  br i1 %ready, label %cases, label %free
cases:
  %prefix = call i1 @gzip_case(ptr %data, i64 160, i32 0)
  %complete = call i1 @gzip_case(ptr %data, i64 %n, i32 1)
  %short = sub i64 %n, 1
  %truncated = call i1 @gzip_case(ptr %data, i64 %short, i32 -1)
  %end = getelementptr i8, ptr %data, i64 %n
  %crc = getelementptr i8, ptr %end, i64 -8
  %saved = load i8, ptr %crc, align 1
  %flipped = xor i8 %saved, 1
  store i8 %flipped, ptr %crc, align 1
  %bad_crc = call i1 @gzip_case(ptr %data, i64 %n, i32 -1)
  store i8 %saved, ptr %crc, align 1
  %size = getelementptr i8, ptr %end, i64 -4
  %len = load i8, ptr %size, align 1
  %changed = xor i8 %len, 1
  store i8 %changed, ptr %size, align 1
  %bad_size = call i1 @gzip_case(ptr %data, i64 %n, i32 -1)
  %good = and i1 %prefix, %complete
  %corrupt = and i1 %bad_crc, %bad_size
  %rejected = and i1 %truncated, %corrupt
  %all = and i1 %good, %rejected
  call i32 @lml_fs_remove(ptr @gzip_child)
  br label %free
free:
  %valid = phi i1 [ false, %write ], [ %all, %cases ]
  call i32 @lml_fs_remove(ptr @gzip_root)
  call void @lml_free(ptr %data)
  ret i1 %valid
failed:
  ret i1 false
}

; At beta_n=0.5 the HairBxDF denominator is 5.50928125. Compare the
; color parameter with sigma_a=(log(color)/5.50928125)^2 at normal incidence.
define internal %struct.Vec2f @hair_response(ptr %mat, i32 %source, float %value) nounwind {
entry:
  %pdf = alloca float, align 8
  %mode = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %color = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 5
  store i32 %source, ptr %mode, align 4
  %r = insertvalue %struct.Vec3f poison, float %value, 0
  %rg = insertvalue %struct.Vec3f %r, float %value, 1
  %rgb = insertvalue %struct.Vec3f %rg, float %value, 2
  store %struct.Vec3f %rgb, ptr %color, align 4
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %t = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %uv = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %wi = insertvalue %struct.Vec3f zeroinitializer, float -1.0, 2
  %wl = insertelement <4 x float> <float 420.0, float 505.0, float 590.0, float poison>, float 675.0, i32 3
  store float -1.0, ptr %pdf, align 8
  %f = call <4 x float> @pbrt_bsdf_f_and_pdf_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl, i32 0, ptr %pdf)
  %p = load float, ptr %pdf, align 8
  %x = extractelement <4 x float> %f, i32 0
  %neutral = call i1 @all_channels(<4 x float> %f, float %x)
  %value0 = insertvalue %struct.Vec2f poison, float %x, 0
  %value1 = insertvalue %struct.Vec2f %value0, float %p, 1
  %out = select i1 %neutral, %struct.Vec2f %value1, %struct.Vec2f zeroinitializer
  ret %struct.Vec2f %out
}

define internal i1 @hair_absorption() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 32
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 32
  store i32 7, ptr %mat, align 4
  %bm = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %bn = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %eta = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  store float 0.25, ptr %bm, align 4
  store float 0.5, ptr %bn, align 4
  store float 1.5, ptr %eta, align 4
  %grey.color = call %struct.Vec2f @hair_response(ptr %mat, i32 2, float 0.5)
  %grey.sigma = call %struct.Vec2f @hair_response(ptr %mat, i32 1, float f0x3C81AC66)
  %grey.f = extractvalue %struct.Vec2f %grey.color, 0
  %grey.f.ref = extractvalue %struct.Vec2f %grey.sigma, 0
  %grey.f.positive = fcmp ogt float %grey.f, 0.0
  %grey.f.delta = fsub float %grey.f, %grey.f.ref
  %grey.f.error = call float @llvm.fabs.f32(float %grey.f.delta)
  %grey.f.matches = fcmp olt float %grey.f.error, f0x3727C5AC
  %grey.pdf = extractvalue %struct.Vec2f %grey.color, 1
  %grey.pdf.ref = extractvalue %struct.Vec2f %grey.sigma, 1
  %grey.pdf.positive = fcmp ogt float %grey.pdf, 0.0
  %grey.pdf.delta = fsub float %grey.pdf, %grey.pdf.ref
  %grey.pdf.error = call float @llvm.fabs.f32(float %grey.pdf.delta)
  %grey.pdf.matches = fcmp olt float %grey.pdf.error, f0x3727C5AC
  %dark.color = call %struct.Vec2f @hair_response(ptr %mat, i32 2, float 0.25)
  %dark.sigma = call %struct.Vec2f @hair_response(ptr %mat, i32 1, float f0x3D81AC66)
  %dark.f = extractvalue %struct.Vec2f %dark.color, 0
  %dark.f.ref = extractvalue %struct.Vec2f %dark.sigma, 0
  %dark.f.positive = fcmp ogt float %dark.f, 0.0
  %dark.f.delta = fsub float %dark.f, %dark.f.ref
  %dark.f.error = call float @llvm.fabs.f32(float %dark.f.delta)
  %dark.f.matches = fcmp olt float %dark.f.error, f0x3727C5AC
  %dark.pdf = extractvalue %struct.Vec2f %dark.color, 1
  %dark.pdf.ref = extractvalue %struct.Vec2f %dark.sigma, 1
  %dark.pdf.positive = fcmp ogt float %dark.pdf, 0.0
  %dark.pdf.delta = fsub float %dark.pdf, %dark.pdf.ref
  %dark.pdf.error = call float @llvm.fabs.f32(float %dark.pdf.delta)
  %dark.pdf.matches = fcmp olt float %dark.pdf.error, f0x3727C5AC
  %attenuated = fcmp ogt float %grey.f, %dark.f
  %ok1 = and i1 %attenuated, %grey.f.positive
  %ok2 = and i1 %ok1, %grey.f.matches
  %ok3 = and i1 %ok2, %grey.pdf.positive
  %ok4 = and i1 %ok3, %grey.pdf.matches
  %ok5 = and i1 %ok4, %dark.f.positive
  %ok6 = and i1 %ok5, %dark.f.matches
  %ok7 = and i1 %ok6, %dark.pdf.positive
  %ok8 = and i1 %ok7, %dark.pdf.matches
  ret i1 %ok8
}

define internal i1 @neutral_albedo() nounwind {
entry:
  %wl = fadd <4 x float> zeroinitializer, <float 438.25, float 504.5, float 575.0, float 620.5>
  %grey = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f { float 0.5, float 0.5, float 0.5 })
  %r = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %grey, <4 x float> %wl)
  %lit = call <4 x float> @pbrt_rgb_poly4_illum_eval(<4 x float> %grey, <4 x float> %wl)
  %space = call ptr @pbrt_colorspace_for_image(i32 1)
  %slot = getelementptr %struct.RGBColorSpace, ptr %space, i64 0, i32 6
  %illuminant = load ptr, ptr %slot, align 8
  %white = call <4 x float> @pbrt_densely_sampled_eval4(ptr %illuminant, <4 x float> %wl)
  %expected = fmul <4 x float> %white, <float 0.5, float 0.5, float 0.5, float 0.5>
  %a = fcmp oeq <4 x float> %r, <float 0.5, float 0.5, float 0.5, float 0.5>
  %b = fcmp ogt <4 x float> %white, zeroinitializer
  %c = fcmp oeq <4 x float> %lit, %expected
  %ab = and <4 x i1> %a, %b
  %abc = and <4 x i1> %ab, %c
  %ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %abc)
  ret i1 %ok
}

define internal i1 @bilerp_channels() nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %rc = call i32 @pbrt_image_init(ptr %img, i32 2, i32 2, i32 3, i32 2, i32 0)
  %ready = icmp ne i32 %rc, 0
  br i1 %ready, label %fill, label %failed
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %x = and i32 %i, 1
  %y = lshr i32 %i, 1
  %r = uitofp i32 %i to float
  %offset = fmul float %r, 2.0
  %g = fsub float 8.0, %offset
  %last = icmp eq i32 %i, 3
  %b = select i1 %last, float 1.0, float 0.0
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 0, float %r)
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 1, float %g)
  call void @pbrt_image_set_channel(ptr %img, i32 %x, i32 %y, i32 2, float %b)
  %next = add nuw nsw i32 %i, 1
  br i1 %last, label %sample, label %fill
sample:
  ; (1/4,3/4) in texel coordinates gives weights 3,1,9,3 over 16.
  %red = call float @pbrt_image_bilerp(ptr %img, float 0.375, float 0.625, i32 0, i32 3)
  %green = call float @pbrt_image_bilerp_channel(ptr %img, float 0.375, float 0.625, i32 1, i32 3)
  %blue = call float @pbrt_image_bilerp_channel(ptr %img, float 0.375, float 0.625, i32 2, i32 3)
  %rgb = call %struct.Vec3f @pbrt_image_bilerp_rgb(ptr %img, float 0.375, float 0.625, i32 3)
  %bad = call i32 @pbrt_image_has_nonfinite(ptr %img)
  %finite = icmp eq i32 %bad, 0
  call void @pbrt_image_free(ptr %img)
  %c0 = extractvalue %struct.Vec3f %rgb, 0
  %v0 = fcmp oeq float %red, 1.75
  %s0 = fcmp oeq float %c0, %red
  %c1 = extractvalue %struct.Vec3f %rgb, 1
  %v1 = fcmp oeq float %green, 4.5
  %s1 = fcmp oeq float %c1, %green
  %c2 = extractvalue %struct.Vec3f %rgb, 2
  %v2 = fcmp oeq float %blue, 0.1875
  %s2 = fcmp oeq float %c2, %blue
  %ok1 = and i1 %finite, %s0
  %ok2 = and i1 %ok1, %s1
  %ok3 = and i1 %ok2, %s2
  %ok4 = and i1 %ok3, %v0
  %ok5 = and i1 %ok4, %v1
  %ok6 = and i1 %ok5, %v2
  ret i1 %ok6
failed:
  ret i1 false
}

define internal i1 @filmic_fit() nounwind {
entry:
  %neg = call float @pbrt_aces_filmic_fit(float -0.5)
  %zero = call float @pbrt_aces_filmic_fit(float 0.0)
  %unit = call float @pbrt_aces_filmic_fit(float 1.0)
  %high = call float @pbrt_aces_filmic_fit(float 16.0)
  %clip = call float @pbrt_aces_filmic_fit(float 1024.0)
  %a = fcmp oeq float %neg, 0.0
  %b = fcmp oeq float %zero, 0.0
  ; (2.51 + 0.03) / (2.43 + 0.59 + 0.14)
  %c = fcmp ogt float %unit, f0x3F4DC5A9
  %d = fcmp olt float %unit, f0x3F4DC5AE
  %e = fcmp oeq float %high, 1.0
  %f = fcmp oeq float %clip, 1.0
  %ok1 = and i1 %a, %b
  %ok2 = and i1 %ok1, %c
  %ok3 = and i1 %ok2, %d
  %ok4 = and i1 %ok3, %e
  %ok5 = and i1 %ok4, %f
  ret i1 %ok5
}

; The DWA transform is binary32 for both renderer precisions.
; DctA is 0x3eb504fa. Round (4 * DctA) * DctA to binary32.
define internal i1 @dwa_dc() nounwind {
entry:
  %block = alloca [64 x i32], align 32
  br label %transform
transform:
  %omitted = phi i32 [ 0, %entry ], [ %more, %advance ]
  call void @llvm.memset.p0.i64(ptr align 32 %block, i8 0, i64 256, i1 false)
  store i32 1082130432, ptr %block, align 32
  call void @pbrt_exr_dwa_idct8x8_inplace(ptr %block, i32 %omitted)
  br label %validate
validate:
  %i = phi i32 [ 0, %transform ], [ %next, %step ]
  %p = getelementptr i32, ptr %block, i32 %i
  %bits = load i32, ptr %p, align 4
  %same = icmp eq i32 %bits, 1056964618
  br i1 %same, label %step, label %failed
step:
  %next = add nuw nsw i32 %i, 1
  %all = icmp eq i32 %next, 64
  br i1 %all, label %advance, label %validate
advance:
  %more = add nuw nsw i32 %omitted, 1
  %end = icmp eq i32 %more, 8
  br i1 %end, label %done, label %transform
done:
  ret i1 true
failed:
  ret i1 false
}

@tri_data = private unnamed_addr constant [305 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 3\0Aproperty float v\0Aproperty float y\0Aproperty float z\0Aproperty float nx\0Aproperty float ny\0Aproperty float nz\0Aproperty float u\0Aproperty float x\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 2 0 0 -1 0 0\0A0 0 2 0 0 -1 1 2\0A0.75 3 2 0 0 -1 0 0\0A3 2 0 1\0A\00"
@ply_file = private unnamed_addr constant [30 x i8] c"build/test_tmp/attributes.ply\00"

define internal i1 @triangle_fields(ptr %mesh) nounwind {
entry:
  %nv = load i32, ptr %mesh, align 4
  %ntp = getelementptr %struct.PbrtTriMeshData, ptr %mesh, i32 0, i32 1
  %nt = load i32, ptr %ntp, align 4
  %vertices = icmp eq i32 %nv, 3
  %faces = icmp eq i32 %nt, 1
  %counts = and i1 %vertices, %faces
  %p.slot = getelementptr %struct.PbrtTriMeshData, ptr %mesh, i32 0, i32 2
  %p = load ptr, ptr %p.slot, align 8
  %p.valid = icmp ne ptr %p, null
  %ready0 = and i1 %counts, %p.valid
  %n.slot = getelementptr %struct.PbrtTriMeshData, ptr %mesh, i32 0, i32 3
  %n = load ptr, ptr %n.slot, align 8
  %n.valid = icmp ne ptr %n, null
  %ready1 = and i1 %ready0, %n.valid
  %uv.slot = getelementptr %struct.PbrtTriMeshData, ptr %mesh, i32 0, i32 4
  %uv = load ptr, ptr %uv.slot, align 8
  %uv.valid = icmp ne ptr %uv, null
  %ready2 = and i1 %ready1, %uv.valid
  %idx.slot = getelementptr %struct.PbrtTriMeshData, ptr %mesh, i32 0, i32 5
  %idx = load ptr, ptr %idx.slot, align 8
  %idx.valid = icmp ne ptr %idx, null
  %ready3 = and i1 %ready2, %idx.valid
  br i1 %ready3, label %verify, label %failed
verify:
  %slot0 = getelementptr float, ptr %p, i32 3
  %val0 = load float, ptr %slot0, align 4
  %cmp0 = fcmp oeq float %val0, 2.0
  %slot1 = getelementptr float, ptr %p, i32 7
  %val1 = load float, ptr %slot1, align 4
  %cmp1 = fcmp oeq float %val1, 3.0
  %slot2 = getelementptr float, ptr %n, i32 2
  %val2 = load float, ptr %slot2, align 4
  %cmp2 = fcmp oeq float %val2, -1.0
  %slot3 = getelementptr float, ptr %uv, i32 5
  %val3 = load float, ptr %slot3, align 4
  %cmp3 = fcmp oeq float %val3, 0.75
  %slot4 = getelementptr i32, ptr %idx, i32 0
  %val4 = load i32, ptr %slot4, align 4
  %cmp4 = icmp eq i32 %val4, 2
  %slot5 = getelementptr i32, ptr %idx, i32 1
  %val5 = load i32, ptr %slot5, align 4
  %cmp5 = icmp eq i32 %val5, 0
  %slot6 = getelementptr i32, ptr %idx, i32 2
  %val6 = load i32, ptr %slot6, align 4
  %cmp6 = icmp eq i32 %val6, 1
  %ok1 = and i1 %cmp0, %cmp1
  %ok2 = and i1 %ok1, %cmp2
  %ok3 = and i1 %ok2, %cmp3
  %ok4 = and i1 %ok3, %cmp4
  %ok5 = and i1 %ok4, %cmp5
  %ok6 = and i1 %ok5, %cmp6
  ret i1 %ok6
failed:
  ret i1 false
}

; Reordered ASCII fields must survive a binary PLY round trip.
define internal i1 @ply_attributes() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMeshData, align 8
  %read = call i32 @pbrt_ply_read_buf(ptr @tri_data, i64 304, ptr %mesh)
  %ready = icmp ne i32 %read, 0
  br i1 %ready, label %write, label %failed
write:
  %valid = call i1 @triangle_fields(ptr %mesh)
  %rc = call i32 @pbrt_ply_write_file(ptr @ply_file, ptr %mesh)
  call void @pbrt_ply_free(ptr %mesh)
  %written = icmp ne i32 %rc, 0
  %both = and i1 %valid, %written
  br i1 %both, label %readback, label %remove
readback:
  %result = call i32 @pbrt_ply_read_file(ptr @ply_file, ptr %mesh)
  %complete = icmp ne i32 %result, 0
  br i1 %complete, label %verify, label %remove
verify:
  %pass = call i1 @triangle_fields(ptr %mesh)
  call void @pbrt_ply_free(ptr %mesh)
  br label %remove
remove:
  %ok = phi i1 [ false, %write ], [ false, %readback ], [ %pass, %verify ]
  call i32 @lml_fs_remove(ptr @ply_file)
  ret i1 %ok
failed:
  ret i1 false
}

; The random walk hashes every bit of each vector. Use the reference
; direction pairs for the active precision before transforming to local space.
define internal %struct.Vec3f @layer_direction(i1 %wide, %struct.Vec3f %single, <3 x double> %precise) nounwind {
entry:
  %v = fptrunc <3 x double> %precise to <3 x float>
  %x = extractelement <3 x float> %v, i32 0
  %y = extractelement <3 x float> %v, i32 1
  %z = extractelement <3 x float> %v, i32 2
  %r0 = insertvalue %struct.Vec3f poison, float %x, 0
  %r1 = insertvalue %struct.Vec3f %r0, float %y, 1
  %r2 = insertvalue %struct.Vec3f %r1, float %z, 2
  %r = select i1 %wide, %struct.Vec3f %r2, %struct.Vec3f %single
  ret %struct.Vec3f %r
}

define internal i1 @layer_roulette() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  store i32 4, ptr %mat, align 4
  %tid = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  store i32 -1, ptr %tid, align 4
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %t = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %uv = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %wl = insertelement <4 x float> <float 420.0, float 505.0, float 590.0, float poison>, float 675.0, i32 3
  %eta = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  store float 1.5, ptr %eta, align 4
  %size = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %wide = icmp eq i64 %size, 8
  %base = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  %coat = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 6
  %thickness = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 10
  %seed = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 19
  %samples = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 20
  %depth = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 21
  store %struct.Vec3f { float 0.5, float 0.5, float 0.5 }, ptr %base, align 4
  store %struct.Vec3f { float 0.5, float 0.5, float 0.5 }, ptr %coat, align 4
  %tenth = fdiv float 1.0, 10.0
  store float %tenth, ptr %thickness, align 4
  store i32 7, ptr %seed, align 4
  store i32 1, ptr %samples, align 4
  store i32 10, ptr %depth, align 4
  %tol = select i1 %wide, double 1.0e-14, double 1.0e-7
  %wo0 = call %struct.Vec3f @layer_direction(i1 %wide, %struct.Vec3f { float f0x3DADEC17, float f0xBF28FEEA, float f0x3F3F0F46 }, <3 x double> <double f0x3FB637AF37BCDE69, double f0xBFD682ECEDBC4D8D, double f0x3FEDD37B28D31C74>)
  %wi0 = call %struct.Vec3f @layer_direction(i1 %wide, %struct.Vec3f { float f0x3F6AE04D, float f0xBE63956D, float f0x3EA8E720 }, <3 x double> <double f0xBFD808533339DB00, double f0x3FE70A6B8D2BC712, double f0x3FE2ACA97321F832>)
  %wo1 = call %struct.Vec3f @layer_direction(i1 %wide, %struct.Vec3f { float f0xBE77DB2D, float f0xBF591D16, float f0x3EF15074 }, <3 x double> <double f0x3FD95607C909B13A, double f0xBFD6007AD5EDF2B1, double f0x3FEB3FB5607C6B78>)
  %wi1 = call %struct.Vec3f @layer_direction(i1 %wide, %struct.Vec3f { float f0x3CB3B997, float f0xBE881F88, float f0x3F76B902 }, <3 x double> <double f0x3FB3514FF5A975A9, double f0xBFEF2394BDEC1DAE, double f0x3FCBDDBB6049E68A>)
  %f0 = call <4 x float> @pbrt_bsdf_f_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %wo0, %struct.Vec3f %wi0, <4 x float> %wl, i32 0)
  %x0 = extractelement <4 x float> %f0, i32 0
  %neutral0 = call i1 @all_channels(<4 x float> %f0, float %x0)
  %y0 = fpext float %x0 to double
  %expected0 = select i1 %wide, double 0.26892937432621961, double 0.20665577054023743
  %delta0 = fsub double %y0, %expected0
  %abs0 = call double @llvm.fabs.f64(double %delta0)
  %matches0 = fcmp olt double %abs0, %tol
  %f1 = call <4 x float> @pbrt_bsdf_f_full(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 3, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec2f %uv, %struct.Vec3f %wo1, %struct.Vec3f %wi1, <4 x float> %wl, i32 1)
  %x1 = extractelement <4 x float> %f1, i32 0
  %neutral1 = call i1 @all_channels(<4 x float> %f1, float %x1)
  %y1 = fpext float %x1 to double
  %expected1 = select i1 %wide, double 0.16490733964122928, double 0.21382820606231689
  %delta1 = fsub double %y1, %expected1
  %abs1 = call double @llvm.fabs.f64(double %delta1)
  %matches1 = fcmp olt double %abs1, %tol
  %ok1 = and i1 %neutral0, %matches0
  %ok2 = and i1 %ok1, %neutral1
  %ok3 = and i1 %ok2, %matches1
  ret i1 %ok3
}

@measured_file = private unnamed_addr constant [25 x i8] c"tests/data/measured.bsdf\00"

; At normal incidence the RGL table gives NDF=1/2, sigma=9/16, and
; spectral values 3/8 and 25/64 at the two stored binary32 knots.
define internal i1 @measured_normal() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %id = call i32 @pbrt_measured_bsdf_load(ptr @measured_file)
  %loaded = icmp sge i32 %id, 0
  br i1 %loaded, label %evaluate, label %failed
evaluate:
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  store i32 %id, ptr %slot, align 4
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %back = insertvalue %struct.Vec3f zeroinitializer, float -1.0, 2
  %sum = fadd float 362.70001220703125, 828.125
  %mid = fmul float %sum, 0.5
  %wl = insertelement <4 x float> <float 360.0, float 362.70001220703125, float poison, float 830.0>, float %mid, i32 2
  %f = call <4 x float> @pbrt_measured_bsdf_f(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %n, <4 x float> %wl)
  %x = extractelement <4 x float> %f, i32 0
  %y = extractelement <4 x float> %f, i32 1
  %clamped = fcmp oeq float %x, %y
  %expected = fdiv <4 x float> <float 0.75, float 0.75, float 0.765625, float 0.78125>, <float 9.0, float 9.0, float 9.0, float 9.0>
  %near = fcmp oeq <4 x float> %f, %expected
  %blocked = call <4 x float> @pbrt_measured_bsdf_f(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %back, <4 x float> %wl)
  %black = fcmp oeq <4 x float> %blocked, zeroinitializer
  %off = call float @pbrt_measured_bsdf_pdf(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %back)
  %zero = fcmp oeq float %off, 0.0
  %s = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f %n, %struct.Vec2f { float 0.328125, float 0.453125 }, <4 x float> %wl)
  %sf = extractvalue %struct.BSDFSample %s, 0
  %wi = extractvalue %struct.BSDFSample %s, 1
  %sp = extractvalue %struct.BSDFSample %s, 2
  %eval = call <4 x float> @pbrt_measured_bsdf_f(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %wl)
  %pdf = call float @pbrt_measured_bsdf_pdf(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %wi)
  ; Inverting a sample uses binary32 CDF entries even in double precision.
  ; Pin the reference separately, then bound relative differences by 2^-22.
  %lo = fcmp ogt float %sp, f0x3DF3ADA4
  %hi = fcmp olt float %sp, f0x3DF3ADAC
  %reference = and i1 %lo, %hi
  %min = fcmp ogt <4 x float> %sf, <float f0x3DFD4EF8, float f0x3DFD4EF8, float f0x3E0B2F9C, float f0x3E17B7BD>
  %max = fcmp olt <4 x float> %sf, <float f0x3DFD4EFF, float f0x3DFD4EFF, float f0x3E0B2FA1, float f0x3E17B7C1>
  %within = and <4 x i1> %min, %max
  %ratio = fdiv float %pdf, %sp
  %offset = fsub float %ratio, 1.0
  %ad = call float @llvm.fabs.f32(float %offset)
  %same_pdf = fcmp ole float %ad, f0x34800000
  %fr = fdiv <4 x float> %eval, %sf
  %fd = fsub <4 x float> %fr, <float 1.0, float 1.0, float 1.0, float 1.0>
  %fa = call <4 x float> @llvm.fabs.v4f32(<4 x float> %fd)
  %match = fcmp ole <4 x float> %fa, <float f0x34800000, float f0x34800000, float f0x34800000, float f0x34800000>
  %same_f = and <4 x i1> %match, %within
  %both = and <4 x i1> %near, %black
  %all = and <4 x i1> %both, %same_f
  %spectra = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %all)
  %ok1 = and i1 %clamped, %zero
  %ok2 = and i1 %ok1, %reference
  %ok3 = and i1 %ok2, %same_pdf
  %ok4 = and i1 %ok3, %spectra
  ret i1 %ok4
failed:
  ret i1 false
}

@minimum_lens_path = private unnamed_addr constant [27 x i8] c"build/test_tmp/minimum.dat\00"
@minimum_mask = private unnamed_addr constant [27 x i8] c"build/test_tmp/minimum.pfm\00"
@minimum_lens = private unnamed_addr constant [34 x i8] c"50 5 1.5 20\0A-50 2 1 20\0A0 45 0 16\0A\00"
@minimum_slit = private unnamed_addr constant [13 x i8] c"Pf\0A512 1\0A-1\0A\00"
@minimum_regular_header = private unnamed_addr constant [13 x i8] c"Pf\0A32 32\0A-1\0A\00"

; Binary32 PFM in either build. The slit is one texel wide. The regular
; aperture transmits the central 16x16 square, with a step at row 16.
define internal i1 @minimum_write_mask(i1 %regular) nounwind {
entry:
  %data = alloca [4108 x i8], align 16
  call void @llvm.memset.p0.i64(ptr %data, i8 0, i64 4108, i1 false)
  %header = select i1 %regular, ptr @minimum_regular_header, ptr @minimum_slit
  call void @llvm.memcpy.p0.p0.i64(ptr %data, ptr %header, i64 12, i1 false)
  %pixels = getelementptr i8, ptr %data, i64 12
  br i1 %regular, label %square, label %slit
square:
  %i = phi i32 [ 0, %entry ], [ %next, %square ]
  %row = lshr i32 %i, 4
  %col = and i32 %i, 15
  %base = shl i32 %row, 5
  %offset = add i32 %base, 264
  %index = add i32 %offset, %col
  %value = getelementptr i32, ptr %pixels, i32 %index
  %lower = icmp ult i32 %row, 8
  %transmit = select i1 %lower, i32 1056964608, i32 1073741824
  store i32 %transmit, ptr %value, align 4
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, 256
  br i1 %done, label %write, label %square
slit:
  %opening = getelementptr i32, ptr %pixels, i64 257
  store i32 1065353216, ptr %opening, align 4
  br label %write
write:
  %n = select i1 %regular, i64 4108, i64 2060
  %rc = call i32 @pbrt_write_entire_file(ptr @minimum_mask, ptr %data, i64 %n)
  %ok = icmp ne i32 %rc, 0
  ret i1 %ok
}

define internal i1 @minimum_zero(%struct.Vec3f %v) nounwind {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %a = fcmp oeq float %x, 0.0
  %b = fcmp oeq float %y, 0.0
  %c = fcmp oeq float %z, 0.0
  %ab = and i1 %a, %b
  %all = and i1 %ab, %c
  ret i1 %all
}

; Project the minimum position and direction differentials onto z=2.
; No complete pair means exactly zero footprint and unchanged origins.
define internal i1 @minimum_footprint(ptr %cam, i32 %pairs) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %md = alloca %struct.PbrtCamMinDiff, align 16
  %origins = alloca [2 x %struct.Vec3f], align 16
  %end = getelementptr %struct.PbrtCamMinDiff, ptr null, i64 1
  %size = ptrtoint ptr %end to i64
  call void @llvm.memset.p0.i64(ptr %md, i8 -91, i64 %size, i1 false)
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %md)
  %min = load %struct.PbrtCamMinDiff, ptr %md, align 16
  %xp = extractvalue %struct.PbrtCamMinDiff %min, 0
  %yp = extractvalue %struct.PbrtCamMinDiff %min, 1
  %xd = extractvalue %struct.PbrtCamMinDiff %min, 2
  %yd = extractvalue %struct.PbrtCamMinDiff %min, 3
  %p = insertvalue %struct.Vec3f zeroinitializer, float 2.0, 2
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %s0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f %p, 0
  %s1 = insertvalue %struct.SurfaceInteraction %s0, %struct.Vec3f %n, 3
  store %struct.SurfaceInteraction %s1, ptr %si, align 32
  %td = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %md, float 1.0, ptr %si, float 0.5)
  %dx = extractvalue %struct.TextureDiffs %td, 1
  %dy = extractvalue %struct.TextureDiffs %td, 2
  call void @pbrt_si_position_diffs(ptr %cam, ptr %md, float 1.0, ptr %si, ptr %origins, float 0.5)
  %second = getelementptr %struct.Vec3f, ptr %origins, i64 1
  %ox = load %struct.Vec3f, ptr %origins, align 4
  %oy = load %struct.Vec3f, ptr %second, align 4
  %sx = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %dx)
  %sy = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %dy)
  %ex = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ox, %struct.Vec3f %sx)
  %ey = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %oy, %struct.Vec3f %sy)
  %mx = call i1 @minimum_zero(%struct.Vec3f %ex)
  %my = call i1 @minimum_zero(%struct.Vec3f %ey)
  %agree = and i1 %mx, %my
  %no_pairs = icmp eq i32 %pairs, 0
  br i1 %no_pairs, label %empty, label %active
empty:
  %zero.xp = call i1 @minimum_zero(%struct.Vec3f %xp)
  %zero.yp = call i1 @minimum_zero(%struct.Vec3f %yp)
  %zero.xd = call i1 @minimum_zero(%struct.Vec3f %xd)
  %zero.yd = call i1 @minimum_zero(%struct.Vec3f %yd)
  %zero.dx = call i1 @minimum_zero(%struct.Vec3f %dx)
  %zero.dy = call i1 @minimum_zero(%struct.Vec3f %dy)
  %empty1 = and i1 %agree, %zero.xp
  %empty2 = and i1 %empty1, %zero.yp
  %empty3 = and i1 %empty2, %zero.xd
  %empty4 = and i1 %empty3, %zero.yd
  %empty5 = and i1 %empty4, %zero.dx
  %empty6 = and i1 %empty5, %zero.dy
  ret i1 %empty6
active:
  %mixed = icmp eq i32 %pairs, 15
  %xp.x = extractvalue %struct.Vec3f %xp, 0
  %yp.y = extractvalue %struct.Vec3f %yp, 1
  %xd.x = extractvalue %struct.Vec3f %xd, 0
  %yd.y = extractvalue %struct.Vec3f %yd, 1
  %px = fcmp ogt float %xp.x, 0.0
  %py = fcmp olt float %yp.y, 0.0
  %ux = fcmp ogt float %xd.x, 0.0
  %uy = fcmp olt float %yd.y, 0.0
  %dx.reference = select i1 %mixed, %struct.Vec3f { float f0x3D72B55F, float 0.0, float 0.0 }, %struct.Vec3f { float f0x3C56F545, float f0x39EE06D9, float 0.0 }
  %dy.reference = select i1 %mixed, %struct.Vec3f { float 0.0, float f0xBD72A27F, float 0.0 }, %struct.Vec3f { float f0xB9ECFA6A, float f0xBC6221C9, float 0.0 }
  ; Including the lone horizontal neighbor shrinks dx.x to 0.0592466.
  %dx.x = extractvalue %struct.Vec3f %dx, 0
  %delta.x = fsub float %dx.x, f0x3D72B55F
  %delta.abs = call float @llvm.fabs.f32(float %delta.x)
  %tight = fcmp olt float %delta.abs, f0x360637BD
  %correct = select i1 %mixed, i1 %tight, i1 true
  %ref.x = call i1 @near3(%struct.Vec3f %dx, %struct.Vec3f %dx.reference)
  %ref.y = call i1 @near3(%struct.Vec3f %dy, %struct.Vec3f %dy.reference)
  %ok1 = and i1 %agree, %px
  %ok2 = and i1 %ok1, %py
  %ok3 = and i1 %ok2, %ux
  %ok4 = and i1 %ok3, %uy
  %ok5 = and i1 %ok4, %ref.x
  %ok6 = and i1 %ok5, %ref.y
  %ok7 = and i1 %ok6, %correct
  ret i1 %ok7
}

; The public pair is cleared when either axis is missing. Probe both
; sides of the primary independently to verify the one-axis case.
define internal i1 @minimum_one_axis(ptr %cam, %struct.Vec2f %p) nounwind {
entry:
  %step = fdiv float 13421773.0, 268435456.0
  %x = extractvalue %struct.Vec2f %p, 0
  %y = extractvalue %struct.Vec2f %p, 1
  %xp = fadd float %x, %step
  %p.xp = insertvalue %struct.Vec2f %p, float %xp, 0
  %ray.xp = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %p.xp, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5)
  %d.xp = extractvalue %struct.Ray %ray.xp, 1
  %zero.xp = call i1 @minimum_zero(%struct.Vec3f %d.xp)
  %xm = fsub float %x, %step
  %p.xm = insertvalue %struct.Vec2f %p, float %xm, 0
  %ray.xm = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %p.xm, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5)
  %d.xm = extractvalue %struct.Ray %ray.xm, 1
  %zero.xm = call i1 @minimum_zero(%struct.Vec3f %d.xm)
  %yp = fadd float %y, %step
  %p.yp = insertvalue %struct.Vec2f %p, float %yp, 1
  %ray.yp = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %p.yp, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5)
  %d.yp = extractvalue %struct.Ray %ray.yp, 1
  %zero.yp = call i1 @minimum_zero(%struct.Vec3f %d.yp)
  %ym = fsub float %y, %step
  %p.ym = insertvalue %struct.Vec2f %p, float %ym, 1
  %ray.ym = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %p.ym, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5)
  %d.ym = extractvalue %struct.Ray %ray.ym, 1
  %zero.ym = call i1 @minimum_zero(%struct.Vec3f %d.ym)
  %blocked.x = and i1 %zero.xp, %zero.xm
  %blocked.y = and i1 %zero.yp, %zero.ym
  %through.x = xor i1 %blocked.x, true
  %just.x = and i1 %through.x, %blocked.y
  ret i1 %just.x
}

define internal i1 @minimum_diagonal(ptr %src, float %width, float %height, i32 %primary, i32 %complete) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %aux = alloca %struct.PbrtRayDiff, align 16
  call void @pbrt_scene_init(ptr %sc)
  %file = call i32 @test_write_scene(ptr @minimum_lens_path, ptr @minimum_lens)
  %saved = icmp ne i32 %file, 0
  %regular = icmp eq i32 %complete, 512
  %mask = call i1 @minimum_write_mask(i1 %regular)
  %ready = and i1 %saved, %mask
  br i1 %ready, label %prepare, label %free
prepare:
  %parsed = call i1 @read_scene(ptr %sc, ptr %src, i32 -1)
  br i1 %parsed, label %finalize, label %free
finalize:
  %finished = call i32 @pbrt_scene_finalize(ptr %sc)
  %final = icmp ne i32 %finished, 0
  %kind = load i32, ptr %sc, align 4
  %realistic = icmp sge i32 %kind, 3
  %run = and i1 %final, %realistic
  br i1 %run, label %loop, label %free
loop:
  %i = phi i32 [ 0, %finalize ], [ %next, %advance ]
  %valid = phi i32 [ 0, %finalize ], [ %accepted, %advance ]
  %full = phi i32 [ 0, %finalize ], [ %pairs, %advance ]
  %x_only = phi i32 [ 0, %finalize ], [ %partial, %advance ]
  %fi = sitofp i32 %i to float
  %t = fdiv float %fi, 511.0
  %x = fmul float %t, %width
  %y = fmul float %t, %height
  %px = insertvalue %struct.Vec2f poison, float %x, 0
  %p = insertvalue %struct.Vec2f %px, float %y, 1
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %sc, %struct.Vec2f %p, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5)
  %origin = extractvalue %struct.Ray %ray, 0
  %direction = extractvalue %struct.Ray %ray, 1
  %length = call float @pbrt_vec3_len_sq(%struct.Vec3f %direction)
  %through = fcmp ogt float %length, 0.0
  %inc = zext i1 %through to i32
  %accepted = add i32 %valid, %inc
  br i1 %through, label %measure, label %advance
measure:
  call void @pbrt_camera_ray_diffs(ptr %sc, %struct.Vec2f %p, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, float 1.0, %struct.Vec3f %origin, %struct.Vec3f %direction, ptr %aux)
  %r = load %struct.PbrtRayDiff, ptr %aux, align 16
  %rx = extractvalue %struct.PbrtRayDiff %r, 2
  %ry = extractvalue %struct.PbrtRayDiff %r, 3
  %lx = call float @pbrt_vec3_len_sq(%struct.Vec3f %rx)
  %ly = call float @pbrt_vec3_len_sq(%struct.Vec3f %ry)
  %vx = fcmp ogt float %lx, 0.0
  %vy = fcmp ogt float %ly, 0.0
  %both = and i1 %vx, %vy
  %whole = zext i1 %both to i32
  %more = add i32 %full, %whole
  %missing_x = fcmp oeq float %lx, 0.0
  %missing_y = fcmp oeq float %ly, 0.0
  %cleared = and i1 %missing_x, %missing_y
  %mixed_case = icmp eq i32 %complete, 15
  %test_axis = and i1 %cleared, %mixed_case
  br i1 %test_axis, label %probe, label %advance
probe:
  %just_x = call i1 @minimum_one_axis(ptr %sc, %struct.Vec2f %p)
  %single = zext i1 %just_x to i32
  %some = add i32 %x_only, %single
  br label %advance
advance:
  %pairs = phi i32 [ %full, %loop ], [ %more, %measure ], [ %more, %probe ]
  %partial = phi i32 [ %x_only, %loop ], [ %x_only, %measure ], [ %some, %probe ]
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, 512
  br i1 %done, label %inspect, label %loop
inspect:
  %a = icmp eq i32 %accepted, %primary
  %b = icmp eq i32 %pairs, %complete
  %mixed = icmp eq i32 %complete, 15
  %one = icmp eq i32 %partial, 1
  %c = select i1 %mixed, i1 %one, i1 true
  %ab = and i1 %a, %b
  %counts = and i1 %ab, %c
  %footprint = call i1 @minimum_footprint(ptr %sc, i32 %complete)
  %passed = and i1 %counts, %footprint
  br label %free
free:
  %result = phi i1 [ false, %entry ], [ false, %prepare ], [ false, %finalize ], [ %passed, %inspect ]
  call void @pbrt_scene_free(ptr %sc)
  call i32 @lml_fs_remove(ptr @minimum_lens_path)
  call i32 @lml_fs_remove(ptr @minimum_mask)
  ret i1 %result
}

@minimum_partial_input = private unnamed_addr constant [291 x i8] c"Camera \22realistic\22 \22string lensfile\22 \22minimum.dat\22 \22float focusdistance\22 2 \22float aperturediameter\22 16 \22string aperture\22 \22minimum.pfm\22\0AFilm \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1 \22float diagonal\22 35\0APixelFilter \22box\22\0ASampler \22independent\22 \22integer pixelsamples\22 1\0AWorldBegin\0A\00"
@minimum_mixed_input = private unnamed_addr constant [293 x i8] c"Camera \22realistic\22 \22string lensfile\22 \22minimum.dat\22 \22float focusdistance\22 2 \22float aperturediameter\22 16 \22string aperture\22 \22minimum.pfm\22\0AFilm \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16 \22float diagonal\22 35\0APixelFilter \22box\22\0ASampler \22independent\22 \22integer pixelsamples\22 1\0AWorldBegin\0A\00"
@minimum_blocked_input = private unnamed_addr constant [293 x i8] c"Camera \22realistic\22 \22string lensfile\22 \22minimum.dat\22 \22float focusdistance\22 2 \22float aperturediameter\22 16 \22string aperture\22 \22minimum.pfm\22\0AFilm \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 128 \22float diagonal\22 35\0APixelFilter \22box\22\0ASampler \22independent\22 \22integer pixelsamples\22 1\0AWorldBegin\0A\00"
@minimum_regular_input = private unnamed_addr constant [293 x i8] c"Camera \22realistic\22 \22string lensfile\22 \22minimum.dat\22 \22float focusdistance\22 2 \22float aperturediameter\22 16 \22string aperture\22 \22minimum.pfm\22\0AFilm \22rgb\22 \22integer xresolution\22 80 \22integer yresolution\22 40 \22float diagonal\22 35\0APixelFilter \22box\22\0ASampler \22independent\22 \22integer pixelsamples\22 1\0AWorldBegin\0A\00"

define internal i1 @motion_endpoint(ptr %anim, float %time, ptr %expected) nounwind {
entry:
  %scratch = alloca %struct.Transform, align 32
  %xf = call ptr @pbrt_instance_transform_at(ptr null, ptr %anim, float %time, ptr %scratch)
  %inverse = getelementptr %struct.Transform, ptr %xf, i32 0, i32 1
  %expected_inverse = getelementptr %struct.Transform, ptr %expected, i32 0, i32 1
  %a = call i1 @pbrt_transforms_differ(ptr %xf, ptr %expected)
  %b = call i1 @pbrt_transforms_differ(ptr %inverse, ptr %expected_inverse)
  %different = or i1 %a, %b
  %same = xor i1 %different, true
  ret i1 %same
}

define internal i1 @clamp_and_stationary() nounwind {
entry:
  %a = alloca %struct.Transform, align 32
  %b = alloca %struct.Transform, align 32
  %scratch = alloca %struct.Transform, align 32
  call void @pbrt_xform_translate(%struct.Vec3f { float -1.0, float 3.0, float 7.0 }, ptr %a)
  call void @pbrt_xform_translate(%struct.Vec3f { float 3.0, float -1.0, float 9.0 }, ptr %b)
  %anim = call ptr @pbrt_instance_motion_new(ptr %a, ptr %b, float 2.0, float 6.0)
  %still = call ptr @pbrt_instance_motion_new(ptr %a, ptr %a, float 2.0, float 6.0)
  %step = call ptr @pbrt_instance_motion_new(ptr %a, ptr %b, float 2.0, float 2.0)
  %v0 = icmp ne ptr %anim, null
  %v1 = icmp ne ptr %still, null
  %v2 = icmp ne ptr %step, null
  %both = and i1 %v0, %v1
  %ready = and i1 %both, %v2
  br i1 %ready, label %test, label %release
test:
  %before = call i1 @motion_endpoint(ptr %anim, float -1.0, ptr %a)
  %start = call i1 @motion_endpoint(ptr %anim, float 2.0, ptr %a)
  %end = call i1 @motion_endpoint(ptr %anim, float 6.0, ptr %b)
  %after = call i1 @motion_endpoint(ptr %anim, float 8.0, ptr %b)
  %quarter = call ptr @pbrt_instance_transform_at(ptr null, ptr %anim, float 3.0, ptr %scratch)
  %origin = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %quarter, %struct.Vec3f zeroinitializer)
  %interpolated = call i1 @near3(%struct.Vec3f %origin, %struct.Vec3f { float 0.0, float 2.0, float 7.5 })
  %stationary = call i1 @motion_endpoint(ptr %still, float 4.0, ptr %a)
  ; Equal transform times form a step after the shared endpoint.
  %at = call i1 @motion_endpoint(ptr %step, float 2.0, ptr %a)
  %past = call i1 @motion_endpoint(ptr %step, float 3.0, ptr %b)
  %ok1 = and i1 %before, %start
  %ok2 = and i1 %ok1, %end
  %ok3 = and i1 %ok2, %after
  %ok4 = and i1 %ok3, %interpolated
  %ok5 = and i1 %ok4, %stationary
  %ok6 = and i1 %ok5, %at
  %ok7 = and i1 %ok6, %past
  br label %release
release:
  %result = phi i1 [ false, %entry ], [ %ok7, %test ]
  call void @lml_free(ptr %anim)
  call void @lml_free(ptr %still)
  call void @lml_free(ptr %step)
  ret i1 %result
}

define internal i1 @no_pixel_jitter() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %sampler = alloca %struct.PbrtSampler, align 16
  %filter = alloca %struct.PbrtFilter, align 8
  call void @pbrt_scene_init(ptr %sc)
  store %struct.PbrtFilter { i32 0, float 0.5, float 0.5, float 0.0, float 0.0 }, ptr %filter, align 8
  %dim = getelementptr %struct.PbrtSampler, ptr %sampler, i32 0, i32 5
  %mask = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 48
  call void @pbrt_sampler_init(ptr %sampler, i32 0, i32 16, i32 71)
  call void @pbrt_sampler_set_resolution(ptr %sampler, i32 32, i32 24)
  call void @pbrt_sampler_start_pixel(ptr %sampler, i32 1, i32 2, i32 5, i32 0)
  %regular = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %sampler, ptr %filter)
  %before = load i32, ptr %dim, align 4
  %first = call float @pbrt_sampler_get_1d(ptr %sampler)
  ; Fix the lens and shutter without shifting the path sampler.
  store i32 1, ptr %mask, align 4
  call void @pbrt_sampler_start_pixel(ptr %sampler, i32 1, i32 2, i32 5, i32 0)
  %fixed = call %struct.CameraSample @pbrt_scene_camera_sample(ptr %sc, ptr %sampler, ptr %filter)
  %after = load i32, ptr %dim, align 4
  %second = call float @pbrt_sampler_get_1d(ptr %sampler)
  %d = icmp eq i32 %after, %before
  %sample = fcmp oeq float %second, %first
  %x = extractvalue %struct.CameraSample %fixed, 0, 0
  %y = extractvalue %struct.CameraSample %fixed, 0, 1
  %w = extractvalue %struct.CameraSample %fixed, 1
  %t = extractvalue %struct.CameraSample %fixed, 2
  %u = extractvalue %struct.CameraSample %fixed, 3, 0
  %v = extractvalue %struct.CameraSample %fixed, 3, 1
  %a = fcmp oeq float %x, 0.0
  %b = fcmp oeq float %y, 0.0
  %c = fcmp oeq float %w, 1.0
  %e = fcmp oeq float %t, 0.5
  %f = fcmp oeq float %u, 0.5
  %g = fcmp oeq float %v, 0.5
  %vary = extractvalue %struct.CameraSample %regular, 2
  %moved = fcmp one float %vary, %t
  call void @pbrt_scene_free(ptr %sc)
  %ok1 = and i1 %a, %b
  %ok2 = and i1 %ok1, %c
  %ok3 = and i1 %ok2, %d
  %ok4 = and i1 %ok3, %e
  %ok5 = and i1 %ok4, %f
  %ok6 = and i1 %ok5, %g
  %ok7 = and i1 %ok6, %sample
  %ok8 = and i1 %ok7, %moved
  ret i1 %ok8
}

@arena_long = private unnamed_addr constant [11 x i8] c"wavelength\00"
@arena_short = private unnamed_addr constant [4 x i8] c"rgb\00"
; Strings above 16 KiB use overflow storage. The seventeenth copy
; grows its pointer table without moving any previous string.
define internal i1 @check_block_copies(ptr %arena) nounwind {
entry:
  %source = alloca [16385 x i8], align 16
  %copies = alloca [17 x ptr], align 8
  call void @llvm.memset.p0.i64(ptr %source, i8 120, i64 16384, i1 false)
  %nul = getelementptr i8, ptr %source, i64 16384
  store i8 0, ptr %nul, align 1
  br label %copy
copy:
  %i = phi i64 [ 0, %entry ], [ %next, %save ]
  %offset = trunc i64 %i to i8
  %tag = add i8 %offset, 65
  store i8 %tag, ptr %source, align 1
  %owned = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr %source)
  %nonnull = icmp ne ptr %owned, null
  %distinct = icmp ne ptr %owned, %source
  %ok = and i1 %nonnull, %distinct
  br i1 %ok, label %save, label %failed
save:
  %slot = getelementptr ptr, ptr %copies, i64 %i
  store ptr %owned, ptr %slot, align 8
  %next = add nuw nsw i64 %i, 1
  %more = icmp ult i64 %next, 17
  br i1 %more, label %copy, label %check
check:
  %tp = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 3
  %np = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 4
  %table = load ptr, ptr %tp, align 8
  %n = load i32, ptr %np, align 4
  %has = icmp ne ptr %table, null
  %count = icmp eq i32 %n, 17
  %complete = and i1 %has, %count
  br i1 %complete, label %compare, label %failed
compare:
  %j = phi i64 [ 0, %check ], [ %inc, %advance ]
  %idx = trunc i64 %j to i8
  %letter = add i8 %idx, 65
  store i8 %letter, ptr %source, align 1
  %before = getelementptr ptr, ptr %copies, i64 %j
  %after = getelementptr ptr, ptr %table, i64 %j
  %old = load ptr, ptr %before, align 8
  %new = load ptr, ptr %after, align 8
  %same = icmp eq ptr %old, %new
  %eq = call i32 @lml_str_eq(ptr %old, ptr %source)
  %equal = icmp ne i32 %eq, 0
  %match = and i1 %same, %equal
  br i1 %match, label %advance, label %failed
advance:
  %inc = add nuw nsw i64 %j, 1
  %again = icmp ult i64 %inc, 17
  br i1 %again, label %compare, label %done
done:
  ret i1 true
failed:
  ret i1 false
}

define internal i1 @arena_growth() nounwind {
entry:
  %arena = alloca %struct.PbrtPlArena, align 8
  call void @pbrt_pl_arena_init(ptr %arena)
  %first = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr @arena_long)
  %valid = call i1 @check_block_copies(ptr %arena)
  call void @pbrt_pl_arena_reset(ptr %arena)
  %usedp = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 2
  %ovfp = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 3
  %np = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 4
  %used = load i64, ptr %usedp, align 8
  %n = load i32, ptr %np, align 4
  %empty = icmp eq i64 %used, 0
  %reset = icmp eq i32 %n, 0
  %short = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr @arena_short)
  %present = icmp ne ptr %short, null
  br i1 %present, label %compare, label %free
compare:
  %reused = icmp eq ptr %first, %short
  %eq = call i32 @lml_str_eq(ptr %short, ptr @arena_short)
  %text = icmp ne i32 %eq, 0
  %same = and i1 %reused, %text
  br label %free
free:
  %ready = phi i1 [ false, %entry ], [ %same, %compare ]
  call void @pbrt_pl_arena_free(ptr %arena)
  %buf = load ptr, ptr %arena, align 8
  %ovf = load ptr, ptr %ovfp, align 8
  %no.buf = icmp eq ptr %buf, null
  %no.ovf = icmp eq ptr %ovf, null
  %ok1 = and i1 %valid, %empty
  %ok2 = and i1 %ok1, %reset
  %ok3 = and i1 %ok2, %ready
  %ok4 = and i1 %ok3, %no.buf
  %ok5 = and i1 %ok4, %no.ovf
  ret i1 %ok5
}

@parameter_text = private unnamed_addr constant [134 x i8] c"\22blackbody lamp\22 6500 \22blackbody twice\22 [6500 2] \22spectrum band\22 [450 1 460 1] \22spectrum day\22 \22stdillum-D65\22 \22rgb paint\22 [0.25 0.5 1]\00"
@parameter_lamp = private unnamed_addr constant [5 x i8] c"lamp\00"
@parameter_twice = private unnamed_addr constant [6 x i8] c"twice\00"
@parameter_band = private unnamed_addr constant [5 x i8] c"band\00"
@parameter_day = private unnamed_addr constant [4 x i8] c"day\00"
@parameter_paint = private unnamed_addr constant [6 x i8] c"paint\00"
@parameter_missing = private unnamed_addr constant [8 x i8] c"missing\00"
define internal i1 @emission_parameters() nounwind {
entry:
  %lex = alloca %struct.PbrtLex, align 8
  %params = alloca %struct.PbrtParamList, align 8
  %arena = alloca %struct.PbrtPlArena, align 8
  call void @pbrt_pl_arena_init(ptr %arena)
  call void @pbrt_lex_init(ptr %lex, ptr @parameter_text, i64 133)
  call void @pbrt_pl_parse_arena(ptr %lex, ptr %params, ptr %arena)
  %fallback = insertvalue %struct.Vec3f { float -1.0, float -2.0, float poison }, float -3.0, 2
  %lamp = call %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %params, ptr @parameter_lamp, %struct.Vec3f %fallback)
  %twice = call %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %params, ptr @parameter_twice, %struct.Vec3f %fallback)
  %band = call %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %params, ptr @parameter_band, %struct.Vec3f %fallback)
  %day = call %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %params, ptr @parameter_day, %struct.Vec3f %fallback)
  %paint = call %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %params, ptr @parameter_paint, %struct.Vec3f %fallback)
  %missing = call %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %params, ptr @parameter_missing, %struct.Vec3f %fallback)
  call void @pbrt_lex_free(ptr %lex)
  call void @pbrt_pl_arena_free(ptr %arena)
  ; The parameter getter clips the negative green of the 450-460 nm
  ; band. D65 retains its original intensity without normalizing Y.
  %scaled = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %lamp, float 2.0)
  %lamp.ok = call i1 @near3(%struct.Vec3f %lamp, %struct.Vec3f { float f0x3F6C9678, float f0x3F5F111F, float f0x3F6AC68B })
  %twice.ok = call i1 @near3(%struct.Vec3f %twice, %struct.Vec3f %scaled)
  %band.ok = call i1 @near3(%struct.Vec3f %band, %struct.Vec3f { float f0x3C122EF7, float 0.0, float f0x3E421A55 })
  %green = extractvalue %struct.Vec3f %band, 1
  %clipped = fcmp oeq float %green, 0.0
  %paint.ok = call i1 @near3(%struct.Vec3f %paint, %struct.Vec3f { float 0.25, float 0.5, float 1.0 })
  %default = call i1 @near3(%struct.Vec3f %missing, %struct.Vec3f %fallback)
  %d0 = extractvalue %struct.Vec3f %day, 0
  %day0.lo = fcmp ogt float %d0, f0x42B40000
  %day0.hi = fcmp olt float %d0, f0x42DC0000
  %day0 = and i1 %day0.lo, %day0.hi
  %d1 = extractvalue %struct.Vec3f %day, 1
  %day1.lo = fcmp ogt float %d1, f0x42B40000
  %day1.hi = fcmp olt float %d1, f0x42DC0000
  %day1 = and i1 %day1.lo, %day1.hi
  %d2 = extractvalue %struct.Vec3f %day, 2
  %day2.lo = fcmp ogt float %d2, f0x42B40000
  %day2.hi = fcmp olt float %d2, f0x42DC0000
  %day2 = and i1 %day2.lo, %day2.hi
  %ok1 = and i1 %lamp.ok, %twice.ok
  %ok2 = and i1 %ok1, %band.ok
  %ok3 = and i1 %ok2, %clipped
  %ok4 = and i1 %ok3, %paint.ok
  %ok5 = and i1 %ok4, %default
  %ok6 = and i1 %ok5, %day0
  %ok7 = and i1 %ok6, %day1
  %ok8 = and i1 %ok7, %day2
  ret i1 %ok8
}

; A 90 degree perspective maps z to 9/8 * (1 - 1/z).
define internal i1 @projection() nounwind {
entry:
  %m = alloca %struct.SquareMatrix3, align 32
  %xf = alloca %struct.Transform, align 32
  %mi = getelementptr %struct.Transform, ptr %xf, i32 0, i32 1
  call void @pbrt_mat3_identity(ptr %m)
  %v = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %m, %struct.Vec3f { float 1.0, float -0.5, float 3.0 })
  %identity = call i1 @near3(%struct.Vec3f %v, %struct.Vec3f { float 1.0, float -0.5, float 3.0 })
  call void @pbrt_xform_perspective_fov_deg(float 90.0, float 1.0, float 9.0, ptr %xf)
  %near = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %xf, %struct.Vec3f { float 1.0, float -0.5, float 1.0 })
  %middle = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %xf, %struct.Vec3f { float 1.0, float -0.5, float 3.0 })
  %far = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %xf, %struct.Vec3f { float 0.0, float 0.0, float 9.0 })
  %restored = call %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr %mi, %struct.Vec3f %middle)
  %a = call i1 @near3(%struct.Vec3f %near, %struct.Vec3f { float 1.0, float -0.5, float 0.0 })
  %b = call i1 @near3(%struct.Vec3f %middle, %struct.Vec3f { float f0x3EAAAAAB, float f0xBE2AAAAB, float 0.75 })
  %c = call i1 @near3(%struct.Vec3f %far, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %d = call i1 @near3(%struct.Vec3f %restored, %struct.Vec3f { float 1.0, float -0.5, float 3.0 })
  %ok1 = and i1 %identity, %a
  %ok2 = and i1 %ok1, %b
  %ok3 = and i1 %ok2, %c
  %ok4 = and i1 %ok3, %d
  ret i1 %ok4
}

define internal i1 @cpu_helpers() nounwind {
entry:
  %sp = alloca float, align 8
  %cp = alloca float, align 8
  call void @pbrt_cpu_sincosf(float -0.5, ptr %sp, ptr %cp)
  %s = load float, ptr %sp, align 8
  %c = load float, ptr %cp, align 8
  %pair = call { float, float } @pbrt_cpu_sincos_pairf(float -0.5)
  %s0 = extractvalue { float, float } %pair, 0
  %c0 = extractvalue { float, float } %pair, 1
  %same_s = fcmp oeq float %s, %s0
  %same_c = fcmp oeq float %c, %c0
  %asin = call float @pbrt_cpu_safe_asinf(float -1.25)
  %acos = call float @pbrt_cpu_safe_acosf(float 1.25)
  %root = call float @pbrt_cpu_cbrtf(float -27.0)
  %erf = call float @pbrt_cpu_erfinvf(float 0.5)
  %s_err = fsub float %s, f0xBEF57744
  %s_abs = call float @llvm.fabs.f32(float %s_err)
  %s_ok = fcmp olt float %s_abs, f0x3456BF95
  %c_err = fsub float %c, f0x3F60A940
  %c_abs = call float @llvm.fabs.f32(float %c_err)
  %c_ok = fcmp olt float %c_abs, f0x3456BF95
  %asin_err = fsub float %asin, f0xBFC90FDB
  %asin_abs = call float @llvm.fabs.f32(float %asin_err)
  %asin_ok = fcmp olt float %asin_abs, f0x3456BF95
  %acos_err = fsub float %acos, f0x00000000
  %acos_abs = call float @llvm.fabs.f32(float %acos_err)
  %acos_ok = fcmp olt float %acos_abs, f0x3456BF95
  %root_err = fsub float %root, f0xC0400000
  %root_abs = call float @llvm.fabs.f32(float %root_err)
  %root_ok = fcmp olt float %root_abs, f0x3456BF95
  %erf_err = fsub float %erf, f0x3EF430FE
  %erf_abs = call float @llvm.fabs.f32(float %erf_err)
  %erf_ok = fcmp olt float %erf_abs, f0x3456BF95
  %x = call <4 x float> @pbrt_cpu_log4f(<4 x float> <float 0.25, float 0.5, float 1.0, float 4.0>)
  %y = call <4 x float> @pbrt_cpu_exp4f(<4 x float> <float -2.0, float -1.0, float 0.0, float 2.0>)
  %x_err = fsub <4 x float> %x, <float f0xBFB17218, float f0xBF317218, float f0x00000000, float f0x3FB17218>
  %x_abs = call <4 x float> @llvm.fabs.v4f32(<4 x float> %x_err)
  %x_mask = fcmp olt <4 x float> %x_abs, splat (float f0x358637BD)
  %x_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %x_mask)
  %y_err = fsub <4 x float> %y, <float f0x3E0A9555, float f0x3EBC5AB2, float f0x3F800000, float f0x40EC7326>
  %y_abs = call <4 x float> @llvm.fabs.v4f32(<4 x float> %y_err)
  %y_mask = fcmp olt <4 x float> %y_abs, splat (float f0x358637BD)
  %y_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %y_mask)
  %ok1 = and i1 %same_s, %same_c
  %ok2 = and i1 %ok1, %s_ok
  %ok3 = and i1 %ok2, %c_ok
  %ok4 = and i1 %ok3, %asin_ok
  %ok5 = and i1 %ok4, %acos_ok
  %ok6 = and i1 %ok5, %root_ok
  %ok7 = and i1 %ok6, %erf_ok
  %ok8 = and i1 %ok7, %x_ok
  %ok9 = and i1 %ok8, %y_ok
  ret i1 %ok9
}

@ptex_file = private unnamed_addr constant [26 x i8] c"tests/data/rgb-filter.ptx\00"

; Face 0 is a 4x4 byte ramp. Face 1 is a constant (255, 128, 32).
; Scalar lookups average RGB and a full-face footprint averages the ramp.
define internal i1 @ptex_rgb() nounwind {
entry:
  %pt = alloca %struct.PbrtPtex, align 8
  %tex = alloca %struct.PbrtTexture, align 16
  %rc = call i32 @pbrt_ptex_open(ptr @ptex_file, ptr %pt)
  %opened = icmp ne i32 %rc, 0
  br i1 %opened, label %inspect, label %failed
inspect:
  %count = call i32 @pbrt_ptex_num_faces(ptr %pt)
  %channels = call i32 @pbrt_ptex_num_channels(ptr %pt)
  %a = call i32 @pbrt_ptex_face_is_constant(ptr %pt, i32 0)
  %b = call i32 @pbrt_ptex_face_is_constant(ptr %pt, i32 1)
  %two = icmp eq i32 %count, 2
  %three = icmp eq i32 %channels, 3
  %ramp = icmp eq i32 %a, 0
  %constant = icmp ne i32 %b, 0
  %point = call float @pbrt_ptex_eval_scalar(ptr %pt, i32 0, float 0.375, float 0.625, float 0.0, float 0.0, float 0.0, float 0.0)
  %full = call float @pbrt_ptex_eval_scalar(ptr %pt, i32 0, float 0.375, float 0.625, float 1.0, float 0.0, float 0.0, float 1.0)
  store %struct.PbrtTexture { i32 12, i32 0, %struct.Vec3f zeroinitializer, float 1.0, float 1.0, float 0.0, float 0.0, ptr null, ptr null, ptr null }, ptr %tex, align 16
  %extra = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 8
  store ptr %pt, ptr %extra, align 8
  %uv = insertvalue %struct.Vec2f { float 0.375, float poison }, float 0.625, 1
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %rgb = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_face(ptr %tex, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f %n, %struct.Vec2f %uv, i32 1)
  %grey = call float @pbrt_proc_tex_eval_float_face(ptr %tex, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f %n, %struct.Vec2f %uv, i32 1)
  %fallback = call %struct.Vec3f @pbrt_eval_texture_rgb(ptr %tex, i32 -1, %struct.Vec3f { float 0.5, float 0.25, float 0.75 }, %struct.Vec2f %uv)
  %first = call %struct.Vec3f @pbrt_eval_texture_rgb(ptr %tex, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv)
  %second = call %struct.Vec3f @pbrt_eval_texture_rgb_full(ptr %tex, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 1, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n)
  call void @pbrt_ptex_free(ptr %pt)
  %default = call i1 @near3(%struct.Vec3f %fallback, %struct.Vec3f { float 0.5, float 0.25, float 0.75 })
  %same = call i1 @near3(%struct.Vec3f %second, %struct.Vec3f %rgb)
  %point.ref = fdiv float 352.0, 765.0
  %point.diff = fsub float %point, %point.ref
  %point.err = call float @llvm.fabs.f32(float %point.diff)
  %point.ok = fcmp olt float %point.err, f0x33D6BF95
  %full.ref = fdiv float 344.0, 765.0
  %full.diff = fsub float %full, %full.ref
  %full.err = call float @llvm.fabs.f32(float %full.diff)
  %full.ok = fcmp olt float %full.err, f0x33D6BF95
  %grey.ref = fdiv float 415.0, 765.0
  %grey.diff = fsub float %grey, %grey.ref
  %grey.err = call float @llvm.fabs.f32(float %grey.diff)
  %grey.ok = fcmp olt float %grey.err, f0x33D6BF95
  %rgb0 = extractvalue %struct.Vec3f %rgb, 0
  %rgb0.ref = fdiv float 255.0, 255.0
  %rgb0.diff = fsub float %rgb0, %rgb0.ref
  %rgb0.err = call float @llvm.fabs.f32(float %rgb0.diff)
  %rgb0.ok = fcmp olt float %rgb0.err, f0x33D6BF95
  %rgb1 = extractvalue %struct.Vec3f %rgb, 1
  %rgb1.ref = fdiv float 128.0, 255.0
  %rgb1.diff = fsub float %rgb1, %rgb1.ref
  %rgb1.err = call float @llvm.fabs.f32(float %rgb1.diff)
  %rgb1.ok = fcmp olt float %rgb1.err, f0x33D6BF95
  %rgb2 = extractvalue %struct.Vec3f %rgb, 2
  %rgb2.ref = fdiv float 32.0, 255.0
  %rgb2.diff = fsub float %rgb2, %rgb2.ref
  %rgb2.err = call float @llvm.fabs.f32(float %rgb2.diff)
  %rgb2.ok = fcmp olt float %rgb2.err, f0x33D6BF95
  %first0 = extractvalue %struct.Vec3f %first, 0
  %first0.ref = fdiv float 64.0, 255.0
  %first0.diff = fsub float %first0, %first0.ref
  %first0.err = call float @llvm.fabs.f32(float %first0.diff)
  %first0.ok = fcmp olt float %first0.err, f0x33D6BF95
  %first1 = extractvalue %struct.Vec3f %first, 1
  %first1.ref = fdiv float 160.0, 255.0
  %first1.diff = fsub float %first1, %first1.ref
  %first1.err = call float @llvm.fabs.f32(float %first1.diff)
  %first1.ok = fcmp olt float %first1.err, f0x33D6BF95
  %first2 = extractvalue %struct.Vec3f %first, 2
  %first2.ref = fdiv float 128.0, 255.0
  %first2.diff = fsub float %first2, %first2.ref
  %first2.err = call float @llvm.fabs.f32(float %first2.diff)
  %first2.ok = fcmp olt float %first2.err, f0x33D6BF95
  %ok1 = and i1 %two, %three
  %ok2 = and i1 %ok1, %ramp
  %ok3 = and i1 %ok2, %constant
  %ok4 = and i1 %ok3, %default
  %ok5 = and i1 %ok4, %same
  %ok6 = and i1 %ok5, %point.ok
  %ok7 = and i1 %ok6, %full.ok
  %ok8 = and i1 %ok7, %grey.ok
  %ok9 = and i1 %ok8, %rgb0.ok
  %ok10 = and i1 %ok9, %rgb1.ok
  %ok11 = and i1 %ok10, %rgb2.ok
  %ok12 = and i1 %ok11, %first0.ok
  %ok13 = and i1 %ok12, %first1.ok
  %ok14 = and i1 %ok13, %first2.ok
  ret i1 %ok14
failed:
  ret i1 false
}

@scene_path = private unnamed_addr constant [32 x i8] c"build/test_tmp/conformance.pbrt\00"
@render_name0 = private unnamed_addr constant [12 x i8] c"cameraworld\00"
@render_name1 = private unnamed_addr constant [6 x i8] c"world\00"
@render_name2 = private unnamed_addr constant [7 x i8] c"camera\00"
@render_name3 = private unnamed_addr constant [7 x i8] c"Camera\00"
@render_name4 = private unnamed_addr constant [1 x i8] c"\00"
@space_scene0 = private unnamed_addr constant [119 x i8] c"LookAt 3 4 5  4 4 5  0 1 0\0ACamera \22perspective\22\0AFilm \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AWorldBegin\0A\00"
@space_scene1 = private unnamed_addr constant [151 x i8] c"Option \22rendercoordsys\22 \22world\22\0ALookAt 3 4 5  4 4 5  0 1 0\0ACamera \22perspective\22\0AFilm \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AWorldBegin\0A\00"
@space_scene2 = private unnamed_addr constant [151 x i8] c"LookAt 3 4 5  4 4 5  0 1 0\0ACamera \22perspective\22\0AOption \22rendercoordsys\22 \22world\22\0AFilm \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AWorldBegin\0A\00"
@space_scene3 = private unnamed_addr constant [407 x i8] c"Film \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AMakeNamedMedium \22before\22 \22string type\22 \22homogeneous\22\0ATranslate -3 0 0\0ACamera \22perspective\22\0AIdentity\0AMakeNamedMedium \22first\22 \22string type\22 \22homogeneous\22\0AOption \22rendercoordsys\22 \22world\22\0AMakeNamedMedium \22between\22 \22string type\22 \22homogeneous\22\0ATranslate -4 0 0\0ACamera \22perspective\22\0AIdentity\0AMakeNamedMedium \22last\22 \22string type\22 \22homogeneous\22\0AWorldBegin\0A\00"
@space_scene4 = private unnamed_addr constant [88 x i8] c"Translate -3 0 0\0AFilm \22rgb\22 \22integer xresolution\22 2 \22integer yresolution\22 2\0AWorldBegin\0A\00"

define internal i1 @read_scene(ptr %sc, ptr %src, i32 %space) nounwind {
entry:
  %rc = call i32 @test_write_scene(ptr @scene_path, ptr %src)
  %wrote = icmp ne i32 %rc, 0
  br i1 %wrote, label %choose, label %failed
choose:
  %default = icmp slt i32 %space, 0
  br i1 %default, label %basic, label %explicit
basic:
  %a = call i32 @pbrt_parse_scene_file(ptr @scene_path, ptr %sc)
  br label %done
explicit:
  %b = call i32 @pbrt_parse_scene_in_space(ptr @scene_path, ptr %sc, i32 %space)
  br label %done
done:
  %status = phi i32 [ %a, %basic ], [ %b, %explicit ]
  call i32 @lml_fs_remove(ptr @scene_path)
  %ok = icmp ne i32 %status, 0
  ret i1 %ok
failed:
  ret i1 false
}

; Camera position (3,4,5) distinguishes camera-world from world space.
; Looking along +X distinguishes camera space from the other two.
define internal i1 @check_space(ptr %src, i32 %space, i32 %expected) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i1 @read_scene(ptr %sc, ptr %src, i32 %space)
  br i1 %parsed, label %inspect, label %free
inspect:
  %mp = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 1
  %op = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 15
  %origin = load %struct.Vec3f, ptr %op, align 4
  %position = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mp, %struct.Vec3f zeroinitializer)
  %forward = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mp, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %world = icmp eq i32 %expected, 1
  %camera = icmp eq i32 %expected, 2
  %o = select i1 %world, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 3.0, float 4.0, float 5.0 }
  %p = select i1 %world, %struct.Vec3f { float 3.0, float 4.0, float 5.0 }, %struct.Vec3f zeroinitializer
  %f = select i1 %camera, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }
  %a = call i1 @near3(%struct.Vec3f %origin, %struct.Vec3f %o)
  %b = call i1 @near3(%struct.Vec3f %position, %struct.Vec3f %p)
  %c = call i1 @near3(%struct.Vec3f %forward, %struct.Vec3f %f)
  %ab = and i1 %a, %b
  %all = and i1 %ab, %c
  br label %free
free:
  %valid = phi i1 [ false, %entry ], [ %all, %inspect ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %valid
}

define internal i1 @render_spaces() nounwind {
entry:
  %mode0 = call i32 @pbrt_render_space_for_name(ptr @render_name0)
  %name0 = icmp eq i32 %mode0, 0
  %mode1 = call i32 @pbrt_render_space_for_name(ptr @render_name1)
  %name1 = icmp eq i32 %mode1, 1
  %mode2 = call i32 @pbrt_render_space_for_name(ptr @render_name2)
  %name2 = icmp eq i32 %mode2, 2
  %mode3 = call i32 @pbrt_render_space_for_name(ptr @render_name3)
  %name3 = icmp eq i32 %mode3, -1
  %mode4 = call i32 @pbrt_render_space_for_name(ptr @render_name4)
  %name4 = icmp eq i32 %mode4, -1
  %case0 = call i1 @check_space(ptr @space_scene0, i32 -1, i32 0)
  %case1 = call i1 @check_space(ptr @space_scene0, i32 %mode0, i32 0)
  %case2 = call i1 @check_space(ptr @space_scene0, i32 %mode1, i32 1)
  %case3 = call i1 @check_space(ptr @space_scene0, i32 %mode2, i32 2)
  %case4 = call i1 @check_space(ptr @space_scene1, i32 %mode2, i32 1)
  %case5 = call i1 @check_space(ptr @space_scene2, i32 %mode2, i32 2)
  %ok1 = and i1 %name0, %name1
  %ok2 = and i1 %ok1, %name2
  %ok3 = and i1 %ok2, %name3
  %ok4 = and i1 %ok3, %name4
  %ok5 = and i1 %ok4, %case0
  %ok6 = and i1 %ok5, %case1
  %ok7 = and i1 %ok6, %case2
  %ok8 = and i1 %ok7, %case3
  %ok9 = and i1 %ok8, %case4
  %ok10 = and i1 %ok9, %case5
  ret i1 %ok10
}

; Each medium snapshots the frame at declaration. A later Option only
; affects the following Camera, and an absent Camera keeps the default.
define internal i1 @declarations() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %read = call i1 @read_scene(ptr %sc, ptr @space_scene3, i32 0)
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 24
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %n = load i32, ptr %np, align 4
  %media = load ptr, ptr %mp, align 8
  %four = icmp eq i32 %n, 4
  %valid = and i1 %read, %four
  br i1 %valid, label %medium, label %reset
medium:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %m = getelementptr %struct.PbrtMedium, ptr %media, i32 %i, i32 1
  %offset = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m, %struct.Vec3f zeroinitializer)
  %middle = sub i32 %i, 1
  %translated = icmp ult i32 %middle, 2
  %expected = select i1 %translated, %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, %struct.Vec3f zeroinitializer
  %same = call i1 @near3(%struct.Vec3f %offset, %struct.Vec3f %expected)
  br i1 %same, label %advance, label %reset
advance:
  %next = add nuw nsw i32 %i, 1
  %done = icmp eq i32 %next, 4
  br i1 %done, label %reset, label %medium
reset:
  %all = phi i1 [ false, %entry ], [ false, %medium ], [ true, %advance ]
  call void @pbrt_scene_free(ptr %sc)
  call void @pbrt_scene_init(ptr %sc)
  %implicit = call i1 @read_scene(ptr %sc, ptr @space_scene4, i32 2)
  %xf = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 1
  %op = getelementptr %struct.PbrtCamera, ptr %sc, i64 0, i32 15
  %origin = load %struct.Vec3f, ptr %op, align 4
  %position = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %xf, %struct.Vec3f zeroinitializer)
  %o = call i1 @near3(%struct.Vec3f %origin, %struct.Vec3f zeroinitializer)
  %p = call i1 @near3(%struct.Vec3f %position, %struct.Vec3f zeroinitializer)
  call void @pbrt_scene_free(ptr %sc)
  %ok1 = and i1 %all, %implicit
  %ok2 = and i1 %ok1, %o
  %ok3 = and i1 %ok2, %p
  ret i1 %ok3
}

@opts_prefix = private unnamed_addr constant [178 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22independent\22 \22integer seed\22 5\0AIntegrator \22sppm\22\0AOption \22seed\22 4\0AOption \22disablePixelJitter\22 false\0AWorldBegin\0A\00"
@opts_explicit = private unnamed_addr constant [213 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AOption \22seed\22 10\0ASampler \22halton\22 \22integer seed\22 0\0AIntegrator \22sppm\22 \22integer seed\22 11\0AOption \22seed\22 8\0AOption \22disablewavelengthjitter\22 false\0AWorldBegin\0A\00"
@opts_repeated = private unnamed_addr constant [176 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ASampler \22halton\22 \22integer seed\22 4\0AIntegrator \22sppm\22 \22integer seed\22 13\0ASampler \22zsobol\22\0AIntegrator \22sppm\22\0AWorldBegin\0A\00"

define internal i1 @option_case(ptr %src, i32 %sampler, i32 %photon, i32 %flags, i32 %global) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 32
  %pp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 43
  %fp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 48
  %gp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 50
  store i32 7, ptr %sp, align 4
  store i32 3, ptr %fp, align 4
  %parsed = call i1 @read_scene(ptr %sc, ptr %src, i32 -1)
  %s = load i32, ptr %sp, align 4
  %p = load i32, ptr %pp, align 4
  %f = load i32, ptr %fp, align 4
  %g = load i32, ptr %gp, align 4
  call void @pbrt_scene_free(ptr %sc)
  %a = icmp eq i32 %s, %sampler
  %b = icmp eq i32 %p, %photon
  %c = icmp eq i32 %f, %flags
  %d = icmp eq i32 %g, %global
  %ok1 = and i1 %parsed, %a
  %ok2 = and i1 %ok1, %b
  %ok3 = and i1 %ok2, %c
  %ok4 = and i1 %ok3, %d
  ret i1 %ok4
}

define internal i1 @option_precedence() nounwind {
entry:
  %a = call i1 @option_case(ptr @opts_prefix, i32 5, i32 4, i32 2, i32 4)
  %b = call i1 @option_case(ptr @opts_explicit, i32 0, i32 11, i32 1, i32 8)
  %c = call i1 @option_case(ptr @opts_repeated, i32 7, i32 7, i32 3, i32 7)
  %ok1 = and i1 %a, %b
  %ok2 = and i1 %ok1, %c
  ret i1 %ok2
}

@wide_exr = private unnamed_addr constant [24 x i8] c"build/test_tmp/wide.exr\00"
@wide_pfm = private unnamed_addr constant [24 x i8] c"build/test_tmp/wide.pfm\00"
; EXR metadata always uses binary32 chromaticities. Compare the raw
; words independently of the renderer precision.
define internal i1 @wide_metadata(ptr %raw) nounwind {
entry:
  %mask = load i32, ptr %raw, align 4
  %flags = and i32 %mask, 23
  %present = icmp eq i32 %flags, 23
  %spp.ptr = getelementptr i32, ptr %raw, i64 19
  %spp = load i32, ptr %spp.ptr, align 4
  %count = icmp eq i32 %spp, 16
  %data.ptr = getelementptr i32, ptr %raw, i64 2
  %display.ptr = getelementptr i32, ptr %raw, i64 6
  %data = load <4 x i32>, ptr %data.ptr, align 4
  %display = load <4 x i32>, ptr %display.ptr, align 4
  %crop.test = icmp eq <4 x i32> %data, <i32 1, i32 1, i32 128, i32 128>
  %full.test = icmp eq <4 x i32> %display, <i32 0, i32 0, i32 129, i32 129>
  %crop = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %crop.test)
  %full = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %full.test)
  %c0.ptr = getelementptr i32, ptr %raw, i64 10
  %c0 = load i32, ptr %c0.ptr, align 4
  %primary0 = icmp eq i32 %c0, 1060454269 ; 0.708
  %c1.ptr = getelementptr i32, ptr %raw, i64 11
  %c1 = load i32, ptr %c1.ptr, align 4
  %primary1 = icmp eq i32 %c1, 1049985286 ; 0.292
  %c2.ptr = getelementptr i32, ptr %raw, i64 12
  %c2 = load i32, ptr %c2.ptr, align 4
  %primary2 = icmp eq i32 %c2, 1043207291 ; 0.17
  %c3.ptr = getelementptr i32, ptr %raw, i64 13
  %c3 = load i32, ptr %c3.ptr, align 4
  %primary3 = icmp eq i32 %c3, 1061947441 ; 0.797
  %c4.ptr = getelementptr i32, ptr %raw, i64 14
  %c4 = load i32, ptr %c4.ptr, align 4
  %primary4 = icmp eq i32 %c4, 1040590045 ; 0.131
  %c5.ptr = getelementptr i32, ptr %raw, i64 15
  %c5 = load i32, ptr %c5.ptr, align 4
  %primary5 = icmp eq i32 %c5, 1027369599 ; 0.046
  %ok1 = and i1 %present, %count
  %ok2 = and i1 %ok1, %crop
  %ok3 = and i1 %ok2, %full
  %ok4 = and i1 %ok3, %primary0
  %ok5 = and i1 %ok4, %primary1
  %ok6 = and i1 %ok5, %primary2
  %ok7 = and i1 %ok6, %primary3
  %ok8 = and i1 %ok7, %primary4
  %ok9 = and i1 %ok8, %primary5
  ret i1 %ok9
}

; The CIE XYZ triplet at 555 nm, in linear Rec.2020 (EXR) or sRGB (PFM).
define internal i1 @wide_pixel(ptr %img, i32 %x, i32 %y, i1 %exr, float %scale) nounwind {
entry:
  %v0 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 0)
  %unit0 = select i1 %exr, float f0x3F059A95, float f0x3DF44F5D
  %ref0 = fmul float %unit0, %scale
  %d0 = fsub float %v0, %ref0
  %err0 = call float @llvm.fabs.f32(float %d0)
  %ch0 = fcmp olt float %err0, f0x3A83126F
  %v1 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 0)
  %unit1 = select i1 %exr, float f0x3FA33919, float f0x3FB0A0E4
  %ref1 = fmul float %unit1, %scale
  %d1 = fsub float %v1, %ref1
  %err1 = call float @llvm.fabs.f32(float %d1)
  %ch1 = fcmp olt float %err1, f0x3A83126F
  %v2 = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 0)
  %unit2 = select i1 %exr, float f0xBCE7FF58, float f0xBE2D7BA6
  %ref2 = fmul float %unit2, %scale
  %d2 = fsub float %v2, %ref2
  %err2 = call float @llvm.fabs.f32(float %d2)
  %ch2 = fcmp olt float %err2, f0x3A83126F
  %ok1 = and i1 %ch0, %ch1
  %ok2 = and i1 %ok1, %ch2
  ret i1 %ok2
}

define internal i1 @wide_file(ptr %sc, ptr %path, i1 %exr) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 16
  %raw = alloca [21 x i32], align 8
  %saved = call i32 @pbrt_scene_write_film(ptr %sc, ptr %path, float 1.0)
  %ok = icmp ne i32 %saved, 0
  br i1 %ok, label %read, label %remove
read:
  %loaded = call i32 @pbrt_image_read_meta(ptr %path, ptr %img, ptr %raw)
  %ready = icmp ne i32 %loaded, 0
  br i1 %ready, label %size, label %remove
size:
  %picture = load %struct.PbrtImage, ptr %img, align 16
  %w = extractvalue %struct.PbrtImage %picture, 0
  %h = extractvalue %struct.PbrtImage %picture, 1
  %c = extractvalue %struct.PbrtImage %picture, 2
  %width = icmp eq i32 %w, 128
  %height = icmp eq i32 %h, 128
  %rgb = icmp eq i32 %c, 3
  %dims = and i1 %width, %height
  %shape = and i1 %dims, %rgb
  br i1 %shape, label %check, label %free
check:
  %a = call i1 @wide_pixel(ptr %img, i32 0, i32 0, i1 %exr, float 1.0)
  %b = call i1 @wide_pixel(ptr %img, i32 127, i32 127, i1 %exr, float 0.5)
  %dark = call i1 @wide_pixel(ptr %img, i32 0, i32 127, i1 %exr, float 0.0)
  %corners = and i1 %a, %b
  %pixels = and i1 %corners, %dark
  br i1 %exr, label %metadata, label %free
metadata:
  %md = call i1 @wide_metadata(ptr %raw)
  %matches = and i1 %pixels, %md
  br label %free
free:
  %valid = phi i1 [ false, %size ], [ %pixels, %check ], [ %matches, %metadata ]
  call void @pbrt_image_free(ptr %img)
  br label %remove
remove:
  %result = phi i1 [ false, %entry ], [ false, %read ], [ %valid, %free ]
  call i32 @lml_fs_remove(ptr %path)
  ret i1 %result
}

define internal i1 @wide_color_output() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %filter = alloca %struct.PbrtFilter, align 8
  call void @pbrt_scene_init(ptr %sc)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  store %struct.PbrtFilter { i32 0, float 0.5, float 0.5, float 0.0, float 0.0 }, ptr %filter, align 8
  %rc = call i32 @pbrt_film_init(ptr %film, i32 130, i32 130, i32 1, i32 1, i32 129, i32 129, float 4.0, ptr %filter)
  %ready = icmp ne i32 %rc, 0
  br i1 %ready, label %samples, label %free
samples:
  %space = call ptr @pbrt_colorspace_for_image(i32 3)
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 1
  store ptr %space, ptr %slot, align 8
  %swl = insertvalue %struct.SampledWavelengths { <4 x float> splat (float 555.0), <4 x float> poison }, <4 x float> splat (float 1.0), 1
  call void @pbrt_film_add_sample(ptr %film, i32 1, i32 1, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl, float 2.0)
  call void @pbrt_film_add_sample(ptr %film, i32 128, i32 128, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl, float 1.0)
  call void @pbrt_film_add_sample(ptr %film, i32 128, i32 128, <4 x float> zeroinitializer, %struct.SampledWavelengths %swl, float 1.0)
  ; A 128 x 128 crop reaches the parallel row conversion threshold.
  call void @lml_parallel_init(i32 2)
  %pfm = call i1 @wide_file(ptr %sc, ptr @wide_pfm, i1 false)
  %exr = call i1 @wide_file(ptr %sc, ptr @wide_exr, i1 true)
  call void @lml_parallel_cleanup()
  %both = and i1 %pfm, %exr
  br label %free
free:
  %result = phi i1 [ false, %entry ], [ %both, %samples ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %result
}

@azimuth_file = private unnamed_addr constant [33 x i8] c"tests/data/measured-azimuth.bsdf\00"

; Uniform VNDF, luminance, NDF and sigma. The spectral knots vary with
; azimuth (-pi, 0, pi), elevation (0, pi/2) and wavelength (400, 700).
; theta_m = pi/8 gives PDF = 1 / (sqrt(2) * pi^2) for either direction.
define internal i1 @azimuth_value(ptr %mat, %struct.Vec3f %wo, <4 x float> %expected) nounwind {
entry:
  %p = alloca float, align 8
  store float 0.0, ptr %p, align 8
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %f = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %n, <4 x float> <float 400.0, float 550.0, float 700.0, float 800.0>, ptr %p)
  %a = load float, ptr %p, align 8
  %b = call float @pbrt_measured_bsdf_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %n)
  %d = fsub <4 x float> %f, %expected
  %low = fcmp ogt <4 x float> %d, <float -0.00000095367431640625, float -0.00000095367431640625, float -0.00000095367431640625, float -0.00000095367431640625>
  %high = fcmp olt <4 x float> %d, <float 0.00000095367431640625, float 0.00000095367431640625, float 0.00000095367431640625, float 0.00000095367431640625>
  %channels = and <4 x i1> %low, %high
  %values = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %channels)
  %da = fsub float %a, f0x3D92BA8F
  %db = fsub float %b, f0x3D92BA8F
  %ea = call float @llvm.fabs.f32(float %da)
  %eb = call float @llvm.fabs.f32(float %db)
  %pa = fcmp olt float %ea, f0x358637BD
  %pb = fcmp olt float %eb, f0x358637BD
  %pdf = and i1 %pa, %pb
  %ok = and i1 %values, %pdf
  ret i1 %ok
}

define internal i1 @measured_azimuth() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %id = call i32 @pbrt_measured_bsdf_load(ptr @azimuth_file)
  %loaded = icmp sge i32 %id, 0
  br i1 %loaded, label %evaluate, label %failed
evaluate:
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  store i32 %id, ptr %slot, align 4
  %x = call i1 @azimuth_value(ptr %mat, %struct.Vec3f { float f0x3F3504F3, float 0.0, float f0x3F3504F3 }, <4 x float> <float 0.203125, float 0.234375, float 0.265625, float 0.265625>)
  %y = call i1 @azimuth_value(ptr %mat, %struct.Vec3f { float 0.0, float f0x3F3504F3, float f0x3F3504F3 }, <4 x float> <float 0.140625, float 0.171875, float 0.203125, float 0.203125>)
  %ok = and i1 %x, %y
  ret i1 %ok
failed:
  ret i1 false
}

; Ascending even positions followed by descending odd positions defeat
; median-of-three pivots. At equal coordinates starts must precede ends
; regardless of the primitive ID.
define internal i1 @ordered_edges(i1 %paired) nounwind {
entry:
  %edges = alloca [1024 x { float, i32 }], align 16
  %mode = zext i1 %paired to i32
  br label %fill
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %half = lshr i32 %i, 1
  %tail = sub i32 1023, %half
  %bit = and i32 %i, 1
  %even = icmp eq i32 %bit, 0
  %slot = select i1 %even, i32 %half, i32 %tail
  %edge = getelementptr { float, i32 }, ptr %edges, i32 %slot
  %tag = getelementptr { float, i32 }, ptr %edge, i32 0, i32 1
  %coord = lshr i32 %i, %mode
  %position = uitofp i32 %coord to float
  %kind = xor i32 %bit, %mode
  %twice = shl i32 %i, 1
  %key = or i32 %twice, %kind
  store float %position, ptr %edge, align 4
  store i32 %key, ptr %tag, align 4
  %next = add nuw nsw i32 %i, 1
  %last = icmp eq i32 %next, 1024
  br i1 %last, label %sort, label %fill
sort:
  call void @pbrt_sort_edges(ptr %edges, i32 1024)
  br label %check
check:
  %j = phi i32 [ 0, %sort ], [ %after, %advance ]
  %q = getelementptr { float, i32 }, ptr %edges, i32 %j
  %t = getelementptr { float, i32 }, ptr %q, i32 0, i32 1
  %actual = load float, ptr %q, align 4
  %packed = load i32, ptr %t, align 4
  %rank = lshr i32 %j, %mode
  %target = uitofp i32 %rank to float
  %id = xor i32 %j, %mode
  %high = shl i32 %id, 1
  %low = and i32 %j, 1
  %expected = or i32 %high, %low
  %ordered = fcmp oeq float %actual, %target
  %associated = icmp eq i32 %packed, %expected
  %ok = and i1 %ordered, %associated
  br i1 %ok, label %advance, label %failed
advance:
  %after = add nuw nsw i32 %j, 1
  %done = icmp eq i32 %after, 1024
  br i1 %done, label %pass, label %check
pass:
  ret i1 true
failed:
  ret i1 false
}

@emissive_curve_source = private unnamed_addr constant [263 x i8] c"WorldBegin\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 2 3]\0AShape \22trianglemesh\22 \22point3 P\22 [0 2 0 1 2 0 0 3 0] \22integer indices\22 [0 1 2]\0AShape \22curve\22 \22string type\22 \22flat\22 \22point3 P\22 [0 0 0 1 0 0 2 0 0 3 0 0] \22float width0\22 0.5 \22float width1\22 1 \22integer splitdepth\22 2\0A\00"

; A separate emitter occupies mesh and light zero. Four equal-length
; segments of the tapered curve must become eight individually lit faces.
define internal i1 @curve_faces(ptr %sc) nounwind {
entry:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 9
  %nmp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 10
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 18
  %nlp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 19
  %ncp = getelementptr %struct.PbrtScene, ptr %sc, i32 0, i32 27
  %meshes = load ptr, ptr %mp, align 8
  %lights = load ptr, ptr %lp, align 8
  %nm = load i32, ptr %nmp, align 4
  %nl = load i32, ptr %nlp, align 4
  %nc = load i32, ptr %ncp, align 4
  %m = icmp ne ptr %meshes, null
  %l = icmp ne ptr %lights, null
  %two = icmp eq i32 %nm, 2
  %nine = icmp eq i32 %nl, 9
  %none = icmp eq i32 %nc, 0
  %storage = and i1 %m, %l
  %counts = and i1 %two, %nine
  %tessellated = and i1 %counts, %none
  %ready = and i1 %storage, %tessellated
  br i1 %ready, label %strip, label %failed
strip:
  %mesh = getelementptr %struct.PbrtTriMesh, ptr %meshes, i32 1
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i32 0, i32 1
  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i32 0, i32 2
  %ip = getelementptr %struct.PbrtTriMesh, ptr %mesh, i32 0, i32 5
  %bp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i32 0, i32 7
  %nv = load i32, ptr %mesh, align 4
  %nt = load i32, ptr %ntp, align 4
  %points = load ptr, ptr %pp, align 8
  %indices = load ptr, ptr %ip, align 8
  %base = load i32, ptr %bp, align 4
  %ten = icmp eq i32 %nv, 10
  %eight = icmp eq i32 %nt, 8
  %first = icmp eq i32 %base, 1
  %positions = icmp ne ptr %points, null
  %indexed = icmp ne ptr %indices, null
  %size = and i1 %ten, %eight
  %bound = and i1 %size, %first
  %buffers = and i1 %positions, %indexed
  %valid = and i1 %buffers, %bound
  br i1 %valid, label %vertex, label %failed
vertex:
  %v = phi i32 [ 0, %strip ], [ %next, %step ]
  %pair = lshr i32 %v, 1
  %k = uitofp i32 %pair to float
  %x = fmul float %k, 0.75
  %growth = fmul float %k, 0.0625
  %r = fadd float %growth, 0.25
  %minus = fneg float %r
  %right = trunc i32 %v to i1
  %z = select i1 %right, float %r, float %minus
  %axis = insertvalue %struct.Vec3f zeroinitializer, float %x, 0
  %target = insertvalue %struct.Vec3f %axis, float %z, 2
  %addr = getelementptr %struct.Vec3f, ptr %points, i32 %v
  %p = load %struct.Vec3f, ptr %addr, align 4
  %point = call i1 @near3(%struct.Vec3f %p, %struct.Vec3f %target)
  br i1 %point, label %step, label %failed
step:
  %next = add nuw nsw i32 %v, 1
  %end = icmp eq i32 %next, 10
  br i1 %end, label %index, label %vertex
index:
  %j = phi i32 [ 0, %step ], [ %more, %advance ]
  %at = getelementptr i32, ptr %indices, i32 %j
  %idx = load i32, ptr %at, align 4
  %inside = icmp ult i32 %idx, %nv
  br i1 %inside, label %advance, label %failed
advance:
  %more = add nuw nsw i32 %j, 1
  %done = icmp eq i32 %more, 24
  br i1 %done, label %face, label %index
face:
  %i = phi i32 [ 0, %advance ], [ %after, %continue ]
  %slot = add i32 %base, %i
  %light = getelementptr %struct.PbrtLight, ptr %lights, i32 %slot
  ; Triangle lights use the integer face index in the p1 slot.
  %fp = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 7
  %idp = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 8
  %type = load i32, ptr %light, align 4
  %tri = load i32, ptr %fp, align 4
  %id = load i32, ptr %idp, align 4
  %area = icmp eq i32 %type, 3
  %mesh_ok = icmp eq i32 %id, 1
  %face_ok = icmp eq i32 %tri, %i
  %after = add nuw nsw i32 %i, 1
  %edge = lshr i32 %after, 1
  %side = uitofp i32 %edge to float
  %delta = fmul float %side, 0.125
  %width = fadd float %delta, 0.5
  %expected = fmul float %width, 0.375
  %actual = call float @pbrt_tri_area(ptr %mesh, i32 %i)
  %diff = fsub float %actual, %expected
  %err = call float @llvm.fabs.f32(float %diff)
  %close = fcmp olt float %err, f0x358637BD
  %binding = and i1 %mesh_ok, %face_ok
  %lit = and i1 %area, %close
  %match = and i1 %binding, %lit
  br i1 %match, label %continue, label %failed
continue:
  %last = icmp eq i32 %after, 8
  br i1 %last, label %pass, label %face
pass:
  ret i1 true
failed:
  ret i1 false
}

define internal i1 @emissive_curve() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i1 @read_scene(ptr %sc, ptr @emissive_curve_source, i32 -1)
  br i1 %parsed, label %check, label %cleanup
check:
  %valid = call i1 @curve_faces(ptr %sc)
  br label %cleanup
cleanup:
  %ok = phi i1 [ false, %entry ], [ %valid, %check ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %ok
}

@name_parallel_prototypes = private unnamed_addr constant [24 x i8] c"bvh/parallel_prototypes\00"
@name_parallel_curves = private unnamed_addr constant [20 x i8] c"bvh/parallel_curves\00"
declare i32 @pbrt_displace_mesh(ptr, ptr, ptr, i32, i32, float)
declare i32 @pbrt_tri_face_index(ptr, i32) nounwind

; A zigzag strip of n triangles has n+2 vertices and 2n+1 distinct edges.
; Each edge has length 1 or sqrt(65)/8, and each median is shorter than 1.
; A limit of 1 therefore gives four equal children per face and one vertex
; per edge. The 60001 shared and boundary edges outgrow the midpoint table.
define internal void @fill_strip(ptr captures(none) %p, ptr captures(none) %uv, ptr captures(none) %indices) nounwind memory(argmem: write) {
entry:
  %faces = getelementptr i32, ptr %indices, i64 90000
  br label %vertices
vertices:
  %i = phi i32 [ 0, %entry ], [ %next, %vertices ]
  %odd = trunc i32 %i to i1
  %f = uitofp i32 %i to float
  %x = fmul float %f, 0.5
  %y = select i1 %odd, float 0.875, float 0.0
  %a = insertvalue %struct.Vec2f poison, float %x, 0
  %b = insertvalue %struct.Vec2f %a, float %y, 1
  %c = insertvalue %struct.Vec3f zeroinitializer, float %x, 0
  %d = insertvalue %struct.Vec3f %c, float %y, 1
  %pp = getelementptr %struct.Vec3f, ptr %p, i32 %i
  %up = getelementptr %struct.Vec2f, ptr %uv, i32 %i
  store %struct.Vec3f %d, ptr %pp, align 4
  store %struct.Vec2f %b, ptr %up, align 4
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 30002
  br i1 %more, label %vertices, label %triangles
triangles:
  %j = phi i32 [ 0, %vertices ], [ %j1, %triangles ]
  %flip = trunc i32 %j to i1
  %j1 = add i32 %j, 1
  %j2 = add i32 %j, 2
  %v1 = select i1 %flip, i32 %j1, i32 %j2
  %v2 = select i1 %flip, i32 %j2, i32 %j1
  %id = add i32 %j, 100
  %t0 = getelementptr [3 x i32], ptr %indices, i32 %j, i32 0
  %t1 = getelementptr i32, ptr %t0, i64 1
  %t2 = getelementptr i32, ptr %t0, i64 2
  %fp = getelementptr i32, ptr %faces, i32 %j
  store i32 %j, ptr %t0, align 4
  store i32 %v1, ptr %t1, align 4
  store i32 %v2, ptr %t2, align 4
  store i32 %id, ptr %fp, align 4
  %again = icmp ult i32 %j1, 30000
  br i1 %again, label %triangles, label %done
done:
  ret void
}

define internal i1 @refined_strip(ptr %mesh) nounwind {
entry:
  %m = load %struct.PbrtTriMesh, ptr %mesh, align 8
  %nv = extractvalue %struct.PbrtTriMesh %m, 0
  %nt = extractvalue %struct.PbrtTriMesh %m, 1
  %p = extractvalue %struct.PbrtTriMesh %m, 2
  %n = extractvalue %struct.PbrtTriMesh %m, 3
  %uv = extractvalue %struct.PbrtTriMesh %m, 4
  %idx = extractvalue %struct.PbrtTriMesh %m, 5
  %order = extractvalue %struct.PbrtTriMesh %m, 11
  %vc = icmp eq i32 %nv, 90003
  %tc = icmp eq i32 %nt, 120000
  %normals = icmp ne ptr %n, null
  %mapped = icmp slt i32 %order, 0
  %counts = and i1 %vc, %tc
  %attrs = and i1 %normals, %mapped
  %ready = and i1 %counts, %attrs
  br i1 %ready, label %vertex, label %failed
vertex:
  %i = phi i32 [ 0, %entry ], [ %next, %advance ]
  %pp = getelementptr %struct.Vec3f, ptr %p, i32 %i
  %np = getelementptr %struct.Vec3f, ptr %n, i32 %i
  %up = getelementptr %struct.Vec2f, ptr %uv, i32 %i
  %position = load %struct.Vec3f, ptr %pp, align 4
  %normal = load %struct.Vec3f, ptr %np, align 4
  %st = load %struct.Vec2f, ptr %up, align 4
  %s = extractvalue %struct.Vec2f %st, 0
  %t = extractvalue %struct.Vec2f %st, 1
  %x = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 1.25 }, float %s, 0
  %expected = insertvalue %struct.Vec3f %x, float %t, 1
  %displaced = call i1 @near3(%struct.Vec3f %position, %struct.Vec3f %expected)
  %upward = call i1 @near3(%struct.Vec3f %normal, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %ok = and i1 %displaced, %upward
  br i1 %ok, label %advance, label %failed
advance:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %nv
  br i1 %more, label %vertex, label %triangle
triangle:
  %j = phi i32 [ 0, %advance ], [ %j1, %step ]
  %ip = getelementptr [3 x i32], ptr %idx, i32 %j
  %v = load <3 x i32>, ptr %ip, align 4
  %valid = icmp ult <3 x i32> %v, <i32 90003, i32 90003, i32 90003>
  %mask = bitcast <3 x i1> %valid to i3
  %bounded = icmp eq i3 %mask, -1
  br i1 %bounded, label %face, label %failed
face:
  %parent = lshr i32 %j, 2
  %target = add i32 %parent, 100
  %id = call i32 @pbrt_tri_face_index(ptr %mesh, i32 %j)
  %area = call float @pbrt_tri_area(ptr %mesh, i32 %j)
  %same = icmp eq i32 %id, %target
  %quarter = fcmp oeq float %area, 0.109375
  %child = and i1 %same, %quarter
  br i1 %child, label %step, label %failed
step:
  %j1 = add i32 %j, 1
  %again = icmp ult i32 %j1, %nt
  br i1 %again, label %triangle, label %done
done:
  ret i1 true
failed:
  ret i1 false
}

define internal i1 @displace_strip(i32 %workers) nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 16
  %xf = alloca %struct.Transform, align 32
  %tex = alloca %struct.PbrtTexture, align 16
  %p = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.Vec3f, ptr null, i64 30002) to i64))
  %uv = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr (%struct.Vec2f, ptr null, i64 30002) to i64))
  %idx = call ptr @lml_alloc_zero(i64 480000)
  %m0 = insertvalue %struct.PbrtTriMesh zeroinitializer, i32 30002, 0
  %m1 = insertvalue %struct.PbrtTriMesh %m0, i32 30000, 1
  %m2 = insertvalue %struct.PbrtTriMesh %m1, ptr %p, 2
  %m3 = insertvalue %struct.PbrtTriMesh %m2, ptr %uv, 4
  %m4 = insertvalue %struct.PbrtTriMesh %m3, ptr %idx, 5
  %m5 = insertvalue %struct.PbrtTriMesh %m4, i32 -1, 11
  store %struct.PbrtTriMesh %m5, ptr %mesh, align 16
  %have.p = icmp ne ptr %p, null
  %have.uv = icmp ne ptr %uv, null
  %have.i = icmp ne ptr %idx, null
  %verts = and i1 %have.p, %have.uv
  %ready = and i1 %verts, %have.i
  br i1 %ready, label %fill, label %free
fill:
  call void @fill_strip(ptr %p, ptr %uv, ptr %idx)
  call void @pbrt_xform_translate(%struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %xf)
  %constant = insertvalue %struct.PbrtTexture zeroinitializer, %struct.Vec3f { float 0.25, float 0.25, float 0.25 }, 2
  store %struct.PbrtTexture %constant, ptr %tex, align 16
  call void @lml_parallel_init(i32 %workers)
  ; A zero edge length skips refinement but still applies the transform.
  %rc = call i32 @pbrt_displace_mesh(ptr %mesh, ptr %xf, ptr %tex, i32 1, i32 0, float 0.0)
  %skipped = icmp ne i32 %rc, 0
  %counts = load <2 x i32>, ptr %mesh, align 8
  %matched = icmp eq <2 x i32> %counts, <i32 30002, i32 30000>
  %mask = bitcast <2 x i1> %matched to i2
  %same = icmp eq i2 %mask, -1
  %resume = and i1 %skipped, %same
  br i1 %resume, label %refine, label %cleanup
refine:
  %result = call i32 @pbrt_displace_mesh(ptr %mesh, ptr null, ptr %tex, i32 1, i32 0, float 1.0)
  %built = icmp ne i32 %result, 0
  br label %cleanup
cleanup:
  %complete = phi i1 [ false, %fill ], [ %built, %refine ]
  call void @lml_parallel_cleanup()
  br i1 %complete, label %check, label %free
check:
  %ok = call i1 @refined_strip(ptr %mesh)
  br label %free
free:
  %valid = phi i1 [ false, %entry ], [ false, %cleanup ], [ %ok, %check ]
  %out = load %struct.PbrtTriMesh, ptr %mesh, align 16
  %op = extractvalue %struct.PbrtTriMesh %out, 2
  %on = extractvalue %struct.PbrtTriMesh %out, 3
  %ou = extractvalue %struct.PbrtTriMesh %out, 4
  %oi = extractvalue %struct.PbrtTriMesh %out, 5
  call void @lml_free(ptr %op)
  call void @lml_free(ptr %on)
  call void @lml_free(ptr %ou)
  call void @lml_free(ptr %oi)
  ret i1 %valid
}

@name_strip_serial = private unnamed_addr constant [28 x i8] c"shape/displace_strip_serial\00"
@name_strip_parallel = private unnamed_addr constant [30 x i8] c"shape/displace_strip_parallel\00"
@index_parent = private unnamed_addr constant [39 x i8] c"WorldBegin\0AInclude \22index-child.pbrt\22\0A\00"
@index_child = private unnamed_addr constant [32 x i8] c"build/test_tmp/index-child.pbrt\00"

; Each included mesh starts with a valid face. Reject the entire directive
; on a bad complete face, but ignore a trailing partial face as v4 does.
define internal i1 @check_mesh_indices(ptr %source, i1 %triangles, i1 %expected) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %a = call i32 @test_write_scene(ptr @scene_path, ptr @index_parent)
  %b = call i32 @test_write_scene(ptr @index_child, ptr %source)
  %both = and i32 %a, %b
  %wrote = icmp ne i32 %both, 0
  br i1 %wrote, label %parse, label %done
parse:
  %rc = call i32 @pbrt_parse_scene_file(ptr @scene_path, ptr %sc)
  %parsed = icmp ne i32 %rc, 0
  %status = icmp eq i1 %parsed, %expected
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %cp = select i1 %triangles, ptr %mp, ptr %sp
  %count = load i32, ptr %cp, align 4
  %want = zext i1 %expected to i32
  %complete = icmp eq i32 %count, %want
  %ok = and i1 %status, %complete
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ %ok, %parse ]
  call void @pbrt_scene_free(ptr %sc)
  call i32 @lml_fs_remove(ptr @scene_path)
  call i32 @lml_fs_remove(ptr @index_child)
  ret i1 %pass
}

@trianglemesh_indices_tail = private unnamed_addr constant [108 x i8] c"# Included geometry\0A  Shape \22trianglemesh\22 \22point3 P\22 [0 0 2 2 0 2 0 2 2]\0A    \22integer indices\22 [0 1 2 -1]\0A\00"
@trianglemesh_indices_negative = private unnamed_addr constant [112 x i8] c"# Included geometry\0A  Shape \22trianglemesh\22 \22point3 P\22 [0 0 2 2 0 2 0 2 2]\0A    \22integer indices\22 [0 1 2 0 1 -1]\0A\00"
@trianglemesh_indices_past = private unnamed_addr constant [111 x i8] c"# Included geometry\0A  Shape \22trianglemesh\22 \22point3 P\22 [0 0 2 2 0 2 0 2 2]\0A    \22integer indices\22 [0 1 2 0 1 3]\0A\00"
@name_trianglemesh_indices = private unnamed_addr constant [28 x i8] c"parser/trianglemesh_indices\00"

define internal i1 @trianglemesh_indices() nounwind {
entry:
  %tail = call i1 @check_mesh_indices(ptr @trianglemesh_indices_tail, i1 true, i1 true)
  %negative = call i1 @check_mesh_indices(ptr @trianglemesh_indices_negative, i1 true, i1 false)
  %past = call i1 @check_mesh_indices(ptr @trianglemesh_indices_past, i1 true, i1 false)
  %bad = and i1 %negative, %past
  %all = and i1 %tail, %bad
  ret i1 %all
}

@bilinearmesh_indices_tail = private unnamed_addr constant [116 x i8] c"# Included geometry\0A  Shape \22bilinearmesh\22 \22point3 P\22 [0 0 2 2 0 2 0 2 2 2 2 2]\0A    \22integer indices\22 [0 1 2 3 -1]\0A\00"
@bilinearmesh_indices_negative = private unnamed_addr constant [122 x i8] c"# Included geometry\0A  Shape \22bilinearmesh\22 \22point3 P\22 [0 0 2 2 0 2 0 2 2 2 2 2]\0A    \22integer indices\22 [0 1 2 3 0 1 2 -1]\0A\00"
@bilinearmesh_indices_past = private unnamed_addr constant [121 x i8] c"# Included geometry\0A  Shape \22bilinearmesh\22 \22point3 P\22 [0 0 2 2 0 2 0 2 2 2 2 2]\0A    \22integer indices\22 [0 1 2 3 0 1 2 4]\0A\00"
@name_bilinearmesh_indices = private unnamed_addr constant [28 x i8] c"parser/bilinearmesh_indices\00"

define internal i1 @bilinearmesh_indices() nounwind {
entry:
  %tail = call i1 @check_mesh_indices(ptr @bilinearmesh_indices_tail, i1 false, i1 true)
  %negative = call i1 @check_mesh_indices(ptr @bilinearmesh_indices_negative, i1 false, i1 false)
  %past = call i1 @check_mesh_indices(ptr @bilinearmesh_indices_past, i1 false, i1 false)
  %bad = and i1 %negative, %past
  %all = and i1 %tail, %bad
  ret i1 %all
}

@name_fractional_emitter = private unnamed_addr constant [26 x i8] c"lights/fractional_emitter\00"
@fractional_source = private unnamed_addr constant [35 x i8] c"tests/data/fractional-emitter.pbrt\00"

; With area two and the receiver one unit along +Z, the position and
; incident PDFs are both 1/2. Masking does not renormalize either PDF.
define internal i1 @emitter_sample(ptr %light, ptr %meshes, %struct.Vec2f %u, %struct.Vec3f %point, i1 %accept) nounwind {
entry:
  %le = alloca %struct.LightLeSample, align 32
  %pp = alloca float, align 8
  %pd = alloca float, align 8
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %wi = insertvalue %struct.Vec3f zeroinitializer, float -1.0, 2
  %z = extractvalue %struct.Vec3f %point, 2
  %eye_z = fadd float %z, 1.0
  %eye = insertvalue %struct.Vec3f %point, float %eye_z, 2
  %li = call %struct.LightLiSample @pbrt_light_sample_li(ptr %light, ptr %meshes, %struct.Vec3f %eye, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, float 0.5, <4 x float> splat (float 550.0), i32 0)
  %emitted = call i32 @pbrt_light_sample_le(ptr %light, ptr %meshes, %struct.Vec2f %u, %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, <4 x float> splat (float 550.0), ptr %le)
  %incident = extractvalue %struct.LightLiSample %li, 5
  %want = zext i1 %accept to i32
  %ok_li = icmp eq i32 %incident, %want
  %ok_le = icmp eq i32 %emitted, %want
  %both = and i1 %ok_li, %ok_le
  br i1 %both, label %sampled, label %fail
sampled:
  br i1 %accept, label %check, label %pdf
check:
  %L = load float, ptr %le, align 8
  %bright = fcmp ogt float %L, 0.0
  %hitp = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 1
  %hit = load %struct.Vec3f, ptr %hitp, align 8
  %position = call i1 @near3(%struct.Vec3f %hit, %struct.Vec3f %point)
  %ppp = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 4
  %pdp = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 5
  %sample_pos = load float, ptr %ppp, align 4
  %sample_dir = load float, ptr %pdp, align 4
  %sample_li = extractvalue %struct.LightLiSample %li, 2
  %li_half = fcmp oeq float %sample_li, 0.5
  %pos_half = fcmp oeq float %sample_pos, 0.5
  %dir_err = fsub float %sample_dir, f0x3EA2F983
  %dir_abs = call float @llvm.fabs.f32(float %dir_err)
  %dir_ok = fcmp olt float %dir_abs, f0x358637BD
  %a = and i1 %bright, %position
  %b = and i1 %li_half, %pos_half
  %c = and i1 %a, %b
  %d = and i1 %c, %dir_ok
  br i1 %d, label %pdf, label %fail
pdf:
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %point, %struct.Vec3f %n, %struct.Vec3f %n, i32 1, ptr %pp, ptr %pd, %struct.Vec2f %u)
  %pos = load float, ptr %pp, align 8
  %dir = load float, ptr %pd, align 8
  %reverse = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f %eye, %struct.Vec3f %point, %struct.Vec3f %n, %struct.Vec3f %wi, i32 0, %struct.Vec2f %u)
  %half = fcmp oeq float %pos, 0.5
  %same = fcmp oeq float %reverse, 0.5
  %delta = fsub float %dir, f0x3EA2F983
  %abs = call float @llvm.fabs.f32(float %delta)
  %cosine = fcmp olt float %abs, f0x358637BD
  ; The back hemisphere still has zero density on a one-sided light.
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %point, %struct.Vec3f %n, %struct.Vec3f %wi, i32 1, ptr %pp, ptr %pd, %struct.Vec2f %u)
  %back_p = load float, ptr %pp, align 8
  %back_d = load float, ptr %pd, align 8
  %area = fcmp oeq float %back_p, 0.5
  %zero = fcmp oeq float %back_d, 0.0
  %back = and i1 %area, %zero
  %match = and i1 %half, %same
  %front = and i1 %match, %cosine
  %pass = and i1 %front, %back
  ret i1 %pass
fail:
  ret i1 false
}

; Put the triangle on z = +/-0. Ask for the unrounded position so that
; interval midpoint arithmetic cannot erase the sign of zero.
define internal i1 @signed_zero_mask(ptr %sc, ptr %light, ptr %meshes, i1 %negative) nounwind {
entry:
  %p = alloca %struct.Vec3f, align 8
  %n = alloca %struct.Vec3f, align 8
  %nv = load i32, ptr %meshes, align 4
  %three = icmp eq i32 %nv, 3
  %fp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 0, i32 8
  %flags = load i32, ptr %fp, align 4
  %tag = lshr i32 %flags, 1
  %index = sub i32 %tag, 1
  %cp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %count = load i32, ptr %cp, align 4
  %valid = icmp ult i32 %index, %count
  %ok = and i1 %valid, %three
  br i1 %ok, label %setup, label %fail
setup:
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %textures = load ptr, ptr %tp, align 8
  %value = getelementptr %struct.PbrtTexture, ptr %textures, i32 %index, i32 2
  %vp = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 0, i32 2
  %vertices = load ptr, ptr %vp, align 8
  %z = select i1 %negative, float -0.0, float 0.0
  %z0 = getelementptr %struct.Vec3f, ptr %vertices, i64 0, i32 2
  %z1 = getelementptr %struct.Vec3f, ptr %vertices, i64 1, i32 2
  %z2 = getelementptr %struct.Vec3f, ptr %vertices, i64 2, i32 2
  store float %z, ptr %z0, align 4
  store float %z, ptr %z1, align 4
  store float %z, ptr %z2, align 4
  ; v4 HashFloat at (3/8, 5/4, +/-0), before rounding to Float.
  %size = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %wide = icmp eq i64 %size, 8
  %low32 = select i1 %negative, i32 2429762146, i32 2423390154
  %low64 = select i1 %negative, i32 127178928, i32 258417533
  %low = select i1 %wide, i32 %low64, i32 %low32
  %raw = uitofp i32 %low to float
  %threshold = fmul float %raw, f0x2F800000
  %below = call float @lml_next_float_down(float %threshold)
  br label %sample
sample:
  %equal = phi i1 [ true, %setup ], [ false, %advance ]
  %a = select i1 %equal, float %threshold, float %below
  %red = insertvalue %struct.Vec3f poison, float %a, 0
  %green = insertvalue %struct.Vec3f %red, float %a, 1
  %rgb = insertvalue %struct.Vec3f %green, float %a, 2
  store %struct.Vec3f %rgb, ptr %value, align 4
  %density = call float @pbrt_sample_area_pdf(ptr %light, ptr %meshes, %struct.Vec2f { float 0.375, float 0.375 }, float 0.5, ptr %p, ptr %n, ptr null, ptr null)
  ; Equality is accepted. One ULP below is rejected.
  %expected = select i1 %equal, float 0.5, float 0.0
  %matched = fcmp oeq float %density, %expected
  br i1 %matched, label %advance, label %fail
advance:
  br i1 %equal, label %sample, label %pass
pass:
  ret i1 true
fail:
  ret i1 false
}

define internal i1 @fractional_emitter() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @pbrt_scene_init(ptr %sc)
  %rc = call i32 @pbrt_parse_scene_file(ptr @fractional_source, ptr %sc)
  %parsed = icmp ne i32 %rc, 0
  br i1 %parsed, label %build, label %done
build:
  %built = call i32 @pbrt_scene_finalize(ptr %sc)
  %ok = icmp ne i32 %built, 0
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %mc = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %lc = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %meshes = load ptr, ptr %mp, align 8
  %lights = load ptr, ptr %lp, align 8
  %nm = load i32, ptr %mc, align 4
  %nl = load i32, ptr %lc, align 4
  %m = icmp eq i32 %nm, 3
  %l = icmp eq i32 %nl, 3
  %both = and i1 %m, %l
  %ready = and i1 %ok, %both
  br i1 %ready, label %sample, label %done
sample:
  %i = phi i32 [ 0, %build ], [ %next, %advance ]
  %light = getelementptr %struct.PbrtLight, ptr %lights, i32 %i
  %height = add i32 %i, 2
  %z = sitofp i32 %height to float
  %a = insertvalue %struct.Vec3f { float 0.375, float 1.25, float 0.0 }, float %z, 2
  %b = insertvalue %struct.Vec3f { float 1.25, float 0.25, float 0.0 }, float %z, 2
  ; v4 accepts only the first point at alpha 1/2. Literal zero
  ; emits as a delta light, while a zero bilerp masks both points.
  %constant = icmp eq i32 %i, 1
  %first = icmp ne i32 %i, 2
  %delta = call i32 @pbrt_light_is_delta(ptr %light)
  %expected = zext i1 %constant to i32
  %type = icmp eq i32 %delta, %expected
  %one = call i1 @emitter_sample(ptr %light, ptr %meshes, %struct.Vec2f { float 0.375, float 0.375 }, %struct.Vec3f %a, i1 %first)
  %two = call i1 @emitter_sample(ptr %light, ptr %meshes, %struct.Vec2f { float 0.5, float 0.875 }, %struct.Vec3f %b, i1 %constant)
  %samples = and i1 %one, %two
  %all = and i1 %type, %samples
  br i1 %all, label %advance, label %done
advance:
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 3
  br i1 %more, label %sample, label %signed
signed:
  %positive = call i1 @signed_zero_mask(ptr %sc, ptr %lights, ptr %meshes, i1 false)
  %negative = call i1 @signed_zero_mask(ptr %sc, ptr %lights, ptr %meshes, i1 true)
  %valid = and i1 %positive, %negative
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ false, %build ], [ false, %sample ], [ %valid, %signed ]
  call void @pbrt_scene_free(ptr %sc)
  ret i1 %pass
}

@name_deep_bit_trail = private unnamed_addr constant [22 x i8] c"lights/deep_bit_trail\00"
@name_delta_lights = private unnamed_addr constant [25 x i8] c"integrators/delta_lights\00"
@name_delta_intervals = private unnamed_addr constant [28 x i8] c"integrators/delta_intervals\00"
@name_absolute_dot = private unnamed_addr constant [18 x i8] c"math/absolute_dot\00"
@name_fast_owen = private unnamed_addr constant [19 x i8] c"sampling/fast_owen\00"
@name_clamped_pairs = private unnamed_addr constant [23 x i8] c"spectrum/clamped_pairs\00"
@name_dense_bins = private unnamed_addr constant [20 x i8] c"spectrum/dense_bins\00"
@name_bump_maps = private unnamed_addr constant [19 x i8] c"material/bump_maps\00"
@name_diffuse_dispatch = private unnamed_addr constant [22 x i8] c"bsdf/diffuse_dispatch\00"
@name_thin_sheet = private unnamed_addr constant [16 x i8] c"bsdf/thin_sheet\00"
@name_transport_modes = private unnamed_addr constant [21 x i8] c"bsdf/transport_modes\00"
@name_spherical_differentials = private unnamed_addr constant [29 x i8] c"core/spherical_differentials\00"
@name_star_stop = private unnamed_addr constant [17 x i8] c"camera/star_stop\00"
@name_curve_instances = private unnamed_addr constant [29 x i8] c"intersection/curve_instances\00"
@name_compensated_environment = private unnamed_addr constant [31 x i8] c"lights/compensated_environment\00"
@name_convert_primaries = private unnamed_addr constant [21 x i8] c"io/convert_primaries\00"
@name_box_sensor_splats = private unnamed_addr constant [23 x i8] c"film/box_sensor_splats\00"
@name_instance_frame_round_trip = private unnamed_addr constant [39 x i8] c"intersection/instance_frame_round_trip\00"
@name_gzip_members = private unnamed_addr constant [20 x i8] c"parser/gzip_members\00"
@name_hair_absorption = private unnamed_addr constant [25 x i8] c"material/hair_absorption\00"
@name_neutral_albedo = private unnamed_addr constant [24 x i8] c"spectrum/neutral_albedo\00"
@name_bilerp_channels = private unnamed_addr constant [19 x i8] c"io/bilerp_channels\00"
@name_filmic_fit = private unnamed_addr constant [14 x i8] c"io/filmic_fit\00"
@name_dwa_dc = private unnamed_addr constant [10 x i8] c"io/dwa_dc\00"
@name_ply_attributes = private unnamed_addr constant [18 x i8] c"io/ply_attributes\00"
@name_layer_roulette = private unnamed_addr constant [27 x i8] c"integrators/layer_roulette\00"
@name_measured_normal = private unnamed_addr constant [25 x i8] c"material/measured_normal\00"
@name_minimum_partial = private unnamed_addr constant [23 x i8] c"camera/minimum_partial\00"
@name_minimum_mixed = private unnamed_addr constant [21 x i8] c"camera/minimum_mixed\00"
@name_minimum_blocked = private unnamed_addr constant [23 x i8] c"camera/minimum_blocked\00"
@name_minimum_regular = private unnamed_addr constant [23 x i8] c"camera/minimum_regular\00"
@name_clamp_and_stationary = private unnamed_addr constant [28 x i8] c"motion/clamp_and_stationary\00"
@name_no_pixel_jitter = private unnamed_addr constant [23 x i8] c"motion/no_pixel_jitter\00"
@name_arena_growth = private unnamed_addr constant [20 x i8] c"parser/arena_growth\00"
@name_emission_parameters = private unnamed_addr constant [27 x i8] c"parser/emission_parameters\00"
@name_projection = private unnamed_addr constant [16 x i8] c"math/projection\00"
@name_cpu_helpers = private unnamed_addr constant [17 x i8] c"math/cpu_helpers\00"
@name_ptex_rgb = private unnamed_addr constant [17 x i8] c"texture/ptex_rgb\00"
@name_render_coordinate_system = private unnamed_addr constant [30 x i8] c"core/render_coordinate_system\00"
@name_render_coordinate_declarations = private unnamed_addr constant [36 x i8] c"core/render_coordinate_declarations\00"
@name_option_precedence = private unnamed_addr constant [30 x i8] c"integrators/option_precedence\00"
@name_wide_color_output = private unnamed_addr constant [23 x i8] c"film/wide_color_output\00"
@name_measured_azimuth = private unnamed_addr constant [26 x i8] c"material/measured_azimuth\00"
@name_ordered_edges = private unnamed_addr constant [18 x i8] c"bvh/ordered_edges\00"
@name_coincident_edges = private unnamed_addr constant [21 x i8] c"bvh/coincident_edges\00"
@name_emissive_curve = private unnamed_addr constant [22 x i8] c"lights/emissive_curve\00"

define dso_local void @test_conformance() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  %parallel_prototypes = call i1 @parallel_prototypes()
  %parallel_prototypes.ok = zext i1 %parallel_prototypes to i32
  call void @lml_test_record(ptr @name_parallel_prototypes, i32 %parallel_prototypes.ok)
  %parallel_curves = call i1 @parallel_curves()
  %parallel_curves.ok = zext i1 %parallel_curves to i32
  call void @lml_test_record(ptr @name_parallel_curves, i32 %parallel_curves.ok)
  %strip_serial = call i1 @displace_strip(i32 1)
  %strip_serial.ok = zext i1 %strip_serial to i32
  call void @lml_test_record(ptr @name_strip_serial, i32 %strip_serial.ok)
  %strip_parallel = call i1 @displace_strip(i32 2)
  %strip_parallel.ok = zext i1 %strip_parallel to i32
  call void @lml_test_record(ptr @name_strip_parallel, i32 %strip_parallel.ok)
  %deep_bit_trail = call i1 @deep_light_tree()
  %deep_bit_trail.ok = zext i1 %deep_bit_trail to i32
  call void @lml_test_record(ptr @name_deep_bit_trail, i32 %deep_bit_trail.ok)
  %delta_lights = call i1 @delta_lights()
  %delta_lights.ok = zext i1 %delta_lights to i32
  call void @lml_test_record(ptr @name_delta_lights, i32 %delta_lights.ok)
  %delta_intervals = call i1 @delta_intervals()
  %delta_intervals.ok = zext i1 %delta_intervals to i32
  call void @lml_test_record(ptr @name_delta_intervals, i32 %delta_intervals.ok)
  %absolute_dot = call i1 @absolute_dot()
  %absolute_dot.ok = zext i1 %absolute_dot to i32
  call void @lml_test_record(ptr @name_absolute_dot, i32 %absolute_dot.ok)
  %fast_owen = call i1 @fast_owen()
  %fast_owen.ok = zext i1 %fast_owen to i32
  call void @lml_test_record(ptr @name_fast_owen, i32 %fast_owen.ok)
  %clamped_pairs = call i1 @clamped_pairs()
  %clamped_pairs.ok = zext i1 %clamped_pairs to i32
  call void @lml_test_record(ptr @name_clamped_pairs, i32 %clamped_pairs.ok)
  %dense_bins = call i1 @dense_bins()
  %dense_bins.ok = zext i1 %dense_bins to i32
  call void @lml_test_record(ptr @name_dense_bins, i32 %dense_bins.ok)
  %bump_maps = call i1 @bump_maps()
  %bump_maps.ok = zext i1 %bump_maps to i32
  call void @lml_test_record(ptr @name_bump_maps, i32 %bump_maps.ok)
  %diffuse_dispatch = call i1 @diffuse_dispatch()
  %diffuse_dispatch.ok = zext i1 %diffuse_dispatch to i32
  call void @lml_test_record(ptr @name_diffuse_dispatch, i32 %diffuse_dispatch.ok)
  %thin_sheet = call i1 @thin_sheet()
  %thin_sheet.ok = zext i1 %thin_sheet to i32
  call void @lml_test_record(ptr @name_thin_sheet, i32 %thin_sheet.ok)
  %transport_modes = call i1 @transport_modes()
  %transport_modes.ok = zext i1 %transport_modes to i32
  call void @lml_test_record(ptr @name_transport_modes, i32 %transport_modes.ok)
  %spherical_differentials = call i1 @spherical_differentials()
  %spherical_differentials.ok = zext i1 %spherical_differentials to i32
  call void @lml_test_record(ptr @name_spherical_differentials, i32 %spherical_differentials.ok)
  %star_stop = call i1 @star_stop()
  %star_stop.ok = zext i1 %star_stop to i32
  call void @lml_test_record(ptr @name_star_stop, i32 %star_stop.ok)
  %curve_instances = call i1 @curve_instances()
  %curve_instances.ok = zext i1 %curve_instances to i32
  call void @lml_test_record(ptr @name_curve_instances, i32 %curve_instances.ok)
  %compensated_environment = call i1 @compensated_environment()
  %compensated_environment.ok = zext i1 %compensated_environment to i32
  call void @lml_test_record(ptr @name_compensated_environment, i32 %compensated_environment.ok)
  %convert_primaries = call i1 @convert_primaries()
  %convert_primaries.ok = zext i1 %convert_primaries to i32
  call void @lml_test_record(ptr @name_convert_primaries, i32 %convert_primaries.ok)
  %box_sensor_splats = call i1 @box_sensor_splats()
  %box_sensor_splats.ok = zext i1 %box_sensor_splats to i32
  call void @lml_test_record(ptr @name_box_sensor_splats, i32 %box_sensor_splats.ok)
  %instance_frame_round_trip = call i1 @instance_frame_round_trip()
  %instance_frame_round_trip.ok = zext i1 %instance_frame_round_trip to i32
  call void @lml_test_record(ptr @name_instance_frame_round_trip, i32 %instance_frame_round_trip.ok)
  %gzip_members = call i1 @gzip_members()
  %gzip_members.ok = zext i1 %gzip_members to i32
  call void @lml_test_record(ptr @name_gzip_members, i32 %gzip_members.ok)
  %hair_absorption = call i1 @hair_absorption()
  %hair_absorption.ok = zext i1 %hair_absorption to i32
  call void @lml_test_record(ptr @name_hair_absorption, i32 %hair_absorption.ok)
  %neutral_albedo = call i1 @neutral_albedo()
  %neutral_albedo.ok = zext i1 %neutral_albedo to i32
  call void @lml_test_record(ptr @name_neutral_albedo, i32 %neutral_albedo.ok)
  %bilerp_channels = call i1 @bilerp_channels()
  %bilerp_channels.ok = zext i1 %bilerp_channels to i32
  call void @lml_test_record(ptr @name_bilerp_channels, i32 %bilerp_channels.ok)
  %filmic_fit = call i1 @filmic_fit()
  %filmic_fit.ok = zext i1 %filmic_fit to i32
  call void @lml_test_record(ptr @name_filmic_fit, i32 %filmic_fit.ok)
  %dwa_dc = call i1 @dwa_dc()
  %dwa_dc.ok = zext i1 %dwa_dc to i32
  call void @lml_test_record(ptr @name_dwa_dc, i32 %dwa_dc.ok)
  %ply_attributes = call i1 @ply_attributes()
  %ply_attributes.ok = zext i1 %ply_attributes to i32
  call void @lml_test_record(ptr @name_ply_attributes, i32 %ply_attributes.ok)
  %layer_roulette = call i1 @layer_roulette()
  %layer_roulette.ok = zext i1 %layer_roulette to i32
  call void @lml_test_record(ptr @name_layer_roulette, i32 %layer_roulette.ok)
  %measured_normal = call i1 @measured_normal()
  %measured_normal.ok = zext i1 %measured_normal to i32
  call void @lml_test_record(ptr @name_measured_normal, i32 %measured_normal.ok)
  %minimum_partial = call i1 @minimum_diagonal(ptr @minimum_partial_input, float 1.0, float 1.0, i32 16, i32 0)
  %minimum_partial.ok = zext i1 %minimum_partial to i32
  call void @lml_test_record(ptr @name_minimum_partial, i32 %minimum_partial.ok)
  %minimum_mixed = call i1 @minimum_diagonal(ptr @minimum_mixed_input, float 16.0, float 16.0, i32 16, i32 15)
  %minimum_mixed.ok = zext i1 %minimum_mixed to i32
  call void @lml_test_record(ptr @name_minimum_mixed, i32 %minimum_mixed.ok)
  %minimum_blocked = call i1 @minimum_diagonal(ptr @minimum_blocked_input, float 1.0, float 128.0, i32 0, i32 0)
  %minimum_blocked.ok = zext i1 %minimum_blocked to i32
  call void @lml_test_record(ptr @name_minimum_blocked, i32 %minimum_blocked.ok)
  %minimum_regular = call i1 @minimum_diagonal(ptr @minimum_regular_input, float 80.0, float 40.0, i32 512, i32 512)
  %minimum_regular.ok = zext i1 %minimum_regular to i32
  call void @lml_test_record(ptr @name_minimum_regular, i32 %minimum_regular.ok)
  %clamp_and_stationary = call i1 @clamp_and_stationary()
  %clamp_and_stationary.ok = zext i1 %clamp_and_stationary to i32
  call void @lml_test_record(ptr @name_clamp_and_stationary, i32 %clamp_and_stationary.ok)
  %no_pixel_jitter = call i1 @no_pixel_jitter()
  %no_pixel_jitter.ok = zext i1 %no_pixel_jitter to i32
  call void @lml_test_record(ptr @name_no_pixel_jitter, i32 %no_pixel_jitter.ok)
  %arena_growth = call i1 @arena_growth()
  %arena_growth.ok = zext i1 %arena_growth to i32
  call void @lml_test_record(ptr @name_arena_growth, i32 %arena_growth.ok)
  %emission_parameters = call i1 @emission_parameters()
  %emission_parameters.ok = zext i1 %emission_parameters to i32
  call void @lml_test_record(ptr @name_emission_parameters, i32 %emission_parameters.ok)
  %projection = call i1 @projection()
  %projection.ok = zext i1 %projection to i32
  call void @lml_test_record(ptr @name_projection, i32 %projection.ok)
  %cpu_helpers = call i1 @cpu_helpers()
  %cpu_helpers.ok = zext i1 %cpu_helpers to i32
  call void @lml_test_record(ptr @name_cpu_helpers, i32 %cpu_helpers.ok)
  %ptex_rgb = call i1 @ptex_rgb()
  %ptex_rgb.ok = zext i1 %ptex_rgb to i32
  call void @lml_test_record(ptr @name_ptex_rgb, i32 %ptex_rgb.ok)
  %render_coordinate_system = call i1 @render_spaces()
  %render_coordinate_system.ok = zext i1 %render_coordinate_system to i32
  call void @lml_test_record(ptr @name_render_coordinate_system, i32 %render_coordinate_system.ok)
  %render_coordinate_declarations = call i1 @declarations()
  %render_coordinate_declarations.ok = zext i1 %render_coordinate_declarations to i32
  call void @lml_test_record(ptr @name_render_coordinate_declarations, i32 %render_coordinate_declarations.ok)
  %option_precedence = call i1 @option_precedence()
  %option_precedence.ok = zext i1 %option_precedence to i32
  call void @lml_test_record(ptr @name_option_precedence, i32 %option_precedence.ok)
  %wide_color_output = call i1 @wide_color_output()
  %wide_color_output.ok = zext i1 %wide_color_output to i32
  call void @lml_test_record(ptr @name_wide_color_output, i32 %wide_color_output.ok)
  %measured_azimuth = call i1 @measured_azimuth()
  %measured_azimuth.ok = zext i1 %measured_azimuth to i32
  call void @lml_test_record(ptr @name_measured_azimuth, i32 %measured_azimuth.ok)
  %ordered_edges = call i1 @ordered_edges(i1 false)
  %ordered_edges.ok = zext i1 %ordered_edges to i32
  call void @lml_test_record(ptr @name_ordered_edges, i32 %ordered_edges.ok)
  %coincident_edges = call i1 @ordered_edges(i1 true)
  %coincident_edges.ok = zext i1 %coincident_edges to i32
  call void @lml_test_record(ptr @name_coincident_edges, i32 %coincident_edges.ok)
  %trianglemesh_indices = call i1 @trianglemesh_indices()
  %trianglemesh_indices.ok = zext i1 %trianglemesh_indices to i32
  call void @lml_test_record(ptr @name_trianglemesh_indices, i32 %trianglemesh_indices.ok)
  %bilinearmesh_indices = call i1 @bilinearmesh_indices()
  %bilinearmesh_indices.ok = zext i1 %bilinearmesh_indices to i32
  call void @lml_test_record(ptr @name_bilinearmesh_indices, i32 %bilinearmesh_indices.ok)
  %fractional_emitter = call i1 @fractional_emitter()
  %fractional_emitter.ok = zext i1 %fractional_emitter to i32
  call void @lml_test_record(ptr @name_fractional_emitter, i32 %fractional_emitter.ok)
  %emissive_curve = call i1 @emissive_curve()
  %emissive_curve.ok = zext i1 %emissive_curve to i32
  call void @lml_test_record(ptr @name_emissive_curve, i32 %emissive_curve.ok)
  ret void
}
