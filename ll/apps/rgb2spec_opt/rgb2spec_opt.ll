; apps/rgb2spec_opt/rgb2spec_opt.ll -- Zero-CRT pure LLVM IR port of pbrt-v4 rgb2spec_opt.
; Optimizes smooth RGB-to-spectral sigmoid polynomials via 3x3 Gauss-Newton in CIELAB,
; parallelized across all CPU cores with @pbrt_parallel_for.
;
; Output binary format (little-endian):
;   int32 res
;   float scale[res]
;   float data[3][res][res][res][3]

%struct.WorkerCtx = type { i32, i32, ptr, ptr }

declare double @llvm.sqrt.f64(double)
declare double @llvm.fabs.f64(double)
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i32 @lml_fs_close(i64)
declare ptr @pbrt_os_mmap(i64)
declare void @pbrt_os_munmap(ptr, i64)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare void @pbrt_out(ptr)
declare void @pbrt_err(ptr)
declare i32 @lml_str_eq_ascii_icase(ptr, ptr)

@g_cie_x = external constant [95 x double]
@g_cie_y = external constant [95 x double]
@g_cie_z = external constant [95 x double]
@g_cie_d65 = external constant [95 x double]
@g_cie_e = external constant [95 x double]
@g_cie_d50 = external constant [95 x double]
@g_cie_d60 = external constant [95 x double]

@g_xyz_to_srgb = external constant [9 x double]
@g_srgb_to_xyz = external constant [9 x double]
@g_xyz_to_xyz = external constant [9 x double]
@g_xyz_to_ergb = external constant [9 x double]
@g_ergb_to_xyz = external constant [9 x double]
@g_xyz_to_prophoto_rgb = external constant [9 x double]
@g_prophoto_rgb_to_xyz = external constant [9 x double]
@g_xyz_to_aces2065_1 = external constant [9 x double]
@g_aces2065_1_to_xyz = external constant [9 x double]
@g_xyz_to_rec2020 = external constant [9 x double]
@g_rec2020_to_xyz = external constant [9 x double]
@g_xyz_to_dcip3 = external constant [9 x double]
@g_dcip3_to_xyz = external constant [9 x double]

; Precomputed quadrature tables (283 = (95 - 1) * 3 + 1)
@g_lambda_norm = internal global [283 x double] zeroinitializer, align 64
@g_rgb_tbl = internal global [3 x [283 x double]] zeroinitializer, align 64
@g_rgb_to_xyz_ptr = internal global ptr null, align 8
@g_xyz_to_rgb_ptr = internal global ptr null, align 8
@g_xyz_whitepoint = internal global [3 x double] zeroinitializer, align 32
@g_lu_failed = internal global i32 0, align 4

; Gamut names
@s_srgb = private unnamed_addr constant [5 x i8] c"sRGB\00", align 1
@s_ergb = private unnamed_addr constant [5 x i8] c"eRGB\00", align 1
@s_xyz = private unnamed_addr constant [4 x i8] c"XYZ\00", align 1
@s_prophoto = private unnamed_addr constant [12 x i8] c"ProPhotoRGB\00", align 1
@s_aces = private unnamed_addr constant [11 x i8] c"ACES2065_1\00", align 1
@s_rec2020 = private unnamed_addr constant [8 x i8] c"REC2020\00", align 1
@s_dcip3 = private unnamed_addr constant [7 x i8] c"DCI_P3\00", align 1

@s_usage = private unnamed_addr constant [115 x i8] c"Syntax: rgb2spec_opt <resolution> <output> [<gamut>]\0A  gamut: sRGB,eRGB,XYZ,ProPhotoRGB,ACES2065_1,REC2020,DCI_P3\0A\00", align 1
@s_bad_gamut = private unnamed_addr constant [23 x i8] c"Error: unknown gamut!\0A\00", align 1
@s_bad_res = private unnamed_addr constant [28 x i8] c"Error: invalid resolution!\0A\00", align 1
@s_lu_fail = private unnamed_addr constant [33 x i8] c"Error: LU decomposition failed!\0A\00", align 1
@s_open_fail = private unnamed_addr constant [31 x i8] c"Error: failed to open output!\0A\00", align 1
@s_alloc_fail = private unnamed_addr constant [34 x i8] c"Error: memory allocation failed!\0A\00", align 1
@s_write_fail = private unnamed_addr constant [32 x i8] c"Error: failed to write output!\0A\00", align 1
@s_opt_msg = private unnamed_addr constant [12 x i8] c"Optimizing \00", align 1
@s_opt_tail = private unnamed_addr constant [13 x i8] c" spectra...\0A\00", align 1
@s_done_msg = private unnamed_addr constant [14 x i8] c"Wrote table: \00", align 1
@s_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1

; ============================================================================
; Math Helpers
; ============================================================================

define internal double @cie_interp(ptr %data, double %x_in) nounwind memory(read) {
entry:
  %x0 = fsub double %x_in, 360.0
  %sc = fdiv double 94.0, 470.0
  %x = fmul double %x0, %sc
  %off0 = fptosi double %x to i32
  %lt0 = icmp slt i32 %off0, 0
  %off1 = select i1 %lt0, i32 0, i32 %off0
  %gt93 = icmp sgt i32 %off1, 93
  %off = select i1 %gt93, i32 93, i32 %off1
  %off_d = sitofp i32 %off to double
  %w = fsub double %x, %off_d
  %omw = fsub double 1.0, %w
  %idx0 = sext i32 %off to i64
  %idx1 = add i64 %idx0, 1
  %p0 = getelementptr double, ptr %data, i64 %idx0
  %p1 = getelementptr double, ptr %data, i64 %idx1
  %v0 = load double, ptr %p0, align 8
  %v1 = load double, ptr %p1, align 8
  %t1 = fmul double %w, %v1
  %res.prod = fmul double %omw, %v0
  %res = fadd double %t1, %res.prod
  ret double %res
}

define internal double @sigmoid_f64(double %x) nounwind memory(none) alwaysinline {
entry:
  %op.prod = fmul double %x, %x
  %op = fadd double 1.0, %op.prod
  %sq = call double @llvm.sqrt.f64(double %op)
  %hx = fmul double 0.5, %x
  %q = fdiv double %hx, %sq
  %res = fadd double %q, 0.5
  ret double %res
}

define internal double @smoothstep_f64(double %x) nounwind memory(none) {
entry:
  %x2 = fmul double %x, %x
  %d.prod = fmul double -2.0, %x
  %d = fadd double 3.0, %d.prod
  %res = fmul double %x2, %d
  ret double %res
}

; CIE Lab only: x > (6/29)^3 is a positive normal (or +infinity).
; Match the Linux CPU libm cbrt rounding used to generate the reference tables:
; degree-six seed on [1/2,1), one Halley step, then signed exponent remainder.
; Keep the operations uncontracted; even one ulp can change the optimizer path.
@lab_scale = private unnamed_addr constant [5 x double] [
  double f0x3FE428A2F98D728A, double f0x3FE965FEA53D6E3C, double f0x3FF0000000000000, double f0x3FF428A2F98D728B, double f0x3FF965FEA53D6E3D
]

