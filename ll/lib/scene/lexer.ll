; lib/scene/lexer.ll -- Zero-CRT pbrt-v4 lexer & typed parameter-list parser
; Handles # comments, quoted strings, [ ... ] arrays, single scalar values,
; scientific notation (e/E), and arbitrary-size vertex/index buffers.
; Optimized with bulk-slice lexing, zero-copy direct number-array scanning,
; O(1) first-char type dispatch, and reusable bump-arena parameter allocation.

%struct.Vec3f = type { float, float, float }

; Lexer state:
; 0:buf, 1:len, 2:pos, 3:has_peek, 4:peek_kind, 5:peek_buf (heap scratch), 6:peek_cap, 7:peek_len
; Token kinds: 0=EOF, 1=IDENT/NUM, 2=STRING, 3=LBRACK, 4=RBRACK
%struct.PbrtLex = type { ptr, i64, i64, i32, i32, ptr, i32, i32 }

; One parsed parameter:
; 0:type_kind (0=float,1=int,2=bool,3=string,4=rgb,5=vec3/pt3/norm3,6=pt2,7=texture,8=spectrum,9=blackbody),
; 1:name (C str), 2:count, 3:fvals (float*), 4:ivals (i32*), 5:sval (C str or null), 6:str2 (C str or null)
%struct.PbrtParam = type { i32, ptr, i32, ptr, ptr, ptr, ptr }

; Parameter list for one directive:
; 0:params (%struct.PbrtParam*), 1:count, 2:cap
%struct.PbrtParamList = type { ptr, i32, i32 }

; Reusable per-directive bump arena (eliminates malloc/free churn on millions of directives):
; 0:buf (64 KiB bump buffer), 1:cap, 2:used, 3:ovf (ptr* heap overflow blocks), 4:n_ovf, 5:cap_ovf
%struct.PbrtPlArena = type { ptr, i64, i64, ptr, i32, i32 }

declare ptr @lml_alloc(i64)
declare ptr @pbrt_alloc_zero_with_hugepage_hint(i64)
declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
declare i32 @lml_str_eq(ptr captures(none), ptr captures(none)) nounwind memory(read)
declare i32 @lml_str_len(ptr captures(none)) nounwind memory(read)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare i1 @llvm.expect.i1(i1, i1)
declare i32 @lml_parse_f32(ptr, ptr, ptr)
declare i32 @pbrt_parse_number_f32(ptr, i64, i1, ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare i32 @lml_parse_f64_slice(ptr, i64, ptr, ptr)
declare i32 @lml_parse_i64_slice(ptr, i64, ptr, ptr)

; Exact IEEE-754 double powers of 10 (10^0 .. 10^22, every entry is exact in 53-bit mantissa)
@g_pow10_d = private unnamed_addr constant [23 x double] [
  double 1.0e+00, double 1.0e+01, double 1.0e+02, double 1.0e+03,
  double 1.0e+04, double 1.0e+05, double 1.0e+06, double 1.0e+07,
  double 1.0e+08, double 1.0e+09, double 1.0e+10, double 1.0e+11,
  double 1.0e+12, double 1.0e+13, double 1.0e+14, double 1.0e+15,
  double 1.0e+16, double 1.0e+17, double 1.0e+18, double 1.0e+19,
  double 1.0e+20, double 1.0e+21, double 1.0e+22
], align 8
declare %struct.Vec3f @pbrt_vec3_make(float, float, float)
declare %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f, float)
declare ptr @pbrt_find_named_spectrum(ptr, ptr, ptr)
declare %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb(float)
declare %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb_unnorm(float)
declare %struct.Vec3f @pbrt_spectrum_pairs_to_rgb(ptr, i32, i32)
declare %struct.Vec3f @pbrt_spectrum_pairs_to_rgb_unnorm(ptr, i32)
declare float @pbrt_spectrum_pairs_to_y(ptr, i32)

@t_float = private unnamed_addr constant [6 x i8] c"float\00", align 1
@t_integer = private unnamed_addr constant [8 x i8] c"integer\00", align 1
@t_bool = private unnamed_addr constant [5 x i8] c"bool\00", align 1
@t_string = private unnamed_addr constant [7 x i8] c"string\00", align 1
@t_rgb = private unnamed_addr constant [4 x i8] c"rgb\00", align 1
@t_color = private unnamed_addr constant [6 x i8] c"color\00", align 1
@t_point3 = private unnamed_addr constant [7 x i8] c"point3\00", align 1
@t_point = private unnamed_addr constant [6 x i8] c"point\00", align 1
@t_vector3 = private unnamed_addr constant [8 x i8] c"vector3\00", align 1
@t_vector = private unnamed_addr constant [7 x i8] c"vector\00", align 1
@t_vector2 = private unnamed_addr constant [8 x i8] c"vector2\00", align 1
@t_normal3 = private unnamed_addr constant [8 x i8] c"normal3\00", align 1
@t_normal = private unnamed_addr constant [7 x i8] c"normal\00", align 1
@t_point2 = private unnamed_addr constant [7 x i8] c"point2\00", align 1
@t_texture = private unnamed_addr constant [8 x i8] c"texture\00", align 1
@t_spectrum = private unnamed_addr constant [9 x i8] c"spectrum\00", align 1
@t_blackbody = private unnamed_addr constant [10 x i8] c"blackbody\00", align 1
@s_true = private unnamed_addr constant [5 x i8] c"true\00", align 1
@s_false = private unnamed_addr constant [6 x i8] c"false\00", align 1

; ============================================================================
; Reusable Per-Directive Bump Arena
; ============================================================================

define dso_local void @pbrt_pl_arena_init(ptr %arena) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 5
  %buf = call ptr @lml_alloc_zero(i64 65536)
  %ok = icmp ne ptr %buf, null
  %cap = select i1 %ok, i64 65536, i64 0
  store ptr %buf, ptr %f0, align 8
  store i64 %cap, ptr %f1, align 8
  store i64 0, ptr %f2, align 8
  store ptr null, ptr %f3, align 8
  store i32 0, ptr %f4, align 4
  store i32 0, ptr %f5, align 4
  ret void
}

define dso_local void @pbrt_pl_arena_reset(ptr %arena) nounwind {
entry:
  %f2 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 4
  store i64 0, ptr %f2, align 8
  %n = load i32, ptr %f4, align 4
  %has_ovf = icmp sgt i32 %n, 0
  br i1 %has_ovf, label %free_ovf, label %done
free_ovf:
  %ovf = load ptr, ptr %f3, align 8
  %ovf_ok = icmp ne ptr %ovf, null
  br i1 %ovf_ok, label %loop, label %clr_n
loop:
  %i = phi i32 [ 0, %free_ovf ], [ %i1, %step ]
  %d = icmp sge i32 %i, %n
  br i1 %d, label %clr_n, label %step
step:
  %i64 = sext i32 %i to i64
  %slot = getelementptr ptr, ptr %ovf, i64 %i64
  %p = load ptr, ptr %slot, align 8
  call void @lml_free(ptr %p)
  %i1 = add i32 %i, 1
  br label %loop
clr_n:
  store i32 0, ptr %f4, align 4
  br label %done
done:
  ret void
}

define dso_local void @pbrt_pl_arena_free(ptr %arena) nounwind {
entry:
  call void @pbrt_pl_arena_reset(ptr %arena)
  %f0 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 3
  %f5 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 5
  %buf = load ptr, ptr %f0, align 8
  %ovf = load ptr, ptr %f3, align 8
  call void @lml_free(ptr %ovf)
  call void @lml_free(ptr %buf)
  store ptr null, ptr %f0, align 8
  store i64 0, ptr %f1, align 8
  store ptr null, ptr %f3, align 8
  store i32 0, ptr %f5, align 4
  ret void
}

define internal i32 @arena_push_ovf(ptr %arena, ptr %p) nounwind {
entry:
  %f3 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 5
  %arr = load ptr, ptr %f3, align 8
  %cnt = load i32, ptr %f4, align 4
  %cap = load i32, ptr %f5, align 4
  %need0 = icmp sge i32 %cnt, %cap
  %no_a = icmp eq ptr %arr, null
  %need = or i1 %need0, %no_a
  br i1 %need, label %grow, label %put
grow:
  %ov = icmp sge i32 %cap, 1073741823
  br i1 %ov, label %fail, label %do_grow
do_grow:
  %z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z, i32 16, i32 %dbl
  %nc64 = zext i32 %ncap to i64
  %nb = shl i64 %nc64, 3
  %narr = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nb)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %fail, label %chk_cp
chk_cp:
  %has_o = icmp ne ptr %arr, null
  %has_c = icmp sgt i32 %cnt, 0
  %do_cp = and i1 %has_o, %has_c
  br i1 %do_cp, label %cp, label %st
cp:
  %c64 = zext i32 %cnt to i64
  %ob = shl i64 %c64, 3
  call void @llvm.memcpy.p0.p0.i64(ptr %narr, ptr %arr, i64 %ob, i1 false)
  br label %st
st:
  call void @lml_free(ptr %arr)
  store ptr %narr, ptr %f3, align 8
  store i32 %ncap, ptr %f5, align 4
  br label %put
put:
  %cur = phi ptr [ %arr, %entry ], [ %narr, %st ]
  %idx64 = sext i32 %cnt to i64
  %slot = getelementptr ptr, ptr %cur, i64 %idx64
  store ptr %p, ptr %slot, align 8
  %cnt1 = add i32 %cnt, 1
  store i32 %cnt1, ptr %f4, align 4
  ret i32 %cnt
fail:
  ret i32 -1
}

; Non-growing allocation: bump-allocates from arena when <= 16 KiB and space remains, else heap overflow.
define internal ptr @arena_alloc_once(ptr %arena, i64 %nbytes) nounwind {
entry:
  %no_ar = icmp eq ptr %arena, null
  br i1 %no_ar, label %heap_only, label %try_bump
heap_only:
  %hp = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nbytes)
  ret ptr %hp
try_bump:
  %small = icmp ule i64 %nbytes, 16384
  br i1 %small, label %chk_fit, label %ovf_alloc
chk_fit:
  %f0 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 2
  %buf = load ptr, ptr %f0, align 8
  %cap = load i64, ptr %f1, align 8
  %used = load i64, ptr %f2, align 8
  %u7 = add i64 %used, 7
  %aligned = and i64 %u7, -8
  %end = add i64 %aligned, %nbytes
  %has_b = icmp ne ptr %buf, null
  %fits = icmp ule i64 %end, %cap
  %ok_b = and i1 %has_b, %fits
  br i1 %ok_b, label %do_bump, label %ovf_alloc
do_bump:
  store i64 %end, ptr %f2, align 8
  %res = getelementptr i8, ptr %buf, i64 %aligned
  ret ptr %res
ovf_alloc:
  %op = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nbytes)
  %oom = icmp eq ptr %op, null
  br i1 %oom, label %ret_null, label %reg_ovf
reg_ovf:
  %oidx = call i32 @arena_push_ovf(ptr %arena, ptr %op)
  %ok_o = icmp sge i32 %oidx, 0
  br i1 %ok_o, label %ret_op, label %fail_ovf
fail_ovf:
  call void @lml_free(ptr %op)
  ret ptr null
ret_op:
  ret ptr %op
ret_null:
  ret ptr null
}

; Growing buffer helper: supports both standalone heap (arena == null) and arena + in-place overflow tracking.
; Uses uninitialized lml_alloc + memcpy (all callers only read [0, old_bytes) and write new elements before advancing count).
define internal ptr @buf_grow(ptr captures(none) %arena, ptr %old_arr, i64 %old_bytes, i64 %new_bytes, ptr captures(none) %ovf_idx_p) nounwind {
entry:
  %no_ar = icmp eq ptr %arena, null
  br i1 %no_ar, label %heap_mode, label %arena_mode
heap_mode:
  %hn = call ptr @lml_alloc(i64 %new_bytes)
  %hoom = icmp eq ptr %hn, null
  br i1 %hoom, label %ret_null, label %h_chk_cp
h_chk_cp:
  %hh_a = icmp ne ptr %old_arr, null
  %hh_b = icmp sgt i64 %old_bytes, 0
  %h_cp = and i1 %hh_a, %hh_b
  br i1 %h_cp, label %h_do_cp, label %h_free
h_do_cp:
  call void @llvm.memcpy.p0.p0.i64(ptr %hn, ptr %old_arr, i64 %old_bytes, i1 false)
  br label %h_free
h_free:
  call void @lml_free(ptr %old_arr)
  ret ptr %hn

arena_mode:
  %oidx = load i32, ptr %ovf_idx_p, align 4
  %not_ovf = icmp slt i32 %oidx, 0
  %small = icmp ule i64 %new_bytes, 16384
  %can_bump = and i1 %not_ovf, %small
  br i1 %can_bump, label %a_chk_fit, label %a_ovf
a_chk_fit:
  %f0 = getelementptr inbounds %struct.PbrtPlArena, ptr %arena, i64 0, i32 0
  %f1 = getelementptr inbounds %struct.PbrtPlArena, ptr %arena, i64 0, i32 1
  %f2 = getelementptr inbounds %struct.PbrtPlArena, ptr %arena, i64 0, i32 2
  %buf = load ptr, ptr %f0, align 8
  %cap = load i64, ptr %f1, align 8
  %used = load i64, ptr %f2, align 8
  %u7 = add i64 %used, 7
  %aligned = and i64 %u7, -8
  %end = add i64 %aligned, %new_bytes
  %has_b = icmp ne ptr %buf, null
  %fits = icmp ule i64 %end, %cap
  %ok_b = and i1 %has_b, %fits
  br i1 %ok_b, label %a_do_bump, label %a_ovf
a_do_bump:
  store i64 %end, ptr %f2, align 8
  %bn = getelementptr inbounds i8, ptr %buf, i64 %aligned
  %bh_a = icmp ne ptr %old_arr, null
  %bh_b = icmp sgt i64 %old_bytes, 0
  %b_cp = and i1 %bh_a, %bh_b
  br i1 %b_cp, label %a_bump_cp, label %a_bump_ret
a_bump_cp:
  call void @llvm.memcpy.p0.p0.i64(ptr %bn, ptr %old_arr, i64 %old_bytes, i1 false)
  br label %a_bump_ret
a_bump_ret:
  ret ptr %bn

a_ovf:
  %on = call ptr @lml_alloc(i64 %new_bytes)
  %ooom = icmp eq ptr %on, null
  br i1 %ooom, label %ret_null, label %o_chk_cp
o_chk_cp:
  %oh_a = icmp ne ptr %old_arr, null
  %oh_b = icmp sgt i64 %old_bytes, 0
  %o_cp = and i1 %oh_a, %oh_b
  br i1 %o_cp, label %o_do_cp, label %o_track
o_do_cp:
  call void @llvm.memcpy.p0.p0.i64(ptr %on, ptr %old_arr, i64 %old_bytes, i1 false)
  br label %o_track
o_track:
  %had_ovf = icmp sge i32 %oidx, 0
  br i1 %had_ovf, label %o_replace, label %o_push
o_replace:
  call void @lml_free(ptr %old_arr)
  %f3 = getelementptr %struct.PbrtPlArena, ptr %arena, i64 0, i32 3
  %oarr = load ptr, ptr %f3, align 8
  %o64 = sext i32 %oidx to i64
  %oslot = getelementptr ptr, ptr %oarr, i64 %o64
  store ptr %on, ptr %oslot, align 8
  ret ptr %on
o_push:
  %nidx = call i32 @arena_push_ovf(ptr %arena, ptr %on)
  %ok_p = icmp sge i32 %nidx, 0
  br i1 %ok_p, label %o_st_idx, label %o_fail
o_st_idx:
  store i32 %nidx, ptr %ovf_idx_p, align 4
  ret ptr %on
o_fail:
  call void @lml_free(ptr %on)
  br label %ret_null
ret_null:
  ret ptr null
}

