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
  i32, i32, i32, i32, i32, i32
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
%struct.MajorantIter = type {
  i32, i32, float, float, <4 x float>, ptr,
  [3 x float], [3 x float], [3 x i32], [3 x i32], [3 x i32]
}
%struct.PbrtBVH = type { ptr, i32, ptr, i32, ptr, i32, %struct.Bounds3f, ptr, i32, ptr, i32, ptr }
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
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f ; shading dndu, dndv
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }

declare void @lml_test_record(ptr, i32)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)
declare ptr @lml_alloc_zero(i64)
declare void @pbrt_colorspace_init_builtins()
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare void @pbrt_xform_identity(ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare float @pbrt_spec_avg(<4 x float>)

declare %struct.Bounds3f @pbrt_shape_bounds(ptr)
declare float @pbrt_shape_area(ptr)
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

@s_vol_path = private unnamed_addr constant [25 x i8] c"/tmp/pbrt_ll_p5_vol.pbrt\00", align 1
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
  store float 0x401921FB60000000, ptr %f5, align 4 ; 2*pi

  %ro_s = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %rd_s = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hs = call i32 @pbrt_shape_intersect(ptr %sh, i32 0, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 100.0, ptr %si)
  %hs_ok = icmp eq i32 %hs, 1
  call void @p5_chk(i1 %hs_ok)
  %tp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 8
  %ts = load float, ptr %tp, align 4
  %dts = fsub float %ts, 3.0
  %adts = call float @llvm.fabs.f32(float %dts)
  %ts_ok = fcmp olt float %adts, 0x3F50624DE0000000
  call void @p5_chk(i1 %ts_ok)

  ; Miss ray
  %ro_m = call %struct.Vec3f @pbrt_vec3_make(float 5.0, float 0.0, float 5.0)
  %hm = call i32 @pbrt_shape_intersect_p(ptr %sh, %struct.Vec3f %ro_m, %struct.Vec3f %rd_s, float 100.0)
  %hm_ok = icmp eq i32 %hm, 0
  call void @p5_chk(i1 %hm_ok)

  ; Sphere area = 4*pi*r^2 = 16*pi ~ 50.265
  %as = call float @pbrt_shape_area(ptr %sh)
  %das = fsub float %as, 0x404921FB60000000
  %adas = call float @llvm.fabs.f32(float %das)
  %as_ok = fcmp olt float %adas, 0.125
  call void @p5_chk(i1 %as_ok)

  ; --- Disk radius=3, height=1, inner_r=0.5 ---
  store i32 1, ptr %f0, align 4
  store float 3.0, ptr %f2, align 4 ; p0: radius
  store float 1.0, ptr %f3, align 4 ; p1: height
  store float 0.5, ptr %f4, align 4 ; p2: innerRadius
  store float 0x401921FB60000000, ptr %f5, align 4
  %ro_d = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 4.0)
  %hd = call i32 @pbrt_shape_intersect(ptr %sh, i32 1, %struct.Vec3f %ro_d, %struct.Vec3f %rd_s, float 100.0, ptr %si)
  %hd_ok = icmp eq i32 %hd, 1
  call void @p5_chk(i1 %hd_ok)
  %td = load float, ptr %tp, align 4
  %dtd = fsub float %td, 3.0
  %adtd = call float @llvm.fabs.f32(float %dtd)
  %td_ok = fcmp olt float %adtd, 0x3F50624DE0000000
  call void @p5_chk(i1 %td_ok)
  ; Inner hole miss
  %hd_hole = call i32 @pbrt_shape_intersect_p(ptr %sh, %struct.Vec3f %ro_s, %struct.Vec3f %rd_s, float 100.0)
  %hdh_ok = icmp eq i32 %hd_hole, 0
  call void @p5_chk(i1 %hdh_ok)

  ; --- Cylinder r=1, z=[-1, 1] ---
  store i32 2, ptr %f0, align 4
  store float 1.0, ptr %f2, align 4
  store float -1.0, ptr %f3, align 4
  store float 1.0, ptr %f4, align 4
  store float 0x401921FB60000000, ptr %f5, align 4
  %ro_c = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 0.0, float 0.0)
  %rd_c = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 0.0, float 0.0)
  %hc = call i32 @pbrt_shape_intersect(ptr %sh, i32 2, %struct.Vec3f %ro_c, %struct.Vec3f %rd_c, float 100.0, ptr %si)
  %hc_ok = icmp eq i32 %hc, 1
  call void @p5_chk(i1 %hc_ok)
  %tc = load float, ptr %tp, align 4
  %dtc = fsub float %tc, 2.0
  %adtc = call float @llvm.fabs.f32(float %dtc)
  %tc_ok = fcmp olt float %adtc, 0x3F50624DE0000000
  call void @p5_chk(i1 %tc_ok)

  call void @p5_end()
  ret void
}

