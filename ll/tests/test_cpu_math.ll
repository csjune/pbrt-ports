; SPDX-License-Identifier: Apache-2.0
; MPFR cases from data/math/cpu/cpu_math_tests.inc. Both fixed-width APIs
; are available in both builds. Compare bits, including the sign of zero.

declare void @lml_test_record(ptr, i32)
declare float @llvm.fma.f32(float, float, float)
declare double @llvm.fma.f64(double, double, double)
declare double @pbrt_cpu_acos(double)
declare float @pbrt_cpu_acosf(float)
declare double @pbrt_cpu_asin(double)
declare float @pbrt_cpu_asinf(float)
declare double @pbrt_cpu_atan(double)
declare double @pbrt_cpu_atan2(double, double)
declare float @pbrt_cpu_atan2f(float, float)
declare float @pbrt_cpu_atanf(float)
declare double @pbrt_cpu_atanh(double)
declare float @pbrt_cpu_atanhf(float)
declare double @pbrt_cpu_cbrt(double)
declare double @pbrt_cpu_cos(double)
declare float @pbrt_cpu_cosf(float)
declare double @pbrt_cpu_cosh(double)
declare float @pbrt_cpu_coshf(float)
declare double @pbrt_cpu_erf(double)
declare double @pbrt_cpu_erfc(double)
declare float @pbrt_cpu_erfcf(float)
declare float @pbrt_cpu_erff(float)
declare double @pbrt_cpu_erfinv(double)
declare double @pbrt_cpu_exp(double)
declare double @pbrt_cpu_exp2(double)
declare float @pbrt_cpu_exp2f(float)
declare float @pbrt_cpu_expf(float)
declare double @pbrt_cpu_expm1(double)
declare float @pbrt_cpu_expm1f(float)
declare double @pbrt_cpu_fmod(double, double)
declare float @pbrt_cpu_fmodf(float, float)
declare double @pbrt_cpu_ldexp(double, i32)
declare float @pbrt_cpu_ldexpf(float, i32)
declare double @pbrt_cpu_log(double)
declare double @pbrt_cpu_log10(double)
declare float @pbrt_cpu_log10f(float)
declare double @pbrt_cpu_log1p(double)
declare float @pbrt_cpu_log1pf(float)
declare double @pbrt_cpu_log2(double)
declare float @pbrt_cpu_log2f(float)
declare float @pbrt_cpu_logf(float)
declare double @pbrt_cpu_pow(double, double)
declare float @pbrt_cpu_powf(float, float)
declare double @pbrt_cpu_sin(double)
declare float @pbrt_cpu_sinf(float)
declare double @pbrt_cpu_sinh(double)
declare float @pbrt_cpu_sinhf(float)
declare double @pbrt_cpu_tan(double)
declare float @pbrt_cpu_tanf(float)
declare double @pbrt_cpu_tanh(double)
declare float @pbrt_cpu_tanhf(float)

@cpu_exponential_rounding = private unnamed_addr constant [30 x i8] c"math/cpu_exponential_rounding\00"
@cpu_logarithm_rounding = private unnamed_addr constant [28 x i8] c"math/cpu_logarithm_rounding\00"
@cpu_power_rounding = private unnamed_addr constant [24 x i8] c"math/cpu_power_rounding\00"
@cpu_inverse_angles = private unnamed_addr constant [24 x i8] c"math/cpu_inverse_angles\00"
@cpu_large_angles = private unnamed_addr constant [22 x i8] c"math/cpu_large_angles\00"
@cpu_wavelength_and_scattering = private unnamed_addr constant [35 x i8] c"math/cpu_wavelength_and_scattering\00"
@cpu_scaling_and_remainders = private unnamed_addr constant [32 x i8] c"math/cpu_scaling_and_remainders\00"
@cpu_fused_rounding = private unnamed_addr constant [24 x i8] c"math/cpu_fused_rounding\00"
@cpu_inverse_error = private unnamed_addr constant [23 x i8] c"math/cpu_inverse_error\00"
@cpu_special_values = private unnamed_addr constant [24 x i8] c"math/cpu_special_values\00"

define internal i1 @check32(i1 %ok, float %x, float %reference) nounwind memory(none) {
entry:
  %a = bitcast float %x to i32
  %b = bitcast float %reference to i32
  %same = icmp eq i32 %a, %b
  %result = and i1 %ok, %same
  ret i1 %result
}

define internal i1 @check64(i1 %ok, double %x, double %reference) nounwind memory(none) {
entry:
  %a = bitcast double %x to i64
  %b = bitcast double %reference to i64
  %same = icmp eq i64 %a, %b
  %result = and i1 %ok, %same
  ret i1 %result
}

