; SPDX-License-Identifier: Apache-2.0
; CPU vector and inverse-error entry points. This module has the same
; fixed-width API in both renderer builds.

declare double @llvm.sqrt.f64(double)
declare double @llvm.fabs.f64(double)
declare double @llvm.copysign.f64(double, double)
declare double @llvm.fma.f64(double, double, double)
declare double @pbrt_cpu_erf(double) nounwind memory(none)
declare double @pbrt_cpu_erfc(double) nounwind memory(none)

declare float @pbrt_cpu_sinf(float) nounwind memory(none)
declare float @pbrt_cpu_cosf(float) nounwind memory(none)
declare float @pbrt_cpu_asinf(float) nounwind memory(none)
declare float @pbrt_cpu_acosf(float) nounwind memory(none)
declare float @pbrt_cpu_expf(float) nounwind memory(none)
declare float @pbrt_cpu_logf(float) nounwind memory(none)

define dso_local float @pbrt_cpu_safe_asinf(float %x) nounwind memory(none) alwaysinline {
entry:
  %under = fcmp olt float %x, -1.0
  %over = fcmp ogt float %x, 1.0
  %lo = select i1 %under, float -1.0, float %x
  %value = select i1 %over, float 1.0, float %lo
  %result = call float @pbrt_cpu_asinf(float %value)
  ret float %result
}

define dso_local float @pbrt_cpu_safe_acosf(float %x) nounwind memory(none) alwaysinline {
entry:
  %under = fcmp olt float %x, -1.0
  %over = fcmp ogt float %x, 1.0
  %lo = select i1 %under, float -1.0, float %x
  %value = select i1 %over, float 1.0, float %lo
  %result = call float @pbrt_cpu_acosf(float %value)
  ret float %result
}

define dso_local { float, float } @pbrt_cpu_sincos_pairf(float %x) nounwind memory(none) alwaysinline {
entry:
  %s = call float @pbrt_cpu_sinf(float %x)
  %c = call float @pbrt_cpu_cosf(float %x)
  %first = insertvalue { float, float } poison, float %s, 0
  %pair = insertvalue { float, float } %first, float %c, 1
  ret { float, float } %pair
}

define dso_local void @pbrt_cpu_sincosf(float %x, ptr captures(none) %sp, ptr captures(none) %cp) nounwind memory(argmem: write) alwaysinline {
entry:
  %s = call float @pbrt_cpu_sinf(float %x)
  %c = call float @pbrt_cpu_cosf(float %x)
  store float %s, ptr %sp, align 4
  store float %c, ptr %cp, align 4
  ret void
}

define dso_local <4 x float> @pbrt_cpu_log4f(<4 x float> %x) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractelement <4 x float> %x, i32 0
  %y0 = call float @pbrt_cpu_logf(float %x0)
  %v0 = insertelement <4 x float> poison, float %y0, i32 0
  %x1 = extractelement <4 x float> %x, i32 1
  %y1 = call float @pbrt_cpu_logf(float %x1)
  %v1 = insertelement <4 x float> %v0, float %y1, i32 1
  %x2 = extractelement <4 x float> %x, i32 2
  %y2 = call float @pbrt_cpu_logf(float %x2)
  %v2 = insertelement <4 x float> %v1, float %y2, i32 2
  %x3 = extractelement <4 x float> %x, i32 3
  %y3 = call float @pbrt_cpu_logf(float %x3)
  %v3 = insertelement <4 x float> %v2, float %y3, i32 3
  ret <4 x float> %v3
}

define dso_local <4 x float> @pbrt_cpu_exp4f(<4 x float> %x) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractelement <4 x float> %x, i32 0
  %y0 = call float @pbrt_cpu_expf(float %x0)
  %v0 = insertelement <4 x float> poison, float %y0, i32 0
  %x1 = extractelement <4 x float> %x, i32 1
  %y1 = call float @pbrt_cpu_expf(float %x1)
  %v1 = insertelement <4 x float> %v0, float %y1, i32 1
  %x2 = extractelement <4 x float> %x, i32 2
  %y2 = call float @pbrt_cpu_expf(float %x2)
  %v2 = insertelement <4 x float> %v1, float %y2, i32 2
  %x3 = extractelement <4 x float> %x, i32 3
  %y3 = call float @pbrt_cpu_expf(float %x3)
  %v3 = insertelement <4 x float> %v2, float %y3, i32 3
  ret <4 x float> %v3
}

