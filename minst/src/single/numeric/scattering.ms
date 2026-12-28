use abi.calls as ffi
use abi.codec
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use std.native as mem

pub fn sincos(x: f32) -> rec.F32F32Result {
    let sp: usize = mem.stack(4, 8)
    let cp: usize = mem.stack(4, 8)
    ffi.lml_sincosf(x, sp, cp)
    let s: f32 = mem.load_f32(sp)
    let c: f32 = mem.load_f32(cp)
    let a: rec.F32F32Result = rec.F32F32Result { a: s, b: 0.0 }
    let pair: rec.F32F32Result = vec.with_f32_f32_result_1(a, c)
    return pair
}

pub fn fast_sincosf(x: f32) -> rec.F32F32Result {
    let result: rec.F32F32Result = ffi.lml_sampling_sincosf(x)
    return result
}

pub fn reflect(wo: rec.Vec3f, n: rec.Vec3f) -> rec.Vec3f {
    let d: f32 = linalg_shims.shading_dot(wo, n)
    let d2: f32 = d + d
    let nwx: f32 = -wo.x
    let nwy: f32 = -wo.y
    let nwz: f32 = -wo.z
    let rx: f32 = (d2 * n.x) + nwx
    let ry: f32 = (d2 * n.y) + nwy
    let res: rec.Vec3f = linalg_shims.vec3_make(rx, ry, (d2 * n.z) + nwz)
    return res
}

pub fn refract(wi: rec.Vec3f, n_in: rec.Vec3f, eta_in: f32, out_etap: usize, out_wt: usize) -> i32 {
    let ci0: f32 = linalg_shims.dot_normal(wi, n_in)
    let lt0: bool = ci0 < 0.0 as f32
    let inv_e: f32 = 1.0 as f32 / eta_in
    let nci: f32 = -ci0
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n_in)
    let eta: f32 = if lt0 { inv_e } else { eta_in }
    let ci: f32 = if lt0 { nci } else { ci0 }
    let n: rec.Vec3f = if lt0 { nn } else { n_in }
    let s2i_c: f32 = float_bits.clampf(1.0 as f32 - (ci * ci), 0.0 as f32, 1.0 as f32)
    let s2t: f32 = s2i_c / (eta * eta)
    if s2t >= 1.0 as f32 {
        return 0
    }
    let ct: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - s2t)
    let neg_eta: f32 = -eta
    let tx: f32 = wi.x / neg_eta
    let ty: f32 = wi.y / neg_eta
    let tz: f32 = wi.z / neg_eta
    let nf: f32 = (ci / eta) - ct
    let wtx: f32 = (nf * n.x) + tx
    let wty: f32 = (nf * n.y) + ty
    let wt: rec.Vec3f = linalg_shims.vec3_make(wtx, wty, (nf * n.z) + tz)
    codec.write_vec3f(out_wt, wt)
    if out_etap == 0 {
        return 1
    }
    mem.store_f32(out_etap, eta)
    return 1
}

pub fn fresnel_dielectric(ci_in: f32, eta_in: f32) -> f32 {
    let ci0: f32 = float_bits.clampf(ci_in, -1.0 as f32, 1.0 as f32)
    let lt0: bool = ci0 < 0.0 as f32
    let inv_e: f32 = 1.0 as f32 / eta_in
    let nci: f32 = -ci0
    let eta: f32 = if lt0 { inv_e } else { eta_in }
    let ci: f32 = if lt0 { nci } else { ci0 }
    let s2i: f32 = 1.0 as f32 - (ci * ci)
    let s2t: f32 = s2i / (eta * eta)
    if s2t >= 1.0 as f32 {
        return 1.0 as f32
    }
    let ct: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - s2t)
    let eci: f32 = eta * ci
    let ect: f32 = eta * ct
    let rp_n: f32 = eci - ct
    let rp_d: f32 = eci + ct
    let rs_n: f32 = ci - ect
    let rs_d: f32 = ci + ect
    let parallel: f32 = rp_n / rp_d
    let perpendicular: f32 = rs_n / rs_d
    let rs2: f32 = perpendicular * perpendicular
    return ((parallel * parallel) + rs2) * 0.5 as f32
}

