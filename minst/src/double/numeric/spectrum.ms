use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use std.native as mem
use tables.spectrum_data
use tables.storage as data

pub fn spec_safe_div(a: rec.F64x4, b: rec.F64x4) -> rec.F64x4 {
    let z: rec.Flagx4 = vec.oeq_f64x4_to_flagx4(b, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let res: rec.F64x4 = vec.select_f64x4(z, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, vec.fdiv_f64x4(a, b))
    return res
}

pub fn spec_clamp_zero(s: rec.F64x4) -> rec.F64x4 {
    let res: rec.F64x4 = vec.select_f64x4(vec.ogt_f64x4_to_flagx4(s, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }), s, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    return res
}

pub fn spec_avg(s: rec.F64x4) -> f64 {
    return (((s.x + s.y) + s.z) + s.w) * 0.25
}

pub fn spec_is_black(s: rec.F64x4) -> i32 {
    let m: u8 = vec.pack_flagx4(vec.one_f64x4_to_flagx4(s, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }))
    return (m == 0) as i32
}

// pbrt-v4 util/math.h: the same cubic and binary32 exponent cutoff, not
// the differently approximated general-purpose lml_expf_approx.
fn fast_exp_f32(x: f32) -> f32 {
    let xp: f32 = x * 1.442695 as f32
    if !(xp >= -127.0 as f32) {
        let zero: f32 = if (x != x || x != x) { x } else { 0.0 as f32 }
        return zero
    }
    if xp >= 128.0 as f32 {
        return mem.f32_from_bits(0x7f800000)
    }
    let floor: f32 = ffi.floor_f32(xp)
    let f: f32 = xp - floor
    let q2: f32 = ffi.fma_f32(f, 0.07814557 as f32, 0.22617356 as f32)
    let q1: f32 = ffi.fma_f32(f, q2, 0.6955569 as f32)
    let p: f32 = ffi.fma_f32(f, q1, 1.0 as f32)
    let bits: i32 = mem.f32_bits(p) as i32
    let e: i32 = (bits as u32 >> 23 as u32) as i32 + floor as i32
    let small: bool = e <= 0
    let big: bool = e >= 255
    let exp: i32 = e << 23
    let hi: f32 = if big { mem.f32_from_bits(0x7f800000) } else { mem.f32_from_bits(((bits & 8388607) | exp) as u32) }
    let res: f32 = if small { 0.0 as f32 } else { hi }
    return res
}

pub fn fast_exp(x: f64) -> f64 {
    let rf: f32 = fast_exp_f32(x as f32)
    return rf as f64
}

// SampleT_maj & Blackbody use the same cubic polynomial as scalar FastExp in 4-wide SIMD.
fn fast_exp4_f32(x: rec.F32x4) -> rec.F32x4 {
    let xp: rec.F32x4 = vec.fmul_f32x4(x, rec.F32x4 { x: 1.442695 as f32, y: 1.442695 as f32, z: 1.442695 as f32, w: 1.442695 as f32 })
    let under: rec.Flagx4 = vec.ult_f32x4_to_flagx4(xp, rec.F32x4 { x: -127.0 as f32, y: -127.0 as f32, z: -127.0 as f32, w: -127.0 as f32 })
    let over: rec.Flagx4 = vec.oge_f32x4_to_flagx4(xp, rec.F32x4 { x: 128.0 as f32, y: 128.0 as f32, z: 128.0 as f32, w: 128.0 as f32 })
    let xp_c0: rec.F32x4 = vec.select_f32x4(under, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, xp)
    let xp_safe: rec.F32x4 = vec.select_f32x4(over, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, xp_c0)
    let floor: rec.F32x4 = ffi.floor_v4f32(xp_safe)
    let f: rec.F32x4 = vec.fsub_f32x4(xp_safe, floor)
    let q2: rec.F32x4 = ffi.fma_v4f32(f, rec.F32x4 { x: 0.07814557 as f32, y: 0.07814557 as f32, z: 0.07814557 as f32, w: 0.07814557 as f32 }, rec.F32x4 { x: 0.22617356 as f32, y: 0.22617356 as f32, z: 0.22617356 as f32, w: 0.22617356 as f32 })
    let q1: rec.F32x4 = ffi.fma_v4f32(f, q2, rec.F32x4 { x: 0.6955569 as f32, y: 0.6955569 as f32, z: 0.6955569 as f32, w: 0.6955569 as f32 })
    let p: rec.F32x4 = ffi.fma_v4f32(f, q1, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 })
    let bits: rec.I32x4 = vec.bitcast_f32x4_to_i32x4(p)
    let e: rec.I32x4 = vec.add_i32x4(vec.lshr_i32x4(bits, rec.I32x4 { x: 23, y: 23, z: 23, w: 23 }), vec.fptosi_f32x4_to_i32x4(floor))
    let small: rec.Flagx4 = vec.sle_i32x4_to_flagx4(e, rec.I32x4 { x: 0, y: 0, z: 0, w: 0 })
    let big: rec.Flagx4 = vec.sge_i32x4_to_flagx4(e, rec.I32x4 { x: 255, y: 255, z: 255, w: 255 })
    let exp: rec.I32x4 = vec.shl_i32x4(e, rec.I32x4 { x: 23, y: 23, z: 23, w: 23 })
    let mantissa: rec.I32x4 = vec.and_i32x4(bits, rec.I32x4 { x: 8388607, y: 8388607, z: 8388607, w: 8388607 })
    let hi: rec.F32x4 = vec.select_f32x4(big, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) }, vec.bitcast_i32x4_to_f32x4(vec.or_i32x4(mantissa, exp)))
    let eval_r: rec.F32x4 = vec.select_f32x4(small, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, hi)
    let r_over: rec.F32x4 = vec.select_f32x4(over, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) }, eval_r)
    let low_v: rec.F32x4 = vec.select_f32x4(vec.uno_f32x4_to_flagx4(x, x), x, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let res: rec.F32x4 = vec.select_f32x4(under, low_v, r_over)
    return res
}

pub fn fast_exp4(x: rec.F64x4) -> rec.F64x4 {
    let rf: rec.F32x4 = fast_exp4_f32(vec.fptrunc_f64x4_to_f32x4(x))
    return vec.fpext_f32x4_to_f64x4(rf)
}

pub fn blackbody(lambda_nm: f64, T: f64) -> f64 {
    let bad_t: bool = !(T > 0.0)
    if bad_t || !(lambda_nm > 0.0) {
        return 0.0
    }
    let l: f64 = lambda_nm * 1e-09
    let l2: f64 = l * l
    let l5: f64 = (l2 * l2) * l
    let hc: f64 = 6.62606957e-34 * 299792458.0
    let ex: f64 = ffi.lml_exp(hc / ((l * 1.3806488e-23) * T))
    let den: f64 = l5 * (ex - 1.0)
    return if !(den > 0.0) { 0.0 } else { ((2.0 * hc) * 299792458.0) / den }
}

pub fn blackbody_normalized(lambda_nm: f64, T: f64) -> f64 {
    if !(T > 0.0) {
        return 0.0
    }
    let peak: f64 = blackbody((0.0028977721 / T) * 1000000000.0, T)
    if !(peak > 0.0) {
        return 0.0
    }
    let scale: f64 = 1.0 / peak
    let val: f64 = blackbody(lambda_nm, T)
    return val * scale
}