; Both entry points stay fixed-width when the renderer changes precision.
declare float @pbrt_cpu_cbrtf(float)
declare float @pbrt_cpu_erfinvf(float)
declare float @pbrt_cpu_safe_asinf(float)
declare float @pbrt_cpu_safe_acosf(float)
declare double @pbrt_cpu_safe_asin(double)
declare double @pbrt_cpu_safe_acos(double)
declare void @pbrt_cpu_sincosf(float, ptr, ptr)
declare void @pbrt_cpu_sincos(double, ptr, ptr)
declare { float, float } @pbrt_cpu_sincos_pairf(float)
declare { double, double } @pbrt_cpu_sincos_pair(double)
declare <4 x float> @pbrt_cpu_exp4f(<4 x float>)
declare <4 x float> @pbrt_cpu_log4f(<4 x float>)
declare <4 x double> @pbrt_cpu_exp4(<4 x double>)
declare <4 x double> @pbrt_cpu_log4(<4 x double>)
declare i1 @llvm.vector.reduce.and.v4i1(<4 x i1>)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare void @pbrt_append_f32(ptr, float)
declare i32 @pbrt_parse_number_f32(ptr, i64, i1, ptr)

%struct.LmlByteBuf = type { ptr, i32, i32 }

@name_fixed_cpu = private unnamed_addr constant [22 x i8] c"math/cpu_fixed_widths\00"
@name_f32_text = private unnamed_addr constant [17 x i8] c"io/binary32_text\00"

define internal i1 @fixed_cpu() nounwind {
entry:
  %s32p = alloca float, align 8
  %c32p = alloca float, align 8
  ; The pointer API must preserve negative zero, including on wider builds.
  call void @pbrt_cpu_sincosf(float f0x80000000, ptr %s32p, ptr %c32p)
  %s32v = load float, ptr %s32p, align 8
  %c32v = load float, ptr %c32p, align 8
  %signed32 = call i1 @check32(i1 true, float %s32v, float f0x80000000)
  %unit32 = call i1 @check32(i1 %signed32, float %c32v, float 1.0)
  %pair32 = call { float, float } @pbrt_cpu_sincos_pairf(float 0.5)
  %s32 = extractvalue { float, float } %pair32, 0
  %c32 = extractvalue { float, float } %pair32, 1
  %sin32 = call i1 @check32(i1 %unit32, float %s32, float f0x3EF57744)
  %cos32 = call i1 @check32(i1 %sin32, float %c32, float f0x3F60A940)
  %hi32 = call float @pbrt_cpu_safe_asinf(float 1.125)
  %lo32 = call float @pbrt_cpu_safe_acosf(float -1.125)
  %half32 = call i1 @check32(i1 %cos32, float %hi32, float f0x3FC90FDB)
  %full32 = call i1 @check32(i1 %half32, float %lo32, float f0x40490FDB)
  %log32 = call <4 x float> @pbrt_cpu_log4f(<4 x float> <float f0x00000000, float f0x3F000000, float f0x3F800000, float f0x40000000>)
  %log32.valid = fcmp oeq <4 x float> %log32, <float f0xFF800000, float f0xBF317218, float f0x00000000, float f0x3F317218>
  %log32.all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %log32.valid)
  %exp32 = call <4 x float> @pbrt_cpu_exp4f(<4 x float> <float f0xFF800000, float f0xBF800000, float f0x00000000, float f0x7F800000>)
  %exp32.valid = fcmp oeq <4 x float> %exp32, <float f0x00000000, float f0x3EBC5AB2, float f0x3F800000, float f0x7F800000>
  %exp32.all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %exp32.valid)
  %s64p = alloca double, align 8
  %c64p = alloca double, align 8
  ; The pointer API must preserve negative zero, including on wider builds.
  call void @pbrt_cpu_sincos(double f0x8000000000000000, ptr %s64p, ptr %c64p)
  %s64v = load double, ptr %s64p, align 8
  %c64v = load double, ptr %c64p, align 8
  %signed64 = call i1 @check64(i1 true, double %s64v, double f0x8000000000000000)
  %unit64 = call i1 @check64(i1 %signed64, double %c64v, double 1.0)
  %pair64 = call { double, double } @pbrt_cpu_sincos_pair(double 0.5)
  %s64 = extractvalue { double, double } %pair64, 0
  %c64 = extractvalue { double, double } %pair64, 1
  %sin64 = call i1 @check64(i1 %unit64, double %s64, double f0x3FDEAEE8744B05F0)
  %cos64 = call i1 @check64(i1 %sin64, double %c64, double f0x3FEC1528065B7D50)
  %hi64 = call double @pbrt_cpu_safe_asin(double 1.125)
  %lo64 = call double @pbrt_cpu_safe_acos(double -1.125)
  %half64 = call i1 @check64(i1 %cos64, double %hi64, double f0x3FF921FB54442D18)
  %full64 = call i1 @check64(i1 %half64, double %lo64, double f0x400921FB54442D18)
  %log64 = call <4 x double> @pbrt_cpu_log4(<4 x double> <double f0x0000000000000000, double f0x3FE0000000000000, double f0x3FF0000000000000, double f0x4000000000000000>)
  %log64.valid = fcmp oeq <4 x double> %log64, <double f0xFFF0000000000000, double f0xBFE62E42FEFA39EF, double f0x0000000000000000, double f0x3FE62E42FEFA39EF>
  %log64.all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %log64.valid)
  %exp64 = call <4 x double> @pbrt_cpu_exp4(<4 x double> <double f0xFFF0000000000000, double f0xBFF0000000000000, double f0x0000000000000000, double f0x7FF0000000000000>)
  %exp64.valid = fcmp oeq <4 x double> %exp64, <double f0x0000000000000000, double f0x3FD78B56362CEF38, double f0x3FF0000000000000, double f0x7FF0000000000000>
  %exp64.all = call i1 @llvm.vector.reduce.and.v4i1(<4 x i1> %exp64.valid)
  %root = call float @pbrt_cpu_cbrtf(float -8.0)
  %inv = call float @pbrt_cpu_erfinvf(float 0.5)
  %cube = call i1 @check32(i1 %full32, float %root, float -2.0)
  %erf = call i1 @check32(i1 %cube, float %inv, float f0x3EF430FE)
  %ok1 = and i1 %erf, %full64
  %ok2 = and i1 %ok1, %log32.all
  %ok3 = and i1 %ok2, %exp32.all
  %ok4 = and i1 %ok3, %log64.all
  %ok5 = and i1 %ok4, %exp64.all
  ret i1 %ok5
}

