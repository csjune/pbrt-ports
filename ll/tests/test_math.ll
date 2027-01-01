; tests/test_math.ll -- Comprehensive unit & parity tests for Phase 2 math, geometry,
; sampling, low-discrepancy LUTs, spectrum, RGB2Spec roundtrip, and scattering.

%struct.Interval = type { float, float }
%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }
%struct.Bounds3f = type { %struct.Vec3f, %struct.Vec3f }
%struct.SquareMatrix3 = type { [9 x float] }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
%struct.SampledWavelengths = type { <4 x float>, <4 x float> }
%struct.RGBSigmoidPoly = type { float, float, float }
%struct.RGBColorSpace = type {
  %struct.Vec2f, %struct.Vec2f, %struct.Vec2f, %struct.Vec2f,
  %struct.SquareMatrix3, %struct.SquareMatrix3,
  ptr, ptr
}
%struct.TrowbridgeReitz = type { float, float }

declare void @lml_test_record(ptr, i32)
declare void @test_cpu_math()

@g_tm_name = internal global ptr null, align 8
@g_tm_ok = internal global i32 1, align 4

define internal void @lml_test_begin(ptr %name) nounwind {
entry:
  store ptr %name, ptr @g_tm_name, align 8
  store i32 1, ptr @g_tm_ok, align 4
  ret void
}

define internal void @lml_test_assert_true(i32 %cond, ptr %msg) nounwind {
entry:
  %z = icmp eq i32 %cond, 0
  br i1 %z, label %fail, label %ok
fail:
  store i32 0, ptr @g_tm_ok, align 4
  ret void
ok:
  ret void
}

define internal void @lml_test_assert_eq_i64(i64 %a, i64 %b, ptr %msg) nounwind {
entry:
  %eq = icmp eq i64 %a, %b
  %ci = zext i1 %eq to i32
  call void @lml_test_assert_true(i32 %ci, ptr %msg)
  ret void
}

define internal void @lml_test_end() nounwind {
entry:
  %nm = load ptr, ptr @g_tm_name, align 8
  %ok = load i32, ptr @g_tm_ok, align 4
  call void @lml_test_record(ptr %nm, i32 %ok)
  ret void
}

declare float @llvm.fabs.f32(float)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare float @lml_half_to_f32(i16)
declare i16 @lml_f32_to_half(float)
declare float @lml_next_float_up(float)
declare float @lml_next_float_down(float)
declare float @pbrt_add_then_next_up(float, float) memory(none)
declare float @pbrt_add_then_next_down(float, float) memory(none)
declare float @pbrt_sub_then_next_up(float, float) memory(none)
declare float @pbrt_sub_then_next_down(float, float) memory(none)
declare float @pbrt_mul_then_next_up(float, float) memory(none)
declare float @pbrt_mul_then_next_down(float, float) memory(none)
declare float @pbrt_div_then_next_up(float, float) memory(none)
declare float @pbrt_div_then_next_down(float, float) memory(none)
declare float @pbrt_safe_asinf(float) memory(none)
declare %struct.Vec3f @pbrt_swl_to_xyz_unscaled(<4 x float>, %struct.SampledWavelengths) memory(read)
declare %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb(float) memory(read)
declare %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb_unnorm(float) memory(read)
declare %struct.Vec3f @pbrt_spectrum_pairs_to_rgb_unnorm(ptr, i32) memory(read)
declare float @pbrt_clampf(float, float, float)
declare i32 @pbrt_find_interval_f32(ptr, i32, float)
declare float @pbrt_diff_of_products(float, float, float, float)
declare i32 @pbrt_quadratic(float, float, float, ptr, ptr)
declare %struct.Interval @pbrt_interval_from_err(float, float)
declare %struct.Interval @pbrt_interval_add(%struct.Interval, %struct.Interval)
declare %struct.Interval @pbrt_interval_mul(%struct.Interval, %struct.Interval)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare float @pbrt_lerp(float, float, float) nounwind memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f)
declare %struct.Vec3f @pbrt_bsdf_to_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_bsdf_from_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_abs_dot_normal(%struct.Vec3f, %struct.Vec3f)
declare %struct.Frame @pbrt_shading_frame(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_to_local(%struct.Frame, %struct.Vec3f)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f)
declare i32 @pbrt_octahedral_encode(%struct.Vec3f)
declare %struct.Vec3f @pbrt_octahedral_decode(i32)
declare %struct.Bounds3f @pbrt_bounds3_empty()
declare %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f, %struct.Vec3f)
declare float @pbrt_bounds3_surface_area(%struct.Bounds3f)
declare i32 @pbrt_bounds3_intersects_ray(ptr, %struct.Vec3f, %struct.Vec3f, float, i32)

declare void @pbrt_mat3_mul(ptr, ptr, ptr)
declare i32 @pbrt_mat3_invert(ptr, ptr)
declare %struct.Vec3f @pbrt_mat3_mul_vec3(ptr, %struct.Vec3f)
declare void @pbrt_mat4_identity(ptr)
declare void @pbrt_mat4_mul(ptr, ptr, ptr)
declare i32 @pbrt_mat4_invert(ptr, ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare void @pbrt_xform_rotate_deg(float, %struct.Vec3f, ptr)
declare void @pbrt_xform_mul(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr, %struct.Vec3f)
declare void @pbrt_xform_look_at(%struct.Vec3f, %struct.Vec3f, %struct.Vec3f, ptr)
declare %struct.Vec3f @pbrt_xform_apply_normal(ptr, %struct.Vec3f)

declare float @pbrt_balance_heuristic(i32, float, i32, float)
declare float @pbrt_power_heuristic(i32, float, i32, float)
declare float @pbrt_uniform_cone_pdf(float)
declare float @pbrt_linear_pdf(float, float, float)
declare float @pbrt_sample_linear(float, float, float)
declare float @pbrt_invert_linear_sample(float, float, float)
declare float @pbrt_bilinear_pdf(%struct.Vec2f, ptr)
declare %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f, ptr)
declare %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f, ptr)
declare %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f)
declare %struct.Vec2f @pbrt_sample_uniform_disk_polar(%struct.Vec2f)
declare float @pbrt_cosine_hemisphere_pdf(float)
declare %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f)
declare %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f)
declare i32 @pbrt_pc1d_init(ptr, ptr, i32, float, float)
declare void @pbrt_pc1d_free(ptr)
declare float @pbrt_pc1d_sample(ptr, float, ptr, ptr)
declare float @pbrt_radical_inverse_indexed(i32, i64)
declare i32 @pbrt_fast_owen_scramble(i32, i32)
declare float @pbrt_sobol_sample(i64, i32, i32, i32)
declare <8 x float> @pbrt_sobol_sample_block8(i64, i32, <8 x i32>, i32)
declare <8 x float> @pbrt_sobol_sample_block8_seed0(i64, i32)
declare i64 @lml_hash_u64(i64, i64)
declare %struct.Vec2f @pbrt_get_pmj02bn_sample(i32, i32)
declare float @pbrt_bluenoise_unorm_f32(i32, i32, i32)
declare i64 @pbrt_encode_morton2(i32, i32)

declare float @pbrt_perlin_noise3(float, float, float)
declare %struct.Vec3f @pbrt_eval_cubic_bezier(ptr, float, ptr)

declare float @pbrt_blackbody(float, float)
declare float @pbrt_blackbody_normalized(float, float)
declare <4 x float> @pbrt_blackbody_normalized4(<4 x float>, float)
declare float @pbrt_fast_exp(float)
declare <4 x float> @pbrt_fast_exp4(<4 x float>)
declare float @pbrt_piecewise_linear_eval(ptr, i32, float)
declare ptr @pbrt_find_named_spectrum(ptr, ptr, ptr)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
declare float @pbrt_spec_avg(<4 x float>) nounwind memory(none)
declare float @pbrt_sample_visible_wavelength(float)
declare float @pbrt_visible_wavelength_pdf(float)
declare %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths)
declare %struct.Vec3f @pbrt_swl_to_xyz(<4 x float>, %struct.SampledWavelengths)
declare <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly, <4 x float>)
declare %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr, %struct.Vec3f)
declare float @lml_srgb_to_linear(float)
declare float @lml_linear_to_srgb(float)
declare void @pbrt_colorspace_init_builtins()
declare ptr @pbrt_colorspace_srgb()
declare ptr @pbrt_colorspace_get_named(ptr)

declare %struct.Vec3f @pbrt_reflect(%struct.Vec3f, %struct.Vec3f)
declare i32 @pbrt_refract(%struct.Vec3f, %struct.Vec3f, float, ptr, ptr)
declare float @pbrt_fresnel_dielectric(float, float)
declare float @pbrt_fresnel_complex(float, float, float)
declare <4 x float> @pbrt_fresnel_complex4(float, <4 x float>, <4 x float>)
declare float @pbrt_tr_d_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f)
declare float @pbrt_tr_d(%struct.TrowbridgeReitz, %struct.Vec3f)
declare float @pbrt_tr_g(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec2f)
declare float @pbrt_hg_p(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)

@g_spec_CIE_X = external constant [471 x float]
@g_spec_CIE_Y = external constant [471 x float]
@g_spec_CIE_Z = external constant [471 x float]

@inverse_cancellation = private unnamed_addr constant %struct.SquareMatrix4 { [4 x <4 x float>] [
    <4 x float> <float 1.0, float 0.0, float f0x5D800000, float f0xDD800000>,
    <4 x float> <float 0.0, float 1.0, float 0.0, float 0.0>,
    <4 x float> <float 0.0, float 0.0, float 1.0, float 0.0>,
    <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>
  ] }, align 32

@n_t1 = private unnamed_addr constant [25 x i8] c"math/half_and_float_bits\00", align 1
@n_t2 = private unnamed_addr constant [25 x i8] c"math/vec3_frame_octahedr\00", align 1
@n_t3 = private unnamed_addr constant [28 x i8] c"math/bounds3_intersects_ray\00", align 1
@n_t4 = private unnamed_addr constant [26 x i8] c"math/matrix_and_transform\00", align 1
@n_t5 = private unnamed_addr constant [23 x i8] c"math/sampling_and_pc1d\00", align 1
@n_t6 = private unnamed_addr constant [28 x i8] c"math/lowdiscrepancy_and_lut\00", align 1
@n_t7 = private unnamed_addr constant [22 x i8] c"math/noise_and_bezier\00", align 1
@n_t8 = private unnamed_addr constant [29 x i8] c"math/spectrum_blackbody_srgb\00", align 1
@n_t9 = private unnamed_addr constant [24 x i8] c"math/rgb2spec_roundtrip\00", align 1
@n_tr_bounce = private unnamed_addr constant [28 x i8] c"math/rough_conductor_bounce\00", align 1
@n_t10 = private unnamed_addr constant [25 x i8] c"math/scattering_tr_hg_ok\00", align 1
@n_t11 = private unnamed_addr constant [29 x i8] c"math/edge_nan_clamp_mat_quad\00", align 1
@n_t12 = private unnamed_addr constant [29 x i8] c"math/edge_ld_hg_spec_heurist\00", align 1
@n_t13 = private unnamed_addr constant [29 x i8] c"math/linear_bilinear_zero_wt\00", align 1
@n_t14 = private unnamed_addr constant [27 x i8] c"math/sobol_simd8_bit_exact\00", align 1

@m_ok = private unnamed_addr constant [11 x i8] c"math check\00", align 1
@s_d65 = private unnamed_addr constant [13 x i8] c"stdillum-D65\00", align 1
@s_p3 = private unnamed_addr constant [7 x i8] c"dci-p3\00", align 1

define internal i32 @near_f32(float %a, float %b, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %tol
  %r = zext i1 %ok to i32
  ret i32 %r
}

