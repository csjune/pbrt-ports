; lib/core/realistic_cam.ll -- Phase 6 RealisticCamera (spherical lens stack ray
; tracing with Snell's law + .dat lens file loader) and Camera::SampleWi / We
; (importance sampling for LightPath, BDPT, MLT).

%struct.Vec2f = type { float, float }
%struct.Vec3f = type { float, float, float }
%struct.SquareMatrix4 = type { [4 x <4 x float>] }
%struct.Transform = type { %struct.SquareMatrix4, %struct.SquareMatrix4 }
%struct.Ray = type { %struct.Vec3f, %struct.Vec3f, float, i32 }
%struct.PbrtCamera = type {
  i32, %struct.Transform, float, float,
  float, float, float, float,
  float, float, float, float,
  i32, i32, i32, %struct.Vec3f
}
; Returned by @pbrt_realistic_camera_sample_wi:
;   0:We (float scalar importance), 1:wi (unit dir from ref_p to lens),
;   2:pdf, 3:p_lens (world pos on lens), 4:p_raster (pixel coords), 5:valid
%struct.RealisticCameraWiSample = type { float, %struct.Vec3f, float, %struct.Vec3f, %struct.Vec2f, i32 }

; Lens element: curvatureRadius (m), thickness (m), eta, apertureRadius (m)
%struct.Bounds2f = type { float, float, float, float }
%struct.LensElement = type { float, float, float, float }
%struct.LensStack = type { [32 x %struct.LensElement], i32, float, float, [64 x %struct.Bounds2f], float, float, float } ; elems, count, rear_z, rear_r, exit_pupil_bounds, focus_dist, film_diag_m, orig_rear_z

@g_lens_stacks = internal global [16 x %struct.LensStack] zeroinitializer, align 8
@g_lens_cnt = internal global i32 0, align 4

declare ptr @pbrt_read_entire_file(ptr, ptr)
declare void @lml_free(ptr)
declare i32 @lml_parse_f32(ptr, ptr, ptr)
declare float @llvm.fabs.f32(float)
declare float @llvm.sqrt.f32(float)
declare float @llvm.minnum.f32(float, float)
declare float @llvm.maxnum.f32(float, float)
declare float @llvm.fmuladd.f32(float, float, float)

declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f, %struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f)
declare float @pbrt_vec3_dot(%struct.Vec3f, %struct.Vec3f)
declare float @pbrt_vec3_len_sq(%struct.Vec3f)
declare %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_point(ptr, %struct.Vec3f)
declare %struct.Vec3f @pbrt_mat4_apply_vec(ptr, %struct.Vec3f)
declare %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f)
declare i32 @pbrt_refract(%struct.Vec3f, %struct.Vec3f, float, ptr, ptr)
declare float @pbrt_radical_inverse_indexed(i32, i64)

; ============================================================================
; Parse .dat Lens File into @g_lens_stacks
; ============================================================================

