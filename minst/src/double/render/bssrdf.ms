use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.bvh
use render.film_camera
use render.materials
use render.ray_interaction
use std.native as mem
use tables.storage as data

pub fn measured_sss_preset(name: usize, out_sa: usize, out_ss: usize) -> i32 {
    if name == 0 {
        return 0
    }
    var i: i64 = 0
    var exit_loop: i32 = 0
    var ep: usize = 0
    loop {
        if i >= 47 {
            exit_loop = 0
            break
        }
        ep = data.mss_presets() + i as usize * layout.MEASURED_SS_PRESET_SIZE
        let pname: usize = mem.load_usize(ep)
        let eq: i32 = ffi.lml_str_eq(name, pname)
        if eq != 0 {
            exit_loop = 1
            break
        }
        let i1: i64 = i + 1
        i = i1
    }
    if exit_loop == 0 {
        return 0
    }
    let ar: f64 = mem.load_f64(ep + layout.MEASURED_SS_PRESET_ABSORPTION_R)
    let ag: f64 = mem.load_f64(ep + layout.MEASURED_SS_PRESET_ABSORPTION_G)
    let ab: f64 = mem.load_f64(ep + layout.MEASURED_SS_PRESET_ABSORPTION_B)
    let sr: f64 = mem.load_f64(ep + layout.MEASURED_SS_PRESET_SCATTERING_R)
    let sg: f64 = mem.load_f64(ep + layout.MEASURED_SS_PRESET_SCATTERING_G)
    let sb: f64 = mem.load_f64(ep + layout.MEASURED_SS_PRESET_SCATTERING_B)
    let sa: rec.Vec3f = linalg_shims.vec3_make(ar, ag, ab)
    let ss: rec.Vec3f = linalg_shims.vec3_make(sr, sg, sb)
    codec.write_vec3f(out_sa, sa)
    codec.write_vec3f(out_ss, ss)
    return 1
}

pub fn burley_s(A: f64) -> f64 {
    let ad: f64 = ffi.fabs_f64(A - 0.8)
    let ad3: f64 = (ad * ad) * ad
    let s: f64 = ffi.fmuladd_f64(7.0, ad3, 1.850000023841858 - A)
    return s
}

fn bss_clamp_nan(v: f64, lo: f64, hi: f64) -> f64 {
    let v1: f64 = if v >= lo { v } else { lo }
    return if v1 <= hi { v1 } else { hi }
}

fn bss_clamp_nan4(v: rec.F64x4, lo: rec.F64x4, hi: rec.F64x4) -> rec.F64x4 {
    let v1: rec.F64x4 = vec.select_f64x4(vec.oge_f64x4_to_flagx4(v, lo), v, lo)
    let v2: rec.F64x4 = vec.select_f64x4(vec.ole_f64x4_to_flagx4(v1, hi), v1, hi)
    return v2
}

fn bss_safe_eta(eta: f64) -> f64 {
    let gt0: bool = eta > 0.0
    let r: f64 = if gt0 && (eta < mem.f64_from_bits(0x7ff0000000000000)) { eta } else { 1.5 }
    return r
}

fn bss_safe_alpha(a: f64) -> f64 {
    let gt0: bool = a >= 0.001
    return if gt0 && (a <= 1.0) { a } else { 0.125 }
}

fn bss_mem_eq(a: usize, b: usize, n: i64) -> i32 {
    var i: i64 = 0
    var exit_loop: i32 = 0
    loop {
        if i as u64 >= n as u64 {
            exit_loop = 0
            break
        }
        let ca: u8 = mem.load_u8(a + i as usize)
        let cb: u8 = mem.load_u8(b + i as usize)
        if ca != cb {
            exit_loop = 1
            break
        }
        let i1: i64 = i + 1
        i = i1
    }
    return (exit_loop == 0) as i32
}

pub fn burley_eval_sr(A: f64, d: f64, r: f64) -> f64 {
    let a_ok: bool = A >= 0.0
    let a_fin: bool = A < mem.f64_from_bits(0x7ff0000000000000)
    let r_fin: bool = r < mem.f64_from_bits(0x7ff0000000000000)
    let d_fin: bool = d < mem.f64_from_bits(0x7ff0000000000000)
    let ok0: bool = a_ok && a_fin
    if !(ok0 && (r_fin && d_fin)) {
        return 0.0
    }
    let r_cl: f64 = if r > 1e-06 { r } else { 1e-06 }
    let d_cl: f64 = if d > 1e-06 { d } else { 1e-06 }
    let nr: f64 = -r_cl
    let e3: f64 = ffi.lml_exp(nr / (3.0 * d_cl))
    let es: f64 = ffi.fmuladd_f64(e3 * e3, e3, e3)
    let num: f64 = A * es
    let den: f64 = (25.132741228718345 * d_cl) * r_cl
    let den_ok: bool = den > 0.0
    return if den_ok { num / den } else { 0.0 }
}

// Importance sample radial distance r from Burley profile (Newton inversion of CDF)
pub fn burley_sample_sr(d: f64, u_in: f64) -> f64 {
    let d_ok0: bool = d > 0.0
    if !(d_ok0 && (d < mem.f64_from_bits(0x7ff0000000000000))) {
        return 0.0
    }
    let u: f64 = bss_clamp_nan(u_in, 1e-6, 0.9999999999999999)
    let omu: f64 = 1.0 - u
    let l: f64 = ffi.lml_log(omu)
    let r_lo: f64 = -2.0 * l
    let r_hi: f64 = ffi.fmuladd_f64(-3.0, l, -0.8630462288856506)
    let r0: f64 = ffi.maxnum_f64(r_lo, r_hi)
    var i: i32 = 0
    var x: f64 = r0
    var x_next: f64 = 0.0
    loop {
        let e3: f64 = ffi.lml_exp(-x * 0.3333333333333333)
        let e1: f64 = (e3 * e3) * e3
        let s13: f64 = ffi.fmuladd_f64(0.25, e1, 0.75 * e3)
        let fx: f64 = omu - s13
        let dfx: f64 = 0.25 * (e1 + e3)
        let step: f64 = fx / (if dfx > 1e-6 { dfx } else { 1e-6 })
        let x1: f64 = x - step
        x_next = if x1 > 0.0 { x1 } else { 0.0 }
        let astep: f64 = ffi.fabs_f64(step)
        let conv: bool = astep <= (1e-5 * x_next)
        let i1: i32 = i + 1
        let lt_lim: bool = i1 < 5
        if !(lt_lim && !conv) {
            break
        }
        i = i1
        x = x_next
    }
    return x_next * d
}

// Fresnel moments (v4 util/scattering.cpp). Form powers first; a Horner
// rearrangement changes the cancellation in the eta >= 1 second moment.
pub fn fresnel_moment1(eta: f64) -> f64 {
    let e2: f64 = eta * eta
    let e3: f64 = e2 * eta
    let e4: f64 = e3 * eta
    let e5: f64 = e4 * eta
    if !(eta < 1.0) {
        let hi1: f64 = -4.61686 + (11.1136 * eta)
        let hi2: f64 = hi1 + (-10.4646 * e2)
        let hi3: f64 = hi2 + (5.11455 * e3)
        let hi4: f64 = hi3 + (-1.27198 * e4)
        return hi4 + (0.12746 * e5)
    }
    let lo1: f64 = 0.45966 + (-1.73965 * eta)
    let pre: f64 = lo1 + (3.37668 * e2)
    let third: f64 = pre + (-3.904945 * e3)
    let a: f64 = 2.49277 * e4
    let b: f64 = 0.68441 * e5
    let aw: f64 = a
    let bw: f64 = b
    return (third + aw) - bw
}

pub fn fresnel_moment2(eta: f64) -> f64 {
    let e2: f64 = eta * eta
    let e3: f64 = e2 * eta
    let e4: f64 = e3 * eta
    let e5: f64 = e4 * eta
    if eta < 1.0 {
        let lo1: f64 = 0.27614 + (-0.8735 * eta)
        let lo2: f64 = lo1 + (1.12077 * e2)
        let lo3: f64 = lo2 + (-0.65095 * e3)
        let lo4: f64 = lo3 + (0.07883 * e4)
        return lo4 + (0.0486 * e5)
    }
    let r: f64 = 1.0 / eta
    let r2: f64 = r * r
    let hi1: f64 = -547.033 + (45.3087 * (r2 * r))
    let hi2: f64 = hi1 + (-218.725 * r2)
    let hi3: f64 = hi2 + (458.843 * r)
    let hi4: f64 = hi3 + (404.557 * eta)
    let hi5: f64 = hi4 + (-189.519 * e2)
    let hi6: f64 = hi5 + (54.9327 * e3)
    let hi7: f64 = hi6 + (-9.00603 * e4)
    return hi7 + (0.63942 * e5)
}

fn catmull_rom_weights(nodes: usize, size: i32, x: f64, out_offset: usize, out_weights: usize) -> i32 {
    let sz_ok: bool = size >= 2
    if !(sz_ok && (nodes != 0)) {
        return 0
    }
    let n_first: f64 = mem.load_f64(nodes)
    let n_last: f64 = mem.load_f64(nodes + (size - 1) as i64 as usize * 8)
    let ge_lo: bool = x >= n_first
    if !(ge_lo && (x <= n_last)) {
        return 0
    }
    let idx: i32 = float_bits.find_interval_f32(nodes, size, x)
    mem.store_i32(out_offset, idx - 1)
    let idx64: i64 = idx as i64
    let idx1_64: i64 = idx64 + 1
    let x0: f64 = mem.load_f64(nodes + idx64 as usize * 8)
    let x1: f64 = mem.load_f64(nodes + idx1_64 as usize * 8)
    let dx: f64 = x1 - x0
    let t: f64 = (x - x0) / dx
    let t2: f64 = t * t
    let t3: f64 = t2 * t
    let t3_2: f64 = 2.0 * t3
    let t2_3: f64 = 3.0 * t2
    let w1_0: f64 = (t3_2 - t2_3) + 1.0
    let w2_0: f64 = t2_3 - t3_2
    let w0_base: f64 = (t3 - (2.0 * t2)) + t
    var w0_f: f64 = 0.0
    var w1_1: f64 = 0.0
    var w2_1: f64 = 0.0
    if idx > 0 {
        let xm1: f64 = mem.load_f64(nodes + (idx64 - 1) as usize * 8)
        let x1mxm1: f64 = x1 - xm1
        let w0_i: f64 = (w0_base * dx) / x1mxm1
        let nw0_i: f64 = -w0_i
        let w2_li: f64 = w2_0 + w0_i
        w0_f = nw0_i
        w1_1 = w1_0
        w2_1 = w2_li
    } else {
        let w1_le: f64 = w1_0 - w0_base
        let w2_le: f64 = w2_0 + w0_base
        w0_f = 0.0
        w1_1 = w1_le
        w2_1 = w2_le
    }
    let w3_base: f64 = t3 - t2
    let ip2: i32 = idx + 2
    var w1_f: f64 = 0.0
    var w2_f: f64 = 0.0
    var w3_f: f64 = 0.0
    if ip2 < size {
        let xp2: f64 = mem.load_f64(nodes + ip2 as i64 as usize * 8)
        let xp2mx0: f64 = xp2 - x0
        let w3_i: f64 = (w3_base * dx) / xp2mx0
        let w1_ri: f64 = w1_1 - w3_i
        w1_f = w1_ri
        w2_f = w2_1
        w3_f = w3_i
    } else {
        let w1_re: f64 = w1_1 - w3_base
        let w2_re: f64 = w2_1 + w3_base
        w1_f = w1_re
        w2_f = w2_re
        w3_f = 0.0
    }
    mem.store_f64(out_weights, w0_f)
    mem.store_f64(out_weights + 8, w1_f)
    mem.store_f64(out_weights + 16, w2_f)
    mem.store_f64(out_weights + 24, w3_f)
    return 1
}

pub fn integrate_catmull_rom(nodes: usize, f: usize, size: i32, cdf: usize) -> f64 {
    if !(size >= 2) {
        return 0.0
    }
    mem.store_f64(cdf, 0.0)
    let nm1: i32 = size - 1
    var i: i32 = 0
    var sum: f64 = 0.0
    while !(i >= nm1) {
        let i64_value: i64 = i as i64
        let i1_64: i64 = i64_value + 1
        let x0f: f64 = mem.load_f64(nodes + i64_value as usize * 8)
        let x1f: f64 = mem.load_f64(nodes + i1_64 as usize * 8)
        let f0f: f64 = mem.load_f64(f + i64_value as usize * 8)
        let f1f: f64 = mem.load_f64(f + i1_64 as usize * 8)
        let w: f64 = x1f - x0f
        let df: f64 = f1f - f0f
        var d0: f64 = 0.0
        if i > 0 {
            let im1_64: i64 = i64_value - 1
            let xm1f: f64 = mem.load_f64(nodes + im1_64 as usize * 8)
            let fm1f: f64 = mem.load_f64(f + im1_64 as usize * 8)
            let d0_num: f64 = w * (f1f - fm1f)
            let d0_i: f64 = d0_num / (x1f - xm1f)
            d0 = d0_i
        } else {
            d0 = df
        }
        let ip2: i32 = i + 2
        var d1: f64 = 0.0
        if ip2 < size {
            let ip2_64: i64 = ip2 as i64
            let xp2f: f64 = mem.load_f64(nodes + ip2_64 as usize * 8)
            let fp2f: f64 = mem.load_f64(f + ip2_64 as usize * 8)
            let d1_num: f64 = w * (fp2f - f0f)
            let d1_i: f64 = d1_num / (xp2f - x0f)
            d1 = d1_i
        } else {
            d1 = df
        }
        let favg: f64 = (f0f + f1f) * 0.5
        let sum_n: f64 = sum + (w * (favg + ((d0 - d1) / 12.0)))
        mem.store_f64(cdf + i1_64 as usize * 8, sum_n)
        let i1: i32 = i + 1
        i = i1
        sum = sum_n
    }
    return sum
}

pub fn invert_catmull_rom(nodes: usize, f: usize, size: i32, u: f64) -> f64 {
    if !(size >= 2) {
        return 0.0
    }
    let f_lo: f64 = mem.load_f64(f)
    let n_lo: f64 = mem.load_f64(nodes)
    if !(u > f_lo) {
        return n_lo
    }
    let nm1_64: i64 = (size - 1) as i64
    let f_hi: f64 = mem.load_f64(f + nm1_64 as usize * 8)
    let n_hi: f64 = mem.load_f64(nodes + nm1_64 as usize * 8)
    if !(u < f_hi) {
        return n_hi
    }
    let i: i32 = float_bits.find_interval_f32(f, size, u)
    let i64_value: i64 = i as i64
    let i1_64: i64 = i64_value + 1
    let x0: f64 = mem.load_f64(nodes + i64_value as usize * 8)
    let x1: f64 = mem.load_f64(nodes + i1_64 as usize * 8)
    let f0: f64 = mem.load_f64(f + i64_value as usize * 8)
    let f1: f64 = mem.load_f64(f + i1_64 as usize * 8)
    let w: f64 = x1 - x0
    let df: f64 = f1 - f0
    var d0: f64 = 0.0
    if i > 0 {
        let im1_64: i64 = i64_value - 1
        let xm1: f64 = mem.load_f64(nodes + im1_64 as usize * 8)
        let fm1: f64 = mem.load_f64(f + im1_64 as usize * 8)
        let d0_n: f64 = w * (f1 - fm1)
        let d0_i: f64 = d0_n / (x1 - xm1)
        d0 = d0_i
    } else {
        d0 = df
    }
    let ip2: i32 = i + 2
    var d1: f64 = 0.0
    if ip2 < size {
        let ip2_64: i64 = ip2 as i64
        let xp2: f64 = mem.load_f64(nodes + ip2_64 as usize * 8)
        let fp2: f64 = mem.load_f64(f + ip2_64 as usize * 8)
        let d1_n: f64 = w * (fp2 - f0)
        let d1_i: f64 = d1_n / (xp2 - x0)
        d1 = d1_i
    } else {
        d1 = df
    }
    let fx0: f64 = f0 - u
    let fx1: f64 = f1 - u
    let afx0: f64 = ffi.fabs_f64(fx0)
    if afx0 < 9.999999974752427e-07 {
        return x0
    }
    let afx1: f64 = ffi.fabs_f64(fx1)
    if afx1 < 9.999999974752427e-07 {
        return x1
    }
    let start_neg: bool = fx0 < 0.0
    let nfx0: f64 = -fx0
    let t_init: f64 = nfx0 / (fx1 - fx0)
    var iter: i32 = 0
    var a: f64 = 0.0
    var b: f64 = 1.0
    var tm_in: f64 = t_init
    var t: f64 = 0.0
    loop {
        let in_l: bool = a < tm_in
        let in_br: bool = in_l && (tm_in < b)
        t = if in_br { tm_in } else { 0.5 * (a + b) }
        let t2: f64 = t * t
        let t3: f64 = t2 * t
        let t3_2: f64 = 2.0 * t3
        let t2_3: f64 = 3.0 * t2
        let h10: f64 = t2_3 - t3_2
        let h00: f64 = 1.0 - h10
        let h01: f64 = (t3 - (2.0 * t2)) + t
        let h11: f64 = t3 - t2
        let fv0: f64 = h00 * f0
        let fv1: f64 = fv0 + (h10 * f1)
        let fv2: f64 = fv1 + (h01 * d0)
        let val: f64 = (fv2 + (h11 * d1)) - u
        let t2_6: f64 = 6.0 * t2
        let t_6: f64 = 6.0 * t
        let dh0: f64 = t2_6 - t_6
        let dh01: f64 = (t2_3 - (4.0 * t)) + 1.0
        let dh11: f64 = t2_3 - (2.0 * t)
        let dv0_a: f64 = dh0 * f0
        let dv0: f64 = dv0_a + ((t_6 - t2_6) * f1)
        let dv1: f64 = dv0 + (dh01 * d0)
        let fhat: f64 = dv1 + (dh11 * d1)
        let same_s: bool = start_neg == (val < 0.0)
        let a_n: f64 = if same_s { t } else { a }
        let b_n: f64 = if same_s { b } else { t }
        let bw: f64 = b_n - a_n
        let aval: f64 = ffi.fabs_f64(val)
        let conv_x: bool = bw < 9.999999974752427e-07
        let conv_f: bool = aval < 9.999999974752427e-07
        let iter1: i32 = iter + 1
        let hit_lim: bool = iter1 >= 64
        if (conv_x || conv_f) || hit_lim {
            break
        }
        let tm_next: f64 = t - (val / fhat)
        iter = iter1
        a = a_n
        b = b_n
        tm_in = tm_next
    }
    return x0 + (t * w)
}

// Helper: interpolate 2D row-major array[off + k, idx] with 4 Catmull-Rom weights (skipping w[k]==0 for bounds safety)
fn cr2d_interp(arr: usize, n2: i32, off: i32, w: usize, idx: i32) -> f64 {
    let n2_64: i64 = n2 as i64
    let idx64: i64 = idx as i64
    let w0: f64 = mem.load_f64(w)
    let w1: f64 = mem.load_f64(w + 8)
    let w2: f64 = mem.load_f64(w + 16)
    let w3: f64 = mem.load_f64(w + 24)
    var acc0: f64 = 0.0
    if w0 < 0.0 || w0 > 0.0 {
        let v0: f64 = mem.load_f64(arr + ((off as i64 * n2_64) + idx64) as usize * 8)
        let a0: f64 = v0 * w0
        acc0 = a0
    } else {
        acc0 = 0.0
    }
    var acc1: f64 = 0.0
    if w1 < 0.0 || w1 > 0.0 {
        let v1: f64 = mem.load_f64(arr + (((off + 1) as i64 * n2_64) + idx64) as usize * 8)
        let a1: f64 = acc0 + (v1 * w1)
        acc1 = a1
    } else {
        acc1 = acc0
    }
    var acc2: f64 = 0.0
    if w2 < 0.0 || w2 > 0.0 {
        let v2: f64 = mem.load_f64(arr + (((off + 2) as i64 * n2_64) + idx64) as usize * 8)
        let a2: f64 = acc1 + (v2 * w2)
        acc2 = a2
    } else {
        acc2 = acc1
    }
    var acc3: f64 = 0.0
    if !(w3 < 0.0 || w3 > 0.0) {
        acc3 = acc2
        return acc3
    }
    let v3: f64 = mem.load_f64(arr + (((off + 3) as i64 * n2_64) + idx64) as usize * 8)
    let a3: f64 = acc2 + (v3 * w3)
    acc3 = a3
    return acc3
}

pub fn sample_catmull_rom_2d(nodes1: usize, n1: i32, nodes2: usize, n2: i32, values: usize, cdf: usize, alpha: f64, u_in: f64, out_fval: usize, out_pdf: usize) -> f64 {
    let off_a: usize = mem.stack(4, 4)
    let w_a: usize = mem.stack(32, 16)
    let ok_w: i32 = catmull_rom_weights(nodes1, n1, alpha, off_a, w_a)
    let w_good: bool = ok_w != 0
    if w_good && (n2 >= 2) {
        let off: i32 = mem.load_i32(off_a)
        let maximum: f64 = cr2d_interp(cdf, n2, off, w_a, n2 - 1)
        if maximum > 0.0 {
            let u_sc: f64 = u_in * maximum
            let n2m2: i32 = n2 - 2
            var bs_sz: i32 = n2m2
            var bs_first: i32 = 1
            while bs_sz > 0 {
                let bs_half: i32 = (bs_sz as u32 >> 1 as u32) as i32
                let bs_mid: i32 = bs_first + bs_half
                let cdf_mid: f64 = cr2d_interp(cdf, n2, off, w_a, bs_mid)
                let le: bool = cdf_mid <= u_sc
                let mid1: i32 = bs_mid + 1
                let rem1: i32 = (bs_sz - bs_half) - 1
                let bs_first_n: i32 = if le { mid1 } else { bs_first }
                let bs_sz_n: i32 = if le { rem1 } else { bs_half }
                bs_sz = bs_sz_n
                bs_first = bs_first_n
            }
            let fm1: i32 = bs_first - 1
            let c0: i32 = if fm1 < 0 { 0 } else { fm1 }
            let idx: i32 = if c0 > n2m2 { n2m2 } else { c0 }
            let idx1: i32 = idx + 1
            let f0: f64 = cr2d_interp(values, n2, off, w_a, idx)
            let f1: f64 = cr2d_interp(values, n2, off, w_a, idx1)
            let idx64: i64 = idx as i64
            let idx1_64: i64 = idx64 + 1
            let x0: f64 = mem.load_f64(nodes2 + idx64 as usize * 8)
            let x1: f64 = mem.load_f64(nodes2 + idx1_64 as usize * 8)
            let width: f64 = x1 - x0
            let df: f64 = f1 - f0
            let cdf_i: f64 = cr2d_interp(cdf, n2, off, w_a, idx)
            let u_seg: f64 = (u_sc - cdf_i) / width
            var d0: f64 = 0.0
            if idx > 0 {
                let im1: i32 = idx - 1
                let fm1_v: f64 = cr2d_interp(values, n2, off, w_a, im1)
                let xm1: f64 = mem.load_f64(nodes2 + im1 as i64 as usize * 8)
                let d0_n: f64 = width * (f1 - fm1_v)
                let d0_i: f64 = d0_n / (x1 - xm1)
                d0 = d0_i
            } else {
                d0 = df
            }
            let ip2: i32 = idx + 2
            var d1: f64 = 0.0
            if ip2 < n2 {
                let fp2_v: f64 = cr2d_interp(values, n2, off, w_a, ip2)
                let xp2: f64 = mem.load_f64(nodes2 + ip2 as i64 as usize * 8)
                let d1_n: f64 = width * (fp2_v - f0)
                let d1_i: f64 = d1_n / (xp2 - x0)
                d1 = d1_i
            } else {
                d1 = df
            }
            let m2d0_md1: f64 = (-2.0 * d0) - d1
            let d0_p_d1: f64 = d0 + d1
            let c2: f64 = 0.5 * d0
            let c3: f64 = ((0.3333333432674408 * m2d0_md1) + f1) - f0
            let c4_a: f64 = 0.25 * d0_p_d1
            let c4: f64 = c4_a + (-0.5 * df)
            let p2: f64 = m2d0_md1 + (3.0 * df)
            let p3: f64 = d0_p_d1 + (-2.0 * df)
            let fx0: f64 = -u_seg
            let F1: f64 = ((c4 + c3) + c2) + f0
            let f_at_one: f64 = ((p3 + p2) + d0) + f0
            let fx1: f64 = F1 - u_seg
            let absfx0: f64 = ffi.fabs_f64(fx0)
            var t_fin: f64 = 0.0
            var fhat_fin: f64 = 0.0
            if absfx0 < 9.999999974752427e-07 {
                t_fin = 0.0
                fhat_fin = f_at_one
            } else {
                let absfx1: f64 = ffi.fabs_f64(fx1)
                if absfx1 < 9.999999974752427e-07 {
                    t_fin = 1.0
                    fhat_fin = f_at_one
                } else {
                    let start_neg: bool = fx0 < 0.0
                    let t_init: f64 = u_seg / (fx1 - fx0)
                    var iter: i32 = 0
                    var a: f64 = 0.0
                    var b: f64 = 1.0
                    var tm_in: f64 = t_init
                    loop {
                        let in_l: bool = a < tm_in
                        let in_br: bool = in_l && (tm_in < b)
                        let t: f64 = if in_br { tm_in } else { 0.5 * (a + b) }
                        let F_3: f64 = ffi.fma_f64(c4, t, c3)
                        let F_2: f64 = ffi.fma_f64(F_3, t, c2)
                        let F_1: f64 = ffi.fma_f64(F_2, t, f0)
                        let Fhat: f64 = ffi.fma_f64(F_1, t, 0.0)
                        let val: f64 = Fhat - u_seg
                        let f_2: f64 = ffi.fma_f64(p3, t, p2)
                        let f_1: f64 = ffi.fma_f64(f_2, t, d0)
                        let fhat_l: f64 = ffi.fma_f64(f_1, t, f0)
                        let same_s: bool = start_neg == (val < 0.0)
                        let a_n: f64 = if same_s { t } else { a }
                        let b_n: f64 = if same_s { b } else { t }
                        let bw: f64 = b_n - a_n
                        let aval: f64 = ffi.fabs_f64(val)
                        let conv_x: bool = bw < 9.999999974752427e-07
                        let conv_f: bool = aval < 9.999999974752427e-07
                        let iter1: i32 = iter + 1
                        let hit_lim: bool = iter1 >= 64
                        if (conv_x || conv_f) || hit_lim {
                            t_fin = t
                            fhat_fin = fhat_l
                            break
                        }
                        let tm_next: f64 = t - (val / fhat_l)
                        iter = iter1
                        a = a_n
                        b = b_n
                        tm_in = tm_next
                    }
                }
            }
            if out_fval != 0 {
                mem.store_f64(out_fval, fhat_fin)
            }
            if out_pdf == 0 {
                return x0 + (width * t_fin)
            }
            mem.store_f64(out_pdf, fhat_fin / maximum)
            return x0 + (width * t_fin)
        }
    }
    if out_fval != 0 {
        mem.store_f64(out_fval, 0.0)
    }
    if out_pdf == 0 {
        return 0.0
    }
    mem.store_f64(out_pdf, 0.0)
    return 0.0
}

