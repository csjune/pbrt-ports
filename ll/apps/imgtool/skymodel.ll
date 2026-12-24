; apps/imgtool/skymodel.ll -- Hosek-Wilkie spectral sky model (v1.4a),
; Equal-Area sphere mapping (Clarberg), SphericalTheta/Phi, PiecewiseLinear -> XYZ,
; and CIE Daylight D(T) illuminant chromaticity.

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.ArHosekSkyModelState = type {
  [99 x double],  ; 0: configs[11][9]
  [11 x double],  ; 1: radiances[11]
  double,         ; 2: turbidity
  double,         ; 3: solar_radius
  [11 x double],  ; 4: emission_correction_factor_sky[11]
  [11 x double],  ; 5: emission_correction_factor_sun[11]
  double,         ; 6: albedo
  double          ; 7: elevation
}

declare double @llvm.sqrt.f64(double)
declare double @llvm.fmuladd.f64(double, double, double)
declare float @llvm.fabs.f32(float)
declare float @llvm.copysign.f32(float, float)
declare float @llvm.fmuladd.f32(float, float, float)

declare double @lml_sin(double)
declare double @lml_cos(double)
declare double @lml_exp(double)
declare double @lml_pow(double, double)
declare double @lml_fmod(double, double)

declare float @lml_sinf(float)
declare float @lml_cosf(float)
declare float @lml_acosf(float)
declare float @lml_atan2f(float, float)
declare float @lml_safe_sqrtf(float)
declare float @pbrt_clampf(float, float, float)
declare float @pbrt_blackbody(float, float)
declare float @pbrt_piecewise_linear_eval(ptr, i32, float)
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)

@g_hosek_datasets = external constant [11880 x double]
@g_hosek_datasets_rad = external constant [1320 x double]
@g_hosek_solar_datasets = external constant [19800 x double]
@g_hosek_limb_darkening = external constant [66 x double]

@g_spec_CIE_X = external constant [471 x float]
@g_spec_CIE_Y = external constant [471 x float]
@g_spec_CIE_Z = external constant [471 x float]

@g_cie_s_lambda = external constant [107 x float]
@g_cie_s0 = external constant [107 x float]
@g_cie_s1 = external constant [107 x float]
@g_cie_s2 = external constant [107 x float]

; ============================================================================
; Hosek-Wilkie Spectral Sky Model
; ============================================================================

; Bernstein degree-5 polynomial blend of 6 elevation control points
define internal double @hosek_blend(ptr %ds, i64 %offset, i64 %i, i64 %stride, double %e) nounwind memory(read) {
entry:
  %om = fsub double 1.0, %e
  %om2 = fmul double %om, %om
  %om3 = fmul double %om2, %om
  %om4 = fmul double %om2, %om2
  %om5 = fmul double %om4, %om
  %e2 = fmul double %e, %e
  %e3 = fmul double %e2, %e
  %e4 = fmul double %e2, %e2
  %e5 = fmul double %e4, %e

  %idx0 = add i64 %offset, %i
  %idx1 = add i64 %idx0, %stride
  %idx2 = add i64 %idx1, %stride
  %idx3 = add i64 %idx2, %stride
  %idx4 = add i64 %idx3, %stride
  %idx5 = add i64 %idx4, %stride

  %p0 = getelementptr double, ptr %ds, i64 %idx0
  %p1 = getelementptr double, ptr %ds, i64 %idx1
  %p2 = getelementptr double, ptr %ds, i64 %idx2
  %p3 = getelementptr double, ptr %ds, i64 %idx3
  %p4 = getelementptr double, ptr %ds, i64 %idx4
  %p5 = getelementptr double, ptr %ds, i64 %idx5

  %v0 = load double, ptr %p0, align 8
  %v1 = load double, ptr %p1, align 8
  %v2 = load double, ptr %p2, align 8
  %v3 = load double, ptr %p3, align 8
  %v4 = load double, ptr %p4, align 8
  %v5 = load double, ptr %p5, align 8

  %w1a = fmul double 5.0, %om4
  %w1 = fmul double %w1a, %e
  %w2a = fmul double 10.0, %om3
  %w2 = fmul double %w2a, %e2
  %w3a = fmul double 10.0, %om2
  %w3 = fmul double %w3a, %e3
  %w4a = fmul double 5.0, %om
  %w4 = fmul double %w4a, %e4

  %s0 = fmul double %om5, %v0
  %s1 = call double @llvm.fmuladd.f64(double %w1, double %v1, double %s0)
  %s2 = call double @llvm.fmuladd.f64(double %w2, double %v2, double %s1)
  %s3 = call double @llvm.fmuladd.f64(double %w3, double %v3, double %s2)
  %s4 = call double @llvm.fmuladd.f64(double %w4, double %v4, double %s3)
  %s5 = call double @llvm.fmuladd.f64(double %e5, double %v5, double %s4)
  ret double %s5
}