define dso_local i32 @pbrt_realistic_lens_load(ptr %path, float %aperture_diam, float %focus_dist) nounwind {
entry:
  %flen = alloca i64, align 8
  %val = alloca float, align 4
  %endp = alloca ptr, align 8
  %row = alloca [4 x float], align 4

  %cnt0 = load atomic i32, ptr @g_lens_cnt seq_cst, align 4
  br label %cas_slot
cas_slot:
  %cnt = phi i32 [ %cnt0, %entry ], [ %cnt_cur, %try_claim ]
  %full = icmp sge i32 %cnt, 16
  br i1 %full, label %ret_neg, label %try_claim
try_claim:
  %cnt1 = add i32 %cnt, 1
  %cas = cmpxchg ptr @g_lens_cnt, i32 %cnt, i32 %cnt1 seq_cst seq_cst, align 4
  %cnt_cur = extractvalue { i32, i1 } %cas, 0
  %claimed = extractvalue { i32, i1 } %cas, 1
  br i1 %claimed, label %alloc_slot, label %cas_slot
ret_neg:
  ret i32 -1

alloc_slot:
  %lid = add i32 %cnt, 0
  %lid64 = sext i32 %lid to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %lid64
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rr_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 3
  %fd_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 5
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %orz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 7

  ; Default single biconvex thin lens fallback if file missing
  store i32 0, ptr %cnt_p, align 4
  store float 0x3FA99999A0000000, ptr %rz_p, align 4 ; 0.05m
  store float 0x3F8EB851E0000000, ptr %rr_p, align 4 ; 0.015m
  store float %focus_dist, ptr %fd_p, align 4
  store float 0x3FA1EB8520000000, ptr %diag_p, align 4 ; 0.035m
  store float 0x3FA99999A0000000, ptr %orz_p, align 4

  %no_p = icmp eq ptr %path, null
  br i1 %no_p, label %init_fallback, label %read_f

read_f:
  %buf = call ptr @pbrt_read_entire_file(ptr %path, ptr %flen)
  %no_b = icmp eq ptr %buf, null
  br i1 %no_b, label %init_fallback, label %parse_init

parse_init:
  %len = load i64, ptr %flen, align 8
  %end_buf = getelementptr i8, ptr %buf, i64 %len
  br label %line_loop

line_loop:
  %p = phi ptr [ %buf, %parse_init ], [ %p_next, %line_next ]
  %ne = phi i32 [ 0, %parse_init ], [ %ne_next, %line_next ]
  %eof = icmp uge ptr %p, %end_buf
  %maxed = icmp sge i32 %ne, 32
  %stop = or i1 %eof, %maxed
  br i1 %stop, label %parse_done, label %skip_ws

skip_ws:
  %pw = phi ptr [ %p, %line_loop ], [ %pw1, %ws_adv ]
  %ew = icmp uge ptr %pw, %end_buf
  br i1 %ew, label %parse_done, label %chk_ch
chk_ch:
  %ch = load i8, ptr %pw, align 1
  %is_sp = icmp eq i8 %ch, 32
  %is_tb = icmp eq i8 %ch, 9
  %is_cr = icmp eq i8 %ch, 13
  %is_nl = icmp eq i8 %ch, 10
  %w0 = or i1 %is_sp, %is_tb
  %w1 = or i1 %is_cr, %is_nl
  %ws = or i1 %w0, %w1
  br i1 %ws, label %ws_adv, label %chk_comment
ws_adv:
  %pw1 = getelementptr i8, ptr %pw, i64 1
  br label %skip_ws

chk_comment:
  %is_hash = icmp eq i8 %ch, 35 ; '#'
  br i1 %is_hash, label %skip_line, label %read_row

skip_line:
  %ps = phi ptr [ %pw, %chk_comment ], [ %ps1, %sl_adv ]
  %es = icmp uge ptr %ps, %end_buf
  br i1 %es, label %parse_done, label %sl_chk
sl_chk:
  %sc = load i8, ptr %ps, align 1
  %snl = icmp eq i8 %sc, 10
  %ps1 = getelementptr i8, ptr %ps, i64 1
  br i1 %snl, label %line_next_s, label %sl_adv
sl_adv:
  br label %skip_line
line_next_s:
  br label %line_next

read_row:
  br label %f_loop
f_loop:
  %fi = phi i32 [ 0, %read_row ], [ %fi1, %f_next ]
  %fp = phi ptr [ %pw, %read_row ], [ %fp_n, %f_next ]
  %fdone = icmp sge i32 %fi, 4
  br i1 %fdone, label %store_elem, label %f_ws
f_ws:
  %fw = phi ptr [ %fp, %f_loop ], [ %fw1, %f_ws_a ]
  %few = icmp uge ptr %fw, %end_buf
  br i1 %few, label %parse_done, label %f_ws_c
f_ws_c:
  %fc = load i8, ptr %fw, align 1
  %fsp = icmp eq i8 %fc, 32
  %ftb = icmp eq i8 %fc, 9
  %fws = or i1 %fsp, %ftb
  br i1 %fws, label %f_ws_a, label %f_parse
f_ws_a:
  %fw1 = getelementptr i8, ptr %fw, i64 1
  br label %f_ws
f_parse:
  %ok_f = call i32 @lml_parse_f32(ptr %fw, ptr %endp, ptr %val)
  %ok_b = icmp ne i32 %ok_f, 0
  br i1 %ok_b, label %f_next, label %skip_bad_line
f_next:
  %v = load float, ptr %val, align 4
  %fi64 = sext i32 %fi to i64
  %rp = getelementptr [4 x float], ptr %row, i64 0, i64 %fi64
  store float %v, ptr %rp, align 4
  %fp_n = load ptr, ptr %endp, align 8
  %fi1 = add i32 %fi, 1
  br label %f_loop

skip_bad_line:
  %pbl = phi ptr [ %fw, %f_parse ], [ %pbl1, %sbl_a ]
  %ebl = icmp uge ptr %pbl, %end_buf
  br i1 %ebl, label %parse_done, label %sbl_c
sbl_c:
  %blc = load i8, ptr %pbl, align 1
  %blnl = icmp eq i8 %blc, 10
  %pbl1 = getelementptr i8, ptr %pbl, i64 1
  br i1 %blnl, label %line_next_b, label %sbl_a
sbl_a:
  br label %skip_bad_line
line_next_b:
  br label %line_next

store_elem:
  %r0p = getelementptr [4 x float], ptr %row, i64 0, i64 0
  %r1p = getelementptr [4 x float], ptr %row, i64 0, i64 1
  %r2p = getelementptr [4 x float], ptr %row, i64 0, i64 2
  %r3p = getelementptr [4 x float], ptr %row, i64 0, i64 3
  %rad_mm = load float, ptr %r0p, align 4
  %thk_mm = load float, ptr %r1p, align 4
  %eta_v = load float, ptr %r2p, align 4
  %ap_mm = load float, ptr %r3p, align 4
  ; Convert mm -> m (* 0.001) and diameter -> radius (* 0.0005)
  %rad_m = fmul float %rad_mm, 0x3F50624DE0000000
  %thk_m = fmul float %thk_mm, 0x3F50624DE0000000
  %apr_m0 = fmul float %ap_mm, 0x3F40624DE0000000
  ; Clamp stop (rad == 0) to aperture_diam * 0.0005 if positive
  %is_stop = fcmp oeq float %rad_mm, 0.0
  %has_ap = fcmp ogt float %aperture_diam, 0.0
  %use_ap = and i1 %is_stop, %has_ap
  %req_r = fmul float %aperture_diam, 0x3F40624DE0000000
  %ap_cl = call float @llvm.minnum.f32(float %apr_m0, float %req_r)
  %apr_m = select i1 %use_ap, float %ap_cl, float %apr_m0

  %ne64 = sext i32 %ne to i64
  %ep = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %ne64
  %ef0 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 0
  %ef1 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 1
  %ef2 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 2
  %ef3 = getelementptr %struct.LensElement, ptr %ep, i64 0, i32 3
  store float %rad_m, ptr %ef0, align 4
  store float %thk_m, ptr %ef1, align 4
  store float %eta_v, ptr %ef2, align 4
  store float %apr_m, ptr %ef3, align 4
  %ne1 = add i32 %ne, 1
  br label %line_next

line_next:
  %p_next = phi ptr [ %ps1, %line_next_s ], [ %pbl1, %line_next_b ], [ %fp, %store_elem ]
  %ne_next = phi i32 [ %ne, %line_next_s ], [ %ne, %line_next_b ], [ %ne1, %store_elem ]
  br label %line_loop

parse_done:
  %ne_fin = phi i32 [ %ne, %line_loop ], [ %ne, %skip_ws ], [ %ne, %skip_line ], [ %ne, %f_ws ], [ %ne, %skip_bad_line ]
  call void @lml_free(ptr %buf)
  %has_el = icmp sgt i32 %ne_fin, 0
  br i1 %has_el, label %finalize_stack, label %init_fallback

init_fallback:
  ; Simple 50mm f/2.8 doublet fallback
  %e0 = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 0
  %e1 = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 1
  %e0_0 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 0
  %e0_1 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 1
  %e0_2 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 2
  %e0_3 = getelementptr %struct.LensElement, ptr %e0, i64 0, i32 3
  store float 0x3FA99999A0000000, ptr %e0_0, align 4 ; +50mm
  store float 0x3F747AE140000000, ptr %e0_1, align 4 ; 5mm
  store float 1.5, ptr %e0_2, align 4
  store float 0x3F8EB851E0000000, ptr %e0_3, align 4 ; 15mm
  %e1_0 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 0
  %e1_1 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 1
  %e1_2 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 2
  %e1_3 = getelementptr %struct.LensElement, ptr %e1, i64 0, i32 3
  store float 0xBFA99999A0000000, ptr %e1_0, align 4 ; -50mm
  store float 0x3FA99999A0000000, ptr %e1_1, align 4 ; 50mm back focus
  store float 1.0, ptr %e1_2, align 4
  store float 0x3F8EB851E0000000, ptr %e1_3, align 4
  store i32 2, ptr %cnt_p, align 4
  store float 0x3FA99999A0000000, ptr %rz_p, align 4
  store float 0x3F8EB851E0000000, ptr %rr_p, align 4
  store float 0x3FA99999A0000000, ptr %orz_p, align 4
  call void @focus_thick_lens(ptr %stk, float %focus_dist)
  call void @compute_exit_pupil_bounds(ptr %stk)
  ret i32 %lid

finalize_stack:
  store i32 %ne_fin, ptr %cnt_p, align 4
  %last_i = sub i32 %ne_fin, 1
  %last64 = sext i32 %last_i to i64
  %le = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %last64
  %lth_p = getelementptr %struct.LensElement, ptr %le, i64 0, i32 1
  %lap_p = getelementptr %struct.LensElement, ptr %le, i64 0, i32 3
  %lth = load float, ptr %lth_p, align 4
  %lap = load float, ptr %lap_p, align 4
  store float %lth, ptr %rz_p, align 4
  store float %lap, ptr %rr_p, align 4
  store float %lth, ptr %orz_p, align 4
  call void @focus_thick_lens(ptr %stk, float %focus_dist)
  call void @compute_exit_pupil_bounds(ptr %stk)
  ret i32 %lid
}

define dso_local void @pbrt_realistic_lens_set_diagonal(i32 %lens_id, float %diag_mm) nounwind {
entry:
  %ok0 = icmp sge i32 %lens_id, 0
  %ok1 = icmp slt i32 %lens_id, 16
  %ok_d = fcmp ogt float %diag_mm, 0.0
  %ok01 = and i1 %ok0, %ok1
  %ok = and i1 %ok01, %ok_d
  br i1 %ok, label %chk_chg, label %ret
chk_chg:
  %l64 = sext i32 %lens_id to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %l64
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %old_diag = load float, ptr %diag_p, align 4
  %diag_m = fmul float %diag_mm, 0x3F50624DE0000000
  %chg = fcmp one float %diag_m, %old_diag
  br i1 %chg, label %update, label %ret
update:
  store float %diag_m, ptr %diag_p, align 4
  %orz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 7
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %fd_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 5
  %orz = load float, ptr %orz_p, align 4
  store float %orz, ptr %rz_p, align 4
  %cnt = load i32, ptr %cnt_p, align 4
  %has_el = icmp sgt i32 %cnt, 0
  br i1 %has_el, label %rest_last, label %refocus
rest_last:
  %li = sub i32 %cnt, 1
  %li64 = sext i32 %li to i64
  %lth_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %li64, i32 1
  store float %orz, ptr %lth_p, align 4
  br label %refocus
refocus:
  %fdist = load float, ptr %fd_p, align 4
  call void @focus_thick_lens(ptr %stk, float %fdist)
  call void @compute_exit_pupil_bounds(ptr %stk)
  br label %ret
ret:
  ret void
}

