; apps/pspec/samplers.ll -- All 16 point-set generators for Zero-CRT pspec:
; grid, lhs, halton, halton.permutedigits, halton.owen, independent, stratified,
; pmj02bn, sobol, sobol.permutedigits, sobol.fastowen, sobol.owen, sobol.z,
; stdin.binary, stdin.dat, cwd.pts.

%struct.PbrtRNG = type { i64, i64 }
%struct.CharReader = type { i64, ptr, i32, i32, i32 } ; fd, buf(65536), pos, len, pushback(-1=none)
%struct.CwdListCtx = type { ptr, i32, i32, i32 } ; arr(ptr*), cnt, cap, oom

declare ptr @lml_alloc_zero(i64)
declare ptr @lml_realloc(ptr, i64)
declare void @lml_free(ptr)
declare void @lml_exit(i32)
declare ptr @lml_strdup(ptr)
declare i32 @lml_str_eq(ptr, ptr)
declare i32 @lml_str_starts_with(ptr, ptr)
declare i32 @lml_fs_list_dir(ptr, ptr, ptr)
declare void @llvm.memcpy.p0.p0.i64(ptr, ptr, i64, i1)
declare void @llvm.memset.p0.i64(ptr, i8, i64, i1)
declare i32 @llvm.bitreverse.i32(i32)
declare i32 @llvm.cttz.i32(i32, i1)
declare double @llvm.sqrt.f64(double)

declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_read(i64, ptr, i64)
declare i32 @lml_fs_close(i64)
declare i64 @lml_murmur_hash64a(ptr, i64, i64)
declare i64 @lml_mix_bits(i64)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare i32 @lml_rng_uniform_u32(ptr)
declare i32 @lml_rng_uniform_u32_bound(ptr, i32)
declare float @lml_rng_uniform_f32(ptr)
declare void @lml_rng_advance(ptr, i64)
declare i32 @lml_parse_f64(ptr, ptr, ptr)
declare void @pbrt_err(ptr)
declare void @pbrt_warn(ptr)
declare void @pbrt_error_exit(ptr)

@g_sobol2 = external constant [104 x i32]
@g_pmj02_samples = external constant [2621440 x i8]
@g_bluenoise_textures = external constant [1572864 x i8]

; ZSobol 24 4-way permutations (96 bytes)
@c_zperms = private unnamed_addr constant [96 x i8] [
  i8 0, i8 1, i8 2, i8 3,  i8 0, i8 1, i8 3, i8 2,
  i8 0, i8 2, i8 1, i8 3,  i8 0, i8 2, i8 3, i8 1,
  i8 0, i8 3, i8 2, i8 1,  i8 0, i8 3, i8 1, i8 2,
  i8 1, i8 0, i8 2, i8 3,  i8 1, i8 0, i8 3, i8 2,
  i8 1, i8 2, i8 0, i8 3,  i8 1, i8 2, i8 3, i8 0,
  i8 1, i8 3, i8 2, i8 0,  i8 1, i8 3, i8 0, i8 2,
  i8 2, i8 1, i8 0, i8 3,  i8 2, i8 1, i8 3, i8 0,
  i8 2, i8 0, i8 1, i8 3,  i8 2, i8 0, i8 3, i8 1,
  i8 2, i8 3, i8 0, i8 1,  i8 2, i8 3, i8 1, i8 0,
  i8 3, i8 1, i8 2, i8 0,  i8 3, i8 1, i8 0, i8 2,
  i8 3, i8 2, i8 1, i8 0,  i8 3, i8 2, i8 0, i8 1,
  i8 3, i8 0, i8 2, i8 1,  i8 3, i8 0, i8 1, i8 2
], align 16

; Persistent state for stdin.dat and cwd.pts across iterations
@g_stdin_reader = internal global %struct.CharReader zeroinitializer, align 8
@g_stdin_init = internal global i32 0, align 4
@g_cwd_files = internal global ptr null, align 8
@g_cwd_count = internal global i32 0, align 4
@g_cwd_offset = internal global i32 0, align 4
@g_cwd_init = internal global i32 0, align 4

@s_dot = private unnamed_addr constant [2 x i8] c".\00", align 1
@s_pts_pfx = private unnamed_addr constant [5 x i8] c"pts-\00", align 1
@s_err_partial = private unnamed_addr constant [52 x i8] c"Partial point set provided in standard input at EOF\00", align 1
@s_err_nocwd = private unnamed_addr constant [43 x i8] c"No *.dat files found in current directory.\00", align 1
@s_err_opendir = private unnamed_addr constant [25 x i8] c"unable to open directory\00", align 1
@s_err_openpts = private unnamed_addr constant [26 x i8] c"unable to open pts-* file\00", align 1
@s_warn_eof = private unnamed_addr constant [43 x i8] c"premature EOF in pts-* file; ignoring file\00", align 1
@s_err_zpow2 = private unnamed_addr constant [42 x i8] c"Must use power of 2 points for \22sobol.z\22.\00", align 1
@s_err_pmjmax = private unnamed_addr constant [53 x i8] c"PMJ02BNSampler only supports up to 65536 sample pts.\00", align 1
@s_err_oom_sm = private unnamed_addr constant [14 x i8] c"out of memory\00", align 1

; ============================================================================
; Core Hash, Permutation, Low-Discrepancy & Scrambler Primitives
; ============================================================================

define internal i64 @hash_2i32(i32 %a, i32 %b) nounwind {
entry:
  %buf = alloca [2 x i32], align 4
  %p0 = getelementptr [2 x i32], ptr %buf, i64 0, i64 0
  %p1 = getelementptr [2 x i32], ptr %buf, i64 0, i64 1
  store i32 %a, ptr %p0, align 4
  store i32 %b, ptr %p1, align 4
  %h = call i64 @lml_murmur_hash64a(ptr %buf, i64 8, i64 0)
  ret i64 %h
}

define internal i64 @hash_3i32(i32 %a, i32 %b, i32 %c) nounwind {
entry:
  %buf = alloca [3 x i32], align 4
  %p0 = getelementptr [3 x i32], ptr %buf, i64 0, i64 0
  %p1 = getelementptr [3 x i32], ptr %buf, i64 0, i64 1
  %p2 = getelementptr [3 x i32], ptr %buf, i64 0, i64 2
  store i32 %a, ptr %p0, align 4
  store i32 %b, ptr %p1, align 4
  store i32 %c, ptr %p2, align 4
  %h = call i64 @lml_murmur_hash64a(ptr %buf, i64 12, i64 0)
  ret i64 %h
}

define internal i64 @hash_4i32(i32 %a, i32 %b, i32 %c, i32 %d) nounwind {
entry:
  %buf = alloca [4 x i32], align 4
  %p0 = getelementptr [4 x i32], ptr %buf, i64 0, i64 0
  %p1 = getelementptr [4 x i32], ptr %buf, i64 0, i64 1
  %p2 = getelementptr [4 x i32], ptr %buf, i64 0, i64 2
  %p3 = getelementptr [4 x i32], ptr %buf, i64 0, i64 3
  store i32 %a, ptr %p0, align 4
  store i32 %b, ptr %p1, align 4
  store i32 %c, ptr %p2, align 4
  store i32 %d, ptr %p3, align 4
  %h = call i64 @lml_murmur_hash64a(ptr %buf, i64 16, i64 0)
  ret i64 %h
}

define internal i32 @permutation_element(i32 %i_in, i32 %l, i32 %p) nounwind memory(none) {
entry:
  %w0 = sub i32 %l, 1
  %s1 = lshr i32 %w0, 1
  %w1 = or i32 %w0, %s1
  %s2 = lshr i32 %w1, 2
  %w2 = or i32 %w1, %s2
  %s4 = lshr i32 %w2, 4
  %w3 = or i32 %w2, %s4
  %s8 = lshr i32 %w3, 8
  %w4 = or i32 %w3, %s8
  %s16 = lshr i32 %w4, 16
  %w = or i32 %w4, %s16
  %p16 = lshr i32 %p, 16
  %p8 = lshr i32 %p, 8
  %p23 = lshr i32 %p, 23
  %p27 = lshr i32 %p, 27
  %pm = or i32 %p27, 1
  br label %loop
loop:
  %i = phi i32 [ %i_in, %entry ], [ %i16, %loop ]
  %i1 = xor i32 %i, %p
  %i2 = mul i32 %i1, -512718531 ; 0xe170893d
  %i3 = xor i32 %i2, %p16
  %t4 = and i32 %i3, %w
  %t4s = lshr i32 %t4, 4
  %i4 = xor i32 %i3, %t4s
  %i5 = xor i32 %i4, %p8
  %i6 = mul i32 %i5, 153742143 ; 0x0929eb3f
  %i7 = xor i32 %i6, %p23
  %t8 = and i32 %i7, %w
  %t8s = lshr i32 %t8, 1
  %i8 = xor i32 %i7, %t8s
  %i9 = mul i32 %i8, %pm
  %i10 = mul i32 %i9, 1765145193 ; 0x6935fa69
  %t11 = and i32 %i10, %w
  %t11s = lshr i32 %t11, 11
  %i11 = xor i32 %i10, %t11s
  %i12 = mul i32 %i11, 1960620803 ; 0x74dcb303
  %t13 = and i32 %i12, %w
  %t13s = lshr i32 %t13, 2
  %i13 = xor i32 %i12, %t13s
  %i14 = mul i32 %i13, -1638916925 ; 0x9e501cc3
  %t15 = and i32 %i14, %w
  %t15s = lshr i32 %t15, 2
  %i15 = xor i32 %i14, %t15s
  %i15m = mul i32 %i15, -933190689 ; 0xc860a3df
  %i15w = and i32 %i15m, %w
  %t16 = lshr i32 %i15w, 5
  %i16 = xor i32 %i15w, %t16
  %again = icmp uge i32 %i16, %l
  br i1 %again, label %loop, label %done
done:
  %sum = add i32 %i16, %p
  %res = urem i32 %sum, %l
  ret i32 %res
}

define internal i32 @fast_owen_scramble(i32 %v_in, i32 %seed) nounwind memory(none) {
entry:
  %r0 = call i32 @llvm.bitreverse.i32(i32 %v_in)
  %t1 = mul i32 %r0, 1025551850 ; 0x3d20adea
  %v1 = xor i32 %r0, %t1
  %v2 = add i32 %v1, %seed
  %sh = lshr i32 %seed, 16
  %m = or i32 %sh, 1
  %v3 = mul i32 %v2, %m
  %t2 = mul i32 %v3, 89287766 ; 0x05526c56
  %v4 = xor i32 %v3, %t2
  %t3 = mul i32 %v4, 1403136100 ; 0x53a22864
  %v5 = xor i32 %v4, %t3
  %res = call i32 @llvm.bitreverse.i32(i32 %v5)
  ret i32 %res
}