define internal void @hosek_cook_config(ptr %ds, ptr %cfg, double %turbidity, double %albedo, double %solar_elev) nounwind {
entry:
  ; Defensively clamp turbidity to [1.0, 10.0], albedo to [0.0, 1.0], solar_elev to [0.0, PI/2] (NaN-safe)
  %t_ge1 = fcmp oge double %turbidity, 1.0
  %t_lo = select i1 %t_ge1, double %turbidity, double 1.0
  %t_le10 = fcmp ole double %t_lo, 10.0
  %tc = select i1 %t_le10, double %t_lo, double 10.0
  %a_ge0 = fcmp oge double %albedo, 0.0
  %a_lo = select i1 %a_ge0, double %albedo, double 0.0
  %a_le1 = fcmp ole double %a_lo, 1.0
  %ac = select i1 %a_le1, double %a_lo, double 1.0
  %e_ge0 = fcmp oge double %solar_elev, 0.0
  %e_lo = select i1 %e_ge0, double %solar_elev, double 0.0
  %e_lepi2 = fcmp ole double %e_lo, 0x3FF921FB54442D18
  %ec = select i1 %e_lepi2, double %e_lo, double 0x3FF921FB54442D18

  %it = fptosi double %tc to i32
  %it_d = sitofp i32 %it to double
  %trem = fsub double %tc, %it_d
  %oma = fsub double 1.0, %ac
  %omt = fsub double 1.0, %trem
  %w00 = fmul double %oma, %omt
  %w10 = fmul double %ac, %omt
  %w01 = fmul double %oma, %trem
  %w11 = fmul double %ac, %trem

  %er = fdiv double %ec, 0x3FF921FB54442D18 ; / (PI/2)
  %se = call double @lml_pow(double %er, double 0x3FD5555555555555) ; ^(1/3)

  %itm1 = sub i32 %it, 1
  %itm1_64 = sext i32 %itm1 to i64
  %it_64 = sext i32 %it to i64
  %off_a0_lo = mul i64 %itm1_64, 54
  %off_a1_lo = add i64 %off_a0_lo, 540
  %off_a0_hi = mul i64 %it_64, 54
  %off_a1_hi = add i64 %off_a0_hi, 540
  %is10 = icmp eq i32 %it, 10
  br label %loop

loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %next ]
  %b00 = call double @hosek_blend(ptr %ds, i64 %off_a0_lo, i64 %i, i64 9, double %se)
  %b10 = call double @hosek_blend(ptr %ds, i64 %off_a1_lo, i64 %i, i64 9, double %se)
  %c0 = fmul double %w00, %b00
  %c1 = call double @llvm.fmuladd.f64(double %w10, double %b10, double %c0)
  br i1 %is10, label %store_c, label %add_hi

add_hi:
  %b01 = call double @hosek_blend(ptr %ds, i64 %off_a0_hi, i64 %i, i64 9, double %se)
  %b11 = call double @hosek_blend(ptr %ds, i64 %off_a1_hi, i64 %i, i64 9, double %se)
  %c2 = call double @llvm.fmuladd.f64(double %w01, double %b01, double %c1)
  %c3 = call double @llvm.fmuladd.f64(double %w11, double %b11, double %c2)
  br label %store_c

store_c:
  %cf = phi double [ %c1, %loop ], [ %c3, %add_hi ]
  %cp = getelementptr double, ptr %cfg, i64 %i
  store double %cf, ptr %cp, align 8
  br label %next

next:
  %i1 = add i64 %i, 1
  %more = icmp slt i64 %i1, 9
  br i1 %more, label %loop, label %done

done:
  ret void
}

define internal double @hosek_cook_rad(ptr %ds_rad, double %turbidity, double %albedo, double %solar_elev) nounwind memory(read) {
entry:
  %t_ge1 = fcmp oge double %turbidity, 1.0
  %t_lo = select i1 %t_ge1, double %turbidity, double 1.0
  %t_le10 = fcmp ole double %t_lo, 10.0
  %tc = select i1 %t_le10, double %t_lo, double 10.0
  %a_ge0 = fcmp oge double %albedo, 0.0
  %a_lo = select i1 %a_ge0, double %albedo, double 0.0
  %a_le1 = fcmp ole double %a_lo, 1.0
  %ac = select i1 %a_le1, double %a_lo, double 1.0
  %e_ge0 = fcmp oge double %solar_elev, 0.0
  %e_lo = select i1 %e_ge0, double %solar_elev, double 0.0
  %e_lepi2 = fcmp ole double %e_lo, 0x3FF921FB54442D18
  %ec = select i1 %e_lepi2, double %e_lo, double 0x3FF921FB54442D18

  %it = fptosi double %tc to i32
  %it_d = sitofp i32 %it to double
  %trem = fsub double %tc, %it_d
  %oma = fsub double 1.0, %ac
  %omt = fsub double 1.0, %trem
  %w00 = fmul double %oma, %omt
  %w10 = fmul double %ac, %omt
  %w01 = fmul double %oma, %trem
  %w11 = fmul double %ac, %trem

  %er = fdiv double %ec, 0x3FF921FB54442D18
  %se = call double @lml_pow(double %er, double 0x3FD5555555555555)

  %itm1 = sub i32 %it, 1
  %itm1_64 = sext i32 %itm1 to i64
  %it_64 = sext i32 %it to i64
  %off_a0_lo = mul i64 %itm1_64, 6
  %off_a1_lo = add i64 %off_a0_lo, 60
  %b00 = call double @hosek_blend(ptr %ds_rad, i64 %off_a0_lo, i64 0, i64 1, double %se)
  %b10 = call double @hosek_blend(ptr %ds_rad, i64 %off_a1_lo, i64 0, i64 1, double %se)
  %r0 = fmul double %w00, %b00
  %r1 = call double @llvm.fmuladd.f64(double %w10, double %b10, double %r0)
  %is10 = icmp eq i32 %it, 10
  br i1 %is10, label %ret_r1, label %add_hi
ret_r1:
  ret double %r1
add_hi:
  %off_a0_hi = mul i64 %it_64, 6
  %off_a1_hi = add i64 %off_a0_hi, 60
  %b01 = call double @hosek_blend(ptr %ds_rad, i64 %off_a0_hi, i64 0, i64 1, double %se)
  %b11 = call double @hosek_blend(ptr %ds_rad, i64 %off_a1_hi, i64 0, i64 1, double %se)
  %r2 = call double @llvm.fmuladd.f64(double %w01, double %b01, double %r1)
  %r3 = call double @llvm.fmuladd.f64(double %w11, double %b11, double %r2)
  ret double %r3
}