; ============================================================================
; 1. Half, NextFloat, DiffOfProducts, Quadratic, Interval
; ============================================================================
define internal void @t_float_bits() nounwind {
entry:
  %t0 = alloca float, align 4
  %t1 = alloca float, align 4
  call void @lml_test_begin(ptr @n_t1)

  ; Half roundtrip for -2.5, 1.0, 0.0, subnormal 2^-16
  %h1 = call i16 @lml_f32_to_half(float -2.5)
  %f1 = call float @lml_half_to_f32(i16 %h1)
  %ok1 = call i32 @near_f32(float %f1, float -2.5, float 0.0)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  %h2 = call i16 @lml_f32_to_half(float f0x37800000) ; 2^-16 subnormal in f16
  %f2 = call float @lml_half_to_f32(i16 %h2)
  %ok2 = call i32 @near_f32(float %f2, float f0x37800000, float 0.0)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  ; NextFloatUp / NextFloatDown around 1.0 and 0.0
  %u1 = call float @lml_next_float_up(float 1.0)
  %d1 = call float @lml_next_float_down(float %u1)
  %ok3 = call i32 @near_f32(float %d1, float 1.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok3, ptr @m_ok)
  %gt1 = fcmp ogt float %u1, 1.0
  %gt1_i = zext i1 %gt1 to i32
  call void @lml_test_assert_true(i32 %gt1_i, ptr @m_ok)

  ; DiffOfProducts: 3*7 - 4*5 = 1
  %dop = call float @pbrt_diff_of_products(float 3.0, float 7.0, float 4.0, float 5.0)
  %ok4 = call i32 @near_f32(float %dop, float 1.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok4, ptr @m_ok)

  ; Quadratic: x^2 - 5x + 6 = 0 -> roots 2, 3
  %qok = call i32 @pbrt_quadratic(float 1.0, float -5.0, float 6.0, ptr %t0, ptr %t1)
  call void @lml_test_assert_true(i32 %qok, ptr @m_ok)
  %r0 = load float, ptr %t0, align 4
  %r1 = load float, ptr %t1, align 4
  %ok5 = call i32 @near_f32(float %r0, float 2.0, float f0x358637BD)
  %ok6 = call i32 @near_f32(float %r1, float 3.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok5, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok6, ptr @m_ok)

  ; Interval: [1.5, 2.5] * [2.0, 4.0] contains 3.0..10.0
  %ia = call %struct.Interval @pbrt_interval_from_err(float 2.0, float 0.5)
  %ib = call %struct.Interval @pbrt_interval_from_err(float 3.0, float 1.0)
  %im = call %struct.Interval @pbrt_interval_mul(%struct.Interval %ia, %struct.Interval %ib)
  %ilo = extractvalue %struct.Interval %im, 0
  %ihi = extractvalue %struct.Interval %im, 1
  %ok7 = fcmp ole float %ilo, 3.0
  %ok8 = fcmp oge float %ihi, 10.0
  %ok78 = and i1 %ok7, %ok8
  %ok78i = zext i1 %ok78 to i32
  call void @lml_test_assert_true(i32 %ok78i, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 2. Vec3f, Frame, OctahedralVector
; ============================================================================
define internal void @t_vec_frame_oct() nounwind {
entry:
  call void @lml_test_begin(ptr @n_t2)

  ; The monotone library lerp rounds up one ULP for these binary32 inputs.
  %t = fadd float 0.0, f0x3DCCCCCD
  %one_minus = fsub float 1.0, %t
  %left = fmul float %one_minus, %t
  %right = fmul float %t, f0x3F666666
  %expected = fadd float %left, %right
  %interp = call float @pbrt_lerp(float %t, float %t, float f0x3F666666)
  %exact = fcmp oeq float %interp, %expected
  %exact_i = zext i1 %exact to i32
  call void @lml_test_assert_true(i32 %exact_i, ptr @m_ok)
  ; Rounded products cancel; contracting the second product leaves a residue.
  %product = fmul float %t, %t
  %neg_product = fneg float %product
  %da = call %struct.Vec3f @pbrt_vec3_make(float %neg_product, float %t, float 0.0)
  %db = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float %t, float 0.0)
  %cancel = call float @pbrt_vec3_dot(%struct.Vec3f %da, %struct.Vec3f %db)
  %cancel_ok = fcmp oeq float %cancel, 0.0
  %cancel_i = zext i1 %cancel_ok to i32
  call void @lml_test_assert_true(i32 %cancel_i, ptr @m_ok)

  ; Rounded vector products cancel. The compensated normal dot is -ulp(1)^2.
  %hi = call float @lml_next_float_up(float 1.0)
  %lo = fsub float 2.0, %hi
  %gn = call %struct.Vec3f @pbrt_vec3_make(float %hi, float 1.0, float 0.0)
  %ref = call %struct.Vec3f @pbrt_vec3_make(float %lo, float -1.0, float 0.0)
  %plain = call float @pbrt_vec3_dot(%struct.Vec3f %gn, %struct.Vec3f %ref)
  %ff = call %struct.Vec3f @pbrt_vec3_face_forward(%struct.Vec3f %gn, %struct.Vec3f %ref)
  %ff_y = extractvalue %struct.Vec3f %ff, 1
  %plain_zero = fcmp oeq float %plain, 0.0
  %flipped = fcmp oeq float %ff_y, -1.0
  %sign_ok = and i1 %plain_zero, %flipped
  %sign_i = zext i1 %sign_ok to i32
  call void @lml_test_assert_true(i32 %sign_i, ptr @m_ok)

  %z0 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 2.0, float 3.0)
  %z = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %z0)
  %fr = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %z)
  %v0 = call %struct.Vec3f @pbrt_vec3_make(float -0.5, float 0.25, float 0.75)
  %v = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v0)
  %vl = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %v)
  %vw = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %vl)

  %d = call float @pbrt_vec3_dot(%struct.Vec3f %v, %struct.Vec3f %vw)
  %ok1 = call i32 @near_f32(float %d, float 1.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; FP32 direction recorded at the v4 CPU LayeredBxDF::Sample_f seed.
  %n = call %struct.Vec3f @pbrt_vec3_make(float f0x3F3E3CE9, float f0xBECA1018, float f0xBF0A5740)
  %du = call %struct.Vec3f @pbrt_vec3_make(float f0x3FFDEB70, float f0x406F0F5E, float 0.0)
  %sf = call %struct.Frame @pbrt_shading_frame(%struct.Vec3f %du, %struct.Vec3f %n)
  %wo = call %struct.Vec3f @pbrt_vec3_make(float f0xBE5B38DC, float f0x3E5F796D, float f0xBF73BE6C)
  %local = call %struct.Vec3f @pbrt_bsdf_to_local(%struct.Frame %sf, %struct.Vec3f %wo)
  %lx = extractvalue %struct.Vec3f %local, 0
  %ly = extractvalue %struct.Vec3f %local, 1
  %lz = extractvalue %struct.Vec3f %local, 2
  %xok = fcmp oeq float %lx, f0x3DBD16A2
  %yok = fcmp oeq float %ly, f0xBF75680F
  %zok = fcmp oeq float %lz, f0x3E89E24D
  %xyok = and i1 %xok, %yok
  %xyzok = and i1 %xyok, %zok
  %allok = zext i1 %xyzok to i32
  call void @lml_test_assert_true(i32 %allok, ptr @m_ok)

  ; Second interface of a glass sphere, from the CPU Path trace.
  %glass_n = call %struct.Vec3f @pbrt_vec3_make(float f0x3CF567DB, float f0xBEF9D548, float f0x3F5F529F)
  %glass_du = call %struct.Vec3f @pbrt_vec3_make(float f0x401CF98C, float f0x3E1A3165, float f0x00000000)
  %glass_frame = call %struct.Frame @pbrt_shading_frame(%struct.Vec3f %glass_du, %struct.Vec3f %glass_n)
  %glass_local = call %struct.Vec3f @pbrt_vec3_make(float f0x3E6EC527, float f0x3F77BBD7, float f0x3DC41780)
  %glass_world = call %struct.Vec3f @pbrt_bsdf_from_local(%struct.Frame %glass_frame, %struct.Vec3f %glass_local)
  %gw0 = extractvalue %struct.Vec3f %glass_world, 0
  %ge0 = fcmp oeq float %gw0, f0x3E3C49B0
  %gi0 = zext i1 %ge0 to i32
  call void @lml_test_assert_true(i32 %gi0, ptr @m_ok)
  %gw1 = extractvalue %struct.Vec3f %glass_world, 1
  %ge1 = fcmp oeq float %gw1, f0x3F4F671C
  %gi1 = zext i1 %ge1 to i32
  call void @lml_test_assert_true(i32 %gi1, ptr @m_ok)
  %gw2 = extractvalue %struct.Vec3f %glass_world, 2
  %ge2 = fcmp oeq float %gw2, f0x3F0E7E48
  %gi2 = zext i1 %ge2 to i32
  call void @lml_test_assert_true(i32 %gi2, ptr @m_ok)
  ; Independent input for the compensated normal dot product.
  %gw_ref = call %struct.Vec3f @pbrt_vec3_make(float f0x3E3C49B0, float f0x3F4F671D, float f0x3F0E7E48)
  %gc = call float @pbrt_abs_dot_normal(%struct.Vec3f %gw_ref, %struct.Vec3f %glass_n)
  %gc_ok = fcmp oeq float %gc, f0x3DC41783
  %gc_i = zext i1 %gc_ok to i32
  call void @lml_test_assert_true(i32 %gc_i, ptr @m_ok)

  ; Octahedral encode / decode roundtrip (including negative z)
  %neg_v0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float -0.5, float -0.75)
  %neg_v = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %neg_v0)
  %pk = call i32 @pbrt_octahedral_encode(%struct.Vec3f %neg_v)
  %dec = call %struct.Vec3f @pbrt_octahedral_decode(i32 %pk)
  %od = call float @pbrt_vec3_dot(%struct.Vec3f %neg_v, %struct.Vec3f %dec)
  %ok2 = call i32 @near_f32(float %od, float 1.0, float f0x38D1B717) ; 1e-4
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 3. Bounds3f SIMD IntersectP
; ============================================================================
define internal void @t_bounds3() nounwind {
entry:
  %box = alloca %struct.Bounds3f, align 4
  call void @lml_test_begin(ptr @n_t3)

  %b0 = call %struct.Bounds3f @pbrt_bounds3_empty()
  %p0 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float -1.0)
  %p1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %b1 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b0, %struct.Vec3f %p0)
  %b2 = call %struct.Bounds3f @pbrt_bounds3_union_pt(%struct.Bounds3f %b1, %struct.Vec3f %p1)
  store %struct.Bounds3f %b2, ptr %box, align 4

  ; Surface area of 2x2x2 cube = 24
  %sa = call float @pbrt_bounds3_surface_area(%struct.Bounds3f %b2)
  %ok_sa = call i32 @near_f32(float %sa, float 24.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_sa, ptr @m_ok)

  ; Hit ray from (0, 0, -5) along +Z -> inv_d = (inf, inf, 1), mask = 0
  %ro1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -5.0)
  %id1 = call %struct.Vec3f @pbrt_vec3_make(float f0x7F800000, float f0x7F800000, float 1.0)
  %h1 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro1, %struct.Vec3f %id1, float 100.0, i32 0)
  call void @lml_test_assert_true(i32 %h1, ptr @m_ok)

  ; Hit ray from (0, 0, 5) along -Z -> inv_d = (inf, inf, -1), mask = 4 (z neg)
  %ro2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %id2 = call %struct.Vec3f @pbrt_vec3_make(float f0x7F800000, float f0x7F800000, float -1.0)
  %h2 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro2, %struct.Vec3f %id2, float 100.0, i32 4)
  call void @lml_test_assert_true(i32 %h2, ptr @m_ok)

  ; Miss ray from (2, 0, -5) along +Z
  %ro3 = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float 0.0, float -5.0)
  %h3 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro3, %struct.Vec3f %id1, float 100.0, i32 0)
  %m3 = icmp eq i32 %h3, 0
  %m3i = zext i1 %m3 to i32
  call void @lml_test_assert_true(i32 %m3i, ptr @m_ok)

  ; Grazing ray on pMin.x (-1, 0, -5) along +Z: 0 * Inf = NaN -> MUST hit
  %ro4 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 0.0, float -5.0)
  %h4 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro4, %struct.Vec3f %id1, float 100.0, i32 0)
  call void @lml_test_assert_true(i32 %h4, ptr @m_ok)

  ; Grazing ray on pMax.x (1, 0, -5) along +Z: 0 * Inf = NaN -> MUST hit
  %ro5 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float -5.0)
  %h5 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro5, %struct.Vec3f %id1, float 100.0, i32 0)
  call void @lml_test_assert_true(i32 %h5, ptr @m_ok)

  ; Grazing corner ray (-1, 1, -5) along +Z with ray_tmax = +Inf -> MUST hit
  %ro6 = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float 1.0, float -5.0)
  %h6 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro6, %struct.Vec3f %id1, float f0x7F800000, i32 0)
  call void @lml_test_assert_true(i32 %h6, ptr @m_ok)

  ; Parallel outside ray (-2, 0, -5) along +Z with ray_tmax = +Inf -> MUST miss
  %ro7 = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float 0.0, float -5.0)
  %h7 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro7, %struct.Vec3f %id1, float f0x7F800000, i32 0)
  %m7 = icmp eq i32 %h7, 0
  %m7i = zext i1 %m7 to i32
  call void @lml_test_assert_true(i32 %m7i, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 4. SquareMatrix3, SquareMatrix4, Transform
; ============================================================================
define internal void @t_matrix_xform() nounwind {
entry:
  %m3 = alloca %struct.SquareMatrix3, align 4
  %m3i = alloca %struct.SquareMatrix3, align 4
  %m3p = alloca %struct.SquareMatrix3, align 4
  %xf_t = alloca %struct.Transform, align 16
  %xf_r = alloca %struct.Transform, align 16
  %xf_c = alloca %struct.Transform, align 16
  %m4p = alloca %struct.SquareMatrix4, align 16
  call void @lml_test_begin(ptr @n_t4)

  ; 3x3 invert: [[2,1,0],[0,3,1],[1,0,4]]
  %a0 = getelementptr float, ptr %m3, i64 0
  %a1 = getelementptr float, ptr %m3, i64 1
  %a2 = getelementptr float, ptr %m3, i64 2
  %a3 = getelementptr float, ptr %m3, i64 3
  %a4 = getelementptr float, ptr %m3, i64 4
  %a5 = getelementptr float, ptr %m3, i64 5
  %a6 = getelementptr float, ptr %m3, i64 6
  %a7 = getelementptr float, ptr %m3, i64 7
  %a8 = getelementptr float, ptr %m3, i64 8
  store float 2.0, ptr %a0, align 4
  store float 1.0, ptr %a1, align 4
  store float 0.0, ptr %a2, align 4
  store float 0.0, ptr %a3, align 4
  store float 3.0, ptr %a4, align 4
  store float 1.0, ptr %a5, align 4
  store float 1.0, ptr %a6, align 4
  store float 0.0, ptr %a7, align 4
  store float 4.0, ptr %a8, align 4
  %inv3_ok = call i32 @pbrt_mat3_invert(ptr %m3, ptr %m3i)
  call void @lml_test_assert_true(i32 %inv3_ok, ptr @m_ok)
  call void @pbrt_mat3_mul(ptr %m3, ptr %m3i, ptr %m3p)
  %p00 = load float, ptr %m3p, align 4
  %p01p = getelementptr float, ptr %m3p, i64 1
  %p01 = load float, ptr %p01p, align 4
  %ok1 = call i32 @near_f32(float %p00, float 1.0, float f0x358637BD)
  %ok2 = call i32 @near_f32(float %p01, float 0.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  ; Transform: Translate(1,2,3) * Rotate(90 deg around Z) applied to (1,0,0) -> (1,3,3)
  %dt = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 2.0, float 3.0)
  %ax = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  call void @pbrt_xform_translate(%struct.Vec3f %dt, ptr %xf_t)
  call void @pbrt_xform_rotate_deg(float 90.0, %struct.Vec3f %ax, ptr %xf_r)
  call void @pbrt_xform_mul(ptr %xf_t, ptr %xf_r, ptr %xf_c)
  %pt = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %xf_m = getelementptr %struct.Transform, ptr %xf_c, i64 0, i32 0
  %xf_inv = getelementptr %struct.Transform, ptr %xf_c, i64 0, i32 1
  %pt_out = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %xf_m, %struct.Vec3f %pt)
  %ox = extractvalue %struct.Vec3f %pt_out, 0
  %oy = extractvalue %struct.Vec3f %pt_out, 1
  %oz = extractvalue %struct.Vec3f %pt_out, 2
  %okx = call i32 @near_f32(float %ox, float 1.0, float f0x358637BD)
  %oky = call i32 @near_f32(float %oy, float 3.0, float f0x358637BD)
  %okz = call i32 @near_f32(float %oz, float 3.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %okx, ptr @m_ok)
  call void @lml_test_assert_true(i32 %oky, ptr @m_ok)
  call void @lml_test_assert_true(i32 %okz, ptr @m_ok)

  ; Verify M * M^-1 = I for 4x4
  call void @pbrt_mat4_mul(ptr %xf_m, ptr %xf_inv, ptr %m4p)
  %pt_id = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m4p, %struct.Vec3f %dt)
  %ix = extractvalue %struct.Vec3f %pt_id, 0
  %iy = extractvalue %struct.Vec3f %pt_id, 1
  %iz = extractvalue %struct.Vec3f %pt_id, 2
  %okix = call i32 @near_f32(float %ix, float 1.0, float f0x358637BD)
  %okiy = call i32 @near_f32(float %iy, float 2.0, float f0x358637BD)
  %okiz = call i32 @near_f32(float %iz, float 3.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %okix, ptr @m_ok)
  call void @lml_test_assert_true(i32 %okiy, ptr @m_ok)
  call void @lml_test_assert_true(i32 %okiz, ptr @m_ok)

  ; The last row gives w = 3. Multiplying by a rounded reciprocal
  ; changes all three coordinates by one ULP in both precisions.
  call void @pbrt_mat4_identity(ptr %m4p)
  %row3 = getelementptr %struct.SquareMatrix4, ptr %m4p, i64 0, i32 0, i64 3
  store <4 x float> <float 0.5, float 0.0, float 0.0, float 0.5>, ptr %row3, align 16
  %proj = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m4p, %struct.Vec3f {float 5.0, float -7.0, float 10.0})
  %qx = extractvalue %struct.Vec3f %proj, 0
  %qy = extractvalue %struct.Vec3f %proj, 1
  %qz = extractvalue %struct.Vec3f %proj, 2
  %xdiv = fdiv float 5.0, 3.0
  %ydiv = fdiv float -7.0, 3.0
  %zdiv = fdiv float 10.0, 3.0
  %xexact = fcmp oeq float %qx, %xdiv
  %yexact = fcmp oeq float %qy, %ydiv
  %zexact = fcmp oeq float %qz, %zdiv
  %xyexact = and i1 %xexact, %yexact
  %xyzexact = and i1 %xyexact, %zexact
  %div_ok = zext i1 %xyzexact to i32
  call void @lml_test_assert_true(i32 %div_ok, ptr @m_ok)

  ; With the inverse already supplied, z and translation cancel before
  ; the x term is added. Left-to-right evaluation loses x in both precisions.
  %forward = call %struct.Vec3f @pbrt_mat4_apply_point(ptr @inverse_cancellation, %struct.Vec3f {float 1.0, float 0.0, float 1.0})
  %forward_x = extractvalue %struct.Vec3f %forward, 0
  %forward_ok = fcmp oeq float %forward_x, 0.0
  %forward_test = zext i1 %forward_ok to i32
  call void @lml_test_assert_true(i32 %forward_test, ptr @m_ok)
  %grouped = call %struct.Vec3f @pbrt_mat4_apply_inverse_point(ptr @inverse_cancellation, %struct.Vec3f {float 1.0, float 0.0, float 1.0})
  %grouped_x = extractvalue %struct.Vec3f %grouped, 0
  %group_ok = fcmp oeq float %grouped_x, 1.0
  %group_z = zext i1 %group_ok to i32
  call void @lml_test_assert_true(i32 %group_z, ptr @m_ok)

  ; The inverse transpose must round each Normal3 product before adding.
  ; Its first column cancels exactly for (1, 0.1, 0); an FMA leaves a
  ; residual that changes the shading frame on transformed triangle meshes.
  store %struct.Transform zeroinitializer, ptr %xf_t, align 16
  %inv_xx = getelementptr %struct.Transform, ptr %xf_t, i64 0, i32 1, i32 0, i64 0, i64 0
  %inv_yx = getelementptr %struct.Transform, ptr %xf_t, i64 0, i32 1, i32 0, i64 1, i64 0
  %inv_xy = getelementptr %struct.Transform, ptr %xf_t, i64 0, i32 1, i32 0, i64 0, i64 1
  %ny = fdiv float 1.0, 10.0
  %neg = fmul float %ny, -3.0
  store float %neg, ptr %inv_xx, align 4
  store float 3.0, ptr %inv_yx, align 4
  store float 2.0, ptr %inv_xy, align 4
  %normal = insertvalue %struct.Vec3f { float 1.0, float 0.0, float 0.0 }, float %ny, 1
  %rotated = call %struct.Vec3f @pbrt_xform_apply_normal(ptr %xf_t, %struct.Vec3f %normal)
  %out_x = extractvalue %struct.Vec3f %rotated, 0
  %out_y = extractvalue %struct.Vec3f %rotated, 1
  %zero_x = fcmp oeq float %out_x, 0.0
  %two_y = fcmp oeq float %out_y, 2.0
  %normal_ok = and i1 %zero_x, %two_y
  %normal_pass = zext i1 %normal_ok to i32
  call void @lml_test_assert_true(i32 %normal_pass, ptr @m_ok)
  ; Moving a LookAt frame without changing either axis must not
  ; change the orientation used to intersect curves.
  call void @pbrt_xform_look_at(%struct.Vec3f { float 0.0, float 16.0, float -25.0 }, %struct.Vec3f { float 1.0, float 17.0, float -24.0 }, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, ptr %xf_r)
  call void @pbrt_xform_look_at(%struct.Vec3f { float 0.0, float 1.0, float -1.5625 }, %struct.Vec3f { float 1.0, float 2.0, float -0.5625 }, %struct.Vec3f { float 0.0, float 1.0, float 0.0 }, ptr %xf_c)
  %far_x = load float, ptr %xf_r, align 4
  %near_x = load float, ptr %xf_c, align 4
  %orientation = fcmp oeq float %far_x, %near_x
  %orientation_ok = zext i1 %orientation to i32
  call void @lml_test_assert_true(i32 %orientation_ok, ptr @m_ok)
  call void @lml_test_end()
  ret void
}

; ============================================================================
; 5. Sampling & PiecewiseConstant1D
; ============================================================================
@n_cosine_rim = private unnamed_addr constant [16 x i8] c"math/cosine_rim\00"
@n_cosine_floor = private unnamed_addr constant [18 x i8] c"math/cosine_floor\00"

; Compare the disk coordinates and the reconstructed height separately. A
; unit length test alone misses a switch between a positive and a zero PDF.
define internal void @check_cosine_sample(float %u, float %v, float %x, float %y, float %z) nounwind {
entry:
  %a = insertvalue %struct.Vec2f poison, float %u, 0
  %b = insertvalue %struct.Vec2f %a, float %v, 1
  %w = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %b)
  %wx = extractvalue %struct.Vec3f %w, 0
  %wy = extractvalue %struct.Vec3f %w, 1
  %wz = extractvalue %struct.Vec3f %w, 2
  %ex = fcmp oeq float %wx, %x
  %ey = fcmp oeq float %wy, %y
  %ez = fcmp oeq float %wz, %z
  %xy = and i1 %ex, %ey
  %okxy = zext i1 %xy to i32
  %okz = zext i1 %ez to i32
  call void @lml_test_assert_true(i32 %okxy, ptr @m_ok)
  call void @lml_test_assert_true(i32 %okz, ptr @m_ok)
  %pdf = call float @pbrt_cosine_hemisphere_pdf(float %wz)
  %positive = fcmp ogt float %pdf, 0.0
  %zero = fcmp oeq float %pdf, 0.0
  %expected = fcmp ogt float %z, 0.0
  %valid = select i1 %expected, i1 %positive, i1 %zero
  %ok = zext i1 %valid to i32
  call void @lml_test_assert_true(i32 %ok, ptr @m_ok)
  ret void
}

define internal void @t_cosine_reference() nounwind {
entry:
  call void @lml_test_begin(ptr @n_cosine_rim)
  call void @check_cosine_sample(float f0x3BE00000, float 0.0, float f0xBF3310AF, float f0xBF36F3DF, float f0x39800000)
  call void @check_cosine_sample(float f0x3D640000, float 0.0, float f0xBF24852B, float f0xBF4422AB, float f0x39800000)
  call void @check_cosine_sample(float f0x3E290000, float 0.0, float f0xBF0090FE, float f0xBF5D5FE2, float 0.0)
  call void @lml_test_end()
  ; CPU v4: first diffuse bounce, before the second intersection.
  call void @lml_test_begin(ptr @n_cosine_floor)
  call void @check_cosine_sample(float f0x3F670C5B, float f0x3EC84078, float f0x3F49768B, float f0xBE2DD2D6, float f0x3F17DB1E)
  call void @check_cosine_sample(float f0x3E16C9A3, float f0x3EC0737C, float f0xBF2DC0DE, float f0xBE451CFC, float f0x3F356E7A)
  call void @check_cosine_sample(float f0x3E9E1CBC, float f0x3F60126A, float f0xBE95B10F, float f0x3F30F796, float f0x3F292A32)
  call void @check_cosine_sample(float f0x3F1FB48B, float f0x3E83B0B6, float f0x3E41EC6B, float f0xBEE4EEB2, float f0x3F5FCAE3)
  call void @lml_test_end()
  ret void
}

