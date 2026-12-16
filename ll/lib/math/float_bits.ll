; lib/math/float_bits.ll -- PBRT Gamma, rounded arithmetic, Interval arithmetic,
; and thin forwarding shims to lml/math and lml/core helpers.

%struct.Interval = type { float, float }

declare float @lml_next_float_up(float) memory(none)
declare float @lml_next_float_down(float) memory(none)
declare float @lml_fclamp(float, float, float) memory(none)
declare float @lml_diff_of_products(float, float, float, float) memory(none)
declare float @lml_sum_of_products(float, float, float, float) memory(none)
declare float @lml_safe_asinf(float) memory(none)
declare float @lml_safe_acosf(float) memory(none)
declare i32 @lml_quadratic(float, float, float, ptr captures(none), ptr captures(none))
declare i32 @lml_find_interval_f32(i32, ptr readonly captures(none), float) memory(read)

; ============================================================================
; Gamma & Rounded Arithmetic
; ============================================================================

define dso_local float @pbrt_gamma(i32 %n) nounwind memory(none) alwaysinline {
entry:
  %nf = sitofp i32 %n to float
  ; MachineEpsilon * 0.5 = 2^-24 = 0x3E70000000000000
  %ne = fmul float %nf, 0x3E70000000000000
  %den = fsub float 1.0, %ne
  %res = fdiv float %ne, %den
  ret float %res
}

define dso_local float @pbrt_add_round_up(float %a, float %b) nounwind memory(none) {
entry:
  %s = fadd float %a, %b
  %r = call float @lml_next_float_up(float %s)
  ret float %r
}

define dso_local float @pbrt_add_round_down(float %a, float %b) nounwind memory(none) {
entry:
  %s = fadd float %a, %b
  %r = call float @lml_next_float_down(float %s)
  ret float %r
}

define dso_local float @pbrt_sub_round_up(float %a, float %b) nounwind memory(none) {
entry:
  %s = fsub float %a, %b
  %r = call float @lml_next_float_up(float %s)
  ret float %r
}

define dso_local float @pbrt_sub_round_down(float %a, float %b) nounwind memory(none) {
entry:
  %s = fsub float %a, %b
  %r = call float @lml_next_float_down(float %s)
  ret float %r
}

define dso_local float @pbrt_mul_round_up(float %a, float %b) nounwind memory(none) {
entry:
  %s = fmul float %a, %b
  %r = call float @lml_next_float_up(float %s)
  ret float %r
}

define dso_local float @pbrt_mul_round_down(float %a, float %b) nounwind memory(none) {
entry:
  %s = fmul float %a, %b
  %r = call float @lml_next_float_down(float %s)
  ret float %r
}

define dso_local float @pbrt_div_round_up(float %a, float %b) nounwind memory(none) {
entry:
  %s = fdiv float %a, %b
  %r = call float @lml_next_float_up(float %s)
  ret float %r
}

define dso_local float @pbrt_div_round_down(float %a, float %b) nounwind memory(none) {
entry:
  %s = fdiv float %a, %b
  %r = call float @lml_next_float_down(float %s)
  ret float %r
}

; ============================================================================
; Forwarding Shims to lml/math & lml/core
; ============================================================================

define dso_local float @pbrt_diff_of_products(float %a, float %b, float %c, float %d) nounwind memory(none) alwaysinline {
  %r = call float @lml_diff_of_products(float %a, float %b, float %c, float %d)
  ret float %r
}

define dso_local float @pbrt_sum_of_products(float %a, float %b, float %c, float %d) nounwind memory(none) alwaysinline {
  %r = call float @lml_sum_of_products(float %a, float %b, float %c, float %d)
  ret float %r
}

define dso_local float @pbrt_clampf(float %v, float %lo, float %hi) nounwind memory(none) alwaysinline {
  %r = call float @lml_fclamp(float %v, float %lo, float %hi)
  ret float %r
}

define dso_local float @pbrt_safe_asinf(float %x) nounwind memory(none) alwaysinline {
  %r = call float @lml_safe_asinf(float %x)
  ret float %r
}

define dso_local float @pbrt_safe_acosf(float %x) nounwind memory(none) alwaysinline {
  %r = call float @lml_safe_acosf(float %x)
  ret float %r
}

define dso_local i32 @pbrt_quadratic(float %af, float %bf, float %cf, ptr captures(none) %out_t0, ptr captures(none) %out_t1) nounwind alwaysinline {
  %r = call i32 @lml_quadratic(float %af, float %bf, float %cf, ptr %out_t0, ptr %out_t1)
  ret i32 %r
}

