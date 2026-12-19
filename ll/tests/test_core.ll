; tests/test_core.ll -- Phase 4 unit & integration tests:
;   Triangle watertight + y=0 zero self-intersection, SAH BVH, 6 BSDFs
;   (incl. exact LayeredBxDF CoatedDiffuse/CoatedConductor), ZSobol base-4
;   permutation & all 7 samplers, Cameras/Filters/RGBFilm, Lights/LightBVH,
;   .pbrt parser & end-to-end PathIntegrator render.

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
%struct.PbrtProto = type {
  ptr, ptr, i32, i32, ptr, i32, i32, ptr, i32, i32, %struct.PbrtBVH, ptr, i32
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
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32
}
%struct.PbrtFilter = type { i32, float, float, float, float }
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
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

declare %struct.Ray @pbrt_spawn_ray_to(ptr, %struct.Vec3f, ptr)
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
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)
declare float @pbrt_bsdf_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32)
declare %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32, i32)
declare i32 @pbrt_bsdf_prepare(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, <4 x float>, i32, ptr)
declare <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, ptr)
declare float @pbrt_bsdf_prepared_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>, i32)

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
declare { <4 x float>, i1 } @pbrt_project_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare void @pbrt_skip_ray_diffs(ptr, ptr) memory(argmem: readwrite)
declare i1 @pbrt_specular_ray_diffs(ptr, ptr, <4 x float>, %struct.Vec3f, i32, float) memory(argmem: readwrite)
declare <4 x float> @pbrt_si_compute_uv_diffs_approx(ptr, ptr, float, ptr)
declare i32 @pbrt_resolve_mix_material(ptr, i32, i32, ptr, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)

declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare i32 @lml_fs_remove(ptr)
declare void @pbrt_lex_init(ptr, ptr, i64)
declare void @pbrt_lex_free(ptr)
declare void @pbrt_pl_arena_init(ptr)
declare void @pbrt_pl_arena_free(ptr)
declare void @pbrt_pl_parse_arena(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_ints(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_floats(ptr, ptr, ptr)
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
@s_nikon_d850 = private unnamed_addr constant [11 x i8] c"nikon_d850\00", align 1
@s_cie1931 = private unnamed_addr constant [8 x i8] c"cie1931\00", align 1
@p_556_empty = private unnamed_addr constant [30 x i8] c"/tmp/test_pbrt_556_empty.pbrt\00", align 1
@p_556_cyc_a = private unnamed_addr constant [30 x i8] c"/tmp/test_pbrt_556_cyc_a.pbrt\00", align 1
@p_556_cyc_b = private unnamed_addr constant [30 x i8] c"/tmp/test_pbrt_556_cyc_b.pbrt\00", align 1
@p_556_cyc_c = private unnamed_addr constant [30 x i8] c"/tmp/test_pbrt_556_cyc_c.pbrt\00", align 1
@s_556_empty = private unnamed_addr constant [1 x i8] c"\00", align 1
@s_556_cyc_a = private unnamed_addr constant [36 x i8] c"Include \22test_pbrt_556_cyc_a.pbrt\22\0A\00", align 1
@s_556_cyc_b = private unnamed_addr constant [38 x i8] c"Include \22./test_pbrt_556_cyc_c.pbrt\22\0A\00", align 1
@s_556_cyc_c = private unnamed_addr constant [43 x i8] c"Include \22../tmp/test_pbrt_556_cyc_b.pbrt\22\0A\00", align 1
@s_556_pl = private unnamed_addr constant [255 x i8] c"\22integer vals\22 [ -2147483648 2147483647 0 -1 ] \22integer bad_i\22 [ + - 2147483648 -2147483649 ] \22float fvals\22 [ 10000000000 ] \22bool b_ok\22 [ true false ] \22bool b_bad\22 [ 123 \22nope\22 ] \22bool b_sbad\22 123 \22integer i_sbad\22 -2147483649 \22integer i_smin\22 -2147483648\00", align 1
@k_556_vals = private unnamed_addr constant [5 x i8] c"vals\00", align 1
@k_556_bad_i = private unnamed_addr constant [6 x i8] c"bad_i\00", align 1
@k_556_fvals = private unnamed_addr constant [6 x i8] c"fvals\00", align 1
@k_556_b_ok = private unnamed_addr constant [5 x i8] c"b_ok\00", align 1
@k_556_b_bad = private unnamed_addr constant [6 x i8] c"b_bad\00", align 1
@k_556_b_sbad = private unnamed_addr constant [7 x i8] c"b_sbad\00", align 1
@k_556_i_sbad = private unnamed_addr constant [7 x i8] c"i_sbad\00", align 1
@k_556_i_smin = private unnamed_addr constant [7 x i8] c"i_smin\00", align 1

@k_mini_path = private unnamed_addr constant [25 x i8] c"/tmp/test_pbrt_mini.pbrt\00", align 1
@k_mini_scene = private unnamed_addr constant [512 x i8] c"LookAt 0 1 3  0 1 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22zsobol\22 \22integer pixelsamples\22 8\0AIntegrator \22path\22 \22integer maxdepth\22 4 \22string lightsampler\22 \22bvh\22\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [ 0 2.5 1.5 ] \22rgb I\22 [ 12 12 12 ]\0ALightSource \22infinite\22 \22rgb L\22 [ 0.2 0.2 0.2 ]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.5 0.3 ]\0AShape \22trianglemesh\22 \22point3 P\22 [ -2 0 -2 2 0 -2 2 3 -2 -2 3 -2 ] \22integer indices\22 [ 0 1 2 0 2 3 ]\0A\00", align 1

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

; Test 1: Watertight triangle + y=0 zero-plane grazing shadow ray non-self-intersection
define internal void @test_tri_zero_plane() nounwind {
entry:
  %P = alloca [12 x float], align 16
  %idx = alloca [6 x i32], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %stmax = alloca float, align 4

  call void @c_begin(ptr @n_c1)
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
  %self0 = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 0, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stm)
  %self1 = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 1, %struct.Vec3f %sro, %struct.Vec3f %srd, float %stm)
  %no_self0 = icmp eq i32 %self0, 0
  %no_self1 = icmp eq i32 %self1, 0
  call void @c_check(i1 %no_self0)
  call void @c_check(i1 %no_self1)

  ; Ray pointing away MUST miss
  %rd_up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %hm = call i32 @pbrt_tri_intersect_p(ptr %mesh, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd_up, float 100.0)
  %is_miss = icmp eq i32 %hm, 0
  call void @c_check(i1 %is_miss)
  call void @c_end()
  ret void
}

; Test 2: SAH BVH build, closest hit, occlusion, empty BVH safety
define internal void @test_bvh() nounwind {
entry:
  %P = alloca [18 x float], align 16
  %idx = alloca [6 x i32], align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %si = alloca %struct.SurfaceInteraction, align 16

  call void @c_begin(ptr @n_c2)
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
  %t_ok = fcmp olt float %adt, 0x3F50624DE0000000
  call void @c_check(i1 %t_ok)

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

  %rc = call i32 @pbrt_film_init(ptr %film, i32 4, i32 4, i32 0, i32 0, i32 4, i32 4, float 0x7FF0000000000000, ptr %flt)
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

  %wrc = call i32 @pbrt_write_entire_file(ptr @k_mini_path, ptr @k_mini_scene, i64 511)
  %w_ok = icmp ne i32 %wrc, 0
  call void @c_check(i1 %w_ok)

  call void @pbrt_scene_init(ptr %sc)
  %prc = call i32 @pbrt_parse_scene_file(ptr @k_mini_path, ptr %sc)
  %p_ok = icmp ne i32 %prc, 0
  call void @c_check(i1 %p_ok)
  %frc = call i32 @pbrt_scene_finalize(ptr %sc)
  %f_ok = icmp ne i32 %frc, 0
  call void @c_check(i1 %f_ok)

  ; Verify LightBVH PMF sums to 1.0 across the 2 lights (point + infinite)
  %ls_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %qpt = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float -1.875)
  %pmf0 = call float @pbrt_light_sampler_pmf(ptr %ls_p, %struct.Vec3f %qpt, %struct.Vec3f zeroinitializer, i32 0)
  %pmf1 = call float @pbrt_light_sampler_pmf(ptr %ls_p, %struct.Vec3f %qpt, %struct.Vec3f zeroinitializer, i32 1)
  %pmf_s = fadd float %pmf0, %pmf1
  %dp = fsub float %pmf_s, 1.0
  %adp = call float @llvm.fabs.f32(float %dp)
  %pmf_ok = fcmp olt float %adp, 0x3F847AE140000000 ; 0.01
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

