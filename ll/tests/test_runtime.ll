; tests/test_runtime.ll -- Phase 1 unit tests covering OS, threads, arena,
; ParallelFor/2D, PCG32 RNG, MurmurHash64A/MixBits, fmt, and libm f64/f32/SIMD.

%struct.PbrtThread = type { ptr, i64, i32, i32 }
%struct.PbrtArena = type { ptr, ptr, i64, i64 }
%struct.PbrtRNG = type { i64, i64 }
%struct.LmlByteBuf = type { ptr, i32, i32 }

; lml/test & lml/core
declare void @lml_test_record(ptr, i32)
declare void @lml_buf_init(ptr)
declare void @lml_buf_free(ptr)
declare i32 @lml_str_eq(ptr, ptr)

; OS layer
declare i32 @lml_thread_affinity_cpu_count()
declare i64 @lml_time_monotonic_ns()
declare i32 @lml_thread_spawn(ptr, ptr, ptr, i64)
declare void @lml_thread_join(ptr)
declare i64 @lml_fs_open(ptr, i32, i32)
declare i64 @lml_fs_write(i64, ptr, i64)
declare i64 @lml_fs_read(i64, ptr, i64)
declare i64 @lml_fs_seek(i64, i64, i32)
declare i32 @lml_fs_close(i64)

; Runtime
declare void @lml_arena_init(ptr, i64)
declare ptr @lml_arena_alloc(ptr, i64, i64)
declare ptr @lml_arena_alloc_zero(ptr, i64, i64)
declare void @lml_arena_reset(ptr)
declare void @lml_arena_free(ptr)
declare void @lml_parallel_init(i32)
declare void @lml_parallel_cleanup()
declare i32 @lml_parallel_num_threads()
declare void @lml_parallel_for(i64, i64, i64, ptr, ptr)
declare void @lml_parallel_for_2d(i32, i32, i32, i32, ptr, ptr)
declare void @lml_rng_init_default(ptr)
declare void @lml_rng_set_sequence(ptr, i64, i64)
declare i32 @lml_rng_uniform_u32(ptr)
declare float @lml_rng_uniform_f32(ptr)
declare double @lml_rng_uniform_f64(ptr)
declare void @lml_rng_advance(ptr, i64)
declare i64 @lml_murmur_hash64a(ptr, i64, i64)
declare i64 @lml_mix_bits(i64)
declare i64 @lml_hash_f32(float, i64)
declare i32 @lml_parse_i64(ptr, ptr, ptr)
declare i32 @lml_parse_f64(ptr, ptr, ptr)
declare void @lml_fmt_i64(ptr, i64)
declare void @lml_fmt_f64(ptr, double, i32)
declare void @pbrt_stat_reset()
declare i32 @pbrt_stat_register(ptr, i32)
declare void @pbrt_stat_add(i32, i64)
declare i64 @pbrt_stat_get(i32)
declare void @pbrt_log_set_level(i32)
declare i32 @pbrt_log_get_level()

; libm f64 & f32
declare double @lml_sin(double)
declare double @lml_cos(double)
declare double @lml_tan(double)
declare double @lml_asin(double)
declare double @lml_acos(double)
declare double @lml_atan(double)
declare double @lml_atan2(double, double)
declare double @lml_exp(double)
declare double @lml_exp2(double)
declare double @lml_expm1(double)
declare double @lml_log(double)
declare double @lml_log2(double)
declare double @lml_log1p(double)
declare double @lml_pow(double, double)
declare double @lml_cbrt(double)
declare double @lml_hypot(double, double)
declare double @lml_sinh(double)
declare double @lml_cosh(double)
declare double @lml_tanh(double)
declare double @lml_fmod(double, double)
declare double @lml_ldexp(double, i32)
declare double @lml_erf(double)
declare float @lml_sinf(float)
declare float @lml_cosf(float)
declare void @lml_sincosf(float, ptr, ptr)
declare float @lml_expf(float)
declare float @lml_logf(float)
declare float @lml_erfinvf(float)
declare float @lml_expf_approx(float)
declare <4 x float> @lml_exp4f_approx(<4 x float>)
declare float @lml_frexpf(float, ptr)
declare double @llvm.fabs.f64(double)
declare float @llvm.fabs.f32(float)

