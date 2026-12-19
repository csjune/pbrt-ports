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
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32
}
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f ; shading dndu, dndv
}
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float]
}
%struct.PbrtTriMesh = type { i32, i32, ptr, ptr, ptr, ptr, i32, i32, i32, i32, i32 }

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
declare float @pbrt_light_pdf_li(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32)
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
declare void @pbrt_apply_bump_map_diff(ptr, i32, ptr, ptr, <4 x float>)
declare i32 @pbrt_mat_is_pure_delta_reg(ptr, i32, i32, i32)
declare float @pbrt_mat_eval_eta(ptr, float)
declare <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr, i32, ptr, %struct.Vec3f, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, %struct.Vec3f, %struct.Vec3f, <4 x float>, i32, i32, ptr)

declare i32 @pbrt_write_entire_file(ptr, ptr, i64)
declare void @pbrt_scene_init(ptr)
declare void @pbrt_scene_free(ptr)
declare i32 @pbrt_parse_scene_file(ptr, ptr)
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
@t_fix10 = private unnamed_addr constant [31 x i8] c"parity/fix10_tri_n_bump_sh_tan\00", align 1
@t_fix11 = private unnamed_addr constant [34 x i8] c"parity/fix11_halton_dp_filtersamp\00", align 1

@p_tmp_sc = private unnamed_addr constant [32 x i8] c"/tmp/test_pbrt_parity_fix2.pbrt\00", align 1
@p_tmp_reg = private unnamed_addr constant [32 x i8] c"/tmp/test_pbrt_parity_fix6.pbrt\00", align 1
@p_tmp_disp = private unnamed_addr constant [32 x i8] c"/tmp/test_pbrt_parity_fix7.pbrt\00", align 1
@p_tmp_f9 = private unnamed_addr constant [32 x i8] c"/tmp/test_pbrt_parity_fix9.pbrt\00", align 1
@p_tmp_f10 = private unnamed_addr constant [33 x i8] c"/tmp/test_pbrt_parity_fix10.pbrt\00", align 1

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
  call void @llvm.memset.p0.i64(ptr %ul, i8 0, i64 256, i1 false)
  call void @llvm.memset.p0.i64(ptr %il, i8 0, i64 256, i1 false)
  call void @llvm.memset.p0.i64(ptr %il_u, i8 0, i64 256, i1 false)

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
  %updf0 = call float @pbrt_light_pdf_li(ptr %ul, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %dir_up, i32 0)
  %updf1 = call float @pbrt_light_pdf_li(ptr %ul, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %dir_up, i32 1)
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
  %pdf_br0 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_br, i32 0)
  %pdf_br1 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_br, i32 1)
  ; Dim pixel (1,1) direction: uv=(0.75, 0.75) -> compensated PDF must be 0, full PDF > 0
  %uv_dim0 = insertvalue %struct.Vec2f undef, float 0.75, 0
  %uv_dim = insertvalue %struct.Vec2f %uv_dim0, float 0.75, 1
  %wi_dim = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv_dim)
  %pdf_dm0 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_dim, i32 0)
  %pdf_dm1 = call float @pbrt_light_pdf_li(ptr %il, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %dir_up, %struct.Vec3f %wi_dim, i32 1)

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
  %exp_pow = fadd float 0x40E8B7CFC0000000, 0.0
  %u_rel_d = fsub float %upow, %exp_pow
  %u_rel_a = call float @llvm.fabs.f32(float %u_rel_d)
  %u_rel = fdiv float %u_rel_a, %exp_pow
  %f4_u = fcmp olt float %u_rel, 0x3F847AE140000000 ; < 1%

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
  %f4_i = fcmp olt float %i_rel, 0x3F847AE140000000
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
  %wr = call i32 @pbrt_write_entire_file(ptr @p_tmp_sc, ptr @s_fix2, i64 291)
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
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float 0x3FD7AE1480000000, float 0.25, float 0.125)
  %nz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %dx = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %dy = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 1.0, float 0.0)
  %uv0 = insertvalue %struct.Vec2f { float 0.25, float 0.25 }, float 0.25, 1
  %sa_p = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 0
  %sa_n = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 3
  %sa_ns = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 4
  %sa_du = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 5
  %sa_dv = getelementptr %struct.SurfaceInteraction, ptr %si_a, i64 0, i32 6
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

  %uvd_sm = insertelement <4 x float> <float 0x3F50624DE0000000, float 0.0, float 0x3F50624DE0000000, float 0.0>, float 0x3F50624DE0000000, i32 1
  %uvd_lg = insertelement <4 x float> <float 0.25, float 0.25, float 0.25, float 0.25>, float 0.25, i32 3
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_a, <4 x float> %uvd_sm)
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_b, <4 x float> %uvd_lg)
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_z, <4 x float> zeroinitializer)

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

  %bm_0 = fcmp ogt float %tilt_a, 0x3F1A36E2E0000000 ; > 1e-4
  %bm_1 = fcmp ogt float %tilt_z, 0x3F1A36E2E0000000
  %bm_2 = fcmp ogt float %diff_ab, 0x3F50624DE0000000 ; small vs large du/dv differ > 1e-3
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
  %nm_0 = call i1 @approx_f(float %m0, float 0x3FF8EC10A0000000, float 0x3F1A36E2E0000000)
  %nm_1 = call i1 @approx_f(float %m1, float 0x3FD17210C0000000, float 0x3F1A36E2E0000000)
  %nm_2 = call i1 @approx_f(float %m2, float 0x3FC6924F20000000, float 0x3F1A36E2E0000000)
  %nm01 = and i1 %nm_r, %nm_0
  %nm23 = and i1 %nm_1, %nm_2
  %nm_ok = and i1 %nm01, %nm23

  ; 2. Filter integrals: Box(0.5,0.5)=1.0, Triangle(2,2)=16.0, Mitchell(2,2)=1.0, Gaussian(1.5,1.5,0.5)>0, Lanczos(3,3,3)>0
  %fk = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %frx = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %fry = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %fpa = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %fpb = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4

  store i32 0, ptr %fk, align 4
  store float 0.5, ptr %frx, align 4
  store float 0.5, ptr %fry, align 4
  %ib = call float @pbrt_filter_integral(ptr %flt)
  %ib_ok = call i1 @approx_f(float %ib, float 1.0, float 0x3F1A36E2E0000000)

  store i32 1, ptr %fk, align 4
  store float 2.0, ptr %frx, align 4
  store float 2.0, ptr %fry, align 4
  %it = call float @pbrt_filter_integral(ptr %flt)
  %it_ok = call i1 @approx_f(float %it, float 16.0, float 0x3F1A36E2E0000000)

  store i32 3, ptr %fk, align 4
  store float 2.0, ptr %frx, align 4
  store float 2.0, ptr %fry, align 4
  %im = call float @pbrt_filter_integral(ptr %flt)
  %im_ok = call i1 @approx_f(float %im, float 1.0, float 0x3F1A36E2E0000000)

  store i32 4, ptr %fk, align 4
  store float 3.0, ptr %frx, align 4
  store float 3.0, ptr %fry, align 4
  store float 3.0, ptr %fpa, align 4
  %is = call float @pbrt_filter_integral(ptr %flt)
  %is_ok = call i1 @approx_f(float %is, float 0x3FEFBA76E0000000, float 0x3EE4F8B580000000)

  store i32 2, ptr %fk, align 4
  store float 2.5, ptr %frx, align 4
  store float 2.5, ptr %fry, align 4
  store float 0.75, ptr %fpa, align 4
  store float 0.0, ptr %fpb, align 4
  %ig = call float @pbrt_filter_integral(ptr %flt)
  %ig_ok = fcmp ogt float %ig, 1.0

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
  %sp_sym = call i1 @approx_f(float %vr, float %vd, float 0x3F1A36E2E0000000)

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
  %sp_energy = fcmp olt float %erel, 0x3F947AE140000000 ; < 2%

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
  call void @llvm.memset.p0.i64(ptr %mats, i8 0, i64 320, i1 false)

  ; 1. Direct pbrt_tr_regularize checks:
  ; (0,0)->(0.1,0.1); (0.08,0.2)->(0.16,0.3); (0.5,0.05)->(0.5,0.1)
  %tr0 = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz zeroinitializer)
  %a0x = extractvalue %struct.TrowbridgeReitz %tr0, 0
  %a0y = extractvalue %struct.TrowbridgeReitz %tr0, 1
  %r0x = call i1 @approx_f(float %a0x, float 0x3FB99999A0000000, float 0x3F1A36E2E0000000)
  %r0y = call i1 @approx_f(float %a0y, float 0x3FB99999A0000000, float 0x3F1A36E2E0000000)

  %t1_in0 = insertvalue %struct.TrowbridgeReitz undef, float 0x3FB47AE140000000, 0 ; 0.08
  %t1_in = insertvalue %struct.TrowbridgeReitz %t1_in0, float 0x3FC99999A0000000, 1 ; 0.2
  %tr1 = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz %t1_in)
  %a1x = extractvalue %struct.TrowbridgeReitz %tr1, 0
  %a1y = extractvalue %struct.TrowbridgeReitz %tr1, 1
  %r1x = call i1 @approx_f(float %a1x, float 0x3FC47AE140000000, float 0x3F1A36E2E0000000) ; 0.16
  %r1y = call i1 @approx_f(float %a1y, float 0x3FD3333340000000, float 0x3F1A36E2E0000000) ; 0.3

  %t2_in0 = insertvalue %struct.TrowbridgeReitz undef, float 0.5, 0
  %t2_in = insertvalue %struct.TrowbridgeReitz %t2_in0, float 0x3FA99999A0000000, 1 ; 0.05
  %tr2 = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz %t2_in)
  %a2x = extractvalue %struct.TrowbridgeReitz %tr2, 0
  %a2y = extractvalue %struct.TrowbridgeReitz %tr2, 1
  %r2x = call i1 @approx_f(float %a2x, float 0.5, float 0x3F1A36E2E0000000)
  %r2y = call i1 @approx_f(float %a2y, float 0x3FB99999A0000000, float 0x3F1A36E2E0000000) ; 0.1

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
  %wi0 = call %struct.Vec3f @pbrt_vec3_make(float 0x3FB99999A0000000, float 0.0, float 1.0)
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wi0)
  %lams = insertelement <4 x float> <float 500.0, float 550.0, float 600.0, float 650.0>, float 500.0, i32 0
  %f_nr = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 -1, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, <4 x float> zeroinitializer, %struct.Vec3f %wo0, %struct.Vec3f %wi, <4 x float> %lams, i32 0, i32 0, ptr %pdf_a)
  %p_nr = load float, ptr %pdf_a, align 4
  %f_rg = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 0, ptr null, %struct.Vec3f zeroinitializer, i32 -1, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f zeroinitializer, <4 x float> zeroinitializer, %struct.Vec3f %wo0, %struct.Vec3f %wi, <4 x float> %lams, i32 0, i32 1, ptr %pdf_a)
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
  %wr = call i32 @pbrt_write_entire_file(ptr @p_tmp_reg, ptr @s_fix6, i64 80)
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
  %wr = call i32 @pbrt_write_entire_file(ptr @p_tmp_disp, ptr @s_fix7, i64 126)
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
  %bk7_fl = icmp ne i32 %m1_sp, 0
  %e_400 = call float @pbrt_mat_eval_eta(ptr %m1, float 400.0)
  %e_700 = call float @pbrt_mat_eval_eta(ptr %m1, float 700.0)
  %bk7_0 = call i1 @approx_f(float %e_400, float 0x3FF87E2820000000, float 0x3F847AE140000000) ; 1.5308 +- 0.01
  %bk7_1 = call i1 @approx_f(float %e_700, float 0x3FF835A860000000, float 0x3F847AE140000000) ; 1.5131 +- 0.01
  %bk7_d = fsub float %e_400, %e_700
  %bk7_2 = fcmp ogt float %bk7_d, 0x3F847AE140000000 ; normal dispersion > 0.01

  ; mats[2] = inline [400 1.6 700 1.4]: clamp at 360 -> 1.6, 550 -> 1.5, 800 -> 1.4
  %m2 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  %m2_f12p = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 12
  %m2_f12 = load i32, ptr %m2_f12p, align 4
  %m2_sp = and i32 %m2_f12, 65280
  %inl_fl = icmp ne i32 %m2_sp, 0
  %ie_360 = call float @pbrt_mat_eval_eta(ptr %m2, float 360.0)
  %ie_550 = call float @pbrt_mat_eval_eta(ptr %m2, float 550.0)
  %ie_800 = call float @pbrt_mat_eval_eta(ptr %m2, float 800.0)
  %inl_0 = call i1 @approx_f(float %ie_360, float 0x3FF99999A0000000, float 0x3F1A36E2E0000000)
  %inl_1 = call i1 @approx_f(float %ie_550, float 1.5, float 0x3F1A36E2E0000000)
  %inl_2 = call i1 @approx_f(float %ie_800, float 0x3FF6666660000000, float 0x3F1A36E2E0000000)

  ; TerminateSecondary() + idempotency + unbiased hero-only pbrt_swl_to_xyz
  %swl0 = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0x3FD7AE1480000000)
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
  %ts_0 = call i1 @approx_f(float %p0_t, float %p0_exp, float 0x3F1A36E2E0000000)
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
  %rd_r = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl0, float 0x3FEEAC6F60000000) ; rho_R = 0.9585492
  %rd_g = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl0, float 0x3FEAD1AD20000000) ; rho_G = 0.8380952
  %rd_b = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl0, float 0x3FE5B0F760000000) ; rho_B = 0.6778523
  %ok_r = call i1 @approx_f(float %rd_r, float 0x3FD7A21EA0000000, float 0x3F40624DE0000000) ; 0.36927 +- 0.0005
  %ok_g = call i1 @approx_f(float %rd_g, float 0x3FC5A469E0000000, float 0x3F33A92A40000000) ; 0.16908 +- 0.0003
  %ok_b = call i1 @approx_f(float %rd_b, float 0x3FB77A4E80000000, float 0x3F2A36E2E0000000) ; 0.09171 +- 0.0002

  ; 3. SubsurfaceFromDiffuse / InvertCatmullRom roundtrip
  %re0 = insertelement <4 x float> undef, float %rd_r, i32 0
  %re1 = insertelement <4 x float> %re0, float %rd_g, i32 1
  %re2 = insertelement <4 x float> %re1, float %rd_b, i32 2
  %re_v = insertelement <4 x float> %re2, float 0.5, i32 3
  %mfp_v = insertelement <4 x float> <float 0x3FB99999A0000000, float 0x3FB99999A0000000, float 0x3FB99999A0000000, float 0x3FC99999A0000000>, float 0x3FB99999A0000000, i32 0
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
  %ok_st0 = call i1 @approx_f(float %st0_r, float 10.0, float 0x3F50624DE0000000)
  %ok_st3 = call i1 @approx_f(float %st3_r, float 5.0, float 0x3F50624DE0000000)
  %ok_rt0 = call i1 @approx_f(float %rho0_rec, float 0x3FEEAC6F60000000, float 0x3F1A36E2E0000000)
  %ok_rt1 = call i1 @approx_f(float %rho1_rec, float 0x3FEAD1AD20000000, float 0x3F1A36E2E0000000)
  %ok_rt2 = call i1 @approx_f(float %rho2_rec, float 0x3FE5B0F760000000, float 0x3F1A36E2E0000000)
  %ok_rt3 = call i1 @approx_f(float %rd3_rt, float 0.5, float 0x3F1A36E2E0000000)

  ; 4. SampleSr monotonicity & Sr(r) / PDF_Sr(r) == rhoEff consistency across all 4 wavelengths
  %r25 = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl0, float 0x401EE147A0000000, float 0x3FEEAC6F60000000, float 0.25)
  %r50 = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl0, float 0x401EE147A0000000, float 0x3FEEAC6F60000000, float 0.5)
  %r99 = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl0, float 0x401EE147A0000000, float 0x3FEEAC6F60000000, float 0x3FEFF7CEE0000000)
  %m0 = fcmp ogt float %r25, 0.0
  %m1 = fcmp ogt float %r50, %r25
  %m2 = fcmp ogt float %r99, %r50
  %ok_mono0 = and i1 %m0, %m1
  %ok_mono = and i1 %ok_mono0, %m2

  %st_sk = insertelement <4 x float> <float 0x401EE147A0000000, float 0x4025000000000000, float 0x402DCCCCC0000000, float 0x401EE147A0000000>, float 0x401EE147A0000000, i32 0
  %rho_sk = insertelement <4 x float> <float 0x3FEEAC6F60000000, float 0x3FEAD1AD20000000, float 0x3FE5B0F760000000, float 0x3FEEAC6F60000000>, float 0x3FEEAC6F60000000, i32 0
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
  %ok_rat0 = call i1 @approx_f(float %rat0, float %rd_r, float 0x3F1A36E2E0000000)
  %ok_rat1 = call i1 @approx_f(float %rat1, float %rd_g, float 0x3F1A36E2E0000000)
  %ok_rat2 = call i1 @approx_f(float %rat2, float %rd_b, float 0x3F1A36E2E0000000)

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