define internal void @t_sampling() nounwind {
entry:
  %vals = alloca [4 x float], align 4
  %pc = alloca %struct.PiecewiseConstant1D, align 8
  %pdf = alloca float, align 4
  %off = alloca i32, align 4
  call void @lml_test_begin(ptr @n_t5)

  ; PowerHeuristic(1, 0.5, 1, 0.5) == 0.5
  %ph = call float @pbrt_power_heuristic(i32 1, float 0.5, i32 1, float 0.5)
  %ok1 = call i32 @near_f32(float %ph, float 0.5, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; Cosine hemisphere sample is unit length with z >= 0
  %u = insertvalue %struct.Vec2f { float 0.25, float undef }, float 0.75, 1
  %w = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %wl = call float @pbrt_vec3_len(%struct.Vec3f %w)
  %ok2 = call i32 @near_f32(float %wl, float 1.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  ; Uniform triangle barycentrics sum to 1
  %b = call %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f %u)
  %b0 = extractvalue %struct.Vec3f %b, 0
  %b1 = extractvalue %struct.Vec3f %b, 1
  %b2 = extractvalue %struct.Vec3f %b, 2
  %bs0 = fadd float %b0, %b1
  %bs = fadd float %bs0, %b2
  %ok3 = call i32 @near_f32(float %bs, float 1.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok3, ptr @m_ok)

  ; The third barycentric differs by one ULP if the first two are added.
  %br = call %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f {float f0x3E4CCCCD, float f0x3E99999A})
  %last = extractvalue %struct.Vec3f %br, 2
  %seq = fcmp oeq float %last, f0x3F333332
  %seq_ok = zext i1 %seq to i32
  call void @lml_test_assert_true(i32 %seq_ok, ptr @m_ok)

  ; PiecewiseConstant1D: weights [1, 3, 0, 0] on [0, 4] -> u=0.5 lands in bin 1
  %v0 = getelementptr [4 x float], ptr %vals, i64 0, i64 0
  %v1 = getelementptr [4 x float], ptr %vals, i64 0, i64 1
  %v2 = getelementptr [4 x float], ptr %vals, i64 0, i64 2
  %v3 = getelementptr [4 x float], ptr %vals, i64 0, i64 3
  store float 1.0, ptr %v0, align 4
  store float 3.0, ptr %v1, align 4
  store float 0.0, ptr %v2, align 4
  store float 0.0, ptr %v3, align 4
  %iok = call i32 @pbrt_pc1d_init(ptr %pc, ptr %v0, i32 4, float 0.0, float 4.0)
  call void @lml_test_assert_true(i32 %iok, ptr @m_ok)
  %sx = call float @pbrt_pc1d_sample(ptr %pc, float 0.5, ptr %pdf, ptr %off)
  %ov = load i32, ptr %off, align 4
  %ov64 = sext i32 %ov to i64
  call void @lml_test_assert_eq_i64(i64 %ov64, i64 1, ptr @m_ok)
  %ok4 = call i32 @near_f32(float %sx, float f0x3FAAAAAB, float f0x358637BD) ; 4/3
  call void @lml_test_assert_true(i32 %ok4, ptr @m_ok)
  call void @pbrt_pc1d_free(ptr %pc)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 6. Low-Discrepancy & Embedded LUTs (Primes, Sobol, PMJ02BN, BlueNoise, Morton)
; ============================================================================
define internal void @t_lowdiscrepancy() nounwind {
entry:
  call void @lml_test_begin(ptr @n_t6)

  ; RadicalInverse base 2 (index 0): 1->0.5, 2->0.25, 3->0.75
  %ri1 = call float @pbrt_radical_inverse_indexed(i32 0, i64 1)
  %ri2 = call float @pbrt_radical_inverse_indexed(i32 0, i64 2)
  %ri3 = call float @pbrt_radical_inverse_indexed(i32 0, i64 3)
  %ok1 = call i32 @near_f32(float %ri1, float 0.5, float 0.0)
  %ok2 = call i32 @near_f32(float %ri2, float 0.25, float 0.0)
  %ok3 = call i32 @near_f32(float %ri3, float 0.75, float 0.0)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok3, ptr @m_ok)

  ; Unscrambled Sobol dim 0: a=1 -> 0.5
  %sb1 = call float @pbrt_sobol_sample(i64 1, i32 0, i32 0, i32 0)
  %ok4 = call i32 @near_f32(float %sb1, float 0.5, float 0.0)
  call void @lml_test_assert_true(i32 %ok4, ptr @m_ok)

  ; PMJ02BN sample in [0, 1)^2
  %pmj = call %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 0, i32 7)
  %px = extractvalue %struct.Vec2f %pmj, 0
  %py = extractvalue %struct.Vec2f %pmj, 1
  %pmj_ok0 = fcmp oge float %px, 0.0
  %pmj_ok1 = fcmp olt float %px, 1.0
  %pmj_ok2 = fcmp oge float %py, 0.0
  %pmj_ok3 = fcmp olt float %py, 1.0
  %pmj_a = and i1 %pmj_ok0, %pmj_ok1
  %pmj_b = and i1 %pmj_ok2, %pmj_ok3
  %pmj_ok = and i1 %pmj_a, %pmj_b
  %pmj_i = zext i1 %pmj_ok to i32
  call void @lml_test_assert_true(i32 %pmj_i, ptr @m_ok)

  ; Texel 27712 distinguishes FP32 division from a rounded reciprocal.
  %bn_exact = call float @pbrt_bluenoise_unorm_f32(i32 0, i32 0, i32 74)
  %bn_equal = fcmp oeq float %bn_exact, f0x3ED880D9
  %bn_check = zext i1 %bn_equal to i32
  call void @lml_test_assert_true(i32 %bn_check, ptr @m_ok)

  ; BlueNoise sample in [0, 1]
  %bn = call float @pbrt_bluenoise_unorm_f32(i32 0, i32 13, i32 29)
  %bn0 = fcmp oge float %bn, 0.0
  %bn1 = fcmp ole float %bn, 1.0
  %bn_ok = and i1 %bn0, %bn1
  %bn_i = zext i1 %bn_ok to i32
  call void @lml_test_assert_true(i32 %bn_i, ptr @m_ok)

  ; Morton2(3, 5): x=0b11 -> 0b0101, y=0b101 -> 0b100010 -> 0b100111 = 39
  %m = call i64 @pbrt_encode_morton2(i32 3, i32 5)
  call void @lml_test_assert_eq_i64(i64 %m, i64 39, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 7. Perlin Noise & Cubic Bezier
; ============================================================================
define internal void @t_noise_bezier() nounwind {
entry:
  %cp = alloca [4 x %struct.Vec3f], align 4
  %deriv = alloca %struct.Vec3f, align 4
  call void @lml_test_begin(ptr @n_t7)

  %nv = call float @pbrt_perlin_noise3(float 1.25, float -2.5, float 0.75)
  %anv = call float @llvm.fabs.f32(float %nv)
  %nok = fcmp ole float %anv, 1.0
  %noki = zext i1 %nok to i32
  call void @lml_test_assert_true(i32 %noki, ptr @m_ok)

  ; v4's fade weight near the edge of a Perlin cell.
  %edge_noise = call float @pbrt_perlin_noise3(float 0.28125, float -0.0029296875, float 1.28125)
  %edge_ok = fcmp oeq float %edge_noise, f0xBED298DA
  %edge_i = zext i1 %edge_ok to i32
  call void @lml_test_assert_true(i32 %edge_i, ptr @m_ok)

  ; Straight line Bezier (0,0,0) -> (3,0,0): at u=0.5 -> (1.5,0,0), deriv=(3,0,0)
  %c0 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %c1 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0.0, float 0.0)
  %c2 = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float 0.0, float 0.0)
  %c3 = call %struct.Vec3f @pbrt_vec3_make(float 3.0, float 0.0, float 0.0)
  %p0 = getelementptr [4 x %struct.Vec3f], ptr %cp, i64 0, i64 0
  %p1 = getelementptr [4 x %struct.Vec3f], ptr %cp, i64 0, i64 1
  %p2 = getelementptr [4 x %struct.Vec3f], ptr %cp, i64 0, i64 2
  %p3 = getelementptr [4 x %struct.Vec3f], ptr %cp, i64 0, i64 3
  store %struct.Vec3f %c0, ptr %p0, align 4
  store %struct.Vec3f %c1, ptr %p1, align 4
  store %struct.Vec3f %c2, ptr %p2, align 4
  store %struct.Vec3f %c3, ptr %p3, align 4
  %bv = call %struct.Vec3f @pbrt_eval_cubic_bezier(ptr %p0, float 0.5, ptr %deriv)
  %bx = extractvalue %struct.Vec3f %bv, 0
  %dv = load %struct.Vec3f, ptr %deriv, align 4
  %dx = extractvalue %struct.Vec3f %dv, 0
  %ok1 = call i32 @near_f32(float %bx, float 1.5, float f0x358637BD)
  %ok2 = call i32 @near_f32(float %dx, float 3.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 8. Blackbody, Named Spectra, SampledWavelengths, sRGB transfer
; ============================================================================
define internal void @t_spectrum_basic() nounwind {
entry:
  %cnt = alloca i32, align 4
  %is_d = alloca i32, align 4
  call void @lml_test_begin(ptr @n_t8)

  ; BlackbodyNormalized at peak (~501nm for 5778K) is ~1.0
  %bb = call float @pbrt_blackbody_normalized(float 501.0, float 5778.0)
  %ok1 = call i32 @near_f32(float %bb, float 1.0, float f0x3C23D70A) ; 0.01
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; Named spectrum lookup: stdillum-D65
  %sp = call ptr @pbrt_find_named_spectrum(ptr @s_d65, ptr %cnt, ptr %is_d)
  %found = icmp ne ptr %sp, null
  %fi = zext i1 %found to i32
  call void @lml_test_assert_true(i32 %fi, ptr @m_ok)

  ; sRGB transfer roundtrip
  %lin = call float @lml_srgb_to_linear(float 0.5)
  %enc = call float @lml_linear_to_srgb(float %lin)
  %ok2 = call i32 @near_f32(float %enc, float 0.5, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  ; SampledWavelengths visible: constant spectrum 1.0 -> XYZ ~ (1.0, 1.0, 1.0) on average
  %swl = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float 0.375)
  %xyz = call %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %struct.SampledWavelengths %swl)
  %yy = extractvalue %struct.Vec3f %xyz, 1
  %y_pos = fcmp ogt float %yy, 0.5
  %y_hi = fcmp olt float %yy, 1.5
  %y_ok = and i1 %y_pos, %y_hi
  %y_i = zext i1 %y_ok to i32
  call void @lml_test_assert_true(i32 %y_i, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 9. RGBToSpectrumTable Full Spectral Integration Roundtrip (R, G, B, Gray)
; ============================================================================
define internal i32 @check_rgb2spec_color(ptr %cs, float %r, float %g, float %b) nounwind {
entry:
  %f5 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 5 ; RGBFromXYZ
  %f6 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 6 ; illuminant[471]
  %f7 = getelementptr %struct.RGBColorSpace, ptr %cs, i64 0, i32 7 ; rgb2spec_bin
  %illum = load ptr, ptr %f6, align 8
  %tbl = load ptr, ptr %f7, align 8
  %rgb_in = call %struct.Vec3f @pbrt_vec3_make(float %r, float %g, float %b)
  %poly = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %rgb_in)
  ; Integrate poly(lam) * illum(lam) * CIE_{X,Y,Z}(lam) across 360..830nm in steps of 4nm (SIMD4)
  br label %loop

loop:
  %i = phi i64 [ 0, %entry ], [ %i4, %loop ]
  %sx = phi float [ 0.0, %entry ], [ %sx_n, %loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy_n, %loop ]
  %sz = phi float [ 0.0, %entry ], [ %sz_n, %loop ]
  %l0_i = add i64 %i, 360
  %l0 = sitofp i64 %l0_i to float
  %l1 = fadd float %l0, 1.0
  %l2 = fadd float %l0, 2.0
  %l3 = fadd float %l0, 3.0
  %v0 = insertelement <4 x float> undef, float %l0, i32 0
  %v1 = insertelement <4 x float> %v0, float %l1, i32 1
  %v2 = insertelement <4 x float> %v1, float %l2, i32 2
  %lams = insertelement <4 x float> %v2, float %l3, i32 3
  %refl = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %poly, <4 x float> %lams)

  %ip = getelementptr float, ptr %illum, i64 %i
  %xp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i
  %yp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i
  %zp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i
  %il = load <4 x float>, ptr %ip, align 4
  %cx = load <4 x float>, ptr %xp, align 4
  %cy = load <4 x float>, ptr %yp, align 4
  %cz = load <4 x float>, ptr %zp, align 4

  %ri = fmul <4 x float> %refl, %il
  %px = fmul <4 x float> %ri, %cx
  %py = fmul <4 x float> %ri, %cy
  %pz = fmul <4 x float> %ri, %cz

  %px0 = extractelement <4 x float> %px, i32 0
  %px1 = extractelement <4 x float> %px, i32 1
  %px2 = extractelement <4 x float> %px, i32 2
  %px3 = extractelement <4 x float> %px, i32 3
  %px01 = fadd float %px0, %px1
  %px23 = fadd float %px2, %px3
  %pxs = fadd float %px01, %px23
  %sx_n = fadd float %sx, %pxs

  %py0 = extractelement <4 x float> %py, i32 0
  %py1 = extractelement <4 x float> %py, i32 1
  %py2 = extractelement <4 x float> %py, i32 2
  %py3 = extractelement <4 x float> %py, i32 3
  %py01 = fadd float %py0, %py1
  %py23 = fadd float %py2, %py3
  %pys = fadd float %py01, %py23
  %sy_n = fadd float %sy, %pys

  %pz0 = extractelement <4 x float> %pz, i32 0
  %pz1 = extractelement <4 x float> %pz, i32 1
  %pz2 = extractelement <4 x float> %pz, i32 2
  %pz3 = extractelement <4 x float> %pz, i32 3
  %pz01 = fadd float %pz0, %pz1
  %pz23 = fadd float %pz2, %pz3
  %pzs = fadd float %pz01, %pz23
  %sz_n = fadd float %sz, %pzs

  %i4 = add i64 %i, 4
  %more = icmp slt i64 %i4, 468
  br i1 %more, label %loop, label %done

done:
  ; Divide by CIE_Y_integral (106.856895)
  %X = fdiv float %sx_n, f0x42D5B6BB
  %Y = fdiv float %sy_n, f0x42D5B6BB
  %Z = fdiv float %sz_n, f0x42D5B6BB
  %xyz = call %struct.Vec3f @pbrt_vec3_make(float %X, float %Y, float %Z)
  %rgb_out = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %f5, %struct.Vec3f %xyz)
  %or = extractvalue %struct.Vec3f %rgb_out, 0
  %og = extractvalue %struct.Vec3f %rgb_out, 1
  %ob = extractvalue %struct.Vec3f %rgb_out, 2
  ; Tolerance 0.01 (1% for discrete 1nm Riemann sum vs Simpson 3/8)
  %okr = call i32 @near_f32(float %or, float %r, float f0x3C23D70A)
  %okg = call i32 @near_f32(float %og, float %g, float f0x3C23D70A)
  %okb = call i32 @near_f32(float %ob, float %b, float f0x3C23D70A)
  %a01 = and i32 %okr, %okg
  %all = and i32 %a01, %okb
  ret i32 %all
}

; CPU fog_point. Check the medium's baked polynomial and direct evaluation.
@n_fog_spec = private unnamed_addr constant [17 x i8] c"math/fog_spectra\00"

declare <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr, %struct.Vec3f) memory(read)
declare <4 x float> @pbrt_rgb_poly4_eval(<4 x float>, <4 x float>) memory(none)
declare <4 x float> @pbrt_unbounded_in_space(ptr, %struct.Vec3f, <4 x float>) memory(read)

define internal void @check_fog_spec(ptr %cs, %struct.Vec3f %rgb, <4 x float> %ref) nounwind {
entry:
  %baked = call <4 x float> @pbrt_rgb_unbounded_bake_in_space(ptr %cs, %struct.Vec3f %rgb)
  %a = call <4 x float> @pbrt_rgb_poly4_eval(<4 x float> %baked, <4 x float> <float 365.0, float 410.0, float 608.0, float 710.0>)
  %b = call <4 x float> @pbrt_unbounded_in_space(ptr %cs, %struct.Vec3f %rgb, <4 x float> <float 365.0, float 410.0, float 608.0, float 710.0>)
  %aok = fcmp oeq <4 x float> %a, %ref
  %bok = fcmp oeq <4 x float> %b, %ref
  %a4 = bitcast <4 x i1> %aok to i4
  %b4 = bitcast <4 x i1> %bok to i4
  %af = icmp eq i4 %a4, -1
  %bf = icmp eq i4 %b4, -1
  %ai = zext i1 %af to i32
  %bi = zext i1 %bf to i32
  call void @lml_test_assert_true(i32 %ai, ptr @m_ok)
  call void @lml_test_assert_true(i32 %bi, ptr @m_ok)
  ret void
}

define internal void @t_fog_spec() nounwind {
entry:
  call void @lml_test_begin(ptr @n_fog_spec)
  call void @pbrt_colorspace_init_builtins()
  %cs = call ptr @pbrt_colorspace_srgb()
  call void @check_fog_spec(ptr %cs, %struct.Vec3f { float f0x3E19999A, float f0x3DCCCCCD, float f0x3D4CCCCD },
                            <4 x float> <float f0x3CE45422, float f0x3D232890, float f0x3E0854BA, float f0x3E29DE4D>)
  call void @check_fog_spec(ptr %cs, %struct.Vec3f { float f0x3DCCCCCD, float f0x3E19999A, float f0x3E4CCCCD },
                            <4 x float> <float f0x3E6AEA03, float f0x3E59D4DB, float f0x3DEFAE07, float f0x3D96878F>)
  call void @lml_test_end()
  ret void
}

@n_rgb_table = private unnamed_addr constant [29 x i8] c"math/rgb_table_interpolation\00"

define internal void @check_rgb_coeffs(ptr %table, %struct.Vec3f %rgb, float %a, float %b, float %c) nounwind {
entry:
  %p = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %table, %struct.Vec3f %rgb)
  %c0 = extractvalue %struct.RGBSigmoidPoly %p, 0
  %c1 = extractvalue %struct.RGBSigmoidPoly %p, 1
  %c2 = extractvalue %struct.RGBSigmoidPoly %p, 2
  %aok = fcmp oeq float %c0, %a
  %bok = fcmp oeq float %c1, %b
  %cok = fcmp oeq float %c2, %c
  %ab = and i1 %aok, %bok
  %abc = and i1 %ab, %cok
  %ok = zext i1 %abc to i32
  call void @lml_test_assert_true(i32 %ok, ptr @m_ok)
  ret void
}

define internal void @t_rgb_coeffs() nounwind {
entry:
  call void @lml_test_begin(ptr @n_rgb_table)
  call void @pbrt_colorspace_init_builtins()
  %srgb = call ptr @pbrt_colorspace_srgb()
  %bin = getelementptr %struct.RGBColorSpace, ptr %srgb, i64 0, i32 7
  %table = load ptr, ptr %bin, align 8
  ; RGB [0.6, 0.65, 0.7]
  call void @check_rgb_coeffs(ptr %table, %struct.Vec3f { float f0x3F19999A, float f0x3F266666, float f0x3F333333 },
                              float f0x34DA5E30, float f0xBAD13AF9, float f0x3F87E830)
  ; RGB [0.8, 0.2, 0.1]
  call void @check_rgb_coeffs(ptr %table, %struct.Vec3f { float f0x3F4CCCCD, float f0x3E4CCCCD, float f0x3DCCCCCD },
                              float f0x3892CC84, float f0xBD84F298, float f0x415DBA65)
  ; RGB [0.2, 0.65, 0.65]
  call void @check_rgb_coeffs(ptr %table, %struct.Vec3f { float f0x3E4CCCCD, float f0x3F266666, float f0x3F266666 },
                              float f0xB881FB4C, float f0x3D7BECE6, float f0xC16D2382)
  ; RGB [0.93, 0.51, 0.47]
  call void @check_rgb_coeffs(ptr %table, %struct.Vec3f { float f0x3F6E147B, float f0x3F028F5C, float f0x3EF0A3D7 },
                              float f0x38895622, float f0xBD838C87, float f0x41799C38)
  call void @lml_test_end()
  ret void
}

