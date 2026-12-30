; tests/test_phase5.ll -- Phase 5 unit & integration tests:
;   Analytic shapes (Sphere, Disk, Cylinder), cubic Bezier Curve intersection,
;   HairBxDF (Marschner/Chiang f/pdf/sample), Participating Media (Homogeneous,
;   UniformGrid + Blackbody + DDA majorant, RGBGrid), VolPath & --wavefront parity.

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
%struct.PbrtShape = type {
  i32, %struct.Transform,
  float, float, float, float, float, float,
  ptr, i32, i32, i32, i32, i32, i32
}
%struct.PbrtCurve = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32, ptr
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
%struct.MajorantIter = type {
  i32, i32, float, float, <4 x float>, ptr,
  [3 x float], [3 x float], [3 x i32], [3 x i32], [3 x i32]
}
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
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
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
}
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
%struct.PbrtNanoVDBGrid = type {
  ptr, i64, i64, i32, i32, i32, float, [9 x float], [3 x float], i64, ptr, i32, i32
}
%struct.PbrtNanoVDBAccessor = type {
  ptr, i32, i32, i32, i32, i32, i32, i32, i32, i32, i32, i64, i64, i64
}

declare void @lml_test_record(ptr, i32)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @pbrt_colorspace_init_builtins()
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare void @pbrt_xform_identity(ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare void @pbrt_xform_rotate_deg(float, %struct.Vec3f, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f)
declare void @pbrt_light_preprocess(ptr, ptr, %struct.Bounds3f)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare void @pbrt_light_free(ptr)
declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare i32 @pbrt_nanovdb_read_mem(ptr, i64, ptr, ptr)
declare void @pbrt_nanovdb_free(ptr)
declare void @pbrt_nanovdb_accessor_init(ptr, ptr)
declare float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr, %struct.Vec3f)
declare %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare float @pbrt_spec_avg(<4 x float>)

declare %struct.Bounds3f @pbrt_shape_bounds(ptr)
declare float @pbrt_shape_area(ptr)
declare %struct.Ray @pbrt_spawn_ray(ptr, %struct.Vec3f) memory(read)
declare i32 @pbrt_shape_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_shape_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)

declare %struct.Bounds3f @pbrt_curve_bounds(ptr)
declare i32 @pbrt_curve_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_curve_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float)

declare <4 x float> @pbrt_bsdf_f_ex(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_bsdf_pdf_ex(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>)
declare float @pbrt_hair_np_eval(float, i32, float, float, float, float)

declare void @pbrt_medium_build_majorant(ptr)
declare void @pbrt_medium_free(ptr)
declare %struct.MediumProps @pbrt_medium_sample_point(ptr, %struct.Vec3f, <4 x float>)
declare void @pbrt_medium_iter_init(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr)
declare %struct.MajorantSeg @pbrt_medium_iter_next(ptr)

declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare i32 @test_write_scene(ptr, ptr)
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_scene_finalize(ptr)
declare void @pbrt_render_volpath_film(ptr)
declare void @pbrt_render_wavefront_film(ptr)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)

@g_p5_name = internal global ptr null, align 8
@g_p5_ok = internal global i32 1, align 4

@n_p5_1 = private unnamed_addr constant [32 x i8] c"phase5/shapes_sphere_disk_cylin\00", align 1
@n_p5_2 = private unnamed_addr constant [29 x i8] c"phase5/curve_bezier_cylinder\00", align 1
@n_p5_3 = private unnamed_addr constant [27 x i8] c"phase5/hair_bxdf_eval_samp\00", align 1
@n_p5_4 = private unnamed_addr constant [31 x i8] c"phase5/media_homo_grid_dda_maj\00", align 1
@n_p5_5 = private unnamed_addr constant [31 x i8] c"phase5/volpath_wavefront_e2e_8\00", align 1
@n_p5_6 = private unnamed_addr constant [34 x i8] c"phase5/reg_media_zerodir_nulldens\00", align 1
@n_p5_7 = private unnamed_addr constant [23 x i8] c"phase5/reg_hair_np_inf\00", align 1
@n_p5_8 = private unnamed_addr constant [25 x i8] c"phase5/grid_boundary_dda\00", align 1
@n_p5_9 = private unnamed_addr constant [32 x i8] c"phase5/nanovdb_equal_area_light\00", align 1
@s_nvdb_dens = private unnamed_addr constant [8 x i8] c"density\00", align 1
@g_nvdb_fix = private unnamed_addr constant [695 x i8] c"\4E\61\6E\6F\56\44\42\30\00\00\00\04\01\00\01\00\20\B0\04\00\00\00\00\00\EF\01\00\00\00\00\00\00\18\02\08\6C\5A\08\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\08\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\64\65\6E\73\69\74\79\00\E7\01\00\00\00\00\00\00\78\DA\ED\DA\31\4E\C3\30\14\00\50\07\55\32\57\60\EB\11\90\32\13\5B\88\11\31\A2\8E\B0\64\84\2B\30\70\89\74\CA\11\38\48\7B\26\08\02\A9\AE\48\28\94\05\B5\EF\49\5F\76\F2\A5\6F\E5\C7\DE\7C\73\FF\F0\78\7B\75\79\1E\46\54\43\CC\5F\66\81\9F\7A\4A\BF\7B\3E\34\8B\3C\3E\7E\75\F2\B9\BF\F6\95\77\E4\4F\47\DE\C5\22\B6\D7\EE\77\95\0B\77\C5\99\18\56\1F\FD\8F\65\7D\00\00\00\E0\78\54\5A\00\00\00\00\47\62\FA\7E\41\9E\BB\5F\03\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\4C\8B\45\C0\BB\4A\0B\08\7D\9E\CA\E4\67\DD\01\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\80\52\8C\31\BC\FE\D1\47\A5\3E\6F\AA\96\73\D8\CF\7A\B5\BA\A8\EB\3A\4D\E5\97\5D\D7\B4\6D\9B\0E\F7\FB\AF\9B\65\77\96\BE\C9\A7\A1\47\8D\9D\02\FC\17\6F\4E\8F\5D\A7", align 8

@s_vol_path = private unnamed_addr constant [35 x i8] c"build/test_tmp/pbrt_ll_p5_vol.pbrt\00", align 1
@s_vol_scene = private unnamed_addr constant [656 x i8] c"LookAt 0 0 4  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 45\0ASampler \22zsobol\22 \22integer pixelsamples\22 16\0AIntegrator \22volpath\22 \22integer maxdepth\22 4\0AFilm \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 8\0AWorldBegin\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_a\22 [ 0.1 0.1 0.1 ] \22rgb sigma_s\22 [ 0.8 0.8 0.8 ] \22float g\22 0.2\0ALightSource \22point\22 \22point3 from\22 [ 0 2 2 ] \22rgb I\22 [ 30 30 30 ]\0AAttributeBegin\0A  Material \22interface\22\0A  MediumInterface \22fog\22 \22\22\0A  Shape \22sphere\22 \22float radius\22 1.2\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.7 0.7 0.7 ]\0A  Translate 0 0 -2\0A  Shape \22disk\22 \22float radius\22 4\0AAttributeEnd\0A\00", align 1

define internal void @p5_begin(ptr %name) nounwind {
entry:
  store ptr %name, ptr @g_p5_name, align 8
  store i32 1, ptr @g_p5_ok, align 4
  ret void
}

define internal void @p5_chk(i1 %cond) nounwind {
entry:
  br i1 %cond, label %ok, label %bad
bad:
  store i32 0, ptr @g_p5_ok, align 4
  br label %ok
ok:
  ret void
}

define internal void @p5_end() nounwind {
entry:
  %n = load ptr, ptr @g_p5_name, align 8
  %ok = load i32, ptr @g_p5_ok, align 4
  call void @lml_test_record(ptr %n, i32 %ok)
  ret void
}

; ============================================================================
; Test 1: Analytic Shapes (Sphere, Disk, Cylinder)
; ============================================================================

