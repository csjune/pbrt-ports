; lib/math/float_bits.ll -- PBRT Gamma, rounded arithmetic, Interval arithmetic,
; and thin forwarding shims to lml/math and lml/core helpers.

%struct.Interval = type { float, float }

declare float @lml_fclamp(float, float, float) memory(none)
declare float @llvm.fma.f32(float, float, float)
declare float @pbrt_cpu_safe_asinf(float) memory(none)
declare float @pbrt_cpu_safe_acosf(float) memory(none)
declare i32 @lml_quadratic_compensated(float, float, float, ptr captures(none), ptr captures(none))
declare i32 @lml_find_interval_f32(i32, ptr captures(none), float) memory(read)

; ============================================================================
; Gamma & Rounded Arithmetic
; ============================================================================

declare float @lml_add_then_next_up(float, float) nounwind memory(none)
declare float @lml_add_then_next_down(float, float) nounwind memory(none)
declare float @lml_sub_then_next_up(float, float) nounwind memory(none)
declare float @lml_sub_then_next_down(float, float) nounwind memory(none)
declare float @lml_mul_then_next_up(float, float) nounwind memory(none)
declare float @lml_mul_then_next_down(float, float) nounwind memory(none)
declare float @lml_div_then_next_up(float, float) nounwind memory(none)
declare float @lml_div_then_next_down(float, float) nounwind memory(none)
declare %struct.Interval @lml_interval_from_error(float, float) nounwind memory(none)
declare %struct.Interval @lml_interval_add(%struct.Interval, %struct.Interval) nounwind memory(none)
declare %struct.Interval @lml_interval_sub(%struct.Interval, %struct.Interval) nounwind memory(none)
declare %struct.Interval @lml_interval_mul(%struct.Interval, %struct.Interval) nounwind memory(none)

define dso_local float @pbrt_gamma(i32 %n) nounwind memory(none) alwaysinline {
entry:
  %nf = sitofp i32 %n to float
  ; MachineEpsilon * 0.5 = 2^-24 = 0x3E70000000000000
  %ne = fmul float %nf, f0x33800000
  %den = fsub float 1.0, %ne
  %res = fdiv float %ne, %den
  ret float %res
}

define dso_local float @pbrt_add_then_next_up(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_add_then_next_up(float %a, float %b)
  ret float %res
}

define dso_local float @pbrt_add_then_next_down(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_add_then_next_down(float %a, float %b)
  ret float %res
}

define dso_local float @pbrt_sub_then_next_up(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_sub_then_next_up(float %a, float %b)
  ret float %res
}

define dso_local float @pbrt_sub_then_next_down(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_sub_then_next_down(float %a, float %b)
  ret float %res
}

define dso_local float @pbrt_mul_then_next_up(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_mul_then_next_up(float %a, float %b)
  ret float %res
}

define dso_local float @pbrt_mul_then_next_down(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_mul_then_next_down(float %a, float %b)
  ret float %res
}

define dso_local float @pbrt_div_then_next_up(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_div_then_next_up(float %a, float %b)
  ret float %res
}

define dso_local float @pbrt_div_then_next_down(float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %res = call float @lml_div_then_next_down(float %a, float %b)
  ret float %res
}

; ============================================================================
; CPU v4 rounds the first product with the already rounded second product,
; then adds only the error of the second product.
; ============================================================================

define dso_local float @pbrt_diff_of_products(float %a, float %b, float %c, float %d) nounwind memory(none) alwaysinline {
  %cd = fmul float %c, %d
  %neg_cd = fneg float %cd
  %value = call float @llvm.fma.f32(float %a, float %b, float %neg_cd)
  %neg_c = fneg float %c
  %error = call float @llvm.fma.f32(float %neg_c, float %d, float %cd)
  %r = fadd float %value, %error
  ret float %r
}

define dso_local float @pbrt_sum_of_products(float %a, float %b, float %c, float %d) nounwind memory(none) alwaysinline {
  %cd = fmul float %c, %d
  %neg_cd = fneg float %cd
  %value = call float @llvm.fma.f32(float %a, float %b, float %cd)
  %error = call float @llvm.fma.f32(float %c, float %d, float %neg_cd)
  %r = fadd float %value, %error
  ret float %r
}

define dso_local float @pbrt_clampf(float %v, float %lo, float %hi) nounwind memory(none) alwaysinline {
  %r = call float @lml_fclamp(float %v, float %lo, float %hi)
  ret float %r
}

define dso_local float @pbrt_safe_asinf(float %x) nounwind memory(none) alwaysinline {
  %r = call float @pbrt_cpu_safe_asinf(float %x)
  ret float %r
}

define dso_local float @pbrt_safe_acosf(float %x) nounwind memory(none) alwaysinline {
  %r = call float @pbrt_cpu_safe_acosf(float %x)
  ret float %r
}

define dso_local i32 @pbrt_quadratic(float %af, float %bf, float %cf, ptr captures(none) %out_t0, ptr captures(none) %out_t1) nounwind alwaysinline {
  %r = call i32 @lml_quadratic_compensated(float %af, float %bf, float %cf, ptr %out_t0, ptr %out_t1)
  ret i32 %r
}

; Note: pbrt_find_interval_f32 takes (arr, sz, val) while lml_find_interval_f32 takes (n, arr, val).
define dso_local i32 @pbrt_find_interval_f32(ptr captures(none) %arr, i32 %sz, float %val) nounwind memory(read) alwaysinline {
  %r = call i32 @lml_find_interval_f32(i32 %sz, ptr %arr, float %val)
  ret i32 %r
}

; ============================================================================
; Interval Arithmetic
; ============================================================================

define dso_local %struct.Interval @pbrt_interval_from_err(float %v, float %err) nounwind memory(none) alwaysinline {
entry:
  %res = call %struct.Interval @lml_interval_from_error(float %v, float %err)
  ret %struct.Interval %res
}

define dso_local %struct.Interval @pbrt_interval_add(%struct.Interval %a, %struct.Interval %b) nounwind memory(none) alwaysinline {
entry:
  %res = call %struct.Interval @lml_interval_add(%struct.Interval %a, %struct.Interval %b)
  ret %struct.Interval %res
}

define dso_local %struct.Interval @pbrt_interval_sub(%struct.Interval %a, %struct.Interval %b) nounwind memory(none) alwaysinline {
entry:
  %res = call %struct.Interval @lml_interval_sub(%struct.Interval %a, %struct.Interval %b)
  ret %struct.Interval %res
}

define dso_local %struct.Interval @pbrt_interval_mul(%struct.Interval %a, %struct.Interval %b) nounwind memory(none) alwaysinline {
entry:
  %res = call %struct.Interval @lml_interval_mul(%struct.Interval %a, %struct.Interval %b)
  ret %struct.Interval %res
}


; CPU util/math.h Lerp: the products and the complement round in Float.
; Generic monotone interpolation has a different rounding contract.
define dso_local float @pbrt_lerp(float %t, float %a, float %b) nounwind memory(none) alwaysinline {
entry:
  %u = fsub float 1.0, %t
  %left = fmul float %u, %a
  %right = fmul float %t, %b
  %r = fadd float %left, %right
  ret float %r
}
