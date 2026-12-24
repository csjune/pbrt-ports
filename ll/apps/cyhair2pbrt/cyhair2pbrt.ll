; apps/cyhair2pbrt/cyhair2pbrt.ll -- Zero-CRT pure LLVM IR port of pbrt-v4 cyhair2pbrt.
; Converts Cem Yuksel CyHair (.hair) binary files to pbrt-v4 cubic Bezier curve shapes.

%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.Real3 = type { float, float, float }
%struct.CyHair = type {
  ptr,  ; 0: segments (u16*) or null
  ptr,  ; 1: points (float*, 3 * total_points)
  ptr,  ; 2: thicknesses (float*) or null
  ptr,  ; 3: transparencies (float*) or null
  ptr,  ; 4: colors (float*) or null
  ptr,  ; 5: strand_offsets (u64*)
  i32,  ; 6: flags
  i32,  ; 7: num_strands
  i32,  ; 8: total_points
  i32,  ; 9: default_segments
  float ; 10: default_thickness
}

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_read(i64, ptr, i64)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i32 @lml_fs_close(i64)
declare void @pbrt_out(ptr)
declare void @pbrt_err(ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare i32 @lml_parse_f64(ptr, ptr, ptr)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_u64(ptr, i64)
declare void @lml_fmt_f64(ptr, double, i32)

declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare void @lml_buf_clear(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_str_eq(ptr, ptr)
declare double @llvm.fabs.f64(double)
declare double @llvm.floor.f64(double)
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)

; Catmull-Rom to Cubic Bezier conversion matrices (exact IEEE-754 f32 literals)
@c_toC2B = private unnamed_addr constant [16 x float] [
  float 0.0,                 float 1.0, float 0.0,                 float 0.0,
  float 0xBFC5555560000000,  float 1.0, float 0x3FC5555560000000,  float 0.0,
  float 0.0,                 float 0x3FC5555560000000, float 1.0,  float 0xBFC5555560000000,
  float 0.0,                 float 0.0, float 1.0,                 float 0.0
], align 16

@c_toC2B0 = private unnamed_addr constant [16 x float] [
  float 0.0, float 1.0,                float 0.0,                float 0.0,
  float 0.0, float 0.5,                float 0x3FE5555560000000, float 0xBFC5555560000000,
  float 0.0, float 0x3FC5555560000000, float 1.0,                float 0xBFC5555560000000,
  float 0.0, float 0.0,                float 1.0,                float 0.0
], align 16

@c_toC2B1 = private unnamed_addr constant [16 x float] [
  float 0.0,                 float 1.0,                float 0.0, float 0.0,
  float 0xBFC5555560000000,  float 1.0,                float 0x3FC5555560000000, float 0.0,
  float 0xBFC5555560000000,  float 0x3FE5555560000000, float 0.5, float 0.0,
  float 0.0,                 float 0.0,                float 1.0, float 0.0
], align 16

; Strings
@s_help = private unnamed_addr constant [7 x i8] c"--help\00", align 1
@s_h = private unnamed_addr constant [3 x i8] c"-h\00", align 1
@s_dash = private unnamed_addr constant [2 x i8] c"-\00", align 1
@s_usage = private unnamed_addr constant [87 x i8] c"usage: cyhair2pbrt [CyHair filename] [pbrt output filename] (max strands) (thickness)\0A\00", align 1
@s_open_err = private unnamed_addr constant [23 x i8] c": unable to open file\0A\00", align 1
@s_no_pts = private unnamed_addr constant [26 x i8] c"No point data in CyHair.\0A\00", align 1
@s_no_seg = private unnamed_addr constant [41 x i8] c"No valid segment information in CyHair.\0A\00", align 1
@s_fail_seg = private unnamed_addr constant [38 x i8] c"Failed to read CyHair segments data.\0A\00", align 1
@s_has_pts = private unnamed_addr constant [22 x i8] c"[CyHair] Has points.\0A\00", align 1
@s_fail_pts = private unnamed_addr constant [36 x i8] c"Failed to read CyHair points data.\0A\00", align 1
@s_has_thk = private unnamed_addr constant [25 x i8] c"[CyHair] Has thickness.\0A\00", align 1
@s_fail_thk = private unnamed_addr constant [39 x i8] c"Failed to read CyHair thickness data.\0A\00", align 1
@s_has_trn = private unnamed_addr constant [28 x i8] c"[CyHair] Has transparency.\0A\00", align 1
@s_fail_trn = private unnamed_addr constant [44 x i8] c"Failed to read CyHair transparencies data.\0A\00", align 1
@s_has_col = private unnamed_addr constant [21 x i8] c"[CyHair] Has color.\0A\00", align 1
@s_fail_col = private unnamed_addr constant [36 x i8] c"Failed to read CyHair colors data.\0A\00", align 1
@s_load_fail0 = private unnamed_addr constant [30 x i8] c"Failed to load CyHair file [ \00", align 1
@s_load_fail1 = private unnamed_addr constant [4 x i8] c" ]\0A\00", align 1
@s_conv_fail = private unnamed_addr constant [31 x i8] c"Failed to convert CyHair data\0A\00", align 1
@s_hair_c0 = private unnamed_addr constant [22 x i8] c"[Hair] Convert first \00", align 1
@s_hair_c1 = private unnamed_addr constant [15 x i8] c" strands from \00", align 1
@s_hair_c2 = private unnamed_addr constant [37 x i8] c" strands in the original hair data.\0A\00", align 1
@s_slash = private unnamed_addr constant [4 x i8] c" / \00", align 1
@s_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@s_hdr0 = private unnamed_addr constant [19 x i8] c"# Converted from \22\00", align 1
@s_hdr1 = private unnamed_addr constant [20 x i8] c"\22 by cyhair2pbrt\0A# \00", align 1
@s_hdr2 = private unnamed_addr constant [25 x i8] c"The number of strands = \00", align 1
@s_hdr3 = private unnamed_addr constant [20 x i8] c". user_thickness = \00", align 1
@s_hdr4 = private unnamed_addr constant [19 x i8] c"\0A# Scene bounds: (\00", align 1
@s_comma_sp = private unnamed_addr constant [3 x i8] c", \00", align 1
@s_mid_b = private unnamed_addr constant [6 x i8] c") - (\00", align 1
@s_end_b = private unnamed_addr constant [5 x i8] c")\0A\0A\0A\00", align 1
@s_curve_pfx = private unnamed_addr constant [57 x i8] c"Shape \22curve\22 \22string type\22 [ \22cylinder\22 ] \22point3 P\22 [ \00", align 1
@s_curve_w0 = private unnamed_addr constant [21 x i8] c" ] \22float width0\22 [ \00", align 1
@s_curve_w1 = private unnamed_addr constant [21 x i8] c" ] \22float width1\22 [ \00", align 1
@s_curve_end = private unnamed_addr constant [4 x i8] c" ]\0A\00", align 1
@s_done0 = private unnamed_addr constant [11 x i8] c"Converted \00", align 1
@s_done1 = private unnamed_addr constant [11 x i8] c" strands.\0A\00", align 1
@s_pos_1e30 = private unnamed_addr constant [39 x i8] c"1000000000000000019884624838656.000000\00", align 1
@s_dot_zeros6 = private unnamed_addr constant [8 x i8] c".000000\00", align 1
@s_nan = private unnamed_addr constant [4 x i8] c"NaN\00", align 1
@s_inf = private unnamed_addr constant [4 x i8] c"Inf\00", align 1
@s_write_err = private unnamed_addr constant [24 x i8] c"Failed writing output.\0A\00", align 1
@s_bad_arg = private unnamed_addr constant [27 x i8] c"Invalid numeric argument.\0A\00", align 1

; ============================================================================
; I/O & Formatting Helpers
; ============================================================================

define internal i32 @read_exact(i64 %fd, ptr %buf, i64 %n) nounwind {
entry:
  %bad_n = icmp sle i64 %n, 0
  br i1 %bad_n, label %fail, label %loop
loop:
  %tot = phi i64 [ 0, %entry ], [ %tot1, %step ]
  %done = icmp sge i64 %tot, %n
  br i1 %done, label %ok, label %step
step:
  %rem = sub i64 %n, %tot
  %dst = getelementptr i8, ptr %buf, i64 %tot
  %got = call i64 @lml_fs_read(i64 %fd, ptr %dst, i64 %rem)
  %eof = icmp sle i64 %got, 0
  %tot1 = add i64 %tot, %got
  br i1 %eof, label %fail, label %loop
ok:
  ret i32 1
fail:
  ret i32 0
}

define internal i32 @flush_buf(i64 %fd, ptr %buf) nounwind {
entry:
  %lp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 1
  %len32 = load i32, ptr %lp, align 4
  %empty = icmp sle i32 %len32, 0
  br i1 %empty, label %ret_ok, label %wr_prep
wr_prep:
  %dp = getelementptr %struct.LmlByteBuf, ptr %buf, i64 0, i32 0
  %data = load ptr, ptr %dp, align 8
  %len64 = sext i32 %len32 to i64
  br label %wr_loop
wr_loop:
  %off = phi i64 [ 0, %wr_prep ], [ %off_n, %wr_adv ]
  %done = icmp sge i64 %off, %len64
  br i1 %done, label %wr_ok, label %wr_step
wr_step:
  %rem = sub i64 %len64, %off
  %big = icmp sgt i64 %rem, 1073741824
  %chunk = select i1 %big, i64 1073741824, i64 %rem
  %ptr_c = getelementptr i8, ptr %data, i64 %off
  %wr = call i64 @lml_fs_write(i64 %fd, ptr %ptr_c, i64 %chunk)
  %bad_lo = icmp sle i64 %wr, 0
  %bad_hi = icmp sgt i64 %wr, %chunk
  %bad = or i1 %bad_lo, %bad_hi
  br i1 %bad, label %wr_fail, label %wr_adv
wr_adv:
  %off_n = add i64 %off, %wr
  br label %wr_loop
wr_ok:
  call void @lml_buf_clear(ptr %buf)
  ret i32 1
wr_fail:
  call void @lml_buf_clear(ptr %buf)
  ret i32 0
ret_ok:
  ret i32 1
}

define internal void @fmt_f64_fixed6(ptr %buf, double %v) nounwind {
entry:
  %ftmp = alloca [6 x i8], align 1
  %av = call double @llvm.fabs.f64(double %v)
  %lt12 = fcmp olt double %av, 1000000000000.0
  br i1 %lt12, label %normal, label %chk_nan
normal:
  call void @lml_fmt_f64(ptr %buf, double %v, i32 6)
  ret void
chk_nan:
  %is_nan = fcmp uno double %v, %v
  br i1 %is_nan, label %emit_nan, label %chk_sgn
emit_nan:
  %rn = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nan)
  ret void
chk_sgn:
  %bits = bitcast double %v to i64
  %is_neg = icmp slt i64 %bits, 0
  br i1 %is_neg, label %emit_neg, label %chk_inf
emit_neg:
  %rm = call i32 @lml_buf_push_u8(ptr %buf, i8 45)
  br label %chk_inf
chk_inf:
  %is_inf = fcmp oeq double %av, 0x7FF0000000000000
  br i1 %is_inf, label %emit_inf, label %chk_exact_frac
emit_inf:
  %ri = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_inf)
  ret void