define internal void @test_p5_shapes() nounwind {
entry:
  %sh = alloca %struct.PbrtShape, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  call void @p5_begin(ptr @n_p5_1)

  ; --- Sphere r=2 at origin ---
  %szp = getelementptr %struct.PbrtShape, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  call void @llvm.memset.p0.i64(ptr %sh, i8 0, i64 %sz, i1 false)
  %f0 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 5
  store i32 0, ptr %f0, align 4
  call void @pbrt_xform_identity(ptr %f1)
  store float 2.0, ptr %f2, align 4
  store float -2.0, ptr %f3, align 4
  store float 2.0, ptr %f4, align 4
  store float f0x40C90FDB, ptr %f5, align 4 ; 2*pi

  %theta_min = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 6
  store float f0x40490FDB, ptr %theta_min, align 4
  %ro_s = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %rd_s = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hs = call i32 @pbrt_shape_intersect(ptr %sh, i32 0, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 100.0, ptr %si)
  %hs_ok = icmp eq i32 %hs, 1
  call void @p5_chk(i1 %hs_ok)
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %ts = load float, ptr %tp, align 4
  %dts = fsub float %ts, 3.0
  %adts = call float @llvm.fabs.f32(float %dts)
  %ts_ok = fcmp olt float %adts, f0x3A83126F
  call void @p5_chk(i1 %ts_ok)

  ; Reference Sphere::Intersect and SpawnRay at the pole. A null-material
  ; boundary must propagate exactly the same two Point3fi intervals.
  %mat = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 9
  %area = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 10
  store i32 -1, ptr %mat, align 4
  store i32 -1, ptr %area, align 4
  %short = call i32 @pbrt_shape_intersect(ptr %sh, i32 0, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 3.0, ptr %si)
  %rejected = icmp eq i32 %short, 0
  call void @p5_chk(i1 %rejected)
  %boundary = call i32 @pbrt_shape_intersect(ptr %sh, i32 0, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 100.0, ptr %si)
  %bh = icmp eq i32 %boundary, 1
  call void @p5_chk(i1 %bh)
  %errp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1, i32 2
  %err = load float, ptr %errp, align 4
  %err_ok = fcmp oeq float %err, f0x35B80000
  call void @p5_chk(i1 %err_ok)
  %spawned = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %rd_s)
  %oz = extractvalue %struct.Ray %spawned, 0, 2
  %oz_ok = fcmp oeq float %oz, f0x3FFFFFF3
  call void @p5_chk(i1 %oz_ok)

  ; Miss ray
  %ro_m = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float 0.0, float 5.0)
  %hm = call i32 @pbrt_shape_intersect_p(ptr %sh, %struct.Vec3f %ro_m, %struct.Vec3f %rd_s, float 100.0)
  %hm_ok = icmp eq i32 %hm, 0
  call void @p5_chk(i1 %hm_ok)

  ; Sphere area = 4*pi*r^2 = 16*pi ~ 50.265
  %as = call float @pbrt_shape_area(ptr %sh)
  %das = fsub float %as, f0x42490FDB
  %adas = call float @llvm.fabs.f32(float %das)
  %as_ok = fcmp olt float %adas, 0.125
  call void @p5_chk(i1 %as_ok)

  ; A camera ray from bunny-cloud. A radial approximation of the interface
  ; normal changes the y offset from just above 1.5 ULP to just below it.
  %center = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -120.0, float -50.0)
  call void @pbrt_xform_translate(%struct.Vec3f %center, ptr %f1)
  store float 45.0, ptr %f2, align 4
  store float -45.0, ptr %f3, align 4
  store float 45.0, ptr %f4, align 4
  %oblique = call %struct.Vec3f @pbrt_vec3_make(float f0xBD7F8761, float f0xBF7EECFB, float f0xBD89217E)
  %iface_hit = call i32 @pbrt_shape_intersect(ptr %sh, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f %oblique, float 200.0, ptr %si)
  %iface_ok = icmp eq i32 %iface_hit, 1
  call void @p5_chk(i1 %iface_ok)
  %iface_nyp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3, i32 1
  %iface_ny = load float, ptr %iface_nyp, align 4
  %normal_ok = fcmp oeq float %iface_ny, f0x3E8BEAB8
  call void @p5_chk(i1 %normal_ok)
  %iface_ray = call %struct.Ray @pbrt_spawn_ray(ptr %si, %struct.Vec3f %oblique)
  %iface_y = extractvalue %struct.Ray %iface_ray, 0, 1
  %origin_ok = fcmp oeq float %iface_y, f0xC2D767C1
  call void @p5_chk(i1 %origin_ok)
  call void @pbrt_xform_identity(ptr %f1)

  ; --- Disk radius=3, height=1, inner_r=0.5 ---
  store i32 1, ptr %f0, align 4
  store float 3.0, ptr %f2, align 4 ; p0: radius
  store float 1.0, ptr %f3, align 4 ; p1: height
  store float 0.5, ptr %f4, align 4 ; p2: innerRadius
  store float f0x40C90FDB, ptr %f5, align 4
  %ro_d = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 4.0)
  %hd = call i32 @pbrt_shape_intersect(ptr %sh, i32 1, %struct.Vec3f %ro_d, %struct.Vec3f %rd_s, float 100.0, ptr %si)
  %hd_ok = icmp eq i32 %hd, 1
  call void @p5_chk(i1 %hd_ok)
  %td = load float, ptr %tp, align 4
  %dtd = fsub float %td, 3.0
  %adtd = call float @llvm.fabs.f32(float %dtd)
  %td_ok = fcmp olt float %adtd, f0x3A83126F
  call void @p5_chk(i1 %td_ok)
  ; Inner hole miss
  %hd_hole = call i32 @pbrt_shape_intersect_p(ptr %sh, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 100.0)
  %hdh_ok = icmp eq i32 %hd_hole, 0
  call void @p5_chk(i1 %hdh_ok)

  ; A sector includes the center. The phi=0 tangent frame must be nonsingular.
  store float 2.0, ptr %f2, align 4
  store float 0.0, ptr %f4, align 4
  store float 1.0, ptr %f5, align 4
  %axis_p = call i32 @pbrt_shape_intersect_p(ptr %sh, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 100.0)
  %axis_p_ok = icmp eq i32 %axis_p, 1
  call void @p5_chk(i1 %axis_p_ok)
  %axis = call i32 @pbrt_shape_intersect(ptr %sh, i32 1, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 100.0, ptr %si)
  %axis_ok = icmp eq i32 %axis, 1
  call void @p5_chk(i1 %axis_ok)
  %axis_u_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7, i32 0
  %axis_u = load float, ptr %axis_u_ptr, align 4
  %axis_u_ok = fcmp oeq float %axis_u, 0.0
  call void @p5_chk(i1 %axis_u_ok)
  %axis_v_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7, i32 1
  %axis_v = load float, ptr %axis_v_ptr, align 4
  %axis_v_ok = fcmp oeq float %axis_v, 1.0
  call void @p5_chk(i1 %axis_v_ok)
  %axis_nz_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3, i32 2
  %axis_nz = load float, ptr %axis_nz_ptr, align 4
  %axis_nz_ok = fcmp oeq float %axis_nz, 1.0
  call void @p5_chk(i1 %axis_nz_ok)
  %axis_duy_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5, i32 1
  %axis_duy = load float, ptr %axis_duy_ptr, align 4
  %axis_duy_ok = fcmp oeq float %axis_duy, 2.0
  call void @p5_chk(i1 %axis_duy_ok)
  %axis_dvx_ptr = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 6, i32 0
  %axis_dvx = load float, ptr %axis_dvx_ptr, align 4
  %axis_dvx_ok = fcmp oeq float %axis_dvx, -2.0
  call void @p5_chk(i1 %axis_dvx_ok)

  ; --- Cylinder r=1, z=[-1, 1] ---
  store i32 2, ptr %f0, align 4
  store float 1.0, ptr %f2, align 4
  store float -1.0, ptr %f3, align 4
  store float 1.0, ptr %f4, align 4
  store float f0x40C90FDB, ptr %f5, align 4
  %ro_c = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 0.0, float 0.0)
  %rd_c = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 0.0, float 0.0)
  %hc = call i32 @pbrt_shape_intersect(ptr %sh, i32 2, %struct.Vec3f %ro_c, %struct.Vec3f %rd_c, float 100.0, ptr %si)
  %hc_ok = icmp eq i32 %hc, 1
  call void @p5_chk(i1 %hc_ok)
  %tc = load float, ptr %tp, align 4
  %dtc = fsub float %tc, 2.0
  %adtc = call float @llvm.fabs.f32(float %dtc)
  %tc_ok = fcmp olt float %adtc, f0x3A83126F
  call void @p5_chk(i1 %tc_ok)

  call void @p5_end()
  ret void
}

; ============================================================================
; Test 2: Cubic Bezier Cylinder Curve Intersection
; ============================================================================

@n_curve_scales = private unnamed_addr constant [28 x i8] c"phase5/curve_extreme_scales\00"
declare float @lml_next_float_down(float) nounwind memory(none)
declare float @pbrt_cpu_ldexpf(float, i32) nounwind memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f) nounwind memory(none)

define internal void @curve_close(float %value, float %expected) nounwind {
entry:
  %diff = fsub float %value, %expected
  %error = call float @llvm.fabs.f32(float %diff)
  %close = fcmp olt float %error, f0x3727C5AC
  call void @p5_chk(i1 %close)
  ret void
}

; Exercise the ray scale independently of the transverse extent and width.
; At a distant origin, adding one unit rounds back to that same origin.
define internal void @curve_check_scale(float %d, float %s, i1 %distant, float %height) nounwind {
entry:
  %cv = alloca %struct.PbrtCurve, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  %szp = getelementptr %struct.PbrtCurve, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  call void @llvm.memset.p0.i64(ptr %cv, i8 0, i64 %sz, i1 false)
  %twice = fmul float %d, 2.0
  %explicit = fcmp ogt float %height, 0.0
  %local_y = select i1 %explicit, float %height, float %twice
  %y = select i1 %distant, float 0.0, float %local_y
  %oy = select i1 %distant, float %d, float 0.0
  %dy = select i1 %distant, float -1.0, float %d
  %width = fmul float %s, 0.25
  %parameter = fdiv float %y, %d
  %expected = select i1 %distant, float %d, float %parameter
  %early = fmul float %expected, 0.5
  %late = fmul float %expected, 1.5
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %oy, float 0.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %dy, float 0.0)
  %miss = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %oy, float %width)
  %normal = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -1.0, float 0.0)
  %x0 = fmul float %s, -3.0
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float %x0, float %y, float 0.0)
  %x1 = fmul float %s, -1.0
  %p1 = call %struct.Vec3f @pbrt_vec3_make(float %x1, float %y, float 0.0)
  %x2 = fmul float %s, 1.0
  %p2 = call %struct.Vec3f @pbrt_vec3_make(float %x2, float %y, float 0.0)
  %x3 = fmul float %s, 3.0
  %p3 = call %struct.Vec3f @pbrt_vec3_make(float %x3, float %y, float 0.0)
  %c0 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 0
  store %struct.Vec3f %p0, ptr %c0, align 4
  %c1 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 1
  store %struct.Vec3f %p1, ptr %c1, align 4
  %c2 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 2
  store %struct.Vec3f %p2, ptr %c2, align 4
  %c3 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 3
  store %struct.Vec3f %p3, ptr %c3, align 4
  %c4 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 4
  store float %width, ptr %c4, align 4
  %c5 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 5
  store float %width, ptr %c5, align 4
  %c7 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 7
  store float 1.0, ptr %c7, align 4
  %c8 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 8
  store %struct.Vec3f %normal, ptr %c8, align 4
  %c9 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 9
  store %struct.Vec3f %normal, ptr %c9, align 4
  %type = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 12
  br label %loop
loop:
  %kind = phi i32 [ 0, %entry ], [ %next, %advance ]
  store i32 %kind, ptr %type, align 4
  %short = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f %ro, %struct.Vec3f %rd, float %early)
  %outside = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f %miss, %struct.Vec3f %rd, float %late)
  %inside = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f %ro, %struct.Vec3f %rd, float %late)
  %hit = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float %late, ptr %si)
  %h0 = icmp eq i32 %short, 0
  %h1 = icmp eq i32 %outside, 0
  %h2 = icmp eq i32 %inside, 1
  %h3 = icmp eq i32 %hit, 1
  call void @p5_chk(i1 %h0)
  call void @p5_chk(i1 %h1)
  call void @p5_chk(i1 %h2)
  call void @p5_chk(i1 %h3)
  br i1 %h3, label %check, label %advance
check:
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp, align 4
  %prev = call float @lml_next_float_down(float %t)
  %at = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f %ro, %struct.Vec3f %rd, float %t)
  %before = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f %ro, %struct.Vec3f %rd, float %prev)
  %at_ok = icmp eq i32 %at, 1
  %before_ok = icmp eq i32 %before, 0
  call void @p5_chk(i1 %at_ok)
  call void @p5_chk(i1 %before_ok)
  %ratio = fdiv float %t, %expected
  call void @curve_close(float %ratio, float 1.0)
  %uvp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %uv = load %struct.Vec2f, ptr %uvp, align 4
  %u = extractvalue %struct.Vec2f %uv, 0
  %v = extractvalue %struct.Vec2f %uv, 1
  call void @curve_close(float %u, float 0.5)
  call void @curve_close(float %v, float 0.5)
  %wp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %wo = load %struct.Vec3f, ptr %wp, align 4
  %wy = extractvalue %struct.Vec3f %wo, 1
  %sign = select i1 %distant, float 1.0, float -1.0
  call void @curve_close(float %wy, float %sign)
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %n = load %struct.Vec3f, ptr %np, align 4
  %normal_len = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  call void @curve_close(float %normal_len, float 1.0)
  %vp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 6
  %dv = load %struct.Vec3f, ptr %vp, align 4
  %z = extractvalue %struct.Vec3f %dv, 2
  %az = call float @llvm.fabs.f32(float %z)
  %normalized = fdiv float %az, %width
  call void @curve_close(float %normalized, float 1.0)
  br label %advance
advance:
  %next = add nuw nsw i32 %kind, 1
  %done = icmp eq i32 %next, 3
  br i1 %done, label %end, label %loop
end:
  ret void
}

define internal void @test_p5_curve_extreme() nounwind {
entry:
  call void @p5_begin(ptr @n_curve_scales)
  %large = call float @pbrt_cpu_ldexpf(float 1.0, i32 80)
  %small = fdiv float 1.0, %large
  call void @curve_check_scale(float 1.0, float 1.0, i1 false, float 0.0)
  call void @curve_check_scale(float %large, float 1.0, i1 false, float 0.0)
  call void @curve_check_scale(float %small, float 1.0, i1 false, float 0.0)
  call void @curve_check_scale(float %large, float %large, i1 false, float 0.0)
  call void @curve_check_scale(float %small, float %small, i1 false, float 0.0)
  call void @curve_check_scale(float %large, float 1.0, i1 true, float 0.0)
  %d1 = fmul float %large, 1.0625
  %d2 = fmul float %large, 2.3125
  %d3 = fdiv float %small, 1.625
  call void @curve_check_scale(float %d1, float 1.0, i1 false, float 1.015625)
  call void @curve_check_scale(float %d2, float 1.0, i1 false, float 1.21875)
  call void @curve_check_scale(float %d3, float 1.0, i1 false, float 1.0)
  call void @p5_end()
  ret void
}