define dso_local void @imgtool_hosek_init(ptr %st, double %solar_elev, double %turbidity, double %albedo) nounwind {
entry:
  %t_ge1 = fcmp oge double %turbidity, 1.0
  %t_lo = select i1 %t_ge1, double %turbidity, double 1.0
  %t_le10 = fcmp ole double %t_lo, 10.0
  %turb_c = select i1 %t_le10, double %t_lo, double 10.0
  %a_ge0 = fcmp oge double %albedo, 0.0
  %a_lo = select i1 %a_ge0, double %albedo, double 0.0
  %a_le1 = fcmp ole double %a_lo, 1.0
  %alb_c = select i1 %a_le1, double %a_lo, double 1.0
  %e_ge0 = fcmp oge double %solar_elev, 0.0
  %e_lo = select i1 %e_ge0, double %solar_elev, double 0.0
  %e_lepi2 = fcmp ole double %e_lo, 0x3FF921FB54442D18
  %elev_c = select i1 %e_lepi2, double %e_lo, double 0x3FF921FB54442D18

  %p_turb = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 2
  %p_srad = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 3
  %p_alb = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 6
  %p_elev = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 7
  store double %turb_c, ptr %p_turb, align 8
  store double 0x3F723AC80BF81B3F, ptr %p_srad, align 8 ; (0.51 * pi / 180) / 2
  store double %alb_c, ptr %p_alb, align 8
  store double %elev_c, ptr %p_elev, align 8
  br label %loop

loop:
  %wl = phi i64 [ 0, %entry ], [ %wl1, %loop ]
  %ds_off = mul i64 %wl, 1080
  %ds_p = getelementptr [11880 x double], ptr @g_hosek_datasets, i64 0, i64 %ds_off
  %cfg_off = mul i64 %wl, 9
  %cfg_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 0, i64 %cfg_off
  call void @hosek_cook_config(ptr %ds_p, ptr %cfg_p, double %turb_c, double %alb_c, double %elev_c)

  %rad_off = mul i64 %wl, 120
  %rad_ds_p = getelementptr [1320 x double], ptr @g_hosek_datasets_rad, i64 0, i64 %rad_off
  %rv = call double @hosek_cook_rad(ptr %rad_ds_p, double %turb_c, double %alb_c, double %elev_c)
  %rp = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 1, i64 %wl
  store double %rv, ptr %rp, align 8

  %esky_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 4, i64 %wl
  %esun_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 5, i64 %wl
  store double 1.0, ptr %esky_p, align 8
  store double 1.0, ptr %esun_p, align 8

  %wl1 = add i64 %wl, 1
  %more = icmp slt i64 %wl1, 11
  br i1 %more, label %loop, label %done
done:
  ret void
}

define internal double @hosek_get_rad_internal(ptr %cfg, double %cos_t, double %cos_g, double %gamma) nounwind memory(read) {
entry:
  %p0 = getelementptr double, ptr %cfg, i64 0
  %p1 = getelementptr double, ptr %cfg, i64 1
  %p2 = getelementptr double, ptr %cfg, i64 2
  %p3 = getelementptr double, ptr %cfg, i64 3
  %p4 = getelementptr double, ptr %cfg, i64 4
  %p5 = getelementptr double, ptr %cfg, i64 5
  %p6 = getelementptr double, ptr %cfg, i64 6
  %p7 = getelementptr double, ptr %cfg, i64 7
  %p8 = getelementptr double, ptr %cfg, i64 8
  %c0 = load double, ptr %p0, align 8
  %c1 = load double, ptr %p1, align 8
  %c2 = load double, ptr %p2, align 8
  %c3 = load double, ptr %p3, align 8
  %c4 = load double, ptr %p4, align 8
  %c5 = load double, ptr %p5, align 8
  %c6 = load double, ptr %p6, align 8
  %c7 = load double, ptr %p7, align 8
  %c8 = load double, ptr %p8, align 8

  %c4g = fmul double %c4, %gamma
  %expM = call double @lml_exp(double %c4g)
  %rayM = fmul double %cos_g, %cos_g
  %c8_2 = fmul double %c8, %c8
  %one_c8 = fadd double 1.0, %c8_2
  %two_c8 = fmul double 2.0, %c8
  %t_cg = fmul double %two_c8, %cos_g
  %mie_b = fsub double %one_c8, %t_cg
  %mie_sq = call double @llvm.sqrt.f64(double %mie_b)
  %mie_den = fmul double %mie_b, %mie_sq
  %one_ray = fadd double 1.0, %rayM
  %mieM = fdiv double %one_ray, %mie_den

  %ct_pos = fcmp ogt double %cos_t, 0.0
  %ct_cl = select i1 %ct_pos, double %cos_t, double 0.0
  %zenith = call double @llvm.sqrt.f64(double %ct_cl)

  %ct_eps = fadd double %cos_t, 0x3F847AE147AE147B ; + 0.01
  %e1_arg = fdiv double %c1, %ct_eps
  %e1 = call double @lml_exp(double %e1_arg)
  %f1 = call double @llvm.fmuladd.f64(double %c0, double %e1, double 1.0)

  %s0 = call double @llvm.fmuladd.f64(double %c3, double %expM, double %c2)
  %s1 = call double @llvm.fmuladd.f64(double %c5, double %rayM, double %s0)
  %s2 = call double @llvm.fmuladd.f64(double %c6, double %mieM, double %s1)
  %f2 = call double @llvm.fmuladd.f64(double %c7, double %zenith, double %s2)
  %res = fmul double %f1, %f2
  ret double %res
}