fn bss_beam_diffusion_ms_fast(sigma_s: f64, sigma_a: f64, g: f64, f1: f64, f2: f64, cPhi: f64, cE: f64, r: f64, exp_samps: usize) -> f64 {
    let sp_s: f64 = sigma_s * (1.0 - g)
    let sp_t: f64 = sigma_a + sp_s
    if !(sp_t > 0.0) {
        return 0.0
    }
    let rhop: f64 = sp_s / sp_t
    if !((rhop * rhop) > 0.0) {
        return 0.0
    }
    let dg_num: f64 = (2.0 * sigma_a) + sp_s
    let dg: f64 = dg_num / ((3.0 * sp_t) * sp_t)
    let st_arg: f64 = ffi.maxnum_f64(sigma_a / dg, 0.0)
    let sig_tr: f64 = ffi.sqrt_f64(st_arg)
    let ze_n0: f64 = (3.0 * f2) + 1.0
    let ze_n1: f64 = (-2.0 * dg) * ze_n0
    let ze2: f64 = 2.0 * (ze_n1 / ((-2.0 * f1) + 1.0))
    let r2: f64 = r * r
    let inv_4pi_dg: f64 = 0.07957747154594767 / dg
    let neg_sig_tr: f64 = -sig_tr
    let neg_2spt: f64 = -2.0 * sp_t
    var k: i32 = 0
    var ed: f64 = 0.0
    var ed_n: f64 = 0.0
    loop {
        let es: f64 = mem.load_f64(exp_samps + k as i64 as usize * 8)
        let zr: f64 = es / sp_t
        let zv: f64 = -zr + ze2
        let dr2: f64 = (zr * zr) + r2
        let dv2: f64 = (zv * zv) + r2
        let dr: f64 = ffi.sqrt_f64(dr2)
        let dv: f64 = ffi.sqrt_f64(dv2)
        let ar: f64 = neg_sig_tr * dr
        let av: f64 = neg_sig_tr * dv
        let er: f64 = spectrum.fast_exp(ar)
        let ev: f64 = spectrum.fast_exp(av)
        let er_dr: f64 = er / dr
        let phiD: f64 = inv_4pi_dg * (er_dr - (ev / dv))
        let tr_r1: f64 = (sig_tr * dr) + 1.0
        let tr_v1: f64 = (sig_tr * dv) + 1.0
        let dr3: f64 = (dr * dr) * dr
        let dv3: f64 = (dv * dv) * dv
        let er_term: f64 = ((zr * tr_r1) * er) / dr3
        let EDn: f64 = 0.07957747154594767 * (er_term - (((zv * tr_v1) * ev) / dv3))
        let E0: f64 = phiD * cPhi
        let E: f64 = (EDn * cE) + E0
        let ek: f64 = spectrum.fast_exp(neg_2spt * (dr + zr))
        ed_n = ((((1.0 as f32 - ek as f32) as f64 * rhop) * rhop) * E) + ed
        let k1: i32 = k + 1
        if !(k1 < 100) {
            break
        }
        k = k1
        ed = ed_n
    }
    return ed_n / 100.0
}

fn bss_beam_diffusion_ss_fast(sigma_s: f64, sigma_a: f64, g: f64, eta: f64, r: f64, exp_samps: usize) -> f64 {
    let st: f64 = sigma_a + sigma_s
    if !(st > 0.0) {
        return 0.0
    }
    let rho: f64 = sigma_s / st
    if !(rho > 0.0) {
        return 0.0
    }
    let e2m1: f64 = ffi.maxnum_f64((eta * eta) - 1.0, 0.0)
    let se2m1: f64 = ffi.sqrt_f64(e2m1)
    let tcrit: f64 = r * se2m1
    let r2: f64 = r * r
    let neg_st: f64 = -st
    var k: i32 = 0
    var ess: f64 = 0.0
    var ess_n: f64 = 0.0
    loop {
        let es: f64 = mem.load_f64(exp_samps + k as i64 as usize * 8)
        let ti: f64 = tcrit + (es / st)
        let d: f64 = ffi.sqrt_f64((ti * ti) + r2)
        let cos_o: f64 = ti / d
        let ncos_o: f64 = -cos_o
        let ex: f64 = spectrum.fast_exp(neg_st * (d + tcrit))
        let hg: f64 = scattering.hg_p(cos_o, g)
        let fr: f64 = scattering.fresnel_dielectric(ncos_o, eta)
        let omfr: f64 = 1.0 - fr
        let acos_o: f64 = ffi.fabs_f64(cos_o)
        let c0: f64 = rho * ex
        ess_n = ((((c0 / (d * d)) * hg) * omfr) * acos_o) + ess
        let k1: i32 = k + 1
        if !(k1 < 100) {
            break
        }
        k = k1
        ess = ess_n
    }
    return ess_n / 100.0
}

pub fn beam_diffusion_ms(sigma_s: f64, sigma_a: f64, g: f64, eta: f64, r: f64) -> f64 {
    let exp_samps: usize = mem.stack(800, 8)
    var k: i32 = 0
    loop {
        let l: f64 = ffi.lml_log(1.0 - ((k as f64 + 0.5) as f32 / 100.0 as f32) as f64)
        let nl: f64 = -l
        mem.store_f64(exp_samps + k as i64 as usize * 8, nl)
        let k1: i32 = k + 1
        if !(k1 < 100) {
            break
        }
        k = k1
    }
    let f1: f64 = fresnel_moment1(eta)
    let f2: f64 = fresnel_moment2(eta)
    let cPhi: f64 = 0.25 * ((-2.0 * f1) + 1.0)
    let v: f64 = bss_beam_diffusion_ms_fast(sigma_s, sigma_a, g, f1, f2, cPhi, 0.5 * ((-3.0 * f2) + 1.0), r, exp_samps)
    return v
}

pub fn beam_diffusion_ss(sigma_s: f64, sigma_a: f64, g: f64, eta: f64, r: f64) -> f64 {
    let exp_samps: usize = mem.stack(800, 8)
    var k: i32 = 0
    loop {
        let l: f64 = ffi.lml_log(1.0 - ((k as f64 + 0.5) as f32 / 100.0 as f32) as f64)
        let nl: f64 = -l
        mem.store_f64(exp_samps + k as i64 as usize * 8, nl)
        let k1: i32 = k + 1
        if !(k1 < 100) {
            break
        }
        k = k1
    }
    let v: f64 = bss_beam_diffusion_ss_fast(sigma_s, sigma_a, g, eta, r, exp_samps)
    return v
}

fn compute_beam_diffusion_bssrdf(g_in: f64, eta_in: f64, tbl: usize) {
    let exp_samps: usize = mem.stack(800, 8)
    if tbl == 0 {
        return
    }
    let rho_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_SAMPLES
    let rad_arr: usize = tbl + layout.BSSRDF_TABLE_RADIUS_SAMPLES
    let prof_arr: usize = tbl + layout.BSSRDF_TABLE_PROFILE
    let reff_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_EFF
    let cdf_arr: usize = tbl + layout.BSSRDF_TABLE_PROFILE_CDF
    mem.store_f64(tbl + layout.BSSRDF_TABLE_G, g_in)
    mem.store_f64(tbl + layout.BSSRDF_TABLE_ETA, eta_in)
    mem.store_i32(tbl + layout.BSSRDF_TABLE_N_RHO, 100)
    mem.store_i32(tbl + layout.BSSRDF_TABLE_N_RADIUS, 64)
    mem.store_f64(rad_arr, 0.0)
    mem.store_f64(rad_arr + 8, 0.0025)
    var rj: i32 = 2
    var rprev: f64 = 0.0025
    var ri: i32 = 0
    loop {
        let rcur: f64 = rprev * 1.2
        mem.store_f64(rad_arr + rj as i64 as usize * 8, rcur)
        let rj1: i32 = rj + 1
        if !(rj1 < 64) {
            ri = 0
            break
        }
        rj = rj1
        rprev = rcur
    }
    var ek: i32 = 0
    loop {
        let ev: f64 = spectrum.fast_exp((-8.0 * ri as f64) / 99.0)
        let om_ev: f32 = 1.0 as f32 - ev as f32
        let exp8: f64 = spectrum.fast_exp(-8.0)
        mem.store_f64(rho_arr + ri as i64 as usize * 8, (om_ev / (1.0 as f32 - exp8 as f32)) as f64)
        let ri1: i32 = ri + 1
        if ri1 < 100 {
            ri = ri1
            continue
        }
        ek = 0
        break
    }
    loop {
        let el: f64 = ffi.lml_log(1.0 - ((ek as f64 + 0.5) as f32 / 100.0 as f32) as f64)
        let enl: f64 = -el
        mem.store_f64(exp_samps + ek as i64 as usize * 8, enl)
        let ek1: i32 = ek + 1
        if !(ek1 < 100) {
            break
        }
        ek = ek1
    }
    let f1: f64 = fresnel_moment1(eta_in)
    let f2: f64 = fresnel_moment2(eta_in)
    let cPhi: f64 = 0.25 * ((-2.0 * f1) + 1.0)
    let cE: f64 = 0.5 * ((-3.0 * f2) + 1.0)
    var oi: i32 = 0
    loop {
        let oi64: i64 = oi as i64
        let rhof_i: f64 = mem.load_f64(rho_arr + oi64 as usize * 8)
        let sa_i: f64 = 1.0 - rhof_i
        let row_off: i64 = oi64 * 64
        let prof_row: usize = prof_arr + row_off as usize * 8
        let cdf_row: usize = cdf_arr + row_off as usize * 8
        mem.store_f64(prof_row, 0.0)
        var oj: i32 = 1
        loop {
            let oj64: i64 = oj as i64
            let rf_j: f64 = mem.load_f64(rad_arr + oj64 as usize * 8)
            let ss_v: f64 = bss_beam_diffusion_ss_fast(rhof_i, sa_i, g_in, eta_in, rf_j, exp_samps)
            let ms_v: f64 = bss_beam_diffusion_ms_fast(rhof_i, sa_i, g_in, f1, f2, cPhi, cE, rf_j, exp_samps)
            let sum_sm: f64 = ss_v + ms_v
            let pv_d: f64 = (6.283185307179586 * rf_j) * sum_sm
            mem.store_f64(prof_row + oj64 as usize * 8, pv_d)
            let oj1: i32 = oj + 1
            if !(oj1 < 64) {
                break
            }
            oj = oj1
        }
        let re_i: f64 = integrate_catmull_rom(rad_arr, prof_row, 64, cdf_row)
        mem.store_f64(reff_arr + oi64 as usize * 8, re_i)
        let oi1: i32 = oi + 1
        if !(oi1 < 100) {
            break
        }
        oi = oi1
    }
}

// Thread-safe unbounded lazy/cached pool of unique (g, eta) BSSRDFTables
// Computation runs outside the spinlock so distinct tables build in parallel.
pub fn bssrdf_table_get_or_create(g_raw: f64, eta_raw: f64) -> usize {
    let g: f64 = bss_clamp_nan(if g_raw == g_raw { g_raw } else { 0.0 }, -0.99, 0.99)
    let eta: f64 = bss_safe_eta(eta_raw)
    let head0: usize = mem.atomic_load_i64(data.bssrdf_head()) as usize
    var fnode: usize = head0
    var exit_fast_loop: i32 = 0
    var ftbl: usize = 0
    loop {
        if fnode == 0 {
            exit_fast_loop = 0
            break
        }
        ftbl = mem.load_usize(fnode + layout.BSSRDF_TABLE_NODE_TBL)
        let fg: f64 = mem.load_f64(ftbl + layout.BSSRDF_TABLE_G)
        let fe: f64 = mem.load_f64(ftbl + layout.BSSRDF_TABLE_ETA)
        let dg: f64 = fg - g
        let de: f64 = fe - eta
        let adg: f64 = ffi.fabs_f64(dg)
        let ade: f64 = ffi.fabs_f64(de)
        let mg: bool = adg <= 1e-05
        if mg && (ade <= 1e-5) {
            exit_fast_loop = 1
            break
        }
        let fnext: usize = mem.load_usize(fnode)
        fnode = fnext
    }
    if exit_fast_loop != 0 {
        return ftbl
    }
    let ntbl: usize = ffi.lml_alloc_zero(layout.BSSRDF_TABLE_SIZE as i64)
    if ntbl == 0 {
        return 0
    }
    let nnode: usize = ffi.lml_alloc_zero(16)
    if nnode == 0 {
        ffi.lml_free(ntbl)
        return 0
    }
    compute_beam_diffusion_bssrdf(g, eta, ntbl)
    loop {
        let cmpx: rec.I32FlagResult = vec.exchange_i32(data.bssrdf_table_lock(), 0, 1)
        if cmpx.flag {
            break
        }
        ffi.lml_thread_yield()
    }
    let head_lk: usize = mem.load_usize(data.bssrdf_head())
    var lnode: usize = head_lk
    var exit_lk_loop: i32 = 0
    var ltbl: usize = 0
    loop {
        if lnode == head0 {
            exit_lk_loop = 0
            break
        }
        ltbl = mem.load_usize(lnode + layout.BSSRDF_TABLE_NODE_TBL)
        let lg: f64 = mem.load_f64(ltbl + layout.BSSRDF_TABLE_G)
        let le: f64 = mem.load_f64(ltbl + layout.BSSRDF_TABLE_ETA)
        let ldg: f64 = lg - g
        let lde: f64 = le - eta
        let ladg: f64 = ffi.fabs_f64(ldg)
        let lade: f64 = ffi.fabs_f64(lde)
        let lmg: bool = ladg <= 1e-05
        if lmg && (lade <= 1e-5) {
            exit_lk_loop = 1
            break
        }
        let lnext: usize = mem.load_usize(lnode)
        lnode = lnext
    }
    if exit_lk_loop != 0 {
        mem.atomic_store_i32(data.bssrdf_table_lock(), 0)
        ffi.lml_free(nnode)
        ffi.lml_free(ntbl)
        return ltbl
    }
    mem.store_usize(nnode, head_lk)
    mem.store_usize(nnode + layout.BSSRDF_TABLE_NODE_TBL, ntbl)
    mem.atomic_store_i64(data.bssrdf_head(), nnode as i64)
    mem.atomic_store_i32(data.bssrdf_table_lock(), 0)
    return ntbl
}

// Evaluate Catmull-Rom interpolated effective albedo rhoEff(rho) from table
pub fn tabulated_bssrdf_eval_rho_eff(tbl: usize, rho: f64) -> f64 {
    let off_a: usize = mem.stack(4, 4)
    let w_a: usize = mem.stack(32, 16)
    if tbl == 0 {
        return 0.0
    }
    let rho_cl: f64 = bss_clamp_nan(rho, 0.0, 1.0)
    let reff_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_EFF
    let ok_value: i32 = catmull_rom_weights(tbl + layout.BSSRDF_TABLE_RHO_SAMPLES, 100, rho_cl, off_a, w_a)
    if ok_value == 0 {
        return 0.0
    }
    let off: i32 = mem.load_i32(off_a)
    var j: i32 = 0
    var sum: f64 = 0.0
    var sum_n: f64 = 0.0
    loop {
        let wj: f64 = mem.load_f64(w_a + j as i64 as usize * 8)
        if wj < 0.0 || wj > 0.0 {
            let rv: f64 = mem.load_f64(reff_arr + (off + j) as i64 as usize * 8)
            let s1: f64 = sum + (rv * wj)
            sum_n = s1
        } else {
            sum_n = sum
        }
        let j1: i32 = j + 1
        if !(j1 < 4) {
            break
        }
        j = j1
        sum = sum_n
    }
    let cl: f64 = ffi.maxnum_f64(sum_n, 0.0)
    return cl
}

// Evaluate single-wavelength TabulatedBSSRDF::Sr(r) given precomputed rho spline offset & weights
fn bss_eval_sr_one(tbl: usize, rho_off: i32, rho_w: usize, sigma_t_i: f64, r: f64) -> f64 {
    let rad_off_a: usize = mem.stack(4, 4)
    let rad_w: usize = mem.stack(32, 16)
    let r_opt: f64 = r * sigma_t_i
    let ok_r: i32 = catmull_rom_weights(tbl + layout.BSSRDF_TABLE_RADIUS_SAMPLES, 64, r_opt, rad_off_a, rad_w)
    if ok_r == 0 {
        return 0.0
    }
    let rad_off: i32 = mem.load_i32(rad_off_a)
    let prof_arr: usize = tbl + layout.BSSRDF_TABLE_PROFILE
    var j: i32 = 0
    var sr_j: f64 = 0.0
    var sr_j_n: f64 = 0.0
    loop {
        let rwj: f64 = mem.load_f64(rho_w + j as i64 as usize * 8)
        if rwj < 0.0 || rwj > 0.0 {
            let row_ptr: usize = prof_arr + ((rho_off + j) as i64 * 64) as usize * 8
            var k: i32 = 0
            var row_acc: f64 = 0.0
            var row_acc_n: f64 = 0.0
            loop {
                let kw: f64 = mem.load_f64(rad_w + k as i64 as usize * 8)
                if kw < 0.0 || kw > 0.0 {
                    let pv: f64 = mem.load_f64(row_ptr + (rad_off + k) as i64 as usize * 8)
                    let ra1: f64 = row_acc + (pv * kw)
                    row_acc_n = ra1
                } else {
                    row_acc_n = row_acc
                }
                let k1: i32 = k + 1
                if !(k1 < 4) {
                    break
                }
                k = k1
                row_acc = row_acc_n
            }
            let sr_ja: f64 = sr_j + (rwj * row_acc_n)
            sr_j_n = sr_ja
        } else {
            sr_j_n = sr_j
        }
        let j1: i32 = j + 1
        if !(j1 < 4) {
            break
        }
        j = j1
        sr_j = sr_j_n
    }
    var sr_u: f64 = 0.0
    if r_opt < 0.0 || r_opt > 0.0 {
        let sr_div: f64 = sr_j_n / (6.283185307179586 * r_opt)
        sr_u = sr_div
    } else {
        sr_u = sr_j_n
    }
    let sr_pos: f64 = ffi.maxnum_f64(sr_u * (sigma_t_i * sigma_t_i), 0.0)
    return sr_pos
}

pub fn tabulated_bssrdf_sr(tbl: usize, sigma_t: rec.F64x4, rho: rec.F64x4, r: f64) -> rec.F64x4 {
    let rho_off_a: usize = mem.stack(4, 4)
    let rho_w: usize = mem.stack(32, 16)
    if tbl == 0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let rho_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_SAMPLES
    var i: i32 = 0
    var acc: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var acc_n: rec.F64x4 = rec.zero_f64x4()
    loop {
        let st_i: f64 = vec.at_f64x4(sigma_t, i as i32)
        let ok_rho: i32 = catmull_rom_weights(rho_arr, 100, vec.at_f64x4(rho, i as i32), rho_off_a, rho_w)
        if ok_rho != 0 {
            let rho_off: i32 = mem.load_i32(rho_off_a)
            let sr_i: f64 = bss_eval_sr_one(tbl, rho_off, rho_w, st_i, r)
            let acc1: rec.F64x4 = vec.replace_f64x4(acc, sr_i, i as i32)
            acc_n = acc1
        } else {
            acc_n = acc
        }
        let i1: i32 = i + 1
        if !(i1 < 4) {
            break
        }
        i = i1
        acc = acc_n
    }
    return acc_n
}

pub fn tabulated_bssrdf_pdf_sr(tbl: usize, sigma_t: rec.F64x4, rho: rec.F64x4, r: f64) -> rec.F64x4 {
    let rho_off_a: usize = mem.stack(4, 4)
    let rho_w: usize = mem.stack(32, 16)
    if tbl == 0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let rho_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_SAMPLES
    let reff_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_EFF
    var i: i32 = 0
    var acc: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var acc_n: rec.F64x4 = rec.zero_f64x4()
    loop {
        let st_i: f64 = vec.at_f64x4(sigma_t, i as i32)
        let ok_rho: i32 = catmull_rom_weights(rho_arr, 100, vec.at_f64x4(rho, i as i32), rho_off_a, rho_w)
        if ok_rho != 0 {
            let rho_off: i32 = mem.load_i32(rho_off_a)
            var j: i32 = 0
            var re_s: f64 = 0.0
            var re_n: f64 = 0.0
            loop {
                let wj: f64 = mem.load_f64(rho_w + j as i64 as usize * 8)
                if wj < 0.0 || wj > 0.0 {
                    let rev: f64 = mem.load_f64(reff_arr + (rho_off + j) as i64 as usize * 8)
                    let re1: f64 = re_s + (rev * wj)
                    re_n = re1
                } else {
                    re_n = re_s
                }
                let j1: i32 = j + 1
                if !(j1 < 4) {
                    break
                }
                j = j1
                re_s = re_n
            }
            if re_n > 0.0 {
                let sr_i: f64 = bss_eval_sr_one(tbl, rho_off, rho_w, st_i, r)
                let acc1: rec.F64x4 = vec.replace_f64x4(acc, sr_i / re_n, i as i32)
                acc_n = acc1
            } else {
                acc_n = acc
            }
        } else {
            acc_n = acc
        }
        let i1: i32 = i + 1
        if !(i1 < 4) {
            break
        }
        i = i1
        acc = acc_n
    }
    return acc_n
}

// Sample radial distance r from TabulatedBSSRDF::SampleSr(u) using hero wavelength (sigma_t0, rho0)
// Returns >= 0 on success, -1.0 on invalid/zero sigma_t0 or table
pub fn tabulated_bssrdf_sample_sr(tbl: usize, sigma_t0: f64, rho0: f64, u: f64) -> f64 {
    let null_t: bool = tbl == 0
    if null_t || !(sigma_t0 > 0.0) {
        return -1.0
    }
    let r_opt: f64 = sample_catmull_rom_2d(tbl + layout.BSSRDF_TABLE_RHO_SAMPLES, 100, tbl + layout.BSSRDF_TABLE_RADIUS_SAMPLES, 64, tbl + layout.BSSRDF_TABLE_PROFILE, tbl + layout.BSSRDF_TABLE_PROFILE_CDF, rho0, u, 0, 0)
    return r_opt / sigma_t0
}