define dso_local ptr @pbrt_pl_arena_dup(ptr %arena, ptr %s) nounwind {
entry:
  %is_n = icmp eq ptr %s, null
  br i1 %is_n, label %ret_n, label %do_dup
ret_n:
  ret ptr null
do_dup:
  %l32 = call i32 @lml_str_len(ptr %s)
  %l = zext i32 %l32 to i64
  %lp1 = add i64 %l, 1
  %d = call ptr @arena_alloc_once(ptr %arena, i64 %lp1)
  %oom = icmp eq ptr %d, null
  br i1 %oom, label %ret_n, label %cp
cp:
  call void @llvm.memcpy.p0.p0.i64(ptr %d, ptr %s, i64 %l, i1 false)
  %nul = getelementptr i8, ptr %d, i64 %l
  store i8 0, ptr %nul, align 1
  ret ptr %d
}

; ============================================================================
; Lexer Core
; ============================================================================

define dso_local void @pbrt_lex_init(ptr %lex, ptr %buf, i64 %len) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 7
  store ptr %buf, ptr %f0, align 8
  store i64 %len, ptr %f1, align 8
  store i64 0, ptr %f2, align 8
  store i32 0, ptr %f3, align 4
  store i32 0, ptr %f4, align 4
  %sb = call ptr @lml_alloc_zero(i64 4096)
  %sb_ok = icmp ne ptr %sb, null
  %cap0 = select i1 %sb_ok, i32 4096, i32 0
  store ptr %sb, ptr %f5, align 8
  store i32 %cap0, ptr %f6, align 4
  store i32 0, ptr %f7, align 4
  ret void
}

define dso_local void @pbrt_lex_free(ptr %lex) nounwind {
entry:
  %f5 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 5
  %sb = load ptr, ptr %f5, align 8
  call void @lml_free(ptr %sb)
  store ptr null, ptr %f5, align 8
  ret void
}

define internal void @lex_push_char(ptr %lex, i8 %ch) nounwind {
entry:
  %f5 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 7
  %sb = load ptr, ptr %f5, align 8
  %sb_null = icmp eq ptr %sb, null
  br i1 %sb_null, label %done, label %chk_cap
chk_cap:
  %cap = load i32, ptr %f6, align 4
  %len = load i32, ptr %f7, align 4
  %lp2 = add i32 %len, 2
  %need = icmp sge i32 %lp2, %cap
  br i1 %need, label %grow, label %put
grow:
  %cap_ov = icmp sge i32 %cap, 1073741823
  br i1 %cap_ov, label %done, label %do_grow
do_grow:
  %z_cap = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z_cap, i32 4096, i32 %dbl
  %nc64 = sext i32 %ncap to i64
  %nsb = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %nc64)
  %oom = icmp eq ptr %nsb, null
  br i1 %oom, label %done, label %copy_grow
copy_grow:
  %has_len = icmp sgt i32 %len, 0
  br i1 %has_len, label %do_cp, label %st_grow
do_cp:
  %l64 = sext i32 %len to i64
  call void @llvm.memcpy.p0.p0.i64(ptr %nsb, ptr %sb, i64 %l64, i1 false)
  br label %st_grow
st_grow:
  call void @lml_free(ptr %sb)
  store ptr %nsb, ptr %f5, align 8
  store i32 %ncap, ptr %f6, align 4
  br label %put
put:
  %buf = phi ptr [ %sb, %chk_cap ], [ %nsb, %st_grow ]
  %idx = sext i32 %len to i64
  %dst = getelementptr i8, ptr %buf, i64 %idx
  store i8 %ch, ptr %dst, align 1
  %len1 = add i32 %len, 1
  %nul_idx = sext i32 %len1 to i64
  %nulp = getelementptr i8, ptr %buf, i64 %nul_idx
  store i8 0, ptr %nulp, align 1
  store i32 %len1, ptr %f7, align 4
  br label %done
done:
  ret void
}

; Bulk-copy [src, src + slen) into lex->peek_buf with single capacity check + single memcpy.
define internal void @lex_copy_slice(ptr %lex, ptr %src, i64 %slen_in) nounwind {
entry:
  %f5 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 6
  %f7 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 7
  %sb = load ptr, ptr %f5, align 8
  %sb_null = icmp eq ptr %sb, null
  br i1 %sb_null, label %done, label %chk_len
chk_len:
  %too_big = icmp sgt i64 %slen_in, 1073741822
  %slen = select i1 %too_big, i64 1073741822, i64 %slen_in
  %need = add i64 %slen, 1
  %cap = load i32, ptr %f6, align 4
  %cap64 = sext i32 %cap to i64
  %must_grow = icmp sgt i64 %need, %cap64
  br i1 %must_grow, label %grow_loop, label %do_copy
grow_loop:
  %gc0 = phi i64 [ %cap64, %chk_len ], [ %gc_next, %grow_loop ]
  %gc_z = icmp sle i64 %gc0, 0
  %gc_dbl = shl i64 %gc0, 1
  %gc_next = select i1 %gc_z, i64 4096, i64 %gc_dbl
  %gc_ok = icmp sge i64 %gc_next, %need
  %gc_max = icmp sge i64 %gc_next, 1073741824
  %gc_stop = or i1 %gc_ok, %gc_max
  br i1 %gc_stop, label %grow_alloc, label %grow_loop
grow_alloc:
  %nsb = call ptr @pbrt_alloc_zero_with_hugepage_hint(i64 %gc_next)
  %oom = icmp eq ptr %nsb, null
  br i1 %oom, label %done, label %grow_st
grow_st:
  call void @lml_free(ptr %sb)
  store ptr %nsb, ptr %f5, align 8
  %nc32 = trunc i64 %gc_next to i32
  store i32 %nc32, ptr %f6, align 4
  br label %do_copy
do_copy:
  %dst = phi ptr [ %sb, %chk_len ], [ %nsb, %grow_st ]
  %has_b = icmp sgt i64 %slen, 0
  br i1 %has_b, label %cp_bytes, label %st_nul
cp_bytes:
  call void @llvm.memcpy.p0.p0.i64(ptr %dst, ptr %src, i64 %slen, i1 false)
  br label %st_nul
st_nul:
  %nulp = getelementptr i8, ptr %dst, i64 %slen
  store i8 0, ptr %nulp, align 1
  %l32 = trunc i64 %slen to i32
  store i32 %l32, ptr %f7, align 4
  br label %done
done:
  ret void
}

define internal i1 @is_ws(i8 %c) nounwind memory(none) alwaysinline {
entry:
  %a = icmp eq i8 %c, 32  ; ' '
  %b = icmp eq i8 %c, 9   ; '\t'
  %d = icmp eq i8 %c, 10  ; '\n'
  %e = icmp eq i8 %c, 13  ; '\r'
  %ab = or i1 %a, %b
  %de = or i1 %d, %e
  %r = or i1 %ab, %de
  ret i1 %r
}

define internal i1 @is_tok_delim(i8 %c) nounwind memory(none) alwaysinline {
entry:
  %ws = call i1 @is_ws(i8 %c)
  %lb = icmp eq i8 %c, 91 ; '['
  %rb = icmp eq i8 %c, 93 ; ']'
  %q = icmp eq i8 %c, 34  ; '"'
  %h = icmp eq i8 %c, 35  ; '#'
  %s0 = or i1 %ws, %lb
  %s1 = or i1 %rb, %q
  %s01 = or i1 %s0, %s1
  %r = or i1 %s01, %h
  ret i1 %r
}

; Populate peek buffer with next token if has_peek == 0; returns peek_kind
define dso_local i32 @pbrt_lex_peek(ptr %lex) nounwind {
entry:
  %f0 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 5
  %f7 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 7

  %hp = load i32, ptr %f3, align 4
  %already = icmp ne i32 %hp, 0
  br i1 %already, label %ret_cur, label %scan_init

ret_cur:
  %ck = load i32, ptr %f4, align 4
  ret i32 %ck

scan_init:
  %buf = load ptr, ptr %f0, align 8
  %len = load i64, ptr %f1, align 8
  %pos0 = load i64, ptr %f2, align 8
  %sb0 = load ptr, ptr %f5, align 8
  %sb_null = icmp eq ptr %sb0, null
  %buf_null = icmp eq ptr %buf, null
  %bad_s = or i1 %sb_null, %buf_null
  br i1 %bad_s, label %ret_eof_init, label %scan_ready
ret_eof_init:
  store i32 1, ptr %f3, align 4
  store i32 0, ptr %f4, align 4
  ret i32 0
scan_ready:
  br label %skip_loop

skip_loop:
  %pos = phi i64 [ %pos0, %scan_ready ], [ %pos_ws, %skip_ws ], [ %pos_cm, %cm_done ]
  %eof = icmp sge i64 %pos, %len
  br i1 %eof, label %ret_eof, label %chk_ch

chk_ch:
  %cp = getelementptr i8, ptr %buf, i64 %pos
  %ch = load i8, ptr %cp, align 1
  %ws = call i1 @is_ws(i8 %ch)
  br i1 %ws, label %skip_ws, label %chk_hash

skip_ws:
  %pos_ws = add i64 %pos, 1
  br label %skip_loop

chk_hash:
  %is_hash = icmp eq i8 %ch, 35 ; '#'
  br i1 %is_hash, label %skip_comment, label %got_tok

skip_comment:
  %cpos = phi i64 [ %pos, %chk_hash ], [ %cpos1, %cm_step ]
  %ceof = icmp sge i64 %cpos, %len
  br i1 %ceof, label %cm_done, label %cm_step
cm_step:
  %cmp = getelementptr i8, ptr %buf, i64 %cpos
  %cmc = load i8, ptr %cmp, align 1
  %cpos1 = add i64 %cpos, 1
  %is_nl = icmp eq i8 %cmc, 10
  br i1 %is_nl, label %cm_done, label %skip_comment
cm_done:
  %pos_cm = phi i64 [ %cpos, %skip_comment ], [ %cpos1, %cm_step ]
  br label %skip_loop

ret_eof:
  store i8 0, ptr %sb0, align 1
  store i32 0, ptr %f7, align 4
  store i64 %pos, ptr %f2, align 8
  store i32 1, ptr %f3, align 4
  store i32 0, ptr %f4, align 4
  ret i32 0

got_tok:
  %is_lb = icmp eq i8 %ch, 91 ; '['
  br i1 %is_lb, label %tok_lb, label %chk_rb
tok_lb:
  store i8 0, ptr %sb0, align 1
  store i32 0, ptr %f7, align 4
  %plb = add i64 %pos, 1
  store i64 %plb, ptr %f2, align 8
  store i32 1, ptr %f3, align 4
  store i32 3, ptr %f4, align 4
  ret i32 3

chk_rb:
  %is_rb = icmp eq i8 %ch, 93 ; ']'
  br i1 %is_rb, label %tok_rb, label %chk_str
tok_rb:
  store i8 0, ptr %sb0, align 1
  store i32 0, ptr %f7, align 4
  %prb = add i64 %pos, 1
  store i64 %prb, ptr %f2, align 8
  store i32 1, ptr %f3, align 4
  store i32 4, ptr %f4, align 4
  ret i32 4

chk_str:
  %is_q = icmp eq i8 %ch, 34 ; '"'
  br i1 %is_q, label %tok_str_init, label %tok_ident

; Fast bulk-scan quoted string; falls back to escape loop only if '\\' is encountered
tok_str_init:
  %sp0 = add i64 %pos, 1
  br label %str_fast_loop
str_fast_loop:
  %sf = phi i64 [ %sp0, %tok_str_init ], [ %sf1, %str_fast_step ]
  %sf_eof = icmp sge i64 %sf, %len
  br i1 %sf_eof, label %str_fast_eof, label %str_fast_chk
str_fast_chk:
  %sfp = getelementptr i8, ptr %buf, i64 %sf
  %sfc = load i8, ptr %sfp, align 1
  %sf_end = icmp eq i8 %sfc, 34
  br i1 %sf_end, label %str_fast_close, label %str_fast_bs
str_fast_bs:
  %sf_is_bs = icmp eq i8 %sfc, 92 ; '\\'
  br i1 %sf_is_bs, label %str_esc_entry, label %str_fast_step
str_fast_step:
  %sf1 = add i64 %sf, 1
  br label %str_fast_loop

str_fast_close:
  %slen_c = sub i64 %sf, %sp0
  %src_c = getelementptr i8, ptr %buf, i64 %sp0
  call void @lex_copy_slice(ptr %lex, ptr %src_c, i64 %slen_c)
  %sf_fin_c = add i64 %sf, 1
  store i64 %sf_fin_c, ptr %f2, align 8
  store i32 1, ptr %f3, align 4
  store i32 2, ptr %f4, align 4
  ret i32 2

str_fast_eof:
  %slen_e = sub i64 %sf, %sp0
  %src_e = getelementptr i8, ptr %buf, i64 %sp0
  call void @lex_copy_slice(ptr %lex, ptr %src_e, i64 %slen_e)
  store i64 %sf, ptr %f2, align 8
  store i32 1, ptr %f3, align 4
  store i32 2, ptr %f4, align 4
  ret i32 2

str_esc_entry:
  %slen_pre = sub i64 %sf, %sp0
  %src_pre = getelementptr i8, ptr %buf, i64 %sp0
  call void @lex_copy_slice(ptr %lex, ptr %src_pre, i64 %slen_pre)
  br label %str_loop

str_loop:
  %sp = phi i64 [ %sf, %str_esc_entry ], [ %sp_n, %str_push ]
  %seof = icmp sge i64 %sp, %len
  br i1 %seof, label %str_done, label %str_chk
str_chk:
  %scp = getelementptr i8, ptr %buf, i64 %sp
  %sc = load i8, ptr %scp, align 1
  %end_q = icmp eq i8 %sc, 34
  br i1 %end_q, label %str_close, label %str_esc
str_esc:
  %is_bs = icmp eq i8 %sc, 92 ; '\\'
  %sp_p1 = add i64 %sp, 1
  %has_nx = icmp slt i64 %sp_p1, %len
  %do_esc = and i1 %is_bs, %has_nx
  br i1 %do_esc, label %str_do_esc, label %str_push
str_do_esc:
  %ecp = getelementptr i8, ptr %buf, i64 %sp_p1
  %ec_raw = load i8, ptr %ecp, align 1
  %sp_p2 = add i64 %sp, 2
  switch i8 %ec_raw, label %str_push [
    i8 98,  label %esc_b ; 'b' -> '\b' (8)
    i8 102, label %esc_f ; 'f' -> '\f' (12)
    i8 110, label %esc_n ; 'n' -> '\n' (10)
    i8 114, label %esc_r ; 'r' -> '\r' (13)
    i8 116, label %esc_t ; 't' -> '\t' (9)
  ]
esc_b:
  br label %str_push
esc_f:
  br label %str_push
esc_n:
  br label %str_push
esc_r:
  br label %str_push
esc_t:
  br label %str_push
str_push:
  %out_c = phi i8 [ %sc, %str_esc ], [ %ec_raw, %str_do_esc ], [ 8, %esc_b ], [ 12, %esc_f ], [ 10, %esc_n ], [ 13, %esc_r ], [ 9, %esc_t ]
  %sp_n = phi i64 [ %sp_p1, %str_esc ], [ %sp_p2, %str_do_esc ], [ %sp_p2, %esc_b ], [ %sp_p2, %esc_f ], [ %sp_p2, %esc_n ], [ %sp_p2, %esc_r ], [ %sp_p2, %esc_t ]
  call void @lex_push_char(ptr %lex, i8 %out_c)
  br label %str_loop
str_close:
  %sp_end = add i64 %sp, 1
  br label %str_done
str_done:
  %sp_fin = phi i64 [ %sp, %str_loop ], [ %sp_end, %str_close ]
  store i64 %sp_fin, ptr %f2, align 8
  store i32 1, ptr %f3, align 4
  store i32 2, ptr %f4, align 4
  ret i32 2

; Fast bulk-scan identifier/number token
tok_ident:
  %ip0 = add i64 %pos, 1
  br label %id_loop
id_loop:
  %ip = phi i64 [ %ip0, %tok_ident ], [ %ip1, %id_step ]
  %ieof = icmp sge i64 %ip, %len
  br i1 %ieof, label %id_done, label %id_chk
id_chk:
  %icp = getelementptr i8, ptr %buf, i64 %ip
  %ic = load i8, ptr %icp, align 1
  %stop = call i1 @is_tok_delim(i8 %ic)
  br i1 %stop, label %id_done, label %id_step
id_step:
  %ip1 = add i64 %ip, 1
  br label %id_loop
id_done:
  %ilen = sub i64 %ip, %pos
  %isrc = getelementptr i8, ptr %buf, i64 %pos
  call void @lex_copy_slice(ptr %lex, ptr %isrc, i64 %ilen)
  store i64 %ip, ptr %f2, align 8
  store i32 1, ptr %f3, align 4
  store i32 1, ptr %f4, align 4
  ret i32 1
}