define internal void @t_rgb2spec() nounwind {
entry:
  call void @lml_test_begin(ptr @n_t9)
  call void @pbrt_colorspace_init_builtins()
  %srgb = call ptr @pbrt_colorspace_srgb()
  %p3 = call ptr @pbrt_colorspace_get_named(ptr @s_p3)
  %p3_ok = icmp ne ptr %p3, null
  %p3_i = zext i1 %p3_ok to i32
  call void @lml_test_assert_true(i32 %p3_i, ptr @m_ok)

  ; Test all 4 branches of pbrt_rgb2spec_eval: maxc=0 (R), maxc=1 (G), maxc=2 (B), gray
  %ok_r = call i32 @check_rgb2spec_color(ptr %srgb, float f0x3F4CCCCD, float f0x3E4CCCCD, float f0x3DCCCCCD) ; (0.8, 0.2, 0.1)
  %ok_g = call i32 @check_rgb2spec_color(ptr %srgb, float 0.125, float 0.75, float 0.25)
  %ok_b = call i32 @check_rgb2spec_color(ptr %srgb, float 0.125, float 0.25, float 0.875)
  %ok_w = call i32 @check_rgb2spec_color(ptr %srgb, float 0.5, float 0.5, float 0.5)
  call void @lml_test_assert_true(i32 %ok_r, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_g, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_b, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_w, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 10. Scattering: Fresnel (Dielectric & Complex), Trowbridge-Reitz, HG
; ============================================================================
define internal void @t_scattering() nounwind {
entry:
  %etap = alloca float, align 4
  %wt = alloca %struct.Vec3f, align 4
  %wi_hg = alloca %struct.Vec3f, align 4
  call void @lml_test_begin(ptr @n_t10)

  ; FrDielectric(1.0, 1.5) == ((1.5-1)/(1.5+1))^2 = 0.04
  %fr0 = call float @pbrt_fresnel_dielectric(float 1.0, float 1.5)
  %ok1 = call i32 @near_f32(float %fr0, float f0x3D23D70A, float f0x358637BD) ; 0.04
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; v4 CPU Path, both interfaces. One ULP in T can move beta across 1.
  %glass_r0 = call float @pbrt_fresnel_dielectric(float f0x3F0BDA73, float f0x3FAA3D71)
  %glass_t0 = fsub float 1.0, %glass_r0
  %glass_ok0 = fcmp oeq float %glass_t0, f0x3F73B25D
  %glass_i0 = zext i1 %glass_ok0 to i32
  call void @lml_test_assert_true(i32 %glass_i0, ptr @m_ok)
  %glass_r1 = call float @pbrt_fresnel_dielectric(float f0xBF37390E, float f0x3FAA3D71)
  %glass_t1 = fsub float 1.0, %glass_r1
  %glass_ok1 = fcmp oeq float %glass_t1, f0x3F62E32D
  %glass_i1 = zext i1 %glass_ok1 to i32
  call void @lml_test_assert_true(i32 %glass_i1, ptr @m_ok)
  %glass_r2 = call float @pbrt_fresnel_dielectric(float f0x3ECD7211, float f0x3FAA3D71)
  %glass_t2 = fsub float 1.0, %glass_r2
  %glass_ok2 = fcmp oeq float %glass_t2, f0x3F6747B2
  %glass_i2 = zext i1 %glass_ok2 to i32
  call void @lml_test_assert_true(i32 %glass_i2, ptr @m_ok)
  %glass_r3 = call float @pbrt_fresnel_dielectric(float f0xBF319D68, float f0x3FAA3D71)
  %glass_t3 = fsub float 1.0, %glass_r3
  %glass_ok3 = fcmp oeq float %glass_t3, f0x3F51FBD4
  %glass_i3 = zext i1 %glass_ok3 to i32
  call void @lml_test_assert_true(i32 %glass_i3, ptr @m_ok)

  ; FrComplex for gold-like conductor (eta=0.2, k=3.0) -> high reflectance > 0.8
  %frc = call float @pbrt_fresnel_complex(float 1.0, float f0x3E4CCCCD, float 3.0)
  %c_hi = fcmp ogt float %frc, f0x3F4CCCCD
  %c_le1 = fcmp ole float %frc, 1.0
  %c_ok = and i1 %c_hi, %c_le1
  %c_i = zext i1 %c_ok to i32
  call void @lml_test_assert_true(i32 %c_i, ptr @m_ok)

  ; Weak absorption near total reflection, plus a nearly matched index.
  ; v4 FrComplex(15097 / 16384, eta + ik), scalar and spectrum overloads.
  %metal = call <4 x float> @pbrt_fresnel_complex4(float 0.92144775390625, <4 x float> <float 1.0, float 0.125, float 0.25, float 1.5>, <4 x float> <float 0.000244140625, float 4.0, float 0.00006103515625, float 0.0>)
  %weak = extractelement <4 x float> %metal, i32 2
  %frs = call float @pbrt_fresnel_complex(float 0.92144775390625, float 0.25, float 0.00006103515625)
  %weak_ok = call i32 @near_f32(float %weak, float f0x3F7FE938, float f0x360637BD)
  %same = call i32 @near_f32(float %frs, float f0x3F7FE938, float f0x360637BD)
  %matched = extractelement <4 x float> %metal, i32 0
  %matched_ok = call i32 @near_f32(float %matched, float f0x32840B7A, float 0.000000000000028421709430404007434844970703125)
  call void @lml_test_assert_true(i32 %weak_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %same, ptr @m_ok)
  call void @lml_test_assert_true(i32 %matched_ok, ptr @m_ok)

  ; ISS-84: 4-wide SIMD FrComplex4, FastExp4, and BlackbodyNormalized4 match scalar lanes.
  %m0 = extractelement <4 x float> %metal, i32 0
  %m1 = extractelement <4 x float> %metal, i32 1
  %m3 = extractelement <4 x float> %metal, i32 3
  %s0 = call float @pbrt_fresnel_complex(float 0.92144775390625, float 1.0, float 0.000244140625)
  %s1 = call float @pbrt_fresnel_complex(float 0.92144775390625, float 0.125, float 4.0)
  %s3 = call float @pbrt_fresnel_complex(float 0.92144775390625, float 1.5, float 0.0)
  %fc_eq0 = fcmp oeq float %m0, %s0
  %fc_eq1 = fcmp oeq float %m1, %s1
  %fc_eq2 = fcmp oeq float %weak, %frs
  %fc_eq3 = fcmp oeq float %m3, %s3
  %fc_a = and i1 %fc_eq0, %fc_eq1
  %fc_b = and i1 %fc_eq2, %fc_eq3
  %fc_all = and i1 %fc_a, %fc_b
  %fc_all_i = zext i1 %fc_all to i32
  call void @lml_test_assert_true(i32 %fc_all_i, ptr @m_ok)

  %ev4 = call <4 x float> @pbrt_fast_exp4(<4 x float> <float -100.0, float -1.5, float 0.0, float 4.25>)
  %ev0 = extractelement <4 x float> %ev4, i32 0
  %ev1 = extractelement <4 x float> %ev4, i32 1
  %ev2 = extractelement <4 x float> %ev4, i32 2
  %ev3 = extractelement <4 x float> %ev4, i32 3
  %es0 = call float @pbrt_fast_exp(float -100.0)
  %es1 = call float @pbrt_fast_exp(float -1.5)
  %es2 = call float @pbrt_fast_exp(float 0.0)
  %es3 = call float @pbrt_fast_exp(float 4.25)
  %evok0 = fcmp oeq float %ev0, %es0
  %esok0 = fcmp oeq float %es0, f0x0000001B
  %eboth0 = and i1 %evok0, %esok0
  %eok0 = zext i1 %eboth0 to i32
  %evok1 = fcmp oeq float %ev1, %es1
  %esok1 = fcmp oeq float %es1, f0x3E647C3C
  %eboth1 = and i1 %evok1, %esok1
  %eok1 = zext i1 %eboth1 to i32
  %evok2 = fcmp oeq float %ev2, %es2
  %esok2 = fcmp oeq float %es2, f0x3F800000
  %eboth2 = and i1 %evok2, %esok2
  %eok2 = zext i1 %eboth2 to i32
  %evok3 = fcmp oeq float %ev3, %es3
  %esok3 = fcmp oeq float %es3, f0x428C35F9
  %eboth3 = and i1 %evok3, %esok3
  %eok3 = zext i1 %eboth3 to i32
  call void @lml_test_assert_true(i32 %eok0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %eok1, ptr @m_ok)
  call void @lml_test_assert_true(i32 %eok2, ptr @m_ok)
  call void @lml_test_assert_true(i32 %eok3, ptr @m_ok)

  %bb4 = call <4 x float> @pbrt_blackbody_normalized4(<4 x float> <float 400.0, float 550.0, float 650.0, float 760.0>, float 2800.0)
  %bbv0 = extractelement <4 x float> %bb4, i32 0
  %bbv1 = extractelement <4 x float> %bb4, i32 1
  %bbv2 = extractelement <4 x float> %bb4, i32 2
  %bbv3 = extractelement <4 x float> %bb4, i32 3
  %bbs0 = call float @pbrt_blackbody_normalized(float 400.0, float 2800.0)
  %bbs1 = call float @pbrt_blackbody_normalized(float 550.0, float 2800.0)
  %bbs2 = call float @pbrt_blackbody_normalized(float 650.0, float 2800.0)
  %bbs3 = call float @pbrt_blackbody_normalized(float 760.0, float 2800.0)
  %bok0 = call i32 @near_f32(float %bbv0, float %bbs0, float f0x358637BD)
  %bok1 = call i32 @near_f32(float %bbv1, float %bbs1, float f0x358637BD)
  %bok2 = call i32 @near_f32(float %bbv2, float %bbs2, float f0x358637BD)
  %bok3 = call i32 @near_f32(float %bbv3, float %bbs3, float f0x358637BD)
  call void @lml_test_assert_true(i32 %bok0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %bok1, ptr @m_ok)
  call void @lml_test_assert_true(i32 %bok2, ptr @m_ok)
  call void @lml_test_assert_true(i32 %bok3, ptr @m_ok)

  ; Refract normal incidence -> wt = (0, 0, -1), etap = 1.5
  %wi = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %rok = call i32 @pbrt_refract(%struct.Vec3f %wi, %struct.Vec3f %n, float 1.5, ptr %etap, ptr %wt)
  call void @lml_test_assert_true(i32 %rok, ptr @m_ok)
  %wtv = load %struct.Vec3f, ptr %wt, align 4
  %wtz = extractvalue %struct.Vec3f %wtv, 2
  %ok2 = call i32 @near_f32(float %wtz, float -1.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  ; Refract uses compensated Dot(Normal3f, Vector3f) (matches v4)
  %rwi = call %struct.Vec3f @pbrt_vec3_make(float f0xBEEABBB7, float f0x3F5363A5, float f0xBEA83BE6)
  %rn = call %struct.Vec3f @pbrt_vec3_make(float f0x3F14A882, float f0x3F131095, float f0x3F13AD7A)
  %rok2 = call i32 @pbrt_refract(%struct.Vec3f %rwi, %struct.Vec3f %rn, float 1.5, ptr %etap, ptr %wt)
  call void @lml_test_assert_true(i32 %rok2, ptr @m_ok)
  %wtv2 = load %struct.Vec3f, ptr %wt, align 4
  %wt2x = extractvalue %struct.Vec3f %wtv2, 0
  %wt2y = extractvalue %struct.Vec3f %wtv2, 1
  %wt2z = extractvalue %struct.Vec3f %wtv2, 2
  %etap2 = load float, ptr %etap, align 4
  %e2_eq = fcmp oeq float %etap2, 1.5
  %wt2x_b = bitcast float %wt2x to i32
  %wt2y_b = bitcast float %wt2y to i32
  %wt2z_b = bitcast float %wt2z to i32
  %x2_eq = icmp eq i32 %wt2x_b, -1107961052 ; 0xbdf5db24
  %y2_eq = icmp eq i32 %wt2y_b, -1082606586 ; 0xbf78bc06
  %z2_eq = icmp eq i32 %wt2z_b, -1102006297 ; 0xbe50b7e7
  %e2_i = zext i1 %e2_eq to i32
  %x2_i = zext i1 %x2_eq to i32
  %y2_i = zext i1 %y2_eq to i32
  %z2_i = zext i1 %z2_eq to i32
  call void @lml_test_assert_true(i32 %e2_i, ptr @m_ok)
  call void @lml_test_assert_true(i32 %x2_i, ptr @m_ok)
  call void @lml_test_assert_true(i32 %y2_i, ptr @m_ok)
  call void @lml_test_assert_true(i32 %z2_i, ptr @m_ok)

  ; v4 #263: a broad anisotropic lobe, normal incidence, u = (1/4, 0).
  %wide = insertvalue %struct.TrowbridgeReitz { float 2.0, float poison }, float 0.5, 1
  %wide_wo = insertvalue %struct.Vec3f zeroinitializer, float 1.0, 2
  %wide_wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %wide, %struct.Vec3f %wide_wo, %struct.Vec2f { float 0.25, float 0.0 })
  %wide_x = extractvalue %struct.Vec3f %wide_wm, 0
  %wide_z = extractvalue %struct.Vec3f %wide_wm, 2
  %wide_d = call float @pbrt_tr_d(%struct.TrowbridgeReitz %wide, %struct.Vec3f %wide_wm)
  %wide_pdf = call float @pbrt_tr_d_wm(%struct.TrowbridgeReitz %wide, %struct.Vec3f %wide_wo, %struct.Vec3f %wide_wm)
  %wide_x_ok = call i32 @near_f32(float %wide_x, float f0x3F418490, float f0x358637BD)
  call void @lml_test_assert_true(i32 %wide_x_ok, ptr @m_ok)
  %wide_z_ok = call i32 @near_f32(float %wide_z, float f0x3F279762, float f0x358637BD)
  call void @lml_test_assert_true(i32 %wide_z_ok, ptr @m_ok)
  %wide_d_ok = call i32 @near_f32(float %wide_d, float f0x3F798E12, float f0x358637BD)
  call void @lml_test_assert_true(i32 %wide_d_ok, ptr @m_ok)
  %wide_pdf_ok = call i32 @near_f32(float %wide_pdf, float f0x3F235F40, float f0x358637BD)
  call void @lml_test_assert_true(i32 %wide_pdf_ok, ptr @m_ok)

  ; Trowbridge-Reitz VNDF sample_wm: unit length and positive z
  %tr0 = insertvalue %struct.TrowbridgeReitz undef, float 0.25, 0
  %tr = insertvalue %struct.TrowbridgeReitz %tr0, float 0.5, 1
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.0, float 0.5)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %u = insertvalue %struct.Vec2f { float 0.375, float undef }, float 0.625, 1
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %wml = call float @pbrt_vec3_len(%struct.Vec3f %wm)
  %wmz = extractvalue %struct.Vec3f %wm, 2
  %ok3 = call i32 @near_f32(float %wml, float 1.0, float f0x358637BD)
  %wmz_pos = fcmp ogt float %wmz, 0.0
  %wmz_i = zext i1 %wmz_pos to i32
  call void @lml_test_assert_true(i32 %ok3, ptr @m_ok)
  call void @lml_test_assert_true(i32 %wmz_i, ptr @m_ok)

  ; v4 Sample_wm(.375, .625), anisotropic GGX: front, pole, back, grazing.
  %wm_0_0 = extractvalue %struct.Vec3f %wm, 0
  %ok_0_0 = call i32 @near_f32(float %wm_0_0, float f0x3E51C42A, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_0_0, ptr @m_ok)
  %wm_0_1 = extractvalue %struct.Vec3f %wm, 1
  %ok_0_1 = call i32 @near_f32(float %wm_0_1, float f0xBE98A3FB, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_0_1, ptr @m_ok)
  %wm_0_2 = extractvalue %struct.Vec3f %wm, 2
  %ok_0_2 = call i32 @near_f32(float %wm_0_2, float f0x3F6EAA4C, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_0_2, ptr @m_ok)
  ; A normalized FP32 normal can have z == 1 and nonzero x. v4 uses
  ; Sin2Theta = max(0, 1 - z*z), not x*x + y*y, even at this pole.
  %narrow = call float @pbrt_tr_d(%struct.TrowbridgeReitz {float f0x38D1B717, float f0x3EE66666}, %struct.Vec3f {float f0x3951B717, float 0.0, float 1.0})
  %pole = call i32 @near_f32(float %narrow, float f0x45DD0C6D, float f0x3A83126F)
  call void @lml_test_assert_true(i32 %pole, ptr @m_ok)
  %view1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f { float 0.0, float 0.0, float 1.0 })
  %ggx1 = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %view1, %struct.Vec2f %u)
  %wm_1_0 = extractvalue %struct.Vec3f %ggx1, 0
  %ok_1_0 = call i32 @near_f32(float %wm_1_0, float f0xBE0612B3, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_1_0, ptr @m_ok)
  %wm_1_1 = extractvalue %struct.Vec3f %ggx1, 1
  %ok_1_1 = call i32 @near_f32(float %wm_1_1, float f0xBE8612B6, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_1_1, ptr @m_ok)
  %wm_1_2 = extractvalue %struct.Vec3f %ggx1, 2
  %ok_1_2 = call i32 @near_f32(float %wm_1_2, float f0x3F74C867, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_1_2, ptr @m_ok)
  %view2 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f { float 1.0, float 0.0, float -0.25 })
  %ggx2 = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %view2, %struct.Vec2f %u)
  %wm_2_0 = extractvalue %struct.Vec3f %ggx2, 0
  %ok_2_0 = call i32 @near_f32(float %wm_2_0, float f0xBEBBC0A8, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_2_0, ptr @m_ok)
  %wm_2_1 = extractvalue %struct.Vec3f %ggx2, 1
  %ok_2_1 = call i32 @near_f32(float %wm_2_1, float f0x3ECFB3F1, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_2_1, ptr @m_ok)
  %wm_2_2 = extractvalue %struct.Vec3f %ggx2, 2
  %ok_2_2 = call i32 @near_f32(float %wm_2_2, float f0x3F5654F1, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_2_2, ptr @m_ok)
  %view3 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f { float 1.0, float 0.0, float 0.0 })
  %ggx3 = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %view3, %struct.Vec2f %u)
  %wm_3_0 = extractvalue %struct.Vec3f %ggx3, 0
  %ok_3_0 = call i32 @near_f32(float %wm_3_0, float f0x3F1048A8, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_3_0, ptr @m_ok)
  %wm_3_1 = extractvalue %struct.Vec3f %ggx3, 1
  %ok_3_1 = call i32 @near_f32(float %wm_3_1, float f0xBF0F8D8D, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_3_1, ptr @m_ok)
  %wm_3_2 = extractvalue %struct.Vec3f %ggx3, 2
  %ok_3_2 = call i32 @near_f32(float %wm_3_2, float f0x3F1B46BE, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_3_2, ptr @m_ok)

  ; HG isotropic (g=0) -> p == 1 / (4*pi) ~ 0.07957747
  %hgp = call float @pbrt_hg_p(float 0.5, float 0.0)
  %ok4 = call i32 @near_f32(float %hgp, float f0x3DA2F983, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok4, ptr @m_ok)
  %hgs = call float @pbrt_hg_sample(%struct.Vec3f %wo, float 0.5, %struct.Vec2f %u, ptr %wi_hg)
  %hgl = load %struct.Vec3f, ptr %wi_hg, align 4
  %hglen = call float @pbrt_vec3_len(%struct.Vec3f %hgl)
  %ok5 = call i32 @near_f32(float %hglen, float 1.0, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok5, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 11. Domain 2 Regression Tests: NaN Clamp, Quadratic, Interval, PC1D, Matrix, Bounds3, Noise
; ============================================================================
define internal void @t_edge_nan_mat_bounds() nounwind {
entry:
  %t0 = alloca float, align 4
  %t1 = alloca float, align 4
  %arr = alloca [2 x float], align 4
  %pc = alloca %struct.PiecewiseConstant1D, align 8
  %m3 = alloca %struct.SquareMatrix3, align 4
  %m3i = alloca %struct.SquareMatrix3, align 4
  %m4 = alloca %struct.SquareMatrix4, align 16
  %m4i = alloca %struct.SquareMatrix4, align 16
  %box = alloca %struct.Bounds3f, align 4
  call void @lml_test_begin(ptr @n_t11)

  ; 1. pbrt_clampf(NaN, lo, hi) == lo
  %cl_nan1 = call float @pbrt_clampf(float f0x7FC00000, float 0.0, float 1.0)
  %ok_cl1 = call i32 @near_f32(float %cl_nan1, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_cl1, ptr @m_ok)
  %cl_nan2 = call float @pbrt_clampf(float f0x7FC00000, float -2.0, float 5.0)
  %ok_cl2 = call i32 @near_f32(float %cl_nan2, float -2.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_cl2, ptr @m_ok)

  ; 2. pbrt_quadratic with NaN returns 0
  %qn1 = call i32 @pbrt_quadratic(float f0x7FC00000, float 1.0, float 1.0, ptr %t0, ptr %t1)
  %qn2 = call i32 @pbrt_quadratic(float 1.0, float f0x7FC00000, float 1.0, ptr %t0, ptr %t1)
  %qn_ok0 = icmp eq i32 %qn1, 0
  %qn_ok1 = icmp eq i32 %qn2, 0
  %qn_ok = and i1 %qn_ok0, %qn_ok1
  %qn_i = zext i1 %qn_ok to i32
  call void @lml_test_assert_true(i32 %qn_i, ptr @m_ok)

  ; 3. pbrt_find_interval_f32 with sz < 2 or null returns 0
  store float 1.0, ptr %arr, align 4
  %fi0 = call i32 @pbrt_find_interval_f32(ptr %arr, i32 0, float 0.5)
  %fi1 = call i32 @pbrt_find_interval_f32(ptr %arr, i32 1, float 0.5)
  %fi2 = call i32 @pbrt_find_interval_f32(ptr null, i32 4, float 0.5)
  %fio0 = icmp eq i32 %fi0, 0
  %fio1 = icmp eq i32 %fi1, 0
  %fio2 = icmp eq i32 %fi2, 0
  %fio01 = and i1 %fio0, %fio1
  %fio = and i1 %fio01, %fio2
  %fio_i = zext i1 %fio to i32
  call void @lml_test_assert_true(i32 %fio_i, ptr @m_ok)

  ; 4. pbrt_pc1d_init with n <= 0 returns 0
  %pc0 = call i32 @pbrt_pc1d_init(ptr %pc, ptr %arr, i32 0, float 0.0, float 1.0)
  %pcn = call i32 @pbrt_pc1d_init(ptr %pc, ptr %arr, i32 -3, float 0.0, float 1.0)
  %pco0 = icmp eq i32 %pc0, 0
  %pco1 = icmp eq i32 %pcn, 0
  %pco = and i1 %pco0, %pco1
  %pco_i = zext i1 %pco to i32
  call void @lml_test_assert_true(i32 %pco_i, ptr @m_ok)

  ; 5. Matrix3 & Matrix4 singular (zero) and NaN return 0
  call void @llvm.memset.p0.i64(ptr %m3, i8 0, i64 36, i1 false)
  %m3s = call i32 @pbrt_mat3_invert(ptr %m3, ptr %m3i)
  %m3_0 = getelementptr float, ptr %m3, i64 0
  %m3_4 = getelementptr float, ptr %m3, i64 4
  %m3_8 = getelementptr float, ptr %m3, i64 8
  store float f0x7FC00000, ptr %m3_0, align 4
  store float 1.0, ptr %m3_4, align 4
  store float 1.0, ptr %m3_8, align 4
  %m3n = call i32 @pbrt_mat3_invert(ptr %m3, ptr %m3i)

  call void @llvm.memset.p0.i64(ptr %m4, i8 0, i64 64, i1 false)
  %m4s = call i32 @pbrt_mat4_invert(ptr %m4, ptr %m4i)
  %m4_r0 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 0
  %m4_r1 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 1
  %m4_r2 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 2
  %m4_r3 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 3
  store <4 x float> <float f0x7FC00000, float 0.0, float 0.0, float 0.0>, ptr %m4_r0, align 16
  store <4 x float> <float 0.0, float 1.0, float 0.0, float 0.0>, ptr %m4_r1, align 16
  store <4 x float> <float 0.0, float 0.0, float 1.0, float 0.0>, ptr %m4_r2, align 16
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, ptr %m4_r3, align 16
  %m4n = call i32 @pbrt_mat4_invert(ptr %m4, ptr %m4i)

  ; A small but well-conditioned object far from the origin. The input
  ; is column-major PBRT scene data, inverted before transposition.
  store <4 x float> <float f0x3CF5C28F, float 0.0, float 0.0, float 0.0>, ptr %m4_r0, align 16
  store <4 x float> <float 0.0, float f0x3CF5C28F, float 0.0, float 0.0>, ptr %m4_r1, align 16
  store <4 x float> <float 0.0, float 0.0, float f0x3CF5C28F, float 0.0>, ptr %m4_r2, align 16
  store <4 x float> <float 1234.0, float -123.0, float 81.0, float 1.0>, ptr %m4_r3, align 16
  store %struct.SquareMatrix4 zeroinitializer, ptr %m4i, align 16
  %affine_ok = call i32 @pbrt_mat4_invert(ptr %m4, ptr %m4i)
  call void @lml_test_assert_true(i32 %affine_ok, ptr @m_ok)
  %translation = getelementptr float, ptr %m4i, i64 12
  %tx = load float, ptr %translation, align 4
  %back = fmul float %tx, f0x3CF5C28F
  %dx = fadd float %back, 1234.0
  %error_x = call float @llvm.fabs.f32(float %dx)
  %small_x = fcmp olt float %error_x, 0.000244140625
  %roundtrip_ok = zext i1 %small_x to i32
  call void @lml_test_assert_true(i32 %roundtrip_ok, ptr @m_ok)

  ; Translating the object must not change its inverse-transpose basis.
  store <4 x float> <float 0.75, float 0.0, float 0.5, float 0.0>, ptr %m4_r0, align 16
  store <4 x float> <float 0.0, float 1.0, float 0.0, float 0.0>, ptr %m4_r1, align 16
  store <4 x float> <float -0.5, float 0.0, float 0.75, float 0.0>, ptr %m4_r2, align 16
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, ptr %m4_r3, align 16
  %near_valid = call i32 @pbrt_mat4_invert(ptr %m4, ptr %m4i)
  call void @lml_test_assert_true(i32 %near_valid, ptr @m_ok)
  %near_basis = load float, ptr %m4i, align 4
  store <4 x float> <float 0.0, float 1.0, float 0.0, float 1.0>, ptr %m4_r1, align 16
  store <4 x float> <float -0.5, float 0.0, float 0.75, float 128.0>, ptr %m4_r2, align 16
  %far_valid = call i32 @pbrt_mat4_invert(ptr %m4, ptr %m4i)
  call void @lml_test_assert_true(i32 %far_valid, ptr @m_ok)
  %far_basis = load float, ptr %m4i, align 4
  %same_basis = fcmp oeq float %near_basis, %far_basis
  %basis_ok = zext i1 %same_basis to i32
  call void @lml_test_assert_true(i32 %basis_ok, ptr @m_ok)


  %mo0 = icmp eq i32 %m3s, 0
  %mo1 = icmp eq i32 %m3n, 0
  %mo2 = icmp eq i32 %m4s, 0
  %mo3 = icmp eq i32 %m4n, 0
  %mo01 = and i1 %mo0, %mo1
  %mo23 = and i1 %mo2, %mo3
  %mo = and i1 %mo01, %mo23
  %mo_i = zext i1 %mo to i32
  call void @lml_test_assert_true(i32 %mo_i, ptr @m_ok)

  ; 6. Bounds3 IntersectP with NaN ray_o, inv_d, ray_tmax returns 0 (miss)
  %b_lo = call %struct.Vec3f @pbrt_vec3_make(float -1.0, float -1.0, float -1.0)
  %b_hi = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %bx0 = insertvalue %struct.Bounds3f undef, %struct.Vec3f %b_lo, 0
  %bx1 = insertvalue %struct.Bounds3f %bx0, %struct.Vec3f %b_hi, 1
  store %struct.Bounds3f %bx1, ptr %box, align 4

  %ro_ok = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -5.0)
  %ro_nan = call %struct.Vec3f @pbrt_vec3_make(float f0x7FC00000, float 0.0, float -5.0)
  %id_ok = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %id_nan = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float f0x7FC00000, float 1.0)
  %bn_h1 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro_nan, %struct.Vec3f %id_ok, float 100.0, i32 0)
  %bn_h2 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro_ok, %struct.Vec3f %id_nan, float 100.0, i32 0)
  %bn_h3 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro_ok, %struct.Vec3f %id_ok, float f0x7FC00000, i32 0)
  %bh1 = icmp eq i32 %bn_h1, 0
  %bh2 = icmp eq i32 %bn_h2, 0
  %bh3 = icmp eq i32 %bn_h3, 0
  %bh12 = and i1 %bh1, %bh2
  %bh = and i1 %bh12, %bh3
  %bh_i = zext i1 %bh to i32
  call void @lml_test_assert_true(i32 %bh_i, ptr @m_ok)

  ; 7. Noise3 with NaN / Inf / huge float returns 0.0 cleanly (no UB)
  %nn1 = call float @pbrt_perlin_noise3(float f0x7FC00000, float 0.0, float 0.0)
  %nn2 = call float @pbrt_perlin_noise3(float f0x7F800000, float 0.0, float 0.0)
  %nn3 = call float @pbrt_perlin_noise3(float f0x60800000, float 0.0, float 0.0)
  %n_ok1 = call i32 @near_f32(float %nn1, float 0.0, float 0.0)
  %n_ok2 = call i32 @near_f32(float %nn2, float 0.0, float 0.0)
  %n_ok3 = call i32 @near_f32(float %nn3, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %n_ok1, ptr @m_ok)
  call void @lml_test_assert_true(i32 %n_ok2, ptr @m_ok)
  call void @lml_test_assert_true(i32 %n_ok3, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 12. Domain 2 Regression Tests: Halton/Sobol, HG PDF Parity, Spectrum, RGB2Spec, MIS
; ============================================================================
; Same tilted-frame CPU HG samples as C, C# and v4o. The unclipped
; phase angle supplies the density, while the spherical direction is clipped.
@n_hg_samples = private unnamed_addr constant [19 x i8] c"math/phase_samples\00"

define internal void @check_hg(float %g, float %u, float %v, float %x, float %y, float %z, float %pdf) nounwind {
entry:
  %out = alloca %struct.Vec3f, align 4
  %s0 = insertvalue %struct.Vec2f poison, float %u, 0
  %s = insertvalue %struct.Vec2f %s0, float %v, 1
  %p = call float @pbrt_hg_sample(%struct.Vec3f { float f0x3EB851EC, float f0x3EF5C28F, float f0x3F4CCCCD },
                                   float %g, %struct.Vec2f %s, ptr %out)
  %wi = load %struct.Vec3f, ptr %out, align 4
  %rx = extractvalue %struct.Vec3f %wi, 0
  %ry = extractvalue %struct.Vec3f %wi, 1
  %rz = extractvalue %struct.Vec3f %wi, 2
  %cx = fcmp oeq float %rx, %x
  %cy = fcmp oeq float %ry, %y
  %cz = fcmp oeq float %rz, %z
  %cp = fcmp oeq float %p, %pdf
  %xy = and i1 %cx, %cy
  %xyz = and i1 %xy, %cz
  %dir = zext i1 %xyz to i32
  %density = zext i1 %cp to i32
  call void @lml_test_assert_true(i32 %dir, ptr @m_ok)
  call void @lml_test_assert_true(i32 %density, ptr @m_ok)
  ret void
}

define internal void @t_hg_samples() nounwind {
entry:
  call void @lml_test_begin(ptr @n_hg_samples)
  call void @check_hg(float 0.0, float f0x3F6F3B64, float f0x3EA3D70A,
                      float f0xBF0D2426, float f0xBBD47200, float f0xBF559213, float f0x3DA2F983)
  call void @check_hg(float 0.0, float 0.125, float 0.5625,
                      float f0xBE8BAB3B, float f0x3E4AB182, float f0x3F710581, float f0x3DA2F983)
  call void @check_hg(float f0x3A83126F, float 0.0, float f0x3DCCCCCD,
                      float f0xBEB851EC, float f0xBEF5C28F, float f0xBF4CCCCD, float f0x3DA376E3)
  call void @check_hg(float f0x3F266666, float f0x3F6F3B64, float f0x3EA3D70A,
                      float f0xBEBE37E2, float f0x3F6D21AC, float f0xBD80B898, float f0x3CA10FDE)
  call void @check_hg(float f0xBF333333, float 0.125, float 0.5625,
                      float f0xBF35B276, float f0xBDFA3AB3, float f0x3F319B11, float f0x3D064DF6)
  call void @check_hg(float f0x3F7D70A4, float 1.0, float f0x3DCCCCCD,
                      float f0x3EB93CE9, float f0x3EF655A0, float f0x3F4C6B89, float f0x3952B5A4)
  call void @check_hg(float f0xBF7D70A4, float 0.0, float f0x3DCCCCCD,
                      float f0xBEB7669F, float f0xBEF52F12, float f0xBF4D2DB7, float f0x3952B5A4)
  call void @lml_test_end()
  ret void
}

define internal void @t_edge_ld_hg_spec() nounwind {
entry:
  %wi_hg = alloca %struct.Vec3f, align 4
  %pw1 = alloca [2 x float], align 4
  %pw_dup = alloca [4 x float], align 4
  call void @lml_test_begin(ptr @n_t12)

  ; 1. Halton base_idx >= 1000, negative base_idx, huge a_in
  %ri_w = call float @pbrt_radical_inverse_indexed(i32 1000, i64 1) ; wraps to base 2 -> 0.5
  %ok_riw = call i32 @near_f32(float %ri_w, float 0.5, float 0.0)
  call void @lml_test_assert_true(i32 %ok_riw, ptr @m_ok)
  %ri_neg = call float @pbrt_radical_inverse_indexed(i32 -1, i64 7)
  %ri_big = call float @pbrt_radical_inverse_indexed(i32 999, i64 -1)
  %rnb0 = fcmp oge float %ri_neg, 0.0
  %rnb1 = fcmp olt float %ri_neg, 1.0
  %rbb0 = fcmp oge float %ri_big, 0.0
  %rbb1 = fcmp olt float %ri_big, 1.0
  %rn_ok = and i1 %rnb0, %rnb1
  %rb_ok = and i1 %rbb0, %rbb1
  %r_both = and i1 %rn_ok, %rb_ok
  %r_bi = zext i1 %r_both to i32
  call void @lml_test_assert_true(i32 %r_bi, ptr @m_ok)

  ; 2. Sobol dim >= 1024 and a_in >= 2^52 (52-bit mask)
  %sb_w = call float @pbrt_sobol_sample(i64 1, i32 1024, i32 0, i32 0) ; dim 1024 -> 0 -> 0.5
  %sb_m0 = call float @pbrt_sobol_sample(i64 4503599627370496, i32 0, i32 0, i32 0) ; 2^52 masked -> 0 -> 0.0
  %sb_m1 = call float @pbrt_sobol_sample(i64 4503599627370497, i32 0, i32 0, i32 0) ; 2^52+1 masked -> 1 -> 0.5
  %ok_sbw = call i32 @near_f32(float %sb_w, float 0.5, float 0.0)
  %ok_sbm0 = call i32 @near_f32(float %sb_m0, float 0.0, float 0.0)
  %ok_sbm1 = call i32 @near_f32(float %sb_m1, float 0.5, float 0.0)
  call void @lml_test_assert_true(i32 %ok_sbw, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_sbm0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_sbm1, ptr @m_ok)

  ; 3. HG PDF parity for g = 0.8, g = -0.8, and clamping for g = +1.0, g = -1.0
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float -0.5, float 0.75)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %u = insertvalue %struct.Vec2f { float 0.75, float undef }, float 0.25, 1
  %pdf_p = call float @pbrt_hg_sample(%struct.Vec3f %wo, float f0x3F4CCCCD, %struct.Vec2f %u, ptr %wi_hg) ; g = 0.8
  %wi_p = load %struct.Vec3f, ptr %wi_hg, align 4
  %ct_p = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wi_p)
  %ref_p = call float @pbrt_hg_p(float %ct_p, float f0x3F4CCCCD)
  %ok_hgp = call i32 @near_f32(float %pdf_p, float %ref_p, float f0x37000000) ; < 7.6e-6
  call void @lml_test_assert_true(i32 %ok_hgp, ptr @m_ok)

  %pdf_n = call float @pbrt_hg_sample(%struct.Vec3f %wo, float f0xBF4CCCCD, %struct.Vec2f %u, ptr %wi_hg) ; g = -0.8
  %wi_n = load %struct.Vec3f, ptr %wi_hg, align 4
  %ct_n = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wi_n)
  %ref_n = call float @pbrt_hg_p(float %ct_n, float f0xBF4CCCCD)
  %ok_hgn = call i32 @near_f32(float %pdf_n, float %ref_n, float f0x37000000)
  call void @lml_test_assert_true(i32 %ok_hgn, ptr @m_ok)

  %pdf_p1 = call float @pbrt_hg_sample(%struct.Vec3f %wo, float 1.0, %struct.Vec2f %u, ptr %wi_hg)
  %pdf_m1 = call float @pbrt_hg_sample(%struct.Vec3f %wo, float -1.0, %struct.Vec2f %u, ptr %wi_hg)
  %hp1_ok0 = fcmp ogt float %pdf_p1, 0.0
  %hp1_ok1 = fcmp olt float %pdf_p1, f0x7F800000
  %hm1_ok0 = fcmp ogt float %pdf_m1, 0.0
  %hm1_ok1 = fcmp olt float %pdf_m1, f0x7F800000
  %h1a = and i1 %hp1_ok0, %hp1_ok1
  %h1b = and i1 %hm1_ok0, %hm1_ok1
  %h1_ok = and i1 %h1a, %h1b
  %h1_i = zext i1 %h1_ok to i32
  call void @lml_test_assert_true(i32 %h1_i, ptr @m_ok)

  ; 4. PiecewiseLinearSpectrum edge cases: nfloats=2, nfloats=0, NaN lambda, duplicate lambda
  %pw1_0 = getelementptr [2 x float], ptr %pw1, i64 0, i64 0
  %pw1_1 = getelementptr [2 x float], ptr %pw1, i64 0, i64 1
  store float 550.0, ptr %pw1_0, align 4
  store float 2.5, ptr %pw1_1, align 4
  %pl_hit = call float @pbrt_piecewise_linear_eval(ptr %pw1_0, i32 2, float 550.0)
  %pl_miss = call float @pbrt_piecewise_linear_eval(ptr %pw1_0, i32 2, float 500.0)
  %pl_zero = call float @pbrt_piecewise_linear_eval(ptr %pw1_0, i32 0, float 550.0)
  %pl_nan = call float @pbrt_piecewise_linear_eval(ptr %pw1_0, i32 2, float f0x7FC00000)
  %ok_plh = call i32 @near_f32(float %pl_hit, float 2.5, float 0.0)
  %ok_plm = call i32 @near_f32(float %pl_miss, float 0.0, float 0.0)
  %ok_plz = call i32 @near_f32(float %pl_zero, float 0.0, float 0.0)
  %ok_pln = call i32 @near_f32(float %pl_nan, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_plh, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_plm, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_plz, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_pln, ptr @m_ok)

  %pd0 = getelementptr [4 x float], ptr %pw_dup, i64 0, i64 0
  %pd1 = getelementptr [4 x float], ptr %pw_dup, i64 0, i64 1
  %pd2 = getelementptr [4 x float], ptr %pw_dup, i64 0, i64 2
  %pd3 = getelementptr [4 x float], ptr %pw_dup, i64 0, i64 3
  store float 500.0, ptr %pd0, align 4
  store float 2.0, ptr %pd1, align 4
  store float 500.0, ptr %pd2, align 4
  store float 4.0, ptr %pd3, align 4
  %pl_dup = call float @pbrt_piecewise_linear_eval(ptr %pd0, i32 4, float 500.0)
  %ok_pld = call i32 @near_f32(float %pl_dup, float 2.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_pld, ptr @m_ok)

  ; 5. RGB2Spec out-of-range (negative / >1 / 0 / 1) produces finite values in [0, 1]
  %srgb = call ptr @pbrt_colorspace_srgb()
  %tbl_p = getelementptr %struct.RGBColorSpace, ptr %srgb, i64 0, i32 7
  %tbl = load ptr, ptr %tbl_p, align 8
  %c_neg = call %struct.Vec3f @pbrt_vec3_make(float -0.5, float -1.0, float 0.25)
  %c_hi = call %struct.Vec3f @pbrt_vec3_make(float 2.0, float 1.5, float 0.5)
  %c_z = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  %c_o = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %p_neg = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %c_neg)
  %p_hi = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %c_hi)
  %p_z = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %c_z)
  %p_o = call %struct.RGBSigmoidPoly @pbrt_rgb2spec_eval(ptr %tbl, %struct.Vec3f %c_o)
  %lams = insertelement <4 x float> <float 450.0, float 520.0, float 600.0, float 680.0>, float 680.0, i32 3
  %s_neg = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %p_neg, <4 x float> %lams)
  %s_hi = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %p_hi, <4 x float> %lams)
  %s_z = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %p_z, <4 x float> %lams)
  %s_o = call <4 x float> @pbrt_rgb_sigmoid_poly_sample4(%struct.RGBSigmoidPoly %p_o, <4 x float> %lams)
  %sn0 = extractelement <4 x float> %s_neg, i32 0
  %sh0 = extractelement <4 x float> %s_hi, i32 0
  %sz0 = extractelement <4 x float> %s_z, i32 0
  %so0 = extractelement <4 x float> %s_o, i32 0
  %ok_sn = fcmp oge float %sn0, 0.0
  %ok_sn2 = fcmp ole float %sn0, 1.0
  %ok_sh = fcmp oge float %sh0, 0.0
  %ok_sh2 = fcmp ole float %sh0, 1.0
  %ok_sz = call i32 @near_f32(float %sz0, float 0.0, float f0x358637BD)
  %ok_so = call i32 @near_f32(float %so0, float 1.0, float f0x358637BD)
  %rg_a = and i1 %ok_sn, %ok_sn2
  %rg_b = and i1 %ok_sh, %ok_sh2
  %rg_ab = and i1 %rg_a, %rg_b
  %rg_i = zext i1 %rg_ab to i32
  call void @lml_test_assert_true(i32 %rg_i, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_sz, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_so, ptr @m_ok)

  ; 6. MIS Balance/Power Heuristic, UniformConePDF, Blackbody edge cases
  %bh0 = call float @pbrt_balance_heuristic(i32 1, float 0.0, i32 1, float 0.0)
  %bh_inf = call float @pbrt_balance_heuristic(i32 1, float f0x7F800000, i32 1, float 1.0)
  %ph0 = call float @pbrt_power_heuristic(i32 1, float 0.0, i32 1, float 0.0)
  ; v4: IsInf(f*f) takes precedence even if the other square overflows.
  %ph_num = call float @pbrt_power_heuristic(i32 1, float f0x5F800000, i32 1, float 1.0)
  %ph_den = call float @pbrt_power_heuristic(i32 1, float 1.0, i32 1, float f0x5F800000)
  %ph_big = call float @pbrt_power_heuristic(i32 1, float f0x60800000, i32 1, float f0x60800000)
  %ph_inf = call float @pbrt_power_heuristic(i32 1, float f0x7F800000, i32 1, float 1.0)
  %uc1 = call float @pbrt_uniform_cone_pdf(float 1.0)
  %bb0 = call float @pbrt_blackbody(float 0.0, float 5000.0)
  %ok_bh0 = call i32 @near_f32(float %bh0, float 0.0, float 0.0)
  %ok_bhi = call i32 @near_f32(float %bh_inf, float 1.0, float 0.0)
  %ok_ph0 = call i32 @near_f32(float %ph0, float 0.0, float 0.0)
  %num_ok = call i32 @near_f32(float %ph_num, float 1.0, float 0.0)
  %den_ok = call i32 @near_f32(float %ph_den, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %num_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %den_ok, ptr @m_ok)
  %ok_phb = call i32 @near_f32(float %ph_big, float 1.0, float 0.0)
  %ok_phi = call i32 @near_f32(float %ph_inf, float 1.0, float 0.0)
  %ok_uc1 = call i32 @near_f32(float %uc1, float 0.0, float 0.0)
  %ok_bb0 = call i32 @near_f32(float %bb0, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_bh0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_bhi, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_ph0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_phb, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_phi, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_uc1, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_bb0, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; 13. Linear & Bilinear zero-weight and degenerate-edge sampling / inversion (#571)
define internal void @t_linear_bilinear_zero_weights() nounwind {
entry:
  %zeros = alloca [4 x float], align 4
  %edge = alloca [4 x float], align 4
  %nonz = alloca [4 x float], align 4
  call void @lml_test_begin(ptr @n_t13)

  ; Zero-weight 1D linear sampling falls back to uniform [0, 1).
  %lp0 = call float @pbrt_linear_pdf(float 0.25, float 0.0, float 0.0)
  %sl0 = call float @pbrt_sample_linear(float 0.25, float 0.0, float 0.0)
  %il0 = call float @pbrt_invert_linear_sample(float 0.25, float 0.0, float 0.0)
  %sl_z = call float @pbrt_sample_linear(float 0.0, float 0.0, float 0.0)
  %sl_1 = call float @pbrt_sample_linear(float 1.0, float 0.0, float 0.0)
  %ok_lp0 = call i32 @near_f32(float %lp0, float 1.0, float 0.0)
  %ok_sl0 = call i32 @near_f32(float %sl0, float 0.25, float f0x358637BD)
  %ok_il0 = call i32 @near_f32(float %il0, float 0.25, float f0x358637BD)
  %ok_slz = call i32 @near_f32(float %sl_z, float 0.0, float 0.0)
  %ok_sl1 = call i32 @near_f32(float %sl_1, float f0x3F7FFFFF, float 0.0)
  call void @lml_test_assert_true(i32 %ok_lp0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_sl0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_il0, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_slz, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_sl1, ptr @m_ok)

  ; All-zero bilinear weights fall back to uniform [0, 1)^2.
  %z0 = getelementptr [4 x float], ptr %zeros, i64 0, i64 0
  %z1 = getelementptr [4 x float], ptr %zeros, i64 0, i64 1
  %z2 = getelementptr [4 x float], ptr %zeros, i64 0, i64 2
  %z3 = getelementptr [4 x float], ptr %zeros, i64 0, i64 3
  store float 0.0, ptr %z0, align 4
  store float 0.0, ptr %z1, align 4
  store float 0.0, ptr %z2, align 4
  store float 0.0, ptr %z3, align 4

  ; u = (0.0, 0.0)
  %pz0 = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f zeroinitializer, ptr %z0)
  %pz0x = extractvalue %struct.Vec2f %pz0, 0
  %pz0y = extractvalue %struct.Vec2f %pz0, 1
  %bpz0 = call float @pbrt_bilinear_pdf(%struct.Vec2f %pz0, ptr %z0)
  %upz0 = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pz0, ptr %z0)
  %upz0x = extractvalue %struct.Vec2f %upz0, 0
  %upz0y = extractvalue %struct.Vec2f %upz0, 1
  %ok_z0a = call i32 @near_f32(float %pz0x, float 0.0, float 0.0)
  %ok_z0b = call i32 @near_f32(float %pz0y, float 0.0, float 0.0)
  %ok_z0c = call i32 @near_f32(float %bpz0, float 1.0, float 0.0)
  %ok_z0d = call i32 @near_f32(float %upz0x, float 0.0, float 0.0)
  %ok_z0e = call i32 @near_f32(float %upz0y, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_z0a, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z0b, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z0c, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z0d, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z0e, ptr @m_ok)

  ; u = (0.3, 0.7)
  %u37_0 = insertvalue %struct.Vec2f poison, float f0x3E99999A, 0
  %u37 = insertvalue %struct.Vec2f %u37_0, float f0x3F333333, 1
  %pz1 = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u37, ptr %z0)
  %pz1x = extractvalue %struct.Vec2f %pz1, 0
  %pz1y = extractvalue %struct.Vec2f %pz1, 1
  %bpz1 = call float @pbrt_bilinear_pdf(%struct.Vec2f %pz1, ptr %z0)
  %upz1 = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pz1, ptr %z0)
  %upz1x = extractvalue %struct.Vec2f %upz1, 0
  %upz1y = extractvalue %struct.Vec2f %upz1, 1
  %ok_z1a = call i32 @near_f32(float %pz1x, float f0x3E99999A, float f0x358637BD)
  %ok_z1b = call i32 @near_f32(float %pz1y, float f0x3F333333, float f0x358637BD)
  %ok_z1c = call i32 @near_f32(float %bpz1, float 1.0, float 0.0)
  %ok_z1d = call i32 @near_f32(float %upz1x, float f0x3E99999A, float f0x358637BD)
  %ok_z1e = call i32 @near_f32(float %upz1y, float f0x3F333333, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_z1a, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1b, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1c, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1d, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1e, ptr @m_ok)

  ; u = (0.99, 0.01)
  %u99_0 = insertvalue %struct.Vec2f poison, float f0x3F7D70A4, 0
  %u99 = insertvalue %struct.Vec2f %u99_0, float f0x3C23D70A, 1
  %pz2 = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u99, ptr %z0)
  %pz2x = extractvalue %struct.Vec2f %pz2, 0
  %pz2y = extractvalue %struct.Vec2f %pz2, 1
  %bpz2 = call float @pbrt_bilinear_pdf(%struct.Vec2f %pz2, ptr %z0)
  %upz2 = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pz2, ptr %z0)
  %upz2x = extractvalue %struct.Vec2f %upz2, 0
  %upz2y = extractvalue %struct.Vec2f %upz2, 1
  %ok_z2a = call i32 @near_f32(float %pz2x, float f0x3F7D70A4, float f0x358637BD)
  %ok_z2b = call i32 @near_f32(float %pz2y, float f0x3C23D70A, float f0x358637BD)
  %ok_z2c = call i32 @near_f32(float %bpz2, float 1.0, float 0.0)
  %ok_z2d = call i32 @near_f32(float %upz2x, float f0x3F7D70A4, float f0x358637BD)
  %ok_z2e = call i32 @near_f32(float %upz2y, float f0x3C23D70A, float f0x358637BD)
  call void @lml_test_assert_true(i32 %ok_z2a, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z2b, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z2c, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z2d, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z2e, ptr @m_ok)

  ; Degenerate zero-weight edge: w = {0, 0, 1, 1} at u = (0.4, 0.0) -> p = (0.4, 0.0)
  %e0 = getelementptr [4 x float], ptr %edge, i64 0, i64 0
  %e1 = getelementptr [4 x float], ptr %edge, i64 0, i64 1
  %e2 = getelementptr [4 x float], ptr %edge, i64 0, i64 2
  %e3 = getelementptr [4 x float], ptr %edge, i64 0, i64 3
  store float 0.0, ptr %e0, align 4
  store float 0.0, ptr %e1, align 4
  store float 1.0, ptr %e2, align 4
  store float 1.0, ptr %e3, align 4
  %u40_0 = insertvalue %struct.Vec2f poison, float f0x3ECCCCCD, 0
  %u40 = insertvalue %struct.Vec2f %u40_0, float 0.0, 1
  %pe = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u40, ptr %e0)
  %pex = extractvalue %struct.Vec2f %pe, 0
  %pey = extractvalue %struct.Vec2f %pe, 1
  %upe = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pe, ptr %e0)
  %upex = extractvalue %struct.Vec2f %upe, 0
  %upey = extractvalue %struct.Vec2f %upe, 1
  %ok_ea = call i32 @near_f32(float %pex, float f0x3ECCCCCD, float f0x358637BD)
  %ok_eb = call i32 @near_f32(float %pey, float 0.0, float 0.0)
  %ok_ec = call i32 @near_f32(float %upex, float f0x3ECCCCCD, float f0x358637BD)
  %ok_ed = call i32 @near_f32(float %upey, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_ea, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_eb, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_ec, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_ed, ptr @m_ok)

  ; At y = 0, a nonzero right corner gives CDF(x) = x^2, even when
  ; scaling the entire patch by its largest weight would erase that row.
  %tiny_row = call float @lml_next_float_up(float 0.0)
  store float %tiny_row, ptr %e1, align 4
  store float f0x5D800000, ptr %e2, align 4
  %pt = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f { float 0.25, float 0.0 }, ptr %e0)
  %tx = extractvalue %struct.Vec2f %pt, 0
  %ty = extractvalue %struct.Vec2f %pt, 1
  %it = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f { float 0.5, float 0.0 }, ptr %e0)
  %ix = extractvalue %struct.Vec2f %it, 0
  %ok_tx = call i32 @near_f32(float %tx, float 0.5, float 0.0)
  %ok_ty = call i32 @near_f32(float %ty, float 0.0, float 0.0)
  %ok_ix = call i32 @near_f32(float %ix, float 0.25, float 0.0)
  call void @lml_test_assert_true(i32 %ok_tx, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_ty, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_ix, ptr @m_ok)

  ; Non-zero bilinear round-trip: w = {1, 2, 3, 4} at u = (0.3, 0.7)
  %nz0 = getelementptr [4 x float], ptr %nonz, i64 0, i64 0
  %nz1 = getelementptr [4 x float], ptr %nonz, i64 0, i64 1
  %nz2 = getelementptr [4 x float], ptr %nonz, i64 0, i64 2
  %nz3 = getelementptr [4 x float], ptr %nonz, i64 0, i64 3
  store float 1.0, ptr %nz0, align 4
  store float 2.0, ptr %nz1, align 4
  store float 3.0, ptr %nz2, align 4
  store float 4.0, ptr %nz3, align 4
  %pnz = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u37, ptr %nz0)
  %upnz = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pnz, ptr %nz0)
  %upnzx = extractvalue %struct.Vec2f %upnz, 0
  %upnzy = extractvalue %struct.Vec2f %upnz, 1
  %ok_nza = call i32 @near_f32(float %upnzx, float f0x3E99999A, float f0x3727C5AC)
  %ok_nzb = call i32 @near_f32(float %upnzy, float f0x3F333333, float f0x3727C5AC)
  call void @lml_test_assert_true(i32 %ok_nza, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_nzb, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 14. Bit-Exact 8-Wide Transposed SIMD Sobol Parity vs Scalar Sobol
; ============================================================================
@g_sobol_test_idx = private unnamed_addr constant [9 x i64] [
  i64 0, i64 1, i64 7, i64 42, i64 1023, i64 65537,
  i64 3022414830240103, i64 4503599627370495, i64 4503599627370497
], align 8

define internal void @t_sobol_simd8() nounwind {
entry:
  %vbuf = alloca [8 x float], align 32
  %sbuf = alloca [8 x i32], align 32
  call void @lml_test_begin(ptr @n_t14)
  br label %idx_loop

idx_loop:
  %ii = phi i64 [ 0, %entry ], [ %ii_next, %idx_done ]
  %idx_end = icmp uge i64 %ii, 9
  br i1 %idx_end, label %test_seed0, label %idx_body

idx_body:
  %ip = getelementptr inbounds [9 x i64], ptr @g_sobol_test_idx, i64 0, i64 %ii
  %a = load i64, ptr %ip, align 8
  br label %blk_loop

blk_loop:
  ; Test all 128 blocks (dims 0..1023, including dims 0-1) + wrapped blocks 128..131
  %blk = phi i32 [ 0, %idx_body ], [ %blk_next, %blk_done ]
  %blk_end = icmp sge i32 %blk, 132
  br i1 %blk_end, label %idx_done, label %build_seeds

build_seeds:
  %sl = phi i32 [ 0, %blk_loop ], [ %sl_n, %build_seeds ]
  %svec = phi <8 x i32> [ zeroinitializer, %blk_loop ], [ %svec_n, %build_seeds ]
  %b_base = shl i32 %blk, 3
  %dim_s = add i32 %b_base, %sl
  %ii32 = trunc i64 %ii to i32
  %s_mix0 = mul i32 %dim_s, -1640531527
  %s_mix1 = mul i32 %ii32, 2246822519
  %sd_v = xor i32 %s_mix0, %s_mix1
  %sl64 = zext nneg i32 %sl to i64
  %sdp = getelementptr inbounds [8 x i32], ptr %sbuf, i64 0, i64 %sl64
  store i32 %sd_v, ptr %sdp, align 4
  %svec_n = insertelement <8 x i32> %svec, i32 %sd_v, i32 %sl
  %sl_n = add nuw nsw i32 %sl, 1
  %sl_more = icmp slt i32 %sl_n, 8
  br i1 %sl_more, label %build_seeds, label %check_scr

check_scr:
  %v_scr = call <8 x float> @pbrt_sobol_sample_block8(i64 %a, i32 %blk, <8 x i32> %svec_n, i32 1)
  store <8 x float> %v_scr, ptr %vbuf, align 32
  br label %cmp_scr

cmp_scr:
  %cl = phi i32 [ 0, %check_scr ], [ %cl_n, %cmp_scr ]
  %cl64 = zext nneg i32 %cl to i64
  %vp = getelementptr inbounds [8 x float], ptr %vbuf, i64 0, i64 %cl64
  %sp = getelementptr inbounds [8 x i32], ptr %sbuf, i64 0, i64 %cl64
  %got_f = load float, ptr %vp, align 4
  %sd_c = load i32, ptr %sp, align 4
  %dim_c = add i32 %b_base, %cl
  %ref_f = call float @pbrt_sobol_sample(i64 %a, i32 %dim_c, i32 %sd_c, i32 1)
  %got_u = bitcast float %got_f to i32
  %ref_u = bitcast float %ref_f to i32
  %eq_s = icmp eq i32 %got_u, %ref_u
  %eq_si = zext i1 %eq_s to i32
  call void @lml_test_assert_true(i32 %eq_si, ptr @m_ok)
  %cl_n = add nuw nsw i32 %cl, 1
  %cl_more = icmp slt i32 %cl_n, 8
  br i1 %cl_more, label %cmp_scr, label %check_raw

check_raw:
  %v_raw = call <8 x float> @pbrt_sobol_sample_block8(i64 %a, i32 %blk, <8 x i32> zeroinitializer, i32 0)
  store <8 x float> %v_raw, ptr %vbuf, align 32
  br label %cmp_raw

cmp_raw:
  %rl = phi i32 [ 0, %check_raw ], [ %rl_n, %cmp_raw ]
  %rl64 = zext nneg i32 %rl to i64
  %rvp = getelementptr inbounds [8 x float], ptr %vbuf, i64 0, i64 %rl64
  %rgot_f = load float, ptr %rvp, align 4
  %rdim_c = add i32 %b_base, %rl
  %rref_f = call float @pbrt_sobol_sample(i64 %a, i32 %rdim_c, i32 0, i32 0)
  %rgot_u = bitcast float %rgot_f to i32
  %rref_u = bitcast float %rref_f to i32
  %req_s = icmp eq i32 %rgot_u, %rref_u
  %req_si = zext i1 %req_s to i32
  call void @lml_test_assert_true(i32 %req_si, ptr @m_ok)
  %rl_n = add nuw nsw i32 %rl, 1
  %rl_more = icmp slt i32 %rl_n, 8
  br i1 %rl_more, label %cmp_raw, label %blk_done

blk_done:
  %blk_next = add nuw nsw i32 %blk, 1
  br label %blk_loop

idx_done:
  %ii_next = add nuw nsw i64 %ii, 1
  br label %idx_loop

test_seed0:
  ; Verify precomputed seed-0 dim hash cache across blocks 0..127 for a=123456789
  br label %s0_blk

s0_blk:
  %sb = phi i32 [ 0, %test_seed0 ], [ %sb_next, %s0_blk_done ]
  %sb_end = icmp sge i32 %sb, 128
  br i1 %sb_end, label %done, label %s0_eval

s0_eval:
  %v_s0 = call <8 x float> @pbrt_sobol_sample_block8_seed0(i64 123456789, i32 %sb)
  store <8 x float> %v_s0, ptr %vbuf, align 32
  %s0_base = shl i32 %sb, 3
  br label %s0_cmp

s0_cmp:
  %kl = phi i32 [ 0, %s0_eval ], [ %kl_n, %s0_cmp ]
  %kl64 = zext nneg i32 %kl to i64
  %kvp = getelementptr inbounds [8 x float], ptr %vbuf, i64 0, i64 %kl64
  %kgot = load float, ptr %kvp, align 4
  %kdim = add i32 %s0_base, %kl
  %kdim64 = zext nneg i32 %kdim to i64
  %kh64 = call i64 @lml_hash_u64(i64 %kdim64, i64 0)
  %kh32 = trunc i64 %kh64 to i32
  %kref = call float @pbrt_sobol_sample(i64 123456789, i32 %kdim, i32 %kh32, i32 1)
  %kgot_u = bitcast float %kgot to i32
  %kref_u = bitcast float %kref to i32
  %keq = icmp eq i32 %kgot_u, %kref_u
  %keqi = zext i1 %keq to i32
  call void @lml_test_assert_true(i32 %keqi, ptr @m_ok)
  %kl_n = add nuw nsw i32 %kl, 1
  %kl_more = icmp slt i32 %kl_n, 8
  br i1 %kl_more, label %s0_cmp, label %s0_blk_done

s0_blk_done:
  %sb_next = add nuw nsw i32 %sb, 1
  br label %s0_blk

done:
  call void @lml_test_end()
  ret void
}

; Fixed +Z frame, phi=pi/4. Unit length and PDF reciprocity alone cannot
; detect replacing the inverse-CDF coordinate by 1-u.
@n_hg_ref = private unnamed_addr constant [28 x i8] c"math/hg_quantiles_and_means\00", align 1

define internal void @check_hg_quantile(float %g, float %u, float %xy, float %z, float %density) nounwind {
entry:
  %out = alloca %struct.Vec3f, align 4
  %uv = insertvalue %struct.Vec2f {float poison, float 0.125}, float %u, 0
  %pdf = call float @pbrt_hg_sample(%struct.Vec3f {float 0.0, float 0.0, float 1.0}, float %g, %struct.Vec2f %uv, ptr %out)
  %v = load %struct.Vec3f, ptr %out, align 4
  %vx = extractvalue %struct.Vec3f %v, 0
  %vy = extractvalue %struct.Vec3f %v, 1
  %vz = extractvalue %struct.Vec3f %v, 2
  %x_ok = call i32 @near_f32(float %vx, float %xy, float f0x35000000)
  %y_ok = call i32 @near_f32(float %vy, float %xy, float f0x35000000)
  %z_ok = call i32 @near_f32(float %vz, float %z, float f0x35000000)
  %p_ok = call i32 @near_f32(float %pdf, float %density, float f0x35000000)
  call void @lml_test_assert_true(i32 %x_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %y_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %z_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %p_ok, ptr @m_ok)
  ret void
}

define internal void @t_hg_ref() nounwind {
entry:
  %out = alloca %struct.Vec3f, align 4
  call void @lml_test_begin(ptr @n_hg_ref)
  ; SampleHenyeyGreenstein from v4, including its |g| < .001 branch.
  call void @check_hg_quantile(float 0.5, float 0.25, float f0x3EA5134B, float f0xBF63D70A, float f0x3E8D7896)
  call void @check_hg_quantile(float 0.5, float 0.75, float f0x3F2F456F, float f0xBE800000, float f0x3D747644)
  call void @check_hg_quantile(float -0.5, float 0.25, float f0x3F2F456F, float f0x3E800000, float f0x3D747644)
  call void @check_hg_quantile(float -0.5, float 0.75, float f0x3EA5134B, float f0x3F63D70A, float f0x3E8D7896)
  call void @check_hg_quantile(float f0x3A03126F, float 0.25, float f0x3F1CC470, float f0x3F000000, float f0x3DA2DA37)
  ; Midpoint quadrature: E[dot(wo,wi)] = -g in the renderer convention.
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %loop ]
  %sum = phi float [ 0.0, %entry ], [ %acc, %loop ]
  %fi = uitofp i32 %i to float
  %mid = fadd float %fi, 0.5
  %u = fdiv float %mid, 1024.0
  %uv = insertvalue %struct.Vec2f {float poison, float 0.125}, float %u, 0
  %pdf = call float @pbrt_hg_sample(%struct.Vec3f {float 0.0, float 0.0, float 1.0}, float 0.5, %struct.Vec2f %uv, ptr %out)
  %v = load %struct.Vec3f, ptr %out, align 4
  %z = extractvalue %struct.Vec3f %v, 2
  %acc = fadd float %sum, %z
  %next = add nuw i32 %i, 1
  %more = icmp ult i32 %next, 1024
  br i1 %more, label %loop, label %done
done:
  %mean = fdiv float %acc, 1024.0
  %ok = call i32 @near_f32(float %mean, float -0.5, float f0x37000000)
  call void @lml_test_assert_true(i32 %ok, ptr @m_ok)
  call void @lml_test_end()
  ret void
}

