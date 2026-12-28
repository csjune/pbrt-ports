use abi.calls as ffi
use abi.layout
use abi.records as rec
use runtime.args_log
use runtime.stats
use std.native as mem
use tables.fixtures

fn stat_cas_worker(arg: usize) {
    var k: i32 = 0
    while !(k >= 50) {
        var visit_inc_oob: bool = false
        let id: i32 = stats.stat_register(mem.literal("Test/slot"), 0)
        if id >= 0 {
            if id < 128 {
                stats.stat_add(id, 1)
                mem.atomic_fetch_add_i64(fixtures.stat_reg_ok(), 1)
            } else {
                visit_inc_oob = true
            }
        } else {
            if id != -1 {
                visit_inc_oob = true
            }
        }
        if visit_inc_oob {
            mem.atomic_fetch_add_i64(fixtures.stat_reg_oob(), 1)
        }
        let k1: i32 = k + 1
        k = k1
    }
}

fn raw_thread_fn(arg: usize) {
    mem.atomic_fetch_add_i64(fixtures.raw_thr_sum(), arg as i64)
}

fn pfor_sum_fn(s: i64, e: i64, tid: i32, ctx: usize) {
    var i: i64 = s
    var acc: i64 = 0
    var acc1: i64 = 0
    loop {
        acc1 = acc + i
        let i1: i64 = i + 1
        if !(i1 < e) {
            break
        }
        i = i1
        acc = acc1
    }
    mem.atomic_fetch_add_i64(fixtures.pfor_sum(), acc1)
}

fn p2d_count_fn(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, ctx: usize) {
    let dx: i32 = x1 - x0
    let dy: i32 = y1 - y0
    mem.atomic_fetch_add_i64(fixtures.p2d_pixels(), dx as i64 * dy as i64)
}

fn near_d(a: f64, b: f64, tol: f64) -> bool {
    let ad: f64 = ffi.fabs_f64(a - b)
    return ad <= tol
}

fn near_f(a: f32, b: f32, tol: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(a - b)
    return ad <= tol
}

