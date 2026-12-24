; apps/pspec/pspec.ll -- Zero-CRT pure LLVM IR port of pbrt-v4 pspec.
; Computes 2D Fourier power spectra (EXR + radial average TXT) of all 16 pbrt-v4
; sampler point sets, parallelized across CPU cores via @pbrt_parallel_for.

%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.LmlImage = type { i32, i32, i32, i32, i32, i32, ptr, i64 }
%struct.DftCtx = type { ptr, ptr, i32, i32 } ; pspec_buf*, pts*, res, n_pts
%struct.NormCtx = type { ptr, float, i32 }   ; pspec_buf*, inv_denom, res

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i32 @lml_fs_close(i64)
declare i32 @lml_fs_write_file_direct_status(ptr, ptr, i64)
declare void @pbrt_err(ptr)
declare void @pbrt_error_exit(ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_f64(ptr, double, i32)
declare i64 @lml_mix_bits(i64)
declare void @lml_sincosf(float, ptr, ptr)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare void @lml_exit(i32)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare void @lml_buf_clear(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_str_len(ptr)
declare i32 @lml_str_starts_with(ptr, ptr)
declare double @llvm.sqrt.f64(double)
declare double @llvm.floor.f64(double)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare { i64, i1 } @llvm.umul.with.overflow.i64(i64, i64)

declare i32 @lml_img_init(ptr, i32, i32, i32, i32, i32)
declare void @lml_img_free(ptr)
declare i32 @lml_exr_encode(ptr, ptr, ptr)
declare i32 @pspec_generate_samples(i32, i32, i32, i32, ptr, ptr)

; Sampler names (IDs 0..15)
@s_sm_0 = private unnamed_addr constant [5 x i8] c"grid\00", align 1
@s_sm_1 = private unnamed_addr constant [4 x i8] c"lhs\00", align 1
@s_sm_2 = private unnamed_addr constant [7 x i8] c"halton\00", align 1
@s_sm_3 = private unnamed_addr constant [21 x i8] c"halton.permutedigits\00", align 1
@s_sm_4 = private unnamed_addr constant [12 x i8] c"halton.owen\00", align 1
@s_sm_5 = private unnamed_addr constant [12 x i8] c"independent\00", align 1
@s_sm_6 = private unnamed_addr constant [11 x i8] c"stratified\00", align 1
@s_sm_7 = private unnamed_addr constant [8 x i8] c"pmj02bn\00", align 1
@s_sm_8 = private unnamed_addr constant [6 x i8] c"sobol\00", align 1
@s_sm_9 = private unnamed_addr constant [20 x i8] c"sobol.permutedigits\00", align 1
@s_sm_10 = private unnamed_addr constant [15 x i8] c"sobol.fastowen\00", align 1
@s_sm_11 = private unnamed_addr constant [11 x i8] c"sobol.owen\00", align 1
@s_sm_12 = private unnamed_addr constant [8 x i8] c"sobol.z\00", align 1
@s_sm_13 = private unnamed_addr constant [13 x i8] c"stdin.binary\00", align 1
@s_sm_14 = private unnamed_addr constant [10 x i8] c"stdin.dat\00", align 1
@s_sm_15 = private unnamed_addr constant [8 x i8] c"cwd.pts\00", align 1

; Option names
@s_opt_npts = private unnamed_addr constant [8 x i8] c"npoints\00", align 1
@s_opt_nsets = private unnamed_addr constant [6 x i8] c"nsets\00", align 1
@s_opt_res = private unnamed_addr constant [11 x i8] c"resolution\00", align 1
@s_opt_outbase = private unnamed_addr constant [8 x i8] c"outbase\00", align 1

; Messages
@s_nl = private unnamed_addr constant [2 x i8] c"\0A\00", align 1
@s_nl2 = private unnamed_addr constant [3 x i8] c"\0A\0A\00", align 1
@s_pfx_err = private unnamed_addr constant [8 x i8] c"pspec: \00", align 1
@s_usage = private unnamed_addr constant [2049 x i8] c"usage: pspec <sampler> [<options...>]\0A\0AWhere <sampler> is one of:\0A    cwd.pts:         Each file named \22pts-*\22 in the current directory is read to\0A                     find the sample values for a single point set. Files are\0A                     plain text and should just be whitespace-separated sample\0A                     values between 0 and 1.\0A    grid:            A regular grid of sample points, with floor(sqrt(npoints))\0A                     samples.\0A    halton:          The first two dimensions of the Halton sequence.\0A    halton.owen:     The first two dimensions of the Halton sequence, randomized\0A                     with Owen scrambling.\0A    halton.permutedigits:\0A                     The first two dimensions of the Halton sequence, randomized\0A                     using random digit permutations.\0A    independent:     Independent uniform random samples.\0A    lhs:             Latin hypercube sampling.\0A    pmj02bn:         Progressive multi-jittered (0,2) blue noise points.\0A    sobol:           The first two dimensions of the Sobol' sequence.\0A    sobol.fastowen:  The first two dimensions of the Sobol' sequence, randomized\0A                     using a fast hashing approach.\0A    sobol.owen:      The first two dimensions of the Sobol' sequence, randomized\0A                     using Owen scrambling.\0A    sobol.permutedigits:\0A                     The first two dimensions of the Sobol' sequence, randomized\0A                     with bitwise permutations.\0A    sobol.z:         Randomized Morton z-curve Sobol' (ZSobolSampler).\0A    stdin.binary:    Sample values read from stdin as binary 32-bit floats.\0A    stdin.dat:       Sample values read from stdin as plain text numbers.\0A    stratified:      A grid of stratified sample points.\0A\0AOptions:\0A  --npoints <n>        Number of sample points per set. (Default: 1024).\0A  --nsets <n>          Number of independent sets. (Default: 4).\0A  --outbase <name>     Base filename for saving output (.exr and .txt).\0A  --resolution <res>   Resolution of power spectrum image. (Default: 1500).\0A\0A\00", align 1

@s_err_nosampler = private unnamed_addr constant [31 x i8] c"Must specify name of sampler.\0A\00", align 1
@s_err_unk_sm = private unnamed_addr constant [18 x i8] c": sampler unknown\00", align 1
@s_err_unk_arg = private unnamed_addr constant [18 x i8] c"unknown argument \00", align 1
@s_err_missval = private unnamed_addr constant [25 x i8] c"missing value for option\00", align 1
@s_err_emptyval = private unnamed_addr constant [25 x i8] c"invalid value for option\00", align 1
@s_err_badint = private unnamed_addr constant [26 x i8] c"invalid integer parameter\00", align 1
@s_err_badres = private unnamed_addr constant [28 x i8] c"resolution must be positive\00", align 1
@s_err_badnpts = private unnamed_addr constant [25 x i8] c"npoints must be positive\00", align 1
@s_err_badnsets = private unnamed_addr constant [27 x i8] c"nsets must be non-negative\00", align 1
@s_err_badnsets_pos = private unnamed_addr constant [23 x i8] c"nsets must be positive\00", align 1
@s_err_oom = private unnamed_addr constant [14 x i8] c"out of memory\00", align 1
@s_err_oom_nl = private unnamed_addr constant [22 x i8] c"pspec: out of memory\0A\00", align 1
@s_dot_zeros6 = private unnamed_addr constant [8 x i8] c".000000\00", align 1
@s_nan = private unnamed_addr constant [4 x i8] c"NaN\00", align 1
@s_inf = private unnamed_addr constant [4 x i8] c"Inf\00", align 1
@s_err_exr = private unnamed_addr constant [27 x i8] c"could not write EXR output\00", align 1
@s_err_exr_nl = private unnamed_addr constant [35 x i8] c"pspec: could not write EXR output\0A\00", align 1
@s_err_txt = private unnamed_addr constant [28 x i8] c"could not open .txt output\0A\00", align 1
@s_err_txt_wr = private unnamed_addr constant [29 x i8] c"could not write .txt output\0A\00", align 1
@s_pts_mid = private unnamed_addr constant [5 x i8] c"pts-\00", align 1
@s_sets_end = private unnamed_addr constant [5 x i8] c"sets\00", align 1
@s_ext_exr = private unnamed_addr constant [5 x i8] c".exr\00", align 1
@s_ext_txt = private unnamed_addr constant [5 x i8] c".txt\00", align 1

; ============================================================================
; Helpers
; ============================================================================

; Write 1-channel Float32 OpenEXR power spectrum via lml-ext/img + lml-ext/exr + lml/fs
define internal i32 @write_pspec_exr(ptr %path, ptr %pixels, i32 %res) nounwind {
entry:
  %img = alloca %struct.LmlImage, align 8
  %exr_buf = alloca ptr, align 8
  %exr_len = alloca i64, align 8
  %ok_i = call i32 @lml_img_init(ptr %img, i32 %res, i32 %res, i32 1, i32 2, i32 0)
  %gi = icmp ne i32 %ok_i, 0
  br i1 %gi, label %copy_pix, label %ret0
copy_pix:
  %pp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 6
  %bp = getelementptr %struct.LmlImage, ptr %img, i64 0, i32 7
  %dpix = load ptr, ptr %pp, align 8
  %blen = load i64, ptr %bp, align 8
  call void @llvm.memcpy.p0.p0.i64(ptr %dpix, ptr %pixels, i64 %blen, i1 false)
  store ptr null, ptr %exr_buf, align 8
  store i64 0, ptr %exr_len, align 8
  %ok_e = call i32 @lml_exr_encode(ptr %img, ptr %exr_buf, ptr %exr_len)
  call void @lml_img_free(ptr %img)
  %ge = icmp ne i32 %ok_e, 0
  br i1 %ge, label %do_write, label %ret0
do_write:
  %ebuf = load ptr, ptr %exr_buf, align 8
  %elen = load i64, ptr %exr_len, align 8
  %wrc = call i32 @lml_fs_write_file_direct_status(ptr %path, ptr %ebuf, i64 %elen)
  call void @lml_free(ptr %ebuf)
  %wok = icmp eq i32 %wrc, 0
  %res_i = zext i1 %wok to i32
  ret i32 %res_i
ret0:
  ret i32 0
}

define internal i32 @pspec_write_all_fd(i64 %fd, ptr %buf, i64 %len) nounwind {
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

define internal void @print_usage(ptr %msg0, ptr %msg1) nounwind {
entry:
  call void @pbrt_err(ptr @s_nl)
  %has0 = icmp ne ptr %msg0, null
  br i1 %has0, label %p0, label %body
p0:
  call void @pbrt_err(ptr @s_pfx_err)
  call void @pbrt_err(ptr %msg0)
  %has1 = icmp ne ptr %msg1, null
  br i1 %has1, label %p1, label %p_end
p1:
  call void @pbrt_err(ptr %msg1)
  br label %p_end
p_end:
  call void @pbrt_err(ptr @s_nl2)
  br label %body
body:
  call void @pbrt_err(ptr @s_usage)
  ret void
}

; Safe fixed-6 double formatter (handles NaN, Inf, and |v| >= 1e12 without UB)
define internal void @fmt_u64(ptr %buf, i64 %v) nounwind {
entry:
  %tmp = alloca [24 x i8], align 1
  %is0 = icmp eq i64 %v, 0
  br i1 %is0, label %emit0, label %dloop
emit0:
  %z = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  ret void
dloop:
  %cur = phi i64 [ %v, %entry ], [ %q, %dloop ]
  %n = phi i64 [ 0, %entry ], [ %n1, %dloop ]
  %q = udiv i64 %cur, 10
  %r = urem i64 %cur, 10
  %ch32 = add i64 %r, 48
  %ch = trunc i64 %ch32 to i8
  %tp = getelementptr [24 x i8], ptr %tmp, i64 0, i64 %n
  store i8 %ch, ptr %tp, align 1
  %n1 = add i64 %n, 1
  %more = icmp ne i64 %q, 0
  br i1 %more, label %dloop, label %rev
rev:
  %i = phi i64 [ %n1, %dloop ], [ %im1, %rev ]
  %im1 = sub i64 %i, 1
  %rp = getelementptr [24 x i8], ptr %tmp, i64 0, i64 %im1
  %rc = load i8, ptr %rp, align 1
  %p = call i32 @lml_buf_push_u8(ptr %buf, i8 %rc)
  %rmore = icmp ne i64 %im1, 0
  br i1 %rmore, label %rev, label %done
done:
  ret void
}

define internal void @fmt_f64_fixed6(ptr %buf, double %v) nounwind {
entry:
  %is_nan = fcmp uno double %v, %v
  br i1 %is_nan, label %emit_nan, label %chk_sign
emit_nan:
  %en = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nan)
  ret void
chk_sign:
  %bits = bitcast double %v to i64
  %is_neg = icmp slt i64 %bits, 0
  %abs_bits = and i64 %bits, 9223372036854775807
  %av = bitcast i64 %abs_bits to double
  %is_inf = icmp eq i64 %abs_bits, 9218868437227405312
  br i1 %is_inf, label %emit_inf, label %chk_small
emit_inf:
  br i1 %is_neg, label %inf_neg, label %inf_pos
inf_neg:
  %inm = call i32 @lml_buf_push_u8(ptr %buf, i8 45)
  br label %inf_pos
inf_pos:
  %inf_s = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_inf)
  ret void
chk_small:
  %lt_1e12 = fcmp olt double %av, 1.000000e+12
  br i1 %lt_1e12, label %use_std, label %large_num
use_std:
  call void @lml_fmt_f64(ptr %buf, double %v, i32 6)
  ret void
large_num:
  br i1 %is_neg, label %lg_neg, label %lg_pos
lg_neg:
  %lgm = call i32 @lml_buf_push_u8(ptr %buf, i8 45)
  br label %lg_pos
lg_pos:
  %lt_2p52 = fcmp olt double %av, 0x4330000000000000
  br i1 %lt_2p52, label %lg_frac, label %chk_u64
lg_frac:
  %fl = call double @llvm.floor.f64(double %av)
  %rem = fsub double %av, %fl
  %rem_sc = fmul double %rem, 1.000000e+06
  %rem_r = fadd double %rem_sc, 0.5
  %frac_i0 = fptoui double %rem_r to i64
  %ip_i0 = fptoui double %fl to i64
  %carry = icmp uge i64 %frac_i0, 1000000
  %ip_i1 = add i64 %ip_i0, 1
  %frac_i1 = sub i64 %frac_i0, 1000000
  %ip_f = select i1 %carry, i64 %ip_i1, i64 %ip_i0
  %frac_f = select i1 %carry, i64 %frac_i1, i64 %frac_i0
  call void @fmt_u64(ptr %buf, i64 %ip_f)
  %dot = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  br label %floop
floop:
  %fd = phi i64 [ 100000, %lg_frac ], [ %fd_next, %floop ]
  %frem = phi i64 [ %frac_f, %lg_frac ], [ %frem_next, %floop ]
  %fdig = udiv i64 %frem, %fd
  %frem_next = urem i64 %frem, %fd
  %fch0 = add i64 %fdig, 48
  %fch = trunc i64 %fch0 to i8
  %fp = call i32 @lml_buf_push_u8(ptr %buf, i8 %fch)
  %fd_next = udiv i64 %fd, 10
  %fmore = icmp ne i64 %fd_next, 0
  br i1 %fmore, label %floop, label %done
chk_u64:
  %lt_1e19 = fcmp olt double %av, 0x43E158E460913D00
  br i1 %lt_1e19, label %lg_u64, label %lg_huge
lg_u64:
  %u64v = fptoui double %av to i64
  call void @fmt_u64(ptr %buf, i64 %u64v)
  %dz0 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_dot_zeros6)
  ret void
lg_huge:
  br label %hloop
hloop:
  %hv = phi double [ %av, %lg_huge ], [ %hv_n, %hstep ]
  %zcnt = phi i32 [ 0, %lg_huge ], [ %zcnt1, %hstep ]
  %ge_1e18 = fcmp oge double %hv, 0x43ABC16D674EC800
  br i1 %ge_1e18, label %hstep, label %hdone
hstep:
  %hv_n = fdiv double %hv, 10.0
  %zcnt1 = add i32 %zcnt, 1
  br label %hloop
hdone:
  %hu = fptoui double %hv to i64
  call void @fmt_u64(ptr %buf, i64 %hu)
  br label %hzloop
hzloop:
  %zi = phi i32 [ 0, %hdone ], [ %zi1, %hzstep ]
  %zmore = icmp slt i32 %zi, %zcnt
  br i1 %zmore, label %hzstep, label %hzend
hzstep:
  %zp = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %zi1 = add i32 %zi, 1
  br label %hzloop
hzend:
  %dz1 = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_dot_zeros6)
  ret void