// 4-wide normalized Blackbody evaluation: computes peak once + 1x 4-wide FastExp4 (exact match to 4x blackbody_normalized).
pub fn blackbody_normalized4(lams: rec.F64x4, T: f64) -> rec.F64x4 {
    if !(T > 0.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let peak: f64 = blackbody((0.0028977721 / T) * 1000000000.0, T)
    if !(peak > 0.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let scale: f64 = 1.0 / peak
    let l: rec.F64x4 = vec.fmul_f64x4(lams, rec.F64x4 { x: 1e-9, y: 1e-9, z: 1e-9, w: 1e-9 })
    let l2: rec.F64x4 = vec.fmul_f64x4(l, l)
    let l5: rec.F64x4 = vec.fmul_f64x4(vec.fmul_f64x4(l2, l2), l)
    let hc: f64 = 6.62606957e-34 * 299792458.0
    let hc0: rec.F64x4 = rec.F64x4 { x: hc, y: 0.0, z: 0.0, w: 0.0 }
    let vhc: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(hc0, rec.zero_f64x4())
    let t0: rec.F64x4 = rec.F64x4 { x: T, y: 0.0, z: 0.0, w: 0.0 }
    let vt: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(t0, rec.zero_f64x4())
    let lkb: rec.F64x4 = vec.fmul_f64x4(l, rec.F64x4 { x: 1.3806488e-23, y: 1.3806488e-23, z: 1.3806488e-23, w: 1.3806488e-23 })
    let lkbT: rec.F64x4 = vec.fmul_f64x4(lkb, vt)
    let good_l: rec.Flagx4 = vec.ogt_f64x4_to_flagx4(lams, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let safe_lkbT: rec.F64x4 = vec.select_f64x4(good_l, lkbT, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    let ex: rec.F64x4 = ffi.lml_exp4(vec.fdiv_f64x4(vhc, safe_lkbT))
    let den: rec.F64x4 = vec.fmul_f64x4(l5, vec.fsub_f64x4(ex, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }))
    let good_d: rec.Flagx4 = vec.ogt_f64x4_to_flagx4(den, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let good: rec.Flagx4 = vec.and_flagx4(good_l, good_d)
    let safe_den: rec.F64x4 = vec.select_f64x4(good, den, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    let n0: rec.F64x4 = rec.F64x4 { x: ((2.0 * hc) * 299792458.0), y: 0.0, z: 0.0, w: 0.0 }
    let vnum2: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(n0, rec.zero_f64x4())
    let val: rec.F64x4 = vec.select_f64x4(good, vec.fdiv_f64x4(vnum2, safe_den), rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let s0: rec.F64x4 = rec.F64x4 { x: scale, y: 0.0, z: 0.0, w: 0.0 }
    let vscale: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(s0, rec.zero_f64x4())
    return vec.fmul_f64x4(val, vscale)
}

fn densely_sampled_eval(vals471: usize, lambda: f64) -> f64 {
    let is_null: bool = vals471 == 0
    let ge_lo: bool = lambda >= 359.5
    let in_rng: bool = ge_lo && (lambda <= 830.5)
    if !(!is_null && in_rng) {
        return 0.0
    }
    let lf: f64 = ffi.floor_f64(lambda + 0.5)
    let off: i32 = lf as i32 - 360
    if off as u32 >= 471 as u32 {
        return 0.0
    }
    let v: f64 = mem.load_f64(vals471 + off as u32 as i64 as usize * 8)
    return v
}

// On-demand DenselySampledSpectrum bins for fixed lights and media. Zero is
// a safe sentinel (outside the visible range); reject it after RGB evaluation.
pub fn tabulated_nm(lams: rec.F64x4) -> rec.F64x4 {
    let nm: rec.F64x4 = ffi.floor_v4f64(vec.fadd_f64x4(lams, rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 }))
    let lo: rec.Flagx4 = vec.oge_f64x4_to_flagx4(nm, rec.F64x4 { x: 360.0, y: 360.0, z: 360.0, w: 360.0 })
    let hi: rec.Flagx4 = vec.ole_f64x4_to_flagx4(nm, rec.F64x4 { x: 830.0, y: 830.0, z: 830.0, w: 830.0 })
    let bins: rec.F64x4 = vec.select_f64x4(vec.and_flagx4(lo, hi), nm, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    return bins
}

pub fn densely_sampled_eval4(vals471: usize, lams: rec.F64x4) -> rec.F64x4 {
    if vals471 == 0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let l5: rec.F64x4 = vec.fadd_f64x4(lams, rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 })
    let ge_lo: rec.Flagx4 = vec.oge_f64x4_to_flagx4(l5, rec.F64x4 { x: 359.0, y: 359.0, z: 359.0, w: 359.0 })
    let c0: rec.F64x4 = vec.select_f64x4(ge_lo, l5, rec.F64x4 { x: 359.0, y: 359.0, z: 359.0, w: 359.0 })
    let le_hi: rec.Flagx4 = vec.ole_f64x4_to_flagx4(c0, rec.F64x4 { x: 832.0, y: 832.0, z: 832.0, w: 832.0 })
    let c1: rec.F64x4 = vec.select_f64x4(le_hi, c0, rec.F64x4 { x: 832.0, y: 832.0, z: 832.0, w: 832.0 })
    let lf: rec.F64x4 = ffi.floor_v4f64(c1)
    let off: rec.I32x4 = vec.sub_i32x4(vec.fptosi_f64x4_to_i32x4(lf), rec.I32x4 { x: 360, y: 360, z: 360, w: 360 })
    let o0: i32 = off.x
    let o1: i32 = off.y
    let o2: i32 = off.z
    let o3: i32 = off.w
    let ok0: bool = o0 as u32 < 471 as u32
    let p0: usize = vals471 + (if ok0 { o0 } else { 0 }) as u32 as i64 as usize * 8
    let ld0: f64 = mem.load_f64(p0)
    let v0: f64 = if ok0 { ld0 } else { 0.0 }
    let ok1: bool = o1 as u32 < 471 as u32
    let p1: usize = vals471 + (if ok1 { o1 } else { 0 }) as u32 as i64 as usize * 8
    let ld1: f64 = mem.load_f64(p1)
    let v1: f64 = if ok1 { ld1 } else { 0.0 }
    let ok2: bool = o2 as u32 < 471 as u32
    let p2: usize = vals471 + (if ok2 { o2 } else { 0 }) as u32 as i64 as usize * 8
    let ld2: f64 = mem.load_f64(p2)
    let v2: f64 = if ok2 { ld2 } else { 0.0 }
    let ok3: bool = o3 as u32 < 471 as u32
    let p3: usize = vals471 + (if ok3 { o3 } else { 0 }) as u32 as i64 as usize * 8
    let ld3: f64 = mem.load_f64(p3)
    let v3: f64 = if ok3 { ld3 } else { 0.0 }
    let r0: rec.F64x4 = rec.F64x4 { x: v0, y: 0.0, z: 0.0, w: 0.0 }
    let r1: rec.F64x4 = vec.with_f64x4_1(r0, v1)
    let r2: rec.F64x4 = vec.with_f64x4_2(r1, v2)
    let r3: rec.F64x4 = vec.with_f64x4_3(r2, v3)
    return r3
}

// Evaluate interleaved (lambda, value) pairs with linear interpolation matching pbrt-v4
pub fn piecewise_linear_eval(pairs: usize, nfloats: i32, lambda: f64) -> f64 {
    let bad_p: bool = pairs == 0
    let bad_n: bool = nfloats < 2
    let bad_l: bool = lambda != lambda || lambda != lambda
    if (bad_p || bad_n) || bad_l {
        return 0.0
    }
    let npairs: i32 = (nfloats as u32 >> 1 as u32) as i32
    let lmin: f64 = mem.load_f64(pairs)
    let lmax: f64 = mem.load_f64(pairs + ((npairs - 1) << 1) as u32 as i64 as usize * 8)
    let lt_min: bool = !(lambda >= lmin)
    if lt_min || !(lambda <= lmax) {
        return 0.0
    }
    if npairs == 1 {
        let v_only: f64 = mem.load_f64(pairs + 8)
        return v_only
    }
    var sz: i32 = npairs
    var first: i32 = 0
    while sz > 0 {
        let half: i32 = (sz as u32 >> 1 as u32) as i32
        let mid: i32 = first + half
        let ml: f64 = mem.load_f64(pairs + (mid << 1) as u32 as i64 as usize * 8)
        let le: bool = ml <= lambda
        let mid1: i32 = mid + 1
        let rem1: i32 = (sz - half) - 1
        let first_n: i32 = if le { mid1 } else { first }
        let sz_n: i32 = if le { rem1 } else { half }
        sz = sz_n
        first = first_n
    }
    let o0: i32 = first - 1
    let o1: i32 = if o0 < 0 { 0 } else { o0 }
    let max_o: i32 = npairs - 2
    let i0_64: i64 = ((if o1 > max_o { max_o } else { o1 }) << 1) as u32 as i64
    let lam0: f64 = mem.load_f64(pairs + i0_64 as usize * 8)
    let val0: f64 = mem.load_f64(pairs + (i0_64 + 1) as usize * 8)
    let lam1: f64 = mem.load_f64(pairs + (i0_64 + 2) as usize * 8)
    let val1: f64 = mem.load_f64(pairs + (i0_64 + 3) as usize * 8)
    let num: f64 = lambda - lam0
    let den: f64 = lam1 - lam0
    if !(den < 0.0 || den > 0.0) {
        return val0
    }
    let res: f64 = float_bits.lerp(num / den, val0, val1)
    return res
}

// FP32 CPU visible sampling. As in the C port, use the fdlibm reductions
// for log1p and expm1 and the Arm expf cubic (see c/LICENSES). These kernels
// are bounded by the wavelength range, not replacements for general libm.
fn visible_log1p(arg: f64) -> f64 {
    let r: f64 = ffi.lml_log1p(arg)
    return r
}

fn visible_cosh(arg: f64) -> f64 {
    let r: f64 = ffi.lml_cosh(arg)
    return r
}

// v4 SampleVisibleWavelengths. Use the FP32 atanh identity
// sign(x) * log1p(2a/(1-a))/2, a=abs(x). For a < 1/2 form the
// correction 2a*a/(1-a) separately so 1+a cannot round away a small x.
pub fn sample_visible_wavelength(u: f64) -> f64 {
    let x: f64 = 0.8569106459617615 - (1.8275020122528076 * u)
    let a: f64 = ffi.fabs_f64(x)
    let twice: f64 = a + a
    let den: f64 = 1.0 - a
    let small: bool = a < 0.5
    let num: f64 = if small { twice * a } else { twice }
    let base: f64 = if small { twice } else { 0.0 }
    let l: f64 = visible_log1p(base + (num / den))
    let ath: f64 = ffi.copysign_f64(l * 0.5, x)
    return 538.0 - (138.88888549804688 * ath)
}

pub fn visible_wavelength_pdf(lambda: f64) -> f64 {
    let lt: bool = !(lambda >= 360.0)
    if lt || (lambda > 830.0) {
        return 0.0
    }
    let ch: f64 = visible_cosh(0.007199999876320362 * (lambda - 538.0))
    return 0.003939804155379534 / (ch * ch)
}

// SampledWavelengths::SampleVisible wraps only up > 1. At exactly 1,
// FP32 can put the sampled wavelength just beyond 830 nm. Evaluate the
// PDF from the actual rounded wavelength, including the support test.
pub fn swl_sample_visible(u: f64) -> rec.SampledWavelengths {
    var i: i32 = 0
    var lv: rec.F64x4 = rec.zero_f64x4()
    var pv: rec.F64x4 = rec.zero_f64x4()
    var lams: rec.F64x4 = rec.zero_f64x4()
    var pdfs: rec.F64x4 = rec.zero_f64x4()
    loop {
        let up: f64 = u + (i as u32 as f64 * 0.25)
        let wrap: bool = up > 1.0
        let lam: f64 = sample_visible_wavelength(if wrap { up - 1.0 } else { up })
        let pdf: f64 = visible_wavelength_pdf(lam)
        lams = vec.replace_f64x4(lv, lam, i as i32)
        pdfs = vec.replace_f64x4(pv, pdf, i as i32)
        let next: i32 = i + 1
        if !(next as u32 < 4 as u32) {
            break
        }
        i = next
        lv = lams
        pv = pdfs
    }
    let r0: rec.SampledWavelengths = rec.SampledWavelengths { lambda: lams, density: rec.zero_f64x4() }
    let r1: rec.SampledWavelengths = vec.with_sampled_wavelengths_1(r0, pdfs)
    return r1
}

// SampledWavelengths::TerminateSecondary() (v4/src/pbrt/util/spectrum.h:313-320)
pub fn swl_terminate_secondary(swl: rec.SampledWavelengths) -> rec.SampledWavelengths {
    let pdfs: rec.F64x4 = swl.density
    let z1: bool = pdfs.y == 0.0
    let z2: bool = pdfs.z == 0.0
    let z3: bool = pdfs.w == 0.0
    if (z1 && z2) && z3 {
        return swl
    }
    let new_pdfs: rec.F64x4 = vec.with_f64x4_0(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, pdfs.x * 0.25)
    let res: rec.SampledWavelengths = vec.with_sampled_wavelengths_1(swl, new_pdfs)
    return res
}

pub fn swl_terminate_secondary_ptr(swl_p: usize) {
    let pdf_p: usize = swl_p + layout.SAMPLED_WAVELENGTHS_DENSITY
    let pdfs: rec.F64x4 = codec.read_f64x4(pdf_p)
    let z1: bool = pdfs.y == 0.0
    let z2: bool = pdfs.z == 0.0
    let z3: bool = pdfs.w == 0.0
    if (z1 && z2) && z3 {
        return
    }
    let new_pdfs: rec.F64x4 = vec.with_f64x4_0(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, pdfs.x * 0.25)
    codec.write_f64x4(pdf_p, new_pdfs)
}

// PixelSensor divides L by PDF first. SampledSpectrum::ToXYZ divides
// after multiplying by the matching curve. The call-site flag is constant.
// Accumulate in wavelength order with separate product rounding (CPU v4).
fn swl_to_lut_sum4(lut472: usize, spec: rec.F64x4, swl: rec.SampledWavelengths, sensor: bool) -> rec.F64x4 {
    let pdfs: rec.F64x4 = swl.density
    let l5: rec.F64x4 = vec.fadd_f64x4(swl.lambda, rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 })
    let ge_lo: rec.Flagx4 = vec.oge_f64x4_to_flagx4(l5, rec.F64x4 { x: 359.0, y: 359.0, z: 359.0, w: 359.0 })
    let c0: rec.F64x4 = vec.select_f64x4(ge_lo, l5, rec.F64x4 { x: 359.0, y: 359.0, z: 359.0, w: 359.0 })
    let le_hi: rec.Flagx4 = vec.ole_f64x4_to_flagx4(c0, rec.F64x4 { x: 832.0, y: 832.0, z: 832.0, w: 832.0 })
    let c1: rec.F64x4 = vec.select_f64x4(le_hi, c0, rec.F64x4 { x: 832.0, y: 832.0, z: 832.0, w: 832.0 })
    let lf: rec.F64x4 = ffi.floor_v4f64(c1)
    let off: rec.I32x4 = vec.sub_i32x4(vec.fptosi_f64x4_to_i32x4(lf), rec.I32x4 { x: 360, y: 360, z: 360, w: 360 })
    let ok_value: rec.Flagx4 = vec.ult_i32x4_to_flagx4(off, rec.I32x4 { x: 471, y: 471, z: 471, w: 471 })
    let idx: rec.I32x4 = vec.select_i32x4(ok_value, off, rec.I32x4 { x: 471, y: 471, z: 471, w: 471 })
    let xyz0: rec.F64x4 = codec.read_f64x4(lut472 + idx.x as u32 as i64 as usize * 32)
    let xyz1: rec.F64x4 = codec.read_f64x4(lut472 + idx.y as u32 as i64 as usize * 32)
    let xyz2: rec.F64x4 = codec.read_f64x4(lut472 + idx.z as u32 as i64 as usize * 32)
    let xyz3: rec.F64x4 = codec.read_f64x4(lut472 + idx.w as u32 as i64 as usize * 32)
    var v0: rec.F64x4 = rec.zero_f64x4()
    var v1: rec.F64x4 = rec.zero_f64x4()
    var v2: rec.F64x4 = rec.zero_f64x4()
    var v3: rec.F64x4 = rec.zero_f64x4()
    if sensor {
        let wv: rec.F64x4 = spec_safe_div(spec, pdfs)
        let w0: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(wv, rec.zero_f64x4())
        let a0: rec.F64x4 = vec.fmul_f64x4(xyz0, w0)
        let w1: rec.F64x4 = vec.swizzle_f64x4_1_1_1_1(wv, rec.zero_f64x4())
        let a1: rec.F64x4 = vec.fmul_f64x4(xyz1, w1)
        let w2: rec.F64x4 = vec.swizzle_f64x4_2_2_2_2(wv, rec.zero_f64x4())
        let a2: rec.F64x4 = vec.fmul_f64x4(xyz2, w2)
        let w3: rec.F64x4 = vec.swizzle_f64x4_3_3_3_3(wv, rec.zero_f64x4())
        let a3: rec.F64x4 = vec.fmul_f64x4(xyz3, w3)
        v0 = a0
        v1 = a1
        v2 = a2
        v3 = a3
        return vec.fadd_f64x4(vec.fadd_f64x4(vec.fadd_f64x4(v0, v1), v2), v3)
    }
    let l0: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(spec, rec.zero_f64x4())
    let pdf0: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(pdfs, rec.zero_f64x4())
    let b0: rec.F64x4 = spec_safe_div(vec.fmul_f64x4(xyz0, l0), pdf0)
    let l1: rec.F64x4 = vec.swizzle_f64x4_1_1_1_1(spec, rec.zero_f64x4())
    let pdf1: rec.F64x4 = vec.swizzle_f64x4_1_1_1_1(pdfs, rec.zero_f64x4())
    let b1: rec.F64x4 = spec_safe_div(vec.fmul_f64x4(xyz1, l1), pdf1)
    let l2: rec.F64x4 = vec.swizzle_f64x4_2_2_2_2(spec, rec.zero_f64x4())
    let pdf2: rec.F64x4 = vec.swizzle_f64x4_2_2_2_2(pdfs, rec.zero_f64x4())
    let b2: rec.F64x4 = spec_safe_div(vec.fmul_f64x4(xyz2, l2), pdf2)
    let l3: rec.F64x4 = vec.swizzle_f64x4_3_3_3_3(spec, rec.zero_f64x4())
    let pdf3: rec.F64x4 = vec.swizzle_f64x4_3_3_3_3(pdfs, rec.zero_f64x4())
    let b3: rec.F64x4 = spec_safe_div(vec.fmul_f64x4(xyz3, l3), pdf3)
    v0 = b0
    v1 = b1
    v2 = b2
    v3 = b3
    return vec.fadd_f64x4(vec.fadd_f64x4(vec.fadd_f64x4(v0, v1), v2), v3)
}

pub fn spectrum_cie_xyz_lut() -> usize {
    return data.spec_cie_xyz()
}

// SampledSpectrum -> unscaled Sensor RGB using arbitrary [472 x <4 x float>] LUT (r_bar, g_bar, b_bar, 0)
pub fn swl_to_lut4(lut472: usize, spec: rec.F64x4, swl: rec.SampledWavelengths) -> rec.Vec3f {
    let sum: rec.F64x4 = swl_to_lut_sum4(lut472, spec, swl, true)
    let scaled: rec.F64x4 = vec.fmul_f64x4(sum, rec.F64x4 { x: 0.25, y: 0.25, z: 0.25, w: 0.25 })
    let v0: rec.Vec3f = rec.Vec3f { x: scaled.x, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, scaled.y)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, scaled.z)
    return v2
}

// SampledSpectrum -> unscaled CIE XYZ = 0.25 * sum_i(CIE(lam_i) * safe_div(spec_i, pdf_i))
// Matches pbrt-v4 PixelSensor::ToSensorRGB (without / CIE_Y_integral, avoiding /106.856895 * 106.856895).
pub fn swl_to_xyz_unscaled(spec: rec.F64x4, swl: rec.SampledWavelengths) -> rec.Vec3f {
    let sum: rec.F64x4 = swl_to_lut_sum4(data.spec_cie_xyz(), spec, swl, true)
    let scaled: rec.F64x4 = vec.fmul_f64x4(sum, rec.F64x4 { x: 0.25, y: 0.25, z: 0.25, w: 0.25 })
    let v0: rec.Vec3f = rec.Vec3f { x: scaled.x, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, scaled.y)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, scaled.z)
    return v2
}

pub fn swl_to_xyz(spec: rec.F64x4, swl: rec.SampledWavelengths) -> rec.Vec3f {
    let sum: rec.F64x4 = swl_to_lut_sum4(data.spec_cie_xyz(), spec, swl, false)
    let scaled: rec.F64x4 = vec.fdiv_f64x4(vec.fmul_f64x4(sum, rec.F64x4 { x: 0.25, y: 0.25, z: 0.25, w: 0.25 }), rec.F64x4 { x: 106.856895, y: 106.856895, z: 106.856895, w: 106.856895 })
    let v0: rec.Vec3f = rec.Vec3f { x: scaled.x, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, scaled.y)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, scaled.z)
    return v2
}

pub fn rgb_sigmoid_poly_sample4(poly: rec.RGBSigmoidPoly, lams: rec.F64x4) -> rec.F64x4 {
    let v0a: rec.F64x4 = rec.F64x4 { x: poly.a, y: 0.0, z: 0.0, w: 0.0 }
    let vc0: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(v0a, rec.zero_f64x4())
    let v1a: rec.F64x4 = rec.F64x4 { x: poly.b, y: 0.0, z: 0.0, w: 0.0 }
    let vc1: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(v1a, rec.zero_f64x4())
    let v2a: rec.F64x4 = rec.F64x4 { x: poly.c, y: 0.0, z: 0.0, w: 0.0 }
    let vc2: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(v2a, rec.zero_f64x4())
    let t0: rec.F64x4 = ffi.fma_v4f64(vc0, lams, vc1)
    let x: rec.F64x4 = ffi.fma_v4f64(t0, lams, vc2)
    let opx2: rec.F64x4 = vec.fadd_f64x4(vec.fmul_f64x4(x, x), rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    let den_sig: rec.F64x4 = ffi.sqrt_v4f64(opx2)
    let ratio: rec.F64x4 = vec.fdiv_f64x4(x, vec.fmul_f64x4(den_sig, rec.F64x4 { x: 2.0, y: 2.0, z: 2.0, w: 2.0 }))
    let s0: rec.F64x4 = vec.fadd_f64x4(ratio, rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 })
    let phi: rec.Flagx4 = vec.oge_f64x4_to_flagx4(x, rec.F64x4 { x: mem.f64_from_bits(0x7ff0000000000000), y: mem.f64_from_bits(0x7ff0000000000000), z: mem.f64_from_bits(0x7ff0000000000000), w: mem.f64_from_bits(0x7ff0000000000000) })
    let plo: rec.Flagx4 = vec.ole_f64x4_to_flagx4(x, rec.F64x4 { x: mem.f64_from_bits(0xfff0000000000000), y: mem.f64_from_bits(0xfff0000000000000), z: mem.f64_from_bits(0xfff0000000000000), w: mem.f64_from_bits(0xfff0000000000000) })
    let s1: rec.F64x4 = vec.select_f64x4(phi, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, s0)
    let res: rec.F64x4 = vec.select_f64x4(plo, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, s1)
    return res
}

// Bake RGB albedo [0,1] -> <c0, c1, c2, 1.0> once at scene/material load time
fn rgb_albedo_bake(rgb_in: rec.Vec3f) -> rec.F64x4 {
    let res: rec.F64x4 = rgb_albedo_bake_in_space(data.cs_srgb(), rgb_in)
    return res
}

pub fn rgb_albedo_bake_in_space(space: usize, rgb_in: rec.Vec3f) -> rec.F64x4 {
    let tbl: usize = mem.load_usize(space + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let r: f64 = float_bits.clampf(rgb_in.x, 0.0, 1.0)
    let g: f64 = float_bits.clampf(rgb_in.y, 0.0, 1.0)
    let b: f64 = float_bits.clampf(rgb_in.z, 0.0, 1.0)
    let rgb: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
    let poly: rec.RGBSigmoidPoly = rgb2spec_eval(tbl, rgb)
    let v0: rec.F64x4 = rec.F64x4 { x: poly.a, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F64x4 = vec.with_f64x4_1(v0, poly.b)
    let v2: rec.F64x4 = vec.with_f64x4_2(v1, poly.c)
    let v3: rec.F64x4 = vec.with_f64x4_3(v2, 1.0)
    return v3
}

// Bake unbounded RGB [0, inf) -> <c0, c1, c2, scale> once at load time (scale=0 iff black)
pub fn rgb_unbounded_bake(rgb_in: rec.Vec3f) -> rec.F64x4 {
    let res: rec.F64x4 = rgb_unbounded_bake_in_space(data.cs_srgb(), rgb_in)
    return res
}

pub fn rgb_unbounded_bake_in_space(space: usize, rgb_in: rec.Vec3f) -> rec.F64x4 {
    let r: f64 = float_bits.clampf(rgb_in.x, 0.0, 1e30)
    let g: f64 = float_bits.clampf(rgb_in.y, 0.0, 1e30)
    let b: f64 = float_bits.clampf(rgb_in.z, 0.0, 1e30)
    let m0: f64 = if g > r { g } else { r }
    let m: f64 = if b > m0 { b } else { m0 }
    if !(m > 0.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let sc: f64 = 2.0 * m
    let rs: f64 = r / sc
    let gs: f64 = g / sc
    let rgb_n: rec.Vec3f = linalg_shims.vec3_make(rs, gs, b / sc)
    let tbl: usize = mem.load_usize(space + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let poly: rec.RGBSigmoidPoly = rgb2spec_eval(tbl, rgb_n)
    let v0: rec.F64x4 = rec.F64x4 { x: poly.a, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F64x4 = vec.with_f64x4_1(v0, poly.b)
    let v2: rec.F64x4 = vec.with_f64x4_2(v1, poly.c)
    let v3: rec.F64x4 = vec.with_f64x4_3(v2, sc)
    return v3
}

pub fn rgb_poly4_eval(poly4: rec.F64x4, lams: rec.F64x4) -> rec.F64x4 {
    let sc: f64 = poly4.w
    if sc <= 0.0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let z0: bool = poly4.x == 0.0
    let z1: bool = poly4.y == 0.0
    let z2: bool = poly4.z == 0.0
    if (z0 && z1) && z2 {
        let vh0: rec.F64x4 = rec.F64x4 { x: (sc * 0.5), y: 0.0, z: 0.0, w: 0.0 }
        let vh: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(vh0, rec.zero_f64x4())
        return vh
    }
    let vc0: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(poly4, rec.zero_f64x4())
    let vc1: rec.F64x4 = vec.swizzle_f64x4_1_1_1_1(poly4, rec.zero_f64x4())
    let vc2: rec.F64x4 = vec.swizzle_f64x4_2_2_2_2(poly4, rec.zero_f64x4())
    let vsc: rec.F64x4 = vec.swizzle_f64x4_3_3_3_3(poly4, rec.zero_f64x4())
    let t0: rec.F64x4 = ffi.fma_v4f64(vc0, lams, vc1)
    let x: rec.F64x4 = ffi.fma_v4f64(t0, lams, vc2)
    let opx2: rec.F64x4 = vec.fadd_f64x4(vec.fmul_f64x4(x, x), rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    let den_sig: rec.F64x4 = ffi.sqrt_v4f64(opx2)
    let ratio: rec.F64x4 = vec.fdiv_f64x4(x, vec.fmul_f64x4(den_sig, rec.F64x4 { x: 2.0, y: 2.0, z: 2.0, w: 2.0 }))
    let s0: rec.F64x4 = vec.fadd_f64x4(ratio, rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 })
    let phi: rec.Flagx4 = vec.oge_f64x4_to_flagx4(x, rec.F64x4 { x: mem.f64_from_bits(0x7ff0000000000000), y: mem.f64_from_bits(0x7ff0000000000000), z: mem.f64_from_bits(0x7ff0000000000000), w: mem.f64_from_bits(0x7ff0000000000000) })
    let plo: rec.Flagx4 = vec.ole_f64x4_to_flagx4(x, rec.F64x4 { x: mem.f64_from_bits(0xfff0000000000000), y: mem.f64_from_bits(0xfff0000000000000), z: mem.f64_from_bits(0xfff0000000000000), w: mem.f64_from_bits(0xfff0000000000000) })
    let s1: rec.F64x4 = vec.select_f64x4(phi, rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, s0)
    let s2: rec.F64x4 = vec.select_f64x4(plo, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, s1)
    return vec.fmul_f64x4(s2, vsc)
}

// Fast evaluation of baked illuminant <c0, c1, c2, scale> times the source white.
fn rgb_poly4_illum_eval(poly4: rec.F64x4, lams: rec.F64x4) -> rec.F64x4 {
    let res: rec.F64x4 = rgb_poly4_illum_eval_in_space(data.cs_srgb(), poly4, lams)
    return res
}

pub fn rgb_poly4_illum_eval_in_space(space: usize, poly4: rec.F64x4, lams: rec.F64x4) -> rec.F64x4 {
    let base: rec.F64x4 = rgb_poly4_eval(poly4, lams)
    let il: usize = mem.load_usize(space + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let vil: rec.F64x4 = densely_sampled_eval4(il, lams)
    return vec.fmul_f64x4(base, vil)
}

fn find_interval_f32_for_f64(arr: usize, n: i32, x: f64) -> i32 {
    let hi0: i32 = n - 2
    var first: i32 = 1
    var len_value: i32 = hi0
    while !(len_value <= 0) {
        let half: i32 = len_value >> 1
        let mid: i32 = first + half
        let mv_f: f32 = mem.load_f32(arr + mid as i64 as usize * 4)
        let le: bool = mv_f as f64 <= x
        let first_n: i32 = if le { mid + 1 } else { first }
        let len_n: i32 = if le { (len_value - half) - 1 } else { half }
        first = first_n
        len_value = len_n
    }
    let r0: i32 = first - 1
    let r1: i32 = if r0 < 0 { 0 } else { r0 }
    return if r1 > hi0 { hi0 } else { r1 }
}

pub fn rgb2spec_eval(table_bin: usize, rgb: rec.Vec3f) -> rec.RGBSigmoidPoly {
    let r: f64 = float_bits.clampf(rgb.x, 0.0, 1.0)
    let g: f64 = float_bits.clampf(rgb.y, 0.0, 1.0)
    let b: f64 = float_bits.clampf(rgb.z, 0.0, 1.0)
    let eq_rg: bool = r == g
    if eq_rg && (g == b) {
        let is_r0: bool = r <= 0.0
        var c2_g: f64 = 0.0
        if is_r0 || (r >= 1.0) {
            let c2_ext: f64 = if is_r0 { mem.f64_from_bits(0xfff0000000000000) } else { mem.f64_from_bits(0x7ff0000000000000) }
            c2_g = c2_ext
        } else {
            let den: f64 = ffi.sqrt_f64(r * (1.0 - r))
            let c2_mid: f64 = (r - 0.5) / den
            c2_g = c2_mid
        }
        let g0p: rec.RGBSigmoidPoly = rec.RGBSigmoidPoly { a: 0.0, b: 0.0, c: 0.0 }
        let g1p: rec.RGBSigmoidPoly = vec.with_rgbsigmoid_poly_1(g0p, 0.0)
        let g2p: rec.RGBSigmoidPoly = vec.with_rgbsigmoid_poly_2(g1p, c2_g)
        return g2p
    }
    if table_bin != 0 {
        let res32: i32 = mem.load_i32(table_bin)
        if !(res32 < 2) {
            let scale_p: usize = table_bin + 4
            let res64: i64 = res32 as i64
            let data_p: usize = table_bin + (4 + (res64 << 2)) as usize
            let g_ge_r: bool = g >= r
            let max0: i32 = g_ge_r as i32
            let max0_v: f64 = if g_ge_r { g } else { r }
            let b_ge_m: bool = b >= max0_v
            let maxc: i32 = if b_ge_m { 2 } else { max0 }
            let z_node: f32 = (if b_ge_m { b } else { max0_v }) as f32
            let z: f64 = z_node as f64
            if z > 0.0 {
                let is_m0: bool = maxc == 0
                let is_m1: bool = maxc == 1
                let x_raw: f64 = if is_m1 { b } else { if is_m0 { g } else { r } }
                let y_raw: f64 = if is_m1 { r } else { if is_m0 { b } else { g } }
                let res_m1f: f64 = (res32 - 1) as f64
                let x_num: f64 = x_raw * res_m1f
                let y_num: f64 = y_raw * res_m1f
                let x_sc: f64 = (x_num / z) as f32 as f64
                let y_sc: f64 = (y_num / z) as f32 as f64
                let xf: f64 = ffi.floor_f64(x_sc)
                let yf: f64 = ffi.floor_f64(y_sc)
                let xi0: i32 = xf as i32
                let yi0: i32 = yf as i32
                let res_m2: i32 = res32 - 2
                let xi_hi: bool = xi0 > res_m2
                let xi_lo: bool = xi0 < 0
                let xi: i32 = if xi_lo { 0 } else { if xi_hi { res_m2 } else { xi0 } }
                let yi_hi: bool = yi0 > res_m2
                let yi_lo: bool = yi0 < 0
                let yi: i32 = if yi_lo { 0 } else { if yi_hi { res_m2 } else { yi0 } }
                let candidate: i32 = find_interval_f32_for_f64(scale_p, res32, z)
                let knot_f: f32 = mem.load_f32(scale_p + candidate as usize * 4)
                let equal: bool = knot_f as f64 == z
                let use_prev: bool = equal && (candidate > 0)
                let zi: i32 = if use_prev { candidate - 1 } else { candidate }
                let dx: f64 = x_sc - xi as f64
                let dy: f64 = y_sc - yi as f64
                let zi64: i64 = zi as i64
                let z0p: usize = scale_p + zi64 as usize * 4
                let zs0_f: f32 = mem.load_f32(z0p)
                let zs1_f: f32 = mem.load_f32(z0p + 4)
                let dz_num: f32 = z_node - zs0_f
                let dz: f64 = (dz_num / (zs1_f - zs0_f)) as f64
                let s_y: i64 = res64 * 3
                let s_z: i64 = res64 * s_y
                let o_m: i64 = maxc as i64 * (res64 * s_z)
                let o_z: i64 = zi64 * s_z
                let o_y: i64 = yi as i64 * s_y
                let o_x: i64 = xi as i64 * 3
                let o01: i64 = o_m + o_z
                let base: i64 = o01 + (o_y + o_x)
                let omx: f64 = 1.0 - dx
                let omy: f64 = 1.0 - dy
                let omz: f64 = 1.0 - dz
                let o000: i64 = base + 0
                let o100: i64 = base + 3
                let o010: i64 = base + s_y
                let o110: i64 = o100 + s_y
                let o001: i64 = base + s_z
                let o101: i64 = o100 + s_z
                let o011: i64 = o010 + s_z
                let o111: i64 = o110 + s_z
                let v000_f: rec.F32x3 = codec.read_f32x3(data_p + o000 as usize * 4)
                let v100_f: rec.F32x3 = codec.read_f32x3(data_p + o100 as usize * 4)
                let v010_f: rec.F32x3 = codec.read_f32x3(data_p + o010 as usize * 4)
                let v110_f: rec.F32x3 = codec.read_f32x3(data_p + o110 as usize * 4)
                let v001_f: rec.F32x3 = codec.read_f32x3(data_p + o001 as usize * 4)
                let v101_f: rec.F32x3 = codec.read_f32x3(data_p + o101 as usize * 4)
                let v011_f: rec.F32x3 = codec.read_f32x3(data_p + o011 as usize * 4)
                let v111_f: rec.F32x3 = codec.read_f32x3(data_p + o111 as usize * 4)
                let dxa: rec.F64x3 = rec.F64x3 { x: dx, y: 0.0, z: 0.0 }
                let vdx: rec.F64x3 = vec.swizzle_f64x3_0_0_0(dxa, rec.zero_f64x3())
                let omxa: rec.F64x3 = rec.F64x3 { x: omx, y: 0.0, z: 0.0 }
                let vomx: rec.F64x3 = vec.swizzle_f64x3_0_0_0(omxa, rec.zero_f64x3())
                let dya: rec.F64x3 = rec.F64x3 { x: dy, y: 0.0, z: 0.0 }
                let vdy: rec.F64x3 = vec.swizzle_f64x3_0_0_0(dya, rec.zero_f64x3())
                let omya: rec.F64x3 = rec.F64x3 { x: omy, y: 0.0, z: 0.0 }
                let vomy: rec.F64x3 = vec.swizzle_f64x3_0_0_0(omya, rec.zero_f64x3())
                let dza: rec.F64x3 = rec.F64x3 { x: dz, y: 0.0, z: 0.0 }
                let vdz: rec.F64x3 = vec.swizzle_f64x3_0_0_0(dza, rec.zero_f64x3())
                let omza: rec.F64x3 = rec.F64x3 { x: omz, y: 0.0, z: 0.0 }
                let vomz: rec.F64x3 = vec.swizzle_f64x3_0_0_0(omza, rec.zero_f64x3())
                let c00_hi: rec.F64x3 = vec.fmul_f64x3(vdx, vec.fpext_f32x3_to_f64x3(v100_f))
                let c00: rec.F64x3 = vec.fadd_f64x3(vec.fmul_f64x3(vomx, vec.fpext_f32x3_to_f64x3(v000_f)), c00_hi)
                let c10_hi: rec.F64x3 = vec.fmul_f64x3(vdx, vec.fpext_f32x3_to_f64x3(v110_f))
                let c10: rec.F64x3 = vec.fadd_f64x3(vec.fmul_f64x3(vomx, vec.fpext_f32x3_to_f64x3(v010_f)), c10_hi)
                let c01_hi: rec.F64x3 = vec.fmul_f64x3(vdx, vec.fpext_f32x3_to_f64x3(v101_f))
                let c01: rec.F64x3 = vec.fadd_f64x3(vec.fmul_f64x3(vomx, vec.fpext_f32x3_to_f64x3(v001_f)), c01_hi)
                let c11_hi: rec.F64x3 = vec.fmul_f64x3(vdx, vec.fpext_f32x3_to_f64x3(v111_f))
                let c11: rec.F64x3 = vec.fadd_f64x3(vec.fmul_f64x3(vomx, vec.fpext_f32x3_to_f64x3(v011_f)), c11_hi)
                let c0y_hi: rec.F64x3 = vec.fmul_f64x3(vdy, c10)
                let c0y: rec.F64x3 = vec.fadd_f64x3(vec.fmul_f64x3(vomy, c00), c0y_hi)
                let c1y_hi: rec.F64x3 = vec.fmul_f64x3(vdy, c11)
                let cv_v_hi: rec.F64x3 = vec.fmul_f64x3(vdz, vec.fadd_f64x3(vec.fmul_f64x3(vomy, c01), c1y_hi))
                let cv_v: rec.F64x3 = vec.fadd_f64x3(vec.fmul_f64x3(vomz, c0y), cv_v_hi)
                let rp0: rec.RGBSigmoidPoly = rec.RGBSigmoidPoly { a: cv_v.x, b: 0.0, c: 0.0 }
                let rp1: rec.RGBSigmoidPoly = vec.with_rgbsigmoid_poly_1(rp0, cv_v.y)
                let rp2: rec.RGBSigmoidPoly = vec.with_rgbsigmoid_poly_2(rp1, cv_v.z)
                return rp2
            }
        }
    }
    let bk0: rec.RGBSigmoidPoly = rec.RGBSigmoidPoly { a: 0.0, b: 0.0, c: 0.0 }
    let bk1: rec.RGBSigmoidPoly = vec.with_rgbsigmoid_poly_1(bk0, 0.0)
    let bk2: rec.RGBSigmoidPoly = vec.with_rgbsigmoid_poly_2(bk1, mem.f64_from_bits(0xfff0000000000000))
    return bk2
}

fn xyz_from_xy(xy: rec.Vec2f) -> rec.Vec3f {
    let x: f64 = xy.x
    let y: f64 = xy.y
    if !(y < 0.0 || y > 0.0) {
        let rz: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 0.0)
        return rz
    }
    let X: f64 = x / y
    let r: rec.Vec3f = linalg_shims.vec3_make(X, 1.0, (1.0 - (x + y)) / y)
    return r
}

fn colorspace_init(cs: usize, r_xy: rec.Vec2f, g_xy: rec.Vec2f, b_xy: rec.Vec2f, illum_name: usize, rgb2spec_bin: usize) {
    let nf: usize = mem.stack(4, 4)
    let norm: usize = mem.stack(4, 4)
    let xyz_from_rgb: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 8)
    let rgb_from_xyz: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 8)
    mem.store_i32(nf, 0)
    mem.store_i32(norm, 0)
    let cs_null: bool = cs == 0
    if cs_null || (illum_name == 0) {
        return
    }
    let pairs: usize = spectrum_data.find_named_spectrum(illum_name, nf, norm)
    let nfloats: i32 = mem.load_i32(nf)
    let do_norm: i32 = mem.load_i32(norm)
    let no_pairs: bool = pairs == 0
    if no_pairs || (nfloats < 2) {
        return
    }
    let illum471: usize = ffi.lml_alloc_zero(3768 as i64)
    if illum471 == 0 {
        return
    }
    var yi: i32 = 0
    var ysum: f64 = 0.0
    var ysum1: f64 = 0.0
    loop {
        let val: f64 = piecewise_linear_eval(pairs, nfloats, (yi + 360) as f64)
        let yi64: i64 = yi as i64
        mem.store_f64(illum471 + yi64 as usize * 8, val)
        let cy: f64 = mem.load_f64(data.spec_cie_y() + yi64 as usize * 8)
        ysum1 = ysum + (val * cy)
        let yi1: i32 = yi + 1
        if !(yi1 < 471) {
            break
        }
        yi = yi1
        ysum = ysum1
    }
    let need_n0: bool = do_norm != 0
    let need_n: bool = need_n0 && (ysum1 > 0.0)
    let sc: f64 = if need_n { 106.856895 / ysum1 } else { 1.0 }
    var xi: i32 = 0
    var wx: f64 = 0.0
    var wy: f64 = 0.0
    var wz: f64 = 0.0
    var wx1: f64 = 0.0
    var wy1: f64 = 0.0
    var wz1: f64 = 0.0
    loop {
        let xi64: i64 = xi as i64
        let ip2: usize = illum471 + xi64 as usize * 8
        let v0: f64 = mem.load_f64(ip2)
        let v: f64 = v0 * sc
        mem.store_f64(ip2, v)
        let cxv: f64 = mem.load_f64(data.spec_cie_x() + xi64 as usize * 8)
        let cyv: f64 = mem.load_f64(data.spec_cie_y() + xi64 as usize * 8)
        let czv: f64 = mem.load_f64(data.spec_cie_z() + xi64 as usize * 8)
        wx1 = wx + (v * cxv)
        wy1 = wy + (v * cyv)
        wz1 = wz + (v * czv)
        let xi1: i32 = xi + 1
        if !(xi1 < 471) {
            break
        }
        xi = xi1
        wx = wx1
        wy = wy1
        wz = wz1
    }
    let Wx: f64 = wx1 / 106.856895
    let Wy: f64 = wy1 / 106.856895
    let Wz: f64 = wz1 / 106.856895
    let W: rec.Vec3f = linalg_shims.vec3_make(Wx, Wy, Wz)
    let wsum: f64 = (Wx + Wy) + Wz
    if wsum > 0.0 {
        let w_x: f64 = Wx / wsum
        let w_y: f64 = Wy / wsum
        let w_xy0: rec.Vec2f = rec.Vec2f { x: w_x, y: 0.0 }
        let w_xy: rec.Vec2f = vec.with_vec2f_1(w_xy0, w_y)
        let R: rec.Vec3f = xyz_from_xy(r_xy)
        let G: rec.Vec3f = xyz_from_xy(g_xy)
        let B: rec.Vec3f = xyz_from_xy(b_xy)
        let solved: i32 = ffi.lml_color_matrices_f64(R, G, B, W, xyz_from_rgb, rgb_from_xyz)
        if solved != 0 {
            let f6: usize = cs + layout.RGB_COLOR_SPACE_ILLUMINANT
            let old_illum: usize = mem.load_usize(f6)
            ffi.lml_free(old_illum)
            codec.write_vec2f(cs + layout.RGB_COLOR_SPACE_RED, r_xy)
            codec.write_vec2f(cs + layout.RGB_COLOR_SPACE_GREEN, g_xy)
            codec.write_vec2f(cs + layout.RGB_COLOR_SPACE_BLUE, b_xy)
            codec.write_vec2f(cs + layout.RGB_COLOR_SPACE_WHITE, w_xy)
            let m_xfr: rec.SquareMatrix3 = codec.read_square_matrix3(xyz_from_rgb)
            let m_rfx: rec.SquareMatrix3 = codec.read_square_matrix3(rgb_from_xyz)
            codec.write_square_matrix3(cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB, m_xfr)
            codec.write_square_matrix3(cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, m_rfx)
            mem.store_usize(f6, illum471)
            mem.store_usize(cs + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE, rgb2spec_bin)
            return
        }
    }
    ffi.lml_free(illum471)
}

pub fn colorspace_init_std(srgb_bin: usize, dcip3_bin: usize, rec2020_bin: usize, aces_bin: usize) {
    let sr_r: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.64, y: 0.0 }, 0.33)
    let sr_g: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.3, y: 0.0 }, 0.6)
    let sr_b: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.15, y: 0.0 }, 0.06)
    colorspace_init(data.cs_srgb(), sr_r, sr_g, sr_b, mem.literal("stdillum-D65"), srgb_bin)
    let p3_r: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.68, y: 0.0 }, 0.32)
    let p3_g: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.265, y: 0.0 }, 0.69)
    colorspace_init(data.cs_dcip3(), p3_r, p3_g, sr_b, mem.literal("stdillum-D65"), dcip3_bin)
    let r2_r: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.708, y: 0.0 }, 0.292)
    let r2_g: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.17, y: 0.0 }, 0.797)
    let r2_b: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.131, y: 0.0 }, 0.046)
    colorspace_init(data.cs_rec2020(), r2_r, r2_g, r2_b, mem.literal("stdillum-D65"), rec2020_bin)
    let ac_r: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.7347, y: 0.0 }, 0.2653)
    let ac_g: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.0, y: 0.0 }, 1.0)
    let ac_b: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.0001, y: 0.0 }, -0.077)
    colorspace_init(data.cs_aces(), ac_r, ac_g, ac_b, mem.literal("illum-acesD60"), aces_bin)
}