; Test names
@t_os_cpu = private unnamed_addr constant [21 x i8] c"os/num_cpus_and_time\00", align 1
@t_os_io = private unnamed_addr constant [18 x i8] c"os/file_stream_io\00", align 1
@t_os_thr = private unnamed_addr constant [21 x i8] c"os/thread_spawn_join\00", align 1
@t_arena = private unnamed_addr constant [26 x i8] c"runtime/arena_alloc_reset\00", align 1
@t_pfor = private unnamed_addr constant [24 x i8] c"runtime/parallel_for_2d\00", align 1
@t_rng = private unnamed_addr constant [25 x i8] c"runtime/rng_pcg32_parity\00", align 1
@t_hash = private unnamed_addr constant [20 x i8] c"runtime/hash_parity\00", align 1
@t_fmt = private unnamed_addr constant [25 x i8] c"runtime/fmt_parse_format\00", align 1
@t_stat = private unnamed_addr constant [21 x i8] c"runtime/stats_atomic\00", align 1
@t_stat_cas = private unnamed_addr constant [25 x i8] c"runtime/stats_cas_and_lg\00", align 1
@t_libm64 = private unnamed_addr constant [25 x i8] c"runtime/libm_f64_core_ok\00", align 1
@t_libm32 = private unnamed_addr constant [25 x i8] c"runtime/libm_f32_simd_ok\00", align 1

; Test data
@d_io_path = private unnamed_addr constant [22 x i8] c"build/pbrt_io_tst.tmp\00", align 1
@d_io_msg = private unnamed_addr constant [17 x i8] c"pbrt-ll-stream!\0A\00", align 1
@d_hash_s = private unnamed_addr constant [8 x i8] c"pbrt-v4\00", align 1
@d_i64_s = private unnamed_addr constant [10 x i8] c"  -987654\00", align 1
@d_f64_s = private unnamed_addr constant [17 x i8] c" -3.14159265e-02\00", align 1
@d_f64_exp = private unnamed_addr constant [10 x i8] c"-3.141593\00", align 1
@d_stat_nm = private unnamed_addr constant [11 x i8] c"Rays/total\00", align 1
@d_stat_slot = private unnamed_addr constant [10 x i8] c"Test/slot\00", align 1

@g_raw_thr_sum = internal global i64 0, align 8
@g_pfor_sum = internal global i64 0, align 8
@g_p2d_pixels = internal global i64 0, align 8
@g_stat_reg_ok = internal global i64 0, align 8
@g_stat_reg_oob = internal global i64 0, align 8

define internal void @stat_cas_worker(ptr %arg) nounwind {
entry:
  br label %loop
loop:
  %k = phi i32 [ 0, %entry ], [ %k1, %next ]
  %done = icmp sge i32 %k, 50
  br i1 %done, label %ret_v, label %step
step:
  %id = call i32 @pbrt_stat_register(ptr @d_stat_slot, i32 0)
  %valid = icmp sge i32 %id, 0
  br i1 %valid, label %hit_ok, label %hit_neg
hit_ok:
  %lt128 = icmp slt i32 %id, 128
  br i1 %lt128, label %inc_ok, label %inc_oob
inc_ok:
  call void @pbrt_stat_add(i32 %id, i64 1)
  %o1 = atomicrmw add ptr @g_stat_reg_ok, i64 1 monotonic, align 8
  br label %next
inc_oob:
  %o2 = atomicrmw add ptr @g_stat_reg_oob, i64 1 monotonic, align 8
  br label %next
hit_neg:
  %is_m1 = icmp eq i32 %id, -1
  br i1 %is_m1, label %next, label %inc_oob
next:
  %k1 = add i32 %k, 1
  br label %loop
ret_v:
  ret void
}

define internal void @raw_thread_fn(ptr %arg) nounwind {
entry:
  %v = ptrtoint ptr %arg to i64
  %old = atomicrmw add ptr @g_raw_thr_sum, i64 %v seq_cst, align 8
  ret void
}

define internal void @pfor_sum_fn(i64 %s, i64 %e, i32 %tid, ptr %ctx) nounwind {
entry:
  br label %loop
loop:
  %i = phi i64 [ %s, %entry ], [ %i1, %loop ]
  %acc = phi i64 [ 0, %entry ], [ %acc1, %loop ]
  %acc1 = add i64 %acc, %i
  %i1 = add i64 %i, 1
  %more = icmp slt i64 %i1, %e
  br i1 %more, label %loop, label %done
done:
  %old = atomicrmw add ptr @g_pfor_sum, i64 %acc1 monotonic, align 8
  ret void
}

define internal void @p2d_count_fn(i32 %x0, i32 %y0, i32 %x1, i32 %y1, i32 %tid, ptr %ctx) nounwind {
entry:
  %dx = sub i32 %x1, %x0
  %dy = sub i32 %y1, %y0
  %dx64 = sext i32 %dx to i64
  %dy64 = sext i32 %dy to i64
  %area = mul i64 %dx64, %dy64
  %old = atomicrmw add ptr @g_p2d_pixels, i64 %area monotonic, align 8
  ret void
}

define internal i1 @near_d(double %a, double %b, double %tol) nounwind memory(none) {
entry:
  %d = fsub double %a, %b
  %ad = call double @llvm.fabs.f64(double %d)
  %ok = fcmp ole double %ad, %tol
  ret i1 %ok
}