// v4 pstd::complex: divide the two complex numbers before taking the norm.
fn complex_ratio_norm(nr: f32, ni: f32, dr: f32, di: f32) -> f32 {
    let dr2: f32 = dr * dr
    let scale: f32 = 1.0 as f32 / (dr2 + (di * di))
    let rr: f32 = nr * dr
    let ii: f32 = ni * di
    let ir: f32 = ni * dr
    let ri: f32 = nr * di
    let real: f32 = rr + ii
    let imag: f32 = ir - ri
    let x: f32 = scale * real
    let y: f32 = scale * imag
    let x2: f32 = x * x
    return x2 + (y * y)
}

pub fn fresnel_complex(ci_in: f32, er: f32, ei: f32) -> f32 {
    let ci: f32 = float_bits.clampf(ci_in, 0.0 as f32, 1.0 as f32)
    let s2: f32 = 1.0 as f32 - (ci * ci)
    let rr: f32 = er * er
    let ii: f32 = ei * ei
    let ri: f32 = er * ei
    let re: f32 = rr - ii
    let im: f32 = ri + ri
    let rr2: f32 = re * re
    let scale: f32 = 1.0 as f32 / (rr2 + (im * im))
    let nr: f32 = s2 * re
    let ni: f32 = s2 * im
    let add: f32 = 0.0 as f32 * im
    let sub: f32 = 0.0 as f32 * re
    let numr: f32 = nr + add
    let numi: f32 = sub - ni
    let qr: f32 = scale * numr
    let qi: f32 = scale * numi
    let zr: f32 = 1.0 as f32 - qr
    let zi: f32 = 0.0 as f32 - qi
    let zr2: f32 = zr * zr
    let mag: f32 = ffi.sqrt_f32(zr2 + (zi * zi))
    let abs: f32 = ffi.fabs_f32(zr)
    let t1: f32 = ffi.sqrt_f32(0.5 as f32 * (mag + abs))
    let t2: f32 = (0.5 as f32 * zi) / t1
    let a: f32 = ffi.fabs_f32(t2)
    let b: f32 = ffi.copysign_f32(t1, zi)
    let pos: bool = zr >= 0.0 as f32
    let x: f32 = if pos { t1 } else { a }
    let y: f32 = if pos { t2 } else { b }
    let zero: bool = mag == 0.0 as f32
    let tr: f32 = if zero { 0.0 as f32 } else { x }
    let ti: f32 = if zero { 0.0 as f32 } else { y }
    let cr: f32 = er * ci
    let cis: f32 = ei * ci
    let pnr: f32 = cr - tr
    let pni: f32 = cis - ti
    let pdr: f32 = cr + tr
    let rp: f32 = complex_ratio_norm(pnr, pni, pdr, cis + ti)
    let ertr: f32 = er * tr
    let eiti: f32 = ei * ti
    let erti: f32 = er * ti
    let eitr: f32 = ei * tr
    let ectr: f32 = ertr - eiti
    let ecti: f32 = erti + eitr
    let snr: f32 = ci - ectr
    let sni: f32 = 0.0 as f32 - ecti
    let rs: f32 = complex_ratio_norm(snr, sni, ci + ectr, ecti)
    return 0.5 as f32 * (rp + rs)
}

// 4-wide SIMD complex_ratio_norm matching scalar @complex_ratio_norm bit-for-bit.
fn complex_ratio_norm4(nr: rec.F32x4, ni: rec.F32x4, dr: rec.F32x4, di: rec.F32x4) -> rec.F32x4 {
    let dr2: rec.F32x4 = vec.fmul_f32x4(dr, dr)
    let scale: rec.F32x4 = vec.fdiv_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, vec.fadd_f32x4(dr2, vec.fmul_f32x4(di, di)))
    let rr: rec.F32x4 = vec.fmul_f32x4(nr, dr)
    let ii: rec.F32x4 = vec.fmul_f32x4(ni, di)
    let ir: rec.F32x4 = vec.fmul_f32x4(ni, dr)
    let ri: rec.F32x4 = vec.fmul_f32x4(nr, di)
    let real: rec.F32x4 = vec.fadd_f32x4(rr, ii)
    let imag: rec.F32x4 = vec.fsub_f32x4(ir, ri)
    let x: rec.F32x4 = vec.fmul_f32x4(scale, real)
    let y: rec.F32x4 = vec.fmul_f32x4(scale, imag)
    let x2: rec.F32x4 = vec.fmul_f32x4(x, x)
    return vec.fadd_f32x4(x2, vec.fmul_f32x4(y, y))
}

