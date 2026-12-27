; lib/math/scattering.ll -- Fresnel (Dielectric & Complex Conductor),
; Reflect/Refract, Trowbridge-Reitz microfacet (D, G1, G, VNDF Sample_wm),
; and Henyey-Greenstein phase function matching pbrt-v4.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.TrowbridgeReitz = type { float, float }
%struct.Frame = type { %struct.Vec3f, %struct.Vec3f, %struct.Vec3f }

declare float @llvm.sqrt.f32(float)
declare <4 x float> @llvm.sqrt.v4f32(<4 x float>)
declare float @llvm.fabs.f32(float)
declare <4 x float> @llvm.fabs.v4f32(<4 x float>)
declare float @llvm.copysign.f32(float, float)
declare <4 x float> @llvm.copysign.v4f32(<4 x float>, <4 x float>)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @llvm.floor.f32(float)
declare float @llvm.roundeven.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @lml_safe_sqrtf(float) memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_shading_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare float @pbrt_dot_normal(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f) memory(none)

; ============================================================================
; Fast Zero-CRT Transcendentals (Branchless Cephes SinCos, Estrin Log)
; ============================================================================

; Full-range scalar pair. Do not substitute the sampling approximation.
declare void @lml_sincosf(float, ptr captures(none), ptr captures(none)) nounwind memory(argmem: write)

define dso_local { float, float } @pbrt_sincos(float %x) alwaysinline nounwind memory(none) {
entry:
  %sp = alloca float, align 8
  %cp = alloca float, align 8
  call void @lml_sincosf(float %x, ptr %sp, ptr %cp)
  %s = load float, ptr %sp, align 8
  %c = load float, ptr %cp, align 8
  %a = insertvalue { float, float } poison, float %s, 0
  %pair = insertvalue { float, float } %a, float %c, 1
  ret { float, float } %pair
}

; Same angle reduction as the geometric samplers.
; Returns { sin(x), cos(x) }.
declare { float, float } @lml_sampling_sincosf(float) nounwind

define dso_local { float, float } @pbrt_fast_sincosf(float %x) alwaysinline nounwind memory(none) {
entry:
  %result = call { float, float } @lml_sampling_sincosf(float %x)
  ret { float, float } %result
}

; ============================================================================
; Reflect, Refract, FrDielectric, FrComplex
; ============================================================================

define dso_local %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %n) nounwind memory(none) {
entry:
  %wx = extractvalue %struct.Vec3f %wo, 0
  %wy = extractvalue %struct.Vec3f %wo, 1
  %wz = extractvalue %struct.Vec3f %wo, 2
  %nx = extractvalue %struct.Vec3f %n, 0
  %ny = extractvalue %struct.Vec3f %n, 1
  %nz = extractvalue %struct.Vec3f %n, 2
  %d = call float @pbrt_shading_dot(%struct.Vec3f %wo, %struct.Vec3f %n)
  %d2 = fadd float %d, %d
  %nwx = fneg float %wx
  %nwy = fneg float %wy
  %nwz = fneg float %wz
  %rx.prod = fmul float %d2, %nx
  %rx = fadd float %rx.prod, %nwx
  %ry.prod = fmul float %d2, %ny
  %ry = fadd float %ry.prod, %nwy
  %rz.prod = fmul float %d2, %nz
  %rz = fadd float %rz.prod, %nwz
  %res = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %res
}

define dso_local i32 @pbrt_refract(%struct.Vec3f %wi, %struct.Vec3f %n_in, float %eta_in, ptr captures(none) %out_etap, ptr captures(none) %out_wt) nounwind memory(argmem: write) {
entry:
  %ci0 = call float @pbrt_dot_normal(%struct.Vec3f %wi, %struct.Vec3f %n_in)
  %lt0 = fcmp olt float %ci0, 0.0
  %inv_e = fdiv float 1.0, %eta_in
  %nci = fneg float %ci0
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_in)
  %eta = select i1 %lt0, float %inv_e, float %eta_in
  %ci = select i1 %lt0, float %nci, float %ci0
  %n = select i1 %lt0, %struct.Vec3f %nn, %struct.Vec3f %n_in
  ; Use the same critical-angle rounding for Fresnel and Refract.
  %ci2 = fmul float %ci, %ci
  %s2i = fsub float 1.0, %ci2
  %s2i_c = call float @pbrt_clampf(float %s2i, float 0.0, float 1.0)
  %eta2 = fmul float %eta, %eta
  %s2t = fdiv float %s2i_c, %eta2
  %tir = fcmp oge float %s2t, 1.0
  br i1 %tir, label %ret0, label %ok