chk_exact_frac:
  ; 1e12 <= av < 2^52 (can still have fractional digits)
  %lt_2p52 = fcmp olt double %av, 0x4330000000000000
  br i1 %lt_2p52, label %do_frac, label %chk_u64
do_frac:
  %fl = call double @llvm.floor.f64(double %av)
  %frac = fsub double %av, %fl
  %fsc = fmul double %frac, 1000000.0
  %fsc_r = fadd double %fsc, 0.5
  %fint = fptoui double %fsc_r to i64
  %carry = icmp uge i64 %fint, 1000000
  %ip0 = fptoui double %fl to i64
  %ip1 = add i64 %ip0, 1
  %ip = select i1 %carry, i64 %ip1, i64 %ip0
  %fr = select i1 %carry, i64 0, i64 %fint
  call void @lml_fmt_u64(ptr %buf, i64 %ip)
  %rd = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  br label %floop
floop:
  %fi = phi i32 [ 6, %do_frac ], [ %fi1, %floop ]
  %fcur = phi i64 [ %fr, %do_frac ], [ %fq, %floop ]
  %fi1 = sub i32 %fi, 1
  %fq = udiv i64 %fcur, 10
  %frem = urem i64 %fcur, 10
  %fd = trunc i64 %frem to i8
  %fch = add i8 %fd, 48
  %fi64 = zext i32 %fi1 to i64
  %fp = getelementptr [6 x i8], ptr %ftmp, i64 0, i64 %fi64
  store i8 %fch, ptr %fp, align 1
  %fmore = icmp sgt i32 %fi1, 0
  br i1 %fmore, label %floop, label %fpush
fpush:
  %pf = call i32 @lml_buf_push_bytes(ptr %buf, ptr %ftmp, i32 6)
  ret void
chk_u64:
  ; 2^52 <= av < 1e19: exact integer, fits in u64
  %lt_1e19 = fcmp olt double %av, 0x43E158E460913D00
  br i1 %lt_1e19, label %do_u64, label %chk_1e30
do_u64:
  %iu = fptoui double %av to i64
  call void @lml_fmt_u64(ptr %buf, i64 %iu)
  %dz = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_dot_zeros6)
  ret void
chk_1e30:
  %is_1e30 = fcmp oeq double %av, 0x46293E5939A08CEA
  br i1 %is_1e30, label %emit_1e30, label %scale_huge
emit_1e30:
  %p1e30 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_pos_1e30)
  ret void
scale_huge:
  br label %sh_loop
sh_loop:
  %sv = phi double [ %av, %scale_huge ], [ %sv1, %sh_step ]
  %nz = phi i32 [ 0, %scale_huge ], [ %nz1, %sh_step ]
  %big = fcmp oge double %sv, 0x43ABC16D674EC800 ; 1e18
  br i1 %big, label %sh_step, label %sh_emit
sh_step:
  %sv1 = fdiv double %sv, 10.0
  %nz1 = add i32 %nz, 1
  br label %sh_loop
sh_emit:
  %su = fptoui double %sv to i64
  call void @lml_fmt_u64(ptr %buf, i64 %su)
  br label %z_loop
z_loop:
  %zi = phi i32 [ 0, %sh_emit ], [ %zi1, %z_step ]
  %zm = icmp slt i32 %zi, %nz
  br i1 %zm, label %z_step, label %z_done
z_step:
  %pz = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %zi1 = add i32 %zi, 1
  br label %z_loop
z_done:
  %dz2 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_dot_zeros6)
  ret void
}

define internal void @out_buf_flush(ptr %buf) nounwind {
entry:
  %r = call i32 @flush_buf(i64 1, ptr %buf)
  ret void
}

define internal void @err_buf_flush(ptr %buf) nounwind {
entry:
  %r = call i32 @flush_buf(i64 2, ptr %buf)
  ret void
}

; ============================================================================
; CyHair Loader
; ============================================================================

define internal void @cyhair_free(ptr %h) nounwind {
entry:
  %p0 = getelementptr %struct.CyHair, ptr %h, i64 0, i32 0
  %p1 = getelementptr %struct.CyHair, ptr %h, i64 0, i32 1
  %p2 = getelementptr %struct.CyHair, ptr %h, i64 0, i32 2
  %p3 = getelementptr %struct.CyHair, ptr %h, i64 0, i32 3
  %p4 = getelementptr %struct.CyHair, ptr %h, i64 0, i32 4
  %p5 = getelementptr %struct.CyHair, ptr %h, i64 0, i32 5
  %v0 = load ptr, ptr %p0, align 8
  %v1 = load ptr, ptr %p1, align 8
  %v2 = load ptr, ptr %p2, align 8
  %v3 = load ptr, ptr %p3, align 8
  %v4 = load ptr, ptr %p4, align 8
  %v5 = load ptr, ptr %p5, align 8
  call void @lml_free(ptr %v0)
  call void @lml_free(ptr %v1)
  call void @lml_free(ptr %v2)
  call void @lml_free(ptr %v3)
  call void @lml_free(ptr %v4)
  call void @lml_free(ptr %v5)
  ret void
}