declare double @pbrt_cpu_sin(double) nounwind memory(none)
declare double @pbrt_cpu_cos(double) nounwind memory(none)
declare double @pbrt_cpu_asin(double) nounwind memory(none)
declare double @pbrt_cpu_acos(double) nounwind memory(none)
declare double @pbrt_cpu_exp(double) nounwind memory(none)
declare double @pbrt_cpu_log(double) nounwind memory(none)

define dso_local double @pbrt_cpu_safe_asin(double %x) nounwind memory(none) alwaysinline {
entry:
  %under = fcmp olt double %x, -1.0
  %over = fcmp ogt double %x, 1.0
  %lo = select i1 %under, double -1.0, double %x
  %value = select i1 %over, double 1.0, double %lo
  %result = call double @pbrt_cpu_asin(double %value)
  ret double %result
}

define dso_local double @pbrt_cpu_safe_acos(double %x) nounwind memory(none) alwaysinline {
entry:
  %under = fcmp olt double %x, -1.0
  %over = fcmp ogt double %x, 1.0
  %lo = select i1 %under, double -1.0, double %x
  %value = select i1 %over, double 1.0, double %lo
  %result = call double @pbrt_cpu_acos(double %value)
  ret double %result
}

define dso_local { double, double } @pbrt_cpu_sincos_pair(double %x) nounwind memory(none) alwaysinline {
entry:
  %s = call double @pbrt_cpu_sin(double %x)
  %c = call double @pbrt_cpu_cos(double %x)
  %first = insertvalue { double, double } poison, double %s, 0
  %pair = insertvalue { double, double } %first, double %c, 1
  ret { double, double } %pair
}

define dso_local void @pbrt_cpu_sincos(double %x, ptr captures(none) %sp, ptr captures(none) %cp) nounwind memory(argmem: write) alwaysinline {
entry:
  %s = call double @pbrt_cpu_sin(double %x)
  %c = call double @pbrt_cpu_cos(double %x)
  store double %s, ptr %sp, align 8
  store double %c, ptr %cp, align 8
  ret void
}

define dso_local <4 x double> @pbrt_cpu_log4(<4 x double> %x) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractelement <4 x double> %x, i32 0
  %y0 = call double @pbrt_cpu_log(double %x0)
  %v0 = insertelement <4 x double> poison, double %y0, i32 0
  %x1 = extractelement <4 x double> %x, i32 1
  %y1 = call double @pbrt_cpu_log(double %x1)
  %v1 = insertelement <4 x double> %v0, double %y1, i32 1
  %x2 = extractelement <4 x double> %x, i32 2
  %y2 = call double @pbrt_cpu_log(double %x2)
  %v2 = insertelement <4 x double> %v1, double %y2, i32 2
  %x3 = extractelement <4 x double> %x, i32 3
  %y3 = call double @pbrt_cpu_log(double %x3)
  %v3 = insertelement <4 x double> %v2, double %y3, i32 3
  ret <4 x double> %v3
}

define dso_local <4 x double> @pbrt_cpu_exp4(<4 x double> %x) nounwind memory(none) alwaysinline {
entry:
  %x0 = extractelement <4 x double> %x, i32 0
  %y0 = call double @pbrt_cpu_exp(double %x0)
  %v0 = insertelement <4 x double> poison, double %y0, i32 0
  %x1 = extractelement <4 x double> %x, i32 1
  %y1 = call double @pbrt_cpu_exp(double %x1)
  %v1 = insertelement <4 x double> %v0, double %y1, i32 1
  %x2 = extractelement <4 x double> %x, i32 2
  %y2 = call double @pbrt_cpu_exp(double %x2)
  %v2 = insertelement <4 x double> %v1, double %y2, i32 2
  %x3 = extractelement <4 x double> %x, i32 3
  %y3 = call double @pbrt_cpu_exp(double %x3)
  %v3 = insertelement <4 x double> %v2, double %y3, i32 3
  ret <4 x double> %v3
}