ret0:
  ret i32 0
ok:
  %c2t = fsub float 1.0, %s2t
  %ct = call float @lml_safe_sqrtf(float %c2t)
  %neg_eta = fneg float %eta
  %wx = extractvalue %struct.Vec3f %wi, 0
  %wy = extractvalue %struct.Vec3f %wi, 1
  %wz = extractvalue %struct.Vec3f %wi, 2
  %tx = fdiv float %wx, %neg_eta
  %ty = fdiv float %wy, %neg_eta
  %tz = fdiv float %wz, %neg_eta
  %ci_over_e = fdiv float %ci, %eta
  %nf = fsub float %ci_over_e, %ct
  %nx = extractvalue %struct.Vec3f %n, 0
  %ny = extractvalue %struct.Vec3f %n, 1
  %nz = extractvalue %struct.Vec3f %n, 2
  %wtx.prod = fmul float %nf, %nx
  %wtx = fadd float %wtx.prod, %tx
  %wty.prod = fmul float %nf, %ny
  %wty = fadd float %wty.prod, %ty
  %wtz.prod = fmul float %nf, %nz
  %wtz = fadd float %wtz.prod, %tz
  %wt = call %struct.Vec3f @pbrt_vec3_make(float %wtx, float %wty, float %wtz)
  store %struct.Vec3f %wt, ptr %out_wt, align 4
  %has_ep = icmp ne ptr %out_etap, null
  br i1 %has_ep, label %st_ep, label %ret1
st_ep:
  store float %eta, ptr %out_etap, align 4
  br label %ret1
ret1:
  ret i32 1
}

define dso_local float @pbrt_fresnel_dielectric(float %ci_in, float %eta_in) nounwind memory(none) {
entry:
  %ci0 = call float @pbrt_clampf(float %ci_in, float -1.0, float 1.0)
  %lt0 = fcmp olt float %ci0, 0.0
  %inv_e = fdiv float 1.0, %eta_in
  %nci = fneg float %ci0
  %eta = select i1 %lt0, float %inv_e, float %eta_in
  %ci = select i1 %lt0, float %nci, float %ci0
  ; Use the same critical-angle rounding for Fresnel and Refract.
  %ci2 = fmul float %ci, %ci
  %s2i = fsub float 1.0, %ci2
  %eta2 = fmul float %eta, %eta
  %s2t = fdiv float %s2i, %eta2
  %tir = fcmp oge float %s2t, 1.0
  br i1 %tir, label %ret1, label %compute
ret1:
  ret float 1.0
compute:
  %c2t = fsub float 1.0, %s2t
  %ct = call float @lml_safe_sqrtf(float %c2t)
  ; The two rounded products feed both Fresnel ratios.
  %eci = fmul float %eta, %ci
  %ect = fmul float %eta, %ct
  %rp_n = fsub float %eci, %ct
  %rp_d = fadd float %eci, %ct
  %rs_n = fsub float %ci, %ect
  %rs_d = fadd float %ci, %ect
  %parallel = fdiv float %rp_n, %rp_d
  %perpendicular = fdiv float %rs_n, %rs_d
  %rs2 = fmul float %perpendicular, %perpendicular
  %sum.prod = fmul float %parallel, %parallel
  %sum = fadd float %sum.prod, %rs2
  %res = fmul float %sum, 0.5
  ret float %res
}

; v4 pstd::complex: divide the two complex numbers before taking the norm.
define internal float @complex_ratio_norm(float %nr, float %ni, float %dr, float %di) alwaysinline nounwind memory(none) {
entry:
  %dr2 = fmul float %dr, %dr
  %di2 = fmul float %di, %di
  %norm = fadd float %dr2, %di2
  %scale = fdiv float 1.0, %norm
  %rr = fmul float %nr, %dr
  %ii = fmul float %ni, %di
  %ir = fmul float %ni, %dr
  %ri = fmul float %nr, %di
  %real = fadd float %rr, %ii
  %imag = fsub float %ir, %ri
  %x = fmul float %scale, %real
  %y = fmul float %scale, %imag
  %x2 = fmul float %x, %x
  %y2 = fmul float %y, %y
  %r = fadd float %x2, %y2
  ret float %r
}