// Exact pbrt-v4 SubsurfaceFromDiffuse (v4/src/pbrt/bssrdf.h:279-289)
pub fn subsurface_from_diffuse(tbl: usize, rho_eff: rec.F64x4, mfp: rec.F64x4, out_sa: usize, out_ss: usize) {
    if tbl == 0 {
        codec.write_f64x4(out_sa, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        codec.write_f64x4(out_ss, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        return
    }
    let rho_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_SAMPLES
    let reff_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_EFF
    var c: i32 = 0
    var sa_v: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var ss_v: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var sa_n: rec.F64x4 = rec.zero_f64x4()
    var ss_n: rec.F64x4 = rec.zero_f64x4()
    loop {
        let re_c: f64 = vec.at_f64x4(rho_eff, c as i32)
        let mfp_c: f64 = vec.at_f64x4(mfp, c as i32)
        if mfp_c > 0.0 {
            let rho_c: f64 = invert_catmull_rom(rho_arr, reff_arr, 100, re_c)
            let om_rho: f64 = 1.0 - rho_c
            let ss_c: f64 = rho_c / mfp_c
            let sa1: rec.F64x4 = vec.replace_f64x4(sa_v, om_rho / mfp_c, c as i32)
            let ss1: rec.F64x4 = vec.replace_f64x4(ss_v, ss_c, c as i32)
            sa_n = sa1
            ss_n = ss1
        } else {
            sa_n = sa_v
            ss_n = ss_v
        }
        let c1: i32 = c + 1
        if !(c1 < 4) {
            break
        }
        c = c1
        sa_v = sa_n
        ss_v = ss_n
    }
    codec.write_f64x4(out_sa, sa_n)
    codec.write_f64x4(out_ss, ss_n)
}

// Evaluate exact TabulatedBSSRDF parameters (table, sigma_t, rho, optional rhoEff) for SubsurfaceMaterial
// Mode 0 (f3 == 0): sigma_a/sigma_s directly (or preset * scale)
// Mode 1 (f3 == 1): reflectance/mfp via SubsurfaceFromDiffuse (InvertCatmullRom)
fn bss_eval_tabulated_params(mat: usize, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f, lams: rec.F64x4, out_sigma_t: usize, out_rho: usize, out_rho_eff: usize) -> usize {
    let sa_tmp: usize = mem.stack(32, 32)
    let ss_tmp: usize = mem.stack(32, 32)
    let mode: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_TEXTURE2)
    let eta_raw: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ETA)
    let g_raw: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_PARAM1)
    let bflags: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let tbl: usize = bssrdf_table_get_or_create(g_raw, eta_raw)
    if tbl == 0 {
        codec.write_f64x4(out_sigma_t, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        codec.write_f64x4(out_rho, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        if out_rho_eff == 0 {
            return 0
        }
        codec.write_f64x4(out_rho_eff, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        return 0
    }
    let has_b0_i: i32 = bflags & 1
    let has_b1_i: i32 = bflags & 2
    let has_b0: bool = has_b0_i != 0
    let has_b1: bool = has_b1_i != 0
    if mode == 1 {
        var rd_rm: rec.F64x4 = rec.zero_f64x4()
        if has_b0 {
            let rm_p0: rec.F64x4 = codec.read_f64x4(mat + layout.PBRT_MATERIAL_BAKED0)
            let rd_rm_bk: rec.F64x4 = spectrum.rgb_poly4_eval(rm_p0, lams)
            rd_rm = rd_rm_bk
        } else {
            let tex_r: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_TEXTURE0)
            let rm_c0: rec.Vec3f = codec.read_vec3f(mat + layout.PBRT_MATERIAL_RGB0)
            let refl_rgb: rec.Vec3f = materials.eval_texture_rgb_full(textures, tex_r, rm_c0, p, face_idx, uv, footprint, ns)
            let rd_rm_dy_space: usize = materials.material_rgb_space(mat, textures, tex_r, 0)
            let rd_rm_dy: rec.F64x4 = materials.albedo_in_space(rd_rm_dy_space, refl_rgb, lams)
            rd_rm = rd_rm_dy
        }
        var mfp_v: rec.F64x4 = rec.zero_f64x4()
        if has_b1 {
            let rm_p1: rec.F64x4 = codec.read_f64x4(mat + layout.PBRT_MATERIAL_BAKED1)
            let mfp_bk: rec.F64x4 = spectrum.rgb_poly4_eval(rm_p1, lams)
            mfp_v = mfp_bk
        } else {
            let rm_c1: rec.Vec3f = codec.read_vec3f(mat + layout.PBRT_MATERIAL_RGB1)
            let mfp_dy_space: usize = materials.material_rgb_space(mat, 0, -1, 1)
            let mfp_dy: rec.F64x4 = materials.unbounded_in_space(mfp_dy_space, rm_c1, lams)
            mfp_v = mfp_dy
        }
        let rd_cl: rec.F64x4 = bss_clamp_nan4(rd_rm, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
        let mfp_cl: rec.F64x4 = ffi.maxnum_v4f64(mfp_v, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        subsurface_from_diffuse(tbl, rd_cl, mfp_cl, sa_tmp, ss_tmp)
        let sa_r: rec.F64x4 = codec.read_f64x4(sa_tmp)
        let ss_r: rec.F64x4 = codec.read_f64x4(ss_tmp)
        let st_r: rec.F64x4 = vec.fadd_f64x4(sa_r, ss_r)
        let st_r_ok: rec.Flagx4 = vec.ogt_f64x4_to_flagx4(st_r, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        let st_r_s: rec.F64x4 = vec.select_f64x4(st_r_ok, st_r, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
        let rho_r1: rec.F64x4 = bss_clamp_nan4(vec.fdiv_f64x4(ss_r, st_r_s), rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
        let rho_r: rec.F64x4 = vec.select_f64x4(st_r_ok, rho_r1, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        let st_rf: rec.F64x4 = vec.select_f64x4(st_r_ok, st_r, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
        codec.write_f64x4(out_sigma_t, st_rf)
        codec.write_f64x4(out_rho, rho_r)
        if out_rho_eff == 0 {
            return tbl
        }
        codec.write_f64x4(out_rho_eff, rd_cl)
        return tbl
    }
    var sa_v: rec.F64x4 = rec.zero_f64x4()
    if has_b0 {
        let sg_p0: rec.F64x4 = codec.read_f64x4(mat + layout.PBRT_MATERIAL_BAKED0)
        let sa_bk: rec.F64x4 = spectrum.rgb_poly4_eval(sg_p0, lams)
        sa_v = sa_bk
    } else {
        let sg_c0: rec.Vec3f = codec.read_vec3f(mat + layout.PBRT_MATERIAL_RGB0)
        let sa_dy_space: usize = materials.material_rgb_space(mat, 0, -1, 0)
        let sa_dy: rec.F64x4 = materials.unbounded_in_space(sa_dy_space, sg_c0, lams)
        sa_v = sa_dy
    }
    var ss_v: rec.F64x4 = rec.zero_f64x4()
    if has_b1 {
        let sg_p1: rec.F64x4 = codec.read_f64x4(mat + layout.PBRT_MATERIAL_BAKED1)
        let ss_bk: rec.F64x4 = spectrum.rgb_poly4_eval(sg_p1, lams)
        ss_v = ss_bk
    } else {
        let sg_c1: rec.Vec3f = codec.read_vec3f(mat + layout.PBRT_MATERIAL_RGB1)
        let ss_dy_space: usize = materials.material_rgb_space(mat, 0, -1, 1)
        let ss_dy: rec.F64x4 = materials.unbounded_in_space(ss_dy_space, sg_c1, lams)
        ss_v = ss_dy
    }
    let sa_cl: rec.F64x4 = ffi.maxnum_v4f64(sa_v, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let ss_cl: rec.F64x4 = ffi.maxnum_v4f64(ss_v, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let st_s: rec.F64x4 = vec.fadd_f64x4(sa_cl, ss_cl)
    let st_ok0: rec.Flagx4 = vec.ogt_f64x4_to_flagx4(st_s, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let st_ok1: rec.Flagx4 = vec.olt_f64x4_to_flagx4(st_s, rec.F64x4 { x: mem.f64_from_bits(0x7ff0000000000000), y: mem.f64_from_bits(0x7ff0000000000000), z: mem.f64_from_bits(0x7ff0000000000000), w: mem.f64_from_bits(0x7ff0000000000000) })
    let st_ok: rec.Flagx4 = vec.and_flagx4(st_ok0, st_ok1)
    let st_safe: rec.F64x4 = vec.select_f64x4(st_ok, st_s, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    let rho_s1: rec.F64x4 = bss_clamp_nan4(vec.fdiv_f64x4(ss_cl, st_safe), rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    let rho_s: rec.F64x4 = vec.select_f64x4(st_ok, rho_s1, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let st_sf: rec.F64x4 = vec.select_f64x4(st_ok, st_s, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    codec.write_f64x4(out_sigma_t, st_sf)
    codec.write_f64x4(out_rho, rho_s)
    if out_rho_eff == 0 {
        return tbl
    }
    var rc: i32 = 0
    var re_v: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var re_v1: rec.F64x4 = rec.zero_f64x4()
    loop {
        let re_c: f64 = tabulated_bssrdf_eval_rho_eff(tbl, vec.at_f64x4(rho_s, rc as i32))
        re_v1 = vec.replace_f64x4(re_v, re_c, rc as i32)
        let rc1: i32 = rc + 1
        if !(rc1 < 4) {
            break
        }
        rc = rc1
        re_v = re_v1
    }
    codec.write_f64x4(out_rho_eff, re_v1)
    return tbl
}

// Build TrowbridgeReitz honoring mat.f12 (remaproughness)
fn bss_make_tr(ru: f64, rv: f64, remap: i32) -> rec.TrowbridgeReitz {
    let do_r: bool = (remap & 1) != 0
    let rau: f64 = scattering.tr_roughness_to_alpha(ru)
    let rav: f64 = scattering.tr_roughness_to_alpha(rv)
    let au0: f64 = if do_r { rau } else { ru }
    let av0: f64 = if do_r { rav } else { rv }
    let au1: f64 = bss_clamp_nan(au0, 0.0, 1.0)
    let av1: f64 = bss_clamp_nan(av0, 0.0, 1.0)
    let am: f64 = ffi.maxnum_f64(au1, av1)
    let rough: bool = am >= 0.001
    let au_c: f64 = bss_clamp_nan(au1, 0.0001, 1.0)
    let av_c: f64 = bss_clamp_nan(av1, 0.0001, 1.0)
    let au: f64 = if rough { au_c } else { au1 }
    let av: f64 = if rough { av_c } else { av1 }
    let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: au, alpha_y: 0.0 }
    let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, av)
    return t1
}

// Load pre-baked TR alpha from f16[0..1] when f17 bit 3 (8) is set, with dynamic fallback
fn bss_load_tr(mat: usize, bflags: i32, ru: f64, rv: f64, remap: i32) -> rec.TrowbridgeReitz {
    if !((bflags & 8) != 0) {
        let r: rec.TrowbridgeReitz = bss_make_tr(ru, rv, remap)
        return r
    }
    let ev: rec.F64x4 = codec.read_f64x4(mat + layout.PBRT_MATERIAL_BAKED3)
    let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: ev.x, alpha_y: 0.0 }
    let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, ev.y)
    return t1
}

fn splat4_b(v: f64) -> rec.F64x4 {
    let v0: rec.F64x4 = rec.F64x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(v0, rec.zero_f64x4())
    return v1
}

pub fn subsurface_f_tex(mat: usize, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, ns: rec.Vec3f, wo: rec.Vec3f, wi: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let st_a: usize = mem.stack(32, 32)
    let rho_a: usize = mem.stack(32, 32)
    let rd_a: usize = mem.stack(32, 32)
    if mat == 0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let woz: f64 = wo.z
    let wiz: f64 = wi.z
    if !((woz * wiz) > 0.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let ru: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ROUGHNESS_U)
    let rv: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ROUGHNESS_V)
    let eta_raw: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ETA)
    let eta: f64 = bss_safe_eta(eta_raw)
    let remap: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    bss_eval_tabulated_params(mat, textures, p, face_idx, uv, rec.zero_texture_diffs(), ns, lams, st_a, rho_a, rd_a)
    let Rd: rec.F64x4 = codec.read_f64x4(rd_a)
    let cwo: f64 = ffi.fabs_f64(woz)
    let cwi: f64 = ffi.fabs_f64(wiz)
    let Fo: f64 = scattering.fresnel_dielectric(cwo, eta)
    let Fi: f64 = scattering.fresnel_dielectric(cwi, eta)
    let fm1: f64 = fresnel_moment1(1.0 / eta)
    let c_norm: f64 = ffi.maxnum_f64(1.0 + (-2.0 * fm1), 0.0001)
    let to: f64 = 1.0 - Fo
    let vdf: rec.F64x4 = splat4_b(((to * (1.0 - Fi)) / c_norm) * 0.3183098861837907)
    let f_diff: rec.F64x4 = vec.fmul_f64x4(Rd, vdf)
    let bflags_f: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let tr: rec.TrowbridgeReitz = bss_load_tr(mat, bflags_f, ru, rv, remap)
    let am: f64 = ffi.maxnum_f64(tr.alpha_x, tr.alpha_y)
    if !(am >= 0.001) {
        return f_diff
    }
    let wx: f64 = wo.x
    let wy: f64 = wo.y
    let hx: f64 = wx + wi.x
    let hy: f64 = wy + wi.y
    let hz: f64 = woz + wiz
    let h2a: f64 = hx * hx
    let h2b: f64 = h2a + (hy * hy)
    let hl: f64 = ffi.sqrt_f64(h2b + (hz * hz))
    let hz_ok: bool = hl > 0.0
    let den_s: f64 = (4.0 * cwo) * cwi
    if !(hz_ok && (den_s > 0.0)) {
        return f_diff
    }
    let ihl: f64 = 1.0 / hl
    let sc_h: f64 = ihl * (if hz < 0.0 { -1.0 } else { 1.0 })
    let hxn: f64 = hx * sc_h
    let hyn: f64 = hy * sc_h
    let hzn: f64 = hz * sc_h
    let wm: rec.Vec3f = linalg_shims.vec3_make(hxn, hyn, hzn)
    let D: f64 = scattering.tr_d(tr, wm)
    let G: f64 = scattering.tr_g(tr, wo, wi)
    let dwm0: f64 = wx * hxn
    let dwm1: f64 = dwm0 + (wy * hyn)
    let adwm: f64 = ffi.fabs_f64(dwm1 + (woz * hzn))
    let F: f64 = scattering.fresnel_dielectric(adwm, eta)
    let vfs: rec.F64x4 = splat4_b(((D * G) * F) / den_s)
    return vec.fadd_f64x4(f_diff, vfs)
}

fn subsurface_f(mat: usize, wo: rec.Vec3f, wi: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let r: rec.F64x4 = subsurface_f_tex(mat, 0, rec.zero_vec3f(), -1, rec.zero_vec2f(), rec.zero_vec3f(), wo, wi, lams)
    return r
}

pub fn subsurface_pdf(mat: usize, wo: rec.Vec3f, wi: rec.Vec3f) -> f64 {
    if mat == 0 {
        return 0.0
    }
    let woz: f64 = wo.z
    let wiz: f64 = wi.z
    if !((woz * wiz) > 0.0) {
        return 0.0
    }
    let ru: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ROUGHNESS_U)
    let rv: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ROUGHNESS_V)
    let eta_raw: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ETA)
    let eta: f64 = bss_safe_eta(eta_raw)
    let remap: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let cwo: f64 = ffi.fabs_f64(woz)
    let cwi: f64 = ffi.fabs_f64(wiz)
    let p_spec: f64 = scattering.fresnel_dielectric(cwo, eta)
    let p_diff: f64 = 1.0 - p_spec
    let cos_pdf: f64 = sampling.cosine_hemisphere_pdf(cwi)
    let bflags_p: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let tr: rec.TrowbridgeReitz = bss_load_tr(mat, bflags_p, ru, rv, remap)
    let am: f64 = ffi.maxnum_f64(tr.alpha_x, tr.alpha_y)
    if !(am >= 0.001) {
        return p_diff * cos_pdf
    }
    let wx: f64 = wo.x
    let wy: f64 = wo.y
    let hx: f64 = wx + wi.x
    let hy: f64 = wy + wi.y
    let hz: f64 = woz + wiz
    let h2a: f64 = hx * hx
    let h2b: f64 = h2a + (hy * hy)
    let hl: f64 = ffi.sqrt_f64(h2b + (hz * hz))
    if !(hl > 0.0) {
        return p_diff * cos_pdf
    }
    let ihl: f64 = 1.0 / hl
    let sc_h: f64 = ihl * (if hz < 0.0 { -1.0 } else { 1.0 })
    let hxn: f64 = hx * sc_h
    let hyn: f64 = hy * sc_h
    let hzn: f64 = hz * sc_h
    let wm: rec.Vec3f = linalg_shims.vec3_make(hxn, hyn, hzn)
    let dwm: f64 = scattering.tr_d_wm(tr, wo, wm)
    let dot0: f64 = wx * hxn
    let dot1: f64 = dot0 + (wy * hyn)
    let adot: f64 = ffi.fabs_f64(dot1 + (woz * hzn))
    let d4: f64 = 4.0 * adot
    if !(d4 > 0.0) {
        return p_diff * cos_pdf
    }
    let t0: f64 = p_spec * (dwm / d4)
    return t0 + (p_diff * cos_pdf)
}

pub fn subsurface_sample_tex(mat: usize, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, ns: rec.Vec3f, wo: rec.Vec3f, uc: f64, u: rec.Vec2f, lams: rec.F64x4) -> rec.BSDFSample {
    if mat == 0 {
        return rec.zero_bsdfsample()
    }
    let woz: f64 = wo.z
    let cwo: f64 = ffi.fabs_f64(woz)
    let ru: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ROUGHNESS_U)
    let rv: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ROUGHNESS_V)
    let eta_raw: f64 = mem.load_f64(mat + layout.PBRT_MATERIAL_ETA)
    let eta: f64 = bss_safe_eta(eta_raw)
    let remap: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let F: f64 = scattering.fresnel_dielectric(cwo, eta)
    var wi_fin: rec.Vec3f = rec.zero_vec3f()
    if uc < F {
        let bflags_s: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_BAKED_FLAGS)
        let tr: rec.TrowbridgeReitz = bss_load_tr(mat, bflags_s, ru, rv, remap)
        let am: f64 = ffi.maxnum_f64(tr.alpha_x, tr.alpha_y)
        if !(am >= 0.001) {
            let cwo_ok: bool = cwo > 0.0
            if !(cwo_ok && (F > 0.0)) {
                return rec.zero_bsdfsample()
            }
            let nwx: f64 = -wo.x
            let wi_d: rec.Vec3f = linalg_shims.vec3_make(nwx, -wo.y, woz)
            let vfc_d: rec.F64x4 = splat4_b(F / cwo)
            let r0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), vfc_d)
            let r1: rec.BSDFSample = vec.with_bsdfsample_1(r0, wi_d)
            let r2: rec.BSDFSample = vec.with_bsdfsample_2(r1, F)
            let r3: rec.BSDFSample = vec.with_bsdfsample_3(r2, 5)
            let r4: rec.BSDFSample = vec.with_bsdfsample_4(r3, 1.0)
            return r4
        }
        let wm: rec.Vec3f = scattering.tr_sample_wm(tr, wo, u)
        let wi_r: rec.Vec3f = scattering.reflect(wo, wm)
        if !((woz * wi_r.z) > 0.0) {
            return rec.zero_bsdfsample()
        }
        wi_fin = wi_r
    } else {
        let wi_c0: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
        let neg_wo: bool = woz < 0.0
        let wcz: f64 = wi_c0.z
        let wi_c: rec.Vec3f = vec.with_vec3f_2(wi_c0, if neg_wo { -wcz } else { wcz })
        wi_fin = wi_c
    }
    let f_v: rec.F64x4 = subsurface_f_tex(mat, textures, p, face_idx, uv, ns, wo, wi_fin, lams)
    let pdf_v: f64 = subsurface_pdf(mat, wo, wi_fin)
    if !(pdf_v > 0.0) {
        return rec.zero_bsdfsample()
    }
    let e0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_v)
    let e1: rec.BSDFSample = vec.with_bsdfsample_1(e0, wi_fin)
    let e2: rec.BSDFSample = vec.with_bsdfsample_2(e1, pdf_v)
    let e3: rec.BSDFSample = vec.with_bsdfsample_3(e2, 1)
    let e4: rec.BSDFSample = vec.with_bsdfsample_4(e3, 1.0)
    return e4
}

fn subsurface_sample(mat: usize, wo: rec.Vec3f, uc: f64, u: rec.Vec2f, lams: rec.F64x4) -> rec.BSDFSample {
    let r: rec.BSDFSample = subsurface_sample_tex(mat, 0, rec.zero_vec3f(), -1, rec.zero_vec2f(), rec.zero_vec3f(), wo, uc, u, lams)
    return r
}

// Normalize first, then apply the radiance transport factor. Use the same
// scalar value for evaluating direct lighting and sampling an indirect ray.
fn bss_sw_radiance(cos_i: f64, eta_in: f64) -> f64 {
    let eta: f64 = bss_safe_eta(eta_in)
    let fm1: f64 = fresnel_moment1(1.0 / eta)
    let c: f64 = 1.0 + (-2.0 * fm1)
    let F: f64 = scattering.fresnel_dielectric(cos_i, eta)
    let omF: f64 = 1.0 - F
    let normalized: f64 = omF / (c * 3.141592653589793)
    return normalized * (eta * eta)
}

// NormalizedFresnelBxDF::f & PDF in world space (wo = pi.ns, TransportMode::Radiance -> * eta^2)
pub fn bssrdf_sw_f_and_pdf_world(ns: rec.Vec3f, wi_w: rec.Vec3f, eta_in: f64, out_pdf: usize) -> rec.F64x4 {
    let cos_i: f64 = linalg_shims.vec3_dot(wi_w, ns)
    if !(cos_i > 0.0) {
        if out_pdf == 0 {
            return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
        }
        mem.store_f64(out_pdf, 0.0)
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let fval: f64 = bss_sw_radiance(cos_i, eta_in)
    let vf: rec.F64x4 = splat4_b(fval)
    if out_pdf == 0 {
        return vf
    }
    mem.store_f64(out_pdf, cos_i * 0.3183098861837907)
    return vf
}

// NormalizedFresnelBxDF::Sample_f in world space (wo = pi.ns, TransportMode::Radiance -> * eta^2)
pub fn bssrdf_sw_sample_world(ns: rec.Vec3f, dpdu: rec.Vec3f, u: rec.Vec2f, eta_in: f64) -> rec.BSDFSample {
    let wi_loc: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
    let cos_i: f64 = wi_loc.z
    if !(cos_i > 0.0) {
        return rec.zero_bsdfsample()
    }
    let fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
    let wi_w: rec.Vec3f = linalg_shims.frame_from_local(fr, wi_loc)
    let fval: f64 = bss_sw_radiance(cos_i, eta_in)
    let vf: rec.F64x4 = splat4_b(fval)
    let pdf: f64 = cos_i * 0.3183098861837907
    let s0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), vf)
    let s1: rec.BSDFSample = vec.with_bsdfsample_1(s0, wi_w)
    let s2: rec.BSDFSample = vec.with_bsdfsample_2(s1, pdf)
    let s3: rec.BSDFSample = vec.with_bsdfsample_3(s2, 1)
    let s4: rec.BSDFSample = vec.with_bsdfsample_4(s3, 1.0)
    return s4
}

// v4 VolPath: trace the remaining displacement to p1 with tMax=1, not a
// unit direction with a fixed distance epsilon. Add all matching surfaces
// to a Float-weighted reservoir, including a random draw for the first.
pub fn bssrdf_intersect_one(bvh_2: usize, material: i32, p0: rec.Vec3f, p1: rec.Vec3f, u: f64, selected: usize) -> f64 {
    let hit: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let seed: i64 = ffi.lml_mix_bits(mem.f64_bits(u) as i64)
    let offset: i64 = ffi.lml_mix_bits(seed)
    ffi.lml_rng_set_sequence(rng, seed, offset)
    let bytes: i64 = layout.SURFACE_INTERACTION_SIZE as i64
    let dir: rec.Vec3f = linalg_shims.vec3_sub(p1, p0)
    var o: rec.Vec3f = p0
    var d: rec.Vec3f = dir
    var sum: f64 = 0.0
    var prob: f64 = 0.0
    loop {
        let zx: bool = d.x == 0.0
        let zy: bool = d.y == 0.0
        let zz: bool = d.z == 0.0
        if (zx && zy) && zz {
            break
        }
        let h: i32 = bvh.bvh_intersect(bvh_2, o, d, 1.0, hit)
        if h == 0 {
            break
        }
        let mid: i32 = mem.load_i32(hit + layout.SURFACE_INTERACTION_MATERIAL)
        var updated: f64 = 0.0
        var next_prob: f64 = 0.0
        if mid == material {
            let weight: f64 = sum + 1.0
            let p: f64 = 1.0 / weight
            let r: f64 = film_camera.rng_uniform_f32(rng)
            if r < p {
                mem.copy(selected, hit, bytes as usize)
                updated = weight
                next_prob = p
            } else {
                updated = weight
                next_prob = p
            }
        } else {
            updated = sum
            next_prob = prob
        }
        let ray: rec.Ray = ray_interaction.spawn_ray_to_point(hit, p1)
        let next_o: rec.Vec3f = ray.origin
        let next_d: rec.Vec3f = ray.direction
        o = next_o
        d = next_d
        sum = updated
        prob = next_prob
    }
    return prob
}

