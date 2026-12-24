; lib/core/film_camera.ll -- PixelFilter (Box/Triangle/Gaussian/Mitchell/LanczosSinc),
; RGBFilm (PixelSensor XYZ*CIE_Y_integral -> RGBFromXYZ matching pbrt-v4),
; Camera (Perspective/Orthographic/Spherical with DOF), and Samplers
; (ZSobol/Independent/Halton/Sobol/PaddedSobol/PMJ02BN/Stratified).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TextureDiffs = type { <4 x float>, %struct.Vec3f, %struct.Vec3f }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SurfaceInteraction = type {
  %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f,
  %struct.Vec3f, %struct.Vec3f, %struct.Vec2f,
  float, i32, i32, i32, i32, i32, i32,
  %struct.Vec3f, %struct.Vec3f, ; shading dndu, dndv
  %struct.Vec3f, %struct.Vec3f  ; shading dpdu, dpdv (5,6 stay geometric)
}
%struct.PbrtCamMinDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtRayDiff = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.PbrtRNG = type { i64, i64 }
%struct.PbrtImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }

; 0:kind (0=Box,1=Triangle,2=Gaussian,3=Mitchell,4=LanczosSinc)
; 1:radius_x, 2:radius_y, 3:param_a (sigma/B/tau), 4:param_b (C)
%struct.PbrtFilter = type { i32, float, float, float, float }

; 0:width, 1:height, 2:x0, 3:y0, 4:x1, 5:y1, 6:imaging_ratio, 7:max_component,
; 8:packed film flags (see below), 9:pixels (double* w*h*4),
; 10:splats (double* w*h*3 or null), 11:filter
%struct.FilmOptions = type { float, ptr, i32, float, float }
%struct.PbrtFilm = type {
  i32, i32, i32, i32, i32, i32,
  float, float, i32, ptr, ptr, %struct.PbrtFilter,
  %struct.FilmOptions, ptr
}

; 0:kind (0=Perspective,1=Orthographic,2=Spherical),
; 1:render_from_camera, 2:fov_deg, 3:tan_half_fov,
; 4:sw_x0, 5:sw_x1, 6:sw_y0, 7:sw_y1,
; 8:lens_radius, 9:focal_distance, 10:shutter_open, 11:shutter_close,
; 12:res_x, 13:res_y, 14:medium_id, 15:render origin in world coordinates
%struct.PbrtCamera = type {
  i32, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}

; 0:kind (0=ZSobol,1=Independent,2=Halton,3=Sobol,4=PaddedSobol,5=PMJ02BN,6=Stratified),
; 1:spp, 2:seed, 3:log2_spp | (resolution_bits << 8), 4:sequence_index,
; 5:dim, 6:px, 7:py, 8:sample_idx, 9:rng or ZSobol metadata,
; 10/11:Halton scales or Sobol block tag (-1=invalid)/reserved, 12:Sobol block.
%struct.PbrtSampler = type {
  i32, i32, i32, i32, i64, i32, i32, i32, i32, %struct.PbrtRNG, i32, i32, [8 x float]
}
%struct.FilmToImgCtx = type {
  ptr, ptr, ptr, ptr, i64, i64, i32, i32, i32, float, float
}
; Immutable per-filter tables. 0: state (0=free,1=building,2=ready),
; 1..5: key (kind,rx,ry,pa,pb_eff), 6..7: nx,ny, 8: process-lifetime table.
; The marginal CDF and row integrals precede ny pairs of {x CDF, signed f/PDF}.
%struct.FilterSamplerSlot = type { i32, i32, i32, i32, i32, i32, i32, i32, ptr }
@g_flt_cache = internal global [16 x %struct.FilterSamplerSlot] zeroinitializer, align 64

declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare void @lml_free(ptr)
declare void @lml_thread_yield()
declare float @llvm.fabs.f32(float)
declare float @llvm.floor.f32(float)
declare double @llvm.fabs.f64(double)
declare float @llvm.sqrt.f32(float)
declare float @llvm.fmuladd.f32(float, float, float)
declare float @llvm.fma.f32(float, float, float)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare i32 @llvm.ctlz.i32(i32, i1)
declare i64 @llvm.ctlz.i64(i64, i1)
declare i32 @llvm.bitreverse.i32(i32)
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare i32 @lml_parallel_num_threads()

declare float @lml_sinf(float)
declare float @lml_cosf(float)
declare float @lml_tanf(float)
declare float @pbrt_fast_exp(float) nounwind memory(none)
declare ptr @lml_alloc_zero(i64)
declare float @lml_erff(float)
declare float @pbrt_clampf(float, float, float)
declare float @lml_lerpf(float, float, float)
declare float @lml_safe_sqrtf(float)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len(%struct.Vec3f) nounwind memory(none)
declare float @pbrt_diff_of_products(float, float, float, float) nounwind memory(none)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_to_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f)
declare void @pbrt_mat3_mul(ptr, ptr, ptr)
declare i32 @pbrt_mat3_invert(ptr, ptr)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f)

declare i32 @lml_str_eq(ptr, ptr) nounwind memory(read)
declare ptr @pbrt_spectrum_cie_xyz_lut() nounwind memory(none)
declare %struct.Vec3f @pbrt_swl_to_lut4(ptr noalias captures(none), <4 x float>, %struct.SampledWavelengths) nounwind memory(read)
declare %struct.Vec3f @pbrt_swl_to_xyz_unscaled(<4 x float>, %struct.SampledWavelengths) nounwind memory(read)
declare float @pbrt_blackbody_normalized(float, float)
declare ptr @pbrt_colorspace_srgb() nounwind memory(read)
declare ptr @pbrt_find_named_spectrum(ptr, ptr, ptr) nounwind
@g_spec_CIE_X = external constant [471 x float]
@g_spec_CIE_Y = external constant [471 x float]
@g_spec_CIE_Z = external constant [471 x float]
@g_spec_CIE_S_lambda = external constant [107 x float]
@g_spec_CIE_S0 = external constant [107 x float]
@g_spec_CIE_S1 = external constant [107 x float]
@g_spec_CIE_S2 = external constant [107 x float]
%struct.PbrtSensorDesc = type { ptr, ptr, ptr, ptr }
@g_sn_0_n = private unnamed_addr constant [15 x i8] c"canon_eos_100d\00", align 1
@g_sn_0_r = private unnamed_addr constant [17 x i8] c"canon_eos_100d_r\00", align 1
@g_sn_0_g = private unnamed_addr constant [17 x i8] c"canon_eos_100d_g\00", align 1
@g_sn_0_b = private unnamed_addr constant [17 x i8] c"canon_eos_100d_b\00", align 1
@g_sn_1_n = private unnamed_addr constant [19 x i8] c"canon_eos_1dx_mkii\00", align 1
@g_sn_1_r = private unnamed_addr constant [21 x i8] c"canon_eos_1dx_mkii_r\00", align 1
@g_sn_1_g = private unnamed_addr constant [21 x i8] c"canon_eos_1dx_mkii_g\00", align 1
@g_sn_1_b = private unnamed_addr constant [21 x i8] c"canon_eos_1dx_mkii_b\00", align 1
@g_sn_2_n = private unnamed_addr constant [15 x i8] c"canon_eos_200d\00", align 1
@g_sn_2_r = private unnamed_addr constant [17 x i8] c"canon_eos_200d_r\00", align 1
@g_sn_2_g = private unnamed_addr constant [17 x i8] c"canon_eos_200d_g\00", align 1
@g_sn_2_b = private unnamed_addr constant [17 x i8] c"canon_eos_200d_b\00", align 1
@g_sn_3_n = private unnamed_addr constant [20 x i8] c"canon_eos_200d_mkii\00", align 1
@g_sn_3_r = private unnamed_addr constant [22 x i8] c"canon_eos_200d_mkii_r\00", align 1
@g_sn_3_g = private unnamed_addr constant [22 x i8] c"canon_eos_200d_mkii_g\00", align 1
@g_sn_3_b = private unnamed_addr constant [22 x i8] c"canon_eos_200d_mkii_b\00", align 1
@g_sn_4_n = private unnamed_addr constant [13 x i8] c"canon_eos_5d\00", align 1
@g_sn_4_r = private unnamed_addr constant [15 x i8] c"canon_eos_5d_r\00", align 1
@g_sn_4_g = private unnamed_addr constant [15 x i8] c"canon_eos_5d_g\00", align 1
@g_sn_4_b = private unnamed_addr constant [15 x i8] c"canon_eos_5d_b\00", align 1
@g_sn_5_n = private unnamed_addr constant [18 x i8] c"canon_eos_5d_mkii\00", align 1
@g_sn_5_r = private unnamed_addr constant [20 x i8] c"canon_eos_5d_mkii_r\00", align 1
@g_sn_5_g = private unnamed_addr constant [20 x i8] c"canon_eos_5d_mkii_g\00", align 1
@g_sn_5_b = private unnamed_addr constant [20 x i8] c"canon_eos_5d_mkii_b\00", align 1
@g_sn_6_n = private unnamed_addr constant [19 x i8] c"canon_eos_5d_mkiii\00", align 1
@g_sn_6_r = private unnamed_addr constant [21 x i8] c"canon_eos_5d_mkiii_r\00", align 1
@g_sn_6_g = private unnamed_addr constant [21 x i8] c"canon_eos_5d_mkiii_g\00", align 1
@g_sn_6_b = private unnamed_addr constant [21 x i8] c"canon_eos_5d_mkiii_b\00", align 1
@g_sn_7_n = private unnamed_addr constant [18 x i8] c"canon_eos_5d_mkiv\00", align 1
@g_sn_7_r = private unnamed_addr constant [20 x i8] c"canon_eos_5d_mkiv_r\00", align 1
@g_sn_7_g = private unnamed_addr constant [20 x i8] c"canon_eos_5d_mkiv_g\00", align 1
@g_sn_7_b = private unnamed_addr constant [20 x i8] c"canon_eos_5d_mkiv_b\00", align 1
@g_sn_8_n = private unnamed_addr constant [14 x i8] c"canon_eos_5ds\00", align 1
@g_sn_8_r = private unnamed_addr constant [16 x i8] c"canon_eos_5ds_r\00", align 1
@g_sn_8_g = private unnamed_addr constant [16 x i8] c"canon_eos_5ds_g\00", align 1
@g_sn_8_b = private unnamed_addr constant [16 x i8] c"canon_eos_5ds_b\00", align 1
@g_sn_9_n = private unnamed_addr constant [12 x i8] c"canon_eos_m\00", align 1
@g_sn_9_r = private unnamed_addr constant [14 x i8] c"canon_eos_m_r\00", align 1
@g_sn_9_g = private unnamed_addr constant [14 x i8] c"canon_eos_m_g\00", align 1
@g_sn_9_b = private unnamed_addr constant [14 x i8] c"canon_eos_m_b\00", align 1
@g_sn_10_n = private unnamed_addr constant [19 x i8] c"hasselblad_l1d_20c\00", align 1
@g_sn_10_r = private unnamed_addr constant [21 x i8] c"hasselblad_l1d_20c_r\00", align 1
@g_sn_10_g = private unnamed_addr constant [21 x i8] c"hasselblad_l1d_20c_g\00", align 1
@g_sn_10_b = private unnamed_addr constant [21 x i8] c"hasselblad_l1d_20c_b\00", align 1
@g_sn_11_n = private unnamed_addr constant [11 x i8] c"nikon_d810\00", align 1
@g_sn_11_r = private unnamed_addr constant [13 x i8] c"nikon_d810_r\00", align 1
@g_sn_11_g = private unnamed_addr constant [13 x i8] c"nikon_d810_g\00", align 1
@g_sn_11_b = private unnamed_addr constant [13 x i8] c"nikon_d810_b\00", align 1
@g_sn_12_n = private unnamed_addr constant [11 x i8] c"nikon_d850\00", align 1
@g_sn_12_r = private unnamed_addr constant [13 x i8] c"nikon_d850_r\00", align 1
@g_sn_12_g = private unnamed_addr constant [13 x i8] c"nikon_d850_g\00", align 1
@g_sn_12_b = private unnamed_addr constant [13 x i8] c"nikon_d850_b\00", align 1
@g_sn_13_n = private unnamed_addr constant [15 x i8] c"sony_ilce_6400\00", align 1
@g_sn_13_r = private unnamed_addr constant [17 x i8] c"sony_ilce_6400_r\00", align 1
@g_sn_13_g = private unnamed_addr constant [17 x i8] c"sony_ilce_6400_g\00", align 1
@g_sn_13_b = private unnamed_addr constant [17 x i8] c"sony_ilce_6400_b\00", align 1
@g_sn_14_n = private unnamed_addr constant [14 x i8] c"sony_ilce_7m3\00", align 1
@g_sn_14_r = private unnamed_addr constant [16 x i8] c"sony_ilce_7m3_r\00", align 1
@g_sn_14_g = private unnamed_addr constant [16 x i8] c"sony_ilce_7m3_g\00", align 1
@g_sn_14_b = private unnamed_addr constant [16 x i8] c"sony_ilce_7m3_b\00", align 1
@g_sn_15_n = private unnamed_addr constant [15 x i8] c"sony_ilce_7rm3\00", align 1
@g_sn_15_r = private unnamed_addr constant [17 x i8] c"sony_ilce_7rm3_r\00", align 1
@g_sn_15_g = private unnamed_addr constant [17 x i8] c"sony_ilce_7rm3_g\00", align 1
@g_sn_15_b = private unnamed_addr constant [17 x i8] c"sony_ilce_7rm3_b\00", align 1
@g_sn_16_n = private unnamed_addr constant [12 x i8] c"sony_ilce_9\00", align 1
@g_sn_16_r = private unnamed_addr constant [14 x i8] c"sony_ilce_9_r\00", align 1
@g_sn_16_g = private unnamed_addr constant [14 x i8] c"sony_ilce_9_g\00", align 1
@g_sn_16_b = private unnamed_addr constant [14 x i8] c"sony_ilce_9_b\00", align 1
@g_sensor_descs = private unnamed_addr constant [17 x %struct.PbrtSensorDesc] [
  %struct.PbrtSensorDesc { ptr @g_sn_0_n, ptr @g_sn_0_r, ptr @g_sn_0_g, ptr @g_sn_0_b },
  %struct.PbrtSensorDesc { ptr @g_sn_1_n, ptr @g_sn_1_r, ptr @g_sn_1_g, ptr @g_sn_1_b },
  %struct.PbrtSensorDesc { ptr @g_sn_2_n, ptr @g_sn_2_r, ptr @g_sn_2_g, ptr @g_sn_2_b },
  %struct.PbrtSensorDesc { ptr @g_sn_3_n, ptr @g_sn_3_r, ptr @g_sn_3_g, ptr @g_sn_3_b },
  %struct.PbrtSensorDesc { ptr @g_sn_4_n, ptr @g_sn_4_r, ptr @g_sn_4_g, ptr @g_sn_4_b },
  %struct.PbrtSensorDesc { ptr @g_sn_5_n, ptr @g_sn_5_r, ptr @g_sn_5_g, ptr @g_sn_5_b },
  %struct.PbrtSensorDesc { ptr @g_sn_6_n, ptr @g_sn_6_r, ptr @g_sn_6_g, ptr @g_sn_6_b },
  %struct.PbrtSensorDesc { ptr @g_sn_7_n, ptr @g_sn_7_r, ptr @g_sn_7_g, ptr @g_sn_7_b },
  %struct.PbrtSensorDesc { ptr @g_sn_8_n, ptr @g_sn_8_r, ptr @g_sn_8_g, ptr @g_sn_8_b },
  %struct.PbrtSensorDesc { ptr @g_sn_9_n, ptr @g_sn_9_r, ptr @g_sn_9_g, ptr @g_sn_9_b },
  %struct.PbrtSensorDesc { ptr @g_sn_10_n, ptr @g_sn_10_r, ptr @g_sn_10_g, ptr @g_sn_10_b },
  %struct.PbrtSensorDesc { ptr @g_sn_11_n, ptr @g_sn_11_r, ptr @g_sn_11_g, ptr @g_sn_11_b },
  %struct.PbrtSensorDesc { ptr @g_sn_12_n, ptr @g_sn_12_r, ptr @g_sn_12_g, ptr @g_sn_12_b },
  %struct.PbrtSensorDesc { ptr @g_sn_13_n, ptr @g_sn_13_r, ptr @g_sn_13_g, ptr @g_sn_13_b },
  %struct.PbrtSensorDesc { ptr @g_sn_14_n, ptr @g_sn_14_r, ptr @g_sn_14_g, ptr @g_sn_14_b },
  %struct.PbrtSensorDesc { ptr @g_sn_15_n, ptr @g_sn_15_r, ptr @g_sn_15_g, ptr @g_sn_15_b },
  %struct.PbrtSensorDesc { ptr @g_sn_16_n, ptr @g_sn_16_r, ptr @g_sn_16_g, ptr @g_sn_16_b }
], align 8
@g_sensor_lut_buf = internal global [17 x [472 x <4 x float>]] zeroinitializer, align 16
@g_sensor_lut_ready = internal global [17 x i32] zeroinitializer, align 4
@g_s_d65 = private unnamed_addr constant [13 x i8] c"stdillum-D65\00", align 1
@g_cc_swatches = private unnamed_addr constant [24 x [36 x float]] [
  [36 x float] [
    float 0x3FAC28F5C0000000, float 0x3FADB22D00000000, float 0x3FAF3B6460000000, float 0x3FAFBE76C0000000, float 0x3FAFBE76C0000000, float 0x3FAFBE76C0000000,
    float 0x3FAFBE76C0000000, float 0x3FAFBE76C0000000, float 0x3FAFBE76C0000000, float 0x3FAFBE76C0000000, float 0x3FAFBE76C0000000, float 0x3FB020C4A0000000,
    float 0x3FB0A3D700000000, float 0x3FB1EB8520000000, float 0x3FB374BC60000000, float 0x3FB4395820000000, float 0x3FB4BC6A80000000, float 0x3FB5810620000000,
    float 0x3FB74BC6A0000000, float 0x3FBA5E3540000000, float 0x3FBE76C8C0000000, float 0x3FC126E980000000, float 0x3FC24DD300000000, float 0x3FC2D0E560000000,
    float 0x3FC353F7C0000000, float 0x3FC4395820000000, float 0x3FC5810620000000, float 0x3FC6E978E0000000, float 0x3FC8106240000000, float 0x3FC851EB80000000,
    float 0x3FC7CED920000000, float 0x3FC72B0200000000, float 0x3FC74BC6A0000000, float 0x3FC7EF9DC0000000, float 0x3FC9168720000000, float 0x3FCAC08320000000
  ],
  [36 x float] [
    float 0x3FBDF3B640000000, float 0x3FC24DD300000000, float 0x3FC6666660000000, float 0x3FC872B020000000, float 0x3FC9168720000000, float 0x3FC978D500000000,
    float 0x3FCA1CAC00000000, float 0x3FCB439580000000, float 0x3FCD2F1AA0000000, float 0x3FD0106240000000, float 0x3FD1EB8520000000, float 0x3FD3C6A7E0000000,
    float 0x3FD50E5600000000, float 0x3FD54FDF40000000, float 0x3FD428F5C0000000, float 0x3FD24DD300000000, float 0x3FD178D500000000, float 0x3FD1A9FBE0000000,
    float 0x3FD1BA5E40000000, float 0x3FD27EF9E0000000, float 0x3FD5B22D00000000, float 0x3FDAE147A0000000, float 0x3FDF3B6460000000, float 0x3FE0CCCCC0000000,
    float 0x3FE178D500000000, float 0x3FE1FBE760000000, float 0x3FE27EF9E0000000, float 0x3FE30A3D80000000, float 0x3FE3958100000000, float 0x3FE4000000000000,
    float 0x3FE46A7F00000000, float 0x3FE4FDF3C0000000, float 0x3FE5B22D00000000, float 0x3FE6666660000000, float 0x3FE6F1AA00000000, float 0x3FE77CEDA0000000
  ],
  [36 x float] [
    float 0x3FC0A3D700000000, float 0x3FC6A7EFA0000000, float 0x3FD0106240000000, float 0x3FD3958100000000, float 0x3FD4BC6A80000000, float 0x3FD51EB860000000,
    float 0x3FD54FDF40000000, float 0x3FD52F1AA0000000, float 0x3FD4AC0840000000, float 0x3FD3E76C80000000, float 0x3FD3126EA0000000, float 0x3FD23D70A0000000,
    float 0x3FD1374BC0000000, float 0x3FD0000000000000, float 0x3FCD916880000000, float 0x3FCB645A20000000, float 0x3FC978D500000000, float 0x3FC7AE1480000000,
    float 0x3FC5A1CAC0000000, float 0x3FC4189380000000, float 0x3FC3126EA0000000, float 0x3FC28F5C20000000, float 0x3FC22D0E60000000, float 0x3FC20C49C0000000,
    float 0x3FC20C49C0000000, float 0x3FC20C49C0000000, float 0x3FC24DD300000000, float 0x3FC2D0E560000000, float 0x3FC374BC60000000, float 0x3FC3B645A0000000,
    float 0x3FC3333340000000, float 0x3FC26E9780000000, float 0x3FC16872C0000000, float 0x3FC0E56040000000, float 0x3FC147AE20000000, float 0x3FC2D0E560000000
  ],
  [36 x float] [
    float 0x3FAA1CAC00000000, float 0x3FABA5E360000000, float 0x3FACAC0840000000, float 0x3FAD2F1AA0000000, float 0x3FADB22D00000000, float 0x3FAE353F80000000,
    float 0x3FAEB851E0000000, float 0x3FAF3B6460000000, float 0x3FAFBE76C0000000, float 0x3FB020C4A0000000, float 0x3FB0A3D700000000, float 0x3FB126E980000000,
    float 0x3FB3333340000000, float 0x3FB9DB22E0000000, float 0x3FC28F5C20000000, float 0x3FC6C8B440000000, float 0x3FC78D4FE0000000, float 0x3FC5C28F60000000,
    float 0x3FC3126EA0000000, float 0x3FC10624E0000000, float 0x3FBF3B6460000000, float 0x3FBD70A3E0000000, float 0x3FBBE76C80000000, float 0x3FBAE147A0000000,
    float 0x3FBA9FBE80000000, float 0x3FBB22D0E0000000, float 0x3FBBE76C80000000, float 0x3FBCAC0840000000, float 0x3FBD2F1AA0000000, float 0x3FBD2F1AA0000000,
    float 0x3FBCAC0840000000, float 0x3FBCAC0840000000, float 0x3FBD70A3E0000000, float 0x3FBEB851E0000000, float 0x3FC0000000000000, float 0x3FC0A3D700000000
  ],
  [36 x float] [
    float 0x3FC26E9780000000, float 0x3FC9581060000000, float 0x3FD2D0E560000000, float 0x3FD8000000000000, float 0x3FDA1CAC00000000, float 0x3FDAF1AA00000000,
    float 0x3FDB439580000000, float 0x3FDB439580000000, float 0x3FDAD0E560000000, float 0x3FD9CAC080000000, float 0x3FD8418940000000, float 0x3FD624DD20000000,
    float 0x3FD3E76C80000000, float 0x3FD1FBE760000000, float 0x3FD0418940000000, float 0x3FCD4FDF40000000, float 0x3FCB645A20000000, float 0x3FCA9FBE80000000,
    float 0x3FC9DB22E0000000, float 0x3FC8D4FE00000000, float 0x3FC8B43960000000, float 0x3FC99999A0000000, float 0x3FCB645A20000000, float 0x3FCD70A3E0000000,
    float 0x3FCED91680000000, float 0x3FD0418940000000, float 0x3FD1DB22E0000000, float 0x3FD4083120000000, float 0x3FD645A1C0000000, float 0x3FD76C8B40000000,
    float 0x3FD76C8B40000000, float 0x3FD6F9DB20000000, float 0x3FD6E978E0000000, float 0x3FD75C2900000000, float 0x3FD820C4A0000000, float 0x3FD978D500000000
  ],
  [36 x float] [
    float 0x3FC16872C0000000, float 0x3FC6E978E0000000, float 0x3FCF9DB220000000, float 0x3FD3020C40000000, float 0x3FD47AE140000000, float 0x3FD5916880000000,
    float 0x3FD6B851E0000000, float 0x3FD8624DE0000000, float 0x3FDAD0E560000000, float 0x3FDDD2F1A0000000, float 0x3FE051EB80000000, float 0x3FE178D500000000,
    float 0x3FE224DD20000000, float 0x3FE25E3540000000, float 0x3FE2353F80000000, float 0x3FE1A1CAC0000000, float 0x3FE0C49BA0000000, float 0x3FDF3B6460000000,
    float 0x3FDC7AE140000000, float 0x3FD99999A0000000, float 0x3FD6666660000000, float 0x3FD322D0E0000000, float 0x3FD020C4A0000000, float 0x3FCC49BA60000000,
    float 0x3FCA1CAC00000000, float 0x3FC9168720000000, float 0x3FC872B020000000, float 0x3FC8106240000000, float 0x3FC872B020000000, float 0x3FC978D500000000,
    float 0x3FCB22D0E0000000, float 0x3FCC8B43A0000000, float 0x3FCDB22D00000000, float 0x3FCDD2F1A0000000, float 0x3FCD4FDF40000000, float 0x3FCD4FDF40000000
  ],
  [36 x float] [
    float 0x3FABA5E360000000, float 0x3FABA5E360000000, float 0x3FAB22D0E0000000, float 0x3FABA5E360000000, float 0x3FABA5E360000000, float 0x3FAC28F5C0000000,
    float 0x3FAC28F5C0000000, float 0x3FAC28F5C0000000, float 0x3FACAC0840000000, float 0x3FAD2F1AA0000000, float 0x3FADB22D00000000, float 0x3FAF3B6460000000,
    float 0x3FB16872C0000000, float 0x3FB6C8B440000000, float 0x3FC0000000000000, float 0x3FC3B645A0000000, float 0x3FC645A1C0000000, float 0x3FC978D500000000,
    float 0x3FCFBE76C0000000, float 0x3FD570A3E0000000, float 0x3FDC6A7F00000000, float 0x3FE1374BC0000000, float 0x3FE2C8B440000000, float 0x3FE30A3D80000000,
    float 0x3FE2E978E0000000, float 0x3FE2C8B440000000, float 0x3FE2B020C0000000, float 0x3FE2B020C0000000, float 0x3FE2E147A0000000, float 0x3FE34BC6A0000000,
    float 0x3FE3D70A40000000, float 0x3FE472B020000000, float 0x3FE4F5C280000000, float 0x3FE5374BC0000000, float 0x3FE5374BC0000000, float 0x3FE5581060000000
  ],
  [36 x float] [
    float 0x3FBF3B6460000000, float 0x3FC4FDF3C0000000, float 0x3FCD4FDF40000000, float 0x3FD24DD300000000, float 0x3FD4ED9160000000, float 0x3FD71A9FC0000000,
    float 0x3FD8D4FE00000000, float 0x3FD99999A0000000, float 0x3FD9168720000000, float 0x3FD72B0200000000, float 0x3FD4395820000000, float 0x3FD0A3D700000000,
    float 0x3FCAC08320000000, float 0x3FC5810620000000, float 0x3FC1A9FBE0000000, float 0x3FBDF3B640000000, float 0x3FBA9FBE80000000, float 0x3FB89374C0000000,
    float 0x3FB70A3D80000000, float 0x3FB60418A0000000, float 0x3FB5810620000000, float 0x3FB5810620000000, float 0x3FB5810620000000, float 0x3FB5810620000000,
    float 0x3FB5810620000000, float 0x3FB5C28F60000000, float 0x3FB70A3D80000000, float 0x3FB9168720000000, float 0x3FBBE76C80000000, float 0x3FBF7CEDA0000000,
    float 0x3FC24DD300000000, float 0x3FC5A1CAC0000000, float 0x3FCA3D70A0000000, float 0x3FCF3B6460000000, float 0x3FD25E3540000000, float 0x3FD53F7CE0000000
  ],
  [36 x float] [
    float 0x3FB89374C0000000, float 0x3FBD70A3E0000000, float 0x3FC0C49BA0000000, float 0x3FC147AE20000000, float 0x3FC10624E0000000, float 0x3FC0E56040000000,
    float 0x3FC0A3D700000000, float 0x3FC0624DE0000000, float 0x3FC0000000000000, float 0x3FBEB851E0000000, float 0x3FBD70A3E0000000, float 0x3FBC28F5C0000000,
    float 0x3FBAE147A0000000, float 0x3FB99999A0000000, float 0x3FB851EB80000000, float 0x3FB7CED920000000, float 0x3FB78D4FE0000000, float 0x3FB7CED920000000,
    float 0x3FB89374C0000000, float 0x3FBBA5E360000000, float 0x3FC3F7CEE0000000, float 0x3FD0F5C280000000, float 0x3FD9893740000000, float 0x3FE0000000000000,
    float 0x3FE1CAC080000000, float 0x3FE2872B00000000, float 0x3FE2D0E560000000, float 0x3FE2E978E0000000, float 0x3FE2F9DB20000000, float 0x3FE3020C40000000,
    float 0x3FE322D0E0000000, float 0x3FE3439580000000, float 0x3FE36C8B40000000, float 0x3FE37CEDA0000000, float 0x3FE37CEDA0000000, float 0x3FE3851EC0000000
  ],
  [36 x float] [
    float 0x3FB78D4FE0000000, float 0x3FBDB22D00000000, float 0x3FC2B020C0000000, float 0x3FC5A1CAC0000000, float 0x3FC6C8B440000000, float 0x3FC624DD20000000,
    float 0x3FC4395820000000, float 0x3FC1CAC080000000, float 0x3FBE76C8C0000000, float 0x3FB9DB22E0000000, float 0x3FB645A1C0000000, float 0x3FB3333340000000,
    float 0x3FB0E56040000000, float 0x3FAEB851E0000000, float 0x3FACAC0840000000, float 0x3FAB22D0E0000000, float 0x3FAA1CAC00000000, float 0x3FAA1CAC00000000,
    float 0x3FAA9FBE80000000, float 0x3FAA9FBE80000000, float 0x3FAA1CAC00000000, float 0x3FAA9FBE80000000, float 0x3FADB22D00000000, float 0x3FB2B020C0000000,
    float 0x3FB89374C0000000, float 0x3FBE76C8C0000000, float 0x3FC20C49C0000000, float 0x3FC53F7CE0000000, float 0x3FC8D4FE00000000, float 0x3FCD0E5600000000,
    float 0x3FD0F5C280000000, float 0x3FD3C6A7E0000000, float 0x3FD6B851E0000000, float 0x3FD9581060000000, float 0x3FDBE76C80000000, float 0x3FDE978D40000000
  ],
  [36 x float] [
    float 0x3FAF3B6460000000, float 0x3FAF3B6460000000, float 0x3FAFBE76C0000000, float 0x3FB020C4A0000000, float 0x3FB0624DE0000000, float 0x3FB0E56040000000,
    float 0x3FB1A9FBE0000000, float 0x3FB3333340000000, float 0x3FB5C28F60000000, float 0x3FBAE147A0000000, float 0x3FC1CAC080000000, float 0x3FC89374C0000000,
    float 0x3FD1581060000000, float 0x3FD8106240000000, float 0x3FDE76C8C0000000, float 0x3FE0FDF3C0000000, float 0x3FE1916880000000, float 0x3FE178D500000000,
    float 0x3FE0E56040000000, float 0x3FE020C4A0000000, float 0x3FDE24DD20000000, float 0x3FDB645A20000000, float 0x3FD8624DE0000000, float 0x3FD6353F80000000,
    float 0x3FD4ED9160000000, float 0x3FD45A1CA0000000, float 0x3FD3F7CEE0000000, float 0x3FD3D70A40000000, float 0x3FD4189380000000, float 0x3FD4ED9160000000,
    float 0x3FD6147AE0000000, float 0x3FD73B6460000000, float 0x3FD8106240000000, float 0x3FD8624DE0000000, float 0x3FD83126E0000000, float 0x3FD8418940000000
  ],
  [36 x float] [
    float 0x3FB020C4A0000000, float 0x3FB020C4A0000000, float 0x3FB020C4A0000000, float 0x3FB0624DE0000000, float 0x3FB0624DE0000000, float 0x3FB0624DE0000000,
    float 0x3FB0A3D700000000, float 0x3FB0E56040000000, float 0x3FB126E980000000, float 0x3FB16872C0000000, float 0x3FB22D0E60000000, float 0x3FB374BC60000000,
    float 0x3FB645A1C0000000, float 0x3FC0000000000000, float 0x3FCA5E3540000000, float 0x3FD3851EC0000000, float 0x3FD8831260000000, float 0x3FDB958100000000,
    float 0x3FDE0418A0000000, float 0x3FE09374C0000000, float 0x3FE22D0E60000000, float 0x3FE36C8B40000000, float 0x3FE4189380000000, float 0x3FE4624DE0000000,
    float 0x3FE47AE140000000, float 0x3FE48B43A0000000, float 0x3FE4A3D700000000, float 0x3FE4BC6A80000000, float 0x3FE4D4FE00000000, float 0x3FE4E56040000000,
    float 0x3FE50624E0000000, float 0x3FE53F7CE0000000, float 0x3FE5893740000000, float 0x3FE5C28F60000000, float 0x3FE5E35400000000, float 0x3FE60418A0000000
  ],
  [36 x float] [
    float 0x3FB0E56040000000, float 0x3FB4395820000000, float 0x3FBA1CAC00000000, float 0x3FC2B020C0000000, float 0x3FC99999A0000000, float 0x3FCF3B6460000000,
    float 0x3FD20C49C0000000, float 0x3FD3C6A7E0000000, float 0x3FD3B645A0000000, float 0x3FD1CAC080000000, float 0x3FCD916880000000, float 0x3FC6C8B440000000,
    float 0x3FC0A3D700000000, float 0x3FB8106240000000, float 0x3FB1EB8520000000, float 0x3FABA5E360000000, float 0x3FA78D4FE0000000, float 0x3FA5810620000000,
    float 0x3FA3F7CEE0000000, float 0x3FA374BC60000000, float 0x3FA374BC60000000, float 0x3FA374BC60000000, float 0x3FA374BC60000000, float 0x3FA3F7CEE0000000,
    float 0x3FA3F7CEE0000000, float 0x3FA47AE140000000, float 0x3FA4FDF3C0000000, float 0x3FA5810620000000, float 0x3FA6872B00000000, float 0x3FA70A3D80000000,
    float 0x3FA78D4FE0000000, float 0x3FA78D4FE0000000, float 0x3FA89374C0000000, float 0x3FAA9FBE80000000, float 0x3FAD2F1AA0000000, float 0x3FB0A3D700000000
  ],
  [36 x float] [
    float 0x3FAA9FBE80000000, float 0x3FAB22D0E0000000, float 0x3FABA5E360000000, float 0x3FAC28F5C0000000, float 0x3FAD2F1AA0000000, float 0x3FAE353F80000000,
    float 0x3FAF3B6460000000, float 0x3FB0E56040000000, float 0x3FB3333340000000, float 0x3FB7CED920000000, float 0x3FC0000000000000, float 0x3FC6C8B440000000,
    float 0x3FCF7CEDA0000000, float 0x3FD3A5E360000000, float 0x3FD5916880000000, float 0x3FD5604180000000, float 0x3FD449BA60000000, float 0x3FD2C08320000000,
    float 0x3FD0C49BA0000000, float 0x3FCD70A3E0000000, float 0x3FC9581060000000, float 0x3FC51EB860000000, float 0x3FC147AE20000000, float 0x3FBD70A3E0000000,
    float 0x3FBA9FBE80000000, float 0x3FB9168720000000, float 0x3FB8106240000000, float 0x3FB78D4FE0000000, float 0x3FB7CED920000000, float 0x3FB8D4FE00000000,
    float 0x3FBA1CAC00000000, float 0x3FBBA5E360000000, float 0x3FBCED9160000000, float 0x3FBD70A3E0000000, float 0x3FBD2F1AA0000000, float 0x3FBD2F1AA0000000
  ],
  [36 x float] [
    float 0x3FA99999A0000000, float 0x3FA9168720000000, float 0x3FA89374C0000000, float 0x3FA8106240000000, float 0x3FA8106240000000, float 0x3FA8106240000000,
    float 0x3FA8106240000000, float 0x3FA8106240000000, float 0x3FA78D4FE0000000, float 0x3FA70A3D80000000, float 0x3FA6872B00000000, float 0x3FA6872B00000000,
    float 0x3FA70A3D80000000, float 0x3FA78D4FE0000000, float 0x3FA8106240000000, float 0x3FA89374C0000000, float 0x3FA9168720000000, float 0x3FA99999A0000000,
    float 0x3FABA5E360000000, float 0x3FAEB851E0000000, float 0x3FB26E9780000000, float 0x3FBA9FBE80000000, float 0x3FC6C8B440000000, float 0x3FD3F7CEE0000000,
    float 0x3FDDE35400000000, float 0x3FE2978D40000000, float 0x3FE49BA5E0000000, float 0x3FE59999A0000000, float 0x3FE6147AE0000000, float 0x3FE6560420000000,
    float 0x3FE6978D40000000, float 0x3FE6E147A0000000, float 0x3FE72B0200000000, float 0x3FE75C2900000000, float 0x3FE77CEDA0000000, float 0x3FE79DB220000000
  ],
  [36 x float] [
    float 0x3FADB22D00000000, float 0x3FABA5E360000000, float 0x3FAA9FBE80000000, float 0x3FAA9FBE80000000, float 0x3FAB22D0E0000000, float 0x3FABA5E360000000,
    float 0x3FACAC0840000000, float 0x3FAE353F80000000, float 0x3FB126E980000000, float 0x3FB4BC6A80000000, float 0x3FBB645A20000000, float 0x3FC374BC60000000,
    float 0x3FCCCCCCC0000000, float 0x3FD5810620000000, float 0x3FDD916880000000, float 0x3FE1E35400000000, float 0x3FE3B645A0000000, float 0x3FE4CCCCC0000000,
    float 0x3FE5810620000000, float 0x3FE6353F80000000, float 0x3FE6B851E0000000, float 0x3FE722D0E0000000, float 0x3FE7645A20000000, float 0x3FE7A5E360000000,
    float 0x3FE7DF3B60000000, float 0x3FE8106240000000, float 0x3FE8418940000000, float 0x3FE872B020000000, float 0x3FE89BA5E0000000, float 0x3FE8AC0840000000,
    float 0x3FE8D4FE00000000, float 0x3FE90624E0000000, float 0x3FE947AE20000000, float 0x3FE978D500000000, float 0x3FE9916880000000, float 0x3FE9BA5E40000000
  ],
  [36 x float] [
    float 0x3FC28F5C20000000, float 0x3FC8F5C280000000, float 0x3FD21CAC00000000, float 0x3FD624DD20000000, float 0x3FD72B0200000000, float 0x3FD6A7EFA0000000,
    float 0x3FD5604180000000, float 0x3FD3958100000000, float 0x3FD1A9FBE0000000, float 0x3FCFBE76C0000000, float 0x3FCBE76C80000000, float 0x3FC851EB80000000,
    float 0x3FC5810620000000, float 0x3FC3126EA0000000, float 0x3FC0418940000000, float 0x3FBB645A20000000, float 0x3FB99999A0000000, float 0x3FBA1CAC00000000,
    float 0x3FBA9FBE80000000, float 0x3FBBE76C80000000, float 0x3FC1893740000000, float 0x3FC99999A0000000, float 0x3FD28F5C20000000, float 0x3FD99999A0000000,
    float 0x3FE0831260000000, float 0x3FE3AE1480000000, float 0x3FE5FBE760000000, float 0x3FE76C8B40000000, float 0x3FE851EB80000000, float 0x3FE8C49BA0000000,
    float 0x3FE90E5600000000, float 0x3FE9604180000000, float 0x3FE9B22D00000000, float 0x3FE9FBE760000000, float 0x3FEA24DD20000000, float 0x3FEA666660000000
  ],
  [36 x float] [
    float 0x3FBBA5E360000000, float 0x3FC20C49C0000000, float 0x3FC89374C0000000, float 0x3FCE353F80000000, float 0x3FD0B43960000000, float 0x3FD24DD300000000,
    float 0x3FD449BA60000000, float 0x3FD6978D40000000, float 0x3FD8F5C280000000, float 0x3FDB439580000000, float 0x3FDC8B43A0000000, float 0x3FDC6A7F00000000,
    float 0x3FDB126EA0000000, float 0x3FD8A3D700000000, float 0x3FD5916880000000, float 0x3FD21CAC00000000, float 0x3FCD916880000000, float 0x3FC7AE1480000000,
    float 0x3FC2B020C0000000, float 0x3FBE353F80000000, float 0x3FB9DB22E0000000, float 0x3FB70A3D80000000, float 0x3FB4FDF3C0000000, float 0x3FB374BC60000000,
    float 0x3FB2F1AA00000000, float 0x3FB2B020C0000000, float 0x3FB2B020C0000000, float 0x3FB2F1AA00000000, float 0x3FB374BC60000000, float 0x3FB3B645A0000000,
    float 0x3FB374BC60000000, float 0x3FB3333340000000, float 0x3FB2B020C0000000, float 0x3FB26E9780000000, float 0x3FB2F1AA00000000, float 0x3FB4395820000000
  ],
  [36 x float] [
    float 0x3FC83126E0000000, float 0x3FD051EB80000000, float 0x3FDB126EA0000000, float 0x3FE51EB860000000, float 0x3FE9F3B640000000, float 0x3FEB958100000000,
    float 0x3FEC106240000000, float 0x3FEC49BA60000000, float 0x3FEC831260000000, float 0x3FECAC0840000000, float 0x3FECC49BA0000000, float 0x3FECED9160000000,
    float 0x3FED0624E0000000, float 0x3FED168720000000, float 0x3FED26E980000000, float 0x3FED1EB860000000, float 0x3FED26E980000000, float 0x3FED3F7CE0000000,
    float 0x3FED374BC0000000, float 0x3FED4FDF40000000, float 0x3FED47AE20000000, float 0x3FED4FDF40000000, float 0x3FED3F7CE0000000, float 0x3FED47AE20000000,
    float 0x3FED604180000000, float 0x3FED6872C0000000, float 0x3FED78D500000000, float 0x3FED893740000000, float 0x3FED916880000000, float 0x3FED810620000000,
    float 0x3FED810620000000, float 0x3FED9999A0000000, float 0x3FEDA9FBE0000000, float 0x3FEDC28F60000000, float 0x3FEDC28F60000000, float 0x3FEDDB22E0000000
  ],
  [36 x float] [
    float 0x3FC5E35400000000, float 0x3FCDB22D00000000, float 0x3FD75C2900000000, float 0x3FE0395820000000, float 0x3FE224DD20000000, float 0x3FE2A7EFA0000000,
    float 0x3FE2D0E560000000, float 0x3FE2E147A0000000, float 0x3FE2E978E0000000, float 0x3FE2E147A0000000, float 0x3FE2D0E560000000, float 0x3FE2D0E560000000,
    float 0x3FE2D91680000000, float 0x3FE2D91680000000, float 0x3FE2E978E0000000, float 0x3FE2E147A0000000, float 0x3FE2E147A0000000, float 0x3FE2E147A0000000,
    float 0x3FE2D91680000000, float 0x3FE2E978E0000000, float 0x3FE2E147A0000000, float 0x3FE2E147A0000000, float 0x3FE2C8B440000000, float 0x3FE2B851E0000000,
    float 0x3FE2A7EFA0000000, float 0x3FE28F5C20000000, float 0x3FE27EF9E0000000, float 0x3FE26E9780000000, float 0x3FE25E3540000000, float 0x3FE24DD300000000,
    float 0x3FE245A1C0000000, float 0x3FE2353F80000000, float 0x3FE22D0E60000000, float 0x3FE22D0E60000000, float 0x3FE21CAC00000000, float 0x3FE21CAC00000000
  ],
  [36 x float] [
    float 0x3FC26E9780000000, float 0x3FC89374C0000000, float 0x3FD16872C0000000, float 0x3FD52F1AA0000000, float 0x3FD6666660000000, float 0x3FD6D91680000000,
    float 0x3FD71A9FC0000000, float 0x3FD73B6460000000, float 0x3FD73B6460000000, float 0x3FD71A9FC0000000, float 0x3FD6F9DB20000000, float 0x3FD6E978E0000000,
    float 0x3FD6E978E0000000, float 0x3FD6F9DB20000000, float 0x3FD70A3D80000000, float 0x3FD70A3D80000000, float 0x3FD71A9FC0000000, float 0x3FD71A9FC0000000,
    float 0x3FD70A3D80000000, float 0x3FD72B0200000000, float 0x3FD72B0200000000, float 0x3FD71A9FC0000000, float 0x3FD6F9DB20000000, float 0x3FD6E978E0000000,
    float 0x3FD6B851E0000000, float 0x3FD6872B00000000, float 0x3FD6666660000000, float 0x3FD645A1C0000000, float 0x3FD6147AE0000000, float 0x3FD5F3B640000000,
    float 0x3FD5C28F60000000, float 0x3FD5A1CAC0000000, float 0x3FD570A3E0000000, float 0x3FD5604180000000, float 0x3FD53F7CE0000000, float 0x3FD52F1AA0000000
  ],
  [36 x float] [
    float 0x3FBAE147A0000000, float 0x3FC0C49BA0000000, float 0x3FC4DD2F20000000, float 0x3FC70A3D80000000, float 0x3FC7CED920000000, float 0x3FC851EB80000000,
    float 0x3FC8B43960000000, float 0x3FC8D4FE00000000, float 0x3FC8D4FE00000000, float 0x3FC89374C0000000, float 0x3FC872B020000000, float 0x3FC872B020000000,
    float 0x3FC872B020000000, float 0x3FC89374C0000000, float 0x3FC89374C0000000, float 0x3FC89374C0000000, float 0x3FC89374C0000000, float 0x3FC89374C0000000,
    float 0x3FC89374C0000000, float 0x3FC8B43960000000, float 0x3FC89374C0000000, float 0x3FC89374C0000000, float 0x3FC872B020000000, float 0x3FC83126E0000000,
    float 0x3FC8106240000000, float 0x3FC7CED920000000, float 0x3FC78D4FE0000000, float 0x3FC74BC6A0000000, float 0x3FC72B0200000000, float 0x3FC6E978E0000000,
    float 0x3FC6C8B440000000, float 0x3FC6872B00000000, float 0x3FC645A1C0000000, float 0x3FC624DD20000000, float 0x3FC60418A0000000, float 0x3FC5E35400000000
  ],
  [36 x float] [
    float 0x3FB16872C0000000, float 0x3FB3B645A0000000, float 0x3FB5810620000000, float 0x3FB645A1C0000000, float 0x3FB6C8B440000000, float 0x3FB70A3D80000000,
    float 0x3FB78D4FE0000000, float 0x3FB78D4FE0000000, float 0x3FB74BC6A0000000, float 0x3FB70A3D80000000, float 0x3FB70A3D80000000, float 0x3FB70A3D80000000,
    float 0x3FB70A3D80000000, float 0x3FB70A3D80000000, float 0x3FB70A3D80000000, float 0x3FB70A3D80000000, float 0x3FB70A3D80000000, float 0x3FB70A3D80000000,
    float 0x3FB70A3D80000000, float 0x3FB70A3D80000000, float 0x3FB70A3D80000000, float 0x3FB6C8B440000000, float 0x3FB6C8B440000000, float 0x3FB6872B00000000,
    float 0x3FB645A1C0000000, float 0x3FB60418A0000000, float 0x3FB60418A0000000, float 0x3FB5C28F60000000, float 0x3FB5810620000000, float 0x3FB5810620000000,
    float 0x3FB53F7CE0000000, float 0x3FB53F7CE0000000, float 0x3FB4FDF3C0000000, float 0x3FB4BC6A80000000, float 0x3FB4BC6A80000000, float 0x3FB4BC6A80000000
  ],
  [36 x float] [
    float 0x3F9FBE76C0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0E56040000000, float 0x3FA0E56040000000, float 0x3FA0E56040000000,
    float 0x3FA0E56040000000, float 0x3FA0E56040000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000,
    float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000,
    float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000,
    float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000,
    float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0624DE0000000, float 0x3FA0E56040000000
  ]
], align 4