define internal i32 @cyhair_load(ptr %h, ptr %filename) nounwind {
entry:
  %hdr = alloca [128 x i8], align 4
  %fd = call i64 @lml_fs_open(ptr %filename, i32 0, i32 0)
  %bad_fd = icmp slt i64 %fd, 0
  br i1 %bad_fd, label %ret0, label %rd_hdr
rd_hdr:
  %ok_h = call i32 @read_exact(i64 %fd, ptr %hdr, i64 128)
  %h_fail = icmp eq i32 %ok_h, 0
  br i1 %h_fail, label %fail_close, label %chk_magic
chk_magic:
  %m0 = load i8, ptr %hdr, align 1
  %m1p = getelementptr i8, ptr %hdr, i64 1
  %m1 = load i8, ptr %m1p, align 1
  %m2p = getelementptr i8, ptr %hdr, i64 2
  %m2 = load i8, ptr %m2p, align 1
  %m3p = getelementptr i8, ptr %hdr, i64 3
  %m3 = load i8, ptr %m3p, align 1
  %ok0 = icmp eq i8 %m0, 72 ; 'H'
  %ok1 = icmp eq i8 %m1, 65 ; 'A'
  %ok2 = icmp eq i8 %m2, 73 ; 'I'
  %ok3 = icmp eq i8 %m3, 82 ; 'R'
  %a01 = and i1 %ok0, %ok1
  %a23 = and i1 %ok2, %ok3
  %m_ok = and i1 %a01, %a23
  br i1 %m_ok, label %parse_hdr, label %fail_close
parse_hdr:
  %p_ns = getelementptr i8, ptr %hdr, i64 4
  %p_tp = getelementptr i8, ptr %hdr, i64 8
  %p_fl = getelementptr i8, ptr %hdr, i64 12
  %p_ds = getelementptr i8, ptr %hdr, i64 16
  %p_dt = getelementptr i8, ptr %hdr, i64 20
  %num_strands = load i32, ptr %p_ns, align 4
  %total_points = load i32, ptr %p_tp, align 4
  %flags = load i32, ptr %p_fl, align 4
  %def_seg = load i32, ptr %p_ds, align 4
  %def_thk = load float, ptr %p_dt, align 4

  ; Reject num_strands > INT32_MAX (signed negative i32)
  %ns_neg = icmp slt i32 %num_strands, 0
  br i1 %ns_neg, label %fail_close, label %store_hdr
store_hdr:

  %hf_fl = getelementptr %struct.CyHair, ptr %h, i64 0, i32 6
  %hf_ns = getelementptr %struct.CyHair, ptr %h, i64 0, i32 7
  %hf_tp = getelementptr %struct.CyHair, ptr %h, i64 0, i32 8
  %hf_ds = getelementptr %struct.CyHair, ptr %h, i64 0, i32 9
  %hf_dt = getelementptr %struct.CyHair, ptr %h, i64 0, i32 10
  store i32 %flags, ptr %hf_fl, align 4
  store i32 %num_strands, ptr %hf_ns, align 4
  store i32 %total_points, ptr %hf_tp, align 4
  store i32 %def_seg, ptr %hf_ds, align 4
  store float %def_thk, ptr %hf_dt, align 4

  %f_seg = and i32 %flags, 1
  %f_pts = and i32 %flags, 2
  %f_thk = and i32 %flags, 4
  %f_trn = and i32 %flags, 8
  %f_col = and i32 %flags, 16
  %has_seg = icmp ne i32 %f_seg, 0
  %has_pts = icmp ne i32 %f_pts, 0
  br i1 %has_pts, label %chk_seg_info, label %no_pts
no_pts:
  call void @pbrt_out(ptr @s_no_pts)
  br label %fail_close
chk_seg_info:
  %bad_ds = icmp slt i32 %def_seg, 1
  %no_seg_info = and i1 %bad_ds, true
  %no_seg_flag = xor i1 %has_seg, true
  %seg_invalid = and i1 %no_seg_info, %no_seg_flag
  br i1 %seg_invalid, label %no_seg, label %rd_segs
no_seg:
  call void @pbrt_out(ptr @s_no_seg)
  br label %fail_close

rd_segs:
  %ns64 = zext i32 %num_strands to i64
  %tp64 = zext i32 %total_points to i64
  br i1 %has_seg, label %do_rd_segs, label %rd_pts
do_rd_segs:
  %seg_bytes = shl i64 %ns64, 1
  %seg_buf = call ptr @lml_alloc_zero(i64 %seg_bytes)
  %seg_null = icmp eq ptr %seg_buf, null
  br i1 %seg_null, label %fail_seg, label %rd_seg_go
rd_seg_go:
  %seg_ok = call i32 @read_exact(i64 %fd, ptr %seg_buf, i64 %seg_bytes)
  %seg_bad = icmp eq i32 %seg_ok, 0
  br i1 %seg_bad, label %fail_seg, label %st_seg
fail_seg:
  call void @lml_free(ptr %seg_buf)
  call void @pbrt_out(ptr @s_fail_seg)
  br label %fail_close
st_seg:
  %hf_seg = getelementptr %struct.CyHair, ptr %h, i64 0, i32 0
  store ptr %seg_buf, ptr %hf_seg, align 8
  br label %rd_pts

rd_pts:
  call void @pbrt_out(ptr @s_has_pts)
  %pts_bytes = mul i64 %tp64, 12
  %pts_buf = call ptr @lml_alloc_zero(i64 %pts_bytes)
  %pts_null = icmp eq ptr %pts_buf, null
  br i1 %pts_null, label %fail_pts, label %rd_pts_go
rd_pts_go:
  %pts_ok = call i32 @read_exact(i64 %fd, ptr %pts_buf, i64 %pts_bytes)
  %pts_bad = icmp eq i32 %pts_ok, 0
  br i1 %pts_bad, label %fail_pts, label %st_pts
fail_pts:
  call void @lml_free(ptr %pts_buf)
  call void @pbrt_out(ptr @s_fail_pts)
  br label %fail_close
st_pts:
  %hf_pts = getelementptr %struct.CyHair, ptr %h, i64 0, i32 1
  store ptr %pts_buf, ptr %hf_pts, align 8
  %has_thk = icmp ne i32 %f_thk, 0
  br i1 %has_thk, label %do_rd_thk, label %chk_trn

do_rd_thk:
  call void @pbrt_out(ptr @s_has_thk)
  %thk_bytes = shl i64 %tp64, 2
  %thk_buf = call ptr @lml_alloc_zero(i64 %thk_bytes)
  %thk_null = icmp eq ptr %thk_buf, null
  br i1 %thk_null, label %fail_thk, label %rd_thk_go
rd_thk_go:
  %thk_ok = call i32 @read_exact(i64 %fd, ptr %thk_buf, i64 %thk_bytes)
  %thk_bad = icmp eq i32 %thk_ok, 0
  br i1 %thk_bad, label %fail_thk, label %st_thk
fail_thk:
  call void @lml_free(ptr %thk_buf)
  call void @pbrt_out(ptr @s_fail_thk)
  br label %fail_close
st_thk:
  %hf_thk = getelementptr %struct.CyHair, ptr %h, i64 0, i32 2
  store ptr %thk_buf, ptr %hf_thk, align 8
  br label %chk_trn

chk_trn:
  %has_trn = icmp ne i32 %f_trn, 0
  br i1 %has_trn, label %do_rd_trn, label %chk_col
do_rd_trn:
  call void @pbrt_out(ptr @s_has_trn)
  %trn_bytes = shl i64 %tp64, 2
  %trn_buf = call ptr @lml_alloc_zero(i64 %trn_bytes)
  %trn_null = icmp eq ptr %trn_buf, null
  br i1 %trn_null, label %fail_trn, label %rd_trn_go
rd_trn_go:
  %trn_ok = call i32 @read_exact(i64 %fd, ptr %trn_buf, i64 %trn_bytes)
  %trn_bad = icmp eq i32 %trn_ok, 0
  br i1 %trn_bad, label %fail_trn, label %st_trn
fail_trn:
  call void @lml_free(ptr %trn_buf)
  call void @pbrt_out(ptr @s_fail_trn)
  br label %fail_close
st_trn:
  %hf_trn = getelementptr %struct.CyHair, ptr %h, i64 0, i32 3
  store ptr %trn_buf, ptr %hf_trn, align 8
  br label %chk_col

chk_col:
  %has_col = icmp ne i32 %f_col, 0
  br i1 %has_col, label %do_rd_col, label %build_off
do_rd_col:
  call void @pbrt_out(ptr @s_has_col)
  %col_bytes = mul i64 %tp64, 12
  %col_buf = call ptr @lml_alloc_zero(i64 %col_bytes)
  %col_null = icmp eq ptr %col_buf, null
  br i1 %col_null, label %fail_col, label %rd_col_go
rd_col_go:
  %col_ok = call i32 @read_exact(i64 %fd, ptr %col_buf, i64 %col_bytes)
  %col_bad = icmp eq i32 %col_ok, 0
  br i1 %col_bad, label %fail_col, label %st_col
fail_col:
  call void @lml_free(ptr %col_buf)
  call void @pbrt_out(ptr @s_fail_col)
  br label %fail_close
st_col:
  %hf_col = getelementptr %struct.CyHair, ptr %h, i64 0, i32 4
  store ptr %col_buf, ptr %hf_col, align 8
  br label %build_off

build_off:
  %_lml_cl_1 = call i32 @lml_fs_close(i64 %fd)
  %no_strands = icmp eq i64 %ns64, 0
  br i1 %no_strands, label %ret1, label %alloc_off
alloc_off:
  %m_ob = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %ns64, i64 8)
  %off_bytes = extractvalue { i64, i1 } %m_ob, 0
  %ov_ob = extractvalue { i64, i1 } %m_ob, 1
  br i1 %ov_ob, label %ret0, label %do_alloc_off
