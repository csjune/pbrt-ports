; tests/test_core.ll -- Phase 4 unit & integration tests:
;   Triangle watertight + y=0 zero self-intersection, SAH BVH, 6 BSDFs
;   (incl. exact LayeredBxDF CoatedDiffuse/CoatedConductor), ZSobol base-4
;   permutation & all 7 samplers, Cameras/Filters/RGBFilm, Lights/LightBVH,
;   .pbrt parser & end-to-end PathIntegrator render.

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
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
%struct.PbrtProto = type {
  ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, %struct.PbrtBVH, ptr, i32, ptr, i32, i32
}
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.BVHPrimRef = type { i32, i32 }
%struct.MBVH8Node = type {
  [3 x float],
  i32,
  [3 x float],
  i32,
  [2 x <8 x i8>],
  [2 x <8 x i8>],
  [2 x <8 x i8>],
  [8 x i32],
  [8 x i16]
}
%struct.MBVH8Pack = type {
  ptr, ptr, i32, i32,
  ptr, ptr, ptr, ptr,
  ptr, i32, ptr,
  ptr, ptr, i32,
  ptr, ptr, ptr, ptr, i32,
  ptr, ptr, i32, i32
}
%struct.ImageCoordinates = type { float, float, float, float, float, float }
declare %struct.ImageCoordinates @pbrt_image_coordinates(ptr captures(none), %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs) nounwind memory(read)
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
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.PbrtEmission = type { ptr, float, float, float, [471 x float] }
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
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtLex = type { ptr, i64, i64, i32, i32, ptr, i32, i32 }
%struct.PbrtParamList = type { ptr, i32, i32 }
%struct.PbrtPlArena = type { ptr, i64, i64, ptr, i32, i32 }

declare void @lml_test_record(ptr, i32)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)
declare void @pbrt_colorspace_init_builtins()
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare float @pbrt_spec_avg(<4 x float>)

declare %struct.Ray @pbrt_spawn_ray_to_interaction(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)
declare %struct.Ray @pbrt_spawn_ray_to_point(ptr, %struct.Vec3f)
declare i32 @pbrt_tri_intersect(ptr, i32, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_tri_intersect_p(ptr, i32, %struct.Vec3f, %struct.Vec3f, float)
declare i32 @pbrt_bvh_build(ptr, ptr, i32)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_bvh_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
declare void @pbrt_bvh_free(ptr)

declare <4 x float> @pbrt_bsdf_f(ptr, i32, ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_bsdf_pdf(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
declare %struct.BSDFSample @pbrt_bsdf_sample(ptr, i32, ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>)
declare void @pbrt_material_bake(ptr, ptr, i32)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare void @pbrt_bsdf_prepared_set_wo(ptr captures(none), %struct.Vec3f, %struct.Vec3f) nounwind memory(argmem: readwrite)
declare float @pbrt_tr_roughness_to_alpha(float)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare float @pbrt_bsdf_prepared_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_2d(ptr)

declare void @pbrt_filter_init_default(ptr)
declare %struct.Vec2f @pbrt_filter_sample(ptr, %struct.Vec2f, ptr)
declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare void @pbrt_film_free(ptr)
declare void @pbrt_film_add_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare i32 @pbrt_film_lookup_sensor_id(ptr)
declare void @pbrt_xform_identity(ptr)
declare void @pbrt_camera_init(ptr, i32, ptr, float, i32, i32, float, float, float, float, i32, i32, float, float, float, float)
declare %struct.Ray @pbrt_camera_generate_ray(ptr, %struct.Vec2f, %struct.Vec2f, float)
declare float @pbrt_camera_diff_scale(i32)
declare void @pbrt_camera_find_min_diffs(ptr, ptr)
declare void @pbrt_camera_ray_diffs(ptr, %struct.Vec2f, %struct.Vec2f, float, float, %struct.Vec3f, %struct.Vec3f, ptr)
declare { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(read, argmem: readwrite)
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare i1 @pbrt_specular_ray_diffs(ptr, ptr, <4 x float>, %struct.Vec3f, i32, float) memory(argmem: readwrite)
declare <4 x float> @pbrt_si_uv_diffs_from_dp(ptr, %struct.Vec3f, %struct.Vec3f)
declare %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr, ptr, float, ptr, float)
declare i32 @pbrt_resolve_mix_material(ptr, i32, i32, ptr, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)

declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare i32 @lml_str_len(ptr)
declare i32 @lml_fs_remove(ptr)
declare void @pbrt_lex_init(ptr, ptr, i64)
declare void @pbrt_lex_free(ptr)
declare void @pbrt_pl_arena_init(ptr)
declare void @pbrt_pl_arena_free(ptr)
declare void @pbrt_pl_parse_arena(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_ints(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_floats(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_str(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_tex_name(ptr, ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare void @pbrt_scene_compact_meshes(ptr)
declare ptr @pbrt_scene_find_proto(ptr, ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_scene_finalize(ptr)
declare float @pbrt_render_path_film(ptr)
declare void @pbrt_light_preprocess(ptr, ptr, %struct.Bounds3f)
declare void @pbrt_light_free(ptr)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr)
declare void @pbrt_light_sampler_free(ptr)
declare { i32, float } @pbrt_light_sampler_sample_remapped(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_light_sampler_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)
declare float @pbrt_sobol_sample(i64, i32, i32, i32)
declare i64 @lml_hash_u64(i64, i64)

@g_c_name = internal global ptr null, align 8
@g_c_ok = internal global i32 1, align 4

@n_c1 = private unnamed_addr constant [30 x i8] c"core/tri_intersect_zero_plane\00", align 1
@n_c2 = private unnamed_addr constant [28 x i8] c"core/bvh_build_and_traverse\00", align 1
@n_c3 = private unnamed_addr constant [22 x i8] c"core/bsdf_6_materials\00", align 1
@n_c4 = private unnamed_addr constant [28 x i8] c"core/samplers_zsobol_decorr\00", align 1
@n_c5 = private unnamed_addr constant [23 x i8] c"core/film_filter_splat\00", align 1
@n_c6 = private unnamed_addr constant [29 x i8] c"core/parser_and_path_e2e_8x8\00", align 1
@n_c7 = private unnamed_addr constant [24 x i8] c"core/reg_deep_bvh_stack\00", align 1
@n_c8 = private unnamed_addr constant [26 x i8] c"core/reg_lightbvh_depth32\00", align 1
@n_c9 = private unnamed_addr constant [23 x i8] c"core/reg_coated_thick0\00", align 1
@n_c10 = private unnamed_addr constant [30 x i8] c"core/reg_stratified_2d_spread\00", align 1
@n_c11 = private unnamed_addr constant [30 x i8] c"core/reg_accuracy_parity_2026\00", align 1
@n_c12 = private unnamed_addr constant [27 x i8] c"core/reg_parser_556_robust\00", align 1
@n_c13 = private unnamed_addr constant [28 x i8] c"core/sobol_sampler_simd8_ok\00", align 1
@n_c14 = private unnamed_addr constant [28 x i8] c"core/prepared_bsdf_bitexact\00", align 1
@n_c15 = private unnamed_addr constant [32 x i8] c"core/lightbvh_full_importance_1\00", align 1
@n_c_mbvh8_slab = private unnamed_addr constant [29 x i8] c"core/mbvh8_slab_cancellation\00", align 1
@s_nikon_d850 = private unnamed_addr constant [11 x i8] c"nikon_d850\00", align 1
@s_cie1931 = private unnamed_addr constant [8 x i8] c"cie1931\00", align 1
@p_556_empty = private unnamed_addr constant [40 x i8] c"build/test_tmp/test_pbrt_556_empty.pbrt\00", align 1
@p_556_cyc_a = private unnamed_addr constant [40 x i8] c"build/test_tmp/test_pbrt_556_cyc_a.pbrt\00", align 1
@p_556_cyc_b = private unnamed_addr constant [40 x i8] c"build/test_tmp/test_pbrt_556_cyc_b.pbrt\00", align 1
@p_556_cyc_c = private unnamed_addr constant [40 x i8] c"build/test_tmp/test_pbrt_556_cyc_c.pbrt\00", align 1
@s_556_empty = private unnamed_addr constant [1 x i8] c"\00", align 1
@s_556_cyc_a = private unnamed_addr constant [36 x i8] c"Include \22test_pbrt_556_cyc_a.pbrt\22\0A\00", align 1
@s_556_cyc_b = private unnamed_addr constant [38 x i8] c"Include \22./test_pbrt_556_cyc_c.pbrt\22\0A\00", align 1
@s_556_cyc_c = private unnamed_addr constant [48 x i8] c"Include \22../test_tmp/test_pbrt_556_cyc_b.pbrt\22\0A\00", align 1
@s_556_leaf = private unnamed_addr constant [8 x i8] c"# leaf\0A\00", align 1
@s_556_chain = private unnamed_addr constant [38 x i8] c"Include \22./test_pbrt_556_cyc_a.pbrt\22\0A\00", align 1
@s_556_pl = private unnamed_addr constant [255 x i8] c"\22integer vals\22 [ -2147483648 2147483647 0 -1 ] \22integer bad_i\22 [ + - 2147483648 -2147483649 ] \22float fvals\22 [ 10000000000 ] \22bool b_ok\22 [ true false ] \22bool b_bad\22 [ 123 \22nope\22 ] \22bool b_sbad\22 123 \22integer i_sbad\22 -2147483649 \22integer i_smin\22 -2147483648\00", align 1
@k_556_vals = private unnamed_addr constant [5 x i8] c"vals\00", align 1
@k_556_bad_i = private unnamed_addr constant [6 x i8] c"bad_i\00", align 1
@k_556_fvals = private unnamed_addr constant [6 x i8] c"fvals\00", align 1
@k_556_b_ok = private unnamed_addr constant [5 x i8] c"b_ok\00", align 1
@k_556_b_bad = private unnamed_addr constant [6 x i8] c"b_bad\00", align 1
@k_556_b_sbad = private unnamed_addr constant [7 x i8] c"b_sbad\00", align 1
@k_556_i_sbad = private unnamed_addr constant [7 x i8] c"i_sbad\00", align 1
@k_556_i_smin = private unnamed_addr constant [7 x i8] c"i_smin\00", align 1
@s_dup_pl = private unnamed_addr constant [353 x i8] c"\22integer dup_a\22 [ 64 ] \22integer dup_a\22 [ 128 ] \22integer dup_b\22 [ 128 ] \22integer dup_b\22 [ 64 ] \22float dup_f\22 [ 1.25 ] \22float dup_f\22 [ 3.5 ] \22string dup_s\22 \22first\22 \22string dup_s\22 \22second\22 \22rgb dup_c\22 [ 0.1 0.2 0.3 ] \22rgb dup_c\22 [ 0.4 0.5 0.6 ] \22rgb dup_t\22 [ 0.2 0.2 0.2 ] \22texture dup_t\22 \22tex_last\22 \22texture dup_u\22 \22tex_first\22 \22rgb dup_u\22 [ 0.7 0.8 0.9 ]\00", align 1
@k_dup_a = private unnamed_addr constant [6 x i8] c"dup_a\00", align 1
@k_dup_b = private unnamed_addr constant [6 x i8] c"dup_b\00", align 1
@k_dup_f = private unnamed_addr constant [6 x i8] c"dup_f\00", align 1
@k_dup_s = private unnamed_addr constant [6 x i8] c"dup_s\00", align 1
@k_dup_c = private unnamed_addr constant [6 x i8] c"dup_c\00", align 1
@k_dup_t = private unnamed_addr constant [6 x i8] c"dup_t\00", align 1
@k_dup_u = private unnamed_addr constant [6 x i8] c"dup_u\00", align 1
@k_dup_second = private unnamed_addr constant [7 x i8] c"second\00", align 1
@k_dup_tex_last = private unnamed_addr constant [9 x i8] c"tex_last\00", align 1
@k_dup_fallback = private unnamed_addr constant [9 x i8] c"fallback\00", align 1

@k_mini_path = private unnamed_addr constant [35 x i8] c"build/test_tmp/test_pbrt_mini.pbrt\00", align 1
@k_mini_scene = private unnamed_addr constant [512 x i8] c"LookAt 0 1 3  0 1 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22zsobol\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 4 \22string lightsampler\22 \22bvh\22\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 2.5 1.5 ] \22rgb I\22 [ 12 12 12 ]\0ALightSource \22infinite\22 \22rgb L\22 [ 0.2 0.2 0.2 ]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.5 0.3 ]\0AShape \22trianglemesh\22 \22point3 P\22 [ -2 0 -2 2 0 -2 2 3 -2 -2 3 -2 ] \22integer indices\22 [ 0 1 2 0 2 3 ]\0A\00", align 1

; Write a NUL-terminated scene fixture without its terminator.
define i32 @test_write_scene(ptr %file, ptr %text) nounwind {
entry:
  %n = call i32 @lml_str_len(ptr %text)
  %len = zext i32 %n to i64
  %written = call i32 @pbrt_write_entire_file(ptr %file, ptr %text, i64 %len)
  ret i32 %written
}

define internal void @c_begin(ptr %name) nounwind {
entry:
  store ptr %name, ptr @g_c_name, align 8
  store i32 1, ptr @g_c_ok, align 4
  ret void
}

define internal void @c_check(i1 %cond) nounwind {
entry:
  br i1 %cond, label %ok, label %fail
fail:
  store i32 0, ptr @g_c_ok, align 4
  br label %ok
ok:
  ret void
}

define internal void @c_end() nounwind {
entry:
  %n = load ptr, ptr @g_c_name, align 8
  %ok = load i32, ptr @g_c_ok, align 4
  call void @lml_test_record(ptr %n, i32 %ok)
  ret void
}

@n_tangents = private constant [31 x i8] c"core/triangle_shading_tangents\00"
@tangent_normals = private constant [3 x %struct.Vec3f] [
  %struct.Vec3f { float 0.0, float 0.0, float 1.0 },
  %struct.Vec3f { float 0.0, float 0.0, float 1.0 },
  %struct.Vec3f { float 0.0, float 0.0, float 1.0 }
]

define internal void @check_triangle_tangents(float %width, float %z, float %expected) nounwind {
entry:
  %points = alloca [3 x %struct.Vec3f], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  %p1 = getelementptr %struct.Vec3f, ptr %points, i64 1
  %p2 = getelementptr %struct.Vec3f, ptr %points, i64 2
  %a = insertvalue %struct.Vec3f zeroinitializer, float %width, 0
  %b = insertvalue %struct.Vec3f %a, float %z, 2
  store %struct.Vec3f zeroinitializer, ptr %points, align 4
  store %struct.Vec3f %b, ptr %p1, align 4
  store %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, ptr %p2, align 4
  %m0 = insertvalue %struct.PbrtTriMesh { i32 3, i32 1, ptr null, ptr @tangent_normals, ptr null, ptr @triangle_light_idx, i32 0, i32 0, i32 0, i32 -1, i32 -1, i32 0 }, ptr %points, 2
  store %struct.PbrtTriMesh %m0, ptr %mesh, align 16
  call void @pbrt_tri_fill_si(ptr %mesh, i32 0, i32 0, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, float 1.0, float 0.5, float 0.25, float 0.25, ptr %si)
  %geo = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %du = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17, i32 0
  %dv = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 18, i32 1
  %geometry = load %struct.Vec3f, ptr %geo, align 4
  %ss = load float, ptr %du, align 4
  %ts = load float, ptr %dv, align 4
  call void @chk_vec3_eq(%struct.Vec3f %geometry, %struct.Vec3f %b)
  call void @chk_f32_eq(float %ss, float %expected)
  call void @chk_f32_eq(float %ts, float %expected)
  ret void
}

; v4 Triangle::InteractionFromIntersection, including squared lengths
; that overflow or underflow and the 1e16f boundary in double precision.
define internal void @test_triangle_shading_tangents() nounwind {
entry:
  call void @c_begin(ptr @n_tangents)
  %boundary = fadd float 100000000.0, 1.0
  call void @check_triangle_tangents(float 7.0, float f0x0D800000, float 7.0)
  call void @check_triangle_tangents(float f0x0D800000, float 0.0, float 1.0)
  call void @check_triangle_tangents(float %boundary, float 0.0, float %boundary)
  call void @check_triangle_tangents(float 100002128.0, float 0.0, float f0x3F8000B3)
  call void @check_triangle_tangents(float f0x71800000, float 0.0, float f0x499ABE15)
  call void @c_end()
  ret void
}

; Test 1: Watertight triangle + y=0 zero-plane grazing shadow ray non-self-intersection
define internal void @test_tri_zero_plane() nounwind {
entry:
  %P = alloca [12 x float], align 16
  %idx = alloca [6 x i32], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %stmax = alloca float, align 4

  call void @c_begin(ptr @n_c1)
  store %struct.PbrtTriMesh zeroinitializer, ptr %mesh, align 8
  ; v4 Dot(w,n) is negative even though the plain dot rounds to 0 or
  ; positive. OffsetRayOrigin and GetMedium must agree in both directions.
  ; Point3fi(0, 2^-10).Error() is the next float above 2^-10.
  %gs0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f { float f0x3A800001, float f0x3A800001, float f0x3A800001 }, 1
  %gs1 = insertvalue %struct.SurfaceInteraction %gs0, %struct.Vec3f { float f0xBF014AA1, float f0xBEF6EFF8, float f0x3F373C40 }, 3
  %gs2 = insertvalue %struct.SurfaceInteraction %gs1, i32 12, 13
  %gs3 = insertvalue %struct.SurfaceInteraction %gs2, i32 17, 14
  store %struct.SurfaceInteraction %gs3, ptr %si, align 4
  %inRay = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f { float f0xBF3CDF75, float f0xBE41A4A6, float f0xBF25E3CB })
  %outRay = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f { float f0x3F3CDF75, float f0x3E41A4A6, float f0x3F25E3CB })
  %inPt = extractvalue %struct.Ray %inRay, 0
  %outPt = extractvalue %struct.Ray %outRay, 0
  call void @chk_vec3_eq(%struct.Vec3f %inPt, %struct.Vec3f { float f0x3A5C328A, float f0x3A5247CF, float f0xBA9C08E8 })
  call void @chk_vec3_eq(%struct.Vec3f %outPt, %struct.Vec3f { float f0xBA5C328A, float f0xBA5247CF, float f0x3A9C08E8 })
  %gi = extractvalue %struct.Ray %inRay, 3
  %go = extractvalue %struct.Ray %outRay, 3
  %gi_ok = icmp eq i32 %gi, 12
  %go_ok = icmp eq i32 %go, 17
  call void @c_check(i1 %gi_ok)
  call void @c_check(i1 %go_ok)

  ; Floor quad at exact y = 0: (-2,0,-2), (2,0,-2), (2,0,2), (-2,0,2)
  %p0 = getelementptr [12 x float], ptr %P, i64 0, i64 0
  %p1 = getelementptr [12 x float], ptr %P, i64 0, i64 1
  %p2 = getelementptr [12 x float], ptr %P, i64 0, i64 2
  %p3 = getelementptr [12 x float], ptr %P, i64 0, i64 3
  %p4 = getelementptr [12 x float], ptr %P, i64 0, i64 4
  %p5 = getelementptr [12 x float], ptr %P, i64 0, i64 5
  %p6 = getelementptr [12 x float], ptr %P, i64 0, i64 6
  %p7 = getelementptr [12 x float], ptr %P, i64 0, i64 7
  %p8 = getelementptr [12 x float], ptr %P, i64 0, i64 8
  %p9 = getelementptr [12 x float], ptr %P, i64 0, i64 9
  %p10 = getelementptr [12 x float], ptr %P, i64 0, i64 10
  %p11 = getelementptr [12 x float], ptr %P, i64 0, i64 11
  store float -2.0, ptr %p0, align 4
  store float 0.0, ptr %p1, align 4
  store float -2.0, ptr %p2, align 4
  store float 2.0, ptr %p3, align 4
  store float 0.0, ptr %p4, align 4
  store float -2.0, ptr %p5, align 4
  store float 2.0, ptr %p6, align 4
  store float 0.0, ptr %p7, align 4
  store float 2.0, ptr %p8, align 4
  store float -2.0, ptr %p9, align 4
  store float 0.0, ptr %p10, align 4
  store float 2.0, ptr %p11, align 4

  %i0 = getelementptr [6 x i32], ptr %idx, i64 0, i64 0
  %i1 = getelementptr [6 x i32], ptr %idx, i64 0, i64 1
  %i2 = getelementptr [6 x i32], ptr %idx, i64 0, i64 2
  %i3 = getelementptr [6 x i32], ptr %idx, i64 0, i64 3
  %i4 = getelementptr [6 x i32], ptr %idx, i64 0, i64 4
  %i5 = getelementptr [6 x i32], ptr %idx, i64 0, i64 5
  store i32 0, ptr %i0, align 4
  store i32 2, ptr %i1, align 4
  store i32 1, ptr %i2, align 4
  store i32 0, ptr %i3, align 4
  store i32 3, ptr %i4, align 4
  store i32 2, ptr %i5, align 4

  %m0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %m1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %m2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %m3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %m4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %m5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %m6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %m7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %m8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %m9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %m10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 4, ptr %m0, align 4
  store i32 2, ptr %m1, align 4
  store ptr %P, ptr %m2, align 8
  store ptr null, ptr %m3, align 8
  store ptr null, ptr %m4, align 8
  store ptr %idx, ptr %m5, align 8
  store i32 0, ptr %m6, align 4
  store i32 -1, ptr %m7, align 4
  store i32 0, ptr %m8, align 4
  store i32 -1, ptr %m9, align 4
  store i32 -1, ptr %m10, align 4

  ; Hit floor near back wall at y = 0
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.5, float 4.0)
  %rd0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float -1.5, float -5.75)
  %rd = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %rd0)
  %h0 = call i32 @pbrt_tri_intersect(ptr %mesh, i32 0, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %is_h0 = icmp eq i32 %h0, 1
  call void @c_check(i1 %is_h0)

  ; Spawn shadow ray from y=0 hit toward point light at (1.2, 2.4, 1.8) -> MUST NOT self-intersect!
  %lt = call %struct.Vec3f @pbrt_vec3_make(float 1.25, float 2.375, float 1.75)
  %sr = call %struct.Ray @pbrt_spawn_ray_to(ptr %si, %struct.Vec3f %lt, ptr %stmax)
  %sro = extractvalue %struct.Ray %sr, 0
  %srd = extractvalue %struct.Ray %sr, 1
  %stm = load float, ptr %stmax, align 4
  %shadow_limit = fcmp oeq float %stm, f0x3F7FF972
  call void @c_check(i1 %shadow_limit)
  %self0 = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 0, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stm)
  %self1 = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 1, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stm)
  %no_self0 = icmp eq i32 %self0, 0
  %no_self1 = icmp eq i32 %self1, 0
  call void @c_check(i1 %no_self0)
  call void @c_check(i1 %no_self1)

  ; Exact (1,0,-1) hit. The bounds of 1 +/- gamma(7)*2 straddle a
  ; binade: Point3fi::Error() is 31 * 2^-25, not the nominal radius.
  %exact = call i32 @pbrt_tri_intersect(ptr %mesh, i32 0, i32 0, %struct.Vec3f { float 1.0, float 1.0, float -1.0 }, %struct.Vec3f { float 0.0, float -1.0, float 0.0 }, float 100.0, ptr %si)
  %exact_hit = icmp eq i32 %exact, 1
  call void @c_check(i1 %exact_hit)
  %err_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %err = load %struct.Vec3f, ptr %err_p, align 4
  %ex = extractvalue %struct.Vec3f %err, 0
  %ey = extractvalue %struct.Vec3f %err, 1
  %bound_ok = fcmp oeq float %ex, f0x35780000
  %plane_exact = fcmp oeq float %ey, 0.0
  call void @c_check(i1 %bound_ok)
  call void @c_check(i1 %plane_exact)

  ; Ray pointing away MUST miss
  %rd_up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %hm = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd_up, float 100.0)
  %is_miss = icmp eq i32 %hm, 0
  call void @c_check(i1 %is_miss)
  call void @c_end()
  ret void
}

; Test 2: SAH BVH build, closest hit, occlusion, empty BVH safety
%struct.PbrtInstance = type { ptr, %struct.Transform, i32, ptr }
declare i32 @pbrt_bvh_build_ex(ptr, ptr, i32, ptr, i32, ptr, i32, ptr, i32, ptr)
declare float @lml_next_float_down(float) nounwind memory(none)
declare float @lml_next_float_up(float) nounwind memory(none)
@n_inst_bounds = private unnamed_addr constant [25 x i8] c"core/instance_hit_bounds\00", align 1
@n_inst_scaled = private unnamed_addr constant [21 x i8] c"core/instance_scaled\00", align 1
@n_inst_mirror = private unnamed_addr constant [21 x i8] c"core/instance_mirror\00", align 1
@inst_coords = private constant [3 x %struct.Vec3f] [
  %struct.Vec3f { float 0.0, float 0.0, float 1.0 },
  %struct.Vec3f { float 1.0, float 0.0, float 1.0 },
  %struct.Vec3f { float 0.0, float 1.0, float 1.0 }
], align 16
@inst_idx = private constant [3 x i32] [ i32 0, i32 1, i32 2 ], align 4

@n_inst_sign = private unnamed_addr constant [26 x i8] c"core/instance_normal_sign\00", align 1
@inst_sign_p = private constant [3 x %struct.Vec3f] [
  %struct.Vec3f zeroinitializer,
  %struct.Vec3f { float 8.0, float -6.0, float 0.0 },
  %struct.Vec3f { float 0.0, float 0.0, float -1.0 }
], align 16
@inst_sign_n = private constant [3 x %struct.Vec3f] [
  %struct.Vec3f { float 16.0, float -3.0, float 0.0 },
  %struct.Vec3f { float 16.0, float -3.0, float 0.0 },
  %struct.Vec3f { float 16.0, float -3.0, float 0.0 }
], align 16

; After scaling x by two, the rounded products of the normals cancel.
; The compensated normal dot used by FaceForward is negative.
define internal void @test_instance_normal_sign() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 16
  %blas = alloca %struct.PbrtBVH, align 16
  %inst = alloca %struct.PbrtInstance, align 16
  %tlas = alloca %struct.PbrtBVH, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  call void @c_begin(ptr @n_inst_sign)
  store %struct.PbrtTriMesh { i32 3, i32 1, ptr @inst_sign_p, ptr @inst_sign_n, ptr null, ptr @inst_idx, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %mesh, align 8
  %brc = call i32 @pbrt_bvh_build(ptr %blas, ptr %mesh, i32 1)
  %built = icmp ne i32 %brc, 0
  call void @c_check(i1 %built)
  br i1 %built, label %wrap, label %done
wrap:
  store %struct.PbrtInstance zeroinitializer, ptr %inst, align 16
  store ptr %blas, ptr %inst, align 8
  %xf = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 1
  call void @pbrt_xform_scale(float 2.0, float 1.0, float 1.0, ptr %xf)
  %trc = call i32 @pbrt_bvh_build_ex(ptr %tlas, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr %inst, i32 1, ptr null)
  %wrapped = icmp ne i32 %trc, 0
  call void @c_check(i1 %wrapped)
  br i1 %wrapped, label %probe, label %cleanup
probe:
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 4.0, float 4.0, float -0.25)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -1.0, float 0.0)
  %hit = call i32 @pbrt_bvh_intersect(ptr %tlas, %struct.Vec3f %ro, %struct.Vec3f %rd, float 8.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  call void @c_check(i1 %found)
  br i1 %found, label %inspect, label %free
inspect:
  %ng_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %ns_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %ng = load %struct.Vec3f, ptr %ng_p, align 4
  %ns = load %struct.Vec3f, ptr %ns_p, align 4
  %gx = extractvalue %struct.Vec3f %ng, 0
  %gy = extractvalue %struct.Vec3f %ng, 1
  %sx = extractvalue %struct.Vec3f %ns, 0
  %sy = extractvalue %struct.Vec3f %ns, 1
  %gx_ok = fcmp ogt float %gx, 0.0
  %gy_ok = fcmp ogt float %gy, 0.0
  %sx_ok = fcmp olt float %sx, 0.0
  %sy_ok = fcmp ogt float %sy, 0.0
  %geo = and i1 %gx_ok, %gy_ok
  %shade = and i1 %sx_ok, %sy_ok
  call void @c_check(i1 %geo)
  call void @c_check(i1 %shade)
  br label %free
free:
  call void @pbrt_bvh_free(ptr %tlas)
  br label %cleanup
cleanup:
  call void @pbrt_bvh_free(ptr %blas)
  br label %done
done:
  call void @c_end()
  ret void
}

; Even an identity instance must enclose the transformed hit.
define internal void @test_instance_hit_bounds(i1 %mirror, float %sz) nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 16
  %blas = alloca %struct.PbrtBVH, align 16
  %nested = alloca %struct.PbrtBVH, align 16
  %outer = alloca %struct.PbrtInstance, align 16
  %tlas = alloca %struct.PbrtBVH, align 16
  %inst = alloca %struct.PbrtInstance, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  %scaled = fcmp ogt float %sz, 1.0
  %which = select i1 %mirror, ptr @n_inst_mirror, ptr @n_inst_bounds
  %name = select i1 %scaled, ptr @n_inst_scaled, ptr %which
  call void @c_begin(ptr %name)
  store %struct.PbrtTriMesh { i32 3, i32 1, ptr @inst_coords, ptr null, ptr null, ptr @inst_idx, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %mesh, align 8
  %brc = call i32 @pbrt_bvh_build(ptr %blas, ptr %mesh, i32 1)
  %built = icmp ne i32 %brc, 0
  call void @c_check(i1 %built)
  br i1 %built, label %wrap, label %done
wrap:
  store %struct.PbrtInstance zeroinitializer, ptr %inst, align 16
  store ptr %blas, ptr %inst, align 8
  %motion_ptr = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 3
  store ptr null, ptr %motion_ptr, align 8
  %xf = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 1
  %sx = select i1 %mirror, float -1.0, float 1.0
  call void @pbrt_xform_scale(float %sx, float 1.0, float %sz, ptr %xf)
  %sw = getelementptr %struct.PbrtInstance, ptr %inst, i64 0, i32 2
  %flag = zext i1 %mirror to i32
  store i32 %flag, ptr %sw, align 4
  %trc = call i32 @pbrt_bvh_build_ex(ptr %tlas, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr %inst, i32 1, ptr null)
  %ok = icmp ne i32 %trc, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %probe, label %cleanup
probe:
  %ox = fmul float %sx, 0.25
  %oz = fmul float 2.0, %sz
  %dz = fneg float %sz
  %ro = call %struct.Vec3f @pbrt_vec3_make(float %ox, float 0.25, float %oz)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %dz)
  %any = call i32 @pbrt_bvh_intersect_p(ptr %tlas, %struct.Vec3f %ro, %struct.Vec3f %rd, float 8.0)
  %any_ok = icmp ne i32 %any, 0
  call void @c_check(i1 %any_ok)
  %near = call i32 @pbrt_bvh_intersect_p(ptr %tlas, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.5)
  %miss = icmp eq i32 %near, 0
  call void @c_check(i1 %miss)
  %hit = call i32 @pbrt_bvh_intersect(ptr %tlas, %struct.Vec3f %ro, %struct.Vec3f %rd, float 8.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  call void @c_check(i1 %found)
  br i1 %found, label %verify, label %free
verify:
  ; Restoring the parent parameter must not lose the hit interval.
  %next = call float @lml_next_float_up(float 1.0)
  %ulp = fsub float %next, 1.0
  %radius = fmul float 6.75, %ulp
  %want_e = fmul float %radius, %sz
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %ep = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1, i32 2
  %t = load float, ptr %tp, align 4
  %e = load float, ptr %ep, align 4
  %same_t = fcmp oeq float %t, 1.0
  %same_e = fcmp oeq float %e, %want_e
  call void @c_check(i1 %same_t)
  call void @c_check(i1 %same_e)
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3, i32 2
  %nz = load float, ptr %np, align 4
  %oriented = fcmp oeq float %nz, 1.0
  call void @c_check(i1 %oriented)
  %prev = call float @lml_next_float_down(float %t)
  %at = call i32 @pbrt_bvh_intersect_p(ptr %tlas, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t)
  %before = call i32 @pbrt_bvh_intersect_p(ptr %tlas, %struct.Vec3f %ro, %struct.Vec3f %rd, float %prev)
  %at_ok = icmp eq i32 %at, 1
  %before_ok = icmp eq i32 %before, 0
  call void @c_check(i1 %at_ok)
  call void @c_check(i1 %before_ok)
  ; Non-unit scale shifts both origins. Both shifts must be restored.
  store %struct.PbrtInstance zeroinitializer, ptr %outer, align 16
  store ptr %tlas, ptr %outer, align 8
  %outer_xf = getelementptr %struct.PbrtInstance, ptr %outer, i64 0, i32 1
  call void @pbrt_xform_scale(float 1.0, float 1.0, float %sz, ptr %outer_xf)
  %nrc = call i32 @pbrt_bvh_build_ex(ptr %nested, ptr null, i32 0, ptr null, i32 0, ptr null, i32 0, ptr %outer, i32 1, ptr null)
  %nested_ok = icmp ne i32 %nrc, 0
  call void @c_check(i1 %nested_ok)
  br i1 %nested_ok, label %next_level, label %free
next_level:
  %noz = fmul float %oz, %sz
  %ndz = fmul float %dz, %sz
  %no = call %struct.Vec3f @pbrt_vec3_make(float %ox, float 0.25, float %noz)
  %nd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %ndz)
  %nhit = call i32 @pbrt_bvh_intersect(ptr %nested, %struct.Vec3f %no, %struct.Vec3f %nd, float 1.0, ptr %si)
  %present = icmp ne i32 %nhit, 0
  call void @c_check(i1 %present)
  %nt = load float, ptr %tp, align 4
  %nt_ok = fcmp oeq float %nt, 1.0
  call void @c_check(i1 %nt_ok)
  %nbefore = call i32 @pbrt_bvh_intersect_p(ptr %nested, %struct.Vec3f %no, %struct.Vec3f %nd, float %prev)
  %reject = icmp eq i32 %nbefore, 0
  call void @c_check(i1 %reject)
  %nat = call i32 @pbrt_bvh_intersect_p(ptr %nested, %struct.Vec3f %no, %struct.Vec3f %nd, float 1.0)
  %nshort = call i32 @pbrt_bvh_intersect(ptr %nested, %struct.Vec3f %no, %struct.Vec3f %nd, float %prev, ptr %si)
  %accept = icmp ne i32 %nat, 0
  %none = icmp eq i32 %nshort, 0
  call void @c_check(i1 %accept)
  call void @c_check(i1 %none)
  call void @pbrt_bvh_free(ptr %nested)
  br label %free
free:
  call void @pbrt_bvh_free(ptr %tlas)
  br label %cleanup
cleanup:
  call void @pbrt_bvh_free(ptr %blas)
  br label %done
done:
  call void @c_end()
  ret void
}

; The builder normally emits wide nodes. Pin a two-leaf binary layout so
; both intersection queries exercise the fallback and the deferred child.
%struct.LinearBVHNode = type { %struct.Bounds3f, i32, i16, i8, i8 }
@binary_name = private unnamed_addr constant [16 x i8] c"core/binary_bvh\00"
@binary_far = private constant [3 x %struct.Vec3f] [
  %struct.Vec3f { float 0.0, float 0.0, float 3.0 },
  %struct.Vec3f { float 2.0, float 0.0, float 3.0 },
  %struct.Vec3f { float 0.0, float 2.0, float 3.0 }
], align 16
@binary_meshes = private constant [2 x %struct.PbrtTriMesh] [
  %struct.PbrtTriMesh { i32 3, i32 1, ptr @inst_coords, ptr null, ptr null, ptr @inst_idx, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 },
  %struct.PbrtTriMesh { i32 3, i32 1, ptr @binary_far, ptr null, ptr null, ptr @inst_idx, i32 1, i32 -1, i32 0, i32 -1, i32 -1, i32 1 }
]
@binary_nodes = private constant [3 x %struct.LinearBVHNode] [
  %struct.LinearBVHNode { %struct.Bounds3f { %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 2.0, float 2.0, float 3.0 } }, i32 2, i16 0, i8 2, i8 0 },
  %struct.LinearBVHNode { %struct.Bounds3f { %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 1.0, float 1.0, float 1.0 } }, i32 0, i16 1, i8 0, i8 0 },
  %struct.LinearBVHNode { %struct.Bounds3f { %struct.Vec3f { float 0.0, float 0.0, float 3.0 }, %struct.Vec3f { float 2.0, float 2.0, float 3.0 } }, i32 1, i16 1, i8 0, i8 0 }
]
@binary_prims = private constant [2 x %struct.BVHPrimRef] [
  %struct.BVHPrimRef { i32 0, i32 0 }, %struct.BVHPrimRef { i32 1, i32 0 }
]
@binary_tree = private constant %struct.PbrtBVH {
  ptr @binary_nodes, i32 3, ptr @binary_prims, i32 2, ptr @binary_meshes, i32 2,
  %struct.Bounds3f { %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 2.0, float 2.0, float 3.0 } },
  ptr null, i32 0, ptr null, i32 0, ptr null
}

define internal void @check_binary_ray(float %xy, float %z, float %dz, float %distance, i32 %mesh) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %ro = call %struct.Vec3f @pbrt_vec3_make(float %xy, float %xy, float %z)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %dz)
  %before = call float @lml_next_float_down(float %distance)
  %short = call i32 @pbrt_bvh_intersect(ptr @binary_tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float %before, ptr %si)
  %short_p = call i32 @pbrt_bvh_intersect_p(ptr @binary_tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float %before)
  %miss = icmp eq i32 %short, 0
  %miss_p = icmp eq i32 %short_p, 0
  call void @c_check(i1 %miss)
  call void @c_check(i1 %miss_p)
  %end = call i32 @pbrt_bvh_intersect_p(ptr @binary_tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float %distance)
  %included = icmp eq i32 %end, 1
  call void @c_check(i1 %included)
  %hit = call i32 @pbrt_bvh_intersect(ptr @binary_tree, %struct.Vec3f %ro, %struct.Vec3f %rd, float 8.0, ptr %si)
  %found = icmp eq i32 %hit, 1
  call void @c_check(i1 %found)
  br i1 %found, label %verify, label %done
verify:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %mp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 11
  %t = load float, ptr %tp, align 4
  %id = load i32, ptr %mp, align 4
  %same = fcmp oeq float %t, %distance
  %nearest = icmp eq i32 %id, %mesh
  call void @c_check(i1 %same)
  call void @c_check(i1 %nearest)
  br label %done
done:
  ret void
}

define internal void @test_binary_bvh() nounwind {
entry:
  call void @c_begin(ptr @binary_name)
  call void @check_binary_ray(float 0.25, float 0.0, float 1.0, float 1.0, i32 0)
  call void @check_binary_ray(float 0.25, float 4.0, float -1.0, float 1.0, i32 1)
  ; Inside the front bounds but outside that triangle. Pop the far child.
  call void @check_binary_ray(float 0.75, float 0.0, float 1.0, float 3.0, i32 1)
  call void @c_end()
  ret void
}

define internal void @test_bvh() nounwind {
entry:
  %P = alloca [18 x float], align 16
  %idx = alloca [6 x i32], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %si = alloca %struct.SurfaceInteraction, align 16

  call void @c_begin(ptr @n_c2)
  store %struct.PbrtTriMesh zeroinitializer, ptr %mesh, align 8
  ; Empty BVH must safely return 0
  %brc_e = call i32 @pbrt_bvh_build(ptr %bvh, ptr null, i32 0)
  %ro0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %rd0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %he = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd0, float 100.0, ptr %si)
  %ok_e = icmp eq i32 %he, 0
  call void @c_check(i1 %ok_e)
  call void @pbrt_bvh_free(ptr %bvh)

  ; Two parallel triangles: tri0 at z = 1.0 (t=4), tri1 at z = -1.0 (t=6)
  %vs = getelementptr [18 x float], ptr %P, i64 0, i64 0
  store float -1.0, ptr %vs, align 4
  %v1 = getelementptr float, ptr %vs, i64 1
  store float -1.0, ptr %v1, align 4
  %v2 = getelementptr float, ptr %vs, i64 2
  store float 1.0, ptr %v2, align 4
  %v3 = getelementptr float, ptr %vs, i64 3
  store float 1.0, ptr %v3, align 4
  %v4 = getelementptr float, ptr %vs, i64 4
  store float -1.0, ptr %v4, align 4
  %v5 = getelementptr float, ptr %vs, i64 5
  store float 1.0, ptr %v5, align 4
  %v6 = getelementptr float, ptr %vs, i64 6
  store float 0.0, ptr %v6, align 4
  %v7 = getelementptr float, ptr %vs, i64 7
  store float 1.0, ptr %v7, align 4
  %v8 = getelementptr float, ptr %vs, i64 8
  store float 1.0, ptr %v8, align 4

  %v9 = getelementptr float, ptr %vs, i64 9
  store float -1.0, ptr %v9, align 4
  %v10 = getelementptr float, ptr %vs, i64 10
  store float -1.0, ptr %v10, align 4
  %v11 = getelementptr float, ptr %vs, i64 11
  store float -1.0, ptr %v11, align 4
  %v12 = getelementptr float, ptr %vs, i64 12
  store float 1.0, ptr %v12, align 4
  %v13 = getelementptr float, ptr %vs, i64 13
  store float -1.0, ptr %v13, align 4
  %v14 = getelementptr float, ptr %vs, i64 14
  store float -1.0, ptr %v14, align 4
  %v15 = getelementptr float, ptr %vs, i64 15
  store float 0.0, ptr %v15, align 4
  %v16 = getelementptr float, ptr %vs, i64 16
  store float 1.0, ptr %v16, align 4
  %v17 = getelementptr float, ptr %vs, i64 17
  store float -1.0, ptr %v17, align 4

  %ip = getelementptr [6 x i32], ptr %idx, i64 0, i64 0
  store i32 0, ptr %ip, align 4
  %ip1 = getelementptr i32, ptr %ip, i64 1
  store i32 1, ptr %ip1, align 4
  %ip2 = getelementptr i32, ptr %ip, i64 2
  store i32 2, ptr %ip2, align 4
  %ip3 = getelementptr i32, ptr %ip, i64 3
  store i32 3, ptr %ip3, align 4
  %ip4 = getelementptr i32, ptr %ip, i64 4
  store i32 4, ptr %ip4, align 4
  %ip5 = getelementptr i32, ptr %ip, i64 5
  store i32 5, ptr %ip5, align 4

  %m0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %m1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %m2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %m3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %m4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %m5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %m6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %m7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %m8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %m9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %m10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 6, ptr %m0, align 4
  store i32 2, ptr %m1, align 4
  store ptr %P, ptr %m2, align 8
  store ptr null, ptr %m3, align 8
  store ptr null, ptr %m4, align 8
  store ptr %idx, ptr %m5, align 8
  store i32 0, ptr %m6, align 4
  store i32 -1, ptr %m7, align 4
  store i32 0, ptr %m8, align 4
  store i32 -1, ptr %m9, align 4
  store i32 -1, ptr %m10, align 4

  ; v4 IntersectTriangle: the first ray needs compensated edges, the
  ; second needs direct shear division. Check scalar hits before the
  ; BVH may drop vertex storage, then its packed traversal independently.
  %edgeRay = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float -2.0, float -9.0)
  %shearRay = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float -3.0, float -13.0)
  %scalarHit = call i32 @pbrt_tri_intersect(ptr %mesh, i32 0, i32 0, %struct.Vec3f %ro0, %struct.Vec3f %edgeRay, float 100.0, ptr %si)
  %scalarOk = icmp eq i32 %scalarHit, 1
  call void @c_check(i1 %scalarOk)
  %scalarX = load float, ptr %si, align 4
  %scalarEdge = fcmp oeq float %scalarX, f0x3F638E38
  call void @c_check(i1 %scalarEdge)

  %brc_1 = call i32 @pbrt_bvh_build(ptr %bvh, ptr %mesh, i32 1)
  %brc1_ok = icmp ne i32 %brc_1, 0
  call void @c_check(i1 %brc1_ok)
  %hb = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd0, float 100.0, ptr %si)
  %ok_b = icmp eq i32 %hb, 1
  call void @c_check(i1 %ok_b)
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %th = load float, ptr %tp, align 4
  %dt = fsub float %th, 4.0
  %adt = call float @llvm.fabs.f32(float %dt)
  %t_ok = fcmp olt float %adt, f0x3A83126F
  call void @c_check(i1 %t_ok)

  %edgeHit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %edgeRay, float 100.0, ptr %si)
  %edgeOk = icmp eq i32 %edgeHit, 1
  call void @c_check(i1 %edgeOk)
  %edgeX = load float, ptr %si, align 4
  %edgeMatch = fcmp oeq float %edgeX, %scalarX
  call void @c_check(i1 %edgeMatch)
  %shearHit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %shearRay, float 100.0, ptr %si)
  %shearOk = icmp eq i32 %shearHit, 1
  call void @c_check(i1 %shearOk)
  %shearX = load float, ptr %si, align 4
  %shearMatch = fcmp oeq float %shearX, f0xBF1D89D8
  call void @c_check(i1 %shearMatch)

  %hp = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd0, float 5.0)
  %hp_ok = icmp eq i32 %hp, 1
  call void @c_check(i1 %hp_ok)
  %hp_s = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd0, float 3.0)
  %hps_ok = icmp eq i32 %hp_s, 0
  call void @c_check(i1 %hps_ok)

  call void @pbrt_bvh_free(ptr %bvh)
  call void @c_end()
  ret void
}

; Test 3: All 6 Phase 4 BSDFs (Diffuse, Conductor, Dielectric, DiffTrans, CoatedDiffuse, CoatedConductor)
@sppm_policy_name = private unnamed_addr constant [24 x i8] c"core/sppm_camera_policy\00"
declare i1 @pbrt_sppm_visible(ptr, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, <4 x float>, i1)
declare float @pbrt_sppm_ray_scale(i32, i1)
declare float @pbrt_sppm_roulette_probability(float)
declare <4 x float> @pbrt_sppm_sample_ld(ptr, ptr, ptr, i32, <4 x float>, ptr, %struct.TextureDiffs, float)
declare void @pbrt_bsdf_diffuse_spectrum(ptr, <4 x float>)

; Reuse the six unbaked materials below. A rough interface waits until
; the last vertex, a scattering layer is visible immediately, and a black
; replacement or a smooth mirror never creates a visible point.
define internal void @check_sppm_policy(ptr %mats, %struct.Vec3f %n, %struct.Vec3f %wo, <4 x float> %lams) nounwind {
entry:
  %scene = alloca %struct.PbrtScene, align 32
  %a = alloca %struct.PbrtSampler, align 16
  %b = alloca %struct.PbrtSampler, align 16
  call void @c_begin(ptr @sppm_policy_name)
  %floor = call float @pbrt_sppm_roulette_probability(float 0.96875)
  %expected = fdiv float 13421773.0, 268435456.0
  %low = fcmp oeq float %floor, %expected
  call void @c_check(i1 %low)
  %fraction = call float @pbrt_sppm_roulette_probability(float 0.875)
  %high = fcmp oeq float %fraction, 0.125
  call void @c_check(i1 %high)
  %scale = call float @pbrt_sppm_ray_scale(i32 256, i1 false)
  %fine = fcmp oeq float %scale, 0.0625
  call void @c_check(i1 %fine)
  %fixed = call float @pbrt_sppm_ray_scale(i32 256, i1 true)
  %unit = fcmp oeq float %fixed, 1.0
  call void @c_check(i1 %unit)

  ; Even a missing light consumes the same 1D and 2D samples.
  store %struct.PbrtScene zeroinitializer, ptr %scene, align 32
  call void @pbrt_sampler_init(ptr %a, i32 1, i32 8, i32 9)
  call void @pbrt_sampler_init(ptr %b, i32 1, i32 8, i32 9)
  call void @pbrt_sampler_start_pixel(ptr %a, i32 2, i32 3, i32 5, i32 0)
  call void @pbrt_sampler_start_pixel(ptr %b, i32 2, i32 3, i32 5, i32 0)
  %dark = call <4 x float> @pbrt_sppm_sample_ld(ptr %scene, ptr null, ptr %mats, i32 0, <4 x float> %lams, ptr %a, %struct.TextureDiffs zeroinitializer, float 0.5)
  %actual = call float @pbrt_sampler_get_1d(ptr %a)
  %pick = call float @pbrt_sampler_get_1d(ptr %b)
  %position = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %b)
  %next = call float @pbrt_sampler_get_1d(ptr %b)
  %aligned = fcmp oeq float %actual, %next
  call void @c_check(i1 %aligned)
  %dp = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %diffuse = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 false)
  call void @c_check(i1 %diffuse)
  %rough = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 1, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 false)
  %no_rough = xor i1 %rough, true
  call void @c_check(i1 %no_rough)
  %metal = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 1, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 true)
  call void @c_check(i1 %metal)
  %glass = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 2, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 true)
  call void @c_check(i1 %glass)
  %transmitted = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 3, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 false)
  call void @c_check(i1 %transmitted)
  %coated = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 4, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 false)
  call void @c_check(i1 %coated)
  %layer = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 5, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 false)
  call void @c_check(i1 %layer)
  %u = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1, i32 7
  %v = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1, i32 8
  store float 0.0, ptr %u, align 4
  store float 0.0, ptr %v, align 4
  %mirror = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 1, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 true)
  %no_mirror = xor i1 %mirror, true
  call void @c_check(i1 %no_mirror)
  call void @pbrt_bsdf_diffuse_spectrum(ptr %mats, <4 x float> zeroinitializer)
  %black = call i1 @pbrt_sppm_visible(ptr %mats, i32 6, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i1 true)
  %no_black = xor i1 %black, true
  call void @c_check(i1 %no_black)
  call void @c_end()
  ret void
}

@n_diffuse_flags = private unnamed_addr constant [28 x i8] c"core/diffuse_sampling_flags\00"

declare i1 @pbrt_bsdf_should_sample_direct(i1, ptr)

define internal void @test_diffuse_sampling_flags() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  call void @c_begin(ptr @n_diffuse_flags)
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %dp = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  call void @pbrt_bsdf_diffuse_spectrum(ptr %mat, <4 x float> zeroinitializer)
  %ready = call i32 @pbrt_bsdf_prepare(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, <4 x float> zeroinitializer, i32 0, ptr %prep)
  %ok = icmp ne i32 %ready, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %check, label %end
check:
  %raw = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mat, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %dp, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, float 0.5, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> zeroinitializer, i32 0, i32 0)
  %cached = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep, %struct.Vec3f %n, %struct.Vec3f %dp, float 0.5, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> zeroinitializer, i32 0)
  %rf = extractvalue %struct.BSDFSample %raw, 3
  %cf = extractvalue %struct.BSDFSample %cached, 3
  %flags = or i32 %rf, %cf
  %none = icmp eq i32 %flags, 0
  call void @c_check(i1 %none)
  %rp = extractvalue %struct.BSDFSample %raw, 2
  %cp = extractvalue %struct.BSDFSample %cached, 2
  %rzero = fcmp oeq float %rp, 0.0
  %czero = fcmp oeq float %cp, 0.0
  call void @c_check(i1 %rzero)
  call void @c_check(i1 %czero)
  ; Both spectra empty suppress the direct-light dimensions. Either
  ; spectrum alone can be sufficient, even with one nonzero wavelength.
  %direct = call i1 @pbrt_bsdf_should_sample_direct(i1 true, ptr %prep)
  %skip = xor i1 %direct, true
  call void @c_check(i1 %skip)
  %r = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %t = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %dim = insertelement <4 x float> zeroinitializer, float 0.25, i32 3
  store <4 x float> %dim, ptr %r, align 16
  %refl = call i1 @pbrt_bsdf_should_sample_direct(i1 true, ptr %prep)
  call void @c_check(i1 %refl)
  %disabled = call i1 @pbrt_bsdf_should_sample_direct(i1 false, ptr %prep)
  %no_lights = xor i1 %disabled, true
  call void @c_check(i1 %no_lights)
  store i32 3, ptr %prep, align 4
  store <4 x float> zeroinitializer, ptr %r, align 16
  store <4 x float> zeroinitializer, ptr %t, align 16
  %dark = call i1 @pbrt_bsdf_should_sample_direct(i1 true, ptr %prep)
  %empty = xor i1 %dark, true
  call void @c_check(i1 %empty)
  store <4 x float> %dim, ptr %t, align 16
  %trans = call i1 @pbrt_bsdf_should_sample_direct(i1 true, ptr %prep)
  call void @c_check(i1 %trans)
  %unprepared = call i1 @pbrt_bsdf_should_sample_direct(i1 true, ptr null)
  call void @c_check(i1 %unprepared)
  br label %end
end:
  call void @c_end()
  ret void
}

define internal void @test_bsdf_all6() nounwind {
entry:
  %mats = alloca [6 x %struct.PbrtMaterial], align 16
  call void @c_begin(ptr @n_c3)
  %mszp = getelementptr [6 x %struct.PbrtMaterial], ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 %msz, i1 false)

  %r_col = call %struct.Vec3f @pbrt_vec3_make(float 0.75, float 0.25, float 0.125)
  %t_col = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.5, float 0.5)
  %a_col = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.25, float 0.25)
  %c_eta = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.875, float 1.5)
  %c_k = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 2.5, float 2.0)

  ; Setup 6 materials (kind 0..5)
  br label %init_m
init_m:
  %mi = phi i32 [ 0, %entry ], [ %mi1, %init_m ]
  %mi64 = sext i32 %mi to i64
  %mp = getelementptr [6 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 %mi64
  %f0 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %f12 = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  store i32 %mi, ptr %f0, align 4
  store i32 -1, ptr %f1, align 4
  store i32 -1, ptr %f2, align 4
  store i32 -1, ptr %f3, align 4
  %is_c1 = icmp eq i32 %mi, 1
  %is_c5 = icmp eq i32 %mi, 5
  %is_cond = or i1 %is_c1, %is_c5
  %v4 = select i1 %is_cond, %struct.Vec3f %c_eta, %struct.Vec3f %r_col
  %v5 = select i1 %is_cond, %struct.Vec3f %c_k, %struct.Vec3f %t_col
  store %struct.Vec3f %v4, ptr %f4, align 4
  store %struct.Vec3f %v5, ptr %f5, align 4
  store %struct.Vec3f %a_col, ptr %f6, align 4
  store float 0.125, ptr %f7, align 4
  store float 0.125, ptr %f8, align 4
  store float 1.5, ptr %f9, align 4
  store float 0.03125, ptr %f10, align 4
  store i32 1, ptr %f12, align 4
  %mi1 = add i32 %mi, 1
  %mmore = icmp slt i32 %mi1, 6
  br i1 %mmore, label %init_m, label %test_eval

test_eval:
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.875, float 0.25)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %wi0 = call %struct.Vec3f @pbrt_vec3_make(float -0.25, float 0.875, float -0.25)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi0)
  %uv = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %u2 = insertvalue %struct.Vec2f { float 0.25, float 0.75 }, float 0.75, 1

  br label %t_loop
t_loop:
  %k = phi i32 [ 0, %test_eval ], [ %k1, %t_next ]
  %f = call <4 x float> @pbrt_bsdf_f(ptr %mats, i32 %k, ptr null, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %f0v = extractelement <4 x float> %f, i32 0
  %f_pos = fcmp oge float %f0v, 0.0
  call void @c_check(i1 %f_pos)

  %pdf = call float @pbrt_bsdf_pdf(ptr %mats, i32 %k, %struct.Vec3f %ns, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %p_pos = fcmp ogt float %pdf, 0.0
  call void @c_check(i1 %p_pos)

  ; Take 16 BSDF samples per material (stochastic LayeredBxDF can terminate individual walks)
  br label %s_loop
s_loop:
  %si_m = phi i32 [ 0, %t_loop ], [ %si_m1, %s_loop ]
  %n_val = phi i32 [ 0, %t_loop ], [ %n_val1, %s_loop ]
  %sif = sitofp i32 %si_m to float
  %uc_s0 = fadd float %sif, 0.5
  %uc_s = fdiv float %uc_s0, 16.0
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample(ptr %mats, i32 %k, ptr null, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.Vec3f %wo, float %uc_s, %struct.Vec2f %u2, <4 x float> %lams)
  %bs_p = extractvalue %struct.BSDFSample %bs, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs, 3
  %sp_ok = fcmp ogt float %bs_p, 0.0
  %fl_ok = icmp ne i32 %bs_fl, 0
  %v_s = and i1 %sp_ok, %fl_ok
  %add1 = zext i1 %v_s to i32
  %n_val1 = add i32 %n_val, %add1
  ; If valid and coated (4 or 5), verify pdfIsProportional bit (8) is set
  %is_coated = icmp sge i32 %k, 4
  %chk_p = and i1 %v_s, %is_coated
  %prop_b = and i32 %bs_fl, 8
  %prop_set = icmp ne i32 %prop_b, 0
  %prop_chk = select i1 %chk_p, i1 %prop_set, i1 true
  call void @c_check(i1 %prop_chk)
  %si_m1 = add i32 %si_m, 1
  %smore = icmp slt i32 %si_m1, 16
  br i1 %smore, label %s_loop, label %t_next

t_next:
  %any_val = icmp sgt i32 %n_val1, 0
  call void @c_check(i1 %any_val)
  %k1 = add i32 %k, 1
  %kmore = icmp slt i32 %k1, 6
  br i1 %kmore, label %t_loop, label %done

done:
  call void @c_end()
  call void @check_sppm_policy(ptr %mats, %struct.Vec3f %ns, %struct.Vec3f %wo, <4 x float> %lams)
  ret void
}

@n_counts = private unnamed_addr constant [30 x i8] c"core/sampler_and_quick_counts\00"
@n_bounds_spp = private unnamed_addr constant [29 x i8] c"core/zsobol_count_boundaries\00"
@n_spp_opts = private unnamed_addr constant [32 x i8] c"core/sampling_option_precedence\00"
@spp_file = private unnamed_addr constant [37 x i8] c"build/test_tmp/sampling-options.pbrt\00"
@spp_independent = private unnamed_addr constant [121 x i8] c"Film \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0ASampler \22independent\22 \22integer pixelsamples\22 17\0AWorldBegin\0A\00"
@spp_stratified = private unnamed_addr constant [136 x i8] c"Film \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0ASampler \22stratified\22 \22integer xsamples\22 3 \22integer ysamples\22 5\0AWorldBegin\0A\00"
@spp_mlt = private unnamed_addr constant [194 x i8] c"Film \22rgb\22 \22integer xresolution\22 16 \22integer yresolution\22 16\0ASampler \22zsobol\22 \22integer pixelsamples\22 31\0AIntegrator \22mlt\22 \22integer mutationsperpixel\22 51 \22integer bootstrapsamples\22 80\0AWorldBegin\0A\00"

declare void @pbrt_set_quick_render(i32)
declare void @pbrt_apply_sampling_options(ptr, i32, i1)
declare i32 @pbrt_effective_spp(i32, i32)

define internal void @test_sample_counts() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %state = alloca %struct.PbrtSampler, align 8
  store %struct.PbrtScene zeroinitializer, ptr %sc, align 32
  %spp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %sampler = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 2
  %ik = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %bs = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %wf = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  %count = getelementptr %struct.PbrtSampler, ptr %state, i64 0, i32 1
  call void @c_begin(ptr @n_counts)
  br label %loop
loop:
  %kind = phi i32 [ 0, %entry ], [ %next, %loop ]
  store i32 %kind, ptr %sampler, align 4
  store i32 17, ptr %spp, align 4
  call void @pbrt_apply_sampling_options(ptr %sc, i32 -1, i1 false)
  %z = icmp eq i32 %kind, 0
  %expected = select i1 %z, i32 16, i32 17
  %scene = load i32, ptr %spp, align 4
  %a = icmp eq i32 %scene, %expected
  call void @c_check(i1 %a)
  call void @pbrt_sampler_init(ptr %state, i32 %kind, i32 17, i32 0)
  %standalone = load i32, ptr %count, align 4
  %b = icmp eq i32 %standalone, %expected
  call void @c_check(i1 %b)
  call void @pbrt_apply_sampling_options(ptr %sc, i32 9, i1 true)
  %independent = icmp eq i32 %kind, 1
  %quick = select i1 %independent, i32 9, i32 1
  %actual = load i32, ptr %spp, align 4
  %c = icmp eq i32 %actual, %quick
  call void @c_check(i1 %c)
  %next = add nuw nsw i32 %kind, 1
  %more = icmp ult i32 %next, 7
  br i1 %more, label %loop, label %mlt
mlt:
  store i32 0, ptr %sampler, align 4
  store i32 8, ptr %ik, align 4
  store i32 80, ptr %bs, align 4
  call void @pbrt_apply_sampling_options(ptr %sc, i32 97, i1 true)
  %mutations = load i32, ptr %spp, align 4
  %bootstrap = load i32, ptr %bs, align 4
  %d = icmp eq i32 %mutations, 6
  %e = icmp eq i32 %bootstrap, 5
  call void @c_check(i1 %d)
  call void @c_check(i1 %e)
  call void @pbrt_apply_sampling_options(ptr %sc, i32 97, i1 false)
  %full = load i32, ptr %spp, align 4
  %f = icmp eq i32 %full, 97
  call void @c_check(i1 %f)
  store i32 1, ptr %wf, align 4
  call void @pbrt_apply_sampling_options(ptr %sc, i32 97, i1 false)
  %wave = load i32, ptr %spp, align 4
  %g = icmp eq i32 %wave, 64
  call void @c_check(i1 %g)
  call void @c_end()
  ret void
}

define internal void @test_count_boundaries() nounwind {
entry:
  call void @c_begin(ptr @n_bounds_spp)
  br label %loop
loop:
  %power = phi i32 [ 2, %entry ], [ %next, %loop ]
  %before = sub nsw i32 %power, 1
  %after = add nsw i32 %power, 1
  %half = lshr i32 %power, 1
  %below = call i32 @pbrt_effective_spp(i32 0, i32 %before)
  %equal = call i32 @pbrt_effective_spp(i32 0, i32 %power)
  %above = call i32 @pbrt_effective_spp(i32 0, i32 %after)
  %raw = call i32 @pbrt_effective_spp(i32 1, i32 %after)
  %a = icmp eq i32 %below, %half
  %b = icmp eq i32 %equal, %power
  %c = icmp eq i32 %above, %power
  %d = icmp eq i32 %raw, %after
  call void @c_check(i1 %a)
  call void @c_check(i1 %b)
  call void @c_check(i1 %c)
  call void @c_check(i1 %d)
  %next = shl i32 %power, 1
  %more = icmp ult i32 %power, 1073741824
  br i1 %more, label %loop, label %done
done:
  %max = call i32 @pbrt_effective_spp(i32 0, i32 2147483647)
  %large = icmp eq i32 %max, 1073741824
  call void @c_check(i1 %large)
  call void @c_end()
  ret void
}

define internal void @check_sampling_options(ptr %src, i32 %requested, i1 %quick, i32 %wf, i32 %count, i32 %grid, i32 %bootstrap) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %written = call i32 @test_write_scene(ptr @spp_file, ptr %src)
  %saved = icmp ne i32 %written, 0
  call void @c_check(i1 %saved)
  br i1 %saved, label %parse, label %done
parse:
  call void @pbrt_scene_init(ptr %sc)
  %wf_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 33
  store i32 %wf, ptr %wf_p, align 4
  %flag = zext i1 %quick to i32
  call void @pbrt_set_quick_render(i32 %flag)
  %status = call i32 @pbrt_parse_scene_file(ptr @spp_file, ptr %sc)
  call void @pbrt_set_quick_render(i32 0)
  %removed = call i32 @lml_fs_remove(ptr @spp_file)
  %read = icmp ne i32 %status, 0
  call void @c_check(i1 %read)
  br i1 %read, label %check, label %free
check:
  call void @pbrt_apply_sampling_options(ptr %sc, i32 %requested, i1 %quick)
  %slot = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 3
  %nx = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 46
  %bs = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %spp = load i32, ptr %slot, align 4
  %width = load i32, ptr %nx, align 4
  %samples = load i32, ptr %bs, align 4
  %a = icmp eq i32 %spp, %count
  %b = icmp eq i32 %width, %grid
  %c = icmp eq i32 %samples, %bootstrap
  call void @c_check(i1 %a)
  call void @c_check(i1 %b)
  call void @c_check(i1 %c)
  br label %free
free:
  call void @pbrt_scene_free(ptr %sc)
  br label %done
done:
  ret void
}

; Explicit --spp drops a Stratified grid even for an equal product.
; MLT overrides the sampler only on the CPU integrator path.
define internal void @test_sampling_option_precedence() nounwind {
entry:
  call void @c_begin(ptr @n_spp_opts)
  call void @check_sampling_options(ptr @spp_independent, i32 -1, i1 true, i32 0, i32 17, i32 0, i32 0)
  call void @check_sampling_options(ptr @spp_independent, i32 9, i1 true, i32 0, i32 9, i32 0, i32 0)
  call void @check_sampling_options(ptr @spp_stratified, i32 -1, i1 false, i32 0, i32 15, i32 3, i32 0)
  call void @check_sampling_options(ptr @spp_stratified, i32 15, i1 false, i32 0, i32 15, i32 0, i32 0)
  call void @check_sampling_options(ptr @spp_stratified, i32 9, i1 true, i32 0, i32 1, i32 0, i32 0)
  call void @check_sampling_options(ptr @spp_mlt, i32 -1, i1 true, i32 0, i32 3, i32 0, i32 5)
  call void @check_sampling_options(ptr @spp_mlt, i32 97, i1 true, i32 0, i32 6, i32 0, i32 5)
  call void @check_sampling_options(ptr @spp_mlt, i32 -1, i1 false, i32 1, i32 16, i32 0, i32 80)
  call void @check_sampling_options(ptr @spp_mlt, i32 17, i1 true, i32 1, i32 1, i32 0, i32 80)
  call void @c_end()
  ret void
}

; Test 4: All 7 samplers + ZSobol base-4 decorrelation check
define internal void @test_samplers() nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @n_c4)
  br label %k_loop

k_loop:
  %k = phi i32 [ 0, %entry ], [ %k1, %k_loop ]
  call void @pbrt_sampler_init(ptr %samp, i32 %k, i32 32, i32 0)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 7, i32 13, i32 5, i32 0)
  %u1 = call float @pbrt_sampler_get_1d(ptr %samp)
  %u2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %u2x = extractvalue %struct.Vec2f %u2, 0
  %u2y = extractvalue %struct.Vec2f %u2, 1
  %ok1a = fcmp oge float %u1, 0.0
  %ok1b = fcmp olt float %u1, 1.0
  %ok2a = fcmp oge float %u2x, 0.0
  %ok2b = fcmp olt float %u2x, 1.0
  %ok3a = fcmp oge float %u2y, 0.0
  %ok3b = fcmp olt float %u2y, 1.0
  %ok1 = and i1 %ok1a, %ok1b
  %ok2 = and i1 %ok2a, %ok2b
  %ok3 = and i1 %ok3a, %ok3b
  %ok12 = and i1 %ok1, %ok2
  %ok = and i1 %ok12, %ok3
  call void @c_check(i1 %ok)
  %k1 = add i32 %k, 1
  %kmore = icmp slt i32 %k1, 7
  br i1 %kmore, label %k_loop, label %zs_decorr

zs_decorr:
  ; Verify ZSobol (kind 0) base-4 permutation decorrelates dim 0 vs dim 1 across 32 samples:
  ; E[(u0 - 0.5)*(u1 - 0.5)] should be small (< 0.05; locked strata would give ~0.083)
  call void @pbrt_sampler_init(ptr %samp, i32 0, i32 32, i32 0)
  br label %dc_loop

dc_loop:
  %si = phi i32 [ 0, %zs_decorr ], [ %si1, %dc_loop ]
  %cov = phi float [ 0.0, %zs_decorr ], [ %cov1, %dc_loop ]
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 3, i32 5, i32 %si, i32 0)
  %a = call float @pbrt_sampler_get_1d(ptr %samp)
  %b = call float @pbrt_sampler_get_1d(ptr %samp)
  %da = fsub float %a, 0.5
  %db = fsub float %b, 0.5
  %prod = fmul float %da, %db
  %cov1 = fadd float %cov, %prod
  %si1 = add i32 %si, 1
  %dmore = icmp slt i32 %si1, 32
  br i1 %dmore, label %dc_loop, label %dc_chk

dc_chk:
  %mcov = fdiv float %cov1, 32.0
  %acov = call float @llvm.fabs.f32(float %mcov)
  %cov_ok = fcmp olt float %acov, 0.0625
  call void @c_check(i1 %cov_ok)
  call void @c_end()
  ret void
}

; Test 5: Filter + RGBFilm splatting & image conversion
define internal void @test_film_filter() nounwind {
entry:
  %flt = alloca %struct.PbrtFilter, align 8
  %film = alloca %struct.PbrtFilm, align 8
  %img = alloca %struct.PbrtImage, align 8
  %w_a = alloca float, align 4

  call void @c_begin(ptr @n_c5)
  call void @pbrt_filter_init_default(ptr %flt)
  %u = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %ofs = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u, ptr %w_a)
  %fw = load float, ptr %w_a, align 4
  %fw_ok = fcmp ogt float %fw, 0.0
  call void @c_check(i1 %fw_ok)

  ; CPU v4 Gaussian: grid, edge subtraction, and inverse-CDF rounding.
  %sample = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f { float 0.294921875, float 0.853515625 }, ptr %w_a)
  %raster_x = extractvalue %struct.Vec2f %sample, 0
  %raster_y = extractvalue %struct.Vec2f %sample, 1
  %raster_w = load float, ptr %w_a, align 4
  %raster_x_ok = fcmp oeq float %raster_x, f0xBE8765D0
  call void @c_check(i1 %raster_x_ok)
  %raster_y_ok = fcmp oeq float %raster_y, f0x3F038214
  call void @c_check(i1 %raster_y_ok)
  %raster_w_ok = fcmp oeq float %raster_w, f0x3F713B37
  call void @c_check(i1 %raster_w_ok)

  %rc = call i32 @pbrt_film_init(ptr %film, i32 4, i32 4, i32 0, i32 0, i32 4, i32 4, float f0x7F800000, ptr %flt)
  %rc_ok = icmp ne i32 %rc, 0
  call void @c_check(i1 %rc_ok)

  %L = insertelement <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, float 1.0, i32 0
  br label %sp_loop
sp_loop:
  %si_f = phi i32 [ 0, %entry ], [ %si_f1, %sp_loop ]
  %sf_f = sitofp i32 %si_f to float
  %uf0 = fadd float %sf_f, 0.5
  %uf = fdiv float %uf0, 16.0
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %uf)
  call void @pbrt_film_add_sample(ptr %film, i32 2, i32 2, <4 x float> %L, %struct.SampledWavelengths %swl, float 1.0)
  %si_f1 = add i32 %si_f, 1
  %sm = icmp slt i32 %si_f1, 16
  br i1 %sm, label %sp_loop, label %sp_done
sp_done:
  %rc2 = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  %rc2_ok = icmp ne i32 %rc2, 0
  call void @c_check(i1 %rc2_ok)
  %r = call float @lml_img_get_channel(ptr %img, i32 2, i32 2, i32 0, i32 0)
  %g = call float @lml_img_get_channel(ptr %img, i32 2, i32 2, i32 1, i32 0)
  %b = call float @lml_img_get_channel(ptr %img, i32 2, i32 2, i32 2, i32 0)
  %r_ok = fcmp ogt float %r, 0.5
  %g_ok = fcmp ogt float %g, 0.5
  %b_ok = fcmp ogt float %b, 0.5
  call void @c_check(i1 %r_ok)
  call void @c_check(i1 %g_ok)
  call void @c_check(i1 %b_ok)

  call void @lml_img_free(ptr %img)
  call void @pbrt_film_free(ptr %film)
  call void @c_end()
  ret void
}

@k_compact_name = private unnamed_addr constant [68 x i8] c"Core: compact opaque, alpha and instanced triangles; retain emitter\00", align 1
@k_compact_proto = private unnamed_addr constant [4 x i8] c"tri\00", align 1
@k_compact_path = private unnamed_addr constant [31 x i8] c"tests/data/compact-meshes.pbrt\00", align 1

define internal void @test_compact_meshes() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %refs = alloca [4 x %struct.SurfaceInteraction], align 4
  %hit = alloca %struct.SurfaceInteraction, align 4
  %origins = alloca [4 x %struct.Vec3f], align 4
  store [4 x %struct.Vec3f] [%struct.Vec3f {float -1.0, float 0.25, float 0.0},
                             %struct.Vec3f {float 1.0, float 0.0, float 0.0},
                             %struct.Vec3f {float 0.0, float -1.5, float 0.0},
                             %struct.Vec3f {float 1.25, float -1.5, float 0.0}], ptr %origins, align 4
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %end = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %size = ptrtoint ptr %end to i64
  call void @c_begin(ptr @k_compact_name)
  call void @pbrt_scene_init(ptr %sc)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @k_compact_path, ptr %sc)
  %valid = icmp ne i32 %parsed, 0
  br i1 %valid, label %build, label %fail
build:
  %ok = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %ok, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %n = load i32, ptr %np, align 4
  %three = icmp eq i32 %n, 3
  %proto = call ptr @pbrt_scene_find_proto(ptr %sc, ptr @k_compact_proto)
  %has_proto = icmp ne ptr %proto, null
  %top_ready = and i1 %ready, %three
  %usable = and i1 %top_ready, %has_proto
  br i1 %usable, label %setup, label %fail
setup:
  %proto_mp = getelementptr %struct.PbrtProto, ptr %proto, i64 0, i32 1
  %proto_mesh = load ptr, ptr %proto_mp, align 8
  %proto_pp = getelementptr %struct.PbrtTriMesh, ptr %proto_mesh, i64 0, i32 2
  %before = load ptr, ptr %proto_pp, align 8
  %present = icmp ne ptr %before, null
  call void @c_check(i1 %present)
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %meshes = load ptr, ptr %mp, align 8
  %opaque = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 0, i32 2
  %alpha = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 1, i32 2
  %emitter = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 2, i32 2
  %light = load ptr, ptr %emitter, align 8
  %flags_p = getelementptr %struct.PbrtTriMesh, ptr %meshes, i64 1, i32 8
  %flags = load i32, ptr %flags_p, align 4
  %masked = icmp ugt i32 %flags, 1
  call void @c_check(i1 %masked)
  br label %baseline
baseline:
  %i = phi i32 [ 0, %setup ], [ %i1, %baseline ]
  %ref = getelementptr %struct.SurfaceInteraction, ptr %refs, i32 %i
  %op = getelementptr %struct.Vec3f, ptr %origins, i32 %i
  %o = load %struct.Vec3f, ptr %op, align 4
  call void @llvm.memset.p0.i64(ptr %ref, i8 0, i64 %size, i1 false)
  %r = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %o, %struct.Vec3f %rd, float 10.0, ptr %ref)
  %found = icmp eq i32 %r, 1
  call void @c_check(i1 %found)
  %i1 = add i32 %i, 1
  %more = icmp ult i32 %i1, 4
  br i1 %more, label %baseline, label %compact
compact:
  call void @pbrt_scene_compact_meshes(ptr %sc)
  call void @pbrt_scene_compact_meshes(ptr %sc)
  %after = load ptr, ptr %proto_pp, align 8
  %released = icmp eq ptr %after, null
  call void @c_check(i1 %released)
  %a = load ptr, ptr %opaque, align 8
  %b = load ptr, ptr %alpha, align 8
  %c = load ptr, ptr %emitter, align 8
  %a_ok = icmp eq ptr %a, null
  %b_ok = icmp eq ptr %b, null
  %c_ok = icmp eq ptr %c, %light
  %live = icmp ne ptr %c, null
  call void @c_check(i1 %a_ok)
  call void @c_check(i1 %b_ok)
  call void @c_check(i1 %c_ok)
  call void @c_check(i1 %live)
  br label %repeat
repeat:
  %j = phi i32 [ 0, %compact ], [ %j1, %next ]
  %expected = getelementptr %struct.SurfaceInteraction, ptr %refs, i32 %j
  %rp = getelementptr %struct.Vec3f, ptr %origins, i32 %j
  %ro = load %struct.Vec3f, ptr %rp, align 4
  call void @llvm.memset.p0.i64(ptr %hit, i8 0, i64 %size, i1 false)
  %h = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %hit)
  %shadow = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0)
  %hit_ok = icmp eq i32 %h, 1
  %shadow_ok = icmp eq i32 %shadow, 1
  call void @c_check(i1 %hit_ok)
  call void @c_check(i1 %shadow_ok)
  br label %compare
compare:
  ; Compare all interaction fields bitwise, including partials and error bounds.
  %k = phi i64 [ 0, %repeat ], [ %k1, %compare ]
  %x = getelementptr i8, ptr %expected, i64 %k
  %y = getelementptr i8, ptr %hit, i64 %k
  %vx = load i32, ptr %x, align 4
  %vy = load i32, ptr %y, align 4
  %same = icmp eq i32 %vx, %vy
  call void @c_check(i1 %same)
  %k1 = add i64 %k, 4
  %again = icmp ult i64 %k1, %size
  br i1 %again, label %compare, label %next
next:
  %j1 = add i32 %j, 1
  %more_j = icmp ult i32 %j1, 4
  br i1 %more_j, label %repeat, label %done
fail:
  call void @c_check(i1 false)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

; Test 6: .pbrt parser + LightBVH PMF sum + end-to-end 8x8 PathIntegrator render
define internal void @test_parser_path_e2e() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %img = alloca %struct.PbrtImage, align 8
  call void @c_begin(ptr @n_c6)

  %wrc = call i32 @test_write_scene(ptr @k_mini_path, ptr @k_mini_scene)
  %w_ok = icmp ne i32 %wrc, 0
  call void @c_check(i1 %w_ok)

  call void @pbrt_scene_init(ptr %sc)
  %prc = call i32 @pbrt_parse_scene_file(ptr @k_mini_path, ptr %sc)
  %p_ok = icmp ne i32 %prc, 0
  call void @c_check(i1 %p_ok)
  %frc = call i32 @pbrt_scene_finalize(ptr %sc)
  %f_ok = icmp ne i32 %frc, 0
  call void @c_check(i1 %f_ok)

  call void @check_first_bounce_dimensions(ptr %sc)

  ; Verify LightBVH PMF sums to 1.0 across the 2 lights (point + infinite)
  %ls_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %qpt = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float -1.875)
  %pmf0 = call float @pbrt_light_sampler_pmf(ptr %ls_p, %struct.Vec3f %qpt, %struct.Vec3f zeroinitializer, i32 0)
  %pmf1 = call float @pbrt_light_sampler_pmf(ptr %ls_p, %struct.Vec3f %qpt, %struct.Vec3f zeroinitializer, i32 1)
  %pmf_s = fadd float %pmf0, %pmf1
  %dp = fsub float %pmf_s, 1.0
  %adp = call float @llvm.fabs.f32(float %dp)
  %pmf_ok = fcmp olt float %adp, f0x3C23D70A ; 0.01
  call void @c_check(i1 %pmf_ok)

  ; Render 8x8 image with PathIntegrator
  %r_sec = call float @pbrt_render_path_film(ptr %sc)
  %film_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %irc = call i32 @pbrt_film_to_image(ptr %film_p, float 1.0, ptr %img)
  %i_ok = icmp ne i32 %irc, 0
  call void @c_check(i1 %i_ok)

  ; Center pixel (4, 4) sees the lit brownish wall: R > G > B > 0.05 and R < 10.0
  %cr = call float @lml_img_get_channel(ptr %img, i32 4, i32 4, i32 0, i32 0)
  %cg = call float @lml_img_get_channel(ptr %img, i32 4, i32 4, i32 1, i32 0)
  %cb = call float @lml_img_get_channel(ptr %img, i32 4, i32 4, i32 2, i32 0)
  %ok_a = fcmp ogt float %cr, 0.0625
  %ok_b = fcmp olt float %cr, 10.0
  %ok_c = fcmp ogt float %cr, %cg
  %ok_d = fcmp ogt float %cg, %cb
  %ok_e = fcmp ogt float %cb, 0.03125
  call void @c_check(i1 %ok_a)
  call void @c_check(i1 %ok_b)
  call void @c_check(i1 %ok_c)
  call void @c_check(i1 %ok_d)
  call void @c_check(i1 %ok_e)

  call void @lml_img_free(ptr %img)
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

declare %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float)
declare <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f, %struct.Vec3f, float, ptr)
; CPU v4 InvertCatmullRom(u=2/256) and SampleCatmullRom2D(u=80/256).
; Nonuniform spacing distinguishes the integral coefficient and endpoint order.
@n_spline_order = private unnamed_addr constant [18 x i8] c"core/spline_order\00"
@spline_x = private constant [4 x float] [float 0.0, float 0.375, float 1.25, float 2.0]
@spline_v = private constant [4 x float] [float 0.0, float 0.0625, float 0.75, float 1.0]
@spline_alpha = private constant [2 x float] [float 0.0, float 1.0]
@spline_f = private constant [8 x float] [float 1.0, float 0.25, float 0.5, float 1.0, float 1.0, float 0.25, float 0.5, float 1.0]
declare float @pbrt_invert_catmull_rom(ptr, ptr, i32, float) nounwind memory(argmem: read)
declare float @pbrt_integrate_catmull_rom(ptr, ptr, i32, ptr) nounwind memory(argmem: readwrite)
declare float @pbrt_sample_catmull_rom_2d(ptr, i32, ptr, i32, ptr, ptr, float, float, ptr, ptr) nounwind memory(argmem: readwrite)

define internal void @test_spline_order() nounwind {
entry:
  %cdf = alloca [8 x float], align 8
  %f = alloca float, align 8
  %pdf = alloca float, align 8
  call void @c_begin(ptr @n_spline_order)
  %inv = call float @pbrt_invert_catmull_rom(ptr @spline_x, ptr @spline_v, i32 4, float 0.0078125)
  %row = getelementptr float, ptr %cdf, i64 4
  %m0 = call float @pbrt_integrate_catmull_rom(ptr @spline_x, ptr @spline_f, i32 4, ptr %cdf)
  %m1 = call float @pbrt_integrate_catmull_rom(ptr @spline_x, ptr @spline_f, i32 4, ptr %row)
  %x = call float @pbrt_sample_catmull_rom_2d(ptr @spline_alpha, i32 2, ptr @spline_x, i32 4, ptr @spline_f, ptr %cdf, float 0.0, float 0.3125, ptr %f, ptr %pdf)
  %y = load float, ptr %f, align 8
  %p = load float, ptr %pdf, align 8
  %spline_inv = fcmp oeq float %inv, f0x3DB3DB48
  call void @c_check(i1 %spline_inv)
  %spline_x = fcmp oeq float %x, f0x3F560E98
  call void @c_check(i1 %spline_x)
  %spline_y = fcmp oeq float %y, f0x3E94E552
  call void @c_check(i1 %spline_y)
  %spline_p = fcmp oeq float %p, f0x3E8EF0A1
  call void @c_check(i1 %spline_p)
  call void @c_end()
  ret void
}

@n_sw_tangent = private unnamed_addr constant [23 x i8] c"core/bssrdf_sw_tangent\00"

; FromXZ(normalize(dpdu), ns) rotates both local axes. For ns = +Z and
; dpdu = +Y, a local +X goes to +Y, and a local +Y goes to -X.
define internal void @test_sw_tangent() nounwind {
entry:
  %pdf = alloca float, align 4
  call void @c_begin(ptr @n_sw_tangent)
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %du = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 4.0, float 0.0)
  %tiny = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float f0x33D6BF95, float 0.0)
  %a = call %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec2f { float 0.75, float 0.5 }, float 1.5)
  %b = call %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f %ns, %struct.Vec3f %tiny, %struct.Vec2f { float 0.5, float 0.75 }, float 1.5)
  %wi = extractvalue %struct.BSDFSample %a, 1
  %ay = extractvalue %struct.Vec3f %wi, 1
  %az = extractvalue %struct.Vec3f %wi, 2
  %bx = extractvalue %struct.BSDFSample %b, 1, 0
  %ok_y = call i1 @c_ex_close(float %ay, float 0.5)
  %ok_z = call i1 @c_ex_close(float %az, float f0x3F5DB3D7)
  %ok_x = call i1 @c_ex_close(float %bx, float -0.5)
  call void @c_check(i1 %ok_y)
  call void @c_check(i1 %ok_z)
  call void @c_check(i1 %ok_x)
  %f = call <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f %ns, %struct.Vec3f %wi, float 1.5, ptr %pdf)
  %p = load float, ptr %pdf, align 4
  %sp = extractvalue %struct.BSDFSample %a, 2
  %sf = extractvalue %struct.BSDFSample %a, 0
  %v = extractelement <4 x float> %f, i32 0
  %sv = extractelement <4 x float> %sf, i32 0
  %expected = call i1 @c_ex_close(float %v, float f0x3F417E04)
  call void @c_check(i1 %expected)
  %match = call i1 @c_ex_close(float %v, float %sv)
  %prob = call i1 @c_ex_close(float %p, float %sp)
  %ref = call i1 @c_ex_close(float %sp, float f0x3E8D23E4)
  call void @c_check(i1 %match)
  call void @c_check(i1 %prob)
  call void @c_check(i1 %ref)
  call void @c_end()
  ret void
}

@n_sw_normalization = private unnamed_addr constant [29 x i8] c"core/bssrdf_sw_normalization\00"

; v4 NormalizedFresnelBxDF at normal incidence. This Float eta has a
; positive normalization factor below 1e-4; no per-lobe floor applies.
define internal void @test_sw_normalization() nounwind {
entry:
  call void @c_begin(ptr @n_sw_normalization)
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %du = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %a = call %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec2f { float 0.5, float 0.5 }, float f0x3EB427D0)
  %f = call <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f %ns, %struct.Vec3f %ns, float f0x3EB427D0, ptr null)
  %sf = extractvalue %struct.BSDFSample %a, 0
  %v = extractelement <4 x float> %f, i32 0
  %sv = extractelement <4 x float> %sf, i32 0
  %equal = fcmp oeq float %v, %sv
  %delta = fsub float %v, f0x4434D3A6
  %err = call float @llvm.fabs.f32(float %delta)
  %close = fcmp olt float %err, 0.0009765625
  call void @c_check(i1 %equal)
  call void @c_check(i1 %close)
  call void @c_end()
  ret void
}

declare i32 @pbrt_shape_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_shape_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)
@c_disk_name = private unnamed_addr constant [19 x i8] c"core/disk_interval\00"

; The predecessor of one rounds up to one at the interval midpoint.
; A hit exactly at tMax is excluded. Scale dpdv before dividing by r.
declare i32 @pbrt_mat4_invert(ptr, ptr)
declare float @llvm.sqrt.f32(float)

@c_qw_name = private unnamed_addr constant [15 x i8] c"core/quadric_w\00"

define internal void @check_quadric_t(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %expected) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 32
  %h = call i32 @pbrt_shape_intersect(ptr %shape, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 2.0, ptr %si)
  %ok = icmp ne i32 %h, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %hit, label %end
hit:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp
  %exact = fcmp oeq float %t, %expected
  call void @c_check(i1 %exact)
  br label %end
end:
  ret void
}

; Even an affine transform can have an inverse w one step below 1.
define internal void @test_quadric_w() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 32
  call void @c_begin(ptr @c_qw_name)
  store %struct.PbrtShape zeroinitializer, ptr %shape
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %inv = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  call void @pbrt_xform_scale(float 107.0, float 1.0, float 1.0, ptr %xf)
  %inverted = call i32 @pbrt_mat4_invert(ptr %xf, ptr %inv)
  %ok = icmp ne i32 %inverted, 0
  call void @c_check(i1 %ok)
  %radius = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %zmin = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %zmax = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %phi = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  store float 1.0, ptr %radius
  store float -1.0, ptr %zmin
  store float 1.0, ptr %zmax
  store float f0x40C90FDB, ptr %phi
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.625, float 0.5)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -1.0, float 0.0)
  %chord = call float @llvm.sqrt.f32(float 0.75)
  %ball = fsub float 1.625, %chord
  call void @check_quadric_t(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %ball)
  store i32 2, ptr %shape
  call void @check_quadric_t(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.625)
  store i32 1, ptr %shape
  store float 0.0, ptr %zmin
  store float 0.0, ptr %zmax
  %axial = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.5, float 1.625)
  %down = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  call void @check_quadric_t(ptr %shape, %struct.Vec3f %axial, %struct.Vec3f %down, float 1.625)
  call void @c_end()
  ret void
}

declare i1 @llvm.is.fpclass.f32(float, i32 immarg)

define internal void @test_disk_interval() nounwind {
entry:
  %disk = alloca %struct.PbrtShape, align 32
  %si = alloca %struct.SurfaceInteraction, align 32
  call void @c_begin(ptr @c_disk_name)
  store %struct.PbrtShape zeroinitializer, ptr %disk
  store i32 1, ptr %disk
  %xf = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 1
  call void @pbrt_xform_identity(ptr %xf)
  %radius = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 2
  %height = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 3
  %phi = getelementptr %struct.PbrtShape, ptr %disk, i64 0, i32 5
  store float 1.5, ptr %radius
  store float 1.0, ptr %height
  store float f0x40C90FDB, ptr %phi
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.1875, float 0.25, float 0.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float f0x3F7FFFFF)
  %endpoint = call i32 @pbrt_shape_intersect_p(ptr %disk, %struct.Vec3f %ro, %struct.Vec3f %rd, float 1.0)
  %excluded = icmp eq i32 %endpoint, 0
  call void @c_check(i1 %excluded)
  %hit = call i32 @pbrt_shape_intersect(ptr %disk, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 2.0, ptr %si)
  %ok = icmp ne i32 %hit, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %check, label %end
check:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp
  %mid = fcmp oeq float %t, 1.0
  call void @c_check(i1 %mid)
  %vp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 6, i32 0
  %vx = load float, ptr %vp
  %expected = fdiv float -9.0, 10.0
  %slope = fcmp oeq float %vx, %expected
  call void @c_check(i1 %slope)
  ; The mix hash uses the exact wo bits, including the sign of zero.
  ; v4 scales all three components of the disk's radial derivative.
  %wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %vz_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 6, i32 2
  %vz = load float, ptr %vz_p, align 4
  %wx_neg_zero = call i1 @llvm.is.fpclass.f32(float %wx, i32 32)
  %wy_neg_zero = call i1 @llvm.is.fpclass.f32(float %wy, i32 32)
  %vz_neg_zero = call i1 @llvm.is.fpclass.f32(float %vz, i32 32)
  call void @c_check(i1 %wx_neg_zero)
  call void @c_check(i1 %wy_neg_zero)
  call void @c_check(i1 %vz_neg_zero)
  br label %end
end:
  call void @c_end()
  ret void
}

declare ptr @pbrt_bssrdf_table_get_or_create(float, float)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f)
declare <4 x float> @pbrt_tabulated_bssrdf_eval_sp(ptr, <4 x float>, <4 x float>, %struct.Frame, %struct.Vec3f, %struct.Vec3f, ptr)
declare <4 x float> @pbrt_tabulated_bssrdf_pdf_sr(ptr, <4 x float>, <4 x float>, float)
@c_sp_name = private unnamed_addr constant [25 x i8] c"core/bssrdf_oblique_exit\00"

; CPU TabulatedBSSRDF with sigma_a = .46875 and sigma_s = .78125. The two
; stencils round differently and a vector dot for ni changes the final bit.
define internal void @test_bssrdf_oblique_exit() nounwind {
entry:
  %pdfp = alloca <4 x float>, align 32
  call void @c_begin(ptr @c_sp_name)
  %tbl = call ptr @pbrt_bssrdf_table_get_or_create(float 0.0, float 1.5)
  %ready = icmp ne ptr %tbl, null
  call void @c_check(i1 %ready)
  br i1 %ready, label %compute, label %end
compute:
  %ns = call %struct.Vec3f @pbrt_vec3_make(float f0x3EB851EC, float f0x3EF5C28F, float f0x3F4CCCCD)
  %ni = call %struct.Vec3f @pbrt_vec3_make(float f0x3F4CCCCD, float f0x3EF5C28F, float f0xBEB851EC)
  %base = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %ns)
  %diff = call %struct.Vec3f @pbrt_vec3_make(float 0.09375, float -0.375, float -0.34375)
  %st = shufflevector <4 x float> <float 1.25, float 0.0, float 0.0, float 0.0>, <4 x float> poison, <4 x i32> zeroinitializer
  %rho = shufflevector <4 x float> <float 0.625, float 0.0, float 0.0, float 0.0>, <4 x float> poison, <4 x i32> zeroinitializer
  %sp = call <4 x float> @pbrt_tabulated_bssrdf_eval_sp(ptr %tbl, <4 x float> %st, <4 x float> %rho, %struct.Frame %base, %struct.Vec3f %diff, %struct.Vec3f %ni, ptr %pdfp)
  %pdf = load <4 x float>, ptr %pdfp, align 32
  %radial = call <4 x float> @pbrt_tabulated_bssrdf_pdf_sr(ptr %tbl, <4 x float> %st, <4 x float> %rho, float 0.09375)
  %sp0 = extractelement <4 x float> %sp, i32 0
  %pdf0 = extractelement <4 x float> %pdf, i32 0
  %rad0 = extractelement <4 x float> %radial, i32 0
  %sp_match = fcmp oeq float %sp0, f0x3C4DB21E
  %pdf_match = fcmp oeq float %pdf0, f0x3DF529FC
  %rad_match = fcmp oeq float %rad0, f0x403E9691
  call void @c_check(i1 %sp_match)
  call void @c_check(i1 %pdf_match)
  call void @c_check(i1 %rad_match)
  br label %end
end:
  call void @c_end()
  ret void
}

declare i32 @pbrt_bssrdf_probe_sample(ptr, ptr, i32, ptr, ptr, %struct.TextureDiffs, <4 x float>, float, %struct.Vec2f, ptr, ptr, ptr, ptr)
@c_limit_name = private unnamed_addr constant [24 x i8] c"core/bssrdf_probe_limit\00"
@c_limit_file = private unnamed_addr constant [33 x i8] c"tests/data/subsurface-probe.pbrt\00"

; The probe radius is sampled at 0.999f. In a double build 0.999 falls
; strictly inside it, so only the first probe consumes a reservoir sample.
define internal void @test_bssrdf_probe_limit() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %si = alloca %struct.SurfaceInteraction, align 32
  %pi = alloca %struct.SurfaceInteraction, align 32
  %beta = alloca <4 x float>, align 32
  %ru = alloca <4 x float>, align 32
  %sam = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @c_limit_name)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @c_limit_file, ptr %sc)
  %parsed = icmp ne i32 %p, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %finish, label %end
finish:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %f, 0
  call void @c_check(i1 %ready)
  br i1 %ready, label %intersect, label %end
intersect:
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, float 2.0, ptr %si)
  %ok = icmp ne i32 %hit, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %material, label %end
material:
  %idp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %id = load i32, ptr %idp, align 4
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %n = load i32, ptr %np, align 4
  %valid = icmp ult i32 %id, %n
  call void @c_check(i1 %valid)
  br i1 %valid, label %probe, label %end
probe:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mats = load ptr, ptr %mp, align 8
  %mat = getelementptr %struct.PbrtMaterial, ptr %mats, i32 %id
  %etap = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %eta = load float, ptr %etap, align 4
  %default_eta = fcmp oeq float %eta, f0x3FAA3D71
  call void @c_check(i1 %default_eta)
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %tex = load ptr, ptr %tp, align 8
  call void @pbrt_sampler_init(ptr %sam, i32 3, i32 8, i32 7)
  call void @pbrt_sampler_set_resolution(ptr %sam, i32 4, i32 4)
  call void @pbrt_sampler_start_pixel(ptr %sam, i32 1, i32 1, i32 0, i32 2)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %inside = insertvalue %struct.Vec2f zeroinitializer, float f0x3F7FBE76, 0
  %limit = insertvalue %struct.Vec2f zeroinitializer, float f0x3F7FBE77, 0
  %a = call i32 @pbrt_bssrdf_probe_sample(ptr %bvh, ptr %mat, i32 %id, ptr %tex, ptr %si, %struct.TextureDiffs zeroinitializer, <4 x float> %lams, float 0.75, %struct.Vec2f %inside, ptr %sam, ptr %pi, ptr %beta, ptr %ru)
  %b = call i32 @pbrt_bssrdf_probe_sample(ptr %bvh, ptr %mat, i32 %id, ptr %tex, ptr %si, %struct.TextureDiffs zeroinitializer, <4 x float> %lams, float 0.75, %struct.Vec2f %limit, ptr %sam, ptr %pi, ptr %beta, ptr %ru)
  %accepted = icmp ne i32 %a, 0
  %rejected = icmp eq i32 %b, 0
  call void @c_check(i1 %accepted)
  call void @c_check(i1 %rejected)
  %dim = getelementptr %struct.PbrtSampler, ptr %sam, i64 0, i32 5
  %d = load i32, ptr %dim, align 4
  %once = icmp eq i32 %d, 3
  call void @c_check(i1 %once)
  br label %end
end:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

declare float @pbrt_bssrdf_intersect_one(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
@c_probe_name = private unnamed_addr constant [22 x i8] c"core/bssrdf_reservoir\00"
@c_probe_expected = private constant [16 x i32] [i32 12, i32 264, i32 126, i32 207, i32 12, i32 292, i32 102, i32 299, i32 136, i32 24, i32 65, i32 296, i32 259, i32 109, i32 0, i32 239]

; v4 CPU WeightedReservoirSampler with 300 equally weighted candidates.
; Re-trace through the BVH so an early exit or skipped candidate also fails.
define internal void @test_bssrdf_reservoir() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %pos = alloca [900 x %struct.Vec3f], align 16
  %idx = alloca [900 x i32], align 16
  call void @c_begin(ptr @c_probe_name)
  br label %layers
layers:
  %i = phi i32 [ 0, %entry ], [ %next, %layers ]
  %z = uitofp i32 %i to float
  %a = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float %z)
  %b = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float %z)
  %c = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float %z)
  %ia = mul i32 %i, 3
  %ib = add i32 %ia, 1
  %ic = add i32 %ia, 2
  %pa = getelementptr %struct.Vec3f, ptr %pos, i32 %ia
  %pb = getelementptr %struct.Vec3f, ptr %pos, i32 %ib
  %pc = getelementptr %struct.Vec3f, ptr %pos, i32 %ic
  store %struct.Vec3f %a, ptr %pa, align 4
  store %struct.Vec3f %b, ptr %pb, align 4
  store %struct.Vec3f %c, ptr %pc, align 4
  %ta = getelementptr i32, ptr %idx, i32 %ia
  %tb = getelementptr i32, ptr %idx, i32 %ib
  %tc = getelementptr i32, ptr %idx, i32 %ic
  store i32 %ia, ptr %ta, align 4
  store i32 %ib, ptr %tb, align 4
  store i32 %ic, ptr %tc, align 4
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 300
  br i1 %more, label %layers, label %build
build:
  %m = insertvalue %struct.PbrtTriMesh { i32 900, i32 300, ptr null, ptr null, ptr null, ptr null, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %pos, 2
  %tri = insertvalue %struct.PbrtTriMesh %m, ptr %idx, 5
  store %struct.PbrtTriMesh %tri, ptr %mesh, align 8
  %rc = call i32 @pbrt_bvh_build(ptr %bvh, ptr %mesh, i32 1)
  %ok = icmp ne i32 %rc, 0
  call void @c_check(i1 %ok)
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %p1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 300.0)
  br i1 %ok, label %probe, label %end
probe:
  %j = phi i32 [ 0, %build ], [ %jn, %advance ]
  %jf = uitofp i32 %j to float
  %mid = fadd float %jf, 0.5
  %u = fdiv float %mid, 16.0
  %pdf = call float @pbrt_bssrdf_intersect_one(ptr %bvh, i32 0, %struct.Vec3f %p0, %struct.Vec3f %p1, float %u, ptr %si)
  %expected_pdf = fdiv float 1.0, 300.0
  %same_pdf = fcmp oeq float %pdf, %expected_pdf
  call void @c_check(i1 %same_pdf)
  br i1 %same_pdf, label %point, label %advance
point:
  %at = getelementptr i32, ptr @c_probe_expected, i32 %j
  %want = load i32, ptr %at, align 4
  %wantz = uitofp i32 %want to float
  %hit = load %struct.Vec3f, ptr %si, align 4
  %hitz = extractvalue %struct.Vec3f %hit, 2
  %same = fcmp oeq float %hitz, %wantz
  call void @c_check(i1 %same)
  br label %advance
advance:
  %jn = add i32 %j, 1
  %again = icmp ult i32 %jn, 16
  br i1 %again, label %probe, label %free
free:
  %absent = call float @pbrt_bssrdf_intersect_one(ptr %bvh, i32 1, %struct.Vec3f %p0, %struct.Vec3f %p1, float 0.25, ptr %si)
  %none = fcmp oeq float %absent, 0.0
  call void @c_check(i1 %none)
  call void @pbrt_bvh_free(ptr %bvh)

  ; Regression: pTo on the hit plane within pError must keep d.z == 0.0
  ; instead of reversing toward the plane and looping forever (sssdragon).
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 16
  %reg_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %reg_pe = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %reg_n = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %rp_val = call %struct.Vec3f @pbrt_vec3_make(float -3.25, float 3.25, float -3.25)
  %rpe_val = call %struct.Vec3f @pbrt_vec3_make(float f0x36000000, float f0x36000000, float f0x36000000)
  %rn_val = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  store %struct.Vec3f %rp_val, ptr %reg_p, align 4
  store %struct.Vec3f %rpe_val, ptr %reg_pe, align 4
  store %struct.Vec3f %rn_val, ptr %reg_n, align 4
  %rp2 = call %struct.Vec3f @pbrt_vec3_make(float f0xC04FFFFE, float 3.25, float -3.25)
  %rray = call %struct.Ray @pbrt_spawn_ray_to_point(ptr %si, %struct.Vec3f %rp2)
  %rro = extractvalue %struct.Ray %rray, 0
  %rrd = extractvalue %struct.Ray %rray, 1
  %rro_z = extractvalue %struct.Vec3f %rro, 2
  %rrd_x = extractvalue %struct.Vec3f %rrd, 0
  %rrd_z = extractvalue %struct.Vec3f %rrd, 2
  %rro_ok = fcmp ogt float %rro_z, -3.25
  %rrdx_ok = fcmp ogt float %rrd_x, 0.0
  %rrdz_ok = fcmp oeq float %rrd_z, 0.0
  call void @c_check(i1 %rro_ok)
  call void @c_check(i1 %rrdx_ok)
  call void @c_check(i1 %rrdz_ok)

  ; End-to-end probe termination on exact sssdragon coplanar endpoint coords.
  %hpa = getelementptr %struct.Vec3f, ptr %pos, i32 0
  %hpb = getelementptr %struct.Vec3f, ptr %pos, i32 1
  %hpc = getelementptr %struct.Vec3f, ptr %pos, i32 2
  %hv0 = call %struct.Vec3f @pbrt_vec3_make(float -10.0, float -10.0, float f0xC05111A3)
  %hv1 = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float -10.0, float f0xC05111A3)
  %hv2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 10.0, float f0xC05111A3)
  store %struct.Vec3f %hv0, ptr %hpa, align 4
  store %struct.Vec3f %hv1, ptr %hpb, align 4
  store %struct.Vec3f %hv2, ptr %hpc, align 4
  %hm0 = insertvalue %struct.PbrtTriMesh { i32 3, i32 1, ptr null, ptr null, ptr null, ptr null, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %pos, 2
  %hm1 = insertvalue %struct.PbrtTriMesh %hm0, ptr %idx, 5
  store %struct.PbrtTriMesh %hm1, ptr %mesh, align 8
  %hrc = call i32 @pbrt_bvh_build(ptr %bvh, ptr %mesh, i32 1)
  %hok = icmp ne i32 %hrc, 0
  call void @c_check(i1 %hok)
  %hp0 = call %struct.Vec3f @pbrt_vec3_make(float f0xC0509A9B, float f0x404F41A5, float -4.0)
  %hp1 = call %struct.Vec3f @pbrt_vec3_make(float f0xC0509A9A, float f0x404F41A4, float f0xC05111A3)
  %hpdf = call float @pbrt_bssrdf_intersect_one(ptr %bvh, i32 0, %struct.Vec3f %hp0, %struct.Vec3f %hp1, float 0.25, ptr %si)
  %hpdf_ok = fcmp oeq float %hpdf, 1.0
  call void @c_check(i1 %hpdf_ok)
  call void @pbrt_bvh_free(ptr %bvh)
  br label %end
end:
  call void @c_end()
  ret void
}

; The same point on coincident faces must not change identity when the
; number of workers changes. Four copies of 16K shuffled triangles reach the
; 64K threshold for chunked partitioning of the root.
@n_bvh_workers = private unnamed_addr constant [27 x i8] c"core/bvh_worker_invariance\00"
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()

define internal void @test_bvh_workers() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %one = alloca %struct.PbrtBVH, align 8
  %two = alloca %struct.PbrtBVH, align 8
  %sa = alloca %struct.SurfaceInteraction, align 16
  %sb = alloca %struct.SurfaceInteraction, align 16
  call void @c_begin(ptr @n_bvh_workers)
  %p = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([16384 x [9 x float]], ptr null, i32 1) to i64))
  %ind = call ptr @lml_alloc_zero(i64 786432)
  %pa = icmp ne ptr %p, null
  %pb = icmp ne ptr %ind, null
  %ok = and i1 %pa, %pb
  call void @c_check(i1 %ok)
  br i1 %ok, label %vertices, label %free

vertices:
  %i = phi i64 [ 0, %entry ], [ %in, %vertices ]
  %x = uitofp i64 %i to float
  %x1 = fadd float %x, 1.0
  %v = getelementptr [9 x float], ptr %p, i64 %i
  %v1 = getelementptr float, ptr %v, i64 3
  %v2 = getelementptr float, ptr %v, i64 6
  %y2 = getelementptr float, ptr %v2, i64 1
  store float %x, ptr %v, align 4
  store float %x1, ptr %v1, align 4
  store float %x, ptr %v2, align 4
  store float 1.0, ptr %y2, align 4
  %in = add nuw i64 %i, 1
  %more = icmp ult i64 %in, 16384
  br i1 %more, label %vertices, label %indices

indices:
  %j = phi i64 [ 0, %vertices ], [ %jn, %indices ]
  %t = trunc i64 %j to i32
  %shuffle = mul i32 %t, 1031
  %pos = and i32 %shuffle, 16383
  %a = mul i32 %pos, 3
  %b = add i32 %a, 1
  %c = add i32 %a, 2
  %ap = getelementptr [3 x i32], ptr %ind, i64 %j
  %bp = getelementptr i32, ptr %ap, i64 1
  %cp = getelementptr i32, ptr %ap, i64 2
  store i32 %a, ptr %ap, align 4
  store i32 %b, ptr %bp, align 4
  store i32 %c, ptr %cp, align 4
  %jn = add nuw i64 %j, 1
  %next = icmp ult i64 %jn, 65536
  br i1 %next, label %indices, label %build

build:
  %m = insertvalue %struct.PbrtTriMesh { i32 49152, i32 65536, ptr null, ptr null, ptr null, ptr null, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %p, 2
  %mi = insertvalue %struct.PbrtTriMesh %m, ptr %ind, 5
  store %struct.PbrtTriMesh %mi, ptr %mesh, align 8
  store %struct.PbrtBVH zeroinitializer, ptr %one, align 8
  store %struct.PbrtBVH zeroinitializer, ptr %two, align 8
  call void @lml_parallel_init(i32 1)
  %r1 = call i32 @pbrt_bvh_build(ptr %one, ptr %mesh, i32 1)
  call void @lml_parallel_cleanup()
  call void @lml_parallel_init(i32 2)
  %r2 = call i32 @pbrt_bvh_build(ptr %two, ptr %mesh, i32 1)
  call void @lml_parallel_cleanup()
  %both = and i32 %r1, %r2
  %built = icmp eq i32 %both, 1
  call void @c_check(i1 %built)
  %dir = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  br i1 %built, label %rays, label %release

rays:
  %k = phi i32 [ 0, %build ], [ %kn, %compare ]
  %base = uitofp i32 %k to float
  %rx = fadd float %base, 0.25
  %org = call %struct.Vec3f @pbrt_vec3_make(float %rx, float 0.25, float 1.0)
  %ha = call i32 @pbrt_bvh_intersect(ptr %one, %struct.Vec3f %org, %struct.Vec3f %dir, float 2.0, ptr %sa)
  %hb = call i32 @pbrt_bvh_intersect(ptr %two, %struct.Vec3f %org, %struct.Vec3f %dir, float 2.0, ptr %sb)
  %hits = and i32 %ha, %hb
  %hit = icmp eq i32 %hits, 1
  call void @c_check(i1 %hit)
  br i1 %hit, label %compare, label %release

compare:
  %fa = getelementptr %struct.SurfaceInteraction, ptr %sa, i64 0, i32 12
  %fb = getelementptr %struct.SurfaceInteraction, ptr %sb, i64 0, i32 12
  %ta = load i32, ptr %fa, align 4
  %tb = load i32, ptr %fb, align 4
  %equal = icmp eq i32 %ta, %tb
  call void @c_check(i1 %equal)
  %kn = add i32 %k, 251
  %again = icmp ult i32 %kn, 16384
  br i1 %again, label %rays, label %release

release:
  call void @pbrt_bvh_free(ptr %one)
  call void @pbrt_bvh_free(ptr %two)
  br label %free

free:
  call void @lml_free(ptr %ind)
  call void @lml_free(ptr %p)
  call void @c_end()
  ret void
}

define internal void @test_reg_deep_bvh() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  call void @c_begin(ptr @n_c7)
  store %struct.PbrtTriMesh zeroinitializer, ptr %mesh, align 8

  ; Part A: 80 geometrically shrinking triangles at x_i = 2^(79-i) (forces deep BVH > 64; tri 79 at x=1.0)
  ; 80 * 3 = 240 vertices = 720 floats (2880 bytes), 240 indices (960 bytes)
  %P = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([720 x float], ptr null, i32 1) to i64))
  %idx = call ptr @lml_alloc_zero(i64 960)
  %ok_alloc = icmp ne ptr %P, null
  %ok_alloc2 = icmp ne ptr %idx, null
  %ok_a = and i1 %ok_alloc, %ok_alloc2
  call void @c_check(i1 %ok_a)
  br i1 %ok_a, label %fill_deep, label %fail_a

fill_deep:
  %i = phi i32 [ 0, %entry ], [ %i1, %fill_deep ]
  %xc = phi float [ f0x67000000, %entry ], [ %xc_n, %fill_deep ]
  %s = fmul float %xc, 0.125
  %xm = fsub float %xc, %s
  %xp = fadd float %xc, %s
  %vbase = mul i32 %i, 3
  %fbase = mul i32 %i, 9
  %fb64 = sext i32 %fbase to i64
  %vb64 = sext i32 %vbase to i64
  ; v0 = (xm, -1, 0), v1 = (xp, -1, 0), v2 = (xc, 1, 0)
  %fp0 = getelementptr float, ptr %P, i64 %fb64
  %fp1 = getelementptr float, ptr %fp0, i64 1
  %fp2 = getelementptr float, ptr %fp0, i64 2
  %fp3 = getelementptr float, ptr %fp0, i64 3
  %fp4 = getelementptr float, ptr %fp0, i64 4
  %fp5 = getelementptr float, ptr %fp0, i64 5
  %fp6 = getelementptr float, ptr %fp0, i64 6
  %fp7 = getelementptr float, ptr %fp0, i64 7
  %fp8 = getelementptr float, ptr %fp0, i64 8
  store float %xm, ptr %fp0, align 4
  store float -1.0, ptr %fp1, align 4
  store float 0.0, ptr %fp2, align 4
  store float %xp, ptr %fp3, align 4
  store float -1.0, ptr %fp4, align 4
  store float 0.0, ptr %fp5, align 4
  store float %xc, ptr %fp6, align 4
  store float 1.0, ptr %fp7, align 4
  store float 0.0, ptr %fp8, align 4
  %ip0 = getelementptr i32, ptr %idx, i64 %vb64
  %ip1 = getelementptr i32, ptr %ip0, i64 1
  %ip2 = getelementptr i32, ptr %ip0, i64 2
  %v1 = add i32 %vbase, 1
  %v2 = add i32 %vbase, 2
  store i32 %vbase, ptr %ip0, align 4
  store i32 %v1, ptr %ip1, align 4
  store i32 %v2, ptr %ip2, align 4
  %xc_n = fmul float %xc, 0.5
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 80
  br i1 %more, label %fill_deep, label %build_deep

build_deep:
  %m0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %m1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %m2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %m3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %m4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %m5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %m6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %m7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %m8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %m9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %m10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 240, ptr %m0, align 4
  store i32 80, ptr %m1, align 4
  store ptr %P, ptr %m2, align 8
  store ptr null, ptr %m3, align 8
  store ptr null, ptr %m4, align 8
  store ptr %idx, ptr %m5, align 8
  store i32 0, ptr %m6, align 4
  store i32 -1, ptr %m7, align 4
  store i32 0, ptr %m8, align 4
  store i32 -1, ptr %m9, align 4
  store i32 -1, ptr %m10, align 4

  %brc = call i32 @pbrt_bvh_build(ptr %bvh, ptr %mesh, i32 1)
  %brc_ok = icmp ne i32 %brc, 0
  call void @c_check(i1 %brc_ok)

  ; Hit tri 0 at x=2^79 and tri 79 at x=1.0 (%xc) + miss + shadow intersect_p
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %ro0 = call %struct.Vec3f @pbrt_vec3_make(float f0x67000000, float 0.0, float 1.0)
  %h0 = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd, float 10.0, ptr %si)
  %h0_ok = icmp eq i32 %h0, 1
  call void @c_check(i1 %h0_ok)
  %hp0 = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro0, %struct.Vec3f %rd, float 10.0)
  %hp0_ok = icmp eq i32 %hp0, 1
  call void @c_check(i1 %hp0_ok)

  ; Deepest triangle 79 at x = xc (last loop value)
  %ro79 = call %struct.Vec3f @pbrt_vec3_make(float %xc, float 0.0, float 1.0)
  %h79 = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro79, %struct.Vec3f %rd, float 10.0, ptr %si)
  %h79_ok = icmp eq i32 %h79, 1
  call void @c_check(i1 %h79_ok)

  ; Miss ray
  %rom = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 5.0, float 1.0)
  %hm = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %rom, %struct.Vec3f %rd, float 10.0)
  %hm_ok = icmp eq i32 %hm, 0
  call void @c_check(i1 %hm_ok)

  call void @pbrt_bvh_free(ptr %bvh)
  call void @lml_free(ptr %P)
  call void @lml_free(ptr %idx)

  ; Part B: 300 identical-centroid triangles (cext == 0, n_prims > 255 -> equal-counts split)
  %Pc = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([9 x float], ptr null, i32 1) to i64)) ; 3 vertices
  %idxc = call ptr @lml_alloc_zero(i64 3600) ; 300 * 3 indices
  %ok_c0 = icmp ne ptr %Pc, null
  %ok_c1 = icmp ne ptr %idxc, null
  %ok_c = and i1 %ok_c0, %ok_c1
  call void @c_check(i1 %ok_c)
  br i1 %ok_c, label %init_coinc, label %done

init_coinc:
  %pc0 = getelementptr float, ptr %Pc, i64 0
  %pc1 = getelementptr float, ptr %Pc, i64 1
  %pc2 = getelementptr float, ptr %Pc, i64 2
  %pc3 = getelementptr float, ptr %Pc, i64 3
  %pc4 = getelementptr float, ptr %Pc, i64 4
  %pc5 = getelementptr float, ptr %Pc, i64 5
  %pc6 = getelementptr float, ptr %Pc, i64 6
  %pc7 = getelementptr float, ptr %Pc, i64 7
  %pc8 = getelementptr float, ptr %Pc, i64 8
  store float -1.0, ptr %pc0, align 4
  store float -1.0, ptr %pc1, align 4
  store float 0.0, ptr %pc2, align 4
  store float 1.0, ptr %pc3, align 4
  store float -1.0, ptr %pc4, align 4
  store float 0.0, ptr %pc5, align 4
  store float 0.0, ptr %pc6, align 4
  store float 1.0, ptr %pc7, align 4
  store float 0.0, ptr %pc8, align 4
  br label %fill_coinc

fill_coinc:
  %ci = phi i32 [ 0, %init_coinc ], [ %ci1, %fill_coinc ]
  %cb = mul i32 %ci, 3
  %cb64 = sext i32 %cb to i64
  %cip0 = getelementptr i32, ptr %idxc, i64 %cb64
  %cip1 = getelementptr i32, ptr %cip0, i64 1
  %cip2 = getelementptr i32, ptr %cip0, i64 2
  store i32 0, ptr %cip0, align 4
  store i32 1, ptr %cip1, align 4
  store i32 2, ptr %cip2, align 4
  %ci1 = add i32 %ci, 1
  %cmore = icmp slt i32 %ci1, 300
  br i1 %cmore, label %fill_coinc, label %build_coinc

build_coinc:
  store i32 3, ptr %m0, align 4
  store i32 300, ptr %m1, align 4
  store ptr %Pc, ptr %m2, align 8
  store ptr %idxc, ptr %m5, align 8
  %brcc = call i32 @pbrt_bvh_build(ptr %bvh, ptr %mesh, i32 1)
  %brcc_ok = icmp ne i32 %brcc, 0
  call void @c_check(i1 %brcc_ok)
  %roc = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 2.0)
  %hc = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %roc, %struct.Vec3f %rd, float 10.0, ptr %si)
  %hc_ok = icmp eq i32 %hc, 1
  call void @c_check(i1 %hc_ok)
  call void @pbrt_bvh_free(ptr %bvh)
  call void @lml_free(ptr %Pc)
  call void @lml_free(ptr %idxc)
  br label %done

fail_a:
  call void @lml_free(ptr %P)
  call void @lml_free(ptr %idx)
  br label %done

done:
  call void @c_end()
  ret void
}

@n_growth = private unnamed_addr constant [28 x i8] c"core/reg_mbvh8_stack_growth\00", align 1

; 0x1090849 encodes a balanced eight-leaf tree with X splits. With +0
; in X the traversal follows lane 0 first, leaving 7 * 40 siblings on
; the stack. A zero split code would visit the chain last at each node.
@wide_node = private constant %struct.MBVH8Node {
  [3 x float] [float -2.0, float -2.0, float -2.0], i32 255,
  [3 x float] [float 1.0, float 1.0, float 1.0], i32 17369161,
  [2 x <8 x i8>] [<8 x i8> zeroinitializer, <8 x i8> splat (i8 4)],
  [2 x <8 x i8>] [<8 x i8> zeroinitializer, <8 x i8> splat (i8 4)],
  [2 x <8 x i8>] [<8 x i8> zeroinitializer, <8 x i8> <i8 5, i8 4, i8 4, i8 4, i8 4, i8 4, i8 4, i8 4>],
  [8 x i32] [i32 0, i32 40, i32 40, i32 40, i32 40, i32 40, i32 40, i32 40],
  [8 x i16] [i16 1, i16 1, i16 1, i16 1, i16 1, i16 1, i16 1, i16 1]
}, align 64

define internal void @test_mbvh8_stack_growth() nounwind {
entry:
  %nodes = alloca [43 x %struct.MBVH8Node], align 64
  %pack = alloca %struct.MBVH8Pack, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %prim = alloca [2 x %struct.BVHPrimRef], align 8
  %sphere = alloca [2 x %struct.PbrtShape], align 32
  %si = alloca %struct.SurfaceInteraction, align 16
  call void @c_begin(ptr @n_growth)
  store %struct.PbrtShape zeroinitializer, ptr %sphere
  %xf = getelementptr %struct.PbrtShape, ptr %sphere, i64 0, i32 1
  call void @pbrt_xform_identity(ptr %xf)
  %radius = getelementptr %struct.PbrtShape, ptr %sphere, i64 0, i32 2
  %lo = getelementptr %struct.PbrtShape, ptr %sphere, i64 0, i32 3
  %hi = getelementptr %struct.PbrtShape, ptr %sphere, i64 0, i32 4
  %phi = getelementptr %struct.PbrtShape, ptr %sphere, i64 0, i32 5
  store float 1.0, ptr %radius
  store float -1.0, ptr %lo
  store float 1.0, ptr %hi
  store float f0x40C90FDB, ptr %phi
  ; Concentric spheres at the origin. The terminal leaf hits the smaller
  ; one at 4.5 before any pending sibling can supply the nearer hit at 4.
  %outer = load %struct.PbrtShape, ptr %sphere, align 32
  %inner0 = insertvalue %struct.PbrtShape %outer, float 0.5, 2
  %inner1 = insertvalue %struct.PbrtShape %inner0, float -0.5, 3
  %inner = insertvalue %struct.PbrtShape %inner1, float 0.5, 4
  %small = getelementptr %struct.PbrtShape, ptr %sphere, i64 1
  store %struct.PbrtShape %inner, ptr %small, align 16
  %prim1 = getelementptr %struct.BVHPrimRef, ptr %prim, i64 1
  store %struct.BVHPrimRef { i32 -1, i32 0 }, ptr %prim
  store %struct.BVHPrimRef { i32 -1, i32 1 }, ptr %prim1
  store %struct.PbrtBVH zeroinitializer, ptr %bvh
  %count = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %prims = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %shapes = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  store ptr %pack, ptr %bvh
  store i32 -43, ptr %count
  store ptr %prim, ptr %prims
  store ptr %sphere, ptr %shapes
  store %struct.MBVH8Pack zeroinitializer, ptr %pack
  %base = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 1
  %flags = getelementptr %struct.MBVH8Pack, ptr %pack, i64 0, i32 22
  store ptr %nodes, ptr %base
  %wide = load %struct.MBVH8Node, ptr @wide_node, align 64
  br label %build

build:
  %i = phi i32 [ 0, %entry ], [ %next, %build ]
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, 40
  %child = select i1 %done, i32 42, i32 %next
  %node = insertvalue %struct.MBVH8Node %wide, i32 %child, 7, 0
  %dst = getelementptr %struct.MBVH8Node, ptr %nodes, i32 %i
  store %struct.MBVH8Node %node, ptr %dst, align 64
  br i1 %done, label %setup, label %build

setup:
  ; Empty siblings point to node 40. Nodes 41 and 42 are generic leaves.
  %empty = getelementptr %struct.MBVH8Node, ptr %nodes, i64 40
  store %struct.MBVH8Node zeroinitializer, ptr %empty, align 64
  %leaf = getelementptr %struct.MBVH8Node, ptr %nodes, i64 41
  %one = insertvalue %struct.MBVH8Node %wide, i32 1, 1
  %target = insertvalue %struct.MBVH8Node %one, i16 32769, 8, 0
  store %struct.MBVH8Node %target, ptr %leaf, align 64
  %last_leaf = getelementptr %struct.MBVH8Node, ptr %nodes, i64 42
  %far = insertvalue %struct.MBVH8Node %target, i32 1, 7, 0
  store %struct.MBVH8Node %far, ptr %last_leaf, align 64
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  br label %trace

trace:
  ; Move the nearer sphere through all 280 deferred slots in both traversal
  ; variants, including the entries copied at each of the two growths.
  %case = phi i32 [ 0, %setup ], [ %inc, %trace ]
  %tri = and i32 %case, 1
  store i32 %tri, ptr %flags
  %pair = lshr i32 %case, 1
  %level = udiv i32 %pair, 7
  %offset = urem i32 %pair, 7
  %lane = add i32 %offset, 1
  %slot = getelementptr %struct.MBVH8Node, ptr %nodes, i32 %level, i32 7, i32 %lane
  store i32 41, ptr %slot
  store %struct.SurfaceInteraction zeroinitializer, ptr %si
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %si)
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp
  ; v4 returns the midpoint of [3.999988, 4.0000114], one ULP below 4.
  %ok_t = fcmp oeq float %t, f0x407FFFFF
  %ok_h = icmp eq i32 %hit, 1
  call void @c_check(i1 %ok_h)
  call void @c_check(i1 %ok_t)
  %facep = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %face = load i32, ptr %facep, align 4
  %nearest = icmp eq i32 %face, 0
  call void @c_check(i1 %nearest)
  ; Only the pending sphere is within the shadow segment.
  %shadow = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 4.25)
  %ok_s = icmp eq i32 %shadow, 1
  call void @c_check(i1 %ok_s)
  store i32 40, ptr %slot
  %miss = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 4.25)
  %short = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 4.25, ptr %si)
  %clipped = icmp eq i32 %short, 0
  call void @c_check(i1 %clipped)
  %ok_m = icmp eq i32 %miss, 0
  call void @c_check(i1 %ok_m)
  %inc = add i32 %case, 1
  %last = icmp eq i32 %inc, 560
  br i1 %last, label %end, label %trace

end:
  call void @c_end()
  ret void
}

; v4 BVHLightSampler probes: x, y, power, one u per leaf and expected PMF.
%TreeProbe = type { float, float, float, float, float }
@tree_split = private constant [3 x %TreeProbe] [
  %TreeProbe { float -3.0, float -5.0, float 1.0, float f0x3BA3D70A, float f0x3C478980 },
  %TreeProbe { float -4.0, float -4.0, float 100.0, float f0x3F000000, float f0x3F7AC43F },
  %TreeProbe { float 4.0, float -6.0, float 1.0, float f0x3C83126F, float f0x3C0766B2 }]
; Different X/Y spans avoid an FMA-sensitive split cost tie.
@tree_partition = private constant [6 x %TreeProbe] [
  %TreeProbe { float 1.0, float -6.0, float 1.0, float f0x3851B717, float f0x390FB446 },
  %TreeProbe { float -3.0, float 4.0, float 1000.0, float f0x3F400000, float f0x3EED6ACB },
  %TreeProbe { float -2.0, float 2.0, float 5.0, float f0x3F08B439, float f0x3BB799E8 },
  %TreeProbe { float -3.0, float -2.0, float 1000.0, float f0x3E800000, float f0x3F075DD8 },
  %TreeProbe { float 0.0, float -4.0, float 2.0, float f0x39D1B717, float f0x3A134C00 },
  %TreeProbe { float 6.0, float -4.0, float 10.0, float f0x3A9D4952, float f0x3A9F8097 }]
@tree_compact = private constant [4 x %TreeProbe] [
  %TreeProbe { float 0.0, float 0.0, float 1.0, float f0x3F000000, float f0x3F6D55E1 },
  %TreeProbe { float f0x3D4CCCCD, float 0.0, float 1.0, float f0x3F733333, float f0x3D9550F9 },
  %TreeProbe { float 999.0, float 0.0, float 1.0, float 0.0, float 0.0 },
  %TreeProbe { float 1000.0, float 0.0, float 1.0, float 0.0, float 0.0 }]

define internal void @check_tree_probes(ptr %data, i32 %count, i32 %checks, %struct.Vec3f %p) nounwind {
entry:
  %lights = alloca [6 x %struct.PbrtLight], align 16
  %ls = alloca %struct.PbrtLightSampler, align 8
  %pmf = alloca float, align 4
  store [6 x %struct.PbrtLight] zeroinitializer, ptr %lights, align 16
  %white = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  br label %init
init:
  %i = phi i32 [ 0, %entry ], [ %next, %init ]
  %light = getelementptr %struct.PbrtLight, ptr %lights, i32 %i
  %rgb = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 2
  %scale = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 3
  %pos = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 4
  %row = getelementptr %TreeProbe, ptr %data, i32 %i
  %v = load %TreeProbe, ptr %row, align 4
  %x = extractvalue %TreeProbe %v, 0
  %y = extractvalue %TreeProbe %v, 1
  %s = extractvalue %TreeProbe %v, 2
  %xy = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float 0.0)
  store %struct.Vec3f %white, ptr %rgb, align 4
  store float %s, ptr %scale, align 4
  store %struct.Vec3f %xy, ptr %pos, align 4
  call void @pbrt_light_preprocess(ptr %light, ptr null, %struct.Bounds3f zeroinitializer)
  %next = add i32 %i, 1
  %ready = icmp eq i32 %next, %count
  br i1 %ready, label %build, label %init
build:
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lights, i32 %count, ptr null)
  br label %probe
probe:
  %j = phi i32 [ 0, %build ], [ %inc, %probe ]
  %qp = getelementptr %TreeProbe, ptr %data, i32 %j
  %q = load %TreeProbe, ptr %qp, align 4
  %u = extractvalue %TreeProbe %q, 3
  %expected = extractvalue %TreeProbe %q, 4
  %id = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, float %u, ptr %pmf)
  %selected = icmp eq i32 %id, %j
  call void @c_check(i1 %selected)
  %forward = load float, ptr %pmf, align 4
  %reverse = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, i32 %j)
  %a = call i1 @c_ex_close(float %forward, float %expected)
  %b = call i1 @c_ex_close(float %reverse, float %expected)
  call void @c_check(i1 %a)
  call void @c_check(i1 %b)
  %inc = add i32 %j, 1
  %done = icmp eq i32 %inc, %checks
  br i1 %done, label %end, label %probe
end:
  call void @pbrt_light_sampler_free(ptr %ls)
  ret void
}

%struct.LightSiblingPair = type {
  <2 x float>, <2 x float>, <2 x float>, <2 x float>,
  <2 x float>, <2 x float>, <2 x float>, <2 x float>,
  <2 x float>, <2 x float>, <2 x float>, <2 x float>,
  <2 x float>, i32, i32, [4 x i32]
}

; Heap-allocated LightBVH payload stored behind PbrtLightSampler field 4 (preserves PbrtLightSampler ABI):
declare %struct.Vec3f @pbrt_octahedral_decode(i32) nounwind memory(none)
@triangle_light_pts = private constant [3 x %struct.Vec3f] [
  %struct.Vec3f zeroinitializer,
  %struct.Vec3f { float 13.0, float 0.0, float -23.0 },
  %struct.Vec3f { float 0.0, float 1.0, float -5.0 }
]
@triangle_light_idx = private constant [3 x i32] [i32 0, i32 1, i32 2]

; The normal (23, 65, 13) is close to an octahedral quantization boundary.
; A rounded reciprocal moves its Y code from 53855 to 53856 in FP32.
define internal void @check_triangle_light_axis() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 16
  %lights = alloca [2 x %struct.PbrtLight], align 16
  %ls = alloca %struct.PbrtLightSampler, align 8
  store %struct.PbrtTriMesh { i32 3, i32 1, ptr @triangle_light_pts, ptr null, ptr null, ptr @triangle_light_idx, i32 0, i32 0, i32 0, i32 0, i32 0, i32 0 }, ptr %mesh, align 16
  %l0 = insertvalue %struct.PbrtLight zeroinitializer, i32 3, 0
  %l1 = insertvalue %struct.PbrtLight %l0, %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, 2
  %l2 = insertvalue %struct.PbrtLight %l1, float 1.0, 3
  store %struct.PbrtLight %l2, ptr %lights, align 16
  call void @pbrt_light_preprocess(ptr %lights, ptr %mesh, %struct.Bounds3f zeroinitializer)
  %light = load %struct.PbrtLight, ptr %lights, align 16
  %other = getelementptr %struct.PbrtLight, ptr %lights, i32 1
  store %struct.PbrtLight %light, ptr %other, align 4
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lights, i32 2, ptr %mesh)
  %slot = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 4
  %tree = load ptr, ptr %slot, align 8
  %have = icmp ne ptr %tree, null
  call void @c_check(i1 %have)
  br i1 %have, label %load, label %done
load:
  %pairs = load ptr, ptr %tree, align 8
  %built = icmp ne ptr %pairs, null
  call void @c_check(i1 %built)
  br i1 %built, label %check, label %done
check:
  %expected = call %struct.Vec3f @pbrt_octahedral_decode(i32 3529481509)
  %ey = extractvalue %struct.Vec3f %expected, 1
  %yp = getelementptr %struct.LightSiblingPair, ptr %pairs, i64 0, i32 6
  %y = load float, ptr %yp, align 4
  %same = fcmp oeq float %ey, %y
  call void @c_check(i1 %same)
  br label %done
done:
  call void @pbrt_light_sampler_free(ptr %ls)
  ret void
}

@n_tree_order = private constant [25 x i8] c"core/light_tree_ordering\00"
@n_tree_quant = private constant [26 x i8] c"core/light_tree_quantized\00"
define internal void @check_receiver_pmf(ptr captures(none) %ls, %struct.Vec3f %p, %struct.Vec3f %n, i32 %expected_id, float %expected) nounwind {
entry:
  %pmf = alloca float, align 4
  %id = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, float 0.5, ptr %pmf)
  %sampled = load float, ptr %pmf, align 4
  %evaluated = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, i32 %expected_id)
  %selected = icmp eq i32 %id, %expected_id
  %reference = fcmp oeq float %sampled, %expected
  %matching = fcmp oeq float %evaluated, %sampled
  call void @c_check(i1 %selected)
  call void @c_check(i1 %reference)
  call void @c_check(i1 %matching)
  ret void
}

; The light tree merges triangle normals (12,1,4) and (-12,1,4).
; The rotation and normalization order places the x code just below 32768.
@cone_points = private constant [9 x %struct.Vec3f] [
  %struct.Vec3f { float 0.0, float 6.0, float 0.0 },
  %struct.Vec3f { float 0.0, float 2.0, float 1.0 },
  %struct.Vec3f { float 1.0, float -6.0, float 0.0 },
  %struct.Vec3f { float 0.0, float -4.0, float 2.0 },
  %struct.Vec3f { float 0.0, float -8.0, float 3.0 },
  %struct.Vec3f { float 1.0, float 8.0, float 2.0 },
  %struct.Vec3f { float 0.0, float 2.0, float 32.0 },
  %struct.Vec3f { float 0.0, float -2.0, float 33.0 },
  %struct.Vec3f { float 1.0, float 2.0, float 32.0 }
]
@cone_idx = private constant [9 x i32] [i32 0, i32 1, i32 2, i32 3, i32 4, i32 5, i32 6, i32 7, i32 8]
define internal void @check_area_cone_pmf() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 16
  %lights = alloca [3 x %struct.PbrtLight], align 32
  %source = alloca %struct.PbrtEmission, align 16
  %ls = alloca %struct.PbrtLightSampler, align 16
  store %struct.PbrtTriMesh { i32 9, i32 3, ptr @cone_points, ptr null, ptr null, ptr @cone_idx, i32 0, i32 0, i32 0, i32 0, i32 0, i32 0 }, ptr %mesh, align 16
  store %struct.PbrtEmission zeroinitializer, ptr %source, align 16
  %peak = getelementptr %struct.PbrtEmission, ptr %source, i64 0, i32 3
  store float 1.0, ptr %peak, align 4
  %area = insertvalue %struct.PbrtLight zeroinitializer, i32 3, 0
  %unit = insertvalue %struct.PbrtLight %area, float 1.0, 3
  %mode = insertvalue %struct.PbrtLight %unit, i32 2, 17
  %emitter = insertvalue %struct.PbrtLight %mode, ptr %source, 18
  br label %init
init:
  %i = phi i32 [ 0, %entry ], [ %next, %init ]
  %light = getelementptr %struct.PbrtLight, ptr %lights, i32 %i
  %face = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 7
  store %struct.PbrtLight %emitter, ptr %light, align 16
  store i32 %i, ptr %face, align 4
  call void @pbrt_light_preprocess(ptr %light, ptr %mesh, %struct.Bounds3f zeroinitializer)
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, 3
  br i1 %more, label %init, label %setup
setup:
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lights, i32 3, ptr %mesh)
  %slot = getelementptr %struct.PbrtLightSampler, ptr %ls, i64 0, i32 4
  %tree = load ptr, ptr %slot, align 8
  %have = icmp ne ptr %tree, null
  call void @c_check(i1 %have)
  br i1 %have, label %load, label %done
load:
  %pairs = load ptr, ptr %tree, align 8
  %built = icmp ne ptr %pairs, null
  call void @c_check(i1 %built)
  br i1 %built, label %check, label %done
check:
  %axis = call %struct.Vec3f @pbrt_octahedral_decode(i32 2576973823)
  %ex = extractvalue %struct.Vec3f %axis, 0
  %xp = getelementptr %struct.LightSiblingPair, ptr %pairs, i64 0, i32 5
  %x = load float, ptr %xp, align 4
  %same = fcmp oeq float %ex, %x
  call void @c_check(i1 %same)
  %p = call %struct.Vec3f @pbrt_vec3_make(float -240.0, float 0.0, float 48.0)
  call void @check_receiver_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, i32 1, float f0x3F7CF59D)
  br label %done
done:
  call void @pbrt_light_sampler_free(ptr %ls)
  ret void
}

; Three equally bright point lights and CPU v4 light-tree probabilities.
define internal void @check_directional_pmf() nounwind {
entry:
  %lights = alloca [6 x %struct.PbrtLight], align 32
  %source = alloca %struct.PbrtEmission, align 16
  %ls = alloca %struct.PbrtLightSampler, align 16
  %pmf = alloca float, align 4
  store [6 x %struct.PbrtLight] zeroinitializer, ptr %lights, align 32
  store %struct.PbrtEmission zeroinitializer, ptr %source, align 16
  %peak = getelementptr %struct.PbrtEmission, ptr %source, i64 0, i32 3
  store float 1.0, ptr %peak, align 4
  %a = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 2.0, float 0.0)
  %b = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 3.0, float -2.0)
  %c = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 3.0, float -1.0)
  br label %init
init:
  %i = phi i32 [ 0, %entry ], [ %next, %init ]
  %first = icmp eq i32 %i, 0
  %last = icmp eq i32 %i, 2
  %bc = select i1 %last, %struct.Vec3f %c, %struct.Vec3f %b
  %position = select i1 %first, %struct.Vec3f %a, %struct.Vec3f %bc
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i32 %i
  %scale = getelementptr %struct.PbrtLight, ptr %lt, i32 0, i32 3
  %pos = getelementptr %struct.PbrtLight, ptr %lt, i32 0, i32 4
  %mode = getelementptr %struct.PbrtLight, ptr %lt, i32 0, i32 17
  %data = getelementptr %struct.PbrtLight, ptr %lt, i32 0, i32 18
  store float 1.0, ptr %scale, align 4
  store %struct.Vec3f %position, ptr %pos, align 4
  store i32 2, ptr %mode, align 4
  store ptr %source, ptr %data, align 8
  %next = add i32 %i, 1
  br i1 %last, label %sample, label %init
sample:
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lights, i32 3, ptr null)
  %p = call %struct.Vec3f @pbrt_vec3_make(float -0.875, float -0.75, float 1.125)
  %v = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float -4.0, float 12.0)
  %n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v)
  ; Preserve the normal even when its squared length rounds to zero.
  %raw = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float -0.75, float 0.5)
  %tiny = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float f0x17800000, float 0.0)
  call void @check_receiver_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, i32 1, float f0x3E6AA2C8)
  call void @check_receiver_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %raw, i32 1, float f0x3E3E86DD)
  call void @check_receiver_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, i32 0, float f0x3F07EBA1)
  call void @check_receiver_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %tiny, i32 2, float f0x3F240646)
  call void @pbrt_light_sampler_free(ptr %ls)

  ; UniformLightSampler computes 1.f / count before promotion.
  call void @pbrt_light_sampler_init(ptr %ls, i32 0, ptr %lights, i32 3, ptr null)
  %uid = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, float 0.5, ptr %pmf)
  %us = load float, ptr %pmf, align 4
  %up = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, i32 1)
  %uid_ok = icmp eq i32 %uid, 1
  %us_ok = fcmp oeq float %us, f0x3EAAAAAB
  %up_ok = fcmp oeq float %up, %us
  call void @c_check(i1 %uid_ok)
  call void @c_check(i1 %us_ok)
  call void @c_check(i1 %up_ok)
  call void @pbrt_light_sampler_free(ptr %ls)

  ; With just one bounded leaf, a black neighbor is never selectable. A
  ; surface at the point light itself also rejects the only remaining leaf.
  %black_scale = getelementptr %struct.PbrtLight, ptr %lights, i32 1, i32 3
  %black_pos = getelementptr %struct.PbrtLight, ptr %lights, i32 1, i32 4
  store float 0.0, ptr %black_scale, align 4
  store %struct.Vec3f %a, ptr %black_pos, align 4
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lights, i32 2, ptr null)
  call void @check_receiver_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, i32 0, float 1.0)
  %black = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, i32 1)
  %inactive = fcmp oeq float %black, 0.0
  call void @c_check(i1 %inactive)
  %id0 = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %a, %struct.Vec3f %n, float 0.5, ptr %pmf)
  %none = icmp eq i32 %id0, -1
  call void @c_check(i1 %none)
  %rejected = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %a, %struct.Vec3f %n, i32 0)
  %excluded = fcmp oeq float %rejected, 0.0
  call void @c_check(i1 %excluded)
  call void @pbrt_light_sampler_free(ptr %ls)

  ; BVH and exhaustive sampling divide the mass of the unbounded group
  ; among five distant lights. A single reciprocal rounds differently.
  %point = load %struct.PbrtLight, ptr %lights, align 32
  br label %distant
distant:
  %di = phi i32 [ 1, %sample ], [ %di1, %distant ]
  %dlight = getelementptr %struct.PbrtLight, ptr %lights, i32 %di
  store %struct.PbrtLight %point, ptr %dlight, align 4
  store i32 2, ptr %dlight, align 4
  %di1 = add i32 %di, 1
  %dm = icmp slt i32 %di1, 6
  br i1 %dm, label %distant, label %mixed
mixed:
  %kind = phi i32 [ 2, %distant ], [ 3, %mixed ]
  call void @pbrt_light_sampler_init(ptr %ls, i32 %kind, ptr %lights, i32 6, ptr null)
  %index = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, float 0.25, ptr %pmf)
  %index_ok = icmp eq i32 %index, 2
  call void @c_check(i1 %index_ok)
  %group = fdiv float 5.0, 6.0
  %expected = fdiv float %group, 5.0
  %sampled = load float, ptr %pmf, align 4
  %mass_ok = fcmp oeq float %sampled, %expected
  call void @c_check(i1 %mass_ok)
  %reverse = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %p, %struct.Vec3f %n, i32 %index)
  %reverse_ok = fcmp oeq float %sampled, %reverse
  call void @c_check(i1 %reverse_ok)
  call void @pbrt_light_sampler_free(ptr %ls)
  %again = icmp eq i32 %kind, 2
  br i1 %again, label %mixed, label %done
done:
  ret void
}

%struct.PiecewiseConstant2D = type {
  i32, i32, float, float, ptr, ptr, ptr, float, i32, ptr, ptr, ptr, ptr
}
declare i32 @pbrt_pc2d_init(ptr, ptr, i32, i32)
declare void @pbrt_pc2d_free(ptr)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)
@n_sky_pdf = private unnamed_addr constant [18 x i8] c"core/infinite_pdf\00"

; The pole maps to texel (1, 1). Normalizing the direction again would
; move the lookup into the black texel to the left.
define internal void @check_infinite_pdf() nounwind {
entry:
  %lt = alloca %struct.PbrtLight, align 32
  %dist = alloca %struct.PiecewiseConstant2D, align 16
  %pixels = alloca [4 x float], align 16
  %pos = alloca float, align 4
  %dir = alloca float, align 4
  store [4 x float] [float 0.0, float 0.0, float 0.0, float 1.0], ptr %pixels, align 16
  %init = call i32 @pbrt_pc2d_init(ptr %dist, ptr %pixels, i32 2, i32 2)
  %ok = icmp ne i32 %init, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %ready, label %done
ready:
  store %struct.PbrtLight zeroinitializer, ptr %lt, align 32
  store i32 5, ptr %lt, align 4
  %xf = getelementptr %struct.PbrtLight, ptr %lt, i32 0, i32 1
  %full = getelementptr %struct.PbrtLight, ptr %lt, i32 0, i32 12
  %comp = getelementptr %struct.PbrtLight, ptr %lt, i32 0, i32 13
  call void @pbrt_xform_identity(ptr %xf)
  store ptr %dist, ptr %full, align 8
  store ptr %dist, ptr %comp, align 8
  %wi = call %struct.Vec3f @pbrt_vec3_make(float -0.00048828125, float 0.0, float 1.0)
  %ray = call %struct.Vec3f @pbrt_vec3_make(float 0.00048828125, float 0.0, float -1.0)
  %f = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi, i32 0, %struct.Vec2f zeroinitializer)
  %c = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi, i32 1, %struct.Vec2f zeroinitializer)
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %ray, i32 0, ptr %pos, ptr %dir, %struct.Vec2f zeroinitializer)
  %e = load float, ptr %dir, align 4
  %positive = fcmp ogt float %f, 0.0
  %same = fcmp oeq float %c, %f
  %reverse = fcmp oeq float %e, %f
  call void @c_check(i1 %positive)
  call void @c_check(i1 %same)
  call void @c_check(i1 %reverse)
  %image = call float @pbrt_light_infinite_origin_pdf(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi)
  %image_ok = fcmp oeq float %image, %f
  call void @c_check(i1 %image_ok)
  store i32 4, ptr %lt, align 4
  %uniform = call float @pbrt_light_infinite_origin_pdf(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi)
  %uncompensated = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi, i32 0, %struct.Vec2f zeroinitializer)
  %uniform_ok = fcmp oeq float %uniform, %uncompensated
  call void @c_check(i1 %uniform_ok)
  call void @pbrt_pc2d_free(ptr %dist)
  br label %done
done:
  ret void
}

declare float @pbrt_pc2d_pdf(ptr, %struct.Vec2f)

; The two 2^-53 texels each round away in a left-to-right double sum.
; Grouping the last row first changes the compensated PDF in both precisions.
define internal void @check_infinite_average() nounwind {
entry:
  %light = alloca %struct.PbrtLight, align 32
  %img = alloca %struct.PbrtImage, align 8
  %rc = call i32 @lml_img_init(ptr %img, i32 2, i32 2, i32 3, i32 2, i32 0)
  %ok = icmp ne i32 %rc, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %init, label %end
init:
  %ulp = fdiv float 1.0, 16777216.0
  %bright = fadd float 0.5, %ulp
  %tiny = fdiv float 1.0, 9007199254740992.0
  br label %fill
fill:
  %ch = phi i32 [ 0, %init ], [ %next, %fill ]
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 %ch, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 %ch, float %bright)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 %ch, float %tiny)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 %ch, float %tiny)
  %next = add i32 %ch, 1
  %more = icmp ult i32 %next, 3
  br i1 %more, label %fill, label %prepare
prepare:
  store %struct.PbrtLight zeroinitializer, ptr %light, align 32
  store i32 5, ptr %light
  %aux = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  store ptr %img, ptr %aux
  call void @pbrt_light_preprocess(ptr %light, ptr null, %struct.Bounds3f zeroinitializer)
  %cp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  %comp = load ptr, ptr %cp
  %pdf = call float @pbrt_pc2d_pdf(ptr %comp, %struct.Vec2f { float 0.75, float 0.25 })
  %sum = fadd float 1.0, %bright
  %avg = fmul float 0.25, %sum
  %left = fsub float 1.0, %avg
  %right = fsub float %bright, %avg
  %both = fadd float %left, %right
  %integral = fmul float 0.25, %both
  %want = fdiv float %right, %integral
  %eq = fcmp oeq float %pdf, %want
  call void @c_check(i1 %eq)
  call void @pbrt_light_free(ptr %light)
  call void @lml_img_free(ptr %img)
  br label %end
end:
  ret void
}

define internal void @test_light_tree_probes() nounwind {
entry:
  ; Skip the cheaper X bucket 0; scan from both ends when partitioning.
  call void @c_begin(ptr @n_tree_order)
  %p = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 2.0)
  call void @check_tree_probes(ptr @tree_split, i32 3, i32 3, %struct.Vec3f %p)
  call void @check_tree_probes(ptr @tree_partition, i32 6, i32 6, %struct.Vec3f %p)
  call void @c_end()
  ; Collinear points force equal splitting; far lights set the 16-bit grid.
  call void @c_begin(ptr @n_sky_pdf)
  call void @check_infinite_pdf()
  call void @check_infinite_average()
  call void @c_end()
  call void @c_begin(ptr @n_tree_quant)
  call void @check_directional_pmf()
  call void @check_triangle_light_axis()
  call void @check_area_cone_pmf()
  %near = call %struct.Vec3f @pbrt_vec3_make(float f0x3CA3D70A, float f0x3C23D70A, float f0x3C23D70A)
  call void @check_tree_probes(ptr @tree_compact, i32 4, i32 2, %struct.Vec3f %near)
  call void @c_end()
  ret void
}

@n_spectral_bounds = private unnamed_addr constant [27 x i8] c"core/spectral_light_bounds\00"
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)

define internal void @test_spectral_light_bounds() nounwind {
entry:
  %lights = alloca [2 x %struct.PbrtLight], align 16
  %ls = alloca %struct.PbrtLightSampler, align 8
  %img = alloca %struct.PbrtImage, align 8
  %pmf = alloca float, align 4
  call void @c_begin(ptr @n_spectral_bounds)
  store [2 x %struct.PbrtLight] zeroinitializer, ptr %lights, align 16
  %pos = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %red = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %blue = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %rgb0 = getelementptr %struct.PbrtLight, ptr %lights, i64 0, i32 2
  %rgb1 = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 2
  %s0 = getelementptr %struct.PbrtLight, ptr %lights, i64 0, i32 3
  %s1 = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 3
  %p0 = getelementptr %struct.PbrtLight, ptr %lights, i64 0, i32 4
  %p1 = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 4
  %l1 = getelementptr %struct.PbrtLight, ptr %lights, i64 1
  store %struct.Vec3f %red, ptr %rgb0, align 4
  store %struct.Vec3f %blue, ptr %rgb1, align 4
  store float 1.0, ptr %s0, align 4
  store float 1.0, ptr %s1, align 4
  store %struct.Vec3f %pos, ptr %p0, align 4
  store %struct.Vec3f %pos, ptr %p1, align 4
  call void @pbrt_light_preprocess(ptr %lights, ptr null, %struct.Bounds3f zeroinitializer)
  call void @pbrt_light_preprocess(ptr %l1, ptr null, %struct.Bounds3f zeroinitializer)
  ; v4 PointLight::Bounds phi ratio for two co-located sRGB primaries.
  br label %sampler
sampler:
  %kind = phi i32 [ 2, %entry ], [ 3, %sampler ]
  call void @pbrt_light_sampler_init(ptr %ls, i32 %kind, ptr %lights, i32 2, ptr null)
  %r = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 0)
  %ok = call i1 @c_ex_close(float %r, float f0x3F103D11)
  call void @c_check(i1 %ok)
  %sel = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float 0.125, ptr %pmf)
  %valid = icmp ult i32 %sel, 2
  call void @c_check(i1 %valid)
  %got = load float, ptr %pmf, align 4
  %first = icmp eq i32 %sel, 0
  %blue_prob = fsub float 1.0, f0x3F103D11
  %want = select i1 %first, float f0x3F103D11, float %blue_prob
  %agree = call i1 @c_ex_close(float %got, float %want)
  call void @c_check(i1 %agree)
  call void @pbrt_light_sampler_free(ptr %ls)
  %again = icmp eq i32 %kind, 2
  br i1 %again, label %sampler, label %gonio
gonio:
  ; In reference scan order the low terms after 2^24 each round away.
  %rc = call i32 @lml_img_init(ptr %img, i32 4, i32 1, i32 1, i32 2, i32 0)
  %allocated = icmp ne i32 %rc, 0
  call void @c_check(i1 %allocated)
  br i1 %allocated, label %check_img, label %done
check_img:
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 0, float 16777216.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 2, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 3, i32 0, i32 0, float 1.0)
  %imgp = getelementptr %struct.PbrtLight, ptr %l1, i64 0, i32 11
  store i32 7, ptr %l1, align 4
  store %struct.Vec3f %red, ptr %rgb1, align 4
  store ptr %img, ptr %imgp, align 8
  store float 4194304.0, ptr %s0, align 4
  call void @pbrt_light_preprocess(ptr %l1, ptr null, %struct.Bounds3f zeroinitializer)
  call void @pbrt_light_sampler_init(ptr %ls, i32 3, ptr %lights, i32 2, ptr null)
  %g = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 0)
  %rounds = fcmp oeq float %g, 0.5
  call void @c_check(i1 %rounds)
  call void @pbrt_light_sampler_free(ptr %ls)
  call void @pbrt_light_free(ptr %l1)
  call void @lml_img_free(ptr %img)
  br label %done
done:
  call void @c_end()
  ret void
}

@ex_name = private unnamed_addr constant [23 x i8] c"core/exhaustive_lights\00", align 1

; v4 reservoir, weights 1:0:3. The zero slot advances PCG but cannot win.
define internal void @test_exhaustive_lights() nounwind {
entry:
  %lights = alloca [4 x %struct.PbrtLight], align 16
  %ls = alloca %struct.PbrtLightSampler, align 8
  %pmf = alloca float, align 4
  call void @c_begin(ptr @ex_name)
  store [4 x %struct.PbrtLight] zeroinitializer, ptr %lights, align 16
  %white = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %pos = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  br label %setup
setup:
  %j = phi i32 [ 0, %entry ], [ %j1, %setup ]
  %f2 = getelementptr %struct.PbrtLight, ptr %lights, i32 %j, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %lights, i32 %j, i32 3
  %f4 = getelementptr %struct.PbrtLight, ptr %lights, i32 %j, i32 4
  store %struct.Vec3f %white, ptr %f2, align 4
  %i0 = icmp eq i32 %j, 0
  %i2 = icmp eq i32 %j, 2
  %s0 = select i1 %i0, float 1.0, float 0.0
  %scale = select i1 %i2, float 3.0, float %s0
  store float %scale, ptr %f3, align 4
  store %struct.Vec3f %pos, ptr %f4, align 4
  %j1 = add i32 %j, 1
  %again = icmp slt i32 %j1, 3
  br i1 %again, label %setup, label %init
init:
  call void @pbrt_light_sampler_init(ptr %ls, i32 3, ptr %lights, i32 3, ptr null)
  %p = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f %pos, i32 2)
  %p_ok = call i1 @c_ex_close(float %p, float 0.75)
  call void @c_check(i1 %p_ok)
  br label %sample
sample:
  %i = phi i32 [ 0, %init ], [ %i1, %sample ]
  %num = phi i32 [ 0, %init ], [ %num1, %sample ]
  %bits = phi i64 [ 0, %init ], [ %bits1, %sample ]
  %valid = phi i1 [ true, %init ], [ %ok, %sample ]
  %fi = uitofp i32 %i to float
  %center = fadd float %fi, 0.5
  %u = fdiv float %center, 65536.0
  %id = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f %pos, float %u, ptr %pmf)
  %prob = load float, ptr %pmf, align 4
  %is2 = icmp eq i32 %id, 2
  %is0 = icmp eq i32 %id, 0
  %id_ok = or i1 %is2, %is0
  %expected = select i1 %is2, float 0.75, float 0.25
  %pmf_ok = call i1 @c_ex_close(float %prob, float %expected)
  %both = and i1 %id_ok, %pmf_ok
  %ok = and i1 %valid, %both
  %step = zext i1 %is2 to i32
  %num1 = add i32 %num, %step
  %low = icmp ult i32 %i, 64
  %k = and i32 %i, 63
  %shift = zext i32 %k to i64
  %flag = shl i64 1, %shift
  %write = and i1 %low, %is2
  %mask = select i1 %write, i64 %flag, i64 0
  %bits1 = or i64 %bits, %mask
  %i1 = add i32 %i, 1
  %more = icmp ult i32 %i1, 65536
  br i1 %more, label %sample, label %check
check:
  %nmatch = icmp eq i32 %num1, 49230
  %order = icmp eq i64 %bits1, -5138607660245975557
  call void @c_check(i1 %nmatch)
  call void @c_check(i1 %order)
  call void @c_check(i1 %ok)
  call void @pbrt_light_sampler_free(ptr %ls)
  %black = getelementptr %struct.PbrtLight, ptr %lights, i64 1
  call void @pbrt_light_sampler_init(ptr %ls, i32 3, ptr %black, i32 1, ptr null)
  %miss = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float 0.5, ptr %pmf)
  %empty = icmp eq i32 %miss, -1
  call void @c_check(i1 %empty)
  call void @pbrt_light_sampler_free(ptr %ls)
  %sky = getelementptr %struct.PbrtLight, ptr %lights, i64 3, i32 0
  store i32 4, ptr %sky, align 4
  call void @pbrt_light_sampler_init(ptr %ls, i32 3, ptr %lights, i32 4, ptr null)
  %inf = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float 0.25, ptr %pmf)
  %is_sky = icmp eq i32 %inf, 3
  call void @c_check(i1 %is_sky)
  %mixed = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 2)
  %mixed_ok = call i1 @c_ex_close(float %mixed, float 0.375)
  call void @c_check(i1 %mixed_ok)
  call void @pbrt_light_sampler_free(ptr %ls)

  ; At 2^-22 and 2^-21 units both distances squared are below 1e-12.
  ; v4 keeps the 4:1 importance ratio, both when choosing and querying.
  %near0 = getelementptr %struct.PbrtLight, ptr %lights, i64 0, i32 4
  %near1 = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 4
  %near_scale = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 3
  store float 1.0, ptr %near_scale, align 4
  %pt0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float f0x34800000)
  %pt1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float f0x35000000)
  store %struct.Vec3f %pt0, ptr %near0, align 4
  store %struct.Vec3f %pt1, ptr %near1, align 4
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lights, i32 2, ptr null)
  %near_prob = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 0)
  %near_ok = call i1 @c_ex_close(float %near_prob, float f0x3F4CCCCD)
  call void @c_check(i1 %near_ok)
  %near_id = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float 0.625, ptr %pmf)
  %near_valid = icmp ult i32 %near_id, 2
  call void @c_check(i1 %near_valid)
  %actual_prob = load float, ptr %pmf, align 4
  %near_first = icmp eq i32 %near_id, 0
  %near_want = select i1 %near_first, float f0x3F4CCCCD, float f0x3E4CCCCD
  %near_same = call i1 @c_ex_close(float %actual_prob, float %near_want)
  call void @c_check(i1 %near_same)
  call void @pbrt_light_sampler_free(ptr %ls)
  call void @c_end()
  ret void
}

define internal i1 @c_ex_close(float %a, float %b) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %e = call float @llvm.fabs.f32(float %d)
  %ok = fcmp olt float %e, f0x35800000
  ret i1 %ok
}

; Regression 2 (D3-C2): deep LightBVH trails.
define internal void @test_reg_lightbvh_depth32() nounwind {
entry:
  %ls = alloca %struct.PbrtLightSampler, align 8
  %pmf_s = alloca float, align 4
  call void @c_begin(ptr @n_c8)

  %lszp = getelementptr %struct.PbrtLight, ptr null, i64 40
  %lsz = ptrtoint ptr %lszp to i64
  %lights = call ptr @lml_alloc_zero(i64 %lsz)
  %ok_l = icmp ne ptr %lights, null
  call void @c_check(i1 %ok_l)
  br i1 %ok_l, label %init_wb, label %done

init_wb:
  %bmin = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float -1.0)
  %bmax = call %struct.Vec3f @pbrt_vec3_make(float 1.0e7, float 1.0, float 1.0)
  %wb0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bmin, 0
  %wb = insertvalue %struct.Bounds3f %wb0, %struct.Vec3f %bmax, 1
  %white = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  br label %fill_lt

fill_lt:
  %i = phi i32 [ 0, %init_wb ], [ %i1, %fill_lt ]
  %xl = phi float [ 1.0, %init_wb ], [ %xl_n, %fill_lt ]
  %i64 = sext i32 %i to i64
  %lp = getelementptr %struct.PbrtLight, ptr %lights, i64 %i64
  %f0 = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 0
  %f2 = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 4
  store i32 0, ptr %f0, align 4
  store %struct.Vec3f %white, ptr %f2, align 4
  store float 1.0, ptr %f3, align 4
  %pos = call %struct.Vec3f @pbrt_vec3_make(float %xl, float 0.0, float 0.0)
  store %struct.Vec3f %pos, ptr %f4, align 4
  call void @pbrt_light_preprocess(ptr %lp, ptr null, %struct.Bounds3f %wb)
  %xl_n = fmul float %xl, 1.5
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 40
  br i1 %more, label %fill_lt, label %build_ls

build_ls:
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lights, i32 40, ptr null)
  %qpt = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %sid = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %qpt, %struct.Vec3f zeroinitializer, float 0.375, ptr %pmf_s)
  %sid_lo = icmp sge i32 %sid, 0
  %sid_hi = icmp slt i32 %sid, 40
  %sid_ok = and i1 %sid_lo, %sid_hi
  %spmf = load float, ptr %pmf_s, align 4
  %spmf_ok = fcmp ogt float %spmf, 0.0
  call void @c_check(i1 %sid_ok)
  call void @c_check(i1 %spmf_ok)
  br label %sum_pmf

sum_pmf:
  %j = phi i32 [ 0, %build_ls ], [ %j1, %sum_pmf ]
  %psum = phi float [ 0.0, %build_ls ], [ %psum1, %sum_pmf ]
  %pj = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %qpt, %struct.Vec3f zeroinitializer, i32 %j)
  %pj_ok = fcmp oge float %pj, 0.0
  call void @c_check(i1 %pj_ok)
  %psum1 = fadd float %psum, %pj
  %j1 = add i32 %j, 1
  %jmore = icmp slt i32 %j1, 40
  br i1 %jmore, label %sum_pmf, label %chk_pmf

chk_pmf:
  %dp = fsub float %psum1, 1.0
  %adp = call float @llvm.fabs.f32(float %dp)
  %sum_ok = fcmp olt float %adp, f0x3C23D70A ; 0.01
  call void @c_check(i1 %sum_ok)
  ; Out-of-bounds light index must return 0.0
  %oob = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %qpt, %struct.Vec3f zeroinitializer, i32 40)
  %oob_ok = fcmp oeq float %oob, 0.0
  call void @c_check(i1 %oob_ok)
  call void @pbrt_light_sampler_free(ptr %ls)
  call void @lml_free(ptr %lights)
  br label %done

done:
  call void @c_end()
  ret void
}

@n_layered_streams = private unnamed_addr constant [31 x i8] c"core/layered_reference_streams\00"

; Identity shading frame, seed 0. Explicit left-to-right RNG draw order.
define internal void @test_layered_streams() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  %pdf = alloca float, align 4
  call void @c_begin(ptr @n_layered_streams)
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %count = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 20
  %depth = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 21
  store i32 3, ptr %count, align 4
  store i32 10, ptr %depth, align 4
  store %struct.PbrtPreparedBSDF {
    i32 4, i32 0, float 1.5, float f0x3E99999A,
    %struct.Frame { %struct.Vec3f { float 1.0, float 0.0, float 0.0 },
                    %struct.Vec3f { float 0.0, float 1.0, float 0.0 },
                    %struct.Vec3f { float 0.0, float 0.0, float 1.0 } },
    %struct.Vec3f { float f0x3EB851EC, float f0x3EF5C28F, float f0x3F4CCCCD },
    %struct.TrowbridgeReitz { float f0x3E8A3D71, float f0x3F0A3D71 },
    %struct.TrowbridgeReitz zeroinitializer,
    <4 x float> splat (float f0x3F333333), <4 x float> splat (float f0x3F266666),
    <4 x float> zeroinitializer, ptr null, float 0.25,
    %struct.Vec3f { float f0x3EB851EC, float f0x3EF5C28F, float f0x3F4CCCCD }
  }, ptr %prep, align 16
  %mp = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 11
  store ptr %mat, ptr %mp, align 8
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %wi = call %struct.Vec3f @pbrt_vec3_make(float f0xBEF5C28F, float f0x3EB851EC, float f0x3F4CCCCD)
  %spec = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> zeroinitializer, i32 0, ptr %pdf)
  %f = extractelement <4 x float> %spec, i32 0
  %p = load float, ptr %pdf, align 4
  %f_ok = call i1 @c_ex_close(float %f, float f0x3DBA0961)
  %p_ok = call i1 @c_ex_close(float %p, float f0x3EF55705)
  call void @c_check(i1 %f_ok)
  call void @c_check(i1 %p_ok)
  %bs = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float f0x3F533333, %struct.Vec2f { float 0.0625, float 0.875 }, <4 x float> zeroinitializer, i32 0)
  %density = extractvalue %struct.BSDFSample %bs, 2
  %valid = fcmp ogt float %density, 0.0
  call void @c_check(i1 %valid)
  %x = extractvalue %struct.BSDFSample %bs, 1, 0
  %x_diff = fsub float %x, f0xBF3C35AE
  %x_err = call float @llvm.fabs.f32(float %x_diff)
  %x_ok = fcmp olt float %x_err, f0x37A7C5AC
  call void @c_check(i1 %x_ok)
  %y = extractvalue %struct.BSDFSample %bs, 1, 1
  %y_diff = fsub float %y, f0xBE129B96
  %y_err = call float @llvm.fabs.f32(float %y_diff)
  %y_ok = fcmp olt float %y_err, f0x37A7C5AC
  call void @c_check(i1 %y_ok)
  %z = extractvalue %struct.BSDFSample %bs, 1, 2
  %z_diff = fsub float %z, f0x3F299DD4
  %z_err = call float @llvm.fabs.f32(float %z_diff)
  %z_ok = fcmp olt float %z_err, f0x37A7C5AC
  call void @c_check(i1 %z_ok)
  call void @c_end()
  ret void
}

; CPU v4 reference. Distinguish the estimated PDF from the density of
; a walk that reaches a rough conductor and exits through the dielectric.
define internal void @check_conductor_walk(i32 %d, float %expected) nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  %pdf = alloca float, align 4
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %count = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 20
  %depth = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 21
  store i32 3, ptr %count, align 4
  store i32 %d, ptr %depth, align 4
  store %struct.PbrtPreparedBSDF {
    i32 5, i32 0, float 1.5, float f0x3E99999A,
    %struct.Frame { %struct.Vec3f { float 1.0, float 0.0, float 0.0 },
                    %struct.Vec3f { float 0.0, float 1.0, float 0.0 },
                    %struct.Vec3f { float 0.0, float 0.0, float 1.0 } },
    %struct.Vec3f { float f0x3EB851EC, float f0x3EF5C28F, float f0x3F4CCCCD },
    %struct.TrowbridgeReitz { float f0x3E8A3D71, float f0x3F0A3D71 },
    %struct.TrowbridgeReitz { float f0x3EA3D70A, float f0x3EF5C28F },
    <4 x float> splat (float f0x3E4CCCCD), <4 x float> splat (float 3.0),
    <4 x float> splat (float f0x3F266666), ptr null, float 0.25,
    %struct.Vec3f { float f0x3EB851EC, float f0x3EF5C28F, float f0x3F4CCCCD }
  }, ptr %prep, align 16
  %mp = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 11
  store ptr %mat, ptr %mp, align 8
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %wi = call %struct.Vec3f @pbrt_vec3_make(float f0xBEF5C28F, float f0x3EB851EC, float f0x3F4CCCCD)
  %spec = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> zeroinitializer, i32 0, ptr %pdf)
  %f = extractelement <4 x float> %spec, i32 0
  %p = load float, ptr %pdf, align 4
  %f_ok = call i1 @c_ex_close(float %f, float %expected)
  %p_ok = call i1 @c_ex_close(float %p, float f0x3EA0E4BF)
  call void @c_check(i1 %f_ok)
  call void @c_check(i1 %p_ok)
  %bs = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float f0x3F533333, %struct.Vec2f { float 0.25, float 0.5 }, <4 x float> zeroinitializer, i32 0)
  %density = extractvalue %struct.BSDFSample %bs, 2
  %short = icmp eq i32 %d, 1
  br i1 %short, label %reject, label %accept
reject:
  %none = fcmp oeq float %density, 0.0
  call void @c_check(i1 %none)
  ret void
accept:
  %out = extractvalue %struct.BSDFSample %bs, 0
  %energy = extractelement <4 x float> %out, i32 0
  %x = extractvalue %struct.BSDFSample %bs, 1, 0
  %y = extractvalue %struct.BSDFSample %bs, 1, 1
  %z = extractvalue %struct.BSDFSample %bs, 1, 2
  %x_diff = fsub float %x, f0x3F369F74
  %x_err = call float @llvm.fabs.f32(float %x_diff)
  %x_ok = fcmp olt float %x_err, f0x37A7C5AC
  call void @c_check(i1 %x_ok)
  %y_diff = fsub float %y, f0xBE63FC70
  %y_err = call float @llvm.fabs.f32(float %y_diff)
  %y_ok = fcmp olt float %y_err, f0x37A7C5AC
  call void @c_check(i1 %y_ok)
  %z_diff = fsub float %z, f0x3F2A1B47
  %z_err = call float @llvm.fabs.f32(float %z_diff)
  %z_ok = fcmp olt float %z_err, f0x37A7C5AC
  call void @c_check(i1 %z_ok)
  %energy_diff = fsub float %energy, f0x4059E0D7
  %energy_err = call float @llvm.fabs.f32(float %energy_diff)
  %energy_ok = fcmp olt float %energy_err, f0x37A7C5AC
  call void @c_check(i1 %energy_ok)
  %density_diff = fsub float %density, f0x4024C13F
  %density_err = call float @llvm.fabs.f32(float %density_diff)
  %density_ok = fcmp olt float %density_err, f0x37A7C5AC
  call void @c_check(i1 %density_ok)
  ret void
}

@n_cc_rough = private unnamed_addr constant [32 x i8] c"core/coated_conductor_roughness\00"
; One linear PFM texel equal to 0.25. Six anisotropy settings give six
; unique map entries, exercising the parser's deferred texture selection.
@k_cc_map_path = private unnamed_addr constant [28 x i8] c"build/test_tmp/cc_rough.pfm\00"
@k_cc_map = private unnamed_addr constant [16 x i8] c"Pf\0A1 1\0A-1.0\0A\00\00\80\3E"
@k_cc_rough_path = private unnamed_addr constant [29 x i8] c"build/test_tmp/cc_rough.pbrt\00"
@k_cc_rough = private unnamed_addr constant [1156 x i8] c"WorldBegin\0ATexture \22r\22 \22float\22 \22imagemap\22 \22string filename\22 \22cc_rough.pfm\22\0ATexture \22t\22 \22float\22 \22imagemap\22 \22string filename\22 \22cc_rough.pfm\22 \22float maxanisotropy\22 [1]\0ATexture \22g\22 \22float\22 \22imagemap\22 \22string filename\22 \22cc_rough.pfm\22 \22float maxanisotropy\22 [2]\0ATexture \22u\22 \22float\22 \22imagemap\22 \22string filename\22 \22cc_rough.pfm\22 \22float maxanisotropy\22 [3]\0ATexture \22v\22 \22float\22 \22imagemap\22 \22string filename\22 \22cc_rough.pfm\22 \22float maxanisotropy\22 [4]\0AMaterial \22coatedconductor\22 \22texture thickness\22 \22t\22 \22texture g\22 \22g\22 \22texture interface.roughness\22 \22r\22 \22float interface.vroughness\22 [0.0625] \22float conductor.roughness\22 [0.5625] \22texture conductor.vroughness\22 \22v\22\0AMaterial \22coatedconductor\22 \22texture interface.roughness\22 \22r\22 \22texture conductor.uroughness\22 \22u\22 \22float conductor.vroughness\22 [0.125] \22bool remaproughness\22 false\0ATexture \22bare\22 \22float\22 \22imagemap\22 \22string filename\22 \22cc_rough.pfm\22 \22float maxanisotropy\22 [5]\0AMaterial \22conductor\22 \22texture roughness\22 \22bare\22 \22float vroughness\22 [0.0625]\0ATexture \22smooth\22 \22float\22 \22constant\22 \22float value\22 [0]\0AMaterial \22conductor\22 \22texture roughness\22 \22smooth\22\0AMaterial \22conductor\22 \22float uroughness\22 [0.25] \22float vroughness\22 [0.0625]\0A\00"

; Exercise both fallback axes, a constant override of a texture, and a texture
; override of a constant. A named float texture may have ID zero.
declare i32 @pbrt_mat_is_pure_delta_at(ptr, i32, i32, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, <4 x float>)

; Different declarations of a shared image must keep their own mappings.
@n_image_coords = private unnamed_addr constant [23 x i8] c"core/image_coordinates\00"
@k_image_coords_path = private unnamed_addr constant [27 x i8] c"build/test_tmp/coords.pbrt\00"
@k_image_map_path = private unnamed_addr constant [26 x i8] c"build/test_tmp/coords.pfm\00"
@k_image_coords = private unnamed_addr constant [411 x i8] c"WorldBegin\0ATranslate -1 0 0\0ATexture \22cylindrical\22 \22float\22 \22imagemap\22 \22string filename\22 \22coords.pfm\22 \22string mapping\22 \22cylindrical\22\0ATexture \22spherical\22 \22float\22 \22imagemap\22 \22string filename\22 \22coords.pfm\22 \22string mapping\22 \22spherical\22\0ATexture \22planar\22 \22float\22 \22imagemap\22 \22string filename\22 \22coords.pfm\22 \22string mapping\22 \22planar\22 \22vector3 v1\22 [2 3 -1] \22vector3 v2\22 [3 0 2] \22float udelta\22 [0.25] \22float vdelta\22 [-0.5]\0A\00"

@n_polar = private unnamed_addr constant [19 x i8] c"core/polar_mapping\00"

%struct.ImageMapping = type { %struct.SquareMatrix4, %struct.Vec3f, %struct.Vec3f, i32 }
declare void @pbrt_mat4_identity(ptr)

define internal void @check_mapping_axis(ptr %tex, ptr %kind, %struct.TextureDiffs %d, float %z, float %u) nounwind {
entry:
  %p = insertvalue %struct.Vec3f zeroinitializer, float %z, 2
  %v = fsub float 1.0, %z
  store i32 1, ptr %kind, align 4
  %sphere = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %tex, %struct.Vec3f %p, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %d)
  store i32 2, ptr %kind, align 4
  %cylinder = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %tex, %struct.Vec3f %p, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %d)
  %sphere0 = extractvalue %struct.ImageCoordinates %sphere, 0
  %sphere0_ok = call i1 @c_ex_close(float %sphere0, float %u)
  call void @c_check(i1 %sphere0_ok)
  %sphere1 = extractvalue %struct.ImageCoordinates %sphere, 1
  %sphere1_ok = fcmp oeq float %sphere1, 1.0
  call void @c_check(i1 %sphere1_ok)
  %sphere2 = extractvalue %struct.ImageCoordinates %sphere, 2
  %sphere2_ok = fcmp oeq float %sphere2, 0.0
  call void @c_check(i1 %sphere2_ok)
  %sphere3 = extractvalue %struct.ImageCoordinates %sphere, 3
  %sphere3_ok = fcmp oeq float %sphere3, 0.0
  call void @c_check(i1 %sphere3_ok)
  %sphere4 = extractvalue %struct.ImageCoordinates %sphere, 4
  %sphere4_ok = fcmp oeq float %sphere4, 0.0
  call void @c_check(i1 %sphere4_ok)
  %sphere5 = extractvalue %struct.ImageCoordinates %sphere, 5
  %sphere5_ok = fcmp oeq float %sphere5, 0.0
  call void @c_check(i1 %sphere5_ok)
  %cylinder0 = extractvalue %struct.ImageCoordinates %cylinder, 0
  %cylinder0_ok = call i1 @c_ex_close(float %cylinder0, float 0.5)
  call void @c_check(i1 %cylinder0_ok)
  %cylinder1 = extractvalue %struct.ImageCoordinates %cylinder, 1
  %cylinder1_ok = fcmp oeq float %cylinder1, %v
  call void @c_check(i1 %cylinder1_ok)
  %cylinder2 = extractvalue %struct.ImageCoordinates %cylinder, 2
  %cylinder2_ok = fcmp oeq float %cylinder2, 0.0
  call void @c_check(i1 %cylinder2_ok)
  %cylinder3 = extractvalue %struct.ImageCoordinates %cylinder, 3
  %cylinder3_ok = fcmp oeq float %cylinder3, 3.0
  call void @c_check(i1 %cylinder3_ok)
  %cylinder4 = extractvalue %struct.ImageCoordinates %cylinder, 4
  %cylinder4_ok = fcmp oeq float %cylinder4, 0.0
  call void @c_check(i1 %cylinder4_ok)
  %cylinder5 = extractvalue %struct.ImageCoordinates %cylinder, 5
  %cylinder5_ok = fcmp oeq float %cylinder5, -2.0
  call void @c_check(i1 %cylinder5_ok)
  ret void
}

define internal void @test_polar_mapping() nounwind {
entry:
  %tex = alloca %struct.PbrtTexture, align 32
  %map = alloca %struct.ImageMapping, align 32
  call void @c_begin(ptr @n_polar)
  store %struct.PbrtTexture zeroinitializer, ptr %tex, align 32
  %extra = getelementptr %struct.PbrtTexture, ptr %tex, i64 0, i32 8
  store ptr %map, ptr %extra, align 8
  call void @pbrt_mat4_identity(ptr %map)
  %kind = getelementptr %struct.ImageMapping, ptr %map, i64 0, i32 3
  %d0 = insertvalue %struct.TextureDiffs zeroinitializer, %struct.Vec3f { float 0.0, float 2.0, float 3.0 }, 1
  %d = insertvalue %struct.TextureDiffs %d0, %struct.Vec3f { float 1.0, float -1.0, float -2.0 }, 2
  ; At (0,-1,1), grad(s) = (0,-1,-1)/(2pi) and grad(t) = (1,0,0)/(2pi).
  ; The image lookup reflects the t coordinate after the mapping.
  store i32 1, ptr %kind, align 4
  %c = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %tex, %struct.Vec3f { float 0.0, float -1.0, float 1.0 }, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %d)
  %scale = fdiv float 1.0, f0x40C90FDB
  %sx = fmul float -5.0, %scale
  %sy = fmul float 3.0, %scale
  %c0 = extractvalue %struct.ImageCoordinates %c, 0
  %c0_ok = call i1 @c_ex_close(float %c0, float 0.25)
  call void @c_check(i1 %c0_ok)
  %c1 = extractvalue %struct.ImageCoordinates %c, 1
  %c1_ok = call i1 @c_ex_close(float %c1, float 0.25)
  call void @c_check(i1 %c1_ok)
  %c2 = extractvalue %struct.ImageCoordinates %c, 2
  %c2_ok = call i1 @c_ex_close(float %c2, float %sx)
  call void @c_check(i1 %c2_ok)
  %c3 = extractvalue %struct.ImageCoordinates %c, 3
  %c3_ok = fcmp oeq float %c3, 0.0
  call void @c_check(i1 %c3_ok)
  %c4 = extractvalue %struct.ImageCoordinates %c, 4
  %c4_ok = call i1 @c_ex_close(float %c4, float %sy)
  call void @c_check(i1 %c4_ok)
  %c5 = extractvalue %struct.ImageCoordinates %c, 5
  %c5_ok = call i1 @c_ex_close(float %c5, float %scale)
  call void @c_check(i1 %c5_ok)
  call void @check_mapping_axis(ptr %tex, ptr %kind, %struct.TextureDiffs %d, float 2.0, float 0.0)
  call void @check_mapping_axis(ptr %tex, ptr %kind, %struct.TextureDiffs %d, float -2.0, float 1.0)
  call void @check_mapping_axis(ptr %tex, ptr %kind, %struct.TextureDiffs %d, float 0.0, float 0.5)
  call void @c_end()
  ret void
}

define internal void @test_image_coordinates() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @c_begin(ptr @n_image_coords)
  call void @pbrt_scene_init(ptr %sc)
  %wm = call i32 @pbrt_write_entire_file(ptr @k_image_map_path, ptr @k_cc_map, i64 16)
  %wr = call i32 @test_write_scene(ptr @k_image_coords_path, ptr @k_image_coords)
  %pr = call i32 @pbrt_parse_scene_file(ptr @k_image_coords_path, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @k_image_coords_path)
  %mr = call i32 @lml_fs_remove(ptr @k_image_map_path)
  %ntp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %nt = load i32, ptr %ntp, align 4
  %valid = icmp eq i32 %nt, 3
  call void @c_check(i1 %valid)
  br i1 %valid, label %check, label %done
check:
  %tex_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %tex = load ptr, ptr %tex_p, align 8
  %d0 = insertvalue %struct.TextureDiffs zeroinitializer, %struct.Vec3f { float 0.0, float 2.0, float 3.0 }, 1
  %d = insertvalue %struct.TextureDiffs %d0, %struct.Vec3f { float 1.0, float -1.0, float -2.0 }, 2
  %invpi = fdiv float 1.0, f0x40490FDB
  %neg = fmul float -0.5, %invpi
  %tx = fmul float -3.0, %invpi
  %ty = fmul float 2.0, %invpi
  %cylinder = getelementptr %struct.PbrtTexture, ptr %tex, i64 0
  %cylinder_c = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %cylinder, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %d)
  %cylinder0 = extractvalue %struct.ImageCoordinates %cylinder_c, 0
  %cylinder0_ok = call i1 @c_ex_close(float %cylinder0, float 0.5)
  call void @c_check(i1 %cylinder0_ok)
  %cylinder1 = extractvalue %struct.ImageCoordinates %cylinder_c, 1
  %cylinder1_ok = call i1 @c_ex_close(float %cylinder1, float 1.0)
  call void @c_check(i1 %cylinder1_ok)
  %cylinder2 = extractvalue %struct.ImageCoordinates %cylinder_c, 2
  %cylinder2_ok = call i1 @c_ex_close(float %cylinder2, float %invpi)
  call void @c_check(i1 %cylinder2_ok)
  %cylinder3 = extractvalue %struct.ImageCoordinates %cylinder_c, 3
  %cylinder3_ok = call i1 @c_ex_close(float %cylinder3, float 3.0)
  call void @c_check(i1 %cylinder3_ok)
  %cylinder4 = extractvalue %struct.ImageCoordinates %cylinder_c, 4
  %cylinder4_ok = call i1 @c_ex_close(float %cylinder4, float %neg)
  call void @c_check(i1 %cylinder4_ok)
  %cylinder5 = extractvalue %struct.ImageCoordinates %cylinder_c, 5
  %cylinder5_ok = call i1 @c_ex_close(float %cylinder5, float -2.0)
  call void @c_check(i1 %cylinder5_ok)
  %sphere = getelementptr %struct.PbrtTexture, ptr %tex, i64 1
  %sphere_c = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %sphere, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %d)
  %sphere0 = extractvalue %struct.ImageCoordinates %sphere_c, 0
  %sphere0_ok = call i1 @c_ex_close(float %sphere0, float 0.5)
  call void @c_check(i1 %sphere0_ok)
  %sphere1 = extractvalue %struct.ImageCoordinates %sphere_c, 1
  %sphere1_ok = call i1 @c_ex_close(float %sphere1, float 1.0)
  call void @c_check(i1 %sphere1_ok)
  %sphere2 = extractvalue %struct.ImageCoordinates %sphere_c, 2
  %sphere2_ok = call i1 @c_ex_close(float %sphere2, float %tx)
  call void @c_check(i1 %sphere2_ok)
  %sphere3 = extractvalue %struct.ImageCoordinates %sphere_c, 3
  %sphere3_ok = call i1 @c_ex_close(float %sphere3, float %invpi)
  call void @c_check(i1 %sphere3_ok)
  %sphere4 = extractvalue %struct.ImageCoordinates %sphere_c, 4
  %sphere4_ok = call i1 @c_ex_close(float %sphere4, float %ty)
  call void @c_check(i1 %sphere4_ok)
  %sphere5 = extractvalue %struct.ImageCoordinates %sphere_c, 5
  %sphere5_ok = call i1 @c_ex_close(float %sphere5, float %neg)
  call void @c_check(i1 %sphere5_ok)
  %plane = getelementptr %struct.PbrtTexture, ptr %tex, i64 2
  %plane_c = call %struct.ImageCoordinates @pbrt_image_coordinates(ptr %plane, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.TextureDiffs %d)
  %plane0 = extractvalue %struct.ImageCoordinates %plane_c, 0
  %plane0_ok = call i1 @c_ex_close(float %plane0, float 2.25)
  call void @c_check(i1 %plane0_ok)
  %plane1 = extractvalue %struct.ImageCoordinates %plane_c, 1
  %plane1_ok = call i1 @c_ex_close(float %plane1, float -1.5)
  call void @c_check(i1 %plane1_ok)
  %plane2 = extractvalue %struct.ImageCoordinates %plane_c, 2
  %plane2_ok = call i1 @c_ex_close(float %plane2, float 3.0)
  call void @c_check(i1 %plane2_ok)
  %plane3 = extractvalue %struct.ImageCoordinates %plane_c, 3
  %plane3_ok = call i1 @c_ex_close(float %plane3, float 6.0)
  call void @c_check(i1 %plane3_ok)
  %plane4 = extractvalue %struct.ImageCoordinates %plane_c, 4
  %plane4_ok = call i1 @c_ex_close(float %plane4, float 1.0)
  call void @c_check(i1 %plane4_ok)
  %plane5 = extractvalue %struct.ImageCoordinates %plane_c, 5
  %plane5_ok = call i1 @c_ex_close(float %plane5, float -1.0)
  call void @c_check(i1 %plane5_ok)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

@n_conductor_reflectance = private unnamed_addr constant [27 x i8] c"core/conductor_reflectance\00"
@k_conductor_reflectance = private unnamed_addr constant [38 x i8] c"tests/data/conductor-reflectance.pbrt\00"

define internal void @test_conductor_reflectance() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @c_begin(ptr @n_conductor_reflectance)
  call void @pbrt_scene_init(ptr %sc)
  %pr = call i32 @pbrt_parse_scene_file(ptr @k_conductor_reflectance, ptr %sc)
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nm = load i32, ptr %nm_p, align 4
  %valid = icmp eq i32 %nm, 9
  call void @c_check(i1 %valid)
  br i1 %valid, label %setup, label %done

setup:
  %tex_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mat_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %tex = load ptr, ptr %tex_p, align 8
  %mats = load ptr, ptr %mat_p, align 8
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %lams = fadd <4 x float> zeroinitializer, <float 430.0, float 520.0, float 610.0, float 680.0>
  br label %compare

compare:
  ; Each literal must produce the same spectral k as a named constant.
  %i = phi i32 [ 1, %setup ], [ %next, %compare ]
  %j = add nuw nsw i32 %i, 1
  %a = call <4 x float> @pbrt_bsdf_f(ptr %mats, i32 %i, ptr %tex, %struct.Vec3f %n, %struct.Vec2f zeroinitializer, %struct.Vec3f %n, %struct.Vec3f %n, <4 x float> %lams)
  %b = call <4 x float> @pbrt_bsdf_f(ptr %mats, i32 %j, ptr %tex, %struct.Vec3f %n, %struct.Vec2f zeroinitializer, %struct.Vec3f %n, %struct.Vec3f %n, <4 x float> %lams)
  %first = extractelement <4 x float> %b, i32 0
  %pos = fcmp ogt float %first, 0.0
  call void @c_check(i1 %pos)
  call void @chk_spec4_eq(<4 x float> %a, <4 x float> %b)
  %next = add nuw nsw i32 %i, 2
  %more = icmp slt i32 %next, %nm
  br i1 %more, label %compare, label %done

done:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

define internal void @test_coated_conductor_roughness() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  call void @c_begin(ptr @n_cc_rough)
  call void @pbrt_scene_init(ptr %sc)
  %mw = call i32 @pbrt_write_entire_file(ptr @k_cc_map_path, ptr @k_cc_map, i64 16)
  %wr = call i32 @test_write_scene(ptr @k_cc_rough_path, ptr @k_cc_rough)
  %pr = call i32 @pbrt_parse_scene_file(ptr @k_cc_rough_path, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @k_cc_rough_path)
  %mr = call i32 @lml_fs_remove(ptr @k_cc_map_path)
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nm = load i32, ptr %nm_p, align 4
  %valid = icmp eq i32 %nm, 6
  call void @c_check(i1 %valid)
  br i1 %valid, label %check, label %done
check:
  %tex_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mat_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %tex = load ptr, ptr %tex_p, align 8
  %mats = load ptr, ptr %mat_p, align 8
  %nt_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %nt = load i32, ptr %nt_p, align 4
  br label %bake

bake:
  %i = phi i64 [ 1, %check ], [ %next, %bake ]
  %material = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %i
  call void @pbrt_material_bake(ptr %material, ptr %tex, i32 %nt)
  ; Only the last material has a static roughness distribution.
  %bp = getelementptr %struct.PbrtMaterial, ptr %material, i64 0, i32 17
  %bf = load i32, ptr %bp, align 4
  %distribution = and i32 %bf, 8
  %cached = icmp ne i32 %distribution, 0
  %last = icmp eq i64 %i, 5
  %cache_ok = icmp eq i1 %cached, %last
  call void @c_check(i1 %cache_ok)
  %next = add nuw nsw i64 %i, 1
  br i1 %last, label %prepare, label %bake

prepare:
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %du = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %top = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %base = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 7
  %ok1 = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 1, ptr %tex, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %du, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, <4 x float> <float 430.0, float 520.0, float 610.0, float 680.0>, i32 0, ptr %prep)
  %prepared1 = icmp ne i32 %ok1, 0
  call void @c_check(i1 %prepared1)
  %tp = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %gp = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 12
  %thickness = load float, ptr %tp, align 4
  %g = load float, ptr %gp, align 4
  %t_ok = fcmp oeq float %thickness, 0.25
  %g_ok = fcmp oeq float %g, 0.25
  call void @c_check(i1 %t_ok)
  call void @c_check(i1 %g_ok)
  %top1 = load %struct.TrowbridgeReitz, ptr %top, align 4
  %top1u = extractvalue %struct.TrowbridgeReitz %top1, 0
  %top1u_ok = fcmp oeq float %top1u, 0.5
  call void @c_check(i1 %top1u_ok)
  %top1v = extractvalue %struct.TrowbridgeReitz %top1, 1
  %top1v_ok = fcmp oeq float %top1v, 0.25
  call void @c_check(i1 %top1v_ok)
  %base1 = load %struct.TrowbridgeReitz, ptr %base, align 4
  %base1u = extractvalue %struct.TrowbridgeReitz %base1, 0
  %base1u_ok = fcmp oeq float %base1u, 0.75
  call void @c_check(i1 %base1u_ok)
  %base1v = extractvalue %struct.TrowbridgeReitz %base1, 1
  %base1v_ok = fcmp oeq float %base1v, 0.5
  call void @c_check(i1 %base1v_ok)
  %ok2 = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 2, ptr %tex, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %du, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, <4 x float> <float 430.0, float 520.0, float 610.0, float 680.0>, i32 0, ptr %prep)
  %prepared2 = icmp ne i32 %ok2, 0
  call void @c_check(i1 %prepared2)
  %top2 = load %struct.TrowbridgeReitz, ptr %top, align 4
  %top2u = extractvalue %struct.TrowbridgeReitz %top2, 0
  %top2u_ok = fcmp oeq float %top2u, 0.25
  call void @c_check(i1 %top2u_ok)
  %top2v = extractvalue %struct.TrowbridgeReitz %top2, 1
  %top2v_ok = fcmp oeq float %top2v, 0.25
  call void @c_check(i1 %top2v_ok)
  %base2 = load %struct.TrowbridgeReitz, ptr %base, align 4
  %base2u = extractvalue %struct.TrowbridgeReitz %base2, 0
  %base2u_ok = fcmp oeq float %base2u, 0.25
  call void @c_check(i1 %base2u_ok)
  %base2v = extractvalue %struct.TrowbridgeReitz %base2, 1
  %base2v_ok = fcmp oeq float %base2v, 0.125
  call void @c_check(i1 %base2v_ok)
  ; A bare conductor retains its spectral curves while reading roughness.
  %lams = bitcast <4 x float> <float 430.0, float 520.0, float 610.0, float 680.0> to <4 x float>
  %ok3 = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 3, ptr %tex, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %du, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, <4 x float> %lams, i32 0, ptr %prep)
  %prepared3 = icmp ne i32 %ok3, 0
  call void @c_check(i1 %prepared3)
  %tr3 = load %struct.TrowbridgeReitz, ptr %top, align 4
  %ax = extractvalue %struct.TrowbridgeReitz %tr3, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr3, 1
  %ax_ok = fcmp oeq float %ax, 0.5
  %ay_ok = fcmp oeq float %ay, 0.25
  call void @c_check(i1 %ax_ok)
  call void @c_check(i1 %ay_ok)
  %sample = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 3, ptr %tex, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec3f %du, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %n, float 0.25, %struct.Vec2f { float 0.25, float 0.125 }, <4 x float> %lams, i32 0, i32 0)
  %wi = extractvalue %struct.BSDFSample %sample, 1
  %pdf = extractvalue %struct.BSDFSample %sample, 2
  %density = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %n, %struct.Vec3f %wi, <4 x float> %lams)
  %positive = fcmp ogt float %pdf, 0.0
  %diff = fsub float %pdf, %density
  %abs = call float @llvm.fabs.f32(float %diff)
  %matches = fcmp olt float %abs, f0x36800000
  call void @c_check(i1 %positive)
  call void @c_check(i1 %matches)
  %rough = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %nm, i32 3, i32 0, ptr %tex, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, <4 x float> %lams)
  %mirror = call i32 @pbrt_mat_is_pure_delta_at(ptr %mats, i32 %nm, i32 4, i32 0, ptr %tex, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %n, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, <4 x float> %lams)
  %glossy_ok = icmp eq i32 %rough, 0
  %mirror_ok = icmp eq i32 %mirror, 1
  call void @c_check(i1 %glossy_ok)
  call void @c_check(i1 %mirror_ok)
  ; Literal anisotropy already fits in the two constant slots.
  %staticp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 5, i32 25
  %flags = load i32, ptr %staticp, align 4
  %constant = icmp eq i32 %flags, 0
  call void @c_check(i1 %constant)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

declare ptr @pbrt_colorspace_for_image(i32)
declare ptr @pbrt_spectrum_cie_xyz_lut()
declare %struct.Vec3f @pbrt_swl_to_lut4(ptr, <4 x float>, %struct.SampledWavelengths)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr, <4 x float>)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)
declare void @pbrt_mat3_mul(ptr, ptr, ptr)

; Exact coefficients of v4 ConvertRGBColorSpace, including the nearly
; cancelling P3 blue-to-red term and both ACES rounding cases.
define internal void @check_to_srgb(i32 %id, i64 %index, float %expected) nounwind {
entry:
  %matrix = alloca [9 x float], align 16
  %src = call ptr @pbrt_colorspace_for_image(i32 %id)
  %dst = call ptr @pbrt_colorspace_for_image(i32 1)
  %from = getelementptr float, ptr %src, i64 8
  %to = getelementptr float, ptr %dst, i64 17
  call void @pbrt_mat3_mul(ptr %to, ptr %from, ptr %matrix)
  %p = getelementptr float, ptr %matrix, i64 %index
  %value = load float, ptr %p, align 4
  %ok = fcmp oeq float %value, %expected
  call void @c_check(i1 %ok)
  ret void
}

declare void @pbrt_film_set_sensor_id(ptr, i32)
declare void @pbrt_film_set_whitebalance(ptr, float)
declare void @pbrt_film_output_matrix(ptr, ptr)

define internal void @check_sensor_matrix(i32 %sid, i32 %space, float %kelvin, i64 %index, float %expected) nounwind {
entry:
  %film = alloca %struct.PbrtFilm, align 16
  %out = alloca [9 x float], align 16
  store %struct.PbrtFilm zeroinitializer, ptr %film, align 16
  %cs = call ptr @pbrt_colorspace_for_image(i32 %space)
  %slot = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 1
  store ptr %cs, ptr %slot, align 8
  call void @pbrt_film_set_sensor_id(ptr %film, i32 %sid)
  call void @pbrt_film_set_whitebalance(ptr %film, float %kelvin)
  call void @pbrt_film_output_matrix(ptr %film, ptr %out)
  %p = getelementptr float, ptr %out, i64 %index
  %v = load float, ptr %p, align 4
  %same = fcmp oeq float %v, %expected
  call void @c_check(i1 %same)
  ret void
}

@n_sensor_calibration = private unnamed_addr constant [24 x i8] c"core/sensor_calibration\00"

; Native v4 outputs around the CCT branch points and with D60 output.
define internal void @test_sensor_calibration() nounwind {
entry:
  call void @c_begin(ptr @n_sensor_calibration)
  call void @check_sensor_matrix(i32 0, i32 1, float 3200.0, i64 0, float f0x403C8E96)
  call void @check_sensor_matrix(i32 0, i32 2, float 3998.0, i64 3, float f0xBF5D97B9)
  call void @check_sensor_matrix(i32 0, i32 3, float 6997.0, i64 1, float f0xBEB20F16)
  call void @check_sensor_matrix(i32 0, i32 4, float 6996.0, i64 8, float f0x3F5BD708)
  call void @check_sensor_matrix(i32 13, i32 1, float 0.0, i64 0, float f0x4082497A)
  call void @check_sensor_matrix(i32 13, i32 4, float 3200.0, i64 2, float f0x3EB25500)
  call void @check_sensor_matrix(i32 1, i32 3, float 8000.0, i64 1, float f0xBE654D85)
  call void @check_sensor_matrix(i32 17, i32 2, float 3997.0, i64 7, float f0xBF20E732)
  call void @c_end()
  ret void
}

define internal void @check_illuminant(i32 %id, float %r, float %g, float %b) nounwind {
entry:
  %cs = call ptr @pbrt_colorspace_for_image(i32 %id)
  %mat = getelementptr float, ptr %cs, i64 17
  %ip = getelementptr float, ptr %cs, i64 26
  %light = load ptr, ptr %ip, align 8
  %lut = call ptr @pbrt_spectrum_cie_xyz_lut()
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.15625)
  %lambda = extractvalue %struct.SampledWavelengths %swl, 0
  %illum = call <4 x float> @pbrt_densely_sampled_eval4(ptr %light, <4 x float> %lambda)
  %xyz = call %struct.Vec3f @pbrt_swl_to_lut4(ptr %lut, <4 x float> %illum, %struct.SampledWavelengths %swl)
  %rgb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %mat, %struct.Vec3f %xyz)
  %red = extractvalue %struct.Vec3f %rgb, 0
  %green = extractvalue %struct.Vec3f %rgb, 1
  %blue = extractvalue %struct.Vec3f %rgb, 2
  %cr = fcmp oeq float %red, %r
  %cg = fcmp oeq float %green, %g
  %cb = fcmp oeq float %blue, %b
  %both = and i1 %cr, %cg
  %ok = and i1 %both, %cb
  call void @c_check(i1 %ok)
  ret void
}

@n_illuminant = private unnamed_addr constant [27 x i8] c"core/illuminant_conversion\00"

; Exact v4 white-light samples for sRGB, DCI-P3, Rec.2020 and ACES2065-1.
define internal void @test_illuminant_conversion() nounwind {
entry:
  call void @c_begin(ptr @n_illuminant)
  call void @check_to_srgb(i32 2, i64 2, float f0xB3C08C95)
  call void @check_to_srgb(i32 3, i64 3, float f0xBDFF1B6F)
  call void @check_to_srgb(i32 4, i64 5, float f0xBDBF7706)
  call void @check_to_srgb(i32 4, i64 6, float f0xBC8CB204)
  call void @check_illuminant(i32 1, float f0x42C4A9B3, float f0x42C9813E, float f0x4342C421)
  call void @check_illuminant(i32 2, float f0x42C585BC, float f0x42C95813, float f0x433A4F7C)
  call void @check_illuminant(i32 3, float f0x42CE9BB2, float f0x42CB4E5D, float f0x4338E8A7)
  call void @check_illuminant(i32 4, float f0x42E6E7AE, float f0x42DC3393, float f0x4336542D)
  call void @c_end()
  ret void
}

@n_conductor_walk = private unnamed_addr constant [27 x i8] c"core/coated_conductor_walk\00"

define internal void @test_conductor_walk() nounwind {
entry:
  call void @c_begin(ptr @n_conductor_walk)
  call void @check_conductor_walk(i32 1, float f0x3D8F4E57)
  call void @check_conductor_walk(i32 10, float f0x3DA4574B)
  call void @c_end()
  ret void
}

; Regression 3 (D3-H2): CoatedDiffuse with thickness = 0.0 must still reach diffuse substrate
define internal void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 %expected) nounwind {
entry:
  %actual = call i32 @pbrt_mat_is_pure_delta_at(ptr %mat, i32 1, i32 0, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, <4 x float> %lams)
  %equal = icmp eq i32 %actual, %expected
  call void @c_check(i1 %equal)
  ret void
}

define internal void @test_reg_coated_thick0() nounwind {
entry:
  %eta_curve = alloca { ptr, i32, i32, [4 x float] }, align 16
  %mat = alloca %struct.PbrtMaterial, align 16
  call void @c_begin(ptr @n_c9)
  %mszp = getelementptr %struct.PbrtMaterial, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mat, i8 0, i64 %msz, i1 false)
  %f0 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  %f7 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 10
  %f12 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %count = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 20
  %depth = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 21
  %th_id = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 22
  %g_id = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 23
  store i32 1, ptr %count, align 4
  store i32 10, ptr %depth, align 4
  store i32 -1, ptr %th_id, align 4
  store i32 -1, ptr %g_id, align 4
  store i32 4, ptr %f0, align 4 ; CoatedDiffuse
  store i32 -1, ptr %f1, align 4
  store i32 -1, ptr %f2, align 4
  store i32 -1, ptr %f3, align 4
  %refl = call %struct.Vec3f @pbrt_vec3_make(float 0.875, float 0.875, float 0.875)
  store %struct.Vec3f %refl, ptr %f4, align 4
  store float 0.0625, ptr %f7, align 4 ; low roughness top coat
  store float 0.0625, ptr %f8, align 4
  store float 1.5, ptr %f9, align 4
  store float 0.0, ptr %f10, align 4 ; thickness == 0.0!
  store i32 1, ptr %f12, align 4

  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  ; Non-specular angles (~90 deg azimuth away from mirror): average 16 stochastic LayeredBxDF::f evaluations (> 0.0625)
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.9375, float 0.25)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %uv = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %u2 = insertvalue %struct.Vec2f { float 0.375, float 0.625 }, float 0.625, 1
  br label %floop
floop:
  %fi = phi i32 [ 0, %entry ], [ %fi1, %floop ]
  %fsum = phi float [ 0.0, %entry ], [ %fsum1, %floop ]
  %ff = sitofp i32 %fi to float
  %dx = fmul float %ff, f0x3C23D70A ; 0.01
  %dz = fmul float %ff, f0x3BA3D70A ; 0.005
  %wix = fadd float 0.25, %dx
  %wiz = fsub float -0.25, %dz
  %wi0 = call %struct.Vec3f @pbrt_vec3_make(float %wix, float 0.9375, float %wiz)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi0)
  %f = call <4 x float> @pbrt_bsdf_f(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %fav = call float @pbrt_spec_avg(<4 x float> %f)
  %fsum1 = fadd float %fsum, %fav
  %fi1 = add i32 %fi, 1
  %fmore = icmp slt i32 %fi1, 16
  br i1 %fmore, label %floop, label %fdone
fdone:
  %favg = fdiv float %fsum1, 16.0
  %f_ok0 = fcmp ogt float %favg, 0.0625
  %f_ok1 = fcmp olt float %favg, 2.0
  call void @c_check(i1 %f_ok0)
  call void @c_check(i1 %f_ok1)

  ; Verify sampling succeeds cleanly at thickness == 0.0
  br label %sloop
sloop:
  %si = phi i32 [ 0, %fdone ], [ %si1, %sloop ]
  %nval = phi i32 [ 0, %fdone ], [ %nval1, %sloop ]
  %sf = sitofp i32 %si to float
  %uc0 = fadd float %sf, 0.5
  %uc = fdiv float %uc0, 16.0
  %bs = call %struct.BSDFSample @pbrt_bsdf_sample(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u2, <4 x float> %lams)
  %bp = extractvalue %struct.BSDFSample %bs, 2
  %bf = extractvalue %struct.BSDFSample %bs, 3
  %v0 = fcmp ogt float %bp, 0.0
  %v1 = icmp ne i32 %bf, 0
  %v = and i1 %v0, %v1
  %vz = zext i1 %v to i32
  %nval1 = add i32 %nval, %vz
  %si1 = add i32 %si, 1
  %more = icmp slt i32 %si1, 16
  br i1 %more, label %sloop, label %sdone
sdone:
  %s_ok = icmp sgt i32 %nval1, 0
  call void @c_check(i1 %s_ok)
  ; A smooth coat can still scatter diffusely through its substrate or albedo.
  store float 0.0, ptr %f7, align 4
  store float 0.0, ptr %f8, align 4
  ; A smooth top reflection has a proportional PDF even at normal incidence.
  %coat = call %struct.BSDFSample @pbrt_bsdf_sample(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.Vec3f %ns, float 0.0, %struct.Vec2f %u2, <4 x float> %lams)
  %coat_flags = extractvalue %struct.BSDFSample %coat, 3
  %coat_refl = icmp eq i32 %coat_flags, 13
  call void @c_check(i1 %coat_refl)
  call void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 0)
  store %struct.Vec3f zeroinitializer, ptr %f4, align 4
  call void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 1)
  %f6 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 6
  store %struct.Vec3f %refl, ptr %f6, align 4
  call void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 0)
  store %struct.Vec3f zeroinitializer, ptr %f6, align 4
  store i32 5, ptr %f0, align 4
  call void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 1)
  store float 0.25, ptr %f8, align 4
  call void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 0)
  ; Subsurface materials use a dielectric interface.
  store i32 10, ptr %f0, align 4
  call void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 0)
  store float 0.0, ptr %f8, align 4
  call void @check_surface_delta(ptr %mat, <4 x float> %lams, i32 1)
  ; In the tabulated range only 470 nm has a unit eta.
  store i32 2, ptr %f0, align 4
  store float 0.25, ptr %f7, align 4
  store i32 256, ptr %f12, align 4
  %eta_ptr = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 26
  store ptr %eta_curve, ptr %eta_ptr, align 8
  store { ptr, i32, i32, [4 x float] } { ptr null, i32 2, i32 4, [4 x float] [float 470.0, float 1.0, float 650.0, float 1.5] }, ptr %eta_curve, align 16
  %blue = insertelement <4 x float> %lams, float 470.0, i32 0
  %red = insertelement <4 x float> %lams, float 650.0, i32 0
  call void @check_surface_delta(ptr %mat, <4 x float> %blue, i32 1)
  call void @check_surface_delta(ptr %mat, <4 x float> %red, i32 0)
  call void @c_end()
  ret void
}

declare void @pbrt_sampler_init_config(ptr, i32, i32, i32, i32, i32, i32)

; v4 reference: first 1D, then pixel X/Y. Each row contains kind, mode,
; disable-jitter, then three FP32 bit patterns. Stratified uses a 2x8 grid.
@sampler_cases = private unnamed_addr constant [17 x [6 x i32]] [
  [6 x i32] [i32 0, i32 0, i32 0, i32 1056669696, i32 1062327552, i32 1061978880],
  [6 x i32] [i32 2, i32 0, i32 0, i32 1060553807, i32 1056997376, i32 1062591537],
  [6 x i32] [i32 3, i32 0, i32 0, i32 1030373376, i32 1062666240, i32 1052377088],
  [6 x i32] [i32 4, i32 0, i32 0, i32 1061158912, i32 1048576000, i32 1061158912],
  [6 x i32] [i32 0, i32 1, i32 0, i32 1060461862, i32 1060651647, i32 1060200168],
  [6 x i32] [i32 2, i32 1, i32 0, i32 1047398631, i32 1056997376, i32 1062591537],
  [6 x i32] [i32 3, i32 1, i32 0, i32 1064519271, i32 1062666240, i32 1052377088],
  [6 x i32] [i32 4, i32 1, i32 0, i32 1038300989, i32 1059985345, i32 1057864718],
  [6 x i32] [i32 0, i32 2, i32 0, i32 1051969607, i32 1061335182, i32 1064462029],
  [6 x i32] [i32 3, i32 2, i32 0, i32 1045148723, i32 1062666240, i32 1052377088],
  [6 x i32] [i32 4, i32 2, i32 0, i32 1061803758, i32 1057646943, i32 1052911415],
  [6 x i32] [i32 0, i32 3, i32 0, i32 1056798351, i32 1059477759, i32 1057609338],
  [6 x i32] [i32 2, i32 3, i32 0, i32 1060132098, i32 1056997376, i32 1062591537],
  [6 x i32] [i32 3, i32 3, i32 0, i32 1050644638, i32 1062666240, i32 1052377088],
  [6 x i32] [i32 4, i32 3, i32 0, i32 1064769475, i32 1060059459, i32 1054328146],
  [6 x i32] [i32 6, i32 2, i32 0, i32 1046996998, i32 1046061812, i32 1044202391],
  [6 x i32] [i32 6, i32 2, i32 1, i32 1046478848, i32 1048576000, i32 1044381696]
]
@sampler_cases_name = private unnamed_addr constant [27 x i8] c"core/sampler_randomization\00"

; v4 PMJ02BN pixel, scalar and pair samples, seed 7. Pixel reads must not
; advance the dimension. Non-power-of-four requests retain the first points
; in each bin of the next power-of-four table.
@n_pmj = private constant [16 x i8] c"core/pmj_pixels\00"

define internal void @check_pmj(i32 %spp, i32 %x, i32 %y, i32 %idx, i32 %dim,
                                [5 x float] %single, [5 x double] %wide) nounwind {
entry:
  %s = alloca %struct.PbrtSampler, align 8
  %end = getelementptr float, ptr null, i64 1
  %size = ptrtoint ptr %end to i64
  %dbl = icmp eq i64 %size, 8
  call void @pbrt_sampler_init(ptr %s, i32 5, i32 %spp, i32 7)
  call void @pbrt_sampler_start_pixel(ptr %s, i32 %x, i32 %y, i32 %idx, i32 %dim)
  %pixel = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %s)
  %a0 = extractvalue %struct.Vec2f %pixel, 0
  %a1 = extractvalue %struct.Vec2f %pixel, 1
  %a2 = call float @pbrt_sampler_get_1d(ptr %s)
  %pair = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %s)
  %a3 = extractvalue %struct.Vec2f %pair, 0
  %a4 = extractvalue %struct.Vec2f %pair, 1
  %again = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %s)
  %px = extractvalue %struct.Vec2f %again, 0
  %py = extractvalue %struct.Vec2f %again, 1
  %samex = fcmp oeq float %px, %a0
  %samey = fcmp oeq float %py, %a1
  %same = and i1 %samex, %samey
  call void @c_check(i1 %same)
  %s0 = extractvalue [5 x float] %single, 0
  %d0 = extractvalue [5 x double] %wide, 0
  %f0 = fptrunc double %d0 to float
  %want0 = select i1 %dbl, float %f0, float %s0
  %ok0 = fcmp oeq float %a0, %want0
  call void @c_check(i1 %ok0)
  %s1 = extractvalue [5 x float] %single, 1
  %d1 = extractvalue [5 x double] %wide, 1
  %f1 = fptrunc double %d1 to float
  %want1 = select i1 %dbl, float %f1, float %s1
  %ok1 = fcmp oeq float %a1, %want1
  call void @c_check(i1 %ok1)
  %s2 = extractvalue [5 x float] %single, 2
  %d2 = extractvalue [5 x double] %wide, 2
  %f2 = fptrunc double %d2 to float
  %want2 = select i1 %dbl, float %f2, float %s2
  %ok2 = fcmp oeq float %a2, %want2
  call void @c_check(i1 %ok2)
  %s3 = extractvalue [5 x float] %single, 3
  %d3 = extractvalue [5 x double] %wide, 3
  %f3 = fptrunc double %d3 to float
  %want3 = select i1 %dbl, float %f3, float %s3
  %ok3 = fcmp oeq float %a3, %want3
  call void @c_check(i1 %ok3)
  %s4 = extractvalue [5 x float] %single, 4
  %d4 = extractvalue [5 x double] %wide, 4
  %f4 = fptrunc double %d4 to float
  %want4 = select i1 %dbl, float %f4, float %s4
  %ok4 = fcmp oeq float %a4, %want4
  call void @c_check(i1 %ok4)
  ret void
}

define internal void @test_pmj_pixels() nounwind {
entry:
  call void @c_begin(ptr @n_pmj)
  call void @check_pmj(i32 1, i32 13, i32 29, i32 0, i32 0,
      [5 x float] [ float f0x3EFA7980, float f0x3F130C60, float f0x3EE268E2, float f0x3F0F0C74, float f0x3F3FAA3F ],
      [5 x double] [ double f0x3FDF4F2E40000000, double f0x3FE2618D80000000, double f0x3FDC4D1C40000000, double f0x3FE1E18E80000000, double f0x3FE7F547EF000000 ])
  call void @check_pmj(i32 3, i32 422, i32 156, i32 2, i32 6,
      [5 x float] [ float f0x3F1EAB40, float f0x3E141280, float f0x3F2A7F00, float f0x3DF891F0, float f0x3F11EF37 ],
      [5 x double] [ double f0x3FE3D565F0000000, double f0x3FC28253C0000000, double f0x3FE54FDFF5555555, double f0x3FBF123DB7000000, double f0x3FE23DE6D6E00000 ])
  call void @check_pmj(i32 5, i32 13, i32 29, i32 0, i32 0,
      [5 x float] [ float f0x3F400BF0, float f0x3F143340, float f0x3DB520B5, float f0x3F0F0C74, float f0x3F3FAA3F ],
      [5 x double] [ double f0x3FE8017E30000000, double f0x3FE2866830000000, double f0x3FB6A4169999999A, double f0x3FE1E18E80000000, double f0x3FE7F547EF000000 ])
  call void @check_pmj(i32 17, i32 530, i32 612, i32 2, i32 11,
      [5 x float] [ float f0x3EB1F2C0, float f0x3E904730, float f0x3F7963CB, float f0x3F4C6932, float f0x3F623E99 ],
      [5 x double] [ double f0x3FD63E5B28000000, double f0x3FD208E6A0000000, double f0x3FEF2C7987878788, double f0x3FE98D2639400000, double f0x3FEC47D322800000 ])
  call void @check_pmj(i32 4096, i32 90, i32 556, i32 168, i32 7,
      [5 x float] [ float f0x3ECDBDC0, float f0x3F03C8EE, float f0x3F040CC4, float f0x3E743C70, float f0x3EFBCF07 ],
      [5 x double] [ double f0x3FD9B7B7D7000000, double f0x3FE0791DB5800000, double f0x3FE0819879980000, double f0x3FCE878E43000000, double f0x3FDF79E0E2400000 ])
  call void @check_pmj(i32 65536, i32 6, i32 628, i32 9243, i32 6,
      [5 x float] [ float f0x3F090954, float f0x3F2088A2, float f0x3F4F2CB8, float f0x3F02DD86, float f0x3F419488 ],
      [5 x double] [ double f0x3FE1212A88E00000, double f0x3FE411143A000000, double f0x3FE9E596FF170000, double f0x3FE05BB0BE200000, double f0x3FE8329101A00000 ])
  call void @c_end()
  ret void
}

define internal void @test_sampler_modes() nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @sampler_cases_name)
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %row = getelementptr inbounds [17 x [6 x i32]], ptr @sampler_cases, i64 0, i64 %i
  %fields = load [6 x i32], ptr %row, align 4
  %kind = extractvalue [6 x i32] %fields, 0
  %mode = extractvalue [6 x i32] %fields, 1
  %nj = extractvalue [6 x i32] %fields, 2
  call void @pbrt_sampler_init_config(ptr %samp, i32 %kind, i32 16, i32 7, i32 %mode, i32 2, i32 %nj)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 48, i32 40)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 5, i32 7, i32 3, i32 0)
  %u = call float @pbrt_sampler_get_1d(ptr %samp)
  %pix = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %x = extractvalue %struct.Vec2f %pix, 0
  %y = extractvalue %struct.Vec2f %pix, 1
  %u_bits = bitcast float %u to i32
  %u_expected = extractvalue [6 x i32] %fields, 3
  %u_ok = icmp eq i32 %u_bits, %u_expected
  call void @c_check(i1 %u_ok)
  %x_bits = bitcast float %x to i32
  %x_expected = extractvalue [6 x i32] %fields, 4
  %x_ok = icmp eq i32 %x_bits, %x_expected
  call void @c_check(i1 %x_ok)
  %y_bits = bitcast float %y to i32
  %y_expected = extractvalue [6 x i32] %fields, 5
  %y_ok = icmp eq i32 %y_bits, %y_expected
  call void @c_check(i1 %y_ok)
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, 17
  br i1 %more, label %loop, label %end
end:
  call void @c_end()
  ret void
}

; Regression 4 (D3-H13): Stratified 2D sampler must spread across 2D strata (not diagonal!)
define internal void @test_reg_stratified_2d() nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @n_c10)
  call void @pbrt_sampler_init(ptr %samp, i32 6, i32 16, i32 0)
  br label %loop

loop:
  %si = phi i32 [ 0, %entry ], [ %si1, %loop ]
  %off = phi i32 [ 0, %entry ], [ %off1, %loop ]
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 2, i32 3, i32 %si, i32 0)
  %u2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %ux = extractvalue %struct.Vec2f %u2, 0
  %uy = extractvalue %struct.Vec2f %u2, 1
  %ok0 = fcmp oge float %ux, 0.0
  %ok1 = fcmp olt float %ux, 1.0
  %ok2 = fcmp oge float %uy, 0.0
  %ok3 = fcmp olt float %uy, 1.0
  %ok01 = and i1 %ok0, %ok1
  %ok23 = and i1 %ok2, %ok3
  %ok = and i1 %ok01, %ok23
  call void @c_check(i1 %ok)
  %d = fsub float %ux, %uy
  %ad = call float @llvm.fabs.f32(float %d)
  %is_off = fcmp ogt float %ad, f0x3E4CCCCD ; 0.2
  %oz = zext i1 %is_off to i32
  %off1 = add i32 %off, %oz
  %si1 = add i32 %si, 1
  %more = icmp slt i32 %si1, 16
  br i1 %more, label %loop, label %done

done:
  ; 4x4 stratified grid always has >= 6 samples with |ux - uy| > 0.2 (old diagonal gave 0!)
  %spread_ok = icmp sge i32 %off1, 6
  call void @c_check(i1 %spread_ok)
  call void @c_end()
  ret void
}

@k_spec_diffs = private unnamed_addr constant [28 x i8] c"core/specular_differentials\00"

; Two auxiliary rays through an interface and a smooth triangle, followed
; by another textured surface. Use dyadic values so every check is exact.
define internal void @test_specular_differentials() nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 4
  %diff = alloca %struct.PbrtRayDiff, align 4
  call void @c_begin(ptr @k_spec_diffs)
  %z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %y = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %s0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f %z, 2
  %s1 = insertvalue %struct.SurfaceInteraction %s0, %struct.Vec3f %z, 3
  %s2 = insertvalue %struct.SurfaceInteraction %s1, %struct.Vec3f %z, 4
  %s3 = insertvalue %struct.SurfaceInteraction %s2, %struct.Vec3f %x, 5
  %s4 = insertvalue %struct.SurfaceInteraction %s3, %struct.Vec3f %y, 6
  %s5 = insertvalue %struct.SurfaceInteraction %s4, float 0.5, 8
  %s6 = insertvalue %struct.SurfaceInteraction %s5, %struct.Vec3f %x, 15
  %surface = insertvalue %struct.SurfaceInteraction %s6, %struct.Vec3f {float 0.0, float -1.0, float 0.0}, 16
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  %r0 = insertvalue %struct.PbrtRayDiff poison, %struct.Vec3f %z, 0
  %r1 = insertvalue %struct.PbrtRayDiff %r0, %struct.Vec3f %z, 1
  %r2 = insertvalue %struct.PbrtRayDiff %r1, %struct.Vec3f {float 0.125, float 0.0, float -1.0}, 2
  %r = insertvalue %struct.PbrtRayDiff %r2, %struct.Vec3f {float 0.0, float 0.25, float -1.0}, 3
  store %struct.PbrtRayDiff %r, ptr %diff, align 4
  call void @pbrt_skip_ray_diffs(ptr %si, ptr %diff)
  %skipped = load %struct.PbrtRayDiff, ptr %diff, align 4
  %ox = extractvalue %struct.PbrtRayDiff %skipped, 0, 0
  %oy = extractvalue %struct.PbrtRayDiff %skipped, 1, 1
  %ox_ok = fcmp oeq float %ox, 0.0625
  %oy_ok = fcmp oeq float %oy, 0.125
  call void @c_check(i1 %ox_ok)
  call void @c_check(i1 %oy_ok)
  %first = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %valid = extractvalue { %struct.TextureDiffs, i1 } %first, 1
  call void @c_check(i1 %valid)
  %uv = extractvalue { %struct.TextureDiffs, i1 } %first, 0, 0
  %start = load %struct.PbrtRayDiff, ptr %diff, align 4

  ; Reflection adds 2*dN. Project onto z=2 to exercise the next footprint.
  %reflect = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 5, float 1.0)
  call void @c_check(i1 %reflect)
  store %struct.Vec3f {float 0.0, float 0.0, float 2.0}, ptr %si, align 4
  %second = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %uv2 = extractvalue { %struct.TextureDiffs, i1 } %second, 0, 0
  %eq = fcmp oeq <4 x float> %uv2, <float 0.875, float 0.0, float 0.0, float -0.25>
  %mask = bitcast <4 x i1> %eq to i4
  %reflected = icmp eq i4 %mask, -1
  call void @c_check(i1 %reflected)

  ; The proportional PDF tag must preserve the entire next footprint.
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  store %struct.PbrtRayDiff %start, ptr %diff, align 4
  %coat = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 13, float 1.0)
  call void @c_check(i1 %coat)
  store %struct.Vec3f {float 0.0, float 0.0, float 2.0}, ptr %si, align 4
  %coated = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %uv_coat = extractvalue { %struct.TextureDiffs, i1 } %coated, 0, 0
  %same = fcmp oeq <4 x float> %uv_coat, %uv2
  %same_mask = bitcast <4 x i1> %same to i4
  %same_uv = icmp eq i4 %same_mask, -1
  call void @c_check(i1 %same_uv)

  ; Front-face transmission: eta=2, mu=-1/2, dmu=dcos/4. A nonzero
  ; differential z component also checks the last term of the formula.
  ; An analytic shape carries the same normal partials without a mesh ID.
  %quadric = insertvalue %struct.SurfaceInteraction %surface, i32 -1, 11
  store %struct.SurfaceInteraction %quadric, ptr %si, align 4
  %tilted = insertvalue %struct.PbrtRayDiff %start, float -0.875, 2, 2
  store %struct.PbrtRayDiff %tilted, ptr %diff, align 4
  %front = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %nz, i32 6, float 2.0)
  call void @c_check(i1 %front)
  %t = load %struct.PbrtRayDiff, ptr %diff, align 4
  %tx = extractvalue %struct.PbrtRayDiff %t, 2, 0
  %ty = extractvalue %struct.PbrtRayDiff %t, 3, 1
  %tz = extractvalue %struct.PbrtRayDiff %t, 2, 2
  %tx_ok = fcmp oeq float %tx, 0.1875
  %ty_ok = fcmp oeq float %ty, 0.625
  %tz_ok = fcmp oeq float %tz, -0.78125
  call void @c_check(i1 %tx_ok)
  call void @c_check(i1 %ty_ok)
  call void @c_check(i1 %tz_ok)

  store %struct.PbrtRayDiff %tilted, ptr %diff, align 4
  %tagged = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %nz, i32 14, float 2.0)
  call void @c_check(i1 %tagged)
  %tt = load %struct.PbrtRayDiff, ptr %diff, align 4
  %ttz = extractvalue %struct.PbrtRayDiff %tt, 2, 2
  %same_tz = fcmp oeq float %ttz, %tz
  call void @c_check(i1 %same_tz)

  ; Back face: orient both normal and normal derivatives, eta=1/2.
  %back_si = insertvalue %struct.SurfaceInteraction %surface, %struct.Vec3f %nz, 4
  store %struct.SurfaceInteraction %back_si, ptr %si, align 4
  store %struct.PbrtRayDiff %start, ptr %diff, align 4
  %back = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %nz, i32 6, float 0.5)
  call void @c_check(i1 %back)
  %b = load %struct.PbrtRayDiff, ptr %diff, align 4
  %bx = extractvalue %struct.PbrtRayDiff %b, 2, 0
  %by = extractvalue %struct.PbrtRayDiff %b, 3, 1
  %bx_ok = fcmp oeq float %bx, -0.0625
  %by_ok = fcmp oeq float %by, 0.375
  call void @c_check(i1 %bx_ok)
  call void @c_check(i1 %by_ok)

  ; No propagation after a diffuse sample, a singular projection, or
  ; a differential beyond v4's squared length bound.
  %diffuse = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 1, float 1.0)
  %tagged_diffuse = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 9, float 1.0)
  %unknown = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 21, float 1.0)
  %other = or i1 %tagged_diffuse, %unknown
  %invalid = xor i1 %other, true
  call void @c_check(i1 %invalid)
  %parallel = insertvalue %struct.PbrtRayDiff %r, %struct.Vec3f %x, 2
  store %struct.PbrtRayDiff %parallel, ptr %diff, align 4
  %grazing = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %hit = extractvalue { %struct.TextureDiffs, i1 } %grazing, 1
  %large = insertvalue %struct.PbrtRayDiff %start, float f0x4D000000, 1, 1
  store %struct.PbrtRayDiff %large, ptr %diff, align 4
  %huge = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 5, float 1.0)
  %bad0 = or i1 %diffuse, %hit
  %bad = or i1 %bad0, %huge
  %rejected = xor i1 %bad, true
  call void @c_check(i1 %rejected)

  ; Use rational components so each build rounds at its native precision.
  %nx = fdiv float 9.0, 25.0
  %ny = fdiv float 12.0, 25.0
  %nz0 = fdiv float 4.0, 5.0
  %ny0 = fdiv float -3.0, 5.0
  %ny1 = fdiv float 16.0, 25.0
  %tilt = call %struct.Vec3f @pbrt_vec3_make(float %nx, float %ny, float %nz0)
  %nxn = fneg float %nx
  %nyn = fneg float %ny
  %nzn = fneg float %nz0
  %down = call %struct.Vec3f @pbrt_vec3_make(float %nxn, float %nyn, float %nzn)
  %du0 = call %struct.Vec3f @pbrt_vec3_make(float %nz0, float %ny0, float 0.0)
  %dv0 = call %struct.Vec3f @pbrt_vec3_make(float %ny, float %ny1, float %ny0)
  %ob0 = insertvalue %struct.SurfaceInteraction %surface, %struct.Vec3f %tilt, 2
  %ob1 = insertvalue %struct.SurfaceInteraction %ob0, %struct.Vec3f %tilt, 4
  %ob2 = insertvalue %struct.SurfaceInteraction %ob1, %struct.Vec3f %du0, 15
  %ob3 = insertvalue %struct.SurfaceInteraction %ob2, %struct.Vec3f %dv0, 16
  store %struct.SurfaceInteraction %ob3, ptr %si, align 4
  %angled = insertvalue %struct.PbrtRayDiff %start, %struct.Vec3f {float -0.34375, float -0.5625, float -0.78515625}, 3
  store %struct.PbrtRayDiff %angled, ptr %diff, align 4
  %au = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> <float 0.125, float -0.09375, float -0.125, float 0.3125>, %struct.Vec3f %down, i32 6, float 1.5)
  %tr_diff = load %struct.PbrtRayDiff, ptr %diff, align 4
  %tr_z = extractvalue %struct.PbrtRayDiff %tr_diff, 3, 2
  %tr_z_ok = fcmp oeq float %tr_z, f0xBF361ABD
  %tr_ok = and i1 %au, %tr_z_ok
  call void @c_check(i1 %tr_ok)
  %edge_origin = sitofp i32 100000001 to float
  %near_limit = insertvalue %struct.PbrtRayDiff %angled, float %edge_origin, 1, 1
  store %struct.PbrtRayDiff %near_limit, ptr %diff, align 4
  %ar = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> <float 0.125, float -0.09375, float -0.125, float 0.3125>, %struct.Vec3f %tilt, i32 5, float 1.0)
  %refl_diff = load %struct.PbrtRayDiff, ptr %diff, align 4
  %re_z = extractvalue %struct.PbrtRayDiff %refl_diff, 3, 2
  %re_z_ok = fcmp oeq float %re_z, f0x3EF31EB8
  %re_ok = and i1 %ar, %re_z_ok
  call void @c_check(i1 %re_ok)
  call void @c_end()
  ret void
}

declare i1 @llvm.vector.reduce.and.v4i1(<4 x i1>)
@k_wave_mix = private unnamed_addr constant [29 x i8] c"core/wavefront_mix_footprint\00", align 1
@k_wave_mask = private unnamed_addr constant [30 x i8] c"tests/data/wavefront-mix.pbrt\00", align 1
declare void @pbrt_xform_rotate_deg(float, %struct.Vec3f, ptr)
declare void @pbrt_xform_mul(ptr, ptr, ptr)
declare float @pbrt_wavefront_diff_scale(ptr) memory(argmem: read)
declare { %struct.TextureDiffs, i1 } @pbrt_wavefront_prepare_hit(ptr, i32, ptr, ptr, ptr, ptr, float, float, %struct.Vec3f, i32)

@k_no_filter = private unnamed_addr constant [32 x i8] c"core/disabled_texture_filtering\00", align 1
declare void @pbrt_set_disable_texture_filtering(i32)
declare void @pbrt_si_position_diffs(ptr, ptr, float, ptr, ptr, float)

; Exercise scalar projection and the camera fallback on one footprint.
; In both cases the nested checker must select the interface when disabled.
define internal void @test_disabled_texture_filtering() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %si = alloca %struct.SurfaceInteraction, align 4
  %md = alloca %struct.PbrtCamMinDiff, align 4
  %diff = alloca %struct.PbrtRayDiff, align 4
  call void @c_begin(ptr @k_no_filter)
  call void @pbrt_scene_init(ptr %sc)
  %rc = call i32 @pbrt_parse_scene_file(ptr @k_wave_mask, ptr %sc)
  %parsed = icmp ne i32 %rc, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %init, label %done
init:
  %flags = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 48
  store i32 4, ptr %flags, align 4
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %ok = icmp ne i32 %f, 0
  call void @c_check(i1 %ok)
  br i1 %ok, label %probe, label %done
probe:
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats = load ptr, ptr %mp, align 8
  %n = load i32, ptr %np, align 4
  %tex = load ptr, ptr %tp, align 8
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %md)
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %s0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, 0
  %s1 = insertvalue %struct.SurfaceInteraction %s0, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, 2
  %s2 = insertvalue %struct.SurfaceInteraction %s1, %struct.Vec3f %z, 3
  %s3 = insertvalue %struct.SurfaceInteraction %s2, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, 4
  %s4 = insertvalue %struct.SurfaceInteraction %s3, %struct.Vec3f { float 0.0625, float 0.0, float 0.0 }, 5
  %s5 = insertvalue %struct.SurfaceInteraction %s4, %struct.Vec3f { float 0.0, float 0.0625, float 0.0 }, 6
  %s6 = insertvalue %struct.SurfaceInteraction %s5, %struct.Vec2f { float 0.25, float 0.25 }, 7
  %surface = insertvalue %struct.SurfaceInteraction %s6, i32 4, 9
  %r0 = insertvalue %struct.PbrtRayDiff zeroinitializer, %struct.Vec3f { float 0.125, float 0.0, float 0.0 }, 0
  %r1 = insertvalue %struct.PbrtRayDiff %r0, %struct.Vec3f { float 0.0, float -0.125, float 0.0 }, 1
  %r2 = insertvalue %struct.PbrtRayDiff %r1, %struct.Vec3f %z, 2
  %r = insertvalue %struct.PbrtRayDiff %r2, %struct.Vec3f %z, 3
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  store %struct.PbrtRayDiff %r, ptr %diff, align 4
  %project = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %used = extractvalue { %struct.TextureDiffs, i1 } %project, 1
  call void @c_check(i1 %used)
  %origins = load %struct.PbrtRayDiff, ptr %diff, align 4
  %px = extractvalue %struct.PbrtRayDiff %origins, 0, 0
  %py = extractvalue %struct.PbrtRayDiff %origins, 1, 1
  %x_ok = fcmp oeq float %px, 0.0
  %y_ok = fcmp oeq float %py, 0.0
  call void @c_check(i1 %x_ok)
  call void @c_check(i1 %y_ok)
  %mid = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  br label %choose
choose:
  %by_ray = phi i1 [ true, %probe ], [ false, %choose ]
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  store %struct.PbrtRayDiff %r, ptr %diff, align 4
  %input = select i1 %by_ray, ptr %diff, ptr null
  %result = call { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr %mats, i32 %n, i32 4, ptr %tex, ptr %si, ptr %input, ptr %cam, ptr %md, float 0.5, float 0.25)
  %child = load i32, ptr %mid, align 4
  %iface = icmp eq i32 %child, 1
  call void @c_check(i1 %iface)
  %uv = extractvalue { %struct.TextureDiffs, i1 } %result, 0, 0
  %zero = fcmp oeq <4 x float> %uv, zeroinitializer
  %uv_ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %zero)
  %dx = extractvalue { %struct.TextureDiffs, i1 } %result, 0, 1, 0
  %dy = extractvalue { %struct.TextureDiffs, i1 } %result, 0, 2, 1
  %ng = extractvalue { %struct.TextureDiffs, i1 } %result, 0, 3, 2
  %dx_ok = fcmp oeq float %dx, 0.0
  %dy_ok = fcmp oeq float %dy, 0.0
  %ng_ok = fcmp oeq float %ng, 1.0
  call void @c_check(i1 %uv_ok)
  call void @c_check(i1 %dx_ok)
  call void @c_check(i1 %dy_ok)
  call void @c_check(i1 %ng_ok)
  br i1 %by_ray, label %choose, label %check_position
check_position:
  call void @pbrt_si_position_diffs(ptr %cam, ptr %md, float 0.5, ptr %si, ptr %diff, float 0.25)
  %position = load %struct.PbrtRayDiff, ptr %diff, align 4
  %ox = extractvalue %struct.PbrtRayDiff %position, 0, 0
  %oy = extractvalue %struct.PbrtRayDiff %position, 1, 1
  %ox_ok = fcmp oeq float %ox, 0.0
  %oy_ok = fcmp oeq float %oy, 0.0
  call void @c_check(i1 %ox_ok)
  call void @c_check(i1 %oy_ok)
  br label %done
done:
  call void @pbrt_set_disable_texture_filtering(i32 0)
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

; An outer constant leads to a nested checker. At four spp its true
; footprint covers a full period, but point sampling selects the interface.
define internal void @test_wavefront_mix_footprint() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %si = alloca %struct.SurfaceInteraction, align 4
  %md = alloca %struct.PbrtCamMinDiff, align 4
  %rot = alloca %struct.Transform, align 32
  %stretch = alloca %struct.Transform, align 32
  %xf = alloca %struct.Transform, align 32
  %ortho = alloca %struct.PbrtCamera, align 32
  call void @c_begin(ptr @k_wave_mix)
  call void @pbrt_scene_init(ptr %sc)
  %rc = call i32 @pbrt_parse_scene_file(ptr @k_wave_mask, ptr %sc)
  %parsed = icmp ne i32 %rc, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %n = load i32, ptr %np, align 4
  %five = icmp eq i32 %n, 5
  %ready = and i1 %parsed, %five
  call void @c_check(i1 %ready)
  br i1 %ready, label %probe, label %done
probe:
  %cam = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %flags = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 48
  %mats = load ptr, ptr %mp, align 8
  %tex = load ptr, ptr %tp, align 8
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %md)
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %s0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, 0
  %s1 = insertvalue %struct.SurfaceInteraction %s0, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, 2
  %s2 = insertvalue %struct.SurfaceInteraction %s1, %struct.Vec3f %z, 3
  %s3 = insertvalue %struct.SurfaceInteraction %s2, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, 4
  %s4 = insertvalue %struct.SurfaceInteraction %s3, %struct.Vec3f { float 0.0625, float 0.0, float 0.0 }, 5
  %s5 = insertvalue %struct.SurfaceInteraction %s4, %struct.Vec3f { float 0.0, float 0.0625, float 0.0 }, 6
  %s6 = insertvalue %struct.SurfaceInteraction %s5, %struct.Vec2f { float 0.25, float 0.25 }, 7
  %surface = insertvalue %struct.SurfaceInteraction %s6, i32 4, 9
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  %mid = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %scale = call float @pbrt_wavefront_diff_scale(ptr %sc)
  %filtered = call { %struct.TextureDiffs, i1 } @pbrt_wavefront_prepare_hit(ptr %mats, i32 %n, ptr %tex, ptr %si, ptr %cam, ptr %md, float %scale, float 0.25, %struct.Vec3f %z, i32 -1)
  %id = load i32, ptr %mid, align 4
  %solid = icmp eq i32 %id, 2
  call void @c_check(i1 %solid)
  %valid = extractvalue { %struct.TextureDiffs, i1 } %filtered, 1
  call void @c_check(i1 %valid)
  %uv = extractvalue { %struct.TextureDiffs, i1 } %filtered, 0, 0
  %du = extractelement <4 x float> %uv, i32 0
  %dv = extractelement <4 x float> %uv, i32 3
  %dx = extractvalue { %struct.TextureDiffs, i1 } %filtered, 0, 1, 0
  %du_ok = fcmp oeq float %du, 2.0
  %dv_ok = fcmp oeq float %dv, -2.0
  %dx_ok = fcmp oeq float %dx, 0.125
  call void @c_check(i1 %du_ok)
  call void @c_check(i1 %dv_ok)
  call void @c_check(i1 %dx_ok)
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  %tracked = call { %struct.TextureDiffs, i1 } @pbrt_wavefront_prepare_hit(ptr %mats, i32 %n, ptr %tex, ptr %si, ptr %cam, ptr %md, float %scale, float 0.25, %struct.Vec3f %z, i32 0)
  %through = load i32, ptr %mid, align 4
  %same = icmp eq i32 %through, 2
  call void @c_check(i1 %same)
  store i32 5, ptr %flags, align 4
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  %off = call float @pbrt_wavefront_diff_scale(ptr %sc)
  %unfiltered = call { %struct.TextureDiffs, i1 } @pbrt_wavefront_prepare_hit(ptr %mats, i32 %n, ptr %tex, ptr %si, ptr %cam, ptr %md, float %off, float 0.25, %struct.Vec3f %z, i32 0)
  %raw = load i32, ptr %mid, align 4
  %iface = icmp eq i32 %raw, 1
  %zero = extractvalue { %struct.TextureDiffs, i1 } %unfiltered, 0, 1, 0
  %point = fcmp oeq float %zero, 0.0
  %ng = extractvalue { %struct.TextureDiffs, i1 } %unfiltered, 0, 3, 2
  %normal = fcmp oeq float %ng, 1.0
  call void @c_check(i1 %iface)
  call void @c_check(i1 %point)
  call void @c_check(i1 %normal)

  ; Negative lens radii also use camera-space raster vectors. Rotation
  ; and anisotropic scale are applied later, during footprint projection.
  call void @pbrt_xform_rotate_deg(float 23.0, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, ptr %rot)
  call void @pbrt_xform_scale(float 2.0, float 3.0, float 4.0, ptr %stretch)
  call void @pbrt_xform_mul(ptr %rot, ptr %stretch, ptr %xf)
  call void @pbrt_camera_init(ptr %ortho, i32 1, ptr %xf, float 90.0, i32 12, i32 8, float -0.125, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -2.0, float 4.0, float -3.0, float 1.0)
  call void @pbrt_camera_find_min_diffs(ptr %ortho, ptr %md)
  %parallel = load %struct.PbrtCamMinDiff, ptr %md, align 4
  %step_x = extractvalue %struct.PbrtCamMinDiff %parallel, 0, 0
  %step_y = extractvalue %struct.PbrtCamMinDiff %parallel, 1, 1
  %turn_x = extractvalue %struct.PbrtCamMinDiff %parallel, 2, 0
  %step_x_ok = fcmp oeq float %step_x, 0.5
  %step_y_ok = fcmp oeq float %step_y, -0.5
  %parallel_ok = fcmp oeq float %turn_x, 0.0
  call void @c_check(i1 %step_x_ok)
  call void @c_check(i1 %step_y_ok)
  call void @c_check(i1 %parallel_ok)

  ; A finite lens shares the origin and changes the direction instead.
  call void @pbrt_camera_init(ptr %ortho, i32 1, ptr %xf, float 90.0, i32 12, i32 8, float 0.125, float 4.0, float 0.0, float 1.0, i32 -1, i32 1, float -2.0, float 4.0, float -3.0, float 1.0)
  call void @pbrt_camera_find_min_diffs(ptr %ortho, ptr %md)
  %focused = load %struct.PbrtCamMinDiff, ptr %md, align 4
  %lens_x = extractvalue %struct.PbrtCamMinDiff %focused, 0, 0
  %lens_y = extractvalue %struct.PbrtCamMinDiff %focused, 1, 1
  %angle = extractvalue %struct.PbrtCamMinDiff %focused, 2, 0
  %shared_x = fcmp oeq float %lens_x, 0.0
  %shared_y = fcmp oeq float %lens_y, 0.0
  %angular = fcmp ogt float %angle, 0.0
  call void @c_check(i1 %shared_x)
  call void @c_check(i1 %shared_y)
  call void @c_check(i1 %angular)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

@k_path_mix = private unnamed_addr constant [28 x i8] c"core/path_mix_differentials\00", align 1
@k_mix_mask = private unnamed_addr constant [30 x i8] c"tests/data/mix-footprint.pbrt\00", align 1
declare { %struct.TextureDiffs, i32 } @pbrt_simple_surface(ptr, i32, ptr, ptr, ptr, ptr, ptr, float, float)
declare { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr, i32, i32, ptr, ptr, ptr, ptr, ptr, float, float)

; CPU v4 picks the first child at a point and the second with the
; projected checkerboard footprint, in both precisions.
define internal void @test_path_mix_differentials() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %si = alloca %struct.SurfaceInteraction, align 4
  %diff = alloca %struct.PbrtRayDiff, align 4
  call void @c_begin(ptr @k_path_mix)
  call void @pbrt_scene_init(ptr %sc)
  %rc = call i32 @pbrt_parse_scene_file(ptr @k_mix_mask, ptr %sc)
  %parsed = icmp ne i32 %rc, 0
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %n = load i32, ptr %np, align 4
  %four = icmp eq i32 %n, 4
  %ready = and i1 %parsed, %four
  call void @c_check(i1 %ready)
  br i1 %ready, label %probe, label %done
probe:
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %tp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats = load ptr, ptr %mp, align 8
  %tex = load ptr, ptr %tp, align 8
  %z = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %s0 = insertvalue %struct.SurfaceInteraction zeroinitializer, %struct.Vec3f { float 2.0, float 0.0, float 0.0 }, 0
  %s1 = insertvalue %struct.SurfaceInteraction %s0, %struct.Vec3f %z, 2
  %s2 = insertvalue %struct.SurfaceInteraction %s1, %struct.Vec3f %z, 3
  %s3 = insertvalue %struct.SurfaceInteraction %s2, %struct.Vec3f %z, 4
  %s4 = insertvalue %struct.SurfaceInteraction %s3, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, 5
  %s5 = insertvalue %struct.SurfaceInteraction %s4, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, 6
  %s6 = insertvalue %struct.SurfaceInteraction %s5, %struct.Vec2f { float 0.25, float 0.25 }, 7
  %surface = insertvalue %struct.SurfaceInteraction %s6, i32 3, 9
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
  %mid = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %point = call { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr %mats, i32 %n, i32 3, ptr %tex, ptr %si, ptr null, ptr null, ptr null, float 0.0, float 0.0)
  %first = load i32, ptr %mid, align 4
  %first_ok = icmp eq i32 %first, 1
  call void @c_check(i1 %first_ok)
  %o = insertvalue %struct.Vec3f %z, float 2.0, 0
  %r0 = insertvalue %struct.PbrtRayDiff poison, %struct.Vec3f %o, 0
  %r1 = insertvalue %struct.PbrtRayDiff %r0, %struct.Vec3f %o, 1
  %r2 = insertvalue %struct.PbrtRayDiff %r1, %struct.Vec3f { float 2.0, float 0.0, float -1.0 }, 2
  %r = insertvalue %struct.PbrtRayDiff %r2, %struct.Vec3f { float 0.0, float 2.0, float -1.0 }, 3
  store %struct.PbrtRayDiff %r, ptr %diff, align 4
  store i32 3, ptr %mid, align 4
  %filtered = call { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr %mats, i32 %n, i32 3, ptr %tex, ptr %si, ptr %diff, ptr null, ptr null, float 1.0, float 0.0)
  %second = load i32, ptr %mid, align 4
  %second_ok = icmp eq i32 %second, 2
  call void @c_check(i1 %second_ok)
  %carry = extractvalue { %struct.TextureDiffs, i1 } %filtered, 1
  call void @c_check(i1 %carry)
  %uv = extractvalue { %struct.TextureDiffs, i1 } %filtered, 0, 0
  %uv_ok = fcmp oeq <4 x float> %uv, <float 2.0, float 0.0, float 0.0, float 2.0>
  %all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %uv_ok)
  call void @c_check(i1 %all)
  %projected = load %struct.PbrtRayDiff, ptr %diff, align 4
  %px = extractvalue %struct.PbrtRayDiff %projected, 0, 0
  %px_ok = fcmp oeq float %px, 4.0
  call void @c_check(i1 %px_ok)
  ; RandomWalk and SimplePath share the camera ray projection. SpawnRay
  ; drops the differential, so a later hit must not reuse those origins.
  store %struct.PbrtRayDiff %r, ptr %diff, align 4
  store i32 3, ptr %mid, align 4
  %simple = call { %struct.TextureDiffs, i32 } @pbrt_simple_surface(ptr %mats, i32 %n, ptr %tex, ptr %si, ptr %diff, ptr null, ptr null, float 1.0, float 0.0)
  %simple_id = extractvalue { %struct.TextureDiffs, i32 } %simple, 1
  %simple_ok = icmp eq i32 %simple_id, 2
  call void @c_check(i1 %simple_ok)
  %simple_uv = extractvalue { %struct.TextureDiffs, i32 } %simple, 0, 0
  %same = fcmp oeq <4 x float> %simple_uv, %uv
  %all_same = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %same)
  call void @c_check(i1 %all_same)
  store i32 3, ptr %mid, align 4
  %secondary = call { %struct.TextureDiffs, i32 } @pbrt_simple_surface(ptr %mats, i32 %n, ptr %tex, ptr %si, ptr null, ptr null, ptr null, float 0.0, float 0.0)
  %secondary_id = extractvalue { %struct.TextureDiffs, i32 } %secondary, 1
  %secondary_ok = icmp eq i32 %secondary_id, 1
  call void @c_check(i1 %secondary_ok)
  ; A selected interface must instead preserve the incoming ray until SkipIntersection.
  %white = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  store i32 6, ptr %white, align 4
  store %struct.PbrtRayDiff %r, ptr %diff, align 4
  store i32 3, ptr %mid, align 4
  %stop = call { %struct.TextureDiffs, i32 } @pbrt_simple_surface(ptr %mats, i32 %n, ptr %tex, ptr %si, ptr %diff, ptr null, ptr null, float 1.0, float 0.0)
  %stop_id = extractvalue { %struct.TextureDiffs, i32 } %stop, 1
  %stops = icmp eq i32 %stop_id, -1
  call void @c_check(i1 %stops)
  store i32 3, ptr %mid, align 4
  %iface = call { %struct.TextureDiffs, i1 } @pbrt_path_resolve_mix(ptr %mats, i32 %n, i32 3, ptr %tex, ptr %si, ptr %diff, ptr null, ptr null, float 1.0, float 0.0)
  %iface_child = load i32, ptr %mid, align 4
  %iface_ok = icmp eq i32 %iface_child, 2
  call void @c_check(i1 %iface_ok)
  %incoming = load %struct.PbrtRayDiff, ptr %diff, align 4
  %original = extractvalue %struct.PbrtRayDiff %incoming, 0, 0
  %original_ok = fcmp oeq float %original, 2.0
  call void @c_check(i1 %original_ok)
  br label %done
done:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

; Regression 5: Sensor lookup, sensor-space negative sRGB preservation, MixMaterial stochastic resolution, and ray/UV differentials
define internal void @test_reg_accuracy_parity() nounwind {
entry:
  %flt = alloca %struct.PbrtFilter, align 4
  %film = alloca %struct.PbrtFilm, align 8
  %img = alloca %struct.PbrtImage, align 8
  %mats = alloca [3 x %struct.PbrtMaterial], align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %xf = alloca %struct.Transform, align 16
  %cam = alloca %struct.PbrtCamera, align 16
  %md = alloca %struct.PbrtCamMinDiff, align 4
  %diff = alloca %struct.PbrtRayDiff, align 4
  call void @c_begin(ptr @n_c11)

  ; 1. Camera sensor table lookup (17 real sensors + cie1931=0)
  %sid_nk = call i32 @pbrt_film_lookup_sensor_id(ptr @s_nikon_d850)
  %sid_cie = call i32 @pbrt_film_lookup_sensor_id(ptr @s_cie1931)
  %k_nk0 = icmp sge i32 %sid_nk, 1
  %k_nk1 = icmp sle i32 %sid_nk, 17
  %k_cie = icmp eq i32 %sid_cie, 0
  call void @c_check(i1 %k_nk0)
  call void @c_check(i1 %k_nk1)
  call void @c_check(i1 %k_cie)

  ; 2. Film preserves negative out-of-gamut sRGB from monochromatic 520nm spectral sample
  call void @pbrt_filter_init_default(ptr %flt)
  %fok = call i32 @pbrt_film_init(ptr %film, i32 2, i32 2, i32 0, i32 0, i32 2, i32 2, float 1.0, ptr %flt)
  %fb = icmp ne i32 %fok, 0
  call void @c_check(i1 %fb)
  br i1 %fb, label %test_film, label %test_mix

test_film:
  %swl0 = insertvalue %struct.SampledWavelengths undef, <4 x float> <float 520.0, float 520.0, float 520.0, float 520.0>, 0
  %swl520 = insertvalue %struct.SampledWavelengths %swl0, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, 1
  call void @pbrt_film_add_sample(ptr %film, i32 0, i32 0, <4 x float> <float 100.0, float 100.0, float 100.0, float 100.0>, %struct.SampledWavelengths %swl520, float 1.0)
  %iok = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  %ib = icmp ne i32 %iok, 0
  call void @c_check(i1 %ib)
  br i1 %ib, label %chk_film, label %free_film

chk_film:
  %r520 = call float @lml_img_get_channel(ptr %img, i32 0, i32 0, i32 0, i32 0)
  %g520 = call float @lml_img_get_channel(ptr %img, i32 0, i32 0, i32 1, i32 0)
  %kr_neg = fcmp olt float %r520, f0xBD4CCCCD
  %kg_pos = fcmp ogt float %g520, 0.5
  call void @c_check(i1 %kr_neg)
  call void @c_check(i1 %kg_pos)
  call void @lml_img_free(ptr %img)
  br label %free_film

free_film:
  call void @pbrt_film_free(ptr %film)
  br label %test_mix

test_mix:
  ; 3. Stochastic MixMaterial resolution (kind==9) deterministically selects m0 or m1 and updates si->mat_id
  %mszp = getelementptr [3 x %struct.PbrtMaterial], ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 %msz, i1 false)
  %m2 = getelementptr [3 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 2
  %m2_k = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 0
  %m2_a = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 1
  %m2_b = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 2
  %m2_t = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 3
  %m2_amt = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 7
  store i32 9, ptr %m2_k, align 4
  store i32 0, ptr %m2_a, align 4
  store i32 1, ptr %m2_b, align 4
  store i32 -1, ptr %m2_t, align 4
  store float 0.5, ptr %m2_amt, align 4

  %siszp = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %sisz = ptrtoint ptr %siszp to i64
  call void @llvm.memset.p0.i64(ptr %si, i8 0, i64 %sisz, i1 false)
  %p_si = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.5, float 2.0)
  %wo_si = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %n_si = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %dpdu_si = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float 0.0, float 0.0)
  %dpdv_si = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 2.0, float 0.0)
  %si_wo_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_n_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %si_ns_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_dpdu_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %si_dpdv_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 6
  %si_mat_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  store %struct.Vec3f %p_si, ptr %si, align 4
  store %struct.Vec3f %wo_si, ptr %si_wo_p, align 4
  store %struct.Vec3f %n_si, ptr %si_n_p, align 4
  store %struct.Vec3f %n_si, ptr %si_ns_p, align 4
  store %struct.Vec3f %dpdu_si, ptr %si_dpdu_p, align 4
  store %struct.Vec3f %dpdv_si, ptr %si_dpdv_p, align 4
  store i32 2, ptr %si_mat_p, align 4

  %r0 = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 3, i32 2, ptr null, ptr %si)
  %r1 = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 3, i32 2, ptr null, ptr %si)
  %rmat = load i32, ptr %si_mat_p, align 4
  %km_eq = icmp eq i32 %r0, %r1
  %km_st = icmp eq i32 %r0, %rmat
  %km_0 = icmp eq i32 %r0, 0
  %km_1 = icmp eq i32 %r0, 1
  %km_child = or i1 %km_0, %km_1
  call void @c_check(i1 %km_eq)
  call void @c_check(i1 %km_st)
  call void @c_check(i1 %km_child)

  ; Reference: v4 HashFloat(p, wo, uint64_t(0), uint64_t(1)).
  ; Check which child is chosen, not only the marginal frequencies.
  store float 0.375, ptr %m2_amt, align 4
  br label %mix_samples
mix_samples:
  %mix_i = phi i32 [ 0, %test_mix ], [ %mix_next, %mix_samples ]
  %mix_bits = phi i64 [ 0, %test_mix ], [ %mix_out, %mix_samples ]
  %mix_count = phi i32 [ 0, %test_mix ], [ %mix_sum, %mix_samples ]
  %mix_x = uitofp i32 %mix_i to float
  store float %mix_x, ptr %si, align 4
  %mix_id = call i32 @pbrt_resolve_mix_material(ptr %mats, i32 3, i32 2, ptr null, ptr %si)
  %mix_sum = add i32 %mix_count, %mix_id
  %mix_shift = and i32 %mix_i, 63
  %mix_pos = zext i32 %mix_shift to i64
  %mix_val = zext i32 %mix_id to i64
  %mix_bit = shl i64 %mix_val, %mix_pos
  %mix_or = or i64 %mix_bits, %mix_bit
  %mix_first = icmp ult i32 %mix_i, 64
  %mix_out = select i1 %mix_first, i64 %mix_or, i64 %mix_bits
  %mix_next = add nuw nsw i32 %mix_i, 1
  %mix_more = icmp ult i32 %mix_next, 65536
  br i1 %mix_more, label %mix_samples, label %mix_checked
mix_checked:
  %mix_match = icmp eq i64 %mix_out, 12110408204062410082
  %mix_frequency = icmp eq i32 %mix_sum, 24464
  call void @c_check(i1 %mix_match)
  call void @c_check(i1 %mix_frequency)
  store %struct.Vec3f %p_si, ptr %si, align 4
  store float 0.5, ptr %m2_amt, align 4

  ; 4. Ray differentials & UV differentials (exact primary + approximate secondary)
  %ds1 = call float @pbrt_camera_diff_scale(i32 1)
  %ds16 = call float @pbrt_camera_diff_scale(i32 16)
  %kds1 = fcmp oeq float %ds1, 1.0
  %kds16 = fcmp oeq float %ds16, 0.25
  call void @c_check(i1 %kds1)
  call void @c_check(i1 %kds16)

  ; Perspective camera at origin looking +Z, fov=90 deg, 100x100 -> at z=2, screen spans [-2, 2], pixel step = 0.04; dpdu=(2,0,0) -> dudx ~ 0.02
  call void @pbrt_xform_identity(ptr %xf)
  ; A non-central lens sample has a nonzero Point3fi error even for
  ; identity. Its +Z direction must move the origin off the lens plane.
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 90.0, i32 100, i32 100, float 0.25, float 2.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  %lens_ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float 50.0, float 50.0 }, %struct.Vec2f { float 0.75, float 0.5 }, float 0.5)
  %lens_z = extractvalue %struct.Ray %lens_ray, 0, 2
  %lens_positive = fcmp ogt float %lens_z, 0.0
  call void @c_check(i1 %lens_positive)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 90.0, i32 100, i32 100, float 0.0, float 1000.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %md)
  %pf = insertvalue %struct.Vec2f { float 50.0, float 50.0 }, float 50.0, 1
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.0)
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %p0_z2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 2.0)
  store %struct.Vec3f %p0_z2, ptr %si, align 4
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.0, float 1.0, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %diff)
  %proj = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %proj_ok = extractvalue { %struct.TextureDiffs, i1 } %proj, 1
  call void @c_check(i1 %proj_ok)
  %uvd_p = extractvalue { %struct.TextureDiffs, i1 } %proj, 0, 0
  %dudx_p = extractelement <4 x float> %uvd_p, i32 0
  %adudx_p = call float @llvm.fabs.f32(float %dudx_p)
  %kd_p0 = fcmp ogt float %adudx_p, f0x3C75C28F ; > 0.015
  %kd_p1 = fcmp olt float %adudx_p, f0x3CCCCCCD ; < 0.025
  call void @c_check(i1 %kd_p0)
  call void @c_check(i1 %kd_p1)

  %uvd_a_foot = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %md, float 1.0, ptr %si, float 0.0)
  %uvd_a = extractvalue %struct.TextureDiffs %uvd_a_foot, 0
  %dudx_a = extractelement <4 x float> %uvd_a, i32 0
  %dvdx_a = extractelement <4 x float> %uvd_a, i32 1
  %adudx_a = call float @llvm.fabs.f32(float %dudx_a)
  %advdx_a = call float @llvm.fabs.f32(float %dvdx_a)
  %mag_a = fadd float %adudx_a, %advdx_a
  %kd_a0 = fcmp ogt float %mag_a, f0x3BA3D70A ; > 0.005
  %kd_a1 = fcmp olt float %mag_a, f0x3CF5C28F ; < 0.03
  call void @c_check(i1 %kd_a0)
  call void @c_check(i1 %kd_a1)

  ; GenerateRayDifferential offsets a perspective ray by one pixel,
  ; not a linear extrapolation of a 1/16-pixel perturbation.
  %off_pf = insertvalue %struct.Vec2f { float 88.0, float 21.0 }, float 88.0, 0
  %off_ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %off_pf, %struct.Vec2f zeroinitializer, float 0.5)
  %off_rd = extractvalue %struct.Ray %off_ray, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %off_pf, %struct.Vec2f zeroinitializer, float 0.5, float 1.0, %struct.Vec3f %ro, %struct.Vec3f %off_rd, ptr %diff)
  %off_res = load %struct.PbrtRayDiff, ptr %diff, align 4
  %auxx = extractvalue %struct.PbrtRayDiff %off_res, 2, 0
  %auxy = extractvalue %struct.PbrtRayDiff %off_res, 3, 1
  %auxx_delta = fsub float %auxx, f0x3F0F2F52
  %auxx_err = call float @llvm.fabs.f32(float %auxx_delta)
  %auxx_ok = fcmp olt float %auxx_err, f0x358637BD
  call void @c_check(i1 %auxx_ok)
  %auxy_delta = fsub float %auxy, f0x3ED07DF2
  %auxy_err = call float @llvm.fabs.f32(float %auxy_delta)
  %auxy_ok = fcmp olt float %auxy_err, f0x358637BD
  call void @c_check(i1 %auxy_ok)

  ; Reference CameraBase::Approximate_dp_dxy for P=(1,.5,2),
  ; dpdu=(2,0,0), dpdv=(0,2,0). Rotation about the viewing axis matters.
  store %struct.Vec3f { float 1.0, float 0.5, float 2.0 }, ptr %si, align 4
  %oblique_foot = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %md, float 1.0, ptr %si, float 0.0)
  %oblique = extractvalue %struct.TextureDiffs %oblique_foot, 0
  %ob0 = extractelement <4 x float> %oblique, i32 0
  %ob0_delta = fsub float %ob0, f0x3C449DA7
  %ob0_err = call float @llvm.fabs.f32(float %ob0_delta)
  %ob0_ok = fcmp olt float %ob0_err, f0x360637BD
  call void @c_check(i1 %ob0_ok)
  %ob1 = extractelement <4 x float> %oblique, i32 1
  %ob1_delta = fsub float %ob1, f0x3943FA38
  %ob1_err = call float @llvm.fabs.f32(float %ob1_delta)
  %ob1_ok = fcmp olt float %ob1_err, f0x360637BD
  call void @c_check(i1 %ob1_ok)
  %ob2 = extractelement <4 x float> %oblique, i32 2
  %ob2_delta = fsub float %ob2, f0xBBE1EEFB
  %ob2_err = call float @llvm.fabs.f32(float %ob2_delta)
  %ob2_ok = fcmp olt float %ob2_err, f0x360637BD
  call void @c_check(i1 %ob2_ok)
  %ob3 = extractelement <4 x float> %oblique, i32 3
  %ob3_delta = fsub float %ob3, f0xBC1DB8F6
  %ob3_err = call float @llvm.fabs.f32(float %ob3_delta)
  %ob3_ok = fcmp olt float %ob3_err, f0x360637BD
  call void @c_check(i1 %ob3_ok)

  ; With no minimum ray spread, the reference rotation of (13,9,12)
  ; cancels both transverse components exactly in FP32 and FP64.
  ; Contracting the frame dots leaves a spurious texture footprint.
  store %struct.PbrtCamMinDiff zeroinitializer, ptr %md, align 4
  store %struct.Vec3f {float 13.0, float 9.0, float 12.0}, ptr %si, align 4
  %no_spread = call %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %md, float 1.0, ptr %si, float 0.0)
  %no_uv = extractvalue %struct.TextureDiffs %no_spread, 0
  %no_uv_eq = fcmp oeq <4 x float> %no_uv, zeroinitializer
  %no_uv_bits = bitcast <4 x i1> %no_uv_eq to i4
  %no_uv_ok = icmp eq i4 %no_uv_bits, -1
  call void @c_check(i1 %no_uv_ok)

  ; The projected differential uses the normal-vector dot, not the
  ; plain vector dot used for the subsequent least squares solve.
  store %struct.Vec3f {float 1.75, float 0.25, float 0.0}, ptr %si, align 4
  store %struct.Vec3f {float f0x3F19999A, float f0x3F4CCCCD, float 0.0}, ptr %si_n_p, align 4
  %plane_x = insertvalue %struct.PbrtRayDiff zeroinitializer, %struct.Vec3f {float 0.0, float 1.0, float 0.0}, 2
  %plane_xy = insertvalue %struct.PbrtRayDiff %plane_x, %struct.Vec3f {float 0.0, float 1.0, float 0.0}, 3
  store %struct.PbrtRayDiff %plane_xy, ptr %diff, align 4
  %plane = call { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %plane_y = extractvalue { %struct.TextureDiffs, i1 } %plane, 0, 1, 1
  %plane_delta = fsub float %plane_y, 1.3125
  %plane_err = call float @llvm.fabs.f32(float %plane_delta)
  %plane_ok = fcmp olt float %plane_err, f0x3356BF95
  call void @c_check(i1 %plane_ok)
  store %struct.Vec3f %n_si, ptr %si_n_p, align 4

  ; Orthogonal 2^-26 tangents have a small but invertible determinant
  ; (2^-104). v4 only rejects a non-finite reciprocal.
  %small_u = call %struct.Vec3f @pbrt_vec3_make(float f0x32800000, float 0.0, float 0.0)
  %small_v = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float f0x32800000, float 0.0)
  store %struct.Vec3f %small_u, ptr %si_dpdu_p, align 4
  store %struct.Vec3f %small_v, ptr %si_dpdv_p, align 4
  %small_uv = call <4 x float> @pbrt_si_uv_diffs_from_dp(ptr %si, %struct.Vec3f %small_u, %struct.Vec3f %small_v)
  %small_ok = fcmp oeq <4 x float> %small_uv, <float 1.0, float 0.0, float 0.0, float 1.0>
  %small_bits = bitcast <4 x i1> %small_ok to i4
  %small_all = icmp eq i4 %small_bits, -1
  call void @c_check(i1 %small_all)

  call void @c_end()
  ret void
}

; Regression 6 (#556): Empty file, INT_MIN/overflow/bare +/-, large int->float, bool mismatch, Include cycle
define internal void @test_reg_parser_556_robust() nounwind {
entry:
  %lex = alloca %struct.PbrtLex, align 8
  %pl = alloca %struct.PbrtParamList, align 8
  %arena = alloca %struct.PbrtPlArena, align 8
  %cnt = alloca i32, align 4
  %sc = alloca %struct.PbrtScene, align 16
  call void @c_begin(ptr @n_c12)

  ; 1. Lexer / parameter parsing edge cases
  call void @pbrt_pl_arena_init(ptr %arena)
  call void @pbrt_lex_init(ptr %lex, ptr @s_556_pl, i64 254)
  call void @pbrt_pl_parse_arena(ptr %lex, ptr %pl, ptr %arena)

  ; vals = [-2147483648, 2147483647, 0, -1]
  store i32 0, ptr %cnt, align 4
  %iv = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_556_vals, ptr %cnt)
  %iv_c = load i32, ptr %cnt, align 4
  %ok_ivc = icmp eq i32 %iv_c, 4
  %ok_ivp = icmp ne ptr %iv, null
  %ok_iv = and i1 %ok_ivc, %ok_ivp
  call void @c_check(i1 %ok_iv)
  br i1 %ok_iv, label %chk_iv, label %after_iv
chk_iv:
  %iv0 = load i32, ptr %iv, align 4
  %iv1p = getelementptr i32, ptr %iv, i64 1
  %iv2p = getelementptr i32, ptr %iv, i64 2
  %iv3p = getelementptr i32, ptr %iv, i64 3
  %iv1 = load i32, ptr %iv1p, align 4
  %iv2 = load i32, ptr %iv2p, align 4
  %iv3 = load i32, ptr %iv3p, align 4
  %k_min = icmp eq i32 %iv0, -2147483648
  %k_max = icmp eq i32 %iv1, 2147483647
  %k_z = icmp eq i32 %iv2, 0
  %k_m1 = icmp eq i32 %iv3, -1
  call void @c_check(i1 %k_min)
  call void @c_check(i1 %k_max)
  call void @c_check(i1 %k_z)
  call void @c_check(i1 %k_m1)
  br label %after_iv

after_iv:
  ; bad_i = [+ - 2147483648 -2147483649] -> all rejected (count == 0)
  store i32 -1, ptr %cnt, align 4
  %bi = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_556_bad_i, ptr %cnt)
  %bi_c = load i32, ptr %cnt, align 4
  %ok_bi = icmp eq i32 %bi_c, 0
  call void @c_check(i1 %ok_bi)

  ; fvals = [10000000000] -> 1e10f
  store i32 0, ptr %cnt, align 4
  %fv = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_556_fvals, ptr %cnt)
  %fv_c = load i32, ptr %cnt, align 4
  %ok_fvc = icmp eq i32 %fv_c, 1
  %ok_fvp = icmp ne ptr %fv, null
  %ok_fv = and i1 %ok_fvc, %ok_fvp
  call void @c_check(i1 %ok_fv)
  br i1 %ok_fv, label %chk_fv, label %after_fv
chk_fv:
  %f0 = load float, ptr %fv, align 4
  %df = fsub float %f0, f0x501502F9
  %adf = call float @llvm.fabs.f32(float %df)
  %k_f0 = fcmp ole float %adf, 1024.0
  call void @c_check(i1 %k_f0)
  br label %after_fv

after_fv:
  ; b_ok = [true false] -> [1, 0]
  store i32 0, ptr %cnt, align 4
  %bo = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_556_b_ok, ptr %cnt)
  %bo_c = load i32, ptr %cnt, align 4
  %ok_boc = icmp eq i32 %bo_c, 2
  %ok_bop = icmp ne ptr %bo, null
  %ok_bo = and i1 %ok_boc, %ok_bop
  call void @c_check(i1 %ok_bo)
  br i1 %ok_bo, label %chk_bo, label %after_bo
chk_bo:
  %bo0 = load i32, ptr %bo, align 4
  %bo1p = getelementptr i32, ptr %bo, i64 1
  %bo1 = load i32, ptr %bo1p, align 4
  %k_bo0 = icmp eq i32 %bo0, 1
  %k_bo1 = icmp eq i32 %bo1, 0
  call void @c_check(i1 %k_bo0)
  call void @c_check(i1 %k_bo1)
  br label %after_bo

after_bo:
  ; b_bad = [123 "nope"], b_sbad = 123, i_sbad = -2147483649 -> all rejected (count == 0)
  store i32 -1, ptr %cnt, align 4
  %bb = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_556_b_bad, ptr %cnt)
  %bb_c = load i32, ptr %cnt, align 4
  %ok_bb = icmp eq i32 %bb_c, 0
  call void @c_check(i1 %ok_bb)

  store i32 -1, ptr %cnt, align 4
  %bsb = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_556_b_sbad, ptr %cnt)
  %bsb_c = load i32, ptr %cnt, align 4
  %ok_bsb = icmp eq i32 %bsb_c, 0
  call void @c_check(i1 %ok_bsb)

  store i32 -1, ptr %cnt, align 4
  %isb = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_556_i_sbad, ptr %cnt)
  %isb_c = load i32, ptr %cnt, align 4
  %ok_isb = icmp eq i32 %isb_c, 0
  call void @c_check(i1 %ok_isb)

  ; i_smin = -2147483648 -> 1 int == INT_MIN
  store i32 0, ptr %cnt, align 4
  %ism = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_556_i_smin, ptr %cnt)
  %ism_c = load i32, ptr %cnt, align 4
  %ok_ismc = icmp eq i32 %ism_c, 1
  %ok_ismp = icmp ne ptr %ism, null
  %ok_ism = and i1 %ok_ismc, %ok_ismp
  call void @c_check(i1 %ok_ism)
  br i1 %ok_ism, label %chk_ism, label %after_ism
chk_ism:
  %ism0 = load i32, ptr %ism, align 4
  %k_ism0 = icmp eq i32 %ism0, -2147483648
  call void @c_check(i1 %k_ism0)
  br label %after_ism

after_ism:
  call void @pbrt_lex_free(ptr %lex)
  call void @pbrt_pl_arena_free(ptr %arena)

  ; 1b. Duplicate parameter precedence must be last-wins (matching v4/c)
  call void @pbrt_pl_arena_init(ptr %arena)
  call void @pbrt_lex_init(ptr %lex, ptr @s_dup_pl, i64 352)
  call void @pbrt_pl_parse_arena(ptr %lex, ptr %pl, ptr %arena)
  store i32 0, ptr %cnt, align 4
  %da = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_dup_a, ptr %cnt)
  %da_c = load i32, ptr %cnt, align 4
  %ok_dac = icmp eq i32 %da_c, 1
  %ok_dap = icmp ne ptr %da, null
  %ok_da = and i1 %ok_dac, %ok_dap
  call void @c_check(i1 %ok_da)
  br i1 %ok_da, label %chk_da, label %after_da
chk_da:
  %da0 = load i32, ptr %da, align 4
  %k_da0 = icmp eq i32 %da0, 128
  call void @c_check(i1 %k_da0)
  br label %after_da
after_da:
  store i32 0, ptr %cnt, align 4
  %db = call ptr @pbrt_pl_get_ints(ptr %pl, ptr @k_dup_b, ptr %cnt)
  %db_c = load i32, ptr %cnt, align 4
  %ok_dbc = icmp eq i32 %db_c, 1
  %ok_dbp = icmp ne ptr %db, null
  %ok_db = and i1 %ok_dbc, %ok_dbp
  call void @c_check(i1 %ok_db)
  br i1 %ok_db, label %chk_db, label %after_db
chk_db:
  %db0 = load i32, ptr %db, align 4
  %k_db0 = icmp eq i32 %db0, 64
  call void @c_check(i1 %k_db0)
  br label %after_db
after_db:
  ; float dup_f -> 3.5
  store i32 0, ptr %cnt, align 4
  %dfp = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_dup_f, ptr %cnt)
  %df_c = load i32, ptr %cnt, align 4
  %ok_dfc = icmp eq i32 %df_c, 1
  %ok_dfp = icmp ne ptr %dfp, null
  %ok_df = and i1 %ok_dfc, %ok_dfp
  call void @c_check(i1 %ok_df)
  br i1 %ok_df, label %chk_df, label %after_df
chk_df:
  %df_v = load float, ptr %dfp, align 4
  %k_df = fcmp oeq float %df_v, 3.5
  call void @c_check(i1 %k_df)
  br label %after_df
after_df:
  ; string dup_s -> "second"
  %ds = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_dup_s, ptr null)
  %ok_dsp = icmp ne ptr %ds, null
  call void @c_check(i1 %ok_dsp)
  br i1 %ok_dsp, label %chk_ds, label %after_ds
chk_ds:
  %ds_eq = call i32 @lml_str_eq(ptr %ds, ptr @k_dup_second)
  %k_ds = icmp ne i32 %ds_eq, 0
  call void @c_check(i1 %k_ds)
  br label %after_ds
after_ds:
  ; rgb dup_c -> [0.4, 0.5, 0.6]
  store i32 0, ptr %cnt, align 4
  %dc = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_dup_c, ptr %cnt)
  %dc_c = load i32, ptr %cnt, align 4
  %ok_dcc = icmp eq i32 %dc_c, 3
  %ok_dcp = icmp ne ptr %dc, null
  %ok_dc = and i1 %ok_dcc, %ok_dcp
  call void @c_check(i1 %ok_dc)
  br i1 %ok_dc, label %chk_dc, label %after_dc
chk_dc:
  %dc0 = load float, ptr %dc, align 4
  %dc2p = getelementptr float, ptr %dc, i64 2
  %dc2 = load float, ptr %dc2p, align 4
  %dc0_d = fsub float %dc0, f0x3ECCCCCD
  %dc0_a = call float @llvm.fabs.f32(float %dc0_d)
  %k_dc0 = fcmp olt float %dc0_a, f0x3A83126F
  %dc2_d = fsub float %dc2, f0x3F19999A
  %dc2_a = call float @llvm.fabs.f32(float %dc2_d)
  %k_dc2 = fcmp olt float %dc2_a, f0x3A83126F
  call void @c_check(i1 %k_dc0)
  call void @c_check(i1 %k_dc2)
  br label %after_dc
after_dc:
  ; rgb then texture dup_t -> tex_name == "tex_last", get_str returns fallback (type_kind == 3 guard)
  %dt_tex = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_dup_t)
  %ok_dtp = icmp ne ptr %dt_tex, null
  call void @c_check(i1 %ok_dtp)
  br i1 %ok_dtp, label %chk_dt, label %after_dt
chk_dt:
  %dt_eq = call i32 @lml_str_eq(ptr %dt_tex, ptr @k_dup_tex_last)
  %k_dt = icmp ne i32 %dt_eq, 0
  call void @c_check(i1 %k_dt)
  br label %after_dt
after_dt:
  %dt_str = call ptr @pbrt_pl_get_str(ptr %pl, ptr @k_dup_t, ptr @k_dup_fallback)
  %dt_fb_eq = call i32 @lml_str_eq(ptr %dt_str, ptr @k_dup_fallback)
  %k_dt_fb = icmp ne i32 %dt_fb_eq, 0
  call void @c_check(i1 %k_dt_fb)
  ; texture then rgb dup_u -> tex_name == null, floats == [0.7, 0.8, 0.9]
  %du_tex = call ptr @pbrt_pl_get_tex_name(ptr %pl, ptr @k_dup_u)
  %k_du_tn = icmp eq ptr %du_tex, null
  call void @c_check(i1 %k_du_tn)
  store i32 0, ptr %cnt, align 4
  %du = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_dup_u, ptr %cnt)
  %du_c = load i32, ptr %cnt, align 4
  %ok_duc = icmp eq i32 %du_c, 3
  %ok_dup = icmp ne ptr %du, null
  %ok_du = and i1 %ok_duc, %ok_dup
  call void @c_check(i1 %ok_du)
  br i1 %ok_du, label %chk_du, label %after_du
chk_du:
  %du0 = load float, ptr %du, align 4
  %du0_d = fsub float %du0, f0x3F333333
  %du0_a = call float @llvm.fabs.f32(float %du0_d)
  %k_du0 = fcmp olt float %du0_a, f0x3A83126F
  call void @c_check(i1 %k_du0)
  br label %after_du
after_du:
  call void @pbrt_lex_free(ptr %lex)
  call void @pbrt_pl_arena_free(ptr %arena)

  ; 2. Empty file parses cleanly
  %we = call i32 @test_write_scene(ptr @p_556_empty, ptr @s_556_empty)
  %we_ok = icmp ne i32 %we, 0
  call void @c_check(i1 %we_ok)
  call void @pbrt_scene_init(ptr %sc)
  %pe = call i32 @pbrt_parse_scene_file(ptr @p_556_empty, ptr %sc)
  %pe_ok = icmp ne i32 %pe, 0
  call void @c_check(i1 %pe_ok)
  call void @pbrt_scene_free(ptr %sc)
  %re = call i32 @lml_fs_remove(ptr @p_556_empty)

  ; Verify C -> B -> A with both relative spellings before making cycles.
  %wl = call i32 @test_write_scene(ptr @p_556_cyc_a, ptr @s_556_leaf)
  %wch = call i32 @test_write_scene(ptr @p_556_cyc_b, ptr @s_556_chain)
  %wc = call i32 @test_write_scene(ptr @p_556_cyc_c, ptr @s_556_cyc_c)
  %chain0 = and i32 %wl, %wch
  %chain = and i32 %chain0, %wc
  %chain_ok = icmp ne i32 %chain, 0
  call void @c_check(i1 %chain_ok)
  call void @pbrt_scene_init(ptr %sc)
  %pc = call i32 @pbrt_parse_scene_file(ptr @p_556_cyc_c, ptr %sc)
  %pc_ok = icmp ne i32 %pc, 0
  call void @c_check(i1 %pc_ok)
  call void @pbrt_scene_free(ptr %sc)

  ; Reject direct A -> A and indirect B -> C -> B recursion.
  %wa = call i32 @test_write_scene(ptr @p_556_cyc_a, ptr @s_556_cyc_a)
  %wb = call i32 @test_write_scene(ptr @p_556_cyc_b, ptr @s_556_cyc_b)
  %wab = and i32 %wa, %wb
  %wab_ok = icmp ne i32 %wab, 0
  call void @c_check(i1 %wab_ok)

  call void @pbrt_scene_init(ptr %sc)
  %pa = call i32 @pbrt_parse_scene_file(ptr @p_556_cyc_a, ptr %sc)
  %pa_fail = icmp eq i32 %pa, 0
  call void @c_check(i1 %pa_fail)
  call void @pbrt_scene_free(ptr %sc)

  call void @pbrt_scene_init(ptr %sc)
  %pb = call i32 @pbrt_parse_scene_file(ptr @p_556_cyc_b, ptr %sc)
  %pb_fail = icmp eq i32 %pb, 0
  call void @c_check(i1 %pb_fail)
  call void @pbrt_scene_free(ptr %sc)

  %ra = call i32 @lml_fs_remove(ptr @p_556_cyc_a)
  %rb = call i32 @lml_fs_remove(ptr @p_556_cyc_b)
  %rc = call i32 @lml_fs_remove(ptr @p_556_cyc_c)

  call void @c_end()
  ret void
}

@n_sequence = private unnamed_addr constant [26 x i8] c"core/v4_sampler_sequences\00", align 1

; Raw FP32 bit patterns returned by v4's CPU samplers, default randomizers.
; Seed 7, 48x40, pixel (5,7), sample 3, 1024 spp: wavelength, pixel.xy,
; time, lens.xy, light selector and light.xy, in GetCameraSample / Path order.
@v4_samples = private unnamed_addr constant [4 x [9 x i32]] [
  [9 x i32] [i32 1037462122, i32 1043672764, i32 1058857700, i32 1064322039, i32 1054547836, i32 1042034283, i32 1052509664, i32 1058277918, i32 1050963791],
  [9 x i32] [i32 1059037210, i32 1054450420, i32 1056247389, i32 1056072504, i32 1057885616, i32 1064690618, i32 1064643931, i32 1059112737, i32 1062499958],
  [9 x i32] [i32 1047398631, i32 1056997376, i32 1062591537, i32 1064766620, i32 1061273379, i32 1058488102, i32 1053727475, i32 1059875857, i32 1063578524],
  [9 x i32] [i32 1045148723, i32 1062666240, i32 1052377088, i32 1049601810, i32 1057729754, i32 1059190065, i32 1062278361, i32 1029746355, i32 1058991927]
], align 4

define internal void @check_sample_bits(float %got, ptr captures(none) %expected, i64 %i) nounwind {
entry:
  %p = getelementptr i32, ptr %expected, i64 %i
  %want = load i32, ptr %p, align 4
  %bits = bitcast float %got to i32
  %same = icmp eq i32 %bits, %want
  call void @c_check(i1 %same)
  ret void
}

declare <4 x float> @pbrt_fast_exp4(<4 x float>) nounwind memory(none)
declare void @pbrt_seed_medium_rng(ptr captures(none), float, float) nounwind memory(argmem: write)
declare void @pbrt_seed_wavefront_medium_rng(ptr captures(none), %struct.Vec3f, %struct.Vec3f, float, i32, i32, i32, i32, i32) nounwind memory(argmem: write)
declare void @pbrt_seed_shadow_rng(ptr captures(none), %struct.Vec3f, %struct.Vec3f, i32, i32, i32, i32, i32) nounwind memory(argmem: write)
declare float @pbrt_rng_uniform_f32(ptr captures(none)) nounwind memory(argmem: readwrite)
declare <4 x float> @pbrt_path_li(ptr, %struct.Ray, %struct.SampledWavelengths, ptr) nounwind
declare <4 x float> @pbrt_volpath_li(ptr, %struct.Ray, %struct.SampledWavelengths, ptr) nounwind

; v4 RNG(Hash(u0), Hash(u1)) and wavefront RNG(Hash(o), Hash(d) ^
; Hash(Point2i(-17, 9), 117, 3, -7)). The signed zero in d matters.
@n_vol_rng = private unnamed_addr constant [25 x i8] c"core/volpath_rng_streams\00", align 1
@v4_segment = private unnamed_addr constant [5 x i32] [i32 1051811760, i32 1060378245, i32 1065228623, i32 1049912141, i32 1030411934], align 4
@v4_shadow = private unnamed_addr constant [5 x i32] [i32 1042176681, i32 1061063978, i32 1059626597, i32 1020567346, i32 1064213480], align 4

@v4_wavefront = private unnamed_addr constant [5 x i32] [i32 1062331104, i32 1026828124, i32 1060687156, i32 1043908202, i32 1064977629], align 4

define internal void @test_volpath_rng() nounwind {
entry:
  %seg = alloca %struct.PbrtRNG, align 8
  %wf = alloca %struct.PbrtRNG, align 8
  %sh = alloca %struct.PbrtRNG, align 8
  call void @c_begin(ptr @n_vol_rng)
  ; Reference v4 spectral FastExp keeps exp(-100) nonzero.
  %tr = call <4 x float> @pbrt_fast_exp4(<4 x float> <float 0.0, float -0.25, float -1.0, float -100.0>)
  %te = fcmp oeq <4 x float> %tr, <float f0x3F800000, float f0x3F475F7D, float f0x3EBC5AB2, float f0x0000001B>
  %mask = bitcast <4 x i1> %te to i4
  %all = icmp eq i4 %mask, -1
  call void @c_check(i1 %all)
  call void @pbrt_seed_medium_rng(ptr %seg, float 0.25, float 0.75)
  call void @pbrt_seed_shadow_rng(ptr %sh, %struct.Vec3f {float 1.0, float -2.0, float 0.5}, %struct.Vec3f {float 0.5, float -0.0, float -1.0}, i32 -17, i32 9, i32 117, i32 3, i32 -7)
  call void @pbrt_seed_wavefront_medium_rng(ptr %wf, %struct.Vec3f {float 1.0, float -2.0, float 0.5}, %struct.Vec3f {float 0.5, float -0.0, float -1.0}, float 4.0, i32 10, i32 31, i32 19, i32 2, i32 -7)
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %a = call float @pbrt_rng_uniform_f32(ptr %seg)
  %b = call float @pbrt_rng_uniform_f32(ptr %sh)
  call void @check_sample_bits(float %a, ptr @v4_segment, i64 %i)
  call void @check_sample_bits(float %b, ptr @v4_shadow, i64 %i)
  %c = call float @pbrt_rng_uniform_f32(ptr %wf)
  call void @check_sample_bits(float %c, ptr @v4_wavefront, i64 %i)
  %next = add nuw i64 %i, 1
  %more = icmp ult i64 %next, 5
  br i1 %more, label %loop, label %done
done:
  call void @c_end()
  ret void
}

@n_shadow_dim = private unnamed_addr constant [30 x i8] c"core/shadow_medium_dimensions\00", align 1
@k_shadow_file = private unnamed_addr constant [40 x i8] c"build/test_tmp/pbrt_ll_shadow_dims.pbrt\00", align 1
@k_shadow_scene = private unnamed_addr constant [554 x i8] c"Film \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0ACamera \22perspective\22\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22\0AWorldBegin\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [0 0 0] \22rgb sigma_s\22 [0.000001 0.000001 0.000001]\0ALightSource \22point\22 \22point3 from\22 [5 0 0] \22rgb I\22 [40 40 40]\0AAttributeBegin\0AMaterial \22interface\22\0AMediumInterface \22fog\22 \22\22\0AShape \22sphere\22 \22float radius\22 1\0AMediumInterface \22\22 \22fog\22\0AShape \22sphere\22 \22float radius\22 2\0AAttributeEnd\0ATranslate -3 0 0\0AMaterial \22diffuse\22\0AShape \22sphere\22 \22float radius\22 0.5\0A\00", align 1

declare <4 x float> @pbrt_volpath_sample_ld(ptr, ptr, %struct.Vec3f, %struct.Vec3f, i32, float, <4 x float>, ptr, <4 x float>, <4 x float>) nounwind

; Sobol starts at dimension 2. Selecting the point light and sampling
; it use three dimensions. The first medium alone needs two more.
define internal void @check_shadow_dimensions(ptr %sc, float %x, i32 %medium, i32 %want, i1 %visible) nounwind {
entry:
  %sam = alloca %struct.PbrtSampler, align 8
  call void @pbrt_sampler_init(ptr %sam, i32 3, i32 8, i32 7)
  call void @pbrt_sampler_set_resolution(ptr %sam, i32 8, i32 8)
  call void @pbrt_sampler_start_pixel(ptr %sam, i32 4, i32 4, i32 0, i32 2)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lambda = extractvalue %struct.SampledWavelengths %swl, 0
  %o = insertvalue %struct.Vec3f zeroinitializer, float %x, 0
  %ld = call <4 x float> @pbrt_volpath_sample_ld(ptr %sc, ptr null, %struct.Vec3f %o, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, i32 %medium, float 0.0, <4 x float> %lambda, ptr %sam, <4 x float> splat (float 1.0), <4 x float> splat (float 1.0))
  %dim = getelementptr %struct.PbrtSampler, ptr %sam, i64 0, i32 5
  %d = load i32, ptr %dim, align 4
  %matched = icmp eq i32 %d, %want
  call void @c_check(i1 %matched)
  %value = extractelement <4 x float> %ld, i32 0
  %lit = fcmp ogt float %value, 0.0
  %black = fcmp oeq float %value, 0.0
  %ok = select i1 %visible, i1 %lit, i1 %black
  call void @c_check(i1 %ok)
  ret void
}

define internal void @test_shadow_dimensions() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @c_begin(ptr @n_shadow_dim)
  call void @pbrt_scene_init(ptr %sc)
  %w = call i32 @test_write_scene(ptr @k_shadow_file, ptr @k_shadow_scene)
  %written = icmp ne i32 %w, 0
  call void @c_check(i1 %written)
  br i1 %written, label %parse, label %end
parse:
  %p = call i32 @pbrt_parse_scene_file(ptr @k_shadow_file, ptr %sc)
  %parsed = icmp ne i32 %p, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %finish, label %end
finish:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %f, 0
  call void @c_check(i1 %ready)
  br i1 %ready, label %check, label %end
check:
  ; Light at x=5. A blocker at -3 precedes both interface spheres.
  call void @check_shadow_dimensions(ptr %sc, float 3.0, i32 -1, i32 5, i1 true)
  call void @check_shadow_dimensions(ptr %sc, float -4.0, i32 0, i32 5, i1 false)
  call void @check_shadow_dimensions(ptr %sc, float 3.0, i32 0, i32 7, i1 true)
  ; Enter fog from vacuum, then start in fog and cross fog/vacuum/fog.
  call void @check_shadow_dimensions(ptr %sc, float 1.5, i32 -1, i32 7, i1 true)
  call void @check_shadow_dimensions(ptr %sc, float 0.0, i32 0, i32 7, i1 true)
  br label %end
end:
  call void @pbrt_scene_free(ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @k_shadow_file)
  call void @c_end()
  ret void
}

; In the one-wall scene both rays hit exactly one diffuse surface and
; escape. Sobol starts at 2. Direct lighting and BSDF use 1+2 each.
; Only VolPath reserves uRR at depth one, even though it cannot terminate.
define internal void @check_first_bounce_dimensions(ptr %sc) nounwind {
entry:
  %sam = alloca %struct.PbrtSampler, align 8
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %sc, %struct.Vec2f {float 4.25, float 4.0}, %struct.Vec2f zeroinitializer, float 0.5)
  %lambda = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  call void @pbrt_sampler_init(ptr %sam, i32 3, i32 8, i32 7)
  call void @pbrt_sampler_set_resolution(ptr %sam, i32 8, i32 8)
  %dim = getelementptr %struct.PbrtSampler, ptr %sam, i64 0, i32 5
  call void @pbrt_sampler_start_pixel(ptr %sam, i32 4, i32 4, i32 0, i32 2)
  %p = call <4 x float> @pbrt_path_li(ptr %sc, %struct.Ray %ray, %struct.SampledWavelengths %lambda, ptr %sam)
  %pd = load i32, ptr %dim, align 4
  %ok_p = icmp eq i32 %pd, 8
  call void @c_check(i1 %ok_p)
  call void @pbrt_sampler_start_pixel(ptr %sam, i32 4, i32 4, i32 0, i32 2)
  %v = call <4 x float> @pbrt_volpath_li(ptr %sc, %struct.Ray %ray, %struct.SampledWavelengths %lambda, ptr %sam)
  %vd = load i32, ptr %dim, align 4
  %ok_v = icmp eq i32 %vd, 9
  call void @c_check(i1 %ok_v)
  ret void
}

@n_mesh_dim = private unnamed_addr constant [27 x i8] c"core/mesh_light_dimensions\00", align 1
@k_mesh_dim_file = private unnamed_addr constant [39 x i8] c"build/test_tmp/pbrt_ll_light_dims.pbrt\00", align 1
@k_mesh_dim = private unnamed_addr constant [583 x i8] c"LookAt 0 1 3  0 1 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22zsobol\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 4 \22string lightsampler\22 \22bvh\22\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22rgb L\22 [10 10 10] \22bool twosided\22 true\0AShape \22trianglemesh\22 \22point3 P\22 [-1 3 1 1 3 1 0 3 0 -1 3 0] \22integer indices\22 [0 1 2 0 2 3]\0AAttributeEnd\0AMaterial \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.5 0.3 ]\0AShape \22trianglemesh\22 \22point3 P\22 [ -2 0 -2 2 0 -2 2 3 -2 -2 3 -2 ] \22integer indices\22 [ 0 1 2 0 2 3 ]\0A\0A\00", align 1

define internal void @test_mesh_dimensions() nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %power = alloca %struct.PbrtLightSampler, align 8
  %sc = alloca %struct.PbrtScene, align 16
  call void @c_begin(ptr @n_mesh_dim)
  call void @pbrt_scene_init(ptr %sc)
  %w = call i32 @test_write_scene(ptr @k_mesh_dim_file, ptr @k_mesh_dim)
  %pw = icmp ne i32 %w, 0
  call void @c_check(i1 %pw)
  br i1 %pw, label %parse, label %end
parse:
  %p = call i32 @pbrt_parse_scene_file(ptr @k_mesh_dim_file, ptr %sc)
  %parsed = icmp ne i32 %p, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %finish, label %end
finish:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %f, 0
  call void @c_check(i1 %ready)
  br i1 %ready, label %check, label %end
check:
  call void @check_first_bounce_dimensions(ptr %sc)
  %cnt = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n = load i32, ptr %cnt, align 4
  %two = icmp eq i32 %n, 2
  call void @c_check(i1 %two)
  br i1 %two, label %verify, label %end
verify:
  %ap = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %mp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %lights = load ptr, ptr %ap, align 8
  %meshes = load ptr, ptr %mp, align 8
  %a0p = getelementptr %struct.PbrtLight, ptr %lights, i64 0, i32 6
  %a1p = getelementptr %struct.PbrtLight, ptr %lights, i64 1, i32 6
  %a0 = load float, ptr %a0p, align 4
  %a1 = load float, ptr %a1p, align 4
  %first = fcmp oeq float %a0, 1.0
  %second = fcmp oeq float %a1, 0.5
  call void @c_check(i1 %first)
  call void @c_check(i1 %second)
  store %struct.PbrtLightSampler zeroinitializer, ptr %power, align 8
  call void @pbrt_light_sampler_init(ptr %power, i32 1, ptr %lights, i32 2, ptr %meshes)
  %p0 = call float @pbrt_light_sampler_pmf(ptr %power, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 0)
  %p1 = call float @pbrt_light_sampler_pmf(ptr %power, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 1)
  call void @check_abs_error(float %p0, float f0x3F2AAAAB, float f0x358637BD)
  call void @check_abs_error(float %p1, float f0x3EAAAAAB, float f0x358637BD)
  call void @pbrt_light_sampler_free(ptr %power)
  ; The same second face must be recovered at a BSDF hit. The ray
  ; starts at world (-.75,0,.25) minus the camera origin (0,1,3).
  %hit = call i32 @pbrt_tri_intersect(ptr %meshes, i32 0, i32 1, %struct.Vec3f {float -0.75, float -1.0, float -2.75}, %struct.Vec3f {float 0.0, float 1.0, float 0.0}, float 10.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  call void @c_check(i1 %found)
  br i1 %found, label %hit_light, label %end
hit_light:
  %idp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %id = load i32, ptr %idp, align 4
  %correct = icmp eq i32 %id, 1
  call void @c_check(i1 %correct)
  br label %end
end:
  call void @pbrt_scene_free(ptr %sc)
  %removed = call i32 @lml_fs_remove(ptr @k_mesh_dim_file)
  call void @c_end()
  ret void
}

@n_filter_table = private unnamed_addr constant [23 x i8] c"core/v4_filter_sampler\00", align 1

declare float @pbrt_filter_eval(ptr, %struct.Vec2f)
declare float @pbrt_filter_integral(ptr)

; v4 Filter::Evaluate, Integral and FilterSampler::Sample, including an
; asymmetric Gaussian, an interior point and negative Mitchell/Lanczos lobes.
define internal void @check_abs_error(float %v, float %want, float %tol) nounwind {
entry:
  %d = fsub float %v, %want
  %a = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %a, %tol
  call void @c_check(i1 %ok)
  ret void
}

@n_spherical_tri = private unnamed_addr constant [27 x i8] c"core/triangle_incident_mis\00", align 1
@tri_pos = private constant [12 x float] [ float -1.0, float 3.0, float 1.0, float 1.0, float 3.0, float 1.0, float 0.0, float 3.0, float 0.0, float -1.0, float 3.0, float 0.0 ], align 4
; Both triangles use Ptex face 73. Reverse PDFs still use local geometry.
@tri_idx = private constant [8 x i32] [ i32 0, i32 1, i32 2, i32 0, i32 2, i32 3, i32 73, i32 73 ], align 4

declare %struct.LightLiSample @pbrt_bdpt_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, ptr, ptr)
declare %struct.LightLiSample @pbrt_path_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_area_pdf(ptr, %struct.Vec2f)
declare float @pbrt_path_area_pdf(ptr, ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f)

; v4 SampleSphericalTriangle and InvertSphericalTriangleSample values for
; one face. The light PMF (2/3) is not part of the conditional density.
define internal void @check_projected(ptr %light, ptr %mesh, %struct.Vec3f %ns, float %x, float %z, float %fwd, float %rev) nounwind {
entry:
  %err = alloca %struct.Vec3f, align 4
  %nl = alloca %struct.Vec3f, align 4
  %p = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float -2.0)
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %s = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr %mesh, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f { float 0.1875, float 0.75 }, float 0.625, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>)
  %valid = extractvalue %struct.LightLiSample %s, 5
  %ok = icmp eq i32 %valid, 1
  call void @c_check(i1 %ok)
  %wi = extractvalue %struct.LightLiSample %s, 1
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %pt = extractvalue %struct.LightLiSample %s, 3
  %px = extractvalue %struct.Vec3f %pt, 0
  %pz = extractvalue %struct.Vec3f %pt, 2
  ; BDPT must sample the same projected face and preserve its endpoint
  ; normal for emission densities, even for a medium reference vertex.
  %b = call %struct.LightLiSample @pbrt_bdpt_sample_li(ptr %light, ptr %mesh, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f { float 0.1875, float 0.75 }, float 0.625, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>, ptr %nl, ptr %err)
  %bpdf = extractvalue %struct.LightLiSample %b, 2
  %bx = extractvalue %struct.LightLiSample %b, 3, 0
  %bz = extractvalue %struct.LightLiSample %b, 3, 2
  %bn = load %struct.Vec3f, ptr %nl, align 4
  %by = extractvalue %struct.Vec3f %bn, 1
  %density = fcmp oeq float %bpdf, %pdf
  %xok = fcmp oeq float %bx, %px
  %zok = fcmp oeq float %bz, %pz
  %normal = fcmp oeq float %by, 1.0
  call void @c_check(i1 %density)
  call void @c_check(i1 %xok)
  call void @c_check(i1 %zok)
  call void @c_check(i1 %normal)
  %query = call float @pbrt_path_area_pdf(ptr %light, ptr %mesh, i32 73, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec3f %pt, %struct.Vec3f %n, %struct.Vec3f %wi, %struct.Vec2f zeroinitializer)
  %wrong = call float @pbrt_path_area_pdf(ptr %light, ptr %mesh, i32 1, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec3f %pt, %struct.Vec3f %n, %struct.Vec3f %wi, %struct.Vec2f zeroinitializer)
  %zero = fcmp oeq float %wrong, 0.0
  call void @c_check(i1 %zero)
  call void @check_abs_error(float %px, float %x, float f0x37FBA882)
  call void @check_abs_error(float %pz, float %z, float f0x37FBA882)
  call void @check_abs_error(float %pdf, float %fwd, float f0x399D4952)
  call void @check_abs_error(float %query, float %rev, float f0x3A83126F)
  ret void
}

; Extremely small and nearly hemispherical faces must use the old uniform
; area draw, *and* evaluate its matching converted density at a BSDF hit.
define internal void @check_triangle_fallback(ptr %light, ptr %mesh, %struct.Vec3f %p) nounwind {
entry:
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %s = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr %mesh, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f { float 0.25, float 0.75 }, float 0.125, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>)
  %ref = call %struct.LightLiSample @pbrt_light_sample_li(ptr %light, ptr %mesh, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec2f { float 0.25, float 0.75 }, float 0.125, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>, i32 1)
  %wi = extractvalue %struct.LightLiSample %s, 1
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %baseline = extractvalue %struct.LightLiSample %ref, 2
  %pt = extractvalue %struct.LightLiSample %s, 3
  %query = call float @pbrt_path_area_pdf(ptr %light, ptr %mesh, i32 73, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %pt, %struct.Vec3f %n, %struct.Vec3f %wi, %struct.Vec2f zeroinitializer)
  %positive = fcmp ogt float %pdf, 0.0
  %finite = fcmp olt float %pdf, f0x7F800000
  %same = fcmp oeq float %pdf, %baseline
  %reverse = fcmp oeq float %pdf, %query
  call void @c_check(i1 %positive)
  call void @c_check(i1 %finite)
  call void @c_check(i1 %same)
  call void @c_check(i1 %reverse)
  ret void
}

%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f) nounwind memory(read)
declare %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)

declare void @pbrt_light_pdf_le(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, ptr, ptr, %struct.Vec2f)
declare float @pbrt_light_infinite_origin_pdf(ptr, %struct.Vec3f, %struct.Vec3f) memory(read)
@c_emap_name = private unnamed_addr constant [21 x i8] c"core/mapped_emitters\00"
@c_emap_path = private unnamed_addr constant [29 x i8] c"tests/data/mapped-beams.pbrt\00"

; Reference SampleLe and PDF_Le may differ after the round trip.
define internal void @check_mapped_emission(ptr %light, float %dir_x, float %L, float %pdf, float %reverse) nounwind {
entry:
  %le = alloca %struct.LightLeSample, align 32
  %pp = alloca float, align 8
  %pd = alloca float, align 8
  %sampled = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f { float 0.73828125, float 0.18359375 }, %struct.Vec2f zeroinitializer, float 0.0, <4 x float> <float 460.0, float 550.0, float 625.0, float 730.0>, ptr %le)
  %valid = icmp ne i32 %sampled, 0
  call void @c_check(i1 %valid)
  br i1 %valid, label %check, label %done
check:
  %sp = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 1
  %sd = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 2
  %sf = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 5
  %p = load %struct.Vec3f, ptr %sp, align 4
  %d = load %struct.Vec3f, ptr %sd, align 4
  %x = extractvalue %struct.Vec3f %d, 0
  %intensity = load float, ptr %le, align 4
  %density = load float, ptr %sf, align 4
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, %struct.Vec3f %d, i32 0, ptr %pp, ptr %pd, %struct.Vec2f zeroinitializer)
  %query = load float, ptr %pd, align 4
  %dx_ok = fcmp oeq float %x, %dir_x
  %L_ok = fcmp oeq float %intensity, %L
  %sample_ok = fcmp oeq float %density, %pdf
  %query_ok = fcmp oeq float %query, %reverse
  call void @c_check(i1 %dx_ok)
  call void @c_check(i1 %L_ok)
  call void @c_check(i1 %sample_ok)
  call void @c_check(i1 %query_ok)
  br label %done
done:
  ret void
}

define internal void @test_mapped_emitters() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @c_begin(ptr @c_emap_name)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @c_emap_path, ptr %sc)
  %parsed = icmp ne i32 %p, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %finish, label %end
finish:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n = load i32, ptr %np
  %single = icmp eq i32 %n, 4
  %ok = icmp ne i32 %f, 0
  %ready = and i1 %ok, %single
  call void @c_check(i1 %ready)
  br i1 %ready, label %incident, label %end
incident:
  %light = load ptr, ptr %lp
  %source0 = getelementptr %struct.PbrtLight, ptr %light, i64 0
  call void @check_mapped_emission(ptr %source0, float f0xBCA8D210, float f0x3E059F56, float f0x3DA32697, float f0x3DA32697)
  %source1 = getelementptr %struct.PbrtLight, ptr %light, i64 1
  call void @check_mapped_emission(ptr %source1, float f0x3DA9914C, float f0x3CC4F3F2, float f0x3DC0046F, float f0x3DC00471)
  %source2 = getelementptr %struct.PbrtLight, ptr %light, i64 2
  call void @check_mapped_emission(ptr %source2, float f0x3F3E1DEC, float f0x3E5D7847, float f0x3F842630, float f0x3F84262F)
  %source3 = getelementptr %struct.PbrtLight, ptr %light, i64 3
  call void @check_mapped_emission(ptr %source3, float f0x3F4727B9, float f0x3DACA15C, float f0x3F411F7F, float f0x3F411F7C)
  br label %end
end:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

@c_direction_name = private unnamed_addr constant [22 x i8] c"core/light_directions\00"
@c_direction_path = private unnamed_addr constant [33 x i8] c"tests/data/light-directions.pbrt\00"

; Two coincident disks emit into opposite hemispheres. The distant light's
; local direction must survive a translation larger than its endpoints.
define internal void @test_light_directions() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @c_begin(ptr @c_direction_name)
  call void @pbrt_scene_init(ptr %sc)
  %r = call i32 @pbrt_parse_scene_file(ptr @c_direction_path, ptr %sc)
  %parsed = icmp ne i32 %r, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %finish, label %end
finish:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %count = load i32, ptr %np, align 4
  %three = icmp eq i32 %count, 3
  %ok = icmp ne i32 %f, 0
  %ready = and i1 %ok, %three
  call void @c_check(i1 %ready)
  br i1 %ready, label %sample, label %end
sample:
  %ls = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %below = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -4.0, float 0.0)
  %above = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 4.0, float 0.0)
  %front = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %below, %struct.Vec3f zeroinitializer, i32 0)
  %back = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %below, %struct.Vec3f zeroinitializer, i32 1)
  %reverse = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %above, %struct.Vec3f zeroinitializer, i32 1)
  %lit = fcmp oeq float %front, 0.5
  %dark = fcmp oeq float %back, 0.0
  %flipped = fcmp oeq float %reverse, 0.5
  call void @c_check(i1 %lit)
  call void @c_check(i1 %dark)
  call void @c_check(i1 %flipped)
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lights = load ptr, ptr %lp, align 8
  %sun = getelementptr %struct.PbrtLight, ptr %lights, i64 2
  %lams = fadd <4 x float> zeroinitializer, <float 460.0, float 550.0, float 625.0, float 730.0>
  %li = call %struct.LightLiSample @pbrt_light_sample_li(ptr %sun, ptr null, %struct.Vec3f %below, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, float 0.0, <4 x float> %lams, i32 0)
  %axis = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float 4.0, float -1.0)
  %local = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %axis)
  %expected = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %local)
  %x = extractvalue %struct.LightLiSample %li, 1, 0
  %z = extractvalue %struct.LightLiSample %li, 1, 2
  %ex = extractvalue %struct.Vec3f %expected, 0
  %ez = extractvalue %struct.Vec3f %expected, 2
  %same_x = fcmp oeq float %x, %ex
  %same_z = fcmp oeq float %z, %ez
  call void @c_check(i1 %same_x)
  call void @c_check(i1 %same_z)
  br label %end
end:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

@c_area_power_name = private unnamed_addr constant [16 x i8] c"core/area_power\00"
@c_area_power_path = private unnamed_addr constant [27 x i8] c"tests/data/area-power.pbrt\00"

; Native v4 scale after multiplying mean image luminance by the full
; two-sided flux factor. Reassociating the products changes both precisions.
define internal void @test_area_power() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  call void @c_begin(ptr @c_area_power_name)
  call void @pbrt_scene_init(ptr %sc)
  %r = call i32 @pbrt_parse_scene_file(ptr @c_area_power_path, ptr %sc)
  %parsed = icmp ne i32 %r, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %finish, label %end
finish:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %count = load i32, ptr %np, align 4
  %one = icmp eq i32 %count, 1
  %ok = icmp ne i32 %f, 0
  %ready = and i1 %ok, %one
  call void @c_check(i1 %ready)
  br i1 %ready, label %check, label %end
check:
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %light = load ptr, ptr %lp, align 8
  %sp = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %scale = load float, ptr %sp, align 4
  %same = fcmp oeq float %scale, f0x3C357C23
  call void @c_check(i1 %same)
  br label %end
end:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

@c_spot_name = private unnamed_addr constant [18 x i8] c"core/spot_oblique\00"
@c_spot_path = private unnamed_addr constant [28 x i8] c"tests/data/spot-tilted.pbrt\00"

; The CPU samples the bright core and the smooth penumbra separately.
; Direction PDF evaluation transforms the emitted ray back to light space.
define internal void @test_spot_oblique() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 32
  %le = alloca %struct.LightLeSample, align 32
  %pp = alloca float, align 8
  %pd = alloca float, align 8
  call void @c_begin(ptr @c_spot_name)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @c_spot_path, ptr %sc)
  %parsed = icmp ne i32 %p, 0
  call void @c_check(i1 %parsed)
  br i1 %parsed, label %finish, label %end
finish:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %np = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %n = load i32, ptr %np
  %single = icmp eq i32 %n, 1
  %ok = icmp ne i32 %f, 0
  %ready = and i1 %ok, %single
  call void @c_check(i1 %ready)
  br i1 %ready, label %incident, label %end
incident:
  %light = load ptr, ptr %lp
  %ref = call %struct.Vec3f @pbrt_vec3_make(float -1.125, float -0.875, float -2.25)
  %lams = fadd <4 x float> zeroinitializer, <float 460.0, float 550.0, float 625.0, float 730.0>
  %li = call %struct.LightLiSample @pbrt_light_sample_li(ptr %light, ptr null, %struct.Vec3f %ref, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, float 0.0, <4 x float> %lams, i32 0)
  %L = extractvalue %struct.LightLiSample %li, 0
  %I = extractelement <4 x float> %L, i32 0
  %intensity = fcmp oeq float %I, f0x3B812F4E
  call void @c_check(i1 %intensity)
  %x = fdiv float 62.5, 257.0
  %y = fdiv float 238.5, 259.0
  %z = fdiv float 247.5, 256.0
  %u0 = insertvalue %struct.Vec2f zeroinitializer, float %x, 0
  %u1 = insertvalue %struct.Vec2f %u0, float %y, 1
  %u2 = insertvalue %struct.Vec2f zeroinitializer, float %z, 0
  %tail = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f %u1, %struct.Vec2f %u2, float 0.0, <4 x float> %lams, ptr %le)
  %selected = icmp ne i32 %tail, 0
  call void @c_check(i1 %selected)
  br i1 %selected, label %penumbra, label %end
penumbra:
  %point_p = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 1
  %dir_p = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 2
  %pdf_p = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 5
  %point = load %struct.Vec3f, ptr %point_p
  %dir = load %struct.Vec3f, ptr %dir_p
  %px = extractvalue %struct.Vec3f %point, 0
  %dx = extractvalue %struct.Vec3f %dir, 0
  %radiance = load float, ptr %le
  %sample = load float, ptr %pdf_p
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %point, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir, i32 0, ptr %pp, ptr %pd, %struct.Vec2f zeroinitializer)
  %query = load float, ptr %pd
  %pos_ok = fcmp oeq float %px, f0xBF0C7CD2
  %dir_ok = fcmp oeq float %dx, f0x3EDA2800
  %L_ok = fcmp oeq float %radiance, f0x3E3F87A4
  %sample_ok = fcmp oeq float %sample, f0x3FF93299
  %query_ok = fcmp oeq float %query, f0x3FF9329A
  call void @c_check(i1 %pos_ok)
  call void @c_check(i1 %dir_ok)
  call void @c_check(i1 %L_ok)
  call void @c_check(i1 %sample_ok)
  call void @c_check(i1 %query_ok)
  %cx = fdiv float 0.5, 257.0
  %cy = fdiv float 0.5, 259.0
  %cu0 = insertvalue %struct.Vec2f zeroinitializer, float %cx, 0
  %cu = insertvalue %struct.Vec2f %cu0, float %cy, 1
  %core = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f %cu, %struct.Vec2f zeroinitializer, float 0.0, <4 x float> %lams, ptr %le)
  %core_ok = icmp ne i32 %core, 0
  call void @c_check(i1 %core_ok)
  br i1 %core_ok, label %center, label %end
center:
  %cdx = load float, ptr %dir_p
  %cpdf = load float, ptr %pdf_p
  %cd_ok = fcmp oeq float %cdx, f0x3E350B90
  %cp_ok = fcmp oeq float %cpdf, f0x4057D86F
  call void @c_check(i1 %cd_ok)
  call void @c_check(i1 %cp_ok)
  br label %end
end:
  call void @pbrt_scene_free(ptr %sc)
  call void @c_end()
  ret void
}

; b=(1/4,1/4,1/2) on face 0. The x terms cancel at the sampled point,
; not in its error bound. Check both the stored interval and the ray.
define internal void @check_triangle_emission(ptr %light, ptr %mesh) nounwind {
entry:
  %le = alloca %struct.LightLeSample, align 16
  %valid = call i32 @pbrt_light_sample_le(ptr %light, ptr %mesh, %struct.Vec2f { float 0.5, float 0.5 }, %struct.Vec2f { float 0.25, float 0.5 }, float 0.125, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>, ptr %le)
  %ok = icmp eq i32 %valid, 1
  call void @c_check(i1 %ok)
  br i1 %ok, label %check, label %done
check:
  %sample = load %struct.LightLeSample, ptr %le, align 16
  %p = extractvalue %struct.LightLeSample %sample, 1
  %d = extractvalue %struct.LightLeSample %sample, 2
  %n = extractvalue %struct.LightLeSample %sample, 3
  %e = extractvalue %struct.LightLeSample %sample, 8
  %x = extractvalue %struct.Vec3f %p, 0
  %ex = extractvalue %struct.Vec3f %e, 0
  %ey = extractvalue %struct.Vec3f %e, 1
  %o = call %struct.Vec3f @pbrt_offset_ray_origin(%struct.Vec3f %p, %struct.Vec3f %e, %struct.Vec3f %n, %struct.Vec3f %d)
  %y = extractvalue %struct.Vec3f %o, 1
  %x_ok = fcmp oeq float %x, 0.0
  %ex_ok = fcmp oeq float %ex, f0x34400006
  %ey_ok = fcmp oeq float %ey, f0x35C00000
  %y_ok = fcmp oeq float %y, f0x40400007
  call void @c_check(i1 %x_ok)
  call void @c_check(i1 %ex_ok)
  call void @c_check(i1 %ey_ok)
  call void @c_check(i1 %y_ok)
  br label %done
done:
  ret void
}

; A rectangular patch seen from a medium and from two surface frames.
; CPU v4 BilinearPatch::Sample(ctx, u) and PDF(ctx, wi), not 1 / Area().
%struct.BilinearPatchData = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, i32, i32, ptr
}
; First medium vertex in fog_tri_single, v4 CPU. Check the conditional
; PDF and all three weights before constructing the hashed shadow ray.
@n_tri_medium = private unnamed_addr constant [19 x i8] c"core/tri_medium_fp\00"
@tri_p = private constant [9 x float] [float -2.0, float f0x4019999A, float 4.0, float 1.0, float f0x4019999A, float 4.0, float 1.0, float f0x4019999A, float 6.0]
@tri_i = private constant [3 x i32] [i32 0, i32 1, i32 2]
@tri_mesh = private constant %struct.PbrtTriMesh { i32 3, i32 1, ptr @tri_p, ptr null, ptr null, ptr @tri_i, i32 0, i32 0, i32 0, i32 0, i32 0, i32 0 }

@wide_tri_p = private constant [9 x float] [float -2.0, float f0x4019999A, float 4.0, float 1.0, float f0x4019999A, float 6.0, float -2.0, float f0x4019999A, float 6.0]
@wide_tri = private constant %struct.PbrtTriMesh { i32 3, i32 1, ptr @wide_tri_p, ptr null, ptr null, ptr @tri_i, i32 0, i32 0, i32 0, i32 0, i32 0, i32 0 }

declare { %struct.Vec3f, float } @pbrt_tri_spherical(ptr captures(none), i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, i1) nounwind memory(read)

declare float @pbrt_tri_point_uv(ptr captures(none), i32, %struct.Vec3f, ptr captures(none), ptr captures(none), ptr captures(none), ptr captures(none)) nounwind memory(read, argmem: readwrite)

; Triangle::InteractionFromIntersection and Sample use the same three
; rounded products. A cutout can distinguish even adjacent UV values.
declare void @pbrt_tri_fill_si(ptr, i32, i32, %struct.Vec3f, float, float, float, float, ptr) nounwind memory(read, argmem: readwrite)

declare i32 @pbrt_dielectric_is_smooth_reg(ptr captures(none), i32) nounwind memory(read)
declare %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz) nounwind memory(none)
declare %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec2f) nounwind memory(none)
declare float @pbrt_tr_d(%struct.TrowbridgeReitz, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_shading_dot(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f) nounwind memory(none)
declare float @pbrt_tr_d_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f) nounwind memory(none)

; CPU v4 visible normals, their density, and the sampled and reconstructed
; dielectric PDFs. The latter two can differ by a few rounding steps.
define internal void @check_ggx_pole(float %alpha, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, float %ref_z, float %ref_d, float %ref_pdf, float %ref_eval_pdf) nounwind {
entry:
  %m = alloca %struct.PbrtMaterial, align 32
  %tr0 = insertvalue %struct.TrowbridgeReitz poison, float %alpha, 0
  %tr = insertvalue %struct.TrowbridgeReitz %tr0, float %alpha, 1
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %dot = call float @pbrt_shading_dot(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %wz = extractvalue %struct.Vec3f %wo, 2
  %side = fmul float %dot, %wz
  %visible = fcmp ogt float %side, 0.0
  call void @c_check(i1 %visible)
  %z = extractvalue %struct.Vec3f %wm, 2
  %z_ok = fcmp oeq float %z, %ref_z
  call void @c_check(i1 %z_ok)
  %d = call float @pbrt_tr_d_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wm)
  %d_ok = fcmp oeq float %d, %ref_d
  call void @c_check(i1 %d_ok)
  store %struct.PbrtMaterial zeroinitializer, ptr %m, align 32
  store i32 2, ptr %m, align 4
  %a = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 1
  %b = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 2
  %c = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 3
  %ru = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 7
  %rv = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 8
  %eta = getelementptr %struct.PbrtMaterial, ptr %m, i64 0, i32 9
  store i32 -1, ptr %a, align 4
  store i32 -1, ptr %b, align 4
  store i32 -1, ptr %c, align 4
  store float %alpha, ptr %ru, align 4
  store float %alpha, ptr %rv, align 4
  store float 1.5, ptr %eta, align 4
  call void @pbrt_material_bake(ptr %m, ptr null, i32 0)
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %t = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %s = call %struct.BSDFSample @pbrt_dielectric_sample_world(ptr %m, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, i32 0)
  %sf = extractvalue %struct.BSDFSample %s, 0
  %wi = extractvalue %struct.BSDFSample %s, 1
  %sp = extractvalue %struct.BSDFSample %s, 2
  %sf0 = extractelement <4 x float> %sf, i32 0
  %sp_ok = fcmp oeq float %sp, %ref_pdf
  call void @c_check(i1 %sp_ok)
  %empty = fcmp oeq float %ref_pdf, 0.0
  br i1 %empty, label %rejected, label %sampled
rejected:
  %zero = fcmp oeq float %sf0, 0.0
  call void @c_check(i1 %zero)
  ret void
sampled:
  %positive = fcmp ogt float %sf0, 0.0
  call void @c_check(i1 %positive)
  %p = call float @pbrt_dielectric_pdf_world(ptr %m, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %p_ok = fcmp oeq float %p, %ref_eval_pdf
  call void @c_check(i1 %p_ok)
  ret void
}

@n_ggx_pole = private unnamed_addr constant [14 x i8] c"core/ggx_pole\00"
define internal void @test_ggx_pole() nounwind {
entry:
  call void @c_begin(ptr @n_ggx_pole)
  ; At either pole the tangent is +X. At exactly 0.99999f the pole branch
  ; is still used. One binary32 step below it the tangent is +Y.
  %top_w = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %top = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz { float 1.0, float 1.0 }, %struct.Vec3f %top_w, %struct.Vec2f { float 0.25, float 0.0 })
  %top_x = extractvalue %struct.Vec3f %top, 0
  %top_y = extractvalue %struct.Vec3f %top, 1
  %top_z = extractvalue %struct.Vec3f %top, 2
  %bottom_w = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %bottom = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz { float 1.0, float 1.0 }, %struct.Vec3f %bottom_w, %struct.Vec2f { float 0.25, float 0.0 })
  %bottom_x = extractvalue %struct.Vec3f %bottom, 0
  %bottom_y = extractvalue %struct.Vec3f %bottom, 1
  %bottom_z = extractvalue %struct.Vec3f %bottom, 2
  %edge_zz = fmul float f0x3F7FFF58, f0x3F7FFF58
  %edge_xx = fsub float 1.0, %edge_zz
  %edge_x = call float @llvm.sqrt.f32(float %edge_xx)
  %edge_w = call %struct.Vec3f @pbrt_vec3_make(float %edge_x, float 0.0, float f0x3F7FFF58)
  %edge = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz { float 1.0, float 1.0 }, %struct.Vec3f %edge_w, %struct.Vec2f { float 0.25, float 0.0 })
  %outer_zz = fmul float f0x3F7FFF57, f0x3F7FFF57
  %outer_xx = fsub float 1.0, %outer_zz
  %outer_x = call float @llvm.sqrt.f32(float %outer_xx)
  %outer_w = call %struct.Vec3f @pbrt_vec3_make(float %outer_x, float 0.0, float f0x3F7FFF57)
  %outer = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz { float 1.0, float 1.0 }, %struct.Vec3f %outer_w, %struct.Vec2f { float 0.25, float 0.0 })
  %tx_ok = fcmp oge float %top_x, 0.5
  %ty_ok = fcmp oeq float %top_y, 0.0
  %tz_ok = fcmp ogt float %top_z, 0.0
  call void @c_check(i1 %tx_ok)
  call void @c_check(i1 %ty_ok)
  call void @c_check(i1 %tz_ok)
  %bx_ok = fcmp oeq float %bottom_x, %top_x
  %by_ok = fcmp oeq float %bottom_y, %top_y
  %bz_ok = fcmp oeq float %bottom_z, %top_z
  call void @c_check(i1 %bx_ok)
  call void @c_check(i1 %by_ok)
  call void @c_check(i1 %bz_ok)
  %ex = extractvalue %struct.Vec3f %edge, 0
  %oy = extractvalue %struct.Vec3f %outer, 1
  %ex_ok = fcmp ogt float %ex, 0.5
  %oy_ok = fcmp oeq float %oy, 0.5
  call void @c_check(i1 %ex_ok)
  call void @c_check(i1 %oy_ok)
  ; Near-rim coating samples previously produced backfacing normals.
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float f0xBDEE8023, float f0xBCBACEFF, float f0xBF7E30EE)
  call void @check_ggx_pole(float f0x3D0186E3, %struct.Vec3f %wo0, float f0x3F7A7A4C, %struct.Vec2f { float f0x3F7FFFA2, float f0x3F0C1D61 }, float f0x3E4A13C8, float f0x37E99B2A, float 0.0, float 0.0)
  %wo1 = call %struct.Vec3f @pbrt_vec3_make(float f0x3EB8D17B, float f0xBC0D79EF, float f0xBF6EBAB1)
  call void @check_ggx_pole(float f0x3C23D70A, %struct.Vec3f %wo1, float f0x3F215CDF, %struct.Vec2f { float f0x3F7FFFAC, float f0x3F7D3539 }, float f0x3F059E14, float f0x3741AD89, float 0.0, float 0.0)
  ; Actual transmitted samples on the two sides of the interface.
  %wo2 = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f { float 0.015625, float 0.00390625, float 1.0 })
  call void @check_ggx_pole(float 0.25, %struct.Vec3f %wo2, float 0.5, %struct.Vec2f { float 0.25, float 0.125 }, float f0x3F7D552F, float f0x403C10A5, float f0x41C80A24, float f0x41C80A1E)
  %wo3 = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f { float -0.015625, float -0.00390625, float -1.0 })
  call void @check_ggx_pole(float 0.25, %struct.Vec3f %wo3, float 0.5, %struct.Vec2f { float 0.25, float 0.125 }, float f0x3F7D552F, float f0x403C10A5, float f0x412C83A8, float f0x412C83A2)
  call void @c_end()
  ret void
}

@n_ggx_cutoffs = private unnamed_addr constant [17 x i8] c"core/ggx_cutoffs\00"

; CPU v4 uses binary32 literals for the GGX cutoffs in both precisions.
define internal void @test_ggx_cutoffs() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  call void @c_begin(ptr @n_ggx_cutoffs)
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  store i32 2, ptr %mat, align 4
  %eta = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  store float 1.5, ptr %eta, align 4
  %rv = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %threshold = fdiv float 1.0, 1000.0
  store float %threshold, ptr %rv, align 4
  %smooth = call i32 @pbrt_dielectric_is_smooth_reg(ptr %mat, i32 0)
  %want_smooth = fcmp olt float %threshold, f0x3A83126F
  %actual_smooth = icmp ne i32 %smooth, 0
  %smooth_ok = icmp eq i1 %want_smooth, %actual_smooth
  call void @c_check(i1 %smooth_ok)
  store float 0.25, ptr %rv, align 4
  call void @pbrt_material_bake(ptr %mat, ptr null, i32 0)
  %baked = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 16
  %ax = load float, ptr %baked, align 4
  %narrow = fcmp oeq float %ax, f0x38D1B717
  call void @c_check(i1 %narrow)
  %regular = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz { float 0.0, float 0.25 })
  %low = extractvalue %struct.TrowbridgeReitz %regular, 0
  %high = extractvalue %struct.TrowbridgeReitz %regular, 1
  %low_ok = fcmp oeq float %low, f0x3DCCCCCD
  %high_ok = fcmp oeq float %high, f0x3E99999A
  call void @c_check(i1 %low_ok)
  call void @c_check(i1 %high_ok)
  %z = fdiv float 1.0, 10000.0
  %grazing = insertvalue %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float %z, 2
  %d = call float @pbrt_tr_d(%struct.TrowbridgeReitz { float 1.0, float 1.0 }, %struct.Vec3f %grazing)
  %d_ok = fcmp oeq float %d, 0.0
  call void @c_check(i1 %d_ok)
  ; After normalization, wh.z lies between 0.99999f and 0.99999 in FP64.
  %tilted = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz { float 1.0, float 1.0 }, %struct.Vec3f { float f0x3B929AA2, float 0.0, float 1.0 }, %struct.Vec2f { float 0.25, float 0.0 })
  %tx = extractvalue %struct.Vec3f %tilted, 0
  %tilted_ok = fcmp ogt float %tx, 0.5
  call void @c_check(i1 %tilted_ok)
  %rim = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz { float 1.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 1.0, float 0.0 })
  %rz = extractvalue %struct.Vec3f %rim, 2
  %rim_ok = fcmp oeq float %rz, f0x358637BD
  call void @c_check(i1 %rim_ok)
  call void @c_end()
  ret void
}

%struct.ParamWeight = type { i32, float, float }
declare %struct.ParamWeight @pbrt_measured_param_weights(ptr captures(none), i32, float) nounwind memory(argmem: read)
@n_measured_knots = private unnamed_addr constant [20 x i8] c"core/measured_knots\00"
; A middle knot less than 1e-3 from uniform still defines the actual cell.
@near_knots = private constant [3 x float] [float 0.0, float 1.00048828125, float 2.0]
@wide_knots = private constant [2 x float] [float f0xB3800000, float 1.0]

define internal void @check_knot(ptr captures(none) %knots, i32 %size, float %x, i32 %idx, float %left, float %right) nounwind {
entry:
  %pw = call %struct.ParamWeight @pbrt_measured_param_weights(ptr %knots, i32 %size, float %x)
  %i = extractvalue %struct.ParamWeight %pw, 0
  %u = extractvalue %struct.ParamWeight %pw, 1
  %v = extractvalue %struct.ParamWeight %pw, 2
  %a = icmp eq i32 %i, %idx
  %b = fcmp oeq float %u, %left
  %c = fcmp oeq float %v, %right
  call void @c_check(i1 %a)
  call void @c_check(i1 %b)
  call void @c_check(i1 %c)
  ret void
}

declare %struct.Vec2f @pbrt_measured_project_axis(i32, i32, float, float, float)

; A zero-density endpoint must remain strictly outside the sampled point.
define internal void @check_measured_axis(i32 %i, i32 %n, float %t) nounwind {
entry:
  %b = fsub float 1.0, %t
  %s = call %struct.Vec2f @pbrt_measured_project_axis(i32 %i, i32 %n, float %t, float %t, float %b)
  %p = extractvalue %struct.Vec2f %s, 0
  %local = extractvalue %struct.Vec2f %s, 1
  %nf = sitofp i32 %n to float
  %base = sitofp i32 %i to float
  %q = fmul float %p, %nf
  %back = fsub float %q, %base
  %lo = fcmp ogt float %back, 0.0
  %hi = fcmp olt float %back, 1.0
  %same = fcmp oeq float %local, %back
  %inside = and i1 %lo, %hi
  %ok = and i1 %same, %inside
  call void @c_check(i1 %ok)
  ret void
}

define internal void @test_measured_knots() nounwind {
entry:
  call void @c_begin(ptr @n_measured_knots)
  ; A 4-wide [1,k,0,0] table ends on an empty cell. The mirror
  ; case has a leading plateau in a 32-wide table. Some widths
  ; need two successive representable steps to avoid the boundary.
  call void @check_measured_axis(i32 1, i32 3, float 1.0)
  call void @check_measured_axis(i32 14, i32 31, float 0.0)
  call void @check_measured_axis(i32 5, i32 6, float 0.0)
  call void @check_measured_axis(i32 4, i32 11, float 1.0)
  call void @check_measured_axis(i32 1, i32 3, float 0.0)
  call void @check_measured_axis(i32 4, i32 6, float 1.0)
  call void @check_knot(ptr @near_knots, i32 1, float 1.0, i32 0, float 1.0, float 0.0)
  call void @check_knot(ptr @near_knots, i32 3, float -1.0, i32 0, float 1.0, float 0.0)
  call void @check_knot(ptr @near_knots, i32 3, float 1.0, i32 0, float f0x39FFE000, float f0x3F7FE004)
  call void @check_knot(ptr @near_knots, i32 3, float 1.00048828125, i32 1, float 1.0, float 0.0)
  call void @check_knot(ptr @near_knots, i32 3, float 1.500244140625, i32 1, float 0.5, float 0.5)
  call void @check_knot(ptr @near_knots, i32 3, float 3.0, i32 1, float 0.0, float 1.0)
  call void @check_knot(ptr @wide_knots, i32 2, float 0.0625, i32 0, float f0x3F6FFFFF, float f0x3D800008)
  call void @c_end()
  ret void
}

declare i32 @pbrt_measured_bsdf_load(ptr)
declare <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, ptr)
declare float @pbrt_measured_bsdf_pdf(ptr, %struct.Vec3f, %struct.Vec3f)
declare %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr, %struct.Vec3f, %struct.Vec2f, <4 x float>)
@n_measured_brdf = private unnamed_addr constant [19 x i8] c"core/measured_brdf\00"
@measured_cell_path = private unnamed_addr constant [30 x i8] c"tests/data/measured-cell.bsdf\00"
@measured_path = private unnamed_addr constant [25 x i8] c"tests/data/measured.bsdf\00"

define internal void @check_measured_angle(ptr %mat, %struct.Vec3f %wo, %struct.Vec2f %u, float %expected_f, float %expected_p) nounwind {
entry:
  %s = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f %wo, %struct.Vec2f %u, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>)
  %wi = extractvalue %struct.BSDFSample %s, 1
  %f = extractvalue %struct.BSDFSample %s, 0
  %p = extractvalue %struct.BSDFSample %s, 2
  %v = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>, ptr null)
  %q = call float @pbrt_measured_bsdf_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %same = fcmp oeq <4 x float> %f, %v
  %mask = bitcast <4 x i1> %same to i4
  %all = icmp eq i4 %mask, -1
  %p_equal = fcmp oeq float %p, %q
  %f0 = extractelement <4 x float> %f, i32 0
  %ref_f = fcmp oeq float %f0, %expected_f
  %ref_p = fcmp oeq float %p, %expected_p
  call void @c_check(i1 %all)
  call void @c_check(i1 %p_equal)
  call void @c_check(i1 %ref_f)
  call void @c_check(i1 %ref_p)
  ret void
}

; Nonuniform 2x2 RGL table, one phi, two theta knots, 362.7f and 828.125f nm.
; Check all four lanes and both density paths against CPU v4.
define internal void @test_measured_brdf() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  %pdf = alloca float, align 4
  call void @c_begin(ptr @n_measured_brdf)
  %id = call i32 @pbrt_measured_bsdf_load(ptr @measured_path)
  %loaded = icmp sge i32 %id, 0
  call void @c_check(i1 %loaded)
  br i1 %loaded, label %evaluate, label %done

evaluate:
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %slot = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  store i32 %id, ptr %slot, align 4
  %x = fdiv float 9.0, 25.0
  %y = fdiv float 12.0, 25.0
  %z = fdiv float 4.0, 5.0
  %ny = fneg float %y
  %wo0 = insertvalue %struct.Vec3f poison, float %x, 0
  %wo1 = insertvalue %struct.Vec3f %wo0, float %y, 1
  %wo = insertvalue %struct.Vec3f %wo1, float %z, 2
  %wi0 = insertvalue %struct.Vec3f poison, float %ny, 0
  %wi1 = insertvalue %struct.Vec3f %wi0, float %x, 1
  %wi = insertvalue %struct.Vec3f %wi1, float %z, 2
  %f = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>, ptr %pdf)
  %p = load float, ptr %pdf, align 4
  %q = call float @pbrt_measured_bsdf_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %s = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f %wo, %struct.Vec2f { float 0.328125, float 0.453125 }, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>)
  %sf = extractvalue %struct.BSDFSample %s, 0
  %sx = extractvalue %struct.BSDFSample %s, 1, 0
  %sy = extractvalue %struct.BSDFSample %s, 1, 1
  %sz = extractvalue %struct.BSDFSample %s, 1, 2
  %sp = extractvalue %struct.BSDFSample %s, 2
  %pole = call float @pbrt_measured_bsdf_pdf(ptr %mat, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %f_cmp = fcmp oeq <4 x float> %f, <float f0x3E0C0978, float f0x3E11E06D, float f0x3E1646E7, float f0x3E1CBA45>
  %f_bits = bitcast <4 x i1> %f_cmp to i4
  %f_ok = icmp eq i4 %f_bits, -1
  call void @c_check(i1 %f_ok)
  %sf_cmp = fcmp oeq <4 x float> %sf, <float f0x3DD22DF7, float f0x3DD9C936, float f0x3DDF847F, float f0x3DE7EB79>
  %sf_bits = bitcast <4 x i1> %sf_cmp to i4
  %sf_ok = icmp eq i4 %sf_bits, -1
  call void @c_check(i1 %sf_ok)
  %p_ok = fcmp oeq float %p, f0x3D717AEE
  call void @c_check(i1 %p_ok)
  %q_ok = fcmp oeq float %q, %p
  call void @c_check(i1 %q_ok)
  %sx_ok = fcmp oeq float %sx, f0xBE02EBF9
  call void @c_check(i1 %sx_ok)
  %sy_ok = fcmp oeq float %sy, f0xBE2BAD8E
  call void @c_check(i1 %sy_ok)
  %sz_ok = fcmp oeq float %sz, f0x3F7A3EC1
  call void @c_check(i1 %sz_ok)
  %sp_ok = fcmp oeq float %sp, f0x3E30DFD7
  call void @c_check(i1 %sp_ok)
  %pole_ok = fcmp oeq float %pole, f0x4822C2AB
  call void @c_check(i1 %pole_ok)
  ; The VNDF row inversion rounds just above one. Keep the small azimuth offset.
  %z_sq = fmul float 0.734375, 0.734375
  %x_sq = fsub float 1.0, %z_sq
  %edge_x = call float @llvm.sqrt.f32(float %x_sq)
  %edge_wo = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 0.734375 }, float %edge_x, 0
  %edge = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f %edge_wo, %struct.Vec2f { float 0.25, float f0x3F7FFFFF }, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>)
  %edge_f = extractvalue %struct.BSDFSample %edge, 0
  %edge_f0 = extractelement <4 x float> %edge_f, i32 0
  %edge_pdf = extractvalue %struct.BSDFSample %edge, 2
  %edge_wi = extractvalue %struct.BSDFSample %edge, 1
  %edge_ff = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mat, %struct.Vec3f %edge_wo, %struct.Vec3f %edge_wi, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>, ptr %pdf)
  %edge_rf = extractelement <4 x float> %edge_ff, i32 0
  %edge_rp = call float @pbrt_measured_bsdf_pdf(ptr %mat, %struct.Vec3f %edge_wo, %struct.Vec3f %edge_wi)
  %edge_wx = extractvalue %struct.BSDFSample %edge, 1, 0
  %edge_wy = extractvalue %struct.BSDFSample %edge, 1, 1
  %edge_wz = extractvalue %struct.BSDFSample %edge, 1, 2
  %edge_wx_ok = fcmp oeq float %edge_wx, f0xBF582586
  call void @c_check(i1 %edge_wx_ok)
  %edge_wy_ok = fcmp oeq float %edge_wy, f0x338A7787
  call void @c_check(i1 %edge_wy_ok)
  %edge_wz_ok = fcmp oeq float %edge_wz, f0x3F092C80
  call void @c_check(i1 %edge_wz_ok)
  %edge_f0_ok = fcmp oeq float %edge_f0, f0x3E4BAE22
  call void @c_check(i1 %edge_f0_ok)
  %edge_rf_ok = fcmp oeq float %edge_rf, %edge_f0
  call void @c_check(i1 %edge_rf_ok)
  %edge_pdf_ok = fcmp oeq float %edge_pdf, f0x3F11EF76
  call void @c_check(i1 %edge_pdf_ok)
  %edge_rp_ok = fcmp oeq float %edge_rp, %edge_pdf
  call void @c_check(i1 %edge_rp_ok)
  ; Azimuths 2*Pi*k/8192 for k=856 and 7136 straddle the seam.
  ; At the pole, cos(theta_m) rounds to one even for a nonzero tilt.
  %bottom = fsub float 1.0, f0x3F7FFFFF
  %low_u = insertvalue %struct.Vec2f { float 0.25, float 0.0 }, float %bottom, 1
  call void @check_measured_angle(ptr %mat, %struct.Vec3f { float f0x3F09A29D, float f0x3ED41E4C, float 0.734375 }, %struct.Vec2f %low_u, float f0x3E2087AC, float f0x3EE76E09)
  call void @check_measured_angle(ptr %mat, %struct.Vec3f { float f0x3EEFA087, float f0xBEFBB024, float 0.734375 }, %struct.Vec2f { float 0.25, float f0x3F7FFFFF }, float f0x3E5F4D4D, float f0x3F11EF79)
  call void @check_measured_angle(ptr %mat, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float f0x3C000000, float 0.25 }, float f0x3DA448A6, float f0x453D85B6)
  ; The 3x3 VNDF has theta slices at 0, .5, .875, 1. The first is the
  ; outer product of (7,3,7), the middle two of (2,0,2), and the last is
  ; zero. The uniform 2x2 luminance is 2^-128 on the first slice and 1
  ; elsewhere. Only the middle spectra vary from 1 to 2 along y.
  %cell_id = call i32 @pbrt_measured_bsdf_load(ptr @measured_cell_path)
  %cell_loaded = icmp sge i32 %cell_id, 0
  call void @c_check(i1 %cell_loaded)
  br i1 %cell_loaded, label %cells, label %done

cells:
  store i32 %cell_id, ptr %slot, align 4
  ; Preserve exact interior knots with positive density on both sides.
  %row = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.25, float 0.5 }, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>)
  %row_pdf = extractvalue %struct.BSDFSample %row, 2
  %row_ok = fcmp oeq float %row_pdf, f0x3F229F89
  call void @c_check(i1 %row_ok)
  %column = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.5, float 0.875 }, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>)
  %column_pdf = extractvalue %struct.BSDFSample %column, 2
  %column_ok = fcmp oeq float %column_pdf, f0x3D5BEABC
  call void @c_check(i1 %column_ok)
  ; A zero-density knot stays on the positive side of the interval.
  %sparse = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f %edge_wo, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>)
  %sparse_pdf = extractvalue %struct.BSDFSample %sparse, 2
  %sparse_ok = fcmp oeq float %sparse_pdf, f0x26907C81
  call void @c_check(i1 %sparse_ok)
  ; An empty conditional row inverts to (0,0), not the middle spectrum.
  %mirror_x = fneg float %edge_x
  %mirror = insertvalue %struct.Vec3f %edge_wo, float %mirror_x, 0
  %empty_f = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mat, %struct.Vec3f %edge_wo, %struct.Vec3f %mirror, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>, ptr %pdf)
  %empty_f0 = extractelement <4 x float> %empty_f, i32 0
  %empty_f_ok = fcmp oeq float %empty_f0, f0x3EAE4C41
  call void @c_check(i1 %empty_f_ok)
  %empty_p = load float, ptr %pdf, align 4
  %empty_p_ok = fcmp oeq float %empty_p, 0.0
  call void @c_check(i1 %empty_p_ok)
  ; An all-zero VNDF must produce no sample.
  %zero_x = call float @llvm.sqrt.f32(float 0.75)
  %zero_wo = insertvalue %struct.Vec3f { float 0.0, float 0.0, float 0.5 }, float %zero_x, 0
  %zero_s = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f %zero_wo, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> <float 409.875, float 534.125, float 627.75, float 765.0>)
  %zero_pdf = extractvalue %struct.BSDFSample %zero_s, 2
  %zero_ok = fcmp oeq float %zero_pdf, 0.0
  call void @c_check(i1 %zero_ok)
  br label %done
done:
  call void @c_end()
  ret void
}


@n_uv_order = private unnamed_addr constant [14 x i8] c"core/uv_order\00"
@uv_order_data = private constant [6 x float] [float -2.0, float 0.0, float 1.125, float 0.0, float 0.75, float 1.0]
@uv_order_mesh = private constant %struct.PbrtTriMesh { i32 3, i32 1, ptr @tri_p, ptr null, ptr @uv_order_data, ptr @tri_i, i32 0, i32 0, i32 0, i32 0, i32 0, i32 0 }

define internal float @uv_reference(float %a, float %b, float %c) noinline nounwind memory(none) {
entry:
  %p = fmul float %a, -2.0
  %q = fmul float %b, 1.125
  %r = fmul float %c, 0.75
  %pq = fadd float %p, %q
  %u = fadd float %pq, %r
  ret float %u
}

@n_uv_derivative = private unnamed_addr constant [24 x i8] c"core/flat_uv_derivative\00"
@uv_flat = private constant [6 x float] zeroinitializer
@uv_normals = private constant [9 x float] [
  float 0.0, float 0.0, float 1.0,
  float 0.0, float 0.125, float 1.0,
  float f0x0D800000, float 0.0, float -1.0
]
@uv_flat_mesh = private constant %struct.PbrtTriMesh { i32 3, i32 1, ptr @tri_p, ptr @uv_normals, ptr @uv_flat, ptr @tri_i, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }

; With constant UVs, v4 passes the full cross product to CoordinateSystem.
; The 2^-100 component exercises geometry scaling. Cross.x must stay 1/4.
define internal void @test_flat_uv_derivative() nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  call void @c_begin(ptr @n_uv_derivative)
  call void @pbrt_tri_fill_si(ptr @uv_flat_mesh, i32 0, i32 0, %struct.Vec3f { float 0.0, float -1.0, float 0.0 }, float 1.0, float 0.5, float 0.25, float 0.25, ptr %si)
  %du = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 15
  %dv = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 16
  %dnu = load %struct.Vec3f, ptr %du, align 4
  %dnv = load %struct.Vec3f, ptr %dv, align 4
  %ux = extractvalue %struct.Vec3f %dnu, 0
  %uz = extractvalue %struct.Vec3f %dnu, 2
  %vy = extractvalue %struct.Vec3f %dnv, 1
  %ok_x = fcmp oeq float %ux, 0.9375
  %ok_z = fcmp oeq float %uz, -0.25
  %ok_y = fcmp oeq float %vy, 1.0
  call void @c_check(i1 %ok_x)
  call void @c_check(i1 %ok_z)
  call void @c_check(i1 %ok_y)
  call void @c_end()
  ret void
}

define internal void @test_uv_order() nounwind {
entry:
  %p = alloca %struct.Vec3f, align 8
  %n = alloca %struct.Vec3f, align 8
  %uv = alloca %struct.Vec2f, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %hit_uv = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  call void @c_begin(ptr @n_uv_order)
  br label %loop
loop:
  %i = phi i32 [ 1, %entry ], [ %next, %loop ]
  %f = uitofp i32 %i to float
  %b = fdiv float %f, 257.0
  %rem = fsub float 1.0, %b
  %a = fmul float %rem, 0.5
  %w0 = insertvalue %struct.Vec3f poison, float %a, 0
  %w1 = insertvalue %struct.Vec3f %w0, float %b, 1
  %w = insertvalue %struct.Vec3f %w1, float %a, 2
  %area = call float @pbrt_tri_point_uv(ptr @uv_order_mesh, i32 0, %struct.Vec3f %w, ptr %p, ptr %n, ptr %uv, ptr null)
  %actual = load float, ptr %uv, align 8
  %expected = call float @uv_reference(float %a, float %b, float %a)
  %ok = fcmp oeq float %actual, %expected
  call void @c_check(i1 %ok)
  ; Trace hits as well as sampled points: the two paths interpolate UV independently.
  call void @pbrt_tri_fill_si(ptr @uv_order_mesh, i32 0, i32 0, %struct.Vec3f { float 0.0, float -1.0, float 0.0 }, float 1.0, float %a, float %b, float %a, ptr %si)
  %hit_u = load float, ptr %hit_uv, align 4
  %hit_ok = fcmp oeq float %hit_u, %expected
  call void @c_check(i1 %hit_ok)
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, 257
  br i1 %more, label %loop, label %done
done:
  call void @c_end()
  ret void
}

define internal void @test_triangle_medium_vertex() nounwind {
entry:
  %pos = alloca %struct.Vec3f, align 4
  %normal = alloca %struct.Vec3f, align 4
  %error = alloca %struct.Vec3f, align 4
  call void @c_begin(ptr @n_tri_medium)
  %r = call { %struct.Vec3f, float } @pbrt_tri_spherical(ptr @tri_mesh, i32 0,
      %struct.Vec3f { float f0xBF0876D3, float f0x3E6D9FA9, float f0x3FA66D7A }, %struct.Vec3f zeroinitializer,
      %struct.Vec2f { float f0x3EB873B4, float f0x3F28A697 }, %struct.Vec3f zeroinitializer, i1 true)
  %x = extractvalue { %struct.Vec3f, float } %r, 0, 0
  %y = extractvalue { %struct.Vec3f, float } %r, 0, 1
  %z = extractvalue { %struct.Vec3f, float } %r, 0, 2
  %pdf = extractvalue { %struct.Vec3f, float } %r, 1
  call void @check_abs_error(float %x, float f0x3F1470CC, float 0.0)
  call void @check_abs_error(float %y, float f0x3E51F38E, float 0.0)
  call void @check_abs_error(float %z, float f0x3E5C4941, float 0.0)
  call void @check_abs_error(float %pdf, float f0x4120A66F, float 0.0)
  ; Another medium vertex, isolating interpolation from the spherical map.
  %area = call float @pbrt_tri_point_uv(ptr @tri_mesh, i32 0,
      %struct.Vec3f { float f0x3ED0F05A, float f0x3E8506FB, float f0x3EAA08AA },
      ptr %pos, ptr %normal, ptr null, ptr %error)
  %pt = load %struct.Vec3f, ptr %pos, align 4
  %rad = load %struct.Vec3f, ptr %error, align 4
  %px = extractvalue %struct.Vec3f %pt, 0
  call void @check_abs_error(float %px, float f0xBE65A21C, float 0.0)
  %py = extractvalue %struct.Vec3f %pt, 1
  call void @check_abs_error(float %py, float f0x4019999A, float 0.0)
  %pz = extractvalue %struct.Vec3f %pt, 2
  call void @check_abs_error(float %pz, float f0x40954115, float 0.0)
  %ey = extractvalue %struct.Vec3f %rad, 1
  call void @check_abs_error(float %ey, float f0x35A00000, float 0.0)
  ; Actual floor vertex in fog_area: the shading normal warps u before
  ; the spherical map. Check the barycentrics and the warped PDF.
  %warp = call { %struct.Vec3f, float } @pbrt_tri_spherical(ptr @tri_mesh, i32 0,
      %struct.Vec3f { float f0x3F1F3958, float f0xBFCCCCC6, float f0x4077B56A }, %struct.Vec3f { float 0.0, float 1.0, float 0.0 },
      %struct.Vec2f { float f0x3F2F46BD, float f0x3F6F2D20 }, %struct.Vec3f zeroinitializer, i1 true)
  %wx = extractvalue { %struct.Vec3f, float } %warp, 0, 0
  call void @check_abs_error(float %wx, float f0x3E99B1EA, float 0.0)
  %wy = extractvalue { %struct.Vec3f, float } %warp, 0, 1
  call void @check_abs_error(float %wy, float f0x3D2325C6, float 0.0)
  %wz = extractvalue { %struct.Vec3f, float } %warp, 0, 2
  call void @check_abs_error(float %wz, float f0x3F28F4AF, float 0.0)
  %wpdf = extractvalue { %struct.Vec3f, float } %warp, 1
  call void @check_abs_error(float %wpdf, float f0x40BAB16F, float 0.0)
  ; A tilted normal also exercises the compensated normal dot product.
  %tilt = call { %struct.Vec3f, float } @pbrt_tri_spherical(ptr @tri_mesh, i32 0,
      %struct.Vec3f { float f0xBE60DAFF, float f0xBEF8B715, float f0x40A4B2E3 },
      %struct.Vec3f { float f0xBF66445F, float f0x3EC91B15, float f0xBE440C80 },
      %struct.Vec2f { float f0x3F0FAA52, float f0x3F49C928 }, %struct.Vec3f zeroinitializer, i1 true)
  %tx = extractvalue { %struct.Vec3f, float } %tilt, 0, 0
  %tx_exact = fcmp oeq float %tx, f0x3F143890
  call void @c_check(i1 %tx_exact)
  %ty = extractvalue { %struct.Vec3f, float } %tilt, 0, 1
  %ty_exact = fcmp oeq float %ty, f0x3D89357B
  call void @c_check(i1 %ty_exact)
  %tz = extractvalue { %struct.Vec3f, float } %tilt, 0, 2
  %tz_exact = fcmp oeq float %tz, f0x3EB54183
  call void @c_check(i1 %tz_exact)
  %tpdf = extractvalue { %struct.Vec3f, float } %tilt, 1
  %tpdf_exact = fcmp oeq float %tpdf, f0x40C5AD70
  call void @c_check(i1 %tpdf_exact)
  ; The second medium vertex samples a partial angle sum of 6.542006,
  ; beyond one turn. A one-ULP emitter position change reseeds the shadow ray.
  %wide = call { %struct.Vec3f, float } @pbrt_tri_spherical(ptr @wide_tri, i32 0,
      %struct.Vec3f { float f0x3CF86D80, float f0x400BCE2D, float f0x40B24BFD }, %struct.Vec3f zeroinitializer,
      %struct.Vec2f { float f0x3F720F23, float f0x3F72A541 }, %struct.Vec3f zeroinitializer, i1 true)
  %weights = extractvalue { %struct.Vec3f, float } %wide, 0
  %wide_x = extractvalue %struct.Vec3f %weights, 0
  %wide_y = extractvalue %struct.Vec3f %weights, 1
  %wide_z = extractvalue %struct.Vec3f %weights, 2
  call void @check_abs_error(float %wide_x, float f0x3DBF90C0, float 0.0)
  call void @check_abs_error(float %wide_y, float f0x3E9CB263, float 0.0)
  call void @check_abs_error(float %wide_z, float f0x3F19B4B6, float 0.0)
  %wide_area = call float @pbrt_tri_point_uv(ptr @wide_tri, i32 0, %struct.Vec3f %weights,
      ptr %pos, ptr %normal, ptr null, ptr %error)
  %wide_p = load %struct.Vec3f, ptr %pos, align 4
  %wide_end = extractvalue %struct.Vec3f %wide_p, 2
  call void @check_abs_error(float %wide_end, float f0x40BA037A, float 0.0)
  call void @c_end()
  ret void
}

@n_light_side = private unnamed_addr constant [18 x i8] c"core/light_origin\00"
declare %struct.Vec3f @pbrt_direct_light_origin(ptr captures(none), ptr captures(none), i32) nounwind memory(argmem: read)

; A geometric normal and a tangent shading normal intentionally disagree.
; Only BSDFs with exactly one active side offset the sampling context.
define internal void @check_origin_side(ptr %si, ptr %prep, i32 %kind, float %expected) nounwind {
entry:
  %o = call %struct.Vec3f @pbrt_direct_light_origin(ptr %si, ptr %prep, i32 %kind)
  %oy = extractvalue %struct.Vec3f %o, 1
  call void @check_abs_error(float %oy, float %expected, float 0.0)
  ret void
}

; Point, spot and constant goniometric emission: (0.75 * 0.625) / 9
; differs by one ulp from (0.75 / 9) * 0.625 in both precisions.
define internal void @check_delta_attenuation(i32 %kind) nounwind {
entry:
  %light = alloca %struct.PbrtLight, align 32
  %source = alloca %struct.PbrtEmission, align 16
  store %struct.PbrtLight zeroinitializer, ptr %light, align 32
  store %struct.PbrtEmission zeroinitializer, ptr %source, align 16
  %sample = getelementptr %struct.PbrtEmission, ptr %source, i32 0, i32 4, i32 0
  %scale = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 3
  %axis = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 5
  %mode = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 17
  %data = getelementptr %struct.PbrtLight, ptr %light, i32 0, i32 18
  %nz = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  store float 0.625, ptr %sample, align 4
  store i32 %kind, ptr %light, align 4
  store float 0.75, ptr %scale, align 4
  store %struct.Vec3f %nz, ptr %axis, align 4
  store i32 2, ptr %mode, align 4
  store ptr %source, ptr %data, align 8
  %p = insertvalue %struct.Vec3f zeroinitializer, float 3.0, 2
  %li = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr null, %struct.Vec3f %p, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, float 0.5, <4 x float> <float 360.0, float 360.0, float 360.0, float 360.0>)
  %radiance = extractvalue %struct.LightLiSample %li, 0
  %first = extractelement <4 x float> %radiance, i32 0
  %expected = fdiv float 0.46875, 9.0
  %correct = fcmp oeq float %first, %expected
  call void @c_check(i1 %correct)
  ret void
}

define internal void @test_light_origin() nounwind {
entry:
  %limit = alloca float, align 4
  %si = alloca %struct.SurfaceInteraction, align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  call void @c_begin(ptr @n_light_side)
  call void @check_delta_attenuation(i32 0)
  call void @check_delta_attenuation(i32 1)
  call void @check_delta_attenuation(i32 7)
  store %struct.SurfaceInteraction zeroinitializer, ptr %si, align 16
  store %struct.PbrtPreparedBSDF zeroinitializer, ptr %prep, align 16
  %err = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %wo = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %ng = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %ns = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  store %struct.Vec3f {float 0.0, float 0.125, float 0.0}, ptr %err, align 4
  store %struct.Vec3f {float 0.0, float 1.0, float 0.0}, ptr %wo, align 4
  store %struct.Vec3f {float 0.0, float 1.0, float 0.0}, ptr %ng, align 4
  store %struct.Vec3f {float 1.0, float 0.0, float 0.0}, ptr %ns, align 4
  %r = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %t = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  ; NextFloatUp(0.125) and NextFloatDown(-0.125), not a fixed epsilon.
  call void @check_origin_side(ptr %si, ptr null, i32 5, float f0x3E000001)
  call void @check_origin_side(ptr %si, ptr %prep, i32 3, float 0.0)
  store <4 x float> <float 0.0, float 0.0, float 0.25, float 0.0>, ptr %r, align 16
  call void @check_origin_side(ptr %si, ptr %prep, i32 3, float f0x3E000001)
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 0.25>, ptr %t, align 16
  call void @check_origin_side(ptr %si, ptr %prep, i32 3, float 0.0)
  store <4 x float> zeroinitializer, ptr %r, align 16
  call void @check_origin_side(ptr %si, ptr %prep, i32 3, float f0xBE000001)
  %eta = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  store float 1.5, ptr %eta, align 4
  call void @check_origin_side(ptr %si, ptr %prep, i32 2, float 0.0)
  store float 1.0, ptr %eta, align 4
  call void @check_origin_side(ptr %si, ptr %prep, i32 2, float f0xBE000001)
  store %struct.Vec3f {float 0.0, float -1.0, float 0.0}, ptr %wo, align 4
  call void @check_origin_side(ptr %si, ptr null, i32 1, float f0xBE000001)

  ; Both shadow endpoints affect the exact direction used by the alpha hash.
  %segment = call %struct.Ray @pbrt_spawn_ray_to_interaction(ptr %si, %struct.Vec3f {float 0.0, float 2.0, float 0.0}, %struct.Vec3f {float 0.0, float 0.25, float 0.0}, %struct.Vec3f {float 0.0, float -1.0, float 0.0}, ptr %limit)
  %origin_y = extractvalue %struct.Ray %segment, 0, 1
  %dir_y = extractvalue %struct.Ray %segment, 1, 1
  %shifted = call float @lml_next_float_up(float 0.125)
  %back = call float @lml_next_float_up(float -1.625)
  %direction = fneg float %back
  %same_o = fcmp oeq float %origin_y, %shifted
  %same_d = fcmp oeq float %dir_y, %direction
  call void @c_check(i1 %same_o)
  call void @c_check(i1 %same_d)
  call void @c_end()
  ret void
}

@n_rect = private unnamed_addr constant [20 x i8] c"core/patch_incident\00"

define internal void @check_patch(ptr %light, float %height, %struct.Vec3f %ns, float %x, float %z, float %forward, float %reverse) nounwind {
entry:
  %err = alloca %struct.Vec3f, align 4
  %nl = alloca %struct.Vec3f, align 4
  %p = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %height, float -2.0)
  %s = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr null, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f { float 0.1875, float 0.75 }, float 0.625, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>)
  %b = call %struct.LightLiSample @pbrt_bdpt_sample_li(ptr %light, ptr null, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f { float 0.1875, float 0.75 }, float 0.625, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>, ptr %nl, ptr %err)
  %pt = extractvalue %struct.LightLiSample %s, 3
  %px = extractvalue %struct.Vec3f %pt, 0
  %pz = extractvalue %struct.Vec3f %pt, 2
  %wi = extractvalue %struct.LightLiSample %s, 1
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %pdfb = extractvalue %struct.LightLiSample %b, 2
  %bn = load %struct.Vec3f, ptr %nl, align 4
  %by = extractvalue %struct.Vec3f %bn, 1
  %rev = call float @pbrt_path_area_pdf(ptr %light, ptr null, i32 0, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec3f %pt, %struct.Vec3f %bn, %struct.Vec3f %wi, %struct.Vec2f zeroinitializer)
  call void @check_abs_error(float %by, float -1.0, float f0x358637BD)
  call void @check_abs_error(float %px, float %x, float f0x37FBA882)
  call void @check_abs_error(float %pz, float %z, float f0x37FBA882)
  %far = fcmp olt float %height, 0.0
  %tol = select i1 %far, float 0.015625, float f0x37FBA882
  call void @check_abs_error(float %pdf, float %forward, float %tol)
  call void @check_abs_error(float %pdfb, float %forward, float %tol)
  call void @check_abs_error(float %rev, float %reverse, float %tol)
  ret void
}

; Two v4 proposals with the same receiver normal. The rectangle uses a
; projected density and the warped patch uses its true local Jacobian.
define internal void @check_patch_density(ptr %light, %struct.Vec3f %p, float %x, float %y, float %want, float %error) nounwind {
entry:
  %err = alloca %struct.Vec3f, align 4
  %nl = alloca %struct.Vec3f, align 4
  %ns = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f { float 0.0, float 2.0, float -1.0 })
  %ux = fdiv float %x, 257.0
  %uy = fdiv float %y, 257.0
  %ux0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %u = insertvalue %struct.Vec2f %ux0, float %uy, 1
  %s = call %struct.LightLiSample @pbrt_bdpt_sample_li(ptr %light, ptr null, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f %u, float 0.625, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>, ptr %nl, ptr %err)
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %pdf_ok = fcmp oeq float %pdf, %want
  call void @c_check(i1 %pdf_ok)
  %pe = load %struct.Vec3f, ptr %err, align 4
  %ey = extractvalue %struct.Vec3f %pe, 1
  %bounds_ok = fcmp oeq float %ey, %error
  call void @c_check(i1 %bounds_ok)
  ret void
}

%struct.DirectionCone = type { %struct.Vec3f, float }
declare %struct.DirectionCone @pbrt_bilinear_normal_bounds(ptr) nounwind memory(read)
declare float @pbrt_bilinear_area(ptr) nounwind memory(read)

define internal void @test_patch_incident() nounwind {
entry:
  %patch = alloca %struct.BilinearPatchData, align 8
  %shape = alloca %struct.PbrtShape, align 16
  %light = alloca %struct.PbrtLight, align 16
  call void @c_begin(ptr @n_rect)
  ; LL storage order is p00, p01, p10, p11.
  store %struct.BilinearPatchData zeroinitializer, ptr %patch, align 8
  %p01 = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 1
  %p10 = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 2
  %p11 = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 3
  store %struct.Vec3f {float -2.0, float 4.0, float -1.0}, ptr %patch, align 4
  store %struct.Vec3f {float -2.0, float 4.0, float 1.0}, ptr %p01, align 4
  store %struct.Vec3f {float 1.0, float 4.0, float -1.0}, ptr %p10, align 4
  store %struct.Vec3f {float 1.0, float 4.0, float 1.0}, ptr %p11, align 4
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  store i32 3, ptr %shape, align 4
  %extra = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 8
  store ptr %patch, ptr %extra, align 8
  %rect_area = call float @pbrt_bilinear_area(ptr %shape)
  %rect_ok = fcmp oeq float %rect_area, 6.0
  call void @c_check(i1 %rect_ok)
  store %struct.PbrtLight zeroinitializer, ptr %light, align 16
  store i32 3, ptr %light, align 4
  %rgb_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %sc_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  store %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, ptr %rgb_p, align 4
  store float 1.0, ptr %sc_p, align 4
  %sh = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  store ptr %shape, ptr %sh, align 8
  %area = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  store float 6.0, ptr %area, align 4
  %nx = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %ny = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  call void @check_patch(ptr %light, float 1.0, %struct.Vec3f zeroinitializer, float f0xBFA88983, float f0x3EA8B5A0, float f0x4035C6F5, float f0x4035C6F5)
  call void @check_patch(ptr %light, float 1.0, %struct.Vec3f %ny, float f0xBFA59FC5, float f0x3E8B27B8, float f0x4026EAAE, float f0x4026EAAD)
  call void @check_patch(ptr %light, float 1.0, %struct.Vec3f %nx, float f0xBFB88DD9, float f0x3E8EA1B0, float f0x404F21BA, float f0x404F21BB)
  ; Below MinSphericalSampleArea the same rectangle uses the original
  ; area proposal even with a nonzero shading normal. Allow four ULPs
  ; for this 42k/sr case separately from the ordinary absolute assertions.
  call void @check_patch(ptr %light, float -500.0, %struct.Vec3f %ny, float -1.4375, float 0.5, float f0x47256214, float f0x47256214)
  call void @check_patch_density(ptr %light, %struct.Vec3f { float -2.375, float 0.0, float -0.75 }, float 178.5, float 241.5, float f0x404ACEF6, float 0.0)
  store %struct.Vec3f { float 1.0, float f0x409CCCCD, float 1.0 }, ptr %p11, align 4
  call void @check_patch_density(ptr %light, %struct.Vec3f { float -3.875, float 0.0, float -0.625 }, float 73.5, float 236.5, float f0x40ED6906, float f0x36E00000)

  ; An interaction stores texture coordinates. Both maps describe the
  ; same parametric point on the warped patch, including the second root.
  %base = call float @pbrt_area_pdf(ptr %light, %struct.Vec2f { float 0.25, float 0.75 })
  %other = call float @pbrt_area_pdf(ptr %light, %struct.Vec2f { float 0.75, float 0.25 })
  %varying = fcmp one float %base, %other
  call void @c_check(i1 %varying)
  %uv01 = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 9
  %uv10 = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 10
  %uv11 = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 11
  %has_uv = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 13
  store i32 1, ptr %has_uv, align 4
  store %struct.Vec2f { float 1.0, float 0.0 }, ptr %uv01, align 4
  store %struct.Vec2f { float 0.0, float 1.0 }, ptr %uv10, align 4
  store %struct.Vec2f { float 1.0, float 1.0 }, ptr %uv11, align 4
  %rotated = call float @pbrt_area_pdf(ptr %light, %struct.Vec2f { float 0.75, float 0.25 })
  %same_rotated = fcmp oeq float %base, %rotated
  call void @c_check(i1 %same_rotated)
  store %struct.Vec2f { float 0.0, float 1.0 }, ptr %uv01, align 4
  store %struct.Vec2f { float 1.0, float 0.0 }, ptr %uv10, align 4
  store %struct.Vec2f { float 2.0, float 1.0 }, ptr %uv11, align 4
  %warped = call float @pbrt_area_pdf(ptr %light, %struct.Vec2f { float 0.4375, float 0.75 })
  %same_warped = fcmp oeq float %base, %warped
  call void @c_check(i1 %same_warped)
  ; v4 normal cone and 3 by 3 area for a warped patch.
  store %struct.Vec3f zeroinitializer, ptr %patch, align 4
  store %struct.Vec3f { float 2.0, float 0.0, float 0.0 }, ptr %p10, align 4
  store %struct.Vec3f { float 0.0, float 2.0, float 0.0 }, ptr %p01, align 4
  store %struct.Vec3f { float 2.6875, float 2.0, float -1.5 }, ptr %p11, align 4
  %nb = call %struct.DirectionCone @pbrt_bilinear_normal_bounds(ptr %shape)
  %wx = extractvalue %struct.DirectionCone %nb, 0, 0
  %ct = extractvalue %struct.DirectionCone %nb, 1
  %measure = call float @pbrt_bilinear_area(ptr %shape)
  %axis_ok = fcmp oeq float %wx, f0x3E7E40E6
  %spread_ok = fcmp oeq float %ct, f0x3F68CA1A
  %power_ok = fcmp oeq float %measure, f0x40A803A3
  call void @c_check(i1 %axis_ok)
  call void @c_check(i1 %spread_ok)
  call void @c_check(i1 %power_ok)
  ; A collapsed edge gives one oriented normal. Vertex normals take
  ; precedence over the reverse-orientation bit.
  store %struct.Vec3f { float 2.0, float 0.0, float 0.0 }, ptr %p11, align 4
  %rv = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  store i32 1, ptr %rv, align 4
  %tri = call %struct.DirectionCone @pbrt_bilinear_normal_bounds(ptr %shape)
  %nz = extractvalue %struct.DirectionCone %tri, 0, 2
  %cos = extractvalue %struct.DirectionCone %tri, 1
  %down = fcmp oeq float %nz, -1.0
  %flat = fcmp oeq float %cos, 1.0
  call void @c_check(i1 %down)
  call void @c_check(i1 %flat)
  %n00 = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 4
  %has_n = getelementptr %struct.BilinearPatchData, ptr %patch, i64 0, i32 12
  store %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, ptr %n00, align 4
  store i32 1, ptr %has_n, align 4
  %smooth = call %struct.DirectionCone @pbrt_bilinear_normal_bounds(ptr %shape)
  %out_z = extractvalue %struct.DirectionCone %smooth, 0, 2
  %up = fcmp oeq float %out_z, 1.0
  call void @c_check(i1 %up)
  call void @c_end()
  ret void
}

define internal void @test_triangle_incident() nounwind {
entry:
  %light = alloca %struct.PbrtLight, align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  call void @c_begin(ptr @n_spherical_tri)
  store %struct.PbrtTriMesh { i32 4, i32 2, ptr @tri_pos, ptr null, ptr null, ptr @tri_idx, i32 0, i32 0, i32 0, i32 -1, i32 -1, i32 -2147483647 }, ptr %mesh, align 8
  store %struct.PbrtLight zeroinitializer, ptr %light, align 16
  %ts = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  store i32 3, ptr %light, align 4
  %rgb_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %sc_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  store %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, ptr %rgb_p, align 4
  store float 1.0, ptr %sc_p, align 4
  store i32 1, ptr %ts, align 4
  call void @pbrt_light_preprocess(ptr %light, ptr %mesh, %struct.Bounds3f zeroinitializer)
  %nx = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  call void @check_triangle_emission(ptr %light, ptr %mesh)
  call void @check_projected(ptr %light, ptr %mesh, %struct.Vec3f zeroinitializer, float f0xBF0909D5, float f0x3F4C96D1, float f0x41946897, float f0x41946880)
  call void @check_projected(ptr %light, ptr %mesh, %struct.Vec3f %nz, float f0xBF092CCD, float f0x3F4E8EAB, float f0x41967EA0, float f0x41967E96)
  call void @check_projected(ptr %light, ptr %mesh, %struct.Vec3f %nx, float f0xBF039E85, float f0x3F5D0EC7, float f0x41B28FAE, float f0x41B29015)
  call void @check_triangle_fallback(ptr %light, ptr %mesh, %struct.Vec3f { float 0.0, float -1024.0, float 0.5 })
  call void @check_triangle_fallback(ptr %light, ptr %mesh, %struct.Vec3f { float 0.0, float 2.9990234375, float 0.5 })

  ; Integrate each conditional density separately. The two solid angles add.
  %other = alloca %struct.PbrtLight, align 16
  store %struct.PbrtLight zeroinitializer, ptr %other, align 16
  store i32 3, ptr %other, align 4
  %fid = getelementptr %struct.PbrtLight, ptr %other, i64 0, i32 7
  %o_rgb_p = getelementptr %struct.PbrtLight, ptr %other, i64 0, i32 2
  %o_sc_p = getelementptr %struct.PbrtLight, ptr %other, i64 0, i32 3
  %two = getelementptr %struct.PbrtLight, ptr %other, i64 0, i32 9
  store %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, ptr %o_rgb_p, align 4
  store float 1.0, ptr %o_sc_p, align 4
  store i32 1, ptr %fid, align 4
  store i32 1, ptr %two, align 4
  call void @pbrt_light_preprocess(ptr %other, ptr %mesh, %struct.Bounds3f zeroinitializer)
  %p = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float -2.0)
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi double [ 0.0, %entry ], [ %acc, %loop ]
  %ix = and i32 %i, 31
  %iy0 = lshr i32 %i, 5
  %iy = and i32 %iy0, 31
  %fx = uitofp i32 %ix to float
  %fy = uitofp i32 %iy to float
  %mx = fadd float %fx, 0.5
  %my = fadd float %fy, 0.5
  %x = fmul float %mx, 0.03125
  %y = fmul float %my, 0.03125
  %u0 = insertvalue %struct.Vec2f poison, float %x, 0
  %u = insertvalue %struct.Vec2f %u0, float %y, 1
  %layer = lshr i32 %i, 10
  %first = icmp eq i32 %layer, 0
  %selected = select i1 %first, ptr %light, ptr %other
  %s = call %struct.LightLiSample @pbrt_path_sample_li(ptr %selected, ptr %mesh, %struct.Vec3f %p, %struct.Vec3f %nz, %struct.Vec2f %u, float 0.5, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>)
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %pd = fpext float %pdf to double
  %inv = fdiv double 1.0, %pd
  %acc = fadd double %sum, %inv
  %next = add i32 %i, 1
  %done = icmp eq i32 %next, 2048
  br i1 %done, label %finish, label %loop
finish:
  call void @pbrt_light_free(ptr %other)
  %mean = fdiv double %acc, 1024.0
  %omega = fptrunc double %mean to float
  call void @check_abs_error(float %omega, float f0x3DB11AEB, float f0x3727C5AC)
  call void @pbrt_light_free(ptr %light)
  call void @c_end()
  ret void
}

define internal void @check_filter_record(%struct.PbrtFilter %filter, %struct.Vec2f %u, float %x, float %y, float %w) nounwind {
entry:
  %flt = alloca %struct.PbrtFilter, align 4
  %out = alloca float, align 4
  store %struct.PbrtFilter %filter, ptr %flt, align 4
  %s = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u, ptr %out)
  %sx = extractvalue %struct.Vec2f %s, 0
  %sy = extractvalue %struct.Vec2f %s, 1
  %sw = load float, ptr %out, align 4
  call void @check_abs_error(float %sx, float %x, float f0x360637BD)
  call void @check_abs_error(float %sy, float %y, float f0x360637BD)
  call void @check_abs_error(float %sw, float %w, float f0x360637BD)
  ret void
}

define internal void @test_filter_table() nounwind {
entry:
  %flt = alloca %struct.PbrtFilter, align 4
  call void @c_begin(ptr @n_filter_table)
  ; Preserve CPU rounding in analytic filters before the camera ray is hashed.
  %weight = alloca float, align 4
  %ux = fdiv float 1.0, 24.0
  %uy = fsub float 1.0, %ux
  %u0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %u = insertvalue %struct.Vec2f %u0, float %uy, 1
  store %struct.PbrtFilter { i32 0, float 0.5, float 1.125, float 0.0, float 0.0 }, ptr %flt, align 4
  %box = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u, ptr %weight)
  %box_x = extractvalue %struct.Vec2f %box, 0
  %box_y = extractvalue %struct.Vec2f %box, 1
  %bx_ok = fcmp oeq float %box_x, f0xBEEAAAAA
  %by_ok = fcmp oeq float %box_y, 1.03125
  call void @c_check(i1 %bx_ok)
  call void @c_check(i1 %by_ok)
  store i32 1, ptr %flt, align 4
  %tent = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u, ptr %weight)
  %tent_x = extractvalue %struct.Vec2f %tent, 0
  %tent_y = extractvalue %struct.Vec2f %tent, 1
  %tx_ok = fcmp oeq float %tent_x, f0xBEB61962
  %ty_ok = fcmp oeq float %tent_y, f0x3F4CDC8E
  call void @c_check(i1 %tx_ok)
  call void @c_check(i1 %ty_ok)

  call void @pbrt_filter_init_default(ptr %flt)
  %center = call float @pbrt_filter_eval(ptr %flt, %struct.Vec2f zeroinitializer)
  %area = call float @pbrt_filter_integral(ptr %flt)
  call void @check_abs_error(float %center, float f0x3F1F5FB2, float f0x3456BF95)
  call void @check_abs_error(float %area, float f0x3F713904, float f0x34A10FB0)
  call void @check_filter_record(%struct.PbrtFilter { i32 2, float f0x3FC00000, float f0x3FC00000, float f0x3F000000, float f0x00000000 },
                                 %struct.Vec2f { float f0x3F600000, float f0x3EA00000 },
                                 float f0x3F0F8264, float f0xBE757DB4, float f0x3F713B36)
  call void @check_filter_record(%struct.PbrtFilter { i32 2, float f0x3FA00000, float f0x40100000, float f0x3F333333, float f0x00000000 },
                                 %struct.Vec2f { float f0x3E400000, float f0x3F400000 },
                                 float f0xBEF75C58, float f0x3EEF1F0E, float f0x3F2063A3)
  call void @check_filter_record(%struct.PbrtFilter { i32 3, float f0x40000000, float f0x40000000, float f0x3EAAAAAB, float f0x3EAAAAAB },
                                 %struct.Vec2f { float f0x3C23D70A, float f0x3F000000 },
                                 float f0xBFB5AA46, float f0xB3800000, float f0xBF928B0A)
  call void @check_filter_record(%struct.PbrtFilter { i32 4, float f0x40800000, float f0x40800000, float f0x40400000, float f0x00000000 },
                                 %struct.Vec2f { float f0x3C23D70A, float f0x3F000000 },
                                 float f0xC01BB61C, float f0x00000000, float f0x3FF034F3)
  call void @check_filter_record(%struct.PbrtFilter { i32 4, float f0x40800000, float f0x40800000, float f0x40400000, float f0x00000000 },
                                 %struct.Vec2f { float f0x3F600000, float f0x3EA00000 },
                                 float f0x3F2B69A8, float f0xBE898344, float f0x3FF034F3)
  ; Wide Lanczos: the v4 grid has 288 x 64 cells, not 256 x 64.
  ; This fixed quantile is in a negative lobe.
  call void @check_filter_record(%struct.PbrtFilter { i32 4, float 9.0, float 2.0, float 3.0, float 0.0 },
                                 %struct.Vec2f { float 0.392578125, float 0.001953125 },
                                 float f0xBE1D68E0, float f0xBFED7B6A, float f0xBFEE696D)
  ; Reference Mitchell samples above the former area and axis limits.
  call void @check_filter_record(%struct.PbrtFilter { i32 3, float f0x42040000, float f0x42000000, float f0x3EAAAAAB, float f0x3EAAAAAB },
                                 %struct.Vec2f { float f0x3E000000, float f0x3F400000 },
                                 float f0xC10F5384, float f0x40A524C8, float f0x43971E50)
  call void @check_filter_record(%struct.PbrtFilter { i32 3, float f0x43010000, float f0x40000000, float f0x3EAAAAAB, float f0x3EAAAAAB },
                                 %struct.Vec2f { float f0x3C23D70A, float f0x3F000000 },
                                 float f0xC2B7194C, float f0xB3800000, float f0xC293AF9F)
  call void @c_end()
  ret void
}

@n_ortho_raster = private unnamed_addr constant [25 x i8] c"core/orthographic_raster\00", align 1
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)

; At either precision, the predecessor of 32 loses its low bit when
; incremented on the raster. One camera pixel spans exactly 1/4 unit.
define internal void @test_ortho_raster() nounwind {
entry:
  %cam = alloca %struct.PbrtCamera, align 16
  %xf = alloca %struct.Transform, align 16
  %aux = alloca %struct.PbrtRayDiff, align 4
  call void @c_begin(ptr @n_ortho_raster)
  %p = call float @lml_next_float_down(float 32.0)
  %f0 = insertvalue %struct.Vec2f poison, float %p, 0
  %film = insertvalue %struct.Vec2f %f0, float %p, 1
  %gap = fsub float 32.0, %p
  %epsilon = fmul float %gap, 0.25
  call void @pbrt_xform_translate(%struct.Vec3f { float 0.0, float 0.0, float 4.0 }, ptr %xf)
  call void @pbrt_camera_init(ptr %cam, i32 1, ptr %xf, float 90.0, i32 64, i32 64, float 0.0, float 2.0, float 0.0, float 1.0, i32 -1, i32 1, float -8.0, float 8.0, float -8.0, float 8.0)
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %film, %struct.Vec2f zeroinitializer, float 0.5)
  %o = extractvalue %struct.Ray %ray, 0
  %d = extractvalue %struct.Ray %ray, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %film, %struct.Vec2f zeroinitializer, float 0.5, float 0.5, %struct.Vec3f %o, %struct.Vec3f %d, ptr %aux)
  %r = load %struct.PbrtRayDiff, ptr %aux, align 4
  %x = extractvalue %struct.PbrtRayDiff %r, 0, 0
  %y = extractvalue %struct.PbrtRayDiff %r, 1, 1
  %ex = fsub float 0.125, %epsilon
  %ey = fneg float %ex
  %x_ok = fcmp oeq float %x, %ex
  %y_ok = fcmp oeq float %y, %ey
  call void @c_check(i1 %x_ok)
  call void @c_check(i1 %y_ok)

  ; The lens point (1/4,0,0) cancels the x step on the focus plane.
  ; The remaining vector (-epsilon,epsilon,2) rounds to length 2.
  call void @pbrt_camera_init(ptr %cam, i32 1, ptr %xf, float 90.0, i32 64, i32 64, float 0.5, float 2.0, float 0.0, float 1.0, i32 -1, i32 1, float -8.0, float 8.0, float -8.0, float 8.0)
  %focused = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %film, %struct.Vec2f { float 0.75, float 0.5 }, float 0.5)
  %fo = extractvalue %struct.Ray %focused, 0
  %fd = extractvalue %struct.Ray %focused, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %film, %struct.Vec2f { float 0.75, float 0.5 }, float 0.5, float 1.0, %struct.Vec3f %fo, %struct.Vec3f %fd, ptr %aux)
  %fr = load %struct.PbrtRayDiff, ptr %aux, align 4
  %rx = extractvalue %struct.PbrtRayDiff %fr, 2, 0
  %target = fmul float %epsilon, -0.5
  %focus_ok = fcmp oeq float %rx, %target
  call void @c_check(i1 %focus_ok)

  ; The transformed main ray alone receives the origin error offset.
  %z = extractvalue %struct.Vec3f %fo, 2
  %xz = extractvalue %struct.PbrtRayDiff %fr, 0, 2
  %yz = extractvalue %struct.PbrtRayDiff %fr, 1, 2
  %shifted = fcmp ogt float %z, 4.0
  %xz_ok = fcmp oeq float %xz, 4.0
  %yz_ok = fcmp oeq float %yz, 4.0
  call void @c_check(i1 %shifted)
  call void @c_check(i1 %xz_ok)
  call void @c_check(i1 %yz_ok)
  call void @c_end()
  ret void
}

@n_raster = private unnamed_addr constant [24 x i8] c"core/perspective_raster\00", align 1

declare void @pbrt_xform_scale(float, float, float, ptr)
declare void @pbrt_xform_look_at(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)

; Identity camera, 42 degrees at 48x48. v4 CPU GenerateRayDifferential
; reference values, not algebraically equivalent normalized-device rays.
define internal void @test_raster() nounwind {
entry:
  %cam = alloca %struct.PbrtCamera, align 16
  %xf = alloca %struct.Transform, align 16
  %aux = alloca %struct.PbrtRayDiff, align 4
  call void @c_begin(ptr @n_raster)
  call void @pbrt_xform_identity(ptr %xf)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 42.0, i32 48, i32 48, float 0.0, float 100.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  %r0 = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float f0xBF800000, float f0xBF800000 }, %struct.Vec2f zeroinitializer, float 0.5)
  %v00 = extractvalue %struct.Ray %r0, 1, 0
  %eq00 = fcmp oeq float %v00, f0xBEB2352B
  call void @c_check(i1 %eq00)
  %v01 = extractvalue %struct.Ray %r0, 1, 1
  %eq01 = fcmp oeq float %v01, f0x3EB2352B
  call void @c_check(i1 %eq01)
  %v02 = extractvalue %struct.Ray %r0, 1, 2
  %eq02 = fcmp oeq float %v02, f0x3F5ED6A9
  call void @c_check(i1 %eq02)
  %r1 = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float f0x41C1F147, float f0x41C21505 }, %struct.Vec2f zeroinitializer, float 0.5)
  %v10 = extractvalue %struct.Ray %r1, 1, 0
  %eq10 = fcmp oeq float %v10, f0x3B7E8374
  call void @c_check(i1 %eq10)
  %v11 = extractvalue %struct.Ray %r1, 1, 1
  %eq11 = fcmp oeq float %v11, f0xBB886730
  call void @c_check(i1 %eq11)
  %v12 = extractvalue %struct.Ray %r1, 1, 2
  %eq12 = fcmp oeq float %v12, f0x3F7FFEF0
  call void @c_check(i1 %eq12)
  %r2 = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float f0x4174D784, float f0x420BF926 }, %struct.Vec2f zeroinitializer, float 0.5)
  %v20 = extractvalue %struct.Ray %r2, 1, 0
  %eq20 = fcmp oeq float %v20, f0xBE0AFF2D
  call void @c_check(i1 %eq20)
  %v21 = extractvalue %struct.Ray %r2, 1, 1
  %eq21 = fcmp oeq float %v21, f0xBE2FB065
  call void @c_check(i1 %eq21)
  %v22 = extractvalue %struct.Ray %r2, 1, 2
  %eq22 = fcmp oeq float %v22, f0x3F79CC6F
  call void @c_check(i1 %eq22)
  ; The reference projects pFilm, then adds a one-pixel camera-space
  ; displacement. Reprojecting (10,5) or (9,6) changes both derivatives.
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 36.0, i32 24, i32 16, float 0.0, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.5, float 1.5, float -1.0, float 1.0)
  %oblique = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float 9.0, float 5.0 }, %struct.Vec2f zeroinitializer, float 0.5)
  %rd = extractvalue %struct.Ray %oblique, 1
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f { float 9.0, float 5.0 }, %struct.Vec2f zeroinitializer, float 0.5, float 1.0, %struct.Vec3f zeroinitializer, %struct.Vec3f %rd, ptr %aux)
  %rays = load %struct.PbrtRayDiff, ptr %aux, align 4
  %ax = extractvalue %struct.PbrtRayDiff %rays, 2, 0
  %ax_ok = fcmp oeq float %ax, f0xBDA49A6E
  call void @c_check(i1 %ax_ok)
  %ay = extractvalue %struct.PbrtRayDiff %rays, 3, 1
  %ay_ok = fcmp oeq float %ay, f0x3DA49A71
  call void @c_check(i1 %ay_ok)

  ; Same film and lens, now with the glass scene's tilted LookAt.
  ; Swap the forward and inverse matrices as the parser does for Camera.
  call void @pbrt_xform_look_at(%struct.Vec3f {float 0.0, float f0x3FCCCCCD, float -5.0}, %struct.Vec3f {float 0.0, float f0x3F733333, float 0.5}, %struct.Vec3f {float 0.0, float 1.0, float 0.0}, ptr %xf)
  %look = load %struct.Transform, ptr %xf, align 16
  %forward = extractvalue %struct.Transform %look, 0
  %inverse = extractvalue %struct.Transform %look, 1
  %pose0 = insertvalue %struct.Transform poison, %struct.SquareMatrix4 %inverse, 0
  %pose = insertvalue %struct.Transform %pose0, %struct.SquareMatrix4 %forward, 1
  store %struct.Transform %pose, ptr %xf, align 16
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 36.0, i32 24, i32 16, float 0.0, float 10.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.5, float 1.5, float -1.0, float 1.0)
  %film0 = insertvalue %struct.Vec2f poison, float f0x41157ED6, 0
  %film = insertvalue %struct.Vec2f %film0, float f0x406A04AA, 1
  %tilted = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %film, %struct.Vec2f zeroinitializer, float 0.5)
  %origin = extractvalue %struct.Ray %tilted, 0
  %dir = extractvalue %struct.Ray %tilted, 1
  %dy = extractvalue %struct.Vec3f %dir, 1
  %dz = extractvalue %struct.Vec3f %dir, 2
  %dy_ok = fcmp oeq float %dy, f0x3D67F21A
  %dz_ok = fcmp oeq float %dz, f0x3F7E2765
  call void @c_check(i1 %dy_ok)
  call void @c_check(i1 %dz_ok)
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %film, %struct.Vec2f zeroinitializer, float 0.5, float 1.0, %struct.Vec3f %origin, %struct.Vec3f %dir, ptr %aux)
  %tilt_aux = load %struct.PbrtRayDiff, ptr %aux, align 4
  %rx_y = extractvalue %struct.PbrtRayDiff %tilt_aux, 2, 1
  %ry_z = extractvalue %struct.PbrtRayDiff %tilt_aux, 3, 2
  %rx_ok = fcmp oeq float %rx_y, f0x3D68BDB8
  %ry_ok = fcmp oeq float %ry_z, f0x3F7E82D6
  call void @c_check(i1 %rx_ok)
  call void @c_check(i1 %ry_ok)

  ; A scaled camera must preserve the transformed ray parameterization.
  call void @pbrt_xform_scale(float 1.0, float 1.0, float 2.0, ptr %xf)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 90.0, i32 8, i32 8, float 0.0, float 100.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  %scaled = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f { float 4.0, float 4.0 }, %struct.Vec2f zeroinitializer, float 0.5)
  %z = extractvalue %struct.Ray %scaled, 1, 2
  %ok = fcmp oeq float %z, 2.0
  call void @c_check(i1 %ok)
  call void @c_end()
  ret void
}

@n_rng_restart = private unnamed_addr constant [25 x i8] c"core/sampler_rng_restart\00", align 1

; The same pixel, sample and logical dimension must resume the continuous
; stream, including the first light after the six camera dimensions.
define internal void @check_rng_restart(ptr %s, i32 %kind, i32 %no_jitter, i32 %dim) nounwind {
entry:
  call void @pbrt_sampler_init_config(ptr %s, i32 %kind, i32 16, i32 7, i32 0, i32 4, i32 %no_jitter)
  call void @pbrt_sampler_start_pixel(ptr %s, i32 5, i32 7, i32 3, i32 0)
  br label %skip
skip:
  %i = phi i32 [ 0, %entry ], [ %next, %skip ]
  %discard = call float @pbrt_sampler_get_1d(ptr %s)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %dim
  br i1 %more, label %skip, label %compare
compare:
  %pick = call float @pbrt_sampler_get_1d(ptr %s)
  %uv = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %s)
  call void @pbrt_sampler_start_pixel(ptr %s, i32 5, i32 7, i32 3, i32 %dim)
  %resumed = call float @pbrt_sampler_get_1d(ptr %s)
  %pair = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %s)
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  %x = extractvalue %struct.Vec2f %pair, 0
  %y = extractvalue %struct.Vec2f %pair, 1
  %same = fcmp oeq float %pick, %resumed
  %same_x = fcmp oeq float %u, %x
  %same_y = fcmp oeq float %v, %y
  call void @c_check(i1 %same)
  call void @c_check(i1 %same_x)
  call void @c_check(i1 %same_y)
  ret void
}

define internal void @test_rng_restart() nounwind {
entry:
  %s = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @n_rng_restart)
  call void @check_rng_restart(ptr %s, i32 1, i32 0, i32 1)
  call void @check_rng_restart(ptr %s, i32 1, i32 0, i32 6)
  call void @check_rng_restart(ptr %s, i32 1, i32 0, i32 13)
  call void @check_rng_restart(ptr %s, i32 6, i32 0, i32 1)
  call void @check_rng_restart(ptr %s, i32 6, i32 0, i32 6)
  call void @check_rng_restart(ptr %s, i32 6, i32 0, i32 13)
  call void @check_rng_restart(ptr %s, i32 6, i32 1, i32 1)
  call void @check_rng_restart(ptr %s, i32 6, i32 1, i32 6)
  call void @check_rng_restart(ptr %s, i32 6, i32 1, i32 13)
  call void @c_end()
  ret void
}

define internal void @test_v4_sampler_sequences() nounwind {
entry:
  %s = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @n_sequence)
  %end_ptr = getelementptr %struct.PbrtSampler, ptr null, i64 1
  %bytes = ptrtoint ptr %end_ptr to i64
  %layout = icmp eq i64 %bytes, 624
  call void @c_check(i1 %layout)
  br label %loop
loop:
  %k = phi i32 [ 0, %entry ], [ %next, %loop ]
  %row = getelementptr [4 x [9 x i32]], ptr @v4_samples, i64 0, i32 %k
  call void @pbrt_sampler_init(ptr %s, i32 %k, i32 1024, i32 7)
  call void @pbrt_sampler_set_resolution(ptr %s, i32 48, i32 40)
  ; Include backward seeking on a cached pixel.
  call void @pbrt_sampler_start_pixel(ptr %s, i32 5, i32 7, i32 1023, i32 0)
  call void @pbrt_sampler_start_pixel(ptr %s, i32 5, i32 7, i32 3, i32 0)
  %lambda = call float @pbrt_sampler_get_1d(ptr %s)
  %pixel = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %s)
  %time = call float @pbrt_sampler_get_1d(ptr %s)
  %lens = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %s)
  %pick = call float @pbrt_sampler_get_1d(ptr %s)
  %light = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %s)
  %px = extractvalue %struct.Vec2f %pixel, 0
  %py = extractvalue %struct.Vec2f %pixel, 1
  %lx = extractvalue %struct.Vec2f %lens, 0
  %ly = extractvalue %struct.Vec2f %lens, 1
  %ux = extractvalue %struct.Vec2f %light, 0
  %uy = extractvalue %struct.Vec2f %light, 1
  call void @check_sample_bits(float %lambda, ptr %row, i64 0)
  call void @check_sample_bits(float %px, ptr %row, i64 1)
  call void @check_sample_bits(float %py, ptr %row, i64 2)
  call void @check_sample_bits(float %time, ptr %row, i64 3)
  call void @check_sample_bits(float %lx, ptr %row, i64 4)
  call void @check_sample_bits(float %ly, ptr %row, i64 5)
  call void @check_sample_bits(float %pick, ptr %row, i64 6)
  call void @check_sample_bits(float %ux, ptr %row, i64 7)
  call void @check_sample_bits(float %uy, ptr %row, i64 8)
  %next = add i32 %k, 1
  %more = icmp ult i32 %next, 4
  br i1 %more, label %loop, label %halton
halton:
  ; A 2D request at 999 restarts at 2 rather than splitting the pair.
  call void @pbrt_sampler_init(ptr %s, i32 2, i32 1024, i32 7)
  call void @pbrt_sampler_set_resolution(ptr %s, i32 48, i32 40)
  call void @pbrt_sampler_start_pixel(ptr %s, i32 5, i32 7, i32 3, i32 999)
  %pair = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %s)
  %a = extractvalue %struct.Vec2f %pair, 0
  %b = extractvalue %struct.Vec2f %pair, 1
  %h = getelementptr [4 x [9 x i32]], ptr @v4_samples, i64 0, i32 2
  call void @check_sample_bits(float %a, ptr %h, i64 0)
  call void @check_sample_bits(float %b, ptr %h, i64 3)
  ; A resolution change invalidates the cached index; height one has scale one.
  call void @pbrt_sampler_set_resolution(ptr %s, i32 17, i32 1)
  call void @pbrt_sampler_start_pixel(ptr %s, i32 5, i32 0, i32 3, i32 0)
  %hu = call float @pbrt_sampler_get_1d(ptr %s)
  %hu32 = bitcast float %hu to i32
  %hok = icmp eq i32 %hu32, 1061270554
  call void @c_check(i1 %hok)
  call void @c_end()
  ret void
}

; Bit-exact PbrtSampler (kind == 3, Sobol) 8-wide lazy block cache test across 1D/2D & dim>=1024 wrap
define internal void @test_sobol_sampler_simd8() nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @n_c13)
  ; v4 SobolIntervalToIndex(6, 313, {17,29}) = 1285858. Hash(dim,77)
  ; is the 8-byte key (77 << 32) | dim with a zero initial hash seed.
  call void @pbrt_sampler_init(ptr %samp, i32 3, i32 1024, i32 77)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 48, i32 40)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 17, i32 29, i32 313, i32 0)
  br label %l1d

l1d:
  %d = phi i32 [ 0, %entry ], [ %d1, %l1d ]
  %got = call float @pbrt_sampler_get_1d(ptr %samp)
  %dm = add i32 %d, 2
  %da = zext i32 %dm to i64
  %key = or i64 330712481792, %da
  %h64 = call i64 @lml_hash_u64(i64 %key, i64 0)
  %sc = trunc i64 %h64 to i32
  %ref = call float @pbrt_sobol_sample(i64 1285858, i32 %dm, i32 %sc, i32 1)
  %gu = bitcast float %got to i32
  %ru = bitcast float %ref to i32
  %eq = icmp eq i32 %gu, %ru
  call void @c_check(i1 %eq)
  %d1 = add nuw nsw i32 %d, 1
  %m1 = icmp slt i32 %d1, 32
  br i1 %m1, label %l1d, label %start_2d

start_2d:
  ; Start at 1019. The pair at 1023 wraps to 2,3. Also cross an ordinary SIMD block.
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 17, i32 29, i32 313, i32 1019)
  br label %l2d

l2d:
  %i2 = phi i32 [ 0, %start_2d ], [ %i2_n, %l2d ]
  %first = icmp ult i32 %i2, 4
  %before = add i32 1019, %i2
  %after = sub i32 %i2, 2
  %dm0 = select i1 %first, i32 %before, i32 %after
  %dm1 = add i32 %dm0, 1
  %v2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %gx = extractvalue %struct.Vec2f %v2, 0
  %gy = extractvalue %struct.Vec2f %v2, 1
  %cd0 = zext i32 %dm0 to i64
  %cd1 = zext i32 %dm1 to i64
  %key0 = or i64 330712481792, %cd0
  %key1 = or i64 330712481792, %cd1
  %h0 = call i64 @lml_hash_u64(i64 %key0, i64 0)
  %h1 = call i64 @lml_hash_u64(i64 %key1, i64 0)
  %sc0 = trunc i64 %h0 to i32
  %sc1 = trunc i64 %h1 to i32
  %rx = call float @pbrt_sobol_sample(i64 1285858, i32 %dm0, i32 %sc0, i32 1)
  %ry = call float @pbrt_sobol_sample(i64 1285858, i32 %dm1, i32 %sc1, i32 1)
  %gxu = bitcast float %gx to i32
  %rxu = bitcast float %rx to i32
  %gyu = bitcast float %gy to i32
  %ryu = bitcast float %ry to i32
  %eqx = icmp eq i32 %gxu, %rxu
  %eqy = icmp eq i32 %gyu, %ryu
  call void @c_check(i1 %eqx)
  call void @c_check(i1 %eqy)
  %i2_n = add nuw nsw i32 %i2, 2
  %m2 = icmp slt i32 %i2_n, 20
  br i1 %m2, label %l2d, label %cross
cross:
  ; A pair starting at lane 7 must refill the cache between x and y.
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 17, i32 29, i32 313, i32 7)
  %xy = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %x = extractvalue %struct.Vec2f %xy, 0
  %y = extractvalue %struct.Vec2f %xy, 1
  %h7 = call i64 @lml_hash_u64(i64 330712481799, i64 0)
  %h8 = call i64 @lml_hash_u64(i64 330712481800, i64 0)
  %seed7 = trunc i64 %h7 to i32
  %seed8 = trunc i64 %h8 to i32
  %x7 = call float @pbrt_sobol_sample(i64 1285858, i32 7, i32 %seed7, i32 1)
  %y8 = call float @pbrt_sobol_sample(i64 1285858, i32 8, i32 %seed8, i32 1)
  call void @chk_f32_eq(float %x, float %x7)
  call void @chk_f32_eq(float %y, float %y8)
  br label %done

done:
  call void @c_end()
  ret void
}

; Bit-exact LL3 Prepared BSDF test across all 7 prepared material kinds (+ unbaked/baked + regularized)
define internal void @chk_spec4_eq(<4 x float> %a, <4 x float> %b) nounwind {
entry:
  %ai = bitcast <4 x float> %a to <4 x i32>
  %bi = bitcast <4 x float> %b to <4 x i32>
  %eq = icmp eq <4 x i32> %ai, %bi
  %eb = bitcast <4 x i1> %eq to i4
  %all = icmp eq i4 %eb, -1
  call void @c_check(i1 %all)
  ret void
}

define internal void @chk_f32_eq(float %a, float %b) nounwind {
entry:
  %ai = bitcast float %a to i32
  %bi = bitcast float %b to i32
  %eq = icmp eq i32 %ai, %bi
  call void @c_check(i1 %eq)
  ret void
}

define internal void @chk_vec3_eq(%struct.Vec3f %a, %struct.Vec3f %b) nounwind {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  call void @chk_f32_eq(float %ax, float %bx)
  call void @chk_f32_eq(float %ay, float %by)
  call void @chk_f32_eq(float %az, float %bz)
  ret void
}

declare %struct.BSDFSample @pbrt_dielectric_sample_world(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, i32)
declare <4 x float> @pbrt_dielectric_f_and_pdf_world(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, ptr)
declare float @pbrt_dielectric_pdf_world(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f)
@n_glass = private unnamed_addr constant [26 x i8] c"core/dielectric_transport\00"

; v4 DielectricBxDF::Sample_f, eta=1.5, radiance, uc=.75. Check both
; orientations. tx is a single division; unlike tz it has no FMA dependence.
define internal void @check_glass_delta(ptr %mat, float %x, float %z, float %tx, float %tz, float %pdf, float %f, float %eta) nounwind {
entry:
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %t = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %o = insertvalue %struct.Vec3f zeroinitializer, float %x, 0
  %wo = insertvalue %struct.Vec3f %o, float %z, 2
  %bs = call %struct.BSDFSample @pbrt_dielectric_sample_world(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec3f %wo, float 0.75, %struct.Vec2f zeroinitializer, i32 0)
  %wi_x = extractvalue %struct.BSDFSample %bs, 1, 0
  %wi_z = extractvalue %struct.BSDFSample %bs, 1, 2
  %p = extractvalue %struct.BSDFSample %bs, 2
  %e = extractvalue %struct.BSDFSample %bs, 4
  %spec = extractvalue %struct.BSDFSample %bs, 0
  %val = extractelement <4 x float> %spec, i32 0
  call void @chk_f32_eq(float %wi_x, float %tx)
  call void @chk_f32_eq(float %e, float %eta)
  %dz = fsub float %wi_z, %tz
  %dp = fsub float %p, %pdf
  %df = fsub float %val, %f
  %az = call float @llvm.fabs.f32(float %dz)
  %ap = call float @llvm.fabs.f32(float %dp)
  %af = call float @llvm.fabs.f32(float %df)
  %z_ok = fcmp ole float %az, f0x34800000
  %p_ok = fcmp ole float %ap, f0x34800000
  %f_ok = fcmp ole float %af, f0x35800000
  call void @c_check(i1 %z_ok)
  call void @c_check(i1 %p_ok)
  call void @c_check(i1 %f_ok)
  ret void
}

; For a sampled glossy direction the reconstructed microfacet normal can
; differ by a few ulps. Both evaluation entry points must return the same PDF.
define internal void @check_glass_glossy(ptr %mat, float %uc, i32 %mode) nounwind {
entry:
  %pdf = alloca float, align 4
  %n = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %t = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 0
  %wo = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.0, float f0x3F5DB3D7)
  %bs = call %struct.BSDFSample @pbrt_dielectric_sample_world(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec3f %wo, float %uc, %struct.Vec2f { float 0.375, float 0.625 }, i32 %mode)
  %wi = extractvalue %struct.BSDFSample %bs, 1
  %p = extractvalue %struct.BSDFSample %bs, 2
  %spec = extractvalue %struct.BSDFSample %bs, 0
  %f = extractelement <4 x float> %spec, i32 0
  %g = call <4 x float> @pbrt_dielectric_f_and_pdf_world(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec3f %wo, %struct.Vec3f %wi, i32 %mode, ptr %pdf)
  %val = extractelement <4 x float> %g, i32 0
  %p1 = load float, ptr %pdf, align 4
  %p2 = call float @pbrt_dielectric_pdf_world(ptr %mat, %struct.Vec3f %n, %struct.Vec3f %t, %struct.Vec3f %wo, %struct.Vec3f %wi)
  call void @chk_f32_eq(float %p1, float %p2)
  %pos = fcmp ogt float %p, 0.0
  call void @c_check(i1 %pos)
  %pr = fdiv float %p1, %p
  %fr = fdiv float %val, %f
  %dp = fsub float %pr, 1.0
  %df = fsub float %fr, 1.0
  %ap = call float @llvm.fabs.f32(float %dp)
  %af = call float @llvm.fabs.f32(float %df)
  %p_ok = fcmp ole float %ap, f0x37800000
  %f_ok = fcmp ole float %af, f0x37800000
  call void @c_check(i1 %p_ok)
  call void @c_check(i1 %f_ok)
  ret void
}

define internal void @test_glass_transport() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 16
  call void @c_begin(ptr @n_glass)
  store %struct.PbrtMaterial zeroinitializer, ptr %mat, align 16
  %eta = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  store float 1.5, ptr %eta, align 4
  call void @check_glass_delta(ptr %mat, float f0x3F5DB3D7, float f0x3F000000, float f0xBF13CD3A, float f0xBF5105EB, float f0x3F692B10, float f0x3EFDD767, float f0x3FC00000)
  call void @check_glass_delta(ptr %mat, float f0x3F47D706, float f0x3F200000, float f0xBF053A04, float f0xBF5A9A03, float f0x3F709011, float f0x3EFA6A8E, float f0x3FC00000)
  call void @check_glass_delta(ptr %mat, float f0x3EF7DEF6, float f0x3F600000, float f0xBEA53F4F, float f0xBF724CD2, float f0x3F756D45, float f0x3EE67DF7, float f0x3FC00000)
  call void @check_glass_delta(ptr %mat, float f0x3EB22B20, float f0x3F700000, float f0xBE6D8ED5, float f0xBF79040E, float f0x3F75AFBD, float f0x3EE0835C, float f0x3FC00000)
  call void @check_glass_delta(ptr %mat, float f0x3EF7DEF6, float f0xBF600000, float f0xBF39E738, float f0x3F300001, float f0x3F72A3D8, float f0x4046860C, float f0x3F2AAAAB)
  call void @check_glass_delta(ptr %mat, float f0x3EB22B20, float f0xBF700000, float f0xBF05A058, float f0x3F5A5B85, float f0x3F754717, float f0x4021C0C6, float f0x3F2AAAAB)
  %u = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %v = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  store float 0.25, ptr %u, align 4
  store float 0.5, ptr %v, align 4
  call void @check_glass_glossy(ptr %mat, float 0.0, i32 0)
  call void @check_glass_glossy(ptr %mat, float 0.75, i32 0)
  call void @check_glass_glossy(ptr %mat, float 0.75, i32 1)
  call void @c_end()
  ret void
}

define internal void @test_prepared_bsdf_parity() nounwind {
entry:
  %mats = alloca [9 x %struct.PbrtMaterial], align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  %p_ref = alloca float, align 4
  %p_got = alloca float, align 4
  call void @c_begin(ptr @n_c14)

  %mszp = getelementptr [9 x %struct.PbrtMaterial], ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 %msz, i1 false)

  ; Common init: tex ids = -1, remap = 1
  br label %init_loop
init_loop:
  %ii = phi i32 [ 0, %entry ], [ %ii1, %init_loop ]
  %ii64 = zext nneg i32 %ii to i64
  %mp0 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 %ii64
  %t0p = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 1
  %t1p = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 2
  %t2p = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 3
  %r0p = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 4
  %r1p = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 5
  %r2p = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 6
  %rup = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 7
  %rvp = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 8
  %etp = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 9
  %thp = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 10
  %rmp = getelementptr %struct.PbrtMaterial, ptr %mp0, i64 0, i32 12
  store i32 -1, ptr %t0p, align 4
  store i32 -1, ptr %t1p, align 4
  store i32 -1, ptr %t2p, align 4
  %c0 = call %struct.Vec3f @pbrt_vec3_make(float 0.625, float 0.375, float 0.25)
  %c1 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.5, float 0.125)
  %c2 = call %struct.Vec3f @pbrt_vec3_make(float 0.125, float 0.25, float 0.5)
  store %struct.Vec3f %c0, ptr %r0p, align 4
  store %struct.Vec3f %c1, ptr %r1p, align 4
  store %struct.Vec3f %c2, ptr %r2p, align 4
  store float 0.25, ptr %rup, align 4
  store float 0.125, ptr %rvp, align 4
  store float 1.5, ptr %etp, align 4
  store float 0.5, ptr %thp, align 4
  store i32 1, ptr %rmp, align 4
  %ii1 = add nuw nsw i32 %ii, 1
  %imore = icmp slt i32 %ii1, 9
  br i1 %imore, label %init_loop, label %setup_kinds

setup_kinds:
  ; 0:Diff, 1:Cond, 2:Diel, 3:DTrans(unbaked), 4:DTrans(baked), 5:CDiff, 6:CCond, 7:Hair(baked), 8:ThinDiel(fallback)
  %k0 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 0, i32 0
  %k1 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1, i32 0
  %k2 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 2, i32 0
  %k3 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 3, i32 0
  %k4 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 4, i32 0
  %k5 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 5, i32 0
  %k6 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6, i32 0
  %k7 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 7, i32 0
  %k8 = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 8, i32 0
  store i32 0, ptr %k0, align 4
  store i32 1, ptr %k1, align 4
  store i32 2, ptr %k2, align 4
  store i32 3, ptr %k3, align 4
  store i32 3, ptr %k4, align 4
  store i32 4, ptr %k5, align 4
  store i32 5, ptr %k6, align 4
  ; Exercise all layered paths, not just the unscattered top reflection.
  %cd_count = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 5, i32 20
  %cd_depth = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 5, i32 21
  %cc_count = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6, i32 20
  %cc_depth = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6, i32 21
  %cc_seed = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6, i32 19
  %cc_g = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6, i32 11
  store i32 4, ptr %cd_count, align 4
  store i32 10, ptr %cd_depth, align 4
  store i32 3, ptr %cc_count, align 4
  store i32 3, ptr %cc_depth, align 4
  store i32 7, ptr %cc_seed, align 4
  store float 0.5, ptr %cc_g, align 4
  store i32 7, ptr %k7, align 4
  store i32 8, ptr %k8, align 4
  ; Hair parameters: eum=0.3, phe=0.2, alpha=2.0, beta_m=0.25, beta_n=0.125
  %h_r0p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 7, i32 4
  %h_v0 = call %struct.Vec3f @pbrt_vec3_make(float f0x3E99999A, float f0x3E4CCCCD, float 2.0)
  store %struct.Vec3f %h_v0, ptr %h_r0p, align 4
  ; Conductor / CoatedConductor eta,k > 0
  %c1_e = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1, i32 4
  %c1_k = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1, i32 5
  %c6_e = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6, i32 4
  %c6_k = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6, i32 5
  %ce = call %struct.Vec3f @pbrt_vec3_make(float 1.5, float 1.25, float 1.0)
  %ck = call %struct.Vec3f @pbrt_vec3_make(float 3.5, float 2.5, float 2.0)
  store %struct.Vec3f %ce, ptr %c1_e, align 4
  store %struct.Vec3f %ck, ptr %c1_k, align 4
  store %struct.Vec3f %ce, ptr %c6_e, align 4
  store %struct.Vec3f %ck, ptr %c6_k, align 4

  ; Bake slots 0, 1, 2, 4, 5, 6, 7 (leave slot 3 unbaked DTrans to test unbaked path too!)
  %m0p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 0
  %m1p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1
  %m2p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 2
  %m4p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 4
  %m5p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 5
  %m6p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 6
  %m7p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 7
  call void @pbrt_material_bake(ptr %m0p, ptr null, i32 0)
  call void @pbrt_material_bake(ptr %m1p, ptr null, i32 0)
  call void @pbrt_material_bake(ptr %m2p, ptr null, i32 0)
  call void @pbrt_material_bake(ptr %m4p, ptr null, i32 0)
  call void @pbrt_material_bake(ptr %m6p, ptr null, i32 0)
  call void @pbrt_material_bake(ptr %m7p, ptr null, i32 0)
  ; HairBxDF::SigmaAFromReflectance: beta_n=1/8 is dyadic, as are
  ; its powers. Isolate rounding of the coefficient sum from log().
  %hair_slot = getelementptr %struct.PbrtMaterial, ptr %m7p, i64 0, i32 16
  %hair_params = load <4 x float>, ptr %hair_slot, align 4
  %hair_d = extractelement <4 x float> %hair_params, i32 3
  %h1d = fmul float f0x3E5C28F6, 0.125
  %h2d = fmul float f0x40220C4A, 0.015625
  %h3d = fmul float f0x412BAE14, 0.001953125
  %h4d = fmul float f0x40B25E35, 0.000244140625
  %h5d = fmul float f0x3E7AE148, 0.000030517578125
  %hd1 = fsub float f0x40BF020C, %h1d
  %hd2 = fadd float %hd1, %h2d
  %hd3 = fsub float %hd2, %h3d
  %hd4 = fadd float %hd3, %h4d
  %hd5 = fadd float %hd4, %h5d
  %hair_ok = fcmp oeq float %hair_d, %hd5
  call void @c_check(i1 %hair_ok)

  %p = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float -0.5, float 1.25)
  %ns0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.5, float 0.75)
  %ns = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ns0)
  %dpdu = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -0.25, float 0.125)
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.375, float 0.25, float 0.875)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %wi0 = call %struct.Vec3f @pbrt_vec3_make(float -0.25, float 0.625, float 0.5)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi0)
  %uv0 = insertvalue %struct.Vec2f undef, float 0.375, 0
  %uv = insertvalue %struct.Vec2f %uv0, float 0.625, 1
  %u0 = insertvalue %struct.Vec2f undef, float 0.3125, 0
  %u = insertvalue %struct.Vec2f %u0, float 0.6875, 1
  %lams = bitcast <4 x float> <float 430.0, float 520.0, float 610.0, float 680.0> to <4 x float>

  ; v4 BSDF::LocalToRender preserves the supplied derivative. Check
  ; a residual normal component and a short but nondegenerate tangent.
  %axis_z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %frame_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 4
  %res_du = call %struct.Vec3f @pbrt_vec3_make(float f0x40400000, float f0x40800000, float f0x3727C5AC)
  %res_prepared = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 1, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %axis_z, %struct.Vec3f %res_du, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %res_ok = icmp eq i32 %res_prepared, 1
  call void @c_check(i1 %res_ok)
  %res_fr = load %struct.Frame, ptr %frame_p, align 4
  %tiny_du = call %struct.Vec3f @pbrt_vec3_make(float f0x3300D959, float f0x332BCC77, float f0x00000000)
  %tiny_prepared = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 1, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %axis_z, %struct.Vec3f %tiny_du, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %tiny_ok = icmp eq i32 %tiny_prepared, 1
  call void @c_check(i1 %tiny_ok)
  %tiny_fr = load %struct.Frame, ptr %frame_p, align 4
  %res_xz = extractvalue %struct.Frame %res_fr, 0, 2
  %tiny_xy = extractvalue %struct.Frame %tiny_fr, 0, 1
  %tiny_yx = extractvalue %struct.Frame %tiny_fr, 1, 0
  call void @chk_f32_eq(float %res_xz, float f0x360637BD)
  call void @chk_f32_eq(float %tiny_xy, float f0x3F4CCCCD)
  call void @chk_f32_eq(float %tiny_yx, float f0xBF4CCCCD)

  ; #263: v4 floors rough axes but does not saturate alpha at one.
  ; Use the existing coated diffuse material, then restore its defaults.
  %alpha_u = getelementptr %struct.PbrtMaterial, ptr %m5p, i64 0, i32 7
  %alpha_v = getelementptr %struct.PbrtMaterial, ptr %m5p, i64 0, i32 8
  %alpha_remap = getelementptr %struct.PbrtMaterial, ptr %m5p, i64 0, i32 12
  %alpha_tr = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %root2 = call float @pbrt_tr_roughness_to_alpha(float 2.0)
  store float 2.0, ptr %alpha_u, align 4
  store float 0.25, ptr %alpha_v, align 4
  store i32 1, ptr %alpha_remap, align 4
  %alpha_ok0 = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 5, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %alpha_valid0 = icmp eq i32 %alpha_ok0, 1
  call void @c_check(i1 %alpha_valid0)
  %alpha_value0 = load %struct.TrowbridgeReitz, ptr %alpha_tr, align 4
  %alpha_x0 = extractvalue %struct.TrowbridgeReitz %alpha_value0, 0
  %alpha_y0 = extractvalue %struct.TrowbridgeReitz %alpha_value0, 1
  call void @chk_f32_eq(float %alpha_x0, float %root2)
  call void @chk_f32_eq(float %alpha_y0, float 0.5)
  store float 0.5, ptr %alpha_u, align 4
  store float 2.0, ptr %alpha_v, align 4
  store i32 0, ptr %alpha_remap, align 4
  %alpha_ok1 = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 5, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %alpha_valid1 = icmp eq i32 %alpha_ok1, 1
  call void @c_check(i1 %alpha_valid1)
  %alpha_value1 = load %struct.TrowbridgeReitz, ptr %alpha_tr, align 4
  %alpha_x1 = extractvalue %struct.TrowbridgeReitz %alpha_value1, 0
  %alpha_y1 = extractvalue %struct.TrowbridgeReitz %alpha_value1, 1
  call void @chk_f32_eq(float %alpha_x1, float 0.5)
  call void @chk_f32_eq(float %alpha_y1, float 2.0)
  store float 0.0, ptr %alpha_u, align 4
  store float 0.0, ptr %alpha_v, align 4
  store i32 0, ptr %alpha_remap, align 4
  %alpha_ok2 = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 5, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %alpha_valid2 = icmp eq i32 %alpha_ok2, 1
  call void @c_check(i1 %alpha_valid2)
  %alpha_value2 = load %struct.TrowbridgeReitz, ptr %alpha_tr, align 4
  %alpha_x2 = extractvalue %struct.TrowbridgeReitz %alpha_value2, 0
  %alpha_y2 = extractvalue %struct.TrowbridgeReitz %alpha_value2, 1
  call void @chk_f32_eq(float %alpha_x2, float 0.0)
  call void @chk_f32_eq(float %alpha_y2, float 0.0)
  store float 0.25, ptr %alpha_u, align 4
  store float 0.125, ptr %alpha_v, align 4
  store i32 1, ptr %alpha_remap, align 4

  call void @pbrt_material_bake(ptr %m5p, ptr null, i32 0)

  ; Test fallback for ThinDielectric (slot 8) returns 0
  %fb_r = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 8, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %fb_ok = icmp eq i32 %fb_r, 0
  call void @c_check(i1 %fb_ok)

  ; Loop over slots 0..7 with reg=0 and reg=1
  br label %mat_loop
mat_loop:
  %mi = phi i32 [ 0, %setup_kinds ], [ %mi1, %mat_next ]
  %reg = phi i32 [ 0, %setup_kinds ], [ %reg1, %mat_next ]
  %ok_p = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 %reg, ptr %prep)
  %is_p = icmp eq i32 %ok_p, 1
  call void @c_check(i1 %is_p)

  ; 1. f_and_pdf bit-exact
  %f_ref = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 0, i32 %reg, ptr %p_ref)
  %f_got = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %lams, i32 0, ptr %p_got)
  call void @chk_spec4_eq(<4 x float> %f_got, <4 x float> %f_ref)
  %pr0 = load float, ptr %p_ref, align 4
  %pg0 = load float, ptr %p_got, align 4
  %pdf_ref = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 %reg)
  %pdf_got = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %lams)
  %pr_def = fcmp olt float %pr0, 0.0
  %pr_exp = select i1 %pr_def, float %pdf_ref, float %pr0
  call void @chk_f32_eq(float %pg0, float %pr_exp)
  call void @chk_f32_eq(float %pdf_got, float %pdf_ref)
  %cd_or_cc = sub i32 %mi, 5
  %layer = icmp ult i32 %cd_or_cc, 2
  %same_pdf = fcmp oeq float %pr0, %pdf_ref
  %consistent = select i1 %layer, i1 %same_pdf, i1 true
  call void @c_check(i1 %consistent)

  ; Path switches direction after direct lighting. A different
  ; outgoing direction makes stale local coordinates observable. Compare
  ; both the sample and the MIS PDF to an unprepared evaluation.
  %next_wo = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  br label %sample_check

change_wo:
  call void @pbrt_bsdf_prepared_set_wo(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %next_wo)
  %next_pdf_ref = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %next_wo, %struct.Vec3f %wi, <4 x float> %lams, i32 %reg)
  %next_pdf_got = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %lams)
  call void @chk_f32_eq(float %next_pdf_got, float %next_pdf_ref)
  br label %sample_check

sample_check:
  %sample_wo = phi %struct.Vec3f [ %wo, %mat_loop ], [ %next_wo, %change_wo ]
  %changed = phi i1 [ false, %mat_loop ], [ true, %change_wo ]
  %bs_ref = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %sample_wo, float 0.375, %struct.Vec2f %u, <4 x float> %lams, i32 0, i32 %reg)
  %bs_got = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %dpdu, float 0.375, %struct.Vec2f %u, <4 x float> %lams, i32 0)
  %sf_r = extractvalue %struct.BSDFSample %bs_ref, 0
  %sw_r = extractvalue %struct.BSDFSample %bs_ref, 1
  %sp_r = extractvalue %struct.BSDFSample %bs_ref, 2
  %sl_r = extractvalue %struct.BSDFSample %bs_ref, 3
  %se_r = extractvalue %struct.BSDFSample %bs_ref, 4
  %sf_g = extractvalue %struct.BSDFSample %bs_got, 0
  %sw_g = extractvalue %struct.BSDFSample %bs_got, 1
  %sp_g = extractvalue %struct.BSDFSample %bs_got, 2
  %sl_g = extractvalue %struct.BSDFSample %bs_got, 3
  %se_g = extractvalue %struct.BSDFSample %bs_got, 4
  call void @chk_spec4_eq(<4 x float> %sf_g, <4 x float> %sf_r)
  call void @chk_vec3_eq(%struct.Vec3f %sw_g, %struct.Vec3f %sw_r)
  call void @chk_f32_eq(float %sp_g, float %sp_r)
  %sl_eq = icmp eq i32 %sl_g, %sl_r
  call void @c_check(i1 %sl_eq)
  call void @chk_f32_eq(float %se_g, float %se_r)
  br i1 %changed, label %mat_next, label %change_wo

mat_next:
  %reg_was0 = icmp eq i32 %reg, 0
  %reg1 = select i1 %reg_was0, i32 1, i32 0
  %mi_inc = add nuw nsw i32 %mi, 1
  %mi1 = select i1 %reg_was0, i32 %mi, i32 %mi_inc
  %more_m = icmp slt i32 %mi1, 8
  br i1 %more_m, label %mat_loop, label %done

done:
  call void @c_end()
  ret void
}

; Test 15: Exact Full-Importance LightBVH (PMF sum == 1.0, surface normal, directional cone, twoSided, spot, 1-leaf cull)
; Check the conditional draw inside the chosen interval or alias branch.
define internal void @check_remap(ptr %ls, float %u, float %want, float %prob) nounwind {
entry:
  %a = alloca float, align 4
  %b = alloca float, align 4
  %r = call { i32, float } @pbrt_light_sampler_sample_remapped(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %u, ptr %a)
  %id = extractvalue { i32, float } %r, 0
  %frac = extractvalue { i32, float } %r, 1
  %id2 = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, float %u, ptr %b)
  %eq = icmp eq i32 %id, %id2
  %ok = icmp sge i32 %id, 0
  call void @c_check(i1 %eq)
  call void @c_check(i1 %ok)
  %pmf = load float, ptr %a, align 4
  %pmf2 = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, i32 %id)
  call void @check_abs_error(float %pmf, float %prob, float f0x34800000)
  call void @check_abs_error(float %pmf2, float %pmf, float f0x34800000)
  call void @check_abs_error(float %frac, float %want, float f0x34800000)
  ret void
}

define internal void @test_lightbvh_full_importance() nounwind {
entry:
  %ls_a = alloca %struct.PbrtLightSampler, align 8
  %ls_b = alloca %struct.PbrtLightSampler, align 8
  %ls_c = alloca %struct.PbrtLightSampler, align 8
  %pmf_out = alloca float, align 4
  %meshes = alloca [3 x %struct.PbrtTriMesh], align 8
  %p_m0 = alloca [9 x float], align 4
  %p_m1 = alloca [9 x float], align 4
  %p_m2 = alloca [9 x float], align 4
  %tri_idx = alloca [3 x i32], align 4
  call void @c_begin(ptr @n_c15)

  %bmin = call %struct.Vec3f @pbrt_vec3_make(float -20.0, float -20.0, float -20.0)
  %bmax = call %struct.Vec3f @pbrt_vec3_make(float 20.0, float 20.0, float 20.0)
  %wb0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bmin, 0
  %wb = insertvalue %struct.Bounds3f %wb0, %struct.Vec3f %bmax, 1
  %white = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %origin = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %ny = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %nx = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %neg_nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)

  ; --- Part A: Receiving surface normal sensitivity (2 equal point lights at (0,10,0) and (10,0,0)) ---
  %la_szp = getelementptr %struct.PbrtLight, ptr null, i64 2
  %la_sz = ptrtoint ptr %la_szp to i64
  %la = call ptr @lml_alloc_zero(i64 %la_sz)
  %la_ok = icmp ne ptr %la, null
  call void @c_check(i1 %la_ok)
  br i1 %la_ok, label %part_a, label %done

part_a:
  %la0 = getelementptr %struct.PbrtLight, ptr %la, i64 0
  %la1 = getelementptr %struct.PbrtLight, ptr %la, i64 1
  %la0_f0 = getelementptr %struct.PbrtLight, ptr %la0, i64 0, i32 0
  %la0_f2 = getelementptr %struct.PbrtLight, ptr %la0, i64 0, i32 2
  %la0_f3 = getelementptr %struct.PbrtLight, ptr %la0, i64 0, i32 3
  %la0_f4 = getelementptr %struct.PbrtLight, ptr %la0, i64 0, i32 4
  store i32 0, ptr %la0_f0, align 4
  store %struct.Vec3f %white, ptr %la0_f2, align 4
  store float 1.0, ptr %la0_f3, align 4
  %pos_a0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 10.0, float 0.0)
  store %struct.Vec3f %pos_a0, ptr %la0_f4, align 4
  call void @pbrt_light_preprocess(ptr %la0, ptr null, %struct.Bounds3f %wb)

  %la1_f0 = getelementptr %struct.PbrtLight, ptr %la1, i64 0, i32 0
  %la1_f2 = getelementptr %struct.PbrtLight, ptr %la1, i64 0, i32 2
  %la1_f3 = getelementptr %struct.PbrtLight, ptr %la1, i64 0, i32 3
  %la1_f4 = getelementptr %struct.PbrtLight, ptr %la1, i64 0, i32 4
  store i32 0, ptr %la1_f0, align 4
  store %struct.Vec3f %white, ptr %la1_f2, align 4
  store float 1.0, ptr %la1_f3, align 4
  %pos_a1 = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float 0.0, float 0.0)
  store %struct.Vec3f %pos_a1, ptr %la1_f4, align 4
  call void @pbrt_light_preprocess(ptr %la1, ptr null, %struct.Bounds3f %wb)

  call void @pbrt_light_sampler_init(ptr %ls_a, i32 2, ptr %la, i32 2, ptr null)
  call void @check_remap(ptr %ls_a, float 0.125, float 0.25, float 0.5)
  call void @check_remap(ptr %ls_a, float 0.875, float 0.75, float 0.5)
  ; Media (n=0): both equal => 0.5 / 0.5
  %am0 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 0)
  %am1 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 1)
  %dam0 = fsub float %am0, 0.5
  %adam0 = call float @llvm.fabs.f32(float %dam0)
  %ok_am0 = fcmp olt float %adam0, f0x38D1B717
  %dam1 = fsub float %am1, 0.5
  %adam1 = call float @llvm.fabs.f32(float %dam1)
  %ok_am1 = fcmp olt float %adam1, f0x38D1B717
  call void @c_check(i1 %ok_am0)
  call void @c_check(i1 %ok_am1)
  ; Surface n=(0,1,0): light 0 directly overhead => 1.0, light 1 at horizon => 0.0
  %ay0 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %ny, i32 0)
  %ay1 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %ny, i32 1)
  %day0 = fsub float %ay0, 1.0
  %aday0 = call float @llvm.fabs.f32(float %day0)
  %ok_ay0 = fcmp olt float %aday0, f0x38D1B717
  %ok_ay1 = fcmp oeq float %ay1, 0.0
  call void @c_check(i1 %ok_ay0)
  call void @c_check(i1 %ok_ay1)
  ; Surface n=(1,0,0): light 0 at horizon => 0.0, light 1 directly overhead => 1.0
  %ax0 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %nx, i32 0)
  %ax1 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %nx, i32 1)
  %ok_ax0 = fcmp oeq float %ax0, 0.0
  %dax1 = fsub float %ax1, 1.0
  %adax1 = call float @llvm.fabs.f32(float %dax1)
  %ok_ax1 = fcmp olt float %adax1, f0x38D1B717
  call void @c_check(i1 %ok_ax0)
  call void @c_check(i1 %ok_ax1)
  call void @pbrt_light_sampler_free(ptr %ls_a)
  call void @pbrt_light_sampler_init(ptr %ls_a, i32 0, ptr %la, i32 2, ptr null)
  call void @check_remap(ptr %ls_a, float 0.125, float 0.25, float 0.5)
  call void @check_remap(ptr %ls_a, float 0.5, float 0.0, float 0.5)
  call void @pbrt_light_sampler_free(ptr %ls_a)
  store float 1.0, ptr %la0_f3, align 4
  store float 3.0, ptr %la1_f3, align 4
  call void @pbrt_light_sampler_init(ptr %ls_a, i32 1, ptr %la, i32 2, ptr null)
  ; For two white RGB point lights with scales 1:3 the CPU's FP32
  ; power packet includes 830 nm. PMF(0) rounds one ulp ABOVE .25.
  ; Test both sides of the measured boundary, not an idealized ratio.
  %edge = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 0)
  %edge_ok = fcmp oeq float %edge, f0x3E800001
  call void @c_check(i1 %edge_ok)
  call void @check_remap(ptr %ls_a, float 0.125, float f0x3EFFFFFE, float %edge)
  call void @check_remap(ptr %ls_a, float 0.25, float f0x3F7FFFFE, float %edge)
  call void @check_remap(ptr %ls_a, float %edge, float 0.0, float 0.75)
  ; v4 AliasTable: u=.375 takes the alias in bin 0. The same outcome
  ; can also be drawn directly from bin 1, with a different local fraction.
  call void @check_remap(ptr %ls_a, float 0.375, float 0.5, float 0.75)
  call void @check_remap(ptr %ls_a, float 0.8125, float 0.625, float 0.75)
  call void @pbrt_light_sampler_free(ptr %ls_a)
  ; An FP32 cumulative distribution rounds the first upper edge to 1.
  ; Bin 1 must still be reachable and retain the exact inverse PMF.
  store float 67108864.0, ptr %la0_f3, align 4
  store float 1.0, ptr %la1_f3, align 4
  call void @pbrt_light_sampler_init(ptr %ls_a, i32 1, ptr %la, i32 2, ptr null)
  %dim_id = call i32 @pbrt_light_sampler_sample(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, float 0.5, ptr %pmf_out)
  %sample_p = load float, ptr %pmf_out, align 4
  %inverse_p = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 1)
  %dim_ok = icmp eq i32 %dim_id, 1
  %tiny = fcmp oeq float %sample_p, f0x32800000
  %equal = fcmp oeq float %sample_p, %inverse_p
  call void @c_check(i1 %dim_ok)
  call void @c_check(i1 %tiny)
  call void @c_check(i1 %equal)
  call void @pbrt_light_sampler_free(ptr %ls_a)
  ; A tiny light has full support beside a black light. The legacy
  ; luminance proxies in field 15 still contain the same prior value.
  store float 0.0, ptr %la0_f3, align 4
  store float f0x2B800000, ptr %la1_f3, align 4
  call void @pbrt_light_sampler_init(ptr %ls_a, i32 1, ptr %la, i32 2, ptr null)
  %dark_p = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 0)
  %tiny_p = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 1)
  %dark_ok = fcmp oeq float %dark_p, 0.0
  %tiny_ok = fcmp oeq float %tiny_p, 1.0
  call void @c_check(i1 %dark_ok)
  call void @c_check(i1 %tiny_ok)
  call void @pbrt_light_sampler_free(ptr %ls_a)
  store float 0.0, ptr %la1_f3, align 4
  call void @pbrt_light_sampler_init(ptr %ls_a, i32 1, ptr %la, i32 2, ptr null)
  call void @check_remap(ptr %ls_a, float 0.375, float 0.75, float 0.5)
  call void @pbrt_light_sampler_free(ptr %ls_a)
  call void @lml_free(ptr %la)

  ; --- Part B: Heterogeneous 6-light scene (one-sided +z, one-sided -z, two-sided, spot +z, point, infinite) ---
  %ti0 = getelementptr [3 x i32], ptr %tri_idx, i64 0, i64 0
  %ti1 = getelementptr [3 x i32], ptr %tri_idx, i64 0, i64 1
  %ti2 = getelementptr [3 x i32], ptr %tri_idx, i64 0, i64 2
  store i32 0, ptr %ti0, align 4
  store i32 1, ptr %ti1, align 4
  store i32 2, ptr %ti2, align 4

  ; Mesh 0: (-2.5,-0.5,0), (-1.5,-0.5,0), (-2.0,0.5,0) => normal = (0,0,+1)
  store [9 x float] [float -2.5, float -0.5, float 0.0, float -1.5, float -0.5, float 0.0, float -2.0, float 0.5, float 0.0], ptr %p_m0, align 4
  ; Mesh 1: (1.5,-0.5,0), (2.0,0.5,0), (2.5,-0.5,0) => normal = (0,0,-1)
  store [9 x float] [float 1.5, float -0.5, float 0.0, float 2.0, float 0.5, float 0.0, float 2.5, float -0.5, float 0.0], ptr %p_m1, align 4
  ; Mesh 2: (-0.5,-0.5,0), (0.5,-0.5,0), (0.0,0.5,0) => normal = (0,0,+1), two-sided
  store [9 x float] [float -0.5, float -0.5, float 0.0, float 0.5, float -0.5, float 0.0, float 0.0, float 0.5, float 0.0], ptr %p_m2, align 4

  %mszp = getelementptr %struct.PbrtTriMesh, ptr null, i64 3
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %meshes, i8 0, i64 %msz, i1 false)
  %m0 = getelementptr [3 x %struct.PbrtTriMesh], ptr %meshes, i64 0, i64 0
  %m1 = getelementptr [3 x %struct.PbrtTriMesh], ptr %meshes, i64 0, i64 1
  %m2 = getelementptr [3 x %struct.PbrtTriMesh], ptr %meshes, i64 0, i64 2
  store i32 3, ptr %m0, align 4
  %m0_nt = getelementptr %struct.PbrtTriMesh, ptr %m0, i64 0, i32 1
  %m0_P = getelementptr %struct.PbrtTriMesh, ptr %m0, i64 0, i32 2
  %m0_I = getelementptr %struct.PbrtTriMesh, ptr %m0, i64 0, i32 5
  store i32 1, ptr %m0_nt, align 4
  store ptr %p_m0, ptr %m0_P, align 8
  store ptr %tri_idx, ptr %m0_I, align 8
  store i32 3, ptr %m1, align 4
  %m1_nt = getelementptr %struct.PbrtTriMesh, ptr %m1, i64 0, i32 1
  %m1_P = getelementptr %struct.PbrtTriMesh, ptr %m1, i64 0, i32 2
  %m1_I = getelementptr %struct.PbrtTriMesh, ptr %m1, i64 0, i32 5
  store i32 1, ptr %m1_nt, align 4
  store ptr %p_m1, ptr %m1_P, align 8
  store ptr %tri_idx, ptr %m1_I, align 8
  store i32 3, ptr %m2, align 4
  %m2_nt = getelementptr %struct.PbrtTriMesh, ptr %m2, i64 0, i32 1
  %m2_P = getelementptr %struct.PbrtTriMesh, ptr %m2, i64 0, i32 2
  %m2_I = getelementptr %struct.PbrtTriMesh, ptr %m2, i64 0, i32 5
  store i32 1, ptr %m2_nt, align 4
  store ptr %p_m2, ptr %m2_P, align 8
  store ptr %tri_idx, ptr %m2_I, align 8

  %lb_szp = getelementptr %struct.PbrtLight, ptr null, i64 6
  %lb_sz = ptrtoint ptr %lb_szp to i64
  %lb = call ptr @lml_alloc_zero(i64 %lb_sz)
  %lb_ok = icmp ne ptr %lb, null
  call void @c_check(i1 %lb_ok)
  br i1 %lb_ok, label %part_b, label %done

part_b:
  ; Light 0: DiffuseArea on Mesh 0 (+z, one-sided)
  %l0 = getelementptr %struct.PbrtLight, ptr %lb, i64 0
  store i32 3, ptr %l0, align 4
  %l0_f2 = getelementptr %struct.PbrtLight, ptr %l0, i64 0, i32 2
  %l0_f3 = getelementptr %struct.PbrtLight, ptr %l0, i64 0, i32 3
  %l0_f8 = getelementptr %struct.PbrtLight, ptr %l0, i64 0, i32 8
  %l0_f9 = getelementptr %struct.PbrtLight, ptr %l0, i64 0, i32 9
  store %struct.Vec3f %white, ptr %l0_f2, align 4
  store float 1.0, ptr %l0_f3, align 4
  store i32 0, ptr %l0_f8, align 4
  store i32 0, ptr %l0_f9, align 4

  ; Light 1: DiffuseArea on Mesh 1 (-z, one-sided)
  %l1 = getelementptr %struct.PbrtLight, ptr %lb, i64 1
  %l1_f2 = getelementptr %struct.PbrtLight, ptr %l1, i64 0, i32 2
  %l1_f3 = getelementptr %struct.PbrtLight, ptr %l1, i64 0, i32 3
  %l1_f8 = getelementptr %struct.PbrtLight, ptr %l1, i64 0, i32 8
  %l1_f9 = getelementptr %struct.PbrtLight, ptr %l1, i64 0, i32 9
  store i32 3, ptr %l1, align 4
  store %struct.Vec3f %white, ptr %l1_f2, align 4
  store float 1.0, ptr %l1_f3, align 4
  store i32 1, ptr %l1_f8, align 4
  store i32 0, ptr %l1_f9, align 4

  ; Light 2: DiffuseArea on Mesh 2 (+z, two-sided)
  %l2 = getelementptr %struct.PbrtLight, ptr %lb, i64 2
  %l2_f2 = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 2
  %l2_f3 = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 3
  %l2_f8 = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 8
  %l2_f9 = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 9
  store i32 3, ptr %l2, align 4
  store %struct.Vec3f %white, ptr %l2_f2, align 4
  store float 1.0, ptr %l2_f3, align 4
  store i32 2, ptr %l2_f8, align 4
  store i32 1, ptr %l2_f9, align 4

  ; Light 3: SpotLight at origin pointing +z (cosTotal=0.75, cosFalloff=0.875)
  %l3 = getelementptr %struct.PbrtLight, ptr %lb, i64 3
  %l3_f2 = getelementptr %struct.PbrtLight, ptr %l3, i64 0, i32 2
  %l3_f3 = getelementptr %struct.PbrtLight, ptr %l3, i64 0, i32 3
  %l3_f4 = getelementptr %struct.PbrtLight, ptr %l3, i64 0, i32 4
  %l3_f5 = getelementptr %struct.PbrtLight, ptr %l3, i64 0, i32 5
  %l3_f6 = getelementptr %struct.PbrtLight, ptr %l3, i64 0, i32 6
  %l3_f7 = getelementptr %struct.PbrtLight, ptr %l3, i64 0, i32 7
  store i32 1, ptr %l3, align 4
  store %struct.Vec3f %white, ptr %l3_f2, align 4
  store float 1.0, ptr %l3_f3, align 4
  store %struct.Vec3f %origin, ptr %l3_f4, align 4
  store %struct.Vec3f %nz, ptr %l3_f5, align 4
  store float 0.75, ptr %l3_f6, align 4
  store float 0.875, ptr %l3_f7, align 4

  ; Light 4: PointLight at (0, 5, 0)
  %l4 = getelementptr %struct.PbrtLight, ptr %lb, i64 4
  %l4_f2 = getelementptr %struct.PbrtLight, ptr %l4, i64 0, i32 2
  %l4_f3 = getelementptr %struct.PbrtLight, ptr %l4, i64 0, i32 3
  %l4_f4 = getelementptr %struct.PbrtLight, ptr %l4, i64 0, i32 4
  store i32 0, ptr %l4, align 4
  store %struct.Vec3f %white, ptr %l4_f2, align 4
  store float 1.0, ptr %l4_f3, align 4
  %pos_l4 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 5.0, float 0.0)
  store %struct.Vec3f %pos_l4, ptr %l4_f4, align 4

  ; Light 5: UniformInfinite
  %l5 = getelementptr %struct.PbrtLight, ptr %lb, i64 5
  %l5_f2 = getelementptr %struct.PbrtLight, ptr %l5, i64 0, i32 2
  %l5_f3 = getelementptr %struct.PbrtLight, ptr %l5, i64 0, i32 3
  store i32 4, ptr %l5, align 4
  store %struct.Vec3f %white, ptr %l5_f2, align 4
  store float 1.0, ptr %l5_f3, align 4

  br label %prep_b
prep_b:
  %pi = phi i32 [ 0, %part_b ], [ %pi1, %prep_b ]
  %pi64 = sext i32 %pi to i64
  %plp = getelementptr %struct.PbrtLight, ptr %lb, i64 %pi64
  call void @pbrt_light_preprocess(ptr %plp, ptr %meshes, %struct.Bounds3f %wb)
  %pi1 = add i32 %pi, 1
  %pmore = icmp slt i32 %pi1, 6
  br i1 %pmore, label %prep_b, label %run_b

run_b:
  call void @pbrt_light_sampler_init(ptr %ls_b, i32 2, ptr %lb, i32 6, ptr %meshes)
  %p_front = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 10.0)
  %p_back = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -10.0)

  ; Query 1: Front surface point (0,0,10), n=(0,0,-1) facing z=0 lights
  %qf0 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, i32 0)
  %qf1 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, i32 1)
  %qf2 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, i32 2)
  %qf3 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, i32 3)
  %qf4 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, i32 4)
  %qf5 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, i32 5)
  %ok_qf0 = fcmp ogt float %qf0, 0.0
  %ok_qf1 = fcmp oeq float %qf1, 0.0 ; back-facing one-sided area light MUST be culled!
  %ok_qf2 = fcmp ogt float %qf2, 0.0 ; two-sided visible
  %ok_qf3 = fcmp ogt float %qf3, 0.0 ; spotlight pointing +z visible on axis
  %ok_qf4 = fcmp ogt float %qf4, 0.0 ; point light visible
  %dqf5 = fsub float %qf5, 0.5
  %adqf5 = call float @llvm.fabs.f32(float %dqf5)
  %ok_qf5 = fcmp olt float %adqf5, f0x38D1B717
  %sf01 = fadd float %qf0, %qf1
  %sf23 = fadd float %qf2, %qf3
  %sf45 = fadd float %qf4, %qf5
  %sf03 = fadd float %sf01, %sf23
  %sf_tot = fadd float %sf03, %sf45
  %dsf = fsub float %sf_tot, 1.0
  %adsf = call float @llvm.fabs.f32(float %dsf)
  %ok_sf = fcmp olt float %adsf, f0x38D1B717
  call void @c_check(i1 %ok_qf0)
  call void @c_check(i1 %ok_qf1)
  call void @c_check(i1 %ok_qf2)
  call void @c_check(i1 %ok_qf3)
  call void @c_check(i1 %ok_qf4)
  call void @c_check(i1 %ok_qf5)
  call void @c_check(i1 %ok_sf)

  ; Query 1b: Surface at (0,0,10) with n=(1,0,0) (grazing to yz-plane): zero-radius spot(3) & point(4) on x=0 culled,
  ; while finite-radius mesh 2 spanning x in [-0.5,0.5] stays > 0 via BoundSubtendedDirections, and mesh 0 at x=-2 stays > 0!
  %qa0 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %nx, i32 0)
  %qa2 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %nx, i32 2)
  %qa3 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %nx, i32 3)
  %qa4 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %nx, i32 4)
  %ok_qa0 = fcmp ogt float %qa0, 0.0
  %ok_qa2 = fcmp ogt float %qa2, 0.0
  %ok_qa3 = fcmp oeq float %qa3, 0.0
  %ok_qa4 = fcmp oeq float %qa4, 0.0
  call void @c_check(i1 %ok_qa0)
  call void @c_check(i1 %ok_qa2)
  call void @c_check(i1 %ok_qa3)
  call void @c_check(i1 %ok_qa4)

  ; Query 2: Back media point (0,0,-10), n=(0,0,0)
  %qb0 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 0)
  %qb1 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 1)
  %qb2 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 2)
  %qb3 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 3)
  %qb4 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 4)
  %qb5 = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 5)
  %ok_qb0 = fcmp oeq float %qb0, 0.0 ; +z emitter behind => culled!
  %ok_qb1 = fcmp ogt float %qb1, 0.0 ; -z emitter visible!
  %ok_qb2 = fcmp ogt float %qb2, 0.0 ; two-sided visible!
  %ok_qb3 = fcmp oeq float %qb3, 0.0 ; +z spotlight behind => culled!
  %ok_qb4 = fcmp ogt float %qb4, 0.0 ; point light visible!
  %sb01 = fadd float %qb0, %qb1
  %sb23 = fadd float %qb2, %qb3
  %sb45 = fadd float %qb4, %qb5
  %sb03 = fadd float %sb01, %sb23
  %sb_tot = fadd float %sb03, %sb45
  %dsb = fsub float %sb_tot, 1.0
  %adsb = call float @llvm.fabs.f32(float %dsb)
  %ok_sb = fcmp olt float %adsb, f0x38D1B717
  call void @c_check(i1 %ok_qb0)
  call void @c_check(i1 %ok_qb1)
  call void @c_check(i1 %ok_qb2)
  call void @c_check(i1 %ok_qb3)
  call void @c_check(i1 %ok_qb4)
  call void @c_check(i1 %ok_sb)

  ; Sample/PMF exact consistency across 16 stratified u values for both surface & media queries
  br label %samp_chk
samp_chk:
  %sk = phi i32 [ 0, %run_b ], [ %sk1, %samp_chk ]
  %skf = sitofp i32 %sk to float
  %su0 = fadd float %skf, 0.5
  %su = fmul float %su0, 0.0625
  %id_f = call i32 @pbrt_light_sampler_sample(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, float %su, ptr %pmf_out)
  %sp_f = load float, ptr %pmf_out, align 4
  %pf_ref = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_front, %struct.Vec3f %neg_nz, i32 %id_f)
  %df_sp = fsub float %sp_f, %pf_ref
  %adf_sp = call float @llvm.fabs.f32(float %df_sp)
  %ok_sp_f0 = icmp sge i32 %id_f, 0
  %ok_sp_f1 = fcmp olt float %adf_sp, f0x38D1B717
  %ok_sp_f = and i1 %ok_sp_f0, %ok_sp_f1
  call void @c_check(i1 %ok_sp_f)
  %id_b = call i32 @pbrt_light_sampler_sample(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, float %su, ptr %pmf_out)
  %sp_b = load float, ptr %pmf_out, align 4
  %pb_ref = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 %id_b)
  %db_sp = fsub float %sp_b, %pb_ref
  %adb_sp = call float @llvm.fabs.f32(float %db_sp)
  %ok_sp_b0 = icmp sge i32 %id_b, 0
  %ok_sp_b1 = fcmp olt float %adb_sp, f0x38D1B717
  %ok_sp_b = and i1 %ok_sp_b0, %ok_sp_b1
  call void @c_check(i1 %ok_sp_b)
  %sk1 = add i32 %sk, 1
  %smore = icmp slt i32 %sk1, 16
  br i1 %smore, label %samp_chk, label %part_c

part_c:
  ; Single-leaf BVH zero-importance culling (1 one-sided +z DiffuseAreaLight)
  call void @pbrt_light_sampler_init(ptr %ls_c, i32 2, ptr %lb, i32 1, ptr %meshes)
  %c_id_f = call i32 @pbrt_light_sampler_sample(ptr %ls_c, %struct.Vec3f %p_front, %struct.Vec3f zeroinitializer, float 0.5, ptr %pmf_out)
  %c_pmf_f = load float, ptr %pmf_out, align 4
  %c_p_f = call float @pbrt_light_sampler_pmf(ptr %ls_c, %struct.Vec3f %p_front, %struct.Vec3f zeroinitializer, i32 0)
  %ok_cf0 = icmp eq i32 %c_id_f, 0
  %ok_cf1 = fcmp oeq float %c_pmf_f, 1.0
  %ok_cf2 = fcmp oeq float %c_p_f, 1.0
  call void @c_check(i1 %ok_cf0)
  call void @c_check(i1 %ok_cf1)
  call void @c_check(i1 %ok_cf2)
  %c_id_b = call i32 @pbrt_light_sampler_sample(ptr %ls_c, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, float 0.5, ptr %pmf_out)
  %c_pmf_b = load float, ptr %pmf_out, align 4
  %c_p_b = call float @pbrt_light_sampler_pmf(ptr %ls_c, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 0)
  %ok_cb0 = icmp eq i32 %c_id_b, -1
  %ok_cb1 = fcmp oeq float %c_pmf_b, 0.0
  %ok_cb2 = fcmp oeq float %c_p_b, 0.0
  call void @c_check(i1 %ok_cb0)
  call void @c_check(i1 %ok_cb1)
  call void @c_check(i1 %ok_cb2)
  call void @pbrt_light_sampler_free(ptr %ls_c)
  call void @pbrt_light_sampler_free(ptr %ls_b)
  br label %free_b
free_b:
  %fi = phi i32 [ 0, %part_c ], [ %fi1, %free_b ]
  %fi64 = sext i32 %fi to i64
  %flp = getelementptr %struct.PbrtLight, ptr %lb, i64 %fi64
  call void @pbrt_light_free(ptr %flp)
  %fi1 = add i32 %fi, 1
  %fmore = icmp slt i32 %fi1, 6
  br i1 %fmore, label %free_b, label %free_b_arr
free_b_arr:
  call void @lml_free(ptr %lb)
  br label %done

done:
  call void @c_end()
  ret void
}

@n_c16 = internal constant [26 x i8] c"coating_diel_cond_parity\00\00"

define internal void @chk_f32_bits(float %got, float %want) nounwind {
entry:
  %gb = bitcast float %got to i32
  %wb = bitcast float %want to i32
  %eq = icmp eq i32 %gb, %wb
  call void @c_check(i1 %eq)
  ret void
}

define internal void @test_coating_dielectric_conductor_parity() nounwind {
entry:
  %mats = alloca [3 x %struct.PbrtMaterial], align 16
  %prep = alloca %struct.PbrtPreparedBSDF, align 16
  %p_fp = alloca float, align 4
  %p_cfp = alloca float, align 4
  call void @c_begin(ptr @n_c16)
  %mszp = getelementptr [3 x %struct.PbrtMaterial], ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 %msz, i1 false)

  ; slot 0: CoatedDiffuse (kind=4, ru=rv=0.16, eta=1.5, th=0.6, R=0.5, alb=0.8, g=0, n=1, d=10, remap=1)
  %m0 = getelementptr [3 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 0
  %m0_k = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 0
  %m0_t0 = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 1
  %m0_t1 = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 2
  %m0_t2 = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 3
  %m0_r0 = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 4
  %m0_r2 = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 6
  %m0_ru = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 7
  %m0_rv = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 8
  %m0_et = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 9
  %m0_th = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 10
  %m0_rm = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 12
  %m0_ns = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 20
  %m0_md = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 21
  store i32 4, ptr %m0_k, align 4
  store i32 -1, ptr %m0_t0, align 4
  store i32 -1, ptr %m0_t1, align 4
  store i32 -1, ptr %m0_t2, align 4
  %v05 = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %v08 = call %struct.Vec3f @pbrt_vec3_make(float f0x3F4CCCCD, float f0x3F4CCCCD, float f0x3F4CCCCD)
  store %struct.Vec3f %v05, ptr %m0_r0, align 4
  store %struct.Vec3f %v08, ptr %m0_r2, align 4
  store float f0x3E23D70A, ptr %m0_ru, align 4
  store float f0x3E23D70A, ptr %m0_rv, align 4
  store float 1.5, ptr %m0_et, align 4
  store float f0x3F19999A, ptr %m0_th, align 4
  store i32 1, ptr %m0_rm, align 4
  store i32 1, ptr %m0_ns, align 4
  store i32 10, ptr %m0_md, align 4
  call void @pbrt_material_bake(ptr %m0, ptr null, i32 0)

  ; slot 1: Dielectric (kind=2, ru=rv=0.1, eta=1.5, remap=0)
  %m1 = getelementptr [3 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1
  %m1_k = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 0
  %m1_t0 = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 1
  %m1_t1 = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 2
  %m1_t2 = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 3
  %m1_ru = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 7
  %m1_rv = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 8
  %m1_et = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 9
  store i32 2, ptr %m1_k, align 4
  store i32 -1, ptr %m1_t0, align 4
  store i32 -1, ptr %m1_t1, align 4
  store i32 -1, ptr %m1_t2, align 4
  store float f0x3DCCCCCD, ptr %m1_ru, align 4
  store float f0x3DCCCCCD, ptr %m1_rv, align 4
  store float 1.5, ptr %m1_et, align 4
  call void @pbrt_material_bake(ptr %m1, ptr null, i32 0)

  ; slot 2: Conductor (kind=1, ru=rv=0.004, eta=1, k=1, remap=0)
  %m2 = getelementptr [3 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 2
  %m2_k = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 0
  %m2_t0 = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 1
  %m2_t1 = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 2
  %m2_t2 = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 3
  %m2_r0 = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 4
  %m2_r1 = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 5
  %m2_ru = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 7
  %m2_rv = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 8
  store i32 1, ptr %m2_k, align 4
  store i32 -1, ptr %m2_t0, align 4
  store i32 -1, ptr %m2_t1, align 4
  store i32 -1, ptr %m2_t2, align 4
  %v10 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  store %struct.Vec3f %v10, ptr %m2_r0, align 4
  store %struct.Vec3f %v10, ptr %m2_r1, align 4
  store float f0x3B83126F, ptr %m2_ru, align 4
  store float f0x3B83126F, ptr %m2_rv, align 4
  call void @pbrt_material_bake(ptr %m2, ptr null, i32 0)

  ; 1. CoatedDiffuse f / PDF / prepared
  %ns = call %struct.Vec3f @pbrt_vec3_make(float f0x3F3E3CE9, float f0xBECA1018, float f0xBF0A5740)
  %dpdu = call %struct.Vec3f @pbrt_vec3_make(float f0x3FFDEB70, float f0x406F0F5E, float 0.0)
  %wo = call %struct.Vec3f @pbrt_vec3_make(float f0x3F206AD1, float f0xBE5DE59D, float f0xBF3FA330)
  %wi = call %struct.Vec3f @pbrt_vec3_make(float f0x3F2E692B, float f0x3D06CBA9, float f0xBF3B349A)
  %lams = bitcast <4 x float> <float 550.0, float 550.0, float 550.0, float 550.0> to <4 x float>
  %f_cd = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 0, i32 0, ptr %p_fp)
  %f_cd0 = extractelement <4 x float> %f_cd, i32 0
  %p_cd0 = load float, ptr %p_fp, align 4
  call void @chk_f32_bits(float %f_cd0, float f0x3D4BCAA7)
  call void @chk_f32_bits(float %p_cd0, float f0x3EDFB099)
  %p_cd_only = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 0)
  call void @chk_f32_bits(float %p_cd_only, float f0x3EDFB099)
  %pok = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %pok_b = icmp eq i32 %pok, 1
  call void @c_check(i1 %pok_b)
  %fp_pr = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %lams, i32 0, ptr %p_fp)
  %fp_pr0 = extractelement <4 x float> %fp_pr, i32 0
  %pp_pr0 = load float, ptr %p_fp, align 4
  call void @chk_f32_bits(float %fp_pr0, float f0x3D4BCAA7)
  call void @chk_f32_bits(float %pp_pr0, float f0x3EDFB099)
  %po_pr = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %lams)
  call void @chk_f32_bits(float %po_pr, float f0x3EDFB099)

  %id_n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %id_t = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)

  ; v4, one oblique coated diffuse direction. Single-lobe Fresnel weighting
  ; changes the PDF here. Transport mode also changes the roulette decision.
  %coat_w = call %struct.Vec3f @pbrt_vec3_make(float f0x3EB851EC, float f0xBF4CCCCD, float f0x3EF5C28F)
  %coat_fr = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %coat_w, %struct.Vec3f %coat_w, <4 x float> %lams, i32 0, i32 0, ptr %p_fp)
  %coat_rad = extractelement <4 x float> %coat_fr, i32 0
  %coat_pdf = load float, ptr %p_fp, align 4
  %coat_ready = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %coat_w, <4 x float> %lams, i32 0, ptr %prep)
  %coat_valid = icmp eq i32 %coat_ready, 1
  call void @c_check(i1 %coat_valid)
  %coat_fi = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %id_n, %struct.Vec3f %coat_w, <4 x float> %lams, i32 1, ptr %p_fp)
  %coat_imp = extractelement <4 x float> %coat_fi, i32 0
  %coat_imp_pdf = load float, ptr %p_fp, align 4
  call void @chk_f32_bits(float %coat_imp_pdf, float %coat_pdf)
  %coat_bs = call %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr %prep, %struct.Vec3f %id_n, %struct.Vec3f %id_t, float 0.125, %struct.Vec2f { float 0.5, float 0.375 }, <4 x float> %lams, i32 1)
  %coat_spectrum = extractvalue %struct.BSDFSample %coat_bs, 0
  %coat_sample_f = extractelement <4 x float> %coat_spectrum, i32 0
  %coat_sample_pdf = extractvalue %struct.BSDFSample %coat_bs, 2
  call void @chk_f32_bits(float %coat_rad, float f0x3D67D3BE)
  call void @chk_f32_bits(float %coat_pdf, float f0x3E89C3CF)
  call void @chk_f32_bits(float %coat_imp, float f0x3D67D3C0)
  call void @chk_f32_bits(float %coat_sample_f, float f0x3AF47BF7)
  call void @chk_f32_bits(float %coat_sample_pdf, float f0x3AB1994B)

  ; A black substrate makes the sampled bottom reflection invalid.
  ; A single nonzero wavelength restores the complete TRT estimate.
  store %struct.Vec3f zeroinitializer, ptr %m0_r0, align 4
  call void @pbrt_material_bake(ptr %m0, ptr null, i32 0)
  %black_f = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %coat_w, %struct.Vec3f %coat_w, <4 x float> %lams, i32 0, i32 0, ptr %p_fp)
  %black_pdf = load float, ptr %p_fp, align 4
  call void @chk_f32_bits(float %black_pdf, float f0x3D26E964)
  %black_raw = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %coat_w, %struct.Vec3f %coat_w, <4 x float> %lams, i32 0)
  call void @chk_f32_bits(float %black_raw, float %black_pdf)
  %black_ready = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %coat_w, <4 x float> %lams, i32 0, ptr %prep)
  %black_valid = icmp eq i32 %black_ready, 1
  call void @c_check(i1 %black_valid)
  %black_prep = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %id_n, %struct.Vec3f %coat_w, <4 x float> %lams)
  call void @chk_f32_bits(float %black_prep, float %black_pdf)
  %black_prep_f = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %id_n, %struct.Vec3f %coat_w, <4 x float> %lams, i32 0, ptr %p_fp)
  %black_joint = load float, ptr %p_fp, align 4
  call void @chk_f32_bits(float %black_joint, float %black_pdf)
  %back = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %coat_back_pdf = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %id_n, %struct.Vec3f %back, <4 x float> %lams)
  call void @chk_f32_bits(float %coat_back_pdf, float f0x3C026138)
  %substrate = getelementptr %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 0.5>, ptr %substrate, align 16
  %one_lane = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %id_n, %struct.Vec3f %coat_w, <4 x float> %lams)
  call void @chk_f32_bits(float %one_lane, float %coat_pdf)

  ; 2. Rough dielectric reflection and transmission
  %dwo = call %struct.Vec3f @pbrt_vec3_make(float f0xBF3C6BBE, float f0xBE206654, float f0x3F28994E)
  %du0 = insertvalue %struct.Vec2f undef, float f0x3DD5A1A4, 0
  %du = insertvalue %struct.Vec2f %du0, float f0x3F525FED, 1
  %bst = call %struct.BSDFSample @pbrt_dielectric_sample_world(ptr %m1, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec3f %dwo, float f0x3E6ADE90, %struct.Vec2f %du, i32 0)
  %bst_f = extractvalue %struct.BSDFSample %bst, 0
  %bst_f0 = extractelement <4 x float> %bst_f, i32 0
  %bst_p = extractvalue %struct.BSDFSample %bst, 2
  %bst_w = extractvalue %struct.BSDFSample %bst, 1
  %bst_wx = extractvalue %struct.Vec3f %bst_w, 0
  %bst_wy = extractvalue %struct.Vec3f %bst_w, 1
  %bst_wz = extractvalue %struct.Vec3f %bst_w, 2
  call void @chk_f32_bits(float %bst_f0, float f0x4263C1EB)
  call void @chk_f32_bits(float %bst_p, float f0x42DB1EA5)
  call void @chk_f32_bits(float %bst_wx, float f0x3F01C24B)
  call void @chk_f32_bits(float %bst_wy, float f0x3DEA6406)
  call void @chk_f32_bits(float %bst_wz, float f0xBF5AB959)

  %bsr = call %struct.BSDFSample @pbrt_dielectric_sample_world(ptr %m1, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec3f %dwo, float f0x3C23D70A, %struct.Vec2f %du, i32 0)
  %bsr_f = extractvalue %struct.BSDFSample %bsr, 0
  %bsr_f0 = extractelement <4 x float> %bsr_f, i32 0
  %bsr_p = extractvalue %struct.BSDFSample %bsr, 2
  %bsr_w = extractvalue %struct.BSDFSample %bsr, 1
  %bsr_wx = extractvalue %struct.Vec3f %bsr_w, 0
  %bsr_wy = extractvalue %struct.Vec3f %bsr_w, 1
  %bsr_wz = extractvalue %struct.Vec3f %bsr_w, 2
  call void @chk_f32_bits(float %bsr_f0, float f0x3F17DF7F)
  call void @chk_f32_bits(float %bsr_p, float f0x3EDB64E6)
  call void @chk_f32_bits(float %bsr_wx, float f0x3F2EA7F6)
  call void @chk_f32_bits(float %bsr_wy, float f0x3DFCA468)
  call void @chk_f32_bits(float %bsr_wz, float f0x3F387B9C)

  ; 3. Conductor PDF and f_and_pdf exact order
  %cwo = call %struct.Vec3f @pbrt_vec3_make(float f0xBDF3FD71, float f0xBF7354A3, float f0x3E92EA5E)
  %cwi = call %struct.Vec3f @pbrt_vec3_make(float f0x3E97A6E4, float f0xBEAD6ECA, float f0x3F649E7E)
  %cp = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 2, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %cwo, %struct.Vec3f %cwi, <4 x float> %lams, i32 0)
  call void @chk_f32_bits(float %cp, float f0x377729FD)
  %cf = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 2, ptr null, %struct.Vec3f zeroinitializer, i32 0, %struct.Vec3f %id_n, %struct.Vec3f %id_t, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %cwo, %struct.Vec3f %cwi, <4 x float> %lams, i32 0, i32 0, ptr %p_cfp)
  %cfp = load float, ptr %p_cfp, align 4
  call void @chk_f32_bits(float %cfp, float f0x377729FD)

  call void @c_end()
  ret void
}

@n_area_cpu = private unnamed_addr constant [25 x i8] c"core/area_light_cpu_norm\00"

define internal void @test_area_light_cpu_norm() nounwind {
entry:
  %verts = alloca [3 x %struct.Vec3f], align 4
  %idx = alloca [3 x i32], align 4
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %light = alloca %struct.PbrtLight, align 16
  call void @c_begin(ptr @n_area_cpu)
  ; v0 = d + (0.001, 0, 0), v1 = d + (0, 0, 0.001), v2 = d -> normal (0, -1, 0)
  ; At u = (0, 0), uniform triangle barycentrics are (0, 0, 1), so pLight == d.
  %v0p = getelementptr [3 x %struct.Vec3f], ptr %verts, i64 0, i64 0
  %v1p = getelementptr [3 x %struct.Vec3f], ptr %verts, i64 0, i64 1
  %v2p = getelementptr [3 x %struct.Vec3f], ptr %verts, i64 0, i64 2
  store %struct.Vec3f { float f0x3F99C0F1, float f0x401A1965, float f0x3FE27BB3 }, ptr %v0p, align 4
  store %struct.Vec3f { float f0x3F99A027, float f0x401A1965, float f0x3FE29C7D }, ptr %v1p, align 4
  store %struct.Vec3f { float f0x3F99A027, float f0x401A1965, float f0x3FE27BB3 }, ptr %v2p, align 4
  %i0p = getelementptr [3 x i32], ptr %idx, i64 0, i64 0
  %i1p = getelementptr [3 x i32], ptr %idx, i64 0, i64 1
  %i2p = getelementptr [3 x i32], ptr %idx, i64 0, i64 2
  store i32 0, ptr %i0p, align 4
  store i32 1, ptr %i1p, align 4
  store i32 2, ptr %i2p, align 4
  %m0 = insertvalue %struct.PbrtTriMesh { i32 3, i32 1, ptr null, ptr null, ptr null, ptr null, i32 0, i32 0, i32 0, i32 -1, i32 -1, i32 0 }, ptr %verts, 2
  %m1 = insertvalue %struct.PbrtTriMesh %m0, ptr %idx, 5
  store %struct.PbrtTriMesh %m1, ptr %mesh, align 8
  store %struct.PbrtLight zeroinitializer, ptr %light, align 16
  store i32 3, ptr %light, align 4
  %rgb_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %sc_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %ts_p = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  store %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, ptr %rgb_p, align 4
  store float 1.0, ptr %sc_p, align 4
  store i32 1, ptr %ts_p, align 4
  call void @pbrt_light_preprocess(ptr %light, ptr %mesh, %struct.Bounds3f zeroinitializer)
  %s = call %struct.LightLiSample @pbrt_path_sample_li(ptr %light, ptr %mesh, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, %struct.Vec2f zeroinitializer, float 0.5, <4 x float> <float 460.0, float 510.0, float 550.0, float 610.0>)
  %valid = extractvalue %struct.LightLiSample %s, 5
  %ok = icmp eq i32 %valid, 1
  call void @c_check(i1 %ok)
  %pt = extractvalue %struct.LightLiSample %s, 3
  %px = extractvalue %struct.Vec3f %pt, 0
  %py = extractvalue %struct.Vec3f %pt, 1
  %pz = extractvalue %struct.Vec3f %pt, 2
  call void @chk_f32_bits(float %px, float f0x3F99A027)
  call void @chk_f32_bits(float %py, float f0x401A1965)
  call void @chk_f32_bits(float %pz, float f0x3FE27BB3)
  %wi = extractvalue %struct.LightLiSample %s, 1
  %wx = extractvalue %struct.Vec3f %wi, 0
  %wy = extractvalue %struct.Vec3f %wi, 1
  %wz = extractvalue %struct.Vec3f %wi, 2
  call void @chk_f32_bits(float %wx, float f0x3EBED601)
  call void @chk_f32_bits(float %wy, float f0x3F3F6C9D)
  call void @chk_f32_bits(float %wz, float f0x3F0CAB9D)
  call void @c_end()
  ret void
}

; ISS-34: 10 triangles spanning [-10000, 0] in X with a target quad at y = 0, x in [-1, 0].
; Rays starting just inside bmax.x with dx > 0 stress cancellation in MBVH8 slab tests.
define internal void @test_mbvh8_slab_cancellation() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %dxs = alloca [5 x float], align 4
  call void @c_begin(ptr @n_c_mbvh8_slab)
  store %struct.PbrtTriMesh zeroinitializer, ptr %mesh, align 8
  store %struct.PbrtBVH zeroinitializer, ptr %bvh, align 8
  %P = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([90 x float], ptr null, i32 1) to i64)) ; 30 vertices * 3 floats
  %idx = call ptr @lml_alloc_zero(i64 120) ; 30 * i32
  ; Target quad on y = 0, x in [-1, 0], z in [-1, 1] (6 vertices)
  %p0 = getelementptr float, ptr %P, i64 0
  store float -1.0, ptr %p0, align 4
  %p1 = getelementptr float, ptr %P, i64 1
  store float 0.0, ptr %p1, align 4
  %p2 = getelementptr float, ptr %P, i64 2
  store float -1.0, ptr %p2, align 4
  %p3 = getelementptr float, ptr %P, i64 3
  store float 0.0, ptr %p3, align 4
  %p4 = getelementptr float, ptr %P, i64 4
  store float 0.0, ptr %p4, align 4
  %p5 = getelementptr float, ptr %P, i64 5
  store float -1.0, ptr %p5, align 4
  %p6 = getelementptr float, ptr %P, i64 6
  store float 0.0, ptr %p6, align 4
  %p7 = getelementptr float, ptr %P, i64 7
  store float 0.0, ptr %p7, align 4
  %p8 = getelementptr float, ptr %P, i64 8
  store float 1.0, ptr %p8, align 4
  %p9 = getelementptr float, ptr %P, i64 9
  store float -1.0, ptr %p9, align 4
  %p10 = getelementptr float, ptr %P, i64 10
  store float 0.0, ptr %p10, align 4
  %p11 = getelementptr float, ptr %P, i64 11
  store float -1.0, ptr %p11, align 4
  %p12 = getelementptr float, ptr %P, i64 12
  store float 0.0, ptr %p12, align 4
  %p13 = getelementptr float, ptr %P, i64 13
  store float 0.0, ptr %p13, align 4
  %p14 = getelementptr float, ptr %P, i64 14
  store float 1.0, ptr %p14, align 4
  %p15 = getelementptr float, ptr %P, i64 15
  store float -1.0, ptr %p15, align 4
  %p16 = getelementptr float, ptr %P, i64 16
  store float 0.0, ptr %p16, align 4
  %p17 = getelementptr float, ptr %P, i64 17
  store float 1.0, ptr %p17, align 4
  br label %fill_loop
fill_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %fill_loop ]
  %vi = mul i32 %i, 3
  %vb = add i32 6, %vi
  %i_f = sitofp i32 %i to float
  %y = fmul float %i_f, 4.0
  %y1 = fadd float %y, 1.0
  %vb64 = zext i32 %vb to i64
  %fo0 = mul i64 %vb64, 3
  %a0 = getelementptr float, ptr %P, i64 %fo0
  %a1 = getelementptr float, ptr %a0, i64 1
  %a2 = getelementptr float, ptr %a0, i64 2
  %b0 = getelementptr float, ptr %a0, i64 3
  %b1 = getelementptr float, ptr %a0, i64 4
  %b2 = getelementptr float, ptr %a0, i64 5
  %c0 = getelementptr float, ptr %a0, i64 6
  %c1 = getelementptr float, ptr %a0, i64 7
  %c2 = getelementptr float, ptr %a0, i64 8
  store float -10000.0, ptr %a0, align 4
  store float %y, ptr %a1, align 4
  store float -1.0, ptr %a2, align 4
  store float -9999.0, ptr %b0, align 4
  store float %y, ptr %b1, align 4
  store float -1.0, ptr %b2, align 4
  store float -10000.0, ptr %c0, align 4
  store float %y1, ptr %c1, align 4
  store float 1.0, ptr %c2, align 4
  %i1 = add i32 %i, 1
  %fmore = icmp slt i32 %i1, 8
  br i1 %fmore, label %fill_loop, label %idx_loop
idx_loop:
  %k = phi i32 [ 0, %fill_loop ], [ %k1, %idx_loop ]
  %k64 = zext i32 %k to i64
  %ip = getelementptr i32, ptr %idx, i64 %k64
  store i32 %k, ptr %ip, align 4
  %k1 = add i32 %k, 1
  %kmore = icmp slt i32 %k1, 30
  br i1 %kmore, label %idx_loop, label %build
build:
  %m0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %m1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %m2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %m3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %m4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  %m5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  %m6 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 6
  %m7 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 7
  %m8 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 8
  %m9 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 9
  %m10 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 10
  store i32 30, ptr %m0, align 4
  store i32 10, ptr %m1, align 4
  store ptr %P, ptr %m2, align 8
  store ptr null, ptr %m3, align 8
  store ptr null, ptr %m4, align 8
  store ptr %idx, ptr %m5, align 8
  store i32 0, ptr %m6, align 4
  store i32 -1, ptr %m7, align 4
  store i32 0, ptr %m8, align 4
  store i32 -1, ptr %m9, align 4
  store i32 -1, ptr %m10, align 4
  %brc = call i32 @pbrt_bvh_build(ptr %bvh, ptr %mesh, i32 1)
  %brc_ok = icmp ne i32 %brc, 0
  call void @c_check(i1 %brc_ok)
  %dx0 = getelementptr [5 x float], ptr %dxs, i64 0, i64 0
  %dx1 = getelementptr [5 x float], ptr %dxs, i64 0, i64 1
  %dx2 = getelementptr [5 x float], ptr %dxs, i64 0, i64 2
  %dx3 = getelementptr [5 x float], ptr %dxs, i64 0, i64 3
  %dx4 = getelementptr [5 x float], ptr %dxs, i64 0, i64 4
  store float f0x33D6BF95, ptr %dx0, align 4 ; 1e-7
  store float f0x358637BD, ptr %dx1, align 4 ; 1e-6
  store float f0x3727C5AC, ptr %dx2, align 4 ; 1e-5
  store float f0x38D1B717, ptr %dx3, align 4 ; 1e-4
  store float f0x3A83126F, ptr %dx4, align 4 ; 1e-3
  br label %ray_loop
ray_loop:
  %r = phi i32 [ 0, %build ], [ %r1, %ray_loop ]
  %r64 = zext i32 %r to i64
  %dxp = getelementptr [5 x float], ptr %dxs, i64 0, i64 %r64
  %dx = load float, ptr %dxp, align 4
  %rox = fmul float -2.5, %dx
  %ro = call %struct.Vec3f @pbrt_vec3_make(float %rox, float -2.0, float 0.25)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float %dx, float 1.0, float 0.0)
  %hp = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0)
  %hp_ok = icmp eq i32 %hp, 1
  call void @c_check(i1 %hp_ok)
  %hi = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %hi_ok = icmp eq i32 %hi, 1
  call void @c_check(i1 %hi_ok)
  %r1 = add i32 %r, 1
  %rmore = icmp slt i32 %r1, 5
  br i1 %rmore, label %ray_loop, label %axial
axial:
  %roa = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -2.0, float 0.25)
  %rda = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %hpa = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %roa, %struct.Vec3f %rda, float 100.0)
  %hpa_ok = icmp eq i32 %hpa, 1
  call void @c_check(i1 %hpa_ok)
  %hia = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %roa, %struct.Vec3f %rda, float 100.0, ptr %si)
  %hia_ok = icmp eq i32 %hia, 1
  call void @c_check(i1 %hia_ok)
  call void @pbrt_bvh_free(ptr %bvh)
  call void @lml_free(ptr %P)
  call void @lml_free(ptr %idx)
  call void @c_end()
  ret void
}

define dso_local void @test_core_all() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  call void @test_triangle_shading_tangents()
  call void @test_tri_zero_plane()
  call void @test_bvh()
  call void @test_binary_bvh()
  call void @test_instance_normal_sign()
  call void @test_instance_hit_bounds(i1 false, float 1.0)
  call void @test_instance_hit_bounds(i1 true, float 1.0)
  call void @test_instance_hit_bounds(i1 false, float 2.0)
  call void @test_bvh_workers()
  call void @test_compact_meshes()
  call void @test_diffuse_sampling_flags()
  call void @test_bsdf_all6()
  call void @test_sample_counts()
  call void @test_sampling_option_precedence()
  call void @test_count_boundaries()
  call void @test_samplers()
  call void @test_film_filter()
  call void @test_parser_path_e2e()
  call void @test_reg_deep_bvh()
  call void @test_sw_tangent()
  call void @test_sw_normalization()
  call void @test_mapped_emitters()
  call void @test_light_directions()
  call void @test_area_power()
  call void @test_spot_oblique()
  call void @test_disk_interval()
  call void @test_quadric_w()
  call void @test_bssrdf_oblique_exit()
  call void @test_bssrdf_probe_limit()
  call void @test_bssrdf_reservoir()
  call void @test_mbvh8_stack_growth()
  call void @test_reg_lightbvh_depth32()
  call void @test_light_tree_probes()
  call void @test_spectral_light_bounds()
  call void @test_exhaustive_lights()
  call void @test_sensor_calibration()
  call void @test_illuminant_conversion()
  call void @test_conductor_walk()
  call void @test_layered_streams()
  call void @test_conductor_reflectance()
  call void @test_coated_conductor_roughness()
  call void @test_image_coordinates()
  call void @test_polar_mapping()
  call void @test_reg_coated_thick0()
  call void @test_sampler_modes()
  call void @test_reg_stratified_2d()
  call void @test_reg_accuracy_parity()
  call void @test_disabled_texture_filtering()
  call void @test_path_mix_differentials()
  call void @test_wavefront_mix_footprint()
  call void @test_specular_differentials()
  call void @test_reg_parser_556_robust()
  call void @test_filter_table()
  call void @test_raster()
  call void @test_ortho_raster()
  call void @test_mesh_dimensions()
  call void @test_spline_order()
  call void @test_ggx_cutoffs()
  call void @test_ggx_pole()
  call void @test_measured_knots()
  call void @test_measured_brdf()
  call void @test_flat_uv_derivative()
  call void @test_uv_order()
  call void @test_triangle_medium_vertex()
  call void @test_light_origin()
  call void @test_patch_incident()
  call void @test_triangle_incident()
  call void @test_rng_restart()
  call void @test_v4_sampler_sequences()
  call void @test_pmj_pixels()
  call void @test_volpath_rng()
  call void @test_shadow_dimensions()
  call void @test_sobol_sampler_simd8()
  call void @test_glass_transport()
  call void @test_prepared_bsdf_parity()
  call void @test_coating_dielectric_conductor_parity()
  call void @test_area_light_cpu_norm()
  call void @test_lightbvh_full_importance()
  call void @test_mbvh8_slab_cancellation()
  ret void
}