define internal double @lab_cbrt(double %x) nounwind memory(none) {
entry:
  %bits = bitcast double %x to i64
  %biased = lshr i64 %bits, 52
  %infinite = icmp eq i64 %biased, 2047
  br i1 %infinite, label %inf, label %normal
inf:
  ret double %x
normal:
  %e = sub i64 %biased, 1022
  %fraction = and i64 %bits, 4503599627370495
  %unit = or i64 %fraction, 4602678819172646912
  %m = bitcast i64 %unit to double
  %p0 = fmul double f0xBFC29801E893366D, %m
  %y0 = fadd double %p0, f0x3FE91E2A6FE7E984
  %p1 = fmul double %y0, %m
  %y1 = fadd double %p1, f0xBFFD5AE6CFA20F0C
  %p2 = fmul double %y1, %m
  %y2 = fadd double %p2, f0x40039350ADAD51EC
  %p3 = fmul double %y2, %m
  %y3 = fadd double %p3, f0xC000EB8277CD8D5D
  %p4 = fmul double %y3, %m
  %y4 = fadd double %p4, f0x3FF8218DDE9028B4
  %p5 = fmul double %y4, %m
  %y5 = fadd double %p5, f0x3FD6B69CBA168FF2
  %square = fmul double %y5, %y5
  %cube = fmul double %square, %y5
  %twom = fadd double %m, %m
  %twoc = fadd double %cube, %cube
  %sum = fadd double %twom, %cube
  %num = fmul double %y5, %sum
  %den = fadd double %m, %twoc
  %root = fdiv double %num, %den
  %q = sdiv i64 %e, 3
  %r = srem i64 %e, 3
  %idx = add i64 %r, 2
  %ptr = getelementptr inbounds [5 x double], ptr @lab_scale, i64 0, i64 %idx
  %scale = load double, ptr %ptr, align 8
  %exp = add i64 %q, 1023
  %powbits = shl i64 %exp, 52
  %power = bitcast i64 %powbits to double
  %scaled = fmul double %root, %scale
  %result = fmul double %scaled, %power
  ret double %result
}

define internal double @lab_f(double %t) nounwind memory(none) {
entry:
  %delta = fdiv double 6.0, 29.0
  %d2 = fmul double %delta, %delta
  %d3 = fmul double %d2, %delta
  %gt = fcmp ogt double %t, %d3
  br i1 %gt, label %do_cbrt, label %do_lin
do_cbrt:
  %c = call double @lab_cbrt(double %t)
  ret double %c
do_lin:
  %den = fmul double %d2, 3.0
  %q = fdiv double %t, %den
  %c4 = fdiv double 4.0, 29.0
  %res = fadd double %q, %c4
  ret double %res
}

define internal void @cie_lab(ptr %p) nounwind {
entry:
  %m = load ptr, ptr @g_rgb_to_xyz_ptr, align 8
  %p0 = load double, ptr %p, align 8
  %p1p = getelementptr double, ptr %p, i64 1
  %p2p = getelementptr double, ptr %p, i64 2
  %p1 = load double, ptr %p1p, align 8
  %p2 = load double, ptr %p2p, align 8

  %m00 = load double, ptr %m, align 8
  %m01p = getelementptr double, ptr %m, i64 1
  %m02p = getelementptr double, ptr %m, i64 2
  %m10p = getelementptr double, ptr %m, i64 3
  %m11p = getelementptr double, ptr %m, i64 4
  %m12p = getelementptr double, ptr %m, i64 5
  %m20p = getelementptr double, ptr %m, i64 6
  %m21p = getelementptr double, ptr %m, i64 7
  %m22p = getelementptr double, ptr %m, i64 8
  %m01 = load double, ptr %m01p, align 8
  %m02 = load double, ptr %m02p, align 8
  %m10 = load double, ptr %m10p, align 8
  %m11 = load double, ptr %m11p, align 8
  %m12 = load double, ptr %m12p, align 8
  %m20 = load double, ptr %m20p, align 8
  %m21 = load double, ptr %m21p, align 8
  %m22 = load double, ptr %m22p, align 8

  %x0 = fmul double %p0, %m00
  %x1t = fmul double %p1, %m01
  %x1 = fadd double %x0, %x1t
  %X.prod = fmul double %p2, %m02
  %X = fadd double %x1, %X.prod

  %y0 = fmul double %p0, %m10
  %y1t = fmul double %p1, %m11
  %y1 = fadd double %y0, %y1t
  %Y.prod = fmul double %p2, %m12
  %Y = fadd double %y1, %Y.prod

  %z0 = fmul double %p0, %m20
  %z1t = fmul double %p1, %m21
  %z1 = fadd double %z0, %z1t
  %Z.prod = fmul double %p2, %m22
  %Z = fadd double %z1, %Z.prod

  %Xw = load double, ptr @g_xyz_whitepoint, align 8
  %Ywp = getelementptr [3 x double], ptr @g_xyz_whitepoint, i64 0, i64 1
  %Zwp = getelementptr [3 x double], ptr @g_xyz_whitepoint, i64 0, i64 2
  %Yw = load double, ptr %Ywp, align 8
  %Zw = load double, ptr %Zwp, align 8

  %rx = fdiv double %X, %Xw
  %ry = fdiv double %Y, %Yw
  %rz = fdiv double %Z, %Zw
  %fx = call double @lab_f(double %rx)
  %fy = call double @lab_f(double %ry)
  %fz = call double @lab_f(double %rz)

  %L.prod = fmul double 116.0, %fy
  %L = fadd double -16.0, %L.prod
  %da = fsub double %fx, %fy
  %a = fmul double 500.0, %da
  %db = fsub double %fy, %fz
  %b = fmul double 200.0, %db

  store double %L, ptr %p, align 8
  store double %a, ptr %p1p, align 8
  store double %b, ptr %p2p, align 8
  ret void
}

; ============================================================================
; 3x3 LUP Decomposition & Solve
; A_rows: ptr to [3 x ptr], each pointing to a row of 3 doubles
; P: ptr to [4 x i32]
; ============================================================================