; Regression 1 (D3-C1 & D3-C6): Deep geometric BVH (>64 splits) + >255 coincident triangles
define internal void @test_reg_deep_bvh() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  call void @c_begin(ptr @n_c7)

  ; Part A: 80 geometrically shrinking triangles at x_i = 2^(79-i) (forces deep BVH > 64; tri 79 at x=1.0)
  ; 80 * 3 = 240 vertices = 720 floats (2880 bytes), 240 indices (960 bytes)
  %P = call ptr @lml_alloc_zero(i64 2880)
  %idx = call ptr @lml_alloc_zero(i64 960)
  %ok_alloc = icmp ne ptr %P, null
  %ok_alloc2 = icmp ne ptr %idx, null
  %ok_a = and i1 %ok_alloc, %ok_alloc2
  call void @c_check(i1 %ok_a)
  br i1 %ok_a, label %fill_deep, label %fail_a

fill_deep:
  %i = phi i32 [ 0, %entry ], [ %i1, %fill_deep ]
  %xc = phi float [ 0x44E0000000000000, %entry ], [ %xc_n, %fill_deep ]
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
  %ro0 = call %struct.Vec3f @pbrt_vec3_make(float 0x44E0000000000000, float 0.0, float 1.0)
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
  %Pc = call ptr @lml_alloc_zero(i64 36) ; 3 vertices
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

; Lane 0 is nearest and first in mask order. Each level defers seven
; interior siblings, so both traversal orders reach 280 pending entries.
@wide_node = private constant %struct.MBVH8Node {
  [3 x float] [float -2.0, float -2.0, float -2.0], i32 255,
  [3 x float] [float 1.0, float 1.0, float 1.0], i32 0,
  [2 x <8 x i8>] [<8 x i8> zeroinitializer, <8 x i8> splat (i8 4)],
  [2 x <8 x i8>] [<8 x i8> zeroinitializer, <8 x i8> splat (i8 4)],
  [2 x <8 x i8>] [<8 x i8> zeroinitializer, <8 x i8> <i8 5, i8 4, i8 4, i8 4, i8 4, i8 4, i8 4, i8 4>],
  [8 x i32] [i32 0, i32 40, i32 40, i32 40, i32 40, i32 40, i32 40, i32 40],
  [8 x i16] [i16 1, i16 1, i16 1, i16 1, i16 1, i16 1, i16 1, i16 1]
}, align 64