// Exact pbrt-v4 TabulatedBSSRDF probe sampling (v4/src/pbrt/bssrdf.h:204-263 + integrators.cpp:1229-1269)
// Samples hero wavelength 0 via SampleCatmullRom2D, traces 3-axis probe segment with uniform reservoir sampling,
// evaluates exact 4-wavelength Sr(d) and PDF_Sp(pi, ni).
// Returns 1 on valid exit point (*out_pi, *out_weight = Sp * nFound / pdf[0], *out_ru_scale = pdf / pdf[0]), 0 on failure.
pub fn bssrdf_probe_sample(bvh_2: usize, mat: usize, mat_id: i32, textures: usize, entry_si: usize, footprint: rec.TextureDiffs, lams: rec.F64x4, u1: f64, u2: rec.Vec2f, sampler: usize, out_pi: usize, out_weight: usize, out_ru_scale: usize) -> i32 {
    let st_a: usize = mem.stack(32, 32)
    let rho_a: usize = mem.stack(32, 32)
    let chosen_si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let rho_off_a: usize = mem.stack(4, 4)
    let rho_w: usize = mem.stack(32, 16)
    let b_null: bool = bvh_2 == 0
    let m_null: bool = mat == 0
    let s_null: bool = entry_si == 0
    if (b_null || m_null) || s_null {
        return 0
    }
    let po: rec.Vec3f = codec.read_vec3f(entry_si + layout.SURFACE_INTERACTION_P)
    let ns: rec.Vec3f = codec.read_vec3f(entry_si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let euv: rec.Vec2f = codec.read_vec2f(entry_si + layout.SURFACE_INTERACTION_UV)
    let etri: i32 = mem.load_i32(entry_si + layout.SURFACE_INTERACTION_FACE)
    let tbl: usize = bss_eval_tabulated_params(mat, textures, po, etri, euv, footprint, ns, lams, st_a, rho_a, 0)
    if tbl == 0 {
        return 0
    }
    let st_vec: rec.F64x4 = codec.read_f64x4(st_a)
    let rho_vec: rec.F64x4 = codec.read_f64x4(rho_a)
    let st0: f64 = st_vec.x
    let rho0: f64 = rho_vec.x
    let st0_ok: bool = st0 > 0.0
    let rho0_ok: bool = rho0 > 0.0
    let u2_x: f64 = u2.x
    let u2_y: f64 = u2.y
    if !(st0_ok && rho0_ok) {
        return 0
    }
    let r: f64 = tabulated_bssrdf_sample_sr(tbl, st0, rho0, u2_x)
    let r_max: f64 = tabulated_bssrdf_sample_sr(tbl, st0, rho0, 0.999)
    let r_ge0: bool = r >= 0.0
    let r_lt: bool = r < r_max
    let rm_fin: bool = r_max < mem.f64_from_bits(0x7ff0000000000000)
    if !((r_ge0 && r_lt) && rm_fin) {
        return 0
    }
    let rm2: f64 = r_max * r_max
    let hl: f64 = ffi.lml_safe_sqrt_f64(rm2 - (r * r))
    let l_seg: f64 = 2.0 * hl
    if !(l_seg > 0.0) {
        return 0
    }
    let base: rec.Frame = linalg_shims.frame_from_unit_z(ns)
    let vx: rec.Vec3f = base.x
    let vy: rec.Vec3f = base.y
    let vz: rec.Vec3f = base.z
    let is_ax0: bool = u1 < 0.25
    let is_ax1: bool = u1 < 0.5
    let ax_x1: rec.Vec3f = if is_ax1 { vy } else { vx }
    let ax_y1: rec.Vec3f = if is_ax1 { vz } else { vy }
    let ax_z1: rec.Vec3f = if is_ax1 { vx } else { vz }
    let ax_x: rec.Vec3f = if is_ax0 { vz } else { ax_x1 }
    let ax_y: rec.Vec3f = if is_ax0 { vx } else { ax_y1 }
    let ax_z: rec.Vec3f = if is_ax0 { vy } else { ax_z1 }
    let sc_phi: rec.F64F64Result = scattering.fast_sincosf(u2_y * 6.283185307179586)
    let dx_off: rec.Vec3f = linalg_shims.vec3_scale(ax_x, sc_phi.b)
    let dy_off: rec.Vec3f = linalg_shims.vec3_scale(ax_y, sc_phi.a)
    let radial: rec.Vec3f = linalg_shims.vec3_add(dx_off, dy_off)
    let dxy: rec.Vec3f = linalg_shims.vec3_scale(radial, r)
    let mid_p: rec.Vec3f = linalg_shims.vec3_add(po, dxy)
    let dz: rec.Vec3f = linalg_shims.vec3_scale(ax_z, l_seg)
    let dz_half: rec.Vec3f = linalg_shims.vec3_scale(dz, 0.5)
    let p_start: rec.Vec3f = linalg_shims.vec3_sub(mid_p, dz_half)
    let p_target: rec.Vec3f = linalg_shims.vec3_add(p_start, dz)
    let u_res: f64 = film_camera.sampler_get_1d(sampler)
    let prob: f64 = bssrdf_intersect_one(bvh_2, mat_id, p_start, p_target, u_res, chosen_si)
    let si_sz: i64 = layout.SURFACE_INTERACTION_SIZE as i64
    if !(prob > 0.0) {
        return 0
    }
    let cwo_p: usize = chosen_si + layout.SURFACE_INTERACTION_WO
    let pi: rec.Vec3f = codec.read_vec3f(chosen_si + layout.SURFACE_INTERACTION_P)
    let ni: rec.Vec3f = codec.read_vec3f(chosen_si + layout.SURFACE_INTERACTION_NORMAL)
    let ns_i: rec.Vec3f = codec.read_vec3f(chosen_si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let diff: rec.Vec3f = linalg_shims.vec3_sub(pi, po)
    let dist: f64 = linalg_shims.vec3_len(diff)
    let d_loc: rec.Vec3f = linalg_shims.frame_to_local(base, diff)
    let n_loc: rec.Vec3f = linalg_shims.frame_to_local(base, ni)
    let dlx: f64 = d_loc.x
    let dly: f64 = d_loc.y
    let dlz: f64 = d_loc.z
    let dlx2: f64 = dlx * dlx
    let dly2: f64 = dly * dly
    let dlz2: f64 = dlz * dlz
    let rp0_2: f64 = dly2 + dlz2
    let rp1_2: f64 = dlz2 + dlx2
    let rp2_2: f64 = dlx2 + dly2
    let rproj0: f64 = ffi.lml_safe_sqrt_f64(rp0_2)
    let rproj1: f64 = ffi.lml_safe_sqrt_f64(rp1_2)
    let rproj2: f64 = ffi.lml_safe_sqrt_f64(rp2_2)
    let anx0: f64 = ffi.fabs_f64(n_loc.x)
    let any0: f64 = ffi.fabs_f64(n_loc.y)
    let anz0: f64 = ffi.fabs_f64(n_loc.z)
    let wx_p: f64 = 0.25 * anx0
    let wy_p: f64 = 0.25 * any0
    let wz_p: f64 = 0.5 * anz0
    let has_wx: bool = wx_p > 0.0
    let has_wy: bool = wy_p > 0.0
    let has_wz: bool = wz_p > 0.0
    let rho_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_SAMPLES
    let reff_arr: usize = tbl + layout.BSSRDF_TABLE_RHO_EFF
    var ch: i32 = 0
    var sp_acc: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var pdf_acc: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var sp_acc_n: rec.F64x4 = rec.zero_f64x4()
    var pdf_acc_n: rec.F64x4 = rec.zero_f64x4()
    loop {
        let st_c: f64 = vec.at_f64x4(st_vec, ch as i32)
        let ok_rw: i32 = catmull_rom_weights(rho_arr, 100, vec.at_f64x4(rho_vec, ch as i32), rho_off_a, rho_w)
        if ok_rw != 0 {
            let rho_off: i32 = mem.load_i32(rho_off_a)
            let sr_d: f64 = bss_eval_sr_one(tbl, rho_off, rho_w, st_c, dist)
            let sp_acc1: rec.F64x4 = vec.replace_f64x4(sp_acc, sr_d, ch as i32)
            var rj: i32 = 0
            var re_s: f64 = 0.0
            var re_n: f64 = 0.0
            loop {
                let rwj: f64 = mem.load_f64(rho_w + rj as i64 as usize * 8)
                if rwj < 0.0 || rwj > 0.0 {
                    let rev: f64 = mem.load_f64(reff_arr + (rho_off + rj) as i64 as usize * 8)
                    let re1: f64 = re_s + (rev * rwj)
                    re_n = re1
                } else {
                    re_n = re_s
                }
                let rj1: i32 = rj + 1
                if !(rj1 < 4) {
                    break
                }
                rj = rj1
                re_s = re_n
            }
            if re_n > 0.0 {
                var pa0: f64 = 0.0
                if has_wx {
                    let sr_p0: f64 = bss_eval_sr_one(tbl, rho_off, rho_w, st_c, rproj0)
                    let pm0: f64 = wx_p * sr_p0
                    pa0 = pm0
                } else {
                    pa0 = 0.0
                }
                var pa1: f64 = 0.0
                if has_wy {
                    let sr_p1: f64 = bss_eval_sr_one(tbl, rho_off, rho_w, st_c, rproj1)
                    let pm1: f64 = pa0 + (wy_p * sr_p1)
                    pa1 = pm1
                } else {
                    pa1 = pa0
                }
                var pa2: f64 = 0.0
                if has_wz {
                    let sr_p2: f64 = bss_eval_sr_one(tbl, rho_off, rho_w, st_c, rproj2)
                    let pm2: f64 = pa1 + (wz_p * sr_p2)
                    pa2 = pm2
                } else {
                    pa2 = pa1
                }
                let pdf_acc1: rec.F64x4 = vec.replace_f64x4(pdf_acc, pa2 / re_n, ch as i32)
                sp_acc_n = sp_acc1
                pdf_acc_n = pdf_acc1
            } else {
                sp_acc_n = sp_acc1
                pdf_acc_n = pdf_acc
            }
        } else {
            sp_acc_n = sp_acc
            pdf_acc_n = pdf_acc
        }
        let ch1: i32 = ch + 1
        if !(ch1 < 4) {
            break
        }
        ch = ch1
        sp_acc = sp_acc_n
        pdf_acc = pdf_acc_n
    }
    let sp_blk: i32 = spectrum.spec_is_black(sp_acc_n)
    let sp_ok: bool = sp_blk == 0
    let pdf0: f64 = pdf_acc_n.x
    let p0_pos: bool = pdf0 > 0.0
    if !(sp_ok && (p0_pos && (pdf0 < mem.f64_from_bits(0x7ff0000000000000)))) {
        return 0
    }
    let denom: rec.F64x4 = splat4_b(prob * pdf0)
    let wt: rec.F64x4 = vec.fdiv_f64x4(sp_acc_n, denom)
    let w_blk: i32 = spectrum.spec_is_black(wt)
    if w_blk != 0 {
        return 0
    }
    let vpdf0: rec.F64x4 = splat4_b(pdf0)
    let ru_sc: rec.F64x4 = vec.with_f64x4_0(vec.fdiv_f64x4(pdf_acc_n, vpdf0), 1.0)
    codec.write_vec3f(cwo_p, ns_i)
    mem.copy(out_pi, chosen_si, si_sz as usize)
    codec.write_f64x4(out_weight, wt)
    if out_ru_scale == 0 {
        return 1
    }
    codec.write_f64x4(out_ru_scale, ru_sc)
    return 1
}

fn rgl_theta2u(theta: f64) -> f64 {
    let u: f64 = ffi.lml_safe_sqrt_f64(theta * 0.6366197723675814)
    return u
}

fn rgl_phi2u(phi: f64) -> f64 {
    return 0.5 + (phi * 0.15915494309189535)
}

fn rgl_u2theta(u: f64) -> f64 {
    return (u * u) * 1.5707963267948966
}

fn rgl_u2phi(u: f64) -> f64 {
    return (-1.0 + (2.0 * u)) * 3.141592653589793
}

fn rgl_dtype_size(dt: i32) -> i64 {
    match dt {
        1 => {
            return 1
        }
        2 => {
            return 1
        }
        3 => {
            return 2
        }
        4 => {
            return 2
        }
        9 => {
            return 2
        }
        5 => {
            return 4
        }
        6 => {
            return 4
        }
        10 => {
            return 4
        }
        7 => {
            return 8
        }
        8 => {
            return 8
        }
        11 => {
            return 8
        }
        _ => {
            return 0
        }
    }
}

// Map tensor field name to index 0..9, or -1 if ignored
// 0:theta_i, 1:phi_i, 2:wavelengths, 3:ndf, 4:sigma,
// 5:vndf, 6:luminance, 7:spectra, 8:description, 9:jacobian
fn rgl_match_field(name: usize, nlen: i64) -> i32 {
    match nlen {
        3 => {
            let e_ndf: i32 = bss_mem_eq(name, data.s_mf_ndf(), 3)
            return if e_ndf != 0 { 3 } else { -1 }
        }
        4 => {
            let e_vn: i32 = bss_mem_eq(name, data.s_mf_vndf(), 4)
            return if e_vn != 0 { 5 } else { -1 }
        }
        5 => {
            let e_phi: i32 = bss_mem_eq(name, data.s_mf_phi_i(), 5)
            if e_phi != 0 {
                return 1
            }
            let e_sig: i32 = bss_mem_eq(name, data.s_mf_sigma(), 5)
            return if e_sig != 0 { 4 } else { -1 }
        }
        7 => {
            let e_th: i32 = bss_mem_eq(name, data.s_mf_theta_i(), 7)
            if e_th != 0 {
                return 0
            }
            let e_sp: i32 = bss_mem_eq(name, data.s_mf_spectra(), 7)
            return if e_sp != 0 { 7 } else { -1 }
        }
        8 => {
            let e_jac: i32 = bss_mem_eq(name, data.s_mf_jacobian(), 8)
            return if e_jac != 0 { 9 } else { -1 }
        }
        9 => {
            let e_lum: i32 = bss_mem_eq(name, data.s_mf_luminance(), 9)
            return if e_lum != 0 { 6 } else { -1 }
        }
        11 => {
            let e_wl: i32 = bss_mem_eq(name, data.s_mf_wavelengths(), 11)
            if e_wl != 0 {
                return 2
            }
            let e_desc: i32 = bss_mem_eq(name, data.s_mf_description(), 11)
            return if e_desc != 0 { 8 } else { -1 }
        }
        _ => {
            return -1
        }
    }
}

fn pl2d_free_fields(pl: usize) {
    let d: usize = mem.load_usize(pl + layout.PL2D_VALUES)
    let m: usize = mem.load_usize(pl + layout.PL2D_MARGINAL_CDF)
    let c: usize = mem.load_usize(pl + layout.PL2D_CONDITIONAL_CDF)
    ffi.lml_free(d)
    ffi.lml_free(m)
    ffi.lml_free(c)
}

fn rgl_free(rgl: usize) {
    if rgl == 0 {
        return
    }
    let phi: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_PHI)
    let th: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_THETA)
    let wl: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_WAVELENGTHS)
    ffi.lml_free(phi)
    ffi.lml_free(th)
    ffi.lml_free(wl)
    pl2d_free_fields(rgl + layout.RGL_BSDF_DATA_NDF)
    pl2d_free_fields(rgl + layout.RGL_BSDF_DATA_SIGMA)
    pl2d_free_fields(rgl + layout.RGL_BSDF_DATA_VNDF)
    pl2d_free_fields(rgl + layout.RGL_BSDF_DATA_LUMINANCE)
    pl2d_free_fields(rgl + layout.RGL_BSDF_DATA_SPECTRA)
    ffi.lml_free(rgl)
}

fn rgl_copy_f32_to_f64(dst: usize, src_bytes: usize, count: i64) {
    if !(count > 0) {
        return
    }
    var i: i64 = 0
    loop {
        let vf: f32 = mem.load_f32(src_bytes + (i << 2) as usize)
        mem.store_f64(dst + i as usize * 8, vf as f64)
        let i1: i64 = i + 1
        if !(i1 < count) {
            break
        }
        i = i1
    }
}

fn pl2d_init_raw(pl: usize, src_bytes: usize, xSize: i32, ySize: i32, p0_sz: i32, p1_sz: i32, p2_sz: i32, p0_v: usize, p1_v: usize, p2_v: usize) -> i32 {
    let xm1: i32 = xSize - 1
    let ym1: i32 = ySize - 1
    let inv_px: f64 = xm1 as f64
    let inv_py: f64 = ym1 as f64
    let px_rounded: f64 = (1.0 / inv_px) as f32 as f64
    let py_rounded: f64 = (1.0 / inv_py) as f32 as f64
    let sl_sz: i32 = xSize * ySize
    let s2: i32 = (p2_sz > 1) as i32
    let sl1: i32 = p2_sz + 0
    let s1: i32 = if p1_sz > 1 { sl1 } else { 0 }
    let sl2: i32 = sl1 * p1_sz
    let s0: i32 = if p0_sz > 1 { sl2 } else { 0 }
    let sl_sz64: i64 = sl_sz as i64
    let dst: usize = ffi.lml_alloc_zero(((sl2 * p0_sz) as i64 * sl_sz64) * 8 as i64)
    if dst == 0 {
        return 0
    }
    let area: f64 = inv_px * inv_py
    let unit_rounded: f64 = (1.0 / area) as f32 as f64
    let n0_64: i64 = p0_sz as i64
    let n1_64: i64 = p1_sz as i64
    let n2_64: i64 = p2_sz as i64
    var ip: i64 = 0
    while !(ip >= n0_64) {
        var it: i64 = 0
        while !(it >= n1_64) {
            var iw: i64 = 0
            while !(iw >= n2_64) {
                let src_sl: usize = src_bytes + ((((((ip * n1_64) + it) * n2_64) + iw) * sl_sz64) << 2) as usize
                let dp_base: i64 = ip * sl_sz64
                var ik: i64 = 0
                loop {
                    let bf32_1: f32 = mem.load_f32(src_sl + (ik << 2) as usize)
                    let dp_k: usize = dst + (((((dp_base + ik) * n2_64) + iw) * n1_64) + it) as usize * 8
                    mem.store_f64(dp_k, (bf32_1 as f64 * unit_rounded) as f32 as f64)
                    let ik1: i64 = ik + 1
                    if !(ik1 < sl_sz64) {
                        break
                    }
                    ik = ik1
                }
                let iw1: i64 = iw + 1
                iw = iw1
            }
            let it1: i64 = it + 1
            it = it1
        }
        let ip1: i64 = ip + 1
        ip = ip1
    }
    mem.store_i32(pl + layout.PL2D_WIDTH, xSize)
    mem.store_i32(pl + layout.PL2D_HEIGHT, ySize)
    mem.store_f64(pl + layout.PL2D_PATCH_X, px_rounded)
    mem.store_f64(pl + layout.PL2D_PATCH_Y, py_rounded)
    mem.store_f64(pl + layout.PL2D_INVERSE_PATCH_X, inv_px)
    mem.store_f64(pl + layout.PL2D_INVERSE_PATCH_Y, inv_py)
    mem.store_f64(pl + layout.PL2D_EVAL_SCALE, area)
    mem.store_i32(pl + layout.PL2D_SLICE_SIZE, sl_sz)
    mem.store_i32(pl + layout.PL2D_PARAMETER0_SIZE, p0_sz)
    mem.store_i32(pl + layout.PL2D_PARAMETER1_SIZE, p1_sz)
    mem.store_i32(pl + layout.PL2D_PARAMETER2_SIZE, p2_sz)
    mem.store_i32(pl + layout.PL2D_STRIDE0, s0)
    mem.store_i32(pl + layout.PL2D_STRIDE1, s1)
    mem.store_i32(pl + layout.PL2D_STRIDE2, s2)
    mem.store_usize(pl + layout.PL2D_PARAMETERS0, p0_v)
    mem.store_usize(pl + layout.PL2D_PARAMETERS1, p1_v)
    mem.store_usize(pl + layout.PL2D_PARAMETERS2, p2_v)
    mem.store_usize(pl + layout.PL2D_VALUES, dst)
    mem.store_usize(pl + layout.PL2D_MARGINAL_CDF, 0)
    mem.store_usize(pl + layout.PL2D_CONDITIONAL_CDF, 0)
    mem.store_i32(pl + layout.PL2D_RESERVED0, 0)
    mem.store_f64(pl + layout.PL2D_RESERVED1, 0.0)
    mem.store_f64(pl + layout.PL2D_RESERVED2, 0.0)
    return 1
}

// Build normalized PiecewiseLinear2D<2> with conditional + marginal CDFs (exact v4 double-precision integration)
// Keeps contiguous [n_phi][n_theta][y][x] and [n_phi][n_theta][y] row-major layout (4-byte stride along x for L1-dense col_bs.)
fn pl2d_init_cdf(pl: usize, src_bytes: usize, xSize: i32, ySize: i32, p0_sz: i32, p1_sz: i32, p0_v: usize, p1_v: usize) -> i32 {
    let xm1: i32 = xSize - 1
    let ym1: i32 = ySize - 1
    let inv_px: f64 = xm1 as f64
    let inv_py: f64 = ym1 as f64
    let px_rounded: f64 = (1.0 / inv_px) as f32 as f64
    let py_rounded: f64 = (1.0 / inv_py) as f32 as f64
    let eval_sc: f64 = inv_px * inv_py
    let sl_sz: i32 = xSize * ySize
    let s1: i32 = (p1_sz > 1) as i32
    let s0: i32 = if p0_sz > 1 { p1_sz } else { 0 }
    let slices: i32 = p0_sz * p1_sz
    let n0_64: i64 = p0_sz as i64
    let n1_64: i64 = p1_sz as i64
    let slices64: i64 = slices as i64
    let sl_sz64: i64 = sl_sz as i64
    let y64: i64 = ySize as i64
    let x64: i64 = xSize as i64
    let tot_f: i64 = slices64 * sl_sz64
    let marg_f: i64 = slices64 * y64
    let data_bytes: i64 = tot_f * 8 as i64
    let marg_bytes: i64 = marg_f * 8 as i64
    let dst: usize = ffi.lml_alloc_zero(data_bytes)
    let mcdf: usize = ffi.lml_alloc_zero(marg_bytes)
    let ccdf: usize = ffi.lml_alloc_zero(data_bytes)
    mem.store_usize(pl + layout.PL2D_VALUES, dst)
    mem.store_usize(pl + layout.PL2D_MARGINAL_CDF, mcdf)
    mem.store_usize(pl + layout.PL2D_CONDITIONAL_CDF, ccdf)
    let ok0: bool = dst != 0
    let ok1: bool = mcdf != 0
    let ok2: bool = ccdf != 0
    if !((ok0 && ok1) && ok2) {
        return 0
    }
    mem.store_i32(pl + layout.PL2D_WIDTH, xSize)
    mem.store_i32(pl + layout.PL2D_HEIGHT, ySize)
    mem.store_f64(pl + layout.PL2D_PATCH_X, px_rounded)
    mem.store_f64(pl + layout.PL2D_PATCH_Y, py_rounded)
    mem.store_f64(pl + layout.PL2D_INVERSE_PATCH_X, inv_px)
    mem.store_f64(pl + layout.PL2D_INVERSE_PATCH_Y, inv_py)
    mem.store_f64(pl + layout.PL2D_EVAL_SCALE, eval_sc)
    mem.store_i32(pl + layout.PL2D_SLICE_SIZE, sl_sz)
    mem.store_i32(pl + layout.PL2D_PARAMETER0_SIZE, p0_sz)
    mem.store_i32(pl + layout.PL2D_PARAMETER1_SIZE, p1_sz)
    mem.store_i32(pl + layout.PL2D_PARAMETER2_SIZE, 1)
    mem.store_i32(pl + layout.PL2D_STRIDE0, s0)
    mem.store_i32(pl + layout.PL2D_STRIDE1, s1)
    mem.store_i32(pl + layout.PL2D_STRIDE2, 0)
    mem.store_usize(pl + layout.PL2D_PARAMETERS0, p0_v)
    mem.store_usize(pl + layout.PL2D_PARAMETERS1, p1_v)
    mem.store_usize(pl + layout.PL2D_PARAMETERS2, 0)
    mem.store_i32(pl + layout.PL2D_RESERVED0, 0)
    mem.store_f64(pl + layout.PL2D_RESERVED1, 0.0)
    mem.store_f64(pl + layout.PL2D_RESERVED2, 0.0)
    let xm1_64: i64 = xm1 as i64
    let ym1_64: i64 = ym1 as i64
    var ip: i64 = 0
    while !(ip >= n0_64) {
        var it: i64 = 0
        while !(it >= n1_64) {
            let sl: i64 = (ip * n1_64) + it
            let sl_base: i64 = sl * sl_sz64
            let m_base: i64 = sl * y64
            let src_sl: usize = src_bytes + (sl_base << 2) as usize
            let cc_sl: usize = ccdf + sl_base as usize * 8
            let dst_sl: usize = dst + sl_base as usize * 8
            let mc_sl: usize = mcdf + m_base as usize * 8
            var cy: i64 = 0
            while !(cy >= y64) {
                let row_off: i64 = cy * x64
                mem.store_f64(cc_sl + row_off as usize * 8, 0.0)
                var cx: i64 = 0
                var csum: f64 = 0.0
                while !(cx >= xm1_64) {
                    let ci: i64 = row_off + cx
                    let ci1: i64 = ci + 1
                    let ci_b: i64 = ci << 2
                    let ci1_b: i64 = ci1 << 2
                    let bf32_2: f32 = mem.load_f32(src_sl + ci_b as usize)
                    let bf32_3: f32 = mem.load_f32(src_sl + ci1_b as usize)
                    let dv0: f64 = bf32_2 as f64
                    let csum1: f64 = csum + (0.5 * (dv0 + bf32_3 as f64))
                    mem.store_f64(cc_sl + ci1 as usize * 8, csum1 as f32 as f64)
                    let cx1: i64 = cx + 1
                    cx = cx1
                    csum = csum1
                }
                let cy_next: i64 = cy + 1
                cy = cy_next
            }
            mem.store_f64(mc_sl, 0.0)
            var my: i64 = 0
            var msum: f64 = 0.0
            while !(my >= ym1_64) {
                let my1: i64 = my + 1
                let my2: i64 = my + 2
                let e0_i: i64 = (my1 * x64) - 1
                let e1_i: i64 = (my2 * x64) - 1
                let e0_f: f64 = mem.load_f64(cc_sl + e0_i as usize * 8)
                let e1_f: f64 = mem.load_f64(cc_sl + e1_i as usize * 8)
                let e0_d: f64 = e0_f
                let msum1: f64 = msum + (0.5 * (e0_d + e1_f))
                mem.store_f64(mc_sl + my1 as usize * 8, msum1 as f32 as f64)
                my = my1
                msum = msum1
            }
            let tot: f64 = mem.load_f64(mc_sl + ym1_64 as usize * 8)
            let t_pos: bool = tot > 0.0
            let t_ok: bool = t_pos && (tot < mem.f64_from_bits(0x7ff0000000000000))
            let norm: f64 = if t_ok { (1.0 / tot) as f32 as f64 } else { 0.0 }
            var ni: i64 = 0
            var mi: i64 = 0
            loop {
                if ni >= sl_sz64 {
                    mi = 0
                    break
                }
                let cc_np: usize = cc_sl + ni as usize * 8
                let cc_nv: f64 = mem.load_f64(cc_np)
                let bf32_4: f32 = mem.load_f32(src_sl + (ni << 2) as usize)
                mem.store_f64(cc_np, (cc_nv * norm) as f32 as f64)
                mem.store_f64(dst_sl + ni as usize * 8, (bf32_4 as f64 * norm) as f32 as f64)
                let ni1: i64 = ni + 1
                ni = ni1
            }
            while !(mi >= y64) {
                let mc_np: usize = mc_sl + mi as usize * 8
                let mc_nv: f64 = mem.load_f64(mc_np)
                mem.store_f64(mc_np, (mc_nv * norm) as f32 as f64)
                let mi1: i64 = mi + 1
                mi = mi1
            }
            let it_next: i64 = it + 1
            it = it_next
        }
        let ip_next: i64 = ip + 1
        ip = ip_next
    }
    return 1
}