@n_vis_ref = private unnamed_addr constant [52 x i8] c"Visible spectrum: endpoint, scalar PDF and safe XYZ\00"

; Upstream increments by 1/4 and wraps only values strictly above one.
@n_vis_pairs = private unnamed_addr constant [29 x i8] c"math/visible_reference_pairs\00"

; The CPU reference rounds atanh and cosh to Float. Test the actual
; first packet lane rather than deriving the expected PDF from that lane.
define internal void @check_visible_pair(i32 %index, float %lambda, float %pdf) nounwind {
entry:
  %i = uitofp i32 %index to float
  %u = fdiv float %i, 262144.0
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u)
  %lams = extractvalue %struct.SampledWavelengths %sw, 0
  %pdfs = extractvalue %struct.SampledWavelengths %sw, 1
  %l = extractelement <4 x float> %lams, i32 0
  %p = extractelement <4 x float> %pdfs, i32 0
  %lok = fcmp oeq float %l, %lambda
  %pok = fcmp oeq float %p, %pdf
  %ok = and i1 %lok, %pok
  %pass = zext i1 %ok to i32
  call void @lml_test_assert_true(i32 %pass, ptr @m_ok)
  ret void
}

define internal void @t_visible_pairs() nounwind {
entry:
  call void @lml_test_begin(ptr @n_vis_pairs)
  call void @check_visible_pair(i32 8, float f0x43B403BB, float f0x3A89422A)
  call void @check_visible_pair(i32 143, float f0x43B4427C, float f0x3A8A1741)
  call void @check_visible_pair(i32 508, float f0x43B4EA4A, float f0x3A8C563D)
  call void @check_visible_pair(i32 75119, float f0x43F4F0CA, float f0x3B65873B)
  call void @check_visible_pair(i32 145733, float f0x440C11DC, float f0x3B7BAAE7)
  call void @check_visible_pair(i32 196608, float f0x441A36CC, float f0x3B3E0F2E)
  call void @lml_test_end()
  ret void
}