define internal double @hosek_sr_internal(ptr %st, i32 %turbidity, i32 %wl, double %elev) nounwind memory(read) {
entry:
  %t_l0 = icmp slt i32 %turbidity, 0
  %t_c0 = select i1 %t_l0, i32 0, i32 %turbidity
  %t_g9 = icmp sgt i32 %t_c0, 9
  %t_c = select i1 %t_g9, i32 9, i32 %t_c0
  %w_l0 = icmp slt i32 %wl, 0
  %w_c0 = select i1 %w_l0, i32 0, i32 %wl
  %w_g10 = icmp sgt i32 %w_c0, 10
  %w_c = select i1 %w_g10, i32 10, i32 %w_c0

  %ev_ge0 = fcmp oge double %elev, 0.0
  %ev_lo = select i1 %ev_ge0, double %elev, double 0.0
  %ev_le = fcmp ole double %ev_lo, 0x3FF921FB54442D18
  %ev_c = select i1 %ev_le, double %ev_lo, double 0x3FF921FB54442D18
  %e2 = fmul double 2.0, %ev_c
  %er = fdiv double %e2, 0x400921FB54442D18 ; / PI
  %ep = call double @lml_pow(double %er, double 0x3FD5555555555555)
  %ep45 = fmul double %ep, 45.0
  %ep_ge0 = fcmp oge double %ep45, 0.0
  %ep_lo = select i1 %ep_ge0, double %ep45, double 0.0
  %ep_le44 = fcmp ole double %ep_lo, 44.0
  %ep_c = select i1 %ep_le44, double %ep_lo, double 44.0
  %pos = fptosi double %ep_c to i32

  %pos_d = sitofp i32 %pos to double
  %pf = fdiv double %pos_d, 45.0
  %pf2 = fmul double %pf, %pf
  %pf3 = fmul double %pf2, %pf
  %break_x = fmul double %pf3, 0x3FF921FB54442D18 ; * PI/2
  %x = fsub double %elev, %break_x

  %wl64 = sext i32 %w_c to i64
  %s_base = mul i64 %wl64, 1800
  %t64 = sext i32 %t_c to i64
  %t_off = mul i64 %t64, 180
  %pos1_64 = sext i32 %pos to i64
  %p_p1 = add i64 %pos1_64, 1
  %p_off = mul i64 %p_p1, 4
  %c0a = add i64 %s_base, %t_off
  %c0b = add i64 %c0a, %p_off
  %c0 = sub i64 %c0b, 1
  %c1 = sub i64 %c0, 1
  %c2 = sub i64 %c0, 2
  %c3 = sub i64 %c0, 3

  %q0 = getelementptr [19800 x double], ptr @g_hosek_solar_datasets, i64 0, i64 %c0
  %q1 = getelementptr [19800 x double], ptr @g_hosek_solar_datasets, i64 0, i64 %c1
  %q2 = getelementptr [19800 x double], ptr @g_hosek_solar_datasets, i64 0, i64 %c2
  %q3 = getelementptr [19800 x double], ptr @g_hosek_solar_datasets, i64 0, i64 %c3
  %k0 = load double, ptr %q0, align 8
  %k1 = load double, ptr %q1, align 8
  %k2 = load double, ptr %q2, align 8
  %k3 = load double, ptr %q3, align 8

  ; k0 + x*(k1 + x*(k2 + x*k3))
  %r2 = call double @llvm.fmuladd.f64(double %x, double %k3, double %k2)
  %r1 = call double @llvm.fmuladd.f64(double %x, double %r2, double %k1)
  %r0 = call double @llvm.fmuladd.f64(double %x, double %r1, double %k0)

  %esun_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 5, i64 %wl64
  %esun = load double, ptr %esun_p, align 8
  %res = fmul double %r0, %esun
  ret double %res
}

