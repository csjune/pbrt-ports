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
declare float @llvm.copysign.f32(float, float)
declare <4 x float> @llvm.copysign.v4f32(<4 x float>, <4 x float>)
declare float @llvm.fmuladd.f32(float, float, float)
declare <4 x float> @llvm.fmuladd.v4f32(<4 x float>, <4 x float>, <4 x float>)
declare float @llvm.floor.f32(float)
declare float @llvm.roundeven.f32(float)
declare float @llvm.maxnum.f32(float, float)
declare float @pbrt_clampf(float, float, float) memory(none)
declare float @lml_lerpf(float, float, float) memory(none)
declare float @lml_safe_sqrtf(float) memory(none)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float) memory(none)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f) memory(none)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f) memory(none)
declare %struct.Vec2f @pbrt_sample_uniform_disk_polar(%struct.Vec2f) memory(none)
declare %struct.Frame @pbrt_frame_from_z(%struct.Vec3f) memory(none)
declare %struct.Vec3f @pbrt_frame_from_local(%struct.Frame, %struct.Vec3f) memory(none)

; ============================================================================
; Fast Zero-CRT Transcendentals (Branchless Cephes SinCos, Estrin Log)
; ============================================================================

; Branchless f32 Cephes minimax sincos(x) with 3-term Cody-Waite range reduction (< 1 ULP).
; Returns { sin(x), cos(x) }.
define dso_local { float, float } @pbrt_fast_sincosf(float %x) alwaysinline nounwind memory(none) {
entry:
  %ax = call float @llvm.fabs.f32(float %x)
  %in_rng = fcmp olt float %ax, 0x41D0000000000000 ; 2^30 (guards NaN/Inf/huge before fptosi)
  %xs = select i1 %in_rng, float %x, float 0.0
  %t4 = fmul contract nsz float %xs, 0x3FE45F3060000000 ; 2 / pi
  %qf = call float @llvm.roundeven.f32(float %t4)
  %qi = fptosi float %qf to i32
  ; 3-term Cody-Waite reduction: r = xs - qf * (DP1 + DP2 + DP3)
  %r0 = call contract nsz float @llvm.fmuladd.f32(float %qf, float 0xBFF9200000000000, float %xs)
  %r1 = call contract nsz float @llvm.fmuladd.f32(float %qf, float 0xBF3FB40000000000, float %r0)
  %r = call contract nsz float @llvm.fmuladd.f32(float %qf, float 0xBE74442D20000000, float %r1)
  %r2 = fmul contract nsz float %r, %r
  %r3 = fmul contract nsz float %r, %r2
  %sp0 = call contract nsz float @llvm.fmuladd.f32(float %r2, float 0xBF29943F20000000, float 0x3F811073C0000000)
  %sp1 = call contract nsz float @llvm.fmuladd.f32(float %r2, float %sp0, float 0xBFC5555460000000)
  %sin_r = call contract nsz float @llvm.fmuladd.f32(float %r3, float %sp1, float %r)
  %cp0 = call contract nsz float @llvm.fmuladd.f32(float %r2, float 0x3EF99EB9C0000000, float 0xBF56C0C340000000)
  %cp1 = call contract nsz float @llvm.fmuladd.f32(float %r2, float %cp0, float 0x3FA55554A0000000)
  %cp2 = call contract nsz float @llvm.fmuladd.f32(float %r2, float %cp1, float -0.5)
  %cos_r = call contract nsz float @llvm.fmuladd.f32(float %r2, float %cp2, float 1.0)
  %q = and i32 %qi, 3
  %q_b0 = and i32 %q, 1
  %swap = icmp ne i32 %q_b0, 0
  %s_abs = select i1 %swap, float %cos_r, float %sin_r
  %c_abs = select i1 %swap, float %sin_r, float %cos_r
  %q_b1 = and i32 %q, 2
  %s_neg = icmp ne i32 %q_b1, 0
  %ns_abs = fneg contract nsz float %s_abs
  %sp = select i1 %s_neg, float %ns_abs, float %s_abs
  %qp1 = add i32 %q, 1
  %qp1_b1 = and i32 %qp1, 2
  %c_neg = icmp ne i32 %qp1_b1, 0
  %nc_abs = fneg contract nsz float %c_abs
  %cp = select i1 %c_neg, float %nc_abs, float %c_abs
  %res0 = insertvalue { float, float } poison, float %sp, 0
  %res1 = insertvalue { float, float } %res0, float %cp, 1
  ret { float, float } %res1
}