; Bradford chromatic adaptation matrices matching pbrt-v4 util/color.h
@g_wb_lms_from_xyz = private unnamed_addr constant [9 x float] [
  float 0x3FECA4A8C0000000, float 0x3FD10CB2A0000000, float 0xBFC4A8C160000000,
  float 0xBFE801A360000000, float 0x3FFB6A7F00000000, float 0x3FA2CA57A0000000,
  float 0x3FA3EAB360000000, float 0xBFB1893740000000, float 0x3FF0793DE0000000
], align 4

@g_wb_xyz_from_lms = private unnamed_addr constant [9 x float] [
  float 0x3FEF957260000000, float 0xBFC2D2AA60000000, float 0x3FC479AAE0000000,
  float 0x3FDBAAE2A0000000, float 0x3FE09667C0000000, float 0x3FA93CB240000000,
  float 0xBF81777960000000, float 0x3FA4807D60000000, float 0x3FEEFDD880000000
], align 4

; Fallback sRGB XYZFromRGB / RGBFromXYZ matrices if colorspace init was skipped in standalone tests
@g_wb_srgb_xfr_fb = private unnamed_addr constant [9 x float] [
  float 0x3FDA65B500000000, float 0x3FD6E285A0000000, float 0x3FC71890E0000000,
  float 0x3FCB38E2A0000000, float 0x3FE6E285A0000000, float 0x3FB27A0D80000000,
  float 0x3F93CC47C0000000, float 0x3FBE835CE0000000, float 0x3FEE68E0E0000000
], align 4

@g_wb_srgb_rfx_fb = private unnamed_addr constant [9 x float] [
  float 0x4009EC6E20000000, float 0xBFF89819A0000000, float 0xBFDFE7E9E0000000,
  float 0xBFEF043BC0000000, float 0x3FFE042560000000, float 0x3FA546D5A0000000,
  float 0x3FAC7D4EC0000000, float 0xBFCA1D8820000000, float 0x3FF0EA66C0000000
], align 4

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)

declare i64 @lml_hash_u64(i64, i64) nounwind memory(none)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare void @lml_rng_advance(ptr captures(none), i64) nounwind memory(argmem: readwrite)
declare i64 @lml_murmur_hash64a(ptr captures(none), i64, i64) nounwind memory(read)
declare i64 @pbrt_sobol_interval_to_index(i32, i64, i32, i32) nounwind memory(read)
declare float @lml_rng_uniform_f32(ptr)
declare i64 @pbrt_encode_morton2(i32, i32)
declare float @pbrt_sobol_sample(i64, i32, i32, i32)
declare float @pbrt_sobol_sample_mode(i64, i32, i32, i32) memory(read)
declare float @pbrt_owen_scrambled_radical_inverse_indexed(i32, i64, i32) memory(read)
declare void @pbrt_sobol_simd_init()
declare <8 x float> @pbrt_sobol_sample_prepared_block8(i64, i32, <8 x i32>, i32) memory(read)
declare %struct.Ray @pbrt_realistic_generate_ray(ptr, i32, %struct.Vec2f, %struct.Vec2f, float, i32)
declare %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr, i32, %struct.Vec2f, %struct.Vec2f, float, i32, ptr)
declare %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f)
declare float @pbrt_radical_inverse_indexed(i32, i64)
declare void @pbrt_halton_lut_init()
declare float @pbrt_halton_scrambled_radical_inverse(i32, i64, i32)
declare float @pbrt_halton_scrambled_radical_inverse_preinitialized(i32, i64, i32)
declare %struct.Vec2f @pbrt_get_pmj02bn_sample(i32, i32)

; ============================================================================
; Pixel Filters (Box, Triangle, Gaussian, Mitchell, LanczosSinc)
; ============================================================================

; Precompute cached -erf(rx / (sqrt(2)*sigma)) in param_b for isotropic Gaussian filters (kind == 2, rx == ry)
; and warm the 2D PiecewiseConstant FilterSampler cache for Gaussian/Mitchell/Lanczos.
define internal void @filter_prepare_cache(ptr %flt) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4
  %kind = load i32, ptr %f0, align 4
  %rx = load float, ptr %f1, align 4
  %ry = load float, ptr %f2, align 4
  %pa = load float, ptr %f3, align 4
  %pb = load float, ptr %f4, align 4
  %is_g = icmp eq i32 %kind, 2
  br i1 %is_g, label %chk_iso, label %chk_warm
chk_iso:
  %same_r = fcmp oeq float %rx, %ry
  %rx_pos = fcmp ogt float %rx, 0.0
  %s_pos = fcmp ogt float %pa, 0.0
  %ok0 = and i1 %same_r, %rx_pos
  %ok = and i1 %ok0, %s_pos
  br i1 %ok, label %calc, label %clr
calc:
  %s2 = fmul float 0x3FF6A09E60000000, %pa ; sqrt(2) * sigma
  %arx = fdiv float %rx, %s2
  %erx = call float @lml_erff(float %arx)
  %er_gt0 = fcmp ogt float %erx, 0.0
  %er_le1 = fcmp ole float %erx, 1.0
  %er_ok = and i1 %er_gt0, %er_le1
  %nerx = fneg float %erx
  %cached = select i1 %er_ok, float %nerx, float 0.0
  store float %cached, ptr %f4, align 4
  br label %chk_warm
clr:
  store float 0.0, ptr %f4, align 4
  br label %chk_warm
chk_warm:
  %is_tab0 = icmp sge i32 %kind, 2
  %is_tab1 = icmp sle i32 %kind, 4
  %is_tab = and i1 %is_tab0, %is_tab1
  %rx_ok = fcmp ogt float %rx, 0.0
  %ry_ok = fcmp ogt float %ry, 0.0
  %r_ok = and i1 %rx_ok, %ry_ok
  %pa_ok = fcmp ogt float %pa, 0.0
  %g_ok = select i1 %is_g, i1 %pa_ok, i1 true
  %w_ok0 = and i1 %is_tab, %r_ok
  %w_ok = and i1 %w_ok0, %g_ok
  br i1 %w_ok, label %do_warm, label %done
do_warm:
  %slot = call ptr @filter_sampler_get(i32 %kind, float %rx, float %ry, float %pa, float %pb)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_filter_init_default(ptr %flt) nounwind {
entry:
  ; pbrt-v4 default: Gaussian, radius=(1.5, 1.5), sigma=0.5
  %f0 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  store i32 2, ptr %f0, align 4
  store float 1.5, ptr %f1, align 4
  store float 1.5, ptr %f2, align 4
  store float 0.5, ptr %f3, align 4
  %f4 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4
  store float 0.0, ptr %f4, align 4
  call void @filter_prepare_cache(ptr %flt)
  ret void
}

define internal float @mitchell_1d(float %x_in, float %B, float %C) nounwind memory(none) {
entry:
  %ax = call float @llvm.fabs.f32(float %x_in)
  %x = fmul float %ax, 2.0
  ; v4 Mitchell1D: multiply each coefficient by x from left to right.
  ; Rounding the powers first shifts the CDF in the negative lobes.
  %in1 = fcmp ole float %x, 1.0
  br i1 %in1, label %inner, label %chk2
inner:
  %k3a = call float @llvm.fma.f32(float -9.0, float %B, float 12.0)
  %k3 = call float @llvm.fma.f32(float -6.0, float %C, float %k3a)
  %k2a = call float @llvm.fma.f32(float 12.0, float %B, float -18.0)
  %k2 = call float @llvm.fma.f32(float 6.0, float %C, float %k2a)
  %k0 = call float @llvm.fma.f32(float -2.0, float %B, float 6.0)
  br label %combine
chk2:
  %in2 = fcmp ole float %x, 2.0
  br i1 %in2, label %outer, label %ret0
outer:
  %nb = fneg float %B
  %j3 = call float @llvm.fma.f32(float -6.0, float %C, float %nb)
  %c30 = fmul float 30.0, %C
  %j2 = call float @llvm.fma.f32(float 6.0, float %B, float %c30)
  %nc48 = fmul float -48.0, %C
  %j1 = call float @llvm.fma.f32(float -12.0, float %B, float %nc48)
  %c24 = fmul float 24.0, %C
  %j0 = call float @llvm.fma.f32(float 8.0, float %B, float %c24)
  br label %combine
combine:
  %c3 = phi float [ %k3, %inner ], [ %j3, %outer ]
  %c2 = phi float [ %k2, %inner ], [ %j2, %outer ]
  %c1 = phi float [ 0.0, %inner ], [ %j1, %outer ]
  %c0 = phi float [ %k0, %inner ], [ %j0, %outer ]
  %a = fmul float %c3, %x
  %b = fmul float %a, %x
  %c = fmul float %c2, %x
  %d = fmul float %c, %x
  %e = call float @llvm.fma.f32(float %b, float %x, float %d)
  %f = call float @llvm.fma.f32(float %c1, float %x, float %e)
  %g = fadd float %f, %c0
  %res = fmul float %g, 0x3FC5555560000000 ; 1/6
  ret float %res
ret0:
  ret float 0.0
}

define internal float @sinc_1d(float %x_in) nounwind memory(none) {
entry:
  %ax = call float @llvm.fabs.f32(float %x_in)
  %px = fmul float %ax, 0x400921FB60000000 ; pi
  %xx = fmul float %px, %px
  %diff = fsub float 1.0, %xx
  %sm = fcmp oeq float %diff, 1.0
  br i1 %sm, label %ret1, label %eval
ret1:
  ret float 1.0
eval:
  %s = call float @lml_sinf(float %px)
  %r = fdiv float %s, %px
  ret float %r
}

define internal float @lanczos_1d(float %x, float %r, float %tau) nounwind memory(none) {
entry:
  %ax = call float @llvm.fabs.f32(float %x)
  %out0 = fcmp ugt float %ax, %r
  %r_bad = fcmp ule float %r, 0.0
  %out = or i1 %out0, %r_bad
  br i1 %out, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %s1 = call float @sinc_1d(float %ax)
  %xrt = fdiv float %ax, %tau
  %s2 = call float @sinc_1d(float %xrt)
  %res = fmul float %s1, %s2
  ret float %res
}

; Gaussian() in v4/util/math.h. The density normalization cancels in a
; self-normalized pixel, but not in FP32 CDF rounding or a signed f / PDF.
define internal float @filter_gaussian(float %x, float %sigma, float %offset) nounwind memory(none) alwaysinline {
entry:
  %ts = fmul float 2.0, %sigma
  %den = fmul float %ts, %sigma
  %p = fmul float 0x401921FB60000000, %sigma
  %q = fmul float %p, %sigma
  %root = call float @llvm.sqrt.f32(float %q)
  %scale = fdiv float 1.0, %root
  %xx = fmul float %x, %x
  %nxx = fneg float %xx
  %a = fdiv float %nxx, %den
  %e = call float @pbrt_fast_exp(float %a)
  %v = call float @llvm.fma.f32(float %scale, float %e, float %offset)
  ret float %v
}

define dso_local float @pbrt_filter_eval(ptr %flt, %struct.Vec2f %p) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4
  %kind = load i32, ptr %f0, align 4
  %rx = load float, ptr %f1, align 4
  %ry = load float, ptr %f2, align 4
  %pa = load float, ptr %f3, align 4
  %pb = load float, ptr %f4, align 4
  %px = extractvalue %struct.Vec2f %p, 0
  %py = extractvalue %struct.Vec2f %p, 1
  %ax = call float @llvm.fabs.f32(float %px)
  %ay = call float @llvm.fabs.f32(float %py)
  %ox = fcmp ogt float %ax, %rx
  %oy = fcmp ogt float %ay, %ry
  %out = or i1 %ox, %oy
  br i1 %out, label %ret0, label %disp
ret0:
  ret float 0.0
disp:
  switch i32 %kind, label %k_gauss [
    i32 0, label %k_box
    i32 1, label %k_tri
    i32 2, label %k_gauss
    i32 3, label %k_mitch
    i32 4, label %k_sinc
  ]
k_box:
  ret float 1.0
k_tri:
  %tx = fsub float %rx, %ax
  %ty = fsub float %ry, %ay
  %txp = call float @llvm.maxnum.f32(float %tx, float 0.0)
  %typ = call float @llvm.maxnum.f32(float %ty, float 0.0)
  %tr = fmul float %txp, %typ
  ret float %tr
k_gauss:
  %gx = call float @filter_eval_1d(i32 2, float %px, float %rx, float %pa, float %pb)
  %gy = call float @filter_eval_1d(i32 2, float %py, float %ry, float %pa, float %pb)
  %gr = fmul float %gx, %gy
  ret float %gr
k_mitch:
  %rx_b = fcmp ule float %rx, 0.0
  %ry_b = fcmp ule float %ry, 0.0
  %r_bm = or i1 %rx_b, %ry_b
  br i1 %r_bm, label %ret0, label %k_mitch_ok
k_mitch_ok:
  %nx = fdiv float %px, %rx
  %ny = fdiv float %py, %ry
  %mx = call float @mitchell_1d(float %nx, float %pa, float %pb)
  %my = call float @mitchell_1d(float %ny, float %pa, float %pb)
  %mr = fmul float %mx, %my
  ret float %mr
k_sinc:
  %lx = call float @lanczos_1d(float %px, float %rx, float %pa)
  %ly = call float @lanczos_1d(float %py, float %ry, float %pa)
  %lr = fmul float %lx, %ly
  ret float %lr
}

declare void @lml_rng_init_default(ptr captures(none)) nounwind memory(argmem: write)
declare i32 @lml_rng_uniform_u32(ptr captures(none)) nounwind memory(argmem: readwrite)

; As in v4 RNG::Uniform<Float>, round all 32 bits, then cap at OneMinusEpsilon.
define dso_local float @pbrt_rng_uniform_f32(ptr captures(none) %rng) nounwind memory(argmem: readwrite) alwaysinline {
entry:
  %bits = call i32 @lml_rng_uniform_u32(ptr %rng)
  %un = uitofp i32 %bits to float
  %uf = fmul float %un, 0x3DF0000000000000
  %u = call float @llvm.minnum.f32(float %uf, float 0x3FEFFFFFE0000000)
  ret float %u
}

define internal float @lanczos_coord(ptr %rng, i32 %i, float %r) nounwind alwaysinline {
entry:
  %u = call float @pbrt_rng_uniform_f32(ptr %rng)
  %fi = uitofp i32 %i to float
  %t0 = fadd float %fi, %u
  %t = fdiv float %t0, 64.0
  %one = fsub float 1.0, %t
  %a = fmul float %one, %r
  %b = fmul float %t, %r
  %p = fsub float %b, %a
  ret float %p
}

; Match the 64x64 stratification in LanczosSincFilter::Integral. Sequence
; draws explicitly left-to-right (x then y). Never consume the path sampler here.
define internal float @lanczos_integral(float %rx, float %ry, float %tau) nounwind memory(none) {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  call void @lml_rng_init_default(ptr %rng)
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi float [ 0.0, %entry ], [ %acc, %loop ]
  %y = lshr i32 %i, 6
  %x = and i32 %i, 63
  %px = call float @lanczos_coord(ptr %rng, i32 %x, float %rx)
  %py = call float @lanczos_coord(ptr %rng, i32 %y, float %ry)
  %fx = call float @lanczos_1d(float %px, float %rx, float %tau)
  %fy = call float @lanczos_1d(float %py, float %ry, float %tau)
  %v = fmul float %fx, %fy
  %acc = fadd float %sum, %v
  %next = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %next, 4096
  br i1 %more, label %loop, label %done
done:
  %mean = fdiv float %acc, 4096.0
  %rx4 = fmul float %rx, 4.0
  %area = fmul float %rx4, %ry
  %res = fmul float %mean, %area
  ret float %res
}

define dso_local float @pbrt_filter_integral(ptr %flt) nounwind memory(read) {
entry:
  %f0 = getelementptr inbounds %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %kind = load i32, ptr %f0, align 4
  %rx = load float, ptr %f1, align 4
  %ry = load float, ptr %f2, align 4
  %pa = load float, ptr %f3, align 4
  switch i32 %kind, label %k_gauss [
    i32 0, label %k_box
    i32 1, label %k_tri
    i32 2, label %k_gauss
    i32 3, label %k_mitch
    i32 4, label %k_sinc
  ]
k_box:
  %b0 = fmul float 4.0, %rx
  %b1 = fmul float %b0, %ry
  ret float %b1
k_tri:
  %tx2 = fmul float %rx, %rx
  %ty2 = fmul float %ry, %ry
  %tr = fmul float %tx2, %ty2
  ret float %tr
k_gauss:
  %s2 = fmul float 0x3FF6A09E60000000, %pa ; sqrt(2) * sigma
  %s2_bad = fcmp ule float %s2, 0.0
  br i1 %s2_bad, label %ret_z, label %k_gauss_ok
ret_z:
  ret float 0.0
k_gauss_ok:
  %arx = fdiv float %rx, %s2
  %f4 = getelementptr inbounds %struct.PbrtFilter, ptr %flt, i64 0, i32 4
  %pb = load float, ptr %f4, align 4
  %same_r = fcmp oeq float %rx, %ry
  %pb_neg = fcmp olt float %pb, 0.0
  %pb_ge = fcmp oge float %pb, -1.0
  %pb_ok = and i1 %pb_neg, %pb_ge
  %use_cache = and i1 %same_r, %pb_ok
  br i1 %use_cache, label %g_cached, label %g_calc
g_cached:
  %erx_c = fneg float %pb
  br label %g_have_erx
g_calc:
  %erx_n = call float @lml_erff(float %arx)
  br label %g_have_erx
g_have_erx:
  %erx = phi float [ %erx_c, %g_cached ], [ %erx_n, %g_calc ]
  %ex = call float @filter_gaussian(float %rx, float %pa, float 0.0)
  %gix1 = fmul float 2.0, %rx
  %gix2 = fmul float %gix1, %ex
  %gix = fsub float %erx, %gix2
  br i1 %same_r, label %g_sq, label %g_y
g_sq:
  %gsq = fmul float %gix, %gix
  ret float %gsq
g_y:
  %ary = fdiv float %ry, %s2
  %ery = call float @lml_erff(float %ary)
  %ey = call float @filter_gaussian(float %ry, float %pa, float 0.0)
  %giy1 = fmul float 2.0, %ry
  %giy2 = fmul float %giy1, %ey
  %giy = fsub float %ery, %giy2
  %gxy = fmul float %gix, %giy
  ret float %gxy
k_mitch:
  %m0 = fmul float %rx, %ry
  %m1 = fmul float %m0, 0.25
  ret float %m1
k_sinc:
  %li = call float @lanczos_integral(float %rx, float %ry, float %pa)
  ret float %li
}