define dso_local ptr @pbrt_lex_str(ptr %lex) nounwind memory(read) {
entry:
  %f5 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 5
  %sb = load ptr, ptr %f5, align 8
  ret ptr %sb
}

define dso_local void @pbrt_lex_consume(ptr %lex) nounwind {
entry:
  %f3 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 3
  store i32 0, ptr %f3, align 4
  ret void
}

; Keep existing acceptance of non-decimal spellings while rounding every
; decimal token (both scalar and array forms) at the renderer precision.
define internal i32 @parse_scene_number(ptr %s, ptr %end, ptr %out) nounwind {
entry:
  %n = call i32 @lml_str_len(ptr %s)
  %len = zext i32 %n to i64
  %parsed = call i32 @pbrt_parse_number_f32(ptr %s, i64 %len, i1 false, ptr %out)
  %ok = icmp ne i32 %parsed, 0
  br i1 %ok, label %success, label %other

success:
  %need_end = icmp ne ptr %end, null
  br i1 %need_end, label %save_end, label %done

save_end:
  %last = getelementptr i8, ptr %s, i64 %len
  store ptr %last, ptr %end, align 8
  br label %done

done:
  ret i32 1

other:
  %legacy = call i32 @lml_parse_f32(ptr %s, ptr %end, ptr %out)
  ret i32 %legacy
}

; Single-pass Clinger path for up to 15 significant digits and |exp| <= 22.
; Revisit potential binary32 midpoints to prevent double rounding.
; Returns { new_pos, float_val, ok (1=parsed full token, 0=invalid) }.
define internal { i64, float, i32 } @lex_parse_f32_fast(ptr captures(none) %buf, i64 %len, i64 %p0, ptr captures(none) %dv_a, ptr captures(none) %end_p) nounwind alwaysinline {
entry:
  %c0p = getelementptr inbounds i8, ptr %buf, i64 %p0
  %c0 = load i8, ptr %c0p, align 1
  %is_neg = icmp eq i8 %c0, 45 ; '-'
  %is_pos = icmp eq i8 %c0, 43 ; '+'
  %has_sign = or i1 %is_neg, %is_pos
  %p_s0 = add nuw nsw i64 %p0, 1
  %p_int0 = select i1 %has_sign, i64 %p_s0, i64 %p0
  br label %int_loop

int_loop:
  %pi = phi i64 [ %p_int0, %entry ], [ %pi_n, %int_dig ]
  %mi = phi i64 [ 0, %entry ], [ %mi_n, %int_dig ]
  %si = phi i32 [ 0, %entry ], [ %si_n, %int_dig ]
  %hi = phi i1 [ false, %entry ], [ true, %int_dig ]
  %oi = phi i1 [ false, %entry ], [ %oi_n, %int_dig ]
  %ieof = icmp sge i64 %pi, %len
  br i1 %ieof, label %after_frac, label %int_chk

int_chk:
  %icp = getelementptr inbounds i8, ptr %buf, i64 %pi
  %ic = load i8, ptr %icp, align 1
  %id = sub i8 %ic, 48
  %is_id = icmp ult i8 %id, 10
  br i1 %is_id, label %int_dig, label %chk_dot

int_dig:
  %id64 = zext i8 %id to i64
  %mi_z = icmp eq i64 %mi, 0
  %si_ok = icmp slt i32 %si, 15
  %id_nz = icmp ne i8 %id, 0
  %mi10 = mul nuw i64 %mi, 10
  %mi_add = add nuw i64 %mi10, %id64
  %mi_n = select i1 %si_ok, i64 %mi_add, i64 %mi
  %si_inc = add nuw nsw i32 %si, 1
  %si_z = select i1 %id_nz, i32 1, i32 0
  %si_nz = select i1 %si_ok, i32 %si_inc, i32 %si
  %si_n = select i1 %mi_z, i32 %si_z, i32 %si_nz
  %oi_ov = xor i1 %si_ok, true
  %oi_n = or i1 %oi, %oi_ov
  %pi_n = add nuw nsw i64 %pi, 1
  br label %int_loop

chk_dot:
  %is_dot = icmp eq i8 %ic, 46 ; '.'
  br i1 %is_dot, label %frac_init, label %after_frac

frac_init:
  %pf0 = add nuw nsw i64 %pi, 1
  br label %frac_loop

frac_loop:
  %pf = phi i64 [ %pf0, %frac_init ], [ %pf_n, %frac_dig ]
  %mf = phi i64 [ %mi, %frac_init ], [ %mf_n, %frac_dig ]
  %sf = phi i32 [ %si, %frac_init ], [ %sf_n, %frac_dig ]
  %ef = phi i32 [ 0, %frac_init ], [ %ef_n, %frac_dig ]
  %hf = phi i1 [ %hi, %frac_init ], [ true, %frac_dig ]
  %of = phi i1 [ %oi, %frac_init ], [ %of_n, %frac_dig ]
  %feof = icmp sge i64 %pf, %len
  br i1 %feof, label %after_frac, label %frac_chk

frac_chk:
  %fcp = getelementptr inbounds i8, ptr %buf, i64 %pf
  %fc = load i8, ptr %fcp, align 1
  %fd = sub i8 %fc, 48
  %is_fd = icmp ult i8 %fd, 10
  br i1 %is_fd, label %frac_dig, label %after_frac

frac_dig:
  %fd64 = zext i8 %fd to i64
  %mf_z = icmp eq i64 %mf, 0
  %sf_ok = icmp slt i32 %sf, 15
  %fd_nz = icmp ne i8 %fd, 0
  %mf10 = mul nuw i64 %mf, 10
  %mf_add = add nuw i64 %mf10, %fd64
  %mf_n = select i1 %sf_ok, i64 %mf_add, i64 %mf
  %sf_inc = add nuw nsw i32 %sf, 1
  %sf_z = select i1 %fd_nz, i32 1, i32 0
  %sf_nz = select i1 %sf_ok, i32 %sf_inc, i32 %sf
  %sf_n = select i1 %mf_z, i32 %sf_z, i32 %sf_nz
  %ef_dec = sub nsw i32 %ef, 1
  %ef_lo = icmp slt i32 %ef_dec, -1000000
  %ef_cl = select i1 %ef_lo, i32 -1000000, i32 %ef_dec
  %ef_n = select i1 %sf_ok, i32 %ef_cl, i32 %ef
  %of_ov0 = xor i1 %sf_ok, true
  %of_ov = or i1 %of_ov0, %ef_lo
  %of_n = or i1 %of, %of_ov
  %pf_n = add nuw nsw i64 %pf, 1
  br label %frac_loop

after_frac:
  %p1 = phi i64 [ %pi, %int_loop ], [ %pi, %chk_dot ], [ %pf, %frac_loop ], [ %pf, %frac_chk ]
  %m1 = phi i64 [ %mi, %int_loop ], [ %mi, %chk_dot ], [ %mf, %frac_loop ], [ %mf, %frac_chk ]
  %e1 = phi i32 [ 0, %int_loop ], [ 0, %chk_dot ], [ %ef, %frac_loop ], [ %ef, %frac_chk ]
  %hd = phi i1 [ %hi, %int_loop ], [ %hi, %chk_dot ], [ %hf, %frac_loop ], [ %hf, %frac_chk ]
  %ov1 = phi i1 [ %oi, %int_loop ], [ %oi, %chk_dot ], [ %of, %frac_loop ], [ %of, %frac_chk ]
  br i1 %hd, label %chk_exp_eof, label %fb_scan

chk_exp_eof:
  %e_eof = icmp sge i64 %p1, %len
  br i1 %e_eof, label %convert, label %chk_exp_ch

chk_exp_ch:
  %ecp = getelementptr inbounds i8, ptr %buf, i64 %p1
  %ec = load i8, ptr %ecp, align 1
  %is_el = icmp eq i8 %ec, 101 ; 'e'
  %is_eu = icmp eq i8 %ec, 69  ; 'E'
  %has_e = or i1 %is_el, %is_eu
  br i1 %has_e, label %exp_sign, label %chk_delim

exp_sign:
  %pe0 = add nuw nsw i64 %p1, 1
  %pe_eof = icmp sge i64 %pe0, %len
  br i1 %pe_eof, label %fb_parse, label %exp_sign_ld
exp_sign_ld:
  %esp = getelementptr inbounds i8, ptr %buf, i64 %pe0
  %esc = load i8, ptr %esp, align 1
  %eneg = icmp eq i8 %esc, 45
  %epos = icmp eq i8 %esc, 43
  %ehas_s = or i1 %eneg, %epos
  %pe1 = add nuw nsw i64 %pe0, 1
  %pe_d0 = select i1 %ehas_s, i64 %pe1, i64 %pe0
  br label %exp_loop

exp_loop:
  %pe = phi i64 [ %pe_d0, %exp_sign_ld ], [ %pe_n, %exp_dig ]
  %ev = phi i32 [ 0, %exp_sign_ld ], [ %ev_n, %exp_dig ]
  %ehd = phi i1 [ false, %exp_sign_ld ], [ true, %exp_dig ]
  %eov = phi i1 [ false, %exp_sign_ld ], [ %eov_n, %exp_dig ]
  %eeof = icmp sge i64 %pe, %len
  br i1 %eeof, label %exp_done, label %exp_chk
exp_chk:
  %edp = getelementptr inbounds i8, ptr %buf, i64 %pe
  %edc = load i8, ptr %edp, align 1
  %ed = sub i8 %edc, 48
  %is_ed = icmp ult i8 %ed, 10
  br i1 %is_ed, label %exp_dig, label %exp_done
exp_dig:
  %ed32 = zext i8 %ed to i32
  %ev_sm = icmp slt i32 %ev, 1000
  %ev10 = mul nsw i32 %ev, 10
  %ev_add = add nsw i32 %ev10, %ed32
  %ev_n = select i1 %ev_sm, i32 %ev_add, i32 1000
  %eov_hi = xor i1 %ev_sm, true
  %eov_n = or i1 %eov, %eov_hi
  %pe_n = add nuw nsw i64 %pe, 1
  br label %exp_loop

exp_done:
  br i1 %ehd, label %exp_comb, label %fb_scan
exp_comb:
  %ev_neg = sub nsw i32 0, %ev
  %ev_s = select i1 %eneg, i32 %ev_neg, i32 %ev
  %e_tot = add nsw i32 %e1, %ev_s
  %ov_tot = or i1 %ov1, %eov
  br label %chk_delim_after_exp

chk_delim_after_exp:
  %pe_eof2 = icmp sge i64 %pe, %len
  br i1 %pe_eof2, label %convert, label %chk_delim_e_ch
chk_delim_e_ch:
  %edlp = getelementptr inbounds i8, ptr %buf, i64 %pe
  %edlc = load i8, ptr %edlp, align 1
  %edl_ok = call i1 @is_tok_delim(i8 %edlc)
  br i1 %edl_ok, label %convert, label %fb_scan

chk_delim:
  %dl_ok = call i1 @is_tok_delim(i8 %ec)
  br i1 %dl_ok, label %convert, label %fb_scan

convert:
  %p_fin = phi i64 [ %p1, %chk_exp_eof ], [ %p1, %chk_delim ], [ %pe, %chk_delim_after_exp ], [ %pe, %chk_delim_e_ch ]
  %e_fin = phi i32 [ %e1, %chk_exp_eof ], [ %e1, %chk_delim ], [ %e_tot, %chk_delim_after_exp ], [ %e_tot, %chk_delim_e_ch ]
  %ov_fin = phi i1 [ %ov1, %chk_exp_eof ], [ %ov1, %chk_delim ], [ %ov_tot, %chk_delim_after_exp ], [ %ov_tot, %chk_delim_e_ch ]
  %m_is0 = icmp eq i64 %m1, 0
  br i1 %m_is0, label %ret_zero_signed, label %chk_clinger

ret_zero_signed:
  %fz = select i1 %is_neg, float -0.0, float 0.0
  %rz0 = insertvalue { i64, float, i32 } poison, i64 %p_fin, 0
  %rz1 = insertvalue { i64, float, i32 } %rz0, float %fz, 1
  %rz2 = insertvalue { i64, float, i32 } %rz1, i32 1, 2
  ret { i64, float, i32 } %rz2

chk_clinger:
  %not_ov = xor i1 %ov_fin, true
  %e_ge = icmp sge i32 %e_fin, -22
  %e_le = icmp sle i32 %e_fin, 22
  %e_rng = and i1 %e_ge, %e_le
  %can_cl = and i1 %not_ov, %e_rng
  %cl_lik = call i1 @llvm.expect.i1(i1 %can_cl, i1 true)
  br i1 %cl_lik, label %clinger_do, label %fb_parse

clinger_do:
  %md = uitofp i64 %m1 to double
  %e_pos = icmp sge i32 %e_fin, 0
  br i1 %e_pos, label %cl_mul, label %cl_div
cl_mul:
  %ei_p = zext i32 %e_fin to i64
  %tp_p = getelementptr inbounds [23 x double], ptr @g_pow10_d, i64 0, i64 %ei_p
  %sc_p = load double, ptr %tp_p, align 8
  %dv_p = fmul double %md, %sc_p
  br label %cl_fin
cl_div:
  %ne_fin = sub nsw i32 0, %e_fin
  %ei_n = zext i32 %ne_fin to i64
  %tp_n = getelementptr inbounds [23 x double], ptr @g_pow10_d, i64 0, i64 %ei_n
  %sc_n = load double, ptr %tp_n, align 8
  %dv_n = fdiv double %md, %sc_n
  br label %cl_fin
cl_fin:
  %dv0 = phi double [ %dv_p, %cl_mul ], [ %dv_n, %cl_div ]
  %dv_bits = bitcast double %dv0 to i64
  %dv_low = and i64 %dv_bits, 536870911
  %midpoint = icmp eq i64 %dv_low, 268435456
  br i1 %midpoint, label %fb_parse, label %cl_return

cl_return:
  %dv_neg = fneg double %dv0
  %dv_s = select i1 %is_neg, double %dv_neg, double %dv0
  %fv_c = fptrunc double %dv_s to float
  %rc0 = insertvalue { i64, float, i32 } poison, i64 %p_fin, 0
  %rc1 = insertvalue { i64, float, i32 } %rc0, float %fv_c, 1
  %rc2 = insertvalue { i64, float, i32 } %rc1, i32 1, 2
  ret { i64, float, i32 } %rc2

fb_scan:
  %ps_init = phi i64 [ %p1, %after_frac ], [ %p1, %chk_delim ], [ %pe, %exp_done ], [ %pe, %chk_delim_e_ch ]
  br label %fb_scan_loop
fb_scan_loop:
  %ps = phi i64 [ %ps_init, %fb_scan ], [ %ps_n, %fb_scan_step ]
  %pse = icmp sge i64 %ps, %len
  br i1 %pse, label %fb_parse, label %fb_scan_chk
fb_scan_chk:
  %psp = getelementptr inbounds i8, ptr %buf, i64 %ps
  %psc = load i8, ptr %psp, align 1
  %pstop = call i1 @is_tok_delim(i8 %psc)
  br i1 %pstop, label %fb_parse, label %fb_scan_step
fb_scan_step:
  %ps_n = add nuw nsw i64 %ps, 1
  br label %fb_scan_loop

fb_parse:
  %p_fb = phi i64 [ %pe0, %exp_sign ], [ %p_fin, %chk_clinger ], [ %p_fin, %cl_fin ], [ %ps, %fb_scan_loop ], [ %ps, %fb_scan_chk ]
  %ft_ptr = getelementptr inbounds i8, ptr %buf, i64 %p0
  %ft_len = sub nsw i64 %p_fb, %p0
  %exact = call i32 @pbrt_parse_number_f32(ptr %ft_ptr, i64 %ft_len, i1 false, ptr %dv_a)
  %exact_ok = icmp ne i32 %exact, 0
  br i1 %exact_ok, label %fb_exact, label %fb_other

fb_exact:
  %value = load float, ptr %dv_a, align 4
  %ex0 = insertvalue { i64, float, i32 } poison, i64 %p_fb, 0
  %ex1 = insertvalue { i64, float, i32 } %ex0, float %value, 1
  %ex2 = insertvalue { i64, float, i32 } %ex1, i32 1, 2
  ret { i64, float, i32 } %ex2

fb_other:
  %ft_end = getelementptr inbounds i8, ptr %buf, i64 %p_fb
  store double 0.0, ptr %dv_a, align 8
  store ptr null, ptr %end_p, align 8
  %fok = call i32 @lml_parse_f64_slice(ptr %ft_ptr, i64 %ft_len, ptr %end_p, ptr %dv_a)
  %fok_b = icmp ne i32 %fok, 0
  br i1 %fok_b, label %fb_chk_end, label %fb_fail
fb_chk_end:
  %fep_out = load ptr, ptr %end_p, align 8
  %f_full = icmp eq ptr %fep_out, %ft_end
  br i1 %f_full, label %fb_ok, label %fb_fail
fb_ok:
  %fdv = load double, ptr %dv_a, align 8
  %ffv = fptrunc double %fdv to float
  %rf0 = insertvalue { i64, float, i32 } poison, i64 %p_fb, 0
  %rf1 = insertvalue { i64, float, i32 } %rf0, float %ffv, 1
  %rf2 = insertvalue { i64, float, i32 } %rf1, i32 1, 2
  ret { i64, float, i32 } %rf2
fb_fail:
  %rb0 = insertvalue { i64, float, i32 } poison, i64 %p_fb, 0
  %rb1 = insertvalue { i64, float, i32 } %rb0, float 0.0, 1
  %rb2 = insertvalue { i64, float, i32 } %rb1, i32 0, 2
  ret { i64, float, i32 } %rb2
}

