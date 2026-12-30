; Compact FloatToString output for binary32 file data in imgtool and plytool.
declare double @llvm.fabs.f64(double)
declare double @llvm.floor.f64(double)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare void @lml_fmt_i64(ptr, i64)

@s_nan = private unnamed_addr constant [4 x i8] c"NaN\00", align 1
@s_inf = private unnamed_addr constant [4 x i8] c"Inf\00", align 1
@s_ninf = private unnamed_addr constant [5 x i8] c"-Inf\00", align 1
@s_nzero = private unnamed_addr constant [3 x i8] c"-0\00", align 1
@c_pow10_d = private unnamed_addr constant [23 x double] [
  double f0x3FF0000000000000,
  double f0x4024000000000000,
  double f0x4059000000000000,
  double f0x408F400000000000,
  double f0x40C3880000000000,
  double f0x40F86A0000000000,
  double f0x412E848000000000,
  double f0x416312D000000000,
  double f0x4197D78400000000,
  double f0x41CDCD6500000000,
  double f0x4202A05F20000000,
  double f0x42374876E8000000,
  double f0x426D1A94A2000000,
  double f0x42A2309CE5400000,
  double f0x42D6BCC41E900000,
  double f0x430C6BF526340000,
  double f0x4341C37937E08000,
  double f0x4376345785D8A000,
  double f0x43ABC16D674EC800,
  double f0x43E158E460913D00,
  double f0x4415AF1D78B58C40,
  double f0x444B1AE4D6E2EF50,
  double f0x4480F0CF064DD592
], align 8
@c_pow10_i = private unnamed_addr constant [10 x i64] [
  i64 1, i64 10, i64 100, i64 1000, i64 10000,
  i64 100000, i64 1000000, i64 10000000, i64 100000000, i64 1000000000
], align 8
@c_steps = private unnamed_addr constant [6 x i32] [ i32 32, i32 16, i32 8, i32 4, i32 2, i32 1 ], align 4

; Multiply x by 10^p using exact IEEE-754 double powers 10^0..10^22
define internal double @mul_pow10_d(double %x0, i32 %p0) nounwind memory(none) {
entry:
  %is_z = icmp eq i32 %p0, 0
  br i1 %is_z, label %ret_x, label %chk_pos
ret_x:
  ret double %x0
chk_pos:
  %is_pos = icmp sgt i32 %p0, 0
  br i1 %is_pos, label %pos_loop, label %neg_init
pos_loop:
  %xp = phi double [ %x0, %chk_pos ], [ %xp1, %pos_big ]
  %pp = phi i32 [ %p0, %chk_pos ], [ %pp1, %pos_big ]
  %gt22 = icmp sgt i32 %pp, 22
  br i1 %gt22, label %pos_big, label %pos_last
pos_big:
  %xp1 = fmul double %xp, f0x4480F0CF064DD592 ; 1e22
  %pp1 = sub i32 %pp, 22
  br label %pos_loop
pos_last:
  %pp64 = sext i32 %pp to i64
  %tp = getelementptr [23 x double], ptr @c_pow10_d, i64 0, i64 %pp64
  %tv = load double, ptr %tp, align 8
  %rp = fmul double %xp, %tv
  ret double %rp
neg_init:
  %np0 = sub i32 0, %p0
  br label %neg_loop
neg_loop:
  %xn = phi double [ %x0, %neg_init ], [ %xn1, %neg_big ]
  %pn = phi i32 [ %np0, %neg_init ], [ %pn1, %neg_big ]
  %ngt22 = icmp sgt i32 %pn, 22
  br i1 %ngt22, label %neg_big, label %neg_last
neg_big:
  %xn1 = fdiv double %xn, f0x4480F0CF064DD592 ; 1e22
  %pn1 = sub i32 %pn, 22
  br label %neg_loop
neg_last:
  %pn64 = sext i32 %pn to i64
  %tnp = getelementptr [23 x double], ptr @c_pow10_d, i64 0, i64 %pn64
  %tnv = load double, ptr %tnp, align 8
  %rn = fdiv double %xn, %tnv
  ret double %rn
}