define internal void @test_p5_curve() nounwind {
entry:
  %cv = alloca %struct.PbrtCurve, align 8
  %si = alloca %struct.SurfaceInteraction, align 16
  call void @p5_begin(ptr @n_p5_2)

  %szp = getelementptr %struct.PbrtCurve, ptr null, i64 1
  %sz = ptrtoint ptr %szp to i64
  call void @llvm.memset.p0.i64(ptr %cv, i8 0, i64 %sz, i1 false)
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -1.0, float 0.0)
  %p1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -0.25, float 0.0)
  %p2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.25, float 0.0)
  %p3 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %c0 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 0
  %c1 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 1
  %c2 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 2
  %c3 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 3
  %c4 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 4
  %c5 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 5
  %c6 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 6
  %c7 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 7
  %c12 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 12
  store %struct.Vec3f %p0, ptr %c0, align 4
  store %struct.Vec3f %p1, ptr %c1, align 4
  store %struct.Vec3f %p2, ptr %c2, align 4
  store %struct.Vec3f %p3, ptr %c3, align 4
  store float 0.25, ptr %c4, align 4
  store float 0.25, ptr %c5, align 4
  store float 0.0, ptr %c6, align 4
  store float 1.0, ptr %c7, align 4
  store i32 1, ptr %c12, align 4 ; Cylinder

  %bnd = call %struct.Bounds3f @pbrt_curve_bounds(ptr %cv)
  %bmax = extractvalue %struct.Bounds3f %bnd, 1
  %bmx = extractvalue %struct.Vec3f %bmax, 0
  %b_ok = fcmp oge float %bmx, 0.125
  call void @p5_chk(i1 %b_ok)

  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 3.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hit = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %h_ok = icmp eq i32 %hit, 1
  call void @p5_chk(i1 %h_ok)

  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %t = load float, ptr %tp, align 4
  ; Cylinder radius = 0.125 => hit at t ~ 2.875..3.0
  %t_ok0 = fcmp ogt float %t, 2.75
  %t_ok1 = fcmp olt float %t, 3.125
  %t_ok = and i1 %t_ok0, %t_ok1
  call void @p5_chk(i1 %t_ok)

  ; Tangent dpdu should point along +y
  %dup = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %du = load %struct.Vec3f, ptr %dup, align 4
  %duy = extractvalue %struct.Vec3f %du, 1
  %du_ok = fcmp ogt float %duy, 0.5
  call void @p5_chk(i1 %du_ok)

  ; Miss ray
  %rom = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 3.0)
  %hm = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f %rom, %struct.Vec3f %rd, float 100.0)
  %hm_ok = icmp eq i32 %hm, 0
  call void @p5_chk(i1 %hm_ok)

  ; Regression: zero-width cylinder & exact edge-on ribbon (hit_w == 0) must miss cleanly (no 0/0 NaN)
  store float 0.0, ptr %c4, align 4
  store float 0.0, ptr %c5, align 4
  %hzw = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %hzw_ok = icmp eq i32 %hzw, 0
  call void @p5_chk(i1 %hzw_ok)

  store float 0.25, ptr %c4, align 4
  store float 0.25, ptr %c5, align 4
  store i32 258, ptr %c12, align 4 ; Ribbon (2) | pre-blossomed (256)
  %c8 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 8
  %c9 = getelementptr %struct.PbrtCurve, ptr %cv, i64 0, i32 9
  %nx_v = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0) ; dot(N, rd) == 0
  store %struct.Vec3f %nx_v, ptr %c8, align 4
  store %struct.Vec3f %nx_v, ptr %c9, align 4
  %heo = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %heo_ok = icmp eq i32 %heo, 0
  call void @p5_chk(i1 %heo_ok)

  ; Regression (#568): Cylinder curve normal must tilt toward lit side (+y on upper half, -y on lower half)
  %hp0 = call %struct.Vec3f @pbrt_vec3_make(float -10.0, float 0.0, float 0.0)
  %hp1 = call %struct.Vec3f @pbrt_vec3_make(float -3.0, float 0.0, float 0.0)
  %hp2 = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 0.0, float 0.0)
  %hp3 = call %struct.Vec3f @pbrt_vec3_make(float 10.0, float 0.0, float 0.0)
  store %struct.Vec3f %hp0, ptr %c0, align 4
  store %struct.Vec3f %hp1, ptr %c1, align 4
  store %struct.Vec3f %hp2, ptr %c2, align 4
  store %struct.Vec3f %hp3, ptr %c3, align 4
  store float 2.0, ptr %c4, align 4
  store float 2.0, ptr %c5, align 4
  store float 0.0, ptr %c6, align 4
  store float 1.0, ptr %c7, align 4
  store i32 1, ptr %c12, align 4 ; Cylinder
  %nsp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  ; Upper half hit: y = +0.5 from +z -> FaceForward(ns, +z) must have ny > 0.25 and nz > 0
  %ro_top = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.5, float 10.0)
  %htop = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f %ro_top, %struct.Vec3f %rd, float 100.0, ptr %si)
  %htop_ok = icmp eq i32 %htop, 1
  call void @p5_chk(i1 %htop_ok)
  %ntop = load %struct.Vec3f, ptr %nsp, align 4
  %nty = extractvalue %struct.Vec3f %ntop, 1
  %ntz = extractvalue %struct.Vec3f %ntop, 2
  %nt_flip = fcmp olt float %ntz, 0.0
  %nty_neg = fneg float %nty
  %ntz_neg = fneg float %ntz
  %nty_ff = select i1 %nt_flip, float %nty_neg, float %nty
  %ntz_ff = select i1 %nt_flip, float %ntz_neg, float %ntz
  %nt_yok = fcmp ogt float %nty_ff, 0.25
  %nt_zok = fcmp ogt float %ntz_ff, 0.0
  call void @p5_chk(i1 %nt_yok)
  call void @p5_chk(i1 %nt_zok)
  ; Lower half hit: y = -0.5 from +z -> FaceForward(ns, +z) must have ny < -0.25 and nz > 0
  %ro_bot = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float -0.5, float 10.0)
  %hbot = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f %ro_bot, %struct.Vec3f %rd, float 100.0, ptr %si)
  %hbot_ok = icmp eq i32 %hbot, 1
  call void @p5_chk(i1 %hbot_ok)
  %nbot = load %struct.Vec3f, ptr %nsp, align 4
  %nby = extractvalue %struct.Vec3f %nbot, 1
  %nbz = extractvalue %struct.Vec3f %nbot, 2
  %nb_flip = fcmp olt float %nbz, 0.0
  %nby_neg = fneg float %nby
  %nbz_neg = fneg float %nbz
  %nby_ff = select i1 %nb_flip, float %nby_neg, float %nby
  %nbz_ff = select i1 %nb_flip, float %nbz_neg, float %nbz
  %nb_yok = fcmp olt float %nby_ff, -0.25
  %nb_zok = fcmp ogt float %nbz_ff, 0.0
  call void @p5_chk(i1 %nb_yok)
  call void @p5_chk(i1 %nb_zok)

  ; #265: v4 split [1/4,1/2], variable width, non-unit ray, parent tangent.
  store %struct.Vec3f { float f0xBF800000, float f0x00000000, float f0x00000000 }, ptr %c0, align 4
  store %struct.Vec3f { float f0xBECCCCCD, float f0x3EB33333, float f0x3E99999A }, ptr %c1, align 4
  store %struct.Vec3f { float f0x3ECCCCCD, float f0xBE4CCCCD, float f0xBDCCCCCD }, ptr %c2, align 4
  store %struct.Vec3f { float f0x3F800000, float f0x00000000, float f0x3E4CCCCD }, ptr %c3, align 4
  store float f0x3E800000, ptr %c4, align 4
  store float f0x3DA3D70A, ptr %c5, align 4
  store float f0x3E800000, ptr %c6, align 4
  store float f0x3F000000, ptr %c7, align 4
  store i32 1, ptr %c12, align 4
  %split.hit = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f { float f0xBEBD70A4, float f0x3E0F5C29, float f0xBFC00000 }, %struct.Vec3f { float f0x3E2E147B, float f0xBDA3D70A, float f0x3F99999A }, float 10.0, ptr %si)
  %split.ok = icmp eq i32 %split.hit, 1
  call void @p5_chk(i1 %split.ok)
  %split.t = load float, ptr %tp, align 4
  %split.du = load float, ptr %dup, align 4
  %split.t.ok = fcmp oeq float %split.t, f0x3FAB60D1
  call void @p5_chk(i1 %split.t.ok)
  %split.prev = call float @lml_next_float_down(float %split.t)
  %split.at = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f { float f0xBEBD70A4, float f0x3E0F5C29, float f0xBFC00000 }, %struct.Vec3f { float f0x3E2E147B, float f0xBDA3D70A, float f0x3F99999A }, float %split.t)
  %split.before = call i32 @pbrt_curve_intersect_p(ptr %cv, %struct.Vec3f { float f0xBEBD70A4, float f0x3E0F5C29, float f0xBFC00000 }, %struct.Vec3f { float f0x3E2E147B, float f0xBDA3D70A, float f0x3F99999A }, float %split.prev)
  %split.at.ok = icmp eq i32 %split.at, 1
  %split.before.ok = icmp eq i32 %split.before, 0
  call void @p5_chk(i1 %split.at.ok)
  call void @p5_chk(i1 %split.before.ok)
  %split.du.ok = fcmp oeq float %split.du, f0x40060F52
  call void @p5_chk(i1 %split.du.ok)
  %split.errp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 1
  %split.err = load float, ptr %split.errp, align 4
  %split.err.ok = fcmp oeq float %split.err, f0x3E348BA0
  call void @p5_chk(i1 %split.err.ok)
  %split.eyp = getelementptr %struct.Vec3f, ptr %split.errp, i64 0, i32 1
  %split.ey = load float, ptr %split.eyp, align 4
  %split.ey.ok = fcmp oeq float %split.ey, f0x3E348B9D
  call void @p5_chk(i1 %split.ey.ok)
  ; Move the ray by 1/256 in y. Normalizing the rotation axis with a
  ; contracted dot product changes the v4 cylinder normal at this sample.
  %rot.hit = call i32 @pbrt_curve_intersect(ptr %cv, i32 0, %struct.Vec3f { float f0xBEBD70A4, float f0x3E135C29, float f0xBFC00000 }, %struct.Vec3f { float f0x3E2E147B, float f0xBDA3D70A, float f0x3F99999A }, float 10.0, ptr %si)
  %rot.found = icmp eq i32 %rot.hit, 1
  call void @p5_chk(i1 %rot.found)
  %rot.n = load %struct.Vec3f, ptr %nsp, align 4
  %rot.nz = extractvalue %struct.Vec3f %rot.n, 2
  %rot.ok = fcmp oeq float %rot.nz, f0x3F3716D8
  call void @p5_chk(i1 %rot.ok)
  call void @p5_end()
  ret void
}

; ============================================================================
; Test 3: HairBxDF Eval / PDF / Sample
; ============================================================================

define internal void @check_hair_lobe(ptr %mat, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, float %eval, float %density) nounwind {
entry:
  %pdf = call float @pbrt_bsdf_pdf_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %f = call <4 x float> @pbrt_bsdf_f_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  %value = extractelement <4 x float> %f, i32 0
  %fr = fdiv float %value, %eval
  %pr = fdiv float %pdf, %density
  %df = fsub float %fr, 1.0
  %dp = fsub float %pr, 1.0
  %af = call float @llvm.fabs.f32(float %df)
  %ap = call float @llvm.fabs.f32(float %dp)
  %fok = fcmp olt float %af, f0x360637BD
  %pok = fcmp olt float %ap, f0x360637BD
  call void @p5_chk(i1 %fok)
  call void @p5_chk(i1 %pok)
  ret void
}