define internal void @test_fix9_cond_tex_reflectance() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  %pdf_a = alloca float, align 4
  call void @pbrt_scene_init(ptr %sc)
  %wr = call i32 @pbrt_write_entire_file(ptr @p_tmp_f9, ptr @s_fix9, i64 292)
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
  call void @pbrt_material_bake(ptr %mats, ptr %texs, i32 %nm)
  ; mats[1] = conductor with dark texture (0.04): f1 >= 0, bflags bit 0 == 0 (dynamic), normal-incidence f ~ 0.04 * D(0)/4
  %m1 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 1
  %m1_k = load i32, ptr %m1, align 4
  %m1_f1p = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 1
  %m1_bfp = getelementptr %struct.PbrtMaterial, ptr %m1, i64 0, i32 17
  %m1_f1 = load i32, ptr %m1_f1p, align 4
  %m1_bf = load i32, ptr %m1_bfp, align 4
  %m1_b0 = and i32 %m1_bf, 1
  %ok_m1k = icmp eq i32 %m1_k, 1
  %ok_m1t = icmp sge i32 %m1_f1, 0
  %ok_m1d = icmp eq i32 %m1_b0, 0

  ; mats[2] = coatedconductor with dark texture (0.04): f1 >= 0, bflags bit 0 == 0
  %m2 = getelementptr %struct.PbrtMaterial, ptr %mats, i64 2
  %m2_k = load i32, ptr %m2, align 4
  %m2_f1p = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 1
  %m2_bfp = getelementptr %struct.PbrtMaterial, ptr %m2, i64 0, i32 17
  %m2_f1 = load i32, ptr %m2_f1p, align 4
  %m2_bf = load i32, ptr %m2_bfp, align 4
  %m2_b0 = and i32 %m2_bf, 1
  %ok_m2k = icmp eq i32 %m2_k, 5
  %ok_m2t = icmp sge i32 %m2_f1, 0
  %ok_m2d = icmp eq i32 %m2_b0, 0

  ; Evaluate normal-incidence reflectance for conductor(tex=0.04, roughness=0.2 -> alpha=sqrt(0.2)):
  ; D(0) = 1/(pi*0.2) ~ 1.59, f = D*G*F/4 ~ 0.014 vs old bug (r=0.5 fallback) -> f ~ 0.18 (>12x higher!)
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %ns = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %du = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %uv = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %lams = insertelement <4 x float> <float 550.0, float 550.0, float 550.0, float 550.0>, float 550.0, i32 0
  %fc = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 1, ptr %texs, %struct.Vec3f %p0, i32 0, %struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %ns, %struct.Vec3f %ns, <4 x float> %lams, i32 0, i32 0, ptr %pdf_a)
  %fc0 = extractelement <4 x float> %fc, i32 0
  %ok_fc0 = fcmp ogt float %fc0, 0x3F747AE140000000 ; > 0.005
  %ok_fc1 = fcmp olt float %fc0, 0x3FA99999A0000000 ; < 0.05 (old 0.5 fallback was ~0.18!)

  ; Coated conductor with dark base (r=0.04) at normal incidence must also stay low (< 0.08, old 0.5 fallback was > 0.18)
  %fcc = call <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr %mats, i32 2, ptr %texs, %struct.Vec3f %p0, i32 0, %struct.Vec3f %ns, %struct.Vec3f %du, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %ns, %struct.Vec3f %ns, <4 x float> %lams, i32 0, i32 0, ptr %pdf_a)
  %fcc0 = extractelement <4 x float> %fcc, i32 0
  %ok_fcc0 = fcmp ogt float %fcc0, 0x3F747AE140000000 ; > 0.005
  %ok_fcc1 = fcmp olt float %fcc0, 0x3FB47AE140000000 ; < 0.08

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
  %wr = call i32 @pbrt_write_entire_file(ptr @p_tmp_f10, ptr @s_fix10, i64 175)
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
  %sa_du = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 5
  %sa_dv = getelementptr %struct.SurfaceInteraction, ptr %si_no_n, i64 0, i32 6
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
  %sb_f11 = getelementptr %struct.SurfaceInteraction, ptr %si_has_n, i64 0, i32 11
  store i32 1073741824, ptr %sb_f11, align 4

  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_no_n, <4 x float> zeroinitializer)
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_has_n, <4 x float> zeroinitializer)

  %sb_ns = getelementptr %struct.SurfaceInteraction, ptr %si_has_n, i64 0, i32 4
  %nsa = load %struct.Vec3f, ptr %sa_ns, align 4
  %nsb = load %struct.Vec3f, ptr %sb_ns, align 4
  %ay = extractvalue %struct.Vec3f %nsa, 1
  %az = extractvalue %struct.Vec3f %nsa, 2
  %by = extractvalue %struct.Vec3f %nsb, 1
  %bz = extractvalue %struct.Vec3f %nsb, 2
  %slope_a = fdiv float %ay, %az
  %slope_b = fdiv float %by, %bz
  %ok_sa = call i1 @approx_f(float %slope_a, float 0xBFC99999A0000000, float 0x3F50624DE0000000) ; -0.20 +- 0.001
  %ok_sb = call i1 @approx_f(float %slope_b, float -0.25, float 0x3F50624DE0000000) ; -0.25 +- 0.001

  ; At v=0.5 a dN/dv of (0,2,0) increases the bitangent's y from 4 to 5.
  store %struct.SurfaceInteraction %si_v, ptr %si_has_n, align 4
  store i32 1073741824, ptr %sb_f11, align 4
  %dv_p = getelementptr %struct.SurfaceInteraction, ptr %si_has_n, i64 0, i32 16
  store %struct.Vec3f { float 0.0, float 2.0, float 0.0 }, ptr %dv_p, align 4
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %nm, ptr %texs, ptr %si_has_n, <4 x float> zeroinitializer)
  %nsc = load %struct.Vec3f, ptr %sb_ns, align 4
  %cy = extractvalue %struct.Vec3f %nsc, 1
  %cz = extractvalue %struct.Vec3f %nsc, 2
  %slope_c = fdiv float %cy, %cz
  %ok_sc = call i1 @approx_f(float %slope_c, float 0xBFC99999A0000000, float 0x3F50624DE0000000)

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
  %ok_v0 = fcmp oeq float %v0, 0x3FAC52C700000000
  %ok_v2 = fcmp oeq float %v2, 0x3FB09A48A0000000
  %ok_v10 = fcmp oeq float %v10, 0x3FE4F6C0E0000000
  %ok_v11 = fcmp oeq float %v11, 0x3FE6C2E220000000
  %ok_v128 = fcmp oeq float %v128, 0x3FBD7CF420000000
  %ok_v2s7 = fcmp oeq float %v2s7, 0x3FE944CB40000000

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

  ; 3. Separable FilterSampler: Gaussian symmetry at u=(0.5,0.5) & Mitchell constant |w| with negative lobe
  call void @pbrt_filter_init_default(ptr %flt)
  %u_mid = insertvalue %struct.Vec2f { float 0.5, float 0.5 }, float 0.5, 1
  %gp = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_mid, ptr %w_a)
  %gx = extractvalue %struct.Vec2f %gp, 0
  %gy = extractvalue %struct.Vec2f %gp, 1
  %gw = load float, ptr %w_a, align 4
  %ok_gx = call i1 @approx_f(float %gx, float 0.0, float 0x3EB0C6F7A0000000)
  %ok_gy = call i1 @approx_f(float %gy, float 0.0, float 0x3EB0C6F7A0000000)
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
  store float 0x3FD5555560000000, ptr %f3, align 4
  store float 0x3FD5555560000000, ptr %f4, align 4
  %mp_c = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_mid, ptr %w_a)
  %u_lobe = insertvalue %struct.Vec2f { float 0x3F847AE140000000, float 0.5 }, float 0.5, 1
  %mp_l = call %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u_lobe, ptr %w_b)
  %mw_c = load float, ptr %w_a, align 4
  %mw_l = load float, ptr %w_b, align 4
  %ok_mwc = fcmp ogt float %mw_c, 1.0
  %neg_mwc = fneg float %mw_c
  %ok_mwl = call i1 @approx_f(float %mw_l, float %neg_mwc, float 0x3EB0C6F7A0000000)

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
%struct.LightLeSample = type { <4 x float>, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, float, float, i32, i32 }
%struct.RGBSigmoidPoly = type { float, float, float }
%struct.PbrtShape = type { i32, %struct.Transform, float, float, float, float, float, float, ptr, i32, i32, i32, i32, i32, i32 }
declare float @pbrt_sample_exponential_with_inv_rate(float, float)
declare <4 x float> @pbrt_blackbody_spec4(<4 x float>, float)
declare float @pbrt_blackbody_normalized(float, float)
declare <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly, <4 x float>)
declare <4 x float> @pbrt_rgb_poly4_eval(<4 x float>, <4 x float>)
declare <4 x float> @pbrt_light_le(ptr, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_rgb_to_illuminant_spec4(%struct.Vec3f, <4 x float>)
declare i32 @pbrt_scene_finalize(ptr)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare i32 @pbrt_light_sample_le(ptr, ptr, %struct.Vec2f, %struct.Vec2f, float, <4 x float>, ptr)
declare void @pbrt_light_pdf_le(ptr, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, i32, ptr, ptr)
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
@fp_ply_file = private unnamed_addr constant [23 x i8] c"/tmp/pbrt-fp-mixed.ply\00", align 1
@fp_pbrt_file = private unnamed_addr constant [24 x i8] c"/tmp/pbrt-fp-mixed.pbrt\00", align 1
@fp_mesh = private unnamed_addr constant [246 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 7\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aelement face 2\0Aproperty list uchar int vertex_indices\0Aproperty int face_indices\0Aend_header\0A0 0 0\0A1 0 0\0A1 1 1\0A0 1 0\0A2 0 0\0A3 0 0\0A2 1 0\0A4 0 1 2 3 42\0A3 4 5 6 9\0A\00", align 1
@fp_scene = private unnamed_addr constant [617 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AShape \22plymesh\22 \22string filename\22 \22pbrt-fp-mixed.ply\22\0AAreaLightSource \22diffuse\22 \22rgb L\22 [1 1 1]\0AAttributeBegin\0ATranslate 4 0 0\0AShape \22plymesh\22 \22string filename\22 \22pbrt-fp-mixed.ply\22\0AAttributeEnd\0AAttributeBegin\0ATranslate 10 0 0\0AShape \22sphere\22 \22float radius\22 1\0AAttributeEnd\0AAttributeBegin\0ATranslate 14 0 0\0AScale 2 3 1\0AShape \22disk\22 \22float radius\22 1\0AAttributeEnd\0AAttributeBegin\0ATranslate 20 0 0\0AShape \22cylinder\22 \22float radius\22 1 \22float zmin\22 -1 \22float zmax\22 1\0AAttributeEnd\0ATranslate 24 0 0\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0  1 0 0  0 1 0  1 1 1]\0A\00", align 1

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

; Reference values from v4 (Float = float), not a second port. Allow
; small differences in logf and Fresnel in the two 100-sample integrals.
define internal void @test_v4_beam() nounwind {
entry:
  %exp = call float @pbrt_fast_exp(float 1.0)
  %bb0 = call float @pbrt_blackbody(float 550.0, float 2700.0)
  %bb1 = call float @pbrt_blackbody(float 550.0, float 6500.0)
  %eb = bitcast float %exp to i32
  %b0 = bitcast float %bb0 to i32
  %b1 = bitcast float %bb1 to i32
  %x = icmp eq i32 %eb, 1076753541
  %y = icmp eq i32 %b0, 1376296082
  %z = icmp eq i32 %b1, 1444718355
  %xy = and i1 %x, %y
  %xyz = and i1 %xy, %z
  %ms = call float @pbrt_beam_diffusion_ms(float 0.75, float 0.25, float 0.0, float 1.5, float 0.5)
  %ss = call float @pbrt_beam_diffusion_ss(float 0.75, float 0.25, float 0.0, float 1.5, float 0.5)
  %m = call i1 @approx_f(float %ms, float 0x3F8B29DC20000000, float 0x3E9421F600000000)
  %s = call i1 @approx_f(float %ss, float 0x3F783E3AC0000000, float 0x3E7AD7F2A0000000)
  %both = and i1 %m, %s
  %fm1 = call float @pbrt_fresnel_moment1(float 0x3FE99999A0000000)
  %fm2 = call float @pbrt_fresnel_moment2(float 1.5)
  %fm1_ok = fcmp oeq float %fm1, 0x3F9B16E120000000
  %fm2_ok = fcmp oeq float %fm2, 0x3FC3BC96A0000000
  %moments = and i1 %fm1_ok, %fm2_ok
  %beam = and i1 %moments, %both
  %all = and i1 %xyz, %beam
  %ok = zext i1 %all to i32
  call void @lml_test_record(ptr @fp_beam, i32 %ok)
  ret void
}

; P(u,v) = (u,v,u*v). On y = 1-x, z = 3/16 we have u = 1/4 or
; 3/4. Trace in decreasing u so the larger root must be returned first.
@fp_saddle = private constant [16 x float] [
  float 0.0, float 0.0, float 0.0, float 1.0, float 0.0, float 0.0,
  float 0.0, float 1.0, float 0.0, float 1.0, float 1.0, float 1.0,
  float 0.0, float 0.0, float 0.0, float 0.0 ]

define internal void @test_v4_roots() nounwind {
entry:
  %t = alloca [2 x float], align 4
  %u = alloca [2 x float], align 4
  %v = alloca [2 x float], align 4
  %ro = insertvalue %struct.Vec3f {float 1.0, float 0.0, float 0.0}, float 0.1875, 2
  %rd = insertvalue %struct.Vec3f {float -1.0, float 0.0, float 0.0}, float 1.0, 1
  %n = call i32 @pbrt_blp_intersect_hot(ptr @fp_saddle, %struct.Vec3f %ro, %struct.Vec3f %rd, float 1.0, ptr %t, ptr %u, ptr %v)
  %two = icmp eq i32 %n, 2
  br i1 %two, label %check, label %done
check:
  %ts = load <2 x float>, ptr %t, align 4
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
  %m = call i32 @pbrt_blp_intersect_hot(ptr @fp_saddle, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.75, ptr %t, ptr %u, ptr %v)
  %one = icmp eq i32 %m, 1
  %k = call i32 @pbrt_blp_intersect_hot(ptr @fp_saddle, %struct.Vec3f %ro, %struct.Vec3f %rd, float 0.25, ptr %t, ptr %u, ptr %v)
  %none = icmp eq i32 %k, 0
  %limits = and i1 %one, %none
  %pass = and i1 %limits, %sorted
  br label %done
done:
  %ok = phi i1 [ false, %entry ], [ %pass, %check ]
  %ret = zext i1 %ok to i32
  call void @lml_test_record(ptr @fp_roots, i32 %ret)
  ret void
}

; Four equiprobable strata per axis, repeated eight times. Both rows
; integrate to 2, with conditionals (1/4,3/4) and (1,0), respectively.
@fp_weights = private constant [4 x float] [float 1.0, float 3.0, float 4.0, float 0.0]
%struct.PiecewiseConstant2D = type { i32, i32, float, float, ptr, ptr, ptr, float, i32, ptr, ptr, ptr, float }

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

define internal void @test_fp_math() nounwind {
entry:
  ; OneMinusEpsilon leaves a 2^-24 survival probability.
  %t = call float @pbrt_sample_exponential_with_inv_rate(float 0x3FEFFFFFE0000000, float 1.0)
  %a = call i1 @approx_f(float %t, float 0x4030A2B240000000, float 0x3EC0C6F7A0000000)
  %edge = call float @pbrt_sample_exponential_with_inv_rate(float 1.0, float 0.5)
  %b = call i1 @approx_f(float %edge, float 0x4020A2B240000000, float 0x3EC0C6F7A0000000)
  %both = and i1 %a, %b
  %pass = zext i1 %both to i32
  call void @lml_test_record(ptr @fp_tail, i32 %pass)

  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.5)
  %lams = extractvalue %struct.SampledWavelengths %sw, 0
  %bb = call <4 x float> @pbrt_blackbody_spec4(<4 x float> %lams, float 1600.0)
  %l0 = extractelement <4 x float> %lams, i32 0
  %b0 = extractelement <4 x float> %bb, i32 0
  %ref = call float @pbrt_blackbody_normalized(float %l0, float 1600.0)
  %bbok = fcmp oeq float %b0, %ref
  ; x = -1/sqrt(3) maps to 0.25 for both ordinary and baked spectra.
  %raw = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly {float 0.0, float 0.0, float 0xBFE279A740000000}, <4 x float> %lams)
  %bake = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> <float 0.0, float 0.0, float 0xBFE279A740000000, float 1.0>, <4 x float> %lams)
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
  %query = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wi, i32 0)
  %match = fcmp oeq float %pdf, %query
  %density = call i1 @approx_f(float %pdf, float 0x3FAB2995E0000000, float 0x3E7AD7F2A0000000)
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