; Exact shortest round-trip IEEE-754 float formatter matching pbrt-v4 FloatToString
; Uses decimal notation for -6 <= exp <= 8, scientific notation ('e') otherwise.
define dso_local void @pbrt_append_f32(ptr %buf, float %v) nounwind {
entry:
  %rev_digs = alloca [16 x i8], align 1
  %digs = alloca [16 x i8], align 1
  %b = bitcast float %v to i32
  %sgn = lshr i32 %b, 31
  %is_neg = icmp ne i32 %sgn, 0
  %abs_b = and i32 %b, 2147483647
  %exp_bits = lshr i32 %abs_b, 23
  %is_special = icmp eq i32 %exp_bits, 255
  br i1 %is_special, label %do_special, label %chk_zero

do_special:
  %mant = and i32 %abs_b, 8388607
  %is_nan = icmp ne i32 %mant, 0
  br i1 %is_nan, label %emit_nan, label %emit_inf
emit_nan:
  %en = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nan)
  ret void
emit_inf:
  %is = select i1 %is_neg, ptr @s_ninf, ptr @s_inf
  %ei = call i32 @lml_buf_push_cstr(ptr %buf, ptr %is)
  ret void

chk_zero:
  %is_z = icmp eq i32 %abs_b, 0
  br i1 %is_z, label %emit_zero, label %find_e10
emit_zero:
  br i1 %is_neg, label %emit_nz, label %emit_pz
emit_nz:
  %enz = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_nzero)
  ret void
emit_pz:
  %epz = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  ret void

find_e10:
  %abs_f = bitcast i32 %abs_b to float
  %d = fpext float %abs_f to double
  %ge10 = fcmp oge double %d, 10.0
  br i1 %ge10, label %lad_up, label %chk_lt1

lad_up:
  %ui = phi i64 [ 0, %find_e10 ], [ %ui1, %lad_up_next ]
  %eu = phi i32 [ 0, %find_e10 ], [ %eu1, %lad_up_next ]
  %ustp_p = getelementptr [6 x i32], ptr @c_steps, i64 0, i64 %ui
  %ustp = load i32, ptr %ustp_p, align 4
  %ecand_u = add i32 %eu, %ustp
  %p10_u = call double @mul_pow10_d(double 1.0, i32 %ecand_u)
  %u_ok = fcmp oge double %d, %p10_u
  %eu1 = select i1 %u_ok, i32 %ecand_u, i32 %eu
  br label %lad_up_next
lad_up_next:
  %ui1 = add i64 %ui, 1
  %umore = icmp slt i64 %ui1, 6
  br i1 %umore, label %lad_up, label %adj_up

chk_lt1:
  %lt1 = fcmp olt double %d, 1.0
  br i1 %lt1, label %lad_dn, label %adj_up

lad_dn:
  %di = phi i64 [ 0, %chk_lt1 ], [ %di1, %lad_dn_next ]
  %ed = phi i32 [ 0, %chk_lt1 ], [ %ed1, %lad_dn_next ]
  %dstp_p = getelementptr [6 x i32], ptr @c_steps, i64 0, i64 %di
  %dstp = load i32, ptr %dstp_p, align 4
  %ec0 = sub i32 %ed, %dstp
  %ec_cmp = add i32 %ec0, 1
  %p10_d = call double @mul_pow10_d(double 1.0, i32 %ec_cmp)
  %d_ok = fcmp olt double %d, %p10_d
  %ed1 = select i1 %d_ok, i32 %ec0, i32 %ed
  br label %lad_dn_next
lad_dn_next:
  %di1 = add i64 %di, 1
  %dmore = icmp slt i64 %di1, 6
  br i1 %dmore, label %lad_dn, label %adj_up

adj_up:
  %e_au = phi i32 [ %eu1, %lad_up_next ], [ 0, %chk_lt1 ], [ %ed1, %lad_dn_next ], [ %e_au1, %adj_up_step ]
  %e_au1 = add i32 %e_au, 1
  %p_au = call double @mul_pow10_d(double 1.0, i32 %e_au1)
  %need_au = fcmp oge double %d, %p_au
  br i1 %need_au, label %adj_up_step, label %adj_dn