define internal void @test_p5_hair() nounwind {
entry:
  %mat = alloca %struct.PbrtMaterial, align 8
  call void @p5_begin(ptr @n_p5_3)
  call void @pbrt_colorspace_init_builtins()

  %mszp = getelementptr %struct.PbrtMaterial, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %mat, i8 0, i64 %msz, i1 false)
  %m0 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 0
  %m4 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  %m7 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %m8 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %m9 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %m10 = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 10
  store i32 7, ptr %m0, align 4 ; Hair
  %sig_a = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.5, float 0.75)
  store %struct.Vec3f %sig_a, ptr %m4, align 4
  store float 0.25, ptr %m7, align 4 ; beta_m
  store float 0.25, ptr %m8, align 4 ; beta_n
  store float 1.5, ptr %m9, align 4  ; eta
  store float 2.0, ptr %m10, align 4 ; alpha deg

  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %dpdu = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %uv0 = insertvalue %struct.Vec2f poison, float 0.5, 0
  %uv = insertvalue %struct.Vec2f %uv0, float 0.5, 1
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.25, float 1.0)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %u0 = insertvalue %struct.Vec2f poison, float 0.375, 0
  %u = insertvalue %struct.Vec2f %u0, float 0.625, 1

  %bs = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, float 0.5, %struct.Vec2f %u, <4 x float> %lams)
  %bf = extractvalue %struct.BSDFSample %bs, 0
  %bwi = extractvalue %struct.BSDFSample %bs, 1
  %bpdf = extractvalue %struct.BSDFSample %bs, 2
  %bfl = extractvalue %struct.BSDFSample %bs, 3

  %ok1 = icmp ne i32 %bfl, 0
  %ok2 = fcmp ogt float %bpdf, 0.0
  %favg = call float @pbrt_spec_avg(<4 x float> %bf)
  %ok3 = fcmp ogt float %favg, 0.0
  call void @p5_chk(i1 %ok1)
  call void @p5_chk(i1 %ok2)
  call void @p5_chk(i1 %ok3)

  ; Verify pdf_ex and f_ex match sampled values
  %pdf_chk = call float @pbrt_bsdf_pdf_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %bwi, <4 x float> %lams)
  %dp = fsub float %pdf_chk, %bpdf
  %adp = call float @llvm.fabs.f32(float %dp)
  %ok4 = fcmp olt float %adp, f0x3A83126F
  call void @p5_chk(i1 %ok4)

  %f_chk = call <4 x float> @pbrt_bsdf_f_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %bwi, <4 x float> %lams)
  %fc_avg = call float @pbrt_spec_avg(<4 x float> %f_chk)
  %df = fsub float %fc_avg, %favg
  %adf = call float @llvm.fabs.f32(float %df)
  %ok5 = fcmp olt float %adf, f0x3A83126F
  call void @p5_chk(i1 %ok5)

  ; Reference v4 HairBxDF at h=0, no absorption, unmapped alpha=0.
  store %struct.Vec3f zeroinitializer, ptr %m4, align 4
  store float f0x3E99999A, ptr %m8, align 4
  store float f0x3FC66666, ptr %m9, align 4
  store float 0.0, ptr %m10, align 4
  %out = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float f0x3F19999A, float f0x3F4CCCCD)
  %in = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float f0xBF19999A, float f0xBF4CCCCD)
  store float f0x3C23D70A, ptr %m7, align 4
  call void @check_hair_lobe(ptr %mat, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %out, %struct.Vec3f %in, <4 x float> %lams, float f0x4384288E, float f0x43537417)
  store float f0x3E4CCCCD, ptr %m7, align 4
  call void @check_hair_lobe(ptr %mat, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %out, %struct.Vec3f %in, <4 x float> %lams, float f0x412E4FF3, float f0x410B7329)
  store float f0x3E99999A, ptr %m7, align 4
  call void @check_hair_lobe(ptr %mat, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %out, %struct.Vec3f %in, <4 x float> %lams, float f0x40D52122, float f0x40AA80E8)
  store float f0x3F19999A, ptr %m7, align 4
  call void @check_hair_lobe(ptr %mat, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %out, %struct.Vec3f %in, <4 x float> %lams, float f0x402D237A, float f0x400A82C8)
  store float f0x3F800000, ptr %m7, align 4
  call void @check_hair_lobe(ptr %mat, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %out, %struct.Vec3f %in, <4 x float> %lams, float f0x3F9B7E8D, float f0x3F78CA7C)

  ; v4 Sample_f, h = 0, sigma_a = 0.2, alpha = 2. A small change to
  ; the prefix sum moves the remapped sample within the residual lobe.
  %mode = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %sigma = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 5
  store i32 1, ptr %mode, align 4
  %grey = call %struct.Vec3f @pbrt_vec3_make(float f0x3E4CCCCD, float f0x3E4CCCCD, float f0x3E4CCCCD)
  store %struct.Vec3f %grey, ptr %sigma, align 4
  %params = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 2.0)
  store %struct.Vec3f %params, ptr %m4, align 4
  store float 0.25, ptr %m7, align 4
  %incident = call %struct.Vec3f @pbrt_vec3_make(float f0x3F19999A, float 0.0, float f0x3F4CCCCD)
  %tail = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %incident, float f0x3F7FBE77, %struct.Vec2f %u, <4 x float> %lams)
  %tail.wz = extractvalue %struct.BSDFSample %tail, 1, 2
  %tail.s = extractvalue %struct.BSDFSample %tail, 0
  %tail.f = extractelement <4 x float> %tail.s, i32 0
  %tail.pdf = extractvalue %struct.BSDFSample %tail, 2
  %tail.wz.error = fsub float %tail.wz, f0x3E8CF288
  %tail.wz.abs = call float @llvm.fabs.f32(float %tail.wz.error)
  %tail.wz.ok = fcmp olt float %tail.wz.abs, f0x3649539C
  call void @p5_chk(i1 %tail.wz.ok)
  %tail.f.error = fsub float %tail.f, f0x3A3275AD
  %tail.f.abs = call float @llvm.fabs.f32(float %tail.f.error)
  %tail.f.ok = fcmp olt float %tail.f.abs, f0x3089705F
  call void @p5_chk(i1 %tail.f.ok)
  %tail.pdf.error = fsub float %tail.pdf, f0x39961EAF
  %tail.pdf.abs = call float @llvm.fabs.f32(float %tail.pdf.error)
  %tail.pdf.ok = fcmp olt float %tail.pdf.abs, f0x3009705F
  call void @p5_chk(i1 %tail.pdf.ok)

  ; v4 CPU, h = 27/32. Rounding asin too early moves the sampled azimuth.
  %off = insertvalue %struct.Vec2f %uv, float 0.921875, 1
  %angled = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %off, %struct.Vec3f %incident, float 0.75, %struct.Vec2f %u, <4 x float> %lams)
  %angled.z = extractvalue %struct.BSDFSample %angled, 1, 2
  %angled.diff = fsub float %angled.z, f0xBEE38C7B
  %angled.abs = call float @llvm.fabs.f32(float %angled.diff)
  %angled.ok = fcmp olt float %angled.abs, f0x33000000
  call void @p5_chk(i1 %angled.ok)

  ; v4 CPU, beta_m = beta_n = 1/2. u.x = 307/8192 exercises log in Mp.
  store float 0.5, ptr %m7, align 4
  store float 0.5, ptr %m8, align 4
  %lu = insertvalue %struct.Vec2f %u, float 0.0374755859375, 0
  %along = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %incident, float 0.5, %struct.Vec2f %lu, <4 x float> %lams)
  %along.x = extractvalue %struct.BSDFSample %along, 1, 0
  %along.diff = fsub float %along.x, f0xBF55A8EE
  %along.abs = call float @llvm.fabs.f32(float %along.diff)
  %along.ok = fcmp olt float %along.abs, f0x33800000
  call void @p5_chk(i1 %along.ok)
  call void @p5_end()
  ret void
}

; ============================================================================
; Test 4: Participating Media (Homogeneous + UniformGrid DDA + Blackbody)
; ============================================================================

define internal void @test_p5_media() nounwind {
entry:
  %med = alloca %struct.PbrtMedium, align 16
  %iter = alloca %struct.MajorantIter, align 16
  call void @p5_begin(ptr @n_p5_4)
  call void @pbrt_colorspace_init_builtins()

  %mszp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %msz, i1 false)
  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 8
  %f10 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %f15 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 15
  %f21 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 21

  ; UniformGrid 2x2x2 over [0,1]^3 with density=1.0, temp=1.0 * 2000K
  store i32 1, ptr %f0, align 4
  call void @pbrt_xform_identity(ptr %f1)
  %bp0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %bp1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bp0, 0
  %bnd = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %bp1, 1
  store %struct.Bounds3f %bnd, ptr %f2, align 4
  %sa = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %ss = call %struct.Vec3f @pbrt_vec3_make(float 1.5, float 1.5, float 1.5)
  store %struct.Vec3f %sa, ptr %f3, align 4
  store %struct.Vec3f %ss, ptr %f4, align 4
  store float 2.0, ptr %f6, align 4
  store float 1.0, ptr %f7, align 4
  store float 0.25, ptr %f8, align 4
  store float 2000.0, ptr %f10, align 4
  store i32 2, ptr %f11, align 4
  store i32 2, ptr %f12, align 4
  store i32 2, ptr %f13, align 4
  store i32 1, ptr %f21, align 4

  %dg = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([8 x float], ptr null, i32 1) to i64))
  %tg = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([8 x float], ptr null, i32 1) to i64))
  br label %fill_g
fill_g:
  %gi = phi i64 [ 0, %entry ], [ %gi1, %fill_g ]
  %dp = getelementptr float, ptr %dg, i64 %gi
  %tp = getelementptr float, ptr %tg, i64 %gi
  store float 1.0, ptr %dp, align 4
  store float 1.0, ptr %tp, align 4
  %gi1 = add i64 %gi, 1
  %gm = icmp slt i64 %gi1, 8
  br i1 %gm, label %fill_g, label %aft_fill

aft_fill:
  store ptr %dg, ptr %f14, align 8
  store ptr %tg, ptr %f15, align 8
  call void @pbrt_medium_build_majorant(ptr %med)

  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %pc = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %mp = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %pc, <4 x float> %lams)
  %sa_v = extractvalue %struct.MediumProps %mp, 0
  %ss_v = extractvalue %struct.MediumProps %mp, 1
  %le_v = extractvalue %struct.MediumProps %mp, 2
  %sa_a = call float @pbrt_spec_avg(<4 x float> %sa_v)
  %ss_a = call float @pbrt_spec_avg(<4 x float> %ss_v)
  %le_a = call float @pbrt_spec_avg(<4 x float> %le_v)
  ; sa ~ 1.0, ss ~ 3.0, le > 0
  %ok1 = fcmp ogt float %sa_a, 0.75
  %ok2 = fcmp ogt float %ss_a, 2.5
  %ok3 = fcmp ogt float %le_a, 0.0
  call void @p5_chk(i1 %ok1)
  call void @p5_chk(i1 %ok2)
  call void @p5_chk(i1 %ok3)

  ; DDA traversal across [0,1]^3 along +x should cover total length 1.0
  %ro = call %struct.Vec3f @pbrt_vec3_make(float -0.5, float 0.5, float 0.5)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, <4 x float> %lams, ptr %iter)
  br label %dda_l
dda_l:
  %tot_dt = phi float [ 0.0, %aft_fill ], [ %tot_dt1, %dda_step ]
  %nseg = phi i32 [ 0, %aft_fill ], [ %nseg1, %dda_step ]
  %seg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %st0 = extractvalue %struct.MajorantSeg %seg, 0
  %st1 = extractvalue %struct.MajorantSeg %seg, 1
  %sv = extractvalue %struct.MajorantSeg %seg, 3
  %sok = icmp ne i32 %sv, 0
  br i1 %sok, label %dda_step, label %dda_done
dda_step:
  %dt = fsub float %st1, %st0
  %tot_dt1 = fadd float %tot_dt, %dt
  %nseg1 = add i32 %nseg, 1
  br label %dda_l
dda_done:
  %ok4 = icmp eq i32 %nseg, 16
  %ddt = fsub float %tot_dt, 1.0
  %addt = call float @llvm.fabs.f32(float %ddt)
  %ok5 = fcmp olt float %addt, f0x3A83126F
  call void @p5_chk(i1 %ok4)
  call void @p5_chk(i1 %ok5)

  call void @pbrt_medium_free(ptr %med)
  call void @p5_end()
  ret void
}