define internal i32 @owen_scramble(i32 %v_in, i32 %seed) nounwind memory(none) {
entry:
  %s0 = and i32 %seed, 1
  %flip0 = icmp ne i32 %s0, 0
  %vx0 = xor i32 %v_in, -2147483648 ; 1u << 31
  %v0 = select i1 %flip0, i32 %vx0, i32 %v_in
  br label %loop
loop:
  %b = phi i32 [ 1, %entry ], [ %b1, %loop ]
  %v = phi i32 [ %v0, %entry ], [ %vn, %loop ]
  %sh = sub i32 32, %b
  %mask = shl i32 -1, %sh
  %vm = and i32 %v, %mask
  %x = xor i32 %vm, %seed
  %x64 = zext i32 %x to i64
  %mb = call i64 @lml_mix_bits(i64 %x64)
  %mb32 = trunc i64 %mb to i32
  %bitb = shl i32 1, %b
  %tst = and i32 %mb32, %bitb
  %do_f = icmp ne i32 %tst, 0
  %fsh = sub i32 31, %b
  %fbit = shl i32 1, %fsh
  %vf = xor i32 %v, %fbit
  %vn = select i1 %do_f, i32 %vf, i32 %v
  %b1 = add i32 %b, 1
  %more = icmp slt i32 %b1, 32
  br i1 %more, label %loop, label %done
done:
  ret i32 %vn
}

; SobolSample(a, dim(0 or 1), mode(0=None,1=Permute,2=FastOwen,3=Owen), hash)
define internal float @sobol_sample_2d(i64 %a_in, i32 %dim, i32 %mode, i32 %hash) nounwind memory(read) {
entry:
  %d64 = sext i32 %dim to i64
  %row = mul i64 %d64, 52
  br label %loop
loop:
  %a = phi i64 [ %a_in, %entry ], [ %a1, %step ]
  %i = phi i64 [ %row, %entry ], [ %i1, %step ]
  %v = phi i32 [ 0, %entry ], [ %v_n, %step ]
  %more = icmp ne i64 %a, 0
  br i1 %more, label %step, label %rand
step:
  %bit = and i64 %a, 1
  %set = icmp ne i64 %bit, 0
  %mp = getelementptr [104 x i32], ptr @g_sobol2, i64 0, i64 %i
  %mv = load i32, ptr %mp, align 4
  %vx = xor i32 %v, %mv
  %v_n = select i1 %set, i32 %vx, i32 %v
  %a1 = lshr i64 %a, 1
  %i1 = add i64 %i, 1
  br label %loop
rand:
  switch i32 %mode, label %to_f [
    i32 1, label %r_perm
    i32 2, label %r_fast
    i32 3, label %r_owen
  ]
r_perm:
  %vp = xor i32 %v, %hash
  br label %to_f
r_fast:
  %vf = call i32 @fast_owen_scramble(i32 %v, i32 %hash)
  br label %to_f
r_owen:
  %vo = call i32 @owen_scramble(i32 %v, i32 %hash)
  br label %to_f
to_f:
  %vfin = phi i32 [ %v, %rand ], [ %vp, %r_perm ], [ %vf, %r_fast ], [ %vo, %r_owen ]
  %f0 = uitofp i32 %vfin to float
  %f = fmul float %f0, 0x3DF0000000000000 ; 2^-32
  %over = fcmp ogt float %f, 0x3FEFFFFFE0000000 ; OneMinusEpsilon
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %f
  ret float %res
}

define internal float @radical_inverse_base(i64 %base, i64 %limit, float %inv_base, i64 %a_in) nounwind memory(none) {
entry:
  br label %loop
loop:
  %a = phi i64 [ %a_in, %entry ], [ %next, %step ]
  %rev = phi i64 [ 0, %entry ], [ %rev1, %step ]
  %inv_m = phi float [ 1.0, %entry ], [ %inv_m1, %step ]
  %nz = icmp ne i64 %a, 0
  %under = icmp ult i64 %rev, %limit
  %more = and i1 %nz, %under
  br i1 %more, label %step, label %done
step:
  %next = udiv i64 %a, %base
  %mul_n = mul i64 %next, %base
  %dig = sub i64 %a, %mul_n
  %rev0 = mul i64 %rev, %base
  %rev1 = add i64 %rev0, %dig
  %inv_m1 = fmul float %inv_m, %inv_base
  br label %loop
done:
  %rf = uitofp i64 %rev to float
  %v = fmul float %rf, %inv_m
  %over = fcmp ogt float %v, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %v
  ret float %res
}

define internal float @owen_scrambled_ri_base3(i64 %a_in, i32 %hash) nounwind memory(none) {
entry:
  %h64 = zext i32 %hash to i64
  br label %loop
loop:
  %a = phi i64 [ %a_in, %entry ], [ %next, %step ]
  %rev = phi i64 [ 0, %entry ], [ %rev1, %step ]
  %inv_m = phi float [ 1.0, %entry ], [ %inv_m1, %step ]
  %om = fsub float 1.0, %inv_m
  %c1 = fcmp olt float %om, 1.0
  %c2 = icmp ult i64 %rev, 6148914691236517202 ; lim3
  %more = and i1 %c1, %c2
  br i1 %more, label %step, label %done
step:
  %next = udiv i64 %a, 3
  %mul_n = mul i64 %next, 3
  %dig64 = sub i64 %a, %mul_n
  %dig32 = trunc i64 %dig64 to i32
  %xr = xor i64 %h64, %rev
  %dh64 = call i64 @lml_mix_bits(i64 %xr)
  %dh32 = trunc i64 %dh64 to i32
  %pdig = call i32 @permutation_element(i32 %dig32, i32 3, i32 %dh32)
  %pdig64 = zext i32 %pdig to i64
  %rev0 = mul i64 %rev, 3
  %rev1 = add i64 %rev0, %pdig64
  %inv_m1 = fmul float %inv_m, 0x3FD5555560000000 ; 1/3
  br label %loop
done:
  %rf = uitofp i64 %rev to float
  %v = fmul float %inv_m, %rf
  %over = fcmp ogt float %v, 0x3FEFFFFFE0000000
  %res = select i1 %over, float 0x3FEFFFFFE0000000, float %v
  ret float %res
}

define internal i64 @left_shift2(i64 %x0) nounwind memory(none) {
entry:
  %x = and i64 %x0, 4294967295
  %s1 = shl i64 %x, 16
  %x1 = xor i64 %x, %s1
  %m1 = and i64 %x1, 281470681808895
  %s2 = shl i64 %m1, 8
  %x2 = xor i64 %m1, %s2
  %m2 = and i64 %x2, 71777214294589695
  %s3 = shl i64 %m2, 4
  %x3 = xor i64 %m2, %s3
  %m3 = and i64 %x3, 1085102592571150095
  %s4 = shl i64 %m3, 2
  %x4 = xor i64 %m3, %s4
  %m4 = and i64 %x4, 3689348814741910323
  %s5 = shl i64 %m4, 1
  %x5 = xor i64 %m4, %s5
  %res = and i64 %x5, 6148914691236517205
  ret i64 %res
}

define internal i64 @encode_morton2(i32 %x, i32 %y) nounwind memory(none) {
entry:
  %x64 = zext i32 %x to i64
  %y64 = zext i32 %y to i64
  %lx = call i64 @left_shift2(i64 %x64)
  %ly = call i64 @left_shift2(i64 %y64)
  %ly1 = shl i64 %ly, 1
  %res = or i64 %ly1, %lx
  ret i64 %res
}

define internal float @bluenoise_val(i32 %tex_idx, i32 %px, i32 %py) nounwind memory(read) {
entry:
  %t = urem i32 %tex_idx, 48
  %x = and i32 %px, 127
  %y = and i32 %py, 127
  %t64 = zext i32 %t to i64
  %x64 = zext i32 %x to i64
  %y64 = zext i32 %y to i64
  %tx0 = shl i64 %t64, 7
  %tx1 = add i64 %tx0, %x64
  %idx0 = shl i64 %tx1, 7
  %idx = add i64 %idx0, %y64
  %p = getelementptr i16, ptr @g_bluenoise_textures, i64 %idx
  %v16 = load i16, ptr %p, align 2
  %v32 = zext i16 %v16 to i32
  %vf = uitofp i32 %v32 to float
  %res = fdiv float %vf, 65535.0
  ret float %res
}

; ============================================================================
; Buffered Character / Float Scanner (for stdin.dat & cwd.pts)
; ============================================================================

define internal void @cr_init(ptr %cr, i64 %fd) nounwind {
entry:
  %buf = call ptr @lml_alloc_zero(i64 65536)
  %b_null = icmp eq ptr %buf, null
  br i1 %b_null, label %oom, label %ok
oom:
  call void @pbrt_error_exit(ptr @s_err_oom_sm)
  unreachable
ok:
  %f0 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 0
  %f1 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 1
  %f2 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 2
  %f3 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 3
  %f4 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 4
  store i64 %fd, ptr %f0, align 8
  store ptr %buf, ptr %f1, align 8
  store i32 0, ptr %f2, align 4
  store i32 0, ptr %f3, align 4
  store i32 -1, ptr %f4, align 4
  ret void
}

define internal void @cr_free(ptr %cr) nounwind {
entry:
  %f1 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 1
  %b = load ptr, ptr %f1, align 8
  call void @lml_free(ptr %b)
  store ptr null, ptr %f1, align 8
  ret void
}