adj_up_step:
  br label %adj_up

adj_dn:
  %e_ad = phi i32 [ %e_au, %adj_up ], [ %e_ad1, %adj_dn_step ]
  %p_ad = call double @mul_pow10_d(double 1.0, i32 %e_ad)
  %need_ad = fcmp olt double %d, %p_ad
  br i1 %need_ad, label %adj_dn_step, label %search_k
adj_dn_step:
  %e_ad1 = sub i32 %e_ad, 1
  br label %adj_dn

search_k:
  ; Try significant digit counts k = 1..9 until exact f32 round-trip succeeds
  br label %k_loop
k_loop:
  %k = phi i32 [ 1, %search_k ], [ %k1, %k_next ]
  %km1 = sub i32 %k, 1
  %p = sub i32 %e_ad, %km1
  %neg_p = sub i32 0, %p
  %scaled = call double @mul_pow10_d(double %d, i32 %neg_p)
  %s_half = fadd double %scaled, 0.5
  %s_fl = call double @llvm.floor.f64(double %s_half)
  %m0 = fptosi double %s_fl to i64
  %k64 = sext i32 %k to i64
  %km1_64 = sext i32 %km1 to i64
  %p10k_p = getelementptr [10 x i64], ptr @c_pow10_i, i64 0, i64 %k64
  %p10km1_p = getelementptr [10 x i64], ptr @c_pow10_i, i64 0, i64 %km1_64
  %p10k = load i64, ptr %p10k_p, align 8
  %p10km1 = load i64, ptr %p10km1_p, align 8
  br label %dm_loop

dm_loop:
  %dmi = phi i32 [ 0, %k_loop ], [ %dmi1, %dm_next ]
  %bfound = phi i32 [ 0, %k_loop ], [ %bfound_n, %dm_next ]
  %berr = phi double [ f0x7FEFFFFFFFFFFFFF, %k_loop ], [ %berr_n, %dm_next ]
  %bodd = phi i64 [ 2, %k_loop ], [ %bodd_n, %dm_next ]
  %bm = phi i64 [ 0, %k_loop ], [ %bm_n, %dm_next ]
  %bep = phi i32 [ 0, %k_loop ], [ %bep_n, %dm_next ]
  %dm_done = icmp sge i32 %dmi, 3
  br i1 %dm_done, label %dm_fin, label %dm_body

dm_body:
  %is_dm1 = icmp eq i32 %dmi, 1
  %is_dm2 = icmp eq i32 %dmi, 2
  %dm_v0 = select i1 %is_dm2, i64 1, i64 0
  %dm_v = select i1 %is_dm1, i64 -1, i64 %dm_v0
  %m_raw = add i64 %m0, %dm_v
  %m_pos = icmp sgt i64 %m_raw, 0
  br i1 %m_pos, label %dm_range, label %dm_skip

dm_range:
  %m_ov = icmp sge i64 %m_raw, %p10k
  br i1 %m_ov, label %dm_carry, label %dm_chk_lo
dm_carry:
  %m_c = sdiv i64 %m_raw, 10
  %ep_c = add i32 %e_ad, 1
  %peff_c = add i32 %p, 1
  br label %dm_eval
dm_chk_lo:
  %m_ok_lo = icmp sge i64 %m_raw, %p10km1
  br i1 %m_ok_lo, label %dm_eval, label %dm_skip

dm_eval:
  %m_cur = phi i64 [ %m_c, %dm_carry ], [ %m_raw, %dm_chk_lo ]
  %ep_cur = phi i32 [ %ep_c, %dm_carry ], [ %e_ad, %dm_chk_lo ]
  %peff_cur = phi i32 [ %peff_c, %dm_carry ], [ %p, %dm_chk_lo ]
  %m_dbl = sitofp i64 %m_cur to double
  %cand_d = call double @mul_pow10_d(double %m_dbl, i32 %peff_cur)
  %cand_f = fptrunc double %cand_d to float
  %cand_b = bitcast float %cand_f to i32
  %rt_ok = icmp eq i32 %cand_b, %abs_b
  br i1 %rt_ok, label %dm_cmp, label %dm_skip