; Fast branchless positive-input f32 natural log (deg-7 Estrin polynomial, max abs err <= 2.7e-6).
define dso_local float @pbrt_fast_logf(float %x) alwaysinline nounwind memory(none) {
entry:
  %bits = bitcast float %x to i32
  %exp_u = lshr i32 %bits, 23
  %e0 = sub nsw i32 %exp_u, 127
  %mant = and i32 %bits, 8388607
  %mb0 = or disjoint i32 %mant, 1065353216
  %ge_sq2 = icmp uge i32 %mb0, 1068827891
  %e1 = add nsw i32 %e0, 1
  %e = select i1 %ge_sq2, i32 %e1, i32 %e0
  %mb1 = sub i32 %mb0, 8388608
  %mb = select i1 %ge_sq2, i32 %mb1, i32 %mb0
  %m = bitcast i32 %mb to float
  %f = fsub contract nsz float %m, 1.0
  %f2 = fmul contract nsz float %f, %f
  %f4 = fmul contract nsz float %f2, %f2
  %q01 = call contract nsz float @llvm.fmuladd.f32(float 0xBFCFF0CF20000000, float %f, float 0x3FD5550140000000)
  %q23 = call contract nsz float @llvm.fmuladd.f32(float 0xBFC775FB60000000, float %f, float 0x3FC9D83960000000)
  %q03 = call contract nsz float @llvm.fmuladd.f32(float %q23, float %f2, float %q01)
  %q = call contract nsz float @llvm.fmuladd.f32(float 0x3FC090A5A0000000, float %f4, float %q03)
  %fq = call contract nsz float @llvm.fmuladd.f32(float %f, float %q, float -0.5)
  %lm = call contract nsz float @llvm.fmuladd.f32(float %f2, float %fq, float %f)
  %ef = sitofp i32 %e to float
  %poly = call contract nsz float @llvm.fmuladd.f32(float %ef, float 0x3FE62E4300000000, float %lm)
  %pos = fcmp ogt float %x, 0.0
  %res = select i1 %pos, float %poly, float 0xFFF0000000000000
  ret float %res
}

; ============================================================================
; Reflect, Refract, FrDielectric, FrComplex
; ============================================================================

define dso_local %struct.Vec3f @pbrt_reflect(%struct.Vec3f %wo, %struct.Vec3f %n) nounwind memory(none) {
entry:
  %d = call float @pbrt_vec3_dot(%struct.Vec3f %wo, %struct.Vec3f %n)
  %d2 = fmul contract nsz float 2.0, %d
  %ns = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n, float %d2)
  %res = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %ns, %struct.Vec3f %wo)
  ret %struct.Vec3f %res
}

define dso_local i32 @pbrt_refract(%struct.Vec3f %wi, %struct.Vec3f %n_in, float %eta_in, ptr captures(none) %out_etap, ptr captures(none) %out_wt) nounwind memory(argmem: write) {
entry:
  %ci0 = call float @pbrt_vec3_dot(%struct.Vec3f %n_in, %struct.Vec3f %wi)
  %lt0 = fcmp olt float %ci0, 0.0
  %inv_e = fdiv contract nsz float 1.0, %eta_in
  %nci = fneg contract nsz float %ci0
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n_in)
  %eta = select i1 %lt0, float %inv_e, float %eta_in
  %ci = select i1 %lt0, float %nci, float %ci0
  %n = select i1 %lt0, %struct.Vec3f %nn, %struct.Vec3f %n_in
  %ci2 = fmul contract nsz float %ci, %ci
  %s2i = fsub contract nsz float 1.0, %ci2
  %s2i_c = call float @pbrt_clampf(float %s2i, float 0.0, float 1.0)
  %eta2 = fmul contract nsz float %eta, %eta
  %s2t = fdiv contract nsz float %s2i_c, %eta2
  %tir = fcmp oge float %s2t, 1.0
  br i1 %tir, label %ret0, label %ok
ret0:
  ret i32 0
ok:
  %c2t = fsub contract nsz float 1.0, %s2t
  %ct = call float @lml_safe_sqrtf(float %c2t)
  %inv_eta = fdiv contract nsz float 1.0, %eta
  %neg_inv = fneg contract nsz float %inv_eta
  %t1 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %wi, float %neg_inv)
  %ci_over_e = fmul contract nsz float %ci, %inv_eta
  %nf = fsub contract nsz float %ci_over_e, %ct
  %t2 = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %n, float %nf)
  %wt = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %t1, %struct.Vec3f %t2)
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
  %inv_e = fdiv contract nsz float 1.0, %eta_in
  %nci = fneg contract nsz float %ci0
  %eta = select i1 %lt0, float %inv_e, float %eta_in
  %inv_eta = select i1 %lt0, float %eta_in, float %inv_e
  %ci = select i1 %lt0, float %nci, float %ci0
  %ci2 = fmul contract nsz float %ci, %ci
  %s2i = fsub contract nsz float 1.0, %ci2
  %inv_eta2 = fmul contract nsz float %inv_eta, %inv_eta
  %s2t = fmul contract nsz float %s2i, %inv_eta2
  %tir = fcmp oge float %s2t, 1.0
  br i1 %tir, label %ret1, label %compute