done:
  ret void
}

define internal i8 @norm_opt_char(i8 %c) nounwind memory(none) {
entry:
  %geA = icmp uge i8 %c, 65
  %leZ = icmp ule i8 %c, 90
  %isU = and i1 %geA, %leZ
  %lo = add i8 %c, 32
  %r = select i1 %isU, i8 %lo, i8 %c
  ret i8 %r
}

; Match option matching pbrt-v4 ParseArg (case-insensitive, ignores '-' and '_').
; Returns: 1=matched, 0=not matched, -1=missing value, -2=empty value.
define internal i32 @match_opt(ptr %argv, i32 %argc, ptr %idx_ptr, ptr %name, ptr %out_val) nounwind {
entry:
  %idx = load i32, ptr %idx_ptr, align 4
  %i64 = sext i32 %idx to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %is_d0 = icmp eq i8 %c0, 45
  br i1 %is_d0, label %skip_d1, label %no
skip_d1:
  %p1 = getelementptr i8, ptr %arg, i64 1
  %c1 = load i8, ptr %p1, align 1
  %is_d1 = icmp eq i8 %c1, 45
  %p2 = getelementptr i8, ptr %arg, i64 2
  %body = select i1 %is_d1, ptr %p2, ptr %p1
  br label %cmp_loop

cmp_loop:
  %ai = phi i64 [ 0, %skip_d1 ], [ %ai_n, %cmp_adv ]
  %ni = phi i64 [ 0, %skip_d1 ], [ %ni_n, %cmp_adv ]
  br label %skip_a
skip_a:
  %ai_s = phi i64 [ %ai, %cmp_loop ], [ %ai_s1, %skip_a_step ]
  %ap_c = getelementptr i8, ptr %body, i64 %ai_s
  %ac = load i8, ptr %ap_c, align 1
  %a_dash = icmp eq i8 %ac, 45
  %a_us = icmp eq i8 %ac, 95
  %a_ign = or i1 %a_dash, %a_us
  br i1 %a_ign, label %skip_a_step, label %skip_n
skip_a_step:
  %ai_s1 = add i64 %ai_s, 1
  br label %skip_a

skip_n:
  %ni_s = phi i64 [ %ni, %skip_a ], [ %ni_s1, %skip_n_step ]
  %np_c = getelementptr i8, ptr %name, i64 %ni_s
  %nc = load i8, ptr %np_c, align 1
  %n_dash = icmp eq i8 %nc, 45
  %n_us = icmp eq i8 %nc, 95
  %n_ign = or i1 %n_dash, %n_us
  br i1 %n_ign, label %skip_n_step, label %cmp_ch
skip_n_step:
  %ni_s1 = add i64 %ni_s, 1
  br label %skip_n

cmp_ch:
  %n_end = icmp eq i8 %nc, 0
  br i1 %n_end, label %chk_term, label %chk_a_end
chk_a_end:
  %a_z = icmp eq i8 %ac, 0
  %a_eq = icmp eq i8 %ac, 61
  %a_stop = or i1 %a_z, %a_eq
  br i1 %a_stop, label %no, label %cmp_eq
cmp_eq:
  %an = call i8 @norm_opt_char(i8 %ac)
  %nn = call i8 @norm_opt_char(i8 %nc)
  %eq = icmp eq i8 %an, %nn
  br i1 %eq, label %cmp_adv, label %no
cmp_adv:
  %ai_n = add i64 %ai_s, 1
  %ni_n = add i64 %ni_s, 1
  br label %cmp_loop

chk_term:
  %is_eq = icmp eq i8 %ac, 61
  br i1 %is_eq, label %eq_val, label %chk_nul
eq_val:
  %vp_off = add i64 %ai_s, 1
  %vp = getelementptr i8, ptr %body, i64 %vp_off
  %vc0 = load i8, ptr %vp, align 1
  %v_emp = icmp eq i8 %vc0, 0
  br i1 %v_emp, label %empty_val, label %eq_ok
eq_ok:
  store ptr %vp, ptr %out_val, align 8
  ret i32 1
chk_nul:
  %is_nul = icmp eq i8 %ac, 0
  br i1 %is_nul, label %next_arg, label %no
next_arg:
  %next_i = add i32 %idx, 1
  %has_next = icmp slt i32 %next_i, %argc
  br i1 %has_next, label %take_next, label %missing
take_next:
  store i32 %next_i, ptr %idx_ptr, align 4
  %ni64 = sext i32 %next_i to i64
  %nap = getelementptr ptr, ptr %argv, i64 %ni64
  %nv = load ptr, ptr %nap, align 8
  %nvc0 = load i8, ptr %nv, align 1
  %nv_emp = icmp eq i8 %nvc0, 0
  br i1 %nv_emp, label %empty_val, label %take_ok
take_ok:
  store ptr %nv, ptr %out_val, align 8
  ret i32 1
empty_val:
  ret i32 -2
missing:
  ret i32 -1
no:
  ret i32 0
}