define dso_local float @pbrt_realistic_lens_rear_z(i32 %lens_id) nounwind memory(read) {
entry:
  %ok0 = icmp sge i32 %lens_id, 0
  %ok1 = icmp slt i32 %lens_id, 16
  %ok = and i1 %ok0, %ok1
  br i1 %ok, label %ld, label %ret0
ld:
  %l64 = sext i32 %lens_id to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %l64
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rz = load float, ptr %rz_p, align 4
  ret float %rz
ret0:
  ret float 0.0
}

; Intersect ray with spherical lens element centered at (0, 0, zCenter) of radius R
define internal i32 @lens_intersect_sphere(float %R, float %zCenter, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %out_t, ptr %out_n) nounwind {
entry:
  %ox = extractvalue %struct.Vec3f %ro, 0
  %oy = extractvalue %struct.Vec3f %ro, 1
  %oz0 = extractvalue %struct.Vec3f %ro, 2
  %oz = fsub float %oz0, %zCenter
  %dx = extractvalue %struct.Vec3f %rd, 0
  %dy = extractvalue %struct.Vec3f %rd, 1
  %dz = extractvalue %struct.Vec3f %rd, 2

  %a0 = fmul float %dx, %dx
  %a1 = call float @llvm.fmuladd.f32(float %dy, float %dy, float %a0)
  %a = call float @llvm.fmuladd.f32(float %dz, float %dz, float %a1)
  %a_bad = fcmp ule float %a, 0.0
  br i1 %a_bad, label %miss, label %solve
solve:
  %b0 = fmul float %dx, %ox
  %b1 = call float @llvm.fmuladd.f32(float %dy, float %oy, float %b0)
  %b2 = call float @llvm.fmuladd.f32(float %dz, float %oz, float %b1)
  %b = fmul float 2.0, %b2
  %c0 = fmul float %ox, %ox
  %c1 = call float @llvm.fmuladd.f32(float %oy, float %oy, float %c0)
  %c2 = call float @llvm.fmuladd.f32(float %oz, float %oz, float %c1)
  %R2 = fmul float %R, %R
  %c = fsub float %c2, %R2

  %b2_d = fmul float %b, %b
  %ac4 = fmul float 4.0, %a
  %ac4c = fmul float %ac4, %c
  %disc = fsub float %b2_d, %ac4c
  %bad = fcmp ult float %disc, 0.0
  br i1 %bad, label %miss, label %roots

roots:
  %rdisc = call float @llvm.sqrt.f32(float %disc)
  %bn = fcmp olt float %b, 0.0
  %bmr = fsub float %b, %rdisc
  %bpr = fadd float %b, %rdisc
  %bs = select i1 %bn, float %bmr, float %bpr
  %q = fmul float -0.5, %bs
  %t0a = fdiv float %q, %a
  %qz = fcmp oeq float %q, 0.0
  %t1d = fdiv float %c, %q
  %t1a = select i1 %qz, float %t0a, float %t1d
  %sw = fcmp ogt float %t0a, %t1a
  %t0 = select i1 %sw, float %t1a, float %t0a
  %t1 = select i1 %sw, float %t0a, float %t1a

  ; Pick closer/further root depending on sign of ray.d.z and R (matching pbrt-v4)
  %dz_pos = fcmp ogt float %dz, 0.0
  %r_pos = fcmp ogt float %R, 0.0
  %use_closer = xor i1 %dz_pos, %r_pos
  %t = select i1 %use_closer, float %t0, float %t1
  %t_bad = fcmp ule float %t, 0.0
  br i1 %t_bad, label %miss, label %hit

hit:
  %hx = call float @llvm.fmuladd.f32(float %t, float %dx, float %ox)
  %hy = call float @llvm.fmuladd.f32(float %t, float %dy, float %oy)
  %hz = call float @llvm.fmuladd.f32(float %t, float %dz, float %oz)
  %n0 = call %struct.Vec3f @pbrt_vec3_make(float %hx, float %hy, float %hz)
  %n1 = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %n0)
  %dot = call float @pbrt_vec3_dot(%struct.Vec3f %n1, %struct.Vec3f %rd)
  %flip = fcmp ogt float %dot, 0.0
  %nn = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %n1)
  %nf = select i1 %flip, %struct.Vec3f %nn, %struct.Vec3f %n1
  store float %t, ptr %out_t, align 4
  store %struct.Vec3f %nf, ptr %out_n, align 4
  ret i32 1

miss:
  ret i32 0
}

; Trace ray from film (z=0) through lens stack (rear ne-1 .. front 0) in camera space (+z toward scene)
define internal i32 @trace_lenses_from_film(ptr %stk, %struct.Vec3f %ro_in, %struct.Vec3f %rd_in, ptr %out_ro, ptr %out_rd) nounwind {
entry:
  %t_a = alloca float, align 4
  %n_a = alloca %struct.Vec3f, align 4
  %wt_a = alloca %struct.Vec3f, align 4
  %etap_a = alloca float, align 4
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %ne = load i32, ptr %cnt_p, align 4
  %i_start = sub i32 %ne, 1
  br label %trace_loop

trace_loop:
  %ei = phi i32 [ %i_start, %entry ], [ %ei1, %trace_next ]
  %ro = phi %struct.Vec3f [ %ro_in, %entry ], [ %ro_n, %trace_next ]
  %rd = phi %struct.Vec3f [ %rd_in, %entry ], [ %rd_n, %trace_next ]
  %z_prev = phi float [ 0.0, %entry ], [ %z_el, %trace_next ]

  %done = icmp slt i32 %ei, 0
  br i1 %done, label %ok_out, label %trace_step

trace_step:
  %ei64 = sext i32 %ei to i64
  %el = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %ei64
  %f_rad = getelementptr %struct.LensElement, ptr %el, i64 0, i32 0
  %f_thk = getelementptr %struct.LensElement, ptr %el, i64 0, i32 1
  %f_eta = getelementptr %struct.LensElement, ptr %el, i64 0, i32 2
  %f_apr = getelementptr %struct.LensElement, ptr %el, i64 0, i32 3
  %rad = load float, ptr %f_rad, align 4
  %thk = load float, ptr %f_thk, align 4
  %eta_el = load float, ptr %f_eta, align 4
  %apr = load float, ptr %f_apr, align 4
  %z_el = fadd float %z_prev, %thk

  %is_stop = fcmp oeq float %rad, 0.0
  br i1 %is_stop, label %do_stop, label %do_sph

do_stop:
  %roz = extractvalue %struct.Vec3f %ro, 2
  %rdz = extractvalue %struct.Vec3f %rd, 2
  %dz_z = fcmp oeq float %rdz, 0.0
  br i1 %dz_z, label %fail, label %stop_t
stop_t:
  %dz_s = fsub float %z_el, %roz
  %ts = fdiv float %dz_s, %rdz
  %ts_bad = fcmp olt float %ts, 0.0
  br i1 %ts_bad, label %fail, label %stop_hit
stop_hit:
  %step_s = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %ts)
  %ph_s = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step_s)
  %sx = extractvalue %struct.Vec3f %ph_s, 0
  %sy = extractvalue %struct.Vec3f %ph_s, 1
  %r2_s0 = fmul float %sx, %sx
  %r2_s = call float @llvm.fmuladd.f32(float %sy, float %sy, float %r2_s0)
  %apr2_s = fmul float %apr, %apr
  %vig_s = fcmp ogt float %r2_s, %apr2_s
  br i1 %vig_s, label %fail, label %trace_next

