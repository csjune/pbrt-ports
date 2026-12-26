; lib/core/bssrdf.ll -- Phase 6 Subsurface (Exact pbrt-v4 100x64 TabulatedBSSRDF +
; Measured presets from pbrt-v4) & MeasuredMaterial (.bsdf loader & eval/sample).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRNG = type { i64, i64 }
%struct.TrowbridgeReitz = type { float, float }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.PbrtMaterial = type {
  i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  float, float, float, float, float, i32,
  [4 x float], [4 x float], [4 x float], [4 x float], i32, [3 x ptr],
  i32, i32, i32, i32, i32
}
%struct.BSDFSample = type { <4 x float>, %struct.Vec3f, float, i32, float }

; PiecewiseLinear2D<0/2/3> table for RGL MeasuredBxDF
; Dim=2 (vndf/luminance) stays in contiguous [n_phi][n_theta][y][x] row-major layout (mcdf: [n_phi][n_theta][y])
;   for 4-byte L1-dense col_bs/row_bs binary search!
; Dim=3 (spectra) is transposed to [n_phi][y][x][n_wl][n_theta] so theta_i is innermost (4B stride!)
%struct.PL2D = type {
  i32, i32,          ; 0:xSize, 1:ySize
  float, float,      ; 2:patch_x, 3:patch_y
  float, float,      ; 4:inv_patch_x, 5:inv_patch_y
  float,             ; 6:eval_scale (1.0 unnormalized; (xSize-1)*(ySize-1) normalized)
  i32,               ; 7:slice_size = xSize * ySize
  i32, i32, i32,     ; 8:p0_size, 9:p1_size, 10:p2_size
  i32, i32, i32,     ; 11:p0_stride, 12:p1_stride, 13:p2_stride
  ptr, ptr, ptr,     ; 14:p0_vals, 15:p1_vals, 16:p2_vals
  ptr,               ; 17:data
  ptr,               ; 18:marginal_cdf
  ptr,               ; 19:conditional_cdf
  i32, float, float  ; 20:p2_uniform, 21:p2_v0, 22:p2_inv_dv (O(1) wavelength lookup)
}
%struct.PLSample = type { %struct.Vec2f, float }
%struct.ParamWeight = type { i32, float, float }
%struct.RglBsdfData = type {
  i32,               ; 0:isotropic
  i32, i32, i32,     ; 1:n_phi, 2:n_theta, 3:n_wl
  ptr, ptr, ptr,     ; 4:phi_i, 5:theta_i, 6:wavelengths
  %struct.PL2D,      ; 7:ndf (Dim=0)
  %struct.PL2D,      ; 8:sigma (Dim=0)
  %struct.PL2D,      ; 9:vndf (Dim=2, CDF, contiguous [phi][theta][y][x])
  %struct.PL2D,      ; 10:luminance (Dim=2, CDF, contiguous [phi][theta][y][x])
  %struct.PL2D,      ; 11:spectra (Dim=3, transposed [phi][y][x][wl][theta])
  i32, float, float, ; 12:phi_unif, 13:phi_v0, 14:phi_inv_dv
  i32, float, float  ; 15:th_unif, 16:th_v0, 17:th_inv_dv
}
%struct.TensorFieldInfo = type {
  i32, i32, i32,     ; 0:found, 1:ndim, 2:dtype
  i64,               ; 3:offset
  [5 x i64]          ; 4:shape
}

; Measured BRDF table (Dupuy & Jakob .bsdf RGL tensor or legacy SCATFUN summary)
%struct.MeasuredBSDF = type {
  i32, i32, i32, i32,  ; 0:valid (1=default, 2=SCATFUN, 3=RGL), 1:n_theta_h, 2:n_theta_d, 3:n_phi_d
  float, float,        ; 4:alpha_u, 5:alpha_v
  %struct.Vec3f,       ; 6:base_rgb
  ptr,                 ; 7:path_copy (heap NUL-terminated copy for dedup cache)
  ptr                  ; 8:rgl (%struct.RglBsdfData* when valid == 3)
}

; Exact pbrt-v4 100x64 Beam-Diffusion BSSRDFTable
%struct.BSSRDFTable = type {
  float, float,          ; 0:g, 1:eta
  i32, i32,              ; 2:n_rho (100), 3:n_radius (64)
  [100 x float],         ; 4:rho_samples
  [64 x float],          ; 5:radius_samples
  [6400 x float],        ; 6:profile (row-major: rho_idx * 64 + radius_idx)
  [100 x float],         ; 7:rho_eff
  [6400 x float]         ; 8:profile_cdf (row-major: rho_idx * 64 + radius_idx)
}

; Node for lock-free linked list of unlimited (g, eta) BSSRDFTables
%struct.BSSRDFTableNode = type { ptr, ptr } ; 0:next, 1:tbl

@g_bssrdf_head = internal global ptr null, align 8
@g_bssrdf_table_lock = internal global i32 0, align 4

; Chunked 2-level directory of MeasuredBSDF tables (1024 chunks x 64 = 65,536 entries)
@g_meas_chunks = internal global [1024 x ptr] zeroinitializer, align 8
@g_meas_cnt = internal global i32 0, align 4
@g_meas_lock = internal global i32 0, align 4

declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_str_len(ptr)
declare ptr @pbrt_read_entire_file(ptr, ptr)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_thread_yield()
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)
declare float @llvm.fabs.f32(float)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.sqrt.f32(float)
declare <4 x float> @llvm.sqrt.v4f32(<4 x float>)
declare float @llvm.floor.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare <4 x float> @llvm.maxnum.v4f32(<4 x float>, <4 x float>)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.fma.f32(float, float, float)
declare double @llvm.fma.f64(double, double, double)
declare float @llvm.fmuladd.f32(float, float, float)
declare double @llvm.fmuladd.f64(double, double, double)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @lml_expf(float) nounwind memory(none)
declare float @lml_logf(float) nounwind memory(none)
declare float @lml_atan2f(float, float) nounwind memory(none)
declare { float, float } @pbrt_fast_sincosf(float) nounwind memory(none)
declare float @pbrt_safe_acosf(float) nounwind memory(none)
declare i32 @pbrt_find_interval_f32(ptr captures(none), i32, float) nounwind memory(read)
declare float @pbrt_clampf(float, float, float) nounwind memory(none)
declare float @lml_safe_sqrtf(float) nounwind memory(none)
declare float @pbrt_fresnel_dielectric(float, float) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare float @pbrt_vec3_len(%struct.Vec3f)
declare %struct.Vec3f @pbrt_reflect(%struct.Vec3f, %struct.Vec3f)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f)
declare %struct.Frame @pbrt_shading_frame(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)
declare %struct.Vec3f @pbrt_frame_to_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f)
declare float @pbrt_cosine_hemisphere_pdf(float)
declare float @pbrt_tr_roughness_to_alpha(float)
declare float @pbrt_tr_d(%struct.TrowbridgeReitz, %struct.Vec3f)
declare float @pbrt_tr_lambda(%struct.TrowbridgeReitz, %struct.Vec3f)
declare float @pbrt_tr_g(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f)
declare float @pbrt_tr_d_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec2f)
declare <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f, <4 x float>)
declare ptr @pbrt_material_rgb_space(ptr, ptr, i32, i32) nounwind memory(argmem: read)
declare <4 x float> @pbrt_albedo_in_space(ptr, %struct.Vec3f, <4 x float>) nounwind memory(read)
declare <4 x float> @pbrt_unbounded_in_space(ptr, %struct.Vec3f, <4 x float>) nounwind memory(read)
declare <4 x float> @pbrt_rgb_poly4_eval(<4 x float>, <4 x float>)
declare %struct.Vec3f @pbrt_eval_texture_rgb_full(ptr, i32, %struct.Vec3f, %struct.Vec3f, i32, %struct.Vec2f, %struct.TextureDiffs, %struct.Vec3f)
declare float @pbrt_spec_avg(<4 x float>)
declare i32 @pbrt_spec_is_black(<4 x float>)
declare i32 @pbrt_bvh_intersect(ptr, %struct.Vec3f, %struct.Vec3f, float, ptr)
declare %struct.Ray @pbrt_spawn_ray_to_point(ptr, %struct.Vec3f)
declare float @pbrt_sampler_get_1d(ptr)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare float @lml_rng_uniform_f32(ptr)
declare i64 @lml_mix_bits(i64)

; ============================================================================
; Measured Subsurface Scattering Presets (exact pbrt-v4 media.cpp 47 entries)
; ============================================================================

%struct.MeasuredSSPreset = type { ptr, float, float, float, float, float, float }

@s_mss_0 = private unnamed_addr constant [6 x i8] c"Apple\00", align 1
@s_mss_1 = private unnamed_addr constant [9 x i8] c"Chicken1\00", align 1
@s_mss_2 = private unnamed_addr constant [9 x i8] c"Chicken2\00", align 1
@s_mss_3 = private unnamed_addr constant [6 x i8] c"Cream\00", align 1
@s_mss_4 = private unnamed_addr constant [8 x i8] c"Ketchup\00", align 1
@s_mss_5 = private unnamed_addr constant [7 x i8] c"Marble\00", align 1
@s_mss_6 = private unnamed_addr constant [7 x i8] c"Potato\00", align 1
@s_mss_7 = private unnamed_addr constant [9 x i8] c"Skimmilk\00", align 1
@s_mss_8 = private unnamed_addr constant [6 x i8] c"Skin1\00", align 1
@s_mss_9 = private unnamed_addr constant [6 x i8] c"Skin2\00", align 1
@s_mss_10 = private unnamed_addr constant [11 x i8] c"Spectralon\00", align 1
@s_mss_11 = private unnamed_addr constant [10 x i8] c"Wholemilk\00", align 1
@s_mss_12 = private unnamed_addr constant [12 x i8] c"Lowfat Milk\00", align 1
@s_mss_13 = private unnamed_addr constant [13 x i8] c"Reduced Milk\00", align 1
@s_mss_14 = private unnamed_addr constant [13 x i8] c"Regular Milk\00", align 1
@s_mss_15 = private unnamed_addr constant [9 x i8] c"Espresso\00", align 1
@s_mss_16 = private unnamed_addr constant [18 x i8] c"Mint Mocha Coffee\00", align 1
@s_mss_17 = private unnamed_addr constant [16 x i8] c"Lowfat Soy Milk\00", align 1
@s_mss_18 = private unnamed_addr constant [17 x i8] c"Regular Soy Milk\00", align 1
@s_mss_19 = private unnamed_addr constant [22 x i8] c"Lowfat Chocolate Milk\00", align 1
@s_mss_20 = private unnamed_addr constant [23 x i8] c"Regular Chocolate Milk\00", align 1
@s_mss_21 = private unnamed_addr constant [5 x i8] c"Coke\00", align 1
@s_mss_22 = private unnamed_addr constant [6 x i8] c"Pepsi\00", align 1
@s_mss_23 = private unnamed_addr constant [7 x i8] c"Sprite\00", align 1
@s_mss_24 = private unnamed_addr constant [9 x i8] c"Gatorade\00", align 1
@s_mss_25 = private unnamed_addr constant [11 x i8] c"Chardonnay\00", align 1
@s_mss_26 = private unnamed_addr constant [16 x i8] c"White Zinfandel\00", align 1
@s_mss_27 = private unnamed_addr constant [7 x i8] c"Merlot\00", align 1
@s_mss_28 = private unnamed_addr constant [15 x i8] c"Budweiser Beer\00", align 1
@s_mss_29 = private unnamed_addr constant [17 x i8] c"Coors Light Beer\00", align 1
@s_mss_30 = private unnamed_addr constant [7 x i8] c"Clorox\00", align 1
@s_mss_31 = private unnamed_addr constant [12 x i8] c"Apple Juice\00", align 1
@s_mss_32 = private unnamed_addr constant [16 x i8] c"Cranberry Juice\00", align 1
@s_mss_33 = private unnamed_addr constant [12 x i8] c"Grape Juice\00", align 1
@s_mss_34 = private unnamed_addr constant [22 x i8] c"Ruby Grapefruit Juice\00", align 1
@s_mss_35 = private unnamed_addr constant [23 x i8] c"White Grapefruit Juice\00", align 1
@s_mss_36 = private unnamed_addr constant [8 x i8] c"Shampoo\00", align 1
@s_mss_37 = private unnamed_addr constant [19 x i8] c"Strawberry Shampoo\00", align 1
@s_mss_38 = private unnamed_addr constant [25 x i8] c"Head & Shoulders Shampoo\00", align 1
@s_mss_39 = private unnamed_addr constant [17 x i8] c"Lemon Tea Powder\00", align 1
@s_mss_40 = private unnamed_addr constant [14 x i8] c"Orange Powder\00", align 1
@s_mss_41 = private unnamed_addr constant [21 x i8] c"Pink Lemonade Powder\00", align 1
@s_mss_42 = private unnamed_addr constant [18 x i8] c"Cappuccino Powder\00", align 1
@s_mss_43 = private unnamed_addr constant [12 x i8] c"Salt Powder\00", align 1
@s_mss_44 = private unnamed_addr constant [13 x i8] c"Sugar Powder\00", align 1
@s_mss_45 = private unnamed_addr constant [20 x i8] c"Suisse Mocha Powder\00", align 1
@s_mss_46 = private unnamed_addr constant [28 x i8] c"Pacific Ocean Surface Water\00", align 1

@g_mss_presets = private unnamed_addr constant [47 x %struct.MeasuredSSPreset] [
  %struct.MeasuredSSPreset { ptr @s_mss_0, float 0x3F689374C0000000, float 0x3F6BDA5120000000, float 0x3FA78D4FE0000000, float 0x400251EB80000000, float 0x40031EB860000000, float 0x3FFF851EC0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_1, float 0x3F8EB851E0000000, float 0x3FB3B645A0000000, float 0x3FC851EB80000000, float 0x3FC3333340000000, float 0x3FCAE147A0000000, float 0x3FD851EB80000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_2, float 0x3F926E9780000000, float 0x3FB6872B00000000, float 0x3FC99999A0000000, float 0x3FC851EB80000000, float 0x3FD0000000000000, float 0x3FD47AE140000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_3, float 0x3F2A36E2E0000000, float 0x3F66F00680000000, float 0x3F90B0F280000000, float 0x401D851EC0000000, float 0x4015E147A0000000, float 0x4009333340000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_4, float 0x3FAF3B6460000000, float 0x3FEF0A3D80000000, float 0x3FF7333340000000, float 0x3FC70A3D80000000, float 0x3FB1EB8520000000, float 0x3F9EB851E0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_5, float 0x3F613404E0000000, float 0x3F70CB2960000000, float 0x3F7D14E3C0000000, float 0x4001851EC0000000, float 0x4004F5C280000000, float 3.0 },
  %struct.MeasuredSSPreset { ptr @s_mss_6, float 0x3F63A92A40000000, float 0x3F826E9780000000, float 0x3FBEB851E0000000, float 0x3FE5C28F60000000, float 0x3FE6666660000000, float 0x3FE19999A0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_7, float 0x3F56F00680000000, float 0x3F647AE140000000, float 0x3F8D14E3C0000000, float 0x3FE6666660000000, float 0x3FF3851EC0000000, float 0x3FFE666660000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_8, float 0x3FA0624DE0000000, float 0x3FC5C28F60000000, float 0x3FDEB851E0000000, float 0x3FE7AE1480000000, float 0x3FEC28F5C0000000, float 0x3FF028F5C0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_9, float 0x3F8A9FBE80000000, float 0x3FB1EB8520000000, float 0x3FC28F5C20000000, float 0x3FF170A3E0000000, float 0x3FF970A3E0000000, float 0x3FFCA3D700000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_10, float 0.0, float 0.0, float 0.0, float 0x4027333340000000, float 0x4034666660000000, float 0x402DCCCCC0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_11, float 0x3F5205BC00000000, float 0x3F63A92A40000000, float 0x3F8CAC0840000000, float 0x4004666660000000, float 0x4009AE1480000000, float 0x400E28F5C0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_12, float 0x3F678D4FE0000000, float 0x3F778D4FE0000000, float 0x3F878D4FE0000000, float 0x3FEC8A3300000000, float 0x3FF837B4A0000000, float 0x4004418940000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_13, float 0x3F64EF7B40000000, float 0x3F74EF6080000000, float 0x3F8A2B5A20000000, float 0x4003E2EB20000000, float 0x400955CFA0000000, float 0x401215E9E0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_14, float 0x3F591F2060000000, float 0x3F72D77320000000, float 0x3F94695100000000, float 0x4012348800000000, float 0x4017514E40000000, float 0x401C8B43A0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_15, float 0x4013318FC0000000, float 0x401A4CE700000000, float 0x4021B2D780000000, float 0x3FE72934A0000000, float 0x3FEB0EE8E0000000, float 0x3FF0652BE0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_16, float 0x400E2D0E60000000, float 0x40174A8C20000000, float 0x401F47AE20000000, float 0x3FD439AC00000000, float 0x3FD8AA10E0000000, float 0x3FDECDC880000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_17, float 0x3F578D4FE0000000, float 0x3F7D70A3E0000000, float 0x3FA26655A0000000, float 0x3FD3919260000000, float 0x3FD5E8BC20000000, float 0x3FE3BB83C0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_18, float 0x3F5F673900000000, float 0x3F83A068C0000000, float 0x3FB0AEC8E0000000, float 0x3FE2F38C60000000, float 0x3FE7A31A40000000, float 0x3FF78240C0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_19, float 0x3F878D4FE0000000, float 0x3FA2D77320000000, float 0x3FC404EA40000000, float 0x3FE4C6A7E0000000, float 0x3FEADA6620000000, float 0x3FF1B0F280000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_20, float 0x3F849BE900000000, float 0x3FA6147AE0000000, float 0x3FC2666660000000, float 0x3FF7560420000000, float 0x400107FCC0000000, float 0x40079F2120000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_21, float 0x3FB9A2C660000000, float 0x3FC51FB400000000, float 0x3FCF972480000000, float 0x3F17583EE0000000, float 0x3F15F25AA0000000, float 0.0 },
  %struct.MeasuredSSPreset { ptr @s_mss_22, float 0x3FB775C8E0000000, float 0x3FC21F4B20000000, float 0x3FCA887A80000000, float 0x3F102C6A60000000, float 0x3F0650D7E0000000, float 0.0 },
  %struct.MeasuredSSPreset { ptr @s_mss_23, float 0x3F5EE67520000000, float 0x3F5DFEEE80000000, float 0x3F60678C00000000, float 0x3ED94B4EC0000000, float 0x3EDAE6DF60000000, float 0x3EDB797040000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_24, float 0x3F99639920000000, float 0x3F93C07EE0000000, float 0x3F822EA100000000, float 0x3F64218AA0000000, float 0x3F68A222E0000000, float 0x3F6E939EA0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_25, float 0x3F8614DF80000000, float 0x3F88476F20000000, float 0x3F9892AB60000000, float 0x3EF2DB01A0000000, float 0x3EECDA4520000000, float 0x3EE936CC80000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_26, float 0x3F88B93460000000, float 0x3F909289E0000000, float 0x3F9451B940000000, float 0x3EF259E380000000, float 0x3EF3FECBC0000000, float 0x3EEB02E5C0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_27, float 0x3FBDC725C0000000, float 0x3FD01F4B20000000, float 0x3FD2D67780000000, float 0x3EF627C5E0000000, float 0.0, float 0.0 },
  %struct.MeasuredSSPreset { ptr @s_mss_28, float 0x3F87891E20000000, float 0x3F998244E0000000, float 0x3FAD962060000000, float 0x3EF98A03A0000000, float 0x3EF93FA840000000, float 0x3EE6278120000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_29, float 0x3F793F6C20000000, float 0x3F8CA3A4C0000000, float 0x3FA1E94AC0000000, float 0x3F0AB2A2A0000000, float 0x3F068CB460000000, float 0.0 },
  %struct.MeasuredSSPreset { ptr @s_mss_30, float 0x3F6B7A4460000000, float 0x3F8E7FB260000000, float 0x3F9AED99C0000000, float 0x3F63B08140000000, float 0x3F69B36520000000, float 0x3F7058DDE0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_31, float 0x3F8A893320000000, float 0x3F984F8F80000000, float 0x3FAAB7DC80000000, float 0x3F21D76DE0000000, float 0x3F24C1AE00000000, float 0x3F2DC0DB20000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_32, float 0x3FA4311620000000, float 0x3FB81EFFA0000000, float 0x3FBFCF80E0000000, float 0x3F1B44AA00000000, float 0x3F1E877FA0000000, float 0x3F147BD1C0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_33, float 0x3FBAA25D80000000, float 0x3FCEAA8EC0000000, float 0x3FD2C49BA0000000, float 0x3F0C379920000000, float 0.0, float 0.0 },
  %struct.MeasuredSSPreset { ptr @s_mss_34, float 0x3FB5FB6140000000, float 0x3FC77121A0000000, float 0x3FD02AED20000000, float 0x3F86883780000000, float 0x3F8660E520000000, float 0x3F869A0AE0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_35, float 0x3F8C432CA0000000, float 0x3F93486F00000000, float 0x3FAD126640000000, float 0x3FCD379FA0000000, float 0x3FCEB7AA20000000, float 0x3FD4F56EA0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_36, float 0x3F8CE42180000000, float 0x3FA76512A0000000, float 0x3FAF995EE0000000, float 0x3F4783AA40000000, float 0x3F4B350FA0000000, float 0x3F4D8B2B40000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_37, float 0x3F8DACEEE0000000, float 0x3FADACEEE0000000, float 0x3FB36922E0000000, float 0x3F248A50A0000000, float 0x3F24E6ECE0000000, float 0x3EEFD5B360000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_38, float 0x3FB5A9B8C0000000, float 0x3FC414A4E0000000, float 0x3FCA113400000000, float 0x3F98605680000000, float 0x3F9D7ECBC0000000, float 0x3FA1908E60000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_39, float 0x40036E2EC0000000, float 0x40124D8440000000, float 0x401CD9CE00000000, float 0x3FA4983D80000000, float 0x3FA72CD7C0000000, float 0x3FAA274A00000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_40, float 0x3F57BD8BE0000000, float 0x3F6C304CC0000000, float 0x3F801A7A00000000, float 0x3F24783220000000, float 0x3F26E9FC60000000, float 0x3F27184A80000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_41, float 0x3F53165D40000000, float 0x3F6361DCA0000000, float 0x3F6A2C66A0000000, float 0x3F1FBA2FA0000000, float 0x3F21229220000000, float 0x3F206BB300000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_42, float 0x4041EC0840000000, float 0x4048C60420000000, float 0x404E8AC080000000, float 0x3FFD7F62C0000000, float 0x4004AE48E0000000, float 0x40015460A0000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_43, float 0x3FD22F8380000000, float 0x3FD4D844E0000000, float 0x3FD5DACEE0000000, float 0x3F9BFD2EA0000000, float 0x3FA09D6AE0000000, float 0x3FA05F8D20000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_44, float 0x3F89E1F3A0000000, float 0x3F9FCBD560000000, float 0x3FA9A9DA60000000, float 0x3F2D313E40000000, float 0x3F30B85F00000000, float 0x3F31C2A020000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_45, float 0x4031808320000000, float 0x403B010620000000, float 0x4041B76C80000000, float 0x4006621960000000, float 0x400C5C91E0000000, float 0x4011589380000000 },
  %struct.MeasuredSSPreset { ptr @s_mss_46, float 0x3FA04DFCE0000000, float 0x3FA009B300000000, float 0x3F9EDEDAE0000000, float 0x3F271F0080000000, float 0x3F3508A5C0000000, float 0x3F29B65F80000000 }
], align 8

define dso_local i32 @pbrt_measured_sss_preset(ptr %name, ptr %out_sa, ptr %out_ss) nounwind {
entry:
  %n_null = icmp eq ptr %name, null
  br i1 %n_null, label %ret0, label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %next ]
  %done = icmp sge i64 %i, 47
  br i1 %done, label %ret0, label %chk
chk:
  %ep = getelementptr [47 x %struct.MeasuredSSPreset], ptr @g_mss_presets, i64 0, i64 %i
  %pname = load ptr, ptr %ep, align 8
  %eq = call i32 @lml_str_eq(ptr %name, ptr %pname)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %found, label %next
found:
  %p1 = getelementptr %struct.MeasuredSSPreset, ptr %ep, i64 0, i32 1
  %p2 = getelementptr %struct.MeasuredSSPreset, ptr %ep, i64 0, i32 2
  %p3 = getelementptr %struct.MeasuredSSPreset, ptr %ep, i64 0, i32 3
  %p4 = getelementptr %struct.MeasuredSSPreset, ptr %ep, i64 0, i32 4
  %p5 = getelementptr %struct.MeasuredSSPreset, ptr %ep, i64 0, i32 5
  %p6 = getelementptr %struct.MeasuredSSPreset, ptr %ep, i64 0, i32 6
  %ar = load float, ptr %p1, align 4
  %ag = load float, ptr %p2, align 4
  %ab = load float, ptr %p3, align 4
  %sr = load float, ptr %p4, align 4
  %sg = load float, ptr %p5, align 4
  %sb = load float, ptr %p6, align 4
  %sa = call %struct.Vec3f @pbrt_vec3_make(float %ar, float %ag, float %ab)
  %ss = call %struct.Vec3f @pbrt_vec3_make(float %sr, float %sg, float %sb)
  store %struct.Vec3f %sa, ptr %out_sa, align 4
  store %struct.Vec3f %ss, ptr %out_ss, align 4
  ret i32 1
next:
  %i1 = add nuw nsw i64 %i, 1
  br label %loop
ret0:
  ret i32 0
}

; ============================================================================
; Christensen-Burley Normalized Diffusion Profile R(r) & Sampling
;   R(r) = A * (exp(-r/d) + exp(-r/(3*d))) / (8*pi*d*r)
;   s(A) = 1.85 - A + 7 * |A - 0.8|^3
; ============================================================================

define dso_local float @pbrt_burley_s(float %A) nounwind memory(none) {
entry:
  %d0 = fsub float %A, 0x3FE99999A0000000 ; A - 0.8
  %ad = call float @llvm.fabs.f32(float %d0)
  %ad2 = fmul float %ad, %ad
  %ad3 = fmul float %ad2, %ad
  %b0 = fsub float 0x3FFD9999A0000000, %A ; 1.85 - A
  %s = call float @llvm.fmuladd.f32(float 7.0, float %ad3, float %b0)
  ret float %s
}

define internal float @bss_clamp_nan(float %v, float %lo, float %hi) nounwind memory(none) alwaysinline {
entry:
  %ge = fcmp oge float %v, %lo
  %v1 = select i1 %ge, float %v, float %lo
  %le = fcmp ole float %v1, %hi
  %v2 = select i1 %le, float %v1, float %hi
  ret float %v2
}

define internal <4 x float> @bss_clamp_nan4(<4 x float> %v, <4 x float> %lo, <4 x float> %hi) nounwind memory(none) alwaysinline {
entry:
  %ge = fcmp oge <4 x float> %v, %lo
  %v1 = select <4 x i1> %ge, <4 x float> %v, <4 x float> %lo
  %le = fcmp ole <4 x float> %v1, %hi
  %v2 = select <4 x i1> %le, <4 x float> %v1, <4 x float> %hi
  ret <4 x float> %v2
}

define internal float @bss_safe_eta(float %eta) nounwind memory(none) alwaysinline {
entry:
  %gt0 = fcmp ogt float %eta, 0.0
  %fin = fcmp olt float %eta, 0x7FF0000000000000
  %ok = and i1 %gt0, %fin
  %r = select i1 %ok, float %eta, float 1.5
  ret float %r
}

define internal float @bss_safe_alpha(float %a) nounwind memory(none) alwaysinline {
entry:
  %gt0 = fcmp oge float %a, 0x3F50624DE0000000 ; 1e-3
  %le1 = fcmp ole float %a, 1.0
  %ok = and i1 %gt0, %le1
  %r = select i1 %ok, float %a, float 0.125
  ret float %r
}

define internal i32 @bss_mem_eq(ptr %a, ptr %b, i64 %n) nounwind memory(read) {
entry:
  br label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %next ]
  %done = icmp uge i64 %i, %n
  br i1 %done, label %ret1, label %cmp
cmp:
  %pa = getelementptr i8, ptr %a, i64 %i
  %pb = getelementptr i8, ptr %b, i64 %i
  %ca = load i8, ptr %pa, align 1
  %cb = load i8, ptr %pb, align 1
  %eq = icmp eq i8 %ca, %cb
  br i1 %eq, label %next, label %ret0
next:
  %i1 = add i64 %i, 1
  br label %loop
ret1:
  ret i32 1
ret0:
  ret i32 0
}

@s_tensor_magic = private unnamed_addr constant [12 x i8] c"tensor_file\00", align 1
@s_mf_theta_i = private unnamed_addr constant [7 x i8] c"theta_i", align 1
@s_mf_phi_i = private unnamed_addr constant [5 x i8] c"phi_i", align 1
@s_mf_ndf = private unnamed_addr constant [3 x i8] c"ndf", align 1
@s_mf_alpha = private unnamed_addr constant [5 x i8] c"alpha", align 1
@s_mf_sigma = private unnamed_addr constant [5 x i8] c"sigma", align 1
@s_mf_spectra = private unnamed_addr constant [7 x i8] c"spectra", align 1
@s_mf_luminance = private unnamed_addr constant [9 x i8] c"luminance", align 1
@s_mf_vndf = private unnamed_addr constant [4 x i8] c"vndf", align 1
@s_mf_wavelengths = private unnamed_addr constant [11 x i8] c"wavelengths", align 1
@s_mf_description = private unnamed_addr constant [11 x i8] c"description", align 1
@s_mf_jacobian = private unnamed_addr constant [8 x i8] c"jacobian", align 1

define dso_local float @pbrt_burley_eval_sr(float %A, float %d, float %r) nounwind memory(none) {
entry:
  %a_ok = fcmp oge float %A, 0.0
  %a_fin = fcmp olt float %A, 0x7FF0000000000000
  %r_fin = fcmp olt float %r, 0x7FF0000000000000
  %d_fin = fcmp olt float %d, 0x7FF0000000000000
  %ok0 = and i1 %a_ok, %a_fin
  %ok1 = and i1 %r_fin, %d_fin
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %eval, label %ret0
ret0:
  ret float 0.0
eval:
  %r_gt = fcmp ogt float %r, 0x3EB0C6F7A0000000
  %r_cl = select i1 %r_gt, float %r, float 0x3EB0C6F7A0000000
  %d_gt = fcmp ogt float %d, 0x3EB0C6F7A0000000
  %d_cl = select i1 %d_gt, float %d, float 0x3EB0C6F7A0000000
  %nr = fneg float %r_cl
  %d3 = fmul float 3.0, %d_cl
  %arg2 = fdiv float %nr, %d3
  %e3 = call float @lml_expf(float %arg2)
  %e32 = fmul float %e3, %e3
  %es = call float @llvm.fmuladd.f32(float %e32, float %e3, float %e3) ; exp(-r/d) + exp(-r/(3*d))
  %num = fmul float %A, %es
  %p8 = fmul float 0x403921FB60000000, %d_cl ; 8*pi*d
  %den = fmul float %p8, %r_cl
  %den_ok = fcmp ogt float %den, 0.0
  %res0 = fdiv float %num, %den
  %res = select i1 %den_ok, float %res0, float 0.0
  ret float %res
}

; Importance sample radial distance r from Burley profile (Newton inversion of CDF)
define dso_local float @pbrt_burley_sample_sr(float %d, float %u_in) nounwind memory(none) {
entry:
  %d_ok0 = fcmp ogt float %d, 0.0
  %d_ok1 = fcmp olt float %d, 0x7FF0000000000000
  %d_ok = and i1 %d_ok0, %d_ok1
  br i1 %d_ok, label %go, label %ret0
ret0:
  ret float 0.0
go:
  %u = call float @bss_clamp_nan(float %u_in, float 0x3EB0C6F7A0000000, float 0x3FEFFFFFE0000000)
  %omu = fsub float 1.0, %u
  %l = call float @lml_logf(float %omu)
  ; Asymptotic max(-2*log(1-u), -3*log(1-u) - 3*log(4/3)) converges in ~2 Newton steps across [0, 1)
  %r_lo = fmul float -2.0, %l
  %r_hi = call float @llvm.fmuladd.f32(float -3.0, float %l, float 0xBFEB9E1320000000)
  %r0 = call float @llvm.maxnum.f32(float %r_lo, float %r_hi)
  br label %newton
newton:
  %i = phi i32 [ 0, %go ], [ %i1, %newton ]
  %x = phi float [ %r0, %go ], [ %x_next, %newton ]
  %nx = fneg float %x
  %nx3 = fmul float %nx, 0x3FD5555560000000 ; -x/3
  %e3 = call float @lml_expf(float %nx3)
  %e32 = fmul float %e3, %e3
  %e1 = fmul float %e32, %e3 ; exp(-x) = exp(-x/3)^3
  ; CDF(x) - u = (1 - u) - 0.25*e1 - 0.75*e3
  %t3 = fmul float 0.75, %e3
  %s13 = call float @llvm.fmuladd.f32(float 0.25, float %e1, float %t3)
  %fx = fsub float %omu, %s13
  ; f'(x) = 0.25*(e1 + e3)
  %es = fadd float %e1, %e3
  %dfx = fmul float 0.25, %es
  %df_gt = fcmp ogt float %dfx, 0x3EB0C6F7A0000000
  %df_ok = select i1 %df_gt, float %dfx, float 0x3EB0C6F7A0000000
  %step = fdiv float %fx, %df_ok
  %x1 = fsub float %x, %step
  %x1_gt = fcmp ogt float %x1, 0.0
  %x_next = select i1 %x1_gt, float %x1, float 0.0
  %astep = call float @llvm.fabs.f32(float %step)
  %tol = fmul float 0x3EE4F8B580000000, %x_next ; 1e-5 * x_next
  %conv = fcmp ole float %astep, %tol
  %i1 = add i32 %i, 1
  %lt_lim = icmp slt i32 %i1, 5
  %not_conv = xor i1 %conv, true
  %more = and i1 %lt_lim, %not_conv
  br i1 %more, label %newton, label %done
done:
  %r = fmul float %x_next, %d
  ret float %r
}

; Fresnel moments (v4 util/scattering.cpp). Form powers first; a Horner
; rearrangement changes the cancellation in the eta >= 1 second moment.
define dso_local float @pbrt_fresnel_moment1(float %eta) nounwind memory(none) {
entry:
  %e2 = fmul float %eta, %eta
  %e3 = fmul float %e2, %eta
  %e4 = fmul float %e3, %eta
  %e5 = fmul float %e4, %eta
  %lt1 = fcmp olt float %eta, 1.0
  br i1 %lt1, label %lo, label %hi
lo:
  %lo1 = call float @llvm.fma.f32(float 0xBFFBD59B40000000, float %eta, float 0x3FDD6B11C0000000)
  %lo2 = call float @llvm.fma.f32(float 0x400B0370C0000000, float %e2, float %lo1)
  ; The unsuffixed 3.904945 promotes the sum, not the eta^4, eta^5 products.
  %pre = fpext float %lo2 to double
  %cube = fpext float %e3 to double
  %third = call double @llvm.fma.f64(double 0xC00F3D53CDDD6E05, double %cube, double %pre)
  %a = fmul float 0x4003F13160000000, %e4
  %b = fmul float 0x3FE5E6AFC0000000, %e5
  %aw = fpext float %a to double
  %bw = fpext float %b to double
  %fourth = fadd double %third, %aw
  %fifth = fsub double %fourth, %bw
  %result = fptrunc double %fifth to float
  ret float %result
hi:
  %hi1 = call float @llvm.fma.f32(float 0x40263A29C0000000, float %eta, float 0xC01277AA20000000)
  %hi2 = call float @llvm.fma.f32(float 0xC024EDE000000000, float %e2, float %hi1)
  %hi3 = call float @llvm.fma.f32(float 0x4014754CA0000000, float %e3, float %hi2)
  %hi4 = call float @llvm.fma.f32(float 0xBFF45A07C0000000, float %e4, float %hi3)
  %hi5 = call float @llvm.fma.f32(float 0x3FC0509C00000000, float %e5, float %hi4)
  ret float %hi5
}

define dso_local float @pbrt_fresnel_moment2(float %eta) nounwind memory(none) {
entry:
  %e2 = fmul float %eta, %eta
  %e3 = fmul float %e2, %eta
  %e4 = fmul float %e3, %eta
  %e5 = fmul float %e4, %eta
  %lt1 = fcmp olt float %eta, 1.0
  br i1 %lt1, label %lo, label %hi
lo:
  %lo1 = call float @llvm.fma.f32(float 0xBFEBF3B640000000, float %eta, float 0x3FD1AC4720000000)
  %lo2 = call float @llvm.fma.f32(float 0x3FF1EEAC80000000, float %e2, float %lo1)
  %lo3 = call float @llvm.fma.f32(float 0xBFE4D49520000000, float %e3, float %lo2)
  %lo4 = call float @llvm.fma.f32(float 0x3FB42E33E0000000, float %e4, float %lo3)
  %lo5 = call float @llvm.fma.f32(float 0x3FA8E21960000000, float %e5, float %lo4)
  ret float %lo5
hi:
  %r = fdiv float 1.0, %eta
  %r2 = fmul float %r, %r
  %r3 = fmul float %r2, %r
  %hi1 = call float @llvm.fma.f32(float 0x4046A78380000000, float %r3, float 0xC0811843A0000000)
  %hi2 = call float @llvm.fma.f32(float 0xC06B573340000000, float %r2, float %hi1)
  %hi3 = call float @llvm.fma.f32(float 0x407CAD7CE0000000, float %r, float %hi2)
  %hi4 = call float @llvm.fma.f32(float 0x407948E980000000, float %eta, float %hi3)
  %hi5 = call float @llvm.fma.f32(float 0xC067B09BA0000000, float %e2, float %hi4)
  %hi6 = call float @llvm.fma.f32(float 0x404B7762C0000000, float %e3, float %hi5)
  %hi7 = call float @llvm.fma.f32(float 0xC022031660000000, float %e4, float %hi6)
  %hi8 = call float @llvm.fma.f32(float 0x3FE47620E0000000, float %e5, float %hi7)
  ret float %hi8
}

; ============================================================================
; Exact pbrt-v4 Catmull-Rom Spline Interpolation, Integration, Inversion & 2D Sampling
; (v4/src/pbrt/util/math.cpp & v4/src/pbrt/util/sampling.cpp)
; ============================================================================

define dso_local i32 @pbrt_catmull_rom_weights(ptr readonly captures(none) %nodes, i32 %size, float %x, ptr writeonly captures(none) %out_offset, ptr writeonly captures(none) %out_weights) nounwind memory(argmem: readwrite) {
entry:
  %sz_ok = icmp sge i32 %size, 2
  %n_ok = icmp ne ptr %nodes, null
  %ok0 = and i1 %sz_ok, %n_ok
  br i1 %ok0, label %chk_bounds, label %ret0
ret0:
  ret i32 0
chk_bounds:
  %n_first = load float, ptr %nodes, align 4
  %last_i = sub nsw i32 %size, 1
  %last_64 = sext i32 %last_i to i64
  %last_p = getelementptr inbounds float, ptr %nodes, i64 %last_64
  %n_last = load float, ptr %last_p, align 4
  %ge_lo = fcmp oge float %x, %n_first
  %le_hi = fcmp ole float %x, %n_last
  %in_rng = and i1 %ge_lo, %le_hi
  br i1 %in_rng, label %compute, label %ret0
compute:
  %idx = call i32 @pbrt_find_interval_f32(ptr %nodes, i32 %size, float %x)
  %off = sub nsw i32 %idx, 1
  store i32 %off, ptr %out_offset, align 4
  %idx64 = sext i32 %idx to i64
  %idx1_64 = add nsw i64 %idx64, 1
  %px0 = getelementptr inbounds float, ptr %nodes, i64 %idx64
  %px1 = getelementptr inbounds float, ptr %nodes, i64 %idx1_64
  %x0 = load float, ptr %px0, align 4
  %x1 = load float, ptr %px1, align 4
  %dx = fsub float %x1, %x0
  %xmx0 = fsub float %x, %x0
  %t = fdiv float %xmx0, %dx
  %t2 = fmul float %t, %t
  %t3 = fmul float %t2, %t

  ; w1_0 = 2*t3 - 3*t2 + 1, w2_0 = -2*t3 + 3*t2
  %t3_2 = fmul float 2.0, %t3
  %t2_3 = fmul float 3.0, %t2
  %w1_a = fsub float %t3_2, %t2_3
  %w1_0 = fadd float %w1_a, 1.0
  %w2_0 = fsub float %t2_3, %t3_2

  ; w0_base = t3 - 2*t2 + t
  %t2_2 = fmul float 2.0, %t2
  %w0_a = fsub float %t3, %t2_2
  %w0_base = fadd float %w0_a, %t

  %gt0 = icmp sgt i32 %idx, 0
  br i1 %gt0, label %left_int, label %left_edge
left_int:
  %im1_64 = sub nsw i64 %idx64, 1
  %pxm1 = getelementptr inbounds float, ptr %nodes, i64 %im1_64
  %xm1 = load float, ptr %pxm1, align 4
  %x1mxm1 = fsub float %x1, %xm1
  %w0_num = fmul float %w0_base, %dx
  %w0_i = fdiv float %w0_num, %x1mxm1
  %nw0_i = fneg float %w0_i
  %w2_li = fadd float %w2_0, %w0_i
  br label %do_right
left_edge:
  %w1_le = fsub float %w1_0, %w0_base
  %w2_le = fadd float %w2_0, %w0_base
  br label %do_right
do_right:
  %w0_f = phi float [ %nw0_i, %left_int ], [ 0.0, %left_edge ]
  %w1_1 = phi float [ %w1_0, %left_int ], [ %w1_le, %left_edge ]
  %w2_1 = phi float [ %w2_li, %left_int ], [ %w2_le, %left_edge ]

  %w3_base = fsub float %t3, %t2
  %ip2 = add nsw i32 %idx, 2
  %lt_sz = icmp slt i32 %ip2, %size
  br i1 %lt_sz, label %right_int, label %right_edge
right_int:
  %ip2_64 = sext i32 %ip2 to i64
  %pxp2 = getelementptr inbounds float, ptr %nodes, i64 %ip2_64
  %xp2 = load float, ptr %pxp2, align 4
  %xp2mx0 = fsub float %xp2, %x0
  %w3_num = fmul float %w3_base, %dx
  %w3_i = fdiv float %w3_num, %xp2mx0
  %w1_ri = fsub float %w1_1, %w3_i
  br label %store_w
right_edge:
  %w1_re = fsub float %w1_1, %w3_base
  %w2_re = fadd float %w2_1, %w3_base
  br label %store_w
store_w:
  %w1_f = phi float [ %w1_ri, %right_int ], [ %w1_re, %right_edge ]
  %w2_f = phi float [ %w2_1, %right_int ], [ %w2_re, %right_edge ]
  %w3_f = phi float [ %w3_i, %right_int ], [ 0.0, %right_edge ]
  %pw0 = getelementptr inbounds float, ptr %out_weights, i64 0
  %pw1 = getelementptr inbounds float, ptr %out_weights, i64 1
  %pw2 = getelementptr inbounds float, ptr %out_weights, i64 2
  %pw3 = getelementptr inbounds float, ptr %out_weights, i64 3
  store float %w0_f, ptr %pw0, align 4
  store float %w1_f, ptr %pw1, align 4
  store float %w2_f, ptr %pw2, align 4
  store float %w3_f, ptr %pw3, align 4
  ret i32 1
}

define dso_local float @pbrt_integrate_catmull_rom(ptr captures(none) %nodes, ptr captures(none) %f, i32 %size, ptr captures(none) %cdf) nounwind memory(argmem: readwrite) {
entry:
  %sz_ok = icmp sge i32 %size, 2
  br i1 %sz_ok, label %go, label %ret0
ret0:
  ret float 0.0
go:
  store float 0.0, ptr %cdf, align 4
  %nm1 = sub nsw i32 %size, 1
  br label %loop
loop:
  %i = phi i32 [ 0, %go ], [ %i1, %next ]
  %sum = phi float [ 0.0, %go ], [ %sum_n, %next ]
  %done = icmp sge i32 %i, %nm1
  br i1 %done, label %finish, label %body
body:
  %i64 = sext i32 %i to i64
  %i1_64 = add nsw i64 %i64, 1
  %px0 = getelementptr inbounds float, ptr %nodes, i64 %i64
  %px1 = getelementptr inbounds float, ptr %nodes, i64 %i1_64
  %pf0 = getelementptr inbounds float, ptr %f, i64 %i64
  %pf1 = getelementptr inbounds float, ptr %f, i64 %i1_64
  %x0f = load float, ptr %px0, align 4
  %x1f = load float, ptr %px1, align 4
  %f0f = load float, ptr %pf0, align 4
  %f1f = load float, ptr %pf1, align 4
  %w = fsub float %x1f, %x0f
  %df = fsub float %f1f, %f0f

  %gt0 = icmp sgt i32 %i, 0
  br i1 %gt0, label %calc_d0, label %d0_edge
calc_d0:
  %im1_64 = sub nsw i64 %i64, 1
  %pxm1 = getelementptr inbounds float, ptr %nodes, i64 %im1_64
  %pfm1 = getelementptr inbounds float, ptr %f, i64 %im1_64
  %xm1f = load float, ptr %pxm1, align 4
  %fm1f = load float, ptr %pfm1, align 4
  %d0_num0 = fsub float %f1f, %fm1f
  %d0_num = fmul float %w, %d0_num0
  %d0_den = fsub float %x1f, %xm1f
  %d0_i = fdiv float %d0_num, %d0_den
  br label %chk_d1
d0_edge:
  br label %chk_d1
chk_d1:
  %d0 = phi float [ %d0_i, %calc_d0 ], [ %df, %d0_edge ]
  %ip2 = add nsw i32 %i, 2
  %lt_sz = icmp slt i32 %ip2, %size
  br i1 %lt_sz, label %calc_d1, label %d1_edge
calc_d1:
  %ip2_64 = sext i32 %ip2 to i64
  %pxp2 = getelementptr inbounds float, ptr %nodes, i64 %ip2_64
  %pfp2 = getelementptr inbounds float, ptr %f, i64 %ip2_64
  %xp2f = load float, ptr %pxp2, align 4
  %fp2f = load float, ptr %pfp2, align 4
  %d1_num0 = fsub float %fp2f, %f0f
  %d1_num = fmul float %w, %d1_num0
  %d1_den = fsub float %xp2f, %x0f
  %d1_i = fdiv float %d1_num, %d1_den
  br label %next
d1_edge:
  br label %next
next:
  %d1 = phi float [ %d1_i, %calc_d1 ], [ %df, %d1_edge ]
  %fs = fadd float %f0f, %f1f
  %favg = fmul float %fs, 0.5
  %dd = fsub float %d0, %d1
  %delta = fdiv float %dd, 12.0
  %seg_in = fadd float %favg, %delta ; (f0+f1)/2 + (d0-d1)/12
  %seg = fmul float %w, %seg_in
  %sum_n = fadd float %sum, %seg
  %pcdf = getelementptr inbounds float, ptr %cdf, i64 %i1_64
  store float %sum_n, ptr %pcdf, align 4
  %i1 = add nsw i32 %i, 1
  br label %loop
finish:
  ret float %sum
}

define dso_local float @pbrt_invert_catmull_rom(ptr readonly captures(none) %nodes, ptr readonly captures(none) %f, i32 %size, float %u) nounwind memory(argmem: read) {
entry:
  %sz_ok = icmp sge i32 %size, 2
  br i1 %sz_ok, label %chk_rng, label %ret_zero
ret_zero:
  ret float 0.0
chk_rng:
  %f_lo = load float, ptr %f, align 4
  %n_lo = load float, ptr %nodes, align 4
  %gt_lo = fcmp ogt float %u, %f_lo
  br i1 %gt_lo, label %chk_hi, label %ret_lo
ret_lo:
  ret float %n_lo
chk_hi:
  %nm1 = sub nsw i32 %size, 1
  %nm1_64 = sext i32 %nm1 to i64
  %pf_hi = getelementptr inbounds float, ptr %f, i64 %nm1_64
  %pn_hi = getelementptr inbounds float, ptr %nodes, i64 %nm1_64
  %f_hi = load float, ptr %pf_hi, align 4
  %n_hi = load float, ptr %pn_hi, align 4
  %lt_hi = fcmp olt float %u, %f_hi
  br i1 %lt_hi, label %solve, label %ret_hi
ret_hi:
  ret float %n_hi
solve:
  %i = call i32 @pbrt_find_interval_f32(ptr %f, i32 %size, float %u)
  %i64 = sext i32 %i to i64
  %i1_64 = add nsw i64 %i64, 1
  %px0 = getelementptr inbounds float, ptr %nodes, i64 %i64
  %px1 = getelementptr inbounds float, ptr %nodes, i64 %i1_64
  %pf0 = getelementptr inbounds float, ptr %f, i64 %i64
  %pf1 = getelementptr inbounds float, ptr %f, i64 %i1_64
  %x0 = load float, ptr %px0, align 4
  %x1 = load float, ptr %px1, align 4
  %f0 = load float, ptr %pf0, align 4
  %f1 = load float, ptr %pf1, align 4
  %w = fsub float %x1, %x0
  %df = fsub float %f1, %f0

  %gt0 = icmp sgt i32 %i, 0
  br i1 %gt0, label %inv_d0, label %inv_d0_e
inv_d0:
  %im1_64 = sub nsw i64 %i64, 1
  %pxm1 = getelementptr inbounds float, ptr %nodes, i64 %im1_64
  %pfm1 = getelementptr inbounds float, ptr %f, i64 %im1_64
  %xm1 = load float, ptr %pxm1, align 4
  %fm1 = load float, ptr %pfm1, align 4
  %d0_n0 = fsub float %f1, %fm1
  %d0_n = fmul float %w, %d0_n0
  %d0_d = fsub float %x1, %xm1
  %d0_i = fdiv float %d0_n, %d0_d
  br label %inv_chk_d1
inv_d0_e:
  br label %inv_chk_d1
inv_chk_d1:
  %d0 = phi float [ %d0_i, %inv_d0 ], [ %df, %inv_d0_e ]
  %ip2 = add nsw i32 %i, 2
  %lt_sz = icmp slt i32 %ip2, %size
  br i1 %lt_sz, label %inv_d1, label %inv_d1_e
inv_d1:
  %ip2_64 = sext i32 %ip2 to i64
  %pxp2 = getelementptr inbounds float, ptr %nodes, i64 %ip2_64
  %pfp2 = getelementptr inbounds float, ptr %f, i64 %ip2_64
  %xp2 = load float, ptr %pxp2, align 4
  %fp2 = load float, ptr %pfp2, align 4
  %d1_n0 = fsub float %fp2, %f0
  %d1_n = fmul float %w, %d1_n0
  %d1_d = fsub float %xp2, %x0
  %d1_i = fdiv float %d1_n, %d1_d
  br label %inv_nb
inv_d1_e:
  br label %inv_nb
inv_nb:
  %d1 = phi float [ %d1_i, %inv_d1 ], [ %df, %inv_d1_e ]
  %fx0 = fsub float %f0, %u
  %fx1 = fsub float %f1, %u
  %afx0 = call float @llvm.fabs.f32(float %fx0)
  %c_e0 = fcmp olt float %afx0, 0x3EB0C6F7A0000000 ; 1e-6
  br i1 %c_e0, label %ret_x0, label %chk_e1
ret_x0:
  ret float %x0
chk_e1:
  %afx1 = call float @llvm.fabs.f32(float %fx1)
  %c_e1 = fcmp olt float %afx1, 0x3EB0C6F7A0000000 ; 1e-6
  br i1 %c_e1, label %ret_x1, label %nb_init
ret_x1:
  ret float %x1
nb_init:
  %start_neg = fcmp olt float %fx0, 0.0
  %nfx0 = fneg float %fx0
  %dfx = fsub float %fx1, %fx0
  %t_init = fdiv float %nfx0, %dfx
  br label %nb_loop
nb_loop:
  %iter = phi i32 [ 0, %nb_init ], [ %iter1, %nb_step ]
  %a = phi float [ 0.0, %nb_init ], [ %a_n, %nb_step ]
  %b = phi float [ 1.0, %nb_init ], [ %b_n, %nb_step ]
  %tm_in = phi float [ %t_init, %nb_init ], [ %tm_next, %nb_step ]

  %in_l = fcmp olt float %a, %tm_in
  %in_r = fcmp olt float %tm_in, %b
  %in_br = and i1 %in_l, %in_r
  %ab_s = fadd float %a, %b
  %ab_h = fmul float 0.5, %ab_s
  %t = select i1 %in_br, float %tm_in, float %ab_h

  %t2 = fmul float %t, %t
  %t3 = fmul float %t2, %t
  ; Fhat = (2*t3 - 3*t2 + 1)*f0 + (-2*t3 + 3*t2)*f1 + (t3 - 2*t2 + t)*d0 + (t3 - t2)*d1
  %t3_2 = fmul float 2.0, %t3
  %t2_3 = fmul float 3.0, %t2
  %h10 = fsub float %t2_3, %t3_2
  %h00 = fsub float 1.0, %h10
  %t2_2 = fmul float 2.0, %t2
  %h01a = fsub float %t3, %t2_2
  %h01 = fadd float %h01a, %t
  %h11 = fsub float %t3, %t2
  %fv0 = fmul float %h00, %f0
  %fv1 = call float @llvm.fmuladd.f32(float %h10, float %f1, float %fv0)
  %fv2 = call float @llvm.fmuladd.f32(float %h01, float %d0, float %fv1)
  %Fhat = call float @llvm.fmuladd.f32(float %h11, float %d1, float %fv2)
  %val = fsub float %Fhat, %u

  ; fhat = (6*t2 - 6*t)*(f0 - f1) + (3*t2 - 4*t + 1)*d0 + (3*t2 - 2*t)*d1
  %t2_6 = fmul float 6.0, %t2
  %t_6 = fmul float 6.0, %t
  %dh0 = fsub float %t2_6, %t_6
  %f0mf1 = fsub float %f0, %f1
  %t_4 = fmul float 4.0, %t
  %dh01a = fsub float %t2_3, %t_4
  %dh01 = fadd float %dh01a, 1.0
  %t_2 = fmul float 2.0, %t
  %dh11 = fsub float %t2_3, %t_2
  %dv0 = fmul float %dh0, %f0mf1
  %dv1 = call float @llvm.fmuladd.f32(float %dh01, float %d0, float %dv0)
  %fhat = call float @llvm.fmuladd.f32(float %dh11, float %d1, float %dv1)

  %val_neg = fcmp olt float %val, 0.0
  %same_s = icmp eq i1 %start_neg, %val_neg
  %a_n = select i1 %same_s, float %t, float %a
  %b_n = select i1 %same_s, float %b, float %t

  %bw = fsub float %b_n, %a_n
  %aval = call float @llvm.fabs.f32(float %val)
  %conv_x = fcmp olt float %bw, 0x3EB0C6F7A0000000 ; 1e-6
  %conv_f = fcmp olt float %aval, 0x3EB0C6F7A0000000 ; 1e-6
  %iter1 = add nsw i32 %iter, 1
  %hit_lim = icmp sge i32 %iter1, 64
  %done0 = or i1 %conv_x, %conv_f
  %done = or i1 %done0, %hit_lim
  br i1 %done, label %nb_done, label %nb_step
nb_step:
  %step = fdiv float %val, %fhat
  %tm_next = fsub float %t, %step
  br label %nb_loop
nb_done:
  %res = call float @llvm.fmuladd.f32(float %t, float %w, float %x0)
  ret float %res
}

; Helper: interpolate 2D row-major array[off + k, idx] with 4 Catmull-Rom weights (skipping w[k]==0 for bounds safety)
define internal float @cr2d_interp(ptr readonly captures(none) %arr, i32 %n2, i32 %off, ptr readonly captures(none) %w, i32 %idx) nounwind memory(argmem: read) alwaysinline {
entry:
  %n2_64 = sext i32 %n2 to i64
  %idx64 = sext i32 %idx to i64
  %pw0 = getelementptr inbounds float, ptr %w, i64 0
  %pw1 = getelementptr inbounds float, ptr %w, i64 1
  %pw2 = getelementptr inbounds float, ptr %w, i64 2
  %pw3 = getelementptr inbounds float, ptr %w, i64 3
  %w0 = load float, ptr %pw0, align 4
  %w1 = load float, ptr %pw1, align 4
  %w2 = load float, ptr %pw2, align 4
  %w3 = load float, ptr %pw3, align 4
  %nz0 = fcmp one float %w0, 0.0
  br i1 %nz0, label %ld0, label %k1
ld0:
  %r0 = sext i32 %off to i64
  %o0 = mul nsw i64 %r0, %n2_64
  %p0_i = add nsw i64 %o0, %idx64
  %p0 = getelementptr inbounds float, ptr %arr, i64 %p0_i
  %v0 = load float, ptr %p0, align 4
  %a0 = fmul float %v0, %w0
  br label %k1
k1:
  %acc0 = phi float [ 0.0, %entry ], [ %a0, %ld0 ]
  %nz1 = fcmp one float %w1, 0.0
  br i1 %nz1, label %ld1, label %k2
ld1:
  %off1 = add nsw i32 %off, 1
  %r1 = sext i32 %off1 to i64
  %o1 = mul nsw i64 %r1, %n2_64
  %p1_i = add nsw i64 %o1, %idx64
  %p1 = getelementptr inbounds float, ptr %arr, i64 %p1_i
  %v1 = load float, ptr %p1, align 4
  %a1 = call float @llvm.fmuladd.f32(float %v1, float %w1, float %acc0)
  br label %k2
k2:
  %acc1 = phi float [ %acc0, %k1 ], [ %a1, %ld1 ]
  %nz2 = fcmp one float %w2, 0.0
  br i1 %nz2, label %ld2, label %k3
ld2:
  %off2 = add nsw i32 %off, 2
  %r2 = sext i32 %off2 to i64
  %o2 = mul nsw i64 %r2, %n2_64
  %p2_i = add nsw i64 %o2, %idx64
  %p2 = getelementptr inbounds float, ptr %arr, i64 %p2_i
  %v2 = load float, ptr %p2, align 4
  %a2 = call float @llvm.fmuladd.f32(float %v2, float %w2, float %acc1)
  br label %k3
k3:
  %acc2 = phi float [ %acc1, %k2 ], [ %a2, %ld2 ]
  %nz3 = fcmp one float %w3, 0.0
  br i1 %nz3, label %ld3, label %done
ld3:
  %off3 = add nsw i32 %off, 3
  %r3 = sext i32 %off3 to i64
  %o3 = mul nsw i64 %r3, %n2_64
  %p3_i = add nsw i64 %o3, %idx64
  %p3 = getelementptr inbounds float, ptr %arr, i64 %p3_i
  %v3 = load float, ptr %p3, align 4
  %a3 = call float @llvm.fmuladd.f32(float %v3, float %w3, float %acc2)
  br label %done
done:
  %acc3 = phi float [ %acc2, %k3 ], [ %a3, %ld3 ]
  ret float %acc3
}

define dso_local float @pbrt_sample_catmull_rom_2d(ptr readonly captures(none) %nodes1, i32 %n1, ptr readonly captures(none) %nodes2, i32 %n2, ptr readonly captures(none) %values, ptr readonly captures(none) %cdf, float %alpha, float %u_in, ptr captures(none) %out_fval, ptr captures(none) %out_pdf) nounwind memory(argmem: readwrite) {
entry:
  %off_a = alloca i32, align 4
  %w_a = alloca [4 x float], align 16
  %ok_w = call i32 @pbrt_catmull_rom_weights(ptr %nodes1, i32 %n1, float %alpha, ptr %off_a, ptr %w_a)
  %w_good = icmp ne i32 %ok_w, 0
  %n2_ok = icmp sge i32 %n2, 2
  %ok0 = and i1 %w_good, %n2_ok
  br i1 %ok0, label %got_w, label %ret_fail
ret_fail:
  %hf0 = icmp ne ptr %out_fval, null
  br i1 %hf0, label %rf_stf, label %rf_chkp
rf_stf:
  store float 0.0, ptr %out_fval, align 4
  br label %rf_chkp
rf_chkp:
  %hp0 = icmp ne ptr %out_pdf, null
  br i1 %hp0, label %rf_stp, label %rf_ret
rf_stp:
  store float 0.0, ptr %out_pdf, align 4
  br label %rf_ret
rf_ret:
  ret float 0.0

got_w:
  %off = load i32, ptr %off_a, align 4
  %n2m1 = sub nsw i32 %n2, 1
  %maximum = call float @cr2d_interp(ptr %cdf, i32 %n2, i32 %off, ptr %w_a, i32 %n2m1)
  %max_pos = fcmp ogt float %maximum, 0.0
  br i1 %max_pos, label %search_init, label %ret_fail

search_init:
  %u_sc = fmul float %u_in, %maximum
  %n2m2 = sub nsw i32 %n2, 2
  br label %bs_loop
bs_loop:
  %bs_sz = phi i32 [ %n2m2, %search_init ], [ %bs_sz_n, %bs_step ]
  %bs_first = phi i32 [ 1, %search_init ], [ %bs_first_n, %bs_step ]
  %bs_more = icmp sgt i32 %bs_sz, 0
  br i1 %bs_more, label %bs_step, label %bs_done
bs_step:
  %bs_half = lshr i32 %bs_sz, 1
  %bs_mid = add nsw i32 %bs_first, %bs_half
  %cdf_mid = call float @cr2d_interp(ptr %cdf, i32 %n2, i32 %off, ptr %w_a, i32 %bs_mid)
  %le = fcmp ole float %cdf_mid, %u_sc
  %mid1 = add nsw i32 %bs_mid, 1
  %rem0 = sub nsw i32 %bs_sz, %bs_half
  %rem1 = sub nsw i32 %rem0, 1
  %bs_first_n = select i1 %le, i32 %mid1, i32 %bs_first
  %bs_sz_n = select i1 %le, i32 %rem1, i32 %bs_half
  br label %bs_loop
bs_done:
  %fm1 = sub nsw i32 %bs_first, 1
  %lt0 = icmp slt i32 %fm1, 0
  %c0 = select i1 %lt0, i32 0, i32 %fm1
  %gt_m = icmp sgt i32 %c0, %n2m2
  %idx = select i1 %gt_m, i32 %n2m2, i32 %c0

  %idx1 = add nsw i32 %idx, 1
  %f0 = call float @cr2d_interp(ptr %values, i32 %n2, i32 %off, ptr %w_a, i32 %idx)
  %f1 = call float @cr2d_interp(ptr %values, i32 %n2, i32 %off, ptr %w_a, i32 %idx1)
  %idx64 = sext i32 %idx to i64
  %idx1_64 = add nsw i64 %idx64, 1
  %px0 = getelementptr inbounds float, ptr %nodes2, i64 %idx64
  %px1 = getelementptr inbounds float, ptr %nodes2, i64 %idx1_64
  %x0 = load float, ptr %px0, align 4
  %x1 = load float, ptr %px1, align 4
  %width = fsub float %x1, %x0
  %df = fsub float %f1, %f0

  %cdf_i = call float @cr2d_interp(ptr %cdf, i32 %n2, i32 %off, ptr %w_a, i32 %idx)
  %u_num = fsub float %u_sc, %cdf_i
  %u_seg = fdiv float %u_num, %width

  %gt0 = icmp sgt i32 %idx, 0
  br i1 %gt0, label %s2d_d0, label %s2d_d0_e
s2d_d0:
  %im1 = sub nsw i32 %idx, 1
  %fm1_v = call float @cr2d_interp(ptr %values, i32 %n2, i32 %off, ptr %w_a, i32 %im1)
  %im1_64 = sext i32 %im1 to i64
  %pxm1 = getelementptr inbounds float, ptr %nodes2, i64 %im1_64
  %xm1 = load float, ptr %pxm1, align 4
  %d0_n0 = fsub float %f1, %fm1_v
  %d0_n = fmul float %width, %d0_n0
  %d0_d = fsub float %x1, %xm1
  %d0_i = fdiv float %d0_n, %d0_d
  br label %s2d_chk_d1
s2d_d0_e:
  br label %s2d_chk_d1
s2d_chk_d1:
  %d0 = phi float [ %d0_i, %s2d_d0 ], [ %df, %s2d_d0_e ]
  %ip2 = add nsw i32 %idx, 2
  %lt_n2 = icmp slt i32 %ip2, %n2
  br i1 %lt_n2, label %s2d_d1, label %s2d_d1_e
s2d_d1:
  %fp2_v = call float @cr2d_interp(ptr %values, i32 %n2, i32 %off, ptr %w_a, i32 %ip2)
  %ip2_64 = sext i32 %ip2 to i64
  %pxp2 = getelementptr inbounds float, ptr %nodes2, i64 %ip2_64
  %xp2 = load float, ptr %pxp2, align 4
  %d1_n0 = fsub float %fp2_v, %f0
  %d1_n = fmul float %width, %d1_n0
  %d1_d = fsub float %xp2, %x0
  %d1_i = fdiv float %d1_n, %d1_d
  br label %s2d_nb
s2d_d1_e:
  br label %s2d_nb
s2d_nb:
  %d1 = phi float [ %d1_i, %s2d_d1 ], [ %df, %s2d_d1_e ]
  ; Fhat(t) = (((c4*t + c3)*t + c2)*t + c1)*t
  ; fhat(t) = ((p3*t + p2)*t + p1)*t + p0
  %d0_2 = fmul float -2.0, %d0
  %m2d0_md1 = fsub float %d0_2, %d1
  %d0_p_d1 = fadd float %d0, %d1
  %c2 = fmul float 0.5, %d0
  %c3 = call float @llvm.fmuladd.f32(float 0x3FD5555560000000, float %m2d0_md1, float %df) ; (1/3)*(-2*d0-d1) + (f1-f0)
  %c4_a = fmul float 0.25, %d0_p_d1
  %c4 = call float @llvm.fmuladd.f32(float -0.5, float %df, float %c4_a) ; 0.25*(d0+d1) + 0.5*(f0-f1)
  %p2 = call float @llvm.fmuladd.f32(float 3.0, float %df, float %m2d0_md1) ; -2*d0 - d1 + 3*(f1-f0)
  %p3 = call float @llvm.fmuladd.f32(float -2.0, float %df, float %d0_p_d1) ; d0 + d1 + 2*(f0-f1)

  %fx0 = fneg float %u_seg
  %F1_a = fadd float %f0, %c2
  %F1_b = fadd float %F1_a, %c3
  %F1 = fadd float %F1_b, %c4
  %fx1 = fsub float %F1, %u_seg

  %e0_ok = fcmp oge float %fx0, 0xBEB0C6F7A0000000 ; fx0 >= -1e-6 (u_seg <= 1e-6)
  br i1 %e0_ok, label %ret_t0, label %chk_t1
ret_t0:
  br label %emit
chk_t1:
  %e1_ok = fcmp ole float %fx1, 0x3EB0C6F7A0000000 ; fx1 <= 1e-6
  br i1 %e1_ok, label %ret_t1, label %s2d_nb_init
ret_t1:
  br label %emit
s2d_nb_init:
  %start_neg = fcmp olt float %fx0, 0.0
  %dfx = fsub float %fx1, %fx0
  %t_init = fdiv float %u_seg, %dfx
  br label %s2d_nb_loop
s2d_nb_loop:
  %iter = phi i32 [ 0, %s2d_nb_init ], [ %iter1, %s2d_nb_step ]
  %a = phi float [ 0.0, %s2d_nb_init ], [ %a_n, %s2d_nb_step ]
  %b = phi float [ 1.0, %s2d_nb_init ], [ %b_n, %s2d_nb_step ]
  %tm_in = phi float [ %t_init, %s2d_nb_init ], [ %tm_next, %s2d_nb_step ]

  %in_l = fcmp olt float %a, %tm_in
  %in_r = fcmp olt float %tm_in, %b
  %in_br = and i1 %in_l, %in_r
  %ab_s = fadd float %a, %b
  %ab_h = fmul float 0.5, %ab_s
  %t = select i1 %in_br, float %tm_in, float %ab_h

  %F_3 = call float @llvm.fmuladd.f32(float %c4, float %t, float %c3)
  %F_2 = call float @llvm.fmuladd.f32(float %F_3, float %t, float %c2)
  %F_1 = call float @llvm.fmuladd.f32(float %F_2, float %t, float %f0)
  %Fhat = fmul float %F_1, %t
  %val = fsub float %Fhat, %u_seg

  %f_2 = call float @llvm.fmuladd.f32(float %p3, float %t, float %p2)
  %f_1 = call float @llvm.fmuladd.f32(float %f_2, float %t, float %d0)
  %fhat_l = call float @llvm.fmuladd.f32(float %f_1, float %t, float %f0)

  %val_neg = fcmp olt float %val, 0.0
  %same_s = icmp eq i1 %start_neg, %val_neg
  %a_n = select i1 %same_s, float %t, float %a
  %b_n = select i1 %same_s, float %b, float %t

  %bw = fsub float %b_n, %a_n
  %aval = call float @llvm.fabs.f32(float %val)
  %conv_x = fcmp olt float %bw, 0x3EB0C6F7A0000000 ; 1e-6
  %conv_f = fcmp olt float %aval, 0x3EB0C6F7A0000000 ; 1e-6
  %iter1 = add nsw i32 %iter, 1
  %hit_lim = icmp sge i32 %iter1, 64
  %done0 = or i1 %conv_x, %conv_f
  %done = or i1 %done0, %hit_lim
  br i1 %done, label %emit, label %s2d_nb_step
s2d_nb_step:
  %step = fdiv float %val, %fhat_l
  %tm_next = fsub float %t, %step
  br label %s2d_nb_loop

emit:
  %t_fin = phi float [ 0.0, %ret_t0 ], [ 1.0, %ret_t1 ], [ %t, %s2d_nb_loop ]
  %fhat_fin = phi float [ %f0, %ret_t0 ], [ %f1, %ret_t1 ], [ %fhat_l, %s2d_nb_loop ]
  %hf = icmp ne ptr %out_fval, null
  br i1 %hf, label %st_fv, label %chk_hp
st_fv:
  store float %fhat_fin, ptr %out_fval, align 4
  br label %chk_hp
chk_hp:
  %hp = icmp ne ptr %out_pdf, null
  br i1 %hp, label %st_pv, label %ret_x
st_pv:
  %pdf_v = fdiv float %fhat_fin, %maximum
  store float %pdf_v, ptr %out_pdf, align 4
  br label %ret_x
ret_x:
  %res = call float @llvm.fmuladd.f32(float %width, float %t_fin, float %x0)
  ret float %res
}

; ============================================================================
; Exact pbrt-v4 BeamDiffusionMS, BeamDiffusionSS & ComputeBeamDiffusionBSSRDF
; (v4/src/pbrt/bssrdf.cpp:26-128, binary32 quadrature and FastExp)
; ============================================================================

declare float @pbrt_fast_exp(float) nounwind memory(none)
declare float @pbrt_hg_p(float, float) nounwind memory(none)

define internal float @bss_beam_diffusion_ms_fast(float %sigma_s, float %sigma_a, float %g, float %f1, float %f2, float %cPhi, float %cE, float %r, ptr captures(none) %exp_samps) nounwind memory(argmem: read) {
entry:
  %omg = fsub float 1.0, %g
  %sp_s = fmul float %sigma_s, %omg
  %sp_t = fadd float %sigma_a, %sp_s
  %spt_ok = fcmp ogt float %sp_t, 0.0
  br i1 %spt_ok, label %prep, label %ret0
ret0:
  ret float 0.0
prep:
  %rhop = fdiv float %sp_s, %sp_t
  %rhop2 = fmul float %rhop, %rhop
  %rhop_ok = fcmp ogt float %rhop2, 0.0
  br i1 %rhop_ok, label %go, label %ret0
go:
  %dg_num_mul = fmul float 2.0, %sigma_a
  %dg_num = fadd float %dg_num_mul, %sp_s
  %spt3 = fmul float 3.0, %sp_t
  %dg_den = fmul float %spt3, %sp_t
  %dg = fdiv float %dg_num, %dg_den
  %st_arg0 = fdiv float %sigma_a, %dg
  %st_arg = call float @llvm.maxnum.f32(float %st_arg0, float 0.0)
  %sig_tr = call float @llvm.sqrt.f32(float %st_arg)

  %ze_n0_mul = fmul float 3.0, %f2
  %ze_n0 = fadd float %ze_n0_mul, 1.0
  %ze_n = fmul float -2.0, %dg
  %ze_n1 = fmul float %ze_n, %ze_n0
  %ze_d_mul = fmul float -2.0, %f1
  %ze_d = fadd float %ze_d_mul, 1.0
  %ze = fdiv float %ze_n1, %ze_d
  %ze2 = fmul float 2.0, %ze
  %r2 = fmul float %r, %r
  %inv_4pi_dg = fdiv float 0x3FB45F3060000000, %dg
  %neg_sig_tr = fneg float %sig_tr
  %neg_2spt = fmul float -2.0, %sp_t
  br label %loop
loop:
  %k = phi i32 [ 0, %go ], [ %k1, %loop ]
  %ed = phi float [ 0.0, %go ], [ %ed_n, %loop ]
  %k64 = sext i32 %k to i64
  %pe = getelementptr inbounds float, ptr %exp_samps, i64 %k64
  %es = load float, ptr %pe, align 4
  %zr = fdiv float %es, %sp_t
  %nzr = fneg float %zr
  %zv = fadd float %nzr, %ze2
  %dr2_mul = fmul float %zr, %zr
  %dr2 = fadd float %dr2_mul, %r2
  %dv2_mul = fmul float %zv, %zv
  %dv2 = fadd float %dv2_mul, %r2
  %dr = call float @llvm.sqrt.f32(float %dr2)
  %dv = call float @llvm.sqrt.f32(float %dv2)

  %ar = fmul float %neg_sig_tr, %dr
  %av = fmul float %neg_sig_tr, %dv
  %er = call float @pbrt_fast_exp(float %ar)
  %ev = call float @pbrt_fast_exp(float %av)

  %er_dr = fdiv float %er, %dr
  %ev_dv = fdiv float %ev, %dv
  %phi_diff = fsub float %er_dr, %ev_dv
  %phiD = fmul float %inv_4pi_dg, %phi_diff

  %tr_r1_mul = fmul float %sig_tr, %dr
  %tr_r1 = fadd float %tr_r1_mul, 1.0
  %tr_v1_mul = fmul float %sig_tr, %dv
  %tr_v1 = fadd float %tr_v1_mul, 1.0
  %dr_sq = fmul float %dr, %dr
  %dr3 = fmul float %dr_sq, %dr
  %dv_sq = fmul float %dv, %dv
  %dv3 = fmul float %dv_sq, %dv
  %er_n0 = fmul float %zr, %tr_r1
  %er_n = fmul float %er_n0, %er
  %er_term = fdiv float %er_n, %dr3
  %ev_n0 = fmul float %zv, %tr_v1
  %ev_n = fmul float %ev_n0, %ev
  %ev_term = fdiv float %ev_n, %dv3
  %edn_diff = fsub float %er_term, %ev_term
  %EDn = fmul float 0x3FB45F3060000000, %edn_diff

  %E0 = fmul float %phiD, %cPhi
  %E_mul = fmul float %EDn, %cE
  %E = fadd float %E_mul, %E0

  %dr_p_zr = fadd float %dr, %zr
  %ak = fmul float %neg_2spt, %dr_p_zr
  %ek = call float @pbrt_fast_exp(float %ak)
  %kappa = fsub float 1.0, %ek
  %kr = fmul float %kappa, %rhop
  %contrib0 = fmul float %kr, %rhop
  %ed_n_mul = fmul float %contrib0, %E
  %ed_n = fadd float %ed_n_mul, %ed

  %k1 = add nuw nsw i32 %k, 1
  %more = icmp slt i32 %k1, 100
  br i1 %more, label %loop, label %done
done:
  %res = fdiv float %ed_n, 100.0
  ret float %res
}

define internal float @bss_beam_diffusion_ss_fast(float %sigma_s, float %sigma_a, float %g, float %eta, float %r, ptr captures(none) %exp_samps) nounwind memory(argmem: read) {
entry:
  %st = fadd float %sigma_a, %sigma_s
  %st_ok = fcmp ogt float %st, 0.0
  br i1 %st_ok, label %prep, label %ret0
ret0:
  ret float 0.0
prep:
  %rho = fdiv float %sigma_s, %st
  %rho_ok = fcmp ogt float %rho, 0.0
  br i1 %rho_ok, label %go, label %ret0
go:
  %e2 = fmul float %eta, %eta
  %e2m10 = fsub float %e2, 1.0
  %e2m1 = call float @llvm.maxnum.f32(float %e2m10, float 0.0)
  %se2m1 = call float @llvm.sqrt.f32(float %e2m1)
  %tcrit = fmul float %r, %se2m1
  %r2 = fmul float %r, %r
  %neg_st = fneg float %st
  br label %loop
loop:
  %k = phi i32 [ 0, %go ], [ %k1, %loop ]
  %ess = phi float [ 0.0, %go ], [ %ess_n, %loop ]
  %k64 = sext i32 %k to i64
  %pe = getelementptr inbounds float, ptr %exp_samps, i64 %k64
  %es = load float, ptr %pe, align 4
  %step = fdiv float %es, %st
  %ti = fadd float %tcrit, %step
  %d2_mul = fmul float %ti, %ti
  %d2 = fadd float %d2_mul, %r2
  %d = call float @llvm.sqrt.f32(float %d2)
  %cos_o = fdiv float %ti, %d
  %ncos_o = fneg float %cos_o
  %dp_tc = fadd float %d, %tcrit
  %ae = fmul float %neg_st, %dp_tc
  %ex = call float @pbrt_fast_exp(float %ae)
  %hg = call float @pbrt_hg_p(float %cos_o, float %g)
  %fr = call float @pbrt_fresnel_dielectric(float %ncos_o, float %eta)
  %omfr = fsub float 1.0, %fr
  %acos_o = call float @llvm.fabs.f32(float %cos_o)

  %c0 = fmul float %rho, %ex
  %sq = fmul float %d, %d
  %c1 = fdiv float %c0, %sq
  %c2 = fmul float %c1, %hg
  %c3 = fmul float %c2, %omfr
  %ess_n_mul = fmul float %c3, %acos_o
  %ess_n = fadd float %ess_n_mul, %ess

  %k1 = add nuw nsw i32 %k, 1
  %more = icmp slt i32 %k1, 100
  br i1 %more, label %loop, label %done
done:
  %res = fdiv float %ess_n, 100.0
  ret float %res
}

define dso_local float @pbrt_beam_diffusion_ms(float %sigma_s, float %sigma_a, float %g, float %eta, float %r) nounwind {
entry:
  %exp_samps = alloca [100 x float], align 4
  br label %init
init:
  %k = phi i32 [ 0, %entry ], [ %k1, %init ]
  %kf = sitofp i32 %k to float
  %kh = fadd float %kf, 0.5
  %u = fdiv float %kh, 100.0
  %omu = fsub float 1.0, %u
  %l = call float @lml_logf(float %omu)
  %nl = fneg float %l
  %k64 = sext i32 %k to i64
  %pe = getelementptr inbounds [100 x float], ptr %exp_samps, i64 0, i64 %k64
  store float %nl, ptr %pe, align 4
  %k1 = add nuw nsw i32 %k, 1
  %more = icmp slt i32 %k1, 100
  br i1 %more, label %init, label %eval
eval:
  %f1 = call float @pbrt_fresnel_moment1(float %eta)
  %f2 = call float @pbrt_fresnel_moment2(float %eta)
  %cPhi0_mul = fmul float -2.0, %f1
  %cPhi0 = fadd float %cPhi0_mul, 1.0
  %cPhi = fmul float 0.25, %cPhi0
  %cE0_mul = fmul float -3.0, %f2
  %cE0 = fadd float %cE0_mul, 1.0
  %cE = fmul float 0.5, %cE0
  %v = call float @bss_beam_diffusion_ms_fast(float %sigma_s, float %sigma_a, float %g, float %f1, float %f2, float %cPhi, float %cE, float %r, ptr %exp_samps)
  ret float %v
}

define dso_local float @pbrt_beam_diffusion_ss(float %sigma_s, float %sigma_a, float %g, float %eta, float %r) nounwind {
entry:
  %exp_samps = alloca [100 x float], align 4
  br label %init
init:
  %k = phi i32 [ 0, %entry ], [ %k1, %init ]
  %kf = sitofp i32 %k to float
  %kh = fadd float %kf, 0.5
  %u = fdiv float %kh, 100.0
  %omu = fsub float 1.0, %u
  %l = call float @lml_logf(float %omu)
  %nl = fneg float %l
  %k64 = sext i32 %k to i64
  %pe = getelementptr inbounds [100 x float], ptr %exp_samps, i64 0, i64 %k64
  store float %nl, ptr %pe, align 4
  %k1 = add nuw nsw i32 %k, 1
  %more = icmp slt i32 %k1, 100
  br i1 %more, label %init, label %eval
eval:
  %v = call float @bss_beam_diffusion_ss_fast(float %sigma_s, float %sigma_a, float %g, float %eta, float %r, ptr %exp_samps)
  ret float %v
}

define dso_local void @pbrt_compute_beam_diffusion_bssrdf(float %g_in, float %eta_in, ptr %tbl) nounwind {
entry:
  %exp_samps = alloca [100 x float], align 4
  %null_t = icmp eq ptr %tbl, null
  br i1 %null_t, label %done, label %init_hdr
init_hdr:
  %g_p = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 0
  %eta_p = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 1
  %nrho_p = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 2
  %nrad_p = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 3
  %rho_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 4
  %rad_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 5
  %prof_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 6
  %reff_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 7
  %cdf_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 8
  store float %g_in, ptr %g_p, align 4
  store float %eta_in, ptr %eta_p, align 4
  store i32 100, ptr %nrho_p, align 4
  store i32 64, ptr %nrad_p, align 4

  ; Radius samples: r[0] = 0, r[1] = 2.5e-3, r[j] = r[j-1] * 1.2 (exact v4)
  %pr0 = getelementptr inbounds float, ptr %rad_arr, i64 0
  %pr1 = getelementptr inbounds float, ptr %rad_arr, i64 1
  store float 0.0, ptr %pr0, align 4
  store float 0x3F647AE140000000, ptr %pr1, align 4 ; 2.5e-3f
  br label %rad_loop
rad_loop:
  %rj = phi i32 [ 2, %init_hdr ], [ %rj1, %rad_loop ]
  %rprev = phi float [ 0x3F647AE140000000, %init_hdr ], [ %rcur, %rad_loop ]
  %rcur = fmul float %rprev, 0x3FF3333340000000 ; 1.2f
  %rj64 = sext i32 %rj to i64
  %prj = getelementptr inbounds float, ptr %rad_arr, i64 %rj64
  store float %rcur, ptr %prj, align 4
  %rj1 = add nuw nsw i32 %rj, 1
  %rmore = icmp slt i32 %rj1, 64
  br i1 %rmore, label %rad_loop, label %rho_loop

rho_loop:
  %ri = phi i32 [ 0, %rad_loop ], [ %ri1, %rho_loop ]
  %rif = sitofp i32 %ri to float
  %neg8i = fmul float -8.0, %rif
  %arg_e = fdiv float %neg8i, 99.0
  %ev = call float @pbrt_fast_exp(float %arg_e)
  %om_ev = fsub float 1.0, %ev
  %exp8 = call float @pbrt_fast_exp(float -8.0)
  %den8 = fsub float 1.0, %exp8
  %rho_f = fdiv float %om_ev, %den8
  %ri64 = sext i32 %ri to i64
  %pri = getelementptr inbounds float, ptr %rho_arr, i64 %ri64
  store float %rho_f, ptr %pri, align 4
  %ri1 = add nuw nsw i32 %ri, 1
  %rhomore = icmp slt i32 %ri1, 100
  br i1 %rhomore, label %rho_loop, label %exp_loop

exp_loop:
  %ek = phi i32 [ 0, %rho_loop ], [ %ek1, %exp_loop ]
  %ekf = sitofp i32 %ek to float
  %ekh = fadd float %ekf, 0.5
  %eu = fdiv float %ekh, 100.0
  %eomu = fsub float 1.0, %eu
  %el = call float @lml_logf(float %eomu)
  %enl = fneg float %el
  %ek64 = sext i32 %ek to i64
  %pek = getelementptr inbounds [100 x float], ptr %exp_samps, i64 0, i64 %ek64
  store float %enl, ptr %pek, align 4
  %ek1 = add nuw nsw i32 %ek, 1
  %emore = icmp slt i32 %ek1, 100
  br i1 %emore, label %exp_loop, label %tab_prep

tab_prep:
  %f1 = call float @pbrt_fresnel_moment1(float %eta_in)
  %f2 = call float @pbrt_fresnel_moment2(float %eta_in)
  %cPhi0_mul = fmul float -2.0, %f1
  %cPhi0 = fadd float %cPhi0_mul, 1.0
  %cPhi = fmul float 0.25, %cPhi0
  %cE0_mul = fmul float -3.0, %f2
  %cE0 = fadd float %cE0_mul, 1.0
  %cE = fmul float 0.5, %cE0
  br label %outer_rho

outer_rho:
  %oi = phi i32 [ 0, %tab_prep ], [ %oi1, %outer_next ]
  %oi64 = sext i32 %oi to i64
  %prho_i = getelementptr inbounds float, ptr %rho_arr, i64 %oi64
  %rhof_i = load float, ptr %prho_i, align 4
  %sa_i = fsub float 1.0, %rhof_i
  %row_off = mul nuw nsw i64 %oi64, 64
  %prof_row = getelementptr inbounds float, ptr %prof_arr, i64 %row_off
  %cdf_row = getelementptr inbounds float, ptr %cdf_arr, i64 %row_off
  store float 0.0, ptr %prof_row, align 4 ; r == 0 => 2*pi*0*(SS+MS) == 0
  br label %inner_rad

inner_rad:
  %oj = phi i32 [ 1, %outer_rho ], [ %oj1, %inner_rad ]
  %oj64 = sext i32 %oj to i64
  %prad_j = getelementptr inbounds float, ptr %rad_arr, i64 %oj64
  %rf_j = load float, ptr %prad_j, align 4
  %ss_v = call float @bss_beam_diffusion_ss_fast(float %rhof_i, float %sa_i, float %g_in, float %eta_in, float %rf_j, ptr %exp_samps)
  %ms_v = call float @bss_beam_diffusion_ms_fast(float %rhof_i, float %sa_i, float %g_in, float %f1, float %f2, float %cPhi, float %cE, float %rf_j, ptr %exp_samps)
  %sum_sm = fadd float %ss_v, %ms_v
  %tpir = fmul float 0x401921FB60000000, %rf_j ; 2 * Pi * r
  %pv_d = fmul float %tpir, %sum_sm
  %pprof_j = getelementptr inbounds float, ptr %prof_row, i64 %oj64
  store float %pv_d, ptr %pprof_j, align 4
  %oj1 = add nuw nsw i32 %oj, 1
  %jmore = icmp slt i32 %oj1, 64
  br i1 %jmore, label %inner_rad, label %outer_next

outer_next:
  %re_i = call float @pbrt_integrate_catmull_rom(ptr %rad_arr, ptr %prof_row, i32 64, ptr %cdf_row)
  %preff_i = getelementptr inbounds float, ptr %reff_arr, i64 %oi64
  store float %re_i, ptr %preff_i, align 4
  %oi1 = add nuw nsw i32 %oi, 1
  %imore = icmp slt i32 %oi1, 100
  br i1 %imore, label %outer_rho, label %done

done:
  ret void
}

; Thread-safe unbounded lazy/cached pool of unique (g, eta) BSSRDFTables
; Computation runs outside the spinlock so distinct tables build in parallel.
define dso_local ptr @pbrt_bssrdf_table_get_or_create(float %g_raw, float %eta_raw) nounwind {
entry:
  %g_not_nan = fcmp oeq float %g_raw, %g_raw
  %g0 = select i1 %g_not_nan, float %g_raw, float 0.0
  %g = call float @bss_clamp_nan(float %g0, float 0xBFEFAE1480000000, float 0x3FEFAE1480000000) ; [-0.99, 0.99]
  %eta = call float @bss_safe_eta(float %eta_raw)

  ; Lock-free fast read scan of published linked list
  %head0 = load atomic ptr, ptr @g_bssrdf_head acquire, align 8
  br label %fast_loop
fast_loop:
  %fnode = phi ptr [ %head0, %entry ], [ %fnext, %fast_next ]
  %fdone = icmp eq ptr %fnode, null
  br i1 %fdone, label %build_outside_lock, label %fast_chk
fast_chk:
  %ftbl_p = getelementptr inbounds %struct.BSSRDFTableNode, ptr %fnode, i64 0, i32 1
  %ftbl = load ptr, ptr %ftbl_p, align 8
  %fg_p = getelementptr inbounds %struct.BSSRDFTable, ptr %ftbl, i64 0, i32 0
  %fe_p = getelementptr inbounds %struct.BSSRDFTable, ptr %ftbl, i64 0, i32 1
  %fg = load float, ptr %fg_p, align 4
  %fe = load float, ptr %fe_p, align 4
  %dg = fsub float %fg, %g
  %de = fsub float %fe, %eta
  %adg = call float @llvm.fabs.f32(float %dg)
  %ade = call float @llvm.fabs.f32(float %de)
  %mg = fcmp ole float %adg, 0x3EE4F8B580000000 ; 1e-5
  %me = fcmp ole float %ade, 0x3EE4F8B580000000 ; 1e-5
  %match = and i1 %mg, %me
  br i1 %match, label %ret_fast, label %fast_next
ret_fast:
  ret ptr %ftbl
fast_next:
  %fnext = load ptr, ptr %fnode, align 8
  br label %fast_loop

build_outside_lock:
  %tsz_p = getelementptr %struct.BSSRDFTable, ptr null, i64 1
  %tsz = ptrtoint ptr %tsz_p to i64
  %ntbl = call ptr @lml_alloc_zero(i64 %tsz)
  %oom_t = icmp eq ptr %ntbl, null
  br i1 %oom_t, label %ret_oom, label %alloc_node
ret_oom:
  ret ptr null
alloc_node:
  %nnode = call ptr @lml_alloc_zero(i64 16)
  %oom_n = icmp eq ptr %nnode, null
  br i1 %oom_n, label %free_oom, label %compute_tbl
free_oom:
  call void @lml_free(ptr %ntbl)
  ret ptr null
compute_tbl:
  call void @pbrt_compute_beam_diffusion_bssrdf(float %g, float %eta, ptr %ntbl)
  br label %acquire_lock

acquire_lock:
  %cmpx = cmpxchg ptr @g_bssrdf_table_lock, i32 0, i32 1 acquire monotonic
  %got_lock = extractvalue { i32, i1 } %cmpx, 1
  br i1 %got_lock, label %locked_scan, label %spin_yield
spin_yield:
  call void @lml_thread_yield()
  br label %acquire_lock

locked_scan:
  %head_lk = load ptr, ptr @g_bssrdf_head, align 8
  br label %lk_loop
lk_loop:
  %lnode = phi ptr [ %head_lk, %locked_scan ], [ %lnext, %lk_next ]
  %ldone = icmp eq ptr %lnode, %head0
  br i1 %ldone, label %insert_new, label %lk_chk
lk_chk:
  %ltbl_p = getelementptr inbounds %struct.BSSRDFTableNode, ptr %lnode, i64 0, i32 1
  %ltbl = load ptr, ptr %ltbl_p, align 8
  %lg_p = getelementptr inbounds %struct.BSSRDFTable, ptr %ltbl, i64 0, i32 0
  %le_p = getelementptr inbounds %struct.BSSRDFTable, ptr %ltbl, i64 0, i32 1
  %lg = load float, ptr %lg_p, align 4
  %le = load float, ptr %le_p, align 4
  %ldg = fsub float %lg, %g
  %lde = fsub float %le, %eta
  %ladg = call float @llvm.fabs.f32(float %ldg)
  %lade = call float @llvm.fabs.f32(float %lde)
  %lmg = fcmp ole float %ladg, 0x3EE4F8B580000000
  %lme = fcmp ole float %lade, 0x3EE4F8B580000000
  %lmatch = and i1 %lmg, %lme
  br i1 %lmatch, label %unlock_ret_found, label %lk_next
lk_next:
  %lnext = load ptr, ptr %lnode, align 8
  br label %lk_loop

unlock_ret_found:
  store atomic i32 0, ptr @g_bssrdf_table_lock release, align 4
  call void @lml_free(ptr %nnode)
  call void @lml_free(ptr %ntbl)
  ret ptr %ltbl

insert_new:
  store ptr %head_lk, ptr %nnode, align 8
  %ntbl_slot = getelementptr inbounds %struct.BSSRDFTableNode, ptr %nnode, i64 0, i32 1
  store ptr %ntbl, ptr %ntbl_slot, align 8
  store atomic ptr %nnode, ptr @g_bssrdf_head release, align 8
  store atomic i32 0, ptr @g_bssrdf_table_lock release, align 4
  ret ptr %ntbl
}

; ============================================================================
; Exact pbrt-v4 TabulatedBSSRDF Eval, Sampling & SubsurfaceFromDiffuse
; (v4/src/pbrt/bssrdf.h:125-289)
; ============================================================================

; Evaluate Catmull-Rom interpolated effective albedo rhoEff(rho) from table
define dso_local float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr readonly captures(none) %tbl, float %rho) nounwind memory(argmem: read) {
entry:
  %off_a = alloca i32, align 4
  %w_a = alloca [4 x float], align 16
  %null_t = icmp eq ptr %tbl, null
  br i1 %null_t, label %ret0, label %go
ret0:
  ret float 0.0
go:
  %rho_cl = call float @bss_clamp_nan(float %rho, float 0.0, float 1.0)
  %rho_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 4
  %reff_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 7
  %ok = call i32 @pbrt_catmull_rom_weights(ptr %rho_arr, i32 100, float %rho_cl, ptr %off_a, ptr %w_a)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %accum, label %ret0
accum:
  %off = load i32, ptr %off_a, align 4
  br label %loop
loop:
  %j = phi i32 [ 0, %accum ], [ %j1, %next ]
  %sum = phi float [ 0.0, %accum ], [ %sum_n, %next ]
  %j64 = sext i32 %j to i64
  %pw = getelementptr inbounds [4 x float], ptr %w_a, i64 0, i64 %j64
  %wj = load float, ptr %pw, align 4
  %nz = fcmp one float %wj, 0.0
  br i1 %nz, label %add_it, label %next
add_it:
  %idx = add nsw i32 %off, %j
  %idx64 = sext i32 %idx to i64
  %pr = getelementptr inbounds float, ptr %reff_arr, i64 %idx64
  %rv = load float, ptr %pr, align 4
  %s1 = call float @llvm.fmuladd.f32(float %rv, float %wj, float %sum)
  br label %next
next:
  %sum_n = phi float [ %sum, %loop ], [ %s1, %add_it ]
  %j1 = add nuw nsw i32 %j, 1
  %more = icmp slt i32 %j1, 4
  br i1 %more, label %loop, label %done
done:
  %cl = call float @llvm.maxnum.f32(float %sum_n, float 0.0)
  ret float %cl
}

; Evaluate single-wavelength TabulatedBSSRDF::Sr(r) given precomputed rho spline offset & weights
define internal float @bss_eval_sr_one(ptr readonly captures(none) %tbl, i32 %rho_off, ptr readonly captures(none) %rho_w, float %sigma_t_i, float %r) nounwind memory(argmem: read) {
entry:
  %rad_off_a = alloca i32, align 4
  %rad_w = alloca [4 x float], align 16
  %r_opt = fmul float %r, %sigma_t_i
  %rad_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 5
  %ok_r = call i32 @pbrt_catmull_rom_weights(ptr %rad_arr, i32 64, float %r_opt, ptr %rad_off_a, ptr %rad_w)
  %r_good = icmp ne i32 %ok_r, 0
  br i1 %r_good, label %interp, label %ret0
ret0:
  ret float 0.0
interp:
  %rad_off = load i32, ptr %rad_off_a, align 4
  %prof_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 6
  br label %j_loop
j_loop:
  %j = phi i32 [ 0, %interp ], [ %j1, %j_next ]
  %sr_j = phi float [ 0.0, %interp ], [ %sr_j_n, %j_next ]
  %j64 = sext i32 %j to i64
  %prw = getelementptr inbounds float, ptr %rho_w, i64 %j64
  %rwj = load float, ptr %prw, align 4
  %j_nz = fcmp one float %rwj, 0.0
  br i1 %j_nz, label %k_prep, label %j_next
k_prep:
  %ri = add nsw i32 %rho_off, %j
  %ri64 = sext i32 %ri to i64
  %row_off = mul nsw i64 %ri64, 64
  %row_ptr = getelementptr inbounds float, ptr %prof_arr, i64 %row_off
  br label %k_loop
k_loop:
  %k = phi i32 [ 0, %k_prep ], [ %k1, %k_next ]
  %row_acc = phi float [ 0.0, %k_prep ], [ %row_acc_n, %k_next ]
  %k64 = sext i32 %k to i64
  %pkw = getelementptr inbounds [4 x float], ptr %rad_w, i64 0, i64 %k64
  %kw = load float, ptr %pkw, align 4
  %k_nz = fcmp one float %kw, 0.0
  br i1 %k_nz, label %k_ld, label %k_next
k_ld:
  %ci = add nsw i32 %rad_off, %k
  %ci64 = sext i32 %ci to i64
  %pp = getelementptr inbounds float, ptr %row_ptr, i64 %ci64
  %pv = load float, ptr %pp, align 4
  %ra1 = call float @llvm.fmuladd.f32(float %pv, float %kw, float %row_acc)
  br label %k_next
k_next:
  %row_acc_n = phi float [ %row_acc, %k_loop ], [ %ra1, %k_ld ]
  %k1 = add nuw nsw i32 %k, 1
  %kmore = icmp slt i32 %k1, 4
  br i1 %kmore, label %k_loop, label %j_add
j_add:
  %sr_ja = call float @llvm.fmuladd.f32(float %rwj, float %row_acc_n, float %sr_j)
  br label %j_next
j_next:
  %sr_j_n = phi float [ %sr_j, %j_loop ], [ %sr_ja, %j_add ]
  %j1 = add nuw nsw i32 %j, 1
  %jmore = icmp slt i32 %j1, 4
  br i1 %jmore, label %j_loop, label %scale_sr
scale_sr:
  %ropt_nz = fcmp one float %r_opt, 0.0
  br i1 %ropt_nz, label %div_2pir, label %mul_st2
div_2pir:
  %tpir = fmul float 0x401921FB60000000, %r_opt ; 2 * Pi * rOptical
  %sr_div = fdiv float %sr_j_n, %tpir
  br label %mul_st2
mul_st2:
  %sr_u = phi float [ %sr_j_n, %scale_sr ], [ %sr_div, %div_2pir ]
  %st2 = fmul float %sigma_t_i, %sigma_t_i
  %sr_w = fmul float %sr_u, %st2
  %sr_pos = call float @llvm.maxnum.f32(float %sr_w, float 0.0)
  ret float %sr_pos
}

define dso_local <4 x float> @pbrt_tabulated_bssrdf_sr(ptr readonly captures(none) %tbl, <4 x float> %sigma_t, <4 x float> %rho, float %r) nounwind memory(argmem: read) {
entry:
  %rho_off_a = alloca i32, align 4
  %rho_w = alloca [4 x float], align 16
  %null_t = icmp eq ptr %tbl, null
  br i1 %null_t, label %ret0, label %go
ret0:
  ret <4 x float> zeroinitializer
go:
  %rho_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 4
  br label %loop
loop:
  %i = phi i32 [ 0, %go ], [ %i1, %next ]
  %acc = phi <4 x float> [ zeroinitializer, %go ], [ %acc_n, %next ]
  %st_i = extractelement <4 x float> %sigma_t, i32 %i
  %rho_i = extractelement <4 x float> %rho, i32 %i
  %ok_rho = call i32 @pbrt_catmull_rom_weights(ptr %rho_arr, i32 100, float %rho_i, ptr %rho_off_a, ptr %rho_w)
  %rho_g = icmp ne i32 %ok_rho, 0
  br i1 %rho_g, label %eval_c, label %next
eval_c:
  %rho_off = load i32, ptr %rho_off_a, align 4
  %sr_i = call float @bss_eval_sr_one(ptr %tbl, i32 %rho_off, ptr %rho_w, float %st_i, float %r)
  %acc1 = insertelement <4 x float> %acc, float %sr_i, i32 %i
  br label %next
next:
  %acc_n = phi <4 x float> [ %acc, %loop ], [ %acc1, %eval_c ]
  %i1 = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %i1, 4
  br i1 %more, label %loop, label %done
done:
  ret <4 x float> %acc_n
}

define dso_local <4 x float> @pbrt_tabulated_bssrdf_pdf_sr(ptr readonly captures(none) %tbl, <4 x float> %sigma_t, <4 x float> %rho, float %r) nounwind memory(argmem: read) {
entry:
  %rho_off_a = alloca i32, align 4
  %rho_w = alloca [4 x float], align 16
  %null_t = icmp eq ptr %tbl, null
  br i1 %null_t, label %ret0, label %go
ret0:
  ret <4 x float> zeroinitializer
go:
  %rho_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 4
  %reff_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 7
  br label %loop
loop:
  %i = phi i32 [ 0, %go ], [ %i1, %next ]
  %acc = phi <4 x float> [ zeroinitializer, %go ], [ %acc_n, %next ]
  %st_i = extractelement <4 x float> %sigma_t, i32 %i
  %rho_i = extractelement <4 x float> %rho, i32 %i
  %ok_rho = call i32 @pbrt_catmull_rom_weights(ptr %rho_arr, i32 100, float %rho_i, ptr %rho_off_a, ptr %rho_w)
  %rho_g = icmp ne i32 %ok_rho, 0
  br i1 %rho_g, label %eval_re, label %next
eval_re:
  %rho_off = load i32, ptr %rho_off_a, align 4
  br label %re_loop
re_loop:
  %j = phi i32 [ 0, %eval_re ], [ %j1, %re_next ]
  %re_s = phi float [ 0.0, %eval_re ], [ %re_n, %re_next ]
  %j64 = sext i32 %j to i64
  %pw = getelementptr inbounds [4 x float], ptr %rho_w, i64 0, i64 %j64
  %wj = load float, ptr %pw, align 4
  %nz = fcmp one float %wj, 0.0
  br i1 %nz, label %re_ld, label %re_next
re_ld:
  %ri = add nsw i32 %rho_off, %j
  %ri64 = sext i32 %ri to i64
  %pre = getelementptr inbounds float, ptr %reff_arr, i64 %ri64
  %rev = load float, ptr %pre, align 4
  %re1 = call float @llvm.fmuladd.f32(float %rev, float %wj, float %re_s)
  br label %re_next
re_next:
  %re_n = phi float [ %re_s, %re_loop ], [ %re1, %re_ld ]
  %j1 = add nuw nsw i32 %j, 1
  %jmore = icmp slt i32 %j1, 4
  br i1 %jmore, label %re_loop, label %re_done
re_done:
  %re_pos = fcmp ogt float %re_n, 0.0
  br i1 %re_pos, label %eval_p, label %next
eval_p:
  %sr_i = call float @bss_eval_sr_one(ptr %tbl, i32 %rho_off, ptr %rho_w, float %st_i, float %r)
  %pdf_i = fdiv float %sr_i, %re_n
  %acc1 = insertelement <4 x float> %acc, float %pdf_i, i32 %i
  br label %next
next:
  %acc_n = phi <4 x float> [ %acc, %loop ], [ %acc, %re_done ], [ %acc1, %eval_p ]
  %i1 = add nuw nsw i32 %i, 1
  %more = icmp slt i32 %i1, 4
  br i1 %more, label %loop, label %done
done:
  ret <4 x float> %acc_n
}

; Sample radial distance r from TabulatedBSSRDF::SampleSr(u) using hero wavelength (sigma_t0, rho0)
; Returns >= 0 on success, -1.0 on invalid/zero sigma_t0 or table
define dso_local float @pbrt_tabulated_bssrdf_sample_sr(ptr readonly captures(none) %tbl, float %sigma_t0, float %rho0, float %u) nounwind memory(argmem: read) {
entry:
  %null_t = icmp eq ptr %tbl, null
  %st_bad = fcmp ule float %sigma_t0, 0.0
  %bad = or i1 %null_t, %st_bad
  br i1 %bad, label %ret_neg, label %go
ret_neg:
  ret float -1.0
go:
  %rho_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 4
  %rad_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 5
  %prof_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 6
  %cdf_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 8
  %r_opt = call float @pbrt_sample_catmull_rom_2d(ptr %rho_arr, i32 100, ptr %rad_arr, i32 64, ptr %prof_arr, ptr %cdf_arr, float %rho0, float %u, ptr null, ptr null)
  %r = fdiv float %r_opt, %sigma_t0
  ret float %r
}

; Exact pbrt-v4 SubsurfaceFromDiffuse (v4/src/pbrt/bssrdf.h:279-289)
define dso_local void @pbrt_subsurface_from_diffuse(ptr readonly captures(none) %tbl, <4 x float> %rho_eff, <4 x float> %mfp, ptr writeonly captures(none) %out_sa, ptr writeonly captures(none) %out_ss) nounwind memory(argmem: readwrite) {
entry:
  %null_t = icmp eq ptr %tbl, null
  br i1 %null_t, label %ret_zero, label %go
ret_zero:
  store <4 x float> zeroinitializer, ptr %out_sa, align 16
  store <4 x float> zeroinitializer, ptr %out_ss, align 16
  ret void
go:
  %rho_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 4
  %reff_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 7
  br label %loop
loop:
  %c = phi i32 [ 0, %go ], [ %c1, %next ]
  %sa_v = phi <4 x float> [ zeroinitializer, %go ], [ %sa_n, %next ]
  %ss_v = phi <4 x float> [ zeroinitializer, %go ], [ %ss_n, %next ]
  %re_c = extractelement <4 x float> %rho_eff, i32 %c
  %mfp_c = extractelement <4 x float> %mfp, i32 %c
  %mfp_ok = fcmp ogt float %mfp_c, 0.0
  br i1 %mfp_ok, label %calc, label %next
calc:
  %rho_c = call float @pbrt_invert_catmull_rom(ptr %rho_arr, ptr %reff_arr, i32 100, float %re_c)
  %om_rho = fsub float 1.0, %rho_c
  %ss_c = fdiv float %rho_c, %mfp_c
  %sa_c = fdiv float %om_rho, %mfp_c
  %sa1 = insertelement <4 x float> %sa_v, float %sa_c, i32 %c
  %ss1 = insertelement <4 x float> %ss_v, float %ss_c, i32 %c
  br label %next
next:
  %sa_n = phi <4 x float> [ %sa_v, %loop ], [ %sa1, %calc ]
  %ss_n = phi <4 x float> [ %ss_v, %loop ], [ %ss1, %calc ]
  %c1 = add nuw nsw i32 %c, 1
  %more = icmp slt i32 %c1, 4
  br i1 %more, label %loop, label %done
done:
  store <4 x float> %sa_n, ptr %out_sa, align 16
  store <4 x float> %ss_n, ptr %out_ss, align 16
  ret void
}

; Evaluate exact TabulatedBSSRDF parameters (table, sigma_t, rho, optional rhoEff) for SubsurfaceMaterial
; Mode 0 (f3 == 0): sigma_a/sigma_s directly (or preset * scale)
; Mode 1 (f3 == 1): reflectance/mfp via SubsurfaceFromDiffuse (InvertCatmullRom)
define internal ptr @bss_eval_tabulated_params(ptr readonly captures(none) %mat, ptr captures(none) %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, %struct.Vec3f %ns, <4 x float> %lams, ptr writeonly captures(none) %out_sigma_t, ptr writeonly captures(none) %out_rho, ptr captures(none) %out_rho_eff) nounwind {
entry:
  %sa_tmp = alloca <4 x float>, align 16
  %ss_tmp = alloca <4 x float>, align 16
  %f3p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 3
  %f9p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %f11p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 11
  %bfp = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 17
  %mode = load i32, ptr %f3p, align 4
  %eta_raw = load float, ptr %f9p, align 4
  %g_raw = load float, ptr %f11p, align 4
  %bflags = load i32, ptr %bfp, align 4
  %tbl = call ptr @pbrt_bssrdf_table_get_or_create(float %g_raw, float %eta_raw)
  %tbl_ok = icmp ne ptr %tbl, null
  br i1 %tbl_ok, label %got_tbl, label %ret_fail
ret_fail:
  store <4 x float> zeroinitializer, ptr %out_sigma_t, align 16
  store <4 x float> zeroinitializer, ptr %out_rho, align 16
  %want_re0 = icmp ne ptr %out_rho_eff, null
  br i1 %want_re0, label %rf_re, label %rf_ret
rf_re:
  store <4 x float> zeroinitializer, ptr %out_rho_eff, align 16
  br label %rf_ret
rf_ret:
  ret ptr null

got_tbl:
  %has_b0_i = and i32 %bflags, 1
  %has_b1_i = and i32 %bflags, 2
  %has_b0 = icmp ne i32 %has_b0_i, 0
  %has_b1 = icmp ne i32 %has_b1_i, 0
  %is_rmfp = icmp eq i32 %mode, 1
  br i1 %is_rmfp, label %do_rmfp, label %do_sigma

do_rmfp:
  br i1 %has_b0, label %rmfp_r_bk, label %rmfp_r_dy
rmfp_r_bk:
  %rm_b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 13
  %rm_p0 = load <4 x float>, ptr %rm_b0p, align 4
  %rd_rm_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %rm_p0, <4 x float> %lams)
  br label %rmfp_chk_b1
rmfp_r_dy:
  %f1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %rm_f4p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  %tex_r = load i32, ptr %f1p, align 4
  %rm_c0 = load %struct.Vec3f, ptr %rm_f4p, align 4
  %refl_rgb = call %struct.Vec3f @pbrt_eval_texture_rgb_full(ptr %textures, i32 %tex_r, %struct.Vec3f %rm_c0, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.TextureDiffs %footprint, %struct.Vec3f %ns)
  %rd_rm_dy_space = call ptr @pbrt_material_rgb_space(ptr %mat, ptr %textures, i32 %tex_r, i32 0)
  %rd_rm_dy = call <4 x float> @pbrt_albedo_in_space(ptr %rd_rm_dy_space, %struct.Vec3f %refl_rgb, <4 x float> %lams)
  br label %rmfp_chk_b1
rmfp_chk_b1:
  %rd_rm = phi <4 x float> [ %rd_rm_bk, %rmfp_r_bk ], [ %rd_rm_dy, %rmfp_r_dy ]
  br i1 %has_b1, label %rmfp_m_bk, label %rmfp_m_dy
rmfp_m_bk:
  %rm_b1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 14
  %rm_p1 = load <4 x float>, ptr %rm_b1p, align 4
  %mfp_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %rm_p1, <4 x float> %lams)
  br label %rmfp_eval
rmfp_m_dy:
  %rm_f5p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 5
  %rm_c1 = load %struct.Vec3f, ptr %rm_f5p, align 4
  %mfp_dy_space = call ptr @pbrt_material_rgb_space(ptr %mat, ptr null, i32 -1, i32 1)
  %mfp_dy = call <4 x float> @pbrt_unbounded_in_space(ptr %mfp_dy_space, %struct.Vec3f %rm_c1, <4 x float> %lams)
  br label %rmfp_eval
rmfp_eval:
  %mfp_v = phi <4 x float> [ %mfp_bk, %rmfp_m_bk ], [ %mfp_dy, %rmfp_m_dy ]
  %rd_cl = call <4 x float> @bss_clamp_nan4(<4 x float> %rd_rm, <4 x float> zeroinitializer, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>)
  %mfp_cl = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %mfp_v, <4 x float> zeroinitializer)
  call void @pbrt_subsurface_from_diffuse(ptr %tbl, <4 x float> %rd_cl, <4 x float> %mfp_cl, ptr %sa_tmp, ptr %ss_tmp)
  %sa_r = load <4 x float>, ptr %sa_tmp, align 16
  %ss_r = load <4 x float>, ptr %ss_tmp, align 16
  %st_r = fadd <4 x float> %sa_r, %ss_r
  %st_r_ok = fcmp ogt <4 x float> %st_r, zeroinitializer
  %st_r_s = select <4 x i1> %st_r_ok, <4 x float> %st_r, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>
  %rho_r0 = fdiv <4 x float> %ss_r, %st_r_s
  %rho_r1 = call <4 x float> @bss_clamp_nan4(<4 x float> %rho_r0, <4 x float> zeroinitializer, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>)
  %rho_r = select <4 x i1> %st_r_ok, <4 x float> %rho_r1, <4 x float> zeroinitializer
  %st_rf = select <4 x i1> %st_r_ok, <4 x float> %st_r, <4 x float> zeroinitializer
  store <4 x float> %st_rf, ptr %out_sigma_t, align 16
  store <4 x float> %rho_r, ptr %out_rho, align 16
  %want_re_r = icmp ne ptr %out_rho_eff, null
  br i1 %want_re_r, label %rmfp_st_re, label %ret_tbl
rmfp_st_re:
  store <4 x float> %rd_cl, ptr %out_rho_eff, align 16
  br label %ret_tbl

do_sigma:
  br i1 %has_b0, label %sig_sa_bk, label %sig_sa_dy
sig_sa_bk:
  %sg_b0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 13
  %sg_p0 = load <4 x float>, ptr %sg_b0p, align 4
  %sa_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %sg_p0, <4 x float> %lams)
  br label %sig_chk_b1
sig_sa_dy:
  %sg_f4p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 4
  %sg_c0 = load %struct.Vec3f, ptr %sg_f4p, align 4
  %sa_dy_space = call ptr @pbrt_material_rgb_space(ptr %mat, ptr null, i32 -1, i32 0)
  %sa_dy = call <4 x float> @pbrt_unbounded_in_space(ptr %sa_dy_space, %struct.Vec3f %sg_c0, <4 x float> %lams)
  br label %sig_chk_b1
sig_chk_b1:
  %sa_v = phi <4 x float> [ %sa_bk, %sig_sa_bk ], [ %sa_dy, %sig_sa_dy ]
  br i1 %has_b1, label %sig_ss_bk, label %sig_ss_dy
sig_ss_bk:
  %sg_b1p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 14
  %sg_p1 = load <4 x float>, ptr %sg_b1p, align 4
  %ss_bk = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %sg_p1, <4 x float> %lams)
  br label %sig_eval
sig_ss_dy:
  %sg_f5p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 5
  %sg_c1 = load %struct.Vec3f, ptr %sg_f5p, align 4
  %ss_dy_space = call ptr @pbrt_material_rgb_space(ptr %mat, ptr null, i32 -1, i32 1)
  %ss_dy = call <4 x float> @pbrt_unbounded_in_space(ptr %ss_dy_space, %struct.Vec3f %sg_c1, <4 x float> %lams)
  br label %sig_eval
sig_eval:
  %ss_v = phi <4 x float> [ %ss_bk, %sig_ss_bk ], [ %ss_dy, %sig_ss_dy ]
  %sa_cl = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %sa_v, <4 x float> zeroinitializer)
  %ss_cl = call <4 x float> @llvm.maxnum.v4f32(<4 x float> %ss_v, <4 x float> zeroinitializer)
  %st_s = fadd <4 x float> %sa_cl, %ss_cl
  %st_ok0 = fcmp ogt <4 x float> %st_s, zeroinitializer
  %st_ok1 = fcmp olt <4 x float> %st_s, <float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000, float 0x7FF0000000000000>
  %st_ok = and <4 x i1> %st_ok0, %st_ok1
  %st_safe = select <4 x i1> %st_ok, <4 x float> %st_s, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>
  %rho_s0 = fdiv <4 x float> %ss_cl, %st_safe
  %rho_s1 = call <4 x float> @bss_clamp_nan4(<4 x float> %rho_s0, <4 x float> zeroinitializer, <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>)
  %rho_s = select <4 x i1> %st_ok, <4 x float> %rho_s1, <4 x float> zeroinitializer
  %st_sf = select <4 x i1> %st_ok, <4 x float> %st_s, <4 x float> zeroinitializer
  store <4 x float> %st_sf, ptr %out_sigma_t, align 16
  store <4 x float> %rho_s, ptr %out_rho, align 16
  %want_re_s = icmp ne ptr %out_rho_eff, null
  br i1 %want_re_s, label %sig_re_loop, label %ret_tbl
sig_re_loop:
  %rc = phi i32 [ 0, %sig_eval ], [ %rc1, %sig_re_loop ]
  %re_v = phi <4 x float> [ zeroinitializer, %sig_eval ], [ %re_v1, %sig_re_loop ]
  %rho_c = extractelement <4 x float> %rho_s, i32 %rc
  %re_c = call float @pbrt_tabulated_bssrdf_eval_rho_eff(ptr %tbl, float %rho_c)
  %re_v1 = insertelement <4 x float> %re_v, float %re_c, i32 %rc
  %rc1 = add nuw nsw i32 %rc, 1
  %rc_more = icmp slt i32 %rc1, 4
  br i1 %rc_more, label %sig_re_loop, label %sig_st_re
sig_st_re:
  store <4 x float> %re_v1, ptr %out_rho_eff, align 16
  br label %ret_tbl

ret_tbl:
  ret ptr %tbl
}

; Build TrowbridgeReitz honoring mat.f12 (remaproughness)
define internal %struct.TrowbridgeReitz @bss_make_tr(float %ru, float %rv, i32 %remap) nounwind memory(none) {
entry:
  %rm_b = and i32 %remap, 1
  %do_r = icmp ne i32 %rm_b, 0
  %rau = call float @pbrt_tr_roughness_to_alpha(float %ru)
  %rav = call float @pbrt_tr_roughness_to_alpha(float %rv)
  %au0 = select i1 %do_r, float %rau, float %ru
  %av0 = select i1 %do_r, float %rav, float %rv
  %au1 = call float @bss_clamp_nan(float %au0, float 0.0, float 1.0)
  %av1 = call float @bss_clamp_nan(float %av0, float 0.0, float 1.0)
  %am = call float @llvm.maxnum.f32(float %au1, float %av1)
  %rough = fcmp oge float %am, 0x3F50624DE0000000
  %au_c = call float @bss_clamp_nan(float %au1, float 0x3F1A36E2E0000000, float 1.0)
  %av_c = call float @bss_clamp_nan(float %av1, float 0x3F1A36E2E0000000, float 1.0)
  %au = select i1 %rough, float %au_c, float %au1
  %av = select i1 %rough, float %av_c, float %av1
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %au, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %av, 1
  ret %struct.TrowbridgeReitz %t1
}

; Load pre-baked TR alpha from f16[0..1] when f17 bit 3 (8) is set, with dynamic fallback
define internal %struct.TrowbridgeReitz @bss_load_tr(ptr %mat, i32 %bflags, float %ru, float %rv, i32 %remap) nounwind memory(read) alwaysinline {
entry:
  %hb = and i32 %bflags, 8
  %is_b = icmp ne i32 %hb, 0
  br i1 %is_b, label %bk, label %dyn
bk:
  %bep = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 16
  %ev = load <4 x float>, ptr %bep, align 4
  %ax = extractelement <4 x float> %ev, i32 0
  %ay = extractelement <4 x float> %ev, i32 1
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %ax, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %ay, 1
  ret %struct.TrowbridgeReitz %t1
dyn:
  %r = call %struct.TrowbridgeReitz @bss_make_tr(float %ru, float %rv, i32 %remap)
  ret %struct.TrowbridgeReitz %r
}

; ============================================================================
; SubsurfaceMaterial BSDF (Dielectric specular + Burley diffuse fallback)
; Used by non-probe integrators (wavefront/bdpt/sppm/ao) and unit tests
; ============================================================================

define internal <4 x float> @splat4_b(float %v) nounwind memory(none) alwaysinline {
entry:
  %v0 = insertelement <4 x float> undef, float %v, i32 0
  %v1 = shufflevector <4 x float> %v0, <4 x float> undef, <4 x i32> zeroinitializer
  ret <4 x float> %v1
}

define dso_local <4 x float> @pbrt_subsurface_f_tex(ptr %mat, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams) nounwind {
entry:
  %st_a = alloca <4 x float>, align 16
  %rho_a = alloca <4 x float>, align 16
  %rd_a = alloca <4 x float>, align 16
  %m_null = icmp eq ptr %mat, null
  br i1 %m_null, label %ret0, label %chk_h
chk_h:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %prod = fmul float %woz, %wiz
  %same = fcmp ogt float %prod, 0.0
  br i1 %same, label %eval, label %ret0
ret0:
  ret <4 x float> zeroinitializer

eval:
  %p0p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %p1p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %p2p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %rmp = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %ru = load float, ptr %p0p, align 4
  %rv = load float, ptr %p1p, align 4
  %eta_raw = load float, ptr %p2p, align 4
  %eta = call float @bss_safe_eta(float %eta_raw)
  %remap = load i32, ptr %rmp, align 4

  %tbl_f = call ptr @bss_eval_tabulated_params(ptr %mat, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.TextureDiffs zeroinitializer, %struct.Vec3f %ns, <4 x float> %lams, ptr %st_a, ptr %rho_a, ptr %rd_a)
  %Rd = load <4 x float>, ptr %rd_a, align 16

  %cwo = call float @llvm.fabs.f32(float %woz)
  %cwi = call float @llvm.fabs.f32(float %wiz)
  %Fo = call float @pbrt_fresnel_dielectric(float %cwo, float %eta)
  %Fi = call float @pbrt_fresnel_dielectric(float %cwi, float %eta)
  %inv_eta = fdiv float 1.0, %eta
  %fm1 = call float @pbrt_fresnel_moment1(float %inv_eta)
  %c0 = call float @llvm.fmuladd.f32(float -2.0, float %fm1, float 1.0)
  %c_norm = call float @llvm.maxnum.f32(float %c0, float 0x3F1A36E2E0000000)
  %to = fsub float 1.0, %Fo
  %ti = fsub float 1.0, %Fi
  %toti = fmul float %to, %ti
  %dfac0 = fdiv float %toti, %c_norm
  %dfac = fmul float %dfac0, 0x3FD45F3060000000 ; / pi
  %vdf = call <4 x float> @splat4_b(float %dfac)
  %f_diff = fmul <4 x float> %Rd, %vdf

  ; Microfacet specular lobe if rough
  %bfp_f = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 17
  %bflags_f = load i32, ptr %bfp_f, align 4
  %tr = call %struct.TrowbridgeReitz @bss_load_tr(ptr %mat, i32 %bflags_f, float %ru, float %rv, i32 %remap)
  %au = extractvalue %struct.TrowbridgeReitz %tr, 0
  %av = extractvalue %struct.TrowbridgeReitz %tr, 1
  %am = call float @llvm.maxnum.f32(float %au, float %av)
  %smooth = fcmp ult float %am, 0x3F50624DE0000000
  br i1 %smooth, label %ret_diff, label %add_spec
ret_diff:
  ret <4 x float> %f_diff

add_spec:
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %ix = extractvalue %struct.Vec3f %wi, 0
  %iy = extractvalue %struct.Vec3f %wi, 1
  %hx = fadd float %wx, %ix
  %hy = fadd float %wy, %iy
  %hz = fadd float %woz, %wiz
  %h2a = fmul float %hx, %hx
  %h2b = call float @llvm.fmuladd.f32(float %hy, float %hy, float %h2a)
  %h2 = call float @llvm.fmuladd.f32(float %hz, float %hz, float %h2b)
  %hl = call float @llvm.sqrt.f32(float %h2)
  %hz_ok = fcmp ogt float %hl, 0.0
  %den_s0 = fmul float 4.0, %cwo
  %den_s = fmul float %den_s0, %cwi
  %den_ok = fcmp ogt float %den_s, 0.0
  %sp_ok = and i1 %hz_ok, %den_ok
  br i1 %sp_ok, label %eval_spec, label %ret_diff
eval_spec:
  %ihl = fdiv float 1.0, %hl
  %n_s = fcmp olt float %hz, 0.0
  %s_sgn = select i1 %n_s, float -1.0, float 1.0
  %sc_h = fmul float %ihl, %s_sgn
  %hxn = fmul float %hx, %sc_h
  %hyn = fmul float %hy, %sc_h
  %hzn = fmul float %hz, %sc_h
  %wm = call %struct.Vec3f @pbrt_vec3_make(float %hxn, float %hyn, float %hzn)
  %D = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %G = call float @pbrt_tr_g(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wi)
  %dwm0 = fmul float %wx, %hxn
  %dwm1 = call float @llvm.fmuladd.f32(float %wy, float %hyn, float %dwm0)
  %dwm = call float @llvm.fmuladd.f32(float %woz, float %hzn, float %dwm1)
  %adwm = call float @llvm.fabs.f32(float %dwm)
  %F = call float @pbrt_fresnel_dielectric(float %adwm, float %eta)
  %num_s = fmul float %D, %G
  %num_sf = fmul float %num_s, %F
  %fs_v = fdiv float %num_sf, %den_s
  %vfs = call <4 x float> @splat4_b(float %fs_v)
  %ftot = fadd <4 x float> %f_diff, %vfs
  ret <4 x float> %ftot
}

define dso_local <4 x float> @pbrt_subsurface_f(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams) nounwind {
entry:
  %r = call <4 x float> @pbrt_subsurface_f_tex(ptr %mat, ptr null, %struct.Vec3f zeroinitializer, i32 -1, %struct.Vec2f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams)
  ret <4 x float> %r
}

define dso_local float @pbrt_subsurface_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi) nounwind memory(read) {
entry:
  %m_null = icmp eq ptr %mat, null
  br i1 %m_null, label %ret0, label %chk_h
chk_h:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %prod = fmul float %woz, %wiz
  %same = fcmp ogt float %prod, 0.0
  br i1 %same, label %eval, label %ret0
ret0:
  ret float 0.0
eval:
  %p0p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %p1p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %p2p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %rmp = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %ru = load float, ptr %p0p, align 4
  %rv = load float, ptr %p1p, align 4
  %eta_raw = load float, ptr %p2p, align 4
  %eta = call float @bss_safe_eta(float %eta_raw)
  %remap = load i32, ptr %rmp, align 4
  %cwo = call float @llvm.fabs.f32(float %woz)
  %cwi = call float @llvm.fabs.f32(float %wiz)
  %p_spec = call float @pbrt_fresnel_dielectric(float %cwo, float %eta)
  %p_diff = fsub float 1.0, %p_spec
  %cos_pdf = call float @pbrt_cosine_hemisphere_pdf(float %cwi)
  %bfp_p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 17
  %bflags_p = load i32, ptr %bfp_p, align 4
  %tr = call %struct.TrowbridgeReitz @bss_load_tr(ptr %mat, i32 %bflags_p, float %ru, float %rv, i32 %remap)
  %au = extractvalue %struct.TrowbridgeReitz %tr, 0
  %av = extractvalue %struct.TrowbridgeReitz %tr, 1
  %am = call float @llvm.maxnum.f32(float %au, float %av)
  %smooth = fcmp ult float %am, 0x3F50624DE0000000
  br i1 %smooth, label %ret_d, label %mix_p
ret_d:
  %pd = fmul float %p_diff, %cos_pdf
  ret float %pd
mix_p:
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %ix = extractvalue %struct.Vec3f %wi, 0
  %iy = extractvalue %struct.Vec3f %wi, 1
  %hx = fadd float %wx, %ix
  %hy = fadd float %wy, %iy
  %hz = fadd float %woz, %wiz
  %h2a = fmul float %hx, %hx
  %h2b = call float @llvm.fmuladd.f32(float %hy, float %hy, float %h2a)
  %h2 = call float @llvm.fmuladd.f32(float %hz, float %hz, float %h2b)
  %hl = call float @llvm.sqrt.f32(float %h2)
  %ok_h = fcmp ogt float %hl, 0.0
  br i1 %ok_h, label %eval_sp, label %ret_d
eval_sp:
  %ihl = fdiv float 1.0, %hl
  %n_s = fcmp olt float %hz, 0.0
  %s_sgn = select i1 %n_s, float -1.0, float 1.0
  %sc_h = fmul float %ihl, %s_sgn
  %hxn = fmul float %hx, %sc_h
  %hyn = fmul float %hy, %sc_h
  %hzn = fmul float %hz, %sc_h
  %wm = call %struct.Vec3f @pbrt_vec3_make(float %hxn, float %hyn, float %hzn)
  %dwm = call float @pbrt_tr_d_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wm)
  %dot0 = fmul float %wx, %hxn
  %dot1 = call float @llvm.fmuladd.f32(float %wy, float %hyn, float %dot0)
  %dot = call float @llvm.fmuladd.f32(float %woz, float %hzn, float %dot1)
  %adot = call float @llvm.fabs.f32(float %dot)
  %d4 = fmul float 4.0, %adot
  %d4_ok = fcmp ogt float %d4, 0.0
  br i1 %d4_ok, label %eval_sp_ok, label %ret_d
eval_sp_ok:
  %sp_pdf = fdiv float %dwm, %d4
  %t0 = fmul float %p_spec, %sp_pdf
  %tot = call float @llvm.fmuladd.f32(float %p_diff, float %cos_pdf, float %t0)
  ret float %tot
}

define dso_local %struct.BSDFSample @pbrt_subsurface_sample_tex(ptr %mat, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams) nounwind {
entry:
  %m_null = icmp eq ptr %mat, null
  br i1 %m_null, label %ret_fail, label %go
go:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %cwo = call float @llvm.fabs.f32(float %woz)
  %p0p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 7
  %p1p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 8
  %p2p = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 9
  %rmp = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 12
  %ru = load float, ptr %p0p, align 4
  %rv = load float, ptr %p1p, align 4
  %eta_raw = load float, ptr %p2p, align 4
  %eta = call float @bss_safe_eta(float %eta_raw)
  %remap = load i32, ptr %rmp, align 4
  %F = call float @pbrt_fresnel_dielectric(float %cwo, float %eta)
  %pick_spec = fcmp olt float %uc, %F
  br i1 %pick_spec, label %do_spec, label %do_diff

do_spec:
  %bfp_s = getelementptr %struct.PbrtMaterial, ptr %mat, i64 0, i32 17
  %bflags_s = load i32, ptr %bfp_s, align 4
  %tr = call %struct.TrowbridgeReitz @bss_load_tr(ptr %mat, i32 %bflags_s, float %ru, float %rv, i32 %remap)
  %au = extractvalue %struct.TrowbridgeReitz %tr, 0
  %av = extractvalue %struct.TrowbridgeReitz %tr, 1
  %am = call float @llvm.maxnum.f32(float %au, float %av)
  %smooth = fcmp ult float %am, 0x3F50624DE0000000
  br i1 %smooth, label %spec_delta, label %spec_rough

spec_delta:
  %cwo_ok = fcmp ogt float %cwo, 0.0
  %f_pos = fcmp ogt float %F, 0.0
  %sd_ok = and i1 %cwo_ok, %f_pos
  br i1 %sd_ok, label %spec_delta_go, label %ret_fail
spec_delta_go:
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %nwx = fneg float %wx
  %nwy = fneg float %wy
  %wi_d = call %struct.Vec3f @pbrt_vec3_make(float %nwx, float %nwy, float %woz)
  %fc_d = fdiv float %F, %cwo
  %vfc_d = call <4 x float> @splat4_b(float %fc_d)
  %r0 = insertvalue %struct.BSDFSample undef, <4 x float> %vfc_d, 0
  %r1 = insertvalue %struct.BSDFSample %r0, %struct.Vec3f %wi_d, 1
  %r2 = insertvalue %struct.BSDFSample %r1, float %F, 2
  %r3 = insertvalue %struct.BSDFSample %r2, i32 5, 3 ; reflection | specular
  %r4 = insertvalue %struct.BSDFSample %r3, float 1.0, 4
  ret %struct.BSDFSample %r4

spec_rough:
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %wi_r = call %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %wrz = extractvalue %struct.Vec3f %wi_r, 2
  %s_ok = fmul float %woz, %wrz
  %ok_r = fcmp ogt float %s_ok, 0.0
  br i1 %ok_r, label %eval_ret, label %ret_fail

do_diff:
  %wi_c0 = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %neg_wo = fcmp olt float %woz, 0.0
  %wcz = extractvalue %struct.Vec3f %wi_c0, 2
  %nwcz = fneg float %wcz
  %wcz_f = select i1 %neg_wo, float %nwcz, float %wcz
  %wi_c = insertvalue %struct.Vec3f %wi_c0, float %wcz_f, 2
  br label %eval_ret

eval_ret:
  %wi_fin = phi %struct.Vec3f [ %wi_r, %spec_rough ], [ %wi_c, %do_diff ]
  %f_v = call <4 x float> @pbrt_subsurface_f_tex(ptr %mat, ptr %textures, %struct.Vec3f %p, i32 %face_idx, %struct.Vec2f %uv, %struct.Vec3f %ns, %struct.Vec3f %wo, %struct.Vec3f %wi_fin, <4 x float> %lams)
  %pdf_v = call float @pbrt_subsurface_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi_fin)
  %ok_p = fcmp ogt float %pdf_v, 0.0
  br i1 %ok_p, label %emit, label %ret_fail
emit:
  %e0 = insertvalue %struct.BSDFSample undef, <4 x float> %f_v, 0
  %e1 = insertvalue %struct.BSDFSample %e0, %struct.Vec3f %wi_fin, 1
  %e2 = insertvalue %struct.BSDFSample %e1, float %pdf_v, 2
  %e3 = insertvalue %struct.BSDFSample %e2, i32 1, 3 ; reflection (non-specular)
  %e4 = insertvalue %struct.BSDFSample %e3, float 1.0, 4
  ret %struct.BSDFSample %e4

ret_fail:
  ret %struct.BSDFSample zeroinitializer
}

define dso_local %struct.BSDFSample @pbrt_subsurface_sample(ptr %mat, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams) nounwind {
entry:
  %r = call %struct.BSDFSample @pbrt_subsurface_sample_tex(ptr %mat, ptr null, %struct.Vec3f zeroinitializer, i32 -1, %struct.Vec2f zeroinitializer, %struct.Vec3f zeroinitializer, %struct.Vec3f %wo, float %uc, %struct.Vec2f %u, <4 x float> %lams)
  ret %struct.BSDFSample %r
}

; ============================================================================
; Exact pbrt-v4 NormalizedFresnelBxDF (Sw) & Separable Burley BSSRDF Probe
; ============================================================================

; Normalize first, then apply the radiance transport factor. Use the same
; scalar value for evaluating direct lighting and sampling an indirect ray.
define internal float @bss_sw_radiance(float %cos_i, float %eta_in) nounwind memory(none) {
entry:
  %eta = call float @bss_safe_eta(float %eta_in)
  %inv_eta = fdiv float 1.0, %eta
  %fm1 = call float @pbrt_fresnel_moment1(float %inv_eta)
  %c = call float @llvm.fmuladd.f32(float -2.0, float %fm1, float 1.0)
  %F = call float @pbrt_fresnel_dielectric(float %cos_i, float %eta)
  %omF = fsub float 1.0, %F
  %den = fmul float %c, 0x400921FB60000000 ; c * pi
  %normalized = fdiv float %omF, %den
  %eta2 = fmul float %eta, %eta
  %result = fmul float %normalized, %eta2
  ret float %result
}

; NormalizedFresnelBxDF::f & PDF in world space (wo = pi.ns, TransportMode::Radiance -> * eta^2)
define dso_local <4 x float> @pbrt_bssrdf_sw_f_and_pdf_world(%struct.Vec3f %ns, %struct.Vec3f %wi_w, float %eta_in, ptr captures(none) %out_pdf) nounwind {
entry:
  %cos_i = call float @pbrt_vec3_dot(%struct.Vec3f %wi_w, %struct.Vec3f %ns)
  %ok = fcmp ogt float %cos_i, 0.0
  br i1 %ok, label %eval, label %ret0
ret0:
  %wp0 = icmp ne ptr %out_pdf, null
  br i1 %wp0, label %ret0_st, label %ret0_fin
ret0_st:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret0_fin
ret0_fin:
  ret <4 x float> zeroinitializer
eval:
  %fval = call float @bss_sw_radiance(float %cos_i, float %eta_in)
  %vf = call <4 x float> @splat4_b(float %fval)
  %wp = icmp ne ptr %out_pdf, null
  br i1 %wp, label %st_p, label %done
st_p:
  %pdf = fmul float %cos_i, 0x3FD45F3060000000 ; cos_i / pi
  store float %pdf, ptr %out_pdf, align 4
  br label %done
done:
  ret <4 x float> %vf
}

; NormalizedFresnelBxDF::Sample_f in world space (wo = pi.ns, TransportMode::Radiance -> * eta^2)
define dso_local %struct.BSDFSample @pbrt_bssrdf_sw_sample_world(%struct.Vec3f %ns, %struct.Vec3f %dpdu, %struct.Vec2f %u, float %eta_in) nounwind memory(none) {
entry:
  %wi_loc = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %cos_i = extractvalue %struct.Vec3f %wi_loc, 2
  %ok = fcmp ogt float %cos_i, 0.0
  br i1 %ok, label %eval, label %ret0
ret0:
  ret %struct.BSDFSample zeroinitializer
eval:
  ; ProbeIntersectionToSample constructs the exit BSDF with the hit
  ; tangent: Frame::FromXZ(Normalize(dpdus), ns). This is not the
  ; normal-only frame used to choose the probe segment.
  %fr = call %struct.Frame @pbrt_shading_frame(%struct.Vec3f %dpdu, %struct.Vec3f %ns)
  %wi_w = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %wi_loc)
  %fval = call float @bss_sw_radiance(float %cos_i, float %eta_in)
  %vf = call <4 x float> @splat4_b(float %fval)
  %pdf = fmul float %cos_i, 0x3FD45F3060000000 ; cos_i / pi
  %s0 = insertvalue %struct.BSDFSample poison, <4 x float> %vf, 0
  %s1 = insertvalue %struct.BSDFSample %s0, %struct.Vec3f %wi_w, 1
  %s2 = insertvalue %struct.BSDFSample %s1, float %pdf, 2
  %s3 = insertvalue %struct.BSDFSample %s2, i32 1, 3 ; diffuse reflection
  %s4 = insertvalue %struct.BSDFSample %s3, float 1.0, 4
  ret %struct.BSDFSample %s4
}

; v4 VolPath: trace the remaining displacement to p1 with tMax=1, not a
; unit direction with a fixed distance epsilon. Add all matching surfaces
; to a Float-weighted reservoir, including a random draw for the first.
define dso_local float @pbrt_bssrdf_intersect_one(ptr captures(none) %bvh, i32 %material, %struct.Vec3f %p0, %struct.Vec3f %p1, float %u, ptr noalias captures(none) %selected) nounwind {
entry:
  %hit = alloca %struct.SurfaceInteraction, align 16
  %rng = alloca %struct.PbrtRNG, align 8
  %bits = bitcast float %u to i32
  %wide = zext i32 %bits to i64
  %seed = call i64 @lml_mix_bits(i64 %wide)
  %offset = call i64 @lml_mix_bits(i64 %seed)
  call void @lml_rng_set_sequence(ptr %rng, i64 %seed, i64 %offset)
  %end = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %bytes = ptrtoint ptr %end to i64
  %dir = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p1, %struct.Vec3f %p0)
  br label %loop
loop:
  %o = phi %struct.Vec3f [ %p0, %entry ], [ %next_o, %advance ]
  %d = phi %struct.Vec3f [ %dir, %entry ], [ %next_d, %advance ]
  %sum = phi float [ 0.0, %entry ], [ %updated, %advance ]
  %prob = phi float [ 0.0, %entry ], [ %next_prob, %advance ]
  %x = extractvalue %struct.Vec3f %d, 0
  %y = extractvalue %struct.Vec3f %d, 1
  %z = extractvalue %struct.Vec3f %d, 2
  %zx = fcmp oeq float %x, 0.0
  %zy = fcmp oeq float %y, 0.0
  %zz = fcmp oeq float %z, 0.0
  %zxy = and i1 %zx, %zy
  %empty = and i1 %zxy, %zz
  br i1 %empty, label %done, label %trace
trace:
  %h = call i32 @pbrt_bvh_intersect(ptr %bvh, %struct.Vec3f %o, %struct.Vec3f %d, float 1.0, ptr %hit)
  %found = icmp ne i32 %h, 0
  br i1 %found, label %check, label %done
check:
  %mp = getelementptr %struct.SurfaceInteraction, ptr %hit, i64 0, i32 9
  %mid = load i32, ptr %mp, align 4
  %match = icmp eq i32 %mid, %material
  br i1 %match, label %draw, label %advance
draw:
  %weight = fadd float %sum, 1.0
  %p = fdiv float 1.0, %weight
  %r = call float @lml_rng_uniform_f32(ptr %rng)
  %replace = fcmp olt float %r, %p
  br i1 %replace, label %save, label %advance
save:
  call void @llvm.memcpy.p0.p0.i64(ptr %selected, ptr align 16 %hit, i64 %bytes, i1 false)
  br label %advance
advance:
  %updated = phi float [ %sum, %check ], [ %weight, %draw ], [ %weight, %save ]
  %next_prob = phi float [ %prob, %check ], [ %p, %draw ], [ %p, %save ]
  %ray = call %struct.Ray @pbrt_spawn_ray_to_point(ptr %hit, %struct.Vec3f %p1)
  %next_o = extractvalue %struct.Ray %ray, 0
  %next_d = extractvalue %struct.Ray %ray, 1
  br label %loop
done:
  ret float %prob
}


; Exact pbrt-v4 TabulatedBSSRDF probe sampling (v4/src/pbrt/bssrdf.h:204-263 + integrators.cpp:1229-1269)
; Samples hero wavelength 0 via SampleCatmullRom2D, traces 3-axis probe segment with uniform reservoir sampling,
; evaluates exact 4-wavelength Sr(d) and PDF_Sp(pi, ni).
; Returns 1 on valid exit point (*out_pi, *out_weight = Sp * nFound / pdf[0], *out_ru_scale = pdf / pdf[0]), 0 on failure.
define dso_local i32 @pbrt_bssrdf_probe_sample(ptr captures(none) %bvh, ptr captures(none) %mat, i32 %mat_id, ptr captures(none) %textures, ptr captures(none) %entry_si, %struct.TextureDiffs %footprint, <4 x float> %lams, float %u1, %struct.Vec2f %u2, ptr captures(none) %sampler, ptr noalias captures(none) %out_pi, ptr noalias captures(none) %out_weight, ptr noalias captures(none) %out_ru_scale) nounwind {
entry:
  %st_a = alloca <4 x float>, align 16
  %rho_a = alloca <4 x float>, align 16
  %chosen_si = alloca %struct.SurfaceInteraction, align 16
  %rho_off_a = alloca i32, align 4
  %rho_w = alloca [4 x float], align 16

  %b_null = icmp eq ptr %bvh, null
  %m_null = icmp eq ptr %mat, null
  %s_null = icmp eq ptr %entry_si, null
  %bad0 = or i1 %b_null, %m_null
  %bad = or i1 %bad0, %s_null
  br i1 %bad, label %ret0, label %load_entry

load_entry:
  %ep_p = getelementptr %struct.SurfaceInteraction, ptr %entry_si, i64 0, i32 0
  %ens_p = getelementptr %struct.SurfaceInteraction, ptr %entry_si, i64 0, i32 4
  %euv_p = getelementptr %struct.SurfaceInteraction, ptr %entry_si, i64 0, i32 7
  %etri_p = getelementptr %struct.SurfaceInteraction, ptr %entry_si, i64 0, i32 12
  %po = load %struct.Vec3f, ptr %ep_p, align 4
  %ns = load %struct.Vec3f, ptr %ens_p, align 4
  %euv = load %struct.Vec2f, ptr %euv_p, align 4
  %etri = load i32, ptr %etri_p, align 4

  %tbl = call ptr @bss_eval_tabulated_params(ptr %mat, ptr %textures, %struct.Vec3f %po, i32 %etri, %struct.Vec2f %euv, %struct.TextureDiffs %footprint, %struct.Vec3f %ns, <4 x float> %lams, ptr %st_a, ptr %rho_a, ptr null)
  %tbl_ok = icmp ne ptr %tbl, null
  br i1 %tbl_ok, label %sample_hero, label %ret0

sample_hero:
  %st_vec = load <4 x float>, ptr %st_a, align 16
  %rho_vec = load <4 x float>, ptr %rho_a, align 16
  %st0 = extractelement <4 x float> %st_vec, i32 0
  %rho0 = extractelement <4 x float> %rho_vec, i32 0
  %st0_ok = fcmp ogt float %st0, 0.0
  %rho0_ok = fcmp ogt float %rho0, 0.0
  %u2_x = extractvalue %struct.Vec2f %u2, 0
  %u2_y = extractvalue %struct.Vec2f %u2, 1
  %hero_ok = and i1 %st0_ok, %rho0_ok
  br i1 %hero_ok, label %sample_r, label %ret0

sample_r:
  %r = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl, float %st0, float %rho0, float %u2_x)
  %r_max = call float @pbrt_tabulated_bssrdf_sample_sr(ptr %tbl, float %st0, float %rho0, float 0x3FEFF7CEE0000000) ; 0.999
  %r_ge0 = fcmp oge float %r, 0.0
  %r_lt = fcmp olt float %r, %r_max
  %rm_fin = fcmp olt float %r_max, 0x7FF0000000000000
  %r_ok0 = and i1 %r_ge0, %r_lt
  %r_ok = and i1 %r_ok0, %rm_fin
  br i1 %r_ok, label %build_seg, label %ret0

build_seg:
  %rm2 = fmul float %r_max, %r_max
  %r2 = fmul float %r, %r
  %h2 = fsub float %rm2, %r2
  %hl = call float @lml_safe_sqrtf(float %h2)
  %l_seg = fmul float 2.0, %hl
  %l_ok = fcmp ogt float %l_seg, 0.0
  br i1 %l_ok, label %pick_axis, label %ret0

pick_axis:
  ; Exact v4 Frame::FromX(ns) for u1 < 0.25, Frame::FromY(ns) for u1 < 0.5, Frame::FromZ(ns) otherwise
  %base = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %ns)
  %vx = extractvalue %struct.Frame %base, 0
  %vy = extractvalue %struct.Frame %base, 1
  %vz = extractvalue %struct.Frame %base, 2
  %is_ax0 = fcmp olt float %u1, 0.25
  %is_ax1 = fcmp olt float %u1, 0.5
  %ax_x1 = select i1 %is_ax1, %struct.Vec3f %vy, %struct.Vec3f %vx
  %ax_y1 = select i1 %is_ax1, %struct.Vec3f %vz, %struct.Vec3f %vy
  %ax_z1 = select i1 %is_ax1, %struct.Vec3f %vx, %struct.Vec3f %vz
  %ax_x = select i1 %is_ax0, %struct.Vec3f %vz, %struct.Vec3f %ax_x1
  %ax_y = select i1 %is_ax0, %struct.Vec3f %vx, %struct.Vec3f %ax_y1
  %ax_z = select i1 %is_ax0, %struct.Vec3f %vy, %struct.Vec3f %ax_z1

  %phi = fmul float %u2_y, 0x401921FB60000000 ; 2*pi*u2.y
  %sc_phi = call { float, float } @pbrt_fast_sincosf(float %phi)
  %sphi = extractvalue { float, float } %sc_phi, 0
  %cphi = extractvalue { float, float } %sc_phi, 1
  %dx_off = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ax_x, float %cphi)
  %dy_off = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ax_y, float %sphi)
  %radial = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %dx_off, %struct.Vec3f %dy_off)
  %dxy = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %radial, float %r)
  %mid_p = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %po, %struct.Vec3f %dxy)
  %dz = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ax_z, float %l_seg)
  %dz_half = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dz, float 0.5)
  %p_start = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %mid_p, %struct.Vec3f %dz_half)
  %p_target = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p_start, %struct.Vec3f %dz)

  ; The reservoir dimension follows a successful SampleSp.
  %u_res = call float @pbrt_sampler_get_1d(ptr %sampler)
  %prob = call float @pbrt_bssrdf_intersect_one(ptr %bvh, i32 %mat_id, %struct.Vec3f %p_start, %struct.Vec3f %p_target, float %u_res, ptr %chosen_si)
  %si_szp = getelementptr %struct.SurfaceInteraction, ptr null, i64 1
  %si_sz = ptrtoint ptr %si_szp to i64
  %any_found = fcmp ogt float %prob, 0.0
  br i1 %any_found, label %eval_sp, label %ret0

eval_sp:
  %cp_p = getelementptr %struct.SurfaceInteraction, ptr %chosen_si, i64 0, i32 0
  %cwo_p = getelementptr %struct.SurfaceInteraction, ptr %chosen_si, i64 0, i32 2
  %cn_p = getelementptr %struct.SurfaceInteraction, ptr %chosen_si, i64 0, i32 3
  %cns_p = getelementptr %struct.SurfaceInteraction, ptr %chosen_si, i64 0, i32 4
  %pi = load %struct.Vec3f, ptr %cp_p, align 4
  %ni = load %struct.Vec3f, ptr %cn_p, align 4
  %ns_i = load %struct.Vec3f, ptr %cns_p, align 4

  %diff = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pi, %struct.Vec3f %po)
  %dist = call float @pbrt_vec3_len(%struct.Vec3f %diff)
  %d_loc = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %base, %struct.Vec3f %diff)
  %n_loc = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %base, %struct.Vec3f %ni)
  %dlx = extractvalue %struct.Vec3f %d_loc, 0
  %dly = extractvalue %struct.Vec3f %d_loc, 1
  %dlz = extractvalue %struct.Vec3f %d_loc, 2
  %nlx = extractvalue %struct.Vec3f %n_loc, 0
  %nly = extractvalue %struct.Vec3f %n_loc, 1
  %nlz = extractvalue %struct.Vec3f %n_loc, 2

  %dlx2 = fmul float %dlx, %dlx
  %dly2 = fmul float %dly, %dly
  %dlz2 = fmul float %dlz, %dlz
  %rp0_2 = fadd float %dly2, %dlz2
  %rp1_2 = fadd float %dlz2, %dlx2
  %rp2_2 = fadd float %dlx2, %dly2
  %rproj0 = call float @lml_safe_sqrtf(float %rp0_2)
  %rproj1 = call float @lml_safe_sqrtf(float %rp1_2)
  %rproj2 = call float @lml_safe_sqrtf(float %rp2_2)

  %anx0 = call float @llvm.fabs.f32(float %nlx)
  %any0 = call float @llvm.fabs.f32(float %nly)
  %anz0 = call float @llvm.fabs.f32(float %nlz)
  %wx_p = fmul float 0.25, %anx0
  %wy_p = fmul float 0.25, %any0
  %wz_p = fmul float 0.5, %anz0
  %has_wx = fcmp ogt float %wx_p, 0.0
  %has_wy = fcmp ogt float %wy_p, 0.0
  %has_wz = fcmp ogt float %wz_p, 0.0

  %rho_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 4
  %reff_arr = getelementptr inbounds %struct.BSSRDFTable, ptr %tbl, i64 0, i32 7
  br label %wl_loop

wl_loop:
  %ch = phi i32 [ 0, %eval_sp ], [ %ch1, %wl_next ]
  %sp_acc = phi <4 x float> [ zeroinitializer, %eval_sp ], [ %sp_acc_n, %wl_next ]
  %pdf_acc = phi <4 x float> [ zeroinitializer, %eval_sp ], [ %pdf_acc_n, %wl_next ]
  %st_c = extractelement <4 x float> %st_vec, i32 %ch
  %rho_c = extractelement <4 x float> %rho_vec, i32 %ch
  %ok_rw = call i32 @pbrt_catmull_rom_weights(ptr %rho_arr, i32 100, float %rho_c, ptr %rho_off_a, ptr %rho_w)
  %rw_g = icmp ne i32 %ok_rw, 0
  br i1 %rw_g, label %wl_eval, label %wl_next

wl_eval:
  %rho_off = load i32, ptr %rho_off_a, align 4
  %sr_d = call float @bss_eval_sr_one(ptr %tbl, i32 %rho_off, ptr %rho_w, float %st_c, float %dist)
  %sp_acc1 = insertelement <4 x float> %sp_acc, float %sr_d, i32 %ch
  ; Compute rhoEff[ch] from hoisted rho spline weights
  br label %re_loop
re_loop:
  %rj = phi i32 [ 0, %wl_eval ], [ %rj1, %re_next ]
  %re_s = phi float [ 0.0, %wl_eval ], [ %re_n, %re_next ]
  %rj64 = sext i32 %rj to i64
  %prw = getelementptr inbounds [4 x float], ptr %rho_w, i64 0, i64 %rj64
  %rwj = load float, ptr %prw, align 4
  %rw_nz = fcmp one float %rwj, 0.0
  br i1 %rw_nz, label %re_ld, label %re_next
re_ld:
  %ridx = add nsw i32 %rho_off, %rj
  %ridx64 = sext i32 %ridx to i64
  %pre = getelementptr inbounds float, ptr %reff_arr, i64 %ridx64
  %rev = load float, ptr %pre, align 4
  %re1 = call float @llvm.fmuladd.f32(float %rev, float %rwj, float %re_s)
  br label %re_next
re_next:
  %re_n = phi float [ %re_s, %re_loop ], [ %re1, %re_ld ]
  %rj1 = add nuw nsw i32 %rj, 1
  %rmore = icmp slt i32 %rj1, 4
  br i1 %rmore, label %re_loop, label %re_done
re_done:
  %re_pos = fcmp ogt float %re_n, 0.0
  br i1 %re_pos, label %pdf_ax0, label %wl_next

pdf_ax0:
  br i1 %has_wx, label %pdf_ev0, label %pdf_ax1
pdf_ev0:
  %sr_p0 = call float @bss_eval_sr_one(ptr %tbl, i32 %rho_off, ptr %rho_w, float %st_c, float %rproj0)
  %pm0 = fmul float %wx_p, %sr_p0
  br label %pdf_ax1
pdf_ax1:
  %pa0 = phi float [ 0.0, %pdf_ax0 ], [ %pm0, %pdf_ev0 ]
  br i1 %has_wy, label %pdf_ev1, label %pdf_ax2
pdf_ev1:
  %sr_p1 = call float @bss_eval_sr_one(ptr %tbl, i32 %rho_off, ptr %rho_w, float %st_c, float %rproj1)
  %pm1 = call float @llvm.fmuladd.f32(float %wy_p, float %sr_p1, float %pa0)
  br label %pdf_ax2
pdf_ax2:
  %pa1 = phi float [ %pa0, %pdf_ax1 ], [ %pm1, %pdf_ev1 ]
  br i1 %has_wz, label %pdf_ev2, label %pdf_fin
pdf_ev2:
  %sr_p2 = call float @bss_eval_sr_one(ptr %tbl, i32 %rho_off, ptr %rho_w, float %st_c, float %rproj2)
  %pm2 = call float @llvm.fmuladd.f32(float %wz_p, float %sr_p2, float %pa1)
  br label %pdf_fin
pdf_fin:
  %pa2 = phi float [ %pa1, %pdf_ax2 ], [ %pm2, %pdf_ev2 ]
  %pdf_c = fdiv float %pa2, %re_n
  %pdf_acc1 = insertelement <4 x float> %pdf_acc, float %pdf_c, i32 %ch
  br label %wl_next

wl_next:
  %sp_acc_n = phi <4 x float> [ %sp_acc, %wl_loop ], [ %sp_acc1, %re_done ], [ %sp_acc1, %pdf_fin ]
  %pdf_acc_n = phi <4 x float> [ %pdf_acc, %wl_loop ], [ %pdf_acc, %re_done ], [ %pdf_acc1, %pdf_fin ]
  %ch1 = add nuw nsw i32 %ch, 1
  %ch_more = icmp slt i32 %ch1, 4
  br i1 %ch_more, label %wl_loop, label %sp_check

sp_check:
  %sp_blk = call i32 @pbrt_spec_is_black(<4 x float> %sp_acc_n)
  %sp_ok = icmp eq i32 %sp_blk, 0
  %pdf0 = extractelement <4 x float> %pdf_acc_n, i32 0
  %p0_pos = fcmp ogt float %pdf0, 0.0
  %p0_fin = fcmp olt float %pdf0, 0x7FF0000000000000
  %p0_ok = and i1 %p0_pos, %p0_fin
  %all_ok = and i1 %sp_ok, %p0_ok
  br i1 %all_ok, label %sp_commit, label %ret0

sp_commit:
  %path_pdf = fmul float %prob, %pdf0
  %denom = call <4 x float> @splat4_b(float %path_pdf)
  %wt = fdiv <4 x float> %sp_acc_n, %denom
  %w_blk = call i32 @pbrt_spec_is_black(<4 x float> %wt)
  %is_wblk = icmp ne i32 %w_blk, 0
  br i1 %is_wblk, label %ret0, label %emit_res

emit_res:
  %vpdf0 = call <4 x float> @splat4_b(float %pdf0)
  %ru_sc0 = fdiv <4 x float> %pdf_acc_n, %vpdf0
  %ru_sc = insertelement <4 x float> %ru_sc0, float 1.0, i32 0
  ; Match pbrt-v4: pi.wo = pi.ns
  store %struct.Vec3f %ns_i, ptr %cwo_p, align 4
  call void @llvm.memcpy.p0.p0.i64(ptr align 16 %out_pi, ptr align 16 %chosen_si, i64 %si_sz, i1 false)
  store <4 x float> %wt, ptr %out_weight, align 16
  %want_ru = icmp ne ptr %out_ru_scale, null
  br i1 %want_ru, label %st_ru, label %ret1
st_ru:
  store <4 x float> %ru_sc, ptr %out_ru_scale, align 16
  br label %ret1
ret1:
  ret i32 1

ret0:
  ret i32 0
}

; ============================================================================
; MeasuredMaterial (Exact pbrt-v4 RGL "tensor_file\0" + PiecewiseLinear2D +
; Legacy SCATFUN\x01 & default fallback)
; ============================================================================

define internal float @rgl_theta2u(float %theta) nounwind memory(none) alwaysinline {
entry:
  %t = fmul float %theta, 0x3FE45F3060000000 ; 2 / Pi
  %u = call float @lml_safe_sqrtf(float %t)
  ret float %u
}

define internal float @rgl_phi2u(float %phi) nounwind memory(none) alwaysinline {
entry:
  %u = call float @llvm.fmuladd.f32(float %phi, float 0x3FC45F3060000000, float 0.5) ; phi / (2*Pi) + 0.5
  ret float %u
}

define internal float @rgl_u2theta(float %u) nounwind memory(none) alwaysinline {
entry:
  %u2 = fmul float %u, %u
  %th = fmul float %u2, 0x3FF921FB60000000 ; Pi / 2
  ret float %th
}

define internal float @rgl_u2phi(float %u) nounwind memory(none) alwaysinline {
entry:
  %t = call float @llvm.fmuladd.f32(float 2.0, float %u, float -1.0)
  %ph = fmul float %t, 0x400921FB60000000 ; Pi
  ret float %ph
}

define internal i64 @rgl_dtype_size(i32 %dt) nounwind memory(none) alwaysinline {
entry:
  switch i32 %dt, label %ret0 [
    i32 1, label %ret1
    i32 2, label %ret1
    i32 3, label %ret2
    i32 4, label %ret2
    i32 9, label %ret2
    i32 5, label %ret4
    i32 6, label %ret4
    i32 10, label %ret4
    i32 7, label %ret8
    i32 8, label %ret8
    i32 11, label %ret8
  ]
ret1:
  ret i64 1
ret2:
  ret i64 2
ret4:
  ret i64 4
ret8:
  ret i64 8
ret0:
  ret i64 0
}

; Map tensor field name to index 0..9, or -1 if ignored
; 0:theta_i, 1:phi_i, 2:wavelengths, 3:ndf, 4:sigma,
; 5:vndf, 6:luminance, 7:spectra, 8:description, 9:jacobian
define internal i32 @rgl_match_field(ptr %name, i64 %nlen) nounwind memory(read) {
entry:
  switch i64 %nlen, label %ret_neg [
    i64 3, label %l3
    i64 4, label %l4
    i64 5, label %l5
    i64 7, label %l7
    i64 8, label %l8
    i64 9, label %l9
    i64 11, label %l11
  ]
l3:
  %e_ndf = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_ndf, i64 3)
  %b_ndf = icmp ne i32 %e_ndf, 0
  %r_ndf = select i1 %b_ndf, i32 3, i32 -1
  ret i32 %r_ndf
l4:
  %e_vn = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_vndf, i64 4)
  %b_vn = icmp ne i32 %e_vn, 0
  %r_vn = select i1 %b_vn, i32 5, i32 -1
  ret i32 %r_vn
l5:
  %e_phi = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_phi_i, i64 5)
  %b_phi = icmp ne i32 %e_phi, 0
  br i1 %b_phi, label %ret_1, label %l5_sig
ret_1:
  ret i32 1
l5_sig:
  %e_sig = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_sigma, i64 5)
  %b_sig = icmp ne i32 %e_sig, 0
  %r_sig = select i1 %b_sig, i32 4, i32 -1
  ret i32 %r_sig
l7:
  %e_th = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_theta_i, i64 7)
  %b_th = icmp ne i32 %e_th, 0
  br i1 %b_th, label %ret_0, label %l7_sp
ret_0:
  ret i32 0
l7_sp:
  %e_sp = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_spectra, i64 7)
  %b_sp = icmp ne i32 %e_sp, 0
  %r_sp = select i1 %b_sp, i32 7, i32 -1
  ret i32 %r_sp
l8:
  %e_jac = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_jacobian, i64 8)
  %b_jac = icmp ne i32 %e_jac, 0
  %r_jac = select i1 %b_jac, i32 9, i32 -1
  ret i32 %r_jac
l9:
  %e_lum = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_luminance, i64 9)
  %b_lum = icmp ne i32 %e_lum, 0
  %r_lum = select i1 %b_lum, i32 6, i32 -1
  ret i32 %r_lum
l11:
  %e_wl = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_wavelengths, i64 11)
  %b_wl = icmp ne i32 %e_wl, 0
  br i1 %b_wl, label %ret_2, label %l11_desc
ret_2:
  ret i32 2
l11_desc:
  %e_desc = call i32 @bss_mem_eq(ptr %name, ptr @s_mf_description, i64 11)
  %b_desc = icmp ne i32 %e_desc, 0
  %r_desc = select i1 %b_desc, i32 8, i32 -1
  ret i32 %r_desc
ret_neg:
  ret i32 -1
}

define internal void @pl2d_free_fields(ptr %pl) nounwind {
entry:
  %dp = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17
  %mp = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 18
  %cp = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 19
  %d = load ptr, ptr %dp, align 8
  %m = load ptr, ptr %mp, align 8
  %c = load ptr, ptr %cp, align 8
  call void @lml_free(ptr %d)
  call void @lml_free(ptr %m)
  call void @lml_free(ptr %c)
  ret void
}

define internal void @rgl_free(ptr %rgl) nounwind {
entry:
  %is_null = icmp eq ptr %rgl, null
  br i1 %is_null, label %done, label %free_all
free_all:
  %p4 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 4
  %p5 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 5
  %p6 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 6
  %phi = load ptr, ptr %p4, align 8
  %th = load ptr, ptr %p5, align 8
  %wl = load ptr, ptr %p6, align 8
  call void @lml_free(ptr %phi)
  call void @lml_free(ptr %th)
  call void @lml_free(ptr %wl)
  %pl7 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 7
  %pl8 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 8
  %pl9 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 9
  %pl10 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 10
  %pl11 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 11
  call void @pl2d_free_fields(ptr %pl7)
  call void @pl2d_free_fields(ptr %pl8)
  call void @pl2d_free_fields(ptr %pl9)
  call void @pl2d_free_fields(ptr %pl10)
  call void @pl2d_free_fields(ptr %pl11)
  call void @lml_free(ptr %rgl)
  br label %done
done:
  ret void
}

; Check whether a 1D parameter grid arr[0..n-1] is uniform within 1e-3 (returns 1 + sets v0, inv_dv)
define internal i32 @pl2d_check_uniform(ptr %arr, i32 %n, ptr %out_v0, ptr %out_inv_dv) nounwind {
entry:
  store float 0.0, ptr %out_v0, align 4
  store float 0.0, ptr %out_inv_dv, align 4
  %null_a = icmp eq ptr %arr, null
  %lt2 = icmp slt i32 %n, 2
  %bad = or i1 %null_a, %lt2
  br i1 %bad, label %ret0, label %calc
ret0:
  ret i32 0
calc:
  %v0 = load float, ptr %arr, align 4
  %nm1 = sub i32 %n, 1
  %nm1_64 = sext i32 %nm1 to i64
  %vl_p = getelementptr float, ptr %arr, i64 %nm1_64
  %vl = load float, ptr %vl_p, align 4
  %span = fsub float %vl, %v0
  %nm1_f = sitofp i32 %nm1 to float
  %dv = fdiv float %span, %nm1_f
  %dv_ok0 = fcmp ogt float %dv, 0.0
  %dv_ok1 = fcmp olt float %dv, 0x7FF0000000000000
  %dv_ok = and i1 %dv_ok0, %dv_ok1
  br i1 %dv_ok, label %chk_loop, label %ret0
chk_loop:
  %i = phi i32 [ 0, %calc ], [ %i1, %chk_step ]
  %done = icmp sge i32 %i, %n
  br i1 %done, label %ok_unif, label %chk_step
chk_step:
  %i64 = sext i32 %i to i64
  %vp = getelementptr float, ptr %arr, i64 %i64
  %v = load float, ptr %vp, align 4
  %if = sitofp i32 %i to float
  %exp = call float @llvm.fmuladd.f32(float %if, float %dv, float %v0)
  %diff = fsub float %v, %exp
  %adiff = call float @llvm.fabs.f32(float %diff)
  %close = fcmp olt float %adiff, 0x3F50624DE0000000 ; 1e-3
  %i1 = add i32 %i, 1
  br i1 %close, label %chk_loop, label %ret0
ok_unif:
  %inv_dv = fdiv float 1.0, %dv
  store float %v0, ptr %out_v0, align 4
  store float %inv_dv, ptr %out_inv_dv, align 4
  ret i32 1
}

; Build unnormalized PiecewiseLinear2D:
; - Dim=0 (p0=p1=p2=1): raw [y][x]
; - Dim=3 (spectra): transposed from [phi][th][wl][y][x] -> [phi][y][x][wl][th] (theta_i innermost!)
define internal i32 @pl2d_init_raw(ptr %pl, ptr %src_bytes, i32 %xSize, i32 %ySize, i32 %p0_sz, i32 %p1_sz, i32 %p2_sz, ptr %p0_v, ptr %p1_v, ptr %p2_v) nounwind {
entry:
  %v0_a = alloca float, align 4
  %idv_a = alloca float, align 4
  %xm1 = sub i32 %xSize, 1
  %ym1 = sub i32 %ySize, 1
  %inv_px = sitofp i32 %xm1 to float
  %inv_py = sitofp i32 %ym1 to float
  %px = fdiv float 1.0, %inv_px
  %py = fdiv float 1.0, %inv_py
  %sl_sz = mul i32 %xSize, %ySize

  %gt2 = icmp sgt i32 %p2_sz, 1
  %s2 = select i1 %gt2, i32 1, i32 0
  %sl1 = add i32 %p2_sz, 0
  %gt1 = icmp sgt i32 %p1_sz, 1
  %s1 = select i1 %gt1, i32 %sl1, i32 0
  %sl2 = mul i32 %sl1, %p1_sz
  %gt0 = icmp sgt i32 %p0_sz, 1
  %s0 = select i1 %gt0, i32 %sl2, i32 0
  %slices = mul i32 %sl2, %p0_sz

  %slices64 = sext i32 %slices to i64
  %sl_sz64 = sext i32 %sl_sz to i64
  %tot_f = mul i64 %slices64, %sl_sz64
  %bytes = mul i64 %tot_f, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %dst = call ptr @lml_alloc_zero(i64 %bytes)
  %ok = icmp ne ptr %dst, null
  br i1 %ok, label %chk_dim, label %fail
fail:
  ret i32 0
chk_dim:
  %is_dim0 = icmp eq i32 %slices, 1
  br i1 %is_dim0, label %copy_dim0, label %trans_dim3
copy_dim0:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src_bytes, i64 %bytes, i1 false)
  br label %fill_hdr
trans_dim3:
  ; Transpose [n_phi][n_th][n_wl][y*x] -> [n_phi][y*x][n_wl][n_th] (theta_i innermost, 0% extra RAM!)
  %n0_64 = sext i32 %p0_sz to i64
  %n1_64 = sext i32 %p1_sz to i64
  %n2_64 = sext i32 %p2_sz to i64
  br label %t_phi
t_phi:
  %ip = phi i64 [ 0, %trans_dim3 ], [ %ip1, %t_phi_next ]
  %ip_done = icmp sge i64 %ip, %n0_64
  br i1 %ip_done, label %fill_hdr, label %t_th
t_th:
  %it = phi i64 [ 0, %t_phi ], [ %it1, %t_th_next ]
  %it_done = icmp sge i64 %it, %n1_64
  br i1 %it_done, label %t_phi_next, label %t_wl
t_wl:
  %iw = phi i64 [ 0, %t_th ], [ %iw1, %t_wl_next ]
  %iw_done = icmp sge i64 %iw, %n2_64
  br i1 %iw_done, label %t_th_next, label %t_k_prep
t_k_prep:
  %pt0 = mul i64 %ip, %n1_64
  %pt = add i64 %pt0, %it
  %ptw0 = mul i64 %pt, %n2_64
  %ptw = add i64 %ptw0, %iw
  %src_base_f = mul i64 %ptw, %sl_sz64
  %src_base_b = shl i64 %src_base_f, 2
  %src_sl = getelementptr i8, ptr %src_bytes, i64 %src_base_b
  %dp_base = mul i64 %ip, %sl_sz64
  br label %t_k
t_k:
  %ik = phi i64 [ 0, %t_k_prep ], [ %ik1, %t_k ]
  %ik_b = shl i64 %ik, 2
  %sp_k = getelementptr i8, ptr %src_sl, i64 %ik_b
  %sv_k = load float, ptr %sp_k, align 1
  %d0 = add i64 %dp_base, %ik
  %d1 = mul i64 %d0, %n2_64
  %d2 = add i64 %d1, %iw
  %d3 = mul i64 %d2, %n1_64
  %d_idx = add i64 %d3, %it
  %dp_k = getelementptr float, ptr %dst, i64 %d_idx
  store float %sv_k, ptr %dp_k, align 4
  %ik1 = add i64 %ik, 1
  %ik_more = icmp slt i64 %ik1, %sl_sz64
  br i1 %ik_more, label %t_k, label %t_wl_next
t_wl_next:
  %iw1 = add i64 %iw, 1
  br label %t_wl
t_th_next:
  %it1 = add i64 %it, 1
  br label %t_th
t_phi_next:
  %ip1 = add i64 %ip, 1
  br label %t_phi
fill_hdr:
  %p2_u = call i32 @pl2d_check_uniform(ptr %p2_v, i32 %p2_sz, ptr %v0_a, ptr %idv_a)
  %p2_v0 = load float, ptr %v0_a, align 4
  %p2_idv = load float, ptr %idv_a, align 4
  %f0 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 0
  %f1 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 1
  %f2 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 2
  %f3 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 3
  %f4 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 4
  %f5 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 5
  %f6 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 6
  %f7 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 7
  %f8 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 8
  %f9 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 9
  %f10 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 10
  %f11 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 11
  %f12 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 12
  %f13 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 13
  %f14 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 14
  %f15 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 15
  %f16 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 16
  %f17 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17
  %f18 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 18
  %f19 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 19
  %f20 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 20
  %f21 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 21
  %f22 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 22
  store i32 %xSize, ptr %f0, align 4
  store i32 %ySize, ptr %f1, align 4
  store float %px, ptr %f2, align 4
  store float %py, ptr %f3, align 4
  store float %inv_px, ptr %f4, align 4
  store float %inv_py, ptr %f5, align 4
  store float 1.0, ptr %f6, align 4
  store i32 %sl_sz, ptr %f7, align 4
  store i32 %p0_sz, ptr %f8, align 4
  store i32 %p1_sz, ptr %f9, align 4
  store i32 %p2_sz, ptr %f10, align 4
  store i32 %s0, ptr %f11, align 4
  store i32 %s1, ptr %f12, align 4
  store i32 %s2, ptr %f13, align 4
  store ptr %p0_v, ptr %f14, align 8
  store ptr %p1_v, ptr %f15, align 8
  store ptr %p2_v, ptr %f16, align 8
  store ptr %dst, ptr %f17, align 8
  store ptr null, ptr %f18, align 8
  store ptr null, ptr %f19, align 8
  store i32 %p2_u, ptr %f20, align 4
  store float %p2_v0, ptr %f21, align 4
  store float %p2_idv, ptr %f22, align 4
  ret i32 1
}

; Build normalized PiecewiseLinear2D<2> with conditional + marginal CDFs (exact v4 double-precision integration)
; Keeps contiguous [n_phi][n_theta][y][x] and [n_phi][n_theta][y] row-major layout (4-byte stride along x for L1-dense col_bs!)
define internal i32 @pl2d_init_cdf(ptr %pl, ptr %src_bytes, i32 %xSize, i32 %ySize, i32 %p0_sz, i32 %p1_sz, ptr %p0_v, ptr %p1_v) nounwind {
entry:
  %xm1 = sub i32 %xSize, 1
  %ym1 = sub i32 %ySize, 1
  %inv_px = sitofp i32 %xm1 to float
  %inv_py = sitofp i32 %ym1 to float
  %px = fdiv float 1.0, %inv_px
  %py = fdiv float 1.0, %inv_py
  %eval_sc = fmul float %inv_px, %inv_py
  %sl_sz = mul i32 %xSize, %ySize

  %gt1 = icmp sgt i32 %p1_sz, 1
  %s1 = select i1 %gt1, i32 1, i32 0
  %gt0 = icmp sgt i32 %p0_sz, 1
  %s0 = select i1 %gt0, i32 %p1_sz, i32 0
  %slices = mul i32 %p0_sz, %p1_sz

  %n0_64 = sext i32 %p0_sz to i64
  %n1_64 = sext i32 %p1_sz to i64
  %slices64 = sext i32 %slices to i64
  %sl_sz64 = sext i32 %sl_sz to i64
  %y64 = sext i32 %ySize to i64
  %x64 = sext i32 %xSize to i64
  %tot_f = mul i64 %slices64, %sl_sz64
  %marg_f = mul i64 %slices64, %y64
  %data_bytes = mul i64 %tot_f, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %marg_bytes = mul i64 %marg_f, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)

  %dst = call ptr @lml_alloc_zero(i64 %data_bytes)
  %mcdf = call ptr @lml_alloc_zero(i64 %marg_bytes)
  %ccdf = call ptr @lml_alloc_zero(i64 %data_bytes)

  %f17 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17
  %f18 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 18
  %f19 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 19
  store ptr %dst, ptr %f17, align 8
  store ptr %mcdf, ptr %f18, align 8
  store ptr %ccdf, ptr %f19, align 8

  %ok0 = icmp ne ptr %dst, null
  %ok1 = icmp ne ptr %mcdf, null
  %ok2 = icmp ne ptr %ccdf, null
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok2
  br i1 %ok, label %init_hdr, label %fail
fail:
  ret i32 0

init_hdr:
  %f0 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 0
  %f1 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 1
  %f2 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 2
  %f3 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 3
  %f4 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 4
  %f5 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 5
  %f6 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 6
  %f7 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 7
  %f8 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 8
  %f9 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 9
  %f10 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 10
  %f11 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 11
  %f12 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 12
  %f13 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 13
  %f14 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 14
  %f15 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 15
  %f16 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 16
  %f20 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 20
  %f21 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 21
  %f22 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 22
  store i32 %xSize, ptr %f0, align 4
  store i32 %ySize, ptr %f1, align 4
  store float %px, ptr %f2, align 4
  store float %py, ptr %f3, align 4
  store float %inv_px, ptr %f4, align 4
  store float %inv_py, ptr %f5, align 4
  store float %eval_sc, ptr %f6, align 4
  store i32 %sl_sz, ptr %f7, align 4
  store i32 %p0_sz, ptr %f8, align 4
  store i32 %p1_sz, ptr %f9, align 4
  store i32 1, ptr %f10, align 4
  store i32 %s0, ptr %f11, align 4
  store i32 %s1, ptr %f12, align 4
  store i32 0, ptr %f13, align 4
  store ptr %p0_v, ptr %f14, align 8
  store ptr %p1_v, ptr %f15, align 8
  store ptr null, ptr %f16, align 8
  store i32 0, ptr %f20, align 4
  store float 0.0, ptr %f21, align 4
  store float 0.0, ptr %f22, align 4

  %xm1_64 = sext i32 %xm1 to i64
  %ym1_64 = sext i32 %ym1 to i64
  br label %phi_loop

phi_loop:
  %ip = phi i64 [ 0, %init_hdr ], [ %ip_next, %phi_done ]
  %ip_end = icmp sge i64 %ip, %n0_64
  br i1 %ip_end, label %all_done, label %th_loop

th_loop:
  %it = phi i64 [ 0, %phi_loop ], [ %it_next, %th_done ]
  %it_end = icmp sge i64 %it, %n1_64
  br i1 %it_end, label %phi_done, label %sl_body

sl_body:
  %sl0 = mul i64 %ip, %n1_64
  %sl = add i64 %sl0, %it
  %sl_base = mul i64 %sl, %sl_sz64
  %m_base = mul i64 %sl, %y64
  %sl_b_bytes = shl i64 %sl_base, 2
  %src_sl = getelementptr i8, ptr %src_bytes, i64 %sl_b_bytes
  %cc_sl = getelementptr float, ptr %ccdf, i64 %sl_base
  %dst_sl = getelementptr float, ptr %dst, i64 %sl_base
  %mc_sl = getelementptr float, ptr %mcdf, i64 %m_base
  br label %cy_loop

; Conditional CDF: integrate along x for each row y directly into contiguous cc_sl[y*xSize + x]
cy_loop:
  %cy = phi i64 [ 0, %sl_body ], [ %cy_next, %cy_next_bb ]
  %cy_end = icmp sge i64 %cy, %y64
  br i1 %cy_end, label %marg_init, label %cy_body

cy_body:
  %row_off = mul i64 %cy, %x64
  %cc_row0 = getelementptr float, ptr %cc_sl, i64 %row_off
  store float 0.0, ptr %cc_row0, align 4
  br label %cx_loop

cx_loop:
  %cx = phi i64 [ 0, %cy_body ], [ %cx1, %cx_step ]
  %csum = phi double [ 0.0, %cy_body ], [ %csum1, %cx_step ]
  %cx_end = icmp sge i64 %cx, %xm1_64
  br i1 %cx_end, label %cy_next_bb, label %cx_step

cx_step:
  %ci = add i64 %row_off, %cx
  %ci1 = add i64 %ci, 1
  %ci_b = shl i64 %ci, 2
  %ci1_b = shl i64 %ci1, 2
  %sp0 = getelementptr i8, ptr %src_sl, i64 %ci_b
  %sp1 = getelementptr i8, ptr %src_sl, i64 %ci1_b
  %sv0 = load float, ptr %sp0, align 1
  %sv1 = load float, ptr %sp1, align 1
  %dv0 = fpext float %sv0 to double
  %dv1 = fpext float %sv1 to double
  %dadd = fadd double %dv0, %dv1
  %dh = fmul double 0.5, %dadd
  %csum1 = fadd double %csum, %dh
  %cf = fptrunc double %csum1 to float
  %cc_dst = getelementptr float, ptr %cc_sl, i64 %ci1
  store float %cf, ptr %cc_dst, align 4
  %cx1 = add i64 %cx, 1
  br label %cx_loop

cy_next_bb:
  %cy_next = add i64 %cy, 1
  br label %cy_loop

; Marginal CDF: integrate last column of cc_sl along y directly into contiguous mc_sl[y]
marg_init:
  store float 0.0, ptr %mc_sl, align 4
  br label %my_loop

my_loop:
  %my = phi i64 [ 0, %marg_init ], [ %my1, %my_step ]
  %msum = phi double [ 0.0, %marg_init ], [ %msum1, %my_step ]
  %my_end = icmp sge i64 %my, %ym1_64
  br i1 %my_end, label %norm_prep, label %my_step

my_step:
  %my1 = add i64 %my, 1
  %my2 = add i64 %my, 2
  %e0_m = mul i64 %my1, %x64
  %e0_i = sub i64 %e0_m, 1
  %e1_m = mul i64 %my2, %x64
  %e1_i = sub i64 %e1_m, 1
  %e0_p = getelementptr float, ptr %cc_sl, i64 %e0_i
  %e1_p = getelementptr float, ptr %cc_sl, i64 %e1_i
  %e0_f = load float, ptr %e0_p, align 4
  %e1_f = load float, ptr %e1_p, align 4
  %e0_d = fpext float %e0_f to double
  %e1_d = fpext float %e1_f to double
  %ms_a = fadd double %e0_d, %e1_d
  %ms_h = fmul double 0.5, %ms_a
  %msum1 = fadd double %msum, %ms_h
  %mf = fptrunc double %msum1 to float
  %mc_dst = getelementptr float, ptr %mc_sl, i64 %my1
  store float %mf, ptr %mc_dst, align 4
  br label %my_loop

norm_prep:
  %tot_p = getelementptr float, ptr %mc_sl, i64 %ym1_64
  %tot = load float, ptr %tot_p, align 4
  %t_pos = fcmp ogt float %tot, 0.0
  %t_fin = fcmp olt float %tot, 0x7FF0000000000000
  %t_ok = and i1 %t_pos, %t_fin
  %inv_t = fdiv float 1.0, %tot
  %norm = select i1 %t_ok, float %inv_t, float 0.0
  br label %norm_val_loop

norm_val_loop:
  %ni = phi i64 [ 0, %norm_prep ], [ %ni1, %norm_val_step ]
  %ni_end = icmp sge i64 %ni, %sl_sz64
  br i1 %ni_end, label %norm_m_loop, label %norm_val_step

norm_val_step:
  %cc_np = getelementptr float, ptr %cc_sl, i64 %ni
  %cc_nv = load float, ptr %cc_np, align 4
  %cc_sc = fmul float %cc_nv, %norm
  %ni_b = shl i64 %ni, 2
  %src_np = getelementptr i8, ptr %src_sl, i64 %ni_b
  %src_nv = load float, ptr %src_np, align 1
  %dst_sc = fmul float %src_nv, %norm
  %dst_np = getelementptr float, ptr %dst_sl, i64 %ni
  store float %cc_sc, ptr %cc_np, align 4
  store float %dst_sc, ptr %dst_np, align 4
  %ni1 = add i64 %ni, 1
  br label %norm_val_loop

norm_m_loop:
  %mi = phi i64 [ 0, %norm_val_loop ], [ %mi1, %norm_m_step ]
  %mi_end = icmp sge i64 %mi, %y64
  br i1 %mi_end, label %th_done, label %norm_m_step

norm_m_step:
  %mc_np = getelementptr float, ptr %mc_sl, i64 %mi
  %mc_nv = load float, ptr %mc_np, align 4
  %mc_sc = fmul float %mc_nv, %norm
  store float %mc_sc, ptr %mc_np, align 4
  %mi1 = add i64 %mi, 1
  br label %norm_m_loop

th_done:
  %it_next = add i64 %it, 1
  br label %th_loop

phi_done:
  %ip_next = add i64 %ip, 1
  br label %phi_loop

all_done:
  ret i32 1
}

; Parse pbrt-v4 RGL "tensor_file\0" binary format and build %struct.RglBsdfData
define internal ptr @rgl_parse_tensor(ptr %buf, i64 %len) nounwind {
entry:
  %fields = alloca [10 x %struct.TensorFieldInfo], align 8
  %pu_v0 = alloca float, align 4
  %pu_idv = alloca float, align 4
  %tu_v0 = alloca float, align 4
  %tu_idv = alloca float, align 4
  %fsz_p = getelementptr [10 x %struct.TensorFieldInfo], ptr null, i64 1
  %fsz = ptrtoint ptr %fsz_p to i64
  call void @llvm.memset.p0.i64(ptr %fields, i8 0, i64 %fsz, i1 false)

  %nf_p = getelementptr i8, ptr %buf, i64 14
  %nf32 = load i32, ptr %nf_p, align 1
  %nf_ge = icmp uge i32 %nf32, 10
  %nf_le = icmp ule i32 %nf32, 1024
  %nf_ok = and i1 %nf_ge, %nf_le
  br i1 %nf_ok, label %desc_loop, label %ret_null

desc_loop:
  %fi = phi i32 [ 0, %entry ], [ %fi1, %desc_next ]
  %pos = phi i64 [ 18, %entry ], [ %pos_next, %desc_next ]
  %fi_done = icmp uge i32 %fi, %nf32
  br i1 %fi_done, label %validate, label %read_nlen

read_nlen:
  %rem0 = sub i64 %len, %pos
  %has2 = icmp uge i64 %rem0, 2
  br i1 %has2, label %ld_nlen, label %ret_null

ld_nlen:
  %nlp = getelementptr i8, ptr %buf, i64 %pos
  %nl16 = load i16, ptr %nlp, align 1
  %nlen = zext i16 %nl16 to i64
  %name_off = add i64 %pos, 2
  %rem1 = sub i64 %len, %name_off
  %has_name = icmp uge i64 %rem1, %nlen
  br i1 %has_name, label %chk_meta, label %ret_null

chk_meta:
  %meta_off = add i64 %name_off, %nlen
  %rem2 = sub i64 %len, %meta_off
  %has_meta = icmp uge i64 %rem2, 11
  br i1 %has_meta, label %ld_meta, label %ret_null

ld_meta:
  %ndim_p = getelementptr i8, ptr %buf, i64 %meta_off
  %dt_off = add i64 %meta_off, 2
  %dt_p = getelementptr i8, ptr %buf, i64 %dt_off
  %do_off = add i64 %meta_off, 3
  %do_p = getelementptr i8, ptr %buf, i64 %do_off
  %ndim16 = load i16, ptr %ndim_p, align 1
  %dt8 = load i8, ptr %dt_p, align 1
  %data_off = load i64, ptr %do_p, align 1
  %ndim = zext i16 %ndim16 to i64
  %dtype = zext i8 %dt8 to i32
  %elem_sz = call i64 @rgl_dtype_size(i32 %dtype)
  %dt_ok = icmp ne i64 %elem_sz, 0
  %nd_ok = icmp ule i64 %ndim, 16
  %shape_off = add i64 %meta_off, 11
  %rem3 = sub i64 %len, %shape_off
  %sh_bytes = shl i64 %ndim, 3
  %sh_ok = icmp uge i64 %rem3, %sh_bytes
  %m_ok0 = and i1 %dt_ok, %nd_ok
  %m_ok = and i1 %m_ok0, %sh_ok
  br i1 %m_ok, label %shape_loop, label %ret_null

shape_loop:
  %si = phi i64 [ 0, %ld_meta ], [ %si1, %shape_step ]
  %tot_b = phi i64 [ %elem_sz, %ld_meta ], [ %tot_b1, %shape_step ]
  %si_done = icmp uge i64 %si, %ndim
  br i1 %si_done, label %chk_data_bounds, label %shape_step

shape_step:
  %so_b = shl i64 %si, 3
  %so = add i64 %shape_off, %so_b
  %sp = getelementptr i8, ptr %buf, i64 %so
  %sv = load i64, ptr %sp, align 1
  %mul_r = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %tot_b, i64 %sv)
  %tot_b1 = extractvalue { i64, i1 } %mul_r, 0
  %ovf = extractvalue { i64, i1 } %mul_r, 1
  %si1 = add i64 %si, 1
  br i1 %ovf, label %ret_null, label %shape_loop

chk_data_bounds:
  %off_ok = icmp ule i64 %data_off, %len
  %rem_d = sub i64 %len, %data_off
  %sz_ok = icmp ule i64 %tot_b, %rem_d
  %db_ok = and i1 %off_ok, %sz_ok
  br i1 %db_ok, label %match_f, label %ret_null

match_f:
  %pos_next = add i64 %shape_off, %sh_bytes
  %name_ptr = getelementptr i8, ptr %buf, i64 %name_off
  %fidx = call i32 @rgl_match_field(ptr %name_ptr, i64 %nlen)
  %known = icmp sge i32 %fidx, 0
  br i1 %known, label %rec_field, label %desc_next

rec_field:
  %nd_le5 = icmp ule i64 %ndim, 5
  br i1 %nd_le5, label %store_f, label %ret_null

store_f:
  %fidx64 = sext i32 %fidx to i64
  %fp = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 %fidx64
  %ff0 = getelementptr %struct.TensorFieldInfo, ptr %fp, i64 0, i32 0
  %ff1 = getelementptr %struct.TensorFieldInfo, ptr %fp, i64 0, i32 1
  %ff2 = getelementptr %struct.TensorFieldInfo, ptr %fp, i64 0, i32 2
  %ff3 = getelementptr %struct.TensorFieldInfo, ptr %fp, i64 0, i32 3
  %ndim32 = trunc i64 %ndim to i32
  store i32 1, ptr %ff0, align 4
  store i32 %ndim32, ptr %ff1, align 4
  store i32 %dtype, ptr %ff2, align 4
  store i64 %data_off, ptr %ff3, align 8
  br label %cp_sh_loop

cp_sh_loop:
  %ci = phi i64 [ 0, %store_f ], [ %ci1, %cp_sh_step ]
  %ci_done = icmp uge i64 %ci, %ndim
  br i1 %ci_done, label %desc_next, label %cp_sh_step

cp_sh_step:
  %cs_b = shl i64 %ci, 3
  %cs_o = add i64 %shape_off, %cs_b
  %cs_p = getelementptr i8, ptr %buf, i64 %cs_o
  %cs_v = load i64, ptr %cs_p, align 1
  %cd_p = getelementptr %struct.TensorFieldInfo, ptr %fp, i64 0, i32 4, i64 %ci
  store i64 %cs_v, ptr %cd_p, align 8
  %ci1 = add i64 %ci, 1
  br label %cp_sh_loop

desc_next:
  %fi1 = add i32 %fi, 1
  br label %desc_loop

; Validate all 10 required fields against exact pbrt-v4 MeasuredBxDFData::Create assertions
validate:
  br label %chk_found_loop

chk_found_loop:
  %vi = phi i64 [ 0, %validate ], [ %vi1, %chk_found_next ]
  %vi_done = icmp uge i64 %vi, 10
  br i1 %vi_done, label %chk_shapes, label %chk_found_one

chk_found_one:
  %vf_p = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 %vi, i32 0
  %vf = load i32, ptr %vf_p, align 4
  %is_f = icmp ne i32 %vf, 0
  br i1 %is_f, label %chk_found_next, label %ret_null

chk_found_next:
  %vi1 = add i64 %vi, 1
  br label %chk_found_loop

chk_shapes:
  br label %val_real

val_real:
  %p_th = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 0
  %p_ph = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 1
  %p_wl = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 2
  %p_ndf = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 3
  %p_sig = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 4
  %p_vn = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 5
  %p_lum = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 6
  %p_spc = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 7
  %p_dsc = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 8
  %p_jac = getelementptr [10 x %struct.TensorFieldInfo], ptr %fields, i64 0, i64 9

  ; description: ndim=1, dtype=1
  %dsc_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_dsc, i64 0, i32 1
  %dsc_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_dsc, i64 0, i32 2
  %dsc_nd = load i32, ptr %dsc_nd_p, align 4
  %dsc_dt = load i32, ptr %dsc_dt_p, align 4
  %k_dsc0 = icmp eq i32 %dsc_nd, 1
  %k_dsc1 = icmp eq i32 %dsc_dt, 1
  %k_dsc = and i1 %k_dsc0, %k_dsc1

  ; jacobian: ndim=1, dtype=1, shape[0]=1
  %jac_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_jac, i64 0, i32 1
  %jac_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_jac, i64 0, i32 2
  %jac_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_jac, i64 0, i32 4, i64 0
  %jac_nd = load i32, ptr %jac_nd_p, align 4
  %jac_dt = load i32, ptr %jac_dt_p, align 4
  %jac_s0 = load i64, ptr %jac_s0_p, align 8
  %k_jac0 = icmp eq i32 %jac_nd, 1
  %k_jac1 = icmp eq i32 %jac_dt, 1
  %k_jac2 = icmp eq i64 %jac_s0, 1
  %k_jac01 = and i1 %k_jac0, %k_jac1
  %k_jac = and i1 %k_jac01, %k_jac2

  ; theta_i, phi_i, wavelengths: ndim=1, dtype=10, 1 <= shape[0] <= 16384
  %th_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_th, i64 0, i32 1
  %th_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_th, i64 0, i32 2
  %th_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_th, i64 0, i32 4, i64 0
  %th_nd_v = load i32, ptr %th_nd_p, align 4
  %th_dt_v = load i32, ptr %th_dt_p, align 4
  %n_theta = load i64, ptr %th_s0_p, align 8
  %k_th0 = icmp eq i32 %th_nd_v, 1
  %k_th1 = icmp eq i32 %th_dt_v, 10
  %k_th2 = icmp uge i64 %n_theta, 1
  %k_th3 = icmp ule i64 %n_theta, 16384
  %k_th_a = and i1 %k_th0, %k_th1
  %k_th_b = and i1 %k_th2, %k_th3
  %k_th = and i1 %k_th_a, %k_th_b

  %ph_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_ph, i64 0, i32 1
  %ph_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_ph, i64 0, i32 2
  %ph_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_ph, i64 0, i32 4, i64 0
  %ph_nd_v = load i32, ptr %ph_nd_p, align 4
  %ph_dt_v = load i32, ptr %ph_dt_p, align 4
  %n_phi = load i64, ptr %ph_s0_p, align 8
  %k_ph0 = icmp eq i32 %ph_nd_v, 1
  %k_ph1 = icmp eq i32 %ph_dt_v, 10
  %k_ph2 = icmp uge i64 %n_phi, 1
  %k_ph3 = icmp ule i64 %n_phi, 16384
  %k_ph_a = and i1 %k_ph0, %k_ph1
  %k_ph_b = and i1 %k_ph2, %k_ph3
  %k_ph = and i1 %k_ph_a, %k_ph_b

  %wl_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_wl, i64 0, i32 1
  %wl_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_wl, i64 0, i32 2
  %wl_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_wl, i64 0, i32 4, i64 0
  %wl_nd_v = load i32, ptr %wl_nd_p, align 4
  %wl_dt_v = load i32, ptr %wl_dt_p, align 4
  %n_wl = load i64, ptr %wl_s0_p, align 8
  %k_wl0 = icmp eq i32 %wl_nd_v, 1
  %k_wl1 = icmp eq i32 %wl_dt_v, 10
  %k_wl2 = icmp uge i64 %n_wl, 1
  %k_wl3 = icmp ule i64 %n_wl, 16384
  %k_wl_a = and i1 %k_wl0, %k_wl1
  %k_wl_b = and i1 %k_wl2, %k_wl3
  %k_wl = and i1 %k_wl_a, %k_wl_b

  %k_g1_0 = and i1 %k_dsc, %k_jac
  %k_g1_1 = and i1 %k_th, %k_ph
  %k_g1_2 = and i1 %k_g1_0, %k_g1_1
  %k_g1 = and i1 %k_g1_2, %k_wl
  br i1 %k_g1, label %val_g2, label %ret_null

val_g2:
  ; ndf: ndim=2, dtype=10, shape[0..1] in [2, 16384]
  %ndf_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_ndf, i64 0, i32 1
  %ndf_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_ndf, i64 0, i32 2
  %ndf_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_ndf, i64 0, i32 4, i64 0
  %ndf_s1_p = getelementptr %struct.TensorFieldInfo, ptr %p_ndf, i64 0, i32 4, i64 1
  %ndf_nd = load i32, ptr %ndf_nd_p, align 4
  %ndf_dt = load i32, ptr %ndf_dt_p, align 4
  %ndf_y = load i64, ptr %ndf_s0_p, align 8
  %ndf_x = load i64, ptr %ndf_s1_p, align 8
  %k_n0 = icmp eq i32 %ndf_nd, 2
  %k_n1 = icmp eq i32 %ndf_dt, 10
  %k_n2 = icmp uge i64 %ndf_y, 2
  %k_n3 = icmp ule i64 %ndf_y, 16384
  %k_n4 = icmp uge i64 %ndf_x, 2
  %k_n5 = icmp ule i64 %ndf_x, 16384
  %kn_a = and i1 %k_n0, %k_n1
  %kn_b = and i1 %k_n2, %k_n3
  %kn_c = and i1 %k_n4, %k_n5
  %kn_ab = and i1 %kn_a, %kn_b
  %k_ndf = and i1 %kn_ab, %kn_c

  ; sigma: ndim=2, dtype=10, shape[0..1] in [2, 16384]
  %sig_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_sig, i64 0, i32 1
  %sig_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_sig, i64 0, i32 2
  %sig_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_sig, i64 0, i32 4, i64 0
  %sig_s1_p = getelementptr %struct.TensorFieldInfo, ptr %p_sig, i64 0, i32 4, i64 1
  %sig_nd = load i32, ptr %sig_nd_p, align 4
  %sig_dt = load i32, ptr %sig_dt_p, align 4
  %sig_y = load i64, ptr %sig_s0_p, align 8
  %sig_x = load i64, ptr %sig_s1_p, align 8
  %k_s0 = icmp eq i32 %sig_nd, 2
  %k_s1 = icmp eq i32 %sig_dt, 10
  %k_s2 = icmp uge i64 %sig_y, 2
  %k_s3 = icmp ule i64 %sig_y, 16384
  %k_s4 = icmp uge i64 %sig_x, 2
  %k_s5 = icmp ule i64 %sig_x, 16384
  %ks_a = and i1 %k_s0, %k_s1
  %ks_b = and i1 %k_s2, %k_s3
  %ks_c = and i1 %k_s4, %k_s5
  %ks_ab = and i1 %ks_a, %ks_b
  %k_sig = and i1 %ks_ab, %ks_c

  ; vndf: ndim=4, dtype=10, shape[0]==n_phi, shape[1]==n_theta, shape[2..3] in [2, 4096]
  %vn_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_vn, i64 0, i32 1
  %vn_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_vn, i64 0, i32 2
  %vn_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_vn, i64 0, i32 4, i64 0
  %vn_s1_p = getelementptr %struct.TensorFieldInfo, ptr %p_vn, i64 0, i32 4, i64 1
  %vn_s2_p = getelementptr %struct.TensorFieldInfo, ptr %p_vn, i64 0, i32 4, i64 2
  %vn_s3_p = getelementptr %struct.TensorFieldInfo, ptr %p_vn, i64 0, i32 4, i64 3
  %vn_nd = load i32, ptr %vn_nd_p, align 4
  %vn_dt = load i32, ptr %vn_dt_p, align 4
  %vn_0 = load i64, ptr %vn_s0_p, align 8
  %vn_1 = load i64, ptr %vn_s1_p, align 8
  %vn_y = load i64, ptr %vn_s2_p, align 8
  %vn_x = load i64, ptr %vn_s3_p, align 8
  %kv0 = icmp eq i32 %vn_nd, 4
  %kv1 = icmp eq i32 %vn_dt, 10
  %kv2 = icmp eq i64 %vn_0, %n_phi
  %kv3 = icmp eq i64 %vn_1, %n_theta
  %kv4 = icmp uge i64 %vn_y, 2
  %kv5 = icmp ule i64 %vn_y, 4096
  %kv6 = icmp uge i64 %vn_x, 2
  %kv7 = icmp ule i64 %vn_x, 4096
  %kv_a = and i1 %kv0, %kv1
  %kv_b = and i1 %kv2, %kv3
  %kv_c = and i1 %kv4, %kv5
  %kv_d = and i1 %kv6, %kv7
  %kv_ab = and i1 %kv_a, %kv_b
  %kv_cd = and i1 %kv_c, %kv_d
  %k_vn = and i1 %kv_ab, %kv_cd

  %kg2_0 = and i1 %k_ndf, %k_sig
  %kg2 = and i1 %kg2_0, %k_vn
  br i1 %kg2, label %val_g3, label %ret_null

val_g3:
  ; luminance: ndim=4, dtype=10, shape[0]==n_phi, shape[1]==n_theta, shape[2]==shape[3] in [2, 4096]
  %lm_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_lum, i64 0, i32 1
  %lm_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_lum, i64 0, i32 2
  %lm_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_lum, i64 0, i32 4, i64 0
  %lm_s1_p = getelementptr %struct.TensorFieldInfo, ptr %p_lum, i64 0, i32 4, i64 1
  %lm_s2_p = getelementptr %struct.TensorFieldInfo, ptr %p_lum, i64 0, i32 4, i64 2
  %lm_s3_p = getelementptr %struct.TensorFieldInfo, ptr %p_lum, i64 0, i32 4, i64 3
  %lm_nd = load i32, ptr %lm_nd_p, align 4
  %lm_dt = load i32, ptr %lm_dt_p, align 4
  %lm_0 = load i64, ptr %lm_s0_p, align 8
  %lm_1 = load i64, ptr %lm_s1_p, align 8
  %lm_y = load i64, ptr %lm_s2_p, align 8
  %lm_x = load i64, ptr %lm_s3_p, align 8
  %kl0 = icmp eq i32 %lm_nd, 4
  %kl1 = icmp eq i32 %lm_dt, 10
  %kl2 = icmp eq i64 %lm_0, %n_phi
  %kl3 = icmp eq i64 %lm_1, %n_theta
  %kl4 = icmp eq i64 %lm_y, %lm_x
  %kl5 = icmp uge i64 %lm_y, 2
  %kl6 = icmp ule i64 %lm_y, 4096
  %kl_a = and i1 %kl0, %kl1
  %kl_b = and i1 %kl2, %kl3
  %kl_c = and i1 %kl4, %kl5
  %kl_ab = and i1 %kl_a, %kl_b
  %kl_cd = and i1 %kl_c, %kl6
  %k_lm = and i1 %kl_ab, %kl_cd

  ; spectra: ndim=5, dtype=10, shape[0..2]==(n_phi,n_theta,n_wl), shape[3]==lm_y, shape[4]==lm_x
  %sp_nd_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 1
  %sp_dt_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 2
  %sp_s0_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 4, i64 0
  %sp_s1_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 4, i64 1
  %sp_s2_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 4, i64 2
  %sp_s3_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 4, i64 3
  %sp_s4_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 4, i64 4
  %sp_nd = load i32, ptr %sp_nd_p, align 4
  %sp_dt = load i32, ptr %sp_dt_p, align 4
  %sp_0 = load i64, ptr %sp_s0_p, align 8
  %sp_1 = load i64, ptr %sp_s1_p, align 8
  %sp_2 = load i64, ptr %sp_s2_p, align 8
  %sp_y = load i64, ptr %sp_s3_p, align 8
  %sp_x = load i64, ptr %sp_s4_p, align 8
  %kp0 = icmp eq i32 %sp_nd, 5
  %kp1 = icmp eq i32 %sp_dt, 10
  %kp2 = icmp eq i64 %sp_0, %n_phi
  %kp3 = icmp eq i64 %sp_1, %n_theta
  %kp4 = icmp eq i64 %sp_2, %n_wl
  %kp5 = icmp eq i64 %sp_y, %lm_y
  %kp6 = icmp eq i64 %sp_x, %lm_x
  %kp_a = and i1 %kp0, %kp1
  %kp_b = and i1 %kp2, %kp3
  %kp_c = and i1 %kp4, %kp5
  %kp_ab = and i1 %kp_a, %kp_b
  %kp_cd = and i1 %kp_c, %kp6
  %k_sp = and i1 %kp_ab, %kp_cd

  ; Guard total element counts fit comfortably in i32 (<= 268435456)
  %sl_2 = mul i64 %n_phi, %n_theta
  %sl_3 = mul i64 %sl_2, %n_wl
  %vn_tot = mul i64 %sl_2, %vn_y
  %vn_tot2 = mul i64 %vn_tot, %vn_x
  %sp_tot = mul i64 %sl_3, %sp_y
  %sp_tot2 = mul i64 %sp_tot, %sp_x
  %k_cap0 = icmp ule i64 %vn_tot2, 268435456
  %k_cap1 = icmp ule i64 %sp_tot2, 268435456
  %k_cap = and i1 %k_cap0, %k_cap1

  %kg3_0 = and i1 %k_lm, %k_sp
  %kg3 = and i1 %kg3_0, %k_cap
  br i1 %kg3, label %chk_iso, label %ret_null

chk_iso:
  %is_iso_b = icmp ule i64 %n_phi, 2
  %is_iso = zext i1 %is_iso_b to i32
  %ph_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_ph, i64 0, i32 3
  %ph_off = load i64, ptr %ph_off_p, align 8
  br i1 %is_iso_b, label %alloc_rgl, label %chk_red

chk_red:
  ; Anisotropic: verify reduction == 1 (phi_i spans 2*Pi)
  %ph_src0 = getelementptr i8, ptr %buf, i64 %ph_off
  %ph_last_i = sub i64 %n_phi, 1
  %ph_last_b = shl i64 %ph_last_i, 2
  %ph_src1 = getelementptr i8, ptr %ph_src0, i64 %ph_last_b
  %ph0_v = load float, ptr %ph_src0, align 1
  %ph1_v = load float, ptr %ph_src1, align 1
  %ph_span = fsub float %ph1_v, %ph0_v
  %span_pos = fcmp ogt float %ph_span, 0.0
  %red_f = fdiv float 0x401921FB60000000, %ph_span ; 2*Pi / span
  %red_d = fsub float %red_f, 1.0
  %red_ad = call float @llvm.fabs.f32(float %red_d)
  %red_ok = fcmp olt float %red_ad, 0.5
  %aniso_ok = and i1 %span_pos, %red_ok
  br i1 %aniso_ok, label %alloc_rgl, label %ret_null

alloc_rgl:
  %rsz_p = getelementptr %struct.RglBsdfData, ptr null, i64 1
  %rsz = ptrtoint ptr %rsz_p to i64
  %rgl = call ptr @lml_alloc_zero(i64 %rsz)
  %rgl_ok = icmp ne ptr %rgl, null
  br i1 %rgl_ok, label %copy_params, label %ret_null

copy_params:
  %n_phi32 = trunc i64 %n_phi to i32
  %n_th32 = trunc i64 %n_theta to i32
  %n_wl32 = trunc i64 %n_wl to i32

  %r0 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 0
  %r1 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 1
  %r2 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 2
  %r3 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 3
  store i32 %is_iso, ptr %r0, align 4
  store i32 %n_phi32, ptr %r1, align 4
  store i32 %n_th32, ptr %r2, align 4
  store i32 %n_wl32, ptr %r3, align 4

  %ph_bytes = mul i64 %n_phi, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %th_bytes = mul i64 %n_theta, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %wl_bytes = mul i64 %n_wl, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %phi_arr = call ptr @lml_alloc_zero(i64 %ph_bytes)
  %th_arr = call ptr @lml_alloc_zero(i64 %th_bytes)
  %wl_arr = call ptr @lml_alloc_zero(i64 %wl_bytes)

  %r4 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 4
  %r5 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 5
  %r6 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 6
  store ptr %phi_arr, ptr %r4, align 8
  store ptr %th_arr, ptr %r5, align 8
  store ptr %wl_arr, ptr %r6, align 8

  %pa_ok0 = icmp ne ptr %phi_arr, null
  %pa_ok1 = icmp ne ptr %th_arr, null
  %pa_ok2 = icmp ne ptr %wl_arr, null
  %pa_ok01 = and i1 %pa_ok0, %pa_ok1
  %pa_ok = and i1 %pa_ok01, %pa_ok2
  br i1 %pa_ok, label %build_tables, label %fail_rgl

build_tables:
  %th_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_th, i64 0, i32 3
  %wl_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_wl, i64 0, i32 3
  %ndf_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_ndf, i64 0, i32 3
  %sig_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_sig, i64 0, i32 3
  %vn_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_vn, i64 0, i32 3
  %lm_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_lum, i64 0, i32 3
  %sp_off_p = getelementptr %struct.TensorFieldInfo, ptr %p_spc, i64 0, i32 3

  %th_off = load i64, ptr %th_off_p, align 8
  %wl_off = load i64, ptr %wl_off_p, align 8
  %ndf_off = load i64, ptr %ndf_off_p, align 8
  %sig_off = load i64, ptr %sig_off_p, align 8
  %vn_off = load i64, ptr %vn_off_p, align 8
  %lm_off = load i64, ptr %lm_off_p, align 8
  %sp_off = load i64, ptr %sp_off_p, align 8

  %src_ph = getelementptr i8, ptr %buf, i64 %ph_off
  %src_th = getelementptr i8, ptr %buf, i64 %th_off
  %src_wl = getelementptr i8, ptr %buf, i64 %wl_off
  call void @llvm.memcpy.p0.p0.i64(ptr %phi_arr, ptr %src_ph, i64 %ph_bytes, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %th_arr, ptr %src_th, i64 %th_bytes, i1 false)
  call void @llvm.memcpy.p0.p0.i64(ptr %wl_arr, ptr %src_wl, i64 %wl_bytes, i1 false)

  ; Detect uniform phi_i / theta_i grids once at load time for O(1) param lookup
  %phi_u = call i32 @pl2d_check_uniform(ptr %phi_arr, i32 %n_phi32, ptr %pu_v0, ptr %pu_idv)
  %th_u = call i32 @pl2d_check_uniform(ptr %th_arr, i32 %n_th32, ptr %tu_v0, ptr %tu_idv)
  %pv0_val = load float, ptr %pu_v0, align 4
  %pidv_val = load float, ptr %pu_idv, align 4
  %tv0_val = load float, ptr %tu_v0, align 4
  %tidv_val = load float, ptr %tu_idv, align 4
  %r12 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 12
  %r13 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 13
  %r14 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 14
  %r15 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 15
  %r16 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 16
  %r17 = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 17
  store i32 %phi_u, ptr %r12, align 4
  store float %pv0_val, ptr %r13, align 4
  store float %pidv_val, ptr %r14, align 4
  store i32 %th_u, ptr %r15, align 4
  store float %tv0_val, ptr %r16, align 4
  store float %tidv_val, ptr %r17, align 4

  %src_ndf = getelementptr i8, ptr %buf, i64 %ndf_off
  %src_sig = getelementptr i8, ptr %buf, i64 %sig_off
  %src_vn = getelementptr i8, ptr %buf, i64 %vn_off
  %src_lm = getelementptr i8, ptr %buf, i64 %lm_off
  %src_sp = getelementptr i8, ptr %buf, i64 %sp_off

  %pl_ndf = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 7
  %pl_sig = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 8
  %pl_vn = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 9
  %pl_lm = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 10
  %pl_sp = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 11

  %ndf_x32 = trunc i64 %ndf_x to i32
  %ndf_y32 = trunc i64 %ndf_y to i32
  %sig_x32 = trunc i64 %sig_x to i32
  %sig_y32 = trunc i64 %sig_y to i32
  %vn_x32 = trunc i64 %vn_x to i32
  %vn_y32 = trunc i64 %vn_y to i32
  %lm_x32 = trunc i64 %lm_x to i32
  %lm_y32 = trunc i64 %lm_y to i32
  %sp_x32 = trunc i64 %sp_x to i32
  %sp_y32 = trunc i64 %sp_y to i32

  %ok_ndf = call i32 @pl2d_init_raw(ptr %pl_ndf, ptr %src_ndf, i32 %ndf_x32, i32 %ndf_y32, i32 1, i32 1, i32 1, ptr null, ptr null, ptr null)
  %ok_sig = call i32 @pl2d_init_raw(ptr %pl_sig, ptr %src_sig, i32 %sig_x32, i32 %sig_y32, i32 1, i32 1, i32 1, ptr null, ptr null, ptr null)
  %ok_vn = call i32 @pl2d_init_cdf(ptr %pl_vn, ptr %src_vn, i32 %vn_x32, i32 %vn_y32, i32 %n_phi32, i32 %n_th32, ptr %phi_arr, ptr %th_arr)
  %ok_lm = call i32 @pl2d_init_cdf(ptr %pl_lm, ptr %src_lm, i32 %lm_x32, i32 %lm_y32, i32 %n_phi32, i32 %n_th32, ptr %phi_arr, ptr %th_arr)
  %ok_sp = call i32 @pl2d_init_raw(ptr %pl_sp, ptr %src_sp, i32 %sp_x32, i32 %sp_y32, i32 %n_phi32, i32 %n_th32, i32 %n_wl32, ptr %phi_arr, ptr %th_arr, ptr %wl_arr)

  %b_ndf = icmp ne i32 %ok_ndf, 0
  %b_sig = icmp ne i32 %ok_sig, 0
  %b_vn = icmp ne i32 %ok_vn, 0
  %b_lm = icmp ne i32 %ok_lm, 0
  %b_sp = icmp ne i32 %ok_sp, 0
  %b01 = and i1 %b_ndf, %b_sig
  %b23 = and i1 %b_vn, %b_lm
  %b0123 = and i1 %b01, %b23
  %b_all = and i1 %b0123, %b_sp
  br i1 %b_all, label %ret_rgl, label %fail_rgl

ret_rgl:
  ret ptr %rgl
fail_rgl:
  call void @rgl_free(ptr %rgl)
  ret ptr null
ret_null:
  ret ptr null
}

; ============================================================================
; PiecewiseLinear2D Runtime Evaluation, Sampling, and Inversion
; (Dim=2 contiguous [phi][theta][y][x]; Dim=3 transposed [phi][y][x][wl][theta] + O(1) uniform grid + branchless cmov BS)
; ============================================================================

define internal %struct.ParamWeight @pl2d_param_lookup_fast(ptr captures(none) %vals, i32 %sz, i32 %is_unif, float %v0, float %inv_dv, float %param) nounwind memory(read) alwaysinline {
entry:
  %is1 = icmp sle i32 %sz, 1
  br i1 %is1, label %ret_one, label %chk_unif
ret_one:
  %r0 = insertvalue %struct.ParamWeight undef, i32 0, 0
  %r1 = insertvalue %struct.ParamWeight %r0, float 1.0, 1
  %r2 = insertvalue %struct.ParamWeight %r1, float 0.0, 2
  ret %struct.ParamWeight %r2
chk_unif:
  %u_ok = icmp ne i32 %is_unif, 0
  br i1 %u_ok, label %fast_unif, label %search
fast_unif:
  %nm1 = sub i32 %sz, 1
  %nm2 = sub i32 %sz, 2
  %nm1_f = sitofp i32 %nm1 to float
  %diff_u = fsub float %param, %v0
  %t_raw_u = fmul float %diff_u, %inv_dv
  %t_cl_u = call float @bss_clamp_nan(float %t_raw_u, float 0.0, float %nm1_f)
  %idx0_u = fptosi float %t_cl_u to i32
  %lt0_u = icmp slt i32 %idx0_u, 0
  %idx1_u = select i1 %lt0_u, i32 0, i32 %idx0_u
  %gt_u = icmp sgt i32 %idx1_u, %nm2
  %idx_u = select i1 %gt_u, i32 %nm2, i32 %idx1_u
  %idx_uf = sitofp i32 %idx_u to float
  %w1_raw_u = fsub float %t_raw_u, %idx_uf
  %w1_u = call float @bss_clamp_nan(float %w1_raw_u, float 0.0, float 1.0)
  %w0_u = fsub float 1.0, %w1_u
  %u0 = insertvalue %struct.ParamWeight undef, i32 %idx_u, 0
  %u1 = insertvalue %struct.ParamWeight %u0, float %w0_u, 1
  %u2 = insertvalue %struct.ParamWeight %u1, float %w1_u, 2
  ret %struct.ParamWeight %u2
search:
  %idx = call i32 @pbrt_find_interval_f32(ptr %vals, i32 %sz, float %param)
  %idx64 = sext i32 %idx to i64
  %idx1 = add i64 %idx64, 1
  %p0_p = getelementptr float, ptr %vals, i64 %idx64
  %p1_p = getelementptr float, ptr %vals, i64 %idx1
  %p0 = load float, ptr %p0_p, align 4
  %p1 = load float, ptr %p1_p, align 4
  %dp = fsub float %p1, %p0
  %dp_ok = fcmp one float %dp, 0.0
  %num = fsub float %param, %p0
  %t_raw = fdiv float %num, %dp
  %t_sel = select i1 %dp_ok, float %t_raw, float 0.0
  %w1 = call float @bss_clamp_nan(float %t_sel, float 0.0, float 1.0)
  %w0 = fsub float 1.0, %w1
  %s0 = insertvalue %struct.ParamWeight undef, i32 %idx, 0
  %s1 = insertvalue %struct.ParamWeight %s0, float %w0, 1
  %s2 = insertvalue %struct.ParamWeight %s1, float %w1, 2
  ret %struct.ParamWeight %s2
}

; Branchless transposed lookup for theta_i innermost (d_th = 1 if n_theta > 1 else 0)
define internal float @pl2d_lookup2_iso(ptr captures(none) %arr, i64 %base, i64 %d_th, float %w10, float %w11) nounwind memory(read) alwaysinline {
entry:
  %p0 = getelementptr inbounds float, ptr %arr, i64 %base
  %b1 = add nsw i64 %base, %d_th
  %p1 = getelementptr inbounds float, ptr %arr, i64 %b1
  %v0 = load float, ptr %p0, align 4
  %v1 = load float, ptr %p1, align 4
  %t1 = fmul float %v1, %w11
  %res = call float @llvm.fmuladd.f32(float %v0, float %w10, float %t1)
  ret float %res
}

define internal float @pl2d_lookup2_aniso(ptr captures(none) %arr, i64 %base, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11) nounwind memory(read) alwaysinline {
entry:
  %a0 = call float @pl2d_lookup2_iso(ptr %arr, i64 %base, i64 %d_th, float %w10, float %w11)
  %base_p1 = add nsw i64 %base, %phi_stride
  %a1 = call float @pl2d_lookup2_iso(ptr %arr, i64 %base_p1, i64 %d_th, float %w10, float %w11)
  %t1 = fmul float %a1, %w01
  %res = call float @llvm.fmuladd.f32(float %a0, float %w00, float %t1)
  ret float %res
}

define internal float @pl2d_lookup2_t(ptr captures(none) %arr, i64 %base, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11) nounwind memory(read) alwaysinline {
entry:
  br i1 %is_aniso, label %aniso, label %iso
iso:
  %vi = call float @pl2d_lookup2_iso(ptr %arr, i64 %base, i64 %d_th, float %w10, float %w11)
  ret float %vi
aniso:
  %va = call float @pl2d_lookup2_aniso(ptr %arr, i64 %base, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  ret float %va
}

define internal float @pl2d_lookup3_iso(ptr captures(none) %arr, i64 %base, i64 %d_wl, i64 %d_th, float %w10, float %w11, float %w20, float %w21) nounwind memory(read) alwaysinline {
entry:
  %va = call float @pl2d_lookup2_iso(ptr %arr, i64 %base, i64 %d_th, float %w10, float %w11)
  %b1 = add nsw i64 %base, %d_wl
  %vb = call float @pl2d_lookup2_iso(ptr %arr, i64 %b1, i64 %d_th, float %w10, float %w11)
  %t1 = fmul float %vb, %w21
  %res = call float @llvm.fmuladd.f32(float %va, float %w20, float %t1)
  ret float %res
}

define internal float @pl2d_lookup3_aniso(ptr captures(none) %arr, i64 %base, i64 %phi_stride, i64 %d_wl, i64 %d_th, float %w00, float %w01, float %w10, float %w11, float %w20, float %w21) nounwind memory(read) alwaysinline {
entry:
  %va = call float @pl2d_lookup2_aniso(ptr %arr, i64 %base, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %b1 = add nsw i64 %base, %d_wl
  %vb = call float @pl2d_lookup2_aniso(ptr %arr, i64 %b1, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %t1 = fmul float %vb, %w21
  %res = call float @llvm.fmuladd.f32(float %va, float %w20, float %t1)
  ret float %res
}

; PiecewiseLinear2D<0>::Evaluate (for ndf, sigma)
define internal float @pl2d_eval0(ptr captures(none) %pl, %struct.Vec2f %pos) nounwind memory(read) {
entry:
  %p0 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 0
  %p1 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 1
  %p4 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 4
  %p5 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 5
  %p17 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17
  %xs = load i32, ptr %p0, align 4
  %ys = load i32, ptr %p1, align 4
  %ipx = load float, ptr %p4, align 4
  %ipy = load float, ptr %p5, align 4
  %data = load ptr, ptr %p17, align 8

  %rx = extractvalue %struct.Vec2f %pos, 0
  %ry = extractvalue %struct.Vec2f %pos, 1
  %cx = call float @bss_clamp_nan(float %rx, float 0.0, float 1.0)
  %cy = call float @bss_clamp_nan(float %ry, float 0.0, float 1.0)
  %sx = fmul float %cx, %ipx
  %sy = fmul float %cy, %ipy
  %ox0 = fptosi float %sx to i32
  %oy0 = fptosi float %sy to i32
  %xm2 = sub i32 %xs, 2
  %ym2 = sub i32 %ys, 2
  %ox_lt0 = icmp slt i32 %ox0, 0
  %ox1 = select i1 %ox_lt0, i32 0, i32 %ox0
  %ox_gt = icmp sgt i32 %ox1, %xm2
  %ox = select i1 %ox_gt, i32 %xm2, i32 %ox1
  %oy_lt0 = icmp slt i32 %oy0, 0
  %oy1 = select i1 %oy_lt0, i32 0, i32 %oy0
  %oy_gt = icmp sgt i32 %oy1, %ym2
  %oy = select i1 %oy_gt, i32 %ym2, i32 %oy1

  %oxf = sitofp i32 %ox to float
  %oyf = sitofp i32 %oy to float
  %w1x_r = fsub float %sx, %oxf
  %w1y_r = fsub float %sy, %oyf
  %w1x = call float @bss_clamp_nan(float %w1x_r, float 0.0, float 1.0)
  %w1y = call float @bss_clamp_nan(float %w1y_r, float 0.0, float 1.0)
  %w0x = fsub float 1.0, %w1x
  %w0y = fsub float 1.0, %w1y

  %xs64 = sext i32 %xs to i64
  %ox64 = sext i32 %ox to i64
  %oy64 = sext i32 %oy to i64
  %ry_off = mul i64 %oy64, %xs64
  %idx = add i64 %ry_off, %ox64
  %idx10 = add i64 %idx, 1
  %idx01 = add i64 %idx, %xs64
  %idx11 = add i64 %idx01, 1

  %q00 = getelementptr float, ptr %data, i64 %idx
  %q10 = getelementptr float, ptr %data, i64 %idx10
  %q01 = getelementptr float, ptr %data, i64 %idx01
  %q11 = getelementptr float, ptr %data, i64 %idx11
  %v00 = load float, ptr %q00, align 4
  %v10 = load float, ptr %q10, align 4
  %v01 = load float, ptr %q01, align 4
  %v11 = load float, ptr %q11, align 4

  %t10 = fmul float %w1x, %v10
  %r0 = call float @llvm.fmuladd.f32(float %w0x, float %v00, float %t10)
  %t11 = fmul float %w1x, %v11
  %r1 = call float @llvm.fmuladd.f32(float %w0x, float %v01, float %t11)
  %tr1 = fmul float %w1y, %r1
  %res = call float @llvm.fmuladd.f32(float %w0y, float %r0, float %tr1)
  ret float %res
}

; PiecewiseLinear2D<2>::Evaluate with precomputed (pw0, pw1) on contiguous [phi][theta][y][x]
define internal float @pl2d_eval2_pw(ptr %pl, %struct.Vec2f %pos, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1) nounwind memory(read) {
entry:
  %p0 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 0
  %p1 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 1
  %p4 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 4
  %p5 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 5
  %p6 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 6
  %p7 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 7
  %p8 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 8
  %p9 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 9
  %p17 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17

  %xs = load i32, ptr %p0, align 4
  %ys = load i32, ptr %p1, align 4
  %ipx = load float, ptr %p4, align 4
  %ipy = load float, ptr %p5, align 4
  %esc = load float, ptr %p6, align 4
  %sl_sz = load i32, ptr %p7, align 4
  %n0 = load i32, ptr %p8, align 4
  %n1 = load i32, ptr %p9, align 4
  %data = load ptr, ptr %p17, align 8

  %idx0 = extractvalue %struct.ParamWeight %pw0, 0
  %w00 = extractvalue %struct.ParamWeight %pw0, 1
  %w01 = extractvalue %struct.ParamWeight %pw0, 2
  %idx1 = extractvalue %struct.ParamWeight %pw1, 0
  %w10 = extractvalue %struct.ParamWeight %pw1, 1
  %w11 = extractvalue %struct.ParamWeight %pw1, 2

  %rx = extractvalue %struct.Vec2f %pos, 0
  %ry = extractvalue %struct.Vec2f %pos, 1
  %cx = call float @bss_clamp_nan(float %rx, float 0.0, float 1.0)
  %cy = call float @bss_clamp_nan(float %ry, float 0.0, float 1.0)
  %sx = fmul float %cx, %ipx
  %sy = fmul float %cy, %ipy
  %ox0 = fptosi float %sx to i32
  %oy0 = fptosi float %sy to i32
  %xm2 = sub i32 %xs, 2
  %ym2 = sub i32 %ys, 2
  %ox_lt0 = icmp slt i32 %ox0, 0
  %ox1 = select i1 %ox_lt0, i32 0, i32 %ox0
  %ox_gt = icmp sgt i32 %ox1, %xm2
  %ox = select i1 %ox_gt, i32 %xm2, i32 %ox1
  %oy_lt0 = icmp slt i32 %oy0, 0
  %oy1 = select i1 %oy_lt0, i32 0, i32 %oy0
  %oy_gt = icmp sgt i32 %oy1, %ym2
  %oy = select i1 %oy_gt, i32 %ym2, i32 %oy1

  %oxf = sitofp i32 %ox to float
  %oyf = sitofp i32 %oy to float
  %w1x_r = fsub float %sx, %oxf
  %w1y_r = fsub float %sy, %oyf
  %w1x = call float @bss_clamp_nan(float %w1x_r, float 0.0, float 1.0)
  %w1y = call float @bss_clamp_nan(float %w1y_r, float 0.0, float 1.0)
  %w0x = fsub float 1.0, %w1x
  %w0y = fsub float 1.0, %w1y

  %xs64 = sext i32 %xs to i64
  %sl_sz64 = sext i32 %sl_sz to i64
  %nth64 = sext i32 %n1 to i64
  %ox64 = sext i32 %ox to i64
  %oy64 = sext i32 %oy to i64
  %idx0_64 = sext i32 %idx0 to i64
  %idx1_64 = sext i32 %idx1 to i64

  %gt1 = icmp sgt i32 %n1, 1
  %d_th = select i1 %gt1, i64 %sl_sz64, i64 0
  %is_aniso = icmp sgt i32 %n0, 1
  %phi_stride = mul i64 %sl_sz64, %nth64
  %p0_raw = mul i64 %idx0_64, %phi_stride
  %p0_off = select i1 %is_aniso, i64 %p0_raw, i64 0
  %p1_off = mul i64 %idx1_64, %d_th
  %d_base = add i64 %p0_off, %p1_off

  %row_off = mul i64 %oy64, %xs64
  %b0 = add i64 %d_base, %row_off
  %idx = add i64 %b0, %ox64
  %idx10 = add i64 %idx, 1
  %idx01 = add i64 %idx, %xs64
  %idx11 = add i64 %idx01, 1
  br i1 %is_aniso, label %do_aniso, label %do_iso

do_iso:
  %vi00 = call float @pl2d_lookup2_iso(ptr %data, i64 %idx, i64 %d_th, float %w10, float %w11)
  %vi10 = call float @pl2d_lookup2_iso(ptr %data, i64 %idx10, i64 %d_th, float %w10, float %w11)
  %vi01 = call float @pl2d_lookup2_iso(ptr %data, i64 %idx01, i64 %d_th, float %w10, float %w11)
  %vi11 = call float @pl2d_lookup2_iso(ptr %data, i64 %idx11, i64 %d_th, float %w10, float %w11)
  br label %blend

do_aniso:
  %va00 = call float @pl2d_lookup2_aniso(ptr %data, i64 %idx, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %va10 = call float @pl2d_lookup2_aniso(ptr %data, i64 %idx10, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %va01 = call float @pl2d_lookup2_aniso(ptr %data, i64 %idx01, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %va11 = call float @pl2d_lookup2_aniso(ptr %data, i64 %idx11, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  br label %blend

blend:
  %v00 = phi float [ %vi00, %do_iso ], [ %va00, %do_aniso ]
  %v10 = phi float [ %vi10, %do_iso ], [ %va10, %do_aniso ]
  %v01 = phi float [ %vi01, %do_iso ], [ %va01, %do_aniso ]
  %v11 = phi float [ %vi11, %do_iso ], [ %va11, %do_aniso ]
  %t10 = fmul float %w1x, %v10
  %r0 = call float @llvm.fmuladd.f32(float %w0x, float %v00, float %t10)
  %t11 = fmul float %w1x, %v11
  %r1 = call float @llvm.fmuladd.f32(float %w0x, float %v01, float %t11)
  %tr1 = fmul float %w1y, %r1
  %raw = call float @llvm.fmuladd.f32(float %w0y, float %r0, float %tr1)
  %res = fmul float %raw, %esc
  ret float %res
}

; PiecewiseLinear2D<3>::Evaluate across 4 wavelengths on transposed [phi][y][x][wl][theta]
; Uses O(1) uniform wavelength index lookup (PL2D.20..22) and shared (pw0, pw1)
define internal <4 x float> @pl2d_eval3_spec4_pw(ptr %pl, %struct.Vec2f %pos, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1, <4 x float> %lams) nounwind memory(read) {
entry:
  %p0 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 0
  %p1 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 1
  %p4 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 4
  %p5 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 5
  %p7 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 7
  %p8 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 8
  %p9 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 9
  %p10 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 10
  %p16 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 16
  %p17 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17
  %p20 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 20
  %p21 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 21
  %p22 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 22

  %xs = load i32, ptr %p0, align 4
  %ys = load i32, ptr %p1, align 4
  %ipx = load float, ptr %p4, align 4
  %ipy = load float, ptr %p5, align 4
  %sl_sz = load i32, ptr %p7, align 4
  %n0 = load i32, ptr %p8, align 4
  %n1 = load i32, ptr %p9, align 4
  %n2 = load i32, ptr %p10, align 4
  %pv2 = load ptr, ptr %p16, align 8
  %data = load ptr, ptr %p17, align 8
  %p2_u = load i32, ptr %p20, align 4
  %p2_v0 = load float, ptr %p21, align 4
  %p2_idv = load float, ptr %p22, align 4

  %idx0 = extractvalue %struct.ParamWeight %pw0, 0
  %w00 = extractvalue %struct.ParamWeight %pw0, 1
  %w01 = extractvalue %struct.ParamWeight %pw0, 2
  %idx1 = extractvalue %struct.ParamWeight %pw1, 0
  %w10 = extractvalue %struct.ParamWeight %pw1, 1
  %w11 = extractvalue %struct.ParamWeight %pw1, 2

  %rx = extractvalue %struct.Vec2f %pos, 0
  %ry = extractvalue %struct.Vec2f %pos, 1
  %cx = call float @bss_clamp_nan(float %rx, float 0.0, float 1.0)
  %cy = call float @bss_clamp_nan(float %ry, float 0.0, float 1.0)
  %sx = fmul float %cx, %ipx
  %sy = fmul float %cy, %ipy
  %ox0 = fptosi float %sx to i32
  %oy0 = fptosi float %sy to i32
  %xm2 = sub i32 %xs, 2
  %ym2 = sub i32 %ys, 2
  %ox_lt0 = icmp slt i32 %ox0, 0
  %ox1 = select i1 %ox_lt0, i32 0, i32 %ox0
  %ox_gt = icmp sgt i32 %ox1, %xm2
  %ox = select i1 %ox_gt, i32 %xm2, i32 %ox1
  %oy_lt0 = icmp slt i32 %oy0, 0
  %oy1 = select i1 %oy_lt0, i32 0, i32 %oy0
  %oy_gt = icmp sgt i32 %oy1, %ym2
  %oy = select i1 %oy_gt, i32 %ym2, i32 %oy1

  %oxf = sitofp i32 %ox to float
  %oyf = sitofp i32 %oy to float
  %w1x_r = fsub float %sx, %oxf
  %w1y_r = fsub float %sy, %oyf
  %w1x = call float @bss_clamp_nan(float %w1x_r, float 0.0, float 1.0)
  %w1y = call float @bss_clamp_nan(float %w1y_r, float 0.0, float 1.0)
  %w0x = fsub float 1.0, %w1x
  %w0y = fsub float 1.0, %w1y

  %xs64 = sext i32 %xs to i64
  %sl_sz64 = sext i32 %sl_sz to i64
  %nth64 = sext i32 %n1 to i64
  %nwl64 = sext i32 %n2 to i64
  %ox64 = sext i32 %ox to i64
  %oy64 = sext i32 %oy to i64
  %idx0_64 = sext i32 %idx0 to i64
  %idx1_64 = sext i32 %idx1 to i64

  %gt1 = icmp sgt i32 %n1, 1
  %d_th = select i1 %gt1, i64 1, i64 0
  %gt2 = icmp sgt i32 %n2, 1
  %d_wl = select i1 %gt2, i64 %nth64, i64 0
  %is_aniso = icmp sgt i32 %n0, 1

  %cell_stride = mul i64 %nwl64, %nth64
  %y_stride = mul i64 %xs64, %cell_stride
  %phi_stride = mul i64 %sl_sz64, %cell_stride
  %p0_raw = mul i64 %idx0_64, %phi_stride
  %p0_off = select i1 %is_aniso, i64 %p0_raw, i64 0
  %d_base = add i64 %p0_off, %idx1_64

  %row_off = mul i64 %oy64, %y_stride
  %col_off = mul i64 %ox64, %cell_stride
  %b0 = add i64 %d_base, %row_off
  %c00 = add i64 %b0, %col_off
  %c10 = add i64 %c00, %cell_stride
  %c01 = add i64 %c00, %y_stride
  %c11 = add i64 %c01, %cell_stride
  br label %wl_loop

wl_loop:
  %k = phi i32 [ 0, %entry ], [ %k1, %wl_blend ]
  %acc = phi <4 x float> [ zeroinitializer, %entry ], [ %acc1, %wl_blend ]
  %lam = extractelement <4 x float> %lams, i32 %k
  %pw2 = call %struct.ParamWeight @pl2d_param_lookup_fast(ptr %pv2, i32 %n2, i32 %p2_u, float %p2_v0, float %p2_idv, float %lam)
  %idx2 = extractvalue %struct.ParamWeight %pw2, 0
  %w20 = extractvalue %struct.ParamWeight %pw2, 1
  %w21 = extractvalue %struct.ParamWeight %pw2, 2

  %idx2_64 = sext i32 %idx2 to i64
  %wl_off = mul i64 %idx2_64, %nth64
  %i00 = add i64 %c00, %wl_off
  %i10 = add i64 %c10, %wl_off
  %i01 = add i64 %c01, %wl_off
  %i11 = add i64 %c11, %wl_off
  br i1 %is_aniso, label %wl_aniso, label %wl_iso

wl_iso:
  %vi00 = call float @pl2d_lookup3_iso(ptr %data, i64 %i00, i64 %d_wl, i64 %d_th, float %w10, float %w11, float %w20, float %w21)
  %vi10 = call float @pl2d_lookup3_iso(ptr %data, i64 %i10, i64 %d_wl, i64 %d_th, float %w10, float %w11, float %w20, float %w21)
  %vi01 = call float @pl2d_lookup3_iso(ptr %data, i64 %i01, i64 %d_wl, i64 %d_th, float %w10, float %w11, float %w20, float %w21)
  %vi11 = call float @pl2d_lookup3_iso(ptr %data, i64 %i11, i64 %d_wl, i64 %d_th, float %w10, float %w11, float %w20, float %w21)
  br label %wl_blend

wl_aniso:
  %va00 = call float @pl2d_lookup3_aniso(ptr %data, i64 %i00, i64 %phi_stride, i64 %d_wl, i64 %d_th, float %w00, float %w01, float %w10, float %w11, float %w20, float %w21)
  %va10 = call float @pl2d_lookup3_aniso(ptr %data, i64 %i10, i64 %phi_stride, i64 %d_wl, i64 %d_th, float %w00, float %w01, float %w10, float %w11, float %w20, float %w21)
  %va01 = call float @pl2d_lookup3_aniso(ptr %data, i64 %i01, i64 %phi_stride, i64 %d_wl, i64 %d_th, float %w00, float %w01, float %w10, float %w11, float %w20, float %w21)
  %va11 = call float @pl2d_lookup3_aniso(ptr %data, i64 %i11, i64 %phi_stride, i64 %d_wl, i64 %d_th, float %w00, float %w01, float %w10, float %w11, float %w20, float %w21)
  br label %wl_blend

wl_blend:
  %v00 = phi float [ %vi00, %wl_iso ], [ %va00, %wl_aniso ]
  %v10 = phi float [ %vi10, %wl_iso ], [ %va10, %wl_aniso ]
  %v01 = phi float [ %vi01, %wl_iso ], [ %va01, %wl_aniso ]
  %v11 = phi float [ %vi11, %wl_iso ], [ %va11, %wl_aniso ]
  %t10 = fmul float %w1x, %v10
  %r0 = call float @llvm.fmuladd.f32(float %w0x, float %v00, float %t10)
  %t11 = fmul float %w1x, %v11
  %r1 = call float @llvm.fmuladd.f32(float %w0x, float %v01, float %t11)
  %tr1 = fmul float %w1y, %r1
  %val = call float @llvm.fmuladd.f32(float %w0y, float %r0, float %tr1)
  %val_pos = fcmp ogt float %val, 0.0
  %val_fin = fcmp olt float %val, 0x7FF0000000000000
  %val_ok = and i1 %val_pos, %val_fin
  %val_cl = select i1 %val_ok, float %val, float 0.0
  %acc1 = insertelement <4 x float> %acc, float %val_cl, i32 %k
  %k1 = add i32 %k, 1
  %more = icmp slt i32 %k1, 4
  br i1 %more, label %wl_loop, label %done
done:
  ret <4 x float> %acc1
}

; PiecewiseLinear2D<2>::Sample with precomputed (pw0, pw1) on contiguous [phi][theta][y][x] layout
; Branchless row_bs / col_bs (iso/aniso hoisted out of loop; 4-byte contiguous x stride for L1-dense col_bs!)
define internal %struct.PLSample @pl2d_sample2_pw(ptr %pl, %struct.Vec2f %sample_in, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1) nounwind memory(read) {
entry:
  %p0 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 0
  %p1 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 1
  %p2 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 2
  %p3 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 3
  %p6 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 6
  %p7 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 7
  %p8 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 8
  %p9 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 9
  %p17 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17
  %p18 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 18
  %p19 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 19

  %xs = load i32, ptr %p0, align 4
  %ys = load i32, ptr %p1, align 4
  %patch_x = load float, ptr %p2, align 4
  %patch_y = load float, ptr %p3, align 4
  %esc = load float, ptr %p6, align 4
  %sl_sz = load i32, ptr %p7, align 4
  %n0 = load i32, ptr %p8, align 4
  %n1 = load i32, ptr %p9, align 4
  %data = load ptr, ptr %p17, align 8
  %mcdf = load ptr, ptr %p18, align 8
  %ccdf = load ptr, ptr %p19, align 8

  ; Clamp sample to [1 - OneMinusEpsilon, OneMinusEpsilon]
  %ux0 = extractvalue %struct.Vec2f %sample_in, 0
  %uy0 = extractvalue %struct.Vec2f %sample_in, 1
  %sx0 = call float @bss_clamp_nan(float %ux0, float 0x3E70000000000000, float 0x3FEFFFFFE0000000)
  %sy0 = call float @bss_clamp_nan(float %uy0, float 0x3E70000000000000, float 0x3FEFFFFFE0000000)

  %idx0 = extractvalue %struct.ParamWeight %pw0, 0
  %w00 = extractvalue %struct.ParamWeight %pw0, 1
  %w01 = extractvalue %struct.ParamWeight %pw0, 2
  %idx1 = extractvalue %struct.ParamWeight %pw1, 0
  %w10 = extractvalue %struct.ParamWeight %pw1, 1
  %w11 = extractvalue %struct.ParamWeight %pw1, 2

  %xs64 = sext i32 %xs to i64
  %ys64 = sext i32 %ys to i64
  %sl_sz64 = sext i32 %sl_sz to i64
  %nth64 = sext i32 %n1 to i64
  %idx0_64 = sext i32 %idx0 to i64
  %idx1_64 = sext i32 %idx1 to i64

  %gt1 = icmp sgt i32 %n1, 1
  %d_th = select i1 %gt1, i64 %sl_sz64, i64 0
  %m_th = select i1 %gt1, i64 %ys64, i64 0
  %is_aniso = icmp sgt i32 %n0, 1

  %m_phi_stride = mul i64 %ys64, %nth64
  %mp0_raw = mul i64 %idx0_64, %m_phi_stride
  %mp0_off = select i1 %is_aniso, i64 %mp0_raw, i64 0
  %mp1_off = mul i64 %idx1_64, %m_th
  %m_base = add i64 %mp0_off, %mp1_off

  %phi_stride = mul i64 %sl_sz64, %nth64
  %dp0_raw = mul i64 %idx0_64, %phi_stride
  %dp0_off = select i1 %is_aniso, i64 %dp0_raw, i64 0
  %dp1_off = mul i64 %idx1_64, %d_th
  %d_base = add i64 %dp0_off, %dp1_off

  ; Step 1: Sample row via branchless binary search on contiguous mcdf[phi][theta][y]
  %ym2 = sub i32 %ys, 2
  br i1 %is_aniso, label %row_bs_aniso, label %row_prep_iso

row_prep_iso:
  %m_p0 = getelementptr float, ptr %mcdf, i64 %m_base
  %m_p1 = getelementptr float, ptr %m_p0, i64 %m_th
  br label %row_bs_iso

row_bs_iso:
  %ri_sz = phi i32 [ %ym2, %row_prep_iso ], [ %ri_sz_n, %row_step_iso ]
  %ri_fi = phi i32 [ 1, %row_prep_iso ], [ %ri_fi_n, %row_step_iso ]
  %ri_more = icmp sgt i32 %ri_sz, 0
  br i1 %ri_more, label %row_step_iso, label %row_done

row_step_iso:
  %ri_half = lshr i32 %ri_sz, 1
  %ri_mid = add i32 %ri_fi, %ri_half
  %ri_mid64 = sext i32 %ri_mid to i64
  %ri_q0 = getelementptr float, ptr %m_p0, i64 %ri_mid64
  %ri_q1 = getelementptr float, ptr %m_p1, i64 %ri_mid64
  %ri_v0 = load float, ptr %ri_q0, align 4
  %ri_v1 = load float, ptr %ri_q1, align 4
  %ri_t1 = fmul float %ri_v1, %w11
  %ri_mv = call float @llvm.fmuladd.f32(float %ri_v0, float %w10, float %ri_t1)
  %ri_lt = fcmp olt float %ri_mv, %sy0
  %ri_m1 = add i32 %ri_mid, 1
  %ri_h1 = add i32 %ri_half, 1
  %ri_rem = sub i32 %ri_sz, %ri_h1
  %ri_fi_n = select i1 %ri_lt, i32 %ri_m1, i32 %ri_fi, !unpredictable !0
  %ri_sz_n = select i1 %ri_lt, i32 %ri_rem, i32 %ri_half, !unpredictable !0
  br label %row_bs_iso

row_bs_aniso:
  %ra_sz = phi i32 [ %ym2, %entry ], [ %ra_sz_n, %row_step_aniso ]
  %ra_fi = phi i32 [ 1, %entry ], [ %ra_fi_n, %row_step_aniso ]
  %ra_more = icmp sgt i32 %ra_sz, 0
  br i1 %ra_more, label %row_step_aniso, label %row_done

row_step_aniso:
  %ra_half = lshr i32 %ra_sz, 1
  %ra_mid = add i32 %ra_fi, %ra_half
  %ra_mid64 = sext i32 %ra_mid to i64
  %ra_mi = add i64 %m_base, %ra_mid64
  %ra_mv = call float @pl2d_lookup2_aniso(ptr %mcdf, i64 %ra_mi, i64 %m_phi_stride, i64 %m_th, float %w00, float %w01, float %w10, float %w11)
  %ra_lt = fcmp olt float %ra_mv, %sy0
  %ra_m1 = add i32 %ra_mid, 1
  %ra_h1 = add i32 %ra_half, 1
  %ra_rem = sub i32 %ra_sz, %ra_h1
  %ra_fi_n = select i1 %ra_lt, i32 %ra_m1, i32 %ra_fi, !unpredictable !0
  %ra_sz_n = select i1 %ra_lt, i32 %ra_rem, i32 %ra_half, !unpredictable !0
  br label %row_bs_aniso

row_done:
  %r_fi = phi i32 [ %ri_fi, %row_bs_iso ], [ %ra_fi, %row_bs_aniso ]
  %row_raw = sub i32 %r_fi, 1
  %row_lt0 = icmp slt i32 %row_raw, 0
  %row_c0 = select i1 %row_lt0, i32 0, i32 %row_raw
  %row_gt = icmp sgt i32 %row_c0, %ym2
  %row = select i1 %row_gt, i32 %ym2, i32 %row_c0
  %row64 = sext i32 %row to i64

  %m_ri = add i64 %m_base, %row64
  %m_rv = call float @pl2d_lookup2_t(ptr %mcdf, i64 %m_ri, i64 %m_phi_stride, i64 %m_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %sy_rem = fsub float %sy0, %m_rv

  %row_yoff = mul i64 %row64, %xs64
  %off = add i64 %d_base, %row_yoff
  %xm1_64 = sub i64 %xs64, 1
  %r0_i = add i64 %off, %xm1_64
  %r1_i = add i64 %r0_i, %xs64
  %r0 = call float @pl2d_lookup2_t(ptr %ccdf, i64 %r0_i, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %r1 = call float @pl2d_lookup2_t(ptr %ccdf, i64 %r1_i, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)

  %r_diff = fsub float %r0, %r1
  %r_sum = fadd float %r0, %r1
  %r_adiff = call float @llvm.fabs.f32(float %r_diff)
  %r_thr = fmul float 0x3F1A36E2E0000000, %r_sum ; 1e-4 * (r0 + r1)
  %r_const = fcmp olt float %r_adiff, %r_thr
  %ry_lin_n = fmul float 2.0, %sy_rem
  %r0_sq = fmul float %r0, %r0
  %ry_q0 = fmul float %ry_lin_n, %r_diff
  %ry_disc = fsub float %r0_sq, %ry_q0
  %ry_sq = call float @lml_safe_sqrtf(float %ry_disc)
  %ry_q_n = fsub float %r0, %ry_sq
  %ry_num = select i1 %r_const, float %ry_lin_n, float %ry_q_n
  %ry_den = select i1 %r_const, float %r_sum, float %r_diff
  %ry_den_ok = fcmp one float %ry_den, 0.0
  br i1 %ry_den_ok, label %col_init, label %ret_zero

col_init:
  %sy_div = fdiv float %ry_num, %ry_den
  %sy = call float @bss_clamp_nan(float %sy_div, float 0.0, float 1.0)
  %omsy = fsub float 1.0, %sy

  ; Step 2: Sample column via branchless binary search on contiguous ccdf[phi][theta][y][x] (4B stride along x!)
  %r1_sy = fmul float %sy, %r1
  %row_int = call float @llvm.fmuladd.f32(float %omsy, float %r0, float %r1_sy)
  %sx_t = fmul float %sx0, %row_int
  %xm2 = sub i32 %xs, 2
  br i1 %is_aniso, label %col_bs_aniso, label %col_prep_iso

col_prep_iso:
  %c_r0_t0 = getelementptr float, ptr %ccdf, i64 %off
  %c_r0_t1 = getelementptr float, ptr %c_r0_t0, i64 %d_th
  %c_r1_t0 = getelementptr float, ptr %c_r0_t0, i64 %xs64
  %c_r1_t1 = getelementptr float, ptr %c_r1_t0, i64 %d_th
  br label %col_bs_iso

col_bs_iso:
  %ci_sz = phi i32 [ %xm2, %col_prep_iso ], [ %ci_sz_n, %col_step_iso ]
  %ci_fi = phi i32 [ 1, %col_prep_iso ], [ %ci_fi_n, %col_step_iso ]
  %ci_more = icmp sgt i32 %ci_sz, 0
  br i1 %ci_more, label %col_step_iso, label %col_done

col_step_iso:
  %ci_half = lshr i32 %ci_sz, 1
  %ci_mid = add i32 %ci_fi, %ci_half
  %ci_mid64 = sext i32 %ci_mid to i64
  %cp_00 = getelementptr float, ptr %c_r0_t0, i64 %ci_mid64
  %cp_01 = getelementptr float, ptr %c_r0_t1, i64 %ci_mid64
  %cp_10 = getelementptr float, ptr %c_r1_t0, i64 %ci_mid64
  %cp_11 = getelementptr float, ptr %c_r1_t1, i64 %ci_mid64
  %cv_00 = load float, ptr %cp_00, align 4
  %cv_01 = load float, ptr %cp_01, align 4
  %cv_10 = load float, ptr %cp_10, align 4
  %cv_11 = load float, ptr %cp_11, align 4
  %ct_0 = fmul float %cv_01, %w11
  %cvi0 = call float @llvm.fmuladd.f32(float %cv_00, float %w10, float %ct_0)
  %ct_1 = fmul float %cv_11, %w11
  %cvi1 = call float @llvm.fmuladd.f32(float %cv_10, float %w10, float %ct_1)
  %cvi1_s = fmul float %sy, %cvi1
  %cmvi = call float @llvm.fmuladd.f32(float %omsy, float %cvi0, float %cvi1_s)
  %ci_lt = fcmp olt float %cmvi, %sx_t
  %ci_m1 = add i32 %ci_mid, 1
  %ci_h1 = add i32 %ci_half, 1
  %ci_rem = sub i32 %ci_sz, %ci_h1
  %ci_fi_n = select i1 %ci_lt, i32 %ci_m1, i32 %ci_fi, !unpredictable !0
  %ci_sz_n = select i1 %ci_lt, i32 %ci_rem, i32 %ci_half, !unpredictable !0
  br label %col_bs_iso

col_bs_aniso:
  %ca_sz = phi i32 [ %xm2, %col_init ], [ %ca_sz_n, %col_step_aniso ]
  %ca_fi = phi i32 [ 1, %col_init ], [ %ca_fi_n, %col_step_aniso ]
  %ca_more = icmp sgt i32 %ca_sz, 0
  br i1 %ca_more, label %col_step_aniso, label %col_done

col_step_aniso:
  %ca_half = lshr i32 %ca_sz, 1
  %ca_mid = add i32 %ca_fi, %ca_half
  %ca_mid64 = sext i32 %ca_mid to i64
  %ca_i0 = add i64 %off, %ca_mid64
  %ca_i1 = add i64 %ca_i0, %xs64
  %cva0 = call float @pl2d_lookup2_aniso(ptr %ccdf, i64 %ca_i0, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %cva1 = call float @pl2d_lookup2_aniso(ptr %ccdf, i64 %ca_i1, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %cva1_s = fmul float %sy, %cva1
  %cmva = call float @llvm.fmuladd.f32(float %omsy, float %cva0, float %cva1_s)
  %ca_lt = fcmp olt float %cmva, %sx_t
  %ca_m1 = add i32 %ca_mid, 1
  %ca_h1 = add i32 %ca_half, 1
  %ca_rem = sub i32 %ca_sz, %ca_h1
  %ca_fi_n = select i1 %ca_lt, i32 %ca_m1, i32 %ca_fi, !unpredictable !0
  %ca_sz_n = select i1 %ca_lt, i32 %ca_rem, i32 %ca_half, !unpredictable !0
  br label %col_bs_aniso

col_done:
  %c_fi = phi i32 [ %ci_fi, %col_bs_iso ], [ %ca_fi, %col_bs_aniso ]
  %col_raw = sub i32 %c_fi, 1
  %col_lt0 = icmp slt i32 %col_raw, 0
  %col_c0 = select i1 %col_lt0, i32 0, i32 %col_raw
  %col_gt = icmp sgt i32 %col_c0, %xm2
  %col = select i1 %col_gt, i32 %xm2, i32 %col_c0
  %col64 = sext i32 %col to i64

  %off_c = add i64 %off, %col64
  %off_c_y = add i64 %off_c, %xs64
  %fc0 = call float @pl2d_lookup2_t(ptr %ccdf, i64 %off_c, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %fc1 = call float @pl2d_lookup2_t(ptr %ccdf, i64 %off_c_y, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %fc1_s = fmul float %sy, %fc1
  %fc = call float @llvm.fmuladd.f32(float %omsy, float %fc0, float %fc1_s)
  %sx_rem = fsub float %sx_t, %fc

  %off_c1 = add i64 %off_c, 1
  %off_cy1 = add i64 %off_c_y, 1
  %v00 = call float @pl2d_lookup2_t(ptr %data, i64 %off_c, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %v10 = call float @pl2d_lookup2_t(ptr %data, i64 %off_c1, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %v01 = call float @pl2d_lookup2_t(ptr %data, i64 %off_c_y, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %v11 = call float @pl2d_lookup2_t(ptr %data, i64 %off_cy1, i64 %phi_stride, i64 %d_th, i1 %is_aniso, float %w00, float %w01, float %w10, float %w11)
  %sy_v01 = fmul float %sy, %v01
  %c0 = call float @llvm.fmuladd.f32(float %omsy, float %v00, float %sy_v01)
  %sy_v11 = fmul float %sy, %v11
  %c1 = call float @llvm.fmuladd.f32(float %omsy, float %v10, float %sy_v11)

  %c_diff = fsub float %c0, %c1
  %c_sum = fadd float %c0, %c1
  %c_adiff = call float @llvm.fabs.f32(float %c_diff)
  %c_thr = fmul float 0x3F1A36E2E0000000, %c_sum
  %c_const = fcmp olt float %c_adiff, %c_thr
  %cx_lin_n = fmul float 2.0, %sx_rem
  %c0_sq = fmul float %c0, %c0
  %cx_q0 = fmul float %cx_lin_n, %c_diff
  %cx_disc = fsub float %c0_sq, %cx_q0
  %cx_sq = call float @lml_safe_sqrtf(float %cx_disc)
  %cx_q_n = fsub float %c0, %cx_sq
  %cx_num = select i1 %c_const, float %cx_lin_n, float %cx_q_n
  %cx_den = select i1 %c_const, float %c_sum, float %c_diff
  %cx_den_ok = fcmp one float %cx_den, 0.0
  br i1 %cx_den_ok, label %emit, label %ret_zero

emit:
  %sx_div = fdiv float %cx_num, %cx_den
  %sx = call float @bss_clamp_nan(float %sx_div, float 0.0, float 1.0)
  %omsx = fsub float 1.0, %sx

  %col_f = sitofp i32 %col to float
  %row_f = sitofp i32 %row to float
  %px_c = fadd float %col_f, %sx
  %py_r = fadd float %row_f, %sy
  %out_x = fmul float %px_c, %patch_x
  %out_y = fmul float %py_r, %patch_y

  %sx_c1 = fmul float %sx, %c1
  %pdf_raw = call float @llvm.fmuladd.f32(float %omsx, float %c0, float %sx_c1)
  %pdf = fmul float %pdf_raw, %esc

  %v2_0 = insertvalue %struct.Vec2f undef, float %out_x, 0
  %v2 = insertvalue %struct.Vec2f %v2_0, float %out_y, 1
  %res0 = insertvalue %struct.PLSample undef, %struct.Vec2f %v2, 0
  %res = insertvalue %struct.PLSample %res0, float %pdf, 1
  ret %struct.PLSample %res

ret_zero:
  ret %struct.PLSample zeroinitializer
}

; PiecewiseLinear2D<2>::Invert with precomputed (pw0, pw1) on contiguous [phi][theta][y][x] layout
define internal %struct.PLSample @pl2d_invert2_pw(ptr %pl, %struct.Vec2f %sample_in, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1) nounwind memory(read) {
entry:
  %p0 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 0
  %p1 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 1
  %p4 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 4
  %p5 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 5
  %p6 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 6
  %p7 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 7
  %p8 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 8
  %p9 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 9
  %p17 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 17
  %p18 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 18
  %p19 = getelementptr %struct.PL2D, ptr %pl, i64 0, i32 19

  %xs = load i32, ptr %p0, align 4
  %ys = load i32, ptr %p1, align 4
  %ipx = load float, ptr %p4, align 4
  %ipy = load float, ptr %p5, align 4
  %esc = load float, ptr %p6, align 4
  %sl_sz = load i32, ptr %p7, align 4
  %n0 = load i32, ptr %p8, align 4
  %n1 = load i32, ptr %p9, align 4
  %data = load ptr, ptr %p17, align 8
  %mcdf = load ptr, ptr %p18, align 8
  %ccdf = load ptr, ptr %p19, align 8

  %idx0 = extractvalue %struct.ParamWeight %pw0, 0
  %w00 = extractvalue %struct.ParamWeight %pw0, 1
  %w01 = extractvalue %struct.ParamWeight %pw0, 2
  %idx1 = extractvalue %struct.ParamWeight %pw1, 0
  %w10 = extractvalue %struct.ParamWeight %pw1, 1
  %w11 = extractvalue %struct.ParamWeight %pw1, 2

  %in_x = extractvalue %struct.Vec2f %sample_in, 0
  %in_y = extractvalue %struct.Vec2f %sample_in, 1
  %cx = call float @bss_clamp_nan(float %in_x, float 0.0, float 1.0)
  %cy = call float @bss_clamp_nan(float %in_y, float 0.0, float 1.0)
  %sx = fmul float %cx, %ipx
  %sy = fmul float %cy, %ipy
  %px0 = fptosi float %sx to i32
  %py0 = fptosi float %sy to i32
  %xm2 = sub i32 %xs, 2
  %ym2 = sub i32 %ys, 2
  %px_lt0 = icmp slt i32 %px0, 0
  %px1 = select i1 %px_lt0, i32 0, i32 %px0
  %px_gt = icmp sgt i32 %px1, %xm2
  %px = select i1 %px_gt, i32 %xm2, i32 %px1
  %py_lt0 = icmp slt i32 %py0, 0
  %py1 = select i1 %py_lt0, i32 0, i32 %py0
  %py_gt = icmp sgt i32 %py1, %ym2
  %py = select i1 %py_gt, i32 %ym2, i32 %py1

  %pxf = sitofp i32 %px to float
  %pyf = sitofp i32 %py to float
  %fx_r = fsub float %sx, %pxf
  %fy_r = fsub float %sy, %pyf
  %fx = call float @bss_clamp_nan(float %fx_r, float 0.0, float 1.0)
  %fy = call float @bss_clamp_nan(float %fy_r, float 0.0, float 1.0)
  %omfx = fsub float 1.0, %fx
  %omfy = fsub float 1.0, %fy

  %xs64 = sext i32 %xs to i64
  %ys64 = sext i32 %ys to i64
  %sl_sz64 = sext i32 %sl_sz to i64
  %nth64 = sext i32 %n1 to i64
  %px64 = sext i32 %px to i64
  %py64 = sext i32 %py to i64
  %idx0_64 = sext i32 %idx0 to i64
  %idx1_64 = sext i32 %idx1 to i64

  %gt1 = icmp sgt i32 %n1, 1
  %d_th = select i1 %gt1, i64 %sl_sz64, i64 0
  %m_th = select i1 %gt1, i64 %ys64, i64 0
  %is_aniso = icmp sgt i32 %n0, 1

  %m_phi_stride = mul i64 %ys64, %nth64
  %mp0_raw = mul i64 %idx0_64, %m_phi_stride
  %mp0_off = select i1 %is_aniso, i64 %mp0_raw, i64 0
  %mp1_off = mul i64 %idx1_64, %m_th
  %m_base = add i64 %mp0_off, %mp1_off

  %phi_stride = mul i64 %sl_sz64, %nth64
  %dp0_raw = mul i64 %idx0_64, %phi_stride
  %dp0_off = select i1 %is_aniso, i64 %dp0_raw, i64 0
  %dp1_off = mul i64 %idx1_64, %d_th
  %d_base = add i64 %dp0_off, %dp1_off

  %row_yoff = mul i64 %py64, %xs64
  %row_off = add i64 %d_base, %row_yoff
  %off = add i64 %row_off, %px64
  %off1 = add i64 %off, 1
  %off_y = add i64 %off, %xs64
  %off_y1 = add i64 %off_y, 1

  %xm1_64 = sub i64 %xs64, 1
  %r0_i = add i64 %row_off, %xm1_64
  %r1_i = add i64 %r0_i, %xs64
  %moff = add i64 %m_base, %py64
  br i1 %is_aniso, label %inv_aniso, label %inv_iso

inv_iso:
  %vi00 = call float @pl2d_lookup2_iso(ptr %data, i64 %off, i64 %d_th, float %w10, float %w11)
  %vi10 = call float @pl2d_lookup2_iso(ptr %data, i64 %off1, i64 %d_th, float %w10, float %w11)
  %vi01 = call float @pl2d_lookup2_iso(ptr %data, i64 %off_y, i64 %d_th, float %w10, float %w11)
  %vi11 = call float @pl2d_lookup2_iso(ptr %data, i64 %off_y1, i64 %d_th, float %w10, float %w11)
  %cvi0 = call float @pl2d_lookup2_iso(ptr %ccdf, i64 %off, i64 %d_th, float %w10, float %w11)
  %cvi1 = call float @pl2d_lookup2_iso(ptr %ccdf, i64 %off_y, i64 %d_th, float %w10, float %w11)
  %ri0 = call float @pl2d_lookup2_iso(ptr %ccdf, i64 %r0_i, i64 %d_th, float %w10, float %w11)
  %ri1 = call float @pl2d_lookup2_iso(ptr %ccdf, i64 %r1_i, i64 %d_th, float %w10, float %w11)
  %mci = call float @pl2d_lookup2_iso(ptr %mcdf, i64 %moff, i64 %m_th, float %w10, float %w11)
  br label %inv_finish

inv_aniso:
  %va00 = call float @pl2d_lookup2_aniso(ptr %data, i64 %off, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %va10 = call float @pl2d_lookup2_aniso(ptr %data, i64 %off1, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %va01 = call float @pl2d_lookup2_aniso(ptr %data, i64 %off_y, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %va11 = call float @pl2d_lookup2_aniso(ptr %data, i64 %off_y1, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %cva0 = call float @pl2d_lookup2_aniso(ptr %ccdf, i64 %off, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %cva1 = call float @pl2d_lookup2_aniso(ptr %ccdf, i64 %off_y, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %ra0 = call float @pl2d_lookup2_aniso(ptr %ccdf, i64 %r0_i, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %ra1 = call float @pl2d_lookup2_aniso(ptr %ccdf, i64 %r1_i, i64 %phi_stride, i64 %d_th, float %w00, float %w01, float %w10, float %w11)
  %mca = call float @pl2d_lookup2_aniso(ptr %mcdf, i64 %moff, i64 %m_phi_stride, i64 %m_th, float %w00, float %w01, float %w10, float %w11)
  br label %inv_finish

inv_finish:
  %v00 = phi float [ %vi00, %inv_iso ], [ %va00, %inv_aniso ]
  %v10 = phi float [ %vi10, %inv_iso ], [ %va10, %inv_aniso ]
  %v01 = phi float [ %vi01, %inv_iso ], [ %va01, %inv_aniso ]
  %v11 = phi float [ %vi11, %inv_iso ], [ %va11, %inv_aniso ]
  %cv0 = phi float [ %cvi0, %inv_iso ], [ %cva0, %inv_aniso ]
  %cv1 = phi float [ %cvi1, %inv_iso ], [ %cva1, %inv_aniso ]
  %r0 = phi float [ %ri0, %inv_iso ], [ %ra0, %inv_aniso ]
  %r1 = phi float [ %ri1, %inv_iso ], [ %ra1, %inv_aniso ]
  %mc = phi float [ %mci, %inv_iso ], [ %mca, %inv_aniso ]

  %fy_v01 = fmul float %fy, %v01
  %c0 = call float @llvm.fmuladd.f32(float %omfy, float %v00, float %fy_v01)
  %fy_v11 = fmul float %fy, %v11
  %c1 = call float @llvm.fmuladd.f32(float %omfy, float %v10, float %fy_v11)
  %fx_c1 = fmul float %fx, %c1
  %pdf_raw = call float @llvm.fmuladd.f32(float %omfx, float %c0, float %fx_c1)

  ; Invert X
  %cdiff = fsub float %c1, %c0
  %hfx = fmul float 0.5, %fx
  %x_inner = call float @llvm.fmuladd.f32(float %hfx, float %cdiff, float %c0)
  %x0 = fmul float %fx, %x_inner

  %fy_cv1 = fmul float %fy, %cv1
  %cv_int = call float @llvm.fmuladd.f32(float %omfy, float %cv0, float %fy_cv1)
  %x1 = fadd float %x0, %cv_int

  %fy_r1 = fmul float %fy, %r1
  %row_int = call float @llvm.fmuladd.f32(float %omfy, float %r0, float %fy_r1)
  %ri_ok = fcmp ogt float %row_int, 0.0
  %x_div = fdiv float %x1, %row_int
  %x_sel = select i1 %ri_ok, float %x_div, float 0.0
  %out_x = call float @bss_clamp_nan(float %x_sel, float 0.0, float 1.0)

  ; Invert Y
  %rdiff = fsub float %r1, %r0
  %hfy = fmul float 0.5, %fy
  %y_inner = call float @llvm.fmuladd.f32(float %hfy, float %rdiff, float %r0)
  %y0 = fmul float %fy, %y_inner

  %y1 = fadd float %y0, %mc
  %out_y = call float @bss_clamp_nan(float %y1, float 0.0, float 1.0)

  %pdf = fmul float %pdf_raw, %esc
  %v2_0 = insertvalue %struct.Vec2f undef, float %out_x, 0
  %v2 = insertvalue %struct.Vec2f %v2_0, float %out_y, 1
  %res0 = insertvalue %struct.PLSample undef, %struct.Vec2f %v2, 0
  %res = insertvalue %struct.PLSample %res0, float %pdf, 1
  ret %struct.PLSample %res
}

; ============================================================================
; Exact pbrt-v4 MeasuredBxDF::f / PDF / Sample_f for RGL Tensor Data
; (Fused f_and_pdf kills 50% pl2d_invert2; shared pw0/pw1 + lml_sincosf)
; ============================================================================

define internal <4 x float> @rgl_bsdf_f_and_pdf(ptr noalias captures(none) %rgl, %struct.Vec3f %wo_in, %struct.Vec3f %wi_in, <4 x float> %lams, ptr noalias captures(none) %out_pdf) nounwind {
entry:
  %has_pdf = icmp ne ptr %out_pdf, null
  %woz0 = extractvalue %struct.Vec3f %wo_in, 2
  %wiz0 = extractvalue %struct.Vec3f %wi_in, 2
  %prod = fmul float %woz0, %wiz0
  %same = fcmp ogt float %prod, 0.0
  br i1 %same, label %flip_chk, label %ret0

ret0:
  br i1 %has_pdf, label %ret0_pdf, label %ret0_done
ret0_pdf:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret0_done
ret0_done:
  ret <4 x float> zeroinitializer

flip_chk:
  %neg_wo = fcmp olt float %woz0, 0.0
  %wo_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wo_in)
  %wi_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_in)
  %wo = select i1 %neg_wo, %struct.Vec3f %wo_neg, %struct.Vec3f %wo_in
  %wi = select i1 %neg_wo, %struct.Vec3f %wi_neg, %struct.Vec3f %wi_in

  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wix = extractvalue %struct.Vec3f %wi, 0
  %wiy = extractvalue %struct.Vec3f %wi, 1
  %wiz = extractvalue %struct.Vec3f %wi, 2

  %hx = fadd float %wix, %wox
  %hy = fadd float %wiy, %woy
  %hz = fadd float %wiz, %woz
  %h2a = fmul float %hx, %hx
  %h2b = call float @llvm.fmuladd.f32(float %hy, float %hy, float %h2a)
  %h2 = call float @llvm.fmuladd.f32(float %hz, float %hz, float %h2b)
  %hl = call float @llvm.sqrt.f32(float %h2)
  %hl_ok0 = fcmp ogt float %hl, 0.0
  %hl_ok1 = fcmp olt float %hl, 0x7FF0000000000000
  %hl_ok = and i1 %hl_ok0, %hl_ok1
  br i1 %hl_ok, label %eval, label %ret0

eval:
  %ihl = fdiv float 1.0, %hl
  %wmx = fmul float %hx, %ihl
  %wmy = fmul float %hy, %ihl
  %wmz = fmul float %hz, %ihl

  %theta_o = call float @pbrt_safe_acosf(float %woz)
  %phi_o = call float @lml_atan2f(float %woy, float %wox)
  %theta_m = call float @pbrt_safe_acosf(float %wmz)
  %phi_m = call float @lml_atan2f(float %wmy, float %wmx)

  %iso_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 0
  %nphi_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 1
  %nth_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 2
  %phi_arr_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 4
  %th_arr_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 5
  %pu_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 12
  %pv0_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 13
  %pidv_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 14
  %tu_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 15
  %tv0_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 16
  %tidv_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 17

  %iso = load i32, ptr %iso_p, align 4
  %n_phi = load i32, ptr %nphi_p, align 4
  %n_th = load i32, ptr %nth_p, align 4
  %phi_arr = load ptr, ptr %phi_arr_p, align 8
  %th_arr = load ptr, ptr %th_arr_p, align 8
  %phi_u = load i32, ptr %pu_p, align 4
  %phi_v0 = load float, ptr %pv0_p, align 4
  %phi_idv = load float, ptr %pidv_p, align 4
  %th_u = load i32, ptr %tu_p, align 4
  %th_v0 = load float, ptr %tv0_p, align 4
  %th_idv = load float, ptr %tidv_p, align 4

  ; Compute (pw0, pw1) ONCE and share across pl_vn, pl_sp, pl_lm!
  %pw0 = call %struct.ParamWeight @pl2d_param_lookup_fast(ptr %phi_arr, i32 %n_phi, i32 %phi_u, float %phi_v0, float %phi_idv, float %phi_o)
  %pw1 = call %struct.ParamWeight @pl2d_param_lookup_fast(ptr %th_arr, i32 %n_th, i32 %th_u, float %th_v0, float %th_idv, float %theta_o)

  %is_iso = icmp ne i32 %iso, 0
  %phi_diff = fsub float %phi_m, %phi_o
  %phi_m_use = select i1 %is_iso, float %phi_diff, float %phi_m

  %uwo_x = call float @rgl_theta2u(float %theta_o)
  %uwo_y = call float @rgl_phi2u(float %phi_o)
  %uwo0 = insertvalue %struct.Vec2f undef, float %uwo_x, 0
  %u_wo = insertvalue %struct.Vec2f %uwo0, float %uwo_y, 1

  %uwm_x = call float @rgl_theta2u(float %theta_m)
  %uwm_y0 = call float @rgl_phi2u(float %phi_m_use)
  %uwm_yf = call float @llvm.floor.f32(float %uwm_y0)
  %uwm_y = fsub float %uwm_y0, %uwm_yf
  %uwm0 = insertvalue %struct.Vec2f undef, float %uwm_x, 0
  %u_wm = insertvalue %struct.Vec2f %uwm0, float %uwm_y, 1

  %pl_ndf = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 7
  %pl_sig = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 8
  %pl_vn = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 9
  %pl_lm = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 10
  %pl_sp = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 11

  ; Single pl2d_invert2_pw produces BOTH ui_p (for f & lum_pdf) and vndf_pdf!
  %ui = call %struct.PLSample @pl2d_invert2_pw(ptr %pl_vn, %struct.Vec2f %u_wm, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1)
  %ui_p = extractvalue %struct.PLSample %ui, 0
  %vndf_pdf = extractvalue %struct.PLSample %ui, 1

  %fr = call <4 x float> @pl2d_eval3_spec4_pw(ptr %pl_sp, %struct.Vec2f %ui_p, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1, <4 x float> %lams)
  %ndf_v = call float @pl2d_eval0(ptr %pl_ndf, %struct.Vec2f %u_wm)
  %sig_v = call float @pl2d_eval0(ptr %pl_sig, %struct.Vec2f %u_wo)

  %den0 = fmul float 4.0, %sig_v
  %den = fmul float %den0, %wiz
  %d_pos = fcmp ogt float %den, 0.0
  %d_fin = fcmp olt float %den, 0x7FF0000000000000
  %n_ge0 = fcmp oge float %ndf_v, 0.0
  %n_fin = fcmp olt float %ndf_v, 0x7FF0000000000000
  %ok0 = and i1 %d_pos, %d_fin
  %ok1 = and i1 %n_ge0, %n_fin
  %f_ok = and i1 %ok0, %ok1
  %sc_raw = fdiv float %ndf_v, %den
  %sc = select i1 %f_ok, float %sc_raw, float 0.0
  %vsc = call <4 x float> @splat4_b(float %sc)
  %f_res = fmul <4 x float> %fr, %vsc
  br i1 %has_pdf, label %do_pdf, label %done

do_pdf:
  %lum_pdf = call float @pl2d_eval2_pw(ptr %pl_lm, %struct.Vec2f %ui_p, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1)
  %wmx2 = fmul float %wmx, %wmx
  %sin2 = call float @llvm.fmuladd.f32(float %wmy, float %wmy, float %wmx2)
  %sin_m = call float @llvm.sqrt.f32(float %sin2)
  %d0 = fmul float %wox, %wmx
  %d1 = call float @llvm.fmuladd.f32(float %woy, float %wmy, float %d0)
  %dot_om = call float @llvm.fmuladd.f32(float %woz, float %wmz, float %d1)
  %j0 = fmul float 0x4033BD3CC0000000, %uwm_x ; 2 * Pi^2 * u_wm.x
  %j1 = fmul float %j0, %sin_m
  %j_gt = fcmp ogt float %j1, 0x3EB0C6F7A0000000 ; 1e-6
  %j_cl = select i1 %j_gt, float %j1, float 0x3EB0C6F7A0000000
  %j4 = fmul float 4.0, %dot_om
  %jac = fmul float %j4, %j_cl
  %jac_ok = fcmp ogt float %jac, 0.0
  %p_num = fmul float %vndf_pdf, %lum_pdf
  %p_div = fdiv float %p_num, %jac
  %p_pos = fcmp ogt float %p_div, 0.0
  %p_fin = fcmp olt float %p_div, 0x7FF0000000000000
  %p_ok0 = and i1 %jac_ok, %p_pos
  %p_ok = and i1 %p_ok0, %p_fin
  %p_out = select i1 %p_ok, float %p_div, float 0.0
  store float %p_out, ptr %out_pdf, align 4
  br label %done

done:
  ret <4 x float> %f_res
}

define internal <4 x float> @rgl_bsdf_f(ptr %rgl, %struct.Vec3f %wo_in, %struct.Vec3f %wi_in, <4 x float> %lams) nounwind {
entry:
  %res = call <4 x float> @rgl_bsdf_f_and_pdf(ptr %rgl, %struct.Vec3f %wo_in, %struct.Vec3f %wi_in, <4 x float> %lams, ptr null)
  ret <4 x float> %res
}

define internal float @rgl_bsdf_pdf(ptr noalias captures(none) %rgl, %struct.Vec3f %wo_in, %struct.Vec3f %wi_in) nounwind memory(read) {
entry:
  %woz0 = extractvalue %struct.Vec3f %wo_in, 2
  %wiz0 = extractvalue %struct.Vec3f %wi_in, 2
  %prod = fmul float %woz0, %wiz0
  %same = fcmp ogt float %prod, 0.0
  br i1 %same, label %flip_chk, label %ret0
ret0:
  ret float 0.0

flip_chk:
  %neg_wo = fcmp olt float %woz0, 0.0
  %wo_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wo_in)
  %wi_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi_in)
  %wo = select i1 %neg_wo, %struct.Vec3f %wo_neg, %struct.Vec3f %wo_in
  %wi = select i1 %neg_wo, %struct.Vec3f %wi_neg, %struct.Vec3f %wi_in

  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wix = extractvalue %struct.Vec3f %wi, 0
  %wiy = extractvalue %struct.Vec3f %wi, 1
  %wiz = extractvalue %struct.Vec3f %wi, 2

  %hx = fadd float %wix, %wox
  %hy = fadd float %wiy, %woy
  %hz = fadd float %wiz, %woz
  %h2a = fmul float %hx, %hx
  %h2b = call float @llvm.fmuladd.f32(float %hy, float %hy, float %h2a)
  %h2 = call float @llvm.fmuladd.f32(float %hz, float %hz, float %h2b)
  %hl = call float @llvm.sqrt.f32(float %h2)
  %hl_ok0 = fcmp ogt float %hl, 0.0
  %hl_ok1 = fcmp olt float %hl, 0x7FF0000000000000
  %hl_ok = and i1 %hl_ok0, %hl_ok1
  br i1 %hl_ok, label %eval, label %ret0

eval:
  %ihl = fdiv float 1.0, %hl
  %wmx = fmul float %hx, %ihl
  %wmy = fmul float %hy, %ihl
  %wmz = fmul float %hz, %ihl

  %theta_o = call float @pbrt_safe_acosf(float %woz)
  %theta_m = call float @pbrt_safe_acosf(float %wmz)

  %iso_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 0
  %nphi_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 1
  %nth_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 2
  %th_arr_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 5
  %tu_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 15
  %tv0_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 16
  %tidv_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 17

  %iso = load i32, ptr %iso_p, align 4
  %n_phi = load i32, ptr %nphi_p, align 4
  %n_th = load i32, ptr %nth_p, align 4
  %th_arr = load ptr, ptr %th_arr_p, align 8
  %th_u = load i32, ptr %tu_p, align 4
  %th_v0 = load float, ptr %tv0_p, align 4
  %th_idv = load float, ptr %tidv_p, align 4

  %pw1 = call %struct.ParamWeight @pl2d_param_lookup_fast(ptr %th_arr, i32 %n_th, i32 %th_u, float %th_v0, float %th_idv, float %theta_o)

  %is_iso = icmp ne i32 %iso, 0
  %nphi_le1 = icmp sle i32 %n_phi, 1
  %iso_fast = and i1 %is_iso, %nphi_le1
  br i1 %iso_fast, label %eval_iso, label %eval_aniso

eval_iso:
  ; Isotropic (n_phi <= 1): skip phi_o atan2 & pw0 lookup; compute relative azimuth with 1 atan2
  %wox2 = fmul float %wox, %wox
  %wor2 = call float @llvm.fmuladd.f32(float %woy, float %woy, float %wox2)
  %wo_xy0 = fcmp ole float %wor2, 0.0
  %wox_u = select i1 %wo_xy0, float 1.0, float %wox
  %woy_u = select i1 %wo_xy0, float 0.0, float %woy
  %n_wmx_woy = fneg float %wmx
  %ry_0 = fmul float %n_wmx_woy, %woy_u
  %ry = call float @llvm.fmuladd.f32(float %wmy, float %wox_u, float %ry_0)
  %rx_0 = fmul float %wmx, %wox_u
  %rx = call float @llvm.fmuladd.f32(float %wmy, float %woy_u, float %rx_0)
  %phi_rel = call float @lml_atan2f(float %ry, float %rx)
  br label %eval_join

eval_aniso:
  %phi_o = call float @lml_atan2f(float %woy, float %wox)
  %phi_m = call float @lml_atan2f(float %wmy, float %wmx)
  %phi_arr_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 4
  %pu_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 12
  %pv0_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 13
  %pidv_p = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 14
  %phi_arr = load ptr, ptr %phi_arr_p, align 8
  %phi_u = load i32, ptr %pu_p, align 4
  %phi_v0 = load float, ptr %pv0_p, align 4
  %phi_idv = load float, ptr %pidv_p, align 4
  %pw0_a = call %struct.ParamWeight @pl2d_param_lookup_fast(ptr %phi_arr, i32 %n_phi, i32 %phi_u, float %phi_v0, float %phi_idv, float %phi_o)
  %phi_diff = fsub float %phi_m, %phi_o
  %phi_m_a = select i1 %is_iso, float %phi_diff, float %phi_m
  br label %eval_join

eval_join:
  %pw0 = phi %struct.ParamWeight [ { i32 0, float 1.0, float 0.0 }, %eval_iso ], [ %pw0_a, %eval_aniso ]
  %phi_m_use = phi float [ %phi_rel, %eval_iso ], [ %phi_m_a, %eval_aniso ]

  %uwm_x = call float @rgl_theta2u(float %theta_m)
  %uwm_y0 = call float @rgl_phi2u(float %phi_m_use)
  %uwm_yf = call float @llvm.floor.f32(float %uwm_y0)
  %uwm_y = fsub float %uwm_y0, %uwm_yf
  %uwm0 = insertvalue %struct.Vec2f undef, float %uwm_x, 0
  %u_wm = insertvalue %struct.Vec2f %uwm0, float %uwm_y, 1

  %pl_vn = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 9
  %pl_lm = getelementptr inbounds %struct.RglBsdfData, ptr %rgl, i64 0, i32 10

  %ui = call %struct.PLSample @pl2d_invert2_pw(ptr %pl_vn, %struct.Vec2f %u_wm, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1)
  %ui_p = extractvalue %struct.PLSample %ui, 0
  %vndf_pdf = extractvalue %struct.PLSample %ui, 1

  %lum_pdf = call float @pl2d_eval2_pw(ptr %pl_lm, %struct.Vec2f %ui_p, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1)

  %wmx2 = fmul float %wmx, %wmx
  %sin2 = call float @llvm.fmuladd.f32(float %wmy, float %wmy, float %wmx2)
  %sin_m = call float @llvm.sqrt.f32(float %sin2)

  %d0 = fmul float %wox, %wmx
  %d1 = call float @llvm.fmuladd.f32(float %woy, float %wmy, float %d0)
  %dot_om = call float @llvm.fmuladd.f32(float %woz, float %wmz, float %d1)

  %j0 = fmul float 0x4033BD3CC0000000, %uwm_x ; 2 * Pi^2 * u_wm.x
  %j1 = fmul float %j0, %sin_m
  %j_gt = fcmp ogt float %j1, 0x3EB0C6F7A0000000 ; 1e-6
  %j_cl = select i1 %j_gt, float %j1, float 0x3EB0C6F7A0000000
  %j4 = fmul float 4.0, %dot_om
  %jac = fmul float %j4, %j_cl
  %jac_ok = fcmp ogt float %jac, 0.0
  br i1 %jac_ok, label %finish, label %ret0

finish:
  %num = fmul float %vndf_pdf, %lum_pdf
  %res = fdiv float %num, %jac
  %r_pos = fcmp ogt float %res, 0.0
  %r_fin = fcmp olt float %res, 0x7FF0000000000000
  %r_ok = and i1 %r_pos, %r_fin
  %out = select i1 %r_ok, float %res, float 0.0
  ret float %out
}

define internal %struct.BSDFSample @rgl_bsdf_sample(ptr noalias captures(none) %rgl, %struct.Vec3f %wo_in, %struct.Vec2f %u, <4 x float> %lams) nounwind {
entry:
  %woz0 = extractvalue %struct.Vec3f %wo_in, 2
  %woz_nan = fcmp uno float %woz0, %woz0
  br i1 %woz_nan, label %ret0, label %flip_chk
ret0:
  ret %struct.BSDFSample zeroinitializer

flip_chk:
  %flip_wi = fcmp ole float %woz0, 0.0
  %wo_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wo_in)
  %wo = select i1 %flip_wi, %struct.Vec3f %wo_neg, %struct.Vec3f %wo_in

  %wox = extractvalue %struct.Vec3f %wo, 0
  %woy = extractvalue %struct.Vec3f %wo, 1
  %woz = extractvalue %struct.Vec3f %wo, 2
  %theta_o = call float @pbrt_safe_acosf(float %woz)
  %phi_o = call float @lml_atan2f(float %woy, float %wox)

  ; Compute (pw0, pw1) ONCE and share across pl_lm, pl_vn, pl_sp!
  %nphi_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 1
  %nth_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 2
  %phi_arr_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 4
  %th_arr_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 5
  %pu_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 12
  %pv0_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 13
  %pidv_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 14
  %tu_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 15
  %tv0_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 16
  %tidv_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 17

  %n_phi = load i32, ptr %nphi_p, align 4
  %n_th = load i32, ptr %nth_p, align 4
  %phi_arr = load ptr, ptr %phi_arr_p, align 8
  %th_arr = load ptr, ptr %th_arr_p, align 8
  %phi_u = load i32, ptr %pu_p, align 4
  %phi_v0 = load float, ptr %pv0_p, align 4
  %phi_idv = load float, ptr %pidv_p, align 4
  %th_u = load i32, ptr %tu_p, align 4
  %th_v0 = load float, ptr %tv0_p, align 4
  %th_idv = load float, ptr %tidv_p, align 4

  %pw0 = call %struct.ParamWeight @pl2d_param_lookup_fast(ptr %phi_arr, i32 %n_phi, i32 %phi_u, float %phi_v0, float %phi_idv, float %phi_o)
  %pw1 = call %struct.ParamWeight @pl2d_param_lookup_fast(ptr %th_arr, i32 %n_th, i32 %th_u, float %th_v0, float %th_idv, float %theta_o)

  %pl_ndf = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 7
  %pl_sig = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 8
  %pl_vn = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 9
  %pl_lm = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 10
  %pl_sp = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 11

  ; Warp sample using luminance distribution
  %s1 = call %struct.PLSample @pl2d_sample2_pw(ptr %pl_lm, %struct.Vec2f %u, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1)
  %u_warp = extractvalue %struct.PLSample %s1, 0
  %lum_pdf = extractvalue %struct.PLSample %s1, 1
  %lp_ok0 = fcmp ogt float %lum_pdf, 0.0
  %lp_ok1 = fcmp olt float %lum_pdf, 0x7FF0000000000000
  %lp_ok = and i1 %lp_ok0, %lp_ok1
  br i1 %lp_ok, label %samp_vn, label %ret0

samp_vn:
  ; Sample visible normal distribution
  %s2 = call %struct.PLSample @pl2d_sample2_pw(ptr %pl_vn, %struct.Vec2f %u_warp, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1)
  %u_wm = extractvalue %struct.PLSample %s2, 0
  %vn_pdf = extractvalue %struct.PLSample %s2, 1
  %vp_ok0 = fcmp ogt float %vn_pdf, 0.0
  %vp_ok1 = fcmp olt float %vn_pdf, 0x7FF0000000000000
  %vp_ok = and i1 %vp_ok0, %vp_ok1
  br i1 %vp_ok, label %build_wm, label %ret0

build_wm:
  %uwm_x = extractvalue %struct.Vec2f %u_wm, 0
  %uwm_y = extractvalue %struct.Vec2f %u_wm, 1
  %phi_m0 = call float @rgl_u2phi(float %uwm_y)
  %theta_m = call float @rgl_u2theta(float %uwm_x)

  %iso_p = getelementptr %struct.RglBsdfData, ptr %rgl, i64 0, i32 0
  %iso = load i32, ptr %iso_p, align 4
  %is_iso = icmp ne i32 %iso, 0
  %phi_m_iso = fadd float %phi_m0, %phi_o
  %phi_m = select i1 %is_iso, float %phi_m_iso, float %phi_m0

  ; Fast fused sincos (register return, 0 stack slots)
  %sc_m = call { float, float } @pbrt_fast_sincosf(float %theta_m)
  %sc_p = call { float, float } @pbrt_fast_sincosf(float %phi_m)
  %sin_m = extractvalue { float, float } %sc_m, 0
  %cos_m = extractvalue { float, float } %sc_m, 1
  %sin_phi = extractvalue { float, float } %sc_p, 0
  %cos_phi = extractvalue { float, float } %sc_p, 1
  %st_cl = call float @bss_clamp_nan(float %sin_m, float -1.0, float 1.0)
  %ct_cl = call float @bss_clamp_nan(float %cos_m, float -1.0, float 1.0)
  %wmx = fmul float %st_cl, %cos_phi
  %wmy = fmul float %st_cl, %sin_phi
  %wm = call %struct.Vec3f @pbrt_vec3_make(float %wmx, float %wmy, float %ct_cl)

  %wi0 = call %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %wi0z = extractvalue %struct.Vec3f %wi0, 2
  %wi_ok = fcmp ogt float %wi0z, 0.0
  br i1 %wi_ok, label %eval_sample, label %ret0

eval_sample:
  %d0 = fmul float %wox, %wmx
  %d1 = call float @llvm.fmuladd.f32(float %woy, float %wmy, float %d0)
  %dot_om = call float @llvm.fmuladd.f32(float %woz, float %ct_cl, float %d1)

  %j0 = fmul float 0x4033BD3CC0000000, %uwm_x ; 2 * Pi^2 * u_wm.x
  %j1 = fmul float %j0, %sin_m
  %j_gt = fcmp ogt float %j1, 0x3EB0C6F7A0000000 ; 1e-6
  %j_cl = select i1 %j_gt, float %j1, float 0x3EB0C6F7A0000000
  %j4 = fmul float 4.0, %dot_om
  %jac = fmul float %j4, %j_cl
  %jac_ok = fcmp ogt float %jac, 0.0
  br i1 %jac_ok, label %calc_pdf, label %ret0

calc_pdf:
  %pdf0 = fdiv float %vn_pdf, %jac
  %tot_pdf = fmul float %pdf0, %lum_pdf
  %tp_pos = fcmp ogt float %tot_pdf, 0.0
  %tp_fin = fcmp olt float %tot_pdf, 0x7FF0000000000000
  %tp_ok = and i1 %tp_pos, %tp_fin
  br i1 %tp_ok, label %calc_fr, label %ret0

calc_fr:
  %fr0 = call <4 x float> @pl2d_eval3_spec4_pw(ptr %pl_sp, %struct.Vec2f %u_warp, %struct.ParamWeight %pw0, %struct.ParamWeight %pw1, <4 x float> %lams)
  %uwo_x = call float @rgl_theta2u(float %theta_o)
  %uwo_y = call float @rgl_phi2u(float %phi_o)
  %uwo0 = insertvalue %struct.Vec2f undef, float %uwo_x, 0
  %u_wo = insertvalue %struct.Vec2f %uwo0, float %uwo_y, 1
  %ndf_v = call float @pl2d_eval0(ptr %pl_ndf, %struct.Vec2f %u_wm)
  %sig_v = call float @pl2d_eval0(ptr %pl_sig, %struct.Vec2f %u_wo)

  %den0 = fmul float 4.0, %sig_v
  %den = fmul float %den0, %wi0z
  %d_pos = fcmp ogt float %den, 0.0
  %d_fin = fcmp olt float %den, 0x7FF0000000000000
  %n_ge0 = fcmp oge float %ndf_v, 0.0
  %n_fin = fcmp olt float %ndf_v, 0x7FF0000000000000
  %sc_ok0 = and i1 %d_pos, %d_fin
  %sc_ok1 = and i1 %n_ge0, %n_fin
  %sc_ok = and i1 %sc_ok0, %sc_ok1
  %sc_raw = fdiv float %ndf_v, %den
  %sc = select i1 %sc_ok, float %sc_raw, float 0.0
  %vsc = call <4 x float> @splat4_b(float %sc)
  %fr = fmul <4 x float> %fr0, %vsc

  %wi_neg = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi0)
  %wi = select i1 %flip_wi, %struct.Vec3f %wi_neg, %struct.Vec3f %wi0

  %r0 = insertvalue %struct.BSDFSample undef, <4 x float> %fr, 0
  %r1 = insertvalue %struct.BSDFSample %r0, %struct.Vec3f %wi, 1
  %r2 = insertvalue %struct.BSDFSample %r1, float %tot_pdf, 2
  %r3 = insertvalue %struct.BSDFSample %r2, i32 1, 3 ; GlossyReflection (non-specular)
  %r4 = insertvalue %struct.BSDFSample %r3, float 1.0, 4
  ret %struct.BSDFSample %r4
}

define internal ptr @meas_dup_cstr(ptr %s) nounwind {
entry:
  %is_null = icmp eq ptr %s, null
  br i1 %is_null, label %ret_null, label %go
go:
  %n32 = call i32 @lml_str_len(ptr %s)
  %n_ok = icmp sge i32 %n32, 0
  br i1 %n_ok, label %alloc, label %ret_null
alloc:
  %n64 = sext i32 %n32 to i64
  %sz = add i64 %n64, 1
  %dst = call ptr @lml_alloc_zero(i64 %sz)
  %d_ok = icmp ne ptr %dst, null
  br i1 %d_ok, label %copy, label %ret_null
copy:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %s, i64 %n64, i1 false)
  ret ptr %dst
ret_null:
  ret ptr null
}

define internal ptr @meas_slot_ptr(i32 %id) nounwind memory(read) alwaysinline {
entry:
  %cnt = load atomic i32, ptr @g_meas_cnt acquire, align 4
  %ok = icmp ult i32 %id, %cnt
  br i1 %ok, label %lookup, label %ret_null
lookup:
  %cidx32 = lshr i32 %id, 6
  %cidx = zext i32 %cidx32 to i64
  %cp = getelementptr inbounds [1024 x ptr], ptr @g_meas_chunks, i64 0, i64 %cidx
  %chunk = load atomic ptr, ptr %cp acquire, align 8
  %has_c = icmp ne ptr %chunk, null
  br i1 %has_c, label %slot, label %ret_null
slot:
  %sidx32 = and i32 %id, 63
  %sidx = zext i32 %sidx32 to i64
  %e = getelementptr inbounds %struct.MeasuredBSDF, ptr %chunk, i64 %sidx
  ret ptr %e
ret_null:
  ret ptr null
}

define dso_local i32 @pbrt_measured_bsdf_load(ptr %path) nounwind {
entry:
  %flen = alloca i64, align 8
  %p_nonnull = icmp ne ptr %path, null
  br i1 %p_nonnull, label %cache_init, label %acquire_mlock

; Lock-free path deduplication scan over already-reserved slots
cache_init:
  %ccnt = load atomic i32, ptr @g_meas_cnt acquire, align 4
  br label %cache_loop

cache_loop:
  %ci = phi i32 [ 0, %cache_init ], [ %ci1, %cache_next ]
  %c_done = icmp sge i32 %ci, %ccnt
  br i1 %c_done, label %acquire_mlock, label %cache_chk

cache_chk:
  %ce = call ptr @meas_slot_ptr(i32 %ci)
  %ce_ok = icmp ne ptr %ce, null
  br i1 %ce_ok, label %cache_cmp, label %cache_next

cache_cmp:
  %cf7 = getelementptr inbounds %struct.MeasuredBSDF, ptr %ce, i64 0, i32 7
  %cpath = load ptr, ptr %cf7, align 8
  %chasp = icmp ne ptr %cpath, null
  br i1 %chasp, label %cache_eq, label %cache_next

cache_eq:
  %ceq = call i32 @lml_str_eq(ptr %path, ptr %cpath)
  %cmatch = icmp ne i32 %ceq, 0
  br i1 %cmatch, label %wait_ready_fast, label %cache_next

wait_ready_fast:
  %cf0 = getelementptr inbounds %struct.MeasuredBSDF, ptr %ce, i64 0, i32 0
  br label %wait_fast_loop
wait_fast_loop:
  %cvf = load atomic i32, ptr %cf0 acquire, align 4
  %c_ready = icmp sgt i32 %cvf, 0
  br i1 %c_ready, label %cache_hit, label %wait_fast_yield
wait_fast_yield:
  call void @lml_thread_yield()
  br label %wait_fast_loop

cache_hit:
  ret i32 %ci

cache_next:
  %ci1 = add nuw nsw i32 %ci, 1
  br label %cache_loop

acquire_mlock:
  %mcmpx = cmpxchg ptr @g_meas_lock, i32 0, i32 1 acquire monotonic
  %mgot = extractvalue { i32, i1 } %mcmpx, 1
  br i1 %mgot, label %locked_check, label %mlock_yield
mlock_yield:
  call void @lml_thread_yield()
  br label %acquire_mlock

locked_check:
  %cnt_lk = load i32, ptr @g_meas_cnt, align 4
  br i1 %p_nonnull, label %lk_scan_loop, label %reserve_slot

lk_scan_loop:
  %li = phi i32 [ 0, %locked_check ], [ %li1, %lk_scan_next ]
  %l_done = icmp sge i32 %li, %cnt_lk
  br i1 %l_done, label %reserve_slot, label %lk_scan_chk

lk_scan_chk:
  %lcidx32 = lshr i32 %li, 6
  %lcidx = zext i32 %lcidx32 to i64
  %lcp = getelementptr inbounds [1024 x ptr], ptr @g_meas_chunks, i64 0, i64 %lcidx
  %lchunk = load ptr, ptr %lcp, align 8
  %lsidx32 = and i32 %li, 63
  %lsidx = zext i32 %lsidx32 to i64
  %le = getelementptr inbounds %struct.MeasuredBSDF, ptr %lchunk, i64 %lsidx
  %lf7 = getelementptr inbounds %struct.MeasuredBSDF, ptr %le, i64 0, i32 7
  %lpath = load ptr, ptr %lf7, align 8
  %lhasp = icmp ne ptr %lpath, null
  br i1 %lhasp, label %lk_scan_eq, label %lk_scan_next

lk_scan_eq:
  %leq = call i32 @lml_str_eq(ptr %path, ptr %lpath)
  %lmatch = icmp ne i32 %leq, 0
  br i1 %lmatch, label %unlock_wait_existing, label %lk_scan_next

lk_scan_next:
  %li1 = add nuw nsw i32 %li, 1
  br label %lk_scan_loop

unlock_wait_existing:
  store atomic i32 0, ptr @g_meas_lock release, align 4
  %lf0 = getelementptr inbounds %struct.MeasuredBSDF, ptr %le, i64 0, i32 0
  br label %wait_lk_loop
wait_lk_loop:
  %lvf = load atomic i32, ptr %lf0 acquire, align 4
  %l_ready = icmp sgt i32 %lvf, 0
  br i1 %l_ready, label %ret_existing, label %wait_lk_yield
wait_lk_yield:
  call void @lml_thread_yield()
  br label %wait_lk_loop
ret_existing:
  ret i32 %li

reserve_slot:
  %full = icmp sge i32 %cnt_lk, 65536
  br i1 %full, label %unlock_neg, label %ensure_chunk

unlock_neg:
  store atomic i32 0, ptr @g_meas_lock release, align 4
  ret i32 -1

ensure_chunk:
  %rcidx32 = lshr i32 %cnt_lk, 6
  %rcidx = zext i32 %rcidx32 to i64
  %rcp = getelementptr inbounds [1024 x ptr], ptr @g_meas_chunks, i64 0, i64 %rcidx
  %rchunk0 = load ptr, ptr %rcp, align 8
  %need_chunk = icmp eq ptr %rchunk0, null
  br i1 %need_chunk, label %alloc_chunk, label %init_slot

alloc_chunk:
  %csz_p = getelementptr [64 x %struct.MeasuredBSDF], ptr null, i64 1
  %csz = ptrtoint ptr %csz_p to i64
  %rchunk_new = call ptr @lml_alloc_zero(i64 %csz)
  %chunk_oom = icmp eq ptr %rchunk_new, null
  br i1 %chunk_oom, label %unlock_neg, label %store_chunk

store_chunk:
  store atomic ptr %rchunk_new, ptr %rcp release, align 8
  br label %init_slot

init_slot:
  %rchunk = phi ptr [ %rchunk0, %ensure_chunk ], [ %rchunk_new, %store_chunk ]
  %id = add i32 %cnt_lk, 0
  %rsidx32 = and i32 %id, 63
  %rsidx = zext i32 %rsidx32 to i64
  %e = getelementptr inbounds %struct.MeasuredBSDF, ptr %rchunk, i64 %rsidx
  %f0 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 3
  %f4 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 4
  %f5 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 5
  %f6 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 6
  %f7 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 7
  %f8 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 8

  %path_dup = call ptr @meas_dup_cstr(ptr %path)
  store ptr %path_dup, ptr %f7, align 8
  %cnt1 = add nuw nsw i32 %cnt_lk, 1
  store atomic i32 %cnt1, ptr @g_meas_cnt release, align 4
  store atomic i32 0, ptr @g_meas_lock release, align 4

  %def_rgb = call %struct.Vec3f @pbrt_vec3_make(float 0.75, float 0.75, float 0.75)
  %p_null = icmp eq ptr %path, null
  br i1 %p_null, label %commit_def, label %read_f

read_f:
  %buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %no_f = icmp eq ptr %buf, null
  br i1 %no_f, label %commit_def, label %parse_hdr

parse_hdr:
  %len = load i64, ptr %flen, align 8
  %ok_ts = icmp uge i64 %len, 18
  br i1 %ok_ts, label %chk_tensor, label %chk_sc_sz

chk_tensor:
  %eq_tm = call i32 @bss_mem_eq(ptr %buf, ptr @s_tensor_magic, i64 12)
  %is_tm = icmp ne i32 %eq_tm, 0
  %v0_p = getelementptr i8, ptr %buf, i64 12
  %v1_p = getelementptr i8, ptr %buf, i64 13
  %tv0 = load i8, ptr %v0_p, align 1
  %tv1 = load i8, ptr %v1_p, align 1
  %tv_ok0 = icmp eq i8 %tv0, 1
  %tv_ok1 = icmp eq i8 %tv1, 0
  %tv_ok = and i1 %tv_ok0, %tv_ok1
  %do_tensor = and i1 %is_tm, %tv_ok
  br i1 %do_tensor, label %parse_tensor, label %chk_sc_sz

parse_tensor:
  %rgl_ptr = call ptr @rgl_parse_tensor(ptr %buf, i64 %len)
  call void @lml_free(ptr %buf)
  %rgl_ok = icmp ne ptr %rgl_ptr, null
  br i1 %rgl_ok, label %commit_rgl, label %commit_def

commit_rgl:
  br label %commit

chk_sc_sz:
  %ok_sz = icmp uge i64 %len, 16
  br i1 %ok_sz, label %chk_magic, label %free_def

chk_magic:
  ; Exact 8-byte "SCATFUN\x01" magic check (little-endian 0x014E554654414353)
  %magic = load i64, ptr %buf, align 1
  %is_sc = icmp eq i64 %magic, 94106423438984019
  br i1 %is_sc, label %chk_ver, label %free_def

chk_ver:
  %ver_p = getelementptr i8, ptr %buf, i64 8
  %nf_p = getelementptr i8, ptr %buf, i64 12
  %ver = load i32, ptr %ver_p, align 1
  %n_fields_raw = load i32, ptr %nf_p, align 1
  %ver_ok = icmp eq i32 %ver, 1
  %nf_pos = icmp sgt i32 %n_fields_raw, 0
  %nf_cap = icmp sle i32 %n_fields_raw, 64
  %hdr_ok0 = and i1 %ver_ok, %nf_pos
  %hdr_ok = and i1 %hdr_ok0, %nf_cap
  br i1 %hdr_ok, label %field_loop, label %free_valid2

field_loop:
  %fi = phi i32 [ 0, %chk_ver ], [ %fi1, %field_next ]
  %pos = phi i64 [ 16, %chk_ver ], [ %pos_next, %field_next ]
  %n_th = phi i32 [ 0, %chk_ver ], [ %n_th_n, %field_next ]
  %n_td = phi i32 [ 0, %chk_ver ], [ %n_td_n, %field_next ]
  %n_pd = phi i32 [ 0, %chk_ver ], [ %n_pd_n, %field_next ]
  %au_acc = phi float [ 0.125, %chk_ver ], [ %au_n, %field_next ]
  %av_acc = phi float [ 0.125, %chk_ver ], [ %av_n, %field_next ]
  %has_alp = phi i1 [ false, %chk_ver ], [ %has_alp_n, %field_next ]
  %rgb_acc = phi %struct.Vec3f [ %def_rgb, %chk_ver ], [ %rgb_n, %field_next ]

  %f_done = icmp sge i32 %fi, %n_fields_raw
  %p_eof = icmp uge i64 %pos, %len
  %f_stop = or i1 %f_done, %p_eof
  br i1 %f_stop, label %parse_done, label %read_desc

read_desc:
  %nl_p = getelementptr i8, ptr %buf, i64 %pos
  %nl8 = load i8, ptr %nl_p, align 1
  %nl = zext i8 %nl8 to i64
  %name_off = add i64 %pos, 1
  %meta_off = add i64 %name_off, %nl
  %shape_off = add i64 %meta_off, 10
  %meta_ov = icmp ugt i64 %shape_off, %len
  br i1 %meta_ov, label %parse_done, label %read_meta

read_meta:
  %ndim_p = getelementptr i8, ptr %buf, i64 %meta_off
  %dtype_off = add i64 %meta_off, 1
  %dtype_p = getelementptr i8, ptr %buf, i64 %dtype_off
  %doff_off = add i64 %meta_off, 2
  %doff_p = getelementptr i8, ptr %buf, i64 %doff_off
  %ndim8 = load i8, ptr %ndim_p, align 1
  %dtype8 = load i8, ptr %dtype_p, align 1
  %data_off = load i64, ptr %doff_p, align 1
  %ndim = zext i8 %ndim8 to i64
  %ndim_bad = icmp ugt i64 %ndim, 8
  %sh_bytes = shl i64 %ndim, 3
  %pos_next = add i64 %shape_off, %sh_bytes
  %sh_ov = icmp ugt i64 %pos_next, %len
  %desc_bad = or i1 %ndim_bad, %sh_ov
  br i1 %desc_bad, label %parse_done, label %eval_field

eval_field:
  %has_d0 = icmp uge i64 %ndim, 1
  br i1 %has_d0, label %ld_sh0, label %sh0_z
ld_sh0:
  %sh0_p = getelementptr i8, ptr %buf, i64 %shape_off
  %sh0_v = load i64, ptr %sh0_p, align 1
  br label %sh0_ok
sh0_z:
  br label %sh0_ok
sh0_ok:
  %sh0 = phi i64 [ %sh0_v, %ld_sh0 ], [ 0, %sh0_z ]
  %sh0_cl0 = icmp ugt i64 %sh0, 4096
  %sh0_cl1 = select i1 %sh0_cl0, i64 4096, i64 %sh0
  %sh0_i32 = trunc i64 %sh0_cl1 to i32
  %name_ptr = getelementptr i8, ptr %buf, i64 %name_off

  ; Match field names safely
  %is_l7 = icmp eq i64 %nl, 7
  br i1 %is_l7, label %chk_l7, label %chk_l5

chk_l7:
  %eq_thi = call i32 @bss_mem_eq(ptr %name_ptr, ptr @s_mf_theta_i, i64 7)
  %b_thi = icmp ne i32 %eq_thi, 0
  br i1 %b_thi, label %set_thi, label %chk_spec
set_thi:
  br label %field_next
chk_spec:
  %eq_sp = call i32 @bss_mem_eq(ptr %name_ptr, ptr @s_mf_spectra, i64 7)
  %b_sp = icmp ne i32 %eq_sp, 0
  br i1 %b_sp, label %read_refl, label %field_next

chk_l5:
  %is_l5 = icmp eq i64 %nl, 5
  br i1 %is_l5, label %chk_l5_m, label %chk_l3
chk_l5_m:
  %eq_phi = call i32 @bss_mem_eq(ptr %name_ptr, ptr @s_mf_phi_i, i64 5)
  %b_phi = icmp ne i32 %eq_phi, 0
  br i1 %b_phi, label %set_phi, label %chk_alp
set_phi:
  br label %field_next
chk_alp:
  %eq_alp = call i32 @bss_mem_eq(ptr %name_ptr, ptr @s_mf_alpha, i64 5)
  %b_alp = icmp ne i32 %eq_alp, 0
  br i1 %b_alp, label %read_alpha, label %chk_sig
chk_sig:
  %eq_sig = call i32 @bss_mem_eq(ptr %name_ptr, ptr @s_mf_sigma, i64 5)
  %b_sig = icmp ne i32 %eq_sig, 0
  %not_ha = xor i1 %has_alp, true
  %do_sig = and i1 %b_sig, %not_ha
  br i1 %do_sig, label %read_sigma, label %field_next

chk_l3:
  %is_l3 = icmp eq i64 %nl, 3
  br i1 %is_l3, label %chk_ndf, label %chk_l9
chk_ndf:
  %eq_ndf = call i32 @bss_mem_eq(ptr %name_ptr, ptr @s_mf_ndf, i64 3)
  %b_ndf = icmp ne i32 %eq_ndf, 0
  br i1 %b_ndf, label %set_ndf, label %field_next
set_ndf:
  br label %field_next

chk_l9:
  %is_l9 = icmp eq i64 %nl, 9
  br i1 %is_l9, label %chk_lum, label %field_next
chk_lum:
  %eq_lum = call i32 @bss_mem_eq(ptr %name_ptr, ptr @s_mf_luminance, i64 9)
  %b_lum = icmp ne i32 %eq_lum, 0
  br i1 %b_lum, label %read_refl, label %field_next

read_alpha:
  %is_f32_a = icmp eq i8 %dtype8, 10
  %ok_d_a0 = icmp ule i64 %data_off, %len
  %rem_a = sub i64 %len, %data_off
  %ok_d_a1 = icmp uge i64 %rem_a, 4
  %ok_a01 = and i1 %is_f32_a, %ok_d_a0
  %ok_a = and i1 %ok_a01, %ok_d_a1
  br i1 %ok_a, label %do_ra, label %field_next
do_ra:
  %ap0 = getelementptr i8, ptr %buf, i64 %data_off
  %a0_raw = load float, ptr %ap0, align 1
  %a0_cl = call float @bss_clamp_nan(float %a0_raw, float 0x3F747AE140000000, float 1.0) ; [0.005, 1.0]
  %has_a1_0 = icmp uge i64 %sh0, 2
  %has_a1_1 = icmp uge i64 %rem_a, 8
  %has_a1 = and i1 %has_a1_0, %has_a1_1
  br i1 %has_a1, label %ld_a1, label %use_a0
ld_a1:
  %ap1_off = add i64 %data_off, 4
  %ap1 = getelementptr i8, ptr %buf, i64 %ap1_off
  %a1_raw = load float, ptr %ap1, align 1
  %a1_cl = call float @bss_clamp_nan(float %a1_raw, float 0x3F747AE140000000, float 1.0)
  br label %field_next
use_a0:
  br label %field_next

read_sigma:
  %is_f32_s = icmp eq i8 %dtype8, 10
  %ok_d_s0 = icmp ule i64 %data_off, %len
  %rem_s = sub i64 %len, %data_off
  %ok_d_s1 = icmp uge i64 %rem_s, 4
  %ok_s01 = and i1 %is_f32_s, %ok_d_s0
  %ok_s = and i1 %ok_s01, %ok_d_s1
  br i1 %ok_s, label %do_rs, label %field_next
do_rs:
  %sp0 = getelementptr i8, ptr %buf, i64 %data_off
  %s0_raw = load float, ptr %sp0, align 1
  %s0_pos = fcmp ogt float %s0_raw, 0.0
  %s0_fin = fcmp olt float %s0_raw, 10.0
  %s0_ok = and i1 %s0_pos, %s0_fin
  %s0_cl = call float @bss_clamp_nan(float %s0_raw, float 0x3F747AE140000000, float 1.0)
  %s0_use = select i1 %s0_ok, float %s0_cl, float %au_acc
  br label %field_next

read_refl:
  %is_f32_r = icmp eq i8 %dtype8, 10
  %ok_d_r0 = icmp ule i64 %data_off, %len
  %rem_r = sub i64 %len, %data_off
  %ok_d_r1 = icmp uge i64 %rem_r, 4
  %ok_r01 = and i1 %is_f32_r, %ok_d_r0
  %ok_r = and i1 %ok_r01, %ok_d_r1
  br i1 %ok_r, label %do_rr_init, label %field_next
do_rr_init:
  %n_avail = lshr i64 %rem_r, 2
  %n_cap0 = icmp ugt i64 %n_avail, 16
  %n_samp = select i1 %n_cap0, i64 16, i64 %n_avail
  br label %rr_loop
rr_loop:
  %ri = phi i64 [ 0, %do_rr_init ], [ %ri1, %rr_loop ]
  %rsum = phi float [ 0.0, %do_rr_init ], [ %rsum1, %rr_loop ]
  %rcnt = phi i32 [ 0, %do_rr_init ], [ %rcnt1, %rr_loop ]
  %roff_b = shl i64 %ri, 2
  %roff = add i64 %data_off, %roff_b
  %rp = getelementptr i8, ptr %buf, i64 %roff
  %rv_raw = load float, ptr %rp, align 1
  %rv_ge0 = fcmp oge float %rv_raw, 0.0
  %rv_le1 = fcmp ole float %rv_raw, 2.0
  %rv_ok = and i1 %rv_ge0, %rv_le1
  %rv_cl = call float @bss_clamp_nan(float %rv_raw, float 0.0, float 1.0)
  %rsum_add = fadd float %rsum, %rv_cl
  %rsum1 = select i1 %rv_ok, float %rsum_add, float %rsum
  %rcnt_add = add i32 %rcnt, 1
  %rcnt1 = select i1 %rv_ok, i32 %rcnt_add, i32 %rcnt
  %ri1 = add i64 %ri, 1
  %rmore = icmp ult i64 %ri1, %n_samp
  br i1 %rmore, label %rr_loop, label %rr_done
rr_done:
  %has_r = icmp sgt i32 %rcnt1, 0
  br i1 %has_r, label %rr_avg, label %field_next
rr_avg:
  %rcf = sitofp i32 %rcnt1 to float
  %ravg0 = fdiv float %rsum1, %rcf
  %ravg = call float @bss_clamp_nan(float %ravg0, float 0x3FA99999A0000000, float 0x3FEF5C2900000000) ; [0.05, 0.98]
  %rgb_est = call %struct.Vec3f @pbrt_vec3_make(float %ravg, float %ravg, float %ravg)
  br label %field_next

field_next:
  %n_th_n = phi i32 [ %sh0_i32, %set_thi ], [ %n_th, %chk_spec ], [ %n_th, %set_phi ], [ %n_th, %chk_sig ], [ %n_th, %chk_ndf ], [ %n_th, %set_ndf ], [ %n_th, %chk_l9 ], [ %n_th, %chk_lum ], [ %n_th, %read_alpha ], [ %n_th, %ld_a1 ], [ %n_th, %use_a0 ], [ %n_th, %read_sigma ], [ %n_th, %do_rs ], [ %n_th, %read_refl ], [ %n_th, %rr_done ], [ %n_th, %rr_avg ]
  %n_td_n = phi i32 [ %n_td, %set_thi ], [ %n_td, %chk_spec ], [ %n_td, %set_phi ], [ %n_td, %chk_sig ], [ %n_td, %chk_ndf ], [ %sh0_i32, %set_ndf ], [ %n_td, %chk_l9 ], [ %n_td, %chk_lum ], [ %n_td, %read_alpha ], [ %n_td, %ld_a1 ], [ %n_td, %use_a0 ], [ %n_td, %read_sigma ], [ %n_td, %do_rs ], [ %n_td, %read_refl ], [ %n_td, %rr_done ], [ %n_td, %rr_avg ]
  %n_pd_n = phi i32 [ %n_pd, %set_thi ], [ %n_pd, %chk_spec ], [ %sh0_i32, %set_phi ], [ %n_pd, %chk_sig ], [ %n_pd, %chk_ndf ], [ %n_pd, %set_ndf ], [ %n_pd, %chk_l9 ], [ %n_pd, %chk_lum ], [ %n_pd, %read_alpha ], [ %n_pd, %ld_a1 ], [ %n_pd, %use_a0 ], [ %n_pd, %read_sigma ], [ %n_pd, %do_rs ], [ %n_pd, %read_refl ], [ %n_pd, %rr_done ], [ %n_pd, %rr_avg ]
  %au_n = phi float [ %au_acc, %set_thi ], [ %au_acc, %chk_spec ], [ %au_acc, %set_phi ], [ %au_acc, %chk_sig ], [ %au_acc, %chk_ndf ], [ %au_acc, %set_ndf ], [ %au_acc, %chk_l9 ], [ %au_acc, %chk_lum ], [ %au_acc, %read_alpha ], [ %a0_cl, %ld_a1 ], [ %a0_cl, %use_a0 ], [ %au_acc, %read_sigma ], [ %s0_use, %do_rs ], [ %au_acc, %read_refl ], [ %au_acc, %rr_done ], [ %au_acc, %rr_avg ]
  %av_n = phi float [ %av_acc, %set_thi ], [ %av_acc, %chk_spec ], [ %av_acc, %set_phi ], [ %av_acc, %chk_sig ], [ %av_acc, %chk_ndf ], [ %av_acc, %set_ndf ], [ %av_acc, %chk_l9 ], [ %av_acc, %chk_lum ], [ %av_acc, %read_alpha ], [ %a1_cl, %ld_a1 ], [ %a0_cl, %use_a0 ], [ %av_acc, %read_sigma ], [ %s0_use, %do_rs ], [ %av_acc, %read_refl ], [ %av_acc, %rr_done ], [ %av_acc, %rr_avg ]
  %has_alp_n = phi i1 [ %has_alp, %set_thi ], [ %has_alp, %chk_spec ], [ %has_alp, %set_phi ], [ %has_alp, %chk_sig ], [ %has_alp, %chk_ndf ], [ %has_alp, %set_ndf ], [ %has_alp, %chk_l9 ], [ %has_alp, %chk_lum ], [ %has_alp, %read_alpha ], [ true, %ld_a1 ], [ true, %use_a0 ], [ %has_alp, %read_sigma ], [ %has_alp, %do_rs ], [ %has_alp, %read_refl ], [ %has_alp, %rr_done ], [ %has_alp, %rr_avg ]
  %rgb_n = phi %struct.Vec3f [ %rgb_acc, %set_thi ], [ %rgb_acc, %chk_spec ], [ %rgb_acc, %set_phi ], [ %rgb_acc, %chk_sig ], [ %rgb_acc, %chk_ndf ], [ %rgb_acc, %set_ndf ], [ %rgb_acc, %chk_l9 ], [ %rgb_acc, %chk_lum ], [ %rgb_acc, %read_alpha ], [ %rgb_acc, %ld_a1 ], [ %rgb_acc, %use_a0 ], [ %rgb_acc, %read_sigma ], [ %rgb_acc, %do_rs ], [ %rgb_acc, %read_refl ], [ %rgb_acc, %rr_done ], [ %rgb_est, %rr_avg ]
  %fi1 = add i32 %fi, 1
  br label %field_loop

parse_done:
  call void @lml_free(ptr %buf)
  br label %commit

free_valid2:
  call void @lml_free(ptr %buf)
  br label %commit

free_def:
  call void @lml_free(ptr %buf)
  br label %commit_def

commit_def:
  br label %commit

commit:
  %fin_vf = phi i32 [ 3, %commit_rgl ], [ 2, %parse_done ], [ 2, %free_valid2 ], [ 1, %commit_def ]
  %fin_th = phi i32 [ 0, %commit_rgl ], [ %n_th, %parse_done ], [ 0, %free_valid2 ], [ 0, %commit_def ]
  %fin_td = phi i32 [ 0, %commit_rgl ], [ %n_td, %parse_done ], [ 0, %free_valid2 ], [ 0, %commit_def ]
  %fin_pd = phi i32 [ 0, %commit_rgl ], [ %n_pd, %parse_done ], [ 0, %free_valid2 ], [ 0, %commit_def ]
  %fin_au = phi float [ 0.125, %commit_rgl ], [ %au_acc, %parse_done ], [ 0.125, %free_valid2 ], [ 0.125, %commit_def ]
  %fin_av = phi float [ 0.125, %commit_rgl ], [ %av_acc, %parse_done ], [ 0.125, %free_valid2 ], [ 0.125, %commit_def ]
  %fin_rgb = phi %struct.Vec3f [ %def_rgb, %commit_rgl ], [ %rgb_acc, %parse_done ], [ %def_rgb, %free_valid2 ], [ %def_rgb, %commit_def ]
  %fin_rgl = phi ptr [ %rgl_ptr, %commit_rgl ], [ null, %parse_done ], [ null, %free_valid2 ], [ null, %commit_def ]

  store i32 %fin_th, ptr %f1, align 4
  store i32 %fin_td, ptr %f2, align 4
  store i32 %fin_pd, ptr %f3, align 4
  store float %fin_au, ptr %f4, align 4
  store float %fin_av, ptr %f5, align 4
  store %struct.Vec3f %fin_rgb, ptr %f6, align 4
  store ptr %fin_rgl, ptr %f8, align 8
  store atomic i32 %fin_vf, ptr %f0 release, align 4
  ret i32 %id
}

define internal ptr @meas_get_rgl(ptr captures(none) %mat) nounwind memory(read) alwaysinline {
entry:
  %t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %mid = load i32, ptr %t0p, align 4
  %e = call ptr @meas_slot_ptr(i32 %mid)
  %valid = icmp ne ptr %e, null
  br i1 %valid, label %chk_slot, label %ret_null
chk_slot:
  %f0 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 0
  %vflag = load atomic i32, ptr %f0 acquire, align 4
  %is_rgl = icmp eq i32 %vflag, 3
  br i1 %is_rgl, label %ld_rgl, label %ret_null
ld_rgl:
  %f8 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 8
  %rgl = load ptr, ptr %f8, align 8
  ret ptr %rgl
ret_null:
  ret ptr null
}

define dso_local <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr captures(none) %mat, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, ptr captures(none) %out_pdf) nounwind {
entry:
  %has_pdf = icmp ne ptr %out_pdf, null
  %m_null = icmp eq ptr %mat, null
  br i1 %m_null, label %ret0, label %chk_rgl
chk_rgl:
  %rgl = call ptr @meas_get_rgl(ptr %mat)
  %has_rgl = icmp ne ptr %rgl, null
  br i1 %has_rgl, label %do_rgl, label %chk_h
do_rgl:
  %rf = call <4 x float> @rgl_bsdf_f_and_pdf(ptr %rgl, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, ptr %out_pdf)
  ret <4 x float> %rf
chk_h:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %prod = fmul float %woz, %wiz
  %same = fcmp ogt float %prod, 0.0
  br i1 %same, label %eval, label %ret0
ret0:
  br i1 %has_pdf, label %ret0_p, label %ret0_done
ret0_p:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret0_done
ret0_done:
  ret <4 x float> zeroinitializer
eval:
  %t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %mid = load i32, ptr %t0p, align 4
  %e = call ptr @meas_slot_ptr(i32 %mid)
  %valid = icmp ne ptr %e, null
  br i1 %valid, label %chk_slot, label %use_def
chk_slot:
  %f0 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 0
  %vflag = load atomic i32, ptr %f0 acquire, align 4
  %is_init = icmp sgt i32 %vflag, 0
  br i1 %is_init, label %ld_tbl, label %use_def
ld_tbl:
  %f4 = getelementptr %struct.MeasuredBSDF, ptr %e, i64 0, i32 4
  %f5 = getelementptr %struct.MeasuredBSDF, ptr %e, i64 0, i32 5
  %f6 = getelementptr %struct.MeasuredBSDF, ptr %e, i64 0, i32 6
  %au_raw = load float, ptr %f4, align 4
  %av_raw = load float, ptr %f5, align 4
  %au_t = call float @bss_safe_alpha(float %au_raw)
  %av_t = call float @bss_safe_alpha(float %av_raw)
  %rgb_t = load %struct.Vec3f, ptr %f6, align 4
  br label %comp
use_def:
  %def_c = call %struct.Vec3f @pbrt_vec3_make(float 0.75, float 0.75, float 0.75)
  br label %comp
comp:
  %au = phi float [ %au_t, %ld_tbl ], [ 0.125, %use_def ]
  %av = phi float [ %av_t, %ld_tbl ], [ 0.125, %use_def ]
  %rgb = phi %struct.Vec3f [ %rgb_t, %ld_tbl ], [ %def_c, %use_def ]
  %alb = call <4 x float> @pbrt_rgb_to_albedo_spec4(%struct.Vec3f %rgb, <4 x float> %lams)
  %tr0 = insertvalue %struct.TrowbridgeReitz undef, float %au, 0
  %tr = insertvalue %struct.TrowbridgeReitz %tr0, float %av, 1
  %cwo = call float @llvm.fabs.f32(float %woz)
  %cwi = call float @llvm.fabs.f32(float %wiz)
  %d4 = fmul float 4.0, %cwo
  %den = fmul float %d4, %cwi
  %den_ok = fcmp ogt float %den, 0.0
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %ix = extractvalue %struct.Vec3f %wi, 0
  %iy = extractvalue %struct.Vec3f %wi, 1
  %hx = fadd float %wx, %ix
  %hy = fadd float %wy, %iy
  %hz = fadd float %woz, %wiz
  %h2a = fmul float %hx, %hx
  %h2b = call float @llvm.fmuladd.f32(float %hy, float %hy, float %h2a)
  %h2 = call float @llvm.fmuladd.f32(float %hz, float %hz, float %h2b)
  %hl = call float @llvm.sqrt.f32(float %h2)
  %hok = fcmp ogt float %hl, 0.0
  %go_ok = and i1 %hok, %den_ok
  br i1 %go_ok, label %do_tr, label %ret0
do_tr:
  %ihl = fdiv float 1.0, %hl
  %ns = fcmp olt float %hz, 0.0
  %sg = select i1 %ns, float -1.0, float 1.0
  %sh = fmul float %ihl, %sg
  %hxn = fmul float %hx, %sh
  %hyn = fmul float %hy, %sh
  %hzn = fmul float %hz, %sh
  %wm = call %struct.Vec3f @pbrt_vec3_make(float %hxn, float %hyn, float %hzn)
  %D = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wi)
  %lo1 = fadd float 1.0, %lo
  %loli1 = fadd float %lo1, %li
  %den_g = fmul float %den, %loli1
  %sp = fdiv float %D, %den_g
  %vsp = call <4 x float> @splat4_b(float %sp)
  %f_s = fmul <4 x float> %alb, %vsp
  br i1 %has_pdf, label %do_tr_pdf, label %done_tr
do_tr_pdf:
  %d0 = fmul float %wx, %hxn
  %d1 = call float @llvm.fmuladd.f32(float %wy, float %hyn, float %d0)
  %dt = call float @llvm.fmuladd.f32(float %woz, float %hzn, float %d1)
  %adt = call float @llvm.fabs.f32(float %dt)
  %adt_ok = fcmp ogt float %adt, 0.0
  %pden = fmul float %d4, %lo1
  %p_raw = fdiv float %D, %pden
  %p_val = select i1 %adt_ok, float %p_raw, float 0.0
  store float %p_val, ptr %out_pdf, align 4
  br label %done_tr
done_tr:
  ret <4 x float> %f_s
}

define dso_local <4 x float> @pbrt_measured_bsdf_f(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams) nounwind {
entry:
  %f = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, ptr null)
  ret <4 x float> %f
}

define internal %struct.TrowbridgeReitz @meas_get_tr(ptr captures(none) %mat) nounwind memory(read) {
entry:
  %m_null = icmp eq ptr %mat, null
  br i1 %m_null, label %def, label %chk_id
chk_id:
  %t0p = getelementptr inbounds %struct.PbrtMaterial, ptr %mat, i64 0, i32 1
  %mid = load i32, ptr %t0p, align 4
  %e = call ptr @meas_slot_ptr(i32 %mid)
  %valid = icmp ne ptr %e, null
  br i1 %valid, label %chk_slot, label %def
chk_slot:
  %f0 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 0
  %vflag = load atomic i32, ptr %f0 acquire, align 4
  %is_init = icmp sgt i32 %vflag, 0
  br i1 %is_init, label %ld, label %def
ld:
  %f4 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 4
  %f5 = getelementptr inbounds %struct.MeasuredBSDF, ptr %e, i64 0, i32 5
  %au_t = load float, ptr %f4, align 4
  %av_t = load float, ptr %f5, align 4
  %au = call float @bss_safe_alpha(float %au_t)
  %av = call float @bss_safe_alpha(float %av_t)
  %tr0 = insertvalue %struct.TrowbridgeReitz undef, float %au, 0
  %tr = insertvalue %struct.TrowbridgeReitz %tr0, float %av, 1
  ret %struct.TrowbridgeReitz %tr
def:
  %d0 = insertvalue %struct.TrowbridgeReitz undef, float 0.125, 0
  %d1 = insertvalue %struct.TrowbridgeReitz %d0, float 0.125, 1
  ret %struct.TrowbridgeReitz %d1
}

define dso_local float @pbrt_measured_bsdf_pdf(ptr captures(none) %mat, %struct.Vec3f %wo, %struct.Vec3f %wi) nounwind memory(read) {
entry:
  %m_null = icmp eq ptr %mat, null
  br i1 %m_null, label %ret0, label %chk_rgl
chk_rgl:
  %rgl = call ptr @meas_get_rgl(ptr %mat)
  %has_rgl = icmp ne ptr %rgl, null
  br i1 %has_rgl, label %do_rgl, label %chk_h
do_rgl:
  %rp = call float @rgl_bsdf_pdf(ptr %rgl, %struct.Vec3f %wo, %struct.Vec3f %wi)
  ret float %rp
chk_h:
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %prod = fmul float %woz, %wiz
  %same = fcmp ogt float %prod, 0.0
  br i1 %same, label %eval, label %ret0
ret0:
  ret float 0.0
eval:
  %tr = call %struct.TrowbridgeReitz @meas_get_tr(ptr %mat)
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %ix = extractvalue %struct.Vec3f %wi, 0
  %iy = extractvalue %struct.Vec3f %wi, 1
  %hx = fadd float %wx, %ix
  %hy = fadd float %wy, %iy
  %hz = fadd float %woz, %wiz
  %h2a = fmul float %hx, %hx
  %h2b = call float @llvm.fmuladd.f32(float %hy, float %hy, float %h2a)
  %h2 = call float @llvm.fmuladd.f32(float %hz, float %hz, float %h2b)
  %hl = call float @llvm.sqrt.f32(float %h2)
  %hok = fcmp ogt float %hl, 0.0
  br i1 %hok, label %do_p, label %ret0
do_p:
  %ihl = fdiv float 1.0, %hl
  %ns = fcmp olt float %hz, 0.0
  %sg = select i1 %ns, float -1.0, float 1.0
  %sh = fmul float %ihl, %sg
  %hxn = fmul float %hx, %sh
  %hyn = fmul float %hy, %sh
  %hzn = fmul float %hz, %sh
  %wm = call %struct.Vec3f @pbrt_vec3_make(float %hxn, float %hyn, float %hzn)
  %dwm = call float @pbrt_tr_d_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wm)
  %d0 = fmul float %wx, %hxn
  %d1 = call float @llvm.fmuladd.f32(float %wy, float %hyn, float %d0)
  %dt = call float @llvm.fmuladd.f32(float %woz, float %hzn, float %d1)
  %adt = call float @llvm.fabs.f32(float %dt)
  %den = fmul float 4.0, %adt
  %den_ok = fcmp ogt float %den, 0.0
  br i1 %den_ok, label %do_p_ok, label %ret0
do_p_ok:
  %pdf = fdiv float %dwm, %den
  ret float %pdf
}

define dso_local %struct.BSDFSample @pbrt_measured_bsdf_sample(ptr %mat, %struct.Vec3f %wo, %struct.Vec2f %u, <4 x float> %lams) nounwind {
entry:
  %pdf_a = alloca float, align 4
  %m_null = icmp eq ptr %mat, null
  br i1 %m_null, label %ret0, label %chk_rgl
chk_rgl:
  %rgl = call ptr @meas_get_rgl(ptr %mat)
  %has_rgl = icmp ne ptr %rgl, null
  br i1 %has_rgl, label %do_rgl, label %go
do_rgl:
  %rs = call %struct.BSDFSample @rgl_bsdf_sample(ptr %rgl, %struct.Vec3f %wo, %struct.Vec2f %u, <4 x float> %lams)
  ret %struct.BSDFSample %rs
go:
  %tr = call %struct.TrowbridgeReitz @meas_get_tr(ptr %mat)
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %wi = call %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %woz = extractvalue %struct.Vec3f %wo, 2
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %pr = fmul float %woz, %wiz
  %ok = fcmp ogt float %pr, 0.0
  br i1 %ok, label %eval, label %ret0
eval:
  %f = call <4 x float> @pbrt_measured_bsdf_f_and_pdf(ptr %mat, %struct.Vec3f %wo, %struct.Vec3f %wi, <4 x float> %lams, ptr %pdf_a)
  %pdf = load float, ptr %pdf_a, align 4
  %pok = fcmp ogt float %pdf, 0.0
  br i1 %pok, label %emit, label %ret0
emit:
  %r0 = insertvalue %struct.BSDFSample undef, <4 x float> %f, 0
  %r1 = insertvalue %struct.BSDFSample %r0, %struct.Vec3f %wi, 1
  %r2 = insertvalue %struct.BSDFSample %r1, float %pdf, 2
  %r3 = insertvalue %struct.BSDFSample %r2, i32 1, 3
  %r4 = insertvalue %struct.BSDFSample %r3, float 1.0, 4
  ret %struct.BSDFSample %r4
ret0:
  ret %struct.BSDFSample zeroinitializer
}

!0 = !{}
