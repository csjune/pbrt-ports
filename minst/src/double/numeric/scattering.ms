use abi.calls as ffi
use abi.codec
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use std.native as mem

pub fn sincos(x: f64) -> rec.F64F64Result {
    let sp: usize = mem.stack(8, 8)
    let cp: usize = mem.stack(8, 8)
    ffi.lml_sincos(x, sp, cp)
    let s: f64 = mem.load_f64(sp)
    let c: f64 = mem.load_f64(cp)
    let a: rec.F64F64Result = rec.F64F64Result { a: s, b: 0.0 }
    let pair: rec.F64F64Result = vec.with_f64_f64_result_1(a, c)
    return pair
}

pub fn fast_sincosf(x: f64) -> rec.F64F64Result {
    let result: rec.F64F64Result = ffi.lml_sampling_sincos_f64(x)
    return result
}

pub fn reflect(wo: rec.Vec3f, n: rec.Vec3f) -> rec.Vec3f {
    let d: f64 = linalg_shims.shading_dot(wo, n)
    let d2: f64 = d + d
    let nwx: f64 = -wo.x
    let nwy: f64 = -wo.y
    let nwz: f64 = -wo.z
    let rx: f64 = (d2 * n.x) + nwx
    let ry: f64 = (d2 * n.y) + nwy
    let res: rec.Vec3f = linalg_shims.vec3_make(rx, ry, (d2 * n.z) + nwz)
    return res
}

pub fn refract(wi: rec.Vec3f, n_in: rec.Vec3f, eta_in: f64, out_etap: usize, out_wt: usize) -> i32 {
    let ci0: f64 = linalg_shims.dot_normal(wi, n_in)
    let lt0: bool = ci0 < 0.0
    let inv_e: f64 = 1.0 / eta_in
    let nci: f64 = -ci0
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n_in)
    let eta: f64 = if lt0 { inv_e } else { eta_in }
    let ci: f64 = if lt0 { nci } else { ci0 }
    let n: rec.Vec3f = if lt0 { nn } else { n_in }
    let s2i_c: f64 = float_bits.clampf(1.0 - (ci * ci), 0.0, 1.0)
    let s2t: f64 = s2i_c / (eta * eta)
    if s2t >= 1.0 {
        return 0
    }
    let ct: f64 = ffi.lml_safe_sqrt_f64(1.0 - s2t)
    let neg_eta: f64 = -eta
    let tx: f64 = wi.x / neg_eta
    let ty: f64 = wi.y / neg_eta
    let tz: f64 = wi.z / neg_eta
    let nf: f64 = (ci / eta) - ct
    let wtx: f64 = (nf * n.x) + tx
    let wty: f64 = (nf * n.y) + ty
    let wt: rec.Vec3f = linalg_shims.vec3_make(wtx, wty, (nf * n.z) + tz)
    codec.write_vec3f(out_wt, wt)
    if out_etap == 0 {
        return 1
    }
    mem.store_f64(out_etap, eta)
    return 1
}

pub fn fresnel_dielectric(ci_in: f64, eta_in: f64) -> f64 {
    let ci0: f64 = float_bits.clampf(ci_in, -1.0, 1.0)
    let lt0: bool = ci0 < 0.0
    let inv_e: f64 = 1.0 / eta_in
    let nci: f64 = -ci0
    let eta: f64 = if lt0 { inv_e } else { eta_in }
    let ci: f64 = if lt0 { nci } else { ci0 }
    let s2i: f64 = 1.0 - (ci * ci)
    let s2t: f64 = s2i / (eta * eta)
    if s2t >= 1.0 {
        return 1.0
    }
    let ct: f64 = ffi.lml_safe_sqrt_f64(1.0 - s2t)
    let eci: f64 = eta * ci
    let ect: f64 = eta * ct
    let rp_n: f64 = eci - ct
    let rp_d: f64 = eci + ct
    let rs_n: f64 = ci - ect
    let rs_d: f64 = ci + ect
    let parallel: f64 = rp_n / rp_d
    let perpendicular: f64 = rs_n / rs_d
    let rs2: f64 = perpendicular * perpendicular
    return ((parallel * parallel) + rs2) * 0.5
}