; Binary64 PBRT ErfInv uses one of three initial estimates followed by
; two refinements. Above 1.25 erfc preserves the small tail directly.
define dso_local double @pbrt_cpu_erfinv(double %x) nounwind memory(none) {
entry:
  %special = fcmp ueq double %x, 0.0
  br i1 %special, label %unchanged, label %estimate
unchanged:
  ret double %x
estimate:
  %abs = call double @llvm.fabs.f64(double %x)
  %outside = fcmp oge double %abs, 1.0
  %a = select i1 %outside, double f0x3FEFFFFFFFFFFFFF, double %abs
  %om = fsub double 1.0, %a
  %plus = fadd double 1.0, %a
  %arg = fmul double %om, %plus
  %log = call double @pbrt_cpu_log(double %arg)
  %w = fneg double %log
  %inner = fcmp olt double %w, 5.0
  br i1 %inner, label %middle, label %outer
outer:
  %below = fcmp olt double %w, 16.0
  br i1 %below, label %tail, label %extreme
middle:
  %mw = fsub double %w, 2.5
  %m0 = call double @llvm.fma.f64(double f0x3E5E2CB0FF8247EA, double %mw, double f0x3E970966BFF10CBD)
  %m1 = call double @llvm.fma.f64(double %m0, double %mw, double f0xBECD8E6ADF666A10)
  %m2 = call double @llvm.fma.f64(double %m1, double %mw, double f0xBED26B5820448E6F)
  %m3 = call double @llvm.fma.f64(double %m2, double %mw, double f0x3F2CA65B60594A34)
  %m4 = call double @llvm.fma.f64(double %m3, double %mw, double f0xBF548A8100213441)
  %m5 = call double @llvm.fma.f64(double %m4, double %mw, double f0xBF711C9DE0453890)
  %m6 = call double @llvm.fma.f64(double %m5, double %mw, double f0x3FCF91EC6029D022)
  %m7 = call double @llvm.fma.f64(double %m6, double %mw, double f0x3FF805C5DF9DB4DC)
  %my = fmul double %m7, %a
  br label %refine
tail:
  %root = call double @llvm.sqrt.f64(double %w)
  %tw = fsub double %root, 3.0
  %t0 = call double @llvm.fma.f64(double f0xBF2A3E135F3C6EBE, double %tw, double f0x3F1A76AD6167E931)
  %t1 = call double @llvm.fma.f64(double %t0, double %tw, double f0x3F561B8E40100B9F)
  %t2 = call double @llvm.fma.f64(double %t1, double %tw, double f0xBF6E17BCE072A85D)
  %t3 = call double @llvm.fma.f64(double %t2, double %tw, double f0x3F77824F5FED8615)
  %t4 = call double @llvm.fma.f64(double %t3, double %tw, double f0xBF7F38BADFF9F607)
  %t5 = call double @llvm.fma.f64(double %t4, double %tw, double f0x3F8354AFBFD6B130)
  %t6 = call double @llvm.fma.f64(double %t5, double %tw, double f0x3FF006DB610F3984)
  %t7 = call double @llvm.fma.f64(double %t6, double %tw, double f0x4006A9EFC041CF02)
  %ty = fmul double %t7, %a
  br label %refine
extreme:
  %l = call double @pbrt_cpu_log(double %om)
  %t = fneg double %l
  %pt = fmul double f0x400921FB54442D18, %t
  %lp = call double @pbrt_cpu_log(double %pt)
  %radicand = call double @llvm.fma.f64(double -0.5, double %lp, double %t)
  %ey = call double @llvm.sqrt.f64(double %radicand)
  br label %refine
refine:
  %y = phi double [ %my, %middle ], [ %ty, %tail ], [ %ey, %extreme ], [ %next, %correct ]
  %second = phi i1 [ false, %middle ], [ false, %tail ], [ false, %extreme ], [ true, %correct ]
  %use_tail = fcmp oge double %y, 1.25
  br i1 %use_tail, label %complement, label %direct
complement:
  %erfc = call double @pbrt_cpu_erfc(double %y)
  %tail_error = fsub double %erfc, %om
  br label %correct
direct:
  %erf = call double @pbrt_cpu_erf(double %y)
  %error = fsub double %a, %erf
  br label %correct
correct:
  %residual = phi double [ %tail_error, %complement ], [ %error, %direct ]
  %yy = fmul double %y, %y
  %e = call double @pbrt_cpu_exp(double %yy)
  %scale = fmul double f0x3FEC5BF891B4EF6B, %e
  %d = fmul double %residual, %scale
  %ny = fneg double %y
  %denominator = call double @llvm.fma.f64(double %ny, double %d, double 1.0)
  %step = fdiv double %d, %denominator
  %next = fadd double %y, %step
  br i1 %second, label %done, label %refine
done:
  %result = call double @llvm.copysign.f64(double %next, double %x)
  ret double %result
}

define dso_local float @pbrt_cpu_erfinvf(float %x) nounwind memory(none) {
entry:
  %d = fpext float %x to double
  %y = call double @pbrt_cpu_erfinv(double %d)
  %r = fptrunc double %y to float
  ret float %r
}