dm_cmp:
  %diff_d = fsub double %cand_d, %d
  %err_d = call double @llvm.fabs.f64(double %diff_d)
  %odd_v = and i64 %m_cur, 1
  %first_hit = icmp eq i32 %bfound, 0
  %lt_err = fcmp olt double %err_d, %berr
  %eq_err = fcmp oeq double %err_d, %berr
  %lt_odd = icmp slt i64 %odd_v, %bodd
  %tie_win = and i1 %eq_err, %lt_odd
  %better0 = or i1 %first_hit, %lt_err
  %better = or i1 %better0, %tie_win
  %bf1 = select i1 %better, i32 1, i32 %bfound
  %be1 = select i1 %better, double %err_d, double %berr
  %bo1 = select i1 %better, i64 %odd_v, i64 %bodd
  %bm1 = select i1 %better, i64 %m_cur, i64 %bm
  %bep1 = select i1 %better, i32 %ep_cur, i32 %bep
  br label %dm_next

dm_skip:
  br label %dm_next

dm_next:
  %bfound_n = phi i32 [ %bf1, %dm_cmp ], [ %bfound, %dm_skip ]
  %berr_n = phi double [ %be1, %dm_cmp ], [ %berr, %dm_skip ]
  %bodd_n = phi i64 [ %bo1, %dm_cmp ], [ %bodd, %dm_skip ]
  %bm_n = phi i64 [ %bm1, %dm_cmp ], [ %bm, %dm_skip ]
  %bep_n = phi i32 [ %bep1, %dm_cmp ], [ %bep, %dm_skip ]
  %dmi1 = add i32 %dmi, 1
  br label %dm_loop

dm_fin:
  %got_one = icmp ne i32 %bfound, 0
  br i1 %got_one, label %strip_tz, label %k_next

k_next:
  %k1 = add i32 %k, 1
  %kmore = icmp sle i32 %k1, 9
  br i1 %kmore, label %k_loop, label %fallback_m

fallback_m:
  br label %strip_tz

strip_tz:
  %fin_m0 = phi i64 [ %bm, %dm_fin ], [ %m0, %fallback_m ]
  %fin_ep = phi i32 [ %bep, %dm_fin ], [ %e_ad, %fallback_m ]
  br label %tz_loop
tz_loop:
  %tm = phi i64 [ %fin_m0, %strip_tz ], [ %tm_q, %tz_div ]
  %ge10_m = icmp sge i64 %tm, 10
  br i1 %ge10_m, label %tz_chk, label %to_digits
tz_chk:
  %tm_r = srem i64 %tm, 10
  %rz = icmp eq i64 %tm_r, 0
  br i1 %rz, label %tz_div, label %to_digits
tz_div:
  %tm_q = sdiv i64 %tm, 10
  br label %tz_loop

to_digits:
  br label %dig_loop
dig_loop:
  %dm_cur = phi i64 [ %tm, %to_digits ], [ %dm_q, %dig_loop ]
  %nd = phi i32 [ 0, %to_digits ], [ %nd1, %dig_loop ]
  %rem = srem i64 %dm_cur, 10
  %dm_q = sdiv i64 %dm_cur, 10
  %dch32 = add i64 %rem, 48
  %dch = trunc i64 %dch32 to i8
  %nd64 = sext i32 %nd to i64
  %rp = getelementptr [16 x i8], ptr %rev_digs, i64 0, i64 %nd64
  store i8 %dch, ptr %rp, align 1
  %nd1 = add i32 %nd, 1
  %dmore_v = icmp sgt i64 %dm_q, 0
  br i1 %dmore_v, label %dig_loop, label %rev_copy

rev_copy:
  br label %rc_loop