do_alloc_off:
  %off_buf = call ptr @lml_alloc_zero(i64 %off_bytes)
  %off_null = icmp eq ptr %off_buf, null
  br i1 %off_null, label %ret0, label %off_init
off_init:
  %hf_off = getelementptr %struct.CyHair, ptr %h, i64 0, i32 5
  store ptr %off_buf, ptr %hf_off, align 8
  store i64 0, ptr %off_buf, align 8
  %hf_seg_p = getelementptr %struct.CyHair, ptr %h, i64 0, i32 0
  %seg_arr = load ptr, ptr %hf_seg_p, align 8
  %has_seg_arr = icmp ne ptr %seg_arr, null
  br label %off_loop
off_loop:
  %oi = phi i64 [ 1, %off_init ], [ %oi1, %off_st ]
  %prev_off = phi i64 [ 0, %off_init ], [ %cur_off, %off_st ]
  %omore = icmp ult i64 %oi, %ns64
  br i1 %omore, label %off_step, label %ret1
off_step:
  %im1 = sub i64 %oi, 1
  br i1 %has_seg_arr, label %ld_s, label %use_ds
ld_s:
  %sp_e = getelementptr i16, ptr %seg_arr, i64 %im1
  %sv16 = load i16, ptr %sp_e, align 2
  %sv32 = zext i16 %sv16 to i32
  br label %off_upd
use_ds:
  br label %off_upd
off_upd:
  %nseg = phi i32 [ %sv32, %ld_s ], [ %def_seg, %use_ds ]
  %nseg64 = zext i32 %nseg to i64
  %nseg1 = add i64 %nseg64, 1
  %cur_off = add i64 %prev_off, %nseg1
  %ov_off = icmp ult i64 %cur_off, %prev_off
  %gt_tp = icmp ugt i64 %cur_off, %tp64
  %bad_off = or i1 %ov_off, %gt_tp
  br i1 %bad_off, label %ret0, label %off_st
off_st:
  %op = getelementptr i64, ptr %off_buf, i64 %oi
  store i64 %cur_off, ptr %op, align 8
  %oi1 = add i64 %oi, 1
  br label %off_loop

ret1:
  ret i32 1
fail_close:
  %_lml_cl_2 = call i32 @lml_fs_close(i64 %fd)
  br label %ret0
ret0:
  ret i32 0
}

; ============================================================================
; Catmull-Rom to Cubic Bezier
; ============================================================================

define internal void @mul_mat4_real3(ptr %out_q, ptr %mat, ptr %in_p) nounwind {
entry:
  %p0x = load float, ptr %in_p, align 4
  %p0y_p = getelementptr float, ptr %in_p, i64 1
  %p0y = load float, ptr %p0y_p, align 4
  %p0z_p = getelementptr float, ptr %in_p, i64 2
  %p0z = load float, ptr %p0z_p, align 4

  %p1x_p = getelementptr float, ptr %in_p, i64 3
  %p1x = load float, ptr %p1x_p, align 4
  %p1y_p = getelementptr float, ptr %in_p, i64 4
  %p1y = load float, ptr %p1y_p, align 4
  %p1z_p = getelementptr float, ptr %in_p, i64 5
  %p1z = load float, ptr %p1z_p, align 4

  %p2x_p = getelementptr float, ptr %in_p, i64 6
  %p2x = load float, ptr %p2x_p, align 4
  %p2y_p = getelementptr float, ptr %in_p, i64 7
  %p2y = load float, ptr %p2y_p, align 4
  %p2z_p = getelementptr float, ptr %in_p, i64 8
  %p2z = load float, ptr %p2z_p, align 4

  %p3x_p = getelementptr float, ptr %in_p, i64 9
  %p3x = load float, ptr %p3x_p, align 4
  %p3y_p = getelementptr float, ptr %in_p, i64 10
  %p3y = load float, ptr %p3y_p, align 4
  %p3z_p = getelementptr float, ptr %in_p, i64 11
  %p3z = load float, ptr %p3z_p, align 4
  br label %loop
loop:
  %r = phi i64 [ 0, %entry ], [ %r1, %loop ]
  %row = shl i64 %r, 2
  %m0p = getelementptr float, ptr %mat, i64 %row
  %m0 = load float, ptr %m0p, align 4
  %r01 = add i64 %row, 1
  %m1p = getelementptr float, ptr %mat, i64 %r01
  %m1 = load float, ptr %m1p, align 4
  %r02 = add i64 %row, 2
  %m2p = getelementptr float, ptr %mat, i64 %r02
  %m2 = load float, ptr %m2p, align 4
  %r03 = add i64 %row, 3
  %m3p = getelementptr float, ptr %mat, i64 %r03
  %m3 = load float, ptr %m3p, align 4

  %x0 = fmul float %m0, %p0x
  %x1 = fmul float %m1, %p1x
  %x2 = fmul float %m2, %p2x
  %x3 = fmul float %m3, %p3x
  %xs0 = fadd float %x0, %x1
  %xs1 = fadd float %xs0, %x2
  %xs2 = fadd float %xs1, %x3

  %y0 = fmul float %m0, %p0y
  %y1 = fmul float %m1, %p1y
  %y2 = fmul float %m2, %p2y
  %y3 = fmul float %m3, %p3y
  %ys0 = fadd float %y0, %y1
  %ys1 = fadd float %ys0, %y2
  %ys2 = fadd float %ys1, %y3

  %z0 = fmul float %m0, %p0z
  %z1 = fmul float %m1, %p1z
  %z2 = fmul float %m2, %p2z
  %z3 = fmul float %m3, %p3z
  %zs0 = fadd float %z0, %z1
  %zs1 = fadd float %zs0, %z2
  %zs2 = fadd float %zs1, %z3

  %qbase = mul i64 %r, 3
  %qx = getelementptr float, ptr %out_q, i64 %qbase
  %q1 = add i64 %qbase, 1
  %qy = getelementptr float, ptr %out_q, i64 %q1
  %q2 = add i64 %qbase, 2
  %qz = getelementptr float, ptr %out_q, i64 %q2
  store float %xs2, ptr %qx, align 4
  store float %ys2, ptr %qy, align 4
  store float %zs2, ptr %qz, align 4

  %r1 = add i64 %r, 1
  %more = icmp ult i64 %r1, 4
  br i1 %more, label %loop, label %done
done:
  ret void
}

