use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use integrators.bdpt
use numeric.float_bits
use numeric.lanes as vec
use numeric.sampling
use numeric.spectrum
use render.film_aux
use render.film_camera
use render.light_setup
use runtime.args_log
use scene.scene
use std.native as mem
use tables.storage as data

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

pub fn mlt_sampler_init(ms: usize, seq_idx: i64, seed: i32, sigma: f32, large_prob: f32, stream_count: i32) {
    mem.fill(ms, 0, layout.MLT_SAMPLER_SIZE as i64 as usize)
    let h0: i64 = ffi.lml_mix_bits(seq_idx)
    let h1: i64 = ffi.lml_mix_bits(seed as i64)
    let hx: i64 = h0 ^ h1
    let offset: i64 = ffi.lml_mix_bits(hx)
    ffi.lml_rng_set_sequence(ms + layout.MLT_SAMPLER_RNG, hx, offset)
    mem.store_f32(ms + layout.MLT_SAMPLER_SIGMA, sigma)
    mem.store_f32(ms + layout.MLT_SAMPLER_LARGE_STEP_PROB, large_prob)
    mem.store_i32(ms + layout.MLT_SAMPLER_STREAM_COUNT, stream_count)
    mem.store_i32(ms + layout.MLT_SAMPLER_LARGE_STEP, 1)
}

pub fn mlt_sampler_free(ms: usize) {
    let xp: usize = ms + layout.MLT_SAMPLER_X_PTR
    let x: usize = mem.load_usize(xp)
    ffi.lml_free(x)
    mem.store_usize(xp, 0)
}

pub fn mlt_sampler_start_iteration(ms: usize) {
    let ci_p: usize = ms + layout.MLT_SAMPLER_CURRENT_ITER
    let ci: i64 = mem.load_i64(ci_p)
    mem.store_i64(ci_p, ci + 1)
    let lp: f32 = mem.load_f32(ms + layout.MLT_SAMPLER_LARGE_STEP_PROB)
    let u: f32 = film_camera.rng_uniform_f32(ms + layout.MLT_SAMPLER_RNG)
    mem.store_i32(ms + layout.MLT_SAMPLER_LARGE_STEP, (u < lp) as i32)
}

pub fn mlt_sampler_accept(ms: usize) {
    let ci_p: usize = ms + layout.MLT_SAMPLER_CURRENT_ITER
    let ll_p: usize = ms + layout.MLT_SAMPLER_LAST_LARGE_STEP_ITER
    let ls: i32 = mem.load_i32(ms + layout.MLT_SAMPLER_LARGE_STEP)
    if ls == 0 {
        return
    }
    let ci: i64 = mem.load_i64(ci_p)
    mem.store_i64(ll_p, ci)
}

pub fn mlt_sampler_reject(ms: usize) {
    let ci_p: usize = ms + layout.MLT_SAMPLER_CURRENT_ITER
    let x: usize = mem.load_usize(ms + layout.MLT_SAMPLER_X_PTR)
    let len_value: i32 = mem.load_i32(ms + layout.MLT_SAMPLER_X_LEN)
    let ci: i64 = mem.load_i64(ci_p)
    if x != 0 {
        var i: i32 = 0
        while !(i >= len_value) {
            let ps: usize = x + i as i64 as usize * layout.MLT_PRIMARY_SAMPLE_SIZE
            let lm_p: usize = ps + layout.MLT_PRIMARY_SAMPLE_LAST_MOD
            let lm: i64 = mem.load_i64(lm_p)
            if lm == ci {
                let vb: f32 = mem.load_f32(ps + layout.MLT_PRIMARY_SAMPLE_VALUE_BACKUP)
                let mb: i64 = mem.load_i64(ps + layout.MLT_PRIMARY_SAMPLE_MOD_BACKUP)
                mem.store_f32(ps + layout.MLT_PRIMARY_SAMPLE_VALUE, vb)
                mem.store_i64(lm_p, mb)
            }
            let i1: i32 = i + 1
            i = i1
        }
    }
    mem.store_i64(ci_p, ci - 1)
}

pub fn mlt_sampler_start_stream(ms: usize, stream_idx: i32) {
    mem.store_i32(ms + layout.MLT_SAMPLER_STREAM_IDX, stream_idx)
    mem.store_i32(ms + layout.MLT_SAMPLER_SAMPLE_IDX, 0)
}