// Parse pbrt-v4 RGL "tensor_file\0" binary format and build RglBsdfData
fn rgl_parse_tensor(buf: usize, len_value: i64) -> usize {
    let fields: usize = mem.stack(640, 8)
    mem.fill(fields, 0, 640 as i64 as usize)
    let nf32: i32 = mem.load_i32(buf + 14)
    let nf_ge: bool = nf32 as u32 >= 10 as u32
    if !(nf_ge && (nf32 as u32 <= 1024 as u32)) {
        return 0
    }
    var fi: i32 = 0
    var pos: i64 = 18
    var exit_desc_loop: i32 = 0
    loop {
        if fi as u32 >= nf32 as u32 {
            exit_desc_loop = 0
            break
        }
        if !((len_value - pos) as u64 >= 2 as u64) {
            exit_desc_loop = 1
            break
        }
        let nl16: i16 = mem.load_i16(buf + pos as usize)
        let nlen: i64 = nl16 as u16 as i64
        let name_off: i64 = pos + 2
        if !((len_value - name_off) as u64 >= nlen as u64) {
            exit_desc_loop = 1
            break
        }
        let meta_off: i64 = name_off + nlen
        if !((len_value - meta_off) as u64 >= 11 as u64) {
            exit_desc_loop = 1
            break
        }
        let ndim16: i16 = mem.load_i16(buf + meta_off as usize)
        let dt8: u8 = mem.load_u8(buf + (meta_off + 2) as usize)
        let data_off: i64 = mem.load_i64(buf + (meta_off + 3) as usize)
        let ndim: i64 = ndim16 as u16 as i64
        let dtype: i32 = dt8 as i32
        let elem_sz: i64 = rgl_dtype_size(dtype)
        let dt_ok: bool = elem_sz != 0
        let nd_ok: bool = ndim as u64 <= 16 as u64
        let shape_off: i64 = meta_off + 11
        let rem3: i64 = len_value - shape_off
        let sh_bytes: i64 = ndim << 3
        let sh_ok: bool = rem3 as u64 >= sh_bytes as u64
        if !((dt_ok && nd_ok) && sh_ok) {
            exit_desc_loop = 1
            break
        }
        var si: i64 = 0
        var tot_b: i64 = elem_sz
        var exit_shape_loop: i32 = 0
        loop {
            if si as u64 >= ndim as u64 {
                exit_shape_loop = 0
                break
            }
            let sv: i64 = mem.load_i64(buf + (shape_off + (si << 3)) as usize)
            let mul_r: rec.I64FlagResult = vec.umul_with_overflow_i64(tot_b, sv)
            let tot_b1: i64 = mul_r.value
            let si1: i64 = si + 1
            if mul_r.flag {
                exit_shape_loop = 1
                break
            }
            si = si1
            tot_b = tot_b1
        }
        if exit_shape_loop != 0 {
            exit_desc_loop = 1
            break
        }
        let off_ok: bool = data_off as u64 <= len_value as u64
        if !(off_ok && (tot_b as u64 <= (len_value - data_off) as u64)) {
            exit_desc_loop = 1
            break
        }
        let pos_next: i64 = shape_off + sh_bytes
        let fidx: i32 = rgl_match_field(buf + name_off as usize, nlen)
        if fidx >= 0 {
            if !(ndim as u64 <= 5 as u64) {
                exit_desc_loop = 1
                break
            }
            let fp: usize = fields + fidx as i64 as usize * layout.TENSOR_FIELD_INFO_SIZE
            mem.store_i32(fp + layout.TENSOR_FIELD_INFO_FOUND, 1)
            mem.store_i32(fp + layout.TENSOR_FIELD_INFO_NDIM, ndim as i32)
            mem.store_i32(fp + layout.TENSOR_FIELD_INFO_DTYPE, dtype)
            mem.store_i64(fp + layout.TENSOR_FIELD_INFO_OFFSET, data_off)
            var ci: i64 = 0
            while !(ci as u64 >= ndim as u64) {
                let cs_v: i64 = mem.load_i64(buf + (shape_off + (ci << 3)) as usize)
                mem.store_i64(fp + layout.TENSOR_FIELD_INFO_SHAPE + ci as usize * 8, cs_v)
                let ci1: i64 = ci + 1
                ci = ci1
            }
        }
        let fi1: i32 = fi + 1
        fi = fi1
        pos = pos_next
    }
    if exit_desc_loop != 0 {
        return 0
    }
    var vi: i64 = 0
    var exit_chk_found_loop: i32 = 0
    loop {
        if vi as u64 >= 10 as u64 {
            exit_chk_found_loop = 0
            break
        }
        let vf_p: usize = fields + vi as usize * layout.TENSOR_FIELD_INFO_SIZE + layout.TENSOR_FIELD_INFO_FOUND
        let vf: i32 = mem.load_i32(vf_p)
        if vf == 0 {
            exit_chk_found_loop = 1
            break
        }
        let vi1: i64 = vi + 1
        vi = vi1
    }
    if exit_chk_found_loop != 0 {
        return 0
    }
    let p_ph: usize = fields + layout.TENSOR_FIELD_INFO_SIZE
    let p_wl: usize = fields + 2 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let p_ndf: usize = fields + 3 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let p_sig: usize = fields + 4 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let p_vn: usize = fields + 5 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let p_lum: usize = fields + 6 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let p_spc: usize = fields + 7 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let p_dsc: usize = fields + 8 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let p_jac: usize = fields + 9 as usize * layout.TENSOR_FIELD_INFO_SIZE
    let dsc_nd: i32 = mem.load_i32(p_dsc + layout.TENSOR_FIELD_INFO_NDIM)
    let dsc_dt: i32 = mem.load_i32(p_dsc + layout.TENSOR_FIELD_INFO_DTYPE)
    let k_dsc0: bool = dsc_nd == 1
    let k_dsc: bool = k_dsc0 && (dsc_dt == 1)
    let jac_nd: i32 = mem.load_i32(p_jac + layout.TENSOR_FIELD_INFO_NDIM)
    let jac_dt: i32 = mem.load_i32(p_jac + layout.TENSOR_FIELD_INFO_DTYPE)
    let jac_s0: i64 = mem.load_i64(p_jac + layout.TENSOR_FIELD_INFO_SHAPE)
    let k_jac0: bool = jac_nd == 1
    let k_jac1: bool = jac_dt == 1
    let k_jac2: bool = jac_s0 == 1
    let k_jac: bool = (k_jac0 && k_jac1) && k_jac2
    let th_nd_v: i32 = mem.load_i32(fields + layout.TENSOR_FIELD_INFO_NDIM)
    let th_dt_v: i32 = mem.load_i32(fields + layout.TENSOR_FIELD_INFO_DTYPE)
    let n_theta: i64 = mem.load_i64(fields + layout.TENSOR_FIELD_INFO_SHAPE)
    let k_th0: bool = th_nd_v == 1
    let k_th1: bool = th_dt_v == 10
    let k_th2: bool = n_theta as u64 >= 1 as u64
    let k_th3: bool = n_theta as u64 <= 16384 as u64
    let k_th_a: bool = k_th0 && k_th1
    let k_th: bool = k_th_a && (k_th2 && k_th3)
    let ph_nd_v: i32 = mem.load_i32(p_ph + layout.TENSOR_FIELD_INFO_NDIM)
    let ph_dt_v: i32 = mem.load_i32(p_ph + layout.TENSOR_FIELD_INFO_DTYPE)
    let n_phi: i64 = mem.load_i64(p_ph + layout.TENSOR_FIELD_INFO_SHAPE)
    let k_ph0: bool = ph_nd_v == 1
    let k_ph1: bool = ph_dt_v == 10
    let k_ph2: bool = n_phi as u64 >= 1 as u64
    let k_ph3: bool = n_phi as u64 <= 16384 as u64
    let k_ph_a: bool = k_ph0 && k_ph1
    let k_ph: bool = k_ph_a && (k_ph2 && k_ph3)
    let wl_nd_v: i32 = mem.load_i32(p_wl + layout.TENSOR_FIELD_INFO_NDIM)
    let wl_dt_v: i32 = mem.load_i32(p_wl + layout.TENSOR_FIELD_INFO_DTYPE)
    let n_wl: i64 = mem.load_i64(p_wl + layout.TENSOR_FIELD_INFO_SHAPE)
    let k_wl0: bool = wl_nd_v == 1
    let k_wl1: bool = wl_dt_v == 10
    let k_wl2: bool = n_wl as u64 >= 1 as u64
    let k_wl3: bool = n_wl as u64 <= 16384 as u64
    let k_wl_a: bool = k_wl0 && k_wl1
    let k_wl: bool = k_wl_a && (k_wl2 && k_wl3)
    let k_g1_0: bool = k_dsc && k_jac
    if !((k_g1_0 && (k_th && k_ph)) && k_wl) {
        return 0
    }
    let ndf_nd: i32 = mem.load_i32(p_ndf + layout.TENSOR_FIELD_INFO_NDIM)
    let ndf_dt: i32 = mem.load_i32(p_ndf + layout.TENSOR_FIELD_INFO_DTYPE)
    let ndf_y: i64 = mem.load_i64(p_ndf + layout.TENSOR_FIELD_INFO_SHAPE)
    let ndf_x: i64 = mem.load_i64(p_ndf + layout.TENSOR_FIELD_INFO_SHAPE + 8)
    let k_n0: bool = ndf_nd == 2
    let k_n1: bool = ndf_dt == 10
    let k_n2: bool = ndf_y as u64 >= 2 as u64
    let k_n3: bool = ndf_y as u64 <= 16384 as u64
    let k_n4: bool = ndf_x as u64 >= 2 as u64
    let k_n5: bool = ndf_x as u64 <= 16384 as u64
    let kn_a: bool = k_n0 && k_n1
    let kn_b: bool = k_n2 && k_n3
    let kn_c: bool = k_n4 && k_n5
    let k_ndf: bool = (kn_a && kn_b) && kn_c
    let sig_nd: i32 = mem.load_i32(p_sig + layout.TENSOR_FIELD_INFO_NDIM)
    let sig_dt: i32 = mem.load_i32(p_sig + layout.TENSOR_FIELD_INFO_DTYPE)
    let sig_y: i64 = mem.load_i64(p_sig + layout.TENSOR_FIELD_INFO_SHAPE)
    let sig_x: i64 = mem.load_i64(p_sig + layout.TENSOR_FIELD_INFO_SHAPE + 8)
    let k_s0: bool = sig_nd == 2
    let k_s1: bool = sig_dt == 10
    let k_s2: bool = sig_y as u64 >= 2 as u64
    let k_s3: bool = sig_y as u64 <= 16384 as u64
    let k_s4: bool = sig_x as u64 >= 2 as u64
    let k_s5: bool = sig_x as u64 <= 16384 as u64
    let ks_a: bool = k_s0 && k_s1
    let ks_b: bool = k_s2 && k_s3
    let ks_c: bool = k_s4 && k_s5
    let k_sig: bool = (ks_a && ks_b) && ks_c
    let vn_nd: i32 = mem.load_i32(p_vn + layout.TENSOR_FIELD_INFO_NDIM)
    let vn_dt: i32 = mem.load_i32(p_vn + layout.TENSOR_FIELD_INFO_DTYPE)
    let vn_0: i64 = mem.load_i64(p_vn + layout.TENSOR_FIELD_INFO_SHAPE)
    let vn_1: i64 = mem.load_i64(p_vn + layout.TENSOR_FIELD_INFO_SHAPE + 8)
    let vn_y: i64 = mem.load_i64(p_vn + layout.TENSOR_FIELD_INFO_SHAPE + 16)
    let vn_x: i64 = mem.load_i64(p_vn + layout.TENSOR_FIELD_INFO_SHAPE + 24)
    let kv0: bool = vn_nd == 4
    let kv1: bool = vn_dt == 10
    let kv2: bool = vn_0 == n_phi
    let kv3: bool = vn_1 == n_theta
    let kv4: bool = vn_y as u64 >= 2 as u64
    let kv5: bool = vn_y as u64 <= 4096 as u64
    let kv6: bool = vn_x as u64 >= 2 as u64
    let kv7: bool = vn_x as u64 <= 4096 as u64
    let kv_a: bool = kv0 && kv1
    let kv_b: bool = kv2 && kv3
    let kv_c: bool = kv4 && kv5
    let kv_d: bool = kv6 && kv7
    let kv_ab: bool = kv_a && kv_b
    let k_vn: bool = kv_ab && (kv_c && kv_d)
    if !((k_ndf && k_sig) && k_vn) {
        return 0
    }
    let lm_nd: i32 = mem.load_i32(p_lum + layout.TENSOR_FIELD_INFO_NDIM)
    let lm_dt: i32 = mem.load_i32(p_lum + layout.TENSOR_FIELD_INFO_DTYPE)
    let lm_0: i64 = mem.load_i64(p_lum + layout.TENSOR_FIELD_INFO_SHAPE)
    let lm_1: i64 = mem.load_i64(p_lum + layout.TENSOR_FIELD_INFO_SHAPE + 8)
    let lm_y: i64 = mem.load_i64(p_lum + layout.TENSOR_FIELD_INFO_SHAPE + 16)
    let lm_x: i64 = mem.load_i64(p_lum + layout.TENSOR_FIELD_INFO_SHAPE + 24)
    let kl0: bool = lm_nd == 4
    let kl1: bool = lm_dt == 10
    let kl2: bool = lm_0 == n_phi
    let kl3: bool = lm_1 == n_theta
    let kl4: bool = lm_y == lm_x
    let kl5: bool = lm_y as u64 >= 2 as u64
    let kl6: bool = lm_y as u64 <= 4096 as u64
    let kl_a: bool = kl0 && kl1
    let kl_b: bool = kl2 && kl3
    let kl_c: bool = kl4 && kl5
    let kl_ab: bool = kl_a && kl_b
    let k_lm: bool = kl_ab && (kl_c && kl6)
    let sp_nd: i32 = mem.load_i32(p_spc + layout.TENSOR_FIELD_INFO_NDIM)
    let sp_dt: i32 = mem.load_i32(p_spc + layout.TENSOR_FIELD_INFO_DTYPE)
    let sp_0: i64 = mem.load_i64(p_spc + layout.TENSOR_FIELD_INFO_SHAPE)
    let sp_1: i64 = mem.load_i64(p_spc + layout.TENSOR_FIELD_INFO_SHAPE + 8)
    let sp_2: i64 = mem.load_i64(p_spc + layout.TENSOR_FIELD_INFO_SHAPE + 16)
    let sp_y: i64 = mem.load_i64(p_spc + layout.TENSOR_FIELD_INFO_SHAPE + 24)
    let sp_x: i64 = mem.load_i64(p_spc + layout.TENSOR_FIELD_INFO_SHAPE + 32)
    let kp0: bool = sp_nd == 5
    let kp1: bool = sp_dt == 10
    let kp2: bool = sp_0 == n_phi
    let kp3: bool = sp_1 == n_theta
    let kp4: bool = sp_2 == n_wl
    let kp5: bool = sp_y == lm_y
    let kp6: bool = sp_x == lm_x
    let kp_a: bool = kp0 && kp1
    let kp_b: bool = kp2 && kp3
    let kp_c: bool = kp4 && kp5
    let kp_ab: bool = kp_a && kp_b
    let k_sp: bool = kp_ab && (kp_c && kp6)
    let sl_2: i64 = n_phi * n_theta
    let sl_3: i64 = sl_2 * n_wl
    let vn_tot2: i64 = (sl_2 * vn_y) * vn_x
    let sp_tot2: i64 = (sl_3 * sp_y) * sp_x
    let k_cap0: bool = vn_tot2 as u64 <= 268435456 as u64
    let k_cap: bool = k_cap0 && (sp_tot2 as u64 <= 268435456 as u64)
    if !((k_lm && k_sp) && k_cap) {
        return 0
    }
    let is_iso_b: bool = n_phi as u64 <= 2 as u64
    let is_iso: i32 = is_iso_b as i32
    let ph_off: i64 = mem.load_i64(p_ph + layout.TENSOR_FIELD_INFO_OFFSET)
    if !is_iso_b {
        let ph_src0: usize = buf + ph_off as usize
        let bf32_5: f32 = mem.load_f32(ph_src0)
        let bf32_6: f32 = mem.load_f32(ph_src0 + ((n_phi - 1) << 2) as usize)
        let ph_span: f64 = bf32_6 as f64 - bf32_5 as f64
        let span_pos: bool = ph_span > 0.0
        let red_ad: f64 = ffi.fabs_f64((6.283185307179586 / ph_span) - 1.0)
        if !(span_pos && (red_ad < 0.5)) {
            return 0
        }
    }
    let rgl: usize = ffi.lml_alloc_zero(layout.RGL_BSDF_DATA_SIZE as i64)
    if rgl == 0 {
        return 0
    }
    let n_phi32: i32 = n_phi as i32
    let n_th32: i32 = n_theta as i32
    let n_wl32: i32 = n_wl as i32
    mem.store_i32(rgl + layout.RGL_BSDF_DATA_ISOTROPIC, is_iso)
    mem.store_i32(rgl + layout.RGL_BSDF_DATA_N_PHI, n_phi32)
    mem.store_i32(rgl + layout.RGL_BSDF_DATA_N_THETA, n_th32)
    mem.store_i32(rgl + layout.RGL_BSDF_DATA_N_WAVELENGTHS, n_wl32)
    let ph_bytes: i64 = n_phi * 8 as i64
    let th_bytes: i64 = n_theta * 8 as i64
    let wl_bytes: i64 = n_wl * 8 as i64
    let phi_arr: usize = ffi.lml_alloc_zero(ph_bytes)
    let th_arr: usize = ffi.lml_alloc_zero(th_bytes)
    let wl_arr: usize = ffi.lml_alloc_zero(wl_bytes)
    mem.store_usize(rgl + layout.RGL_BSDF_DATA_PHI, phi_arr)
    mem.store_usize(rgl + layout.RGL_BSDF_DATA_THETA, th_arr)
    mem.store_usize(rgl + layout.RGL_BSDF_DATA_WAVELENGTHS, wl_arr)
    let pa_ok0: bool = phi_arr != 0
    let pa_ok1: bool = th_arr != 0
    let pa_ok2: bool = wl_arr != 0
    if (pa_ok0 && pa_ok1) && pa_ok2 {
        let th_off: i64 = mem.load_i64(fields + layout.TENSOR_FIELD_INFO_OFFSET)
        let wl_off: i64 = mem.load_i64(p_wl + layout.TENSOR_FIELD_INFO_OFFSET)
        let ndf_off: i64 = mem.load_i64(p_ndf + layout.TENSOR_FIELD_INFO_OFFSET)
        let sig_off: i64 = mem.load_i64(p_sig + layout.TENSOR_FIELD_INFO_OFFSET)
        let vn_off: i64 = mem.load_i64(p_vn + layout.TENSOR_FIELD_INFO_OFFSET)
        let lm_off: i64 = mem.load_i64(p_lum + layout.TENSOR_FIELD_INFO_OFFSET)
        let sp_off: i64 = mem.load_i64(p_spc + layout.TENSOR_FIELD_INFO_OFFSET)
        rgl_copy_f32_to_f64(phi_arr, buf + ph_off as usize, n_phi)
        rgl_copy_f32_to_f64(th_arr, buf + th_off as usize, n_theta)
        rgl_copy_f32_to_f64(wl_arr, buf + wl_off as usize, n_wl)
        mem.store_i32(rgl + layout.RGL_BSDF_DATA_RESERVED0, 0)
        mem.store_f64(rgl + layout.RGL_BSDF_DATA_RESERVED1, 0.0)
        mem.store_f64(rgl + layout.RGL_BSDF_DATA_RESERVED2, 0.0)
        mem.store_i32(rgl + layout.RGL_BSDF_DATA_RESERVED3, 0)
        mem.store_f64(rgl + layout.RGL_BSDF_DATA_RESERVED4, 0.0)
        mem.store_f64(rgl + layout.RGL_BSDF_DATA_RESERVED5, 0.0)
        let ok_ndf: i32 = pl2d_init_raw(rgl + layout.RGL_BSDF_DATA_NDF, buf + ndf_off as usize, ndf_x as i32, ndf_y as i32, 1, 1, 1, 0, 0, 0)
        let ok_sig: i32 = pl2d_init_raw(rgl + layout.RGL_BSDF_DATA_SIGMA, buf + sig_off as usize, sig_x as i32, sig_y as i32, 1, 1, 1, 0, 0, 0)
        let ok_vn: i32 = pl2d_init_cdf(rgl + layout.RGL_BSDF_DATA_VNDF, buf + vn_off as usize, vn_x as i32, vn_y as i32, n_phi32, n_th32, phi_arr, th_arr)
        let ok_lm: i32 = pl2d_init_cdf(rgl + layout.RGL_BSDF_DATA_LUMINANCE, buf + lm_off as usize, lm_x as i32, lm_y as i32, n_phi32, n_th32, phi_arr, th_arr)
        let ok_sp: i32 = pl2d_init_raw(rgl + layout.RGL_BSDF_DATA_SPECTRA, buf + sp_off as usize, sp_x as i32, sp_y as i32, n_phi32, n_th32, n_wl32, phi_arr, th_arr, wl_arr)
        let b_ndf: bool = ok_ndf != 0
        let b_sig: bool = ok_sig != 0
        let b_vn: bool = ok_vn != 0
        let b_lm: bool = ok_lm != 0
        let b_sp: bool = ok_sp != 0
        let b01: bool = b_ndf && b_sig
        if (b01 && (b_vn && b_lm)) && b_sp {
            return rgl
        }
    }
    rgl_free(rgl)
    return 0
}

// PiecewiseLinear2D: even a nearly uniform table can move the active cell.
// In FP64, Sample and Evaluate/Invert use different knot-width precision.
pub fn measured_param_weights(vals: usize, sz: i32, param: f64, sampling_2: bool) -> rec.ParamWeight {
    if sz <= 1 {
        let r0: rec.ParamWeight = rec.ParamWeight { index: 0, weight0: 0.0, weight1: 0.0 }
        let r1: rec.ParamWeight = vec.with_param_weight_1(r0, 1.0)
        let r2: rec.ParamWeight = vec.with_param_weight_2(r1, 0.0)
        return r2
    }
    let idx: i32 = float_bits.find_interval_f32(vals, sz, param)
    let idx64: i64 = idx as i64
    let idx1: i64 = idx64 + 1
    let p0: f64 = mem.load_f64(vals + idx64 as usize * 8)
    let p1: f64 = mem.load_f64(vals + idx1 as usize * 8)
    let width: f64 = p1 - p0
    let dp: f64 = if sampling_2 { width } else { width as f32 as f64 }
    let dp_ok: bool = dp < 0.0 || dp > 0.0
    let weight: f64 = bss_clamp_nan(if dp_ok { (param - p0) / dp } else { 0.0 }, 0.0, 1.0)
    let right: f32 = weight as f32
    let left: f32 = 1.0 as f32 - right
    let s0: rec.ParamWeight = rec.ParamWeight { index: idx, weight0: 0.0, weight1: 0.0 }
    let s1: rec.ParamWeight = vec.with_param_weight_1(s0, left as f64)
    let s2: rec.ParamWeight = vec.with_param_weight_2(s1, right as f64)
    return s2
}

// Branchless transposed lookup for theta_i innermost (d_th = 1 if n_theta > 1 else 0)
fn pl2d_lookup2_iso(arr: usize, base: i64, d_th: i64, w10: f64, w11: f64) -> f64 {
    let v0: f64 = mem.load_f64(arr + base as usize * 8)
    let v1: f64 = mem.load_f64(arr + (base + d_th) as usize * 8)
    let res: f64 = ffi.fma_f64(v0, w10, v1 * w11)
    return res
}

fn pl2d_lookup2_aniso(arr: usize, base: i64, phi_stride: i64, d_th: i64, w00: f64, w01: f64, w10: f64, w11: f64) -> f64 {
    let a0: f64 = pl2d_lookup2_iso(arr, base, phi_stride, w00, w01)
    let a1: f64 = pl2d_lookup2_iso(arr, base + d_th, phi_stride, w00, w01)
    let res: f64 = ffi.fma_f64(a0, w10, a1 * w11)
    return res
}

fn pl2d_lookup2_t(arr: usize, base: i64, phi_stride: i64, d_th: i64, is_aniso: bool, w00: f64, w01: f64, w10: f64, w11: f64) -> f64 {
    if is_aniso {
        let va: f64 = pl2d_lookup2_aniso(arr, base, phi_stride, d_th, w00, w01, w10, w11)
        return va
    }
    let vi: f64 = pl2d_lookup2_iso(arr, base, d_th, w10, w11)
    return vi
}

fn pl2d_lookup3_iso(arr: usize, base: i64, d_wl: i64, d_th: i64, w10: f64, w11: f64, w20: f64, w21: f64) -> f64 {
    let va: f64 = pl2d_lookup2_iso(arr, base, d_th, w10, w11)
    let vb: f64 = pl2d_lookup2_iso(arr, base + d_wl, d_th, w10, w11)
    let res: f64 = ffi.fma_f64(va, w20, vb * w21)
    return res
}

fn pl2d_lookup3_aniso(arr: usize, base: i64, phi_stride: i64, d_wl: i64, d_th: i64, w00: f64, w01: f64, w10: f64, w11: f64, w20: f64, w21: f64) -> f64 {
    let va: f64 = pl2d_lookup2_aniso(arr, base, phi_stride, d_th, w00, w01, w10, w11)
    let vb: f64 = pl2d_lookup2_aniso(arr, base + d_wl, phi_stride, d_th, w00, w01, w10, w11)
    let res: f64 = ffi.fma_f64(va, w20, vb * w21)
    return res
}

// PiecewiseLinear2D<0>::Evaluate (for ndf, sigma)
fn pl2d_eval0(pl: usize, pos: rec.Vec2f) -> f64 {
    let xs: i32 = mem.load_i32(pl + layout.PL2D_WIDTH)
    let ys: i32 = mem.load_i32(pl + layout.PL2D_HEIGHT)
    let ipx: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_X)
    let ipy: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_Y)
    let data_value: usize = mem.load_usize(pl + layout.PL2D_VALUES)
    let cx: f64 = bss_clamp_nan(pos.x, 0.0, 1.0)
    let cy: f64 = bss_clamp_nan(pos.y, 0.0, 1.0)
    let sx: f64 = cx * ipx
    let sy: f64 = cy * ipy
    let ox0: i32 = sx as i32
    let oy0: i32 = sy as i32
    let xm2: i32 = xs - 2
    let ym2: i32 = ys - 2
    let ox1: i32 = if ox0 < 0 { 0 } else { ox0 }
    let ox: i32 = if ox1 > xm2 { xm2 } else { ox1 }
    let oy1: i32 = if oy0 < 0 { 0 } else { oy0 }
    let oy: i32 = if oy1 > ym2 { ym2 } else { oy1 }
    let w1x_r: f64 = sx - ox as f64
    let w1y_r: f64 = sy - oy as f64
    let w1x: f64 = bss_clamp_nan(w1x_r, 0.0, 1.0)
    let w1y: f64 = bss_clamp_nan(w1y_r, 0.0, 1.0)
    let w0x: f64 = 1.0 - w1x
    let w0y: f64 = 1.0 - w1y
    let xs64: i64 = xs as i64
    let idx: i64 = (oy as i64 * xs64) + ox as i64
    let idx10: i64 = idx + 1
    let idx01: i64 = idx + xs64
    let idx11: i64 = idx01 + 1
    let v00: f64 = mem.load_f64(data_value + idx as usize * 8)
    let v10: f64 = mem.load_f64(data_value + idx10 as usize * 8)
    let v01: f64 = mem.load_f64(data_value + idx01 as usize * 8)
    let v11: f64 = mem.load_f64(data_value + idx11 as usize * 8)
    let r0: f64 = ffi.fma_f64(w0x, v00, w1x * v10)
    let r1: f64 = ffi.fma_f64(w0x, v01, w1x * v11)
    let res: f64 = ffi.fma_f64(w0y, r0, w1y * r1)
    return (res * (ipx * ipy)) as f32 as f64
}