pub fn fresnel_complex4(cos_i: f32, er: rec.F32x4, ei: rec.F32x4) -> rec.F32x4 {
    let ci_s: f32 = float_bits.clampf(cos_i, 0.0 as f32, 1.0 as f32)
    let s2_s: f32 = 1.0 as f32 - (ci_s * ci_s)
    let ci0: rec.F32x4 = rec.F32x4 { x: ci_s, y: 0.0, z: 0.0, w: 0.0 }
    let ci: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(ci0, rec.zero_f32x4())
    let s2_0: rec.F32x4 = rec.F32x4 { x: s2_s, y: 0.0, z: 0.0, w: 0.0 }
    let s2: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(s2_0, rec.zero_f32x4())
    let rr: rec.F32x4 = vec.fmul_f32x4(er, er)
    let ii: rec.F32x4 = vec.fmul_f32x4(ei, ei)
    let ri: rec.F32x4 = vec.fmul_f32x4(er, ei)
    let re: rec.F32x4 = vec.fsub_f32x4(rr, ii)
    let im: rec.F32x4 = vec.fadd_f32x4(ri, ri)
    let rr2: rec.F32x4 = vec.fmul_f32x4(re, re)
    let scale: rec.F32x4 = vec.fdiv_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, vec.fadd_f32x4(rr2, vec.fmul_f32x4(im, im)))
    let nr: rec.F32x4 = vec.fmul_f32x4(s2, re)
    let ni: rec.F32x4 = vec.fmul_f32x4(s2, im)
    let add: rec.F32x4 = vec.fmul_f32x4(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, im)
    let sub: rec.F32x4 = vec.fmul_f32x4(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, re)
    let numr: rec.F32x4 = vec.fadd_f32x4(nr, add)
    let numi: rec.F32x4 = vec.fsub_f32x4(sub, ni)
    let qr: rec.F32x4 = vec.fmul_f32x4(scale, numr)
    let qi: rec.F32x4 = vec.fmul_f32x4(scale, numi)
    let zr: rec.F32x4 = vec.fsub_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, qr)
    let zi: rec.F32x4 = vec.fsub_f32x4(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, qi)
    let zr2: rec.F32x4 = vec.fmul_f32x4(zr, zr)
    let mag: rec.F32x4 = ffi.sqrt_v4f32(vec.fadd_f32x4(zr2, vec.fmul_f32x4(zi, zi)))
    let abs: rec.F32x4 = ffi.fabs_v4f32(zr)
    let half: rec.F32x4 = vec.fmul_f32x4(rec.F32x4 { x: 0.5 as f32, y: 0.5 as f32, z: 0.5 as f32, w: 0.5 as f32 }, vec.fadd_f32x4(mag, abs))
    let t1: rec.F32x4 = ffi.sqrt_v4f32(half)
    let num: rec.F32x4 = vec.fmul_f32x4(rec.F32x4 { x: 0.5 as f32, y: 0.5 as f32, z: 0.5 as f32, w: 0.5 as f32 }, zi)
    let t2: rec.F32x4 = vec.fdiv_f32x4(num, t1)
    let a: rec.F32x4 = ffi.fabs_v4f32(t2)
    let b: rec.F32x4 = ffi.copysign_v4f32(t1, zi)
    let pos: rec.Flagx4 = vec.oge_f32x4_to_flagx4(zr, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let x: rec.F32x4 = vec.select_f32x4(pos, t1, a)
    let y: rec.F32x4 = vec.select_f32x4(pos, t2, b)
    let zero: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(mag, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let tr: rec.F32x4 = vec.select_f32x4(zero, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, x)
    let ti: rec.F32x4 = vec.select_f32x4(zero, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, y)
    let cr: rec.F32x4 = vec.fmul_f32x4(er, ci)
    let cis: rec.F32x4 = vec.fmul_f32x4(ei, ci)
    let pnr: rec.F32x4 = vec.fsub_f32x4(cr, tr)
    let pni: rec.F32x4 = vec.fsub_f32x4(cis, ti)
    let pdr: rec.F32x4 = vec.fadd_f32x4(cr, tr)
    let rp: rec.F32x4 = complex_ratio_norm4(pnr, pni, pdr, vec.fadd_f32x4(cis, ti))
    let ertr: rec.F32x4 = vec.fmul_f32x4(er, tr)
    let eiti: rec.F32x4 = vec.fmul_f32x4(ei, ti)
    let erti: rec.F32x4 = vec.fmul_f32x4(er, ti)
    let eitr: rec.F32x4 = vec.fmul_f32x4(ei, tr)
    let ectr: rec.F32x4 = vec.fsub_f32x4(ertr, eiti)
    let ecti: rec.F32x4 = vec.fadd_f32x4(erti, eitr)
    let snr: rec.F32x4 = vec.fsub_f32x4(ci, ectr)
    let sni: rec.F32x4 = vec.fsub_f32x4(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, ecti)
    let rs: rec.F32x4 = complex_ratio_norm4(snr, sni, vec.fadd_f32x4(ci, ectr), ecti)
    let r: rec.F32x4 = vec.fmul_f32x4(rec.F32x4 { x: 0.5 as f32, y: 0.5 as f32, z: 0.5 as f32, w: 0.5 as f32 }, vec.fadd_f32x4(rp, rs))
    return r
}

pub fn tr_roughness_to_alpha(r: f32) -> f32 {
    let res: f32 = ffi.lml_safe_sqrtf(r)
    return res
}

// TrowbridgeReitzDistribution::Regularize() (v4/src/pbrt/util/scattering.h:199-205)
pub fn tr_regularize(tr: rec.TrowbridgeReitz) -> rec.TrowbridgeReitz {
    let ax: f32 = tr.alpha_x
    let ay: f32 = tr.alpha_y
    let lx: bool = ax < 0.3 as f32
    let axc: f32 = float_bits.clampf(ax * 2.0 as f32, 0.1 as f32, 0.3 as f32)
    let ax_r: f32 = if lx { axc } else { ax }
    let ly: bool = ay < 0.3 as f32
    let ayc: f32 = float_bits.clampf(ay * 2.0 as f32, 0.1 as f32, 0.3 as f32)
    let ay_r: f32 = if ly { ayc } else { ay }
    let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: ax_r, alpha_y: 0.0 }
    let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, ay_r)
    return t1
}