// v4 util/math.h ErfInv (https://stackoverflow.com/a/49743348). The standard
// library variant clamps the tails, which changes small steps near u = 0 or 1.
pub fn mlt_erf_inv(a: f32) -> f32 {
    let r: f32 = ffi.fma_f32(a, -a, 1.0 as f32)
    let arg: f32 = ffi.maxnum_f32(r, 1.1754943e-38 as f32)
    let t: f32 = ffi.lml_logf(arg)
    if t < -6.125 as f32 {
        let tail0: f32 = ffi.fma_f32(3.0369757e-10 as f32, t, 2.932431e-8 as f32)
        let tail1: f32 = ffi.fma_f32(tail0, t, 1.2215033e-6 as f32)
        let tail2: f32 = ffi.fma_f32(tail1, t, 2.8410896e-5 as f32)
        let tail3: f32 = ffi.fma_f32(tail2, t, 0.00039355297 as f32)
        let tail4: f32 = ffi.fma_f32(tail3, t, 0.0030269881 as f32)
        let tail5: f32 = ffi.fma_f32(tail4, t, 0.004831858 as f32)
        let tail6: f32 = ffi.fma_f32(tail5, t, -0.26464614 as f32)
        let tail7: f32 = ffi.fma_f32(tail6, t, 0.8400165 as f32)
        return a * tail7
    }
    let middle0: f32 = ffi.fma_f32(5.4387783e-9 as f32, t, 1.4328606e-7 as f32)
    let middle1: f32 = ffi.fma_f32(middle0, t, 1.227754e-6 as f32)
    let middle2: f32 = ffi.fma_f32(middle1, t, 1.1296263e-7 as f32)
    let middle3: f32 = ffi.fma_f32(middle2, t, -5.6153196e-5 as f32)
    let middle4: f32 = ffi.fma_f32(middle3, t, -0.0001476977 as f32)
    let middle5: f32 = ffi.fma_f32(middle4, t, 0.002314687 as f32)
    let middle6: f32 = ffi.fma_f32(middle5, t, 0.011539256 as f32)
    let middle7: f32 = ffi.fma_f32(middle6, t, -0.23201548 as f32)
    let middle8: f32 = ffi.fma_f32(middle7, t, 0.8862269 as f32)
    return a * middle8
}

fn mlt_small_step(rng_p: usize, v_in: f32, eff_sig: f32) -> f32 {
    let us: f32 = film_camera.rng_uniform_f32(rng_p)
    let ei: f32 = mlt_erf_inv(-1.0 as f32 + (2.0 as f32 * us))
    let v1: f32 = v_in + ((1.4142135 as f32 * eff_sig) * ei)
    let fl1: f32 = ffi.floor_f32(v1)
    let v2: f32 = v1 - fl1
    let v_safe: f32 = if (v2 - v2) == 0.0 as f32 { v2 } else { v_in }
    let v3: f32 = float_bits.clampf(v_safe, 0.0 as f32, 0.99999994 as f32)
    return v3
}

fn mlt_ensure_ready(ms: usize, index: i32) {
    var visit_chk_len: bool = false
    let rng_p: usize = ms + layout.MLT_SAMPLER_RNG
    let sig_p: usize = ms + layout.MLT_SAMPLER_SIGMA
    let xp: usize = ms + layout.MLT_SAMPLER_X_PTR
    let len_p: usize = ms + layout.MLT_SAMPLER_X_LEN
    let cap_p: usize = ms + layout.MLT_SAMPLER_X_CAP
    let ci_p: usize = ms + layout.MLT_SAMPLER_CURRENT_ITER
    let ls_p: usize = ms + layout.MLT_SAMPLER_LARGE_STEP
    let ll_p: usize = ms + layout.MLT_SAMPLER_LAST_LARGE_STEP_ITER
    let cap: i32 = mem.load_i32(cap_p)
    if index >= cap {
        let dbl: i64 = cap as u32 as i64 << 1
        let min_c: i64 = index as u32 as i64 + 64
        let grow_to: i64 = if dbl as u64 > min_c as u64 { dbl } else { min_c }
        let ncap64: i64 = if grow_to as u64 > 2147483647 as u64 { 2147483647 } else { grow_to }
        let ncap: i32 = ncap64 as i32
        let esz: i64 = layout.MLT_PRIMARY_SAMPLE_SIZE as i64
        let nx: usize = ffi.lml_alloc_zero(ncap64 * esz)
        if nx != 0 {
            let ox: usize = mem.load_usize(xp)
            let olen: i32 = mem.load_i32(len_p)
            let has_old: bool = ox != 0
            if has_old && (olen > 0) {
                mem.copy(nx, ox, (olen as i64 * esz) as usize)
            }
            ffi.lml_free(ox)
            mem.store_usize(xp, nx)
            mem.store_i32(cap_p, ncap)
            visit_chk_len = true
        }
    } else {
        visit_chk_len = true
    }
    if visit_chk_len {
        let x: usize = mem.load_usize(xp)
        if x != 0 {
            let len_value: i32 = mem.load_i32(len_p)
            let upd_len: bool = index >= len_value
            mem.store_i32(len_p, if upd_len { index + 1 } else { len_value })
            let xi: usize = x + index as i64 as usize * layout.MLT_PRIMARY_SAMPLE_SIZE
            let v_p: usize = xi + layout.MLT_PRIMARY_SAMPLE_VALUE
            let lm_p: usize = xi + layout.MLT_PRIMARY_SAMPLE_LAST_MOD
            let vb_p: usize = xi + layout.MLT_PRIMARY_SAMPLE_VALUE_BACKUP
            let mb_p: usize = xi + layout.MLT_PRIMARY_SAMPLE_MOD_BACKUP
            let lm0: i64 = mem.load_i64(lm_p)
            let ll: i64 = mem.load_i64(ll_p)
            if lm0 < ll {
                let ur: f32 = film_camera.rng_uniform_f32(rng_p)
                mem.store_f32(v_p, ur)
                mem.store_i64(lm_p, ll)
            }
            let ci: i64 = mem.load_i64(ci_p)
            let ls: i32 = mem.load_i32(ls_p)
            let v: f32 = mem.load_f32(v_p)
            let lm: i64 = mem.load_i64(lm_p)
            mem.store_f32(vb_p, v)
            mem.store_i64(mb_p, lm)
            var v_fin: f32 = 0.0
            if ls != 0 {
                let ul: f32 = film_camera.rng_uniform_f32(rng_p)
                v_fin = ul
            } else {
                let sigma: f32 = mem.load_f32(sig_p)
                let sq_ns: f32 = ffi.sqrt_f32((ci - lm) as f32)
                let us: f32 = mlt_small_step(rng_p, v, sigma * sq_ns)
                v_fin = us
            }
            mem.store_f32(v_p, v_fin)
            mem.store_i64(lm_p, ci)
            return
        }
    }
    args_log.error_exit(mem.literal("MLT table or sample index exceeds the available size"))
}