// PiecewiseLinear2D<2>::Evaluate with precomputed (pw0, pw1) on contiguous [phi][theta][y][x]
fn pl2d_eval2_pw(pl: usize, pos: rec.Vec2f, pw0: rec.ParamWeight, pw1: rec.ParamWeight) -> f64 {
    let xs: i32 = mem.load_i32(pl + layout.PL2D_WIDTH)
    let ys: i32 = mem.load_i32(pl + layout.PL2D_HEIGHT)
    let ipx: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_X)
    let ipy: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_Y)
    let esc: f64 = mem.load_f64(pl + layout.PL2D_EVAL_SCALE)
    let sl_sz: i32 = mem.load_i32(pl + layout.PL2D_SLICE_SIZE)
    let n0: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER0_SIZE)
    let n1: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER1_SIZE)
    let data_value: usize = mem.load_usize(pl + layout.PL2D_VALUES)
    let w00: f64 = pw0.weight0
    let w01: f64 = pw0.weight1
    let w10: f64 = pw1.weight0
    let w11: f64 = pw1.weight1
    let cx: f64 = bss_clamp_nan(pos.x, 0.0, 1.0)
    let cy: f64 = bss_clamp_nan(pos.y, 0.0, 1.0)
    let sx: f64 = cx * ipx
    let sy: f64 = cy * ipy
    let ox0: i32 = sx as i32
    let oy0: i32 = sy as i32
    let xm2: i32 = xs - 2
    let ym2: i32 = ys - 2
    let ox1: i32 = if ox0 < 0 { 0 } else { ox0 }
    let ox: i32 = if ox1 > xm2 { xm2 } else { ox1 }
    let oy1: i32 = if oy0 < 0 { 0 } else { oy0 }
    let oy: i32 = if oy1 > ym2 { ym2 } else { oy1 }
    let w1x_r: f64 = sx - ox as f64
    let w1y_r: f64 = sy - oy as f64
    let w1x: f64 = bss_clamp_nan(w1x_r, 0.0, 1.0)
    let w1y: f64 = bss_clamp_nan(w1y_r, 0.0, 1.0)
    let w0x: f64 = 1.0 - w1x
    let w0y: f64 = 1.0 - w1y
    let xs64: i64 = xs as i64
    let sl_sz64: i64 = sl_sz as i64
    let d_th: i64 = if n1 > 1 { sl_sz64 } else { 0 }
    let is_aniso: bool = n0 > 1
    let phi_stride: i64 = sl_sz64 * n1 as i64
    let p0_off: i64 = if is_aniso { pw0.index as i64 * phi_stride } else { 0 }
    let d_base: i64 = p0_off + (pw1.index as i64 * d_th)
    let idx: i64 = (d_base + (oy as i64 * xs64)) + ox as i64
    let idx10: i64 = idx + 1
    let idx01: i64 = idx + xs64
    let idx11: i64 = idx01 + 1
    var v00: f64 = 0.0
    var v10: f64 = 0.0
    var v01: f64 = 0.0
    var v11: f64 = 0.0
    if is_aniso {
        let va00: f64 = pl2d_lookup2_aniso(data_value, idx, phi_stride, d_th, w00, w01, w10, w11)
        let va10: f64 = pl2d_lookup2_aniso(data_value, idx10, phi_stride, d_th, w00, w01, w10, w11)
        let va01: f64 = pl2d_lookup2_aniso(data_value, idx01, phi_stride, d_th, w00, w01, w10, w11)
        let va11: f64 = pl2d_lookup2_aniso(data_value, idx11, phi_stride, d_th, w00, w01, w10, w11)
        v00 = va00
        v10 = va10
        v01 = va01
        v11 = va11
    } else {
        let vi00: f64 = pl2d_lookup2_iso(data_value, idx, d_th, w10, w11)
        let vi10: f64 = pl2d_lookup2_iso(data_value, idx10, d_th, w10, w11)
        let vi01: f64 = pl2d_lookup2_iso(data_value, idx01, d_th, w10, w11)
        let vi11: f64 = pl2d_lookup2_iso(data_value, idx11, d_th, w10, w11)
        v00 = vi00
        v10 = vi10
        v01 = vi01
        v11 = vi11
    }
    let r0: f64 = ffi.fma_f64(w0x, v00, w1x * v10)
    let r1: f64 = ffi.fma_f64(w0x, v01, w1x * v11)
    let raw: f64 = ffi.fma_f64(w0y, r0, w1y * r1)
    return (raw * esc) as f32 as f64
}

// PiecewiseLinear2D<3>::Evaluate across 4 wavelengths on transposed [phi][y][x][wl][theta]
// Use the stored wavelength knots and shared angular weights (pw0, pw1).
fn pl2d_eval3_spec4_pw(pl: usize, pos: rec.Vec2f, pw0: rec.ParamWeight, pw1: rec.ParamWeight, lams: rec.F64x4) -> rec.F64x4 {
    let xs: i32 = mem.load_i32(pl + layout.PL2D_WIDTH)
    let ys: i32 = mem.load_i32(pl + layout.PL2D_HEIGHT)
    let ipx: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_X)
    let ipy: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_Y)
    let sl_sz: i32 = mem.load_i32(pl + layout.PL2D_SLICE_SIZE)
    let n0: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER0_SIZE)
    let n1: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER1_SIZE)
    let n2: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER2_SIZE)
    let pv2: usize = mem.load_usize(pl + layout.PL2D_PARAMETERS2)
    let data_value: usize = mem.load_usize(pl + layout.PL2D_VALUES)
    let w00: f64 = pw0.weight0
    let w01: f64 = pw0.weight1
    let w10: f64 = pw1.weight0
    let w11: f64 = pw1.weight1
    let cx: f64 = bss_clamp_nan(pos.x, 0.0, 1.0)
    let cy: f64 = bss_clamp_nan(pos.y, 0.0, 1.0)
    let sx: f64 = cx * ipx
    let sy: f64 = cy * ipy
    let ox0: i32 = sx as i32
    let oy0: i32 = sy as i32
    let xm2: i32 = xs - 2
    let ym2: i32 = ys - 2
    let ox1: i32 = if ox0 < 0 { 0 } else { ox0 }
    let ox: i32 = if ox1 > xm2 { xm2 } else { ox1 }
    let oy1: i32 = if oy0 < 0 { 0 } else { oy0 }
    let oy: i32 = if oy1 > ym2 { ym2 } else { oy1 }
    let w1x_r: f64 = sx - ox as f64
    let w1y_r: f64 = sy - oy as f64
    let w1x: f64 = bss_clamp_nan(w1x_r, 0.0, 1.0)
    let w1y: f64 = bss_clamp_nan(w1y_r, 0.0, 1.0)
    let w0x: f64 = 1.0 - w1x
    let w0y: f64 = 1.0 - w1y
    let nth64: i64 = n1 as i64
    let d_th: i64 = if n1 > 1 { 1 } else { 0 }
    let d_wl: i64 = if n2 > 1 { nth64 } else { 0 }
    let is_aniso: bool = n0 > 1
    let cell_stride: i64 = n2 as i64 * nth64
    let y_stride: i64 = xs as i64 * cell_stride
    let phi_stride: i64 = sl_sz as i64 * cell_stride
    let p0_off: i64 = if is_aniso { pw0.index as i64 * phi_stride } else { 0 }
    let d_base: i64 = p0_off + pw1.index as i64
    let row_off: i64 = oy as i64 * y_stride
    let col_off: i64 = ox as i64 * cell_stride
    let c00: i64 = (d_base + row_off) + col_off
    let c10: i64 = c00 + cell_stride
    let c01: i64 = c00 + y_stride
    let c11: i64 = c01 + cell_stride
    var k: i32 = 0
    var acc: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var acc1: rec.F64x4 = rec.zero_f64x4()
    loop {
        let pw2: rec.ParamWeight = measured_param_weights(pv2, n2, vec.at_f64x4(lams, k as i32), false)
        let w20: f64 = pw2.weight0
        let w21: f64 = pw2.weight1
        let wl_off: i64 = pw2.index as i64 * nth64
        let i00: i64 = c00 + wl_off
        let i10: i64 = c10 + wl_off
        let i01: i64 = c01 + wl_off
        let i11: i64 = c11 + wl_off
        var v00: f64 = 0.0
        var v10: f64 = 0.0
        var v01: f64 = 0.0
        var v11: f64 = 0.0
        if is_aniso {
            let va00: f64 = pl2d_lookup3_aniso(data_value, i00, phi_stride, d_wl, d_th, w00, w01, w10, w11, w20, w21)
            let va10: f64 = pl2d_lookup3_aniso(data_value, i10, phi_stride, d_wl, d_th, w00, w01, w10, w11, w20, w21)
            let va01: f64 = pl2d_lookup3_aniso(data_value, i01, phi_stride, d_wl, d_th, w00, w01, w10, w11, w20, w21)
            let va11: f64 = pl2d_lookup3_aniso(data_value, i11, phi_stride, d_wl, d_th, w00, w01, w10, w11, w20, w21)
            v00 = va00
            v10 = va10
            v01 = va01
            v11 = va11
        } else {
            let vi00: f64 = pl2d_lookup3_iso(data_value, i00, d_wl, d_th, w10, w11, w20, w21)
            let vi10: f64 = pl2d_lookup3_iso(data_value, i10, d_wl, d_th, w10, w11, w20, w21)
            let vi01: f64 = pl2d_lookup3_iso(data_value, i01, d_wl, d_th, w10, w11, w20, w21)
            let vi11: f64 = pl2d_lookup3_iso(data_value, i11, d_wl, d_th, w10, w11, w20, w21)
            v00 = vi00
            v10 = vi10
            v01 = vi01
            v11 = vi11
        }
        let r0: f64 = ffi.fma_f64(w0x, v00, w1x * v10)
        let r1: f64 = ffi.fma_f64(w0x, v01, w1x * v11)
        let val: f64 = ffi.fma_f64(w0y, r0, w1y * r1)
        let scaled_rounded: f64 = (val * (ipx * ipy)) as f32 as f64
        let val_pos: bool = scaled_rounded > 0.0
        let val_cl: f64 = if val_pos && (scaled_rounded < mem.f64_from_bits(0x7ff0000000000000)) { scaled_rounded } else { 0.0 }
        acc1 = vec.replace_f64x4(acc, val_cl, k as i32)
        let k1: i32 = k + 1
        if !(k1 < 4) {
            break
        }
        k = k1
        acc = acc1
    }
    return acc1
}

// PiecewiseLinear2D<2>::Sample with precomputed (pw0, pw1) on contiguous [phi][theta][y][x] layout
// Branchless row_bs / col_bs (iso/aniso hoisted out of loop; 4-byte contiguous x stride for L1-dense col_bs.)
fn pl2d_sample2_pw(pl: usize, sample_in: rec.Vec2f, pw0: rec.ParamWeight, pw1: rec.ParamWeight) -> rec.PLSample {
    let xs: i32 = mem.load_i32(pl + layout.PL2D_WIDTH)
    let ys: i32 = mem.load_i32(pl + layout.PL2D_HEIGHT)
    let patch_x: f64 = mem.load_f64(pl + layout.PL2D_PATCH_X)
    let patch_y: f64 = mem.load_f64(pl + layout.PL2D_PATCH_Y)
    let esc: f64 = mem.load_f64(pl + layout.PL2D_EVAL_SCALE)
    let sl_sz: i32 = mem.load_i32(pl + layout.PL2D_SLICE_SIZE)
    let n0: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER0_SIZE)
    let n1: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER1_SIZE)
    let data_value: usize = mem.load_usize(pl + layout.PL2D_VALUES)
    let mcdf: usize = mem.load_usize(pl + layout.PL2D_MARGINAL_CDF)
    let ccdf: usize = mem.load_usize(pl + layout.PL2D_CONDITIONAL_CDF)
    let sx0: f64 = bss_clamp_nan(sample_in.x, 1.1102230246251565e-16, 0.9999999999999999)
    let sy0: f64 = bss_clamp_nan(sample_in.y, 1.1102230246251565e-16, 0.9999999999999999)
    let w00: f64 = pw0.weight0
    let w01: f64 = pw0.weight1
    let w10: f64 = pw1.weight0
    let w11: f64 = pw1.weight1
    let xs64: i64 = xs as i64
    let ys64: i64 = ys as i64
    let sl_sz64: i64 = sl_sz as i64
    let nth64: i64 = n1 as i64
    let idx0_64: i64 = pw0.index as i64
    let idx1_64: i64 = pw1.index as i64
    let gt1: bool = n1 > 1
    let d_th: i64 = if gt1 { sl_sz64 } else { 0 }
    let m_th: i64 = if gt1 { ys64 } else { 0 }
    let is_aniso: bool = n0 > 1
    let m_phi_stride: i64 = ys64 * nth64
    let mp0_off: i64 = if is_aniso { idx0_64 * m_phi_stride } else { 0 }
    let m_base: i64 = mp0_off + (idx1_64 * m_th)
    let phi_stride: i64 = sl_sz64 * nth64
    let dp0_off: i64 = if is_aniso { idx0_64 * phi_stride } else { 0 }
    let d_base: i64 = dp0_off + (idx1_64 * d_th)
    let ym2: i32 = ys - 2
    var r_fi: i32 = 0
    if is_aniso {
        var ra_sz: i32 = ym2
        var ra_fi: i32 = 1
        loop {
            if !(ra_sz > 0) {
                r_fi = ra_fi
                break
            }
            let ra_half: i32 = (ra_sz as u32 >> 1 as u32) as i32
            let ra_mid: i32 = ra_fi + ra_half
            let ra_mv: f64 = pl2d_lookup2_aniso(mcdf, m_base + ra_mid as i64, m_phi_stride, m_th, w00, w01, w10, w11)
            let ra_lt: bool = ra_mv as f32 as f64 < sy0
            let ra_m1: i32 = ra_mid + 1
            let ra_rem: i32 = ra_sz - (ra_half + 1)
            let ra_fi_n: i32 = if ra_lt { ra_m1 } else { ra_fi }
            let ra_sz_n: i32 = if ra_lt { ra_rem } else { ra_half }
            ra_sz = ra_sz_n
            ra_fi = ra_fi_n
        }
    } else {
        let m_p0: usize = mcdf + m_base as usize * 8
        let m_p1: usize = m_p0 + m_th as usize * 8
        var ri_sz: i32 = ym2
        var ri_fi: i32 = 1
        loop {
            if !(ri_sz > 0) {
                r_fi = ri_fi
                break
            }
            let ri_half: i32 = (ri_sz as u32 >> 1 as u32) as i32
            let ri_mid: i32 = ri_fi + ri_half
            let ri_mid64: i64 = ri_mid as i64
            let ri_v0: f64 = mem.load_f64(m_p0 + ri_mid64 as usize * 8)
            let ri_v1: f64 = mem.load_f64(m_p1 + ri_mid64 as usize * 8)
            let ri_mv: f64 = ffi.fma_f64(ri_v0, w10, ri_v1 * w11)
            let ri_lt: bool = ri_mv as f32 as f64 < sy0
            let ri_m1: i32 = ri_mid + 1
            let ri_rem: i32 = ri_sz - (ri_half + 1)
            let ri_fi_n: i32 = if ri_lt { ri_m1 } else { ri_fi }
            let ri_sz_n: i32 = if ri_lt { ri_rem } else { ri_half }
            ri_sz = ri_sz_n
            ri_fi = ri_fi_n
        }
    }
    let row_raw: i32 = r_fi - 1
    let row_c0: i32 = if row_raw < 0 { 0 } else { row_raw }
    let row: i32 = if row_c0 > ym2 { ym2 } else { row_c0 }
    let row64: i64 = row as i64
    let m_rv: f64 = pl2d_lookup2_t(mcdf, m_base + row64, m_phi_stride, m_th, is_aniso, w00, w01, w10, w11)
    let sy_rem: f64 = sy0 - m_rv as f32 as f64
    let off: i64 = d_base + (row64 * xs64)
    let r0_i: i64 = off + (xs64 - 1)
    let r1_i: i64 = r0_i + xs64
    let r0: f64 = pl2d_lookup2_t(ccdf, r0_i, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let r1: f64 = pl2d_lookup2_t(ccdf, r1_i, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let r_diff: f64 = r0 - r1
    let r_sum: f64 = r0 + r1
    let r_adiff: f64 = ffi.fabs_f64(r_diff)
    let r_const: bool = r_adiff < (9.999999747378752e-5 * r_sum)
    let ry_lin_n: f64 = 2.0 * sy_rem
    let r0_sq: f64 = r0 * r0
    let ry_sq: f64 = ffi.lml_safe_sqrt_f64(r0_sq - (ry_lin_n * r_diff))
    let ry_num: f64 = if r_const { ry_lin_n } else { r0 - ry_sq }
    let ry_den: f64 = if r_const { r_sum } else { r_diff }
    if !(ry_den < 0.0 || ry_den > 0.0) {
        return rec.zero_plsample()
    }
    let sy: f64 = bss_clamp_nan(ry_num / ry_den, 0.0, 1.0)
    let omsy: f64 = 1.0 - sy
    let r1_sy: f64 = sy * r1
    let sx_t: f64 = sx0 * (r1_sy + (omsy * r0))
    let xm2: i32 = xs - 2
    var c_fi: i32 = 0
    if is_aniso {
        var ca_sz: i32 = xm2
        var ca_fi: i32 = 1
        loop {
            if !(ca_sz > 0) {
                c_fi = ca_fi
                break
            }
            let ca_half: i32 = (ca_sz as u32 >> 1 as u32) as i32
            let ca_mid: i32 = ca_fi + ca_half
            let ca_i0: i64 = off + ca_mid as i64
            let ca_i1: i64 = ca_i0 + xs64
            let cva0: f64 = pl2d_lookup2_aniso(ccdf, ca_i0, phi_stride, d_th, w00, w01, w10, w11)
            let cva1: f64 = pl2d_lookup2_aniso(ccdf, ca_i1, phi_stride, d_th, w00, w01, w10, w11)
            let cva1_s: f64 = sy * cva1 as f32 as f64
            let cmva_rounded: f64 = (cva1_s + (omsy * cva0 as f32 as f64)) as f32 as f64
            let ca_lt: bool = cmva_rounded < sx_t
            let ca_m1: i32 = ca_mid + 1
            let ca_rem: i32 = ca_sz - (ca_half + 1)
            let ca_fi_n: i32 = if ca_lt { ca_m1 } else { ca_fi }
            let ca_sz_n: i32 = if ca_lt { ca_rem } else { ca_half }
            ca_sz = ca_sz_n
            ca_fi = ca_fi_n
        }
    } else {
        let c_r0_t0: usize = ccdf + off as usize * 8
        let c_r0_t1: usize = c_r0_t0 + d_th as usize * 8
        let c_r1_t0: usize = c_r0_t0 + xs64 as usize * 8
        let c_r1_t1: usize = c_r1_t0 + d_th as usize * 8
        var ci_sz: i32 = xm2
        var ci_fi: i32 = 1
        loop {
            if !(ci_sz > 0) {
                c_fi = ci_fi
                break
            }
            let ci_half: i32 = (ci_sz as u32 >> 1 as u32) as i32
            let ci_mid: i32 = ci_fi + ci_half
            let ci_mid64: i64 = ci_mid as i64
            let cv_00: f64 = mem.load_f64(c_r0_t0 + ci_mid64 as usize * 8)
            let cv_01: f64 = mem.load_f64(c_r0_t1 + ci_mid64 as usize * 8)
            let cv_10: f64 = mem.load_f64(c_r1_t0 + ci_mid64 as usize * 8)
            let cv_11: f64 = mem.load_f64(c_r1_t1 + ci_mid64 as usize * 8)
            let cvi0: f64 = ffi.fma_f64(cv_00, w10, cv_01 * w11)
            let cvi1: f64 = ffi.fma_f64(cv_10, w10, cv_11 * w11)
            let cvi1_s: f64 = sy * cvi1 as f32 as f64
            let cmvi_rounded: f64 = (cvi1_s + (omsy * cvi0 as f32 as f64)) as f32 as f64
            let ci_lt: bool = cmvi_rounded < sx_t
            let ci_m1: i32 = ci_mid + 1
            let ci_rem: i32 = ci_sz - (ci_half + 1)
            let ci_fi_n: i32 = if ci_lt { ci_m1 } else { ci_fi }
            let ci_sz_n: i32 = if ci_lt { ci_rem } else { ci_half }
            ci_sz = ci_sz_n
            ci_fi = ci_fi_n
        }
    }
    let col_raw: i32 = c_fi - 1
    let col_c0: i32 = if col_raw < 0 { 0 } else { col_raw }
    let col: i32 = if col_c0 > xm2 { xm2 } else { col_c0 }
    let off_c: i64 = off + col as i64
    let off_c_y: i64 = off_c + xs64
    let fc0: f64 = pl2d_lookup2_t(ccdf, off_c, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let fc1: f64 = pl2d_lookup2_t(ccdf, off_c_y, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let fc1_s: f64 = sy * fc1 as f32 as f64
    let sx_rem: f64 = sx_t - (fc1_s + (omsy * fc0 as f32 as f64)) as f32 as f64
    let off_c1: i64 = off_c + 1
    let off_cy1: i64 = off_c_y + 1
    let v00: f64 = pl2d_lookup2_t(data_value, off_c, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let v10: f64 = pl2d_lookup2_t(data_value, off_c1, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let v01: f64 = pl2d_lookup2_t(data_value, off_c_y, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let v11: f64 = pl2d_lookup2_t(data_value, off_cy1, phi_stride, d_th, is_aniso, w00, w01, w10, w11)
    let c0: f64 = ffi.fma_f64(omsy, v00, sy * v01)
    let c1: f64 = ffi.fma_f64(omsy, v10, sy * v11)
    let c_diff: f64 = c0 - c1
    let c_sum: f64 = c0 + c1
    let c_adiff: f64 = ffi.fabs_f64(c_diff)
    let c_const: bool = c_adiff < (9.999999747378752e-5 * c_sum)
    let cx_lin_n: f64 = 2.0 * sx_rem
    let c0_sq: f64 = c0 * c0
    let cx_sq: f64 = ffi.lml_safe_sqrt_f64(c0_sq - (cx_lin_n * c_diff))
    let cx_num: f64 = if c_const { cx_lin_n } else { c0 - cx_sq }
    let cx_den: f64 = if c_const { c_sum } else { c_diff }
    if !(cx_den < 0.0 || cx_den > 0.0) {
        return rec.zero_plsample()
    }
    let sx: f64 = bss_clamp_nan(cx_num / cx_den, 0.0, 1.0)
    let omsx: f64 = 1.0 - sx
    let px_c: f64 = col as f64 + sx
    let py_r: f64 = row as f64 + sy
    let out_x: f64 = px_c * patch_x
    let out_y: f64 = py_r * patch_y
    let sx_c1: f64 = sx * c1
    let pdf: f64 = (sx_c1 + (omsx * c0)) * esc
    let v2_0: rec.Vec2f = rec.Vec2f { x: out_x, y: 0.0 }
    let v2: rec.Vec2f = vec.with_vec2f_1(v2_0, out_y)
    let res0: rec.PLSample = rec.PLSample { point: v2, density: 0.0 }
    let res: rec.PLSample = vec.with_plsample_1(res0, pdf)
    return res
}

// PiecewiseLinear2D<2>::Invert with precomputed (pw0, pw1) on contiguous [phi][theta][y][x] layout
fn pl2d_invert2_pw(pl: usize, sample_in: rec.Vec2f, pw0: rec.ParamWeight, pw1: rec.ParamWeight) -> rec.PLSample {
    let xs: i32 = mem.load_i32(pl + layout.PL2D_WIDTH)
    let ys: i32 = mem.load_i32(pl + layout.PL2D_HEIGHT)
    let ipx: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_X)
    let ipy: f64 = mem.load_f64(pl + layout.PL2D_INVERSE_PATCH_Y)
    let esc: f64 = mem.load_f64(pl + layout.PL2D_EVAL_SCALE)
    let sl_sz: i32 = mem.load_i32(pl + layout.PL2D_SLICE_SIZE)
    let n0: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER0_SIZE)
    let n1: i32 = mem.load_i32(pl + layout.PL2D_PARAMETER1_SIZE)
    let data_value: usize = mem.load_usize(pl + layout.PL2D_VALUES)
    let mcdf: usize = mem.load_usize(pl + layout.PL2D_MARGINAL_CDF)
    let ccdf: usize = mem.load_usize(pl + layout.PL2D_CONDITIONAL_CDF)
    let w00: f64 = pw0.weight0
    let w01: f64 = pw0.weight1
    let w10: f64 = pw1.weight0
    let w11: f64 = pw1.weight1
    let cx: f64 = bss_clamp_nan(sample_in.x, 0.0, 1.0)
    let cy: f64 = bss_clamp_nan(sample_in.y, 0.0, 1.0)
    let sx: f64 = cx * ipx
    let sy: f64 = cy * ipy
    let px0: i32 = sx as i32
    let py0: i32 = sy as i32
    let xm2: i32 = xs - 2
    let ym2: i32 = ys - 2
    let px1: i32 = if px0 < 0 { 0 } else { px0 }
    let px: i32 = if px1 > xm2 { xm2 } else { px1 }
    let py1: i32 = if py0 < 0 { 0 } else { py0 }
    let py: i32 = if py1 > ym2 { ym2 } else { py1 }
    let fx_r: f64 = sx - px as f64
    let fy_r: f64 = sy - py as f64
    let fx: f64 = bss_clamp_nan(fx_r, 0.0, 1.0)
    let fy: f64 = bss_clamp_nan(fy_r, 0.0, 1.0)
    let omfx: f64 = 1.0 - fx
    let omfy: f64 = 1.0 - fy
    let xs64: i64 = xs as i64
    let ys64: i64 = ys as i64
    let sl_sz64: i64 = sl_sz as i64
    let nth64: i64 = n1 as i64
    let py64: i64 = py as i64
    let idx0_64: i64 = pw0.index as i64
    let idx1_64: i64 = pw1.index as i64
    let gt1: bool = n1 > 1
    let d_th: i64 = if gt1 { sl_sz64 } else { 0 }
    let m_th: i64 = if gt1 { ys64 } else { 0 }
    let is_aniso: bool = n0 > 1
    let m_phi_stride: i64 = ys64 * nth64
    let mp0_off: i64 = if is_aniso { idx0_64 * m_phi_stride } else { 0 }
    let m_base: i64 = mp0_off + (idx1_64 * m_th)
    let phi_stride: i64 = sl_sz64 * nth64
    let dp0_off: i64 = if is_aniso { idx0_64 * phi_stride } else { 0 }
    let d_base: i64 = dp0_off + (idx1_64 * d_th)
    let row_off: i64 = d_base + (py64 * xs64)
    let off: i64 = row_off + px as i64
    let off1: i64 = off + 1
    let off_y: i64 = off + xs64
    let off_y1: i64 = off_y + 1
    let r0_i: i64 = row_off + (xs64 - 1)
    let r1_i: i64 = r0_i + xs64
    let moff: i64 = m_base + py64
    var v00: f64 = 0.0
    var v10: f64 = 0.0
    var v01: f64 = 0.0
    var v11: f64 = 0.0
    var cv0: f64 = 0.0
    var cv1: f64 = 0.0
    var r0: f64 = 0.0
    var r1: f64 = 0.0
    var mc: f64 = 0.0
    if is_aniso {
        let va00: f64 = pl2d_lookup2_aniso(data_value, off, phi_stride, d_th, w00, w01, w10, w11)
        let va10: f64 = pl2d_lookup2_aniso(data_value, off1, phi_stride, d_th, w00, w01, w10, w11)
        let va01: f64 = pl2d_lookup2_aniso(data_value, off_y, phi_stride, d_th, w00, w01, w10, w11)
        let va11: f64 = pl2d_lookup2_aniso(data_value, off_y1, phi_stride, d_th, w00, w01, w10, w11)
        let cva0: f64 = pl2d_lookup2_aniso(ccdf, off, phi_stride, d_th, w00, w01, w10, w11)
        let cva1: f64 = pl2d_lookup2_aniso(ccdf, off_y, phi_stride, d_th, w00, w01, w10, w11)
        let ra0: f64 = pl2d_lookup2_aniso(ccdf, r0_i, phi_stride, d_th, w00, w01, w10, w11)
        let ra1: f64 = pl2d_lookup2_aniso(ccdf, r1_i, phi_stride, d_th, w00, w01, w10, w11)
        let mca: f64 = pl2d_lookup2_aniso(mcdf, moff, m_phi_stride, m_th, w00, w01, w10, w11)
        v00 = va00
        v10 = va10
        v01 = va01
        v11 = va11
        cv0 = cva0
        cv1 = cva1
        r0 = ra0
        r1 = ra1
        mc = mca
    } else {
        let vi00: f64 = pl2d_lookup2_iso(data_value, off, d_th, w10, w11)
        let vi10: f64 = pl2d_lookup2_iso(data_value, off1, d_th, w10, w11)
        let vi01: f64 = pl2d_lookup2_iso(data_value, off_y, d_th, w10, w11)
        let vi11: f64 = pl2d_lookup2_iso(data_value, off_y1, d_th, w10, w11)
        let cvi0: f64 = pl2d_lookup2_iso(ccdf, off, d_th, w10, w11)
        let cvi1: f64 = pl2d_lookup2_iso(ccdf, off_y, d_th, w10, w11)
        let ri0: f64 = pl2d_lookup2_iso(ccdf, r0_i, d_th, w10, w11)
        let ri1: f64 = pl2d_lookup2_iso(ccdf, r1_i, d_th, w10, w11)
        let mci: f64 = pl2d_lookup2_iso(mcdf, moff, m_th, w10, w11)
        v00 = vi00
        v10 = vi10
        v01 = vi01
        v11 = vi11
        cv0 = cvi0
        cv1 = cvi1
        r0 = ri0
        r1 = ri1
        mc = mci
    }
    let c0: f64 = ffi.fma_f64(omfy, v00, fy * v01)
    let c1: f64 = ffi.fma_f64(omfy, v10, fy * v11)
    let pdf_raw: f64 = ffi.fma_f64(omfx, c0, fx * c1)
    let cdiff: f64 = c1 - c0
    let x0: f64 = fx * (c0 + ((0.5 * fx) * cdiff))
    let fy_cv1: f64 = fy * cv1
    let x1: f64 = x0 + (fy_cv1 + (omfy * cv0))
    let fy_r1: f64 = fy * r1
    let row_int: f64 = fy_r1 + (omfy * r0)
    let ri_ok: bool = row_int > 0.0
    let out_x: f64 = bss_clamp_nan(if ri_ok { x1 / row_int } else { 0.0 }, 0.0, 1.0)
    let rdiff: f64 = r1 - r0
    let out_y: f64 = bss_clamp_nan((fy * (r0 + ((0.5 * fy) * rdiff))) + mc, 0.0, 1.0)
    let pdf: f64 = pdf_raw * esc
    let v2_0: rec.Vec2f = rec.Vec2f { x: out_x, y: 0.0 }
    let v2: rec.Vec2f = vec.with_vec2f_1(v2_0, out_y)
    let res0: rec.PLSample = rec.PLSample { point: v2, density: 0.0 }
    let res: rec.PLSample = vec.with_plsample_1(res0, pdf)
    return res
}

fn rgl_bsdf_f_and_pdf(rgl: usize, wo_in: rec.Vec3f, wi_in: rec.Vec3f, lams: rec.F64x4, out_pdf: usize) -> rec.F64x4 {
    let has_pdf: bool = out_pdf != 0
    let woz0: f64 = wo_in.z
    if (woz0 * wi_in.z) > 0.0 {
        let neg_wo: bool = woz0 < 0.0
        let wo_neg: rec.Vec3f = linalg_shims.vec3_neg(wo_in)
        let wi_neg: rec.Vec3f = linalg_shims.vec3_neg(wi_in)
        let wo: rec.Vec3f = if neg_wo { wo_neg } else { wo_in }
        let wi: rec.Vec3f = if neg_wo { wi_neg } else { wi_in }
        let wox: f64 = wo.x
        let woy: f64 = wo.y
        let woz: f64 = wo.z
        let wiz: f64 = wi.z
        let hx: f64 = wi.x + wox
        let hy: f64 = wi.y + woy
        let hz: f64 = wiz + woz
        let h2a: f64 = hx * hx
        let h2b: f64 = h2a + (hy * hy)
        let hl: f64 = ffi.sqrt_f64(h2b + (hz * hz))
        let hl_ok0: bool = hl > 0.0
        if hl_ok0 && (hl < mem.f64_from_bits(0x7ff0000000000000)) {
            let ihl: f64 = 1.0 / hl
            let wmx: f64 = hx * ihl
            let wmy: f64 = hy * ihl
            let wmz: f64 = hz * ihl
            let theta_o: f64 = float_bits.safe_acosf(woz)
            let phi_o: f64 = ffi.lml_atan2(woy, wox)
            let theta_m: f64 = float_bits.safe_acosf(wmz)
            let phi_m: f64 = ffi.lml_atan2(wmy, wmx)
            let iso: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_ISOTROPIC)
            let n_phi: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_N_PHI)
            let n_th: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_N_THETA)
            let phi_arr: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_PHI)
            let th_arr: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_THETA)
            let pw0: rec.ParamWeight = measured_param_weights(phi_arr, n_phi, phi_o, false)
            let pw1: rec.ParamWeight = measured_param_weights(th_arr, n_th, theta_o, false)
            let is_iso: bool = iso != 0
            let phi_m_use: f64 = if is_iso { phi_m - phi_o } else { phi_m }
            let uwo_x: f64 = rgl_theta2u(theta_o)
            let uwo_y: f64 = rgl_phi2u(phi_o)
            let uwo0: rec.Vec2f = rec.Vec2f { x: uwo_x, y: 0.0 }
            let u_wo: rec.Vec2f = vec.with_vec2f_1(uwo0, uwo_y)
            let uwm_x: f64 = rgl_theta2u(theta_m)
            let uwm_y0: f64 = rgl_phi2u(phi_m_use)
            let uwm_yf: f64 = ffi.floor_f64(uwm_y0)
            let uwm_y: f64 = uwm_y0 - uwm_yf
            let uwm0: rec.Vec2f = rec.Vec2f { x: uwm_x, y: 0.0 }
            let u_wm: rec.Vec2f = vec.with_vec2f_1(uwm0, uwm_y)
            let pl_lm: usize = rgl + layout.RGL_BSDF_DATA_LUMINANCE
            let ui: rec.PLSample = pl2d_invert2_pw(rgl + layout.RGL_BSDF_DATA_VNDF, u_wm, pw0, pw1)
            let ui_p: rec.Vec2f = ui.point
            let vndf_pdf: f64 = ui.density
            let fr: rec.F64x4 = pl2d_eval3_spec4_pw(rgl + layout.RGL_BSDF_DATA_SPECTRA, ui_p, pw0, pw1, lams)
            let ndf_v: f64 = pl2d_eval0(rgl + layout.RGL_BSDF_DATA_NDF, u_wm)
            let sig_v: f64 = pl2d_eval0(rgl + layout.RGL_BSDF_DATA_SIGMA, u_wo)
            let den: f64 = (4.0 * sig_v) * wiz
            let d_pos: bool = den > 0.0
            let d_fin: bool = den < mem.f64_from_bits(0x7ff0000000000000)
            let n_ge0: bool = ndf_v >= 0.0
            let n_fin: bool = ndf_v < mem.f64_from_bits(0x7ff0000000000000)
            let ok0: bool = d_pos && d_fin
            let f_ok: bool = ok0 && (n_ge0 && n_fin)
            let vsc: rec.F64x4 = splat4_b(if f_ok { ndf_v / den } else { 0.0 })
            let f_res: rec.F64x4 = vec.fmul_f64x4(fr, vsc)
            if !has_pdf {
                return f_res
            }
            let lum_pdf: f64 = pl2d_eval2_pw(pl_lm, ui_p, pw0, pw1)
            let wmx2: f64 = wmx * wmx
            let sin_m: f64 = ffi.sqrt_f64(wmx2 + (wmy * wmy))
            let d0: f64 = wox * wmx
            let d1: f64 = d0 + (woy * wmy)
            let dot_om: f64 = d1 + (woz * wmz)
            let j1: f64 = (19.739208802178716 * uwm_x) * sin_m
            let j_cl: f64 = if j1 > 1e-06 { j1 } else { 1e-06 }
            let jac: f64 = (4.0 * dot_om) * j_cl
            let jac_ok: bool = jac > 0.0
            let p_div: f64 = (vndf_pdf * lum_pdf) / jac
            let p_pos: bool = p_div > 0.0
            let p_fin: bool = p_div < mem.f64_from_bits(0x7ff0000000000000)
            let p_out: f64 = if (jac_ok && p_pos) && p_fin { p_div } else { 0.0 }
            mem.store_f64(out_pdf, p_out)
            return f_res
        }
    }
    if !has_pdf {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    mem.store_f64(out_pdf, 0.0)
    return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
}