define internal void @test_mbvh8_stack_growth() nounwind {
entry:
  %nodes = alloca [42 x %struct.MBVH8Node], align 64
  %pack = alloca %struct.MBVH8Pack, align 8
  %bvh = alloca %struct.PbrtBVH, align 8
  %prim = alloca %struct.BVHPrimRef, align 8
  %sphere = alloca %struct.PbrtShape, align 16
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
  store float 0x401921FB60000000, ptr %phi
  store %struct.BVHPrimRef { i32 -1, i32 0 }, ptr %prim
  store %struct.PbrtBVH zeroinitializer, ptr %bvh
  %count = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 1
  %prims = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 2
  %shapes = getelementptr %struct.PbrtBVH, ptr %bvh, i64 0, i32 7
  store ptr %pack, ptr %bvh
  store i32 -42, ptr %count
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
  %node = insertvalue %struct.MBVH8Node %wide, i32 %next, 7, 0
  %dst = getelementptr %struct.MBVH8Node, ptr %nodes, i32 %i
  store %struct.MBVH8Node %node, ptr %dst, align 64
  %done = icmp eq i32 %next, 40
  br i1 %done, label %setup, label %build

setup:
  ; Node 40 misses. Only node 41 leads to the sphere via a generic leaf.
  %empty = getelementptr %struct.MBVH8Node, ptr %nodes, i64 40
  store %struct.MBVH8Node zeroinitializer, ptr %empty, align 64
  %leaf = getelementptr %struct.MBVH8Node, ptr %nodes, i64 41
  %one = insertvalue %struct.MBVH8Node %wide, i32 1, 1
  %target = insertvalue %struct.MBVH8Node %one, i16 32769, 8, 0
  store %struct.MBVH8Node %target, ptr %leaf, align 64
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  br label %trace

trace:
  ; Exercise both cap_flags variants with the only hit pending before
  ; the first growth, between growths, and after the second growth.
  %case = phi i32 [ 0, %setup ], [ %inc, %trace ]
  %tri = and i32 %case, 1
  store i32 %tri, ptr %flags
  %pair = lshr i32 %case, 1
  %level = mul i32 %pair, 19
  %slot = getelementptr %struct.MBVH8Node, ptr %nodes, i32 %level, i32 7, i64 7
  store i32 41, ptr %slot
  store %struct.SurfaceInteraction zeroinitializer, ptr %si
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %si)
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp
  ; v4 returns the midpoint of [3.999988, 4.0000114], one ULP below 4.
  %ok_t = fcmp oeq float %t, 0x400FFFFFE0000000
  %ok_h = icmp eq i32 %hit, 1
  call void @c_check(i1 %ok_h)
  call void @c_check(i1 %ok_t)
  %shadow = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0)
  %ok_s = icmp eq i32 %shadow, 1
  call void @c_check(i1 %ok_s)
  store i32 40, ptr %slot
  %miss = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0)
  %ok_m = icmp eq i32 %miss, 0
  call void @c_check(i1 %ok_m)
  %inc = add i32 %case, 1
  %last = icmp eq i32 %inc, 6
  br i1 %last, label %end, label %trace

end:
  call void @c_end()
  ret void
}

; Regression 2 (D3-C2): LightBVH with >32 depth (40 exponentially spaced point lights)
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
  %sum_ok = fcmp olt float %adp, 0x3F847AE140000000 ; 0.01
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