define dso_local float @pbrt_fresnel_complex(float %ci_in, float %er, float %ei) alwaysinline nounwind memory(none) {
entry:
  %ci = call float @pbrt_clampf(float %ci_in, float 0.0, float 1.0)
  %ci2 = fmul float %ci, %ci
  %s2 = fsub float 1.0, %ci2
  ; z = 1 - sin^2(theta_i) / eta^2
  %rr = fmul float %er, %er
  %ii = fmul float %ei, %ei
  %ri = fmul float %er, %ei
  %re = fsub float %rr, %ii
  %im = fadd float %ri, %ri
  %rr2 = fmul float %re, %re
  %ii2 = fmul float %im, %im
  %norm = fadd float %rr2, %ii2
  %scale = fdiv float 1.0, %norm
  %nr = fmul float %s2, %re
  %ni = fmul float %s2, %im
  %add = fmul float 0.0, %im
  %sub = fmul float 0.0, %re
  %numr = fadd float %nr, %add
  %numi = fsub float %sub, %ni
  %qr = fmul float %scale, %numr
  %qi = fmul float %scale, %numi
  %zr = fsub float 1.0, %qr
  %zi = fsub float 0.0, %qi
  ; Principal square root using abs(z.re), not the cancellation-prone
  ; pair of square roots of abs(z) +/- z.re.
  %zr2 = fmul float %zr, %zr
  %zi2 = fmul float %zi, %zi
  %m2 = fadd float %zr2, %zi2
  %mag = call float @llvm.sqrt.f32(float %m2)
  %abs = call float @llvm.fabs.f32(float %zr)
  %sum = fadd float %mag, %abs
  %half = fmul float 0.5, %sum
  %t1 = call float @llvm.sqrt.f32(float %half)
  %num = fmul float 0.5, %zi
  %t2 = fdiv float %num, %t1
  %a = call float @llvm.fabs.f32(float %t2)
  %b = call float @llvm.copysign.f32(float %t1, float %zi)
  %pos = fcmp oge float %zr, 0.0
  %x = select i1 %pos, float %t1, float %a
  %y = select i1 %pos, float %t2, float %b
  %zero = fcmp oeq float %mag, 0.0
  %tr = select i1 %zero, float 0.0, float %x
  %ti = select i1 %zero, float 0.0, float %y
  %cr = fmul float %er, %ci
  %cis = fmul float %ei, %ci
  %pnr = fsub float %cr, %tr
  %pni = fsub float %cis, %ti
  %pdr = fadd float %cr, %tr
  %pdi = fadd float %cis, %ti
  %rp = call float @complex_ratio_norm(float %pnr, float %pni, float %pdr, float %pdi)
  %ertr = fmul float %er, %tr
  %eiti = fmul float %ei, %ti
  %erti = fmul float %er, %ti
  %eitr = fmul float %ei, %tr
  %ectr = fsub float %ertr, %eiti
  %ecti = fadd float %erti, %eitr
  %snr = fsub float %ci, %ectr
  %sni = fsub float 0.0, %ecti
  %sdr = fadd float %ci, %ectr
  %rs = call float @complex_ratio_norm(float %snr, float %sni, float %sdr, float %ecti)
  %total = fadd float %rp, %rs
  %r = fmul float 0.5, %total
  ret float %r
}

; 4-wide SIMD complex_ratio_norm matching scalar @complex_ratio_norm bit-for-bit.
define internal <4 x float> @complex_ratio_norm4(<4 x float> %nr, <4 x float> %ni, <4 x float> %dr, <4 x float> %di) alwaysinline nounwind memory(none) {
entry:
  %dr2 = fmul <4 x float> %dr, %dr
  %di2 = fmul <4 x float> %di, %di
  %norm = fadd <4 x float> %dr2, %di2
  %scale = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %norm
  %rr = fmul <4 x float> %nr, %dr
  %ii = fmul <4 x float> %ni, %di
  %ir = fmul <4 x float> %ni, %dr
  %ri = fmul <4 x float> %nr, %di
  %real = fadd <4 x float> %rr, %ii
  %imag = fsub <4 x float> %ir, %ri
  %x = fmul <4 x float> %scale, %real
  %y = fmul <4 x float> %scale, %imag
  %x2 = fmul <4 x float> %x, %x
  %y2 = fmul <4 x float> %y, %y
  %r = fadd <4 x float> %x2, %y2
  ret <4 x float> %r
}