define internal i1 @check_fp_hit(ptr %bvh, float %x, float %y, float %z, i32 %lid) nounwind {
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
  %a = call i1 @approx_f(float %actual, float %z, float 0x3EC0C6F7A0000000)
  %b = icmp eq i32 %id, %lid
  %ok = and i1 %a, %b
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
  call void @pbrt_light_pdf_le(ptr %lt, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %d, i32 1, ptr %pp, ptr %pd)
  %qp = load float, ptr %pp, align 4
  %qd = load float, ptr %pd, align 4
  %ref = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %n)
  %li = call %struct.LightLiSample @pbrt_light_sample_li(ptr %lt, ptr null, %struct.Vec3f %ref, %struct.Vec3f %n, %struct.Vec2f %uv, float 0.5, <4 x float> %lam, i32 0)
  %wi = extractvalue %struct.LightLiSample %li, 1
  %pdf = extractvalue %struct.LightLiSample %li, 2
  %pdf2 = call float @pbrt_light_pdf_li(ptr %lt, %struct.Vec3f %ref, %struct.Vec3f %p, %struct.Vec3f %n, %struct.Vec3f %wi, i32 0)
  %a = call i1 @approx_f(float %pos, float %area_pdf, float 0x3EC0C6F7A0000000)
  %b = call i1 @approx_f(float %dir, float %qd, float 0x3EC0C6F7A0000000)
  %c = call i1 @approx_f(float %pdf, float %area_pdf, float 0x3EE0C6F7A0000000)
  %e = call i1 @approx_f(float %pdf, float %pdf2, float 0x3EC0C6F7A0000000)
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
@ns_ply_path = private unnamed_addr constant [22 x i8] c"/tmp/pbrt-normals.ply\00"
@ns_scene_path = private unnamed_addr constant [23 x i8] c"/tmp/pbrt-normals.pbrt\00"
@ns_ply = private unnamed_addr constant [253 x i8] c"ply\0Aformat ascii 1.0\0Aelement vertex 3\0Aproperty float x\0Aproperty float y\0Aproperty float z\0Aproperty float nx\0Aproperty float ny\0Aproperty float nz\0Aelement face 1\0Aproperty list uchar int vertex_indices\0Aend_header\0A0 0 0 0 0 2\0A1 0 0 1 0 0\0A0 1 0 1 0 0\0A3 0 1 2\0A\00"
@ns_scene = private unnamed_addr constant [564 x i8] c"Film \22rgb\22 \22integer xresolution\22 4 \22integer yresolution\22 4\0AWorldBegin\0AShape \22plymesh\22 \22string filename\22 \22pbrt-normals.ply\22\0ATranslate 2 0 0\0AScale 2 1 1\0AShape \22plymesh\22 \22string filename\22 \22pbrt-normals.ply\22\0ATranslate 2 0 0\0AShape \22trianglemesh\22 \22point3 P\22 [0 0 0 1 0 0 0 1 0] \22normal N\22 [0 0 2 1 0 0 1 0 0] \22integer indices\22 [0 1 2]\0ATranslate 2 0 0\0AShape \22bilinearmesh\22 \22point3 P\22 [0 0 0 1 0 0 0 1 0 1 1 0] \22normal N\22 [0 0 2 1 0 0 0 0 2 1 0 0] \22integer indices\22 [0 1 2 3]\0ATranslate 2 0 0\0AAreaLightSource \22diffuse\22\0AShape \22plymesh\22 \22string filename\22 \22pbrt-normals.ply\22\0A\00"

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
  %xok = call i1 @approx_f(float %nx, float %rx, float 0x3EB0C6F7A0000000)
  %zok = call i1 @approx_f(float %nz, float %rz, float 0x3EB0C6F7A0000000)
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
  %ux_ok = fcmp oeq float %ux, %target
  %uz_ok = fcmp oeq float %uz, -2.0
  %u_ok = and i1 %ux_ok, %uz_ok
  %v2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %v)
  %v_ok = fcmp oeq float %v2, 0.0
  %partials = and i1 %u_ok, %v_ok
  %checked = select i1 %tri, i1 %partials, i1 true
  %ok = and i1 %normal, %checked
  ret i1 %ok