; At u=1/4, 1/2 and 3/4 the endpoint occurs in three different lanes.
define internal void @t_visible_spectrum() nounwind {
entry:
  call void @lml_test_begin(ptr @n_vis_ref)
  ; SampledSpectrum::Average adds channels in order. A pairwise reduction
  ; would accumulate the final two unit values before adding them to 2^24.
  %mean = call float @pbrt_spec_avg(<4 x float> <float 16777216.0, float 1.0, float 1.0, float 1.0>)
  %ordered = fcmp oeq float %mean, 4194304.0
  %ordered_i = zext i1 %ordered to i32
  call void @lml_test_assert_true(i32 %ordered_i, ptr @m_ok)
  %start = call float @pbrt_sample_visible_wavelength(float 0.0)
  %end = call float @pbrt_sample_visible_wavelength(float 1.0)
  %first = fcmp oeq float %start, 360.0
  ; Pinned CPU separates both multiply/subtract pairs. FP32 includes 830.
  %last = fcmp oeq float %end, 830.0
  %ends = and i1 %first, %last
  %valid = zext i1 %ends to i32
  call void @lml_test_assert_true(i32 %valid, ptr @m_ok)
  %pre = call float @pbrt_sample_visible_wavelength(float f0x3F7FFFFF)
  %prepdf = call float @pbrt_visible_wavelength_pdf(float %pre)
  %in = fcmp ogt float %prepdf, 0.0
  %inside = zext i1 %in to i32
  call void @lml_test_assert_true(i32 %inside, ptr @m_ok)
  br label %sample
sample:
  %i = phi i32 [ 0, %entry ], [ %next, %xyz ]
  %ix = uitofp i32 %i to float
  %u = fmul float %ix, 0.25
  %sw = call %struct.SampledWavelengths @pbrt_swl_sample_visible(float %u)
  %lams = extractvalue %struct.SampledWavelengths %sw, 0
  %pdfs = extractvalue %struct.SampledWavelengths %sw, 1
  br label %lane
lane:
  %j = phi i32 [ 0, %sample ], [ %jn, %lane ]
  %k = add nuw i32 %i, %j
  %kk = sub i32 %k, 4
  %wrap = icmp ugt i32 %k, 4
  %index = select i1 %wrap, i32 %kk, i32 %k
  %fx = uitofp i32 %index to float
  %x = fmul float %fx, 0.25
  %ref = call float @pbrt_sample_visible_wavelength(float %x)
  %lam = extractelement <4 x float> %lams, i32 %j
  %pdf = extractelement <4 x float> %pdfs, i32 %j
  %density = call float @pbrt_visible_wavelength_pdf(float %lam)
  %eq = fcmp oeq float %lam, %ref
  %eqp = fcmp oeq float %pdf, %density
  %support = fcmp ogt float %pdf, 0.0
  %pair = and i1 %eq, %eqp
  %ok = and i1 %pair, %support
  %success = zext i1 %ok to i32
  call void @lml_test_assert_true(i32 %success, ptr @m_ok)
  %jn = add nuw i32 %j, 1
  %more = icmp ult i32 %jn, 4
  br i1 %more, label %lane, label %xyz
xyz:
  %v = call %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> splat (float 1.0), %struct.SampledWavelengths %sw)
  %y = extractvalue %struct.Vec3f %v, 1
  %lo = fcmp ogt float %y, 0.0
  %hi = fcmp olt float %y, 2.0
  %finite = and i1 %lo, %hi
  %result = zext i1 %finite to i32
  call void @lml_test_assert_true(i32 %result, ptr @m_ok)
  %next = add nuw i32 %i, 1
  %again = icmp ult i32 %next, 4
  br i1 %again, label %sample, label %done