; Regression 3 (D3-H2): CoatedDiffuse with thickness = 0.0 must still reach diffuse substrate
define internal void @test_reg_coated_thick0() nounwind {
entry:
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
  %dx = fmul float %ff, 0x3F847AE140000000 ; 0.01
  %dz = fmul float %ff, 0x3F747AE140000000 ; 0.005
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
  %is_off = fcmp ogt float %ad, 0x3FC99999A0000000 ; 0.2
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
  %first = call { <4 x float>, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %valid = extractvalue { <4 x float>, i1 } %first, 1
  call void @c_check(i1 %valid)
  %uv = extractvalue { <4 x float>, i1 } %first, 0
  %start = load %struct.PbrtRayDiff, ptr %diff, align 4

  ; Reflection adds 2*dN. Project onto z=2 to exercise the next footprint.
  %reflect = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 5, float 1.0)
  call void @c_check(i1 %reflect)
  store %struct.Vec3f {float 0.0, float 0.0, float 2.0}, ptr %si, align 4
  %second = call { <4 x float>, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %uv2 = extractvalue { <4 x float>, i1 } %second, 0
  %eq = fcmp oeq <4 x float> %uv2, <float 0.875, float 0.0, float 0.0, float -0.25>
  %mask = bitcast <4 x i1> %eq to i4
  %reflected = icmp eq i4 %mask, -1
  call void @c_check(i1 %reflected)

  ; Front-face transmission: eta=2, mu=-1/2, dmu=dcos/4. A nonzero
  ; differential z component also checks the last term of the formula.
  store %struct.SurfaceInteraction %surface, ptr %si, align 4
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
  %parallel = insertvalue %struct.PbrtRayDiff %r, %struct.Vec3f %x, 2
  store %struct.PbrtRayDiff %parallel, ptr %diff, align 4
  %grazing = call { <4 x float>, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %hit = extractvalue { <4 x float>, i1 } %grazing, 1
  %large = insertvalue %struct.PbrtRayDiff %start, float 0x41A0000000000000, 1, 1
  store %struct.PbrtRayDiff %large, ptr %diff, align 4
  %huge = call i1 @pbrt_specular_ray_diffs(ptr %si, ptr %diff, <4 x float> %uv, %struct.Vec3f %z, i32 5, float 1.0)
  %bad0 = or i1 %diffuse, %hit
  %bad = or i1 %bad0, %huge
  %rejected = xor i1 %bad, true
  call void @c_check(i1 %rejected)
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
  %kr_neg = fcmp olt float %r520, 0xBFA99999A0000000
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

  ; 4. Ray differentials & UV differentials (exact primary + approximate secondary)
  %ds1 = call float @pbrt_camera_diff_scale(i32 1)
  %ds16 = call float @pbrt_camera_diff_scale(i32 16)
  %kds1 = fcmp oeq float %ds1, 1.0
  %kds16 = fcmp oeq float %ds16, 0.25
  call void @c_check(i1 %kds1)
  call void @c_check(i1 %kds16)

  ; Perspective camera at origin looking +Z, fov=90 deg, 100x100 -> at z=2, screen spans [-2, 2], pixel step = 0.04; dpdu=(2,0,0) -> dudx ~ 0.02
  call void @pbrt_xform_identity(ptr %xf)
  call void @pbrt_camera_init(ptr %cam, i32 0, ptr %xf, float 90.0, i32 100, i32 100, float 0.0, float 1000.0, float 0.0, float 1.0, i32 -1, i32 0, float -1.0, float 1.0, float -1.0, float 1.0)
  call void @pbrt_camera_find_min_diffs(ptr %cam, ptr %md)
  %pf = insertvalue %struct.Vec2f { float 50.0, float 50.0 }, float 50.0, 1
  %ray = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.0)
  %ro = extractvalue %struct.Ray %ray, 0
  %rd = extractvalue %struct.Ray %ray, 1
  %p0_z2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 2.0)
  store %struct.Vec3f %p0_z2, ptr %si, align 4
  call void @pbrt_camera_ray_diffs(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f zeroinitializer, float 0.0, float 1.0, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %diff)
  %proj = call { <4 x float>, i1 } @pbrt_project_ray_diffs(ptr %si, ptr %diff)
  %proj_ok = extractvalue { <4 x float>, i1 } %proj, 1
  call void @c_check(i1 %proj_ok)
  %uvd_p = extractvalue { <4 x float>, i1 } %proj, 0
  %dudx_p = extractelement <4 x float> %uvd_p, i32 0
  %adudx_p = call float @llvm.fabs.f32(float %dudx_p)
  %kd_p0 = fcmp ogt float %adudx_p, 0x3F8EB851E0000000 ; > 0.015
  %kd_p1 = fcmp olt float %adudx_p, 0x3F999999A0000000 ; < 0.025
  call void @c_check(i1 %kd_p0)
  call void @c_check(i1 %kd_p1)

  %uvd_a = call <4 x float> @pbrt_si_compute_uv_diffs_approx(ptr %cam, ptr %md, float 1.0, ptr %si)
  %dudx_a = extractelement <4 x float> %uvd_a, i32 0
  %dvdx_a = extractelement <4 x float> %uvd_a, i32 1
  %adudx_a = call float @llvm.fabs.f32(float %dudx_a)
  %advdx_a = call float @llvm.fabs.f32(float %dvdx_a)
  %mag_a = fadd float %adudx_a, %advdx_a
  %kd_a0 = fcmp ogt float %mag_a, 0x3F747AE140000000 ; > 0.005
  %kd_a1 = fcmp olt float %mag_a, 0x3F9EB851E0000000 ; < 0.03
  call void @c_check(i1 %kd_a0)
  call void @c_check(i1 %kd_a1)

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
  %df = fsub float %f0, 0x4202A05F20000000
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

  ; 2. Empty file parses cleanly
  %we = call i32 @pbrt_write_entire_file(ptr @p_556_empty, ptr @s_556_empty, i64 0)
  %we_ok = icmp ne i32 %we, 0
  call void @c_check(i1 %we_ok)
  call void @pbrt_scene_init(ptr %sc)
  %pe = call i32 @pbrt_parse_scene_file(ptr @p_556_empty, ptr %sc)
  %pe_ok = icmp ne i32 %pe, 0
  call void @c_check(i1 %pe_ok)
  call void @pbrt_scene_free(ptr %sc)
  %re = call i32 @lml_fs_remove(ptr @p_556_empty)

  ; 3. Direct & indirect (normalized path) recursive Include cycles fail cleanly
  %wa = call i32 @pbrt_write_entire_file(ptr @p_556_cyc_a, ptr @s_556_cyc_a, i64 35)
  %wb = call i32 @pbrt_write_entire_file(ptr @p_556_cyc_b, ptr @s_556_cyc_b, i64 37)
  %wc = call i32 @pbrt_write_entire_file(ptr @p_556_cyc_c, ptr @s_556_cyc_c, i64 42)
  %wabc0 = and i32 %wa, %wb
  %wabc = and i32 %wabc0, %wc
  %wabc_ok = icmp ne i32 %wabc, 0
  call void @c_check(i1 %wabc_ok)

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

; Bit-exact PbrtSampler (kind == 3, Sobol) 8-wide lazy block cache test across 1D/2D & dim>=1024 wrap
define internal void @test_sobol_sampler_simd8() nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  call void @c_begin(ptr @n_c13)
  ; Test seed=0 and seed=77, pixel (17, 29), sample_idx=313, starting at dim=0 (32 dims) and dim=1019 (crosses 1024!)
  call void @pbrt_sampler_init(ptr %samp, i32 3, i32 1024, i32 77)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 17, i32 29, i32 313, i32 0)
  br label %l1d