; Single-pass inline ASCII integer parser (falls back to lml_parse_i64_slice on > 18 digits or non-decimal tokens).
; Returns { new_pos, i32_val, ok (1=parsed full token, 0=invalid) }.
define internal { i64, i32, i32 } @lex_parse_i32_fast(ptr captures(none) %buf, i64 %len, i64 %p0, ptr captures(none) %iv_a, ptr captures(none) %end_p) nounwind alwaysinline {
entry:
  %c0p = getelementptr inbounds i8, ptr %buf, i64 %p0
  %c0 = load i8, ptr %c0p, align 1
  %is_neg = icmp eq i8 %c0, 45
  %is_pos = icmp eq i8 %c0, 43
  %has_sign = or i1 %is_neg, %is_pos
  %p_s0 = add nuw nsw i64 %p0, 1
  %p_d0 = select i1 %has_sign, i64 %p_s0, i64 %p0
  br label %d_loop

d_loop:
  %pi = phi i64 [ %p_d0, %entry ], [ %pi_n, %d_step ]
  %acc = phi i64 [ 0, %entry ], [ %acc_n, %d_step ]
  %nd = phi i32 [ 0, %entry ], [ %nd_n, %d_step ]
  %ov = phi i1 [ false, %entry ], [ %ov_n, %d_step ]
  %eof = icmp sge i64 %pi, %len
  br i1 %eof, label %d_end, label %d_chk
d_chk:
  %cp = getelementptr inbounds i8, ptr %buf, i64 %pi
  %ch = load i8, ptr %cp, align 1
  %dig = sub i8 %ch, 48
  %is_dig = icmp ult i8 %dig, 10
  br i1 %is_dig, label %d_step, label %d_delim
d_step:
  %d64 = zext i8 %dig to i64
  %nd_ok = icmp slt i32 %nd, 18
  %a10 = mul nuw i64 %acc, 10
  %a_add = add nuw i64 %a10, %d64
  %acc_n = select i1 %nd_ok, i64 %a_add, i64 %acc
  %nd_n = add nuw nsw i32 %nd, 1
  %ov_cur = xor i1 %nd_ok, true
  %ov_n = or i1 %ov, %ov_cur
  %pi_n = add nuw nsw i64 %pi, 1
  br label %d_loop

d_delim:
  %is_dl = call i1 @is_tok_delim(i8 %ch)
  br i1 %is_dl, label %d_end, label %fb_scan

d_end:
  %has_d = icmp sgt i32 %nd, 0
  %not_ov = xor i1 %ov, true
  %fast_ok = and i1 %has_d, %not_ov
  %fast_lik = call i1 @llvm.expect.i1(i1 %fast_ok, i1 true)
  br i1 %fast_lik, label %fast_ret, label %fb_parse

fast_ret:
  %neg_a = sub i64 0, %acc
  %v64 = select i1 %is_neg, i64 %neg_a, i64 %acc
  %ge_min = icmp sge i64 %v64, -2147483648
  %le_max = icmp sle i64 %v64, 2147483647
  %in_rng = and i1 %ge_min, %le_max
  br i1 %in_rng, label %fast_in_rng, label %fast_oor
fast_in_rng:
  %v32 = trunc i64 %v64 to i32
  %r0 = insertvalue { i64, i32, i32 } undef, i64 %pi, 0
  %r1 = insertvalue { i64, i32, i32 } %r0, i32 %v32, 1
  %r2 = insertvalue { i64, i32, i32 } %r1, i32 1, 2
  ret { i64, i32, i32 } %r2
fast_oor:
  %roor0 = insertvalue { i64, i32, i32 } undef, i64 %pi, 0
  %roor1 = insertvalue { i64, i32, i32 } %roor0, i32 0, 1
  %roor2 = insertvalue { i64, i32, i32 } %roor1, i32 0, 2
  ret { i64, i32, i32 } %roor2

fb_scan:
  %ps = phi i64 [ %pi, %d_delim ], [ %ps_n, %fb_step ]
  %pse = icmp sge i64 %ps, %len
  br i1 %pse, label %fb_parse, label %fb_chk
fb_chk:
  %psp = getelementptr inbounds i8, ptr %buf, i64 %ps
  %psc = load i8, ptr %psp, align 1
  %pstop = call i1 @is_tok_delim(i8 %psc)
  br i1 %pstop, label %fb_parse, label %fb_step
fb_step:
  %ps_n = add nuw nsw i64 %ps, 1
  br label %fb_scan

fb_parse:
  %p_fb = phi i64 [ %pi, %d_end ], [ %ps, %fb_scan ], [ %ps, %fb_chk ]
  %it_ptr = getelementptr inbounds i8, ptr %buf, i64 %p0
  %it_len = sub nsw i64 %p_fb, %p0
  %it_end = getelementptr inbounds i8, ptr %buf, i64 %p_fb
  store i64 0, ptr %iv_a, align 8
  store ptr null, ptr %end_p, align 8
  %iok = call i32 @lml_parse_i64_slice(ptr %it_ptr, i64 %it_len, ptr %end_p, ptr %iv_a)
  %iok_b = icmp ne i32 %iok, 0
  br i1 %iok_b, label %fb_chk_end, label %fb_fail
fb_chk_end:
  %iep_out = load ptr, ptr %end_p, align 8
  %i_full = icmp eq ptr %iep_out, %it_end
  br i1 %i_full, label %fb_ok, label %fb_fail
fb_ok:
  %idv = load i64, ptr %iv_a, align 8
  %fb_ge = icmp sge i64 %idv, -2147483648
  %fb_le = icmp sle i64 %idv, 2147483647
  %fb_rng = and i1 %fb_ge, %fb_le
  br i1 %fb_rng, label %fb_in_rng, label %fb_fail
fb_in_rng:
  %iiv = trunc i64 %idv to i32
  %ro0 = insertvalue { i64, i32, i32 } undef, i64 %p_fb, 0
  %ro1 = insertvalue { i64, i32, i32 } %ro0, i32 %iiv, 1
  %ro2 = insertvalue { i64, i32, i32 } %ro1, i32 1, 2
  ret { i64, i32, i32 } %ro2
fb_fail:
  %rb0 = insertvalue { i64, i32, i32 } undef, i64 %p_fb, 0
  %rb1 = insertvalue { i64, i32, i32 } %rb0, i32 0, 1
  %rb2 = insertvalue { i64, i32, i32 } %rb1, i32 0, 2
  ret { i64, i32, i32 } %rb2
}

; Fast zero-copy float reader (parses directly from source buffer when has_peek == 0)
define dso_local float @pbrt_lex_next_f32(ptr captures(none) %lex) nounwind {
entry:
  %val = alloca float, align 4
  %dv = alloca double, align 8
  %ep_a = alloca ptr, align 8
  store float 0.0, ptr %val, align 4
  store double 0.0, ptr %dv, align 8
  %f0 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 0
  %f1 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 1
  %f2 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  %f3 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 3
  %hp = load i32, ptr %f3, align 4
  %has_p = icmp ne i32 %hp, 0
  br i1 %has_p, label %slow, label %fast_init

fast_init:
  %buf = load ptr, ptr %f0, align 8
  %len = load i64, ptr %f1, align 8
  %pos0 = load i64, ptr %f2, align 8
  %buf_n = icmp eq ptr %buf, null
  br i1 %buf_n, label %ret_zero, label %f_skip

f_skip:
  %p = phi i64 [ %pos0, %fast_init ], [ %p_ws, %f_ws ], [ %p_cm, %f_cm_done ]
  %eof = icmp sge i64 %p, %len
  br i1 %eof, label %f_eof, label %f_ch
f_ch:
  %cp = getelementptr i8, ptr %buf, i64 %p
  %ch = load i8, ptr %cp, align 1
  %ws = call i1 @is_ws(i8 %ch)
  br i1 %ws, label %f_ws, label %f_hash
f_ws:
  %p_ws = add i64 %p, 1
  br label %f_skip
f_hash:
  %is_h = icmp eq i8 %ch, 35
  br i1 %is_h, label %f_cm, label %f_tok
f_cm:
  %cpos = phi i64 [ %p, %f_hash ], [ %cpos1, %f_cm_step ]
  %ceof = icmp sge i64 %cpos, %len
  br i1 %ceof, label %f_cm_done, label %f_cm_step
f_cm_step:
  %cmp = getelementptr i8, ptr %buf, i64 %cpos
  %cmc = load i8, ptr %cmp, align 1
  %cpos1 = add i64 %cpos, 1
  %is_nl = icmp eq i8 %cmc, 10
  br i1 %is_nl, label %f_cm_done, label %f_cm
f_cm_done:
  %p_cm = phi i64 [ %cpos, %f_cm ], [ %cpos1, %f_cm_step ]
  br label %f_skip

f_eof:
  store i64 %p, ptr %f2, align 8
  ret float 0.0

f_tok:
  %is_lb = icmp eq i8 %ch, 91
  %is_rb = icmp eq i8 %ch, 93
  %is_q = icmp eq i8 %ch, 34
  %sp0 = or i1 %is_lb, %is_rb
  %sp_tok = or i1 %sp0, %is_q
  br i1 %sp_tok, label %f_fallback, label %f_scan_init
f_fallback:
  store i64 %p, ptr %f2, align 8
  br label %slow

f_scan_init:
  %fr = call { i64, float, i32 } @lex_parse_f32_fast(ptr %buf, i64 %len, i64 %p, ptr %dv, ptr %ep_a)
  %ep = extractvalue { i64, float, i32 } %fr, 0
  %fv_r = extractvalue { i64, float, i32 } %fr, 1
  %fok_r = extractvalue { i64, float, i32 } %fr, 2
  store i64 %ep, ptr %f2, align 8
  %good = icmp ne i32 %fok_r, 0
  %fout = select i1 %good, float %fv_r, float 0.0
  ret float %fout

ret_zero:
  ret float 0.0

slow:
  %k = call i32 @pbrt_lex_peek(ptr %lex)
  %s = call ptr @pbrt_lex_str(ptr %lex)
  %ok = call i32 @parse_scene_number(ptr %s, ptr null, ptr %val)
  call void @pbrt_lex_consume(ptr %lex)
  %v = load float, ptr %val, align 4
  ret float %v
}

; ============================================================================
; Parameter List Parsing & Typed Getters
; ============================================================================