define internal i32 @cr_get(ptr %cr) nounwind {
entry:
  %f4 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 4
  %pb = load i32, ptr %f4, align 4
  %has_pb = icmp sge i32 %pb, 0
  br i1 %has_pb, label %ret_pb, label %chk_buf
ret_pb:
  store i32 -1, ptr %f4, align 4
  ret i32 %pb
chk_buf:
  %f2 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 2
  %f3 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 3
  %pos = load i32, ptr %f2, align 4
  %len = load i32, ptr %f3, align 4
  %has_b = icmp slt i32 %pos, %len
  br i1 %has_b, label %take_b, label %refill
refill:
  %f0 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 0
  %f1 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 1
  %fd = load i64, ptr %f0, align 8
  %buf = load ptr, ptr %f1, align 8
  %got = call i64 @lml_fs_read(i64 %fd, ptr %buf, i64 65536)
  %eof = icmp sle i64 %got, 0
  br i1 %eof, label %ret_eof, label %upd_buf
ret_eof:
  ret i32 -1
upd_buf:
  %got32 = trunc i64 %got to i32
  store i32 0, ptr %f2, align 4
  store i32 %got32, ptr %f3, align 4
  br label %take_b
take_b:
  %p_cur = phi i32 [ %pos, %chk_buf ], [ 0, %upd_buf ]
  %f1b = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 1
  %bufb = load ptr, ptr %f1b, align 8
  %p64 = sext i32 %p_cur to i64
  %cp = getelementptr i8, ptr %bufb, i64 %p64
  %c8 = load i8, ptr %cp, align 1
  %c32 = zext i8 %c8 to i32
  %p1 = add i32 %p_cur, 1
  store i32 %p1, ptr %f2, align 4
  ret i32 %c32
}

define internal void @cr_unget(ptr %cr, i32 %c) nounwind {
entry:
  %f4 = getelementptr %struct.CharReader, ptr %cr, i64 0, i32 4
  store i32 %c, ptr %f4, align 4
  ret void
}

; Scan one C scanf("%f")-compatible float token from CharReader -> 1=ok, 0=fail/eof
define internal i32 @cr_scan_f32(ptr %cr, ptr %out_f) nounwind {
entry:
  %tok = alloca [256 x i8], align 1
  %dv = alloca double, align 8
  call void @llvm.memset.p0.i64(ptr %tok, i8 0, i64 256, i1 false)
  br label %skip_ws
skip_ws:
  %c = call i32 @cr_get(ptr %cr)
  %eof = icmp slt i32 %c, 0
  br i1 %eof, label %ret0, label %chk_ws
chk_ws:
  %w0 = icmp eq i32 %c, 32
  %w1 = icmp sge i32 %c, 9
  %w2 = icmp sle i32 %c, 13
  %w12 = and i1 %w1, %w2
  %ws = or i1 %w0, %w12
  br i1 %ws, label %skip_ws, label %opt_sign

opt_sign:
  %is_pl = icmp eq i32 %c, 43
  %is_mn = icmp eq i32 %c, 45
  %has_sgn = or i1 %is_pl, %is_mn
  br i1 %has_sgn, label %take_sgn, label %chk_special
take_sgn:
  %sgn8 = trunc i32 %c to i8
  store i8 %sgn8, ptr %tok, align 1
  %c_after_s = call i32 @cr_get(ptr %cr)
  %eof_s = icmp slt i32 %c_after_s, 0
  br i1 %eof_s, label %ret0, label %chk_special

chk_special:
  %c0 = phi i32 [ %c_after_s, %take_sgn ], [ %c, %opt_sign ]
  %n0 = phi i32 [ 1, %take_sgn ], [ 0, %opt_sign ]
  %neg = phi i1 [ %is_mn, %take_sgn ], [ false, %opt_sign ]
  %is_i0 = icmp eq i32 %c0, 105 ; 'i'
  %is_I0 = icmp eq i32 %c0, 73  ; 'I'
  %is_inf0 = or i1 %is_i0, %is_I0
  br i1 %is_inf0, label %try_inf, label %chk_nan0

try_inf:
  %ci1 = call i32 @cr_get(ptr %cr)
  %in1a = icmp eq i32 %ci1, 110 ; 'n'
  %in1b = icmp eq i32 %ci1, 78  ; 'N'
  %in1 = or i1 %in1a, %in1b
  br i1 %in1, label %inf_2, label %unget_fail
inf_2:
  %ci2 = call i32 @cr_get(ptr %cr)
  %in2a = icmp eq i32 %ci2, 102 ; 'f'
  %in2b = icmp eq i32 %ci2, 70  ; 'F'
  %in2 = or i1 %in2a, %in2b
  br i1 %in2, label %inf_opt, label %unget_fail2
inf_opt:
  %ci3 = call i32 @cr_get(ptr %cr)
  %in3a = icmp eq i32 %ci3, 105 ; 'i'
  %in3b = icmp eq i32 %ci3, 73  ; 'I'
  %in3 = or i1 %in3a, %in3b
  br i1 %in3, label %inf_4, label %inf_unget3
inf_4:
  %ci4 = call i32 @cr_get(ptr %cr)
  %in4a = icmp eq i32 %ci4, 110 ; 'n'
  %in4b = icmp eq i32 %ci4, 78
  %in4 = or i1 %in4a, %in4b
  br i1 %in4, label %inf_5, label %unget_fail4
inf_5:
  %ci5 = call i32 @cr_get(ptr %cr)
  %in5a = icmp eq i32 %ci5, 105 ; 'i'
  %in5b = icmp eq i32 %ci5, 73
  %in5 = or i1 %in5a, %in5b
  br i1 %in5, label %inf_6, label %unget_fail5
inf_6:
  %ci6 = call i32 @cr_get(ptr %cr)
  %in6a = icmp eq i32 %ci6, 116 ; 't'
  %in6b = icmp eq i32 %ci6, 84
  %in6 = or i1 %in6a, %in6b
  br i1 %in6, label %inf_7, label %unget_fail6
inf_7:
  %ci7 = call i32 @cr_get(ptr %cr)
  %in7a = icmp eq i32 %ci7, 121 ; 'y'
  %in7b = icmp eq i32 %ci7, 89
  %in7 = or i1 %in7a, %in7b
  br i1 %in7, label %emit_inf, label %unget_fail7
inf_unget3:
  %u3_ok = icmp sge i32 %ci3, 0
  br i1 %u3_ok, label %do_u3, label %emit_inf
do_u3:
  call void @cr_unget(ptr %cr, i32 %ci3)
  br label %emit_inf
emit_inf:
  %inf_bits = select i1 %neg, i32 -8388608, i32 2139095040 ; -Inf / +Inf
  %inf_f = bitcast i32 %inf_bits to float
  store float %inf_f, ptr %out_f, align 4
  ret i32 1

chk_nan0:
  %is_n0 = icmp eq i32 %c0, 110 ; 'n'
  %is_N0 = icmp eq i32 %c0, 78  ; 'N'
  %is_nan0 = or i1 %is_n0, %is_N0
  br i1 %is_nan0, label %try_nan, label %int_loop
try_nan:
  %cn1 = call i32 @cr_get(ptr %cr)
  %na1a = icmp eq i32 %cn1, 97 ; 'a'
  %na1b = icmp eq i32 %cn1, 65 ; 'A'
  %na1 = or i1 %na1a, %na1b
  br i1 %na1, label %nan_2, label %unget_fail_n1
nan_2:
  %cn2 = call i32 @cr_get(ptr %cr)
  %na2a = icmp eq i32 %cn2, 110 ; 'n'
  %na2b = icmp eq i32 %cn2, 78  ; 'N'
  %na2 = or i1 %na2a, %na2b
  br i1 %na2, label %nan_opt, label %unget_fail_n2
nan_opt:
  %cn3 = call i32 @cr_get(ptr %cr)
  %is_lp = icmp eq i32 %cn3, 40 ; '('
  br i1 %is_lp, label %nan_paren, label %nan_unget3
nan_paren:
  %cnp = call i32 @cr_get(ptr %cr)
  %np_eof = icmp slt i32 %cnp, 0
  %np_rp = icmp eq i32 %cnp, 41 ; ')'
  %np_done = or i1 %np_eof, %np_rp
  br i1 %np_done, label %emit_nan, label %nan_paren
nan_unget3:
  %un3_ok = icmp sge i32 %cn3, 0
  br i1 %un3_ok, label %do_un3, label %emit_nan
do_un3:
  call void @cr_unget(ptr %cr, i32 %cn3)
  br label %emit_nan
emit_nan:
  %nan_bits = select i1 %neg, i32 -4194304, i32 2143289344 ; -qNaN / +qNaN
  %nan_f = bitcast i32 %nan_bits to float
  store float %nan_f, ptr %out_f, align 4
  ret i32 1

; Integer digits [0-9]*
int_loop:
  %ch_i = phi i32 [ %c0, %chk_nan0 ], [ %ch_in, %int_next ]
  %n_i = phi i32 [ %n0, %chk_nan0 ], [ %n_in, %int_next ]
  %hdig_i = phi i32 [ 0, %chk_nan0 ], [ 1, %int_next ]
  %snz_i = phi i32 [ 0, %chk_nan0 ], [ %snz_in, %int_next ]
  %hz_i = phi i32 [ 0, %chk_nan0 ], [ %hz_in, %int_next ]
  %id0 = icmp sge i32 %ch_i, 48
  %id1 = icmp sle i32 %ch_i, 57
  %is_id = and i1 %id0, %id1
  br i1 %is_id, label %int_step, label %chk_dot
int_step:
  %is_zero_d = icmp eq i32 %ch_i, 48
  %not_zero_d = xor i1 %is_zero_d, true
  %nz_b = zext i1 %not_zero_d to i32
  %snz_in = or i32 %snz_i, %nz_b
  %no_nz_yet = icmp eq i32 %snz_i, 0
  %already_z = icmp ne i32 %hz_i, 0
  %skip_lz0 = and i1 %is_zero_d, %no_nz_yet
  %skip_lz = and i1 %skip_lz0, %already_z
  %hz_b = zext i1 %is_zero_d to i32
  %hz_in = or i32 %hz_i, %hz_b
  %fit_i = icmp slt i32 %n_i, 220
  %not_skip = xor i1 %skip_lz, true
  %do_st_i = and i1 %fit_i, %not_skip
  br i1 %do_st_i, label %int_store, label %int_next
int_store:
  %n_i64 = sext i32 %n_i to i64
  %tp_i = getelementptr [256 x i8], ptr %tok, i64 0, i64 %n_i64
  %ch_i8 = trunc i32 %ch_i to i8
  store i8 %ch_i8, ptr %tp_i, align 1
  %ni_inc = add i32 %n_i, 1
  br label %int_next
int_next:
  %n_in = phi i32 [ %ni_inc, %int_store ], [ %n_i, %int_step ]
  %ch_in = call i32 @cr_get(ptr %cr)
  br label %int_loop

chk_dot:
  %is_dot = icmp eq i32 %ch_i, 46
  br i1 %is_dot, label %take_dot, label %chk_exp
take_dot:
  %fit_d = icmp slt i32 %n_i, 220
  br i1 %fit_d, label %dot_store, label %dot_next
dot_store:
  %nd64 = sext i32 %n_i to i64
  %tpd = getelementptr [256 x i8], ptr %tok, i64 0, i64 %nd64
  store i8 46, ptr %tpd, align 1
  %ni_p1 = add i32 %n_i, 1
  br label %dot_next
dot_next:
  %n_after_dot = phi i32 [ %ni_p1, %dot_store ], [ %n_i, %take_dot ]
  %ch_f0 = call i32 @cr_get(ptr %cr)
  br label %frac_loop

frac_loop:
  %ch_f = phi i32 [ %ch_f0, %dot_next ], [ %ch_fn, %frac_next ]
  %n_f = phi i32 [ %n_after_dot, %dot_next ], [ %n_fn, %frac_next ]
  %hdig_f = phi i32 [ %hdig_i, %dot_next ], [ 1, %frac_next ]
  %fd0 = icmp sge i32 %ch_f, 48
  %fd1 = icmp sle i32 %ch_f, 57
  %is_fd = and i1 %fd0, %fd1
  br i1 %is_fd, label %frac_step, label %chk_exp
frac_step:
  %fit_f = icmp slt i32 %n_f, 220
  br i1 %fit_f, label %frac_store, label %frac_next
frac_store:
  %nf64 = sext i32 %n_f to i64
  %tpf = getelementptr [256 x i8], ptr %tok, i64 0, i64 %nf64
  %ch_f8 = trunc i32 %ch_f to i8
  store i8 %ch_f8, ptr %tpf, align 1
  %nf_inc = add i32 %n_f, 1
  br label %frac_next
frac_next:
  %n_fn = phi i32 [ %nf_inc, %frac_store ], [ %n_f, %frac_step ]
  %ch_fn = call i32 @cr_get(ptr %cr)
  br label %frac_loop

chk_exp:
  %ch_e0 = phi i32 [ %ch_i, %chk_dot ], [ %ch_f, %frac_loop ]
  %n_e0 = phi i32 [ %n_i, %chk_dot ], [ %n_f, %frac_loop ]
  %hdig = phi i32 [ %hdig_i, %chk_dot ], [ %hdig_f, %frac_loop ]
  %no_dig = icmp eq i32 %hdig, 0
  br i1 %no_dig, label %unget_fail_e0, label %chk_e_char
chk_e_char:
  %is_el = icmp eq i32 %ch_e0, 101 ; 'e'
  %is_eu = icmp eq i32 %ch_e0, 69  ; 'E'
  %is_e = or i1 %is_el, %is_eu
  br i1 %is_e, label %take_e, label %unget_done

take_e:
  %ne64_0 = sext i32 %n_e0 to i64
  %tpe0 = getelementptr [256 x i8], ptr %tok, i64 0, i64 %ne64_0
  store i8 101, ptr %tpe0, align 1
  %n_e1 = add i32 %n_e0, 1
  %ce1 = call i32 @cr_get(ptr %cr)
  %es_pl = icmp eq i32 %ce1, 43
  %es_mn = icmp eq i32 %ce1, 45
  %es_sgn = or i1 %es_pl, %es_mn
  br i1 %es_sgn, label %take_esgn, label %exp_loop
take_esgn:
  %ne64_1 = sext i32 %n_e1 to i64
  %tpe1 = getelementptr [256 x i8], ptr %tok, i64 0, i64 %ne64_1
  %ce1_8 = trunc i32 %ce1 to i8
  store i8 %ce1_8, ptr %tpe1, align 1
  %n_e2 = add i32 %n_e1, 1
  %ce2 = call i32 @cr_get(ptr %cr)
  br label %exp_loop

exp_loop:
  %ch_ed = phi i32 [ %ce1, %take_e ], [ %ce2, %take_esgn ], [ %ch_edn, %exp_next ]
  %n_ed = phi i32 [ %n_e1, %take_e ], [ %n_e2, %take_esgn ], [ %n_edn, %exp_next ]
  %hed = phi i32 [ 0, %take_e ], [ 0, %take_esgn ], [ 1, %exp_next ]
  %ed0 = icmp sge i32 %ch_ed, 48
  %ed1 = icmp sle i32 %ch_ed, 57
  %is_ed = and i1 %ed0, %ed1
  br i1 %is_ed, label %exp_step, label %exp_done
exp_step:
  %fit_ed = icmp slt i32 %n_ed, 254
  br i1 %fit_ed, label %exp_store, label %exp_next
exp_store:
  %ned64 = sext i32 %n_ed to i64
  %tped = getelementptr [256 x i8], ptr %tok, i64 0, i64 %ned64
  %ch_ed8 = trunc i32 %ch_ed to i8
  store i8 %ch_ed8, ptr %tped, align 1
  %ned_inc = add i32 %n_ed, 1
  br label %exp_next
exp_next:
  %n_edn = phi i32 [ %ned_inc, %exp_store ], [ %n_ed, %exp_step ]
  %ch_edn = call i32 @cr_get(ptr %cr)
  br label %exp_loop
exp_done:
  %no_ed = icmp eq i32 %hed, 0
  br i1 %no_ed, label %unget_fail_ed, label %unget_done

unget_done:
  %ch_fin = phi i32 [ %ch_e0, %chk_e_char ], [ %ch_ed, %exp_done ]
  %n_fin = phi i32 [ %n_e0, %chk_e_char ], [ %n_ed, %exp_done ]
  %has_ug = icmp sge i32 %ch_fin, 0
  br i1 %has_ug, label %do_ug, label %do_parse
do_ug:
  call void @cr_unget(ptr %cr, i32 %ch_fin)
  br label %do_parse

do_parse:
  %nf64_fin = sext i32 %n_fin to i64
  %zp = getelementptr [256 x i8], ptr %tok, i64 0, i64 %nf64_fin
  store i8 0, ptr %zp, align 1
  %ok = call i32 @lml_parse_f64(ptr %tok, ptr null, ptr %dv)
  %good = icmp ne i32 %ok, 0
  br i1 %good, label %st_ok, label %ret0
st_ok:
  %d = load double, ptr %dv, align 8
  %f = fptrunc double %d to float
  store float %f, ptr %out_f, align 4
  ret i32 1

unget_fail:
  %uf_ok = icmp sge i32 %ci1, 0
  br i1 %uf_ok, label %ugf_do, label %ret0
ugf_do:
  call void @cr_unget(ptr %cr, i32 %ci1)
  ret i32 0
unget_fail2:
  %uf2_ok = icmp sge i32 %ci2, 0
  br i1 %uf2_ok, label %ugf2_do, label %ret0
ugf2_do:
  call void @cr_unget(ptr %cr, i32 %ci2)
  ret i32 0
unget_fail4:
  %uf4_ok = icmp sge i32 %ci4, 0
  br i1 %uf4_ok, label %ugf4_do, label %ret0
ugf4_do:
  call void @cr_unget(ptr %cr, i32 %ci4)
  ret i32 0
unget_fail5:
  %uf5_ok = icmp sge i32 %ci5, 0
  br i1 %uf5_ok, label %ugf5_do, label %ret0
ugf5_do:
  call void @cr_unget(ptr %cr, i32 %ci5)
  ret i32 0
unget_fail6:
  %uf6_ok = icmp sge i32 %ci6, 0
  br i1 %uf6_ok, label %ugf6_do, label %ret0
ugf6_do:
  call void @cr_unget(ptr %cr, i32 %ci6)
  ret i32 0
unget_fail7:
  %uf7_ok = icmp sge i32 %ci7, 0
  br i1 %uf7_ok, label %ugf7_do, label %ret0
ugf7_do:
  call void @cr_unget(ptr %cr, i32 %ci7)
  ret i32 0
unget_fail_n1:
  %ufn1_ok = icmp sge i32 %cn1, 0
  br i1 %ufn1_ok, label %ugfn1_do, label %ret0
ugfn1_do:
  call void @cr_unget(ptr %cr, i32 %cn1)
  ret i32 0
unget_fail_n2:
  %ufn2_ok = icmp sge i32 %cn2, 0
  br i1 %ufn2_ok, label %ugfn2_do, label %ret0
ugfn2_do:
  call void @cr_unget(ptr %cr, i32 %cn2)
  ret i32 0
unget_fail_e0:
  %ufe0_ok = icmp sge i32 %ch_e0, 0
  br i1 %ufe0_ok, label %ugfe0_do, label %ret0
ugfe0_do:
  call void @cr_unget(ptr %cr, i32 %ch_e0)
  ret i32 0
unget_fail_ed:
  %ufed_ok = icmp sge i32 %ch_ed, 0
  br i1 %ufed_ok, label %ugfed_do, label %ret0
ugfed_do:
  call void @cr_unget(ptr %cr, i32 %ch_ed)
  ret i32 0
ret0:
  ret i32 0
}