fn rgl_bsdf_f(rgl: usize, wo_in: rec.Vec3f, wi_in: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let res: rec.F64x4 = rgl_bsdf_f_and_pdf(rgl, wo_in, wi_in, lams, 0)
    return res
}

fn rgl_bsdf_pdf(rgl: usize, wo_in: rec.Vec3f, wi_in: rec.Vec3f) -> f64 {
    let woz0: f64 = wo_in.z
    if !((woz0 * wi_in.z) > 0.0) {
        return 0.0
    }
    let neg_wo: bool = woz0 < 0.0
    let wo_neg: rec.Vec3f = linalg_shims.vec3_neg(wo_in)
    let wi_neg: rec.Vec3f = linalg_shims.vec3_neg(wi_in)
    let wo: rec.Vec3f = if neg_wo { wo_neg } else { wo_in }
    let wi: rec.Vec3f = if neg_wo { wi_neg } else { wi_in }
    let wox: f64 = wo.x
    let woy: f64 = wo.y
    let woz: f64 = wo.z
    let hx: f64 = wi.x + wox
    let hy: f64 = wi.y + woy
    let hz: f64 = wi.z + woz
    let h2a: f64 = hx * hx
    let h2b: f64 = h2a + (hy * hy)
    let hl: f64 = ffi.sqrt_f64(h2b + (hz * hz))
    let hl_ok0: bool = hl > 0.0
    if !(hl_ok0 && (hl < mem.f64_from_bits(0x7ff0000000000000))) {
        return 0.0
    }
    let ihl: f64 = 1.0 / hl
    let wmx: f64 = hx * ihl
    let wmy: f64 = hy * ihl
    let wmz: f64 = hz * ihl
    let theta_o: f64 = float_bits.safe_acosf(woz)
    let theta_m: f64 = float_bits.safe_acosf(wmz)
    let iso: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_ISOTROPIC)
    let n_phi: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_N_PHI)
    let n_th: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_N_THETA)
    let th_arr: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_THETA)
    let pw1: rec.ParamWeight = measured_param_weights(th_arr, n_th, theta_o, false)
    let is_iso: bool = iso != 0
    var pw0: rec.ParamWeight = rec.zero_param_weight()
    var phi_m_use: f64 = 0.0
    if is_iso && (n_phi <= 1) {
        let wox2: f64 = wox * wox
        let wo_xy0: bool = (wox2 + (woy * woy)) <= 0.0
        let wox_u: f64 = if wo_xy0 { 1.0 } else { wox }
        let woy_u: f64 = if wo_xy0 { 0.0 } else { woy }
        let ry_0: f64 = -wmx * woy_u
        let ry: f64 = ry_0 + (wmy * wox_u)
        let rx_0: f64 = wmx * wox_u
        let phi_rel: f64 = ffi.lml_atan2(ry, rx_0 + (wmy * woy_u))
        pw0 = rec.ParamWeight { index: 0, weight0: 1.0, weight1: 0.0 }
        phi_m_use = phi_rel
    } else {
        let phi_o: f64 = ffi.lml_atan2(woy, wox)
        let phi_m: f64 = ffi.lml_atan2(wmy, wmx)
        let phi_arr: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_PHI)
        let pw0_a: rec.ParamWeight = measured_param_weights(phi_arr, n_phi, phi_o, false)
        let phi_m_a: f64 = if is_iso { phi_m - phi_o } else { phi_m }
        pw0 = pw0_a
        phi_m_use = phi_m_a
    }
    let uwm_x: f64 = rgl_theta2u(theta_m)
    let uwm_y0: f64 = rgl_phi2u(phi_m_use)
    let uwm_yf: f64 = ffi.floor_f64(uwm_y0)
    let uwm_y: f64 = uwm_y0 - uwm_yf
    let uwm0: rec.Vec2f = rec.Vec2f { x: uwm_x, y: 0.0 }
    let u_wm: rec.Vec2f = vec.with_vec2f_1(uwm0, uwm_y)
    let ui: rec.PLSample = pl2d_invert2_pw(rgl + layout.RGL_BSDF_DATA_VNDF, u_wm, pw0, pw1)
    let vndf_pdf: f64 = ui.density
    let lum_pdf: f64 = pl2d_eval2_pw(rgl + layout.RGL_BSDF_DATA_LUMINANCE, ui.point, pw0, pw1)
    let wmx2: f64 = wmx * wmx
    let sin_m: f64 = ffi.sqrt_f64(wmx2 + (wmy * wmy))
    let d0: f64 = wox * wmx
    let d1: f64 = d0 + (woy * wmy)
    let dot_om: f64 = d1 + (woz * wmz)
    let j1: f64 = (19.739208802178716 * uwm_x) * sin_m
    let j_cl: f64 = if j1 > 1e-06 { j1 } else { 1e-06 }
    let jac: f64 = (4.0 * dot_om) * j_cl
    if !(jac > 0.0) {
        return 0.0
    }
    let res: f64 = (vndf_pdf * lum_pdf) / jac
    let r_pos: bool = res > 0.0
    let out: f64 = if r_pos && (res < mem.f64_from_bits(0x7ff0000000000000)) { res } else { 0.0 }
    return out
}

fn rgl_bsdf_sample(rgl: usize, wo_in: rec.Vec3f, u: rec.Vec2f, lams: rec.F64x4) -> rec.BSDFSample {
    let woz0: f64 = wo_in.z
    if woz0 != woz0 || woz0 != woz0 {
        return rec.zero_bsdfsample()
    }
    let flip_wi: bool = woz0 <= 0.0
    let wo_neg: rec.Vec3f = linalg_shims.vec3_neg(wo_in)
    let wo: rec.Vec3f = if flip_wi { wo_neg } else { wo_in }
    let wox: f64 = wo.x
    let woy: f64 = wo.y
    let woz: f64 = wo.z
    let theta_o: f64 = float_bits.safe_acosf(woz)
    let phi_o: f64 = ffi.lml_atan2(woy, wox)
    let n_phi: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_N_PHI)
    let n_th: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_N_THETA)
    let phi_arr: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_PHI)
    let th_arr: usize = mem.load_usize(rgl + layout.RGL_BSDF_DATA_THETA)
    let pw0: rec.ParamWeight = measured_param_weights(phi_arr, n_phi, phi_o, true)
    let pw1: rec.ParamWeight = measured_param_weights(th_arr, n_th, theta_o, true)
    let pl_ndf: usize = rgl + layout.RGL_BSDF_DATA_NDF
    let pl_sig: usize = rgl + layout.RGL_BSDF_DATA_SIGMA
    let pl_vn: usize = rgl + layout.RGL_BSDF_DATA_VNDF
    let pl_sp: usize = rgl + layout.RGL_BSDF_DATA_SPECTRA
    let s1: rec.PLSample = pl2d_sample2_pw(rgl + layout.RGL_BSDF_DATA_LUMINANCE, u, pw0, pw1)
    let u_warp: rec.Vec2f = s1.point
    let lum_pdf: f64 = s1.density
    let lp_ok0: bool = lum_pdf > 0.0
    if !(lp_ok0 && (lum_pdf < mem.f64_from_bits(0x7ff0000000000000))) {
        return rec.zero_bsdfsample()
    }
    let s2: rec.PLSample = pl2d_sample2_pw(pl_vn, u_warp, pw0, pw1)
    let u_wm: rec.Vec2f = s2.point
    let vn_pdf: f64 = s2.density
    let vp_ok0: bool = vn_pdf > 0.0
    if !(vp_ok0 && (vn_pdf < mem.f64_from_bits(0x7ff0000000000000))) {
        return rec.zero_bsdfsample()
    }
    let uwm_x: f64 = u_wm.x
    let phi_m0: f64 = rgl_u2phi(u_wm.y)
    let theta_m: f64 = rgl_u2theta(uwm_x)
    let iso: i32 = mem.load_i32(rgl + layout.RGL_BSDF_DATA_ISOTROPIC)
    let is_iso: bool = iso != 0
    let phi_m: f64 = if is_iso { phi_m0 + phi_o } else { phi_m0 }
    let sc_m: rec.F64F64Result = scattering.fast_sincosf(theta_m)
    let sc_p: rec.F64F64Result = scattering.fast_sincosf(phi_m)
    let sin_m: f64 = sc_m.a
    let st_cl: f64 = bss_clamp_nan(sin_m, -1.0, 1.0)
    let ct_cl: f64 = bss_clamp_nan(sc_m.b, -1.0, 1.0)
    let wmx: f64 = st_cl * sc_p.b
    let wmy: f64 = st_cl * sc_p.a
    let wm: rec.Vec3f = linalg_shims.vec3_make(wmx, wmy, ct_cl)
    let wi0: rec.Vec3f = scattering.reflect(wo, wm)
    let wi0z: f64 = wi0.z
    if !(wi0z > 0.0) {
        return rec.zero_bsdfsample()
    }
    let d0: f64 = wox * wmx
    let d1: f64 = d0 + (woy * wmy)
    let dot_om: f64 = d1 + (woz * ct_cl)
    let j1: f64 = (19.739208802178716 * uwm_x) * sin_m
    let j_cl: f64 = if j1 > 1e-06 { j1 } else { 1e-06 }
    let jac: f64 = (4.0 * dot_om) * j_cl
    if !(jac > 0.0) {
        return rec.zero_bsdfsample()
    }
    let tot_pdf: f64 = (vn_pdf / jac) * lum_pdf
    let tp_pos: bool = tot_pdf > 0.0
    if !(tp_pos && (tot_pdf < mem.f64_from_bits(0x7ff0000000000000))) {
        return rec.zero_bsdfsample()
    }
    let eval0: rec.ParamWeight = measured_param_weights(phi_arr, n_phi, phi_o, false)
    let eval1: rec.ParamWeight = measured_param_weights(th_arr, n_th, theta_o, false)
    let fr0: rec.F64x4 = pl2d_eval3_spec4_pw(pl_sp, u_warp, eval0, eval1, lams)
    let uwo_x: f64 = rgl_theta2u(theta_o)
    let uwo_y: f64 = rgl_phi2u(phi_o)
    let uwo0: rec.Vec2f = rec.Vec2f { x: uwo_x, y: 0.0 }
    let u_wo: rec.Vec2f = vec.with_vec2f_1(uwo0, uwo_y)
    let ndf_v: f64 = pl2d_eval0(pl_ndf, u_wm)
    let sig_v: f64 = pl2d_eval0(pl_sig, u_wo)
    let den: f64 = (4.0 * sig_v) * wi0z
    let d_pos: bool = den > 0.0
    let d_fin: bool = den < mem.f64_from_bits(0x7ff0000000000000)
    let n_ge0: bool = ndf_v >= 0.0
    let n_fin: bool = ndf_v < mem.f64_from_bits(0x7ff0000000000000)
    let sc_ok0: bool = d_pos && d_fin
    let sc_ok: bool = sc_ok0 && (n_ge0 && n_fin)
    let vsc: rec.F64x4 = splat4_b(if sc_ok { ndf_v / den } else { 0.0 })
    let fr: rec.F64x4 = vec.fmul_f64x4(fr0, vsc)
    let wi_neg: rec.Vec3f = linalg_shims.vec3_neg(wi0)
    let wi: rec.Vec3f = if flip_wi { wi_neg } else { wi0 }
    let r0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), fr)
    let r1: rec.BSDFSample = vec.with_bsdfsample_1(r0, wi)
    let r2: rec.BSDFSample = vec.with_bsdfsample_2(r1, tot_pdf)
    let r3: rec.BSDFSample = vec.with_bsdfsample_3(r2, 1)
    let r4: rec.BSDFSample = vec.with_bsdfsample_4(r3, 1.0)
    return r4
}

fn meas_dup_cstr(s: usize) -> usize {
    if s == 0 {
        return 0
    }
    let n32: i32 = ffi.lml_str_len(s)
    if !(n32 >= 0) {
        return 0
    }
    let n64: i64 = n32 as i64
    let dst: usize = ffi.lml_alloc_zero(n64 + 1)
    if dst == 0 {
        return 0
    }
    mem.copy(dst, s, n64 as usize)
    return dst
}

fn meas_slot_ptr(id: i32) -> usize {
    let cnt: i32 = mem.atomic_load_i32(data.meas_cnt())
    if !(id as u32 < cnt as u32) {
        return 0
    }
    let cp: usize = data.meas_chunks() + (id as u32 >> 6 as u32) as i32 as u32 as i64 as usize * 8
    let chunk: usize = mem.atomic_load_i64(cp) as usize
    if chunk == 0 {
        return 0
    }
    let e: usize = chunk + (id & 63) as u32 as i64 as usize * layout.MEASURED_BSDF_SIZE
    return e
}