l1d:
  %d = phi i32 [ 0, %entry ], [ %d1, %l1d ]
  %got = call float @pbrt_sampler_get_1d(ptr %samp)
  %pxy = xor i32 1900544, 17 ; (29 << 16) ^ 17
  %b0 = zext i32 %pxy to i64
  %b1 = shl i64 %b0, 32
  %da = zext i32 %d to i64
  %key = or i64 %b1, %da
  %h64 = call i64 @lml_hash_u64(i64 %key, i64 77)
  %sc = trunc i64 %h64 to i32
  %dm = urem i32 %d, 1024
  %ref = call float @pbrt_sobol_sample(i64 313, i32 %dm, i32 %sc, i32 1)
  %gu = bitcast float %got to i32
  %ru = bitcast float %ref to i32
  %eq = icmp eq i32 %gu, %ru
  call void @c_check(i1 %eq)
  %d1 = add nuw nsw i32 %d, 1
  %m1 = icmp slt i32 %d1, 32
  br i1 %m1, label %l1d, label %start_2d

start_2d:
  ; Start at odd dim=1019 so get_2d crosses both block boundary (1023->1024) AND 1024 wrap!
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 17, i32 29, i32 313, i32 1019)
  br label %l2d

l2d:
  %i2 = phi i32 [ 0, %start_2d ], [ %i2_n, %l2d ]
  %cur_d = add i32 1019, %i2
  %cur_d1 = add i32 %cur_d, 1
  %v2 = call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  %gx = extractvalue %struct.Vec2f %v2, 0
  %gy = extractvalue %struct.Vec2f %v2, 1
  %pxy2 = xor i32 1900544, 17
  %p2_64 = zext i32 %pxy2 to i64
  %p2_hi = shl i64 %p2_64, 32
  %cd0 = zext i32 %cur_d to i64
  %cd1 = zext i32 %cur_d1 to i64
  %key0 = or i64 %p2_hi, %cd0
  %key1 = or i64 %p2_hi, %cd1
  %h0 = call i64 @lml_hash_u64(i64 %key0, i64 77)
  %h1 = call i64 @lml_hash_u64(i64 %key1, i64 77)
  %sc0 = trunc i64 %h0 to i32
  %sc1 = trunc i64 %h1 to i32
  %dm0 = urem i32 %cur_d, 1024
  %dm1 = urem i32 %cur_d1, 1024
  %rx = call float @pbrt_sobol_sample(i64 313, i32 %dm0, i32 %sc0, i32 1)
  %ry = call float @pbrt_sobol_sample(i64 313, i32 %dm1, i32 %sc1, i32 1)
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
  br i1 %m2, label %l2d, label %done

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
  store i32 7, ptr %k7, align 4
  store i32 8, ptr %k8, align 4
  ; Hair parameters: eum=0.3, phe=0.2, alpha=2.0, beta_m=0.25, beta_n=0.3
  %h_r0p = getelementptr [9 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 7, i32 4
  %h_v0 = call %struct.Vec3f @pbrt_vec3_make(float 0x3FD3333340000000, float 0x3FC99999A0000000, float 2.0)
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
  call void @pbrt_material_bake(ptr %m5p, ptr null, i32 0)
  call void @pbrt_material_bake(ptr %m6p, ptr null, i32 0)
  call void @pbrt_material_bake(ptr %m7p, ptr null, i32 0)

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

  ; Test fallback for ThinDielectric (slot 8) returns 0
  %fb_r = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 8, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 0, ptr %prep)
  %fb_ok = icmp eq i32 %fb_r, 0
  call void @c_check(i1 %fb_ok)

  ; Loop over slots 0..7 with reg=0 and reg=1
  br label %mat_loop