ret1:
  ret float 1.0
compute:
  %c2t = fsub contract nsz float 1.0, %s2t
  %ct = call float @lml_safe_sqrtf(float %c2t)
  %eci = fmul contract nsz float %eta, %ci
  %ect = fmul contract nsz float %eta, %ct
  %rp_n = fsub contract nsz float %eci, %ct
  %rp_d = fadd contract nsz float %eci, %ct
  %rs_n = fsub contract nsz float %ci, %ect
  %rs_d = fadd contract nsz float %ci, %ect
  ; Combine r_parl^2 + r_perp^2 into a single fdiv
  %rn0 = fmul contract nsz float %rp_n, %rs_d
  %rn1 = fmul contract nsz float %rs_n, %rp_d
  %pd = fmul contract nsz float %rp_d, %rs_d
  %rn0_2 = fmul contract nsz float %rn0, %rn0
  %num = call contract nsz float @llvm.fmuladd.f32(float %rn1, float %rn1, float %rn0_2)
  %pd2 = fmul contract nsz float %pd, %pd
  %den = fmul contract nsz float 2.0, %pd2
  %res = fdiv contract nsz float %num, %den
  ret float %res
}

; Exact complex Fresnel reflectance for conductors: eta = (eta_r + i*eta_i)
define dso_local float @pbrt_fresnel_complex(float %ci_in, float %er, float %ei) nounwind memory(none) {
entry:
  %ci = call float @pbrt_clampf(float %ci_in, float 0.0, float 1.0)
  %ci2 = fmul contract nsz float %ci, %ci
  %s2i = fsub contract nsz float 1.0, %ci2
  ; eta^2 - sin^2(theta_i) = (er^2 - ei^2 - s2i) + i*(2*er*ei)
  %er2 = fmul contract nsz float %er, %er
  %ei2 = fmul contract nsz float %ei, %ei
  %sr = fsub contract nsz float %er2, %ei2
  %tr = fsub contract nsz float %sr, %s2i
  %ti0 = fmul contract nsz float 2.0, %er
  %ti = fmul contract nsz float %ti0, %ei
  ; Complex sqrt(tr + i*ti): |z| = sqrt(tr^2 + ti^2), a = sqrt(0.5*(|z|+tr)), b = sqrt(0.5*(|z|-tr))
  %tr2 = fmul contract nsz float %tr, %tr
  %norm2 = call contract nsz float @llvm.fmuladd.f32(float %ti, float %ti, float %tr2)
  %norm = call contract nsz float @llvm.sqrt.f32(float %norm2)
  %ap = fadd contract nsz float %norm, %tr
  %am = fsub contract nsz float %norm, %tr
  %ah = fmul contract nsz float 0.5, %ap
  %bh = fmul contract nsz float 0.5, %am
  ; z = eta * cos(theta_t) = sqrt(eta^2 - sin^2(theta_i)) = ct_r + i * ct_i
  %z_r = call float @lml_safe_sqrtf(float %ah)
  %z_i_m = call float @lml_safe_sqrtf(float %bh)
  %z_i = call float @llvm.copysign.f32(float %z_i_m, float %ti)
  ; r_parl = (eta^2 * ci - z) / (eta^2 * ci + z)
  %e2ci_r = fmul contract nsz float %sr, %ci
  %e2ci_i = fmul contract nsz float %ti, %ci
  %pn_r = fsub contract nsz float %e2ci_r, %z_r
  %pn_i = fsub contract nsz float %e2ci_i, %z_i
  %pd_r = fadd contract nsz float %e2ci_r, %z_r
  %pd_i = fadd contract nsz float %e2ci_i, %z_i
  %pn2 = fmul contract nsz float %pn_r, %pn_r
  %pn2b = call contract nsz float @llvm.fmuladd.f32(float %pn_i, float %pn_i, float %pn2)
  %pd2 = fmul contract nsz float %pd_r, %pd_r
  %pd2b = call contract nsz float @llvm.fmuladd.f32(float %pd_i, float %pd_i, float %pd2)
  %Rp = fdiv contract nsz float %pn2b, %pd2b
  ; r_perp = (ci - z) / (ci + z)
  %sn_r = fsub contract nsz float %ci, %z_r
  %sn_i = fneg contract nsz float %z_i
  %sd_r = fadd contract nsz float %ci, %z_r
  %sn2 = fmul contract nsz float %sn_r, %sn_r
  %sn2b = call contract nsz float @llvm.fmuladd.f32(float %sn_i, float %sn_i, float %sn2)
  %sd2 = fmul contract nsz float %sd_r, %sd_r
  %sd2b = call contract nsz float @llvm.fmuladd.f32(float %z_i, float %z_i, float %sd2)
  %Rs = fdiv contract nsz float %sn2b, %sd2b
  %sum = fadd contract nsz float %Rp, %Rs
  %res = fmul contract nsz float 0.5, %sum
  ret float %res
}