; Directory listing callback for cwd.pts via @lml_fs_list_dir
define internal i32 @cwd_list_cb(ptr %dname, i32 %is_dir, ptr %vctx) nounwind {
entry:
  %skip_d = icmp ne i32 %is_dir, 0
  br i1 %skip_d, label %ret0, label %chk_pfx
chk_pfx:
  %sw = call i32 @lml_str_starts_with(ptr %dname, ptr @s_pts_pfx)
  %match = icmp ne i32 %sw, 0
  br i1 %match, label %add_file, label %ret0
add_file:
  %arr_p = getelementptr %struct.CwdListCtx, ptr %vctx, i64 0, i32 0
  %cnt_p = getelementptr %struct.CwdListCtx, ptr %vctx, i64 0, i32 1
  %cap_p = getelementptr %struct.CwdListCtx, ptr %vctx, i64 0, i32 2
  %arr_c = load ptr, ptr %arr_p, align 8
  %cnt_c = load i32, ptr %cnt_p, align 4
  %cap_c = load i32, ptr %cap_p, align 4
  %need_g = icmp sge i32 %cnt_c, %cap_c
  br i1 %need_g, label %grow_arr, label %dup_name
grow_arr:
  %cap_hi = icmp sge i32 %cap_c, 1073741824
  br i1 %cap_hi, label %oom, label %do_grow
do_grow:
  %c2 = shl i32 %cap_c, 1
  %lt16 = icmp slt i32 %c2, 16
  %ncap_f = select i1 %lt16, i32 16, i32 %c2
  %nb = sext i32 %ncap_f to i64
  %nbytes = shl i64 %nb, 3
  %arr_g = call ptr @lml_realloc(ptr %arr_c, i64 %nbytes)
  %ag_null = icmp eq ptr %arr_g, null
  br i1 %ag_null, label %oom, label %grow_ok
grow_ok:
  store ptr %arr_g, ptr %arr_p, align 8
  store i32 %ncap_f, ptr %cap_p, align 4
  br label %dup_name
dup_name:
  %arr_u = phi ptr [ %arr_c, %add_file ], [ %arr_g, %grow_ok ]
  %copy = call ptr @lml_strdup(ptr %dname)
  %cp_null = icmp eq ptr %copy, null
  br i1 %cp_null, label %oom, label %store_name
store_name:
  %ci64 = sext i32 %cnt_c to i64
  %slot = getelementptr ptr, ptr %arr_u, i64 %ci64
  store ptr %copy, ptr %slot, align 8
  %cnt_inc = add i32 %cnt_c, 1
  store i32 %cnt_inc, ptr %cnt_p, align 4
  ret i32 0
oom:
  %oom_p = getelementptr %struct.CwdListCtx, ptr %vctx, i64 0, i32 3
  store i32 1, ptr %oom_p, align 4
  ret i32 1
ret0:
  ret i32 0
}