define internal void @copy_r3(ptr %dst, i64 %di, ptr %src, i64 %si) nounwind {
entry:
  %db = mul i64 %di, 3
  %sb = mul i64 %si, 3
  %s0 = getelementptr float, ptr %src, i64 %sb
  %sb1 = add i64 %sb, 1
  %s1 = getelementptr float, ptr %src, i64 %sb1
  %sb2 = add i64 %sb, 2
  %s2 = getelementptr float, ptr %src, i64 %sb2
  %vx = load float, ptr %s0, align 4
  %vy = load float, ptr %s1, align 4
  %vz = load float, ptr %s2, align 4
  %d0 = getelementptr float, ptr %dst, i64 %db
  %db1 = add i64 %db, 1
  %d1 = getelementptr float, ptr %dst, i64 %db1
  %db2 = add i64 %db, 2
  %d2 = getelementptr float, ptr %dst, i64 %db2
  store float %vx, ptr %d0, align 4
  store float %vy, ptr %d1, align 4
  store float %vz, ptr %d2, align 4
  ret void
}

define internal void @zero_r3(ptr %dst, i64 %di) nounwind {
entry:
  %db = mul i64 %di, 3
  %d0 = getelementptr float, ptr %dst, i64 %db
  %db1 = add i64 %db, 1
  %d1 = getelementptr float, ptr %dst, i64 %db1
  %db2 = add i64 %db, 2
  %d2 = getelementptr float, ptr %dst, i64 %db2
  store float 0.0, ptr %d0, align 4
  store float 0.0, ptr %d1, align 4
  store float 0.0, ptr %d2, align 4
  ret void
}

define internal void @catmull_rom_to_bezier(ptr %out_q, ptr %cps, i32 %cps_size, i32 %seg_idx) nounwind {
entry:
  %pbuf = alloca [12 x float], align 16
  %s64 = sext i32 %seg_idx to i64
  %is2 = icmp eq i32 %cps_size, 2
  br i1 %is2, label %case2, label %case_n
case2:
  %sp1 = add i64 %s64, 1
  call void @copy_r3(ptr %out_q, i64 0, ptr %cps, i64 %s64)
  call void @copy_r3(ptr %out_q, i64 3, ptr %cps, i64 %sp1)
  %b0 = mul i64 %s64, 3
  %b1 = mul i64 %sp1, 3
  br label %c2_loop
c2_loop:
  %c = phi i64 [ 0, %case2 ], [ %c1, %c2_loop ]
  %i0 = add i64 %b0, %c
  %i1 = add i64 %b1, %c
  %a0p = getelementptr float, ptr %cps, i64 %i0
  %a1p = getelementptr float, ptr %cps, i64 %i1
  %a0 = load float, ptr %a0p, align 4
  %a1 = load float, ptr %a1p, align 4
  %a0_2 = fmul float %a0, 2.0
  %t0 = fdiv float %a0_2, 3.0
  %t1 = fdiv float %a1, 3.0
  %q1v = fadd float %t0, %t1
  %u0 = fdiv float %a0, 3.0
  %a1_2 = fmul float %a1, 2.0
  %u1 = fdiv float %a1_2, 3.0
  %q2v = fadd float %u0, %u1
  %o1 = add i64 3, %c
  %o2 = add i64 6, %c
  %q1p = getelementptr float, ptr %out_q, i64 %o1
  %q2p = getelementptr float, ptr %out_q, i64 %o2
  store float %q1v, ptr %q1p, align 4
  store float %q2v, ptr %q2p, align 4
  %c1 = add i64 %c, 1
  %cm = icmp ult i64 %c1, 3
  br i1 %cm, label %c2_loop, label %done

case_n:
  %is_first = icmp eq i32 %seg_idx, 0
  br i1 %is_first, label %do_first, label %chk_last
do_first:
  call void @zero_r3(ptr %pbuf, i64 0)
  call void @copy_r3(ptr %pbuf, i64 1, ptr %cps, i64 0)
  call void @copy_r3(ptr %pbuf, i64 2, ptr %cps, i64 1)
  call void @copy_r3(ptr %pbuf, i64 3, ptr %cps, i64 2)
  call void @mul_mat4_real3(ptr %out_q, ptr @c_toC2B0, ptr %pbuf)
  br label %done
chk_last:
  %last_idx = sub i32 %cps_size, 2
  %is_last = icmp eq i32 %seg_idx, %last_idx
  br i1 %is_last, label %do_last, label %do_mid
do_last:
  %sm1 = sub i64 %s64, 1
  %sp1_l = add i64 %s64, 1
  call void @copy_r3(ptr %pbuf, i64 0, ptr %cps, i64 %sm1)
  call void @copy_r3(ptr %pbuf, i64 1, ptr %cps, i64 %s64)
  call void @copy_r3(ptr %pbuf, i64 2, ptr %cps, i64 %sp1_l)
  call void @zero_r3(ptr %pbuf, i64 3)
  call void @mul_mat4_real3(ptr %out_q, ptr @c_toC2B1, ptr %pbuf)
  br label %done
do_mid:
  %sm1_m = sub i64 %s64, 1
  %sp1_m = add i64 %s64, 1
  %sp2_m = add i64 %s64, 2
  call void @copy_r3(ptr %pbuf, i64 0, ptr %cps, i64 %sm1_m)
  call void @copy_r3(ptr %pbuf, i64 1, ptr %cps, i64 %s64)
  call void @copy_r3(ptr %pbuf, i64 2, ptr %cps, i64 %sp1_m)
  call void @copy_r3(ptr %pbuf, i64 3, ptr %cps, i64 %sp2_m)
  call void @mul_mat4_real3(ptr %out_q, ptr @c_toC2B, ptr %pbuf)
  br label %done
done:
  ret void
}

; ============================================================================
; Entrypoint
; ============================================================================

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %hair = alloca %struct.CyHair, align 8
  %lbuf = alloca %struct.LmlByteBuf, align 8
  %obuf = alloca %struct.LmlByteBuf, align 8
  %tmp_i64 = alloca i64, align 8
  %tmp_f64 = alloca double, align 8
  %endp = alloca ptr, align 8
  %qbuf = alloca [12 x float], align 16
  %bmin = alloca [3 x double], align 8
  %bmax = alloca [3 x double], align 8

  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  %too_few = icmp sle i32 %argc, 2
  br i1 %too_few, label %show_usage, label %chk_help
chk_help:
  %a1p = getelementptr ptr, ptr %argv, i64 1
  %a1 = load ptr, ptr %a1p, align 8
  %is_help = call i32 @lml_str_eq(ptr %a1, ptr @s_help)
  %is_h = call i32 @lml_str_eq(ptr %a1, ptr @s_h)
  %any_h = or i32 %is_help, %is_h
  %want_h = icmp ne i32 %any_h, 0
  br i1 %want_h, label %show_usage, label %parse_opt_args
show_usage:
  call void @pbrt_err(ptr @s_usage)
  ret i32 1

parse_opt_args:
  %a2p = getelementptr ptr, ptr %argv, i64 2
  %a2 = load ptr, ptr %a2p, align 8
  %a1_c0 = load i8, ptr %a1, align 1
  %a2_c0 = load i8, ptr %a2, align 1
  %a1_emp = icmp eq i8 %a1_c0, 0
  %a2_emp = icmp eq i8 %a2_c0, 0
  %any_emp = or i1 %a1_emp, %a2_emp
  br i1 %any_emp, label %show_usage, label %chk_a3

chk_a3:
  %has_a3 = icmp sgt i32 %argc, 3
  br i1 %has_a3, label %parse_max, label %chk_a4
parse_max:
  %a3p = getelementptr ptr, ptr %argv, i64 3
  %a3 = load ptr, ptr %a3p, align 8
  store i64 0, ptr %tmp_i64, align 8
  store ptr null, ptr %endp, align 8
  %ok3 = call i32 @lml_parse_i64(ptr %a3, ptr %endp, ptr %tmp_i64)
  %ok3b = icmp ne i32 %ok3, 0
  br i1 %ok3b, label %chk_a3_end, label %bad_cli_arg
chk_a3_end:
  %ep3 = load ptr, ptr %endp, align 8
  %ep3_ok = icmp ne ptr %ep3, null
  br i1 %ep3_ok, label %chk_a3_rng, label %bad_cli_arg
