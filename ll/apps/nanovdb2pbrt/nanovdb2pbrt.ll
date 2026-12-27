; apps/nanovdb2pbrt/nanovdb2pbrt.ll -- Zero-CRT pure LLVM IR port of pbrt-v4 nanovdb2pbrt.
; Reads NanoVDB v32 (.nvdb) uncompressed & ZIP-compressed FogVolume Float grids
; and emits pbrt-v4 grid medium parameters to stdout.

%struct.LmlByteBuf = type { ptr, i32, i32 }

declare i32 @lml_nanovdb_read_file_status(ptr, ptr, ptr)
declare void @lml_nanovdb_free(ptr)
declare i32 @lml_nanovdb_grid_class(ptr)
declare i32 @lml_nanovdb_grid_type(ptr)
declare void @lml_nanovdb_world_bounds_f64(ptr, ptr, ptr)
declare void @lml_nanovdb_index_bounds(ptr, ptr, ptr)
declare void @lml_nanovdb_accessor_init(ptr, ptr)
declare float @lml_nanovdb_accessor_get(ptr, i32, i32, i32)
declare i32 @lml_nanovdb_accessor_error(ptr)

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare i64 @lml_fs_write(i64, ptr, i64)
declare void @pbrt_err(ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_u64(ptr, i64)
declare void @lml_fmt_f64(ptr, double, i32)

declare void @lml_exit(i32)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare void @lml_buf_clear(ptr)
declare i32 @lml_buf_push_u8(ptr, i8)
declare i32 @lml_buf_push_cstr(ptr, ptr)
declare i32 @lml_buf_push_bytes(ptr, ptr, i32)
declare i32 @lml_str_eq(ptr, ptr)
declare double @llvm.fabs.f64(double)
declare double @llvm.floor.f64(double)

; CLI & error strings
@s_default_grid = private unnamed_addr constant [8 x i8] c"density\00", align 1
@s_opt_grid = private unnamed_addr constant [5 x i8] c"grid\00", align 1
@s_opt_ds = private unnamed_addr constant [11 x i8] c"downsample\00", align 1
@s_opt_help = private unnamed_addr constant [5 x i8] c"help\00", align 1
@s_opt_h = private unnamed_addr constant [2 x i8] c"h\00", align 1
@s_pfx_err = private unnamed_addr constant [15 x i8] c"nanovdb2pbrt: \00", align 1
@s_nl2 = private unnamed_addr constant [3 x i8] c"\0A\0A\00", align 1
@s_usage = private unnamed_addr constant [202 x i8] c"usage: nanovdb2pbrt [<options>] <filename.nvdb>\0A\0AOptions:\0A  --grid <name>        Name of grid to extract. Default: \22density\22\0A  --downsample <n>     Downsample grid by 2^n in each dimension. Default: 0\0A\00", align 1
@s_err_nofilename = private unnamed_addr constant [32 x i8] c"must specify a nanovdb filename\00", align 1
@s_err_negds = private unnamed_addr constant [34 x i8] c"--downsample must be non-negative\00", align 1
@s_err_missingval = private unnamed_addr constant [25 x i8] c"missing value for option\00", align 1
@s_err_emptyval = private unnamed_addr constant [25 x i8] c"invalid value for option\00", align 1
@s_err_badint = private unnamed_addr constant [26 x i8] c"invalid integer parameter\00", align 1
@s_err_unkopt = private unnamed_addr constant [15 x i8] c"unknown option\00", align 1
@s_err_extra = private unnamed_addr constant [20 x i8] c"unexpected argument\00", align 1
@s_err_corrupt = private unnamed_addr constant [43 x i8] c"nanovdb: Corrupt NanoVDB tree node offset\0A\00", align 1
@s_dot_zeros6 = private unnamed_addr constant [8 x i8] c".000000\00", align 1
@s_nan = private unnamed_addr constant [4 x i8] c"NaN\00", align 1
@s_inf = private unnamed_addr constant [4 x i8] c"Inf\00", align 1
@s_err_open0 = private unnamed_addr constant [10 x i8] c"nanovdb: \00", align 1
@s_err_open1 = private unnamed_addr constant [29 x i8] c": Unable to open input file\0A\00", align 1
@s_err_rev = private unnamed_addr constant [42 x i8] c": This nvdb file has reversed endianness\0A\00", align 1
@s_err_magic = private unnamed_addr constant [53 x i8] c": Magic number error: This is not a valid nvdb file\0A\00", align 1
@s_err_ver = private unnamed_addr constant [42 x i8] c": Incompatible NanoVDB version (need 32)\0A\00", align 1
@s_err_meta = private unnamed_addr constant [31 x i8] c": Failed reading GridMetaData\0A\00", align 1
@s_err_blosc = private unnamed_addr constant [53 x i8] c": BLOSC compression codec was disabled during build\0A\00", align 1
@s_err_codec = private unnamed_addr constant [33 x i8] c": Unsupported compression codec\0A\00", align 1
@s_err_write = private unnamed_addr constant [35 x i8] c"nanovdb2pbrt: write output failed\0A\00", align 1
@s_err_unzip = private unnamed_addr constant [29 x i8] c": UNZIP failed on byte size\0A\00", align 1
@s_err_tree = private unnamed_addr constant [33 x i8] c": Failed to read Tree from file\0A\00", align 1
@s_err_notfound0 = private unnamed_addr constant [16 x i8] c": didn't find \22\00", align 1
@s_err_notfound1 = private unnamed_addr constant [9 x i8] c"\22 grid.\0A\00", align 1
@s_err_notfog0 = private unnamed_addr constant [4 x i8] c": \22\00", align 1
@s_err_notfog1 = private unnamed_addr constant [27 x i8] c"\22 isn't a FogVolume grid?\0A\00", align 1
@s_err_notflt1 = private unnamed_addr constant [23 x i8] c"\22 is not a Float grid\0A\00", align 1

; Output strings
@s_out_nx = private unnamed_addr constant [14 x i8] c"\22integer nx\22 \00", align 1
@s_out_ny = private unnamed_addr constant [15 x i8] c" \22integer ny\22 \00", align 1
@s_out_nz = private unnamed_addr constant [16 x i8] c"  \22integer nz\22 \00", align 1
@s_out_p0 = private unnamed_addr constant [17 x i8] c"\0A\09\22point3 p0\22 [ \00", align 1
@s_out_p1 = private unnamed_addr constant [17 x i8] c"] \22point3 p1\22 [ \00", align 1
@s_out_flt0 = private unnamed_addr constant [11 x i8] c"]\0A\09\22float \00", align 1
@s_out_flt1 = private unnamed_addr constant [5 x i8] c"\22 [\0A\00", align 1
@s_out_zero = private unnamed_addr constant [3 x i8] c"0 \00", align 1
@s_out_end = private unnamed_addr constant [3 x i8] c"]\0A\00", align 1

; ============================================================================
; Utilities
; ============================================================================

define internal void @usage_exit(ptr %msg) nounwind {
entry:
  %has_m = icmp ne ptr %msg, null
  br i1 %has_m, label %p_msg, label %p_body
p_msg:
  call void @pbrt_err(ptr @s_pfx_err)
  call void @pbrt_err(ptr %msg)
  call void @pbrt_err(ptr @s_nl2)
  br label %p_body
p_body:
  call void @pbrt_err(ptr @s_usage)
  %rc = select i1 %has_m, i32 1, i32 0
  call void @lml_exit(i32 %rc)
  unreachable
}

define internal void @die_nvdb(ptr %fname, ptr %msg) nounwind {
entry:
  call void @pbrt_err(ptr @s_err_open0)
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr %msg)
  call void @lml_exit(i32 1)
  unreachable
}