; 4-wide SIMD complex Fresnel reflectance for conductors: 3 vsqrtps + 2 independent vdivps
define dso_local <4 x float> @pbrt_fresnel_complex4(float %cos_i, <4 x float> %eta, <4 x float> %k) alwaysinline nounwind memory(none) {
entry:
  %ci = call float @pbrt_clampf(float %cos_i, float 0.0, float 1.0)
  %ci2 = fmul contract nsz float %ci, %ci
  %s2i = fsub contract nsz float 1.0, %ci2
  %vci0 = insertelement <4 x float> poison, float %ci, i32 0
  %vci = shufflevector <4 x float> %vci0, <4 x float> poison, <4 x i32> zeroinitializer
  %vs2i0 = insertelement <4 x float> poison, float %s2i, i32 0
  %vs2i = shufflevector <4 x float> %vs2i0, <4 x float> poison, <4 x i32> zeroinitializer
  %er2 = fmul contract nsz <4 x float> %eta, %eta
  %ei2 = fmul contract nsz <4 x float> %k, %k
  %sr = fsub contract nsz <4 x float> %er2, %ei2
  %tr = fsub contract nsz <4 x float> %sr, %vs2i
  %ti0 = fmul contract nsz <4 x float> <float 2.0, float 2.0, float 2.0, float 2.0>, %eta
  %ti = fmul contract nsz <4 x float> %ti0, %k
  %tr2 = fmul contract nsz <4 x float> %tr, %tr
  %norm2 = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %ti, <4 x float> %ti, <4 x float> %tr2)
  %norm = call contract nsz <4 x float> @llvm.sqrt.v4f32(<4 x float> %norm2)
  %ap = fadd contract nsz <4 x float> %norm, %tr
  %am = fsub contract nsz <4 x float> %norm, %tr
  %ah0 = fmul contract nsz <4 x float> <float 0.5, float 0.5, float 0.5, float 0.5>, %ap
  %bh0 = fmul contract nsz <4 x float> <float 0.5, float 0.5, float 0.5, float 0.5>, %am
  %ah_gt = fcmp ogt <4 x float> %ah0, zeroinitializer
  %ah = select <4 x i1> %ah_gt, <4 x float> %ah0, <4 x float> zeroinitializer
  %bh_gt = fcmp ogt <4 x float> %bh0, zeroinitializer
  %bh = select <4 x i1> %bh_gt, <4 x float> %bh0, <4 x float> zeroinitializer
  %z_r = call contract nsz <4 x float> @llvm.sqrt.v4f32(<4 x float> %ah)
  %z_i_m = call contract nsz <4 x float> @llvm.sqrt.v4f32(<4 x float> %bh)
  %z_i = call <4 x float> @llvm.copysign.v4f32(<4 x float> %z_i_m, <4 x float> %ti)
  %e2ci_r = fmul contract nsz <4 x float> %sr, %vci
  %e2ci_i = fmul contract nsz <4 x float> %ti, %vci
  %pn_r = fsub contract nsz <4 x float> %e2ci_r, %z_r
  %pn_i = fsub contract nsz <4 x float> %e2ci_i, %z_i
  %pd_r = fadd contract nsz <4 x float> %e2ci_r, %z_r
  %pd_i = fadd contract nsz <4 x float> %e2ci_i, %z_i
  %pn2 = fmul contract nsz <4 x float> %pn_r, %pn_r
  %pn2b = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %pn_i, <4 x float> %pn_i, <4 x float> %pn2)
  %pd2 = fmul contract nsz <4 x float> %pd_r, %pd_r
  %pd2b = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %pd_i, <4 x float> %pd_i, <4 x float> %pd2)
  %Rp = fdiv contract nsz <4 x float> %pn2b, %pd2b
  %sn_r = fsub contract nsz <4 x float> %vci, %z_r
  %sd_r = fadd contract nsz <4 x float> %vci, %z_r
  %zi2 = fmul contract nsz <4 x float> %z_i, %z_i
  %sn2b = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %sn_r, <4 x float> %sn_r, <4 x float> %zi2)
  %sd2b = call contract nsz <4 x float> @llvm.fmuladd.v4f32(<4 x float> %sd_r, <4 x float> %sd_r, <4 x float> %zi2)
  %Rs = fdiv contract nsz <4 x float> %sn2b, %sd2b
  %sum = fadd contract nsz <4 x float> %Rp, %Rs
  %res = fmul contract nsz <4 x float> <float 0.5, float 0.5, float 0.5, float 0.5>, %sum
  ret <4 x float> %res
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
  %lx = fcmp olt float %ax, 0x3FD3333340000000 ; 0.3f
  %ax2 = fmul float %ax, 2.0
  %axc = call float @pbrt_clampf(float %ax2, float 0x3FB99999A0000000, float 0x3FD3333340000000) ; [0.1f, 0.3f]
  %ax_r = select i1 %lx, float %axc, float %ax
  %ly = fcmp olt float %ay, 0x3FD3333340000000 ; 0.3f
  %ay2 = fmul float %ay, 2.0
  %ayc = call float @pbrt_clampf(float %ay2, float 0x3FB99999A0000000, float 0x3FD3333340000000) ; [0.1f, 0.3f]
  %ay_r = select i1 %ly, float %ayc, float %ay
  %t0 = insertvalue %struct.TrowbridgeReitz undef, float %ax_r, 0
  %t1 = insertvalue %struct.TrowbridgeReitz %t0, float %ay_r, 1
  ret %struct.TrowbridgeReitz %t1
}