; 1D separable filter evaluation matching @pbrt_filter_eval (kind: 2=Gaussian, 3=Mitchell, 4=LanczosSinc)
define internal float @filter_eval_1d(i32 %kind, float %x, float %r, float %pa, float %pb) nounwind memory(none) {
entry:
  switch i32 %kind, label %k_gauss [
    i32 2, label %k_gauss
    i32 3, label %k_mitch
    i32 4, label %k_sinc
  ]
k_gauss:
  %s2 = fmul float %pa, %pa
  %twos2 = fmul float 2.0, %s2
  %s_bad = fcmp ule float %twos2, 0.0
  br i1 %s_bad, label %ret0, label %g_ok
g_ok:
  %er = call float @filter_gaussian(float %r, float %pa, float 0.0)
  %offset = fneg float %er
  %d = call float @filter_gaussian(float %x, float %pa, float %offset)
  %g = call float @llvm.maxnum.f32(float %d, float 0.0)
  ret float %g
k_mitch:
  %r_bad = fcmp ule float %r, 0.0
  br i1 %r_bad, label %ret0, label %m_ok
m_ok:
  %nx = fdiv float %x, %r
  %m = call float @mitchell_1d(float %nx, float %pa, float %pb)
  ret float %m
k_sinc:
  %l = call float @lanczos_1d(float %x, float %r, float %pa)
  ret float %l
ret0:
  ret float 0.0
}

; v4 accumulates abs(value) * span / n, not abs(value) * (span / n).
define internal float @filter_build_cdf(ptr captures(none) %cdf, ptr captures(none) %values, i32 %n, float %r) nounwind memory(argmem: readwrite) {
entry:
  store float 0.0, ptr %cdf, align 4
  %nf = sitofp i32 %n to float
  %two_r = fmul float 2.0, %r
  br label %fill_loop
fill_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %fill_loop ]
  %acc = phi float [ 0.0, %entry ], [ %acc1, %fill_loop ]
  %i64 = zext nneg i32 %i to i64
  %vp = getelementptr float, ptr %values, i64 %i64
  %v = load float, ptr %vp, align 4
  %av = call float @llvm.fabs.f32(float %v)
  %scaled = fmul float %av, %two_r
  %da = fdiv float %scaled, %nf
  %acc1 = fadd float %acc, %da
  %i1 = add nuw nsw i32 %i, 1
  %i1_64 = zext nneg i32 %i1 to i64
  %cp = getelementptr float, ptr %cdf, i64 %i1_64
  store float %acc1, ptr %cp, align 4
  %more = icmp slt i32 %i1, %n
  br i1 %more, label %fill_loop, label %norm_chk
norm_chk:
  %z_int = fcmp oeq float %acc1, 0.0
  br i1 %z_int, label %norm_zero, label %norm_div
norm_zero:
  br label %nz_loop
nz_loop:
  %jz = phi i32 [ 1, %norm_zero ], [ %jz1, %nz_loop ]
  %jzf = sitofp i32 %jz to float
  %cvz = fdiv float %jzf, %nf
  %jz64 = zext nneg i32 %jz to i64
  %cpz = getelementptr float, ptr %cdf, i64 %jz64
  store float %cvz, ptr %cpz, align 4
  %jz1 = add nuw nsw i32 %jz, 1
  %zmore = icmp sle i32 %jz1, %n
  br i1 %zmore, label %nz_loop, label %done
norm_div:
  br label %nd_loop
nd_loop:
  %jd = phi i32 [ 1, %norm_div ], [ %jd1, %nd_step ]
  %jd_lt = icmp slt i32 %jd, %n
  br i1 %jd_lt, label %nd_step, label %nd_end
nd_step:
  %jd64 = zext nneg i32 %jd to i64
  %cpd = getelementptr float, ptr %cdf, i64 %jd64
  %cv0 = load float, ptr %cpd, align 4
  %cv1 = fdiv float %cv0, %acc1
  store float %cv1, ptr %cpd, align 4
  %jd1 = add nuw nsw i32 %jd, 1
  br label %nd_loop
nd_end:
  %n64 = zext nneg i32 %n to i64
  %cpn = getelementptr float, ptr %cdf, i64 %n64
  store float 1.0, ptr %cpn, align 4
  br label %done
done:
  ret float %acc1
}

; A single bounded allocation per published slot. Preserve each y row's
; actual FP32 normalization; even a separable kernel does not round like
; the product of independently normalized one-dimensional distributions.
define internal ptr @filter_build_table(i32 %kind, float %rx, float %ry, float %pa, float %pb, i32 %nx, i32 %ny) nounwind {
entry:
  %w = zext nneg i32 %nx to i64
  %h = zext nneg i32 %ny to i64
  %w1 = add nuw i64 %w, 1
  %h1 = add nuw i64 %h, 1
  %stride = add nuw i64 %w1, %w
  %head = add nuw i64 %h1, %h
  %body = mul nuw i64 %stride, %h
  %total = add nuw i64 %head, %body
  %bytes = mul nuw i64 %total, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %tab = call ptr @lml_alloc_zero(i64 %bytes)
  %ok = icmp ne ptr %tab, null
  br i1 %ok, label %init, label %done
init:
  %marg = getelementptr float, ptr %tab, i64 %h1
  %rows = getelementptr float, ptr %marg, i64 %h
  %wf = uitofp i32 %nx to float
  %hf = uitofp i32 %ny to float
  %nrx = fneg float %rx
  %nry = fneg float %ry
  br label %row
row:
  %y = phi i64 [ 0, %init ], [ %yn, %next ]
  %rowoff = mul nuw i64 %stride, %y
  %cdf = getelementptr float, ptr %rows, i64 %rowoff
  %values = getelementptr float, ptr %cdf, i64 %w1
  %yf = uitofp i64 %y to float
  %yc = fadd float %yf, 0.5
  %ty = fdiv float %yc, %hf
  %py = call float @filter_lerp(float %ty, float %nry, float %ry)
  %vy = call float @filter_eval_1d(i32 %kind, float %py, float %ry, float %pa, float %pb)
  br label %col
col:
  %x = phi i64 [ 0, %row ], [ %xn, %col ]
  %xf = uitofp i64 %x to float
  %xc = fadd float %xf, 0.5
  %tx = fdiv float %xc, %wf
  ; v4's CPU table builder rounds (1-t)*min first in the inner x loop,
  ; and t*max first for y and both inverse-CDF lookups.
  %omx = fsub float 1.0, %tx
  %xmin = fmul float %omx, %nrx
  %px = call float @llvm.fma.f32(float %tx, float %rx, float %xmin)
  %vx = call float @filter_eval_1d(i32 %kind, float %px, float %rx, float %pa, float %pb)
  %v = fmul float %vx, %vy
  %vp = getelementptr float, ptr %values, i64 %x
  store float %v, ptr %vp, align 4
  %xn = add nuw i64 %x, 1
  %morex = icmp ult i64 %xn, %w
  br i1 %morex, label %col, label %next
next:
  %area = call float @filter_build_cdf(ptr %cdf, ptr %values, i32 %nx, float %rx)
  %ap = getelementptr float, ptr %marg, i64 %y
  store float %area, ptr %ap, align 4
  %yn = add nuw i64 %y, 1
  %morey = icmp ult i64 %yn, %h
  br i1 %morey, label %row, label %marginal
marginal:
  %integral = call float @filter_build_cdf(ptr %tab, ptr %marg, i32 %ny, float %ry)
  ; Store the signed f / (pdf_x * pdf_y) once, using the same arithmetic as
  ; FilterSampler::Sample. Zero-mass rows have no supported samples.
  br label %weights
weights:
  %j = phi i64 [ 0, %marginal ], [ %jn, %wend ]
  %offset = mul nuw i64 %stride, %j
  %base = getelementptr float, ptr %rows, i64 %offset
  %vs = getelementptr float, ptr %base, i64 %w1
  %ip = getelementptr float, ptr %marg, i64 %j
  %rowint = load float, ptr %ip, align 4
  %pos = fcmp ogt float %rowint, 0.0
  br i1 %pos, label %pdfy, label %wend
pdfy:
  %py0 = fdiv float %rowint, %integral
  br label %weight
weight:
  %i = phi i64 [ 0, %pdfy ], [ %in, %weight ]
  %p = getelementptr float, ptr %vs, i64 %i
  %f = load float, ptr %p, align 4
  %abs = call float @llvm.fabs.f32(float %f)
  %px0 = fdiv float %abs, %rowint
  %pdf = fmul float %px0, %py0
  %nz = fcmp ogt float %pdf, 0.0
  %safe = select i1 %nz, float %pdf, float 1.0
  %weight0 = fdiv float %f, %safe
  %wt = select i1 %nz, float %weight0, float 0.0
  store float %wt, ptr %p, align 4
  %in = add nuw i64 %i, 1
  %morei = icmp ult i64 %in, %w
  br i1 %morei, label %weight, label %wend
wend:
  %jn = add nuw i64 %j, 1
  %morej = icmp ult i64 %jn, %h
  br i1 %morej, label %weights, label %done
done:
  ret ptr %tab
}

define internal float @filter_lerp(float %t, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %omt = fsub float 1.0, %t
  %p = fmul float %t, %b
  %v = call float @llvm.fma.f32(float %omt, float %a, float %p)
  ret float %v
}

; Cold slow-path cache scan/populate for FilterSampler (16 thread-safe slots)
define internal ptr @filter_sampler_get_slow(i32 %kind, i32 %k1, i32 %k2, i32 %k3, i32 %k4, float %rx, float %ry, float %pa, float %pb_eff) nounwind noinline cold {
entry:
  br label %scan
scan:
  %idx = phi i64 [ 0, %entry ], [ %idx_next, %scan_next ], [ %idx, %retry_slot ]
  %done_s = icmp uge i64 %idx, 16
  br i1 %done_s, label %ret_null, label %chk_slot
chk_slot:
  %slot = getelementptr inbounds [16 x %struct.FilterSamplerSlot], ptr @g_flt_cache, i64 0, i64 %idx
  %st_p = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 0
  %st = load atomic i32, ptr %st_p acquire, align 4
  %is_rdy = icmp eq i32 %st, 2
  br i1 %is_rdy, label %chk_key, label %chk_busy
chk_key:
  %p_k0 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 1
  %p_k1 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 2
  %p_k2 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 3
  %p_k3 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 4
  %p_k4 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 5
  %v_k0 = load i32, ptr %p_k0, align 4
  %v_k1 = load i32, ptr %p_k1, align 4
  %v_k2 = load i32, ptr %p_k2, align 4
  %v_k3 = load i32, ptr %p_k3, align 4
  %v_k4 = load i32, ptr %p_k4, align 4
  %m0 = icmp eq i32 %v_k0, %kind
  %m1 = icmp eq i32 %v_k1, %k1
  %m2 = icmp eq i32 %v_k2, %k2
  %m3 = icmp eq i32 %v_k3, %k3
  %m4 = icmp eq i32 %v_k4, %k4
  %m01 = and i1 %m0, %m1
  %m23 = and i1 %m2, %m3
  %m0123 = and i1 %m01, %m23
  %mall = and i1 %m0123, %m4
  br i1 %mall, label %ret_slot, label %scan_next
chk_busy:
  %is_busy = icmp eq i32 %st, 1
  br i1 %is_busy, label %do_yield, label %try_claim
do_yield:
  call void @lml_thread_yield()
  br label %retry_slot
try_claim:
  %cx = cmpxchg ptr %st_p, i32 0, i32 1 acq_rel acquire, align 4
  %won = extractvalue { i32, i1 } %cx, 1
  br i1 %won, label %build, label %retry_slot
retry_slot:
  br label %scan
build:
  %b_k0 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 1
  %b_k1 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 2
  %b_k2 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 3
  %b_k3 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 4
  %b_k4 = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 5
  %b_nx = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 6
  %b_ny = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 7
  %b_tab = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 8
  store i32 %kind, ptr %b_k0, align 4
  store i32 %k1, ptr %b_k1, align 4
  store i32 %k2, ptr %b_k2, align 4
  store i32 %k3, ptr %b_k3, align 4
  store i32 %k4, ptr %b_k4, align 4
  ; v4 uses int(32 * radius). Reject overflow before conversion or
  ; allocation. The table uses ((2*nx + 3)*ny + 1) floats, not nx*ny.
  %nxf = fmul float 32.0, %rx
  %nyf = fmul float 32.0, %ry
  %x_fits = fcmp olt float %nxf, 0x41E0000000000000
  %y_fits = fcmp olt float %nyf, 0x41E0000000000000
  %dims_fit = and i1 %x_fits, %y_fits
  br i1 %dims_fit, label %size_grid, label %abandon
size_grid:
  %gx = call float @llvm.maxnum.f32(float %nxf, float 1.0)
  %gy = call float @llvm.maxnum.f32(float %nyf, float 1.0)
  %nx = fptosi float %gx to i32
  %ny = fptosi float %gy to i32
  %nx64 = zext i32 %nx to i64
  %ny64 = zext i32 %ny to i64
  %ncols = shl i64 %nx64, 1
  %pitch = add i64 %ncols, 3
  %cells = mul i64 %pitch, %ny64
  %fits = icmp ult i64 %cells, 2305843009213693951
  br i1 %fits, label %build_grid, label %abandon
build_grid:
  store i32 %nx, ptr %b_nx, align 4
  store i32 %ny, ptr %b_ny, align 4
  %tab = call ptr @filter_build_table(i32 %kind, float %rx, float %ry, float %pa, float %pb_eff, i32 %nx, i32 %ny)
  %failed = icmp eq ptr %tab, null
  br i1 %failed, label %abandon, label %b_pub
abandon:
  store atomic i32 0, ptr %st_p release, align 4
  br label %ret_null
b_pub:
  store ptr %tab, ptr %b_tab, align 8
  store atomic i32 2, ptr %st_p release, align 4
  br label %ret_slot
scan_next:
  %idx_next = add nuw nsw i64 %idx, 1
  br label %scan
ret_slot:
  ret ptr %slot
ret_null:
  ret ptr null
}

; Fast slot-0 check for the common case of one filter per renderer.
define internal ptr @filter_sampler_get(i32 %kind, float %rx, float %ry, float %pa, float %pb) nounwind alwaysinline {
entry:
  %is_m = icmp eq i32 %kind, 3
  %pb_eff = select i1 %is_m, float %pb, float 0.0
  %k1 = bitcast float %rx to i32
  %k2 = bitcast float %ry to i32
  %k3 = bitcast float %pa to i32
  %k4 = bitcast float %pb_eff to i32
  %s0_st_p = getelementptr inbounds [16 x %struct.FilterSamplerSlot], ptr @g_flt_cache, i64 0, i64 0, i32 0
  %s0_st = load atomic i32, ptr %s0_st_p acquire, align 4
  %s0_rdy = icmp eq i32 %s0_st, 2
  br i1 %s0_rdy, label %chk0, label %slow
chk0:
  %p0 = getelementptr inbounds [16 x %struct.FilterSamplerSlot], ptr @g_flt_cache, i64 0, i64 0, i32 1
  %p1 = getelementptr inbounds [16 x %struct.FilterSamplerSlot], ptr @g_flt_cache, i64 0, i64 0, i32 2
  %p2 = getelementptr inbounds [16 x %struct.FilterSamplerSlot], ptr @g_flt_cache, i64 0, i64 0, i32 3
  %p3 = getelementptr inbounds [16 x %struct.FilterSamplerSlot], ptr @g_flt_cache, i64 0, i64 0, i32 4
  %p4 = getelementptr inbounds [16 x %struct.FilterSamplerSlot], ptr @g_flt_cache, i64 0, i64 0, i32 5
  %v0 = load i32, ptr %p0, align 4
  %v1 = load i32, ptr %p1, align 4
  %v2 = load i32, ptr %p2, align 4
  %v3 = load i32, ptr %p3, align 4
  %v4 = load i32, ptr %p4, align 4
  %m0 = icmp eq i32 %v0, %kind
  %m1 = icmp eq i32 %v1, %k1
  %m2 = icmp eq i32 %v2, %k2
  %m3 = icmp eq i32 %v3, %k3
  %m4 = icmp eq i32 %v4, %k4
  %m01 = and i1 %m0, %m1
  %m23 = and i1 %m2, %m3
  %m0123 = and i1 %m01, %m23
  %mall = and i1 %m0123, %m4
  br i1 %mall, label %ret0, label %slow
ret0:
  ret ptr @g_flt_cache
slow:
  %sl = call ptr @filter_sampler_get_slow(i32 %kind, i32 %k1, i32 %k2, i32 %k3, i32 %k4, float %rx, float %ry, float %pa, float %pb_eff)
  ret ptr %sl
}

; v4 FindInterval: choose the last lower edge <= u and also return its bin.
define internal { float, i64 } @filter_pc1d_sample(ptr captures(none) %cdf, i32 %n, float %r, float %u) nounwind memory(argmem: read) alwaysinline {
entry:
  %sz0 = sub i32 %n, 1
  br label %bsearch
bsearch:
  %first = phi i32 [ 1, %entry ], [ %first_n, %bstep ]
  %sz = phi i32 [ %sz0, %entry ], [ %sz_n, %bstep ]
  %more = icmp sgt i32 %sz, 0
  br i1 %more, label %bstep, label %bdone
bstep:
  %half = lshr i32 %sz, 1
  %mid = add nuw nsw i32 %first, %half
  %mid64 = zext nneg i32 %mid to i64
  %mp = getelementptr inbounds float, ptr %cdf, i64 %mid64
  %cm = load float, ptr %mp, align 4
  %le = fcmp ole float %cm, %u
  %mid1 = add nuw nsw i32 %mid, 1
  %half1 = add nuw nsw i32 %half, 1
  %sz_hi = sub nsw i32 %sz, %half1
  %first_n = select i1 %le, i32 %mid1, i32 %first
  %sz_n = select i1 %le, i32 %sz_hi, i32 %half
  br label %bsearch
bdone:
  %o0 = sub nsw i32 %first, 1
  %o_lt0 = icmp slt i32 %o0, 0
  %o1 = select i1 %o_lt0, i32 0, i32 %o0
  %nm1 = sub nsw i32 %n, 1
  %o_gt = icmp sgt i32 %o1, %nm1
  %o = select i1 %o_gt, i32 %nm1, i32 %o1
  %o64 = zext nneg i32 %o to i64
  %o1_64 = add nuw nsw i64 %o64, 1
  %c0p = getelementptr inbounds float, ptr %cdf, i64 %o64
  %c1p = getelementptr inbounds float, ptr %cdf, i64 %o1_64
  %c0 = load float, ptr %c0p, align 4
  %c1 = load float, ptr %c1p, align 4
  %du0 = fsub float %u, %c0
  %dc = fsub float %c1, %c0
  %dc_pos = fcmp ogt float %dc, 0.0
  %du1 = fdiv float %du0, %dc
  %du = select i1 %dc_pos, float %du1, float %du0
  %of = sitofp i32 %o to float
  %num = fadd float %of, %du
  %nf = sitofp i32 %n to float
  %t = fdiv float %num, %nf
  %nr = fneg float %r
  %pos = call float @filter_lerp(float %t, float %nr, float %r)
  %a = insertvalue { float, i64 } poison, float %pos, 0
  %b = insertvalue { float, i64 } %a, i64 %o64, 1
  ret { float, i64 } %b
}

; Importance sample pixel filter offset p in [-rx,rx]x[-ry,ry]; stores weight into *out_w
define dso_local %struct.Vec2f @pbrt_filter_sample(ptr %flt, %struct.Vec2f %u, ptr %out_w) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtFilter, ptr %flt, i64 0, i32 4
  %kind = load i32, ptr %f0, align 4
  %rx = load float, ptr %f1, align 4
  %ry = load float, ptr %f2, align 4
  %pa = load float, ptr %f3, align 4
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  switch i32 %kind, label %s_tab [
    i32 0, label %s_box
    i32 1, label %s_tri
    i32 2, label %s_tab
    i32 3, label %s_tab
    i32 4, label %s_tab
  ]
s_box:
  %bx0 = call float @llvm.fmuladd.f32(float 2.0, float %ux, float -1.0)
  %by0 = call float @llvm.fmuladd.f32(float 2.0, float %uy, float -1.0)
  %bx = fmul float %bx0, %rx
  %by = fmul float %by0, %ry
  store float 1.0, ptr %out_w, align 4
  %bp0 = insertvalue %struct.Vec2f undef, float %bx, 0
  %bp1 = insertvalue %struct.Vec2f %bp0, float %by, 1
  ret %struct.Vec2f %bp1
s_tri:
  ; Exact analytic tent inverse CDF
  %lx = fcmp olt float %ux, 0.5
  %tx_a0 = fmul float 2.0, %ux
  %tx_a1 = call float @lml_safe_sqrtf(float %tx_a0)
  %tx_a = fsub float %tx_a1, 1.0
  %tx_b0 = fsub float 1.0, %ux
  %tx_b1 = fmul float 2.0, %tx_b0
  %tx_b2 = call float @lml_safe_sqrtf(float %tx_b1)
  %tx_b = fsub float 1.0, %tx_b2
  %tx_u = select i1 %lx, float %tx_a, float %tx_b
  %tx = fmul float %tx_u, %rx

  %ly = fcmp olt float %uy, 0.5
  %ty_a0 = fmul float 2.0, %uy
  %ty_a1 = call float @lml_safe_sqrtf(float %ty_a0)
  %ty_a = fsub float %ty_a1, 1.0
  %ty_b0 = fsub float 1.0, %uy
  %ty_b1 = fmul float 2.0, %ty_b0
  %ty_b2 = call float @lml_safe_sqrtf(float %ty_b1)
  %ty_b = fsub float 1.0, %ty_b2
  %ty_u = select i1 %ly, float %ty_a, float %ty_b
  %ty = fmul float %ty_u, %ry
  store float 1.0, ptr %out_w, align 4
  %tp0 = insertvalue %struct.Vec2f undef, float %tx, 0
  %tp1 = insertvalue %struct.Vec2f %tp0, float %ty, 1
  ret %struct.Vec2f %tp1
s_tab:
  %is_k3 = icmp eq i32 %kind, 3
  %is_k4 = icmp eq i32 %kind, 4
  %k_eff = select i1 %is_k3, i32 3, i32 2
  %k_eff2 = select i1 %is_k4, i32 4, i32 %k_eff
  %rx_bad = fcmp ule float %rx, 0.0
  %ry_bad = fcmp ule float %ry, 0.0
  %r_bad = or i1 %rx_bad, %ry_bad
  %is_k2 = icmp eq i32 %k_eff2, 2
  %sig_bad0 = fcmp ule float %pa, 0.0
  %sig_bad = and i1 %is_k2, %sig_bad0
  %tab_bad = or i1 %r_bad, %sig_bad
  br i1 %tab_bad, label %s_tab_fb, label %s_tab_get
s_tab_fb:
  store float 1.0, ptr %out_w, align 4
  ret %struct.Vec2f zeroinitializer
s_tab_get:
  %pb_t = load float, ptr %f4, align 4
  %slot = call ptr @filter_sampler_get(i32 %k_eff2, float %rx, float %ry, float %pa, float %pb_t)
  %has_slot = icmp ne ptr %slot, null
  br i1 %has_slot, label %s_tab_use, label %s_fallback
s_tab_use:
  %nx_p = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 6
  %ny_p = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 7
  %tab_p = getelementptr inbounds %struct.FilterSamplerSlot, ptr %slot, i64 0, i32 8
  %nx_v = load i32, ptr %nx_p, align 4
  %ny_v = load i32, ptr %ny_p, align 4
  %tab = load ptr, ptr %tab_p, align 8
  %ys = call { float, i64 } @filter_pc1d_sample(ptr %tab, i32 %ny_v, float %ry, float %uy)
  %ty_t = extractvalue { float, i64 } %ys, 0
  %row = extractvalue { float, i64 } %ys, 1
  %w64 = zext nneg i32 %nx_v to i64
  %h64 = zext nneg i32 %ny_v to i64
  %w1 = add nuw i64 %w64, 1
  %head0 = add nuw i64 %h64, %h64
  %head = add nuw i64 %head0, 1
  %stride = add nuw i64 %w1, %w64
  %offset = mul nuw i64 %stride, %row
  %idx = add nuw i64 %head, %offset
  %cdf = getelementptr float, ptr %tab, i64 %idx
  %xs = call { float, i64 } @filter_pc1d_sample(ptr %cdf, i32 %nx_v, float %rx, float %ux)
  %tx_t = extractvalue { float, i64 } %xs, 0
  %col = extractvalue { float, i64 } %xs, 1
  %weights = getelementptr float, ptr %cdf, i64 %w1
  %wp = getelementptr float, ptr %weights, i64 %col
  %wt = load float, ptr %wp, align 4
  store float %wt, ptr %out_w, align 4
  %fp0 = insertvalue %struct.Vec2f poison, float %tx_t, 0
  %fp1 = insertvalue %struct.Vec2f %fp0, float %ty_t, 1
  ret %struct.Vec2f %fp1
s_fallback:
  %ux0 = call float @llvm.fmuladd.f32(float 2.0, float %ux, float -1.0)
  %uy0 = call float @llvm.fmuladd.f32(float 2.0, float %uy, float -1.0)
  %px = fmul float %ux0, %rx
  %py = fmul float %uy0, %ry
  %p0 = insertvalue %struct.Vec2f undef, float %px, 0
  %p1 = insertvalue %struct.Vec2f %p0, float %py, 1
  %w = call float @pbrt_filter_eval(ptr %flt, %struct.Vec2f %p1)
  store float %w, ptr %out_w, align 4
  ret %struct.Vec2f %p1
}

; ============================================================================
; RGBFilm (matches pbrt-v4 PixelSensor scaling: XYZ * CIE_Y_integral -> sRGB)
; ============================================================================

; FilmBase::SampleBounds extends the pixel crop by the reconstruction filter.
; Return xmin, ymin, xmax, ymax for both camera importance and MLT sampling.
define dso_local <4 x float> @pbrt_film_sample_bounds(ptr captures(none) %film) nounwind memory(argmem: read) {
entry:
  %pmin = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %pmax = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %pr = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 11, i32 1
  %imin = load <2 x i32>, ptr %pmin, align 4
  %imax = load <2 x i32>, ptr %pmax, align 4
  %radius = load <2 x float>, ptr %pr, align 4
  %fmin = sitofp <2 x i32> %imin to <2 x float>
  %fmax = sitofp <2 x i32> %imax to <2 x float>
  %lo0 = fsub <2 x float> %fmin, %radius
  %hi0 = fadd <2 x float> %fmax, %radius
  %lo = fadd <2 x float> %lo0, <float 0.5, float 0.5>
  %hi = fsub <2 x float> %hi0, <float 0.5, float 0.5>
  %bounds = shufflevector <2 x float> %lo, <2 x float> %hi, <4 x i32> <i32 0, i32 1, i32 2, i32 3>
  ret <4 x float> %bounds
}

define dso_local i32 @pbrt_film_init(ptr %film, i32 %w, i32 %h, i32 %x0, i32 %y0, i32 %x1, i32 %y1, float %max_comp, ptr %flt) nounwind {
entry:
  %fn = icmp eq ptr %film, null
  br i1 %fn, label %ret_fail0, label %init_z
ret_fail0:
  ret i32 0
init_z:
  %f0 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %opts = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 12
  %aux = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  store %struct.FilmOptions zeroinitializer, ptr %opts, align 8
  store ptr null, ptr %aux, align 8
  store i32 0, ptr %f0, align 4
  store i32 0, ptr %f1, align 4
  store i32 0, ptr %f2, align 4
  store i32 0, ptr %f3, align 4
  store i32 0, ptr %f4, align 4
  store i32 0, ptr %f5, align 4
  store float 1.0, ptr %f6, align 4
  store float %max_comp, ptr %f7, align 4
  store i32 0, ptr %f8, align 4
  store ptr null, ptr %f9, align 8
  store ptr null, ptr %f10, align 8
  %has_flt = icmp ne ptr %flt, null
  br i1 %has_flt, label %copy_f, label %def_f
copy_f:
  %fv = load %struct.PbrtFilter, ptr %flt, align 4
  store %struct.PbrtFilter %fv, ptr %f11, align 4
  call void @filter_prepare_cache(ptr %f11)
  br label %validate
def_f:
  call void @pbrt_filter_init_default(ptr %f11)
  br label %validate

validate:
  %wb = icmp sle i32 %w, 0
  %hb = icmp sle i32 %h, 0
  %whb = or i1 %wb, %hb
  br i1 %whb, label %ret_fail0, label %clamp_pb

clamp_pb:
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %np_lo = icmp sle i64 %npix, 0
  %np_hi = icmp sgt i64 %npix, 268435456
  %np_bad = or i1 %np_lo, %np_hi
  br i1 %np_bad, label %ret_fail0, label %do_clamp

do_clamp:
  ; D3-C4: Clamp [x0, x1] to [0, w] and [y0, y1] to [0, h], require non-empty x0 < x1 && y0 < y1
  %x0_lt = icmp slt i32 %x0, 0
  %x0_a = select i1 %x0_lt, i32 0, i32 %x0
  %x0_gt = icmp sgt i32 %x0_a, %w
  %cx0 = select i1 %x0_gt, i32 %w, i32 %x0_a

  %x1_lt = icmp slt i32 %x1, 0
  %x1_a = select i1 %x1_lt, i32 0, i32 %x1
  %x1_gt = icmp sgt i32 %x1_a, %w
  %cx1 = select i1 %x1_gt, i32 %w, i32 %x1_a

  %y0_lt = icmp slt i32 %y0, 0
  %y0_a = select i1 %y0_lt, i32 0, i32 %y0
  %y0_gt = icmp sgt i32 %y0_a, %h
  %cy0 = select i1 %y0_gt, i32 %h, i32 %y0_a

  %y1_lt = icmp slt i32 %y1, 0
  %y1_a = select i1 %y1_lt, i32 0, i32 %y1
  %y1_gt = icmp sgt i32 %y1_a, %h
  %cy1 = select i1 %y1_gt, i32 %h, i32 %y1_a

  %ex = icmp sge i32 %cx0, %cx1
  %ey = icmp sge i32 %cy0, %cy1
  %empty_pb = or i1 %ex, %ey
  br i1 %empty_pb, label %ret_fail0, label %do_alloc

do_alloc:
  %bytes = shl i64 %npix, 5 ; four doubles per pixel (sensor RGB, weight)
  %pix = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bytes)
  %pix_n = icmp eq ptr %pix, null
  br i1 %pix_n, label %ret_fail0, label %store_ok

store_ok:
  store i32 %w, ptr %f0, align 4
  store i32 %h, ptr %f1, align 4
  store i32 %cx0, ptr %f2, align 4
  store i32 %cy0, ptr %f3, align 4
  store i32 %cx1, ptr %f4, align 4
  store i32 %cy1, ptr %f5, align 4
  store ptr %pix, ptr %f9, align 8
  ret i32 1
}

define dso_local void @pbrt_film_set_imaging_ratio(ptr %film, float %ratio) nounwind {
entry:
  %fn = icmp eq ptr %film, null
  br i1 %fn, label %done, label %chk_ratio
chk_ratio:
  %pos = fcmp ogt float %ratio, 0.0
  %sub = fsub float %ratio, %ratio
  %fin = fcmp oeq float %sub, 0.0
  %ok = and i1 %pos, %fin
  br i1 %ok, label %do_store, label %done
do_store:
  %f6 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 6
  store float %ratio, ptr %f6, align 4
  br label %done
done:
  ret void
}

; Film flags in field 8:
;   bits 0..2:  film_kind (0=RGB, 1=GBuffer, 2=Spectral)
;   bit 3:      FLOAT EXR output (savefp16=false)
;   bits 4..8:  sensor_id (0=cie1931, 1..17=named camera sensors)
; White balance is a separate Float (FilmOptions), not part of the flags.

define internal float @film_eval_pairs(ptr %pairs, i32 %nfloats, float %lam) nounwind memory(read) {
entry:
  %bad0 = icmp eq ptr %pairs, null
  %n = sdiv i32 %nfloats, 2
  %bad1 = icmp sle i32 %n, 0
  %bad = or i1 %bad0, %bad1
  br i1 %bad, label %ret0, label %chk_rng
chk_rng:
  %l0 = load float, ptr %pairs, align 4
  %le0 = fcmp ole float %lam, %l0
  br i1 %le0, label %ret_first, label %chk_hi
ret_first:
  %v0p_f = getelementptr float, ptr %pairs, i64 1
  %v0_f = load float, ptr %v0p_f, align 4
  ret float %v0_f
chk_hi:
  %nm1 = sub i32 %n, 1
  %nm1_2 = shl i32 %nm1, 1
  %nm1_64 = sext i32 %nm1_2 to i64
  %lnp = getelementptr float, ptr %pairs, i64 %nm1_64
  %ln = load float, ptr %lnp, align 4
  %gen = fcmp oge float %lam, %ln
  br i1 %gen, label %ret_last, label %chk_one
chk_one:
  %is1 = icmp eq i32 %n, 1
  br i1 %is1, label %ret_last, label %loop
loop:
  %i = phi i32 [ 0, %chk_one ], [ %i1, %next ]
  %done = icmp sge i32 %i, %nm1
  br i1 %done, label %ret_last, label %step
step:
  %i2 = shl i32 %i, 1
  %i2_64 = sext i32 %i2 to i64
  %a0p = getelementptr float, ptr %pairs, i64 %i2_64
  %a1p = getelementptr float, ptr %a0p, i64 2
  %la = load float, ptr %a0p, align 4
  %lb = load float, ptr %a1p, align 4
  %le_b = fcmp ole float %lam, %lb
  br i1 %le_b, label %interp, label %next
interp:
  %v0p = getelementptr float, ptr %a0p, i64 1
  %v1p = getelementptr float, ptr %a0p, i64 3
  %va = load float, ptr %v0p, align 4
  %vb = load float, ptr %v1p, align 4
  %den = fsub float %lb, %la
  %zden = fcmp ole float %den, 0.0
  %num = fsub float %lam, %la
  %t0 = fdiv float %num, %den
  %t = select i1 %zden, float 0.0, float %t0
  %res = call float @lml_lerpf(float %t, float %va, float %vb)
  ret float %res
next:
  %i1 = add i32 %i, 1
  br label %loop
ret_last:
  %vlp = getelementptr float, ptr %lnp, i64 1
  %vl = load float, ptr %vlp, align 4
  ret float %vl
ret0:
  ret float 0.0
}