pub fn colorspace_srgb() -> usize {
    return data.cs_srgb()
}

// Scene color spaces are immutable. A zero-initialized descriptor means sRGB.
pub fn rgb_source_space(slot: usize) -> usize {
    let raw: usize = mem.load_usize(slot)
    let cs: usize = if raw == 0 { data.cs_srgb() } else { raw }
    return cs
}

// Image IDs follow exr_detect_colorspace. Untagged images use sRGB.
pub fn colorspace_for_image(id: i32) -> usize {
    match id {
        2 => {
            return data.cs_dcip3()
        }
        3 => {
            return data.cs_rec2020()
        }
        4 => {
            return data.cs_aces()
        }
        _ => {
            return data.cs_srgb()
        }
    }
}

// Exact SpectrumToPhotometric(&cs->illuminant) = InnerProduct(illum471, CIE_Y).
pub fn colorspace_illuminant_photometric(cs: usize) -> f64 {
    let use_cs: usize = if cs == 0 { data.cs_srgb() } else { cs }
    let illum: usize = mem.load_usize(use_cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    if illum == 0 {
        return 106.856895
    }
    var i: i64 = 0
    var sum: f64 = 0.0
    var sum1: f64 = 0.0
    loop {
        let iv: f64 = mem.load_f64(illum + i as usize * 8)
        let cy: f64 = mem.load_f64(data.spec_cie_y() + i as usize * 8)
        sum1 = sum + (iv * cy)
        let i1: i64 = i + 1
        if !(i1 as u64 < 471 as u64) {
            break
        }
        i = i1
        sum = sum1
    }
    return sum1
}

pub fn colorspace_get_named(name: usize) -> usize {
    let e1: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("srgb"))
    if e1 != 0 {
        return data.cs_srgb()
    }
    let e2: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("dci-p3"))
    if e2 != 0 {
        return data.cs_dcip3()
    }
    let e3: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("rec2020"))
    if e3 != 0 {
        return data.cs_rec2020()
    }
    let e4: i32 = ffi.lml_str_eq_ascii_icase(name, mem.literal("aces2065-1"))
    return if e4 != 0 { data.cs_aces() } else { 0 }
}

