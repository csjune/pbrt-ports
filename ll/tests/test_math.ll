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
declare float @pbrt_clampf(float, float, float)
declare i32 @pbrt_find_interval_f32(ptr, i32, float)
declare float @pbrt_diff_of_products(float, float, float, float)
declare i32 @pbrt_quadratic(float, float, float, ptr, ptr)
declare %struct.Interval @pbrt_interval_from_err(float, float)
declare %struct.Interval @pbrt_interval_add(%struct.Interval, %struct.Interval)
declare %struct.Interval @pbrt_interval_mul(%struct.Interval, %struct.Interval)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f)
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
declare void @pbrt_mat4_mul(ptr, ptr, ptr)
declare i32 @pbrt_mat4_invert(ptr, ptr)
declare void @pbrt_xform_translate(%struct.Vec3f, ptr)
declare void @pbrt_xform_rotate_deg(float, %struct.Vec3f, ptr)
declare void @pbrt_xform_mul(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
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
declare float @pbrt_piecewise_linear_eval(ptr, i32, float)
declare ptr @pbrt_find_named_spectrum(ptr, ptr, ptr)
declare %struct.SampledWavelengths @pbrt_swl_sample_visible(float)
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
declare float @pbrt_tr_d(%struct.TrowbridgeReitz, %struct.Vec3f)
declare float @pbrt_tr_g(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz, %struct.Vec3f, %struct.Vec2f)
declare float @pbrt_hg_p(float, float)
declare float @pbrt_hg_sample(%struct.Vec3f, float, %struct.Vec2f, ptr)

@g_spec_CIE_X = external constant [471 x float]
@g_spec_CIE_Y = external constant [471 x float]
@g_spec_CIE_Z = external constant [471 x float]

@n_t1 = private unnamed_addr constant [25 x i8] c"math/half_and_float_bits\00", align 1
@n_t2 = private unnamed_addr constant [25 x i8] c"math/vec3_frame_octahedr\00", align 1
@n_t3 = private unnamed_addr constant [28 x i8] c"math/bounds3_intersects_ray\00", align 1
@n_t4 = private unnamed_addr constant [26 x i8] c"math/matrix_and_transform\00", align 1
@n_t5 = private unnamed_addr constant [23 x i8] c"math/sampling_and_pc1d\00", align 1
@n_t6 = private unnamed_addr constant [28 x i8] c"math/lowdiscrepancy_and_lut\00", align 1
@n_t7 = private unnamed_addr constant [22 x i8] c"math/noise_and_bezier\00", align 1
@n_t8 = private unnamed_addr constant [29 x i8] c"math/spectrum_blackbody_srgb\00", align 1
@n_t9 = private unnamed_addr constant [24 x i8] c"math/rgb2spec_roundtrip\00", align 1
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

  %h2 = call i16 @lml_f32_to_half(float 0x3EF0000000000000) ; 2^-16 subnormal in f16
  %f2 = call float @lml_half_to_f32(i16 %h2)
  %ok2 = call i32 @near_f32(float %f2, float 0x3EF0000000000000, float 0.0)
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
  %ok5 = call i32 @near_f32(float %r0, float 2.0, float 0x3EB0C6F7A0000000)
  %ok6 = call i32 @near_f32(float %r1, float 3.0, float 0x3EB0C6F7A0000000)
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

  %z0 = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 2.0, float 3.0)
  %z = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %z0)
  %fr = call %struct.Frame @pbrt_frame_from_unit_z(%struct.Vec3f %z)
  %v0 = call %struct.Vec3f @pbrt_vec3_make(float -0.5, float 0.25, float 0.75)
  %v = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %v0)
  %vl = call %struct.Vec3f @pbrt_frame_to_local(%struct.Frame %fr, %struct.Vec3f %v)
  %vw = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %vl)

  %d = call float @pbrt_vec3_dot(%struct.Vec3f %v, %struct.Vec3f %vw)
  %ok1 = call i32 @near_f32(float %d, float 1.0, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; Octahedral encode / decode roundtrip (including negative z)
  %neg_v0 = call %struct.Vec3f @pbrt_vec3_make(float 0.25, float -0.5, float -0.75)
  %neg_v = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %neg_v0)
  %pk = call i32 @pbrt_octahedral_encode(%struct.Vec3f %neg_v)
  %dec = call %struct.Vec3f @pbrt_octahedral_decode(i32 %pk)
  %od = call float @pbrt_vec3_dot(%struct.Vec3f %neg_v, %struct.Vec3f %dec)
  %ok2 = call i32 @near_f32(float %od, float 1.0, float 0x3F1A36E2E0000000) ; 1e-4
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
  %ok_sa = call i32 @near_f32(float %sa, float 24.0, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok_sa, ptr @m_ok)

  ; Hit ray from (0, 0, -5) along +Z -> inv_d = (inf, inf, 1), mask = 0
  %ro1 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -5.0)
  %id1 = call %struct.Vec3f @pbrt_vec3_make(float 0x7FF0000000000000, float 0x7FF0000000000000, float 1.0)
  %h1 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro1, %struct.Vec3f %id1, float 100.0, i32 0)
  call void @lml_test_assert_true(i32 %h1, ptr @m_ok)

  ; Hit ray from (0, 0, 5) along -Z -> inv_d = (inf, inf, -1), mask = 4 (z neg)
  %ro2 = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 5.0)
  %id2 = call %struct.Vec3f @pbrt_vec3_make(float 0x7FF0000000000000, float 0x7FF0000000000000, float -1.0)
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
  %h6 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro6, %struct.Vec3f %id1, float 0x7FF0000000000000, i32 0)
  call void @lml_test_assert_true(i32 %h6, ptr @m_ok)

  ; Parallel outside ray (-2, 0, -5) along +Z with ray_tmax = +Inf -> MUST miss
  %ro7 = call %struct.Vec3f @pbrt_vec3_make(float -2.0, float 0.0, float -5.0)
  %h7 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro7, %struct.Vec3f %id1, float 0x7FF0000000000000, i32 0)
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
  %ok1 = call i32 @near_f32(float %p00, float 1.0, float 0x3EB0C6F7A0000000)
  %ok2 = call i32 @near_f32(float %p01, float 0.0, float 0x3EB0C6F7A0000000)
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
  %okx = call i32 @near_f32(float %ox, float 1.0, float 0x3EB0C6F7A0000000)
  %oky = call i32 @near_f32(float %oy, float 3.0, float 0x3EB0C6F7A0000000)
  %okz = call i32 @near_f32(float %oz, float 3.0, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %okx, ptr @m_ok)
  call void @lml_test_assert_true(i32 %oky, ptr @m_ok)
  call void @lml_test_assert_true(i32 %okz, ptr @m_ok)

  ; Verify M * M^-1 = I for 4x4
  call void @pbrt_mat4_mul(ptr %xf_m, ptr %xf_inv, ptr %m4p)
  %pt_id = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m4p, %struct.Vec3f %dt)
  %ix = extractvalue %struct.Vec3f %pt_id, 0
  %iy = extractvalue %struct.Vec3f %pt_id, 1
  %iz = extractvalue %struct.Vec3f %pt_id, 2
  %okix = call i32 @near_f32(float %ix, float 1.0, float 0x3EB0C6F7A0000000)
  %okiy = call i32 @near_f32(float %iy, float 2.0, float 0x3EB0C6F7A0000000)
  %okiz = call i32 @near_f32(float %iz, float 3.0, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %okix, ptr @m_ok)
  call void @lml_test_assert_true(i32 %okiy, ptr @m_ok)
  call void @lml_test_assert_true(i32 %okiz, ptr @m_ok)

  call void @lml_test_end()
  ret void
}