define internal float @film_eval_xy(ptr %xs, ptr %ys, i32 %n, float %lam) nounwind memory(read) {
entry:
  %bad = icmp sle i32 %n, 0
  br i1 %bad, label %ret0, label %chk_rng
chk_rng:
  %l0 = load float, ptr %xs, align 4
  %nm1 = sub i32 %n, 1
  %nm1_64 = sext i32 %nm1 to i64
  %lnp = getelementptr float, ptr %xs, i64 %nm1_64
  %ln = load float, ptr %lnp, align 4
  %lt0 = fcmp olt float %lam, %l0
  %gtn = fcmp ogt float %lam, %ln
  %oob = or i1 %lt0, %gtn
  br i1 %oob, label %ret0, label %loop
loop:
  %i = phi i32 [ 0, %chk_rng ], [ %i1, %next ]
  %done = icmp sge i32 %i, %nm1
  br i1 %done, label %ret_last, label %step
step:
  %i64 = sext i32 %i to i64
  %x0p = getelementptr float, ptr %xs, i64 %i64
  %x1p = getelementptr float, ptr %x0p, i64 1
  %la = load float, ptr %x0p, align 4
  %lb = load float, ptr %x1p, align 4
  %le_b = fcmp ole float %lam, %lb
  br i1 %le_b, label %interp, label %next
interp:
  %y0p = getelementptr float, ptr %ys, i64 %i64
  %y1p = getelementptr float, ptr %y0p, i64 1
  %va = load float, ptr %y0p, align 4
  %vb = load float, ptr %y1p, align 4
  %den = fsub float %lb, %la
  %zden = fcmp ole float %den, 0.0
  %num = fsub float %lam, %la
  %t0 = fdiv float %num, %den
  %t = select i1 %zden, float 0.0, float %t0
  %res = call float @lml_lerpf(float %t, float %va, float %vb)
  ret float %res
next:
  %i1 = add i32 %i, 1
  br label %loop
ret_last:
  %ylp = getelementptr float, ptr %ys, i64 %nm1_64
  %yl = load float, ptr %ylp, align 4
  ret float %yl
ret0:
  ret float 0.0
}

define internal ptr @film_ensure_sensor_lut(i32 %sid) nounwind {
entry:
  %nf_r = alloca i32, align 4
  %nf_g = alloca i32, align 4
  %nf_b = alloca i32, align 4
  %dummy_n = alloca i32, align 4
  %lo_ok = icmp sge i32 %sid, 1
  %hi_ok = icmp sle i32 %sid, 17
  %ok = and i1 %lo_ok, %hi_ok
  br i1 %ok, label %chk_ready, label %ret_cie
ret_cie:
  %cie = call ptr @pbrt_spectrum_cie_xyz_lut()
  ret ptr %cie
chk_ready:
  %idx = sub i32 %sid, 1
  %idx64 = zext nneg i32 %idx to i64
  %rdp = getelementptr inbounds [17 x i32], ptr @g_sensor_lut_ready, i64 0, i64 %idx64
  %buf = getelementptr inbounds [17 x [472 x <4 x float>]], ptr @g_sensor_lut_buf, i64 0, i64 %idx64, i64 0
  %rdy = load atomic i32, ptr %rdp acquire, align 4
  %is_rdy = icmp ne i32 %rdy, 0
  br i1 %is_rdy, label %ret_buf, label %build
build:
  %dp = getelementptr inbounds [17 x %struct.PbrtSensorDesc], ptr @g_sensor_descs, i64 0, i64 %idx64
  %rnp = getelementptr inbounds %struct.PbrtSensorDesc, ptr %dp, i64 0, i32 1
  %gnp = getelementptr inbounds %struct.PbrtSensorDesc, ptr %dp, i64 0, i32 2
  %bnp = getelementptr inbounds %struct.PbrtSensorDesc, ptr %dp, i64 0, i32 3
  %rn = load ptr, ptr %rnp, align 8
  %gn = load ptr, ptr %gnp, align 8
  %bn = load ptr, ptr %bnp, align 8
  %rp = call ptr @pbrt_find_named_spectrum(ptr %rn, ptr %nf_r, ptr %dummy_n)
  %gp = call ptr @pbrt_find_named_spectrum(ptr %gn, ptr %nf_g, ptr %dummy_n)
  %bp = call ptr @pbrt_find_named_spectrum(ptr %bn, ptr %nf_b, ptr %dummy_n)
  %nfr = load i32, ptr %nf_r, align 4
  %nfg = load i32, ptr %nf_g, align 4
  %nfb = load i32, ptr %nf_b, align 4
  %ok_r = icmp ne ptr %rp, null
  %ok_g = icmp ne ptr %gp, null
  %ok_b = icmp ne ptr %bp, null
  %ok_rg = and i1 %ok_r, %ok_g
  %ok_all = and i1 %ok_rg, %ok_b
  br i1 %ok_all, label %fill_loop, label %ret_cie
fill_loop:
  %k = phi i32 [ 0, %build ], [ %k1, %fill_loop ]
  %lam_i = add i32 %k, 360
  %lam_f = sitofp i32 %lam_i to float
  %vr = call float @film_eval_pairs(ptr %rp, i32 %nfr, float %lam_f)
  %vg = call float @film_eval_pairs(ptr %gp, i32 %nfg, float %lam_f)
  %vb = call float @film_eval_pairs(ptr %bp, i32 %nfb, float %lam_f)
  %v0 = insertelement <4 x float> zeroinitializer, float %vr, i32 0
  %v1 = insertelement <4 x float> %v0, float %vg, i32 1
  %v2 = insertelement <4 x float> %v1, float %vb, i32 2
  %k64 = zext nneg i32 %k to i64
  %dst = getelementptr inbounds <4 x float>, ptr %buf, i64 %k64
  store <4 x float> %v2, ptr %dst, align 16
  %k1 = add i32 %k, 1
  %more = icmp slt i32 %k1, 471
  br i1 %more, label %fill_loop, label %fill_done
fill_done:
  %sent = getelementptr inbounds <4 x float>, ptr %buf, i64 471
  store <4 x float> zeroinitializer, ptr %sent, align 16
  store atomic i32 1, ptr %rdp release, align 4
  br label %ret_buf
ret_buf:
  ret ptr %buf
}

define dso_local i32 @pbrt_film_lookup_sensor_id(ptr %name) nounwind memory(read) {
entry:
  %is_null = icmp eq ptr %name, null
  br i1 %is_null, label %ret0, label %loop
loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %next ]
  %dp = getelementptr inbounds [17 x %struct.PbrtSensorDesc], ptr @g_sensor_descs, i64 0, i64 %i, i32 0
  %sn = load ptr, ptr %dp, align 8
  %eq = call i32 @lml_str_eq(ptr %name, ptr %sn)
  %hit = icmp ne i32 %eq, 0
  br i1 %hit, label %found, label %next
found:
  %i32 = trunc i64 %i to i32
  %sid = add i32 %i32, 1
  ret i32 %sid
next:
  %i1 = add i64 %i, 1
  %more = icmp ult i64 %i1, 17
  br i1 %more, label %loop, label %ret0
ret0:
  ret i32 0
}

define dso_local void @pbrt_film_set_sensor_id(ptr %film, i32 %sid) nounwind {
entry:
  %fn = icmp eq ptr %film, null
  br i1 %fn, label %done, label %chk
chk:
  %lo_ok = icmp sge i32 %sid, 0
  %hi_ok = icmp sle i32 %sid, 17
  %ok = and i1 %lo_ok, %hi_ok
  %s_cl = select i1 %ok, i32 %sid, i32 0
  %f8 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %old8 = load i32, ptr %f8, align 4
  ; Clear bits 4..8 (mask = ~(31 << 4) = -497)
  %keep = and i32 %old8, -497
  %sbits = shl i32 %s_cl, 4
  %n8 = or i32 %keep, %sbits
  store i32 %n8, ptr %f8, align 4
  %is_named = icmp sgt i32 %s_cl, 0
  br i1 %is_named, label %warm, label %done
warm:
  %lut = call ptr @film_ensure_sensor_lut(i32 %s_cl)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_film_set_sensor(ptr %film, ptr %name) nounwind {
entry:
  %sid = call i32 @pbrt_film_lookup_sensor_id(ptr %name)
  call void @pbrt_film_set_sensor_id(ptr %film, i32 %sid)
  ret void
}

define dso_local ptr @pbrt_film_sensor_lut(ptr %film) nounwind {
entry:
  %fn = icmp eq ptr %film, null
  br i1 %fn, label %ret_cie, label %ld
ld:
  %f8 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %v8 = load i32, ptr %f8, align 4
  %sh = lshr i32 %v8, 4
  %sid = and i32 %sh, 31
  %is_cie = icmp eq i32 %sid, 0
  br i1 %is_cie, label %ret_cie, label %ret_named
ret_cie:
  %cie = call ptr @pbrt_spectrum_cie_xyz_lut()
  ret ptr %cie
ret_named:
  %lut = call ptr @film_ensure_sensor_lut(i32 %sid)
  ret ptr %lut
}

define dso_local void @pbrt_film_set_whitebalance(ptr %film, float %wb_temp) nounwind {
entry:
  %fn = icmp eq ptr %film, null
  br i1 %fn, label %done, label %chk
chk:
  %dst = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 0
  %positive = fcmp ogt float %wb_temp, 0.0
  %finite = fcmp olt float %wb_temp, 0x7FF0000000000000
  %ok = and i1 %positive, %finite
  %wb = select i1 %ok, float %wb_temp, float 0.0
  store float %wb, ptr %dst, align 4
  br label %done
done:
  ret void
}

define internal %struct.Vec3f @film_xy_to_xyz(float %x, float %y) nounwind memory(none) {
entry:
  %yz = fcmp oeq float %y, 0.0
  br i1 %yz, label %ret0, label %calc
ret0:
  %rz = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  ret %struct.Vec3f %rz
calc:
  %X = fdiv float %x, %y
  %s = fadd float %x, %y
  %om = fsub float 1.0, %s
  %Z = fdiv float %om, %y
  %r = call %struct.Vec3f @pbrt_vec3_make(float %X, float 1.0, float %Z)
  ret %struct.Vec3f %r
}

; Populate [471 x float] with Spectra::D(temp_k) over 360..830nm matching v4/src/pbrt/util/spectrum.cpp
define internal void @film_build_d_illum(float %temp_k, ptr %out471) nounwind {
entry:
  %svals = alloca [107 x float], align 4
  %scaled = fmul float %temp_k, 0x3FF7055320000000
  %cct = fdiv float %scaled, 0x3FF7020C40000000
  %lt4k = fcmp olt float %cct, 4000.0
  br i1 %lt4k, label %bb_loop, label %cie_d
bb_loop:
  %bi = phi i32 [ 0, %entry ], [ %bi1, %bb_loop ]
  %blam_i = add i32 %bi, 360
  %blam_f = sitofp i32 %blam_i to float
  %bv = call float @pbrt_blackbody_normalized(float %blam_f, float %cct)
  %bi64 = zext nneg i32 %bi to i64
  %bdst = getelementptr float, ptr %out471, i64 %bi64
  store float %bv, ptr %bdst, align 4
  %bi1 = add i32 %bi, 1
  %bmore = icmp slt i32 %bi1, 471
  br i1 %bmore, label %bb_loop, label %done
cie_d:
  %t_sq = fmul float %cct, %cct
  %t_cube = fmul float %t_sq, %cct
  %le7k = fcmp ole float %cct, 7000.0
  %c3 = select i1 %le7k, float 0xC1F12993E0000000, float 0xC1DDE5CF20000000
  %c2 = select i1 %le7k, float 0x4146A47C00000000, float 0x413D04E800000000
  %c1 = select i1 %le7k, float 0x4058C70A40000000, float 0x406EEF5C40000000
  %c0 = select i1 %le7k, float 0x3FCF3D74E0000000, float 0x3FCE5753A0000000
  %x3 = fdiv float %c3, %t_cube
  %x2 = fdiv float %c2, %t_sq
  %x1 = fdiv float %c1, %cct
  %x32 = fadd float %x3, %x2
  %x321 = fadd float %x32, %x1
  %x = fadd float %x321, %c0
  %mx = fmul float -3.0, %x
  %mx2 = fmul float %mx, %x
  %y0 = fmul float 0x4006F5C280000000, %x
  %y1 = fadd float %mx2, %y0
  %y = fsub float %y1, 0x3FD19999A0000000
  %ma = call float @llvm.fmuladd.f32(float 0x3FD06594A0000000, float %x, float 0x3F98ADABA0000000)
  %M = call float @llvm.fmuladd.f32(float 0xBFE77DBF40000000, float %y, float %ma)
  %m1a = call float @llvm.fmuladd.f32(float 0xBFFC532620000000, float %x, float 0xBFF59FBE80000000)
  %m1n = call float @llvm.fmuladd.f32(float 0x4017A54600000000, float %y, float %m1a)
  %M1 = fdiv float %m1n, %M
  %m2a = call float @llvm.fmuladd.f32(float 0xC03F714120000000, float %x, float 0x3F9EB851E0000000)
  %m2n = call float @llvm.fmuladd.f32(float 0x403E125AE0000000, float %y, float %m2a)
  %M2 = fdiv float %m2n, %M
  br label %sv_loop
sv_loop:
  %si = phi i32 [ 0, %cie_d ], [ %si1, %sv_loop ]
  %si64 = zext nneg i32 %si to i64
  %s0p = getelementptr [107 x float], ptr @g_spec_CIE_S0, i64 0, i64 %si64
  %s1p = getelementptr [107 x float], ptr @g_spec_CIE_S1, i64 0, i64 %si64
  %s2p = getelementptr [107 x float], ptr @g_spec_CIE_S2, i64 0, i64 %si64
  %v0s = load float, ptr %s0p, align 4
  %v1s = load float, ptr %s1p, align 4
  %v2s = load float, ptr %s2p, align 4
  %t1 = call float @llvm.fmuladd.f32(float %v1s, float %M1, float %v0s)
  %t2 = call float @llvm.fmuladd.f32(float %v2s, float %M2, float %t1)
  ; Spectra::D has an unsuffixed 0.01 after the FP32 sum.
  %knot = fpext float %t2 to double
  %sv_d = fmul double %knot, 0.01
  %sv = fptrunc double %sv_d to float
  %svp = getelementptr [107 x float], ptr %svals, i64 0, i64 %si64
  store float %sv, ptr %svp, align 4
  %si1 = add i32 %si, 1
  %smore = icmp slt i32 %si1, 107
  br i1 %smore, label %sv_loop, label %d_loop
d_loop:
  %di = phi i32 [ 0, %sv_loop ], [ %di1, %d_loop ]
  %dlam_i = add i32 %di, 360
  %dlam_f = sitofp i32 %dlam_i to float
  %dv = call float @film_eval_xy(ptr @g_spec_CIE_S_lambda, ptr %svals, i32 107, float %dlam_f)
  %di64 = zext nneg i32 %di to i64
  %ddst = getelementptr float, ptr %out471, i64 %di64
  store float %dv, ptr %ddst, align 4
  %di1 = add i32 %di, 1
  %dmore = icmp slt i32 %di1, 471
  br i1 %dmore, label %d_loop, label %done
done:
  ret void
}

; Compute CIE xy chromaticity of Spectra::D(temp_k)
define internal %struct.Vec2f @film_d_illum_xy(float %temp_k) nounwind {
entry:
  %d_ill = alloca [471 x float], align 4
  call void @film_build_d_illum(float %temp_k, ptr %d_ill)
  br label %sum_loop
sum_loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %sum_loop ]
  %sx = phi float [ 0.0, %entry ], [ %sx1, %sum_loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy1, %sum_loop ]
  %sz = phi float [ 0.0, %entry ], [ %sz1, %sum_loop ]
  %i64 = zext nneg i32 %i to i64
  %vp = getelementptr [471 x float], ptr %d_ill, i64 0, i64 %i64
  %v = load float, ptr %vp, align 4
  %cxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i64
  %cyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %czp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i64
  %cx = load float, ptr %cxp, align 4
  %cy = load float, ptr %cyp, align 4
  %cz = load float, ptr %czp, align 4
  %sx1 = call float @llvm.fmuladd.f32(float %v, float %cx, float %sx)
  %sy1 = call float @llvm.fmuladd.f32(float %v, float %cy, float %sy)
  %sz1 = call float @llvm.fmuladd.f32(float %v, float %cz, float %sz)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %sum_loop, label %norm
norm:
  %s0 = fadd float %sx1, %sy1
  %sum = fadd float %s0, %sz1
  %pos = fcmp ogt float %sum, 0.0
  %rx = fdiv float %sx1, %sum
  %ry = fdiv float %sy1, %sum
  %fx = select i1 %pos, float %rx, float 0x3FD403B7E0000000
  %fy = select i1 %pos, float %ry, float 0x3FD50EB760000000
  %r0 = insertvalue %struct.Vec2f undef, float %fx, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %fy, 1
  ret %struct.Vec2f %r1
}

; Compute 3x3 XYZFromSensorRGB for named camera sensor (sid in 1..17) via 24 ColorChecker swatches least squares
define internal i32 @film_compute_named_sensor_xyz_mat(i32 %sid, float %wb_temp, ptr %out_xyz_from_sensor) nounwind {
entry:
  %d_ill = alloca [471 x float], align 4
  %d65_ill = alloca [471 x float], align 4
  %nf_d65 = alloca i32, align 4
  %dn_d65 = alloca i32, align 4
  %ata = alloca [9 x float], align 4
  %atb = alloca [9 x float], align 4
  %atai = alloca [9 x float], align 4
  %mt = alloca [9 x float], align 4

  %slut = call ptr @film_ensure_sensor_lut(i32 %sid)
  %wb_pos = fcmp ogt float %wb_temp, 0.0
  %wb_eff = select i1 %wb_pos, float %wb_temp, float 6500.0
  call void @film_build_d_illum(float %wb_eff, ptr %d_ill)

  %d65_p = call ptr @pbrt_find_named_spectrum(ptr @g_s_d65, ptr %nf_d65, ptr %dn_d65)
  %nfd65 = load i32, ptr %nf_d65, align 4
  %has_d65 = icmp ne ptr %d65_p, null
  br i1 %has_d65, label %build_d65, label %fail

build_d65:
  br label %d65_loop
d65_loop:
  %k = phi i32 [ 0, %build_d65 ], [ %k1, %d65_loop ]
  %wg = phi float [ 0.0, %build_d65 ], [ %wg1, %d65_loop ]
  %wy = phi float [ 0.0, %build_d65 ], [ %wy1, %d65_loop ]
  %d65y = phi float [ 0.0, %build_d65 ], [ %d65y1, %d65_loop ]
  %kl_i = add i32 %k, 360
  %kl_f = sitofp i32 %kl_i to float
  %v65 = call float @film_eval_pairs(ptr %d65_p, i32 %nfd65, float %kl_f)
  %k64 = zext nneg i32 %k to i64
  %d65_dst = getelementptr [471 x float], ptr %d65_ill, i64 0, i64 %k64
  store float %v65, ptr %d65_dst, align 4
  %di_p = getelementptr [471 x float], ptr %d_ill, i64 0, i64 %k64
  %vdi = load float, ptr %di_p, align 4
  %sl_p = getelementptr inbounds <4 x float>, ptr %slut, i64 %k64
  %sl_v = load <4 x float>, ptr %sl_p, align 16
  %sl_g = extractelement <4 x float> %sl_v, i32 1
  %cy_p = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %k64
  %cy = load float, ptr %cy_p, align 4
  %p_wg = fmul float %vdi, %sl_g
  %p_wy = fmul float %vdi, %cy
  %p_65 = fmul float %v65, %cy
  %wg1 = fadd float %wg, %p_wg
  %wy1 = fadd float %wy, %p_wy
  %d65y1 = fadd float %d65y, %p_65
  %k1 = add i32 %k, 1
  %kmore = icmp slt i32 %k1, 471
  br i1 %kmore, label %d65_loop, label %chk_ints

chk_ints:
  %wg_ok = fcmp ogt float %wg1, 0.0
  %d65_ok = fcmp ogt float %d65y1, 0.0
  %ints_ok = and i1 %wg_ok, %d65_ok
  br i1 %ints_ok, label %zero_ab, label %fail

zero_ab:
  %ratio = fdiv float %wy1, %wg1
  store [9 x float] zeroinitializer, ptr %ata, align 4
  store [9 x float] zeroinitializer, ptr %atb, align 4
  br label %sw_loop

sw_loop:
  %s = phi i32 [ 0, %zero_ab ], [ %s1, %sw_accum ]
  %s_done = icmp sge i32 %s, 24
  br i1 %s_done, label %solve, label %sw_init

sw_init:
  %s64 = zext nneg i32 %s to i64
  %sw_row = getelementptr inbounds [24 x [36 x float]], ptr @g_cc_swatches, i64 0, i64 %s64
  br label %lam_loop

lam_loop:
  ; Full [360..830]nm integration (lk in 0..470) with ColorChecker swatches clamped at [380..730]nm endpoints
  %lk = phi i32 [ 0, %sw_init ], [ %lk1, %lam_loop ]
  %cr = phi float [ 0.0, %sw_init ], [ %cr1, %lam_loop ]
  %cg = phi float [ 0.0, %sw_init ], [ %cg1, %lam_loop ]
  %cb = phi float [ 0.0, %sw_init ], [ %cb1, %lam_loop ]
  %ox = phi float [ 0.0, %sw_init ], [ %ox1, %lam_loop ]
  %oy = phi float [ 0.0, %sw_init ], [ %oy1, %lam_loop ]
  %oz = phi float [ 0.0, %sw_init ], [ %oz1, %lam_loop ]
  %lk_lt20 = icmp slt i32 %lk, 20
  %lk_lo = select i1 %lk_lt20, i32 20, i32 %lk
  %lk_gt370 = icmp sgt i32 %lk_lo, 370
  %lk_cl = select i1 %lk_gt370, i32 370, i32 %lk_lo
  %lk_off = sub i32 %lk_cl, 20
  %seg = sdiv i32 %lk_off, 10
  %rem = srem i32 %lk_off, 10
  %seg_is35 = icmp sge i32 %seg, 35
  %si_a = select i1 %seg_is35, i32 34, i32 %seg
  %si_b = add i32 %si_a, 1
  %rem_f = sitofp i32 %rem to float
  %tf0 = fdiv float %rem_f, 10.0
  %tf = select i1 %seg_is35, float 1.0, float %tf0
  %sia64 = zext nneg i32 %si_a to i64
  %sib64 = zext nneg i32 %si_b to i64
  %swp0 = getelementptr inbounds [36 x float], ptr %sw_row, i64 0, i64 %sia64
  %swp1 = getelementptr inbounds [36 x float], ptr %sw_row, i64 0, i64 %sib64
  %swv0 = load float, ptr %swp0, align 4
  %swv1 = load float, ptr %swp1, align 4
  %sw_f = call float @lml_lerpf(float %tf, float %swv0, float %swv1)

  %lk64 = zext nneg i32 %lk to i64
  %ldi_p = getelementptr [471 x float], ptr %d_ill, i64 0, i64 %lk64
  %ld65_p = getelementptr [471 x float], ptr %d65_ill, i64 0, i64 %lk64
  %ldi_f = load float, ptr %ldi_p, align 4
  %ld65_f = load float, ptr %ld65_p, align 4

  %lsl_p = getelementptr inbounds <4 x float>, ptr %slut, i64 %lk64
  %lsl_v = load <4 x float>, ptr %lsl_p, align 16
  %sr_f = extractelement <4 x float> %lsl_v, i32 0
  %sg_f = extractelement <4 x float> %lsl_v, i32 1
  %sb_f = extractelement <4 x float> %lsl_v, i32 2

  %lcx_p = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %lk64
  %lcy_p = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %lk64
  %lcz_p = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %lk64
  %lcx_f = load float, ptr %lcx_p, align 4
  %lcy_f = load float, ptr %lcy_p, align 4
  %lcz_f = load float, ptr %lcz_p, align 4

  %dcr_r = fmul float %sr_f, %sw_f
  %dcr = fmul float %dcr_r, %ldi_f
  %dcg_r = fmul float %sg_f, %sw_f
  %dcg = fmul float %dcg_r, %ldi_f
  %dcb_r = fmul float %sb_f, %sw_f
  %dcb = fmul float %dcb_r, %ldi_f
  %dox_r = fmul float %lcx_f, %sw_f
  %dox = fmul float %dox_r, %ld65_f
  %doy_r = fmul float %lcy_f, %sw_f
  %doy = fmul float %doy_r, %ld65_f
  %doz_r = fmul float %lcz_f, %sw_f
  %doz = fmul float %doz_r, %ld65_f
  %cr1 = fadd float %cr, %dcr
  %cg1 = fadd float %cg, %dcg
  %cb1 = fadd float %cb, %dcb
  %ox1 = fadd float %ox, %dox
  %oy1 = fadd float %oy, %doy
  %oz1 = fadd float %oz, %doz
  %lk1 = add i32 %lk, 1
  %lmore = icmp sle i32 %lk1, 470
  br i1 %lmore, label %lam_loop, label %sw_accum

sw_accum:
  %a0 = fdiv float %cr1, %wg1
  %a1 = fdiv float %cg1, %wg1
  %a2 = fdiv float %cb1, %wg1
  %b0_n = fdiv float %ox1, %d65y1
  %b0 = fmul float %b0_n, %ratio
  %b1_n = fdiv float %oy1, %d65y1
  %b1 = fmul float %b1_n, %ratio
  %b2_n = fdiv float %oz1, %d65y1
  %b2 = fmul float %b2_n, %ratio

  %aa0 = getelementptr float, ptr %ata, i64 0
  %aa1 = getelementptr float, ptr %ata, i64 1
  %aa2 = getelementptr float, ptr %ata, i64 2
  %aa3 = getelementptr float, ptr %ata, i64 3
  %aa4 = getelementptr float, ptr %ata, i64 4
  %aa5 = getelementptr float, ptr %ata, i64 5
  %aa6 = getelementptr float, ptr %ata, i64 6
  %aa7 = getelementptr float, ptr %ata, i64 7
  %aa8 = getelementptr float, ptr %ata, i64 8
  %ab0 = getelementptr float, ptr %atb, i64 0
  %ab1 = getelementptr float, ptr %atb, i64 1
  %ab2 = getelementptr float, ptr %atb, i64 2
  %ab3 = getelementptr float, ptr %atb, i64 3
  %ab4 = getelementptr float, ptr %atb, i64 4
  %ab5 = getelementptr float, ptr %atb, i64 5
  %ab6 = getelementptr float, ptr %atb, i64 6
  %ab7 = getelementptr float, ptr %atb, i64 7
  %ab8 = getelementptr float, ptr %atb, i64 8

  %va0 = load float, ptr %aa0, align 4
  %va1 = load float, ptr %aa1, align 4
  %va2 = load float, ptr %aa2, align 4
  %va3 = load float, ptr %aa3, align 4
  %va4 = load float, ptr %aa4, align 4
  %va5 = load float, ptr %aa5, align 4
  %va6 = load float, ptr %aa6, align 4
  %va7 = load float, ptr %aa7, align 4
  %va8 = load float, ptr %aa8, align 4
  %pa00 = fmul float %a0, %a0
  %pa01 = fmul float %a0, %a1
  %pa02 = fmul float %a0, %a2
  %pa11 = fmul float %a1, %a1
  %pa12 = fmul float %a1, %a2
  %pa22 = fmul float %a2, %a2
  %na0 = fadd float %va0, %pa00
  %na1 = fadd float %va1, %pa01
  %na2 = fadd float %va2, %pa02
  %na3 = fadd float %va3, %pa01
  %na4 = fadd float %va4, %pa11
  %na5 = fadd float %va5, %pa12
  %na6 = fadd float %va6, %pa02
  %na7 = fadd float %va7, %pa12
  %na8 = fadd float %va8, %pa22
  store float %na0, ptr %aa0, align 4
  store float %na1, ptr %aa1, align 4
  store float %na2, ptr %aa2, align 4
  store float %na3, ptr %aa3, align 4
  store float %na4, ptr %aa4, align 4
  store float %na5, ptr %aa5, align 4
  store float %na6, ptr %aa6, align 4
  store float %na7, ptr %aa7, align 4
  store float %na8, ptr %aa8, align 4

  %vb0 = load float, ptr %ab0, align 4
  %vb1 = load float, ptr %ab1, align 4
  %vb2 = load float, ptr %ab2, align 4
  %vb3 = load float, ptr %ab3, align 4
  %vb4 = load float, ptr %ab4, align 4
  %vb5 = load float, ptr %ab5, align 4
  %vb6 = load float, ptr %ab6, align 4
  %vb7 = load float, ptr %ab7, align 4
  %vb8 = load float, ptr %ab8, align 4
  %pb00 = fmul float %a0, %b0
  %pb01 = fmul float %a0, %b1
  %pb02 = fmul float %a0, %b2
  %pb10 = fmul float %a1, %b0
  %pb11 = fmul float %a1, %b1
  %pb12 = fmul float %a1, %b2
  %pb20 = fmul float %a2, %b0
  %pb21 = fmul float %a2, %b1
  %pb22 = fmul float %a2, %b2
  %nb0 = fadd float %vb0, %pb00
  %nb1 = fadd float %vb1, %pb01
  %nb2 = fadd float %vb2, %pb02
  %nb3 = fadd float %vb3, %pb10
  %nb4 = fadd float %vb4, %pb11
  %nb5 = fadd float %vb5, %pb12
  %nb6 = fadd float %vb6, %pb20
  %nb7 = fadd float %vb7, %pb21
  %nb8 = fadd float %vb8, %pb22
  store float %nb0, ptr %ab0, align 4
  store float %nb1, ptr %ab1, align 4
  store float %nb2, ptr %ab2, align 4
  store float %nb3, ptr %ab3, align 4
  store float %nb4, ptr %ab4, align 4
  store float %nb5, ptr %ab5, align 4
  store float %nb6, ptr %ab6, align 4
  store float %nb7, ptr %ab7, align 4
  store float %nb8, ptr %ab8, align 4

  %s1 = add i32 %s, 1
  br label %sw_loop

solve:
  ; LinearLeastSquares<3>: transpose(Inverse(AtA) * AtB).
  %inv = call i32 @pbrt_mat3_invert(ptr %ata, ptr %atai)
  %success = icmp ne i32 %inv, 0
  br i1 %success, label %mul, label %fail
mul:
  call void @pbrt_mat3_mul(ptr %atai, ptr %atb, ptr %mt)
  br label %transpose
transpose:
  %n = phi i64 [ 0, %mul ], [ %next, %transpose ]
  %row = udiv i64 %n, 3
  %col = urem i64 %n, 3
  %off = mul i64 %col, 3
  %src = add i64 %off, %row
  %ip = getelementptr float, ptr %mt, i64 %src
  %v = load float, ptr %ip, align 4
  %op = getelementptr float, ptr %out_xyz_from_sensor, i64 %n
  store float %v, ptr %op, align 4
  %next = add i64 %n, 1
  %more = icmp ult i64 %next, 9
  br i1 %more, label %transpose, label %ret_ok
ret_ok:
  ret i32 1
fail:
  ret i32 0
}

; Compute final 3x3 outputRGBFromSensorRGB = outputColorSpace.RGBFromXYZ * XYZFromSensorRGB
define internal void @film_compute_out_rgb_from_sensor(i32 %sid, float %wb_temp, ptr %output_cs, ptr %out_mat) nounwind {
entry:
  %diag = alloca %struct.SquareMatrix3, align 4
  %tmp1 = alloca %struct.SquareMatrix3, align 4
  %xyz_from_sens = alloca %struct.SquareMatrix3, align 4

  %srgb = call ptr @pbrt_colorspace_srgb()
  %specified = icmp ne ptr %output_cs, null
  %cs = select i1 %specified, ptr %output_cs, ptr %srgb
  %il_p = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 6
  %il = load ptr, ptr %il_p, align 8
  %has_cs = icmp ne ptr %il, null
  br i1 %has_cs, label %use_cs, label %use_fb
use_cs:
  %wp = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 3
  %w_cs = load %struct.Vec2f, ptr %wp, align 4
  %tx_cs = extractvalue %struct.Vec2f %w_cs, 0
  %ty_cs = extractvalue %struct.Vec2f %w_cs, 1
  %rfx_cs = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 5
  br label %disp
use_fb:
  br label %disp
disp:
  %tx = phi float [ %tx_cs, %use_cs ], [ 0x3FD403B7E0000000, %use_fb ]
  %ty = phi float [ %ty_cs, %use_cs ], [ 0x3FD50EB760000000, %use_fb ]
  %rfx = phi ptr [ %rfx_cs, %use_cs ], [ @g_wb_srgb_rfx_fb, %use_fb ]

  %is_named = icmp sgt i32 %sid, 0
  br i1 %is_named, label %do_named, label %do_cie

do_named:
  %nok = call i32 @film_compute_named_sensor_xyz_mat(i32 %sid, float %wb_temp, ptr %xyz_from_sens)
  %n_good = icmp ne i32 %nok, 0
  br i1 %n_good, label %mul_rfx, label %do_cie

do_cie:
  %has_wb = fcmp ogt float %wb_temp, 0.0
  br i1 %has_wb, label %do_cie_wb, label %copy_rfx

copy_rfx:
  %rfx_v = load %struct.SquareMatrix3, ptr %rfx, align 4
  store %struct.SquareMatrix3 %rfx_v, ptr %out_mat, align 4
  ret void

do_cie_wb:
  %src_xy = call %struct.Vec2f @film_d_illum_xy(float %wb_temp)
  %sx = extractvalue %struct.Vec2f %src_xy, 0
  %sy = extractvalue %struct.Vec2f %src_xy, 1
  %sxyz = call %struct.Vec3f @film_xy_to_xyz(float %sx, float %sy)
  %txyz = call %struct.Vec3f @film_xy_to_xyz(float %tx, float %ty)
  %slms = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr @g_wb_lms_from_xyz, %struct.Vec3f %sxyz)
  %tlms = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr @g_wb_lms_from_xyz, %struct.Vec3f %txyz)
  %s0 = extractvalue %struct.Vec3f %slms, 0
  %s1 = extractvalue %struct.Vec3f %slms, 1
  %s2 = extractvalue %struct.Vec3f %slms, 2
  %t0 = extractvalue %struct.Vec3f %tlms, 0
  %t1 = extractvalue %struct.Vec3f %tlms, 1
  %t2 = extractvalue %struct.Vec3f %tlms, 2
  %z0 = fcmp oeq float %s0, 0.0
  %z1 = fcmp oeq float %s1, 0.0
  %z2 = fcmp oeq float %s2, 0.0
  %q0 = fdiv float %t0, %s0
  %q1 = fdiv float %t1, %s1
  %q2 = fdiv float %t2, %s2
  %d0 = select i1 %z0, float 1.0, float %q0
  %d1 = select i1 %z1, float 1.0, float %q1
  %d2 = select i1 %z2, float 1.0, float %q2
  store [9 x float] zeroinitializer, ptr %diag, align 4
  %dp0 = getelementptr float, ptr %diag, i64 0
  %dp4 = getelementptr float, ptr %diag, i64 4
  %dp8 = getelementptr float, ptr %diag, i64 8
  store float %d0, ptr %dp0, align 4
  store float %d1, ptr %dp4, align 4
  store float %d2, ptr %dp8, align 4
  call void @pbrt_mat3_mul(ptr @g_wb_xyz_from_lms, ptr %diag, ptr %tmp1)
  call void @pbrt_mat3_mul(ptr %tmp1, ptr @g_wb_lms_from_xyz, ptr %xyz_from_sens)
  br label %mul_rfx

