; lib/core/bxdf.ll -- Spectral RGB lifting (Albedo/Unbounded/Illuminant), Textures
; (Constant/ImageMap MIPMap), and 6-material SIMD <4 x float> BSDFs matching pbrt-v4:
;   0=Diffuse, 1=Conductor, 2=Dielectric, 3=DiffuseTransmission,
;   4=CoatedDiffuse (stochastic LayeredBxDF), 5=CoatedConductor (stochastic LayeredBxDF).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.RGBSigmoidPoly = type { float, float, float }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.TrowbridgeReitz = type { float, float }
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtTexture = type { i32, i32, %struct.Vec3f, float, float, float, float, ptr, ptr }
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32
}
; Prepared per-interaction BSDF shading state (LL3: evaluate frame, roughness,
; regularization, dispersion eta, and textured spectral albedos once per hit).
; 0:kind (0,1,2,3,4,5,7), 1:bflags, 2:f0 (eta or pr), 3:f1 (th or pt or h),
; 4:fr (%struct.Frame), 5:wo_loc (%struct.Vec3f; Diff/DTrans: {woz, tot_dt, 0}),
; 6:tr0 (%struct.TrowbridgeReitz), 7:tr1 (%struct.TrowbridgeReitz),
; 8:spec0 (<4 x float>), 9:spec1 (<4 x float>), 10:spec2 (<4 x float>), 11:mp (ptr)
%struct.PbrtPreparedBSDF = type {
  i32, i32, float, float,
  %struct.Frame, %struct.Vec3f,
  %struct.TrowbridgeReitz, %struct.TrowbridgeReitz,
  <4 x float>, <4 x float>, <4 x float>,
  ptr
}

declare float @llvm.fabs.f32(float)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.maxnum.f32(float, float)
declare <4 x float> @llvm.maxnum.v4f32(<4 x float>, <4 x float>)
declare float @llvm.minnum.f32(float, float)
declare <4 x float> @llvm.minnum.v4f32(<4 x float>, <4 x float>)
declare float @llvm.sqrt.f32(float)
declare <4 x float> @llvm.sqrt.v4f32(<4 x float>)
declare float @llvm.floor.f32(float)
declare <4 x float> @llvm.floor.v4f32(<4 x float>)
declare i1 @llvm.expect.i1(i1, i1)
declare float @llvm.fmuladd.f32(float, float, float)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @lml_fast_expf(float)
declare <4 x float> @lml_fast_exp4f(<4 x float>)
declare float @lml_expf(float)
declare float @lml_logf(float)
declare float @lml_sinf(float)
declare float @lml_cosf(float)
declare { float, float } @pbrt_fast_sincosf(float) nounwind memory(none)
declare float @lml_atan2f(float, float)
declare float @lml_powf(float, float)
declare float @lml_lerpf(float, float, float)
declare float @pbrt_safe_asinf(float)
declare float @pbrt_clampf(float, float, float)
declare float @lml_safe_sqrtf(float)
declare float @pbrt_spec_avg(<4 x float>)
declare <4 x float> @pbrt_spec_safe_div(<4 x float>, <4 x float>)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare float @lml_rng_uniform_f32(ptr)
declare i64 @lml_hash_u64(i64, i64)
declare i32 @pbrt_spec_is_black(<4 x float>)
declare float @pbrt_hg_p(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f)
declare void @pbrt_coordinate_system(%struct.Vec3f, ptr, ptr)
declare %struct.Frame @pbrt_frame_from_z(%struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_to_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f)

declare %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f)
declare float @pbrt_cosine_hemisphere_pdf(float)
declare float @pbrt_power_heuristic(i32, float, i32, float)

declare ptr @pbrt_colorspace_srgb()
declare %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr, %struct.Vec3f)
declare <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly, <4 x float>)
declare float @pbrt_densely_sampled_eval(ptr, float)
declare <4 x float> @pbrt_densely_sampled_eval4(ptr, <4 x float>)
declare <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f)
declare <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f)
declare <4 x float> @pbrt_rgb_poly4_eval(<4 x float>, <4 x float>)

declare %struct.Vec3f @pbrt_reflect(%struct.Vec3f, %struct.Vec3f)
declare i32 @pbrt_refract(%struct.Vec3f, %struct.Vec3f, float, ptr, ptr)
declare float @pbrt_fresnel_dielectric(float, float)
declare <4 x float> @pbrt_fresnel_complex4(float, <4 x float>, <4 x float>) nounwind memory(none)
declare float @pbrt_fresnel_moment1(float)
declare float @pbrt_fresnel_moment2(float)
declare float @pbrt_tr_roughness_to_alpha(float)
declare %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz)
declare float @pbrt_named_spectrum_eval(i32, float) nounwind memory(read)
declare float @pbrt_eval_spectrum_pairs_clamped(ptr, i32, float) nounwind memory(read)
declare float @pbrt_tr_d(%struct.TrowbridgeReitz, %struct.Vec3f)
declare float @pbrt_tr_lambda(%struct.TrowbridgeReitz, %struct.Vec3f)
declare float @pbrt_tr_g(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f)
declare float @pbrt_tr_d_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec2f)

declare %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr, float, float, float, float, float, float)
declare float @pbrt_mipmap_lookup_float(ptr, float, float, float, float, float, float)
declare %struct.Vec3f @pbrt_proc_tex_eval_rgb(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f)
declare %struct.Vec3f @pbrt_proc_tex_eval_rgb_face(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32)
declare float @pbrt_proc_tex_eval_float_face(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, i32)
declare %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, i32)
declare float @pbrt_proc_tex_eval_float_diff(ptr, i32, %struct.Vec3f, %struct.Vec3f, %struct.Vec2f, <4 x float>, i32)
declare ptr @pbrt_bssrdf_table_get_or_create(float, float)
declare <4 x float> @pbrt_subsurface_f(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare <4 x float> @pbrt_subsurface_f_tex(ptr, ptr, %struct.Vec3f, i32, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_subsurface_pdf(ptr, %struct.Vec3f, %struct.Vec3f)
declare %struct.BSDFSample @pbrt_subsurface_sample(ptr, %struct.Vec3f, float, %struct.Vec2f, <4 x float>)
declare %struct.BSDFSample @pbrt_subsurface_sample_tex(ptr, ptr, %struct.Vec3f, i32, %struct.Vec2f, %struct.Vec3f, %struct.Vec3f, float, %struct.Vec2f, <4 x float>)
declare <4 x float> @pbrt_measured_bsdf_f(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>)
declare float @pbrt_measured_bsdf_pdf(ptr, %struct.Vec3f, %struct.Vec3f)
declare <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr, %struct.Vec3f, %struct.Vec3f, <4 x float>, ptr)
declare %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr, %struct.Vec3f, %struct.Vec2f, <4 x float>)

; Fused dielectric Fresnel + Snell state: 0:R, 1:etap, 2:inv_etap, 3:ct, 4:rs_n (ci - etap*ct), 5:tir
%struct.FresnelDielRes = type { float, float, float, float, float, i32 }

define internal %struct.FresnelDielRes @fresnel_dielectric_fused(float %ci_in, float %eta_in) nounwind memory(none) alwaysinline {
entry:
  %ci0 = call float @clamp_nan_b(float %ci_in, float -1.0, float 1.0)
  %lt0 = fcmp olt float %ci0, 0.0
  %inv_e = fdiv contract nsz float 1.0, %eta_in
  %nci = fneg contract nsz float %ci0
  %etap = select i1 %lt0, float %inv_e, float %eta_in
  %inv_etap = select i1 %lt0, float %eta_in, float %inv_e
  %ci = select i1 %lt0, float %nci, float %ci0
  %ci2 = fmul contract nsz float %ci, %ci
  %s2i0 = fsub contract nsz float 1.0, %ci2
  %s2i = call float @clamp_nan_b(float %s2i0, float 0.0, float 1.0)
  %inv_e2 = fmul contract nsz float %inv_etap, %inv_etap
  %s2t = fmul contract nsz float %s2i, %inv_e2
  %tir = fcmp oge float %s2t, 1.0
  br i1 %tir, label %ret_tir, label %compute
ret_tir:
  %t0 = insertvalue %struct.FresnelDielRes undef, float 1.0, 0
  %t1 = insertvalue %struct.FresnelDielRes %t0, float %etap, 1
  %t2 = insertvalue %struct.FresnelDielRes %t1, float %inv_etap, 2
  %t3 = insertvalue %struct.FresnelDielRes %t2, float 0.0, 3
  %t4 = insertvalue %struct.FresnelDielRes %t3, float 0.0, 4
  %t5 = insertvalue %struct.FresnelDielRes %t4, i32 1, 5
  ret %struct.FresnelDielRes %t5
compute:
  %c2t = fsub contract nsz float 1.0, %s2t
  %ct = call float @lml_safe_sqrtf(float %c2t)
  %eci = fmul contract nsz float %etap, %ci
  %ect = fmul contract nsz float %etap, %ct
  %rp_n = fsub contract nsz float %eci, %ct
  %rp_d = fadd contract nsz float %eci, %ct
  %rs_n = fsub contract nsz float %ci, %ect
  %rs_d = fadd contract nsz float %ci, %ect
  ; Single combined fdiv for 0.5 * (r_parl^2 + r_perp^2)
  %rn0 = fmul contract nsz float %rp_n, %rs_d
  %rn1 = fmul contract nsz float %rs_n, %rp_d
  %pd = fmul contract nsz float %rp_d, %rs_d
  %rn0_2 = fmul contract nsz float %rn0, %rn0
  %num = call contract nsz float @llvm.fmuladd.f32(float %rn1, float %rn1, float %rn0_2)
  %pd2 = fmul contract nsz float %pd, %pd
  %den = fmul contract nsz float 2.0, %pd2
  %R = fdiv contract nsz float %num, %den
  %r0 = insertvalue %struct.FresnelDielRes undef, float %R, 0
  %r1 = insertvalue %struct.FresnelDielRes %r0, float %etap, 1
  %r2 = insertvalue %struct.FresnelDielRes %r1, float %inv_etap, 2
  %r3 = insertvalue %struct.FresnelDielRes %r2, float %ct, 3
  %r4 = insertvalue %struct.FresnelDielRes %r3, float %rs_n, 4
  %r5 = insertvalue %struct.FresnelDielRes %r4, i32 0, 5
  ret %struct.FresnelDielRes %r5
}

; ============================================================================
; Spectral RGB Lifting (Albedo / Unbounded / Illuminant) matching pbrt-v4
; ============================================================================

define internal float @clamp_nan_b(float %v, float %lo, float %hi) nounwind memory(none) alwaysinline {
entry:
  %ge = fcmp oge float %v, %lo
  %v1 = select i1 %ge, float %v, float %lo
  %le = fcmp ole float %v1, %hi
  %v2 = select i1 %le, float %v1, float %hi
  ret float %v2
}

define internal float @safe_eta_b(float %eta) nounwind memory(none) alwaysinline {
entry:
  %gt0 = fcmp ogt float %eta, 0.0
  %fin = fcmp olt float %eta, 0x7FF0000000000000
  %ok = and i1 %gt0, %fin
  %r = select i1 %ok, float %eta, float 1.5
  ret float %r
}

define dso_local <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %rgb_in, <4 x float> %lams) nounwind memory(read) {
entry:
  %cs = call ptr @pbrt_colorspace_srgb()
  %tbl_p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 7
  %tbl = load ptr, ptr %tbl_p, align 8
  %r0 = extractvalue %struct.Vec3f %rgb_in, 0
  %g0 = extractvalue %struct.Vec3f %rgb_in, 1
  %b0 = extractvalue %struct.Vec3f %rgb_in, 2
  %r = call float @clamp_nan_b(float %r0, float 0.0, float 1.0)
  %g = call float @clamp_nan_b(float %g0, float 0.0, float 1.0)
  %b = call float @clamp_nan_b(float %b0, float 0.0, float 1.0)
  %rgb = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %poly = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %rgb)
  %spec = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %poly, <4 x float> %lams)
  ret <4 x float> %spec
}

define dso_local <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %rgb_in, <4 x float> %lams) nounwind memory(read) {
entry:
  %r0 = extractvalue %struct.Vec3f %rgb_in, 0
  %g0 = extractvalue %struct.Vec3f %rgb_in, 1
  %b0 = extractvalue %struct.Vec3f %rgb_in, 2
  %r = call float @clamp_nan_b(float %r0, float 0.0, float 0x46293E5940000000) ; 1e30
  %g = call float @clamp_nan_b(float %g0, float 0.0, float 0x46293E5940000000)
  %b = call float @clamp_nan_b(float %b0, float 0.0, float 0x46293E5940000000)
  %gt1 = fcmp ogt float %g, %r
  %m0 = select i1 %gt1, float %g, float %r
  %gt2 = fcmp ogt float %b, %m0
  %m = select i1 %gt2, float %b, float %m0
  %is_z = fcmp ule float %m, 0.0
  br i1 %is_z, label %ret0, label %lift
ret0:
  ret <4 x float> zeroinitializer
lift:
  %sc = fmul float 2.0, %m
  %inv = fdiv float 1.0, %sc
  %rs = fmul float %r, %inv
  %gs = fmul float %g, %inv
  %bs = fmul float %b, %inv
  %rgb_n = call %struct.Vec3f @pbrt_vec3_make(float %rs, float %gs, float %bs)
  %cs = call ptr @pbrt_colorspace_srgb()
  %tbl_p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 7
  %tbl = load ptr, ptr %tbl_p, align 8
  %poly = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %rgb_n)
  %s0 = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %poly, <4 x float> %lams)
  %v0 = insertelement <4 x float> undef, float %sc, i32 0
  %vsc = shufflevector <4 x float> %v0, <4 x float> undef, <4 x i32> zeroinitializer
  %res = fmul <4 x float> %s0, %vsc
  ret <4 x float> %res
}

define dso_local <4 x float> @pbrt_rgb_to_illuminant_spec4(%struct.Vec3f %rgb_in, <4 x float> %lams) nounwind memory(read) {
entry:
  %base = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %rgb_in, <4 x float> %lams)
  %cs = call ptr @pbrt_colorspace_srgb()
  %il_p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 6
  %il = load ptr, ptr %il_p, align 8
  %vil = call <4 x float> @pbrt_densely_sampled_eval4(ptr %il, <4 x float> %lams)
  %res = fmul <4 x float> %base, %vil
  ret <4 x float> %res
}

; Helper: resolve texture id to constant RGB if constant or unset; returns i1 true if constant
define internal i1 @mat_const_tex_rgb(ptr %textures, i32 %n_tex, i32 %tid, %struct.Vec3f %fallback, ptr %out_rgb) nounwind {
entry:
  %no0 = icmp slt i32 %tid, 0
  %no1 = icmp eq ptr %textures, null
  %no2 = icmp sge i32 %tid, %n_tex
  %no01 = or i1 %no0, %no1
  %use_fb = or i1 %no01, %no2
  br i1 %use_fb, label %ret_fb, label %chk_t
ret_fb:
  store %struct.Vec3f %fallback, ptr %out_rgb, align 4
  ret i1 true
chk_t:
  %t64 = sext i32 %tid to i64
  %tp = getelementptr %struct.PbrtTexture, ptr %textures, i64 %t64
  %kp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %is_c = icmp eq i32 %k, 0
  br i1 %is_c, label %ret_c, label %ret_dyn
ret_c:
  %cp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 2
  %cv = load %struct.Vec3f, ptr %cp, align 4
  store %struct.Vec3f %cv, ptr %out_rgb, align 4
  ret i1 true
ret_dyn:
  ret i1 false
}

; Helper: resolve texture id to constant float if constant or unset; returns i1 true if constant
define internal i1 @mat_const_tex_float(ptr %textures, i32 %n_tex, i32 %tid, float %fallback, ptr %out_f) nounwind {
entry:
  %no0 = icmp slt i32 %tid, 0
  %no1 = icmp eq ptr %textures, null
  %no2 = icmp sge i32 %tid, %n_tex
  %no01 = or i1 %no0, %no1
  %use_fb = or i1 %no01, %no2
  br i1 %use_fb, label %ret_fb, label %chk_t
ret_fb:
  store float %fallback, ptr %out_f, align 4
  ret i1 true
chk_t:
  %t64 = sext i32 %tid to i64
  %tp = getelementptr %struct.PbrtTexture, ptr %textures, i64 %t64
  %kp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %is_c = icmp eq i32 %k, 0
  br i1 %is_c, label %ret_c, label %ret_dyn
ret_c:
  %cp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 2
  %cv = load %struct.Vec3f, ptr %cp, align 4
  %cr = extractvalue %struct.Vec3f %cv, 0
  %cg = extractvalue %struct.Vec3f %cv, 1
  %cb = extractvalue %struct.Vec3f %cv, 2
  %cs0 = fadd float %cr, %cg
  %cs1 = fadd float %cs0, %cb
  %cavg = fdiv float %cs1, 3.0
  store float %cavg, ptr %out_f, align 4
  ret i1 true
ret_dyn:
  ret i1 false
}

; Pre-bake constant material spectra, remapped TR alphas, and Hair setup once at scene finalize
define dso_local void @pbrt_material_bake(ptr %mp, ptr %textures, i32 %n_tex) nounwind {
entry:
  %rgb_a = alloca %struct.Vec3f, align 4
  %rgb_b = alloca %struct.Vec3f, align 4
  %ru_a = alloca float, align 4
  %rv_a = alloca float, align 4
  %hiv0_a = alloca float, align 4
  %hiv1_a = alloca float, align 4
  %hiv2_a = alloca float, align 4
  %hmc0_a = alloca float, align 4
  %hmc1_a = alloca float, align 4
  %hmc2_a = alloca float, align 4
  %hsm0_a = alloca i8, align 1
  %hsm1_a = alloca i8, align 1
  %hsm2_a = alloca i8, align 1
  %null_m = icmp eq ptr %mp, null
  br i1 %null_m, label %done, label %go
go:
  %kp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 0
  %t0p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %t1p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %r0p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %r1p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %r2p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 6
  %rup = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %rvp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %etap = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 9
  %rmp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %b0p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %b1p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %b2p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 15
  %bep = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %bfp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 17

  %old_f17 = load i32, ptr %bfp, align 4
  %disp_bits = and i32 %old_f17, -16
  store i32 %disp_bits, ptr %bfp, align 4
  %kind = load i32, ptr %kp, align 4
  %tex_r = load i32, ptr %t0p, align 4
  %tex_t = load i32, ptr %t1p, align 4
  %rgb_r0 = load %struct.Vec3f, ptr %r0p, align 4
  %rgb_t0 = load %struct.Vec3f, ptr %r1p, align 4
  %rgb_a0 = load %struct.Vec3f, ptr %r2p, align 4
  %ru = load float, ptr %rup, align 4
  %rv = load float, ptr %rvp, align 4
  %eta_raw = load float, ptr %etap, align 4
  %eta = call float @safe_eta_b(float %eta_raw)
  %remap = load i32, ptr %rmp, align 4

  switch i32 %kind, label %done [
    i32 0, label %bk_diff
    i32 1, label %bk_cond
    i32 2, label %bk_diel
    i32 3, label %bk_dtrans
    i32 4, label %bk_cdiff
    i32 5, label %bk_ccond
    i32 7, label %bk_hair
    i32 10, label %bk_sss
  ]

bk_diff:
  %c_d = call i1 @mat_const_tex_rgb(ptr %textures, i32 %n_tex, i32 %tex_r, %struct.Vec3f %rgb_r0, ptr %rgb_a)
  br i1 %c_d, label %bk_diff_st, label %done
bk_diff_st:
  %cr_d = load %struct.Vec3f, ptr %rgb_a, align 4
  %p_d = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %cr_d)
  store <4 x float> %p_d, ptr %b0p, align 4
  %bf_d = or i32 %disp_bits, 1
  store i32 %bf_d, ptr %bfp, align 4
  ret void

bk_cond:
  %tr_c = call %struct.TrowbridgeReitz @make_tr_aniso(float %ru, float %rv, i32 %remap)
  %cax = extractvalue %struct.TrowbridgeReitz %tr_c, 0
  %cay = extractvalue %struct.TrowbridgeReitz %tr_c, 1
  %ce0 = insertelement <4 x float> zeroinitializer, float %cax, i32 0
  %ce1 = insertelement <4 x float> %ce0, float %cay, i32 1
  store <4 x float> %ce1, ptr %bep, align 4
  %c_has_tr = icmp sge i32 %tex_r, 0
  br i1 %c_has_tr, label %bk_cond_tex, label %bk_cond_const
bk_cond_tex:
  %bf_ct = or i32 %disp_bits, 8 ; leave b0/b1 unbaked for textured reflectance
  store i32 %bf_ct, ptr %bfp, align 4
  ret void
bk_cond_const:
  %p_ce = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_r0)
  %p_ck = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_t0)
  store <4 x float> %p_ce, ptr %b0p, align 4
  store <4 x float> %p_ck, ptr %b1p, align 4
  %bf_c = or i32 %disp_bits, 11
  store i32 %bf_c, ptr %bfp, align 4 ; 1 | 2 | 8
  ret void

bk_diel:
  %tr_e = call %struct.TrowbridgeReitz @make_tr_aniso(float %ru, float %rv, i32 %remap)
  %eax = extractvalue %struct.TrowbridgeReitz %tr_e, 0
  %eay = extractvalue %struct.TrowbridgeReitz %tr_e, 1
  %ee0 = insertelement <4 x float> zeroinitializer, float %eax, i32 0
  %ee1 = insertelement <4 x float> %ee0, float %eay, i32 1
  store <4 x float> %ee1, ptr %bep, align 4
  %bf_e = or i32 %disp_bits, 8
  store i32 %bf_e, ptr %bfp, align 4
  ret void

bk_dtrans:
  %dt_f3p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %dt_f10p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %dt_has_sc = load i32, ptr %dt_f3p, align 4
  %dt_sc_raw = load float, ptr %dt_f10p, align 4
  %dt_sc_cl = call float @clamp_nan_b(float %dt_sc_raw, float 0.0, float 0x47EFFFFFE0000000)
  %dt_use_sc = icmp eq i32 %dt_has_sc, 1
  %dt_sc = select i1 %dt_use_sc, float %dt_sc_cl, float 1.0
  %c_dr = call i1 @mat_const_tex_rgb(ptr %textures, i32 %n_tex, i32 %tex_r, %struct.Vec3f %rgb_r0, ptr %rgb_a)
  %c_dt = call i1 @mat_const_tex_rgb(ptr %textures, i32 %n_tex, i32 %tex_t, %struct.Vec3f %rgb_t0, ptr %rgb_b)
  br i1 %c_dr, label %bk_dt_r, label %bk_dt_chk_t
bk_dt_r:
  %cr_dt = load %struct.Vec3f, ptr %rgb_a, align 4
  %p_dr0 = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %cr_dt)
  %dr_e3 = extractelement <4 x float> %p_dr0, i32 3
  %dr_e3s = fmul float %dr_e3, %dt_sc
  %p_dr = insertelement <4 x float> %p_dr0, float %dr_e3s, i32 3
  store <4 x float> %p_dr, ptr %b0p, align 4
  br label %bk_dt_chk_t
bk_dt_chk_t:
  %fl_dt0 = phi i32 [ 0, %bk_dtrans ], [ 1, %bk_dt_r ]
  br i1 %c_dt, label %bk_dt_t, label %bk_dt_fin
bk_dt_t:
  %ct_dt = load %struct.Vec3f, ptr %rgb_b, align 4
  %p_dt0 = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %ct_dt)
  %dt_e3 = extractelement <4 x float> %p_dt0, i32 3
  %dt_e3s = fmul float %dt_e3, %dt_sc
  %p_dt = insertelement <4 x float> %p_dt0, float %dt_e3s, i32 3
  store <4 x float> %p_dt, ptr %b1p, align 4
  %fl_dt1 = or i32 %fl_dt0, 2
  br i1 %c_dr, label %bk_dt_pr, label %bk_dt_fin
bk_dt_pr:
  ; Precompute constant pr, pt, tot, and scale in baked_extra
  %cr_dt2 = load %struct.Vec3f, ptr %rgb_a, align 4
  %dr0 = extractvalue %struct.Vec3f %cr_dt2, 0
  %dr1 = extractvalue %struct.Vec3f %cr_dt2, 1
  %dr2 = extractvalue %struct.Vec3f %cr_dt2, 2
  %dt0 = extractvalue %struct.Vec3f %ct_dt, 0
  %dt1 = extractvalue %struct.Vec3f %ct_dt, 1
  %dt2 = extractvalue %struct.Vec3f %ct_dt, 2
  %dr0c = call float @clamp_nan_b(float %dr0, float 0.0, float 1.0)
  %dr1c = call float @clamp_nan_b(float %dr1, float 0.0, float 1.0)
  %dr2c = call float @clamp_nan_b(float %dr2, float 0.0, float 1.0)
  %dt0c = call float @clamp_nan_b(float %dt0, float 0.0, float 1.0)
  %dt1c = call float @clamp_nan_b(float %dt1, float 0.0, float 1.0)
  %dt2c = call float @clamp_nan_b(float %dt2, float 0.0, float 1.0)
  %sra = fadd float %dr0c, %dr1c
  %sr_s = fadd float %sra, %dr2c
  %sta = fadd float %dt0c, %dt1c
  %st_s = fadd float %sta, %dt2c
  %tot_dt = fadd float %sr_s, %st_s
  %t_ok = fcmp ogt float %tot_dt, 0.0
  %pr_0 = fdiv float %sr_s, %tot_dt
  %pt_0 = fdiv float %st_s, %tot_dt
  %pr_v = select i1 %t_ok, float %pr_0, float 0.0
  %pt_v = select i1 %t_ok, float %pt_0, float 0.0
  %de0 = insertelement <4 x float> undef, float %pr_v, i32 0
  %de1 = insertelement <4 x float> %de0, float %pt_v, i32 1
  %de2 = insertelement <4 x float> %de1, float %tot_dt, i32 2
  %de3 = insertelement <4 x float> %de2, float %dt_sc, i32 3
  store <4 x float> %de3, ptr %bep, align 4
  %fl_dt2 = or i32 %fl_dt1, 8
  br label %bk_dt_fin
bk_dt_fin:
  %fl_dt_base = phi i32 [ %fl_dt0, %bk_dt_chk_t ], [ %fl_dt1, %bk_dt_t ], [ %fl_dt2, %bk_dt_pr ]
  ; Set bit 2 (4) iff scale > 1.0 so baked poly4_eval only clamps to <= 1.0 when needed
  %dt_gt1 = fcmp ogt float %dt_sc, 1.0
  %fl_dt_cl = select i1 %dt_gt1, i32 4, i32 0
  %fl_dt = or i32 %fl_dt_base, %fl_dt_cl
  %bf_dt = or i32 %disp_bits, %fl_dt
  store i32 %bf_dt, ptr %bfp, align 4
  ret void

bk_cdiff:
  %cd_t2p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %cd_tex_rv = load i32, ptr %cd_t2p, align 4
  %c_cd_ru = call i1 @mat_const_tex_float(ptr %textures, i32 %n_tex, i32 %tex_t, float %ru, ptr %ru_a)
  %c_cd_rv = call i1 @mat_const_tex_float(ptr %textures, i32 %n_tex, i32 %cd_tex_rv, float %rv, ptr %rv_a)
  %c_cd_tr = and i1 %c_cd_ru, %c_cd_rv
  br i1 %c_cd_tr, label %bk_cd_tr, label %bk_cd_alb
bk_cd_tr:
  %cd_ruc = load float, ptr %ru_a, align 4
  %cd_rvc = load float, ptr %rv_a, align 4
  %tr_cd = call %struct.TrowbridgeReitz @make_tr_aniso(float %cd_ruc, float %cd_rvc, i32 %remap)
  %cdax = extractvalue %struct.TrowbridgeReitz %tr_cd, 0
  %cday = extractvalue %struct.TrowbridgeReitz %tr_cd, 1
  %cde0 = insertelement <4 x float> zeroinitializer, float %cdax, i32 0
  %cde1 = insertelement <4 x float> %cde0, float %cday, i32 1
  store <4 x float> %cde1, ptr %bep, align 4
  br label %bk_cd_alb
bk_cd_alb:
  %fl_cd_tr = phi i32 [ 0, %bk_cdiff ], [ 8, %bk_cd_tr ]
  %p_cda = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %rgb_a0)
  store <4 x float> %p_cda, ptr %b2p, align 4
  %fl_cd_base = or i32 %fl_cd_tr, 4
  %c_cd = call i1 @mat_const_tex_rgb(ptr %textures, i32 %n_tex, i32 %tex_r, %struct.Vec3f %rgb_r0, ptr %rgb_a)
  br i1 %c_cd, label %bk_cd_r, label %bk_cd_no
bk_cd_r:
  %cr_cd = load %struct.Vec3f, ptr %rgb_a, align 4
  %p_cdr = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %cr_cd)
  store <4 x float> %p_cdr, ptr %b0p, align 4
  %fl_cd_r = or i32 %fl_cd_base, 1
  %bf_cdr = or i32 %disp_bits, %fl_cd_r
  store i32 %bf_cdr, ptr %bfp, align 4
  ret void
bk_cd_no:
  %bf_cdn = or i32 %disp_bits, %fl_cd_base
  store i32 %bf_cdn, ptr %bfp, align 4
  ret void

bk_ccond:
  %cc_sp_m = and i32 %remap, 65280
  %cc_has_sp = icmp ne i32 %cc_sp_m, 0
  %cc_has_tr = icmp sge i32 %tex_r, 0
  %cc_need_dyn = or i1 %cc_has_sp, %cc_has_tr
  %p_cca = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %rgb_a0)
  %tr_cct = call %struct.TrowbridgeReitz @make_tr(float %ru, i32 %remap)
  %tr_ccb = call %struct.TrowbridgeReitz @make_tr(float %rv, i32 %remap)
  %tax = extractvalue %struct.TrowbridgeReitz %tr_cct, 0
  %tay = extractvalue %struct.TrowbridgeReitz %tr_cct, 1
  %bax = extractvalue %struct.TrowbridgeReitz %tr_ccb, 0
  %bay = extractvalue %struct.TrowbridgeReitz %tr_ccb, 1
  %cce0 = insertelement <4 x float> undef, float %tax, i32 0
  %cce1 = insertelement <4 x float> %cce0, float %tay, i32 1
  %cce2 = insertelement <4 x float> %cce1, float %bax, i32 2
  %cce3 = insertelement <4 x float> %cce2, float %bay, i32 3
  store <4 x float> %p_cca, ptr %b2p, align 4
  store <4 x float> %cce3, ptr %bep, align 4
  br i1 %cc_need_dyn, label %bk_ccond_sp, label %bk_ccond_const
bk_ccond_sp:
  %bf_cc_sp = or i32 %disp_bits, 12 ; 4 | 8 (leave b0/b1 unbaked for wavelength-dependent eta)
  store i32 %bf_cc_sp, ptr %bfp, align 4
  ret void
bk_ccond_const:
  %inv_eta = fdiv float 1.0, %eta
  %p_cce0 = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_r0)
  %p_cck0 = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_t0)
  %sce0 = extractelement <4 x float> %p_cce0, i32 3
  %sck0 = extractelement <4 x float> %p_cck0, i32 3
  %sce1 = fmul float %sce0, %inv_eta
  %sck1 = fmul float %sck0, %inv_eta
  %p_cce = insertelement <4 x float> %p_cce0, float %sce1, i32 3
  %p_cck = insertelement <4 x float> %p_cck0, float %sck1, i32 3
  store <4 x float> %p_cce, ptr %b0p, align 4
  store <4 x float> %p_cck, ptr %b1p, align 4
  %bf_cc = or i32 %disp_bits, 15
  store i32 %bf_cc, ptr %bfp, align 4 ; 1 | 2 | 4 | 8
  ret void

bk_hair:
  ; Precompute Hair mp constants (inv_v[0..2], mp_c[0..2], small_mask), sv, inv_norm, e_pi, s0, c0, inv_denom(bn), and sigma_a poly4!
  %eum = extractvalue %struct.Vec3f %rgb_r0, 0
  %phe = extractvalue %struct.Vec3f %rgb_r0, 1
  %alp = extractvalue %struct.Vec3f %rgb_r0, 2
  %bm = call float @pbrt_clampf(float %ru, float 0x3F847AE140000000, float 1.0)
  %bn = call float @pbrt_clampf(float %rv, float 0x3F847AE140000000, float 1.0)
  %bm2 = fmul contract nsz float %bm, %bm
  %bm4 = fmul contract nsz float %bm2, %bm2
  %bm8 = fmul contract nsz float %bm4, %bm4
  %bm16 = fmul contract nsz float %bm8, %bm8
  %bm20 = fmul contract nsz float %bm16, %bm4
  %ht0 = fmul contract nsz float 0x3FE73B6460000000, %bm
  %ht1 = call contract nsz float @llvm.fmuladd.f32(float 0x3FE9FBE760000000, float %bm2, float %ht0)
  %ht2 = call contract nsz float @llvm.fmuladd.f32(float 0x400D9999A0000000, float %bm20, float %ht1)
  %v0_h = fmul contract nsz float %ht2, %ht2
  %v1_h = fmul contract nsz float 0.25, %v0_h
  %v2_h = fmul contract nsz float 4.0, %v0_h
  call void @hair_mp_prep(float %v0_h, ptr %hiv0_a, ptr %hmc0_a, ptr %hsm0_a)
  call void @hair_mp_prep(float %v1_h, ptr %hiv1_a, ptr %hmc1_a, ptr %hsm1_a)
  call void @hair_mp_prep(float %v2_h, ptr %hiv2_a, ptr %hmc2_a, ptr %hsm2_a)
  %inv_v0_h = load float, ptr %hiv0_a, align 4
  %inv_v1_h = load float, ptr %hiv1_a, align 4
  %inv_v2_h = load float, ptr %hiv2_a, align 4
  %mpc0_h = load float, ptr %hmc0_a, align 4
  %mpc1_h = load float, ptr %hmc1_a, align 4
  %mpc2_h = load float, ptr %hmc2_a, align 4
  %sm0_h8 = load i8, ptr %hsm0_a, align 1
  %sm1_h8 = load i8, ptr %hsm1_a, align 1
  %sm2_h8 = load i8, ptr %hsm2_a, align 1
  %sm0_b = icmp ne i8 %sm0_h8, 0
  %sm1_b = icmp ne i8 %sm1_h8, 0
  %sm2_b = icmp ne i8 %sm2_h8, 0
  %sm0_f = select i1 %sm0_b, i32 2, i32 0
  %sm1_f = select i1 %sm1_b, i32 4, i32 0
  %sm2_f = select i1 %sm2_b, i32 8, i32 0
  %sm01_f = or i32 %sm0_f, %sm1_f
  %sm_mask = or i32 %sm01_f, %sm2_f

  %bn2 = fmul contract nsz float %bn, %bn
  %bn4 = fmul contract nsz float %bn2, %bn2
  %bn8 = fmul contract nsz float %bn4, %bn4
  %bn16 = fmul contract nsz float %bn8, %bn8
  %bn20 = fmul contract nsz float %bn16, %bn4
  %bn22 = fmul contract nsz float %bn20, %bn2
  %hs0 = fmul contract nsz float 0x3FD0F5C280000000, %bn
  %hs1 = call contract nsz float @llvm.fmuladd.f32(float 0x3FF31A9FC0000000, float %bn2, float %hs0)
  %hs2 = call contract nsz float @llvm.fmuladd.f32(float 0x40157CEDA0000000, float %bn22, float %hs1)
  %sv_h = fmul contract nsz float 0x3FE40D9320000000, %hs2
  %scl_h = call float @clamp_nan_b(float %sv_h, float 0x3EE4F8B580000000, float 100.0)
  %arg_eh = fdiv contract nsz float 0xC00921FB60000000, %scl_h
  %e_pi_h = call float @lml_expf(float %arg_eh)
  %in_num = fadd contract nsz float 1.0, %e_pi_h
  %in_den = fsub contract nsz float 1.0, %e_pi_h
  %in_ok = fcmp ogt float %in_den, 0x3EB0C6F7A0000000
  %in_r0 = fdiv contract nsz float %in_num, %in_den
  %inv_nh = select i1 %in_ok, float %in_r0, float 1.0
  %arad = fmul contract nsz float %alp, 0x3F91DF46A0000000
  %sa0_h = call float @lml_sinf(float %arad)
  %sa02_h = fmul contract nsz float %sa0_h, %sa0_h
  %om_sa0h = fsub contract nsz float 1.0, %sa02_h
  %ca0_h = call float @lml_safe_sqrtf(float %om_sa0h)

  ; Precompute 1 / denom(bn) for SigmaAFromReflectance
  %hd_p4 = call contract nsz float @llvm.fmuladd.f32(float 0x3FCF5C2900000000, float %bn, float 0x40164BC6A0000000)
  %hd_p3 = call contract nsz float @llvm.fmuladd.f32(float %hd_p4, float %bn, float 0xC02575C280000000)
  %hd_p2 = call contract nsz float @llvm.fmuladd.f32(float %hd_p3, float %bn, float 0x4004418940000000)
  %hd_p1 = call contract nsz float @llvm.fmuladd.f32(float %hd_p2, float %bn, float 0xBFCB851EC0000000)
  %hd_den = call contract nsz float @llvm.fmuladd.f32(float %hd_p1, float %bn, float 0x4017E04180000000)
  %inv_den_bn = fdiv contract nsz float 1.0, %hd_den

  ; Hair color mode in f1 (%tex_r): <=0 concentration (f4.x/y), 1 direct sigma_a RGB (f5), 2 albedo color/reflectance RGB (f5)
  %is_h_sa = icmp eq i32 %tex_r, 1
  br i1 %is_h_sa, label %bk_hair_sa, label %bk_hair_chk2
bk_hair_sa:
  %sa_poly_dir = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_t0)
  br label %bk_hair_store
bk_hair_chk2:
  %is_h_col = icmp eq i32 %tex_r, 2
  br i1 %is_h_col, label %bk_hair_col, label %bk_hair_conc
bk_hair_col:
  %hcr = extractvalue %struct.Vec3f %rgb_t0, 0
  %hcg = extractvalue %struct.Vec3f %rgb_t0, 1
  %hcb = extractvalue %struct.Vec3f %rgb_t0, 2
  %h_eq_rg = fcmp oeq float %hcr, %hcg
  %h_eq_gb = fcmp oeq float %hcg, %hcb
  %h_is_gray = and i1 %h_eq_rg, %h_eq_gb
  br i1 %h_is_gray, label %bk_hair_col_gray, label %bk_hair_col_rgb
bk_hair_col_gray:
  ; Gray reflectance has wavelength-constant albedo -> pre-bake exact constant sigma_a!
  %hcr_c = call float @clamp_nan_b(float %hcr, float 0x3EB0C6F7A0000000, float 1.0)
  %hcr_lg = call float @lml_logf(float %hcr_c)
  %hcr_t = fmul contract nsz float %hcr_lg, %inv_den_bn
  %hcr_sa = fmul contract nsz float %hcr_t, %hcr_t
  %hpg0 = insertelement <4 x float> zeroinitializer, float 0x43BBC16D60000000, i32 2 ; c2 = 2e18 -> sigmoid = 1.0
  %sa_poly_gray = insertelement <4 x float> %hpg0, float %hcr_sa, i32 3
  br label %bk_hair_store
bk_hair_col_rgb:
  %sa_poly_col = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %rgb_t0)
  br label %bk_hair_store
bk_hair_conc:
  %ce_h = call float @llvm.maxnum.f32(float %eum, float 0.0)
  %cp_h = call float @llvm.maxnum.f32(float %phe, float 0.0)
  %sr0_h = fmul contract nsz float %ce_h, 0x3FDAD0E560000000
  %sr_h = call contract nsz float @llvm.fmuladd.f32(float %cp_h, float 0x3FC7EF9DC0000000, float %sr0_h)
  %sg0_h = fmul contract nsz float %ce_h, 0x3FE64DD300000000
  %sg_h = call contract nsz float @llvm.fmuladd.f32(float %cp_h, float 0x3FD99999A0000000, float %sg0_h)
  %sb0_h = fmul contract nsz float %ce_h, 0x3FF5EB8520000000
  %sb_h = call contract nsz float @llvm.fmuladd.f32(float %cp_h, float 0x3FF0CCCCC0000000, float %sb0_h)
  %srgb_h = call %struct.Vec3f @pbrt_vec3_make(float %sr_h, float %sg_h, float %sb_h)
  %sa_poly_conc = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %srgb_h)
  br label %bk_hair_store
bk_hair_store:
  %sa_poly = phi <4 x float> [ %sa_poly_dir, %bk_hair_sa ], [ %sa_poly_gray, %bk_hair_col_gray ], [ %sa_poly_col, %bk_hair_col_rgb ], [ %sa_poly_conc, %bk_hair_conc ]
  %h_is_refl_f3 = phi i32 [ 0, %bk_hair_sa ], [ 0, %bk_hair_col_gray ], [ 1, %bk_hair_col_rgb ], [ 0, %bk_hair_conc ]
  %h_f3p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  store i32 %h_is_refl_f3, ptr %h_f3p, align 4
  %h_flags = or i32 1, %sm_mask
  ; baked_r0 = sa_poly (or albedo poly when f3 != 0)
  ; baked_r1 = [inv_v0, inv_v1, inv_v2, sv_clamped]
  ; baked_r2 = [mp_c0, mp_c1, mp_c2, inv_norm]
  ; baked_extra = [e_pi, s0, c0, inv_denom_bn]
  %hv0 = insertelement <4 x float> undef, float %inv_v0_h, i32 0
  %hv1 = insertelement <4 x float> %hv0, float %inv_v1_h, i32 1
  %hv2 = insertelement <4 x float> %hv1, float %inv_v2_h, i32 2
  %hv3 = insertelement <4 x float> %hv2, float %scl_h, i32 3
  %hr0 = insertelement <4 x float> undef, float %mpc0_h, i32 0
  %hr1 = insertelement <4 x float> %hr0, float %mpc1_h, i32 1
  %hr2 = insertelement <4 x float> %hr1, float %mpc2_h, i32 2
  %hr3 = insertelement <4 x float> %hr2, float %inv_nh, i32 3
  %he0 = insertelement <4 x float> undef, float %e_pi_h, i32 0
  %he1 = insertelement <4 x float> %he0, float %sa0_h, i32 1
  %he2 = insertelement <4 x float> %he1, float %ca0_h, i32 2
  %he3 = insertelement <4 x float> %he2, float %inv_den_bn, i32 3
  store <4 x float> %sa_poly, ptr %b0p, align 4
  store <4 x float> %hv3, ptr %b1p, align 4
  store <4 x float> %hr3, ptr %b2p, align 4
  store <4 x float> %he3, ptr %bep, align 4
  %bf_h = or i32 %disp_bits, %h_flags
  store i32 %bf_h, ptr %bfp, align 4
  ret void

bk_sss:
  ; Bake Subsurface (kind=10): pre-warm 100x64 TabulatedBSSRDF table, bake TR alpha + Fresnel moments
  ; into bep[0..3] (bit 8), and sigma_a/sigma_s (f3==0) or reflectance/mfp (f3==1) into b0 (bit 1) / b1 (bit 2).
  %s_gp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 11
  %s_g = load float, ptr %s_gp, align 4
  %s_tbl = call ptr @pbrt_bssrdf_table_get_or_create(float %s_g, float %eta)
  %tr_s = call %struct.TrowbridgeReitz @make_tr_aniso(float %ru, float %rv, i32 %remap)
  %sax = extractvalue %struct.TrowbridgeReitz %tr_s, 0
  %say = extractvalue %struct.TrowbridgeReitz %tr_s, 1
  %s_etam = call float @clamp_nan_b(float %eta, float 1.0, float 2.5)
  %s_fm1 = call float @pbrt_fresnel_moment1(float %s_etam)
  %s_fm2 = call float @pbrt_fresnel_moment2(float %s_etam)
  %se0 = insertelement <4 x float> undef, float %sax, i32 0
  %se1 = insertelement <4 x float> %se0, float %say, i32 1
  %se2 = insertelement <4 x float> %se1, float %s_fm1, i32 2
  %se3 = insertelement <4 x float> %se2, float %s_fm2, i32 3
  store <4 x float> %se3, ptr %bep, align 4

  %s_f3p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %s_mode = load i32, ptr %s_f3p, align 4
  %s_is_rmfp = icmp eq i32 %s_mode, 1
  br i1 %s_is_rmfp, label %bk_sss_rmfp, label %bk_sss_sigma
bk_sss_sigma:
  %p_ssa = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_r0)
  %p_sss = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_t0)
  store <4 x float> %p_ssa, ptr %b0p, align 4
  store <4 x float> %p_sss, ptr %b1p, align 4
  %bf_s0 = or i32 %disp_bits, 11 ; 1 | 2 | 8
  store i32 %bf_s0, ptr %bfp, align 4
  ret void
bk_sss_rmfp:
  %p_smfp = call <4 x float> @pbrt_rgb_unbounded_bake(%struct.Vec3f %rgb_t0)
  store <4 x float> %p_smfp, ptr %b1p, align 4
  %c_sr = call i1 @mat_const_tex_rgb(ptr %textures, i32 %n_tex, i32 %tex_r, %struct.Vec3f %rgb_r0, ptr %rgb_a)
  br i1 %c_sr, label %bk_sss_refl_c, label %bk_sss_refl_d
bk_sss_refl_c:
  %cr_sr = load %struct.Vec3f, ptr %rgb_a, align 4
  %p_sr = call <4 x float> @pbrt_rgb_albedo_bake(%struct.Vec3f %cr_sr)
  store <4 x float> %p_sr, ptr %b0p, align 4
  %bf_s1 = or i32 %disp_bits, 11 ; 1 | 2 | 8
  store i32 %bf_s1, ptr %bfp, align 4
  ret void
bk_sss_refl_d:
  %bf_s2 = or i32 %disp_bits, 10 ; 2 | 8
  store i32 %bf_s2, ptr %bfp, align 4
  ret void

done:
  ret void
}

; ============================================================================
; Texture Evaluation (Constant & ImageMap MIPMap)
; ============================================================================

define internal %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %tex_id, %struct.Vec3f %fallback, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns) nounwind {
entry:
  %no_tex0 = icmp slt i32 %tex_id, 0
  %no_tex1 = icmp eq ptr %textures, null
  %no_tex = or i1 %no_tex0, %no_tex1
  br i1 %no_tex, label %ret_fb, label %load_tex
ret_fb:
  ret %struct.Vec3f %fallback
load_tex:
  %t64 = sext i32 %tex_id to i64
  %tp = getelementptr %struct.PbrtTexture, ptr %textures, i64 %t64
  %kp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  %is_img = icmp eq i32 %kind, 1
  %is_proc = icmp sge i32 %kind, 2
  br i1 %is_proc, label %do_proc, label %chk_img
do_proc:
  %pr_r = call %struct.Vec3f @pbrt_proc_tex_eval_rgb_diff(ptr %textures, i32 %tex_id, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f %uv, <4 x float> %uv_diffs, i32 %face_idx)
  ret %struct.Vec3f %pr_r
chk_img:
  br i1 %is_img, label %do_img, label %do_const
do_const:
  %cp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 2
  %cv = load %struct.Vec3f, ptr %cp, align 4
  ret %struct.Vec3f %cv
do_img:
  %usp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 3
  %vsp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 4
  %udp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 5
  %vdp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 6
  %mmp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 7
  %mm = load ptr, ptr %mmp, align 8
  %no_mm = icmp eq ptr %mm, null
  br i1 %no_mm, label %ret_fb, label %do_img_lu
do_img_lu:
  %us = load float, ptr %usp, align 4
  %vs = load float, ptr %vsp, align 4
  %ud = load float, ptr %udp, align 4
  %vd = load float, ptr %vdp, align 4
  %u0 = extractvalue %struct.Vec2f %uv, 0
  %v0 = extractvalue %struct.Vec2f %uv, 1
  %s = call float @llvm.fmuladd.f32(float %us, float %u0, float %ud)
  %t_raw = call float @llvm.fmuladd.f32(float %vs, float %v0, float %vd)
  ; Flip V for pbrt-v4 ImageTexture (t = 1 - t_raw)
  %t = fsub float 1.0, %t_raw
  %dudx = extractelement <4 x float> %uv_diffs, i32 0
  %dvdx = extractelement <4 x float> %uv_diffs, i32 1
  %dudy = extractelement <4 x float> %uv_diffs, i32 2
  %dvdy = extractelement <4 x float> %uv_diffs, i32 3
  %dsdx = fmul float %us, %dudx
  %dtdx0 = fmul float %vs, %dvdx
  %dtdx = fneg float %dtdx0
  %dsdy = fmul float %us, %dudy
  %dtdy0 = fmul float %vs, %dvdy
  %dtdy = fneg float %dtdy0
  %c = call %struct.Vec3f @pbrt_mipmap_lookup_rgb(ptr %mm, float %s, float %t, float %dsdx, float %dtdx, float %dsdy, float %dtdy)
  ret %struct.Vec3f %c
}

define dso_local %struct.Vec3f @pbrt_eval_texture_rgb_full(ptr %textures, i32 %tex_id, %struct.Vec3f %fallback, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns) nounwind {
entry:
  %r = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %tex_id, %struct.Vec3f %fallback, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %ns)
  ret %struct.Vec3f %r
}

define dso_local %struct.Vec3f @pbrt_eval_texture_rgb(ptr %textures, i32 %tex_id, %struct.Vec3f %fallback, %struct.Vec2f %uv) nounwind {
entry:
  %u_p = extractvalue %struct.Vec2f %uv, 0
  %v_p = extractvalue %struct.Vec2f %uv, 1
  %p_def = call %struct.Vec3f @pbrt_vec3_make(float %u_p, float %v_p, float 0.0)
  %n_def = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %r = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %tex_id, %struct.Vec3f %fallback, %struct.Vec3f %p_def, i32 -1, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %n_def)
  ret %struct.Vec3f %r
}

define internal float @eval_texture_float_full(ptr %textures, i32 %tex_id, float %fallback, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns) nounwind {
entry:
  %no_tex0 = icmp slt i32 %tex_id, 0
  %no_tex1 = icmp eq ptr %textures, null
  %no_tex = or i1 %no_tex0, %no_tex1
  br i1 %no_tex, label %ret_fb, label %load_tex
ret_fb:
  ret float %fallback
load_tex:
  %t64 = sext i32 %tex_id to i64
  %tp = getelementptr %struct.PbrtTexture, ptr %textures, i64 %t64
  %kp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  %is_img = icmp eq i32 %kind, 1
  %is_proc = icmp sge i32 %kind, 2
  br i1 %is_proc, label %do_proc, label %chk_img
do_proc:
  %pr_r = call float @pbrt_proc_tex_eval_float_diff(ptr %textures, i32 %tex_id, %struct.Vec3f %p, %struct.Vec3f %ns, %struct.Vec2f %uv, <4 x float> %uv_diffs, i32 %face_idx)
  ret float %pr_r
chk_img:
  br i1 %is_img, label %do_img, label %do_const
do_const:
  %cp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 2
  %cv = load %struct.Vec3f, ptr %cp, align 4
  %cr = extractvalue %struct.Vec3f %cv, 0
  %cg = extractvalue %struct.Vec3f %cv, 1
  %cb = extractvalue %struct.Vec3f %cv, 2
  %cs0 = fadd float %cr, %cg
  %cs1 = fadd float %cs0, %cb
  %cavg = fdiv float %cs1, 3.0
  ret float %cavg
do_img:
  %usp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 3
  %vsp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 4
  %udp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 5
  %vdp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 6
  %mmp = getelementptr %struct.PbrtTexture, ptr %tp, i64 0, i32 7
  %mm = load ptr, ptr %mmp, align 8
  %no_mm = icmp eq ptr %mm, null
  br i1 %no_mm, label %ret_fb, label %do_img_lu
do_img_lu:
  %us = load float, ptr %usp, align 4
  %vs = load float, ptr %vsp, align 4
  %ud = load float, ptr %udp, align 4
  %vd = load float, ptr %vdp, align 4
  %u0 = extractvalue %struct.Vec2f %uv, 0
  %v0 = extractvalue %struct.Vec2f %uv, 1
  %s = call float @llvm.fmuladd.f32(float %us, float %u0, float %ud)
  %t_raw = call float @llvm.fmuladd.f32(float %vs, float %v0, float %vd)
  ; Flip V for pbrt-v4 ImageTexture (t = 1 - t_raw)
  %t = fsub float 1.0, %t_raw
  %dudx = extractelement <4 x float> %uv_diffs, i32 0
  %dvdx = extractelement <4 x float> %uv_diffs, i32 1
  %dudy = extractelement <4 x float> %uv_diffs, i32 2
  %dvdy = extractelement <4 x float> %uv_diffs, i32 3
  %dsdx = fmul float %us, %dudx
  %dtdx0 = fmul float %vs, %dvdx
  %dtdx = fneg float %dtdx0
  %dsdy = fmul float %us, %dudy
  %dtdy0 = fmul float %vs, %dvdy
  %dtdy = fneg float %dtdy0
  %v = call float @pbrt_mipmap_lookup_float(ptr %mm, float %s, float %t, float %dsdx, float %dtdx, float %dsdy, float %dtdy)
  ret float %v
}

define dso_local float @pbrt_eval_texture_float_full(ptr %textures, i32 %tex_id, float %fallback, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns) nounwind {
entry:
  %r = call float @eval_texture_float_full(ptr %textures, i32 %tex_id, float %fallback, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %ns)
  ret float %r
}

; Exact pbrt-v4 NormalMap + BumpMap (materials.h:86-138 + SetShadingGeometry orientationIsAuthoritative=false)
; f17 bit-packing: bits 0..3 = bake flags, bits 4..17 = disp_tid+1, bits 18..31 = nmap_tid+1
define dso_local void @pbrt_apply_bump_map(ptr %mats, i32 %n_mats, ptr %textures, ptr %si) nounwind {
entry:
  call void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, <4 x float> zeroinitializer)
  ret void
}

define dso_local void @pbrt_apply_bump_map_diff(ptr %mats, i32 %n_mats, ptr %textures, ptr %si, <4 x float> %uv_diffs) nounwind {
entry:
  %cs_ss_a = alloca %struct.Vec3f, align 4
  %cs_ts_a = alloca %struct.Vec3f, align 4
  %bad0 = icmp eq ptr %mats, null
  %bad1 = icmp eq ptr %textures, null
  %bad2 = icmp eq ptr %si, null
  %bad3 = icmp sle i32 %n_mats, 0
  %b01 = or i1 %bad0, %bad1
  %b23 = or i1 %bad2, %bad3
  %bad = or i1 %b01, %b23
  br i1 %bad, label %done, label %chk_mid
chk_mid:
  %f9 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %mat_id = load i32, ptr %f9, align 4
  %m_lo = icmp slt i32 %mat_id, 0
  %m_hi = icmp sge i32 %mat_id, %n_mats
  %m_bad = or i1 %m_lo, %m_hi
  br i1 %m_bad, label %done, label %chk_maps
chk_maps:
  %m64 = sext i32 %mat_id to i64
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64
  %bfp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %f17 = load i32, ptr %bfp, align 4
  %disp_sh = lshr i32 %f17, 4
  %disp_p1 = and i32 %disp_sh, 16383
  %disp_id = sub i32 %disp_p1, 1
  %nmap_sh = lshr i32 %f17, 18
  %nmap_p1 = and i32 %nmap_sh, 16383
  %nmap_id = sub i32 %nmap_p1, 1
  %has_disp = icmp sge i32 %disp_id, 0
  %has_nmap = icmp sge i32 %nmap_id, 0
  %has_any = or i1 %has_disp, %has_nmap
  br i1 %has_any, label %load_si, label %done
load_si:
  %f0 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 0
  %f3 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %f4 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %f5 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %f6 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 6
  %f7 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %f11 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 11
  %f12 = getelementptr %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %p = load %struct.Vec3f, ptr %f0, align 4
  %n = load %struct.Vec3f, ptr %f3, align 4
  %ns0 = load %struct.Vec3f, ptr %f4, align 4
  %dpdu0 = load %struct.Vec3f, ptr %f5, align 4
  %dpdv0 = load %struct.Vec3f, ptr %f6, align 4
  %uv = load %struct.Vec2f, ptr %f7, align 4
  %si_mid = load i32, ptr %f11, align 4
  %face_idx = load i32, ptr %f12, align 4

  %ns_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns0)
  %ns_ok0 = fcmp ogt float %ns_l2, 0x3BC79CA100000000 ; 1e-20
  %ns_ok1 = fcmp olt float %ns_l2, 0x7FF0000000000000
  %ns_ok = and i1 %ns_ok0, %ns_ok1
  br i1 %ns_ok, label %norm_ns, label %done
norm_ns:
  %ns_init = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ns0)
  br i1 %has_nmap, label %do_nmap, label %chk_bump

; --- NormalMap (v4/src/pbrt/materials.h:86-105 + SetShadingGeometry; always level-0 Bilerp) ---
do_nmap:
  %nm_fb = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 1.0)
  %nm_rgb = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %nmap_id, %struct.Vec3f %nm_fb, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %ns_init)
  %nm_r = extractvalue %struct.Vec3f %nm_rgb, 0
  %nm_g = extractvalue %struct.Vec3f %nm_rgb, 1
  %nm_b = extractvalue %struct.Vec3f %nm_rgb, 2
  %tx = call float @llvm.fmuladd.f32(float 2.0, float %nm_r, float -1.0)
  %ty = call float @llvm.fmuladd.f32(float 2.0, float %nm_g, float -1.0)
  %tz = call float @llvm.fmuladd.f32(float 2.0, float %nm_b, float -1.0)
  %tl2_0 = fmul float %tx, %tx
  %tl2_1 = call float @llvm.fmuladd.f32(float %ty, float %ty, float %tl2_0)
  %tl2 = call float @llvm.fmuladd.f32(float %tz, float %tz, float %tl2_1)
  %tl_gt = fcmp ogt float %tl2, 0x3D71979980000000 ; 1e-12
  %tl_fin = fcmp olt float %tl2, 0x7FF0000000000000
  %tl_ok = and i1 %tl_gt, %tl_fin
  br i1 %tl_ok, label %nmap_xform, label %chk_bump
nmap_xform:
  %tlen = call float @llvm.sqrt.f32(float %tl2)
  %inv_tl = fdiv float 1.0, %tlen
  %txn = fmul float %tx, %inv_tl
  %tyn = fmul float %ty, %inv_tl
  %tzn = fmul float %tz, %inv_tl
  %ns_loc = call %struct.Vec3f @pbrt_vec3_make(float %txn, float %tyn, float %tzn)
  %nm_fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu0, %struct.Vec3f %ns_init)
  %ns_w0 = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %nm_fr, %struct.Vec3f %ns_loc)
  %nw_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns_w0)
  %nw_gt = fcmp ogt float %nw_l2, 0x3BC79CA100000000
  %nw_fin = fcmp olt float %nw_l2, 0x7FF0000000000000
  %nw_ok = and i1 %nw_gt, %nw_fin
  br i1 %nw_ok, label %nmap_store, label %chk_bump
nmap_store:
  ; frame_from_xz guarantees orthonormal nm_fr and ns_loc is unit -> ns_w0 is already unit length
  %nm_nl2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %nm_hasn = fcmp ogt float %nm_nl2, 0.0
  %nm_ffref = select i1 %nm_hasn, %struct.Vec3f %n, %struct.Vec3f %ns_init
  %ns_w = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %ns_w0, %struct.Vec3f %nm_ffref)
  ; Re-orthogonalize dpdu (Gram-Schmidt) & dpdv = cross(ns_w, dpdu_unit) * vlen (already unit!)
  %ulen2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dpdu0)
  %vlen2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dpdv0)
  %u_dot_w = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu0, %struct.Vec3f %ns_w)
  %u_proj_w = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ns_w, float %u_dot_w)
  %dpdu_gs = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %dpdu0, %struct.Vec3f %u_proj_w)
  %gs_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dpdu_gs)
  %u_ok0 = fcmp ogt float %ulen2, 0x3D71979980000000
  %u_ok1 = fcmp ogt float %gs_l2, 0x3D71979980000000
  %u_ok = and i1 %u_ok0, %u_ok1
  br i1 %u_ok, label %nmap_reorth, label %nmap_commit
nmap_reorth:
  %gs_len = call float @llvm.sqrt.f32(float %gs_l2)
  %inv_gs = fdiv float 1.0, %gs_len
  %dpdu_unit = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdu_gs, float %inv_gs)
  %ulen = call float @llvm.sqrt.f32(float %ulen2)
  %dpdu_nm = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdu_unit, float %ulen)
  %v_ok = fcmp ogt float %vlen2, 0x3D71979980000000
  br i1 %v_ok, label %nmap_reorth_v, label %nmap_commit
nmap_reorth_v:
  %vlen = call float @llvm.sqrt.f32(float %vlen2)
  %dpdv_unit = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ns_w, %struct.Vec3f %dpdu_unit)
  %dpdv_nm = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdv_unit, float %vlen)
  br label %nmap_commit
nmap_commit:
  %dpdu_after_nm = phi %struct.Vec3f [ %dpdu0, %nmap_store ], [ %dpdu_nm, %nmap_reorth ], [ %dpdu_nm, %nmap_reorth_v ]
  %dpdv_after_nm = phi %struct.Vec3f [ %dpdv0, %nmap_store ], [ %dpdv0, %nmap_reorth ], [ %dpdv_nm, %nmap_reorth_v ]
  store %struct.Vec3f %ns_w, ptr %f4, align 4
  store %struct.Vec3f %dpdu_after_nm, ptr %f5, align 4
  store %struct.Vec3f %dpdv_after_nm, ptr %f6, align 4
  br label %chk_bump

chk_bump:
  %ns = phi %struct.Vec3f [ %ns_init, %norm_ns ], [ %ns_init, %do_nmap ], [ %ns_init, %nmap_xform ], [ %ns_w, %nmap_commit ]
  %dpdu_cur = phi %struct.Vec3f [ %dpdu0, %norm_ns ], [ %dpdu0, %do_nmap ], [ %dpdu0, %nmap_xform ], [ %dpdu_after_nm, %nmap_commit ]
  %dpdv_cur = phi %struct.Vec3f [ %dpdv0, %norm_ns ], [ %dpdv0, %do_nmap ], [ %dpdv0, %nmap_xform ], [ %dpdv_after_nm, %nmap_commit ]
  br i1 %has_disp, label %eval_bump, label %done

eval_bump:
  ; Match pbrt-v4 Triangle::InteractionFromIntersection SetShadingGeometry when mesh has vertex normals N:
  ; ts = Cross(ns, dpdu); if (|ts|^2 > 0) ss = Cross(ts, ns) else CoordinateSystem(ns, &ss, &ts)
  %tri_has_n = icmp sge i32 %si_mid, 1073741824
  br i1 %tri_has_n, label %bump_tri_sn, label %bump_proj
bump_tri_sn:
  %ts_sn = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ns, %struct.Vec3f %dpdu_cur)
  %ts_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ts_sn)
  %ts_ok = fcmp ogt float %ts_l2, 0.0
  br i1 %ts_ok, label %bump_tri_ss, label %bump_tri_cs
bump_tri_ss:
  %ss_sn = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ts_sn, %struct.Vec3f %ns)
  br label %bump_tang_done
bump_tri_cs:
  call void @pbrt_coordinate_system(%struct.Vec3f %ns, ptr %cs_ss_a, ptr %cs_ts_a)
  %ss_cs = load %struct.Vec3f, ptr %cs_ss_a, align 4
  %ts_cs = load %struct.Vec3f, ptr %cs_ts_a, align 4
  br label %bump_tang_done
bump_proj:
  ; Project dpdu/dpdv onto shading tangent plane orthogonal to ns for non-vertex-normal shapes
  %du_dot = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu_cur, %struct.Vec3f %ns)
  %dv_dot = call float @pbrt_vec3_dot(%struct.Vec3f %dpdv_cur, %struct.Vec3f %ns)
  %du_proj = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ns, float %du_dot)
  %dv_proj = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ns, float %dv_dot)
  %dpdu_p = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %dpdu_cur, %struct.Vec3f %du_proj)
  %dpdv_p = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %dpdv_cur, %struct.Vec3f %dv_proj)
  %cr_p = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdu_p, %struct.Vec3f %dpdv_p)
  %cr_p2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %cr_p)
  %use_p = fcmp ogt float %cr_p2, 0x3BC79CA100000000
  %dpdu_pr = select i1 %use_p, %struct.Vec3f %dpdu_p, %struct.Vec3f %dpdu_cur
  %dpdv_pr = select i1 %use_p, %struct.Vec3f %dpdv_p, %struct.Vec3f %dpdv_cur
  br label %bump_tang_done
bump_tang_done:
  %dpdu = phi %struct.Vec3f [ %ss_sn, %bump_tri_ss ], [ %ss_cs, %bump_tri_cs ], [ %dpdu_pr, %bump_proj ]
  %dpdv = phi %struct.Vec3f [ %ts_sn, %bump_tri_ss ], [ %ts_cs, %bump_tri_cs ], [ %dpdv_pr, %bump_proj ]

  %d0 = call float @eval_texture_float_full(ptr %textures, i32 %disp_id, float 0.0, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)

  %u0 = extractvalue %struct.Vec2f %uv, 0
  %v0 = extractvalue %struct.Vec2f %uv, 1
  %bm_dudx = extractelement <4 x float> %uv_diffs, i32 0
  %bm_dvdx = extractelement <4 x float> %uv_diffs, i32 1
  %bm_dudy = extractelement <4 x float> %uv_diffs, i32 2
  %bm_dvdy = extractelement <4 x float> %uv_diffs, i32 3
  %adudx = call float @llvm.fabs.f32(float %bm_dudx)
  %adudy = call float @llvm.fabs.f32(float %bm_dudy)
  %du_sum = fadd float %adudx, %adudy
  %du_raw = fmul float 0.5, %du_sum
  %du_pos = fcmp ogt float %du_raw, 0.0
  %du_fin = fcmp olt float %du_raw, 0x7FF0000000000000
  %du_ok = and i1 %du_pos, %du_fin
  %du = select i1 %du_ok, float %du_raw, float 0x3F40624DE0000000 ; 0.0005
  %advdx = call float @llvm.fabs.f32(float %bm_dvdx)
  %advdy = call float @llvm.fabs.f32(float %bm_dvdy)
  %dv_sum = fadd float %advdx, %advdy
  %dv_raw = fmul float 0.5, %dv_sum
  %dv_pos = fcmp ogt float %dv_raw, 0.0
  %dv_fin = fcmp olt float %dv_raw, 0x7FF0000000000000
  %dv_ok = and i1 %dv_pos, %dv_fin
  %dv = select i1 %dv_ok, float %dv_raw, float 0x3F40624DE0000000 ; 0.0005

  %u_sh = fadd float %u0, %du
  %uvu0 = insertvalue %struct.Vec2f undef, float %u_sh, 0
  %uvu = insertvalue %struct.Vec2f %uvu0, float %v0, 1
  %du_dp = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdu, float %du)
  %pu = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %du_dp)
  %du_v = call float @eval_texture_float_full(ptr %textures, i32 %disp_id, float 0.0, %struct.Vec3f %pu, i32 %face_idx, %struct.Vec2f %uvu, <4 x float> %uv_diffs, %struct.Vec3f %ns)

  %v_sh = fadd float %v0, %dv
  %uvv0 = insertvalue %struct.Vec2f undef, float %u0, 0
  %uvv = insertvalue %struct.Vec2f %uvv0, float %v_sh, 1
  %dv_dp = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdv, float %dv)
  %pv = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %dv_dp)
  %dv_v = call float @eval_texture_float_full(ptr %textures, i32 %disp_id, float 0.0, %struct.Vec3f %pv, i32 %face_idx, %struct.Vec2f %uvv, <4 x float> %uv_diffs, %struct.Vec3f %ns)

  %dd_u = fsub float %du_v, %d0
  %dd_v = fsub float %dv_v, %d0
  %gu = fdiv float %dd_u, %du
  %gv = fdiv float %dd_v, %dv
  %ns_u = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ns, float %gu)
  %ns_v = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ns, float %gv)
  %dpdus = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %dpdu, %struct.Vec3f %ns_u)
  %dpdvs = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %dpdv, %struct.Vec3f %ns_v)

  %ns_raw = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %dpdus, %struct.Vec3f %dpdvs)
  %l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %ns_raw)
  %gt_eps = fcmp ogt float %l2, 0x3BC79CA100000000 ; 1e-20
  %is_fin = fcmp olt float %l2, 0x7FF0000000000000 ; < +inf
  %ok_n = and i1 %gt_eps, %is_fin
  br i1 %ok_n, label %store_bump, label %done
store_bump:
  %ns_unit = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ns_raw)
  %n_l2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %n)
  %has_n = fcmp ogt float %n_l2, 0.0
  %ff_ref = select i1 %has_n, %struct.Vec3f %n, %struct.Vec3f %ns
  %ns_new = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %ns_unit, %struct.Vec3f %ff_ref)
  store %struct.Vec3f %ns_new, ptr %f4, align 4
  store %struct.Vec3f %dpdus, ptr %f5, align 4
  store %struct.Vec3f %dpdvs, ptr %f6, align 4
  ret void
done:
  ret void
}

; ============================================================================
; Local-Space Microfacet Helpers (Conductor & Dielectric)
; ============================================================================

define internal <4 x float> @spec_splat(float %x) nounwind memory(none) alwaysinline {
entry:
  %v0 = insertelement <4 x float> undef, float %x, i32 0
  %v = shufflevector <4 x float> %v0, <4 x float> undef, <4 x i32> zeroinitializer
  ret <4 x float> %v
}

define internal float @spec_max(<4 x float> %s) nounwind memory(none) alwaysinline {
entry:
  %s0 = extractelement <4 x float> %s, i32 0
  %s1 = extractelement <4 x float> %s, i32 1
  %s2 = extractelement <4 x float> %s, i32 2
  %s3 = extractelement <4 x float> %s, i32 3
  %g01 = fcmp ogt float %s1, %s0
  %m01 = select i1 %g01, float %s1, float %s0
  %g23 = fcmp ogt float %s3, %s2
  %m23 = select i1 %g23, float %s3, float %s2
  %g = fcmp ogt float %m23, %m01
  %m = select i1 %g, float %m23, float %m01
  ret float %m
}

define internal <4 x float> @fresnel_complex_spec4(float %cos_i, <4 x float> %eta, <4 x float> %k) nounwind memory(none) alwaysinline {
entry:
  %r = call <4 x float> @pbrt_fresnel_complex4(float %cos_i, <4 x float> %eta, <4 x float> %k)
  ret <4 x float> %r
}

define internal i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr) nounwind memory(none) alwaysinline {
entry:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %gt = fcmp ogt float %ax, %ay
  %am = select i1 %gt, float %ax, float %ay
  %sm = fcmp ult float %am, 0x3F50624DE0000000 ; 1e-3 (unordered -> NaN treated smooth)
  ret i1 %sm
}

define internal %struct.TrowbridgeReitz @make_tr_aniso(float %ru_in, float %rv_in, i32 %remap) nounwind memory(none) {
entry:
  %rm_bit = and i32 %remap, 1
  %do_r = icmp ne i32 %rm_bit, 0
  %rau = call float @pbrt_tr_roughness_to_alpha(float %ru_in)
  %rav = call float @pbrt_tr_roughness_to_alpha(float %rv_in)
  %au0 = select i1 %do_r, float %rau, float %ru_in
  %av0 = select i1 %do_r, float %rav, float %rv_in
  %au1 = call float @clamp_nan_b(float %au0, float 0.0, float 1.0)
  %av1 = call float @clamp_nan_b(float %av0, float 0.0, float 1.0)
  %gt = fcmp ogt float %au1, %av1
  %am = select i1 %gt, float %au1, float %av1
  %rough = fcmp oge float %am, 0x3F50624DE0000000 ; >= 1e-3
  %au_c = call float @clamp_nan_b(float %au1, float 0x3F1A36E2E0000000, float 1.0) ; >= 1e-4 when rough
  %av_c = call float @clamp_nan_b(float %av1, float 0x3F1A36E2E0000000, float 1.0)
  %au = select i1 %rough, float %au_c, float %au1
  %av = select i1 %rough, float %av_c, float %av1
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %au, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %av, 1
  ret %struct.TrowbridgeReitz %t1
}

define internal %struct.TrowbridgeReitz @make_tr(float %r_in, i32 %remap) nounwind memory(none) alwaysinline {
entry:
  %r = call %struct.TrowbridgeReitz @make_tr_aniso(float %r_in, float %r_in, i32 %remap)
  ret %struct.TrowbridgeReitz %r
}

; Conductor f(wo, wi) in local shading space
define internal <4 x float> @conductor_f(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, <4 x float> %eta, <4 x float> %k) nounwind memory(none) {
entry:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %prod_z = fmul contract nsz float %woz, %wiz
  %same_h = fcmp ogt float %prod_z, 0.0
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  br i1 %same_h, label %chk_sm, label %ret0
chk_sm:
  br i1 %smooth, label %ret0, label %eval
ret0:
  ret <4 x float> zeroinitializer
eval:
  %cos_o = call float @llvm.fabs.f32(float %woz)
  %cos_i = call float @llvm.fabs.f32(float %wiz)
  %c4 = fmul contract nsz float 4.0, %cos_o
  %den = fmul contract nsz float %c4, %cos_i
  %den_bad = fcmp ule float %den, 0.0
  %sum_w = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi)
  %sw2 = call float @pbrt_vec3_dot(%struct.Vec3f %sum_w, %struct.Vec3f %sum_w)
  %sw_bad = fcmp ule float %sw2, 0.0
  %bad = or i1 %den_bad, %sw_bad
  br i1 %bad, label %ret0, label %eval_ok
eval_ok:
  %wm0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %sum_w)
  %wmz = extractvalue %struct.Vec3f %wm0, 2
  %neg_wm = fcmp olt float %wmz, 0.0
  %nwm = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm0)
  %wm = select i1 %neg_wm, %struct.Vec3f %nwm, %struct.Vec3f %wm0
  %d = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %g = call float @pbrt_tr_g(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %wo_wm = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %awo_wm = call float @llvm.fabs.f32(float %wo_wm)
  %F = call <4 x float> @fresnel_complex_spec4(float %awo_wm, <4 x float> %eta, <4 x float> %k)
  %dg = fmul contract nsz float %d, %g
  %sc = fdiv contract nsz float %dg, %den
  %vsc = call <4 x float> @spec_splat(float %sc)
  %res = fmul contract nsz <4 x float> %F, %vsc
  ret <4 x float> %res
}

define internal float @conductor_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr) nounwind memory(none) {
entry:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %prod_z = fmul contract nsz float %woz, %wiz
  %same_h = fcmp ogt float %prod_z, 0.0
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  br i1 %same_h, label %chk_sm, label %ret0
chk_sm:
  br i1 %smooth, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %sum_w = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi)
  %sw2 = call float @pbrt_vec3_dot(%struct.Vec3f %sum_w, %struct.Vec3f %sum_w)
  %sw_bad = fcmp ule float %sw2, 0.0
  br i1 %sw_bad, label %ret0, label %eval_ok
eval_ok:
  %wm0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %sum_w)
  %wmz = extractvalue %struct.Vec3f %wm0, 2
  %neg_wm = fcmp olt float %wmz, 0.0
  %nwm = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm0)
  %wm = select i1 %neg_wm, %struct.Vec3f %nwm, %struct.Vec3f %wm0
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %adot = call float @llvm.fabs.f32(float %dot)
  %cos_o = call float @llvm.fabs.f32(float %woz)
  %den_bad0 = fcmp ule float %adot, 0.0
  %den_bad1 = fcmp ule float %cos_o, 0.0
  %den_bad = or i1 %den_bad0, %den_bad1
  br i1 %den_bad, label %ret0, label %eval_fin
eval_fin:
  ; dwm / (4 * |wo.wm|) = D(wm) / ((1 + lambda(wo)) * 4 * |wo.z|)
  %d = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %lo1 = fadd contract nsz float 1.0, %lo
  %c4 = fmul contract nsz float 4.0, %cos_o
  %pden = fmul contract nsz float %lo1, %c4
  %pdf = fdiv contract nsz float %d, %pden
  ret float %pdf
}

; Fused Conductor f + pdf sharing wm, D(wm), lambda(wo), and wo.wm (zero duplicate D/lambda!)
define internal <4 x float> @conductor_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, <4 x float> %eta, <4 x float> %k, ptr %out_pdf) nounwind {
entry:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %prod_z = fmul contract nsz float %woz, %wiz
  %same_h = fcmp ogt float %prod_z, 0.0
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  br i1 %same_h, label %chk_sm, label %ret0
chk_sm:
  br i1 %smooth, label %ret0, label %eval
ret0:
  store float 0.0, ptr %out_pdf, align 4
  ret <4 x float> zeroinitializer
eval:
  %cos_o = call float @llvm.fabs.f32(float %woz)
  %cos_i = call float @llvm.fabs.f32(float %wiz)
  %c4 = fmul contract nsz float 4.0, %cos_o
  %den = fmul contract nsz float %c4, %cos_i
  %den_bad = fcmp ule float %den, 0.0
  %sum_w = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi)
  %sw2 = call float @pbrt_vec3_dot(%struct.Vec3f %sum_w, %struct.Vec3f %sum_w)
  %sw_bad = fcmp ule float %sw2, 0.0
  %bad = or i1 %den_bad, %sw_bad
  br i1 %bad, label %ret0, label %eval_ok
eval_ok:
  %wm0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %sum_w)
  %wmz = extractvalue %struct.Vec3f %wm0, 2
  %neg_wm = fcmp olt float %wmz, 0.0
  %nwm = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm0)
  %wm = select i1 %neg_wm, %struct.Vec3f %nwm, %struct.Vec3f %wm0
  %d = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wi)
  %lo1 = fadd contract nsz float 1.0, %lo
  %loli1 = fadd contract nsz float %lo1, %li
  %wo_wm = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %awo_wm = call float @llvm.fabs.f32(float %wo_wm)
  %F = call <4 x float> @fresnel_complex_spec4(float %awo_wm, <4 x float> %eta, <4 x float> %k)
  %gden = fmul contract nsz float %loli1, %den
  %sc = fdiv contract nsz float %d, %gden
  %vsc = call <4 x float> @spec_splat(float %sc)
  %res = fmul contract nsz <4 x float> %F, %vsc
  ; pdf = D(wm) / ((1 + lambda(wo)) * 4 * |wo.z|)
  %pden_ok = fcmp ogt float %awo_wm, 0.0
  %pden = fmul contract nsz float %lo1, %c4
  %pdf0 = fdiv contract nsz float %d, %pden
  %pdf = select i1 %pden_ok, float %pdf0, float 0.0
  store float %pdf, ptr %out_pdf, align 4
  ret <4 x float> %res
}

define internal %struct.BSDFSample @conductor_sample(%struct.Vec3f %wo, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr, <4 x float> %eta, <4 x float> %k) nounwind {
entry:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  br i1 %smooth, label %do_spec, label %do_rough

do_spec:
  %ac = call float @llvm.fabs.f32(float %woz)
  %ac_bad = fcmp ule float %ac, 0.0
  br i1 %ac_bad, label %fail, label %do_spec_ok
do_spec_ok:
  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %nwx = fneg contract nsz float %wox
  %nwy = fneg contract nsz float %woy
  %wi_s = call %struct.Vec3f @pbrt_vec3_make(float %nwx, float %nwy, float %woz)
  %Fs = call <4 x float> @fresnel_complex_spec4(float %ac, <4 x float> %eta, <4 x float> %k)
  %inv_c = fdiv contract nsz float 1.0, %ac
  %vic = call <4 x float> @spec_splat(float %inv_c)
  %fs = fmul contract nsz <4 x float> %Fs, %vic
  %s0 = insertvalue %struct.BSDFSample undef, <4 x float> %fs, 0
  %s1 = insertvalue %struct.BSDFSample %s0, %struct.Vec3f %wi_s, 1
  %s2 = insertvalue %struct.BSDFSample %s1, float 1.0, 2
  %s3 = insertvalue %struct.BSDFSample %s2, i32 5, 3 ; reflection | specular
  %s4 = insertvalue %struct.BSDFSample %s3, float 1.0, 4
  ret %struct.BSDFSample %s4

do_rough:
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %wi = call %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %pz = fmul contract nsz float %woz, %wiz
  %same = fcmp ogt float %pz, 0.0
  br i1 %same, label %ok_r, label %fail
ok_r:
  ; Reuse already-sampled wm directly (no wo+wi normalize!)
  %cos_o = call float @llvm.fabs.f32(float %woz)
  %cos_i = call float @llvm.fabs.f32(float %wiz)
  %c4 = fmul contract nsz float 4.0, %cos_o
  %den = fmul contract nsz float %c4, %cos_i
  %wo_wm = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %awo_wm = call float @llvm.fabs.f32(float %wo_wm)
  %den_bad = fcmp ule float %den, 0.0
  %dot_bad = fcmp ule float %awo_wm, 0.0
  %bad_r = or i1 %den_bad, %dot_bad
  br i1 %bad_r, label %fail, label %ok_r_eval
ok_r_eval:
  %d = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wi)
  %lo1 = fadd contract nsz float 1.0, %lo
  %loli1 = fadd contract nsz float %lo1, %li
  %F = call <4 x float> @fresnel_complex_spec4(float %awo_wm, <4 x float> %eta, <4 x float> %k)
  %gden = fmul contract nsz float %loli1, %den
  %sc = fdiv contract nsz float %d, %gden
  %vsc = call <4 x float> @spec_splat(float %sc)
  %f = fmul contract nsz <4 x float> %F, %vsc
  %pden = fmul contract nsz float %lo1, %c4
  %pdf = fdiv contract nsz float %d, %pden
  %r0 = insertvalue %struct.BSDFSample undef, <4 x float> %f, 0
  %r1 = insertvalue %struct.BSDFSample %r0, %struct.Vec3f %wi, 1
  %r2 = insertvalue %struct.BSDFSample %r1, float %pdf, 2
  %r3 = insertvalue %struct.BSDFSample %r2, i32 1, 3 ; reflection
  %r4 = insertvalue %struct.BSDFSample %r3, float 1.0, 4
  ret %struct.BSDFSample %r4
fail:
  ret %struct.BSDFSample zeroinitializer
}

; Dielectric f(wo, wi, mode) in local shading space (mode: 0=Radiance, 1=Importance)
define internal <4 x float> @dielectric_f_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta, i32 %mode) nounwind memory(none) {
entry:
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  %eta1 = fcmp oeq float %eta, 1.0
  %eta_bad = fcmp ule float %eta, 0.0
  %is_sp0 = or i1 %smooth, %eta1
  %is_sp = or i1 %is_sp0, %eta_bad
  br i1 %is_sp, label %ret0, label %eval
ret0:
  ret <4 x float> zeroinitializer
eval:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %cos_o = call float @llvm.fabs.f32(float %woz)
  %cos_i = call float @llvm.fabs.f32(float %wiz)
  %z_o = fcmp ule float %cos_o, 0.0
  %z_i = fcmp ule float %cos_i, 0.0
  %any_z = or i1 %z_o, %z_i
  br i1 %any_z, label %ret0, label %chk_side
chk_side:
  %pz = fmul contract nsz float %woz, %wiz
  %is_refl = fcmp ogt float %pz, 0.0
  br i1 %is_refl, label %do_refl, label %do_trans

do_refl:
  %sw = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi)
  %sw2 = call float @pbrt_vec3_dot(%struct.Vec3f %sw, %struct.Vec3f %sw)
  %swz = fcmp ule float %sw2, 0.0
  br i1 %swz, label %ret0, label %do_refl_ok
do_refl_ok:
  %wm0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %sw)
  %wmz = extractvalue %struct.Vec3f %wm0, 2
  %nwm = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm0)
  %neg_wm = fcmp olt float %wmz, 0.0
  %wmf = select i1 %neg_wm, %struct.Vec3f %nwm, %struct.Vec3f %wm0
  %dot_o = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wmf)
  %dot_i = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %wmf)
  %bf_ri = fmul contract nsz float %dot_i, %wiz
  %bf_ro = fmul contract nsz float %dot_o, %woz
  %bad_ri = fcmp ult float %bf_ri, 0.0
  %bad_ro = fcmp ult float %bf_ro, 0.0
  %den0 = fmul contract nsz float 4.0, %cos_o
  %den = fmul contract nsz float %den0, %cos_i
  %den_bad = fcmp ule float %den, 0.0
  %bad_r0 = or i1 %bad_ri, %bad_ro
  %bad_r = or i1 %bad_r0, %den_bad
  br i1 %bad_r, label %ret0, label %eval_r
eval_r:
  %R = call float @pbrt_fresnel_dielectric(float %dot_o, float %eta)
  %D = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wmf)
  %G = call float @pbrt_tr_g(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %num0 = fmul contract nsz float %D, %G
  %num = fmul contract nsz float %num0, %R
  %val = fdiv contract nsz float %num, %den
  %res = call <4 x float> @spec_splat(float %val)
  ret <4 x float> %res

do_trans:
  %wo_pos = fcmp ogt float %woz, 0.0
  %inv_e = fdiv contract nsz float 1.0, %eta
  %ep = select i1 %wo_pos, float %eta, float %inv_e
  %wi_sc = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi, float %ep)
  %wm_t0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi_sc)
  %wmt2 = call float @pbrt_vec3_dot(%struct.Vec3f %wm_t0, %struct.Vec3f %wm_t0)
  %wmtz = fcmp ule float %wmt2, 0.0
  br i1 %wmtz, label %ret0, label %do_trans_ok
do_trans_ok:
  %wm_t1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wm_t0)
  %wtz = extractvalue %struct.Vec3f %wm_t1, 2
  %wt_neg = fcmp olt float %wtz, 0.0
  %nwt = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm_t1)
  %wmt = select i1 %wt_neg, %struct.Vec3f %nwt, %struct.Vec3f %wm_t1
  %dot_o_t = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wmt)
  %dot_i_t = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %wmt)
  %bf_i = fmul contract nsz float %dot_i_t, %wiz
  %bf_o = fmul contract nsz float %dot_o_t, %woz
  %bad_i = fcmp ult float %bf_i, 0.0
  %bad_o = fcmp ult float %bf_o, 0.0
  %ed = call contract nsz float @llvm.fmuladd.f32(float %ep, float %dot_i_t, float %dot_o_t)
  %denom_sq = fmul contract nsz float %ed, %ed
  %den_t0 = fmul contract nsz float %denom_sq, %cos_o
  %den_t = fmul contract nsz float %den_t0, %cos_i
  %den_t_bad = fcmp ule float %den_t, 0.0
  %bad_side0 = or i1 %bad_i, %bad_o
  %bad_side = or i1 %bad_side0, %den_t_bad
  br i1 %bad_side, label %ret0, label %eval_t
eval_t:
  %R_t = call float @pbrt_fresnel_dielectric(float %dot_o_t, float %eta)
  %T_t = fsub contract nsz float 1.0, %R_t
  %D_t = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wmt)
  %G_t = call float @pbrt_tr_g(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %ado = call float @llvm.fabs.f32(float %dot_o_t)
  %adi = call float @llvm.fabs.f32(float %dot_i_t)
  %j_num = fmul contract nsz float %ado, %adi
  %dg_t = fmul contract nsz float %D_t, %G_t
  %dgt = fmul contract nsz float %dg_t, %T_t
  %num_t = fmul contract nsz float %dgt, %j_num
  %val_t0 = fdiv contract nsz float %num_t, %den_t
  ; Note: Radiance mode (mode==0) cancels ep^2; Importance mode (mode==1) multiplies by ep^2
  %ep2_t = fmul contract nsz float %ep, %ep
  %val_imp = fmul contract nsz float %val_t0, %ep2_t
  %is_imp = icmp ne i32 %mode, 0
  %val_t = select i1 %is_imp, float %val_imp, float %val_t0
  %res_t = call <4 x float> @spec_splat(float %val_t)
  ret <4 x float> %res_t
}

define internal <4 x float> @dielectric_f(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta) nounwind memory(none) alwaysinline {
entry:
  %r = call <4 x float> @dielectric_f_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta, i32 0)
  ret <4 x float> %r
}

; Dielectric PDF with refl_trans_flags (1=Refl, 2=Trans, 3=All)
define internal float @dielectric_pdf_flags(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta, i32 %rt_flags) nounwind memory(none) {
entry:
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  %eta1 = fcmp oeq float %eta, 1.0
  %eta_bad = fcmp ule float %eta, 0.0
  %is_sp0 = or i1 %smooth, %eta1
  %is_sp = or i1 %is_sp0, %eta_bad
  br i1 %is_sp, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %cos_o = call float @llvm.fabs.f32(float %woz)
  %z_o = fcmp ule float %cos_o, 0.0
  %z_i = fcmp ueq float %wiz, 0.0
  %any_z = or i1 %z_o, %z_i
  br i1 %any_z, label %ret0, label %chk_side
chk_side:
  %pz = fmul contract nsz float %woz, %wiz
  %is_refl = fcmp ogt float %pz, 0.0
  %allow_r_i = and i32 %rt_flags, 1
  %allow_t_i = and i32 %rt_flags, 2
  %allow_r = icmp ne i32 %allow_r_i, 0
  %allow_t = icmp ne i32 %allow_t_i, 0
  br i1 %is_refl, label %p_refl, label %p_trans
p_refl:
  br i1 %allow_r, label %pr_go, label %ret0
pr_go:
  %sw = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi)
  %sw2 = call float @pbrt_vec3_dot(%struct.Vec3f %sw, %struct.Vec3f %sw)
  %swz = fcmp ule float %sw2, 0.0
  br i1 %swz, label %ret0, label %pr_ok0
pr_ok0:
  %wm0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %sw)
  %wmz = extractvalue %struct.Vec3f %wm0, 2
  %nwm = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm0)
  %neg_wm = fcmp olt float %wmz, 0.0
  %wm = select i1 %neg_wm, %struct.Vec3f %nwm, %struct.Vec3f %wm0
  %dot_o = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %dot_i = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %wm)
  %bfr_i = fmul contract nsz float %dot_i, %wiz
  %bfr_o = fmul contract nsz float %dot_o, %woz
  %badr_i = fcmp ult float %bfr_i, 0.0
  %badr_o = fcmp ult float %bfr_o, 0.0
  %ado = call float @llvm.fabs.f32(float %dot_o)
  %den_bad = fcmp ule float %ado, 0.0
  %badr0 = or i1 %badr_i, %badr_o
  %badr = or i1 %badr0, %den_bad
  br i1 %badr, label %ret0, label %pr_ok
pr_ok:
  %R = call float @pbrt_fresnel_dielectric(float %dot_o, float %eta)
  %r_pos = fcmp ogt float %R, 0.0
  br i1 %r_pos, label %pr_fin, label %ret0
pr_fin:
  %prob_r = select i1 %allow_t, float %R, float 1.0
  %d = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %lo1 = fadd contract nsz float 1.0, %lo
  %c4 = fmul contract nsz float 4.0, %cos_o
  %pden = fmul contract nsz float %lo1, %c4
  %pnum_r = fmul contract nsz float %d, %prob_r
  %res = fdiv contract nsz float %pnum_r, %pden
  ret float %res
p_trans:
  br i1 %allow_t, label %pt_go, label %ret0
pt_go:
  %wo_pos = fcmp ogt float %woz, 0.0
  %inv_e = fdiv contract nsz float 1.0, %eta
  %ep = select i1 %wo_pos, float %eta, float %inv_e
  %wi_sc = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi, float %ep)
  %wm0t = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi_sc)
  %wmt2 = call float @pbrt_vec3_dot(%struct.Vec3f %wm0t, %struct.Vec3f %wm0t)
  %wmtz = fcmp ule float %wmt2, 0.0
  br i1 %wmtz, label %ret0, label %pt_ok0
pt_ok0:
  %wm1t = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wm0t)
  %wtz = extractvalue %struct.Vec3f %wm1t, 2
  %nwt = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm1t)
  %wt_neg = fcmp olt float %wtz, 0.0
  %wmt = select i1 %wt_neg, %struct.Vec3f %nwt, %struct.Vec3f %wm1t
  %dot_o_t = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wmt)
  %dot_i_t = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %wmt)
  %bf_i = fmul contract nsz float %dot_i_t, %wiz
  %bf_o = fmul contract nsz float %dot_o_t, %woz
  %bad_i = fcmp ult float %bf_i, 0.0
  %bad_o = fcmp ult float %bf_o, 0.0
  %ed = call contract nsz float @llvm.fmuladd.f32(float %ep, float %dot_i_t, float %dot_o_t)
  %denom_sq = fmul contract nsz float %ed, %ed
  %den_sq_bad = fcmp ule float %denom_sq, 0.0
  %bad0 = or i1 %bad_i, %bad_o
  %bad = or i1 %bad0, %den_sq_bad
  br i1 %bad, label %ret0, label %pt_ok
pt_ok:
  %Rt = call float @pbrt_fresnel_dielectric(float %dot_o_t, float %eta)
  %Tt = fsub contract nsz float 1.0, %Rt
  %tt_pos = fcmp ogt float %Tt, 0.0
  br i1 %tt_pos, label %pt_fin, label %ret0
pt_fin:
  %prob_t = select i1 %allow_r, float %Tt, float 1.0
  %dt = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wmt)
  %lot = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %lot1 = fadd contract nsz float 1.0, %lot
  %ep2 = fmul contract nsz float %ep, %ep
  %ado_t = call float @llvm.fabs.f32(float %dot_o_t)
  %adi = call float @llvm.fabs.f32(float %dot_i_t)
  %j_t = fmul contract nsz float %ado_t, %adi
  %pnum0 = fmul contract nsz float %dt, %j_t
  %pnum1 = fmul contract nsz float %pnum0, %ep2
  %pnum = fmul contract nsz float %pnum1, %prob_t
  %pden0 = fmul contract nsz float %denom_sq, %cos_o
  %pden_t = fmul contract nsz float %lot1, %pden0
  %res_t = fdiv contract nsz float %pnum, %pden_t
  ret float %res_t
}

define internal float @dielectric_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta) nounwind memory(none) alwaysinline {
entry:
  %r = call float @dielectric_pdf_flags(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta, i32 3)
  ret float %r
}

; Fused Dielectric f + pdf sharing wm, dot_o, dot_i, Fresnel R/T, D(wm), lambda(wo), and denom_sq
define internal <4 x float> @dielectric_f_and_pdf_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta, i32 %mode, i32 %rt_flags, ptr %out_pdf) nounwind {
entry:
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  %eta1 = fcmp oeq float %eta, 1.0
  %eta_bad = fcmp ule float %eta, 0.0
  %is_sp0 = or i1 %smooth, %eta1
  %is_sp = or i1 %is_sp0, %eta_bad
  br i1 %is_sp, label %ret0, label %eval
ret0:
  store float 0.0, ptr %out_pdf, align 4
  ret <4 x float> zeroinitializer
eval:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %cos_o = call float @llvm.fabs.f32(float %woz)
  %cos_i = call float @llvm.fabs.f32(float %wiz)
  %z_o = fcmp ule float %cos_o, 0.0
  %z_i = fcmp ule float %cos_i, 0.0
  %any_z = or i1 %z_o, %z_i
  br i1 %any_z, label %ret0, label %chk_side
chk_side:
  %pz = fmul contract nsz float %woz, %wiz
  %is_refl = fcmp ogt float %pz, 0.0
  %allow_r_i = and i32 %rt_flags, 1
  %allow_t_i = and i32 %rt_flags, 2
  %allow_r = icmp ne i32 %allow_r_i, 0
  %allow_t = icmp ne i32 %allow_t_i, 0
  br i1 %is_refl, label %do_refl, label %do_trans

do_refl:
  %sw = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi)
  %sw2 = call float @pbrt_vec3_dot(%struct.Vec3f %sw, %struct.Vec3f %sw)
  %swz = fcmp ule float %sw2, 0.0
  br i1 %swz, label %ret0, label %do_refl_ok
do_refl_ok:
  %wm0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %sw)
  %wmz = extractvalue %struct.Vec3f %wm0, 2
  %nwm = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm0)
  %neg_wm = fcmp olt float %wmz, 0.0
  %wmf = select i1 %neg_wm, %struct.Vec3f %nwm, %struct.Vec3f %wm0
  %dot_o = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wmf)
  %dot_i = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %wmf)
  %bf_ri = fmul contract nsz float %dot_i, %wiz
  %bf_ro = fmul contract nsz float %dot_o, %woz
  %bad_ri = fcmp ult float %bf_ri, 0.0
  %bad_ro = fcmp ult float %bf_ro, 0.0
  %den0 = fmul contract nsz float 4.0, %cos_o
  %den = fmul contract nsz float %den0, %cos_i
  %den_bad = fcmp ule float %den, 0.0
  %bad_r0 = or i1 %bad_ri, %bad_ro
  %bad_r = or i1 %bad_r0, %den_bad
  br i1 %bad_r, label %ret0, label %eval_r
eval_r:
  %R = call float @pbrt_fresnel_dielectric(float %dot_o, float %eta)
  %D = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wmf)
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wi)
  %lo1 = fadd contract nsz float 1.0, %lo
  %loli1 = fadd contract nsz float %lo1, %li
  %num = fmul contract nsz float %D, %R
  %gden = fmul contract nsz float %loli1, %den
  %val = fdiv contract nsz float %num, %gden
  %res = call <4 x float> @spec_splat(float %val)
  %ado_r = call float @llvm.fabs.f32(float %dot_o)
  %r_pos_p = fcmp ogt float %R, 0.0
  %pok_r0 = fcmp ogt float %ado_r, 0.0
  %pok_r1 = and i1 %pok_r0, %r_pos_p
  %pok_r = and i1 %pok_r1, %allow_r
  br i1 %pok_r, label %eval_pr, label %st_pr0
st_pr0:
  store float 0.0, ptr %out_pdf, align 4
  ret <4 x float> %res
eval_pr:
  ; Reuse already-computed D and lambda(wo); skip pr/ps div (when allow_r && allow_t, ps==1 -> prob_r=R; else 1.0)
  %prob_r = select i1 %allow_t, float %R, float 1.0
  %pnum_r = fmul contract nsz float %D, %prob_r
  %p0_den = fmul contract nsz float %lo1, %den0
  %pdf_r = fdiv contract nsz float %pnum_r, %p0_den
  store float %pdf_r, ptr %out_pdf, align 4
  ret <4 x float> %res

do_trans:
  %wo_pos = fcmp ogt float %woz, 0.0
  %inv_e = fdiv contract nsz float 1.0, %eta
  %ep = select i1 %wo_pos, float %eta, float %inv_e
  %wi_sc = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi, float %ep)
  %wm_t0 = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %wo, %struct.Vec3f %wi_sc)
  %wmt2 = call float @pbrt_vec3_dot(%struct.Vec3f %wm_t0, %struct.Vec3f %wm_t0)
  %wmtz = fcmp ule float %wmt2, 0.0
  br i1 %wmtz, label %ret0, label %do_trans_ok
do_trans_ok:
  %wm_t1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wm_t0)
  %wtz = extractvalue %struct.Vec3f %wm_t1, 2
  %wt_neg = fcmp olt float %wtz, 0.0
  %nwt = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wm_t1)
  %wmt = select i1 %wt_neg, %struct.Vec3f %nwt, %struct.Vec3f %wm_t1
  %dot_o_t = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wmt)
  %dot_i_t = call float @pbrt_vec3_dot(%struct.Vec3f %wi, %struct.Vec3f %wmt)
  %bf_i = fmul contract nsz float %dot_i_t, %wiz
  %bf_o = fmul contract nsz float %dot_o_t, %woz
  %bad_i = fcmp ult float %bf_i, 0.0
  %bad_o = fcmp ult float %bf_o, 0.0
  %ed = call contract nsz float @llvm.fmuladd.f32(float %ep, float %dot_i_t, float %dot_o_t)
  %denom_sq = fmul contract nsz float %ed, %ed
  %den_t0 = fmul contract nsz float %denom_sq, %cos_o
  %den_t = fmul contract nsz float %den_t0, %cos_i
  %den_t_bad = fcmp ule float %den_t, 0.0
  %bad_side0 = or i1 %bad_i, %bad_o
  %bad_side = or i1 %bad_side0, %den_t_bad
  br i1 %bad_side, label %ret0, label %eval_t
eval_t:
  %R_t = call float @pbrt_fresnel_dielectric(float %dot_o_t, float %eta)
  %T_t = fsub contract nsz float 1.0, %R_t
  %D_t = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wmt)
  %lo_t = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li_t = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wi)
  %lo1_t = fadd contract nsz float 1.0, %lo_t
  %loli1_t = fadd contract nsz float %lo1_t, %li_t
  %ado = call float @llvm.fabs.f32(float %dot_o_t)
  %adi = call float @llvm.fabs.f32(float %dot_i_t)
  %j_num = fmul contract nsz float %ado, %adi
  %dj_t = fmul contract nsz float %D_t, %j_num
  %num_t = fmul contract nsz float %dj_t, %T_t
  %gden_t = fmul contract nsz float %loli1_t, %den_t
  %val_t0 = fdiv contract nsz float %num_t, %gden_t
  %ep2_t = fmul contract nsz float %ep, %ep
  %val_imp = fmul contract nsz float %val_t0, %ep2_t
  %is_imp = icmp ne i32 %mode, 0
  %val_t = select i1 %is_imp, float %val_imp, float %val_t0
  %res_t = call <4 x float> @spec_splat(float %val_t)
  %pok_t0 = fcmp ogt float %denom_sq, 0.0
  %pok_t1 = fcmp ogt float %T_t, 0.0
  %pok_t2 = and i1 %pok_t0, %pok_t1
  %pok_t = and i1 %pok_t2, %allow_t
  br i1 %pok_t, label %eval_pt, label %st_pt0
st_pt0:
  store float 0.0, ptr %out_pdf, align 4
  ret <4 x float> %res_t
eval_pt:
  ; Reuse dj_t, lo1_t, ep2_t, den_t0; skip pt/ps div (when allow_r && allow_t, ps==1 -> prob_t=T_t; else 1.0)
  %prob_t = select i1 %allow_r, float %T_t, float 1.0
  %pt0_n0 = fmul contract nsz float %dj_t, %ep2_t
  %pt0_n = fmul contract nsz float %pt0_n0, %prob_t
  %pt0_d = fmul contract nsz float %lo1_t, %den_t0
  %pdf_t = fdiv contract nsz float %pt0_n, %pt0_d
  store float %pdf_t, ptr %out_pdf, align 4
  ret <4 x float> %res_t
}

define internal %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr, float %eta, i32 %mode, i32 %rt_flags) nounwind {
entry:
  %eta_bad = fcmp ule float %eta, 0.0
  br i1 %eta_bad, label %fail, label %go
go:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %smooth = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  %eta1 = fcmp oeq float %eta, 1.0
  %is_sp = or i1 %smooth, %eta1
  %allow_r_i = and i32 %rt_flags, 1
  %allow_t_i = and i32 %rt_flags, 2
  %allow_r = icmp ne i32 %allow_r_i, 0
  %allow_t = icmp ne i32 %allow_t_i, 0
  %both_rt = and i1 %allow_r, %allow_t
  br i1 %is_sp, label %do_spec, label %do_rough

do_spec:
  ; Fused Fresnel + Snell: reuses (etap, inv_etap, ct, tir) directly with zero pbrt_refract call!
  %fr_s = call %struct.FresnelDielRes @fresnel_dielectric_fused(float %woz, float %eta)
  %R = extractvalue %struct.FresnelDielRes %fr_s, 0
  %T = fsub contract nsz float 1.0, %R
  br i1 %both_rt, label %spec_both, label %spec_one
spec_both:
  %pick_sb = fcmp olt float %uc, %R
  br i1 %pick_sb, label %spec_r, label %spec_t
spec_one:
  br i1 %allow_r, label %spec_only_r, label %spec_chk_t
spec_only_r:
  %sr_pos = fcmp ogt float %R, 0.0
  br i1 %sr_pos, label %spec_r, label %fail
spec_chk_t:
  br i1 %allow_t, label %spec_only_t, label %fail
spec_only_t:
  %st_pos = fcmp ogt float %T, 0.0
  br i1 %st_pos, label %spec_t, label %fail

spec_r:
  %p_r = phi float [ %R, %spec_both ], [ 1.0, %spec_only_r ]
  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %nwx = fneg contract nsz float %wox
  %nwy = fneg contract nsz float %woy
  %wi_r = call %struct.Vec3f @pbrt_vec3_make(float %nwx, float %nwy, float %woz)
  %ac = call float @llvm.fabs.f32(float %woz)
  %acz = fcmp ule float %ac, 0.0
  br i1 %acz, label %fail, label %spec_r_ok
spec_r_ok:
  %val_r = fdiv contract nsz float %R, %ac
  %fr = call <4 x float> @spec_splat(float %val_r)
  %sr0 = insertvalue %struct.BSDFSample undef, <4 x float> %fr, 0
  %sr1 = insertvalue %struct.BSDFSample %sr0, %struct.Vec3f %wi_r, 1
  %sr2 = insertvalue %struct.BSDFSample %sr1, float %p_r, 2
  %sr3 = insertvalue %struct.BSDFSample %sr2, i32 5, 3
  %sr4 = insertvalue %struct.BSDFSample %sr3, float 1.0, 4
  ret %struct.BSDFSample %sr4

spec_t:
  %p_t = phi float [ %T, %spec_both ], [ 1.0, %spec_only_t ]
  %tir_s = extractvalue %struct.FresnelDielRes %fr_s, 5
  %is_tir_s = icmp ne i32 %tir_s, 0
  br i1 %is_tir_s, label %fail, label %spec_t_ok
spec_t_ok:
  %ep = extractvalue %struct.FresnelDielRes %fr_s, 1
  %inv_ep_s = extractvalue %struct.FresnelDielRes %fr_s, 2
  %ct_s = extractvalue %struct.FresnelDielRes %fr_s, 3
  %wox_t = extractvalue %struct.Vec3f %wo, 0
  %woy_t = extractvalue %struct.Vec3f %wo, 1
  %neg_inv_s = fneg contract nsz float %inv_ep_s
  %wtx_s = fmul contract nsz float %wox_t, %neg_inv_s
  %wty_s = fmul contract nsz float %woy_t, %neg_inv_s
  %lt0_s = fcmp olt float %woz, 0.0
  %nct_s = fneg contract nsz float %ct_s
  %wtz_s = select i1 %lt0_s, float %ct_s, float %nct_s
  %wi_t = call %struct.Vec3f @pbrt_vec3_make(float %wtx_s, float %wty_s, float %wtz_s)
  %ep2 = fmul contract nsz float %ep, %ep
  %den_rad = fmul contract nsz float %ct_s, %ep2
  %is_imp_s = icmp ne i32 %mode, 0
  %den_t = select i1 %is_imp_s, float %ct_s, float %den_rad
  %den_t_bad = fcmp ule float %den_t, 0.0
  br i1 %den_t_bad, label %fail, label %spec_t_fin
spec_t_fin:
  %val_t = fdiv contract nsz float %T, %den_t
  %ft = call <4 x float> @spec_splat(float %val_t)
  %st0 = insertvalue %struct.BSDFSample undef, <4 x float> %ft, 0
  %st1 = insertvalue %struct.BSDFSample %st0, %struct.Vec3f %wi_t, 1
  %st2 = insertvalue %struct.BSDFSample %st1, float %p_t, 2
  %st3 = insertvalue %struct.BSDFSample %st2, i32 6, 3 ; transmission | specular
  %st4 = insertvalue %struct.BSDFSample %st3, float %ep, 4
  ret %struct.BSDFSample %st4

do_rough:
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %dot_o = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %fr_r = call %struct.FresnelDielRes @fresnel_dielectric_fused(float %dot_o, float %eta)
  %Rr = extractvalue %struct.FresnelDielRes %fr_r, 0
  %Tr = fsub contract nsz float 1.0, %Rr
  br i1 %both_rt, label %rough_both, label %rough_one
rough_both:
  %pick_rb = fcmp olt float %uc, %Rr
  br i1 %pick_rb, label %rough_r, label %rough_t
rough_one:
  br i1 %allow_r, label %rough_only_r, label %rough_chk_t
rough_only_r:
  %rr_pos = fcmp ogt float %Rr, 0.0
  br i1 %rr_pos, label %rough_r, label %fail
rough_chk_t:
  br i1 %allow_t, label %rough_only_t, label %fail
rough_only_t:
  %rt_pos = fcmp ogt float %Tr, 0.0
  br i1 %rt_pos, label %rough_t, label %fail

rough_r:
  %p_rr = phi float [ %Rr, %rough_both ], [ 1.0, %rough_only_r ]
  %wir = call %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %wirz = extractvalue %struct.Vec3f %wir, 2
  %pzr = fmul contract nsz float %woz, %wirz
  %samer = fcmp ogt float %pzr, 0.0
  br i1 %samer, label %rr_ok, label %fail
rr_ok:
  ; Reuse already-computed wm, dot_o, Rr, p_rr directly (zero re-normalize, zero duplicate Fresnel, zero pr/ps div!)
  %cos_o_r = call float @llvm.fabs.f32(float %woz)
  %cos_i_r = call float @llvm.fabs.f32(float %wirz)
  %den0_r = fmul contract nsz float 4.0, %cos_o_r
  %den_r = fmul contract nsz float %den0_r, %cos_i_r
  %ado_r = call float @llvm.fabs.f32(float %dot_o)
  %bf_ro = fmul contract nsz float %dot_o, %woz
  %rr_b0 = fcmp ule float %den_r, 0.0
  %rr_b1 = fcmp ule float %ado_r, 0.0
  %rr_b2 = fcmp ult float %bf_ro, 0.0
  %rr_b01 = or i1 %rr_b0, %rr_b1
  %rr_bad = or i1 %rr_b01, %rr_b2
  br i1 %rr_bad, label %fail, label %rr_eval
rr_eval:
  %D_r = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %lo_r = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li_r = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wir)
  %lo1_r = fadd contract nsz float 1.0, %lo_r
  %loli1_r = fadd contract nsz float %lo1_r, %li_r
  ; Fold G = 1 / loli1_r into den_r (eliminates serialized fdiv!)
  %num_r = fmul contract nsz float %D_r, %Rr
  %gden_r = fmul contract nsz float %loli1_r, %den_r
  %val_rr = fdiv contract nsz float %num_r, %gden_r
  %frr = call <4 x float> @spec_splat(float %val_rr)
  %pnum_rr = fmul contract nsz float %D_r, %p_rr
  %p0_den_r = fmul contract nsz float %lo1_r, %den0_r
  %prr = fdiv contract nsz float %pnum_rr, %p0_den_r
  %rr0 = insertvalue %struct.BSDFSample undef, <4 x float> %frr, 0
  %rr1 = insertvalue %struct.BSDFSample %rr0, %struct.Vec3f %wir, 1
  %rr2 = insertvalue %struct.BSDFSample %rr1, float %prr, 2
  %rr3 = insertvalue %struct.BSDFSample %rr2, i32 1, 3
  %rr4 = insertvalue %struct.BSDFSample %rr3, float 1.0, 4
  ret %struct.BSDFSample %rr4

rough_t:
  %p_rt = phi float [ %Tr, %rough_both ], [ 1.0, %rough_only_t ]
  %tir_r = extractvalue %struct.FresnelDielRes %fr_r, 5
  %is_tir_r = icmp ne i32 %tir_r, 0
  br i1 %is_tir_r, label %fail, label %rt_refract
rt_refract:
  ; Fused refract reusing (epr, inv_epr, ct_r, rs_n_r) from Fresnel (zero pbrt_refract call, zero extra div/sqrt!)
  %epr = extractvalue %struct.FresnelDielRes %fr_r, 1
  %inv_epr = extractvalue %struct.FresnelDielRes %fr_r, 2
  %ct_r = extractvalue %struct.FresnelDielRes %fr_r, 3
  %rs_n_r = extractvalue %struct.FresnelDielRes %fr_r, 4
  %lt0_r = fcmp olt float %dot_o, 0.0
  %ci_r = call float @llvm.fabs.f32(float %dot_o)
  %ci_inv = fmul contract nsz float %ci_r, %inv_epr
  %nf_pos = fsub contract nsz float %ci_inv, %ct_r
  %nf_neg = fsub contract nsz float %ct_r, %ci_inv
  %nf_s = select i1 %lt0_r, float %nf_neg, float %nf_pos
  %neg_inv_r = fneg contract nsz float %inv_epr
  %wox_r = extractvalue %struct.Vec3f %wo, 0
  %woy_r = extractvalue %struct.Vec3f %wo, 1
  %wmx_r = extractvalue %struct.Vec3f %wm, 0
  %wmy_r = extractvalue %struct.Vec3f %wm, 1
  %wmz_r = extractvalue %struct.Vec3f %wm, 2
  %witx0 = fmul contract nsz float %wox_r, %neg_inv_r
  %wity0 = fmul contract nsz float %woy_r, %neg_inv_r
  %witz0 = fmul contract nsz float %woz, %neg_inv_r
  %witx = call contract nsz float @llvm.fmuladd.f32(float %wmx_r, float %nf_s, float %witx0)
  %wity = call contract nsz float @llvm.fmuladd.f32(float %wmy_r, float %nf_s, float %wity0)
  %witz = call contract nsz float @llvm.fmuladd.f32(float %wmz_r, float %nf_s, float %witz0)
  %pzt = fmul contract nsz float %woz, %witz
  %opp = fcmp olt float %pzt, 0.0
  br i1 %opp, label %rt_ok2, label %fail
rt_ok2:
  %wit = call %struct.Vec3f @pbrt_vec3_make(float %witx, float %wity, float %witz)
  ; Exact dot(wit, wm) = (dot_o < 0 ? +ct_r : -ct_r) and (epr*dot_i_t + dot_o)^2 = rs_n_r^2!
  %nct_r = fneg contract nsz float %ct_r
  %dot_i_t = select i1 %lt0_r, float %ct_r, float %nct_r
  %bf_to = fmul contract nsz float %dot_o, %woz
  %bf_ti = fmul contract nsz float %dot_i_t, %witz
  %cos_o_t = call float @llvm.fabs.f32(float %woz)
  %cos_i_t = call float @llvm.fabs.f32(float %witz)
  %denom_sq_t = fmul contract nsz float %rs_n_r, %rs_n_r
  %den_t0_r = fmul contract nsz float %denom_sq_t, %cos_o_t
  %den_t_r = fmul contract nsz float %den_t0_r, %cos_i_t
  %rt_b0 = fcmp ule float %den_t_r, 0.0
  %rt_b1 = fcmp ult float %bf_to, 0.0
  %rt_b2 = fcmp ult float %bf_ti, 0.0
  %rt_b01 = or i1 %rt_b0, %rt_b1
  %rt_bad = or i1 %rt_b01, %rt_b2
  br i1 %rt_bad, label %fail, label %rt_eval
rt_eval:
  %D_t = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %lo_t = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li_t = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wit)
  %lo1_t = fadd contract nsz float 1.0, %lo_t
  %loli1_t = fadd contract nsz float %lo1_t, %li_t
  %j_t = fmul contract nsz float %ci_r, %ct_r
  %dj_t = fmul contract nsz float %D_t, %j_t
  %num_t = fmul contract nsz float %dj_t, %Tr
  ; Fold G_t = 1 / loli1_t into den_t_r (eliminates serialized fdiv!)
  %gden_t_r = fmul contract nsz float %loli1_t, %den_t_r
  %val_t0 = fdiv contract nsz float %num_t, %gden_t_r
  %ep2_r = fmul contract nsz float %epr, %epr
  %val_imp_r = fmul contract nsz float %val_t0, %ep2_r
  %is_imp_r = icmp ne i32 %mode, 0
  %val_tr = select i1 %is_imp_r, float %val_imp_r, float %val_t0
  %frt = call <4 x float> @spec_splat(float %val_tr)
  %pt0_n0 = fmul contract nsz float %dj_t, %ep2_r
  %pt0_n = fmul contract nsz float %pt0_n0, %p_rt
  %pt0_d = fmul contract nsz float %lo1_t, %den_t0_r
  %prt = fdiv contract nsz float %pt0_n, %pt0_d
  %rt0 = insertvalue %struct.BSDFSample undef, <4 x float> %frt, 0
  %rt1 = insertvalue %struct.BSDFSample %rt0, %struct.Vec3f %wit, 1
  %rt2 = insertvalue %struct.BSDFSample %rt1, float %prt, 2
  %rt3 = insertvalue %struct.BSDFSample %rt2, i32 2, 3
  %rt4 = insertvalue %struct.BSDFSample %rt3, float %epr, 4
  ret %struct.BSDFSample %rt4

fail:
  ret %struct.BSDFSample zeroinitializer
}

define internal %struct.BSDFSample @dielectric_sample(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr, float %eta) nounwind alwaysinline {
entry:
  %r = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr, float %eta, i32 0, i32 3)
  ret %struct.BSDFSample %r
}

; ============================================================================
; Exact pbrt-v4 Stochastic LayeredBxDF (CoatedDiffuse & CoatedConductor)
; Matches pbrt-v4/src/pbrt/bxdfs.h LayeredBxDF<Dielectric, Diffuse|Conductor, true>
; ============================================================================

define internal i64 @hash_v3(%struct.Vec3f %v, i64 %salt) nounwind memory(none) alwaysinline {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %z = extractvalue %struct.Vec3f %v, 2
  %bx = bitcast float %x to i32
  %by = bitcast float %y to i32
  %bz = bitcast float %z to i32
  %ux = zext i32 %bx to i64
  %uy0 = zext i32 %by to i64
  %uy = shl i64 %uy0, 32
  %xy = or i64 %ux, %uy
  %uz = zext i32 %bz to i64
  %h0 = call i64 @lml_hash_u64(i64 %xy, i64 %salt)
  %h1 = call i64 @lml_hash_u64(i64 %uz, i64 %h0)
  ret i64 %h1
}

define internal float @rng_r(ptr %rng) nounwind alwaysinline {
entry:
  %u = call float @lml_rng_uniform_f32(ptr %rng)
  %r = call float @llvm.minnum.f32(float %u, float 0x3FEFFFFFE0000000)
  ret float %r
}

define internal float @layer_tr(float %dz, float %wz) nounwind memory(none) alwaysinline {
entry:
  %adz = call float @llvm.fabs.f32(float %dz)
  %tiny = fcmp ole float %adz, 0x3810000000000000 ; FLT_MIN
  br i1 %tiny, label %ret1, label %eval
ret1:
  ret float 1.0
eval:
  %awz = call float @llvm.fabs.f32(float %wz)
  %zw = fcmp ole float %awz, 0x3810000000000000
  br i1 %zw, label %ret0, label %go
ret0:
  ret float 0.0
go:
  %q = fdiv contract nsz float %adz, %awz
  %nq = fneg contract nsz float %q
  %res = call float @lml_fast_expf(float %nq)
  ret float %res
}

define internal float @spec4_max_c(<4 x float> %s) nounwind memory(none) alwaysinline {
entry:
  %s0 = extractelement <4 x float> %s, i32 0
  %s1 = extractelement <4 x float> %s, i32 1
  %s2 = extractelement <4 x float> %s, i32 2
  %s3 = extractelement <4 x float> %s, i32 3
  %m01 = call float @llvm.maxnum.f32(float %s0, float %s1)
  %m23 = call float @llvm.maxnum.f32(float %s2, float %s3)
  %m = call float @llvm.maxnum.f32(float %m01, float %m23)
  ret float %m
}

define internal <4 x float> @bottom_f(%struct.Vec3f %wo, %struct.Vec3f %wi, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot) nounwind memory(none) {
entry:
  %c = icmp ne i32 %is_cond, 0
  br i1 %c, label %cond, label %diff
cond:
  %fc = call <4 x float> @conductor_f(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_bot, <4 x float> %base_a, <4 x float> %base_b)
  ret <4 x float> %fc
diff:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %pz = fmul contract nsz float %woz, %wiz
  %sh = fcmp ogt float %pz, 0.0
  %ipi = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %fd = fmul contract nsz <4 x float> %base_a, %ipi
  %res = select i1 %sh, <4 x float> %fd, <4 x float> zeroinitializer
  ret <4 x float> %res
}

define internal float @bottom_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, i32 %is_cond, %struct.TrowbridgeReitz %tr_bot) nounwind memory(none) {
entry:
  %c = icmp ne i32 %is_cond, 0
  br i1 %c, label %cond, label %diff
cond:
  %pc = call float @conductor_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_bot)
  ret float %pc
diff:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %pz = fmul contract nsz float %woz, %wiz
  %sh = fcmp ogt float %pz, 0.0
  %aci = call float @llvm.fabs.f32(float %wiz)
  %pd = call float @pbrt_cosine_hemisphere_pdf(float %aci)
  %res = select i1 %sh, float %pd, float 0.0
  ret float %res
}

define internal <4 x float> @bottom_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot, ptr %out_pdf) nounwind {
entry:
  %c = icmp ne i32 %is_cond, 0
  br i1 %c, label %cond, label %diff
cond:
  %fc = call <4 x float> @conductor_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_bot, <4 x float> %base_a, <4 x float> %base_b, ptr %out_pdf)
  ret <4 x float> %fc
diff:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %pz = fmul contract nsz float %woz, %wiz
  %sh = fcmp ogt float %pz, 0.0
  %aci = call float @llvm.fabs.f32(float %wiz)
  %pd = call float @pbrt_cosine_hemisphere_pdf(float %aci)
  %p_res = select i1 %sh, float %pd, float 0.0
  store float %p_res, ptr %out_pdf, align 4
  %ipi = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %fd = fmul contract nsz <4 x float> %base_a, %ipi
  %f_res = select i1 %sh, <4 x float> %fd, <4 x float> zeroinitializer
  ret <4 x float> %f_res
}

define internal %struct.BSDFSample @bottom_sample(%struct.Vec3f %wo, %struct.Vec2f %u, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot) nounwind memory(none) {
entry:
  %c = icmp ne i32 %is_cond, 0
  br i1 %c, label %cond, label %diff
cond:
  %sc = call %struct.BSDFSample @conductor_sample(%struct.Vec3f %wo, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_bot, <4 x float> %base_a, <4 x float> %base_b)
  ret %struct.BSDFSample %sc
diff:
  %wi0 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %woz = extractvalue %struct.Vec3f %wo, 2
  %dx = extractvalue %struct.Vec3f %wi0, 0
  %dy = extractvalue %struct.Vec3f %wi0, 1
  %dz = extractvalue %struct.Vec3f %wi0, 2
  %ndz = fneg contract nsz float %dz
  %wo_neg = fcmp olt float %woz, 0.0
  %dzf = select i1 %wo_neg, float %ndz, float %dz
  %wi = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %dzf)
  %ipi = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %fd = fmul contract nsz <4 x float> %base_a, %ipi
  %pd = call float @pbrt_cosine_hemisphere_pdf(float %dz)
  %r0 = insertvalue %struct.BSDFSample undef, <4 x float> %fd, 0
  %r1 = insertvalue %struct.BSDFSample %r0, %struct.Vec3f %wi, 1
  %r2 = insertvalue %struct.BSDFSample %r1, float %pd, 2
  %r3 = insertvalue %struct.BSDFSample %r2, i32 1, 3
  %r4 = insertvalue %struct.BSDFSample %r3, float 1.0, 4
  ret %struct.BSDFSample %r4
}

; Fused Coated f + optional pdf (when out_pdf != null, reuses flipped wo/wi, fused top dielectric f+pdf,
; and deterministic smooth-top bottom_pdf; rough-top uses independent RNG stream to preserve zero-bias MIS!)
define internal <4 x float> @coated_f_and_pdf(%struct.Vec3f %wo_in, %struct.Vec3f %wi_in, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot, float %thickness, <4 x float> %albedo, ptr %out_pdf) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %ps_wi_a = alloca %struct.Vec3f, align 4
  %p_top_a = alloca float, align 4
  %ex_pdf_a = alloca float, align 4
  %bpdf_a = alloca float, align 4

  %want_pdf = icmp ne ptr %out_pdf, null
  ; twoSided = true: flip wo & wi if wo.z < 0
  %woz0 = extractvalue %struct.Vec3f %wo_in, 2
  %flip = fcmp olt float %woz0, 0.0
  %nwo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wo_in)
  %nwi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_in)
  %wo = select i1 %flip, %struct.Vec3f %nwo, %struct.Vec3f %wo_in
  %wi = select i1 %flip, %struct.Vec3f %nwi, %struct.Vec3f %wi_in
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %pz = fmul contract nsz float %woz, %wiz
  %same = fcmp ogt float %pz, 0.0
  br i1 %same, label %eval, label %ret0

ret0:
  br i1 %want_pdf, label %ret0_st, label %ret0_fin
ret0_st:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret0_fin
ret0_fin:
  ret <4 x float> zeroinitializer

eval:
  %tsm = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr_top)
  %te1 = fcmp oeq float %eta_top, 1.0
  %top_spec = or i1 %tsm, %te1
  %bsm = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr_bot)
  %cond_i = icmp ne i32 %is_cond, 0
  %bot_spec = and i1 %cond_i, %bsm

  ; Top reflection at entrance interface (fused f + p_top when want_pdf)
  br i1 %want_pdf, label %top_fp, label %top_f
top_fp:
  %f_init_p = call <4 x float> @dielectric_f_and_pdf_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0, i32 1, ptr %p_top_a)
  %p_top_v = load float, ptr %p_top_a, align 4
  br label %top_done
top_f:
  %f_init_np = call <4 x float> @dielectric_f_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0)
  br label %top_done
top_done:
  %f_init = phi <4 x float> [ %f_init_p, %top_fp ], [ %f_init_np, %top_f ]
  %p_top = phi float [ %p_top_v, %top_fp ], [ 0.0, %top_f ]

  ; Seed RNG from wo and wi
  %h_wo = call i64 @hash_v3(%struct.Vec3f %wo, i64 1315423911)
  %h_wi = call i64 @hash_v3(%struct.Vec3f %wi, i64 2654435761)
  call void @lml_rng_set_sequence(ptr %rng, i64 %h_wo, i64 %h_wi)

  ; Sample transmission through entrance (top) for wo (Radiance)
  %uc0 = call float @rng_r(ptr %rng)
  %u0x = call float @rng_r(ptr %rng)
  %u0y = call float @rng_r(ptr %rng)
  %u0a = insertvalue %struct.Vec2f undef, float %u0x, 0
  %u0 = insertvalue %struct.Vec2f %u0a, float %u0y, 1
  %wos = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc0, %struct.Vec2f %u0, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0, i32 2)
  %wos_f = extractvalue %struct.BSDFSample %wos, 0
  %wos_wi = extractvalue %struct.BSDFSample %wos, 1
  %wos_pdf = extractvalue %struct.BSDFSample %wos, 2
  %wos_wiz = extractvalue %struct.Vec3f %wos_wi, 2
  %wos_blk = call i32 @pbrt_spec_is_black(<4 x float> %wos_f)
  %wos_ok0 = icmp eq i32 %wos_blk, 0
  %wos_ok1 = fcmp ogt float %wos_pdf, 0.0
  %wos_ok2 = fcmp one float %wos_wiz, 0.0
  %wos_ok01 = and i1 %wos_ok0, %wos_ok1
  %wos_ok = and i1 %wos_ok01, %wos_ok2
  br i1 %wos_ok, label %samp_wis, label %ret_init

ret_init:
  br label %finish_walk

samp_wis:
  ; Sample transmission through exit (top) for wi (Importance)
  %uc1 = call float @rng_r(ptr %rng)
  %u1x = call float @rng_r(ptr %rng)
  %u1y = call float @rng_r(ptr %rng)
  %u1a = insertvalue %struct.Vec2f undef, float %u1x, 0
  %u1 = insertvalue %struct.Vec2f %u1a, float %u1y, 1
  %wis = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wi, float %uc1, %struct.Vec2f %u1, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 1, i32 2)
  %wis_f = extractvalue %struct.BSDFSample %wis, 0
  %wis_wi = extractvalue %struct.BSDFSample %wis, 1
  %wis_pdf = extractvalue %struct.BSDFSample %wis, 2
  %wis_wiz = extractvalue %struct.Vec3f %wis_wi, 2
  %wis_blk = call i32 @pbrt_spec_is_black(<4 x float> %wis_f)
  %wis_ok0 = icmp eq i32 %wis_blk, 0
  %wis_ok1 = fcmp ogt float %wis_pdf, 0.0
  %wis_ok2 = fcmp one float %wis_wiz, 0.0
  %wis_ok01 = and i1 %wis_ok0, %wis_ok1
  %wis_ok = and i1 %wis_ok01, %wis_ok2
  br i1 %wis_ok, label %walk_init, label %ret_init

walk_init:
  ; beta = wos.f * |wos.wi.z| / wos.pdf
  %awos_z = call float @llvm.fabs.f32(float %wos_wiz)
  %b_sc = fdiv contract nsz float %awos_z, %wos_pdf
  %vb_sc = call <4 x float> @spec_splat(float %b_sc)
  %beta0 = fmul contract nsz <4 x float> %wos_f, %vb_sc

  %th_pos = fcmp ogt float %thickness, 0.0
  %th_cl = select i1 %th_pos, float %thickness, float 0.0
  %alb_blk = call i32 @pbrt_spec_is_black(<4 x float> %albedo)
  %has_alb0 = icmp eq i32 %alb_blk, 0
  %has_alb = and i1 %has_alb0, %th_pos

  ; Precompute -wis.wi and wis.f / wis.pdf
  %nwis_wi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wis_wi)
  %awis_z = call float @llvm.fabs.f32(float %wis_wiz)
  %inv_wisp = fdiv contract nsz float 1.0, %wis_pdf
  %v_iwisp = call <4 x float> @spec_splat(float %inv_wisp)
  %wis_f_over_p = fmul contract nsz <4 x float> %wis_f, %v_iwisp
  br label %loop

loop:
  %depth = phi i32 [ 0, %walk_init ], [ %depth_n, %med_cont ], [ %depth_n, %top_refl_ok ], [ %depth_n, %bot_next ]
  %f_acc = phi <4 x float> [ %f_init, %walk_init ], [ %f_med, %med_cont ], [ %f_acc, %top_refl_ok ], [ %f_bot_fin, %bot_next ]
  %beta = phi <4 x float> [ %beta0, %walk_init ], [ %beta_med, %med_cont ], [ %beta_tr, %top_refl_ok ], [ %beta_br, %bot_next ]
  %z = phi float [ %th_cl, %walk_init ], [ %z_med, %med_cont ], [ %z_if, %top_refl_ok ], [ %z_if, %bot_next ]
  %cur_top = phi i1 [ true, %walk_init ], [ %cur_top, %med_cont ], [ true, %top_refl_ok ], [ false, %bot_next ]
  %w = phi %struct.Vec3f [ %wos_wi, %walk_init ], [ %w_med, %med_cont ], [ %w_tr, %top_refl_ok ], [ %w_br, %bot_next ]
  %has_d0 = phi i1 [ false, %walk_init ], [ %has_d0, %med_cont ], [ %has_d0, %top_refl_ok ], [ %has_d0_b, %bot_next ]
  %d0_bp = phi float [ 0.0, %walk_init ], [ %d0_bp, %med_cont ], [ %d0_bp, %top_refl_ok ], [ %d0_bp_b, %bot_next ]

  %done = icmp sge i32 %depth, 10
  br i1 %done, label %walk_done, label %chk_rr

chk_rr:
  %depth_n = add i32 %depth, 1
  %gt3 = icmp sgt i32 %depth, 3
  %bmax = call float @spec4_max_c(<4 x float> %beta)
  %lt25 = fcmp olt float %bmax, 0.25
  %do_rr = and i1 %gt3, %lt25
  br i1 %do_rr, label %rr_step, label %media_step

rr_step:
  %q0 = fsub contract nsz float 1.0, %bmax
  %q = call float @clamp_nan_b(float %q0, float 0.0, float 1.0)
  %u_rr = call float @rng_r(ptr %rng)
  %kill = fcmp ult float %u_rr, %q
  br i1 %kill, label %walk_done, label %rr_surv

rr_surv:
  %omq = fsub contract nsz float 1.0, %q
  %omq_bad = fcmp ule float %omq, 0.0
  br i1 %omq_bad, label %walk_done, label %rr_surv_ok
rr_surv_ok:
  %iomq = fdiv contract nsz float 1.0, %omq
  %viomq = call <4 x float> @spec_splat(float %iomq)
  %beta_rr = fmul contract nsz <4 x float> %beta, %viomq
  br label %media_step

media_step:
  %beta_m0 = phi <4 x float> [ %beta, %chk_rr ], [ %beta_rr, %rr_surv_ok ]
  %wz = extractvalue %struct.Vec3f %w, 2
  br i1 %has_alb, label %med_scat, label %med_abs

med_abs:
  %at_top_abs = xor i1 %cur_top, true
  %z_abs = select i1 %at_top_abs, float %th_cl, float 0.0
  %tr_a = call float @layer_tr(float %th_cl, float %wz)
  %vtr_a = call <4 x float> @spec_splat(float %tr_a)
  %beta_abs = fmul contract nsz <4 x float> %beta_m0, %vtr_a
  br label %at_iface

med_scat:
  ; Sample exponential free flight dz = -log(1 - u) * |w.z| (sigma_t = 1)
  %u_exp = call float @rng_r(ptr %rng)
  %omu = fsub contract nsz float 1.0, %u_exp
  %lnu = call float @lml_logf(float %omu)
  %nlnu = fneg contract nsz float %lnu
  %awz = call float @llvm.fabs.f32(float %wz)
  %dz = fmul contract nsz float %nlnu, %awz
  %wz_pos = fcmp ogt float %wz, 0.0
  %zp_up = fadd contract nsz float %z, %dz
  %zp_dn = fsub contract nsz float %z, %dz
  %zp = select i1 %wz_pos, float %zp_up, float %zp_dn
  %eq_z = fcmp oeq float %zp, %z
  br i1 %eq_z, label %med_cont, label %med_chk_in

med_chk_in:
  %gt0 = fcmp ogt float %zp, 0.0
  %lt_th = fcmp olt float %zp, %th_cl
  %in_layer = and i1 %gt0, %lt_th
  br i1 %in_layer, label %med_vol_evt, label %med_clamp

med_vol_evt:
  ; NEE through top exit interface using wis (g=0 -> phase p = Inv4Pi)
  %nw_m = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w)
  %ct_m = call float @pbrt_vec3_dot(%struct.Vec3f %nw_m, %struct.Vec3f %nwis_wi)
  %ph_p = call float @pbrt_hg_p(float %ct_m, float 0.0)
  %wt_m_mis = call float @pbrt_power_heuristic(i32 1, float %wis_pdf, i32 1, float %ph_p)
  %wt_m = select i1 %top_spec, float 1.0, float %wt_m_mis
  %dz_ex = fsub contract nsz float %zp, %th_cl
  %tr_ex = call float @layer_tr(float %dz_ex, float %wis_wiz)
  %sc_m0 = fmul contract nsz float %ph_p, %wt_m
  %sc_m = fmul contract nsz float %sc_m0, %tr_ex
  %vsc_m = call <4 x float> @spec_splat(float %sc_m)
  %cm0 = fmul contract nsz <4 x float> %beta_m0, %albedo
  %cm1 = fmul contract nsz <4 x float> %cm0, %vsc_m
  %cm2 = fmul contract nsz <4 x float> %cm1, %wis_f_over_p
  %f_m1 = fadd contract nsz <4 x float> %f_acc, %cm2

  ; Sample HG phase function
  %upx = call float @rng_r(ptr %rng)
  %upy = call float @rng_r(ptr %rng)
  %upa = insertvalue %struct.Vec2f undef, float %upx, 0
  %up = insertvalue %struct.Vec2f %upa, float %upy, 1
  %ps_pdf = call float @pbrt_hg_sample(%struct.Vec3f %nw_m, float 0.0, %struct.Vec2f %up, ptr %ps_wi_a)
  %ps_wi = load %struct.Vec3f, ptr %ps_wi_a, align 4
  %ps_wiz = extractvalue %struct.Vec3f %ps_wi, 2
  %ps_ok0 = fcmp ogt float %ps_pdf, 0.0
  %ps_ok1 = fcmp one float %ps_wiz, 0.0
  %ps_ok = and i1 %ps_ok0, %ps_ok1
  br i1 %ps_ok, label %med_scat_ok, label %med_cont

med_scat_ok:
  %beta_ms = fmul contract nsz <4 x float> %beta_m0, %albedo
  ; Check exit NEE along ps_wi toward exitZ = thickness (w.z > 0)
  %head_up = fcmp ogt float %ps_wiz, 0.0
  %not_ts = xor i1 %top_spec, true
  %do_ex_m = and i1 %head_up, %not_ts
  br i1 %do_ex_m, label %med_ex_nee, label %med_cont

med_ex_nee:
  ; Fused dielectric f(nps_wi->wi, Radiance) == f(wi->nps_wi, Importance) + pdf(wi->nps_wi, Trans)
  %nps_wi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %ps_wi)
  %fex_m = call <4 x float> @dielectric_f_and_pdf_mode(%struct.Vec3f %wi, %struct.Vec3f %nps_wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 1, i32 2, ptr %ex_pdf_a)
  %fex_blk = call i32 @pbrt_spec_is_black(<4 x float> %fex_m)
  %fex_ok = icmp eq i32 %fex_blk, 0
  br i1 %fex_ok, label %med_ex_add, label %med_cont

med_ex_add:
  %ex_pdf_m = load float, ptr %ex_pdf_a, align 4
  %wt_m2 = call float @pbrt_power_heuristic(i32 1, float %ps_pdf, i32 1, float %ex_pdf_m)
  %tr_ex2 = call float @layer_tr(float %dz_ex, float %ps_wiz)
  %sc_m2 = fmul contract nsz float %tr_ex2, %wt_m2
  %vsc_m2 = call <4 x float> @spec_splat(float %sc_m2)
  %am0 = fmul contract nsz <4 x float> %beta_ms, %fex_m
  %am1 = fmul contract nsz <4 x float> %am0, %vsc_m2
  %f_m2 = fadd contract nsz <4 x float> %f_m1, %am1
  br label %med_cont

med_cont:
  %f_med = phi <4 x float> [ %f_acc, %med_scat ], [ %f_m1, %med_vol_evt ], [ %f_m1, %med_scat_ok ], [ %f_m1, %med_ex_nee ], [ %f_m2, %med_ex_add ]
  %beta_med = phi <4 x float> [ %beta_m0, %med_scat ], [ %beta_m0, %med_vol_evt ], [ %beta_ms, %med_scat_ok ], [ %beta_ms, %med_ex_nee ], [ %beta_ms, %med_ex_add ]
  %z_med = phi float [ %z, %med_scat ], [ %z, %med_vol_evt ], [ %zp, %med_scat_ok ], [ %zp, %med_ex_nee ], [ %zp, %med_ex_add ]
  %w_med = phi %struct.Vec3f [ %w, %med_scat ], [ %w, %med_vol_evt ], [ %ps_wi, %med_scat_ok ], [ %ps_wi, %med_ex_nee ], [ %ps_wi, %med_ex_add ]
  br label %loop

med_clamp:
  %z_cl = select i1 %wz_pos, float %th_cl, float 0.0
  br label %at_iface

at_iface:
  %z_if = phi float [ %z_abs, %med_abs ], [ %z_cl, %med_clamp ]
  %is_exit = phi i1 [ %at_top_abs, %med_abs ], [ %wz_pos, %med_clamp ]
  %beta_if = phi <4 x float> [ %beta_abs, %med_abs ], [ %beta_m0, %med_clamp ]
  %nw_if = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w)
  br i1 %is_exit, label %top_refl, label %bot_scat

top_refl:
  ; Reflection at exitInterface (top dielectric)
  %uc_tr = call float @rng_r(ptr %rng)
  %utx = call float @rng_r(ptr %rng)
  %uty = call float @rng_r(ptr %rng)
  %uta = insertvalue %struct.Vec2f undef, float %utx, 0
  %ut = insertvalue %struct.Vec2f %uta, float %uty, 1
  %bs_tr = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %nw_if, float %uc_tr, %struct.Vec2f %ut, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0, i32 1)
  %tr_f = extractvalue %struct.BSDFSample %bs_tr, 0
  %w_tr = extractvalue %struct.BSDFSample %bs_tr, 1
  %tr_pdf = extractvalue %struct.BSDFSample %bs_tr, 2
  %tr_wz = extractvalue %struct.Vec3f %w_tr, 2
  %tr_blk = call i32 @pbrt_spec_is_black(<4 x float> %tr_f)
  %tr_ok0 = icmp eq i32 %tr_blk, 0
  %tr_ok1 = fcmp ogt float %tr_pdf, 0.0
  %tr_ok2 = fcmp one float %tr_wz, 0.0
  %tr_ok01 = and i1 %tr_ok0, %tr_ok1
  %tr_ok = and i1 %tr_ok01, %tr_ok2
  br i1 %tr_ok, label %top_refl_ok, label %walk_done

top_refl_ok:
  %atr_z = call float @llvm.fabs.f32(float %tr_wz)
  %tr_sc = fdiv contract nsz float %atr_z, %tr_pdf
  %vtr_sc = call <4 x float> @spec_splat(float %tr_sc)
  %btr0 = fmul contract nsz <4 x float> %beta_if, %tr_f
  %beta_tr = fmul contract nsz <4 x float> %btr0, %vtr_sc
  br label %loop

bot_scat:
  ; Scattering at nonExitInterface (bottom Diffuse/Conductor)
  br i1 %bot_spec, label %bot_samp, label %bot_nee1

bot_nee1:
  ; Fused NEE along presampled wis direction (bottom_f + bottom_pdf in one call!)
  %bf1 = call <4 x float> @bottom_f_and_pdf(%struct.Vec3f %nw_if, %struct.Vec3f %nwis_wi, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot, ptr %bpdf_a)
  %bpdf1 = load float, ptr %bpdf_a, align 4
  %wt_b1_m = call float @pbrt_power_heuristic(i32 1, float %wis_pdf, i32 1, float %bpdf1)
  %wt_b1 = select i1 %top_spec, float 1.0, float %wt_b1_m
  %tr_b1 = call float @layer_tr(float %th_cl, float %wis_wiz)
  %sc_b1_0 = fmul contract nsz float %awis_z, %wt_b1
  %sc_b1 = fmul contract nsz float %sc_b1_0, %tr_b1
  %vsc_b1 = call <4 x float> @spec_splat(float %sc_b1)
  %cb0 = fmul contract nsz <4 x float> %beta_if, %bf1
  %cb1 = fmul contract nsz <4 x float> %cb0, %vsc_b1
  %cb2 = fmul contract nsz <4 x float> %cb1, %wis_f_over_p
  %f_b1 = fadd contract nsz <4 x float> %f_acc, %cb2
  ; Capture depth-0 bottom_pdf(-wos.wi, -wis.wi) for zero-cost smooth-top coated_pdf
  %is_d0 = icmp eq i32 %depth, 0
  %no_alb = xor i1 %has_alb, true
  %cap_d0 = and i1 %is_d0, %no_alb
  %has_d0_n1 = or i1 %has_d0, %cap_d0
  %d0_bp_n1 = select i1 %cap_d0, float %bpdf1, float %d0_bp
  br label %bot_samp

bot_samp:
  %f_after_b1 = phi <4 x float> [ %f_acc, %bot_scat ], [ %f_b1, %bot_nee1 ]
  %has_d0_b = phi i1 [ %has_d0, %bot_scat ], [ %has_d0_n1, %bot_nee1 ]
  %d0_bp_b = phi float [ %d0_bp, %bot_scat ], [ %d0_bp_n1, %bot_nee1 ]
  %uc_b = call float @rng_r(ptr %rng) ; match pbrt-v4 RNG stream
  %ubx = call float @rng_r(ptr %rng)
  %uby = call float @rng_r(ptr %rng)
  %uba = insertvalue %struct.Vec2f undef, float %ubx, 0
  %ub = insertvalue %struct.Vec2f %uba, float %uby, 1
  %bs_br = call %struct.BSDFSample @bottom_sample(%struct.Vec3f %nw_if, %struct.Vec2f %ub, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot)
  %br_f = extractvalue %struct.BSDFSample %bs_br, 0
  %w_br = extractvalue %struct.BSDFSample %bs_br, 1
  %br_pdf = extractvalue %struct.BSDFSample %bs_br, 2
  %br_wz = extractvalue %struct.Vec3f %w_br, 2
  %br_blk = call i32 @pbrt_spec_is_black(<4 x float> %br_f)
  %br_ok0 = icmp eq i32 %br_blk, 0
  %br_ok1 = fcmp ogt float %br_pdf, 0.0
  %br_ok2 = fcmp one float %br_wz, 0.0
  %br_ok01 = and i1 %br_ok0, %br_ok1
  %br_ok = and i1 %br_ok01, %br_ok2
  br i1 %br_ok, label %bot_samp_ok, label %walk_done_b1

bot_samp_ok:
  %abr_z = call float @llvm.fabs.f32(float %br_wz)
  %br_sc = fdiv contract nsz float %abr_z, %br_pdf
  %vbr_sc = call <4 x float> @spec_splat(float %br_sc)
  %bbr0 = fmul contract nsz <4 x float> %beta_if, %br_f
  %beta_br = fmul contract nsz <4 x float> %bbr0, %vbr_sc
  br i1 %top_spec, label %bot_next, label %bot_nee2

bot_nee2:
  ; Fused dielectric f(nw_br->wi, Radiance) == f(wi->nw_br, Importance) + pdf(wi->nw_br, Trans)
  %nw_br = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w_br)
  %fex_b = call <4 x float> @dielectric_f_and_pdf_mode(%struct.Vec3f %wi, %struct.Vec3f %nw_br, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 1, i32 2, ptr %ex_pdf_a)
  %fexb_blk = call i32 @pbrt_spec_is_black(<4 x float> %fex_b)
  %fexb_ok = icmp eq i32 %fexb_blk, 0
  br i1 %fexb_ok, label %bot_nee2_add, label %bot_next

bot_nee2_add:
  %expdf_b = load float, ptr %ex_pdf_a, align 4
  %wt_b2_m = call float @pbrt_power_heuristic(i32 1, float %br_pdf, i32 1, float %expdf_b)
  %wt_b2 = select i1 %bot_spec, float 1.0, float %wt_b2_m
  %tr_b2 = call float @layer_tr(float %th_cl, float %br_wz)
  %sc_b2 = fmul contract nsz float %tr_b2, %wt_b2
  %vsc_b2 = call <4 x float> @spec_splat(float %sc_b2)
  %cb2_0 = fmul contract nsz <4 x float> %beta_br, %fex_b
  %cb2_1 = fmul contract nsz <4 x float> %cb2_0, %vsc_b2
  %f_b2 = fadd contract nsz <4 x float> %f_after_b1, %cb2_1
  br label %bot_next

bot_next:
  %f_bot_fin = phi <4 x float> [ %f_after_b1, %bot_samp_ok ], [ %f_after_b1, %bot_nee2 ], [ %f_b2, %bot_nee2_add ]
  br label %loop

walk_done_b1:
  br label %finish_walk

walk_done:
  br label %finish_walk

finish_walk:
  %f_out = phi <4 x float> [ %f_init, %ret_init ], [ %f_after_b1, %walk_done_b1 ], [ %f_acc, %walk_done ]
  %both_ok_f = phi i1 [ false, %ret_init ], [ true, %walk_done_b1 ], [ true, %walk_done ]
  %has_d0_f = phi i1 [ false, %ret_init ], [ %has_d0_b, %walk_done_b1 ], [ %has_d0, %walk_done ]
  %d0_bp_f = phi float [ 0.0, %ret_init ], [ %d0_bp_b, %walk_done_b1 ], [ %d0_bp, %walk_done ]
  %wos_wi_f = phi %struct.Vec3f [ zeroinitializer, %ret_init ], [ %wos_wi, %walk_done_b1 ], [ %wos_wi, %walk_done ]
  %wis_wi_f = phi %struct.Vec3f [ zeroinitializer, %ret_init ], [ %wis_wi, %walk_done_b1 ], [ %wis_wi, %walk_done ]
  br i1 %want_pdf, label %calc_pdf, label %ret_f_only

ret_f_only:
  ret <4 x float> %f_out

calc_pdf:
  br i1 %top_spec, label %pdf_spec_top, label %pdf_rough_top

pdf_spec_top:
  ; Smooth dielectric top: refraction is 100% deterministic -> reuse wos/wis and depth-0 bottom_pdf!
  br i1 %both_ok_f, label %pdf_st_ok, label %pdf_finish
pdf_st_ok:
  br i1 %has_d0_f, label %pdf_st_cached, label %pdf_st_eval
pdf_st_cached:
  %sum_st_c = fadd contract nsz float %p_top, %d0_bp_f
  br label %pdf_finish
pdf_st_eval:
  br i1 %bot_spec, label %pdf_finish, label %pdf_st_bot
pdf_st_bot:
  %nwos_st = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wos_wi_f)
  %nwis_st = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wis_wi_f)
  %pr_st = call float @bottom_pdf(%struct.Vec3f %nwos_st, %struct.Vec3f %nwis_st, i32 %is_cond, %struct.TrowbridgeReitz %tr_bot)
  %sum_st_b = fadd contract nsz float %p_top, %pr_st
  br label %pdf_finish

pdf_rough_top:
  ; Independent RNG stream (hash(wi), hash(wo)) matching @coated_pdf for zero-bias MIS!
  call void @lml_rng_set_sequence(ptr %rng, i64 %h_wi, i64 %h_wo)
  %puc0 = call float @rng_r(ptr %rng)
  %pu0x = call float @rng_r(ptr %rng)
  %pu0y = call float @rng_r(ptr %rng)
  %pu0a = insertvalue %struct.Vec2f undef, float %pu0x, 0
  %pu0 = insertvalue %struct.Vec2f %pu0a, float %pu0y, 1
  %pwos = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %puc0, %struct.Vec2f %pu0, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0, i32 2)
  %puc1 = call float @rng_r(ptr %rng)
  %pu1x = call float @rng_r(ptr %rng)
  %pu1y = call float @rng_r(ptr %rng)
  %pu1a = insertvalue %struct.Vec2f undef, float %pu1x, 0
  %pu1 = insertvalue %struct.Vec2f %pu1a, float %pu1y, 1
  %pwis = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wi, float %puc1, %struct.Vec2f %pu1, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 1, i32 2)
  %pwos_p = extractvalue %struct.BSDFSample %pwos, 2
  %pwis_p = extractvalue %struct.BSDFSample %pwis, 2
  %pwos_ok = fcmp ogt float %pwos_p, 0.0
  %pwis_ok = fcmp ogt float %pwis_p, 0.0
  %pboth_ok = and i1 %pwos_ok, %pwis_ok
  br i1 %pboth_ok, label %pdf_rt_trt, label %pdf_finish

pdf_rt_trt:
  %pwos_wi = extractvalue %struct.BSDFSample %pwos, 1
  %pwis_wi = extractvalue %struct.BSDFSample %pwis, 1
  %pnwos = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %pwos_wi)
  %pnwis = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %pwis_wi)
  %puc2 = call float @rng_r(ptr %rng)
  %pu2x = call float @rng_r(ptr %rng)
  %pu2y = call float @rng_r(ptr %rng)
  %pu2a = insertvalue %struct.Vec2f undef, float %pu2x, 0
  %pu2 = insertvalue %struct.Vec2f %pu2a, float %pu2y, 1
  %pone4 = call <4 x float> @spec_splat(float 1.0)
  %prs = call %struct.BSDFSample @bottom_sample(%struct.Vec3f %pnwos, %struct.Vec2f %pu2, i32 %is_cond, <4 x float> %pone4, <4 x float> %pone4, %struct.TrowbridgeReitz %tr_bot)
  %prs_p = extractvalue %struct.BSDFSample %prs, 2
  %prs_ok = fcmp ogt float %prs_p, 0.0
  br i1 %prs_ok, label %pdf_rt_rs_ok, label %pdf_finish

pdf_rt_rs_ok:
  %prs_wi = extractvalue %struct.BSDFSample %prs, 1
  %pnrs = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %prs_wi)
  br i1 %bot_spec, label %pdf_rt_spec_bot, label %pdf_rt_mis

pdf_rt_spec_bot:
  %ppt_sb = call float @dielectric_pdf_flags(%struct.Vec3f %pnrs, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 3)
  %psum_sb = fadd contract nsz float %p_top, %ppt_sb
  br label %pdf_finish

pdf_rt_mis:
  %prPDF = call float @bottom_pdf(%struct.Vec3f %pnwos, %struct.Vec3f %pnwis, i32 %is_cond, %struct.TrowbridgeReitz %tr_bot)
  %pwt_r = call float @pbrt_power_heuristic(i32 1, float %pwis_p, i32 1, float %prPDF)
  %pt_r = fmul contract nsz float %pwt_r, %prPDF
  %ptPDF = call float @dielectric_pdf_flags(%struct.Vec3f %pnrs, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 3)
  %pwt_t = call float @pbrt_power_heuristic(i32 1, float %prs_p, i32 1, float %ptPDF)
  %pt_t = fmul contract nsz float %pwt_t, %ptPDF
  %ps0 = fadd contract nsz float %p_top, %pt_r
  %psum_m = fadd contract nsz float %ps0, %pt_t
  br label %pdf_finish

pdf_finish:
  %pdf_sum = phi float [ %p_top, %pdf_spec_top ], [ %sum_st_c, %pdf_st_cached ], [ %p_top, %pdf_st_eval ], [ %sum_st_b, %pdf_st_bot ], [ %p_top, %pdf_rough_top ], [ %p_top, %pdf_rt_trt ], [ %psum_sb, %pdf_rt_spec_bot ], [ %psum_m, %pdf_rt_mis ]
  ; Lerp(0.9, 1/(4*pi), pdfSum) = 0.1 * Inv4Pi + 0.9 * pdfSum
  %pc_base = fmul contract nsz float 0x3FB99999A0000000, 0x3FB45F3060000000
  %pdf_res = call contract nsz float @llvm.fmuladd.f32(float 0x3FECCCCCC0000000, float %pdf_sum, float %pc_base)
  store float %pdf_res, ptr %out_pdf, align 4
  ret <4 x float> %f_out
}

define internal <4 x float> @coated_f(%struct.Vec3f %wo_in, %struct.Vec3f %wi_in, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot, float %thickness, <4 x float> %albedo) nounwind alwaysinline {
entry:
  %r = call <4 x float> @coated_f_and_pdf(%struct.Vec3f %wo_in, %struct.Vec3f %wi_in, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot, float %thickness, <4 x float> %albedo, ptr null)
  ret <4 x float> %r
}

define internal float @coated_pdf(%struct.Vec3f %wo_in, %struct.Vec3f %wi_in, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 %is_cond, %struct.TrowbridgeReitz %tr_bot) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %woz0 = extractvalue %struct.Vec3f %wo_in, 2
  %flip = fcmp olt float %woz0, 0.0
  %nwo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wo_in)
  %nwi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_in)
  %wo = select i1 %flip, %struct.Vec3f %nwo, %struct.Vec3f %wo_in
  %wi = select i1 %flip, %struct.Vec3f %nwi, %struct.Vec3f %wi_in
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %pz = fmul float %woz, %wiz
  %same = fcmp ogt float %pz, 0.0
  br i1 %same, label %eval, label %ret0
ret0:
  ret float 0.0
eval:
  %h_wi = call i64 @hash_v3(%struct.Vec3f %wi, i64 2654435761)
  %h_wo = call i64 @hash_v3(%struct.Vec3f %wo, i64 1315423911)
  call void @lml_rng_set_sequence(ptr %rng, i64 %h_wi, i64 %h_wo)

  %p_top = call float @dielectric_pdf_flags(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 1)

  %uc0 = call float @rng_r(ptr %rng)
  %u0x = call float @rng_r(ptr %rng)
  %u0y = call float @rng_r(ptr %rng)
  %u0a = insertvalue %struct.Vec2f undef, float %u0x, 0
  %u0 = insertvalue %struct.Vec2f %u0a, float %u0y, 1
  %wos = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc0, %struct.Vec2f %u0, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0, i32 2)

  %uc1 = call float @rng_r(ptr %rng)
  %u1x = call float @rng_r(ptr %rng)
  %u1y = call float @rng_r(ptr %rng)
  %u1a = insertvalue %struct.Vec2f undef, float %u1x, 0
  %u1 = insertvalue %struct.Vec2f %u1a, float %u1y, 1
  %wis = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wi, float %uc1, %struct.Vec2f %u1, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 1, i32 2)

  %wos_p = extractvalue %struct.BSDFSample %wos, 2
  %wis_p = extractvalue %struct.BSDFSample %wis, 2
  %wos_ok = fcmp ogt float %wos_p, 0.0
  %wis_ok = fcmp ogt float %wis_p, 0.0
  %both_ok = and i1 %wos_ok, %wis_ok
  br i1 %both_ok, label %trt, label %finish

trt:
  %wos_wi = extractvalue %struct.BSDFSample %wos, 1
  %wis_wi = extractvalue %struct.BSDFSample %wis, 1
  %nwos = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wos_wi)
  %nwis = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wis_wi)

  %tsm = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr_top)
  %te1 = fcmp oeq float %eta_top, 1.0
  %top_spec = or i1 %tsm, %te1
  br i1 %top_spec, label %trt_spec_top, label %trt_rough_top

trt_spec_top:
  %pr_s = call float @bottom_pdf(%struct.Vec3f %nwos, %struct.Vec3f %nwis, i32 %is_cond, %struct.TrowbridgeReitz %tr_bot)
  %sum_s = fadd float %p_top, %pr_s
  br label %finish

trt_rough_top:
  %uc2 = call float @rng_r(ptr %rng)
  %u2x = call float @rng_r(ptr %rng)
  %u2y = call float @rng_r(ptr %rng)
  %u2a = insertvalue %struct.Vec2f undef, float %u2x, 0
  %u2 = insertvalue %struct.Vec2f %u2a, float %u2y, 1
  %one4 = call <4 x float> @spec_splat(float 1.0)
  %rs = call %struct.BSDFSample @bottom_sample(%struct.Vec3f %nwos, %struct.Vec2f %u2, i32 %is_cond, <4 x float> %one4, <4 x float> %one4, %struct.TrowbridgeReitz %tr_bot)
  %rs_p = extractvalue %struct.BSDFSample %rs, 2
  %rs_ok = fcmp ogt float %rs_p, 0.0
  br i1 %rs_ok, label %trt_rs_ok, label %finish

trt_rs_ok:
  %rs_wi = extractvalue %struct.BSDFSample %rs, 1
  %nrs = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rs_wi)
  %bsm = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr_bot)
  %cond_i = icmp ne i32 %is_cond, 0
  %bot_spec = and i1 %cond_i, %bsm
  br i1 %bot_spec, label %trt_spec_bot, label %trt_mis

trt_spec_bot:
  %pt_sb = call float @dielectric_pdf_flags(%struct.Vec3f %nrs, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 3)
  %sum_sb = fadd float %p_top, %pt_sb
  br label %finish

trt_mis:
  %rPDF = call float @bottom_pdf(%struct.Vec3f %nwos, %struct.Vec3f %nwis, i32 %is_cond, %struct.TrowbridgeReitz %tr_bot)
  %wt_r = call float @pbrt_power_heuristic(i32 1, float %wis_p, i32 1, float %rPDF)
  %t_r = fmul float %wt_r, %rPDF
  %tPDF = call float @dielectric_pdf_flags(%struct.Vec3f %nrs, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 3)
  %wt_t = call float @pbrt_power_heuristic(i32 1, float %rs_p, i32 1, float %tPDF)
  %t_t = fmul float %wt_t, %tPDF
  %s0 = fadd float %p_top, %t_r
  %sum_m = fadd float %s0, %t_t
  br label %finish

finish:
  %pdf_sum = phi float [ %p_top, %eval ], [ %p_top, %trt_rough_top ], [ %sum_s, %trt_spec_top ], [ %sum_sb, %trt_spec_bot ], [ %sum_m, %trt_mis ]
  ; Lerp(0.9, 1/(4*pi), pdfSum) = 0.1 * Inv4Pi + 0.9 * pdfSum
  %c_base = fmul float 0x3FB99999A0000000, 0x3FB45F3060000000 ; 0.1 * Inv4Pi
  %res = call float @llvm.fmuladd.f32(float 0x3FECCCCCC0000000, float %pdf_sum, float %c_base)
  ret float %res
}

define internal %struct.BSDFSample @coated_sample(%struct.Vec3f %wo_in, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot, float %thickness, <4 x float> %albedo) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %ps_wi_a = alloca %struct.Vec3f, align 4

  %woz0 = extractvalue %struct.Vec3f %wo_in, 2
  %flip = fcmp olt float %woz0, 0.0
  %nwo = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wo_in)
  %wo = select i1 %flip, %struct.Vec3f %nwo, %struct.Vec3f %wo_in

  ; Sample entrance interface (top dielectric)
  %bs0 = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0, i32 3)
  %f0 = extractvalue %struct.BSDFSample %bs0, 0
  %w0 = extractvalue %struct.BSDFSample %bs0, 1
  %p0 = extractvalue %struct.BSDFSample %bs0, 2
  %fl0 = extractvalue %struct.BSDFSample %bs0, 3
  %w0z = extractvalue %struct.Vec3f %w0, 2
  %f0_blk = call i32 @pbrt_spec_is_black(<4 x float> %f0)
  %ok0_a = icmp eq i32 %f0_blk, 0
  %ok0_b = fcmp ogt float %p0, 0.0
  %ok0_c = fcmp one float %w0z, 0.0
  %ok0_ab = and i1 %ok0_a, %ok0_b
  %ok0 = and i1 %ok0_ab, %ok0_c
  br i1 %ok0, label %chk_top_refl, label %fail

chk_top_refl:
  %r_bit = and i32 %fl0, 1
  %is_r0 = icmp ne i32 %r_bit, 0
  br i1 %is_r0, label %ret_top_refl, label %enter_layer

ret_top_refl:
  %nw0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w0)
  %wi_r_ret = select i1 %flip, %struct.Vec3f %nw0, %struct.Vec3f %w0
  ; Set bit 3 (8) = pdfIsProportional
  %fl_r_ret = or i32 %fl0, 8
  %rr0 = insertvalue %struct.BSDFSample %bs0, %struct.Vec3f %wi_r_ret, 1
  %rr1 = insertvalue %struct.BSDFSample %rr0, i32 %fl_r_ret, 3
  ret %struct.BSDFSample %rr1

enter_layer:
  %sp0_b = and i32 %fl0, 4
  %spec0 = icmp ne i32 %sp0_b, 0
  ; Seed RNG from (wo) and (uc, u)
  %h_wo = call i64 @hash_v3(%struct.Vec3f %wo, i64 1315423911)
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %uv3 = call %struct.Vec3f @pbrt_vec3_make(float %uc, float %ux, float %uy)
  %h_u = call i64 @hash_v3(%struct.Vec3f %uv3, i64 2654435761)
  call void @lml_rng_set_sequence(ptr %rng, i64 %h_wo, i64 %h_u)

  %aw0z = call float @llvm.fabs.f32(float %w0z)
  %vaw0z = call <4 x float> @spec_splat(float %aw0z)
  %f_start = fmul <4 x float> %f0, %vaw0z
  %th_pos = fcmp ogt float %thickness, 0.0
  %th_cl = select i1 %th_pos, float %thickness, float 0.0
  %alb_blk = call i32 @pbrt_spec_is_black(<4 x float> %albedo)
  %has_alb0 = icmp eq i32 %alb_blk, 0
  %has_alb = and i1 %has_alb0, %th_pos
  br label %loop

loop:
  %depth = phi i32 [ 0, %enter_layer ], [ %depth_n, %med_scat_next ], [ %depth_n, %if_refl ]
  %f_cur = phi <4 x float> [ %f_start, %enter_layer ], [ %f_ms, %med_scat_next ], [ %f_if_r, %if_refl ]
  %pdf_cur = phi float [ %p0, %enter_layer ], [ %pdf_ms, %med_scat_next ], [ %pdf_if, %if_refl ]
  %z = phi float [ %th_cl, %enter_layer ], [ %zp, %med_scat_next ], [ %z_if, %if_refl ]
  %cur_top = phi i1 [ true, %enter_layer ], [ %cur_top, %med_scat_next ], [ %at_top_if, %if_refl ]
  %w = phi %struct.Vec3f [ %w0, %enter_layer ], [ %ps_wi, %med_scat_next ], [ %bs_w, %if_refl ]
  %spec_p = phi i1 [ %spec0, %enter_layer ], [ false, %med_scat_next ], [ %spec_if, %if_refl ]

  %done = icmp sge i32 %depth, 10
  %pdf_bad = fcmp ule float %pdf_cur, 0.0
  %stop_l = or i1 %done, %pdf_bad
  br i1 %stop_l, label %fail, label %chk_rr

chk_rr:
  %depth_n = add nuw nsw i32 %depth, 1
  %gt3 = icmp sgt i32 %depth, 3
  %gt3_exp = call i1 @llvm.expect.i1(i1 %gt3, i1 false)
  br i1 %gt3_exp, label %chk_rr_val, label %chk_wz

chk_rr_val:
  %fmax = call float @spec4_max_c(<4 x float> %f_cur)
  %rrb = fdiv contract nsz float %fmax, %pdf_cur
  %lt25 = fcmp olt float %rrb, 0.25
  br i1 %lt25, label %rr_step, label %chk_wz

rr_step:
  %q0 = fsub float 1.0, %rrb
  %q = call float @clamp_nan_b(float %q0, float 0.0, float 1.0)
  %u_rr = call float @rng_r(ptr %rng)
  %kill = fcmp ult float %u_rr, %q
  br i1 %kill, label %fail, label %rr_surv

rr_surv:
  %omq = fsub float 1.0, %q
  %omq_bad = fcmp ule float %omq, 0.0
  br i1 %omq_bad, label %fail, label %rr_surv_ok
rr_surv_ok:
  %pdf_rr = fmul float %pdf_cur, %omq
  br label %chk_wz

chk_wz:
  %pdf_m0 = phi float [ %pdf_cur, %chk_rr ], [ %pdf_cur, %chk_rr_val ], [ %pdf_rr, %rr_surv_ok ]
  %wz = extractvalue %struct.Vec3f %w, 2
  %wz_z = fcmp ueq float %wz, 0.0
  br i1 %wz_z, label %fail, label %media_step

media_step:
  br i1 %has_alb, label %med_scat, label %med_abs

med_abs:
  %at_top_abs = xor i1 %cur_top, true
  %z_abs = select i1 %at_top_abs, float %th_cl, float 0.0
  %tr_a = call float @layer_tr(float %th_cl, float %wz)
  %vtr_a = call <4 x float> @spec_splat(float %tr_a)
  %f_abs = fmul <4 x float> %f_cur, %vtr_a
  br label %at_iface

med_scat:
  %u_exp = call float @rng_r(ptr %rng)
  %omu = fsub float 1.0, %u_exp
  %lnu = call float @lml_logf(float %omu)
  %nlnu = fneg float %lnu
  %awz = call float @llvm.fabs.f32(float %wz)
  %dz = fmul float %nlnu, %awz
  %wz_pos = fcmp ogt float %wz, 0.0
  %zp_up = fadd float %z, %dz
  %zp_dn = fsub float %z, %dz
  %zp = select i1 %wz_pos, float %zp_up, float %zp_dn
  %eq_z = fcmp oeq float %zp, %z
  br i1 %eq_z, label %fail, label %med_chk_in

med_chk_in:
  %gt0 = fcmp ogt float %zp, 0.0
  %lt_th = fcmp olt float %zp, %th_cl
  %in_l = and i1 %gt0, %lt_th
  br i1 %in_l, label %med_evt, label %med_clamp

med_evt:
  %nw_m = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w)
  %upx = call float @rng_r(ptr %rng)
  %upy = call float @rng_r(ptr %rng)
  %upa = insertvalue %struct.Vec2f undef, float %upx, 0
  %up = insertvalue %struct.Vec2f %upa, float %upy, 1
  %ps_pdf = call float @pbrt_hg_sample(%struct.Vec3f %nw_m, float 0.0, %struct.Vec2f %up, ptr %ps_wi_a)
  %ps_wi = load %struct.Vec3f, ptr %ps_wi_a, align 4
  %ps_wiz = extractvalue %struct.Vec3f %ps_wi, 2
  %ps_ok0 = fcmp ogt float %ps_pdf, 0.0
  %ps_ok1 = fcmp one float %ps_wiz, 0.0
  %ps_ok = and i1 %ps_ok0, %ps_ok1
  br i1 %ps_ok, label %med_scat_next, label %fail

med_scat_next:
  %vpsp = call <4 x float> @spec_splat(float %ps_pdf)
  %fm0 = fmul <4 x float> %f_cur, %albedo
  %f_ms = fmul <4 x float> %fm0, %vpsp
  %pdf_ms = fmul float %pdf_m0, %ps_pdf
  br label %loop

med_clamp:
  %z_cl = select i1 %wz_pos, float %th_cl, float 0.0
  br label %at_iface

at_iface:
  %z_if = phi float [ %z_abs, %med_abs ], [ %z_cl, %med_clamp ]
  %at_top_if = phi i1 [ %at_top_abs, %med_abs ], [ %wz_pos, %med_clamp ]
  %f_if0 = phi <4 x float> [ %f_abs, %med_abs ], [ %f_cur, %med_clamp ]
  %nw_if = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %w)
  %uc_if = call float @rng_r(ptr %rng)
  %uix = call float @rng_r(ptr %rng)
  %uiy = call float @rng_r(ptr %rng)
  %uia = insertvalue %struct.Vec2f undef, float %uix, 0
  %ui = insertvalue %struct.Vec2f %uia, float %uiy, 1
  br i1 %at_top_if, label %samp_top, label %samp_bot

samp_bot:
  %bs_b = call %struct.BSDFSample @bottom_sample(%struct.Vec3f %nw_if, %struct.Vec2f %ui, i32 %is_cond, <4 x float> %base_a, <4 x float> %base_b, %struct.TrowbridgeReitz %tr_bot)
  br label %if_done

samp_top:
  %bs_t = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %nw_if, float %uc_if, %struct.Vec2f %ui, %struct.TrowbridgeReitz %tr_top, float %eta_top, i32 0, i32 3)
  br label %if_done

if_done:
  %bs_if = phi %struct.BSDFSample [ %bs_b, %samp_bot ], [ %bs_t, %samp_top ]
  %bs_f = extractvalue %struct.BSDFSample %bs_if, 0
  %bs_w = extractvalue %struct.BSDFSample %bs_if, 1
  %bs_p = extractvalue %struct.BSDFSample %bs_if, 2
  %bs_fl = extractvalue %struct.BSDFSample %bs_if, 3
  %bs_wz = extractvalue %struct.Vec3f %bs_w, 2
  %bs_blk = call i32 @pbrt_spec_is_black(<4 x float> %bs_f)
  %bs_ok0 = icmp eq i32 %bs_blk, 0
  %bs_ok1 = fcmp ogt float %bs_p, 0.0
  %bs_ok2 = fcmp one float %bs_wz, 0.0
  %bs_ok01 = and i1 %bs_ok0, %bs_ok1
  %bs_ok = and i1 %bs_ok01, %bs_ok2
  br i1 %bs_ok, label %if_ok, label %fail

if_ok:
  %f_if = fmul <4 x float> %f_if0, %bs_f
  %pdf_if = fmul float %pdf_m0, %bs_p
  %sp_if_b = and i32 %bs_fl, 4
  %is_sp_if = icmp ne i32 %sp_if_b, 0
  %spec_if = and i1 %spec_p, %is_sp_if
  %tr_if_b = and i32 %bs_fl, 2
  %is_exit_tr = icmp ne i32 %tr_if_b, 0
  br i1 %is_exit_tr, label %exit_layer, label %if_refl

exit_layer:
  %woz_f = extractvalue %struct.Vec3f %wo, 2
  %sh_ex = fmul float %woz_f, %bs_wz
  %same_ex = fcmp ogt float %sh_ex, 0.0
  %fl_rt = select i1 %same_ex, i32 1, i32 2
  %fl_sp = select i1 %spec_if, i32 4, i32 0
  %fl_e0 = or i32 %fl_rt, %fl_sp
  %fl_e = or i32 %fl_e0, 8 ; pdfIsProportional = true
  %nbs_w = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %bs_w)
  %w_ret = select i1 %flip, %struct.Vec3f %nbs_w, %struct.Vec3f %bs_w
  %r0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_if, 0
  %r1 = insertvalue %struct.BSDFSample %r0, %struct.Vec3f %w_ret, 1
  %r2 = insertvalue %struct.BSDFSample %r1, float %pdf_if, 2
  %r3 = insertvalue %struct.BSDFSample %r2, i32 %fl_e, 3
  %r4 = insertvalue %struct.BSDFSample %r3, float 1.0, 4
  ret %struct.BSDFSample %r4

if_refl:
  %abswz = call float @llvm.fabs.f32(float %bs_wz)
  %vabswz = call <4 x float> @spec_splat(float %abswz)
  %f_if_r = fmul <4 x float> %f_if, %vabswz
  br label %loop

fail:
  ret %struct.BSDFSample zeroinitializer
}

; ============================================================================
; Frame::FromXZ + HairBxDF (exact pbrt-v4 Marschner/Chiang fiber scattering)
; + ThinDielectricBxDF
; ============================================================================

define internal %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns) nounwind {
entry:
  %l2x = call float @pbrt_vec3_len_sq(%struct.Vec3f %dpdu)
  %ok_x = fcmp ogt float %l2x, 0x3D71979980000000 ; 1e-12
  br i1 %ok_x, label %try_xz, label %fb
try_xz:
  %xn = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dpdu)
  %y0 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %ns, %struct.Vec3f %xn)
  %l2y = call float @pbrt_vec3_len_sq(%struct.Vec3f %y0)
  %ok_y = fcmp ogt float %l2y, 0x3D71979980000000
  br i1 %ok_y, label %build, label %fb
build:
  %y = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %y0)
  %x = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %y, %struct.Vec3f %ns)
  %f0 = insertvalue %struct.Frame undef, %struct.Vec3f %x, 0
  %f1 = insertvalue %struct.Frame %f0, %struct.Vec3f %y, 1
  %f2 = insertvalue %struct.Frame %f1, %struct.Vec3f %ns, 2
  ret %struct.Frame %f2
fb:
  %fr = call %struct.Frame @pbrt_frame_from_z(%struct.Vec3f %ns)
  ret %struct.Frame %fr
}

define internal float @hair_i0(float %x) nounwind memory(none) alwaysinline {
entry:
  ; Unrolled 10-term Horner polynomial: sum_{i=0}^{9} (x^2)^i / (4^i * (i!)^2)
  %x2 = fmul contract nsz float %x, %x
  %p8 = call contract nsz float @llvm.fmuladd.f32(float %x2, float 0x3C80B31320000000, float 0x3D0522A440000000)
  %p7 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p8, float 0x3D8522A440000000)
  %p6 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p7, float 0x3E002E85C0000000)
  %p5 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p6, float 0x3E72345680000000)
  %p4 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p5, float 0x3EDC71C720000000)
  %p3 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p4, float 0x3F3C71C720000000)
  %p2 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p3, float 0x3F90000000000000)
  %p1 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p2, float 0.25)
  %p0 = call contract nsz float @llvm.fmuladd.f32(float %x2, float %p1, float 1.0)
  ret float %p0
}

define internal float @hair_log_i0(float %x) nounwind memory(none) {
entry:
  %gt12 = fcmp ogt float %x, 12.0
  br i1 %gt12, label %asym, label %exact
asym:
  %inv_x = fdiv contract nsz float 1.0, %x
  %l_ix = call float @lml_logf(float %inv_x)
  %inv_8x = fmul contract nsz float 0.125, %inv_x
  %s0 = fsub contract nsz float %l_ix, 0x3FFD67F1C0000000 ; -ln(2*pi)
  %s1 = fadd contract nsz float %s0, %inv_8x
  %res_a = call contract nsz float @llvm.fmuladd.f32(float 0.5, float %s1, float %x)
  ret float %res_a
exact:
  %v = call float @hair_i0(float %x)
  %res_e = call float @lml_logf(float %v)
  ret float %res_e
}

; Precompute per-lobe hair_mp constants (inv_v, mp_c, is_small) once per material/setup
define internal void @hair_mp_prep(float %v_in, ptr noalias captures(none) %out_inv_v, ptr noalias captures(none) %out_c, ptr noalias captures(none) %out_small) nounwind {
entry:
  %v_bad = fcmp ule float %v_in, 0.0
  br i1 %v_bad, label %ret0, label %go
ret0:
  store float 0.0, ptr %out_inv_v, align 4
  store float 0.0, ptr %out_c, align 4
  store i8 0, ptr %out_small, align 1
  ret void
go:
  %v = call float @clamp_nan_b(float %v_in, float 0x3EE4F8B580000000, float 100.0)
  %inv_v = fdiv contract nsz float 1.0, %v
  store float %inv_v, ptr %out_inv_v, align 4
  %small_v = fcmp ole float %v, 0x3FB99999A0000000 ; 0.1
  br i1 %small_v, label %small, label %large
small:
  %v2 = fmul contract nsz float 2.0, %v
  %iv2 = fdiv contract nsz float 1.0, %v2
  %lv2 = call float @lml_logf(float %iv2)
  %c0 = fadd contract nsz float 0x3FE62DE000000000, %lv2 ; 0.6931 + log(1/(2*v))
  %c_s = fsub contract nsz float %c0, %inv_v
  store float %c_s, ptr %out_c, align 4
  store i8 1, ptr %out_small, align 1
  ret void
large:
  %e_p = call float @lml_expf(float %inv_v)
  %ep_ok = fcmp ogt float %e_p, 0.0
  br i1 %ep_ok, label %large_ok, label %large_zero
large_zero:
  store float 0.0, ptr %out_c, align 4
  store i8 0, ptr %out_small, align 1
  ret void
large_ok:
  %e_m = fdiv contract nsz float 1.0, %e_p
  %sh_raw = fsub contract nsz float %e_p, %e_m
  %den = fmul contract nsz float %sh_raw, %v
  %den_ok = fcmp ogt float %den, 0.0
  %inv_d = fdiv contract nsz float 1.0, %den
  %c_l = select i1 %den_ok, float %inv_d, float 0.0
  store float %c_l, ptr %out_c, align 4
  store i8 0, ptr %out_small, align 1
  ret void
}

define internal float @hair_logistic(float %x, float %s_in) nounwind memory(none) alwaysinline {
entry:
  %s = call float @clamp_nan_b(float %s_in, float 0x3EE4F8B580000000, float 100.0)
  %ax = call float @llvm.fabs.f32(float %x)
  %nax = fneg contract nsz float %ax
  %arg = fdiv contract nsz float %nax, %s
  ; Skip expf when arg < -88.0 (exp(-88) < 1e-38 underflows to 0)
  %under = fcmp olt float %arg, -88.0
  br i1 %under, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %e = call float @lml_expf(float %arg)
  %ope = fadd contract nsz float 1.0, %e
  %ope2 = fmul contract nsz float %ope, %ope
  %den = fmul contract nsz float %s, %ope2
  %den_ok = fcmp ogt float %den, 0.0
  %r0 = fdiv contract nsz float %e, %den
  %r = select i1 %den_ok, float %r0, float 0.0
  ret float %r
}

; Precomputed 1 / (LogisticCDF(+pi, s) - LogisticCDF(-pi, s)) = (1 + e) / (1 - e), e = exp(-pi / s)
define internal float @hair_logistic_inv_norm(float %s_in) nounwind memory(none) alwaysinline {
entry:
  %s = call float @clamp_nan_b(float %s_in, float 0x3EE4F8B580000000, float 100.0)
  %arg = fdiv contract nsz float 0xC00921FB60000000, %s
  %e = call float @lml_expf(float %arg)
  %num = fadd contract nsz float 1.0, %e
  %den = fsub contract nsz float 1.0, %e
  %den_ok = fcmp ogt float %den, 0x3EB0C6F7A0000000
  %r0 = fdiv contract nsz float %num, %den
  %r = select i1 %den_ok, float %r0, float 1.0
  ret float %r
}

define internal float @hair_sample_trimmed_logistic_e(float %u_in, float %s_in, float %e) nounwind memory(none) alwaysinline {
entry:
  %s = call float @clamp_nan_b(float %s_in, float 0x3EE4F8B580000000, float 100.0)
  %ope = fadd contract nsz float 1.0, %e
  %cb = fdiv contract nsz float 1.0, %ope
  %ca = fmul contract nsz float %e, %cb
  %u0 = call float @lml_lerpf(float %u_in, float %ca, float %cb)
  %u = call float @clamp_nan_b(float %u0, float 0x3EB0C6F7A0000000, float 0x3FEFFF2E40000000)
  %inv_u = fdiv contract nsz float 1.0, %u
  %arg = fsub contract nsz float %inv_u, 1.0
  %lg = call float @lml_logf(float %arg)
  %ns = fneg contract nsz float %s
  %x0 = fmul contract nsz float %ns, %lg
  %x = call float @clamp_nan_b(float %x0, float 0xC00921FB60000000, float 0x400921FB60000000)
  ret float %x
}

define internal float @hair_sample_trimmed_logistic(float %u_in, float %s_in) nounwind memory(none) {
entry:
  %s = call float @clamp_nan_b(float %s_in, float 0x3EE4F8B580000000, float 100.0)
  %arg_e = fdiv contract nsz float 0xC00921FB60000000, %s
  %e = call float @lml_expf(float %arg_e)
  %x = call float @hair_sample_trimmed_logistic_e(float %u_in, float %s, float %e)
  ret float %x
}

define internal float @hair_phi(i32 %p, float %go, float %gt) nounwind memory(none) alwaysinline {
entry:
  %pf = sitofp i32 %p to float
  %p2 = fmul contract nsz float 2.0, %pf
  %a = fmul contract nsz float %p2, %gt
  %b = fmul contract nsz float 2.0, %go
  %c = fsub contract nsz float %a, %b
  %r = call contract nsz float @llvm.fmuladd.f32(float %pf, float 0x400921FB60000000, float %c)
  ret float %r
}

define internal float @hair_np(float %phi, i32 %p, float %s, float %inv_norm, float %go, float %gt) nounwind memory(none) alwaysinline {
entry:
  %phip = call float @hair_phi(i32 %p, float %go, float %gt)
  %dp0 = fsub contract nsz float %phi, %phip
  %adp = call float @llvm.fabs.f32(float %dp0)
  %fin = fcmp olt float %adp, 0x7FF0000000000000
  br i1 %fin, label %reduce, label %ret0
ret0:
  ret float 0.0
reduce:
  ; O(1) reduction of dp0 to [-pi, pi] using llvm.floor.f32 (no unbounded while loop)
  %shifted = fadd contract nsz float %dp0, 0x400921FB60000000 ; dp0 + pi
  %turns = fmul contract nsz float %shifted, 0x3FC45F3060000000 ; / (2*pi)
  %k = call float @llvm.floor.f32(float %turns)
  %k2pi = fmul contract nsz float %k, 0x401921FB60000000 ; k * 2*pi
  %d_raw = fsub contract nsz float %dp0, %k2pi
  %d_cl = call float @clamp_nan_b(float %d_raw, float 0xC00921FB60000000, float 0x400921FB60000000)
  %num = call float @hair_logistic(float %d_cl, float %s)
  %r = fmul contract nsz float %num, %inv_norm
  ret float %r
}

; Vectorized 4-lobe Bessel I0 polynomial for HairBxDF (10-term Horner in <4 x float>)
define internal <4 x float> @hair_i0_4(<4 x float> %x) nounwind memory(none) alwaysinline {
entry:
  %x2 = fmul contract nsz <4 x float> %x, %x
  %p8 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> <float 0x3C80B31320000000, float 0x3C80B31320000000, float 0x3C80B31320000000, float 0x3C80B31320000000>, <4 x float> <float 0x3D0522A440000000, float 0x3D0522A440000000, float 0x3D0522A440000000, float 0x3D0522A440000000>)
  %p7 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p8, <4 x float> <float 0x3D8522A440000000, float 0x3D8522A440000000, float 0x3D8522A440000000, float 0x3D8522A440000000>)
  %p6 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p7, <4 x float> <float 0x3E002E85C0000000, float 0x3E002E85C0000000, float 0x3E002E85C0000000, float 0x3E002E85C0000000>)
  %p5 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p6, <4 x float> <float 0x3E72345680000000, float 0x3E72345680000000, float 0x3E72345680000000, float 0x3E72345680000000>)
  %p4 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p5, <4 x float> <float 0x3EDC71C720000000, float 0x3EDC71C720000000, float 0x3EDC71C720000000, float 0x3EDC71C720000000>)
  %p3 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p4, <4 x float> <float 0x3F3C71C720000000, float 0x3F3C71C720000000, float 0x3F3C71C720000000, float 0x3F3C71C720000000>)
  %p2 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p3, <4 x float> <float 0x3F90000000000000, float 0x3F90000000000000, float 0x3F90000000000000, float 0x3F90000000000000>)
  %p1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p2, <4 x float> <float 0.25, float 0.25, float 0.25, float 0.25>)
  %p0 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %x2, <4 x float> %p1, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>)
  ret <4 x float> %p0
}

; Vectorized 4-lobe longitudinal scattering Mp[0..3] in a single <4 x float> pass
define internal <4 x float> @hair_mp4_fast(float %cti, <4 x float> %ctp4, float %sti, <4 x float> %stp4, <4 x float> %inv_v4, <4 x float> %mpc4, <4 x i1> %sm4) nounwind memory(none) alwaysinline {
entry:
  %vcti = call <4 x float> @spec_splat(float %cti)
  %vsti = call <4 x float> @spec_splat(float %sti)
  %cc = fmul contract nsz <4 x float> %vcti, %ctp4
  %ss = fmul contract nsz <4 x float> %vsti, %stp4
  %a4 = fmul contract nsz <4 x float> %cc, %inv_v4
  %b4 = fmul contract nsz <4 x float> %ss, %inv_v4
  %gt12 = fcmp ogt <4 x float> %a4, <float 12.0, float 12.0, float 12.0, float 12.0>
  %a_poly = select <4 x i1> %gt12, <4 x float> <float 12.0, float 12.0, float 12.0, float 12.0>, <4 x float> %a4
  %i0_4 = call <4 x float> @hair_i0_4(<4 x float> %a_poly)
  %a_safe = select <4 x i1> %gt12, <4 x float> %a4, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>
  %inv_a = fdiv contract nsz <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %a_safe
  %log_in = select <4 x i1> %gt12, <4 x float> %inv_a, <4 x float> %i0_4
  %lg4 = call <4 x float> @hair_fast_log4f(<4 x float> %log_in)
  %inv_8a = fmul contract nsz <4 x float> <float 0.125, float 0.125, float 0.125, float 0.125>, %inv_a
  %s0 = fsub contract nsz <4 x float> %lg4, <float 0x3FFD67F1C0000000, float 0x3FFD67F1C0000000, float 0x3FFD67F1C0000000, float 0x3FFD67F1C0000000>
  %s1 = fadd contract nsz <4 x float> %s0, %inv_8a
  %asym = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> <float 0.5, float 0.5, float 0.5, float 0.5>, <4 x float> %s1, <4 x float> %a4)
  %log_i0 = select <4 x i1> %gt12, <4 x float> %asym, <4 x float> %lg4
  %arg_s0 = fsub contract nsz <4 x float> %log_i0, %b4
  %arg_s = fadd contract nsz <4 x float> %arg_s0, %mpc4
  %arg_l = fneg contract nsz <4 x float> %b4
  %arg = select <4 x i1> %sm4, <4 x float> %arg_s, <4 x float> %arg_l
  %under = fcmp olt <4 x float> %arg, <float -88.0, float -88.0, float -88.0, float -88.0>
  %arg_c = select <4 x i1> %under, <4 x float> <float -88.0, float -88.0, float -88.0, float -88.0>, <4 x float> %arg
  %e4_raw = call <4 x float> @lml_fast_exp4f(<4 x float> %arg_c)
  %e4 = select <4 x i1> %under, <4 x float> zeroinitializer, <4 x float> %e4_raw
  %el_num = fmul contract nsz <4 x float> %e4, %i0_4
  %res_l = fmul contract nsz <4 x float> %el_num, %mpc4
  %res = select <4 x i1> %sm4, <4 x float> %e4, <4 x float> %res_l
  ret <4 x float> %res
}

; Vectorized 4-lobe azimuthal scattering Np[0..2] + 1/(2*pi) for lobe 3 in one <4 x float> pass
define internal <4 x float> @hair_np4_fast(float %phi, float %inv_s, float %inv_norm_over_s, float %go, float %gt) nounwind memory(none) alwaysinline {
entry:
  %step = call contract nsz float @llvm.fmuladd.f32(float 2.0, float %gt, float 0x400921FB60000000)
  %neg2go = fmul contract nsz float -2.0, %go
  %vstep = call <4 x float> @spec_splat(float %step)
  %vn2go = call <4 x float> @spec_splat(float %neg2go)
  %phip4 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> <float 0.0, float 1.0, float 2.0, float 0.0>, <4 x float> %vstep, <4 x float> %vn2go)
  %vphi = call <4 x float> @spec_splat(float %phi)
  %dp0 = fsub contract nsz <4 x float> %vphi, %phip4
  %adp = call <4 x float> @llvm.fabs.v4f32(<4 x float> %dp0)
  %fin4 = fcmp olt <4 x float> %adp, <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>
  %dp_s = select <4 x i1> %fin4, <4 x float> %dp0, <4 x float> zeroinitializer
  %shifted = fadd contract nsz <4 x float> %dp_s, <float 0x400921FB60000000, float 0x400921FB60000000, float 0x400921FB60000000, float 0x400921FB60000000>
  %turns = fmul contract nsz <4 x float> %shifted, <float 0x3FC45F3060000000, float 0x3FC45F3060000000, float 0x3FC45F3060000000, float 0x3FC45F3060000000>
  %k = call <4 x float> @llvm.floor.v4f32(<4 x float> %turns)
  %k2pi = fmul contract nsz <4 x float> %k, <float 0x401921FB60000000, float 0x401921FB60000000, float 0x401921FB60000000, float 0x401921FB60000000>
  %d_raw = fsub contract nsz <4 x float> %dp_s, %k2pi
  %ge_lo = fcmp oge <4 x float> %d_raw, <float 0xC00921FB60000000, float 0xC00921FB60000000, float 0xC00921FB60000000, float 0xC00921FB60000000>
  %d_c0 = select <4 x i1> %ge_lo, <4 x float> %d_raw, <4 x float> <float 0xC00921FB60000000, float 0xC00921FB60000000, float 0xC00921FB60000000, float 0xC00921FB60000000>
  %le_hi = fcmp ole <4 x float> %d_c0, <float 0x400921FB60000000, float 0x400921FB60000000, float 0x400921FB60000000, float 0x400921FB60000000>
  %d_cl = select <4 x i1> %le_hi, <4 x float> %d_c0, <4 x float> <float 0x400921FB60000000, float 0x400921FB60000000, float 0x400921FB60000000, float 0x400921FB60000000>
  %ax = call <4 x float> @llvm.fabs.v4f32(<4 x float> %d_cl)
  %nax = fneg contract nsz <4 x float> %ax
  %vinv_s = call <4 x float> @spec_splat(float %inv_s)
  %arg = fmul contract nsz <4 x float> %nax, %vinv_s
  %under = fcmp olt <4 x float> %arg, <float -88.0, float -88.0, float -88.0, float -88.0>
  %arg_c = select <4 x i1> %under, <4 x float> <float -88.0, float -88.0, float -88.0, float -88.0>, <4 x float> %arg
  %e4 = call <4 x float> @lml_fast_exp4f(<4 x float> %arg_c)
  %ope = fadd contract nsz <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %e4
  %ope2 = fmul contract nsz <4 x float> %ope, %ope
  %vinos = call <4 x float> @spec_splat(float %inv_norm_over_s)
  %num = fmul contract nsz <4 x float> %e4, %vinos
  %r_raw = fdiv contract nsz <4 x float> %num, %ope2
  %not_u = xor <4 x i1> %under, <i1 true, i1 true, i1 true, i1 true>
  %ok4 = and <4 x i1> %fin4, %not_u
  %r012 = select <4 x i1> %ok4, <4 x float> %r_raw, <4 x float> zeroinitializer
  %res = insertelement <4 x float> %r012, float 0x3FC45F3060000000, i32 3
  ret <4 x float> %res
}

define dso_local float @pbrt_hair_np_eval(float %phi, i32 %p, float %s, float %inv_norm, float %go, float %gt) nounwind memory(none) {
entry:
  %r = call float @hair_np(float %phi, i32 %p, float %s, float %inv_norm, float %go, float %gt)
  ret float %r
}

; Fast positive-input <4 x float> log for HairBxDF (deg-7 Estrin, max abs err <= 2.7e-6)
define internal <4 x float> @hair_fast_log4f(<4 x float> %x) nounwind memory(none) alwaysinline {
entry:
  %bits = bitcast <4 x float> %x to <4 x i32>
  %exp_u = lshr <4 x i32> %bits, <i32 23, i32 23, i32 23, i32 23>
  %e0 = sub <4 x i32> %exp_u, <i32 127, i32 127, i32 127, i32 127>
  %mant = and <4 x i32> %bits, <i32 8388607, i32 8388607, i32 8388607, i32 8388607>
  %mb0 = or <4 x i32> %mant, <i32 1065353216, i32 1065353216, i32 1065353216, i32 1065353216>
  %ge_sq2 = icmp uge <4 x i32> %mb0, <i32 1068827891, i32 1068827891, i32 1068827891, i32 1068827891>
  %e1 = add <4 x i32> %e0, <i32 1, i32 1, i32 1, i32 1>
  %e = select <4 x i1> %ge_sq2, <4 x i32> %e1, <4 x i32> %e0
  %mb1 = sub <4 x i32> %mb0, <i32 8388608, i32 8388608, i32 8388608, i32 8388608>
  %mb = select <4 x i1> %ge_sq2, <4 x i32> %mb1, <4 x i32> %mb0
  %m = bitcast <4 x i32> %mb to <4 x float>
  %f = fsub contract nsz <4 x float> %m, <float 1.0, float 1.0, float 1.0, float 1.0>
  %f2 = fmul contract nsz <4 x float> %f, %f
  %f4 = fmul contract nsz <4 x float> %f2, %f2
  %q01 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> <float 0xBFCFF0CF20000000, float 0xBFCFF0CF20000000, float 0xBFCFF0CF20000000, float 0xBFCFF0CF20000000>, <4 x float> %f, <4 x float> <float 0x3FD5550140000000, float 0x3FD5550140000000, float 0x3FD5550140000000, float 0x3FD5550140000000>)
  %q23 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> <float 0xBFC775FB60000000, float 0xBFC775FB60000000, float 0xBFC775FB60000000, float 0xBFC775FB60000000>, <4 x float> %f, <4 x float> <float 0x3FC9D83960000000, float 0x3FC9D83960000000, float 0x3FC9D83960000000, float 0x3FC9D83960000000>)
  %q03 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %q23, <4 x float> %f2, <4 x float> %q01)
  %q = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> <float 0x3FC090A5A0000000, float 0x3FC090A5A0000000, float 0x3FC090A5A0000000, float 0x3FC090A5A0000000>, <4 x float> %f4, <4 x float> %q03)
  %fq = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %f, <4 x float> %q, <4 x float> <float -0.5, float -0.5, float -0.5, float -0.5>)
  %lm = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %f2, <4 x float> %fq, <4 x float> %f)
  %ef = sitofp <4 x i32> %e to <4 x float>
  %res = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %ef, <4 x float> <float 0x3FE62E4300000000, float 0x3FE62E4300000000, float 0x3FE62E4300000000, float 0x3FE62E4300000000>, <4 x float> %lm)
  ret <4 x float> %res
}

; Vectorized SIMD4 HairBxDF::SigmaAFromReflectance using precomputed inv_denom (0 scalar logf, 0 fdiv!)
define internal <4 x float> @hair_sigma_a_from_reflectance_fast(<4 x float> %c, float %inv_denom) nounwind memory(none) alwaysinline {
entry:
  %ge_lo = fcmp oge <4 x float> %c, <float 0x3EB0C6F7A0000000, float 0x3EB0C6F7A0000000, float 0x3EB0C6F7A0000000, float 0x3EB0C6F7A0000000>
  %c1 = select <4 x i1> %ge_lo, <4 x float> %c, <4 x float> <float 0x3EB0C6F7A0000000, float 0x3EB0C6F7A0000000, float 0x3EB0C6F7A0000000, float 0x3EB0C6F7A0000000>
  %le_hi = fcmp ole <4 x float> %c1, <float 1.0, float 1.0, float 1.0, float 1.0>
  %cc = select <4 x i1> %le_hi, <4 x float> %c1, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>
  %lg = call <4 x float> @hair_fast_log4f(<4 x float> %cc)
  %vid = call <4 x float> @spec_splat(float %inv_denom)
  %t = fmul contract nsz <4 x float> %lg, %vid
  %res = fmul contract nsz <4 x float> %t, %t
  ret <4 x float> %res
}

; Exact pbrt-v4 HairBxDF::SigmaAFromReflectance(c, beta_n)
define internal <4 x float> @hair_sigma_a_from_reflectance(<4 x float> %c, float %bn_in) nounwind memory(none) {
entry:
  %bn = call float @pbrt_clampf(float %bn_in, float 0x3F847AE140000000, float 1.0)
  ; denom = 5.969 - 0.215*bn + 2.532*bn^2 - 10.73*bn^3 + 5.574*bn^4 + 0.245*bn^5
  %p4 = call contract nsz float @llvm.fmuladd.f32(float 0x3FCF5C2900000000, float %bn, float 0x40164BC6A0000000)
  %p3 = call contract nsz float @llvm.fmuladd.f32(float %p4, float %bn, float 0xC02575C280000000)
  %p2 = call contract nsz float @llvm.fmuladd.f32(float %p3, float %bn, float 0x4004418940000000)
  %p1 = call contract nsz float @llvm.fmuladd.f32(float %p2, float %bn, float 0xBFCB851EC0000000)
  %denom = call contract nsz float @llvm.fmuladd.f32(float %p1, float %bn, float 0x4017E04180000000)
  %inv_den = fdiv contract nsz float 1.0, %denom
  %res = call <4 x float> @hair_sigma_a_from_reflectance_fast(<4 x float> %c, float %inv_den)
  ret <4 x float> %res
}

; Compute HairBxDF v[4], s, sin2k[3], cos2k[3], sigma_a(lams)
define internal void @hair_setup(ptr %mp, float %eum, float %phe, float %alpha_deg, float %bm_in, float %bn_in, <4 x float> %lams, ptr %v4, ptr %out_s, ptr %sin2k, ptr %cos2k, ptr %out_sa) nounwind {
entry:
  %bm = call float @pbrt_clampf(float %bm_in, float 0x3F847AE140000000, float 1.0)
  %bn = call float @pbrt_clampf(float %bn_in, float 0x3F847AE140000000, float 1.0)
  ; v[0] = (0.726*bm + 0.812*bm^2 + 3.7*bm^20)^2
  %bm2 = fmul contract nsz float %bm, %bm
  %bm4 = fmul contract nsz float %bm2, %bm2
  %bm8 = fmul contract nsz float %bm4, %bm4
  %bm16 = fmul contract nsz float %bm8, %bm8
  %bm20 = fmul contract nsz float %bm16, %bm4
  %t0 = fmul contract nsz float 0x3FE73B6460000000, %bm
  %t1 = call contract nsz float @llvm.fmuladd.f32(float 0x3FE9FBE760000000, float %bm2, float %t0)
  %t2 = call contract nsz float @llvm.fmuladd.f32(float 0x400D9999A0000000, float %bm20, float %t1)
  %v0 = fmul contract nsz float %t2, %t2
  %v1 = fmul contract nsz float 0.25, %v0
  %v2 = fmul contract nsz float 4.0, %v0
  store float %v0, ptr %v4, align 4
  %vp1 = getelementptr float, ptr %v4, i64 1
  %vp2 = getelementptr float, ptr %v4, i64 2
  %vp3 = getelementptr float, ptr %v4, i64 3
  store float %v1, ptr %vp1, align 4
  store float %v2, ptr %vp2, align 4
  store float %v2, ptr %vp3, align 4

  ; s = SqrtPiOver8 * (0.265*bn + 1.194*bn^2 + 5.372*bn^22)
  %bn2 = fmul contract nsz float %bn, %bn
  %bn4 = fmul contract nsz float %bn2, %bn2
  %bn8 = fmul contract nsz float %bn4, %bn4
  %bn16 = fmul contract nsz float %bn8, %bn8
  %bn20 = fmul contract nsz float %bn16, %bn4
  %bn22 = fmul contract nsz float %bn20, %bn2
  %s0 = fmul contract nsz float 0x3FD0F5C280000000, %bn
  %s1 = call contract nsz float @llvm.fmuladd.f32(float 0x3FF31A9FC0000000, float %bn2, float %s0)
  %s2 = call contract nsz float @llvm.fmuladd.f32(float 0x40157CEDA0000000, float %bn22, float %s1)
  %sv = fmul contract nsz float 0x3FE40D9320000000, %s2
  store float %sv, ptr %out_s, align 4

  ; sin2kAlpha[0..2], cos2kAlpha[0..2]
  %arad = fmul contract nsz float %alpha_deg, 0x3F91DF46A0000000
  %sa0 = call float @lml_sinf(float %arad)
  %sa02 = fmul contract nsz float %sa0, %sa0
  %om_sa0 = fsub contract nsz float 1.0, %sa02
  %ca0 = call float @lml_safe_sqrtf(float %om_sa0)
  %sa1a = fmul contract nsz float 2.0, %ca0
  %sa1 = fmul contract nsz float %sa1a, %sa0
  %ca02 = fmul contract nsz float %ca0, %ca0
  %ca1 = fsub contract nsz float %ca02, %sa02
  %sa2a = fmul contract nsz float 2.0, %ca1
  %sa2 = fmul contract nsz float %sa2a, %sa1
  %ca12 = fmul contract nsz float %ca1, %ca1
  %sa12 = fmul contract nsz float %sa1, %sa1
  %ca2 = fsub contract nsz float %ca12, %sa12
  store float %sa0, ptr %sin2k, align 4
  %sk1 = getelementptr float, ptr %sin2k, i64 1
  %sk2 = getelementptr float, ptr %sin2k, i64 2
  store float %sa1, ptr %sk1, align 4
  store float %sa2, ptr %sk2, align 4
  store float %ca0, ptr %cos2k, align 4
  %ck1 = getelementptr float, ptr %cos2k, i64 1
  %ck2 = getelementptr float, ptr %cos2k, i64 2
  store float %ca1, ptr %ck1, align 4
  store float %ca2, ptr %ck2, align 4

  ; sigma_a mode from f1: 1=direct sigma_a RGB (f5), 2=color/reflectance RGB (f5), <=0=concentration
  %has_mp = icmp ne ptr %mp, null
  br i1 %has_mp, label %chk_mode, label %sa_conc
chk_mode:
  %hmp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %hmode = load i32, ptr %hmp, align 4
  %is_dir = icmp eq i32 %hmode, 1
  br i1 %is_dir, label %sa_dir, label %chk_col
sa_dir:
  %f5p_d = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %f5_d = load %struct.Vec3f, ptr %f5p_d, align 4
  %sa_d = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %f5_d, <4 x float> %lams)
  store <4 x float> %sa_d, ptr %out_sa, align 16
  ret void
chk_col:
  %is_col = icmp eq i32 %hmode, 2
  br i1 %is_col, label %sa_col, label %sa_conc
sa_col:
  %f5p_c = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %f5_c = load %struct.Vec3f, ptr %f5p_c, align 4
  %c_spec = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %f5_c, <4 x float> %lams)
  %sa_c = call <4 x float> @hair_sigma_a_from_reflectance(<4 x float> %c_spec, float %bn)
  store <4 x float> %sa_c, ptr %out_sa, align 16
  ret void
sa_conc:
  ; sigma_a from concentration (eumelanin, pheomelanin)
  %ce = call float @llvm.maxnum.f32(float %eum, float 0.0)
  %cp = call float @llvm.maxnum.f32(float %phe, float 0.0)
  %sr0 = fmul contract nsz float %ce, 0x3FDAD0E560000000 ; 0.419
  %sr = call contract nsz float @llvm.fmuladd.f32(float %cp, float 0x3FC7EF9DC0000000, float %sr0) ; 0.187
  %sg0 = fmul contract nsz float %ce, 0x3FE64DD300000000 ; 0.697
  %sg = call contract nsz float @llvm.fmuladd.f32(float %cp, float 0x3FD99999A0000000, float %sg0) ; 0.4
  %sb0 = fmul contract nsz float %ce, 0x3FF5EB8520000000 ; 1.37
  %sb = call contract nsz float @llvm.fmuladd.f32(float %cp, float 0x3FF0CCCCC0000000, float %sb0) ; 1.05
  %srgb = call %struct.Vec3f @pbrt_vec3_make(float %sr, float %sg, float %sb)
  %sa_spec = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %srgb, <4 x float> %lams)
  store <4 x float> %sa_spec, ptr %out_sa, align 16
  ret void
}

; Compute Ap[0..3] and optionally apPDF[0..3]
define internal void @hair_compute_ap(float %cto, float %eta, float %h, <4 x float> %T, ptr noalias captures(none) %ap4, ptr noalias captures(none) %pdf4) nounwind alwaysinline {
entry:
  %h2 = fmul contract nsz float %h, %h
  %omh2 = fsub contract nsz float 1.0, %h2
  %cgo = call float @lml_safe_sqrtf(float %omh2)
  %ct = fmul contract nsz float %cto, %cgo
  %f = call float @pbrt_fresnel_dielectric(float %ct, float %eta)
  %omf = fsub contract nsz float 1.0, %f
  %omf2 = fmul contract nsz float %omf, %omf
  %vf = call <4 x float> @spec_splat(float %f)
  %vomf2 = call <4 x float> @spec_splat(float %omf2)
  %v1 = call <4 x float> @spec_splat(float 1.0)
  %ap0 = fadd contract nsz <4 x float> %vf, zeroinitializer
  %ap1 = fmul contract nsz <4 x float> %vomf2, %T
  %tf = fmul contract nsz <4 x float> %T, %vf
  %ap2 = fmul contract nsz <4 x float> %ap1, %tf
  %omtf = fsub contract nsz <4 x float> %v1, %tf
  %ap3n = fmul contract nsz <4 x float> %ap2, %tf
  %ap3 = call <4 x float> @pbrt_spec_safe_div(<4 x float> %ap3n, <4 x float> %omtf)
  store <4 x float> %ap0, ptr %ap4, align 16
  %p1 = getelementptr <4 x float>, ptr %ap4, i64 1
  %p2 = getelementptr <4 x float>, ptr %ap4, i64 2
  %p3 = getelementptr <4 x float>, ptr %ap4, i64 3
  store <4 x float> %ap1, ptr %p1, align 16
  store <4 x float> %ap2, ptr %p2, align 16
  store <4 x float> %ap3, ptr %p3, align 16
  %want_pdf = icmp ne ptr %pdf4, null
  br i1 %want_pdf, label %do_pdf, label %done
do_pdf:
  %y0 = call float @pbrt_spec_avg(<4 x float> %ap0)
  %y1 = call float @pbrt_spec_avg(<4 x float> %ap1)
  %y2 = call float @pbrt_spec_avg(<4 x float> %ap2)
  %y3 = call float @pbrt_spec_avg(<4 x float> %ap3)
  %s01 = fadd contract nsz float %y0, %y1
  %s23 = fadd contract nsz float %y2, %y3
  %sum = fadd contract nsz float %s01, %s23
  %sz = fcmp ole float %sum, 0.0
  %inv = fdiv contract nsz float 1.0, %sum
  %q0 = fmul contract nsz float %y0, %inv
  %q1 = fmul contract nsz float %y1, %inv
  %q2 = fmul contract nsz float %y2, %inv
  %q3 = fmul contract nsz float %y3, %inv
  %r0 = select i1 %sz, float 0.25, float %q0
  %r1 = select i1 %sz, float 0.25, float %q1
  %r2 = select i1 %sz, float 0.25, float %q2
  %r3 = select i1 %sz, float 0.25, float %q3
  store float %r0, ptr %pdf4, align 4
  %dp1 = getelementptr float, ptr %pdf4, i64 1
  %dp2 = getelementptr float, ptr %pdf4, i64 2
  %dp3 = getelementptr float, ptr %pdf4, i64 3
  store float %r1, ptr %dp1, align 4
  store float %r2, ptr %dp2, align 4
  store float %r3, ptr %dp3, align 4
  br label %done
done:
  ret void
}

; Unified Hair evaluator (f, pdf, or fused f+pdf) with SIMD4 4-lobe evaluation & single atan2f
define internal <4 x float> @hair_eval_core(ptr captures(none) %mp, i32 %bflags, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h, float %eta_in, float %eum, float %phe, float %alpha_deg, float %bm, float %bn, <4 x float> %lams, i1 %has_sa, <4 x float> %pre_sa, i32 %want_f, ptr captures(none) %out_pdf) nounwind {
entry:
  %v4 = alloca [4 x float], align 4
  %iv_tmp = alloca float, align 4
  %mc_tmp = alloca float, align 4
  %sm_tmp = alloca i8, align 1
  %s_a = alloca float, align 4
  %sin2k = alloca [3 x float], align 4
  %cos2k = alloca [3 x float], align 4
  %sa_a = alloca <4 x float>, align 16
  %ap4 = alloca [4 x <4 x float>], align 16
  %pdf4 = alloca <4 x float>, align 16

  %has_bk0 = and i32 %bflags, 1
  %is_bk = icmp ne i32 %has_bk0, 0
  %is_bk_exp = call i1 @llvm.expect.i1(i1 %is_bk, i1 true)
  br i1 %is_bk_exp, label %load_baked, label %do_setup

load_baked:
  %b1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %b2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 15
  %bep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %hv = load <4 x float>, ptr %b1p, align 4
  %hr = load <4 x float>, ptr %b2p, align 4
  %he = load <4 x float>, ptr %bep, align 4
  br i1 %has_sa, label %baked_rest, label %baked_calc_sa
baked_calc_sa:
  %b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %sa_poly = load <4 x float>, ptr %b0p, align 4
  %sa_raw = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %sa_poly, <4 x float> %lams)
  %binv_d = extractelement <4 x float> %he, i32 3
  %hrf3p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %is_refl_b = load i32, ptr %hrf3p, align 4
  %is_refl = icmp ne i32 %is_refl_b, 0
  br i1 %is_refl, label %baked_refl, label %baked_rest
baked_refl:
  %sa_from_c = call <4 x float> @hair_sigma_a_from_reflectance_fast(<4 x float> %sa_raw, float %binv_d)
  br label %baked_rest
baked_rest:
  %sa_bk = phi <4 x float> [ %pre_sa, %load_baked ], [ %sa_raw, %baked_calc_sa ], [ %sa_from_c, %baked_refl ]
  %biv_vec = shufflevector <4 x float> %hv, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 2, i32 2>
  %bsv = extractelement <4 x float> %hv, i32 3
  %bmc_vec = shufflevector <4 x float> %hr, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 2, i32 2>
  %bin = extractelement <4 x float> %hr, i32 3
  %bs0 = extractelement <4 x float> %he, i32 1
  %bc0 = extractelement <4 x float> %he, i32 2
  %bs02 = fmul contract nsz float %bs0, %bs0
  %bc02 = fmul contract nsz float %bc0, %bc0
  %bs1a = fmul contract nsz float 2.0, %bc0
  %bs1 = fmul contract nsz float %bs1a, %bs0
  %bc1 = fsub contract nsz float %bc02, %bs02
  %bs2a = fmul contract nsz float 2.0, %bc1
  %bs2 = fmul contract nsz float %bs2a, %bs1
  %bc12 = fmul contract nsz float %bc1, %bc1
  %bs12 = fmul contract nsz float %bs1, %bs1
  %bc2 = fsub contract nsz float %bc12, %bs12
  %nbs1 = fneg contract nsz float %bs1
  %bsk0 = insertelement <4 x float> poison, float %nbs1, i32 0
  %bsk1 = insertelement <4 x float> %bsk0, float %bs0, i32 1
  %bsk2 = insertelement <4 x float> %bsk1, float %bs2, i32 2
  %bsk_v = insertelement <4 x float> %bsk2, float 0.0, i32 3
  %bck0 = insertelement <4 x float> poison, float %bc1, i32 0
  %bck1 = insertelement <4 x float> %bck0, float %bc0, i32 1
  %bck2 = insertelement <4 x float> %bck1, float %bc2, i32 2
  %bck_v = insertelement <4 x float> %bck2, float 1.0, i32 3
  %bsm0_i = and i32 %bflags, 2
  %bsm1_i = and i32 %bflags, 4
  %bsm2_i = and i32 %bflags, 8
  %bsm0_b = icmp ne i32 %bsm0_i, 0
  %bsm1_b = icmp ne i32 %bsm1_i, 0
  %bsm2_b = icmp ne i32 %bsm2_i, 0
  %bsm_v0 = insertelement <4 x i1> poison, i1 %bsm0_b, i32 0
  %bsm_v1 = insertelement <4 x i1> %bsm_v0, i1 %bsm1_b, i32 1
  %bsm_v2 = insertelement <4 x i1> %bsm_v1, i1 %bsm2_b, i32 2
  %bsm_vec = insertelement <4 x i1> %bsm_v2, i1 %bsm2_b, i32 3
  br label %setup_done

do_setup:
  call void @hair_setup(ptr %mp, float %eum, float %phe, float %alpha_deg, float %bm, float %bn, <4 x float> %lams, ptr %v4, ptr %s_a, ptr %sin2k, ptr %cos2k, ptr %sa_a)
  %dv0 = load float, ptr %v4, align 4
  %dvp1 = getelementptr inbounds [4 x float], ptr %v4, i64 0, i64 1
  %dvp2 = getelementptr inbounds [4 x float], ptr %v4, i64 0, i64 2
  %dv1 = load float, ptr %dvp1, align 4
  %dv2 = load float, ptr %dvp2, align 4
  call void @hair_mp_prep(float %dv0, ptr %iv_tmp, ptr %mc_tmp, ptr %sm_tmp)
  %div0 = load float, ptr %iv_tmp, align 4
  %dmc0 = load float, ptr %mc_tmp, align 4
  %dsm0_8 = load i8, ptr %sm_tmp, align 1
  call void @hair_mp_prep(float %dv1, ptr %iv_tmp, ptr %mc_tmp, ptr %sm_tmp)
  %div1 = load float, ptr %iv_tmp, align 4
  %dmc1 = load float, ptr %mc_tmp, align 4
  %dsm1_8 = load i8, ptr %sm_tmp, align 1
  call void @hair_mp_prep(float %dv2, ptr %iv_tmp, ptr %mc_tmp, ptr %sm_tmp)
  %div2 = load float, ptr %iv_tmp, align 4
  %dmc2 = load float, ptr %mc_tmp, align 4
  %dsm2_8 = load i8, ptr %sm_tmp, align 1
  %div_v0 = insertelement <4 x float> poison, float %div0, i32 0
  %div_v1 = insertelement <4 x float> %div_v0, float %div1, i32 1
  %div_v2 = insertelement <4 x float> %div_v1, float %div2, i32 2
  %div_vec = insertelement <4 x float> %div_v2, float %div2, i32 3
  %dmc_v0 = insertelement <4 x float> poison, float %dmc0, i32 0
  %dmc_v1 = insertelement <4 x float> %dmc_v0, float %dmc1, i32 1
  %dmc_v2 = insertelement <4 x float> %dmc_v1, float %dmc2, i32 2
  %dmc_vec = insertelement <4 x float> %dmc_v2, float %dmc2, i32 3
  %dsm0_b = icmp ne i8 %dsm0_8, 0
  %dsm1_b = icmp ne i8 %dsm1_8, 0
  %dsm2_b = icmp ne i8 %dsm2_8, 0
  %dsm_v0 = insertelement <4 x i1> poison, i1 %dsm0_b, i32 0
  %dsm_v1 = insertelement <4 x i1> %dsm_v0, i1 %dsm1_b, i32 1
  %dsm_v2 = insertelement <4 x i1> %dsm_v1, i1 %dsm2_b, i32 2
  %dsm_vec = insertelement <4 x i1> %dsm_v2, i1 %dsm2_b, i32 3
  %ds0 = load float, ptr %sin2k, align 4
  %dsp1 = getelementptr inbounds [3 x float], ptr %sin2k, i64 0, i64 1
  %dsp2 = getelementptr inbounds [3 x float], ptr %sin2k, i64 0, i64 2
  %ds1 = load float, ptr %dsp1, align 4
  %ds2 = load float, ptr %dsp2, align 4
  %dc0 = load float, ptr %cos2k, align 4
  %dcp1 = getelementptr inbounds [3 x float], ptr %cos2k, i64 0, i64 1
  %dcp2 = getelementptr inbounds [3 x float], ptr %cos2k, i64 0, i64 2
  %dc1 = load float, ptr %dcp1, align 4
  %dc2 = load float, ptr %dcp2, align 4
  %nds1 = fneg contract nsz float %ds1
  %dsk0 = insertelement <4 x float> poison, float %nds1, i32 0
  %dsk1 = insertelement <4 x float> %dsk0, float %ds0, i32 1
  %dsk2 = insertelement <4 x float> %dsk1, float %ds2, i32 2
  %dsk_v = insertelement <4 x float> %dsk2, float 0.0, i32 3
  %dck0 = insertelement <4 x float> poison, float %dc1, i32 0
  %dck1 = insertelement <4 x float> %dck0, float %dc0, i32 1
  %dck2 = insertelement <4 x float> %dck1, float %dc2, i32 2
  %dck_v = insertelement <4 x float> %dck2, float 1.0, i32 3
  %dsv = load float, ptr %s_a, align 4
  %din = call float @hair_logistic_inv_norm(float %dsv)
  %dsa = load <4 x float>, ptr %sa_a, align 16
  br label %setup_done

setup_done:
  %sv = phi float [ %bsv, %baked_rest ], [ %dsv, %do_setup ]
  %inv_norm = phi float [ %bin, %baked_rest ], [ %din, %do_setup ]
  %sa = phi <4 x float> [ %sa_bk, %baked_rest ], [ %dsa, %do_setup ]
  %inv_v_vec = phi <4 x float> [ %biv_vec, %baked_rest ], [ %div_vec, %do_setup ]
  %mpc_vec = phi <4 x float> [ %bmc_vec, %baked_rest ], [ %dmc_vec, %do_setup ]
  %sm_vec = phi <4 x i1> [ %bsm_vec, %baked_rest ], [ %dsm_vec, %do_setup ]
  %sin_k4 = phi <4 x float> [ %bsk_v, %baked_rest ], [ %dsk_v, %do_setup ]
  %cos_k4 = phi <4 x float> [ %bck_v, %baked_rest ], [ %dck_v, %do_setup ]
  %sv_cl = call float @clamp_nan_b(float %sv, float 0x3EE4F8B580000000, float 100.0)
  %inv_sv = fdiv contract nsz float 1.0, %sv_cl
  %inv_norm_os = fmul contract nsz float %inv_norm, %inv_sv

  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wix = extractvalue %struct.Vec3f %wi, 0
  %wiy = extractvalue %struct.Vec3f %wi, 1
  %wiz = extractvalue %struct.Vec3f %wi, 2

  %sto = fadd contract nsz float %wox, 0.0
  %sto2 = fmul contract nsz float %sto, %sto
  %om_sto2 = fsub contract nsz float 1.0, %sto2
  %cto = call float @lml_safe_sqrtf(float %om_sto2)
  %go = call float @pbrt_safe_asinf(float %h)

  %sti = fadd contract nsz float %wix, 0.0
  %sti2 = fmul contract nsz float %sti, %sti
  %om_sti2 = fsub contract nsz float 1.0, %sti2
  %cti = call float @lml_safe_sqrtf(float %om_sti2)
  ; Single atan2 for phi = phi_i - phi_o = atan2(wiz*woy - wiy*woz, wiy*woy + wiz*woz)
  %dphi_y0 = fmul contract nsz float %wiz, %woy
  %nwiy = fneg contract nsz float %wiy
  %dphi_y = call contract nsz float @llvm.fmuladd.f32(float %nwiy, float %woz, float %dphi_y0)
  %dphi_x0 = fmul contract nsz float %wiy, %woy
  %dphi_x = call contract nsz float @llvm.fmuladd.f32(float %wiz, float %woz, float %dphi_x0)
  %phi = call float @lml_atan2f(float %dphi_y, float %dphi_x)

  %eta = call float @safe_eta_b(float %eta_in)
  %stt = fdiv contract nsz float %sto, %eta
  %stt2 = fmul contract nsz float %stt, %stt
  %om_stt2 = fsub contract nsz float 1.0, %stt2
  %ctt0 = call float @lml_safe_sqrtf(float %om_stt2)
  %ctt = call float @clamp_nan_b(float %ctt0, float 0x3EB0C6F7A0000000, float 1.0)

  %e2 = fmul contract nsz float %eta, %eta
  %e2ms = fsub contract nsz float %e2, %sto2
  %e2sq = call float @lml_safe_sqrtf(float %e2ms)
  %cto_s = call float @clamp_nan_b(float %cto, float 0x3EB0C6F7A0000000, float 1.0)
  %etap0 = fdiv contract nsz float %e2sq, %cto_s
  %etap = call float @clamp_nan_b(float %etap0, float 0x3EB0C6F7A0000000, float 10000.0)
  %sgt = fdiv contract nsz float %h, %etap
  %sgt2 = fmul contract nsz float %sgt, %sgt
  %om_sgt2 = fsub contract nsz float 1.0, %sgt2
  %cgt = call float @lml_safe_sqrtf(float %om_sgt2)
  %gt = call float @pbrt_safe_asinf(float %sgt)

  %path_c0 = fmul contract nsz float 2.0, %cgt
  %path_c = fdiv contract nsz float %path_c0, %ctt
  %npath = fneg contract nsz float %path_c
  %vnpath = call <4 x float> @spec_splat(float %npath)
  %exp_arg = fmul contract nsz <4 x float> %sa, %vnpath
  %T = call <4 x float> @lml_fast_exp4f(<4 x float> %exp_arg)

  %need_p = icmp ne ptr %out_pdf, null
  %need_f = icmp ne i32 %want_f, 0
  %pdf_dst = select i1 %need_p, ptr %pdf4, ptr null
  call void @hair_compute_ap(float %cto, float %eta, float %h, <4 x float> %T, ptr %ap4, ptr %pdf_dst)

  ; Vectorized 4-lobe scale tilt + Mp4 + Np4
  %vsto = call <4 x float> @spec_splat(float %sto)
  %vcto = call <4 x float> @spec_splat(float %cto)
  %stp4_0 = fmul contract nsz <4 x float> %vsto, %cos_k4
  %stp4 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vcto, <4 x float> %sin_k4, <4 x float> %stp4_0)
  %ctp4_0 = fmul contract nsz <4 x float> %vcto, %cos_k4
  %nsto = fneg contract nsz float %sto
  %vnsto = call <4 x float> @spec_splat(float %nsto)
  %ctp4_raw = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vnsto, <4 x float> %sin_k4, <4 x float> %ctp4_0)
  %ctp4 = call <4 x float> @llvm.fabs.v4f32(<4 x float> %ctp4_raw)
  %mp4 = call <4 x float> @hair_mp4_fast(float %cti, <4 x float> %ctp4, float %sti, <4 x float> %stp4, <4 x float> %inv_v_vec, <4 x float> %mpc_vec, <4 x i1> %sm_vec)
  %np4 = call <4 x float> @hair_np4_fast(float %phi, float %inv_sv, float %inv_norm_os, float %go, float %gt)
  %mn4 = fmul contract nsz <4 x float> %mp4, %np4

  br i1 %need_p, label %do_p4, label %chk_f4
do_p4:
  %ap_pdf_v = load <4 x float>, ptr %pdf4, align 16
  %p_vec = fmul contract nsz <4 x float> %mn4, %ap_pdf_v
  %pv0 = extractelement <4 x float> %p_vec, i32 0
  %pv1 = extractelement <4 x float> %p_vec, i32 1
  %pv2 = extractelement <4 x float> %p_vec, i32 2
  %pv3 = extractelement <4 x float> %p_vec, i32 3
  %ps01 = fadd contract nsz float %pv0, %pv1
  %ps23 = fadd contract nsz float %pv2, %pv3
  %p_fin = fadd contract nsz float %ps01, %ps23
  store float %p_fin, ptr %out_pdf, align 4
  br label %chk_f4

chk_f4:
  br i1 %need_f, label %do_f4, label %ret_zero_f
ret_zero_f:
  ret <4 x float> zeroinitializer
do_f4:
  %ap0_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 0
  %ap1_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 1
  %ap2_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 2
  %ap3_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 3
  %ap0_v = load <4 x float>, ptr %ap0_p, align 16
  %ap1_v = load <4 x float>, ptr %ap1_p, align 16
  %ap2_v = load <4 x float>, ptr %ap2_p, align 16
  %ap3_v = load <4 x float>, ptr %ap3_p, align 16
  %vmn0 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> zeroinitializer
  %vmn1 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> <i32 1, i32 1, i32 1, i32 1>
  %vmn2 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> <i32 2, i32 2, i32 2, i32 2>
  %vmn3 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> <i32 3, i32 3, i32 3, i32 3>
  %ft0 = fmul contract nsz <4 x float> %vmn0, %ap0_v
  %ft1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vmn1, <4 x float> %ap1_v, <4 x float> %ft0)
  %ft2 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vmn2, <4 x float> %ap2_v, <4 x float> %ft1)
  %ftot = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vmn3, <4 x float> %ap3_v, <4 x float> %ft2)
  %acw = call float @llvm.fabs.f32(float %wiz)
  %gt0 = fcmp ogt float %acw, 0.0
  br i1 %gt0, label %div_cos, label %ret_raw
div_cos:
  %vac = call <4 x float> @spec_splat(float %acw)
  %res = fdiv contract nsz <4 x float> %ftot, %vac
  ret <4 x float> %res
ret_raw:
  ret <4 x float> %ftot
}

define internal %struct.BSDFSample @hair_sample(ptr captures(none) %mp, i32 %bflags, %struct.Vec3f %wo, float %uc_in, %struct.Vec2f %u, float %h, float %eta_in, float %eum, float %phe, float %alpha_deg, float %bm, float %bn, <4 x float> %lams, i1 %has_sa, <4 x float> %pre_sa) nounwind {
entry:
  %v4 = alloca [4 x float], align 4
  %iv_tmp = alloca float, align 4
  %mc_tmp = alloca float, align 4
  %sm_tmp = alloca i8, align 1
  %s_a = alloca float, align 4
  %sin2k = alloca [3 x float], align 4
  %cos2k = alloca [3 x float], align 4
  %sa_a = alloca <4 x float>, align 16
  %ap4 = alloca [4 x <4 x float>], align 16
  %pdf4 = alloca <4 x float>, align 16

  %has_bk0 = and i32 %bflags, 1
  %is_bk = icmp ne i32 %has_bk0, 0
  %is_bk_exp = call i1 @llvm.expect.i1(i1 %is_bk, i1 true)
  br i1 %is_bk_exp, label %load_baked, label %do_setup

load_baked:
  %b1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %b2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 15
  %bep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %hv = load <4 x float>, ptr %b1p, align 4
  %hr = load <4 x float>, ptr %b2p, align 4
  %he = load <4 x float>, ptr %bep, align 4
  br i1 %has_sa, label %baked_rest, label %baked_calc_sa
baked_calc_sa:
  %b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %sa_poly = load <4 x float>, ptr %b0p, align 4
  %sa_raw = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %sa_poly, <4 x float> %lams)
  %binv_d = extractelement <4 x float> %he, i32 3
  %hrf3p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %is_refl_b = load i32, ptr %hrf3p, align 4
  %is_refl = icmp ne i32 %is_refl_b, 0
  br i1 %is_refl, label %baked_refl, label %baked_rest
baked_refl:
  %sa_from_c = call <4 x float> @hair_sigma_a_from_reflectance_fast(<4 x float> %sa_raw, float %binv_d)
  br label %baked_rest
baked_rest:
  %sa_bk = phi <4 x float> [ %pre_sa, %load_baked ], [ %sa_raw, %baked_calc_sa ], [ %sa_from_c, %baked_refl ]
  %biv_vec = shufflevector <4 x float> %hv, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 2, i32 2>
  %bsv = extractelement <4 x float> %hv, i32 3
  %bmc_vec = shufflevector <4 x float> %hr, <4 x float> poison, <4 x i32> <i32 0, i32 1, i32 2, i32 2>
  %bin = extractelement <4 x float> %hr, i32 3
  %bepi = extractelement <4 x float> %he, i32 0
  %bs0 = extractelement <4 x float> %he, i32 1
  %bc0 = extractelement <4 x float> %he, i32 2
  %bs02 = fmul contract nsz float %bs0, %bs0
  %bc02 = fmul contract nsz float %bc0, %bc0
  %bs1a = fmul contract nsz float 2.0, %bc0
  %bs1 = fmul contract nsz float %bs1a, %bs0
  %bc1 = fsub contract nsz float %bc02, %bs02
  %bs2a = fmul contract nsz float 2.0, %bc1
  %bs2 = fmul contract nsz float %bs2a, %bs1
  %bc12 = fmul contract nsz float %bc1, %bc1
  %bs12 = fmul contract nsz float %bs1, %bs1
  %bc2 = fsub contract nsz float %bc12, %bs12
  %nbs1 = fneg contract nsz float %bs1
  %bsk0 = insertelement <4 x float> poison, float %nbs1, i32 0
  %bsk1 = insertelement <4 x float> %bsk0, float %bs0, i32 1
  %bsk2 = insertelement <4 x float> %bsk1, float %bs2, i32 2
  %bsk_v = insertelement <4 x float> %bsk2, float 0.0, i32 3
  %bck0 = insertelement <4 x float> poison, float %bc1, i32 0
  %bck1 = insertelement <4 x float> %bck0, float %bc0, i32 1
  %bck2 = insertelement <4 x float> %bck1, float %bc2, i32 2
  %bck_v = insertelement <4 x float> %bck2, float 1.0, i32 3
  %bsm0_i = and i32 %bflags, 2
  %bsm1_i = and i32 %bflags, 4
  %bsm2_i = and i32 %bflags, 8
  %bsm0_b = icmp ne i32 %bsm0_i, 0
  %bsm1_b = icmp ne i32 %bsm1_i, 0
  %bsm2_b = icmp ne i32 %bsm2_i, 0
  %bsm_v0 = insertelement <4 x i1> poison, i1 %bsm0_b, i32 0
  %bsm_v1 = insertelement <4 x i1> %bsm_v0, i1 %bsm1_b, i32 1
  %bsm_v2 = insertelement <4 x i1> %bsm_v1, i1 %bsm2_b, i32 2
  %bsm_vec = insertelement <4 x i1> %bsm_v2, i1 %bsm2_b, i32 3
  br label %setup_done

do_setup:
  call void @hair_setup(ptr %mp, float %eum, float %phe, float %alpha_deg, float %bm, float %bn, <4 x float> %lams, ptr %v4, ptr %s_a, ptr %sin2k, ptr %cos2k, ptr %sa_a)
  %dv0 = load float, ptr %v4, align 4
  %dvp1 = getelementptr inbounds [4 x float], ptr %v4, i64 0, i64 1
  %dvp2 = getelementptr inbounds [4 x float], ptr %v4, i64 0, i64 2
  %dv1 = load float, ptr %dvp1, align 4
  %dv2 = load float, ptr %dvp2, align 4
  call void @hair_mp_prep(float %dv0, ptr %iv_tmp, ptr %mc_tmp, ptr %sm_tmp)
  %div0 = load float, ptr %iv_tmp, align 4
  %dmc0 = load float, ptr %mc_tmp, align 4
  %dsm0_8 = load i8, ptr %sm_tmp, align 1
  call void @hair_mp_prep(float %dv1, ptr %iv_tmp, ptr %mc_tmp, ptr %sm_tmp)
  %div1 = load float, ptr %iv_tmp, align 4
  %dmc1 = load float, ptr %mc_tmp, align 4
  %dsm1_8 = load i8, ptr %sm_tmp, align 1
  call void @hair_mp_prep(float %dv2, ptr %iv_tmp, ptr %mc_tmp, ptr %sm_tmp)
  %div2 = load float, ptr %iv_tmp, align 4
  %dmc2 = load float, ptr %mc_tmp, align 4
  %dsm2_8 = load i8, ptr %sm_tmp, align 1
  %div_v0 = insertelement <4 x float> poison, float %div0, i32 0
  %div_v1 = insertelement <4 x float> %div_v0, float %div1, i32 1
  %div_v2 = insertelement <4 x float> %div_v1, float %div2, i32 2
  %div_vec = insertelement <4 x float> %div_v2, float %div2, i32 3
  %dmc_v0 = insertelement <4 x float> poison, float %dmc0, i32 0
  %dmc_v1 = insertelement <4 x float> %dmc_v0, float %dmc1, i32 1
  %dmc_v2 = insertelement <4 x float> %dmc_v1, float %dmc2, i32 2
  %dmc_vec = insertelement <4 x float> %dmc_v2, float %dmc2, i32 3
  %dsm0_b = icmp ne i8 %dsm0_8, 0
  %dsm1_b = icmp ne i8 %dsm1_8, 0
  %dsm2_b = icmp ne i8 %dsm2_8, 0
  %dsm_v0 = insertelement <4 x i1> poison, i1 %dsm0_b, i32 0
  %dsm_v1 = insertelement <4 x i1> %dsm_v0, i1 %dsm1_b, i32 1
  %dsm_v2 = insertelement <4 x i1> %dsm_v1, i1 %dsm2_b, i32 2
  %dsm_vec = insertelement <4 x i1> %dsm_v2, i1 %dsm2_b, i32 3
  %ds0 = load float, ptr %sin2k, align 4
  %dsp1 = getelementptr inbounds [3 x float], ptr %sin2k, i64 0, i64 1
  %dsp2 = getelementptr inbounds [3 x float], ptr %sin2k, i64 0, i64 2
  %ds1 = load float, ptr %dsp1, align 4
  %ds2 = load float, ptr %dsp2, align 4
  %dc0 = load float, ptr %cos2k, align 4
  %dcp1 = getelementptr inbounds [3 x float], ptr %cos2k, i64 0, i64 1
  %dcp2 = getelementptr inbounds [3 x float], ptr %cos2k, i64 0, i64 2
  %dc1 = load float, ptr %dcp1, align 4
  %dc2 = load float, ptr %dcp2, align 4
  %nds1 = fneg contract nsz float %ds1
  %dsk0 = insertelement <4 x float> poison, float %nds1, i32 0
  %dsk1 = insertelement <4 x float> %dsk0, float %ds0, i32 1
  %dsk2 = insertelement <4 x float> %dsk1, float %ds2, i32 2
  %dsk_v = insertelement <4 x float> %dsk2, float 0.0, i32 3
  %dck0 = insertelement <4 x float> poison, float %dc1, i32 0
  %dck1 = insertelement <4 x float> %dck0, float %dc0, i32 1
  %dck2 = insertelement <4 x float> %dck1, float %dc2, i32 2
  %dck_v = insertelement <4 x float> %dck2, float 1.0, i32 3
  %dsv = load float, ptr %s_a, align 4
  %ds_cl = call float @clamp_nan_b(float %dsv, float 0x3EE4F8B580000000, float 100.0)
  %darg = fdiv contract nsz float 0xC00921FB60000000, %ds_cl
  %depi = call float @lml_expf(float %darg)
  %din_num = fadd contract nsz float 1.0, %depi
  %din_den = fsub contract nsz float 1.0, %depi
  %din_ok = fcmp ogt float %din_den, 0x3EB0C6F7A0000000
  %din_r0 = fdiv contract nsz float %din_num, %din_den
  %din = select i1 %din_ok, float %din_r0, float 1.0
  %dsa = load <4 x float>, ptr %sa_a, align 16
  br label %setup_done

setup_done:
  %sv = phi float [ %bsv, %baked_rest ], [ %dsv, %do_setup ]
  %inv_norm = phi float [ %bin, %baked_rest ], [ %din, %do_setup ]
  %e_pi = phi float [ %bepi, %baked_rest ], [ %depi, %do_setup ]
  %sa = phi <4 x float> [ %sa_bk, %baked_rest ], [ %dsa, %do_setup ]
  %inv_v_vec = phi <4 x float> [ %biv_vec, %baked_rest ], [ %div_vec, %do_setup ]
  %mpc_vec = phi <4 x float> [ %bmc_vec, %baked_rest ], [ %dmc_vec, %do_setup ]
  %sm_vec = phi <4 x i1> [ %bsm_vec, %baked_rest ], [ %dsm_vec, %do_setup ]
  %sin_k4 = phi <4 x float> [ %bsk_v, %baked_rest ], [ %dsk_v, %do_setup ]
  %cos_k4 = phi <4 x float> [ %bck_v, %baked_rest ], [ %dck_v, %do_setup ]
  %sv_cl = call float @clamp_nan_b(float %sv, float 0x3EE4F8B580000000, float 100.0)
  %inv_sv = fdiv contract nsz float 1.0, %sv_cl
  %inv_norm_os = fmul contract nsz float %inv_norm, %inv_sv

  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %woz = extractvalue %struct.Vec3f %wo, 2
  %sto = fadd contract nsz float %wox, 0.0
  %sto2 = fmul contract nsz float %sto, %sto
  %om_sto2 = fsub contract nsz float 1.0, %sto2
  %cto = call float @lml_safe_sqrtf(float %om_sto2)
  %phi_o = call float @lml_atan2f(float %woz, float %woy)
  %go = call float @pbrt_safe_asinf(float %h)

  %eta = call float @safe_eta_b(float %eta_in)
  %stt = fdiv contract nsz float %sto, %eta
  %stt2 = fmul contract nsz float %stt, %stt
  %om_stt2 = fsub contract nsz float 1.0, %stt2
  %ctt0 = call float @lml_safe_sqrtf(float %om_stt2)
  %ctt = call float @clamp_nan_b(float %ctt0, float 0x3EB0C6F7A0000000, float 1.0)

  %e2 = fmul contract nsz float %eta, %eta
  %e2ms = fsub contract nsz float %e2, %sto2
  %e2sq = call float @lml_safe_sqrtf(float %e2ms)
  %cto_s = call float @clamp_nan_b(float %cto, float 0x3EB0C6F7A0000000, float 1.0)
  %etap0 = fdiv contract nsz float %e2sq, %cto_s
  %etap = call float @clamp_nan_b(float %etap0, float 0x3EB0C6F7A0000000, float 10000.0)
  %sgt = fdiv contract nsz float %h, %etap
  %sgt2 = fmul contract nsz float %sgt, %sgt
  %om_sgt2 = fsub contract nsz float 1.0, %sgt2
  %cgt = call float @lml_safe_sqrtf(float %om_sgt2)
  %gt = call float @pbrt_safe_asinf(float %sgt)

  %path_c0 = fmul contract nsz float 2.0, %cgt
  %path_c = fdiv contract nsz float %path_c0, %ctt
  %npath = fneg contract nsz float %path_c
  %vnpath = call <4 x float> @spec_splat(float %npath)
  %exp_arg = fmul contract nsz <4 x float> %sa, %vnpath
  %T = call <4 x float> @lml_fast_exp4f(<4 x float> %exp_arg)
  call void @hair_compute_ap(float %cto, float %eta, float %h, <4 x float> %T, ptr %ap4, ptr %pdf4)

  ; Precompute vectorized 4-lobe tilted sin/cos theta_o (used for both selected lobe & 4-lobe eval)
  %vsto = call <4 x float> @spec_splat(float %sto)
  %vcto = call <4 x float> @spec_splat(float %cto)
  %stp4_0 = fmul contract nsz <4 x float> %vsto, %cos_k4
  %stp4 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vcto, <4 x float> %sin_k4, <4 x float> %stp4_0)
  %ctp4_0 = fmul contract nsz <4 x float> %vcto, %cos_k4
  %nsto = fneg contract nsz float %sto
  %vnsto = call <4 x float> @spec_splat(float %nsto)
  %ctp4_raw = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vnsto, <4 x float> %sin_k4, <4 x float> %ctp4_0)
  %ctp4 = call <4 x float> @llvm.fabs.v4f32(<4 x float> %ctp4_raw)

  ; Sample discrete lobe p in 0..3 with remapped uc
  %ap_pdf_v = load <4 x float>, ptr %pdf4, align 16
  %p0v = extractelement <4 x float> %ap_pdf_v, i32 0
  %p1v = extractelement <4 x float> %ap_pdf_v, i32 1
  %p2v = extractelement <4 x float> %ap_pdf_v, i32 2
  %p3v = extractelement <4 x float> %ap_pdf_v, i32 3
  %c0 = fcmp olt float %uc_in, %p0v
  %p0_pos = fcmp ogt float %p0v, 0.0
  %pick0_ok = and i1 %c0, %p0_pos
  br i1 %pick0_ok, label %pick0, label %chk1
pick0:
  %u_r0 = fdiv contract nsz float %uc_in, %p0v
  br label %picked
chk1:
  %u1a = fsub contract nsz float %uc_in, %p0v
  %c1 = fcmp olt float %u1a, %p1v
  %p1_pos = fcmp ogt float %p1v, 0.0
  %pick1_ok = and i1 %c1, %p1_pos
  br i1 %pick1_ok, label %pick1, label %chk2
pick1:
  %u_r1 = fdiv contract nsz float %u1a, %p1v
  br label %picked
chk2:
  %u2a = fsub contract nsz float %u1a, %p1v
  %c2 = fcmp olt float %u2a, %p2v
  %p2_pos = fcmp ogt float %p2v, 0.0
  %pick2_ok = and i1 %c2, %p2_pos
  br i1 %pick2_ok, label %pick2, label %pick3
pick2:
  %u_r2 = fdiv contract nsz float %u2a, %p2v
  br label %picked
pick3:
  %u3a = fsub contract nsz float %u2a, %p2v
  %p3s = call float @clamp_nan_b(float %p3v, float 0x3EB0C6F7A0000000, float 1.0)
  %u_r3 = fdiv contract nsz float %u3a, %p3s
  br label %picked

picked:
  %p_sel = phi i32 [ 0, %pick0 ], [ 1, %pick1 ], [ 2, %pick2 ], [ 3, %pick3 ]
  %uc_rem0 = phi float [ %u_r0, %pick0 ], [ %u_r1, %pick1 ], [ %u_r2, %pick2 ], [ %u_r3, %pick3 ]
  %uc_rem = call float @pbrt_clampf(float %uc_rem0, float 0.0, float 0x3FEFFF2E40000000)

  %stpo = extractelement <4 x float> %stp4, i32 %p_sel
  %ctpo = extractelement <4 x float> %ctp4, i32 %p_sel

  ; Sample Mp for theta_i using precomputed inv_v_vec
  %inv_vp_s0 = extractelement <4 x float> %inv_v_vec, i32 %p_sel
  %inv_vp_ok = fcmp ogt float %inv_vp_s0, 0.0
  %inv_vp_s = select i1 %inv_vp_ok, float %inv_vp_s0, float 100000.0
  %vp_s = fdiv contract nsz float 1.0, %inv_vp_s
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %u0m = call float @llvm.maxnum.f32(float %u0, float 0x3EE4F8B580000000) ; max(u0, 1e-5)
  %omu0 = fsub contract nsz float 1.0, %u0
  %n2ov = fmul contract nsz float -2.0, %inv_vp_s
  %en2ov = call float @lml_expf(float %n2ov)
  %lg_arg = call contract nsz float @llvm.fmuladd.f32(float %omu0, float %en2ov, float %u0m)
  %lg_v = call float @lml_logf(float %lg_arg)
  %cosT = call contract nsz float @llvm.fmuladd.f32(float %vp_s, float %lg_v, float 1.0)
  %cosT2 = fmul contract nsz float %cosT, %cosT
  %om_cT2 = fsub contract nsz float 1.0, %cosT2
  %sinT = call float @lml_safe_sqrtf(float %om_cT2)
  %a_phi = fmul contract nsz float 0x401921FB60000000, %u1
  %cosP = call float @lml_cosf(float %a_phi)
  %ncT = fneg contract nsz float %cosT
  %sti0 = fmul contract nsz float %ncT, %stpo
  %sTcP = fmul contract nsz float %sinT, %cosP
  %sti = call contract nsz float @llvm.fmuladd.f32(float %sTcP, float %ctpo, float %sti0)
  %sti2 = fmul contract nsz float %sti, %sti
  %om_sti2 = fsub contract nsz float 1.0, %sti2
  %cti = call float @lml_safe_sqrtf(float %om_sti2)

  ; Sample Np for dphi
  %lt3 = icmp slt i32 %p_sel, 3
  br i1 %lt3, label %dphi_lobe, label %dphi_unif
dphi_lobe:
  %phip_s = call float @hair_phi(i32 %p_sel, float %go, float %gt)
  %tl_s = call float @hair_sample_trimmed_logistic_e(float %uc_rem, float %sv_cl, float %e_pi)
  %dp_l = fadd contract nsz float %phip_s, %tl_s
  br label %dphi_done
dphi_unif:
  %dp_u = fmul contract nsz float 0x401921FB60000000, %uc_rem
  br label %dphi_done
dphi_done:
  %dphi = phi float [ %dp_l, %dphi_lobe ], [ %dp_u, %dphi_unif ]
  %phi_i = fadd contract nsz float %phi_o, %dphi
  %sc_pi = call { float, float } @pbrt_fast_sincosf(float %phi_i)
  %spi = extractvalue { float, float } %sc_pi, 0
  %cpi = extractvalue { float, float } %sc_pi, 1
  %wiy = fmul contract nsz float %cti, %cpi
  %wiz = fmul contract nsz float %cti, %spi
  %wi = call %struct.Vec3f @pbrt_vec3_make(float %sti, float %wiy, float %wiz)

  ; Vectorized 4-lobe combined f and pdf evaluation
  %mp4 = call <4 x float> @hair_mp4_fast(float %cti, <4 x float> %ctp4, float %sti, <4 x float> %stp4, <4 x float> %inv_v_vec, <4 x float> %mpc_vec, <4 x i1> %sm_vec)
  %np4 = call <4 x float> @hair_np4_fast(float %dphi, float %inv_sv, float %inv_norm_os, float %go, float %gt)
  %mn4 = fmul contract nsz <4 x float> %mp4, %np4

  %p_vec = fmul contract nsz <4 x float> %mn4, %ap_pdf_v
  %pv0 = extractelement <4 x float> %p_vec, i32 0
  %pv1 = extractelement <4 x float> %p_vec, i32 1
  %pv2 = extractelement <4 x float> %p_vec, i32 2
  %pv3 = extractelement <4 x float> %p_vec, i32 3
  %ps01 = fadd contract nsz float %pv0, %pv1
  %ps23 = fadd contract nsz float %pv2, %pv3
  %pdf_fin = fadd contract nsz float %ps01, %ps23

  %ap0_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 0
  %ap1_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 1
  %ap2_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 2
  %ap3_p = getelementptr inbounds [4 x <4 x float>], ptr %ap4, i64 0, i64 3
  %ap0_v = load <4 x float>, ptr %ap0_p, align 16
  %ap1_v = load <4 x float>, ptr %ap1_p, align 16
  %ap2_v = load <4 x float>, ptr %ap2_p, align 16
  %ap3_v = load <4 x float>, ptr %ap3_p, align 16
  %vmn0 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> zeroinitializer
  %vmn1 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> <i32 1, i32 1, i32 1, i32 1>
  %vmn2 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> <i32 2, i32 2, i32 2, i32 2>
  %vmn3 = shufflevector <4 x float> %mn4, <4 x float> poison, <4 x i32> <i32 3, i32 3, i32 3, i32 3>
  %ft0 = fmul contract nsz <4 x float> %vmn0, %ap0_v
  %ft1 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vmn1, <4 x float> %ap1_v, <4 x float> %ft0)
  %ft2 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vmn2, <4 x float> %ap2_v, <4 x float> %ft1)
  %ftot = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %vmn3, <4 x float> %ap3_v, <4 x float> %ft2)

  %acw = call float @llvm.fabs.f32(float %wiz)
  %gt0 = fcmp ogt float %acw, 0.0
  %vac = call <4 x float> @spec_splat(float %acw)
  %fdiv_v = fdiv contract nsz <4 x float> %ftot, %vac
  %f_fin = select i1 %gt0, <4 x float> %fdiv_v, <4 x float> %ftot

  %r0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_fin, 0
  %r1 = insertvalue %struct.BSDFSample %r0, %struct.Vec3f %wi, 1
  %r2 = insertvalue %struct.BSDFSample %r1, float %pdf_fin, 2
  %r3 = insertvalue %struct.BSDFSample %r2, i32 1, 3 ; glossy reflection (non-delta)
  %r4 = insertvalue %struct.BSDFSample %r3, float 1.0, 4
  ret %struct.BSDFSample %r4
}

; ThinDielectricBxDF::Sample_f (exact pbrt-v4)
define internal %struct.BSDFSample @thin_dielectric_sample(%struct.Vec3f %wo, float %uc, float %eta_in) nounwind memory(none) {
entry:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %ac = call float @llvm.fabs.f32(float %woz)
  %acz = fcmp ule float %ac, 0.0
  br i1 %acz, label %fail, label %eval
fail:
  ret %struct.BSDFSample zeroinitializer
eval:
  %eta = call float @safe_eta_b(float %eta_in)
  %R0 = call float @pbrt_fresnel_dielectric(float %ac, float %eta)
  %T0 = fsub float 1.0, %R0
  %R02 = fmul float %R0, %R0
  %omR2 = fsub float 1.0, %R02
  %lt1_0 = fcmp olt float %R0, 1.0
  %lt1_1 = fcmp ogt float %omR2, 0.0
  %lt1 = and i1 %lt1_0, %lt1_1
  %T02 = fmul float %T0, %T0
  %num = fmul float %T02, %R0
  %add_r = fdiv float %num, %omR2
  %R_m = fadd float %R0, %add_r
  %R = select i1 %lt1, float %R_m, float %R0
  %T = fsub float 1.0, %R
  %pick_r = fcmp olt float %uc, %R
  br i1 %pick_r, label %do_r, label %do_t
do_r:
  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %nwx = fneg float %wox
  %nwy = fneg float %woy
  %wir = call %struct.Vec3f @pbrt_vec3_make(float %nwx, float %nwy, float %woz)
  %vr = fdiv float %R, %ac
  %fr = call <4 x float> @spec_splat(float %vr)
  %sr0 = insertvalue %struct.BSDFSample undef, <4 x float> %fr, 0
  %sr1 = insertvalue %struct.BSDFSample %sr0, %struct.Vec3f %wir, 1
  %sr2 = insertvalue %struct.BSDFSample %sr1, float %R, 2
  %sr3 = insertvalue %struct.BSDFSample %sr2, i32 5, 3 ; refl | spec
  %sr4 = insertvalue %struct.BSDFSample %sr3, float 1.0, 4
  ret %struct.BSDFSample %sr4
do_t:
  %wit = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wo)
  %vt = fdiv float %T, %ac
  %ft = call <4 x float> @spec_splat(float %vt)
  %st0 = insertvalue %struct.BSDFSample undef, <4 x float> %ft, 0
  %st1 = insertvalue %struct.BSDFSample %st0, %struct.Vec3f %wit, 1
  %st2 = insertvalue %struct.BSDFSample %st1, float %T, 2
  %st3 = insertvalue %struct.BSDFSample %st2, i32 6, 3 ; trans | spec
  %st4 = insertvalue %struct.BSDFSample %st3, float 1.0, 4
  ret %struct.BSDFSample %st4
}

; ============================================================================
; Canonical Pure-Delta Material Classification (shared across all integrators)
; ============================================================================

define internal %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr, i32 %reg) nounwind memory(none) alwaysinline {
entry:
  %do_r0 = icmp ne i32 %reg, 0
  %do_r = call i1 @llvm.expect.i1(i1 %do_r0, i1 false)
  br i1 %do_r, label %reg_tr, label %ret_orig
reg_tr:
  %r = call %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz %tr)
  ret %struct.TrowbridgeReitz %r
ret_orig:
  ret %struct.TrowbridgeReitz %tr
}

define internal i32 @mat_is_pure_delta_rec(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %reg, i32 %depth) nounwind memory(read) {
entry:
  %bad0 = icmp eq ptr %mats, null
  %bad1 = icmp slt i32 %mat_id, 0
  %bad2 = icmp sge i32 %mat_id, %n_mats
  %bad3 = icmp sge i32 %depth, 8
  %b01 = or i1 %bad0, %bad1
  %b23 = or i1 %bad2, %bad3
  %bad = or i1 %b01, %b23
  br i1 %bad, label %ret0, label %go
ret0:
  ret i32 0
ret1:
  ret i32 1
go:
  %m64 = sext i32 %mat_id to i64
  %mp = getelementptr %struct.PbrtMaterial, ptr %mats, i64 %m64
  %kp = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 0
  %kind = load i32, ptr %kp, align 4
  switch i32 %kind, label %ret0 [
    i32 1, label %chk_cond
    i32 2, label %chk_diel
    i32 8, label %ret1
    i32 9, label %chk_mix
  ]
chk_cond:
  %reg_c = icmp ne i32 %reg, 0
  br i1 %reg_c, label %ret0, label %chk_cond_raw
chk_cond_raw:
  %rup_c = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %rvp_c = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %rmp_c = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %ru_c = load float, ptr %rup_c, align 4
  %rv_c = load float, ptr %rvp_c, align 4
  %rm_c = load i32, ptr %rmp_c, align 4
  %tr_c = call %struct.TrowbridgeReitz @make_tr_aniso(float %ru_c, float %rv_c, i32 %rm_c)
  %sm_c = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr_c)
  %rc = zext i1 %sm_c to i32
  ret i32 %rc
chk_diel:
  %etap_e = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 9
  %rmp_e = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %eta_e = load float, ptr %etap_e, align 4
  %rm_e = load i32, ptr %rmp_e, align 4
  %sp_e = and i32 %rm_e, 65280
  %no_sp_e = icmp eq i32 %sp_e, 0
  %e1_raw = fcmp oeq float %eta_e, 1.0
  %e1 = and i1 %e1_raw, %no_sp_e
  %reg_e = icmp ne i32 %reg, 0
  br i1 %reg_e, label %chk_diel_reg, label %chk_diel_raw
chk_diel_reg:
  %re_r = zext i1 %e1 to i32
  ret i32 %re_r
chk_diel_raw:
  %rup_e = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %rvp_e = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %ru_e = load float, ptr %rup_e, align 4
  %rv_e = load float, ptr %rvp_e, align 4
  %tr_e = call %struct.TrowbridgeReitz @make_tr_aniso(float %ru_e, float %rv_e, i32 %rm_e)
  %sm_e = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr_e)
  %de = or i1 %sm_e, %e1
  %re = zext i1 %de to i32
  ret i32 %re
chk_mix:
  %t0p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %t1p = getelementptr %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %ma = load i32, ptr %t0p, align 4
  %mb = load i32, ptr %t1p, align 4
  %d1 = add i32 %depth, 1
  %da = call i32 @mat_is_pure_delta_rec(ptr %mats, i32 %n_mats, i32 %ma, i32 %reg, i32 %d1)
  %db = call i32 @mat_is_pure_delta_rec(ptr %mats, i32 %n_mats, i32 %mb, i32 %reg, i32 %d1)
  %both = and i32 %da, %db
  ret i32 %both
}

define dso_local i32 @pbrt_mat_is_pure_delta_reg(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %reg) nounwind memory(read) {
entry:
  %r = call i32 @mat_is_pure_delta_rec(ptr %mats, i32 %n_mats, i32 %mat_id, i32 %reg, i32 0)
  ret i32 %r
}

define dso_local i32 @pbrt_mat_is_pure_delta(ptr %mats, i32 %n_mats, i32 %mat_id) nounwind memory(read) {
entry:
  %r = call i32 @mat_is_pure_delta_rec(ptr %mats, i32 %n_mats, i32 %mat_id, i32 0, i32 0)
  ret i32 %r
}

; Dielectric interface helpers for SubsurfaceMaterial BSSRDF entry in path/volpath
define dso_local i32 @pbrt_dielectric_is_smooth_reg(ptr captures(none) %mp, i32 %reg) nounwind memory(read) {
entry:
  %null_m = icmp eq ptr %mp, null
  br i1 %null_m, label %ret1, label %go
ret1:
  ret i32 1
go:
  %bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %bflags = load i32, ptr %bfp, align 4
  %eta = call float @mat_load_eta(ptr %mp)
  %e1 = fcmp oeq float %eta, 1.0
  %is_reg = icmp ne i32 %reg, 0
  br i1 %is_reg, label %ret_reg, label %chk_tr
ret_reg:
  %rr = zext i1 %e1 to i32
  ret i32 %rr
chk_tr:
  %tr = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %bflags)
  %sm = call i1 @tr_is_smooth(%struct.TrowbridgeReitz %tr)
  %is_d = or i1 %sm, %e1
  %r = zext i1 %is_d to i32
  ret i32 %r
}

define dso_local i32 @pbrt_dielectric_is_smooth(ptr captures(none) %mp) nounwind memory(read) {
entry:
  %r = call i32 @pbrt_dielectric_is_smooth_reg(ptr %mp, i32 0)
  ret i32 %r
}

define dso_local <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr captures(none) %mp, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, i32 %mode, float %lam0, i32 %reg, ptr captures(none) %out_pdf) nounwind {
entry:
  %null_m = icmp eq ptr %mp, null
  br i1 %null_m, label %ret0, label %go
ret0:
  %wp0 = icmp ne ptr %out_pdf, null
  br i1 %wp0, label %ret0_st, label %ret0_fin
ret0_st:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret0_fin
ret0_fin:
  ret <4 x float> zeroinitializer
go:
  %fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wo = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wo_w)
  %wi = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wi_w)
  %bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %bflags = load i32, ptr %bfp, align 4
  %eta = call float @mat_load_eta_lam(ptr %mp, float %lam0)
  %tr0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %bflags)
  %tr = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr0, i32 %reg)
  %want_p = icmp ne ptr %out_pdf, null
  br i1 %want_p, label %do_fp, label %do_f
do_fp:
  %rfp = call <4 x float> @dielectric_f_and_pdf_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta, i32 %mode, i32 3, ptr %out_pdf)
  ret <4 x float> %rfp
do_f:
  %rf = call <4 x float> @dielectric_f_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta, i32 %mode)
  ret <4 x float> %rf
}

define dso_local <4 x float> @pbrt_dielectric_f_and_pdf_world(ptr captures(none) %mp, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, i32 %mode, ptr captures(none) %out_pdf) nounwind {
entry:
  %r = call <4 x float> @pbrt_dielectric_f_and_pdf_world_reg(ptr %mp, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, i32 %mode, float 550.0, i32 0, ptr %out_pdf)
  ret <4 x float> %r
}

define dso_local float @pbrt_dielectric_pdf_world(ptr captures(none) %mp, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w) nounwind {
entry:
  %null_m = icmp eq ptr %mp, null
  br i1 %null_m, label %ret0, label %go
ret0:
  ret float 0.0
go:
  %fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wo = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wo_w)
  %wi = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wi_w)
  %bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %bflags = load i32, ptr %bfp, align 4
  %eta = call float @mat_load_eta(ptr %mp)
  %tr = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %bflags)
  %p = call float @dielectric_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr, float %eta)
  ret float %p
}

define dso_local %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr captures(none) %mp, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, i32 %mode, float %lam0, i32 %reg) nounwind {
entry:
  %null_m = icmp eq ptr %mp, null
  br i1 %null_m, label %ret0, label %go
ret0:
  ret %struct.BSDFSample zeroinitializer
go:
  %fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wo = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wo_w)
  %bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %bflags = load i32, ptr %bfp, align 4
  %eta = call float @mat_load_eta_lam(ptr %mp, float %lam0)
  %tr0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %bflags)
  %tr = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr0, i32 %reg)
  %bs = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr, float %eta, i32 %mode, i32 3)
  %wi_loc = extractvalue %struct.BSDFSample %bs, 1
  %wi_w = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %wi_loc)
  %bs_w = insertvalue %struct.BSDFSample %bs, %struct.Vec3f %wi_w, 1
  ret %struct.BSDFSample %bs_w
}

define dso_local %struct.BSDFSample @pbrt_dielectric_sample_world(ptr captures(none) %mp, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, i32 %mode) nounwind {
entry:
  %r = call %struct.BSDFSample @pbrt_dielectric_sample_world_reg(ptr %mp, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, i32 %mode, float 550.0, i32 0)
  ret %struct.BSDFSample %r
}

; Lazy helpers to read pre-baked spectra & TR alphas with unbaked fallback (zero unneeded field loads!)
define internal float @mat_load_eta(ptr captures(none) %mp) nounwind memory(read) alwaysinline {
entry:
  %etap = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 9
  %eta_raw = load float, ptr %etap, align 4
  %eta = call float @safe_eta_b(float %eta_raw)
  ret float %eta
}

define internal float @mat_eval_spectral_eta(ptr captures(none) %mp, i32 %sp_id, i32 %f12, float %lam0) nounwind memory(read) noinline cold {
entry:
  %is_named = icmp sle i32 %sp_id, 88
  br i1 %is_named, label %do_named, label %chk_inl
do_named:
  %ns_id = sub nsw i32 %sp_id, 1
  %v_nm = call float @pbrt_named_spectrum_eval(i32 %ns_id, float %lam0)
  br label %finish
chk_inl:
  %is_inl = icmp eq i32 %sp_id, 89
  br i1 %is_inl, label %do_inl, label %fb
do_inl:
  %cnt_sh = lshr i32 %f12, 16
  %cnt = and i32 %cnt_sh, 255
  %b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %v_in = call float @pbrt_eval_spectrum_pairs_clamped(ptr %b0p, i32 %cnt, float %lam0)
  br label %finish
fb:
  %etap = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 9
  %v_fb = load float, ptr %etap, align 4
  br label %finish
finish:
  %v = phi float [ %v_nm, %do_named ], [ %v_in, %do_inl ], [ %v_fb, %fb ]
  %ok0 = fcmp ogt float %v, 0.0
  %ok1 = fcmp olt float %v, 0x7FF0000000000000
  %ok = and i1 %ok0, %ok1
  %res = select i1 %ok, float %v, float 1.0
  ret float %res
}

define internal float @mat_load_eta_lam(ptr captures(none) %mp, float %lam0) nounwind memory(read) alwaysinline {
entry:
  %rmp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %f12 = load i32, ptr %rmp, align 4
  %sp_sh = lshr i32 %f12, 8
  %sp_id = and i32 %sp_sh, 255
  %is_sp0 = icmp ne i32 %sp_id, 0
  %is_sp = call i1 @llvm.expect.i1(i1 %is_sp0, i1 false)
  br i1 %is_sp, label %do_spec, label %do_const
do_spec:
  %es = call float @mat_eval_spectral_eta(ptr %mp, i32 %sp_id, i32 %f12, float %lam0)
  ret float %es
do_const:
  %ec = call float @mat_load_eta(ptr %mp)
  ret float %ec
}

define dso_local float @pbrt_mat_eval_eta(ptr captures(none) %mp, float %lam0) nounwind memory(read) {
entry:
  %null_m = icmp eq ptr %mp, null
  br i1 %null_m, label %ret1, label %go
ret1:
  ret float 1.5
go:
  %r = call float @mat_load_eta_lam(ptr %mp, float %lam0)
  ret float %r
}

define internal %struct.TrowbridgeReitz @mat_load_tr0_cdiff(ptr captures(none) %mp, i32 %bflags, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns) nounwind alwaysinline {
entry:
  %hb = and i32 %bflags, 8
  %is_b = icmp ne i32 %hb, 0
  %is_b_exp = call i1 @llvm.expect.i1(i1 %is_b, i1 true)
  br i1 %is_b_exp, label %bk, label %dyn
bk:
  %bep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %ev = load <4 x float>, ptr %bep, align 4
  %ax = extractelement <4 x float> %ev, i32 0
  %ay = extractelement <4 x float> %ev, i32 1
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %ax, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %ay, 1
  ret %struct.TrowbridgeReitz %t1
dyn:
  %t1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %t2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %rup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %rvp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %rmp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %tu = load i32, ptr %t1p, align 4
  %tv = load i32, ptr %t2p, align 4
  %ru_fb = load float, ptr %rup, align 4
  %rv_fb = load float, ptr %rvp, align 4
  %remap = load i32, ptr %rmp, align 4
  %ru = call float @eval_texture_float_full(ptr %textures, i32 %tu, float %ru_fb, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %same_t = icmp eq i32 %tv, %tu
  %tv_has = icmp sge i32 %tv, 0
  %same_fb = fcmp oeq float %rv_fb, %ru_fb
  %reuse0 = or i1 %tv_has, %same_fb
  %reuse = and i1 %same_t, %reuse0
  br i1 %reuse, label %make, label %eval_v
eval_v:
  %rv_e = call float @eval_texture_float_full(ptr %textures, i32 %tv, float %rv_fb, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  br label %make
make:
  %rv = phi float [ %ru, %dyn ], [ %rv_e, %eval_v ]
  %r = call %struct.TrowbridgeReitz @make_tr_aniso(float %ru, float %rv, i32 %remap)
  ret %struct.TrowbridgeReitz %r
}

define internal %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr captures(none) %mp, i32 %bflags) nounwind memory(read) alwaysinline {
entry:
  %hb = and i32 %bflags, 8
  %is_b = icmp ne i32 %hb, 0
  %is_b_exp = call i1 @llvm.expect.i1(i1 %is_b, i1 true)
  br i1 %is_b_exp, label %bk, label %dyn
bk:
  %bep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %ev = load <4 x float>, ptr %bep, align 4
  %ax = extractelement <4 x float> %ev, i32 0
  %ay = extractelement <4 x float> %ev, i32 1
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %ax, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %ay, 1
  ret %struct.TrowbridgeReitz %t1
dyn:
  %rup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %rvp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %rmp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %ru = load float, ptr %rup, align 4
  %rv = load float, ptr %rvp, align 4
  %remap = load i32, ptr %rmp, align 4
  %r = call %struct.TrowbridgeReitz @make_tr_aniso(float %ru, float %rv, i32 %remap)
  ret %struct.TrowbridgeReitz %r
}

define internal %struct.TrowbridgeReitz @mat_load_tr0_iso(ptr captures(none) %mp, i32 %bflags) nounwind memory(read) alwaysinline {
entry:
  %hb = and i32 %bflags, 8
  %is_b = icmp ne i32 %hb, 0
  %is_b_exp = call i1 @llvm.expect.i1(i1 %is_b, i1 true)
  br i1 %is_b_exp, label %bk, label %dyn
bk:
  %bep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %ev = load <4 x float>, ptr %bep, align 4
  %ax = extractelement <4 x float> %ev, i32 0
  %ay = extractelement <4 x float> %ev, i32 1
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %ax, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %ay, 1
  ret %struct.TrowbridgeReitz %t1
dyn:
  %rup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %rmp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %ru = load float, ptr %rup, align 4
  %remap = load i32, ptr %rmp, align 4
  %r = call %struct.TrowbridgeReitz @make_tr(float %ru, i32 %remap)
  ret %struct.TrowbridgeReitz %r
}

define internal %struct.TrowbridgeReitz @mat_load_tr1(ptr captures(none) %mp, i32 %bflags) nounwind memory(read) alwaysinline {
entry:
  %hb = and i32 %bflags, 8
  %is_b = icmp ne i32 %hb, 0
  %is_b_exp = call i1 @llvm.expect.i1(i1 %is_b, i1 true)
  br i1 %is_b_exp, label %bk, label %dyn
bk:
  %bep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %ev = load <4 x float>, ptr %bep, align 4
  %ax = extractelement <4 x float> %ev, i32 2
  %ay = extractelement <4 x float> %ev, i32 3
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %ax, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %ay, 1
  ret %struct.TrowbridgeReitz %t1
dyn:
  %rvp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %rmp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 12
  %rv = load float, ptr %rvp, align 4
  %remap = load i32, ptr %rmp, align 4
  %r = call %struct.TrowbridgeReitz @make_tr(float %rv, i32 %remap)
  ret %struct.TrowbridgeReitz %r
}

define internal <4 x float> @mat_eval_albedo_r0(ptr captures(none) %mp, i32 %bflags, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams) nounwind alwaysinline {
entry:
  %hb = and i32 %bflags, 1
  %is_b = icmp ne i32 %hb, 0
  br i1 %is_b, label %bk, label %dyn
bk:
  %b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %poly = load <4 x float>, ptr %b0p, align 4
  %sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly, <4 x float> %lams)
  ret <4 x float> %sb
dyn:
  %t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %tex_r = load i32, ptr %t0p, align 4
  %rgb_r0 = load %struct.Vec3f, ptr %r0p, align 4
  %cr = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %tex_r, %struct.Vec3f %rgb_r0, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %sd = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %cr, <4 x float> %lams)
  ret <4 x float> %sd
}

define internal <4 x float> @dtrans_eval_baked_poly4(ptr captures(none) %poly_p, i32 %bflags, <4 x float> %lams) nounwind memory(read) alwaysinline {
entry:
  %poly = load <4 x float>, ptr %poly_p, align 4
  %s0 = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly, <4 x float> %lams)
  %need_cl0 = and i32 %bflags, 4
  %need_cl = icmp ne i32 %need_cl0, 0
  br i1 %need_cl, label %do_clamp, label %ret_s0
do_clamp:
  %one4 = call <4 x float> @spec_splat(float 1.0)
  %gt1 = fcmp ogt <4 x float> %s0, %one4
  %s1 = select <4 x i1> %gt1, <4 x float> %one4, <4 x float> %s0
  ret <4 x float> %s1
ret_s0:
  ret <4 x float> %s0
}

define internal <4 x float> @dtrans_apply_scale(<4 x float> %s0, ptr captures(none) %mp, float %f10_val) nounwind memory(read) alwaysinline {
entry:
  %f3p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %has_sc = load i32, ptr %f3p, align 4
  %use_sc = icmp eq i32 %has_sc, 1
  br i1 %use_sc, label %chk_one, label %ret_orig
chk_one:
  %is_one = fcmp oeq float %f10_val, 1.0
  br i1 %is_one, label %ret_orig, label %do_scale
do_scale:
  %sc_cl = call float @clamp_nan_b(float %f10_val, float 0.0, float 0x47EFFFFFE0000000)
  %is_z = fcmp ole float %sc_cl, 0.0
  br i1 %is_z, label %ret_zero, label %mul_sc
ret_zero:
  ret <4 x float> zeroinitializer
mul_sc:
  %vsc = call <4 x float> @spec_splat(float %sc_cl)
  %s1 = fmul <4 x float> %s0, %vsc
  %gt1_sc = fcmp ogt float %sc_cl, 1.0
  br i1 %gt1_sc, label %do_clamp, label %ret_s1
do_clamp:
  %one4 = call <4 x float> @spec_splat(float 1.0)
  %gt1 = fcmp ogt <4 x float> %s1, %one4
  %s2 = select <4 x i1> %gt1, <4 x float> %one4, <4 x float> %s1
  ret <4 x float> %s2
ret_s1:
  ret <4 x float> %s1
ret_orig:
  ret <4 x float> %s0
}

define internal <4 x float> @mat_eval_albedo_r2(ptr captures(none) %mp, i32 %bflags, <4 x float> %lams) nounwind memory(read) alwaysinline {
entry:
  %hb = and i32 %bflags, 4
  %is_b = icmp ne i32 %hb, 0
  br i1 %is_b, label %bk, label %dyn
bk:
  %b2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 15
  %poly = load <4 x float>, ptr %b2p, align 4
  %sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly, <4 x float> %lams)
  ret <4 x float> %sb
dyn:
  %r2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 6
  %rgb_a0 = load %struct.Vec3f, ptr %r2p, align 4
  %sd = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %rgb_a0, <4 x float> %lams)
  ret <4 x float> %sd
}

; Convert textured conductor/coatedconductor reflectance r(lambda) to k = 2*sqrt(r)/sqrt(1-r) (eta = 1),
; matching pbrt-v4 ConductorMaterial::GetBxDF & CoatedConductorMaterial::GetBxDF
define internal <4 x float> @cond_eval_tex_refl_k(ptr captures(none) %textures, i32 %tex_r, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams) nounwind {
entry:
  %grey = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.5, float 0.5)
  %cr = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %tex_r, %struct.Vec3f %grey, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %r0 = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %cr, <4 x float> %lams)
  %z4 = call <4 x float> @spec_splat(float 0.0)
  %hi4 = call <4 x float> @spec_splat(float 0x3FEFFF2E40000000) ; 0.9999f
  %one4 = call <4 x float> @spec_splat(float 1.0)
  %two4 = call <4 x float> @spec_splat(float 2.0)
  %r1 = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %r0, <4 x float> %z4)
  %r = call <4 x float> @llvm.minnum.v4f32(<4 x float> %r1, <4 x float> %hi4)
  %omr = fsub <4 x float> %one4, %r
  %sr = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %r)
  %somr = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %omr)
  %num = fmul <4 x float> %two4, %sr
  %k = fdiv <4 x float> %num, %somr
  ret <4 x float> %k
}

define internal <4 x float> @mat_eval_unb_r0(ptr captures(none) %mp, i32 %bflags, <4 x float> %lams) nounwind memory(read) alwaysinline {
entry:
  %hb = and i32 %bflags, 1
  %is_b = icmp ne i32 %hb, 0
  br i1 %is_b, label %bk, label %dyn
bk:
  %b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %poly = load <4 x float>, ptr %b0p, align 4
  %sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly, <4 x float> %lams)
  ret <4 x float> %sb
dyn:
  %r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %rgb_r0 = load %struct.Vec3f, ptr %r0p, align 4
  %sd = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %rgb_r0, <4 x float> %lams)
  ret <4 x float> %sd
}

define internal <4 x float> @mat_eval_unb_r1(ptr captures(none) %mp, i32 %bflags, <4 x float> %lams) nounwind memory(read) alwaysinline {
entry:
  %hb = and i32 %bflags, 2
  %is_b = icmp ne i32 %hb, 0
  br i1 %is_b, label %bk, label %dyn
bk:
  %b1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %poly = load <4 x float>, ptr %b1p, align 4
  %sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %poly, <4 x float> %lams)
  ret <4 x float> %sb
dyn:
  %r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %rgb_t0 = load %struct.Vec3f, ptr %r1p, align 4
  %sd = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %rgb_t0, <4 x float> %lams)
  ret <4 x float> %sd
}

; ============================================================================
; Unified World-Space Material BSDF Entrypoints (+ _ex / _full / _f_and_pdf_full)
; ============================================================================

define internal <4 x float> @bsdf_f_and_pdf_rec(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 %reg, i32 %depth, ptr captures(none) %out_pdf) nounwind {
entry:
  %pa_a = alloca float, align 4
  %pb_a = alloca float, align 4
  %bad0 = icmp eq ptr %mats, null
  %bad1 = icmp slt i32 %mat_id, 0
  %bad2 = icmp sge i32 %depth, 8
  %b01 = or i1 %bad0, %bad1
  %bad = or i1 %b01, %bad2
  br i1 %bad, label %ret0, label %go
go:
  %m64 = zext nneg i32 %mat_id to i64
  %mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64
  %kind = load i32, ptr %mp, align 4
  %want_pdf = icmp ne ptr %out_pdf, null

  ; Fast no-frame dispatch first: Interface(6)/ThinDielectric(8)/Mix(9)/Diffuse(0)/DiffuseTransmission(3)
  switch i32 %kind, label %build_frame [
    i32 0, label %m_diff
    i32 3, label %m_dtrans
    i32 6, label %ret0
    i32 8, label %ret0
    i32 9, label %m_mix
  ]

build_frame:
  %fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wo = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wo_w)
  %wi = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wi_w)
  switch i32 %kind, label %m_diff [
    i32 1, label %m_cond
    i32 2, label %m_diel
    i32 4, label %m_cdiff
    i32 5, label %m_ccond
    i32 7, label %m_hair
    i32 10, label %m_sss
    i32 11, label %m_meas
  ]

m_mix:
  %mt0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %mt1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %mt2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %mrup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %tex_r_mx = load i32, ptr %mt0p, align 4
  %tex_t_mx = load i32, ptr %mt1p, align 4
  %amt_tid_f = load i32, ptr %mt2p, align 4
  %ru_mx = load float, ptr %mrup, align 4
  %amt0_f = call float @eval_texture_float_full(ptr %textures, i32 %amt_tid_f, float %ru_mx, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %amt_f = call float @clamp_nan_b(float %amt0_f, float 0.0, float 1.0)
  %oma_f = fsub float 1.0, %amt_f
  %d1_f = add nuw nsw i32 %depth, 1
  store float 0.0, ptr %pa_a, align 4
  store float 0.0, ptr %pb_a, align 4
  %pa_dst = select i1 %want_pdf, ptr %pa_a, ptr null
  %pb_dst = select i1 %want_pdf, ptr %pb_a, ptr null
  %safe_a_f = icmp ne i32 %tex_r_mx, %mat_id
  %safe_a2_f = icmp sge i32 %tex_r_mx, 0
  %ok_a_f = and i1 %safe_a_f, %safe_a2_f
  br i1 %ok_a_f, label %mx_fa, label %mx_fa0
mx_fa:
  %fa_v = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %tex_r_mx, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 %reg, i32 %d1_f, ptr %pa_dst)
  br label %mx_chk_b
mx_fa0:
  br label %mx_chk_b
mx_chk_b:
  %fa_r = phi <4 x float> [ %fa_v, %mx_fa ], [ zeroinitializer, %mx_fa0 ]
  %safe_b_f = icmp ne i32 %tex_t_mx, %mat_id
  %safe_b2_f = icmp sge i32 %tex_t_mx, 0
  %ok_b_f = and i1 %safe_b_f, %safe_b2_f
  br i1 %ok_b_f, label %mx_fb, label %mx_fb0
mx_fb:
  %fb_v = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %tex_t_mx, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 %reg, i32 %d1_f, ptr %pb_dst)
  br label %mx_comb
mx_fb0:
  br label %mx_comb
mx_comb:
  %fb_r = phi <4 x float> [ %fb_v, %mx_fb ], [ zeroinitializer, %mx_fb0 ]
  %voma_f = call <4 x float> @spec_splat(float %oma_f)
  %vamt_f = call <4 x float> @spec_splat(float %amt_f)
  %ma_f = fmul contract nsz <4 x float> %fa_r, %voma_f
  %mb_f = fmul contract nsz <4 x float> %fb_r, %vamt_f
  %mf_r = fadd contract nsz <4 x float> %ma_f, %mb_f
  br i1 %want_pdf, label %mx_st_pdf, label %mx_ret
mx_st_pdf:
  %pav = load float, ptr %pa_a, align 4
  %pbv = load float, ptr %pb_a, align 4
  %def_a = fcmp olt float %pav, 0.0
  %def_b = fcmp olt float %pbv, 0.0
  %any_def = or i1 %def_a, %def_b
  %pm0 = fmul contract nsz float %oma_f, %pav
  %pm_tot = call contract nsz float @llvm.fmuladd.f32(float %amt_f, float %pbv, float %pm0)
  %pm_out = select i1 %any_def, float -1.0, float %pm_tot
  store float %pm_out, ptr %out_pdf, align 4
  br label %mx_ret
mx_ret:
  ret <4 x float> %mf_r

m_sss:
  %f_sss = call <4 x float> @pbrt_subsurface_f_tex(ptr %mp, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  br i1 %want_pdf, label %sss_p, label %sss_ret
sss_p:
  %p_sss = call float @pbrt_subsurface_pdf(ptr %mp, %struct.Vec3f %wo, %struct.Vec3f %wi)
  store float %p_sss, ptr %out_pdf, align 4
  br label %sss_ret
sss_ret:
  ret <4 x float> %f_sss

m_meas:
  %f_ms = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mp, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, ptr %out_pdf)
  ret <4 x float> %f_ms

m_hair:
  %h_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %h_bf = load i32, ptr %h_bfp, align 4
  %h_eta = call float @mat_load_eta(ptr %mp)
  %uv_v = extractvalue %struct.Vec2f %uv, 1
  %h0 = call contract nsz float @llvm.fmuladd.f32(float 2.0, float %uv_v, float -1.0)
  %h_v = call float @clamp_nan_b(float %h0, float -1.0, float 1.0)
  %h_bk0 = and i32 %h_bf, 1
  %h_is_bk = icmp ne i32 %h_bk0, 0
  %h_is_bk_exp = call i1 @llvm.expect.i1(i1 %h_is_bk, i1 true)
  br i1 %h_is_bk_exp, label %m_hair_bk, label %m_hair_dyn
m_hair_bk:
  %fh_bk = call <4 x float> @hair_eval_core(ptr %mp, i32 %h_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_v, float %h_eta, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, <4 x float> %lams, i1 false, <4 x float> zeroinitializer, i32 1, ptr %out_pdf)
  ret <4 x float> %fh_bk
m_hair_dyn:
  %hr0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %hrup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %hrvp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %h_rgb0 = load %struct.Vec3f, ptr %hr0p, align 4
  %h_ru = load float, ptr %hrup, align 4
  %h_rv = load float, ptr %hrvp, align 4
  %eum_h = extractvalue %struct.Vec3f %h_rgb0, 0
  %phe_h = extractvalue %struct.Vec3f %h_rgb0, 1
  %alp_h = extractvalue %struct.Vec3f %h_rgb0, 2
  %fh = call <4 x float> @hair_eval_core(ptr %mp, i32 %h_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_v, float %h_eta, float %eum_h, float %phe_h, float %alp_h, float %h_ru, float %h_rv, <4 x float> %lams, i1 false, <4 x float> zeroinitializer, i32 1, ptr %out_pdf)
  ret <4 x float> %fh

m_diff:
  ; Direct world-space dot products: 0 frame_from_xz, 0 sqrt, 0 div!
  %woz_d = call float @pbrt_vec3_dot(%struct.Vec3f %wo_w, %struct.Vec3f %ns)
  %wiz_d = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pz_d = fmul contract nsz float %woz_d, %wiz_d
  %sh_d = fcmp ogt float %pz_d, 0.0
  br i1 %sh_d, label %m_diff_ok, label %ret0
m_diff_ok:
  %d_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %d_bf = load i32, ptr %d_bfp, align 4
  %sr_d = call <4 x float> @mat_eval_albedo_r0(ptr %mp, i32 %d_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  %ipi = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %fd = fmul contract nsz <4 x float> %sr_d, %ipi
  br i1 %want_pdf, label %m_diff_p, label %m_diff_ret
m_diff_p:
  %aci_d = call float @llvm.fabs.f32(float %wiz_d)
  %pd_d = call float @pbrt_cosine_hemisphere_pdf(float %aci_d)
  store float %pd_d, ptr %out_pdf, align 4
  br label %m_diff_ret
m_diff_ret:
  ret <4 x float> %fd

m_cond:
  %c_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %c_bf = load i32, ptr %c_bfp, align 4
  %tr_c0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %c_bf)
  %tr_c = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_c0, i32 %reg)
  %c_b1 = and i32 %c_bf, 1
  %c_is_b = icmp ne i32 %c_b1, 0
  br i1 %c_is_b, label %m_cond_bk, label %m_cond_dyn
m_cond_bk:
  %cb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %cb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %c_pe = load <4 x float>, ptr %cb0p, align 4
  %c_pk = load <4 x float>, ptr %cb1p, align 4
  %eta_c_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %c_pe, <4 x float> %lams)
  %k_c_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %c_pk, <4 x float> %lams)
  br label %m_cond_go
m_cond_dyn:
  %c_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %c_tr = load i32, ptr %c_t0p, align 4
  %c_htr0 = icmp sge i32 %c_tr, 0
  %c_htr1 = icmp ne ptr %textures, null
  %c_htr = and i1 %c_htr0, %c_htr1
  br i1 %c_htr, label %m_cond_tex, label %m_cond_ek
m_cond_tex:
  %eta_c_tx = call <4 x float> @spec_splat(float 1.0)
  %k_c_tx = call <4 x float> @cond_eval_tex_refl_k(ptr %textures, i32 %c_tr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  br label %m_cond_go
m_cond_ek:
  %eta_c_ek = call <4 x float> @mat_eval_unb_r0(ptr %mp, i32 %c_bf, <4 x float> %lams)
  %k_c_ek = call <4 x float> @mat_eval_unb_r1(ptr %mp, i32 %c_bf, <4 x float> %lams)
  br label %m_cond_go
m_cond_go:
  %eta_c = phi <4 x float> [ %eta_c_bk, %m_cond_bk ], [ %eta_c_tx, %m_cond_tex ], [ %eta_c_ek, %m_cond_ek ]
  %k_c = phi <4 x float> [ %k_c_bk, %m_cond_bk ], [ %k_c_tx, %m_cond_tex ], [ %k_c_ek, %m_cond_ek ]
  br i1 %want_pdf, label %m_cond_fp, label %m_cond_f
m_cond_fp:
  %fc_fp = call <4 x float> @conductor_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_c, <4 x float> %eta_c, <4 x float> %k_c, ptr %out_pdf)
  ret <4 x float> %fc_fp
m_cond_f:
  %fc = call <4 x float> @conductor_f(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_c, <4 x float> %eta_c, <4 x float> %k_c)
  ret <4 x float> %fc

m_diel:
  %e_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %e_bf = load i32, ptr %e_bfp, align 4
  %e_lam0 = extractelement <4 x float> %lams, i32 0
  %e_eta = call float @mat_load_eta_lam(ptr %mp, float %e_lam0)
  %tr_e0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %e_bf)
  %tr_e = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_e0, i32 %reg)
  br i1 %want_pdf, label %m_diel_fp, label %m_diel_f
m_diel_fp:
  %fe_fp = call <4 x float> @dielectric_f_and_pdf_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_e, float %e_eta, i32 %mode, i32 3, ptr %out_pdf)
  ret <4 x float> %fe_fp
m_diel_f:
  %fe = call <4 x float> @dielectric_f_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_e, float %e_eta, i32 %mode)
  ret <4 x float> %fe

m_dtrans:
  ; Direct world-space dot products: 0 frame_from_xz, 0 sqrt, 0 div!
  %woz_dt = call float @pbrt_vec3_dot(%struct.Vec3f %wo_w, %struct.Vec3f %ns)
  %wiz_dt = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pz_dt = fmul contract nsz float %woz_dt, %wiz_dt
  %sh_dt = fcmp ogt float %pz_dt, 0.0
  %dt_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %dt_bf = load i32, ptr %dt_bfp, align 4
  %ipi_dt = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  br i1 %sh_dt, label %dt_r, label %dt_t
dt_r:
  %dt_rb1 = and i32 %dt_bf, 1
  %dt_r_isb = icmp ne i32 %dt_rb1, 0
  br i1 %dt_r_isb, label %dt_r_bk, label %dt_r_dy
dt_r_bk:
  %dt_b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %sr_dt_b = call <4 x float> @dtrans_eval_baked_poly4(ptr %dt_b0p, i32 %dt_bf, <4 x float> %lams)
  br label %dt_r_fin
dt_r_dy:
  %dt_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %dt_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %dt_thp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %dt_tr = load i32, ptr %dt_t0p, align 4
  %dt_rgbr = load %struct.Vec3f, ptr %dt_r0p, align 4
  %dt_th_r = load float, ptr %dt_thp, align 4
  %cr_dt_d = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %dt_tr, %struct.Vec3f %dt_rgbr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %sr_dt_d0 = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %cr_dt_d, <4 x float> %lams)
  %sr_dt_d = call <4 x float> @dtrans_apply_scale(<4 x float> %sr_dt_d0, ptr %mp, float %dt_th_r)
  br label %dt_r_fin
dt_r_fin:
  %sr_dt = phi <4 x float> [ %sr_dt_b, %dt_r_bk ], [ %sr_dt_d, %dt_r_dy ]
  %fdt_r = fmul contract nsz <4 x float> %sr_dt, %ipi_dt
  br label %dt_pdf_chk
dt_t:
  %dt_tb2 = and i32 %dt_bf, 2
  %dt_t_isb = icmp ne i32 %dt_tb2, 0
  br i1 %dt_t_isb, label %dt_t_bk, label %dt_t_dy
dt_t_bk:
  %dt_b1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %st_dt_b = call <4 x float> @dtrans_eval_baked_poly4(ptr %dt_b1p, i32 %dt_bf, <4 x float> %lams)
  br label %dt_t_fin
dt_t_dy:
  %dt_t1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %dt_r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %dt_thp2 = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %dt_tt = load i32, ptr %dt_t1p, align 4
  %dt_rgbt = load %struct.Vec3f, ptr %dt_r1p, align 4
  %dt_th_t = load float, ptr %dt_thp2, align 4
  %ct_dt_d = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %dt_tt, %struct.Vec3f %dt_rgbt, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %st_dt_d0 = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %ct_dt_d, <4 x float> %lams)
  %st_dt_d = call <4 x float> @dtrans_apply_scale(<4 x float> %st_dt_d0, ptr %mp, float %dt_th_t)
  br label %dt_t_fin
dt_t_fin:
  %st_dt = phi <4 x float> [ %st_dt_b, %dt_t_bk ], [ %st_dt_d, %dt_t_dy ]
  %fdt_t = fmul contract nsz <4 x float> %st_dt, %ipi_dt
  br label %dt_pdf_chk
dt_pdf_chk:
  %fdt_res = phi <4 x float> [ %fdt_r, %dt_r_fin ], [ %fdt_t, %dt_t_fin ]
  br i1 %want_pdf, label %dt_do_pdf, label %dt_ret
dt_do_pdf:
  %dt_b8 = and i32 %dt_bf, 8
  %dt_has_pr = icmp ne i32 %dt_b8, 0
  br i1 %dt_has_pr, label %dt_pdf_bk, label %dt_pdf_dyn
dt_pdf_bk:
  %dt_ep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %dt_ev = load <4 x float>, ptr %dt_ep, align 4
  %dt_pr = extractelement <4 x float> %dt_ev, i32 0
  %dt_pt = extractelement <4 x float> %dt_ev, i32 1
  %dt_tot = extractelement <4 x float> %dt_ev, i32 2
  %dt_tok = fcmp ogt float %dt_tot, 0.0
  %dt_wt = select i1 %sh_dt, float %dt_pr, float %dt_pt
  %dt_aci = call float @llvm.fabs.f32(float %wiz_dt)
  %dt_cp = call float @pbrt_cosine_hemisphere_pdf(float %dt_aci)
  %dt_p0 = fmul contract nsz float %dt_wt, %dt_cp
  %dt_pf = select i1 %dt_tok, float %dt_p0, float 0.0
  store float %dt_pf, ptr %out_pdf, align 4
  ret <4 x float> %fdt_res
dt_pdf_dyn:
  store float -1.0, ptr %out_pdf, align 4
  ret <4 x float> %fdt_res
dt_ret:
  ret <4 x float> %fdt_res

m_cdiff:
  %cd_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %cd_thp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %cd_bf = load i32, ptr %cd_bfp, align 4
  %cd_th = load float, ptr %cd_thp, align 4
  %cd_lam0 = extractelement <4 x float> %lams, i32 0
  %cd_eta = call float @mat_load_eta_lam(ptr %mp, float %cd_lam0)
  %tr_cd0 = call %struct.TrowbridgeReitz @mat_load_tr0_cdiff(ptr %mp, i32 %cd_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %tr_cd = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cd0, i32 %reg)
  %sr_cd = call <4 x float> @mat_eval_albedo_r0(ptr %mp, i32 %cd_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  %alb_cd = call <4 x float> @mat_eval_albedo_r2(ptr %mp, i32 %cd_bf, <4 x float> %lams)
  %fcd = call <4 x float> @coated_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cd, float %cd_eta, i32 0, <4 x float> %sr_cd, <4 x float> zeroinitializer, %struct.TrowbridgeReitz zeroinitializer, float %cd_th, <4 x float> %alb_cd, ptr %out_pdf)
  ret <4 x float> %fcd

m_ccond:
  %cc_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %cc_thp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %cc_bf = load i32, ptr %cc_bfp, align 4
  %cc_th = load float, ptr %cc_thp, align 4
  %cc_lam0 = extractelement <4 x float> %lams, i32 0
  %cc_eta = call float @mat_load_eta_lam(ptr %mp, float %cc_lam0)
  %tr_cc_t0 = call %struct.TrowbridgeReitz @mat_load_tr0_iso(ptr %mp, i32 %cc_bf)
  %tr_cc_b0 = call %struct.TrowbridgeReitz @mat_load_tr1(ptr %mp, i32 %cc_bf)
  %tr_cc_t = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cc_t0, i32 %reg)
  %tr_cc_b = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cc_b0, i32 %reg)
  %cc_b1 = and i32 %cc_bf, 1
  %cc_is_b = icmp ne i32 %cc_b1, 0
  br i1 %cc_is_b, label %cc_bk, label %cc_dyn
cc_bk:
  %ccb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %ccb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %cc_pe = load <4 x float>, ptr %ccb0p, align 4
  %cc_pk = load <4 x float>, ptr %ccb1p, align 4
  %eta_cc_b = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %cc_pe, <4 x float> %lams)
  %k_cc_b = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %cc_pk, <4 x float> %lams)
  br label %cc_go
cc_dyn:
  %cc_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %cc_tr = load i32, ptr %cc_t0p, align 4
  %cc_htr0 = icmp sge i32 %cc_tr, 0
  %cc_htr1 = icmp ne ptr %textures, null
  %cc_htr = and i1 %cc_htr0, %cc_htr1
  br i1 %cc_htr, label %cc_dyn_tex, label %cc_dyn_ek
cc_dyn_tex:
  %eta_cc_tx0 = call <4 x float> @spec_splat(float 1.0)
  %k_cc_tx0 = call <4 x float> @cond_eval_tex_refl_k(ptr %textures, i32 %cc_tr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  br label %cc_dyn_div
cc_dyn_ek:
  %cc_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %cc_r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %cc_rgb0 = load %struct.Vec3f, ptr %cc_r0p, align 4
  %cc_rgb1 = load %struct.Vec3f, ptr %cc_r1p, align 4
  %eta_cc_ek0 = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %cc_rgb0, <4 x float> %lams)
  %k_cc_ek0 = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %cc_rgb1, <4 x float> %lams)
  br label %cc_dyn_div
cc_dyn_div:
  %eta_cc0 = phi <4 x float> [ %eta_cc_tx0, %cc_dyn_tex ], [ %eta_cc_ek0, %cc_dyn_ek ]
  %k_cc0 = phi <4 x float> [ %k_cc_tx0, %cc_dyn_tex ], [ %k_cc_ek0, %cc_dyn_ek ]
  %v_ieta_f = call <4 x float> @spec_splat(float %cc_eta)
  %eta_cc_d = fdiv contract nsz <4 x float> %eta_cc0, %v_ieta_f
  %k_cc_d = fdiv contract nsz <4 x float> %k_cc0, %v_ieta_f
  br label %cc_go
cc_go:
  %eta_cc = phi <4 x float> [ %eta_cc_b, %cc_bk ], [ %eta_cc_d, %cc_dyn_div ]
  %k_cc = phi <4 x float> [ %k_cc_b, %cc_bk ], [ %k_cc_d, %cc_dyn_div ]
  %alb_cc = call <4 x float> @mat_eval_albedo_r2(ptr %mp, i32 %cc_bf, <4 x float> %lams)
  %fcc = call <4 x float> @coated_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cc_t, float %cc_eta, i32 1, <4 x float> %eta_cc, <4 x float> %k_cc, %struct.TrowbridgeReitz %tr_cc_b, float %cc_th, <4 x float> %alb_cc, ptr %out_pdf)
  ret <4 x float> %fcc

ret0:
  %wp_z = icmp ne ptr %out_pdf, null
  br i1 %wp_z, label %ret0_st, label %ret0_fin
ret0_st:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret0_fin
ret0_fin:
  ret <4 x float> zeroinitializer
}

define dso_local <4 x float> @pbrt_bsdf_f_and_pdf_diff_reg(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 %reg, ptr captures(none) %out_pdf) nounwind {
entry:
  %r = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 %reg, i32 0, ptr %out_pdf)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bsdf_f_and_pdf_diff(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, ptr captures(none) %out_pdf) nounwind {
entry:
  %r = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 0, i32 0, ptr %out_pdf)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bsdf_f_diff(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %r = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 0, i32 0, ptr null)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bsdf_f_and_pdf_full(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, ptr captures(none) %out_pdf) nounwind {
entry:
  %r = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 0, i32 0, ptr %out_pdf)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bsdf_f_full(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %r = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, i32 0, i32 0, ptr null)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bsdf_f_ex(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams) nounwind {
entry:
  %u_p = extractvalue %struct.Vec2f %uv, 0
  %v_p = extractvalue %struct.Vec2f %uv, 1
  %p_def = call %struct.Vec3f @pbrt_vec3_make(float %u_p, float %v_p, float 0.0)
  %r = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p_def, i32 -1, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 0, i32 0, i32 0, ptr null)
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_bsdf_f(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams) nounwind {
entry:
  %r = call <4 x float> @pbrt_bsdf_f_ex(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %ns, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams)
  ret <4 x float> %r
}

define internal float @bsdf_pdf_rec(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %reg, i32 %depth) nounwind {
entry:
  %hp_out = alloca float, align 4
  %bad0 = icmp eq ptr %mats, null
  %bad1 = icmp slt i32 %mat_id, 0
  %bad2 = icmp sge i32 %depth, 8
  %b01 = or i1 %bad0, %bad1
  %bad = or i1 %b01, %bad2
  br i1 %bad, label %p_zero, label %go
go:
  %m64 = zext nneg i32 %mat_id to i64
  %mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64
  %kind = load i32, ptr %mp, align 4

  ; Fast no-frame dispatch first
  switch i32 %kind, label %build_frame [
    i32 0, label %p_diff
    i32 3, label %p_dtrans
    i32 6, label %p_zero
    i32 8, label %p_zero
    i32 9, label %p_mix
  ]

build_frame:
  %fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wo = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wo_w)
  %wi = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wi_w)
  switch i32 %kind, label %p_diff [
    i32 1, label %p_cond
    i32 2, label %p_diel
    i32 4, label %p_cdiff
    i32 5, label %p_ccond
    i32 7, label %p_hair
    i32 10, label %p_sss
    i32 11, label %p_meas
  ]

p_mix:
  %pt0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %pt1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %pt2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %prup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %pma = load i32, ptr %pt0p, align 4
  %pmb = load i32, ptr %pt1p, align 4
  %pamt_tid = load i32, ptr %pt2p, align 4
  %ru_pm = load float, ptr %prup, align 4
  %pamt0 = call float @eval_texture_float_full(ptr %textures, i32 %pamt_tid, float %ru_pm, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %pamt = call float @clamp_nan_b(float %pamt0, float 0.0, float 1.0)
  %poma = fsub float 1.0, %pamt
  %d1_p = add nuw nsw i32 %depth, 1
  %psa0 = icmp ne i32 %pma, %mat_id
  %psa1 = icmp sge i32 %pma, 0
  %psa = and i1 %psa0, %psa1
  br i1 %psa, label %pmx_a, label %pmx_a0
pmx_a:
  %pa_v = call float @bsdf_pdf_rec(ptr %mats, i32 %pma, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %reg, i32 %d1_p)
  br label %pmx_cb
pmx_a0:
  br label %pmx_cb
pmx_cb:
  %pa_r = phi float [ %pa_v, %pmx_a ], [ 0.0, %pmx_a0 ]
  %psb0 = icmp ne i32 %pmb, %mat_id
  %psb1 = icmp sge i32 %pmb, 0
  %psb = and i1 %psb0, %psb1
  br i1 %psb, label %pmx_b, label %pmx_b0
pmx_b:
  %pb_v = call float @bsdf_pdf_rec(ptr %mats, i32 %pmb, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %reg, i32 %d1_p)
  br label %pmx_fin
pmx_b0:
  br label %pmx_fin
pmx_fin:
  %pb_r = phi float [ %pb_v, %pmx_b ], [ 0.0, %pmx_b0 ]
  %pm0 = fmul contract nsz float %poma, %pa_r
  %pm_tot = call contract nsz float @llvm.fmuladd.f32(float %pamt, float %pb_r, float %pm0)
  ret float %pm_tot

p_sss:
  %p_ss = call float @pbrt_subsurface_pdf(ptr %mp, %struct.Vec3f %wo, %struct.Vec3f %wi)
  ret float %p_ss

p_meas:
  %p_ms = call float @pbrt_measured_bsdf_pdf(ptr %mp, %struct.Vec3f %wo, %struct.Vec3f %wi)
  ret float %p_ms

p_zero:
  ret float 0.0

p_hair:
  %ph_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %ph_bf = load i32, ptr %ph_bfp, align 4
  %ph_eta = call float @mat_load_eta(ptr %mp)
  %uv_vp = extractvalue %struct.Vec2f %uv, 1
  %h0_p = call contract nsz float @llvm.fmuladd.f32(float 2.0, float %uv_vp, float -1.0)
  %h_p = call float @clamp_nan_b(float %h0_p, float -1.0, float 1.0)
  %ph_bk0 = and i32 %ph_bf, 1
  %ph_is_bk = icmp ne i32 %ph_bk0, 0
  %ph_is_bk_exp = call i1 @llvm.expect.i1(i1 %ph_is_bk, i1 true)
  br i1 %ph_is_bk_exp, label %p_hair_bk, label %p_hair_dyn
p_hair_bk:
  %dummy_hb = call <4 x float> @hair_eval_core(ptr %mp, i32 %ph_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_p, float %ph_eta, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, <4 x float> %lams, i1 false, <4 x float> zeroinitializer, i32 0, ptr %hp_out)
  %ph_rb = load float, ptr %hp_out, align 4
  ret float %ph_rb
p_hair_dyn:
  %ph_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %ph_rup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %ph_rvp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %hp_v = load %struct.Vec3f, ptr %ph_r0p, align 4
  %ph_ru = load float, ptr %ph_rup, align 4
  %ph_rv = load float, ptr %ph_rvp, align 4
  %eum_p = extractvalue %struct.Vec3f %hp_v, 0
  %phe_p = extractvalue %struct.Vec3f %hp_v, 1
  %alp_p = extractvalue %struct.Vec3f %hp_v, 2
  %dummy_h = call <4 x float> @hair_eval_core(ptr %mp, i32 %ph_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_p, float %ph_eta, float %eum_p, float %phe_p, float %alp_p, float %ph_ru, float %ph_rv, <4 x float> %lams, i1 false, <4 x float> zeroinitializer, i32 0, ptr %hp_out)
  %ph_r = load float, ptr %hp_out, align 4
  ret float %ph_r

p_diff:
  ; Direct world-space dot products: 0 frame_from_xz, 0 sqrt, 0 div!
  %woz_pd = call float @pbrt_vec3_dot(%struct.Vec3f %wo_w, %struct.Vec3f %ns)
  %wiz_pd = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pz = fmul contract nsz float %woz_pd, %wiz_pd
  %sh = fcmp ogt float %pz, 0.0
  %aci = call float @llvm.fabs.f32(float %wiz_pd)
  %pd = call float @pbrt_cosine_hemisphere_pdf(float %aci)
  %rd = select i1 %sh, float %pd, float 0.0
  ret float %rd

p_cond:
  %pc_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %pc_bf = load i32, ptr %pc_bfp, align 4
  %tr_c0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %pc_bf)
  %tr_c = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_c0, i32 %reg)
  %pc = call float @conductor_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_c)
  ret float %pc

p_diel:
  %pe_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %pe_bf = load i32, ptr %pe_bfp, align 4
  %pe_lam0 = extractelement <4 x float> %lams, i32 0
  %pe_eta = call float @mat_load_eta_lam(ptr %mp, float %pe_lam0)
  %tr_e0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %pe_bf)
  %tr_e = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_e0, i32 %reg)
  %pe = call float @dielectric_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_e, float %pe_eta)
  ret float %pe

p_dtrans:
  ; Direct world-space dot products: 0 frame_from_xz, 0 sqrt, 0 div!
  %woz_pdt = call float @pbrt_vec3_dot(%struct.Vec3f %wo_w, %struct.Vec3f %ns)
  %wiz_pdt = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pdt_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %pdt_bf = load i32, ptr %pdt_bfp, align 4
  %pdt_b8 = and i32 %pdt_bf, 8
  %pdt_bk = icmp ne i32 %pdt_b8, 0
  br i1 %pdt_bk, label %p_dt_fast, label %p_dt_dyn
p_dt_fast:
  %pdt_ep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %pdt_ev = load <4 x float>, ptr %pdt_ep, align 4
  %pr_f = extractelement <4 x float> %pdt_ev, i32 0
  %pt_f = extractelement <4 x float> %pdt_ev, i32 1
  %tot_f = extractelement <4 x float> %pdt_ev, i32 2
  %tot_fbad = fcmp ule float %tot_f, 0.0
  br i1 %tot_fbad, label %p_zero, label %p_dtrans_ok_f
p_dtrans_ok_f:
  %pz_dtf = fmul contract nsz float %woz_pdt, %wiz_pdt
  %sh_dtf = fcmp ogt float %pz_dtf, 0.0
  %wt_f = select i1 %sh_dtf, float %pr_f, float %pt_f
  %aci_dtf = call float @llvm.fabs.f32(float %wiz_pdt)
  %cp_f = call float @pbrt_cosine_hemisphere_pdf(float %aci_dtf)
  %res_dtf = fmul contract nsz float %wt_f, %cp_f
  ret float %res_dtf
p_dt_dyn:
  %pdt_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %pdt_t1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %pdt_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %pdt_r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %pdt_ma = load i32, ptr %pdt_t0p, align 4
  %pdt_mb = load i32, ptr %pdt_t1p, align 4
  %rgb_r_fb = load %struct.Vec3f, ptr %pdt_r0p, align 4
  %rgb_t_fb = load %struct.Vec3f, ptr %pdt_r1p, align 4
  %rgb_r = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %pdt_ma, %struct.Vec3f %rgb_r_fb, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %rgb_t = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %pdt_mb, %struct.Vec3f %rgb_t_fb, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %r0_raw = extractvalue %struct.Vec3f %rgb_r, 0
  %r1_raw = extractvalue %struct.Vec3f %rgb_r, 1
  %r2_raw = extractvalue %struct.Vec3f %rgb_r, 2
  %t0_raw = extractvalue %struct.Vec3f %rgb_t, 0
  %t1_raw = extractvalue %struct.Vec3f %rgb_t, 1
  %t2_raw = extractvalue %struct.Vec3f %rgb_t, 2
  %r0 = call float @clamp_nan_b(float %r0_raw, float 0.0, float 1.0)
  %r1 = call float @clamp_nan_b(float %r1_raw, float 0.0, float 1.0)
  %r2 = call float @clamp_nan_b(float %r2_raw, float 0.0, float 1.0)
  %t0 = call float @clamp_nan_b(float %t0_raw, float 0.0, float 1.0)
  %t1 = call float @clamp_nan_b(float %t1_raw, float 0.0, float 1.0)
  %t2 = call float @clamp_nan_b(float %t2_raw, float 0.0, float 1.0)
  %sr0 = fadd float %r0, %r1
  %sr = fadd float %sr0, %r2
  %st0 = fadd float %t0, %t1
  %st = fadd float %st0, %t2
  %sum = fadd float %sr, %st
  %sum_bad = fcmp ule float %sum, 0.0
  br i1 %sum_bad, label %p_zero, label %p_dtrans_ok
p_dtrans_ok:
  %pr = fdiv float %sr, %sum
  %pt = fdiv float %st, %sum
  %pz_dt = fmul contract nsz float %woz_pdt, %wiz_pdt
  %sh_dt = fcmp ogt float %pz_dt, 0.0
  %wt = select i1 %sh_dt, float %pr, float %pt
  %aci_dt = call float @llvm.fabs.f32(float %wiz_pdt)
  %cp = call float @pbrt_cosine_hemisphere_pdf(float %aci_dt)
  %res_dt = fmul contract nsz float %wt, %cp
  ret float %res_dt

p_cdiff:
  %pcd_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %pcd_bf = load i32, ptr %pcd_bfp, align 4
  %pcd_lam0 = extractelement <4 x float> %lams, i32 0
  %pcd_eta = call float @mat_load_eta_lam(ptr %mp, float %pcd_lam0)
  %tr_cd0 = call %struct.TrowbridgeReitz @mat_load_tr0_cdiff(ptr %mp, i32 %pcd_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %tr_cd = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cd0, i32 %reg)
  %pcd = call float @coated_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cd, float %pcd_eta, i32 0, %struct.TrowbridgeReitz zeroinitializer)
  ret float %pcd

p_ccond:
  %pcc_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %pcc_bf = load i32, ptr %pcc_bfp, align 4
  %pcc_lam0 = extractelement <4 x float> %lams, i32 0
  %pcc_eta = call float @mat_load_eta_lam(ptr %mp, float %pcc_lam0)
  %tr_cct0 = call %struct.TrowbridgeReitz @mat_load_tr0_iso(ptr %mp, i32 %pcc_bf)
  %tr_ccb0 = call %struct.TrowbridgeReitz @mat_load_tr1(ptr %mp, i32 %pcc_bf)
  %tr_cct = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cct0, i32 %reg)
  %tr_ccb = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_ccb0, i32 %reg)
  %pcc = call float @coated_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cct, float %pcc_eta, i32 1, %struct.TrowbridgeReitz %tr_ccb)
  ret float %pcc
}

define dso_local float @pbrt_bsdf_pdf_diff_reg(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %reg) nounwind {
entry:
  %r = call float @bsdf_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %reg, i32 0)
  ret float %r
}

define dso_local float @pbrt_bsdf_pdf_diff(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams) nounwind {
entry:
  %r = call float @bsdf_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 0, i32 0)
  ret float %r
}

define dso_local float @pbrt_bsdf_pdf_full(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams) nounwind {
entry:
  %r = call float @bsdf_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 0, i32 0)
  ret float %r
}

define dso_local float @pbrt_bsdf_pdf_ex(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams) nounwind {
entry:
  %u_p = extractvalue %struct.Vec2f %uv, 0
  %v_p = extractvalue %struct.Vec2f %uv, 1
  %p_def = call %struct.Vec3f @pbrt_vec3_make(float %u_p, float %v_p, float 0.0)
  %r = call float @bsdf_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p_def, i32 -1, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams, i32 0, i32 0)
  ret float %r
}

define dso_local float @pbrt_bsdf_pdf(ptr captures(none) %mats, i32 %mat_id, %struct.Vec3f %ns, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w) nounwind {
entry:
  %lams_def = call <4 x float> @spec_splat(float 550.0)
  %r = call float @pbrt_bsdf_pdf_ex(ptr %mats, i32 %mat_id, ptr null, %struct.Vec3f %ns, %struct.Vec3f zeroinitializer, %struct.Vec2f zeroinitializer, %struct.Vec3f %wo_w, %struct.Vec3f %wi_w, <4 x float> %lams_def)
  ret float %r
}

define internal %struct.BSDFSample @bsdf_sample_rec(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode, i32 %reg, i32 %depth) nounwind {
entry:
  %pmix_a = alloca float, align 4
  %bad0 = icmp eq ptr %mats, null
  %bad1 = icmp slt i32 %mat_id, 0
  %bad2 = icmp sge i32 %depth, 8
  %b01 = or i1 %bad0, %bad1
  %bad = or i1 %b01, %bad2
  br i1 %bad, label %s_empty, label %go
go:
  %m64 = zext nneg i32 %mat_id to i64
  %mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64
  %kind = load i32, ptr %mp, align 4

  ; Fast no-frame dispatch first: Interface(6) and Mix(9)
  switch i32 %kind, label %build_frame [
    i32 6, label %s_empty
    i32 9, label %s_mix
  ]

build_frame:
  %fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wo = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wo_w)
  %woz = extractvalue %struct.Vec3f %wo, 2
  switch i32 %kind, label %s_diff [
    i32 0, label %s_diff
    i32 1, label %s_cond
    i32 2, label %s_diel
    i32 3, label %s_dtrans
    i32 4, label %s_cdiff
    i32 5, label %s_ccond
    i32 7, label %s_hair
    i32 8, label %s_tdiel
    i32 10, label %s_sss
    i32 11, label %s_meas
  ]

s_mix:
  %st0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %st1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %st2p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %srup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %tex_r_sm = load i32, ptr %st0p, align 4
  %tex_t_sm = load i32, ptr %st1p, align 4
  %samt_tid = load i32, ptr %st2p, align 4
  %ru_sm = load float, ptr %srup, align 4
  %samt0 = call float @eval_texture_float_full(ptr %textures, i32 %samt_tid, float %ru_sm, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %samt = call float @clamp_nan_b(float %samt0, float 0.0, float 1.0)
  %soma = fsub float 1.0, %samt
  %pick_b = fcmp olt float %uc, %samt
  %sel_mid = select i1 %pick_b, i32 %tex_t_sm, i32 %tex_r_sm
  %sel_prob = select i1 %pick_b, float %samt, float %soma
  %sel_p_bad = fcmp ule float %sel_prob, 0.0
  br i1 %sel_p_bad, label %s_empty, label %sm_rem
sm_rem:
  %uc_b = fdiv float %uc, %sel_prob
  %uc_a0 = fsub float %uc, %samt
  %uc_a = fdiv float %uc_a0, %sel_prob
  %uc_rem0 = select i1 %pick_b, float %uc_b, float %uc_a
  %uc_rem = call float @clamp_nan_b(float %uc_rem0, float 0.0, float 0x3FEFFFFFE0000000)
  %sm_ok0 = icmp ne i32 %sel_mid, %mat_id
  %sm_ok1 = icmp sge i32 %sel_mid, 0
  %sm_ok = and i1 %sm_ok0, %sm_ok1
  br i1 %sm_ok, label %sm_call, label %s_empty
sm_call:
  %d1_s = add nuw nsw i32 %depth, 1
  %sm_res = call %struct.BSDFSample @bsdf_sample_rec(ptr %mats, i32 %sel_mid, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, float %uc_rem, %struct.Vec2f %u, <4 x float> %lams, i32 %mode, i32 %reg, i32 %d1_s)
  %sm_pdf = extractvalue %struct.BSDFSample %sm_res, 2
  %sm_fl = extractvalue %struct.BSDFSample %sm_res, 3
  %sm_pos = fcmp ogt float %sm_pdf, 0.0
  br i1 %sm_pos, label %sm_chk_spec, label %s_empty
sm_chk_spec:
  %sm_spb = and i32 %sm_fl, 4
  %sm_nonspec = icmp eq i32 %sm_spb, 0
  br i1 %sm_nonspec, label %sm_reval, label %sm_ret_spec
sm_reval:
  %sm_wi = extractvalue %struct.BSDFSample %sm_res, 1
  %f_mix = call <4 x float> @bsdf_f_and_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %sm_wi, <4 x float> %lams, i32 %mode, i32 %reg, i32 %depth, ptr %pmix_a)
  %p_mix0 = load float, ptr %pmix_a, align 4
  %need_pm_fb = fcmp olt float %p_mix0, 0.0
  br i1 %need_pm_fb, label %sm_reval_p, label %sm_chk_pm
sm_reval_p:
  %p_mix_fb = call float @bsdf_pdf_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, %struct.Vec3f %sm_wi, <4 x float> %lams, i32 %reg, i32 %depth)
  br label %sm_chk_pm
sm_chk_pm:
  %p_mix = phi float [ %p_mix0, %sm_reval ], [ %p_mix_fb, %sm_reval_p ]
  %pm_ok = fcmp ogt float %p_mix, 0.0
  br i1 %pm_ok, label %sm_ret_mix, label %s_empty
sm_ret_mix:
  %rm0 = insertvalue %struct.BSDFSample %sm_res, <4 x float> %f_mix, 0
  %rm1 = insertvalue %struct.BSDFSample %rm0, float %p_mix, 2
  ret %struct.BSDFSample %rm1
sm_ret_spec:
  %sm_f0 = extractvalue %struct.BSDFSample %sm_res, 0
  %vsp = call <4 x float> @spec_splat(float %sel_prob)
  %sm_f1 = fmul <4 x float> %sm_f0, %vsp
  %sm_p1 = fmul float %sm_pdf, %sel_prob
  %rs0 = insertvalue %struct.BSDFSample %sm_res, <4 x float> %sm_f1, 0
  %rs1 = insertvalue %struct.BSDFSample %rs0, float %sm_p1, 2
  ret %struct.BSDFSample %rs1

s_sss:
  %ss_s = call %struct.BSDFSample @pbrt_subsurface_sample_tex(ptr %mp, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams)
  br label %to_world

s_meas:
  %ms_s = call %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mp, %struct.Vec3f %wo, %struct.Vec2f %u, <4 x float> %lams)
  br label %to_world

s_empty:
  ret %struct.BSDFSample zeroinitializer

s_hair:
  %sh_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %sh_bf = load i32, ptr %sh_bfp, align 4
  %sh_eta = call float @mat_load_eta(ptr %mp)
  %uv_vs = extractvalue %struct.Vec2f %uv, 1
  %h0_s = call contract nsz float @llvm.fmuladd.f32(float 2.0, float %uv_vs, float -1.0)
  %h_s = call float @clamp_nan_b(float %h0_s, float -1.0, float 1.0)
  %sh_bk0 = and i32 %sh_bf, 1
  %sh_is_bk = icmp ne i32 %sh_bk0, 0
  %sh_is_bk_exp = call i1 @llvm.expect.i1(i1 %sh_is_bk, i1 true)
  br i1 %sh_is_bk_exp, label %s_hair_bk, label %s_hair_dyn
s_hair_bk:
  %sh_sb = call %struct.BSDFSample @hair_sample(ptr %mp, i32 %sh_bf, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, float %h_s, float %sh_eta, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, <4 x float> %lams, i1 false, <4 x float> zeroinitializer)
  br label %to_world
s_hair_dyn:
  %sh_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %sh_rup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %sh_rvp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 8
  %sh_rgb0 = load %struct.Vec3f, ptr %sh_r0p, align 4
  %sh_ru = load float, ptr %sh_rup, align 4
  %sh_rv = load float, ptr %sh_rvp, align 4
  %eum_s = extractvalue %struct.Vec3f %sh_rgb0, 0
  %phe_s = extractvalue %struct.Vec3f %sh_rgb0, 1
  %alp_s = extractvalue %struct.Vec3f %sh_rgb0, 2
  %sh_sd = call %struct.BSDFSample @hair_sample(ptr %mp, i32 %sh_bf, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, float %h_s, float %sh_eta, float %eum_s, float %phe_s, float %alp_s, float %sh_ru, float %sh_rv, <4 x float> %lams, i1 false, <4 x float> zeroinitializer)
  br label %to_world

s_tdiel:
  %std_lam0 = extractelement <4 x float> %lams, i32 0
  %std_eta = call float @mat_load_eta_lam(ptr %mp, float %std_lam0)
  %std_s = call %struct.BSDFSample @thin_dielectric_sample(%struct.Vec3f %wo, float %uc, float %std_eta)
  br label %to_world

s_diff:
  %sd_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %sd_bf = load i32, ptr %sd_bfp, align 4
  %wi_d0 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %wo_neg = fcmp olt float %woz, 0.0
  %dx = extractvalue %struct.Vec3f %wi_d0, 0
  %dy = extractvalue %struct.Vec3f %wi_d0, 1
  %dz = extractvalue %struct.Vec3f %wi_d0, 2
  %ndz = fneg float %dz
  %dzf = select i1 %wo_neg, float %ndz, float %dz
  %wi_dl = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %dzf)
  %sr_d = call <4 x float> @mat_eval_albedo_r0(ptr %mp, i32 %sd_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  %ipi = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %f_d = fmul contract nsz <4 x float> %sr_d, %ipi
  %pdf_d = call float @pbrt_cosine_hemisphere_pdf(float %dz)
  %sd0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_d, 0
  %sd1 = insertvalue %struct.BSDFSample %sd0, %struct.Vec3f %wi_dl, 1
  %sd2 = insertvalue %struct.BSDFSample %sd1, float %pdf_d, 2
  %sd3 = insertvalue %struct.BSDFSample %sd2, i32 1, 3
  %sd4 = insertvalue %struct.BSDFSample %sd3, float 1.0, 4
  br label %to_world

s_cond:
  %sc_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %sc_bf = load i32, ptr %sc_bfp, align 4
  %tr_c0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %sc_bf)
  %tr_c = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_c0, i32 %reg)
  %sc_b1 = and i32 %sc_bf, 1
  %sc_is_b = icmp ne i32 %sc_b1, 0
  br i1 %sc_is_b, label %s_cond_bk, label %s_cond_dyn
s_cond_bk:
  %scb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %scb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %sc_pe = load <4 x float>, ptr %scb0p, align 4
  %sc_pk = load <4 x float>, ptr %scb1p, align 4
  %eta_c_sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %sc_pe, <4 x float> %lams)
  %k_c_sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %sc_pk, <4 x float> %lams)
  br label %s_cond_go
s_cond_dyn:
  %sc_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %sc_tr = load i32, ptr %sc_t0p, align 4
  %sc_htr0 = icmp sge i32 %sc_tr, 0
  %sc_htr1 = icmp ne ptr %textures, null
  %sc_htr = and i1 %sc_htr0, %sc_htr1
  br i1 %sc_htr, label %s_cond_tex, label %s_cond_ek
s_cond_tex:
  %eta_c_st = call <4 x float> @spec_splat(float 1.0)
  %k_c_st = call <4 x float> @cond_eval_tex_refl_k(ptr %textures, i32 %sc_tr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  br label %s_cond_go
s_cond_ek:
  %eta_c_se = call <4 x float> @mat_eval_unb_r0(ptr %mp, i32 %sc_bf, <4 x float> %lams)
  %k_c_se = call <4 x float> @mat_eval_unb_r1(ptr %mp, i32 %sc_bf, <4 x float> %lams)
  br label %s_cond_go
s_cond_go:
  %eta_c = phi <4 x float> [ %eta_c_sb, %s_cond_bk ], [ %eta_c_st, %s_cond_tex ], [ %eta_c_se, %s_cond_ek ]
  %k_c = phi <4 x float> [ %k_c_sb, %s_cond_bk ], [ %k_c_st, %s_cond_tex ], [ %k_c_se, %s_cond_ek ]
  %sc_s = call %struct.BSDFSample @conductor_sample(%struct.Vec3f %wo, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_c, <4 x float> %eta_c, <4 x float> %k_c)
  br label %to_world

s_diel:
  %se_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %se_bf = load i32, ptr %se_bfp, align 4
  %se_lam0 = extractelement <4 x float> %lams, i32 0
  %se_eta = call float @mat_load_eta_lam(ptr %mp, float %se_lam0)
  %tr_e0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %se_bf)
  %tr_e = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_e0, i32 %reg)
  %se_s = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_e, float %se_eta, i32 %mode, i32 3)
  br label %to_world

s_dtrans:
  %sdt_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %sdt_bf = load i32, ptr %sdt_bfp, align 4
  %sdt_b8 = and i32 %sdt_bf, 8
  %sdt_bk = icmp ne i32 %sdt_b8, 0
  br i1 %sdt_bk, label %s_dt_fast, label %s_dt_dyn
s_dt_fast:
  %sdt_ep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %sdt_ev = load <4 x float>, ptr %sdt_ep, align 4
  %pr_sf = extractelement <4 x float> %sdt_ev, i32 0
  %pt_sf = extractelement <4 x float> %sdt_ev, i32 1
  %tot_sf = extractelement <4 x float> %sdt_ev, i32 2
  %tot_sf_bad = fcmp ule float %tot_sf, 0.0
  br i1 %tot_sf_bad, label %s_empty, label %s_dtrans_go
s_dt_dyn:
  %sdt_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %sdt_t1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %sdt_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %sdt_r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %sdt_tr = load i32, ptr %sdt_t0p, align 4
  %sdt_tt = load i32, ptr %sdt_t1p, align 4
  %sdt_rgbr = load %struct.Vec3f, ptr %sdt_r0p, align 4
  %sdt_rgbt = load %struct.Vec3f, ptr %sdt_r1p, align 4
  %cr_dt_s = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %sdt_tr, %struct.Vec3f %sdt_rgbr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %ct_dt_s = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %sdt_tt, %struct.Vec3f %sdt_rgbt, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %r0_raw = extractvalue %struct.Vec3f %cr_dt_s, 0
  %r1_raw = extractvalue %struct.Vec3f %cr_dt_s, 1
  %r2_raw = extractvalue %struct.Vec3f %cr_dt_s, 2
  %t0_raw = extractvalue %struct.Vec3f %ct_dt_s, 0
  %t1_raw = extractvalue %struct.Vec3f %ct_dt_s, 1
  %t2_raw = extractvalue %struct.Vec3f %ct_dt_s, 2
  %r0 = call float @clamp_nan_b(float %r0_raw, float 0.0, float 1.0)
  %r1 = call float @clamp_nan_b(float %r1_raw, float 0.0, float 1.0)
  %r2 = call float @clamp_nan_b(float %r2_raw, float 0.0, float 1.0)
  %t0 = call float @clamp_nan_b(float %t0_raw, float 0.0, float 1.0)
  %t1 = call float @clamp_nan_b(float %t1_raw, float 0.0, float 1.0)
  %t2 = call float @clamp_nan_b(float %t2_raw, float 0.0, float 1.0)
  %sra = fadd float %r0, %r1
  %sr_sum = fadd float %sra, %r2
  %sta = fadd float %t0, %t1
  %st_sum = fadd float %sta, %t2
  %tot = fadd float %sr_sum, %st_sum
  %tot_bad = fcmp ule float %tot, 0.0
  br i1 %tot_bad, label %s_empty, label %s_dt_dyn_pr
s_dt_dyn_pr:
  %pr_sd = fdiv float %sr_sum, %tot
  %pt_sd = fdiv float %st_sum, %tot
  br label %s_dtrans_go
s_dtrans_go:
  %pr = phi float [ %pr_sf, %s_dt_fast ], [ %pr_sd, %s_dt_dyn_pr ]
  %pt = phi float [ %pt_sf, %s_dt_fast ], [ %pt_sd, %s_dt_dyn_pr ]
  %cr_dt_v = phi %struct.Vec3f [ zeroinitializer, %s_dt_fast ], [ %cr_dt_s, %s_dt_dyn_pr ]
  %ct_dt_v = phi %struct.Vec3f [ zeroinitializer, %s_dt_fast ], [ %ct_dt_s, %s_dt_dyn_pr ]
  %wi_dt0 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %dtx = extractvalue %struct.Vec3f %wi_dt0, 0
  %dty = extractvalue %struct.Vec3f %wi_dt0, 1
  %dtz = extractvalue %struct.Vec3f %wi_dt0, 2
  %ndtz = fneg float %dtz
  %do_r = fcmp olt float %uc, %pr
  %wo_neg_dt = fcmp olt float %woz, 0.0
  br i1 %do_r, label %sdt_r, label %sdt_t
sdt_r:
  %zr = select i1 %wo_neg_dt, float %ndtz, float %dtz
  %wir_dt = call %struct.Vec3f @pbrt_vec3_make(float %dtx, float %dty, float %zr)
  %sdt_rb1 = and i32 %sdt_bf, 1
  %sdt_r_isb = icmp ne i32 %sdt_rb1, 0
  br i1 %sdt_r_isb, label %sdt_r_bk, label %sdt_r_dy
sdt_r_bk:
  %sb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %srdt_b = call <4 x float> @dtrans_eval_baked_poly4(ptr %sb0p, i32 %sdt_bf, <4 x float> %lams)
  br label %sdt_r_fin
sdt_r_dy:
  %sdt_thp_r = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %sdt_th_r = load float, ptr %sdt_thp_r, align 4
  %srdt_d0 = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %cr_dt_v, <4 x float> %lams)
  %srdt_d = call <4 x float> @dtrans_apply_scale(<4 x float> %srdt_d0, ptr %mp, float %sdt_th_r)
  br label %sdt_r_fin
sdt_r_fin:
  %srdt = phi <4 x float> [ %srdt_b, %sdt_r_bk ], [ %srdt_d, %sdt_r_dy ]
  %ipir = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %f_dtr = fmul contract nsz <4 x float> %srdt, %ipir
  %cp_r = call float @pbrt_cosine_hemisphere_pdf(float %dtz)
  %pdf_dtr = fmul contract nsz float %cp_r, %pr
  %sra0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_dtr, 0
  %sra1 = insertvalue %struct.BSDFSample %sra0, %struct.Vec3f %wir_dt, 1
  %sra2 = insertvalue %struct.BSDFSample %sra1, float %pdf_dtr, 2
  %sra3 = insertvalue %struct.BSDFSample %sra2, i32 1, 3
  %sra4 = insertvalue %struct.BSDFSample %sra3, float 1.0, 4
  br label %to_world
sdt_t:
  %zt = select i1 %wo_neg_dt, float %dtz, float %ndtz
  %wit_dt = call %struct.Vec3f @pbrt_vec3_make(float %dtx, float %dty, float %zt)
  %sdt_tb2 = and i32 %sdt_bf, 2
  %sdt_t_isb = icmp ne i32 %sdt_tb2, 0
  br i1 %sdt_t_isb, label %sdt_t_bk, label %sdt_t_dy
sdt_t_bk:
  %sb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %stdt_b = call <4 x float> @dtrans_eval_baked_poly4(ptr %sb1p, i32 %sdt_bf, <4 x float> %lams)
  br label %sdt_t_fin
sdt_t_dy:
  %sdt_thp_t = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %sdt_th_t = load float, ptr %sdt_thp_t, align 4
  %stdt_d0 = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %ct_dt_v, <4 x float> %lams)
  %stdt_d = call <4 x float> @dtrans_apply_scale(<4 x float> %stdt_d0, ptr %mp, float %sdt_th_t)
  br label %sdt_t_fin
sdt_t_fin:
  %stdt = phi <4 x float> [ %stdt_b, %sdt_t_bk ], [ %stdt_d, %sdt_t_dy ]
  %ipit = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %f_dtt = fmul contract nsz <4 x float> %stdt, %ipit
  %cp_t = call float @pbrt_cosine_hemisphere_pdf(float %dtz)
  %pdf_dtt = fmul contract nsz float %cp_t, %pt
  %sta0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_dtt, 0
  %sta1 = insertvalue %struct.BSDFSample %sta0, %struct.Vec3f %wit_dt, 1
  %sta2 = insertvalue %struct.BSDFSample %sta1, float %pdf_dtt, 2
  %sta3 = insertvalue %struct.BSDFSample %sta2, i32 2, 3
  %sta4 = insertvalue %struct.BSDFSample %sta3, float 1.0, 4
  br label %to_world

s_cdiff:
  %scd_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %scd_thp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %scd_bf = load i32, ptr %scd_bfp, align 4
  %scd_th = load float, ptr %scd_thp, align 4
  %scd_lam0 = extractelement <4 x float> %lams, i32 0
  %scd_eta = call float @mat_load_eta_lam(ptr %mp, float %scd_lam0)
  %tr_cd0 = call %struct.TrowbridgeReitz @mat_load_tr0_cdiff(ptr %mp, i32 %scd_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %tr_cd = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cd0, i32 %reg)
  %sr_cd = call <4 x float> @mat_eval_albedo_r0(ptr %mp, i32 %scd_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  %alb_cd = call <4 x float> @mat_eval_albedo_r2(ptr %mp, i32 %scd_bf, <4 x float> %lams)
  %scd_s = call %struct.BSDFSample @coated_sample(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_cd, float %scd_eta, i32 0, <4 x float> %sr_cd, <4 x float> zeroinitializer, %struct.TrowbridgeReitz zeroinitializer, float %scd_th, <4 x float> %alb_cd)
  br label %to_world

s_ccond:
  %scc_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %scc_thp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %scc_bf = load i32, ptr %scc_bfp, align 4
  %scc_th = load float, ptr %scc_thp, align 4
  %scc_lam0 = extractelement <4 x float> %lams, i32 0
  %scc_eta = call float @mat_load_eta_lam(ptr %mp, float %scc_lam0)
  %tr_cct0 = call %struct.TrowbridgeReitz @mat_load_tr0_iso(ptr %mp, i32 %scc_bf)
  %tr_ccb0 = call %struct.TrowbridgeReitz @mat_load_tr1(ptr %mp, i32 %scc_bf)
  %tr_cct = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cct0, i32 %reg)
  %tr_ccb = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_ccb0, i32 %reg)
  %scc_b1 = and i32 %scc_bf, 1
  %scc_is_b = icmp ne i32 %scc_b1, 0
  br i1 %scc_is_b, label %scc_bk, label %scc_dyn
scc_bk:
  %sccb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %sccb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %scc_pe = load <4 x float>, ptr %sccb0p, align 4
  %scc_pk = load <4 x float>, ptr %sccb1p, align 4
  %eta_cc_sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %scc_pe, <4 x float> %lams)
  %k_cc_sb = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %scc_pk, <4 x float> %lams)
  br label %scc_go
scc_dyn:
  %scc_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %scc_tr = load i32, ptr %scc_t0p, align 4
  %scc_htr0 = icmp sge i32 %scc_tr, 0
  %scc_htr1 = icmp ne ptr %textures, null
  %scc_htr = and i1 %scc_htr0, %scc_htr1
  br i1 %scc_htr, label %scc_dyn_tex, label %scc_dyn_ek
scc_dyn_tex:
  %eta_cc_stx0 = call <4 x float> @spec_splat(float 1.0)
  %k_cc_stx0 = call <4 x float> @cond_eval_tex_refl_k(ptr %textures, i32 %scc_tr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  br label %scc_dyn_div
scc_dyn_ek:
  %scc_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %scc_r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %scc_rgb0 = load %struct.Vec3f, ptr %scc_r0p, align 4
  %scc_rgb1 = load %struct.Vec3f, ptr %scc_r1p, align 4
  %eta_cc_sek0 = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %scc_rgb0, <4 x float> %lams)
  %k_cc_sek0 = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %scc_rgb1, <4 x float> %lams)
  br label %scc_dyn_div
scc_dyn_div:
  %eta_cc0_s = phi <4 x float> [ %eta_cc_stx0, %scc_dyn_tex ], [ %eta_cc_sek0, %scc_dyn_ek ]
  %k_cc0_s = phi <4 x float> [ %k_cc_stx0, %scc_dyn_tex ], [ %k_cc_sek0, %scc_dyn_ek ]
  %v_ieta_s = call <4 x float> @spec_splat(float %scc_eta)
  %eta_cc_sd = fdiv contract nsz <4 x float> %eta_cc0_s, %v_ieta_s
  %k_cc_sd = fdiv contract nsz <4 x float> %k_cc0_s, %v_ieta_s
  br label %scc_go
scc_go:
  %eta_cc = phi <4 x float> [ %eta_cc_sb, %scc_bk ], [ %eta_cc_sd, %scc_dyn_div ]
  %k_cc = phi <4 x float> [ %k_cc_sb, %scc_bk ], [ %k_cc_sd, %scc_dyn_div ]
  %alb_cc = call <4 x float> @mat_eval_albedo_r2(ptr %mp, i32 %scc_bf, <4 x float> %lams)
  %scc_s = call %struct.BSDFSample @coated_sample(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_cct, float %scc_eta, i32 1, <4 x float> %eta_cc, <4 x float> %k_cc, %struct.TrowbridgeReitz %tr_ccb, float %scc_th, <4 x float> %alb_cc)
  br label %to_world

to_world:
  %bs = phi %struct.BSDFSample [ %sd4, %s_diff ], [ %sc_s, %s_cond_go ], [ %se_s, %s_diel ], [ %sra4, %sdt_r_fin ], [ %sta4, %sdt_t_fin ], [ %scd_s, %s_cdiff ], [ %scc_s, %scc_go ], [ %sh_sb, %s_hair_bk ], [ %sh_sd, %s_hair_dyn ], [ %std_s, %s_tdiel ], [ %ss_s, %s_sss ], [ %ms_s, %s_meas ]
  %wi_loc = extractvalue %struct.BSDFSample %bs, 1
  %wi_w = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %wi_loc)
  %bs_w = insertvalue %struct.BSDFSample %bs, %struct.Vec3f %wi_w, 1
  ret %struct.BSDFSample %bs_w
}

define dso_local %struct.BSDFSample @pbrt_bsdf_sample_diff_reg(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode, i32 %reg) nounwind {
entry:
  %r = call %struct.BSDFSample @bsdf_sample_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode, i32 %reg, i32 0)
  ret %struct.BSDFSample %r
}

define dso_local %struct.BSDFSample @pbrt_bsdf_sample_diff(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %r = call %struct.BSDFSample @bsdf_sample_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode, i32 0, i32 0)
  ret %struct.BSDFSample %r
}

define dso_local %struct.BSDFSample @pbrt_bsdf_sample_full(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %r = call %struct.BSDFSample @bsdf_sample_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode, i32 0, i32 0)
  ret %struct.BSDFSample %r
}

define dso_local %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams) nounwind {
entry:
  %u_p = extractvalue %struct.Vec2f %uv, 0
  %v_p = extractvalue %struct.Vec2f %uv, 1
  %p_def = call %struct.Vec3f @pbrt_vec3_make(float %u_p, float %v_p, float 0.0)
  %r = call %struct.BSDFSample @bsdf_sample_rec(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %p_def, i32 -1, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> zeroinitializer, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 0, i32 0, i32 0)
  ret %struct.BSDFSample %r
}

define dso_local %struct.BSDFSample @pbrt_bsdf_sample(ptr captures(none) %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %ns, %struct.Vec2f %uv, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams) nounwind {
entry:
  %r = call %struct.BSDFSample @pbrt_bsdf_sample_ex(ptr %mats, i32 %mat_id, ptr %textures, %struct.Vec3f %ns, %struct.Vec3f zeroinitializer, %struct.Vec2f %uv, %struct.Vec3f %wo_w, float %uc, %struct.Vec2f %u, <4 x float> %lams)
  ret %struct.BSDFSample %r
}

; Deterministic SplitMix64 hash of (p, wo, m0, m1) -> uniform float in [0, 1) matching v4 MixMaterial::ChooseMaterial
define internal float @mix_hash_u(%struct.Vec3f %p, %struct.Vec3f %wo, i32 %m0, i32 %m1) nounwind memory(none) alwaysinline {
entry:
  %px0 = extractvalue %struct.Vec3f %p, 0
  %py0 = extractvalue %struct.Vec3f %p, 1
  %pz0 = extractvalue %struct.Vec3f %p, 2
  %wx0 = extractvalue %struct.Vec3f %wo, 0
  %wy0 = extractvalue %struct.Vec3f %wo, 1
  %wz0 = extractvalue %struct.Vec3f %wo, 2
  %px = fadd float %px0, 0.0
  %py = fadd float %py0, 0.0
  %pz = fadd float %pz0, 0.0
  %wx = fadd float %wx0, 0.0
  %wy = fadd float %wy0, 0.0
  %wz = fadd float %wz0, 0.0
  %b0 = bitcast float %px to i32
  %b1 = bitcast float %py to i32
  %b2 = bitcast float %pz to i32
  %b3 = bitcast float %wx to i32
  %b4 = bitcast float %wy to i32
  %b5 = bitcast float %wz to i32
  %z0 = zext i32 %b0 to i64
  %z1 = zext i32 %b1 to i64
  %z2 = zext i32 %b2 to i64
  %z3 = zext i32 %b3 to i64
  %z4 = zext i32 %b4 to i64
  %z5 = zext i32 %b5 to i64
  %z6 = zext i32 %m0 to i64
  %z7 = zext i32 %m1 to i64
  %s1 = shl i64 %z1, 32
  %w0 = or i64 %z0, %s1
  %s3 = shl i64 %z3, 32
  %w1 = or i64 %z2, %s3
  %s5 = shl i64 %z5, 32
  %w2 = or i64 %z4, %s5
  %s7 = shl i64 %z7, 32
  %w3 = or i64 %z6, %s7
  %h0 = add i64 %w0, -7046029254386353131
  %h0a = lshr i64 %h0, 30
  %h0b = xor i64 %h0, %h0a
  %h0c = mul i64 %h0b, -4658895280553007687
  %h1 = xor i64 %h0c, %w1
  %h1a = lshr i64 %h1, 27
  %h1b = xor i64 %h1, %h1a
  %h1c = mul i64 %h1b, -7723592293110705685
  %h2 = xor i64 %h1c, %w2
  %h2a = lshr i64 %h2, 30
  %h2b = xor i64 %h2, %h2a
  %h2c = mul i64 %h2b, -4658895280553007687
  %h3 = xor i64 %h2c, %w3
  %h3a = lshr i64 %h3, 27
  %h3b = xor i64 %h3, %h3a
  %h3c = mul i64 %h3b, -7723592293110705685
  %h4a = lshr i64 %h3c, 31
  %h4 = xor i64 %h3c, %h4a
  %top24 = lshr i64 %h4, 40
  %uf = uitofp i64 %top24 to float
  %u = fmul float %uf, 0x3E70000000000000 ; 2^-24
  ret float %u
}

; Stochastically resolve Material "mix" (kind == 9) to a concrete child material id (matching v4 MixMaterial::ChooseMaterial).
; Writes resolved id into si->mat_id (field 9) and returns it.
define dso_local i32 @pbrt_resolve_mix_material(ptr readonly captures(none) %mats, i32 %n_mats, i32 %mat_id, ptr readonly captures(none) %textures, ptr captures(none) %si) nounwind {
entry:
  %r = call i32 @pbrt_resolve_mix_material_diff(ptr %mats, i32 %n_mats, i32 %mat_id, ptr %textures, ptr %si, <4 x float> zeroinitializer)
  ret i32 %r
}

define dso_local i32 @pbrt_resolve_mix_material_diff(ptr readonly captures(none) %mats, i32 %n_mats, i32 %mat_id, ptr readonly captures(none) %textures, ptr captures(none) %si, <4 x float> %uv_diffs) nounwind {
entry:
  %si_p = load %struct.Vec3f, ptr %si, align 4
  %si_wo_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 2
  %si_ns_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 4
  %si_uv_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 7
  %si_mat_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 9
  %si_tri_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 12
  %si_wo = load %struct.Vec3f, ptr %si_wo_p, align 4
  %si_ns = load %struct.Vec3f, ptr %si_ns_p, align 4
  %si_uv = load %struct.Vec2f, ptr %si_uv_p, align 4
  %si_tri = load i32, ptr %si_tri_p, align 4
  br label %loop

loop:
  %cur = phi i32 [ %mat_id, %entry ], [ %next, %step_pick ]
  %dep = phi i32 [ 0, %entry ], [ %dep1, %step_pick ]
  %ok0 = icmp sge i32 %cur, 0
  %ok1 = icmp slt i32 %cur, %n_mats
  %ok2 = icmp slt i32 %dep, 8
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok2
  br i1 %ok, label %chk_kind, label %done

chk_kind:
  %c64 = zext nneg i32 %cur to i64
  %mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %c64
  %mk = load i32, ptr %mp, align 4
  %is_mix = icmp eq i32 %mk, 9
  br i1 %is_mix, label %do_mix, label %done

do_mix:
  %m0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %m1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %atp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %rup = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 7
  %m0 = load i32, ptr %m0p, align 4
  %m1 = load i32, ptr %m1p, align 4
  %atid = load i32, ptr %atp, align 4
  %ru = load float, ptr %rup, align 4
  %amt0 = call float @eval_texture_float_full(ptr %textures, i32 %atid, float %ru, %struct.Vec3f %si_p, i32 %si_tri, %struct.Vec2f %si_uv, <4 x float> %uv_diffs, %struct.Vec3f %si_ns)
  %le0 = fcmp ule float %amt0, 0.0
  br i1 %le0, label %pick0, label %chk_ge1
chk_ge1:
  %ge1 = fcmp oge float %amt0, 1.0
  br i1 %ge1, label %pick1, label %do_hash
do_hash:
  %u = call float @mix_hash_u(%struct.Vec3f %si_p, %struct.Vec3f %si_wo, i32 %m0, i32 %m1)
  %lt_u = fcmp olt float %amt0, %u
  %picked = select i1 %lt_u, i32 %m0, i32 %m1
  br label %step_pick
pick0:
  br label %step_pick
pick1:
  br label %step_pick
step_pick:
  %next = phi i32 [ %m0, %pick0 ], [ %m1, %pick1 ], [ %picked, %do_hash ]
  %dep1 = add nuw nsw i32 %dep, 1
  br label %loop

done:
  store i32 %cur, ptr %si_mat_p, align 4
  ret i32 %cur
}

; ============================================================================
; Prepared Per-Interaction BSDF Shading State (LL3):
;   Evaluates shading frame, roughness + regularization, dispersive eta, and
;   textured spectral albedos ONCE per surface hit, reused across NEE f+pdf,
;   continuation sample, and proportional/deferred MIS pdf.
; ============================================================================

define dso_local i32 @pbrt_bsdf_prepare(ptr %mats, i32 %mat_id, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %wo_w, <4 x float> %lams, i32 %reg, ptr noalias captures(none) %out) nounwind {
entry:
  %bad0 = icmp eq ptr %mats, null
  %bad1 = icmp slt i32 %mat_id, 0
  %bad = or i1 %bad0, %bad1
  br i1 %bad, label %ret_no, label %go

go:
  %m64 = zext nneg i32 %mat_id to i64
  %mp = getelementptr inbounds %struct.PbrtMaterial, ptr %mats, i64 %m64
  %kind = load i32, ptr %mp, align 4
  switch i32 %kind, label %ret_no [
    i32 0, label %p_diff
    i32 1, label %build_frame
    i32 2, label %build_frame
    i32 3, label %p_dtrans
    i32 4, label %build_frame
    i32 5, label %build_frame
    i32 7, label %build_frame
  ]

ret_no:
  ret i32 0

p_diff:
  %d_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %d_bf = load i32, ptr %d_bfp, align 4
  %woz_d = call float @pbrt_vec3_dot(%struct.Vec3f %wo_w, %struct.Vec3f %ns)
  %sr_d = call <4 x float> @mat_eval_albedo_r0(ptr %mp, i32 %d_bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  %d_k_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 0
  %d_bf_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 1
  %d_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 5
  %d_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 8
  %d_wo_v = call %struct.Vec3f @pbrt_vec3_make(float %woz_d, float 0.0, float 0.0)
  store i32 0, ptr %d_k_p, align 4
  store i32 %d_bf, ptr %d_bf_p, align 4
  store %struct.Vec3f %d_wo_v, ptr %d_wo_p, align 4
  store <4 x float> %sr_d, ptr %d_s0_p, align 16
  ret i32 1

p_dtrans:
  %dt_bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %dt_bf = load i32, ptr %dt_bfp, align 4
  %woz_dt = call float @pbrt_vec3_dot(%struct.Vec3f %wo_w, %struct.Vec3f %ns)
  %dt_b8 = and i32 %dt_bf, 8
  %dt_is_bk = icmp ne i32 %dt_b8, 0
  br i1 %dt_is_bk, label %p_dt_bk, label %p_dt_dyn

p_dt_bk:
  %dt_ep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %dt_ev = load <4 x float>, ptr %dt_ep, align 4
  %dt_pr_b = extractelement <4 x float> %dt_ev, i32 0
  %dt_pt_b = extractelement <4 x float> %dt_ev, i32 1
  %dt_tot_b = extractelement <4 x float> %dt_ev, i32 2
  %dt_b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %dt_b1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %sr_dt_b = call <4 x float> @dtrans_eval_baked_poly4(ptr %dt_b0p, i32 %dt_bf, <4 x float> %lams)
  %st_dt_b = call <4 x float> @dtrans_eval_baked_poly4(ptr %dt_b1p, i32 %dt_bf, <4 x float> %lams)
  br label %p_dt_store

p_dt_dyn:
  %dt_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %dt_t1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 2
  %dt_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %dt_r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %dt_tr = load i32, ptr %dt_t0p, align 4
  %dt_tt = load i32, ptr %dt_t1p, align 4
  %dt_rgbr = load %struct.Vec3f, ptr %dt_r0p, align 4
  %dt_rgbt = load %struct.Vec3f, ptr %dt_r1p, align 4
  %cr_dt = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %dt_tr, %struct.Vec3f %dt_rgbr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %ct_dt = call %struct.Vec3f @eval_texture_rgb_full(ptr %textures, i32 %dt_tt, %struct.Vec3f %dt_rgbt, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %r0_raw = extractvalue %struct.Vec3f %cr_dt, 0
  %r1_raw = extractvalue %struct.Vec3f %cr_dt, 1
  %r2_raw = extractvalue %struct.Vec3f %cr_dt, 2
  %t0_raw = extractvalue %struct.Vec3f %ct_dt, 0
  %t1_raw = extractvalue %struct.Vec3f %ct_dt, 1
  %t2_raw = extractvalue %struct.Vec3f %ct_dt, 2
  %r0 = call float @clamp_nan_b(float %r0_raw, float 0.0, float 1.0)
  %r1 = call float @clamp_nan_b(float %r1_raw, float 0.0, float 1.0)
  %r2 = call float @clamp_nan_b(float %r2_raw, float 0.0, float 1.0)
  %t0 = call float @clamp_nan_b(float %t0_raw, float 0.0, float 1.0)
  %t1 = call float @clamp_nan_b(float %t1_raw, float 0.0, float 1.0)
  %t2 = call float @clamp_nan_b(float %t2_raw, float 0.0, float 1.0)
  %sra = fadd float %r0, %r1
  %sr_sum = fadd float %sra, %r2
  %sta = fadd float %t0, %t1
  %st_sum = fadd float %sta, %t2
  %dt_tot_d = fadd float %sr_sum, %st_sum
  %dt_tok = fcmp ogt float %dt_tot_d, 0.0
  %dt_pr_d0 = fdiv float %sr_sum, %dt_tot_d
  %dt_pt_d0 = fdiv float %st_sum, %dt_tot_d
  %dt_pr_d = select i1 %dt_tok, float %dt_pr_d0, float 0.0
  %dt_pt_d = select i1 %dt_tok, float %dt_pt_d0, float 0.0
  %dt_rb1 = and i32 %dt_bf, 1
  %dt_r_isb = icmp ne i32 %dt_rb1, 0
  br i1 %dt_r_isb, label %p_dt_r_bk, label %p_dt_r_dy
p_dt_r_bk:
  %dt_rb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %sr_dt_rb = call <4 x float> @dtrans_eval_baked_poly4(ptr %dt_rb0p, i32 %dt_bf, <4 x float> %lams)
  br label %p_dt_chk_t
p_dt_r_dy:
  %dt_thp_r = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %dt_th_r = load float, ptr %dt_thp_r, align 4
  %sr_dt_d0 = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %cr_dt, <4 x float> %lams)
  %sr_dt_rd = call <4 x float> @dtrans_apply_scale(<4 x float> %sr_dt_d0, ptr %mp, float %dt_th_r)
  br label %p_dt_chk_t
p_dt_chk_t:
  %sr_dt_d = phi <4 x float> [ %sr_dt_rb, %p_dt_r_bk ], [ %sr_dt_rd, %p_dt_r_dy ]
  %dt_tb2 = and i32 %dt_bf, 2
  %dt_t_isb = icmp ne i32 %dt_tb2, 0
  br i1 %dt_t_isb, label %p_dt_t_bk, label %p_dt_t_dy
p_dt_t_bk:
  %dt_tb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %st_dt_tb = call <4 x float> @dtrans_eval_baked_poly4(ptr %dt_tb1p, i32 %dt_bf, <4 x float> %lams)
  br label %p_dt_store
p_dt_t_dy:
  %dt_thp_t = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %dt_th_t = load float, ptr %dt_thp_t, align 4
  %st_dt_d0 = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %ct_dt, <4 x float> %lams)
  %st_dt_td = call <4 x float> @dtrans_apply_scale(<4 x float> %st_dt_d0, ptr %mp, float %dt_th_t)
  br label %p_dt_store

p_dt_store:
  %dt_pr_f = phi float [ %dt_pr_b, %p_dt_bk ], [ %dt_pr_d, %p_dt_t_bk ], [ %dt_pr_d, %p_dt_t_dy ]
  %dt_pt_f = phi float [ %dt_pt_b, %p_dt_bk ], [ %dt_pt_d, %p_dt_t_bk ], [ %dt_pt_d, %p_dt_t_dy ]
  %dt_tot_f = phi float [ %dt_tot_b, %p_dt_bk ], [ %dt_tot_d, %p_dt_t_bk ], [ %dt_tot_d, %p_dt_t_dy ]
  %sr_dt_f = phi <4 x float> [ %sr_dt_b, %p_dt_bk ], [ %sr_dt_d, %p_dt_t_bk ], [ %sr_dt_d, %p_dt_t_dy ]
  %st_dt_f = phi <4 x float> [ %st_dt_b, %p_dt_bk ], [ %st_dt_tb, %p_dt_t_bk ], [ %st_dt_td, %p_dt_t_dy ]
  %dt_k_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 0
  %dt_bf_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 1
  %dt_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 2
  %dt_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 3
  %dt_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 5
  %dt_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 8
  %dt_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 9
  %dt_wo_v = call %struct.Vec3f @pbrt_vec3_make(float %woz_dt, float %dt_tot_f, float 0.0)
  store i32 3, ptr %dt_k_p, align 4
  store i32 %dt_bf, ptr %dt_bf_p, align 4
  store float %dt_pr_f, ptr %dt_f0_p, align 4
  store float %dt_pt_f, ptr %dt_f1_p, align 4
  store %struct.Vec3f %dt_wo_v, ptr %dt_wo_p, align 4
  store <4 x float> %sr_dt_f, ptr %dt_s0_p, align 16
  store <4 x float> %st_dt_f, ptr %dt_s1_p, align 16
  ret i32 1

build_frame:
  %fr = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wo = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wo_w)
  %bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 17
  %bf = load i32, ptr %bfp, align 4
  %o_k_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 0
  %o_bf_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 1
  %o_fr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 4
  %o_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 5
  store i32 %kind, ptr %o_k_p, align 4
  store i32 %bf, ptr %o_bf_p, align 4
  store %struct.Frame %fr, ptr %o_fr_p, align 4
  store %struct.Vec3f %wo, ptr %o_wo_p, align 4
  switch i32 %kind, label %ret_no [
    i32 1, label %p_cond
    i32 2, label %p_diel
    i32 4, label %p_cdiff
    i32 5, label %p_ccond
    i32 7, label %p_hair
  ]

p_cond:
  %tr_c0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %bf)
  %tr_c = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_c0, i32 %reg)
  %c_b1 = and i32 %bf, 1
  %c_is_b = icmp ne i32 %c_b1, 0
  br i1 %c_is_b, label %p_cond_bk, label %p_cond_dyn
p_cond_bk:
  %cb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %cb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %c_pe = load <4 x float>, ptr %cb0p, align 4
  %c_pk = load <4 x float>, ptr %cb1p, align 4
  %eta_c_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %c_pe, <4 x float> %lams)
  %k_c_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %c_pk, <4 x float> %lams)
  br label %p_cond_st
p_cond_dyn:
  %c_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %c_tr = load i32, ptr %c_t0p, align 4
  %c_htr0 = icmp sge i32 %c_tr, 0
  %c_htr1 = icmp ne ptr %textures, null
  %c_htr = and i1 %c_htr0, %c_htr1
  br i1 %c_htr, label %p_cond_tex, label %p_cond_ek
p_cond_tex:
  %eta_c_tx = call <4 x float> @spec_splat(float 1.0)
  %k_c_tx = call <4 x float> @cond_eval_tex_refl_k(ptr %textures, i32 %c_tr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  br label %p_cond_st
p_cond_ek:
  %eta_c_ek = call <4 x float> @mat_eval_unb_r0(ptr %mp, i32 %bf, <4 x float> %lams)
  %k_c_ek = call <4 x float> @mat_eval_unb_r1(ptr %mp, i32 %bf, <4 x float> %lams)
  br label %p_cond_st
p_cond_st:
  %eta_c = phi <4 x float> [ %eta_c_bk, %p_cond_bk ], [ %eta_c_tx, %p_cond_tex ], [ %eta_c_ek, %p_cond_ek ]
  %k_c = phi <4 x float> [ %k_c_bk, %p_cond_bk ], [ %k_c_tx, %p_cond_tex ], [ %k_c_ek, %p_cond_ek ]
  %c_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 6
  %c_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 8
  %c_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 9
  store %struct.TrowbridgeReitz %tr_c, ptr %c_tr_p, align 4
  store <4 x float> %eta_c, ptr %c_s0_p, align 16
  store <4 x float> %k_c, ptr %c_s1_p, align 16
  ret i32 1

p_diel:
  %e_lam0 = extractelement <4 x float> %lams, i32 0
  %e_eta = call float @mat_load_eta_lam(ptr %mp, float %e_lam0)
  %tr_e0 = call %struct.TrowbridgeReitz @mat_load_tr0_aniso(ptr %mp, i32 %bf)
  %tr_e = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_e0, i32 %reg)
  %e_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 2
  %e_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 6
  store float %e_eta, ptr %e_f0_p, align 4
  store %struct.TrowbridgeReitz %tr_e, ptr %e_tr_p, align 4
  ret i32 1

p_cdiff:
  %cd_thp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %cd_th = load float, ptr %cd_thp, align 4
  %cd_lam0 = extractelement <4 x float> %lams, i32 0
  %cd_eta = call float @mat_load_eta_lam(ptr %mp, float %cd_lam0)
  %tr_cd0 = call %struct.TrowbridgeReitz @mat_load_tr0_cdiff(ptr %mp, i32 %bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns)
  %tr_cd = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cd0, i32 %reg)
  %sr_cd = call <4 x float> @mat_eval_albedo_r0(ptr %mp, i32 %bf, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  %alb_cd = call <4 x float> @mat_eval_albedo_r2(ptr %mp, i32 %bf, <4 x float> %lams)
  %cd_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 2
  %cd_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 3
  %cd_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 6
  %cd_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 8
  %cd_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 9
  store float %cd_eta, ptr %cd_f0_p, align 4
  store float %cd_th, ptr %cd_f1_p, align 4
  store %struct.TrowbridgeReitz %tr_cd, ptr %cd_tr_p, align 4
  store <4 x float> %sr_cd, ptr %cd_s0_p, align 16
  store <4 x float> %alb_cd, ptr %cd_s1_p, align 16
  ret i32 1

p_ccond:
  %cc_thp = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 10
  %cc_th = load float, ptr %cc_thp, align 4
  %cc_lam0 = extractelement <4 x float> %lams, i32 0
  %cc_eta = call float @mat_load_eta_lam(ptr %mp, float %cc_lam0)
  %tr_cct0 = call %struct.TrowbridgeReitz @mat_load_tr0_iso(ptr %mp, i32 %bf)
  %tr_ccb0 = call %struct.TrowbridgeReitz @mat_load_tr1(ptr %mp, i32 %bf)
  %tr_cct = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_cct0, i32 %reg)
  %tr_ccb = call %struct.TrowbridgeReitz @maybe_reg_tr(%struct.TrowbridgeReitz %tr_ccb0, i32 %reg)
  %cc_b1 = and i32 %bf, 1
  %cc_is_b = icmp ne i32 %cc_b1, 0
  br i1 %cc_is_b, label %p_cc_bk, label %p_cc_dyn
p_cc_bk:
  %ccb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %ccb1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 14
  %cc_pe = load <4 x float>, ptr %ccb0p, align 4
  %cc_pk = load <4 x float>, ptr %ccb1p, align 4
  %eta_cc_b = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %cc_pe, <4 x float> %lams)
  %k_cc_b = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %cc_pk, <4 x float> %lams)
  br label %p_cc_st
p_cc_dyn:
  %cc_t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 1
  %cc_tr = load i32, ptr %cc_t0p, align 4
  %cc_htr0 = icmp sge i32 %cc_tr, 0
  %cc_htr1 = icmp ne ptr %textures, null
  %cc_htr = and i1 %cc_htr0, %cc_htr1
  br i1 %cc_htr, label %p_cc_tex, label %p_cc_ek
p_cc_tex:
  %eta_cc_tx0 = call <4 x float> @spec_splat(float 1.0)
  %k_cc_tx0 = call <4 x float> @cond_eval_tex_refl_k(ptr %textures, i32 %cc_tr, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, <4 x float> %uv_diffs, %struct.Vec3f %ns, <4 x float> %lams)
  br label %p_cc_div
p_cc_ek:
  %cc_r0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 4
  %cc_r1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 5
  %cc_rgb0 = load %struct.Vec3f, ptr %cc_r0p, align 4
  %cc_rgb1 = load %struct.Vec3f, ptr %cc_r1p, align 4
  %eta_cc_ek0 = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %cc_rgb0, <4 x float> %lams)
  %k_cc_ek0 = call <4 x float> @pbrt_rgb_to_unbounded_spec4(%struct.Vec3f %cc_rgb1, <4 x float> %lams)
  br label %p_cc_div
p_cc_div:
  %eta_cc0 = phi <4 x float> [ %eta_cc_tx0, %p_cc_tex ], [ %eta_cc_ek0, %p_cc_ek ]
  %k_cc0 = phi <4 x float> [ %k_cc_tx0, %p_cc_tex ], [ %k_cc_ek0, %p_cc_ek ]
  %v_ieta = call <4 x float> @spec_splat(float %cc_eta)
  %eta_cc_d = fdiv contract nsz <4 x float> %eta_cc0, %v_ieta
  %k_cc_d = fdiv contract nsz <4 x float> %k_cc0, %v_ieta
  br label %p_cc_st
p_cc_st:
  %eta_cc = phi <4 x float> [ %eta_cc_b, %p_cc_bk ], [ %eta_cc_d, %p_cc_div ]
  %k_cc = phi <4 x float> [ %k_cc_b, %p_cc_bk ], [ %k_cc_d, %p_cc_div ]
  %alb_cc = call <4 x float> @mat_eval_albedo_r2(ptr %mp, i32 %bf, <4 x float> %lams)
  %cc_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 2
  %cc_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 3
  %cc_tr0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 6
  %cc_tr1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 7
  %cc_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 8
  %cc_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 9
  %cc_s2_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 10
  store float %cc_eta, ptr %cc_f0_p, align 4
  store float %cc_th, ptr %cc_f1_p, align 4
  store %struct.TrowbridgeReitz %tr_cct, ptr %cc_tr0_p, align 4
  store %struct.TrowbridgeReitz %tr_ccb, ptr %cc_tr1_p, align 4
  store <4 x float> %eta_cc, ptr %cc_s0_p, align 16
  store <4 x float> %k_cc, ptr %cc_s1_p, align 16
  store <4 x float> %alb_cc, ptr %cc_s2_p, align 16
  ret i32 1

p_hair:
  %h_eta = call float @mat_load_eta(ptr %mp)
  %uv_vh = extractvalue %struct.Vec2f %uv, 1
  %h0_p = call contract nsz float @llvm.fmuladd.f32(float 2.0, float %uv_vh, float -1.0)
  %h_v = call float @clamp_nan_b(float %h0_p, float -1.0, float 1.0)
  %h_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 2
  %h_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 3
  %h_mp_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 11
  store float %h_eta, ptr %h_f0_p, align 4
  store float %h_v, ptr %h_f1_p, align 4
  store ptr %mp, ptr %h_mp_p, align 8
  %h_b1 = and i32 %bf, 1
  %h_is_bk = icmp ne i32 %h_b1, 0
  %h_is_bk_e = call i1 @llvm.expect.i1(i1 %h_is_bk, i1 true)
  br i1 %h_is_bk_e, label %p_hair_sa, label %p_hair_ret
p_hair_sa:
  %hb0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 13
  %hbep = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 16
  %h_poly = load <4 x float>, ptr %hb0p, align 4
  %h_sa_raw = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %h_poly, <4 x float> %lams)
  %hf3p = getelementptr inbounds %struct.PbrtMaterial, ptr %mp, i64 0, i32 3
  %h_is_refl_b = load i32, ptr %hf3p, align 4
  %h_is_refl = icmp ne i32 %h_is_refl_b, 0
  br i1 %h_is_refl, label %p_hair_refl, label %p_hair_sa_st
p_hair_refl:
  %h_ev = load <4 x float>, ptr %hbep, align 4
  %h_inv_d = extractelement <4 x float> %h_ev, i32 3
  %h_sa_c = call <4 x float> @hair_sigma_a_from_reflectance_fast(<4 x float> %h_sa_raw, float %h_inv_d)
  br label %p_hair_sa_st
p_hair_sa_st:
  %h_sa = phi <4 x float> [ %h_sa_raw, %p_hair_sa ], [ %h_sa_c, %p_hair_refl ]
  %h_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %out, i64 0, i32 8
  store <4 x float> %h_sa, ptr %h_s0_p, align 16
  br label %p_hair_ret
p_hair_ret:
  ret i32 1
}

define dso_local <4 x float> @pbrt_bsdf_prepared_f_and_pdf(ptr readonly captures(none) %prep, %struct.Vec3f %ns, %struct.Vec3f %wi_w, <4 x float> %lams, i32 %mode, ptr captures(none) %out_pdf) nounwind {
entry:
  %kind = load i32, ptr %prep, align 4
  %want_pdf = icmp ne ptr %out_pdf, null
  switch i32 %kind, label %load_frame [
    i32 0, label %pf_diff
    i32 3, label %pf_dtrans
  ]

pf_diff:
  %d_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %woz_d = load float, ptr %d_wo_p, align 4
  %wiz_d = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pz_d = fmul contract nsz float %woz_d, %wiz_d
  %sh_d = fcmp ogt float %pz_d, 0.0
  br i1 %sh_d, label %pf_diff_ok, label %ret0
pf_diff_ok:
  %d_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %sr_d = load <4 x float>, ptr %d_s0_p, align 16
  %ipi_d = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %fd = fmul contract nsz <4 x float> %sr_d, %ipi_d
  br i1 %want_pdf, label %pf_diff_p, label %pf_diff_ret
pf_diff_p:
  %aci_d = call float @llvm.fabs.f32(float %wiz_d)
  %pd_d = call float @pbrt_cosine_hemisphere_pdf(float %aci_d)
  store float %pd_d, ptr %out_pdf, align 4
  br label %pf_diff_ret
pf_diff_ret:
  ret <4 x float> %fd

pf_dtrans:
  %dt_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %dt_wo_v = load %struct.Vec3f, ptr %dt_wo_p, align 4
  %woz_dt = extractvalue %struct.Vec3f %dt_wo_v, 0
  %tot_dt = extractvalue %struct.Vec3f %dt_wo_v, 1
  %wiz_dt = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pz_dt = fmul contract nsz float %woz_dt, %wiz_dt
  %sh_dt = fcmp ogt float %pz_dt, 0.0
  %dt_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %dt_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %dt_sp_p = select i1 %sh_dt, ptr %dt_s0_p, ptr %dt_s1_p
  %dt_sp = load <4 x float>, ptr %dt_sp_p, align 16
  %ipi_dt = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %fdt = fmul contract nsz <4 x float> %dt_sp, %ipi_dt
  br i1 %want_pdf, label %pf_dt_p, label %pf_dt_ret
pf_dt_p:
  %dt_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %dt_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %dt_pr = load float, ptr %dt_f0_p, align 4
  %dt_pt = load float, ptr %dt_f1_p, align 4
  %dt_tok = fcmp ogt float %tot_dt, 0.0
  %dt_wt = select i1 %sh_dt, float %dt_pr, float %dt_pt
  %dt_aci = call float @llvm.fabs.f32(float %wiz_dt)
  %dt_cp = call float @pbrt_cosine_hemisphere_pdf(float %dt_aci)
  %dt_p0 = fmul contract nsz float %dt_wt, %dt_cp
  %dt_pf = select i1 %dt_tok, float %dt_p0, float 0.0
  store float %dt_pf, ptr %out_pdf, align 4
  br label %pf_dt_ret
pf_dt_ret:
  ret <4 x float> %fdt

load_frame:
  %fr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 4
  %wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %fr = load %struct.Frame, ptr %fr_p, align 4
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %wi = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wi_w)
  switch i32 %kind, label %ret0 [
    i32 1, label %pf_cond
    i32 2, label %pf_diel
    i32 4, label %pf_cdiff
    i32 5, label %pf_ccond
    i32 7, label %pf_hair
  ]

pf_cond:
  %c_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %c_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %c_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %tr_c = load %struct.TrowbridgeReitz, ptr %c_tr_p, align 4
  %eta_c = load <4 x float>, ptr %c_s0_p, align 16
  %k_c = load <4 x float>, ptr %c_s1_p, align 16
  br i1 %want_pdf, label %pf_cond_fp, label %pf_cond_f
pf_cond_fp:
  %fc_fp = call <4 x float> @conductor_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_c, <4 x float> %eta_c, <4 x float> %k_c, ptr %out_pdf)
  ret <4 x float> %fc_fp
pf_cond_f:
  %fc = call <4 x float> @conductor_f(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_c, <4 x float> %eta_c, <4 x float> %k_c)
  ret <4 x float> %fc

pf_diel:
  %e_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %e_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %e_eta = load float, ptr %e_f0_p, align 4
  %tr_e = load %struct.TrowbridgeReitz, ptr %e_tr_p, align 4
  br i1 %want_pdf, label %pf_diel_fp, label %pf_diel_f
pf_diel_fp:
  %fe_fp = call <4 x float> @dielectric_f_and_pdf_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_e, float %e_eta, i32 %mode, i32 3, ptr %out_pdf)
  ret <4 x float> %fe_fp
pf_diel_f:
  %fe = call <4 x float> @dielectric_f_mode(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_e, float %e_eta, i32 %mode)
  ret <4 x float> %fe

pf_cdiff:
  %cd_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %cd_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %cd_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %cd_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %cd_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %cd_eta = load float, ptr %cd_f0_p, align 4
  %cd_th = load float, ptr %cd_f1_p, align 4
  %tr_cd = load %struct.TrowbridgeReitz, ptr %cd_tr_p, align 4
  %sr_cd = load <4 x float>, ptr %cd_s0_p, align 16
  %alb_cd = load <4 x float>, ptr %cd_s1_p, align 16
  %fcd = call <4 x float> @coated_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cd, float %cd_eta, i32 0, <4 x float> %sr_cd, <4 x float> zeroinitializer, %struct.TrowbridgeReitz zeroinitializer, float %cd_th, <4 x float> %alb_cd, ptr %out_pdf)
  ret <4 x float> %fcd

pf_ccond:
  %cc_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %cc_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %cc_tr0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %cc_tr1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 7
  %cc_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %cc_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %cc_s2_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 10
  %cc_eta = load float, ptr %cc_f0_p, align 4
  %cc_th = load float, ptr %cc_f1_p, align 4
  %tr_cct = load %struct.TrowbridgeReitz, ptr %cc_tr0_p, align 4
  %tr_ccb = load %struct.TrowbridgeReitz, ptr %cc_tr1_p, align 4
  %eta_cc = load <4 x float>, ptr %cc_s0_p, align 16
  %k_cc = load <4 x float>, ptr %cc_s1_p, align 16
  %alb_cc = load <4 x float>, ptr %cc_s2_p, align 16
  %fcc = call <4 x float> @coated_f_and_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cct, float %cc_eta, i32 1, <4 x float> %eta_cc, <4 x float> %k_cc, %struct.TrowbridgeReitz %tr_ccb, float %cc_th, <4 x float> %alb_cc, ptr %out_pdf)
  ret <4 x float> %fcc

pf_hair:
  %h_bf_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 1
  %h_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %h_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %h_mp_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 11
  %h_bf = load i32, ptr %h_bf_p, align 4
  %h_eta = load float, ptr %h_f0_p, align 4
  %h_v = load float, ptr %h_f1_p, align 4
  %h_mp = load ptr, ptr %h_mp_p, align 8
  %h_bk0 = and i32 %h_bf, 1
  %h_is_bk = icmp ne i32 %h_bk0, 0
  %h_is_bk_e = call i1 @llvm.expect.i1(i1 %h_is_bk, i1 true)
  br i1 %h_is_bk_e, label %pf_hair_bk, label %pf_hair_dyn
pf_hair_bk:
  %h_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %h_sa = load <4 x float>, ptr %h_s0_p, align 16
  %fh_bk = call <4 x float> @hair_eval_core(ptr %h_mp, i32 %h_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_v, float %h_eta, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, <4 x float> %lams, i1 true, <4 x float> %h_sa, i32 1, ptr %out_pdf)
  ret <4 x float> %fh_bk
pf_hair_dyn:
  %hr0p = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 4
  %hrup = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 7
  %hrvp = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 8
  %h_rgb0 = load %struct.Vec3f, ptr %hr0p, align 4
  %h_ru = load float, ptr %hrup, align 4
  %h_rv = load float, ptr %hrvp, align 4
  %eum_h = extractvalue %struct.Vec3f %h_rgb0, 0
  %phe_h = extractvalue %struct.Vec3f %h_rgb0, 1
  %alp_h = extractvalue %struct.Vec3f %h_rgb0, 2
  %fh = call <4 x float> @hair_eval_core(ptr %h_mp, i32 %h_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_v, float %h_eta, float %eum_h, float %phe_h, float %alp_h, float %h_ru, float %h_rv, <4 x float> %lams, i1 false, <4 x float> zeroinitializer, i32 1, ptr %out_pdf)
  ret <4 x float> %fh

ret0:
  br i1 %want_pdf, label %ret0_st, label %ret0_fin
ret0_st:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret0_fin
ret0_fin:
  ret <4 x float> zeroinitializer
}

define dso_local float @pbrt_bsdf_prepared_pdf(ptr readonly captures(none) %prep, %struct.Vec3f %ns, %struct.Vec3f %wi_w, <4 x float> %lams) nounwind {
entry:
  %hp_out = alloca float, align 4
  %kind = load i32, ptr %prep, align 4
  switch i32 %kind, label %load_frame [
    i32 0, label %pp_diff
    i32 3, label %pp_dtrans
  ]

pp_diff:
  %d_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %woz_d = load float, ptr %d_wo_p, align 4
  %wiz_d = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pz_d = fmul contract nsz float %woz_d, %wiz_d
  %sh_d = fcmp ogt float %pz_d, 0.0
  %aci_d = call float @llvm.fabs.f32(float %wiz_d)
  %pd_d = call float @pbrt_cosine_hemisphere_pdf(float %aci_d)
  %rd_d = select i1 %sh_d, float %pd_d, float 0.0
  ret float %rd_d

pp_dtrans:
  %dt_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %dt_wo_v = load %struct.Vec3f, ptr %dt_wo_p, align 4
  %woz_dt = extractvalue %struct.Vec3f %dt_wo_v, 0
  %tot_dt = extractvalue %struct.Vec3f %dt_wo_v, 1
  %tot_bad = fcmp ule float %tot_dt, 0.0
  br i1 %tot_bad, label %p_zero, label %pp_dt_ok
pp_dt_ok:
  %dt_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %dt_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %pr_dt = load float, ptr %dt_f0_p, align 4
  %pt_dt = load float, ptr %dt_f1_p, align 4
  %wiz_dt = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %pz_dt = fmul contract nsz float %woz_dt, %wiz_dt
  %sh_dt = fcmp ogt float %pz_dt, 0.0
  %wt_dt = select i1 %sh_dt, float %pr_dt, float %pt_dt
  %aci_dt = call float @llvm.fabs.f32(float %wiz_dt)
  %cp_dt = call float @pbrt_cosine_hemisphere_pdf(float %aci_dt)
  %res_dt = fmul contract nsz float %wt_dt, %cp_dt
  ret float %res_dt

load_frame:
  %fr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 4
  %wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %fr = load %struct.Frame, ptr %fr_p, align 4
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  %wi = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %wi_w)
  switch i32 %kind, label %p_zero [
    i32 1, label %pp_cond
    i32 2, label %pp_diel
    i32 4, label %pp_cdiff
    i32 5, label %pp_ccond
    i32 7, label %pp_hair
  ]

pp_cond:
  %c_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %tr_c = load %struct.TrowbridgeReitz, ptr %c_tr_p, align 4
  %pc = call float @conductor_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_c)
  ret float %pc

pp_diel:
  %e_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %e_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %e_eta = load float, ptr %e_f0_p, align 4
  %tr_e = load %struct.TrowbridgeReitz, ptr %e_tr_p, align 4
  %pe = call float @dielectric_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_e, float %e_eta)
  ret float %pe

pp_cdiff:
  %cd_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %cd_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %cd_eta = load float, ptr %cd_f0_p, align 4
  %tr_cd = load %struct.TrowbridgeReitz, ptr %cd_tr_p, align 4
  %pcd = call float @coated_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cd, float %cd_eta, i32 0, %struct.TrowbridgeReitz zeroinitializer)
  ret float %pcd

pp_ccond:
  %cc_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %cc_tr0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %cc_tr1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 7
  %cc_eta = load float, ptr %cc_f0_p, align 4
  %tr_cct = load %struct.TrowbridgeReitz, ptr %cc_tr0_p, align 4
  %tr_ccb = load %struct.TrowbridgeReitz, ptr %cc_tr1_p, align 4
  %pcc = call float @coated_pdf(%struct.Vec3f %wo, %struct.Vec3f %wi, %struct.TrowbridgeReitz %tr_cct, float %cc_eta, i32 1, %struct.TrowbridgeReitz %tr_ccb)
  ret float %pcc

pp_hair:
  %h_bf_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 1
  %h_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %h_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %h_mp_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 11
  %h_bf = load i32, ptr %h_bf_p, align 4
  %h_eta = load float, ptr %h_f0_p, align 4
  %h_v = load float, ptr %h_f1_p, align 4
  %h_mp = load ptr, ptr %h_mp_p, align 8
  %h_bk0 = and i32 %h_bf, 1
  %h_is_bk = icmp ne i32 %h_bk0, 0
  %h_is_bk_e = call i1 @llvm.expect.i1(i1 %h_is_bk, i1 true)
  br i1 %h_is_bk_e, label %pp_hair_bk, label %pp_hair_dyn
pp_hair_bk:
  %h_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %h_sa = load <4 x float>, ptr %h_s0_p, align 16
  %dummy_hb = call <4 x float> @hair_eval_core(ptr %h_mp, i32 %h_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_v, float %h_eta, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, <4 x float> %lams, i1 true, <4 x float> %h_sa, i32 0, ptr %hp_out)
  %ph_rb = load float, ptr %hp_out, align 4
  ret float %ph_rb
pp_hair_dyn:
  %hr0p = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 4
  %hrup = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 7
  %hrvp = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 8
  %h_rgb0 = load %struct.Vec3f, ptr %hr0p, align 4
  %h_ru = load float, ptr %hrup, align 4
  %h_rv = load float, ptr %hrvp, align 4
  %eum_p = extractvalue %struct.Vec3f %h_rgb0, 0
  %phe_p = extractvalue %struct.Vec3f %h_rgb0, 1
  %alp_p = extractvalue %struct.Vec3f %h_rgb0, 2
  %dummy_h = call <4 x float> @hair_eval_core(ptr %h_mp, i32 %h_bf, %struct.Vec3f %wo, %struct.Vec3f %wi, float %h_v, float %h_eta, float %eum_p, float %phe_p, float %alp_p, float %h_ru, float %h_rv, <4 x float> %lams, i1 false, <4 x float> zeroinitializer, i32 0, ptr %hp_out)
  %ph_r = load float, ptr %hp_out, align 4
  ret float %ph_r

p_zero:
  ret float 0.0
}

define dso_local %struct.BSDFSample @pbrt_bsdf_prepared_sample(ptr readonly captures(none) %prep, %struct.Vec3f %ns, %struct.Vec3f %dpdu, float %uc, %struct.Vec2f %u, <4 x float> %lams, i32 %mode) nounwind {
entry:
  %kind = load i32, ptr %prep, align 4
  switch i32 %kind, label %load_frame [
    i32 0, label %ps_diff
    i32 3, label %ps_dtrans
  ]

ps_diff:
  %d_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %d_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %woz_d = load float, ptr %d_wo_p, align 4
  %sr_d = load <4 x float>, ptr %d_s0_p, align 16
  %fr_d = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wi_d0 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %wo_neg_d = fcmp olt float %woz_d, 0.0
  %dx = extractvalue %struct.Vec3f %wi_d0, 0
  %dy = extractvalue %struct.Vec3f %wi_d0, 1
  %dz = extractvalue %struct.Vec3f %wi_d0, 2
  %ndz = fneg float %dz
  %dzf = select i1 %wo_neg_d, float %ndz, float %dz
  %wi_dl = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %dzf)
  %wi_dw = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr_d, %struct.Vec3f %wi_dl)
  %ipi_d = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %f_d = fmul contract nsz <4 x float> %sr_d, %ipi_d
  %pdf_d = call float @pbrt_cosine_hemisphere_pdf(float %dz)
  %sd0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_d, 0
  %sd1 = insertvalue %struct.BSDFSample %sd0, %struct.Vec3f %wi_dw, 1
  %sd2 = insertvalue %struct.BSDFSample %sd1, float %pdf_d, 2
  %sd3 = insertvalue %struct.BSDFSample %sd2, i32 1, 3
  %sd4 = insertvalue %struct.BSDFSample %sd3, float 1.0, 4
  ret %struct.BSDFSample %sd4

ps_dtrans:
  %dt_wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %dt_wo_v = load %struct.Vec3f, ptr %dt_wo_p, align 4
  %woz_dt = extractvalue %struct.Vec3f %dt_wo_v, 0
  %tot_dt = extractvalue %struct.Vec3f %dt_wo_v, 1
  %tot_bad = fcmp ule float %tot_dt, 0.0
  br i1 %tot_bad, label %s_empty, label %ps_dt_go
ps_dt_go:
  %dt_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %dt_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %pr_dt = load float, ptr %dt_f0_p, align 4
  %pt_dt = load float, ptr %dt_f1_p, align 4
  %fr_dt = call %struct.Frame @frame_from_xz(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wi_dt0 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %dtx = extractvalue %struct.Vec3f %wi_dt0, 0
  %dty = extractvalue %struct.Vec3f %wi_dt0, 1
  %dtz = extractvalue %struct.Vec3f %wi_dt0, 2
  %ndtz = fneg float %dtz
  %do_r = fcmp olt float %uc, %pr_dt
  %wo_neg_dt = fcmp olt float %woz_dt, 0.0
  %dt_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %dt_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %zr = select i1 %wo_neg_dt, float %ndtz, float %dtz
  %zt = select i1 %wo_neg_dt, float %dtz, float %ndtz
  %z_sel = select i1 %do_r, float %zr, float %zt
  %wi_dtl = call %struct.Vec3f @pbrt_vec3_make(float %dtx, float %dty, float %z_sel)
  %wi_dtw = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr_dt, %struct.Vec3f %wi_dtl)
  %dt_sp_p = select i1 %do_r, ptr %dt_s0_p, ptr %dt_s1_p
  %dt_sp = load <4 x float>, ptr %dt_sp_p, align 16
  %ipi_dt = call <4 x float> @spec_splat(float 0x3FD45F3060000000)
  %f_dt = fmul contract nsz <4 x float> %dt_sp, %ipi_dt
  %cp_dt = call float @pbrt_cosine_hemisphere_pdf(float %dtz)
  %prob_dt = select i1 %do_r, float %pr_dt, float %pt_dt
  %pdf_dt = fmul contract nsz float %cp_dt, %prob_dt
  %fl_dt = select i1 %do_r, i32 1, i32 2
  %sdt0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_dt, 0
  %sdt1 = insertvalue %struct.BSDFSample %sdt0, %struct.Vec3f %wi_dtw, 1
  %sdt2 = insertvalue %struct.BSDFSample %sdt1, float %pdf_dt, 2
  %sdt3 = insertvalue %struct.BSDFSample %sdt2, i32 %fl_dt, 3
  %sdt4 = insertvalue %struct.BSDFSample %sdt3, float 1.0, 4
  ret %struct.BSDFSample %sdt4

load_frame:
  %fr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 4
  %wo_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 5
  %fr = load %struct.Frame, ptr %fr_p, align 4
  %wo = load %struct.Vec3f, ptr %wo_p, align 4
  switch i32 %kind, label %s_empty [
    i32 1, label %ps_cond
    i32 2, label %ps_diel
    i32 4, label %ps_cdiff
    i32 5, label %ps_ccond
    i32 7, label %ps_hair
  ]

ps_cond:
  %c_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %c_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %c_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %tr_c = load %struct.TrowbridgeReitz, ptr %c_tr_p, align 4
  %eta_c = load <4 x float>, ptr %c_s0_p, align 16
  %k_c = load <4 x float>, ptr %c_s1_p, align 16
  %sc_s = call %struct.BSDFSample @conductor_sample(%struct.Vec3f %wo, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_c, <4 x float> %eta_c, <4 x float> %k_c)
  br label %to_world

ps_diel:
  %e_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %e_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %e_eta = load float, ptr %e_f0_p, align 4
  %tr_e = load %struct.TrowbridgeReitz, ptr %e_tr_p, align 4
  %se_s = call %struct.BSDFSample @dielectric_sample_flags(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_e, float %e_eta, i32 %mode, i32 3)
  br label %to_world

ps_cdiff:
  %cd_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %cd_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %cd_tr_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %cd_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %cd_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %cd_eta = load float, ptr %cd_f0_p, align 4
  %cd_th = load float, ptr %cd_f1_p, align 4
  %tr_cd = load %struct.TrowbridgeReitz, ptr %cd_tr_p, align 4
  %sr_cd = load <4 x float>, ptr %cd_s0_p, align 16
  %alb_cd = load <4 x float>, ptr %cd_s1_p, align 16
  %scd_s = call %struct.BSDFSample @coated_sample(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_cd, float %cd_eta, i32 0, <4 x float> %sr_cd, <4 x float> zeroinitializer, %struct.TrowbridgeReitz zeroinitializer, float %cd_th, <4 x float> %alb_cd)
  br label %to_world

ps_ccond:
  %cc_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %cc_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %cc_tr0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 6
  %cc_tr1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 7
  %cc_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %cc_s1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 9
  %cc_s2_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 10
  %cc_eta = load float, ptr %cc_f0_p, align 4
  %cc_th = load float, ptr %cc_f1_p, align 4
  %tr_cct = load %struct.TrowbridgeReitz, ptr %cc_tr0_p, align 4
  %tr_ccb = load %struct.TrowbridgeReitz, ptr %cc_tr1_p, align 4
  %eta_cc = load <4 x float>, ptr %cc_s0_p, align 16
  %k_cc = load <4 x float>, ptr %cc_s1_p, align 16
  %alb_cc = load <4 x float>, ptr %cc_s2_p, align 16
  %scc_s = call %struct.BSDFSample @coated_sample(%struct.Vec3f %wo, float %uc, %struct.Vec2f %u, %struct.TrowbridgeReitz %tr_cct, float %cc_eta, i32 1, <4 x float> %eta_cc, <4 x float> %k_cc, %struct.TrowbridgeReitz %tr_ccb, float %cc_th, <4 x float> %alb_cc)
  br label %to_world

ps_hair:
  %h_bf_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 1
  %h_f0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 2
  %h_f1_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 3
  %h_mp_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 11
  %h_bf = load i32, ptr %h_bf_p, align 4
  %h_eta = load float, ptr %h_f0_p, align 4
  %h_v = load float, ptr %h_f1_p, align 4
  %h_mp = load ptr, ptr %h_mp_p, align 8
  %h_bk0 = and i32 %h_bf, 1
  %h_is_bk = icmp ne i32 %h_bk0, 0
  %h_is_bk_e = call i1 @llvm.expect.i1(i1 %h_is_bk, i1 true)
  br i1 %h_is_bk_e, label %ps_hair_bk, label %ps_hair_dyn
ps_hair_bk:
  %h_s0_p = getelementptr inbounds %struct.PbrtPreparedBSDF, ptr %prep, i64 0, i32 8
  %h_sa = load <4 x float>, ptr %h_s0_p, align 16
  %sh_sb = call %struct.BSDFSample @hair_sample(ptr %h_mp, i32 %h_bf, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, float %h_v, float %h_eta, float 0.0, float 0.0, float 0.0, float 0.0, float 0.0, <4 x float> %lams, i1 true, <4 x float> %h_sa)
  br label %to_world
ps_hair_dyn:
  %hr0p = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 4
  %hrup = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 7
  %hrvp = getelementptr inbounds %struct.PbrtMaterial, ptr %h_mp, i64 0, i32 8
  %h_rgb0 = load %struct.Vec3f, ptr %hr0p, align 4
  %h_ru = load float, ptr %hrup, align 4
  %h_rv = load float, ptr %hrvp, align 4
  %eum_s = extractvalue %struct.Vec3f %h_rgb0, 0
  %phe_s = extractvalue %struct.Vec3f %h_rgb0, 1
  %alp_s = extractvalue %struct.Vec3f %h_rgb0, 2
  %sh_sd = call %struct.BSDFSample @hair_sample(ptr %h_mp, i32 %h_bf, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, float %h_v, float %h_eta, float %eum_s, float %phe_s, float %alp_s, float %h_ru, float %h_rv, <4 x float> %lams, i1 false, <4 x float> zeroinitializer)
  br label %to_world

to_world:
  %bs = phi %struct.BSDFSample [ %sc_s, %ps_cond ], [ %se_s, %ps_diel ], [ %scd_s, %ps_cdiff ], [ %scc_s, %ps_ccond ], [ %sh_sb, %ps_hair_bk ], [ %sh_sd, %ps_hair_dyn ]
  %wi_loc = extractvalue %struct.BSDFSample %bs, 1
  %wi_w = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %wi_loc)
  %bs_w = insertvalue %struct.BSDFSample %bs, %struct.Vec3f %wi_w, 1
  ret %struct.BSDFSample %bs_w

s_empty:
  ret %struct.BSDFSample zeroinitializer
}