chk_a3_rng:
  %ec3 = load i8, ptr %ep3, align 1
  %e3_nul = icmp eq i8 %ec3, 0
  %v3_64 = load i64, ptr %tmp_i64, align 8
  %v3_lo = icmp sge i64 %v3_64, -2147483648
  %v3_hi = icmp sle i64 %v3_64, 2147483647
  %v3_rng = and i1 %v3_lo, %v3_hi
  %v3_ok = and i1 %e3_nul, %v3_rng
  br i1 %v3_ok, label %a3_ok, label %bad_cli_arg
a3_ok:
  %ms_parsed = trunc i64 %v3_64 to i32
  br label %chk_a4
chk_a4:
  %max_strands = phi i32 [ -1, %chk_a3 ], [ %ms_parsed, %a3_ok ]
  %has_a4 = icmp sgt i32 %argc, 4
  br i1 %has_a4, label %parse_thk, label %open_out
parse_thk:
  %a4p = getelementptr ptr, ptr %argv, i64 4
  %a4 = load ptr, ptr %a4p, align 8
  store double 0.0, ptr %tmp_f64, align 8
  store ptr null, ptr %endp, align 8
  %ok4 = call i32 @lml_parse_f64(ptr %a4, ptr %endp, ptr %tmp_f64)
  %ok4b = icmp ne i32 %ok4, 0
  br i1 %ok4b, label %chk_a4_end, label %bad_cli_arg
chk_a4_end:
  %ep4 = load ptr, ptr %endp, align 8
  %ep4_ok = icmp ne ptr %ep4, null
  br i1 %ep4_ok, label %chk_a4_fin, label %bad_cli_arg
chk_a4_fin:
  %ec4 = load i8, ptr %ep4, align 1
  %e4_nul = icmp eq i8 %ec4, 0
  %v4_d = load double, ptr %tmp_f64, align 8
  %v4_abs = call double @llvm.fabs.f64(double %v4_d)
  %v4_fin = fcmp olt double %v4_abs, 0x7FF0000000000000
  %v4_ok = and i1 %e4_nul, %v4_fin
  br i1 %v4_ok, label %a4_ok, label %bad_cli_arg
a4_ok:
  %thk_parsed = fptrunc double %v4_d to float
  br label %open_out
bad_cli_arg:
  call void @pbrt_err(ptr @s_bad_arg)
  ret i32 1

open_out:
  %user_thk = phi float [ 1.0, %chk_a4 ], [ %thk_parsed, %a4_ok ]
  %is_stdout = call i32 @lml_str_eq(ptr %a2, ptr @s_dash)
  %use_stdout = icmp ne i32 %is_stdout, 0
  br i1 %use_stdout, label %do_load, label %open_file
open_file:
  %ffd = call i64 @lml_fs_open(ptr %a2, i32 1, i32 420)
  %bad_out = icmp slt i64 %ffd, 0
  br i1 %bad_out, label %fail_open_out, label %do_load
fail_open_out:
  call void @pbrt_err(ptr %a2)
  call void @pbrt_err(ptr @s_open_err)
  ret i32 1

do_load:
  %out_fd = phi i64 [ 1, %open_out ], [ %ffd, %open_file ]
  ; Zero-init hair struct
  store %struct.CyHair zeroinitializer, ptr %hair, align 8
  %hf_ds0 = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 9
  %hf_dt0 = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 10
  store i32 -1, ptr %hf_ds0, align 4
  store float 0x3F847AE140000000, ptr %hf_dt0, align 4 ; 0.01f

  %loaded = call i32 @cyhair_load(ptr %hair, ptr %a1)
  %load_ok = icmp ne i32 %loaded, 0
  br i1 %load_ok, label %check_nonempty, label %fail_load
fail_load:
  call void @pbrt_err(ptr @s_load_fail0)
  call void @pbrt_err(ptr %a1)
  call void @pbrt_err(ptr @s_load_fail1)
  call void @cyhair_free(ptr %hair)
  br i1 %use_stdout, label %ret1_fl, label %cl_fl
cl_fl:
  %_lml_cl_3 = call i32 @lml_fs_close(i64 %out_fd)
  br label %ret1_fl
ret1_fl:
  ret i32 1

check_nonempty:
  %hf_pts = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 1
  %hf_off = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 5
  %hf_ns = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 7
  %hf_tp = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 8
  %hf_ds = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 9
  %hf_dt = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 10
  %hf_seg = getelementptr %struct.CyHair, ptr %hair, i64 0, i32 0
  %pts_arr = load ptr, ptr %hf_pts, align 8
  %off_arr = load ptr, ptr %hf_off, align 8
  %seg_arr = load ptr, ptr %hf_seg, align 8
  %orig_ns = load i32, ptr %hf_ns, align 4
  %total_pts = load i32, ptr %hf_tp, align 4
  %def_seg = load i32, ptr %hf_ds, align 4
  %def_thk = load float, ptr %hf_dt, align 4
  %no_pts = icmp eq ptr %pts_arr, null
  %no_off = icmp eq ptr %off_arr, null
  %conv_bad = or i1 %no_pts, %no_off
  br i1 %conv_bad, label %fail_conv, label %prep_conv
fail_conv:
  call void @pbrt_err(ptr @s_conv_fail)
  call void @cyhair_free(ptr %hair)
  br i1 %use_stdout, label %ret1_fc, label %cl_fc
cl_fc:
  %_lml_cl_4 = call i32 @lml_fs_close(i64 %out_fd)
  br label %ret1_fc
ret1_fc:
  ret i32 1

prep_conv:
  %pos_ms = icmp sgt i32 %max_strands, 0
  %lt_ns = icmp slt i32 %max_strands, %orig_ns
  %clamp_ms = and i1 %pos_ms, %lt_ns
  %n_strands = select i1 %clamp_ms, i32 %max_strands, i32 %orig_ns

  call void @lml_buf_init(ptr %lbuf)
  %l0 = call i32 @lml_buf_push_cstr(ptr %lbuf, ptr @s_hair_c0)
  %ns_64 = sext i32 %n_strands to i64
  call void @lml_fmt_i64(ptr %lbuf, i64 %ns_64)
  %l1 = call i32 @lml_buf_push_cstr(ptr %lbuf, ptr @s_hair_c1)
  %ms_64 = sext i32 %max_strands to i64
  call void @lml_fmt_i64(ptr %lbuf, i64 %ms_64)
  %l2 = call i32 @lml_buf_push_cstr(ptr %lbuf, ptr @s_hair_c2)
  call void @out_buf_flush(ptr %lbuf)

  ; First pass: count total output curves so we can allocate exact arrays
  %has_seg_arr = icmp ne ptr %seg_arr, null
  br label %cnt_loop
cnt_loop:
  %ci = phi i32 [ 0, %prep_conv ], [ %ci1, %cnt_next ]
  %ncurves = phi i64 [ 0, %prep_conv ], [ %ncurves1, %cnt_next ]
  %max_seg = phi i32 [ 0, %prep_conv ], [ %max_seg1, %cnt_next ]
  %cmore = icmp slt i32 %ci, %n_strands
  br i1 %cmore, label %cnt_body, label %alloc_curves
cnt_body:
  %ci64 = sext i32 %ci to i64
  br i1 %has_seg_arr, label %cnt_ld_s, label %cnt_use_ds
cnt_ld_s:
  %csp = getelementptr i16, ptr %seg_arr, i64 %ci64
  %csv16 = load i16, ptr %csp, align 2
  %csv32 = zext i16 %csv16 to i32
  br label %cnt_got_s
cnt_use_ds:
  br label %cnt_got_s
cnt_got_s:
  %c_nseg = phi i32 [ %csv32, %cnt_ld_s ], [ %def_seg, %cnt_use_ds ]
  %gt_ms = icmp sgt i32 %c_nseg, %max_seg
  %max_seg1 = select i1 %gt_ms, i32 %c_nseg, i32 %max_seg
  %has_c = icmp sge i32 %c_nseg, 1
  %add_c64 = sext i32 %c_nseg to i64
  %nc_add = add i64 %ncurves, %add_c64
  %ncurves1 = select i1 %has_c, i64 %nc_add, i64 %ncurves
  br label %cnt_next
cnt_next:
  %ci1 = add i32 %ci, 1
  br label %cnt_loop