// Keep v4's polar angles. In FP32 a normalized vector may have z == 1
// and nonzero x or y. Replacing 1 - z*z with x*x + y*y changes the lobe.
fn tr_angles(w: rec.Vec3f, cos2: f32) -> rec.F32F32F32Result {
    let sin2: f32 = ffi.maxnum_f32(0.0 as f32, 1.0 as f32 - cos2)
    let tan2: f32 = sin2 / cos2
    let sin: f32 = ffi.sqrt_f32(sin2)
    let pole: bool = sin == 0.0 as f32
    let den: f32 = if pole { 1.0 as f32 } else { sin }
    let cx: f32 = w.x / den
    let sy: f32 = w.y / den
    let c: f32 = float_bits.clampf(cx, -1.0 as f32, 1.0 as f32)
    let p: f32 = float_bits.clampf(sy, -1.0 as f32, 1.0 as f32)
    let cos_phi: f32 = if pole { 1.0 as f32 } else { c }
    let sin_phi: f32 = if pole { 0.0 as f32 } else { p }
    let a: rec.F32F32F32Result = rec.F32F32F32Result { a: tan2, b: 0.0, c: 0.0 }
    let b: rec.F32F32F32Result = vec.with_f32_f32_f32_result_1(a, cos_phi)
    let r: rec.F32F32F32Result = vec.with_f32_f32_f32_result_2(b, sin_phi)
    return r
}

pub fn tr_d(tr: rec.TrowbridgeReitz, wm: rec.Vec3f) -> f32 {
    let ax: f32 = tr.alpha_x
    let ay: f32 = tr.alpha_y
    let wz: f32 = wm.z
    let c2: f32 = wz * wz
    let c4: f32 = c2 * c2
    let grazing: bool = c4 < 1e-16 as f32
    let bad_ax: bool = !(ax > 0.0 as f32)
    if grazing || (bad_ax || !(ay > 0.0 as f32)) {
        return 0.0 as f32
    }
    let a: rec.F32F32F32Result = tr_angles(wm, c2)
    let x: f32 = a.b / ax
    let y: f32 = a.c / ay
    let x2: f32 = x * x
    let t: f32 = (a.a * ((y * y) + x2)) + 1.0 as f32
    let t2: f32 = t * t
    return 1.0 as f32 / ((((3.1415927 as f32 * ax) * ay) * c4) * t2)
}