rc_loop:
  %ri = phi i32 [ 0, %rev_copy ], [ %ri1, %rc_loop ]
  %src_i0 = sub i32 %nd1, 1
  %src_i = sub i32 %src_i0, %ri
  %src_i64 = sext i32 %src_i to i64
  %ri64 = sext i32 %ri to i64
  %sp_r = getelementptr [16 x i8], ptr %rev_digs, i64 0, i64 %src_i64
  %dp_r = getelementptr [16 x i8], ptr %digs, i64 0, i64 %ri64
  %rv = load i8, ptr %sp_r, align 1
  store i8 %rv, ptr %dp_r, align 1
  %ri1 = add i32 %ri, 1
  %rmore = icmp slt i32 %ri1, %nd1
  br i1 %rmore, label %rc_loop, label %emit_sign

emit_sign:
  br i1 %is_neg, label %push_minus, label %chk_dec_mode
push_minus:
  %em = call i32 @lml_buf_push_u8(ptr %buf, i8 45)
  br label %chk_dec_mode

chk_dec_mode:
  %ge_m6 = icmp sge i32 %fin_ep, -6
  %le_8 = icmp sle i32 %fin_ep, 8
  %use_dec = and i1 %ge_m6, %le_8
  br i1 %use_dec, label %dec_mode, label %sci_mode

dec_mode:
  %nd_m1 = sub i32 %nd1, 1
  %is_int_fmt = icmp sge i32 %fin_ep, %nd_m1
  br i1 %is_int_fmt, label %dec_int, label %chk_dec_mid
dec_int:
  %di_p = call i32 @lml_buf_push_bytes(ptr %buf, ptr %digs, i32 %nd1)
  %n_tz = sub i32 %fin_ep, %nd_m1
  br label %tz_out_loop
tz_out_loop:
  %tzi = phi i32 [ 0, %dec_int ], [ %tzi1, %tz_out_step ]
  %tzm = icmp slt i32 %tzi, %n_tz
  br i1 %tzm, label %tz_out_step, label %done
tz_out_step:
  %tzb = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %tzi1 = add i32 %tzi, 1
  br label %tz_out_loop

chk_dec_mid:
  %is_mid = icmp sge i32 %fin_ep, 0
  br i1 %is_mid, label %dec_mid, label %dec_frac
dec_mid:
  %n_pre = add i32 %fin_ep, 1
  %dm0 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %digs, i32 %n_pre)
  %dm1 = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  %n_pre64 = sext i32 %n_pre to i64
  %post_p = getelementptr [16 x i8], ptr %digs, i64 0, i64 %n_pre64
  %n_post = sub i32 %nd1, %n_pre
  %dm2 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %post_p, i32 %n_post)
  ret void

dec_frac:
  %df0 = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %df1 = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  %neg_ep = sub i32 0, %fin_ep
  %n_lz = sub i32 %neg_ep, 1
  br label %lz_out_loop
lz_out_loop:
  %lzi = phi i32 [ 0, %dec_frac ], [ %lzi1, %lz_out_step ]
  %lzm = icmp slt i32 %lzi, %n_lz
  br i1 %lzm, label %lz_out_step, label %lz_done
lz_out_step:
  %lzb = call i32 @lml_buf_push_u8(ptr %buf, i8 48)
  %lzi1 = add i32 %lzi, 1
  br label %lz_out_loop
lz_done:
  %df2 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %digs, i32 %nd1)
  ret void

sci_mode:
  %d0 = load i8, ptr %digs, align 1
  %sc0 = call i32 @lml_buf_push_u8(ptr %buf, i8 %d0)
  %has_frac = icmp sgt i32 %nd1, 1
  br i1 %has_frac, label %sci_frac, label %sci_exp
sci_frac:
  %sc1 = call i32 @lml_buf_push_u8(ptr %buf, i8 46)
  %sf_p = getelementptr [16 x i8], ptr %digs, i64 0, i64 1
  %sf_n = sub i32 %nd1, 1
  %sc2 = call i32 @lml_buf_push_bytes(ptr %buf, ptr %sf_p, i32 %sf_n)
  br label %sci_exp
sci_exp:
  %sc3 = call i32 @lml_buf_push_u8(ptr %buf, i8 101) ; 'e'
  %ep64 = sext i32 %fin_ep to i64
  call void @lml_fmt_i64(ptr %buf, i64 %ep64)
  ret void

done:
  ret void
}