mul_rfx:
  call void @pbrt_mat3_mul(ptr %rfx, ptr %xyz_from_sens, ptr %out_mat)
  ret void
}

declare void @pbrt_spectral_splat(ptr, i64, <4 x float>, %struct.SampledWavelengths, float)
declare void @pbrt_spectral_sample(ptr, i32, i32, <4 x float>, %struct.SampledWavelengths, float)

define dso_local void @pbrt_film_free(ptr %film) nounwind {
entry:
  %aux_p = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 13
  %aux = load ptr, ptr %aux_p, align 8
  call void @lml_free(ptr %aux)
  store ptr null, ptr %aux_p, align 8
  %f9 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %pix = load ptr, ptr %f9, align 8
  %spl = load ptr, ptr %f10, align 8
  call void @lml_free(ptr %pix)
  call void @lml_free(ptr %spl)
  store ptr null, ptr %f9, align 8
  store ptr null, ptr %f10, align 8
  ret void
}

define dso_local void @pbrt_film_alloc_splats(ptr %film) nounwind {
entry:
  %f10 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %cur = load ptr, ptr %f10, align 8
  %already = icmp ne ptr %cur, null
  br i1 %already, label %done, label %alloc
alloc:
  %f0 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %w = load i32, ptr %f0, align 4
  %h = load i32, ptr %f1, align 4
  %wb = icmp sle i32 %w, 0
  %hb = icmp sle i32 %h, 0
  %whb = or i1 %wb, %hb
  br i1 %whb, label %done, label %alloc_ok
alloc_ok:
  %w64 = sext i32 %w to i64
  %h64 = sext i32 %h to i64
  %npix = mul i64 %w64, %h64
  %np_hi = icmp sgt i64 %npix, 268435456
  br i1 %np_hi, label %done, label %alloc_go
alloc_go:
  %bytes = mul i64 %npix, 24 ; three atomic doubles per pixel
  %buf = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %bytes)
  store ptr %buf, ptr %f10, align 8
  br label %done
done:
  ret void
}

; Convert SampledSpectrum L -> linear sRGB using pbrt-v4 PixelSensor convention
; Convert SampledSpectrum L -> raw Sensor RGB using Film's PixelSensor (CIE XYZ for default cie1931)
define dso_local %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr %film, <4 x float> %L, %struct.SampledWavelengths %swl) nounwind {
entry:
  %lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %rgb = call %struct.Vec3f @pbrt_swl_to_lut4(ptr %lut, <4 x float> %L, %struct.SampledWavelengths %swl)
  ret %struct.Vec3f %rgb
}

; Legacy helper: convert SampledSpectrum L -> linear sRGB (for standalone callers)
define dso_local %struct.Vec3f @pbrt_spectrum_to_sensor_rgb(<4 x float> %L, %struct.SampledWavelengths %swl) nounwind memory(read) {
entry:
  %xyz = call %struct.Vec3f @pbrt_swl_to_xyz_unscaled(<4 x float> %L, %struct.SampledWavelengths %swl)
  %cs = call ptr @pbrt_colorspace_srgb()
  %m_p = getelementptr inbounds %struct.RGBColorSpace, ptr %cs, i64 0, i32 5
  %rgb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %m_p, %struct.Vec3f %xyz)
  ret %struct.Vec3f %rgb
}

; One implementation for register-resident tile sums and standalone AddSample.
declare i1 @llvm.expect.i1(i1, i1)

define dso_local <4 x double> @pbrt_film_accum_sample(<4 x double> %acc, ptr captures(none) %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight, float %ir, float %mc) nounwind memory(read) alwaysinline {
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
  %wd = fpext float %weight to double
  %wa = insertelement <4 x double> zeroinitializer, double %wd, i32 3
  %acc_blk = fadd <4 x double> %acc, %wa
  ret <4 x double> %acc_blk
eval_rgb:
  %rgb = call %struct.Vec3f @pbrt_swl_to_lut4(ptr %sensor_lut, <4 x float> %L, %struct.SampledWavelengths %swl)
  %r_raw = extractvalue %struct.Vec3f %rgb, 0
  %g_raw = extractvalue %struct.Vec3f %rgb, 1
  %b_raw = extractvalue %struct.Vec3f %rgb, 2
  %r0 = fmul float %r_raw, %ir
  %g0 = fmul float %g_raw, %ir
  %b0 = fmul float %b_raw, %ir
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
  %r_sc = fmul float %r0, %sc
  %g_sc = fmul float %g0, %sc
  %b_sc = fmul float %b0, %sc
  br label %clamp_neg
clamp_neg:
  %r = phi float [ %r0, %accum ], [ %r_sc, %do_scale ]
  %g = phi float [ %g0, %accum ], [ %g_sc, %do_scale ]
  %b = phi float [ %b0, %accum ], [ %b_sc, %do_scale ]
  %v0 = insertelement <4 x float> poison, float %r, i32 0
  %v1 = insertelement <4 x float> %v0, float %g, i32 1
  %v2 = insertelement <4 x float> %v1, float %b, i32 2
  %v3 = insertelement <4 x float> %v2, float 1.0, i32 3
  %wv0 = insertelement <4 x float> poison, float %weight, i32 0
  %wvec = shufflevector <4 x float> %wv0, <4 x float> poison, <4 x i32> zeroinitializer
  ; v4 forms weight * sensorRGB in Float, then adds it to double RGB sums.
  %filtered = fmul <4 x float> %wvec, %v3
  %delta = fpext <4 x float> %filtered to <4 x double>
  %next = fadd <4 x double> %acc, %delta
  ret <4 x double> %next
done:
  ret <4 x double> %acc
}

; Add one radiance sample to pixel (px, py); thread-safe when tiles do not overlap!
define dso_local void @pbrt_film_add_sample(ptr noalias captures(none) %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight) nounwind {
entry:
  %f0 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %f7 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %f9 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %w = load i32, ptr %f0, align 4
  %h = load i32, ptr %f1, align 4
  %pix = load ptr, ptr %f9, align 8
  %pix_n = icmp eq ptr %pix, null
  %lt0x = icmp slt i32 %px, 0
  %gewx = icmp sge i32 %px, %w
  %lt0y = icmp slt i32 %py, 0
  %gehy = icmp sge i32 %py, %h
  %ox = or i1 %lt0x, %gewx
  %oy = or i1 %lt0y, %gehy
  %oob0 = or i1 %ox, %oy
  %oob = or i1 %oob0, %pix_n
  br i1 %oob, label %done, label %eval
eval:
  %lut = call ptr @pbrt_film_sensor_lut(ptr %film)
  %f6 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %ir_raw = load float, ptr %f6, align 4
  %ir_pos = fcmp ogt float %ir_raw, 0.0
  %ir = select i1 %ir_pos, float %ir_raw, float 1.0
  %mc = load float, ptr %f7, align 4
  %y64 = zext nneg i32 %py to i64
  %w64 = zext nneg i32 %w to i64
  %x64 = zext nneg i32 %px to i64
  %row = mul nuw nsw i64 %y64, %w64
  %idx = add nuw nsw i64 %row, %x64
  %p0 = getelementptr inbounds <4 x double>, ptr %pix, i64 %idx
  call void @pbrt_spectral_sample(ptr %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight)
  %cur = load <4 x double>, ptr %p0, align 8
  %next = call <4 x double> @pbrt_film_accum_sample(<4 x double> %cur, ptr %lut, <4 x float> %L, %struct.SampledWavelengths %swl, float %weight, float %ir, float %mc)
  store <4 x double> %next, ptr %p0, align 8
  br label %done
done:
  ret void
}

; AtomicDouble::Add: widen each Float contribution, never the rounded sum.
define internal void @film_add_splat_channel(ptr captures(none) %addr, float %delta) nounwind alwaysinline {
entry:
  %d = fpext float %delta to double
  %old = atomicrmw fadd ptr %addr, double %d monotonic, align 8
  ret void
}

define dso_local i32 @pbrt_film_sensor_xyz_from_rgb(i32 %sid, float %wb_temp, ptr %out_mat) nounwind {
entry:
  %r = call i32 @film_compute_named_sensor_xyz_mat(i32 %sid, float %wb_temp, ptr %out_mat)
  ret i32 %r
}

; Accumulate filter.Evaluate * sensor RGB. Divide by filter.Integral once at readout.
define dso_local void @pbrt_film_add_splat_f(ptr noalias captures(none) %film, %struct.Vec2f %p, <4 x float> %L, %struct.SampledWavelengths %swl) nounwind {
entry:
  %f0 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %f4 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %f5 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %f10 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %f11 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %spl = load ptr, ptr %f10, align 8
  %no_s = icmp eq ptr %spl, null
  br i1 %no_s, label %done, label %chk_p
chk_p:
  %px = extractvalue %struct.Vec2f %p, 0
  %py = extractvalue %struct.Vec2f %p, 1
  %px_ok0 = fcmp oge float %px, -1.0e+09
  %px_ok1 = fcmp ole float %px, 1.0e+09
  %py_ok0 = fcmp oge float %py, -1.0e+09
  %py_ok1 = fcmp ole float %py, 1.0e+09
  %px_ok = and i1 %px_ok0, %px_ok1
  %py_ok = and i1 %py_ok0, %py_ok1
  %p_ok = and i1 %px_ok, %py_ok
  br i1 %p_ok, label %bounds, label %done
bounds:
  %w = load i32, ptr %f0, align 4
  %h = load i32, ptr %f1, align 4
  %x0_r = load i32, ptr %f2, align 4
  %y0_r = load i32, ptr %f3, align 4
  %x1_r = load i32, ptr %f4, align 4
  %y1_r = load i32, ptr %f5, align 4
  %x0_a = select i1 %no_s, i32 0, i32 %x0_r
  %x0_lo = icmp slt i32 %x0_a, 0
  %x0_c0 = select i1 %x0_lo, i32 0, i32 %x0_a
  %x0_hi = icmp sgt i32 %x0_c0, %w
  %cx0 = select i1 %x0_hi, i32 %w, i32 %x0_c0
  %x1_lo = icmp slt i32 %x1_r, 0
  %x1_c0 = select i1 %x1_lo, i32 0, i32 %x1_r
  %x1_hi = icmp sgt i32 %x1_c0, %w
  %cx1 = select i1 %x1_hi, i32 %w, i32 %x1_c0
  %y0_lo = icmp slt i32 %y0_r, 0
  %y0_c0 = select i1 %y0_lo, i32 0, i32 %y0_r
  %y0_hi = icmp sgt i32 %y0_c0, %h
  %cy0 = select i1 %y0_hi, i32 %h, i32 %y0_c0
  %y1_lo = icmp slt i32 %y1_r, 0
  %y1_c0 = select i1 %y1_lo, i32 0, i32 %y1_r
  %y1_hi = icmp sgt i32 %y1_c0, %h
  %cy1 = select i1 %y1_hi, i32 %h, i32 %y1_c0

  %rxp = getelementptr inbounds %struct.PbrtFilter, ptr %f11, i64 0, i32 1
  %ryp = getelementptr inbounds %struct.PbrtFilter, ptr %f11, i64 0, i32 2
  %rx_r = load float, ptr %rxp, align 4
  %ry_r = load float, ptr %ryp, align 4
  %rx_ok = fcmp oge float %rx_r, 0.0
  %ry_ok = fcmp oge float %ry_r, 0.0
  %rx = select i1 %rx_ok, float %rx_r, float 0.0
  %ry = select i1 %ry_ok, float %ry_r, float 0.0

  ; pDiscrete = p + (0.5, 0.5); splatBounds = [Floor(pDiscrete - r), Floor(pDiscrete + r) + 1)
  %pdx = fadd float %px, 0.5
  %pdy = fadd float %py, 0.5
  %fx0_r = fsub float %pdx, %rx
  %fx1_r = fadd float %pdx, %rx
  %fy0_r = fsub float %pdy, %ry
  %fy1_r = fadd float %pdy, %ry
  %fx0_f = call float @llvm.floor.f32(float %fx0_r)
  %fx1_f = call float @llvm.floor.f32(float %fx1_r)
  %fy0_f = call float @llvm.floor.f32(float %fy0_r)
  %fy1_f = call float @llvm.floor.f32(float %fy1_r)
  %fx0_c = call float @pbrt_clampf(float %fx0_f, float -1.0e+09, float 1.0e+09)
  %fx1_c = call float @pbrt_clampf(float %fx1_f, float -1.0e+09, float 1.0e+09)
  %fy0_c = call float @pbrt_clampf(float %fy0_f, float -1.0e+09, float 1.0e+09)
  %fy1_c = call float @pbrt_clampf(float %fy1_f, float -1.0e+09, float 1.0e+09)
  %bx0_i = fptosi float %fx0_c to i32
  %bx1_i0 = fptosi float %fx1_c to i32
  %bx1_i = add i32 %bx1_i0, 1
  %by0_i = fptosi float %fy0_c to i32
  %by1_i0 = fptosi float %fy1_c to i32
  %by1_i = add i32 %by1_i0, 1

  %sx0_lt = icmp slt i32 %bx0_i, %cx0
  %sx0 = select i1 %sx0_lt, i32 %cx0, i32 %bx0_i
  %sx1_gt = icmp sgt i32 %bx1_i, %cx1
  %sx1 = select i1 %sx1_gt, i32 %cx1, i32 %bx1_i
  %sy0_lt = icmp slt i32 %by0_i, %cy0
  %sy0 = select i1 %sy0_lt, i32 %cy0, i32 %by0_i
  %sy1_gt = icmp sgt i32 %by1_i, %cy1
  %sy1 = select i1 %sy1_gt, i32 %cy1, i32 %by1_i

  %ex = icmp sge i32 %sx0, %sx1
  %ey = icmp sge i32 %sy0, %sy1
  %empty = or i1 %ex, %ey
  br i1 %empty, label %done, label %eval
eval:
  %rgb = call %struct.Vec3f @pbrt_film_spectrum_to_sensor_rgb(ptr %film, <4 x float> %L, %struct.SampledWavelengths %swl)
  %r_raw = extractvalue %struct.Vec3f %rgb, 0
  %g_raw = extractvalue %struct.Vec3f %rgb, 1
  %b_raw = extractvalue %struct.Vec3f %rgb, 2
  %f6 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 6
  %ir_raw = load float, ptr %f6, align 4
  %ir_pos = fcmp ogt float %ir_raw, 0.0
  %ir = select i1 %ir_pos, float %ir_raw, float 1.0
  %r0 = fmul float %r_raw, %ir
  %g0 = fmul float %g_raw, %ir
  %b0 = fmul float %b_raw, %ir
  %sr = fsub float %r0, %r0
  %sg = fsub float %g0, %g0
  %sb = fsub float %b0, %b0
  %ok0 = fcmp oeq float %sr, 0.0
  %ok1 = fcmp oeq float %sg, 0.0
  %ok2 = fcmp oeq float %sb, 0.0
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok2
  br i1 %ok, label %chk_mc, label %done
chk_mc:
  %f7 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 7
  %mc = load float, ptr %f7, align 4
  %gb_max = call float @llvm.maxnum.f32(float %g0, float %b0)
  %m = call float @llvm.maxnum.f32(float %r0, float %gb_max)
  %gt_mc = fcmp ogt float %m, %mc
  %m_pos = fcmp ogt float %m, 0.0
  %need_sc = and i1 %gt_mc, %m_pos
  br i1 %need_sc, label %do_scale, label %prep_loop
do_scale:
  %sc = fdiv float %mc, %m
  %r_sc = fmul float %r0, %sc
  %g_sc = fmul float %g0, %sc
  %b_sc = fmul float %b0, %sc
  br label %prep_loop
prep_loop:
  %r_c = phi float [ %r0, %chk_mc ], [ %r_sc, %do_scale ]
  %g_c = phi float [ %g0, %chk_mc ], [ %g_sc, %do_scale ]
  %b_c = phi float [ %b0, %chk_mc ], [ %b_sc, %do_scale ]
  %w64 = zext nneg i32 %w to i64
  br label %y_loop
y_loop:
  %iy = phi i32 [ %sy0, %prep_loop ], [ %iy1, %y_next ]
  %ydone = icmp sge i32 %iy, %sy1
  br i1 %ydone, label %done, label %y_body
y_body:
  %iyf = sitofp i32 %iy to float
  %iyc = fadd float %iyf, 0.5
  %dy = fsub float %py, %iyc
  %y64 = zext nneg i32 %iy to i64
  %row = mul nuw nsw i64 %y64, %w64
  br label %x_loop
x_loop:
  %ix = phi i32 [ %sx0, %y_body ], [ %ix1, %x_next ]
  %xdone = icmp sge i32 %ix, %sx1
  br i1 %xdone, label %y_next, label %x_body
x_body:
  %ixf = sitofp i32 %ix to float
  %ixc = fadd float %ixf, 0.5
  %dx = fsub float %px, %ixc
  %fp0 = insertvalue %struct.Vec2f poison, float %dx, 0
  %fp = insertvalue %struct.Vec2f %fp0, float %dy, 1
  %wt = call float @pbrt_filter_eval(ptr %f11, %struct.Vec2f %fp)
  %wt_nz = fcmp one float %wt, 0.0
  br i1 %wt_nz, label %add_px, label %x_next
add_px:
  %dr = fmul float %wt, %r_c
  %dg = fmul float %wt, %g_c
  %db = fmul float %wt, %b_c
  %x64 = zext nneg i32 %ix to i64
  %idx = add nuw nsw i64 %row, %x64
  call void @pbrt_spectral_splat(ptr %film, i64 %idx, <4 x float> %L, %struct.SampledWavelengths %swl, float %wt)
  %off = mul nuw nsw i64 %idx, 3
  %p0 = getelementptr inbounds double, ptr %spl, i64 %off
  %p1 = getelementptr inbounds double, ptr %p0, i64 1
  %p2 = getelementptr inbounds double, ptr %p0, i64 2
  %r_nz = fcmp one float %dr, 0.0
  br i1 %r_nz, label %add_r, label %chk_g
add_r:
  call void @film_add_splat_channel(ptr %p0, float %dr)
  br label %chk_g
chk_g:
  %g_nz = fcmp one float %dg, 0.0
  br i1 %g_nz, label %add_g, label %chk_b
add_g:
  call void @film_add_splat_channel(ptr %p1, float %dg)
  br label %chk_b
chk_b:
  %b_nz = fcmp one float %db, 0.0
  br i1 %b_nz, label %add_b, label %x_next
add_b:
  call void @film_add_splat_channel(ptr %p2, float %db)
  br label %x_next
x_next:
  %ix1 = add nsw i32 %ix, 1
  br label %x_loop
y_next:
  %iy1 = add nsw i32 %iy, 1
  br label %y_loop
done:
  ret void
}

define dso_local void @pbrt_film_add_splat(ptr noalias captures(none) %film, i32 %px, i32 %py, <4 x float> %L, %struct.SampledWavelengths %swl) nounwind {
entry:
  %pxf = sitofp i32 %px to float
  %pyf = sitofp i32 %py to float
  %cx = fadd float %pxf, 0.5
  %cy = fadd float %pyf, 0.5
  %p0 = insertvalue %struct.Vec2f undef, float %cx, 0
  %p = insertvalue %struct.Vec2f %p0, float %cy, 1
  call void @pbrt_film_add_splat_f(ptr %film, %struct.Vec2f %p, <4 x float> %L, %struct.SampledWavelengths %swl)
  ret void
}

; Direct contiguous row conversion kernel for pbrt_film_to_image (serial or lml_parallel_for)
define internal void @film_to_img_rows(ptr noalias captures(none) %pix, ptr captures(none) %spl, ptr noalias captures(none) %out_pix, ptr captures(none) %wb_mat, i64 %fw64, i64 %cw64, i32 %x0, i32 %y0, i32 %x1, float %integral, float %splat_scale, i64 %oy_lo, i64 %oy_hi) nounwind {
entry:
  %empty = icmp sge i64 %oy_lo, %oy_hi
  br i1 %empty, label %done, label %prep

prep:
  %y0_64 = zext nneg i32 %y0 to i64
  %x0_64 = zext nneg i32 %x0 to i64
  %has_spl = icmp ne ptr %spl, null
  %scale = fpext float %splat_scale to double
  %denom = fpext float %integral to double
  br label %row_loop

row_loop:
  %oy = phi i64 [ %oy_lo, %prep ], [ %oy_n, %row_next ]
  %ydone = icmp sge i64 %oy, %oy_hi
  br i1 %ydone, label %done, label %row_init

row_init:
  %y64 = add nuw nsw i64 %y0_64, %oy
  %in_row = mul nuw nsw i64 %y64, %fw64
  %out_row_px = mul nuw nsw i64 %oy, %cw64
  %out_row_f = mul nuw nsw i64 %out_row_px, 3
  br label %col_loop

col_loop:
  %ox = phi i64 [ 0, %row_init ], [ %ox_n, %store_px ]
  %xdone = icmp sge i64 %ox, %cw64
  br i1 %xdone, label %row_next, label %col_load

col_load:
  %x64 = add nuw nsw i64 %x0_64, %ox
  %idx = add nuw nsw i64 %in_row, %x64
  ; Match RGBFilm::GetPixelRGB: camera sums and weight are narrowed before
  ; normalization. Keep each splat in double through the addition to Float RGB.
  %p0 = getelementptr inbounds <4 x double>, ptr %pix, i64 %idx
  %sums = load <4 x double>, ptr %p0, align 8
  %v4 = fptrunc <4 x double> %sums to <4 x float>
  %sr = extractelement <4 x float> %v4, i32 0
  %sg = extractelement <4 x float> %v4, i32 1
  %sb = extractelement <4 x float> %v4, i32 2
  %sw = extractelement <4 x float> %v4, i32 3
  %nz = fcmp one float %sw, 0.0
  %weight = select i1 %nz, float %sw, float 1.0
  %r1 = fdiv float %sr, %weight
  %g1 = fdiv float %sg, %weight
  %b1 = fdiv float %sb, %weight
  br i1 %has_spl, label %add_spl, label %store_px

add_spl:
  %soff = mul nuw nsw i64 %idx, 3
  %sp0 = getelementptr inbounds double, ptr %spl, i64 %soff
  %sp1 = getelementptr inbounds double, ptr %sp0, i64 1
  %sp2 = getelementptr inbounds double, ptr %sp0, i64 2
  %vr = load double, ptr %sp0, align 8
  %r_scaled = fmul double %scale, %vr
  %r_norm = fdiv double %r_scaled, %denom
  %r_cam = fpext float %r1 to double
  %r_sum = fadd double %r_cam, %r_norm
  %r2 = fptrunc double %r_sum to float
  %vg = load double, ptr %sp1, align 8
  %g_scaled = fmul double %scale, %vg
  %g_norm = fdiv double %g_scaled, %denom
  %g_cam = fpext float %g1 to double
  %g_sum = fadd double %g_cam, %g_norm
  %g2 = fptrunc double %g_sum to float
  %vb = load double, ptr %sp2, align 8
  %b_scaled = fmul double %scale, %vb
  %b_norm = fdiv double %b_scaled, %denom
  %b_cam = fpext float %b1 to double
  %b_sum = fadd double %b_cam, %b_norm
  %b2 = fptrunc double %b_sum to float
  br label %store_px

store_px:
  %rf0 = phi float [ %r1, %col_load ], [ %r2, %add_spl ]
  %gf0 = phi float [ %g1, %col_load ], [ %g2, %add_spl ]
  %bf0 = phi float [ %b1, %col_load ], [ %b2, %add_spl ]
  %v_in = call %struct.Vec3f @pbrt_vec3_make(float %rf0, float %gf0, float %bf0)
  %v_wb = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %wb_mat, %struct.Vec3f %v_in)
  %rf = extractvalue %struct.Vec3f %v_wb, 0
  %gf = extractvalue %struct.Vec3f %v_wb, 1
  %bf = extractvalue %struct.Vec3f %v_wb, 2
  %ox3 = mul nuw nsw i64 %ox, 3
  %doff = add nuw nsw i64 %out_row_f, %ox3
  %dp0 = getelementptr inbounds float, ptr %out_pix, i64 %doff
  %dp1 = getelementptr inbounds float, ptr %dp0, i64 1
  %dp2 = getelementptr inbounds float, ptr %dp0, i64 2
  store float %rf, ptr %dp0, align 4
  store float %gf, ptr %dp1, align 4
  store float %bf, ptr %dp2, align 4
  %ox_n = add nuw nsw i64 %ox, 1
  br label %col_loop

row_next:
  %oy_n = add nuw nsw i64 %oy, 1
  br label %row_loop

done:
  ret void
}

define internal void @film_to_img_worker(i64 %oy0, i64 %oy1, i32 %tid, ptr captures(none) %ctx) nounwind {
entry:
  %c0 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 0
  %c1 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 1
  %c2 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 2
  %c3 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 3
  %c4 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 4
  %c5 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 5
  %c6 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 6
  %c7 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 7
  %c8 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 8
  %c9 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 9
  %c10 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 10
  %pix = load ptr, ptr %c0, align 8
  %spl = load ptr, ptr %c1, align 8
  %out_pix = load ptr, ptr %c2, align 8
  %wb_mat = load ptr, ptr %c3, align 8
  %fw64 = load i64, ptr %c4, align 8
  %cw64 = load i64, ptr %c5, align 8
  %x0 = load i32, ptr %c6, align 4
  %y0 = load i32, ptr %c7, align 4
  %x1 = load i32, ptr %c8, align 4
  %integral = load float, ptr %c9, align 4
  %splat_scale = load float, ptr %c10, align 4
  call void @film_to_img_rows(ptr %pix, ptr %spl, ptr %out_pix, ptr %wb_mat, i64 %fw64, i64 %cw64, i32 %x0, i32 %y0, i32 %x1, float %integral, float %splat_scale, i64 %oy0, i64 %oy1)
  ret void
}

; Convert Film into 3-channel Float linear PbrtImage (cropped to pixelBounds [x0,x1)x[y0,y1))
define dso_local i32 @pbrt_film_to_image(ptr noalias captures(none) %film, float %splat_scale, ptr noalias captures(none) %out_img) nounwind {
entry:
  %wb_mat = alloca %struct.SquareMatrix3, align 4
  %ctx = alloca %struct.FilmToImgCtx, align 8
  %f0 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 2
  %f3 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 3
  %f4 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 4
  %f5 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 5
  %f8 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 8
  %f9 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 9
  %f10 = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 10
  %full_w = load i32, ptr %f0, align 4
  %full_h = load i32, ptr %f1, align 4
  %x0_r = load i32, ptr %f2, align 4
  %y0_r = load i32, ptr %f3, align 4
  %x1_r = load i32, ptr %f4, align 4
  %y1_r = load i32, ptr %f5, align 4
  %f8_v = load i32, ptr %f8, align 4
  %sid_sh = lshr i32 %f8_v, 4
  %sid = and i32 %sid_sh, 31

  %pix = load ptr, ptr %f9, align 8
  %raw_splats = load ptr, ptr %f10, align 8

  ; D3-C4: Validate full_w, full_h, pix != null, and clamp [x0,x1)x[y0,y1) inside [0,full_w]x[0,full_h]
  %fw_b = icmp sle i32 %full_w, 0
  %fh_b = icmp sle i32 %full_h, 0
  %pix_n = icmp eq ptr %pix, null
  %b01 = or i1 %fw_b, %fh_b
  %bad_f = or i1 %b01, %pix_n
  br i1 %bad_f, label %fail, label %clamp_bounds

clamp_bounds:
  %x0_l = icmp slt i32 %x0_r, 0
  %x0_a = select i1 %x0_l, i32 0, i32 %x0_r
  %x0_g = icmp sgt i32 %x0_a, %full_w
  %x0 = select i1 %x0_g, i32 %full_w, i32 %x0_a
  %x1_l = icmp slt i32 %x1_r, 0
  %x1_a = select i1 %x1_l, i32 0, i32 %x1_r
  %x1_g = icmp sgt i32 %x1_a, %full_w
  %x1 = select i1 %x1_g, i32 %full_w, i32 %x1_a
  %y0_l = icmp slt i32 %y0_r, 0
  %y0_a = select i1 %y0_l, i32 0, i32 %y0_r
  %y0_g = icmp sgt i32 %y0_a, %full_h
  %y0 = select i1 %y0_g, i32 %full_h, i32 %y0_a
  %y1_l = icmp slt i32 %y1_r, 0
  %y1_a = select i1 %y1_l, i32 0, i32 %y1_r
  %y1_g = icmp sgt i32 %y1_a, %full_h
  %y1 = select i1 %y1_g, i32 %full_h, i32 %y1_a

  %cw = sub i32 %x1, %x0
  %ch = sub i32 %y1, %y0
  %cw_b = icmp sle i32 %cw, 0
  %ch_b = icmp sle i32 %ch, 0
  %c_bad = or i1 %cw_b, %ch_b
  br i1 %c_bad, label %fail, label %init_img

init_img:
  %ok = call i32 @lml_img_init(ptr %out_img, i32 %cw, i32 %ch, i32 3, i32 2, i32 0)
  %okb = icmp ne i32 %ok, 0
  br i1 %okb, label %chk_outpix, label %fail

chk_outpix:
  %op_f = getelementptr inbounds %struct.PbrtImage, ptr %out_img, i64 0, i32 6
  %out_pix = load ptr, ptr %op_f, align 8
  %op_null = icmp eq ptr %out_pix, null
  br i1 %op_null, label %fail, label %prep_wb

prep_wb:
  %wb_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 0
  %cs_p = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 12, i32 1
  %wb_t = load float, ptr %wb_p, align 4
  %output_cs = load ptr, ptr %cs_p, align 8
  call void @film_compute_out_rgb_from_sensor(i32 %sid, float %wb_t, ptr %output_cs, ptr %wb_mat)
  %have_splats = icmp ne ptr %raw_splats, null
  br i1 %have_splats, label %filter_norm, label %dispatch
filter_norm:
  %filter = getelementptr inbounds %struct.PbrtFilm, ptr %film, i64 0, i32 11
  %fint = call float @pbrt_filter_integral(ptr %filter)
  %valid = fcmp ogt float %fint, 0.0
  %filtered = select i1 %valid, ptr %raw_splats, ptr null
  br label %dispatch

dispatch:
  %integral = phi float [ 1.0, %prep_wb ], [ %fint, %filter_norm ]
  %spl = phi ptr [ null, %prep_wb ], [ %filtered, %filter_norm ]
  %fw64 = zext nneg i32 %full_w to i64
  %cw64 = zext nneg i32 %cw to i64
  %ch64 = zext nneg i32 %ch to i64
  %npix = mul nuw nsw i64 %cw64, %ch64
  %big = icmp sge i64 %npix, 16384
  %ch_gt1 = icmp sgt i32 %ch, 1
  %nt = call i32 @lml_parallel_num_threads()
  %has_mt = icmp sgt i32 %nt, 1
  %par0 = and i1 %big, %ch_gt1
  %do_par = and i1 %par0, %has_mt
  br i1 %do_par, label %run_par, label %run_ser

run_par:
  %cp0 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 0
  %cp1 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 1
  %cp2 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 2
  %cp3 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 3
  %cp4 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 4
  %cp5 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 5
  %cp6 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 6
  %cp7 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 7
  %cp8 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 8
  %cp9 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 9
  %cp10 = getelementptr inbounds %struct.FilmToImgCtx, ptr %ctx, i64 0, i32 10
  store ptr %pix, ptr %cp0, align 8
  store ptr %spl, ptr %cp1, align 8
  store ptr %out_pix, ptr %cp2, align 8
  store ptr %wb_mat, ptr %cp3, align 8
  store i64 %fw64, ptr %cp4, align 8
  store i64 %cw64, ptr %cp5, align 8
  store i32 %x0, ptr %cp6, align 4
  store i32 %y0, ptr %cp7, align 4
  store i32 %x1, ptr %cp8, align 4
  store float %integral, ptr %cp9, align 4
  store float %splat_scale, ptr %cp10, align 4
  %chunk0 = udiv i64 4096, %cw64
  %chunk_z = icmp eq i64 %chunk0, 0
  %chunk = select i1 %chunk_z, i64 1, i64 %chunk0
  call void @lml_parallel_for(i64 0, i64 %ch64, i64 %chunk, ptr @film_to_img_worker, ptr %ctx)
  ret i32 1

run_ser:
  call void @film_to_img_rows(ptr %pix, ptr %spl, ptr %out_pix, ptr %wb_mat, i64 %fw64, i64 %cw64, i32 %x0, i32 %y0, i32 %x1, float %integral, float %splat_scale, i64 0, i64 %ch64)
  ret i32 1

fail:
  ret i32 0
}