do_sph:
  %zc = fsub float %z_el, %rad
  %hs = call i32 @lens_intersect_sphere(float %rad, float %zc, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %t_a, ptr %n_a)
  %ok_h = icmp ne i32 %hs, 0
  br i1 %ok_h, label %sph_hit, label %fail
sph_hit:
  %t_h = load float, ptr %t_a, align 4
  %n_h = load %struct.Vec3f, ptr %n_a, align 4
  %step_h = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %t_h)
  %ph_h = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step_h)
  %hx = extractvalue %struct.Vec3f %ph_h, 0
  %hy = extractvalue %struct.Vec3f %ph_h, 1
  %r2_h0 = fmul float %hx, %hx
  %r2_h = call float @llvm.fmuladd.f32(float %hy, float %hy, float %r2_h0)
  %apr2_h = fmul float %apr, %apr
  %vig_h = fcmp ogt float %r2_h, %apr2_h
  br i1 %vig_h, label %fail, label %sph_refract

sph_refract:
  %eim1 = sub i32 %ei, 1
  %is_front = icmp slt i32 %eim1, 0
  br i1 %is_front, label %eta_air, label %eta_prev
eta_air:
  br label %do_snell
eta_prev:
  %em64 = sext i32 %eim1 to i64
  %elp = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %em64
  %etap_p = getelementptr %struct.LensElement, ptr %elp, i64 0, i32 2
  %eta_p0 = load float, ptr %etap_p, align 4
  %ep_z = fcmp ole float %eta_p0, 0.0
  %eta_p = select i1 %ep_z, float 1.0, float %eta_p0
  br label %do_snell

do_snell:
  %eta_t = phi float [ 1.0, %eta_air ], [ %eta_p, %eta_prev ]
  %ei_z = fcmp ole float %eta_el, 0.0
  %eta_i = select i1 %ei_z, float 1.0, float %eta_el
  %eta_rel = fdiv float %eta_t, %eta_i
  %wo_l0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wo_l = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo_l0)
  %rok = call i32 @pbrt_refract(%struct.Vec3f %wo_l, %struct.Vec3f %n_h, float %eta_rel, ptr %etap_a, ptr %wt_a)
  %is_rok = icmp ne i32 %rok, 0
  br i1 %is_rok, label %snell_ok, label %fail
snell_ok:
  %rd_r = load %struct.Vec3f, ptr %wt_a, align 4
  br label %trace_next

trace_next:
  %ro_n = phi %struct.Vec3f [ %ph_s, %stop_hit ], [ %ph_h, %snell_ok ]
  %rd_n = phi %struct.Vec3f [ %rd, %stop_hit ], [ %rd_r, %snell_ok ]
  %ei1 = sub i32 %ei, 1
  br label %trace_loop

ok_out:
  store %struct.Vec3f %ro, ptr %out_ro, align 4
  store %struct.Vec3f %rd, ptr %out_rd, align 4
  ret i32 1
fail:
  ret i32 0
}

; Trace ray from scene (+z) through lens stack (front 0 .. rear ne-1) in camera space
define internal i32 @trace_lenses_from_scene(ptr %stk, %struct.Vec3f %ro_in, %struct.Vec3f %rd_in, float %front_z, ptr %out_ro, ptr %out_rd) nounwind {
entry:
  %t_a = alloca float, align 4
  %n_a = alloca %struct.Vec3f, align 4
  %wt_a = alloca %struct.Vec3f, align 4
  %etap_a = alloca float, align 4
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %ne = load i32, ptr %cnt_p, align 4
  br label %trace_loop

trace_loop:
  %ei = phi i32 [ 0, %entry ], [ %ei1, %trace_next ]
  %ro = phi %struct.Vec3f [ %ro_in, %entry ], [ %ro_n, %trace_next ]
  %rd = phi %struct.Vec3f [ %rd_in, %entry ], [ %rd_n, %trace_next ]
  %z_el = phi float [ %front_z, %entry ], [ %z_next, %trace_next ]

  %done = icmp sge i32 %ei, %ne
  br i1 %done, label %ok_out, label %trace_step

trace_step:
  %ei64 = sext i32 %ei to i64
  %el = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %ei64
  %f_rad = getelementptr %struct.LensElement, ptr %el, i64 0, i32 0
  %f_thk = getelementptr %struct.LensElement, ptr %el, i64 0, i32 1
  %f_eta = getelementptr %struct.LensElement, ptr %el, i64 0, i32 2
  %f_apr = getelementptr %struct.LensElement, ptr %el, i64 0, i32 3
  %rad = load float, ptr %f_rad, align 4
  %thk = load float, ptr %f_thk, align 4
  %eta_el = load float, ptr %f_eta, align 4
  %apr = load float, ptr %f_apr, align 4

  %is_stop = fcmp oeq float %rad, 0.0
  br i1 %is_stop, label %do_stop, label %do_sph

do_stop:
  %roz = extractvalue %struct.Vec3f %ro, 2
  %rdz = extractvalue %struct.Vec3f %rd, 2
  %dz_z = fcmp oeq float %rdz, 0.0
  br i1 %dz_z, label %fail, label %stop_t
stop_t:
  %dz_s = fsub float %z_el, %roz
  %ts = fdiv float %dz_s, %rdz
  %ts_bad = fcmp olt float %ts, 0.0
  br i1 %ts_bad, label %fail, label %stop_hit
stop_hit:
  %step_s = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %ts)
  %ph_s = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step_s)
  %sx = extractvalue %struct.Vec3f %ph_s, 0
  %sy = extractvalue %struct.Vec3f %ph_s, 1
  %r2_s0 = fmul float %sx, %sx
  %r2_s = call float @llvm.fmuladd.f32(float %sy, float %sy, float %r2_s0)
  %apr2_s = fmul float %apr, %apr
  %vig_s = fcmp ogt float %r2_s, %apr2_s
  br i1 %vig_s, label %fail, label %trace_next

do_sph:
  %zc = fsub float %z_el, %rad
  %hs = call i32 @lens_intersect_sphere(float %rad, float %zc, %struct.Vec3f %ro, %struct.Vec3f %rd, ptr %t_a, ptr %n_a)
  %ok_h = icmp ne i32 %hs, 0
  br i1 %ok_h, label %sph_hit, label %fail
sph_hit:
  %t_h = load float, ptr %t_a, align 4
  %n_h = load %struct.Vec3f, ptr %n_a, align 4
  %step_h = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %rd, float %t_h)
  %ph_h = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %ro, %struct.Vec3f %step_h)
  %hx = extractvalue %struct.Vec3f %ph_h, 0
  %hy = extractvalue %struct.Vec3f %ph_h, 1
  %r2_h0 = fmul float %hx, %hx
  %r2_h = call float @llvm.fmuladd.f32(float %hy, float %hy, float %r2_h0)
  %apr2_h = fmul float %apr, %apr
  %vig_h = fcmp ogt float %r2_h, %apr2_h
  br i1 %vig_h, label %fail, label %sph_refract

sph_refract:
  %is_first = icmp eq i32 %ei, 0
  br i1 %is_first, label %eta_i_air, label %eta_i_prev
eta_i_air:
  br label %do_snell
eta_i_prev:
  %eim1 = sub i32 %ei, 1
  %em64 = sext i32 %eim1 to i64
  %elp = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %em64
  %etap_p = getelementptr %struct.LensElement, ptr %elp, i64 0, i32 2
  %eta_p0 = load float, ptr %etap_p, align 4
  %ep_z = fcmp ole float %eta_p0, 0.0
  %eta_p = select i1 %ep_z, float 1.0, float %eta_p0
  br label %do_snell