pub fn measured_bsdf_load(path: usize) -> i32 {
    let flen: usize = mem.stack(8, 8)
    let p_nonnull: bool = path != 0
    if p_nonnull {
        let ccnt: i32 = mem.atomic_load_i32(data.meas_cnt())
        var ci: i32 = 0
        var exit_cache_loop: i32 = 0
        var ce: usize = 0
        loop {
            if ci >= ccnt {
                exit_cache_loop = 0
                break
            }
            ce = meas_slot_ptr(ci)
            if ce != 0 {
                let cpath: usize = mem.load_usize(ce + layout.MEASURED_BSDF_PATH_COPY)
                if cpath != 0 {
                    let ceq: i32 = ffi.lml_str_eq(path, cpath)
                    if ceq != 0 {
                        exit_cache_loop = 1
                        break
                    }
                }
            }
            let ci1: i32 = ci + 1
            ci = ci1
        }
        if exit_cache_loop != 0 {
            let cf0: usize = ce + layout.MEASURED_BSDF_VALID
            loop {
                let cvf: i32 = mem.atomic_load_i32(cf0)
                if cvf > 0 {
                    break
                }
                ffi.lml_thread_yield()
            }
            return ci
        }
    }
    loop {
        let mcmpx: rec.I32FlagResult = vec.exchange_i32(data.meas_lock(), 0, 1)
        if mcmpx.flag {
            break
        }
        ffi.lml_thread_yield()
    }
    let cnt_lk: i32 = mem.load_i32(data.meas_cnt())
    if p_nonnull {
        var li: i32 = 0
        var exit_lk_scan_loop: i32 = 0
        var le: usize = 0
        loop {
            if li >= cnt_lk {
                exit_lk_scan_loop = 0
                break
            }
            let lcp: usize = data.meas_chunks() + (li as u32 >> 6 as u32) as i32 as u32 as i64 as usize * 8
            let lchunk: usize = mem.load_usize(lcp)
            le = lchunk + (li & 63) as u32 as i64 as usize * layout.MEASURED_BSDF_SIZE
            let lpath: usize = mem.load_usize(le + layout.MEASURED_BSDF_PATH_COPY)
            if lpath != 0 {
                let leq: i32 = ffi.lml_str_eq(path, lpath)
                if leq != 0 {
                    exit_lk_scan_loop = 1
                    break
                }
            }
            let li1: i32 = li + 1
            li = li1
        }
        if exit_lk_scan_loop != 0 {
            mem.atomic_store_i32(data.meas_lock(), 0)
            let lf0: usize = le + layout.MEASURED_BSDF_VALID
            loop {
                let lvf: i32 = mem.atomic_load_i32(lf0)
                if lvf > 0 {
                    break
                }
                ffi.lml_thread_yield()
            }
            return li
        }
    }
    if !(cnt_lk >= 65536) {
        var visit_init_slot: bool = false
        let rcp: usize = data.meas_chunks() + (cnt_lk as u32 >> 6 as u32) as i32 as u32 as i64 as usize * 8
        let rchunk0: usize = mem.load_usize(rcp)
        var rchunk: usize = 0
        if rchunk0 == 0 {
            let rchunk_new: usize = ffi.lml_alloc_zero(4608 as i64)
            if rchunk_new != 0 {
                mem.atomic_store_i64(rcp, rchunk_new as i64)
                rchunk = rchunk_new
                visit_init_slot = true
            }
        } else {
            rchunk = rchunk0
            visit_init_slot = true
        }
        if visit_init_slot {
            var visit_commit_def: bool = false
            let id: i32 = cnt_lk + 0
            let e: usize = rchunk + (id & 63) as u32 as i64 as usize * layout.MEASURED_BSDF_SIZE
            let f0: usize = e + layout.MEASURED_BSDF_VALID
            let f1: usize = e + layout.MEASURED_BSDF_N_THETA_H
            let f2: usize = e + layout.MEASURED_BSDF_N_THETA_D
            let f3: usize = e + layout.MEASURED_BSDF_N_PHI_D
            let f4: usize = e + layout.MEASURED_BSDF_ALPHA_U
            let f5: usize = e + layout.MEASURED_BSDF_ALPHA_V
            let f6: usize = e + layout.MEASURED_BSDF_BASE_RGB
            let f8: usize = e + layout.MEASURED_BSDF_RGL
            let path_dup: usize = meas_dup_cstr(path)
            mem.store_usize(e + layout.MEASURED_BSDF_PATH_COPY, path_dup)
            mem.atomic_store_i32(data.meas_cnt(), cnt_lk + 1)
            mem.atomic_store_i32(data.meas_lock(), 0)
            let def_rgb: rec.Vec3f = linalg_shims.vec3_make(0.75, 0.75, 0.75)
            var fin_vf: i32 = 0
            var fin_th: i32 = 0
            var fin_td: i32 = 0
            var fin_pd: i32 = 0
            var fin_au: f64 = 0.0
            var fin_av: f64 = 0.0
            var fin_rgb: rec.Vec3f = rec.zero_vec3f()
            var fin_rgl: usize = 0
            if path == 0 {
                visit_commit_def = true
            } else {
                let buf: usize = image.read_entire_file(path, flen)
                if buf == 0 {
                    visit_commit_def = true
                } else {
                    var visit_chk_sc_sz: bool = false
                    let len_value: i64 = mem.load_i64(flen)
                    if len_value as u64 >= 18 as u64 {
                        let eq_tm: i32 = bss_mem_eq(buf, mem.literal("tensor_file"), 12)
                        let is_tm: bool = eq_tm != 0
                        let tv0: u8 = mem.load_u8(buf + 12)
                        let tv1: u8 = mem.load_u8(buf + 13)
                        let tv_ok0: bool = tv0 == 1
                        if is_tm && (tv_ok0 && (tv1 == 0)) {
                            let rgl_ptr: usize = rgl_parse_tensor(buf, len_value)
                            ffi.lml_free(buf)
                            if rgl_ptr != 0 {
                                fin_vf = 3
                                fin_th = 0
                                fin_td = 0
                                fin_pd = 0
                                fin_au = 0.125
                                fin_av = 0.125
                                fin_rgb = def_rgb
                                fin_rgl = rgl_ptr
                            } else {
                                visit_commit_def = true
                            }
                        } else {
                            visit_chk_sc_sz = true
                        }
                    } else {
                        visit_chk_sc_sz = true
                    }
                    if visit_chk_sc_sz {
                        var visit_free_def: bool = false
                        if len_value as u64 >= 16 as u64 {
                            let magic: i64 = mem.load_i64(buf)
                            if magic == 94106423438984019 {
                                let ver: i32 = mem.load_i32(buf + 8)
                                let n_fields_raw: i32 = mem.load_i32(buf + 12)
                                let ver_ok: bool = ver == 1
                                let nf_pos: bool = n_fields_raw > 0
                                let nf_cap: bool = n_fields_raw <= 64
                                if (ver_ok && nf_pos) && nf_cap {
                                    var fi: i32 = 0
                                    var pos: i64 = 16
                                    var n_th: i32 = 0
                                    var n_td: i32 = 0
                                    var n_pd: i32 = 0
                                    var au_acc: f64 = 0.125
                                    var av_acc: f64 = 0.125
                                    var has_alp: bool = false
                                    var rgb_acc: rec.Vec3f = def_rgb
                                    loop {
                                        let f_done: bool = fi >= n_fields_raw
                                        if f_done || (pos as u64 >= len_value as u64) {
                                            break
                                        }
                                        let nl8: u8 = mem.load_u8(buf + pos as usize)
                                        let nl: i64 = nl8 as i64
                                        let name_off: i64 = pos + 1
                                        let meta_off: i64 = name_off + nl
                                        let shape_off: i64 = meta_off + 10
                                        if shape_off as u64 > len_value as u64 {
                                            break
                                        }
                                        let ndim8: u8 = mem.load_u8(buf + meta_off as usize)
                                        let dtype8: u8 = mem.load_u8(buf + (meta_off + 1) as usize)
                                        let data_off: i64 = mem.load_i64(buf + (meta_off + 2) as usize)
                                        let ndim: i64 = ndim8 as i64
                                        let ndim_bad: bool = ndim as u64 > 8 as u64
                                        let pos_next: i64 = shape_off + (ndim << 3)
                                        if ndim_bad || (pos_next as u64 > len_value as u64) {
                                            break
                                        }
                                        var sh0: i64 = 0
                                        if ndim as u64 >= 1 as u64 {
                                            let sh0_v: i64 = mem.load_i64(buf + shape_off as usize)
                                            sh0 = sh0_v
                                        } else {
                                            sh0 = 0
                                        }
                                        var visit_read_refl: bool = false
                                        let sh0_cl1: i64 = if sh0 as u64 > 4096 as u64 { 4096 } else { sh0 }
                                        let sh0_i32: i32 = sh0_cl1 as i32
                                        let name_ptr: usize = buf + name_off as usize
                                        var n_th_n: i32 = 0
                                        var n_td_n: i32 = 0
                                        var n_pd_n: i32 = 0
                                        var au_n: f64 = 0.0
                                        var av_n: f64 = 0.0
                                        var has_alp_n: bool = false
                                        var rgb_n: rec.Vec3f = rec.zero_vec3f()
                                        if nl == 7 {
                                            let eq_thi: i32 = bss_mem_eq(name_ptr, data.s_mf_theta_i(), 7)
                                            if eq_thi != 0 {
                                                n_th_n = sh0_i32
                                                n_td_n = n_td
                                                n_pd_n = n_pd
                                                au_n = au_acc
                                                av_n = av_acc
                                                has_alp_n = has_alp
                                                rgb_n = rgb_acc
                                            } else {
                                                let eq_sp: i32 = bss_mem_eq(name_ptr, data.s_mf_spectra(), 7)
                                                if eq_sp != 0 {
                                                    visit_read_refl = true
                                                } else {
                                                    n_th_n = n_th
                                                    n_td_n = n_td
                                                    n_pd_n = n_pd
                                                    au_n = au_acc
                                                    av_n = av_acc
                                                    has_alp_n = has_alp
                                                    rgb_n = rgb_acc
                                                }
                                            }
                                        } else {
                                            if nl == 5 {
                                                let eq_phi: i32 = bss_mem_eq(name_ptr, data.s_mf_phi_i(), 5)
                                                if eq_phi != 0 {
                                                    n_th_n = n_th
                                                    n_td_n = n_td
                                                    n_pd_n = sh0_i32
                                                    au_n = au_acc
                                                    av_n = av_acc
                                                    has_alp_n = has_alp
                                                    rgb_n = rgb_acc
                                                } else {
                                                    let eq_alp: i32 = bss_mem_eq(name_ptr, data.s_mf_alpha(), 5)
                                                    if eq_alp != 0 {
                                                        let is_f32_a: bool = dtype8 == 10
                                                        let ok_d_a0: bool = data_off as u64 <= len_value as u64
                                                        let rem_a: i64 = len_value - data_off
                                                        let ok_d_a1: bool = rem_a as u64 >= 4 as u64
                                                        if (is_f32_a && ok_d_a0) && ok_d_a1 {
                                                            let bf32_7: f32 = mem.load_f32(buf + data_off as usize)
                                                            let a0_cl: f64 = bss_clamp_nan(bf32_7 as f64, 0.005, 1.0)
                                                            let has_a1_0: bool = sh0 as u64 >= 2 as u64
                                                            if has_a1_0 && (rem_a as u64 >= 8 as u64) {
                                                                let bf32_8: f32 = mem.load_f32(buf + (data_off + 4) as usize)
                                                                let a1_cl: f64 = bss_clamp_nan(bf32_8 as f64, 0.005, 1.0)
                                                                n_th_n = n_th
                                                                n_td_n = n_td
                                                                n_pd_n = n_pd
                                                                au_n = a0_cl
                                                                av_n = a1_cl
                                                                has_alp_n = true
                                                                rgb_n = rgb_acc
                                                            } else {
                                                                n_th_n = n_th
                                                                n_td_n = n_td
                                                                n_pd_n = n_pd
                                                                au_n = a0_cl
                                                                av_n = a0_cl
                                                                has_alp_n = true
                                                                rgb_n = rgb_acc
                                                            }
                                                        } else {
                                                            n_th_n = n_th
                                                            n_td_n = n_td
                                                            n_pd_n = n_pd
                                                            au_n = au_acc
                                                            av_n = av_acc
                                                            has_alp_n = has_alp
                                                            rgb_n = rgb_acc
                                                        }
                                                    } else {
                                                        let eq_sig: i32 = bss_mem_eq(name_ptr, data.s_mf_sigma(), 5)
                                                        let b_sig: bool = eq_sig != 0
                                                        if b_sig && !has_alp {
                                                            let is_f32_s: bool = dtype8 == 10
                                                            let ok_d_s0: bool = data_off as u64 <= len_value as u64
                                                            let ok_d_s1: bool = (len_value - data_off) as u64 >= 4 as u64
                                                            if (is_f32_s && ok_d_s0) && ok_d_s1 {
                                                                let bf32_9: f32 = mem.load_f32(buf + data_off as usize)
                                                                let s0_raw: f64 = bf32_9 as f64
                                                                let s0_pos: bool = s0_raw > 0.0
                                                                let s0_ok: bool = s0_pos && (s0_raw < 10.0)
                                                                let s0_cl: f64 = bss_clamp_nan(s0_raw, 0.005, 1.0)
                                                                let s0_use: f64 = if s0_ok { s0_cl } else { au_acc }
                                                                n_th_n = n_th
                                                                n_td_n = n_td
                                                                n_pd_n = n_pd
                                                                au_n = s0_use
                                                                av_n = s0_use
                                                                has_alp_n = has_alp
                                                                rgb_n = rgb_acc
                                                            } else {
                                                                n_th_n = n_th
                                                                n_td_n = n_td
                                                                n_pd_n = n_pd
                                                                au_n = au_acc
                                                                av_n = av_acc
                                                                has_alp_n = has_alp
                                                                rgb_n = rgb_acc
                                                            }
                                                        } else {
                                                            n_th_n = n_th
                                                            n_td_n = n_td
                                                            n_pd_n = n_pd
                                                            au_n = au_acc
                                                            av_n = av_acc
                                                            has_alp_n = has_alp
                                                            rgb_n = rgb_acc
                                                        }
                                                    }
                                                }
                                            } else {
                                                if nl == 3 {
                                                    let eq_ndf: i32 = bss_mem_eq(name_ptr, data.s_mf_ndf(), 3)
                                                    if eq_ndf != 0 {
                                                        n_th_n = n_th
                                                        n_td_n = sh0_i32
                                                        n_pd_n = n_pd
                                                        au_n = au_acc
                                                        av_n = av_acc
                                                        has_alp_n = has_alp
                                                        rgb_n = rgb_acc
                                                    } else {
                                                        n_th_n = n_th
                                                        n_td_n = n_td
                                                        n_pd_n = n_pd
                                                        au_n = au_acc
                                                        av_n = av_acc
                                                        has_alp_n = has_alp
                                                        rgb_n = rgb_acc
                                                    }
                                                } else {
                                                    if nl == 9 {
                                                        let eq_lum: i32 = bss_mem_eq(name_ptr, data.s_mf_luminance(), 9)
                                                        if eq_lum != 0 {
                                                            visit_read_refl = true
                                                        } else {
                                                            n_th_n = n_th
                                                            n_td_n = n_td
                                                            n_pd_n = n_pd
                                                            au_n = au_acc
                                                            av_n = av_acc
                                                            has_alp_n = has_alp
                                                            rgb_n = rgb_acc
                                                        }
                                                    } else {
                                                        n_th_n = n_th
                                                        n_td_n = n_td
                                                        n_pd_n = n_pd
                                                        au_n = au_acc
                                                        av_n = av_acc
                                                        has_alp_n = has_alp
                                                        rgb_n = rgb_acc
                                                    }
                                                }
                                            }
                                        }
                                        if visit_read_refl {
                                            let is_f32_r: bool = dtype8 == 10
                                            let ok_d_r0: bool = data_off as u64 <= len_value as u64
                                            let rem_r: i64 = len_value - data_off
                                            let ok_d_r1: bool = rem_r as u64 >= 4 as u64
                                            if (is_f32_r && ok_d_r0) && ok_d_r1 {
                                                let n_avail: i64 = (rem_r as u64 >> 2 as u64) as i64
                                                let n_samp: i64 = if n_avail as u64 > 16 as u64 { 16 } else { n_avail }
                                                var ri: i64 = 0
                                                var rsum: f64 = 0.0
                                                var rcnt: i32 = 0
                                                var rsum1: f64 = 0.0
                                                var rcnt1: i32 = 0
                                                loop {
                                                    let bf32_10: f32 = mem.load_f32(buf + (data_off + (ri << 2)) as usize)
                                                    let rv_raw: f64 = bf32_10 as f64
                                                    let rv_ge0: bool = rv_raw >= 0.0
                                                    let rv_ok: bool = rv_ge0 && (rv_raw <= 2.0)
                                                    let rv_cl: f64 = bss_clamp_nan(rv_raw, 0.0, 1.0)
                                                    rsum1 = if rv_ok { rsum + rv_cl } else { rsum }
                                                    rcnt1 = if rv_ok { rcnt + 1 } else { rcnt }
                                                    let ri1: i64 = ri + 1
                                                    if !(ri1 as u64 < n_samp as u64) {
                                                        break
                                                    }
                                                    ri = ri1
                                                    rsum = rsum1
                                                    rcnt = rcnt1
                                                }
                                                if rcnt1 > 0 {
                                                    let ravg: f64 = bss_clamp_nan(rsum1 / rcnt1 as f64, 0.05, 0.98)
                                                    let rgb_est: rec.Vec3f = linalg_shims.vec3_make(ravg, ravg, ravg)
                                                    n_th_n = n_th
                                                    n_td_n = n_td
                                                    n_pd_n = n_pd
                                                    au_n = au_acc
                                                    av_n = av_acc
                                                    has_alp_n = has_alp
                                                    rgb_n = rgb_est
                                                } else {
                                                    n_th_n = n_th
                                                    n_td_n = n_td
                                                    n_pd_n = n_pd
                                                    au_n = au_acc
                                                    av_n = av_acc
                                                    has_alp_n = has_alp
                                                    rgb_n = rgb_acc
                                                }
                                            } else {
                                                n_th_n = n_th
                                                n_td_n = n_td
                                                n_pd_n = n_pd
                                                au_n = au_acc
                                                av_n = av_acc
                                                has_alp_n = has_alp
                                                rgb_n = rgb_acc
                                            }
                                        }
                                        let fi1: i32 = fi + 1
                                        fi = fi1
                                        pos = pos_next
                                        n_th = n_th_n
                                        n_td = n_td_n
                                        n_pd = n_pd_n
                                        au_acc = au_n
                                        av_acc = av_n
                                        has_alp = has_alp_n
                                        rgb_acc = rgb_n
                                    }
                                    ffi.lml_free(buf)
                                    fin_vf = 2
                                    fin_th = n_th
                                    fin_td = n_td
                                    fin_pd = n_pd
                                    fin_au = au_acc
                                    fin_av = av_acc
                                    fin_rgb = rgb_acc
                                    fin_rgl = 0
                                } else {
                                    ffi.lml_free(buf)
                                    fin_vf = 2
                                    fin_th = 0
                                    fin_td = 0
                                    fin_pd = 0
                                    fin_au = 0.125
                                    fin_av = 0.125
                                    fin_rgb = def_rgb
                                    fin_rgl = 0
                                }
                            } else {
                                visit_free_def = true
                            }
                        } else {
                            visit_free_def = true
                        }
                        if visit_free_def {
                            ffi.lml_free(buf)
                            visit_commit_def = true
                        }
                    }
                }
            }
            if visit_commit_def {
                fin_vf = 1
                fin_th = 0
                fin_td = 0
                fin_pd = 0
                fin_au = 0.125
                fin_av = 0.125
                fin_rgb = def_rgb
                fin_rgl = 0
            }
            mem.store_i32(f1, fin_th)
            mem.store_i32(f2, fin_td)
            mem.store_i32(f3, fin_pd)
            mem.store_f64(f4, fin_au)
            mem.store_f64(f5, fin_av)
            codec.write_vec3f(f6, fin_rgb)
            mem.store_usize(f8, fin_rgl)
            mem.atomic_store_i32(f0, fin_vf)
            return id
        }
    }
    mem.atomic_store_i32(data.meas_lock(), 0)
    return -1
}

fn meas_get_rgl(mat: usize) -> usize {
    let mid: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_TEXTURE0)
    let e: usize = meas_slot_ptr(mid)
    if e == 0 {
        return 0
    }
    let vflag: i32 = mem.atomic_load_i32(e + layout.MEASURED_BSDF_VALID)
    if vflag != 3 {
        return 0
    }
    let rgl: usize = mem.load_usize(e + layout.MEASURED_BSDF_RGL)
    return rgl
}

pub fn measured_bsdf_f_and_pdf(mat: usize, wo: rec.Vec3f, wi: rec.Vec3f, lams: rec.F64x4, out_pdf: usize) -> rec.F64x4 {
    let has_pdf: bool = out_pdf != 0
    if mat != 0 {
        let rgl: usize = meas_get_rgl(mat)
        if rgl != 0 {
            let rf: rec.F64x4 = rgl_bsdf_f_and_pdf(rgl, wo, wi, lams, out_pdf)
            return rf
        }
        let woz: f64 = wo.z
        let wiz: f64 = wi.z
        if (woz * wiz) > 0.0 {
            var visit_use_def: bool = false
            let mid: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_TEXTURE0)
            let e: usize = meas_slot_ptr(mid)
            var au: f64 = 0.0
            var av: f64 = 0.0
            var rgb: rec.Vec3f = rec.zero_vec3f()
            if e != 0 {
                let vflag: i32 = mem.atomic_load_i32(e + layout.MEASURED_BSDF_VALID)
                if vflag > 0 {
                    let au_raw: f64 = mem.load_f64(e + layout.MEASURED_BSDF_ALPHA_U)
                    let av_raw: f64 = mem.load_f64(e + layout.MEASURED_BSDF_ALPHA_V)
                    let au_t: f64 = bss_safe_alpha(au_raw)
                    let av_t: f64 = bss_safe_alpha(av_raw)
                    let rgb_t: rec.Vec3f = codec.read_vec3f(e + layout.MEASURED_BSDF_BASE_RGB)
                    au = au_t
                    av = av_t
                    rgb = rgb_t
                } else {
                    visit_use_def = true
                }
            } else {
                visit_use_def = true
            }
            if visit_use_def {
                let def_c: rec.Vec3f = linalg_shims.vec3_make(0.75, 0.75, 0.75)
                au = 0.125
                av = 0.125
                rgb = def_c
            }
            let alb: rec.F64x4 = materials.rgb_to_albedo_spec4(rgb, lams)
            let tr0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: au, alpha_y: 0.0 }
            let tr: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(tr0, av)
            let cwo: f64 = ffi.fabs_f64(woz)
            let cwi: f64 = ffi.fabs_f64(wiz)
            let d4: f64 = 4.0 * cwo
            let den: f64 = d4 * cwi
            let den_ok: bool = den > 0.0
            let wx: f64 = wo.x
            let wy: f64 = wo.y
            let hx: f64 = wx + wi.x
            let hy: f64 = wy + wi.y
            let hz: f64 = woz + wiz
            let h2a: f64 = hx * hx
            let h2b: f64 = h2a + (hy * hy)
            let hl: f64 = ffi.sqrt_f64(h2b + (hz * hz))
            if (hl > 0.0) && den_ok {
                let ihl: f64 = 1.0 / hl
                let sh: f64 = ihl * (if hz < 0.0 { -1.0 } else { 1.0 })
                let hxn: f64 = hx * sh
                let hyn: f64 = hy * sh
                let hzn: f64 = hz * sh
                let wm: rec.Vec3f = linalg_shims.vec3_make(hxn, hyn, hzn)
                let D: f64 = scattering.tr_d(tr, wm)
                let lo: f64 = scattering.tr_lambda(tr, wo)
                let li: f64 = scattering.tr_lambda(tr, wi)
                let lo1: f64 = 1.0 + lo
                let vsp: rec.F64x4 = splat4_b(D / (den * (lo1 + li)))
                let f_s: rec.F64x4 = vec.fmul_f64x4(alb, vsp)
                if !has_pdf {
                    return f_s
                }
                let d0: f64 = wx * hxn
                let d1: f64 = d0 + (wy * hyn)
                let adt: f64 = ffi.fabs_f64(d1 + (woz * hzn))
                let adt_ok: bool = adt > 0.0
                mem.store_f64(out_pdf, if adt_ok { D / (d4 * lo1) } else { 0.0 })
                return f_s
            }
        }
    }
    if !has_pdf {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    mem.store_f64(out_pdf, 0.0)
    return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
}

fn measured_bsdf_f(mat: usize, wo: rec.Vec3f, wi: rec.Vec3f, lams: rec.F64x4) -> rec.F64x4 {
    let f: rec.F64x4 = measured_bsdf_f_and_pdf(mat, wo, wi, lams, 0)
    return f
}

fn meas_get_tr(mat: usize) -> rec.TrowbridgeReitz {
    if mat != 0 {
        let mid: i32 = mem.load_i32(mat + layout.PBRT_MATERIAL_TEXTURE0)
        let e: usize = meas_slot_ptr(mid)
        if e != 0 {
            let vflag: i32 = mem.atomic_load_i32(e + layout.MEASURED_BSDF_VALID)
            if vflag > 0 {
                let au_t: f64 = mem.load_f64(e + layout.MEASURED_BSDF_ALPHA_U)
                let av_t: f64 = mem.load_f64(e + layout.MEASURED_BSDF_ALPHA_V)
                let au: f64 = bss_safe_alpha(au_t)
                let av: f64 = bss_safe_alpha(av_t)
                let tr0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: au, alpha_y: 0.0 }
                let tr: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(tr0, av)
                return tr
            }
        }
    }
    let d0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: 0.125, alpha_y: 0.0 }
    let d1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(d0, 0.125)
    return d1
}

pub fn measured_bsdf_pdf(mat: usize, wo: rec.Vec3f, wi: rec.Vec3f) -> f64 {
    if mat == 0 {
        return 0.0
    }
    let rgl: usize = meas_get_rgl(mat)
    if rgl != 0 {
        let rp: f64 = rgl_bsdf_pdf(rgl, wo, wi)
        return rp
    }
    let woz: f64 = wo.z
    let wiz: f64 = wi.z
    if !((woz * wiz) > 0.0) {
        return 0.0
    }
    let tr: rec.TrowbridgeReitz = meas_get_tr(mat)
    let wx: f64 = wo.x
    let wy: f64 = wo.y
    let hx: f64 = wx + wi.x
    let hy: f64 = wy + wi.y
    let hz: f64 = woz + wiz
    let h2a: f64 = hx * hx
    let h2b: f64 = h2a + (hy * hy)
    let hl: f64 = ffi.sqrt_f64(h2b + (hz * hz))
    if !(hl > 0.0) {
        return 0.0
    }
    let ihl: f64 = 1.0 / hl
    let sh: f64 = ihl * (if hz < 0.0 { -1.0 } else { 1.0 })
    let hxn: f64 = hx * sh
    let hyn: f64 = hy * sh
    let hzn: f64 = hz * sh
    let wm: rec.Vec3f = linalg_shims.vec3_make(hxn, hyn, hzn)
    let dwm: f64 = scattering.tr_d_wm(tr, wo, wm)
    let d0: f64 = wx * hxn
    let d1: f64 = d0 + (wy * hyn)
    let adt: f64 = ffi.fabs_f64(d1 + (woz * hzn))
    let den: f64 = 4.0 * adt
    return if den > 0.0 { dwm / den } else { 0.0 }
}

pub fn measured_bsdf_sample(mat: usize, wo: rec.Vec3f, u: rec.Vec2f, lams: rec.F64x4) -> rec.BSDFSample {
    let pdf_a: usize = mem.stack(8, 8)
    if mat == 0 {
        return rec.zero_bsdfsample()
    }
    let rgl: usize = meas_get_rgl(mat)
    if rgl != 0 {
        let rs: rec.BSDFSample = rgl_bsdf_sample(rgl, wo, u, lams)
        return rs
    }
    let tr: rec.TrowbridgeReitz = meas_get_tr(mat)
    let wm: rec.Vec3f = scattering.tr_sample_wm(tr, wo, u)
    let wi: rec.Vec3f = scattering.reflect(wo, wm)
    if !((wo.z * wi.z) > 0.0) {
        return rec.zero_bsdfsample()
    }
    let f: rec.F64x4 = measured_bsdf_f_and_pdf(mat, wo, wi, lams, pdf_a)
    let pdf: f64 = mem.load_f64(pdf_a)
    if !(pdf > 0.0) {
        return rec.zero_bsdfsample()
    }
    let r0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f)
    let r1: rec.BSDFSample = vec.with_bsdfsample_1(r0, wi)
    let r2: rec.BSDFSample = vec.with_bsdfsample_2(r1, pdf)
    let r3: rec.BSDFSample = vec.with_bsdfsample_3(r2, 1)
    let r4: rec.BSDFSample = vec.with_bsdfsample_4(r3, 1.0)
    return r4
}