define internal i32 @flush_stdout(ptr %buf) nounwind {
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
  %r = call i64 @lml_fs_write(i64 1, ptr %ptr_c, i64 %chunk)
  %bad_lo = icmp sle i64 %r, 0
  %bad_hi = icmp sgt i64 %r, %chunk
  %bad = or i1 %bad_lo, %bad_hi
  br i1 %bad, label %wr_fail, label %wr_adv
wr_adv:
  %off_n = add i64 %off, %r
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
  %is_inf = fcmp oeq double %av, f0x7FF0000000000000
  br i1 %is_inf, label %emit_inf, label %chk_frac
emit_inf:
  %ri = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_inf)
  ret void
chk_frac:
  %lt_2p52 = fcmp olt double %av, f0x4330000000000000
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
  %lt_1e19 = fcmp olt double %av, f0x43E158E460913D00
  br i1 %lt_1e19, label %do_u64, label %scale_huge
do_u64:
  %iu = fptoui double %av to i64
  call void @lml_fmt_u64(ptr %buf, i64 %iu)
  %dz = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_dot_zeros6)
  ret void
scale_huge:
  br label %sh_loop
sh_loop:
  %sv = phi double [ %av, %scale_huge ], [ %sv1, %sh_step ]
  %nz = phi i32 [ 0, %scale_huge ], [ %nz1, %sh_step ]
  %big = fcmp oge double %sv, f0x43ABC16D674EC800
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