; ============================================================================
; Camera (Perspective, Orthographic, Spherical) matching pbrt-v4
; ============================================================================

define dso_local void @pbrt_camera_init(ptr %cam, i32 %kind, ptr %render_from_cam, float %fov_deg, i32 %res_x, i32 %res_y, float %lens_r, float %focal_d, float %shutter0, float %shutter1, i32 %med_id, i32 %has_sw, float %sw0, float %sw1, float %sw2, float %sw3) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 14

  store i32 %kind, ptr %f0, align 4
  %origin = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 15
  store %struct.Vec3f zeroinitializer, ptr %origin, align 4
  %xf = load %struct.Transform, ptr %render_from_cam, align 16
  store %struct.Transform %xf, ptr %f1, align 16
  store float %fov_deg, ptr %f2, align 4
  %hr = fmul float %fov_deg, 0x3F81DF46A0000000 ; pi/360
  %th = call float @lml_tanf(float %hr)
  store float %th, ptr %f3, align 4

  %custom = icmp ne i32 %has_sw, 0
  br i1 %custom, label %set_sw, label %comp_sw
comp_sw:
  %rx_p = icmp sgt i32 %res_x, 0
  %ry_p = icmp sgt i32 %res_y, 0
  %rxc = select i1 %rx_p, i32 %res_x, i32 1
  %ryc = select i1 %ry_p, i32 %res_y, i32 1
  %rx_f = sitofp i32 %rxc to float
  %ry_f = sitofp i32 %ryc to float
  %asp = fdiv float %rx_f, %ry_f
  %gt1 = fcmp ogt float %asp, 1.0
  %n_asp = fneg float %asp
  %inv_a = fdiv float 1.0, %asp
  %n_ia = fneg float %inv_a
  %ax0 = select i1 %gt1, float %n_asp, float -1.0
  %ax1 = select i1 %gt1, float %asp, float 1.0
  %ay0 = select i1 %gt1, float -1.0, float %n_ia
  %ay1 = select i1 %gt1, float 1.0, float %inv_a
  br label %set_sw
set_sw:
  %sx0 = phi float [ %sw0, %entry ], [ %ax0, %comp_sw ]
  %sx1 = phi float [ %sw1, %entry ], [ %ax1, %comp_sw ]
  %sy0 = phi float [ %sw2, %entry ], [ %ay0, %comp_sw ]
  %sy1 = phi float [ %sw3, %entry ], [ %ay1, %comp_sw ]
  store float %sx0, ptr %f4, align 4
  store float %sx1, ptr %f5, align 4
  store float %sy0, ptr %f6, align 4
  store float %sy1, ptr %f7, align 4
  store float %lens_r, ptr %f8, align 4
  store float %focal_d, ptr %f9, align 4
  store float %shutter0, ptr %f10, align 4
  store float %shutter1, ptr %f11, align 4
  store i32 %res_x, ptr %f12, align 4
  store i32 %res_y, ptr %f13, align 4
  store i32 %med_id, ptr %f14, align 4
  ret void
}


; Normalized camera-space pinhole direction shared with PerspectiveCamera's
; upper-left filter corner in We and PDF_We (before any lens perturbation).
define dso_local %struct.Vec3f @pbrt_perspective_direction(float %th, float %sx0, float %sx1, float %sy0, float %sy1, float %rxf, float %ryf, float %px, float %py) nounwind memory(none) {
entry:
  %d = call %struct.Vec3f @perspective_raster_direction(float %th, float %sx0, float %sx1, float %sy0, float %sy1, float %rxf, float %ryf, float %px, float %py, i32 0)
  ret %struct.Vec3f %d
}

; axis: 0 = primary, 1 = dxCamera, 2 = dyCamera. Only the nonzero
; coordinate of each camera-space offset needs to be evaluated.
define internal %struct.Vec3f @perspective_raster_direction(float %th, float %sx0, float %sx1, float %sy0, float %sy1, float %rxf, float %ryf, float %px, float %py, i32 %axis) nounwind memory(none) {
entry:
  ; cameraFromRaster = Inverse(Perspective(fov, .01f, 1000.f)) * screenFromRaster.
  ; In the inverse of the sparse projective matrix the first three nonzero
  ; entries have a common determinant scale, not exactly one in FP32.
  %far_near = fsub float 1000.0, 0x3F847AE140000000
  %fn = fmul float 1000.0, 0x3F847AE140000000
  %det = fdiv float %fn, %far_near
  %invdet = fdiv float 1.0, %det
  %diag = fmul float %invdet, %det
  %persp_z = fdiv float 1000.0, %far_near
  %w = fmul float %invdet, %persp_z
  %invt = fdiv float 1.0, %th
  %t = fdiv float 1.0, %invt
  %scale = fmul float %diag, %t
  %rxs = fdiv float 1.0, %rxf
  %rys = fdiv float -1.0, %ryf
  %dx_s = fsub float %sx1, %sx0
  %dy_s = fsub float %sy1, %sy0
  %invx = fdiv float 1.0, %dx_s
  %invy = fdiv float 1.0, %dy_s
  %dx = fdiv float 1.0, %invx
  %dy = fdiv float 1.0, %invy
  %sx = fmul float %dx, %rxs
  %sy = fmul float %dy, %rys
  %mx = fmul float %scale, %sx
  %my = fmul float %scale, %sy
  %tx = fmul float %scale, %sx0
  %ty = fmul float %scale, %sy1
  %xp = fmul float %mx, %px
  %yp = fmul float %my, %py
  %cx = fadd float %xp, %tx
  %cy = fadd float %yp, %ty
  %x0 = fdiv float %cx, %w
  %y0 = fdiv float %cy, %w
  %zz = fdiv float %diag, %w
  switch i32 %axis, label %normalize [
    i32 1, label %offset_x
    i32 2, label %offset_y
  ]
offset_x:
  ; v4 forms dxCamera = cameraFromRaster(1,0) - cameraFromRaster(0,0).
  ; Both points go through the homogeneous divide before subtraction.
  %cx1 = fadd float %mx, %tx
  %x1 = fdiv float %cx1, %w
  %xorigin = fdiv float %tx, %w
  %xstep = fsub float %x1, %xorigin
  %xshift = fadd float %x0, %xstep
  br label %normalize
offset_y:
  %cy1 = fadd float %my, %ty
  %y1 = fdiv float %cy1, %w
  %yorigin = fdiv float %ty, %w
  %ystep = fsub float %y1, %yorigin
  %yshift = fadd float %y0, %ystep
  br label %normalize
normalize:
  %xx = phi float [ %x0, %entry ], [ %xshift, %offset_x ], [ %x0, %offset_y ]
  %yy = phi float [ %y0, %entry ], [ %y0, %offset_x ], [ %yshift, %offset_y ]
  %yy2 = fmul float %yy, %yy
  %xy2 = call float @llvm.fma.f32(float %xx, float %xx, float %yy2)
  %l2 = call float @llvm.fma.f32(float %zz, float %zz, float %xy2)
  %len0 = call float @llvm.sqrt.f32(float %l2)
  %finite = fcmp olt float %len0, 0x7FF0000000000000
  %len = select i1 %finite, float %len0, float 1.0
  %vx = fdiv float %xx, %len
  %vy = fdiv float %yy, %len
  %vz = fdiv float %zz, %len
  %dir = call %struct.Vec3f @pbrt_vec3_make(float %vx, float %vy, float %vz)
  %d0 = select i1 %finite, %struct.Vec3f %dir, %struct.Vec3f zeroinitializer
  ret %struct.Vec3f %d0
}

define dso_local %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time) nounwind memory(read) {
entry:
  %r = call %struct.Ray @camera_ray_at_offset(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, i32 0)
  ret %struct.Ray %r
}

define dso_local %struct.Ray @pbrt_camera_generate_ray_weighted(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, ptr %out_weight) nounwind {
entry:
  %r = call %struct.Ray @camera_ray_at_offset_w(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, i32 0, ptr %out_weight)
  ret %struct.Ray %r
}

; The CPU ray transform rounds the Y product first. A change in the low
; bits can select a different layered BSDF seed or glass roulette branch.
define internal float @camera_direction_component(<4 x float> %row, %struct.Vec3f %d) nounwind alwaysinline memory(none) {
entry:
  %a = extractelement <4 x float> %row, i32 0
  %b = extractelement <4 x float> %row, i32 1
  %c = extractelement <4 x float> %row, i32 2
  %x = extractvalue %struct.Vec3f %d, 0
  %y = extractvalue %struct.Vec3f %d, 1
  %z = extractvalue %struct.Vec3f %d, 2
  %by = fmul float %b, %y
  %xy = call float @llvm.fma.f32(float %a, float %x, float %by)
  %r = call float @llvm.fma.f32(float %c, float %z, float %xy)
  ret float %r
}

define internal %struct.Ray @camera_ray_at_offset(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, i32 %axis) nounwind memory(read) {
entry:
  %r = call %struct.Ray @camera_ray_at_offset_w(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, i32 %axis, ptr null)
  ret %struct.Ray %r
}

define internal %struct.Ray @camera_ray_at_offset_w(ptr %cam, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %u_time, i32 %axis, ptr %out_weight) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 9
  %f10 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 10
  %f11 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 11
  %f12 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %f14 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 14

  %kind = load i32, ptr %f0, align 4
  %th = load float, ptr %f3, align 4
  %sx0 = load float, ptr %f4, align 4
  %sx1 = load float, ptr %f5, align 4
  %sy0 = load float, ptr %f6, align 4
  %sy1 = load float, ptr %f7, align 4
  %lens_r = load float, ptr %f8, align 4
  %focal_d = load float, ptr %f9, align 4
  %sh0 = load float, ptr %f10, align 4
  %sh1 = load float, ptr %f11, align 4
  %rx = load i32, ptr %f12, align 4
  %ry = load i32, ptr %f13, align 4
  %med_id = load i32, ptr %f14, align 4

  %px = extractvalue %struct.Vec2f %p_film, 0
  %py = extractvalue %struct.Vec2f %p_film, 1
  %rx_p = icmp sgt i32 %rx, 0
  %ry_p = icmp sgt i32 %ry, 0
  %rxc = select i1 %rx_p, i32 %rx, i32 1
  %ryc = select i1 %ry_p, i32 %ry, i32 1
  %rxf = sitofp i32 %rxc to float
  %ryf = sitofp i32 %ryc to float
  %nx = fdiv float %px, %rxf
  %ny = fdiv float %py, %ryf
  %time = call float @lml_lerpf(float %u_time, float %sh0, float %sh1)

  %is_real = icmp sge i32 %kind, 3
  br i1 %is_real, label %k_real, label %k_std
k_real:
  %lid = sub i32 %kind, 3
  %r_real = call %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr %cam, i32 %lid, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id, ptr %out_weight)
  ret %struct.Ray %r_real
k_std:
  %has_ow_std = icmp ne ptr %out_weight, null
  br i1 %has_ow_std, label %store_ow_std, label %k_std_sw
store_ow_std:
  store float 1.0, ptr %out_weight, align 4
  br label %k_std_sw
k_std_sw:
  switch i32 %kind, label %k_persp [
    i32 0, label %k_persp
    i32 1, label %k_ortho
    i32 2, label %k_sph
  ]

k_persp:
  %d0 = call %struct.Vec3f @perspective_raster_direction(float %th, float %sx0, float %sx1, float %sy0, float %sy1, float %rxf, float %ryf, float %px, float %py, i32 %axis)
  %o0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  br label %chk_dof

k_ortho:
  %odx = fsub float %sx1, %sx0
  %ody = fsub float %sy1, %sy0
  %osx = call float @llvm.fmuladd.f32(float %nx, float %odx, float %sx0)
  %nody = fneg float %ody
  %osy = call float @llvm.fmuladd.f32(float %ny, float %nody, float %sy1)
  %oo = call %struct.Vec3f @pbrt_vec3_make(float %osx, float %osy, float 0.0)
  %od = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  br label %chk_dof

k_sph:
  ; SphericalCamera matching pbrt-v4: default EqualArea (fov >= 0), EquiRectangular (fov < 0),
  ; both followed by swap(dir.y, dir.z).
  %f2_sph = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 2
  %fov_sph = load float, ptr %f2_sph, align 4
  %is_eqrect = fcmp olt float %fov_sph, 0.0
  br i1 %is_eqrect, label %k_sph_eqrect, label %k_sph_eqarea

k_sph_eqrect:
  %theta = fmul float 0x400921FB60000000, %ny
  %phi = fmul float 0x401921FB60000000, %nx
  %st = call float @lml_sinf(float %theta)
  %ct = call float @lml_cosf(float %theta)
  %sp = call float @lml_sinf(float %phi)
  %cp = call float @lml_cosf(float %phi)
  %sdx_r = fmul float %st, %cp
  %sdz_r = fmul float %st, %sp
  %sd_r = call %struct.Vec3f @pbrt_vec3_make(float %sdx_r, float %ct, float %sdz_r)
  br label %k_sph_join

k_sph_eqarea:
  ; WrapEqualAreaSquare(nx, ny)
  %u_lt0 = fcmp olt float %nx, 0.0
  %nu_a = fneg float %nx
  %ov_a = fsub float 1.0, %ny
  %u1 = select i1 %u_lt0, float %nu_a, float %nx
  %v1 = select i1 %u_lt0, float %ov_a, float %ny
  %u_gt1 = fcmp ogt float %u1, 1.0
  %nu_b = fsub float 2.0, %u1
  %ov_b = fsub float 1.0, %v1
  %u2 = select i1 %u_gt1, float %nu_b, float %u1
  %v2 = select i1 %u_gt1, float %ov_b, float %v1
  %v_lt0 = fcmp olt float %v2, 0.0
  %nv_c = fneg float %v2
  %ou_c = fsub float 1.0, %u2
  %u3 = select i1 %v_lt0, float %ou_c, float %u2
  %v3 = select i1 %v_lt0, float %nv_c, float %v2
  %v_gt1 = fcmp ogt float %v3, 1.0
  %nv_d = fsub float 2.0, %v3
  %ou_d = fsub float 1.0, %u3
  %uf = select i1 %v_gt1, float %ou_d, float %u3
  %vf = select i1 %v_gt1, float %nv_d, float %v3
  %uv_ea0 = insertvalue %struct.Vec2f undef, float %uf, 0
  %uv_ea = insertvalue %struct.Vec2f %uv_ea0, float %vf, 1
  %ea_d = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %uv_ea)
  %eax = extractvalue %struct.Vec3f %ea_d, 0
  %eay = extractvalue %struct.Vec3f %ea_d, 1
  %eaz = extractvalue %struct.Vec3f %ea_d, 2
  %sd_a = call %struct.Vec3f @pbrt_vec3_make(float %eax, float %eaz, float %eay)
  br label %k_sph_join

k_sph_join:
  %sd = phi %struct.Vec3f [ %sd_r, %k_sph_eqrect ], [ %sd_a, %k_sph_eqarea ]
  %so = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  br label %to_world

chk_dof:
  %ro_c = phi %struct.Vec3f [ %o0, %k_persp ], [ %oo, %k_ortho ]
  %rd_c = phi %struct.Vec3f [ %d0, %k_persp ], [ %od, %k_ortho ]
  %has_dof = fcmp ogt float %lens_r, 0.0
  br i1 %has_dof, label %do_dof, label %to_world

do_dof:
  %dsk = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u_lens)
  %lx0 = extractvalue %struct.Vec2f %dsk, 0
  %ly0 = extractvalue %struct.Vec2f %dsk, 1
  %lx = fmul float %lx0, %lens_r
  %ly = fmul float %ly0, %lens_r
  %rdz = extractvalue %struct.Vec3f %rd_c, 2
  %ft = fdiv float %focal_d, %rdz
  %step = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd_c, float %ft)
  %p_foc = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro_c, %struct.Vec3f %step)
  %ro_d = call %struct.Vec3f @pbrt_vec3_make(float %lx, float %ly, float 0.0)
  %diff = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p_foc, %struct.Vec3f %ro_d)
  %rd_d = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %diff)
  br label %to_world

to_world:
  %oc = phi %struct.Vec3f [ %ro_c, %chk_dof ], [ %ro_d, %do_dof ], [ %so, %k_sph_join ]
  %dc = phi %struct.Vec3f [ %rd_c, %chk_dof ], [ %rd_d, %do_dof ], [ %sd, %k_sph_join ]
  %m_p = getelementptr %struct.Transform, ptr %f1, i64 0, i32 0
  %ow = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m_p, %struct.Vec3f %oc)
  %m = load %struct.SquareMatrix4, ptr %m_p, align 16
  %row0 = extractvalue %struct.SquareMatrix4 %m, 0, 0
  %row1 = extractvalue %struct.SquareMatrix4 %m, 0, 1
  %row2 = extractvalue %struct.SquareMatrix4 %m, 0, 2
  %wx = call float @camera_direction_component(<4 x float> %row0, %struct.Vec3f %dc)
  %wy = call float @camera_direction_component(<4 x float> %row1, %struct.Vec3f %dc)
  %wz = call float @camera_direction_component(<4 x float> %row2, %struct.Vec3f %dc)
  %dw0 = call %struct.Vec3f @pbrt_vec3_make(float %wx, float %wy, float %wz)
  ; GenerateRay already normalized the perspective direction in camera
  ; space. Re-normalizing after a rigid transform can change even an
  ; identity ray's low bits (and the RNG keyed by a subsequent shadow ray).
  ; Keep LL's unit-ray invariant for scales and the other camera models.
  %persp = icmp eq i32 %kind, 0
  %wd2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dw0)
  %err = fsub float %wd2, 1.0
  %ae = call float @llvm.fabs.f32(float %err)
  %unit = fcmp ole float %ae, 0x3EB0000000000000 ; 8 * FLT_EPSILON
  %keep = and i1 %persp, %unit
  br i1 %keep, label %emit, label %renormalize
renormalize:
  %normalized = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dw0)
  br label %emit
emit:
  %dw = phi %struct.Vec3f [ %dw0, %to_world ], [ %normalized, %renormalize ]
  %r0 = insertvalue %struct.Ray poison, %struct.Vec3f %ow, 0
  %r1 = insertvalue %struct.Ray %r0, %struct.Vec3f %dw, 1
  %r2 = insertvalue %struct.Ray %r1, float %time, 2
  %r3 = insertvalue %struct.Ray %r2, i32 %med_id, 3
  ret %struct.Ray %r3
}

; ============================================================================
; Samplers (ZSobol, Independent, Halton, Sobol, PaddedSobol, PMJ02BN, Stratified)
; ============================================================================

; Precompute ZSobol Morton metadata once per pixel sample into PbrtSampler.f9 (unused by ZSobol):
;   f9.0 = active_digits | (total_digits << 8) | (pow2 << 16)
;   f9.1 = lz_pattern = (rem_z > 0) ? ((0x5555555555555555 & (-1 >> (64 - 2*rem_z))) << (pow2 + 2*active)) : 0
define internal void @zsobol_cache_morton_meta(ptr %samp, i64 %morton, i32 %f3_val) nounwind alwaysinline {
entry:
  %log2_spp = and i32 %f3_val, 63
  %res_raw = lshr i32 %f3_val, 8
  %res_d0 = and i32 %res_raw, 255
  %res_gt = icmp ugt i32 %res_d0, 16
  %res_digits = select i1 %res_gt, i32 16, i32 %res_d0
  %pow2 = and i32 %log2_spp, 1
  %l2p1 = add i32 %log2_spp, 1
  %l4 = lshr i32 %l2p1, 1
  %n_digits = add i32 %res_digits, %l4
  %total = sub i32 %n_digits, %pow2
  %lz64 = call i64 @llvm.ctlz.i64(i64 %morton, i1 false)
  %lz32 = trunc i64 %lz64 to i32
  %bitlen = sub i32 64, %lz32
  %has_act = icmp sgt i32 %bitlen, %pow2
  %bl_sub = sub i32 %bitlen, %pow2
  %bl_p1 = add i32 %bl_sub, 1
  %act0 = lshr i32 %bl_p1, 1
  %act1 = select i1 %has_act, i32 %act0, i32 0
  %act_gt = icmp sgt i32 %act1, %total
  %active = select i1 %act_gt, i32 %total, i32 %act1
  %rem_z = sub i32 %total, %active
  %has_lz = icmp sgt i32 %rem_z, 0
  %rz2 = shl i32 %rem_z, 1
  %rz_sh0 = sub i32 64, %rz2
  %rz_sh_safe = select i1 %has_lz, i32 %rz_sh0, i32 0
  %rz_sh64 = zext i32 %rz_sh_safe to i64
  %mask_z = lshr i64 -1, %rz_sh64
  %pat0 = and i64 %mask_z, 6148914691236517205 ; 0x5555555555555555
  %act2 = shl i32 %active, 1
  %sh_lz = add i32 %pow2, %act2
  %sh_lz64 = zext i32 %sh_lz to i64
  %pat1 = shl i64 %pat0, %sh_lz64
  %lz_pat = select i1 %has_lz, i64 %pat1, i64 0
  %act64 = zext i32 %active to i64
  %tot64 = zext i32 %total to i64
  %p264 = zext i32 %pow2 to i64
  %tot_sh = shl i64 %tot64, 8
  %p2_sh = shl i64 %p264, 16
  %m0 = or i64 %act64, %tot_sh
  %meta = or i64 %m0, %p2_sh
  %f9_0 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9, i32 0
  %f9_1 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9, i32 1
  store i64 %meta, ptr %f9_0, align 8
  store i64 %lz_pat, ptr %f9_1, align 8
  ret void
}

define dso_local void @pbrt_sampler_init(ptr %samp, i32 %kind, i32 %spp, i32 %seed) nounwind {
entry:
  %halton = icmp eq i32 %kind, 2
  %mode = select i1 %halton, i32 1, i32 2
  call void @pbrt_sampler_init_config(ptr %samp, i32 %kind, i32 %spp, i32 %seed, i32 %mode, i32 0, i32 0)
  ret void
}

define dso_local void @pbrt_sampler_init_config(ptr %samp, i32 %kind, i32 %spp, i32 %seed, i32 %mode, i32 %nx, i32 %no_jitter) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 3
  ; D3-H1: Clamp spp to [1, 2^30] and compute ceil(log2(spp)) in O(1) via llvm.ctlz.i32
  %spp_lo = icmp slt i32 %spp, 1
  %spp0 = select i1 %spp_lo, i32 1, i32 %spp
  %spp_hi = icmp sgt i32 %spp0, 1073741824
  %spp_c = select i1 %spp_hi, i32 1073741824, i32 %spp0
  store i32 %kind, ptr %f0, align 4
  store i32 %spp_c, ptr %f1, align 4
  store i32 %seed, ptr %f2, align 4
  %is_one = icmp sle i32 %spp_c, 1
  %sm1 = sub i32 %spp_c, 1
  %sm1_safe = select i1 %is_one, i32 1, i32 %sm1
  %lz = call i32 @llvm.ctlz.i32(i32 %sm1_safe, i1 true)
  %l2_nz = sub i32 32, %lz
  %l2 = select i1 %is_one, i32 0, i32 %l2_nz
  ; Standalone samplers without a film retain the default 12 resolution bits.
  %mode_bits = shl i32 %mode, 6
  %sample_config = or i32 %l2, %mode_bits
  %base_config = or i32 %sample_config, 3072
  store i32 %base_config, ptr %f3, align 4
  ; Initialize cached pixel coords to (-1, -1) and Sobol block cache to -1 (invalid)
  %f6_i = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 6
  %f7_i = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 7
  %f8_i = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 8
  %f10_i = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %f11_i = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 11
  store i32 -1, ptr %f6_i, align 4
  store i32 -1, ptr %f7_i, align 4
  store i32 0, ptr %f8_i, align 4
  store i32 -1, ptr %f10_i, align 4
  store i32 0, ptr %f11_i, align 4
  %strat = icmp eq i32 %kind, 6
  br i1 %strat, label %strat_grid, label %check_halton
strat_grid:
  %specified = icmp sgt i32 %nx, 0
  br i1 %specified, label %set_grid, label %factor_grid
factor_grid:
  ; v4's --spp override uses the largest divisor at or below sqrt(spp) for Y.
  %n = sitofp i32 %spp_c to float
  %root = call float @llvm.sqrt.f32(float %n)
  %initial = fptosi float %root to i32
  br label %factor_loop
factor_loop:
  %divisor = phi i32 [ %initial, %factor_grid ], [ %prev, %factor_loop ]
  %rem = urem i32 %spp_c, %divisor
  %prev = sub i32 %divisor, 1
  %exact = icmp eq i32 %rem, 0
  br i1 %exact, label %factor_done, label %factor_loop
factor_done:
  %x = udiv i32 %spp_c, %divisor
  br label %set_grid
set_grid:
  %width = phi i32 [ %nx, %strat_grid ], [ %x, %factor_done ]
  store i32 %width, ptr %f10_i, align 4
  store i32 %no_jitter, ptr %f11_i, align 4
  ret void
check_halton:
  %is_halton = icmp eq i32 %kind, 2
  br i1 %is_halton, label %init_halton_lut, label %chk_sobol_init
init_halton_lut:
  ; Halton reuses the two Sobol cache tags for its per-axis scales.
  store i32 128, ptr %f10_i, align 4
  store i32 243, ptr %f11_i, align 4
  call void @pbrt_halton_lut_init()
  ret void
chk_sobol_init:
  %is_sb_i = icmp eq i32 %kind, 3
  br i1 %is_sb_i, label %init_sobol_simd, label %chk_zs
init_sobol_simd:
  call void @pbrt_sobol_simd_init()
  ret void
chk_zs:
  %is_zs = icmp eq i32 %kind, 0
  br i1 %is_zs, label %init_zs_meta, label %done
init_zs_meta:
  %f4 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  store i64 0, ptr %f4, align 8
  call void @zsobol_cache_morton_meta(ptr %samp, i64 0, i32 %base_config)
  ret void
done:
  ret void
}

; Smallest power of base covering min(resolution, MaxHaltonResolution).
define internal i32 @halton_scale(i32 %size, i32 %base) nounwind memory(none) alwaysinline {
entry:
  br label %loop
loop:
  %scale = phi i32 [ 1, %entry ], [ %next, %loop ]
  %small = icmp slt i32 %scale, %size
  %below_cap = icmp ult i32 %scale, 128
  %grow = and i1 %small, %below_cap
  %next = mul i32 %scale, %base
  br i1 %grow, label %loop, label %done
done:
  ret i32 %scale
}

; Reverse exactly log_base(scale) digits, including leading zeros.
define internal i32 @halton_pixel_digits(i32 %p, i32 %base, i32 %scale) nounwind memory(none) alwaysinline {
entry:
  %pm = and i32 %p, 127
  br label %loop
loop:
  %pixel = phi i32 [ %pm, %entry ], [ %q, %step ]
  %rev = phi i32 [ 0, %entry ], [ %next, %step ]
  %factor = phi i32 [ 1, %entry ], [ %mul, %step ]
  %done = icmp uge i32 %factor, %scale
  br i1 %done, label %exit, label %step
step:
  %q = udiv i32 %pixel, %base
  %r = urem i32 %pixel, %base
  %mul = mul i32 %factor, %base
  %shift = mul i32 %rev, %base
  %next = add i32 %shift, %r
  br label %loop
exit:
  ret i32 %rev
}

; Always use the full film resolution, not tile bounds or a crop.
define dso_local void @pbrt_sampler_set_resolution(ptr %samp, i32 %w, i32 %h) nounwind {
entry:
  %is_null = icmp eq ptr %samp, null
  br i1 %is_null, label %done, label %set
set:
  %gt = icmp sgt i32 %w, %h
  %m0 = select i1 %gt, i32 %w, i32 %h
  %le1 = icmp sle i32 %m0, 1
  %mm1 = sub i32 %m0, 1
  %mm1_s = select i1 %le1, i32 1, i32 %mm1
  %lz = call i32 @llvm.ctlz.i32(i32 %mm1_s, i1 true)
  %d0 = sub i32 32, %lz
  %d1 = select i1 %le1, i32 0, i32 %d0
  %gt26 = icmp sgt i32 %d1, 26
  %rd = select i1 %gt26, i32 26, i32 %d1
  %f3 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 3
  %old = load i32, ptr %f3, align 4
  %l2 = and i32 %old, 255
  %rd_sh = shl i32 %rd, 8
  %packed = or i32 %l2, %rd_sh
  store i32 %packed, ptr %f3, align 4
  %f0 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_zs = icmp eq i32 %kind, 0
  br i1 %is_zs, label %upd_zs, label %check_halton
check_halton:
  %halton = icmp eq i32 %kind, 2
  br i1 %halton, label %upd_halton, label %done
upd_halton:
  %sx = call i32 @halton_scale(i32 %w, i32 2)
  %sy = call i32 @halton_scale(i32 %h, i32 3)
  %xp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %yp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 11
  store i32 %sx, ptr %xp, align 4
  store i32 %sy, ptr %yp, align 4
  %old_x = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 6
  store i32 -1, ptr %old_x, align 4
  br label %done
upd_zs:
  %f4 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %morton = load i64, ptr %f4, align 8
  call void @zsobol_cache_morton_meta(ptr %samp, i64 %morton, i32 %packed)
  br label %done
done:
  ret void
}