// v4 pstd::complex: divide the two complex numbers before taking the norm.
fn complex_ratio_norm(nr: f64, ni: f64, dr: f64, di: f64) -> f64 {
    let dr2: f64 = dr * dr
    let scale: f64 = 1.0 / (dr2 + (di * di))
    let rr: f64 = nr * dr
    let ii: f64 = ni * di
    let ir: f64 = ni * dr
    let ri: f64 = nr * di
    let real: f64 = rr + ii
    let imag: f64 = ir - ri
    let x: f64 = scale * real
    let y: f64 = scale * imag
    let x2: f64 = x * x
    return x2 + (y * y)
}

pub fn fresnel_complex(ci_in: f64, er: f64, ei: f64) -> f64 {
    let ci: f64 = float_bits.clampf(ci_in, 0.0, 1.0)
    let s2: f64 = 1.0 - (ci * ci)
    let rr: f64 = er * er
    let ii: f64 = ei * ei
    let ri: f64 = er * ei
    let re: f64 = rr - ii
    let im: f64 = ri + ri
    let rr2: f64 = re * re
    let scale: f64 = 1.0 / (rr2 + (im * im))
    let nr: f64 = s2 * re
    let ni: f64 = s2 * im
    let add: f64 = 0.0 * im
    let sub: f64 = 0.0 * re
    let numr: f64 = nr + add
    let numi: f64 = sub - ni
    let qr: f64 = scale * numr
    let qi: f64 = scale * numi
    let zr: f64 = 1.0 - qr
    let zi: f64 = 0.0 - qi
    let zr2: f64 = zr * zr
    let mag: f64 = ffi.sqrt_f64(zr2 + (zi * zi))
    let abs: f64 = ffi.fabs_f64(zr)
    let t1: f64 = ffi.sqrt_f64(0.5 * (mag + abs))
    let t2: f64 = (0.5 * zi) / t1
    let a: f64 = ffi.fabs_f64(t2)
    let b: f64 = ffi.copysign_f64(t1, zi)
    let pos: bool = zr >= 0.0
    let x: f64 = if pos { t1 } else { a }
    let y: f64 = if pos { t2 } else { b }
    let zero: bool = mag == 0.0
    let tr: f64 = if zero { 0.0 } else { x }
    let ti: f64 = if zero { 0.0 } else { y }
    let cr: f64 = er * ci
    let cis: f64 = ei * ci
    let pnr: f64 = cr - tr
    let pni: f64 = cis - ti
    let pdr: f64 = cr + tr
    let rp: f64 = complex_ratio_norm(pnr, pni, pdr, cis + ti)
    let ertr: f64 = er * tr
    let eiti: f64 = ei * ti
    let erti: f64 = er * ti
    let eitr: f64 = ei * tr
    let ectr: f64 = ertr - eiti
    let ecti: f64 = erti + eitr
    let snr: f64 = ci - ectr
    let sni: f64 = 0.0 - ecti
    let rs: f64 = complex_ratio_norm(snr, sni, ci + ectr, ecti)
    return 0.5 * (rp + rs)
}

// 4-wide SIMD complex_ratio_norm matching scalar @complex_ratio_norm bit-for-bit.
fn complex_ratio_norm4(nr: rec.F64x4, ni: rec.F64x4, dr: rec.F64x4, di: rec.F64x4) -> rec.F64x4 {
    let dr2: rec.F64x4 = vec.fmul_f64x4(dr, dr)
    let scale: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, vec.fadd_f64x4(dr2, vec.fmul_f64x4(di, di)))
    let rr: rec.F64x4 = vec.fmul_f64x4(nr, dr)
    let ii: rec.F64x4 = vec.fmul_f64x4(ni, di)
    let ir: rec.F64x4 = vec.fmul_f64x4(ni, dr)
    let ri: rec.F64x4 = vec.fmul_f64x4(nr, di)
    let real: rec.F64x4 = vec.fadd_f64x4(rr, ii)
    let imag: rec.F64x4 = vec.fsub_f64x4(ir, ri)
    let x: rec.F64x4 = vec.fmul_f64x4(scale, real)
    let y: rec.F64x4 = vec.fmul_f64x4(scale, imag)
    let x2: rec.F64x4 = vec.fmul_f64x4(x, x)
    return vec.fadd_f64x4(x2, vec.fmul_f64x4(y, y))
}