; Normalized option match (case-insensitive, ignores '-' and '_' in option name).
; Returns: 0 = no match, 1 = matched (*out_val set), -1 = missing value, -2 = empty value after '='
define internal i32 @match_opt(ptr %argv, i32 %argc, ptr %idx_ptr, ptr %name, ptr %out_val) nounwind {
entry:
  %idx = load i32, ptr %idx_ptr, align 4
  %i64 = sext i32 %idx to i64
  %ap = getelementptr ptr, ptr %argv, i64 %i64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %is_d0 = icmp eq i8 %c0, 45 ; '-'
  br i1 %is_d0, label %skip_d1, label %no
skip_d1:
  %p1 = getelementptr i8, ptr %arg, i64 1
  %c1 = load i8, ptr %p1, align 1
  %is_d1 = icmp eq i8 %c1, 45
  %p2 = getelementptr i8, ptr %arg, i64 2
  %body = select i1 %is_d1, ptr %p2, ptr %p1
  br label %cmp_loop
cmp_loop:
  %pa = phi ptr [ %body, %skip_d1 ], [ %pa_n, %cmp_step ], [ %pa_s, %skip_a ], [ %pa, %skip_b ]
  %pb = phi ptr [ %name, %skip_d1 ], [ %pb_n, %cmp_step ], [ %pb, %skip_a ], [ %pb_s, %skip_b ]
  %ca = load i8, ptr %pa, align 1
  %a_skip0 = icmp eq i8 %ca, 45 ; '-'
  %a_skip1 = icmp eq i8 %ca, 95 ; '_'
  %a_skip = or i1 %a_skip0, %a_skip1
  br i1 %a_skip, label %skip_a, label %chk_b
skip_a:
  %pa_s = getelementptr i8, ptr %pa, i64 1
  br label %cmp_loop
chk_b:
  %cb = load i8, ptr %pb, align 1
  %b_skip0 = icmp eq i8 %cb, 45
  %b_skip1 = icmp eq i8 %cb, 95
  %b_skip = or i1 %b_skip0, %b_skip1
  br i1 %b_skip, label %skip_b, label %chk_end
skip_b:
  %pb_s = getelementptr i8, ptr %pb, i64 1
  br label %cmp_loop
chk_end:
  %b_end = icmp eq i8 %cb, 0
  br i1 %b_end, label %chk_term, label %cmp_chars
cmp_chars:
  %a_end = icmp eq i8 %ca, 0
  %a_eq = icmp eq i8 %ca, 61
  %a_stop = or i1 %a_end, %a_eq
  br i1 %a_stop, label %no, label %cmp_lc
cmp_lc:
  %a_up0 = icmp uge i8 %ca, 65
  %a_up1 = icmp ule i8 %ca, 90
  %a_up = and i1 %a_up0, %a_up1
  %ca_l = add i8 %ca, 32
  %la = select i1 %a_up, i8 %ca_l, i8 %ca
  %b_up0 = icmp uge i8 %cb, 65
  %b_up1 = icmp ule i8 %cb, 90
  %b_up = and i1 %b_up0, %b_up1
  %cb_l = add i8 %cb, 32
  %lb = select i1 %b_up, i8 %cb_l, i8 %cb
  %eq_c = icmp eq i8 %la, %lb
  br i1 %eq_c, label %cmp_step, label %no
cmp_step:
  %pa_n = getelementptr i8, ptr %pa, i64 1
  %pb_n = getelementptr i8, ptr %pb, i64 1
  br label %cmp_loop
chk_term:
  %is_eq = icmp eq i8 %ca, 61 ; '='
  br i1 %is_eq, label %eq_val, label %chk_nul
eq_val:
  %vp = getelementptr i8, ptr %pa, i64 1
  %vc0 = load i8, ptr %vp, align 1
  %v_emp = icmp eq i8 %vc0, 0
  br i1 %v_emp, label %empty_v, label %st_eq
st_eq:
  store ptr %vp, ptr %out_val, align 8
  ret i32 1
empty_v:
  ret i32 -2
chk_nul:
  %is_nul = icmp eq i8 %ca, 0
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
  %nv0 = load i8, ptr %nv, align 1
  %nv_emp = icmp eq i8 %nv0, 0
  br i1 %nv_emp, label %empty_v, label %st_nv
st_nv:
  store ptr %nv, ptr %out_val, align 8
  ret i32 1
missing:
  ret i32 -1
no:
  ret i32 0
}