define dso_local void @pbrt_sampler_start_pixel(ptr %samp, i32 %px, i32 %py, i32 %sample_idx, i32 %dim) nounwind {
entry:
  %pixel_seed = alloca [3 x i32], align 8
  %f0 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 0
  %f2 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9

  %kind = load i32, ptr %f0, align 4
  %old_px = load i32, ptr %f6, align 4
  %old_py = load i32, ptr %f7, align 4
  %old_s = load i32, ptr %f8, align 4
  %eq_px = icmp eq i32 %px, %old_px
  %eq_py = icmp eq i32 %py, %old_py
  %same_px = and i1 %eq_px, %eq_py
  %s64 = zext i32 %sample_idx to i64
  store i32 %dim, ptr %f5, align 4
  store i32 %px, ptr %f6, align 4
  store i32 %py, ptr %f7, align 4
  store i32 %sample_idx, ptr %f8, align 4

  %is_zs0 = icmp eq i32 %kind, 0
  br i1 %is_zs0, label %zsobol_start, label %chk_halton

zsobol_start:
  %l2_raw_z = load i32, ptr %f3, align 4
  %l2_z = and i32 %l2_raw_z, 63
  %l2_64_z = zext i32 %l2_z to i64
  br i1 %same_px, label %zsobol_same_px, label %zsobol_new_px

zsobol_same_px:
  %same_s = icmp eq i32 %sample_idx, %old_s
  br i1 %same_s, label %done, label %zsobol_same_upd

zsobol_same_upd:
  %s_cap = shl i64 1, %l2_64_z
  %s_mask = sub i64 %s_cap, 1
  %old_s64 = zext i32 %old_s to i64
  %old_fits = icmp ule i64 %old_s64, %s_mask
  %new_fits = icmp ule i64 %s64, %s_mask
  %both_fit = and i1 %old_fits, %new_fits
  br i1 %both_fit, label %zsobol_fast_m, label %zsobol_new_px

zsobol_fast_m:
  %old_m = load i64, ptr %f4, align 8
  %hi_mask = xor i64 %s_mask, -1
  %base_m = and i64 %old_m, %hi_mask
  %morton_f = or i64 %base_m, %s64
  store i64 %morton_f, ptr %f4, align 8
  ; When base_m != 0 (every pixel except (0,0)), ctlz(morton) is unchanged -> skip zsobol_cache_morton_meta!
  %base_nz = icmp ne i64 %base_m, 0
  br i1 %base_nz, label %done, label %zsobol_remeta

zsobol_remeta:
  call void @zsobol_cache_morton_meta(ptr %samp, i64 %morton_f, i32 %l2_raw_z)
  br label %done

zsobol_new_px:
  %m0_z = call i64 @pbrt_encode_morton2(i32 %px, i32 %py)
  %m1_z = shl i64 %m0_z, %l2_64_z
  %morton_z = or i64 %m1_z, %s64
  store i64 %morton_z, ptr %f4, align 8
  call void @zsobol_cache_morton_meta(ptr %samp, i64 %morton_z, i32 %l2_raw_z)
  br label %done

chk_halton:
  %is_halton = icmp eq i32 %kind, 2
  br i1 %is_halton, label %halton_start, label %chk_sobol

chk_sobol:
  %is_sobol = icmp eq i32 %kind, 3
  br i1 %is_sobol, label %sobol_start, label %chk_independent

chk_independent:
  %indep = icmp eq i32 %kind, 1
  %strat = icmp eq i32 %kind, 6
  %pcg = or i1 %indep, %strat
  br i1 %pcg, label %independent_start, label %init_morton
independent_start:
  ; Hash(Point2i, seed) is a 12-byte key. The pixel selects the PCG
  ; stream, the index and dimension select its offset, independent of spp.
  %pixel_y = getelementptr i32, ptr %pixel_seed, i64 1
  %seed_ptr = getelementptr i32, ptr %pixel_seed, i64 2
  %seed_in = load i32, ptr %f2, align 4
  store i32 %px, ptr %pixel_seed, align 4
  store i32 %py, ptr %pixel_y, align 4
  store i32 %seed_in, ptr %seed_ptr, align 4
  %seq = call i64 @lml_murmur_hash64a(ptr %pixel_seed, i64 12, i64 0)
  %offset = call i64 @mix_bits_inline(i64 %seq)
  call void @lml_rng_set_sequence(ptr %f9, i64 %seq, i64 %offset)
  %sample_offset = shl i64 %s64, 16
  %dim_offset = sext i32 %dim to i64
  %jump = add i64 %sample_offset, %dim_offset
  call void @lml_rng_advance(ptr %f9, i64 %jump)
  br label %done

sobol_start:
  %f10_sb = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  store i32 -1, ptr %f10_sb, align 4
  %cfg_sb = load i32, ptr %f3, align 4
  %log_scale = lshr i32 %cfg_sb, 8
  %index_sb = call i64 @pbrt_sobol_interval_to_index(i32 %log_scale, i64 %s64, i32 %px, i32 %py)
  store i64 %index_sb, ptr %f4, align 8
  %sdim_lt2 = icmp slt i32 %dim, 2
  %sdim = select i1 %sdim_lt2, i32 2, i32 %dim
  store i32 %sdim, ptr %f5, align 4
  br label %done

halton_start:
  %hdim_lt2 = icmp slt i32 %dim, 2
  %hdim = select i1 %hdim_lt2, i32 2, i32 %dim
  store i32 %hdim, ptr %f5, align 4
  %xp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %yp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 11
  %sx = load i32, ptr %xp, align 4
  %sy = load i32, ptr %yp, align 4
  %stride = mul i32 %sx, %sy
  %stride64 = zext i32 %stride to i64
  %valid = icmp sge i32 %old_px, 0
  %cached = and i1 %same_px, %valid
  br i1 %cached, label %halton_same_px, label %init_halton

halton_same_px:
  %old_h = load i64, ptr %f4, align 8
  %old_sh64 = zext i32 %old_s to i64
  %ds_h = sub i64 %s64, %old_sh64
  %delta_h = mul i64 %ds_h, %stride64
  %new_h = add i64 %old_h, %delta_h
  store i64 %new_h, ptr %f4, align 8
  br label %done

init_halton:
  %d0 = call i32 @halton_pixel_digits(i32 %px, i32 2, i32 %sx)
  %d1 = call i32 @halton_pixel_digits(i32 %py, i32 3, i32 %sy)
  ; 14337 = (1 mod 128, 0 mod 243), 16768 = (0 mod 128, 1 mod 243).
  ; This CRT basis works for every pair of divisors sx | 128, sy | 243.
  %t0 = mul i32 %d0, 14337
  %t1 = mul i32 %d1, 16768
  %tsum = add i32 %t0, %t1
  %h0_32 = urem i32 %tsum, %stride
  %h0_64 = zext i32 %h0_32 to i64
  %s_stride = mul i64 %s64, %stride64
  %hidx = add i64 %h0_64, %s_stride
  store i64 %hidx, ptr %f4, align 8
  br label %done

init_morton:
  %l2_raw = load i32, ptr %f3, align 4
  %l2 = and i32 %l2_raw, 63
  %m0 = call i64 @pbrt_encode_morton2(i32 %px, i32 %py)
  %l2_64 = zext i32 %l2 to i64
  %m1 = shl i64 %m0, %l2_64
  %morton = or i64 %m1, %s64
  store i64 %morton, ptr %f4, align 8
  %seed = load i32, ptr %f2, align 4
  %seed64 = zext i32 %seed to i64
  %h0 = call i64 @lml_hash_u64(i64 %morton, i64 %seed64)
  %d64 = zext i32 %dim to i64
  %h1 = call i64 @lml_hash_u64(i64 %d64, i64 %h0)
  call void @lml_rng_set_sequence(ptr %f9, i64 %h0, i64 %h1)
  br label %done
done:
  ret void
}

; Compact 24-byte packed base-4 permutations: byte p = d0 | (d1<<2) | (d2<<4) | (d3<<6)
@g_zsobol_perms_packed = private unnamed_addr constant [24 x i8] [
  i8 -28, i8 -76, i8 -40, i8 120, i8 108, i8 -100,
  i8 -31, i8 -79, i8 -55, i8 57,  i8 45,  i8 -115,
  i8 -58, i8 54,  i8 -46, i8 114, i8 78,  i8 30,
  i8 39,  i8 -121, i8 27, i8 75,  i8 99,  i8 -109
]

; Inline pbrt-v4 MixBits (eliminates cross-TU calls in ZSobol hot path)
define internal i64 @mix_bits_inline(i64 %v0) nounwind memory(none) alwaysinline {
entry:
  %s1 = lshr i64 %v0, 31
  %v1 = xor i64 %v0, %s1
  %v2 = mul i64 %v1, 9202493588570546565 ; 0x7fb5d329728ea185
  %s2 = lshr i64 %v2, 27
  %v3 = xor i64 %v2, %s2
  %v4 = mul i64 %v3, -9089707755183418291 ; 0x81dadef4bc2dd44d
  %s3 = lshr i64 %v4, 33
  %v5 = xor i64 %v4, %s3
  ret i64 %v5
}

; Single scalar base-4 digit permutation using native 64-bit imulq (zero AVX2 <4 x i64> mul emulation!)
define internal i32 @zsobol_perm_digit(i64 %higher, i32 %dig_shift, i64 %dmul) nounwind memory(read) alwaysinline {
entry:
  %x0 = xor i64 %higher, %dmul
  %mx = call i64 @mix_bits_inline(i64 %x0)
  %m24 = lshr i64 %mx, 24
  %p = urem i64 %m24, 24
  %pp = getelementptr inbounds [24 x i8], ptr @g_zsobol_perms_packed, i64 0, i64 %p
  %pb = load i8, ptr %pp, align 1
  %b = zext i8 %pb to i32
  %q = lshr i32 %b, %dig_shift
  %n = and i32 %q, 3
  ret i32 %n
}

; 4x unrolled scalar ZSobol base-4 permutation chunk using native imulq (4 independent chains for OoO ILP)
define internal i64 @zsobol_chunk4(i64 %morton, i32 %base_sh, i64 %dmul) nounwind memory(read) alwaysinline {
entry:
  %sh64 = zext i32 %base_sh to i64
  %digs = lshr i64 %morton, %sh64
  %h3 = lshr i64 %digs, 2
  %h2 = lshr i64 %digs, 4
  %h1 = lshr i64 %digs, 6
  %h0 = lshr i64 %digs, 8
  %digs32 = trunc i64 %digs to i32
  %d0_r = lshr i32 %digs32, 5
  %d0_s = and i32 %d0_r, 6
  %d1_r = lshr i32 %digs32, 3
  %d1_s = and i32 %d1_r, 6
  %d2_r = lshr i32 %digs32, 1
  %d2_s = and i32 %d2_r, 6
  %d3_r = shl i32 %digs32, 1
  %d3_s = and i32 %d3_r, 6
  %n0 = call i32 @zsobol_perm_digit(i64 %h0, i32 %d0_s, i64 %dmul)
  %n1 = call i32 @zsobol_perm_digit(i64 %h1, i32 %d1_s, i64 %dmul)
  %n2 = call i32 @zsobol_perm_digit(i64 %h2, i32 %d2_s, i64 %dmul)
  %n3 = call i32 @zsobol_perm_digit(i64 %h3, i32 %d3_s, i64 %dmul)
  %k0 = shl i32 %n0, 6
  %k1 = shl i32 %n1, 4
  %k2 = shl i32 %n2, 2
  %k01 = or i32 %k0, %k1
  %k23 = or i32 %k2, %n3
  %pack32 = or i32 %k01, %k23
  %pack64 = zext i32 %pack32 to i64
  %res = shl i64 %pack64, %sh64
  ret i64 %res
}

; Fast ZSobolSampler::GetSampleIndex() using cached Morton metadata + 4x unrolled scalar imulq + O(1) leading-zero collapse
define internal i64 @zsobol_get_sample_index(i64 %morton, i64 %meta, i64 %lz_pat, i32 %dim) nounwind memory(read) alwaysinline {
entry:
  %meta32 = trunc i64 %meta to i32
  %active = and i32 %meta32, 255
  %p2_sh = lshr i32 %meta32, 16
  %pow2 = and i32 %p2_sh, 1
  %is_odd = icmp ne i32 %pow2, 0
  %dmul32 = mul i32 %dim, 1431655765 ; 0x55555555 * dim
  %dmul = zext i32 %dmul32 to i64
  br label %chunk_loop

chunk_loop:
  %done = phi i32 [ 0, %entry ], [ %done_next, %chunk_step ]
  %sh = phi i32 [ %pow2, %entry ], [ %sh_next, %chunk_step ]
  %sidx = phi i64 [ 0, %entry ], [ %sidx_next, %chunk_step ]
  %dp4 = add i32 %done, 4
  %has4 = icmp sle i32 %dp4, %active
  br i1 %has4, label %chunk_step, label %rem_loop

chunk_step:
  %c4 = call i64 @zsobol_chunk4(i64 %morton, i32 %sh, i64 %dmul)
  %sidx_next = or i64 %sidx, %c4
  %sh_next = add i32 %sh, 8
  %done_next = add i32 %done, 4
  br label %chunk_loop

rem_loop:
  %r_done = phi i32 [ %done, %chunk_loop ], [ %r_done1, %rem_step ]
  %r_sh = phi i32 [ %sh, %chunk_loop ], [ %r_sh1, %rem_step ]
  %r_sidx = phi i64 [ %sidx, %chunk_loop ], [ %r_sidx1, %rem_step ]
  %has_rem = icmp slt i32 %r_done, %active
  br i1 %has_rem, label %rem_step, label %chk_lz

rem_step:
  %r_sh64 = zext i32 %r_sh to i64
  %r_digs = lshr i64 %morton, %r_sh64
  %r_higher = lshr i64 %r_digs, 2
  %r_digs32 = trunc i64 %r_digs to i32
  %r_ds0 = shl i32 %r_digs32, 1
  %r_ds = and i32 %r_ds0, 6
  %r_n = call i32 @zsobol_perm_digit(i64 %r_higher, i32 %r_ds, i64 %dmul)
  %r_n64 = zext i32 %r_n to i64
  %r_shv = shl i64 %r_n64, %r_sh64
  %r_sidx1 = or i64 %r_sidx, %r_shv
  %r_sh1 = add i32 %r_sh, 2
  %r_done1 = add i32 %r_done, 1
  br label %rem_loop

chk_lz:
  %has_lz = icmp ne i64 %lz_pat, 0
  br i1 %has_lz, label %do_lz, label %after_loop

do_lz:
  ; All leading-zero base-4 digits have higher == 0 and dig == 0 -> nd0 * lz_pat in 1 imulq!
  %zero_digit = call i32 @zsobol_perm_digit(i64 0, i32 0, i64 %dmul)
  %nd0 = zext i32 %zero_digit to i64
  %fill_sh = mul i64 %nd0, %lz_pat
  %sidx_lz = or i64 %r_sidx, %fill_sh
  br label %after_loop

after_loop:
  %sidx_b = phi i64 [ %r_sidx, %chk_lz ], [ %sidx_lz, %do_lz ]
  br i1 %is_odd, label %do_odd, label %ret_idx

do_odd:
  %d0 = and i64 %morton, 1
  %m1_o = lshr i64 %morton, 1
  %h0 = xor i64 %m1_o, %dmul
  %mx_o = call i64 @mix_bits_inline(i64 %h0)
  %b0 = and i64 %mx_o, 1
  %d0_p = xor i64 %d0, %b0
  %sidx_odd = or i64 %sidx_b, %d0_p
  ret i64 %sidx_odd

ret_idx:
  ret i64 %sidx_b
}

; Exact pbrt-v4 Kensler PermutationElement(i, l, p): bijection on [0, l)
declare i32 @lml_permutation_element(i32, i32, i32) nounwind memory(none)

define internal i32 @dim_seed(i32 %seed, i32 %dim, i32 %extra) nounwind memory(none) alwaysinline {
entry:
  %a = zext i32 %dim to i64
  %b0 = zext i32 %extra to i64
  %b1 = shl i64 %b0, 32
  %b = or i64 %a, %b1
  %s = zext i32 %seed to i64
  %h = call i64 @lml_hash_u64(i64 %b, i64 %s)
  %r = trunc i64 %h to i32
  ret i32 %r
}

; Hash(dimension, seed) packs two int32 arguments in order. The seed is
; the second word of the key, not the hash function's initial value.
define internal i64 @sobol_dim_hash(i32 %dim, i32 %seed) nounwind memory(none) alwaysinline {
entry:
  %d = zext i32 %dim to i64
  %s = zext i32 %seed to i64
  %hi = shl i64 %s, 32
  %key = or disjoint i64 %hi, %d
  %hash = call i64 @lml_hash_u64(i64 %key, i64 0)
  ret i64 %hash
}

define internal i32 @sampler_randomization(ptr %samp) nounwind memory(argmem: read) alwaysinline {
entry:
  %p = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 3
  %packed = load i32, ptr %p, align 4
  %r = lshr i32 %packed, 6
  %mode = and i32 %r, 3
  ret i32 %mode
}

; Stratified and PaddedSobol share Hash(pixel, dimension, seed).
define internal i64 @pixel_dim_hash(i32 %x, i32 %y, i32 %dimension, i32 %seed) nounwind alwaysinline {
entry:
  %key = alloca [4 x i32], align 8
  %p1 = getelementptr i32, ptr %key, i64 1
  %p2 = getelementptr i32, ptr %key, i64 2
  %p3 = getelementptr i32, ptr %key, i64 3
  store i32 %x, ptr %key, align 8
  store i32 %y, ptr %p1, align 4
  store i32 %dimension, ptr %p2, align 4
  store i32 %seed, ptr %p3, align 4
  %hash = call i64 @lml_murmur_hash64a(ptr %key, i64 16, i64 0)
  ret i64 %hash
}

define internal float @stratified_delta(ptr %samp, ptr %rng) nounwind alwaysinline {
entry:
  %p = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 11
  %v = load i32, ptr %p, align 4
  %center = icmp ne i32 %v, 0
  br i1 %center, label %fixed, label %jitter
fixed:
  ret float 0.5
jitter:
  %d = call float @pbrt_rng_uniform_f32(ptr %rng)
  ret float %d
}

; Lazy 8-wide SIMD Sobol block refill for PbrtSampler (kind == 3):
; fills samp->sobol_vals[0..7] for dims [blk_idx*8 .. blk_idx*8+7] in one AVX2 pass.
define internal void @sobol_fill_block(ptr captures(none) %samp, i32 %blk_idx) nounwind noinline {
entry:
  %f2 = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 2
  %f4 = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %f10 = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %f12 = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 12
  %seed = load i32, ptr %f2, align 4
  %s64 = load i64, ptr %f4, align 8
  %d0 = shl i32 %blk_idx, 3
  %d1 = or disjoint i32 %d0, 1
  %d2 = or disjoint i32 %d0, 2
  %d3 = or disjoint i32 %d0, 3
  %d4 = or disjoint i32 %d0, 4
  %d5 = or disjoint i32 %d0, 5
  %d6 = or disjoint i32 %d0, 6
  %d7 = or disjoint i32 %d0, 7
  %hash0 = call i64 @sobol_dim_hash(i32 %d0, i32 %seed)
  %sd0 = trunc i64 %hash0 to i32
  %hash1 = call i64 @sobol_dim_hash(i32 %d1, i32 %seed)
  %sd1 = trunc i64 %hash1 to i32
  %hash2 = call i64 @sobol_dim_hash(i32 %d2, i32 %seed)
  %sd2 = trunc i64 %hash2 to i32
  %hash3 = call i64 @sobol_dim_hash(i32 %d3, i32 %seed)
  %sd3 = trunc i64 %hash3 to i32
  %hash4 = call i64 @sobol_dim_hash(i32 %d4, i32 %seed)
  %sd4 = trunc i64 %hash4 to i32
  %hash5 = call i64 @sobol_dim_hash(i32 %d5, i32 %seed)
  %sd5 = trunc i64 %hash5 to i32
  %hash6 = call i64 @sobol_dim_hash(i32 %d6, i32 %seed)
  %sd6 = trunc i64 %hash6 to i32
  %hash7 = call i64 @sobol_dim_hash(i32 %d7, i32 %seed)
  %sd7 = trunc i64 %hash7 to i32
  %sv0 = insertelement <8 x i32> poison, i32 %sd0, i32 0
  %sv1 = insertelement <8 x i32> %sv0, i32 %sd1, i32 1
  %sv2 = insertelement <8 x i32> %sv1, i32 %sd2, i32 2
  %sv3 = insertelement <8 x i32> %sv2, i32 %sd3, i32 3
  %sv4 = insertelement <8 x i32> %sv3, i32 %sd4, i32 4
  %sv5 = insertelement <8 x i32> %sv4, i32 %sd5, i32 5
  %sv6 = insertelement <8 x i32> %sv5, i32 %sd6, i32 6
  %sv7 = insertelement <8 x i32> %sv6, i32 %sd7, i32 7
  %mode = call i32 @sampler_randomization(ptr %samp)
  %raw = icmp eq i32 %mode, 0
  %fast = icmp eq i32 %mode, 2
  %simd = or i1 %raw, %fast
  br i1 %simd, label %block, label %scalar
block:
  %scramble = zext i1 %fast to i32
  %vals = call <8 x float> @pbrt_sobol_sample_prepared_block8(i64 %s64, i32 %blk_idx, <8 x i32> %sv7, i32 %scramble)
  store <8 x float> %vals, ptr %f12, align 4
  br label %done
scalar:
  %lane = phi i32 [ 0, %entry ], [ %next, %scalar ]
  %dim = add i32 %d0, %lane
  %key = extractelement <8 x i32> %sv7, i32 %lane
  %v = call float @pbrt_sobol_sample_mode(i64 %s64, i32 %dim, i32 %key, i32 %mode)
  %dst = getelementptr float, ptr %f12, i32 %lane
  store float %v, ptr %dst, align 4
  %next = add i32 %lane, 1
  %last = icmp eq i32 %next, 8
  br i1 %last, label %done, label %scalar
done:
  store i32 %blk_idx, ptr %f10, align 4
  ret void
}

define dso_local float @pbrt_sampler_get_1d(ptr %samp) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 2
  %f4 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9

  %kind = load i32, ptr %f0, align 4
  %dim = load i32, ptr %f5, align 4
  %dim1 = add i32 %dim, 1
  store i32 %dim1, ptr %f5, align 4

  switch i32 %kind, label %k_zsobol [
    i32 0, label %k_zsobol
    i32 1, label %k_indep
    i32 2, label %k_halton
    i32 3, label %k_sobol
    i32 4, label %k_padded
    i32 5, label %k_pmj
    i32 6, label %k_strat
  ]

k_zsobol:
  %zmode = call i32 @sampler_randomization(ptr %samp)
  %f9_0_zs = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9, i32 0
  %f9_1_zs = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9, i32 1
  %meta_zs = load i64, ptr %f9_0_zs, align 8
  %lz_zs = load i64, ptr %f9_1_zs, align 8
  %morton = load i64, ptr %f4, align 8
  %seed = load i32, ptr %f2, align 4
  %sidx_zs = call i64 @zsobol_get_sample_index(i64 %morton, i64 %meta_zs, i64 %lz_zs, i32 %dim)
  %hash_z = call i64 @sobol_dim_hash(i32 %dim1, i32 %seed)
  %hs = trunc i64 %hash_z to i32
  %u_zs = call float @pbrt_sobol_sample_mode(i64 %sidx_zs, i32 0, i32 %hs, i32 %zmode)
  ret float %u_zs

k_indep:
  %u_in = call float @pbrt_rng_uniform_f32(ptr %f9)
  ret float %u_in

k_halton:
  %hidx_h = load i64, ptr %f4, align 8
  %seed_h = load i32, ptr %f2, align 4
  %wrap_h = icmp uge i32 %dim, 1000
  %b_h = select i1 %wrap_h, i32 2, i32 %dim
  %hn = add i32 %b_h, 1
  store i32 %hn, ptr %f5, align 4
  %hm = call i32 @sampler_randomization(ptr %samp)
  switch i32 %hm, label %halton_permute [ i32 0, label %halton_raw  i32 3, label %halton_owen ]
halton_raw:
  %hraw = call float @pbrt_radical_inverse_indexed(i32 %b_h, i64 %hidx_h)
  ret float %hraw
halton_owen:
  %hd = zext i32 %b_h to i64
  %hshift = shl i64 %hd, 4
  %harg = add i64 %hshift, 1
  %hmix = call i64 @mix_bits_inline(i64 %harg)
  %hkey = trunc i64 %hmix to i32
  %howen = call float @pbrt_owen_scrambled_radical_inverse_indexed(i32 %b_h, i64 %hidx_h, i32 %hkey)
  ret float %howen
halton_permute:
  %u_h = call float @pbrt_halton_scrambled_radical_inverse_preinitialized(i32 %b_h, i64 %hidx_h, i32 %seed_h)
  ret float %u_h

k_sobol:
  %wrap_sb = icmp uge i32 %dim, 1024
  %sb_dim = select i1 %wrap_sb, i32 2, i32 %dim
  %sn = add i32 %sb_dim, 1
  store i32 %sn, ptr %f5, align 4
  %sb_blk = lshr i32 %sb_dim, 3
  %f10_s = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %sb_cur = load i32, ptr %f10_s, align 4
  %sb_miss = icmp ne i32 %sb_cur, %sb_blk
  br i1 %sb_miss, label %k_sobol_fill, label %k_sobol_hit
k_sobol_fill:
  call void @sobol_fill_block(ptr %samp, i32 %sb_blk)
  br label %k_sobol_hit
k_sobol_hit:
  %sb_ln = and i32 %sb_dim, 7
  %sb_ln64 = zext nneg i32 %sb_ln to i64
  %sb_vp = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 12, i64 %sb_ln64
  %u_s = load float, ptr %sb_vp, align 4
  ret float %u_s

k_padded:
  %sidx_p = load i32, ptr %f8, align 4
  %seed_p = load i32, ptr %f2, align 4
  %px_p = load i32, ptr %f6, align 4
  %py_p = load i32, ptr %f7, align 4
  %h_p = call i64 @pixel_dim_hash(i32 %px_p, i32 %py_p, i32 %dim, i32 %seed_p)
  %lo_p = trunc i64 %h_p to i32
  %hi_p = lshr i64 %h_p, 32
  %sc_p = trunc i64 %hi_p to i32
  %spp_p = load i32, ptr %f1, align 4
  %idx_p = call i32 @lml_permutation_element(i32 %sidx_p, i32 %spp_p, i32 %lo_p)
  %s64_p = zext i32 %idx_p to i64
  %pmode = call i32 @sampler_randomization(ptr %samp)
  %u_p = call float @pbrt_sobol_sample_mode(i64 %s64_p, i32 0, i32 %sc_p, i32 %pmode)
  ret float %u_p

k_pmj:
  %sidx_m = load i32, ptr %f8, align 4
  %seed_m = load i32, ptr %f2, align 4
  %px_m = load i32, ptr %f6, align 4
  %py_m = load i32, ptr %f7, align 4
  %ex_m0 = shl i32 %py_m, 16
  %ex_m = xor i32 %ex_m0, %px_m
  %set_m = call i32 @dim_seed(i32 %seed_m, i32 %dim, i32 %ex_m)
  %v2_m = call %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 %set_m, i32 %sidx_m)
  %u_m = extractvalue %struct.Vec2f %v2_m, 0
  ret float %u_m

k_strat:
  %spp_st0 = load i32, ptr %f1, align 4
  %spp_ok = icmp sgt i32 %spp_st0, 0
  %spp_st = select i1 %spp_ok, i32 %spp_st0, i32 1
  %sidx_st = load i32, ptr %f8, align 4
  %seed_st = load i32, ptr %f2, align 4
  %px_st = load i32, ptr %f6, align 4
  %py_st = load i32, ptr %f7, align 4
  %hash_st = call i64 @pixel_dim_hash(i32 %px_st, i32 %py_st, i32 %dim, i32 %seed_st)
  %h_st = trunc i64 %hash_st to i32
  %stratum = call i32 @lml_permutation_element(i32 %sidx_st, i32 %spp_st, i32 %h_st)
  %jit = call float @stratified_delta(ptr %samp, ptr %f9)
  %sf = sitofp i32 %stratum to float
  %nf = sitofp i32 %spp_st to float
  %num = fadd float %sf, %jit
  %u_st = fdiv float %num, %nf
  ret float %u_st
}

define dso_local %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 2
  %f4 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9
  %kind = load i32, ptr %f0, align 4
  %is_zs = icmp eq i32 %kind, 0
  br i1 %is_zs, label %zsobol_2d, label %chk_sobol_2d
zsobol_2d:
  %zmode = call i32 @sampler_randomization(ptr %samp)
  %f9_0_z2 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9, i32 0
  %f9_1_z2 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 9, i32 1
  %meta_z2 = load i64, ptr %f9_0_z2, align 8
  %lz_z2 = load i64, ptr %f9_1_z2, align 8
  %dim = load i32, ptr %f5, align 4
  %dim2 = add i32 %dim, 2
  store i32 %dim2, ptr %f5, align 4
  %morton = load i64, ptr %f4, align 8
  %seed = load i32, ptr %f2, align 4
  %sidx_z2 = call i64 @zsobol_get_sample_index(i64 %morton, i64 %meta_z2, i64 %lz_z2, i32 %dim)
  ; Single 64-bit hash split into 2x 32-bit FastOwen seeds (matching pbrt-v4 ZSobolSampler::Get2D)
  %hb = call i64 @sobol_dim_hash(i32 %dim2, i32 %seed)
  %hs0 = trunc i64 %hb to i32
  %hb_hi = lshr i64 %hb, 32
  %hs1 = trunc i64 %hb_hi to i32
  ; True 2D (0,2)-net Sobol pair (dim 0 and dim 1 of Sobol matrix!)
  %ux = call float @pbrt_sobol_sample_mode(i64 %sidx_z2, i32 0, i32 %hs0, i32 %zmode)
  %uy = call float @pbrt_sobol_sample_mode(i64 %sidx_z2, i32 1, i32 %hs1, i32 %zmode)
  %r0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %uy, 1
  ret %struct.Vec2f %r1
chk_sobol_2d:
  %is_sb2 = icmp eq i32 %kind, 3
  br i1 %is_sb2, label %sobol_2d, label %chk_pmj
sobol_2d:
  %sb2_in = load i32, ptr %f5, align 4
  %sb2_wrap = icmp uge i32 %sb2_in, 1023
  %dim_sb2 = select i1 %sb2_wrap, i32 2, i32 %sb2_in
  %dim_sb2_n = add i32 %dim_sb2, 2
  store i32 %dim_sb2_n, ptr %f5, align 4
  %sb2_blk0 = lshr i32 %dim_sb2, 3
  %f10_s2 = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %sb2_cur = load i32, ptr %f10_s2, align 4
  %sb2_miss = icmp ne i32 %sb2_cur, %sb2_blk0
  br i1 %sb2_miss, label %sobol_2d_fill0, label %sobol_2d_ld0
sobol_2d_fill0:
  call void @sobol_fill_block(ptr %samp, i32 %sb2_blk0)
  br label %sobol_2d_ld0
sobol_2d_ld0:
  %sb2_ln0 = and i32 %dim_sb2, 7
  %sb2_ln0_64 = zext nneg i32 %sb2_ln0 to i64
  %sb2_xp = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 12, i64 %sb2_ln0_64
  %ux_sb2 = load float, ptr %sb2_xp, align 4
  %sb2_cross = icmp eq i32 %sb2_ln0, 7
  br i1 %sb2_cross, label %sobol_2d_fill1, label %sobol_2d_same
sobol_2d_same:
  %sb2_ln1_64 = add nuw nsw i64 %sb2_ln0_64, 1
  %sb2_yp_s = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 12, i64 %sb2_ln1_64
  %uy_sb2_s = load float, ptr %sb2_yp_s, align 4
  br label %sobol_2d_ret
sobol_2d_fill1:
  %sb2_blk1 = add i32 %sb2_blk0, 1
  call void @sobol_fill_block(ptr %samp, i32 %sb2_blk1)
  %sb2_yp_c = getelementptr inbounds %struct.PbrtSampler, ptr %samp, i64 0, i32 12, i64 0
  %uy_sb2_c = load float, ptr %sb2_yp_c, align 4
  br label %sobol_2d_ret
sobol_2d_ret:
  %uy_sb2 = phi float [ %uy_sb2_s, %sobol_2d_same ], [ %uy_sb2_c, %sobol_2d_fill1 ]
  %sb2_r0 = insertvalue %struct.Vec2f poison, float %ux_sb2, 0
  %sb2_r1 = insertvalue %struct.Vec2f %sb2_r0, float %uy_sb2, 1
  ret %struct.Vec2f %sb2_r1
chk_pmj:
  %is_pmj = icmp eq i32 %kind, 5
  br i1 %is_pmj, label %pmj_2d, label %chk_strat
pmj_2d:
  %dim_m = load i32, ptr %f5, align 4
  %dim_m2 = add i32 %dim_m, 2
  store i32 %dim_m2, ptr %f5, align 4
  %sidx_m = load i32, ptr %f8, align 4
  %seed_m = load i32, ptr %f2, align 4
  %px_m = load i32, ptr %f6, align 4
  %py_m = load i32, ptr %f7, align 4
  %ex_m0 = shl i32 %py_m, 16
  %ex_m = xor i32 %ex_m0, %px_m
  %set_m = call i32 @dim_seed(i32 %seed_m, i32 %dim_m, i32 %ex_m)
  %res_m = call %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 %set_m, i32 %sidx_m)
  ret %struct.Vec2f %res_m
chk_strat:
  %is_strat = icmp eq i32 %kind, 6
  br i1 %is_strat, label %strat_2d, label %check_padded
check_padded:
  %padded = icmp eq i32 %kind, 4
  br i1 %padded, label %padded_2d, label %fallback_2d
padded_2d:
  %pdim = load i32, ptr %f5, align 4
  %pnext = add i32 %pdim, 2
  store i32 %pnext, ptr %f5, align 4
  %pspp = load i32, ptr %f1, align 4
  %pseed = load i32, ptr %f2, align 4
  %px = load i32, ptr %f6, align 4
  %py = load i32, ptr %f7, align 4
  %ps = load i32, ptr %f8, align 4
  %phash = call i64 @pixel_dim_hash(i32 %px, i32 %py, i32 %pdim, i32 %pseed)
  %plo = trunc i64 %phash to i32
  %pupper = lshr i64 %phash, 32
  %phi_seed = trunc i64 %pupper to i32
  %pi = call i32 @lml_permutation_element(i32 %ps, i32 %pspp, i32 %plo)
  %index = zext i32 %pi to i64
  %pmode = call i32 @sampler_randomization(ptr %samp)
  %pu = call float @pbrt_sobol_sample_mode(i64 %index, i32 0, i32 %plo, i32 %pmode)
  %pv = call float @pbrt_sobol_sample_mode(i64 %index, i32 1, i32 %phi_seed, i32 %pmode)
  %pair0 = insertvalue %struct.Vec2f poison, float %pu, 0
  %pair1 = insertvalue %struct.Vec2f %pair0, float %pv, 1
  ret %struct.Vec2f %pair1
strat_2d:
  ; D3-H13: True 2D stratified grid (nx x ny) with independent per-dim Kensler permutation!
  %dim_s2 = load i32, ptr %f5, align 4
  %dim_s2_n = add i32 %dim_s2, 2
  store i32 %dim_s2_n, ptr %f5, align 4
  %spp_s20 = load i32, ptr %f1, align 4
  %spp_s2_ok = icmp sgt i32 %spp_s20, 0
  %spp_s2 = select i1 %spp_s2_ok, i32 %spp_s20, i32 1
  %width_p = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %nx_2d = load i32, ptr %width_p, align 4
  %ny_2d = udiv i32 %spp_s2, %nx_2d
  %sidx_s2 = load i32, ptr %f8, align 4
  %seed_s2 = load i32, ptr %f2, align 4
  %px_s2 = load i32, ptr %f6, align 4
  %py_s2 = load i32, ptr %f7, align 4
  %hash_s2 = call i64 @pixel_dim_hash(i32 %px_s2, i32 %py_s2, i32 %dim_s2, i32 %seed_s2)
  %h_s2 = trunc i64 %hash_s2 to i32
  %cell = call i32 @lml_permutation_element(i32 %sidx_s2, i32 %spp_s2, i32 %h_s2)
  %sx_i = urem i32 %cell, %nx_2d
  %sy_i = udiv i32 %cell, %nx_2d
  %jx = call float @stratified_delta(ptr %samp, ptr %f9)
  %jy = call float @stratified_delta(ptr %samp, ptr %f9)
  %sxf = sitofp i32 %sx_i to float
  %syf = sitofp i32 %sy_i to float
  %nxf = sitofp i32 %nx_2d to float
  %nyf = sitofp i32 %ny_2d to float
  %x_num = fadd float %sxf, %jx
  %y_num = fadd float %syf, %jy
  %x_st = fdiv float %x_num, %nxf
  %y_st = fdiv float %y_num, %nyf
  %s2_r0 = insertvalue %struct.Vec2f poison, float %x_st, 0
  %s2_r1 = insertvalue %struct.Vec2f %s2_r0, float %y_st, 1
  ret %struct.Vec2f %s2_r1