alloc_curves:
  ; Allocate curve_pts (ncurves * 12 floats = 48 B) and curve_rad (ncurves * 4 floats = 16 B) + scratch seg_pts
  %m_cpts = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %ncurves, i64 48)
  %cpts_bytes = extractvalue { i64, i1 } %m_cpts, 0
  %ov_cpts = extractvalue { i64, i1 } %m_cpts, 1
  %m_crad = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %ncurves, i64 16)
  %crad_bytes = extractvalue { i64, i1 } %m_crad, 0
  %ov_crad = extractvalue { i64, i1 } %m_crad, 1
  %neg_cpts = icmp slt i64 %cpts_bytes, 0
  %neg_crad = icmp slt i64 %crad_bytes, 0
  %ov_c0 = or i1 %ov_cpts, %ov_crad
  %ov_c1 = or i1 %neg_cpts, %neg_crad
  %ov_curves = or i1 %ov_c0, %ov_c1
  br i1 %ov_curves, label %fail_ovf_c, label %do_alloc_curves
fail_ovf_c:
  call void @lml_buf_free(ptr %lbuf)
  br label %fail_conv
do_alloc_curves:
  %cpts_sz = icmp eq i64 %cpts_bytes, 0
  %cpts_alloc = select i1 %cpts_sz, i64 4, i64 %cpts_bytes
  %crad_alloc = select i1 %cpts_sz, i64 4, i64 %crad_bytes
  %seg_sz0 = sext i32 %max_seg to i64
  %seg_sz_pts = add i64 %seg_sz0, 1
  %seg_sz1 = mul i64 %seg_sz_pts, 12
  %seg_z = icmp sle i64 %seg_sz1, 0
  %seg_alloc = select i1 %seg_z, i64 12, i64 %seg_sz1
  %curve_pts = call ptr @lml_alloc_zero(i64 %cpts_alloc)
  %curve_rad = call ptr @lml_alloc_zero(i64 %crad_alloc)
  %seg_pts = call ptr @lml_alloc_zero(i64 %seg_alloc)
  %n_cp = icmp eq ptr %curve_pts, null
  %n_cr = icmp eq ptr %curve_rad, null
  %n_sp = icmp eq ptr %seg_pts, null
  %n_01 = or i1 %n_cp, %n_cr
  %n_any = or i1 %n_01, %n_sp
  br i1 %n_any, label %fail_alloc_c, label %init_bounds
fail_alloc_c:
  call void @lml_buf_free(ptr %lbuf)
  call void @lml_free(ptr %curve_pts)
  call void @lml_free(ptr %curve_rad)
  call void @lml_free(ptr %seg_pts)
  br label %fail_conv
init_bounds:
  %use_user_thk = fcmp ogt float %user_thk, 0.0
  %rad_val = select i1 %use_user_thk, float %user_thk, float %def_thk
  %orig_ns64 = zext i32 %orig_ns to i64
  %tp_u64 = zext i32 %total_pts to i64

  ; Initialize bounds
  %bmin0 = getelementptr [3 x double], ptr %bmin, i64 0, i64 0
  %bmin1 = getelementptr [3 x double], ptr %bmin, i64 0, i64 1
  %bmin2 = getelementptr [3 x double], ptr %bmin, i64 0, i64 2
  %bmax0 = getelementptr [3 x double], ptr %bmax, i64 0, i64 0
  %bmax1 = getelementptr [3 x double], ptr %bmax, i64 0, i64 1
  %bmax2 = getelementptr [3 x double], ptr %bmax, i64 0, i64 2
  store double 0x46293E5939A08CEA, ptr %bmin0, align 8 ; 1e30
  store double 0x46293E5939A08CEA, ptr %bmin1, align 8
  store double 0x46293E5939A08CEA, ptr %bmin2, align 8
  store double 0xC6293E5939A08CEA, ptr %bmax0, align 8 ; -1e30
  store double 0xC6293E5939A08CEA, ptr %bmax1, align 8
  store double 0xC6293E5939A08CEA, ptr %bmax2, align 8
  %rad_d = fpext float %rad_val to double
  br label %strand_loop

strand_loop:
  %si = phi i32 [ 0, %init_bounds ], [ %si1, %strand_next ]
  %c_idx = phi i64 [ 0, %init_bounds ], [ %c_idx_end, %strand_next ]
  %smore = icmp slt i32 %si, %n_strands
  br i1 %smore, label %strand_prog, label %emit_pbrt

strand_prog:
  %rem1000 = srem i32 %si, 1000
  %print_p = icmp eq i32 %rem1000, 0
  br i1 %print_p, label %do_prog, label %strand_body
do_prog:
  %si64_p = sext i32 %si to i64
  call void @lml_fmt_i64(ptr %lbuf, i64 %si64_p)
  %psl = call i32 @lml_buf_push_cstr(ptr %lbuf, ptr @s_slash)
  call void @lml_fmt_u64(ptr %lbuf, i64 %orig_ns64)
  %pnl = call i32 @lml_buf_push_cstr(ptr %lbuf, ptr @s_nl)
  call void @out_buf_flush(ptr %lbuf)
  br label %strand_body

strand_body:
  %si64 = sext i32 %si to i64
  br i1 %has_seg_arr, label %st_ld_s, label %st_use_ds
st_ld_s:
  %ssp = getelementptr i16, ptr %seg_arr, i64 %si64
  %ssv16 = load i16, ptr %ssp, align 2
  %ssv32 = zext i16 %ssv16 to i32
  br label %st_got_s
st_use_ds:
  br label %st_got_s
st_got_s:
  %nseg = phi i32 [ %ssv32, %st_ld_s ], [ %def_seg, %st_use_ds ]
  %skip_s = icmp slt i32 %nseg, 1
  br i1 %skip_s, label %strand_next, label %gather_pts

gather_pts:
  %off_p = getelementptr i64, ptr %off_arr, i64 %si64
  %soff = load i64, ptr %off_p, align 8
  %npts = add i32 %nseg, 1
  %npts64 = sext i32 %npts to i64
  %end_pt = add i64 %soff, %npts64
  %ep_ov = icmp ult i64 %end_pt, %soff
  %oob0 = icmp ugt i64 %end_pt, %tp_u64
  %oob = or i1 %ep_ov, %oob0
  br i1 %oob, label %strand_next, label %g_loop
g_loop:
  %gk = phi i64 [ 0, %gather_pts ], [ %gk1, %g_loop ]
  %pidx = add i64 %soff, %gk
  %pbase = mul i64 %pidx, 3
  %px_p = getelementptr float, ptr %pts_arr, i64 %pbase
  %pbase1 = add i64 %pbase, 1
  %py_p = getelementptr float, ptr %pts_arr, i64 %pbase1
  %pbase2 = add i64 %pbase, 2
  %pz_p = getelementptr float, ptr %pts_arr, i64 %pbase2
  ; Right-handed Z-up -> Y-up rotation (-90 deg about +X): (x, z, -y)
  %vx = load float, ptr %px_p, align 4
  %vy = load float, ptr %py_p, align 4
  %vz = load float, ptr %pz_p, align 4
  %neg_vy = fneg float %vy
  %dbase = mul i64 %gk, 3
  %dx_p = getelementptr float, ptr %seg_pts, i64 %dbase
  %dbase1 = add i64 %dbase, 1
  %dy_p = getelementptr float, ptr %seg_pts, i64 %dbase1
  %dbase2 = add i64 %dbase, 2
  %dz_p = getelementptr float, ptr %seg_pts, i64 %dbase2
  store float %vx, ptr %dx_p, align 4
  store float %vz, ptr %dy_p, align 4
  store float %neg_vy, ptr %dz_p, align 4
  %gk1 = add i64 %gk, 1
  %gmore = icmp ult i64 %gk1, %npts64
  br i1 %gmore, label %g_loop, label %seg_emit_prep

seg_emit_prep:
  br label %seg_emit_loop
seg_emit_loop:
  %es = phi i32 [ 0, %seg_emit_prep ], [ %es1, %seg_emit_next ]
  %ci_cur = phi i64 [ %c_idx, %seg_emit_prep ], [ %ci_next, %seg_emit_next ]
  %emore = icmp slt i32 %es, %nseg
  br i1 %emore, label %seg_emit_body, label %strand_next
seg_emit_body:
  call void @catmull_rom_to_bezier(ptr %qbuf, ptr %seg_pts, i32 %npts, i32 %es)
  %cp_base = mul i64 %ci_cur, 12
  br label %copy_q_loop