; ============================================================================
; Entrypoint
; ============================================================================

define dso_local i32 @pbrt_entry() nounwind {
entry:
  %idx = alloca i32, align 4
  %opt_val = alloca ptr, align 8
  %endp = alloca ptr, align 8
  %tmp_i64 = alloca i64, align 8
  %grid = alloca [14 x i64], align 8 ; LmlNanoVDBGrid
  %acc = alloca [9 x i64], align 8 ; LmlNanoVDBAccessor
  %world = alloca [6 x double], align 8
  %bounds = alloca [6 x i32], align 4
  %obuf = alloca %struct.LmlByteBuf, align 8

  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  store i32 1, ptr %idx, align 4
  br label %arg_loop

arg_loop:
  %fname = phi ptr [ null, %entry ], [ %fname_n, %arg_next ]
  %gname = phi ptr [ @s_default_grid, %entry ], [ %gname_n, %arg_next ]
  %ds = phi i32 [ 0, %entry ], [ %ds_n, %arg_next ]
  %ci = load i32, ptr %idx, align 4
  %amore = icmp slt i32 %ci, %argc
  br i1 %amore, label %arg_body, label %args_done

arg_body:
  %ci64 = sext i32 %ci to i64
  %ap = getelementptr ptr, ptr %argv, i64 %ci64
  %arg = load ptr, ptr %ap, align 8
  %c0 = load i8, ptr %arg, align 1
  %is_opt = icmp eq i8 %c0, 45 ; '-'
  br i1 %is_opt, label %parse_opt, label %pos_arg

pos_arg:
  %has_fn = icmp ne ptr %fname, null
  br i1 %has_fn, label %extra_arg, label %arg_next_fn
extra_arg:
  call void @usage_exit(ptr @s_err_extra)
  unreachable
arg_next_fn:
  br label %arg_next

parse_opt:
  ; Check --help / -h
  %p1 = getelementptr i8, ptr %arg, i64 1
  %c1 = load i8, ptr %p1, align 1
  %is_d1 = icmp eq i8 %c1, 45
  %p2 = getelementptr i8, ptr %arg, i64 2
  %obody = select i1 %is_d1, ptr %p2, ptr %p1
  %eq_help = call i32 @lml_str_eq(ptr %obody, ptr @s_opt_help)
  %eq_h = call i32 @lml_str_eq(ptr %obody, ptr @s_opt_h)
  %any_h = or i32 %eq_help, %eq_h
  %is_h = icmp ne i32 %any_h, 0
  br i1 %is_h, label %show_help, label %chk_grid_opt
show_help:
  call void @usage_exit(ptr null)
  unreachable

chk_grid_opt:
  %mg = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_grid, ptr %opt_val)
  %mg_emp = icmp eq i32 %mg, -2
  br i1 %mg_emp, label %err_empty, label %mg_chk_m
mg_chk_m:
  %mg_miss = icmp slt i32 %mg, 0
  br i1 %mg_miss, label %err_miss, label %mg_chk
mg_chk:
  %mg_hit = icmp sgt i32 %mg, 0
  br i1 %mg_hit, label %take_grid, label %chk_ds_opt
take_grid:
  %new_g = load ptr, ptr %opt_val, align 8
  br label %arg_next

chk_ds_opt:
  %md = call i32 @match_opt(ptr %argv, i32 %argc, ptr %idx, ptr @s_opt_ds, ptr %opt_val)
  %md_emp = icmp eq i32 %md, -2
  br i1 %md_emp, label %err_empty, label %md_chk_m
md_chk_m:
  %md_miss = icmp slt i32 %md, 0
  br i1 %md_miss, label %err_miss, label %md_chk
md_chk:
  %md_hit = icmp sgt i32 %md, 0
  br i1 %md_hit, label %take_ds, label %unknown_opt
take_ds:
  %dsv = load ptr, ptr %opt_val, align 8
  %ds_ok = call i32 @lml_parse_i64(ptr %dsv, ptr %endp, ptr %tmp_i64)
  %ds_bad0 = icmp eq i32 %ds_ok, 0
  br i1 %ds_bad0, label %err_badint, label %chk_ds_end