pub fn mlt_sampler_get_1d(ms: usize) -> f32 {
    let sa_p: usize = ms + layout.MLT_SAMPLER_SAMPLE_IDX
    let sc: i32 = mem.load_i32(ms + layout.MLT_SAMPLER_STREAM_COUNT)
    let st: i32 = mem.load_i32(ms + layout.MLT_SAMPLER_STREAM_IDX)
    let sa: i32 = mem.load_i32(sa_p)
    let idx64: i64 = st as i64 + (sc as i64 * sa as i64)
    if !(idx64 as u64 < 2147483647 as u64) {
        args_log.error_exit(mem.literal("MLT table or sample index exceeds the available size"))
        return 0.0
    }
    mem.store_i32(sa_p, sa + 1)
    mlt_ensure_ready(ms, idx64 as i32)
    let x: usize = mem.load_usize(ms + layout.MLT_SAMPLER_X_PTR)
    let vp: usize = x + idx64 as usize * layout.MLT_PRIMARY_SAMPLE_SIZE + layout.MLT_PRIMARY_SAMPLE_VALUE
    let val: f32 = mem.load_f32(vp)
    return val
}

fn mlt_sampler_get_2d(ms: usize) -> rec.Vec2f {
    let u0: f32 = mlt_sampler_get_1d(ms)
    let u1: f32 = mlt_sampler_get_1d(ms)
    let r0: rec.Vec2f = rec.Vec2f { x: u0, y: 0.0 }
    let r1: rec.Vec2f = vec.with_vec2f_1(r0, u1)
    return r1
}

fn mlt_scalar_c(L: rec.F32x4, swl: rec.SampledWavelengths) -> f32 {
    let Y: rec.F32x4 = spectrum.densely_sampled_eval4(data.spec_cie_y(), swl.lambda)
    let terms: rec.F32x4 = spectrum.spec_safe_div(vec.fmul_f32x4(Y, L), swl.density)
    let y: f32 = ((((terms.x + terms.y) + terms.z) + terms.w) * 0.25 as f32) / 106.856895 as f32
    let fin: bool = (y - y) == 0.0 as f32
    let r: f32 = if fin && (y > 0.0 as f32) { y } else { 0.0 as f32 }
    return r
}

fn mlt_splat_state(film: usize, L: rec.F32x4, w: f32, c: f32, p: rec.Vec2f, swl: rec.SampledWavelengths) {
    let w_pos: bool = w > 0.0 as f32
    if !(w_pos && (c > 0.0 as f32)) {
        return
    }
    let vw: rec.F32x4 = splat4(w)
    let vc: rec.F32x4 = splat4(c)
    film_camera.film_add_splat_f(film, p, vec.fdiv_f32x4(vec.fmul_f32x4(L, vw), vc), swl)
}