pub fn fresnel_complex4(cos_i: f64, er: rec.F64x4, ei: rec.F64x4) -> rec.F64x4 {
    let ci_s: f64 = float_bits.clampf(cos_i, 0.0, 1.0)
    let s2_s: f64 = 1.0 - (ci_s * ci_s)
    let ci0: rec.F64x4 = rec.F64x4 { x: ci_s, y: 0.0, z: 0.0, w: 0.0 }
    let ci: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(ci0, rec.zero_f64x4())
    let s2_0: rec.F64x4 = rec.F64x4 { x: s2_s, y: 0.0, z: 0.0, w: 0.0 }
    let s2: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(s2_0, rec.zero_f64x4())
    let rr: rec.F64x4 = vec.fmul_f64x4(er, er)
    let ii: rec.F64x4 = vec.fmul_f64x4(ei, ei)
    let ri: rec.F64x4 = vec.fmul_f64x4(er, ei)
    let re: rec.F64x4 = vec.fsub_f64x4(rr, ii)
    let im: rec.F64x4 = vec.fadd_f64x4(ri, ri)
    let rr2: rec.F64x4 = vec.fmul_f64x4(re, re)
    let scale: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, vec.fadd_f64x4(rr2, vec.fmul_f64x4(im, im)))
    let nr: rec.F64x4 = vec.fmul_f64x4(s2, re)
    let ni: rec.F64x4 = vec.fmul_f64x4(s2, im)
    let add: rec.F64x4 = vec.fmul_f64x4(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, im)
    let sub: rec.F64x4 = vec.fmul_f64x4(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, re)
    let numr: rec.F64x4 = vec.fadd_f64x4(nr, add)
    let numi: rec.F64x4 = vec.fsub_f64x4(sub, ni)
    let qr: rec.F64x4 = vec.fmul_f64x4(scale, numr)
    let qi: rec.F64x4 = vec.fmul_f64x4(scale, numi)
    let zr: rec.F64x4 = vec.fsub_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, qr)
    let zi: rec.F64x4 = vec.fsub_f64x4(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, qi)
    let zr2: rec.F64x4 = vec.fmul_f64x4(zr, zr)
    let mag: rec.F64x4 = ffi.sqrt_v4f64(vec.fadd_f64x4(zr2, vec.fmul_f64x4(zi, zi)))
    let abs: rec.F64x4 = ffi.fabs_v4f64(zr)
    let half: rec.F64x4 = vec.fmul_f64x4(rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 }, vec.fadd_f64x4(mag, abs))
    let t1: rec.F64x4 = ffi.sqrt_v4f64(half)
    let t2: rec.F64x4 = vec.fdiv_f64x4(vec.fmul_f64x4(rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 }, zi), t1)
    let a: rec.F64x4 = ffi.fabs_v4f64(t2)
    let b: rec.F64x4 = ffi.copysign_v4f64(t1, zi)
    let pos: rec.Flagx4 = vec.oge_f64x4_to_flagx4(zr, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let x: rec.F64x4 = vec.select_f64x4(pos, t1, a)
    let y: rec.F64x4 = vec.select_f64x4(pos, t2, b)
    let zero: rec.Flagx4 = vec.oeq_f64x4_to_flagx4(mag, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let tr: rec.F64x4 = vec.select_f64x4(zero, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, x)
    let ti: rec.F64x4 = vec.select_f64x4(zero, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, y)
    let cr: rec.F64x4 = vec.fmul_f64x4(er, ci)
    let cis: rec.F64x4 = vec.fmul_f64x4(ei, ci)
    let pnr: rec.F64x4 = vec.fsub_f64x4(cr, tr)
    let pni: rec.F64x4 = vec.fsub_f64x4(cis, ti)
    let pdr: rec.F64x4 = vec.fadd_f64x4(cr, tr)
    let rp: rec.F64x4 = complex_ratio_norm4(pnr, pni, pdr, vec.fadd_f64x4(cis, ti))
    let ertr: rec.F64x4 = vec.fmul_f64x4(er, tr)
    let eiti: rec.F64x4 = vec.fmul_f64x4(ei, ti)
    let erti: rec.F64x4 = vec.fmul_f64x4(er, ti)
    let eitr: rec.F64x4 = vec.fmul_f64x4(ei, tr)
    let ectr: rec.F64x4 = vec.fsub_f64x4(ertr, eiti)
    let ecti: rec.F64x4 = vec.fadd_f64x4(erti, eitr)
    let snr: rec.F64x4 = vec.fsub_f64x4(ci, ectr)
    let sni: rec.F64x4 = vec.fsub_f64x4(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, ecti)
    let rs: rec.F64x4 = complex_ratio_norm4(snr, sni, vec.fadd_f64x4(ci, ectr), ecti)
    let r: rec.F64x4 = vec.fmul_f64x4(rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 }, vec.fadd_f64x4(rp, rs))
    return r
}