chk_ds_end:
  %dsep = load ptr, ptr %endp, align 8
  %dsec = load i8, ptr %dsep, align 1
  %ds_trail = icmp ne i8 %dsec, 0
  %dsv64 = load i64, ptr %tmp_i64, align 8
  %ds_lo = icmp slt i64 %dsv64, -2147483648
  %ds_hi = icmp sgt i64 %dsv64, 2147483647
  %ds_oor = or i1 %ds_lo, %ds_hi
  %ds_bad = or i1 %ds_trail, %ds_oor
  %ds_val = trunc i64 %dsv64 to i32
  br i1 %ds_bad, label %err_badint, label %arg_next
err_empty:
  call void @usage_exit(ptr @s_err_emptyval)
  unreachable
err_miss:
  call void @usage_exit(ptr @s_err_missingval)
  unreachable
err_badint:
  call void @usage_exit(ptr @s_err_badint)
  unreachable
unknown_opt:
  call void @usage_exit(ptr @s_err_unkopt)
  unreachable

arg_next:
  %fname_n = phi ptr [ %arg, %arg_next_fn ], [ %fname, %take_grid ], [ %fname, %chk_ds_end ]
  %gname_n = phi ptr [ %gname, %arg_next_fn ], [ %new_g, %take_grid ], [ %gname, %chk_ds_end ]
  %ds_n = phi i32 [ %ds, %arg_next_fn ], [ %ds, %take_grid ], [ %ds_val, %chk_ds_end ]
  %ci_cur = load i32, ptr %idx, align 4
  %ci_nxt = add i32 %ci_cur, 1
  store i32 %ci_nxt, ptr %idx, align 4
  br label %arg_loop

args_done:
  %no_fn = icmp eq ptr %fname, null
  br i1 %no_fn, label %err_nofn, label %chk_ds_nonneg
err_nofn:
  call void @usage_exit(ptr @s_err_nofilename)
  unreachable
chk_ds_nonneg:
  %ds_neg = icmp slt i32 %ds, 0
  br i1 %ds_neg, label %err_negds, label %do_read
err_negds:
  call void @usage_exit(ptr @s_err_negds)
  unreachable

do_read:
  %status = call i32 @lml_nanovdb_read_file_status(ptr %fname, ptr %gname, ptr %grid)
  switch i32 %status, label %err_tree [
    i32 1, label %chk_cls
    i32 0, label %err_notfound
    i32 -1, label %err_open1
    i32 -2, label %err_rev
    i32 -3, label %err_magic
    i32 -4, label %err_ver
    i32 -5, label %err_meta
    i32 -6, label %err_blosc
    i32 -7, label %err_codec
    i32 -8, label %err_unzip
  ]
err_open1:
  br label %read_failed
err_rev:
  br label %read_failed
err_magic:
  br label %read_failed
err_ver:
  br label %read_failed
err_meta:
  br label %read_failed
err_blosc:
  br label %read_failed
err_codec:
  br label %read_failed
err_unzip:
  br label %read_failed
err_tree:
  br label %read_failed
read_failed:
  %msg = phi ptr [ @s_err_tree, %err_tree ], [ @s_err_open1, %err_open1 ], [ @s_err_rev, %err_rev ], [ @s_err_magic, %err_magic ], [ @s_err_ver, %err_ver ], [ @s_err_meta, %err_meta ], [ @s_err_blosc, %err_blosc ], [ @s_err_codec, %err_codec ], [ @s_err_unzip, %err_unzip ]
  call void @die_nvdb(ptr %fname, ptr %msg)
  unreachable
err_notfound:
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_err_notfound0)
  call void @pbrt_err(ptr %gname)
  call void @pbrt_err(ptr @s_err_notfound1)
  ret i32 1

chk_cls:
  %gclass = call i32 @lml_nanovdb_grid_class(ptr %grid)
  %gtype = call i32 @lml_nanovdb_grid_type(ptr %grid)
  %is_fog = icmp eq i32 %gclass, 2
  %is_unk = icmp eq i32 %gclass, 0
  %ok_cls = or i1 %is_fog, %is_unk
  br i1 %ok_cls, label %chk_type, label %err_notfog
err_notfog:
  call void @lml_nanovdb_free(ptr %grid)
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_err_notfog0)
  call void @pbrt_err(ptr %gname)
  call void @pbrt_err(ptr @s_err_notfog1)
  ret i32 1
chk_type:
  %is_flt = icmp eq i32 %gtype, 1
  br i1 %is_flt, label %init_acc, label %err_notflt
err_notflt:
  call void @lml_nanovdb_free(ptr %grid)
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_err_notfog0)
  call void @pbrt_err(ptr %gname)
  call void @pbrt_err(ptr @s_err_notflt1)
  ret i32 1