define dso_local <4 x float> @pbrt_fresnel_complex4(float %cos_i, <4 x float> %er, <4 x float> %ei) alwaysinline nounwind memory(none) {
entry:
  %ci_s = call float @pbrt_clampf(float %cos_i, float 0.0, float 1.0)
  %ci2_s = fmul float %ci_s, %ci_s
  %s2_s = fsub float 1.0, %ci2_s
  %ci0 = insertelement <4 x float> poison, float %ci_s, i32 0
  %ci = shufflevector <4 x float> %ci0, <4 x float> poison, <4 x i32> zeroinitializer
  %s2_0 = insertelement <4 x float> poison, float %s2_s, i32 0
  %s2 = shufflevector <4 x float> %s2_0, <4 x float> poison, <4 x i32> zeroinitializer
  ; z = 1 - sin^2(theta_i) / eta^2
  %rr = fmul <4 x float> %er, %er
  %ii = fmul <4 x float> %ei, %ei
  %ri = fmul <4 x float> %er, %ei
  %re = fsub <4 x float> %rr, %ii
  %im = fadd <4 x float> %ri, %ri
  %rr2 = fmul <4 x float> %re, %re
  %ii2 = fmul <4 x float> %im, %im
  %norm = fadd <4 x float> %rr2, %ii2
  %scale = fdiv <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %norm
  %nr = fmul <4 x float> %s2, %re
  %ni = fmul <4 x float> %s2, %im
  %add = fmul <4 x float> zeroinitializer, %im
  %sub = fmul <4 x float> zeroinitializer, %re
  %numr = fadd <4 x float> %nr, %add
  %numi = fsub <4 x float> %sub, %ni
  %qr = fmul <4 x float> %scale, %numr
  %qi = fmul <4 x float> %scale, %numi
  %zr = fsub <4 x float> <float 1.0, float 1.0, float 1.0, float 1.0>, %qr
  %zi = fsub <4 x float> zeroinitializer, %qi
  ; Principal square root using abs(z.re) (matches scalar @pbrt_fresnel_complex)
  %zr2 = fmul <4 x float> %zr, %zr
  %zi2 = fmul <4 x float> %zi, %zi
  %m2 = fadd <4 x float> %zr2, %zi2
  %mag = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %m2)
  %abs = call <4 x float> @llvm.fabs.v4f32(<4 x float> %zr)
  %sum = fadd <4 x float> %mag, %abs
  %half = fmul <4 x float> <float 0.5, float 0.5, float 0.5, float 0.5>, %sum
  %t1 = call <4 x float> @llvm.sqrt.v4f32(<4 x float> %half)
  %num = fmul <4 x float> <float 0.5, float 0.5, float 0.5, float 0.5>, %zi
  %t2 = fdiv <4 x float> %num, %t1
  %a = call <4 x float> @llvm.fabs.v4f32(<4 x float> %t2)
  %b = call <4 x float> @llvm.copysign.v4f32(<4 x float> %t1, <4 x float> %zi)
  %pos = fcmp oge <4 x float> %zr, zeroinitializer
  %x = select <4 x i1> %pos, <4 x float> %t1, <4 x float> %a
  %y = select <4 x i1> %pos, <4 x float> %t2, <4 x float> %b
  %zero = fcmp oeq <4 x float> %mag, zeroinitializer
  %tr = select <4 x i1> %zero, <4 x float> zeroinitializer, <4 x float> %x
  %ti = select <4 x i1> %zero, <4 x float> zeroinitializer, <4 x float> %y
  %cr = fmul <4 x float> %er, %ci
  %cis = fmul <4 x float> %ei, %ci
  %pnr = fsub <4 x float> %cr, %tr
  %pni = fsub <4 x float> %cis, %ti
  %pdr = fadd <4 x float> %cr, %tr
  %pdi = fadd <4 x float> %cis, %ti
  %rp = call <4 x float> @complex_ratio_norm4(<4 x float> %pnr, <4 x float> %pni, <4 x float> %pdr, <4 x float> %pdi)
  %ertr = fmul <4 x float> %er, %tr
  %eiti = fmul <4 x float> %ei, %ti
  %erti = fmul <4 x float> %er, %ti
  %eitr = fmul <4 x float> %ei, %tr
  %ectr = fsub <4 x float> %ertr, %eiti
  %ecti = fadd <4 x float> %erti, %eitr
  %snr = fsub <4 x float> %ci, %ectr
  %sni = fsub <4 x float> zeroinitializer, %ecti
  %sdr = fadd <4 x float> %ci, %ectr
  %rs = call <4 x float> @complex_ratio_norm4(<4 x float> %snr, <4 x float> %sni, <4 x float> %sdr, <4 x float> %ecti)
  %total = fadd <4 x float> %rp, %rs
  %r = fmul <4 x float> <float 0.5, float 0.5, float 0.5, float 0.5>, %total
  ret <4 x float> %r
}