done:
  call void @lml_test_end()
  ret void
}

; First rough-conductor sphere hits from fog_surface: one ULP in the
; reflected ray direction reseeds downstream medium transmittance.
define internal void @check_tr_bounce(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u, %struct.Vec3f %want_wm, %struct.Vec3f %want_wi) nounwind {
entry:
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %wmx = extractvalue %struct.Vec3f %wm, 0
  %wmy = extractvalue %struct.Vec3f %wm, 1
  %wmz = extractvalue %struct.Vec3f %wm, 2
  %ewmx = extractvalue %struct.Vec3f %want_wm, 0
  %ewmy = extractvalue %struct.Vec3f %want_wm, 1
  %ewmz = extractvalue %struct.Vec3f %want_wm, 2
  %ok_mx = fcmp oeq float %wmx, %ewmx
  %ok_my = fcmp oeq float %wmy, %ewmy
  %ok_mz = fcmp oeq float %wmz, %ewmz
  %ok_mxy = and i1 %ok_mx, %ok_my
  %ok_m = and i1 %ok_mxy, %ok_mz
  %wi = call %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %wm)
  %wix = extractvalue %struct.Vec3f %wi, 0
  %wiy = extractvalue %struct.Vec3f %wi, 1
  %wiz = extractvalue %struct.Vec3f %wi, 2
  %ewix = extractvalue %struct.Vec3f %want_wi, 0
  %ewiy = extractvalue %struct.Vec3f %want_wi, 1
  %ewiz = extractvalue %struct.Vec3f %want_wi, 2
  %ok_ix = fcmp oeq float %wix, %ewix
  %ok_iy = fcmp oeq float %wiy, %ewiy
  %ok_iz = fcmp oeq float %wiz, %ewiz
  %ok_ixy = and i1 %ok_ix, %ok_iy
  %ok_i = and i1 %ok_ixy, %ok_iz
  %ok = and i1 %ok_m, %ok_i
  %oki = zext i1 %ok to i32
  call void @lml_test_assert_true(i32 %oki, ptr @m_ok)
  ret void
}

define internal void @t_rough_conductor_bounce() nounwind {
entry:
  call void @lml_test_begin(ptr @n_tr_bounce)
  %tr0 = insertvalue %struct.TrowbridgeReitz poison, float f0x3D8186E3, 0
  %tr = insertvalue %struct.TrowbridgeReitz %tr0, float f0x3D8186E3, 1
  call void @check_tr_bounce(
    %struct.TrowbridgeReitz %tr,
    %struct.Vec3f { float f0x3D993E57, float f0xBF0A2CCF, float f0x3F56A7A9 },
    %struct.Vec2f { float f0x3F097439, float f0x3F44B0BD },
    %struct.Vec3f { float f0x3C9472B5, float f0xBD920C0B, float f0x3F7F4E5D },
    %struct.Vec3f { float f0xBD306FAD, float f0x3ED4605C, float f0x3F68AD41 })
  call void @check_tr_bounce(
    %struct.TrowbridgeReitz %tr,
    %struct.Vec3f { float f0x3E1EA943, float f0xBEC59BC9, float f0x3F68CF4D },
    %struct.Vec2f { float f0x3F341100, float f0x3EDEC4C0 },
    %struct.Vec3f { float f0xBDC1C6D0, float f0x3A558209, float f0x3F7ED9F6 },
    %struct.Vec3f { float f0xBEA5988D, float f0x3EC659E2, float f0x3F5D0225 })
  call void @check_tr_bounce(
    %struct.TrowbridgeReitz %tr,
    %struct.Vec3f { float f0xBE2D49E8, float f0xBF7AD82A, float f0x3DD91390 },
    %struct.Vec2f { float f0x3E61DAB6, float f0x3EB2C03B },
    %struct.Vec3f { float f0xBC990DA4, float f0xBB029C38, float f0x3F7FF46F },
    %struct.Vec3f { float f0x3E2909BC, float f0x3F7ABB25, float f0x3DEDDE5C })
  call void @check_tr_bounce(
    %struct.TrowbridgeReitz %tr,
    %struct.Vec3f { float f0xBCC1D3A3, float f0xBF35F1EE, float f0x3F33FCAC },
    %struct.Vec2f { float f0x3E9CBCFF, float f0x3F334156 },
    %struct.Vec3f { float f0xBC756367, float f0xBD390178, float f0x3F7FB5C1 },
    %struct.Vec3f { float f0x3AD881D0, float f0x3F24F42C, float f0x3F43C53A })
  call void @lml_test_end()
  ret void
}

@n_flp = internal constant [22 x i8] c"frame_from_local_cpu\00\00"

define internal void @t_frame_from_local_parity() nounwind {
entry:
  call void @lml_test_begin(ptr @n_flp)
  %x = call %struct.Vec3f @pbrt_vec3_make(float f0x3EF025B4, float f0x3F6217F6, float f0x00000000)
  %y = call %struct.Vec3f @pbrt_vec3_make(float f0x3EF45BF3, float f0xBE81C62C, float f0x3F5766CA)
  %z = call %struct.Vec3f @pbrt_vec3_make(float f0x3F3E3CE9, float f0xBECA1018, float f0xBF0A5740)
  %f0 = insertvalue %struct.Frame poison, %struct.Vec3f %x, 0
  %f1 = insertvalue %struct.Frame %f0, %struct.Vec3f %y, 1
  %fr = insertvalue %struct.Frame %f1, %struct.Vec3f %z, 2
  %v = call %struct.Vec3f @pbrt_vec3_make(float f0x3F6F9818, float f0xBE9EF25C, float f0xBF248D04)
  %w = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %v)
  %wx = extractvalue %struct.Vec3f %w, 0
  %wy = extractvalue %struct.Vec3f %w, 1
  %wz = extractvalue %struct.Vec3f %w, 2
  %bx = bitcast float %wx to i32
  %by = bitcast float %wy to i32
  %bz = bitcast float %wz to i32
  %ex = bitcast float f0xBE3F5398 to i32
  %ey = bitcast float f0x3F945826 to i32
  %ez = bitcast float f0x3DB06B54 to i32
  %ox = icmp eq i32 %bx, %ex
  %oy = icmp eq i32 %by, %ey
  %oz = icmp eq i32 %bz, %ez
  %oxy = and i1 %ox, %oy
  %ok = and i1 %oxy, %oz
  %oki = zext i1 %ok to i32
  call void @lml_test_assert_true(i32 %oki, ptr @m_ok)
  call void @lml_test_end()
  ret void
}

@n_trig_pair = private unnamed_addr constant [15 x i8] c"math/trig_pair\00"
declare float @pbrt_cpu_sinf(float) nounwind memory(none)
declare float @pbrt_cpu_cosf(float) nounwind memory(none)
declare { float, float } @pbrt_sincos(float) nounwind memory(none)
declare float @llvm.copysign.f32(float, float)

; Exact equality, including zero signs. Compare in Float, also in the FP64 build.
define internal void @check_trig_pair(float %x) nounwind {
entry:
  %pair = call { float, float } @pbrt_sincos(float %x)
  %s = extractvalue { float, float } %pair, 0
  %c = extractvalue { float, float } %pair, 1
  %ss = call float @pbrt_cpu_sinf(float %x)
  %cc = call float @pbrt_cpu_cosf(float %x)
  %se = fcmp oeq float %s, %ss
  %ce = fcmp oeq float %c, %cc
  %sn = fcmp uno float %s, %s
  %cn = fcmp uno float %c, %c
  %ssn = fcmp uno float %ss, %ss
  %ccn = fcmp uno float %cc, %cc
  %boths = and i1 %sn, %ssn
  %bothc = and i1 %cn, %ccn
  %signs = call float @llvm.copysign.f32(float 1.0, float %s)
  %signss = call float @llvm.copysign.f32(float 1.0, float %ss)
  %signc = call float @llvm.copysign.f32(float 1.0, float %c)
  %signcc = call float @llvm.copysign.f32(float 1.0, float %cc)
  %es = fcmp oeq float %signs, %signss
  %ec = fcmp oeq float %signc, %signcc
  %seq = and i1 %se, %es
  %ceq = and i1 %ce, %ec
  %sok = or i1 %seq, %boths
  %cok = or i1 %ceq, %bothc
  %good = and i1 %sok, %cok
  %ok = zext i1 %good to i32
  call void @lml_test_assert_true(i32 %ok, ptr null)
  ret void
}

define internal void @t_trig_pair() nounwind {
entry:
  call void @lml_test_begin(ptr @n_trig_pair)
  call void @check_trig_pair(float 0.0)
  call void @check_trig_pair(float -0.0)
  call void @check_trig_pair(float f0x39800000)
  call void @check_trig_pair(float f0x3FC90FDB)
  call void @check_trig_pair(float f0xC0490FDB)
  call void @check_trig_pair(float f0x40C90FDB)
  call void @check_trig_pair(float 8192.0)
  call void @check_trig_pair(float f0x7F7FFFFF)
  call void @check_trig_pair(float +inf)
  call void @check_trig_pair(float +qnan)
  br label %loop
loop:
  %i = phi i32 [ -4096, %entry ], [ %next, %loop ]
  %if = sitofp i32 %i to float
  %x = fmul float %if, 0.001953125
  call void @check_trig_pair(float %x)
  %next = add i32 %i, 1
  %more = icmp sle i32 %next, 4096
  br i1 %more, label %loop, label %done
done:
  call void @lml_test_end()
  ret void
}

@n_lut_order = private unnamed_addr constant [15 x i8] c"math/lut_order\00"
@n_xyz_order = private unnamed_addr constant [15 x i8] c"math/xyz_order\00"
@n_y_order = private unnamed_addr constant [13 x i8] c"math/y_order\00"
declare %struct.Vec3f @pbrt_swl_to_lut4(ptr, <4 x float>, %struct.SampledWavelengths) nounwind memory(read)
declare ptr @pbrt_spectrum_cie_xyz_lut() nounwind memory(none)
declare float @pbrt_spectrum_pairs_to_y(ptr, i32) nounwind memory(read)

; The sensor divides radiance first. SampledSpectrum::ToXYZ divides the
; product. Use the scalar X curve as an independent reference for both.
define internal void @check_swl_order(i1 %sensor) nounwind {
entry:
  %lut = call ptr @pbrt_spectrum_cie_xyz_lut()
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %next, %compare ]
  %lambda = add i32 %i, 360
  %l = sitofp i32 %lambda to float
  %l0 = insertelement <4 x float> poison, float %l, i32 0
  %lams = shufflevector <4 x float> %l0, <4 x float> poison, <4 x i32> zeroinitializer
  %sw0 = insertvalue %struct.SampledWavelengths poison, <4 x float> %lams, 0
  %sw = insertvalue %struct.SampledWavelengths %sw0, <4 x float> <float 3.0, float 7.0, float 0.0, float 11.0>, 1
  %p = getelementptr [471 x float], ptr @g_spec_CIE_X, i32 0, i32 %i
  %x = load float, ptr %p, align 4
  br i1 %sensor, label %rgb, label %xyz