init_acc:
  call void @lml_nanovdb_accessor_init(ptr %acc, ptr %grid)
  ; PBRT rounds bounds to float before formatting them as doubles.
  %wb0p = getelementptr double, ptr %world, i64 0
  %wb1p = getelementptr double, ptr %world, i64 1
  %wb2p = getelementptr double, ptr %world, i64 2
  %wb3p = getelementptr double, ptr %world, i64 3
  %wb4p = getelementptr double, ptr %world, i64 4
  %wb5p = getelementptr double, ptr %world, i64 5
  call void @lml_nanovdb_world_bounds_f64(ptr %grid, ptr %wb0p, ptr %wb3p)
  %wb0d = load double, ptr %wb0p, align 1
  %wb1d = load double, ptr %wb1p, align 1
  %wb2d = load double, ptr %wb2p, align 1
  %wb3d = load double, ptr %wb3p, align 1
  %wb4d = load double, ptr %wb4p, align 1
  %wb5d = load double, ptr %wb5p, align 1
  %wb0f = fptrunc double %wb0d to float
  %wb1f = fptrunc double %wb1d to float
  %wb2f = fptrunc double %wb2d to float
  %wb3f = fptrunc double %wb3d to float
  %wb4f = fptrunc double %wb4d to float
  %wb5f = fptrunc double %wb5d to float
  %p0x = fpext float %wb0f to double
  %p0y = fpext float %wb1f to double
  %p0z = fpext float %wb2f to double
  %p1x = fpext float %wb3f to double
  %p1y = fpext float %wb4f to double
  %p1z = fpext float %wb5f to double

  %ix0p = getelementptr i32, ptr %bounds, i64 0
  %iy0p = getelementptr i32, ptr %bounds, i64 1
  %iz0p = getelementptr i32, ptr %bounds, i64 2
  %ix1p = getelementptr i32, ptr %bounds, i64 3
  %iy1p = getelementptr i32, ptr %bounds, i64 4
  %iz1p = getelementptr i32, ptr %bounds, i64 5
  call void @lml_nanovdb_index_bounds(ptr %grid, ptr %ix0p, ptr %ix1p)
  %x0_32 = load i32, ptr %ix0p, align 1
  %y0_32 = load i32, ptr %iy0p, align 1
  %z0_32 = load i32, ptr %iz0p, align 1
  %ix1m_32 = load i32, ptr %ix1p, align 1
  %iy1m_32 = load i32, ptr %iy1p, align 1
  %iz1m_32 = load i32, ptr %iz1p, align 1
  %x0 = sext i32 %x0_32 to i64
  %y0 = sext i32 %y0_32 to i64
  %z0 = sext i32 %z0_32 to i64
  %ix1m = sext i32 %ix1m_32 to i64
  %iy1m = sext i32 %iy1m_32 to i64
  %iz1m = sext i32 %iz1m_32 to i64
  %bad_bx = icmp sgt i64 %x0, %ix1m
  %bad_by = icmp sgt i64 %y0, %iy1m
  %bad_bz = icmp sgt i64 %z0, %iz1m
  %bad_b0 = or i1 %bad_bx, %bad_by
  %bad_bb = or i1 %bad_b0, %bad_bz
  br i1 %bad_bb, label %err_bbox, label %emit_hdr
err_bbox:
  call void @lml_nanovdb_free(ptr %grid)
  call void @die_nvdb(ptr %fname, ptr @s_err_tree)
  unreachable