define internal i32 @lup_decompose_3(ptr %A_rows, ptr %P, double %tol) nounwind {
entry:
  ; Initialize P = [0, 1, 2, 3]
  %p0p = getelementptr i32, ptr %P, i64 0
  %p1p = getelementptr i32, ptr %P, i64 1
  %p2p = getelementptr i32, ptr %P, i64 2
  %p3p = getelementptr i32, ptr %P, i64 3
  store i32 0, ptr %p0p, align 4
  store i32 1, ptr %p1p, align 4
  store i32 2, ptr %p2p, align 4
  store i32 3, ptr %p3p, align 4
  br label %outer

outer:
  %i = phi i64 [ 0, %entry ], [ %i1, %outer_next ]
  %done_o = icmp sge i64 %i, 3
  br i1 %done_o, label %ok, label %find_pivot

find_pivot:
  br label %piv_loop

piv_loop:
  %k = phi i64 [ %i, %find_pivot ], [ %k1, %piv_loop ]
  %maxA = phi double [ 0.0, %find_pivot ], [ %maxA_n, %piv_loop ]
  %imax = phi i64 [ %i, %find_pivot ], [ %imax_n, %piv_loop ]
  %rk_ptrp = getelementptr ptr, ptr %A_rows, i64 %k
  %rk_ptr = load ptr, ptr %rk_ptrp, align 8
  %aki_p = getelementptr double, ptr %rk_ptr, i64 %i
  %aki = load double, ptr %aki_p, align 8
  %absA = call double @llvm.fabs.f64(double %aki)
  %gt = fcmp ogt double %absA, %maxA
  %maxA_n = select i1 %gt, double %absA, double %maxA
  %imax_n = select i1 %gt, i64 %k, i64 %imax
  %k1 = add i64 %k, 1
  %more_k = icmp slt i64 %k1, 3
  br i1 %more_k, label %piv_loop, label %piv_done

piv_done:
  %deg = fcmp ult double %maxA_n, %tol
  br i1 %deg, label %fail, label %chk_swap

chk_swap:
  %need_sw = icmp ne i64 %imax_n, %i
  br i1 %need_sw, label %do_swap, label %elim_init

do_swap:
  %pip = getelementptr i32, ptr %P, i64 %i
  %pmp = getelementptr i32, ptr %P, i64 %imax_n
  %pi = load i32, ptr %pip, align 4
  %pm = load i32, ptr %pmp, align 4
  store i32 %pm, ptr %pip, align 4
  store i32 %pi, ptr %pmp, align 4

  %aip = getelementptr ptr, ptr %A_rows, i64 %i
  %amp = getelementptr ptr, ptr %A_rows, i64 %imax_n
  %ai = load ptr, ptr %aip, align 8
  %am = load ptr, ptr %amp, align 8
  store ptr %am, ptr %aip, align 8
  store ptr %ai, ptr %amp, align 8

  %pn = load i32, ptr %p3p, align 4
  %pn1 = add i32 %pn, 1
  store i32 %pn1, ptr %p3p, align 4
  br label %elim_init

elim_init:
  %ri_pp = getelementptr ptr, ptr %A_rows, i64 %i
  %ri_p = load ptr, ptr %ri_pp, align 8
  %aii_p = getelementptr double, ptr %ri_p, i64 %i
  %aii = load double, ptr %aii_p, align 8
  %j0 = add i64 %i, 1
  %has_j = icmp slt i64 %j0, 3
  br i1 %has_j, label %elim_j, label %outer_next

elim_j:
  %j = phi i64 [ %j0, %elim_init ], [ %j1, %elim_j_next ]
  %rj_pp = getelementptr ptr, ptr %A_rows, i64 %j
  %rj_p = load ptr, ptr %rj_pp, align 8
  %aji_p = getelementptr double, ptr %rj_p, i64 %i
  %aji0 = load double, ptr %aji_p, align 8
  %aji = fdiv double %aji0, %aii
  store double %aji, ptr %aji_p, align 8
  %ek0 = add i64 %i, 1
  %has_ek = icmp slt i64 %ek0, 3
  br i1 %has_ek, label %elim_k, label %elim_j_next

elim_k:
  %ek = phi i64 [ %ek0, %elim_j ], [ %ek1, %elim_k ]
  %ajk_p = getelementptr double, ptr %rj_p, i64 %ek
  %aik_p = getelementptr double, ptr %ri_p, i64 %ek
  %ajk = load double, ptr %ajk_p, align 8
  %aik = load double, ptr %aik_p, align 8
  %naji = fneg double %aji
  %ajk_n.prod = fmul double %naji, %aik
  %ajk_n = fadd double %ajk, %ajk_n.prod
  store double %ajk_n, ptr %ajk_p, align 8
  %ek1 = add i64 %ek, 1
  %more_ek = icmp slt i64 %ek1, 3
  br i1 %more_ek, label %elim_k, label %elim_j_next

elim_j_next:
  %j1 = add i64 %j, 1
  %more_j = icmp slt i64 %j1, 3
  br i1 %more_j, label %elim_j, label %outer_next

outer_next:
  %i1 = add i64 %i, 1
  br label %outer

fail:
  ret i32 0
ok:
  ret i32 1
}

define internal void @lup_solve_3(ptr %A_rows, ptr %P, ptr %b, ptr %x) nounwind {
entry:
  ; Forward substitution (unrolled for N=3)
  %p0 = load i32, ptr %P, align 4
  %p1p = getelementptr i32, ptr %P, i64 1
  %p2p = getelementptr i32, ptr %P, i64 2
  %p1 = load i32, ptr %p1p, align 4
  %p2 = load i32, ptr %p2p, align 4

  %p0_64 = sext i32 %p0 to i64
  %p1_64 = sext i32 %p1 to i64
  %p2_64 = sext i32 %p2 to i64
  %bp0 = getelementptr double, ptr %b, i64 %p0_64
  %bp1 = getelementptr double, ptr %b, i64 %p1_64
  %bp2 = getelementptr double, ptr %b, i64 %p2_64
  %y0 = load double, ptr %bp0, align 8
  %b1 = load double, ptr %bp1, align 8
  %b2 = load double, ptr %bp2, align 8

  %r0 = load ptr, ptr %A_rows, align 8
  %r1p = getelementptr ptr, ptr %A_rows, i64 1
  %r2p = getelementptr ptr, ptr %A_rows, i64 2
  %r1 = load ptr, ptr %r1p, align 8
  %r2 = load ptr, ptr %r2p, align 8

  %a10 = load double, ptr %r1, align 8
  %na10 = fneg double %a10
  %y1.prod = fmul double %na10, %y0
  %y1 = fadd double %b1, %y1.prod

  %a20 = load double, ptr %r2, align 8
  %a21p = getelementptr double, ptr %r2, i64 1
  %a21 = load double, ptr %a21p, align 8
  %na20 = fneg double %a20
  %na21 = fneg double %a21
  %y2a.prod = fmul double %na20, %y0
  %y2a = fadd double %b2, %y2a.prod
  %y2.prod = fmul double %na21, %y1
  %y2 = fadd double %y2a, %y2.prod

  ; Back substitution (unrolled for N=3)
  %a22p = getelementptr double, ptr %r2, i64 2
  %a22 = load double, ptr %a22p, align 8
  %x2 = fdiv double %y2, %a22

  %a11p = getelementptr double, ptr %r1, i64 1
  %a12p = getelementptr double, ptr %r1, i64 2
  %a11 = load double, ptr %a11p, align 8
  %a12 = load double, ptr %a12p, align 8
  %na12 = fneg double %a12
  %x1n.prod = fmul double %na12, %x2
  %x1n = fadd double %y1, %x1n.prod
  %x1 = fdiv double %x1n, %a11

  %a00 = load double, ptr %r0, align 8
  %a01p = getelementptr double, ptr %r0, i64 1
  %a02p = getelementptr double, ptr %r0, i64 2
  %a01 = load double, ptr %a01p, align 8
  %a02 = load double, ptr %a02p, align 8
  %na01 = fneg double %a01
  %na02 = fneg double %a02
  %x0a.prod = fmul double %na01, %x1
  %x0a = fadd double %y0, %x0a.prod
  %x0n.prod = fmul double %na02, %x2
  %x0n = fadd double %x0a, %x0n.prod
  %x0 = fdiv double %x0n, %a00

  store double %x0, ptr %x, align 8
  %xp1 = getelementptr double, ptr %x, i64 1
  %xp2 = getelementptr double, ptr %x, i64 2
  store double %x1, ptr %xp1, align 8
  store double %x2, ptr %xp2, align 8
  ret void
}

; ============================================================================
; Quadrature Init, Residual, Jacobian, Gauss-Newton
; ============================================================================