define dso_local double @imgtool_hosek_solar_radiance(ptr %st, double %theta, double %gamma, double %wavelength) nounwind memory(read) {
entry:
  %cos_t = call double @lml_cos(double %theta)
  %cos_g = call double @lml_cos(double %gamma)

  ; 1. Direct solar radiance (fast early exit when outside solar disk or wavelength range)
  %p_srad = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 3
  %srad = load double, ptr %p_srad, align 8
  %srs = call double @lml_sin(double %srad)
  %srs2 = fmul double %srs, %srs
  %ar2 = fdiv double 1.0, %srs2
  %sg = call double @lml_sin(double %gamma)
  %sg2 = fmul double %sg, %sg
  %prod = fmul double %ar2, %sg2
  %sc2 = fsub double 1.0, %prod
  %in_sun0 = fcmp ogt double %sc2, 0.0
  %wl_ge = fcmp oge double %wavelength, 320.0
  %wl_le = fcmp ole double %wavelength, 720.0
  %wl_in = and i1 %wl_ge, %wl_le
  %in_sun = and i1 %in_sun0, %wl_in
  br i1 %in_sun, label %calc_direct, label %calc_sky

calc_direct:
  %sc = call double @llvm.sqrt.f64(double %sc2)
  %p_turb = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 2
  %turb0 = load double, ptr %p_turb, align 8
  %tb_ge1 = fcmp oge double %turb0, 1.0
  %tb_lo = select i1 %tb_ge1, double %turb0, double 1.0
  %tb_le10 = fcmp ole double %tb_lo, 10.0
  %turb = select i1 %tb_le10, double %tb_lo, double 10.0
  %ti = fptosi double %turb to i32
  %tl0 = sub i32 %ti, 1
  %tl0_p1 = add i32 %tl0, 1
  %tl0_d = sitofp i32 %tl0_p1 to double
  %tf0 = fsub double %turb, %tl0_d
  %is_t9 = icmp eq i32 %tl0, 9
  %turb_low = select i1 %is_t9, i32 8, i32 %tl0
  %turb_frac = select i1 %is_t9, double 1.0, double %tf0

  %w_off = fsub double %wavelength, 320.0
  %w_idx0 = fdiv double %w_off, 40.0
  %wi_ge0 = fcmp oge double %w_idx0, 0.0
  %wi_lo = select i1 %wi_ge0, double %w_idx0, double 0.0
  %wi_le10 = fcmp ole double %wi_lo, 10.0
  %w_idx = select i1 %wi_le10, double %wi_lo, double 10.0
  %wl0 = fptosi double %w_idx to i32
  %w_rem = call double @lml_fmod(double %wavelength, double 40.0)
  %wf0 = fdiv double %w_rem, 40.0
  %is_w10 = icmp eq i32 %wl0, 10
  %wl_low = select i1 %is_w10, i32 9, i32 %wl0
  %wl_frac = select i1 %is_w10, double 1.0, double %wf0

  %elev = fsub double 0x3FF921FB54442D18, %theta
  %t_hi = add i32 %turb_low, 1
  %w_hi = add i32 %wl_low, 1
  %s00 = call double @hosek_sr_internal(ptr %st, i32 %turb_low, i32 %wl_low, double %elev)
  %s01 = call double @hosek_sr_internal(ptr %st, i32 %turb_low, i32 %w_hi, double %elev)
  %s10 = call double @hosek_sr_internal(ptr %st, i32 %t_hi, i32 %wl_low, double %elev)
  %s11 = call double @hosek_sr_internal(ptr %st, i32 %t_hi, i32 %w_hi, double %elev)

  %om_wf = fsub double 1.0, %wl_frac
  %om_tf = fsub double 1.0, %turb_frac
  %r_lo0 = fmul double %om_wf, %s00
  %r_lo = call double @llvm.fmuladd.f64(double %wl_frac, double %s01, double %r_lo0)
  %r_hi0 = fmul double %om_wf, %s10
  %r_hi = call double @llvm.fmuladd.f64(double %wl_frac, double %s11, double %r_hi0)
  %dr0 = fmul double %om_tf, %r_lo
  %dr = call double @llvm.fmuladd.f64(double %turb_frac, double %r_hi, double %dr0)

  ; Limb darkening 5th-order polynomial
  %wl_l64 = sext i32 %wl_low to i64
  %wl_h64 = sext i32 %w_hi to i64
  %ld_lo_b = mul i64 %wl_l64, 6
  %ld_hi_b = mul i64 %wl_h64, 6
  br label %ld_loop

ld_loop:
  %li = phi i64 [ 5, %calc_direct ], [ %li1, %ld_loop ]
  %acc = phi double [ 0.0, %calc_direct ], [ %acc_n, %ld_loop ]
  %ilo = add i64 %ld_lo_b, %li
  %ihi = add i64 %ld_hi_b, %li
  %plo = getelementptr [66 x double], ptr @g_hosek_limb_darkening, i64 0, i64 %ilo
  %phi_p = getelementptr [66 x double], ptr @g_hosek_limb_darkening, i64 0, i64 %ihi
  %vlo = load double, ptr %plo, align 8
  %vhi = load double, ptr %phi_p, align 8
  %c_lo = fmul double %om_wf, %vlo
  %c_ld = call double @llvm.fmuladd.f64(double %wl_frac, double %vhi, double %c_lo)
  %acc_n = call double @llvm.fmuladd.f64(double %acc, double %sc, double %c_ld)
  %li1 = sub i64 %li, 1
  %ld_more = icmp sge i64 %li1, 0
  br i1 %ld_more, label %ld_loop, label %ld_done

ld_done:
  %direct_v = fmul double %dr, %acc_n
  br label %calc_sky

calc_sky:
  %direct = phi double [ 0.0, %entry ], [ %direct_v, %ld_done ]
  %ws0 = fsub double %wavelength, 320.0
  %ws = fdiv double %ws0, 40.0
  %ws_ge0 = fcmp oge double %ws, 0.0
  %ws_lt11 = fcmp olt double %ws, 11.0
  %ws_ok = and i1 %ws_ge0, %ws_lt11
  br i1 %ws_ok, label %ws_conv, label %ret_direct

ws_conv:
  %low_wl = fptosi double %ws to i32
  %bad_lo = icmp slt i32 %low_wl, 0
  %bad_hi = icmp sge i32 %low_wl, 11
  %bad_wl = or i1 %bad_lo, %bad_hi
  br i1 %bad_wl, label %ret_direct, label %eval_sky

ret_direct:
  ret double %direct

eval_sky:
  %interp = call double @lml_fmod(double %ws, double 1.0)
  %lwl64 = sext i32 %low_wl to i64
  %cfg_off0 = mul i64 %lwl64, 9
  %cfg0 = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 0, i64 %cfg_off0
  %rad0_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 1, i64 %lwl64
  %esky0_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 4, i64 %lwl64
  %rad0 = load double, ptr %rad0_p, align 8
  %esky0 = load double, ptr %esky0_p, align 8
  %g0 = call double @hosek_get_rad_internal(ptr %cfg0, double %cos_t, double %cos_g, double %gamma)
  %v0a = fmul double %g0, %rad0
  %val_low = fmul double %v0a, %esky0

  %small_i = fcmp olt double %interp, 0x3EB0C6F7A0B5ED8D ; 1e-6
  br i1 %small_i, label %ret_low, label %do_interp

ret_low:
  %sum_lo = fadd double %direct, %val_low
  ret double %sum_lo

do_interp:
  %om_i = fsub double 1.0, %interp
  %res0 = fmul double %om_i, %val_low
  %next_wl = add i32 %low_wl, 1
  %has_hi = icmp slt i32 %next_wl, 11
  br i1 %has_hi, label %eval_hi, label %ret_sky

eval_hi:
  %nwl64 = sext i32 %next_wl to i64
  %cfg_off1 = mul i64 %nwl64, 9
  %cfg1 = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 0, i64 %cfg_off1
  %rad1_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 1, i64 %nwl64
  %esky1_p = getelementptr %struct.ArHosekSkyModelState, ptr %st, i64 0, i32 4, i64 %nwl64
  %rad1 = load double, ptr %rad1_p, align 8
  %esky1 = load double, ptr %esky1_p, align 8
  %g1 = call double @hosek_get_rad_internal(ptr %cfg1, double %cos_t, double %cos_g, double %gamma)
  %v1a = fmul double %g1, %rad1
  %val_hi = fmul double %v1a, %esky1
  %res1 = call double @llvm.fmuladd.f64(double %interp, double %val_hi, double %res0)
  br label %ret_sky

ret_sky:
  %sky = phi double [ %res0, %do_interp ], [ %res1, %eval_hi ]
  %tot = fadd double %direct, %sky
  ret double %tot
}