fallback_2d:
  ; A 2D sample never straddles the end of the prime table.
  %halton = icmp eq i32 %kind, 2
  %pair_dim = load i32, ptr %f5, align 4
  %past = icmp uge i32 %pair_dim, 999
  %wrap = and i1 %halton, %past
  %start = select i1 %wrap, i32 2, i32 %pair_dim
  store i32 %start, ptr %f5, align 4
  %x = call float @pbrt_sampler_get_1d(ptr %samp)
  %y = call float @pbrt_sampler_get_1d(ptr %samp)
  %f_r0 = insertvalue %struct.Vec2f poison, float %x, 0
  %f_r1 = insertvalue %struct.Vec2f %f_r0, float %y, 1
  ret %struct.Vec2f %f_r1
}

define internal float @sobol_pixel_coord(i64 %index, i32 %dim, float %scale, i32 %pixel) nounwind memory(read) alwaysinline {
entry:
  %v = call float @pbrt_sobol_sample(i64 %index, i32 %dim, i32 0, i32 0)
  %p = sitofp i32 %pixel to float
  %scaled = fmul float %v, %scale
  %u = fsub float %scaled, %p
  %lo = call float @llvm.maxnum.f32(float %u, float 0.0)
  %hi = call float @llvm.minnum.f32(float %lo, float 0x3FEFFFFFE0000000)
  ret float %hi
}

; Both Halton and Sobol reserve dimensions 0/1 for the unscrambled pixel sample.
define dso_local %struct.Vec2f @pbrt_sampler_get_pixel_2d(ptr %samp) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 0
  %kind = load i32, ptr %f0, align 4
  %is_h = icmp eq i32 %kind, 2
  br i1 %is_h, label %halton_pix, label %check_sobol
check_sobol:
  %is_s = icmp eq i32 %kind, 3
  br i1 %is_s, label %sobol_pix, label %other_pix
sobol_pix:
  %ip = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %cfgp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 3
  %pxp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 6
  %pyp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 7
  %index = load i64, ptr %ip, align 8
  %cfg = load i32, ptr %cfgp, align 4
  %log = lshr i32 %cfg, 8
  %sc = shl i32 1, %log
  %scale = uitofp i32 %sc to float
  %px = load i32, ptr %pxp, align 4
  %py = load i32, ptr %pyp, align 4
  %rx = call float @sobol_pixel_coord(i64 %index, i32 0, float %scale, i32 %px)
  %ry = call float @sobol_pixel_coord(i64 %index, i32 1, float %scale, i32 %py)
  %s0 = insertvalue %struct.Vec2f poison, float %rx, 0
  %s1 = insertvalue %struct.Vec2f %s0, float %ry, 1
  ret %struct.Vec2f %s1
halton_pix:
  %f4 = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 4
  %hidx = load i64, ptr %f4, align 8
  %xp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 10
  %yp = getelementptr %struct.PbrtSampler, ptr %samp, i64 0, i32 11
  %sx = load i32, ptr %xp, align 4
  %sy = load i32, ptr %yp, align 4
  %sx64 = zext i32 %sx to i64
  %sy64 = zext i32 %sy to i64
  %hx = udiv i64 %hidx, %sx64
  %hy = udiv i64 %hidx, %sy64
  %ux = call float @pbrt_radical_inverse_indexed(i32 0, i64 %hx)
  %uy = call float @pbrt_radical_inverse_indexed(i32 1, i64 %hy)
  %r0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %uy, 1
  ret %struct.Vec2f %r1
other_pix:
  %r2 = tail call %struct.Vec2f @pbrt_sampler_get_2d(ptr %samp)
  ret %struct.Vec2f %r2
}

; ============================================================================
; Ray Differentials & Texture Coordinate (du/dx, dv/dx, du/dy, dv/dy) Helpers
; ============================================================================

define dso_local float @pbrt_camera_diff_scale(i32 %spp) nounwind memory(none) {
entry:
  %ok = icmp sgt i32 %spp, 1
  %sc = select i1 %ok, i32 %spp, i32 1
  %sf = sitofp i32 %sc to float
  %rt = call float @llvm.sqrt.f32(float %sf)
  %inv = fdiv float 1.0, %rt
  %gt = fcmp ogt float %inv, 0.125
  %res = select i1 %gt, float %inv, float 0.125
  ret float %res
}

; Precompute camera minimum position/direction differentials matching pbrt-v4 CameraBase::FindMinimumDifferentials
define dso_local void @pbrt_camera_find_min_diffs(ptr captures(none) %cam, ptr captures(none) %out_md) nounwind memory(read, argmem: readwrite) {
entry:
  %f1_mi = getelementptr inbounds %struct.PbrtCamera, ptr %cam, i64 0, i32 1, i32 1
  %f12 = getelementptr inbounds %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %f13 = getelementptr inbounds %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %rx_i = load i32, ptr %f12, align 4
  %ry_i = load i32, ptr %f13, align 4
  %rx_ok = icmp sgt i32 %rx_i, 0
  %ry_ok = icmp sgt i32 %ry_i, 0
  %rxc = select i1 %rx_ok, i32 %rx_i, i32 1
  %ryc = select i1 %ry_ok, i32 %ry_i, i32 1
  %rxf = sitofp i32 %rxc to float
  %ryf = sitofp i32 %ryc to float
  %ul0 = insertvalue %struct.Vec2f poison, float 0.5, 0
  %ulens = insertvalue %struct.Vec2f %ul0, float 0.5, 1
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %bpx = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %bpx_n, %next ]
  %bpy = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %bpy_n, %next ]
  %bdx = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %bdx_n, %next ]
  %bdy = phi %struct.Vec3f [ zeroinitializer, %entry ], [ %bdy_n, %next ]
  %lpx = phi float [ 0x7FF0000000000000, %entry ], [ %lpx_n, %next ]
  %lpy = phi float [ 0x7FF0000000000000, %entry ], [ %lpy_n, %next ]
  %ldx = phi float [ 0x7FF0000000000000, %entry ], [ %ldx_n, %next ]
  %ldy = phi float [ 0x7FF0000000000000, %entry ], [ %ldy_n, %next ]
  %done = icmp sge i32 %i, 512
  br i1 %done, label %store_out, label %step

step:
  %fi = sitofp i32 %i to float
  %t = fdiv float %fi, 511.0
  %px = fmul float %t, %rxf
  %py = fmul float %t, %ryf
  %pf0 = insertvalue %struct.Vec2f poison, float %px, 0
  %pf = insertvalue %struct.Vec2f %pf0, float %py, 1
  %r = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ulens, float 0.5)
  %ro = extractvalue %struct.Ray %r, 0
  %rd = extractvalue %struct.Ray %r, 1
  %aux = call %struct.PbrtRayDiff @camera_auxiliary_rays(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ulens, float 0.5, %struct.Vec3f %ro, %struct.Vec3f %rd)
  %rxo = extractvalue %struct.PbrtRayDiff %aux, 0
  %ryo = extractvalue %struct.PbrtRayDiff %aux, 1
  %rxd = extractvalue %struct.PbrtRayDiff %aux, 2
  %ryd = extractvalue %struct.PbrtRayDiff %aux, 3
  %lr = call float @pbrt_vec3_len_sq(%struct.Vec3f %rd)
  %lx = call float @pbrt_vec3_len_sq(%struct.Vec3f %rxd)
  %ly = call float @pbrt_vec3_len_sq(%struct.Vec3f %ryd)
  %has_r = fcmp ogt float %lr, 0.0
  %has_x = fcmp ogt float %lx, 0.0
  %has_y = fcmp ogt float %ly, 0.0
  %xy = and i1 %has_x, %has_y
  %valid = and i1 %has_r, %xy
  %dox1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %rxo, %struct.Vec3f %ro)
  %dox = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %f1_mi, %struct.Vec3f %dox1)
  %doy1 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ryo, %struct.Vec3f %ro)
  %doy = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %f1_mi, %struct.Vec3f %doy1)
  %rd_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %rd)
  %rxd_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %rxd)
  %ryd_n = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %ryd)
  %frm = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %rd_n)
  %zvec = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %frm, %struct.Vec3f %rd_n)
  %dxf_l0 = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %frm, %struct.Vec3f %rxd_n)
  %dxf_l = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dxf_l0)
  %dxf = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %dxf_l, %struct.Vec3f %zvec)
  %dyf_l0 = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %frm, %struct.Vec3f %ryd_n)
  %dyf_l = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dyf_l0)
  %dyf = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %dyf_l, %struct.Vec3f %zvec)

  %qlpx = call float @pbrt_vec3_len(%struct.Vec3f %dox)
  %qlpy = call float @pbrt_vec3_len(%struct.Vec3f %doy)
  %qldx = call float @pbrt_vec3_len(%struct.Vec3f %dxf)
  %qldy = call float @pbrt_vec3_len(%struct.Vec3f %dyf)

  %less_px = fcmp olt float %qlpx, %lpx
  %cpx = and i1 %valid, %less_px
  %less_py = fcmp olt float %qlpy, %lpy
  %cpy = and i1 %valid, %less_py
  %less_dx = fcmp olt float %qldx, %ldx
  %cdx = and i1 %valid, %less_dx
  %less_dy = fcmp olt float %qldy, %ldy
  %cdy = and i1 %valid, %less_dy
  %bpx_n = select i1 %cpx, %struct.Vec3f %dox, %struct.Vec3f %bpx
  %bpy_n = select i1 %cpy, %struct.Vec3f %doy, %struct.Vec3f %bpy
  %bdx_n = select i1 %cdx, %struct.Vec3f %dxf, %struct.Vec3f %bdx
  %bdy_n = select i1 %cdy, %struct.Vec3f %dyf, %struct.Vec3f %bdy
  %lpx_n = select i1 %cpx, float %qlpx, float %lpx
  %lpy_n = select i1 %cpy, float %qlpy, float %lpy
  %ldx_n = select i1 %cdx, float %qldx, float %ldx
  %ldy_n = select i1 %cdy, float %qldy, float %ldy
  br label %next

next:
  %i1 = add nuw nsw i32 %i, 1
  br label %loop

store_out:
  %o0 = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %out_md, i64 0, i32 0
  %o1 = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %out_md, i64 0, i32 1
  %o2 = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %out_md, i64 0, i32 2
  %o3 = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %out_md, i64 0, i32 3
  store %struct.Vec3f %bpx, ptr %o0, align 4
  store %struct.Vec3f %bpy, ptr %o1, align 4
  store %struct.Vec3f %bdx, ptr %o2, align 4
  store %struct.Vec3f %bdy, ptr %o3, align 4
  ret void
}

define internal float @clamp_diff_val(float %vf) nounwind memory(none) alwaysinline {
entry:
  %abs = call float @llvm.fabs.f32(float %vf)
  %fin = fcmp olt float %abs, 0x7FF0000000000000
  %c_lo = fcmp ogt float %vf, -1.0e8
  %v0 = select i1 %c_lo, float %vf, float -1.0e8
  %c_hi = fcmp olt float %v0, 1.0e8
  %v1 = select i1 %c_hi, float %v0, float 1.0e8
  %res = select i1 %fin, float %v1, float 0.0
  ret float %res
}

; Solve 2x2 least-squares normal equations for (dudx, dvdx, dudy, dvdy) matching v4 SurfaceInteraction::ComputeDifferentials
define dso_local <4 x float> @pbrt_si_uv_diffs_from_dp(ptr readonly captures(none) %si, %struct.Vec3f %dpdx, %struct.Vec3f %dpdy) nounwind memory(argmem: read) {
entry:
  %dpdu_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 5
  %dpdv_p = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 6
  %dpdu = load %struct.Vec3f, ptr %dpdu_p, align 4
  %dpdv = load %struct.Vec3f, ptr %dpdv_p, align 4

  ; Keep the reference Float rounding, including the compensated products.
  %ata00 = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dpdu)
  %ata01 = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dpdv)
  %ata11 = call float @pbrt_vec3_dot(%struct.Vec3f %dpdv, %struct.Vec3f %dpdv)
  %det = call float @pbrt_diff_of_products(float %ata00, float %ata11, float %ata01, float %ata01)
  %inv_det = fdiv float 1.0, %det
  %abs_inv = call float @llvm.fabs.f32(float %inv_det)
  %det_ok = fcmp olt float %abs_inv, 0x7FF0000000000000
  br i1 %det_ok, label %solve, label %ret0

solve:
  %atb0x = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dpdx)
  %atb1x = call float @pbrt_vec3_dot(%struct.Vec3f %dpdv, %struct.Vec3f %dpdx)
  %dudx_num = call float @pbrt_diff_of_products(float %ata11, float %atb0x, float %ata01, float %atb1x)
  %dudx_raw = fmul float %dudx_num, %inv_det
  %dudx = call float @clamp_diff_val(float %dudx_raw)
  %dvdx_num = call float @pbrt_diff_of_products(float %ata00, float %atb1x, float %ata01, float %atb0x)
  %dvdx_raw = fmul float %dvdx_num, %inv_det
  %dvdx = call float @clamp_diff_val(float %dvdx_raw)
  %atb0y = call float @pbrt_vec3_dot(%struct.Vec3f %dpdu, %struct.Vec3f %dpdy)
  %atb1y = call float @pbrt_vec3_dot(%struct.Vec3f %dpdv, %struct.Vec3f %dpdy)
  %dudy_num = call float @pbrt_diff_of_products(float %ata11, float %atb0y, float %ata01, float %atb1y)
  %dudy_raw = fmul float %dudy_num, %inv_det
  %dudy = call float @clamp_diff_val(float %dudy_raw)
  %dvdy_num = call float @pbrt_diff_of_products(float %ata00, float %atb1y, float %ata01, float %atb0y)
  %dvdy_raw = fmul float %dvdy_num, %inv_det
  %dvdy = call float @clamp_diff_val(float %dvdy_raw)
  %v0 = insertelement <4 x float> poison, float %dudx, i32 0
  %v1 = insertelement <4 x float> %v0, float %dvdx, i32 1
  %v2 = insertelement <4 x float> %v1, float %dudy, i32 2
  %v3 = insertelement <4 x float> %v2, float %dvdy, i32 3
  ret <4 x float> %v3

ret0:
  ret <4 x float> zeroinitializer
}

; CameraBase's finite-difference fallback for spherical and realistic
; cameras. Try the other side if the lens clips the first sample.
define internal { %struct.Vec3f, %struct.Vec3f } @camera_finite_offset(ptr captures(none) %cam, %struct.Vec2f %pf, %struct.Vec2f %ulens, float %utime, %struct.Vec3f %ro, %struct.Vec3f %rd, i1 %x_axis) nounwind memory(read) {
entry:
  %px = extractvalue %struct.Vec2f %pf, 0
  %py = extractvalue %struct.Vec2f %pf, 1
  br label %attempt
attempt:
  %positive = phi i1 [ true, %entry ], [ false, %reject ]
  %eps = select i1 %positive, float 0x3FA99999A0000000, float 0xBFA99999A0000000 ; +/- .05f
  %x = fadd float %px, %eps
  %y = fadd float %py, %eps
  %sx = insertvalue %struct.Vec2f %pf, float %x, 0
  %sy = insertvalue %struct.Vec2f %pf, float %y, 1
  %shift = select i1 %x_axis, %struct.Vec2f %sx, %struct.Vec2f %sy
  %r = call %struct.Ray @pbrt_camera_generate_ray(ptr %cam, %struct.Vec2f %shift, %struct.Vec2f %ulens, float %utime)
  %d = extractvalue %struct.Ray %r, 1
  %l = call float @pbrt_vec3_len_sq(%struct.Vec3f %d)
  %ok = fcmp ogt float %l, 0.0
  br i1 %ok, label %accept, label %reject
reject:
  br i1 %positive, label %attempt, label %fail
fail:
  ret { %struct.Vec3f, %struct.Vec3f } zeroinitializer
accept:
  %o = extractvalue %struct.Ray %r, 0
  %inv = fdiv float 1.0, %eps
  %do = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %o, %struct.Vec3f %ro)
  %dd = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %d, %struct.Vec3f %rd)
  %dos = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %do, float %inv)
  %dds = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dd, float %inv)
  %oo = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %dos)
  %od = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %rd, %struct.Vec3f %dds)
  %a = insertvalue { %struct.Vec3f, %struct.Vec3f } poison, %struct.Vec3f %oo, 0
  %b = insertvalue { %struct.Vec3f, %struct.Vec3f } %a, %struct.Vec3f %od, 1
  ret { %struct.Vec3f, %struct.Vec3f } %b
}

; Unscaled differentials shared by the 512-point minimum search and
; primary camera rays. Projective cameras use full pixel offsets.
define internal %struct.PbrtRayDiff @camera_auxiliary_rays(ptr captures(none) %cam, %struct.Vec2f %pf, %struct.Vec2f %ulens, float %utime, %struct.Vec3f %ro, %struct.Vec3f %rd) nounwind memory(read) {
entry:
  %kind = load i32, ptr %cam, align 4
  %projective = icmp ult i32 %kind, 2
  br i1 %projective, label %pixel, label %finite
pixel:
  ; Orthographic rays still move on the raster. Perspective offsets are
  ; applied in camera space before lens focusing and the world transform.
  %ortho = icmp eq i32 %kind, 1
  %px = extractvalue %struct.Vec2f %pf, 0
  %py = extractvalue %struct.Vec2f %pf, 1
  %pxs = fadd float %px, 1.0
  %pys = fadd float %py, 1.0
  %ox = insertvalue %struct.Vec2f %pf, float %pxs, 0
  %oy = insertvalue %struct.Vec2f %pf, float %pys, 1
  %pfx = select i1 %ortho, %struct.Vec2f %ox, %struct.Vec2f %pf
  %pfy = select i1 %ortho, %struct.Vec2f %oy, %struct.Vec2f %pf
  %rx = call %struct.Ray @camera_ray_at_offset(ptr %cam, %struct.Vec2f %pfx, %struct.Vec2f %ulens, float %utime, i32 1)
  %ry = call %struct.Ray @camera_ray_at_offset(ptr %cam, %struct.Vec2f %pfy, %struct.Vec2f %ulens, float %utime, i32 2)
  %xo = extractvalue %struct.Ray %rx, 0
  %yo = extractvalue %struct.Ray %ry, 0
  %xd = extractvalue %struct.Ray %rx, 1
  %yd = extractvalue %struct.Ray %ry, 1
  br label %done
finite:
  %fx = call { %struct.Vec3f, %struct.Vec3f } @camera_finite_offset(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ulens, float %utime, %struct.Vec3f %ro, %struct.Vec3f %rd, i1 true)
  %fy = call { %struct.Vec3f, %struct.Vec3f } @camera_finite_offset(ptr %cam, %struct.Vec2f %pf, %struct.Vec2f %ulens, float %utime, %struct.Vec3f %ro, %struct.Vec3f %rd, i1 false)
  %fxo = extractvalue { %struct.Vec3f, %struct.Vec3f } %fx, 0
  %fyo = extractvalue { %struct.Vec3f, %struct.Vec3f } %fy, 0
  %fxd = extractvalue { %struct.Vec3f, %struct.Vec3f } %fx, 1
  %fyd = extractvalue { %struct.Vec3f, %struct.Vec3f } %fy, 1
  br label %done
done:
  %rxo = phi %struct.Vec3f [ %xo, %pixel ], [ %fxo, %finite ]
  %ryo = phi %struct.Vec3f [ %yo, %pixel ], [ %fyo, %finite ]
  %rxd = phi %struct.Vec3f [ %xd, %pixel ], [ %fxd, %finite ]
  %ryd = phi %struct.Vec3f [ %yd, %pixel ], [ %fyd, %finite ]
  %v0 = insertvalue %struct.PbrtRayDiff poison, %struct.Vec3f %rxo, 0
  %v1 = insertvalue %struct.PbrtRayDiff %v0, %struct.Vec3f %ryo, 1
  %v2 = insertvalue %struct.PbrtRayDiff %v1, %struct.Vec3f %rxd, 2
  %v3 = insertvalue %struct.PbrtRayDiff %v2, %struct.Vec3f %ryd, 3
  ret %struct.PbrtRayDiff %v3
}

; Scale after constructing the full one-pixel auxiliary rays.
define dso_local void @pbrt_camera_ray_diffs(ptr captures(none) %cam, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, float %diff_scale, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr noalias captures(none) %diff) nounwind memory(read, argmem: readwrite) {
entry:
  %aux = call %struct.PbrtRayDiff @camera_auxiliary_rays(ptr %cam, %struct.Vec2f %pfilm, %struct.Vec2f %ulens, float %utime, %struct.Vec3f %ro, %struct.Vec3f %rd)
  %rxo0 = extractvalue %struct.PbrtRayDiff %aux, 0
  %ryo0 = extractvalue %struct.PbrtRayDiff %aux, 1
  %rxd0 = extractvalue %struct.PbrtRayDiff %aux, 2
  %ryd0 = extractvalue %struct.PbrtRayDiff %aux, 3
  %lx = call float @pbrt_vec3_len_sq(%struct.Vec3f %rxd0)
  %ly = call float @pbrt_vec3_len_sq(%struct.Vec3f %ryd0)
  %has_x = fcmp ogt float %lx, 0.0
  %has_y = fcmp ogt float %ly, 0.0
  %both = and i1 %has_x, %has_y
  br i1 %both, label %scale, label %missing
missing:
  ; Force tangent-plane projection to take the camera fallback.
  store %struct.PbrtRayDiff zeroinitializer, ptr %diff, align 4
  ret void
scale:
  %dox = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %rxo0, %struct.Vec3f %ro)
  %doxs = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dox, float %diff_scale)
  %rxo = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %doxs)

  %ddx = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %rxd0, %struct.Vec3f %rd)
  %ddxs = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ddx, float %diff_scale)
  %rxd = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %rd, %struct.Vec3f %ddxs)

  %doy = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ryo0, %struct.Vec3f %ro)
  %doys = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %doy, float %diff_scale)
  %ryo = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %doys)

  %ddy = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ryd0, %struct.Vec3f %rd)
  %ddys = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ddy, float %diff_scale)
  %ryd = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %rd, %struct.Vec3f %ddys)

  %v0 = insertvalue %struct.PbrtRayDiff poison, %struct.Vec3f %rxo, 0
  %v1 = insertvalue %struct.PbrtRayDiff %v0, %struct.Vec3f %ryo, 1
  %v2 = insertvalue %struct.PbrtRayDiff %v1, %struct.Vec3f %rxd, 2
  %v3 = insertvalue %struct.PbrtRayDiff %v2, %struct.Vec3f %ryd, 3
  store %struct.PbrtRayDiff %v3, ptr %diff, align 4
  ret void
}

; Project the auxiliary rays onto the geometric tangent plane. The returned
; UVs drive texture filtering and normal derivatives; p + dp becomes the new
; origin at a specular bounce. A parallel ray needs the camera fallback.
define internal %struct.TextureDiffs @texture_diffs(ptr captures(none) %si, %struct.Vec3f %dx, %struct.Vec3f %dy) nounwind memory(argmem: read) {
entry:
  %uv = call <4 x float> @pbrt_si_uv_diffs_from_dp(ptr %si, %struct.Vec3f %dx, %struct.Vec3f %dy)
  %a = insertvalue %struct.TextureDiffs poison, <4 x float> %uv, 0
  %b = insertvalue %struct.TextureDiffs %a, %struct.Vec3f %dx, 1
  %c = insertvalue %struct.TextureDiffs %b, %struct.Vec3f %dy, 2
  ret %struct.TextureDiffs %c
}

define dso_local { %struct.TextureDiffs, i1 } @pbrt_project_ray_diffs(ptr captures(none) %si, ptr noalias captures(none) %diff) nounwind memory(argmem: readwrite) {
entry:
  %r = load %struct.PbrtRayDiff, ptr %diff, align 4
  %rxo = extractvalue %struct.PbrtRayDiff %r, 0
  %ryo = extractvalue %struct.PbrtRayDiff %r, 1
  %rxd = extractvalue %struct.PbrtRayDiff %r, 2
  %ryd = extractvalue %struct.PbrtRayDiff %r, 3
  %p = load %struct.Vec3f, ptr %si, align 4
  %np = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %n = load %struct.Vec3f, ptr %np, align 4
  %dnx = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %rxd)
  %dny = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %ryd)
  %okx = fcmp one float %dnx, 0.0
  %oky = fcmp one float %dny, 0.0
  %ok = and i1 %okx, %oky
  br i1 %ok, label %hit_plane, label %ret0

hit_plane:
  %d = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %p)
  %nrxo = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %rxo)
  %nryo = call float @pbrt_vec3_dot(%struct.Vec3f %n, %struct.Vec3f %ryo)
  %numx = fsub float %d, %nrxo
  %numy = fsub float %d, %nryo
  %tx = fdiv float %numx, %dnx
  %ty = fdiv float %numy, %dny
  %sx = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rxd, float %tx)
  %px_h = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %rxo, %struct.Vec3f %sx)
  %dpdx = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %px_h, %struct.Vec3f %p)
  %sy = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ryd, float %ty)
  %py_h = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ryo, %struct.Vec3f %sy)
  %dpdy = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %py_h, %struct.Vec3f %p)
  %foot = call %struct.TextureDiffs @texture_diffs(ptr %si, %struct.Vec3f %dpdx, %struct.Vec3f %dpdy)
  %ox = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %dpdx)
  %oy = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %dpdy)
  %oyp = getelementptr %struct.PbrtRayDiff, ptr %diff, i64 0, i32 1
  store %struct.Vec3f %ox, ptr %diff, align 4
  store %struct.Vec3f %oy, ptr %oyp, align 4
  %res0 = insertvalue { %struct.TextureDiffs, i1 } poison, %struct.TextureDiffs %foot, 0
  %res = insertvalue { %struct.TextureDiffs, i1 } %res0, i1 true, 1
  ret { %struct.TextureDiffs, i1 } %res
ret0:
  ret { %struct.TextureDiffs, i1 } zeroinitializer
}

declare %struct.Frame @pbrt_rotate_from_to_rows(%struct.Vec3f, %struct.Vec3f) nounwind memory(none)

; Approximate UV and render-space position differentials matching v4 CameraBase::Approximate_dp_dxy
define internal %struct.TextureDiffs @si_approx(ptr captures(none) %cam, ptr captures(none) %md, float %diff_scale, ptr captures(none) %si, ptr captures(none) %outputs) nounwind {
entry:
  %m_wfc = getelementptr inbounds %struct.PbrtCamera, ptr %cam, i64 0, i32 1, i32 0
  %mi_cfw = getelementptr inbounds %struct.PbrtCamera, ptr %cam, i64 0, i32 1, i32 1
  %p = load %struct.Vec3f, ptr %si, align 4
  %np = getelementptr inbounds %struct.SurfaceInteraction, ptr %si, i64 0, i32 3
  %n = load %struct.Vec3f, ptr %np, align 4

  %pcam = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %mi_cfw, %struct.Vec3f %p)
  %pl2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %pcam)
  %pl_ok = fcmp ogt float %pl2, 0.0
  br i1 %pl_ok, label %do_approx, label %ret0

do_approx:
  %pdir = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %pcam)
  ; CameraFromRender(n) applies the inverse transpose, without normalization.
  %r0p = getelementptr inbounds %struct.SquareMatrix4, ptr %m_wfc, i64 0, i32 0, i64 0
  %r1p = getelementptr inbounds %struct.SquareMatrix4, ptr %m_wfc, i64 0, i32 0, i64 1
  %r2p = getelementptr inbounds %struct.SquareMatrix4, ptr %m_wfc, i64 0, i32 0, i64 2
  %r0 = load <4 x float>, ptr %r0p, align 16
  %r1 = load <4 x float>, ptr %r1p, align 16
  %r2 = load <4 x float>, ptr %r2p, align 16
  %nx = extractvalue %struct.Vec3f %n, 0
  %ny = extractvalue %struct.Vec3f %n, 1
  %nz = extractvalue %struct.Vec3f %n, 2
  %vx0 = insertelement <4 x float> poison, float %nx, i32 0
  %vx = shufflevector <4 x float> %vx0, <4 x float> poison, <4 x i32> zeroinitializer
  %vy0 = insertelement <4 x float> poison, float %ny, i32 0
  %vy = shufflevector <4 x float> %vy0, <4 x float> poison, <4 x i32> zeroinitializer
  %vz0 = insertelement <4 x float> poison, float %nz, i32 0
  %vz = shufflevector <4 x float> %vz0, <4 x float> poison, <4 x i32> zeroinitializer
  %nc0 = fmul <4 x float> %r0, %vx
  %nc1 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %r1, <4 x float> %vy, <4 x float> %nc0)
  %nc2 = call <4 x float> @llvm.fmuladd.v4f32(<4 x float> %r2, <4 x float> %vz, <4 x float> %nc1)
  %ncx = extractelement <4 x float> %nc2, i32 0
  %ncy = extractelement <4 x float> %nc2, i32 1
  %ncz = extractelement <4 x float> %nc2, i32 2
  %ncam = call %struct.Vec3f @pbrt_vec3_make(float %ncx, float %ncy, float %ncz)
  %frm = call %struct.Frame @pbrt_rotate_from_to_rows(%struct.Vec3f %pdir, %struct.Vec3f {float 0.0, float 0.0, float 1.0})
  %pdz = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %frm, %struct.Vec3f %pcam)
  %pdz_z = extractvalue %struct.Vec3f %pdz, 2
  %ndz = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %frm, %struct.Vec3f %ncam)
  %ndz_z = extractvalue %struct.Vec3f %ndz, 2
  %d = fmul float %ndz_z, %pdz_z

  %mpx_p = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %md, i64 0, i32 0
  %mpy_p = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %md, i64 0, i32 1
  %mdx_p = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %md, i64 0, i32 2
  %mdy_p = getelementptr inbounds %struct.PbrtCamMinDiff, ptr %md, i64 0, i32 3
  %mpx = load %struct.Vec3f, ptr %mpx_p, align 4
  %mpy = load %struct.Vec3f, ptr %mpy_p, align 4
  %mdx = load %struct.Vec3f, ptr %mdx_p, align 4
  %mdy = load %struct.Vec3f, ptr %mdy_p, align 4
  %zv = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %xdir = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %zv, %struct.Vec3f %mdx)
  %ydir = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %zv, %struct.Vec3f %mdy)

  %dnx = call float @pbrt_vec3_dot(%struct.Vec3f %ndz, %struct.Vec3f %xdir)
  %dny = call float @pbrt_vec3_dot(%struct.Vec3f %ndz, %struct.Vec3f %ydir)
  %adnx = call float @llvm.fabs.f32(float %dnx)
  %adny = call float @llvm.fabs.f32(float %dny)
  %okx = fcmp ogt float %adnx, 0.0
  %oky = fcmp ogt float %adny, 0.0
  %ok = and i1 %okx, %oky
  br i1 %ok, label %calc_dp, label %ret0

calc_dp:
  %nmpx = call float @pbrt_vec3_dot(%struct.Vec3f %ndz, %struct.Vec3f %mpx)
  %nmpy = call float @pbrt_vec3_dot(%struct.Vec3f %ndz, %struct.Vec3f %mpy)
  %numx = fsub float %d, %nmpx
  %numy = fsub float %d, %nmpy
  %tx = fdiv float %numx, %dnx
  %ty = fdiv float %numy, %dny
  %xs = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %xdir, float %tx)
  %px_dz = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %mpx, %struct.Vec3f %xs)
  %dpdx_dz = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %px_dz, %struct.Vec3f %pdz)
  %ys = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %ydir, float %ty)
  %py_dz = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %mpy, %struct.Vec3f %ys)
  %dpdy_dz = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %py_dz, %struct.Vec3f %pdz)

  %dpdx_c = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %frm, %struct.Vec3f %dpdx_dz)
  %dpdy_c = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %frm, %struct.Vec3f %dpdy_dz)
  %dpdx_w = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_wfc, %struct.Vec3f %dpdx_c)
  %dpdy_w = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_wfc, %struct.Vec3f %dpdy_c)
  %dpdx = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdx_w, float %diff_scale)
  %dpdy = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %dpdy_w, float %diff_scale)
  %want_dp = icmp ne ptr %outputs, null
  br i1 %want_dp, label %save_dp, label %compute_uv
save_dp:
  %origin_x = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %dpdx)
  %origin_y = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %p, %struct.Vec3f %dpdy)
  %origin_y_p = getelementptr %struct.Vec3f, ptr %outputs, i64 1
  store %struct.Vec3f %origin_x, ptr %outputs, align 4
  store %struct.Vec3f %origin_y, ptr %origin_y_p, align 4
  br label %compute_uv
compute_uv:
  %foot = call %struct.TextureDiffs @texture_diffs(ptr %si, %struct.Vec3f %dpdx, %struct.Vec3f %dpdy)
  ret %struct.TextureDiffs %foot

ret0:
  ret %struct.TextureDiffs zeroinitializer
}

define dso_local %struct.TextureDiffs @pbrt_si_texture_diffs_approx(ptr %cam, ptr %md, float %scale, ptr %si) nounwind memory(read) {
entry:
  %r = call %struct.TextureDiffs @si_approx(ptr %cam, ptr %md, float %scale, ptr %si, ptr null)
  ret %struct.TextureDiffs %r
}

define dso_local void @pbrt_si_position_diffs(ptr %cam, ptr %md, float %scale, ptr %si, ptr %origins) nounwind {
entry:
  %p = load %struct.Vec3f, ptr %si, align 4
  %yp = getelementptr %struct.Vec3f, ptr %origins, i64 1
  store %struct.Vec3f %p, ptr %origins, align 4
  store %struct.Vec3f %p, ptr %yp, align 4
  %ignore = call %struct.TextureDiffs @si_approx(ptr %cam, ptr %md, float %scale, ptr %si, ptr %origins)
  ret void
}

declare i32 @llvm.umin.i32(i32, i32)