define internal void @init_cwd_files() nounwind {
entry:
  %ctx = alloca %struct.CwdListCtx, align 8
  %already = load i32, ptr @g_cwd_init, align 4
  %is_i = icmp ne i32 %already, 0
  br i1 %is_i, label %done, label %run_list
run_list:
  store i32 1, ptr @g_cwd_init, align 4
  store %struct.CwdListCtx zeroinitializer, ptr %ctx, align 8
  %rc = call i32 @lml_fs_list_dir(ptr @s_dot, ptr @cwd_list_cb, ptr %ctx)
  %arr_p = getelementptr %struct.CwdListCtx, ptr %ctx, i64 0, i32 0
  %cnt_p = getelementptr %struct.CwdListCtx, ptr %ctx, i64 0, i32 1
  %oom_p = getelementptr %struct.CwdListCtx, ptr %ctx, i64 0, i32 3
  %arr = load ptr, ptr %arr_p, align 8
  %cnt = load i32, ptr %cnt_p, align 4
  %oom = load i32, ptr %oom_p, align 4
  %is_oom = icmp ne i32 %oom, 0
  br i1 %is_oom, label %fail_oom, label %chk_rc
fail_oom:
  call void @lml_free(ptr %arr)
  call void @pbrt_error_exit(ptr @s_err_oom_sm)
  unreachable
chk_rc:
  %bad_rc = icmp slt i32 %rc, 0
  br i1 %bad_rc, label %fail_dir, label %save_res
fail_dir:
  call void @lml_free(ptr %arr)
  call void @pbrt_error_exit(ptr @s_err_opendir)
  unreachable
save_res:
  store ptr %arr, ptr @g_cwd_files, align 8
  store i32 %cnt, ptr @g_cwd_count, align 4
  store i32 0, ptr @g_cwd_offset, align 4
  br label %done
done:
  ret void
}

; ============================================================================
; Unified Sample Generator (all 16 sampler IDs)
; ============================================================================

