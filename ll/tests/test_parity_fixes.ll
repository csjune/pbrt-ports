; tests/test_parity_fixes.ll -- Unit tests for accuracy parity Fixes 1-7:
;   Fix 1: Compensated ImageInfiniteLight & UniformInfiniteLight (allow_inc=1)
;   Fix 2: DiffuseTransmission default 0.25, coateddiffuse texture roughness, BumpMap du/dv
;   Fix 3: Film sensor endpoint clamping + ColorChecker [360..830]nm (nikon_d850), filter integral, AddSplat filter
;   Fix 4: InfiniteLight power 4*pi^2*R^2 (UniformInfinite + ImageInfinite)
;   Fix 5: Default integrator = volpath (integrator_kind == 1)
;   Fix 6: TrowbridgeReitz::Regularize(), pure-delta override under reg=1, parser "bool regularize"
;   Fix 7: Dispersive dielectric spectral eta (glass-BK7 & inline piecewise-linear) + TerminateSecondary()

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.TrowbridgeReitz = type { float, float }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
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
%struct.PbrtLight = type {
  i32, %struct.Transform, %struct.Vec3f, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, ptr, ptr, ptr, %struct.Vec3f, float,
  [4 x float], i32, ptr
}
%struct.LightLiSample = type { <4 x float>, %struct.Vec3f, float, %struct.Vec3f, i32, i32 }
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
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32, [3 x ptr],
  i32, i32, i32, i32, i32,
  [2 x { i32, i32, float }], i32, ptr
}
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float],
  i64, i64, [64 x i64]
}
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32, i32 }

declare void @lml_test_record(ptr, i32)
declare i32 @lml_fs_remove(ptr)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @llvm.fabs.f32(float)

declare void @pbrt_colorspace_init_builtins()
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare void @pbrt_xform_identity(ptr)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths)
declare void @pbrt_swl_terminate_secondary_ptr(ptr)
declare %struct.Vec3f @pbrt_swl_to_xyz(<4 x float>, %struct.SampledWavelengths)

declare void @pbrt_light_preprocess(ptr, ptr, %struct.Bounds3f)
declare void @pbrt_light_free(ptr)
declare %struct.LightLiSample @pbrt_light_sample_li(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, i32)
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f)
declare %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f)

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_set_channel(ptr, i32, i32, i32, float)
declare float @lml_img_get_channel(ptr, i32, i32, i32, i32)
declare void @lml_img_free(ptr)

declare float @pbrt_filter_integral(ptr)
declare void @pbrt_filter_init_default(ptr)
declare %struct.Vec2f @pbrt_filter_sample(ptr, %struct.Vec2f, ptr)
declare void @pbrt_sampler_init(ptr, i32, i32, i32)
declare void @pbrt_sampler_set_resolution(ptr, i32, i32)
declare void @pbrt_sampler_start_pixel(ptr, i32, i32, i32, i32)
declare float @pbrt_sampler_get_1d(ptr)
declare %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr)
declare float @pbrt_halton_scrambled_radical_inverse(i32, i64, i32)
declare void @pbrt_tri_fill_si(ptr, i32, i32, %struct.Vec3f, float, float, float, float, ptr)
declare i32 @pbrt_tri_intersect(ptr, i32, i32, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_film_init(ptr, i32, i32, i32, i32, i32, i32, float, ptr)
declare void @pbrt_film_alloc_splats(ptr)
declare void @pbrt_film_scale_splats(ptr, float)
declare void @pbrt_film_add_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)
declare void @pbrt_film_free(ptr)
declare void @pbrt_film_add_splat_f(ptr, %struct.Vec2f, <4 x float>, %struct.SampledWavelengths)
declare i32 @pbrt_film_to_image(ptr, float, ptr)
declare i32 @pbrt_scene_write_film(ptr, ptr, float)
declare i32 @pbrt_image_read(ptr, ptr)
declare i32 @lml_str_len(ptr)
declare i32 @pbrt_film_sensor_xyz_from_rgb(i32, float, ptr)

declare %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz)
declare void @pbrt_material_bake(ptr, ptr, i32)
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, %struct.TextureDiffs)
declare i32 @pbrt_mat_is_pure_delta_reg(ptr, i32, i32, i32)
declare float @pbrt_mat_eval_eta(ptr, float)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)

declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare i32 @test_write_scene(ptr, ptr)
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
declare i32 @pbrt_scene_add_material(ptr, ptr)
declare void @pbrt_set_quiet(i32)
declare ptr @pbrt_bssrdf_table_get_or_create(float, float)
declare float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr, float)
declare <4 x float> @pbrt_tabulated_bssrdf_sr(ptr, <4 x float>, <4 x float>, float)
declare <4 x float> @pbrt_tabulated_bssrdf_pdf_sr(ptr, <4 x float>, <4 x float>, float)
declare float @pbrt_tabulated_bssrdf_sample_sr(ptr, float, float, float)
declare void @pbrt_subsurface_from_diffuse(ptr, <4 x float>, <4 x float>, ptr, ptr)

@t_fix1 = private unnamed_addr constant [30 x i8] c"parity/fix1_comp_inf_allowinc\00", align 1
@t_fix2 = private unnamed_addr constant [29 x i8] c"parity/fix2_dt_cdiff_bump_du\00", align 1
@t_fix3a = private unnamed_addr constant [29 x i8] c"parity/fix3a_nikon_d850_mat0\00", align 1
@t_fix3b = private unnamed_addr constant [29 x i8] c"parity/fix3b_filter_integral\00", align 1
@t_fix3c = private unnamed_addr constant [29 x i8] c"parity/fix3c_add_splat_filtr\00", align 1
@t_fix4 = private unnamed_addr constant [28 x i8] c"parity/fix4_inf_power_4pi2r\00", align 1
@t_fix5 = private unnamed_addr constant [28 x i8] c"parity/fix5_default_volpath\00", align 1
@t_fix6 = private unnamed_addr constant [28 x i8] c"parity/fix6_bsdf_regularize\00", align 1
@t_fix7 = private unnamed_addr constant [30 x i8] c"parity/fix7_disp_eta_term_sec\00", align 1
@t_fix8 = private unnamed_addr constant [30 x i8] c"parity/fix8_tabulated_bssrdf\00\00", align 1
@t_fix9 = private unnamed_addr constant [31 x i8] c"parity/fix9_cond_tex_refl_eval\00", align 1
@t_tri_ns = private unnamed_addr constant [31 x i8] c"parity/triangle_shading_normal\00", align 1
@t_fix10 = private unnamed_addr constant [31 x i8] c"parity/fix10_tri_n_bump_sh_tan\00", align 1
@t_fix11 = private unnamed_addr constant [34 x i8] c"parity/fix11_halton_dp_filtersamp\00", align 1

@p_tmp_sc = private unnamed_addr constant [42 x i8] c"build/test_tmp/test_pbrt_parity_fix2.pbrt\00", align 1
@p_tmp_reg = private unnamed_addr constant [42 x i8] c"build/test_tmp/test_pbrt_parity_fix6.pbrt\00", align 1
@p_tmp_disp = private unnamed_addr constant [42 x i8] c"build/test_tmp/test_pbrt_parity_fix7.pbrt\00", align 1
@p_tmp_f9 = private unnamed_addr constant [42 x i8] c"build/test_tmp/test_pbrt_parity_fix9.pbrt\00", align 1
@p_tmp_f10 = private unnamed_addr constant [43 x i8] c"build/test_tmp/test_pbrt_parity_fix10.pbrt\00", align 1

@s_fix9 = private unnamed_addr constant [293 x i8] c"WorldBegin\0ATexture \22dark\22 \22spectrum\22 \22constant\22 \22rgb value\22 [ 0.04 0.04 0.04 ]\0AMaterial \22conductor\22 \22texture reflectance\22 \22dark\22 \22float roughness\22 [ 0.2 ]\0AMaterial \22coatedconductor\22 \22texture reflectance\22 \22dark\22 \22float conductor.roughness\22 [ 0.2 ] \22float interface.roughness\22 [ 0.2 ]\0AWorldEnd\0A\00", align 1
@s_fix10 = private unnamed_addr constant [176 x i8] c"WorldBegin\0ATexture \22h_tex\22 \22float\22 \22bilerp\22 \22float v00\22 [ 0 ] \22float v10\22 [ 0 ] \22float v01\22 [ 1 ] \22float v11\22 [ 1 ]\0AMaterial \22diffuse\22 \22texture displacement\22 \22h_tex\22\0AWorldEnd\0A\00", align 1

; Fix 2 inline scene: diffusetransmission default, coateddiffuse texture roughness, fbm displacement
@s_fix2 = private unnamed_addr constant [292 x i8] c"WorldBegin\0AMaterial \22diffusetransmission\22\0ATexture \22r_tex\22 \22float\22 \22checkerboard\22 \22float tex1\22 [ 0.05 ] \22float tex2\22 [ 0.25 ]\0AMaterial \22coateddiffuse\22 \22texture roughness\22 \22r_tex\22\0ATexture \22d_tex\22 \22float\22 \22fbm\22 \22integer octaves\22 [ 4 ]\0AMaterial \22diffuse\22 \22texture displacement\22 \22d_tex\22\0AWorldEnd\0A\00", align 1

; Fix 6 inline scene: Integrator "volpath" "bool regularize" true
@s_fix6 = private unnamed_addr constant [81 x i8] c"Integrator \22volpath\22 \22integer maxdepth\22 [ 6 ] \22bool regularize\22 true\0AWorldBegin\0A\00", align 1

; Fix 7 inline scene: glass-BK7 named dispersive dielectric + inline piecewise-linear spectral dielectric
@s_fix7 = private unnamed_addr constant [127 x i8] c"WorldBegin\0AMaterial \22dielectric\22 \22spectrum eta\22 \22glass-BK7\22\0AMaterial \22dielectric\22 \22spectrum eta\22 [ 400 1.6 700 1.4 ]\0AWorldEnd\0A\00", align 1

define internal i1 @approx_f(float %a, float %b, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %tol
  ret i1 %ok
}

; ============================================================================
; Fix 1 & Fix 4: Compensated ImageInfiniteLight / UniformInfiniteLight allow_inc=1
;                and InfiniteLight power = 4*pi^2*R^2
; ============================================================================

define internal void @test_fix1_and_fix4() nounwind {
entry:
  %ul = alloca %struct.PbrtLight, align 16
  %il = alloca %struct.PbrtLight, align 16
  %img = alloca %struct.PbrtImage, align 8
  %img_u = alloca %struct.PbrtImage, align 8
  %il_u = alloca %struct.PbrtLight, align 16
  store %struct.PbrtLight zeroinitializer, ptr %ul, align 16
  store %struct.PbrtLight zeroinitializer, ptr %il, align 16
  store %struct.PbrtLight zeroinitializer, ptr %il_u, align 16

  ; --- UniformInfiniteLight (kind=4, rgb=(1,1,1), scale=1.0) ---
  %uk = getelementptr %struct.PbrtLight, ptr %ul, i64 0, i32 0
  %ux = getelementptr %struct.PbrtLight, ptr %ul, i64 0, i32 1
  %uc = getelementptr %struct.PbrtLight, ptr %ul, i64 0, i32 2
  %us = getelementptr %struct.PbrtLight, ptr %ul, i64 0, i32 3
  store i32 4, ptr %uk, align 4
  call void @pbrt_xform_identity(ptr %ux)
  %w1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  store %struct.Vec3f %w1, ptr %uc, align 4
  store float 1.0, ptr %us, align 4

  ; World bounds [-2,-2,-2]..[2,2,2] => radius^2 = 12.0
  %bmn = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float -2.0, float -2.0)
  %bmx = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float 2.0, float 2.0)
  %wb0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %bmn, 0
  %wb = insertvalue %struct.Bounds3f %wb0, %struct.Vec3f %bmx, 1
  call void @pbrt_light_preprocess(ptr %ul, ptr null, %struct.Bounds3f %wb)

  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %swl, 0
  %u2 = insertvalue %struct.Vec2f { float 0.25, float 0.25 }, float 0.25, 1
  %dir_up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)

  ; Fix 1a: UniformInfiniteLight SampleLi & PDF_Li with allow_inc=0 vs allow_inc=1
  %s_u0 = call %struct.LightLiSample @pbrt_light_sample_li(ptr %ul, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec2f %u2, float 0.5, <4 x float> %lams, i32 0)
  %s_u1 = call %struct.LightLiSample @pbrt_light_sample_li(ptr %ul, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec2f %u2, float 0.5, <4 x float> %lams, i32 1)
  %uv0 = extractvalue %struct.LightLiSample %s_u0, 5
  %uv1 = extractvalue %struct.LightLiSample %s_u1, 5
  %updf0 = call float @pbrt_light_pdf_li(ptr %ul, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %dir_up, i32 0, %struct.Vec2f zeroinitializer)
  %updf1 = call float @pbrt_light_pdf_li(ptr %ul, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %dir_up, i32 1, %struct.Vec2f zeroinitializer)
  %f1_a = icmp eq i32 %uv0, 1
  %f1_b = icmp eq i32 %uv1, 0
  %f1_c = fcmp ogt float %updf0, 0.0
  %f1_d = fcmp oeq float %updf1, 0.0

  ; Fix 1b: 2x2 ImageInfiniteLight with bright (0,0)=(10,10,10) and 3 dim pixels (1,1,1)
  %ok_im = call i32 @lml_img_init(ptr %img, i32 2, i32 2, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 0, float 10.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 1, float 10.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 0, i32 2, float 10.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 0, i32 2, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 0, i32 1, i32 2, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 1, i32 1, i32 2, float 1.0)

  %ik = getelementptr %struct.PbrtLight, ptr %il, i64 0, i32 0
  %ix = getelementptr %struct.PbrtLight, ptr %il, i64 0, i32 1
  %ic = getelementptr %struct.PbrtLight, ptr %il, i64 0, i32 2
  %is = getelementptr %struct.PbrtLight, ptr %il, i64 0, i32 3
  %ip = getelementptr %struct.PbrtLight, ptr %il, i64 0, i32 11
  store i32 5, ptr %ik, align 4
  call void @pbrt_xform_identity(ptr %ix)
  store %struct.Vec3f %w1, ptr %ic, align 4
  store float 1.0, ptr %is, align 4
  store ptr %img, ptr %ip, align 8
  call void @pbrt_light_preprocess(ptr %il, ptr null, %struct.Bounds3f %wb)

  %s_i1 = call %struct.LightLiSample @pbrt_light_sample_li(ptr %il, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec2f %u2, float 0.5, <4 x float> %lams, i32 1)
  %iv1 = extractvalue %struct.LightLiSample %s_i1, 5
  %ipdf_s = extractvalue %struct.LightLiSample %s_i1, 2
  %wi_br = extractvalue %struct.LightLiSample %s_i1, 1
  %pdf_br0 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_br, i32 0, %struct.Vec2f zeroinitializer)
  %pdf_br1 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_br, i32 1, %struct.Vec2f zeroinitializer)
  ; Dim pixel (1,1) direction: uv=(0.75, 0.75) -> compensated PDF must be 0, full PDF > 0
  %uv_dim0 = insertvalue %struct.Vec2f undef, float 0.75, 0
  %uv_dim = insertvalue %struct.Vec2f %uv_dim0, float 0.75, 1
  %wi_dim = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv_dim)
  %pdf_dm0 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_dim, i32 0, %struct.Vec2f zeroinitializer)
  %pdf_dm1 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_dim, i32 1, %struct.Vec2f zeroinitializer)

  %f1_e = icmp eq i32 %iv1, 1
  %f1_f = fcmp ogt float %ipdf_s, 0.0
  %f1_g = fcmp ogt float %pdf_br1, %pdf_br0
  %f1_h = fcmp ogt float %pdf_dm0, 0.0
  %f1_i = fcmp oeq float %pdf_dm1, 0.0
  %f1_0 = and i1 %f1_a, %f1_b
  %f1_1 = and i1 %f1_c, %f1_d
  %f1_2 = and i1 %f1_e, %f1_f
  %f1_3 = and i1 %f1_g, %f1_h
  %f1_01 = and i1 %f1_0, %f1_1
  %f1_23 = and i1 %f1_2, %f1_3
  %f1_03 = and i1 %f1_01, %f1_23
  %f1_ok = and i1 %f1_03, %f1_i
  %f1_ok_i = zext i1 %f1_ok to i32
  call void @lml_test_record(ptr @t_fix1, i32 %f1_ok_i)

  ; --- Fix 4: InfiniteLight power = 4*pi^2*R^2 (Uniform + Image) ---
  %upow_p = getelementptr %struct.PbrtLight, ptr %ul, i64 0, i32 15
  %upow = load float, ptr %upow_p, align 4
  ; Expected = 1.0 * CIE_Y_integral * 4*pi^2 * 12 = 50622.492
  %exp_pow = fadd float f0x4745BE7E, 0.0
  %u_rel_d = fsub float %upow, %exp_pow
  %u_rel_a = call float @llvm.fabs.f32(float %u_rel_d)
  %u_rel = fdiv float %u_rel_a, %exp_pow
  %f4_u = fcmp olt float %u_rel, f0x3C23D70A ; < 1%

  ; Uniform 2x2 ImageInfiniteLight (all 1.0)
  %ok_imu = call i32 @lml_img_init(ptr %img_u, i32 2, i32 2, i32 3, i32 2, i32 0)
  call void @lml_img_set_channel(ptr %img_u, i32 0, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 0, i32 0, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 0, i32 0, i32 2, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 1, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 1, i32 0, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 1, i32 0, i32 2, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 0, i32 1, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 0, i32 1, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 0, i32 1, i32 2, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 1, i32 1, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 1, i32 1, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img_u, i32 1, i32 1, i32 2, float 1.0)
  %iuk = getelementptr %struct.PbrtLight, ptr %il_u, i64 0, i32 0
  %iux = getelementptr %struct.PbrtLight, ptr %il_u, i64 0, i32 1
  %iuc = getelementptr %struct.PbrtLight, ptr %il_u, i64 0, i32 2
  %ius = getelementptr %struct.PbrtLight, ptr %il_u, i64 0, i32 3
  %iup = getelementptr %struct.PbrtLight, ptr %il_u, i64 0, i32 11
  store i32 5, ptr %iuk, align 4
  call void @pbrt_xform_identity(ptr %iux)
  store %struct.Vec3f %w1, ptr %iuc, align 4
  store float 1.0, ptr %ius, align 4
  store ptr %img_u, ptr %iup, align 8
  call void @pbrt_light_preprocess(ptr %il_u, ptr null, %struct.Bounds3f %wb)

  %ipow_p = getelementptr %struct.PbrtLight, ptr %il_u, i64 0, i32 15
  %ipow = load float, ptr %ipow_p, align 4
  %i_rel_d = fsub float %ipow, %exp_pow
  %i_rel_a = call float @llvm.fabs.f32(float %i_rel_d)
  %i_rel = fdiv float %i_rel_a, %exp_pow
  %f4_i = fcmp olt float %i_rel, f0x3C23D70A
  %f4_ok = and i1 %f4_u, %f4_i
  %f4_ok_i = zext i1 %f4_ok to i32
  call void @lml_test_record(ptr @t_fix4, i32 %f4_ok_i)

  call void @pbrt_light_free(ptr %ul)
  call void @pbrt_light_free(ptr %il)
  call void @pbrt_light_free(ptr %il_u)
  call void @lml_img_free(ptr %img)
  call void @lml_img_free(ptr %img_u)
  ret void
}

; ============================================================================
; Fix 2 & Fix 5: DiffuseTransmission default 0.25, coateddiffuse texture roughness,
;                BumpMap du/dv ray-differential scaling, and default volpath
; ============================================================================

define internal void @test_fix2_and_fix5() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %si_a = alloca %struct.SurfaceInteraction, align 16
  %si_b = alloca %struct.SurfaceInteraction, align 16
  %si_z = alloca %struct.SurfaceInteraction, align 16

  call void @pbrt_scene_init(ptr %sc)
  ; Fix 5: default integrator_kind (field 4) == 1 (volpath)
  %ik_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 4
  %ik_def = load i32, ptr %ik_p, align 4
  %f5_ok = icmp eq i32 %ik_def, 1
  %f5_ok_i = zext i1 %f5_ok to i32
  call void @lml_test_record(ptr @t_fix5, i32 %f5_ok_i)

  ; Fix 2: parse inline scene with diffusetransmission, coateddiffuse texture roughness, fbm displacement
  %wr = call i32 @test_write_scene(ptr @p_tmp_sc, ptr @s_fix2)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_sc, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_sc)

  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %texs = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %nm = load i32, ptr %nm_p, align 4
  %has4 = icmp sge i32 %nm, 4
  br i1 %has4, label %chk_f2, label %fail_f2

chk_f2:
  ; mats[1] = diffusetransmission -> kind=3, r0=(0.25,0.25,0.25), r1=(0.25,0.25,0.25)
  %m1 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  %m1k = load i32, ptr %m1, align 4
  %m1r_p = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 4
  %m1t_p = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 5
  %m1r = load %struct.Vec3f, ptr %m1r_p, align 4
  %m1t = load %struct.Vec3f, ptr %m1t_p, align 4
  %r1x = extractvalue %struct.Vec3f %m1r, 0
  %r1y = extractvalue %struct.Vec3f %m1r, 1
  %r1z = extractvalue %struct.Vec3f %m1r, 2
  %t1x = extractvalue %struct.Vec3f %m1t, 0
  %t1y = extractvalue %struct.Vec3f %m1t, 1
  %t1z = extractvalue %struct.Vec3f %m1t, 2
  %dt_k = icmp eq i32 %m1k, 3
  %dt_rx = fcmp oeq float %r1x, 0.25
  %dt_ry = fcmp oeq float %r1y, 0.25
  %dt_rz = fcmp oeq float %r1z, 0.25
  %dt_tx = fcmp oeq float %t1x, 0.25
  %dt_ty = fcmp oeq float %t1y, 0.25
  %dt_tz = fcmp oeq float %t1z, 0.25
  %dt0 = and i1 %dt_k, %dt_rx
  %dt1 = and i1 %dt_ry, %dt_rz
  %dt2 = and i1 %dt_tx, %dt_ty
  %dt01 = and i1 %dt0, %dt1
  %dt23 = and i1 %dt2, %dt_tz
  %dt_ok = and i1 %dt01, %dt23

  ; mats[2] = coateddiffuse with "texture roughness" -> kind=4, f2 >= 0, f3 >= 0
  %m2 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  %m2k = load i32, ptr %m2, align 4
  %m2_u_p = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 2
  %m2_v_p = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 3
  %m2_u = load i32, ptr %m2_u_p, align 4
  %m2_v = load i32, ptr %m2_v_p, align 4
  %cd_k = icmp eq i32 %m2k, 4
  %cd_u = icmp sge i32 %m2_u, 0
  %cd_v = icmp sge i32 %m2_v, 0
  %cd0 = and i1 %cd_k, %cd_u
  %cd_ok = and i1 %cd0, %cd_v

  ; mats[3] = diffuse with fbm displacement -> apply_bump_map_diff with small vs large du/dv
  %sisz_p2 = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %sisz2 = ptrtoint ptr %sisz_p2 to i64
  call void @llvm.memset.p0.i64(ptr %si_a, i8 0, i64 %sisz2, i1 false)
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float f0x3EBD70A4, float 0.25, float 0.125)
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %dx = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %dy = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %uv0 = insertvalue %struct.Vec2f { float 0.25, float 0.25 }, float 0.25, 1
  %sa_p = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 0
  %sa_n = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 3
  %sa_ns = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 4
  %sa_du = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 17
  %sa_dv = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 18
  %sa_uv = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 7
  %sa_m = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 9
  store %struct.Vec3f %p0, ptr %sa_p, align 4
  store %struct.Vec3f %nz, ptr %sa_n, align 4
  store %struct.Vec3f %nz, ptr %sa_ns, align 4
  store %struct.Vec3f %dx, ptr %sa_du, align 4
  store %struct.Vec3f %dy, ptr %sa_dv, align 4
  store %struct.Vec2f %uv0, ptr %sa_uv, align 4
  store i32 3, ptr %sa_m, align 4

  ; Copy si_a into si_b and si_z
  %si_val = load %struct.SurfaceInteraction, ptr %si_a, align 4
  store %struct.SurfaceInteraction %si_val, ptr %si_b, align 4
  store %struct.SurfaceInteraction %si_val, ptr %si_z, align 4

  %uvd_sm_uv = insertelement <4 x float> <float f0x3A83126F, float 0.0, float f0x3A83126F, float 0.0>, float f0x3A83126F, i32 1
  %uvd_sm = insertvalue %struct.TextureDiffs zeroinitializer, <4 x float> %uvd_sm_uv, 0
  %uvd_lg_uv = insertelement <4 x float> <float 0.25, float 0.25, float 0.25, float 0.25>, float 0.25, i32 3
  %uvd_lg = insertvalue %struct.TextureDiffs zeroinitializer, <4 x float> %uvd_lg_uv, 0
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_a, %struct.TextureDiffs %uvd_sm)
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_b, %struct.TextureDiffs %uvd_lg)
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_z, %struct.TextureDiffs zeroinitializer)

  %ns_a = load %struct.Vec3f, ptr %sa_ns, align 4
  %sb_ns = getelementptr %struct.SurfaceInteraction, ptr %si_b, i64 0, i32 4
  %ns_b = load %struct.Vec3f, ptr %sb_ns, align 4
  %sz_ns = getelementptr %struct.SurfaceInteraction, ptr %si_z, i64 0, i32 4
  %ns_z = load %struct.Vec3f, ptr %sz_ns, align 4

  %nax = extractvalue %struct.Vec3f %ns_a, 0
  %nay = extractvalue %struct.Vec3f %ns_a, 1
  %naz = extractvalue %struct.Vec3f %ns_a, 2
  %nbx = extractvalue %struct.Vec3f %ns_b, 0
  %nby = extractvalue %struct.Vec3f %ns_b, 1
  %nzx = extractvalue %struct.Vec3f %ns_z, 0
  %nzy = extractvalue %struct.Vec3f %ns_z, 1
  %anax = call float @llvm.fabs.f32(float %nax)
  %anay = call float @llvm.fabs.f32(float %nay)
  %tilt_a = fadd float %anax, %anay
  %anzx = call float @llvm.fabs.f32(float %nzx)
  %anzy = call float @llvm.fabs.f32(float %nzy)
  %tilt_z = fadd float %anzx, %anzy
  %dabx = fsub float %nax, %nbx
  %daby = fsub float %nay, %nby
  %adabx = call float @llvm.fabs.f32(float %dabx)
  %adaby = call float @llvm.fabs.f32(float %daby)
  %diff_ab = fadd float %adabx, %adaby

  %bm_0 = fcmp ogt float %tilt_a, f0x38D1B717 ; > 1e-4
  %bm_1 = fcmp ogt float %tilt_z, f0x38D1B717
  %bm_2 = fcmp ogt float %diff_ab, f0x3A83126F ; small vs large du/dv differ > 1e-3
  %bm_3 = fcmp ogt float %naz, 0.0
  %bm01 = and i1 %bm_0, %bm_1
  %bm23 = and i1 %bm_2, %bm_3
  %bm_ok = and i1 %bm01, %bm23

  %f2_0 = and i1 %dt_ok, %cd_ok
  %f2_ok = and i1 %f2_0, %bm_ok
  %f2_ok_i = zext i1 %f2_ok to i32
  call void @lml_test_record(ptr @t_fix2, i32 %f2_ok_i)
  call void @pbrt_scene_free(ptr %sc)
  ret void

fail_f2:
  call void @lml_test_record(ptr @t_fix2, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

; ============================================================================
; Fix 3: nikon_d850 XYZFromSensorRGB row 0, filter integrals, AddSplat filter
; ============================================================================

define internal void @test_fix3() nounwind {
entry:
  %mat = alloca [9 x float], align 4
  %flt = alloca %struct.PbrtFilter, align 4
  %film = alloca %struct.PbrtFilm, align 16
  %img = alloca %struct.PbrtImage, align 8
  %film_b = alloca %struct.PbrtFilm, align 16
  %img_b = alloca %struct.PbrtImage, align 8

  ; 1. nikon_d850 (sid=13, whitebalance=6000K matching explosion.pbrt) XYZFromSensorRGB row 0 == [1.557633, 0.272587, 0.176340]
  %ok_m = call i32 @pbrt_film_sensor_xyz_from_rgb(i32 13, float 6000.0, ptr %mat)
  %m0p = getelementptr [9 x float], ptr %mat, i64 0, i64 0
  %m1p = getelementptr [9 x float], ptr %mat, i64 0, i64 1
  %m2p = getelementptr [9 x float], ptr %mat, i64 0, i64 2
  %m0 = load float, ptr %m0p, align 4
  %m1 = load float, ptr %m1p, align 4
  %m2 = load float, ptr %m2p, align 4
  %nm_r = icmp eq i32 %ok_m, 1
  %nm_0 = call i1 @approx_f(float %m0, float f0x3FC76085, float f0x38D1B717)
  %nm_1 = call i1 @approx_f(float %m1, float f0x3E8B9086, float f0x38D1B717)
  %nm_2 = call i1 @approx_f(float %m2, float f0x3E349279, float f0x38D1B717)
  %nm01 = and i1 %nm_r, %nm_0
  %nm23 = and i1 %nm_1, %nm_2
  %nm_ok = and i1 %nm01, %nm23

  ; 2. Filter integrals: Box(0.5,0.5)=1.0, Triangle(2,2)=16.0, Mitchell(2,2)=1.0, Gaussian(2.5,2.5,0.75)>0, Lanczos(3,3,3)>0
  %fk = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %frx = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %fry = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %fpa = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %fpb = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4

  store i32 0, ptr %fk, align 4
  store float 0.5, ptr %frx, align 4
  store float 0.5, ptr %fry, align 4
  %ib = call float @pbrt_filter_integral(ptr %flt)
  %ib_ok = call i1 @approx_f(float %ib, float 1.0, float f0x38D1B717)

  store i32 1, ptr %fk, align 4
  store float 2.0, ptr %frx, align 4
  store float 2.0, ptr %fry, align 4
  %it = call float @pbrt_filter_integral(ptr %flt)
  %it_ok = call i1 @approx_f(float %it, float 16.0, float f0x38D1B717)

  store i32 3, ptr %fk, align 4
  store float 2.0, ptr %frx, align 4
  store float 2.0, ptr %fry, align 4
  %im = call float @pbrt_filter_integral(ptr %flt)
  %im_ok = call i1 @approx_f(float %im, float 1.0, float f0x38D1B717)

  store i32 4, ptr %fk, align 4
  store float 3.0, ptr %frx, align 4
  store float 3.0, ptr %fry, align 4
  store float 3.0, ptr %fpa, align 4
  %is = call float @pbrt_filter_integral(ptr %flt)
  %is_ok = call i1 @approx_f(float %is, float f0x3F7D2CCC, float f0x3727C5AC)

  store i32 2, ptr %fk, align 4
  store float 2.5, ptr %frx, align 4
  store float 2.5, ptr %fry, align 4
  store float 0.75, ptr %fpa, align 4
  store float 0.0, ptr %fpb, align 4
  %ig = call float @pbrt_filter_integral(ptr %flt)
  ; v4 GaussianFilter::Integral at radius 2.5, sigma .75 (normalized Gaussian).
  %ig_ok = call i1 @approx_f(float %ig, float f0x3F7A53FE, float f0x33D6BF95)

  %fi0 = and i1 %ib_ok, %it_ok
  %fi1 = and i1 %im_ok, %is_ok
  %fi01 = and i1 %fi0, %fi1
  %fi_ok = and i1 %fi01, %ig_ok

  ; 3. AddSplat with Gaussian filter (rx=ry=1.5, sigma=0.5) on 8x8 film with crop [1..7)x[1..7)
  %ok_fl = call i32 @pbrt_film_init(ptr %film, i32 8, i32 8, i32 1, i32 1, i32 7, i32 7, float 1000.0, ptr %flt)
  call void @pbrt_film_alloc_splats(ptr %film)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %L1 = insertelement <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, float 1.0, i32 0
  %p_ctr0 = insertvalue %struct.Vec2f undef, float 4.5, 0
  %p_ctr = insertvalue %struct.Vec2f %p_ctr0, float 4.5, 1
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %p_ctr, <4 x float> %L1, %struct.SampledWavelengths %swl)
  ; Out-of-bounds splat must be safely ignored
  %p_oob0 = insertvalue %struct.Vec2f undef, float -10.0, 0
  %p_oob = insertvalue %struct.Vec2f %p_oob0, float -10.0, 1
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %p_oob, <4 x float> %L1, %struct.SampledWavelengths %swl)

  %ok_ti = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  ; In crop [1..7)x[1..7), film (4,4) -> img (3,3), neighbor (5,4) -> img (4,3), (4,5) -> img (3,4)
  %vc = call float @lml_img_get_channel(ptr %img, i32 3, i32 3, i32 0, i32 3)
  %vr = call float @lml_img_get_channel(ptr %img, i32 4, i32 3, i32 0, i32 3)
  %vd = call float @lml_img_get_channel(ptr %img, i32 3, i32 4, i32 0, i32 3)
  %vf = call float @lml_img_get_channel(ptr %img, i32 0, i32 0, i32 0, i32 3)
  %sp_0 = fcmp ogt float %vc, 0.0
  %sp_1 = fcmp ogt float %vr, 0.0
  %sp_2 = fcmp ogt float %vd, 0.0
  %sp_3 = fcmp ogt float %vc, %vr
  %sp_4 = fcmp oeq float %vf, 0.0
  %sp_sym = call i1 @approx_f(float %vr, float %vd, float f0x38D1B717)

  ; Sum R over all 6x6 pixels in crop image and verify energy conservation vs a Box-filtered single-pixel film
  br label %sum_y
sum_y:
  %sy = phi i32 [ 0, %entry ], [ %sy1, %sum_y_next ]
  %acc_y = phi float [ 0.0, %entry ], [ %acc_n, %sum_y_next ]
  %syd = icmp sge i32 %sy, 6
  br i1 %syd, label %sum_done, label %sum_x
sum_x:
  %sx = phi i32 [ 0, %sum_y ], [ %sx1, %sum_x ]
  %acc_x = phi float [ %acc_y, %sum_y ], [ %acc_n, %sum_x ]
  %pv = call float @lml_img_get_channel(ptr %img, i32 %sx, i32 %sy, i32 0, i32 3)
  %acc_n = fadd float %acc_x, %pv
  %sx1 = add i32 %sx, 1
  %sxm = icmp slt i32 %sx1, 6
  br i1 %sxm, label %sum_x, label %sum_y_next
sum_y_next:
  %sy1 = add i32 %sy, 1
  br label %sum_y

sum_done:
  ; Compare total splat R sum against single-pixel Box(0.5,0.5) film splat (exact energy conservation!)
  store i32 0, ptr %fk, align 4
  store float 0.5, ptr %frx, align 4
  store float 0.5, ptr %fry, align 4
  %ok_fb = call i32 @pbrt_film_init(ptr %film_b, i32 8, i32 8, i32 0, i32 0, i32 8, i32 8, float 1000.0, ptr %flt)
  call void @pbrt_film_alloc_splats(ptr %film_b)
  call void @pbrt_film_add_splat_f(ptr %film_b, %struct.Vec2f %p_ctr, <4 x float> %L1, %struct.SampledWavelengths %swl)
  %ok_tb = call i32 @pbrt_film_to_image(ptr %film_b, float 1.0, ptr %img_b)
  %ref_r = call float @lml_img_get_channel(ptr %img_b, i32 4, i32 4, i32 0, i32 3)
  %ediff = fsub float %acc_y, %ref_r
  %eadiff = call float @llvm.fabs.f32(float %ediff)
  %erel = fdiv float %eadiff, %ref_r
  %sp_energy = fcmp olt float %erel, f0x3CA3D70A ; < 2%

  %sp01 = and i1 %sp_0, %sp_1
  %sp23 = and i1 %sp_2, %sp_3
  %sp45 = and i1 %sp_4, %sp_sym
  %sp03 = and i1 %sp01, %sp23
  %sp05 = and i1 %sp03, %sp45
  %sp_ok = and i1 %sp05, %sp_energy

  %nm_ok_i = zext i1 %nm_ok to i32
  %fi_ok_i = zext i1 %fi_ok to i32
  %sp_ok_i = zext i1 %sp_ok to i32
  call void @lml_test_record(ptr @t_fix3a, i32 %nm_ok_i)
  call void @lml_test_record(ptr @t_fix3b, i32 %fi_ok_i)
  call void @lml_test_record(ptr @t_fix3c, i32 %sp_ok_i)

  call void @lml_img_free(ptr %img)
  call void @lml_img_free(ptr %img_b)
  call void @pbrt_film_free(ptr %film)
  call void @pbrt_film_free(ptr %film_b)
  ret void
}

; ============================================================================
; Fix 6: BSDF Regularize() + pure-delta override + parser "bool regularize"
; ============================================================================

define internal void @test_fix6() nounwind {
entry:
  %mats = alloca [2 x %struct.PbrtMaterial], align 16
  %pdf_a = alloca float, align 4
  %sc = alloca %struct.PbrtScene, align 16
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 ptrtoint (ptr getelementptr ([2 x %struct.PbrtMaterial], ptr null, i32 1) to i64), i1 false)

  ; 1. Direct pbrt_tr_regularize checks:
  ; (0,0)->(0.1,0.1); (0.08,0.2)->(0.16,0.3); (0.5,0.05)->(0.5,0.1)
  %tr0 = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz zeroinitializer)
  %a0x = extractvalue %struct.TrowbridgeReitz %tr0, 0
  %a0y = extractvalue %struct.TrowbridgeReitz %tr0, 1
  %r0x = call i1 @approx_f(float %a0x, float f0x3DCCCCCD, float f0x38D1B717)
  %r0y = call i1 @approx_f(float %a0y, float f0x3DCCCCCD, float f0x38D1B717)

  %t1_in0 = insertvalue %struct.TrowbridgeReitz undef, float f0x3DA3D70A, 0 ; 0.08
  %t1_in = insertvalue %struct.TrowbridgeReitz %t1_in0, float f0x3E4CCCCD, 1 ; 0.2
  %tr1 = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz %t1_in)
  %a1x = extractvalue %struct.TrowbridgeReitz %tr1, 0
  %a1y = extractvalue %struct.TrowbridgeReitz %tr1, 1
  %r1x = call i1 @approx_f(float %a1x, float f0x3E23D70A, float f0x38D1B717) ; 0.16
  %r1y = call i1 @approx_f(float %a1y, float f0x3E99999A, float f0x38D1B717) ; 0.3

  %t2_in0 = insertvalue %struct.TrowbridgeReitz undef, float 0.5, 0
  %t2_in = insertvalue %struct.TrowbridgeReitz %t2_in0, float f0x3D4CCCCD, 1 ; 0.05
  %tr2 = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz %t2_in)
  %a2x = extractvalue %struct.TrowbridgeReitz %tr2, 0
  %a2y = extractvalue %struct.TrowbridgeReitz %tr2, 1
  %r2x = call i1 @approx_f(float %a2x, float 0.5, float f0x38D1B717)
  %r2y = call i1 @approx_f(float %a2y, float f0x3DCCCCCD, float f0x38D1B717) ; 0.1

  ; 2. Smooth dielectric (mats[0]) & smooth conductor (mats[1]) pure-delta check
  %m0 = getelementptr [2 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 0
  %m0k = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 0
  %m0e = getelementptr %struct.PbrtMaterial, ptr %m0, i64 0, i32 9
  store i32 2, ptr %m0k, align 4
  store float 1.5, ptr %m0e, align 4
  call void @pbrt_material_bake(ptr %m0, ptr null, i32 0)

  %m1 = getelementptr [2 x %struct.PbrtMaterial], ptr %mats, i64 0, i64 1
  %m1k = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 0
  %m1r0 = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 4
  %m1r1 = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 5
  store i32 1, ptr %m1k, align 4
  %c_eta = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %c_k = call %struct.Vec3f @pbrt_vec3_make(float 4.0, float 4.0, float 4.0)
  store %struct.Vec3f %c_eta, ptr %m1r0, align 4
  store %struct.Vec3f %c_k, ptr %m1r1, align 4
  call void @pbrt_material_bake(ptr %m1, ptr null, i32 0)

  %d0_0 = call i32 @pbrt_mat_is_pure_delta_reg(ptr %mats, i32 2, i32 0, i32 0)
  %d0_1 = call i32 @pbrt_mat_is_pure_delta_reg(ptr %mats, i32 2, i32 0, i32 1)
  %d1_0 = call i32 @pbrt_mat_is_pure_delta_reg(ptr %mats, i32 2, i32 1, i32 0)
  %d1_1 = call i32 @pbrt_mat_is_pure_delta_reg(ptr %mats, i32 2, i32 1, i32 1)
  %dp_ok0 = icmp eq i32 %d0_0, 1
  %dp_ok1 = icmp eq i32 %d0_1, 0
  %dp_ok2 = icmp eq i32 %d1_0, 1
  %dp_ok3 = icmp eq i32 %d1_1, 0

  ; Evaluate smooth dielectric f(wo, wi) with reg=0 (must be 0) vs reg=1 (must be > 0)
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %dpdu = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %wi0 = call %struct.Vec3f @pbrt_vec3_make(float f0x3DCCCCCD, float 0.0, float 1.0)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi0)
  %lams = insertelement <4 x float> <float 500.0, float 550.0, float 600.0, float 650.0>, float 500.0, i32 0
  %f_nr = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 -1, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo0, %struct.Vec3f %wi, <4 x float> %lams, i32 0, i32 0, ptr %pdf_a)
  %p_nr = load float, ptr %pdf_a, align 4
  %f_rg = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 -1, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %wo0, %struct.Vec3f %wi, <4 x float> %lams, i32 0, i32 1, ptr %pdf_a)
  %p_rg = load float, ptr %pdf_a, align 4
  %fnr0 = extractelement <4 x float> %f_nr, i32 0
  %frg0 = extractelement <4 x float> %f_rg, i32 0
  %ev_ok0 = fcmp oeq float %fnr0, 0.0
  %ev_ok1 = fcmp oeq float %p_nr, 0.0
  %ev_ok2 = fcmp ogt float %frg0, 0.0
  %ev_ok3 = fcmp ogt float %p_rg, 0.0

  ; 3. Parser reads "bool regularize" true into PbrtScene.extra_int (field 34) == 1
  call void @pbrt_scene_init(ptr %sc)
  %ei_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 34
  %ei_def = load i32, ptr %ei_p, align 4
  %wr = call i32 @test_write_scene(ptr @p_tmp_reg, ptr @s_fix6)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_reg, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_reg)
  %ei_set = load i32, ptr %ei_p, align 4
  %ps_ok0 = icmp eq i32 %ei_def, 0
  %ps_ok1 = icmp eq i32 %ei_set, 1
  call void @pbrt_scene_free(ptr %sc)

  %a = and i1 %r0x, %r0y
  %b = and i1 %r1x, %r1y
  %c = and i1 %r2x, %r2y
  %d = and i1 %dp_ok0, %dp_ok1
  %e = and i1 %dp_ok2, %dp_ok3
  %f = and i1 %ev_ok0, %ev_ok1
  %g = and i1 %ev_ok2, %ev_ok3
  %h = and i1 %ps_ok0, %ps_ok1
  %ab = and i1 %a, %b
  %cd = and i1 %c, %d
  %ef = and i1 %e, %f
  %gh = and i1 %g, %h
  %abcd = and i1 %ab, %cd
  %efgh = and i1 %ef, %gh
  %ok6 = and i1 %abcd, %efgh
  %ok6_i = zext i1 %ok6 to i32
  call void @lml_test_record(ptr @t_fix6, i32 %ok6_i)
  ret void
}

; ============================================================================
; Fix 7: Dispersive dielectric spectral eta (glass-BK7 & inline) + TerminateSecondary()
; ============================================================================

define internal void @test_fix7() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %swl_p = alloca %struct.SampledWavelengths, align 16
  call void @pbrt_scene_init(ptr %sc)
  %wr = call i32 @test_write_scene(ptr @p_tmp_disp, ptr @s_fix7)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_disp, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_disp)

  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %nm = load i32, ptr %nm_p, align 4
  %has3 = icmp sge i32 %nm, 3
  br i1 %has3, label %chk_f7, label %fail_f7

chk_f7:
  ; mats[1] = glass-BK7: f12 & 0xFF00 != 0, eta(400) ~ 1.5308, eta(700) ~ 1.5131
  %m1 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  %m1_f12p = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 12
  %m1_f12 = load i32, ptr %m1_f12p, align 4
  %m1_sp = and i32 %m1_f12, 65280
  %bk7_named = icmp ne i32 %m1_sp, 0
  ; v4 PiecewiseLinearSpectrum, four observed BK7 wavelengths (#266).
  %glass0 = call float @pbrt_mat_eval_eta(ptr %m1, float 399.88922119140625)
  %eta_ok0 = fcmp oeq float %glass0, f0x3FC3F578
  %glass1 = call float @pbrt_mat_eval_eta(ptr %m1, float 559.97235107421875)
  %eta_ok1 = fcmp oeq float %glass1, f0x3FC24F36
  %glass2 = call float @pbrt_mat_eval_eta(ptr %m1, float 504.6134033203125)
  %eta_ok2 = fcmp oeq float %glass2, f0x3FC2B46A
  %glass3 = call float @pbrt_mat_eval_eta(ptr %m1, float 735.349609375)
  %eta_ok3 = fcmp oeq float %glass3, f0x3FC18F18
  %eta01 = and i1 %eta_ok0, %eta_ok1
  %eta23 = and i1 %eta_ok2, %eta_ok3
  %all_eta = and i1 %eta01, %eta23
  %bk7_fl = and i1 %bk7_named, %all_eta
  %e_400 = call float @pbrt_mat_eval_eta(ptr %m1, float 400.0)
  %e_700 = call float @pbrt_mat_eval_eta(ptr %m1, float 700.0)
  %bk7_0 = call i1 @approx_f(float %e_400, float f0x3FC3F141, float f0x3C23D70A) ; 1.5308 +- 0.01
  %bk7_1 = call i1 @approx_f(float %e_700, float f0x3FC1AD43, float f0x3C23D70A) ; 1.5131 +- 0.01
  %bk7_d = fsub float %e_400, %e_700
  %bk7_2 = fcmp ogt float %bk7_d, f0x3C23D70A ; normal dispersion > 0.01

  ; [400 1.6 700 1.4] has zero support outside its endpoints. Eta then falls back to one.
  %m2 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  %m2_f12p = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 12
  %m2_f12 = load i32, ptr %m2_f12p, align 4
  %m2_sp = and i32 %m2_f12, 65280
  %inl_fl = icmp ne i32 %m2_sp, 0
  %ie_360 = call float @pbrt_mat_eval_eta(ptr %m2, float 360.0)
  %ie_550 = call float @pbrt_mat_eval_eta(ptr %m2, float 550.0)
  %ie_800 = call float @pbrt_mat_eval_eta(ptr %m2, float 800.0)
  %inl_0 = fcmp oeq float %ie_360, 1.0
  %inl_1 = call i1 @approx_f(float %ie_550, float 1.5, float f0x38D1B717)
  %inl_2 = fcmp oeq float %ie_800, 1.0

  ; TerminateSecondary() + idempotency + unbiased hero-only pbrt_swl_to_xyz
  %swl0 = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float f0x3EBD70A4)
  %pdf0_v = extractvalue %struct.SampledWavelengths %swl0, 1
  %p0_orig = extractelement <4 x float> %pdf0_v, i32 0
  %swl1 = call %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths %swl0)
  store %struct.SampledWavelengths %swl1, ptr %swl_p, align 16
  call void @pbrt_swl_terminate_secondary_ptr(ptr %swl_p) ; second call must be a no-op!
  %swl2 = load %struct.SampledWavelengths, ptr %swl_p, align 16
  %pdf2_v = extractvalue %struct.SampledWavelengths %swl2, 1
  %p0_t = extractelement <4 x float> %pdf2_v, i32 0
  %p1_t = extractelement <4 x float> %pdf2_v, i32 1
  %p2_t = extractelement <4 x float> %pdf2_v, i32 2
  %p3_t = extractelement <4 x float> %pdf2_v, i32 3
  %p0_exp = fmul float %p0_orig, 0.25
  %ts_0 = call i1 @approx_f(float %p0_t, float %p0_exp, float f0x38D1B717)
  %ts_1 = fcmp oeq float %p1_t, 0.0
  %ts_2 = fcmp oeq float %p2_t, 0.0
  %ts_3 = fcmp oeq float %p3_t, 0.0
  ; Evaluate XYZ of unit spectrum under terminated swl -> finite positive Y
  %one4 = insertelement <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, float 1.0, i32 0
  %xyz_t = call %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> %one4, %struct.SampledWavelengths %swl2)
  %yt = extractvalue %struct.Vec3f %xyz_t, 1
  %ts_y0 = fcmp ogt float %yt, 0.0
  %ts_y1 = fcmp olt float %yt, 100.0
  %ts_y = and i1 %ts_y0, %ts_y1

  %a0 = and i1 %bk7_fl, %bk7_0
  %a1 = and i1 %bk7_1, %bk7_2
  %b0 = and i1 %inl_fl, %inl_0
  %b1 = and i1 %inl_1, %inl_2
  %c0 = and i1 %ts_0, %ts_1
  %c1 = and i1 %ts_2, %ts_3
  %aa = and i1 %a0, %a1
  %bb = and i1 %b0, %b1
  %cc = and i1 %c0, %c1
  %ab = and i1 %aa, %bb
  %cd = and i1 %cc, %ts_y
  %ok7 = and i1 %ab, %cd
  %ok7_i = zext i1 %ok7 to i32
  call void @lml_test_record(ptr @t_fix7, i32 %ok7_i)
  call void @pbrt_scene_free(ptr %sc)
  ret void

fail_f7:
  call void @lml_test_record(ptr @t_fix7, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

; ============================================================================
; Fix 8: Exact pbrt-v4 100x64 TabulatedBSSRDF (ComputeBeamDiffusionBSSRDF,
;        Skin1 Rd match, InvertCatmullRom roundtrip, SampleSr/Sr/PDF_Sr consistency)
; ============================================================================

define internal void @test_fix8_tabulated_bssrdf() nounwind {
entry:
  %sa_a = alloca <4 x float>, align 16
  %ss_a = alloca <4 x float>, align 16

  ; 1. ComputeBeamDiffusionBSSRDF(g=0, eta=1.5) & cache reuse
  %tbl0 = call ptr @pbrt_bssrdf_table_get_or_create(float 0.0, float 1.5)
  %tbl1 = call ptr @pbrt_bssrdf_table_get_or_create(float 0.0, float 1.5)
  %t_ok0 = icmp ne ptr %tbl0, null
  %t_ok1 = icmp eq ptr %tbl0, %tbl1
  %t_ok = and i1 %t_ok0, %t_ok1

  ; 2. Skin1 (scale=10) R/G/B exact v4 integrated Rd: R~0.36927, G~0.16908, B~0.09171 (<0.2%)
  %rd_r = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl0, float f0x3F75637B) ; rho_R = 0.9585492
  %rd_g = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl0, float f0x3F568D69) ; rho_G = 0.8380952
  %rd_b = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl0, float f0x3F2D87BB) ; rho_B = 0.6778523
  %ok_r = call i1 @approx_f(float %rd_r, float f0x3EBD10F5, float f0x3A03126F) ; 0.36927 +- 0.0005
  %ok_g = call i1 @approx_f(float %rd_g, float f0x3E2D234F, float f0x399D4952) ; 0.16908 +- 0.0003
  %ok_b = call i1 @approx_f(float %rd_b, float f0x3DBBD274, float f0x3951B717) ; 0.09171 +- 0.0002

  ; 3. SubsurfaceFromDiffuse / InvertCatmullRom roundtrip
  %re0 = insertelement <4 x float> undef, float %rd_r, i32 0
  %re1 = insertelement <4 x float> %re0, float %rd_g, i32 1
  %re2 = insertelement <4 x float> %re1, float %rd_b, i32 2
  %re_v = insertelement <4 x float> %re2, float 0.5, i32 3
  %mfp_v = insertelement <4 x float> <float f0x3DCCCCCD, float f0x3DCCCCCD, float f0x3DCCCCCD, float f0x3E4CCCCD>, float f0x3DCCCCCD, i32 0
  call void @pbrt_subsurface_from_diffuse(ptr %tbl0, <4 x float> %re_v, <4 x float> %mfp_v, ptr %sa_a, ptr %ss_a)
  %sa_v = load <4 x float>, ptr %sa_a, align 16
  %ss_v = load <4 x float>, ptr %ss_a, align 16
  %st_rec = fadd <4 x float> %sa_v, %ss_v
  %st0_r = extractelement <4 x float> %st_rec, i32 0
  %st3_r = extractelement <4 x float> %st_rec, i32 3
  %ss0_r = extractelement <4 x float> %ss_v, i32 0
  %ss1_r = extractelement <4 x float> %ss_v, i32 1
  %ss2_r = extractelement <4 x float> %ss_v, i32 2
  %ss3_r = extractelement <4 x float> %ss_v, i32 3
  %rho0_rec = fdiv float %ss0_r, %st0_r
  %st1_r = extractelement <4 x float> %st_rec, i32 1
  %st2_r = extractelement <4 x float> %st_rec, i32 2
  %rho1_rec = fdiv float %ss1_r, %st1_r
  %rho2_rec = fdiv float %ss2_r, %st2_r
  %rho3_rec = fdiv float %ss3_r, %st3_r
  %rd3_rt = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl0, float %rho3_rec)
  %ok_st0 = call i1 @approx_f(float %st0_r, float 10.0, float f0x3A83126F)
  %ok_st3 = call i1 @approx_f(float %st3_r, float 5.0, float f0x3A83126F)
  %ok_rt0 = call i1 @approx_f(float %rho0_rec, float f0x3F75637B, float f0x38D1B717)
  %ok_rt1 = call i1 @approx_f(float %rho1_rec, float f0x3F568D69, float f0x38D1B717)
  %ok_rt2 = call i1 @approx_f(float %rho2_rec, float f0x3F2D87BB, float f0x38D1B717)
  %ok_rt3 = call i1 @approx_f(float %rd3_rt, float 0.5, float f0x38D1B717)

  ; 4. SampleSr monotonicity & Sr(r) / PDF_Sr(r) == rhoEff consistency across all 4 wavelengths
  %r25 = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl0, float f0x40F70A3D, float f0x3F75637B, float 0.25)
  %r50 = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl0, float f0x40F70A3D, float f0x3F75637B, float 0.5)
  %r99 = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl0, float f0x40F70A3D, float f0x3F75637B, float f0x3F7FBE77)
  %m0 = fcmp ogt float %r25, 0.0
  %m1 = fcmp ogt float %r50, %r25
  %m2 = fcmp ogt float %r99, %r50
  %ok_mono0 = and i1 %m0, %m1
  %ok_mono = and i1 %ok_mono0, %m2

  %st_sk = insertelement <4 x float> <float f0x40F70A3D, float f0x41280000, float f0x416E6666, float f0x40F70A3D>, float f0x40F70A3D, i32 0
  %rho_sk = insertelement <4 x float> <float f0x3F75637B, float f0x3F568D69, float f0x3F2D87BB, float f0x3F75637B>, float f0x3F75637B, i32 0
  %sr_v = call <4 x float> @pbrt_tabulated_bssrdf_sr(ptr %tbl0, <4 x float> %st_sk, <4 x float> %rho_sk, float %r50)
  %pdf_v = call <4 x float> @pbrt_tabulated_bssrdf_pdf_sr(ptr %tbl0, <4 x float> %st_sk, <4 x float> %rho_sk, float %r50)
  %sr0 = extractelement <4 x float> %sr_v, i32 0
  %sr1 = extractelement <4 x float> %sr_v, i32 1
  %sr2 = extractelement <4 x float> %sr_v, i32 2
  %pf0 = extractelement <4 x float> %pdf_v, i32 0
  %pf1 = extractelement <4 x float> %pdf_v, i32 1
  %pf2 = extractelement <4 x float> %pdf_v, i32 2
  %rat0 = fdiv float %sr0, %pf0
  %rat1 = fdiv float %sr1, %pf1
  %rat2 = fdiv float %sr2, %pf2
  %ok_p0 = fcmp ogt float %pf0, 0.0
  %ok_rat0 = call i1 @approx_f(float %rat0, float %rd_r, float f0x38D1B717)
  %ok_rat1 = call i1 @approx_f(float %rat1, float %rd_g, float f0x38D1B717)
  %ok_rat2 = call i1 @approx_f(float %rat2, float %rd_b, float f0x38D1B717)

  %c0 = and i1 %t_ok, %ok_r
  %c1 = and i1 %ok_g, %ok_b
  %c2 = and i1 %ok_st0, %ok_st3
  %c3 = and i1 %ok_rt0, %ok_rt1
  %c4 = and i1 %ok_rt2, %ok_rt3
  %c5 = and i1 %ok_mono, %ok_p0
  %c6 = and i1 %ok_rat0, %ok_rat1
  %c01 = and i1 %c0, %c1
  %c23 = and i1 %c2, %c3
  %c45 = and i1 %c4, %c5
  %c67 = and i1 %c6, %ok_rat2
  %ca = and i1 %c01, %c23
  %cb = and i1 %c45, %c67
  %ok8 = and i1 %ca, %cb
  %ok8_i = zext i1 %ok8 to i32
  call void @lml_test_record(ptr @t_fix8, i32 %ok8_i)
  ret void
}

; ============================================================================
; Fix 9: Textured "reflectance" on conductor (kind=1) & coatedconductor (kind=5)
; ============================================================================

@s_hair_defaults = private unnamed_addr constant [173 x i8] c"WorldBegin\0AMaterial \22hair\22 \22float eumelanin\22 [0.78]\0AMaterial \22hair\22 \22rgb sigma_a\22 [0 0 0] \22float eta\22 [1.5] \22float beta_m\22 [0.4375] \22float beta_n\22 [0.25] \22float alpha\22 [0]\0A\00", align 1
@t_hair_defaults = private unnamed_addr constant [32 x i8] c"parity/hair_defaults_and_log_i0\00", align 1

declare float @pbrt_bsdf_pdf_ex(ptr, i32, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, <4 x float>)

define internal void @test_hair_defaults() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @pbrt_scene_init(ptr %sc)
  %wr = call i32 @test_write_scene(ptr @p_tmp_sc, ptr @s_hair_defaults)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_sc, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_sc)
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %nm = load i32, ptr %nm_p, align 4
  %valid = icmp eq i32 %nm, 3
  br i1 %valid, label %check, label %finish
check:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %mats = load ptr, ptr %mats_p, align 8
  %bm_p = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1, i32 7
  %bn_p = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1, i32 8
  %eta_p = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1, i32 9
  %bm = load float, ptr %bm_p, align 4
  %bn = load float, ptr %bn_p, align 4
  %eta = load float, ptr %eta_p, align 4
  ; Binary32 0.3f and 1.55f as exact ratios, including in the double build.
  %width = fdiv float 5033165.0, 16777216.0
  %index = fdiv float 6501171.0, 4194304.0
  %ok_m = fcmp oeq float %bm, %width
  %ok_n = fcmp oeq float %bn, %width
  %ok_eta = fcmp oeq float %eta, %index
  %both = and i1 %ok_m, %ok_n
  %defaults = and i1 %both, %ok_eta
  ; The transmission lobe crosses the LogI0 rounding boundary at beta_m = 7/16.
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %x = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %wi = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %uv = insertvalue %struct.Vec2f zeroinitializer, float 0.5, 1
  %wl = fadd <4 x float> zeroinitializer, <float 420.0, float 510.0, float 610.0, float 700.0>
  %hair_pdf = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %wl)
  %hair = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  call void @pbrt_material_bake(ptr %hair, ptr null, i32 0)
  %baked_pdf = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 2, ptr null, %struct.Vec3f %ns, %struct.Vec3f %x, %struct.Vec2f %uv, %struct.Vec3f %ns, %struct.Vec3f %wi, <4 x float> %wl)
  %reference = fcmp oeq float %hair_pdf, f0x408D5B3E
  %cache = fcmp oeq float %baked_pdf, %hair_pdf
  %lobe = and i1 %reference, %cache
  %ok = and i1 %defaults, %lobe
  br label %finish
finish:
  %result = phi i1 [ false, %entry ], [ %ok, %check ]
  %pass = zext i1 %result to i32
  call void @lml_test_record(ptr @t_hair_defaults, i32 %pass)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

define internal void @test_fix9_cond_tex_reflectance() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %pdf_a = alloca float, align 4
  call void @pbrt_scene_init(ptr %sc)
  %wr = call i32 @test_write_scene(ptr @p_tmp_f9, ptr @s_fix9)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_f9, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_f9)

  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %texs = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %nm = load i32, ptr %nm_p, align 4
  %has3 = icmp sge i32 %nm, 3
  br i1 %has3, label %chk_f9, label %fail_f9

chk_f9:
  %nt_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 13
  %nt = load i32, ptr %nt_p, align 4
  ; Constant roughness is cached (bit 3), textured reflectance stays dynamic (bit 0).
  ; mats[1] = conductor with dark texture (0.04): f1 >= 0, bflags bit 0 == 0 (dynamic), normal-incidence f ~ 0.04 * D(0)/4
  %m1 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  call void @pbrt_material_bake(ptr %m1, ptr %texs, i32 %nt)
  %m1_k = load i32, ptr %m1, align 4
  %m1_f1p = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 1
  %m1_bfp = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 17
  %m1_f1 = load i32, ptr %m1_f1p, align 4
  %m1_bf = load i32, ptr %m1_bfp, align 4
  %m1_mask = and i32 %m1_bf, 9
  %ok_m1k = icmp eq i32 %m1_k, 1
  %ok_m1t = icmp sge i32 %m1_f1, 0
  %ok_m1d = icmp eq i32 %m1_mask, 8

  ; mats[2] = coatedconductor with dark texture (0.04): f1 >= 0, bflags bit 0 == 0
  %m2 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  call void @pbrt_material_bake(ptr %m2, ptr %texs, i32 %nt)
  %m2_k = load i32, ptr %m2, align 4
  %m2_f1p = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 1
  %m2_bfp = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 17
  %m2_f1 = load i32, ptr %m2_f1p, align 4
  %m2_bf = load i32, ptr %m2_bfp, align 4
  %m2_mask = and i32 %m2_bf, 9
  %ok_m2k = icmp eq i32 %m2_k, 5
  %ok_m2t = icmp sge i32 %m2_f1, 0
  %ok_m2d = icmp eq i32 %m2_mask, 8

  ; Evaluate normal-incidence reflectance for conductor(tex=0.04, roughness=0.2 -> alpha=sqrt(0.2)):
  ; D(0) = 1/(pi*0.2) ~ 1.59, f = D*G*F/4 ~ 0.014 vs old bug (r=0.5 fallback) -> f ~ 0.18 (>12x higher!)
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %du = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %uv = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %lams = insertelement <4 x float> <float 550.0, float 550.0, float 550.0, float 550.0>, float 550.0, i32 0
  %fc = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 1, ptr %texs, %struct.Vec3f %p0, i32 0, %struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %ns, %struct.Vec3f %ns, <4 x float> %lams, i32 0, i32 0, ptr %pdf_a)
  %fc0 = extractelement <4 x float> %fc, i32 0
  %ok_fc0 = fcmp ogt float %fc0, f0x3BA3D70A ; > 0.005
  %ok_fc1 = fcmp olt float %fc0, f0x3D4CCCCD ; < 0.05 (old 0.5 fallback was ~0.18!)

  ; Coated conductor with dark base (r=0.04) at normal incidence must also stay low (< 0.08, old 0.5 fallback was > 0.18)
  %fcc = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 2, ptr %texs, %struct.Vec3f %p0, i32 0, %struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %ns, %struct.Vec3f %ns, <4 x float> %lams, i32 0, i32 0, ptr %pdf_a)
  %fcc0 = extractelement <4 x float> %fcc, i32 0
  %ok_fcc0 = fcmp ogt float %fcc0, f0x3BA3D70A ; > 0.005
  %ok_fcc1 = fcmp olt float %fcc0, f0x3DA3D70A ; < 0.08

  %a0 = and i1 %ok_m1k, %ok_m1t
  %a1 = and i1 %ok_m1d, %ok_m2k
  %a2 = and i1 %ok_m2t, %ok_m2d
  %a3 = and i1 %ok_fc0, %ok_fc1
  %a4 = and i1 %ok_fcc0, %ok_fcc1
  %b0 = and i1 %a0, %a1
  %b1 = and i1 %a2, %a3
  %b01 = and i1 %b0, %b1
  %ok9 = and i1 %b01, %a4
  %ok9_i = zext i1 %ok9 to i32
  call void @lml_test_record(ptr @t_fix9, i32 %ok9_i)
  call void @pbrt_scene_free(ptr %sc)
  ret void

fail_f9:
  call void @lml_test_record(ptr @t_fix9, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

; ============================================================================
; Fix 10: Triangle vertex-normal shading tangents in BumpMap (bit 30 in si.f11)
; ============================================================================

@t_tri_emitter_normal = private unnamed_addr constant [26 x i8] c"parity/tri_emitter_normal\00", align 1
@t_tri_normal_edges = private unnamed_addr constant [24 x i8] c"parity/tri_normal_edges\00", align 1
@gn_indices = private constant [3 x i32] [i32 0, i32 1, i32 2], align 4

; Exercise the same post-intersection path as a compact triangle hit. No
; vertex normals: the geometric normal also defines the shading frame.
define internal void @test_triangle_geometric_normal() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %points = alloca [3 x %struct.Vec3f], align 8
  %si = alloca %struct.SurfaceInteraction, align 8
  %m = insertvalue %struct.PbrtTriMesh { i32 3, i32 1, ptr null, ptr null, ptr null, ptr @gn_indices, i32 0, i32 -1, i32 0, i32 -1, i32 -1, i32 0 }, ptr %points, 2
  store %struct.PbrtTriMesh %m, ptr %mesh, align 8

  ; Tilted emitter in camera-relative coordinates. v4 z = 0x1.f838bep-1
  ; in FP32, one ULP above the contracted length reduction's result.
  store [3 x %struct.Vec3f] [
    %struct.Vec3f { float -108.0, float f0x41A8AEB2, float f0xC4132836 },
    %struct.Vec3f { float 72.0, float f0x41A8AEB2, float f0xC4132836 },
    %struct.Vec3f { float 72.0, float f0x434659C7, float f0xC40B57CA }], ptr %points, align 8
  call void @pbrt_tri_fill_si(ptr %mesh, i32 0, i32 0, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, float 1.0, float 0.25, float 0.25, float 0.5, ptr %si)
  %ns_z = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4, i32 2
  %z = load float, ptr %ns_z, align 4
  %dy = fsub float f0x434659C7, f0x41A8AEB2
  %dz = fsub float f0xC40B57CA, f0xC4132836
  %ny = fmul float -180.0, %dz
  %nz = fmul float 180.0, %dy
  %yy = fmul float %ny, %ny
  %zz = fmul float %nz, %nz
  %l2 = fadd float %yy, %zz
  %l = call float @llvm.sqrt.f32(float %l2)
  %ref = fdiv float %nz, %l
  %match = fcmp oeq float %z, %ref
  %ok = zext i1 %match to i32
  call void @lml_test_record(ptr @t_tri_emitter_normal, i32 %ok)

  ; Cross(p0-p2, p1-p2) = (1,-1,-2^-60). Subtracting p0 first
  ; loses the small component in both FP32 and FP64.
  store [3 x %struct.Vec3f] [
    %struct.Vec3f { float 1.0, float 1.0, float 0.0 },
    %struct.Vec3f { float f0x21800000, float 0.0, float 1.0 },
    %struct.Vec3f zeroinitializer], ptr %points, align 8
  call void @pbrt_tri_fill_si(ptr %mesh, i32 0, i32 0, %struct.Vec3f { float -1.0, float 0.0, float 0.0 }, float 1.0, float 0.25, float 0.25, float 0.5, ptr %si)
  %gn_z = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3, i32 2
  %edge_z = load float, ptr %gn_z, align 4
  %sqrt2 = call float @llvm.sqrt.f32(float 2.0)
  %edge_ref = fdiv float f0xA1800000, %sqrt2
  %edge_match = fcmp oeq float %edge_z, %edge_ref
  %edge_ok = zext i1 %edge_match to i32
  call void @lml_test_record(ptr @t_tri_normal_edges, i32 %edge_ok)
  ret void
}

define internal void @test_fix10_tri_n_bump_tan() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %si_no_n = alloca %struct.SurfaceInteraction, align 16
  %si_has_n = alloca %struct.SurfaceInteraction, align 16
  %si_hit1 = alloca %struct.SurfaceInteraction, align 16
  %si_hit2 = alloca %struct.SurfaceInteraction, align 16
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %pts = alloca [3 x %struct.Vec3f], align 4
  %nrms = alloca [3 x %struct.Vec3f], align 4
  %zero_uvs = alloca [3 x %struct.Vec2f], align 4
  %idxs = alloca [3 x i32], align 4

  ; 1. Verify pbrt_tri_intersect sets bit 30 (1073741824) in si.f11 iff mesh.N != null
  %msz_p = getelementptr %struct.PbrtTriMesh, ptr null, i64 1
  %msz = ptrtoint ptr %msz_p to i64
  call void @llvm.memset.p0.i64(ptr %mesh, i8 0, i64 %msz, i1 false)
  %v0 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float 0.0)
  %v1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float 0.0)
  %v2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %p0p = getelementptr [3 x %struct.Vec3f], ptr %pts, i64 0, i64 0
  %p1p = getelementptr [3 x %struct.Vec3f], ptr %pts, i64 0, i64 1
  %p2p = getelementptr [3 x %struct.Vec3f], ptr %pts, i64 0, i64 2
  store %struct.Vec3f %v0, ptr %p0p, align 4
  store %struct.Vec3f %v1, ptr %p1p, align 4
  store %struct.Vec3f %v2, ptr %p2p, align 4
  %n0p = getelementptr [3 x %struct.Vec3f], ptr %nrms, i64 0, i64 0
  %n1p = getelementptr [3 x %struct.Vec3f], ptr %nrms, i64 0, i64 1
  %n2p = getelementptr [3 x %struct.Vec3f], ptr %nrms, i64 0, i64 2
  store %struct.Vec3f %nz, ptr %n0p, align 4
  store %struct.Vec3f %nz, ptr %n1p, align 4
  store %struct.Vec3f %nz, ptr %n2p, align 4
  %i0p = getelementptr [3 x i32], ptr %idxs, i64 0, i64 0
  %i1p = getelementptr [3 x i32], ptr %idxs, i64 0, i64 1
  %i2p = getelementptr [3 x i32], ptr %idxs, i64 0, i64 2
  store i32 0, ptr %i0p, align 4
  store i32 1, ptr %i1p, align 4
  store i32 2, ptr %i2p, align 4

  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 5
  store i32 3, ptr %mf0, align 4
  store i32 1, ptr %mf1, align 4
  store ptr %pts, ptr %mf2, align 8
  store ptr null, ptr %mf3, align 8
  store ptr %idxs, ptr %mf5, align 8
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %h1 = call i32 @pbrt_tri_intersect(ptr %mesh, i32 7, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %si_hit1)
  %f11_1p = getelementptr %struct.SurfaceInteraction, ptr %si_hit1, i64 0, i32 11
  %f11_1 = load i32, ptr %f11_1p, align 4
  store ptr %nrms, ptr %mf3, align 8
  %h2 = call i32 @pbrt_tri_intersect(ptr %mesh, i32 7, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %si_hit2)
  %f11_2p = getelementptr %struct.SurfaceInteraction, ptr %si_hit2, i64 0, i32 11
  %f11_2 = load i32, ptr %f11_2p, align 4
  %ok_h1 = icmp ne i32 %h1, 0
  %ok_h2 = icmp ne i32 %h2, 0
  %ok_flag0 = icmp eq i32 %f11_1, 7
  %ok_flag1 = icmp eq i32 %f11_2, 1073741831 ; 7 | (1 << 30)

  ; At weights (1/4, 1/4, 1/2), the three identical normals reproduce
  ; N exactly. v4 rounds each square before the sum: in FP32 the result
  ; has z=0x1.f06aa8p-1, not 0x1.f06aa6p-1. Check both Float widths.
  %tilt = call %struct.Vec3f @pbrt_vec3_make(float f0xBE62F912, float f0x3CA1CD70, float f0x3F619800)
  store %struct.Vec3f %tilt, ptr %n0p, align 4
  store %struct.Vec3f %tilt, ptr %n1p, align 4
  store %struct.Vec3f %tilt, ptr %n2p, align 4
  %tilt_hit = call i32 @pbrt_tri_intersect(ptr %mesh, i32 7, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %si_hit2)
  %tilt_zp = getelementptr %struct.SurfaceInteraction, ptr %si_hit2, i64 0, i32 4, i32 2
  %tilt_z = load float, ptr %tilt_zp, align 4
  %xx = fmul float f0xBE62F912, f0xBE62F912
  %yy = fmul float f0x3CA1CD70, f0x3CA1CD70
  %zz = fmul float f0x3F619800, f0x3F619800
  %xy = fadd float %xx, %yy
  %xyz = fadd float %xy, %zz
  %length = call float @llvm.sqrt.f32(float %xyz)
  %expected_z = fdiv float f0x3F619800, %length
  %tilt_eq = fcmp oeq float %tilt_z, %expected_z
  %tilt_ok = zext i1 %tilt_eq to i32
  %tilt_result = and i32 %tilt_ok, %tilt_hit
  call void @lml_test_record(ptr @t_tri_ns, i32 %tilt_result)
  store %struct.Vec3f %nz, ptr %n0p, align 4

  ; Collapsed UVs with non-collinear normals still have a normal frame.
  store [3 x %struct.Vec2f] zeroinitializer, ptr %zero_uvs, align 4
  %mf4 = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 4
  store ptr %zero_uvs, ptr %mf4, align 8
  store %struct.Vec3f { float 1.0, float 0.0, float 1.0 }, ptr %n1p, align 4
  store %struct.Vec3f { float 0.0, float 1.0, float 1.0 }, ptr %n2p, align 4
  %h3 = call i32 @pbrt_tri_intersect(ptr %mesh, i32 7, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 10.0, ptr %si_hit2)
  %du3p = getelementptr %struct.SurfaceInteraction, ptr %si_hit2, i64 0, i32 15
  %dv3p = getelementptr %struct.SurfaceInteraction, ptr %si_hit2, i64 0, i32 16
  %du3 = load %struct.Vec3f, ptr %du3p, align 4
  %dv3 = load %struct.Vec3f, ptr %dv3p, align 4
  %len_u = call float @pbrt_vec3_len_sq(%struct.Vec3f %du3)
  %len_v = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv3)
  %unit_u = fcmp oeq float %len_u, 1.0
  %unit_v = fcmp oeq float %len_v, 1.0
  %unit = and i1 %unit_u, %unit_v
  %ok_h3 = icmp ne i32 %h3, 0
  %frame_ok = and i1 %ok_h3, %unit

  ; 2. Verify pbrt_apply_bump_map_diff on h(u,v)=v with |dpdu|=4, |dpdv|=5:
  ;    no-N:  ns.y / ns.z = -1/5 = -0.20 (uses geometric dpdv)
  ;    has-N: ns.y / ns.z = -1/4 = -0.25 (uses ts = Cross(ns, dpdu) of length |dpdu|=4)
  call void @pbrt_scene_init(ptr %sc)
  %wr = call i32 @test_write_scene(ptr @p_tmp_f10, ptr @s_fix10)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_f10, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_f10)

  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %texs = load ptr, ptr %texs_p, align 8
  %mats = load ptr, ptr %mats_p, align 8
  %nm = load i32, ptr %nm_p, align 4
  %has2 = icmp sge i32 %nm, 2
  br i1 %has2, label %chk_f10, label %fail_f10

chk_f10:
  %sisz_p10 = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %sisz10 = ptrtoint ptr %sisz_p10 to i64
  call void @llvm.memset.p0.i64(ptr %si_no_n, i8 0, i64 %sisz10, i1 false)
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %du4 = call %struct.Vec3f @pbrt_vec3_make(float 4.0, float 0.0, float 0.0)
  %dv5 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 5.0, float 0.0)
  %uv5 = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %sa_p = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 0
  %sa_n = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 3
  %sa_ns = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 4
  %sa_du = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 17
  %sa_dv = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 18
  %sa_uv = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 7
  %sa_m = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 9
  %sa_f11 = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 11
  store %struct.Vec3f %p0, ptr %sa_p, align 4
  store %struct.Vec3f %nz, ptr %sa_n, align 4
  store %struct.Vec3f %nz, ptr %sa_ns, align 4
  store %struct.Vec3f %du4, ptr %sa_du, align 4
  store %struct.Vec3f %dv5, ptr %sa_dv, align 4
  store %struct.Vec2f %uv5, ptr %sa_uv, align 4
  store i32 1, ptr %sa_m, align 4
  store i32 0, ptr %sa_f11, align 4

  %si_v = load %struct.SurfaceInteraction, ptr %si_no_n, align 4
  store %struct.SurfaceInteraction %si_v, ptr %si_has_n, align 4
  ; Intersections with vertex normals already supply ts, not geometric dpdv.
  %sb_dv = getelementptr %struct.SurfaceInteraction, ptr %si_has_n, i64 0, i32 18
  %sb_f11 = getelementptr %struct.SurfaceInteraction, ptr %si_has_n, i64 0, i32 11
  store i32 1073741824, ptr %sb_f11, align 4
  store %struct.Vec3f {float 0.0, float 4.0, float 0.0}, ptr %sb_dv, align 4

  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_no_n, %struct.TextureDiffs zeroinitializer)
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_has_n, %struct.TextureDiffs zeroinitializer)

  %sb_ns = getelementptr %struct.SurfaceInteraction, ptr %si_has_n, i64 0, i32 4
  %nsa = load %struct.Vec3f, ptr %sa_ns, align 4
  %nsb = load %struct.Vec3f, ptr %sb_ns, align 4
  %ay = extractvalue %struct.Vec3f %nsa, 1
  %az = extractvalue %struct.Vec3f %nsa, 2
  %by = extractvalue %struct.Vec3f %nsb, 1
  %bz = extractvalue %struct.Vec3f %nsb, 2
  %slope_a = fdiv float %ay, %az
  %slope_b = fdiv float %by, %bz
  %ok_sa = call i1 @approx_f(float %slope_a, float f0xBE4CCCCD, float f0x3A83126F) ; -0.20 +- 0.001
  %ok_sb = call i1 @approx_f(float %slope_b, float -0.25, float f0x3A83126F) ; -0.25 +- 0.001

  ; At v=0.5 a dN/dv of (0,2,0) increases the bitangent's y from 4 to 5.
  store %struct.SurfaceInteraction %si_v, ptr %si_has_n, align 4
  store i32 1073741824, ptr %sb_f11, align 4
  store %struct.Vec3f {float 0.0, float 4.0, float 0.0}, ptr %sb_dv, align 4
  %dv_p = getelementptr %struct.SurfaceInteraction, ptr %si_has_n, i64 0, i32 16
  store %struct.Vec3f { float 0.0, float 2.0, float 0.0 }, ptr %dv_p, align 4
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_has_n, %struct.TextureDiffs zeroinitializer)
  %nsc = load %struct.Vec3f, ptr %sb_ns, align 4
  %cy = extractvalue %struct.Vec3f %nsc, 1
  %cz = extractvalue %struct.Vec3f %nsc, 2
  %slope_c = fdiv float %cy, %cz
  %ok_sc = call i1 @approx_f(float %slope_c, float f0xBE4CCCCD, float f0x3A83126F)

  %c0 = and i1 %ok_h1, %ok_h2
  %c1 = and i1 %ok_flag0, %ok_flag1
  %c2 = and i1 %ok_sa, %ok_sb
  %c01 = and i1 %c0, %c1
  %tangents = and i1 %c01, %c2
  %slopes = and i1 %tangents, %ok_sc
  %ok10 = and i1 %slopes, %frame_ok
  %ok10_i = zext i1 %ok10 to i32
  call void @lml_test_record(ptr @t_fix10, i32 %ok10_i)
  call void @pbrt_scene_free(ptr %sc)
  ret void

fail_f10:
  call void @lml_test_record(ptr @t_fix10, i32 0)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

; ============================================================================
; Fix 11: Exact v4 Halton DigitPermutation, GetPixel2D/dim>=2, & FilterSampler
; ============================================================================

define internal void @test_fix11_halton_dp_and_filtersamp() nounwind {
entry:
  %samp = alloca %struct.PbrtSampler, align 8
  %flt = alloca %struct.PbrtFilter, align 4
  %w_a = alloca float, align 4
  %w_b = alloca float, align 4

  ; 1. Exact v4 DigitPermutation ScrambledRadicalInverse across bi=0,2,10,11,128 (seed=0) and bi=2 (seed=7)
  %v0 = call float @pbrt_halton_scrambled_radical_inverse(i32 0, i64 17, i32 0)
  %v2 = call float @pbrt_halton_scrambled_radical_inverse(i32 2, i64 1990655, i32 0)
  %v10 = call float @pbrt_halton_scrambled_radical_inverse(i32 10, i64 123456, i32 0)
  %v11 = call float @pbrt_halton_scrambled_radical_inverse(i32 11, i64 123456, i32 0)
  %v128 = call float @pbrt_halton_scrambled_radical_inverse(i32 128, i64 123456, i32 0)
  %v2s7 = call float @pbrt_halton_scrambled_radical_inverse(i32 2, i64 123456, i32 7)
  %ok_v0 = fcmp oeq float %v0, f0x3D629638
  %ok_v2 = fcmp oeq float %v2, f0x3D84D245
  %ok_v10 = fcmp oeq float %v10, f0x3F27B607
  %ok_v11 = fcmp oeq float %v11, f0x3F361711
  %ok_v128 = fcmp oeq float %v128, f0x3DEBE7A1
  %ok_v2s7 = fcmp oeq float %v2s7, f0x3F4A265A

  ; 2. HaltonSampler StartPixelSample clamps dim >= 2 and GetPixel2D does not advance dim
  call void @pbrt_sampler_init(ptr %samp, i32 2, i32 64, i32 0)
  call void @pbrt_sampler_set_resolution(ptr %samp, i32 1400, i32 1000)
  call void @pbrt_sampler_start_pixel(ptr %samp, i32 5, i32 7, i32 3, i32 0)
  %d_p = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 5
  %d0 = load i32, ptr %d_p, align 4
  %ok_d0 = icmp eq i32 %d0, 2
  %p2d_a = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %d1 = load i32, ptr %d_p, align 4
  %ok_d1 = icmp eq i32 %d1, 2
  %u_dim2 = call float @pbrt_sampler_get_1d(ptr %samp)
  %d2 = load i32, ptr %d_p, align 4
  %ok_d2 = icmp eq i32 %d2, 3
  %p2d_b = call %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp)
  %px_a = extractvalue %struct.Vec2f %p2d_a, 0
  %py_a = extractvalue %struct.Vec2f %p2d_a, 1
  %px_b = extractvalue %struct.Vec2f %p2d_b, 0
  %py_b = extractvalue %struct.Vec2f %p2d_b, 1
  %ok_p2x = fcmp oeq float %px_a, %px_b
  %ok_p2y = fcmp oeq float %py_a, %py_b
  %hidx_p = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %hidx = load i64, ptr %hidx_p, align 8
  %exp_d2 = call float @pbrt_halton_scrambled_radical_inverse(i32 2, i64 %hidx, i32 0)
  %ok_ud2 = fcmp oeq float %u_dim2, %exp_d2

  ; 3. Tabulated FilterSampler: Gaussian symmetry at u=(0.5,0.5) & Mitchell constant |w| with negative lobe
  call void @pbrt_filter_init_default(ptr %flt)
  %u_mid = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %gp = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_mid, ptr %w_a)
  %gx = extractvalue %struct.Vec2f %gp, 0
  %gy = extractvalue %struct.Vec2f %gp, 1
  %gw = load float, ptr %w_a, align 4
  %ok_gx = call i1 @approx_f(float %gx, float 0.0, float f0x358637BD)
  %ok_gy = call i1 @approx_f(float %gy, float 0.0, float f0x358637BD)
  %ok_gw = fcmp ogt float %gw, 0.0

  ; Mitchell (kind=3, rx=ry=2.0, B=1/3, C=1/3): center u=(0.5,0.5) -> w > 0; lobe u=(0.01,0.5) -> w = -w_center!
  %f0 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4
  store i32 3, ptr %f0, align 4
  store float 2.0, ptr %f1, align 4
  store float 2.0, ptr %f2, align 4
  store float f0x3EAAAAAB, ptr %f3, align 4
  store float f0x3EAAAAAB, ptr %f4, align 4
  %mp_c = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_mid, ptr %w_a)
  %u_lobe = insertvalue %struct.Vec2f { float f0x3C23D70A, float 0.5 }, float 0.5, 1
  %mp_l = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_lobe, ptr %w_b)
  %mw_c = load float, ptr %w_a, align 4
  %mw_l = load float, ptr %w_b, align 4
  %ok_mwc = fcmp ogt float %mw_c, 1.0
  %neg_mwc = fneg float %mw_c
  %ok_mwl = call i1 @approx_f(float %mw_l, float %neg_mwc, float f0x358637BD)

  %r0 = and i1 %ok_v0, %ok_v2
  %r1 = and i1 %ok_v10, %ok_v11
  %r2 = and i1 %ok_v128, %ok_v2s7
  %r3 = and i1 %ok_d0, %ok_d1
  %r4 = and i1 %ok_d2, %ok_p2x
  %r5 = and i1 %ok_p2y, %ok_ud2
  %r6 = and i1 %ok_gx, %ok_gy
  %r7 = and i1 %ok_gw, %ok_mwc
  %q0 = and i1 %r0, %r1
  %q1 = and i1 %r2, %r3
  %q2 = and i1 %r4, %r5
  %q3 = and i1 %r6, %r7
  %qa = and i1 %q0, %q1
  %qb = and i1 %q2, %q3
  %qc = and i1 %qa, %qb
  %ok11 = and i1 %qc, %ok_mwl
  %ok11_i = zext i1 %ok11 to i32
  call void @lml_test_record(ptr @t_fix11, i32 %ok11_i)
  ret void
}

; Numerical and geometric fidelity: compare to analytic values, not just two
; evaluation paths that could both have been rounded to the same value.
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32, %struct.Vec3f, %struct.Vec2f }
%struct.RGBSigmoidPoly = type { float, float, float }
%struct.PbrtShape = type { i32, %struct.Transform, float, float, float, float, float, float, ptr, i32, i32, i32, i32, i32, i32 }
declare float @pbrt_sample_exponential_with_inv_rate(float, float)
declare float @pbrt_sample_exponential(float, float)
declare <4 x float> @pbrt_blackbody_spec4(<4 x float>, float)
declare float @pbrt_blackbody_normalized(float, float)
declare <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly, <4 x float>)
declare <4 x float> @pbrt_rgb_poly4_eval(<4 x float>, <4 x float>)
declare <4 x float> @pbrt_light_le(ptr, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_rgb_to_illuminant_spec4(%struct.Vec3f, <4 x float>)
declare i32 @pbrt_bvh_intersect_p_at(ptr, %struct.Vec3f, %struct.Vec3f, float, float)
declare i32 @pbrt_scene_finalize(ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare void @pbrt_light_pdf_le(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, ptr, ptr, %struct.Vec2f)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare i32 @pbrt_light_sampler_sample(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare float @pbrt_light_sampler_pmf(ptr, %struct.Vec3f, %struct.Vec3f, i32)
declare i1 @llvm.vector.reduce.and.v4i1(<4 x i1>)

@fp_tail = private unnamed_addr constant [29 x i8] c"parity/full_exponential_tail\00", align 1
@fp_spec = private unnamed_addr constant [35 x i8] c"parity/spectral_sqrt_and_blackbody\00", align 1
@fp_env = private unnamed_addr constant [40 x i8] c"parity/fp32_environment_rgb_and_density\00", align 1
@fp_ply = private unnamed_addr constant [35 x i8] c"parity/mixed_ply_and_bilinear_hits\00", align 1
@fp_quad = private unnamed_addr constant [34 x i8] c"parity/analytic_emitter_area_pdfs\00", align 1
@fp_patch = private unnamed_addr constant [32 x i8] c"parity/warped_emitter_area_pdfs\00", align 1
@fp_pmf = private unnamed_addr constant [33 x i8] c"parity/area_light_bvh_sample_pmf\00", align 1
@fp_ply_file = private unnamed_addr constant [33 x i8] c"build/test_tmp/pbrt-fp-mixed.ply\00", align 1
@fp_pbrt_file = private unnamed_addr constant [34 x i8] c"build/test_tmp/pbrt-fp-mixed.pbrt\00", align 1
@fp_mesh = private unnamed_addr constant [246 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 7\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aelement face 2\0Aproperty list uchar int vertex_indices\0Aproperty int face_indices\0Aend_header\0A0 0 0\0A1 0 0\0A1 1 1\0A0 1 0\0A2 0 0\0A3 0 0\0A2 1 0\0A4 0 1 2 3 42\0A3 4 5 6 9\0A\00", align 1
@fp_scene = private unnamed_addr constant [647 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AShape \22plymesh\22 \22string filename\22 \22pbrt-fp-mixed.ply\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AAttributeBegin\0ATranslate 4 0 0\0AShape \22plymesh\22 \22string filename\22 \22pbrt-fp-mixed.ply\22\0AAttributeEnd\0AAttributeBegin\0ATranslate 10 0 0\0AShape \22sphere\22 \22float radius\22 1\0AAttributeEnd\0AAttributeBegin\0ATranslate 14 0 0\0AScale 2 3 1\0AShape \22disk\22 \22float radius\22 1\0AAttributeEnd\0AAttributeBegin\0ATranslate 20 0 0\0AShape \22cylinder\22 \22float radius\22 1 \22float zmin\22 -1 \22float zmax\22 1\0AAttributeEnd\0ATranslate 24 0 0\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0  1 0 0  0 1 0  1 1 1] \22integer faceIndices\22 [87 33]\0A\00", align 1

declare float @pbrt_fresnel_moment1(float) memory(none)
declare float @pbrt_fresnel_moment2(float) memory(none)
declare float @pbrt_fast_exp(float) memory(none)
declare float @pbrt_blackbody(float, float) memory(none)
declare float @pbrt_beam_diffusion_ms(float, float, float, float, float)
declare float @pbrt_beam_diffusion_ss(float, float, float, float, float)
declare i32 @pbrt_blp_intersect_hot(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr)
declare i32 @pbrt_pc2d_init(ptr, ptr, i32, i32)
declare void @pbrt_pc2d_free(ptr)
declare %struct.Vec2f @pbrt_pc2d_sample(ptr, %struct.Vec2f, ptr)
declare float @pbrt_pc2d_pdf(ptr, %struct.Vec2f)

@fp_beam = private unnamed_addr constant [31 x i8] c"parity/v4_planck_and_diffusion\00"
@fp_roots = private unnamed_addr constant [29 x i8] c"parity/v4_sorted_patch_roots\00"
@fp_cdf2 = private unnamed_addr constant [26 x i8] c"parity/v4_conditional_cdf\00"

; Exact CPU v4 values, including the 100-stratum diffusion integrals.
define internal void @test_v4_beam() nounwind {
entry:
  %exp = call float @pbrt_fast_exp(float 1.0)
  %bb0 = call float @pbrt_blackbody(float 550.0, float 2700.0)
  %bb1 = call float @pbrt_blackbody(float 550.0, float 6500.0)
  %x = fcmp oeq float %exp, f0x402DF854
  %y = fcmp oeq float %bb0, f0x52089BBF
  %z = fcmp oeq float %bb1, f0x561CA9A1
  %xy = and i1 %x, %y
  %xyz = and i1 %xy, %z
  %ms = call float @pbrt_beam_diffusion_ms(float 0.75, float 0.25, float 0.0, float 1.5, float 0.5)
  %ss = call float @pbrt_beam_diffusion_ss(float 0.75, float 0.25, float 0.0, float 1.5, float 0.5)
  %m = fcmp oeq float %ms, f0x3C5950E4
  %s = fcmp oeq float %ss, f0x3BC1F08A
  %both = and i1 %m, %s
  %fm1 = call float @pbrt_fresnel_moment1(float f0x3F4CCCCD)
  %fm2 = call float @pbrt_fresnel_moment2(float 1.5)
  ; CPU v4 scattering.cpp, both eta branches; the first input is 0.8f
  ; promoted even in double builds. Contraction changes these values.
  %fm1_hi = call float @pbrt_fresnel_moment1(float 1.5)
  %fm2_lo = call float @pbrt_fresnel_moment2(float f0x3F4CCCCD)
  %fm1_ok = fcmp oeq float %fm1, f0x3CD8B749
  %fm2_ok = fcmp oeq float %fm2, f0x3E1DE240
  %fm1_hi_ok = fcmp oeq float %fm1_hi, f0x3E98BA62
  %fm2_lo_ok = fcmp oeq float %fm2_lo, f0x3C1CA33E
  %fm_lo = and i1 %fm1_ok, %fm2_lo_ok
  %fm_hi = and i1 %fm1_hi_ok, %fm2_ok
  %moments = and i1 %fm_lo, %fm_hi
  %beam = and i1 %moments, %both
  %all = and i1 %xyz, %beam
  %ok = zext i1 %all to i32
  call void @lml_test_record(ptr @fp_beam, i32 %ok)
  ret void
}

declare <4 x float> @pbrt_image_infinite_le_uv(ptr, ptr, %struct.Vec2f, <4 x float>) nounwind memory(read)
@fp_sky_linear = private unnamed_addr constant [22 x i8] c"parity/v4_sky_linear8\00"
@fp_sky_srgb = private unnamed_addr constant [20 x i8] c"parity/v4_sky_srgb8\00"

; #322. The raw byte image and the preprocessed map must both produce
; v4's RGBIlluminantSpectrum at SampleUniform(.25), before any film encoding.
define internal void @sky_u8_case(ptr %name, i32 %encoding, <4 x float> %expected) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %light = alloca %struct.PbrtLight, align 32
  %init = call i32 @lml_img_init(ptr %img, i32 1, i32 1, i32 3, i32 0, i32 %encoding)
  %ready = icmp ne i32 %init, 0
  br i1 %ready, label %check, label %done
check:
  %pp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 6
  %r = load ptr, ptr %pp, align 8
  %g = getelementptr i8, ptr %r, i32 1
  %b = getelementptr i8, ptr %r, i32 2
  store i8 17, ptr %r, align 1
  store i8 98, ptr %g, align 1
  store i8 143, ptr %b, align 1
  store %struct.PbrtLight zeroinitializer, ptr %light, align 32
  %xf = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 1
  %scale = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %aux = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 11
  %full = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 12
  store i32 5, ptr %light, align 4
  call void @pbrt_xform_identity(ptr %xf)
  store float 1.0, ptr %scale, align 4
  store ptr %img, ptr %aux, align 8
  %raw = call <4 x float> @pbrt_image_infinite_le_uv(ptr %light, ptr null, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> <float 477.5, float 595.0, float 712.5, float 830.0>)
  call void @pbrt_light_preprocess(ptr %light, ptr null, %struct.Bounds3f { %struct.Vec3f {float -1.0, float -1.0, float -1.0}, %struct.Vec3f {float 1.0, float 1.0, float 1.0} })
  %map = load ptr, ptr %full, align 8
  %packed = call <4 x float> @pbrt_image_infinite_le_uv(ptr %light, ptr %map, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> <float 477.5, float 595.0, float 712.5, float 830.0>)
  %a = fcmp oeq <4 x float> %raw, %expected
  %b_ok = fcmp oeq <4 x float> %packed, %expected
  %both = and <4 x i1> %a, %b_ok
  %lanes = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %both)
  %has_map = icmp ne ptr %map, null
  %pass = and i1 %lanes, %has_map
  call void @pbrt_light_free(ptr %light)
  call void @lml_img_free(ptr %img)
  br label %done
done:
  %ok = phi i1 [ false, %entry ], [ %pass, %check ]
  %rc = zext i1 %ok to i32
  call void @lml_test_record(ptr %name, i32 %rc)
  ret void
}

define internal void @test_sky_u8() nounwind {
entry:
  %width = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %wide = icmp eq i64 %width, 8
  %linear0 = fptrunc double f0x3FE3F0E918D3EA94 to float
  %linearv0 = insertelement <4 x float> poison, float %linear0, i32 0
  %linear1 = fptrunc double f0x3FC7C01CD199F353 to float
  %linearv1 = insertelement <4 x float> %linearv0, float %linear1, i32 1
  %linear2 = fptrunc double f0x3F99B56F675FFB8D to float
  %linearv2 = insertelement <4 x float> %linearv1, float %linear2, i32 2
  %linear3 = fptrunc double f0x3F7567245712EA20 to float
  %linearv3 = insertelement <4 x float> %linearv2, float %linear3, i32 3
  %linear = select i1 %wide, <4 x float> %linearv3, <4 x float> <float f0x3F1F8752, float f0x3E3E00FC, float f0x3CCDAB7B, float f0x3BAB390E>
  call void @sky_u8_case(ptr @fp_sky_linear, i32 0, <4 x float> %linear)
  %srgb0 = fptrunc double f0x3FD1415D3B072BFA to float
  %srgbv0 = insertelement <4 x float> poison, float %srgb0, i32 0
  %srgb1 = fptrunc double f0x3FA9AA29BBDFC008 to float
  %srgbv1 = insertelement <4 x float> %srgbv0, float %srgb1, i32 1
  %srgb2 = fptrunc double f0x3F7EAB905295FE41 to float
  %srgbv2 = insertelement <4 x float> %srgbv1, float %srgb2, i32 2
  %srgb3 = fptrunc double f0x3F5DD4B5CD441489 to float
  %srgbv3 = insertelement <4 x float> %srgbv2, float %srgb3, i32 3
  %srgb = select i1 %wide, <4 x float> %srgbv3, <4 x float> <float f0x3E8A0AEA, float f0x3D4D514B, float f0x3BF55C7B, float f0x3AEEA5C8>
  call void @sky_u8_case(ptr @fp_sky_srgb, i32 1, <4 x float> %srgb)
  ret void
}

declare float @lml_add_then_next_up(float, float) nounwind memory(none)
declare float @pbrt_cpu_ldexpf(float, i32) nounwind memory(none)
@fp_shadow_scale = private unnamed_addr constant [29 x i8] c"parity/v4_patch_shadow_scale\00"

; Scale the scene and the ray direction independently. Check the open endpoint,
; a centered hit one ulp past it, and a ray starting within one ulp of the quad.
define internal i1 @blp_shadow_case(float %size, float %speed) nounwind {
entry:
  %p = alloca [4 x %struct.Vec3f], align 8
  %t = alloca [2 x float], align 8
  %u = alloca [2 x float], align 8
  %v = alloca [2 x float], align 8
  %h = fmul float 0.5, %size
  %nh = fneg float %h
  %x = fmul float 1.5, %size
  %z = fmul float 3.0, %size
  %oz = fmul float 4.0, %size
  %dz = fneg float %speed
  %p00 = call %struct.Vec3f @pbrt_vec3_make(float %h, float %nh, float %z)
  %p10 = call %struct.Vec3f @pbrt_vec3_make(float %x, float %nh, float %z)
  %p01 = call %struct.Vec3f @pbrt_vec3_make(float %h, float %h, float %z)
  %p11 = call %struct.Vec3f @pbrt_vec3_make(float %x, float %h, float %z)
  %p1 = getelementptr %struct.Vec3f, ptr %p, i64 1
  %p2 = getelementptr %struct.Vec3f, ptr %p, i64 2
  %p3 = getelementptr %struct.Vec3f, ptr %p, i64 3
  store %struct.Vec3f %p00, ptr %p, align 4
  store %struct.Vec3f %p10, ptr %p1, align 4
  store %struct.Vec3f %p01, ptr %p2, align 4
  store %struct.Vec3f %p11, ptr %p3, align 4
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %oz)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float %speed, float 0.0, float %dz)
  %distance = fdiv float %size, %speed
  %next = call float @lml_add_then_next_up(float %distance, float 0.0)
  %open = call i32 @pbrt_blp_intersect_hot(ptr %p, %struct.Vec3f %ro, %struct.Vec3f %rd, float %distance, ptr %t, ptr %u, ptr %v)
  %hit = call i32 @pbrt_blp_intersect_hot(ptr %p, %struct.Vec3f %ro, %struct.Vec3f %rd, float %next, ptr %t, ptr %u, ptr %v)
  %one = icmp eq i32 %hit, 1
  br i1 %one, label %check, label %done
check:
  %th = load float, ptr %t, align 4
  %uh = load float, ptr %u, align 4
  %vh = load float, ptr %v, align 4
  %above = call float @lml_add_then_next_up(float %z, float 0.0)
  %start = call %struct.Vec3f @pbrt_vec3_make(float %size, float 0.0, float %above)
  %normal = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %dz)
  %self = call i32 @pbrt_blp_intersect_hot(ptr %p, %struct.Vec3f %start, %struct.Vec3f %normal, float %next, ptr %t, ptr %u, ptr %v)
  %empty = or i32 %open, %self
  %miss = icmp eq i32 %empty, 0
  %exact = fcmp oeq float %th, %distance
  %uc = fcmp oeq float %uh, 0.5
  %vc = fcmp oeq float %vh, 0.5
  %center = and i1 %uc, %vc
  %valid = and i1 %miss, %exact
  %pass = and i1 %center, %valid
  br label %done
done:
  %ok = phi i1 [ false, %entry ], [ %pass, %check ]
  ret i1 %ok
}

; A nearly folded patch. The ray starts below the plane and travels away.
@fp_folded = private constant [4 x %struct.Vec3f] [
  %struct.Vec3f { float f0xC3BD4BD1, float f0xC1B4C5F0, float f0xC31D939E },
  %struct.Vec3f { float f0xC2BAF0C4, float f0xC1B4C5F0, float f0xC31D939E },
  %struct.Vec3f { float f0xC3BD4BD1, float f0xC1B4C5F0, float f0xC2BAF0C4 },
  %struct.Vec3f { float f0xC2BAF0C4, float f0xC1B4C5F0, float f0xC3657DBF } ]

define internal void @test_blp_shadow() nounwind {
entry:
  %t = alloca [2 x float], align 8
  %u = alloca [2 x float], align 8
  %v = alloca [2 x float], align 8
  %folded = call i32 @pbrt_blp_intersect_hot(ptr @fp_folded,
      %struct.Vec3f { float f0xC374D53A, float f0xC1B4C602, float f0xC31D8030 },
      %struct.Vec3f { float f0xC3783184, float f0xC228425A, float f0xC30A2187 },
      float f0x7F800000, ptr %t, ptr %u, ptr %v)
  %no_back_hit = icmp eq i32 %folded, 0
  %width = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %wide = icmp eq i64 %width, 8
  %exp = select i1 %wide, i32 -560, i32 -80
  %step = call float @pbrt_cpu_ldexpf(float 1.0, i32 %exp)
  %large = fdiv float 1.0, %step
  %scales = alloca [4 x float], align 8
  %s1 = getelementptr float, ptr %scales, i64 1
  %s2 = getelementptr float, ptr %scales, i64 2
  %s3 = getelementptr float, ptr %scales, i64 3
  store float 1.0, ptr %scales, align 4
  store float 1024.0, ptr %s1, align 4
  store float %step, ptr %s2, align 4
  store float %large, ptr %s3, align 4
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %ok = phi i1 [ %no_back_hit, %entry ], [ %pass, %loop ]
  %at = getelementptr float, ptr %scales, i64 %i
  %d = load float, ptr %at, align 4
  %a = call i1 @blp_shadow_case(float 1.0, float %d)
  %b = call i1 @blp_shadow_case(float %d, float 1.0)
  %c = call i1 @blp_shadow_case(float %d, float %d)
  %ab = and i1 %a, %b
  %abc = and i1 %ab, %c
  %pass = and i1 %ok, %abc
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, 4
  br i1 %more, label %loop, label %done
done:
  %rc = zext i1 %pass to i32
  call void @lml_test_record(ptr @fp_shadow_scale, i32 %rc)
  ret void
}

; P(u,v) = (u,v,u*v). On y = 1-x, z = 3/16 we have u = 1/4 or
; 3/4. Trace in decreasing u so the larger root must be returned first.
@fp_saddle = private constant [16 x float] [
  float 0.0, float 0.0, float 0.0, float 1.0, float 0.0, float 0.0,
  float 0.0, float 1.0, float 0.0, float 1.0, float 1.0, float 1.0,
  float 0.0, float 0.0, float 0.0, float 0.0 ]

define internal i1 @v4_root_case(float %speed) nounwind {
entry:
  %t = alloca [2 x float], align 4
  %u = alloca [2 x float], align 4
  %v = alloca [2 x float], align 4
  %ro = insertvalue %struct.Vec3f {float 1.0, float 0.0, float 0.0}, float 0.1875, 2
  %minus = fneg float %speed
  %rd = call %struct.Vec3f @pbrt_vec3_make(float %minus, float %speed, float 0.0)
  %full = fdiv float 1.0, %speed
  %far_t = fdiv float 0.75, %speed
  %near_t = fdiv float 0.25, %speed
  %n = call i32 @pbrt_blp_intersect_hot(ptr @fp_saddle, %struct.Vec3f %ro, %struct.Vec3f %rd, float %full, ptr %t, ptr %u, ptr %v)
  %two = icmp eq i32 %n, 2
  br i1 %two, label %check, label %done
check:
  %raw = load <2 x float>, ptr %t, align 4
  %single = insertelement <2 x float> poison, float %speed, i32 0
  %speeds = shufflevector <2 x float> %single, <2 x float> poison, <2 x i32> zeroinitializer
  %ts = fmul <2 x float> %raw, %speeds
  %us = load <2 x float>, ptr %u, align 4
  %vs = load <2 x float>, ptr %v, align 4
  %ordered = fcmp oeq <2 x float> %ts, <float 0.25, float 0.75>
  %reverse = fcmp oeq <2 x float> %us, <float 0.75, float 0.25>
  %same = fcmp oeq <2 x float> %vs, %ts
  %a = and <2 x i1> %ordered, %reverse
  %b = and <2 x i1> %a, %same
  %b0 = extractelement <2 x i1> %b, i32 0
  %b1 = extractelement <2 x i1> %b, i32 1
  %sorted = and i1 %b0, %b1
  %m = call i32 @pbrt_blp_intersect_hot(ptr @fp_saddle, %struct.Vec3f %ro, %struct.Vec3f %rd, float %far_t, ptr %t, ptr %u, ptr %v)
  %one = icmp eq i32 %m, 1
  %k = call i32 @pbrt_blp_intersect_hot(ptr @fp_saddle, %struct.Vec3f %ro, %struct.Vec3f %rd, float %near_t, ptr %t, ptr %u, ptr %v)
  %none = icmp eq i32 %k, 0
  %limits = and i1 %one, %none
  %pass = and i1 %limits, %sorted
  br label %done
done:
  %ok = phi i1 [ false, %entry ], [ %pass, %check ]
  ret i1 %ok
}

; On z = u*v the ray is constructed to hit at t = u = 1/2.
; Rounding the whole discriminant once moves both FP64 values one ULP up.
define internal i1 @v4_rounded_root() nounwind {
entry:
  %t = alloca [2 x float], align 8
  %u = alloca [2 x float], align 8
  %v = alloca [2 x float], align 8
  %y = fdiv float 1.0, 5.0
  %z = fdiv float 5.0, 7.0
  %half_y = fmul float 0.5, %y
  %twice_z = fmul float 2.0, %z
  %dz = fsub float %half_y, %twice_z
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %z)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float %y, float %dz)
  ; The next representable value is an open bound. A one-ULP error loses the hit.
  %limit = call float @lml_next_float_up(float 0.5)
  %n = call i32 @pbrt_blp_intersect_hot(ptr @fp_saddle, %struct.Vec3f %ro, %struct.Vec3f %rd, float %limit, ptr %t, ptr %u, ptr %v)
  %one = icmp eq i32 %n, 1
  br i1 %one, label %check, label %done
check:
  %hit = load float, ptr %t, align 8
  %param = load float, ptr %u, align 8
  %distance = fcmp oeq float %hit, 0.5
  %coordinate = fcmp oeq float %param, 0.5
  %same = and i1 %distance, %coordinate
  br label %done
done:
  %ok = phi i1 [ false, %entry ], [ %same, %check ]
  ret i1 %ok
}

define internal void @test_v4_roots() nounwind {
entry:
  %width = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %wide = icmp eq i64 %width, 8
  %exp = select i1 %wide, i32 -560, i32 -80
  %step = call float @pbrt_cpu_ldexpf(float 1.0, i32 %exp)
  %large = fdiv float 1.0, %step
  %unit = call i1 @v4_root_case(float 1.0)
  %slow = call i1 @v4_root_case(float %step)
  %fast = call i1 @v4_root_case(float %large)
  %extremes = and i1 %slow, %fast
  %scales = and i1 %unit, %extremes
  %rounded = call i1 @v4_rounded_root()
  %ok = and i1 %scales, %rounded
  %ret = zext i1 %ok to i32
  call void @lml_test_record(ptr @fp_roots, i32 %ret)
  ret void
}

; Four equiprobable strata per axis, repeated eight times. Both rows
; integrate to 2, with conditionals (1/4,3/4) and (1,0), respectively.
@fp_weights = private constant [4 x float] [float 1.0, float 3.0, float 4.0, float 0.0]
%struct.PiecewiseConstant2D = type { i32, i32, float, float, ptr, ptr, ptr, float, i32, ptr, ptr, ptr, ptr }

define internal void @test_v4_cdf() nounwind {
entry:
  %pc = alloca %struct.PiecewiseConstant2D, align 8
  %pdf = alloca float, align 4
  %init = call i32 @pbrt_pc2d_init(ptr %pc, ptr @fp_weights, i32 2, i32 2)
  %ready = icmp ne i32 %init, 0
  br i1 %ready, label %loop, label %done
loop:
  %i = phi i32 [ 0, %entry ], [ %inc, %loop ]
  %ok = phi i1 [ true, %entry ], [ %still, %loop ]
  %ix = and i32 %i, 31
  %iy = lshr i32 %i, 5
  %fx = uitofp i32 %ix to float
  %fy = uitofp i32 %iy to float
  %xx = fadd float %fx, 0.5
  %yy = fadd float %fy, 0.5
  %x = fmul float %xx, 0.03125
  %y = fmul float %yy, 0.03125
  %q = insertvalue %struct.Vec2f poison, float %x, 0
  %uv = insertvalue %struct.Vec2f %q, float %y, 1
  %p = call %struct.Vec2f @pbrt_pc2d_sample(ptr %pc, %struct.Vec2f %uv, ptr %pdf)
  %s = load float, ptr %pdf, align 4
  %e = call float @pbrt_pc2d_pdf(ptr %pc, %struct.Vec2f %p)
  %row0 = icmp ult i32 %iy, 16
  %left = icmp ult i32 %ix, 8
  %w0 = select i1 %left, float 0.5, float 1.5
  %want = select i1 %row0, float %w0, float 2.0
  %same = fcmp oeq float %s, %e
  %dist = fcmp oeq float %s, %want
  %valid = and i1 %same, %dist
  %still = and i1 %ok, %valid
  %inc = add i32 %i, 1
  %next = icmp ult i32 %inc, 1024
  br i1 %next, label %loop, label %free
free:
  call void @pbrt_pc2d_free(ptr %pc)
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ %still, %free ]
  %ret = zext i1 %pass to i32
  call void @lml_test_record(ptr @fp_cdf2, i32 %ret)
  ret void
}

; v4 returns the rounded boundary, not a value nudged toward the sampled cell.
; The first nonzero cell has a very small but representable interval.
@hdr_row = private constant { float, float, [63 x float] } { float f0x32800000, float 1.0, [63 x float] zeroinitializer }
@hdr_test = private constant [21 x i8] c"parity/hdr_cdf_edges\00"

define internal i1 @check_hdr_edge(i32 %w, i32 %h) nounwind {
entry:
  %map = alloca %struct.PiecewiseConstant2D, align 8
  %pdf = alloca float, align 4
  %r = call i32 @pbrt_pc2d_init(ptr %map, ptr @hdr_row, i32 %w, i32 %h)
  %ready = icmp ne i32 %r, 0
  br i1 %ready, label %probe, label %done
probe:
  %u0 = call %struct.Vec2f @pbrt_pc2d_sample(ptr %map, %struct.Vec2f { float f0x32000000, float f0x32000000 }, ptr %pdf)
  %p0 = load float, ptr %pdf, align 4
  %q0 = call float @pbrt_pc2d_pdf(ptr %map, %struct.Vec2f %u0)
  %e0 = fcmp oeq float %p0, %q0
  %pos = fcmp ogt float %p0, 0.0
  %u1 = call %struct.Vec2f @pbrt_pc2d_sample(ptr %map, %struct.Vec2f { float f0x3F7FFFFF, float f0x3F7FFFFF }, ptr %pdf)
  %p1 = load float, ptr %pdf, align 4
  %q1 = call float @pbrt_pc2d_pdf(ptr %map, %struct.Vec2f %u1)
  %x = extractvalue %struct.Vec2f %u1, 0
  %y = extractvalue %struct.Vec2f %u1, 1
  %horizontal = icmp eq i32 %h, 1
  %coord = select i1 %horizontal, float %x, float %y
  %n = select i1 %horizontal, i32 %w, i32 %h
  %nf = sitofp i32 %n to float
  %expected = fdiv float 2.0, %nf
  %rounded = fcmp oeq float %coord, %expected
  %black = fcmp oeq float %q1, 0.0
  %e1 = and i1 %rounded, %black
  %scale = fmul float %p0, 67108864.0
  %ratio = fcmp oeq float %scale, %p1
  %valid = and i1 %pos, %ratio
  %edges = and i1 %e0, %e1
  %ok = and i1 %valid, %edges
  call void @pbrt_pc2d_free(ptr %map)
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ %ok, %probe ]
  ret i1 %pass
}

define internal void @test_hdr_edges() nounwind {
entry:
  %a = call i1 @check_hdr_edge(i32 4, i32 1)
  %b = call i1 @check_hdr_edge(i32 1, i32 4)
  %c = call i1 @check_hdr_edge(i32 65, i32 1)
  %d = call i1 @check_hdr_edge(i32 1, i32 65)
  %plain = and i1 %a, %b
  %guided = and i1 %c, %d
  %ok = and i1 %plain, %guided
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @hdr_test, i32 %pass)
  ret void
}

@edge_grid = private constant [4 x float] [float 3.0, float 4.0, float 6.0, float 0.0]
@edge_density = private constant [21 x i8] c"parity/v4_sample_pdf\00"
@edge_image = private constant [23 x i8] c"parity/v4_env_boundary\00"

; v4 Sample multiplies 1D PDFs. PDF(uv) uses one division, even in the same cell.
define internal void @test_env_density() nounwind {
entry:
  %map = alloca %struct.PiecewiseConstant2D, align 8
  %pdf = alloca float, align 4
  %rc = call i32 @pbrt_pc2d_init(ptr %map, ptr @edge_grid, i32 2, i32 2)
  %ready = icmp ne i32 %rc, 0
  br i1 %ready, label %check, label %done
check:
  %uv = call %struct.Vec2f @pbrt_pc2d_sample(ptr %map, %struct.Vec2f {float 0.125, float 0.125}, ptr %pdf)
  %sample = load float, ptr %pdf, align 4
  %lookup = call float @pbrt_pc2d_pdf(ptr %map, %struct.Vec2f %uv)
  %a = fcmp oeq float %sample, f0x3F6C4EC6
  %b = fcmp oeq float %lookup, f0x3F6C4EC5
  %ok = and i1 %a, %b
  call void @pbrt_pc2d_free(ptr %map)
  br label %done
done:
  %pass = phi i1 [ false, %entry ], [ %ok, %check ]
  %result = zext i1 %pass to i32
  call void @lml_test_record(ptr @edge_density, i32 %result)
  ret void
}

; A single bright texel at (1,0) or (3,0). SampleLi and SampleLe must
; read the black neighbor at x=0.5 or the octahedral seam at x=1.
define internal i1 @check_env_boundary(i32 %x) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %lt = alloca %struct.PbrtLight, align 16
  %le = alloca %struct.LightLeSample, align 16
  %rc = call i32 @lml_img_init(ptr %img, i32 4, i32 4, i32 3, i32 2, i32 0)
  %allocated = icmp ne i32 %rc, 0
  br i1 %allocated, label %init, label %fail
fail:
  ret i1 false
init:
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 0, i32 0, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 0, i32 1, float 1.0)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 0, i32 2, float 1.0)
  store %struct.PbrtLight zeroinitializer, ptr %lt, align 16
  %xf = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 1
  %sp = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 3
  %ip = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 11
  store i32 5, ptr %lt, align 4
  call void @pbrt_xform_identity(ptr %xf)
  store float 1.0, ptr %sp, align 4
  store ptr %img, ptr %ip, align 8
  call void @pbrt_light_preprocess(ptr %lt, ptr null, %struct.Bounds3f zeroinitializer)
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %center = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f {float 0.5, float 0.5}, float 0.5, <4 x float> %lam, i32 0)
  %L = extractvalue %struct.LightLiSample %center, 0
  %L0 = extractelement <4 x float> %L, i32 0
  %bright = fcmp ogt float %L0, 0.0
  br label %sample
sample:
  %mode = phi i32 [ 0, %init ], [ 1, %sample ]
  %sofar = phi i1 [ %bright, %init ], [ %pass, %sample ]
  %s = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f {float f0x3F7FFFFF, float 0.5}, float 0.5, <4 x float> %lam, i32 %mode)
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %pdf_ok = fcmp oeq float %pdf, f0x3FA2F983
  %flag = extractvalue %struct.LightLiSample %s, 5
  %sampled = icmp eq i32 %flag, 1
  %positive = and i1 %pdf_ok, %sampled
  %li = extractvalue %struct.LightLiSample %s, 0
  %zero = fcmp oeq <4 x float> %li, zeroinitializer
  %black = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %zero)
  %valid = and i1 %black, %positive
  %pass = and i1 %valid, %sofar
  %again = icmp eq i32 %mode, 0
  br i1 %again, label %sample, label %emit
emit:
  store %struct.LightLeSample zeroinitializer, ptr %le, align 16
  %ok = call i32 @pbrt_light_sample_le(ptr %lt, ptr null, %struct.Vec2f {float f0x3F7FFFFF, float 0.5}, %struct.Vec2f {float 0.5, float 0.5}, float 0.5, <4 x float> %lam, ptr %le)
  %out = load %struct.LightLeSample, ptr %le, align 16
  %emitted = extractvalue %struct.LightLeSample %out, 0
  %dir = extractvalue %struct.LightLeSample %out, 5
  %dir_ok = fcmp oeq float %dir, f0x3FA2F983
  %dark = fcmp oeq <4 x float> %emitted, zeroinitializer
  %all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %dark)
  %success = icmp eq i32 %ok, 1
  %emission = and i1 %dir_ok, %success
  %emit_ok = and i1 %emission, %all
  %result = and i1 %pass, %emit_ok
  call void @pbrt_light_free(ptr %lt)
  call void @lml_img_free(ptr %img)
  ret i1 %result
}

%struct.GPixel = type { double, [3 x double], [13 x float], i64, [3 x float], [3 x float] }
%struct.Visible = type { i32, [13 x float], <4 x float> }
@gb_stat = private constant [23 x i8] c"parity/gbuffer_samples\00"
@gb_lut = private constant [4 x <4 x float>] [
  <4 x float> <float 4.0, float 0.0, float 0.0, float 0.0>,
  <4 x float> <float 0.0, float 4.0, float 0.0, float 0.0>,
  <4 x float> <float 0.0, float 0.0, float 4.0, float 0.0>,
  <4 x float> zeroinitializer], align 16
declare void @pbrt_gbuffer_add(ptr, ptr, i32, i32, ptr, <4 x float>, %struct.SampledWavelengths, float, float, float)

; Reproduce the same sensor values independently of path sampling. The
; statistics see only hits, before multiplication by signed filter weights.
define internal void @test_gbuffer_samples() nounwind {
entry:
  %film = alloca %struct.PbrtFilm, align 8
  %pixel = alloca %struct.GPixel, align 8
  %v = alloca %struct.Visible, align 16
  store %struct.PbrtFilm zeroinitializer, ptr %film, align 8
  store %struct.GPixel zeroinitializer, ptr %pixel, align 8
  store %struct.Visible zeroinitializer, ptr %v, align 16
  store i32 1, ptr %film, align 4
  %aux = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  store ptr %pixel, ptr %aux, align 8
  %swl = insertvalue %struct.SampledWavelengths { <4 x float> zeroinitializer, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0> }, <4 x float> <float 360.0, float 361.0, float 362.0, float 363.0>, 0
  call void @pbrt_gbuffer_add(ptr %film, ptr %v, i32 0, i32 0, ptr @gb_lut, <4 x float> zeroinitializer, %struct.SampledWavelengths %swl, float 1.0, float 1.0, float 128.0)
  store i32 1, ptr %v, align 4
  call void @pbrt_gbuffer_add(ptr %film, ptr %v, i32 0, i32 0, ptr @gb_lut, <4 x float> <float 0.0, float 2.0, float 0.0, float 0.0>, %struct.SampledWavelengths %swl, float 1.0, float 1.0, float 128.0)
  call void @pbrt_gbuffer_add(ptr %film, ptr %v, i32 0, i32 0, ptr @gb_lut, <4 x float> <float 0.0, float 4.0, float 0.0, float 0.0>, %struct.SampledWavelengths %swl, float -0.5, float 1.0, float 128.0)
  call void @pbrt_gbuffer_add(ptr %film, ptr %v, i32 0, i32 0, ptr @gb_lut, <4 x float> <float 0.0, float 6.0, float 0.0, float 0.0>, %struct.SampledWavelengths %swl, float 0.25, float 1.0, float 128.0)
  %state = load %struct.GPixel, ptr %pixel, align 8
  %w = extractvalue %struct.GPixel %state, 0
  %count = extractvalue %struct.GPixel %state, 3
  %mean = extractvalue %struct.GPixel %state, 4, 1
  %m2 = extractvalue %struct.GPixel %state, 5, 1
  %w_ok = fcmp oeq double %w, 0.75
  %n_ok = icmp eq i64 %count, 3
  %m_ok = fcmp oeq float %mean, 4.0
  %s_ok = fcmp oeq float %m2, 8.0
  %a = and i1 %w_ok, %n_ok
  %b = and i1 %m_ok, %s_ok
  %ok = and i1 %a, %b
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @gb_stat, i32 %pass)
  ret void
}

; The CPU density uses a rounded FP32 log before division. Check all bits.
@exp_round = private unnamed_addr constant [28 x i8] c"parity/exponential_rounding\00", align 1

@t_ray_scale = private constant [26 x i8] c"parity/instance_ray_scale\00"
declare void @pbrt_mat4_apply_ray_tmax(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr) nounwind

@t_geo_axis = private constant [25 x i8] c"parity/geometry_ray_axes\00"
declare float @pbrt_mat4_apply_geometry_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr, ptr, ptr) nounwind

; The x row scales by two, the z row only translates. Only a lossless
; translation may drop its point error, even in a mixed transform.
define internal i1 @geometry_ray_axis(float %z, float %shift, i1 %exact, i1 %along_x) nounwind {
entry:
  %xf = alloca %struct.Transform, align 32
  %ro = alloca %struct.Vec3f, align 16
  %rd = alloca %struct.Vec3f, align 16
  %limit = alloca float, align 8
  %v = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %shift)
  call void @pbrt_xform_translate(%struct.Vec3f %v, ptr %xf)
  store float 2.0, ptr %xf, align 4
  %o = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float %z)
  %dx = select i1 %along_x, float 1.0, float 0.0
  %dz = select i1 %along_x, float 0.0, float 1.0
  %d = call %struct.Vec3f @pbrt_vec3_make(float %dx, float 0.0, float %dz)
  %dt = call float @pbrt_mat4_apply_geometry_ray(ptr %xf, %struct.Vec3f %o, %struct.Vec3f %d, float 8.0, ptr %ro, ptr %rd, ptr %limit)
  %p = load %struct.Vec3f, ptr %ro, align 4
  %oz = extractvalue %struct.Vec3f %p, 2
  %t = load float, ptr %limit, align 4
  br i1 %exact, label %preserved, label %rounded
preserved:
  %want = fadd float %z, %shift
  %z_ok = fcmp oeq float %oz, %want
  %dt_ok = fcmp oeq float %dt, 0.0
  %limit_ok = fcmp oeq float %t, 8.0
  %a = and i1 %z_ok, %dt_ok
  %b = and i1 %a, %limit_ok
  ret i1 %b
rounded:
  call void @pbrt_mat4_apply_ray_tmax(ptr %xf, %struct.Vec3f %o, %struct.Vec3f %d, float 8.0, ptr %ro, ptr %rd, ptr %limit)
  %ref = load float, ptr %limit, align 4
  %ref_p = load %struct.Vec3f, ptr %ro, align 4
  %ref_z = extractvalue %struct.Vec3f %ref_p, 2
  %shortened = fcmp ogt float %dt, 0.0
  %same_t = fcmp oeq float %t, %ref
  %ideal = fadd float %z, %shift
  %expected = select i1 %along_x, float %ideal, float %ref_z
  %same_z = fcmp oeq float %oz, %expected
  %c = and i1 %same_z, %same_t
  %e = and i1 %c, %shortened
  ret i1 %e
}

define internal void @test_geometry_ray_axes() nounwind {
entry:
  %up = call float @lml_next_float_up(float 1.0)
  %eps = fsub float %up, 1.0
  %large = fdiv float 1.0, %eps
  %prev = call float @lml_next_float_down(float 1.0)
  %max = call float @lml_next_float_down(float f0x7F800000)
  %high = fmul float %max, 0.75
  %neg = fneg float %high
  %a = call i1 @geometry_ray_axis(float 0.5, float %large, i1 false, i1 false)
  %b = call i1 @geometry_ray_axis(float %large, float 0.75, i1 false, i1 false)
  %c = call i1 @geometry_ray_axis(float %prev, float %large, i1 false, i1 false)
  %d = call i1 @geometry_ray_axis(float 1.0, float %large, i1 true, i1 false)
  %e = call i1 @geometry_ray_axis(float 1.0, float %large, i1 false, i1 true)
  %f = call i1 @geometry_ray_axis(float %high, float 0.0, i1 true, i1 false)
  %g = call i1 @geometry_ray_axis(float %high, float %neg, i1 true, i1 false)
  %ab = and i1 %a, %b
  %cd = and i1 %c, %d
  %ef = and i1 %e, %f
  %abcd = and i1 %ab, %cd
  %efg = and i1 %ef, %g
  %pass = and i1 %abcd, %efg
  %ok = zext i1 %pass to i32
  call void @lml_test_record(ptr @t_geo_axis, i32 %ok)
  ret void
}

define internal float @instance_limit(float %s) nounwind {
entry:
  %xf = alloca %struct.Transform, align 32
  %ro = alloca %struct.Vec3f, align 16
  %rd = alloca %struct.Vec3f, align 16
  %limit = alloca float, align 8
  call void @pbrt_xform_scale(float %s, float %s, float %s, ptr %xf)
  %o = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 4.0)
  %d = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 2.0, float -4.0)
  call void @pbrt_mat4_apply_ray_tmax(ptr %xf, %struct.Vec3f %o, %struct.Vec3f %d, float 1.0, ptr %ro, ptr %rd, ptr %limit)
  %r = load float, ptr %limit, align 8
  ret float %r
}

define internal void @test_instance_scale() nounwind {
entry:
  %small = fmul float f0x00800000, f0x53800000
  %large = fdiv float 1.0, %small
  %a = call float @instance_limit(float %small)
  %b = call float @instance_limit(float %large)
  %ref = call float @instance_limit(float 1.0)
  %positive = fcmp ogt float %ref, 0.0
  %shorter = fcmp olt float %ref, 1.0
  %valid = and i1 %positive, %shorter
  %ae = fcmp oeq float %a, %ref
  %be = fcmp oeq float %b, %ref
  %same = and i1 %ae, %be
  %pass = and i1 %valid, %same
  %ok = zext i1 %pass to i32
  call void @lml_test_record(ptr @t_ray_scale, i32 %ok)
  ret void
}

define internal void @test_exp_rounding() nounwind {
entry:
  %d0 = call float @pbrt_sample_exponential(float f0x34000000, float 1.0)
  %p0 = fcmp oeq float %d0, f0x34000001
  %d1 = call float @pbrt_sample_exponential(float f0x3E61D4E0, float 1.0)
  %p1 = fcmp oeq float %d1, f0x3E7F21BD
  %d2 = call float @pbrt_sample_exponential(float f0x3EE39B10, float 1.0)
  %p2 = fcmp oeq float %d2, f0x3F1684BE
  %d3 = call float @pbrt_sample_exponential(float f0x3F2A42FF, float 1.0)
  %p3 = fcmp oeq float %d3, f0x3F8C0430
  %a = and i1 %p0, %p1
  %b = and i1 %p2, %p3
  ; 2^-65 vanishes in 1-u at both widths. A real flight still results.
  %direct = call float @pbrt_sample_exponential(float f0x1F000000, float 2.0)
  %inverse = call float @pbrt_sample_exponential_with_inv_rate(float f0x1F000000, float 0.5)
  %rate_ok = fcmp oeq float %direct, f0x1E800000
  %inv_ok = fcmp oeq float %inverse, f0x1E800000
  %both = and i1 %rate_ok, %inv_ok
  %exact = and i1 %a, %b
  %all = and i1 %exact, %both
  %pass = zext i1 %all to i32
  call void @lml_test_record(ptr @exp_round, i32 %pass)
  ret void
}

define internal void @test_fp_math() nounwind {
entry:
  ; OneMinusEpsilon leaves a 2^-24 survival probability.
  %t = call float @pbrt_sample_exponential_with_inv_rate(float f0x3F7FFFFF, float 1.0)
  %a = fcmp oeq float %t, f0x41851592
  ; At the endpoint log1p(-1) gives an infinite free path.
  %edge = call float @pbrt_sample_exponential_with_inv_rate(float 1.0, float 0.5)
  %b1 = fcmp oeq float %edge, f0x7F800000
  %edge_direct = call float @pbrt_sample_exponential(float 1.0, float 2.0)
  %b2 = fcmp oeq float %edge_direct, f0x7F800000
  %b = and i1 %b1, %b2
  %both = and i1 %a, %b
  ; For a tiny majorant, 1/sigma overflows. An optical distance of
  ; log(2) / 2^-128 remains finite when divided by the actual rate.
  %dt = call float @pbrt_sample_exponential(float 0.5, float f0x00200000)
  %scaled = fmul float %dt, f0x00200000
  %direct = call i1 @approx_f(float %scaled, float f0x3F317218, float f0x34000000)
  %tail_ok = and i1 %both, %direct
  %pass = zext i1 %tail_ok to i32
  call void @lml_test_record(ptr @fp_tail, i32 %pass)

  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %sw, 0
  %bb = call <4 x float> @pbrt_blackbody_spec4(<4 x float> %lams, float 1600.0)
  %l0 = extractelement <4 x float> %lams, i32 0
  %b0 = extractelement <4 x float> %bb, i32 0
  %ref = call float @pbrt_blackbody_normalized(float %l0, float 1600.0)
  %bbok = fcmp oeq float %b0, %ref
  ; x = -1/sqrt(3) maps to 0.25 for both ordinary and baked spectra.
  %raw = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly {float 0.0, float 0.0, float f0xBF13CD3A}, <4 x float> %lams)
  %bake = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> <float 0.0, float 0.0, float f0xBF13CD3A, float 1.0>, <4 x float> %lams)
  %same = fcmp oeq <4 x float> %raw, %bake
  %exact = fcmp oeq <4 x float> %raw, <float 0.25, float 0.25, float 0.25, float 0.25>
  %lanes = and <4 x i1> %same, %exact
  %all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %lanes)
  %ok = and i1 %all, %bbok
  %ok_i = zext i1 %ok to i32
  call void @lml_test_record(ptr @fp_spec, i32 %ok_i)
  ret void
}

%struct.SquareMatrix3 = type { [9 x float] }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3, ptr, ptr
}
declare ptr @pbrt_colorspace_get_named(ptr captures(none)) nounwind memory(read)
declare %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr captures(none), %struct.Vec3f) nounwind memory(read)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr captures(none), <4 x float>) nounwind memory(read)
@aces_name = private unnamed_addr constant [11 x i8] c"aces2065-1\00"
@aces_env = private unnamed_addr constant [24 x i8] c"parity/aces_environment\00"

; Non-neutral ACES2065-1 radiance needs both its own reconstruction
; table and D60. A maximum of 0.5 fixes the spectrum scale at 1.
define internal i1 @check_aces_env(i32 %size) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %lt = alloca %struct.PbrtLight, align 16
  store %struct.PbrtLight zeroinitializer, ptr %lt, align 16
  %rc = call i32 @lml_img_init(ptr %img, i32 %size, i32 %size, i32 3, i32 2, i32 0)
  %allocated = icmp ne i32 %rc, 0
  br i1 %allocated, label %init, label %fail
fail:
  ret i1 false
init:
  %csp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 5
  store i32 4, ptr %csp, align 4
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.25, float 0.125)
  %pixels = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 6
  %data = load ptr, ptr %pixels, align 8
  %n = mul i32 %size, %size
  br label %fill
fill:
  %i = phi i32 [ 0, %init ], [ %next, %fill ]
  %p = getelementptr %struct.Vec3f, ptr %data, i32 %i
  store %struct.Vec3f %rgb, ptr %p, align 4
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, %n
  br i1 %more, label %fill, label %check
check:
  %xf = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 1
  %sp = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 3
  %ip = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 11
  store i32 5, ptr %lt, align 4
  call void @pbrt_xform_identity(ptr %xf)
  store float 1.0, ptr %sp, align 4
  store ptr %img, ptr %ip, align 8
  call void @pbrt_light_preprocess(ptr %lt, ptr null, %struct.Bounds3f zeroinitializer)
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %cs = call ptr @pbrt_colorspace_get_named(ptr @aces_name)
  %tp = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 7
  %wp = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 6
  %table = load ptr, ptr %tp, align 8
  %white = load ptr, ptr %wp, align 8
  %poly = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %table, %struct.Vec3f %rgb)
  %raw = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %poly, <4 x float> %lam)
  %d60 = call <4 x float> @pbrt_densely_sampled_eval4(ptr %white, <4 x float> %lam)
  %expected = fmul <4 x float> %raw, %d60
  %s = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f {float 0.125, float 0.25}, float 0.5, <4 x float> %lam, i32 0)
  %wi = extractvalue %struct.LightLiSample %s, 1
  %li = extractvalue %struct.LightLiSample %s, 0
  %le = call <4 x float> @pbrt_light_le(ptr %lt, %struct.Vec3f %wi, <4 x float> %lam)
  %eq_i = fcmp oeq <4 x float> %li, %expected
  %eq_e = fcmp oeq <4 x float> %le, %expected
  %both = and <4 x i1> %eq_i, %eq_e
  %ok = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %both)
  call void @pbrt_light_free(ptr %lt)
  call void @lml_img_free(ptr %img)
  ret i1 %ok
}

; 4096 texels triggered the old Half packing. Left and right luminances
; are in a 1:2 ratio, with values that cannot be represented in Half.
define internal void @test_fp_env() nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  %lt = alloca %struct.PbrtLight, align 16
  store %struct.PbrtLight zeroinitializer, ptr %lt, align 16
  %rc = call i32 @lml_img_init(ptr %img, i32 64, i32 64, i32 3, i32 2, i32 0)
  %allocated = icmp ne i32 %rc, 0
  br i1 %allocated, label %fill, label %end
fill:
  %i = phi i32 [ 0, %entry ], [ %next, %fill ]
  %x = and i32 %i, 63
  %y = lshr i32 %i, 6
  %left = icmp ult i32 %x, 32
  %v = select i1 %left, float 1.000244140625, float 2.00048828125
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 0, float %v)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 1, float %v)
  call void @lml_img_set_channel(ptr %img, i32 %x, i32 %y, i32 2, float %v)
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 4096
  br i1 %more, label %fill, label %sample
sample:
  %xf = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 1
  %sp = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 3
  %ip = getelementptr %struct.PbrtLight, ptr %lt, i64 0, i32 11
  store i32 5, ptr %lt, align 4
  call void @pbrt_xform_identity(ptr %xf)
  store float 1.0, ptr %sp, align 4
  store ptr %img, ptr %ip, align 8
  call void @pbrt_light_preprocess(ptr %lt, ptr null, %struct.Bounds3f zeroinitializer)
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %s = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec2f {float 0.125, float 0.25}, float 0.5, <4 x float> %lam, i32 0)
  %wi = extractvalue %struct.LightLiSample %s, 1
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %query = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi, i32 0, %struct.Vec2f zeroinitializer)
  %match = fcmp oeq float %pdf, %query
  %density = call i1 @approx_f(float %pdf, float f0x3D594CAF, float f0x33D6BF95)
  %L = extractvalue %struct.LightLiSample %s, 0
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float 1.000244140625, float 1.000244140625, float 1.000244140625)
  %ref = call <4 x float> @pbrt_rgb_to_illuminant_spec4(%struct.Vec3f %rgb, <4 x float> %lam)
  %eq = fcmp oeq <4 x float> %L, %ref
  %color = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %eq)
  %m = and i1 %match, %density
  ; Direct environment visibility must index the correct (bright) texel too.
  %right = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f {float 0.75, float 0.25})
  %le = call <4 x float> @pbrt_light_le(ptr %lt, %struct.Vec3f %right, <4 x float> %lam)
  %rgb2 = call %struct.Vec3f @pbrt_vec3_make(float 2.00048828125, float 2.00048828125, float 2.00048828125)
  %bright = call <4 x float> @pbrt_rgb_to_illuminant_spec4(%struct.Vec3f %rgb2, <4 x float> %lam)
  %eq2 = fcmp oeq <4 x float> %le, %bright
  %direct = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %eq2)
  %both = and i1 %direct, %color
  %pass = and i1 %m, %both
  call void @pbrt_light_free(ptr %lt)
  call void @lml_img_free(ptr %img)
  br label %end
end:
  %ok = phi i1 [ false, %entry ], [ %pass, %sample ]
  %res = zext i1 %ok to i32
  call void @lml_test_record(ptr @fp_env, i32 %res)
  ret void
}

define internal i1 @check_fp_hit(ptr %bvh, float %x, float %y, float %z, i32 %lid, i32 %expected_face) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %o = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float 2.0)
  %d = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %o, %struct.Vec3f %d, float 8.0, ptr %si)
  %valid = icmp ne i32 %hit, 0
  br i1 %valid, label %check, label %miss
check:
  %zp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0, i32 2
  %lp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 10
  %actual = load float, ptr %zp, align 4
  %id = load i32, ptr %lp, align 4
  %fp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %face = load i32, ptr %fp, align 4
  %a = call i1 @approx_f(float %actual, float %z, float f0x360637BD)
  %b = icmp eq i32 %id, %lid
  %matches = icmp eq i32 %face, %expected_face
  %analytic = icmp slt i32 %expected_face, 0
  %face_ok = or i1 %analytic, %matches
  %hit_ok = and i1 %a, %b
  %ok = and i1 %hit_ok, %face_ok
  ret i1 %ok
miss:
  ret i1 false
}

; At the same (u,v), SampleLe, PDF_Le, SampleLi and PDF_Li must use
; the local area measure. Place the reference one unit along the normal.
define internal i1 @check_fp_area(ptr %lights, i64 %idx, float %area_pdf, %struct.Vec2f %uv) nounwind {
entry:
  %le = alloca %struct.LightLeSample, align 16
  %pp = alloca float, align 4
  %pd = alloca float, align 4
  %lt = getelementptr %struct.PbrtLight, ptr %lights, i64 %idx
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %rc = call i32 @pbrt_light_sample_le(ptr %lt, ptr null, %struct.Vec2f %uv, %struct.Vec2f %uv, float 0.5, <4 x float> %lam, ptr %le)
  %valid = icmp ne i32 %rc, 0
  br i1 %valid, label %check, label %fail
check:
  %s = load %struct.LightLeSample, ptr %le, align 16
  %p = extractvalue %struct.LightLeSample %s, 1
  %d = extractvalue %struct.LightLeSample %s, 2
  %n = extractvalue %struct.LightLeSample %s, 3
  %pos = extractvalue %struct.LightLeSample %s, 4
  %dir = extractvalue %struct.LightLeSample %s, 5
  %hit_uv = extractvalue %struct.LightLeSample %s, 9
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %d, i32 1, ptr %pp, ptr %pd, %struct.Vec2f %hit_uv)
  %qp = load float, ptr %pp, align 4
  %qd = load float, ptr %pd, align 4
  %ref = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %n)
  %li = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %ref, %struct.Vec3f %n, %struct.Vec2f %uv, float 0.5, <4 x float> %lam, i32 0)
  %wi = extractvalue %struct.LightLiSample %li, 1
  %pdf = extractvalue %struct.LightLiSample %li, 2
  %pdf2 = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %ref, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %wi, i32 0, %struct.Vec2f %hit_uv)
  %a = call i1 @approx_f(float %pos, float %area_pdf, float f0x360637BD)
  %b = call i1 @approx_f(float %dir, float %qd, float f0x360637BD)
  ; The sphere reference is two radii away: 1 / (2 pi (1 - sqrt(3/4))).
  %sphere = icmp eq i64 %idx, 2
  %expected = select i1 %sphere, float f0x3F980EB4, float %area_pdf
  %c = call i1 @approx_f(float %pdf, float %expected, float f0x370637BD)
  %e = call i1 @approx_f(float %pdf, float %pdf2, float f0x360637BD)
  %f = fcmp oeq float %pos, %qp
  %ab = and i1 %a, %b
  %ce = and i1 %c, %e
  %both = and i1 %ab, %ce
  %ok = and i1 %both, %f
  ret i1 %ok
fail:
  ret i1 false
}

declare float @pbrt_vec3_len_sq(%struct.Vec3f) memory(none)
declare float @llvm.sqrt.f32(float)
@ns_test = private unnamed_addr constant [29 x i8] c"parity/vertex_normal_weights\00"
@ns_ply_path = private unnamed_addr constant [32 x i8] c"build/test_tmp/pbrt-normals.ply\00"
@ns_scene_path = private unnamed_addr constant [33 x i8] c"build/test_tmp/pbrt-normals.pbrt\00"
@ns_ply = private unnamed_addr constant [253 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 3\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aproperty float nx\0Aproperty float ny\0Aproperty float nz\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 0 0 0 2\0A1 0 0 1 0 0\0A0 1 0 1 0 0\0A3 0 1 2\0A\00"
@ns_scene = private unnamed_addr constant [849 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AShape \22bilinearmesh\22 \22point3 P\22 [24 0 0 28 -3 0 27 4 0 31 1 0] \22normal N\22 [3 4 3 3 4 3 3 4 3 3 4 3] \22integer indices\22 [0 1 2 3]\0AShape \22bilinearmesh\22 \22point3 P\22 [40 0 0 43 4 0 36 3 0 39 7 0] \22normal N\22 [3 4 3 3 4 3 3 4 3 3 4 3] \22integer indices\22 [0 1 2 3]\0AShape \22plymesh\22 \22string filename\22 \22pbrt-normals.ply\22\0ATranslate 2 0 0\0AScale 2 1 1\0AShape \22plymesh\22 \22string filename\22 \22pbrt-normals.ply\22\0ATranslate 2 0 0\0AShape \22trianglemesh\22 \22point3 P\22 [0 0 0 1 0 0 0 1 0] \22normal N\22 [0 0 2 1 0 0 1 0 0] \22integer indices\22 [0 1 2]\0ATranslate 2 0 0\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0 1 0 0 0 1 0 1 1 0] \22normal N\22 [0 0 2 1 0 0 0 0 2 1 0 0] \22point2 uv\22 [0 0 2 0 0 1 2 1] \22integer indices\22 [0 1 2 3]\0ATranslate 2 0 0\0AAreaLightSource \22diffuse\22\0AShape \22plymesh\22 \22string filename\22 \22pbrt-normals.ply\22\0A\00"

; After Scale(2,1,1), half of the weight is on (0,0,2) and half
; on (0.5,0,0). Normalize only their sum: ns = (1,0,4)/sqrt(17).
; Without the scale, the expected z:x ratio is 2:1 instead.
define internal i1 @check_normal_weights(ptr %bvh, float %x, float %ratio) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %ro = call %struct.Vec3f @pbrt_vec3_make(float %x, float 0.25, float 1.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 2.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  br i1 %found, label %check, label %fail
check:
  %np = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %n = load %struct.Vec3f, ptr %np, align 4
  %nx = extractvalue %struct.Vec3f %n, 0
  %nz = extractvalue %struct.Vec3f %n, 2
  %square = fmul float %ratio, %ratio
  %len2 = fadd float %square, 1.0
  %root = call float @llvm.sqrt.f32(float %len2)
  %rx = fdiv float 1.0, %root
  %rz = fdiv float %ratio, %root
  %xok = call i1 @approx_f(float %nx, float %rx, float f0x358637BD)
  %zok = call i1 @approx_f(float %nz, float %rz, float f0x358637BD)
  %normal = and i1 %xok, %zok
  ; With default triangle UVs, dN/du = N1-N0, dN/dv = N2-N1.
  ; These must preserve the same unnormalized source weights as ns.
  %mesh_p = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 11
  %mesh = load i32, ptr %mesh_p, align 4
  %tri = icmp sge i32 %mesh, 0
  %up = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 15
  %vp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 16
  %u = load %struct.Vec3f, ptr %up, align 4
  %v = load %struct.Vec3f, ptr %vp, align 4
  %ux = extractvalue %struct.Vec3f %u, 0
  %uz = extractvalue %struct.Vec3f %u, 2
  %target = fdiv float 2.0, %ratio
  ; The patch uses s=2u: both dN/ds and dP/ds must be halved.
  %half = fmul float %target, 0.5
  %ex = select i1 %tri, float %target, float %half
  %ez = select i1 %tri, float -2.0, float -1.0
  %ux_ok = fcmp oeq float %ux, %ex
  %uz_ok = fcmp oeq float %uz, %ez
  %u_ok = and i1 %ux_ok, %uz_ok
  %v2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %v)
  %v_ok = fcmp oeq float %v2, 0.0
  %partials = and i1 %u_ok, %v_ok
  ; N varies with u on both mesh kinds. The geometric partial is
  ; horizontal, while the shading tangent lies in the plane of ns.
  %gp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %sp = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %g = load %struct.Vec3f, ptr %gp, align 4
  %ss = load %struct.Vec3f, ptr %sp, align 4
  %gx = extractvalue %struct.Vec3f %g, 0
  %gz = extractvalue %struct.Vec3f %g, 2
  %sx = extractvalue %struct.Vec3f %ss, 0
  %sz = extractvalue %struct.Vec3f %ss, 2
  %flat = fcmp oeq float %gz, 0.0
  %expected_tri = fmul float %ratio, 0.5
  %expected_geom = select i1 %tri, float %expected_tri, float 1.0
  %length_ok = fcmp oeq float %gx, %expected_geom
  %geometry = and i1 %flat, %length_ok
  %sx_n = fmul float %sx, %nx
  %sz_n = fmul float %sz, %nz
  %dot = fadd float %sx_n, %sz_n
  %orthogonal = call i1 @approx_f(float %dot, float 0.0, float f0x358637BD)
  %proj = fmul float %gx, %nz
  %crossed = fmul float %proj, %nz
  ; Triangle: cross(cross(ns, dpdu), ns); patch: RotateFromTo(n, ns).
  %expected_x = select i1 %tri, float %crossed, float %proj
  %rotated = call i1 @approx_f(float %sx, float %expected_x, float f0x360637BD)
  %basis = and i1 %orthogonal, %rotated
  %frame = and i1 %geometry, %basis
  %checked = and i1 %partials, %frame
  %ok = and i1 %normal, %checked
  ret i1 %ok
fail:
  ret i1 false
}

; Rotating (4,-3,0) to the shading plane of (3,4,3) cancels the
; X component exactly when the two products round separately. Check
; both tangent slots by rotating the second patch's parameterization.
define internal i1 @check_patch_tangent(ptr %bvh, float %x, float %y, i1 %use_v) nounwind {
entry:
  %si = alloca %struct.SurfaceInteraction, align 16
  %ro = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float 1.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %hit = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro, %struct.Vec3f %rd, float 2.0, ptr %si)
  %found = icmp ne i32 %hit, 0
  br i1 %found, label %check, label %fail
check:
  %du = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 17
  %dv = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 18
  %ptr = select i1 %use_v, ptr %dv, ptr %du
  %t = load %struct.Vec3f, ptr %ptr, align 4
  %tx = extractvalue %struct.Vec3f %t, 0
  %zero = fcmp oeq float %tx, 0.0
  %len2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %t)
  %valid = call i1 @approx_f(float %len2, float 25.0, float 0.000030517578125)
  %ok = and i1 %zero, %valid
  ret i1 %ok
fail:
  ret i1 false
}

define internal void @test_normal_weights() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @pbrt_scene_init(ptr %sc)
  %w0 = call i32 @pbrt_write_entire_file(ptr @ns_ply_path, ptr @ns_ply, i64 252)
  %w1 = call i32 @test_write_scene(ptr @ns_scene_path, ptr @ns_scene)
  %rc = call i32 @pbrt_parse_scene_file(ptr @ns_scene_path, ptr %sc)
  %w = and i32 %w0, %w1
  %r = and i32 %w, %rc
  %parsed = icmp ne i32 %r, 0
  br i1 %parsed, label %finalize, label %end
finalize:
  %fin = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %fin, 0
  br i1 %ready, label %check, label %end
check:
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %identity = call i1 @check_normal_weights(ptr %bvh, float 0.25, float 2.0)
  %deferred = call i1 @check_normal_weights(ptr %bvh, float 2.5, float 4.0)
  %tri = call i1 @check_normal_weights(ptr %bvh, float 6.5, float 4.0)
  %blp = call i1 @check_normal_weights(ptr %bvh, float 11.0, float 4.0)
  %emitter = call i1 @check_normal_weights(ptr %bvh, float 14.5, float 4.0)
  %both = and i1 %identity, %deferred
  %ply = and i1 %both, %emitter
  %inline = and i1 %tri, %blp
  %u = call i1 @check_patch_tangent(ptr %bvh, float 27.5, float 0.5, i1 false)
  %v = call i1 @check_patch_tangent(ptr %bvh, float 39.5, float 3.5, i1 true)
  %tangents = and i1 %u, %v
  %weights = and i1 %ply, %inline
  %all = and i1 %weights, %tangents
  br label %end
end:
  %ok = phi i1 [ false, %entry ], [ false, %finalize ], [ %all, %check ]
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @ns_test, i32 %pass)
  call void @pbrt_scene_free(ptr %sc)
  %rm0 = call i32 @lml_fs_remove(ptr @ns_scene_path)
  %rm1 = call i32 @lml_fs_remove(ptr @ns_ply_path)
  ret void
}

define internal void @test_fp_geometry() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %pmf = alloca float, align 4
  call void @pbrt_scene_init(ptr %sc)
  %w0 = call i32 @pbrt_write_entire_file(ptr @fp_ply_file, ptr @fp_mesh, i64 245)
  %w1 = call i32 @test_write_scene(ptr @fp_pbrt_file, ptr @fp_scene)
  %rc = call i32 @pbrt_parse_scene_file(ptr @fp_pbrt_file, ptr %sc)
  %rc1 = call i32 @pbrt_scene_finalize(ptr %sc)
  %nlp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nsp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %nl = load i32, ptr %nlp, align 4
  %ns = load i32, ptr %nsp, align 4
  %l_ok = icmp eq i32 %nl, 6
  %s_ok = icmp eq i32 %ns, 6
  %sizes = and i1 %l_ok, %s_ok
  %written = and i32 %w0, %w1
  %scene_ok = and i32 %rc, %rc1
  %ready = and i32 %written, %scene_ok
  %parsed = icmp ne i32 %ready, 0
  %run = and i1 %sizes, %parsed
  br i1 %run, label %hits, label %end
hits:
  ; z = u*v: a triangulation would hit z=0 or z=1/2, not z=1/4.
  %bvh = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  ; Check PLY face IDs and discard the oversized inline face map.
  ; A sphere has no mesh face map.
  %p0 = call i1 @check_fp_hit(ptr %bvh, float 0.5, float 0.5, float 0.25, i32 -1, i32 42)
  %p1 = call i1 @check_fp_hit(ptr %bvh, float 4.5, float 0.5, float 0.25, i32 0, i32 42)
  %p2 = call i1 @check_fp_hit(ptr %bvh, float 6.25, float 0.25, float 0.0, i32 1, i32 9)
  %p3 = call i1 @check_fp_hit(ptr %bvh, float 24.5, float 0.5, float 0.25, i32 5, i32 0)
  %p4 = call i1 @check_fp_hit(ptr %bvh, float 10.5, float 0.0, float f0x3F5DB3D7, i32 2, i32 -1)
  %p5 = call i1 @check_fp_hit(ptr %bvh, float 2.25, float 0.25, float 0.0, i32 -1, i32 9)
  %sp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %sh = load ptr, ptr %sp, align 8
  %fidp = getelementptr %struct.PbrtShape, ptr %sh, i64 0, i32 2
  %fid = load i32, ptr %fidp, align 4
  %face = icmp eq i32 %fid, 42
  %h0 = and i1 %p0, %p1
  %h1 = and i1 %p2, %p3
  %h2 = and i1 %p4, %p5
  %h3 = and i1 %h0, %h1
  %h4 = and i1 %h2, %face
  %hit = and i1 %h3, %h4
  %lp = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %ls = load ptr, ptr %lp, align 8
  %midpoint = insertvalue %struct.Vec2f {float 0.5, float 0.0}, float 0.5, 1
  ; v4 Area() remains in object space, even for the disk under Scale(2,3,1).
  %a = call i1 @check_fp_area(ptr %ls, i64 2, float f0x3DA2F983, %struct.Vec2f %midpoint)
  %b = call i1 @check_fp_area(ptr %ls, i64 3, float f0x3EA2F983, %struct.Vec2f %midpoint)
  %c = call i1 @check_fp_area(ptr %ls, i64 4, float f0x3DA2F983, %struct.Vec2f %midpoint)
  %ab = and i1 %a, %b
  %quads = and i1 %ab, %c
  ; v4 BilinearPatch::Sample first warps the random pair with corner
  ; Jacobians (1,sqrt(2),sqrt(2),sqrt(3)), then divides its bilinear PDF
  ; by sqrt(1 + u^2 + v^2). Both the PLY and inline form use this rule.
  %e = call i1 @check_fp_area(ptr %ls, i64 0, float f0x3F4FFBCA, %struct.Vec2f %midpoint)
  %f = call i1 @check_fp_area(ptr %ls, i64 5, float f0x3F4FFBCA, %struct.Vec2f %midpoint)
  %center_ok = and i1 %e, %f
  ; The second random pair maps to (0.272603, 0.773094), not (1/4, 3/4).
  %off = call i1 @check_fp_area(ptr %ls, i64 5, float f0x3F49372D, %struct.Vec2f {float 0.25, float 0.75})
  %pdf_ok = and i1 %center_ok, %off
  ; Power uses the 3x3 midpoint estimate, not the area of two triangles.
  %ap = getelementptr %struct.PbrtLight, ptr %ls, i64 0, i32 6
  %estimate = load float, ptr %ap, align 4
  %est_ok = call i1 @approx_f(float %estimate, float f0x3FA32882, float f0x358637BD)
  %patches = and i1 %pdf_ok, %est_ok
  %sampler = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 22
  %q = call %struct.Vec3f @pbrt_vec3_make(float 9.0, float 2.0, float 3.0)
  br label %pmf_loop
pmf_loop:
  %i = phi i32 [ 0, %hits ], [ %next, %pmf_loop ]
  %all = phi i1 [ true, %hits ], [ %acc, %pmf_loop ]
  %x = uitofp i32 %i to float
  %mid = fadd float %x, 0.5
  %u = fmul float %mid, 0.015625
  %id = call i32 @pbrt_light_sampler_sample(ptr %sampler, %struct.Vec3f %q, %struct.Vec3f zeroinitializer, float %u, ptr %pmf)
  %prob = load float, ptr %pmf, align 4
  %prob2 = call float @pbrt_light_sampler_pmf(ptr %sampler, %struct.Vec3f %q, %struct.Vec3f zeroinitializer, i32 %id)
  %positive = fcmp ogt float %prob, 0.0
  %eq = call i1 @approx_f(float %prob, float %prob2, float f0x33D6BF95)
  %same = and i1 %positive, %eq
  %acc = and i1 %all, %same
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 64
  br i1 %more, label %pmf_loop, label %end
end:
  %r0 = phi i1 [ false, %entry ], [ %hit, %pmf_loop ]
  %r1 = phi i1 [ false, %entry ], [ %quads, %pmf_loop ]
  %r2 = phi i1 [ false, %entry ], [ %patches, %pmf_loop ]
  %r3 = phi i1 [ false, %entry ], [ %acc, %pmf_loop ]
  %i0 = zext i1 %r0 to i32
  %i1 = zext i1 %r1 to i32
  %i2 = zext i1 %r2 to i32
  %i3 = zext i1 %r3 to i32
  call void @lml_test_record(ptr @fp_ply, i32 %i0)
  call void @lml_test_record(ptr @fp_quad, i32 %i1)
  call void @lml_test_record(ptr @fp_patch, i32 %i2)
  call void @lml_test_record(ptr @fp_pmf, i32 %i3)
  call void @pbrt_scene_free(ptr %sc)
  %d0 = call i32 @lml_fs_remove(ptr @fp_ply_file)
  %d1 = call i32 @lml_fs_remove(ptr @fp_pbrt_file)
  ret void
}

@film_double = private unnamed_addr constant [32 x i8] c"parity/film_double_accumulators\00", align 1

; Both the camera and atomic splat sums must retain a contribution 2^-28
; as large as the first. A box of radius 1 has weight 1 and integral 4.
define internal void @test_film_double() nounwind {
entry:
  %film = alloca %struct.PbrtFilm, align 16
  %filter = alloca %struct.PbrtFilter, align 4
  %img = alloca %struct.PbrtImage, align 8
  store %struct.PbrtFilter { i32 0, float 1.0, float 1.0, float 0.0, float 0.0 }, ptr %filter, align 4
  %rc = call i32 @pbrt_film_init(ptr %film, i32 1, i32 1, i32 0, i32 0, i32 1, i32 1, float 1000.0, ptr %filter)
  %ok = icmp ne i32 %rc, 0
  br i1 %ok, label %allocate, label %end
allocate:
  call void @pbrt_film_alloc_splats(ptr %film)
  %pp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %sp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %pix = load ptr, ptr %pp, align 8
  %spl = load ptr, ptr %sp, align 8
  %have = icmp ne ptr %spl, null
  br i1 %have, label %add, label %end
add:
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  call void @pbrt_film_add_sample(ptr %film, i32 0, i32 0, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl, float 1.0)
  %y = getelementptr double, ptr %pix, i64 1
  %w = getelementptr double, ptr %pix, i64 3
  %first = load double, ptr %y, align 8
  call void @pbrt_film_add_sample(ptr %film, i32 0, i32 0, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl, float f0x31800000)
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl)
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> splat (float f0x31800000), %struct.SampledWavelengths %swl)
  %sy = getelementptr double, ptr %spl, i64 1
  %sum = load double, ptr %y, align 8
  %weight = load double, ptr %w, align 8
  %splat = load double, ptr %sy, align 8
  %factor = fadd double 1.0, f0x3E30000000000000
  %expected = fmul double %first, %factor
  %nonzero = fcmp ogt double %first, 0.0
  %c = fcmp oeq double %sum, %expected
  %d = fcmp oeq double %weight, %factor
  %e = fcmp oeq double %splat, %expected
  %cd = and i1 %c, %d
  %nz = and i1 %e, %nonzero
  %sums = and i1 %cd, %nz

  ; -1 + (1 + 2^-28) survives the integration scale, filter division
  ; and RGB addition only if the splat is not prematurely narrowed.
  store <4 x double> <double -1.0, double 0.0, double 0.0, double 1.0>, ptr %pix, align 8
  %bright = fmul double 8.0, %factor
  %sz = getelementptr double, ptr %spl, i64 2
  store double %bright, ptr %spl, align 8
  store double 0.0, ptr %sy, align 8
  store double 0.0, ptr %sz, align 8
  call void @pbrt_film_scale_splats(ptr %film, float 0.5)
  %converted = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  %valid = icmp ne i32 %converted, 0
  br i1 %valid, label %check, label %end
check:
  %red = call float @lml_img_get_channel(ptr %img, i32 0, i32 0, i32 0, i32 1)
  %positive = fcmp ogt float %red, 0.0
  %small = fcmp olt float %red, f0x32800000
  %residual = and i1 %positive, %small
  %pass = and i1 %sums, %residual
  call void @lml_img_free(ptr %img)
  br label %end
end:
  %result = phi i1 [ false, %entry ], [ false, %allocate ], [ false, %add ], [ %pass, %check ]
  call void @pbrt_film_free(ptr %film)
  %success = zext i1 %result to i32
  call void @lml_test_record(ptr @film_double, i32 %success)
  ret void
}

@film_storage = private unnamed_addr constant [26 x i8] c"parity/film_exr_precision\00", align 1
@film_file = private unnamed_addr constant [26 x i8] c"build/film-precision.pbrt\00", align 1
@film_exr = private unnamed_addr constant [25 x i8] c"build/film-precision.EXR\00", align 1
@film_pfm = private unnamed_addr constant [25 x i8] c"build/film-precision.pfm\00", align 1
@film_default = private unnamed_addr constant [71 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1\0AWorldBegin\0A\00", align 1
@film_half = private unnamed_addr constant [94 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1 \22bool savefp16\22 [true]\0AWorldBegin\0A\00", align 1
@film_float = private unnamed_addr constant [93 x i8] c"Film \22rgb\22 \22integer xresolution\22 1 \22integer yresolution\22 1 \22bool savefp16\22 false\0AWorldBegin\0A\00", align 1

; A CIE sample with a highlight beyond HALF, a negative channel and a
; fractional channel. Compare the decoded file with the unrounded image.
define internal i1 @check_film_storage(ptr %src, ptr %path, i32 %want_fmt) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %ref = alloca %struct.PbrtImage, align 8
  %file = alloca %struct.PbrtImage, align 8
  call void @pbrt_scene_init(ptr %sc)
  %len = call i32 @lml_str_len(ptr %src)
  %len64 = zext i32 %len to i64
  %written = call i32 @pbrt_write_entire_file(ptr @film_file, ptr %src, i64 %len64)
  %parsed = call i32 @pbrt_parse_scene_file(ptr @film_file, ptr %sc)
  %both = and i32 %written, %parsed
  %ok = icmp ne i32 %both, 0
  br i1 %ok, label %finalize, label %end
finalize:
  %fin = call i32 @pbrt_scene_finalize(ptr %sc)
  %ready = icmp ne i32 %fin, 0
  br i1 %ready, label %fill, label %end
fill:
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %pp = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %pix = load ptr, ptr %pp, align 8
  store <4 x double> <double 32768.0, double 2.5, double 3.5, double 1.0>, ptr %pix, align 8
  %saved = call i32 @pbrt_scene_write_film(ptr %sc, ptr %path, float 1.0)
  %good = icmp ne i32 %saved, 0
  br i1 %good, label %decode, label %end
decode:
  %read = call i32 @pbrt_image_read(ptr %path, ptr %file)
  %loaded = icmp ne i32 %read, 0
  br i1 %loaded, label %reference, label %end
reference:
  %converted = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %ref)
  %valid = icmp ne i32 %converted, 0
  br i1 %valid, label %check, label %free_file
check:
  %fmt_p = getelementptr %struct.PbrtImage, ptr %file, i64 0, i32 3
  %fmt = load i32, ptr %fmt_p, align 4
  %format_ok = icmp eq i32 %fmt, %want_fmt
  %half = icmp eq i32 %want_fmt, 1
  %red = call float @lml_img_get_channel(ptr %ref, i32 0, i32 0, i32 0, i32 1)
  %hdr = fcmp ogt float %red, 65504.0
  %base = and i1 %format_ok, %hdr
  br label %channel
channel:
  %c = phi i32 [ 0, %check ], [ %next, %channel ]
  %passed = phi i1 [ %base, %check ], [ %all, %channel ]
  %v = call float @lml_img_get_channel(ptr %ref, i32 0, i32 0, i32 %c, i32 1)
  %h = fptrunc float %v to half
  %rounded = fpext half %h to float
  %is_red = icmp eq i32 %c, 0
  %bounded = select i1 %is_red, float 65504.0, float %rounded
  %expected = select i1 %half, float %bounded, float %v
  %actual = call float @lml_img_get_channel(ptr %file, i32 0, i32 0, i32 %c, i32 1)
  %eq = fcmp oeq float %expected, %actual
  %all = and i1 %passed, %eq
  %next = add nuw nsw i32 %c, 1
  %more = icmp ult i32 %next, 3
  br i1 %more, label %channel, label %free_ref
free_ref:
  call void @lml_img_free(ptr %ref)
  br label %free_file
free_file:
  %result = phi i1 [ false, %reference ], [ %all, %free_ref ]
  call void @lml_img_free(ptr %file)
  br label %end
end:
  %pass = phi i1 [ false, %entry ], [ false, %finalize ], [ false, %fill ], [ false, %decode ], [ %result, %free_file ]
  call void @pbrt_scene_free(ptr %sc)
  %rm0 = call i32 @lml_fs_remove(ptr @film_file)
  %rm1 = call i32 @lml_fs_remove(ptr %path)
  ret i1 %pass
}

define internal void @test_film_storage() nounwind {
entry:
  %default = call i1 @check_film_storage(ptr @film_default, ptr @film_exr, i32 1)
  %half = call i1 @check_film_storage(ptr @film_half, ptr @film_exr, i32 1)
  %float = call i1 @check_film_storage(ptr @film_float, ptr @film_exr, i32 2)
  %pfm = call i1 @check_film_storage(ptr @film_default, ptr @film_pfm, i32 2)
  %a = and i1 %default, %half
  %b = and i1 %float, %pfm
  %ok = and i1 %a, %b
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @film_storage, i32 %pass)
  ret void
}

; The last invalid index takes us across the parallel threshold without
; changing any contribution. Vertex zero is shared by every valid face.
@displaced_xform = private unnamed_addr constant [28 x i8] c"parity/displaced_mesh_xform\00"
declare void @pbrt_displace_mesh_norm_xform(ptr, ptr)
declare void @pbrt_displace_mesh_apply_ctm(ptr, ptr)

; Normalize accumulated faces in object space before the inverse transpose.
; A mesh that skips displacement already has authored vertex normals.
define internal void @test_displaced_xform() nounwind {
entry:
  %mesh = alloca %struct.PbrtTriMesh, align 8
  %xf = alloca %struct.Transform, align 32
  %p = alloca %struct.Vec3f, align 16
  %n = alloca %struct.Vec3f, align 16
  %pp = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 2
  %np = getelementptr %struct.PbrtTriMesh, ptr %mesh, i64 0, i32 3
  store i32 1, ptr %mesh, align 4
  store ptr %p, ptr %pp, align 8
  store ptr %n, ptr %np, align 8
  store %struct.Vec3f zeroinitializer, ptr %p, align 4
  store %struct.Vec3f { float 0.0, float -1.0, float 7.0 }, ptr %n, align 4
  call void @pbrt_xform_scale(float 1.0, float 2.0, float 0.5, ptr %xf)
  call void @pbrt_displace_mesh_norm_xform(ptr %mesh, ptr %xf)
  %after = load %struct.Vec3f, ptr %n, align 4
  %y = extractvalue %struct.Vec3f %after, 1
  %z = extractvalue %struct.Vec3f %after, 2
  %len = call float @llvm.sqrt.f32(float 50.0)
  %ey = fdiv float -0.5, %len
  %ez = fdiv float 14.0, %len
  %yok = fcmp oeq float %y, %ey
  %zok = fcmp oeq float %z, %ez
  %ok = and i1 %yok, %zok
  store %struct.Vec3f { float 0.0, float -1.0, float 7.0 }, ptr %n, align 4
  call void @pbrt_displace_mesh_apply_ctm(ptr %mesh, ptr %xf)
  %raw = load %struct.Vec3f, ptr %n, align 4
  %ry = extractvalue %struct.Vec3f %raw, 1
  %rz = extractvalue %struct.Vec3f %raw, 2
  %ryok = fcmp oeq float %ry, -0.5
  %rzok = fcmp oeq float %rz, 14.0
  %rawok = and i1 %ryok, %rzok
  %both = and i1 %ok, %rawok
  %pass = zext i1 %both to i32
  call void @lml_test_record(ptr @displaced_xform, i32 %pass)
  ret void
}

@normal_reduction = private unnamed_addr constant [24 x i8] c"parity/normal_reduction\00"
@normal_vertices = private constant [4 x %struct.Vec3f] [
  %struct.Vec3f zeroinitializer,
  %struct.Vec3f { float 1.0, float 0.0, float 0.0 },
  %struct.Vec3f { float 0.0, float 1.0, float 1.0 },
  %struct.Vec3f { float 0.0, float 2.0, float -1.0 } ]
@normal_indices = internal global [32768 x [3 x i32]] zeroinitializer

declare void @pbrt_displacement_accum_normals(ptr, ptr, i32, ptr, i32)

define internal void @test_normal_reduction() nounwind {
entry:
  %seq = alloca [4 x %struct.Vec3f], align 16
  %par = alloca [4 x %struct.Vec3f], align 16
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %a = getelementptr [3 x i32], ptr @normal_indices, i64 %i
  %b = getelementptr i32, ptr %a, i64 1
  %c = getelementptr i32, ptr %a, i64 2
  %last = icmp eq i64 %i, 32767
  %first = select i1 %last, i32 -1, i32 0
  %bit = trunc i64 %i to i1
  %idx = select i1 %bit, i32 2, i32 3
  store i32 %first, ptr %a, align 4
  store i32 1, ptr %b, align 4
  store i32 %idx, ptr %c, align 4
  %next = add nuw i64 %i, 1
  br i1 %last, label %reduce, label %loop
reduce:
  call void @pbrt_displacement_accum_normals(ptr @normal_vertices, ptr %seq, i32 4, ptr @normal_indices, i32 32767)
  call void @pbrt_displacement_accum_normals(ptr @normal_vertices, ptr %par, i32 4, ptr @normal_indices, i32 32768)
  ; Compare the complete buffers even when Vec3f holds three doubles.
  %end = getelementptr [4 x %struct.Vec3f], ptr %seq, i64 1
  br label %check
check:
  %sx = phi ptr [ %seq, %reduce ], [ %sn, %check ]
  %py = phi ptr [ %par, %reduce ], [ %pn, %check ]
  %matched = phi i1 [ true, %reduce ], [ %all, %check ]
  %x = load i32, ptr %sx, align 4
  %y = load i32, ptr %py, align 4
  %eq = icmp eq i32 %x, %y
  %all = and i1 %matched, %eq
  %sn = getelementptr i32, ptr %sx, i64 1
  %pn = getelementptr i32, ptr %py, i64 1
  %more = icmp ne ptr %sn, %end
  br i1 %more, label %check, label %done
done:
  %zp = getelementptr %struct.Vec3f, ptr %seq, i32 0, i32 2
  %z = load float, ptr %zp, align 4
  %nz = fcmp one float %z, 0.0
  %ok = and i1 %all, %nz
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @normal_reduction, i32 %pass)
  ret void
}

@normal_axes = private unnamed_addr constant [29 x i8] c"parity/normal_reduction_axes\00"
@axis_vertices = private constant [4 x %struct.Vec3f] [
  %struct.Vec3f zeroinitializer,
  %struct.Vec3f { float 1.0, float 0.0, float 0.0 },
  %struct.Vec3f { float 0.0, float 1.0, float 0.0 },
  %struct.Vec3f { float 0.0, float 0.0, float 1.0 } ]

; Repeat one triangle normal to each axis and a degenerate face. Replace
; the last degenerate triangle with an extra +Z face at the scratch cutoff.
define internal void @test_normal_axes() nounwind {
entry:
  %sums = alloca [4 x %struct.Vec3f], align 16
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %next, %loop ]
  %group = getelementptr [12 x i32], ptr @normal_indices, i64 %i
  store [12 x i32] [i32 0, i32 2, i32 3, i32 0, i32 3, i32 1, i32 0, i32 1, i32 2, i32 0, i32 0, i32 0], ptr %group, align 4
  %next = add i64 %i, 1
  %more = icmp ult i64 %next, 8192
  br i1 %more, label %loop, label %reduce
reduce:
  %last = getelementptr [3 x i32], ptr @normal_indices, i64 32767
  store [3 x i32] [i32 0, i32 1, i32 2], ptr %last, align 4
  call void @lml_parallel_init(i32 2)
  call void @pbrt_displacement_accum_normals(ptr @axis_vertices, ptr %sums, i32 4, ptr @normal_indices, i32 32767)
  %a = load <12 x float>, ptr %sums, align 16
  call void @pbrt_displacement_accum_normals(ptr @axis_vertices, ptr %sums, i32 4, ptr @normal_indices, i32 32768)
  %b = load <12 x float>, ptr %sums, align 16
  call void @lml_parallel_cleanup()
  %before = fcmp oeq <12 x float> %a, <
    float 8192.0, float 8192.0, float 8192.0,
    float 0.0, float 8192.0, float 8192.0,
    float 8192.0, float 0.0, float 8192.0,
    float 8192.0, float 8192.0, float 0.0>
  %after = fcmp oeq <12 x float> %b, <
    float 8192.0, float 8192.0, float 8193.0,
    float 0.0, float 8192.0, float 8193.0,
    float 8192.0, float 0.0, float 8193.0,
    float 8192.0, float 8192.0, float 0.0>
  %both = and <12 x i1> %before, %after
  %mask = bitcast <12 x i1> %both to i12
  %all = icmp eq i12 %mask, -1
  %pass = zext i1 %all to i32
  call void @lml_test_record(ptr @normal_axes, i32 %pass)
  ret void
}

declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare i32 @pbrt_shape_sample_emitter(ptr, %struct.Vec2f, ptr, ptr, ptr, ptr)
declare float @pbrt_sphere_cone(ptr, %struct.Vec3f, %struct.Vec2f, ptr, ptr, ptr, ptr)

; Reference both Sample and PDF: the two FP32 formulas can differ by
; one ULP for a small sphere. Preserve its nonzero solid angle.
define internal i1 @check_sphere_cone(ptr %shape, float %distance, float %px, float %forward, float %reverse) nounwind {
entry:
  %p = alloca %struct.Vec3f, align 4
  %n = alloca %struct.Vec3f, align 4
  %uv = alloca %struct.Vec2f, align 4
  %err = alloca %struct.Vec3f, align 4
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %t = insertvalue %struct.Vec3f zeroinitializer, float %distance, 2
  call void @pbrt_xform_translate(%struct.Vec3f %t, ptr %xf)
  %sample = call float @pbrt_sphere_cone(ptr %shape, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.625, float 0.5 }, ptr %p, ptr %n, ptr %uv, ptr %err)
  %query = call float @pbrt_sphere_cone(ptr %shape, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, ptr null, ptr null, ptr null, ptr null)
  %inside = call float @pbrt_sphere_cone(ptr %shape, %struct.Vec3f %t, %struct.Vec2f zeroinitializer, ptr null, ptr null, ptr null, ptr null)
  %x = load float, ptr %p, align 4
  %p_ok = call i1 @approx_f(float %x, float %px, float f0x360637BD)
  %f_ok = fcmp oeq float %sample, %forward
  %r_ok = fcmp oeq float %query, %reverse
  %i_ok = fcmp oeq float %inside, 0.0
  %a = and i1 %p_ok, %i_ok
  %b = and i1 %f_ok, %r_ok
  %ok = and i1 %a, %b
  ret i1 %ok
}

@cone_uv_test = private unnamed_addr constant [22 x i8] c"parity/sphere_cone_uv\00"

declare void @pbrt_xform_rotate_deg(float, %struct.Vec3f, ptr)
declare void @pbrt_xform_mul(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare float @pbrt_safe_acosf(float)

; Sphere::Sample evaluates UV on the unrounded point with the forward
; objectFromRender transform. A shuffled reduction changes v after rotation.
define internal void @test_sphere_cone_uv() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %translation = alloca %struct.Transform, align 16
  %rotation = alloca %struct.Transform, align 16
  %p = alloca %struct.Vec3f, align 4
  %n = alloca %struct.Vec3f, align 4
  %uv = alloca %struct.Vec2f, align 4
  %err = alloca %struct.Vec3f, align 4
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  %center = insertvalue %struct.Vec3f zeroinitializer, float 4.0, 2
  call void @pbrt_xform_translate(%struct.Vec3f %center, ptr %translation)
  call void @pbrt_xform_rotate_deg(float 60.0, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, ptr %rotation)
  call void @pbrt_xform_mul(ptr %translation, ptr %rotation, ptr %xf)
  %r = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %zmin = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %zmax = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %pm = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %t0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  store float 1.0, ptr %r, align 4
  store float -1.0, ptr %zmin, align 4
  store float 1.0, ptr %zmax, align 4
  store float f0x40C90FDB, ptr %pm, align 4
  store float f0x40490FDB, ptr %t0, align 4
  %pdf = call float @pbrt_sphere_cone(ptr %shape, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.625, float 0.15625 }, ptr %p, ptr %n, ptr %uv, ptr %err)
  %normal = load %struct.Vec3f, ptr %n, align 4
  %point = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %center, %struct.Vec3f %normal)
  %inv = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  %obj = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %inv, %struct.Vec3f %point)
  %z = extractvalue %struct.Vec3f %obj, 2
  %theta = call float @pbrt_safe_acosf(float %z)
  %theta0 = load float, ptr %t0, align 4
  %offset = fsub float %theta, %theta0
  %span = fneg float %theta0
  %expected = fdiv float %offset, %span
  %st = load %struct.Vec2f, ptr %uv, align 4
  %v = extractvalue %struct.Vec2f %st, 1
  %uv_ok = fcmp oeq float %v, %expected
  %valid = fcmp ogt float %pdf, 0.0
  %ok = and i1 %valid, %uv_ok
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @cone_uv_test, i32 %pass)
  ret void
}

@emit_test = private unnamed_addr constant [24 x i8] c"parity/quadric_emission\00"

; v4 Shape::Sample({.625,.5}), translated by (0,0,4), phiMax 90 degrees.
; The sphere samples z = 3/8 and the annular sector samples r^2 = 23/32.
define internal void @test_quadric_emission() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %p = alloca %struct.Vec3f, align 4
  %n = alloca %struct.Vec3f, align 4
  %err = alloca %struct.Vec3f, align 4
  %uv = alloca %struct.Vec2f, align 4
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_translate(%struct.Vec3f { float 0.0, float 0.0, float 4.0 }, ptr %xf)
  %r = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %a = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %b = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %pm = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %t0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  store float 1.0, ptr %r, align 4
  store float f0x3FC90FDB, ptr %pm, align 4
  store float f0x3FC90FDB, ptr %t0, align 4
  store i32 0, ptr %shape, align 4
  store float 0.0, ptr %a, align 4
  store float 1.0, ptr %b, align 4
  %sample0 = call i32 @pbrt_shape_sample_emitter(ptr %shape, %struct.Vec2f { float 0.625, float 0.5 }, ptr %p, ptr %n, ptr %uv, ptr %err)
  %e0 = load %struct.Vec3f, ptr %err, align 4
  %ez0 = extractvalue %struct.Vec3f %e0, 2
  %ez0ok = fcmp oeq float %ez0, f0x35C00000
  %pt0 = load %struct.Vec3f, ptr %p, align 4
  %st0 = load %struct.Vec2f, ptr %uv, align 4
  %x0 = extractvalue %struct.Vec3f %pt0, 0
  %x0ok = call i1 @approx_f(float %x0, float f0x3F27CF36, float f0x360637BD)
  %x0all = and i1 true, %x0ok
  %z0 = extractvalue %struct.Vec3f %pt0, 2
  %z0ok = call i1 @approx_f(float %z0, float f0x408C0000, float f0x360637BD)
  %z0all = and i1 %x0all, %z0ok
  %u0 = extractvalue %struct.Vec2f %st0, 0
  %u0ok = call i1 @approx_f(float %u0, float f0x3F000000, float f0x360637BD)
  %u0all = and i1 %z0all, %u0ok
  %v0 = extractvalue %struct.Vec2f %st0, 1
  %v0ok = call i1 @approx_f(float %v0, float f0x3E7A9676, float f0x360637BD)
  %v0all = and i1 %u0all, %v0ok
  store i32 1, ptr %shape, align 4
  store float 0.0, ptr %a, align 4
  store float 0.5, ptr %b, align 4
  %sample1 = call i32 @pbrt_shape_sample_emitter(ptr %shape, %struct.Vec2f { float 0.625, float 0.5 }, ptr %p, ptr %n, ptr %uv, ptr %err)
  %e1 = load %struct.Vec3f, ptr %err, align 4
  %ez1 = extractvalue %struct.Vec3f %e1, 2
  %ez1ok = fcmp oeq float %ez1, f0x35A00000
  %pt1 = load %struct.Vec3f, ptr %p, align 4
  %st1 = load %struct.Vec2f, ptr %uv, align 4
  %x1 = extractvalue %struct.Vec3f %pt1, 0
  %x1ok = call i1 @approx_f(float %x1, float f0x3F197774, float f0x360637BD)
  %x1all = and i1 %v0all, %x1ok
  %z1 = extractvalue %struct.Vec3f %pt1, 2
  %z1ok = call i1 @approx_f(float %z1, float f0x40800000, float f0x360637BD)
  %z1all = and i1 %x1all, %z1ok
  %u1 = extractvalue %struct.Vec2f %st1, 0
  %u1ok = call i1 @approx_f(float %u1, float f0x3F000000, float f0x360637BD)
  %u1all = and i1 %z1all, %u1ok
  %v1 = extractvalue %struct.Vec2f %st1, 1
  %v1ok = call i1 @approx_f(float %v1, float f0x3E9BDC9C, float f0x360637BD)
  %v1all = and i1 %u1all, %v1ok
  store i32 2, ptr %shape, align 4
  store float -1.0, ptr %a, align 4
  store float 1.0, ptr %b, align 4
  %sample2 = call i32 @pbrt_shape_sample_emitter(ptr %shape, %struct.Vec2f { float 0.625, float 0.5 }, ptr %p, ptr %n, ptr %uv, ptr %err)
  %e2 = load %struct.Vec3f, ptr %err, align 4
  %ez2 = extractvalue %struct.Vec3f %e2, 2
  %ez2ok = fcmp oeq float %ez2, f0x35C00000
  %pt2 = load %struct.Vec3f, ptr %p, align 4
  %st2 = load %struct.Vec2f, ptr %uv, align 4
  %x2 = extractvalue %struct.Vec3f %pt2, 0
  %x2ok = call i1 @approx_f(float %x2, float f0x3F3504F3, float f0x360637BD)
  %x2all = and i1 %v1all, %x2ok
  %z2 = extractvalue %struct.Vec3f %pt2, 2
  %z2ok = call i1 @approx_f(float %z2, float f0x40880000, float f0x360637BD)
  %z2all = and i1 %x2all, %z2ok
  %u2 = extractvalue %struct.Vec2f %st2, 0
  %u2ok = call i1 @approx_f(float %u2, float f0x3F000000, float f0x360637BD)
  %u2all = and i1 %z2all, %u2ok
  %v2 = extractvalue %struct.Vec2f %st2, 1
  %v2ok = call i1 @approx_f(float %v2, float f0x3F200000, float f0x360637BD)
  %v2all = and i1 %u2all, %v2ok
  ; A ray through a narrow missing sector cannot be classified as a full disk.
  store i32 1, ptr %shape, align 4
  store float 0.0, ptr %a, align 4
  store float 0.0, ptr %b, align 4
  store float f0x40C90FD2, ptr %pm, align 4
  %hit = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float 0.5, float f0xB58637BD, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 8.0)
  %miss = icmp eq i32 %hit, 0
  %e01 = and i1 %ez0ok, %ez1ok
  %e012 = and i1 %e01, %ez2ok
  %area_ok = and i1 %v2all, %e012
  %ok_cut = and i1 %area_ok, %miss
  ; The uncut sphere retains the exact near and distant cone proposals.
  store i32 0, ptr %shape, align 4
  store float -1.0, ptr %a, align 4
  store float 1.0, ptr %b, align 4
  store float f0x40C90FDB, ptr %pm, align 4
  store float f0x40490FDB, ptr %t0, align 4
  %near = call i1 @check_sphere_cone(ptr %shape, float 4.0, float f0x3F280C3A, float f0x40A06322, float f0x40A06322)
  %far = call i1 @check_sphere_cone(ptr %shape, float 100000.0, float f0x3F4A6270, float f0x4F3DBA3C, float f0x4F3DBA3B)
  %cone_ok = and i1 %near, %far
  %ok = and i1 %ok_cut, %cone_ok
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @emit_test, i32 %pass)
  ret void
}

declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_shape_area(ptr) nounwind memory(read)
declare i32 @pbrt_shape_sample_emitter_pdf(ptr, %struct.Vec2f, ptr, ptr, ptr, ptr, ptr)
declare float @pbrt_shape_emitter_pdf(ptr, %struct.Vec2f, float) nounwind memory(read)
declare %struct.LightLiSample @pbrt_bdpt_sample_li_uv(ptr, ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, float, <4 x float>, ptr, ptr, ptr)
declare float @pbrt_path_area_pdf(ptr, ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f)

define internal i1 @near3(%struct.Vec3f %a, %struct.Vec3f %b) nounwind {
entry:
  %d = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %a, %struct.Vec3f %b)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %d)
  %close = fcmp olt float %d2, f0x2EDBE6FF
  ret i1 %close
}

define internal i1 @near2(%struct.Vec2f %a, %struct.Vec2f %b) nounwind {
entry:
  %ax = extractvalue %struct.Vec2f %a, 0
  %ay = extractvalue %struct.Vec2f %a, 1
  %bx = extractvalue %struct.Vec2f %b, 0
  %by = extractvalue %struct.Vec2f %b, 1
  %x = call i1 @approx_f(float %ax, float %bx, float f0x36A7C5AC)
  %y = call i1 @approx_f(float %ay, float %by, float f0x36A7C5AC)
  %close = and i1 %x, %y
  ret i1 %close
}

define internal void @prepare_quadric(ptr %shape, ptr %light, i32 %kind, float %radius, float %low, float %high, float %phi, float %theta) nounwind {
entry:
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  store i32 %kind, ptr %shape, align 4
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_identity(ptr %xf)
  %p2 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  store float %radius, ptr %p2, align 4
  %p3 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  store float %low, ptr %p3, align 4
  %p4 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  store float %high, ptr %p4, align 4
  %p5 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  store float %phi, ptr %p5, align 4
  %p6 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  store float %theta, ptr %p6, align 4
  %area = call float @pbrt_shape_area(ptr %shape)
  store %struct.PbrtLight zeroinitializer, ptr %light, align 16
  store i32 3, ptr %light, align 4
  %rgb = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 2
  %scale = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 3
  %size = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 6
  %flags = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  %surface = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 13
  store %struct.Vec3f { float 1.0, float 1.0, float 1.0 }, ptr %rgb, align 4
  store float 1.0, ptr %scale, align 4
  store float %area, ptr %size, align 4
  store i32 1, ptr %flags, align 4
  store ptr %shape, ptr %surface, align 8
  ret void
}

; At the centers of the two remapped hemispheres d = +/-n, pdf = 1/(2 pi).
define internal i1 @quadric_emitted(ptr %light, %struct.Vec2f %u, %struct.Vec3f %point, %struct.Vec3f %normal, %struct.Vec2f %uv, float %density) nounwind {
entry:
  %le = alloca %struct.LightLeSample, align 16
  %pp = alloca float, align 4
  %pd = alloca float, align 4
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %normal)
  br label %sample
sample:
  %front = phi i1 [ true, %entry ], [ false, %next ]
  %dref = select i1 %front, %struct.Vec3f %normal, %struct.Vec3f %neg
  %v = select i1 %front, %struct.Vec2f { float 0.25, float 0.5 }, %struct.Vec2f { float 0.75, float 0.5 }
  %rc = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f %u, %struct.Vec2f %v, float 0.5, <4 x float> %lam, ptr %le)
  %valid = icmp ne i32 %rc, 0
  br i1 %valid, label %check, label %fail
check:
  %s = load %struct.LightLeSample, ptr %le, align 16
  %p = extractvalue %struct.LightLeSample %s, 1
  %d = extractvalue %struct.LightLeSample %s, 2
  %n = extractvalue %struct.LightLeSample %s, 3
  %pos = extractvalue %struct.LightLeSample %s, 4
  %dir = extractvalue %struct.LightLeSample %s, 5
  %st = extractvalue %struct.LightLeSample %s, 9
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %d, i32 1, ptr %pp, ptr %pd, %struct.Vec2f %st)
  %qp = load float, ptr %pp, align 4
  %qd = load float, ptr %pd, align 4
  %a = call i1 @near3(%struct.Vec3f %p, %struct.Vec3f %point)
  %b = call i1 @near3(%struct.Vec3f %n, %struct.Vec3f %normal)
  %c = call i1 @near3(%struct.Vec3f %d, %struct.Vec3f %dref)
  %e = call i1 @near2(%struct.Vec2f %st, %struct.Vec2f %uv)
  %f = call i1 @approx_f(float %pos, float %density, float f0x358637BD)
  %g = call i1 @approx_f(float %dir, float f0x3E22F983, float f0x358637BD)
  %h = fcmp oeq float %pos, %qp
  %i = call i1 @approx_f(float %dir, float %qd, float f0x358637BD)
  %ok1 = and i1 %a, %b
  %ok2 = and i1 %ok1, %c
  %ok3 = and i1 %ok2, %e
  %ok4 = and i1 %ok3, %f
  %ok5 = and i1 %ok4, %g
  %ok6 = and i1 %ok5, %h
  %ok7 = and i1 %ok6, %i
  br i1 %ok7, label %next, label %fail
next:
  br i1 %front, label %sample, label %pass
pass:
  ret i1 true
fail:
  ret i1 false
}

define internal i1 @quadric_incident(ptr %light, %struct.Vec3f %ref, %struct.Vec2f %u, %struct.Vec3f %point, %struct.Vec3f %normal, %struct.Vec2f %uv, float %density) nounwind {
entry:
  %np = alloca %struct.Vec3f, align 4
  %err = alloca %struct.Vec3f, align 4
  %stp = alloca %struct.Vec2f, align 4
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %s = call %struct.LightLiSample @pbrt_bdpt_sample_li_uv(ptr %light, ptr null, %struct.Vec3f %ref, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, float 0.5, <4 x float> %lam, ptr %np, ptr %err, ptr %stp)
  %rc = extractvalue %struct.LightLiSample %s, 5
  %valid = icmp ne i32 %rc, 0
  br i1 %valid, label %check, label %fail
fail:
  ret i1 false
check:
  %wi = extractvalue %struct.LightLiSample %s, 1
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %p = extractvalue %struct.LightLiSample %s, 3
  %n = load %struct.Vec3f, ptr %np, align 4
  %st = load %struct.Vec2f, ptr %stp, align 4
  %delta = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %point, %struct.Vec3f %ref)
  %expected = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %delta)
  %reverse = call float @pbrt_path_area_pdf(ptr %light, ptr null, i32 0, %struct.Vec3f %ref, %struct.Vec3f zeroinitializer, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %wi, %struct.Vec2f %st)
  %a = call i1 @near3(%struct.Vec3f %p, %struct.Vec3f %point)
  %b = call i1 @near3(%struct.Vec3f %n, %struct.Vec3f %normal)
  %c = call i1 @near3(%struct.Vec3f %wi, %struct.Vec3f %expected)
  %d = call i1 @near2(%struct.Vec2f %st, %struct.Vec2f %uv)
  %e = call i1 @approx_f(float %pdf, float %density, float f0x36A7C5AC)
  %f = call i1 @approx_f(float %pdf, float %reverse, float f0x3649539C)
  %ok1 = and i1 %a, %b
  %ok2 = and i1 %ok1, %c
  %ok3 = and i1 %ok2, %d
  %ok4 = and i1 %ok3, %e
  %ok5 = and i1 %ok4, %f
  ret i1 %ok5
}

define internal i1 @quadric_rejected(ptr %light, %struct.Vec3f %ref, %struct.Vec2f %u) nounwind {
entry:
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %s = call %struct.LightLiSample @pbrt_light_sample_li(ptr %light, ptr null, %struct.Vec3f %ref, %struct.Vec3f zeroinitializer, %struct.Vec2f %u, float 0.5, <4 x float> %lam, i32 0)
  %rc = extractvalue %struct.LightLiSample %s, 5
  %pdf = extractvalue %struct.LightLiSample %s, 2
  %invalid = icmp eq i32 %rc, 0
  %zero = fcmp oeq float %pdf, 0.0
  %rejected = and i1 %invalid, %zero
  ret i1 %rejected
}

define internal i1 @annular_sector() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %light = alloca %struct.PbrtLight, align 16
  call void @prepare_quadric(ptr %shape, ptr %light, i32 1, float 2.0, float 0.0, float 1.0, float f0x40490FDB, float 0.0)
  ; r^2 = 5/2, phi = pi/4, distance^2 = 13/2.
  %sector = call i1 @quadric_emitted(ptr %light, %struct.Vec2f { float 0.5, float 0.25 }, %struct.Vec3f { float f0x3F8F1BBD, float f0x3F8F1BBD, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.25, float f0x3ED674F9 }, float f0x3E594CAF)
  %direct = call i1 @quadric_incident(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, %struct.Vec2f { float 0.5, float 0.25 }, %struct.Vec3f { float f0x3F8F1BBD, float f0x3F8F1BBD, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.25, float f0x3ED674F9 }, float f0x3FE110C3)
  %hole.pdf = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, i32 0, %struct.Vec2f { float 0.25, float f0x3ED674F9 })
  %hole = fcmp oeq float %hole.pdf, 0.0
  %cut.pdf = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float 2.0 }, %struct.Vec3f { float 0.0, float -1.5, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float f0xBF19999A, float f0xBF4CCCCD }, i32 0, %struct.Vec2f { float 0.25, float f0x3ED674F9 })
  %cut = fcmp oeq float %cut.pdf, 0.0
  call void @prepare_quadric(ptr %shape, ptr %light, i32 1, float 2.0, float 0.0, float 1.0, float f0x40C90FDB, float 0.0)
  %ring = call i1 @quadric_emitted(ptr %light, %struct.Vec2f { float 0.5, float 0.25 }, %struct.Vec3f { float 0.0, float f0x3FCA62C2, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.25, float f0x3ED674F9 }, float f0x3DD94CAF)
  call void @prepare_quadric(ptr %shape, ptr %light, i32 1, float 2.0, float 0.0, float 0.0, float f0x40C90FDB, float 0.0)
  %full = call i1 @quadric_emitted(ptr %light, %struct.Vec2f { float 0.625, float 0.5 }, %struct.Vec3f { float 0.5, float 0.0, float 0.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.0, float 0.75 }, float f0x3DA2F983)
  call void @prepare_quadric(ptr %shape, ptr %light, i32 1, float 2.0, float 0.0, float 0.0, float f0x40490FDB, float 0.0)
  %center = call i1 @quadric_emitted(ptr %light, %struct.Vec2f { float 0.0, float 0.875 }, %struct.Vec3f zeroinitializer, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.0, float 1.0 }, float f0x3E22F983)
  %ok1 = and i1 %sector, %direct
  %ok2 = and i1 %ok1, %hole
  %ok3 = and i1 %ok2, %cut
  %ok4 = and i1 %ok3, %ring
  %ok5 = and i1 %ok4, %full
  %ok6 = and i1 %ok5, %center
  ret i1 %ok6
}

define internal i1 @clipped_sphere_inside() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %light = alloca %struct.PbrtLight, align 16
  call void @prepare_quadric(ptr %shape, ptr %light, i32 0, float 1.0, float 0.0, float 1.0, float f0x3FC90FDB, float f0x3FC90FDB)
  %emission = call i1 @quadric_emitted(ptr %light, %struct.Vec2f { float 0.5, float 0.5 }, %struct.Vec3f { float f0x3F1CC471, float f0x3F1CC471, float 0.5 }, %struct.Vec3f { float f0x3F1CC471, float f0x3F1CC471, float 0.5 }, %struct.Vec2f { float 0.5, float f0x3EAAAAAB }, float f0x3F22F983)
  %pole = call i1 @quadric_emitted(ptr %light, %struct.Vec2f { float 0.0, float 0.875 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec2f { float 0.0, float 1.0 }, float f0x3F22F983)
  %center = call i1 @quadric_incident(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.5, float 0.5 }, %struct.Vec3f { float f0x3F1CC471, float f0x3F1CC471, float 0.5 }, %struct.Vec3f { float f0x3F1CC471, float f0x3F1CC471, float 0.5 }, %struct.Vec2f { float 0.5, float f0x3EAAAAAB }, float f0x3F22F983)
  %boundary = call i1 @quadric_incident(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -1.0 }, %struct.Vec2f { float 0.5, float 0.5 }, %struct.Vec3f { float f0x3F1CC471, float f0x3F1CC471, float 0.5 }, %struct.Vec3f { float f0x3F1CC471, float f0x3F1CC471, float 0.5 }, %struct.Vec2f { float 0.5, float f0x3EAAAAAB }, float f0x400D23E4)
  %missing.pdf = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec3f { float f0xBF1CC471, float f0xBF1CC471, float -0.5 }, %struct.Vec3f { float f0xBF1CC471, float f0xBF1CC471, float -0.5 }, %struct.Vec3f { float f0xBF1CC471, float f0xBF1CC471, float -0.5 }, i32 0, %struct.Vec2f { float 0.5, float f0x3EAAAAAB })
  %missing = fcmp oeq float %missing.pdf, 0.0
  %flags = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  store i32 0, ptr %flags, align 4
  %back = call i1 @quadric_rejected(ptr %light, %struct.Vec3f zeroinitializer, %struct.Vec2f { float 0.5, float 0.5 })
  call void @prepare_quadric(ptr %shape, ptr %light, i32 0, float 1.0, float -1.0, float 1.0, float f0x40C90FDB, float f0x40490FDB)
  %full = call i1 @quadric_emitted(ptr %light, %struct.Vec2f { float 0.625, float 0.5 }, %struct.Vec3f { float f0xBF77DEF6, float 0.0, float -0.25 }, %struct.Vec3f { float f0xBF77DEF6, float 0.0, float -0.25 }, %struct.Vec2f { float 0.5, float f0x3ED6D1CC }, float f0x3DA2F983)
  %ok1 = and i1 %emission, %pole
  %ok2 = and i1 %ok1, %center
  %ok3 = and i1 %ok2, %boundary
  %ok4 = and i1 %ok3, %missing
  %ok5 = and i1 %ok4, %back
  %ok6 = and i1 %ok5, %full
  ret i1 %ok6
}

define internal i1 @clipped_sphere_outside() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %light = alloca %struct.PbrtLight, align 16
  call void @prepare_quadric(ptr %shape, ptr %light, i32 0, float 1.0, float 0.0, float 1.0, float f0x3FC90FDB, float f0x3FC90FDB)
  ; Both roots have phi = pi/4. Removing the lower hemisphere exposes
  ; the farther one without changing the full-cone proposal density.
  %second = call i1 @quadric_incident(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec2f { float 0.25, float 0.625 }, %struct.Vec3f { float f0x3F01AC4B, float f0x3F01AC4B, float f0x3F329F3B }, %struct.Vec3f { float f0x3F01AC4B, float f0x3F01AC4B, float f0x3F329F3B }, %struct.Vec2f { float 0.5, float f0x3EFBB61C }, float f0x3F980EB4)
  %miss = call i1 @quadric_rejected(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec2f { float 0.25, float 0.125 })
  %cut.pdf = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec3f { float f0x3F01AC4B, float f0x3F01AC4B, float f0x3F329F3B }, %struct.Vec3f { float f0x3F01AC4B, float f0x3F01AC4B, float f0x3F329F3B }, %struct.Vec3f { float f0xBE4CCCCD, float 0.0, float f0x3F7AD3E7 }, i32 0, %struct.Vec2f { float 0.5, float f0x3EFBB61C })
  %cut = fcmp oeq float %cut.pdf, 0.0
  %beyond.pdf = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec3f { float f0x3F01AC4B, float f0x3F01AC4B, float f0x3F329F3B }, %struct.Vec3f { float f0x3F01AC4B, float f0x3F01AC4B, float f0x3F329F3B }, %struct.Vec3f { float 0.0, float f0x3F19999A, float f0x3F4CCCCD }, i32 0, %struct.Vec2f { float 0.5, float f0x3EFBB61C })
  %beyond = fcmp oeq float %beyond.pdf, 0.0
  %flags = getelementptr %struct.PbrtLight, ptr %light, i64 0, i32 9
  store i32 0, ptr %flags, align 4
  %back = call i1 @quadric_rejected(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec2f { float 0.25, float 0.625 })
  call void @prepare_quadric(ptr %shape, ptr %light, i32 0, float 1.0, float -1.0, float 1.0, float f0x3FC90FDB, float f0x40490FDB)
  %first = call i1 @quadric_incident(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec2f { float 0.25, float 0.625 }, %struct.Vec3f { float f0x3E47BA6B, float f0x3E47BA6B, float f0xBF761178 }, %struct.Vec3f { float f0x3E47BA6B, float f0x3E47BA6B, float f0xBF761178 }, %struct.Vec2f { float 0.5, float f0x3DB62E40 }, float f0x3F980EB4)
  ; A translated cap clipped only in z must still find the farther
  ; intersection. Reversing orientation makes that side visible.
  call void @prepare_quadric(ptr %shape, ptr %light, i32 0, float 1.0, float 0.0, float 1.0, float f0x40C90FDB, float f0x3FC90FDB)
  %flip = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 11
  store i32 1, ptr %flip, align 4
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_translate(%struct.Vec3f { float 1.0, float -2.0, float 4.0 }, ptr %xf)
  store i32 0, ptr %flags, align 4
  %moved = call i1 @quadric_incident(ptr %light, %struct.Vec3f { float 1.0, float -2.0, float 2.0 }, %struct.Vec2f { float 0.25, float 0.625 }, %struct.Vec3f { float f0x3FC0D625, float f0xBFBF29DB, float f0x409653E7 }, %struct.Vec3f { float f0xBF01AC4B, float f0xBF01AC4B, float f0xBF329F3B }, %struct.Vec2f { float 0.125, float f0x3EFBB61C }, float f0x3F980EB4)
  %ok1 = and i1 %second, %miss
  %ok2 = and i1 %ok1, %cut
  %ok3 = and i1 %ok2, %beyond
  %ok4 = and i1 %ok3, %back
  %ok5 = and i1 %ok4, %first
  %ok6 = and i1 %ok5, %moved
  ret i1 %ok6
}

define internal i1 @check_empty_quadric(ptr %shape, ptr %light) nounwind {
entry:
  %le = alloca %struct.LightLeSample, align 16
  %pp = alloca float, align 4
  %pd = alloca float, align 4
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.25)
  %lam = extractvalue %struct.SampledWavelengths %sw, 0
  %p = alloca %struct.Vec3f, align 4
  %normal = alloca %struct.Vec3f, align 4
  %error = alloca %struct.Vec3f, align 4
  %uv = alloca %struct.Vec2f, align 4
  store float 0.25, ptr %pp, align 4
  %face = call i32 @pbrt_shape_sample_emitter_pdf(ptr %shape, %struct.Vec2f { float 0.25, float 0.625 }, ptr %p, ptr %normal, ptr %uv, ptr %error, ptr %pp)
  %bad = icmp slt i32 %face, 0
  %density = load float, ptr %pp, align 4
  %invalid = fcmp oeq float %density, 0.0
  %rc = call i32 @pbrt_light_sample_le(ptr %light, ptr null, %struct.Vec2f { float 0.25, float 0.625 }, %struct.Vec2f { float 0.25, float 0.625 }, float 0.5, <4 x float> %lam, ptr %le)
  store float 0.25, ptr %pp, align 4
  store float 0.25, ptr %pd, align 4
  call void @pbrt_light_pdf_le(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, i32 1, ptr %pp, ptr %pd, %struct.Vec2f { float 0.25, float 0.625 })
  %pos = load float, ptr %pp, align 4
  %dir = load float, ptr %pd, align 4
  %area = call float @pbrt_shape_area(ptr %shape)
  %pdf = call float @pbrt_shape_emitter_pdf(ptr %shape, %struct.Vec2f { float 0.25, float 0.625 }, float 0.0)
  %a = fcmp oeq float %area, 0.0
  %b = fcmp oeq float %pdf, 0.0
  %c = icmp eq i32 %rc, 0
  %d = fcmp oeq float %pos, 0.0
  %e = fcmp oeq float %dir, 0.0
  %reject = call i1 @quadric_rejected(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec2f { float 0.25, float 0.625 })
  %zero.pdf = call float @pbrt_light_pdf_li(ptr %light, %struct.Vec3f { float 0.0, float 0.0, float -2.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, i32 0, %struct.Vec2f { float 0.25, float 0.625 })
  %zero = fcmp oeq float %zero.pdf, 0.0
  %ok1 = and i1 %bad, %invalid
  %ok2 = and i1 %ok1, %a
  %ok3 = and i1 %ok2, %b
  %ok4 = and i1 %ok3, %c
  %ok5 = and i1 %ok4, %d
  %ok6 = and i1 %ok5, %e
  %ok7 = and i1 %ok6, %reject
  %ok8 = and i1 %ok7, %zero
  ret i1 %ok8
}

define internal i1 @empty_quadric() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %light = alloca %struct.PbrtLight, align 16
  call void @prepare_quadric(ptr %shape, ptr %light, i32 0, float 1.0, float 1.0, float 1.0, float f0x3FC90FDB, float 0.0)
  %flat = call i1 @check_empty_quadric(ptr %shape, ptr %light)
  call void @prepare_quadric(ptr %shape, ptr %light, i32 0, float 1.0, float 0.0, float 1.0, float 0.0, float f0x3FC90FDB)
  %meridian = call i1 @check_empty_quadric(ptr %shape, ptr %light)
  call void @prepare_quadric(ptr %shape, ptr %light, i32 1, float 1.0, float 0.0, float 1.0, float f0x40490FDB, float 0.0)
  %equal = call i1 @check_empty_quadric(ptr %shape, ptr %light)
  %ok1 = and i1 %flat, %meridian
  %ok2 = and i1 %ok1, %equal
  ret i1 %ok2
}

@label_annular_sector = private unnamed_addr constant [22 x i8] c"parity/annular_sector\00"
@label_clipped_sphere_inside = private unnamed_addr constant [29 x i8] c"parity/clipped_sphere_inside\00"
@label_clipped_sphere_outside = private unnamed_addr constant [30 x i8] c"parity/clipped_sphere_outside\00"
@label_empty_quadric = private unnamed_addr constant [21 x i8] c"parity/empty_quadric\00"

define internal void @test_clipped_quadrics() nounwind {
entry:
  %annular_sector = call i1 @annular_sector()
  %annular_sector.ok = zext i1 %annular_sector to i32
  call void @lml_test_record(ptr @label_annular_sector, i32 %annular_sector.ok)
  %clipped_sphere_inside = call i1 @clipped_sphere_inside()
  %clipped_sphere_inside.ok = zext i1 %clipped_sphere_inside to i32
  call void @lml_test_record(ptr @label_clipped_sphere_inside, i32 %clipped_sphere_inside.ok)
  %clipped_sphere_outside = call i1 @clipped_sphere_outside()
  %clipped_sphere_outside.ok = zext i1 %clipped_sphere_outside to i32
  call void @lml_test_record(ptr @label_clipped_sphere_outside, i32 %clipped_sphere_outside.ok)
  %empty_quadric = call i1 @empty_quadric()
  %empty_quadric.ok = zext i1 %empty_quadric to i32
  call void @lml_test_record(ptr @label_empty_quadric, i32 %empty_quadric.ok)
  ret void
}

@sphere_refine_test = private unnamed_addr constant [21 x i8] c"parity/sphere_refine\00"

; Same off-axis ray as the C, C# and v4o tests. Check the actual position
; handed to shading, not just the identical interval root.
define internal void @test_sphere_refine() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_translate(%struct.Vec3f {float 0.5, float f0xBF4CCCCD, float f0x40A9999A}, ptr %xf)
  %r = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %z0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %z1 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %phi = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %theta0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  store float f0x3F4CCCCD, ptr %r, align 4
  store float f0xBF4CCCCD, ptr %z0, align 4
  store float f0x3F4CCCCD, ptr %z1, align 4
  store float f0x40C90FDB, ptr %phi, align 4
  store float f0x40490FDB, ptr %theta0, align 4
  %hit = call i32 @pbrt_shape_intersect(ptr %shape, i32 0, %struct.Vec3f zeroinitializer, %struct.Vec3f {float f0x3CBF18BD, float f0xBCA02073, float f0x3F7FE1A4}, float 100.0, ptr %si)
  %ok = icmp ne i32 %hit, 0
  br i1 %ok, label %check, label %done
check:
  %p = load %struct.Vec3f, ptr %si, align 4
  %x = extractvalue %struct.Vec3f %p, 0
  %y = extractvalue %struct.Vec3f %p, 1
  %a = fcmp oeq float %x, f0x3DF8BD90
  %b = fcmp oeq float %y, f0xBDD06DB8
  %ns = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %n = load %struct.Vec3f, ptr %ns, align 4
  %nz = extractvalue %struct.Vec3f %n, 2
  %c = fcmp oeq float %nz, f0xBDF54BF3
  %both = and i1 %a, %b
  %all = and i1 %both, %c
  %pass = zext i1 %all to i32
  br label %done
done:
  %result = phi i32 [ 0, %entry ], [ %pass, %check ]
  call void @lml_test_record(ptr @sphere_refine_test, i32 %result)
  ret void
}

@curvature_test = private unnamed_addr constant [25 x i8] c"parity/quadric_curvature\00"
declare i32 @pbrt_shape_intersect(ptr, i32, %struct.Vec3f, %struct.Vec3f, float, ptr) nounwind
declare void @pbrt_xform_scale(float, float, float, ptr) nounwind

; Hit the positive X axis of a radius-two sphere and cylinder. The normal
; derivatives are covectors, not unit normals or transformed tangent vectors.
define internal i1 @check_curvature(i32 %kind) nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  store i32 %kind, ptr %shape, align 4
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_scale(float 1.0, float 2.0, float 0.5, ptr %xf)
  %r = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %z0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %z1 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %phi = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %theta0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  store float 2.0, ptr %r, align 4
  store float -2.0, ptr %z0, align 4
  store float 2.0, ptr %z1, align 4
  store float f0x40C90FDB, ptr %phi, align 4
  store float f0x40490FDB, ptr %theta0, align 4
  %hit = call i32 @pbrt_shape_intersect(ptr %shape, i32 0, %struct.Vec3f {float 4.0, float 0.0, float 0.0}, %struct.Vec3f {float -1.0, float 0.0, float 0.0}, float 10.0, ptr %si)
  %ok = icmp ne i32 %hit, 0
  br i1 %ok, label %check, label %miss
check:
  %pu = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 15
  %pv = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 16
  %du = load %struct.Vec3f, ptr %pu, align 4
  %dv = load %struct.Vec3f, ptr %pv, align 4
  %uy = extractvalue %struct.Vec3f %du, 1
  %vz = extractvalue %struct.Vec3f %dv, 2
  %sphere = icmp eq i32 %kind, 0
  %expected_vz = select i1 %sphere, float f0x40C90FDB, float 0.0
  %a = call i1 @approx_f(float %uy, float f0x40490FDB, float f0x360637BD)
  %b = call i1 @approx_f(float %vz, float %expected_vz, float f0x360637BD)
  %u0 = insertvalue %struct.Vec3f %du, float 0.0, 1
  %v0 = insertvalue %struct.Vec3f %dv, float 0.0, 2
  %u2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %u0)
  %v2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %v0)
  %other = fadd float %u2, %v2
  %zero = fcmp oeq float %other, 0.0
  %ab = and i1 %a, %b
  %pass = and i1 %ab, %zero
  ret i1 %pass
miss:
  ret i1 false
}

define internal void @test_quadric_curvature() nounwind {
entry:
  %sph = call i1 @check_curvature(i32 0)
  %cyl = call i1 @check_curvature(i32 2)
  %both = and i1 %sph, %cyl
  %success = zext i1 %both to i32
  call void @lml_test_record(ptr @curvature_test, i32 %success)
  ret void
}

@quadric_test = private unnamed_addr constant [25 x i8] c"parity/quadric_intervals\00"
declare i32 @pbrt_shape_intersect_p(ptr, %struct.Vec3f, %struct.Vec3f, float) nounwind memory(read)

define internal i1 @check_quadric(i32 %kind) nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  store i32 %kind, ptr %shape, align 4
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_identity(ptr %xf)
  %radius = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %zmin = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %zmax = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %phi = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  store float 1.0, ptr %radius, align 4
  store float -1.0, ptr %zmin, align 4
  store float 1.0, ptr %zmax, align 4
  store float f0x40C90FDB, ptr %phi, align 4
  ; v4 rejects an interval straddling tMax or a tangent's zero discriminant.
  %got0 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 2.0)
  %ok0 = icmp eq i32 %got0, 0
  %all0 = and i1 true, %ok0
  %got1 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 2.125)
  %ok1 = icmp eq i32 %got1, 1
  %all1 = and i1 %all0, %ok1
  %got2 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 1.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 5.0)
  %ok2 = icmp eq i32 %got2, 0
  %all2 = and i1 %all1, %ok2
  %got3 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 0.9990234375, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 5.0)
  %ok3 = icmp eq i32 %got3, 1
  %all3 = and i1 %all2, %ok3
  %got4 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float 0.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 2.0)
  %ok4 = icmp eq i32 %got4, 1
  %all4 = and i1 %all3, %ok4
  %got5 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -8192.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 8500.0)
  %ok5 = icmp eq i32 %got5, 1
  %all5 = and i1 %all4, %ok5
  ; Clip the near root at phi=pi, retry the far root at phi=0.
  store float 1.0, ptr %phi, align 4
  %got6 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 4.0)
  %ok6 = icmp eq i32 %got6, 0
  %all6 = and i1 %all5, %ok6
  %got7 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 5.0)
  %ok7 = icmp eq i32 %got7, 1
  %all7 = and i1 %all6, %ok7
  ; An x scale of two moves the far root from 4 to 5.
  %inverse = getelementptr %struct.Transform, ptr %xf, i64 0, i32 1
  store float 0.5, ptr %inverse, align 4
  store float 2.0, ptr %xf, align 4
  %got8 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 4.5)
  %ok8 = icmp eq i32 %got8, 0
  %all8 = and i1 %all7, %ok8
  %got9 = call i32 @pbrt_shape_intersect_p(ptr %shape, %struct.Vec3f { float -3.0, float 0.0, float 0.0 }, %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float 5.5)
  %ok9 = icmp eq i32 %got9, 1
  %all9 = and i1 %all8, %ok9
  ret i1 %all9
}

define internal void @test_quadric_intervals() nounwind {
entry:
  %a = call i1 @check_quadric(i32 0)
  %b = call i1 @check_quadric(i32 2)
  %ok = and i1 %a, %b
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @quadric_test, i32 %pass)
  ret void
}

@sphere_wo_test = private unnamed_addr constant [22 x i8] c"parity/sphere_wo_norm\00"

define internal i1 @check_sphere_wo(%struct.Vec3f %rd, %struct.Vec3f %expected_wo) nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %si = alloca %struct.SurfaceInteraction, align 16
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  %xf = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_translate(%struct.Vec3f {float 0.5, float f0x3F4CCCCD, float f0x3E99999A}, ptr %xf)
  %r = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %z0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %z1 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %phi = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %theta0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  store float 1.0, ptr %r, align 4
  store float -1.0, ptr %z0, align 4
  store float 1.0, ptr %z1, align 4
  store float f0x40C90FDB, ptr %phi, align 4
  store float f0x40490FDB, ptr %theta0, align 4
  %rx = extractvalue %struct.Vec3f %rd, 0
  %ry = extractvalue %struct.Vec3f %rd, 1
  %rz = extractvalue %struct.Vec3f %rd, 2
  %dx = fmul float %rx, 2.0
  %dy = fmul float %ry, 2.0
  %dz = fmul float %rz, 2.0
  %ox = fsub float 0.5, %dx
  %oy = fsub float f0x3F4CCCCD, %dy
  %oz = fsub float f0x3E99999A, %dz
  %ro0 = insertvalue %struct.Vec3f poison, float %ox, 0
  %ro1 = insertvalue %struct.Vec3f %ro0, float %oy, 1
  %ro = insertvalue %struct.Vec3f %ro1, float %oz, 2
  %hit = call i32 @pbrt_shape_intersect(ptr %shape, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float 100.0, ptr %si)
  %ok = icmp ne i32 %hit, 0
  br i1 %ok, label %check, label %miss
check:
  %wop = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %wo = load %struct.Vec3f, ptr %wop, align 4
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %wz = extractvalue %struct.Vec3f %wo, 2
  %ex = extractvalue %struct.Vec3f %expected_wo, 0
  %ey = extractvalue %struct.Vec3f %expected_wo, 1
  %ez = extractvalue %struct.Vec3f %expected_wo, 2
  %ax = fcmp oeq float %wx, %ex
  %ay = fcmp oeq float %wy, %ey
  %az = fcmp oeq float %wz, %ez
  %axy = and i1 %ax, %ay
  %all = and i1 %axy, %az
  ret i1 %all
miss:
  ret i1 false
}

define internal void @test_sphere_wo_norm() nounwind {
entry:
  %a = call i1 @check_sphere_wo(
    %struct.Vec3f { float f0x3E1F7DFD, float f0xBE425733, float f0x3F782A1C },
    %struct.Vec3f { float f0xBE1F7DFE, float f0x3E425735, float f0xBF782A1E })
  %b = call i1 @check_sphere_wo(
    %struct.Vec3f { float f0x3F6DC3AA, float f0xBE7199A4, float f0xBE925E6B },
    %struct.Vec3f { float f0xBF6DC3AC, float f0x3E7199A6, float f0x3E925E6C })
  %c = call i1 @check_sphere_wo(
    %struct.Vec3f { float f0xBF03BDEE, float f0x3F5A2C75, float f0x3DC0B80A },
    %struct.Vec3f { float f0x3F03BDEE, float f0xBF5A2C75, float f0xBDC0B80A })
  ; wo = (1/13, 1/17, 8/19): the object-space normalization alone is not enough.
  %d = call i1 @check_sphere_wo(
    %struct.Vec3f { float f0xBD9D89D9, float f0xBD70F0F1, float f0xBED79436 },
    %struct.Vec3f { float f0x3E36513A, float f0x3E0B6B4B, float f0x3F797CA0 })
  %ab = and i1 %a, %b
  %cd = and i1 %c, %d
  %ok = and i1 %ab, %cd
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @sphere_wo_test, i32 %pass)
  ret void
}

declare double @pbrt_displace_estimate_tris(ptr readonly captures(none), ptr readonly captures(none), float)
declare i32 @pbrt_displace_mesh_refine(ptr, ptr, ptr, i32, i32, float)
declare ptr @lml_alloc(i64)
declare void @lml_free(ptr)

@t_disp_order = private unnamed_addr constant [23 x i8] c"parity/disp_leaf_order\00"
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
declare i32 @pbrt_tri_face_index(ptr, i32) nounwind

; v4 subdivides the first face into 16384 leaves and the second into 2832.
; The latter has mixed depths and finishes first under breadth-first traversal.
define internal i1 @check_disp_order(i32 %threads, i1 %mapped) nounwind {
entry:
  %m = alloca %struct.PbrtTriMesh, align 8
  %tex = alloca [16 x i8], align 8
  store %struct.PbrtTriMesh zeroinitializer, ptr %m, align 8
  store [16 x i8] zeroinitializer, ptr %tex, align 8
  %idx = call ptr @lml_alloc(i64 32)
  %p = call ptr @lml_alloc(i64 96)
  %uv = call ptr @lml_alloc_zero(i64 64)
  store [8 x i32] [i32 0, i32 1, i32 2, i32 0, i32 2, i32 3, i32 7, i32 42], ptr %idx, align 4
  store [4 x %struct.Vec3f] [%struct.Vec3f zeroinitializer,
    %struct.Vec3f {float 10.0, float 0.0, float 0.0},
    %struct.Vec3f {float 10.0, float 10.0, float 0.0},
    %struct.Vec3f {float 0.0, float 1.0, float 0.0}], ptr %p, align 4
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 1
  %pp = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 2
  %np = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 3
  %up = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 4
  %ip = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 5
  %op = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 11
  %order = select i1 %mapped, i32 -2147483647, i32 1
  store i32 4, ptr %m, align 4
  store i32 2, ptr %ntp, align 4
  store ptr %p, ptr %pp, align 8
  store ptr %uv, ptr %up, align 8
  store ptr %idx, ptr %ip, align 8
  store i32 %order, ptr %op, align 4
  call void @lml_parallel_init(i32 %threads)
  %rc = call i32 @pbrt_displace_mesh_refine(ptr %m, ptr null, ptr %tex, i32 1, i32 0, float 0.125)
  call void @lml_parallel_cleanup()
  %nt = load i32, ptr %ntp, align 4
  %nv = load i32, ptr %m, align 4
  %po = load ptr, ptr %pp, align 8
  %no = load ptr, ptr %np, align 8
  %uo = load ptr, ptr %up, align 8
  %io = load ptr, ptr %ip, align 8
  %success = icmp eq i32 %rc, 1
  %faces = icmp eq i32 %nt, 19216
  %verts = icmp eq i32 %nv, 9809
  %counts = and i1 %faces, %verts
  %valid = and i1 %counts, %success
  br i1 %valid, label %corners, label %free
corners:
  %first_b = getelementptr [3 x i32], ptr %io, i64 16384
  %ia = load i32, ptr %io, align 4
  %ib = load i32, ptr %first_b, align 4
  %pa = getelementptr %struct.Vec3f, ptr %po, i32 %ia
  %pb = getelementptr %struct.Vec3f, ptr %po, i32 %ib
  %xa = load float, ptr %pa, align 4
  %xb = load float, ptr %pb, align 4
  %ok_a = fcmp oeq float %xa, 7.96875
  %ok_b = fcmp oeq float %xb, 0.3125
  %positions = and i1 %ok_a, %ok_b
  br i1 %positions, label %check, label %free
check:
  %i = phi i32 [ 0, %corners ], [ %next, %advance ]
  %id = call i32 @pbrt_tri_face_index(ptr %m, i32 %i)
  %a = icmp slt i32 %i, 16384
  %src = select i1 %a, i32 7, i32 42
  %expected = select i1 %mapped, i32 %src, i32 0
  %ok = icmp eq i32 %id, %expected
  br i1 %ok, label %advance, label %free
advance:
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, %nt
  br i1 %more, label %check, label %free
free:
  %pass = phi i1 [ false, %entry ], [ false, %corners ], [ false, %check ], [ true, %advance ]
  call void @lml_free(ptr %po)
  call void @lml_free(ptr %no)
  call void @lml_free(ptr %uo)
  call void @lml_free(ptr %io)
  ret i1 %pass
}

define internal void @test_disp_order() nounwind {
entry:
  %dfs = call i1 @check_disp_order(i32 1, i1 true)
  %bfs = call i1 @check_disp_order(i32 4, i1 true)
  %plain = call i1 @check_disp_order(i32 4, i1 false)
  %mapped = and i1 %dfs, %bfs
  %all = and i1 %mapped, %plain
  %pass = zext i1 %all to i32
  call void @lml_test_record(ptr @t_disp_order, i32 %pass)
  ret void
}

@t_disp_offset = private unnamed_addr constant [24 x i8] c"parity/disp_offset_edge\00"
declare float @lml_next_float_down(float) nounwind memory(none)

; The edge is shorter than the limit in object space, but adding the
; translation rounds the render-space endpoint up past that limit.
define internal void @test_disp_offset_edge() nounwind {
entry:
  %m = alloca %struct.PbrtTriMesh, align 8
  %xf = alloca %struct.Transform, align 32
  %tex = alloca [16 x i8], align 8
  %idx = call ptr @lml_alloc(i64 12)
  %p = call ptr @lml_alloc(i64 72)
  %uv = call ptr @lml_alloc(i64 48)
  store %struct.PbrtTriMesh zeroinitializer, ptr %m, align 8
  store [16 x i8] zeroinitializer, ptr %tex, align 8
  store [3 x i32] [i32 0, i32 1, i32 2], ptr %idx, align 4
  store [3 x %struct.Vec2f] zeroinitializer, ptr %uv, align 4
  %edge = fdiv float 1.0, 10.0
  %short = call float @lml_next_float_down(float %edge)
  %hx = fmul float %edge, 0.5
  %hy = fmul float %edge, 0.25
  %p1 = getelementptr %struct.Vec3f, ptr %p, i64 1
  %p2 = getelementptr %struct.Vec3f, ptr %p, i64 2
  %v1 = insertvalue %struct.Vec3f zeroinitializer, float %short, 0
  %v2x = insertvalue %struct.Vec3f zeroinitializer, float %hx, 0
  %v2 = insertvalue %struct.Vec3f %v2x, float %hy, 1
  store %struct.Vec3f zeroinitializer, ptr %p, align 4
  store %struct.Vec3f %v1, ptr %p1, align 4
  store %struct.Vec3f %v2, ptr %p2, align 4
  %ntp = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 1
  %pp = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 2
  %np = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 3
  %up = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 4
  %ip = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 5
  store i32 3, ptr %m, align 4
  store i32 1, ptr %ntp, align 4
  store ptr %p, ptr %pp, align 8
  store ptr %uv, ptr %up, align 8
  store ptr %idx, ptr %ip, align 8
  call void @pbrt_xform_translate(%struct.Vec3f { float 256.0, float 0.0, float 0.0 }, ptr %xf)
  %rc = call i32 @pbrt_displace_mesh_refine(ptr %m, ptr %xf, ptr %tex, i32 1, i32 0, float %edge)
  %nt = load i32, ptr %ntp, align 4
  %nv = load i32, ptr %m, align 4
  %po = load ptr, ptr %pp, align 8
  %no = load ptr, ptr %np, align 8
  %uo = load ptr, ptr %up, align 8
  %io = load ptr, ptr %ip, align 8
  call void @lml_free(ptr %po)
  call void @lml_free(ptr %no)
  call void @lml_free(ptr %uo)
  call void @lml_free(ptr %io)
  %ok = icmp eq i32 %rc, 1
  %faces = icmp eq i32 %nt, 2
  %verts = icmp eq i32 %nv, 4
  %counts = and i1 %faces, %verts
  %valid = and i1 %counts, %ok
  %pass = zext i1 %valid to i32
  call void @lml_test_record(ptr @t_disp_offset, i32 %pass)
  ret void
}

@t_disp_ext = private unnamed_addr constant [25 x i8] c"parity/disp_extreme_edge\00", align 1

define internal void @test_disp_extreme_edges() nounwind {
entry:
  %m = alloca %struct.PbrtTriMesh, align 8
  %tex_dum = alloca [16 x i8], align 8
  %idx_tiny = call ptr @lml_alloc(i64 12)
  %p_tiny = call ptr @lml_alloc(i64 72)
  %uv_tiny = call ptr @lml_alloc(i64 48)
  %idx_huge = call ptr @lml_alloc(i64 12)
  %p_huge = call ptr @lml_alloc(i64 72)
  %uv_huge = call ptr @lml_alloc(i64 48)
  call void @llvm.memset.p0.i64(ptr %m, i8 0, i64 64, i1 false)
  call void @llvm.memset.p0.i64(ptr %tex_dum, i8 0, i64 16, i1 false)
  call void @llvm.memset.p0.i64(ptr %p_tiny, i8 0, i64 72, i1 false)
  call void @llvm.memset.p0.i64(ptr %uv_tiny, i8 0, i64 48, i1 false)
  call void @llvm.memset.p0.i64(ptr %p_huge, i8 0, i64 72, i1 false)
  call void @llvm.memset.p0.i64(ptr %uv_huge, i8 0, i64 48, i1 false)
  store i32 0, ptr %idx_tiny, align 4
  %it1 = getelementptr i32, ptr %idx_tiny, i64 1
  %it2 = getelementptr i32, ptr %idx_tiny, i64 2
  store i32 1, ptr %it1, align 4
  store i32 2, ptr %it2, align 4
  ; Tiny triangle (edge = 1e-26, edge_length = 1e-25) -> must NOT split
  %pt1x = getelementptr %struct.Vec3f, ptr %p_tiny, i64 1, i32 0
  %pt2y = getelementptr %struct.Vec3f, ptr %p_tiny, i64 2, i32 1
  store float f0x141FC3C0, ptr %pt1x, align 4 ; ~1e-26
  store float f0x141FC3C0, ptr %pt2y, align 4
  %mf0 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 0
  %mf1 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 1
  %mf2 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 2
  %mf3 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 3
  %mf4 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 4
  %mf5 = getelementptr %struct.PbrtTriMesh, ptr %m, i64 0, i32 5
  store i32 3, ptr %mf0, align 4
  store i32 1, ptr %mf1, align 4
  store ptr %p_tiny, ptr %mf2, align 8
  store ptr null, ptr %mf3, align 8
  store ptr %uv_tiny, ptr %mf4, align 8
  store ptr %idx_tiny, ptr %mf5, align 8
  %est_t = call double @pbrt_displace_estimate_tris(ptr %m, ptr null, float f0x15C306E2) ; ~1e-25
  %rc_t = call i32 @pbrt_displace_mesh_refine(ptr %m, ptr null, ptr %tex_dum, i32 1, i32 0, float f0x15C306E2)
  %nt_t = load i32, ptr %mf1, align 4
  %p_tf = load ptr, ptr %mf2, align 8
  %n_tf = load ptr, ptr %mf3, align 8
  %u_tf = load ptr, ptr %mf4, align 8
  %i_tf = load ptr, ptr %mf5, align 8
  call void @lml_free(ptr %p_tf)
  call void @lml_free(ptr %n_tf)
  call void @lml_free(ptr %u_tf)
  call void @lml_free(ptr %i_tf)
  %ok_et = fcmp oeq double %est_t, 1.0
  %ok_nt = icmp eq i32 %nt_t, 1
  %ok_rt = icmp eq i32 %rc_t, 1
  %ok_t0 = and i1 %ok_et, %ok_nt
  %ok_tiny = and i1 %ok_t0, %ok_rt

  ; Huge triangle (edge = 3e25, edge_length = 1e25) -> MUST split cleanly with finite coords
  store i32 0, ptr %idx_huge, align 4
  %ih1 = getelementptr i32, ptr %idx_huge, i64 1
  %ih2 = getelementptr i32, ptr %idx_huge, i64 2
  store i32 1, ptr %ih1, align 4
  store i32 2, ptr %ih2, align 4
  %ph1x = getelementptr %struct.Vec3f, ptr %p_huge, i64 1, i32 0
  %ph2y = getelementptr %struct.Vec3f, ptr %p_huge, i64 2, i32 1
  store float f0x69C590C8, ptr %ph1x, align 4 ; ~3e25
  store float f0x69C590C8, ptr %ph2y, align 4
  store i32 3, ptr %mf0, align 4
  store i32 1, ptr %mf1, align 4
  store ptr %p_huge, ptr %mf2, align 8
  store ptr null, ptr %mf3, align 8
  store ptr %uv_huge, ptr %mf4, align 8
  store ptr %idx_huge, ptr %mf5, align 8
  %est_h = call double @pbrt_displace_estimate_tris(ptr %m, ptr null, float f0x69045953) ; ~1e25
  %rc_h = call i32 @pbrt_displace_mesh_refine(ptr %m, ptr null, ptr %tex_dum, i32 1, i32 0, float f0x69045953)
  %nt_h = load i32, ptr %mf1, align 4
  %p_hf = load ptr, ptr %mf2, align 8
  %n_hf = load ptr, ptr %mf3, align 8
  %u_hf = load ptr, ptr %mf4, align 8
  %i_hf = load ptr, ptr %mf5, align 8
  %ok_eh = fcmp ogt double %est_h, 1.0
  %ok_nh = icmp sgt i32 %nt_h, 1
  %ok_rh = icmp eq i32 %rc_h, 1
  %nv_h = load i32, ptr %mf0, align 4
  %fin_ok = call i1 @check_verts_finite(ptr %p_hf, i32 %nv_h)
  call void @lml_free(ptr %p_hf)
  call void @lml_free(ptr %n_hf)
  call void @lml_free(ptr %u_hf)
  call void @lml_free(ptr %i_hf)
  %ok_h0 = and i1 %ok_eh, %ok_nh
  %ok_h1 = and i1 %ok_rh, %fin_ok
  %ok_huge = and i1 %ok_h0, %ok_h1
  %ok_all = and i1 %ok_tiny, %ok_huge
  %ok_i = zext i1 %ok_all to i32
  call void @lml_test_record(ptr @t_disp_ext, i32 %ok_i)
  ret void
}

define internal i1 @check_verts_finite(ptr %P, i32 %nv) nounwind {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %step ]
  %done = icmp sge i32 %i, %nv
  br i1 %done, label %ok, label %step
step:
  %i64 = zext i32 %i to i64
  %px_p = getelementptr %struct.Vec3f, ptr %P, i64 %i64, i32 0
  %py_p = getelementptr %struct.Vec3f, ptr %P, i64 %i64, i32 1
  %pz_p = getelementptr %struct.Vec3f, ptr %P, i64 %i64, i32 2
  %x = load float, ptr %px_p, align 4
  %y = load float, ptr %py_p, align 4
  %z = load float, ptr %pz_p, align 4
  %ax = call float @llvm.fabs.f32(float %x)
  %ay = call float @llvm.fabs.f32(float %y)
  %az = call float @llvm.fabs.f32(float %z)
  %fx = fcmp olt float %ax, f0x7F800000
  %fy = fcmp olt float %ay, f0x7F800000
  %fz = fcmp olt float %az, f0x7F800000
  %fxy = and i1 %fx, %fy
  %fxyz = and i1 %fxy, %fz
  %i1 = add i32 %i, 1
  br i1 %fxyz, label %loop, label %bad
ok:
  ret i1 true
bad:
  ret i1 false
}

define dso_local void @test_parity_fixes_all() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  call void @test_fix1_and_fix4()
  call void @test_fix2_and_fix5()
  call void @test_fix3()
  call void @test_fix6()
  call void @test_fix7()
  call void @test_fix8_tabulated_bssrdf()
  call void @test_fix9_cond_tex_reflectance()
  call void @test_hair_defaults()
  call void @test_triangle_geometric_normal()
  call void @test_fix10_tri_n_bump_tan()
  call void @test_fix11_halton_dp_and_filtersamp()
  call void @test_geometry_ray_axes()
  call void @test_instance_scale()
  call void @test_exp_rounding()
  call void @test_fp_math()
  call void @test_v4_beam()
  call void @test_sky_u8()
  call void @test_blp_shadow()
  call void @test_v4_roots()
  call void @test_v4_cdf()
  call void @test_hdr_edges()
  call void @test_env_density()
  %interior = call i1 @check_env_boundary(i32 1)
  %seam = call i1 @check_env_boundary(i32 3)
  %edge = and i1 %interior, %seam
  %edge_ok = zext i1 %edge to i32
  call void @lml_test_record(ptr @edge_image, i32 %edge_ok)
  call void @test_gbuffer_samples()
  call void @test_fp_env()
  %raw_env = call i1 @check_aces_env(i32 2)
  %packed_env = call i1 @check_aces_env(i32 64)
  %aces = and i1 %raw_env, %packed_env
  %aces_ok = zext i1 %aces to i32
  call void @lml_test_record(ptr @aces_env, i32 %aces_ok)
  call void @test_sphere_refine()
  call void @test_quadric_curvature()
  call void @test_normal_weights()
  call void @test_displaced_xform()
  call void @test_normal_reduction()
  call void @test_normal_axes()
  call void @test_quadric_emission()
  call void @test_clipped_quadrics()
  call void @test_sphere_cone_uv()
  call void @test_quadric_intervals()
  call void @test_sphere_wo_norm()
  call void @test_fp_geometry()
  call void @test_film_double()
  call void @test_film_storage()
  call void @test_disp_order()
  call void @test_disp_offset_edge()
  call void @test_disp_extreme_edges()
  call void @test_iss51_iss52_parity()
  call void @test_nanovdb_majorant_8corner_iss36()
  call void @test_iss37_infinite_illuminance()
  call void @test_textured_area_light_iss56()
  call void @test_loopsubdiv_limit_normals_iss38()
  call void @test_iss56_channels_and_render()
  call void @test_iss39_wavefront_null_dt()
  call void @test_iss40_volpath_trans_mis()
  call void @test_iss57_spectrum_emission()
  call void @test_iss58_interface_area_light()
  call void @test_iss49_parity()
  call void @test_iss64_sphere_iface_and_atan2()
  call void @test_iss70_bssrdf_and_meas_unbounded()
  call void @test_camera_matrix_order()
  call void @test_concat_transform_rounding()
  call void @test_parser_lexer_iss47()
  ret void
}


; ============================================================================
; ISS-47: Comprehensive ll scene parser/lexer/scene parity regression test
; ============================================================================
%struct.PbrtLex47 = type { ptr, i64, i64, i32, i32, ptr, i32, i32 }
%struct.PbrtParamList47 = type { ptr, i32, i32 }
%struct.PbrtPlArena47 = type { ptr, i64, i64, ptr, i32, i32 }
%struct.PbrtCurve47 = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.Vec3f, %struct.Vec3f, float, float,
  i32, i32, i32, i32, i32, i32, ptr
}
%struct.MediumProps = type { <4 x float>, <4 x float>, <4 x float>, float }
declare %struct.MediumProps @pbrt_medium_sample_point(ptr, %struct.Vec3f, <4 x float>) nounwind
%struct.PbrtMedium = type {
  i32, %struct.Transform, %struct.Bounds3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float,
  i32, i32, i32,
  ptr, ptr, ptr, ptr, ptr, ptr, ptr,
  i32, float, float, float, [3 x ptr], ptr, ptr
}
%struct.PbrtTexture47 = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr, ptr }
%struct.ImageMapping = type { %struct.SquareMatrix4, %struct.Vec3f, %struct.Vec3f, i32 }
%struct.PbrtProcTexData = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float,
  %struct.ImageMapping
}
declare void @pbrt_lex_init(ptr, ptr, i64)
declare void @pbrt_lex_free(ptr)
declare i32 @pbrt_lex_peek(ptr)
declare ptr @pbrt_lex_str(ptr)
declare void @pbrt_lex_consume(ptr)
declare void @pbrt_pl_arena_init(ptr)
declare void @pbrt_pl_arena_free(ptr)
declare void @pbrt_pl_parse_arena(ptr, ptr, ptr)
declare ptr @pbrt_pl_get_floats(ptr, ptr, ptr)
declare i32 @pbrt_measured_sss_preset(ptr, ptr, ptr)
declare ptr @pbrt_curve_resolve(ptr, i64, ptr)

@n_iss47 = private unnamed_addr constant [26 x i8] c"parity/parser_lexer_iss47\00", align 1
@p_iss47_main = private unnamed_addr constant [31 x i8] c"build/test_tmp/iss47_main.pbrt\00", align 1
@p_iss47_imp = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss47_imp.pbrt\00", align 1
@p_iss47_pfm = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss47_proj.pfm\00", align 1
@k_iss47_v2 = private unnamed_addr constant [3 x i8] c"v2\00", align 1
@k_iss47_wm = private unnamed_addr constant [10 x i8] c"Wholemilk\00", align 1
@k_iss47_esp = private unnamed_addr constant [9 x i8] c"Espresso\00", align 1
@s_iss47_lex = private unnamed_addr constant [41 x i8] c"\22a\5Cn\5Ct\5Cr\5C\22\5C\5Cb\22 \22vector2 v2\22 [ 1.5 -2.5 ]\00", align 1
@d_iss47_pfm = private unnamed_addr constant [24 x i8] c"PF\0A1 1\0A-1.0\0A\00\00\80?\00\00\80?\00\00\80?", align 1
@s_iss47_imp = private unnamed_addr constant [71 x i8] c"Translate 50 0 0\0AMaterial \22diffuse\22 \22rgb reflectance\22 [ 0.9 0.1 0.1 ]\0A\00", align 1
@s_iss47_main = private unnamed_addr constant [2025 x i8] c"Option \22rendercoordsys\22 \22world\22\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ATranslate 0 0 -5\0ACamera \22perspective\22 \22float fov\22 45 \22float screenwindow\22 [ -0.25 0.75 -0.5 0.5 ]\0ATransformTimes 0 1\0AWorldBegin\0AMakeNamedMedium \22m_zero\22 \22string type\22 \22homogeneous\22 \22rgb Le\22 [ 0 0 0 ] \22float Lescale\22 10\0AMakeNamedMedium \22m_flt\22 \22string type\22 \22homogeneous\22 \22float Le\22 5 \22float Lescale\22 10\0AMakeNamedMedium \22m_wm\22 \22string type\22 \22homogeneous\22 \22string preset\22 \22Wholemilk\22\0AMakeNamedMedium \22m_esp\22 \22string type\22 \22homogeneous\22 \22string preset\22 \22Espresso\22\0ATexture \22t_bil\22 \22spectrum\22 \22bilerp\22\0ALightSource \22point\22 \22float power\22 12.5663706\0ALightSource \22spot\22 \22float coneangle\22 60 \22float conedeltaangle\22 0 \22float power\22 3.14159265\0ALightSource \22distant\22 \22float illuminance\22 5\0ALightSource \22infinite\22 \22float illuminance\22 3.14159265\0ALightSource \22projection\22 \22string filename\22 \22iss47_proj.pfm\22\0AAttributeBegin\0A  ActiveTransform EndTime\0A  Translate 10 0 0\0A  ActiveTransform All\0A  Shape \22trianglemesh\22 \22point3 P\22 [ 0 0 0  1 0 0  0 1 0 ] \22integer indices\22 [ 0 1 2 ]\0AAttributeEnd\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [ 0.2 0.8 0.2 ]\0A  Import \22iss47_imp.pbrt\22\0A  Shape \22trianglemesh\22 \22point3 P\22 [ 0 0 0  1 0 0  0 1 0 ] \22integer indices\22 [ 0 1 2 ]\0AAttributeEnd\0AAttributeBegin\0A  AreaLightSource \22diffuse\22 \22float power\22 3.14159265\0A  Shape \22trianglemesh\22 \22point3 P\22 [ 0 0 0  1 0 0  1 1 0  0 1 0 ] \22integer indices\22 [ 0 1 2  0 2 3 ]\0AAttributeEnd\0AShape \22curve\22 \22string basis\22 \22bezier\22 \22integer degree\22 3 \22integer splitdepth\22 0 \22point3 P\22 [ 0 0 0  1 0 0  2 0 0  3 0 0  4 0 0  5 0 0  6 0 0 ]\0AShape \22curve\22 \22string basis\22 \22bezier\22 \22integer degree\22 2 \22integer splitdepth\22 0 \22point3 P\22 [ 0 0 0  1 1 0  2 0 0  3 -1 0  4 0 0 ]\0AShape \22curve\22 \22string basis\22 \22bspline\22 \22integer degree\22 3 \22integer splitdepth\22 0 \22point3 P\22 [ 0 0 0  1 1 0  2 0 0  3 1 0  4 0 0 ]\0AAttributeBegin\0A  Scale 10 1 1\0A  Shape \22curve\22 \22string basis\22 \22bezier\22 \22integer degree\22 3 \22integer splitdepth\22 0 \22float width\22 1 \22point3 P\22 [ 0 0 0  1 0 0  2 0 0  3 0 0 ]\0AAttributeEnd\0A\00", align 1
@p_iss47_nowb = private unnamed_addr constant [31 x i8] c"build/test_tmp/iss47_nowb.pbrt\00", align 1
@s_iss47_nowb = private unnamed_addr constant [158 x i8] c"Film \22rgb\22 \22integer xresolution\22 8 \22integer yresolution\22 4\0ATranslate 0 0 -5\0ACamera \22perspective\22 \22float fov\22 45 \22float screenwindow\22 [ -0.25 0.75 -0.5 0.5 ]\0A\00", align 1

define internal i1 @__iss47_near(float %a, float %b, float %tol) nounwind {
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %tol
  ret i1 %ok
}

define internal void @test_parser_lexer_iss47() nounwind {
entry:
  %lex = alloca %struct.PbrtLex47, align 8
  %pl = alloca %struct.PbrtParamList47, align 8
  %ar = alloca %struct.PbrtPlArena47, align 8
  %cnt = alloca i32, align 4
  %sc = alloca %struct.PbrtScene, align 16
  %sc2 = alloca %struct.PbrtScene, align 16
  %cv_tmp = alloca %struct.PbrtCurve47, align 4
  %pre_sa = alloca %struct.Vec3f, align 4
  %pre_ss = alloca %struct.Vec3f, align 4

  call void @pbrt_colorspace_init_builtins()

  ; 1. Lexer escapes + vector2
  call void @pbrt_lex_init(ptr %lex, ptr @s_iss47_lex, i64 40)
  %lk0 = call i32 @pbrt_lex_peek(ptr %lex)
  %ls0 = call ptr @pbrt_lex_str(ptr %lex)
  %b0 = load i8, ptr %ls0, align 1
  %b1p = getelementptr i8, ptr %ls0, i64 1
  %b2p = getelementptr i8, ptr %ls0, i64 2
  %b3p = getelementptr i8, ptr %ls0, i64 3
  %b4p = getelementptr i8, ptr %ls0, i64 4
  %b5p = getelementptr i8, ptr %ls0, i64 5
  %b6p = getelementptr i8, ptr %ls0, i64 6
  %b1 = load i8, ptr %b1p, align 1
  %b2 = load i8, ptr %b2p, align 1
  %b3 = load i8, ptr %b3p, align 1
  %b4 = load i8, ptr %b4p, align 1
  %b5 = load i8, ptr %b5p, align 1
  %b6 = load i8, ptr %b6p, align 1
  %e_k0 = icmp eq i32 %lk0, 2
  %e_b0 = icmp eq i8 %b0, 97   ; 'a'
  %e_b1 = icmp eq i8 %b1, 10   ; '\n'
  %e_b2 = icmp eq i8 %b2, 9    ; '\t'
  %e_b3 = icmp eq i8 %b3, 13   ; '\r'
  %e_b4 = icmp eq i8 %b4, 34   ; '"'
  %e_b5 = icmp eq i8 %b5, 92   ; '\\'
  %e_b6 = icmp eq i8 %b6, 98   ; 'b'
  %ok_e0 = and i1 %e_k0, %e_b0
  %ok_e1 = and i1 %e_b1, %e_b2
  %ok_e2 = and i1 %e_b3, %e_b4
  %ok_e3 = and i1 %e_b5, %e_b6
  %ok_e01 = and i1 %ok_e0, %ok_e1
  %ok_e23 = and i1 %ok_e2, %ok_e3
  %ok_esc = and i1 %ok_e01, %ok_e23
  call void @pbrt_lex_consume(ptr %lex)
  call void @pbrt_pl_arena_init(ptr %ar)
  call void @pbrt_pl_parse_arena(ptr %lex, ptr %pl, ptr %ar)
  store i32 0, ptr %cnt, align 4
  %v2p = call ptr @pbrt_pl_get_floats(ptr %pl, ptr @k_iss47_v2, ptr %cnt)
  %v2c = load i32, ptr %cnt, align 4
  %v2_ok0 = icmp ne ptr %v2p, null
  %v2_ok1 = icmp eq i32 %v2c, 2
  %v2_ok = and i1 %v2_ok0, %v2_ok1
  br i1 %v2_ok, label %v2_vals, label %v2_fail
v2_vals:
  %v2x = load float, ptr %v2p, align 4
  %v2yp = getelementptr float, ptr %v2p, i64 1
  %v2y = load float, ptr %v2yp, align 4
  %v2x_ok = call i1 @__iss47_near(float %v2x, float 1.5, float f0x33D6BF95)
  %v2y_ok = call i1 @__iss47_near(float %v2y, float -2.5, float f0x33D6BF95)
  %v2_vok = and i1 %v2x_ok, %v2y_ok
  br label %v2_done
v2_fail:
  br label %v2_done
v2_done:
  %ok_v2 = phi i1 [ %v2_vok, %v2_vals ], [ false, %v2_fail ]
  call void @pbrt_pl_arena_free(ptr %ar)
  call void @pbrt_lex_free(ptr %lex)

  ; 2. Preset check (Wholemilk + Espresso)
  %pwm = call i32 @pbrt_measured_sss_preset(ptr @k_iss47_wm, ptr %pre_sa, ptr %pre_ss)
  %wm_sar = load float, ptr %pre_sa, align 4
  %wm_ssr = load float, ptr %pre_ss, align 4
  %ok_wm0 = icmp eq i32 %pwm, 1
  %ok_wm1 = call i1 @__iss47_near(float %wm_sar, float f0x3A902DE0, float f0x358637BD)
  %ok_wm2 = call i1 @__iss47_near(float %wm_ssr, float f0x40233333, float f0x358637BD)
  %pesp = call i32 @pbrt_measured_sss_preset(ptr @k_iss47_esp, ptr %pre_sa, ptr %pre_ss)
  %esp_sar = load float, ptr %pre_sa, align 4
  %esp_ssr = load float, ptr %pre_ss, align 4
  %ok_ep0 = icmp eq i32 %pesp, 1
  %ok_ep1 = call i1 @__iss47_near(float %esp_sar, float f0x40998C7E, float f0x358637BD)
  %ok_ep2 = call i1 @__iss47_near(float %esp_ssr, float f0x3F3949A5, float f0x358637BD)
  %ok_pre0 = and i1 %ok_wm0, %ok_wm1
  %ok_pre1 = and i1 %ok_pre0, %ok_wm2
  %ok_pre2 = and i1 %ok_pre1, %ok_ep0
  %ok_pre3 = and i1 %ok_pre2, %ok_ep1
  %ok_pre = and i1 %ok_pre3, %ok_ep2

  ; 3. Write temp files and parse main scene
  %w_pfm = call i32 @pbrt_write_entire_file(ptr @p_iss47_pfm, ptr @d_iss47_pfm, i64 24)
  %w_imp = call i32 @test_write_scene(ptr @p_iss47_imp, ptr @s_iss47_imp)
  %w_main = call i32 @test_write_scene(ptr @p_iss47_main, ptr @s_iss47_main)
  call void @pbrt_scene_init(ptr %sc)
  %p_ok = call i32 @pbrt_parse_scene_file(ptr @p_iss47_main, ptr %sc)
  %bp_ok = icmp ne i32 %p_ok, 0
  br i1 %bp_ok, label %check_main, label %record_fail

check_main:
  ; rendercoordsys == "world" -> cam.origin must be (0, 0, 0)
  %cam_o_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0, i32 15
  %cam_oz_p = getelementptr %struct.Vec3f, ptr %cam_o_p, i64 0, i32 2
  %cam_oz = load float, ptr %cam_oz_p, align 4
  %ok_rcs = call i1 @__iss47_near(float %cam_oz, float 0.0, float f0x358637BD)

  ; Media checks: 4 homogeneous media (0:m_zero, 1:m_flt, 2:m_wm, 3:m_esp)
  %meds_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 23
  %meds = load ptr, ptr %meds_p, align 8
  %m0_em_p = getelementptr %struct.PbrtMedium, ptr %meds, i64 0, i32 21
  %m0_ls_p = getelementptr %struct.PbrtMedium, ptr %meds, i64 0, i32 7
  %m0_em = load i32, ptr %m0_em_p, align 4
  %m0_ls = load float, ptr %m0_ls_p, align 4
  %ok_m0a = icmp eq i32 %m0_em, 0
  %ok_m0b = call i1 @__iss47_near(float %m0_ls, float 10.0, float f0x358637BD)
  ; Scalar Le is a flat spectrum, not an RGB illuminant. Check the sampled
  ; emission at both ends of the visible range after photometric normalization.
  %m1 = getelementptr %struct.PbrtMedium, ptr %meds, i64 1
  %m1_em_p = getelementptr %struct.PbrtMedium, ptr %m1, i64 0, i32 21
  %m1_em = load i32, ptr %m1_em_p, align 4
  %m1_props = call %struct.MediumProps @pbrt_medium_sample_point(ptr %m1, %struct.Vec3f zeroinitializer, <4 x float> <float 360.0, float 470.0, float 625.0, float 830.0>)
  %m1_le = extractvalue %struct.MediumProps %m1_props, 2
  %m1_le0 = extractelement <4 x float> %m1_le, i32 0
  %m1_flat = shufflevector <4 x float> %m1_le, <4 x float> poison, <4 x i32> zeroinitializer
  %m1_same = fcmp oeq <4 x float> %m1_le, %m1_flat
  %ok_m1a = icmp eq i32 %m1_em, 1
  %ok_m1b = call i1 @__iss47_near(float %m1_le0, float f0x3DBFA880, float f0x358637BD)
  %ok_m1c = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %m1_same)
  %ok_med0 = and i1 %ok_m0a, %ok_m0b
  %ok_med1 = and i1 %ok_m1a, %ok_m1b
  %ok_med2 = and i1 %ok_med0, %ok_med1
  %ok_med = and i1 %ok_med2, %ok_m1c

  ; Bilerp default corners: v00=0, v01=1, v10=0, v11=1
  %texs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 12
  %texs = load ptr, ptr %texs_p, align 8
  %t0_pd_p = getelementptr %struct.PbrtTexture47, ptr %texs, i64 0, i32 8
  %t0_pd = load ptr, ptr %t0_pd_p, align 8
  %bv00_p = getelementptr %struct.PbrtProcTexData, ptr %t0_pd, i64 0, i32 4, i32 0
  %bv01_p = getelementptr %struct.PbrtProcTexData, ptr %t0_pd, i64 0, i32 5, i32 0
  %bv10_p = getelementptr %struct.PbrtProcTexData, ptr %t0_pd, i64 0, i32 6, i32 0
  %bv11_p = getelementptr %struct.PbrtProcTexData, ptr %t0_pd, i64 0, i32 7, i32 0
  %bv00 = load float, ptr %bv00_p, align 4
  %bv01 = load float, ptr %bv01_p, align 4
  %bv10 = load float, ptr %bv10_p, align 4
  %bv11 = load float, ptr %bv11_p, align 4
  %ok_b0 = call i1 @__iss47_near(float %bv00, float 0.0, float f0x358637BD)
  %ok_b1 = call i1 @__iss47_near(float %bv01, float 1.0, float f0x358637BD)
  %ok_b2 = call i1 @__iss47_near(float %bv10, float 0.0, float f0x358637BD)
  %ok_b3 = call i1 @__iss47_near(float %bv11, float 1.0, float f0x358637BD)
  %ok_b01 = and i1 %ok_b0, %ok_b1
  %ok_b23 = and i1 %ok_b2, %ok_b3
  %ok_bil = and i1 %ok_b01, %ok_b23

  ; Lights: expanded area lights are placed first [0..1] (2 tris), then [2]=point, [3]=spot, [4]=distant, [5]=unif_inf, [6]=proj
  %lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lts = load ptr, ptr %lts_p, align 8
  %l_area_sc_p = getelementptr %struct.PbrtLight, ptr %lts, i64 0, i32 3
  %l_pt_sc_p = getelementptr %struct.PbrtLight, ptr %lts, i64 2, i32 3
  %l_sp_sc_p = getelementptr %struct.PbrtLight, ptr %lts, i64 3, i32 3
  %l_di_sc_p = getelementptr %struct.PbrtLight, ptr %lts, i64 4, i32 3
  %l_ui_sc_p = getelementptr %struct.PbrtLight, ptr %lts, i64 5, i32 3
  %l_pr_thf_p = getelementptr %struct.PbrtLight, ptr %lts, i64 6, i32 6
  %l_area_sc = load float, ptr %l_area_sc_p, align 4
  %l_pt_sc = load float, ptr %l_pt_sc_p, align 4
  %l_sp_sc = load float, ptr %l_sp_sc_p, align 4
  %l_di_sc = load float, ptr %l_di_sc_p, align 4
  %l_ui_sc = load float, ptr %l_ui_sc_p, align 4
  %l_pr_thf = load float, ptr %l_pr_thf_p, align 4
  %ok_la = call i1 @__iss47_near(float %l_area_sc, float f0x3C995399, float f0x38D1B717)
  %ok_lpt = call i1 @__iss47_near(float %l_pt_sc, float f0x3C195399, float f0x38D1B717)
  %ok_lsp = call i1 @__iss47_near(float %l_sp_sc, float f0x3C195399, float f0x38D1B717)
  %ok_ldi = call i1 @__iss47_near(float %l_di_sc, float f0x3D3FA880, float f0x38D1B717)
  %ok_lui = call i1 @__iss47_near(float %l_ui_sc, float f0x3C195399, float f0x38D1B717)
  %ok_lpr = call i1 @__iss47_near(float %l_pr_thf, float 1.0, float f0x358637BD)
  %ok_lt0 = and i1 %ok_la, %ok_lpt
  %ok_lt1 = and i1 %ok_lsp, %ok_ldi
  %ok_lt2 = and i1 %ok_lui, %ok_lpr
  %ok_lt01 = and i1 %ok_lt0, %ok_lt1
  %ok_lts = and i1 %ok_lt01, %ok_lt2

  ; The first world mesh after the import retains the green material
  ; and x=0. The moving triangle now belongs to a separate prototype.
  %ms_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %ms = load ptr, ptr %ms_p, align 8
  %m1_P_p = getelementptr %struct.PbrtTriMesh, ptr %ms, i64 0, i32 2
  %m1_P = load ptr, ptr %m1_P_p, align 8
  %m1_x0 = load float, ptr %m1_P, align 4
  %m1_mid_p = getelementptr %struct.PbrtTriMesh, ptr %ms, i64 0, i32 6
  %m1_mid = load i32, ptr %m1_mid_p, align 4
  %built_ax = call i32 @pbrt_scene_finalize(ptr %sc)
  %tree_ax = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 21
  %rd_ax = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %start_ax = call i32 @pbrt_bvh_intersect_p_at(ptr %tree_ax, %struct.Vec3f { float 10.0625, float 0.75, float -1.0 }, %struct.Vec3f %rd_ax, float 2.0, float 0.0)
  %end_ax = call i32 @pbrt_bvh_intersect_p_at(ptr %tree_ax, %struct.Vec3f { float 10.0625, float 0.75, float -1.0 }, %struct.Vec3f %rd_ax, float 2.0, float 1.0)
  %miss_ax = icmp eq i32 %start_ax, 0
  %hit_ax = icmp ne i32 %end_ax, 0
  %ok_ax = and i1 %miss_ax, %hit_ax
  %ok_imp_x = call i1 @__iss47_near(float %m1_x0, float 0.0, float f0x358637BD)
  %ok_imp_m = icmp eq i32 %m1_mid, 1
  %ok_imp = and i1 %ok_imp_x, %ok_imp_m

  ; Curves: 2 + 2 + 2 + 1 = 7 segments, last curve (idx 6) is X-axis under Scale 10 1 1 -> width must be 1.0!
  %cvs_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 26
  %ncv_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 27
  %cvs = load ptr, ptr %cvs_p, align 8
  %ncv = load i32, ptr %ncv_p, align 4
  %ok_ncv = icmp eq i32 %ncv, 7
  %cv6 = call ptr @pbrt_curve_resolve(ptr %cvs, i64 6, ptr %cv_tmp)
  %cv6_w0_p = getelementptr %struct.PbrtCurve47, ptr %cv6, i64 0, i32 4
  %cv6_w0 = load float, ptr %cv6_w0_p, align 4
  %ok_cvw = call i1 @__iss47_near(float %cv6_w0, float 1.0, float f0x358637BD)
  %ok_cv = and i1 %ok_ncv, %ok_cvw

  ; 4. No-WorldBegin finalize preserves explicit screenwindow [-0.25, 0.75, -0.5, 0.5] and origin
  %w_nowb = call i32 @test_write_scene(ptr @p_iss47_nowb, ptr @s_iss47_nowb)
  call void @pbrt_scene_init(ptr %sc2)
  %p2_ok = call i32 @pbrt_parse_scene_file(ptr @p_iss47_nowb, ptr %sc2)
  %f2_pix_p = getelementptr %struct.PbrtScene, ptr %sc2, i64 0, i32 1, i32 9
  %f2_pix = load ptr, ptr %f2_pix_p, align 8
  call void @lml_free(ptr %f2_pix)
  store ptr null, ptr %f2_pix_p, align 8
  %f2_ok = call i32 @pbrt_scene_finalize(ptr %sc2)
  %c2_sw0_p = getelementptr %struct.PbrtScene, ptr %sc2, i64 0, i32 0, i32 4
  %c2_sw1_p = getelementptr %struct.PbrtScene, ptr %sc2, i64 0, i32 0, i32 5
  %c2_oz_p = getelementptr %struct.PbrtScene, ptr %sc2, i64 0, i32 0, i32 15, i32 2
  %c2_sw0 = load float, ptr %c2_sw0_p, align 4
  %c2_sw1 = load float, ptr %c2_sw1_p, align 4
  %c2_oz = load float, ptr %c2_oz_p, align 4
  %ok_sw0 = call i1 @__iss47_near(float %c2_sw0, float -0.25, float f0x358637BD)
  %ok_sw1 = call i1 @__iss47_near(float %c2_sw1, float 0.75, float f0x358637BD)
  %ok_oz = call i1 @__iss47_near(float %c2_oz, float 5.0, float f0x358637BD)
  %ok_sw_a = and i1 %ok_sw0, %ok_sw1
  %ok_sw = and i1 %ok_sw_a, %ok_oz
  call void @pbrt_scene_free(ptr %sc2)
  call void @pbrt_scene_free(ptr %sc)

  %a0 = and i1 %ok_esc, %ok_v2
  %a1 = and i1 %ok_pre, %ok_rcs
  %a2 = and i1 %ok_med, %ok_bil
  %a3 = and i1 %ok_lts, %ok_ax
  %a4 = and i1 %ok_imp, %ok_cv
  %b01 = and i1 %a0, %a1
  %b23 = and i1 %a2, %a3
  %b45 = and i1 %a4, %ok_sw
  %c01 = and i1 %b01, %b23
  %all_ok = and i1 %c01, %b45
  %ok_i = zext i1 %all_ok to i32
  call void @lml_test_record(ptr @n_iss47, i32 %ok_i)
  br label %cleanup

record_fail:
  call void @pbrt_scene_free(ptr %sc)
  call void @lml_test_record(ptr @n_iss47, i32 0)
  br label %cleanup

cleanup:
  %rm0 = call i32 @lml_fs_remove(ptr @p_iss47_main)
  %rm1 = call i32 @lml_fs_remove(ptr @p_iss47_imp)
  %rm2 = call i32 @lml_fs_remove(ptr @p_iss47_pfm)
  %rm3 = call i32 @lml_fs_remove(ptr @p_iss47_nowb)
  ret void
}

; ============================================================================
; ISS-51 / ISS-52: BVH NaN ray reject & HairBxDF unclamped reflectance parity
; ============================================================================
@n_iss51_52 = private unnamed_addr constant [21 x i8] c"parity/iss51_52_misc\00", align 1
declare i32 @pbrt_bvh_intersect_p(ptr readonly captures(none), %struct.Vec3f, %struct.Vec3f, float) nounwind
declare i32 @pbrt_bvh_build_all(ptr, ptr, i32, ptr, i32, ptr, i32) nounwind
declare void @pbrt_bvh_free(ptr) nounwind

define internal void @test_iss51_iss52_parity() nounwind {
entry:
  %bvh = alloca [1024 x i8], align 16
  %si = alloca [512 x i8], align 16
  %sh = alloca [256 x i8], align 16
  call void @llvm.memset.p0.i64(ptr %bvh, i8 0, i64 1024, i1 false)
  call void @llvm.memset.p0.i64(ptr %si, i8 0, i64 512, i1 false)
  call void @llvm.memset.p0.i64(ptr %sh, i8 0, i64 256, i1 false)

  ; Build minimal sphere BVH (shape kind=0 sphere, radius=1 at origin)
  ; Use scene build via pbrt_scene_build_string? Simpler: call existing pbrt_bvh_intersect_p on empty/NaN
  %nan_f = fdiv float 0.0, 0.0
  %ro_ok = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -5.0)
  %rd_ok = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %rd_nan = call %struct.Vec3f @pbrt_vec3_make(float %nan_f, float 0.0, float 1.0)
  %ro_nan = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float %nan_f, float -5.0)

  ; Test BVH NaN early-reject on a real 1-triangle mesh BVH
  %pts = alloca [3 x %struct.Vec3f], align 16
  %idx = alloca [3 x i32], align 4
  %mesh = alloca [256 x i8], align 16
  call void @llvm.memset.p0.i64(ptr %mesh, i8 0, i64 256, i1 false)
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float 0.0)
  %p1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float -1.0, float 0.0)
  %p2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  store %struct.Vec3f %p0, ptr %pts, align 4
  %pts1 = getelementptr %struct.Vec3f, ptr %pts, i64 1
  %pts2 = getelementptr %struct.Vec3f, ptr %pts, i64 2
  store %struct.Vec3f %p1, ptr %pts1, align 4
  store %struct.Vec3f %p2, ptr %pts2, align 4
  store i32 0, ptr %idx, align 4
  %idx1 = getelementptr i32, ptr %idx, i64 1
  %idx2 = getelementptr i32, ptr %idx, i64 2
  store i32 1, ptr %idx1, align 4
  store i32 2, ptr %idx2, align 4
  ; PbrtTriMesh layout: { i32 n_verts, i32 n_tris, ptr P, ptr N, ptr UV, ptr idx, i32 mat, i32 light, i32, i32 med_in, i32 med_out }
  store i32 3, ptr %mesh, align 4
  %m_nt = getelementptr i8, ptr %mesh, i64 4
  store i32 1, ptr %m_nt, align 4
  %m_p = getelementptr i8, ptr %mesh, i64 8
  store ptr %pts, ptr %m_p, align 8
  %m_idx = getelementptr i8, ptr %mesh, i64 32
  store ptr %idx, ptr %m_idx, align 8
  %m_al = getelementptr i8, ptr %mesh, i64 44
  store i32 -1, ptr %m_al, align 4
  %m_mi = getelementptr i8, ptr %mesh, i64 52
  store i32 -1, ptr %m_mi, align 4
  %m_mo = getelementptr i8, ptr %mesh, i64 56
  store i32 -1, ptr %m_mo, align 4

  %bok = call i32 @pbrt_bvh_build_all(ptr %bvh, ptr %mesh, i32 1, ptr null, i32 0, ptr null, i32 0)
  %hit_ok = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro_ok, %struct.Vec3f %rd_ok, float 100.0)
  %hit_nan_d = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro_ok, %struct.Vec3f %rd_nan, float 100.0)
  %hit_nan_o = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro_nan, %struct.Vec3f %rd_ok, float 100.0)
  %hit_nan_t = call i32 @pbrt_bvh_intersect_p(ptr %bvh, %struct.Vec3f %ro_ok, %struct.Vec3f %rd_ok, float %nan_f)
  %hit_ci_ok = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro_ok, %struct.Vec3f %rd_ok, float 100.0, ptr %si)
  %hit_ci_nd = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %ro_ok, %struct.Vec3f %rd_nan, float 100.0, ptr %si)
  call void @pbrt_bvh_free(ptr %bvh)

  %b0 = icmp ne i32 %bok, 0
  %b1 = icmp ne i32 %hit_ok, 0
  %b2 = icmp eq i32 %hit_nan_d, 0
  %b3 = icmp eq i32 %hit_nan_o, 0
  %b4 = icmp eq i32 %hit_nan_t, 0
  %b5 = icmp ne i32 %hit_ci_ok, 0
  %b6 = icmp eq i32 %hit_ci_nd, 0
  %a0 = and i1 %b0, %b1
  %a1 = and i1 %b2, %b3
  %a2 = and i1 %b4, %b5
  %a3 = and i1 %a0, %a1
  %a4 = and i1 %a2, %b6
  %all_ok = and i1 %a3, %a4
  %ok_i = zext i1 %all_ok to i32
  call void @lml_test_record(ptr @n_iss51_52, i32 %ok_i)
  ret void
}

; ============================================================================
; ISS-36: NanoVDBMedium MajorantGrid 8-corner worldToIndexF regression test
; ============================================================================
%struct.PbrtNanoVDBGrid = type { ptr, i64, i64, i32, i32, i32, float, [9 x float], [3 x float], i64, ptr, i32, i32 }
@n_iss36 = private unnamed_addr constant [32 x i8] c"parity/nanovdb_majorant_8corner\00", align 1
@s_iss36_dens = private unnamed_addr constant [8 x i8] c"density\00", align 1
declare ptr @lml_alloc_zero(i64) nounwind
declare i32 @pbrt_nanovdb_read_mem(ptr, i64, ptr, ptr) nounwind
declare void @pbrt_nanovdb_free(ptr) nounwind
declare %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr) nounwind memory(read)
declare void @pbrt_medium_build_majorant(ptr) nounwind
declare float @pbrt_nanovdb_sample_trilinear_world(ptr, %struct.Vec3f) nounwind
declare i64 @pbrt_nanovdb_string_hash(ptr) nounwind memory(read)

define internal void @iss36_wr_i32(ptr %base, i64 %off, i32 %val) nounwind alwaysinline {
entry:
  %p = getelementptr i8, ptr %base, i64 %off
  store i32 %val, ptr %p, align 1
  ret void
}

define internal void @iss36_wr_i64(ptr %base, i64 %off, i64 %val) nounwind alwaysinline {
entry:
  %p = getelementptr i8, ptr %base, i64 %off
  store i64 %val, ptr %p, align 1
  ret void
}

; Checks a single NanoVDB affine Map case (mode 0 = neg scale, mode 1 = 45deg Z rot + neg Z scale).
; Builds an uncompressed single-grid NanoVDB buffer using raw i32/i64 bit patterns so it is
; layout-identical in both FP32 and FP64 builds.
define internal i1 @check_iss36_case(i32 %mode) nounwind {
entry:
  %grid = alloca %struct.PbrtNanoVDBGrid, align 8
  %med = alloca %struct.PbrtMedium, align 32
  ; File header: 16B seg hdr + 176B metadata + 8B "density\0" = 200B
  ; Grid size: 672 (Grid) + 64 (Tree) + 64 (Root) + 32 (1 tile) + 270400 (Upper) + 33856 (Lower) + 2144 (Leaf) = 307232B
  ; Total file size: 200 + 307232 = 307432B
  %buf = call ptr @lml_alloc_zero(i64 307432)
  %buf_ok = icmp ne ptr %buf, null
  br i1 %buf_ok, label %init_hdr, label %fail_early

fail_early:
  ret i1 false

init_hdr:
  ; Segment header (offset 0)
  call void @iss36_wr_i64(ptr %buf, i64 0, i64 u0x304244566F6E614E) ; "NanoVDB0"
  call void @iss36_wr_i32(ptr %buf, i64 8, i32 67108864) ; version 32.0.0 (32 << 21)
  call void @iss36_wr_i32(ptr %buf, i64 12, i32 1) ; gridCount=1, codec=0
  ; Metadata (offset 16, 176B)
  call void @iss36_wr_i64(ptr %buf, i64 16, i64 307232) ; gridSize
  call void @iss36_wr_i64(ptr %buf, i64 24, i64 307232) ; fileSize
  %hash = call i64 @pbrt_nanovdb_string_hash(ptr @s_iss36_dens)
  call void @iss36_wr_i64(ptr %buf, i64 32, i64 %hash)
  call void @iss36_wr_i32(ptr %buf, i64 152, i32 8) ; nameSize = 8
  ; Grid name at offset 192
  %np = getelementptr i8, ptr %buf, i64 192
  call void @llvm.memcpy.p0.p0.i64(ptr %np, ptr @s_iss36_dens, i64 8, i1 false)

  ; GridData starts at offset 200
  %g = getelementptr i8, ptr %buf, i64 200
  call void @iss36_wr_i64(ptr %g, i64 0, i64 u0x304244566F6E614E) ; "NanoVDB0"
  call void @iss36_wr_i32(ptr %g, i64 16, i32 67108864)
  call void @iss36_wr_i32(ptr %g, i64 20, i32 6) ; HasBBox | HasMinMax
  call void @iss36_wr_i32(ptr %g, i64 28, i32 1) ; gridCount = 1
  call void @iss36_wr_i64(ptr %g, i64 32, i64 307232)
  %gnp = getelementptr i8, ptr %g, i64 40
  call void @llvm.memcpy.p0.p0.i64(ptr %gnp, ptr @s_iss36_dens, i64 8, i1 false)
  call void @iss36_wr_i32(ptr %g, i64 632, i32 2) ; FogVolume
  call void @iss36_wr_i32(ptr %g, i64 636, i32 1) ; Float

  %is_rot = icmp ne i32 %mode, 0
  br i1 %is_rot, label %map_rot, label %map_neg

map_neg:
  ; mMatF (296), mInvMatF (332), mVecF (368), mTaperF (380)
  call void @iss36_wr_i32(ptr %g, i64 296, i32 u0xBF000000)
  call void @iss36_wr_i32(ptr %g, i64 312, i32 u0xBF000000)
  call void @iss36_wr_i32(ptr %g, i64 328, i32 u0xBF000000)
  call void @iss36_wr_i32(ptr %g, i64 332, i32 u0xC0000000)
  call void @iss36_wr_i32(ptr %g, i64 348, i32 u0xC0000000)
  call void @iss36_wr_i32(ptr %g, i64 364, i32 u0xC0000000)
  call void @iss36_wr_i32(ptr %g, i64 368, i32 u0x40800000)
  call void @iss36_wr_i32(ptr %g, i64 372, i32 u0x40800000)
  call void @iss36_wr_i32(ptr %g, i64 376, i32 u0x40800000)
  call void @iss36_wr_i32(ptr %g, i64 380, i32 u0x3F800000)
  ; mMatD (384), mInvMatD (456), mVecD (528), mTaperD (552)
  call void @iss36_wr_i64(ptr %g, i64 384, i64 u0xBFE0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 416, i64 u0xBFE0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 448, i64 u0xBFE0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 456, i64 u0xC000000000000000)
  call void @iss36_wr_i64(ptr %g, i64 488, i64 u0xC000000000000000)
  call void @iss36_wr_i64(ptr %g, i64 520, i64 u0xC000000000000000)
  call void @iss36_wr_i64(ptr %g, i64 528, i64 u0x4010000000000000)
  call void @iss36_wr_i64(ptr %g, i64 536, i64 u0x4010000000000000)
  call void @iss36_wr_i64(ptr %g, i64 544, i64 u0x4010000000000000)
  call void @iss36_wr_i64(ptr %g, i64 552, i64 u0x3FF0000000000000)
  ; mWorldBBox [0.5, 0.5, 0.5] .. [4.0, 4.0, 4.0]
  call void @iss36_wr_i64(ptr %g, i64 560, i64 u0x3FE0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 568, i64 u0x3FE0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 576, i64 u0x3FE0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 584, i64 u0x4010000000000000)
  call void @iss36_wr_i64(ptr %g, i64 592, i64 u0x4010000000000000)
  call void @iss36_wr_i64(ptr %g, i64 600, i64 u0x4010000000000000)
  br label %init_tree

map_rot:
  ; 45-deg Z rot + neg Z scale: mMatF (296), mInvMatF (332), mVecF (368), mTaperF (380)
  call void @iss36_wr_i32(ptr %g, i64 296, i32 u0x3EB504F3)
  call void @iss36_wr_i32(ptr %g, i64 300, i32 u0xBEB504F3)
  call void @iss36_wr_i32(ptr %g, i64 308, i32 u0x3EB504F3)
  call void @iss36_wr_i32(ptr %g, i64 312, i32 u0x3EB504F3)
  call void @iss36_wr_i32(ptr %g, i64 328, i32 u0xBF000000)
  call void @iss36_wr_i32(ptr %g, i64 332, i32 u0x3FB504F3)
  call void @iss36_wr_i32(ptr %g, i64 336, i32 u0x3FB504F3)
  call void @iss36_wr_i32(ptr %g, i64 344, i32 u0xBFB504F3)
  call void @iss36_wr_i32(ptr %g, i64 348, i32 u0x3FB504F3)
  call void @iss36_wr_i32(ptr %g, i64 364, i32 u0xC0000000)
  call void @iss36_wr_i32(ptr %g, i64 368, i32 u0x3F800000)
  call void @iss36_wr_i32(ptr %g, i64 372, i32 u0xC0000000)
  call void @iss36_wr_i32(ptr %g, i64 376, i32 u0x40A00000)
  call void @iss36_wr_i32(ptr %g, i64 380, i32 u0x3F800000)
  ; mMatD (384), mInvMatD (456), mVecD (528), mTaperD (552)
  call void @iss36_wr_i64(ptr %g, i64 384, i64 u0x3FD6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 392, i64 u0xBFD6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 408, i64 u0x3FD6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 416, i64 u0x3FD6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 448, i64 u0xBFE0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 456, i64 u0x3FF6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 464, i64 u0x3FF6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 480, i64 u0xBFF6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 488, i64 u0x3FF6A09E667F3BCD)
  call void @iss36_wr_i64(ptr %g, i64 520, i64 u0xC000000000000000)
  call void @iss36_wr_i64(ptr %g, i64 528, i64 u0x3FF0000000000000)
  call void @iss36_wr_i64(ptr %g, i64 536, i64 u0xC000000000000000)
  call void @iss36_wr_i64(ptr %g, i64 544, i64 u0x4014000000000000)
  call void @iss36_wr_i64(ptr %g, i64 552, i64 u0x3FF0000000000000)
  ; mWorldBBox (8-corner bbox of [0..7]^3)
  call void @iss36_wr_i64(ptr %g, i64 560, i64 u0xBFF79915335EA8A6)
  call void @iss36_wr_i64(ptr %g, i64 568, i64 u0xC000000000000000)
  call void @iss36_wr_i64(ptr %g, i64 576, i64 u0x3FF8000000000000)
  call void @iss36_wr_i64(ptr %g, i64 584, i64 u0x400BCC8A99AF5453)
  call void @iss36_wr_i64(ptr %g, i64 592, i64 u0x40079915335EA8A6)
  call void @iss36_wr_i64(ptr %g, i64 600, i64 u0x4014000000000000)
  br label %init_tree

init_tree:
  ; TreeData at g+672, Root at g+736, Upper at g+832, Lower at g+271232, Leaf at g+305088
  call void @iss36_wr_i64(ptr %g, i64 696, i64 64) ; root offset from tree
  call void @iss36_wr_i64(ptr %g, i64 728, i64 5) ; active voxel count
  ; RootData at g+736
  call void @iss36_wr_i32(ptr %g, i64 748, i32 7)
  call void @iss36_wr_i32(ptr %g, i64 752, i32 7)
  call void @iss36_wr_i32(ptr %g, i64 756, i32 7)
  call void @iss36_wr_i32(ptr %g, i64 760, i32 1) ; table_size = 1
  call void @iss36_wr_i32(ptr %g, i64 772, i32 u0x41000000) ; max = 8.0
  ; Root tile 0 at g+800
  call void @iss36_wr_i64(ptr %g, i64 808, i64 96) ; upper - root = 832 - 736
  ; Upper at g+832
  call void @iss36_wr_i64(ptr %g, i64 4960, i64 1) ; child mask bit 0 (832 + 4128)
  call void @iss36_wr_i32(ptr %g, i64 9060, i32 u0x41000000) ; max (832 + 8228)
  call void @iss36_wr_i64(ptr %g, i64 9088, i64 270400) ; lower - upper
  ; Lower at g+271232
  call void @iss36_wr_i64(ptr %g, i64 271776, i64 1) ; child mask bit 0 (271232 + 544)
  call void @iss36_wr_i32(ptr %g, i64 272292, i32 u0x41000000) ; max (271232 + 1060)
  call void @iss36_wr_i64(ptr %g, i64 272320, i64 33856) ; leaf - lower
  ; Leaf at g+305088 (values at g+305184)
  call void @iss36_wr_i32(ptr %g, i64 305172, i32 u0x41000000) ; leaf max = 8.0 (305088 + 84)
  ; (0,0,0)=0.5, (1,2,3)=5.0, (6,1,5)=7.0, (0,7,0)=3.0, (7,7,7)=8.0
  ; linear offsets: 0, 83*4=332, 397*4=1588, 56*4=224, 511*4=2044
  call void @iss36_wr_i32(ptr %g, i64 305184, i32 u0x3F000000)
  call void @iss36_wr_i32(ptr %g, i64 305408, i32 u0x40400000)
  call void @iss36_wr_i32(ptr %g, i64 305516, i32 u0x40A00000)
  call void @iss36_wr_i32(ptr %g, i64 306772, i32 u0x40E00000)
  call void @iss36_wr_i32(ptr %g, i64 307228, i32 u0x41000000)

  %rc = call i32 @pbrt_nanovdb_read_mem(ptr %buf, i64 307432, ptr @s_iss36_dens, ptr %grid)
  call void @lml_free(ptr %buf)
  %rd_ok = icmp eq i32 %rc, 1
  br i1 %rd_ok, label %build, label %fail_early

build:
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
  %wb = call %struct.Bounds3f @pbrt_nanovdb_world_bounds_f32(ptr %grid)
  store %struct.Bounds3f %wb, ptr %m_b, align 4
  store float 1.0, ptr %m_sc, align 4
  store ptr %grid, ptr %m_dg, align 8
  call void @pbrt_medium_build_majorant(ptr %med)
  %mg = load ptr, ptr %m_mg, align 8
  %mg_ok = icmp ne ptr %mg, null
  br i1 %mg_ok, label %scan_max, label %fail_free

scan_max:
  br label %s_loop

s_loop:
  %idx = phi i64 [ 0, %scan_max ], [ %idx1, %s_loop ]
  %mx = phi float [ 0.0, %scan_max ], [ %mx1, %s_loop ]
  %cp = getelementptr float, ptr %mg, i64 %idx
  %cv = load float, ptr %cp, align 4
  %gt = fcmp ogt float %cv, %mx
  %mx1 = select i1 %gt, float %cv, float %mx
  %idx1 = add i64 %idx, 1
  %more = icmp slt i64 %idx1, 262144
  br i1 %more, label %s_loop, label %chk_samples

chk_samples:
  %ok_peak = fcmp oge float %mx1, f0x40FFF7CF
  ; Extract bounds for cell lookup at sampled points inside the grid
  %bp0 = extractvalue %struct.Bounds3f %wb, 0
  %bp1 = extractvalue %struct.Bounds3f %wb, 1
  %bx0 = extractvalue %struct.Vec3f %bp0, 0
  %by0 = extractvalue %struct.Vec3f %bp0, 1
  %bz0 = extractvalue %struct.Vec3f %bp0, 2
  %bx1 = extractvalue %struct.Vec3f %bp1, 0
  %by1 = extractvalue %struct.Vec3f %bp1, 1
  %bz1 = extractvalue %struct.Vec3f %bp1, 2
  %dx = fsub float %bx1, %bx0
  %dy = fsub float %by1, %by0
  %dz = fsub float %bz1, %bz0
  br label %pt_loop

pt_loop:
  %pi = phi i32 [ 0, %chk_samples ], [ %pi1, %pt_loop ]
  %all_le = phi i1 [ %ok_peak, %chk_samples ], [ %all_le1, %pt_loop ]
  %ix_i = and i32 %pi, 7
  %iy_s = lshr i32 %pi, 3
  %iy_i = and i32 %iy_s, 7
  %iz_i = lshr i32 %pi, 6
  %ix_f = sitofp i32 %ix_i to float
  %iy_f = sitofp i32 %iy_i to float
  %iz_f = sitofp i32 %iz_i to float
  %fx_p = fadd float %ix_f, 0.5
  %fy_p = fadd float %iy_f, 0.5
  %fz_p = fadd float %iz_f, 0.5
  %u = fdiv float %fx_p, 8.0
  %v = fdiv float %fy_p, 8.0
  %w = fdiv float %fz_p, 8.0
  %ux = fmul float %u, %dx
  %vy = fmul float %v, %dy
  %wz = fmul float %w, %dz
  %px = fadd float %bx0, %ux
  %py = fadd float %by0, %vy
  %pz = fadd float %bz0, %wz
  %pt = call %struct.Vec3f @pbrt_vec3_make(float %px, float %py, float %pz)
  %sv = call float @pbrt_nanovdb_sample_trilinear_world(ptr %grid, %struct.Vec3f %pt)
  ; Map (u,v,w) to 64x64x64 majorant cell index
  %cx_f = fmul float %u, 64.0
  %cy_f = fmul float %v, 64.0
  %cz_f = fmul float %w, 64.0
  %cx = fptosi float %cx_f to i32
  %cy = fptosi float %cy_f to i32
  %cz = fptosi float %cz_f to i32
  %cz_sh = shl i32 %cz, 12
  %cy_sh = shl i32 %cy, 6
  %czy = or i32 %cz_sh, %cy_sh
  %cidx = or i32 %czy, %cx
  %cidx64 = zext i32 %cidx to i64
  %mcp = getelementptr float, ptr %mg, i64 %cidx64
  %mcv = load float, ptr %mcp, align 4
  %mcv_tol = fadd float %mcv, f0x3A83126F
  %le_ok = fcmp ole float %sv, %mcv_tol
  %all_le1 = and i1 %all_le, %le_ok
  %pi1 = add i32 %pi, 1
  %pmore = icmp slt i32 %pi1, 512
  br i1 %pmore, label %pt_loop, label %done_ok

done_ok:
  call void @lml_free(ptr %mg)
  call void @pbrt_nanovdb_free(ptr %grid)
  ret i1 %all_le1

fail_free:
  call void @pbrt_nanovdb_free(ptr %grid)
  ret i1 false
}

define internal void @test_nanovdb_majorant_8corner_iss36() nounwind {
entry:
  %ok0 = call i1 @check_iss36_case(i32 0)
  %ok1 = call i1 @check_iss36_case(i32 1)
  %ok = and i1 %ok0, %ok1
  %ok_i = zext i1 %ok to i32
  call void @lml_test_record(ptr @n_iss36, i32 %ok_i)
  ret void
}

; ============================================================================
; ISS-37: ImageInfiniteLight "illuminance" 4*Pi solid angle & zero-image guard
; ============================================================================
@n_iss37 = private unnamed_addr constant [29 x i8] c"parity/iss37_inf_illuminance\00", align 1
@p_iss37_unif = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss37_unif.pfm\00", align 1
@p_iss37_zero = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss37_zero.pfm\00", align 1
@p_iss37_sc = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss37_sc.pbrt\00\00", align 1
@s_iss37_sc = private unnamed_addr constant [300 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0ALightSource \22infinite\22 \22float illuminance\22 10\0ALightSource \22infinite\22 \22string filename\22 \22iss37_unif.pfm\22 \22float illuminance\22 10\0ALightSource \22infinite\22 \22string filename\22 \22iss37_zero.pfm\22 \22float illuminance\22 10\0A\00", align 1
declare i32 @pbrt_image_write(ptr, ptr) nounwind
declare void @pbrt_image_set_channel(ptr, i32, i32, i32, float) nounwind

define internal void @test_iss37_infinite_illuminance() nounwind {
entry:
  %iu = alloca %struct.PbrtImage, align 8
  %iz = alloca %struct.PbrtImage, align 8
  %sc = alloca %struct.PbrtScene, align 16

  %rc0 = call i32 @lml_img_init(ptr %iu, i32 64, i32 64, i32 3, i32 2, i32 0)
  %rc1 = call i32 @lml_img_init(ptr %iz, i32 16, i32 16, i32 3, i32 2, i32 0)
  %ok_i0 = icmp ne i32 %rc0, 0
  %ok_i1 = icmp ne i32 %rc1, 0
  %ok_i = and i1 %ok_i0, %ok_i1
  br i1 %ok_i, label %fill_u, label %fail_early

fill_u:
  br label %fy_loop

fy_loop:
  %y = phi i32 [ 0, %fill_u ], [ %y1, %fy_next ]
  %yd = icmp sge i32 %y, 64
  br i1 %yd, label %write_files, label %fx_loop

fx_loop:
  %x = phi i32 [ 0, %fy_loop ], [ %x1, %fx_loop ]
  call void @pbrt_image_set_channel(ptr %iu, i32 %x, i32 %y, i32 0, float 1.0)
  call void @pbrt_image_set_channel(ptr %iu, i32 %x, i32 %y, i32 1, float 1.0)
  call void @pbrt_image_set_channel(ptr %iu, i32 %x, i32 %y, i32 2, float 1.0)
  %x1 = add i32 %x, 1
  %xd = icmp slt i32 %x1, 64
  br i1 %xd, label %fx_loop, label %fy_next

fy_next:
  %y1 = add i32 %y, 1
  br label %fy_loop

write_files:
  %w0 = call i32 @pbrt_image_write(ptr @p_iss37_unif, ptr %iu)
  %w1 = call i32 @pbrt_image_write(ptr @p_iss37_zero, ptr %iz)
  call void @lml_img_free(ptr %iu)
  call void @lml_img_free(ptr %iz)
  %ws = call i32 @test_write_scene(ptr @p_iss37_sc, ptr @s_iss37_sc)
  %w_ok0 = icmp ne i32 %w0, 0
  %w_ok1 = icmp ne i32 %w1, 0
  %w_oks = icmp ne i32 %ws, 0
  %w_01 = and i1 %w_ok0, %w_ok1
  %w_all = and i1 %w_01, %w_oks
  br i1 %w_all, label %parse, label %fail_rm

parse:
  call void @pbrt_scene_init(ptr %sc)
  %prc = call i32 @pbrt_parse_scene_file(ptr @p_iss37_sc, ptr %sc)
  %rm0 = call i32 @lml_fs_remove(ptr @p_iss37_unif)
  %rm1 = call i32 @lml_fs_remove(ptr @p_iss37_zero)
  %rms = call i32 @lml_fs_remove(ptr @p_iss37_sc)
  %p_ok = icmp ne i32 %prc, 0
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nl = load i32, ptr %nl_p, align 4
  %has3 = icmp sge i32 %nl, 3
  %both_ok = and i1 %p_ok, %has3
  br i1 %both_ok, label %check, label %fail_sc

check:
  %lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lts = load ptr, ptr %lts_p, align 8
  %l0 = getelementptr %struct.PbrtLight, ptr %lts, i64 0
  %l1 = getelementptr %struct.PbrtLight, ptr %lts, i64 1
  %l2 = getelementptr %struct.PbrtLight, ptr %lts, i64 2
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lam = extractvalue %struct.SampledWavelengths %swl, 0
  %up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %le0 = call <4 x float> @pbrt_light_le(ptr %l0, %struct.Vec3f %up, <4 x float> %lam)
  %le1 = call <4 x float> @pbrt_light_le(ptr %l1, %struct.Vec3f %up, <4 x float> %lam)
  %le2 = call <4 x float> @pbrt_light_le(ptr %l2, %struct.Vec3f %up, <4 x float> %lam)
  %r0 = extractelement <4 x float> %le0, i32 0
  %r1 = extractelement <4 x float> %le1, i32 0
  %r2 = extractelement <4 x float> %le2, i32 0
  %pos0 = fcmp ogt float %r0, 0.0
  %rat = fdiv float %r1, %r0
  %ok_rat = call i1 @approx_f(float %rat, float 1.0, float f0x3C23D70A) ; 0.01
  %ok_z = fcmp oeq float %r2, 0.0
  %a0 = and i1 %pos0, %ok_rat
  %all_ok = and i1 %a0, %ok_z
  call void @pbrt_scene_free(ptr %sc)
  %ok_val = zext i1 %all_ok to i32
  call void @lml_test_record(ptr @n_iss37, i32 %ok_val)
  ret void

fail_sc:
  call void @pbrt_scene_free(ptr %sc)
  call void @lml_test_record(ptr @n_iss37, i32 0)
  ret void

fail_rm:
  %frm0 = call i32 @lml_fs_remove(ptr @p_iss37_unif)
  %frm1 = call i32 @lml_fs_remove(ptr @p_iss37_zero)
  %frms = call i32 @lml_fs_remove(ptr @p_iss37_sc)
  call void @lml_test_record(ptr @n_iss37, i32 0)
  ret void

fail_early:
  call void @lml_test_record(ptr @n_iss37, i32 0)
  ret void
}

; ============================================================================
; ISS-56: Textured AreaLightSource "diffuse" "string filename" + ISS-37 checks
; ============================================================================
%struct.LmlExrMeta56 = type { i32, i32, [4 x i32], [4 x i32], [8 x i32], i32, i32, i32 }

@n_iss56_tri = private unnamed_addr constant [25 x i8] c"parity/iss56_area_tri_uv\00", align 1
@n_iss56_sh = private unnamed_addr constant [25 x i8] c"parity/iss56_area_shapes\00", align 1
@n_iss56_aces = private unnamed_addr constant [29 x i8] c"parity/iss56_area_aces_iss37\00", align 1
@n_iss56_pwr = private unnamed_addr constant [34 x i8] c"parity/iss56_area_power_and_black\00", align 1
@n_iss56_rej = private unnamed_addr constant [33 x i8] c"parity/iss56_area_reject_invalid\00", align 1

@p_iss56_quad = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss56_quad.pfm\00", align 1
@p_iss56_unif = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss56_unif.pfm\00", align 1
@p_iss56_black = private unnamed_addr constant [31 x i8] c"build/test_tmp/iss56_black.pfm\00", align 1
@p_iss56_aces = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss56_aces.exr\00", align 1
@p_iss56_nan = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss56_nan.pfm\00", align 1
@p_iss56_inf = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss56_inf.pfm\00", align 1
@p_iss56_gray = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss56_gray.pfm\00", align 1
@p_iss56_sc = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss56_sc.pbrt\00", align 1

@s_iss56_tri = private unnamed_addr constant [328 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_quad.pfm\22 \22bool twosided\22 true\0AShape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 0 2 3 ] \22point3 P\22 [ 0 0 0 2 0 0 2 2 0 0 2 0 ] \22point2 uv\22 [ 0 0 1 0 1 1 0 1 ]\0AAttributeEnd\0A\00", align 1
@s_iss56_shapes = private unnamed_addr constant [434 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_quad.pfm\22\0AShape \22disk\22 \22float radius\22 1 \22float z\22 2\0AAttributeEnd\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_quad.pfm\22\0AShape \22bilinearmesh\22 \22integer indices\22 [ 0 1 2 3 ] \22point3 P\22 [ 0 0 0 2 0 0 0 2 0 2 2 0 ] \22point2 uv\22 [ 0 0 1 0 0 1 1 1 ]\0AAttributeEnd\0A\00", align 1
@s_iss56_aces = private unnamed_addr constant [309 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AColorSpace \22srgb\22\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_aces.exr\22\0AShape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 ] \22point3 P\22 [ 0 0 0 2 0 0 0 2 0 ] \22point2 uv\22 [ 0 0 1 0 0 1 ]\0AAttributeEnd\0A\00", align 1
@s_iss56_power = private unnamed_addr constant [701 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_unif.pfm\22 \22float power\22 100\0AShape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 ] \22point3 P\22 [ 0 0 0 2 0 0 0 2 0 ] \22point2 uv\22 [ 0 0 1 0 0 1 ]\0AAttributeEnd\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_black.pfm\22 \22float power\22 10\0AShape \22trianglemesh\22 \22integer indices\22 [ 0 1 2 ] \22point3 P\22 [ 4 0 0 6 0 0 4 2 0 ] \22point2 uv\22 [ 0 0 1 0 0 1 ]\0AAttributeEnd\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_quad.pfm\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [ 1 1 1 ]\0AShape \22disk\22 \22float radius\22 1 \22float z\22 4\0AAttributeEnd\0A\00", align 1
@s_iss56_bad_nan = private unnamed_addr constant [182 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_nan.pfm\22\0AShape \22disk\22 \22float radius\22 1\0A\00", align 1
@s_iss56_bad_inf = private unnamed_addr constant [182 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_inf.pfm\22\0AShape \22disk\22 \22float radius\22 1\0A\00", align 1
@s_iss56_bad_both = private unnamed_addr constant [201 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22rgb L\22 [ 1 1 1 ] \22string filename\22 \22iss56_unif.pfm\22\0AShape \22disk\22 \22float radius\22 1\0A\00", align 1
@s_iss56_bad_gray = private unnamed_addr constant [183 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_gray.pfm\22\0AShape \22disk\22 \22float radius\22 1\0A\00", align 1
@s_iss56_bad_miss = private unnamed_addr constant [197 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_does_not_exist_xyz.pfm\22\0AShape \22disk\22 \22float radius\22 1\0A\00", align 1

@b_iss56_nan = private unnamed_addr constant [24 x i8] c"PF\0A1 1\0A-1.0\0A\00\00\C0\7F\00\00\00\00\00\00\00\00", align 1
@b_iss56_inf = private unnamed_addr constant [24 x i8] c"PF\0A1 1\0A-1.0\0A\00\00\80\7F\00\00\00\00\00\00\00\00", align 1
@b_iss56_gray = private unnamed_addr constant [16 x i8] c"Pf\0A1 1\0A-1.0\0A\00\00\80?", align 1

declare i32 @pbrt_image_write_meta(ptr, ptr, ptr) nounwind
declare float @pbrt_image_get_channel(ptr noalias captures(none), i32, i32, i32, i32) nounwind memory(read)
declare %struct.Vec3f @pbrt_image_bilerp_rgb(ptr noalias captures(none), float, float, i32) nounwind memory(read)
declare i32 @pbrt_image_has_nonfinite(ptr readonly captures(none)) nounwind memory(read)
declare ptr @pbrt_colorspace_srgb() nounwind memory(none)
declare ptr @pbrt_colorspace_for_image(i32) nounwind memory(none)
declare float @pbrt_colorspace_illuminant_photometric(ptr readonly captures(none)) nounwind memory(read)
declare <4 x float> @pbrt_illuminant_in_space(ptr captures(none), %struct.Vec3f, <4 x float>) nounwind memory(read)
declare <4 x float> @pbrt_light_area_l(ptr, %struct.Vec3f, %struct.Vec2f, %struct.Vec3f, <4 x float>) nounwind memory(read)
declare <4 x float> @pbrt_light_phi(ptr captures(none), <4 x float>) nounwind memory(read)
declare void @pbrt_light_sampler_init(ptr, i32, ptr, i32, ptr) nounwind
declare void @pbrt_light_sampler_free(ptr) nounwind

define internal i1 @iss56_approx_rel(float %got, float %exp, float %rel_tol) nounwind memory(none) {
entry:
  %d = fsub float %got, %exp
  %ad = call float @llvm.fabs.f32(float %d)
  %ae = call float @llvm.fabs.f32(float %exp)
  %lim0 = fmul float %ae, %rel_tol
  %lim = fadd float %lim0, f0x358637BD
  %ok = fcmp ole float %ad, %lim
  ret i1 %ok
}

define internal i1 @iss56_vec4_rel_ok(<4 x float> %a, <4 x float> %b, float %rel_tol) nounwind memory(none) {
entry:
  %a0 = extractelement <4 x float> %a, i32 0
  %a1 = extractelement <4 x float> %a, i32 1
  %a2 = extractelement <4 x float> %a, i32 2
  %a3 = extractelement <4 x float> %a, i32 3
  %b0 = extractelement <4 x float> %b, i32 0
  %b1 = extractelement <4 x float> %b, i32 1
  %b2 = extractelement <4 x float> %b, i32 2
  %b3 = extractelement <4 x float> %b, i32 3
  %k0 = call i1 @iss56_approx_rel(float %a0, float %b0, float %rel_tol)
  %k1 = call i1 @iss56_approx_rel(float %a1, float %b1, float %rel_tol)
  %k2 = call i1 @iss56_approx_rel(float %a2, float %b2, float %rel_tol)
  %k3 = call i1 @iss56_approx_rel(float %a3, float %b3, float %rel_tol)
  %k01 = and i1 %k0, %k1
  %k23 = and i1 %k2, %k3
  %ok = and i1 %k01, %k23
  ret i1 %ok
}

define internal i1 @iss56_vec4_differs(<4 x float> %a, <4 x float> %b, float %tol) nounwind memory(none) {
entry:
  %ok = call i1 @iss56_vec4_rel_ok(<4 x float> %a, <4 x float> %b, float %tol)
  %diff = xor i1 %ok, true
  ret i1 %diff
}

define internal i1 @iss56_check_reject(ptr %scene_txt, i64 %len) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %ws = call i32 @pbrt_write_entire_file(ptr @p_iss56_sc, ptr %scene_txt, i64 %len)
  %w_ok = icmp ne i32 %ws, 0
  br i1 %w_ok, label %parse, label %fail
parse:
  call void @pbrt_scene_init(ptr %sc)
  %prc = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc, ptr %sc)
  call void @pbrt_scene_free(ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_iss56_sc)
  %rejected = icmp eq i32 %prc, 0
  ret i1 %rejected
fail:
  %rm2 = call i32 @lml_fs_remove(ptr @p_iss56_sc)
  ret i1 false
}

define internal void @iss56_rm_all() nounwind {
entry:
  %r0 = call i32 @lml_fs_remove(ptr @p_iss56_quad)
  %r1 = call i32 @lml_fs_remove(ptr @p_iss56_unif)
  %r2 = call i32 @lml_fs_remove(ptr @p_iss56_black)
  %r3 = call i32 @lml_fs_remove(ptr @p_iss56_aces)
  %r4 = call i32 @lml_fs_remove(ptr @p_iss56_nan)
  %r5 = call i32 @lml_fs_remove(ptr @p_iss56_inf)
  %r6 = call i32 @lml_fs_remove(ptr @p_iss56_gray)
  %r7 = call i32 @lml_fs_remove(ptr @p_iss56_sc)
  ret void
}

define internal void @test_textured_area_light_iss56() nounwind {
entry:
  %iq = alloca %struct.PbrtImage, align 8
  %iu = alloca %struct.PbrtImage, align 8
  %ib = alloca %struct.PbrtImage, align 8
  %ia = alloca %struct.PbrtImage, align 8
  %im_nf = alloca %struct.PbrtImage, align 8
  %md = alloca %struct.LmlExrMeta56, align 4
  %sc = alloca %struct.PbrtScene, align 16
  %ls_pow = alloca %struct.PbrtLightSampler, align 8
  %ls_bvh = alloca %struct.PbrtLightSampler, align 8
  %le = alloca %struct.LightLeSample, align 16
  %cust_cs = alloca %struct.RGBColorSpace, align 8
  %cust_illum = alloca [471 x float], align 4

  call void @pbrt_colorspace_init_builtins()
  %srgb = call ptr @pbrt_colorspace_srgb()
  %aces = call ptr @pbrt_colorspace_for_image(i32 4)
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lam = extractvalue %struct.SampledWavelengths %swl, 0
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)

  ; --- Prepare temporary images ---
  %c0 = call i32 @lml_img_init(ptr %iq, i32 2, i32 2, i32 3, i32 2, i32 0)
  %c1 = call i32 @lml_img_init(ptr %iu, i32 2, i32 2, i32 3, i32 2, i32 0)
  %c2 = call i32 @lml_img_init(ptr %ib, i32 2, i32 2, i32 3, i32 2, i32 0)
  %c3 = call i32 @lml_img_init(ptr %ia, i32 2, i32 2, i32 3, i32 2, i32 0)
  %ci0 = icmp ne i32 %c0, 0
  %ci1 = icmp ne i32 %c1, 0
  %ci2 = icmp ne i32 %c2, 0
  %ci3 = icmp ne i32 %c3, 0
  %ci01 = and i1 %ci0, %ci1
  %ci23 = and i1 %ci2, %ci3
  %ci_ok = and i1 %ci01, %ci23
  br i1 %ci_ok, label %fill_imgs, label %fail_all

fill_imgs:
  ; Quad: (0,0)=(1,0,0), (1,0)=(0,1,0), (0,1)=(0,0,1), (1,1)=(1,1,0)
  call void @pbrt_image_set_channel(ptr %iq, i32 0, i32 0, i32 0, float 1.0)
  call void @pbrt_image_set_channel(ptr %iq, i32 1, i32 0, i32 1, float 1.0)
  call void @pbrt_image_set_channel(ptr %iq, i32 0, i32 1, i32 2, float 1.0)
  call void @pbrt_image_set_channel(ptr %iq, i32 1, i32 1, i32 0, float 1.0)
  call void @pbrt_image_set_channel(ptr %iq, i32 1, i32 1, i32 1, float 1.0)
  br label %fill_loop

fill_loop:
  %fy = phi i32 [ 0, %fill_imgs ], [ %fy1, %fill_y_next ]
  %fy_d = icmp sge i32 %fy, 2
  br i1 %fy_d, label %write_imgs, label %fill_x

fill_x:
  %fx = phi i32 [ 0, %fill_loop ], [ %fx1, %fill_x ]
  call void @pbrt_image_set_channel(ptr %iu, i32 %fx, i32 %fy, i32 0, float 0.5)
  call void @pbrt_image_set_channel(ptr %iu, i32 %fx, i32 %fy, i32 1, float 0.25)
  call void @pbrt_image_set_channel(ptr %iu, i32 %fx, i32 %fy, i32 2, float 0.125)
  call void @pbrt_image_set_channel(ptr %ia, i32 %fx, i32 %fy, i32 0, float 1.0)
  call void @pbrt_image_set_channel(ptr %ia, i32 %fx, i32 %fy, i32 1, float 1.0)
  call void @pbrt_image_set_channel(ptr %ia, i32 %fx, i32 %fy, i32 2, float 1.0)
  %fx1 = add i32 %fx, 1
  %fx_m = icmp slt i32 %fx1, 2
  br i1 %fx_m, label %fill_x, label %fill_y_next

fill_y_next:
  %fy1 = add i32 %fy, 1
  br label %fill_loop

write_imgs:
  store %struct.LmlExrMeta56 zeroinitializer, ptr %md, align 4
  %md_f = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 0
  store i32 31, ptr %md_f, align 4
  %md_dw2 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 2, i64 2
  %md_dw3 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 2, i64 3
  %md_vw2 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 3, i64 2
  %md_vw3 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 3, i64 3
  store i32 1, ptr %md_dw2, align 4
  store i32 1, ptr %md_dw3, align 4
  store i32 1, ptr %md_vw2, align 4
  store i32 1, ptr %md_vw3, align 4
  ; ACES2065-1 chromaticities as raw IEEE-754 f32 bits (safe in both FP32 & FP64).
  %mc0 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 0
  %mc1 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 1
  %mc2 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 2
  %mc3 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 3
  %mc4 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 4
  %mc5 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 5
  %mc6 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 6
  %mc7 = getelementptr %struct.LmlExrMeta56, ptr %md, i64 0, i32 4, i64 7
  store i32 1060902221, ptr %mc0, align 4 ; 0.7347f (0x3F3C154D)
  store i32 1049089383, ptr %mc1, align 4 ; 0.2653f (0x3E87D567)
  store i32 0, ptr %mc2, align 4          ; 0.0f
  store i32 1065353216, ptr %mc3, align 4 ; 1.0f    (0x3F800000)
  store i32 953267991, ptr %mc4, align 4  ; 0.0001f (0x38D1B717)
  store i32 -1113738707, ptr %mc5, align 4 ; -0.077f (0xBD9DB22D)
  store i32 1050981182, ptr %mc6, align 4 ; 0.32168f (0x3EA4B33E)
  store i32 1051517717, ptr %mc7, align 4 ; 0.33767f (0x3EACE315)

  %wq = call i32 @pbrt_image_write(ptr @p_iss56_quad, ptr %iq)
  %wu = call i32 @pbrt_image_write(ptr @p_iss56_unif, ptr %iu)
  %wb = call i32 @pbrt_image_write(ptr @p_iss56_black, ptr %ib)
  %wa = call i32 @pbrt_image_write_meta(ptr @p_iss56_aces, ptr %ia, ptr %md)
  call void @lml_img_free(ptr %iq)
  call void @lml_img_free(ptr %iu)
  call void @lml_img_free(ptr %ib)
  call void @lml_img_free(ptr %ia)
  %wn = call i32 @pbrt_write_entire_file(ptr @p_iss56_nan, ptr @b_iss56_nan, i64 24)
  %wi = call i32 @pbrt_write_entire_file(ptr @p_iss56_inf, ptr @b_iss56_inf, i64 24)
  %wg = call i32 @pbrt_write_entire_file(ptr @p_iss56_gray, ptr @b_iss56_gray, i64 16)
  %w01 = and i32 %wq, %wu
  %w23 = and i32 %wb, %wa
  %w45 = and i32 %wn, %wi
  %w03 = and i32 %w01, %w23
  %w46 = and i32 %w45, %wg
  %w_all = and i32 %w03, %w46
  %w_ok = icmp ne i32 %w_all, 0
  br i1 %w_ok, label %t1_parse, label %fail_all

; --- Test 1: Textured trianglemesh (L, v-flip, SampleLi, SampleLe uv, Phi, samplers) ---
t1_parse:
  %t1_w = call i32 @test_write_scene(ptr @p_iss56_sc, ptr @s_iss56_tri)
  call void @pbrt_scene_init(ptr %sc)
  %t1_p = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc, ptr %sc)
  %t1_f = call i32 @pbrt_scene_finalize(ptr %sc)
  %t1_nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %t1_nl = load i32, ptr %t1_nl_p, align 4
  %t1_o0 = icmp ne i32 %t1_w, 0
  %t1_o1 = icmp ne i32 %t1_p, 0
  %t1_o2 = icmp ne i32 %t1_f, 0
  %t1_o3 = icmp eq i32 %t1_nl, 2
  %t1_01 = and i1 %t1_o0, %t1_o1
  %t1_23 = and i1 %t1_o2, %t1_o3
  %t1_ok_hdr = and i1 %t1_01, %t1_23
  br i1 %t1_ok_hdr, label %t1_check, label %t1_fail

t1_check:
  %t1_lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %t1_lts = load ptr, ptr %t1_lts_p, align 8
  %t1_mp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %t1_meshes = load ptr, ptr %t1_mp_p, align 8
  %t1_l0 = getelementptr %struct.PbrtLight, ptr %t1_lts, i64 0
  %t1_img_p = getelementptr %struct.PbrtLight, ptr %t1_l0, i64 0, i32 11
  %t1_img = load ptr, ptr %t1_img_p, align 8
  %t1_sc_p = getelementptr %struct.PbrtLight, ptr %t1_l0, i64 0, i32 3
  %t1_scale = load float, ptr %t1_sc_p, align 4
  %t1_area_p = getelementptr %struct.PbrtLight, ptr %t1_l0, i64 0, i32 6
  %t1_area = load float, ptr %t1_area_p, align 4
  %t1_has_img = icmp ne ptr %t1_img, null
  br i1 %t1_has_img, label %t1_eval, label %t1_fail

t1_eval:
  ; Check v-flip: uv=(0.25, 0.75) -> bilerp(0.25, 0.25) -> image pixel (0, 0).
  %uv00 = insertvalue %struct.Vec2f { float 0.25, float poison }, float 0.75, 1
  %uv01 = insertvalue %struct.Vec2f { float 0.25, float poison }, float 0.25, 1
  %uv10 = insertvalue %struct.Vec2f { float 0.75, float poison }, float 0.75, 1
  %uv11 = insertvalue %struct.Vec2f { float 0.75, float poison }, float 0.25, 1
  %L_00 = call <4 x float> @pbrt_light_area_l(ptr %t1_l0, %struct.Vec3f %nz, %struct.Vec2f %uv00, %struct.Vec3f %nz, <4 x float> %lam)
  %L_01 = call <4 x float> @pbrt_light_area_l(ptr %t1_l0, %struct.Vec3f %nz, %struct.Vec2f %uv01, %struct.Vec3f %nz, <4 x float> %lam)
  %L_10 = call <4 x float> @pbrt_light_area_l(ptr %t1_l0, %struct.Vec3f %nz, %struct.Vec2f %uv10, %struct.Vec3f %nz, <4 x float> %lam)
  %L_11 = call <4 x float> @pbrt_light_area_l(ptr %t1_l0, %struct.Vec3f %nz, %struct.Vec2f %uv11, %struct.Vec3f %nz, <4 x float> %lam)
  %pr00 = call float @pbrt_image_get_channel(ptr %t1_img, i32 0, i32 0, i32 0, i32 1)
  %pg00 = call float @pbrt_image_get_channel(ptr %t1_img, i32 0, i32 0, i32 1, i32 1)
  %pb00 = call float @pbrt_image_get_channel(ptr %t1_img, i32 0, i32 0, i32 2, i32 1)
  %rgb00 = call %struct.Vec3f @pbrt_vec3_make(float %pr00, float %pg00, float %pb00)
  %sp00 = call <4 x float> @pbrt_illuminant_in_space(ptr %srgb, %struct.Vec3f %rgb00, <4 x float> %lam)
  %vsc1 = insertelement <4 x float> poison, float %t1_scale, i32 0
  %vsc1b = shufflevector <4 x float> %vsc1, <4 x float> poison, <4 x i32> zeroinitializer
  %exp00 = fmul <4 x float> %sp00, %vsc1b
  %ok_vflip = call i1 @iss56_vec4_rel_ok(<4 x float> %L_00, <4 x float> %exp00, float f0x38D1B717)
  %ok_d01 = call i1 @iss56_vec4_differs(<4 x float> %L_00, <4 x float> %L_01, float f0x3C23D70A)
  %ok_d10 = call i1 @iss56_vec4_differs(<4 x float> %L_00, <4 x float> %L_10, float f0x3C23D70A)
  %ok_d11 = call i1 @iss56_vec4_differs(<4 x float> %L_00, <4 x float> %L_11, float f0x3C23D70A)

  ; SampleLi from (1, 0.5, 2) toward front of tri 0
  %ref1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.5, float 2.0)
  %u_s = insertvalue %struct.Vec2f { float 0.25, float poison }, float 0.25, 1
  %sli = call %struct.LightLiSample @pbrt_light_sample_li(ptr %t1_l0, ptr %t1_meshes, %struct.Vec3f %ref1, %struct.Vec3f %nz, %struct.Vec2f %u_s, float 0.0, <4 x float> %lam, i32 0)
  %sli_val = extractvalue %struct.LightLiSample %sli, 5
  %sli_L = extractvalue %struct.LightLiSample %sli, 0
  %sli_L0 = extractelement <4 x float> %sli_L, i32 0
  %ok_sli0 = icmp eq i32 %sli_val, 1
  %ok_sli1 = fcmp ogt float %sli_L0, 0.0
  %ok_sli = and i1 %ok_sli0, %ok_sli1

  ; SampleLe populates field 9 (uv) and L matches pbrt_light_area_l
  %u_dir = insertvalue %struct.Vec2f { float 0.25, float poison }, float 0.5, 1
  %le_ok_rc = call i32 @pbrt_light_sample_le(ptr %t1_l0, ptr %t1_meshes, %struct.Vec2f %u_s, %struct.Vec2f %u_dir, float 0.0, <4 x float> %lam, ptr %le)
  %le_Lp = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 0
  %le_dp = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 2
  %le_np = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 3
  %le_uvp = getelementptr %struct.LightLeSample, ptr %le, i64 0, i32 9
  %le_L = load <4 x float>, ptr %le_Lp, align 16
  %le_d = load %struct.Vec3f, ptr %le_dp, align 4
  %le_n = load %struct.Vec3f, ptr %le_np, align 4
  %le_uv = load %struct.Vec2f, ptr %le_uvp, align 4
  %le_ref = call <4 x float> @pbrt_light_area_l(ptr %t1_l0, %struct.Vec3f %le_n, %struct.Vec2f %le_uv, %struct.Vec3f %le_d, <4 x float> %lam)
  %ok_le0 = icmp eq i32 %le_ok_rc, 1
  %ok_le1 = call i1 @iss56_vec4_rel_ok(<4 x float> %le_L, <4 x float> %le_ref, float f0x38D1B717)
  %ok_le = and i1 %ok_le0, %ok_le1

  ; Phi check against manual 2x2 scan sum * (scale/4) * (2*Pi*area) (twosided=true)
  %pr10 = call float @pbrt_image_get_channel(ptr %t1_img, i32 1, i32 0, i32 0, i32 1)
  %pg10 = call float @pbrt_image_get_channel(ptr %t1_img, i32 1, i32 0, i32 1, i32 1)
  %pb10 = call float @pbrt_image_get_channel(ptr %t1_img, i32 1, i32 0, i32 2, i32 1)
  %pr01 = call float @pbrt_image_get_channel(ptr %t1_img, i32 0, i32 1, i32 0, i32 1)
  %pg01 = call float @pbrt_image_get_channel(ptr %t1_img, i32 0, i32 1, i32 1, i32 1)
  %pb01 = call float @pbrt_image_get_channel(ptr %t1_img, i32 0, i32 1, i32 2, i32 1)
  %pr11 = call float @pbrt_image_get_channel(ptr %t1_img, i32 1, i32 1, i32 0, i32 1)
  %pg11 = call float @pbrt_image_get_channel(ptr %t1_img, i32 1, i32 1, i32 1, i32 1)
  %pb11 = call float @pbrt_image_get_channel(ptr %t1_img, i32 1, i32 1, i32 2, i32 1)
  %rgb10 = call %struct.Vec3f @pbrt_vec3_make(float %pr10, float %pg10, float %pb10)
  %rgb01 = call %struct.Vec3f @pbrt_vec3_make(float %pr01, float %pg01, float %pb01)
  %rgb11 = call %struct.Vec3f @pbrt_vec3_make(float %pr11, float %pg11, float %pb11)
  %sp10 = call <4 x float> @pbrt_illuminant_in_space(ptr %srgb, %struct.Vec3f %rgb10, <4 x float> %lam)
  %sp01 = call <4 x float> @pbrt_illuminant_in_space(ptr %srgb, %struct.Vec3f %rgb01, <4 x float> %lam)
  %sp11 = call <4 x float> @pbrt_illuminant_in_space(ptr %srgb, %struct.Vec3f %rgb11, <4 x float> %lam)
  %ps0 = fadd <4 x float> %sp00, %sp10
  %ps1 = fadd <4 x float> %ps0, %sp01
  %ps2 = fadd <4 x float> %ps1, %sp11
  %sc_q = fdiv float %t1_scale, 4.0
  %vscq0 = insertelement <4 x float> poison, float %sc_q, i32 0
  %vscq = shufflevector <4 x float> %vscq0, <4 x float> poison, <4 x i32> zeroinitializer
  %lavg = fmul <4 x float> %ps2, %vscq
  %meas = fmul float f0x40C90FDB, %t1_area ; 2*Pi*area
  %vm0 = insertelement <4 x float> poison, float %meas, i32 0
  %vm = shufflevector <4 x float> %vm0, <4 x float> poison, <4 x i32> zeroinitializer
  %phi_exp = fmul <4 x float> %lavg, %vm
  %phi_got = call <4 x float> @pbrt_light_phi(ptr %t1_l0, <4 x float> %lam)
  %ok_phi = call i1 @iss56_vec4_rel_ok(<4 x float> %phi_got, <4 x float> %phi_exp, float f0x38D1B717)

  ; Power & LightBVH light samplers
  call void @pbrt_light_sampler_init(ptr %ls_pow, i32 1, ptr %t1_lts, i32 %t1_nl, ptr %t1_meshes)
  call void @pbrt_light_sampler_init(ptr %ls_bvh, i32 2, ptr %t1_lts, i32 %t1_nl, ptr %t1_meshes)
  %pk_p = getelementptr %struct.PbrtLightSampler, ptr %ls_pow, i64 0, i32 0
  %pk = load i32, ptr %pk_p, align 4
  %psum_p = getelementptr %struct.PbrtLightSampler, ptr %ls_pow, i64 0, i32 3, i32 3
  %psum = load double, ptr %psum_p, align 8
  %bif_p = getelementptr %struct.PbrtLightSampler, ptr %ls_bvh, i64 0, i32 10
  %bif = load ptr, ptr %bif_p, align 8
  %bif0 = load i32, ptr %bif, align 4
  %ok_sp0 = icmp eq i32 %pk, 1
  %ok_sp1 = fcmp ogt double %psum, 0.0
  %ok_sb = icmp eq i32 %bif0, 0
  %ok_s01 = and i1 %ok_sp0, %ok_sp1
  %ok_samp = and i1 %ok_s01, %ok_sb
  call void @pbrt_light_sampler_free(ptr %ls_pow)
  call void @pbrt_light_sampler_free(ptr %ls_bvh)
  call void @pbrt_scene_free(ptr %sc)

  %t1a = and i1 %ok_vflip, %ok_d01
  %t1b = and i1 %ok_d10, %ok_d11
  %t1c = and i1 %ok_sli, %ok_le
  %t1d = and i1 %ok_phi, %ok_samp
  %t1ab = and i1 %t1a, %t1b
  %t1cd = and i1 %t1c, %t1d
  %t1_ok = and i1 %t1ab, %t1cd
  %t1_rec = zext i1 %t1_ok to i32
  call void @lml_test_record(ptr @n_iss56_tri, i32 %t1_rec)
  br label %t2_parse

t1_fail:
  call void @pbrt_scene_free(ptr %sc)
  call void @lml_test_record(ptr @n_iss56_tri, i32 0)
  br label %t2_parse

; --- Test 2: Analytic shape (disk) and bilinearmesh textured area lights ---
t2_parse:
  %t2_w = call i32 @test_write_scene(ptr @p_iss56_sc, ptr @s_iss56_shapes)
  call void @pbrt_scene_init(ptr %sc)
  %t2_p = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc, ptr %sc)
  %t2_f = call i32 @pbrt_scene_finalize(ptr %sc)
  %t2_nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %t2_nl = load i32, ptr %t2_nl_p, align 4
  %t2_o0 = icmp ne i32 %t2_w, 0
  %t2_o1 = icmp ne i32 %t2_p, 0
  %t2_o2 = icmp ne i32 %t2_f, 0
  %t2_o3 = icmp eq i32 %t2_nl, 2
  %t2_01 = and i1 %t2_o0, %t2_o1
  %t2_23 = and i1 %t2_o2, %t2_o3
  %t2_hdr = and i1 %t2_01, %t2_23
  br i1 %t2_hdr, label %t2_check, label %t2_fail

t2_check:
  %t2_lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %t2_lts = load ptr, ptr %t2_lts_p, align 8
  %t2_mp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %t2_meshes = load ptr, ptr %t2_mp_p, align 8
  %t2_l0 = getelementptr %struct.PbrtLight, ptr %t2_lts, i64 0 ; disk
  %t2_l1 = getelementptr %struct.PbrtLight, ptr %t2_lts, i64 1 ; bilinearmesh
  %t2_i0_p = getelementptr %struct.PbrtLight, ptr %t2_l0, i64 0, i32 11
  %t2_i1_p = getelementptr %struct.PbrtLight, ptr %t2_l1, i64 0, i32 11
  %t2_i0 = load ptr, ptr %t2_i0_p, align 8
  %t2_i1 = load ptr, ptr %t2_i1_p, align 8
  %t2_hi0 = icmp ne ptr %t2_i0, null
  %t2_hi1 = icmp ne ptr %t2_i1, null

  %uv_a = insertvalue %struct.Vec2f { float 0.25, float poison }, float 0.25, 1
  %uv_b = insertvalue %struct.Vec2f { float 0.75, float poison }, float 0.75, 1
  %d_la = call <4 x float> @pbrt_light_area_l(ptr %t2_l0, %struct.Vec3f %nz, %struct.Vec2f %uv_a, %struct.Vec3f %nz, <4 x float> %lam)
  %d_lb = call <4 x float> @pbrt_light_area_l(ptr %t2_l0, %struct.Vec3f %nz, %struct.Vec2f %uv_b, %struct.Vec3f %nz, <4 x float> %lam)
  %b_la = call <4 x float> @pbrt_light_area_l(ptr %t2_l1, %struct.Vec3f %nz, %struct.Vec2f %uv_a, %struct.Vec3f %nz, <4 x float> %lam)
  %b_lb = call <4 x float> @pbrt_light_area_l(ptr %t2_l1, %struct.Vec3f %nz, %struct.Vec2f %uv_b, %struct.Vec3f %nz, <4 x float> %lam)
  %t2_dd = call i1 @iss56_vec4_differs(<4 x float> %d_la, <4 x float> %d_lb, float f0x3C23D70A)
  %t2_bd = call i1 @iss56_vec4_differs(<4 x float> %b_la, <4 x float> %b_lb, float f0x3C23D70A)

  %ref_d = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %ref_b = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 3.0)
  %u2 = insertvalue %struct.Vec2f { float 0.25, float poison }, float 0.25, 1
  %sli_d = call %struct.LightLiSample @pbrt_light_sample_li(ptr %t2_l0, ptr %t2_meshes, %struct.Vec3f %ref_d, %struct.Vec3f %nz, %struct.Vec2f %u2, float 0.0, <4 x float> %lam, i32 0)
  %sli_b = call %struct.LightLiSample @pbrt_light_sample_li(ptr %t2_l1, ptr %t2_meshes, %struct.Vec3f %ref_b, %struct.Vec3f %nz, %struct.Vec2f %u2, float 0.0, <4 x float> %lam, i32 0)
  %sli_d_v = extractvalue %struct.LightLiSample %sli_d, 5
  %sli_b_v = extractvalue %struct.LightLiSample %sli_b, 5
  %t2_sd = icmp eq i32 %sli_d_v, 1
  %t2_sb = icmp eq i32 %sli_b_v, 1

  %phi_d = call <4 x float> @pbrt_light_phi(ptr %t2_l0, <4 x float> %lam)
  %phi_b = call <4 x float> @pbrt_light_phi(ptr %t2_l1, <4 x float> %lam)
  %pd0 = extractelement <4 x float> %phi_d, i32 0
  %pb0 = extractelement <4 x float> %phi_b, i32 0
  %t2_pd = fcmp ogt float %pd0, 0.0
  %t2_pb = fcmp ogt float %pb0, 0.0

  call void @pbrt_scene_free(ptr %sc)
  %t2a = and i1 %t2_hi0, %t2_hi1
  %t2b = and i1 %t2_dd, %t2_bd
  %t2c = and i1 %t2_sd, %t2_sb
  %t2d = and i1 %t2_pd, %t2_pb
  br label %t2_fin
t2_fin:
  %t2cd = and i1 %t2c, %t2d
  %t2_ok0 = and i1 %t2a, %t2b
  %t2_ok = and i1 %t2_ok0, %t2cd
  %t2_rec = zext i1 %t2_ok to i32
  call void @lml_test_record(ptr @n_iss56_sh, i32 %t2_rec)
  br label %t3_parse

t2_fail:
  call void @pbrt_scene_free(ptr %sc)
  call void @lml_test_record(ptr @n_iss56_sh, i32 0)
  br label %t3_parse

; --- Test 3: ISS-37 ACES2065-1 EXR uses imageColorSpace->illuminant ---
t3_parse:
  %t3_w = call i32 @test_write_scene(ptr @p_iss56_sc, ptr @s_iss56_aces)
  call void @pbrt_scene_init(ptr %sc)
  %t3_p = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc, ptr %sc)
  %t3_f = call i32 @pbrt_scene_finalize(ptr %sc)
  %t3_nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %t3_nl = load i32, ptr %t3_nl_p, align 4
  %t3_o0 = icmp ne i32 %t3_w, 0
  %t3_o1 = icmp ne i32 %t3_p, 0
  %t3_o2 = icmp ne i32 %t3_f, 0
  %t3_o3 = icmp eq i32 %t3_nl, 1
  %t3_01 = and i1 %t3_o0, %t3_o1
  %t3_23 = and i1 %t3_o2, %t3_o3
  %t3_hdr = and i1 %t3_01, %t3_23
  br i1 %t3_hdr, label %t3_check, label %t3_fail

t3_check:
  %t3_lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %t3_lts = load ptr, ptr %t3_lts_p, align 8
  %t3_l0 = getelementptr %struct.PbrtLight, ptr %t3_lts, i64 0
  %t3_img_p = getelementptr %struct.PbrtLight, ptr %t3_l0, i64 0, i32 11
  %t3_img = load ptr, ptr %t3_img_p, align 8
  %t3_cs_p = getelementptr %struct.PbrtLight, ptr %t3_l0, i64 0, i32 18
  %t3_cs = load ptr, ptr %t3_cs_p, align 8
  %t3_sc_p = getelementptr %struct.PbrtLight, ptr %t3_l0, i64 0, i32 3
  %t3_scale = load float, ptr %t3_sc_p, align 4
  %t3_hi = icmp ne ptr %t3_img, null
  br i1 %t3_hi, label %t3_eval, label %t3_fail

t3_eval:
  %t3_cid_p = getelementptr %struct.PbrtImage, ptr %t3_img, i64 0, i32 5
  %t3_cid = load i32, ptr %t3_cid_p, align 4
  %ok_cid = icmp eq i32 %t3_cid, 4
  %ok_csptr = icmp eq ptr %t3_cs, %aces
  %phot_aces = call float @pbrt_colorspace_illuminant_photometric(ptr %aces)
  %exp_sc_aces = fdiv float 1.0, %phot_aces
  %ok_sc_aces = call i1 @iss56_approx_rel(float %t3_scale, float %exp_sc_aces, float f0x38D1B717)

  %uv_mid = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %one3 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %L_aces = call <4 x float> @pbrt_light_area_l(ptr %t3_l0, %struct.Vec3f %nz, %struct.Vec2f %uv_mid, %struct.Vec3f %nz, <4 x float> %lam)
  %sp_aces = call <4 x float> @pbrt_illuminant_in_space(ptr %aces, %struct.Vec3f %one3, <4 x float> %lam)
  %sp_srgb = call <4 x float> @pbrt_illuminant_in_space(ptr %srgb, %struct.Vec3f %one3, <4 x float> %lam)
  %vsa0 = insertelement <4 x float> poison, float %exp_sc_aces, i32 0
  %vsa = shufflevector <4 x float> %vsa0, <4 x float> poison, <4 x i32> zeroinitializer
  %exp_L_aces = fmul <4 x float> %sp_aces, %vsa
  %exp_L_srgb = fmul <4 x float> %sp_srgb, %vsa
  %ok_L_aces = call i1 @iss56_vec4_rel_ok(<4 x float> %L_aces, <4 x float> %exp_L_aces, float f0x38D1B717)
  %ok_not_srgb = call i1 @iss56_vec4_differs(<4 x float> %L_aces, <4 x float> %exp_L_srgb, float f0x3A83126F)

  ; Direct photometric test on custom 5.0-scaled illuminant
  store %struct.RGBColorSpace zeroinitializer, ptr %cust_cs, align 8
  br label %fill_cust

fill_cust:
  %cci = phi i64 [ 0, %t3_eval ], [ %cci1, %fill_cust ]
  %ccp = getelementptr [471 x float], ptr %cust_illum, i64 0, i64 %cci
  store float 5.0, ptr %ccp, align 4
  %cci1 = add nuw i64 %cci, 1
  %ccm = icmp ult i64 %cci1, 471
  br i1 %ccm, label %fill_cust, label %check_cust

check_cust:
  %cip = getelementptr %struct.RGBColorSpace, ptr %cust_cs, i64 0, i32 6
  store ptr %cust_illum, ptr %cip, align 8
  %phot_cust = call float @pbrt_colorspace_illuminant_photometric(ptr %cust_cs)
  %exp_cust = fmul float 5.0, f0x42D5B6BB
  %ok_cust = call i1 @iss56_approx_rel(float %phot_cust, float %exp_cust, float f0x3A83126F)

  call void @pbrt_scene_free(ptr %sc)
  %t3a = and i1 %ok_cid, %ok_csptr
  %t3b = and i1 %ok_sc_aces, %ok_L_aces
  %t3c = and i1 %ok_not_srgb, %ok_cust
  %t3ab = and i1 %t3a, %t3b
  %t3_ok = and i1 %t3ab, %t3c
  %t3_rec = zext i1 %t3_ok to i32
  call void @lml_test_record(ptr @n_iss56_aces, i32 %t3_rec)
  br label %t4_parse

t3_fail:
  call void @pbrt_scene_free(ptr %sc)
  call void @lml_test_record(ptr @n_iss56_aces, i32 0)
  br label %t4_parse

; --- Test 4: "power" normalization, k_e > 0 black guard, and scope override ---
t4_parse:
  %t4_w = call i32 @test_write_scene(ptr @p_iss56_sc, ptr @s_iss56_power)
  call void @pbrt_scene_init(ptr %sc)
  %t4_p = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc, ptr %sc)
  %t4_f = call i32 @pbrt_scene_finalize(ptr %sc)
  %t4_nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %t4_nl = load i32, ptr %t4_nl_p, align 4
  %t4_o0 = icmp ne i32 %t4_w, 0
  %t4_o1 = icmp ne i32 %t4_p, 0
  %t4_o2 = icmp ne i32 %t4_f, 0
  %t4_o3 = icmp eq i32 %t4_nl, 3
  %t4_01 = and i1 %t4_o0, %t4_o1
  %t4_23 = and i1 %t4_o2, %t4_o3
  %t4_hdr = and i1 %t4_01, %t4_23
  br i1 %t4_hdr, label %t4_check, label %t4_fail

t4_check:
  %t4_lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %t4_lts = load ptr, ptr %t4_lts_p, align 8
  %t4_mp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %t4_meshes = load ptr, ptr %t4_mp_p, align 8
  %t4_l0 = getelementptr %struct.PbrtLight, ptr %t4_lts, i64 0 ; bright power=100
  %t4_l1 = getelementptr %struct.PbrtLight, ptr %t4_lts, i64 1 ; black power=10
  %t4_l2 = getelementptr %struct.PbrtLight, ptr %t4_lts, i64 2 ; overridden plain L
  %t4_s0_p = getelementptr %struct.PbrtLight, ptr %t4_l0, i64 0, i32 3
  %t4_s1_p = getelementptr %struct.PbrtLight, ptr %t4_l1, i64 0, i32 3
  %t4_i2_p = getelementptr %struct.PbrtLight, ptr %t4_l2, i64 0, i32 11
  %t4_sc0 = load float, ptr %t4_s0_p, align 4
  %t4_sc1 = load float, ptr %t4_s1_p, align 4
  %t4_i2 = load ptr, ptr %t4_i2_p, align 8

  %ly0_p = getelementptr %struct.RGBColorSpace, ptr %srgb, i64 0, i32 4, i32 0, i64 3
  %ly1_p = getelementptr %struct.RGBColorSpace, ptr %srgb, i64 0, i32 4, i32 0, i64 4
  %ly2_p = getelementptr %struct.RGBColorSpace, ptr %srgb, i64 0, i32 4, i32 0, i64 5
  %ly0 = load float, ptr %ly0_p, align 4
  %ly1 = load float, ptr %ly1_p, align 4
  %ly2 = load float, ptr %ly2_p, align 4
  %k0 = fmul float 0.5, %ly0
  %k1 = fmul float 0.25, %ly1
  %k2 = fmul float 0.125, %ly2
  %k01 = fadd float %k0, %k1
  %ke_img = fadd float %k01, %k2
  %ke_a = fmul float %ke_img, 2.0
  %ke = fmul float %ke_a, f0x40490FDB
  %phot_sr = call float @pbrt_colorspace_illuminant_photometric(ptr %srgb)
  %base_sc = fdiv float 1.0, %phot_sr
  %rat_sc = fdiv float 100.0, %ke
  %exp_sc0 = fmul float %base_sc, %rat_sc
  %ok_sc0 = call i1 @iss56_approx_rel(float %t4_sc0, float %exp_sc0, float f0x38D1B717)

  ; All-black power=10 guard: finite scale, zero L, invalid SampleLi, excluded from LightBVH
  %sc1_d = fsub float %t4_sc1, %t4_sc1
  %ok_sc1 = fcmp oeq float %sc1_d, 0.0
  %uv_m4 = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %L_blk = call <4 x float> @pbrt_light_area_l(ptr %t4_l1, %struct.Vec3f %nz, %struct.Vec2f %uv_m4, %struct.Vec3f %nz, <4 x float> %lam)
  %lb0 = extractelement <4 x float> %L_blk, i32 0
  %lb1 = extractelement <4 x float> %L_blk, i32 1
  %lb2 = extractelement <4 x float> %L_blk, i32 2
  %lb3 = extractelement <4 x float> %L_blk, i32 3
  %z0 = fcmp oeq float %lb0, 0.0
  %z1 = fcmp oeq float %lb1, 0.0
  %z2 = fcmp oeq float %lb2, 0.0
  %z3 = fcmp oeq float %lb3, 0.0
  %z01 = and i1 %z0, %z1
  %z23 = and i1 %z2, %z3
  %ok_blk_l = and i1 %z01, %z23

  %ref_blk = call %struct.Vec3f @pbrt_vec3_make(float 4.5, float 0.5, float 2.0)
  %u_blk = insertvalue %struct.Vec2f { float 0.25, float poison }, float 0.25, 1
  %sli_blk = call %struct.LightLiSample @pbrt_light_sample_li(ptr %t4_l1, ptr %t4_meshes, %struct.Vec3f %ref_blk, %struct.Vec3f %nz, %struct.Vec2f %u_blk, float 0.0, <4 x float> %lam, i32 0)
  %sli_bv = extractvalue %struct.LightLiSample %sli_blk, 5
  %ok_blk_sli = icmp eq i32 %sli_bv, 0

  call void @pbrt_light_sampler_init(ptr %ls_bvh, i32 2, ptr %t4_lts, i32 %t4_nl, ptr %t4_meshes)
  %b4_if_p = getelementptr %struct.PbrtLightSampler, ptr %ls_bvh, i64 0, i32 10
  %b4_if = load ptr, ptr %b4_if_p, align 8
  %b4_0 = load i32, ptr %b4_if, align 4
  %b4_1p = getelementptr i32, ptr %b4_if, i64 1
  %b4_1 = load i32, ptr %b4_1p, align 4
  %ok_b4_0 = icmp eq i32 %b4_0, 0
  %ok_b4_1 = icmp eq i32 %b4_1, 2
  %ok_b4 = and i1 %ok_b4_0, %ok_b4_1
  call void @pbrt_light_sampler_free(ptr %ls_bvh)

  %ok_ovr = icmp eq ptr %t4_i2, null
  call void @pbrt_scene_free(ptr %sc)
  %t4a = and i1 %ok_sc0, %ok_sc1
  %t4b = and i1 %ok_blk_l, %ok_blk_sli
  %t4c = and i1 %ok_b4, %ok_ovr
  %t4ab = and i1 %t4a, %t4b
  %t4_ok = and i1 %t4ab, %t4c
  %t4_rec = zext i1 %t4_ok to i32
  call void @lml_test_record(ptr @n_iss56_pwr, i32 %t4_rec)
  br label %t5_check

t4_fail:
  call void @pbrt_scene_free(ptr %sc)
  call void @lml_test_record(ptr @n_iss56_pwr, i32 0)
  br label %t5_check

; --- Test 5: Invalid textured area light rejections ---
t5_check:
  store %struct.PbrtImage zeroinitializer, ptr %im_nf, align 8
  %c_nf = call i32 @pbrt_image_read(ptr @p_iss56_nan, ptr %im_nf)
  %nf_rc = call i32 @pbrt_image_has_nonfinite(ptr %im_nf)
  call void @lml_img_free(ptr %im_nf)
  %ok_nf_fn = icmp eq i32 %nf_rc, 1
  %ok_rd_nf = icmp ne i32 %c_nf, 0
  %ok_nf_helper = and i1 %ok_rd_nf, %ok_nf_fn

  %r_nan = call i1 @iss56_check_reject(ptr @s_iss56_bad_nan, i64 181)
  %r_inf = call i1 @iss56_check_reject(ptr @s_iss56_bad_inf, i64 181)
  %r_both = call i1 @iss56_check_reject(ptr @s_iss56_bad_both, i64 200)
  %r_gray = call i1 @iss56_check_reject(ptr @s_iss56_bad_gray, i64 182)
  %r_miss = call i1 @iss56_check_reject(ptr @s_iss56_bad_miss, i64 196)

  %t5a = and i1 %ok_nf_helper, %r_nan
  %t5b = and i1 %r_inf, %r_both
  %t5c = and i1 %r_gray, %r_miss
  %t5ab = and i1 %t5a, %t5b
  %t5_ok = and i1 %t5ab, %t5c
  %t5_rec = zext i1 %t5_ok to i32
  call void @lml_test_record(ptr @n_iss56_rej, i32 %t5_rec)
  call void @iss56_rm_all()
  ret void

fail_all:
  call void @iss56_rm_all()
  call void @lml_test_record(ptr @n_iss56_tri, i32 0)
  call void @lml_test_record(ptr @n_iss56_sh, i32 0)
  call void @lml_test_record(ptr @n_iss56_aces, i32 0)
  call void @lml_test_record(ptr @n_iss56_pwr, i32 0)
  call void @lml_test_record(ptr @n_iss56_rej, i32 0)
  ret void
}

; ============================================================================
; ISS-38: LoopSubdivide exact limit-surface tangent normals Cross(T, S)
; ============================================================================
declare void @pbrt_loopsubdiv_build(ptr, i32, ptr, i32, i32, ptr, ptr, ptr, ptr) nounwind
declare ptr @pbrt_compute_smooth_normals(ptr, i32, ptr, i32) nounwind
declare ptr @pbrt_loopsubdiv_limit_normals(ptr, i32, ptr, i32) nounwind

@n_iss38_tet = private unnamed_addr constant [25 x i8] c"iss38/loop_tet_outward\00\00\00", align 1
@n_iss38_v5 = private unnamed_addr constant [24 x i8] c"iss38/loop_boundary_v5\00\00", align 1
@n_iss38_lim = private unnamed_addr constant [25 x i8] c"iss38/loop_exact_tangent\00", align 1
@n_iss38_emit = private unnamed_addr constant [26 x i8] c"iss38/loop_emitter_front\00\00", align 1
@p_iss38_sc = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss38_sc.pbrt\00", align 1

; Closed outward-wound tetrahedron (V=4, F=4)
@g_iss38_tet_v = private unnamed_addr constant [12 x float] [
  float 0.0, float 0.0, float 0.0,
  float 1.0, float 0.0, float 0.0,
  float 0.0, float 1.0, float 0.0,
  float 0.0, float 0.0, float 1.0
], align 4
@g_iss38_tet_i = private unnamed_addr constant [12 x i32] [
  i32 0, i32 2, i32 1,
  i32 0, i32 1, i32 3,
  i32 0, i32 3, i32 2,
  i32 1, i32 2, i32 3
], align 4

; Open planar fan with boundary vertex 0 of valence 5 (plus valences 2 and 3)
@g_iss38_fan_v = private unnamed_addr constant [18 x float] [
  float 0.0, float 0.0, float 0.0,
  float 1.0, float 0.0, float 0.0,
  float f0x3F333333, float f0x3F333333, float 0.0,
  float 0.0, float 1.0, float 0.0,
  float f0xBF333333, float f0x3F333333, float 0.0,
  float -1.0, float 0.0, float 0.0
], align 4
@g_iss38_fan_i = private unnamed_addr constant [12 x i32] [
  i32 0, i32 1, i32 2,
  i32 0, i32 2, i32 3,
  i32 0, i32 3, i32 4,
  i32 0, i32 4, i32 5
], align 4

; Asymmetric non-planar valence-4 boundary fan where exact Loop limit normal
; (n_x = 0) differs from area-weighted face average normal (n_x > 0.1).
@g_iss38_crv_v = private unnamed_addr constant [15 x float] [
  float 0.0, float 0.0, float 0.0,
  float 1.0, float 0.0, float 0.0,
  float 0.5, float 1.0, float f0x3E4CCCCD,
  float -0.5, float 1.0, float f0x3F4CCCCD,
  float -1.0, float 0.0, float 0.0
], align 4
@g_iss38_crv_i = private unnamed_addr constant [9 x i32] [
  i32 0, i32 1, i32 2,
  i32 0, i32 2, i32 3,
  i32 0, i32 3, i32 4
], align 4

@s_iss38_emit = private unnamed_addr constant [341 x i8] c"LookAt 0 0 4  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 35\0AWorldBegin\0AAttributeBegin\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  AreaLightSource \22diffuse\22 \22rgb L\22 [5 5 5] \22bool twosided\22 false\0A  Shape \22loopsubdiv\22 \22integer levels\22 2\0A    \22integer indices\22 [0 1 2  0 2 3]\0A    \22point3 P\22 [-2 -2 0  2 -2 0  2 2 0  -2 2 0]\0AAttributeEnd\0A\00", align 1

define internal void @test_loopsubdiv_limit_normals_iss38() nounwind {
entry:
  %ovp = alloca ptr, align 8
  %onvp = alloca i32, align 4
  %oip = alloca ptr, align 8
  %onip = alloca i32, align 4
  %sc = alloca %struct.PbrtScene, align 8

  ; --- Test 1: Closed outward-wound tetrahedron (level 2) ---
  store ptr null, ptr %ovp, align 8
  store i32 0, ptr %onvp, align 4
  store ptr null, ptr %oip, align 8
  store i32 0, ptr %onip, align 4
  call void @pbrt_loopsubdiv_build(ptr @g_iss38_tet_v, i32 4, ptr @g_iss38_tet_i, i32 12, i32 2, ptr %ovp, ptr %onvp, ptr %oip, ptr %onip)
  %tv = load ptr, ptr %ovp, align 8
  %tnv = load i32, ptr %onvp, align 4
  %ti = load ptr, ptr %oip, align 8
  %tni = load i32, ptr %onip, align 4
  %tn = call ptr @pbrt_loopsubdiv_limit_normals(ptr %tv, i32 %tnv, ptr %ti, i32 %tni)
  %t1_ok0 = icmp ne ptr %tn, null
  %t1_ok1 = icmp sgt i32 %tnv, 0
  %t1_hdr = and i1 %t1_ok0, %t1_ok1
  br i1 %t1_hdr, label %t1_loop, label %t1_done

t1_loop:
  %i1 = phi i32 [ 0, %entry ], [ %i1n, %t1_step ]
  %ok1 = phi i1 [ true, %entry ], [ %ok1n, %t1_step ]
  %d1 = icmp sge i32 %i1, %tnv
  br i1 %d1, label %t1_done, label %t1_step

t1_step:
  %i1_64 = sext i32 %i1 to i64
  %pp1 = getelementptr %struct.Vec3f, ptr %tv, i64 %i1_64
  %np1 = getelementptr %struct.Vec3f, ptr %tn, i64 %i1_64
  %pv1 = load %struct.Vec3f, ptr %pp1, align 4
  %nv1 = load %struct.Vec3f, ptr %np1, align 4
  %l2_1 = call float @pbrt_vec3_len_sq(%struct.Vec3f %nv1)
  %dl2_1 = fsub float %l2_1, 1.0
  %al2_1 = call float @llvm.fabs.f32(float %dl2_1)
  %unit_1 = fcmp olt float %al2_1, f0x38D1B717
  %px1 = extractvalue %struct.Vec3f %pv1, 0
  %py1 = extractvalue %struct.Vec3f %pv1, 1
  %pz1 = extractvalue %struct.Vec3f %pv1, 2
  %nx1 = extractvalue %struct.Vec3f %nv1, 0
  %ny1 = extractvalue %struct.Vec3f %nv1, 1
  %nz1 = extractvalue %struct.Vec3f %nv1, 2
  %dx1 = fsub float %px1, f0x3E800000
  %dy1 = fsub float %py1, f0x3E800000
  %dz1 = fsub float %pz1, f0x3E800000
  %mx1 = fmul float %nx1, %dx1
  %my1 = fmul float %ny1, %dy1
  %mz1 = fmul float %nz1, %dz1
  %sxy1 = fadd float %mx1, %my1
  %dot1 = fadd float %sxy1, %mz1
  %out_1 = fcmp ogt float %dot1, 0.0
  %cur1 = and i1 %unit_1, %out_1
  %ok1n = and i1 %ok1, %cur1
  %i1n = add i32 %i1, 1
  br label %t1_loop

t1_done:
  %t1_res = phi i1 [ false, %entry ], [ %ok1, %t1_loop ]
  call void @lml_free(ptr %tn)
  call void @lml_free(ptr %tv)
  call void @lml_free(ptr %ti)
  %t1_rec = zext i1 %t1_res to i32
  call void @lml_test_record(ptr @n_iss38_tet, i32 %t1_rec)

  ; --- Test 2: Open planar fan with boundary valence 5 (plus valences 2 and 3) ---
  %fn2 = call ptr @pbrt_loopsubdiv_limit_normals(ptr @g_iss38_fan_v, i32 6, ptr @g_iss38_fan_i, i32 12)
  %f2_nn = icmp ne ptr %fn2, null
  br i1 %f2_nn, label %t2_loop, label %t2_done

t2_loop:
  %i2 = phi i32 [ 0, %t1_done ], [ %i2n, %t2_step ]
  %ok2 = phi i1 [ true, %t1_done ], [ %ok2n, %t2_step ]
  %d2 = icmp sge i32 %i2, 6
  br i1 %d2, label %t2_done, label %t2_step

t2_step:
  %i2_64 = sext i32 %i2 to i64
  %np2 = getelementptr %struct.Vec3f, ptr %fn2, i64 %i2_64
  %nv2 = load %struct.Vec3f, ptr %np2, align 4
  %nx2 = extractvalue %struct.Vec3f %nv2, 0
  %ny2 = extractvalue %struct.Vec3f %nv2, 1
  %nz2 = extractvalue %struct.Vec3f %nv2, 2
  %ax2 = call float @llvm.fabs.f32(float %nx2)
  %ay2 = call float @llvm.fabs.f32(float %ny2)
  %dz2 = fsub float %nz2, 1.0
  %az2 = call float @llvm.fabs.f32(float %dz2)
  %cx2 = fcmp olt float %ax2, f0x3727C5AC
  %cy2 = fcmp olt float %ay2, f0x3727C5AC
  %cz2 = fcmp olt float %az2, f0x3727C5AC
  %cxy2 = and i1 %cx2, %cy2
  %cur2 = and i1 %cxy2, %cz2
  %ok2n = and i1 %ok2, %cur2
  %i2n = add i32 %i2, 1
  br label %t2_loop

t2_done:
  %t2_res = phi i1 [ false, %t1_done ], [ %ok2, %t2_loop ]
  call void @lml_free(ptr %fn2)
  %t2_rec = zext i1 %t2_res to i32
  call void @lml_test_record(ptr @n_iss38_v5, i32 %t2_rec)

  ; --- Test 3: Curved open fan: exact Loop limit normal != face-average normal ---
  %cn_lim = call ptr @pbrt_loopsubdiv_limit_normals(ptr @g_iss38_crv_v, i32 5, ptr @g_iss38_crv_i, i32 9)
  %cn_sm = call ptr @pbrt_compute_smooth_normals(ptr @g_iss38_crv_v, i32 5, ptr @g_iss38_crv_i, i32 9)
  %c3_0 = icmp ne ptr %cn_lim, null
  %c3_1 = icmp ne ptr %cn_sm, null
  %c3_nn = and i1 %c3_0, %c3_1
  br i1 %c3_nn, label %t3_chk, label %t3_done

t3_chk:
  %nl0 = load %struct.Vec3f, ptr %cn_lim, align 4
  %ns0 = load %struct.Vec3f, ptr %cn_sm, align 4
  %nl0x = extractvalue %struct.Vec3f %nl0, 0
  %nl0z = extractvalue %struct.Vec3f %nl0, 2
  %ns0x = extractvalue %struct.Vec3f %ns0, 0
  %anl0x = call float @llvm.fabs.f32(float %nl0x)
  %ans0x = call float @llvm.fabs.f32(float %ns0x)
  %ok_limx = fcmp olt float %anl0x, f0x3727C5AC
  %ok_limz = fcmp ogt float %nl0z, f0x3F4CCCCD
  %ok_smx = fcmp ogt float %ans0x, f0x3DCCCCCD
  %ok_3a = and i1 %ok_limx, %ok_limz
  %ok_3 = and i1 %ok_3a, %ok_smx
  br label %t3_done

t3_done:
  %t3_res = phi i1 [ false, %t2_done ], [ %ok_3, %t3_chk ]
  call void @lml_free(ptr %cn_lim)
  call void @lml_free(ptr %cn_sm)
  %t3_rec = zext i1 %t3_res to i32
  call void @lml_test_record(ptr @n_iss38_lim, i32 %t3_rec)

  ; --- Test 4: Single-sided AreaLightSource on outward-wound loopsubdiv ---
  %w4 = call i32 @test_write_scene(ptr @p_iss38_sc, ptr @s_iss38_emit)
  call void @pbrt_scene_init(ptr %sc)
  %p4 = call i32 @pbrt_parse_scene_file(ptr @p_iss38_sc, ptr %sc)
  %f4 = call i32 @pbrt_scene_finalize(ptr %sc)
  %rm4 = call i32 @lml_fs_remove(ptr @p_iss38_sc)
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %nm4 = load i32, ptr %nm_p, align 4
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nl4 = load i32, ptr %nl_p, align 4
  %o4a = icmp ne i32 %w4, 0
  %o4b = icmp ne i32 %p4, 0
  %o4c = icmp ne i32 %f4, 0
  %o4d = icmp sgt i32 %nm4, 0
  %o4e = icmp sgt i32 %nl4, 0
  %o4ab = and i1 %o4a, %o4b
  %o4cd = and i1 %o4c, %o4d
  %o4abcd = and i1 %o4ab, %o4cd
  %o4_hdr = and i1 %o4abcd, %o4e
  br i1 %o4_hdr, label %t4_chk, label %t4_fail

t4_chk:
  %mp4 = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 9
  %ms4 = load ptr, ptr %mp4, align 8
  %m0_nv_p = getelementptr %struct.PbrtTriMesh, ptr %ms4, i64 0, i32 0
  %m0_n_p = getelementptr %struct.PbrtTriMesh, ptr %ms4, i64 0, i32 3
  %m0_nv = load i32, ptr %m0_nv_p, align 4
  %m0_n = load ptr, ptr %m0_n_p, align 8
  %m0_ok0 = icmp sgt i32 %m0_nv, 0
  %m0_ok1 = icmp ne ptr %m0_n, null
  %m0_ok = and i1 %m0_ok0, %m0_ok1
  br i1 %m0_ok, label %t4_nloop, label %t4_fail

t4_nloop:
  %i4 = phi i32 [ 0, %t4_chk ], [ %i4n, %t4_nstep ]
  %ok4n = phi i1 [ true, %t4_chk ], [ %ok4nn, %t4_nstep ]
  %d4 = icmp sge i32 %i4, %m0_nv
  br i1 %d4, label %t4_light, label %t4_nstep

t4_nstep:
  %i4_64 = sext i32 %i4 to i64
  %np4 = getelementptr %struct.Vec3f, ptr %m0_n, i64 %i4_64
  %nv4 = load %struct.Vec3f, ptr %np4, align 4
  %nz4 = extractvalue %struct.Vec3f %nv4, 2
  %pos4 = fcmp ogt float %nz4, f0x3F7D70A4
  %ok4nn = and i1 %ok4n, %pos4
  %i4n = add i32 %i4, 1
  br label %t4_nloop

t4_light:
  %lt4_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lt4 = load ptr, ptr %lt4_p, align 8
  %lam4 = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lam4v = extractvalue %struct.SampledWavelengths %lam4, 0
  %pz4 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %mz4 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %uv4 = insertvalue %struct.Vec2f { float 0.5, float poison }, float 0.5, 1
  %Lf = call <4 x float> @pbrt_light_area_l(ptr %lt4, %struct.Vec3f %pz4, %struct.Vec2f %uv4, %struct.Vec3f %pz4, <4 x float> %lam4v)
  %Lb = call <4 x float> @pbrt_light_area_l(ptr %lt4, %struct.Vec3f %pz4, %struct.Vec2f %uv4, %struct.Vec3f %mz4, <4 x float> %lam4v)
  %Lf0 = extractelement <4 x float> %Lf, i32 0
  %Lb0 = extractelement <4 x float> %Lb, i32 0
  %ok_lf = fcmp ogt float %Lf0, 0.015625
  %ok_lb = fcmp oeq float %Lb0, 0.0
  %ok_l4 = and i1 %ok_lf, %ok_lb
  %ok4_all = and i1 %ok4n, %ok_l4
  call void @pbrt_scene_free(ptr %sc)
  %t4_rec = zext i1 %ok4_all to i32
  call void @lml_test_record(ptr @n_iss38_emit, i32 %t4_rec)
  ret void

t4_fail:
  call void @pbrt_scene_free(ptr %sc)
  call void @lml_test_record(ptr @n_iss38_emit, i32 0)
  ret void
}

; ============================================================================
; ISS-56 follow-up: EXR (B,G,R,Z)/(X,Y,Z), PNG Gray+Alpha, sRGB PNG render
; ============================================================================
declare void @pbrt_render_volpath_film(ptr) nounwind
declare void @pbrt_render_wavefront_film(ptr) nounwind
declare float @lml_next_float_up(float) nounwind memory(none)

@n_iss56_ch = private unnamed_addr constant [30 x i8] c"parity/iss56_exr_png_channels\00", align 1
@n_iss39_wf = private unnamed_addr constant [31 x i8] c"parity/iss39_wavefront_null_dt\00", align 1
@n_iss40_vp = private unnamed_addr constant [31 x i8] c"parity/iss40_volpath_trans_mis\00", align 1
@p_iss56_bgrz = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss56_bgrz.exr\00", align 1
@p_iss56_xyz = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss56_xyz.exr\00", align 1
@p_iss56_ga = private unnamed_addr constant [28 x i8] c"build/test_tmp/iss56_ga.png\00", align 1
@p_iss56_srgb = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss56_srgb.png\00", align 1
@p_iss56_sc2 = private unnamed_addr constant [30 x i8] c"build/test_tmp/iss56_sc2.pbrt\00", align 1
@p_iss39_sc = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss39_sc.pbrt\00", align 1
@p_iss40_sc = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss40_sc.pbrt\00", align 1
@b_iss56_bgrz = private unnamed_addr constant [427 x i8] c"v/1\01\02\00\00\00channels\00chlist\00I\00\00\00B\00\02\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00G\00\02\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00R\00\02\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00Z\00\02\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00compression\00compression\00\01\00\00\00\00dataWindow\00box2i\00\10\00\00\00\00\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00displayWindow\00box2i\00\10\00\00\00\00\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00lineOrder\00lineOrder\00\01\00\00\00\00pixelAspectRatio\00float\00\04\00\00\00\00\00\80?screenWindowCenter\00v2f\00\08\00\00\00\00\00\00\00\00\00\00\00screenWindowWidth\00float\00\04\00\00\00\00\00\80?\00[\01\00\00\00\00\00\00\83\01\00\00\00\00\00\00\00\00\00\00 \00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\80?\00\00\80?\00\00\A0@\00\00\A0@\01\00\00\00 \00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\00\80?\00\00\80?\00\00\A0@\00\00\A0@", align 1
@b_iss56_xyz = private unnamed_addr constant [393 x i8] c"v/1\01\02\00\00\00channels\00chlist\007\00\00\00X\00\02\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00Y\00\02\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00Z\00\02\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00\00compression\00compression\00\01\00\00\00\00dataWindow\00box2i\00\10\00\00\00\00\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00displayWindow\00box2i\00\10\00\00\00\00\00\00\00\00\00\00\00\01\00\00\00\01\00\00\00lineOrder\00lineOrder\00\01\00\00\00\00pixelAspectRatio\00float\00\04\00\00\00\00\00\80?screenWindowCenter\00v2f\00\08\00\00\00\00\00\00\00\00\00\00\00screenWindowWidth\00float\00\04\00\00\00\00\00\80?\00I\01\00\00\00\00\00\00i\01\00\00\00\00\00\00\00\00\00\00\18\00\00\00\00\00\80?\00\00\80?\00\00\00?\00\00\00?\CD\CCL>\CD\CCL>\01\00\00\00\18\00\00\00\00\00\80?\00\00\80?\00\00\00?\00\00\00?\CD\CCL>\CD\CCL>", align 1
@b_iss56_ga = private unnamed_addr constant [68 x i8] c"\89PNG\0D\0A\1A\0A\00\00\00\0DIHDR\00\00\00\01\00\00\00\01\08\04\00\00\00\B5\1C\0C\02\00\00\00\0BIDATx\9Cc8\F1\1F\00\02\92\01\C8(*N\CF\00\00\00\00IEND\AEB`\82", align 1
@b_iss56_srgb = private unnamed_addr constant [69 x i8] c"\89PNG\0D\0A\1A\0A\00\00\00\0DIHDR\00\00\00\01\00\00\00\01\08\02\00\00\00\90wS\DE\00\00\00\0CIDATx\9Cc\F8\DF\E0\00\00\04A\01\C0\0C\D1\ED\91\00\00\00\00IEND\AEB`\82", align 1
@s_iss56_bgrz = private unnamed_addr constant [501 x i8] c"LookAt 0 0 -2 0 0 0 0 1 0\0ACamera \22perspective\22 \22float fov\22 40\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_bgrz.exr\22 \22bool twosided\22 true\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-2 -2 0 2 -2 0 2 2 0 -2 2 0] \22point2 uv\22 [0 0 1 0 1 1 0 1]\0AAttributeEnd\0A\00", align 1
@s_iss56_xyz = private unnamed_addr constant [182 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_xyz.exr\22\0AShape \22disk\22 \22float radius\22 1\0A\00", align 1
@s_iss56_ga = private unnamed_addr constant [181 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0ACamera \22perspective\22\0AWorldBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_ga.png\22\0AShape \22disk\22 \22float radius\22 1\0A\00", align 1
@s_iss56_srgb = private unnamed_addr constant [501 x i8] c"LookAt 0 0 -2 0 0 0 0 1 0\0ACamera \22perspective\22 \22float fov\22 40\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AAttributeBegin\0AAreaLightSource \22diffuse\22 \22string filename\22 \22iss56_srgb.png\22 \22bool twosided\22 true\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-2 -2 0 2 -2 0 2 2 0 -2 2 0] \22point2 uv\22 [0 0 1 0 1 1 0 1]\0AAttributeEnd\0A\00", align 1
@s_iss39_p70 = private unnamed_addr constant [8125 x i8] c"LookAt 0 0 -80 0 0 0 0 1 0\0ACamera \22perspective\22 \22float fov\22 20\0ASampler \22independent\22 \22integer pixelsamples\22 16\0AIntegrator \22volpath\22 \22integer maxdepth\22 2\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 [300 1 800 1]\0AMaterial \22interface\22\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -71 50 -50 -71 50 50 -71 -50 50 -71]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -70 50 -50 -70 50 50 -70 -50 50 -70]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -69 50 -50 -69 50 50 -69 -50 50 -69]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -68 50 -50 -68 50 50 -68 -50 50 -68]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -67 50 -50 -67 50 50 -67 -50 50 -67]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -66 50 -50 -66 50 50 -66 -50 50 -66]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -65 50 -50 -65 50 50 -65 -50 50 -65]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -64 50 -50 -64 50 50 -64 -50 50 -64]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -63 50 -50 -63 50 50 -63 -50 50 -63]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -62 50 -50 -62 50 50 -62 -50 50 -62]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -61 50 -50 -61 50 50 -61 -50 50 -61]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -60 50 -50 -60 50 50 -60 -50 50 -60]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -59 50 -50 -59 50 50 -59 -50 50 -59]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -58 50 -50 -58 50 50 -58 -50 50 -58]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -57 50 -50 -57 50 50 -57 -50 50 -57]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -56 50 -50 -56 50 50 -56 -50 50 -56]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -55 50 -50 -55 50 50 -55 -50 50 -55]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -54 50 -50 -54 50 50 -54 -50 50 -54]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -53 50 -50 -53 50 50 -53 -50 50 -53]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -52 50 -50 -52 50 50 -52 -50 50 -52]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -51 50 -50 -51 50 50 -51 -50 50 -51]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -50 50 -50 -50 50 50 -50 -50 50 -50]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -49 50 -50 -49 50 50 -49 -50 50 -49]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -48 50 -50 -48 50 50 -48 -50 50 -48]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -47 50 -50 -47 50 50 -47 -50 50 -47]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -46 50 -50 -46 50 50 -46 -50 50 -46]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -45 50 -50 -45 50 50 -45 -50 50 -45]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -44 50 -50 -44 50 50 -44 -50 50 -44]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -43 50 -50 -43 50 50 -43 -50 50 -43]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -42 50 -50 -42 50 50 -42 -50 50 -42]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -41 50 -50 -41 50 50 -41 -50 50 -41]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -40 50 -50 -40 50 50 -40 -50 50 -40]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -39 50 -50 -39 50 50 -39 -50 50 -39]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -38 50 -50 -38 50 50 -38 -50 50 -38]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -37 50 -50 -37 50 50 -37 -50 50 -37]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -36 50 -50 -36 50 50 -36 -50 50 -36]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -35 50 -50 -35 50 50 -35 -50 50 -35]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -34 50 -50 -34 50 50 -34 -50 50 -34]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -33 50 -50 -33 50 50 -33 -50 50 -33]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -32 50 -50 -32 50 50 -32 -50 50 -32]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -31 50 -50 -31 50 50 -31 -50 50 -31]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -30 50 -50 -30 50 50 -30 -50 50 -30]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -29 50 -50 -29 50 50 -29 -50 50 -29]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -28 50 -50 -28 50 50 -28 -50 50 -28]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -27 50 -50 -27 50 50 -27 -50 50 -27]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -26 50 -50 -26 50 50 -26 -50 50 -26]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -25 50 -50 -25 50 50 -25 -50 50 -25]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -24 50 -50 -24 50 50 -24 -50 50 -24]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -23 50 -50 -23 50 50 -23 -50 50 -23]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -22 50 -50 -22 50 50 -22 -50 50 -22]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -21 50 -50 -21 50 50 -21 -50 50 -21]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -20 50 -50 -20 50 50 -20 -50 50 -20]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -19 50 -50 -19 50 50 -19 -50 50 -19]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -18 50 -50 -18 50 50 -18 -50 50 -18]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -17 50 -50 -17 50 50 -17 -50 50 -17]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -16 50 -50 -16 50 50 -16 -50 50 -16]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -15 50 -50 -15 50 50 -15 -50 50 -15]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -14 50 -50 -14 50 50 -14 -50 50 -14]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -13 50 -50 -13 50 50 -13 -50 50 -13]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -12 50 -50 -12 50 50 -12 -50 50 -12]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -11 50 -50 -11 50 50 -11 -50 50 -11]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -10 50 -50 -10 50 50 -10 -50 50 -10]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -9 50 -50 -9 50 50 -9 -50 50 -9]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -8 50 -50 -8 50 50 -8 -50 50 -8]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -7 50 -50 -7 50 50 -7 -50 50 -7]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -6 50 -50 -6 50 50 -6 -50 50 -6]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -5 50 -50 -5 50 50 -5 -50 50 -5]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -4 50 -50 -4 50 50 -4 -50 50 -4]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -3 50 -50 -3 50 50 -3 -50 50 -3]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 -2 50 -50 -2 50 50 -2 -50 50 -2]\0AMaterial \22diffuse\22 \22spectrum reflectance\22 [300 0.8 800 0.8]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-50 -50 0 50 -50 0 50 50 0 -50 50 0]\0A\00", align 1
@s_iss39_dtp = private unnamed_addr constant [577 x i8] c"LookAt 0 0 0 0 0 100 0 1 0\0ACamera \22perspective\22 \22float fov\22 0.2\0ASampler \22independent\22 \22integer pixelsamples\22 16\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [0.5 0 100] \22spectrum I\22 [300 1 800 1]\0AMaterial \22diffusetransmission\22 \22spectrum reflectance\22 [300 0 800 0] \22spectrum transmittance\22 [300 0.8 800 0.8]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-0.2 -0.2 100 0.2 -0.2 100 0.2 0.2 100 -0.2 0.2 100]\0A\00", align 1
@s_iss39_dtb = private unnamed_addr constant [583 x i8] c"LookAt 0 0 0 0 0 100 0 1 0\0ACamera \22perspective\22 \22float fov\22 0.2\0ASampler \22independent\22 \22integer pixelsamples\22 16\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [0.5 0 100] \22spectrum I\22 [300 1 800 1]\0AMaterial \22diffusetransmission\22 \22spectrum reflectance\22 [300 0.05 800 0.05] \22spectrum transmittance\22 [300 0.8 800 0.8]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2 0 2 3] \22point3 P\22 [-0.2 -0.2 100 0.2 -0.2 100 0.2 0.2 100 -0.2 0.2 100]\0A\00", align 1
@s_iss40_nmed_ref = private unnamed_addr constant [769 x i8] c"LookAt 0 0 0  0 0 1  0 1 0\0ACamera \22perspective\22 \22float fov\22 40\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 2\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0AAttributeBegin\0A  ReverseOrientation\0A  Material \22diffuse\22 \22spectrum reflectance\22 [300 0.5 800 0.5]\0A  Shape \22disk\22 \22float height\22 0.5 \22float radius\22 0.5\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 0.5\0A  Material \22interface\22\0A  Shape \22sphere\22 \22float radius\22 2\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 -2.3\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 1 800 1] \22float scale\22 100 \22bool twosided\22 true\0A  Shape \22sphere\22 \22float radius\22 0.6\0AAttributeEnd\0A\00", align 1
@s_iss40_nmed_trn = private unnamed_addr constant [888 x i8] c"LookAt 0 0 0  0 0 1  0 1 0\0ACamera \22perspective\22 \22float fov\22 40\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 2\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0AAttributeBegin\0A  ReverseOrientation\0A  Material \22diffuse\22 \22spectrum reflectance\22 [300 0.5 800 0.5]\0A  Shape \22disk\22 \22float height\22 0.5 \22float radius\22 0.5\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 0.5\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 1 800 1] \22float scale\22 0.01 \22bool twosided\22 true\0A  Shape \22sphere\22 \22float radius\22 2\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 -2.3\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 1 800 1] \22float scale\22 100 \22bool twosided\22 true\0A  Shape \22sphere\22 \22float radius\22 0.6\0AAttributeEnd\0A\00", align 1
@s_iss40_med_ref = private unnamed_addr constant [963 x i8] c"LookAt 0 0 0  0 0 1  0 1 0\0AMakeNamedMedium \22m\22 \22string type\22 \22homogeneous\22 \22spectrum sigma_a\22 [300 0 800 0] \22spectrum sigma_s\22 [300 0.05 800 0.05]\0AMediumInterface \22\22 \22m\22\0ACamera \22perspective\22 \22float fov\22 40\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 2\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0AAttributeBegin\0A  ReverseOrientation\0A  MediumInterface \22m\22 \22m\22\0A  Material \22diffuse\22 \22spectrum reflectance\22 [300 0.5 800 0.5]\0A  Shape \22disk\22 \22float height\22 0.5 \22float radius\22 0.5\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 0.5\0A  MediumInterface \22m\22 \22\22\0A  Material \22interface\22\0A  Shape \22sphere\22 \22float radius\22 2\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 -2.3\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 1 800 1] \22float scale\22 100 \22bool twosided\22 true\0A  Shape \22sphere\22 \22float radius\22 0.6\0AAttributeEnd\0A\00", align 1
@s_iss40_med_trn = private unnamed_addr constant [1082 x i8] c"LookAt 0 0 0  0 0 1  0 1 0\0AMakeNamedMedium \22m\22 \22string type\22 \22homogeneous\22 \22spectrum sigma_a\22 [300 0 800 0] \22spectrum sigma_s\22 [300 0.05 800 0.05]\0AMediumInterface \22\22 \22m\22\0ACamera \22perspective\22 \22float fov\22 40\0ASampler \22independent\22 \22integer pixelsamples\22 64\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 2\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0AAttributeBegin\0A  ReverseOrientation\0A  MediumInterface \22m\22 \22m\22\0A  Material \22diffuse\22 \22spectrum reflectance\22 [300 0.5 800 0.5]\0A  Shape \22disk\22 \22float height\22 0.5 \22float radius\22 0.5\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 0.5\0A  MediumInterface \22m\22 \22\22\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 1 800 1] \22float scale\22 0.01 \22bool twosided\22 true\0A  Shape \22sphere\22 \22float radius\22 2\0AAttributeEnd\0AAttributeBegin\0A  Translate 0 0 -2.3\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 1 800 1] \22float scale\22 100 \22bool twosided\22 true\0A  Shape \22sphere\22 \22float radius\22 0.6\0AAttributeEnd\0A\00", align 1

define internal i1 @avg_film_rgb(ptr %film, ptr %out_rgb) nounwind {
entry:
  %img = alloca %struct.PbrtImage, align 8
  store %struct.PbrtImage zeroinitializer, ptr %img, align 8
  %ok_i = call i32 @pbrt_film_to_image(ptr %film, float 1.0, ptr %img)
  %ok_b = icmp ne i32 %ok_i, 0
  br i1 %ok_b, label %scan_init, label %fail
scan_init:
  %wp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 0
  %hp = getelementptr %struct.PbrtImage, ptr %img, i64 0, i32 1
  %w = load i32, ptr %wp, align 4
  %h = load i32, ptr %hp, align 4
  %n_i = mul i32 %w, %h
  %ok_n = icmp sgt i32 %n_i, 0
  br i1 %ok_n, label %y_loop, label %fail_free
y_loop:
  %y = phi i32 [ 0, %scan_init ], [ %y1, %y_next ]
  %sr = phi float [ 0.0, %scan_init ], [ %sr_y, %y_next ]
  %sg = phi float [ 0.0, %scan_init ], [ %sg_y, %y_next ]
  %sb = phi float [ 0.0, %scan_init ], [ %sb_y, %y_next ]
  %ok = phi i1 [ true, %scan_init ], [ %ok_y, %y_next ]
  %yd = icmp sge i32 %y, %h
  br i1 %yd, label %done, label %x_loop
x_loop:
  %x = phi i32 [ 0, %y_loop ], [ %x1, %x_step ]
  %sr_x = phi float [ %sr, %y_loop ], [ %sr_xn, %x_step ]
  %sg_x = phi float [ %sg, %y_loop ], [ %sg_xn, %x_step ]
  %sb_x = phi float [ %sb, %y_loop ], [ %sb_xn, %x_step ]
  %ok_x = phi i1 [ %ok, %y_loop ], [ %ok_xn, %x_step ]
  %xd = icmp sge i32 %x, %w
  br i1 %xd, label %y_next, label %x_step
x_step:
  %r = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 0, i32 0)
  %g = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 1, i32 0)
  %b = call float @pbrt_image_get_channel(ptr %img, i32 %x, i32 %y, i32 2, i32 0)
  %rf = fcmp oeq float %r, %r
  %gf = fcmp oeq float %g, %g
  %bf = fcmp oeq float %b, %b
  %ar = call float @llvm.fabs.f32(float %r)
  %ag = call float @llvm.fabs.f32(float %g)
  %ab = call float @llvm.fabs.f32(float %b)
  %rinf = fcmp olt float %ar, f0x7F7FFFFF
  %ginf = fcmp olt float %ag, f0x7F7FFFFF
  %binf = fcmp olt float %ab, f0x7F7FFFFF
  %k0 = and i1 %rf, %gf
  %k1 = and i1 %bf, %rinf
  %k2 = and i1 %ginf, %binf
  %k01 = and i1 %k0, %k1
  %k_pix = and i1 %k01, %k2
  %ok_xn = and i1 %ok_x, %k_pix
  %sr_xn = fadd float %sr_x, %r
  %sg_xn = fadd float %sg_x, %g
  %sb_xn = fadd float %sb_x, %b
  %x1 = add i32 %x, 1
  br label %x_loop
y_next:
  %sr_y = phi float [ %sr_x, %x_loop ]
  %sg_y = phi float [ %sg_x, %x_loop ]
  %sb_y = phi float [ %sb_x, %x_loop ]
  %ok_y = phi i1 [ %ok_x, %x_loop ]
  %y1 = add i32 %y, 1
  br label %y_loop
done:
  call void @lml_img_free(ptr %img)
  %nf = sitofp i32 %n_i to float
  %mr = fdiv float %sr, %nf
  %mg = fdiv float %sg, %nf
  %mb = fdiv float %sb, %nf
  %op0 = getelementptr float, ptr %out_rgb, i64 0
  %op1 = getelementptr float, ptr %out_rgb, i64 1
  %op2 = getelementptr float, ptr %out_rgb, i64 2
  store float %mr, ptr %op0, align 4
  store float %mg, ptr %op1, align 4
  store float %mb, ptr %op2, align 4
  ret i1 %ok
fail_free:
  call void @lml_img_free(ptr %img)
  br label %fail
fail:
  ret i1 false
}

define internal void @test_iss56_channels_and_render() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %rgb = alloca [3 x float], align 4
  %w0 = call i32 @pbrt_write_entire_file(ptr @p_iss56_bgrz, ptr @b_iss56_bgrz, i64 427)
  %w1 = call i32 @pbrt_write_entire_file(ptr @p_iss56_xyz, ptr @b_iss56_xyz, i64 393)
  %w2 = call i32 @pbrt_write_entire_file(ptr @p_iss56_ga, ptr @b_iss56_ga, i64 68)
  %w3 = call i32 @pbrt_write_entire_file(ptr @p_iss56_srgb, ptr @b_iss56_srgb, i64 69)
  %w01 = and i32 %w0, %w1
  %w23 = and i32 %w2, %w3
  %wa = and i32 %w01, %w23
  %wok = icmp ne i32 %wa, 0
  br i1 %wok, label %do_bgrz, label %fail_all

do_bgrz:
  ; 1. EXR (B,G,R,Z) with R=1,G=0,B=0,Z=5 -> must render pure RED (not blue!)
  %wb = call i32 @test_write_scene(ptr @p_iss56_sc2, ptr @s_iss56_bgrz)
  call void @pbrt_scene_init(ptr %sc)
  %pb = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc2, ptr %sc)
  %fb = call i32 @pbrt_scene_finalize(ptr %sc)
  %b0 = icmp ne i32 %wb, 0
  %b1 = icmp ne i32 %pb, 0
  %b2 = icmp ne i32 %fb, 0
  %b01 = and i1 %b0, %b1
  %bok = and i1 %b01, %b2
  br i1 %bok, label %run_bgrz, label %fail_bgrz

run_bgrz:
  call void @pbrt_render_volpath_film(ptr %sc)
  %film_b = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %ab_ok = call i1 @avg_film_rgb(ptr %film_b, ptr %rgb)
  call void @pbrt_scene_free(ptr %sc)
  %rp_b = getelementptr float, ptr %rgb, i64 0
  %gp_b = getelementptr float, ptr %rgb, i64 1
  %bp_b = getelementptr float, ptr %rgb, i64 2
  %rv_b = load float, ptr %rp_b, align 4
  %gv_b = load float, ptr %gp_b, align 4
  %bv_b = load float, ptr %bp_b, align 4
  %ag_b = call float @llvm.fabs.f32(float %gv_b)
  %ab_b = call float @llvm.fabs.f32(float %bv_b)
  %r_hi = fcmp ogt float %rv_b, 0.25
  %g_lo = fcmp olt float %ag_b, f0x3D4CCCCD
  %b_lo = fcmp olt float %ab_b, f0x3D4CCCCD
  %gb_lo = and i1 %g_lo, %b_lo
  %rgb_ok = and i1 %r_hi, %gb_lo
  %bgrz_ok = and i1 %ab_ok, %rgb_ok
  br label %do_xyz

fail_bgrz:
  call void @pbrt_scene_free(ptr %sc)
  br label %do_xyz

do_xyz:
  %ok1 = phi i1 [ %bgrz_ok, %run_bgrz ], [ false, %fail_bgrz ]
  ; 2. EXR (X,Y,Z) must be rejected
  %wx = call i32 @test_write_scene(ptr @p_iss56_sc2, ptr @s_iss56_xyz)
  call void @pbrt_scene_init(ptr %sc)
  %px = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc2, ptr %sc)
  call void @pbrt_scene_free(ptr %sc)
  %ok2 = icmp eq i32 %px, 0
  ; 3. PNG color_type=4 (Gray+Alpha) must be rejected
  %wg = call i32 @test_write_scene(ptr @p_iss56_sc2, ptr @s_iss56_ga)
  call void @pbrt_scene_init(ptr %sc)
  %pg = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc2, ptr %sc)
  call void @pbrt_scene_free(ptr %sc)
  %ok3 = icmp eq i32 %pg, 0
  ; 4. sRGB PNG color_type=2 must render finite positive warm color via volpath & wavefront
  %ws = call i32 @test_write_scene(ptr @p_iss56_sc2, ptr @s_iss56_srgb)
  call void @pbrt_scene_init(ptr %sc)
  %ps = call i32 @pbrt_parse_scene_file(ptr @p_iss56_sc2, ptr %sc)
  %fs = call i32 @pbrt_scene_finalize(ptr %sc)
  %s0 = icmp ne i32 %ps, 0
  %s1 = icmp ne i32 %fs, 0
  %sok = and i1 %s0, %s1
  br i1 %sok, label %run_srgb, label %fail_srgb

run_srgb:
  call void @pbrt_render_wavefront_film(ptr %sc)
  %film_s = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %as_ok = call i1 @avg_film_rgb(ptr %film_s, ptr %rgb)
  call void @pbrt_scene_free(ptr %sc)
  %rp_s = getelementptr float, ptr %rgb, i64 0
  %gp_s = getelementptr float, ptr %rgb, i64 1
  %bp_s = getelementptr float, ptr %rgb, i64 2
  %rv_s = load float, ptr %rp_s, align 4
  %gv_s = load float, ptr %gp_s, align 4
  %bv_s = load float, ptr %bp_s, align 4
  %s_rg = fcmp ogt float %rv_s, %gv_s
  %s_gb = fcmp ogt float %gv_s, %bv_s
  %s_bp = fcmp ogt float %bv_s, 0.0
  %s_01 = and i1 %s_rg, %s_gb
  %s_ord = and i1 %s_01, %s_bp
  %ok4 = and i1 %as_ok, %s_ord
  br label %finish

fail_srgb:
  call void @pbrt_scene_free(ptr %sc)
  br label %finish

finish:
  %ok4_f = phi i1 [ %ok4, %run_srgb ], [ false, %fail_srgb ]
  %a12 = and i1 %ok1, %ok2
  %a34 = and i1 %ok3, %ok4_f
  %all_ok = and i1 %a12, %a34
  %rm0 = call i32 @lml_fs_remove(ptr @p_iss56_bgrz)
  %rm1 = call i32 @lml_fs_remove(ptr @p_iss56_xyz)
  %rm2 = call i32 @lml_fs_remove(ptr @p_iss56_ga)
  %rm3 = call i32 @lml_fs_remove(ptr @p_iss56_srgb)
  %rm4 = call i32 @lml_fs_remove(ptr @p_iss56_sc2)
  %rec = zext i1 %all_ok to i32
  call void @lml_test_record(ptr @n_iss56_ch, i32 %rec)
  ret void

fail_all:
  call void @lml_test_record(ptr @n_iss56_ch, i32 0)
  ret void
}

define internal void @iss39_patch_dt_scene(ptr %sc, float %z_light, float %emit_i) nounwind {
entry:
  %lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lts = load ptr, ptr %lts_p, align 8
  %pz = getelementptr %struct.PbrtLight, ptr %lts, i64 0, i32 4, i32 2
  store float %z_light, ptr %pz, align 4
  %scp = getelementptr %struct.PbrtLight, ptr %lts, i64 0, i32 3
  %sc_eff = fdiv float %emit_i, f0x42D5B6BB
  store float %sc_eff, ptr %scp, align 4
  ret void
}

define internal float @iss39_render_mean(ptr %txt, i64 %len, i1 %use_wf, i1 %patch_dt, float %z_light, float %emit_l, ptr %out_ok) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %rgb = alloca [3 x float], align 4
  %w = call i32 @pbrt_write_entire_file(ptr @p_iss39_sc, ptr %txt, i64 %len)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @p_iss39_sc, ptr %sc)
  %wp0 = icmp ne i32 %w, 0
  %wp1 = icmp ne i32 %p, 0
  %wp = and i1 %wp0, %wp1
  br i1 %wp, label %maybe_patch, label %fail
maybe_patch:
  br i1 %patch_dt, label %do_patch, label %finalize
do_patch:
  call void @iss39_patch_dt_scene(ptr %sc, float %z_light, float %emit_l)
  br label %finalize
finalize:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %fok = icmp ne i32 %f, 0
  br i1 %fok, label %render, label %fail
render:
  br i1 %use_wf, label %r_wf, label %r_vp
r_wf:
  call void @pbrt_render_wavefront_film(ptr %sc)
  br label %avg
r_vp:
  call void @pbrt_render_volpath_film(ptr %sc)
  br label %avg
avg:
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %aok = call i1 @avg_film_rgb(ptr %film, ptr %rgb)
  call void @pbrt_scene_free(ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_iss39_sc)
  %rp = getelementptr float, ptr %rgb, i64 0
  %gp = getelementptr float, ptr %rgb, i64 1
  %bp = getelementptr float, ptr %rgb, i64 2
  %rv = load float, ptr %rp, align 4
  %gv = load float, ptr %gp, align 4
  %bv = load float, ptr %bp, align 4
  %s0 = fadd float %rv, %gv
  %s1 = fadd float %s0, %bv
  %mean = fdiv float %s1, 3.0
  store i1 %aok, ptr %out_ok, align 1
  ret float %mean
fail:
  call void @pbrt_scene_free(ptr %sc)
  %rm2 = call i32 @lml_fs_remove(ptr @p_iss39_sc)
  store i1 false, ptr %out_ok, align 1
  ret float 0.0
}

define internal void @test_iss39_wavefront_null_dt() nounwind {
entry:
  %ok_p = alloca i1, align 1
  ; Compute gamma(7) * 100 in current precision (works in both FP32 and FP64)
  %u1 = call float @lml_next_float_up(float 1.0)
  %ulp1 = fsub float %u1, 1.0
  %eps = fmul float %ulp1, 0.5
  %ne = fmul float %eps, 7.0
  %den = fsub float 1.0, %ne
  %g7 = fdiv float %ne, %den
  %d = fmul float %g7, 100.0
  %hd = fmul float %d, 0.5
  %z_light = fadd float 100.0, %hd
  %emit_l = fdiv float 500000.0, %d

  ; 1. 70 null planes (> +64 cap)
  %r70_vp = call float @iss39_render_mean(ptr @s_iss39_p70, i64 8124, i1 false, i1 false, float 0.0, float 0.0, ptr %ok_p)
  %k70_a = load i1, ptr %ok_p, align 1
  %r70_wf = call float @iss39_render_mean(ptr @s_iss39_p70, i64 8124, i1 true, i1 false, float 0.0, float 0.0, ptr %ok_p)
  %k70_b = load i1, ptr %ok_p, align 1
  %r70_pos = fcmp ogt float %r70_vp, f0x3DCCCCCD
  %r70_rat = fdiv float %r70_wf, %r70_vp
  %r70_err = fsub float %r70_rat, 1.0
  %r70_ae = call float @llvm.fabs.f32(float %r70_err)
  %r70_close = fcmp olt float %r70_ae, f0x3D4CCCCD
  %k70_0 = and i1 %k70_a, %k70_b
  %k70_1 = and i1 %r70_pos, %r70_close
  %ok_70 = and i1 %k70_0, %k70_1

  ; 2. High-coord DiffuseTransmission pureTrans (0, 0.8) -> 0 in both volpath and wavefront
  %op_vp = call float @iss39_render_mean(ptr @s_iss39_dtp, i64 576, i1 false, i1 true, float %z_light, float %emit_l, ptr %ok_p)
  %kop_a = load i1, ptr %ok_p, align 1
  %op_wf = call float @iss39_render_mean(ptr @s_iss39_dtp, i64 576, i1 true, i1 true, float %z_light, float %emit_l, ptr %ok_p)
  %kop_b = load i1, ptr %ok_p, align 1
  %op_vz = fcmp olt float %op_vp, f0x358637BD
  %op_wz = fcmp olt float %op_wf, f0x358637BD
  %kop_0 = and i1 %kop_a, %kop_b
  %kop_1 = and i1 %op_vz, %op_wz
  %ok_op = and i1 %kop_0, %kop_1

  ; 3. High-coord DiffuseTransmission both (0.05, 0.8) -> bright in both volpath and wavefront
  %ob_vp = call float @iss39_render_mean(ptr @s_iss39_dtb, i64 582, i1 false, i1 true, float %z_light, float %emit_l, ptr %ok_p)
  %kob_a = load i1, ptr %ok_p, align 1
  %ob_wf = call float @iss39_render_mean(ptr @s_iss39_dtb, i64 582, i1 true, i1 true, float %z_light, float %emit_l, ptr %ok_p)
  %kob_b = load i1, ptr %ok_p, align 1
  %ob_pos = fcmp ogt float %ob_vp, 0.25
  %ob_rat = fdiv float %ob_wf, %ob_vp
  %ob_err = fsub float %ob_rat, 1.0
  %ob_ae = call float @llvm.fabs.f32(float %ob_err)
  %ob_close = fcmp olt float %ob_ae, f0x3D4CCCCD
  %kob_0 = and i1 %kob_a, %kob_b
  %kob_1 = and i1 %ob_pos, %ob_close
  %ok_ob = and i1 %kob_0, %kob_1

  %ok_ab = and i1 %ok_70, %ok_op
  %all_ok = and i1 %ok_ab, %ok_ob
  %rec = zext i1 %all_ok to i32
  call void @lml_test_record(ptr @n_iss39_wf, i32 %rec)
  ret void
}

define internal float @iss40_render_mean(ptr %txt, i64 %len, i1 %patch_outer, ptr %out_ok) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %rgb = alloca [3 x float], align 4
  %if_mat = alloca %struct.PbrtMaterial, align 8
  %w = call i32 @pbrt_write_entire_file(ptr @p_iss40_sc, ptr %txt, i64 %len)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @p_iss40_sc, ptr %sc)
  %o0 = icmp ne i32 %w, 0
  %o1 = icmp ne i32 %p, 0
  %ok_p = and i1 %o0, %o1
  br i1 %ok_p, label %maybe_patch, label %fail

maybe_patch:
  br i1 %patch_outer, label %patch_init, label %finalize

patch_init:
  store %struct.PbrtMaterial zeroinitializer, ptr %if_mat, align 8
  %if_k = getelementptr %struct.PbrtMaterial, ptr %if_mat, i64 0, i32 0
  store i32 6, ptr %if_k, align 4
  %if_mid = call i32 @pbrt_scene_add_material(ptr %sc, ptr %if_mat)
  %shp_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 29
  %nsh_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 30
  %shps = load ptr, ptr %shp_p, align 8
  %nsh = load i32, ptr %nsh_p, align 4
  %if_ok = icmp sge i32 %if_mid, 0
  br i1 %if_ok, label %patch_loop, label %fail

patch_loop:
  %si = phi i32 [ 0, %patch_init ], [ %si1, %patch_next ]
  %patched = phi i32 [ 0, %patch_init ], [ %patched_n, %patch_next ]
  %done_s = icmp sge i32 %si, %nsh
  br i1 %done_s, label %patch_done, label %patch_body

patch_body:
  %si64 = zext nneg i32 %si to i64
  %sp = getelementptr %struct.PbrtShape, ptr %shps, i64 %si64
  %sk_p = getelementptr %struct.PbrtShape, ptr %sp, i64 0, i32 0
  %sr_p = getelementptr %struct.PbrtShape, ptr %sp, i64 0, i32 2
  %sm_p = getelementptr %struct.PbrtShape, ptr %sp, i64 0, i32 9
  %sa_p = getelementptr %struct.PbrtShape, ptr %sp, i64 0, i32 10
  %sk = load i32, ptr %sk_p, align 4
  %sr = load float, ptr %sr_p, align 4
  %sa = load i32, ptr %sa_p, align 4
  %is_sph = icmp eq i32 %sk, 0
  %has_al = icmp sge i32 %sa, 0
  %big_r = fcmp ogt float %sr, 1.0
  %hit0 = and i1 %is_sph, %has_al
  %hit = and i1 %hit0, %big_r
  br i1 %hit, label %do_patch, label %patch_next

do_patch:
  store i32 %if_mid, ptr %sm_p, align 4
  %patched_inc = add i32 %patched, 1
  br label %patch_next

patch_next:
  %patched_n = phi i32 [ %patched, %patch_body ], [ %patched_inc, %do_patch ]
  %si1 = add i32 %si, 1
  br label %patch_loop

patch_done:
  %one_patched = icmp eq i32 %patched, 1
  br i1 %one_patched, label %finalize, label %fail

finalize:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %o2 = icmp ne i32 %f, 0
  br i1 %o2, label %run, label %fail

run:
  call void @pbrt_render_volpath_film(ptr %sc)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %aok = call i1 @avg_film_rgb(ptr %film, ptr %rgb)
  call void @pbrt_scene_free(ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_iss40_sc)
  %rp = getelementptr float, ptr %rgb, i64 0
  %gp = getelementptr float, ptr %rgb, i64 1
  %bp = getelementptr float, ptr %rgb, i64 2
  %rv = load float, ptr %rp, align 4
  %gv = load float, ptr %gp, align 4
  %bv = load float, ptr %bp, align 4
  %s0 = fadd float %rv, %gv
  %s1 = fadd float %s0, %bv
  %mean = fdiv float %s1, 3.0
  %ma = call float @llvm.fabs.f32(float %mean)
  %mf = fcmp olt float %ma, f0x7F800000
  %all_ok = and i1 %aok, %mf
  store i1 %all_ok, ptr %out_ok, align 1
  ret float %mean
fail:
  call void @pbrt_scene_free(ptr %sc)
  %rm2 = call i32 @lml_fs_remove(ptr @p_iss40_sc)
  store i1 false, ptr %out_ok, align 1
  ret float 0.0
}

define internal i1 @iss40_check_pair(ptr %ref_txt, i64 %ref_len, ptr %trn_txt, i64 %trn_len) nounwind {
entry:
  %ok_p = alloca i1, align 1
  %m_ref = call float @iss40_render_mean(ptr %ref_txt, i64 %ref_len, i1 false, ptr %ok_p)
  %k_ref = load i1, ptr %ok_p, align 1
  %m_trn = call float @iss40_render_mean(ptr %trn_txt, i64 %trn_len, i1 true, ptr %ok_p)
  %k_trn = load i1, ptr %ok_p, align 1
  %r_ok = fcmp ogt float %m_ref, 0.5
  %rat = fdiv float %m_trn, %m_ref
  %err = fsub float %rat, 1.0
  %ae = call float @llvm.fabs.f32(float %err)
  %rat_ok = fcmp olt float %ae, f0x3DA3D70A
  %k0 = and i1 %k_ref, %k_trn
  %k1 = and i1 %r_ok, %rat_ok
  %res = and i1 %k0, %k1
  ret i1 %res
}

define internal void @test_iss40_volpath_trans_mis() nounwind {
entry:
  %k0 = call i1 @iss40_check_pair(ptr @s_iss40_nmed_ref, i64 768, ptr @s_iss40_nmed_trn, i64 887)
  %k1 = call i1 @iss40_check_pair(ptr @s_iss40_med_ref, i64 962, ptr @s_iss40_med_trn, i64 1081)
  %ok = and i1 %k0, %k1
  %rec = zext i1 %ok to i32
  call void @lml_test_record(ptr @n_iss40_vp, i32 %rec)
  ret void
}

; ============================================================================
; ISS-57: Piecewise-linear & named spectrum emission tabulation
; ============================================================================
%struct.PbrtEmission = type { ptr, float, float, float, [471 x float] }

@n_iss57 = private unnamed_addr constant [31 x i8] c"parity/iss57_spectrum_emission\00", align 1
@p_iss57_sc = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss57_sc.pbrt\00", align 1
@s57_inf_1 = private unnamed_addr constant [324 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 [300 1 800 1]\0A\00", align 1
@s57_inf_10 = private unnamed_addr constant [326 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 [300 10 800 10]\0A\00", align 1
@s57_dist_1 = private unnamed_addr constant [447 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22distant\22 \22point3 from\22 [0 0 -5] \22point3 to\22 [0 0 0] \22spectrum L\22 [300 1 800 1]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.8 0.8 0.8]\0AShape \22disk\22 \22float radius\22 3\0A\00", align 1
@s57_dist_10 = private unnamed_addr constant [449 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22distant\22 \22point3 from\22 [0 0 -5] \22point3 to\22 [0 0 0] \22spectrum L\22 [300 10 800 10]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.8 0.8 0.8]\0AShape \22disk\22 \22float radius\22 3\0A\00", align 1
@s57_pt_1 = private unnamed_addr constant [425 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [0 0 -2] \22spectrum I\22 [300 1 800 1]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.8 0.8 0.8]\0AShape \22disk\22 \22float radius\22 3\0A\00", align 1
@s57_pt_10 = private unnamed_addr constant [427 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22point\22 \22point3 from\22 [0 0 -2] \22spectrum I\22 [300 10 800 10]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.8 0.8 0.8]\0AShape \22disk\22 \22float radius\22 3\0A\00", align 1
@s57_sp_1 = private unnamed_addr constant [444 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22spot\22 \22point3 from\22 [0 0 -2] \22point3 to\22 [0 0 0] \22spectrum I\22 [300 1 800 1]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.8 0.8 0.8]\0AShape \22disk\22 \22float radius\22 3\0A\00", align 1
@s57_sp_10 = private unnamed_addr constant [446 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22spot\22 \22point3 from\22 [0 0 -2] \22point3 to\22 [0 0 0] \22spectrum I\22 [300 10 800 10]\0AMaterial \22diffuse\22 \22rgb reflectance\22 [0.8 0.8 0.8]\0AShape \22disk\22 \22float radius\22 3\0A\00", align 1
@s57_al_1 = private unnamed_addr constant [457 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0AAttributeBegin\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 1 800 1] \22bool twosided\22 true\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  Shape \22disk\22 \22float radius\22 3\0AAttributeEnd\0A\00", align 1
@s57_al_10 = private unnamed_addr constant [459 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0AAttributeBegin\0A  AreaLightSource \22diffuse\22 \22spectrum L\22 [300 10 800 10] \22bool twosided\22 true\0A  Material \22diffuse\22 \22rgb reflectance\22 [0 0 0]\0A  Shape \22disk\22 \22float radius\22 3\0AAttributeEnd\0A\00", align 1
@s57_d65 = private unnamed_addr constant [325 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 \22stdillum-D65\22\0A\00", align 1
@s57_illum_a = private unnamed_addr constant [323 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 \22stdillum-A\22\0A\00", align 1
@s57_green = private unnamed_addr constant [324 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 [500 1 600 1]\0A\00", align 1
@s57_zero = private unnamed_addr constant [324 x i8] c"LookAt 0 0 -3  0 0 0  0 1 0\0ACamera \22perspective\22 \22float fov\22 30\0ASampler \22independent\22 \22integer pixelsamples\22 4\0AIntegrator \22volpath\22 \22string lightsampler\22 \22uniform\22 \22integer maxdepth\22 1\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0APixelFilter \22box\22\0AWorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 [300 0 800 0]\0A\00", align 1
@s57_bad_odd = private unnamed_addr constant [60 x i8] c"WorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 [300 1 800]\0A\00", align 1
@s57_bad_ord = private unnamed_addr constant [62 x i8] c"WorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 [600 1 500 1]\0A\00", align 1
@s57_bad_nm = private unnamed_addr constant [67 x i8] c"WorldBegin\0ALightSource \22infinite\22 \22spectrum L\22 \22no-such-spectrum\22\0A\00", align 1

define internal i1 @iss57_render_avg(ptr %txt, i64 %len, ptr %out_rgb, ptr %out_tag, ptr %out_y, ptr %out_sc) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %w = call i32 @pbrt_write_entire_file(ptr @p_iss57_sc, ptr %txt, i64 %len)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @p_iss57_sc, ptr %sc)
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nl = load i32, ptr %nl_p, align 4
  %o0 = icmp ne i32 %w, 0
  %o1 = icmp ne i32 %p, 0
  %o2 = icmp sge i32 %nl, 1
  %o01 = and i1 %o0, %o1
  %ok_p = and i1 %o01, %o2
  br i1 %ok_p, label %read_lt, label %fail

read_lt:
  %lts_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 18
  %lts = load ptr, ptr %lts_p, align 8
  %tag_p = getelementptr %struct.PbrtLight, ptr %lts, i64 0, i32 17
  %src_p = getelementptr %struct.PbrtLight, ptr %lts, i64 0, i32 18
  %sc_p = getelementptr %struct.PbrtLight, ptr %lts, i64 0, i32 3
  %tag_v = load i32, ptr %tag_p, align 4
  %src_v = load ptr, ptr %src_p, align 8
  %sc_v = load float, ptr %sc_p, align 4
  store i32 %tag_v, ptr %out_tag, align 4
  store float %sc_v, ptr %out_sc, align 4
  %is_t2 = icmp eq i32 %tag_v, 2
  %has_src = icmp ne ptr %src_v, null
  %rd_y = and i1 %is_t2, %has_src
  br i1 %rd_y, label %load_y, label %zero_y

load_y:
  %yp = getelementptr %struct.PbrtEmission, ptr %src_v, i64 0, i32 2
  %yv = load float, ptr %yp, align 4
  store float %yv, ptr %out_y, align 4
  br label %fin

zero_y:
  store float 0.0, ptr %out_y, align 4
  br label %fin

fin:
  %f = call i32 @pbrt_scene_finalize(ptr %sc)
  %f_ok = icmp ne i32 %f, 0
  br i1 %f_ok, label %run, label %fail

run:
  call void @pbrt_render_volpath_film(ptr %sc)
  %film = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 1
  %aok = call i1 @avg_film_rgb(ptr %film, ptr %out_rgb)
  call void @pbrt_scene_free(ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_iss57_sc)
  ret i1 %aok

fail:
  call void @pbrt_scene_free(ptr %sc)
  %rm2 = call i32 @lml_fs_remove(ptr @p_iss57_sc)
  ret i1 false
}

define internal i1 @iss57_check_scale_pair(ptr %t1, i64 %l1, ptr %t10, i64 %l10) nounwind {
entry:
  %rgb1 = alloca [3 x float], align 4
  %rgb10 = alloca [3 x float], align 4
  %tag1 = alloca i32, align 4
  %tag10 = alloca i32, align 4
  %y1 = alloca float, align 4
  %y10 = alloca float, align 4
  %sc1 = alloca float, align 4
  %sc10 = alloca float, align 4
  %ok1 = call i1 @iss57_render_avg(ptr %t1, i64 %l1, ptr %rgb1, ptr %tag1, ptr %y1, ptr %sc1)
  %ok10 = call i1 @iss57_render_avg(ptr %t10, i64 %l10, ptr %rgb10, ptr %tag10, ptr %y10, ptr %sc10)
  %tv1 = load i32, ptr %tag1, align 4
  %tv10 = load i32, ptr %tag10, align 4
  %yv1 = load float, ptr %y1, align 4
  %yv10 = load float, ptr %y10, align 4
  %r1 = load float, ptr %rgb1, align 4
  %g1p = getelementptr float, ptr %rgb1, i64 1
  %b1p = getelementptr float, ptr %rgb1, i64 2
  %g1 = load float, ptr %g1p, align 4
  %b1 = load float, ptr %b1p, align 4
  %r10 = load float, ptr %rgb10, align 4
  %g10p = getelementptr float, ptr %rgb10, i64 1
  %b10p = getelementptr float, ptr %rgb10, i64 2
  %g10 = load float, ptr %g10p, align 4
  %b10 = load float, ptr %b10p, align 4
  %tv1_ok = icmp eq i32 %tv1, 2
  %tv10_ok = icmp eq i32 %tv10, 2
  %t_ok = and i1 %tv1_ok, %tv10_ok
  %y_rat = fdiv float %yv10, %yv1
  %y_err = fsub float %y_rat, 10.0
  %y_ae = call float @llvm.fabs.f32(float %y_err)
  %y_pos = fcmp ogt float %yv1, 0.0
  %y_lt = fcmp olt float %y_ae, f0x3C23D70A
  %y_ok = and i1 %y_pos, %y_lt
  %g_pos = fcmp ogt float %g1, f0x3A83126F
  %dr = fdiv float %r10, %r1
  %dg = fdiv float %g10, %g1
  %db = fdiv float %b10, %b1
  %dr1 = fsub float %dr, 1.0
  %dg1 = fsub float %dg, 1.0
  %db1 = fsub float %db, 1.0
  %er = call float @llvm.fabs.f32(float %dr1)
  %eg = call float @llvm.fabs.f32(float %dg1)
  %eb = call float @llvm.fabs.f32(float %db1)
  %er_ok = fcmp olt float %er, f0x3C23D70A
  %eg_ok = fcmp olt float %eg, f0x3C23D70A
  %eb_ok = fcmp olt float %eb, f0x3C23D70A
  %c_ok0 = and i1 %er_ok, %eg_ok
  %c_ok = and i1 %c_ok0, %eb_ok
  %k0 = and i1 %ok1, %ok10
  %k1 = and i1 %t_ok, %y_ok
  %k2 = and i1 %g_pos, %c_ok
  %k01 = and i1 %k0, %k1
  %res = and i1 %k01, %k2
  ret i1 %res
}

define internal i1 @iss57_expect_parse_fail(ptr %txt, i64 %len) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %w = call i32 @pbrt_write_entire_file(ptr @p_iss57_sc, ptr %txt, i64 %len)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @p_iss57_sc, ptr %sc)
  call void @pbrt_scene_free(ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_iss57_sc)
  %w_ok = icmp ne i32 %w, 0
  %p_fail = icmp eq i32 %p, 0
  %res = and i1 %w_ok, %p_fail
  ret i1 %res
}

define internal void @test_iss57_spectrum_emission() nounwind {
entry:
  %rgb = alloca [3 x float], align 4
  %tag = alloca i32, align 4
  %yv = alloca float, align 4
  %scv = alloca float, align 4

  ; 1. Scale invariance ([300 10 800 10] vs [300 1 800 1]) across all 5 fixed light types
  %k_inf = call i1 @iss57_check_scale_pair(ptr @s57_inf_1, i64 323, ptr @s57_inf_10, i64 325)
  %k_dist = call i1 @iss57_check_scale_pair(ptr @s57_dist_1, i64 446, ptr @s57_dist_10, i64 448)
  %k_pt = call i1 @iss57_check_scale_pair(ptr @s57_pt_1, i64 424, ptr @s57_pt_10, i64 426)
  %k_sp = call i1 @iss57_check_scale_pair(ptr @s57_sp_1, i64 443, ptr @s57_sp_10, i64 445)
  %k_al = call i1 @iss57_check_scale_pair(ptr @s57_al_1, i64 456, ptr @s57_al_10, i64 458)

  ; 2. Equal-Energy chromaticity for flat [300 1 800 1] in sRGB (R/G ~ 1.27, B/G ~ 0.96)
  %e_ok = call i1 @iss57_render_avg(ptr @s57_inf_1, i64 323, ptr %rgb, ptr %tag, ptr %yv, ptr %scv)
  %er_v = load float, ptr %rgb, align 4
  %eg_p = getelementptr float, ptr %rgb, i64 1
  %eb_p = getelementptr float, ptr %rgb, i64 2
  %eg_v = load float, ptr %eg_p, align 4
  %eb_v = load float, ptr %eb_p, align 4
  %e_rg = fdiv float %er_v, %eg_v
  %e_bg = fdiv float %eb_v, %eg_v
  %e_rg_lo = fcmp ogt float %e_rg, f0x3F933333
  %e_rg_hi = fcmp olt float %e_rg, f0x3FB33333
  %e_rg_ok = and i1 %e_rg_lo, %e_rg_hi
  %e_bg_lo = fcmp ogt float %e_bg, f0x3F59999A
  %e_bg_hi = fcmp olt float %e_bg, f0x3F88F5C3
  %e_bg_ok = and i1 %e_bg_lo, %e_bg_hi
  %e_chr0 = and i1 %e_ok, %e_rg_ok
  %e_chr = and i1 %e_chr0, %e_bg_ok

  ; 3. Named spectrum stdillum-D65 (tag == 2, y > 0, neutral R ~ G ~ B)
  %d_ok = call i1 @iss57_render_avg(ptr @s57_d65, i64 324, ptr %rgb, ptr %tag, ptr %yv, ptr %scv)
  %d_t = load i32, ptr %tag, align 4
  %d_y = load float, ptr %yv, align 4
  %dr_v = load float, ptr %rgb, align 4
  %dg_v = load float, ptr %eg_p, align 4
  %db_v = load float, ptr %eb_p, align 4
  %d_rg = fdiv float %dr_v, %dg_v
  %d_bg = fdiv float %db_v, %dg_v
  %d_rg_lo = fcmp ogt float %d_rg, f0x3F733333
  %d_rg_hi = fcmp olt float %d_rg, f0x3F866666
  %d_rg_ok = and i1 %d_rg_lo, %d_rg_hi
  %d_bg_lo = fcmp ogt float %d_bg, f0x3F733333
  %d_bg_hi = fcmp olt float %d_bg, f0x3F866666
  %d_bg_ok = and i1 %d_bg_lo, %d_bg_hi
  %d_t_ok = icmp eq i32 %d_t, 2
  %d_y_ok = fcmp ogt float %d_y, 0.0
  %d_meta = and i1 %d_t_ok, %d_y_ok
  %d_all0 = and i1 %d_ok, %d_meta
  %d_all1 = and i1 %d_rg_ok, %d_bg_ok
  %d_all = and i1 %d_all0, %d_all1

  ; 4. Named spectrum stdillum-A (tag == 2, warm R > G > B)
  %a_ok = call i1 @iss57_render_avg(ptr @s57_illum_a, i64 322, ptr %rgb, ptr %tag, ptr %yv, ptr %scv)
  %a_t = load i32, ptr %tag, align 4
  %a_y = load float, ptr %yv, align 4
  %ar_v = load float, ptr %rgb, align 4
  %ag_v = load float, ptr %eg_p, align 4
  %ab_v = load float, ptr %eb_p, align 4
  %a_t_ok = icmp eq i32 %a_t, 2
  %a_y_ok = fcmp ogt float %a_y, 0.0
  %a_meta = and i1 %a_t_ok, %a_y_ok
  %a_w0 = fcmp ogt float %ar_v, %ag_v
  %a_w1 = fcmp ogt float %ag_v, %ab_v
  %a_warm = and i1 %a_w0, %a_w1
  %a_all0 = and i1 %a_ok, %a_meta
  %a_all = and i1 %a_all0, %a_warm

  ; 5. Narrow inline spectrum [500 1 600 1] (0 outside bounds -> green-dominant)
  %g_ok = call i1 @iss57_render_avg(ptr @s57_green, i64 323, ptr %rgb, ptr %tag, ptr %yv, ptr %scv)
  %g_t = load i32, ptr %tag, align 4
  %gr_v = load float, ptr %rgb, align 4
  %gg_v = load float, ptr %eg_p, align 4
  %gb_v = load float, ptr %eb_p, align 4
  %g_d0 = fcmp ogt float %gg_v, %gr_v
  %g_d1 = fcmp ogt float %gg_v, %gb_v
  %g_dom = and i1 %g_d0, %g_d1
  %g_t_ok = icmp eq i32 %g_t, 2
  %g_all0 = and i1 %g_ok, %g_t_ok
  %g_all = and i1 %g_all0, %g_dom

  ; 6. Zero spectrum [300 0 800 0] -> effective scale == 0.0, finite zero RGB
  %z_ok = call i1 @iss57_render_avg(ptr @s57_zero, i64 323, ptr %rgb, ptr %tag, ptr %yv, ptr %scv)
  %z_t = load i32, ptr %tag, align 4
  %z_y = load float, ptr %yv, align 4
  %z_sc = load float, ptr %scv, align 4
  %z_t_ok = icmp eq i32 %z_t, 2
  %z_y_ok = fcmp oeq float %z_y, 0.0
  %z_sc_ok = fcmp oeq float %z_sc, 0.0
  %z_01 = and i1 %z_ok, %z_t_ok
  %z_all0 = and i1 %z_01, %z_y_ok
  %z_all = and i1 %z_all0, %z_sc_ok

  ; 7. Invalid inline/named spectra fail parsing
  %bf_odd = call i1 @iss57_expect_parse_fail(ptr @s57_bad_odd, i64 59)
  %bf_ord = call i1 @iss57_expect_parse_fail(ptr @s57_bad_ord, i64 61)
  %bf_nm = call i1 @iss57_expect_parse_fail(ptr @s57_bad_nm, i64 66)
  %bf_01 = and i1 %bf_odd, %bf_ord
  %bf_all = and i1 %bf_01, %bf_nm

  %p0a = and i1 %k_inf, %k_dist
  %p0b = and i1 %k_pt, %k_sp
  %p0 = and i1 %p0a, %p0b
  %p1a = and i1 %k_al, %e_chr
  %p1b = and i1 %d_all, %a_all
  %p1 = and i1 %p1a, %p1b
  %p2a = and i1 %g_all, %z_all
  %p2 = and i1 %p2a, %bf_all
  %p01 = and i1 %p0, %p1
  %all_ok = and i1 %p01, %p2
  %rec = zext i1 %all_ok to i32
  call void @lml_test_record(ptr @n_iss57, i32 %rec)
  ret void
}

; ============================================================================
; ISS-58: Ignore AreaLightSource on "interface" / "none" / "" materials
; ============================================================================
@n_iss58 = private unnamed_addr constant [34 x i8] c"parity/iss58_interface_area_light\00", align 1
@p_iss58_sc = private unnamed_addr constant [29 x i8] c"build/test_tmp/iss58_sc.pbrt\00", align 1
@s58_if_sph = private unnamed_addr constant [107 x i8] c"WorldBegin\0AMaterial \22interface\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AShape \22sphere\22 \22float radius\22 1\0A\00", align 1
@s58_none_sph = private unnamed_addr constant [102 x i8] c"WorldBegin\0AMaterial \22none\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AShape \22sphere\22 \22float radius\22 1\0A\00", align 1
@s58_emp_tri = private unnamed_addr constant [144 x i8] c"WorldBegin\0AMaterial \22\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AShape \22trianglemesh\22 \22integer indices\22 [0 1 2] \22point3 P\22 [0 0 0 1 0 0 0 1 0]\0A\00", align 1
@s58_nm_curv = private unnamed_addr constant [189 x i8] c"WorldBegin\0AMakeNamedMaterial \22m\22 \22string type\22 \22interface\22\0ANamedMaterial \22m\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AShape \22curve\22 \22point3 P\22 [0 0 0 0 1 0 1 1 0 1 0 0] \22float width\22 0.1\0A\00", align 1
@s58_if_bl = private unnamed_addr constant [161 x i8] c"WorldBegin\0AMaterial \22interface\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AShape \22bilinearmesh\22 \22integer indices\22 [0 1 2 3] \22point3 P\22 [0 0 0 1 0 0 0 1 0 1 1 0]\0A\00", align 1
@s58_ctrl = private unnamed_addr constant [105 x i8] c"WorldBegin\0AMaterial \22diffuse\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AShape \22sphere\22 \22float radius\22 1\0A\00", align 1

define internal i1 @iss58_check(ptr %txt, i64 %len, i32 %exp_lights, i32 %exp_meshes, i1 %chk_if_mat) nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %w = call i32 @pbrt_write_entire_file(ptr @p_iss58_sc, ptr %txt, i64 %len)
  call void @pbrt_scene_init(ptr %sc)
  %p = call i32 @pbrt_parse_scene_file(ptr @p_iss58_sc, ptr %sc)
  %nl_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 19
  %nm_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 10
  %nl = load i32, ptr %nl_p, align 4
  %nm = load i32, ptr %nm_p, align 4
  %w_ok = icmp ne i32 %w, 0
  %p_ok = icmp ne i32 %p, 0
  %l_ok = icmp eq i32 %nl, %exp_lights
  %chk_m = icmp sge i32 %exp_meshes, 0
  %m_eq = icmp eq i32 %nm, %exp_meshes
  %m_ok = select i1 %chk_m, i1 %m_eq, i1 true
  br i1 %chk_if_mat, label %verify_mat, label %done

verify_mat:
  %mats_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 15
  %nmat_p = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 16
  %mats = load ptr, ptr %mats_p, align 8
  %nmat = load i32, ptr %nmat_p, align 4
  %has_mp = icmp ne ptr %mats, null
  %has_mc = icmp sge i32 %nmat, 2
  %has_m = and i1 %has_mp, %has_mc
  br i1 %has_m, label %load_mk, label %mat_bad

load_mk:
  %last_mi = sub i32 %nmat, 1
  %last_m64 = sext i32 %last_mi to i64
  %mkp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %last_m64, i32 0
  %mk = load i32, ptr %mkp, align 4
  %mk_ok = icmp eq i32 %mk, 6
  br label %done

mat_bad:
  br label %done

done:
  %mat_ok = phi i1 [ true, %entry ], [ %mk_ok, %load_mk ], [ false, %mat_bad ]
  call void @pbrt_scene_free(ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_iss58_sc)
  %k0 = and i1 %w_ok, %p_ok
  %k1 = and i1 %l_ok, %m_ok
  %k01 = and i1 %k0, %k1
  %res = and i1 %k01, %mat_ok
  ret i1 %res
}

define internal void @test_iss58_interface_area_light() nounwind {
entry:
  call void @pbrt_set_quiet(i32 1)
  %k0 = call i1 @iss58_check(ptr @s58_if_sph, i64 106, i32 0, i32 -1, i1 true)
  %k1 = call i1 @iss58_check(ptr @s58_none_sph, i64 101, i32 0, i32 -1, i1 true)
  %k2 = call i1 @iss58_check(ptr @s58_emp_tri, i64 143, i32 0, i32 -1, i1 true)
  %k3 = call i1 @iss58_check(ptr @s58_nm_curv, i64 188, i32 0, i32 0, i1 true)
  %k4 = call i1 @iss58_check(ptr @s58_if_bl, i64 160, i32 0, i32 -1, i1 true)
  %k5 = call i1 @iss58_check(ptr @s58_ctrl, i64 104, i32 1, i32 -1, i1 false)
  call void @pbrt_set_quiet(i32 0)
  %a0 = and i1 %k0, %k1
  %a1 = and i1 %k2, %k3
  %a2 = and i1 %k4, %k5
  %a01 = and i1 %a0, %a1
  %ok = and i1 %a01, %a2
  %rec = zext i1 %ok to i32
  call void @lml_test_record(ptr @n_iss58, i32 %rec)
  ret void
}

; ============================================================================
; ISS-49: BVHLightSampler overflow/coincident, Trilinear 0<lod<1 RGB+scalar,
;         and Transform::ApplyInverse(Point3fi) |mInv[i][3]| error bound.
; ============================================================================

%struct.PbrtMIPMap = type { i32, i32, i32, float, ptr }
%struct.MajorantSeg49 = type { float, float, <4 x float>, i32 }

declare i32 @pbrt_mipmap_init(ptr, ptr, i32, i32, float) nounwind
declare void @pbrt_mipmap_free(ptr) nounwind
declare %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr, float, float, float, float, float, float) nounwind memory(read)
declare float @pbrt_mipmap_lookup_scalar(ptr, float, float, float, float, float, float) nounwind
declare void @pbrt_medium_iter_init(ptr, %struct.Vec3f, %struct.Vec3f, float, <4 x float>, ptr) nounwind
declare %struct.MajorantSeg49 @pbrt_medium_iter_next(ptr) nounwind

@n_iss49 = private unnamed_addr constant [19 x i8] c"parity/iss49_fixes\00", align 1
; IEEE-754 f32 bit patterns for 4x1 RGB image: (0,0,0), (1,1,1), (4,4,4), (9,9,9).
; Stored as i32 so gen_fp64.py preserves fixed LmlImage float* storage.
@iss49_rgb_px = private constant [12 x i32] [
  i32 0, i32 0, i32 0,
  i32 1065353216, i32 1065353216, i32 1065353216,
  i32 1082130432, i32 1082130432, i32 1082130432,
  i32 1091567616, i32 1091567616, i32 1091567616
], align 4
@iss49_rgb_img = private constant %struct.PbrtImage {
  i32 4, i32 1, i32 3, i32 2, i32 0, i32 0, ptr @iss49_rgb_px, i64 48
}

define internal i1 @iss49_check_lights() nounwind {
entry:
  %lts = alloca [3 x %struct.PbrtLight], align 8
  %ls = alloca %struct.PbrtLightSampler, align 8
  %pmf_a = alloca float, align 4
  %lsz_p = getelementptr %struct.PbrtLight, ptr null, i64 3
  %lsz = ptrtoint ptr %lsz_p to i64
  call void @llvm.memset.p0.i64(ptr %lts, i8 0, i64 %lsz, i1 false)
  %sampler_end = getelementptr %struct.PbrtLightSampler, ptr null, i64 1
  %sampler_bytes = ptrtoint ptr %sampler_end to i64
  call void @llvm.memset.p0.i64(ptr %ls, i8 0, i64 %sampler_bytes, i1 false)
  %huge = fdiv float f0x7F7FFFFF, 65536.0
  %wb_min = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float -1.0)
  %wb_max = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %wb0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %wb_min, 0
  %wb = insertvalue %struct.Bounds3f %wb0, %struct.Vec3f %wb_max, 1
  %white = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  br label %init_loop

init_loop:
  %idx = phi i64 [ 0, %entry ], [ %idx1, %init_loop ]
  %lp = getelementptr %struct.PbrtLight, ptr %lts, i64 %idx
  %xfp = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 1
  %is2 = icmp eq i64 %idx, 2
  %pz = select i1 %is2, float f0x3A83126F, float 0.0
  %tvec = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float %pz)
  call void @pbrt_xform_translate(%struct.Vec3f %tvec, ptr %xfp)
  %rgbp = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 2
  store %struct.Vec3f %white, ptr %rgbp, align 4
  %scp = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 3
  store float %huge, ptr %scp, align 4
  %posp = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 4
  store %struct.Vec3f %tvec, ptr %posp, align 4
  %medp = getelementptr %struct.PbrtLight, ptr %lp, i64 0, i32 10
  store i32 -1, ptr %medp, align 4
  call void @pbrt_light_preprocess(ptr %lp, ptr null, %struct.Bounds3f %wb)
  %idx1 = add i64 %idx, 1
  %more_i = icmp ult i64 %idx1, 3
  br i1 %more_i, label %init_loop, label %build

build:
  call void @pbrt_light_sampler_init(ptr %ls, i32 2, ptr %lts, i32 3, ptr null)
  %q = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  br label %samp_loop

samp_loop:
  %si = phi i32 [ 0, %build ], [ %si1, %samp_loop ]
  %ok_acc = phi i1 [ true, %build ], [ %ok_next, %samp_loop ]
  %is_surf = icmp sge i32 %si, 16
  %n_use = select i1 %is_surf, %struct.Vec3f %nz, %struct.Vec3f %q
  %k = and i32 %si, 15
  %kf = uitofp i32 %k to float
  %kf5 = fadd float %kf, 0.5
  %u = fmul float %kf5, 0.0625
  store float 0.0, ptr %pmf_a, align 4
  %lid = call i32 @pbrt_light_sampler_sample(ptr %ls, %struct.Vec3f %q, %struct.Vec3f %n_use, float %u, ptr %pmf_a)
  %p1 = load float, ptr %pmf_a, align 4
  %p2 = call float @pbrt_light_sampler_pmf(ptr %ls, %struct.Vec3f %q, %struct.Vec3f %n_use, i32 %lid)
  %lid_ok = icmp ult i32 %lid, 3
  %p1_pos = fcmp ogt float %p1, 0.0
  %p1_fin_s = fsub float %p1, %p1
  %p1_fin = fcmp oeq float %p1_fin_s, 0.0
  %p2_fin_s = fsub float %p2, %p2
  %p2_fin = fcmp oeq float %p2_fin_s, 0.0
  %diff = fsub float %p1, %p2
  %adiff = call float @llvm.fabs.f32(float %diff)
  %tol = fmul float %p1, f0x3727C5AC
  %eq = fcmp ole float %adiff, %tol
  %c0 = and i1 %lid_ok, %p1_pos
  %c1 = and i1 %p1_fin, %p2_fin
  %c2 = and i1 %c0, %c1
  %c3 = and i1 %c2, %eq
  %ok_next = and i1 %ok_acc, %c3
  %si1 = add i32 %si, 1
  %more_s = icmp ult i32 %si1, 32
  br i1 %more_s, label %samp_loop, label %done

done:
  call void @pbrt_light_sampler_free(ptr %ls)
  ret i1 %ok_next
}

define internal i1 @iss49_check_mipmap() nounwind {
entry:
  %mm = alloca %struct.PbrtMIPMap, align 8
  %ok_init = call i32 @pbrt_mipmap_init(ptr %mm, ptr @iss49_rgb_img, i32 1, i32 2, float 8.0)
  %built = icmp ne i32 %ok_init, 0
  br i1 %built, label %check, label %fail

fail:
  ret i1 false

check:
  ; Level 0 = [0,1,4,9], level 1 = [0.5,6.5]; at st=(0.3,0.5): b0=0.7, b1=1.1, Lerp(0.5,b0,b1)=0.9.
  %c_half = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float f0x3E99999A, float 0.5, float f0x3E3504F3, float 0.0, float f0x3E3504F3, float 0.0)
  %s_half = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float f0x3E99999A, float 0.5, float f0x3E3504F3, float 0.0, float f0x3E3504F3, float 0.0)
  %c_zero = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float f0x3E99999A, float 0.5, float 0.125, float 0.0, float 0.125, float 0.0)
  %s_zero = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float f0x3E99999A, float 0.5, float 0.125, float 0.0, float 0.125, float 0.0)
  %c_neg = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float f0x3E99999A, float 0.5, float f0x3DB504F3, float 0.0, float f0x3DB504F3, float 0.0)
  %s_neg = call float @pbrt_mipmap_lookup_scalar(ptr %mm, float f0x3E99999A, float 0.5, float f0x3DB504F3, float 0.0, float f0x3DB504F3, float 0.0)
  call void @pbrt_mipmap_free(ptr %mm)
  %ch_r = extractvalue %struct.Vec3f %c_half, 0
  %cz_r = extractvalue %struct.Vec3f %c_zero, 0
  %cn_r = extractvalue %struct.Vec3f %c_neg, 0
  %k0 = call i1 @approx_f(float %ch_r, float f0x3F666666, float f0x38D1B717)
  %k1 = call i1 @approx_f(float %s_half, float f0x3F666666, float f0x38D1B717)
  %k2 = call i1 @approx_f(float %cz_r, float f0x3F333333, float f0x38D1B717)
  %k3 = call i1 @approx_f(float %s_zero, float f0x3F333333, float f0x38D1B717)
  %k4 = call i1 @approx_f(float %cn_r, float f0x3F333333, float f0x38D1B717)
  %k5 = call i1 @approx_f(float %s_neg, float f0x3F333333, float f0x38D1B717)
  %a0 = and i1 %k0, %k1
  %a1 = and i1 %k2, %k3
  %a2 = and i1 %k4, %k5
  %a01 = and i1 %a0, %a1
  %ok = and i1 %a01, %a2
  ret i1 %ok
}

define internal i1 @iss49_check_xform_err() nounwind {
entry:
  %med = alloca %struct.PbrtMedium, align 32
  %iter = alloca [32 x i64], align 16
  %mszp = getelementptr %struct.PbrtMedium, ptr null, i64 1
  %msz = ptrtoint ptr %mszp to i64
  call void @llvm.memset.p0.i64(ptr %med, i8 0, i64 %msz, i1 false)
  call void @llvm.memset.p0.i64(ptr %iter, i8 0, i64 256, i1 false)
  %mk = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 0
  store i32 3, ptr %mk, align 4 ; Cloud -> runs xf_inv_ray_tmax + bounds_intersect_t
  %mxf = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 1
  %tv = call %struct.Vec3f @pbrt_vec3_make(float 1000000.0, float -2000000.0, float 3000000.0)
  call void @pbrt_xform_translate(%struct.Vec3f %tv, ptr %mxf)
  %mb = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 2
  %bmn = call %struct.Vec3f @pbrt_vec3_make(float -1000010.0, float 1999990.0, float -3000010.0)
  %bmx = call %struct.Vec3f @pbrt_vec3_make(float -999990.0, float 2000010.0, float -2999990.0)
  %b0 = insertvalue %struct.Bounds3f poison, %struct.Vec3f %bmn, 0
  %b1 = insertvalue %struct.Bounds3f %b0, %struct.Vec3f %bmx, 1
  store %struct.Bounds3f %b1, ptr %mb, align 4
  %msc = getelementptr %struct.PbrtMedium, ptr %med, i64 0, i32 6
  store float 1.0, ptr %msc, align 4
  %ro = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 2.0, float 3.0)
  %rd = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %lams = insertelement <4 x float> <float 500.0, float 550.0, float 600.0, float 650.0>, float 500.0, i32 0
  call void @pbrt_medium_iter_init(ptr %med, %struct.Vec3f %ro, %struct.Vec3f %rd, float 2.0, <4 x float> %lams, ptr %iter)
  %seg = call %struct.MajorantSeg49 @pbrt_medium_iter_next(ptr %iter)
  %valid = extractvalue %struct.MajorantSeg49 %seg, 3
  %tmax = extractvalue %struct.MajorantSeg49 %seg, 1
  %dt = fsub float 2.0, %tmax
  ; Threshold = 1000 * (1 - OneMinusEpsilon): catches missing |mInv[i][3]| in both FP32 and FP64.
  %ome = fadd float f0x3F7FFFFF, 0.0
  %eps = fsub float 1.0, %ome
  %thresh = fmul float %eps, 1000.0
  %v_ok = icmp ne i32 %valid, 0
  %dt_ok = fcmp ogt float %dt, %thresh
  %ok = and i1 %v_ok, %dt_ok
  ret i1 %ok
}

define internal void @test_iss49_parity() nounwind {
entry:
  %ok_l = call i1 @iss49_check_lights()
  %ok_m = call i1 @iss49_check_mipmap()
  %ok_x = call i1 @iss49_check_xform_err()
  %ok0 = and i1 %ok_l, %ok_m
  %ok = and i1 %ok0, %ok_x
  %rec = zext i1 %ok to i32
  call void @lml_test_record(ptr @n_iss49, i32 %rec)
  ret void
}

; ============================================================================
; ISS-64: Fast 0-ULP lml_atan2f & interface-sphere fast path parity
; ============================================================================

@n_iss64 = private unnamed_addr constant [29 x i8] c"parity/iss64_atan2_sph_iface\00"

declare float @lml_atan2f(float, float) nounwind memory(none)
declare double @lml_atan2(double, double) nounwind memory(none)

define internal i1 @iss64_near(float %a, float %b, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %neg = fcmp olt float %d, 0.0
  %nd = fneg float %d
  %ad = select i1 %neg, float %nd, float %d
  %ok = fcmp ole float %ad, %tol
  ret i1 %ok
}

define internal i1 @iss64_v3_eq(%struct.Vec3f %a, %struct.Vec3f %b) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %cx = fcmp oeq float %ax, %bx
  %cy = fcmp oeq float %ay, %by
  %cz = fcmp oeq float %az, %bz
  %cxy = and i1 %cx, %cy
  %ok = and i1 %cxy, %cz
  ret i1 %ok
}

define internal i1 @iss64_v3_near(%struct.Vec3f %a, %struct.Vec3f %b, float %tol) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.Vec3f %a, 0
  %ay = extractvalue %struct.Vec3f %a, 1
  %az = extractvalue %struct.Vec3f %a, 2
  %bx = extractvalue %struct.Vec3f %b, 0
  %by = extractvalue %struct.Vec3f %b, 1
  %bz = extractvalue %struct.Vec3f %b, 2
  %cx = call i1 @iss64_near(float %ax, float %bx, float %tol)
  %cy = call i1 @iss64_near(float %ay, float %by, float %tol)
  %cz = call i1 @iss64_near(float %az, float %bz, float %tol)
  %cxy = and i1 %cx, %cy
  %ok = and i1 %cxy, %cz
  ret i1 %ok
}

define internal i1 @iss64_atan2_eq(float %y, float %x) nounwind memory(none) {
entry:
  %got = call float @lml_atan2f(float %y, float %x)
  %yd = fpext float %y to double
  %xd = fpext float %x to double
  %refd = call double @lml_atan2(double %yd, double %xd)
  %ref = fptrunc double %refd to float
  %ok = fcmp oeq float %got, %ref
  ret i1 %ok
}

define internal i1 @iss64_check_atan2() nounwind memory(none) {
entry:
  %c0 = call i1 @iss64_atan2_eq(float f0x3F333333, float f0x3FA66666)
  %c1 = call i1 @iss64_atan2_eq(float f0x3F333333, float f0xBFA66666)
  %c2 = call i1 @iss64_atan2_eq(float f0xBF333333, float f0xBFA66666)
  %c3 = call i1 @iss64_atan2_eq(float f0xBF333333, float f0x3FA66666)
  %c4 = call i1 @iss64_atan2_eq(float f0x38D1B717, float f0x43FA0000)
  %c5 = call i1 @iss64_atan2_eq(float f0x43FA0000, float f0xB8D1B717)
  %c6 = call i1 @iss64_atan2_eq(float 0.0, float 1.0)
  %c7 = call i1 @iss64_atan2_eq(float 0.0, float -1.0)
  %c8 = call i1 @iss64_atan2_eq(float -0.0, float -1.0)
  %c9 = call i1 @iss64_atan2_eq(float 1.0, float 0.0)
  %c10 = call i1 @iss64_atan2_eq(float -1.0, float 0.0)
  %c11 = call i1 @iss64_atan2_eq(float f0x7F800000, float f0x7F800000)
  %c12 = call i1 @iss64_atan2_eq(float f0xFF800000, float f0xFF800000)
  %c13 = call i1 @iss64_atan2_eq(float 1.0, float f0x7F800000)
  %c14 = call i1 @iss64_atan2_eq(float 1.0, float f0xFF800000)
  %c15 = call i1 @iss64_atan2_eq(float f0x7F800000, float 1.0)
  %nanv = call float @lml_atan2f(float f0x7FC00000, float 1.0)
  %c16 = fcmp uno float %nanv, %nanv
  %a0 = and i1 %c0, %c1
  %a1 = and i1 %c2, %c3
  %a2 = and i1 %c4, %c5
  %a3 = and i1 %c6, %c7
  %a4 = and i1 %c8, %c9
  %a5 = and i1 %c10, %c11
  %a6 = and i1 %c12, %c13
  %a7 = and i1 %c14, %c15
  %b0 = and i1 %a0, %a1
  %b1 = and i1 %a2, %a3
  %b2 = and i1 %a4, %a5
  %b3 = and i1 %a6, %a7
  %d0 = and i1 %b0, %b1
  %d1 = and i1 %b2, %b3
  %e0 = and i1 %d0, %d1
  %ok = and i1 %e0, %c16
  ret i1 %ok
}

define internal i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax) nounwind {
entry:
  %si_full = alloca %struct.SurfaceInteraction, align 16
  %si_iface = alloca %struct.SurfaceInteraction, align 16
  %mp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 9
  %alp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 10
  %swp = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 12
  store i32 0, ptr %mp, align 4
  store i32 -1, ptr %alp, align 4
  store i32 0, ptr %swp, align 4
  %hf = call i32 @pbrt_shape_intersect(ptr %shape, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %si_full)
  store i32 -1, ptr %mp, align 4
  store i32 -1, ptr %alp, align 4
  store i32 2, ptr %swp, align 4
  %hi = call i32 @pbrt_shape_intersect(ptr %shape, i32 0, %struct.Vec3f %ro, %struct.Vec3f %rd, float %tmax, ptr %si_iface)
  %same_h = icmp eq i32 %hf, %hi
  br i1 %same_h, label %chk_hit, label %fail
chk_hit:
  %did_hit = icmp ne i32 %hf, 0
  br i1 %did_hit, label %cmp_fields, label %ok
cmp_fields:
  %pf = load %struct.Vec3f, ptr %si_full, align 4
  %pi = load %struct.Vec3f, ptr %si_iface, align 4
  %efp = getelementptr %struct.SurfaceInteraction, ptr %si_full, i64 0, i32 1
  %eip = getelementptr %struct.SurfaceInteraction, ptr %si_iface, i64 0, i32 1
  %ef = load %struct.Vec3f, ptr %efp, align 4
  %ei = load %struct.Vec3f, ptr %eip, align 4
  %nfp = getelementptr %struct.SurfaceInteraction, ptr %si_full, i64 0, i32 3
  %nip = getelementptr %struct.SurfaceInteraction, ptr %si_iface, i64 0, i32 3
  %nf = load %struct.Vec3f, ptr %nfp, align 4
  %ni = load %struct.Vec3f, ptr %nip, align 4
  %tfp = getelementptr %struct.SurfaceInteraction, ptr %si_full, i64 0, i32 8
  %tip = getelementptr %struct.SurfaceInteraction, ptr %si_iface, i64 0, i32 8
  %tf = load float, ptr %tfp, align 4
  %ti = load float, ptr %tip, align 4
  %p_ok = call i1 @iss64_v3_eq(%struct.Vec3f %pf, %struct.Vec3f %pi)
  %e_ok = call i1 @iss64_v3_eq(%struct.Vec3f %ef, %struct.Vec3f %ei)
  %t_ok = fcmp oeq float %tf, %ti
  %n_ok = call i1 @iss64_v3_near(%struct.Vec3f %nf, %struct.Vec3f %ni, float f0x37A7C5AC)
  %k0 = and i1 %p_ok, %e_ok
  %k1 = and i1 %t_ok, %n_ok
  %all = and i1 %k0, %k1
  ret i1 %all
ok:
  ret i1 true
fail:
  ret i1 false
}

define internal void @test_iss64_sphere_iface_and_atan2() nounwind {
entry:
  %shape = alloca %struct.PbrtShape, align 16
  %ok_a = call i1 @iss64_check_atan2()

  ; Full unit sphere (pole + oblique)
  store %struct.PbrtShape zeroinitializer, ptr %shape, align 16
  %xf0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 1
  call void @pbrt_xform_scale(float 1.0, float 1.0, float 1.0, ptr %xf0)
  %r0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 2
  %z0_0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 3
  %z1_0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 4
  %ph0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 5
  %t0_0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 6
  %t1_0 = getelementptr %struct.PbrtShape, ptr %shape, i64 0, i32 7
  store float 1.0, ptr %r0, align 4
  store float -1.0, ptr %z0_0, align 4
  store float 1.0, ptr %z1_0, align 4
  store float f0x40C90FDB, ptr %ph0, align 4
  store float f0x40490FDB, ptr %t0_0, align 4
  store float 0.0, ptr %t1_0, align 4
  %s0 = call i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f { float 0.0, float 0.0, float -3.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 10.0)
  %s1 = call i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f { float 0.25, float -0.375, float -3.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 10.0)

  ; Non-uniformly scaled disney-cloud sphere
  call void @pbrt_xform_scale(float f0x434E8B44, float f0x430C6666, float f0x437E978D, ptr %xf0)
  store float f0x3FB89BA2, ptr %r0, align 4
  store float f0xBFB89BA2, ptr %z0_0, align 4
  store float f0x3FB89BA2, ptr %z1_0, align 4
  %s2 = call i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f { float 10.0, float -25.0, float -800.0 }, %struct.Vec3f { float f0xBCA3D70A, float f0x3D4CCCCD, float 1.0 }, float 2000.0)

  ; Z-clipped full-phi sphere
  call void @pbrt_xform_scale(float 1.0, float 1.0, float 1.0, ptr %xf0)
  store float 1.0, ptr %r0, align 4
  store float -0.5, ptr %z0_0, align 4
  store float 0.5, ptr %z1_0, align 4
  %s3 = call i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f { float 0.0, float 0.0, float -3.0 }, %struct.Vec3f { float 0.0, float 0.0, float 1.0 }, float 10.0)
  %s4 = call i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f { float 2.0, float 0.0, float 0.0 }, %struct.Vec3f { float -1.0, float 0.0, float 0.0 }, float 10.0)

  ; Phi-clipped sphere
  store float -1.0, ptr %z0_0, align 4
  store float 1.0, ptr %z1_0, align 4
  store float f0x40C90FD0, ptr %ph0, align 4
  %s5 = call i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f { float 3.0, float f0xB60637BD, float 0.0 }, %struct.Vec3f { float -1.0, float 0.0, float 0.0 }, float 3.0)
  %s6 = call i1 @iss64_cmp_sphere(ptr %shape, %struct.Vec3f { float 3.0, float f0xB60637BD, float 0.0 }, %struct.Vec3f { float -1.0, float 0.0, float 0.0 }, float 5.0)

  %m0 = and i1 %ok_a, %s0
  %m1 = and i1 %s1, %s2
  %m2 = and i1 %s3, %s4
  %m3 = and i1 %s5, %s6
  %n0 = and i1 %m0, %m1
  %n1 = and i1 %m2, %m3
  %all = and i1 %n0, %n1
  %rec = zext i1 %all to i32
  call void @lml_test_record(ptr @n_iss64, i32 %rec)
  ret void
}

; ============================================================================
; ISS-70: Unbounded BSSRDFTable (>64 unique (g, eta)) & MeasuredBSDF (>64 + dedup)
; ============================================================================
@n_iss70 = private unnamed_addr constant [32 x i8] c"parity/iss70_bssrdf_meas_pool64\00"
@s_iss70_path = private unnamed_addr constant [25 x i8] c"iss70_nonexistent_1.bsdf\00"
declare i32 @pbrt_measured_bsdf_load(ptr)

define internal void @test_iss70_bssrdf_and_meas_unbounded() nounwind {
entry:
  br label %bss_loop
bss_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %bss_next ]
  %ok_b = phi i1 [ true, %entry ], [ %ok_b1, %bss_next ]
  %b_done = icmp sge i32 %i, 66
  br i1 %b_done, label %bss_recheck, label %bss_body
bss_body:
  %fi = sitofp i32 %i to float
  %step = fmul float %fi, f0x3C23D70A ; 0.01
  %eta = fadd float 1.25, %step
  %tbl = call ptr @pbrt_bssrdf_table_get_or_create(float 0.0, float %eta)
  %nn = icmp ne ptr %tbl, null
  br i1 %nn, label %bss_chk, label %bss_fail
bss_chk:
  %ep = getelementptr inbounds float, ptr %tbl, i64 1
  %got_eta = load float, ptr %ep, align 4
  %diff = fsub float %got_eta, %eta
  %adiff = call float @llvm.fabs.f32(float %diff)
  %e_ok = fcmp ole float %adiff, f0x3727C5AC ; 1e-5
  br label %bss_next
bss_fail:
  br label %bss_next
bss_next:
  %iter_ok = phi i1 [ %e_ok, %bss_chk ], [ false, %bss_fail ]
  %ok_b1 = and i1 %ok_b, %iter_ok
  %i1 = add nuw nsw i32 %i, 1
  br label %bss_loop

bss_recheck:
  ; Verify 65th and 66th tables are distinct and cached
  %t64 = call ptr @pbrt_bssrdf_table_get_or_create(float 0.0, float f0x3FF1EB85) ; 1.89
  %t65 = call ptr @pbrt_bssrdf_table_get_or_create(float 0.0, float f0x3FF33333) ; 1.90
  %t65b = call ptr @pbrt_bssrdf_table_get_or_create(float 0.0, float f0x3FF33333)
  %t_diff = icmp ne ptr %t64, %t65
  %t_same = icmp eq ptr %t65, %t65b
  %t_ok0 = and i1 %ok_b, %t_diff
  %t_ok = and i1 %t_ok0, %t_same

  ; Verify >64 MeasuredBSDF slots & path deduplication
  br label %meas_loop
meas_loop:
  %mi = phi i32 [ 0, %bss_recheck ], [ %mi1, %meas_loop ]
  %ok_m = phi i1 [ true, %bss_recheck ], [ %ok_m1, %meas_loop ]
  %id_m = call i32 @pbrt_measured_bsdf_load(ptr null)
  %m_pos = icmp sge i32 %id_m, 0
  %ok_m1 = and i1 %ok_m, %m_pos
  %mi1 = add nuw nsw i32 %mi, 1
  %m_more = icmp slt i32 %mi1, 70
  br i1 %m_more, label %meas_loop, label %meas_dedup

meas_dedup:
  %id_a = call i32 @pbrt_measured_bsdf_load(ptr @s_iss70_path)
  %id_b = call i32 @pbrt_measured_bsdf_load(ptr @s_iss70_path)
  %d_pos = icmp sge i32 %id_a, 64
  %d_eq = icmp eq i32 %id_a, %id_b
  %m_all0 = and i1 %ok_m1, %d_pos
  %m_all = and i1 %m_all0, %d_eq
  %all_ok = and i1 %t_ok, %m_all
  %rec = zext i1 %all_ok to i32
  call void @lml_test_record(ptr @n_iss70, i32 %rec)
  ret void
}

@matrix_data = private unnamed_addr constant [234 x i8] c"Transform [ -0.999887 0.00390257 0.0145262 0 0 0.965755 -0.259457 0 0.0150413 0.259428 0.965645 0 0.146624 -9.36998 28.765 1 ]\0ACamera \22perspective\22\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AShape \22sphere\22\0A\00"
@matrix_test = private unnamed_addr constant [27 x i8] c"parity/camera_matrix_order\00"

define internal void @test_camera_matrix_order() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @pbrt_scene_init(ptr %sc)
  %wr = call i32 @test_write_scene(ptr @p_tmp_sc, ptr @matrix_data)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_sc, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_sc)
  %origin = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0, i32 15
  %camera.x = load float, ptr %origin, align 4
  %diff = fsub float %camera.x, f0xBE704DDA
  %abs = call float @llvm.fabs.f32(float %diff)
  %same = fcmp olt float %abs, f0x283424DC
  %match = zext i1 %same to i32
  %parsed = and i32 %wr, %pr
  %ok = and i32 %match, %parsed
  call void @lml_test_record(ptr @matrix_test, i32 %ok)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}

@concat_data = private unnamed_addr constant [185 x i8] c"Translate -0.2 -0.5 0.6\0AConcatTransform [ 1 0 0 0 -1 1 0 0 -1 0 1 0 0 0 0 1 ]\0ACamera \22perspective\22\0AFilm \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AShape \22sphere\22\0A\00"
@concat_test = private unnamed_addr constant [33 x i8] c"parity/concat_transform_rounding\00"

define internal void @test_concat_transform_rounding() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @pbrt_scene_init(ptr %sc)
  %wr = call i32 @test_write_scene(ptr @p_tmp_sc, ptr @concat_data)
  %pr = call i32 @pbrt_parse_scene_file(ptr @p_tmp_sc, ptr %sc)
  %rm = call i32 @lml_fs_remove(ptr @p_tmp_sc)
  %origin = getelementptr %struct.PbrtScene, ptr %sc, i64 0, i32 0, i32 15
  %concat.x = load float, ptr %origin, align 4
  %same = fcmp oeq float %concat.x, f0x3DCCCCC8
  %match = zext i1 %same to i32
  %parsed = and i32 %wr, %pr
  %ok = and i32 %match, %parsed
  call void @lml_test_record(ptr @concat_test, i32 %ok)
  call void @pbrt_scene_free(ptr %sc)
  ret void
}