; ============================================================================
; Equal-Area Square <-> Sphere & Spherical Coordinates (exact pbrt-v4)
; ============================================================================

define dso_local %struct.Vec3f @imgtool_equal_area_square_to_sphere(float %px, float %py) nounwind memory(none) {
entry:
  %u = call float @llvm.fmuladd.f32(float 2.0, float %px, float -1.0)
  %v = call float @llvm.fmuladd.f32(float 2.0, float %py, float -1.0)
  %up = call float @llvm.fabs.f32(float %u)
  %vp = call float @llvm.fabs.f32(float %v)
  %upvp = fadd float %up, %vp
  %sd = fsub float 1.0, %upvp
  %d = call float @llvm.fabs.f32(float %sd)
  %r = fsub float 1.0, %d

  %rz = fcmp oeq float %r, 0.0
  %vmu = fsub float %vp, %up
  %q = fdiv float %vmu, %r
  %qp1 = fadd float %q, 1.0
  %phi0 = select i1 %rz, float 1.0, float %qp1
  %phi = fmul float %phi0, 0x3FE921FB60000000 ; * PI/4

  %r2 = fmul float %r, %r
  %omr2 = fsub float 1.0, %r2
  %z = call float @llvm.copysign.f32(float %omr2, float %sd)

  %c0 = call float @lml_cosf(float %phi)
  %s0 = call float @lml_sinf(float %phi)
  %cosPhi = call float @llvm.copysign.f32(float %c0, float %u)
  %sinPhi = call float @llvm.copysign.f32(float %s0, float %v)

  %twomr2 = fsub float 2.0, %r2
  %sq = call float @lml_safe_sqrtf(float %twomr2)
  %rsq = fmul float %r, %sq
  %vx = fmul float %cosPhi, %rsq
  %vy = fmul float %sinPhi, %rsq
  %res = call %struct.Vec3f @pbrt_vec3_make(float %vx, float %vy, float %z)
  ret %struct.Vec3f %res
}

define dso_local void @imgtool_wrap_equal_area_square(float %u0, float %v0, ptr %out_u, ptr %out_v) nounwind {
entry:
  %u_lt0 = fcmp olt float %u0, 0.0
  br i1 %u_lt0, label %u_neg, label %chk_u_gt1
u_neg:
  %un = fneg float %u0
  %v_un = fsub float 1.0, %v0
  br label %chk_v
chk_u_gt1:
  %u_gt1 = fcmp ogt float %u0, 1.0
  br i1 %u_gt1, label %u_hi, label %chk_v
u_hi:
  %uh = fsub float 2.0, %u0
  %v_uh = fsub float 1.0, %v0
  br label %chk_v
chk_v:
  %u1 = phi float [ %un, %u_neg ], [ %uh, %u_hi ], [ %u0, %chk_u_gt1 ]
  %v1 = phi float [ %v_un, %u_neg ], [ %v_uh, %u_hi ], [ %v0, %chk_u_gt1 ]
  %v_lt0 = fcmp olt float %v1, 0.0
  br i1 %v_lt0, label %v_neg, label %chk_v_gt1
v_neg:
  %u_vn = fsub float 1.0, %u1
  %vn = fneg float %v1
  br label %done
chk_v_gt1:
  %v_gt1 = fcmp ogt float %v1, 1.0
  br i1 %v_gt1, label %v_hi, label %done
v_hi:
  %u_vh = fsub float 1.0, %u1
  %vh = fsub float 2.0, %v1
  br label %done
done:
  %uf = phi float [ %u_vn, %v_neg ], [ %u_vh, %v_hi ], [ %u1, %chk_v_gt1 ]
  %vf = phi float [ %vn, %v_neg ], [ %vh, %v_hi ], [ %v1, %chk_v_gt1 ]
  store float %uf, ptr %out_u, align 4
  store float %vf, ptr %out_v, align 4
  ret void
}