define internal i32 @lookup_sampler(ptr %name) nounwind {
entry:
  %c0 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_0)
  %k0 = icmp ne i32 %c0, 0
  br i1 %k0, label %r0, label %t1
r0:
  ret i32 0
t1:
  %c1 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_1)
  %k1 = icmp ne i32 %c1, 0
  br i1 %k1, label %r1, label %t2
r1:
  ret i32 1
t2:
  %c2 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_2)
  %k2 = icmp ne i32 %c2, 0
  br i1 %k2, label %r2, label %t3
r2:
  ret i32 2
t3:
  %c3 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_3)
  %k3 = icmp ne i32 %c3, 0
  br i1 %k3, label %r3, label %t4
r3:
  ret i32 3
t4:
  %c4 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_4)
  %k4 = icmp ne i32 %c4, 0
  br i1 %k4, label %r4, label %t5
r4:
  ret i32 4
t5:
  %c5 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_5)
  %k5 = icmp ne i32 %c5, 0
  br i1 %k5, label %r5, label %t6
r5:
  ret i32 5
t6:
  %c6 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_6)
  %k6 = icmp ne i32 %c6, 0
  br i1 %k6, label %r6, label %t7
r6:
  ret i32 6
t7:
  %c7 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_7)
  %k7 = icmp ne i32 %c7, 0
  br i1 %k7, label %r7, label %t8