; The same formatter writes m44f EXR attributes and binary32 PLY values
; in both builds. Check spelling and bit-for-bit parsing of finite values.
define internal i1 @float_text_case(float %v, ptr %expected, i1 %finite) nounwind {
entry:
  %buf = alloca %struct.LmlByteBuf, align 8
  %number = alloca float, align 4
  call void @lml_buf_init(ptr %buf)
  call void @pbrt_append_f32(ptr %buf, float %v)
  %data = load ptr, ptr %buf, align 8
  %allocated = icmp ne ptr %data, null
  br i1 %allocated, label %compare, label %finish
compare:
  %match = call i32 @lml_str_eq(ptr %data, ptr %expected)
  %same = icmp ne i32 %match, 0
  %parse = and i1 %same, %finite
  br i1 %parse, label %round_trip, label %finish
round_trip:
  %length = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %n = load i32, ptr %length, align 4
  %size = zext i32 %n to i64
  store float 0.0, ptr %number, align 4
  %status = call i32 @pbrt_parse_number_f32(ptr %data, i64 %size, i1 false, ptr %number)
  %parsed = icmp ne i32 %status, 0
  %actual = load float, ptr %number, align 4
  %valid = call i1 @check32(i1 %parsed, float %actual, float %v)
  br label %finish
finish:
  %ok = phi i1 [ false, %entry ], [ %same, %compare ], [ %valid, %round_trip ]
  call void @lml_buf_free(ptr %buf)
  ret i1 %ok
}

@f32_negzero = private unnamed_addr constant [3 x i8] c"-0\00"
@f32_tiny = private unnamed_addr constant [6 x i8] c"1e-45\00"
@f32_normal = private unnamed_addr constant [14 x i8] c"1.1754944e-38\00"
@f32_small = private unnamed_addr constant [5 x i8] c"1e-7\00"
@f32_fixed = private unnamed_addr constant [9 x i8] c"0.000001\00"
@f32_fraction = private unnamed_addr constant [8 x i8] c"-31.125\00"
@f32_integer = private unnamed_addr constant [10 x i8] c"100000000\00"
@f32_large = private unnamed_addr constant [4 x i8] c"1e9\00"
@f32_max = private unnamed_addr constant [13 x i8] c"3.4028235e38\00"
@f32_inf = private unnamed_addr constant [4 x i8] c"Inf\00"
@f32_ninf = private unnamed_addr constant [5 x i8] c"-Inf\00"
@f32_nan = private unnamed_addr constant [4 x i8] c"NaN\00"