define dso_local float @imgtool_spherical_theta(%struct.Vec3f %v) nounwind memory(none) {
entry:
  %z = extractvalue %struct.Vec3f %v, 2
  %zc = call float @pbrt_clampf(float %z, float -1.0, float 1.0)
  %th = call float @lml_acosf(float %zc)
  ret float %th
}

define dso_local float @imgtool_spherical_phi(%struct.Vec3f %v) nounwind memory(none) {
entry:
  %x = extractvalue %struct.Vec3f %v, 0
  %y = extractvalue %struct.Vec3f %v, 1
  %p = call float @lml_atan2f(float %y, float %x)
  %neg = fcmp olt float %p, 0.0
  %p2 = fadd float %p, 0x401921FB60000000 ; + 2*PI
  %res = select i1 %neg, float %p2, float %p
  ret float %res
}

; ============================================================================
; Spectrum -> CIE XYZ & CIE Daylight D(T) Chromaticity (for makesky & whitebalance)
; ============================================================================

; Integrate interleaved (lambda, value) piecewise-linear spectrum against CIE XYZ
define dso_local %struct.Vec3f @imgtool_piecewise_to_xyz(ptr %pairs, i32 %nfloats) nounwind memory(read) {
entry:
  br label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %loop ]
  %sx = phi float [ 0.0, %entry ], [ %sx1, %loop ]
  %sy = phi float [ 0.0, %entry ], [ %sy1, %loop ]
  %sz = phi float [ 0.0, %entry ], [ %sz1, %loop ]
  %lam_i = add i32 %i, 360
  %lam = sitofp i32 %lam_i to float
  %v = call float @pbrt_piecewise_linear_eval(ptr %pairs, i32 %nfloats, float %lam)
  %i64 = sext i32 %i to i64
  %px = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %i64
  %py = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %i64
  %pz = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %i64
  %cx = load float, ptr %px, align 4
  %cy = load float, ptr %py, align 4
  %cz = load float, ptr %pz, align 4
  %sx1 = call float @llvm.fmuladd.f32(float %v, float %cx, float %sx)
  %sy1 = call float @llvm.fmuladd.f32(float %v, float %cy, float %sy)
  %sz1 = call float @llvm.fmuladd.f32(float %v, float %cz, float %sz)
  %i1 = add i32 %i, 1
  %more = icmp slt i32 %i1, 471
  br i1 %more, label %loop, label %done
done:
  %X = fdiv float %sx1, 0x405AB6D760000000 ; CIE_Y_integral
  %Y = fdiv float %sy1, 0x405AB6D760000000
  %Z = fdiv float %sz1, 0x405AB6D760000000
  %res = call %struct.Vec3f @pbrt_vec3_make(float %X, float %Y, float %Z)
  ret %struct.Vec3f %res
}