r7:
  ret i32 7
t8:
  %c8 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_8)
  %k8 = icmp ne i32 %c8, 0
  br i1 %k8, label %r8, label %t9
r8:
  ret i32 8
t9:
  %c9 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_9)
  %k9 = icmp ne i32 %c9, 0
  br i1 %k9, label %r9, label %t10
r9:
  ret i32 9
t10:
  %c10 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_10)
  %k10 = icmp ne i32 %c10, 0
  br i1 %k10, label %r10, label %t11
r10:
  ret i32 10
t11:
  %c11 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_11)
  %k11 = icmp ne i32 %c11, 0
  br i1 %k11, label %r11, label %t12
r11:
  ret i32 11
t12:
  %c12 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_12)
  %k12 = icmp ne i32 %c12, 0
  br i1 %k12, label %r12, label %t13
r12:
  ret i32 12
t13:
  %c13 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_13)
  %k13 = icmp ne i32 %c13, 0
  br i1 %k13, label %r13, label %t14
r13:
  ret i32 13
t14:
  %c14 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_14)
  %k14 = icmp ne i32 %c14, 0
  br i1 %k14, label %r14, label %t15
r14:
  ret i32 14
t15:
  %c15 = call i32 @lml_str_eq(ptr %name, ptr @s_sm_15)
  %k15 = icmp ne i32 %c15, 0
  br i1 %k15, label %r15, label %rneg
r15:
  ret i32 15
rneg:
  ret i32 -1
}

; ============================================================================
; Parallel 2D Fourier Transform & Normalization Workers
; ============================================================================

define internal void @dft_worker(i64 %y_start, i64 %y_end, i32 %tid, ptr %vctx) nounwind {
entry:
  %sv = alloca float, align 4
  %cv = alloca float, align 4
  %f0 = getelementptr %struct.DftCtx, ptr %vctx, i64 0, i32 0
  %f1 = getelementptr %struct.DftCtx, ptr %vctx, i64 0, i32 1
  %f2 = getelementptr %struct.DftCtx, ptr %vctx, i64 0, i32 2
  %f3 = getelementptr %struct.DftCtx, ptr %vctx, i64 0, i32 3
  %pspec = load ptr, ptr %f0, align 8
  %pts = load ptr, ptr %f1, align 8
  %res = load i32, ptr %f2, align 4
  %npts = load i32, ptr %f3, align 4
  %half = sdiv i32 %res, 2
  %res64 = sext i32 %res to i64
  %npts64 = sext i32 %npts to i64
  br label %y_loop

y_loop:
  %y = phi i64 [ %y_start, %entry ], [ %y1, %y_next ]
  %ym = icmp slt i64 %y, %y_end
  br i1 %ym, label %y_body, label %done

y_body:
  %y32 = trunc i64 %y to i32
  %wy_i = sub i32 %y32, %half
  %wy = sitofp i32 %wy_i to float
  %row_base = mul i64 %y, %res64
  br label %x_loop

x_loop:
  %x = phi i32 [ 0, %y_body ], [ %x1, %x_store ]
  %xm = icmp slt i32 %x, %res
  br i1 %xm, label %x_body, label %y_next

x_body:
  %wx_i = sub i32 %x, %half
  %wx = sitofp i32 %wx_i to float
  br label %k_loop

k_loop:
  %k = phi i64 [ 0, %x_body ], [ %k1, %k_step ]
  %usum = phi float [ 0.0, %x_body ], [ %usum1, %k_step ]
  %vsum = phi float [ 0.0, %x_body ], [ %vsum1, %k_step ]
  %km = icmp slt i64 %k, %npts64
  br i1 %km, label %k_step, label %x_store

k_step:
  %kb = shl i64 %k, 1
  %kb1 = add i64 %kb, 1
  %p0 = getelementptr float, ptr %pts, i64 %kb
  %p1 = getelementptr float, ptr %pts, i64 %kb1
  %u0 = load float, ptr %p0, align 4
  %u1 = load float, ptr %p1, align 4
  %m0 = fmul float %wx, %u0
  %m1 = fmul float %wy, %u1
  %dot = fadd float %m0, %m1
  ; -2 * Pi = 0xC01921FB60000000
  %ang = fmul float 0xC01921FB60000000, %dot
  call void @lml_sincosf(float %ang, ptr %sv, ptr %cv)
  %s_val = load float, ptr %sv, align 4
  %c_val = load float, ptr %cv, align 4
  %usum1 = fadd float %usum, %c_val
  %vsum1 = fadd float %vsum, %s_val
  %k1 = add i64 %k, 1
  br label %k_loop

x_store:
  %u2 = fmul float %usum, %usum
  %v2 = fmul float %vsum, %vsum
  %pwr = fadd float %u2, %v2
  %x64 = sext i32 %x to i64
  %pix_i = add i64 %row_base, %x64
  %pix_p = getelementptr float, ptr %pspec, i64 %pix_i
  %old = load float, ptr %pix_p, align 4
  %upd = fadd float %old, %pwr
  store float %upd, ptr %pix_p, align 4
  %x1 = add i32 %x, 1
  br label %x_loop

y_next:
  %y1 = add i64 %y, 1
  br label %y_loop
done:
  ret void
}