; ============================================================================
; A one-bit change in the first scattering point alters the next ray.
; No surfaces or area lights: test the actual VolPath call site in isolation.
declare %struct.Vec3f @pbrt_ray_at(%struct.Vec3f, %struct.Vec3f, float) memory(none)
@n_p5_point = private unnamed_addr constant [28 x i8] c"phase5/second_scatter_point\00", align 1

; Second fog_neutral event, with a nonzero origin. Hash the same point
; as the CPU's o + d * t, rounding the displacement before the sum.
define internal void @test_p5_point() nounwind {
entry:
  call void @p5_begin(ptr @n_p5_point)
  %p = call %struct.Vec3f @pbrt_ray_at(%struct.Vec3f { float f0xBEF921BC, float f0xBF1D894D, float f0x3FC27AFD }, %struct.Vec3f { float f0xBF6413B7, float f0xBE792B1F, float f0xBEC45506 }, float f0x40739B5B)
  %x = extractvalue %struct.Vec3f %p, 0
  %dx = fmul float f0xBF6413B7, f0x40739B5B
  %refx = fadd float f0xBEF921BC, %dx
  %okx = fcmp oeq float %x, %refx
  call void @p5_chk(i1 %okx)
  %y = extractvalue %struct.Vec3f %p, 1
  %dy = fmul float f0xBE792B1F, f0x40739B5B
  %refy = fadd float f0xBF1D894D, %dy
  %oky = fcmp oeq float %y, %refy
  call void @p5_chk(i1 %oky)
  %z = extractvalue %struct.Vec3f %p, 2
  %dz = fmul float f0xBEC45506, f0x40739B5B
  %refz = fadd float f0x3FC27AFD, %dz
  %okz = fcmp oeq float %z, %refz
  call void @p5_chk(i1 %okz)
  call void @p5_end()
  ret void
}

@n_p5_scatter = private unnamed_addr constant [28 x i8] c"phase5/medium_first_scatter\00", align 1
@s_p5_scatter = private unnamed_addr constant [482 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 24 \22integer yresolution\22 16\0ALookAt 0 1.6 -5  0 0.95 0.5  0 1 0\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_s\22 [0.15 0.15 0.15] \22rgb sigma_a\22 [0.10 0.10 0.10]\0AMediumInterface \22fog\22 \22fog\22\0ACamera \22perspective\22 \22float fov\22 36\0ASampler \22sobol\22 \22integer pixelsamples\22 32\0AIntegrator \22volpath\22 \22integer maxdepth\22 1\0AWorldBegin\0AMediumInterface \22fog\22 \22fog\22\0ALightSource \22point\22 \22point3 from\22 [-0.5 4 0] \22rgb I\22 [22 21 20]\0A\00", align 1

@n_p5_sss_filter = private unnamed_addr constant [25 x i8] c"phase5/subsurface_filter\00", align 1
@s_p5_sss_filter = private unnamed_addr constant [522 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 16 \22integer yresolution\22 16\0ALookAt 0 0 -4 0 0 0 0 1 0\0ACamera \22perspective\22 \22float fov\22 35\0AIntegrator \22volpath\22 \22integer maxdepth\22 1\0ASampler \22halton\22 \22integer pixelsamples\22 1\0AWorldBegin\0ALightSource \22infinite\22 \22rgb L\22 [1 1 1]\0ATexture \22skin\22 \22spectrum\22 \22checkerboard\22 \22float uscale\22 128 \22float vscale\22 128 \22rgb tex1\22 [.125 .125 .125] \22rgb tex2\22 [.875 .875 .875]\0AMaterial \22subsurface\22 \22texture reflectance\22 \22skin\22 \22rgb mfp\22 [.04 .04 .04] \22float eta\22 1.33\0AShape \22sphere\22\0A\00", align 1
@n_p5_tri_cpu = private unnamed_addr constant [27 x i8] c"phase5/triangle_shadow_cpu\00", align 1
@n_p5_tri_shadow = private unnamed_addr constant [30 x i8] c"phase5/medium_triangle_shadow\00", align 1
@s_p5_tri_shadow = private unnamed_addr constant [601 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 24 \22integer yresolution\22 16\0ALookAt 0 1.6 -5  0 0.95 0.5  0 1 0\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_s\22 [0.10 0.15 0.2] \22rgb sigma_a\22 [0.15 0.10 0.05]\0AMediumInterface \22fog\22 \22fog\22\0ACamera \22perspective\22 \22float fov\22 36\0ASampler \22sobol\22 \22integer pixelsamples\22 32\0AIntegrator \22volpath\22 \22integer maxdepth\22 1\0AWorldBegin\0AMediumInterface \22fog\22 \22fog\22\0AAttributeBegin\0A    AreaLightSource \22diffuse\22 \22rgb L\22 [12 10 8] \22bool twosided\22 true\0A    Shape \22trianglemesh\22 \22point3 P\22 [-2 4 -1  1 4 -1  1 4 1] \22integer indices\22 [0 1 2]\0AAttributeEnd\0A\00", align 1

; Fixed pixel and wavelength samples keep the light ray constant. An
; empty interface precedes the first real surface at direct-light depth 0.
@n_p5_wf_shadow = private unnamed_addr constant [31 x i8] c"phase5/wavefront_shadow_stream\00", align 1
@s_p5_wf_shadow = private unnamed_addr constant [651 x i8] c"Film \22rgb\22 \22bool savefp16\22 false \22integer xresolution\22 19 \22integer yresolution\22 13\0APixelFilter \22box\22\0ALookAt 0 0 0  0 0 1  0 1 0\0AMakeNamedMedium \22fog\22 \22string type\22 \22homogeneous\22 \22rgb sigma_s\22 [0 0 0] \22rgb sigma_a\22 [0.25 0.25 0.25]\0ACamera \22perspective\22 \22float fov\22 24\0ASampler \22independent\22 \22integer pixelsamples\22 32\0AIntegrator \22volpath\22 \22integer maxdepth\22 1\0AWorldBegin\0AAttributeBegin\0AMaterial \22interface\22\0AShape \22disk\22 \22float height\22 0.5 \22float radius\22 8\0AAttributeEnd\0ALightSource \22point\22 \22point3 from\22 [0 0 1] \22rgb I\22 [30 30 30]\0AMediumInterface \22fog\22 \22\22\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.5 0.5 0.5]\0AShape \22disk\22 \22float height\22 3 \22float radius\22 8\0A\00", align 1

; CPU v4 uses the next two sampler dimensions to seed shadow tracking.
; Check the same pixels for point and triangle emitters in both precisions.
define internal void @check_p5_scatter(ptr %name, ptr %source, i64 %size, i1 %fixed_wavefront, i32 %spp, i32 %x, i32 %y, float %expected) nounwind {
entry:
  %scene = alloca %struct.PbrtScene, align 16
  %image = alloca %struct.PbrtImage, align 8
  call void @p5_begin(ptr %name)
  call void @pbrt_colorspace_init_builtins()
  call void @pbrt_scene_init(ptr %scene)
  %saved = call i32 @pbrt_write_entire_file(ptr @s_vol_path, ptr %source, i64 %size)
  %write_ok = icmp ne i32 %saved, 0
  br i1 %write_ok, label %parse, label %fail
parse:
  %parsed = call i32 @pbrt_parse_scene_file(ptr @s_vol_path, ptr %scene)
  %parsed_ok = icmp ne i32 %parsed, 0
  br i1 %parsed_ok, label %finish, label %fail
finish:
  %ready = call i32 @pbrt_scene_finalize(ptr %scene)
  %valid = icmp ne i32 %ready, 0
  br i1 %valid, label %render, label %fail
render:
  %sample_count = getelementptr inbounds %struct.PbrtScene, ptr %scene, i64 0, i32 3
  store i32 %spp, ptr %sample_count, align 4
  br i1 %fixed_wavefront, label %wavefront, label %cpu
wavefront:
  %seed = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 32
  %jitter = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 48
  store i32 11, ptr %seed, align 4
  %global_seed = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 50
  store i32 11, ptr %global_seed, align 4
  store i32 3, ptr %jitter, align 4
  call void @pbrt_render_wavefront_film(ptr %scene)
  br label %image_ready
cpu:
  call void @pbrt_render_volpath_film(ptr %scene)
  br label %image_ready
image_ready:
  %film = getelementptr %struct.PbrtScene, ptr %scene, i64 0, i32 1
  %got = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %image)
  %ok = icmp ne i32 %got, 0
  br i1 %ok, label %pixel, label %fail
pixel:
  %red = call float @lml_img_get_channel(ptr %image, i32 %x, i32 %y, i32 0, i32 3)
  %err = fsub float %red, %expected
  %abs = call float @llvm.fabs.f32(float %err)
  %close = fcmp olt float %abs, f0x3727C5AC
  call void @p5_chk(i1 %close)
  call void @lml_img_free(ptr %image)
  br label %done
fail:
  call void @p5_chk(i1 false)
  br label %done
done:
  call void @pbrt_scene_free(ptr %scene)
  call void @p5_end()
  ret void
}

; Test 5: End-to-end VolPath vs Wavefront parity on 8x8 foggy sphere scene
; ============================================================================

define internal float @img_avg_luma(ptr %img) nounwind {
entry:
  br label %yl
yl:
  %y = phi i32 [ 0, %entry ], [ %y1, %yn ]
  %sy = phi float [ 0.0, %entry ], [ %sx, %yn ]
  %yd = icmp sge i32 %y, 8
  br i1 %yd, label %done, label %xl
xl:
  %x = phi i32 [ 0, %yl ], [ %x1, %xs ]
  %sx = phi float [ %sy, %yl ], [ %sx1, %xs ]
  %xd = icmp sge i32 %x, 8
  br i1 %xd, label %yn, label %xs
xs:
  %r = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 3)
  %g = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 3)
  %b = call float @lml_img_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 3)
  %s0 = fadd float %r, %g
  %s1 = fadd float %s0, %b
  %sx1 = fadd float %sx, %s1
  %x1 = add i32 %x, 1
  br label %xl
yn:
  %y1 = add i32 %y, 1
  br label %yl
done:
  %avg = fdiv float %sy, 192.0
  ret float %avg
}

define internal void @test_p5_volpath_wf() nounwind {
entry:
  %sc1 = alloca %struct.PbrtScene, align 16
  %sc2 = alloca %struct.PbrtScene, align 16
  %im1 = alloca %struct.PbrtImage, align 8
  %im2 = alloca %struct.PbrtImage, align 8
  call void @p5_begin(ptr @n_p5_5)
  call void @pbrt_colorspace_init_builtins()

  %w_ok = call i32 @test_write_scene(ptr @s_vol_path, ptr @s_vol_scene)
  %ok0 = icmp ne i32 %w_ok, 0
  call void @p5_chk(i1 %ok0)

  ; CPU VolPath
  call void @pbrt_scene_init(ptr %sc1)
  %p1 = call i32 @pbrt_parse_scene_file(ptr @s_vol_path, ptr %sc1)
  %f1 = call i32 @pbrt_scene_finalize(ptr %sc1)
  call void @pbrt_render_volpath_film(ptr %sc1)
  %flm1 = getelementptr %struct.PbrtScene, ptr %sc1, i64 0, i32 1
  %i1 = call i32 @pbrt_film_to_image(ptr %flm1, float 1.0, ptr %im1)
  %a1 = call float @img_avg_luma(ptr %im1)
  call void @lml_img_free(ptr %im1)
  call void @pbrt_scene_free(ptr %sc1)

  ; Wavefront VolPath
  call void @pbrt_scene_init(ptr %sc2)
  %p2 = call i32 @pbrt_parse_scene_file(ptr @s_vol_path, ptr %sc2)
  %f2 = call i32 @pbrt_scene_finalize(ptr %sc2)
  call void @pbrt_render_wavefront_film(ptr %sc2)
  %flm2 = getelementptr %struct.PbrtScene, ptr %sc2, i64 0, i32 1
  %i2 = call i32 @pbrt_film_to_image(ptr %flm2, float 1.0, ptr %im2)
  %a2 = call float @img_avg_luma(ptr %im2)
  call void @lml_img_free(ptr %im2)
  call void @pbrt_scene_free(ptr %sc2)

  %ok1 = fcmp ogt float %a1, 0.03125
  %ok2 = fcmp ogt float %a2, 0.03125
  %diff = fsub float %a1, %a2
  %adiff = call float @llvm.fabs.f32(float %diff)
  %rel = fdiv float %adiff, %a1
  %ok3 = fcmp olt float %rel, 0.0625 ; within 6.25% at 16 spp
  call void @p5_chk(i1 %ok1)
  call void @p5_chk(i1 %ok2)
  call void @p5_chk(i1 %ok3)

  call void @p5_end()
  ret void
}

