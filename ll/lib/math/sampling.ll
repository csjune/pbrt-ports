; lib/math/sampling.ll -- Monte Carlo sampling, MIS heuristics,
; PiecewiseConstant1D/2D, RadicalInverse, Sobol, PMJ02BN, BlueNoise, Morton2.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.PiecewiseConstant1D = type { ptr, ptr, float, float, float, i32 }
; Exact pbrt-v4 DigitPermutation per-base descriptor (bi in 0..127)
; 0:base, 1:magic_m, 2:magic_sh, 3:n_digits, 4:perm_off, 5:tail_off, 6:inv_base_nd (float)
%struct.HaltonBaseInfo = type { i64, i64, i32, i32, i32, i32, float }
; 2-digit combined base-p^2 descriptor for small odd primes p=3..31 (bi=1..10)
; 0:base2, 1:magic_m2, 2:magic_sh2, 3:n_pairs, 4:perm2_off
%struct.HaltonBase2Info = type { i64, i64, i32, i32, i32 }
; Exact integer tail entry for early exit when a == 0 at digit d: rev_final = rev * pow_rem + tail_int
%struct.HaltonTailEntry = type { i64, i64 }

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare ptr @memcpy(ptr, ptr, i64)
declare float @llvm.sqrt.f32(float)
declare float @llvm.fabs.f32(float)
declare i32 @llvm.bitreverse.i32(i32)
declare i64 @llvm.bitreverse.i64(i64)
declare <8 x i32> @llvm.bitreverse.v8i32(<8 x i32>)
declare i32 @llvm.ctlz.i32(i32, i1)
declare i64 @llvm.cttz.i64(i64, i1)
declare { float, float } @pbrt_fast_sincosf(float) memory(none)
declare i64 @lml_mix_bits(i64) memory(none)
declare i64 @lml_hash_u64(i64, i64) memory(none)
declare void @lml_thread_yield()
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @lml_safe_sqrtf(float) memory(none)
declare i32 @pbrt_find_interval_f32(ptr readonly captures(none), i32, float) memory(read)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)

@g_halton_lut_ready = internal global i32 0, align 4
@g_halton_b2_mask = internal global i64 0, align 8
@g_halton_info = internal global [128 x %struct.HaltonBaseInfo] zeroinitializer, align 64
@g_halton_perms = internal global [177523 x i16] zeroinitializer, align 64
@g_halton_tails = internal global [778 x %struct.HaltonTailEntry] zeroinitializer, align 64
; 2-digit combined base-p^2 tables for small odd primes p=3..31 (bi=1..10, 10859 entries = 21.2 KiB L1-resident)
@g_halton_info2 = internal global [11 x %struct.HaltonBase2Info] zeroinitializer, align 64
@g_halton_perms2 = internal global [10859 x i16] zeroinitializer, align 64

; Lazily-initialized transposed & bit-reversed 8-wide SIMD Sobol table (128 blocks x 52 bits x <8 x i32> = 208 KiB, 32B aligned)
@g_sobol_rev_state = internal global i32 0, align 4
@g_sobol_matrices32_rev = internal global [128 x [52 x <8 x i32>]] zeroinitializer, align 32
@g_sobol_dim_seed0 = internal global [128 x <8 x i32>] zeroinitializer, align 32

@g_primes = external constant [1000 x i32]
@g_sobol_matrices32 = external constant [212992 x i8]
@g_vdc_sobol_matrices = external constant [10400 x i8]
@g_vdc_sobol_matrices_inv = external constant [10816 x i8]
@g_pmj02_samples = external constant [2621440 x i8]
@g_bluenoise_textures = external constant [1572864 x i8]

; ============================================================================
; MIS Heuristics
; ============================================================================

define dso_local float @pbrt_balance_heuristic(i32 %nf, float %fpdf, i32 %ng, float %gpdf) nounwind memory(none) {
entry:
  %nff = sitofp i32 %nf to float
  %ngf = sitofp i32 %ng to float
  %a = fmul float %nff, %fpdf
  %b = fmul float %ngf, %gpdf
  %den = fadd float %a, %b
  %a_bad = fcmp ule float %a, 0.0
  %d_bad = fcmp ule float %den, 0.0
  %bad = or i1 %a_bad, %d_bad
  %a_inf = fcmp oeq float %a, 0x7FF0000000000000
  %b_inf = fcmp oeq float %b, 0x7FF0000000000000
  %q = fdiv float %a, %den
  %inf_val = select i1 %b_inf, float 0.5, float 1.0
  %r0 = select i1 %a_inf, float %inf_val, float %q
  %res = select i1 %bad, float 0.0, float %r0
  ret float %res
}

define dso_local float @pbrt_power_heuristic(i32 %nf, float %fpdf, i32 %ng, float %gpdf) nounwind memory(none) {
entry:
  %nfd = sitofp i32 %nf to double
  %ngd = sitofp i32 %ng to double
  %fpd = fpext float %fpdf to double
  %gpd = fpext float %gpdf to double
  %f = fmul double %nfd, %fpd
  %g = fmul double %ngd, %gpd
  %f2 = fmul double %f, %f
  %g2 = fmul double %g, %g
  %den = fadd double %f2, %g2
  %f_bad = fcmp ule double %f, 0.0
  %d_bad = fcmp ule double %den, 0.0
  %bad = or i1 %f_bad, %d_bad
  %f_inf = fcmp oeq double %f2, 0x7FF0000000000000
  %g_inf = fcmp oeq double %g2, 0x7FF0000000000000
  %q = fdiv double %f2, %den
  %inf_val = select i1 %g_inf, double 0.5, double 1.0
  %r0 = select i1 %f_inf, double %inf_val, double %q
  %r1 = select i1 %bad, double 0.0, double %r0
  %res = fptrunc double %r1 to float
  ret float %res
}

; ============================================================================
; Geometric Distributions (Disk, Hemisphere, Sphere, Cone, Triangle, Exponential)
; ============================================================================

define dso_local %struct.Vec2f @pbrt_sample_uniform_disk_polar(%struct.Vec2f %u) nounwind memory(none) {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %r = call float @llvm.sqrt.f32(float %u0)
  %theta = fmul contract nsz float 0x401921FB60000000, %u1
  %sc = call { float, float } @pbrt_fast_sincosf(float %theta)
  %st = extractvalue { float, float } %sc, 0
  %ct = extractvalue { float, float } %sc, 1
  %x = fmul contract nsz float %r, %ct
  %y = fmul contract nsz float %r, %st
  %p0 = insertvalue %struct.Vec2f poison, float %x, 0
  %p1 = insertvalue %struct.Vec2f %p0, float %y, 1
  ret %struct.Vec2f %p1
}

define dso_local %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u) nounwind memory(none) {
entry:
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %uox0 = fmul contract nsz float 2.0, %ux
  %uox = fsub contract nsz float %uox0, 1.0
  %uoy0 = fmul contract nsz float 2.0, %uy
  %uoy = fsub contract nsz float %uoy0, 1.0
  %zx = fcmp oeq float %uox, 0.0
  %zy = fcmp oeq float %uoy, 0.0
  %bothz = and i1 %zx, %zy
  br i1 %bothz, label %ret_z, label %compute
ret_z:
  ret %struct.Vec2f zeroinitializer
compute:
  %ax = call float @llvm.fabs.f32(float %uox)
  %ay = call float @llvm.fabs.f32(float %uoy)
  %gt = fcmp ogt float %ax, %ay
  br i1 %gt, label %case_x, label %case_y
case_x:
  %q1 = fdiv contract nsz float %uoy, %uox
  %th1 = fmul contract nsz float 0x3FE921FB60000000, %q1 ; pi/4 * (uoy/uox)
  br label %finish
case_y:
  %q2 = fdiv contract nsz float %uox, %uoy
  %p2 = fmul contract nsz float 0x3FE921FB60000000, %q2
  %th2 = fsub contract nsz float 0x3FF921FB60000000, %p2 ; pi/2 - pi/4 * (uox/uoy)
  br label %finish
finish:
  %r = phi float [ %uox, %case_x ], [ %uoy, %case_y ]
  %th = phi float [ %th1, %case_x ], [ %th2, %case_y ]
  %sc = call { float, float } @pbrt_fast_sincosf(float %th)
  %s = extractvalue { float, float } %sc, 0
  %c = extractvalue { float, float } %sc, 1
  %rx = fmul contract nsz float %r, %c
  %ry = fmul contract nsz float %r, %s
  %v0 = insertvalue %struct.Vec2f poison, float %rx, 0
  %v1 = insertvalue %struct.Vec2f %v0, float %ry, 1
  ret %struct.Vec2f %v1
}

define dso_local %struct.Vec3f @pbrt_sample_cosine_hemisphere(%struct.Vec2f %u) nounwind memory(none) {
entry:
  %d = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u)
  %dx = extractvalue %struct.Vec2f %d, 0
  %dy = extractvalue %struct.Vec2f %d, 1
  %x2 = fmul contract nsz float %dx, %dx
  %y2 = fmul contract nsz float %dy, %dy
  %s2 = fadd contract nsz float %x2, %y2
  %rem = fsub contract nsz float 1.0, %s2
  %z = call float @lml_safe_sqrtf(float %rem)
  %r = call %struct.Vec3f @pbrt_vec3_make(float %dx, float %dy, float %z)
  ret %struct.Vec3f %r
}

define dso_local float @pbrt_cosine_hemisphere_pdf(float %cos_theta) nounwind memory(none) {
entry:
  %r = fmul contract nsz float %cos_theta, 0x3FD45F3060000000 ; cos_theta * InvPi
  ret float %r
}

define dso_local %struct.Vec3f @pbrt_sample_uniform_hemisphere(%struct.Vec2f %u) nounwind memory(none) {
entry:
  %z = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %z2 = fmul contract nsz float %z, %z
  %rem = fsub contract nsz float 1.0, %z2
  %r = call float @lml_safe_sqrtf(float %rem)
  %phi = fmul contract nsz float 0x401921FB60000000, %u1 ; 2*pi * u1
  %sc = call { float, float } @pbrt_fast_sincosf(float %phi)
  %s = extractvalue { float, float } %sc, 0
  %c = extractvalue { float, float } %sc, 1
  %x = fmul contract nsz float %r, %c
  %y = fmul contract nsz float %r, %s
  %res = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %res
}

define dso_local %struct.Vec3f @pbrt_sample_uniform_sphere(%struct.Vec2f %u) nounwind memory(none) {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %u02 = fmul contract nsz float 2.0, %u0
  %z = fsub contract nsz float 1.0, %u02
  %z2 = fmul contract nsz float %z, %z
  %rem = fsub contract nsz float 1.0, %z2
  %r = call float @lml_safe_sqrtf(float %rem)
  %phi = fmul contract nsz float 0x401921FB60000000, %u1
  %sc = call { float, float } @pbrt_fast_sincosf(float %phi)
  %s = extractvalue { float, float } %sc, 0
  %c = extractvalue { float, float } %sc, 1
  %x = fmul contract nsz float %r, %c
  %y = fmul contract nsz float %r, %s
  %res = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %res
}