; ============================================================================
; Trowbridge-Reitz Microfacet Distribution (GGX) + VNDF Sampling
; ============================================================================

define dso_local float @pbrt_tr_roughness_to_alpha(float %r) nounwind memory(none) {
entry:
  %res = call float @lml_safe_sqrtf(float %r)
  ret float %res
}

; TrowbridgeReitzDistribution::Regularize() (v4/src/pbrt/util/scattering.h:199-205)
define dso_local %struct.TrowbridgeReitz @pbrt_tr_regularize(%struct.TrowbridgeReitz %tr) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %lx = fcmp olt float %ax, f0x3E99999A ; 0.3f
  %ax2 = fmul float %ax, 2.0
  %axc = call float @pbrt_clampf(float %ax2, float f0x3DCCCCCD, float f0x3E99999A) ; [0.1f, 0.3f]
  %ax_r = select i1 %lx, float %axc, float %ax
  %ly = fcmp olt float %ay, f0x3E99999A ; 0.3f
  %ay2 = fmul float %ay, 2.0
  %ayc = call float @pbrt_clampf(float %ay2, float f0x3DCCCCCD, float f0x3E99999A) ; [0.1f, 0.3f]
  %ay_r = select i1 %ly, float %ayc, float %ay
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %ax_r, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %ay_r, 1
  ret %struct.TrowbridgeReitz %t1
}

; Keep v4's polar angles. In FP32 a normalized vector may have z == 1
; and nonzero x or y. Replacing 1 - z*z with x*x + y*y changes the lobe.
define internal { float, float, float } @tr_angles(%struct.Vec3f %w, float %cos2) alwaysinline nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %w, 0
  %y = extractvalue %struct.Vec3f %w, 1
  %s = fsub float 1.0, %cos2
  %sin2 = call float @llvm.maxnum.f32(float 0.0, float %s)
  %tan2 = fdiv float %sin2, %cos2
  %sin = call float @llvm.sqrt.f32(float %sin2)
  %pole = fcmp oeq float %sin, 0.0
  %den = select i1 %pole, float 1.0, float %sin
  %cx = fdiv float %x, %den
  %sy = fdiv float %y, %den
  %c = call float @pbrt_clampf(float %cx, float -1.0, float 1.0)
  %p = call float @pbrt_clampf(float %sy, float -1.0, float 1.0)
  %cos_phi = select i1 %pole, float 1.0, float %c
  %sin_phi = select i1 %pole, float 0.0, float %p
  %a = insertvalue { float, float, float } poison, float %tan2, 0
  %b = insertvalue { float, float, float } %a, float %cos_phi, 1
  %r = insertvalue { float, float, float } %b, float %sin_phi, 2
  ret { float, float, float } %r
}

define dso_local float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %wz = extractvalue %struct.Vec3f %wm, 2
  %c2 = fmul float %wz, %wz
  %c4 = fmul float %c2, %c2
  %grazing = fcmp olt float %c4, f0x24E69595
  %bad_ax = fcmp ule float %ax, 0.0
  %bad_ay = fcmp ule float %ay, 0.0
  %bad_a = or i1 %bad_ax, %bad_ay
  %skip = or i1 %grazing, %bad_a
  br i1 %skip, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %a = call { float, float, float } @tr_angles(%struct.Vec3f %wm, float %c2)
  %tan2 = extractvalue { float, float, float } %a, 0
  %cp = extractvalue { float, float, float } %a, 1
  %sp = extractvalue { float, float, float } %a, 2
  %x = fdiv float %cp, %ax
  %y = fdiv float %sp, %ay
  %x2 = fmul float %x, %x
  %xy.prod = fmul float %y, %y
  %xy = fadd float %xy.prod, %x2
  %t.prod = fmul float %tan2, %xy
  %t = fadd float %t.prod, 1.0
  %t2 = fmul float %t, %t
  %u = fmul float f0x40490FDB, %ax
  %v = fmul float %u, %ay
  %base = fmul float %v, %c4
  %den = fmul float %base, %t2
  %d = fdiv float 1.0, %den
  ret float %d
}