emit_hdr:
  %x1 = add i64 %ix1m, 1
  %y1 = add i64 %iy1m, 1
  %z1 = add i64 %iz1m, 1

  %ds_pos = icmp sgt i32 %ds, 0
  %ds_gt30 = icmp sgt i32 %ds, 30
  %ds_cap = select i1 %ds_gt30, i32 30, i32 %ds
  %ds_sh = zext i32 %ds_cap to i64
  %step_sh = shl i64 1, %ds_sh
  %step = select i1 %ds_pos, i64 %step_sh, i64 1
  %step_m1 = sub i64 %step, 1
  %step_is1 = icmp eq i64 %step, 1

  %nx0 = sub i64 %x1, %x0
  %nx1 = add i64 %nx0, 1
  %nx2 = add i64 %nx1, %step_m1
  %nx64 = sdiv i64 %nx2, %step
  %ny0 = sub i64 %y1, %y0
  %ny1 = add i64 %ny0, 1
  %ny2 = add i64 %ny1, %step_m1
  %ny64 = sdiv i64 %ny2, %step
  %nz0 = sub i64 %z1, %z0
  %nz1 = add i64 %nz0, 1
  %nz2 = add i64 %nz1, %step_m1
  %nz64 = sdiv i64 %nz2, %step

  call void @lml_buf_init(ptr %obuf)
  %s0 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_nx)
  call void @lml_fmt_i64(ptr %obuf, i64 %nx64)
  %s1 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_ny)
  call void @lml_fmt_i64(ptr %obuf, i64 %ny64)
  %s2 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_nz)
  call void @lml_fmt_i64(ptr %obuf, i64 %nz64)
  %s3 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_p0)
  call void @fmt_f64_fixed6(ptr %obuf, double %p0x)
  %sp0 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @fmt_f64_fixed6(ptr %obuf, double %p0y)
  %sp1 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @fmt_f64_fixed6(ptr %obuf, double %p0z)
  %sp2 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  %s4 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_p1)
  call void @fmt_f64_fixed6(ptr %obuf, double %p1x)
  %sp3 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @fmt_f64_fixed6(ptr %obuf, double %p1y)
  %sp4 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  call void @fmt_f64_fixed6(ptr %obuf, double %p1z)
  %sp5 = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  %s5 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_flt0)
  %s6 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr %gname)
  %s7 = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_flt1)

  %olp = getelementptr %struct.LmlByteBuf, ptr %obuf, i64 0, i32 1
  br label %z_loop

z_loop:
  %z = phi i64 [ %z0, %emit_hdr ], [ %z_n, %z_next ]
  %cnt_z = phi i64 [ 0, %emit_hdr ], [ %cnt_y_end, %z_next ]
  %zmore = icmp sle i64 %z, %z1
  br i1 %zmore, label %y_loop, label %finish

y_loop:
  %y = phi i64 [ %y0, %z_loop ], [ %y_n, %y_next ]
  %cnt_y = phi i64 [ %cnt_z, %z_loop ], [ %cnt_x_end, %y_next ]
  %ymore = icmp sle i64 %y, %y1
  br i1 %ymore, label %x_loop, label %z_next

x_loop:
  %x = phi i64 [ %x0, %y_loop ], [ %x_n, %x_next ]
  %cnt = phi i64 [ %cnt_y, %y_loop ], [ %cnt1, %x_next ]
  %xmore = icmp sle i64 %x, %x1
  br i1 %xmore, label %x_body, label %y_next

x_body:
  br i1 %step_is1, label %get_single, label %box_prep

get_single:
  %x32 = trunc i64 %x to i32
  %y32 = trunc i64 %y to i32
  %z32 = trunc i64 %z to i32
  %d_raw = call float @lml_nanovdb_accessor_get(ptr %acc, i32 %x32, i32 %y32, i32 %z32)
  %err = call i32 @lml_nanovdb_accessor_error(ptr %acc)
  %corrupt = icmp ne i32 %err, 0
  br i1 %corrupt, label %bad_tree, label %raw_ok

raw_ok:
  br label %emit_value

box_prep:
  %ze0 = add i64 %z, %step_m1
  %ze_gt = icmp sgt i64 %ze0, %z1
  %ze = select i1 %ze_gt, i64 %z1, i64 %ze0
  %ye0 = add i64 %y, %step_m1
  %ye_gt = icmp sgt i64 %ye0, %y1
  %ye = select i1 %ye_gt, i64 %y1, i64 %ye0
  %xe0 = add i64 %x, %step_m1
  %xe_gt = icmp sgt i64 %xe0, %x1
  %xe = select i1 %xe_gt, i64 %x1, i64 %xe0
  br label %bz_loop

bz_loop:
  %zz = phi i64 [ %z, %box_prep ], [ %zz_n, %bz_next ]
  %acc_z = phi double [ 0.0, %box_prep ], [ %acc_y_end, %bz_next ]
  %nb_z = phi i64 [ 0, %box_prep ], [ %nb_y_end, %bz_next ]
  %zz_more = icmp sle i64 %zz, %ze
  br i1 %zz_more, label %by_loop, label %box_done

by_loop:
  %yy = phi i64 [ %y, %bz_loop ], [ %yy_n, %by_next ]
  %acc_y = phi double [ %acc_z, %bz_loop ], [ %acc_x_end, %by_next ]
  %nb_y = phi i64 [ %nb_z, %bz_loop ], [ %nb_x_end, %by_next ]
  %yy_more = icmp sle i64 %yy, %ye
  br i1 %yy_more, label %bx_loop, label %bz_next