define dso_local %struct.Vec3f @pbrt_sample_uniform_cone(%struct.Vec2f %u, float %cos_theta_max) nounwind memory(none) {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %omu = fsub contract nsz float 1.0, %u0
  %p1 = fmul contract nsz float %u0, %cos_theta_max
  %cos_th = fadd contract nsz float %omu, %p1
  %c2 = fmul contract nsz float %cos_th, %cos_th
  %s2 = fsub contract nsz float 1.0, %c2
  %sin_th = call float @lml_safe_sqrtf(float %s2)
  %phi = fmul contract nsz float 0x401921FB60000000, %u1
  %sc = call { float, float } @pbrt_fast_sincosf(float %phi)
  %sp = extractvalue { float, float } %sc, 0
  %cp = extractvalue { float, float } %sc, 1
  %x = fmul contract nsz float %cp, %sin_th
  %y = fmul contract nsz float %sp, %sin_th
  %res = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %cos_th)
  ret %struct.Vec3f %res
}

define dso_local float @pbrt_uniform_cone_pdf(float %cos_theta_max) nounwind memory(none) {
entry:
  %omc = fsub float 1.0, %cos_theta_max
  %bad = fcmp ule float %omc, 0.0
  br i1 %bad, label %ret0, label %ok
ret0:
  ret float 0.0
ok:
  %den = fmul float 0x401921FB60000000, %omc ; 2*pi*(1 - cos_theta_max)
  %res = fdiv float 1.0, %den
  ret float %res
}

; Exact pbrt-v4 low-distortion SampleUniformTriangle
define dso_local %struct.Vec3f @pbrt_sample_uniform_triangle(%struct.Vec2f %u) nounwind memory(none) {
entry:
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %lt = fcmp olt float %u0, %u1
  br i1 %lt, label %br_a, label %br_b
br_a:
  %b0a = fmul float %u0, 0.5
  %b1a = fsub float %u1, %b0a
  br label %done
br_b:
  %b1b = fmul float %u1, 0.5
  %b0b = fsub float %u0, %b1b
  br label %done
done:
  %b0 = phi float [ %b0a, %br_a ], [ %b0b, %br_b ]
  %b1 = phi float [ %b1a, %br_a ], [ %b1b, %br_b ]
  %s = fadd float %b0, %b1
  %b2 = fsub float 1.0, %s
  %res = call %struct.Vec3f @pbrt_vec3_make(float %b0, float %b1, float %b2)
  ret %struct.Vec3f %res
}

declare float @lml_logf(float) nounwind memory(none)

; VolPath, NanoVDB and wavefront share the full FP32 uniform range.
define dso_local float @pbrt_sample_exponential_inv(float %u_in, float %inv_sigma) nounwind memory(none) alwaysinline {
entry:
  %u = call float @pbrt_clampf(float %u_in, float 0.0, float 0x3FEFFFFFE0000000)
  %omu = fsub float 1.0, %u
  %lg = call float @lml_logf(float %omu)
  %nlg = fneg float %lg
  %t = fmul float %nlg, %inv_sigma
  ret float %t
}

define dso_local float @pbrt_sample_exponential(float %u, float %a) nounwind memory(none) {
entry:
  %omu = fsub contract nsz float 1.0, %u
  %l = call float @lml_logf(float %omu)
  %nl = fneg contract nsz float %l
  %res = fdiv contract nsz float %nl, %a
  ret float %res
}