define internal void @init_tables(i32 %gamut) nounwind {
entry:
  %xyz = alloca [3 x double], align 8
  ; Clear g_rgb_tbl and g_xyz_whitepoint
  store double 0.0, ptr @g_xyz_whitepoint, align 8
  %wp1 = getelementptr [3 x double], ptr @g_xyz_whitepoint, i64 0, i64 1
  %wp2 = getelementptr [3 x double], ptr @g_xyz_whitepoint, i64 0, i64 2
  store double 0.0, ptr %wp1, align 8
  store double 0.0, ptr %wp2, align 8
  br label %clr_loop

clr_loop:
  %ci = phi i64 [ 0, %entry ], [ %ci1, %clr_loop ]
  %c0 = getelementptr [3 x [283 x double]], ptr @g_rgb_tbl, i64 0, i64 0, i64 %ci
  %c1 = getelementptr [3 x [283 x double]], ptr @g_rgb_tbl, i64 0, i64 1, i64 %ci
  %c2 = getelementptr [3 x [283 x double]], ptr @g_rgb_tbl, i64 0, i64 2, i64 %ci
  store double 0.0, ptr %c0, align 8
  store double 0.0, ptr %c1, align 8
  store double 0.0, ptr %c2, align 8
  %ci1 = add i64 %ci, 1
  %cmore = icmp slt i64 %ci1, 283
  br i1 %cmore, label %clr_loop, label %sel_gamut

sel_gamut:
  ; 0=SRGB, 1=ProPhotoRGB, 2=ACES2065_1, 3=REC2020, 4=ERGB, 5=XYZ, 6=DCI_P3
  switch i32 %gamut, label %g_srgb [
    i32 0, label %g_srgb
    i32 1, label %g_prophoto
    i32 2, label %g_aces
    i32 3, label %g_rec2020
    i32 4, label %g_ergb
    i32 5, label %g_xyz
    i32 6, label %g_dcip3
  ]

g_srgb:
  br label %g_done
g_prophoto:
  br label %g_done
g_aces:
  br label %g_done
g_rec2020:
  br label %g_done
g_ergb:
  br label %g_done
g_xyz:
  br label %g_done
g_dcip3:
  br label %g_done

g_done:
  %illum = phi ptr [ @g_cie_d65, %g_srgb ], [ @g_cie_d50, %g_prophoto ], [ @g_cie_d60, %g_aces ], [ @g_cie_d65, %g_rec2020 ], [ @g_cie_e, %g_ergb ], [ @g_cie_e, %g_xyz ], [ @g_cie_d65, %g_dcip3 ]
  %x2r = phi ptr [ @g_xyz_to_srgb, %g_srgb ], [ @g_xyz_to_prophoto_rgb, %g_prophoto ], [ @g_xyz_to_aces2065_1, %g_aces ], [ @g_xyz_to_rec2020, %g_rec2020 ], [ @g_xyz_to_ergb, %g_ergb ], [ @g_xyz_to_xyz, %g_xyz ], [ @g_xyz_to_dcip3, %g_dcip3 ]
  %r2x = phi ptr [ @g_srgb_to_xyz, %g_srgb ], [ @g_prophoto_rgb_to_xyz, %g_prophoto ], [ @g_aces2065_1_to_xyz, %g_aces ], [ @g_rec2020_to_xyz, %g_rec2020 ], [ @g_ergb_to_xyz, %g_ergb ], [ @g_xyz_to_xyz, %g_xyz ], [ @g_dcip3_to_xyz, %g_dcip3 ]
  store ptr %x2r, ptr @g_xyz_to_rgb_ptr, align 8
  store ptr %r2x, ptr @g_rgb_to_xyz_ptr, align 8

  %h = fdiv double 470.0, 282.0
  %base_w = fmul double 0.375, %h
  br label %q_loop

q_loop:
  %i = phi i64 [ 0, %g_done ], [ %i1, %q_next ]
  %id = sitofp i64 %i to double
  %lam.prod = fmul double %id, %h
  %lam = fadd double 360.0, %lam.prod
  %lam_m = fsub double %lam, 360.0
  %lam_n = fdiv double %lam_m, 470.0
  %lnp = getelementptr [283 x double], ptr @g_lambda_norm, i64 0, i64 %i
  store double %lam_n, ptr %lnp, align 8

  %vx = call double @cie_interp(ptr @g_cie_x, double %lam)
  %vy = call double @cie_interp(ptr @g_cie_y, double %lam)
  %vz = call double @cie_interp(ptr @g_cie_z, double %lam)
  %I = call double @cie_interp(ptr %illum, double %lam)

  %z0p = getelementptr [3 x double], ptr %xyz, i64 0, i64 0
  %z1p = getelementptr [3 x double], ptr %xyz, i64 0, i64 1
  %z2p = getelementptr [3 x double], ptr %xyz, i64 0, i64 2
  store double %vx, ptr %z0p, align 8
  store double %vy, ptr %z1p, align 8
  store double %vz, ptr %z2p, align 8

  ; Simpson 3/8 weight
  %is0 = icmp eq i64 %i, 0
  %isend = icmp eq i64 %i, 282
  %is_edge = or i1 %is0, %isend
  %im1 = sub i64 %i, 1
  %rem = srem i64 %im1, 3
  %is_m2 = icmp eq i64 %rem, 2
  %w_mul = select i1 %is_m2, double 2.0, double 3.0
  %w_inner = fmul double %base_w, %w_mul
  %w = select i1 %is_edge, double %base_w, double %w_inner

  ; Update whitepoint
  %w0 = load double, ptr @g_xyz_whitepoint, align 8
  %w1 = load double, ptr %wp1, align 8
  %w2 = load double, ptr %wp2, align 8
  %vxI = fmul double %vx, %I
  %vyI = fmul double %vy, %I
  %vzI = fmul double %vz, %I
  %w0n.prod = fmul double %vxI, %w
  %w0n = fadd double %w0, %w0n.prod
  %w1n.prod = fmul double %vyI, %w
  %w1n = fadd double %w1, %w1n.prod
  %w2n.prod = fmul double %vzI, %w
  %w2n = fadd double %w2, %w2n.prod
  store double %w0n, ptr @g_xyz_whitepoint, align 8
  store double %w1n, ptr %wp1, align 8
  store double %w2n, ptr %wp2, align 8

  ; Update rgb_tbl[k][i] += sum_j x2r[k,j] * xyz[j] * I * w
  br label %k_loop

k_loop:
  %k = phi i64 [ 0, %q_loop ], [ %k1, %k_loop ]
  %row_off = mul i64 %k, 3
  %mp0 = getelementptr double, ptr %x2r, i64 %row_off
  %r1_off = add i64 %row_off, 1
  %r2_off = add i64 %row_off, 2
  %mp1 = getelementptr double, ptr %x2r, i64 %r1_off
  %mp2 = getelementptr double, ptr %x2r, i64 %r2_off
  %m0 = load double, ptr %mp0, align 8
  %m1 = load double, ptr %mp1, align 8
  %m2 = load double, ptr %mp2, align 8
  %tp = getelementptr [3 x [283 x double]], ptr @g_rgb_tbl, i64 0, i64 %k, i64 %i
  %prev = load double, ptr %tp, align 8
  %t0 = fmul double %m0, %vx
  %t0I = fmul double %t0, %I
  %nv0.prod = fmul double %t0I, %w
  %nv0 = fadd double %prev, %nv0.prod
  %t1 = fmul double %m1, %vy
  %t1I = fmul double %t1, %I
  %nv1.prod = fmul double %t1I, %w
  %nv1 = fadd double %nv0, %nv1.prod
  %t2 = fmul double %m2, %vz
  %t2I = fmul double %t2, %I
  %nv.prod = fmul double %t2I, %w
  %nv = fadd double %nv1, %nv.prod
  store double %nv, ptr %tp, align 8
  %k1 = add i64 %k, 1
  %kmore = icmp slt i64 %k1, 3
  br i1 %kmore, label %k_loop, label %q_next

q_next:
  %i1 = add i64 %i, 1
  %qmore = icmp slt i64 %i1, 283
  br i1 %qmore, label %q_loop, label %done

done:
  ret void
}