pub fn tr_roughness_to_alpha(r: f64) -> f64 {
    let res: f64 = ffi.lml_safe_sqrt_f64(r)
    return res
}

// TrowbridgeReitzDistribution::Regularize() (v4/src/pbrt/util/scattering.h:199-205)
pub fn tr_regularize(tr: rec.TrowbridgeReitz) -> rec.TrowbridgeReitz {
    let ax: f64 = tr.alpha_x
    let ay: f64 = tr.alpha_y
    let lx: bool = ax < 0.3
    let axc: f64 = float_bits.clampf(ax * 2.0, 0.1, 0.3)
    let ax_r: f64 = if lx { axc } else { ax }
    let ly: bool = ay < 0.3
    let ayc: f64 = float_bits.clampf(ay * 2.0, 0.1, 0.3)
    let ay_r: f64 = if ly { ayc } else { ay }
    let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: ax_r, alpha_y: 0.0 }
    let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, ay_r)
    return t1
}

// Keep v4's polar angles. In FP32 a normalized vector may have z == 1
// and nonzero x or y. Replacing 1 - z*z with x*x + y*y changes the lobe.
fn tr_angles(w: rec.Vec3f, cos2: f64) -> rec.F64F64F64Result {
    let sin2: f64 = ffi.maxnum_f64(0.0, 1.0 - cos2)
    let tan2: f64 = sin2 / cos2
    let sin: f64 = ffi.sqrt_f64(sin2)
    let pole: bool = sin == 0.0
    let den: f64 = if pole { 1.0 } else { sin }
    let cx: f64 = w.x / den
    let sy: f64 = w.y / den
    let c: f64 = float_bits.clampf(cx, -1.0, 1.0)
    let p: f64 = float_bits.clampf(sy, -1.0, 1.0)
    let cos_phi: f64 = if pole { 1.0 } else { c }
    let sin_phi: f64 = if pole { 0.0 } else { p }
    let a: rec.F64F64F64Result = rec.F64F64F64Result { a: tan2, b: 0.0, c: 0.0 }
    let b: rec.F64F64F64Result = vec.with_f64_f64_f64_result_1(a, cos_phi)
    let r: rec.F64F64F64Result = vec.with_f64_f64_f64_result_2(b, sin_phi)
    return r
}

pub fn tr_d(tr: rec.TrowbridgeReitz, wm: rec.Vec3f) -> f64 {
    let ax: f64 = tr.alpha_x
    let ay: f64 = tr.alpha_y
    let wz: f64 = wm.z
    let c2: f64 = wz * wz
    let c4: f64 = c2 * c2
    let grazing: bool = c4 < 1e-16
    let bad_ax: bool = !(ax > 0.0)
    if grazing || (bad_ax || !(ay > 0.0)) {
        return 0.0
    }
    let a: rec.F64F64F64Result = tr_angles(wm, c2)
    let x: f64 = a.b / ax
    let y: f64 = a.c / ay
    let x2: f64 = x * x
    let t: f64 = (a.a * ((y * y) + x2)) + 1.0
    let t2: f64 = t * t
    return 1.0 / ((((3.141592653589793 * ax) * ay) * c4) * t2)
}