do_snell:
  %eta_i = phi float [ 1.0, %eta_i_air ], [ %eta_p, %eta_i_prev ]
  %et_z = fcmp ole float %eta_el, 0.0
  %eta_t = select i1 %et_z, float 1.0, float %eta_el
  %eta_rel = fdiv float %eta_t, %eta_i
  %wo_l0 = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %rd)
  %wo_l = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wo_l0)
  %rok = call i32 @pbrt_refract(%struct.Vec3f %wo_l, %struct.Vec3f %n_h, float %eta_rel, ptr %etap_a, ptr %wt_a)
  %is_rok = icmp ne i32 %rok, 0
  br i1 %is_rok, label %snell_ok, label %fail
snell_ok:
  %rd_r = load %struct.Vec3f, ptr %wt_a, align 4
  br label %trace_next

trace_next:
  %ro_n = phi %struct.Vec3f [ %ph_s, %stop_hit ], [ %ph_h, %snell_ok ]
  %rd_n = phi %struct.Vec3f [ %rd, %stop_hit ], [ %rd_r, %snell_ok ]
  %z_next = fsub float %z_el, %thk
  %ei1 = add i32 %ei, 1
  br label %trace_loop

ok_out:
  store %struct.Vec3f %ro, ptr %out_ro, align 4
  store %struct.Vec3f %rd, ptr %out_rd, align 4
  ret i32 1
fail:
  ret i32 0
}

; Thick-lens autofocus matching pbrt-v4 RealisticCamera::FocusThickLens(focusDistance)
define internal void @focus_thick_lens(ptr %stk, float %focus_dist) nounwind {
entry:
  %ro1 = alloca %struct.Vec3f, align 4
  %rd1 = alloca %struct.Vec3f, align 4
  %ro2 = alloca %struct.Vec3f, align 4
  %rd2 = alloca %struct.Vec3f, align 4

  %fd_ok = fcmp ogt float %focus_dist, 0.0
  br i1 %fd_ok, label %chk_ne, label %ret
chk_ne:
  %cnt_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 1
  %ne = load i32, ptr %cnt_p, align 4
  %has_el = icmp sgt i32 %ne, 0
  br i1 %has_el, label %sum_z, label %ret

sum_z:
  br label %z_loop
z_loop:
  %zi = phi i32 [ 0, %sum_z ], [ %zi1, %z_loop ]
  %fz_acc = phi float [ 0.0, %sum_z ], [ %fz_acc1, %z_loop ]
  %zi64 = sext i32 %zi to i64
  %zp = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %zi64, i32 1
  %zth = load float, ptr %zp, align 4
  %fz_acc1 = fadd float %fz_acc, %zth
  %zi1 = add i32 %zi, 1
  %zmore = icmp slt i32 %zi1, %ne
  br i1 %zmore, label %z_loop, label %trace_parax

trace_parax:
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rear_z = load float, ptr %rz_p, align 4
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %film_diag = load float, ptr %diag_p, align 4
  ; Paraxial height x = 0.001 * film_diag
  %parax_x = fmul float %film_diag, 0x3F50624DE0000000
  %z_sc = fadd float %fz_acc1, 1.0
  %ro_sc = call %struct.Vec3f @pbrt_vec3_make(float %parax_x, float 0.0, float %z_sc)
  %rd_sc = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float -1.0)
  %ok1 = call i32 @trace_lenses_from_scene(ptr %stk, %struct.Vec3f %ro_sc, %struct.Vec3f %rd_sc, float %fz_acc1, ptr %ro1, ptr %rd1)
  %b1 = icmp ne i32 %ok1, 0
  br i1 %b1, label %trace_2, label %ret

trace_2:
  %z_fl = fsub float %rear_z, 1.0
  %ro_fl = call %struct.Vec3f @pbrt_vec3_make(float %parax_x, float 0.0, float %z_fl)
  %rd_fl = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 1.0)
  %ok2 = call i32 @trace_lenses_from_film(ptr %stk, %struct.Vec3f %ro_fl, %struct.Vec3f %rd_fl, ptr %ro2, ptr %rd2)
  %b2 = icmp ne i32 %ok2, 0
  br i1 %b2, label %cardinal, label %ret

cardinal:
  %o1 = load %struct.Vec3f, ptr %ro1, align 4
  %d1 = load %struct.Vec3f, ptr %rd1, align 4
  %o2 = load %struct.Vec3f, ptr %ro2, align 4
  %d2 = load %struct.Vec3f, ptr %rd2, align 4
  %d1x = extractvalue %struct.Vec3f %d1, 0
  %d2x = extractvalue %struct.Vec3f %d2, 0
  %ad1x = call float @llvm.fabs.f32(float %d1x)
  %ad2x = call float @llvm.fabs.f32(float %d2x)
  %g1 = fcmp ogt float %ad1x, 0x3D71979980000000 ; 1e-12
  %g2 = fcmp ogt float %ad2x, 0x3D71979980000000
  %gd = and i1 %g1, %g2
  br i1 %gd, label %solve_focus, label %ret

solve_focus:
  %o1x = extractvalue %struct.Vec3f %o1, 0
  %o1z = extractvalue %struct.Vec3f %o1, 2
  %d1z = extractvalue %struct.Vec3f %d1, 2
  %no1x = fneg float %o1x
  %tf0 = fdiv float %no1x, %d1x
  %fz0_p = call float @llvm.fmuladd.f32(float %tf0, float %d1z, float %o1z)
  %fz0 = fneg float %fz0_p
  %dx0 = fsub float %parax_x, %o1x
  %tp0 = fdiv float %dx0, %d1x
  %pz0_p = call float @llvm.fmuladd.f32(float %tp0, float %d1z, float %o1z)
  %pz0 = fneg float %pz0_p

  %o2x = extractvalue %struct.Vec3f %o2, 0
  %o2z = extractvalue %struct.Vec3f %o2, 2
  %d2z = extractvalue %struct.Vec3f %d2, 2
  %dx1 = fsub float %parax_x, %o2x
  %tp1 = fdiv float %dx1, %d2x
  %pz1_p = call float @llvm.fmuladd.f32(float %tp1, float %d2z, float %o2z)
  %pz1 = fneg float %pz1_p

  ; f = fz0 - pz0; z = -focus_dist; c = (pz1 - z - pz0)*(pz1 - z - 4*f - pz0)
  %f_len = fsub float %fz0, %pz0
  %z_tgt = fneg float %focus_dist
  %t_a0 = fsub float %pz1, %z_tgt
  %t_a = fsub float %t_a0, %pz0
  %f4 = fmul float 4.0, %f_len
  %t_b = fsub float %t_a, %f4
  %c_val = fmul float %t_a, %t_b
  %c_pos = fcmp ogt float %c_val, 0.0
  br i1 %c_pos, label %apply_delta, label %ret

apply_delta:
  %rc = call float @llvm.sqrt.f32(float %c_val)
  %num0 = fadd float %t_a0, %pz0
  %num1 = fsub float %num0, %rc
  %delta = fmul float 0.5, %num1
  %new_rz = fadd float %rear_z, %delta
  %rz_pos = fcmp ogt float %new_rz, 0x3F50624DE0000000 ; > 1mm
  br i1 %rz_pos, label %store_rz, label %ret

store_rz:
  %last_i = sub i32 %ne, 1
  %last64 = sext i32 %last_i to i64
  %last_th_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 0, i64 %last64, i32 1
  store float %new_rz, ptr %last_th_p, align 4
  store float %new_rz, ptr %rz_p, align 4
  br label %ret

ret:
  ret void
}