define dso_local float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w) nounwind memory(none) {
entry:
  %wz = extractvalue %struct.Vec3f %w, 2
  %c2 = fmul float %wz, %wz
  %a = call { float, float, float } @tr_angles(%struct.Vec3f %w, float %c2)
  %tan2 = extractvalue { float, float, float } %a, 0
  %inf = fcmp oeq float %tan2, f0x7F800000
  br i1 %inf, label %ret0, label %eval
ret0:
  ret float 0.0
eval:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %cp = extractvalue { float, float, float } %a, 1
  %sp = extractvalue { float, float, float } %a, 2
  %x = fmul float %cp, %ax
  %y = fmul float %sp, %ay
  %x2 = fmul float %x, %x
  %alpha2.prod = fmul float %y, %y
  %alpha2 = fadd float %alpha2.prod, %x2
  %s.prod = fmul float %alpha2, %tan2
  %s = fadd float %s.prod, 1.0
  %sq = call float @llvm.sqrt.f32(float %s)
  %diff = fsub float %sq, 1.0
  %res = fmul float %diff, 0.5
  ret float %res
}

define dso_local float @pbrt_tr_g1(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w) nounwind memory(none) {
entry:
  %lam = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w)
  %den = fadd float 1.0, %lam
  %res = fdiv float 1.0, %den
  ret float %res
}

define dso_local float @pbrt_tr_g(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wi) nounwind memory(none) {
entry:
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wi)
  %s = fadd float 1.0, %lo
  %den = fadd float %s, %li
  %res = fdiv float 1.0, %den
  ret float %res
}

define dso_local float @pbrt_tr_d_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w, %struct.Vec3f %wm) nounwind memory(none) {
entry:
  %wz = extractvalue %struct.Vec3f %w, 2
  %awz = call float @llvm.fabs.f32(float %wz)
  %bad_z = fcmp ule float %awz, 0.0
  br i1 %bad_z, label %ret0, label %compute
ret0:
  ret float 0.0
compute:
  %g1 = call float @pbrt_tr_g1(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w)
  %d = call float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm)
  %dot = call float @pbrt_shading_dot(%struct.Vec3f %w, %struct.Vec3f %wm)
  %adot = call float @llvm.fabs.f32(float %dot)
  %visible = fdiv float %g1, %awz
  %weighted = fmul float %visible, %d
  %res = fmul float %weighted, %adot
  ret float %res
}

; TrowbridgeReitzDistribution::Sample_wm: the projected-disk mapping matters
; for correlated paths; a different VNDF warp changes the path for the same u.
declare %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec2f @pbrt_sample_uniform_disk_polar(%struct.Vec2f) memory(none)

define dso_local %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w, %struct.Vec2f %u) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %wx = extractvalue %struct.Vec3f %w, 0
  %wy = extractvalue %struct.Vec3f %w, 1
  %wz = extractvalue %struct.Vec3f %w, 2
  ; Stretch view vector into hemisphere configuration with wh.z >= 0
  %hx = fmul float %ax, %wx
  %hy = fmul float %ay, %wy
  %wh_raw = call %struct.Vec3f @pbrt_vec3_make(float %hx, float %hy, float %wz)
  %wh0 = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %wh_raw)
  %wh0z = extractvalue %struct.Vec3f %wh0, 2
  %negz = fcmp olt float %wh0z, 0.0
  %nwh0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wh0)
  %wh = select i1 %negz, %struct.Vec3f %nwh0, %struct.Vec3f %wh0
  %whz = extractvalue %struct.Vec3f %wh, 2
  ; Avoid normalizing a near-zero cross product at the pole.
  %tilted = fcmp olt float %whz, f0x3F7FFF58
  br i1 %tilted, label %basis, label %warp
basis:
  %t = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f { float 0.0, float 0.0, float 1.0 }, %struct.Vec3f %wh)
  %unit = call %struct.Vec3f @pbrt_shading_normalize(%struct.Vec3f %t)
  br label %warp