copy_q_loop:
  %qj = phi i64 [ 0, %seg_emit_body ], [ %qj1, %copy_q_loop ]
  %qp = getelementptr [12 x float], ptr %qbuf, i64 0, i64 %qj
  %qv = load float, ptr %qp, align 4
  %dst_i = add i64 %cp_base, %qj
  %dp = getelementptr float, ptr %curve_pts, i64 %dst_i
  store float %qv, ptr %dp, align 4
  ; Update scene bounds
  %axis = urem i64 %qj, 3
  %qd = fpext float %qv to double
  %lo = fsub double %qd, %rad_d
  %hi = fadd double %qd, %rad_d
  %bmnp = getelementptr [3 x double], ptr %bmin, i64 0, i64 %axis
  %bmxp = getelementptr [3 x double], ptr %bmax, i64 0, i64 %axis
  %cur_mn = load double, ptr %bmnp, align 8
  %cur_mx = load double, ptr %bmxp, align 8
  %lt_mn = fcmp olt double %lo, %cur_mn
  %gt_mx = fcmp ogt double %hi, %cur_mx
  %new_mn = select i1 %lt_mn, double %lo, double %cur_mn
  %new_mx = select i1 %gt_mx, double %hi, double %cur_mx
  store double %new_mn, ptr %bmnp, align 8
  store double %new_mx, ptr %bmxp, align 8
  %qj1 = add i64 %qj, 1
  %qmore = icmp ult i64 %qj1, 12
  br i1 %qmore, label %copy_q_loop, label %store_rads
store_rads:
  %cr_base = shl i64 %ci_cur, 2
  %rp0 = getelementptr float, ptr %curve_rad, i64 %cr_base
  %cr1 = add i64 %cr_base, 1
  %rp1 = getelementptr float, ptr %curve_rad, i64 %cr1
  %cr2 = add i64 %cr_base, 2
  %rp2 = getelementptr float, ptr %curve_rad, i64 %cr2
  %cr3 = add i64 %cr_base, 3
  %rp3 = getelementptr float, ptr %curve_rad, i64 %cr3
  store float %rad_val, ptr %rp0, align 4
  store float %rad_val, ptr %rp1, align 4
  store float %rad_val, ptr %rp2, align 4
  store float %rad_val, ptr %rp3, align 4
  %ci_next = add i64 %ci_cur, 1
  br label %seg_emit_next
seg_emit_next:
  %es1 = add i32 %es, 1
  br label %seg_emit_loop

strand_next:
  %c_idx_end = phi i64 [ %c_idx, %st_got_s ], [ %c_idx, %gather_pts ], [ %ci_cur, %seg_emit_loop ]
  %si1 = add i32 %si, 1
  br label %strand_loop

emit_pbrt:
  call void @lml_buf_init(ptr %obuf)
  %h0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_hdr0)
  %h1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr %a1)
  %h2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_hdr1)
  %h3 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_hdr2)
  call void @lml_fmt_i64(ptr %obuf, i64 %c_idx)
  %h4 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_hdr3)
  %uthk_d = fpext float %user_thk to double
  call void @fmt_f64_fixed6(ptr %obuf, double %uthk_d)
  %h5 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_hdr4)
  %mn0 = load double, ptr %bmin0, align 8
  %mn1 = load double, ptr %bmin1, align 8
  %mn2 = load double, ptr %bmin2, align 8
  %mx0 = load double, ptr %bmax0, align 8
  %mx1 = load double, ptr %bmax1, align 8
  %mx2 = load double, ptr %bmax2, align 8
  call void @fmt_f64_fixed6(ptr %obuf, double %mn0)
  %hc0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f64_fixed6(ptr %obuf, double %mn1)
  %hc1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f64_fixed6(ptr %obuf, double %mn2)
  %hc2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_mid_b)
  call void @fmt_f64_fixed6(ptr %obuf, double %mx0)
  %hc3 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f64_fixed6(ptr %obuf, double %mx1)
  %hc4 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_comma_sp)
  call void @fmt_f64_fixed6(ptr %obuf, double %mx2)
  %hc5 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_end_b)
  br label %out_loop

out_loop:
  %oi = phi i64 [ 0, %emit_pbrt ], [ %oi1, %out_next ]
  %omore = icmp ult i64 %oi, %c_idx
  br i1 %omore, label %out_body, label %finish
out_body:
  %op0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_curve_pfx)
  %ob = mul i64 %oi, 12
  br label %out_pts_loop
out_pts_loop:
  %oj = phi i64 [ 0, %out_body ], [ %oj1, %out_pts_loop ]
  %pi = add i64 %ob, %oj
  %pp = getelementptr float, ptr %curve_pts, i64 %pi
  %pv = load float, ptr %pp, align 4
  %pd = fpext float %pv to double
  call void @fmt_f64_fixed6(ptr %obuf, double %pd)
  %sp = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  %oj1 = add i64 %oj, 1
  %pmore = icmp ult i64 %oj1, 12
  br i1 %pmore, label %out_pts_loop, label %out_widths
out_widths:
  %ow0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_curve_w0)
  %rb = shl i64 %oi, 2
  %w0p = getelementptr float, ptr %curve_rad, i64 %rb
  %rb3 = add i64 %rb, 3
  %w1p = getelementptr float, ptr %curve_rad, i64 %rb3
  %w0 = load float, ptr %w0p, align 4
  %w1 = load float, ptr %w1p, align 4
  %w0d = fpext float %w0 to double
  %w1d = fpext float %w1 to double
  call void @fmt_f64_fixed6(ptr %obuf, double %w0d)
  %ow1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_curve_w1)
  call void @fmt_f64_fixed6(ptr %obuf, double %w1d)
  %ow2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_curve_end)
  ; Flush periodically when buffer exceeds 64 KiB
  %olp = getelementptr %struct.LmlByteBuf, ptr %obuf, i64 0, i32 1
  %olen = load i32, ptr %olp, align 4
  %big_buf = icmp sge i32 %olen, 65536
  br i1 %big_buf, label %do_flush, label %out_next
do_flush:
  %flr = call i32 @flush_buf(i64 %out_fd, ptr %obuf)
  %fl_bad = icmp eq i32 %flr, 0
  br i1 %fl_bad, label %fail_write, label %out_next
out_next:
  %oi1 = add i64 %oi, 1
  br label %out_loop

finish:
  %fl_end = call i32 @flush_buf(i64 %out_fd, ptr %obuf)
  %fl_end_bad = icmp eq i32 %fl_end, 0
  br i1 %fl_end_bad, label %fail_write, label %finish_ok
fail_write:
  call void @lml_buf_free(ptr %obuf)
  call void @pbrt_err(ptr @s_write_err)
  br i1 %use_stdout, label %fw_clean, label %fw_close
fw_close:
  %_lml_cl_5 = call i32 @lml_fs_close(i64 %out_fd)
  br label %fw_clean
fw_clean:
  call void @lml_buf_free(ptr %lbuf)
  call void @lml_free(ptr %curve_pts)
  call void @lml_free(ptr %curve_rad)
  call void @lml_free(ptr %seg_pts)
  call void @cyhair_free(ptr %hair)
  ret i32 1
finish_ok:
  call void @lml_buf_free(ptr %obuf)
  br i1 %use_stdout, label %print_done, label %close_out
close_out:
  %cl_r = call i32 @lml_fs_close(i64 %out_fd)
  %cl_bad = icmp slt i32 %cl_r, 0
  br i1 %cl_bad, label %fail_close_out, label %print_done
fail_close_out:
  call void @pbrt_err(ptr @s_write_err)
  br label %fw_clean
print_done:
  %d0 = call i32 @lml_buf_push_cstr(ptr %lbuf, ptr @s_done0)
  call void @lml_fmt_i64(ptr %lbuf, i64 %c_idx)
  %d1 = call i32 @lml_buf_push_cstr(ptr %lbuf, ptr @s_done1)
  call void @err_buf_flush(ptr %lbuf)
  call void @lml_buf_free(ptr %lbuf)
  call void @lml_free(ptr %curve_pts)
  call void @lml_free(ptr %curve_rad)
  call void @lml_free(ptr %seg_pts)
  call void @cyhair_free(ptr %hair)
  ret i32 0
}