; Exact algebraic cancellation:
;   Anisotropic: D(wm) = 1 / (pi * ax * ay * ((wx/ax)^2 + (wy/ay)^2 + wz^2)^2)
;   Isotropic (ax == ay): D(wm) = a^2 / (pi * (wx^2 + wy^2 + a^2 * wz^2)^2) (1 fdiv instead of 3!)
define dso_local float @pbrt_tr_d(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wm) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %bad_ax = fcmp ule float %ax, 0.0
  %bad_ay = fcmp ule float %ay, 0.0
  %bad_a = or i1 %bad_ax, %bad_ay
  br i1 %bad_a, label %ret0, label %chk_c2
chk_c2:
  %wx = extractvalue %struct.Vec3f %wm, 0
  %wy = extractvalue %struct.Vec3f %wm, 1
  %wz = extractvalue %struct.Vec3f %wm, 2
  %c2 = fmul contract nsz float %wz, %wz
  %z_c2 = fcmp ule float %c2, 0.0
  br i1 %z_c2, label %ret0, label %chk_iso
ret0:
  ret float 0.0
chk_iso:
  %is_iso = fcmp oeq float %ax, %ay
  br i1 %is_iso, label %eval_iso, label %eval_aniso
eval_iso:
  %a2 = fmul contract nsz float %ax, %ax
  %wx2 = fmul contract nsz float %wx, %wx
  %xy2 = call contract nsz float @llvm.fmuladd.f32(float %wy, float %wy, float %wx2)
  %t = call contract nsz float @llvm.fmuladd.f32(float %a2, float %c2, float %xy2)
  %t2 = fmul contract nsz float %t, %t
  %den_i = fmul contract nsz float 0x400921FB60000000, %t2 ; pi * t^2
  %bad_di = fcmp ule float %den_i, 0.0
  %qi = fdiv contract nsz float %a2, %den_i
  %res_i = select i1 %bad_di, float 0.0, float %qi
  ret float %res_i
eval_aniso:
  %x_a = fdiv contract nsz float %wx, %ax
  %y_a = fdiv contract nsz float %wy, %ay
  %e0 = call contract nsz float @llvm.fmuladd.f32(float %x_a, float %x_a, float %c2)
  %e = call contract nsz float @llvm.fmuladd.f32(float %y_a, float %y_a, float %e0)
  %e2 = fmul contract nsz float %e, %e
  %a_xy = fmul contract nsz float %ax, %ay
  %den0 = fmul contract nsz float 0x400921FB60000000, %a_xy ; pi * ax * ay
  %den = fmul contract nsz float %den0, %e2
  %bad_den = fcmp ule float %den, 0.0
  %q = fdiv contract nsz float 1.0, %den
  %res = select i1 %bad_den, float 0.0, float %q
  ret float %res
}

define dso_local float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %wx = extractvalue %struct.Vec3f %w, 0
  %wy = extractvalue %struct.Vec3f %w, 1
  %wz = extractvalue %struct.Vec3f %w, 2
  %c2 = fmul contract nsz float %wz, %wz
  %z_c2 = fcmp ule float %c2, 0.0
  br i1 %z_c2, label %ret0, label %chk_iso
ret0:
  ret float 0.0
chk_iso:
  %is_iso = fcmp oeq float %ax, %ay
  br i1 %is_iso, label %iso_num, label %aniso_num