fn mlt_eval_l(sc: usize, power_ls: usize, ms: usize, depth: i32, has_iface: i32, out_praster: usize, out_swl: usize, cam_verts: usize, light_verts: usize, cam_md: usize, scale: f32, fallback: f32) -> rec.F32x4 {
    let rd_storage: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    let pr_new: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let has_new: usize = mem.stack(4, 4)
    let cached = mem.stack(4, 4)
    let w_cam_a: usize = mem.stack(4, 4)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    if n_lights <= 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    mlt_sampler_start_stream(ms, 0)
    var n_strat: i32 = 0
    var s: i32 = 0
    var t: i32 = 0
    if depth == 0 {
        n_strat = 1
        s = 0
        t = 2
    } else {
        let ns_n: i32 = depth + 2
        let u_s: f32 = mlt_sampler_get_1d(ms)
        let nsf: f32 = ns_n as f32
        let sf0: f32 = u_s * nsf
        let sf_ok0: bool = sf0 >= 0.0 as f32
        let sf: f32 = if sf_ok0 && (sf0 <= nsf) { sf0 } else { 0.0 as f32 }
        let s0: i32 = sf as i32
        let nsm1: i32 = ns_n - 1
        let s_lt: bool = s0 < 0
        let s_gt: bool = s0 > nsm1
        let s_n: i32 = if s_gt { nsm1 } else { if s_lt { 0 } else { s0 } }
        let t_n: i32 = ns_n - s_n
        n_strat = ns_n
        s = s_n
        t = t_n
    }
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
    var u_lam: f32 = 0.0
    if fixed_wave {
        u_lam = 0.5 as f32
    } else {
        let sampled_lam: f32 = mlt_sampler_get_1d(ms)
        u_lam = sampled_lam
    }
    let swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lam)
    codec.write_sampled_wavelengths(out_swl, swl)
    let lams: rec.F32x4 = swl.lambda
    let bounds: rec.F32x4 = film_camera.film_sample_bounds(film)
    let u_pix: rec.Vec2f = mlt_sampler_get_2d(ms)
    let upx: f32 = u_pix.x
    let upy: f32 = u_pix.y
    let uxc: f32 = 1.0 as f32 - upx
    let uyc: f32 = 1.0 as f32 - upy
    let px1: f32 = uxc * bounds.x
    let py1: f32 = uyc * bounds.y
    let px: f32 = px1 + (upx * bounds.z)
    let py: f32 = py1 + (upy * bounds.w)
    let pr0: rec.Vec2f = rec.Vec2f { x: px, y: 0.0 }
    let pr: rec.Vec2f = vec.with_vec2f_1(pr0, py)
    codec.write_vec2f(out_praster, pr)
    let u_time: f32 = mlt_sampler_get_1d(ms)
    let u_lens: rec.Vec2f = mlt_sampler_get_2d(ms)
    // t == 1 samples the camera from a light vertex, independently of
    // whether the unused primary lens sample would have passed the stop.
    let time = film_camera.camera_sample_time(sc + layout.PBRT_SCENE_CAMERA, u_time)
    var w_cam: f32 = 1.0
    if t != 1 {
        let ray: rec.Ray = film_camera.camera_generate_ray_pdf(sc + layout.PBRT_SCENE_CAMERA, pr, u_lens, u_time, w_cam_a, cached)
        w_cam = mem.load_f32(w_cam_a)
        if !(w_cam > 0.0 as f32) {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let ray_diff: usize = bdpt.bdpt_camera_diffs(sc, ray, pr, u_lens, u_time, scale, rd_storage)
        let n_cam: i32 = bdpt.bdpt_gen_camera_subpath_cached(sc, ray, out_swl, ms, mem.function(mlt_sampler_get_1d), mem.function(mlt_sampler_get_2d), t, cam_verts, cam_md, fallback, ray_diff, mem.load_f32(cached))
        if n_cam != t {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
    }
    mlt_sampler_start_stream(ms, 1)
    let n_light: i32 = bdpt.bdpt_gen_light_subpath(sc, power_ls, time, out_swl, ms, mem.function(mlt_sampler_get_1d), mem.function(mlt_sampler_get_2d), s, light_verts, cam_md, fallback)
    // s == 1 obtains a new light sample from the camera subpath.
    if s > 1 && n_light != s {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    mlt_sampler_start_stream(ms, 2)
    let L0: rec.F32x4 = bdpt.bdpt_connect_ex(sc, power_ls, lams, light_verts, cam_verts, s, t, ms, mem.function(mlt_sampler_get_1d), mem.function(mlt_sampler_get_2d), pr_new, has_new, has_iface)
    let hn: i32 = mem.load_i32(has_new)
    if hn != 0 {
        let prn: rec.Vec2f = codec.read_vec2f(pr_new)
        codec.write_vec2f(out_praster, prn)
    }
    let vns: rec.F32x4 = splat4(n_strat as f32)
    let L_s: rec.F32x4 = vec.fmul_f32x4(L0, vns)
    let vw_cam = splat4(w_cam)
    return vec.fmul_f32x4(L_s, vw_cam)
}

fn mlt_boot_worker(start: i64, end: i64, tid: i32, vctx: usize) {
    let local_paths: usize = mem.stack(layout.BDPT_LOCAL_PATH_BYTES, 16)
    let ms: usize = mem.stack(layout.MLT_SAMPLER_SIZE, 8)
    let pr: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let swl: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    let cam_md: usize = mem.load_usize(vctx + layout.MLT_BOOT_CTX_CAMERA_DIFFERENTIALS)
    let scale: f32 = mem.load_f32(vctx + layout.MLT_BOOT_CTX_SCALE)
    let fallback: f32 = mem.load_f32(vctx + layout.MLT_BOOT_CTX_FALLBACK)
    let sc: usize = mem.load_usize(vctx + layout.MLT_BOOT_CTX_SCENE)
    let pls: usize = mem.load_usize(vctx + layout.MLT_BOOT_CTX_POWER_SAMPLER)
    let weights: usize = mem.load_usize(vctx + layout.MLT_BOOT_CTX_WEIGHTS)
    let max_depth: i32 = mem.load_i32(vctx + layout.MLT_BOOT_CTX_MAX_DEPTH)
    let sigma: f32 = mem.load_f32(vctx + layout.MLT_BOOT_CTX_SIGMA)
    let large_prob: f32 = mem.load_f32(vctx + layout.MLT_BOOT_CTX_LARGE_STEP_PROBABILITY)
    let seed: i32 = mem.load_i32(vctx + layout.MLT_BOOT_CTX_SEED)
    let has_iface: i32 = mem.load_i32(vctx + layout.MLT_BOOT_CTX_HAS_INTERFACE)
    let paths: rec.AddrAddrAddrResult = bdpt.bdpt_paths(local_paths, max_depth)
    let cam_verts: usize = paths.a
    let light_verts: usize = paths.b
    let heap: usize = paths.c
    let nd64: i64 = (max_depth + 1) as i64
    var i: i64 = start
    while !(i >= end) {
        var d: i32 = 0
        while !(d > max_depth) {
            let ridx: i64 = (i * nd64) + d as i64
            mlt_sampler_init(ms, ridx, seed, sigma, large_prob, 3)
            let L: rec.F32x4 = mlt_eval_l(sc, pls, ms, d, has_iface, pr, swl, cam_verts, light_verts, cam_md, scale, fallback)
            let swlv: rec.SampledWavelengths = codec.read_sampled_wavelengths(swl)
            let cv: f32 = mlt_scalar_c(L, swlv)
            mem.store_f32(weights + ridx as usize * 4, cv)
            mlt_sampler_free(ms)
            let d1: i32 = d + 1
            d = d1
        }
        let i1: i64 = i + 1
        i = i1
    }
    ffi.lml_free(heap)
}

// The remainder and chain index each fit in i32 even if the total is large.
pub fn chain_mutations(n_tot_mut: i64, n_chains: i64, ci: i64) -> i64 {
    let base: i64 = (n_tot_mut as u64 / n_chains as u64) as i64
    let rem: i64 = (n_tot_mut as u64 % n_chains as u64) as i64
    let carry: bool = (((ci * rem) as u64 % n_chains as u64) as i64 + rem) as u64 >= n_chains as u64
    let n_mut: i64 = base + carry as i64
    return n_mut
}

// Round the entire continuous budget once. A zero result is invalid.
pub fn mutation_budget(area: f32, mpp: i32, density: usize) -> i64 {
    let n = ffi.ceil_f64(area as f64 * mpp as f64)
    if !(n > 0.0 && n < 9223372036854775808.0) {
        return 0
    }
    mem.store_f32(density, (n / area as f64) as f32)
    return n as i64
}

fn mlt_chain_worker(start: i64, end: i64, tid: i32, vctx: usize) {
    let local_paths: usize = mem.stack(layout.BDPT_LOCAL_PATH_BYTES, 16)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let ms: usize = mem.stack(layout.MLT_SAMPLER_SIZE, 8)
    let p_cur_a: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let swl_cur_a: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    let p_prop_a: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let swl_prop_a: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    let cam_md: usize = mem.load_usize(vctx + layout.MLT_CHAIN_CTX_CAMERA_DIFFERENTIALS)
    let scale: f32 = mem.load_f32(vctx + layout.MLT_CHAIN_CTX_SCALE)
    let fallback: f32 = mem.load_f32(vctx + layout.MLT_CHAIN_CTX_FALLBACK)
    let sc: usize = mem.load_usize(vctx + layout.MLT_CHAIN_CTX_SCENE)
    let pls: usize = mem.load_usize(vctx + layout.MLT_CHAIN_CTX_POWER_SAMPLER)
    let bdist: usize = mem.load_usize(vctx + layout.MLT_CHAIN_CTX_DISTRIBUTION)
    let btable: rec.MLTBootstrap = codec.read_mltbootstrap(bdist)
    let thresholds: usize = btable.weights
    let aliases: usize = btable.aliases
    let bins: i32 = btable.count
    let max_depth: i32 = mem.load_i32(vctx + layout.MLT_CHAIN_CTX_MAX_DEPTH)
    let n_chains: i64 = mem.load_i64(vctx + layout.MLT_CHAIN_CTX_CHAINS)
    let n_tot_mut: i64 = mem.load_i64(vctx + layout.MLT_CHAIN_CTX_MUTATIONS)
    let sigma: f32 = mem.load_f32(vctx + layout.MLT_CHAIN_CTX_SIGMA)
    let large_prob: f32 = mem.load_f32(vctx + layout.MLT_CHAIN_CTX_LARGE_STEP_PROBABILITY)
    let seed: i32 = mem.load_i32(vctx + layout.MLT_CHAIN_CTX_SEED)
    let has_iface: i32 = mem.load_i32(vctx + layout.MLT_CHAIN_CTX_HAS_INTERFACE)
    let paths: rec.AddrAddrAddrResult = bdpt.bdpt_paths(local_paths, max_depth)
    let cam_verts: usize = paths.a
    let light_verts: usize = paths.b
    let heap: usize = paths.c
    let nd: i32 = max_depth + 1
    let film: usize = sc + layout.PBRT_SCENE_FILM
    var ci: i64 = start
    while !(ci >= end) {
        let n_mut = chain_mutations(n_tot_mut, n_chains, ci)
        if n_mut > 0 {
            let rh: i64 = ffi.lml_mix_bits(ci)
            ffi.lml_rng_set_sequence(rng, ci, rh)
            let ub: f32 = film_camera.rng_uniform_f32(rng)
            let bidx: i32 = sampling.alias_sample(thresholds, aliases, bins, ub, 0)
            let depth: i32 = bidx % nd
            mlt_sampler_init(ms, bidx as i64, seed, sigma, large_prob, 3)
            let L_init: rec.F32x4 = mlt_eval_l(sc, pls, ms, depth, has_iface, p_cur_a, swl_cur_a, cam_verts, light_verts, cam_md, scale, fallback)
            let p_init: rec.Vec2f = codec.read_vec2f(p_cur_a)
            let swl_init: rec.SampledWavelengths = codec.read_sampled_wavelengths(swl_cur_a)
            let c_init_v: f32 = mlt_scalar_c(L_init, swl_init)
            var j: i64 = 0
            var L_cur: rec.F32x4 = L_init
            var p_cur: rec.Vec2f = p_init
            var swl_cur: rec.SampledWavelengths = swl_init
            var c_cur: f32 = c_init_v
            while !(j >= n_mut) {
                mlt_sampler_start_iteration(ms)
                let L_prop: rec.F32x4 = mlt_eval_l(sc, pls, ms, depth, has_iface, p_prop_a, swl_prop_a, cam_verts, light_verts, cam_md, scale, fallback)
                let p_prop: rec.Vec2f = codec.read_vec2f(p_prop_a)
                let swl_prop: rec.SampledWavelengths = codec.read_sampled_wavelengths(swl_prop_a)
                let c_prop: f32 = mlt_scalar_c(L_prop, swl_prop)
                let cur_pos: bool = c_cur > 0.0 as f32
                let prop_pos: bool = c_prop > 0.0 as f32
                let rat: f32 = c_prop / c_cur
                let acc_norm: f32 = if rat < 1.0 as f32 { rat } else { 1.0 as f32 }
                let acc_zero_cur: f32 = if prop_pos { 1.0 as f32 } else { 0.0 as f32 }
                let accept: f32 = if cur_pos { acc_norm } else { acc_zero_cur }
                let oma: f32 = 1.0 as f32 - accept
                mlt_splat_state(film, L_prop, accept, c_prop, p_prop, swl_prop)
                mlt_splat_state(film, L_cur, oma, c_cur, p_cur, swl_cur)
                let u_acc: f32 = film_camera.rng_uniform_f32(rng)
                var L_cur_n: rec.F32x4 = rec.zero_f32x4()
                var p_cur_n: rec.Vec2f = rec.zero_vec2f()
                var swl_cur_n: rec.SampledWavelengths = rec.zero_sampled_wavelengths()
                var c_cur_n: f32 = 0.0
                if u_acc < accept {
                    mlt_sampler_accept(ms)
                    L_cur_n = L_prop
                    p_cur_n = p_prop
                    swl_cur_n = swl_prop
                    c_cur_n = c_prop
                } else {
                    mlt_sampler_reject(ms)
                    L_cur_n = L_cur
                    p_cur_n = p_cur
                    swl_cur_n = swl_cur
                    c_cur_n = c_cur
                }
                let j1: i64 = j + 1
                j = j1
                L_cur = L_cur_n
                p_cur = p_cur_n
                swl_cur = swl_cur_n
                c_cur = c_cur_n
            }
            mlt_sampler_free(ms)
        }
        let ci1: i64 = ci + 1
        ci = ci1
    }
    ffi.lml_free(heap)
}

// Decide whether bootstrap found a path before normalizing and rounding.
pub fn bootstrap_sum(weights: usize, count: i64) -> f64 {
    var sum: f64 = 0.0
    var i: i64 = 0
    while i < count {
        sum = sum + mem.load_f32(weights + i as usize * 4) as f64
        i = i + 1
    }
    return sum
}

fn no_paths_error() {
    args_log.error_exit(mem.literal("No light carrying paths found during bootstrap sampling! Are you trying to render a black image?"))
}

pub fn render_mlt_film(sc: usize) -> f32 {
    let power_ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let bdist: usize = mem.stack(layout.MLT_BOOTSTRAP_SIZE, 8)
    let cam_md: usize = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 4)
    let bctx: usize = mem.stack(layout.MLT_BOOT_CTX_SIZE, 8)
    let cctx: usize = mem.stack(layout.MLT_CHAIN_CTX_SIZE, 8)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    let film: usize = sc + layout.PBRT_SCENE_FILM
    film_camera.film_alloc_splats(film)
    let lights: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    if n_lights > 0 {
        mem.fill(power_ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE as i64 as usize)
        light_setup.light_sampler_init(power_ls, 1, lights, n_lights, meshes)
        let spp_r: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
        let md_r: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
        let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_OPTIONS_SEED)
        let ei: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
        let ef: f32 = mem.load_f32(sc + layout.PBRT_SCENE_EXTRA_FLOAT)
        let mut_pp: i32 = if spp_r > 0 { spp_r } else { 1 }
        let max_depth: i32 = if md_r < 0 { 0 } else { md_r }
        let nd: i32 = max_depth + 1
        let bounds: rec.F32x4 = film_camera.film_sample_bounds(film)
        let width: f32 = bounds.z - bounds.x
        let height: f32 = bounds.w - bounds.y
        let area: f32 = width * height
        let valid_w: bool = width > 0.0 as f32
        let both: bool = valid_w && (height > 0.0 as f32)
        let density = mem.stack(4, 4)
        let n_tot_mut = mutation_budget(area, mut_pp, density)
        if !both || n_tot_mut == 0 {
            args_log.error_exit(mem.literal("MLT mutation budget exceeds the available size"))
            return 0.0
        }
        let has_iface: i32 = bdpt.scene_has_interface(sc)
        let nd64: i64 = nd as u32 as i64
        let has_ov_b: bool = ei > 0
        let n_boot: i64 = if has_ov_b { ei as u32 as i64 } else { 100000 }
        let n_bsamp: i64 = n_boot * nd64
        let too_many: bool = n_bsamp as u64 > 2147483647 as u64
        if !(too_many || (max_depth > 2147483644)) {
            let nc_raw: i32 = mem.load_i32(sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED)
            let n_chains: i64 = (if nc_raw > 0 { nc_raw } else { 1000 }) as u32 as i64
            let large_prob: f32 = mem.load_f32(sc + layout.PBRT_SCENE_LARGE_STEP_PROBABILITY)
            let sigma: f32 = if ef > 0.0 as f32 { ef } else { 0.01 as f32 }
            let w_bytes: i64 = n_bsamp * 4 as i64
            let weights: usize = ffi.lml_alloc_zero(w_bytes)
            if weights != 0 {
                film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, cam_md)
                let scale: f32 = film_camera.camera_diff_scale(mut_pp)
                let fixed_px: bool = scene.scene_jitter_disabled(sc, 1)
                let fallback: f32 = if fixed_px { 1.0 as f32 } else { scale }
                mem.store_usize(bctx + layout.MLT_BOOT_CTX_CAMERA_DIFFERENTIALS, cam_md)
                mem.store_f32(bctx + layout.MLT_BOOT_CTX_SCALE, scale)
                mem.store_f32(bctx + layout.MLT_BOOT_CTX_FALLBACK, fallback)
                mem.store_usize(bctx + layout.MLT_BOOT_CTX_SCENE, sc)
                mem.store_usize(bctx + layout.MLT_BOOT_CTX_POWER_SAMPLER, power_ls)
                mem.store_usize(bctx + layout.MLT_BOOT_CTX_WEIGHTS, weights)
                mem.store_i32(bctx + layout.MLT_BOOT_CTX_MAX_DEPTH, max_depth)
                mem.store_f32(bctx + layout.MLT_BOOT_CTX_SIGMA, sigma)
                mem.store_f32(bctx + layout.MLT_BOOT_CTX_LARGE_STEP_PROBABILITY, large_prob)
                mem.store_i32(bctx + layout.MLT_BOOT_CTX_SEED, seed)
                mem.store_i32(bctx + layout.MLT_BOOT_CTX_HAS_INTERFACE, has_iface)
                ffi.lml_parallel_for(0, n_boot, 32, mem.function(mlt_boot_worker), bctx)
                let sum_d = bootstrap_sum(weights, n_bsamp)
                if sum_d == 0.0 {
                    no_paths_error()
                    return 0.0
                }
                var cleanup_bootstrap: bool = false
                let b: f32 = (sum_d * (nd64 as f32 / n_bsamp as f32) as f64) as f32
                if b > 0.0 as f32 {
                    let n_bsamp32: i32 = n_bsamp as i32
                    let aliases: usize = ffi.lml_alloc_zero(w_bytes)
                    if aliases != 0 {
                        let table_ok: bool = sampling.alias_build(weights, aliases, n_bsamp32, sum_d, 0)
                        if table_ok {
                            let tab0: rec.MLTBootstrap = rec.MLTBootstrap { weights, aliases: 0, count: 0 }
                            let tab1: rec.MLTBootstrap = vec.with_mltbootstrap_1(tab0, aliases)
                            let table: rec.MLTBootstrap = vec.with_mltbootstrap_2(tab1, n_bsamp32)
                            codec.write_mltbootstrap(bdist, table)
                            mem.store_usize(cctx + layout.MLT_CHAIN_CTX_CAMERA_DIFFERENTIALS, cam_md)
                            mem.store_f32(cctx + layout.MLT_CHAIN_CTX_SCALE, scale)
                            mem.store_f32(cctx + layout.MLT_CHAIN_CTX_FALLBACK, fallback)
                            mem.store_usize(cctx + layout.MLT_CHAIN_CTX_SCENE, sc)
                            mem.store_usize(cctx + layout.MLT_CHAIN_CTX_POWER_SAMPLER, power_ls)
                            mem.store_usize(cctx + layout.MLT_CHAIN_CTX_DISTRIBUTION, bdist)
                            mem.store_i32(cctx + layout.MLT_CHAIN_CTX_MAX_DEPTH, max_depth)
                            mem.store_i64(cctx + layout.MLT_CHAIN_CTX_CHAINS, n_chains)
                            mem.store_i64(cctx + layout.MLT_CHAIN_CTX_MUTATIONS, n_tot_mut)
                            mem.store_f32(cctx + layout.MLT_CHAIN_CTX_SIGMA, sigma)
                            mem.store_f32(cctx + layout.MLT_CHAIN_CTX_LARGE_STEP_PROBABILITY, large_prob)
                            mem.store_i32(cctx + layout.MLT_CHAIN_CTX_SEED, seed)
                            mem.store_i32(cctx + layout.MLT_CHAIN_CTX_HAS_INTERFACE, has_iface)
                            ffi.lml_parallel_for(0, n_chains, 1, mem.function(mlt_chain_worker), cctx)
                            bdpt.film_scale_splats(film, b / mem.load_f32(density))
                            ffi.lml_free(aliases)
                            cleanup_bootstrap = true
                        }
                    }
                } else {
                    cleanup_bootstrap = true
                }
                if cleanup_bootstrap {
                    ffi.lml_free(weights)
                    light_setup.light_sampler_free(power_ls)
                    let t1: i64 = ffi.lml_time_monotonic_ns()
                    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
                    image.exr_set_default_render_time_sec(sec)
                    return sec
                }
            }
        }
        args_log.error_exit(mem.literal("MLT table or sample index exceeds the available size"))
        return 0.0
    }
    no_paths_error()
    return 0.0
}

pub fn render_mlt(sc: usize, out_override: usize) -> i32 {
    render_mlt_film(sc)
    let wok: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return wok
}
