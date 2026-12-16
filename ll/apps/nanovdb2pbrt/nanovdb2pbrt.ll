; apps/nanovdb2pbrt/nanovdb2pbrt.ll -- Zero-CRT pure LLVM IR port of pbrt-v4 nanovdb2pbrt.
; Reads NanoVDB v32 (.nvdb) uncompressed & ZIP-compressed FogVolume Float grids
; and emits pbrt-v4 grid medium parameters to stdout.

%struct.LmlByteBuf = type { ptr, i32, i32 }
%struct.SegMeta = type { i64, i64, i64, ptr } ; gridSize, fileSize, nameKey, namePtr
%struct.NvdbGrid = type {
  ptr,   ; 0: raw buffer
  i64,   ; 1: buffer size
  i64,   ; 2: rootOffset
  float, ; 3: background
  ptr,   ; 4: hash keys (u64*)
  ptr,   ; 5: hash vals (i32*, -1=empty)
  i64    ; 6: hash mask (cap - 1)
}
%struct.NvdbAcc = type {
  ptr, ; 0: NvdbGrid*
  i32, i32, i32, ; 1..3: leafKeyX, Y, Z
  i32, i32, i32, ; 4..6: lowerKeyX, Y, Z
  i32, i32, i32, ; 7..9: upperKeyX, Y, Z
  i64, i64, i64  ; 10..12: leaf, lower, upper offsets
}

declare i32 @lml_os_argc()
declare ptr @lml_os_argv()
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_read(i64, ptr, i64)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i64 @lml_fs_seek(i64, i64, i32)
declare i32 @lml_fs_close(i64)
declare void @pbrt_err(ptr)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_u64(ptr, i64)
declare void @lml_fmt_f64(ptr, double, i32)
declare i64 @lml_mix_bits(i64)
declare i32 @lml_zlib_decompress(ptr, i64, ptr, i64, ptr)

declare ptr @lml_alloc_zero(i64)
declare void @lml_free(ptr)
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
declare { i64, i1 } @llvm.sadd.with.overflow.i64(i64, i64)

; CLI & error strings
@s_default_grid = private unnamed_addr constant [8 x i8] c"density\00", align 1
@s_opt_grid = private unnamed_addr constant [5 x i8] c"grid\00", align 1
@s_opt_ds = private unnamed_addr constant [11 x i8] c"downsample\00", align 1
@s_opt_help = private unnamed_addr constant [5 x i8] c"help\00", align 1
@s_opt_h = private unnamed_addr constant [2 x i8] c"h\00", align 1
@s_pfx_err = private unnamed_addr constant [15 x i8] c"nanovdb2pbrt: \00", align 1
@s_nl2 = private unnamed_addr constant [3 x i8] c"\0A\0A\00", align 1
@s_usage = private unnamed_addr constant [126 x i8] c"usage: nanovdb2pbrt [<options>] <filename.nvdb>\0A\0AOptions:\0A  --grid <name>        Name of grid to extract. Default: \22density\22\0A\00", align 1
@s_err_nofilename = private unnamed_addr constant [32 x i8] c"must specify a nanovdb filename\00", align 1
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