iso_num:
  %a2 = fmul contract nsz float %ax, %ax
  %wx2 = fmul contract nsz float %wx, %wx
  %xy2 = call contract nsz float @llvm.fmuladd.f32(float %wy, float %wy, float %wx2)
  %num_i = fmul contract nsz float %a2, %xy2
  br label %finish
aniso_num:
  %xax = fmul contract nsz float %wx, %ax
  %yay = fmul contract nsz float %wy, %ay
  %a2x = fmul contract nsz float %xax, %xax
  %num_a = call contract nsz float @llvm.fmuladd.f32(float %yay, float %yay, float %a2x)
  br label %finish
finish:
  ; (sqrt(c2 + num) - |wz|) / (2 * |wz|) avoids div-before-sqrt latency & grazing overflow
  %num = phi float [ %num_i, %iso_num ], [ %num_a, %aniso_num ]
  %sum_sq = fadd contract nsz float %c2, %num
  %sq = call contract nsz float @llvm.sqrt.f32(float %sum_sq)
  %awz = call float @llvm.fabs.f32(float %wz)
  %diff = fsub contract nsz float %sq, %awz
  %den2 = fmul contract nsz float 2.0, %awz
  %res = fdiv contract nsz float %diff, %den2
  ret float %res
}

define dso_local float @pbrt_tr_g1(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w) nounwind memory(none) {
entry:
  %lam = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w)
  %den = fadd contract nsz float 1.0, %lam
  %res = fdiv contract nsz float 1.0, %den
  ret float %res
}

define dso_local float @pbrt_tr_g(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo, %struct.Vec3f %wi) nounwind memory(none) {
entry:
  %lo = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wo)
  %li = call float @pbrt_tr_lambda(%struct.TrowbridgeReitz %tr, %struct.Vec3f %wi)
  %s = fadd contract nsz float %lo, %li
  %den = fadd contract nsz float 1.0, %s
  %res = fdiv contract nsz float 1.0, %den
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
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %w, %struct.Vec3f %wm)
  %adot = call float @llvm.fabs.f32(float %dot)
  %num0 = fmul contract nsz float %g1, %d
  %num = fmul contract nsz float %num0, %adot
  %res = fdiv contract nsz float %num, %awz
  ret float %res
}

; Dupuy & Benyoub (HPG 2023) Spherical-Cap GGX VNDF Sampling
; Exact GGX VNDF distribution with zero orthonormal basis (T1, T2) and only one sqrt + sincos!
define dso_local %struct.Vec3f @pbrt_tr_sample_wm(%struct.TrowbridgeReitz %tr, %struct.Vec3f %w, %struct.Vec2f %u) nounwind memory(none) {
entry:
  %ax = extractvalue %struct.TrowbridgeReitz %tr, 0
  %ay = extractvalue %struct.TrowbridgeReitz %tr, 1
  %wx = extractvalue %struct.Vec3f %w, 0
  %wy = extractvalue %struct.Vec3f %w, 1
  %wz = extractvalue %struct.Vec3f %w, 2
  %awz = call float @llvm.fabs.f32(float %wz)
  %bad_z = fcmp ule float %awz, 0.0
  br i1 %bad_z, label %ret_up, label %do_sample
ret_up:
  %up = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  ret %struct.Vec3f %up
do_sample:
  ; Stretch view vector into hemisphere configuration with wh.z >= 0
  %hx = fmul contract nsz float %ax, %wx
  %hy = fmul contract nsz float %ay, %wy
  %wh_raw = call %struct.Vec3f @pbrt_vec3_make(float %hx, float %hy, float %wz)
  %wh0 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wh_raw)
  %wh0z = extractvalue %struct.Vec3f %wh0, 2
  %negz = fcmp olt float %wh0z, 0.0
  %nwh0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wh0)
  %wh = select i1 %negz, %struct.Vec3f %nwh0, %struct.Vec3f %wh0
  %whx = extractvalue %struct.Vec3f %wh, 0
  %why = extractvalue %struct.Vec3f %wh, 1
  %whz = extractvalue %struct.Vec3f %wh, 2
  ; Sample spherical cap z in [-wh.z, 1] uniformly
  %u0 = extractvalue %struct.Vec2f %u, 0
  %u1_raw = extractvalue %struct.Vec2f %u, 1
  %u1 = call float @pbrt_clampf(float %u1_raw, float 0.0, float 1.0)
  %phi = fmul contract nsz float 0x401921FB60000000, %u0 ; 2*pi * u0
  %sc_phi = call { float, float } @pbrt_fast_sincosf(float %phi)
  %sp = extractvalue { float, float } %sc_phi, 0
  %cp = extractvalue { float, float } %sc_phi, 1
  %omu1 = fsub contract nsz float 1.0, %u1
  %opwz = fadd contract nsz float 1.0, %whz
  %nwhz = fneg contract nsz float %whz
  %z = call contract nsz float @llvm.fmuladd.f32(float %omu1, float %opwz, float %nwhz)
  %z2 = fmul contract nsz float %z, %z
  %omz2 = fsub contract nsz float 1.0, %z2
  %sin_th = call float @lml_safe_sqrtf(float %omz2)
  %cx = fmul contract nsz float %sin_th, %cp
  %cy = fmul contract nsz float %sin_th, %sp
  ; Halfway normal in hemisphere: h = c + wh (guaranteed h.z >= 0)
  %nhx = fadd contract nsz float %cx, %whx
  %nhy = fadd contract nsz float %cy, %why
  %nhz = fadd contract nsz float %z, %whz
  ; Unstretch back to ellipsoid (wm.z > 0 matching pbrt-v4)
  %fx = fmul contract nsz float %ax, %nhx
  %fy = fmul contract nsz float %ay, %nhy
  %fz_c = call float @pbrt_clampf(float %nhz, float 0x3EB0C6F7A0000000, float 0x7FF0000000000000)
  %wm_raw = call %struct.Vec3f @pbrt_vec3_make(float %fx, float %fy, float %fz_c)
  %res = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wm_raw)
  ret %struct.Vec3f %res
}