define internal %struct.Bounds2f @bound_exit_pupil(ptr %stk, float %film_x0, float %film_x1) nounwind {
entry:
  %ro_tmp = alloca %struct.Vec3f, align 4
  %rd_tmp = alloca %struct.Vec3f, align 4
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rr_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 3
  %rear_z = load float, ptr %rz_p, align 4
  %rear_r = load float, ptr %rr_p, align 4
  %proj_r = fmul float %rear_r, 1.5
  %proj_w = fmul float %proj_r, 2.0
  %neg_proj_r = fneg float %proj_r
  %fx_span = fsub float %film_x1, %film_x0
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %min_x = phi float [ 0x7FF0000000000000, %entry ], [ %min_x_n, %next ]
  %min_y = phi float [ 0x7FF0000000000000, %entry ], [ %min_y_n, %next ]
  %max_x = phi float [ 0xFFF0000000000000, %entry ], [ %max_x_n, %next ]
  %max_y = phi float [ 0xFFF0000000000000, %entry ], [ %max_y_n, %next ]
  %done = icmp sge i32 %i, 65536
  br i1 %done, label %finish, label %step

step:
  %i64 = zext nneg i32 %i to i64
  %u0 = call float @pbrt_radical_inverse_indexed(i32 0, i64 %i64)
  %u1 = call float @pbrt_radical_inverse_indexed(i32 1, i64 %i64)
  %rx = call float @llvm.fmuladd.f32(float %u0, float %proj_w, float %neg_proj_r)
  %ry = call float @llvm.fmuladd.f32(float %u1, float %proj_w, float %neg_proj_r)
  %in_x0 = fcmp oge float %rx, %min_x
  %in_x1 = fcmp ole float %rx, %max_x
  %in_y0 = fcmp oge float %ry, %min_y
  %in_y1 = fcmp ole float %ry, %max_y
  %in_x = and i1 %in_x0, %in_x1
  %in_y = and i1 %in_y0, %in_y1
  %inside = and i1 %in_x, %in_y
  br i1 %inside, label %next, label %trace

trace:
  %iflt = sitofp i32 %i to float
  %ihalf = fadd float %iflt, 0.5
  %t_fx = fdiv float %ihalf, 65536.0
  %fx = call float @llvm.fmuladd.f32(float %t_fx, float %fx_span, float %film_x0)
  %pf = call %struct.Vec3f @pbrt_vec3_make(float %fx, float 0.0, float 0.0)
  %pr = call %struct.Vec3f @pbrt_vec3_make(float %rx, float %ry, float %rear_z)
  %d0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pr, %struct.Vec3f %pf)
  %d = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d0)
  %tr_ok = call i32 @trace_lenses_from_film(ptr %stk, %struct.Vec3f %pf, %struct.Vec3f %d, ptr %ro_tmp, ptr %rd_tmp)
  %hit = icmp ne i32 %tr_ok, 0
  br i1 %hit, label %expand_b, label %next

expand_b:
  %nx0 = call float @llvm.minnum.f32(float %min_x, float %rx)
  %ny0 = call float @llvm.minnum.f32(float %min_y, float %ry)
  %nx1 = call float @llvm.maxnum.f32(float %max_x, float %rx)
  %ny1 = call float @llvm.maxnum.f32(float %max_y, float %ry)
  br label %next

next:
  %min_x_n = phi float [ %min_x, %step ], [ %min_x, %trace ], [ %nx0, %expand_b ]
  %min_y_n = phi float [ %min_y, %step ], [ %min_y, %trace ], [ %ny0, %expand_b ]
  %max_x_n = phi float [ %max_x, %step ], [ %max_x, %trace ], [ %nx1, %expand_b ]
  %max_y_n = phi float [ %max_y, %step ], [ %max_y, %trace ], [ %ny1, %expand_b ]
  %i1 = add i32 %i, 1
  br label %loop

finish:
  %vx = fcmp ole float %min_x, %max_x
  %vy = fcmp ole float %min_y, %max_y
  %valid = and i1 %vx, %vy
  br i1 %valid, label %pad_b, label %ret_empty

pad_b:
  %pw2 = fmul float %proj_w, %proj_w
  %d2 = fadd float %pw2, %pw2
  %diag = call float @llvm.sqrt.f32(float %d2)
  %exp2 = fmul float %diag, 2.0
  %exp = fdiv float %exp2, 256.0
  %bx0 = fsub float %min_x, %exp
  %by0 = fsub float %min_y, %exp
  %bx1 = fadd float %max_x, %exp
  %by1 = fadd float %max_y, %exp
  %b0 = insertvalue %struct.Bounds2f poison, float %bx0, 0
  %b1 = insertvalue %struct.Bounds2f %b0, float %by0, 1
  %b2 = insertvalue %struct.Bounds2f %b1, float %bx1, 2
  %b3 = insertvalue %struct.Bounds2f %b2, float %by1, 3
  ret %struct.Bounds2f %b3

ret_empty:
  %e0 = insertvalue %struct.Bounds2f poison, float 1.0, 0
  %e1 = insertvalue %struct.Bounds2f %e0, float 1.0, 1
  %e2 = insertvalue %struct.Bounds2f %e1, float -1.0, 2
  %e3 = insertvalue %struct.Bounds2f %e2, float -1.0, 3
  ret %struct.Bounds2f %e3
}

define internal void @compute_exit_pupil_bounds(ptr %stk) nounwind {
entry:
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %film_diag = load float, ptr %diag_p, align 4
  %half_diag = fmul float %film_diag, 0.5
  br label %loop
loop:
  %bi = phi i32 [ 0, %entry ], [ %bi1, %loop ]
  %bif = sitofp i32 %bi to float
  %bi1 = add i32 %bi, 1
  %bi1f = sitofp i32 %bi1 to float
  %t0 = fdiv float %bif, 64.0
  %t1 = fdiv float %bi1f, 64.0
  %r0 = fmul float %t0, %half_diag
  %r1 = fmul float %t1, %half_diag
  %pb = call %struct.Bounds2f @bound_exit_pupil(ptr %stk, float %r0, float %r1)
  %bi64 = zext nneg i32 %bi to i64
  %dst = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 4, i64 %bi64
  store %struct.Bounds2f %pb, ptr %dst, align 4
  %more = icmp slt i32 %bi1, 64
  br i1 %more, label %loop, label %done
done:
  ret void
}