pub fn tr_lambda(tr: rec.TrowbridgeReitz, w: rec.Vec3f) -> f32 {
    let wz: f32 = w.z
    let a: rec.F32F32F32Result = tr_angles(w, wz * wz)
    let tan2: f32 = a.a
    if tan2 == mem.f32_from_bits(0x7f800000) {
        return 0.0 as f32
    }
    let x: f32 = a.b * tr.alpha_x
    let y: f32 = a.c * tr.alpha_y
    let x2: f32 = x * x
    let sq: f32 = ffi.sqrt_f32((((y * y) + x2) * tan2) + 1.0 as f32)
    return (sq - 1.0 as f32) * 0.5 as f32
}

fn tr_g1(tr: rec.TrowbridgeReitz, w: rec.Vec3f) -> f32 {
    let lam: f32 = tr_lambda(tr, w)
    return 1.0 as f32 / (1.0 as f32 + lam)
}

pub fn tr_g(tr: rec.TrowbridgeReitz, wo: rec.Vec3f, wi: rec.Vec3f) -> f32 {
    let lo: f32 = tr_lambda(tr, wo)
    let li: f32 = tr_lambda(tr, wi)
    return 1.0 as f32 / ((1.0 as f32 + lo) + li)
}

pub fn tr_d_wm(tr: rec.TrowbridgeReitz, w: rec.Vec3f, wm: rec.Vec3f) -> f32 {
    let awz: f32 = ffi.fabs_f32(w.z)
    if !(awz > 0.0 as f32) {
        return 0.0 as f32
    }
    let g1: f32 = tr_g1(tr, w)
    let d: f32 = tr_d(tr, wm)
    let dot: f32 = linalg_shims.shading_dot(w, wm)
    let adot: f32 = ffi.fabs_f32(dot)
    return ((g1 / awz) * d) * adot
}

pub fn tr_sample_wm(tr: rec.TrowbridgeReitz, w: rec.Vec3f, u: rec.Vec2f) -> rec.Vec3f {
    let ax: f32 = tr.alpha_x
    let ay: f32 = tr.alpha_y
    let hx: f32 = ax * w.x
    let wh_raw: rec.Vec3f = linalg_shims.vec3_make(hx, ay * w.y, w.z)
    let wh0: rec.Vec3f = linalg_shims.shading_normalize(wh_raw)
    let negz: bool = wh0.z < 0.0 as f32
    let nwh0: rec.Vec3f = linalg_shims.vec3_neg(wh0)
    let wh: rec.Vec3f = if negz { nwh0 } else { wh0 }
    let whz: f32 = wh.z
    var t1: rec.Vec3f = rec.zero_vec3f()
    if whz < 0.99999 as f32 {
        let t: rec.Vec3f = linalg_shims.vec3_cross(rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, wh)
        let unit: rec.Vec3f = linalg_shims.shading_normalize(t)
        t1 = unit
    } else {
        t1 = rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }
    }
    let t2: rec.Vec3f = linalg_shims.vec3_cross(wh, t1)
    let p: rec.Vec2f = sampling.sample_uniform_disk_polar(u)
    let px: f32 = p.x
    let px2: f32 = px * px
    let h: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - px2)
    let a: f32 = (1.0 as f32 + whz) * 0.5 as f32
    let b: f32 = 1.0 as f32 - a
    let apy0: f32 = a * p.y
    let py: f32 = (b * h) + apy0
    let pz: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - ((py * py) + px2))
    let pt1x: f32 = px * t1.x
    let pt1y: f32 = px * t1.y
    let pt1z: f32 = px * t1.z
    let nhx0: f32 = (py * t2.x) + pt1x
    let nhy0: f32 = (py * t2.y) + pt1y
    let nhz0: f32 = (py * t2.z) + pt1z
    let nhx: f32 = (pz * wh.x) + nhx0
    let nhy: f32 = (pz * wh.y) + nhy0
    let nhz: f32 = (pz * whz) + nhz0
    let fx: f32 = ax * nhx
    let fy: f32 = ay * nhy
    let fz: f32 = float_bits.clampf(nhz, 1e-6 as f32, mem.f32_from_bits(0x7f800000))
    let fy2: f32 = fy * fy
    let xy2: f32 = (fx * fx) + fy2
    let len_value: f32 = ffi.sqrt_f32(xy2 + (fz * fz))
    let rx: f32 = fx / len_value
    let ry: f32 = fy / len_value
    let res: rec.Vec3f = linalg_shims.vec3_make(rx, ry, fz / len_value)
    return res
}

