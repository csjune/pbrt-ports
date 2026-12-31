; lib/math/float_bits.ll -- PBRT Gamma, rounded arithmetic, Interval arithmetic,
; and thin forwarding shims to lml/math and lml/core helpers.

%struct.Interval = type { float, float }

declare float @lml_fclamp(float, float, float) memory(none)
declare float @llvm.fma.f32(float, float, float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.copysign.f32(float, float)
declare i1 @llvm.is.fpclass.f32(float, i32 immarg)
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
entry:
  ; The FP32 library solver already uses v4's DifferenceOfProducts. In
  ; FP64 its wider discriminant can move a patch hit by one or more ULPs.
  %width = ptrtoint ptr getelementptr (float, ptr null, i64 1) to i64
  %wide = icmp eq i64 %width, 8
  %quadratic = fcmp one float %af, 0.0
  %use_v4 = and i1 %wide, %quadratic
  br i1 %use_v4, label %discriminant, label %library
discriminant:
  %a4 = fmul float 4.0, %af
  %disc = call float @pbrt_diff_of_products(float %bf, float %bf, float %a4, float %cf)
  ; Keep the library's scaling and cancellation guards outside the normal range.
  %normal = call i1 @llvm.is.fpclass.f32(float %disc, i32 264)
  br i1 %normal, label %sign, label %library
sign:
  %positive = fcmp ogt float %disc, 0.0
  br i1 %positive, label %solve, label %miss
solve:
  %root = call float @llvm.sqrt.f32(float %disc)
  %signed = call float @llvm.copysign.f32(float %root, float %bf)
  %sum = fadd float %bf, %signed
  %q = fmul float -0.5, %sum
  %t0 = fdiv float %q, %af
  %t1 = fdiv float %cf, %q
  %bad0 = call i1 @llvm.is.fpclass.f32(float %t0, i32 519)
  %bad1 = call i1 @llvm.is.fpclass.f32(float %t1, i32 519)
  %bad = or i1 %bad0, %bad1
  br i1 %bad, label %library, label %order
order:
  %swap = fcmp ogt float %t0, %t1
  %lo = select i1 %swap, float %t1, float %t0
  %hi = select i1 %swap, float %t0, float %t1
  store float %lo, ptr %out_t0, align 4
  store float %hi, ptr %out_t1, align 4
  ret i32 1
miss:
  ret i32 0
library:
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