define internal void @norm_worker(i64 %y_start, i64 %y_end, i32 %tid, ptr %vctx) nounwind {
entry:
  %f0 = getelementptr %struct.NormCtx, ptr %vctx, i64 0, i32 0
  %f1 = getelementptr %struct.NormCtx, ptr %vctx, i64 0, i32 1
  %f2 = getelementptr %struct.NormCtx, ptr %vctx, i64 0, i32 2
  %pspec = load ptr, ptr %f0, align 8
  %denom = load float, ptr %f1, align 4
  %res = load i32, ptr %f2, align 4
  %res64 = sext i32 %res to i64
  br label %y_loop
y_loop:
  %y = phi i64 [ %y_start, %entry ], [ %y1, %y_next ]
  %ym = icmp slt i64 %y, %y_end
  br i1 %ym, label %y_body, label %done
y_body:
  %rb = mul i64 %y, %res64
  br label %x_loop
x_loop:
  %x = phi i64 [ 0, %y_body ], [ %x1, %x_step ]
  %xm = icmp slt i64 %x, %res64
  br i1 %xm, label %x_step, label %y_next
x_step:
  %idx = add i64 %rb, %x
  %pp = getelementptr float, ptr %pspec, i64 %idx
  %v = load float, ptr %pp, align 4
  %vn = fdiv float %v, %denom
  store float %vn, ptr %pp, align 4
  %x1 = add i64 %x, 1
  br label %x_loop
y_next:
  %y1 = add i64 %y, 1
  br label %y_loop
done:
  ret void
}

; ============================================================================
; Entrypoint
; ============================================================================

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %idx = alloca i32, align 4
  %opt_val = alloca ptr, align 8
  %tmp_i64 = alloca i64, align 8
  %tmp_endp = alloca ptr, align 8
  %out_cnt = alloca i32, align 4
  %dft_ctx = alloca %struct.DftCtx, align 8
  %norm_ctx = alloca %struct.NormCtx, align 8
  %base_buf = alloca %struct.LmlByteBuf, align 8
  %path_buf = alloca %struct.LmlByteBuf, align 8
  %txt_buf = alloca %struct.LmlByteBuf, align 8

  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  %no_args = icmp slt i32 %argc, 2
  br i1 %no_args, label %err_noargs, label %parse_init
err_noargs:
  call void @print_usage(ptr null, ptr null)
  ret i32 1

parse_init:
  store i32 1, ptr %idx, align 4
  br label %arg_loop

arg_loop:
  %sname = phi ptr [ null, %parse_init ], [ %sname_n, %arg_next ]
  %npts = phi i32 [ 1024, %parse_init ], [ %npts_n, %arg_next ]
  %nsets = phi i32 [ 0, %parse_init ], [ %nsets_n, %arg_next ]
  %nsets_set = phi i32 [ 0, %parse_init ], [ %nsets_set_n, %arg_next ]
  %res = phi i32 [ 1500, %parse_init ], [ %res_n, %arg_next ]
  %outbase = phi ptr [ null, %parse_init ], [ %outbase_n, %arg_next ]
  %ci = load i32, ptr %idx, align 4
  %am = icmp slt i32 %ci, %argc
  br i1 %am, label %arg_body, label %args_done

arg_body:
  %m0 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_npts, ptr %opt_val)
  %m0e = icmp eq i32 %m0, -2
  br i1 %m0e, label %err_empty, label %chk_m0_miss
chk_m0_miss:
  %m0m = icmp slt i32 %m0, 0
  br i1 %m0m, label %err_miss, label %chk_m0
chk_m0:
  %m0h = icmp sgt i32 %m0, 0
  br i1 %m0h, label %take_npts, label %opt1
take_npts:
  %s0 = load ptr, ptr %opt_val, align 8
  %ok0 = call i32 @lml_parse_i64(ptr %s0, ptr %tmp_endp, ptr %tmp_i64)
  %b0 = icmp eq i32 %ok0, 0
  br i1 %b0, label %err_int, label %np_end
np_end:
  %ep0 = load ptr, ptr %tmp_endp, align 8
  %ep0_null = icmp eq ptr %ep0, null
  br i1 %ep0_null, label %err_int, label %np_chk
np_chk:
  %ec0 = load i8, ptr %ep0, align 1
  %eb0 = icmp ne i8 %ec0, 0
  %v0_64 = load i64, ptr %tmp_i64, align 8
  %v0_lo = icmp slt i64 %v0_64, -2147483648
  %v0_hi = icmp sgt i64 %v0_64, 2147483647
  %v0_oor = or i1 %v0_lo, %v0_hi
  %v0_bad = or i1 %eb0, %v0_oor
  br i1 %v0_bad, label %err_int, label %np_ok
np_ok:
  %v0 = trunc i64 %v0_64 to i32
  br label %arg_next

opt1:
  %m1 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_res, ptr %opt_val)
  %m1e = icmp eq i32 %m1, -2
  br i1 %m1e, label %err_empty, label %chk_m1_miss
chk_m1_miss:
  %m1m = icmp slt i32 %m1, 0
  br i1 %m1m, label %err_miss, label %chk_m1
chk_m1:
  %m1h = icmp sgt i32 %m1, 0
  br i1 %m1h, label %take_res, label %opt2
take_res:
  %s1 = load ptr, ptr %opt_val, align 8
  %ok1 = call i32 @lml_parse_i64(ptr %s1, ptr %tmp_endp, ptr %tmp_i64)
  %b1 = icmp eq i32 %ok1, 0
  br i1 %b1, label %err_int, label %res_end
res_end:
  %ep1 = load ptr, ptr %tmp_endp, align 8
  %ep1_null = icmp eq ptr %ep1, null
  br i1 %ep1_null, label %err_int, label %res_chk
res_chk:
  %ec1 = load i8, ptr %ep1, align 1
  %eb1 = icmp ne i8 %ec1, 0
  %v1_64 = load i64, ptr %tmp_i64, align 8
  %v1_lo = icmp slt i64 %v1_64, -2147483648
  %v1_hi = icmp sgt i64 %v1_64, 2147483647
  %v1_oor = or i1 %v1_lo, %v1_hi
  %v1_bad = or i1 %eb1, %v1_oor
  br i1 %v1_bad, label %err_int, label %res_ok
res_ok:
  %v1 = trunc i64 %v1_64 to i32
  br label %arg_next

opt2:
  %m2 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_outbase, ptr %opt_val)
  %m2e = icmp eq i32 %m2, -2
  br i1 %m2e, label %err_empty, label %chk_m2_miss
chk_m2_miss:
  %m2m = icmp slt i32 %m2, 0
  br i1 %m2m, label %err_miss, label %chk_m2
chk_m2:
  %m2h = icmp sgt i32 %m2, 0
  br i1 %m2h, label %take_ob, label %opt3
take_ob:
  %s2 = load ptr, ptr %opt_val, align 8
  br label %arg_next

opt3:
  %m3 = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_nsets, ptr %opt_val)
  %m3e = icmp eq i32 %m3, -2
  br i1 %m3e, label %err_empty, label %chk_m3_miss