; ============================================================================
; 5. Sampling & PiecewiseConstant1D
; ============================================================================
define internal void @t_sampling() nounwind {
entry:
  %vals = alloca [4 x float], align 4
  %pc = alloca %struct.PiecewiseConstant1D, align 8
  %pdf = alloca float, align 4
  %off = alloca i32, align 4
  call void @lml_test_begin(ptr @n_t5)

  ; PowerHeuristic(1, 0.5, 1, 0.5) == 0.5
  %ph = call float @pbrt_power_heuristic(i32 1, float 0.5, i32 1, float 0.5)
  %ok1 = call i32 @near_f32(float %ph, float 0.5, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; Cosine hemisphere sample is unit length with z >= 0
  %u = insertvalue %struct.Vec2f { float 0.25, float undef }, float 0.75, 1
  %w = call %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u)
  %wl = call float @pbrt_vec3_len(%struct.Vec3f %w)
  %ok2 = call i32 @near_f32(float %wl, float 1.0, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  ; Uniform triangle barycentrics sum to 1
  %b = call %struct.Vec3f @pbrt_sample_uniform_triangle_barycentric(%struct.Vec2f %u)
  %b0 = extractvalue %struct.Vec3f %b, 0
  %b1 = extractvalue %struct.Vec3f %b, 1
  %b2 = extractvalue %struct.Vec3f %b, 2
  %bs0 = fadd float %b0, %b1
  %bs = fadd float %bs0, %b2
  %ok3 = call i32 @near_f32(float %bs, float 1.0, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok3, ptr @m_ok)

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
  %ok4 = call i32 @near_f32(float %sx, float 0x3FF5555560000000, float 0x3EB0C6F7A0000000) ; 4/3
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
  %ok1 = call i32 @near_f32(float %bx, float 1.5, float 0x3EB0C6F7A0000000)
  %ok2 = call i32 @near_f32(float %dx, float 3.0, float 0x3EB0C6F7A0000000)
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
  %ok1 = call i32 @near_f32(float %bb, float 1.0, float 0x3F847AE140000000) ; 0.01
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; Named spectrum lookup: stdillum-D65
  %sp = call ptr @pbrt_find_named_spectrum(ptr @s_d65, ptr %cnt, ptr %is_d)
  %found = icmp ne ptr %sp, null
  %fi = zext i1 %found to i32
  call void @lml_test_assert_true(i32 %fi, ptr @m_ok)

  ; sRGB transfer roundtrip
  %lin = call float @lml_srgb_to_linear(float 0.5)
  %enc = call float @lml_linear_to_srgb(float %lin)
  %ok2 = call i32 @near_f32(float %enc, float 0.5, float 0x3EB0C6F7A0000000)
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
  %X = fdiv float %sx_n, 0x405AB6D760000000
  %Y = fdiv float %sy_n, 0x405AB6D760000000
  %Z = fdiv float %sz_n, 0x405AB6D760000000
  %xyz = call %struct.Vec3f @pbrt_vec3_make(float %X, float %Y, float %Z)
  %rgb_out = call %struct.Vec3f @pbrt_mat3_mul_vec3(ptr %f5, %struct.Vec3f %xyz)
  %or = extractvalue %struct.Vec3f %rgb_out, 0
  %og = extractvalue %struct.Vec3f %rgb_out, 1
  %ob = extractvalue %struct.Vec3f %rgb_out, 2
  ; Tolerance 0.01 (1% for discrete 1nm Riemann sum vs Simpson 3/8)
  %okr = call i32 @near_f32(float %or, float %r, float 0x3F847AE140000000)
  %okg = call i32 @near_f32(float %og, float %g, float 0x3F847AE140000000)
  %okb = call i32 @near_f32(float %ob, float %b, float 0x3F847AE140000000)
  %a01 = and i32 %okr, %okg
  %all = and i32 %a01, %okb
  ret i32 %all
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
  %ok_r = call i32 @check_rgb2spec_color(ptr %srgb, float 0x3FE99999A0000000, float 0x3FC99999A0000000, float 0x3FB99999A0000000) ; (0.8, 0.2, 0.1)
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
  %ok1 = call i32 @near_f32(float %fr0, float 0x3FA47AE140000000, float 0x3EB0C6F7A0000000) ; 0.04
  call void @lml_test_assert_true(i32 %ok1, ptr @m_ok)

  ; FrComplex for gold-like conductor (eta=0.2, k=3.0) -> high reflectance > 0.8
  %frc = call float @pbrt_fresnel_complex(float 1.0, float 0x3FC99999A0000000, float 3.0)
  %c_hi = fcmp ogt float %frc, 0x3FE99999A0000000
  %c_le1 = fcmp ole float %frc, 1.0
  %c_ok = and i1 %c_hi, %c_le1
  %c_i = zext i1 %c_ok to i32
  call void @lml_test_assert_true(i32 %c_i, ptr @m_ok)

  ; Refract normal incidence -> wt = (0, 0, -1), etap = 1.5
  %wi = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %n = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %rok = call i32 @pbrt_refract(%struct.Vec3f %wi, %struct.Vec3f %n, float 1.5, ptr %etap, ptr %wt)
  call void @lml_test_assert_true(i32 %rok, ptr @m_ok)
  %wtv = load %struct.Vec3f, ptr %wt, align 4
  %wtz = extractvalue %struct.Vec3f %wtv, 2
  %ok2 = call i32 @near_f32(float %wtz, float -1.0, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok2, ptr @m_ok)

  ; Trowbridge-Reitz VNDF sample_wm: unit length and positive z
  %tr0 = insertvalue %struct.TrowbridgeReitz undef, float 0.25, 0
  %tr = insertvalue %struct.TrowbridgeReitz %tr0, float 0.5, 1
  %wo0 = call %struct.Vec3f @pbrt_vec3_make(float 0.5, float 0.0, float 0.5)
  %wo = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo0)
  %u = insertvalue %struct.Vec2f { float 0.375, float undef }, float 0.625, 1
  %wm = call %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec2f %u)
  %wml = call float @pbrt_vec3_len(%struct.Vec3f %wm)
  %wmz = extractvalue %struct.Vec3f %wm, 2
  %ok3 = call i32 @near_f32(float %wml, float 1.0, float 0x3EB0C6F7A0000000)
  %wmz_pos = fcmp ogt float %wmz, 0.0
  %wmz_i = zext i1 %wmz_pos to i32
  call void @lml_test_assert_true(i32 %ok3, ptr @m_ok)
  call void @lml_test_assert_true(i32 %wmz_i, ptr @m_ok)

  ; HG isotropic (g=0) -> p == 1 / (4*pi) ~ 0.07957747
  %hgp = call float @pbrt_hg_p(float 0.5, float 0.0)
  %ok4 = call i32 @near_f32(float %hgp, float 0x3FB45F3060000000, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok4, ptr @m_ok)
  %hgs = call float @pbrt_hg_sample(%struct.Vec3f %wo, float 0.5, %struct.Vec2f %u, ptr %wi_hg)
  %hgl = load %struct.Vec3f, ptr %wi_hg, align 4
  %hglen = call float @pbrt_vec3_len(%struct.Vec3f %hgl)
  %ok5 = call i32 @near_f32(float %hglen, float 1.0, float 0x3EB0C6F7A0000000)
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
  %cl_nan1 = call float @pbrt_clampf(float 0x7FF8000000000000, float 0.0, float 1.0)
  %ok_cl1 = call i32 @near_f32(float %cl_nan1, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_cl1, ptr @m_ok)
  %cl_nan2 = call float @pbrt_clampf(float 0x7FF8000000000000, float -2.0, float 5.0)
  %ok_cl2 = call i32 @near_f32(float %cl_nan2, float -2.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_cl2, ptr @m_ok)

  ; 2. pbrt_quadratic with NaN returns 0
  %qn1 = call i32 @pbrt_quadratic(float 0x7FF8000000000000, float 1.0, float 1.0, ptr %t0, ptr %t1)
  %qn2 = call i32 @pbrt_quadratic(float 1.0, float 0x7FF8000000000000, float 1.0, ptr %t0, ptr %t1)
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
  store float 0x7FF8000000000000, ptr %m3_0, align 4
  store float 1.0, ptr %m3_4, align 4
  store float 1.0, ptr %m3_8, align 4
  %m3n = call i32 @pbrt_mat3_invert(ptr %m3, ptr %m3i)

  call void @llvm.memset.p0.i64(ptr %m4, i8 0, i64 64, i1 false)
  %m4s = call i32 @pbrt_mat4_invert(ptr %m4, ptr %m4i)
  %m4_r0 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 0
  %m4_r1 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 1
  %m4_r2 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 2
  %m4_r3 = getelementptr %struct.SquareMatrix4, ptr %m4, i64 0, i32 0, i64 3
  store <4 x float> <float 0x7FF8000000000000, float 0.0, float 0.0, float 0.0>, ptr %m4_r0, align 16
  store <4 x float> <float 0.0, float 1.0, float 0.0, float 0.0>, ptr %m4_r1, align 16
  store <4 x float> <float 0.0, float 0.0, float 1.0, float 0.0>, ptr %m4_r2, align 16
  store <4 x float> <float 0.0, float 0.0, float 0.0, float 1.0>, ptr %m4_r3, align 16
  %m4n = call i32 @pbrt_mat4_invert(ptr %m4, ptr %m4i)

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
  %ro_nan = call %struct.Vec3f @pbrt_vec3_make(float 0x7FF8000000000000, float 0.0, float -5.0)
  %id_ok = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 1.0, float 1.0)
  %id_nan = call %struct.Vec3f @pbrt_vec3_make(float 1.0, float 0x7FF8000000000000, float 1.0)
  %bn_h1 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro_nan, %struct.Vec3f %id_ok, float 100.0, i32 0)
  %bn_h2 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro_ok, %struct.Vec3f %id_nan, float 100.0, i32 0)
  %bn_h3 = call i32 @pbrt_bounds3_intersects_ray(ptr %box, %struct.Vec3f %ro_ok, %struct.Vec3f %id_ok, float 0x7FF8000000000000, i32 0)
  %bh1 = icmp eq i32 %bn_h1, 0
  %bh2 = icmp eq i32 %bn_h2, 0
  %bh3 = icmp eq i32 %bn_h3, 0
  %bh12 = and i1 %bh1, %bh2
  %bh = and i1 %bh12, %bh3
  %bh_i = zext i1 %bh to i32
  call void @lml_test_assert_true(i32 %bh_i, ptr @m_ok)

  ; 7. Noise3 with NaN / Inf / huge float returns 0.0 cleanly (no UB)
  %nn1 = call float @pbrt_perlin_noise3(float 0x7FF8000000000000, float 0.0, float 0.0)
  %nn2 = call float @pbrt_perlin_noise3(float 0x7FF0000000000000, float 0.0, float 0.0)
  %nn3 = call float @pbrt_perlin_noise3(float 0x4410000000000000, float 0.0, float 0.0)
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
  %pdf_p = call float @pbrt_hg_sample(%struct.Vec3f %wo, float 0x3FE99999A0000000, %struct.Vec2f %u, ptr %wi_hg) ; g = 0.8
  %wi_p = load %struct.Vec3f, ptr %wi_hg, align 4
  %ct_p = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wi_p)
  %ref_p = call float @pbrt_hg_p(float %ct_p, float 0x3FE99999A0000000)
  %ok_hgp = call i32 @near_f32(float %pdf_p, float %ref_p, float 0x3EE0000000000000) ; < 7.6e-6
  call void @lml_test_assert_true(i32 %ok_hgp, ptr @m_ok)

  %pdf_n = call float @pbrt_hg_sample(%struct.Vec3f %wo, float 0xBFE99999A0000000, %struct.Vec2f %u, ptr %wi_hg) ; g = -0.8
  %wi_n = load %struct.Vec3f, ptr %wi_hg, align 4
  %ct_n = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %wi_n)
  %ref_n = call float @pbrt_hg_p(float %ct_n, float 0xBFE99999A0000000)
  %ok_hgn = call i32 @near_f32(float %pdf_n, float %ref_n, float 0x3EE0000000000000)
  call void @lml_test_assert_true(i32 %ok_hgn, ptr @m_ok)

  %pdf_p1 = call float @pbrt_hg_sample(%struct.Vec3f %wo, float 1.0, %struct.Vec2f %u, ptr %wi_hg)
  %pdf_m1 = call float @pbrt_hg_sample(%struct.Vec3f %wo, float -1.0, %struct.Vec2f %u, ptr %wi_hg)
  %hp1_ok0 = fcmp ogt float %pdf_p1, 0.0
  %hp1_ok1 = fcmp olt float %pdf_p1, 0x7FF0000000000000
  %hm1_ok0 = fcmp ogt float %pdf_m1, 0.0
  %hm1_ok1 = fcmp olt float %pdf_m1, 0x7FF0000000000000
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
  %pl_nan = call float @pbrt_piecewise_linear_eval(ptr %pw1_0, i32 2, float 0x7FF8000000000000)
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
  %ok_sz = call i32 @near_f32(float %sz0, float 0.0, float 0x3EB0C6F7A0000000)
  %ok_so = call i32 @near_f32(float %so0, float 1.0, float 0x3EB0C6F7A0000000)
  %rg_a = and i1 %ok_sn, %ok_sn2
  %rg_b = and i1 %ok_sh, %ok_sh2
  %rg_ab = and i1 %rg_a, %rg_b
  %rg_i = zext i1 %rg_ab to i32
  call void @lml_test_assert_true(i32 %rg_i, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_sz, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_so, ptr @m_ok)

  ; 6. MIS Balance/Power Heuristic, UniformConePDF, Blackbody edge cases
  %bh0 = call float @pbrt_balance_heuristic(i32 1, float 0.0, i32 1, float 0.0)
  %bh_inf = call float @pbrt_balance_heuristic(i32 1, float 0x7FF0000000000000, i32 1, float 1.0)
  %ph0 = call float @pbrt_power_heuristic(i32 1, float 0.0, i32 1, float 0.0)
  ; v4: IsInf(f*f) takes precedence even if the other square overflows.
  %ph_num = call float @pbrt_power_heuristic(i32 1, float 0x43F0000000000000, i32 1, float 1.0)
  %ph_den = call float @pbrt_power_heuristic(i32 1, float 1.0, i32 1, float 0x43F0000000000000)
  %ph_big = call float @pbrt_power_heuristic(i32 1, float 0x4410000000000000, i32 1, float 0x4410000000000000)
  %ph_inf = call float @pbrt_power_heuristic(i32 1, float 0x7FF0000000000000, i32 1, float 1.0)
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
  %ok_sl0 = call i32 @near_f32(float %sl0, float 0.25, float 0x3EB0C6F7A0000000)
  %ok_il0 = call i32 @near_f32(float %il0, float 0.25, float 0x3EB0C6F7A0000000)
  %ok_slz = call i32 @near_f32(float %sl_z, float 0.0, float 0.0)
  %ok_sl1 = call i32 @near_f32(float %sl_1, float 0x3FEFFFFFE0000000, float 0.0)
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
  %u37_0 = insertvalue %struct.Vec2f poison, float 0x3FD3333340000000, 0
  %u37 = insertvalue %struct.Vec2f %u37_0, float 0x3FE6666660000000, 1
  %pz1 = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u37, ptr %z0)
  %pz1x = extractvalue %struct.Vec2f %pz1, 0
  %pz1y = extractvalue %struct.Vec2f %pz1, 1
  %bpz1 = call float @pbrt_bilinear_pdf(%struct.Vec2f %pz1, ptr %z0)
  %upz1 = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pz1, ptr %z0)
  %upz1x = extractvalue %struct.Vec2f %upz1, 0
  %upz1y = extractvalue %struct.Vec2f %upz1, 1
  %ok_z1a = call i32 @near_f32(float %pz1x, float 0x3FD3333340000000, float 0x3EB0C6F7A0000000)
  %ok_z1b = call i32 @near_f32(float %pz1y, float 0x3FE6666660000000, float 0x3EB0C6F7A0000000)
  %ok_z1c = call i32 @near_f32(float %bpz1, float 1.0, float 0.0)
  %ok_z1d = call i32 @near_f32(float %upz1x, float 0x3FD3333340000000, float 0x3EB0C6F7A0000000)
  %ok_z1e = call i32 @near_f32(float %upz1y, float 0x3FE6666660000000, float 0x3EB0C6F7A0000000)
  call void @lml_test_assert_true(i32 %ok_z1a, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1b, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1c, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1d, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_z1e, ptr @m_ok)

  ; u = (0.99, 0.01)
  %u99_0 = insertvalue %struct.Vec2f poison, float 0x3FEFAE1480000000, 0
  %u99 = insertvalue %struct.Vec2f %u99_0, float 0x3F847AE140000000, 1
  %pz2 = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u99, ptr %z0)
  %pz2x = extractvalue %struct.Vec2f %pz2, 0
  %pz2y = extractvalue %struct.Vec2f %pz2, 1
  %bpz2 = call float @pbrt_bilinear_pdf(%struct.Vec2f %pz2, ptr %z0)
  %upz2 = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pz2, ptr %z0)
  %upz2x = extractvalue %struct.Vec2f %upz2, 0
  %upz2y = extractvalue %struct.Vec2f %upz2, 1
  %ok_z2a = call i32 @near_f32(float %pz2x, float 0x3FEFAE1480000000, float 0x3EB0C6F7A0000000)
  %ok_z2b = call i32 @near_f32(float %pz2y, float 0x3F847AE140000000, float 0x3EB0C6F7A0000000)
  %ok_z2c = call i32 @near_f32(float %bpz2, float 1.0, float 0.0)
  %ok_z2d = call i32 @near_f32(float %upz2x, float 0x3FEFAE1480000000, float 0x3EB0C6F7A0000000)
  %ok_z2e = call i32 @near_f32(float %upz2y, float 0x3F847AE140000000, float 0x3EB0C6F7A0000000)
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
  %u40_0 = insertvalue %struct.Vec2f poison, float 0x3FD99999A0000000, 0
  %u40 = insertvalue %struct.Vec2f %u40_0, float 0.0, 1
  %pe = call %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u40, ptr %e0)
  %pex = extractvalue %struct.Vec2f %pe, 0
  %pey = extractvalue %struct.Vec2f %pe, 1
  %upe = call %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %pe, ptr %e0)
  %upex = extractvalue %struct.Vec2f %upe, 0
  %upey = extractvalue %struct.Vec2f %upe, 1
  %ok_ea = call i32 @near_f32(float %pex, float 0x3FD99999A0000000, float 0x3EB0C6F7A0000000)
  %ok_eb = call i32 @near_f32(float %pey, float 0.0, float 0.0)
  %ok_ec = call i32 @near_f32(float %upex, float 0x3FD99999A0000000, float 0x3EB0C6F7A0000000)
  %ok_ed = call i32 @near_f32(float %upey, float 0.0, float 0.0)
  call void @lml_test_assert_true(i32 %ok_ea, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_eb, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_ec, ptr @m_ok)
  call void @lml_test_assert_true(i32 %ok_ed, ptr @m_ok)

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
  %ok_nza = call i32 @near_f32(float %upnzx, float 0x3FD3333340000000, float 0x3EE4F8B580000000)
  %ok_nzb = call i32 @near_f32(float %upnzy, float 0x3FE6666660000000, float 0x3EE4F8B580000000)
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

define dso_local void @test_math_all() nounwind {
entry:
  call void @t_float_bits()
  call void @t_vec_frame_oct()
  call void @t_bounds3()
  call void @t_matrix_xform()
  call void @t_sampling()
  call void @t_lowdiscrepancy()
  call void @t_noise_bezier()
  call void @t_spectrum_basic()
  call void @t_rgb2spec()
  call void @t_scattering()
  call void @t_edge_nan_mat_bounds()
  call void @t_edge_ld_hg_spec()
  call void @t_linear_bilinear_zero_weights()
  call void @t_sobol_simd8()
  ret void
}