define internal i1 @near_f(float %a, float %b, float %tol) nounwind memory(none) {
entry:
  %d = fsub float %a, %b
  %ad = call float @llvm.fabs.f32(float %d)
  %ok = fcmp ole float %ad, %tol
  ret i1 %ok
}

define dso_local void @test_runtime_all() nounwind {
entry:
  %rbuf = alloca [32 x i8], align 1
  %thrs = alloca [4 x %struct.PbrtThread], align 8
  %arena = alloca %struct.PbrtArena, align 8
  %rng1 = alloca %struct.PbrtRNG, align 8
  %rng2 = alloca %struct.PbrtRNG, align 8
  %iv = alloca i64, align 8
  %dv = alloca double, align 8
  %fbuf = alloca %struct.LmlByteBuf, align 8
  %fexp = alloca i32, align 4
  %sc_s = alloca float, align 4
  %sc_c = alloca float, align 4

  ; 1. OS CPU count & monotonic clock
  %ncpu = call i32 @lml_thread_affinity_cpu_count()
  %t0 = call i64 @lml_time_monotonic_ns()
  %t1 = call i64 @lml_time_monotonic_ns()
  %o1 = icmp sge i32 %ncpu, 1
  %o2 = icmp sgt i64 %t0, 0
  %o3 = icmp sge i64 %t1, %t0
  %o12 = and i1 %o1, %o2
  %ook = and i1 %o12, %o3
  %ooki = zext i1 %ook to i32
  call void @lml_test_record(ptr @t_os_cpu, i32 %ooki)

  ; 2. Streaming file I/O
  %wfd = call i64 @lml_fs_open(ptr @d_io_path, i32 1, i32 420)
  %wn = call i64 @lml_fs_write(i64 %wfd, ptr @d_io_msg, i64 16)
  %_lml_cl_1 = call i32 @lml_fs_close(i64 %wfd)
  %rfd = call i64 @lml_fs_open(ptr @d_io_path, i32 0, i32 0)
  %sk = call i64 @lml_fs_seek(i64 %rfd, i64 0, i32 2)
  %sk0 = call i64 @lml_fs_seek(i64 %rfd, i64 0, i32 0)
  %rn = call i64 @lml_fs_read(i64 %rfd, ptr %rbuf, i64 16)
  %_lml_cl_2 = call i32 @lml_fs_close(i64 %rfd)
  %nul_p = getelementptr [32 x i8], ptr %rbuf, i64 0, i64 16
  store i8 0, ptr %nul_p, align 1
  %ieq = call i32 @lml_str_eq(ptr %rbuf, ptr @d_io_msg)
  %io1 = icmp eq i64 %wn, 16
  %io2 = icmp eq i64 %sk, 16
  %io3 = icmp eq i64 %rn, 16
  %io4 = icmp ne i32 %ieq, 0
  %ioa = and i1 %io1, %io2
  %iob = and i1 %io3, %io4
  %iook = and i1 %ioa, %iob
  %iooki = zext i1 %iook to i32
  call void @lml_test_record(ptr @t_os_io, i32 %iooki)

  ; 3. Raw OS thread spawn + join (4 threads summing 10+20+30+40 = 100)
  store atomic i64 0, ptr @g_raw_thr_sum seq_cst, align 8
  %tp0 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 0
  %tp1 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 1
  %tp2 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 2
  %tp3 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 3
  %sp0 = call i32 @lml_thread_spawn(ptr %tp0, ptr @raw_thread_fn, ptr inttoptr (i64 10 to ptr), i64 65536)
  %sp1 = call i32 @lml_thread_spawn(ptr %tp1, ptr @raw_thread_fn, ptr inttoptr (i64 20 to ptr), i64 65536)
  %sp2 = call i32 @lml_thread_spawn(ptr %tp2, ptr @raw_thread_fn, ptr inttoptr (i64 30 to ptr), i64 65536)
  %sp3 = call i32 @lml_thread_spawn(ptr %tp3, ptr @raw_thread_fn, ptr inttoptr (i64 40 to ptr), i64 65536)
  call void @lml_thread_join(ptr %tp0)
  call void @lml_thread_join(ptr %tp1)
  call void @lml_thread_join(ptr %tp2)
  call void @lml_thread_join(ptr %tp3)
  %tsum = load atomic i64, ptr @g_raw_thr_sum seq_cst, align 8
  %tok = icmp eq i64 %tsum, 100
  %toki = zext i1 %tok to i32
  call void @lml_test_record(ptr @t_os_thr, i32 %toki)

  ; 4. Arena alloc, alignment, reset & reuse
  call void @lml_arena_init(ptr %arena, i64 4096)
  %a1 = call ptr @lml_arena_alloc_zero(ptr %arena, i64 24, i64 16)
  %a2 = call ptr @lml_arena_alloc(ptr %arena, i64 128, i64 64)
  %a2i = ptrtoint ptr %a2 to i64
  %a2_al = and i64 %a2i, 63
  %a3 = call ptr @lml_arena_alloc(ptr %arena, i64 8192, i64 64) ; larger than block_size
  call void @lml_arena_reset(ptr %arena)
  %a4 = call ptr @lml_arena_alloc(ptr %arena, i64 64, i64 16)
  %ar1 = icmp ne ptr %a1, null
  %ar2 = icmp eq i64 %a2_al, 0
  %ar3 = icmp ne ptr %a3, null
  %ar4 = icmp ne ptr %a4, null
  call void @lml_arena_free(ptr %arena)
  %ara = and i1 %ar1, %ar2
  %arb = and i1 %ar3, %ar4
  %arok = and i1 %ara, %arb
  %aroki = zext i1 %arok to i32
  call void @lml_test_record(ptr @t_arena, i32 %aroki)

  ; 5. ParallelFor (16 threads, sum 0..99999 = 4999950000) & ParallelFor2D (256x256 = 65536)
  call void @lml_parallel_init(i32 16)
  store atomic i64 0, ptr @g_pfor_sum seq_cst, align 8
  call void @lml_parallel_for(i64 0, i64 100000, i64 256, ptr @pfor_sum_fn, ptr null)
  %psum = load atomic i64, ptr @g_pfor_sum seq_cst, align 8
  store atomic i64 0, ptr @g_p2d_pixels seq_cst, align 8
  call void @lml_parallel_for_2d(i32 0, i32 0, i32 256, i32 256, ptr @p2d_count_fn, ptr null)
  %p2d = load atomic i64, ptr @g_p2d_pixels seq_cst, align 8
  call void @lml_parallel_cleanup()
  %pf1 = icmp eq i64 %psum, 4999950000
  %pf2 = icmp eq i64 %p2d, 65536
  %pfok = and i1 %pf1, %pf2
  %pfoki = zext i1 %pfok to i32
  call void @lml_test_record(ptr @t_pfor, i32 %pfoki)

  ; 6. PCG32 RNG golden parity vs pbrt-v4 + Advance(5)
  call void @lml_rng_init_default(ptr %rng1)
  %u0 = call i32 @lml_rng_uniform_u32(ptr %rng1)
  %u1 = call i32 @lml_rng_uniform_u32(ptr %rng1)
  %u2 = call i32 @lml_rng_uniform_u32(ptr %rng1)
  call void @lml_rng_set_sequence(ptr %rng1, i64 7, i64 42)
  call void @lml_rng_set_sequence(ptr %rng2, i64 7, i64 42)
  call void @lml_rng_advance(ptr %rng1, i64 5)
  %s0 = call i32 @lml_rng_uniform_u32(ptr %rng2)
  %s1 = call i32 @lml_rng_uniform_u32(ptr %rng2)
  %s2 = call i32 @lml_rng_uniform_u32(ptr %rng2)
  %s3 = call i32 @lml_rng_uniform_u32(ptr %rng2)
  %s4 = call i32 @lml_rng_uniform_u32(ptr %rng2)
  %a_v1 = call i32 @lml_rng_uniform_u32(ptr %rng1)
  %a_v2 = call i32 @lml_rng_uniform_u32(ptr %rng2)
  %uf = call float @lml_rng_uniform_f32(ptr %rng1)
  %r1 = icmp eq i32 %u0, 355248013
  %r2 = icmp eq i32 %u1, 41705475
  %r3 = icmp eq i32 %u2, -888685581 ; 3406281715 unsigned
  %r4 = icmp eq i32 %a_v1, %a_v2
  %r5a = fcmp oge float %uf, 0.0
  %r5b = fcmp olt float %uf, 1.0
  %r5 = and i1 %r5a, %r5b
  %ra = and i1 %r1, %r2
  %rb = and i1 %r3, %r4
  %rab = and i1 %ra, %rb
  %rok = and i1 %rab, %r5
  %roki = zext i1 %rok to i32
  call void @lml_test_record(ptr @t_rng, i32 %roki)

  ; 7. Hash parity (MixBits & MurmurHash64A & -0.0f == +0.0f)
  %mb = call i64 @lml_mix_bits(i64 12345)
  %h1 = call i64 @lml_murmur_hash64a(ptr @d_hash_s, i64 7, i64 0)
  %h2 = call i64 @lml_murmur_hash64a(ptr @d_hash_s, i64 7, i64 0)
  %hpz = call i64 @lml_hash_f32(float 0.0, i64 123)
  %hnz = call i64 @lml_hash_f32(float -0.0, i64 123)
  %hk1 = icmp eq i64 %mb, 6948444135575808353
  %hk2 = icmp eq i64 %h1, %h2
  %hk3 = icmp ne i64 %h1, 0
  %hk4 = icmp eq i64 %hpz, %hnz
  %hka = and i1 %hk1, %hk2
  %hkb = and i1 %hk3, %hk4
  %hkok = and i1 %hka, %hkb
  %hkoki = zext i1 %hkok to i32
  call void @lml_test_record(ptr @t_hash, i32 %hkoki)

  ; 8. Fmt parse & format
  %pi_ok = call i32 @lml_parse_i64(ptr @d_i64_s, ptr null, ptr %iv)
  %iv_v = load i64, ptr %iv, align 8
  %pf_ok = call i32 @lml_parse_f64(ptr @d_f64_s, ptr null, ptr %dv)
  %dv_v = load double, ptr %dv, align 8
  call void @lml_buf_init(ptr %fbuf)
  %dv_100 = fmul double %dv_v, 100.0
  call void @lml_fmt_f64(ptr %fbuf, double %dv_100, i32 6)
  %fb_p = getelementptr %struct.LmlByteBuf, ptr %fbuf, i64 0, i32 0
  %fb_s = load ptr, ptr %fb_p, align 8
  %feq = call i32 @lml_str_eq(ptr %fb_s, ptr @d_f64_exp)
  call void @lml_buf_free(ptr %fbuf)
  %fm1 = icmp ne i32 %pi_ok, 0
  %fm2 = icmp eq i64 %iv_v, -987654
  %fm3 = icmp ne i32 %pf_ok, 0
  %fm4 = call i1 @near_d(double %dv_v, double -0.0314159265, double 1.0e-15)
  %fm5 = icmp ne i32 %feq, 0
  %fma = and i1 %fm1, %fm2
  %fmb = and i1 %fm3, %fm4
  %fmab = and i1 %fma, %fmb
  %fmok = and i1 %fmab, %fm5
  %fmoki = zext i1 %fmok to i32
  call void @lml_test_record(ptr @t_fmt, i32 %fmoki)

  ; 9. Stats atomic
  call void @pbrt_stat_reset()
  %sid = call i32 @pbrt_stat_register(ptr @d_stat_nm, i32 0)
  call void @pbrt_stat_add(i32 %sid, i64 100)
  call void @pbrt_stat_add(i32 %sid, i64 234)
  %sval = call i64 @pbrt_stat_get(i32 %sid)
  %sok = icmp eq i64 %sval, 334
  %soki = zext i1 %sok to i32
  call void @lml_test_record(ptr @t_stat, i32 %soki)

  ; 9b. Stats CAS cap (>128 concurrent registrations capped cleanly at 128) & log level
  call void @pbrt_stat_reset()
  %null_sid = call i32 @pbrt_stat_register(ptr null, i32 0)
  %null_ok = icmp eq i32 %null_sid, -1
  %neg_get = call i64 @pbrt_stat_get(i32 -1)
  %hi_get = call i64 @pbrt_stat_get(i32 128)
  %get_ok = icmp eq i64 %neg_get, 0
  %get_ok2 = icmp eq i64 %hi_get, 0
  store atomic i64 0, ptr @g_stat_reg_ok seq_cst, align 8
  store atomic i64 0, ptr @g_stat_reg_oob seq_cst, align 8
  %st0 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 0
  %st1 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 1
  %st2 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 2
  %st3 = getelementptr [4 x %struct.PbrtThread], ptr %thrs, i64 0, i64 3
  %ss0 = call i32 @lml_thread_spawn(ptr %st0, ptr @stat_cas_worker, ptr null, i64 65536)
  %ss1 = call i32 @lml_thread_spawn(ptr %st1, ptr @stat_cas_worker, ptr null, i64 65536)
  %ss2 = call i32 @lml_thread_spawn(ptr %st2, ptr @stat_cas_worker, ptr null, i64 65536)
  %ss3 = call i32 @lml_thread_spawn(ptr %st3, ptr @stat_cas_worker, ptr null, i64 65536)
  call void @lml_thread_join(ptr %st0)
  call void @lml_thread_join(ptr %st1)
  call void @lml_thread_join(ptr %st2)
  call void @lml_thread_join(ptr %st3)
  %s_ok_cnt = load atomic i64, ptr @g_stat_reg_ok seq_cst, align 8
  %s_oob_cnt = load atomic i64, ptr @g_stat_reg_oob seq_cst, align 8
  %s_cap_ok = icmp eq i64 %s_ok_cnt, 128
  %s_no_oob = icmp eq i64 %s_oob_cnt, 0
  %s_extra = call i32 @pbrt_stat_register(ptr @d_stat_slot, i32 0)
  %s_full = icmp eq i32 %s_extra, -1
  call void @pbrt_stat_reset()
  ; Log level roundtrip
  %orig_ll = call i32 @pbrt_log_get_level()
  call void @pbrt_log_set_level(i32 2)
  %cur_ll = call i32 @pbrt_log_get_level()
  call void @pbrt_log_set_level(i32 %orig_ll)
  %ll_ok = icmp eq i32 %cur_ll, 2
  %cas_a = and i1 %null_ok, %get_ok
  %cas_b = and i1 %get_ok2, %s_cap_ok
  %cas_c = and i1 %s_no_oob, %s_full
  %cas_ab = and i1 %cas_a, %cas_b
  %cas_abc = and i1 %cas_ab, %cas_c
  %cas_all = and i1 %cas_abc, %ll_ok
  %cas_i = zext i1 %cas_all to i32
  call void @lml_test_record(ptr @t_stat_cas, i32 %cas_i)

  ; 10. libm_f64 comprehensive accuracy checks (< 1e-14 error vs exact math)
  %sin1 = call double @lml_sin(double 1.0)
  %cos1 = call double @lml_cos(double 1.0)
  %tan1 = call double @lml_tan(double 0.7853981633974483) ; pi/4 -> 1.0
  %as1 = call double @lml_asin(double 0.5) ; pi/6
  %ac1 = call double @lml_acos(double 0.5) ; pi/3
  %at1 = call double @lml_atan(double 1.0) ; pi/4
  %at2 = call double @lml_atan2(double -1.0, double -1.0) ; -3*pi/4
  %ex1 = call double @lml_exp(double 1.0)
  %ex2 = call double @lml_exp2(double 10.0) ; 1024.0
  %exm = call double @lml_expm1(double 1.0e-7)
  %lg1 = call double @lml_log(double 2.718281828459045)
  %lg2 = call double @lml_log2(double 1024.0) ; 10.0
  %lg1p = call double @lml_log1p(double 1.0e-7)
  %pw1 = call double @lml_pow(double 2.5, double 3.5)
  %pw2 = call double @lml_pow(double -2.0, double 3.0) ; -8.0
  %cb1 = call double @lml_cbrt(double -27.0) ; -3.0
  %hy1 = call double @lml_hypot(double 3.0, double 4.0) ; 5.0
  %er1 = call double @lml_erf(double 0.5)
  %er2 = call double @lml_erf(double 1.5)
  %er3 = call double @lml_erf(double 3.5)
  %fmv = call double @lml_fmod(double 10.5, double 3.0) ; 1.5
  %ldv = call double @lml_ldexp(double 1.5, i32 10) ; 1536.0
  %thv = call double @lml_tanh(double 1.0)

  %m01 = call i1 @near_d(double %sin1, double 0.8414709848078965, double 1.0e-14)
  %m02 = call i1 @near_d(double %cos1, double 0.5403023058681398, double 1.0e-14)
  %m03 = call i1 @near_d(double %tan1, double 1.0, double 1.0e-14)
  %m04 = call i1 @near_d(double %as1, double 0.5235987755982989, double 1.0e-14)
  %m05 = call i1 @near_d(double %ac1, double 1.0471975511965979, double 1.0e-14)
  %m06 = call i1 @near_d(double %at1, double 0.7853981633974483, double 1.0e-14)
  %m07 = call i1 @near_d(double %at2, double -2.356194490192345, double 1.0e-14)
  %m08 = call i1 @near_d(double %ex1, double 2.718281828459045, double 1.0e-14)
  %m09 = call i1 @near_d(double %ex2, double 1024.0, double 1.0e-12)
  %m10 = call i1 @near_d(double %exm, double 1.0000000500000017e-7, double 1.0e-18)
  %m11 = call i1 @near_d(double %lg1, double 1.0, double 1.0e-14)
  %m12 = call i1 @near_d(double %lg2, double 10.0, double 1.0e-14)
  %m13 = call i1 @near_d(double %lg1p, double 9.999999500000033e-8, double 1.0e-18)
  %m14 = call i1 @near_d(double %pw1, double 24.705294220065465, double 1.0e-13)
  %m15 = call i1 @near_d(double %pw2, double -8.0, double 1.0e-14)
  %m16 = call i1 @near_d(double %cb1, double -3.0, double 1.0e-14)
  %m17 = call i1 @near_d(double %hy1, double 5.0, double 1.0e-14)
  %m18 = call i1 @near_d(double %er1, double 0.5204998778130465, double 1.0e-14)
  %m19 = call i1 @near_d(double %er2, double 0.9661051464753108, double 1.0e-14)
  %m20 = call i1 @near_d(double %er3, double 0.9999992569016276, double 1.0e-14)
  %m21 = call i1 @near_d(double %fmv, double 1.5, double 1.0e-15)
  %m22 = call i1 @near_d(double %ldv, double 1536.0, double 1.0e-15)
  %m23 = call i1 @near_d(double %thv, double 0.7615941559557649, double 1.0e-14)

  %g1 = and i1 %m01, %m02
  %g2 = and i1 %m03, %m04
  %g3 = and i1 %m05, %m06
  %g4 = and i1 %m07, %m08
  %g5 = and i1 %m09, %m10
  %g6 = and i1 %m11, %m12
  %g7 = and i1 %m13, %m14
  %g8 = and i1 %m15, %m16
  %g9 = and i1 %m17, %m18
  %g10 = and i1 %m19, %m20
  %g11 = and i1 %m21, %m22
  %ga = and i1 %g1, %g2
  %gb = and i1 %g3, %g4
  %gc = and i1 %g5, %g6
  %gd = and i1 %g7, %g8
  %ge = and i1 %g9, %g10
  %gf = and i1 %g11, %m23
  %gab = and i1 %ga, %gb
  %gcd = and i1 %gc, %gd
  %gef = and i1 %ge, %gf
  %gabcd = and i1 %gab, %gcd
  %m64ok = and i1 %gabcd, %gef
  %m64oki = zext i1 %m64ok to i32
  call void @lml_test_record(ptr @t_libm64, i32 %m64oki)

  ; 11. libm_f32 + frexpf + erfinvf + SIMD exp4f_approx
  %fs1 = call float @lml_sinf(float 1.0)
  %fc1 = call float @lml_cosf(float 1.0)
  %fe1 = call float @lml_expf(float 1.0)
  %fl1 = call float @lml_logf(float 2.0)
  %frx = call float @lml_frexpf(float 6.0, ptr %fexp) ; 0.75 * 2^3
  %fexv = load i32, ptr %fexp, align 4
  %einv = call float @lml_erfinvf(float 0.5) ; ~0.47693628
  %fex4 = call <4 x float> @lml_exp4f_approx(<4 x float> <float 0.0, float 1.0, float -1.0, float 2.0>)
  %v0 = extractelement <4 x float> %fex4, i32 0
  %v1 = extractelement <4 x float> %fex4, i32 1
  %v2 = extractelement <4 x float> %fex4, i32 2
  %v3 = extractelement <4 x float> %fex4, i32 3

  %f01 = call i1 @near_f(float %fs1, float 0x3FEAED5480000000, float 0x3EB0C6F7A0000000) ; ~0.841471, tol 1e-6
  %f02 = call i1 @near_f(float %fc1, float 0x3FE14A2800000000, float 0x3EB0C6F7A0000000) ; ~0.540302
  %f03 = call i1 @near_f(float %fe1, float 0x4005BF0A80000000, float 0x3EC0C6F7A0000000) ; ~2.718282
  %f04 = call i1 @near_f(float %fl1, float 0x3FE62E4300000000, float 0x3EB0C6F7A0000000) ; ~0.693147
  %f05 = fcmp oeq float %frx, 0.75
  %f06 = icmp eq i32 %fexv, 3
  %f07 = call i1 @near_f(float %einv, float 0x3FDE861EA0000000, float 0x3F1A36E2E0000000) ; ~0.476936, tol 1e-4
  %f08 = call i1 @near_f(float %v0, float 1.0, float 0x3F1A36E2E0000000)
  %f09 = call i1 @near_f(float %v1, float 0x4005BF0A80000000, float 0x3F50624DE0000000) ; tol ~1e-3
  %f10 = call i1 @near_f(float %v2, float 0x3FD78B5640000000, float 0x3F50624DE0000000)
  %f11 = call i1 @near_f(float %v3, float 0x401D8E64C0000000, float 0x3F60624DE0000000)
  %fa1 = and i1 %f01, %f02
  %fa2 = and i1 %f03, %f04
  %fa3 = and i1 %f05, %f06
  %fa4 = and i1 %f07, %f08
  %fa5 = and i1 %f09, %f10
  %fb1 = and i1 %fa1, %fa2
  %fb2 = and i1 %fa3, %fa4
  %fb3 = and i1 %fa5, %f11
  %fc12 = and i1 %fb1, %fb2
  %m32base = and i1 %fc12, %fb3
  ; Additional native f32 edge-case checks (quadrants, fallback, subnormal, inf, nan)
  call void @lml_sincosf(float -2.5, ptr %sc_s, ptr %sc_c)
  %scs_v = load float, ptr %sc_s, align 4
  %scc_v = load float, ptr %sc_c, align 4
  %fe_s1 = call i1 @near_f(float %scs_v, float 0xBFE326AF00000000, float 0x3EB0C6F7A0000000)
  %fe_c1 = call i1 @near_f(float %scc_v, float 0xBFE9A2F7E0000000, float 0x3EB0C6F7A0000000)
  %fs_big = call float @lml_sinf(float 10000.0)
  %fc_big = call float @lml_cosf(float 10000.0)
  %fe_sb = call i1 @near_f(float %fs_big, float 0xBFD38F2FA0000000, float 0x3EB0C6F7A0000000)
  %fe_cb = call i1 @near_f(float %fc_big, float 0xBFEE780E80000000, float 0x3EB0C6F7A0000000)
  %fexp_sub = call float @lml_expf(float -95.0)
  %fe_sub = call i1 @near_f(float %fexp_sub, float 0x375EC80000000000, float 0x36D0000000000000)
  %fexp_inf = call float @lml_expf(float 90.0)
  %fe_inf = fcmp oeq float %fexp_inf, 0x7FF0000000000000
  %fexp_z = call float @lml_expf(float -110.0)
  %fe_z = fcmp oeq float %fexp_z, 0.0
  %flog_sub = call float @lml_logf(float 0x3730000000000000)
  %fl_sub = call i1 @near_f(float %flog_sub, float 0xC058429940000000, float 0x3F1A36E2E0000000)
  %flog_z = call float @lml_logf(float 0.0)
  %fl_z = fcmp oeq float %flog_z, 0xFFF0000000000000
  %flog_neg = call float @lml_logf(float -1.0)
  %fl_neg = fcmp uno float %flog_neg, %flog_neg
  %ea1 = and i1 %fe_s1, %fe_c1
  %ea2 = and i1 %fe_sb, %fe_cb
  %ea3 = and i1 %fe_sub, %fe_inf
  %ea4 = and i1 %fe_z, %fl_sub
  %ea5 = and i1 %fl_z, %fl_neg
  %eb1 = and i1 %ea1, %ea2
  %eb2 = and i1 %ea3, %ea4
  %eb3 = and i1 %eb1, %eb2
  %eb4 = and i1 %eb3, %ea5
  ; Regression checks: expf_approx/exp4f_approx NaN/Inf/large-x, sinf(-0.0) sign, expf/logf <= 1 ULP
  %fxf_big = call float @lml_expf_approx(float 0x4202A05F20000000) ; 1e10
  %fxf_pinf = call float @lml_expf_approx(float 0x7FF0000000000000)
  %fxf_ninf = call float @lml_expf_approx(float 0xFFF0000000000000)
  %fxf_nan = call float @lml_expf_approx(float 0x7FF8000000000000)
  %r_fxb = fcmp oeq float %fxf_big, 0x7FF0000000000000
  %r_fxpi = fcmp oeq float %fxf_pinf, 0x7FF0000000000000
  %r_fxni = fcmp oeq float %fxf_ninf, 0.0
  %r_fxn = fcmp uno float %fxf_nan, %fxf_nan
  %fx4_edge = call <4 x float> @lml_exp4f_approx(<4 x float> <float 0x7FF8000000000000, float 0x7FF0000000000000, float 0xFFF0000000000000, float 0.0>)
  %fx4_0 = extractelement <4 x float> %fx4_edge, i32 0
  %fx4_1 = extractelement <4 x float> %fx4_edge, i32 1
  %fx4_2 = extractelement <4 x float> %fx4_edge, i32 2
  %r_fx4n = fcmp uno float %fx4_0, %fx4_0
  %r_fx4p = fcmp oeq float %fx4_1, 0x7FF0000000000000
  %r_fx4z = fcmp oeq float %fx4_2, 0.0
  %snz = call float @lml_sinf(float -0.0)
  %snz_b = bitcast float %snz to i32
  %r_snz = icmp eq i32 %snz_b, -2147483648 ; -0.0f = 0x80000000
  call void @lml_sincosf(float -0.0, ptr %sc_s, ptr %sc_c)
  %sc_nz = load float, ptr %sc_s, align 4
  %sc_nz_b = bitcast float %sc_nz to i32
  %r_scnz = icmp eq i32 %sc_nz_b, -2147483648
  %e_ulp = call float @lml_expf(float 0xC003603060000000) ; -2.42196727
  %r_eulp = call i1 @near_f(float %e_ulp, float 0x3FB6B81D20000000, float 0x3E45798EE0000000) ; tol 1e-8 (<= 1 ULP)
  %l_ulp = call float @lml_logf(float 0x3FE8F70220000000) ; 0.78015238
  %r_lulp = call i1 @near_f(float %l_ulp, float 0xBFCFC72E40000000, float 0x3E45798EE0000000) ; tol 1e-8 (<= 1 ULP)
  %ra0 = and i1 %r_fxb, %r_fxpi
  %ra1 = and i1 %r_fxni, %r_fxn
  %ra2 = and i1 %r_fx4n, %r_fx4p
  %ra3 = and i1 %r_fx4z, %r_snz
  %ra4 = and i1 %r_scnz, %r_eulp
  %rb0 = and i1 %ra0, %ra1
  %rb1 = and i1 %ra2, %ra3
  %rb2 = and i1 %ra4, %r_lulp
  %rc0 = and i1 %rb0, %rb1
  %rc1 = and i1 %rc0, %rb2
  %eb5 = and i1 %eb4, %rc1
  %m32ok = and i1 %m32base, %eb5
  %m32oki = zext i1 %m32ok to i32
  call void @lml_test_record(ptr @t_libm32, i32 %m32oki)
  ret void
}