@n_p5_stationary = private unnamed_addr constant [28 x i8] c"phase5/cloud_stationary_ray\00"
declare { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f, float) nounwind memory(none)
@n_p5_closed = private unnamed_addr constant [30 x i8] c"phase5/cloud_closed_intervals\00"
@n_p5_overflow = private unnamed_addr constant [28 x i8] c"phase5/medium_slab_overflow\00"
declare float @lml_next_float_up(float) nounwind memory(none)

; A cloud uses a single homogeneous interval, even for a point hit. A grid
; still needs positive width to visit a voxel.
define internal void @test_p5_cloud_intervals() nounwind {
entry:
  %med = alloca %struct.PbrtMedium, align 16
  %iter = alloca %struct.MajorantIter, align 16
  call void @p5_begin(ptr @n_p5_closed)
  call void @pbrt_colorspace_init_builtins()
  %end = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %size = ptrtoint ptr %end to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %size, i1 false)
  store i32 3, ptr %med, align 4
  %xf = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  call void @pbrt_xform_identity(ptr %xf)
  %bounds = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %one = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %unit = insertvalue %struct.Bounds3f zeroinitializer, %struct.Vec3f %one, 1
  store %struct.Bounds3f %unit, ptr %bounds, align 4
  %ss = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  store %struct.Vec3f %one, ptr %ss, align 4
  %scale = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  store float 1.0, ptr %scale, align 4
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0

  ; Outward from the lower face, including the sign of the exit time.
  %face = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.5, float 0.5)
  %out = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %face, %struct.Vec3f %out, float 1.0, <4 x float> %lams, ptr %iter)
  %at0 = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %v0 = extractvalue %struct.MajorantSeg %at0, 3
  %lo0 = extractvalue %struct.MajorantSeg %at0, 0
  %hi0 = extractvalue %struct.MajorantSeg %at0, 1
  %st0 = extractvalue %struct.MajorantSeg %at0, 2
  %sigma = extractelement <4 x float> %st0, i32 0
  %present = icmp eq i32 %v0, 1
  %near_zero = fcmp oeq float %lo0, 0.0
  %far_zero = fcmp oeq float %hi0, 0.0
  %invhi = fdiv float 1.0, %hi0
  %neg_zero = fcmp oeq float %invhi, f0xFF800000
  %nonzero = fcmp ogt float %sigma, 0.0
  call void @p5_chk(i1 %present)
  call void @p5_chk(i1 %near_zero)
  call void @p5_chk(i1 %far_zero)
  call void @p5_chk(i1 %neg_zero)
  call void @p5_chk(i1 %nonzero)
  %again = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %va = extractvalue %struct.MajorantSeg %again, 3
  %once = icmp eq i32 %va, 0
  call void @p5_chk(i1 %once)

  ; The ray just reaches x=0 at its limit. The robust transform advances
  ; this origin by four representable steps below one in both precisions.
  %in = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %out, %struct.Vec3f %in, float 1.0, <4 x float> %lams, ptr %iter)
  %att = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vt = extractvalue %struct.MajorantSeg %att, 3
  %lot = extractvalue %struct.MajorantSeg %att, 0
  %hit = extractvalue %struct.MajorantSeg %att, 1
  %p1 = call float @lml_next_float_down(float 1.0)
  %p2 = call float @lml_next_float_down(float %p1)
  %p3 = call float @lml_next_float_down(float %p2)
  %prev = call float @lml_next_float_down(float %p3)
  %validt = icmp eq i32 %vt, 1
  %from = fcmp oeq float %lot, %prev
  %to = fcmp oeq float %hit, %prev
  call void @p5_chk(i1 %validt)
  call void @p5_chk(i1 %from)
  call void @p5_chk(i1 %to)

  ; A zero limit within the slab is valid only for this cloud.
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %face, %struct.Vec3f %in, float 0.0, <4 x float> %lams, ptr %iter)
  %limit = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vl = extractvalue %struct.MajorantSeg %limit, 3
  %validl = icmp eq i32 %vl, 1
  call void @p5_chk(i1 %validl)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %out, %struct.Vec3f %in, float 0.5, <4 x float> %lams, ptr %iter)
  %miss = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vm = extractvalue %struct.MajorantSeg %miss, 3
  %missed = icmp eq i32 %vm, 0
  call void @p5_chk(i1 %missed)
  store i32 0, ptr %med, align 4
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %face, %struct.Vec3f %in, float 0.0, <4 x float> %lams, ptr %iter)
  %empty = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %ve = extractvalue %struct.MajorantSeg %empty, 3
  %homogeneous = icmp eq i32 %ve, 0
  call void @p5_chk(i1 %homogeneous)
  call void @p5_end()

  call void @p5_begin(ptr @n_p5_stationary)
  store i32 3, ptr %med, align 4
  %center = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %center, %struct.Vec3f zeroinitializer, float 3.0, <4 x float> %lams, ptr %iter)
  %still = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vs = extractvalue %struct.MajorantSeg %still, 3
  %los = extractvalue %struct.MajorantSeg %still, 0
  %his = extractvalue %struct.MajorantSeg %still, 1
  %valids = icmp eq i32 %vs, 1
  %starts = fcmp oeq float %los, 0.0
  %ends = fcmp oeq float %his, 3.0
  call void @p5_chk(i1 %valids)
  call void @p5_chk(i1 %starts)
  call void @p5_chk(i1 %ends)

  ; The sampler normalizes the same ray to a single point on the face.
  %mr = call { %struct.Vec3f, float } @pbrt_normalize_majorant_ray(%struct.Vec3f zeroinitializer, float 3.0)
  %rd = extractvalue { %struct.Vec3f, float } %mr, 0
  %tmax = extractvalue { %struct.Vec3f, float } %mr, 1
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %face, %struct.Vec3f %rd, float %tmax, <4 x float> %lams, ptr %iter)
  %normalized = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vn = extractvalue %struct.MajorantSeg %normalized, 3
  %hin = extractvalue %struct.MajorantSeg %normalized, 1
  %validn = icmp eq i32 %vn, 1
  %endn = fcmp oeq float %hin, 0.0
  call void @p5_chk(i1 %validn)
  call void @p5_chk(i1 %endn)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %out, %struct.Vec3f %rd, float 3.0, <4 x float> %lams, ptr %iter)
  %outside = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vo = extractvalue %struct.MajorantSeg %outside, 3
  %gone = icmp eq i32 %vo, 0
  call void @p5_chk(i1 %gone)
  call void @p5_end()

  call void @p5_begin(ptr @n_p5_overflow)
  ; On the face, a nonzero subnormal direction gives 0/d = 0.
  %tiny = call float @lml_next_float_up(float 0.0)
  %grazing = call %struct.Vec3f @pbrt_vec3_make(float %tiny, float 0.0, float 1.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %face, %struct.Vec3f %grazing, float 1.0, <4 x float> %lams, ptr %iter)
  %along = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vg = extractvalue %struct.MajorantSeg %along, 3
  %log = extractvalue %struct.MajorantSeg %along, 0
  %hig = extractvalue %struct.MajorantSeg %along, 1
  %validg = icmp eq i32 %vg, 1
  %startg = fcmp oeq float %log, 0.0
  %endg = fcmp ogt float %hig, 0.0
  call void @p5_chk(i1 %validg)
  call void @p5_chk(i1 %startg)
  call void @p5_chk(i1 %endg)
  ; One subnormal step outside, the near distance is exactly one.
  %small = call %struct.Vec3f @pbrt_vec3_make(float %tiny, float 0.0, float 0.0)
  %shifted = insertvalue %struct.Bounds3f %unit, %struct.Vec3f %small, 0
  store %struct.Bounds3f %shifted, ptr %bounds, align 4
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f zeroinitializer, %struct.Vec3f %grazing, float 1.0, <4 x float> %lams, ptr %iter)
  %touch = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %vx = extractvalue %struct.MajorantSeg %touch, 3
  %lox = extractvalue %struct.MajorantSeg %touch, 0
  %hix = extractvalue %struct.MajorantSeg %touch, 1
  %validx = icmp eq i32 %vx, 1
  %startx = fcmp oeq float %lox, 1.0
  %endx = fcmp oeq float %hix, 1.0
  call void @p5_chk(i1 %validx)
  call void @p5_chk(i1 %startx)
  call void @p5_chk(i1 %endx)
  call void @p5_end()
  ret void
}

; ============================================================================
; Regression 5 (D3-C3 & D3-C5): UniformGrid null density + zero-dir / NaN ray
; ============================================================================

define internal void @test_p5_reg_media() nounwind {
entry:
  %med = alloca %struct.PbrtMedium, align 16
  %iter = alloca %struct.MajorantIter, align 16
  call void @p5_begin(ptr @n_p5_6)
  call void @pbrt_colorspace_init_builtins()

  %mszp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %msz, i1 false)

  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f11 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  store i32 1, ptr %f0, align 4 ; UniformGrid
  call void @pbrt_xform_identity(ptr %f1)
  %bp0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %bp1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bp0, 0
  %bnd = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %bp1, 1
  store %struct.Bounds3f %bnd, ptr %f2, align 4
  %sa = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %ss = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  store %struct.Vec3f %sa, ptr %f3, align 4
  store %struct.Vec3f %ss, ptr %f4, align 4
  store float 1.0, ptr %f6, align 4
  store i32 2, ptr %f11, align 4
  store i32 2, ptr %f12, align 4
  store i32 2, ptr %f13, align 4
  store ptr null, ptr %f14, align 8 ; NULL density_ptr!

  ; Part A: null density_ptr must not crash in build_majorant / sample_point / iter
  call void @pbrt_medium_build_majorant(ptr %med)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %pc = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %mp = call %struct.MediumProps @pbrt_medium_sample_point(ptr %med, %struct.Vec3f %pc, <4 x float> %lams)
  %sa_v = extractvalue %struct.MediumProps %mp, 0
  %ss_v = extractvalue %struct.MediumProps %mp, 1
  %sa_a = call float @pbrt_spec_avg(<4 x float> %sa_v)
  %ss_a = call float @pbrt_spec_avg(<4 x float> %ss_v)
  %ok_n0 = fcmp oeq float %sa_a, 0.0
  %ok_n1 = fcmp oeq float %ss_a, 0.0
  call void @p5_chk(i1 %ok_n0)
  call void @p5_chk(i1 %ok_n1)

  %rd_x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %pc, %struct.Vec3f %rd_x, float 5.0, <4 x float> %lams, ptr %iter)
  %sn = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %sn_v = extractvalue %struct.MajorantSeg %sn, 3
  %ok_nv = icmp eq i32 %sn_v, 0
  call void @p5_chk(i1 %ok_nv)
  call void @pbrt_medium_free(ptr %med)

  ; Part B: Valid UniformGrid with zero-dir ray and NaN-dir ray must exit immediately (valid == 0)
  %dg = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([8 x float], ptr null, i32 1) to i64))
  %dg_ok = icmp ne ptr %dg, null
  call void @p5_chk(i1 %dg_ok)
  br i1 %dg_ok, label %fill_dg, label %done