define dso_local %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr %cam, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id, ptr %out_weight) nounwind {
entry:
  %ro_out = alloca %struct.Vec3f, align 4
  %rd_out = alloca %struct.Vec3f, align 4

  %f1 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  %m_p = getelementptr %struct.Transform, ptr %f1, i64 0, i32 0
  %f12 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13
  %rx = load i32, ptr %f12, align 4
  %ry = load i32, ptr %f13, align 4

  %lid_ok0 = icmp sge i32 %lens_id, 0
  %lid_ok1 = icmp slt i32 %lens_id, 16
  %lid_ok = and i1 %lid_ok0, %lid_ok1
  br i1 %lid_ok, label %go, label %ret_zero

go:
  %l64 = sext i32 %lens_id to i64
  %stk = getelementptr [16 x %struct.LensStack], ptr @g_lens_stacks, i64 0, i64 %l64
  %rz_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 2
  %rear_z = load float, ptr %rz_p, align 4

  ; Map pixel onto 35mm physical film plane at z = 0 (inverted image on sensor, matching pbrt-v4)
  %px = extractvalue %struct.Vec2f %p_film, 0
  %py = extractvalue %struct.Vec2f %p_film, 1
  %rxf = sitofp i32 %rx to float
  %ryf = sitofp i32 %ry to float
  %diag_px0 = fmul float %rxf, %rxf
  %diag_px1 = call float @llvm.fmuladd.f32(float %ryf, float %ryf, float %diag_px0)
  %diag_px = call float @llvm.sqrt.f32(float %diag_px1)
  %diag_bad = fcmp ule float %diag_px, 0.0
  br i1 %diag_bad, label %ret_zero, label %go_diag

go_diag:
  %diag_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 6
  %film_diag = load float, ptr %diag_p, align 4
  %mm_per_px = fdiv float %film_diag, %diag_px
  %cx_px = fmul float 0.5, %rxf
  %cy_px = fmul float 0.5, %ryf
  %dx_px = fsub float %cx_px, %px
  %dy_px = fsub float %py, %cy_px
  %fx = fmul float %dx_px, %mm_per_px
  %fy = fmul float %dy_px, %mm_per_px
  %p_sens = call %struct.Vec3f @pbrt_vec3_make(float %fx, float %fy, float 0.0)

  ; Sample exit pupil bound for radial bin of p_sens (matching v4 SampleExitPupil)
  %rf2_0 = fmul float %fx, %fx
  %rf2 = call float @llvm.fmuladd.f32(float %fy, float %fy, float %rf2_0)
  %r_film = call float @llvm.sqrt.f32(float %rf2)
  %half_diag = fmul float %film_diag, 0.5
  %bin_f0 = fdiv float %r_film, %half_diag
  %bin_f = fmul float %bin_f0, 64.0
  %bin_i0 = fptosi float %bin_f to i32
  %bin_lo = icmp slt i32 %bin_i0, 0
  %bin_i1 = select i1 %bin_lo, i32 0, i32 %bin_i0
  %bin_hi = icmp sgt i32 %bin_i1, 63
  %r_idx = select i1 %bin_hi, i32 63, i32 %bin_i1
  %r_idx64 = zext nneg i32 %r_idx to i64
  %pb_p = getelementptr %struct.LensStack, ptr %stk, i64 0, i32 4, i64 %r_idx64
  %pb = load %struct.Bounds2f, ptr %pb_p, align 4
  %bx0 = extractvalue %struct.Bounds2f %pb, 0
  %by0 = extractvalue %struct.Bounds2f %pb, 1
  %bx1 = extractvalue %struct.Bounds2f %pb, 2
  %by1 = extractvalue %struct.Bounds2f %pb, 3
  %bdx = fsub float %bx1, %bx0
  %bdy = fsub float %by1, %by0
  %area = fmul float %bdx, %bdy
  %dx_ok = fcmp ogt float %bdx, 0.0
  %dy_ok = fcmp ogt float %bdy, 0.0
  %ar_ok = fcmp ogt float %area, 0.0
  %pb_ok0 = and i1 %dx_ok, %dy_ok
  %pb_ok = and i1 %pb_ok0, %ar_ok
  br i1 %pb_ok, label %sample_pupil, label %ret_zero

sample_pupil:
  %pdf_ep = fdiv float 1.0, %area
  %ux = extractvalue %struct.Vec2f %u_lens, 0
  %uy = extractvalue %struct.Vec2f %u_lens, 1
  %plx = call float @llvm.fmuladd.f32(float %ux, float %bdx, float %bx0)
  %ply = call float @llvm.fmuladd.f32(float %uy, float %bdy, float %by0)
  %rf_nz = fcmp one float %r_film, 0.0
  %sin_raw = fdiv float %fy, %r_film
  %cos_raw = fdiv float %fx, %r_film
  %sin_t = select i1 %rf_nz, float %sin_raw, float 0.0
  %cos_t = select i1 %rf_nz, float %cos_raw, float 1.0
  %nsin_t = fneg float %sin_t
  %rot_x0 = fmul float %nsin_t, %ply
  %rot_x = call float @llvm.fmuladd.f32(float %cos_t, float %plx, float %rot_x0)
  %rot_y0 = fmul float %cos_t, %ply
  %rot_y = call float @llvm.fmuladd.f32(float %sin_t, float %plx, float %rot_y0)
  %p_pupil = call %struct.Vec3f @pbrt_vec3_make(float %rot_x, float %rot_y, float %rear_z)
  %d_init0 = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %p_pupil, %struct.Vec3f %p_sens)
  %d_init = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %d_init0)

  %tr_ok = call i32 @trace_lenses_from_film(ptr %stk, %struct.Vec3f %p_sens, %struct.Vec3f %d_init, ptr %ro_out, ptr %rd_out)
  %ok_tr = icmp ne i32 %tr_ok, 0
  br i1 %ok_tr, label %to_world, label %ret_zero

to_world:
  %has_ow = icmp ne ptr %out_weight, null
  br i1 %has_ow, label %store_w, label %emit_ray

store_w:
  %cos_th = extractvalue %struct.Vec3f %d_init, 2
  %c2 = fmul float %cos_th, %cos_th
  %c4 = fmul float %c2, %c2
  %rear_z2 = fmul float %rear_z, %rear_z
  %w_den = fmul float %pdf_ep, %rear_z2
  %w_ok = fcmp ogt float %w_den, 0.0
  %w_raw = fdiv float %c4, %w_den
  %w_val = select i1 %w_ok, float %w_raw, float 0.0
  store float %w_val, ptr %out_weight, align 4
  br label %emit_ray

emit_ray:
  %ro = load %struct.Vec3f, ptr %ro_out, align 4
  %rd = load %struct.Vec3f, ptr %rd_out, align 4
  %ow = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m_p, %struct.Vec3f %ro)
  %dw0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %m_p, %struct.Vec3f %rd)
  %dw = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dw0)
  %r0 = insertvalue %struct.Ray undef, %struct.Vec3f %ow, 0
  %r1 = insertvalue %struct.Ray %r0, %struct.Vec3f %dw, 1
  %r2 = insertvalue %struct.Ray %r1, float %time, 2
  %r3 = insertvalue %struct.Ray %r2, i32 %med_id, 3
  ret %struct.Ray %r3

ret_zero:
  ; Vignetted ray: weight 0 and direction zero -> rejected by integrators/BVH -> pure black
  %has_owz = icmp ne ptr %out_weight, null
  br i1 %has_owz, label %store_wz, label %ret_z_ray
store_wz:
  store float 0.0, ptr %out_weight, align 4
  br label %ret_z_ray
ret_z_ray:
  %rz0 = insertvalue %struct.Ray undef, %struct.Vec3f zeroinitializer, 0
  %rz1 = insertvalue %struct.Ray %rz0, %struct.Vec3f zeroinitializer, 1
  %rz2 = insertvalue %struct.Ray %rz1, float %time, 2
  %rz3 = insertvalue %struct.Ray %rz2, i32 %med_id, 3
  ret %struct.Ray %rz3
}

define dso_local %struct.Ray @pbrt_realistic_generate_ray(ptr %cam, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id) nounwind {
entry:
  %r = call %struct.Ray @pbrt_realistic_generate_ray_weighted(ptr %cam, i32 %lens_id, %struct.Vec2f %p_film, %struct.Vec2f %u_lens, float %time, i32 %med_id, ptr null)
  ret %struct.Ray %r
}

; ============================================================================
; RealisticCamera Helper SampleWi & PDF_We (distinct from Phase 7 BDPT symbols)
; ============================================================================