chk_m3_miss:
  %m3m = icmp slt i32 %m3, 0
  br i1 %m3m, label %err_miss, label %chk_m3
chk_m3:
  %m3h = icmp sgt i32 %m3, 0
  br i1 %m3h, label %take_ns, label %pos_arg
take_ns:
  %s3 = load ptr, ptr %opt_val, align 8
  %ok3 = call i32 @lml_parse_i64(ptr %s3, ptr %tmp_endp, ptr %tmp_i64)
  %b3 = icmp eq i32 %ok3, 0
  br i1 %b3, label %err_int, label %ns_end
ns_end:
  %ep3 = load ptr, ptr %tmp_endp, align 8
  %ep3_null = icmp eq ptr %ep3, null
  br i1 %ep3_null, label %err_int, label %ns_chk
ns_chk:
  %ec3 = load i8, ptr %ep3, align 1
  %eb3 = icmp ne i8 %ec3, 0
  %v3_64 = load i64, ptr %tmp_i64, align 8
  %v3_lo = icmp slt i64 %v3_64, -2147483648
  %v3_hi = icmp sgt i64 %v3_64, 2147483647
  %v3_oor = or i1 %v3_lo, %v3_hi
  %v3_bad = or i1 %eb3, %v3_oor
  br i1 %v3_bad, label %err_int, label %ns_ok
ns_ok:
  %v3 = trunc i64 %v3_64 to i32
  br label %arg_next

pos_arg:
  %ci64 = sext i32 %ci to i64
  %ap = getelementptr ptr, ptr %argv, i64 %ci64
  %arg = load ptr, ptr %ap, align 8
  %no_sn = icmp eq ptr %sname, null
  br i1 %no_sn, label %chk_dash, label %err_unk
chk_dash:
  %c0 = load i8, ptr %arg, align 1
  %is_d = icmp eq i8 %c0, 45
  br i1 %is_d, label %show_help_ok, label %arg_next
show_help_ok:
  call void @print_usage(ptr null, ptr null)
  ret i32 0
err_unk:
  call void @print_usage(ptr @s_err_unk_arg, ptr %arg)
  ret i32 1
err_miss:
  call void @print_usage(ptr @s_err_missval, ptr null)
  ret i32 1
err_empty:
  call void @print_usage(ptr @s_err_emptyval, ptr null)
  ret i32 1
err_int:
  call void @print_usage(ptr @s_err_badint, ptr null)
  ret i32 1

arg_next:
  %sname_n = phi ptr [ %sname, %np_ok ], [ %sname, %res_ok ], [ %sname, %take_ob ], [ %sname, %ns_ok ], [ %arg, %chk_dash ]
  %npts_n = phi i32 [ %v0, %np_ok ], [ %npts, %res_ok ], [ %npts, %take_ob ], [ %npts, %ns_ok ], [ %npts, %chk_dash ]
  %nsets_n = phi i32 [ %nsets, %np_ok ], [ %nsets, %res_ok ], [ %nsets, %take_ob ], [ %v3, %ns_ok ], [ %nsets, %chk_dash ]
  %nsets_set_n = phi i32 [ %nsets_set, %np_ok ], [ %nsets_set, %res_ok ], [ %nsets_set, %take_ob ], [ 1, %ns_ok ], [ %nsets_set, %chk_dash ]
  %res_n = phi i32 [ %res, %np_ok ], [ %v1, %res_ok ], [ %res, %take_ob ], [ %res, %ns_ok ], [ %res, %chk_dash ]
  %outbase_n = phi ptr [ %outbase, %np_ok ], [ %outbase, %res_ok ], [ %s2, %take_ob ], [ %outbase, %ns_ok ], [ %outbase, %chk_dash ]
  %ci_c = load i32, ptr %idx, align 4
  %ci_n = add i32 %ci_c, 1
  store i32 %ci_n, ptr %idx, align 4
  br label %arg_loop

args_done:
  %miss_sn = icmp eq ptr %sname, null
  br i1 %miss_sn, label %err_nosn, label %validate_params
err_nosn:
  call void @print_usage(ptr @s_err_nosampler, ptr null)
  ret i32 1

validate_params:
  %bad_res0 = icmp sle i32 %res, 0
  %bad_res1 = icmp sgt i32 %res, 2147483646
  %bad_res = or i1 %bad_res0, %bad_res1
  br i1 %bad_res, label %err_badres, label %chk_npts_pos
err_badres:
  call void @print_usage(ptr @s_err_badres, ptr null)
  ret i32 1
chk_npts_pos:
  %bad_npts = icmp sle i32 %npts, 0
  br i1 %bad_npts, label %err_badnpts, label %chk_nsets_nn
err_badnpts:
  call void @print_usage(ptr @s_err_badnpts, ptr null)
  ret i32 1
chk_nsets_nn:
  %ns_explicit = icmp ne i32 %nsets_set, 0
  %ns_neg = icmp slt i32 %nsets, 0
  %bad_ns = and i1 %ns_explicit, %ns_neg
  br i1 %bad_ns, label %err_badns, label %check_sid
err_badns:
  call void @print_usage(ptr @s_err_badnsets, ptr null)
  ret i32 1

check_sid:
  %sid = call i32 @lookup_sampler(ptr %sname)
  %bad_sid = icmp slt i32 %sid, 0
  br i1 %bad_sid, label %err_badsid, label %chk_proc_nsets
err_badsid:
  call void @print_usage(ptr %sname, ptr @s_err_unk_sm)
  ret i32 1

chk_proc_nsets:
  %is_io_sm = icmp sge i32 %sid, 13
  %is_proc_sm = xor i1 %is_io_sm, true
  %ns_le0 = icmp sle i32 %nsets, 0
  %bad_pns0 = and i1 %ns_explicit, %is_proc_sm
  %bad_pns = and i1 %bad_pns0, %ns_le0
  br i1 %bad_pns, label %err_badns_pos, label %setup_run
err_badns_pos:
  call void @print_usage(ptr @s_err_badnsets_pos, ptr null)
  ret i32 1

setup_run:
  ; Make resolution odd if even
  %res_even = and i32 %res, 1
  %is_ev = icmp eq i32 %res_even, 0
  %res_p1 = add i32 %res, 1
  %res_odd = select i1 %is_ev, i32 %res_p1, i32 %res
  ; Default nSets: if not explicitly passed, 0 for stdin/cwd (read all), 4 for procedural samplers
  %ns_unset = icmp eq i32 %nsets_set, 0
  %def_ns = select i1 %is_io_sm, i32 0, i32 4
  %nsets_use = select i1 %ns_unset, i32 %def_ns, i32 %nsets

  %res64 = sext i32 %res_odd to i64
  %m_npix = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %res64, i64 %res64)
  %npix = extractvalue { i64, i1 } %m_npix, 0
  %ov_npix = extractvalue { i64, i1 } %m_npix, 1
  %m_pb = call { i64, i1 } @llvm.umul.with.overflow.i64(i64 %npix, i64 4)
  %pbytes = extractvalue { i64, i1 } %m_pb, 0
  %ov_pb = extractvalue { i64, i1 } %m_pb, 1
  %pb_neg = icmp slt i64 %pbytes, 0
  %ov_p0 = or i1 %ov_npix, %ov_pb
  %ov_p = or i1 %ov_p0, %pb_neg
  br i1 %ov_p, label %err_oom_early, label %alloc_main