mat_loop:
  %mi = phi i32 [ 0, %setup_kinds ], [ %mi1, %mat_next ]
  %reg = phi i32 [ 0, %setup_kinds ], [ %reg1, %mat_next ]
  %ok_p = call i32 @pbrt_bsdf_prepare(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo, <4 x float> %lams, i32 %reg, ptr %prep)
  %is_p = icmp eq i32 %ok_p, 1
  call void @c_check(i1 %is_p)

  ; 1. f_and_pdf bit-exact
  %f_ref = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 0, i32 %reg, ptr %p_ref)
  %f_got = call <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %lams, i32 0, ptr %p_got)
  call void @chk_spec4_eq(<4 x float> %f_got, <4 x float> %f_ref)
  %pr0 = load float, ptr %p_ref, align 4
  %pg0 = load float, ptr %p_got, align 4
  %pdf_ref = call float @pbrt_bsdf_pdf_diff_reg(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, i32 %reg)
  %pdf_got = call float @pbrt_bsdf_prepared_pdf(ptr %prep, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %lams)
  %pr_def = fcmp olt float %pr0, 0.0
  %pr_exp = select i1 %pr_def, float %pdf_ref, float %pr0
  call void @chk_f32_eq(float %pg0, float %pr_exp)
  call void @chk_f32_eq(float %pdf_got, float %pdf_ref)

  ; 2. sample bit-exact
  %bs_ref = call %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr %mats, i32 %mi, ptr null, %struct.Vec3f %p, i32 0, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo, float 0.375, %struct.Vec2f %u, <4 x float> %lams, i32 0, i32 %reg)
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
  br label %mat_next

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
  ; Media (n=0): both equal => 0.5 / 0.5
  %am0 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 0)
  %am1 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f zeroinitializer, i32 1)
  %dam0 = fsub float %am0, 0.5
  %adam0 = call float @llvm.fabs.f32(float %dam0)
  %ok_am0 = fcmp olt float %adam0, 0x3F1A36E2E0000000
  %dam1 = fsub float %am1, 0.5
  %adam1 = call float @llvm.fabs.f32(float %dam1)
  %ok_am1 = fcmp olt float %adam1, 0x3F1A36E2E0000000
  call void @c_check(i1 %ok_am0)
  call void @c_check(i1 %ok_am1)
  ; Surface n=(0,1,0): light 0 directly overhead => 1.0, light 1 at horizon => 0.0
  %ay0 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %ny, i32 0)
  %ay1 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %ny, i32 1)
  %day0 = fsub float %ay0, 1.0
  %aday0 = call float @llvm.fabs.f32(float %day0)
  %ok_ay0 = fcmp olt float %aday0, 0x3F1A36E2E0000000
  %ok_ay1 = fcmp oeq float %ay1, 0.0
  call void @c_check(i1 %ok_ay0)
  call void @c_check(i1 %ok_ay1)
  ; Surface n=(1,0,0): light 0 at horizon => 0.0, light 1 directly overhead => 1.0
  %ax0 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %nx, i32 0)
  %ax1 = call float @pbrt_light_sampler_pmf(ptr %ls_a, %struct.Vec3f %origin, %struct.Vec3f %nx, i32 1)
  %ok_ax0 = fcmp oeq float %ax0, 0.0
  %dax1 = fsub float %ax1, 1.0
  %adax1 = call float @llvm.fabs.f32(float %dax1)
  %ok_ax1 = fcmp olt float %adax1, 0x3F1A36E2E0000000
  call void @c_check(i1 %ok_ax0)
  call void @c_check(i1 %ok_ax1)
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
  %ok_qf5 = fcmp olt float %adqf5, 0x3F1A36E2E0000000
  %sf01 = fadd float %qf0, %qf1
  %sf23 = fadd float %qf2, %qf3
  %sf45 = fadd float %qf4, %qf5
  %sf03 = fadd float %sf01, %sf23
  %sf_tot = fadd float %sf03, %sf45
  %dsf = fsub float %sf_tot, 1.0
  %adsf = call float @llvm.fabs.f32(float %dsf)
  %ok_sf = fcmp olt float %adsf, 0x3F1A36E2E0000000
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
  %ok_sb = fcmp olt float %adsb, 0x3F1A36E2E0000000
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
  %ok_sp_f1 = fcmp olt float %adf_sp, 0x3F1A36E2E0000000
  %ok_sp_f = and i1 %ok_sp_f0, %ok_sp_f1
  call void @c_check(i1 %ok_sp_f)
  %id_b = call i32 @pbrt_light_sampler_sample(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, float %su, ptr %pmf_out)
  %sp_b = load float, ptr %pmf_out, align 4
  %pb_ref = call float @pbrt_light_sampler_pmf(ptr %ls_b, %struct.Vec3f %p_back, %struct.Vec3f zeroinitializer, i32 %id_b)
  %db_sp = fsub float %sp_b, %pb_ref
  %adb_sp = call float @llvm.fabs.f32(float %db_sp)
  %ok_sp_b0 = icmp sge i32 %id_b, 0
  %ok_sp_b1 = fcmp olt float %adb_sp, 0x3F1A36E2E0000000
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

define dso_local void @test_core_all() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  call void @test_tri_zero_plane()
  call void @test_bvh()
  call void @test_compact_meshes()
  call void @test_bsdf_all6()
  call void @test_samplers()
  call void @test_film_filter()
  call void @test_parser_path_e2e()
  call void @test_reg_deep_bvh()
  call void @test_mbvh8_stack_growth()
  call void @test_reg_lightbvh_depth32()
  call void @test_reg_coated_thick0()
  call void @test_reg_stratified_2d()
  call void @test_reg_accuracy_parity()
  call void @test_specular_differentials()
  call void @test_reg_parser_556_robust()
  call void @test_sobol_sampler_simd8()
  call void @test_prepared_bsdf_parity()
  call void @test_lightbvh_full_importance()
  ret void
}