; Note: pbrt_find_interval_f32 takes (arr, sz, val) while lml_find_interval_f32 takes (n, arr, val).
define dso_local i32 @pbrt_find_interval_f32(ptr readonly captures(none) %arr, i32 %sz, float %val) nounwind memory(read) alwaysinline {
  %r = call i32 @lml_find_interval_f32(i32 %sz, ptr %arr, float %val)
  ret i32 %r
}

; ============================================================================
; Interval Arithmetic
; ============================================================================

define dso_local %struct.Interval @pbrt_interval_from_err(float %v, float %err) nounwind memory(none) {
entry:
  %z = fcmp oeq float %err, 0.0
  br i1 %z, label %exact, label %spread
exact:
  %e0 = insertvalue %struct.Interval poison, float %v, 0
  %e1 = insertvalue %struct.Interval %e0, float %v, 1
  ret %struct.Interval %e1
spread:
  %lo = call float @pbrt_sub_round_down(float %v, float %err)
  %hi = call float @pbrt_add_round_up(float %v, float %err)
  %s0 = insertvalue %struct.Interval poison, float %lo, 0
  %s1 = insertvalue %struct.Interval %s0, float %hi, 1
  ret %struct.Interval %s1
}

define dso_local %struct.Interval @pbrt_interval_add(%struct.Interval %a, %struct.Interval %b) nounwind memory(none) {
entry:
  %al = extractvalue %struct.Interval %a, 0
  %ah = extractvalue %struct.Interval %a, 1
  %bl = extractvalue %struct.Interval %b, 0
  %bh = extractvalue %struct.Interval %b, 1
  %lo = call float @pbrt_add_round_down(float %al, float %bl)
  %hi = call float @pbrt_add_round_up(float %ah, float %bh)
  %r0 = insertvalue %struct.Interval poison, float %lo, 0
  %r1 = insertvalue %struct.Interval %r0, float %hi, 1
  ret %struct.Interval %r1
}

define dso_local %struct.Interval @pbrt_interval_sub(%struct.Interval %a, %struct.Interval %b) nounwind memory(none) {
entry:
  %al = extractvalue %struct.Interval %a, 0
  %ah = extractvalue %struct.Interval %a, 1
  %bl = extractvalue %struct.Interval %b, 0
  %bh = extractvalue %struct.Interval %b, 1
  %lo = call float @pbrt_sub_round_down(float %al, float %bh)
  %hi = call float @pbrt_sub_round_up(float %ah, float %bl)
  %r0 = insertvalue %struct.Interval poison, float %lo, 0
  %r1 = insertvalue %struct.Interval %r0, float %hi, 1
  ret %struct.Interval %r1
}

define dso_local %struct.Interval @pbrt_interval_mul(%struct.Interval %a, %struct.Interval %b) nounwind memory(none) {
entry:
  %al = extractvalue %struct.Interval %a, 0
  %ah = extractvalue %struct.Interval %a, 1
  %bl = extractvalue %struct.Interval %b, 0
  %bh = extractvalue %struct.Interval %b, 1
  %l0 = call float @pbrt_mul_round_down(float %al, float %bl)
  %l1 = call float @pbrt_mul_round_down(float %ah, float %bl)
  %l2 = call float @pbrt_mul_round_down(float %al, float %bh)
  %l3 = call float @pbrt_mul_round_down(float %ah, float %bh)
  %h0 = call float @pbrt_mul_round_up(float %al, float %bl)
  %h1 = call float @pbrt_mul_round_up(float %ah, float %bl)
  %h2 = call float @pbrt_mul_round_up(float %al, float %bh)
  %h3 = call float @pbrt_mul_round_up(float %ah, float %bh)
  %mn01 = fcmp olt float %l0, %l1
  %mna = select i1 %mn01, float %l0, float %l1
  %mn23 = fcmp olt float %l2, %l3
  %mnb = select i1 %mn23, float %l2, float %l3
  %mnab = fcmp olt float %mna, %mnb
  %lo = select i1 %mnab, float %mna, float %mnb
  %mx01 = fcmp ogt float %h0, %h1
  %mxa = select i1 %mx01, float %h0, float %h1
  %mx23 = fcmp ogt float %h2, %h3
  %mxb = select i1 %mx23, float %h2, float %h3
  %mxab = fcmp ogt float %mxa, %mxb
  %hi = select i1 %mxab, float %mxa, float %mxb
  %r0 = insertvalue %struct.Interval poison, float %lo, 0
  %r1 = insertvalue %struct.Interval %r0, float %hi, 1
  ret %struct.Interval %r1
}