err_oom_early:
  call void @pbrt_err(ptr @s_err_oom_nl)
  ret i32 1

alloc_main:
  %pspec = call ptr @lml_alloc_zero(i64 %pbytes)
  %npts64 = sext i32 %npts to i64
  %pts_bytes = shl i64 %npts64, 3
  %pts = call ptr @lml_alloc_zero(i64 %pts_bytes)
  %ps_null = icmp eq ptr %pspec, null
  %pt_null = icmp eq ptr %pts, null
  %alloc_bad = or i1 %ps_null, %pt_null
  br i1 %alloc_bad, label %err_oom_main, label %init_par
err_oom_main:
  call void @lml_free(ptr %pspec)
  call void @lml_free(ptr %pts)
  call void @pbrt_err(ptr @s_err_oom_nl)
  ret i32 1
init_par:
  call void @lml_parallel_init(i32 0)
  br label %set_loop

set_loop:
  %act_ns = phi i32 [ 0, %init_par ], [ %act_ns1, %set_next ]
  %tot_pts = phi i64 [ 0, %init_par ], [ %tot_pts1, %set_next ]
  %ans64 = sext i32 %act_ns to i64
  %mb = call i64 @lml_mix_bits(i64 %ans64)
  %seed = trunc i64 %mb to i32
  %got = call i32 @pspec_generate_samples(i32 %sid, i32 %npts, i32 %act_ns, i32 %seed, ptr %pts, ptr %out_cnt)
  %has_pts = icmp ne i32 %got, 0
  br i1 %has_pts, label %run_dft, label %sets_done

run_dft:
  %act_ns1 = add i32 %act_ns, 1
  %gen_n = load i32, ptr %out_cnt, align 4
  %gen_n64 = sext i32 %gen_n to i64
  %tot_pts1 = add i64 %tot_pts, %gen_n64
  %d0 = getelementptr %struct.DftCtx, ptr %dft_ctx, i64 0, i32 0
  %d1 = getelementptr %struct.DftCtx, ptr %dft_ctx, i64 0, i32 1
  %d2 = getelementptr %struct.DftCtx, ptr %dft_ctx, i64 0, i32 2
  %d3 = getelementptr %struct.DftCtx, ptr %dft_ctx, i64 0, i32 3
  store ptr %pspec, ptr %d0, align 8
  store ptr %pts, ptr %d1, align 8
  store i32 %res_odd, ptr %d2, align 4
  store i32 %gen_n, ptr %d3, align 4
  call void @lml_parallel_for(i64 0, i64 %res64, i64 1, ptr @dft_worker, ptr %dft_ctx)
  %has_lim = icmp ne i32 %nsets_use, 0
  %hit_lim = icmp eq i32 %act_ns1, %nsets_use
  %stop = and i1 %has_lim, %hit_lim
  br i1 %stop, label %sets_done, label %set_next

set_next:
  br label %set_loop

sets_done:
  %final_ns = phi i32 [ %act_ns, %set_loop ], [ %act_ns1, %run_dft ]
  %final_pts = phi i64 [ %tot_pts, %set_loop ], [ %tot_pts1, %run_dft ]
  %pos_pts = icmp sgt i64 %final_pts, 0
  br i1 %pos_pts, label %do_norm, label %build_outbase

do_norm:
  %denom = sitofp i64 %final_pts to float
  %n0 = getelementptr %struct.NormCtx, ptr %norm_ctx, i64 0, i32 0
  %n1 = getelementptr %struct.NormCtx, ptr %norm_ctx, i64 0, i32 1
  %n2 = getelementptr %struct.NormCtx, ptr %norm_ctx, i64 0, i32 2
  store ptr %pspec, ptr %n0, align 8
  store float %denom, ptr %n1, align 4
  store i32 %res_odd, ptr %n2, align 4
  call void @lml_parallel_for(i64 0, i64 %res64, i64 16, ptr @norm_worker, ptr %norm_ctx)
  br label %build_outbase

build_outbase:
  call void @lml_buf_init(ptr %base_buf)
  %has_ob = icmp ne ptr %outbase, null
  br i1 %has_ob, label %use_ob, label %def_ob
use_ob:
  %bo = call i32 @lml_buf_push_cstr(ptr %base_buf, ptr %outbase)
  br label %write_exr
def_ob:
  %ob0 = call i32 @lml_buf_push_cstr(ptr %base_buf, ptr %sname)
  %ob1 = call i32 @lml_buf_push_u8(ptr %base_buf, i8 45)
  call void @lml_fmt_i64(ptr %base_buf, i64 %npts64)
  %ob2 = call i32 @lml_buf_push_cstr(ptr %base_buf, ptr @s_pts_mid)
  %fns64 = sext i32 %final_ns to i64
  call void @lml_fmt_i64(ptr %base_buf, i64 %fns64)
  %ob3 = call i32 @lml_buf_push_cstr(ptr %base_buf, ptr @s_sets_end)
  br label %write_exr

write_exr:
  %bz = call i32 @lml_buf_push_u8(ptr %base_buf, i8 0)
  %bb_dp = getelementptr %struct.LmlByteBuf, ptr %base_buf, i64 0, i32 0
  %base_str = load ptr, ptr %bb_dp, align 8

  call void @lml_buf_init(ptr %path_buf)
  %e0 = call i32 @lml_buf_push_cstr(ptr %path_buf, ptr %base_str)
  %e1 = call i32 @lml_buf_push_cstr(ptr %path_buf, ptr @s_ext_exr)
  %e2 = call i32 @lml_buf_push_u8(ptr %path_buf, i8 0)
  %pdp = getelementptr %struct.LmlByteBuf, ptr %path_buf, i64 0, i32 0
  %exr_path = load ptr, ptr %pdp, align 8
  %exr_ok = call i32 @write_pspec_exr(ptr %exr_path, ptr %pspec, i32 %res_odd)
  %exr_bad = icmp eq i32 %exr_ok, 0
  br i1 %exr_bad, label %err_exr, label %radial_avg
err_exr:
  call void @pbrt_err(ptr @s_err_exr_nl)
  call void @lml_buf_free(ptr %path_buf)
  call void @lml_buf_free(ptr %base_buf)
  call void @lml_free(ptr %pts)
  call void @lml_free(ptr %pspec)
  call void @lml_parallel_cleanup()
  ret i32 1

radial_avg:
  %half = sdiv i32 %res_odd, 2
  %half64 = sext i32 %half to i64
  %hbytes0 = shl i64 %half64, 2
  %hz = icmp sle i64 %hbytes0, 0
  %hbytes = select i1 %hz, i64 4, i64 %hbytes0
  %sum_p = call ptr @lml_alloc_zero(i64 %hbytes)
  %cnt_p = call ptr @lml_alloc_zero(i64 %hbytes)
  %sp_null = icmp eq ptr %sum_p, null
  %cp_null = icmp eq ptr %cnt_p, null
  %rad_bad = or i1 %sp_null, %cp_null
  br i1 %rad_bad, label %err_oom_rad, label %ry_loop