; Exact Spectra::D(temperature) -> SpectrumToXYZ().xy() matching pbrt-v4
define dso_local %struct.Vec2f @imgtool_daylight_xy(float %temperature) nounwind {
entry:
  %pairs = alloca [214 x float], align 4
  %t0 = fmul float %temperature, 0x3FF7055320000000 ; 1.4388
  %cct = fdiv float %t0, 0x3FF7020C40000000         ; 1.4380
  %is_bb = fcmp olt float %cct, 4000.0
  br i1 %is_bb, label %do_bb, label %do_cie_d

do_bb:
  %cct_d = fpext float %cct to double
  %hc = fmul double 6.62606957e-34, 299792458.0
  %num_c = fmul double 2.0, %hc
  %num2 = fmul double %num_c, 299792458.0
  %kbT = fmul double 1.3806488e-23, %cct_d
  br label %bb_loop
bb_loop:
  %bi = phi i32 [ 0, %do_bb ], [ %bi1, %bb_loop ]
  %bx = phi double [ 0.0, %do_bb ], [ %bx1, %bb_loop ]
  %by = phi double [ 0.0, %do_bb ], [ %by1, %bb_loop ]
  %bz = phi double [ 0.0, %do_bb ], [ %bz1, %bb_loop ]
  %blam_i = add i32 %bi, 360
  %blam_d = sitofp i32 %blam_i to double
  %l = fmul double %blam_d, 1.0e-9
  %l2 = fmul double %l, %l
  %l4 = fmul double %l2, %l2
  %l5 = fmul double %l4, %l
  %lkbT = fmul double %l, %kbT
  %arg = fdiv double %hc, %lkbT
  %arg_hi = fcmp ogt double %arg, 700.0
  %arg_cl = select i1 %arg_hi, double 700.0, double %arg
  %ex = call double @lml_exp(double %arg_cl)
  %exm1 = fsub double %ex, 1.0
  %den = fmul double %l5, %exm1
  %bv0 = fdiv double %num2, %den
  %bv = select i1 %arg_hi, double 0.0, double %bv0
  %bi64 = sext i32 %bi to i64
  %bcxp = getelementptr [471 x float], ptr @g_spec_CIE_X, i64 0, i64 %bi64
  %bcyp = getelementptr [471 x float], ptr @g_spec_CIE_Y, i64 0, i64 %bi64
  %bczp = getelementptr [471 x float], ptr @g_spec_CIE_Z, i64 0, i64 %bi64
  %bcx_f = load float, ptr %bcxp, align 4
  %bcy_f = load float, ptr %bcyp, align 4
  %bcz_f = load float, ptr %bczp, align 4
  %bcx = fpext float %bcx_f to double
  %bcy = fpext float %bcy_f to double
  %bcz = fpext float %bcz_f to double
  %bx1 = call double @llvm.fmuladd.f64(double %bv, double %bcx, double %bx)
  %by1 = call double @llvm.fmuladd.f64(double %bv, double %bcy, double %by)
  %bz1 = call double @llvm.fmuladd.f64(double %bv, double %bcz, double %bz)
  %bi1 = add i32 %bi, 1
  %bmore = icmp slt i32 %bi1, 471
  br i1 %bmore, label %bb_loop, label %bb_done
bb_done:
  %bs0 = fadd double %bx1, %by1
  %bs = fadd double %bs0, %bz1
  %bs_ok = fcmp ogt double %bs, 0.0
  %brx_d = fdiv double %bx1, %bs
  %bry_d = fdiv double %by1, %bs
  %brx0 = fptrunc double %brx_d to float
  %bry0 = fptrunc double %bry_d to float
  %brx = select i1 %bs_ok, float %brx0, float 0x3FE782A9A0000000 ; 0.7347 fallback
  %bry = select i1 %bs_ok, float %bry0, float 0x3FD0FAA000000000 ; 0.2653 fallback
  %br0 = insertvalue %struct.Vec2f undef, float %brx, 0
  %br = insertvalue %struct.Vec2f %br0, float %bry, 1
  ret %struct.Vec2f %br

do_cie_d:
  %cct2 = fmul float %cct, %cct
  %cct3 = fmul float %cct2, %cct
  %le7000 = fcmp ole float %cct, 7000.0
  %a1 = select i1 %le7000, float 0xC1F12993E0000000, float 0xC1DDE5CF00000000
  %a2 = select i1 %le7000, float 0x4146A47C00000000, float 0x413D04E800000000
  %a3 = select i1 %le7000, float 0x4058C70A40000000, float 0x406EEF5C20000000
  %a4 = select i1 %le7000, float 0x3FCF3D74E0000000, float 0x3FCE5753A0000000
  %t1 = fdiv float %a1, %cct3
  %t2 = fdiv float %a2, %cct2
  %t3 = fdiv float %a3, %cct
  %x0 = fadd float %t1, %t2
  %x1 = fadd float %x0, %t3
  %x = fadd float %x1, %a4
  %x2 = fmul float %x, %x
  %y0 = fmul float -3.0, %x2
  %y1 = call float @llvm.fmuladd.f32(float 0x4006F5C280000000, float %x, float %y0)
  %y = fsub float %y1, 0x3FD19999A0000000

  %m0 = call float @llvm.fmuladd.f32(float 0x3FD06594A0000000, float %x, float 0x3F98ADABA0000000)
  %m1 = fmul float 0x3FE77DBF40000000, %y
  %M = fsub float %m0, %m1

  %n1a = call float @llvm.fmuladd.f32(float 0xBFFC532620000000, float %x, float 0xBFF59FBE80000000)
  %n1b = call float @llvm.fmuladd.f32(float 0x4017A54600000000, float %y, float %n1a)
  %M1 = fdiv float %n1b, %M

  %n2a = call float @llvm.fmuladd.f32(float 0xC03F714120000000, float %x, float 0x3F9EB851E0000000)
  %n2b = call float @llvm.fmuladd.f32(float 0x403E125AE0000000, float %y, float %n2a)
  %M2 = fdiv float %n2b, %M
  br label %d_loop

d_loop:
  %di = phi i64 [ 0, %do_cie_d ], [ %di1, %d_loop ]
  %lp = getelementptr [107 x float], ptr @g_cie_s_lambda, i64 0, i64 %di
  %s0p = getelementptr [107 x float], ptr @g_cie_s0, i64 0, i64 %di
  %s1p = getelementptr [107 x float], ptr @g_cie_s1, i64 0, i64 %di
  %s2p = getelementptr [107 x float], ptr @g_cie_s2, i64 0, i64 %di
  %lv = load float, ptr %lp, align 4
  %v0 = load float, ptr %s0p, align 4
  %v1 = load float, ptr %s1p, align 4
  %v2 = load float, ptr %s2p, align 4
  %va = call float @llvm.fmuladd.f32(float %v1, float %M1, float %v0)
  %vb = call float @llvm.fmuladd.f32(float %v2, float %M2, float %va)
  %vc = fmul float %vb, 0x3F847AE140000000 ; * 0.01
  %o0 = shl i64 %di, 1
  %o1 = add i64 %o0, 1
  %pp0 = getelementptr [214 x float], ptr %pairs, i64 0, i64 %o0
  %pp1 = getelementptr [214 x float], ptr %pairs, i64 0, i64 %o1
  store float %lv, ptr %pp0, align 4
  store float %vc, ptr %pp1, align 4
  %di1 = add i64 %di, 1
  %dmore = icmp slt i64 %di1, 107
  br i1 %dmore, label %d_loop, label %d_done

d_done:
  %xyz = call %struct.Vec3f @imgtool_piecewise_to_xyz(ptr %pairs, i32 214)
  %X = extractvalue %struct.Vec3f %xyz, 0
  %Y = extractvalue %struct.Vec3f %xyz, 1
  %Z = extractvalue %struct.Vec3f %xyz, 2
  %s0 = fadd float %X, %Y
  %s = fadd float %s0, %Z
  %rx = fdiv float %X, %s
  %ry = fdiv float %Y, %s
  %r0 = insertvalue %struct.Vec2f undef, float %rx, 0
  %r = insertvalue %struct.Vec2f %r0, float %ry, 1
  ret %struct.Vec2f %r
}