; ============================================================================
; Test 2: Cubic Bezier Cylinder Curve Intersection
; ============================================================================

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

  call void @p5_end()
  ret void
}

; ============================================================================
; Test 3: HairBxDF Eval / PDF / Sample
; ============================================================================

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
  %uv0 = insertvalue %struct.Vec2f undef, float 0.5, 0
  %uv = insertvalue %struct.Vec2f %uv0, float 0.5, 1
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float 0.25, float 1.0)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %u0 = insertvalue %struct.Vec2f undef, float 0.375, 0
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
  %ok4 = fcmp olt float %adp, 0x3F50624DE0000000
  call void @p5_chk(i1 %ok4)

  %f_chk = call <4 x float> @pbrt_bsdf_f_ex(ptr %mat, i32 0, ptr null, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo, %struct.Vec3f %bwi, <4 x float> %lams)
  %fc_avg = call float @pbrt_spec_avg(<4 x float> %f_chk)
  %df = fsub float %fc_avg, %favg
  %adf = call float @llvm.fabs.f32(float %df)
  %ok5 = fcmp olt float %adf, 0x3F50624DE0000000
  call void @p5_chk(i1 %ok5)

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

  %dg = call ptr @lml_alloc_zero(i64 32)
  %tg = call ptr @lml_alloc_zero(i64 32)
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
  %ok5 = fcmp olt float %addt, 0x3F50624DE0000000
  call void @p5_chk(i1 %ok4)
  call void @p5_chk(i1 %ok5)

  call void @pbrt_medium_free(ptr %med)
  call void @p5_end()
  ret void
}

; ============================================================================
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

  %w_ok = call i32 @pbrt_write_entire_file(ptr @s_vol_path, ptr @s_vol_scene, i64 655)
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
  %dg = call ptr @lml_alloc_zero(i64 32)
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

  %rd_zero = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %pc, %struct.Vec3f %rd_zero, float 5.0, <4 x float> %lams, ptr %iter)
  %sz = call %struct.MajorantSeg @pbrt_medium_iter_next(ptr %iter)
  %sz_v = extractvalue %struct.MajorantSeg %sz, 3
  %ok_z = icmp eq i32 %sz_v, 0
  call void @p5_chk(i1 %ok_z)

  %rd_nan = call %struct.Vec3f @pbrt_vec3_make(float 0x7FF8000000000000, float 0.0, float 0.0)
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
  %above = fcmp ogt float %tail, 0x3821D844E0000000
  %below = fcmp olt float %tail, 0x3821D85C40000000
  %inside = and i1 %above, %below
  call void @p5_chk(i1 %inside)
  %r_pinf = call float @pbrt_hair_np_eval(float 0x7FF0000000000000, i32 0, float 0.25, float 1.0, float 0.5, float 0.25)
  %r_ninf = call float @pbrt_hair_np_eval(float 0xFFF0000000000000, i32 1, float 0.25, float 1.0, float 0.5, float 0.25)
  %r_nan = call float @pbrt_hair_np_eval(float 0x7FF8000000000000, i32 2, float 0.25, float 1.0, float 0.5, float 0.25)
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

define dso_local void @test_phase5_all() nounwind {
entry:
  call void @test_p5_shapes()
  call void @test_p5_curve()
  call void @test_p5_hair()
  call void @test_p5_media()
  call void @test_p5_volpath_wf()
  call void @test_p5_reg_media()
  call void @test_p5_reg_hair_inf()
  ret void
}