pub fn test_runtime_all() {
    let rbuf: usize = mem.stack(32, 1)
    let thrs: usize = mem.stack(96, 8)
    let arena: usize = mem.stack(layout.PBRT_ARENA_SIZE, 8)
    let rng1: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let rng2: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let iv: usize = mem.stack(8, 8)
    let dv: usize = mem.stack(8, 8)
    let fbuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let fexp: usize = mem.stack(4, 4)
    let sc_s: usize = mem.stack(4, 4)
    let sc_c: usize = mem.stack(4, 4)
    let ncpu: i32 = ffi.lml_thread_affinity_cpu_count()
    let t0: i64 = ffi.lml_time_monotonic_ns()
    let t1: i64 = ffi.lml_time_monotonic_ns()
    let o1: bool = ncpu >= 1
    let o2: bool = t0 > 0
    let o3: bool = t1 >= t0
    ffi.lml_test_record(mem.literal("os/num_cpus_and_time"), ((o1 && o2) && o3) as i32)
    let wfd: i64 = ffi.lml_fs_open(mem.literal("build/pbrt_io_tst.tmp"), 1, 420)
    let wn: i64 = ffi.lml_fs_write(wfd, mem.literal("pbrt-ms-stream!\n"), 16)
    ffi.lml_fs_close(wfd)
    let rfd: i64 = ffi.lml_fs_open(mem.literal("build/pbrt_io_tst.tmp"), 0, 0)
    let sk: i64 = ffi.lml_fs_seek(rfd, 0, 2)
    ffi.lml_fs_seek(rfd, 0, 0)
    let rn: i64 = ffi.lml_fs_read(rfd, rbuf, 16)
    ffi.lml_fs_close(rfd)
    mem.store_u8(rbuf + 16, 0)
    let ieq: i32 = ffi.lml_str_eq(rbuf, mem.literal("pbrt-ms-stream!\n"))
    let io1: bool = wn == 16
    let io2: bool = sk == 16
    let io3: bool = rn == 16
    let io4: bool = ieq != 0
    let ioa: bool = io1 && io2
    ffi.lml_test_record(mem.literal("os/file_stream_io"), (ioa && (io3 && io4)) as i32)
    mem.atomic_store_i64(fixtures.raw_thr_sum(), 0)
    let tp1: usize = thrs + layout.PBRT_THREAD_SIZE
    let tp2: usize = thrs + 2 as usize * layout.PBRT_THREAD_SIZE
    let tp3: usize = thrs + 3 as usize * layout.PBRT_THREAD_SIZE
    ffi.lml_thread_spawn(thrs, mem.function(raw_thread_fn), 10, 65536)
    ffi.lml_thread_spawn(tp1, mem.function(raw_thread_fn), 20, 65536)
    ffi.lml_thread_spawn(tp2, mem.function(raw_thread_fn), 30, 65536)
    ffi.lml_thread_spawn(tp3, mem.function(raw_thread_fn), 40, 65536)
    ffi.lml_thread_join(thrs)
    ffi.lml_thread_join(tp1)
    ffi.lml_thread_join(tp2)
    ffi.lml_thread_join(tp3)
    let tsum: i64 = mem.atomic_load_i64(fixtures.raw_thr_sum())
    ffi.lml_test_record(mem.literal("os/thread_spawn_join"), (tsum == 100) as i32)
    ffi.lml_arena_init(arena, 4096)
    let a1: usize = ffi.lml_arena_alloc_zero(arena, 24, 16)
    let a2: usize = ffi.lml_arena_alloc(arena, 128, 64)
    let a2_al: i64 = a2 as i64 & 63
    let a3: usize = ffi.lml_arena_alloc(arena, 8192, 64)
    ffi.lml_arena_reset(arena)
    let a4: usize = ffi.lml_arena_alloc(arena, 64, 16)
    let ar1: bool = a1 != 0
    let ar2: bool = a2_al == 0
    let ar3: bool = a3 != 0
    let ar4: bool = a4 != 0
    ffi.lml_arena_free(arena)
    let ara: bool = ar1 && ar2
    ffi.lml_test_record(mem.literal("runtime/arena_alloc_reset"), (ara && (ar3 && ar4)) as i32)
    ffi.lml_parallel_init(16)
    mem.atomic_store_i64(fixtures.pfor_sum(), 0)
    ffi.lml_parallel_for(0, 100000, 256, mem.function(pfor_sum_fn), 0)
    let psum: i64 = mem.atomic_load_i64(fixtures.pfor_sum())
    mem.atomic_store_i64(fixtures.p2d_pixels(), 0)
    ffi.lml_parallel_for_2d(0, 0, 256, 256, mem.function(p2d_count_fn), 0)
    let p2d: i64 = mem.atomic_load_i64(fixtures.p2d_pixels())
    ffi.lml_parallel_cleanup()
    let pf1: bool = psum == 4999950000
    ffi.lml_test_record(mem.literal("runtime/parallel_for_2d"), (pf1 && (p2d == 65536)) as i32)
    ffi.lml_rng_init_default(rng1)
    let u0: i32 = ffi.lml_rng_uniform_u32(rng1)
    let u1: i32 = ffi.lml_rng_uniform_u32(rng1)
    let u2: i32 = ffi.lml_rng_uniform_u32(rng1)
    ffi.lml_rng_set_sequence(rng1, 7, 42)
    ffi.lml_rng_set_sequence(rng2, 7, 42)
    ffi.lml_rng_advance(rng1, 5)
    ffi.lml_rng_uniform_u32(rng2)
    ffi.lml_rng_uniform_u32(rng2)
    ffi.lml_rng_uniform_u32(rng2)
    ffi.lml_rng_uniform_u32(rng2)
    ffi.lml_rng_uniform_u32(rng2)
    let a_v1: i32 = ffi.lml_rng_uniform_u32(rng1)
    let a_v2: i32 = ffi.lml_rng_uniform_u32(rng2)
    let uf: f32 = ffi.lml_rng_uniform_f32(rng1)
    let r1: bool = u0 == 355248013
    let r2: bool = u1 == 41705475
    let r3: bool = u2 == -888685581
    let r4: bool = a_v1 == a_v2
    let r5a: bool = uf >= 0.0 as f32
    let r5: bool = r5a && (uf < 1.0 as f32)
    let ra: bool = r1 && r2
    ffi.lml_test_record(mem.literal("runtime/rng_pcg32_parity"), ((ra && (r3 && r4)) && r5) as i32)
    let mb: i64 = ffi.lml_mix_bits(12345)
    let h1: i64 = ffi.lml_murmur_hash64a(mem.literal("pbrt-v4"), 7, 0)
    let h2: i64 = ffi.lml_murmur_hash64a(mem.literal("pbrt-v4"), 7, 0)
    let hpz: i64 = ffi.lml_hash_f32(0.0 as f32, 123)
    let hnz: i64 = ffi.lml_hash_f32(-0.0 as f32, 123)
    let hk1: bool = mb == 6948444135575808353
    let hk2: bool = h1 == h2
    let hk3: bool = h1 != 0
    let hk4: bool = hpz == hnz
    let hka: bool = hk1 && hk2
    ffi.lml_test_record(mem.literal("runtime/hash_parity"), (hka && (hk3 && hk4)) as i32)
    let pi_ok: i32 = ffi.lml_parse_i64(mem.literal("  -987654"), 0, iv)
    let iv_v: i64 = mem.load_i64(iv)
    let pf_ok: i32 = ffi.lml_parse_f64(mem.literal(" -3.14159265e-02"), 0, dv)
    let dv_v: f64 = mem.load_f64(dv)
    ffi.lml_buf_init(fbuf)
    ffi.lml_fmt_f64(fbuf, dv_v * 100.0, 6)
    let fb_s: usize = mem.load_usize(fbuf + layout.LML_BYTE_BUF_DATA)
    let feq: i32 = ffi.lml_str_eq(fb_s, mem.literal("-3.141593"))
    ffi.lml_buf_free(fbuf)
    let fm1: bool = pi_ok != 0
    let fm2: bool = iv_v == -987654
    let fm3: bool = pf_ok != 0
    let fm4: bool = near_d(dv_v, -0.0314159265, 1e-15)
    let fm5: bool = feq != 0
    let fma: bool = fm1 && fm2
    ffi.lml_test_record(mem.literal("runtime/fmt_parse_format"), ((fma && (fm3 && fm4)) && fm5) as i32)
    stats.stat_reset()
    let sid: i32 = stats.stat_register(mem.literal("Rays/total"), 0)
    stats.stat_add(sid, 100)
    stats.stat_add(sid, 234)
    let sval: i64 = stats.stat_get(sid)
    ffi.lml_test_record(mem.literal("runtime/stats_atomic"), (sval == 334) as i32)
    stats.stat_reset()
    let null_sid: i32 = stats.stat_register(0, 0)
    let null_ok: bool = null_sid == -1
    let neg_get: i64 = stats.stat_get(-1)
    let hi_get: i64 = stats.stat_get(128)
    let get_ok: bool = neg_get == 0
    let get_ok2: bool = hi_get == 0
    mem.atomic_store_i64(fixtures.stat_reg_ok(), 0)
    mem.atomic_store_i64(fixtures.stat_reg_oob(), 0)
    let st1: usize = thrs + layout.PBRT_THREAD_SIZE
    let st2: usize = thrs + 2 as usize * layout.PBRT_THREAD_SIZE
    let st3: usize = thrs + 3 as usize * layout.PBRT_THREAD_SIZE
    ffi.lml_thread_spawn(thrs, mem.function(stat_cas_worker), 0, 65536)
    ffi.lml_thread_spawn(st1, mem.function(stat_cas_worker), 0, 65536)
    ffi.lml_thread_spawn(st2, mem.function(stat_cas_worker), 0, 65536)
    ffi.lml_thread_spawn(st3, mem.function(stat_cas_worker), 0, 65536)
    ffi.lml_thread_join(thrs)
    ffi.lml_thread_join(st1)
    ffi.lml_thread_join(st2)
    ffi.lml_thread_join(st3)
    let s_ok_cnt: i64 = mem.atomic_load_i64(fixtures.stat_reg_ok())
    let s_oob_cnt: i64 = mem.atomic_load_i64(fixtures.stat_reg_oob())
    let s_cap_ok: bool = s_ok_cnt == 128
    let s_no_oob: bool = s_oob_cnt == 0
    let s_extra: i32 = stats.stat_register(mem.literal("Test/slot"), 0)
    let s_full: bool = s_extra == -1
    stats.stat_reset()
    let orig_ll: i32 = args_log.log_get_level()
    args_log.log_set_level(2)
    let cur_ll: i32 = args_log.log_get_level()
    args_log.log_set_level(orig_ll)
    let ll_ok: bool = cur_ll == 2
    let cas_a: bool = null_ok && get_ok
    let cas_b: bool = get_ok2 && s_cap_ok
    let cas_c: bool = s_no_oob && s_full
    ffi.lml_test_record(mem.literal("runtime/stats_cas_and_lg"), (((cas_a && cas_b) && cas_c) && ll_ok) as i32)
    let sin1: f64 = ffi.lml_sin(1.0)
    let cos1: f64 = ffi.lml_cos(1.0)
    let tan1: f64 = ffi.lml_tan(0.7853981633974483)
    let as1: f64 = ffi.lml_asin(0.5)
    let ac1: f64 = ffi.lml_acos(0.5)
    let at1: f64 = ffi.lml_atan(1.0)
    let at2: f64 = ffi.lml_atan2(-1.0, -1.0)
    let ex1: f64 = ffi.lml_exp(1.0)
    let ex2: f64 = ffi.lml_exp2(10.0)
    let exm: f64 = ffi.lml_expm1(1e-7)
    let lg1: f64 = ffi.lml_log(2.718281828459045)
    let lg2: f64 = ffi.lml_log2(1024.0)
    let lg1p: f64 = ffi.lml_log1p(1e-7)
    let pw1: f64 = ffi.lml_pow(2.5, 3.5)
    let pw2: f64 = ffi.lml_pow(-2.0, 3.0)
    let cb1: f64 = ffi.lml_cbrt(-27.0)
    let hy1: f64 = ffi.lml_hypot(3.0, 4.0)
    let er1: f64 = ffi.lml_erf(0.5)
    let er2: f64 = ffi.lml_erf(1.5)
    let er3: f64 = ffi.lml_erf(3.5)
    let fmv: f64 = ffi.lml_fmod(10.5, 3.0)
    let ldv: f64 = ffi.lml_ldexp(1.5, 10)
    let thv: f64 = ffi.lml_tanh(1.0)
    let m01: bool = near_d(sin1, 0.8414709848078965, 1e-14)
    let m02: bool = near_d(cos1, 0.5403023058681398, 1e-14)
    let m03: bool = near_d(tan1, 1.0, 1e-14)
    let m04: bool = near_d(as1, 0.5235987755982989, 1e-14)
    let m05: bool = near_d(ac1, 1.0471975511965979, 1e-14)
    let m06: bool = near_d(at1, 0.7853981633974483, 1e-14)
    let m07: bool = near_d(at2, -2.356194490192345, 1e-14)
    let m08: bool = near_d(ex1, 2.718281828459045, 1e-14)
    let m09: bool = near_d(ex2, 1024.0, 1e-12)
    let m10: bool = near_d(exm, 1.0000000500000017e-7, 1e-18)
    let m11: bool = near_d(lg1, 1.0, 1e-14)
    let m12: bool = near_d(lg2, 10.0, 1e-14)
    let m13: bool = near_d(lg1p, 9.999999500000033e-8, 1e-18)
    let m14: bool = near_d(pw1, 24.705294220065465, 1e-13)
    let m15: bool = near_d(pw2, -8.0, 1e-14)
    let m16: bool = near_d(cb1, -3.0, 1e-14)
    let m17: bool = near_d(hy1, 5.0, 1e-14)
    let m18: bool = near_d(er1, 0.5204998778130465, 1e-14)
    let m19: bool = near_d(er2, 0.9661051464753108, 1e-14)
    let m20: bool = near_d(er3, 0.9999992569016276, 1e-14)
    let m21: bool = near_d(fmv, 1.5, 1e-15)
    let m22: bool = near_d(ldv, 1536.0, 1e-15)
    let m23: bool = near_d(thv, 0.7615941559557649, 1e-14)
    let g1: bool = m01 && m02
    let g2: bool = m03 && m04
    let g3: bool = m05 && m06
    let g4: bool = m07 && m08
    let g5: bool = m09 && m10
    let g6: bool = m11 && m12
    let g7: bool = m13 && m14
    let g8: bool = m15 && m16
    let g9: bool = m17 && m18
    let g10: bool = m19 && m20
    let g11: bool = m21 && m22
    let ga: bool = g1 && g2
    let gb: bool = g3 && g4
    let gc: bool = g5 && g6
    let gd: bool = g7 && g8
    let ge: bool = g9 && g10
    let gf: bool = g11 && m23
    let gab: bool = ga && gb
    let gcd: bool = gc && gd
    let gef: bool = ge && gf
    ffi.lml_test_record(mem.literal("runtime/libm_f64_core_ok"), ((gab && gcd) && gef) as i32)
    let fs1: f32 = ffi.lml_sinf(1.0 as f32)
    let fc1: f32 = ffi.lml_cosf(1.0 as f32)
    let fe1: f32 = ffi.lml_expf(1.0 as f32)
    let fl1: f32 = ffi.lml_logf(2.0 as f32)
    let frx: f32 = ffi.lml_frexpf(6.0 as f32, fexp)
    let fexv: i32 = mem.load_i32(fexp)
    let einv: f32 = ffi.lml_erfinvf(0.5 as f32)
    let fex4: rec.F32x4 = ffi.lml_exp4f_approx(rec.F32x4 { x: 0.0 as f32, y: 1.0 as f32, z: -1.0 as f32, w: 2.0 as f32 })
    let f01: bool = near_f(fs1, 0.84147096 as f32, 1e-6 as f32)
    let f02: bool = near_f(fc1, 0.5403023 as f32, 1e-6 as f32)
    let f03: bool = near_f(fe1, 2.7182818 as f32, 2e-6 as f32)
    let f04: bool = near_f(fl1, 0.6931472 as f32, 1e-6 as f32)
    let f05: bool = frx == 0.75 as f32
    let f06: bool = fexv == 3
    let f07: bool = near_f(einv, 0.476936 as f32, 0.0001 as f32)
    let f08: bool = near_f(fex4.x, 1.0 as f32, 0.0001 as f32)
    let f09: bool = near_f(fex4.y, 2.7182818 as f32, 0.001 as f32)
    let f10: bool = near_f(fex4.z, 0.36787945 as f32, 0.001 as f32)
    let f11: bool = near_f(fex4.w, 7.389056 as f32, 0.002 as f32)
    let fa1: bool = f01 && f02
    let fa2: bool = f03 && f04
    let fa3: bool = f05 && f06
    let fa4: bool = f07 && f08
    let fa5: bool = f09 && f10
    let fb1: bool = fa1 && fa2
    let fb2: bool = fa3 && fa4
    let fb3: bool = fa5 && f11
    let m32base: bool = (fb1 && fb2) && fb3
    ffi.lml_sincosf(-2.5 as f32, sc_s, sc_c)
    let scs_v: f32 = mem.load_f32(sc_s)
    let scc_v: f32 = mem.load_f32(sc_c)
    let fe_s1: bool = near_f(scs_v, -0.5984721 as f32, 1e-6 as f32)
    let fe_c1: bool = near_f(scc_v, -0.8011436 as f32, 1e-6 as f32)
    let fs_big: f32 = ffi.lml_sinf(10000.0 as f32)
    let fc_big: f32 = ffi.lml_cosf(10000.0 as f32)
    let fe_sb: bool = near_f(fs_big, -0.30561438 as f32, 1e-6 as f32)
    let fe_cb: bool = near_f(fc_big, -0.95215535 as f32, 1e-6 as f32)
    let fexp_sub: f32 = ffi.lml_expf(-95.0 as f32)
    let fe_sub: bool = near_f(fexp_sub, 5.521e-42 as f32, 1.1e-44 as f32)
    let fexp_inf: f32 = ffi.lml_expf(90.0 as f32)
    let fe_inf: bool = fexp_inf == mem.f32_from_bits(0x7f800000)
    let fexp_z: f32 = ffi.lml_expf(-110.0 as f32)
    let fe_z: bool = fexp_z == 0.0 as f32
    let flog_sub: f32 = ffi.lml_logf(7.17e-43 as f32)
    let fl_sub: bool = near_f(flog_sub, -97.0406 as f32, 0.0001 as f32)
    let flog_z: f32 = ffi.lml_logf(0.0 as f32)
    let fl_z: bool = flog_z == mem.f32_from_bits(0xff800000)
    let flog_neg: f32 = ffi.lml_logf(-1.0 as f32)
    let fl_neg: bool = flog_neg != flog_neg || flog_neg != flog_neg
    let ea1: bool = fe_s1 && fe_c1
    let ea2: bool = fe_sb && fe_cb
    let ea3: bool = fe_sub && fe_inf
    let ea4: bool = fe_z && fl_sub
    let ea5: bool = fl_z && fl_neg
    let eb1: bool = ea1 && ea2
    let eb4: bool = (eb1 && (ea3 && ea4)) && ea5
    let fxf_big: f32 = ffi.lml_expf_approx(1e10 as f32)
    let fxf_pinf: f32 = ffi.lml_expf_approx(mem.f32_from_bits(0x7f800000))
    let fxf_ninf: f32 = ffi.lml_expf_approx(mem.f32_from_bits(0xff800000))
    let fxf_nan: f32 = ffi.lml_expf_approx(mem.f32_from_bits(0x7fc00000))
    let r_fxb: bool = fxf_big == mem.f32_from_bits(0x7f800000)
    let r_fxpi: bool = fxf_pinf == mem.f32_from_bits(0x7f800000)
    let r_fxni: bool = fxf_ninf == 0.0 as f32
    let r_fxn: bool = fxf_nan != fxf_nan || fxf_nan != fxf_nan
    let fx4_edge: rec.F32x4 = ffi.lml_exp4f_approx(rec.F32x4 { x: mem.f32_from_bits(0x7fc00000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0xff800000), w: 0.0 as f32 })
    let fx4_0: f32 = fx4_edge.x
    let r_fx4n: bool = fx4_0 != fx4_0 || fx4_0 != fx4_0
    let r_fx4p: bool = fx4_edge.y == mem.f32_from_bits(0x7f800000)
    let r_fx4z: bool = fx4_edge.z == 0.0 as f32
    let snz: f32 = ffi.lml_sinf(-0.0 as f32)
    let r_snz: bool = mem.f32_bits(snz) as i32 == -2147483648
    ffi.lml_sincosf(-0.0 as f32, sc_s, sc_c)
    let sc_nz: f32 = mem.load_f32(sc_s)
    let r_scnz: bool = mem.f32_bits(sc_nz) as i32 == -2147483648
    let e_ulp: f32 = ffi.lml_expf(-2.4219673 as f32)
    let r_eulp: bool = near_f(e_ulp, 0.08874685 as f32, 1e-8 as f32)
    let l_ulp: f32 = ffi.lml_logf(0.7801524 as f32)
    let r_lulp: bool = near_f(l_ulp, -0.24826601 as f32, 1e-8 as f32)
    let ra0: bool = r_fxb && r_fxpi
    let ra1: bool = r_fxni && r_fxn
    let ra2: bool = r_fx4n && r_fx4p
    let ra3: bool = r_fx4z && r_snz
    let ra4: bool = r_scnz && r_eulp
    let rb0: bool = ra0 && ra1
    let rb1: bool = ra2 && ra3
    let rb2: bool = ra4 && r_lulp
    ffi.lml_test_record(mem.literal("runtime/libm_f32_simd_ok"), (m32base && (eb4 && ((rb0 && rb1) && rb2))) as i32)
}