define dso_local i32 @pspec_generate_samples(i32 %sid, i32 %npoints, i32 %iter, i32 %seed, ptr %out_pts, ptr %out_cnt) nounwind {
entry:
  %rng = alloca %struct.PbrtRNG, align 8
  %perm2 = alloca [64 x i16], align 2
  %perm3 = alloca [64 x i16], align 2
  %bin8 = alloca [8 x i8], align 4
  %f0_p = alloca float, align 4
  %f1_p = alloca float, align 4
  %file_cr = alloca %struct.CharReader, align 8

  switch i32 %sid, label %ret0 [
    i32 0, label %s_grid
    i32 1, label %s_lhs
    i32 2, label %s_halton
    i32 3, label %s_halton_perm
    i32 4, label %s_halton_owen
    i32 5, label %s_independent
    i32 6, label %s_stratified
    i32 7, label %s_pmj02bn
    i32 8, label %s_sobol_none
    i32 9, label %s_sobol_perm
    i32 10, label %s_sobol_fast
    i32 11, label %s_sobol_owen
    i32 12, label %s_sobol_z
    i32 13, label %s_stdin_bin
    i32 14, label %s_stdin_dat
    i32 15, label %s_cwd_pts
  ]

; --- 0: grid ---
s_grid:
  %np_d0 = sitofp i32 %npoints to double
  %sq_d0 = call double @llvm.sqrt.f64(double %np_d0)
  %sq0 = fptosi double %sq_d0 to i32
  %sq0_f = sitofp i32 %sq0 to float
  br label %gr_i
gr_i:
  %gi = phi i32 [ 0, %s_grid ], [ %gi1, %gr_inext ]
  %gcnt = phi i32 [ 0, %s_grid ], [ %gcnt_j, %gr_inext ]
  %gim = icmp slt i32 %gi, %sq0
  br i1 %gim, label %gr_j, label %gr_done
gr_j:
  %gj = phi i32 [ 0, %gr_i ], [ %gj1, %gr_j ]
  %gc = phi i32 [ %gcnt, %gr_i ], [ %gc1, %gr_j ]
  %gif = sitofp i32 %gi to float
  %gjf = sitofp i32 %gj to float
  %gx = fdiv float %gif, %sq0_f
  %gy = fdiv float %gjf, %sq0_f
  %gc64 = sext i32 %gc to i64
  %gb = shl i64 %gc64, 1
  %gb1 = add i64 %gb, 1
  %gxp = getelementptr float, ptr %out_pts, i64 %gb
  %gyp = getelementptr float, ptr %out_pts, i64 %gb1
  store float %gx, ptr %gxp, align 4
  store float %gy, ptr %gyp, align 4
  %gc1 = add i32 %gc, 1
  %gj1 = add i32 %gj, 1
  %gjm = icmp slt i32 %gj1, %sq0
  br i1 %gjm, label %gr_j, label %gr_inext
gr_inext:
  %gcnt_j = phi i32 [ %gc1, %gr_j ]
  %gi1 = add i32 %gi, 1
  br label %gr_i
gr_done:
  store i32 %gcnt, ptr %out_cnt, align 4
  ret i32 1

; --- 1: lhs ---
s_lhs:
  %sd64_l = sext i32 %seed to i64
  %it64_l = sext i32 %iter to i64
  call void @lml_rng_set_sequence(ptr %rng, i64 %sd64_l, i64 %it64_l)
  %np_fl = sitofp i32 %npoints to float
  br label %lhs_diag
lhs_diag:
  %li = phi i32 [ 0, %s_lhs ], [ %li1, %lhs_dstep ]
  %lm = icmp slt i32 %li, %npoints
  br i1 %lm, label %lhs_dstep, label %lhs_shuf
lhs_dstep:
  %lif = sitofp i32 %li to float
  ; Match GCC right-to-left evaluation order (and pbrt-cs): y first, then x
  %uy = call float @lml_rng_uniform_f32(ptr %rng)
  %ux = call float @lml_rng_uniform_f32(ptr %rng)
  %sy = fadd float %lif, %uy
  %sx = fadd float %lif, %ux
  %py = fdiv float %sy, %np_fl
  %px = fdiv float %sx, %np_fl
  %li64 = sext i32 %li to i64
  %lb = shl i64 %li64, 1
  %lb1 = add i64 %lb, 1
  %lxp = getelementptr float, ptr %out_pts, i64 %lb
  %lyp = getelementptr float, ptr %out_pts, i64 %lb1
  store float %px, ptr %lxp, align 4
  store float %py, ptr %lyp, align 4
  %li1 = add i32 %li, 1
  br label %lhs_diag
lhs_shuf:
  %si = phi i32 [ 0, %lhs_diag ], [ %si1, %lhs_sstep ]
  %sm = icmp slt i32 %si, %npoints
  br i1 %sm, label %lhs_sstep, label %lhs_done
lhs_sstep:
  %rem_l = sub i32 %npoints, %si
  %off_l = call i32 @lml_rng_uniform_u32_bound(ptr %rng, i32 %rem_l)
  %oth = add i32 %si, %off_l
  %si64 = sext i32 %si to i64
  %ot64 = sext i32 %oth to i64
  %sb = shl i64 %si64, 1
  %ob = shl i64 %ot64, 1
  %pxa = getelementptr float, ptr %out_pts, i64 %sb
  %pxb = getelementptr float, ptr %out_pts, i64 %ob
  %va = load float, ptr %pxa, align 4
  %vb = load float, ptr %pxb, align 4
  store float %vb, ptr %pxa, align 4
  store float %va, ptr %pxb, align 4
  %si1 = add i32 %si, 1
  br label %lhs_shuf
lhs_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 2: halton ---
s_halton:
  br label %h_loop
h_loop:
  %hi = phi i32 [ 0, %s_halton ], [ %hi1, %h_step ]
  %hm = icmp slt i32 %hi, %npoints
  br i1 %hm, label %h_step, label %h_done
h_step:
  %hi64 = sext i32 %hi to i64
  %hx = call float @radical_inverse_base(i64 2, i64 9223372036854775805, float 0.5, i64 %hi64)
  %hy = call float @radical_inverse_base(i64 3, i64 6148914691236517202, float 0x3FD5555560000000, i64 %hi64)
  %hb = shl i64 %hi64, 1
  %hb1 = add i64 %hb, 1
  %hxp = getelementptr float, ptr %out_pts, i64 %hb
  %hyp = getelementptr float, ptr %out_pts, i64 %hb1
  store float %hx, ptr %hxp, align 4
  store float %hy, ptr %hyp, align 4
  %hi1 = add i32 %hi, 1
  br label %h_loop
h_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 3: halton.permutedigits ---
s_halton_perm:
  %sd64_hp = sext i32 %seed to i64
  %it64_hp = sext i32 %iter to i64
  call void @lml_rng_set_sequence(ptr %rng, i64 %sd64_hp, i64 %it64_hp)
  %pseed2 = call i32 @lml_rng_uniform_u32(ptr %rng)
  %pseed3 = call i32 @lml_rng_uniform_u32(ptr %rng)
  ; Build DigitPermutation for base 2 (24 digits)
  br label %dp2_loop
dp2_loop:
  %d2 = phi i32 [ 0, %s_halton_perm ], [ %d2_1, %dp2_step ]
  %d2m = icmp slt i32 %d2, 25
  br i1 %d2m, label %dp2_step, label %dp3_loop
dp2_step:
  %ds2 = call i64 @hash_3i32(i32 2, i32 %d2, i32 %pseed2)
  %ds2_32 = trunc i64 %ds2 to i32
  %p2_0 = call i32 @permutation_element(i32 0, i32 2, i32 %ds2_32)
  %p2_1 = call i32 @permutation_element(i32 1, i32 2, i32 %ds2_32)
  %p2_0s = trunc i32 %p2_0 to i16
  %p2_1s = trunc i32 %p2_1 to i16
  %d2_64 = sext i32 %d2 to i64
  %d2b = shl i64 %d2_64, 1
  %d2b1 = add i64 %d2b, 1
  %ep2_0 = getelementptr [64 x i16], ptr %perm2, i64 0, i64 %d2b
  %ep2_1 = getelementptr [64 x i16], ptr %perm2, i64 0, i64 %d2b1
  store i16 %p2_0s, ptr %ep2_0, align 2
  store i16 %p2_1s, ptr %ep2_1, align 2
  %d2_1 = add i32 %d2, 1
  br label %dp2_loop
dp3_loop:
  %d3 = phi i32 [ 0, %dp2_loop ], [ %d3_1, %dp3_step ]
  %d3m = icmp slt i32 %d3, 17
  br i1 %d3m, label %dp3_step, label %hp_loop
dp3_step:
  %ds3 = call i64 @hash_3i32(i32 3, i32 %d3, i32 %pseed3)
  %ds3_32 = trunc i64 %ds3 to i32
  %p3_0 = call i32 @permutation_element(i32 0, i32 3, i32 %ds3_32)
  %p3_1 = call i32 @permutation_element(i32 1, i32 3, i32 %ds3_32)
  %p3_2 = call i32 @permutation_element(i32 2, i32 3, i32 %ds3_32)
  %p3_0s = trunc i32 %p3_0 to i16
  %p3_1s = trunc i32 %p3_1 to i16
  %p3_2s = trunc i32 %p3_2 to i16
  %d3_64 = sext i32 %d3 to i64
  %d3b = mul i64 %d3_64, 3
  %d3b1 = add i64 %d3b, 1
  %d3b2 = add i64 %d3b, 2
  %ep3_0 = getelementptr [64 x i16], ptr %perm3, i64 0, i64 %d3b
  %ep3_1 = getelementptr [64 x i16], ptr %perm3, i64 0, i64 %d3b1
  %ep3_2 = getelementptr [64 x i16], ptr %perm3, i64 0, i64 %d3b2
  store i16 %p3_0s, ptr %ep3_0, align 2
  store i16 %p3_1s, ptr %ep3_1, align 2
  store i16 %p3_2s, ptr %ep3_2, align 2
  %d3_1 = add i32 %d3, 1
  br label %dp3_loop

hp_loop:
  %hpi = phi i32 [ 0, %dp3_loop ], [ %hpi1, %hp_store ]
  %hpm = icmp slt i32 %hpi, %npoints
  br i1 %hpm, label %hp_b2, label %hp_done
hp_b2:
  %hpi64 = sext i32 %hpi to i64
  br label %hp2_l
hp2_l:
  %a2 = phi i64 [ %hpi64, %hp_b2 ], [ %a2n, %hp2_s ]
  %r2 = phi i64 [ 0, %hp_b2 ], [ %r2n, %hp2_s ]
  %im2 = phi float [ 1.0, %hp_b2 ], [ %im2n, %hp2_s ]
  %di2 = phi i32 [ 0, %hp_b2 ], [ %di2n, %hp2_s ]
  %om2 = fsub float 1.0, %im2
  %c2_1 = fcmp olt float %om2, 1.0
  %c2_2 = icmp slt i32 %di2, 25
  %c2_m = and i1 %c2_1, %c2_2
  br i1 %c2_m, label %hp2_s, label %hp_b3
hp2_s:
  %a2n = lshr i64 %a2, 1
  %dg2 = and i64 %a2, 1
  %di2_64 = sext i32 %di2 to i64
  %ix2_0 = shl i64 %di2_64, 1
  %ix2 = add i64 %ix2_0, %dg2
  %pp2 = getelementptr [64 x i16], ptr %perm2, i64 0, i64 %ix2
  %pv2 = load i16, ptr %pp2, align 2
  %pv2_64 = zext i16 %pv2 to i64
  %r2_0 = shl i64 %r2, 1
  %r2n = add i64 %r2_0, %pv2_64
  %im2n = fmul float %im2, 0.5
  %di2n = add i32 %di2, 1
  br label %hp2_l
hp_b3:
  %rf2 = uitofp i64 %r2 to float
  %vx2_0 = fmul float %im2, %rf2
  %ov2 = fcmp ogt float %vx2_0, 0x3FEFFFFFE0000000
  %hpx = select i1 %ov2, float 0x3FEFFFFFE0000000, float %vx2_0
  br label %hp3_l
hp3_l:
  %a3 = phi i64 [ %hpi64, %hp_b3 ], [ %a3n, %hp3_s ]
  %r3 = phi i64 [ 0, %hp_b3 ], [ %r3n, %hp3_s ]
  %im3 = phi float [ 1.0, %hp_b3 ], [ %im3n, %hp3_s ]
  %di3 = phi i32 [ 0, %hp_b3 ], [ %di3n, %hp3_s ]
  %t3m = fmul float 2.0, %im3
  %om3 = fsub float 1.0, %t3m
  %c3_1 = fcmp olt float %om3, 1.0
  %c3_2 = icmp slt i32 %di3, 17
  %c3_m = and i1 %c3_1, %c3_2
  br i1 %c3_m, label %hp3_s, label %hp_store
hp3_s:
  %a3n = udiv i64 %a3, 3
  %m3n = mul i64 %a3n, 3
  %dg3 = sub i64 %a3, %m3n
  %di3_64 = sext i32 %di3 to i64
  %ix3_0 = mul i64 %di3_64, 3
  %ix3 = add i64 %ix3_0, %dg3
  %pp3 = getelementptr [64 x i16], ptr %perm3, i64 0, i64 %ix3
  %pv3 = load i16, ptr %pp3, align 2
  %pv3_64 = zext i16 %pv3 to i64
  %r3_0 = mul i64 %r3, 3
  %r3n = add i64 %r3_0, %pv3_64
  %im3n = fmul float %im3, 0x3FD5555560000000
  %di3n = add i32 %di3, 1
  br label %hp3_l
hp_store:
  %rf3 = uitofp i64 %r3 to float
  %vy3_0 = fmul float %im3, %rf3
  %ov3 = fcmp ogt float %vy3_0, 0x3FEFFFFFE0000000
  %hpy = select i1 %ov3, float 0x3FEFFFFFE0000000, float %vy3_0
  %hpb = shl i64 %hpi64, 1
  %hpb1 = add i64 %hpb, 1
  %hpxp = getelementptr float, ptr %out_pts, i64 %hpb
  %hpyp = getelementptr float, ptr %out_pts, i64 %hpb1
  store float %hpx, ptr %hpxp, align 4
  store float %hpy, ptr %hpyp, align 4
  %hpi1 = add i32 %hpi, 1
  br label %hp_loop
hp_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 4: halton.owen ---
s_halton_owen:
  %sd64_ho = sext i32 %seed to i64
  %it64_ho = sext i32 %iter to i64
  call void @lml_rng_set_sequence(ptr %rng, i64 %sd64_ho, i64 %it64_ho)
  %hr0 = call i32 @lml_rng_uniform_u32(ptr %rng)
  %hr1 = call i32 @lml_rng_uniform_u32(ptr %rng)
  br label %ho_loop
ho_loop:
  %hoi = phi i32 [ 0, %s_halton_owen ], [ %hoi1, %ho_step ]
  %hom = icmp slt i32 %hoi, %npoints
  br i1 %hom, label %ho_step, label %ho_done
ho_step:
  %hoi64 = sext i32 %hoi to i64
  %hox = call float @sobol_sample_2d(i64 %hoi64, i32 0, i32 3, i32 %hr0)
  %hoy = call float @owen_scrambled_ri_base3(i64 %hoi64, i32 %hr1)
  %hob = shl i64 %hoi64, 1
  %hob1 = add i64 %hob, 1
  %hoxp = getelementptr float, ptr %out_pts, i64 %hob
  %hoyp = getelementptr float, ptr %out_pts, i64 %hob1
  store float %hox, ptr %hoxp, align 4
  store float %hoy, ptr %hoyp, align 4
  %hoi1 = add i32 %hoi, 1
  br label %ho_loop
ho_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 5: independent ---
s_independent:
  %ind_h = call i64 @hash_3i32(i32 0, i32 0, i32 %seed)
  %ind_m = call i64 @lml_mix_bits(i64 %ind_h)
  br label %ind_loop
ind_loop:
  %ii = phi i32 [ 0, %s_independent ], [ %ii1, %ind_step ]
  %im = icmp slt i32 %ii, %npoints
  br i1 %im, label %ind_step, label %ind_done
ind_step:
  call void @lml_rng_set_sequence(ptr %rng, i64 %ind_h, i64 %ind_m)
  %ii64 = sext i32 %ii to i64
  %adv = shl i64 %ii64, 16
  call void @lml_rng_advance(ptr %rng, i64 %adv)
  %ix = call float @lml_rng_uniform_f32(ptr %rng)
  %iy = call float @lml_rng_uniform_f32(ptr %rng)
  %ib = shl i64 %ii64, 1
  %ib1 = add i64 %ib, 1
  %ixp = getelementptr float, ptr %out_pts, i64 %ib
  %iyp = getelementptr float, ptr %out_pts, i64 %ib1
  store float %ix, ptr %ixp, align 4
  store float %iy, ptr %iyp, align 4
  %ii1 = add i32 %ii, 1
  br label %ind_loop
ind_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 6: stratified ---
s_stratified:
  %np_ds = sitofp i32 %npoints to double
  %sq_ds = call double @llvm.sqrt.f64(double %np_ds)
  %sqs = fptosi double %sq_ds to i32
  %spp_s = mul i32 %sqs, %sqs
  %sqs_f = sitofp i32 %sqs to float
  %st_h3 = call i64 @hash_3i32(i32 0, i32 0, i32 %seed)
  %st_m3 = call i64 @lml_mix_bits(i64 %st_h3)
  %st_h4 = call i64 @hash_4i32(i32 0, i32 0, i32 0, i32 %seed)
  %st_h4_32 = trunc i64 %st_h4 to i32
  br label %st_loop
st_loop:
  %sti = phi i32 [ 0, %s_stratified ], [ %sti1, %st_step ]
  %stm = icmp slt i32 %sti, %spp_s
  br i1 %stm, label %st_step, label %st_done
st_step:
  call void @lml_rng_set_sequence(ptr %rng, i64 %st_h3, i64 %st_m3)
  %sti64 = sext i32 %sti to i64
  %st_adv = shl i64 %sti64, 16
  call void @lml_rng_advance(ptr %rng, i64 %st_adv)
  %strat = call i32 @permutation_element(i32 %sti, i32 %spp_s, i32 %st_h4_32)
  %sx_i = srem i32 %strat, %sqs
  %sy_i = sdiv i32 %strat, %sqs
  %dx = call float @lml_rng_uniform_f32(ptr %rng)
  %dy = call float @lml_rng_uniform_f32(ptr %rng)
  %sxf = sitofp i32 %sx_i to float
  %syf = sitofp i32 %sy_i to float
  %rx0 = fadd float %sxf, %dx
  %ry0 = fadd float %syf, %dy
  %rx = fdiv float %rx0, %sqs_f
  %ry = fdiv float %ry0, %sqs_f
  %stb = shl i64 %sti64, 1
  %stb1 = add i64 %stb, 1
  %stxp = getelementptr float, ptr %out_pts, i64 %stb
  %styp = getelementptr float, ptr %out_pts, i64 %stb1
  store float %rx, ptr %stxp, align 4
  store float %ry, ptr %styp, align 4
  %sti1 = add i32 %sti, 1
  br label %st_loop
st_done:
  store i32 %spp_s, ptr %out_cnt, align 4
  ret i32 1

; --- 7: pmj02bn ---
s_pmj02bn:
  %too_big_pmj = icmp sgt i32 %npoints, 65536
  br i1 %too_big_pmj, label %err_pmj, label %pmj_go
err_pmj:
  call void @pbrt_error_exit(ptr @s_err_pmjmax)
  unreachable
pmj_go:
  ; StartPixelSample((0,0), i, 0) sets dimension=2 -> pmjInstance=1, BlueNoise(2,0,0), BlueNoise(3,0,0)
  %bn_x = call float @bluenoise_val(i32 2, i32 0, i32 0)
  %bn_y = call float @bluenoise_val(i32 3, i32 0, i32 0)
  br label %pmj_loop
pmj_loop:
  %pi = phi i32 [ 0, %pmj_go ], [ %pi1, %pmj_step ]
  %pm = icmp slt i32 %pi, %npoints
  br i1 %pm, label %pmj_step, label %pmj_done
pmj_step:
  %pi64 = sext i32 %pi to i64
  %set_off = add i64 65536, %pi64 ; set 1 * 65536 + i
  %uoff = shl i64 %set_off, 1
  %uoff1 = add i64 %uoff, 1
  %up0 = getelementptr i32, ptr @g_pmj02_samples, i64 %uoff
  %up1 = getelementptr i32, ptr @g_pmj02_samples, i64 %uoff1
  %uv0 = load i32, ptr %up0, align 4
  %uv1 = load i32, ptr %up1, align 4
  %ud0 = uitofp i32 %uv0 to double
  %ud1 = uitofp i32 %uv1 to double
  %ux0d = fdiv double %ud0, 4294967296.0
  %uy0d = fdiv double %ud1, 4294967296.0
  %ux0 = fptrunc double %ux0d to float
  %uy0 = fptrunc double %uy0d to float
  %ux1 = fadd float %ux0, %bn_x
  %uy1 = fadd float %uy0, %bn_y
  %gx1 = fcmp oge float %ux1, 1.0
  %gy1 = fcmp oge float %uy1, 1.0
  %ux1m = fsub float %ux1, 1.0
  %uy1m = fsub float %uy1, 1.0
  %ux2 = select i1 %gx1, float %ux1m, float %ux1
  %uy2 = select i1 %gy1, float %uy1m, float %uy1
  %ox = fcmp ogt float %ux2, 0x3FEFFFFFE0000000
  %oy = fcmp ogt float %uy2, 0x3FEFFFFFE0000000
  %uxf = select i1 %ox, float 0x3FEFFFFFE0000000, float %ux2
  %uyf = select i1 %oy, float 0x3FEFFFFFE0000000, float %uy2
  %pb = shl i64 %pi64, 1
  %pb1 = add i64 %pb, 1
  %pxp = getelementptr float, ptr %out_pts, i64 %pb
  %pyp = getelementptr float, ptr %out_pts, i64 %pb1
  store float %uxf, ptr %pxp, align 4
  store float %uyf, ptr %pyp, align 4
  %pi1 = add i32 %pi, 1
  br label %pmj_loop
pmj_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 8..11: PaddedSobol (None, PermuteDigits, FastOwen, Owen) ---
s_sobol_none:
  br label %psobol_go
s_sobol_perm:
  br label %psobol_go
s_sobol_fast:
  br label %psobol_go
s_sobol_owen:
  br label %psobol_go
psobol_go:
  %rmode = phi i32 [ 0, %s_sobol_none ], [ 1, %s_sobol_perm ], [ 2, %s_sobol_fast ], [ 3, %s_sobol_owen ]
  %psh = call i64 @hash_4i32(i32 0, i32 0, i32 0, i32 %seed)
  %psh0 = trunc i64 %psh to i32
  %psh1_64 = lshr i64 %psh, 32
  %psh1 = trunc i64 %psh1_64 to i32
  br label %ps_loop
ps_loop:
  %psi = phi i32 [ 0, %psobol_go ], [ %psi1, %ps_step ]
  %psm = icmp slt i32 %psi, %npoints
  br i1 %psm, label %ps_step, label %ps_done
ps_step:
  %pidx = call i32 @permutation_element(i32 %psi, i32 %npoints, i32 %psh0)
  %pidx64 = zext i32 %pidx to i64
  %psx = call float @sobol_sample_2d(i64 %pidx64, i32 0, i32 %rmode, i32 %psh0)
  %psy = call float @sobol_sample_2d(i64 %pidx64, i32 1, i32 %rmode, i32 %psh1)
  %psi64 = sext i32 %psi to i64
  %psb = shl i64 %psi64, 1
  %psb1 = add i64 %psb, 1
  %psxp = getelementptr float, ptr %out_pts, i64 %psb
  %psyp = getelementptr float, ptr %out_pts, i64 %psb1
  store float %psx, ptr %psxp, align 4
  store float %psy, ptr %psyp, align 4
  %psi1 = add i32 %psi, 1
  br label %ps_loop
ps_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 12: sobol.z (ZSobolSampler with Owen randomization) ---
s_sobol_z:
  %zpos = icmp sgt i32 %npoints, 0
  %zpm1 = sub i32 %npoints, 1
  %zand = and i32 %npoints, %zpm1
  %zpow2 = icmp eq i32 %zand, 0
  %zok = and i1 %zpos, %zpow2
  br i1 %zok, label %sz_init, label %sz_err
sz_err:
  call void @pbrt_error_exit(ptr @s_err_zpow2)
  unreachable
sz_init:
  %log2_np = call i32 @llvm.cttz.i32(i32 %npoints, i1 true)
  %half_l = lshr i32 %log2_np, 1
  %zn = shl i32 1, %half_l
  %zn2 = mul i32 %zn, %zn
  %zspp = sdiv i32 %npoints, %zn2
  %log2_spp = call i32 @llvm.cttz.i32(i32 %zspp, i1 true)
  %l4_0 = add i32 %log2_spp, 1
  %log4_spp = sdiv i32 %l4_0, 2
  %nb4 = add i32 %half_l, %log4_spp
  %p2s_i = and i32 %log2_spp, 1
  %pow2s = icmp ne i32 %p2s_i, 0
  %last_dig = select i1 %pow2s, i32 1, i32 0
  %zn_f = sitofp i32 %zn to float
  %l2spp64 = zext i32 %log2_spp to i64
  br label %zy_loop

zy_loop:
  %zy = phi i32 [ 0, %sz_init ], [ %zy1, %zy_next ]
  %zcnt_y = phi i32 [ 0, %sz_init ], [ %zcnt_x_end, %zy_next ]
  %zym = icmp slt i32 %zy, %zn
  br i1 %zym, label %zx_loop, label %sz_done

zx_loop:
  %zx = phi i32 [ 0, %zy_loop ], [ %zx1, %zx_next ]
  %zcnt_x = phi i32 [ %zcnt_y, %zy_loop ], [ %zcnt_s_end, %zx_next ]
  %zxm = icmp slt i32 %zx, %zn
  br i1 %zxm, label %zx_body, label %zy_next

zx_body:
  %m0 = call i64 @encode_morton2(i32 %zx, i32 %zy)
  %morton = shl i64 %m0, %l2spp64
  %zxf = sitofp i32 %zx to float
  %zyf = sitofp i32 %zy to float
  br label %zs_loop

zs_loop:
  %zs = phi i32 [ 0, %zx_body ], [ %zs1, %zs_next ]
  %zdim = phi i32 [ 0, %zx_body ], [ %zdim_n, %zs_next ]
  %zcnt = phi i32 [ %zcnt_x, %zx_body ], [ %zcnt1, %zs_next ]
  %zsm = icmp slt i32 %zs, %zspp
  br i1 %zsm, label %zs_getidx, label %zx_next

zs_getidx:
  ; GetSampleIndex(morton, zdim, nb4, pow2s, last_dig)
  %dmul = mul i32 %zdim, 1431655765 ; 0x55555555u * (uint)dimension
  %dmul64 = zext i32 %dmul to i64
  %bi0 = sub i32 %nb4, 1
  br label %zb_loop
zb_loop:
  %bi = phi i32 [ %bi0, %zs_getidx ], [ %bi1, %zb_step ]
  %sidx = phi i64 [ 0, %zs_getidx ], [ %sidx1, %zb_step ]
  %bm = icmp sge i32 %bi, %last_dig
  br i1 %bm, label %zb_step, label %zb_tail
zb_step:
  %bi2 = shl i32 %bi, 1
  %dsh0 = sub i32 %bi2, %last_dig
  %dsh64 = zext i32 %dsh0 to i64
  %m_sh = lshr i64 %morton, %dsh64
  %dig0 = and i64 %m_sh, 3
  %hi_sh = add i64 %dsh64, 2
  %hi_d = lshr i64 %morton, %hi_sh
  %hx0 = xor i64 %hi_d, %dmul64
  %hmb = call i64 @lml_mix_bits(i64 %hx0)
  %hmb_s = lshr i64 %hmb, 24
  %perm_i = urem i64 %hmb_s, 24
  %p_base = shl i64 %perm_i, 2
  %p_slot = add i64 %p_base, %dig0
  %pp_z = getelementptr [96 x i8], ptr @c_zperms, i64 0, i64 %p_slot
  %ndig8 = load i8, ptr %pp_z, align 1
  %ndig64 = zext i8 %ndig8 to i64
  %nd_sh = shl i64 %ndig64, %dsh64
  %sidx1 = or i64 %sidx, %nd_sh
  %bi1 = sub i32 %bi, 1
  br label %zb_loop

zb_tail:
  br i1 %pow2s, label %zb_pow2, label %zs_eval
zb_pow2:
  %m_b0 = and i64 %morton, 1
  %m_hi = lshr i64 %morton, 1
  %tx0 = xor i64 %m_hi, %dmul64
  %tmb = call i64 @lml_mix_bits(i64 %tx0)
  %tbit = and i64 %tmb, 1
  %ld_x = xor i64 %m_b0, %tbit
  %sidx_p2 = or i64 %sidx, %ld_x
  br label %zs_eval

zs_eval:
  %sidx_fin = phi i64 [ %sidx, %zb_tail ], [ %sidx_p2, %zb_pow2 ]
  %zdim_n = add i32 %zdim, 2
  %zbits = call i64 @hash_2i32(i32 %zdim_n, i32 %seed)
  %zh0 = trunc i64 %zbits to i32
  %zh1_64 = lshr i64 %zbits, 32
  %zh1 = trunc i64 %zh1_64 to i32
  %zu0 = call float @sobol_sample_2d(i64 %sidx_fin, i32 0, i32 3, i32 %zh0)
  %zu1 = call float @sobol_sample_2d(i64 %sidx_fin, i32 1, i32 3, i32 %zh1)
  %px_0 = fadd float %zxf, %zu0
  %py_0 = fadd float %zyf, %zu1
  %zpx = fdiv float %px_0, %zn_f
  %zpy = fdiv float %py_0, %zn_f
  %zc64 = sext i32 %zcnt to i64
  %zb = shl i64 %zc64, 1
  %zb1 = add i64 %zb, 1
  %zxp = getelementptr float, ptr %out_pts, i64 %zb
  %zyp = getelementptr float, ptr %out_pts, i64 %zb1
  store float %zpx, ptr %zxp, align 4
  store float %zpy, ptr %zyp, align 4
  %zcnt1 = add i32 %zcnt, 1
  br label %zs_next
zs_next:
  %zs1 = add i32 %zs, 1
  br label %zs_loop

zx_next:
  %zcnt_s_end = phi i32 [ %zcnt, %zs_loop ]
  %zx1 = add i32 %zx, 1
  br label %zx_loop

zy_next:
  %zcnt_x_end = phi i32 [ %zcnt_x, %zx_loop ]
  %zy1 = add i32 %zy, 1
  br label %zy_loop

sz_done:
  store i32 %zcnt_y, ptr %out_cnt, align 4
  ret i32 1

; --- 13: stdin.binary ---
s_stdin_bin:
  br label %sb_loop
sb_loop:
  %sbi = phi i32 [ 0, %s_stdin_bin ], [ %sbi1, %sb_store ]
  %sbm = icmp slt i32 %sbi, %npoints
  br i1 %sbm, label %sb_rd, label %sb_done
sb_rd:
  br label %sb_rloop
sb_rloop:
  %rn = phi i64 [ 0, %sb_rd ], [ %rn1, %sb_rstep ]
  %rm = icmp slt i64 %rn, 8
  br i1 %rm, label %sb_rstep, label %sb_store
sb_rstep:
  %rrem = sub i64 8, %rn
  %rdst = getelementptr [8 x i8], ptr %bin8, i64 0, i64 %rn
  %rgot = call i64 @lml_fs_read(i64 0, ptr %rdst, i64 %rrem)
  %reof = icmp sle i64 %rgot, 0
  %rn1 = add i64 %rn, %rgot
  br i1 %reof, label %sb_eof, label %sb_rloop
sb_eof:
  %partial_b = icmp sgt i32 %sbi, 1
  br i1 %partial_b, label %sb_err, label %ret0
sb_err:
  call void @pbrt_error_exit(ptr @s_err_partial)
  unreachable
sb_store:
  %bf0 = load float, ptr %bin8, align 4
  %bf1_p = getelementptr i8, ptr %bin8, i64 4
  %bf1 = load float, ptr %bf1_p, align 4
  %sbi64 = sext i32 %sbi to i64
  %sbb = shl i64 %sbi64, 1
  %sbb1 = add i64 %sbb, 1
  %sbxp = getelementptr float, ptr %out_pts, i64 %sbb
  %sbyp = getelementptr float, ptr %out_pts, i64 %sbb1
  store float %bf0, ptr %sbxp, align 4
  store float %bf1, ptr %sbyp, align 4
  %sbi1 = add i32 %sbi, 1
  br label %sb_loop
sb_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 14: stdin.dat ---
s_stdin_dat:
  %si_in = load i32, ptr @g_stdin_init, align 4
  %is_si = icmp ne i32 %si_in, 0
  br i1 %is_si, label %sd_loop, label %sd_init
sd_init:
  call void @cr_init(ptr @g_stdin_reader, i64 0)
  store i32 1, ptr @g_stdin_init, align 4
  br label %sd_loop
sd_loop:
  %sdi = phi i32 [ 0, %s_stdin_dat ], [ 0, %sd_init ], [ %sdi1, %sd_store ]
  %sdm = icmp slt i32 %sdi, %npoints
  br i1 %sdm, label %sd_scan, label %sd_hash
sd_scan:
  %ok_d0 = call i32 @cr_scan_f32(ptr @g_stdin_reader, ptr %f0_p)
  %g_d0 = icmp ne i32 %ok_d0, 0
  br i1 %g_d0, label %sd_scan1, label %sd_eof
sd_scan1:
  %ok_d1 = call i32 @cr_scan_f32(ptr @g_stdin_reader, ptr %f1_p)
  %g_d1 = icmp ne i32 %ok_d1, 0
  br i1 %g_d1, label %sd_store, label %sd_eof
sd_eof:
  %partial_d = icmp sgt i32 %sdi, 1
  br i1 %partial_d, label %sd_err, label %ret0
sd_err:
  call void @pbrt_error_exit(ptr @s_err_partial)
  unreachable
sd_store:
  %df0 = load float, ptr %f0_p, align 4
  %df1 = load float, ptr %f1_p, align 4
  %sdi64 = sext i32 %sdi to i64
  %sdb = shl i64 %sdi64, 1
  %sdb1 = add i64 %sdb, 1
  %sdxp = getelementptr float, ptr %out_pts, i64 %sdb
  %sdyp = getelementptr float, ptr %out_pts, i64 %sdb1
  store float %df0, ptr %sdxp, align 4
  store float %df1, ptr %sdyp, align 4
  %sdi1 = add i32 %sdi, 1
  br label %sd_loop
sd_hash:
  ; Skip until '#' (35) or EOF (-1)
  %hc = call i32 @cr_get(ptr @g_stdin_reader)
  %is_h = icmp eq i32 %hc, 35
  %is_e = icmp slt i32 %hc, 0
  %hd = or i1 %is_h, %is_e
  br i1 %hd, label %sd_done, label %sd_hash
sd_done:
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

; --- 15: cwd.pts ---
s_cwd_pts:
  call void @init_cwd_files()
  %ccnt = load i32, ptr @g_cwd_count, align 4
  %no_cf = icmp sle i32 %ccnt, 0
  br i1 %no_cf, label %err_nocwd, label %cwd_retry
err_nocwd:
  call void @pbrt_error_exit(ptr @s_err_nocwd)
  unreachable
cwd_retry:
  %coff = load i32, ptr @g_cwd_offset, align 4
  %cdone = icmp sge i32 %coff, %ccnt
  br i1 %cdone, label %ret0, label %cwd_open
cwd_open:
  %carr = load ptr, ptr @g_cwd_files, align 8
  %co64 = sext i32 %coff to i64
  %cfp = getelementptr ptr, ptr %carr, i64 %co64
  %cfname = load ptr, ptr %cfp, align 8
  %cfd = call i64 @lml_fs_open(ptr %cfname, i32 0, i32 0)
  %bad_cf = icmp slt i64 %cfd, 0
  br i1 %bad_cf, label %err_open_cf, label %cwd_read_init
err_open_cf:
  call void @pbrt_error_exit(ptr @s_err_openpts)
  unreachable
cwd_read_init:
  call void @cr_init(ptr %file_cr, i64 %cfd)
  br label %cwd_loop
cwd_loop:
  %cwi = phi i32 [ 0, %cwd_read_init ], [ %cwi1, %cwd_store ]
  %cwm = icmp slt i32 %cwi, %npoints
  br i1 %cwm, label %cwd_scan, label %cwd_ok
cwd_scan:
  %ok_c0 = call i32 @cr_scan_f32(ptr %file_cr, ptr %f0_p)
  %g_c0 = icmp ne i32 %ok_c0, 0
  br i1 %g_c0, label %cwd_scan1, label %cwd_premature
cwd_scan1:
  %ok_c1 = call i32 @cr_scan_f32(ptr %file_cr, ptr %f1_p)
  %g_c1 = icmp ne i32 %ok_c1, 0
  br i1 %g_c1, label %cwd_store, label %cwd_premature
cwd_premature:
  call void @pbrt_warn(ptr @s_warn_eof)
  call void @cr_free(ptr %file_cr)
  %_lml_cl_2 = call i32 @lml_fs_close(i64 %cfd)
  %coff_p1 = add i32 %coff, 1
  store i32 %coff_p1, ptr @g_cwd_offset, align 4
  br label %cwd_retry
cwd_store:
  %cf0 = load float, ptr %f0_p, align 4
  %cf1 = load float, ptr %f1_p, align 4
  %cwi64 = sext i32 %cwi to i64
  %cwb = shl i64 %cwi64, 1
  %cwb1 = add i64 %cwb, 1
  %cwxp = getelementptr float, ptr %out_pts, i64 %cwb
  %cwyp = getelementptr float, ptr %out_pts, i64 %cwb1
  store float %cf0, ptr %cwxp, align 4
  store float %cf1, ptr %cwyp, align 4
  %cwi1 = add i32 %cwi, 1
  br label %cwd_loop
cwd_ok:
  call void @cr_free(ptr %file_cr)
  %_lml_cl_3 = call i32 @lml_fs_close(i64 %cfd)
  %coff_n = add i32 %coff, 1
  store i32 %coff_n, ptr @g_cwd_offset, align 4
  store i32 %npoints, ptr %out_cnt, align 4
  ret i32 1

ret0:
  store i32 0, ptr %out_cnt, align 4
  ret i32 0
}