define internal i1 @binary32_text() nounwind {
entry:
  %negzero = call i1 @float_text_case(float f0x80000000, ptr @f32_negzero, i1 true)
  %tiny = call i1 @float_text_case(float f0x00000001, ptr @f32_tiny, i1 true)
  %normal = call i1 @float_text_case(float f0x00800000, ptr @f32_normal, i1 true)
  %small = call i1 @float_text_case(float f0x33D6BF95, ptr @f32_small, i1 true)
  %fixed = call i1 @float_text_case(float f0x358637BD, ptr @f32_fixed, i1 true)
  %fraction = call i1 @float_text_case(float f0xC1F90000, ptr @f32_fraction, i1 true)
  %integer = call i1 @float_text_case(float f0x4CBEBC20, ptr @f32_integer, i1 true)
  %large = call i1 @float_text_case(float f0x4E6E6B28, ptr @f32_large, i1 true)
  %max = call i1 @float_text_case(float f0x7F7FFFFF, ptr @f32_max, i1 true)
  %inf = call i1 @float_text_case(float f0x7F800000, ptr @f32_inf, i1 false)
  %ninf = call i1 @float_text_case(float f0xFF800000, ptr @f32_ninf, i1 false)
  %nan = call i1 @float_text_case(float f0x7FC12345, ptr @f32_nan, i1 false)
  %ok1 = and i1 %negzero, %tiny
  %ok2 = and i1 %ok1, %normal
  %ok3 = and i1 %ok2, %small
  %ok4 = and i1 %ok3, %fixed
  %ok5 = and i1 %ok4, %fraction
  %ok6 = and i1 %ok5, %integer
  %ok7 = and i1 %ok6, %large
  %ok8 = and i1 %ok7, %max
  %ok9 = and i1 %ok8, %inf
  %ok10 = and i1 %ok9, %ninf
  %ok11 = and i1 %ok10, %nan
  ret i1 %ok11
}