fn xyz_to_srgb_clamped(xyz: rec.Vec3f) -> rec.Vec3f {
    let illum: usize = mem.load_usize(data.cs_srgb() + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let has_cs: bool = illum != 0
    let mat: usize = if has_cs { data.cs_srgb() + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ } else { data.srgb_rgb_from_xyz_fb() }
    let rgb: rec.Vec3f = linalg_shims.mat3_mul_vec3(mat, xyz)
    let rc: f64 = float_bits.clampf(rgb.x, 0.0, mem.f64_from_bits(0x7ff0000000000000))
    let gc: f64 = float_bits.clampf(rgb.y, 0.0, mem.f64_from_bits(0x7ff0000000000000))
    let bc: f64 = float_bits.clampf(rgb.z, 0.0, mem.f64_from_bits(0x7ff0000000000000))
    let res: rec.Vec3f = linalg_shims.vec3_make(rc, gc, bc)
    return res
}

pub fn spectrum_blackbody_to_rgb(T_f: f64) -> rec.Vec3f {
    if !(T_f > 0.0) {
        return rec.zero_vec3f()
    }
    var i: i32 = 0
    var sx: f64 = 0.0
    var sy: f64 = 0.0
    var sz: f64 = 0.0
    var sx1: f64 = 0.0
    var sy1: f64 = 0.0
    var sz1: f64 = 0.0
    loop {
        let v: f64 = blackbody_normalized((i + 360) as f64, T_f)
        let i64_value: i64 = i as u32 as i64
        let cx: f64 = mem.load_f64(data.spec_cie_x() + i64_value as usize * 8)
        let cy: f64 = mem.load_f64(data.spec_cie_y() + i64_value as usize * 8)
        let cz: f64 = mem.load_f64(data.spec_cie_z() + i64_value as usize * 8)
        sx1 = sx + (v * cx)
        sy1 = sy + (v * cy)
        sz1 = sz + (v * cz)
        let i1: i32 = i + 1
        if !(i1 < 471) {
            break
        }
        i = i1
        sx = sx1
        sy = sy1
        sz = sz1
    }
    if !(sy1 > 0.0) {
        return rec.zero_vec3f()
    }
    let X: f64 = sx1 / sy1
    let xyz: rec.Vec3f = linalg_shims.vec3_make(X, 1.0, sz1 / sy1)
    let rgb: rec.Vec3f = xyz_to_srgb_clamped(xyz)
    return rgb
}

// Unnormalized blackbody -> linear sRGB via SpectrumToXYZ (dividing by CIE_Y_integral, NOT sy1).
// Used for PortalImageInfiniteLight without filename (pbrt-v4 lights.cpp:1582-1619).
pub fn spectrum_blackbody_to_rgb_unnorm(T_f: f64) -> rec.Vec3f {
    if !(T_f > 0.0) {
        return rec.zero_vec3f()
    }
    var i: i32 = 0
    var sx: f64 = 0.0
    var sy: f64 = 0.0
    var sz: f64 = 0.0
    var sx1: f64 = 0.0
    var sy1: f64 = 0.0
    var sz1: f64 = 0.0
    loop {
        let v: f64 = blackbody_normalized((i + 360) as f64, T_f)
        let i64_value: i64 = i as u32 as i64
        let cx: f64 = mem.load_f64(data.spec_cie_x() + i64_value as usize * 8)
        let cy: f64 = mem.load_f64(data.spec_cie_y() + i64_value as usize * 8)
        let cz: f64 = mem.load_f64(data.spec_cie_z() + i64_value as usize * 8)
        sx1 = sx + (v * cx)
        sy1 = sy + (v * cy)
        sz1 = sz + (v * cz)
        let i1: i32 = i + 1
        if !(i1 < 471) {
            break
        }
        i = i1
        sx = sx1
        sy = sy1
        sz = sz1
    }
    let X: f64 = sx1 / 106.856895
    let Y: f64 = sy1 / 106.856895
    let xyz: rec.Vec3f = linalg_shims.vec3_make(X, Y, sz1 / 106.856895)
    let rgb: rec.Vec3f = xyz_to_srgb_clamped(xyz)
    return rgb
}

// Unnormalized piecewise-linear (lambda, val) -> linear sRGB via SpectrumToXYZ (no D65, / CIE_Y_integral).
pub fn spectrum_pairs_to_rgb_unnorm(pairs: usize, nfloats: i32) -> rec.Vec3f {
    let bad_p: bool = pairs == 0
    if bad_p || (nfloats < 2) {
        return rec.zero_vec3f()
    }
    var i: i32 = 0
    var sx: f64 = 0.0
    var sy: f64 = 0.0
    var sz: f64 = 0.0
    var sx1: f64 = 0.0
    var sy1: f64 = 0.0
    var sz1: f64 = 0.0
    loop {
        let v: f64 = piecewise_linear_eval(pairs, nfloats, (i + 360) as f64)
        let i64_value: i64 = i as u32 as i64
        let cx: f64 = mem.load_f64(data.spec_cie_x() + i64_value as usize * 8)
        let cy: f64 = mem.load_f64(data.spec_cie_y() + i64_value as usize * 8)
        let cz: f64 = mem.load_f64(data.spec_cie_z() + i64_value as usize * 8)
        sx1 = sx + (v * cx)
        sy1 = sy + (v * cy)
        sz1 = sz + (v * cz)
        let i1: i32 = i + 1
        if !(i1 < 471) {
            break
        }
        i = i1
        sx = sx1
        sy = sy1
        sz = sz1
    }
    let X: f64 = sx1 / 106.856895
    let Y: f64 = sy1 / 106.856895
    let xyz: rec.Vec3f = linalg_shims.vec3_make(X, Y, sz1 / 106.856895)
    let rgb: rec.Vec3f = xyz_to_srgb_clamped(xyz)
    return rgb
}

// Convert piecewise-linear (lambda, val) pairs to linear sRGB.
// is_illuminant=1: normalize Y to 1.0 (stdillum-*); is_illuminant=0: reflect/scale under D65 illuminant if initialized.
pub fn spectrum_pairs_to_rgb(pairs: usize, nfloats: i32, is_illuminant: i32) -> rec.Vec3f {
    let bad_p: bool = pairs == 0
    if bad_p || (nfloats < 2) {
        return rec.zero_vec3f()
    }
    let illum: usize = mem.load_usize(data.cs_srgb() + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let is_il: bool = is_illuminant != 0
    let use_d65_0: bool = illum != 0
    let not_il: bool = !is_il
    let use_d65: bool = use_d65_0 && not_il
    let npairs: i32 = (nfloats as u32 >> 1 as u32) as i32
    if not_il && (npairs >= 2) {
        let lmin: f64 = mem.load_f64(pairs)
        let lmax: f64 = mem.load_f64(pairs + ((npairs - 1) << 1) as u32 as i64 as usize * 8)
        let cv0: f64 = mem.load_f64(pairs + 8)
        let cov_lo: bool = lmin <= 360.0
        let cov_hi: bool = lmax >= 830.0
        let v0_ge0: bool = cv0 >= 0.0
        let v0_fin: bool = cv0 < mem.f64_from_bits(0x7ff0000000000000)
        let cov_ok: bool = cov_lo && cov_hi
        if cov_ok && (v0_ge0 && v0_fin) {
            var ck: i32 = 1
            var local_prev_lam: f64 = lmin
            var exit_const_loop: i32 = 0
            loop {
                let c_off0: i32 = ck << 1
                let c_off1: i32 = c_off0 | 1
                let clam: f64 = mem.load_f64(pairs + c_off0 as u32 as i64 as usize * 8)
                let cv: f64 = mem.load_f64(pairs + c_off1 as u32 as i64 as usize * 8)
                let lam_mono: bool = clam >= local_prev_lam
                if !(lam_mono && (cv == cv0)) {
                    exit_const_loop = 0
                    break
                }
                let ck1: i32 = ck + 1
                if !(ck1 < npairs) {
                    exit_const_loop = 1
                    break
                }
                ck = ck1
                local_prev_lam = clam
            }
            if exit_const_loop != 0 {
                let rgb_c: rec.Vec3f = linalg_shims.vec3_make(cv0, cv0, cv0)
                return rgb_c
            }
        }
    }
    var i: i32 = 0
    var sx: f64 = 0.0
    var sy: f64 = 0.0
    var sz: f64 = 0.0
    var sx1: f64 = 0.0
    var sy1: f64 = 0.0
    var sz1: f64 = 0.0
    loop {
        let v0: f64 = piecewise_linear_eval(pairs, nfloats, (i + 360) as f64)
        let i64_value: i64 = i as u32 as i64
        var v: f64 = 0.0
        if use_d65 {
            let iv: f64 = mem.load_f64(illum + i64_value as usize * 8)
            let vm: f64 = v0 * iv
            v = vm
        } else {
            v = v0
        }
        let cx: f64 = mem.load_f64(data.spec_cie_x() + i64_value as usize * 8)
        let cy: f64 = mem.load_f64(data.spec_cie_y() + i64_value as usize * 8)
        let cz: f64 = mem.load_f64(data.spec_cie_z() + i64_value as usize * 8)
        sx1 = sx + (v * cx)
        sy1 = sy + (v * cy)
        sz1 = sz + (v * cz)
        let i1: i32 = i + 1
        if !(i1 < 471) {
            break
        }
        i = i1
        sx = sx1
        sy = sy1
        sz = sz1
    }
    let den: f64 = if is_il && (sy1 > 0.0) { sy1 } else { 106.856895 }
    let X: f64 = sx1 / den
    let Y: f64 = sy1 / den
    let xyz: rec.Vec3f = linalg_shims.vec3_make(X, Y, sz1 / den)
    let rgb: rec.Vec3f = xyz_to_srgb_clamped(xyz)
    return rgb
}

pub fn spectrum_pairs_to_y(pairs: usize, nfloats: i32) -> f64 {
    let bad_p: bool = pairs == 0
    if bad_p || (nfloats < 2) {
        return 0.0
    }
    var i: i32 = 0
    var sy: f64 = 0.0
    var sy1: f64 = 0.0
    loop {
        let v: f64 = piecewise_linear_eval(pairs, nfloats, (i + 360) as f64)
        let cy: f64 = mem.load_f64(data.spec_cie_y() + i as u32 as i64 as usize * 8)
        sy1 = sy + (v * cy)
        let i1: i32 = i + 1
        if !(i1 < 471) {
            break
        }
        i = i1
        sy = sy1
    }
    return sy1 / 106.856895
}