define internal void @eval_residual(ptr %coeffs, ptr %rgb, ptr %residual) nounwind {
entry:
  %out = alloca [3 x double], align 8
  %c0 = load double, ptr %coeffs, align 8
  %c1p = getelementptr double, ptr %coeffs, i64 1
  %c2p = getelementptr double, ptr %coeffs, i64 2
  %c1 = load double, ptr %c1p, align 8
  %c2 = load double, ptr %c2p, align 8
  br label %loop

loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %loop ]
  %o0 = phi double [ 0.0, %entry ], [ %o0n, %loop ]
  %o1 = phi double [ 0.0, %entry ], [ %o1n, %loop ]
  %o2 = phi double [ 0.0, %entry ], [ %o2n, %loop ]
  %lp = getelementptr [283 x double], ptr @g_lambda_norm, i64 0, i64 %i
  %lam = load double, ptr %lp, align 8
  ; Horner: x = (c0 * lam + c1) * lam + c2
  %x1.prod = fmul double %c0, %lam
  %x1 = fadd double %c1, %x1.prod
  %x.prod = fmul double %x1, %lam
  %x = fadd double %c2, %x.prod
  %s = call double @sigmoid_f64(double %x)
  %r0p = getelementptr [3 x [283 x double]], ptr @g_rgb_tbl, i64 0, i64 0, i64 %i
  %r1p = getelementptr [3 x [283 x double]], ptr @g_rgb_tbl, i64 0, i64 1, i64 %i
  %r2p = getelementptr [3 x [283 x double]], ptr @g_rgb_tbl, i64 0, i64 2, i64 %i
  %r0 = load double, ptr %r0p, align 8
  %r1 = load double, ptr %r1p, align 8
  %r2 = load double, ptr %r2p, align 8
  %p0s = fmul double %r0, %s
  %p1s = fmul double %r1, %s
  %p2s = fmul double %r2, %s
  %o0n = fadd double %o0, %p0s
  %o1n = fadd double %o1, %p1s
  %o2n = fadd double %o2, %p2s
  %i1 = add i64 %i, 1
  %more = icmp slt i64 %i1, 283
  br i1 %more, label %loop, label %finish

finish:
  %out0p = getelementptr [3 x double], ptr %out, i64 0, i64 0
  %out1p = getelementptr [3 x double], ptr %out, i64 0, i64 1
  %out2p = getelementptr [3 x double], ptr %out, i64 0, i64 2
  store double %o0n, ptr %out0p, align 8
  store double %o1n, ptr %out1p, align 8
  store double %o2n, ptr %out2p, align 8
  call void @cie_lab(ptr %out0p)

  %rgb0 = load double, ptr %rgb, align 8
  %rgb1p = getelementptr double, ptr %rgb, i64 1
  %rgb2p = getelementptr double, ptr %rgb, i64 2
  %rgb1 = load double, ptr %rgb1p, align 8
  %rgb2 = load double, ptr %rgb2p, align 8
  %res1p = getelementptr double, ptr %residual, i64 1
  %res2p = getelementptr double, ptr %residual, i64 2
  store double %rgb0, ptr %residual, align 8
  store double %rgb1, ptr %res1p, align 8
  store double %rgb2, ptr %res2p, align 8
  call void @cie_lab(ptr %residual)

  %l0 = load double, ptr %out0p, align 8
  %l1 = load double, ptr %out1p, align 8
  %l2 = load double, ptr %out2p, align 8
  %t0 = load double, ptr %residual, align 8
  %t1 = load double, ptr %res1p, align 8
  %t2 = load double, ptr %res2p, align 8
  %d0 = fsub double %t0, %l0
  %d1 = fsub double %t1, %l1
  %d2 = fsub double %t2, %l2
  store double %d0, ptr %residual, align 8
  store double %d1, ptr %res1p, align 8
  store double %d2, ptr %res2p, align 8
  ret void
}

define internal void @eval_jacobian(ptr %coeffs, ptr %rgb, ptr %J_rows) nounwind {
entry:
  %r0 = alloca [3 x double], align 8
  %r1 = alloca [3 x double], align 8
  %tmp = alloca [3 x double], align 8
  %c0 = load double, ptr %coeffs, align 8
  %c1p = getelementptr double, ptr %coeffs, i64 1
  %c2p = getelementptr double, ptr %coeffs, i64 2
  %c1 = load double, ptr %c1p, align 8
  %c2 = load double, ptr %c2p, align 8
  %t0p = getelementptr [3 x double], ptr %tmp, i64 0, i64 0
  %t1p = getelementptr [3 x double], ptr %tmp, i64 0, i64 1
  %t2p = getelementptr [3 x double], ptr %tmp, i64 0, i64 2
  %r0p = getelementptr [3 x double], ptr %r0, i64 0, i64 0
  %r1p = getelementptr [3 x double], ptr %r1, i64 0, i64 0
  %two_eps = fmul double 2.0, f0x3F1A36E2EB1C432D ; 2.0 * 1e-4
  br label %loop

loop:
  %i = phi i64 [ 0, %entry ], [ %i1, %loop ]
  store double %c0, ptr %t0p, align 8
  store double %c1, ptr %t1p, align 8
  store double %c2, ptr %t2p, align 8
  %tip = getelementptr [3 x double], ptr %tmp, i64 0, i64 %i
  %base_v = load double, ptr %tip, align 8
  %vm = fsub double %base_v, f0x3F1A36E2EB1C432D ; 1e-4
  store double %vm, ptr %tip, align 8
  call void @eval_residual(ptr %t0p, ptr %rgb, ptr %r0p)

  store double %c0, ptr %t0p, align 8
  store double %c1, ptr %t1p, align 8
  store double %c2, ptr %t2p, align 8
  %vp = fadd double %base_v, f0x3F1A36E2EB1C432D ; 1e-4
  store double %vp, ptr %tip, align 8
  call void @eval_residual(ptr %t0p, ptr %rgb, ptr %r1p)

  ; Store column i into J_rows[0..2][i]
  %jr0 = load ptr, ptr %J_rows, align 8
  %jr1pp = getelementptr ptr, ptr %J_rows, i64 1
  %jr2pp = getelementptr ptr, ptr %J_rows, i64 2
  %jr1 = load ptr, ptr %jr1pp, align 8
  %jr2 = load ptr, ptr %jr2pp, align 8

  %a0 = load double, ptr %r0p, align 8
  %b0 = load double, ptr %r1p, align 8
  %d0 = fsub double %b0, %a0
  %q0 = fdiv double %d0, %two_eps
  %j0i = getelementptr double, ptr %jr0, i64 %i
  store double %q0, ptr %j0i, align 8

  %a1p = getelementptr [3 x double], ptr %r0, i64 0, i64 1
  %b1p = getelementptr [3 x double], ptr %r1, i64 0, i64 1
  %a1 = load double, ptr %a1p, align 8
  %b1 = load double, ptr %b1p, align 8
  %d1 = fsub double %b1, %a1
  %q1 = fdiv double %d1, %two_eps
  %j1i = getelementptr double, ptr %jr1, i64 %i
  store double %q1, ptr %j1i, align 8

  %a2p = getelementptr [3 x double], ptr %r0, i64 0, i64 2
  %b2p = getelementptr [3 x double], ptr %r1, i64 0, i64 2
  %a2 = load double, ptr %a2p, align 8
  %b2 = load double, ptr %b2p, align 8
  %d2 = fsub double %b2, %a2
  %q2 = fdiv double %d2, %two_eps
  %j2i = getelementptr double, ptr %jr2, i64 %i
  store double %q2, ptr %j2i, align 8

  %i1 = add i64 %i, 1
  %more = icmp slt i64 %i1, 3
  br i1 %more, label %loop, label %done

done:
  ret void
}