define dso_local %struct.RealisticCameraWiSample @pbrt_realistic_camera_sample_wi(ptr %cam, %struct.Vec3f %ref_p, %struct.Vec2f %u_lens) nounwind memory(read) {
entry:
  %f0 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  %m = getelementptr %struct.Transform, ptr %f1, i64 0, i32 0
  %mi = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8
  %f9 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 9
  %f12 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 12
  %f13 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 13

  %kind = load i32, ptr %f0, align 4
  %th = load float, ptr %f3, align 4
  %sx0 = load float, ptr %f4, align 4
  %sx1 = load float, ptr %f5, align 4
  %sy0 = load float, ptr %f6, align 4
  %sy1 = load float, ptr %f7, align 4
  %lens_r = load float, ptr %f8, align 4
  %focal_d = load float, ptr %f9, align 4
  %rx = load i32, ptr %f12, align 4
  %ry = load i32, ptr %f13, align 4

  ; Sample point on camera lens in camera space
  %has_dof = fcmp ogt float %lens_r, 0.0
  br i1 %has_dof, label %dof_pt, label %pin_pt
dof_pt:
  %dsk = call %struct.Vec2f @pbrt_sample_uniform_disk_concentric(%struct.Vec2f %u_lens)
  %lx0 = extractvalue %struct.Vec2f %dsk, 0
  %ly0 = extractvalue %struct.Vec2f %dsk, 1
  %lx = fmul float %lx0, %lens_r
  %ly = fmul float %ly0, %lens_r
  %pl_c_d = call %struct.Vec3f @pbrt_vec3_make(float %lx, float %ly, float 0.0)
  %lr2 = fmul float %lens_r, %lens_r
  %la_d = fmul float 0x400921FB60000000, %lr2
  br label %got_lens
pin_pt:
  %pl_c_p = call %struct.Vec3f @pbrt_vec3_make(float 0.0, float 0.0, float 0.0)
  br label %got_lens

got_lens:
  %pl_c = phi %struct.Vec3f [ %pl_c_d, %dof_pt ], [ %pl_c_p, %pin_pt ]
  %lens_area = phi float [ %la_d, %dof_pt ], [ 1.0, %pin_pt ]
  %pl_w = call %struct.Vec3f @pbrt_mat4_apply_point(ptr %m, %struct.Vec3f %pl_c)
  %dv = call %struct.Vec3f @pbrt_vec3_sub(%struct.Vec3f %pl_w, %struct.Vec3f %ref_p)
  %d2 = call float @pbrt_vec3_len_sq(%struct.Vec3f %dv)
  %zd = fcmp ule float %d2, 0.0
  br i1 %zd, label %fail, label %proj

proj:
  %wi = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %dv)
  ; Ray from lens toward ref_p in camera space: w_cam = mi * (-wi)
  %nwi = call %struct.Vec3f @pbrt_vec3_neg(%struct.Vec3f %wi)
  %w_cam0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi, %struct.Vec3f %nwi)
  %w_cam = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %w_cam0)
  %cos_th = extractvalue %struct.Vec3f %w_cam, 2
  %behind = fcmp ule float %cos_th, 0.0
  br i1 %behind, label %fail, label %map_raster

map_raster:
  ; Perspective camera projection to pixel raster
  %ft = select i1 %has_dof, float %focal_d, float 1.0
  %t_foc = fdiv float %ft, %cos_th
  %st_f = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %w_cam, float %t_foc)
  %pfoc = call %struct.Vec3f @pbrt_vec3_add(%struct.Vec3f %pl_c, %struct.Vec3f %st_f)
  %pfx = extractvalue %struct.Vec3f %pfoc, 0
  %pfy = extractvalue %struct.Vec3f %pfoc, 1
  %pfz = extractvalue %struct.Vec3f %pfoc, 2
  %zth = fmul float %pfz, %th
  %dsx = fsub float %sx1, %sx0
  %dsy = fsub float %sy1, %sy0
  %zth_b = fcmp ueq float %zth, 0.0
  %dsx_b = fcmp ueq float %dsx, 0.0
  %dsy_b = fcmp ueq float %dsy, 0.0
  %mr0 = or i1 %zth_b, %dsx_b
  %mr_bad = or i1 %mr0, %dsy_b
  br i1 %mr_bad, label %fail, label %map_ok
map_ok:
  %sx = fdiv float %pfx, %zth
  %sy = fdiv float %pfy, %zth
  %nx0 = fsub float %sx, %sx0
  %nx = fdiv float %nx0, %dsx
  %ny0 = fsub float %sy1, %sy
  %ny = fdiv float %ny0, %dsy
  %ox0 = fcmp ult float %nx, 0.0
  %ox1 = fcmp uge float %nx, 1.0
  %oy0 = fcmp ult float %ny, 0.0
  %oy1 = fcmp uge float %ny, 1.0
  %ox = or i1 %ox0, %ox1
  %oy = or i1 %oy0, %oy1
  %oob = or i1 %ox, %oy
  br i1 %oob, label %fail, label %emit

emit:
  %rxf = sitofp i32 %rx to float
  %ryf = sitofp i32 %ry to float
  %px = fmul float %nx, %rxf
  %py = fmul float %ny, %ryf
  %pr0 = insertvalue %struct.Vec2f undef, float %px, 0
  %pr = insertvalue %struct.Vec2f %pr0, float %py, 1

  ; Image plane area A at z=1: A = (sx1-sx0)*th * (sy1-sy0)*th
  %aw = fmul float %dsx, %th
  %ah = fmul float %dsy, %th
  %A_img = fmul float %aw, %ah
  %c2 = fmul float %cos_th, %cos_th
  %c4 = fmul float %c2, %c2
  %den_we0 = fmul float %A_img, %lens_area
  %den_we = fmul float %den_we0, %c4
  %We = fdiv float 1.0, %den_we
  %den_pdf = fmul float %lens_area, %cos_th
  %pdf = fdiv float %d2, %den_pdf

  %r0 = insertvalue %struct.RealisticCameraWiSample undef, float %We, 0
  %r1 = insertvalue %struct.RealisticCameraWiSample %r0, %struct.Vec3f %wi, 1
  %r2 = insertvalue %struct.RealisticCameraWiSample %r1, float %pdf, 2
  %r3 = insertvalue %struct.RealisticCameraWiSample %r2, %struct.Vec3f %pl_w, 3
  %r4 = insertvalue %struct.RealisticCameraWiSample %r3, %struct.Vec2f %pr, 4
  %r5 = insertvalue %struct.RealisticCameraWiSample %r4, i32 1, 5
  ret %struct.RealisticCameraWiSample %r5

fail:
  ret %struct.RealisticCameraWiSample zeroinitializer
}

; Camera::PDF_We helper
define dso_local void @pbrt_realistic_camera_pdf_we(ptr %cam, %struct.Vec3f %rd_w, ptr %out_pdf_pos, ptr %out_pdf_dir) nounwind {
entry:
  %f1 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 1
  %mi = getelementptr %struct.Transform, ptr %f1, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 7
  %f8 = getelementptr %struct.PbrtCamera, ptr %cam, i64 0, i32 8

  %th = load float, ptr %f3, align 4
  %sx0 = load float, ptr %f4, align 4
  %sx1 = load float, ptr %f5, align 4
  %sy0 = load float, ptr %f6, align 4
  %sy1 = load float, ptr %f7, align 4
  %lens_r = load float, ptr %f8, align 4

  %wc0 = call %struct.Vec3f @pbrt_mat4_apply_vec(ptr %mi, %struct.Vec3f %rd_w)
  %wc = call %struct.Vec3f @pbrt_vec3_normalize(%struct.Vec3f %wc0)
  %ct = extractvalue %struct.Vec3f %wc, 2
  %bad = fcmp ule float %ct, 0.0
  br i1 %bad, label %ret0, label %ok

ret0:
  store float 0.0, ptr %out_pdf_pos, align 4
  store float 0.0, ptr %out_pdf_dir, align 4
  ret void

ok:
  %has_dof = fcmp ogt float %lens_r, 0.0
  %lr2 = fmul float %lens_r, %lens_r
  %la_d = fmul float 0x400921FB60000000, %lr2
  %la = select i1 %has_dof, float %la_d, float 1.0
  %dsx = fsub float %sx1, %sx0
  %dsy = fsub float %sy1, %sy0
  %aw = fmul float %dsx, %th
  %ah = fmul float %dsy, %th
  %A_img = fmul float %aw, %ah
  %c3_0 = fmul float %ct, %ct
  %c3 = fmul float %c3_0, %ct
  %den = fmul float %A_img, %c3
  %den_bad = fcmp ule float %den, 0.0
  br i1 %den_bad, label %ret0, label %ok_div
ok_div:
  %ppos = fdiv float 1.0, %la
  %pdir = fdiv float 1.0, %den
  store float %ppos, ptr %out_pdf_pos, align 4
  store float %pdir, ptr %out_pdf_dir, align 4
  ret void
}