fill_dg:
  %gi = phi i64 [ 0, %entry ], [ %gi1, %fill_dg ]
  %dp = getelementptr float, ptr %dg, i64 %gi
  store float 1.0, ptr %dp, align 4
  %gi1 = add i64 %gi, 1
  %gm = icmp slt i64 %gi1, 8
  br i1 %gm, label %fill_dg, label %test_rays

test_rays:
  store ptr %dg, ptr %f14, align 8
  call void @pbrt_medium_build_majorant(ptr %med)

  ; The same collapsed interval never visits a grid cell.
  %out = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %bp0, %struct.Vec3f %out, float 1.0, <4 x float> %lams, ptr %iter)
  %sg = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %gv = extractvalue %struct.MajorantSeg %sg, 3
  %grid_empty = icmp eq i32 %gv, 0
  call void @p5_chk(i1 %grid_empty)

  %rd_zero = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %pc, %struct.Vec3f %rd_zero, float 5.0, <4 x float> %lams, ptr %iter)
  %sz = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %sz_v = extractvalue %struct.MajorantSeg %sz, 3
  %ok_z = icmp eq i32 %sz_v, 0
  call void @p5_chk(i1 %ok_z)

  %rd_nan = call %struct.Vec3f @pbrt_vec3_make(float f0x7FC00000, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %pc, %struct.Vec3f %rd_nan, float 5.0, <4 x float> %lams, ptr %iter)
  %snan = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %snan_v = extractvalue %struct.MajorantSeg %snan, 3
  %ok_nan = icmp eq i32 %snan_v, 0
  call void @p5_chk(i1 %ok_nan)

  call void @pbrt_medium_free(ptr %med)
  br label %done

done:
  call void @p5_end()
  ret void
}

; ============================================================================
; Regression 6 (D3-H19): hair_np(+Inf / -Inf / NaN / huge phi) must not hang
; ============================================================================

define internal void @test_p5_reg_hair_inf() nounwind {
entry:
  call void @p5_begin(ptr @n_p5_7)
  ; x/s = 90: exp(-90) is subnormal, but dividing by s gives a normal PDF.
  %tail = call float @pbrt_hair_np_eval(float 2.8125, i32 0, float 0.03125, float 1.0, float 0.0, float 0.0)
  %above = fcmp ogt float %tail, f0x010EC227
  %below = fcmp olt float %tail, f0x010EC2E2
  %inside = and i1 %above, %below
  call void @p5_chk(i1 %inside)
  %r_pinf = call float @pbrt_hair_np_eval(float f0x7F800000, i32 0, float 0.25, float 1.0, float 0.5, float 0.25)
  %r_ninf = call float @pbrt_hair_np_eval(float f0xFF800000, i32 1, float 0.25, float 1.0, float 0.5, float 0.25)
  %r_nan = call float @pbrt_hair_np_eval(float f0x7FC00000, i32 2, float 0.25, float 1.0, float 0.5, float 0.25)
  %r_big = call float @pbrt_hair_np_eval(float 1.0e8, i32 0, float 0.25, float 1.0, float 0.5, float 0.25)
  %ok0 = fcmp oeq float %r_pinf, 0.0
  %ok1 = fcmp oeq float %r_ninf, 0.0
  %ok2 = fcmp oeq float %r_nan, 0.0
  %dbig = fsub float %r_big, %r_big
  %ok3a = fcmp oeq float %dbig, 0.0
  %ok3b = fcmp oge float %r_big, 0.0
  %ok3 = and i1 %ok3a, %ok3b
  call void @p5_chk(i1 %ok0)
  call void @p5_chk(i1 %ok1)
  call void @p5_chk(i1 %ok2)
  call void @p5_chk(i1 %ok3)
  call void @p5_end()
  ret void
}

; ============================================================================
; Regression 7: Grid boundary zero-length segment + exact DDA tMax
; ============================================================================

define internal void @test_p5_grid_boundary_dda() nounwind {
entry:
  %med = alloca %struct.PbrtMedium, align 16
  %iter = alloca %struct.MajorantIter, align 16
  %sc_m = alloca %struct.PbrtScene, align 16
  call void @p5_begin(ptr @n_p5_8)
  call void @pbrt_colorspace_init_builtins()

  %mszp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %msz, i1 false)

  %f0 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 4
  %f6 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %f11 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14

  store i32 1, ptr %f0, align 4
  %tr = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float f0xBFCCCCCD, float 5.0)
  call void @pbrt_xform_translate(%struct.Vec3f %tr, ptr %f1)
  %bp0 = call %struct.Vec3f @pbrt_vec3_make(float -5.0, float -1.0, float -6.0)
  %bp1 = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float 5.0, float 3.0)
  %b0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bp0, 0
  %bnd = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %bp1, 1
  store %struct.Bounds3f %bnd, ptr %f2, align 4
  %sa = call %struct.Vec3f @pbrt_vec3_make(float f0x3DCCCCCD, float f0x3DCCCCCD, float f0x3DCCCCCD)
  %ss = call %struct.Vec3f @pbrt_vec3_make(float f0x3E19999A, float f0x3E19999A, float f0x3E19999A)
  store %struct.Vec3f %sa, ptr %f3, align 4
  store %struct.Vec3f %ss, ptr %f4, align 4
  store float 1.0, ptr %f6, align 4
  store i32 2, ptr %f11, align 4
  store i32 2, ptr %f12, align 4
  store i32 2, ptr %f13, align 4

  %dg = call ptr @lml_alloc_zero(i64 ptrtoint (ptr getelementptr ([8 x float], ptr null, i32 1) to i64))
  %dg_ok = icmp ne ptr %dg, null
  call void @p5_chk(i1 %dg_ok)
  br i1 %dg_ok, label %fill_g, label %done

fill_g:
  %gi = phi i64 [ 0, %entry ], [ %gi1, %fill_g ]
  %dp = getelementptr float, ptr %dg, i64 %gi
  store float 1.0, ptr %dp, align 4
  %gi1 = add i64 %gi, 1
  %gm = icmp slt i64 %gi1, 8
  br i1 %gm, label %fill_g, label %run_dda

run_dda:
  store ptr %dg, ptr %f14, align 8
  call void @pbrt_medium_build_majorant(ptr %med)

  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float f0xBED7C077, float f0x3EAFF2D4, float f0x3F56D8E2)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, <4 x float> %lams, ptr %iter)

  %s0 = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %s1 = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %s2 = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)

  %s0_t0 = extractvalue %struct.MajorantSeg %s0, 0
  %s0_t1 = extractvalue %struct.MajorantSeg %s0, 1
  %s0_v = extractvalue %struct.MajorantSeg %s0, 3
  %s1_t0 = extractvalue %struct.MajorantSeg %s1, 0
  %s1_t1 = extractvalue %struct.MajorantSeg %s1, 1
  %s1_v = extractvalue %struct.MajorantSeg %s1, 3
  %s2_t0 = extractvalue %struct.MajorantSeg %s2, 0
  %s2_t1 = extractvalue %struct.MajorantSeg %s2, 1
  %s2_v = extractvalue %struct.MajorantSeg %s2, 3

  %ok_v0 = icmp ne i32 %s0_v, 0
  %ok_v1 = icmp ne i32 %s1_v, 0
  %ok_v2 = icmp ne i32 %s2_v, 0
  %ok_s0_0 = fcmp oeq float %s0_t0, 0.0
  %ok_s0_1 = fcmp oeq float %s0_t1, f0x3D94FC9B
  %ok_s1_0 = fcmp oeq float %s1_t0, f0x3D94FC9B
  %ok_s1_1 = fcmp oeq float %s1_t1, f0x3E18843D
  %ok_s2_0 = fcmp oeq float %s2_t0, f0x3E18843D
  %ok_s2_1 = fcmp oeq float %s2_t1, f0x3F51B628

  call void @p5_chk(i1 %ok_v0)
  call void @p5_chk(i1 %ok_v1)
  call void @p5_chk(i1 %ok_v2)
  call void @p5_chk(i1 %ok_s0_0)
  call void @p5_chk(i1 %ok_s0_1)
  call void @p5_chk(i1 %ok_s1_0)
  call void @p5_chk(i1 %ok_s1_1)
  call void @p5_chk(i1 %ok_s2_0)
  call void @p5_chk(i1 %ok_s2_1)

  call void @pbrt_medium_free(ptr %med)
  ; Also verify MakeNamedMedium after LookAt re-inverts m to match v4 RenderFromObject:
  ; LookAt 0 1.6 -5  0 0.95 0.5  0 1 0 => mInv[1][3] == 0x3fcccccc (1070386380), not 0x3fcccccd.
  call void @pbrt_scene_init(ptr %sc_m)
  %w_ok = call i32 @test_write_scene(ptr @s_vol_path, ptr @s_p5_scatter)
  %p_ok = call i32 @pbrt_parse_scene_file(ptr @s_vol_path, ptr %sc_m)
  %wp_ok0 = icmp ne i32 %w_ok, 0
  %wp_ok1 = icmp ne i32 %p_ok, 0
  %wp_ok = and i1 %wp_ok0, %wp_ok1
  call void @p5_chk(i1 %wp_ok)
  br i1 %wp_ok, label %chk_rfm, label %free_sc_m

chk_rfm:
  %meds_p = getelementptr %struct.PbrtScene, ptr %sc_m, i64 0, i32 23
  %meds = load ptr, ptr %meds_p, align 8
  %nmed_p = getelementptr %struct.PbrtScene, ptr %sc_m, i64 0, i32 24
  %nmed = load i32, ptr %nmed_p, align 4
  %has_m0 = icmp sgt i32 %nmed, 0
  %has_mp = icmp ne ptr %meds, null
  %has_m = and i1 %has_m0, %has_mp
  call void @p5_chk(i1 %has_m)
  br i1 %has_m, label %chk_rfm_bits, label %free_sc_m

chk_rfm_bits:
  %mi_r1p = getelementptr %struct.PbrtMedium, ptr %meds, i64 0, i32 1, i32 1, i32 0, i64 1
  %mi_r1 = load <4 x float>, ptr %mi_r1p, align 16
  %mi_13 = extractelement <4 x float> %mi_r1, i32 3
  %mi_13_bits = bitcast float %mi_13 to i32
  %ok_13 = icmp eq i32 %mi_13_bits, 1070386380
  call void @p5_chk(i1 %ok_13)
  br label %free_sc_m

free_sc_m:
  call void @pbrt_scene_free(ptr %sc_m)
  br label %done

done:
  call void @p5_end()
  ret void
}

; ============================================================================
; Regression 8: EqualArea, mat4_apply_vec, ImageInfiniteLight
;               / 3.0 & unnormalized wi, NanoVDB Z-Y-X & majorantGrid bounds
; ============================================================================