err_oom_rad:
  call void @lml_free(ptr %sum_p)
  call void @lml_free(ptr %cnt_p)
  call void @lml_buf_free(ptr %path_buf)
  call void @lml_buf_free(ptr %base_buf)
  call void @lml_free(ptr %pts)
  call void @lml_free(ptr %pspec)
  call void @lml_parallel_cleanup()
  call void @pbrt_err(ptr @s_err_oom_nl)
  ret i32 1

ry_loop:
  %ry = phi i32 [ 0, %radial_avg ], [ %ry1, %ry_next ]
  %rym = icmp slt i32 %ry, %res_odd
  br i1 %rym, label %rx_loop, label %write_txt

rx_loop:
  %rx = phi i32 [ 0, %ry_loop ], [ %rx1, %rx_next ]
  %rxm = icmp slt i32 %rx, %res_odd
  br i1 %rxm, label %rx_body, label %ry_next

rx_body:
  %dx0 = sub i32 %rx, %half
  %dy0 = sub i32 %ry, %half
  %dxn = icmp slt i32 %dx0, 0
  %dyn = icmp slt i32 %dy0, 0
  %ndx = sub i32 0, %dx0
  %ndy = sub i32 0, %dy0
  %dx = select i1 %dxn, i32 %ndx, i32 %dx0
  %dy = select i1 %dyn, i32 %ndy, i32 %dy0
  %dz0 = icmp eq i32 %dx, 0
  %dz1 = icmp eq i32 %dy, 0
  %is_center = and i1 %dz0, %dz1
  br i1 %is_center, label %rx_next, label %calc_bkt

calc_bkt:
  %dx64 = sext i32 %dx to i64
  %dy64 = sext i32 %dy to i64
  %dx2 = mul i64 %dx64, %dx64
  %dy2 = mul i64 %dy64, %dy64
  %dist2 = add i64 %dx2, %dy2
  %dist2_d = sitofp i64 %dist2 to double
  %sq_d = call double @llvm.sqrt.f64(double %dist2_d)
  %bkt = fptosi double %sq_d to i32
  %oob = icmp sge i32 %bkt, %half
  br i1 %oob, label %rx_next, label %acc_bkt

acc_bkt:
  %ry64 = sext i32 %ry to i64
  %rx64 = sext i32 %rx to i64
  %row = mul i64 %ry64, %res64
  %pidx = add i64 %row, %rx64
  %pp = getelementptr float, ptr %pspec, i64 %pidx
  %pv = load float, ptr %pp, align 4
  %b64 = sext i32 %bkt to i64
  %sp = getelementptr float, ptr %sum_p, i64 %b64
  %cp = getelementptr i32, ptr %cnt_p, i64 %b64
  %old_s = load float, ptr %sp, align 4
  %old_c = load i32, ptr %cp, align 4
  %new_s = fadd float %old_s, %pv
  %new_c = add i32 %old_c, 1
  store float %new_s, ptr %sp, align 4
  store i32 %new_c, ptr %cp, align 4
  br label %rx_next

rx_next:
  %rx1 = add i32 %rx, 1
  br label %rx_loop

ry_next:
  %ry1 = add i32 %ry, 1
  br label %ry_loop

write_txt:
  call void @lml_buf_clear(ptr %path_buf)
  %t0 = call i32 @lml_buf_push_cstr(ptr %path_buf, ptr %base_str)
  %t1 = call i32 @lml_buf_push_cstr(ptr %path_buf, ptr @s_ext_txt)
  %t2 = call i32 @lml_buf_push_u8(ptr %path_buf, i8 0)
  %txt_path = load ptr, ptr %pdp, align 8
  %tfd = call i64 @lml_fs_open(ptr %txt_path, i32 1, i32 420)
  %bad_tfd = icmp slt i64 %tfd, 0
  br i1 %bad_tfd, label %err_txt, label %emit_txt
err_txt:
  call void @pbrt_err(ptr %txt_path)
  call void @pbrt_err(ptr @s_err_txt)
  call void @lml_buf_free(ptr %path_buf)
  call void @lml_buf_free(ptr %base_buf)
  call void @lml_free(ptr %sum_p)
  call void @lml_free(ptr %cnt_p)
  call void @lml_free(ptr %pts)
  call void @lml_free(ptr %pspec)
  call void @lml_parallel_cleanup()
  ret i32 1

emit_txt:
  call void @lml_buf_init(ptr %txt_buf)
  br label %tl_loop
tl_loop:
  %ti = phi i32 [ 1, %emit_txt ], [ %ti1, %tl_step ]
  %tm = icmp slt i32 %ti, %half
  br i1 %tm, label %tl_step, label %tl_done
tl_step:
  %ti64 = sext i32 %ti to i64
  %tsp = getelementptr float, ptr %sum_p, i64 %ti64
  %tcp = getelementptr i32, ptr %cnt_p, i64 %ti64
  %sv_t = load float, ptr %tsp, align 4
  %cv_t = load i32, ptr %tcp, align 4
  %cv_f = sitofp i32 %cv_t to float
  %avg = fdiv float %sv_t, %cv_f
  %avg_d = fpext float %avg to double
  call void @lml_fmt_i64(ptr %txt_buf, i64 %ti64)
  %sp_t = call i32 @lml_buf_push_u8(ptr %txt_buf, i8 32)
  call void @fmt_f64_fixed6(ptr %txt_buf, double %avg_d)
  %nl_t = call i32 @lml_buf_push_u8(ptr %txt_buf, i8 10)
  %ti1 = add i32 %ti, 1
  br label %tl_loop
tl_done:
  %tdp = getelementptr %struct.LmlByteBuf, ptr %txt_buf, i64 0, i32 0
  %tlp = getelementptr %struct.LmlByteBuf, ptr %txt_buf, i64 0, i32 1
  %tdata = load ptr, ptr %tdp, align 8
  %tlen32 = load i32, ptr %tlp, align 4
  %tlen64 = sext i32 %tlen32 to i64
  %twr = call i32 @pspec_write_all_fd(i64 %tfd, ptr %tdata, i64 %tlen64)
  %cl_t = call i32 @lml_fs_close(i64 %tfd)
  call void @lml_buf_free(ptr %txt_buf)
  call void @lml_buf_free(ptr %path_buf)
  call void @lml_buf_free(ptr %base_buf)
  call void @lml_free(ptr %sum_p)
  call void @lml_free(ptr %cnt_p)
  call void @lml_free(ptr %pts)
  call void @lml_free(ptr %pspec)
  call void @lml_parallel_cleanup()
  %twr_ok = icmp ne i32 %twr, 0
  %tcl_ok = icmp sge i32 %cl_t, 0
  %txt_ok = and i1 %twr_ok, %tcl_ok
  br i1 %txt_ok, label %ret_ok_all, label %ret_err_wr
ret_err_wr:
  call void @pbrt_err(ptr @s_err_txt_wr)
  ret i32 1
ret_ok_all:
  ret i32 0
}