define internal i32 @gauss_newton(ptr %rgb, ptr %coeffs, i32 %it) nounwind {
entry:
  %J_data = alloca [9 x double], align 8
  %J_rows = alloca [3 x ptr], align 8
  %residual = alloca [3 x double], align 8
  %x = alloca [3 x double], align 8
  %P = alloca [4 x i32], align 4

  %row0 = getelementptr [9 x double], ptr %J_data, i64 0, i64 0
  %row1 = getelementptr [9 x double], ptr %J_data, i64 0, i64 3
  %row2 = getelementptr [9 x double], ptr %J_data, i64 0, i64 6
  %jr0p = getelementptr [3 x ptr], ptr %J_rows, i64 0, i64 0
  %jr1p = getelementptr [3 x ptr], ptr %J_rows, i64 0, i64 1
  %jr2p = getelementptr [3 x ptr], ptr %J_rows, i64 0, i64 2
  %res0p = getelementptr [3 x double], ptr %residual, i64 0, i64 0
  %res1p = getelementptr [3 x double], ptr %residual, i64 0, i64 1
  %res2p = getelementptr [3 x double], ptr %residual, i64 0, i64 2
  %x0p = getelementptr [3 x double], ptr %x, i64 0, i64 0
  %x1p = getelementptr [3 x double], ptr %x, i64 0, i64 1
  %x2p = getelementptr [3 x double], ptr %x, i64 0, i64 2
  %p0p = getelementptr [4 x i32], ptr %P, i64 0, i64 0
  %c1p = getelementptr double, ptr %coeffs, i64 1
  %c2p = getelementptr double, ptr %coeffs, i64 2
  br label %loop

loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %next ]
  %done_it = icmp sge i32 %i, %it
  br i1 %done_it, label %ok, label %step

step:
  ; Reset row pointers every iteration before eval_jacobian + LUP
  store ptr %row0, ptr %jr0p, align 8
  store ptr %row1, ptr %jr1p, align 8
  store ptr %row2, ptr %jr2p, align 8
  call void @eval_residual(ptr %coeffs, ptr %rgb, ptr %res0p)
  call void @eval_jacobian(ptr %coeffs, ptr %rgb, ptr %jr0p)
  %rv = call i32 @lup_decompose_3(ptr %jr0p, ptr %p0p, double f0x3CD203AF9EE75616) ; 1e-15
  %lup_ok = icmp eq i32 %rv, 1
  br i1 %lup_ok, label %solve, label %fail

solve:
  call void @lup_solve_3(ptr %jr0p, ptr %p0p, ptr %res0p, ptr %x0p)
  %c0 = load double, ptr %coeffs, align 8
  %c1 = load double, ptr %c1p, align 8
  %c2 = load double, ptr %c2p, align 8
  %dx0 = load double, ptr %x0p, align 8
  %dx1 = load double, ptr %x1p, align 8
  %dx2 = load double, ptr %x2p, align 8
  %nc0 = fsub double %c0, %dx0
  %nc1 = fsub double %c1, %dx1
  %nc2 = fsub double %c2, %dx2
  %re0 = load double, ptr %res0p, align 8
  %re1 = load double, ptr %res1p, align 8
  %re2 = load double, ptr %res2p, align 8
  %r0s = fmul double %re0, %re0
  %r1s.prod = fmul double %re1, %re1
  %r1s = fadd double %r0s, %r1s.prod
  %r.prod = fmul double %re2, %re2
  %r = fadd double %r1s, %r.prod

  ; StdMax(StdMax(nc0, nc1), nc2)
  %lt01 = fcmp olt double %nc0, %nc1
  %m01 = select i1 %lt01, double %nc1, double %nc0
  %ltm2 = fcmp olt double %m01, %nc2
  %max_c = select i1 %ltm2, double %nc2, double %m01
  %clamp = fcmp ogt double %max_c, 200.0
  %sc = fdiv double 200.0, %max_c
  %fc0 = fmul double %nc0, %sc
  %fc1 = fmul double %nc1, %sc
  %fc2 = fmul double %nc2, %sc
  %sc0 = select i1 %clamp, double %fc0, double %nc0
  %sc1 = select i1 %clamp, double %fc1, double %nc1
  %sc2 = select i1 %clamp, double %fc2, double %nc2
  store double %sc0, ptr %coeffs, align 8
  store double %sc1, ptr %c1p, align 8
  store double %sc2, ptr %c2p, align 8

  %conv = fcmp olt double %r, f0x3EB0C6F7A0B5ED8D ; 1e-6
  br i1 %conv, label %ok, label %next

next:
  %i1 = add i32 %i, 1
  br label %loop

fail:
  call void @pbrt_err(ptr @s_lu_fail)
  ret i32 0
ok:
  ret i32 1
}

; ============================================================================
; Parallel Row Worker
; ============================================================================

define internal void @store_poly(ptr %out_buf, i64 %l, i64 %res, i64 %k, i64 %j, i64 %i, ptr %coeffs) nounwind {
entry:
  %c1 = fdiv double 1.0, 470.0
  %c1_sq = fmul double %c1, %c1
  %c0c1 = fmul double 360.0, %c1
  %c0c1_sq = fmul double %c0c1, %c0c1

  %A = load double, ptr %coeffs, align 8
  %Bp = getelementptr double, ptr %coeffs, i64 1
  %Cp = getelementptr double, ptr %coeffs, i64 2
  %B = load double, ptr %Bp, align 8
  %C = load double, ptr %Cp, align 8

  %p0_d = fmul double %A, %c1_sq
  %twoA = fmul double 2.0, %A
  %twoAc0 = fmul double %twoA, 360.0
  %ntwoAc0 = fneg double %twoAc0
  %t1b = fmul double %ntwoAc0, %c1_sq
  %p1_d.prod = fmul double %B, %c1
  %p1_d = fadd double %t1b, %p1_d.prod
  %t2a = fmul double %B, 360.0
  %nt2a = fneg double %t2a
  %t2b.prod = fmul double %nt2a, %c1
  %t2b = fadd double %C, %t2b.prod
  %p2_d.prod = fmul double %A, %c0c1_sq
  %p2_d = fadd double %t2b, %p2_d.prod

  %p0 = fptrunc double %p0_d to float
  %p1 = fptrunc double %p1_d to float
  %p2 = fptrunc double %p2_d to float

  ; idx = ((l * res + k) * res + j) * res + i
  %lr = mul i64 %l, %res
  %lrk = add i64 %lr, %k
  %lrkr = mul i64 %lrk, %res
  %lrkrj = add i64 %lrkr, %j
  %lrkrjr = mul i64 %lrkrj, %res
  %idx = add i64 %lrkrjr, %i
  %off = mul i64 %idx, 3
  %off1 = add i64 %off, 1
  %off2 = add i64 %off, 2
  %o0p = getelementptr float, ptr %out_buf, i64 %off
  %o1p = getelementptr float, ptr %out_buf, i64 %off1
  %o2p = getelementptr float, ptr %out_buf, i64 %off2
  store float %p0, ptr %o0p, align 4
  store float %p1, ptr %o1p, align 4
  store float %p2, ptr %o2p, align 4
  ret void
}