warp:
  %t1 = phi %struct.Vec3f [ %unit, %basis ], [ { float 1.0, float 0.0, float 0.0 }, %entry ]
  %t2 = call %struct.Vec3f @pbrt_vec3_cross(%struct.Vec3f %wh, %struct.Vec3f %t1)
  %p = call %struct.Vec2f @pbrt_sample_uniform_disk_polar(%struct.Vec2f %u)
  %px = extractvalue %struct.Vec2f %p, 0
  %py0 = extractvalue %struct.Vec2f %p, 1
  %px2 = fmul float %px, %px
  %h2 = fsub float 1.0, %px2
  %h = call float @lml_safe_sqrtf(float %h2)
  %opwz = fadd float 1.0, %whz
  %a = fmul float %opwz, 0.5
  %b = fsub float 1.0, %a
  %apy0 = fmul float %a, %py0
  %py.prod = fmul float %b, %h
  %py = fadd float %py.prod, %apy0
  %p2.prod = fmul float %py, %py
  %p2 = fadd float %p2.prod, %px2
  %pz2 = fsub float 1.0, %p2
  %pz = call float @lml_safe_sqrtf(float %pz2)
  %t1x = extractvalue %struct.Vec3f %t1, 0
  %t1y = extractvalue %struct.Vec3f %t1, 1
  %t1z = extractvalue %struct.Vec3f %t1, 2
  %t2x = extractvalue %struct.Vec3f %t2, 0
  %t2y = extractvalue %struct.Vec3f %t2, 1
  %t2z = extractvalue %struct.Vec3f %t2, 2
  %whx = extractvalue %struct.Vec3f %wh, 0
  %why = extractvalue %struct.Vec3f %wh, 1
  %pt1x = fmul float %px, %t1x
  %pt1y = fmul float %px, %t1y
  %pt1z = fmul float %px, %t1z
  %nhx0.prod = fmul float %py, %t2x
  %nhx0 = fadd float %nhx0.prod, %pt1x
  %nhy0.prod = fmul float %py, %t2y
  %nhy0 = fadd float %nhy0.prod, %pt1y
  %nhz0.prod = fmul float %py, %t2z
  %nhz0 = fadd float %nhz0.prod, %pt1z
  %nhx.prod = fmul float %pz, %whx
  %nhx = fadd float %nhx.prod, %nhx0
  %nhy.prod = fmul float %pz, %why
  %nhy = fadd float %nhy.prod, %nhy0
  %nhz.prod = fmul float %pz, %whz
  %nhz = fadd float %nhz.prod, %nhz0
  ; Unstretch back to ellipsoid (wm.z > 0 matching pbrt-v4, with rz*rz rounded separately)
  %fx = fmul float %ax, %nhx
  %fy = fmul float %ay, %nhy
  %fz = call float @pbrt_clampf(float %nhz, float f0x358637BD, float f0x7F800000)
  %fy2 = fmul float %fy, %fy
  %xy2.prod = fmul float %fx, %fx
  %xy2 = fadd float %xy2.prod, %fy2
  %fz2 = fmul float %fz, %fz
  %l2 = fadd float %xy2, %fz2
  %len = call float @llvm.sqrt.f32(float %l2)
  %rx = fdiv float %fx, %len
  %ry = fdiv float %fy, %len
  %rz = fdiv float %fz, %len
  %res = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  ret %struct.Vec3f %res
}

; ============================================================================
; Henyey-Greenstein Phase Function
; ============================================================================

define internal float @hg_one_minus_square(float %g) alwaysinline nounwind memory(none) {
entry:
  %g2 = fmul float %g, %g
  %rounded = fsub float 1.0, %g2
  ret float %rounded
}

define dso_local float @pbrt_hg_p(float %cos_theta, float %g_in) nounwind memory(none) {
entry:
  %g_nan = fcmp uno float %g_in, %g_in
  %g0 = select i1 %g_nan, float 0.0, float %g_in
  %g = call float @pbrt_clampf(float %g0, float f0xBF7D70A4, float f0x3F7D70A4)
  %num = call float @hg_one_minus_square(float %g)
  %n = fmul float f0x3DA2F983, %num
  %one_plus_prod = fmul float %g, %g
  %one_plus = fadd float 1.0, %one_plus_prod
  %twog = fmul float 2.0, %g
  %d_prod = fmul float %twog, %cos_theta
  %d = fadd float %one_plus, %d_prod
  %sq = call float @lml_safe_sqrtf(float %d)
  %d32 = fmul float %d, %sq
  %res = fdiv float %n, %d32
  ret float %res
}