; O(1) first-char dispatch for type classification (all 16 PBRT parameter types)
define internal i32 @classify_type(ptr %tstr) nounwind memory(read) {
entry:
  %c0 = load i8, ptr %tstr, align 1
  switch i8 %c0, label %r0 [
    i8 102, label %c_f ; 'f': float
    i8 112, label %c_p ; 'p': point3, point, point2
    i8 105, label %c_i ; 'i': integer
    i8 114, label %c_r ; 'r': rgb
    i8 115, label %c_s ; 's': string, spectrum
    i8 98,  label %c_b ; 'b': bool, blackbody
    i8 116, label %c_t ; 't': texture
    i8 99,  label %c_c ; 'c': color
    i8 118, label %c_v ; 'v': vector3, vector
    i8 110, label %c_n ; 'n': normal3, normal
  ]
c_f:
  ret i32 0
c_i:
  %ei = call i32 @lml_str_eq(ptr %tstr, ptr @t_integer)
  %bi = icmp ne i32 %ei, 0
  %ri = select i1 %bi, i32 1, i32 0
  ret i32 %ri
c_b:
  %eb0 = call i32 @lml_str_eq(ptr %tstr, ptr @t_bool)
  %bb0 = icmp ne i32 %eb0, 0
  br i1 %bb0, label %r2, label %c_bb
c_bb:
  %eb1 = call i32 @lml_str_eq(ptr %tstr, ptr @t_blackbody)
  %bb1 = icmp ne i32 %eb1, 0
  %rb = select i1 %bb1, i32 9, i32 0
  ret i32 %rb
c_s:
  %es0 = call i32 @lml_str_eq(ptr %tstr, ptr @t_string)
  %bs0 = icmp ne i32 %es0, 0
  br i1 %bs0, label %r3, label %c_sp
c_sp:
  %es1 = call i32 @lml_str_eq(ptr %tstr, ptr @t_spectrum)
  %bs1 = icmp ne i32 %es1, 0
  %rs = select i1 %bs1, i32 8, i32 0
  ret i32 %rs
c_r:
  %er = call i32 @lml_str_eq(ptr %tstr, ptr @t_rgb)
  %br = icmp ne i32 %er, 0
  %rr = select i1 %br, i32 4, i32 0
  ret i32 %rr
c_c:
  %ec = call i32 @lml_str_eq(ptr %tstr, ptr @t_color)
  %bc = icmp ne i32 %ec, 0
  %rc = select i1 %bc, i32 4, i32 0
  ret i32 %rc
c_p:
  %ep3 = call i32 @lml_str_eq(ptr %tstr, ptr @t_point3)
  %bp3 = icmp ne i32 %ep3, 0
  br i1 %bp3, label %r5, label %c_p2
c_p2:
  %ep0 = call i32 @lml_str_eq(ptr %tstr, ptr @t_point)
  %bp0 = icmp ne i32 %ep0, 0
  br i1 %bp0, label %r5, label %c_pt2
c_pt2:
  %ep2 = call i32 @lml_str_eq(ptr %tstr, ptr @t_point2)
  %bp2 = icmp ne i32 %ep2, 0
  %rp = select i1 %bp2, i32 6, i32 0
  ret i32 %rp
c_v:
  %ev3 = call i32 @lml_str_eq(ptr %tstr, ptr @t_vector3)
  %bv3 = icmp ne i32 %ev3, 0
  br i1 %bv3, label %r5, label %c_v0
c_v0:
  %ev0 = call i32 @lml_str_eq(ptr %tstr, ptr @t_vector)
  %bv0 = icmp ne i32 %ev0, 0
  br i1 %bv0, label %r5, label %c_v2
c_v2:
  %ev2 = call i32 @lml_str_eq(ptr %tstr, ptr @t_vector2)
  %bv2 = icmp ne i32 %ev2, 0
  %rv2 = select i1 %bv2, i32 6, i32 0
  ret i32 %rv2
c_n:
  %en3 = call i32 @lml_str_eq(ptr %tstr, ptr @t_normal3)
  %bn3 = icmp ne i32 %en3, 0
  br i1 %bn3, label %r5, label %c_n0
c_n0:
  %en0 = call i32 @lml_str_eq(ptr %tstr, ptr @t_normal)
  %bn0 = icmp ne i32 %en0, 0
  %rn = select i1 %bn0, i32 5, i32 0
  ret i32 %rn
c_t:
  %et = call i32 @lml_str_eq(ptr %tstr, ptr @t_texture)
  %bt = icmp ne i32 %et, 0
  %rt = select i1 %bt, i32 7, i32 0
  ret i32 %rt
r0:
  ret i32 0
r2:
  ret i32 2
r3:
  ret i32 3
r5:
  ret i32 5
}

define internal void @push_f32_buf(ptr %arena, ptr %arr_p, ptr %cnt_p, ptr %cap_p, ptr %ovf_p, float %v) nounwind {
entry:
  %arr = load ptr, ptr %arr_p, align 8
  %cnt = load i32, ptr %cnt_p, align 4
  %cap = load i32, ptr %cap_p, align 4
  %need = icmp sge i32 %cnt, %cap
  br i1 %need, label %grow, label %put
grow:
  %ov = icmp sge i32 %cap, 1073741823
  br i1 %ov, label %done, label %do_grow
do_grow:
  %z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z, i32 16, i32 %dbl
  %c64 = sext i32 %cnt to i64
  %ob = mul i64 %c64, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %nc64 = sext i32 %ncap to i64
  %nb = mul i64 %nc64, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %narr = call ptr @buf_grow(ptr %arena, ptr %arr, i64 %ob, i64 %nb, ptr %ovf_p)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %done, label %st
st:
  store ptr %narr, ptr %arr_p, align 8
  store i32 %ncap, ptr %cap_p, align 4
  br label %put
put:
  %a = phi ptr [ %arr, %entry ], [ %narr, %st ]
  %a_null = icmp eq ptr %a, null
  br i1 %a_null, label %done, label %do_st
do_st:
  %i64 = sext i32 %cnt to i64
  %p = getelementptr float, ptr %a, i64 %i64
  store float %v, ptr %p, align 4
  %c1 = add i32 %cnt, 1
  store i32 %c1, ptr %cnt_p, align 4
  br label %done
done:
  ret void
}

define internal void @push_i32_buf(ptr %arena, ptr %arr_p, ptr %cnt_p, ptr %cap_p, ptr %ovf_p, i32 %v) nounwind {
entry:
  %arr = load ptr, ptr %arr_p, align 8
  %cnt = load i32, ptr %cnt_p, align 4
  %cap = load i32, ptr %cap_p, align 4
  %need = icmp sge i32 %cnt, %cap
  br i1 %need, label %grow, label %put
grow:
  %ov = icmp sge i32 %cap, 1073741823
  br i1 %ov, label %done, label %do_grow
do_grow:
  %z = icmp sle i32 %cap, 0
  %dbl = shl i32 %cap, 1
  %ncap = select i1 %z, i32 16, i32 %dbl
  %c64 = sext i32 %cnt to i64
  %ob = shl i64 %c64, 2
  %nc64 = sext i32 %ncap to i64
  %nb = shl i64 %nc64, 2
  %narr = call ptr @buf_grow(ptr %arena, ptr %arr, i64 %ob, i64 %nb, ptr %ovf_p)
  %oom = icmp eq ptr %narr, null
  br i1 %oom, label %done, label %st
st:
  store ptr %narr, ptr %arr_p, align 8
  store i32 %ncap, ptr %cap_p, align 4
  br label %put
put:
  %a = phi ptr [ %arr, %entry ], [ %narr, %st ]
  %a_null = icmp eq ptr %a, null
  br i1 %a_null, label %done, label %do_st
do_st:
  %i64 = sext i32 %cnt to i64
  %p = getelementptr i32, ptr %a, i64 %i64
  store i32 %v, ptr %p, align 4
  %c1 = add i32 %cnt, 1
  store i32 %c1, ptr %cnt_p, align 4
  br label %done
done:
  ret void
}

define internal void @pl_parse_impl(ptr %lex, ptr %pl, ptr %arena) nounwind {
entry:
  %tbuf = alloca [64 x i8], align 1
  %farr = alloca ptr, align 8
  %iarr = alloca ptr, align 8
  %vcnt = alloca i32, align 4
  %vcap = alloca i32, align 4
  %val_ovf = alloca i32, align 4
  %pl_ovf = alloca i32, align 4
  %fv_a = alloca float, align 4
  %dv_a = alloca double, align 8
  %iv_a = alloca i64, align 8
  %end_p = alloca ptr, align 8

  %pl0 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 0
  %pl1 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 1
  %pl2 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 2
  store ptr null, ptr %pl0, align 8
  store i32 0, ptr %pl1, align 4
  store i32 0, ptr %pl2, align 4
  store i32 -1, ptr %pl_ovf, align 4

  %lf0 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 0
  %lf1 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 1
  %lf2 = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  br label %param_loop

param_loop:
  %tk = call i32 @pbrt_lex_peek(ptr %lex)
  %is_str = icmp eq i32 %tk, 2
  br i1 %is_str, label %parse_one, label %done

parse_one:
  %raw = call ptr @pbrt_lex_str(ptr %lex)
  ; Skip leading whitespace before type name
  br label %lead_skip
lead_skip:
  %li = phi i64 [ 0, %parse_one ], [ %li1, %lead_step ]
  %lp = getelementptr i8, ptr %raw, i64 %li
  %lc = load i8, ptr %lp, align 1
  %l_ws = call i1 @is_ws(i8 %lc)
  br i1 %l_ws, label %lead_step, label %sp_loop
lead_step:
  %li1 = add i64 %li, 1
  br label %lead_skip

  ; Split "type name" at first whitespace after type, capping tbuf cleanly
sp_loop:
  %si = phi i64 [ %li, %lead_skip ], [ %si1, %sp_skip ]
  %ti = phi i64 [ 0, %lead_skip ], [ %ti1, %sp_skip ]
  %sp = getelementptr i8, ptr %raw, i64 %si
  %sc = load i8, ptr %sp, align 1
  %s_end = icmp eq i8 %sc, 0
  %s_ws = call i1 @is_ws(i8 %sc)
  %s_stop = or i1 %s_end, %s_ws
  br i1 %s_stop, label %sp_done, label %sp_step
sp_step:
  %can_st = icmp slt i64 %ti, 62
  br i1 %can_st, label %sp_put, label %sp_skip
sp_put:
  %tp = getelementptr [64 x i8], ptr %tbuf, i64 0, i64 %ti
  store i8 %sc, ptr %tp, align 1
  %ti_p1 = add i64 %ti, 1
  br label %sp_skip
sp_skip:
  %ti1 = phi i64 [ %ti, %sp_step ], [ %ti_p1, %sp_put ]
  %si1 = add i64 %si, 1
  br label %sp_loop
sp_done:
  %tnul = getelementptr [64 x i8], ptr %tbuf, i64 0, i64 %ti
  store i8 0, ptr %tnul, align 1
  ; Skip whitespace after type to reach param name
  br label %nm_skip
nm_skip:
  %ni = phi i64 [ %si, %sp_done ], [ %ni1, %nm_step ]
  %np = getelementptr i8, ptr %raw, i64 %ni
  %nc = load i8, ptr %np, align 1
  %n_ws = call i1 @is_ws(i8 %nc)
  br i1 %n_ws, label %nm_step, label %nm_done
nm_step:
  %ni1 = add i64 %ni, 1
  br label %nm_skip
nm_done:
  %pname = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr %np)
  %tkind = call i32 @classify_type(ptr %tbuf)
  call void @pbrt_lex_consume(ptr %lex)

  ; Grow param array in pl if needed
  %cur_p = load ptr, ptr %pl0, align 8
  %pcnt = load i32, ptr %pl1, align 4
  %pcap = load i32, ptr %pl2, align 4
  %pneed = icmp sge i32 %pcnt, %pcap
  br i1 %pneed, label %pgrow, label %pready
pgrow:
  %pov = icmp sge i32 %pcap, 1073741823
  br i1 %pov, label %pgrow_fail, label %do_pgrow
do_pgrow:
  %pz = icmp sle i32 %pcap, 0
  %pdbl = shl i32 %pcap, 1
  %npcap = select i1 %pz, i32 8, i32 %pdbl
  %psz_p = getelementptr %struct.PbrtParam, ptr null, i64 1
  %psz = ptrtoint ptr %psz_p to i64
  %pc64 = sext i32 %pcnt to i64
  %opb = mul i64 %pc64, %psz
  %np64 = sext i32 %npcap to i64
  %npb = mul i64 %np64, %psz
  %narr_p = call ptr @buf_grow(ptr %arena, ptr %cur_p, i64 %opb, i64 %npb, ptr %pl_ovf)
  %poom = icmp eq ptr %narr_p, null
  br i1 %poom, label %pgrow_fail, label %pst
pgrow_fail:
  %ar_is_null = icmp eq ptr %arena, null
  br i1 %ar_is_null, label %pgrow_free_nm, label %done
pgrow_free_nm:
  call void @lml_free(ptr %pname)
  br label %done
pst:
  store ptr %narr_p, ptr %pl0, align 8
  store i32 %npcap, ptr %pl2, align 4
  br label %pready
pready:
  %parr = phi ptr [ %cur_p, %nm_done ], [ %narr_p, %pst ]
  %pcnt1 = add i32 %pcnt, 1
  store i32 %pcnt1, ptr %pl1, align 4
  %slot_i = sext i32 %pcnt to i64
  %slot = getelementptr %struct.PbrtParam, ptr %parr, i64 %slot_i
  %sf0 = getelementptr %struct.PbrtParam, ptr %slot, i64 0, i32 0
  %sf1 = getelementptr %struct.PbrtParam, ptr %slot, i64 0, i32 1
  %sf2 = getelementptr %struct.PbrtParam, ptr %slot, i64 0, i32 2
  %sf3 = getelementptr %struct.PbrtParam, ptr %slot, i64 0, i32 3
  %sf4 = getelementptr %struct.PbrtParam, ptr %slot, i64 0, i32 4
  %sf5 = getelementptr %struct.PbrtParam, ptr %slot, i64 0, i32 5
  %sf6 = getelementptr %struct.PbrtParam, ptr %slot, i64 0, i32 6
  store i32 %tkind, ptr %sf0, align 4
  store ptr %pname, ptr %sf1, align 8
  store i32 0, ptr %sf2, align 4
  store ptr null, ptr %sf3, align 8
  store ptr null, ptr %sf4, align 8
  store ptr null, ptr %sf5, align 8
  store ptr null, ptr %sf6, align 8

  store ptr null, ptr %farr, align 8
  store ptr null, ptr %iarr, align 8
  store i32 0, ptr %vcnt, align 4
  store i32 0, ptr %vcap, align 4
  store i32 -1, ptr %val_ovf, align 4

  ; Check whether values are enclosed in [ ... ] or single scalar token
  %vk0 = call i32 @pbrt_lex_peek(ptr %lex)
  %is_arr = icmp eq i32 %vk0, 3 ; '['
  br i1 %is_arr, label %arr_start, label %single_val

arr_start:
  call void @pbrt_lex_consume(ptr %lex)
  ; Dispatch fast zero-copy array loops for float-only & integer types
  switch i32 %tkind, label %arr_loop [
    i32 0, label %arr_flt_fast
    i32 4, label %arr_flt_fast
    i32 5, label %arr_flt_fast
    i32 6, label %arr_flt_fast
    i32 9, label %arr_flt_fast
    i32 1, label %arr_int_fast
  ]

; --- Fast Zero-Copy Float Array Scanner (direct from lex->buf, SSA-cached arr/cnt/cap) ---
arr_flt_fast:
  %fb = load ptr, ptr %lf0, align 8
  %fl = load i64, ptr %lf1, align 8
  %fp0 = load i64, ptr %lf2, align 8
  %fb_n = icmp eq ptr %fb, null
  br i1 %fb_n, label %finish_param, label %aff_skip

aff_skip:
  %fp = phi i64 [ %fp0, %arr_flt_fast ], [ %fp_ws, %aff_ws ], [ %fp_cm, %aff_cm_done ], [ %fep, %aff_next ]
  %fa = phi ptr [ null, %arr_flt_fast ], [ %fa, %aff_ws ], [ %fa, %aff_cm_done ], [ %fa_n, %aff_next ]
  %fc = phi i32 [ 0, %arr_flt_fast ], [ %fc, %aff_ws ], [ %fc, %aff_cm_done ], [ %fc_n, %aff_next ]
  %fk = phi i32 [ 0, %arr_flt_fast ], [ %fk, %aff_ws ], [ %fk, %aff_cm_done ], [ %fk_n, %aff_next ]
  %feof = icmp sge i64 %fp, %fl
  br i1 %feof, label %aff_eof, label %aff_ch
aff_ch:
  %fcp = getelementptr i8, ptr %fb, i64 %fp
  %fch = load i8, ptr %fcp, align 1
  %fws = call i1 @is_ws(i8 %fch)
  br i1 %fws, label %aff_ws, label %aff_hash
aff_ws:
  %fp_ws = add i64 %fp, 1
  br label %aff_skip
aff_hash:
  %fis_h = icmp eq i8 %fch, 35 ; '#'
  br i1 %fis_h, label %aff_cm, label %aff_tok
aff_cm:
  %fcm = phi i64 [ %fp, %aff_hash ], [ %fcm1, %aff_cm_step ]
  %fcm_e = icmp sge i64 %fcm, %fl
  br i1 %fcm_e, label %aff_cm_done, label %aff_cm_step
aff_cm_step:
  %fcmp = getelementptr i8, ptr %fb, i64 %fcm
  %fcmc = load i8, ptr %fcmp, align 1
  %fcm1 = add i64 %fcm, 1
  %fnl = icmp eq i8 %fcmc, 10
  br i1 %fnl, label %aff_cm_done, label %aff_cm