; ============================================================================
; Henyey-Greenstein Phase Function
; ============================================================================

define dso_local float @pbrt_hg_p(float %cos_theta, float %g_in) nounwind memory(none) {
entry:
  %g_nan = fcmp uno float %g_in, %g_in
  %g0 = select i1 %g_nan, float 0.0, float %g_in
  %g = call float @pbrt_clampf(float %g0, float 0xBFEFAE1480000000, float 0x3FEFAE1480000000) ; [-0.99, 0.99]
  %ct = call float @pbrt_clampf(float %cos_theta, float -1.0, float 1.0)
  %g2 = fmul contract nsz float %g, %g
  %num = fsub contract nsz float 1.0, %g2
  ; Cancellation-free 1 + g^2 + 2*g*ct = (1 - |g|)^2 + 2*|g|*(1 + sign(g)*ct)
  %ag = call float @llvm.fabs.f32(float %g)
  %om = fsub contract nsz float 1.0, %ag
  %om2 = fmul contract nsz float %om, %om
  %g_neg = fcmp olt float %g, 0.0
  %nct = fneg contract nsz float %ct
  %sct = select i1 %g_neg, float %nct, float %ct
  %op_sct = fadd contract nsz float 1.0, %sct
  %ag2 = fmul contract nsz float 2.0, %ag
  %d1 = call contract nsz float @llvm.fmuladd.f32(float %ag2, float %op_sct, float %om2)
  %dc = call float @pbrt_clampf(float %d1, float 0x3D71979980000000, float 0x7FF0000000000000) ; [1e-12, +Inf]
  %sq = call contract nsz float @llvm.sqrt.f32(float %dc)
  %d32 = fmul contract nsz float %dc, %sq
  %q = fdiv contract nsz float %num, %d32
  %res = fmul contract nsz float 0x3FB45F3060000000, %q ; Inv4Pi * ...
  ret float %res
}