define internal void @row_worker(i64 %j_start, i64 %j_end, i32 %tid, ptr %ctx) nounwind {
entry:
  %coeffs = alloca [3 x double], align 8
  %rgb = alloca [3 x double], align 8
  %lp = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 0
  %rp = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 1
  %sp = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 2
  %op = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 3
  %l32 = load i32, ptr %lp, align 4
  %res32 = load i32, ptr %rp, align 4
  %scale = load ptr, ptr %sp, align 8
  %out_buf = load ptr, ptr %op, align 8

  %l = sext i32 %l32 to i64
  %res = sext i32 %res32 to i64
  %res_m1 = sub i64 %res, 1
  %res_m1_d = sitofp i64 %res_m1 to double
  %start = sdiv i64 %res, 5

  %l1 = add i64 %l, 1
  %l1m = srem i64 %l1, 3
  %l2 = add i64 %l, 2
  %l2m = srem i64 %l2, 3

  %c0p = getelementptr [3 x double], ptr %coeffs, i64 0, i64 0
  %c1p = getelementptr [3 x double], ptr %coeffs, i64 0, i64 1
  %c2p = getelementptr [3 x double], ptr %coeffs, i64 0, i64 2
  %rgb0p = getelementptr [3 x double], ptr %rgb, i64 0, i64 0
  %rl_p = getelementptr [3 x double], ptr %rgb, i64 0, i64 %l
  %rl1_p = getelementptr [3 x double], ptr %rgb, i64 0, i64 %l1m
  %rl2_p = getelementptr [3 x double], ptr %rgb, i64 0, i64 %l2m
  br label %j_loop

j_loop:
  %j = phi i64 [ %j_start, %entry ], [ %j1, %j_next ]
  %j_done = icmp sge i64 %j, %j_end
  br i1 %j_done, label %done, label %j_body

j_body:
  %jd = sitofp i64 %j to double
  %y = fdiv double %jd, %res_m1_d
  br label %i_loop

i_loop:
  %i = phi i64 [ 0, %j_body ], [ %i1, %i_next ]
  %i_done = icmp sge i64 %i, %res
  br i1 %i_done, label %j_next, label %i_body

i_body:
  %id = sitofp i64 %i to double
  %x = fdiv double %id, %res_m1_d
  store double 0.0, ptr %c0p, align 8
  store double 0.0, ptr %c1p, align 8
  store double 0.0, ptr %c2p, align 8
  br label %kup_loop

kup_loop:
  %ku = phi i64 [ %start, %i_body ], [ %ku1, %kup_store ]
  %ku_done = icmp sge i64 %ku, %res
  br i1 %ku_done, label %kdn_init, label %kup_step

kup_step:
  %skup = getelementptr float, ptr %scale, i64 %ku
  %bfu = load float, ptr %skup, align 4
  %bu = fpext float %bfu to double
  %xbu = fmul double %x, %bu
  %ybu = fmul double %y, %bu
  store double %bu, ptr %rl_p, align 8
  store double %xbu, ptr %rl1_p, align 8
  store double %ybu, ptr %rl2_p, align 8
  %oku = call i32 @gauss_newton(ptr %rgb0p, ptr %c0p, i32 15)
  %oku_bad = icmp eq i32 %oku, 0
  br i1 %oku_bad, label %kup_fail, label %kup_store

kup_fail:
  store atomic i32 1, ptr @g_lu_failed monotonic, align 4
  br label %kup_store

kup_store:
  call void @store_poly(ptr %out_buf, i64 %l, i64 %res, i64 %ku, i64 %j, i64 %i, ptr %c0p)
  %ku1 = add i64 %ku, 1
  br label %kup_loop

kdn_init:
  store double 0.0, ptr %c0p, align 8
  store double 0.0, ptr %c1p, align 8
  store double 0.0, ptr %c2p, align 8
  br label %kdn_loop

kdn_loop:
  %kd = phi i64 [ %start, %kdn_init ], [ %kd1, %kdn_store ]
  %kd_done = icmp slt i64 %kd, 0
  br i1 %kd_done, label %i_next, label %kdn_step

kdn_step:
  %skdp = getelementptr float, ptr %scale, i64 %kd
  %bfd = load float, ptr %skdp, align 4
  %bd = fpext float %bfd to double
  %xbd = fmul double %x, %bd
  %ybd = fmul double %y, %bd
  store double %bd, ptr %rl_p, align 8
  store double %xbd, ptr %rl1_p, align 8
  store double %ybd, ptr %rl2_p, align 8
  %okd = call i32 @gauss_newton(ptr %rgb0p, ptr %c0p, i32 15)
  %okd_bad = icmp eq i32 %okd, 0
  br i1 %okd_bad, label %kdn_fail, label %kdn_store

kdn_fail:
  store atomic i32 1, ptr @g_lu_failed monotonic, align 4
  br label %kdn_store

kdn_store:
  call void @store_poly(ptr %out_buf, i64 %l, i64 %res, i64 %kd, i64 %j, i64 %i, ptr %c0p)
  %kd1 = sub i64 %kd, 1
  br label %kdn_loop

i_next:
  %i1 = add i64 %i, 1
  br label %i_loop

j_next:
  %j1 = add i64 %j, 1
  br label %j_loop

done:
  ret void
}

; ============================================================================
; CLI Entry
; ============================================================================

define internal i32 @parse_gamut(ptr %s) nounwind {
entry:
  %e0 = call i32 @lml_str_eq_ascii_icase(ptr %s, ptr @s_srgb)
  %b0 = icmp ne i32 %e0, 0
  br i1 %b0, label %r0, label %c1
r0:
  ret i32 0
c1:
  %e1 = call i32 @lml_str_eq_ascii_icase(ptr %s, ptr @s_prophoto)
  %b1 = icmp ne i32 %e1, 0
  br i1 %b1, label %r1, label %c2
r1:
  ret i32 1
c2:
  %e2 = call i32 @lml_str_eq_ascii_icase(ptr %s, ptr @s_aces)
  %b2 = icmp ne i32 %e2, 0
  br i1 %b2, label %r2, label %c3
r2:
  ret i32 2
c3:
  %e3 = call i32 @lml_str_eq_ascii_icase(ptr %s, ptr @s_rec2020)
  %b3 = icmp ne i32 %e3, 0
  br i1 %b3, label %r3, label %c4
r3:
  ret i32 3
c4:
  %e4 = call i32 @lml_str_eq_ascii_icase(ptr %s, ptr @s_ergb)
  %b4 = icmp ne i32 %e4, 0
  br i1 %b4, label %r4, label %c5
r4:
  ret i32 4
c5:
  %e5 = call i32 @lml_str_eq_ascii_icase(ptr %s, ptr @s_xyz)
  %b5 = icmp ne i32 %e5, 0
  br i1 %b5, label %r5, label %c6
r5:
  ret i32 5
c6:
  %e6 = call i32 @lml_str_eq_ascii_icase(ptr %s, ptr @s_dcip3)
  %b6 = icmp ne i32 %e6, 0
  br i1 %b6, label %r6, label %bad
r6:
  ret i32 6
bad:
  ret i32 -1
}

define internal i32 @write_all_fd(i64 %fd, ptr %buf, i64 %len) nounwind {
entry:
  br label %loop
loop:
  %off = phi i64 [ 0, %entry ], [ %off_n, %adv ]
  %done = icmp sge i64 %off, %len
  br i1 %done, label %ret1, label %step
step:
  %rem = sub i64 %len, %off
  %big = icmp sgt i64 %rem, 1073741824
  %chunk = select i1 %big, i64 1073741824, i64 %rem
  %p = getelementptr i8, ptr %buf, i64 %off
  %w = call i64 @lml_fs_write(i64 %fd, ptr %p, i64 %chunk)
  %bad_lo = icmp sle i64 %w, 0
  %bad_hi = icmp sgt i64 %w, %chunk
  %bad = or i1 %bad_lo, %bad_hi
  br i1 %bad, label %ret0, label %adv
adv:
  %off_n = add i64 %off, %w
  br label %loop
ret1:
  ret i32 1
ret0:
  ret i32 0
}

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %res_val = alloca i64, align 8
  %endp = alloca ptr, align 8
  %ctx = alloca %struct.WorkerCtx, align 8
  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  %enough = icmp sge i32 %argc, 3
  br i1 %enough, label %parse_args, label %usage

usage:
  call void @pbrt_out(ptr @s_usage)
  ret i32 1

parse_args:
  %a1p = getelementptr ptr, ptr %argv, i64 1
  %a2p = getelementptr ptr, ptr %argv, i64 2
  %a1 = load ptr, ptr %a1p, align 8
  %out_path = load ptr, ptr %a2p, align 8
  %op_c0 = load i8, ptr %out_path, align 1
  %op_empty = icmp eq i8 %op_c0, 0
  br i1 %op_empty, label %usage, label %chk_gamut

chk_gamut:
  %has_g = icmp sge i32 %argc, 4
  br i1 %has_g, label %load_g, label %def_g