aff_cm_done:
  %fp_cm = phi i64 [ %fcm, %aff_cm ], [ %fcm1, %aff_cm_step ]
  br label %aff_skip

aff_tok:
  %fis_rb = icmp eq i8 %fch, 93 ; ']'
  br i1 %fis_rb, label %aff_rb, label %aff_chk_sp
aff_chk_sp:
  %fis_lb = icmp eq i8 %fch, 91 ; '['
  %fis_q = icmp eq i8 %fch, 34  ; '"'
  %fis_sp = or i1 %fis_lb, %fis_q
  br i1 %fis_sp, label %aff_fallback, label %aff_scan_init

aff_scan_init:
  %aff_r = call { i64, float, i32 } @lex_parse_f32_fast(ptr %fb, i64 %fl, i64 %fp, ptr %dv_a, ptr %end_p)
  %fep = extractvalue { i64, float, i32 } %aff_r, 0
  %ffv = extractvalue { i64, float, i32 } %aff_r, 1
  %fok_i = extractvalue { i64, float, i32 } %aff_r, 2
  %fok_b = icmp ne i32 %fok_i, 0
  br i1 %fok_b, label %aff_push, label %aff_next
aff_push:
  %f_room = icmp slt i32 %fc, %fk
  br i1 %f_room, label %aff_st_fast, label %aff_grow
aff_st_fast:
  %fc64 = sext i32 %fc to i64
  %fslot = getelementptr inbounds float, ptr %fa, i64 %fc64
  store float %ffv, ptr %fslot, align 4
  %fc1_f = add nuw nsw i32 %fc, 1
  br label %aff_next
aff_grow:
  %f_ov = icmp sge i32 %fk, 1073741823
  br i1 %f_ov, label %aff_next, label %aff_do_grow
aff_do_grow:
  %fk_z = icmp sle i32 %fk, 0
  %fk_dbl = shl i32 %fk, 1
  %nfk = select i1 %fk_z, i32 16, i32 %fk_dbl
  %fc_o64 = sext i32 %fc to i64
  %f_ob = mul i64 %fc_o64, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %nfk64 = sext i32 %nfk to i64
  %f_nb = mul i64 %nfk64, ptrtoint (ptr getelementptr (float, ptr null, i32 1) to i64)
  %nfa = call ptr @buf_grow(ptr %arena, ptr %fa, i64 %f_ob, i64 %f_nb, ptr %val_ovf)
  %f_oom = icmp eq ptr %nfa, null
  br i1 %f_oom, label %aff_next, label %aff_st_grow
aff_st_grow:
  %fslot_g = getelementptr inbounds float, ptr %nfa, i64 %fc_o64
  store float %ffv, ptr %fslot_g, align 4
  %fc1_g = add nuw nsw i32 %fc, 1
  br label %aff_next
aff_next:
  %fa_n = phi ptr [ %fa, %aff_scan_init ], [ %fa, %aff_st_fast ], [ %fa, %aff_grow ], [ %fa, %aff_do_grow ], [ %nfa, %aff_st_grow ]
  %fc_n = phi i32 [ %fc, %aff_scan_init ], [ %fc1_f, %aff_st_fast ], [ %fc, %aff_grow ], [ %fc, %aff_do_grow ], [ %fc1_g, %aff_st_grow ]
  %fk_n = phi i32 [ %fk, %aff_scan_init ], [ %fk, %aff_st_fast ], [ %fk, %aff_grow ], [ %fk, %aff_do_grow ], [ %nfk, %aff_st_grow ]
  br label %aff_skip

aff_rb:
  %fp_rb = add i64 %fp, 1
  store i64 %fp_rb, ptr %lf2, align 8
  store ptr %fa, ptr %farr, align 8
  store i32 %fc, ptr %vcnt, align 4
  store i32 %fk, ptr %vcap, align 4
  br label %finish_param

aff_eof:
  store i64 %fp, ptr %lf2, align 8
  store ptr %fa, ptr %farr, align 8
  store i32 %fc, ptr %vcnt, align 4
  store i32 %fk, ptr %vcap, align 4
  br label %finish_param

aff_fallback:
  store i64 %fp, ptr %lf2, align 8
  store ptr %fa, ptr %farr, align 8
  store i32 %fc, ptr %vcnt, align 4
  store i32 %fk, ptr %vcap, align 4
  br label %arr_loop

; --- Fast Zero-Copy Int Array Scanner (direct from lex->buf, SSA-cached arr/cnt/cap) ---
arr_int_fast:
  %ib = load ptr, ptr %lf0, align 8
  %il = load i64, ptr %lf1, align 8
  %ip0 = load i64, ptr %lf2, align 8
  %ib_n = icmp eq ptr %ib, null
  br i1 %ib_n, label %finish_param, label %aif_skip

aif_skip:
  %ip = phi i64 [ %ip0, %arr_int_fast ], [ %ip_ws, %aif_ws ], [ %ip_cm, %aif_cm_done ], [ %iep, %aif_next ]
  %ia = phi ptr [ null, %arr_int_fast ], [ %ia, %aif_ws ], [ %ia, %aif_cm_done ], [ %ia_n, %aif_next ]
  %ic = phi i32 [ 0, %arr_int_fast ], [ %ic, %aif_ws ], [ %ic, %aif_cm_done ], [ %ic_n, %aif_next ]
  %ik = phi i32 [ 0, %arr_int_fast ], [ %ik, %aif_ws ], [ %ik, %aif_cm_done ], [ %ik_n, %aif_next ]
  %ieof = icmp sge i64 %ip, %il
  br i1 %ieof, label %aif_eof, label %aif_ch
aif_ch:
  %icp = getelementptr i8, ptr %ib, i64 %ip
  %ich = load i8, ptr %icp, align 1
  %iws = call i1 @is_ws(i8 %ich)
  br i1 %iws, label %aif_ws, label %aif_hash
aif_ws:
  %ip_ws = add i64 %ip, 1
  br label %aif_skip
aif_hash:
  %iis_h = icmp eq i8 %ich, 35 ; '#'
  br i1 %iis_h, label %aif_cm, label %aif_tok
aif_cm:
  %icm = phi i64 [ %ip, %aif_hash ], [ %icm1, %aif_cm_step ]
  %icm_e = icmp sge i64 %icm, %il
  br i1 %icm_e, label %aif_cm_done, label %aif_cm_step
aif_cm_step:
  %icmp = getelementptr i8, ptr %ib, i64 %icm
  %icmc = load i8, ptr %icmp, align 1
  %icm1 = add i64 %icm, 1
  %inl = icmp eq i8 %icmc, 10
  br i1 %inl, label %aif_cm_done, label %aif_cm
aif_cm_done:
  %ip_cm = phi i64 [ %icm, %aif_cm ], [ %icm1, %aif_cm_step ]
  br label %aif_skip

aif_tok:
  %iis_rb = icmp eq i8 %ich, 93 ; ']'
  br i1 %iis_rb, label %aif_rb, label %aif_chk_sp
aif_chk_sp:
  %iis_lb = icmp eq i8 %ich, 91 ; '['
  %iis_q = icmp eq i8 %ich, 34  ; '"'
  %iis_sp = or i1 %iis_lb, %iis_q
  br i1 %iis_sp, label %aif_fallback, label %aif_scan_init

aif_scan_init:
  %aif_r = call { i64, i32, i32 } @lex_parse_i32_fast(ptr %ib, i64 %il, i64 %ip, ptr %iv_a, ptr %end_p)
  %iep = extractvalue { i64, i32, i32 } %aif_r, 0
  %iiv = extractvalue { i64, i32, i32 } %aif_r, 1
  %iok_i = extractvalue { i64, i32, i32 } %aif_r, 2
  %iok_b = icmp ne i32 %iok_i, 0
  br i1 %iok_b, label %aif_push, label %aif_next
aif_push:
  %i_room = icmp slt i32 %ic, %ik
  br i1 %i_room, label %aif_st_fast, label %aif_grow
aif_st_fast:
  %ic64 = sext i32 %ic to i64
  %islot = getelementptr inbounds i32, ptr %ia, i64 %ic64
  store i32 %iiv, ptr %islot, align 4
  %ic1_f = add nuw nsw i32 %ic, 1
  br label %aif_next
aif_grow:
  %i_ov = icmp sge i32 %ik, 1073741823
  br i1 %i_ov, label %aif_next, label %aif_do_grow
aif_do_grow:
  %ik_z = icmp sle i32 %ik, 0
  %ik_dbl = shl i32 %ik, 1
  %nik = select i1 %ik_z, i32 16, i32 %ik_dbl
  %ic_o64 = sext i32 %ic to i64
  %i_ob = shl i64 %ic_o64, 2
  %nik64 = sext i32 %nik to i64
  %i_nb = shl i64 %nik64, 2
  %nia = call ptr @buf_grow(ptr %arena, ptr %ia, i64 %i_ob, i64 %i_nb, ptr %val_ovf)
  %i_oom = icmp eq ptr %nia, null
  br i1 %i_oom, label %aif_next, label %aif_st_grow
aif_st_grow:
  %islot_g = getelementptr inbounds i32, ptr %nia, i64 %ic_o64
  store i32 %iiv, ptr %islot_g, align 4
  %ic1_g = add nuw nsw i32 %ic, 1
  br label %aif_next
aif_next:
  %ia_n = phi ptr [ %ia, %aif_scan_init ], [ %ia, %aif_st_fast ], [ %ia, %aif_grow ], [ %ia, %aif_do_grow ], [ %nia, %aif_st_grow ]
  %ic_n = phi i32 [ %ic, %aif_scan_init ], [ %ic1_f, %aif_st_fast ], [ %ic, %aif_grow ], [ %ic, %aif_do_grow ], [ %ic1_g, %aif_st_grow ]
  %ik_n = phi i32 [ %ik, %aif_scan_init ], [ %ik, %aif_st_fast ], [ %ik, %aif_grow ], [ %ik, %aif_do_grow ], [ %nik, %aif_st_grow ]
  br label %aif_skip

aif_rb:
  %ip_rb = add i64 %ip, 1
  store i64 %ip_rb, ptr %lf2, align 8
  store ptr %ia, ptr %iarr, align 8
  store i32 %ic, ptr %vcnt, align 4
  store i32 %ik, ptr %vcap, align 4
  br label %finish_param

aif_eof:
  store i64 %ip, ptr %lf2, align 8
  store ptr %ia, ptr %iarr, align 8
  store i32 %ic, ptr %vcnt, align 4
  store i32 %ik, ptr %vcap, align 4
  br label %finish_param

aif_fallback:
  store i64 %ip, ptr %lf2, align 8
  store ptr %ia, ptr %iarr, align 8
  store i32 %ic, ptr %vcnt, align 4
  store i32 %ik, ptr %vcap, align 4
  br label %arr_loop

; --- General Array Loop (bool, string, texture, spectrum, or fallback) ---
arr_loop:
  %ak = call i32 @pbrt_lex_peek(ptr %lex)
  %a_eof = icmp eq i32 %ak, 0
  %a_end = icmp eq i32 %ak, 4 ; ']'
  %a_stop = or i1 %a_eof, %a_end
  br i1 %a_stop, label %arr_end, label %arr_item
arr_item:
  %as = call ptr @pbrt_lex_str(ptr %lex)
  %a_is_str = icmp eq i32 %ak, 2
  %a_is_num = icmp eq i32 %ak, 1
  %is_bool_t = icmp eq i32 %tkind, 2
  %is_str_t = icmp eq i32 %tkind, 3
  %is_tex_t = icmp eq i32 %tkind, 7
  %is_spec_t = icmp eq i32 %tkind, 8
  %is_int_t = icmp eq i32 %tkind, 1
  %is_st_kind = or i1 %is_str_t, %is_tex_t
  br i1 %is_bool_t, label %ai_bool, label %ai_chk_st
ai_bool:
  %bt_tok_ok = or i1 %a_is_num, %a_is_str
  br i1 %bt_tok_ok, label %ai_bool_do, label %ai_next
ai_bool_do:
  %bt = call i32 @lml_str_eq(ptr %as, ptr @s_true)
  %bt_is_t = icmp ne i32 %bt, 0
  br i1 %bt_is_t, label %ai_bool_push, label %ai_bool_chk_f
ai_bool_chk_f:
  %bf = call i32 @lml_str_eq(ptr %as, ptr @s_false)
  %bt_is_f = icmp ne i32 %bf, 0
  br i1 %bt_is_f, label %ai_bool_push, label %ai_next
ai_bool_push:
  %bv_p = phi i32 [ 1, %ai_bool_do ], [ 0, %ai_bool_chk_f ]
  call void @push_i32_buf(ptr %arena, ptr %iarr, ptr %vcnt, ptr %vcap, ptr %val_ovf, i32 %bv_p)
  br label %ai_next
ai_chk_st:
  br i1 %is_st_kind, label %ai_str_only, label %ai_chk_spec
ai_str_only:
  br i1 %a_is_str, label %ai_str, label %ai_next
ai_chk_spec:
  br i1 %is_spec_t, label %ai_spec, label %ai_chk_i
ai_spec:
  br i1 %a_is_str, label %ai_spec_str, label %ai_spec_flt
ai_spec_str:
  %cur_fa = load ptr, ptr %farr, align 8
  %no_fa = icmp eq ptr %cur_fa, null
  br i1 %no_fa, label %ai_str, label %ai_next
ai_spec_flt:
  %cur_sp_s = load ptr, ptr %sf5, align 8
  %no_sp_s = icmp eq ptr %cur_sp_s, null
  %ok_sp_f = and i1 %a_is_num, %no_sp_s
  br i1 %ok_sp_f, label %ai_flt, label %ai_next
ai_str:
  %cur_s = load ptr, ptr %sf5, align 8
  %no_s = icmp eq ptr %cur_s, null
  br i1 %no_s, label %ai_st_s, label %ai_chk_s2
ai_st_s:
  %ds = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr %as)
  store ptr %ds, ptr %sf5, align 8
  %vc_s = load i32, ptr %vcnt, align 4
  %vc_s1 = add i32 %vc_s, 1
  store i32 %vc_s1, ptr %vcnt, align 4
  br label %ai_next
ai_chk_s2:
  %cur_s2 = load ptr, ptr %sf6, align 8
  %no_s2 = icmp eq ptr %cur_s2, null
  br i1 %no_s2, label %ai_st_s2, label %ai_next
ai_st_s2:
  %ds2 = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr %as)
  store ptr %ds2, ptr %sf6, align 8
  %vc_s2 = load i32, ptr %vcnt, align 4
  %vc_s2_1 = add i32 %vc_s2, 1
  store i32 %vc_s2_1, ptr %vcnt, align 4
  br label %ai_next
ai_chk_i:
  br i1 %is_int_t, label %ai_int_chk, label %ai_flt_chk
ai_int_chk:
  br i1 %a_is_num, label %ai_int, label %ai_next
ai_int:
  store i64 0, ptr %iv_a, align 8
  store ptr null, ptr %end_p, align 8
  %oki = call i32 @lml_parse_i64(ptr %as, ptr %end_p, ptr %iv_a)
  %bi_ok = icmp ne i32 %oki, 0
  br i1 %bi_ok, label %ai_int_end, label %ai_next
ai_int_end:
  %ep_i = load ptr, ptr %end_p, align 8
  %ec_i = load i8, ptr %ep_i, align 1
  %bi_full = icmp eq i8 %ec_i, 0
  br i1 %bi_full, label %ai_int_push, label %ai_next
ai_int_push:
  %iv64 = load i64, ptr %iv_a, align 8
  %ai_ge = icmp sge i64 %iv64, -2147483648
  %ai_le = icmp sle i64 %iv64, 2147483647
  %ai_rng = and i1 %ai_ge, %ai_le
  br i1 %ai_rng, label %ai_int_store, label %ai_next