fn hg_one_minus_square(g: f32) -> f32 {
    return 1.0 as f32 - (g * g)
}

pub fn hg_p(cos_theta: f32, g_in: f32) -> f32 {
    let g0: f32 = if (g_in != g_in || g_in != g_in) { 0.0 as f32 } else { g_in }
    let g: f32 = float_bits.clampf(g0, -0.99 as f32, 0.99 as f32)
    let num: f32 = hg_one_minus_square(g)
    let n: f32 = 0.07957747 as f32 * num
    let one_plus: f32 = 1.0 as f32 + (g * g)
    let d: f32 = one_plus + ((2.0 as f32 * g) * cos_theta)
    let sq: f32 = ffi.lml_safe_sqrtf(d)
    return n / (d * sq)
}

pub fn hg_sample(wo: rec.Vec3f, g_in: f32, u: rec.Vec2f, out_wi: usize) -> f32 {
    let g0: f32 = if (g_in != g_in || g_in != g_in) { 0.0 as f32 } else { g_in }
    let g: f32 = float_bits.clampf(g0, -0.99 as f32, 0.99 as f32)
    let u1: f32 = u.y
    let u0: f32 = float_bits.clampf(u.x, 0.0 as f32, 1.0 as f32)
    let ag: f32 = ffi.fabs_f32(g)
    var ct_raw: f32 = 0.0
    if ag < 0.001 as f32 {
        let ct_i: f32 = 1.0 as f32 - (2.0 as f32 * u0)
        ct_raw = ct_i
    } else {
        let omg2: f32 = hg_one_minus_square(g)
        let twog: f32 = 2.0 as f32 * g
        let one_plus_g: f32 = 1.0 as f32 + g
        let sqt: f32 = omg2 / (one_plus_g + (-twog * u0))
        let nsqt: f32 = -sqt
        let one_plus_g2: f32 = 1.0 as f32 + (g * g)
        let num: f32 = one_plus_g2 + (nsqt * sqt)
        let ct_a: f32 = (-1.0 as f32 / twog) * num
        ct_raw = ct_a
    }
    let pdf: f32 = hg_p(ct_raw, g)
    let ct: f32 = float_bits.clampf(ct_raw, -1.0 as f32, 1.0 as f32)
    let st: f32 = ffi.lml_safe_sqrtf(1.0 as f32 + (-ct_raw * ct_raw))
    let sincos_2: rec.F32F32Result = ffi.lml_sampling_sincosf(6.2831855 as f32 * u1)
    let lx: f32 = st * sincos_2.b
    let ly: f32 = st * sincos_2.a
    let x: f32 = wo.x
    let y: f32 = wo.y
    let z: f32 = wo.z
    let sign: f32 = ffi.copysign_f32(1.0 as f32, z)
    let a: f32 = -1.0 as f32 / (sign + z)
    let b: f32 = (x * y) * a
    let sx: f32 = sign * x
    let sxx: f32 = sx * x
    let y2: f32 = y * y
    let xx: f32 = 1.0 as f32 + (sxx * a)
    let yy: f32 = sign + (y2 * a)
    let sb: f32 = sign * b
    let nsx: f32 = -sx
    let ny: f32 = -y
    let tx: f32 = lx * xx
    let ty: f32 = lx * sb
    let tz: f32 = lx * nsx
    let bx: f32 = tx + (ly * b)
    let by: f32 = ty + (ly * yy)
    let bz: f32 = tz + (ly * ny)
    let zx: f32 = ct * x
    let zy: f32 = ct * y
    let zz: f32 = ct * z
    let rx: f32 = bx + zx
    let ry: f32 = by + zy
    let wi: rec.Vec3f = linalg_shims.vec3_make(rx, ry, bz + zz)
    codec.write_vec3f(out_wi, wi)
    return pdf
}