pub fn tr_lambda(tr: rec.TrowbridgeReitz, w: rec.Vec3f) -> f64 {
    let wz: f64 = w.z
    let a: rec.F64F64F64Result = tr_angles(w, wz * wz)
    let tan2: f64 = a.a
    if tan2 == mem.f64_from_bits(0x7ff0000000000000) {
        return 0.0
    }
    let x: f64 = a.b * tr.alpha_x
    let y: f64 = a.c * tr.alpha_y
    let x2: f64 = x * x
    let sq: f64 = ffi.sqrt_f64((((y * y) + x2) * tan2) + 1.0)
    return (sq - 1.0) * 0.5
}

fn tr_g1(tr: rec.TrowbridgeReitz, w: rec.Vec3f) -> f64 {
    let lam: f64 = tr_lambda(tr, w)
    return 1.0 / (1.0 + lam)
}

pub fn tr_g(tr: rec.TrowbridgeReitz, wo: rec.Vec3f, wi: rec.Vec3f) -> f64 {
    let lo: f64 = tr_lambda(tr, wo)
    let li: f64 = tr_lambda(tr, wi)
    return 1.0 / ((1.0 + lo) + li)
}

pub fn tr_d_wm(tr: rec.TrowbridgeReitz, w: rec.Vec3f, wm: rec.Vec3f) -> f64 {
    let awz: f64 = ffi.fabs_f64(w.z)
    if !(awz > 0.0) {
        return 0.0
    }
    let g1: f64 = tr_g1(tr, w)
    let d: f64 = tr_d(tr, wm)
    let dot: f64 = linalg_shims.shading_dot(w, wm)
    let adot: f64 = ffi.fabs_f64(dot)
    return ((g1 / awz) * d) * adot
}

pub fn tr_sample_wm(tr: rec.TrowbridgeReitz, w: rec.Vec3f, u: rec.Vec2f) -> rec.Vec3f {
    let ax: f64 = tr.alpha_x
    let ay: f64 = tr.alpha_y
    let hx: f64 = ax * w.x
    let wh_raw: rec.Vec3f = linalg_shims.vec3_make(hx, ay * w.y, w.z)
    let wh0: rec.Vec3f = linalg_shims.shading_normalize(wh_raw)
    let negz: bool = wh0.z < 0.0
    let nwh0: rec.Vec3f = linalg_shims.vec3_neg(wh0)
    let wh: rec.Vec3f = if negz { nwh0 } else { wh0 }
    let whz: f64 = wh.z
    var t1: rec.Vec3f = rec.zero_vec3f()
    if whz < 0.99999 {
        let t: rec.Vec3f = linalg_shims.vec3_cross(rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, wh)
        let unit: rec.Vec3f = linalg_shims.shading_normalize(t)
        t1 = unit
    } else {
        t1 = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    }
    let t2: rec.Vec3f = linalg_shims.vec3_cross(wh, t1)
    let p: rec.Vec2f = sampling.sample_uniform_disk_polar(u)
    let px: f64 = p.x
    let px2: f64 = px * px
    let h: f64 = ffi.lml_safe_sqrt_f64(1.0 - px2)
    let a: f64 = (1.0 + whz) * 0.5
    let b: f64 = 1.0 - a
    let apy0: f64 = a * p.y
    let py: f64 = (b * h) + apy0
    let pz: f64 = ffi.lml_safe_sqrt_f64(1.0 - ((py * py) + px2))
    let pt1x: f64 = px * t1.x
    let pt1y: f64 = px * t1.y
    let pt1z: f64 = px * t1.z
    let nhx0: f64 = (py * t2.x) + pt1x
    let nhy0: f64 = (py * t2.y) + pt1y
    let nhz0: f64 = (py * t2.z) + pt1z
    let nhx: f64 = (pz * wh.x) + nhx0
    let nhy: f64 = (pz * wh.y) + nhy0
    let nhz: f64 = (pz * whz) + nhz0
    let fx: f64 = ax * nhx
    let fy: f64 = ay * nhy
    let fz: f64 = float_bits.clampf(nhz, 1e-6, mem.f64_from_bits(0x7ff0000000000000))
    let fy2: f64 = fy * fy
    let xy2: f64 = (fx * fx) + fy2
    let len_value: f64 = ffi.sqrt_f64(xy2 + (fz * fz))
    let rx: f64 = fx / len_value
    let ry: f64 = fy / len_value
    let res: rec.Vec3f = linalg_shims.vec3_make(rx, ry, fz / len_value)
    return res
}