load_g:
  %a3p = getelementptr ptr, ptr %argv, i64 3
  %gstr = load ptr, ptr %a3p, align 8
  %gparsed = call i32 @parse_gamut(ptr %gstr)
  br label %g_checked
def_g:
  br label %g_checked
g_checked:
  %gamut = phi i32 [ %gparsed, %load_g ], [ 0, %def_g ]
  %gname = phi ptr [ %gstr, %load_g ], [ @s_srgb, %def_g ]
  %gok = icmp sge i32 %gamut, 0
  br i1 %gok, label %parse_res, label %bad_gamut

bad_gamut:
  call void @pbrt_err(ptr @s_bad_gamut)
  ret i32 1

parse_res:
  store i64 0, ptr %res_val, align 8
  store ptr null, ptr %endp, align 8
  %rok = call i32 @lml_parse_i64(ptr %a1, ptr %endp, ptr %res_val)
  %r_valid0 = icmp ne i32 %rok, 0
  br i1 %r_valid0, label %chk_res_end, label %bad_res

chk_res_end:
  %ep = load ptr, ptr %endp, align 8
  %ep_ok = icmp ne ptr %ep, null
  br i1 %ep_ok, label %chk_res_nul, label %bad_res

chk_res_nul:
  %ec = load i8, ptr %ep, align 1
  %e_nul = icmp eq i8 %ec, 0
  %res64 = load i64, ptr %res_val, align 8
  %r_ge = icmp sge i64 %res64, 2
  %r_le = icmp sle i64 %res64, 1024
  %r_rng = and i1 %r_ge, %r_le
  %r_valid = and i1 %e_nul, %r_rng
  br i1 %r_valid, label %run, label %bad_res

bad_res:
  call void @pbrt_err(ptr @s_bad_res)
  ret i32 1

run:
  call void @pbrt_out(ptr @s_opt_msg)
  call void @pbrt_out(ptr %gname)
  call void @pbrt_out(ptr @s_opt_tail)

  ; Checked output buffer size: 4 + (res + 9*res^3)*4 bytes
  %m_sq = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %res64, i64 %res64)
  %res_sq = extractvalue { i64, i1 } %m_sq, 0
  %ov_sq = extractvalue { i64, i1 } %m_sq, 1
  %m_cu = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %res_sq, i64 %res64)
  %res_cu = extractvalue { i64, i1 } %m_cu, 0
  %ov_cu = extractvalue { i64, i1 } %m_cu, 1
  %m_dc = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %res_cu, i64 9)
  %data_cnt = extractvalue { i64, i1 } %m_dc, 0
  %ov_dc = extractvalue { i64, i1 } %m_dc, 1
  %tot_floats = add i64 %res64, %data_cnt
  %ov_tf = icmp ult i64 %tot_floats, %data_cnt
  %m_fb = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %tot_floats, i64 4)
  %tot_fbytes = extractvalue { i64, i1 } %m_fb, 0
  %ov_fb = extractvalue { i64, i1 } %m_fb, 1
  %ov_tb = icmp ugt i64 %tot_fbytes, 9223372036854775803
  %ov0 = or i1 %ov_sq, %ov_cu
  %ov1 = or i1 %ov0, %ov_dc
  %ov2 = or i1 %ov1, %ov_tf
  %ov3 = or i1 %ov2, %ov_fb
  %ov_any = or i1 %ov3, %ov_tb
  br i1 %ov_any, label %bad_res, label %do_alloc

do_alloc:
  %tot_bytes = add i64 4, %tot_fbytes
  %buf = call ptr @pbrt_os_mmap(i64 %tot_bytes)
  %buf_null = icmp eq ptr %buf, null
  br i1 %buf_null, label %alloc_fail, label %init_work

alloc_fail:
  call void @pbrt_err(ptr @s_alloc_fail)
  ret i32 1

init_work:
  call void @init_tables(i32 %gamut)
  call void @lml_parallel_init(i32 0)
  store atomic i32 0, ptr @g_lu_failed monotonic, align 4

  %res32 = trunc i64 %res64 to i32
  store i32 %res32, ptr %buf, align 4
  %scale = getelementptr i8, ptr %buf, i64 4
  %sc_bytes = shl i64 %res64, 2
  %data_off = add i64 4, %sc_bytes
  %out_buf = getelementptr i8, ptr %buf, i64 %data_off

  ; Populate scale[k] = (float)smoothstep(smoothstep(k / (res - 1)))
  %rm1 = sub i64 %res64, 1
  %rm1_d = sitofp i64 %rm1 to double
  br label %sc_loop

sc_loop:
  %sk = phi i64 [ 0, %init_work ], [ %sk1, %sc_loop ]
  %skd = sitofp i64 %sk to double
  %st = fdiv double %skd, %rm1_d
  %ss1 = call double @smoothstep_f64(double %st)
  %ss2 = call double @smoothstep_f64(double %ss1)
  %ssf = fptrunc double %ss2 to float
  %skp = getelementptr float, ptr %scale, i64 %sk
  store float %ssf, ptr %skp, align 4
  %sk1 = add i64 %sk, 1
  %smore = icmp slt i64 %sk1, %res64
  br i1 %smore, label %sc_loop, label %opt_init

opt_init:
  %ctx_l = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 0
  %ctx_r = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 1
  %ctx_s = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 2
  %ctx_o = getelementptr %struct.WorkerCtx, ptr %ctx, i64 0, i32 3
  store i32 %res32, ptr %ctx_r, align 4
  store ptr %scale, ptr %ctx_s, align 8
  store ptr %out_buf, ptr %ctx_o, align 8
  br label %l_loop

l_loop:
  %l = phi i32 [ 0, %opt_init ], [ %l1, %l_loop ]
  store i32 %l, ptr %ctx_l, align 4
  call void @lml_parallel_for(i64 0, i64 %res64, i64 1, ptr @row_worker, ptr %ctx)
  %l1 = add i32 %l, 1
  %lmore = icmp slt i32 %l1, 3
  br i1 %lmore, label %l_loop, label %chk_lu

chk_lu:
  %lu_err = load atomic i32, ptr @g_lu_failed acquire, align 4
  %has_lu_err = icmp ne i32 %lu_err, 0
  br i1 %has_lu_err, label %lu_abort, label %write_out

lu_abort:
  call void @pbrt_os_munmap(ptr %buf, i64 %tot_bytes)
  call void @lml_parallel_cleanup()
  ret i32 1

write_out:
  %fd = call i64 @lml_fs_open(ptr %out_path, i32 1, i32 420)
  %fd_ok = icmp sge i64 %fd, 0
  br i1 %fd_ok, label %do_write, label %open_fail

open_fail:
  call void @pbrt_err(ptr @s_open_fail)
  call void @pbrt_os_munmap(ptr %buf, i64 %tot_bytes)
  call void @lml_parallel_cleanup()
  ret i32 1

do_write:
  %wr_ok = call i32 @write_all_fd(i64 %fd, ptr %buf, i64 %tot_bytes)
  %cl_r = call i32 @lml_fs_close(i64 %fd)
  call void @pbrt_os_munmap(ptr %buf, i64 %tot_bytes)
  call void @lml_parallel_cleanup()
  %w_good = icmp ne i32 %wr_ok, 0
  %cl_good = icmp sge i32 %cl_r, 0
  %all_ok = and i1 %w_good, %cl_good
  br i1 %all_ok, label %write_ok, label %write_fail

write_fail:
  call void @pbrt_err(ptr @s_write_fail)
  ret i32 1

write_ok:
  call void @pbrt_out(ptr @s_done_msg)
  call void @pbrt_out(ptr %out_path)
  call void @pbrt_out(ptr @s_nl)
  ret i32 0
}