define dso_local float @pbrt_hg_sample(%struct.Vec3f %wo, float %g_in, %struct.Vec2f %u, ptr captures(none) %out_wi) nounwind memory(argmem: write) {
entry:
  %g_nan = fcmp uno float %g_in, %g_in
  %g0 = select i1 %g_nan, float 0.0, float %g_in
  %g = call float @pbrt_clampf(float %g0, float f0xBF7D70A4, float f0x3F7D70A4) ; [-0.99, 0.99]
  %u0_raw = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %u0 = call float @pbrt_clampf(float %u0_raw, float 0.0, float 1.0)
  %ag = call float @llvm.fabs.f32(float %g)
  %iso = fcmp olt float %ag, f0x3A83126F ; 1e-3
  br i1 %iso, label %do_iso, label %do_aniso
do_iso:
  %u02 = fmul float 2.0, %u0
  %ct_i = fsub float 1.0, %u02
  br label %build_dir
do_aniso:
  ; v4 samples the same quantile for a given u, not the complementary 1-u.
  %omg2 = call float @hg_one_minus_square(float %g)
  %twog = fmul float 2.0, %g
  %one_plus_g = fadd float 1.0, %g
  %ntwog = fneg float %twog
  %den_prod = fmul float %ntwog, %u0
  %den = fadd float %one_plus_g, %den_prod
  %sqt = fdiv float %omg2, %den
  %nsqt = fneg float %sqt
  %one_plus_g2_prod = fmul float %g, %g
  %one_plus_g2 = fadd float 1.0, %one_plus_g2_prod
  %num_prod = fmul float %nsqt, %sqt
  %num = fadd float %one_plus_g2, %num_prod
  %scale = fdiv float -1.0, %twog
  %ct_a = fmul float %scale, %num
  br label %build_dir
build_dir:
  %ct_raw = phi float [ %ct_i, %do_iso ], [ %ct_a, %do_aniso ]
  ; SphericalDirection clamps z, but the density uses the sampled angle.
  %pdf = call float @pbrt_hg_p(float %ct_raw, float %g)
  %ct = call float @pbrt_clampf(float %ct_raw, float -1.0, float 1.0)
  %nct = fneg float %ct_raw
  %s2_prod = fmul float %nct, %ct_raw
  %s2 = fadd float 1.0, %s2_prod
  %st = call float @lml_safe_sqrtf(float %s2)
  %phi = fmul float f0x40C90FDB, %u1
  %sincos = call {float, float} @lml_sampling_sincosf(float %phi)
  %sp = extractvalue {float, float} %sincos, 0
  %cp = extractvalue {float, float} %sincos, 1
  %lx = fmul float %st, %cp
  %ly = fmul float %st, %sp

  ; CPU Frame::FromZ and FromLocal: round the axial term separately.
  %x = extractvalue %struct.Vec3f %wo, 0
  %y = extractvalue %struct.Vec3f %wo, 1
  %z = extractvalue %struct.Vec3f %wo, 2
  %sign = call float @llvm.copysign.f32(float 1.0, float %z)
  %sz = fadd float %sign, %z
  %a = fdiv float -1.0, %sz
  %xy = fmul float %x, %y
  %b = fmul float %xy, %a
  %sx = fmul float %sign, %x
  %sxx = fmul float %sx, %x
  %y2 = fmul float %y, %y
  %xx_prod = fmul float %sxx, %a
  %xx = fadd float 1.0, %xx_prod
  %yy_prod = fmul float %y2, %a
  %yy = fadd float %sign, %yy_prod
  %sb = fmul float %sign, %b
  %nsx = fneg float %sx
  %ny = fneg float %y
  %tx = fmul float %lx, %xx
  %ty = fmul float %lx, %sb
  %tz = fmul float %lx, %nsx
  %bx_prod = fmul float %ly, %b
  %bx = fadd float %tx, %bx_prod
  %by_prod = fmul float %ly, %yy
  %by = fadd float %ty, %by_prod
  %bz_prod = fmul float %ly, %ny
  %bz = fadd float %tz, %bz_prod
  %zx = fmul float %ct, %x
  %zy = fmul float %ct, %y
  %zz = fmul float %ct, %z
  %rx = fadd float %bx, %zx
  %ry = fadd float %by, %zy
  %rz = fadd float %bz, %zz
  %wi = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rz)
  store %struct.Vec3f %wi, ptr %out_wi, align 4
  ret float %pdf
}