fn hg_one_minus_square(g: f64) -> f64 {
    return 1.0 - (g * g)
}

pub fn hg_p(cos_theta: f64, g_in: f64) -> f64 {
    let g0: f64 = if (g_in != g_in || g_in != g_in) { 0.0 } else { g_in }
    let g: f64 = float_bits.clampf(g0, -0.99, 0.99)
    let num: f64 = hg_one_minus_square(g)
    let n: f64 = 0.07957747154594767 * num
    let one_plus: f64 = 1.0 + (g * g)
    let d: f64 = one_plus + ((2.0 * g) * cos_theta)
    let sq: f64 = ffi.lml_safe_sqrt_f64(d)
    return n / (d * sq)
}

pub fn hg_sample(wo: rec.Vec3f, g_in: f64, u: rec.Vec2f, out_wi: usize) -> f64 {
    let g0: f64 = if (g_in != g_in || g_in != g_in) { 0.0 } else { g_in }
    let g: f64 = float_bits.clampf(g0, -0.99, 0.99)
    let u1: f64 = u.y
    let u0: f64 = float_bits.clampf(u.x, 0.0, 1.0)
    let ag: f64 = ffi.fabs_f64(g)
    var ct_raw: f64 = 0.0
    if ag < 0.0010000000474974513 {
        let ct_i: f64 = 1.0 - (2.0 * u0)
        ct_raw = ct_i
    } else {
        let omg2: f64 = hg_one_minus_square(g)
        let twog: f64 = 2.0 * g
        let one_plus_g: f64 = 1.0 + g
        let sqt: f64 = omg2 / (one_plus_g + (-twog * u0))
        let nsqt: f64 = -sqt
        let one_plus_g2: f64 = 1.0 + (g * g)
        let num: f64 = one_plus_g2 + (nsqt * sqt)
        let ct_a: f64 = (-1.0 / twog) * num
        ct_raw = ct_a
    }
    let pdf: f64 = hg_p(ct_raw, g)
    let ct: f64 = float_bits.clampf(ct_raw, -1.0, 1.0)
    let st: f64 = ffi.lml_safe_sqrt_f64(1.0 + (-ct_raw * ct_raw))
    let sincos_2: rec.F64F64Result = ffi.lml_sampling_sincos_f64(6.283185307179586 * u1)
    let lx: f64 = st * sincos_2.b
    let ly: f64 = st * sincos_2.a
    let x: f64 = wo.x
    let y: f64 = wo.y
    let z: f64 = wo.z
    let sign: f64 = ffi.copysign_f64(1.0, z)
    let a: f64 = -1.0 / (sign + z)
    let b: f64 = (x * y) * a
    let sx: f64 = sign * x
    let sxx: f64 = sx * x
    let y2: f64 = y * y
    let xx: f64 = 1.0 + (sxx * a)
    let yy: f64 = sign + (y2 * a)
    let sb: f64 = sign * b
    let nsx: f64 = -sx
    let ny: f64 = -y
    let tx: f64 = lx * xx
    let ty: f64 = lx * sb
    let tz: f64 = lx * nsx
    let bx: f64 = tx + (ly * b)
    let by: f64 = ty + (ly * yy)
    let bz: f64 = tz + (ly * ny)
    let zx: f64 = ct * x
    let zy: f64 = ct * y
    let zz: f64 = ct * z
    let rx: f64 = bx + zx
    let ry: f64 = by + zy
    let wi: rec.Vec3f = linalg_shims.vec3_make(rx, ry, bz + zz)
    codec.write_vec3f(out_wi, wi)
    return pdf
}