define dso_local void @test_cpu_math() nounwind {
entry:
  %fixed = call i1 @fixed_cpu()
  %fixed_ok = zext i1 %fixed to i32
  call void @lml_test_record(ptr @name_fixed_cpu, i32 %fixed_ok)
  %text = call i1 @binary32_text()
  %text_ok = zext i1 %text to i32
  call void @lml_test_record(ptr @name_f32_text, i32 %text_ok)
  ; exponential rounding
  %v1 = call float @pbrt_cpu_expf(float f0xBB4A2C40)
  %ok1 = call i1 @check32(i1 true, float %v1, float f0x3F7F3623)
  %v2 = call float @pbrt_cpu_exp2f(float f0x3B429D37)
  %ok2 = call i1 @check32(i1 %ok1, float %v2, float f0x3F804385)
  %v3 = call float @pbrt_cpu_expm1f(float f0x3F000001)
  %ok3 = call i1 @check32(i1 %ok2, float %v3, float f0x3F26129B)
  %v4 = call double @pbrt_cpu_exp(double f0xBF5D53C7EA069A48)
  %ok4 = call i1 @check64(i1 %ok3, double %v4, double f0x3FEFF159779E61EF)
  %v5 = call double @pbrt_cpu_exp2(double f0x3FE0000000000000)
  %ok5 = call i1 @check64(i1 %ok4, double %v5, double f0x3FF6A09E667F3BCD)
  %v6 = call double @pbrt_cpu_expm1(double f0x3CB0000000000000)
  %ok6 = call i1 @check64(i1 %ok5, double %v6, double f0x3CB0000000000001)
  %v7 = call double @pbrt_cpu_exp2(double f0xC090CC0000000000)
  %ok7 = call i1 @check64(i1 %ok6, double %v7, double f0x0000000000000000)
  %v8 = call double @pbrt_cpu_exp2(double f0xC090C80000000000)
  %ok8 = call i1 @check64(i1 %ok7, double %v8, double f0x0000000000000001)
  %g8 = zext i1 %ok8 to i32
  call void @lml_test_record(ptr @cpu_exponential_rounding, i32 %g8)

  ; logarithm rounding
  %v9 = call float @pbrt_cpu_logf(float f0x3C413D3A)
  %ok9 = call i1 @check32(i1 true, float %v9, float f0xC08E158F)
  %v10 = call float @pbrt_cpu_log2f(float f0x3F80E3A7)
  %ok10 = call i1 @check32(i1 %ok9, float %v10, float f0x3C23A60D)
  %v11 = call float @pbrt_cpu_log10f(float f0x3F80F1BB)
  %ok11 = call i1 @check32(i1 %ok10, float %v11, float f0x3B513199)
  %v12 = call float @pbrt_cpu_log1pf(float f0x35400003)
  %ok12 = call i1 @check32(i1 %ok11, float %v12, float f0x353FFFFF)
  %v13 = call double @pbrt_cpu_log(double f0x3FF1000000000001)
  %ok13 = call i1 @check64(i1 %ok12, double %v13, double f0x3FAF0A30C01162C4)
  %v14 = call double @pbrt_cpu_log2(double f0x0000000000000001)
  %ok14 = call i1 @check64(i1 %ok13, double %v14, double f0xC090C80000000000)
  %v15 = call double @pbrt_cpu_log10(double f0x3FE8CDAADF755596)
  %ok15 = call i1 @check64(i1 %ok14, double %v15, double f0xBFBC52D5C11A8B91)
  %v16 = call double @pbrt_cpu_log1p(double f0x4000000000000000)
  %ok16 = call i1 @check64(i1 %ok15, double %v16, double f0x3FF193EA7AAD030B)
  %g16 = zext i1 %ok16 to i32
  call void @lml_test_record(ptr @cpu_logarithm_rounding, i32 %g16)

  ; power rounding
  %v17 = call float @pbrt_cpu_powf(float f0x41300000, float f0x40E00000)
  %ok17 = call i1 @check32(i1 true, float %v17, float f0x4B94ACE2)
  %v18 = call double @pbrt_cpu_pow(double f0x4014000000000000, double f0x4037000000000000)
  %ok18 = call i1 @check64(i1 %ok17, double %v18, double f0x43452D02C7E14AF6)
  %v19 = call double @pbrt_cpu_pow(double f0x3298000000000000, double f0x4014000000000000)
  %ok19 = call i1 @check64(i1 %ok18, double %v19, double f0x000000000000007A)
  %v20 = call double @pbrt_cpu_pow(double f0x3FEFFFFFFFFFFFFF, double f0x3FF8000000000000)
  %ok20 = call i1 @check64(i1 %ok19, double %v20, double f0x3FEFFFFFFFFFFFFF)
  %v21 = call double @pbrt_cpu_pow(double f0x6690000000000001, double f0x3FF8000000000000)
  %ok21 = call i1 @check64(i1 %ok20, double %v21, double f0x79E0000000000002)
  %v22 = call double @pbrt_cpu_cbrt(double f0x8000000000000001)
  %ok22 = call i1 @check64(i1 %ok21, double %v22, double f0xA990000000000000)
  %g22 = zext i1 %ok22 to i32
  call void @lml_test_record(ptr @cpu_power_rounding, i32 %g22)

  ; inverse angles
  %v23 = call float @pbrt_cpu_asinf(float f0x3F083A1A)
  %ok23 = call i1 @check32(i1 true, float %v23, float f0x3F0FA5B2)
  %v24 = call float @pbrt_cpu_acosf(float f0x328885A3)
  %ok24 = call i1 @check32(i1 %ok23, float %v24, float f0x3FC90FDB)
  %v25 = call float @pbrt_cpu_acosf(float f0x39826222)
  %ok25 = call i1 @check32(i1 %ok24, float %v25, float f0x3FC907B5)
  %v26 = call float @pbrt_cpu_atanf(float f0x3D8D6B23)
  %ok26 = call i1 @check32(i1 %ok25, float %v26, float f0x3D8D31C3)
  %v27 = call float @pbrt_cpu_atan2f(float f0x4D04AC15, float f0xCB4A4B2A)
  %ok27 = call i1 @check32(i1 %ok26, float %v27, float f0x3FD5392B)
  %v28 = call float @pbrt_cpu_atan2f(float f0x00000003, float f0x40000000)
  %ok28 = call i1 @check32(i1 %ok27, float %v28, float f0x00000001)
  %v29 = call double @pbrt_cpu_asin(double f0x3F9E3F7E2FF5115F)
  %ok29 = call i1 @check64(i1 %ok28, double %v29, double f0x3F9E409E957E1366)
  %v30 = call double @pbrt_cpu_asin(double f0x3FBF6DAC57A0D493)
  %ok30 = call i1 @check64(i1 %ok29, double %v30, double f0x3FBF8205A0932912)
  %v31 = call double @pbrt_cpu_acos(double f0x3FEFFFFFFFFFFFFF)
  %ok31 = call i1 @check64(i1 %ok30, double %v31, double f0x3E50000000000000)
  %v32 = call double @pbrt_cpu_acos(double f0xBFEFFFFFFFFFFFFF)
  %ok32 = call i1 @check64(i1 %ok31, double %v32, double f0x400921FB52442D18)
  %v33 = call double @pbrt_cpu_atan(double f0x3FEFFFFFFFFFFFFF)
  %ok33 = call i1 @check64(i1 %ok32, double %v33, double f0x3FE921FB54442D18)
  %v34 = call double @pbrt_cpu_atan2(double f0x4328F830D8FB5B0E, double f0x4329E784F740B792)
  %ok34 = call i1 @check64(i1 %ok33, double %v34, double f0x3FE88B759D2FD1E3)
  %v35 = call double @pbrt_cpu_atan2(double f0x429D3F11D261A742, double f0x4338632BB130799C)
  %ok35 = call i1 @check64(i1 %ok34, double %v35, double f0x3F53301752AB8D17)
  %v36 = call double @pbrt_cpu_atan2(double f0x0000000000000003, double f0x4000000000000000)
  %ok36 = call i1 @check64(i1 %ok35, double %v36, double f0x0000000000000001)
  %v37 = call double @pbrt_cpu_atan2(double f0x8000000000000003, double f0x4000000000000000)
  %ok37 = call i1 @check64(i1 %ok36, double %v37, double f0x8000000000000001)
  %g37 = zext i1 %ok37 to i32
  call void @lml_test_record(ptr @cpu_inverse_angles, i32 %g37)

  ; large angles
  %v38 = call float @pbrt_cpu_cosf(float f0x3FC90FDB)
  %ok38 = call i1 @check32(i1 true, float %v38, float f0xB33BBD2E)
  %v39 = call float @pbrt_cpu_tanf(float f0x3FC90FDB)
  %ok39 = call i1 @check32(i1 %ok38, float %v39, float f0xCBAE8A4A)
  %v40 = call double @pbrt_cpu_cos(double f0x3FF921FB54442D18)
  %ok40 = call i1 @check64(i1 %ok39, double %v40, double f0x3C91A62633145C07)
  %v41 = call double @pbrt_cpu_tan(double f0x3FF921FB54442D18)
  %ok41 = call i1 @check64(i1 %ok40, double %v41, double f0x434D02967C31CDB5)
  %v42 = call float @pbrt_cpu_sinf(float f0x7F7FFFFF)
  %ok42 = call i1 @check32(i1 %ok41, float %v42, float f0xBF0599B3)
  %v43 = call float @pbrt_cpu_cosf(float f0x7F7FFFFF)
  %ok43 = call i1 @check32(i1 %ok42, float %v43, float f0x3F5A5F96)
  %v44 = call float @pbrt_cpu_tanf(float f0x7F7FFFFF)
  %ok44 = call i1 @check32(i1 %ok43, float %v44, float f0xBF1C9ECA)
  %v45 = call double @pbrt_cpu_sin(double f0x7FEFFFFFFFFFFFFF)
  %ok45 = call i1 @check64(i1 %ok44, double %v45, double f0x3F7452FC98B34E97)
  %v46 = call double @pbrt_cpu_cos(double f0x7FEFFFFFFFFFFFFF)
  %ok46 = call i1 @check64(i1 %ok45, double %v46, double f0xBFEFFFE62ECFAB75)
  %v47 = call double @pbrt_cpu_tan(double f0x7FEFFFFFFFFFFFFF)
  %ok47 = call i1 @check64(i1 %ok46, double %v47, double f0xBF74530CFE729484)
  %g47 = zext i1 %ok47 to i32
  call void @lml_test_record(ptr @cpu_large_angles, i32 %g47)

  ; wavelength and scattering
  %v48 = call float @pbrt_cpu_sinhf(float f0x3E000000)
  %ok48 = call i1 @check32(i1 true, float %v48, float f0x3E005566)
  %v49 = call float @pbrt_cpu_coshf(float f0x3E000000)
  %ok49 = call i1 @check32(i1 %ok48, float %v49, float f0x3F810055)
  %v50 = call float @pbrt_cpu_tanhf(float f0x3E000000)
  %ok50 = call i1 @check32(i1 %ok49, float %v50, float f0x3DFEACC9)
  %v51 = call float @pbrt_cpu_atanhf(float f0x3E000000)
  %ok51 = call i1 @check32(i1 %ok50, float %v51, float f0x3E00AC49)
  %v52 = call float @pbrt_cpu_erff(float f0x3E000000)
  %ok52 = call i1 @check32(i1 %ok51, float %v52, float f0x3E0FAF0D)
  %v53 = call float @pbrt_cpu_erfcf(float f0x3E000000)
  %ok53 = call i1 @check32(i1 %ok52, float %v53, float f0x3F5C143D)
  %v54 = call double @pbrt_cpu_sinh(double f0x3FC0000000000000)
  %ok54 = call i1 @check64(i1 %ok53, double %v54, double f0x3FC00AACCD00D2F1)
  %v55 = call double @pbrt_cpu_cosh(double f0x3FC0000000000000)
  %ok55 = call i1 @check64(i1 %ok54, double %v55, double f0x3FF0200AAC16DB6F)
  %v56 = call double @pbrt_cpu_cosh(double f0x3E4FFFFFFFFFFFFF)
  %ok56 = call i1 @check64(i1 %ok55, double %v56, double f0x3FF0000000000000)
  %v57 = call double @pbrt_cpu_cosh(double f0x3E50000000000000)
  %ok57 = call i1 @check64(i1 %ok56, double %v57, double f0x3FF0000000000001)
  %v58 = call double @pbrt_cpu_cosh(double f0xBE50000000000000)
  %ok58 = call i1 @check64(i1 %ok57, double %v58, double f0x3FF0000000000001)
  %v59 = call double @pbrt_cpu_cosh(double f0x3E50000000000001)
  %ok59 = call i1 @check64(i1 %ok58, double %v59, double f0x3FF0000000000001)
  %v60 = call double @pbrt_cpu_tanh(double f0x3FC0000000000000)
  %ok60 = call i1 @check64(i1 %ok59, double %v60, double f0x3FBFD5992BC4B835)
  %v61 = call double @pbrt_cpu_atanh(double f0x3FC0000000000000)
  %ok61 = call i1 @check64(i1 %ok60, double %v61, double f0x3FC015891C9EAEF7)
  %v62 = call double @pbrt_cpu_erf(double f0x3FC0000000000000)
  %ok62 = call i1 @check64(i1 %ok61, double %v62, double f0x3FC1F5E1A35C3B89)
  %v63 = call double @pbrt_cpu_erfc(double f0x3FC0000000000000)
  %ok63 = call i1 @check64(i1 %ok62, double %v63, double f0x3FEB82879728F11E)
  %v64 = call float @pbrt_cpu_atanhf(float f0x3F7FFFFF)
  %ok64 = call i1 @check32(i1 %ok63, float %v64, float f0x410AA123)
  %v65 = call double @pbrt_cpu_atanh(double f0x3FEFFFFFFFFFFFFF)
  %ok65 = call i1 @check64(i1 %ok64, double %v65, double f0x4032B708872320E2)
  %v66 = call float @pbrt_cpu_erfcf(float f0x41180000)
  %ok66 = call i1 @check32(i1 %ok65, float %v66, float f0x00006912)
  %v67 = call double @pbrt_cpu_erfc(double f0x403A000000000000)
  %ok67 = call i1 @check64(i1 %ok66, double %v67, double f0x02A284BFE1CDEA24)
  %g67 = zext i1 %ok67 to i32
  call void @lml_test_record(ptr @cpu_wavelength_and_scattering, i32 %g67)

  ; scaling and remainders
  %v68 = call float @pbrt_cpu_ldexpf(float f0x3FC00000, i32 -149)
  %ok68 = call i1 @check32(i1 true, float %v68, float f0x00000002)
  %v69 = call double @pbrt_cpu_ldexp(double f0xBFF8000000000000, i32 -1074)
  %ok69 = call i1 @check64(i1 %ok68, double %v69, double f0x8000000000000002)
  %v70 = call float @pbrt_cpu_fmodf(float f0x7B800000, float f0x40400000)
  %ok70 = call i1 @check32(i1 %ok69, float %v70, float f0x3F800000)
  %v71 = call double @pbrt_cpu_fmod(double f0xFFE0000000000000, double f0x4008000000000000)
  %ok71 = call i1 @check64(i1 %ok70, double %v71, double f0xC000000000000000)
  %g71 = zext i1 %ok71 to i32
  call void @lml_test_record(ptr @cpu_scaling_and_remainders, i32 %g71)

  ; fused rounding
  %v72 = call double @llvm.fma.f64(double f0x3FF0000000000001, double f0x3FEFFFFFFFFFFFFE, double f0xBFF0000000000000)
  %ok72 = call i1 @check64(i1 true, double %v72, double f0xB970000000000000)
  %v73 = call double @llvm.fma.f64(double f0x7FEFFFFFFFFFFFFF, double f0x4000000000000000, double f0xFFEFFFFFFFFFFFFF)
  %ok73 = call i1 @check64(i1 %ok72, double %v73, double f0x7FEFFFFFFFFFFFFF)
  %v74 = call double @llvm.fma.f64(double f0x0000000000000001, double f0x7FE0000000000000, double f0xBCB0000000000000)
  %ok74 = call i1 @check64(i1 %ok73, double %v74, double f0x3CB0000000000000)
  %v75 = call double @llvm.fma.f64(double f0x3FF0000000000001, double f0x3FF8000000000000, double f0x8000000000000001)
  %ok75 = call i1 @check64(i1 %ok74, double %v75, double f0x3FF8000000000001)
  %v76 = call double @llvm.fma.f64(double f0x3FF0000000000001, double f0x3FF8000000000000, double f0x0000000000000001)
  %ok76 = call i1 @check64(i1 %ok75, double %v76, double f0x3FF8000000000002)
  %v77 = call double @llvm.fma.f64(double f0x0010000000000000, double f0x3CA0000000000000, double f0x0000000000000001)
  %ok77 = call i1 @check64(i1 %ok76, double %v77, double f0x0000000000000002)
  %v78 = call double @llvm.fma.f64(double f0x0010000000000000, double f0x3CA0000000000000, double f0x0000000000000002)
  %ok78 = call i1 @check64(i1 %ok77, double %v78, double f0x0000000000000002)
  %v79 = call double @llvm.fma.f64(double f0x8010000000000000, double f0x3CA0000000000000, double f0x8000000000000000)
  %ok79 = call i1 @check64(i1 %ok78, double %v79, double f0x8000000000000000)
  %v80 = call double @llvm.fma.f64(double f0x8000000000000000, double f0x3FF0000000000000, double f0x8000000000000000)
  %ok80 = call i1 @check64(i1 %ok79, double %v80, double f0x8000000000000000)
  %v81 = call double @llvm.fma.f64(double f0xBFF0000000000000, double f0x3FF0000000000000, double f0x3FF0000000000000)
  %ok81 = call i1 @check64(i1 %ok80, double %v81, double f0x0000000000000000)
  %v82 = call float @llvm.fma.f32(float f0x3F800001, float f0x3F7FFFFE, float f0xBF800000)
  %ok82 = call i1 @check32(i1 %ok81, float %v82, float f0xA8800000)
  %v83 = call float @llvm.fma.f32(float f0x3F800001, float f0x3FC00000, float f0x80000001)
  %ok83 = call i1 @check32(i1 %ok82, float %v83, float f0x3FC00001)
  %v84 = call float @llvm.fma.f32(float f0x3F800001, float f0x3FC00000, float f0x00000001)
  %ok84 = call i1 @check32(i1 %ok83, float %v84, float f0x3FC00002)
  %g84 = zext i1 %ok84 to i32
  call void @lml_test_record(ptr @cpu_fused_rounding, i32 %g84)

  ; inverse error
  %v85 = call double @pbrt_cpu_erfinv(double f0x3FED70A3D70A3D71)
  %ok85 = call i1 @check64(i1 true, double %v85, double f0x3FF3CE874A9B1A69)
  %v86 = call double @pbrt_cpu_erfinv(double f0xBFED70A3D70A3D71)
  %ok86 = call i1 @check64(i1 %ok85, double %v86, double f0xBFF3CE874A9B1A69)
  %v87 = call double @pbrt_cpu_erfinv(double f0x3FF0000000000000)
  %ok87 = call i1 @check64(i1 %ok86, double %v87, double f0x4017744F8F74E94A)
  %v88 = call double @pbrt_cpu_erfinv(double f0x8000000000000000)
  %ok88 = call i1 @check64(i1 %ok87, double %v88, double f0x8000000000000000)
  %g88 = zext i1 %ok88 to i32
  call void @lml_test_record(ptr @cpu_inverse_error, i32 %g88)

  ; special values
  %v89 = call float @pbrt_cpu_sinf(float f0x80000000)
  %ok89 = call i1 @check32(i1 true, float %v89, float f0x80000000)
  %v90 = call double @pbrt_cpu_log1p(double f0x8000000000000000)
  %ok90 = call i1 @check64(i1 %ok89, double %v90, double f0x8000000000000000)
  %v91 = call float @pbrt_cpu_fmodf(float f0xC0000000, float f0x3F800000)
  %ok91 = call i1 @check32(i1 %ok90, float %v91, float f0x80000000)
  %v92 = call double @pbrt_cpu_ldexp(double f0xBFF0000000000000, i32 -1075)
  %ok92 = call i1 @check64(i1 %ok91, double %v92, double f0x8000000000000000)
  %v93 = call double @pbrt_cpu_atan2(double f0x8000000000000000, double f0x8000000000000000)
  %ok93 = call i1 @check64(i1 %ok92, double %v93, double f0xC00921FB54442D18)
  %v94 = call float @pbrt_cpu_atan2f(float f0x00000000, float f0x80000000)
  %ok94 = call i1 @check32(i1 %ok93, float %v94, float f0x40490FDB)
  %v95 = call double @pbrt_cpu_pow(double f0x8000000000000000, double f0xC008000000000000)
  %ok95 = call i1 @check64(i1 %ok94, double %v95, double f0xFFF0000000000000)
  %v96 = call float @pbrt_cpu_expf(float f0xFF800000)
  %ok96 = call i1 @check32(i1 %ok95, float %v96, float f0x00000000)
  %v97 = call double @pbrt_cpu_log(double f0x0000000000000000)
  %ok97 = call i1 @check64(i1 %ok96, double %v97, double f0xFFF0000000000000)
  %v98 = call double @pbrt_cpu_pow(double f0xC000000000000000, double f0x3FE0000000000000)
  %nan98 = fcmp uno double %v98, %v98
  %ok98 = and i1 %ok97, %nan98
  %v99 = call double @pbrt_cpu_sin(double f0x7FF0000000000000)
  %nan99 = fcmp uno double %v99, %v99
  %ok99 = and i1 %ok98, %nan99
  %v100 = call float @pbrt_cpu_atanhf(float f0x3FC00000)
  %nan100 = fcmp uno float %v100, %v100
  %ok100 = and i1 %ok99, %nan100
  %g100 = zext i1 %ok100 to i32
  call void @lml_test_record(ptr @cpu_special_values, i32 %g100)

  ret void
}