; ============================================================================
; Linear & Bilinear 1D/2D Sampling and Inversion (Zero-Weight Guarded, #571)
; ============================================================================

define dso_local float @pbrt_linear_pdf(float %x, float %a, float %b) nounwind memory(none) {
entry:
  %x_lt0 = fcmp ult float %x, 0.0
  %x_gt1 = fcmp ugt float %x, 1.0
  %x_oob = or i1 %x_lt0, %x_gt1
  br i1 %x_oob, label %ret0, label %chk_ab
ret0:
  ret float 0.0
chk_ab:
  %ab = fadd float %a, %b
  %z = fcmp ule float %ab, 0.0
  br i1 %z, label %ret1, label %calc
ret1:
  ret float 1.0
calc:
  %omx = fsub float 1.0, %x
  %t0 = fmul float %omx, %a
  %t1 = fmul float %x, %b
  %lerp = fadd float %t0, %t1
  %num = fmul float 2.0, %lerp
  %res = fdiv float %num, %ab
  ret float %res
}

define dso_local float @pbrt_sample_linear(float %u, float %a, float %b) nounwind memory(none) {
entry:
  %ab = fadd float %a, %b
  %z = fcmp ule float %ab, 0.0
  br i1 %z, label %ret_unif, label %chk_ua
ret_unif:
  %u_lt = fcmp olt float %u, 0x3FEFFFFFE0000000
  %u_c = select i1 %u_lt, float %u, float 0x3FEFFFFFE0000000
  ret float %u_c
chk_ua:
  %u0 = fcmp oeq float %u, 0.0
  %a0 = fcmp oeq float %a, 0.0
  %ua0 = and i1 %u0, %a0
  br i1 %ua0, label %ret0, label %calc
ret0:
  ret float 0.0
calc:
  %a2 = fmul float %a, %a
  %b2 = fmul float %b, %b
  %omu = fsub float 1.0, %u
  %l0 = fmul float %omu, %a2
  %l1 = fmul float %u, %b2
  %lerp2 = fadd float %l0, %l1
  %sq = call float @lml_safe_sqrtf(float %lerp2)
  %den = fadd float %a, %sq
  %den_bad = fcmp ule float %den, 0.0
  br i1 %den_bad, label %ret_unif, label %div_ok
div_ok:
  %num = fmul float %u, %ab
  %x = fdiv float %num, %den
  %x_lt = fcmp olt float %x, 0x3FEFFFFFE0000000
  %res = select i1 %x_lt, float %x, float 0x3FEFFFFFE0000000
  ret float %res
}

define dso_local float @pbrt_invert_linear_sample(float %x, float %a, float %b) nounwind memory(none) {
entry:
  %ab = fadd float %a, %b
  %z = fcmp ule float %ab, 0.0
  br i1 %z, label %ret_x, label %calc
ret_x:
  ret float %x
calc:
  %tmx = fsub float 2.0, %x
  %t0 = fmul float %a, %tmx
  %t1 = fmul float %b, %x
  %s = fadd float %t0, %t1
  %num = fmul float %x, %s
  %res = fdiv float %num, %ab
  ret float %res
}

define dso_local float @pbrt_bilinear_pdf(%struct.Vec2f %p, ptr readonly captures(none) %w) nounwind memory(read) {
entry:
  %px = extractvalue %struct.Vec2f %p, 0
  %py = extractvalue %struct.Vec2f %p, 1
  %x_lo = fcmp ult float %px, 0.0
  %x_hi = fcmp ugt float %px, 1.0
  %y_lo = fcmp ult float %py, 0.0
  %y_hi = fcmp ugt float %py, 1.0
  %xb = or i1 %x_lo, %x_hi
  %yb = or i1 %y_lo, %y_hi
  %oob = or i1 %xb, %yb
  br i1 %oob, label %ret0, label %load_w
ret0:
  ret float 0.0
load_w:
  %p1 = getelementptr float, ptr %w, i64 1
  %p2 = getelementptr float, ptr %w, i64 2
  %p3 = getelementptr float, ptr %w, i64 3
  %w0 = load float, ptr %w, align 4
  %w1 = load float, ptr %p1, align 4
  %w2 = load float, ptr %p2, align 4
  %w3 = load float, ptr %p3, align 4
  %w01 = fadd float %w0, %w1
  %w23 = fadd float %w2, %w3
  %wsum = fadd float %w01, %w23
  %z = fcmp ule float %wsum, 0.0
  br i1 %z, label %ret1, label %calc
ret1:
  ret float 1.0
calc:
  %omx = fsub float 1.0, %px
  %omy = fsub float 1.0, %py
  %b00 = fmul float %omx, %omy
  %b10 = fmul float %px, %omy
  %b01 = fmul float %omx, %py
  %b11 = fmul float %px, %py
  %t0 = fmul float %b00, %w0
  %t1 = fmul float %b10, %w1
  %t2 = fmul float %b01, %w2
  %t3 = fmul float %b11, %w3
  %s01 = fadd float %t0, %t1
  %s23 = fadd float %t2, %t3
  %s = fadd float %s01, %s23
  %num = fmul float 4.0, %s
  %res = fdiv float %num, %wsum
  ret float %res
}

define dso_local %struct.Vec2f @pbrt_sample_bilinear(%struct.Vec2f %u, ptr readonly captures(none) %w) nounwind memory(read) {
entry:
  %ux = extractvalue %struct.Vec2f %u, 0
  %uy = extractvalue %struct.Vec2f %u, 1
  %p1 = getelementptr float, ptr %w, i64 1
  %p2 = getelementptr float, ptr %w, i64 2
  %p3 = getelementptr float, ptr %w, i64 3
  %w0 = load float, ptr %w, align 4
  %w1 = load float, ptr %p1, align 4
  %w2 = load float, ptr %p2, align 4
  %w3 = load float, ptr %p3, align 4
  %w01 = fadd float %w0, %w1
  %w23 = fadd float %w2, %w3
  %wsum = fadd float %w01, %w23
  %z = fcmp ule float %wsum, 0.0
  br i1 %z, label %ret_unif, label %calc
ret_unif:
  %xl = fcmp olt float %ux, 0x3FEFFFFFE0000000
  %yl = fcmp olt float %uy, 0x3FEFFFFFE0000000
  %xc = select i1 %xl, float %ux, float 0x3FEFFFFFE0000000
  %yc = select i1 %yl, float %uy, float 0x3FEFFFFFE0000000
  %ru0 = insertvalue %struct.Vec2f poison, float %xc, 0
  %ru1 = insertvalue %struct.Vec2f %ru0, float %yc, 1
  ret %struct.Vec2f %ru1
calc:
  %py = call float @pbrt_sample_linear(float %uy, float %w01, float %w23)
  %omy = fsub float 1.0, %py
  %la0 = fmul float %omy, %w0
  %la1 = fmul float %py, %w2
  %wa = fadd float %la0, %la1
  %lb0 = fmul float %omy, %w1
  %lb1 = fmul float %py, %w3
  %wb = fadd float %lb0, %lb1
  %px = call float @pbrt_sample_linear(float %ux, float %wa, float %wb)
  %r0 = insertvalue %struct.Vec2f poison, float %px, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %py, 1
  ret %struct.Vec2f %r1
}

define dso_local %struct.Vec2f @pbrt_invert_bilinear_sample(%struct.Vec2f %p, ptr readonly captures(none) %w) nounwind memory(read) {
entry:
  %px = extractvalue %struct.Vec2f %p, 0
  %py = extractvalue %struct.Vec2f %p, 1
  %p1 = getelementptr float, ptr %w, i64 1
  %p2 = getelementptr float, ptr %w, i64 2
  %p3 = getelementptr float, ptr %w, i64 3
  %w0 = load float, ptr %w, align 4
  %w1 = load float, ptr %p1, align 4
  %w2 = load float, ptr %p2, align 4
  %w3 = load float, ptr %p3, align 4
  %w01 = fadd float %w0, %w1
  %w23 = fadd float %w2, %w3
  %wsum = fadd float %w01, %w23
  %z = fcmp ule float %wsum, 0.0
  br i1 %z, label %ret_p, label %calc
ret_p:
  ret %struct.Vec2f %p
calc:
  %omy = fsub float 1.0, %py
  %la0 = fmul float %omy, %w0
  %la1 = fmul float %py, %w2
  %wa = fadd float %la0, %la1
  %lb0 = fmul float %omy, %w1
  %lb1 = fmul float %py, %w3
  %wb = fadd float %lb0, %lb1
  %ux = call float @pbrt_invert_linear_sample(float %px, float %wa, float %wb)
  %uy = call float @pbrt_invert_linear_sample(float %py, float %w01, float %w23)
  %r0 = insertvalue %struct.Vec2f poison, float %ux, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %uy, 1
  ret %struct.Vec2f %r1
}

; ============================================================================
; PiecewiseConstant1D & PiecewiseConstant2D
; ============================================================================

define dso_local i32 @pbrt_pc1d_init(ptr noalias captures(none) %pc, ptr noalias readonly captures(none) %values, i32 %n, float %min_v, float %max_v) nounwind {
entry:
  %pc_null = icmp eq ptr %pc, null
  br i1 %pc_null, label %ret_zero, label %chk_args
ret_zero:
  ret i32 0
chk_args:
  %p0_z = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 0
  %p1_z = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 1
  %p5_z = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 5
  store ptr null, ptr %p0_z, align 8
  store ptr null, ptr %p1_z, align 8
  store i32 0, ptr %p5_z, align 4
  %n_le0 = icmp sle i32 %n, 0
  %n_hi = icmp sgt i32 %n, 268435455
  %v_null = icmp eq ptr %values, null
  %bad0 = or i1 %n_le0, %n_hi
  %bad = or i1 %bad0, %v_null
  br i1 %bad, label %ret_zero, label %do_alloc
do_alloc:
  %n64 = zext i32 %n to i64
  %fbytes = shl i64 %n64, 2
  %np1 = add i64 %n64, 1
  %cbytes = shl i64 %np1, 2
  %func = call ptr @lml_alloc_zero(i64 %fbytes)
  %cdf = call ptr @lml_alloc_zero(i64 %cbytes)
  %ok1 = icmp ne ptr %func, null
  %ok2 = icmp ne ptr %cdf, null
  %ok = and i1 %ok1, %ok2
  br i1 %ok, label %build, label %fail
fail:
  call void @lml_free(ptr %func)
  call void @lml_free(ptr %cdf)
  ret i32 0
build:
  %span = fsub float %max_v, %min_v
  %nf = sitofp i32 %n to float
  %dx = fdiv float %span, %nf
  store float 0.0, ptr %cdf, align 4
  br label %sum_loop
sum_loop:
  %i = phi i64 [ 0, %build ], [ %i1, %sum_loop ]
  %acc = phi float [ 0.0, %build ], [ %acc1, %sum_loop ]
  %sp = getelementptr float, ptr %values, i64 %i
  %v0 = load float, ptr %sp, align 4
  %av = call float @llvm.fabs.f32(float %v0)
  %fp = getelementptr float, ptr %func, i64 %i
  store float %av, ptr %fp, align 4
  %term = fmul float %av, %dx
  %acc1 = fadd float %acc, %term
  %i1 = add i64 %i, 1
  %cp = getelementptr float, ptr %cdf, i64 %i1
  store float %acc1, ptr %cp, align 4
  %more = icmp slt i64 %i1, %n64
  br i1 %more, label %sum_loop, label %norm_start
norm_start:
  %is_z = fcmp oeq float %acc1, 0.0
  br label %norm_loop
norm_loop:
  %j = phi i64 [ 1, %norm_start ], [ %j1, %norm_loop ]
  %cjp = getelementptr float, ptr %cdf, i64 %j
  %cj = load float, ptr %cjp, align 4
  %jf = sitofp i64 %j to float
  %uni = fdiv float %jf, %nf
  %nor = fdiv float %cj, %acc1
  %nv = select i1 %is_z, float %uni, float %nor
  store float %nv, ptr %cjp, align 4
  %j1 = add i64 %j, 1
  %nmore = icmp sle i64 %j1, %n64
  br i1 %nmore, label %norm_loop, label %finish
finish:
  %p0 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 0
  %p1 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 1
  %p2 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 2
  %p3 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 3
  %p4 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 4
  %p5 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 5
  store ptr %func, ptr %p0, align 8
  store ptr %cdf, ptr %p1, align 8
  store float %min_v, ptr %p2, align 4
  store float %max_v, ptr %p3, align 4
  store float %acc1, ptr %p4, align 4
  store i32 %n, ptr %p5, align 4
  ret i32 1
}

define dso_local void @pbrt_pc1d_free(ptr captures(none) %pc) nounwind {
entry:
  %p0 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 0
  %p1 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 1
  %f = load ptr, ptr %p0, align 8
  %c = load ptr, ptr %p1, align 8
  call void @lml_free(ptr %f)
  call void @lml_free(ptr %c)
  store ptr null, ptr %p0, align 8
  store ptr null, ptr %p1, align 8
  ret void
}

define dso_local float @pbrt_pc1d_sample(ptr noalias readonly captures(none) %pc, float %u, ptr noalias captures(none) %out_pdf, ptr noalias captures(none) %out_off) nounwind memory(read, argmem: readwrite) {
entry:
  %p0 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 0
  %p1 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 1
  %p2 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 2
  %p3 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 3
  %p4 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 4
  %p5 = getelementptr %struct.PiecewiseConstant1D, ptr %pc, i64 0, i32 5
  %func = load ptr, ptr %p0, align 8
  %cdf = load ptr, ptr %p1, align 8
  %min_v = load float, ptr %p2, align 4
  %max_v = load float, ptr %p3, align 4
  %fint = load float, ptr %p4, align 4
  %n = load i32, ptr %p5, align 4
  %bad_n = icmp sle i32 %n, 0
  %bad_f = icmp eq ptr %func, null
  %bad_c = icmp eq ptr %cdf, null
  %b0 = or i1 %bad_n, %bad_f
  %bad_pc = or i1 %b0, %bad_c
  br i1 %bad_pc, label %empty_ret, label %do_sample
empty_ret:
  %ho_e = icmp ne ptr %out_off, null
  br i1 %ho_e, label %st_off_e, label %chk_pdf_e
st_off_e:
  store i32 0, ptr %out_off, align 4
  br label %chk_pdf_e
chk_pdf_e:
  %hp_e = icmp ne ptr %out_pdf, null
  br i1 %hp_e, label %st_pdf_e, label %ret_min_e
st_pdf_e:
  store float 0.0, ptr %out_pdf, align 4
  br label %ret_min_e
ret_min_e:
  ret float %min_v
do_sample:
  %np1 = add i32 %n, 1
  %off = call i32 @pbrt_find_interval_f32(ptr %cdf, i32 %np1, float %u)
  %has_off = icmp ne ptr %out_off, null
  br i1 %has_off, label %st_off, label %calc
st_off:
  store i32 %off, ptr %out_off, align 4
  br label %calc
calc:
  %o64 = sext i32 %off to i64
  %cp0 = getelementptr float, ptr %cdf, i64 %o64
  %o1 = add i64 %o64, 1
  %cp1 = getelementptr float, ptr %cdf, i64 %o1
  %c0 = load float, ptr %cp0, align 4
  %c1 = load float, ptr %cp1, align 4
  %du0 = fsub float %u, %c0
  %dc = fsub float %c1, %c0
  %pos_dc = fcmp ogt float %dc, 0.0
  %du_q = fdiv float %du0, %dc
  %du = select i1 %pos_dc, float %du_q, float %du0
  %has_pdf = icmp ne ptr %out_pdf, null
  br i1 %has_pdf, label %st_pdf, label %ret_val
st_pdf:
  %fp = getelementptr float, ptr %func, i64 %o64
  %fv = load float, ptr %fp, align 4
  %pos_fi = fcmp ogt float %fint, 0.0
  %pdf_q = fdiv float %fv, %fint
  %pdf = select i1 %pos_fi, float %pdf_q, float 0.0
  store float %pdf, ptr %out_pdf, align 4
  br label %ret_val
ret_val:
  %of = sitofp i32 %off to float
  %nf = sitofp i32 %n to float
  %t0 = fadd float %of, %du
  %t = fdiv float %t0, %nf
  %omt = fsub float 1.0, %t
  %r0 = fmul float %omt, %min_v
  %r1 = fmul float %t, %max_v
  %res = fadd float %r0, %r1
  ret float %res
}

; ============================================================================
; Low-Discrepancy Generators (Halton RadicalInverse, Sobol, PMJ02BN, BlueNoise)
; ============================================================================

define dso_local float @pbrt_radical_inverse(i32 %base_idx, i64 %a_in) nounwind memory(read) {
entry:
  %bi = urem i32 %base_idx, 1000
  %is_b0 = icmp eq i32 %bi, 0
  br i1 %is_b0, label %fast_b2, label %chk_b3
fast_b2:
  ; O(1) bitreverse base-2 radical inverse (exact for all 64-bit a; top53 < 2^53 -> single vcvtsi2sd!)
  %rev64 = call i64 @llvm.bitreverse.i64(i64 %a_in)
  %top53 = lshr i64 %rev64, 11
  %d2 = sitofp i64 %top53 to double
  %vd2 = fmul double %d2, 0x3CA0000000000000 ; 2^-53
  %v2 = fptrunc double %vd2 to float
  %ov2 = fcmp ogt float %v2, 0x3FEFFFFFE0000000
  %res2 = select i1 %ov2, float 0x3FEFFFFFE0000000, float %v2
  ret float %res2
chk_b3:
  %is_b1 = icmp eq i32 %bi, 1
  br i1 %is_b1, label %loop_b3, label %gen_init
loop_b3:
  ; Constant base-3 loop (LLVM compiles udiv 3 -> 1 mulq, zero divq; i63 cap -> single vcvtsi2sd!)
  %a3 = phi i64 [ %a_in, %chk_b3 ], [ %next3, %step_b3 ]
  %rev3 = phi i64 [ 0, %chk_b3 ], [ %rev3_1, %step_b3 ]
  %inv3 = phi double [ 1.0, %chk_b3 ], [ %inv3_1, %step_b3 ]
  %a3_nz = icmp ne i64 %a3, 0
  %not_ov3 = icmp ule i64 %rev3, 3074457345618258601 ; (INT64_MAX - 3) / 3
  %more3 = and i1 %a3_nz, %not_ov3
  br i1 %more3, label %step_b3, label %done
step_b3:
  %next3 = udiv i64 %a3, 3
  %mul3 = mul i64 %next3, 3
  %dig3 = sub i64 %a3, %mul3
  %rev3_0 = mul i64 %rev3, 3
  %rev3_1 = add i64 %rev3_0, %dig3
  %inv3_1 = fmul double %inv3, 0x3FD5555555555555 ; 1.0 / 3.0
  br label %loop_b3
gen_init:
  %bi64 = zext i32 %bi to i64
  %pp = getelementptr [1000 x i32], ptr @g_primes, i64 0, i64 %bi64
  %base32 = load i32, ptr %pp, align 4
  %base = zext i32 %base32 to i64
  %lim_num = sub i64 9223372036854775807, %base
  %limit = udiv i64 %lim_num, %base
  %bd = sitofp i64 %base to double
  %inv_base = fdiv double 1.0, %bd
  br label %loop
loop:
  %a = phi i64 [ %a_in, %gen_init ], [ %next, %step ]
  %rev = phi i64 [ 0, %gen_init ], [ %rev1, %step ]
  %inv_n = phi double [ 1.0, %gen_init ], [ %inv_n1, %step ]
  %a_nz = icmp ne i64 %a, 0
  %not_ov = icmp ule i64 %rev, %limit
  %more = and i1 %a_nz, %not_ov
  br i1 %more, label %step, label %done
step:
  %next = udiv i64 %a, %base
  %mul_n = mul i64 %next, %base
  %dig = sub i64 %a, %mul_n
  %rev0 = mul i64 %rev, %base
  %rev1 = add i64 %rev0, %dig
  %inv_n1 = fmul double %inv_n, %inv_base
  br label %loop
done:
  %rev_f = phi i64 [ %rev3, %loop_b3 ], [ %rev, %loop ]
  %inv_f = phi double [ %inv3, %loop_b3 ], [ %inv_n, %loop ]
  %rd = sitofp i64 %rev_f to double
  %vd = fmul double %rd, %inv_f
  %v = fptrunc double %vd to float
  %over = fcmp ogt float %v, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %v
  ret float %res
}

define internal i32 @permute_element_s(i32 %i_in, i32 %l, i32 %p) nounwind memory(none) alwaysinline {
entry:
  %le1 = icmp ule i32 %l, 1
  br i1 %le1, label %ret0, label %prep
ret0:
  ret i32 0
prep:
  %i0 = urem i32 %i_in, %l
  %w0 = sub i32 %l, 1
  %w1s = lshr i32 %w0, 1
  %w1 = or i32 %w0, %w1s
  %w2s = lshr i32 %w1, 2
  %w2 = or i32 %w1, %w2s
  %w3s = lshr i32 %w2, 4
  %w3 = or i32 %w2, %w3s
  %w4s = lshr i32 %w3, 8
  %w4 = or i32 %w3, %w4s
  %w5s = lshr i32 %w4, 16
  %w = or i32 %w4, %w5s
  %p16 = lshr i32 %p, 16
  %p8 = lshr i32 %p, 8
  %p23 = lshr i32 %p, 23
  %p27 = lshr i32 %p, 27
  %m27 = or i32 %p27, 1
  br label %walk
walk:
  %x0 = phi i32 [ %i0, %prep ], [ %x17, %walk ]
  %x1 = xor i32 %x0, %p
  %x2 = mul i32 %x1, -512718531 ; 0xe170893d
  %x3 = xor i32 %x2, %p16
  %xw3 = and i32 %x3, %w
  %x3s = lshr i32 %xw3, 4
  %x4 = xor i32 %x3, %x3s
  %x5 = xor i32 %x4, %p8
  %x6 = mul i32 %x5, 153742143 ; 0x0929eb3f
  %x7 = xor i32 %x6, %p23
  %xw7 = and i32 %x7, %w
  %x7s = lshr i32 %xw7, 1
  %x8 = xor i32 %x7, %x7s
  %x9 = mul i32 %x8, %m27
  %x10 = mul i32 %x9, 1765145193 ; 0x6935fa69
  %xw10 = and i32 %x10, %w
  %x10s = lshr i32 %xw10, 11
  %x11 = xor i32 %x10, %x10s
  %x12 = mul i32 %x11, 1960620803 ; 0x74dcb303
  %xw12 = and i32 %x12, %w
  %x12s = lshr i32 %xw12, 2
  %x13 = xor i32 %x12, %x12s
  %x14 = mul i32 %x13, -1638916925 ; 0x9e501cc3
  %xw14 = and i32 %x14, %w
  %x14s = lshr i32 %xw14, 2
  %x15 = xor i32 %x14, %x14s
  %x16 = mul i32 %x15, -933190689 ; 0xc860a3df
  %xw16 = and i32 %x16, %w
  %x16s = lshr i32 %xw16, 5
  %x17 = xor i32 %xw16, %x16s
  %oob = icmp uge i32 %x17, %l
  br i1 %oob, label %walk, label %done
done:
  %sum = add i32 %x17, %p
  %res = urem i32 %sum, %l
  ret i32 %res
}

; Exact pbrt-v4 OwenScrambledRadicalInverse(baseIndex, a, hash)
define dso_local float @pbrt_owen_scrambled_radical_inverse(i32 %base_idx, i64 %a_in, i32 %hash) nounwind memory(read) {
entry:
  %bi = urem i32 %base_idx, 1000
  %bi64 = zext i32 %bi to i64
  %pp = getelementptr [1000 x i32], ptr @g_primes, i64 0, i64 %bi64
  %base32 = load i32, ptr %pp, align 4
  %base = zext i32 %base32 to i64
  %lim_div = udiv i64 9223372036854775807, %base
  %limit = sub i64 %lim_div, %base
  %bd = sitofp i64 %base to double
  %inv_base = fdiv double 1.0, %bd
  %hash64 = zext i32 %hash to i64
  br label %loop
loop:
  %a = phi i64 [ %a_in, %entry ], [ %next, %step ]
  %rev = phi i64 [ 0, %entry ], [ %rev1, %step ]
  %inv_n = phi double [ 1.0, %entry ], [ %inv_n1, %step ]
  ; Stop once inv_n <= 2^-25 (1.0f - (float)inv_n == 1.0f) or rev >= limit
  %prec_ok = fcmp ogt double %inv_n, 0x3E60000000000000 ; 2^-25
  %not_ov = icmp ult i64 %rev, %limit
  %more = and i1 %prec_ok, %not_ov
  br i1 %more, label %step, label %done
step:
  %next = udiv i64 %a, %base
  %mul_n = mul i64 %next, %base
  %dig64 = sub i64 %a, %mul_n
  %dig32 = trunc i64 %dig64 to i32
  %hx = xor i64 %hash64, %rev
  %dh64 = call i64 @lml_mix_bits(i64 %hx)
  %dh32 = trunc i64 %dh64 to i32
  %pdig32 = call i32 @permute_element_s(i32 %dig32, i32 %base32, i32 %dh32)
  %pdig64 = zext i32 %pdig32 to i64
  %rev0 = mul i64 %rev, %base
  %rev1 = add i64 %rev0, %pdig64
  %inv_n1 = fmul double %inv_n, %inv_base
  br label %loop
done:
  %rd = sitofp i64 %rev to double
  %vd = fmul double %rd, %inv_n
  %v = fptrunc double %vd to float
  %over = fcmp ogt float %v, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %v
  ret float %res
}

; Compute exact 64-bit unsigned divider (magic_m, magic_sh) for any odd base >= 3 (or (0,0) for base == 2)
define internal { i64, i32 } @halton_compute_magic(i32 %base32) nounwind memory(none) {
entry:
  %is_b2 = icmp eq i32 %base32, 2
  br i1 %is_b2, label %ret_b2, label %calc
ret_b2:
  ret { i64, i32 } zeroinitializer
calc:
  %base = zext i32 %base32 to i64
  %bm1 = sub i32 %base32, 1
  %lz = call i32 @llvm.ctlz.i32(i32 %bm1, i1 true)
  %l = sub i32 32, %lz
  %l64 = zext i32 %l to i64
  %pow2l = shl i64 1, %l64
  %rem0 = sub i64 %pow2l, %base
  %bm1_64 = zext i32 %bm1 to i64
  br label %magic_loop
magic_loop:
  %mbit = phi i64 [ 63, %calc ], [ %mbit_next, %magic_loop ]
  %mrem = phi i64 [ %rem0, %calc ], [ %mrem_next, %magic_loop ]
  %mq = phi i64 [ 0, %calc ], [ %mq_next, %magic_loop ]
  %bm1_sh = lshr i64 %bm1_64, %mbit
  %bm1_b = and i64 %bm1_sh, 1
  %mrem_s = shl i64 %mrem, 1
  %mrem_in = or i64 %mrem_s, %bm1_b
  %mge = icmp uge i64 %mrem_in, %base
  %mrem_sub = sub i64 %mrem_in, %base
  %mrem_next = select i1 %mge, i64 %mrem_sub, i64 %mrem_in
  %mq_s = shl i64 %mq, 1
  %mq_1 = or i64 %mq_s, 1
  %mq_next = select i1 %mge, i64 %mq_1, i64 %mq_s
  %mbit_next = sub i64 %mbit, 1
  %m_more = icmp ne i64 %mbit, 0
  br i1 %m_more, label %magic_loop, label %done
done:
  %msh = sub i32 %l, 1
  %r0 = insertvalue { i64, i32 } undef, i64 %mq_next, 0
  %r1 = insertvalue { i64, i32 } %r0, i32 %msh, 1
  ret { i64, i32 } %r1
}

; Exact pbrt-v4 (uint32_t)Hash(int a, int b, uint32_t c) = (uint32_t)MurmurHash64A(12 bytes, seed=0)
define internal i32 @halton_murmur64a_3x32(i32 %a, i32 %b, i32 %c) nounwind memory(none) alwaysinline {
entry:
  %a64 = zext i32 %a to i64
  %b64 = zext i32 %b to i64
  %b_sh = shl i64 %b64, 32
  %k0 = or i64 %a64, %b_sh
  %k1 = mul i64 %k0, -4132994306676758123 ; 0xc6a4a7935bd1e995
  %k1s = lshr i64 %k1, 47
  %k2 = xor i64 %k1, %k1s
  %k3 = mul i64 %k2, -4132994306676758123
  %h0 = mul i64 12, -4132994306676758123
  %h1 = xor i64 %h0, %k3
  %h2 = mul i64 %h1, -4132994306676758123
  %c64 = zext i32 %c to i64
  %h3 = xor i64 %h2, %c64
  %h4 = mul i64 %h3, -4132994306676758123
  %h4s = lshr i64 %h4, 47
  %h5 = xor i64 %h4, %h4s
  %h6 = mul i64 %h5, -4132994306676758123
  %h6s = lshr i64 %h6, 47
  %h7 = xor i64 %h6, %h6s
  %res = trunc i64 %h7 to i32
  ret i32 %res
}

; Build exact pbrt-v4 DigitPermutation tables for bi in [0, 128) (seed=0), plus base-2 XOR mask & integer tail tables
define internal void @halton_build_tables() nounwind {
entry:
  br label %prime_loop
prime_loop:
  %bi = phi i64 [ 0, %entry ], [ %bi_next, %prime_done ]
  %poff = phi i64 [ 0, %entry ], [ %row_off, %prime_done ]
  %toff = phi i64 [ 0, %entry ], [ %toff_next, %prime_done ]
  %p_done = icmp uge i64 %bi, 128
  br i1 %p_done, label %all_done, label %prime_body
prime_body:
  %pp = getelementptr [1000 x i32], ptr @g_primes, i64 0, i64 %bi
  %base32 = load i32, ptr %pp, align 4
  %base = zext i32 %base32 to i64
  %bm1 = sub i32 %base32, 1
  %bf = uitofp i32 %base32 to float
  %bm1f = uitofp i32 %bm1 to float
  %inv_b = fdiv float 1.0, %bf
  br label %nd_loop
nd_loop:
  %nd = phi i32 [ 0, %prime_body ], [ %nd_next, %nd_step ]
  %inv_bm = phi float [ 1.0, %prime_body ], [ %inv_bm_next, %nd_step ]
  %bm1_p = fmul float %bm1f, %inv_bm
  %om_p = fsub float 1.0, %bm1_p
  %nd_cont = fcmp olt float %om_p, 1.0
  br i1 %nd_cont, label %nd_step, label %nd_done
nd_step:
  %nd_next = add nuw nsw i32 %nd, 1
  %inv_bm_next = fmul float %inv_bm, %inv_b
  br label %nd_loop
nd_done:
  %mg = call { i64, i32 } @halton_compute_magic(i32 %base32)
  %magic_m = extractvalue { i64, i32 } %mg, 0
  %magic_sh = extractvalue { i64, i32 } %mg, 1
  br label %di_loop
di_loop:
  %di = phi i32 [ 0, %nd_done ], [ %di_next, %di_done ]
  %row_off = phi i64 [ %poff, %nd_done ], [ %row_off_next, %di_done ]
  %b2m = phi i64 [ 0, %nd_done ], [ %b2m_next, %di_done ]
  %di_end = icmp sge i32 %di, %nd
  br i1 %di_end, label %build_tails, label %di_body
di_body:
  %dseed = call i32 @halton_murmur64a_3x32(i32 %base32, i32 %di, i32 0)
  br label %dig_loop
dig_loop:
  %d = phi i32 [ 0, %di_body ], [ %d_next, %dig_loop ]
  %pd = call i32 @permute_element_s(i32 %d, i32 %base32, i32 %dseed)
  %pd16 = trunc i32 %pd to i16
  %d64 = zext i32 %d to i64
  %pidx = add i64 %row_off, %d64
  %pdst = getelementptr [177523 x i16], ptr @g_halton_perms, i64 0, i64 %pidx
  store i16 %pd16, ptr %pdst, align 2
  %d_next = add nuw nsw i32 %d, 1
  %d_more = icmp ult i32 %d_next, %base32
  br i1 %d_more, label %dig_loop, label %di_done
di_done:
  %p0_p = getelementptr [177523 x i16], ptr @g_halton_perms, i64 0, i64 %row_off
  %p0_16 = load i16, ptr %p0_p, align 2
  %p0_64 = zext i16 %p0_16 to i64
  %b2m_sh = shl i64 %b2m, 1
  %b2m_next = or i64 %b2m_sh, %p0_64
  %row_off_next = add i64 %row_off, %base
  %di_next = add nuw nsw i32 %di, 1
  br label %di_loop
build_tails:
  %is_b0 = icmp eq i64 %bi, 0
  br i1 %is_b0, label %store_b2m, label %tail_init
store_b2m:
  store i64 %b2m, ptr @g_halton_b2_mask, align 8
  br label %tail_init
tail_init:
  %nd64 = zext nneg i32 %nd to i64
  %tn_idx = add i64 %toff, %nd64
  %tn_p = getelementptr [778 x %struct.HaltonTailEntry], ptr @g_halton_tails, i64 0, i64 %tn_idx
  %tn0 = getelementptr %struct.HaltonTailEntry, ptr %tn_p, i64 0, i32 0
  %tn1 = getelementptr %struct.HaltonTailEntry, ptr %tn_p, i64 0, i32 1
  store i64 1, ptr %tn0, align 8
  store i64 0, ptr %tn1, align 8
  %td_init = sub nsw i32 %nd, 1
  br label %tail_loop
tail_loop:
  %td = phi i32 [ %td_init, %tail_init ], [ %td_next, %tail_step ]
  %pr_prev = phi i64 [ 1, %tail_init ], [ %pr_cur, %tail_step ]
  %ti_prev = phi i64 [ 0, %tail_init ], [ %ti_cur, %tail_step ]
  %td_done = icmp slt i32 %td, 0
  br i1 %td_done, label %prime_done, label %tail_step
tail_step:
  %td64 = zext nneg i32 %td to i64
  %td_row = mul i64 %td64, %base
  %td_pidx = add i64 %poff, %td_row
  %td_pp = getelementptr [177523 x i16], ptr @g_halton_perms, i64 0, i64 %td_pidx
  %td_p0_16 = load i16, ptr %td_pp, align 2
  %td_p0 = zext i16 %td_p0_16 to i64
  %pr_cur = mul i64 %pr_prev, %base
  %ti_add = mul i64 %td_p0, %pr_prev
  %ti_cur = add i64 %ti_add, %ti_prev
  %te_idx = add i64 %toff, %td64
  %te_p = getelementptr [778 x %struct.HaltonTailEntry], ptr @g_halton_tails, i64 0, i64 %te_idx
  %te0 = getelementptr %struct.HaltonTailEntry, ptr %te_p, i64 0, i32 0
  %te1 = getelementptr %struct.HaltonTailEntry, ptr %te_p, i64 0, i32 1
  store i64 %pr_cur, ptr %te0, align 8
  store i64 %ti_cur, ptr %te1, align 8
  %td_next = sub nsw i32 %td, 1
  br label %tail_loop
prime_done:
  %info_p = getelementptr [128 x %struct.HaltonBaseInfo], ptr @g_halton_info, i64 0, i64 %bi
  %ip0 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 0
  %ip1 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 1
  %ip2 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 2
  %ip3 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 3
  %ip4 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 4
  %ip5 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 5
  %ip6 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 6
  %poff32 = trunc i64 %poff to i32
  %toff32 = trunc i64 %toff to i32
  store i64 %base, ptr %ip0, align 8
  store i64 %magic_m, ptr %ip1, align 8
  store i32 %magic_sh, ptr %ip2, align 4
  store i32 %nd, ptr %ip3, align 4
  store i32 %poff32, ptr %ip4, align 4
  store i32 %toff32, ptr %ip5, align 4
  store float %inv_bm, ptr %ip6, align 4
  %nd_p1 = add nuw nsw i64 %nd64, 1
  %toff_next = add i64 %toff, %nd_p1
  %bi_next = add nuw nsw i64 %bi, 1
  br label %prime_loop
all_done:
  ret void
}

; Build 2-digit combined base-p^2 DigitPermutation LUTs for small odd primes p=3..31 (bi=1..10, 21.2 KiB total)
define internal void @halton_build_base2_tables() nounwind {
entry:
  br label %b2_loop
b2_loop:
  %bi = phi i64 [ 1, %entry ], [ %bi_next, %b2_done ]
  %off2 = phi i64 [ 0, %entry ], [ %cur_off2, %b2_done ]
  %done = icmp uge i64 %bi, 11
  br i1 %done, label %ret_all, label %b2_body
b2_body:
  %info1 = getelementptr [128 x %struct.HaltonBaseInfo], ptr @g_halton_info, i64 0, i64 %bi
  %b1_p = getelementptr %struct.HaltonBaseInfo, ptr %info1, i64 0, i32 0
  %nd_p = getelementptr %struct.HaltonBaseInfo, ptr %info1, i64 0, i32 3
  %o1_p = getelementptr %struct.HaltonBaseInfo, ptr %info1, i64 0, i32 4
  %base = load i64, ptr %b1_p, align 8
  %nd = load i32, ptr %nd_p, align 4
  %off1_32 = load i32, ptr %o1_p, align 4
  %off1 = zext i32 %off1_32 to i64
  %npairs = lshr i32 %nd, 1
  %base2 = mul i64 %base, %base
  %base2_32 = trunc i64 %base2 to i32
  %mg2 = call { i64, i32 } @halton_compute_magic(i32 %base2_32)
  %magic_m2 = extractvalue { i64, i32 } %mg2, 0
  %magic_sh2 = extractvalue { i64, i32 } %mg2, 1
  %base16 = trunc i64 %base to i16
  br label %pair_loop
pair_loop:
  %k = phi i32 [ 0, %b2_body ], [ %k_next, %pair_done ]
  %cur_off2 = phi i64 [ %off2, %b2_body ], [ %cur_off2_next, %pair_done ]
  %k_end = icmp sge i32 %k, %npairs
  br i1 %k_end, label %b2_done, label %pair_body
pair_body:
  %k64 = zext nneg i32 %k to i64
  %dlo_idx = shl i64 %k64, 1
  %dhi_idx = or i64 %dlo_idx, 1
  %row_lo_off = mul i64 %dlo_idx, %base
  %row_hi_off = mul i64 %dhi_idx, %base
  %p_lo_base = add i64 %off1, %row_lo_off
  %p_hi_base = add i64 %off1, %row_hi_off
  br label %dh_loop
dh_loop:
  %dh = phi i64 [ 0, %pair_body ], [ %dh_next, %dh_done ]
  %dh_end = icmp uge i64 %dh, %base
  br i1 %dh_end, label %pair_done, label %dh_body
dh_body:
  %ph_idx = add i64 %p_hi_base, %dh
  %ph_p = getelementptr [177523 x i16], ptr @g_halton_perms, i64 0, i64 %ph_idx
  %p_dh = load i16, ptr %ph_p, align 2
  %row2 = mul i64 %dh, %base
  %row2_off = add i64 %cur_off2, %row2
  br label %dl_loop
dl_loop:
  %dl = phi i64 [ 0, %dh_body ], [ %dl_next, %dl_loop ]
  %pl_idx = add i64 %p_lo_base, %dl
  %pl_p = getelementptr [177523 x i16], ptr @g_halton_perms, i64 0, i64 %pl_idx
  %p_dl = load i16, ptr %pl_p, align 2
  ; dig2 = dl + dh * base -> perm2[k][dig2] = perm[2k][dl] * base + perm[2k+1][dh]
  %hi_dig = mul i16 %p_dl, %base16
  %comb = add i16 %hi_dig, %p_dh
  %dst_idx = add i64 %row2_off, %dl
  %dst_p = getelementptr [10859 x i16], ptr @g_halton_perms2, i64 0, i64 %dst_idx
  store i16 %comb, ptr %dst_p, align 2
  %dl_next = add nuw nsw i64 %dl, 1
  %dl_more = icmp ult i64 %dl_next, %base
  br i1 %dl_more, label %dl_loop, label %dh_done
dh_done:
  %dh_next = add nuw nsw i64 %dh, 1
  br label %dh_loop
pair_done:
  %cur_off2_next = add i64 %cur_off2, %base2
  %k_next = add nuw nsw i32 %k, 1
  br label %pair_loop
b2_done:
  %info2 = getelementptr [11 x %struct.HaltonBase2Info], ptr @g_halton_info2, i64 0, i64 %bi
  %j0 = getelementptr %struct.HaltonBase2Info, ptr %info2, i64 0, i32 0
  %j1 = getelementptr %struct.HaltonBase2Info, ptr %info2, i64 0, i32 1
  %j2 = getelementptr %struct.HaltonBase2Info, ptr %info2, i64 0, i32 2
  %j3 = getelementptr %struct.HaltonBase2Info, ptr %info2, i64 0, i32 3
  %j4 = getelementptr %struct.HaltonBase2Info, ptr %info2, i64 0, i32 4
  %off2_32 = trunc i64 %off2 to i32
  store i64 %base2, ptr %j0, align 8
  store i64 %magic_m2, ptr %j1, align 8
  store i32 %magic_sh2, ptr %j2, align 4
  store i32 %npairs, ptr %j3, align 4
  store i32 %off2_32, ptr %j4, align 4
  %bi_next = add nuw nsw i64 %bi, 1
  br label %b2_loop
ret_all:
  ret void
}

; Thread-safe lazy initialization of exact pbrt-v4 DigitPermutation 0..127 + 2-digit p=3..31 tables
define internal void @halton_lut_ensure_init() nounwind noinline cold {
entry:
  br label %check
check:
  %r = load atomic i32, ptr @g_halton_lut_ready acquire, align 4
  %done = icmp eq i32 %r, 2
  br i1 %done, label %ret_ok, label %chk_busy
chk_busy:
  %busy = icmp eq i32 %r, 1
  br i1 %busy, label %wait_yield, label %try_claim
wait_yield:
  call void @lml_thread_yield()
  br label %check
try_claim:
  %cx = cmpxchg ptr @g_halton_lut_ready, i32 0, i32 1 acq_rel acquire, align 4
  %won = extractvalue { i32, i1 } %cx, 1
  br i1 %won, label %build, label %check
build:
  call void @halton_build_tables()
  call void @halton_build_base2_tables()
  store atomic i32 2, ptr @g_halton_lut_ready release, align 4
  br label %ret_ok
ret_ok:
  ret void
}

; Public one-shot initializer called from pbrt_sampler_init (Halton) to eliminate per-draw atomic load
define dso_local void @pbrt_halton_lut_init() nounwind {
entry:
  %r = load atomic i32, ptr @g_halton_lut_ready acquire, align 4
  %ok = icmp eq i32 %r, 2
  br i1 %ok, label %done, label %init
init:
  call void @halton_lut_ensure_init()
  br label %done
done:
  ret void
}

; Exact on-the-fly pbrt-v4 DigitPermutation ScrambledRadicalInverse for bi >= 128 (<=4 digits) or seed != 0
define internal float @halton_sri_onthefly(i32 %bi, i64 %a_in, i32 %seed) nounwind noinline {
entry:
  %bi64 = zext i32 %bi to i64
  %pp = getelementptr [1000 x i32], ptr @g_primes, i64 0, i64 %bi64
  %base32 = load i32, ptr %pp, align 4
  %base = zext i32 %base32 to i64
  %bm1 = sub i32 %base32, 1
  %bf = uitofp i32 %base32 to float
  %bm1f = uitofp i32 %bm1 to float
  %inv_b = fdiv float 1.0, %bf
  br label %loop
loop:
  %a = phi i64 [ %a_in, %entry ], [ %next, %step ]
  %rev = phi i64 [ 0, %entry ], [ %rev1, %step ]
  %inv_bm = phi float [ 1.0, %entry ], [ %inv_bm1, %step ]
  %di = phi i32 [ 0, %entry ], [ %di1, %step ]
  %bm1_p = fmul float %bm1f, %inv_bm
  %om_p = fsub float 1.0, %bm1_p
  %cont = fcmp olt float %om_p, 1.0
  br i1 %cont, label %step, label %done
step:
  %next = udiv i64 %a, %base
  %mul_n = mul i64 %next, %base
  %dig64 = sub i64 %a, %mul_n
  %dig32 = trunc i64 %dig64 to i32
  %dseed = call i32 @halton_murmur64a_3x32(i32 %base32, i32 %di, i32 %seed)
  %pdig32 = call i32 @permute_element_s(i32 %dig32, i32 %base32, i32 %dseed)
  %pdig = zext i32 %pdig32 to i64
  %rev0 = mul i64 %rev, %base
  %rev1 = add i64 %rev0, %pdig
  %inv_bm1 = fmul float %inv_bm, %inv_b
  %di1 = add nuw nsw i32 %di, 1
  br label %loop
done:
  %rf = uitofp i64 %rev to float
  %v = fmul float %inv_bm, %rf
  %over = fcmp ogt float %v, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %v
  ret float %res
}

; Core exact pbrt-v4 DigitPermutation ScrambledRadicalInverse (seed == 0, 0..127 LUT initialized):
; - bi == 0: O(1) 25-bit bitreverse ^ mask (0-ULP exact)
; - bi in 1..10 (p=3..31): 2-digit combined base-p^2 L1 LUT + exact integer tail early exit (ZERO divq, 0-ULP exact)
; - bi in 11..127: 1-digit LUT + exact 64-bit magic divider + exact integer tail early exit (ZERO divq, 0-ULP exact)
; - bi in 128..999: on-the-fly (only 3-4 digits, 0-ULP exact)
define internal float @halton_sri_lut_core(i32 %bi, i64 %a_in) nounwind alwaysinline {
entry:
  %is_b0 = icmp eq i32 %bi, 0
  br i1 %is_b0, label %fast_b2, label %chk_rng

fast_b2:
  %rev64 = call i64 @llvm.bitreverse.i64(i64 %a_in)
  %r25 = lshr i64 %rev64, 39
  %mask = load i64, ptr @g_halton_b2_mask, align 8
  %rev_b2 = xor i64 %r25, %mask
  %rf_b2 = sitofp i64 %rev_b2 to float
  %v2 = fmul float %rf_b2, 0x3E60000000000000 ; 2^-25
  %ov2 = fcmp ogt float %v2, 0x3FEFFFFFE0000000
  %res2 = select i1 %ov2, float 0x3FEFFFFFE0000000, float %v2
  ret float %res2

chk_rng:
  %is_ext = icmp uge i32 %bi, 128
  br i1 %is_ext, label %do_ext, label %load_info

do_ext:
  %rext = call float @halton_sri_onthefly(i32 %bi, i64 %a_in, i32 0)
  ret float %rext

load_info:
  %bi64 = zext i32 %bi to i64
  %info_p = getelementptr [128 x %struct.HaltonBaseInfo], ptr @g_halton_info, i64 0, i64 %bi64
  %ip0 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 0
  %ip1 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 1
  %ip2 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 2
  %ip3 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 3
  %ip4 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 4
  %ip5 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 5
  %ip6 = getelementptr %struct.HaltonBaseInfo, ptr %info_p, i64 0, i32 6
  %base = load i64, ptr %ip0, align 8
  %magic_m = load i64, ptr %ip1, align 8
  %magic_sh32 = load i32, ptr %ip2, align 4
  %nd = load i32, ptr %ip3, align 4
  %poff32 = load i32, ptr %ip4, align 4
  %toff32 = load i32, ptr %ip5, align 4
  %inv_bm = load float, ptr %ip6, align 4
  %a_zero = icmp eq i64 %a_in, 0
  br i1 %a_zero, label %finish, label %chk_2d

chk_2d:
  %use_2d = icmp ule i32 %bi, 10
  br i1 %use_2d, label %prep_2d, label %prep_1d

prep_2d:
  %info2_p = getelementptr [11 x %struct.HaltonBase2Info], ptr @g_halton_info2, i64 0, i64 %bi64
  %j0 = getelementptr %struct.HaltonBase2Info, ptr %info2_p, i64 0, i32 0
  %j1 = getelementptr %struct.HaltonBase2Info, ptr %info2_p, i64 0, i32 1
  %j2 = getelementptr %struct.HaltonBase2Info, ptr %info2_p, i64 0, i32 2
  %j3 = getelementptr %struct.HaltonBase2Info, ptr %info2_p, i64 0, i32 3
  %j4 = getelementptr %struct.HaltonBase2Info, ptr %info2_p, i64 0, i32 4
  %base2 = load i64, ptr %j0, align 8
  %magic_m2 = load i64, ptr %j1, align 8
  %magic_sh2_32 = load i32, ptr %j2, align 4
  %npairs = load i32, ptr %j3, align 4
  %poff2_32 = load i32, ptr %j4, align 4
  %poff2 = zext i32 %poff2_32 to i64
  %row2_init = getelementptr [10859 x i16], ptr @g_halton_perms2, i64 0, i64 %poff2
  %m2_128 = zext i64 %magic_m2 to i128
  %sh2_64 = zext i32 %magic_sh2_32 to i64
  br label %step_2d

step_2d:
  %a2 = phi i64 [ %a_in, %prep_2d ], [ %next2, %step_2d ]
  %rev2 = phi i64 [ 0, %prep_2d ], [ %rev2_1, %step_2d ]
  %k2 = phi i32 [ 0, %prep_2d ], [ %k2_1, %step_2d ]
  %row2_p = phi ptr [ %row2_init, %prep_2d ], [ %row2_next, %step_2d ]
  %a2_128 = zext i64 %a2 to i128
  %p2_128 = mul nuw i128 %a2_128, %m2_128
  %t2_128 = lshr i128 %p2_128, 64
  %t2 = trunc i128 %t2_128 to i64
  %df2 = sub i64 %a2, %t2
  %hf2 = lshr i64 %df2, 1
  %sm2 = add i64 %t2, %hf2
  %next2 = lshr i64 %sm2, %sh2_64
  %mn2 = mul i64 %next2, %base2
  %dig2 = sub i64 %a2, %mn2
  %pp2 = getelementptr i16, ptr %row2_p, i64 %dig2
  %pd2_16 = load i16, ptr %pp2, align 2
  %pd2 = zext i16 %pd2_16 to i64
  %rev2_0 = mul i64 %rev2, %base2
  %rev2_1 = add i64 %rev2_0, %pd2
  %row2_next = getelementptr i16, ptr %row2_p, i64 %base2
  %k2_1 = add nuw nsw i32 %k2, 1
  %nz2 = icmp ne i64 %next2, 0
  %km2 = icmp slt i32 %k2_1, %npairs
  %more2 = and i1 %nz2, %km2
  br i1 %more2, label %step_2d, label %after_2d

after_2d:
  %d_2d = shl i32 %k2_1, 1
  %has_odd0 = icmp ne i64 %next2, 0
  %has_odd1 = icmp slt i32 %d_2d, %nd
  %do_odd = and i1 %has_odd0, %has_odd1
  br i1 %do_odd, label %odd_dig, label %finish

odd_dig:
  %m1o_128 = zext i64 %magic_m to i128
  %sh1o_64 = zext i32 %magic_sh32 to i64
  %ao_128 = zext i64 %next2 to i128
  %po_128 = mul nuw i128 %ao_128, %m1o_128
  %to_128 = lshr i128 %po_128, 64
  %to = trunc i128 %to_128 to i64
  %dfo = sub i64 %next2, %to
  %hfo = lshr i64 %dfo, 1
  %smo = add i64 %to, %hfo
  %nxto = lshr i64 %smo, %sh1o_64
  %mno = mul i64 %nxto, %base
  %digo = sub i64 %next2, %mno
  %poff_o = zext i32 %poff32 to i64
  %d2d_64 = zext nneg i32 %d_2d to i64
  %rowo = mul i64 %d2d_64, %base
  %idxo0 = add i64 %poff_o, %rowo
  %idxo = add i64 %idxo0, %digo
  %ppo = getelementptr [177523 x i16], ptr @g_halton_perms, i64 0, i64 %idxo
  %pdo16 = load i16, ptr %ppo, align 2
  %pdo = zext i16 %pdo16 to i64
  %revo0 = mul i64 %rev2_1, %base
  %revo1 = add i64 %revo0, %pdo
  %d_odd = add nuw nsw i32 %d_2d, 1
  br label %finish

prep_1d:
  %poff1 = zext i32 %poff32 to i64
  %row1_init = getelementptr [177523 x i16], ptr @g_halton_perms, i64 0, i64 %poff1
  %m1_128 = zext i64 %magic_m to i128
  %sh1_64 = zext i32 %magic_sh32 to i64
  br label %step_1d

step_1d:
  %a1 = phi i64 [ %a_in, %prep_1d ], [ %next1, %step_1d ]
  %rev1 = phi i64 [ 0, %prep_1d ], [ %rev1_1, %step_1d ]
  %d1 = phi i32 [ 0, %prep_1d ], [ %d1_1, %step_1d ]
  %row1_p = phi ptr [ %row1_init, %prep_1d ], [ %row1_next, %step_1d ]
  %a1_128 = zext i64 %a1 to i128
  %p1_128 = mul nuw i128 %a1_128, %m1_128
  %t1_128 = lshr i128 %p1_128, 64
  %t1 = trunc i128 %t1_128 to i64
  %df1 = sub i64 %a1, %t1
  %hf1 = lshr i64 %df1, 1
  %sm1 = add i64 %t1, %hf1
  %next1 = lshr i64 %sm1, %sh1_64
  %mn1 = mul i64 %next1, %base
  %dig1 = sub i64 %a1, %mn1
  %pp1 = getelementptr i16, ptr %row1_p, i64 %dig1
  %pd1_16 = load i16, ptr %pp1, align 2
  %pd1 = zext i16 %pd1_16 to i64
  %rev1_0 = mul i64 %rev1, %base
  %rev1_1 = add i64 %rev1_0, %pd1
  %row1_next = getelementptr i16, ptr %row1_p, i64 %base
  %d1_1 = add nuw nsw i32 %d1, 1
  %nz1 = icmp ne i64 %next1, 0
  %dm1 = icmp slt i32 %d1_1, %nd
  %more1 = and i1 %nz1, %dm1
  br i1 %more1, label %step_1d, label %finish

finish:
  %rev_cur = phi i64 [ 0, %load_info ], [ %rev2_1, %after_2d ], [ %revo1, %odd_dig ], [ %rev1_1, %step_1d ]
  %d_cur = phi i32 [ 0, %load_info ], [ %d_2d, %after_2d ], [ %d_odd, %odd_dig ], [ %d1_1, %step_1d ]
  %toff64 = zext i32 %toff32 to i64
  %d_cur64 = zext nneg i32 %d_cur to i64
  %tidx = add i64 %toff64, %d_cur64
  %tp = getelementptr [778 x %struct.HaltonTailEntry], ptr @g_halton_tails, i64 0, i64 %tidx
  %tp0 = getelementptr %struct.HaltonTailEntry, ptr %tp, i64 0, i32 0
  %tp1 = getelementptr %struct.HaltonTailEntry, ptr %tp, i64 0, i32 1
  %pow_rem = load i64, ptr %tp0, align 8
  %tail_int = load i64, ptr %tp1, align 8
  %rev_sc = mul i64 %rev_cur, %pow_rem
  %rev_f = add i64 %rev_sc, %tail_int
  ; rev_f <= 3.2e12 << INT64_MAX -> single vcvtsi2ss!
  %rf = sitofp i64 %rev_f to float
  %v = fmul float %inv_bm, %rf
  %over = fcmp ogt float %v, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %v
  ret float %res
}

; Fast Halton PermuteDigits ScrambledRadicalInverse (caller guarantees pbrt_halton_lut_init() already ran)
define dso_local float @pbrt_halton_scrambled_radical_inverse_fast(i32 %base_idx, i64 %a_in, i32 %seed) nounwind {
entry:
  %bi = urem i32 %base_idx, 1000
  %z_seed = icmp eq i32 %seed, 0
  br i1 %z_seed, label %use_lut, label %fallback
use_lut:
  %r = call float @halton_sri_lut_core(i32 %bi, i64 %a_in)
  ret float %r
fallback:
  %fb = tail call float @halton_sri_onthefly(i32 %bi, i64 %a_in, i32 %seed)
  ret float %fb
}

; Standalone-safe Halton PermuteDigits ScrambledRadicalInverse (keeps lazy init guard for direct unit test calls)
define dso_local float @pbrt_halton_scrambled_radical_inverse(i32 %base_idx, i64 %a_in, i32 %seed) nounwind {
entry:
  %bi = urem i32 %base_idx, 1000
  %z_seed = icmp eq i32 %seed, 0
  br i1 %z_seed, label %lut_chk, label %fallback
lut_chk:
  %ready = load atomic i32, ptr @g_halton_lut_ready acquire, align 4
  %is_ready = icmp eq i32 %ready, 2
  br i1 %is_ready, label %lut_go, label %lut_init
lut_init:
  call void @halton_lut_ensure_init()
  br label %lut_go
lut_go:
  %r = call float @halton_sri_lut_core(i32 %bi, i64 %a_in)
  ret float %r
fallback:
  %fb = tail call float @halton_sri_onthefly(i32 %bi, i64 %a_in, i32 %seed)
  ret float %fb
}

; Apply FastOwen Laine-Karras mixing to already bit-reversed input (cancels double bitreverse!)
define internal i32 @fast_owen_reversed(i32 %r0, i32 %seed) nounwind memory(none) alwaysinline {
entry:
  %t1 = mul i32 %r0, 1025551850 ; 0x3d20adea
  %v1 = xor i32 %r0, %t1
  %v2 = add i32 %v1, %seed
  %sh = lshr i32 %seed, 16
  %m = or i32 %sh, 1
  %v3 = mul i32 %v2, %m
  %t2 = mul i32 %v3, 89287766 ; 0x05526c56
  %v4 = xor i32 %v3, %t2
  %t3 = mul i32 %v4, 1403136100 ; 0x53a22864
  %v5 = xor i32 %v4, %t3
  %res = call i32 @llvm.bitreverse.i32(i32 %v5)
  ret i32 %res
}

; FastOwenScrambler matching pbrt-v4 (Laine & Karras 2011)
define dso_local i32 @pbrt_fast_owen_scramble(i32 %v_in, i32 %seed) nounwind memory(none) {
entry:
  %r0 = call i32 @llvm.bitreverse.i32(i32 %v_in)
  %res = call i32 @fast_owen_reversed(i32 %r0, i32 %seed)
  ret i32 %res
}

; SobolSample(a, dim, scramble_seed, do_scramble) -> float in [0, 1)
; O(1) fast paths for dim == 0 and dim == 1 (cancelling double bitreverse with FastOwen!)
; + hardware cttz sparse loop for dim >= 2.
define dso_local float @pbrt_sobol_sample(i64 %a_in, i32 %dim, i32 %seed, i32 %do_scramble) nounwind memory(read) {
entry:
  %a0 = and i64 %a_in, 4503599627370495 ; mask to 52 bits
  %dm = and i32 %dim, 1023 ; wrap dim into [0, 1024)
  %scr = icmp ne i32 %do_scramble, 0
  %is_d0 = icmp eq i32 %dm, 0
  br i1 %is_d0, label %dim0, label %chk_d1

dim0:
  %u0 = trunc i64 %a0 to i32
  br i1 %scr, label %d0_scr, label %d0_raw
d0_scr:
  %v0_s = call i32 @fast_owen_reversed(i32 %u0, i32 %seed)
  br label %to_float
d0_raw:
  %v0_r = call i32 @llvm.bitreverse.i32(i32 %u0)
  br label %to_float

chk_d1:
  %is_d1 = icmp eq i32 %dm, 1
  br i1 %is_d1, label %dim1, label %dim_gen

dim1:
  ; Bit-exact O(1) reversed-bit Sobol dim 1 (period-32 Sierpinski/SOS mod 2)
  %lo1 = trunc i64 %a0 to i32
  %hi1_64 = lshr i64 %a0, 32
  %hi1 = trunc i64 %hi1_64 to i32
  %s0 = xor i32 %lo1, %hi1
  %t1a = lshr i32 %s0, 1
  %t1b = and i32 %t1a, 1431655765 ; 0x55555555
  %s1 = xor i32 %s0, %t1b
  %t2a = lshr i32 %s1, 2
  %t2b = and i32 %t2a, 858993459  ; 0x33333333
  %s2 = xor i32 %s1, %t2b
  %t3a = lshr i32 %s2, 4
  %t3b = and i32 %t3a, 252645135  ; 0x0f0f0f0f
  %s3 = xor i32 %s2, %t3b
  %t4a = lshr i32 %s3, 8
  %t4b = and i32 %t4a, 16711935   ; 0x00ff00ff
  %s4 = xor i32 %s3, %t4b
  %t5a = lshr i32 %s4, 16
  %u1 = xor i32 %s4, %t5a
  br i1 %scr, label %d1_scr, label %d1_raw
d1_scr:
  %v1_s = call i32 @fast_owen_reversed(i32 %u1, i32 %seed)
  br label %to_float
d1_raw:
  %v1_r = call i32 @llvm.bitreverse.i32(i32 %u1)
  br label %to_float

dim_gen:
  %d64 = zext i32 %dm to i64
  %row_off = mul i64 %d64, 52
  %az = icmp eq i64 %a0, 0
  br i1 %az, label %gen_done, label %loop

loop:
  %a = phi i64 [ %a0, %dim_gen ], [ %a1, %loop ]
  %v = phi i32 [ 0, %dim_gen ], [ %v_n, %loop ]
  %tz = call i64 @llvm.cttz.i64(i64 %a, i1 true)
  %mi = add i64 %row_off, %tz
  %mp = getelementptr i32, ptr @g_sobol_matrices32, i64 %mi
  %mv = load i32, ptr %mp, align 4
  %v_n = xor i32 %v, %mv
  %am1 = sub i64 %a, 1
  %a1 = and i64 %a, %am1
  %more = icmp ne i64 %a1, 0
  br i1 %more, label %loop, label %gen_done

gen_done:
  %vg = phi i32 [ 0, %dim_gen ], [ %v_n, %loop ]
  br i1 %scr, label %do_scr, label %to_float
do_scr:
  %vs = call i32 @pbrt_fast_owen_scramble(i32 %vg, i32 %seed)
  br label %to_float

to_float:
  %vf = phi i32 [ %v0_s, %d0_scr ], [ %v0_r, %d0_raw ], [ %v1_s, %d1_scr ], [ %v1_r, %d1_raw ], [ %vg, %gen_done ], [ %vs, %do_scr ]
  %f0 = uitofp i32 %vf to float
  %f = fmul float %f0, 0x3DF0000000000000 ; 2^-32
  %over = fcmp ogt float %f, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %f
  ret float %res
}

; ============================================================================
; 8-Wide Transposed SIMD Sobol (Section 3.1: bit-exact <8 x i32> XOR + FastOwen8)
; ============================================================================

define internal void @sobol_rev_build_tables() nounwind noinline cold {
entry:
  br label %blk_loop
blk_loop:
  %blk = phi i64 [ 0, %entry ], [ %blk_next, %blk_done ]
  %blk_end = icmp uge i64 %blk, 128
  br i1 %blk_end, label %ret_ok, label %seed_loop
seed_loop:
  %sl = phi i64 [ 0, %blk_loop ], [ %sl_next, %seed_loop ]
  %svec = phi <8 x i32> [ zeroinitializer, %blk_loop ], [ %svec_n, %seed_loop ]
  %base_d = shl nuw nsw i64 %blk, 3
  %dim_s = add nuw nsw i64 %base_d, %sl
  %hs = call i64 @lml_hash_u64(i64 %dim_s, i64 0)
  %hs32 = trunc i64 %hs to i32
  %sl32 = trunc i64 %sl to i32
  %svec_n = insertelement <8 x i32> %svec, i32 %hs32, i32 %sl32
  %sl_next = add nuw nsw i64 %sl, 1
  %sl_more = icmp ult i64 %sl_next, 8
  br i1 %sl_more, label %seed_loop, label %store_seed
store_seed:
  %sp = getelementptr inbounds [128 x <8 x i32>], ptr @g_sobol_dim_seed0, i64 0, i64 %blk
  store <8 x i32> %svec_n, ptr %sp, align 32
  br label %bit_loop
bit_loop:
  %b = phi i64 [ 0, %store_seed ], [ %b_next, %bit_store ]
  %b_end = icmp uge i64 %b, 52
  br i1 %b_end, label %blk_done, label %lane_loop
lane_loop:
  %ln = phi i64 [ 0, %bit_loop ], [ %ln_next, %lane_loop ]
  %vec = phi <8 x i32> [ zeroinitializer, %bit_loop ], [ %vec_n, %lane_loop ]
  %d = add nuw nsw i64 %base_d, %ln
  %row = mul nuw nsw i64 %d, 52
  %mi = add nuw nsw i64 %row, %b
  %mp = getelementptr inbounds i32, ptr @g_sobol_matrices32, i64 %mi
  %mv = load i32, ptr %mp, align 4
  %mr = call i32 @llvm.bitreverse.i32(i32 %mv)
  %ln32 = trunc i64 %ln to i32
  %vec_n = insertelement <8 x i32> %vec, i32 %mr, i32 %ln32
  %ln_next = add nuw nsw i64 %ln, 1
  %ln_more = icmp ult i64 %ln_next, 8
  br i1 %ln_more, label %lane_loop, label %bit_store
bit_store:
  %dp = getelementptr inbounds [128 x [52 x <8 x i32>]], ptr @g_sobol_matrices32_rev, i64 0, i64 %blk, i64 %b
  store <8 x i32> %vec_n, ptr %dp, align 32
  %b_next = add nuw nsw i64 %b, 1
  br label %bit_loop
blk_done:
  %blk_next = add nuw nsw i64 %blk, 1
  br label %blk_loop
ret_ok:
  ret void
}

define internal void @sobol_rev_ensure_init() nounwind noinline cold {
entry:
  br label %check
check:
  %r = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %done = icmp eq i32 %r, 2
  br i1 %done, label %ret_ok, label %chk_busy
chk_busy:
  %busy = icmp eq i32 %r, 1
  br i1 %busy, label %wait_yield, label %try_claim
wait_yield:
  call void @lml_thread_yield()
  br label %check
try_claim:
  %cx = cmpxchg ptr @g_sobol_rev_state, i32 0, i32 1 acq_rel acquire, align 4
  %won = extractvalue { i32, i1 } %cx, 1
  br i1 %won, label %build, label %check
build:
  call void @sobol_rev_build_tables()
  store atomic i32 2, ptr @g_sobol_rev_state release, align 4
  br label %ret_ok
ret_ok:
  ret void
}

define dso_local void @pbrt_sobol_simd_init() nounwind {
entry:
  %r = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %ok = icmp eq i32 %r, 2
  br i1 %ok, label %done, label %init
init:
  call void @sobol_rev_ensure_init()
  br label %done
done:
  ret void
}

; Vectorized 8-wide FastOwen Laine-Karras mixing on already bit-reversed inputs
define internal <8 x i32> @fast_owen_reversed8(<8 x i32> %r0, <8 x i32> %seeds) nounwind memory(none) alwaysinline {
entry:
  %t1 = mul <8 x i32> %r0, <i32 1025551850, i32 1025551850, i32 1025551850, i32 1025551850, i32 1025551850, i32 1025551850, i32 1025551850, i32 1025551850> ; 0x3d20adea
  %v1 = xor <8 x i32> %r0, %t1
  %v2 = add <8 x i32> %v1, %seeds
  %sh = lshr <8 x i32> %seeds, <i32 16, i32 16, i32 16, i32 16, i32 16, i32 16, i32 16, i32 16>
  %m = or <8 x i32> %sh, <i32 1, i32 1, i32 1, i32 1, i32 1, i32 1, i32 1, i32 1>
  %v3 = mul <8 x i32> %v2, %m
  %t2 = mul <8 x i32> %v3, <i32 89287766, i32 89287766, i32 89287766, i32 89287766, i32 89287766, i32 89287766, i32 89287766, i32 89287766> ; 0x05526c56
  %v4 = xor <8 x i32> %v3, %t2
  %t3 = mul <8 x i32> %v4, <i32 1403136100, i32 1403136100, i32 1403136100, i32 1403136100, i32 1403136100, i32 1403136100, i32 1403136100, i32 1403136100> ; 0x53a22864
  %v5 = xor <8 x i32> %v4, %t3
  %res = call <8 x i32> @llvm.bitreverse.v8i32(<8 x i32> %v5)
  ret <8 x i32> %res
}

; Core 8-wide SIMD Sobol evaluation (caller guarantees pbrt_sobol_simd_init() already ran)
; Evaluates 8 consecutive dimensions [((dim_block & 127) * 8) .. +7] in parallel.
define dso_local <8 x float> @pbrt_sobol_sample_block8_fast(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 %do_scramble) nounwind memory(read) {
entry:
  %a0 = and i64 %a_in, 4503599627370495 ; mask to 52 bits
  %blk = and i32 %dim_block, 127        ; wrap into [0, 128) = dims [0, 1024)
  %blk64 = zext nneg i32 %blk to i64
  %mat_base = getelementptr inbounds [128 x [52 x <8 x i32>]], ptr @g_sobol_matrices32_rev, i64 0, i64 %blk64, i64 0
  %az = icmp eq i64 %a0, 0
  br i1 %az, label %gen_done, label %loop

loop:
  %a = phi i64 [ %a0, %entry ], [ %a1, %loop ]
  %v = phi <8 x i32> [ zeroinitializer, %entry ], [ %v_n, %loop ]
  %tz = call i64 @llvm.cttz.i64(i64 %a, i1 true)
  %mp = getelementptr inbounds <8 x i32>, ptr %mat_base, i64 %tz
  %mv = load <8 x i32>, ptr %mp, align 32
  %v_n = xor <8 x i32> %v, %mv
  %am1 = sub i64 %a, 1
  %a1 = and i64 %a, %am1
  %more = icmp ne i64 %a1, 0
  br i1 %more, label %loop, label %gen_done

gen_done:
  %vg = phi <8 x i32> [ zeroinitializer, %entry ], [ %v_n, %loop ]
  %scr = icmp ne i32 %do_scramble, 0
  br i1 %scr, label %do_scr, label %do_raw

do_scr:
  %vs = call <8 x i32> @fast_owen_reversed8(<8 x i32> %vg, <8 x i32> %seeds)
  br label %to_float

do_raw:
  %vr = call <8 x i32> @llvm.bitreverse.v8i32(<8 x i32> %vg)
  br label %to_float

to_float:
  %vf = phi <8 x i32> [ %vs, %do_scr ], [ %vr, %do_raw ]
  %f0 = uitofp <8 x i32> %vf to <8 x float>
  %f = fmul <8 x float> %f0, <float 0x3DF0000000000000, float 0x3DF0000000000000, float 0x3DF0000000000000, float 0x3DF0000000000000, float 0x3DF0000000000000, float 0x3DF0000000000000, float 0x3DF0000000000000, float 0x3DF0000000000000>
  %over = fcmp ogt <8 x float> %f, <float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000>
  %res = select <8 x i1> %over, <8 x float> <float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000, float 0x3FEFFFFFE0000000>, <8 x float> %f
  ret <8 x float> %res
}

; Standalone-safe 8-wide SIMD Sobol evaluation (lazy atomic table init)
define dso_local <8 x float> @pbrt_sobol_sample_block8(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 %do_scramble) nounwind {
entry:
  %ready = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %ok = icmp eq i32 %ready, 2
  br i1 %ok, label %go, label %init
init:
  call void @sobol_rev_ensure_init()
  br label %go
go:
  %r = tail call <8 x float> @pbrt_sobol_sample_block8_fast(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 %do_scramble)
  ret <8 x float> %r
}

; Standalone-safe 8-wide SIMD Sobol using precomputed seed-0 dim hash cache
define dso_local <8 x float> @pbrt_sobol_sample_block8_seed0(i64 %a_in, i32 %dim_block) nounwind {
entry:
  %ready = load atomic i32, ptr @g_sobol_rev_state acquire, align 4
  %ok = icmp eq i32 %ready, 2
  br i1 %ok, label %go, label %init
init:
  call void @sobol_rev_ensure_init()
  br label %go
go:
  %blk = and i32 %dim_block, 127
  %blk64 = zext nneg i32 %blk to i64
  %sp = getelementptr inbounds [128 x <8 x i32>], ptr @g_sobol_dim_seed0, i64 0, i64 %blk64
  %seeds = load <8 x i32>, ptr %sp, align 32
  %r = tail call <8 x float> @pbrt_sobol_sample_block8_fast(i64 %a_in, i32 %dim_block, <8 x i32> %seeds, i32 1)
  ret <8 x float> %r
}

; PMJ02BN lookup: returns (x, y) in [0, 1)^2
define dso_local %struct.Vec2f @pbrt_get_pmj02bn_sample(i32 %set_idx, i32 %sample_idx) nounwind memory(read) {
entry:
  %s = urem i32 %set_idx, 5
  %k = and i32 %sample_idx, 65535
  %s64 = zext i32 %s to i64
  %k64 = zext i32 %k to i64
  %base = mul i64 %s64, 65536
  %idx = add i64 %base, %k64
  %u_idx = shl i64 %idx, 1
  %p0 = getelementptr i32, ptr @g_pmj02_samples, i64 %u_idx
  %u_idx1 = add i64 %u_idx, 1
  %p1 = getelementptr i32, ptr @g_pmj02_samples, i64 %u_idx1
  %u0 = load i32, ptr %p0, align 4
  %u1 = load i32, ptr %p1, align 4
  %f0 = uitofp i32 %u0 to float
  %f1 = uitofp i32 %u1 to float
  %x = fmul float %f0, 0x3DF0000000000000
  %y = fmul float %f1, 0x3DF0000000000000
  %ox = fcmp ogt float %x, 0x3FEFFFFFE0000000
  %oy = fcmp ogt float %y, 0x3FEFFFFFE0000000
  %cx = select i1 %ox, float 0x3FEFFFFFE0000000, float %x
  %cy = select i1 %oy, float 0x3FEFFFFFE0000000, float %y
  %r0 = insertvalue %struct.Vec2f undef, float %cx, 0
  %r1 = insertvalue %struct.Vec2f %r0, float %cy, 1
  ret %struct.Vec2f %r1
}

; BlueNoise lookup: returns float in [0, 1]
define dso_local float @pbrt_bluenoise(i32 %tex_idx, i32 %px, i32 %py) nounwind memory(read) {
entry:
  %t = urem i32 %tex_idx, 48
  %x = and i32 %px, 127
  %y = and i32 %py, 127
  %t64 = zext i32 %t to i64
  %x64 = zext i32 %x to i64
  %y64 = zext i32 %y to i64
  %tb = shl i64 %t64, 14 ; * 128*128
  %yb = shl i64 %y64, 7  ; * 128
  %i0 = add i64 %tb, %yb
  %idx = add i64 %i0, %x64
  %p = getelementptr i16, ptr @g_bluenoise_textures, i64 %idx
  %v16 = load i16, ptr %p, align 2
  %v32 = zext i16 %v16 to i32
  %vf = uitofp i32 %v32 to float
  %res = fmul float %vf, 0x3EF0001000000000 ; 1/65535
  ret float %res
}

; 2D Morton encoding (for ZSobolSampler)
define internal i64 @left_shift2(i64 %x0) nounwind memory(none) {
entry:
  %s1 = shl i64 %x0, 16
  %x1 = or i64 %x0, %s1
  %m1 = and i64 %x1, 281470681808895 ; 0x0000FFFF0000FFFF
  %s2 = shl i64 %m1, 8
  %x2 = or i64 %m1, %s2
  %m2 = and i64 %x2, 71777214294589695 ; 0x00FF00FF00FF00FF
  %s3 = shl i64 %m2, 4
  %x3 = or i64 %m2, %s3
  %m3 = and i64 %x3, 1085102592571150095 ; 0x0F0F0F0F0F0F0F0F
  %s4 = shl i64 %m3, 2
  %x4 = or i64 %m3, %s4
  %m4 = and i64 %x4, 3689348814741910323 ; 0x3333333333333333
  %s5 = shl i64 %m4, 1
  %x5 = or i64 %m4, %s5
  %res = and i64 %x5, 6148914691236517205 ; 0x5555555555555555
  ret i64 %res
}

define dso_local i64 @pbrt_encode_morton2(i32 %x, i32 %y) nounwind memory(none) {
entry:
  %x64 = zext i32 %x to i64
  %y64 = zext i32 %y to i64
  %lx = call i64 @left_shift2(i64 %x64)
  %ly = call i64 @left_shift2(i64 %y64)
  %ly1 = shl i64 %ly, 1
  %res = or i64 %ly1, %lx
  ret i64 %res
}