ai_int_store:
  %iv32 = trunc i64 %iv64 to i32
  call void @push_i32_buf(ptr %arena, ptr %iarr, ptr %vcnt, ptr %vcap, ptr %val_ovf, i32 %iv32)
  br label %ai_next
ai_flt_chk:
  br i1 %a_is_num, label %ai_flt, label %ai_next
ai_flt:
  store float 0.0, ptr %fv_a, align 4
  store ptr null, ptr %end_p, align 8
  %okf = call i32 @parse_scene_number(ptr %as, ptr %end_p, ptr %fv_a)
  %bf_ok = icmp ne i32 %okf, 0
  br i1 %bf_ok, label %ai_flt_end, label %ai_next
ai_flt_end:
  %ep_f = load ptr, ptr %end_p, align 8
  %ec_f = load i8, ptr %ep_f, align 1
  %bf_full = icmp eq i8 %ec_f, 0
  br i1 %bf_full, label %ai_flt_push, label %ai_next
ai_flt_push:
  %fv = load float, ptr %fv_a, align 4
  call void @push_f32_buf(ptr %arena, ptr %farr, ptr %vcnt, ptr %vcap, ptr %val_ovf, float %fv)
  br label %ai_next
ai_next:
  call void @pbrt_lex_consume(ptr %lex)
  br label %arr_loop
arr_end:
  br i1 %a_end, label %arr_eat_rb, label %finish_param
arr_eat_rb:
  call void @pbrt_lex_consume(ptr %lex)
  br label %finish_param

single_val:
  %sk = call i32 @pbrt_lex_peek(ptr %lex)
  %s_eof = icmp eq i32 %sk, 0
  br i1 %s_eof, label %finish_param, label %sv_do
sv_do:
  %ss = call ptr @pbrt_lex_str(ptr %lex)
  %s_is_q = icmp eq i32 %sk, 2
  %s_is_n = icmp eq i32 %sk, 1
  %sv_bool = icmp eq i32 %tkind, 2
  %sv_int = icmp eq i32 %tkind, 1
  %sv_st0 = icmp eq i32 %tkind, 3
  %sv_st1 = icmp eq i32 %tkind, 7
  %sv_st = or i1 %sv_st0, %sv_st1
  %sv_spec = icmp eq i32 %tkind, 8
  br i1 %sv_bool, label %sv_do_b, label %sv_chk_s
sv_do_b:
  %sv_bt_ok = or i1 %s_is_n, %s_is_q
  br i1 %sv_bt_ok, label %sv_do_b2, label %sv_eat
sv_do_b2:
  %sbt = call i32 @lml_str_eq(ptr %ss, ptr @s_true)
  %sbt_is_t = icmp ne i32 %sbt, 0
  br i1 %sbt_is_t, label %sv_do_b_push, label %sv_do_b_chk_f
sv_do_b_chk_f:
  %sbf = call i32 @lml_str_eq(ptr %ss, ptr @s_false)
  %sbt_is_f = icmp ne i32 %sbf, 0
  br i1 %sbt_is_f, label %sv_do_b_push, label %sv_eat
sv_do_b_push:
  %sbv_p = phi i32 [ 1, %sv_do_b2 ], [ 0, %sv_do_b_chk_f ]
  call void @push_i32_buf(ptr %arena, ptr %iarr, ptr %vcnt, ptr %vcap, ptr %val_ovf, i32 %sbv_p)
  br label %sv_eat
sv_chk_s:
  br i1 %sv_st, label %sv_s_only, label %sv_chk_spec
sv_s_only:
  br i1 %s_is_q, label %sv_do_s, label %sv_eat
sv_chk_spec:
  br i1 %sv_spec, label %sv_spec_disp, label %sv_chk_i
sv_spec_disp:
  br i1 %s_is_q, label %sv_do_s, label %sv_do_f_chk
sv_do_s:
  %sds = call ptr @pbrt_pl_arena_dup(ptr %arena, ptr %ss)
  store ptr %sds, ptr %sf5, align 8
  store i32 1, ptr %vcnt, align 4
  br label %sv_eat
sv_chk_i:
  br i1 %sv_int, label %sv_do_i_chk, label %sv_do_f_chk
sv_do_i_chk:
  br i1 %s_is_n, label %sv_do_i, label %sv_eat
sv_do_i:
  store i64 0, ptr %iv_a, align 8
  store ptr null, ptr %end_p, align 8
  %soki = call i32 @lml_parse_i64(ptr %ss, ptr %end_p, ptr %iv_a)
  %sb_i = icmp ne i32 %soki, 0
  br i1 %sb_i, label %sv_do_i_end, label %sv_eat
sv_do_i_end:
  %sep_i = load ptr, ptr %end_p, align 8
  %sec_i = load i8, ptr %sep_i, align 1
  %sbf_i = icmp eq i8 %sec_i, 0
  br i1 %sbf_i, label %sv_do_i_push, label %sv_eat
sv_do_i_push:
  %siv64 = load i64, ptr %iv_a, align 8
  %sv_ge = icmp sge i64 %siv64, -2147483648
  %sv_le = icmp sle i64 %siv64, 2147483647
  %sv_rng = and i1 %sv_ge, %sv_le
  br i1 %sv_rng, label %sv_do_i_store, label %sv_eat
sv_do_i_store:
  %siv32 = trunc i64 %siv64 to i32
  call void @push_i32_buf(ptr %arena, ptr %iarr, ptr %vcnt, ptr %vcap, ptr %val_ovf, i32 %siv32)
  br label %sv_eat
sv_do_f_chk:
  br i1 %s_is_n, label %sv_do_f, label %sv_eat
sv_do_f:
  store float 0.0, ptr %fv_a, align 4
  store ptr null, ptr %end_p, align 8
  %sokf = call i32 @parse_scene_number(ptr %ss, ptr %end_p, ptr %fv_a)
  %sb_f = icmp ne i32 %sokf, 0
  br i1 %sb_f, label %sv_do_f_end, label %sv_eat
sv_do_f_end:
  %sep_f = load ptr, ptr %end_p, align 8
  %sec_f = load i8, ptr %sep_f, align 1
  %sbf_f = icmp eq i8 %sec_f, 0
  br i1 %sbf_f, label %sv_do_f_push, label %sv_eat
sv_do_f_push:
  %sfv = load float, ptr %fv_a, align 4
  call void @push_f32_buf(ptr %arena, ptr %farr, ptr %vcnt, ptr %vcap, ptr %val_ovf, float %sfv)
  br label %sv_eat
sv_eat:
  call void @pbrt_lex_consume(ptr %lex)
  br label %finish_param

finish_param:
  %fcnt = load i32, ptr %vcnt, align 4
  %ff = load ptr, ptr %farr, align 8
  %fi = load ptr, ptr %iarr, align 8
  store i32 %fcnt, ptr %sf2, align 4
  store ptr %ff, ptr %sf3, align 8
  store ptr %fi, ptr %sf4, align 8
  br label %param_loop

done:
  ret void
}

define dso_local void @pbrt_pl_parse(ptr %lex, ptr %pl) nounwind {
entry:
  call void @pl_parse_impl(ptr %lex, ptr %pl, ptr null)
  ret void
}

define dso_local void @pbrt_pl_parse_arena(ptr %lex, ptr %pl, ptr %arena) nounwind {
entry:
  call void @pl_parse_impl(ptr %lex, ptr %pl, ptr %arena)
  ret void
}

; Read a spectrum file into the same arena as an inline parameter. Count
; numeric tokens first so comments and long lines consume no table slots.
; Only publish a complete, strictly increasing wavelength/value sequence.
define dso_local void @pbrt_pl_read_spectrum(ptr %param, ptr %arena, ptr %buf, i64 %len) nounwind {
entry:
  %lex = alloca %struct.PbrtLex, align 8
  %end = alloca ptr, align 8
  call void @pbrt_lex_init(ptr %lex, ptr %buf, i64 %len)
  br label %count
count:
  %n = phi i32 [ 0, %entry ], [ %next, %take ]
  %kind = call i32 @pbrt_lex_peek(ptr %lex)
  switch i32 %kind, label %done [
    i32 0, label %check_size
    i32 1, label %take
  ]
take:
  call void @pbrt_lex_consume(ptr %lex)
  %next = add nuw nsw i32 %n, 1
  %fits = icmp slt i32 %next, 2147483647
  br i1 %fits, label %count, label %done
check_size:
  %at_least_one = icmp sge i32 %n, 2
  %odd = trunc i32 %n to i1
  %even = xor i1 %odd, true
  %valid = and i1 %at_least_one, %even
  br i1 %valid, label %allocate, label %done
allocate:
  %n64 = zext nneg i32 %n to i64
  %sizep = getelementptr float, ptr null, i64 %n64
  %size = ptrtoint ptr %sizep to i64
  %pairs = call ptr @arena_alloc_once(ptr %arena, i64 %size)
  %ok = icmp ne ptr %pairs, null
  br i1 %ok, label %rewind, label %done
rewind:
  %pos = getelementptr %struct.PbrtLex, ptr %lex, i64 0, i32 2
  store i64 0, ptr %pos, align 8
  call void @pbrt_lex_consume(ptr %lex)
  br label %number
number:
  %i = phi i32 [ 0, %rewind ], [ %inc, %step ]
  %token = call i32 @pbrt_lex_peek(ptr %lex)
  %numeric = icmp eq i32 %token, 1
  br i1 %numeric, label %parse, label %done
parse:
  %text = call ptr @pbrt_lex_str(ptr %lex)
  %dst = getelementptr float, ptr %pairs, i32 %i
  %parsed = call i32 @parse_scene_number(ptr %text, ptr %end, ptr %dst)
  %success = icmp ne i32 %parsed, 0
  br i1 %success, label %tail, label %done
tail:
  %last = load ptr, ptr %end, align 8
  %ch = load i8, ptr %last, align 1
  %complete = icmp eq i8 %ch, 0
  br i1 %complete, label %pair, label %done
pair:
  %first = icmp eq i32 %i, 0
  %value = trunc i32 %i to i1
  %skip = or i1 %first, %value
  br i1 %skip, label %step, label %check_wavelength
check_wavelength:
  %prevp = getelementptr float, ptr %dst, i64 -2
  %prev = load float, ptr %prevp, align 4
  %cur = load float, ptr %dst, align 4
  %inc_wl = fcmp ogt float %cur, %prev
  br i1 %inc_wl, label %step, label %done
step:
  call void @pbrt_lex_consume(ptr %lex)
  %inc = add nuw nsw i32 %i, 1
  %more = icmp ult i32 %inc, %n
  br i1 %more, label %number, label %publish
publish:
  %np = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 2
  %fp = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 3
  %sp = getelementptr %struct.PbrtParam, ptr %param, i64 0, i32 5
  store i32 %n, ptr %np, align 4
  store ptr %pairs, ptr %fp, align 8
  store ptr null, ptr %sp, align 8
  br label %done
done:
  call void @pbrt_lex_free(ptr %lex)
  ret void
}

define dso_local void @pbrt_pl_free(ptr %pl) nounwind {
entry:
  %pl0 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 0
  %pl1 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 1
  %arr = load ptr, ptr %pl0, align 8
  %cnt = load i32, ptr %pl1, align 4
  %no_arr = icmp eq ptr %arr, null
  br i1 %no_arr, label %done, label %loop
loop:
  %i = phi i32 [ 0, %entry ], [ %i1, %step ]
  %d = icmp sge i32 %i, %cnt
  br i1 %d, label %done, label %step
step:
  %i64 = sext i32 %i to i64
  %p = getelementptr %struct.PbrtParam, ptr %arr, i64 %i64
  %f1 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 1
  %f3 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %f4 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 4
  %f5 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %f6 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 6
  %v1 = load ptr, ptr %f1, align 8
  %v3 = load ptr, ptr %f3, align 8
  %v4 = load ptr, ptr %f4, align 8
  %v5 = load ptr, ptr %f5, align 8
  %v6 = load ptr, ptr %f6, align 8
  call void @lml_free(ptr %v1)
  call void @lml_free(ptr %v3)
  call void @lml_free(ptr %v4)
  call void @lml_free(ptr %v5)
  call void @lml_free(ptr %v6)
  %i1 = add i32 %i, 1
  br label %loop
done:
  call void @lml_free(ptr %arr)
  store ptr null, ptr %pl0, align 8
  store i32 0, ptr %pl1, align 4
  ret void
}

define dso_local ptr @pbrt_pl_find(ptr %pl, ptr %name) nounwind memory(read) {
entry:
  %pl0 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 0
  %pl1 = getelementptr %struct.PbrtParamList, ptr %pl, i64 0, i32 1
  %arr = load ptr, ptr %pl0, align 8
  %cnt = load i32, ptr %pl1, align 4
  %bad_a = icmp eq ptr %arr, null
  %bad_n = icmp eq ptr %name, null
  %bad = or i1 %bad_a, %bad_n
  br i1 %bad, label %not_found, label %pre
pre:
  %n0 = load i8, ptr %name, align 1
  %start_i = sub i32 %cnt, 1
  br label %loop
loop:
  %i = phi i32 [ %start_i, %pre ], [ %i1, %next ]
  %d = icmp slt i32 %i, 0
  br i1 %d, label %not_found, label %chk
chk:
  %i64 = sext i32 %i to i64
  %p = getelementptr %struct.PbrtParam, ptr %arr, i64 %i64
  %np = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 1
  %pn = load ptr, ptr %np, align 8
  %pn_null = icmp eq ptr %pn, null
  br i1 %pn_null, label %next, label %cmp0
cmp0:
  %p0 = load i8, ptr %pn, align 1
  %eq0 = icmp eq i8 %p0, %n0
  br i1 %eq0, label %cmp, label %next
cmp:
  %eq = call i32 @lml_str_eq(ptr %pn, ptr %name)
  %ok = icmp ne i32 %eq, 0
  br i1 %ok, label %found, label %next
found:
  ret ptr %p
next:
  %i1 = sub i32 %i, 1
  br label %loop
not_found:
  ret ptr null
}

; Validated float-array accessor: verifies float-compatible type_kind, fvals != null, count > 0.
define dso_local ptr @pbrt_pl_get_floats(ptr %pl, ptr %name, ptr %out_count) nounwind {
entry:
  %has_oc = icmp ne ptr %out_count, null
  br i1 %has_oc, label %zero_oc, label %do_find
zero_oc:
  store i32 0, ptr %out_count, align 4
  br label %do_find
do_find:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_n, label %chk_t
chk_t:
  %kp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  ; Valid float-bearing kinds: 0=float, 4=rgb, 5=vec3/pt3/norm3, 6=pt2, 8=spectrum, 9=blackbody
  %k0 = icmp eq i32 %k, 0
  %k4 = icmp eq i32 %k, 4
  %k5 = icmp eq i32 %k, 5
  %k6 = icmp eq i32 %k, 6
  %k8 = icmp eq i32 %k, 8
  %k9 = icmp eq i32 %k, 9
  %o04 = or i1 %k0, %k4
  %o56 = or i1 %k5, %k6
  %o89 = or i1 %k8, %k9
  %o0 = or i1 %o04, %o56
  %ok_k = or i1 %o0, %o89
  br i1 %ok_k, label %chk_arr, label %ret_n
chk_arr:
  %cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %cnt = load i32, ptr %cp, align 4
  %farr = load ptr, ptr %fp, align 8
  %ok_f = icmp ne ptr %farr, null
  %ok_c = icmp sgt i32 %cnt, 0
  %ok = and i1 %ok_f, %ok_c
  br i1 %ok, label %ret_ok, label %ret_n
ret_ok:
  br i1 %has_oc, label %st_oc, label %ret_ptr
st_oc:
  store i32 %cnt, ptr %out_count, align 4
  br label %ret_ptr
ret_ptr:
  ret ptr %farr
ret_n:
  ret ptr null
}