rgb:
  %v = call %struct.Vec3f @pbrt_swl_to_lut4(ptr %lut, <4 x float> <float 2.0, float 5.0, float 99.0, float 13.0>, %struct.SampledWavelengths %sw)
  %w0 = fdiv float 2.0, 3.0
  %w1 = fdiv float 5.0, 7.0
  %w3 = fdiv float 13.0, 11.0
  %r0 = fmul float %x, %w0
  %r1 = fmul float %x, %w1
  %r3 = fmul float %x, %w3
  %ra = fadd float %r0, %r1
  %rb = fadd float %ra, %r3
  %r = fdiv float %rb, 4.0
  br label %compare
xyz:
  %z = call %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> <float 2.0, float 5.0, float 99.0, float 13.0>, %struct.SampledWavelengths %sw)
  %p0 = fmul float %x, 2.0
  %p1 = fmul float %x, 5.0
  %p3 = fmul float %x, 13.0
  %q0 = fdiv float %p0, 3.0
  %q1 = fdiv float %p1, 7.0
  %q3 = fdiv float %p3, 11.0
  %qa = fadd float %q0, %q1
  %qb = fadd float %qa, %q3
  %avg = fdiv float %qb, 4.0
  %norm = fdiv float %avg, f0x42D5B6BB
  br label %compare
compare:
  %actual = phi %struct.Vec3f [ %v, %rgb ], [ %z, %xyz ]
  %expected = phi float [ %r, %rgb ], [ %norm, %xyz ]
  %red = extractvalue %struct.Vec3f %actual, 0
  %eq = fcmp oeq float %red, %expected
  %ok = zext i1 %eq to i32
  call void @lml_test_assert_true(i32 %ok, ptr null)
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 471
  br i1 %more, label %loop, label %done
done:
  ret void
}

; CPU v4 SampledSpectrum::ToXYZ references with exact binary inputs.
; PDF weights are in units of 1/1024. A split keeps only the first wavelength.
define internal void @check_swl_xyz(<4 x float> %lambda, <4 x float> %weights, <4 x float> %radiance, i1 %split, %struct.Vec3f %expected) nounwind {
entry:
  %pdf = fdiv <4 x float> %weights, splat (float 1024.0)
  %s0 = insertvalue %struct.SampledWavelengths poison, <4 x float> %lambda, 0
  %s1 = insertvalue %struct.SampledWavelengths %s0, <4 x float> %pdf, 1
  br i1 %split, label %terminate, label %evaluate
terminate:
  %hero = call %struct.SampledWavelengths @pbrt_swl_terminate_secondary(%struct.SampledWavelengths %s1)
  br label %evaluate
evaluate:
  %swl = phi %struct.SampledWavelengths [ %s1, %entry ], [ %hero, %terminate ]
  %actual = call %struct.Vec3f @pbrt_swl_to_xyz(<4 x float> %radiance, %struct.SampledWavelengths %swl)
  %x = extractvalue %struct.Vec3f %actual, 0
  %ref_x = extractvalue %struct.Vec3f %expected, 0
  %ok_x = fcmp oeq float %x, %ref_x
  %y = extractvalue %struct.Vec3f %actual, 1
  %ref_y = extractvalue %struct.Vec3f %expected, 1
  %ok_y = fcmp oeq float %y, %ref_y
  %z = extractvalue %struct.Vec3f %actual, 2
  %ref_z = extractvalue %struct.Vec3f %expected, 2
  %ok_z = fcmp oeq float %z, %ref_z
  %xy = and i1 %ok_x, %ok_y
  %xyz = and i1 %xy, %ok_z
  %match = zext i1 %xyz to i32
  call void @lml_test_assert_true(i32 %match, ptr null)
  ret void
}

define internal void @t_spectrum_order() nounwind {
entry:
  %pairs = alloca [4 x float], align 16
  call void @lml_test_begin(ptr @n_lut_order)
  call void @check_swl_order(i1 true)
  call void @lml_test_end()
  call void @lml_test_begin(ptr @n_xyz_order)
  call void @check_swl_order(i1 false)
  call void @check_swl_xyz(<4 x float> <float 361.0, float 465.5, float 521.125, float 829.5>,
      <4 x float> <float 3.0, float 3.0, float 3.0, float 3.0>, <4 x float> <float 0.3125, float 0.125, float 0.875, float 0.75>,
      i1 false, %struct.Vec3f { float f0x3D97D3B4, float f0x3F043A18, float f0x3E4C76B3 })
  call void @check_swl_xyz(<4 x float> <float 401.375, float 503.75, float 612.75, float 719.0>,
      <4 x float> <float 1.0, float 3.0, float 5.0, float 7.0>, <4 x float> <float 0.375, float 0.25, float 0.8125, float 0.5625>,
      i1 false, %struct.Vec3f { float f0x3EC8677B, float f0x3E84EC57, float f0x3DE49FBB })
  call void @check_swl_xyz(<4 x float> <float 449.5, float 465.5, float 635.0, float 650.5>,
      <4 x float> <float 0.0, float 3.0, float 0.0, float 7.0>, <4 x float> <float 99.0, float 0.125, float 137.0, float 0.5625>,
      i1 false, %struct.Vec3f { float f0x3D9B82C0, float f0x3CDF03BC, float f0x3E17E82B })
  call void @check_swl_xyz(<4 x float> <float 510.25, float 555.5, float 619.75, float 770.0>,
      <4 x float> <float 7.0, float 3.0, float 1.0, float 9.0>, <4 x float> <float 0.875, float 42.0, float 295.0, float 165.0>,
      i1 true, %struct.Vec3f { float f0x3C36851A, float f0x3F1A3F1C, float f0x3E420CD2 })
  call void @check_swl_xyz(<4 x float> <float 359.0, float 360.0, float 830.0, float 831.0>,
      <4 x float> <float 11.0, float 3.0, float 7.0, float 9.0>, <4 x float> <float 0.125, float 0.875, float 0.625, float 0.375>,
      i1 false, %struct.Vec3f { float f0x38BEEA72, float f0x363E29F4, float f0x39DE0B2F })
  call void @check_swl_xyz(<4 x float> <float 410.0, float 490.0, float 525.0, float 660.0>,
      <4 x float> <float 0.0, float 0.0, float 0.0, float 0.0>, <4 x float> <float 0.625, float 0.75, float 0.875, float 1.0>,
      i1 false, %struct.Vec3f { float 0.0, float 0.0, float 0.0 })
  call void @lml_test_end()
  call void @lml_test_begin(ptr @n_y_order)
  br label %curve
curve:
  %n = phi i32 [ 1, %entry ], [ %inc, %check ]
  %value = sitofp i32 %n to float
  %line = insertelement <4 x float> <float 360.0, float 0.125, float 830.0, float 0.0>, float %value, i32 3
  store <4 x float> %line, ptr %pairs, align 16
  %actual = call float @pbrt_spectrum_pairs_to_y(ptr %pairs, i32 4)
  br label %loop
loop:
  %i = phi i32 [ 0, %curve ], [ %next, %loop ]
  %sum = phi float [ 0.0, %curve ], [ %add, %loop ]
  %nm = add i32 %i, 360
  %lam = sitofp i32 %nm to float
  %v = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 4, float %lam)
  %p = getelementptr [471 x float], ptr @g_spec_CIE_Y, i32 0, i32 %i
  %y = load float, ptr %p, align 4
  %prod = fmul float %v, %y
  %add = fadd float %sum, %prod
  %next = add i32 %i, 1
  %more = icmp ult i32 %next, 471
  br i1 %more, label %loop, label %check
check:
  %want = fdiv float %add, f0x42D5B6BB
  %eq = fcmp oeq float %actual, %want
  %ok = zext i1 %eq to i32
  call void @lml_test_assert_true(i32 %ok, ptr null)
  %inc = add i32 %n, 1
  %again = icmp ule i32 %inc, 32
  br i1 %again, label %curve, label %done
done:
  call void @lml_test_end()
  ret void
}

declare float @llvm.sqrt.f32(float)
@n_sample_round = private unnamed_addr constant [18 x i8] c"math/sample_round\00"
declare %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f) nounwind memory(none)
declare %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f) nounwind memory(none)
declare %struct.Vec3f @pbrt_sample_uniform_cone(%struct.Vec2f, float) nounwind memory(none)

; Keep the reference outside the inlined sampler so GVN cannot reuse its
; products before the backend chooses whether to contract them.
define internal %struct.Vec3f @sample_round_reference(float %u, float %limit) noinline nounwind memory(none) {
entry:
  %u2 = fmul float %u, %u
  %h2 = fsub float 1.0, %u2
  %hr = call float @llvm.sqrt.f32(float %h2)
  %twice = fmul float %u, 2.0
  %z = fsub float 1.0, %twice
  %z2 = fmul float %z, %z
  %s2 = fsub float 1.0, %z2
  %sr = call float @llvm.sqrt.f32(float %s2)
  %left = fsub float 1.0, %u
  %right = fmul float %u, %limit
  %ct = fadd float %left, %right
  %v0 = insertvalue %struct.Vec3f poison, float %hr, 0
  %v1 = insertvalue %struct.Vec3f %v0, float %sr, 1
  %v2 = insertvalue %struct.Vec3f %v1, float %ct, 2
  ret %struct.Vec3f %v2
}

; With zero azimuth x equals the radius. These samples expose unintended
; contraction in 1-z*z and (1-u)+u*cosThetaMax on FMA-capable targets.
declare %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f) nounwind memory(none)

; On the horizontal midline, r = abs(2*x-1). CPU v4 rounds Sqr(r)
; before subtraction, unlike the fused Horner steps of the inverse map.
define internal float @equal_area_z_reference(float %x) noinline nounwind memory(none) {
entry:
  %two = fmul float %x, 2.0
  %u = fsub float %two, 1.0
  %au = call float @llvm.fabs.f32(float %u)
  %sd = fsub float 1.0, %au
  %r = fsub float 1.0, %sd
  %r2 = fmul float %r, %r
  %z = fsub float 1.0, %r2
  ret float %z
}

define internal void @check_sample_round(float %numerator) nounwind {
entry:
  %u = fdiv float %numerator, 10000.0
  %point = insertvalue %struct.Vec2f zeroinitializer, float %u, 0
  %limit = fdiv float 7.0, 10.0
  %h = call %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f %point)
  %s = call %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %point)
  %c = call %struct.Vec3f @pbrt_sample_uniform_cone(%struct.Vec2f %point, float %limit)
  %hx = extractvalue %struct.Vec3f %h, 0
  %sx = extractvalue %struct.Vec3f %s, 0
  %cz = extractvalue %struct.Vec3f %c, 2
  %ref = call %struct.Vec3f @sample_round_reference(float %u, float %limit)
  %hr = extractvalue %struct.Vec3f %ref, 0
  %sr = extractvalue %struct.Vec3f %ref, 1
  %ct = extractvalue %struct.Vec3f %ref, 2
  %he = fcmp oeq float %hx, %hr
  %se = fcmp oeq float %sx, %sr
  %ce = fcmp oeq float %cz, %ct
  %hs = and i1 %he, %se
  %mid = insertvalue %struct.Vec2f %point, float 0.5, 1
  %mapped = call %struct.Vec3f @pbrt_equal_area_square_to_sphere(%struct.Vec2f %mid)
  %mz = extractvalue %struct.Vec3f %mapped, 2
  %zref = call float @equal_area_z_reference(float %u)
  %me = fcmp oeq float %mz, %zref
  %all3 = and i1 %hs, %ce
  %all = and i1 %all3, %me
  %ok = zext i1 %all to i32
  call void @lml_test_assert_true(i32 %ok, ptr null)
  ret void
}

define internal void @t_sample_round() nounwind {
entry:
  call void @lml_test_begin(ptr @n_sample_round)
  ; 6416/10000 is a binary32 witness, 6774/10000 a binary64 witness.
  ; Use runtime inputs: constant folding can hide optional contraction.
  br label %loop
loop:
  %i = phi i32 [ 1, %entry ], [ %next, %loop ]
  %n = sitofp i32 %i to float
  call void @check_sample_round(float %n)
  %next = add i32 %i, 1
  %more = icmp slt i32 %next, 10000
  br i1 %more, label %loop, label %done
done:
  call void @lml_test_end()
  ret void
}

@n_directed_rounding = private unnamed_addr constant [23 x i8] c"math/directed_rounding\00"
@n_sensor_xyz = private unnamed_addr constant [16 x i8] c"math/sensor_xyz\00"
@n_blackbody_rgb = private unnamed_addr constant [19 x i8] c"math/blackbody_rgb\00"
@n_equal_energy_rgb = private unnamed_addr constant [22 x i8] c"math/equal_energy_rgb\00"

; The step immediately below 1 is half the step above 1. Negating
; reverses the rounding direction as well as the order of the bounds.
define internal void @t_directed_rounding() nounwind {
entry:
  call void @lml_test_begin(ptr @n_directed_rounding)
  %stride = getelementptr float, ptr null, i64 1
  %size = ptrtoint ptr %stride to i64
  %single = icmp eq i64 %size, 4
  %eps = select i1 %single, float f0x34000000, float f0x25800000 ; 2^-23 or 2^-52
  %half = fmul float %eps, 0.5
  %above = fadd float 1.0, %eps
  %below = fsub float 1.0, %half
  %neg_above = fneg float %below
  %neg_below = fneg float %above
  %add_up = call float @pbrt_add_then_next_up(float 0.25, float 0.75)
  %add_down = call float @pbrt_add_then_next_down(float 0.25, float 0.75)
  %add_hi = fcmp oeq float %add_up, %above
  %add_lo = fcmp oeq float %add_down, %below
  %add_both = and i1 %add_hi, %add_lo
  %add_ok = zext i1 %add_both to i32
  call void @lml_test_assert_true(i32 %add_ok, ptr @m_ok)
  %sub_up = call float @pbrt_sub_then_next_up(float 2.0, float 3.0)
  %sub_down = call float @pbrt_sub_then_next_down(float 2.0, float 3.0)
  %sub_hi = fcmp oeq float %sub_up, %neg_above
  %sub_lo = fcmp oeq float %sub_down, %neg_below
  %sub_both = and i1 %sub_hi, %sub_lo
  %sub_ok = zext i1 %sub_both to i32
  call void @lml_test_assert_true(i32 %sub_ok, ptr @m_ok)
  %mul_up = call float @pbrt_mul_then_next_up(float -0.5, float 2.0)
  %mul_down = call float @pbrt_mul_then_next_down(float -0.5, float 2.0)
  %mul_hi = fcmp oeq float %mul_up, %neg_above
  %mul_lo = fcmp oeq float %mul_down, %neg_below
  %mul_both = and i1 %mul_hi, %mul_lo
  %mul_ok = zext i1 %mul_both to i32
  call void @lml_test_assert_true(i32 %mul_ok, ptr @m_ok)
  %div_up = call float @pbrt_div_then_next_up(float 3.0, float 3.0)
  %div_down = call float @pbrt_div_then_next_down(float 3.0, float 3.0)
  %div_hi = fcmp oeq float %div_up, %above
  %div_lo = fcmp oeq float %div_down, %below
  %div_both = and i1 %div_hi, %div_lo
  %div_ok = zext i1 %div_both to i32
  call void @lml_test_assert_true(i32 %div_ok, ptr @m_ok)
  ; One step beyond the valid sine range still gives a finite angle.
  %pos = call float @pbrt_safe_asinf(float %above)
  %neg = call float @pbrt_safe_asinf(float %neg_below)
  %pos_ok = call i32 @near_f32(float %pos, float f0x3FC90FDB, float f0x34800000)
  %neg_ok = call i32 @near_f32(float %neg, float f0xBFC90FDB, float f0x34800000)
  call void @lml_test_assert_true(i32 %pos_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %neg_ok, ptr @m_ok)
  call void @lml_test_end()
  ret void
}

define internal void @t_check_triplet(%struct.Vec3f %value, float %x, float %y, float %z, float %tol) nounwind {
entry:
  %v0 = extractvalue %struct.Vec3f %value, 0
  %v1 = extractvalue %struct.Vec3f %value, 1
  %v2 = extractvalue %struct.Vec3f %value, 2
  %x_ok = call i32 @near_f32(float %v0, float %x, float %tol)
  %y_ok = call i32 @near_f32(float %v1, float %y, float %tol)
  %z_ok = call i32 @near_f32(float %v2, float %z, float %tol)
  call void @lml_test_assert_true(i32 %x_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %y_ok, ptr @m_ok)
  call void @lml_test_assert_true(i32 %z_ok, ptr @m_ok)
  ret void
}

; At 555 nm CIE Y is 1. Lanes with zero density contribute nothing.
; The denominator remains four samples, including the discarded lanes.
define internal void @t_sensor_xyz() nounwind {
entry:
  call void @lml_test_begin(ptr @n_sensor_xyz)
  %xyz = call %struct.Vec3f @pbrt_swl_to_xyz_unscaled(
    <4 x float> <float 1.0, float 10.0, float 1.0, float 20.0>,
    %struct.SampledWavelengths { <4 x float> <float 555.0, float 555.0, float 555.0, float 555.0>,
                                 <4 x float> <float 1.0, float 0.0, float 1.0, float 0.0> })
  call void @t_check_triplet(%struct.Vec3f %xyz, float f0x3E8315B7, float f0x3F000000, float f0x3B3C6A7D, float f0x34000000)
  call void @lml_test_end()
  ret void
}

; Integrate the CIE curves at 1 nm steps over 360..830 nm and use the
; sRGB matrix derived from D65 and the sRGB primaries. Normalization
; forces Y to 1 for the illuminant but preserves peak-relative intensity
; for a spectrum used as emitted radiance.
@equal_energy_pairs = private constant [4 x float] [float 360.0, float 1.0, float 830.0, float 1.0]

define internal void @t_illuminant_rgb() nounwind {
entry:
  call void @pbrt_colorspace_init_builtins()
  call void @lml_test_begin(ptr @n_blackbody_rgb)
  %raw = call %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb_unnorm(float 3000.0)
  %normalized = call %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb(float 3000.0)
  %dark = call %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb(float 0.0)
  call void @t_check_triplet(%struct.Vec3f %raw, float f0x3F3C9333, float f0x3EB3D552, float f0x3DE7DD4D, float f0x3851B717)
  call void @t_check_triplet(%struct.Vec3f %normalized, float f0x3FE2A478, float f0x3F5822D5, float f0x3E8B55DB, float f0x3851B717)
  call void @t_check_triplet(%struct.Vec3f %dark, float 0.0, float 0.0, float 0.0, float 0.0)
  call void @lml_test_end()
  call void @lml_test_begin(ptr @n_equal_energy_rgb)
  %rgb = call %struct.Vec3f @pbrt_spectrum_pairs_to_rgb_unnorm(ptr @equal_energy_pairs, i32 4)
  call void @t_check_triplet(%struct.Vec3f %rgb, float f0x3F9A395B, float f0x3F72BFB8, float f0x3F68C13A, float f0x3851B717)
  call void @lml_test_end()
  ret void
}

define dso_local void @test_math_all() nounwind {
entry:
  call void @test_cpu_math()
  call void @t_float_bits()
  call void @t_directed_rounding()
  call void @t_vec_frame_oct()
  call void @t_bounds3()
  call void @t_matrix_xform()
  call void @t_trig_pair()
  call void @t_spectrum_order()
  call void @t_sample_round()
  call void @t_cosine_reference()
  call void @t_sampling()
  call void @t_lowdiscrepancy()
  call void @t_noise_bezier()
  call void @t_spectrum_basic()
  call void @t_sensor_xyz()
  call void @t_illuminant_rgb()
  call void @t_visible_spectrum()
  call void @t_visible_pairs()
  call void @t_rgb2spec()
  call void @t_fog_spec()
  call void @t_rgb_coeffs()
  call void @t_scattering()
  call void @t_rough_conductor_bounce()
  call void @t_frame_from_local_parity()
  call void @t_hg_ref()
  call void @t_edge_nan_mat_bounds()
  call void @t_hg_samples()
  call void @t_edge_ld_hg_spec()
  call void @t_linear_bilinear_zero_weights()
  call void @t_sobol_simd8()
  ret void
}