define internal void @test_p5_nanovdb_equal_area_light() nounwind {
entry:
  %rot = alloca %struct.Transform, align 16
  %l2 = alloca %struct.PbrtLight, align 16
  %img2 = alloca %struct.PbrtImage, align 8
  %l16 = alloca %struct.PbrtLight, align 16
  %img16 = alloca %struct.PbrtImage, align 8
  %grid = alloca %struct.PbrtNanoVDBGrid, align 8
  %acc = alloca %struct.PbrtNanoVDBAccessor, align 8
  %med = alloca %struct.PbrtMedium, align 16
  call void @p5_begin(ptr @n_p5_9)
  call void @pbrt_colorspace_init_builtins()

  ; 1. CPU v4 EqualAreaSquareToSphere: 1-Sqr(r), 2-Sqr(r) and (cphi*r)*sq
  %uv0 = insertvalue %struct.Vec2f { float f0x3B808000, float f0x3F101000 }, float f0x3B808000, 0
  %ea0 = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv0)
  %ea0x = extractvalue %struct.Vec3f %ea0, 0
  %ea0y = extractvalue %struct.Vec3f %ea0, 1
  %ea0z = extractvalue %struct.Vec3f %ea0, 2
  %ok_ea0x = fcmp oeq float %ea0x, f0xBF799E9F
  %ok_ea0y = fcmp oeq float %ea0y, f0x3C5F1292
  %ok_ea0z = fcmp oeq float %ea0z, f0xBE62C3D0
  call void @p5_chk(i1 %ok_ea0x)
  call void @p5_chk(i1 %ok_ea0y)
  call void @p5_chk(i1 %ok_ea0z)

  %uv1 = insertvalue %struct.Vec2f { float f0x3EFFB535, float f0x3F0FAF57 }, float f0x3EFFB535, 0
  %ea1 = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv1)
  %ea1z = extractvalue %struct.Vec3f %ea1, 2
  %ok_ea1z = fcmp oeq float %ea1z, f0x3F7C1584
  call void @p5_chk(i1 %ok_ea1z)

  ; 2. mat4_apply_vec with uncontracted v4 Transform::Apply(Vector3f)
  call void @pbrt_xform_rotate_deg(float 10.0, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, ptr %rot)
  %rv = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %rot, %struct.Vec3f { float 0.125, float 0.25, float 0.875 })
  %rvy = extractvalue %struct.Vec3f %rv, 1
  %rvz = extractvalue %struct.Vec3f %rv, 2
  %ok_rvy = fcmp oeq float %rvy, f0x3DC10B44
  %ok_rvz = fcmp oeq float %rvz, f0x3F67B5DD
  call void @p5_chk(i1 %ok_rvy)
  call void @p5_chk(i1 %ok_rvz)

  ; 3. ImageInfiniteLight / 3.0 pixel average & unnormalized wi
  %lszp = getelementptr %struct.PbrtLight, ptr null, i64 1
  %lsz = ptrtoint ptr %lszp to i64
  %iszp = getelementptr %struct.PbrtImage, ptr null, i64 1
  %isz = ptrtoint ptr %iszp to i64
  call void @llvm.memset.p0.i64(ptr %l2, i8 0, i64 %lsz, i1 false)
  call void @llvm.memset.p0.i64(ptr %img2, i8 0, i64 %isz, i1 false)
  %im2_rc = call i32 @lml_img_init(ptr %img2, i32 2, i32 1, i32 3, i32 2, i32 0)
  %im2_ok = icmp ne i32 %im2_rc, 0
  call void @p5_chk(i1 %im2_ok)
  call void @lml_img_set_channel(ptr %img2, i32 0, i32 0, i32 0, float 2.0)
  call void @lml_img_set_channel(ptr %img2, i32 0, i32 0, i32 1, float 2.0)
  call void @lml_img_set_channel(ptr %img2, i32 0, i32 0, i32 2, float 1.0)
  call void @lml_img_set_channel(ptr %img2, i32 1, i32 0, i32 0, float 0.25)
  call void @lml_img_set_channel(ptr %img2, i32 1, i32 0, i32 1, float 0.25)
  call void @lml_img_set_channel(ptr %img2, i32 1, i32 0, i32 2, float 0.25)
  %l2_k = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 0
  %l2_xf = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 1
  %l2_sc = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 3
  %l2_im = getelementptr %struct.PbrtLight, ptr %l2, i64 0, i32 11
  store i32 5, ptr %l2_k, align 4
  call void @pbrt_xform_identity(ptr %l2_xf)
  store float 1.0, ptr %l2_sc, align 4
  store ptr %img2, ptr %l2_im, align 8
  %wb_l = insertvalue %struct.Bounds3f { %struct.Vec3f { float -1.0, float -1.0, float -1.0 }, %struct.Vec3f { float 1.0, float 1.0, float 1.0 } }, %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, 1
  call void @pbrt_light_preprocess(ptr %l2, ptr null, %struct.Bounds3f %wb_l)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %ls2 = call %struct.LightLiSample @pbrt_light_sample_li(ptr %l2, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.25, float 0.5 }, float 0.0, <4 x float> %lams, i32 0)
  %ls2_pdf = extractvalue %struct.LightLiSample %ls2, 2
  %ls2_ok = extractvalue %struct.LightLiSample %ls2, 5
  %ok_l2v = icmp ne i32 %ls2_ok, 0
  %ok_l2p = fcmp oeq float %ls2_pdf, f0x3E0DB793
  call void @p5_chk(i1 %ok_l2v)
  call void @p5_chk(i1 %ok_l2p)
  store ptr null, ptr %l2_im, align 8
  call void @pbrt_light_free(ptr %l2)
  call void @lml_img_free(ptr %img2)

  call void @llvm.memset.p0.i64(ptr %l16, i8 0, i64 %lsz, i1 false)
  call void @llvm.memset.p0.i64(ptr %img16, i8 0, i64 %isz, i1 false)
  %im16_rc = call i32 @lml_img_init(ptr %img16, i32 16, i32 16, i32 3, i32 2, i32 0)
  %im16_ok = icmp ne i32 %im16_rc, 0
  call void @p5_chk(i1 %im16_ok)
  call void @lml_img_set_channel(ptr %img16, i32 1, i32 7, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img16, i32 1, i32 7, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img16, i32 1, i32 7, i32 2, float 1.0)
  %l16_k = getelementptr %struct.PbrtLight, ptr %l16, i64 0, i32 0
  %l16_xf = getelementptr %struct.PbrtLight, ptr %l16, i64 0, i32 1
  %l16_sc = getelementptr %struct.PbrtLight, ptr %l16, i64 0, i32 3
  %l16_im = getelementptr %struct.PbrtLight, ptr %l16, i64 0, i32 11
  store i32 5, ptr %l16_k, align 4
  call void @pbrt_xform_identity(ptr %l16_xf)
  store float 1.0, ptr %l16_sc, align 4
  store ptr %img16, ptr %l16_im, align 8
  %wb_big = insertvalue %struct.Bounds3f { %struct.Vec3f { float -1000.5, float 0.0, float 0.0 }, %struct.Vec3f { float 1000.5, float 0.0, float 0.0 } }, %struct.Vec3f { float 1000.5, float 0.0, float 0.0 }, 1
  call void @pbrt_light_preprocess(ptr %l16, ptr null, %struct.Bounds3f %wb_big)
  %ls16 = call %struct.LightLiSample @pbrt_light_sample_li(ptr %l16, ptr null, %struct.Vec3f { float f0x39400000, float 0.0, float 0.0 }, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.5, float 0.5 }, float 0.0, <4 x float> %lams, i32 0)
  %ls16_wi = extractvalue %struct.LightLiSample %ls16, 1
  %ls16_wiz = extractvalue %struct.Vec3f %ls16_wi, 2
  %ls16_pl = extractvalue %struct.LightLiSample %ls16, 3
  %ls16_plx = extractvalue %struct.Vec3f %ls16_pl, 0
  %ls16_ok = extractvalue %struct.LightLiSample %ls16, 5
  %ok_l16v = icmp ne i32 %ls16_ok, 0
  %ok_l16w = fcmp oeq float %ls16_wiz, f0x3E700000
  ; v4 adds the reference only after rounding wi * (2 * sceneRadius).
  %ls16_wix = extractvalue %struct.Vec3f %ls16_wi, 0
  %ls16_dx = fmul float %ls16_wix, 2001.0
  %ls16_x = fadd float %ls16_dx, f0x39400000
  %ok_l16p = fcmp oeq float %ls16_plx, %ls16_x
  call void @p5_chk(i1 %ok_l16v)
  call void @p5_chk(i1 %ok_l16w)
  call void @p5_chk(i1 %ok_l16p)
  store ptr null, ptr %l16_im, align 8
  call void @pbrt_light_free(ptr %l16)
  call void @lml_img_free(ptr %img16)

  ; 4. NanoVDB Z-Y-X trilinear order & exact v4 majorantGrid int(i0-1)..int(i1+1) bounds
  %rc_nv = call i32 @pbrt_nanovdb_read_mem(ptr @g_nvdb_fix, i64 695, ptr @s_nvdb_dens, ptr %grid)
  %nv_ok = icmp eq i32 %rc_nv, 1
  call void @p5_chk(i1 %nv_ok)
  br i1 %nv_ok, label %chk_nv, label %done

chk_nv:
  call void @pbrt_nanovdb_accessor_init(ptr %acc, ptr %grid)
  %s_zyx = call float @pbrt_nanovdb_sample_trilinear_index_with_accessor(ptr %acc, %struct.Vec3f { float 2.125, float 2.375, float 2.625 })
  %ok_zyx = fcmp oeq float %s_zyx, f0x3F0ACCCC
  call void @p5_chk(i1 %ok_zyx)

  %mszp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %msz, i1 false)
  %m_k = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  %m_xf = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %m_b = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %m_sc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  %m_dg = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 14
  %m_mg = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 20
  store i32 4, ptr %m_k, align 4
  call void @pbrt_xform_identity(ptr %m_xf)
  %nv_wb = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %grid)
  store %struct.Bounds3f %nv_wb, ptr %m_b, align 4
  store float 1.0, ptr %m_sc, align 4
  store ptr %grid, ptr %m_dg, align 8
  call void @pbrt_medium_build_majorant(ptr %med)
  %mg_ptr = load ptr, ptr %m_mg, align 8
  %mg_ok = icmp ne ptr %mg_ptr, null
  call void @p5_chk(i1 %mg_ok)
  br i1 %mg_ok, label %chk_maj, label %free_nv

chk_maj:
  %c1_p = getelementptr float, ptr %mg_ptr, i64 1
  %c1_v = load float, ptr %c1_p, align 4
  %ok_c1 = fcmp oeq float %c1_v, 5.0
  call void @p5_chk(i1 %ok_c1)
  call void @lml_free(ptr %mg_ptr)
  br label %free_nv

free_nv:
  call void @pbrt_nanovdb_free(ptr %grid)
  br label %done

done:
  call void @p5_end()
  ret void
}

define dso_local void @test_phase5_all() nounwind {
entry:
  call void @test_p5_shapes()
  call void @test_p5_curve_extreme()
  call void @test_p5_curve()
  call void @test_p5_hair()
  call void @test_p5_media()
  call void @test_p5_point()
  ; CPU v4 FP32 reds at (16,4) are 0.030395608 and 0.022152206.
  call void @check_p5_scatter(ptr @n_p5_scatter, ptr @s_p5_scatter, i64 481, i1 false, i32 32, i32 16, i32 4, float f0x3CF90036)
  call void @check_p5_scatter(ptr @n_p5_tri_shadow, ptr @s_p5_tri_shadow, i64 600, i1 false, i32 32, i32 16, i32 4, float f0x3CB5788B)
  ; The 128x128 checkerboard spans the entry footprint. At (5,6), v4
  ; returns 0.85064948 (double: 0.85064954), versus 2.97388 unfiltered.
  call void @check_p5_scatter(ptr @n_p5_sss_filter, ptr @s_p5_sss_filter, i64 521, i1 false, i32 1, i32 5, i32 6, float f0x3F59C42A)
  call void @check_p5_scatter(ptr @n_p5_tri_cpu, ptr @s_p5_tri_shadow, i64 600, i1 false, i32 1, i32 9, i32 6, float f0x3E63814F)
  call void @check_p5_scatter(ptr @n_p5_wf_shadow, ptr @s_p5_wf_shadow, i64 650, i1 true, i32 32, i32 9, i32 6, float f0x3F747FEB)
  call void @test_p5_volpath_wf()
  call void @test_p5_cloud_intervals()
  call void @test_p5_reg_media()
  call void @test_p5_reg_hair_inf()
  call void @test_p5_grid_boundary_dda()
  call void @test_p5_nanovdb_equal_area_light()
  ret void
}