fail:
  ret i1 false
}

define internal void @test_normal_weights() nounwind {
entry:
  %sc = alloca %struct.PbrtScene, align 16
  call void @pbrt_scene_init(ptr %sc)
  %w0 = call i32 @pbrt_write_entire_file(ptr @ns_ply_path, ptr @ns_ply, i64 252)
  %w1 = call i32 @pbrt_write_entire_file(ptr @ns_scene_path, ptr @ns_scene, i64 563)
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
  %all = and i1 %ply, %inline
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
  %w1 = call i32 @pbrt_write_entire_file(ptr @fp_pbrt_file, ptr @fp_scene, i64 616)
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
  %p0 = call i1 @check_fp_hit(ptr %bvh, float 0.5, float 0.5, float 0.25, i32 -1)
  %p1 = call i1 @check_fp_hit(ptr %bvh, float 4.5, float 0.5, float 0.25, i32 0)
  %p2 = call i1 @check_fp_hit(ptr %bvh, float 6.25, float 0.25, float 0.0, i32 1)
  %p3 = call i1 @check_fp_hit(ptr %bvh, float 24.5, float 0.5, float 0.25, i32 5)
  %p4 = call i1 @check_fp_hit(ptr %bvh, float 10.5, float 0.0, float 0x3FEBB67AE0000000, i32 2)
  %p5 = call i1 @check_fp_hit(ptr %bvh, float 2.25, float 0.25, float 0.0, i32 -1)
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
  ; Sphere/cylinder: 4*pi. Disk under Scale(2,3,1): 6*pi.
  %a = call i1 @check_fp_area(ptr %ls, i64 2, float 0x3FB45F3060000000, %struct.Vec2f %midpoint)
  %b = call i1 @check_fp_area(ptr %ls, i64 3, float 0x3FAB2995E0000000, %struct.Vec2f %midpoint)
  %c = call i1 @check_fp_area(ptr %ls, i64 4, float 0x3FB45F3060000000, %struct.Vec2f %midpoint)
  %ab = and i1 %a, %b
  %quads = and i1 %ab, %c
  ; |(1,0,v) x (0,1,u)| = sqrt(1.5) at the center of either patch.
  %e = call i1 @check_fp_area(ptr %ls, i64 0, float 0x3FEA20BD80000000, %struct.Vec2f %midpoint)
  %f = call i1 @check_fp_area(ptr %ls, i64 5, float 0x3FEA20BD80000000, %struct.Vec2f %midpoint)
  %center_ok = and i1 %e, %f
  ; A constant density matching the center would fail at (1/4, 3/4).
  %off = call i1 @check_fp_area(ptr %ls, i64 5, float 0x3FE91A5560000000, %struct.Vec2f {float 0.25, float 0.75})
  %pdf_ok = and i1 %center_ok, %off
  ; Power uses the 3x3 midpoint estimate, not the area of two triangles.
  %ap = getelementptr %struct.PbrtLight, ptr %ls, i64 0, i32 6
  %estimate = load float, ptr %ap, align 4
  %est_ok = call i1 @approx_f(float %estimate, float 0x3FF4651040000000, float 0x3EB0C6F7A0000000)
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
  %eq = call i1 @approx_f(float %prob, float %prob2, float 0x3E7AD7F2A0000000)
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
  call void @pbrt_film_add_sample(ptr %film, i32 0, i32 0, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl, float 0x3E30000000000000)
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> splat (float 1.0), %struct.SampledWavelengths %swl)
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f { float 0.5, float 0.5 }, <4 x float> splat (float 0x3E30000000000000), %struct.SampledWavelengths %swl)
  %sy = getelementptr double, ptr %spl, i64 1
  %sum = load double, ptr %y, align 8
  %weight = load double, ptr %w, align 8
  %splat = load double, ptr %sy, align 8
  %factor = fadd double 1.0, 0x3E30000000000000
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
  %small = fcmp olt float %red, 0x3E50000000000000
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
  %x = load <12 x i32>, ptr %seq, align 16
  %y = load <12 x i32>, ptr %par, align 16
  %eq = icmp eq <12 x i32> %x, %y
  %mask = bitcast <12 x i1> %eq to i12
  %all = icmp eq i12 %mask, -1
  %z = extractelement <12 x i32> %x, i32 2
  %nz = icmp ne i32 %z, 0
  %ok = and i1 %all, %nz
  %pass = zext i1 %ok to i32
  call void @lml_test_record(ptr @normal_reduction, i32 %pass)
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
  store float 0x401921FB60000000, ptr %phi, align 4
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
  call void @test_fix10_tri_n_bump_tan()
  call void @test_fix11_halton_dp_and_filtersamp()
  call void @test_fp_math()
  call void @test_v4_beam()
  call void @test_v4_roots()
  call void @test_v4_cdf()
  call void @test_fp_env()
  %raw_env = call i1 @check_aces_env(i32 2)
  %packed_env = call i1 @check_aces_env(i32 64)
  %aces = and i1 %raw_env, %packed_env
  %aces_ok = zext i1 %aces to i32
  call void @lml_test_record(ptr @aces_env, i32 %aces_ok)
  call void @test_normal_weights()
  call void @test_normal_reduction()
  call void @test_quadric_intervals()
  call void @test_fp_geometry()
  call void @test_film_double()
  call void @test_film_storage()
  ret void
}