define dso_local float @pbrt_hg_sample(%struct.Vec3f %wo, float %g_in, %struct.Vec2f %u, ptr captures(none) %out_wi) nounwind memory(argmem: write) {
entry:
  %g_nan = fcmp uno float %g_in, %g_in
  %g0 = select i1 %g_nan, float 0.0, float %g_in
  %g = call float @pbrt_clampf(float %g0, float 0xBFEFAE1480000000, float 0x3FEFAE1480000000) ; [-0.99, 0.99]
  %u0_raw = extractvalue %struct.Vec2f %u, 0
  %u1 = extractvalue %struct.Vec2f %u, 1
  %u0 = call float @pbrt_clampf(float %u0_raw, float 0.0, float 1.0)
  %ag = call float @llvm.fabs.f32(float %g)
  %iso = fcmp olt float %ag, 0x3F50624DE0000000 ; 1e-3
  br i1 %iso, label %do_iso, label %do_aniso
do_iso:
  %u02 = fmul contract nsz float 2.0, %u0
  %ct_i = fsub contract nsz float 1.0, %u02
  br label %build_dir
do_aniso:
  %g2 = fmul contract nsz float %g, %g
  %omg2 = fsub contract nsz float 1.0, %g2
  %u2 = fmul contract nsz float 2.0, %u0
  %u2m1 = fsub contract nsz float %u2, 1.0
  %den = call contract nsz float @llvm.fmuladd.f32(float %g, float %u2m1, float 1.0)
  %sqt = fdiv contract nsz float %omg2, %den
  %sqt_c = call float @llvm.maxnum.f32(float %sqt, float 0x3EB0C6F7A0000000) ; >= 1e-6
  %sqt2 = fmul contract nsz float %sqt, %sqt
  %num = fsub contract nsz float 1.0, %sqt2
  %num2 = fadd contract nsz float %num, %g2
  %g2_d = fmul contract nsz float 2.0, %g
  %ct_a0 = fdiv contract nsz float %num2, %g2_d
  %ct_a = fneg contract nsz float %ct_a0
  ; Exact zero-sqrt HG PDF: 1 + g^2 + 2*g*ct == sqt^2 => pdf = Inv4Pi * (1 - g^2) / sqt^3
  %sqt3 = fmul contract nsz float %sqt2, %sqt_c
  %q_pdf = fdiv contract nsz float %omg2, %sqt3
  %pdf_a = fmul contract nsz float 0x3FB45F3060000000, %q_pdf ; Inv4Pi * ...
  br label %build_dir
build_dir:
  %ct_raw = phi float [ %ct_i, %do_iso ], [ %ct_a, %do_aniso ]
  %pdf = phi float [ 0x3FB45F3060000000, %do_iso ], [ %pdf_a, %do_aniso ]
  %ct = call float @pbrt_clampf(float %ct_raw, float -1.0, float 1.0)
  %ct2 = fmul contract nsz float %ct, %ct
  %s2 = fsub contract nsz float 1.0, %ct2
  %st = call float @lml_safe_sqrtf(float %s2)
  ; Inline branchless f32 Cephes minimax sincos(2*pi*u1) (< 1 ULP error, zero double calls)
  %u1_fl = call float @llvm.floor.f32(float %u1)
  %u1_f = fsub contract nsz float %u1, %u1_fl
  %u1_ge0 = fcmp oge float %u1_f, 0.0
  %u1_le1 = fcmp ole float %u1_f, 1.0
  %u1_ok = and i1 %u1_ge0, %u1_le1
  %u1_s = select i1 %u1_ok, float %u1_f, float 0.0
  %t4 = fmul contract nsz float %u1_s, 4.0
  %qf = call float @llvm.roundeven.f32(float %t4)
  %qi = fptosi float %qf to i32
  %dt = fsub contract nsz float %t4, %qf
  %r = fmul contract nsz float %dt, 0x3FF921FB60000000 ; pi / 2
  %r2 = fmul contract nsz float %r, %r
  %r3 = fmul contract nsz float %r, %r2
  %sp0 = call contract nsz float @llvm.fmuladd.f32(float %r2, float 0xBF29943F20000000, float 0x3F811073C0000000)
  %sp1 = call contract nsz float @llvm.fmuladd.f32(float %r2, float %sp0, float 0xBFC5555460000000)
  %sin_r = call contract nsz float @llvm.fmuladd.f32(float %r3, float %sp1, float %r)
  %cp0 = call contract nsz float @llvm.fmuladd.f32(float %r2, float 0x3EF99EB9C0000000, float 0xBF56C0C340000000)
  %cp1 = call contract nsz float @llvm.fmuladd.f32(float %r2, float %cp0, float 0x3FA55554A0000000)
  %cp2 = call contract nsz float @llvm.fmuladd.f32(float %r2, float %cp1, float -0.5)
  %cos_r = call contract nsz float @llvm.fmuladd.f32(float %r2, float %cp2, float 1.0)
  %q = and i32 %qi, 3
  %q_b0 = and i32 %q, 1
  %swap = icmp ne i32 %q_b0, 0
  %s_abs = select i1 %swap, float %cos_r, float %sin_r
  %c_abs = select i1 %swap, float %sin_r, float %cos_r
  %q_b1 = and i32 %q, 2
  %s_neg = icmp ne i32 %q_b1, 0
  %ns_abs = fneg contract nsz float %s_abs
  %sp = select i1 %s_neg, float %ns_abs, float %s_abs
  %qp1 = add i32 %q, 1
  %qp1_b1 = and i32 %qp1, 2
  %c_neg = icmp ne i32 %qp1_b1, 0
  %nc_abs = fneg contract nsz float %c_abs
  %cp = select i1 %c_neg, float %nc_abs, float %c_abs
  %lx = fmul contract nsz float %st, %cp
  %ly = fmul contract nsz float %st, %sp
  %loc = call %struct.Vec3f @pbrt_vec3_make(float %lx, float %ly, float %ct)
  %fr = call %struct.Frame @pbrt_frame_from_z(%struct.Vec3f %wo)
  %wi = call %struct.Vec3f @pbrt_frame_from_local(%struct.Frame %fr, %struct.Vec3f %loc)
  store %struct.Vec3f %wi, ptr %out_wi, align 4
  ret float %pdf
}