; Reads up to n bytes; returns exact number of bytes read (0 on immediate EOF)
define internal i64 @read_at_least(i64 %fd, ptr %buf, i64 %n) nounwind {
entry:
  br label %loop
loop:
  %tot = phi i64 [ 0, %entry ], [ %tot1, %step ]
  %done = icmp sge i64 %tot, %n
  br i1 %done, label %ret_tot, label %step
step:
  %rem = sub i64 %n, %tot
  %dst = getelementptr i8, ptr %buf, i64 %tot
  %got = call i64 @lml_fs_read(i64 %fd, ptr %dst, i64 %rem)
  %eof = icmp sle i64 %got, 0
  %tot1 = add i64 %tot, %got
  br i1 %eof, label %ret_eof, label %loop
ret_eof:
  ret i64 %tot
ret_tot:
  ret i64 %tot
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

; nanovdb::io::stringHash()
define internal i64 @nvdb_string_hash(ptr %s) nounwind memory(read) {
entry:
  br label %loop
loop:
  %p = phi ptr [ %s, %entry ], [ %p1, %step ]
  %h = phi i64 [ 0, %entry ], [ %h2, %step ]
  %c8 = load i8, ptr %p, align 1
  %is0 = icmp eq i8 %c8, 0
  br i1 %is0, label %done, label %step
step:
  %ov = lshr i64 %h, 56
  %h1 = mul i64 %h, 67
  %c64 = zext i8 %c8 to i64
  %co = add i64 %c64, %ov
  %h2 = add i64 %h1, %co
  %p1 = getelementptr i8, ptr %p, i64 1
  br label %loop
done:
  ret i64 %h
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
  br i1 %is_inf, label %emit_inf, label %chk_frac
emit_inf:
  %ri = call i32 @lml_buf_push_cstr(ptr %buf, ptr @s_inf)
  ret void
chk_frac:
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
  %lt_1e19 = fcmp olt double %av, 0x43E158E460913D00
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
  %big = fcmp oge double %sv, 0x43ABC16D674EC800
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
; NanoVDB Reader & Grid Accessor
; ============================================================================

define internal ptr @nvdb_read_payload(i64 %fd, i64 %grid_size, i16 %codec, ptr %fname) nounwind {
entry:
  %sz_buf = alloca i64, align 8
  %out_len = alloca i64, align 8
  %bad_gs = icmp sle i64 %grid_size, 0
  br i1 %bad_gs, label %bad_alloc, label %do_alloc
bad_alloc:
  call void @die_nvdb(ptr %fname, ptr @s_err_tree)
  unreachable
do_alloc:
  %data = call ptr @lml_alloc_zero(i64 %grid_size)
  %null_d = icmp eq ptr %data, null
  br i1 %null_d, label %bad_alloc, label %chk_codec
chk_codec:
  %c32 = zext i16 %codec to i32
  switch i32 %c32, label %bad_codec [
    i32 0, label %raw
    i32 1, label %zip
    i32 2, label %blosc
  ]
bad_codec:
  call void @lml_free(ptr %data)
  call void @die_nvdb(ptr %fname, ptr @s_err_codec)
  unreachable
blosc:
  call void @lml_free(ptr %data)
  call void @die_nvdb(ptr %fname, ptr @s_err_blosc)
  unreachable
zip:
  %got8 = call i64 @read_at_least(i64 %fd, ptr %sz_buf, i64 8)
  %ok8 = icmp eq i64 %got8, 8
  br i1 %ok8, label %zip_rd, label %zip_fail_rd
zip_rd:
  %csz = load i64, ptr %sz_buf, align 8
  %bad_csz = icmp sle i64 %csz, 0
  br i1 %bad_csz, label %zip_fail_rd, label %zip_alloc
zip_alloc:
  %tmp = call ptr @lml_alloc_zero(i64 %csz)
  %null_t = icmp eq ptr %tmp, null
  br i1 %null_t, label %zip_fail_rd, label %zip_rd2
zip_rd2:
  %got_c = call i64 @read_at_least(i64 %fd, ptr %tmp, i64 %csz)
  %ok_c = icmp eq i64 %got_c, %csz
  br i1 %ok_c, label %zip_inf, label %zip_fail_c
zip_fail_c:
  call void @lml_free(ptr %tmp)
  br label %zip_fail_rd
zip_fail_rd:
  call void @lml_free(ptr %data)
  call void @die_nvdb(ptr %fname, ptr @s_err_tree)
  unreachable
zip_inf:
  store i64 0, ptr %out_len, align 8
  %z_ok = call i32 @lml_zlib_decompress(ptr %tmp, i64 %csz, ptr %data, i64 %grid_size, ptr %out_len)
  call void @lml_free(ptr %tmp)
  %olen = load i64, ptr %out_len, align 8
  %z_good = icmp ne i32 %z_ok, 0
  %sz_good = icmp eq i64 %olen, %grid_size
  %all_ok = and i1 %z_good, %sz_good
  br i1 %all_ok, label %ret_data, label %zip_fail_sz
zip_fail_sz:
  call void @lml_free(ptr %data)
  call void @die_nvdb(ptr %fname, ptr @s_err_unzip)
  unreachable
raw:
  %got_r = call i64 @read_at_least(i64 %fd, ptr %data, i64 %grid_size)
  %ok_r = icmp eq i64 %got_r, %grid_size
  br i1 %ok_r, label %ret_data, label %raw_fail
raw_fail:
  call void @lml_free(ptr %data)
  call void @die_nvdb(ptr %fname, ptr @s_err_tree)
  unreachable
ret_data:
  ret ptr %data
}

; Reads matching grid from filename; returns raw buffer (and stores size in *out_size), or null if not found.
define internal ptr @nvdb_read_grid(ptr %fname, ptr %grid_name, ptr %out_size) nounwind {
entry:
  %seghdr = alloca [16 x i8], align 8
  %mdbuf = alloca [176 x i8], align 8
  %fd = call i64 @lml_fs_open(ptr %fname, i32 0, i32 0)
  %bad_fd = icmp slt i64 %fd, 0
  br i1 %bad_fd, label %fail_open, label %start
fail_open:
  call void @die_nvdb(ptr %fname, ptr @s_err_open1)
  unreachable
start:
  %target_key = call i64 @nvdb_string_hash(ptr %grid_name)
  br label %seg_loop

seg_loop:
  %hn = call i64 @read_at_least(i64 %fd, ptr %seghdr, i64 16)
  %is_eof = icmp eq i64 %hn, 0
  br i1 %is_eof, label %not_found, label %chk_seg
chk_seg:
  %short_h = icmp slt i64 %hn, 16
  br i1 %short_h, label %bad_magic, label %rd_fields
rd_fields:
  %magic = load i64, ptr %seghdr, align 8
  %vp = getelementptr i8, ptr %seghdr, i64 8
  %version = load i32, ptr %vp, align 4
  %gcp = getelementptr i8, ptr %seghdr, i64 12
  %gcnt16 = load i16, ptr %gcp, align 2
  %cp = getelementptr i8, ptr %seghdr, i64 14
  %codec = load i16, ptr %cp, align 2
  ; Magic = 0x304244566f6e614e = 3477417000310825294
  %ok_m = icmp eq i64 %magic, 3477417000310825294
  br i1 %ok_m, label %chk_ver, label %chk_rev
chk_rev:
  ; Reversed = 0x4e616e6f56444230 = 5647916832167051824
  %is_rev = icmp eq i64 %magic, 5647916832167051824
  br i1 %is_rev, label %bad_rev, label %bad_magic
bad_rev:
  %_lml_cl_1 = call i32 @lml_fs_close(i64 %fd)
  call void @die_nvdb(ptr %fname, ptr @s_err_rev)
  unreachable
bad_magic:
  %_lml_cl_2 = call i32 @lml_fs_close(i64 %fd)
  call void @die_nvdb(ptr %fname, ptr @s_err_magic)
  unreachable
chk_ver:
  %maj0 = lshr i32 %version, 21
  %maj = and i32 %maj0, 2047
  %ok_v = icmp eq i32 %maj, 32
  br i1 %ok_v, label %rd_metas, label %bad_ver
bad_ver:
  %_lml_cl_3 = call i32 @lml_fs_close(i64 %fd)
  call void @die_nvdb(ptr %fname, ptr @s_err_ver)
  unreachable

rd_metas:
  %gcnt = zext i16 %gcnt16 to i64
  %m_bytes0 = mul i64 %gcnt, 32 ; sizeof(SegMeta) = 32
  %m_z = icmp eq i64 %m_bytes0, 0
  %m_bytes = select i1 %m_z, i64 32, i64 %m_bytes0
  %metas = call ptr @lml_alloc_zero(i64 %m_bytes)
  %metas_null = icmp eq ptr %metas, null
  br i1 %metas_null, label %bad_meta_alloc, label %meta_loop
bad_meta_alloc:
  %_lml_cl_ma = call i32 @lml_fs_close(i64 %fd)
  call void @die_nvdb(ptr %fname, ptr @s_err_meta)
  unreachable

meta_loop:
  %mi = phi i64 [ 0, %rd_metas ], [ %mi1, %meta_next ]
  %mmore = icmp ult i64 %mi, %gcnt
  br i1 %mmore, label %meta_body, label %search_meta
meta_body:
  %mn = call i64 @read_at_least(i64 %fd, ptr %mdbuf, i64 176)
  %mok = icmp eq i64 %mn, 176
  br i1 %mok, label %meta_name, label %bad_meta
meta_name:
  %gs = load i64, ptr %mdbuf, align 8
  %fsp = getelementptr i8, ptr %mdbuf, i64 8
  %fs = load i64, ptr %fsp, align 8
  %fs_neg = icmp slt i64 %fs, 0
  br i1 %fs_neg, label %bad_meta, label %meta_rd_name
meta_rd_name:
  %nkp = getelementptr i8, ptr %mdbuf, i64 16
  %nk = load i64, ptr %nkp, align 8
  %nsp = getelementptr i8, ptr %mdbuf, i64 136
  %ns32 = load i32, ptr %nsp, align 4
  %ns = zext i32 %ns32 to i64
  %ns_p1 = add i64 %ns, 1
  %nbuf = call ptr @lml_alloc_zero(i64 %ns_p1)
  %nb_null = icmp eq ptr %nbuf, null
  br i1 %nb_null, label %bad_meta, label %rd_name_go
rd_name_go:
  %nn = call i64 @read_at_least(i64 %fd, ptr %nbuf, i64 %ns)
  %nok = icmp eq i64 %nn, %ns
  br i1 %nok, label %meta_store, label %bad_meta_nbuf
bad_meta_nbuf:
  call void @lml_free(ptr %nbuf)
  br label %bad_meta
bad_meta:
  br label %free_bm_loop
free_bm_loop:
  %bmi = phi i64 [ 0, %bad_meta ], [ %bmi1, %free_bm_body ]
  %bmmore = icmp ult i64 %bmi, %mi
  br i1 %bmmore, label %free_bm_body, label %free_bm_done
free_bm_body:
  %bme = getelementptr %struct.SegMeta, ptr %metas, i64 %bmi, i32 3
  %bmnp = load ptr, ptr %bme, align 8
  call void @lml_free(ptr %bmnp)
  %bmi1 = add i64 %bmi, 1
  br label %free_bm_loop
free_bm_done:
  call void @lml_free(ptr %metas)
  %_lml_cl_4 = call i32 @lml_fs_close(i64 %fd)
  call void @die_nvdb(ptr %fname, ptr @s_err_meta)
  unreachable
meta_store:
  %me = getelementptr %struct.SegMeta, ptr %metas, i64 %mi
  %me0 = getelementptr %struct.SegMeta, ptr %me, i64 0, i32 0
  %me1 = getelementptr %struct.SegMeta, ptr %me, i64 0, i32 1
  %me2 = getelementptr %struct.SegMeta, ptr %me, i64 0, i32 2
  %me3 = getelementptr %struct.SegMeta, ptr %me, i64 0, i32 3
  store i64 %gs, ptr %me0, align 8
  store i64 %fs, ptr %me1, align 8
  store i64 %nk, ptr %me2, align 8
  store ptr %nbuf, ptr %me3, align 8
  br label %meta_next
meta_next:
  %mi1 = add i64 %mi, 1
  br label %meta_loop

search_meta:
  br label %s_loop
s_loop:
  %si = phi i64 [ 0, %search_meta ], [ %si1, %s_adv ]
  %seek_off = phi i64 [ 0, %search_meta ], [ %seek_off1, %s_adv ]
  %smore = icmp ult i64 %si, %gcnt
  br i1 %smore, label %s_body, label %skip_seg
s_body:
  %se = getelementptr %struct.SegMeta, ptr %metas, i64 %si
  %se0 = getelementptr %struct.SegMeta, ptr %se, i64 0, i32 0
  %se1 = getelementptr %struct.SegMeta, ptr %se, i64 0, i32 1
  %se2 = getelementptr %struct.SegMeta, ptr %se, i64 0, i32 2
  %se3 = getelementptr %struct.SegMeta, ptr %se, i64 0, i32 3
  %s_gs = load i64, ptr %se0, align 8
  %s_fs = load i64, ptr %se1, align 8
  %s_nk = load i64, ptr %se2, align 8
  %s_np = load ptr, ptr %se3, align 8
  %s_fs_neg = icmp slt i64 %s_fs, 0
  br i1 %s_fs_neg, label %bad_seek, label %s_chk_key
s_chk_key:
  %key_eq = icmp eq i64 %s_nk, %target_key
  br i1 %key_eq, label %chk_name, label %s_next
chk_name:
  %neq = call i32 @lml_str_eq(ptr %s_np, ptr %grid_name)
  %is_match = icmp ne i32 %neq, 0
  br i1 %is_match, label %found_grid, label %s_next
s_next:
  %sk_add = call { i64, i1 } @llvm.sadd.with.overflow.i64(i64 %seek_off, i64 %s_fs)
  %seek_off1 = extractvalue { i64, i1 } %sk_add, 0
  %sk_ov = extractvalue { i64, i1 } %sk_add, 1
  br i1 %sk_ov, label %bad_seek, label %s_adv
s_adv:
  %si1 = add i64 %si, 1
  br label %s_loop

bad_seek:
  br label %free_bs_loop
free_bs_loop:
  %bsi = phi i64 [ 0, %bad_seek ], [ %bsi1, %free_bs_body ]
  %bsmore = icmp ult i64 %bsi, %gcnt
  br i1 %bsmore, label %free_bs_body, label %free_bs_done
free_bs_body:
  %bse = getelementptr %struct.SegMeta, ptr %metas, i64 %bsi, i32 3
  %bsnp = load ptr, ptr %bse, align 8
  call void @lml_free(ptr %bsnp)
  %bsi1 = add i64 %bsi, 1
  br label %free_bs_loop
free_bs_done:
  call void @lml_free(ptr %metas)
  %_lml_cl_bs = call i32 @lml_fs_close(i64 %fd)
  call void @die_nvdb(ptr %fname, ptr @s_err_tree)
  unreachable

found_grid:
  %sk_r = call i64 @lml_fs_seek(i64 %fd, i64 %seek_off, i32 1) ; SEEK_CUR
  %sk_r_bad = icmp slt i64 %sk_r, 0
  br i1 %sk_r_bad, label %bad_seek, label %found_read
found_read:
  %payload = call ptr @nvdb_read_payload(i64 %fd, i64 %s_gs, i16 %codec, ptr %fname)
  ; Free segment metadata
  br label %free_f_loop
free_f_loop:
  %fi = phi i64 [ 0, %found_read ], [ %fi1, %free_f_body ]
  %fmore = icmp ult i64 %fi, %gcnt
  br i1 %fmore, label %free_f_body, label %free_f_done
free_f_body:
  %fe = getelementptr %struct.SegMeta, ptr %metas, i64 %fi, i32 3
  %fnp = load ptr, ptr %fe, align 8
  call void @lml_free(ptr %fnp)
  %fi1 = add i64 %fi, 1
  br label %free_f_loop
free_f_done:
  call void @lml_free(ptr %metas)
  %_lml_cl_5 = call i32 @lml_fs_close(i64 %fd)
  store i64 %s_gs, ptr %out_size, align 8
  ret ptr %payload

skip_seg:
  %sk_seg = call i64 @lml_fs_seek(i64 %fd, i64 %seek_off, i32 1)
  %sk_seg_bad = icmp slt i64 %sk_seg, 0
  br i1 %sk_seg_bad, label %bad_seek, label %free_s_loop
free_s_loop:
  %sfi = phi i64 [ 0, %skip_seg ], [ %sfi1, %free_s_body ]
  %sfmore = icmp ult i64 %sfi, %gcnt
  br i1 %sfmore, label %free_s_body, label %free_s_done
free_s_body:
  %sfe = getelementptr %struct.SegMeta, ptr %metas, i64 %sfi, i32 3
  %sfnp = load ptr, ptr %sfe, align 8
  call void @lml_free(ptr %sfnp)
  %sfi1 = add i64 %sfi, 1
  br label %free_s_loop
free_s_done:
  call void @lml_free(ptr %metas)
  br label %seg_loop

not_found:
  %_lml_cl_6 = call i32 @lml_fs_close(i64 %fd)
  store i64 0, ptr %out_size, align 8
  ret ptr null
}

; Build root tile hash map for O(1) lookup; returns 1 on success, 0 on corrupt offsets.
define internal i32 @nvdb_grid_init(ptr %g, ptr %buf, i64 %sz) nounwind {
entry:
  %f0 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 0
  %f1 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 1
  %f2 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 2
  %f3 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 3
  %f4 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 4
  %f5 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 5
  %f6 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 6
  store ptr %buf, ptr %f0, align 8
  store i64 %sz, ptr %f1, align 8
  store ptr null, ptr %f4, align 8
  store ptr null, ptr %f5, align 8
  store i64 0, ptr %f6, align 8

  ; rootOffset = 672 + u64[672 + 24]
  %rp_p = getelementptr i8, ptr %buf, i64 696
  %rrel = load i64, ptr %rp_p, align 1
  %max_rrel = sub i64 %sz, 736 ; sz >= 736 guaranteed by caller
  %bad_rrel = icmp ugt i64 %rrel, %max_rrel
  br i1 %bad_rrel, label %fail, label %rd_root
rd_root:
  %roff = add i64 672, %rrel
  store i64 %roff, ptr %f2, align 8

  ; tableSize = u32[roff + 24], background = f32[roff + 28]
  %ts_off = add i64 %roff, 24
  %bg_off = add i64 %roff, 28
  %ts_p = getelementptr i8, ptr %buf, i64 %ts_off
  %bg_p = getelementptr i8, ptr %buf, i64 %bg_off
  %ts32 = load i32, ptr %ts_p, align 1
  %bg = load float, ptr %bg_p, align 1
  store float %bg, ptr %f3, align 4
  %ts = zext i32 %ts32 to i64
  %tiles_base = add i64 %roff, 64
  %rem_after_root = sub i64 %sz, %tiles_base
  %max_tiles = lshr i64 %rem_after_root, 5 ; / 32
  %bad_ts = icmp ugt i64 %ts, %max_tiles
  br i1 %bad_ts, label %fail, label %cap_prep

cap_prep:
  ; Compute power-of-2 capacity >= max(16, ts * 2)
  %need = shl i64 %ts, 1
  br label %cap_loop
cap_loop:
  %cap = phi i64 [ 16, %cap_prep ], [ %cap2, %cap_loop ]
  %too_sm = icmp ult i64 %cap, %need
  %cap2 = shl i64 %cap, 1
  br i1 %too_sm, label %cap_loop, label %alloc_hm
alloc_hm:
  %kbytes = shl i64 %cap, 3
  %vbytes = shl i64 %cap, 2
  %keys = call ptr @lml_alloc_zero(i64 %kbytes)
  %vals = call ptr @lml_alloc_zero(i64 %vbytes)
  %nk = icmp eq ptr %keys, null
  %nv = icmp eq ptr %vals, null
  %n_any = or i1 %nk, %nv
  br i1 %n_any, label %fail_hm, label %init_hm
fail_hm:
  call void @lml_free(ptr %keys)
  call void @lml_free(ptr %vals)
  ret i32 0
init_hm:
  %mask = sub i64 %cap, 1
  store ptr %keys, ptr %f4, align 8
  store ptr %vals, ptr %f5, align 8
  store i64 %mask, ptr %f6, align 8
  ; Fill vals with -1
  br label %fill_loop
fill_loop:
  %fi = phi i64 [ 0, %init_hm ], [ %fi1, %fill_loop ]
  %vp = getelementptr i32, ptr %vals, i64 %fi
  store i32 -1, ptr %vp, align 4
  %fi1 = add i64 %fi, 1
  %fmore = icmp ult i64 %fi1, %cap
  br i1 %fmore, label %fill_loop, label %ins_prep

ins_prep:
  br label %ins_loop
ins_loop:
  %ti = phi i64 [ 0, %ins_prep ], [ %ti1, %ins_next ]
  %tmore = icmp ult i64 %ti, %ts
  br i1 %tmore, label %ins_body, label %done
ins_body:
  %toff0 = shl i64 %ti, 5 ; * 32
  %toff = add i64 %tiles_base, %toff0
  %kp = getelementptr i8, ptr %buf, i64 %toff
  %key = load i64, ptr %kp, align 1
  %h0 = call i64 @lml_mix_bits(i64 %key)
  %slot0 = and i64 %h0, %mask
  br label %probe
probe:
  %slot = phi i64 [ %slot0, %ins_body ], [ %slot_n, %probe_next ]
  %svp = getelementptr i32, ptr %vals, i64 %slot
  %sv = load i32, ptr %svp, align 4
  %is_emp = icmp eq i32 %sv, -1
  br i1 %is_emp, label %store_slot, label %chk_dup
chk_dup:
  %skp = getelementptr i64, ptr %keys, i64 %slot
  %sk = load i64, ptr %skp, align 8
  %dup = icmp eq i64 %sk, %key
  br i1 %dup, label %ins_next, label %probe_next
probe_next:
  %s1 = add i64 %slot, 1
  %slot_n = and i64 %s1, %mask
  br label %probe
store_slot:
  %skp2 = getelementptr i64, ptr %keys, i64 %slot
  store i64 %key, ptr %skp2, align 8
  %ti32 = trunc i64 %ti to i32
  store i32 %ti32, ptr %svp, align 4
  br label %ins_next
ins_next:
  %ti1 = add i64 %ti, 1
  br label %ins_loop
done:
  ret i32 1
fail:
  ret i32 0
}

define internal void @nvdb_grid_free(ptr %g) nounwind {
entry:
  %f0 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 0
  %f4 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 4
  %f5 = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 5
  %p0 = load ptr, ptr %f0, align 8
  %p4 = load ptr, ptr %f4, align 8
  %p5 = load ptr, ptr %f5, align 8
  call void @lml_free(ptr %p0)
  call void @lml_free(ptr %p4)
  call void @lml_free(ptr %p5)
  ret void
}

define internal void @nvdb_acc_init(ptr %acc, ptr %g) nounwind {
entry:
  %f0 = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 0
  %f1 = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 1
  %f4 = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 4
  %f7 = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 7
  store ptr %g, ptr %f0, align 8
  store i32 2147483647, ptr %f1, align 4
  store i32 2147483647, ptr %f4, align 4
  store i32 2147483647, ptr %f7, align 4
  ret void
}

define internal i1 @mask_is_on(ptr %buf, i64 %mask_off, i32 %n) nounwind memory(read) alwaysinline {
entry:
  %w_idx = lshr i32 %n, 6
  %w_idx64 = zext i32 %w_idx to i64
  %boff = shl i64 %w_idx64, 3
  %off = add i64 %mask_off, %boff
  %p = getelementptr i8, ptr %buf, i64 %off
  %word = load i64, ptr %p, align 1
  %bit_i = and i32 %n, 63
  %bit_i64 = zext i32 %bit_i to i64
  %shifted = lshr i64 %word, %bit_i64
  %b = and i64 %shifted, 1
  %res = icmp ne i64 %b, 0
  ret i1 %res
}

define internal float @leaf_value(ptr %buf, i64 %leaf, i32 %i, i32 %j, i32 %k) nounwind memory(read) alwaysinline {
entry:
  %im = and i32 %i, 7
  %jm = and i32 %j, 7
  %km = and i32 %k, 7
  %is = shl i32 %im, 6
  %js = shl i32 %jm, 3
  %ij = or i32 %is, %js
  %idx = or i32 %ij, %km
  %idx64 = zext i32 %idx to i64
  %boff = shl i64 %idx64, 2
  %o0 = add i64 %leaf, 96
  %off = add i64 %o0, %boff
  %p = getelementptr i8, ptr %buf, i64 %off
  %v = load float, ptr %p, align 1
  ret float %v
}

define internal float @nvdb_get_value(ptr %acc, i32 %i, i32 %j, i32 %k) nounwind {
entry:
  %gp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 0
  %g = load ptr, ptr %gp, align 8
  %bp = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 0
  %buf = load ptr, ptr %bp, align 8

  ; Check leaf cache
  %li = and i32 %i, -8
  %lj = and i32 %j, -8
  %lk = and i32 %k, -8
  %lkxp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 1
  %lkyp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 2
  %lkzp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 3
  %lkx = load i32, ptr %lkxp, align 4
  %lky = load i32, ptr %lkyp, align 4
  %lkz = load i32, ptr %lkzp, align 4
  %lm0 = icmp eq i32 %li, %lkx
  %lm1 = icmp eq i32 %lj, %lky
  %lm2 = icmp eq i32 %lk, %lkz
  %lm01 = and i1 %lm0, %lm1
  %lm = and i1 %lm01, %lm2
  br i1 %lm, label %hit_leaf, label %chk_lower
hit_leaf:
  %lf_p = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 10
  %lf = load i64, ptr %lf_p, align 8
  %lv = call float @leaf_value(ptr %buf, i64 %lf, i32 %i, i32 %j, i32 %k)
  ret float %lv

chk_lower:
  %mi = and i32 %i, -128
  %mj = and i32 %j, -128
  %mk = and i32 %k, -128
  %mkxp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 4
  %mkyp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 5
  %mkzp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 6
  %mkx = load i32, ptr %mkxp, align 4
  %mky = load i32, ptr %mkyp, align 4
  %mkz = load i32, ptr %mkzp, align 4
  %mm0 = icmp eq i32 %mi, %mkx
  %mm1 = icmp eq i32 %mj, %mky
  %mm2 = icmp eq i32 %mk, %mkz
  %mm01 = and i1 %mm0, %mm1
  %mm = and i1 %mm01, %mm2
  br i1 %mm, label %hit_lower, label %chk_upper
hit_lower:
  %lo_p = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 11
  %lo_cached = load i64, ptr %lo_p, align 8
  br label %eval_lower

chk_upper:
  %ui = and i32 %i, -4096
  %uj = and i32 %j, -4096
  %uk = and i32 %k, -4096
  %ukxp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 7
  %ukyp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 8
  %ukzp = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 9
  %ukx = load i32, ptr %ukxp, align 4
  %uky = load i32, ptr %ukyp, align 4
  %ukz = load i32, ptr %ukzp, align 4
  %um0 = icmp eq i32 %ui, %ukx
  %um1 = icmp eq i32 %uj, %uky
  %um2 = icmp eq i32 %uk, %ukz
  %um01 = and i1 %um0, %um1
  %um = and i1 %um01, %um2
  br i1 %um, label %hit_upper, label %root_lookup
hit_upper:
  %up_p = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 12
  %up_cached = load i64, ptr %up_p, align 8
  br label %eval_upper

root_lookup:
  ; key = (u64)(u32(k)>>12) | ((u64)(u32(j)>>12)<<21) | ((u64)(u32(i)>>12)<<42)
  %ks = lshr i32 %k, 12
  %js = lshr i32 %j, 12
  %is = lshr i32 %i, 12
  %k64 = zext i32 %ks to i64
  %j64 = zext i32 %js to i64
  %i64 = zext i32 %is to i64
  %jsh = shl i64 %j64, 21
  %ish = shl i64 %i64, 42
  %kj = or i64 %k64, %jsh
  %rkey = or i64 %kj, %ish

  %hkp = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 4
  %hvp = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 5
  %hmp = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 6
  %hkeys = load ptr, ptr %hkp, align 8
  %hvals = load ptr, ptr %hvp, align 8
  %hmask = load i64, ptr %hmp, align 8
  %rh = call i64 @lml_mix_bits(i64 %rkey)
  %rslot0 = and i64 %rh, %hmask
  br label %rprobe
rprobe:
  %rslot = phi i64 [ %rslot0, %root_lookup ], [ %rslot_n, %rprobe_next ]
  %rvp = getelementptr i32, ptr %hvals, i64 %rslot
  %rt_idx = load i32, ptr %rvp, align 4
  %remp = icmp eq i32 %rt_idx, -1
  br i1 %remp, label %ret_bg, label %rchk_k
rchk_k:
  %rkp = getelementptr i64, ptr %hkeys, i64 %rslot
  %rk = load i64, ptr %rkp, align 8
  %req = icmp eq i64 %rk, %rkey
  br i1 %req, label %rfound, label %rprobe_next
rprobe_next:
  %rs1 = add i64 %rslot, 1
  %rslot_n = and i64 %rs1, %hmask
  br label %rprobe

ret_bg:
  %bgp = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 3
  %bgv = load float, ptr %bgp, align 4
  ret float %bgv

rfound:
  %rop = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 2
  %roff = load i64, ptr %rop, align 8
  %rt64 = sext i32 %rt_idx to i64
  %rt_off0 = shl i64 %rt64, 5 ; * 32
  %rt_off1 = add i64 %roff, 64
  %tile = add i64 %rt_off1, %rt_off0
  %ch_off = add i64 %tile, 8
  %ch_p = getelementptr i8, ptr %buf, i64 %ch_off
  %child = load i64, ptr %ch_p, align 1
  %no_ch = icmp eq i64 %child, 0
  br i1 %no_ch, label %ret_tile_val, label %cache_upper
ret_tile_val:
  %tv_off = add i64 %tile, 20
  %tv_p = getelementptr i8, ptr %buf, i64 %tv_off
  %tv = load float, ptr %tv_p, align 1
  ret float %tv
cache_upper:
  %szp_u = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 1
  %gsz_u = load i64, ptr %szp_u, align 8
  %up_new = add i64 %roff, %child
  %u_bad0 = icmp ult i64 %gsz_u, 270400
  %u_max = sub i64 %gsz_u, 270400
  %u_bad1 = icmp ugt i64 %up_new, %u_max
  %u_bad = or i1 %u_bad0, %u_bad1
  br i1 %u_bad, label %die_corrupt, label %store_upper
store_upper:
  %up_p2 = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 12
  store i64 %up_new, ptr %up_p2, align 8
  store i32 %ui, ptr %ukxp, align 4
  store i32 %uj, ptr %ukyp, align 4
  store i32 %uk, ptr %ukzp, align 4
  br label %eval_upper

eval_upper:
  %up_node = phi i64 [ %up_cached, %hit_upper ], [ %up_new, %store_upper ]
  ; UpperOffset = (((i & 4095) >> 7) << 10) | (((j & 4095) >> 7) << 5) | ((k & 4095) >> 7)
  %ui0 = and i32 %i, 4095
  %uj0 = and i32 %j, 4095
  %uk0 = and i32 %k, 4095
  %ui1 = lshr i32 %ui0, 7
  %uj1 = lshr i32 %uj0, 7
  %uk1 = lshr i32 %uk0, 7
  %ui2 = shl i32 %ui1, 10
  %uj2 = shl i32 %uj1, 5
  %uij = or i32 %ui2, %uj2
  %un = or i32 %uij, %uk1
  %umoff = add i64 %up_node, 4128
  %u_on = call i1 @mask_is_on(ptr %buf, i64 %umoff, i32 %un)
  %un64 = zext i32 %un to i64
  %ue_off0 = shl i64 %un64, 3
  %ue_off1 = add i64 %up_node, 8256
  %ue_off = add i64 %ue_off1, %ue_off0
  %ue_p = getelementptr i8, ptr %buf, i64 %ue_off
  br i1 %u_on, label %u_child, label %u_val
u_val:
  %uv = load float, ptr %ue_p, align 1
  ret float %uv
u_child:
  %szp_l = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 1
  %gsz_l = load i64, ptr %szp_l, align 8
  %u_rel = load i64, ptr %ue_p, align 1
  %lo_new = add i64 %up_node, %u_rel
  %l_bad0 = icmp ult i64 %gsz_l, 33856
  %l_max = sub i64 %gsz_l, 33856
  %l_bad1 = icmp ugt i64 %lo_new, %l_max
  %l_bad = or i1 %l_bad0, %l_bad1
  br i1 %l_bad, label %die_corrupt, label %store_lower
store_lower:
  %lo_p2 = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 11
  store i64 %lo_new, ptr %lo_p2, align 8
  store i32 %mi, ptr %mkxp, align 4
  store i32 %mj, ptr %mkyp, align 4
  store i32 %mk, ptr %mkzp, align 4
  br label %eval_lower

eval_lower:
  %lo_node = phi i64 [ %lo_cached, %hit_lower ], [ %lo_new, %store_lower ]
  ; LowerOffset = (((i & 127) >> 3) << 8) | (((j & 127) >> 3) << 4) | ((k & 127) >> 3)
  %li0 = and i32 %i, 127
  %lj0 = and i32 %j, 127
  %lk0 = and i32 %k, 127
  %li1 = lshr i32 %li0, 3
  %lj1 = lshr i32 %lj0, 3
  %lk1 = lshr i32 %lk0, 3
  %li2 = shl i32 %li1, 8
  %lj2 = shl i32 %lj1, 4
  %lij = or i32 %li2, %lj2
  %ln = or i32 %lij, %lk1
  %lmoff = add i64 %lo_node, 544
  %l_on = call i1 @mask_is_on(ptr %buf, i64 %lmoff, i32 %ln)
  %ln64 = zext i32 %ln to i64
  %le_off0 = shl i64 %ln64, 3
  %le_off1 = add i64 %lo_node, 1088
  %le_off = add i64 %le_off1, %le_off0
  %le_p = getelementptr i8, ptr %buf, i64 %le_off
  br i1 %l_on, label %l_child, label %l_val
l_val:
  %lv_tile = load float, ptr %le_p, align 1
  ret float %lv_tile
l_child:
  %szp_f = getelementptr %struct.NvdbGrid, ptr %g, i64 0, i32 1
  %gsz_f = load i64, ptr %szp_f, align 8
  %l_rel = load i64, ptr %le_p, align 1
  %lf_new = add i64 %lo_node, %l_rel
  %f_bad0 = icmp ult i64 %gsz_f, 2144
  %f_max = sub i64 %gsz_f, 2144
  %f_bad1 = icmp ugt i64 %lf_new, %f_max
  %f_bad = or i1 %f_bad0, %f_bad1
  br i1 %f_bad, label %die_corrupt, label %store_leaf
store_leaf:
  %lf_p2 = getelementptr %struct.NvdbAcc, ptr %acc, i64 0, i32 10
  store i64 %lf_new, ptr %lf_p2, align 8
  store i32 %li, ptr %lkxp, align 4
  store i32 %lj, ptr %lkyp, align 4
  store i32 %lk, ptr %lkzp, align 4
  %lv2 = call float @leaf_value(ptr %buf, i64 %lf_new, i32 %i, i32 %j, i32 %k)
  ret float %lv2
die_corrupt:
  call void @pbrt_err(ptr @s_err_corrupt)
  call void @lml_exit(i32 1)
  unreachable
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
  %grid_sz = alloca i64, align 8
  %grid = alloca %struct.NvdbGrid, align 8
  %acc = alloca %struct.NvdbAcc, align 8
  %obuf = alloca %struct.LmlByteBuf, align 8

  %argc = call i32 @lml_os_argc()
  %argv = call ptr @lml_os_argv()
  store i32 1, ptr %idx, align 4
  br label %arg_loop

arg_loop:
  %fname = phi ptr [ null, %entry ], [ %fname_n, %arg_next ]
  %gname = phi ptr [ @s_default_grid, %entry ], [ %gname_n, %arg_next ]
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
  %ci_cur = load i32, ptr %idx, align 4
  %ci_nxt = add i32 %ci_cur, 1
  store i32 %ci_nxt, ptr %idx, align 4
  br label %arg_loop

args_done:
  %no_fn = icmp eq ptr %fname, null
  br i1 %no_fn, label %err_nofn, label %do_read
err_nofn:
  call void @usage_exit(ptr @s_err_nofilename)
  unreachable

do_read:
  %buf = call ptr @nvdb_read_grid(ptr %fname, ptr %gname, ptr %grid_sz)
  %not_fnd = icmp eq ptr %buf, null
  br i1 %not_fnd, label %err_notfound, label %chk_meta
err_notfound:
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_err_notfound0)
  call void @pbrt_err(ptr %gname)
  call void @pbrt_err(ptr @s_err_notfound1)
  ret i32 1

chk_meta:
  %gsz = load i64, ptr %grid_sz, align 8
  %too_small = icmp ult i64 %gsz, 736
  br i1 %too_small, label %err_small, label %chk_gmagic
chk_gmagic:
  %gmagic = load i64, ptr %buf, align 1
  %gm_ok = icmp eq i64 %gmagic, 3477417000310825294
  br i1 %gm_ok, label %chk_cls, label %err_small
err_small:
  call void @lml_free(ptr %buf)
  call void @die_nvdb(ptr %fname, ptr @s_err_tree)
  unreachable
chk_cls:
  %gclass_p = getelementptr i8, ptr %buf, i64 632
  %gtype_p = getelementptr i8, ptr %buf, i64 636
  %gclass = load i32, ptr %gclass_p, align 1
  %gtype = load i32, ptr %gtype_p, align 1
  %is_fog = icmp eq i32 %gclass, 2
  %is_unk = icmp eq i32 %gclass, 0
  %ok_cls = or i1 %is_fog, %is_unk
  br i1 %ok_cls, label %chk_type, label %err_notfog
err_notfog:
  call void @lml_free(ptr %buf)
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_err_notfog0)
  call void @pbrt_err(ptr %gname)
  call void @pbrt_err(ptr @s_err_notfog1)
  ret i32 1
chk_type:
  %is_flt = icmp eq i32 %gtype, 1
  br i1 %is_flt, label %init_grid, label %err_notflt
err_notflt:
  call void @lml_free(ptr %buf)
  call void @pbrt_err(ptr %fname)
  call void @pbrt_err(ptr @s_err_notfog0)
  call void @pbrt_err(ptr %gname)
  call void @pbrt_err(ptr @s_err_notflt1)
  ret i32 1

init_grid:
  %g_ok = call i32 @nvdb_grid_init(ptr %grid, ptr %buf, i64 %gsz)
  %g_bad = icmp eq i32 %g_ok, 0
  br i1 %g_bad, label %err_small, label %init_acc
init_acc:
  call void @nvdb_acc_init(ptr %acc, ptr %grid)

  ; WorldBBox at offset 560 (6 doubles -> cast to float as Bounds3f, then extend to double for %f)
  %wb0p = getelementptr i8, ptr %buf, i64 560
  %wb1p = getelementptr i8, ptr %buf, i64 568
  %wb2p = getelementptr i8, ptr %buf, i64 576
  %wb3p = getelementptr i8, ptr %buf, i64 584
  %wb4p = getelementptr i8, ptr %buf, i64 592
  %wb5p = getelementptr i8, ptr %buf, i64 600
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

  ; IndexBBox at rootOffset
  %rop = getelementptr %struct.NvdbGrid, ptr %grid, i64 0, i32 2
  %roff = load i64, ptr %rop, align 8
  %ix0p = getelementptr i8, ptr %buf, i64 %roff
  %o4 = add i64 %roff, 4
  %iy0p = getelementptr i8, ptr %buf, i64 %o4
  %o8 = add i64 %roff, 8
  %iz0p = getelementptr i8, ptr %buf, i64 %o8
  %o12 = add i64 %roff, 12
  %ix1p = getelementptr i8, ptr %buf, i64 %o12
  %o16 = add i64 %roff, 16
  %iy1p = getelementptr i8, ptr %buf, i64 %o16
  %o20 = add i64 %roff, 20
  %iz1p = getelementptr i8, ptr %buf, i64 %o20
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
  call void @nvdb_grid_free(ptr %grid)
  call void @die_nvdb(ptr %fname, ptr @s_err_tree)
  unreachable
emit_hdr:
  %x1 = add i64 %ix1m, 1
  %y1 = add i64 %iy1m, 1
  %z1 = add i64 %iz1m, 1

  %nx0 = sub i64 %x1, %x0
  %nx64 = add i64 %nx0, 1
  %ny0 = sub i64 %y1, %y0
  %ny64 = add i64 %ny0, 1
  %nz0 = sub i64 %z1, %z0
  %nz64 = add i64 %nz0, 1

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
  %x32 = trunc i64 %x to i32
  %y32 = trunc i64 %y to i32
  %z32 = trunc i64 %z to i32
  %d = call float @nvdb_get_value(ptr %acc, i32 %x32, i32 %y32, i32 %z32)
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
  %x_n = add i64 %x, 1
  br label %x_loop

y_next:
  %cnt_x_end = phi i64 [ %cnt, %x_loop ]
  %y_n = add i64 %y, 1
  br label %y_loop

z_next:
  %cnt_y_end = phi i64 [ %cnt_y, %y_loop ]
  %z_n = add i64 %z, 1
  br label %z_loop

finish:
  %se_end = call i32 @lml_buf_push_cstr(ptr %obuf, ptr @s_out_end)
  %fl_end = call i32 @flush_stdout(ptr %obuf)
  %fl_end_bad = icmp eq i32 %fl_end, 0
  br i1 %fl_end_bad, label %fail_write, label %finish_ok
fail_write:
  call void @pbrt_err(ptr @s_err_write)
  call void @lml_buf_free(ptr %obuf)
  call void @nvdb_grid_free(ptr %grid)
  ret i32 1
finish_ok:
  call void @lml_buf_free(ptr %obuf)
  call void @nvdb_grid_free(ptr %grid)
  ret i32 0
}