; Validated int-array accessor: verifies int/bool type_kind, ivals != null, count > 0.
define dso_local ptr @pbrt_pl_get_ints(ptr %pl, ptr %name, ptr %out_count) nounwind {
entry:
  %has_oc = icmp ne ptr %out_count, null
  br i1 %has_oc, label %zero_oc, label %do_find
zero_oc:
  store i32 0, ptr %out_count, align 4
  br label %do_find
do_find:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_n, label %chk_t
chk_t:
  %kp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %k1 = icmp eq i32 %k, 1
  %k2 = icmp eq i32 %k, 2
  %ok_k = or i1 %k1, %k2
  br i1 %ok_k, label %chk_arr, label %ret_n
chk_arr:
  %cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %ip = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 4
  %cnt = load i32, ptr %cp, align 4
  %iarr = load ptr, ptr %ip, align 8
  %ok_i = icmp ne ptr %iarr, null
  %ok_c = icmp sgt i32 %cnt, 0
  %ok = and i1 %ok_i, %ok_c
  br i1 %ok, label %ret_ok, label %ret_n
ret_ok:
  br i1 %has_oc, label %st_oc, label %ret_ptr
st_oc:
  store i32 %cnt, ptr %out_count, align 4
  br label %ret_ptr
ret_ptr:
  ret ptr %iarr
ret_n:
  ret ptr null
}

define dso_local float @pbrt_pl_get_float(ptr %pl, ptr %name, float %def) nounwind {
entry:
  %nf = alloca i32, align 4
  %norm = alloca i32, align 4
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_d, label %chk
chk:
  %kp_f = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %kf = load i32, ptr %kp_f, align 4
  %is_sf0 = icmp eq i32 %kf, 3
  %is_sf1 = icmp eq i32 %kf, 7
  %is_sf = or i1 %is_sf0, %is_sf1
  br i1 %is_sf, label %ret_d, label %chk_spec
chk_spec:
  %is_sp = icmp eq i32 %kf, 8
  br i1 %is_sp, label %do_spec, label %chk_fval
do_spec:
  %sp_s_p = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %sp_s = load ptr, ptr %sp_s_p, align 8
  %has_sp_s = icmp ne ptr %sp_s, null
  br i1 %has_sp_s, label %spec_named, label %spec_pairs
spec_named:
  store i32 0, ptr %nf, align 4
  store i32 0, ptr %norm, align 4
  %pairs = call ptr @pbrt_find_named_spectrum(ptr %sp_s, ptr %nf, ptr %norm)
  %nf_v = load i32, ptr %nf, align 4
  %ok_np = icmp ne ptr %pairs, null
  %ok_nf = icmp sge i32 %nf_v, 2
  %ok_nm = and i1 %ok_np, %ok_nf
  br i1 %ok_nm, label %spec_named_y, label %ret_d
spec_named_y:
  %y_nm = call float @pbrt_spectrum_pairs_to_y(ptr %pairs, i32 %nf_v)
  ret float %y_nm
spec_pairs:
  %sp_cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %sp_fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %sp_c = load i32, ptr %sp_cp, align 4
  %sp_f = load ptr, ptr %sp_fp, align 8
  %ok_spf = icmp ne ptr %sp_f, null
  %ge2 = icmp sge i32 %sp_c, 2
  %do_spy = and i1 %ok_spf, %ge2
  br i1 %do_spy, label %spec_pairs_y, label %chk_fval
spec_pairs_y:
  %y_pr = call float @pbrt_spectrum_pairs_to_y(ptr %sp_f, i32 %sp_c)
  ret float %y_pr
chk_fval:
  %cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %ip = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 4
  %cnt = load i32, ptr %cp, align 4
  %farr = load ptr, ptr %fp, align 8
  %iarr = load ptr, ptr %ip, align 8
  %okf = icmp ne ptr %farr, null
  %has = icmp sgt i32 %cnt, 0
  %do_f = and i1 %okf, %has
  br i1 %do_f, label %ld_f, label %chk_i
ld_f:
  %v = load float, ptr %farr, align 4
  ret float %v
chk_i:
  %oki = icmp ne ptr %iarr, null
  %do_i = and i1 %oki, %has
  br i1 %do_i, label %ld_i, label %ret_d
ld_i:
  %iv = load i32, ptr %iarr, align 4
  %fv = sitofp i32 %iv to float
  ret float %fv
ret_d:
  ret float %def
}

define dso_local i32 @pbrt_pl_get_int(ptr %pl, ptr %name, i32 %def) nounwind memory(read) {
entry:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_d, label %chk
chk:
  %kp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %k1 = icmp eq i32 %k, 1
  %k2 = icmp eq i32 %k, 2
  %ok_k = or i1 %k1, %k2
  br i1 %ok_k, label %chk_arr, label %ret_d
chk_arr:
  %cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %ip = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 4
  %cnt = load i32, ptr %cp, align 4
  %iarr = load ptr, ptr %ip, align 8
  %oki = icmp ne ptr %iarr, null
  %has = icmp sgt i32 %cnt, 0
  %do_i = and i1 %oki, %has
  br i1 %do_i, label %ld_i, label %ret_d
ld_i:
  %v = load i32, ptr %iarr, align 4
  ret i32 %v
ret_d:
  ret i32 %def
}

define dso_local ptr @pbrt_pl_get_str(ptr %pl, ptr %name, ptr %def) nounwind memory(read) {
entry:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_d, label %chk
chk:
  %kp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %is_str = icmp eq i32 %k, 3
  br i1 %is_str, label %ld_s, label %ret_d
ld_s:
  %sp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %s = load ptr, ptr %sp, align 8
  %ok = icmp ne ptr %s, null
  br i1 %ok, label %ret_s, label %ret_d
ret_s:
  ret ptr %s
ret_d:
  ret ptr %def
}

define dso_local ptr @pbrt_pl_get_str2(ptr %pl, ptr %name) nounwind memory(read) {
entry:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_n, label %chk
chk:
  %kp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %is_s = icmp eq i32 %k, 3
  %is_t = icmp eq i32 %k, 7
  %ok_k = or i1 %is_s, %is_t
  br i1 %ok_k, label %ld_s2, label %ret_n
ld_s2:
  %sp2 = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 6
  %s2 = load ptr, ptr %sp2, align 8
  ret ptr %s2
ret_n:
  ret ptr null
}

define dso_local ptr @pbrt_pl_get_tex_name(ptr %pl, ptr %name) nounwind memory(read) {
entry:
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_n, label %chk
chk:
  %kp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %k = load i32, ptr %kp, align 4
  %is_t = icmp eq i32 %k, 7
  br i1 %is_t, label %ld_s, label %ret_n
ld_s:
  %sp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %s = load ptr, ptr %sp, align 8
  ret ptr %s
ret_n:
  ret ptr null
}

define dso_local %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr %name, %struct.Vec3f %def) nounwind {
entry:
  %nf = alloca i32, align 4
  %norm = alloca i32, align 4
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_d, label %chk
chk:
  %kp_v = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %kv = load i32, ptr %kp_v, align 4
  %is_sv0 = icmp eq i32 %kv, 3
  %is_sv1 = icmp eq i32 %kv, 7
  %is_sv = or i1 %is_sv0, %is_sv1
  br i1 %is_sv, label %ret_d, label %chk_bb
chk_bb:
  %is_bb = icmp eq i32 %kv, 9
  br i1 %is_bb, label %do_bb, label %chk_sp
do_bb:
  %bb_cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %bb_fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %bb_c = load i32, ptr %bb_cp, align 4
  %bb_f = load ptr, ptr %bb_fp, align 8
  %bb_ok0 = icmp ne ptr %bb_f, null
  %bb_ok1 = icmp sge i32 %bb_c, 1
  %bb_ok = and i1 %bb_ok0, %bb_ok1
  br i1 %bb_ok, label %bb_eval, label %ret_d
bb_eval:
  %bb_t = load float, ptr %bb_f, align 4
  %bb_rgb = call %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb(float %bb_t)
  %bb_has_sc = icmp sge i32 %bb_c, 2
  br i1 %bb_has_sc, label %bb_scale, label %bb_ret
bb_scale:
  %bb_scp = getelementptr float, ptr %bb_f, i64 1
  %bb_sc = load float, ptr %bb_scp, align 4
  %bb_scaled = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %bb_rgb, float %bb_sc)
  ret %struct.Vec3f %bb_scaled
bb_ret:
  ret %struct.Vec3f %bb_rgb
chk_sp:
  %is_sp = icmp eq i32 %kv, 8
  br i1 %is_sp, label %do_sp, label %chk_vval
do_sp:
  %sp_s_p = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %sp_s = load ptr, ptr %sp_s_p, align 8
  %has_sp_s = icmp ne ptr %sp_s, null
  br i1 %has_sp_s, label %sp_named, label %sp_pairs
sp_named:
  store i32 0, ptr %nf, align 4
  store i32 0, ptr %norm, align 4
  %pairs = call ptr @pbrt_find_named_spectrum(ptr %sp_s, ptr %nf, ptr %norm)
  %nf_v = load i32, ptr %nf, align 4
  %nm_v = load i32, ptr %norm, align 4
  %ok_np = icmp ne ptr %pairs, null
  %ok_nf = icmp sge i32 %nf_v, 2
  %ok_nm = and i1 %ok_np, %ok_nf
  br i1 %ok_nm, label %sp_named_eval, label %ret_d
sp_named_eval:
  %rgb_nm = call %struct.Vec3f @pbrt_spectrum_pairs_to_rgb(ptr %pairs, i32 %nf_v, i32 %nm_v)
  ret %struct.Vec3f %rgb_nm
sp_pairs:
  %sp_cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %sp_fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %sp_c = load i32, ptr %sp_cp, align 4
  %sp_f = load ptr, ptr %sp_fp, align 8
  %ok_spf = icmp ne ptr %sp_f, null
  %sp_ge2 = icmp sge i32 %sp_c, 2
  %do_spr = and i1 %ok_spf, %sp_ge2
  br i1 %do_spr, label %sp_pairs_eval, label %chk_vval
sp_pairs_eval:
  %rgb_pr = call %struct.Vec3f @pbrt_spectrum_pairs_to_rgb(ptr %sp_f, i32 %sp_c, i32 0)
  ret %struct.Vec3f %rgb_pr
chk_vval:
  %cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %cnt = load i32, ptr %cp, align 4
  %farr = load ptr, ptr %fp, align 8
  %okf = icmp ne ptr %farr, null
  %ge3 = icmp sge i32 %cnt, 3
  %do3 = and i1 %okf, %ge3
  br i1 %do3, label %ld3, label %chk1
ld3:
  %p1 = getelementptr float, ptr %farr, i64 1
  %p2 = getelementptr float, ptr %farr, i64 2
  %x = load float, ptr %farr, align 4
  %y = load float, ptr %p1, align 4
  %z = load float, ptr %p2, align 4
  %r3 = call %struct.Vec3f @pbrt_vec3_make(float %x, float %y, float %z)
  ret %struct.Vec3f %r3
chk1:
  %ge1 = icmp sge i32 %cnt, 1
  %do1 = and i1 %okf, %ge1
  br i1 %do1, label %ld1, label %ret_d
ld1:
  %s = load float, ptr %farr, align 4
  %r1 = call %struct.Vec3f @pbrt_vec3_make(float %s, float %s, float %s)
  ret %struct.Vec3f %r1
ret_d:
  ret %struct.Vec3f %def
}

; Same as pbrt_pl_get_vec3, except blackbody and spectrum parameters use SpectrumToXYZ
; (dividing by CIE_Y_integral, NOT sy1) matching pbrt-v4 PortalImageInfiniteLight without filename.
define dso_local %struct.Vec3f @pbrt_pl_get_vec3_unnorm(ptr %pl, ptr %name, %struct.Vec3f %def) nounwind {
entry:
  %nf = alloca i32, align 4
  %norm = alloca i32, align 4
  %p = call ptr @pbrt_pl_find(ptr %pl, ptr %name)
  %is_n = icmp eq ptr %p, null
  br i1 %is_n, label %ret_d, label %chk
chk:
  %kp_v = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 0
  %kv = load i32, ptr %kp_v, align 4
  %is_bb = icmp eq i32 %kv, 9
  br i1 %is_bb, label %do_bb, label %chk_sp
do_bb:
  %bb_cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %bb_fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %bb_c = load i32, ptr %bb_cp, align 4
  %bb_f = load ptr, ptr %bb_fp, align 8
  %bb_ok0 = icmp ne ptr %bb_f, null
  %bb_ok1 = icmp sge i32 %bb_c, 1
  %bb_ok = and i1 %bb_ok0, %bb_ok1
  br i1 %bb_ok, label %bb_eval, label %ret_d
bb_eval:
  %bb_t = load float, ptr %bb_f, align 4
  %bb_rgb = call %struct.Vec3f @pbrt_spectrum_blackbody_to_rgb_unnorm(float %bb_t)
  %bb_has_sc = icmp sge i32 %bb_c, 2
  br i1 %bb_has_sc, label %bb_scale, label %bb_ret
bb_scale:
  %bb_scp = getelementptr float, ptr %bb_f, i64 1
  %bb_sc = load float, ptr %bb_scp, align 4
  %bb_scaled = call %struct.Vec3f @pbrt_vec3_scale(%struct.Vec3f %bb_rgb, float %bb_sc)
  ret %struct.Vec3f %bb_scaled
bb_ret:
  ret %struct.Vec3f %bb_rgb
chk_sp:
  %is_sp = icmp eq i32 %kv, 8
  br i1 %is_sp, label %do_sp, label %fallback_std
do_sp:
  %sp_s_p = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 5
  %sp_s = load ptr, ptr %sp_s_p, align 8
  %has_sp_s = icmp ne ptr %sp_s, null
  br i1 %has_sp_s, label %sp_named, label %sp_pairs
sp_named:
  store i32 0, ptr %nf, align 4
  store i32 0, ptr %norm, align 4
  %pairs = call ptr @pbrt_find_named_spectrum(ptr %sp_s, ptr %nf, ptr %norm)
  %nf_v = load i32, ptr %nf, align 4
  %ok_np = icmp ne ptr %pairs, null
  %ok_nf = icmp sge i32 %nf_v, 2
  %ok_nm = and i1 %ok_np, %ok_nf
  br i1 %ok_nm, label %sp_named_eval, label %ret_d
sp_named_eval:
  %rgb_nm = call %struct.Vec3f @pbrt_spectrum_pairs_to_rgb_unnorm(ptr %pairs, i32 %nf_v)
  ret %struct.Vec3f %rgb_nm
sp_pairs:
  %sp_cp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 2
  %sp_fp = getelementptr %struct.PbrtParam, ptr %p, i64 0, i32 3
  %sp_c = load i32, ptr %sp_cp, align 4
  %sp_f = load ptr, ptr %sp_fp, align 8
  %ok_spf = icmp ne ptr %sp_f, null
  %sp_ge2 = icmp sge i32 %sp_c, 2
  %do_spr = and i1 %ok_spf, %sp_ge2
  br i1 %do_spr, label %sp_pairs_eval, label %fallback_std
sp_pairs_eval:
  %rgb_pr = call %struct.Vec3f @pbrt_spectrum_pairs_to_rgb_unnorm(ptr %sp_f, i32 %sp_c)
  ret %struct.Vec3f %rgb_pr
fallback_std:
  %std_v = call %struct.Vec3f @pbrt_pl_get_vec3(ptr %pl, ptr %name, %struct.Vec3f %def)
  ret %struct.Vec3f %std_v
ret_d:
  ret %struct.Vec3f %def
}