bx_loop:
  %xx = phi i64 [ %x, %by_loop ], [ %xx_n, %bx_next ]
  %acc_x = phi double [ %acc_y, %by_loop ], [ %acc_x1, %bx_next ]
  %nb_x = phi i64 [ %nb_y, %by_loop ], [ %nb_x1, %bx_next ]
  %xx_more = icmp sle i64 %xx, %xe
  br i1 %xx_more, label %bx_body, label %by_next

bx_body:
  %xx32 = trunc i64 %xx to i32
  %yy32 = trunc i64 %yy to i32
  %zz32 = trunc i64 %zz to i32
  %bv = call float @lml_nanovdb_accessor_get(ptr %acc, i32 %xx32, i32 %yy32, i32 %zz32)
  %berr = call i32 @lml_nanovdb_accessor_error(ptr %acc)
  %bcorrupt = icmp ne i32 %berr, 0
  br i1 %bcorrupt, label %bad_tree, label %bx_next

bx_next:
  %bv_d = fpext float %bv to double
  %acc_x1 = fadd double %acc_x, %bv_d
  %nb_x1 = add i64 %nb_x, 1
  %xx_n = add i64 %xx, 1
  br label %bx_loop

by_next:
  %acc_x_end = phi double [ %acc_x, %bx_loop ]
  %nb_x_end = phi i64 [ %nb_x, %bx_loop ]
  %yy_n = add i64 %yy, 1
  br label %by_loop

bz_next:
  %acc_y_end = phi double [ %acc_y, %by_loop ]
  %nb_y_end = phi i64 [ %nb_y, %by_loop ]
  %zz_n = add i64 %zz, 1
  br label %bz_loop

box_done:
  %has_box = icmp sgt i64 %nb_z, 0
  %nb_d = sitofp i64 %nb_z to double
  %avg_d = fdiv double %acc_z, %nb_d
  %avg_f = fptrunc double %avg_d to float
  %d_box = select i1 %has_box, float %avg_f, float 0.0
  br label %emit_value

bad_tree:
  call void @lml_buf_free(ptr %obuf)
  call void @lml_nanovdb_free(ptr %grid)
  call void @pbrt_err(ptr @s_err_corrupt)
  ret i32 1
emit_value:
  %d = phi float [ %d_raw, %raw_ok ], [ %d_box, %box_done ]
  %is_z = fcmp oeq float %d, 0.0
  br i1 %is_z, label %emit_z, label %emit_f
emit_z:
  %ez = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_zero)
  br label %chk_nl
emit_f:
  %dd = fpext float %d to double
  call void @fmt_f64_fixed6(ptr %obuf, double %dd)
  %es = call i32 @lml_buf_push_u8(ptr %obuf, i8 32)
  br label %chk_nl
chk_nl:
  %rem20 = urem i64 %cnt, 20
  %do_nl = icmp eq i64 %rem20, 19
  br i1 %do_nl, label %emit_nl, label %chk_fl
emit_nl:
  %en = call i32 @lml_buf_push_u8(ptr %obuf, i8 10)
  br label %chk_fl
chk_fl:
  %olen = load i32, ptr %olp, align 4
  %big = icmp sge i32 %olen, 65536
  br i1 %big, label %do_fl, label %x_next
do_fl:
  %fl_ok = call i32 @flush_stdout(ptr %obuf)
  %fl_bad = icmp eq i32 %fl_ok, 0
  br i1 %fl_bad, label %fail_write, label %x_next
x_next:
  %cnt1 = add i64 %cnt, 1
  %x_n = add i64 %x, %step
  br label %x_loop

y_next:
  %cnt_x_end = phi i64 [ %cnt, %x_loop ]
  %y_n = add i64 %y, %step
  br label %y_loop

z_next:
  %cnt_y_end = phi i64 [ %cnt_y, %y_loop ]
  %z_n = add i64 %z, %step
  br label %z_loop

finish:
  %se_end = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_end)
  %fl_end = call i32 @flush_stdout(ptr %obuf)
  %fl_end_bad = icmp eq i32 %fl_end, 0
  br i1 %fl_end_bad, label %fail_write, label %finish_ok
fail_write:
  call void @pbrt_err(ptr @s_err_write)
  call void @lml_buf_free(ptr %obuf)
  call void @lml_nanovdb_free(ptr %grid)
  ret i32 1
finish_ok:
  call void @lml_buf_free(ptr %obuf)
  call void @lml_nanovdb_free(ptr %grid)
  ret i32 0
}
