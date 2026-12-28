use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use std.native as mem
use tables.imgtool_tables
use tables.storage as data

// Bernstein degree-5 polynomial blend of 6 elevation control points
fn hosek_blend(ds: usize, offset: i64, i: i64, stride: i64, e: f64) -> f64 {
    let om: f64 = 1.0 - e
    let om2: f64 = om * om
    let om3: f64 = om2 * om
    let om4: f64 = om2 * om2
    let om5: f64 = om4 * om
    let e2: f64 = e * e
    let e3: f64 = e2 * e
    let e4: f64 = e2 * e2
    let e5: f64 = e4 * e
    let idx0: i64 = offset + i
    let idx1: i64 = idx0 + stride
    let idx2: i64 = idx1 + stride
    let idx3: i64 = idx2 + stride
    let idx4: i64 = idx3 + stride
    let idx5: i64 = idx4 + stride
    let v0: f64 = mem.load_f64(ds + idx0 as usize * 8)
    let v1: f64 = mem.load_f64(ds + idx1 as usize * 8)
    let v2: f64 = mem.load_f64(ds + idx2 as usize * 8)
    let v3: f64 = mem.load_f64(ds + idx3 as usize * 8)
    let v4: f64 = mem.load_f64(ds + idx4 as usize * 8)
    let v5: f64 = mem.load_f64(ds + idx5 as usize * 8)
    let w1: f64 = (5.0 * om4) * e
    let w2: f64 = (10.0 * om3) * e2
    let w3: f64 = (10.0 * om2) * e3
    let w4: f64 = (5.0 * om) * e4
    let s1: f64 = ffi.fmuladd_f64(w1, v1, om5 * v0)
    let s2: f64 = ffi.fmuladd_f64(w2, v2, s1)
    let s3: f64 = ffi.fmuladd_f64(w3, v3, s2)
    let s4: f64 = ffi.fmuladd_f64(w4, v4, s3)
    let s5: f64 = ffi.fmuladd_f64(e5, v5, s4)
    return s5
}

fn hosek_cook_config(ds: usize, cfg: usize, turbidity: f64, albedo: f64, solar_elev: f64) {
    let t_lo: f64 = if turbidity >= 1.0 { turbidity } else { 1.0 }
    let tc: f64 = if t_lo <= 10.0 { t_lo } else { 10.0 }
    let a_lo: f64 = if albedo >= 0.0 { albedo } else { 0.0 }
    let ac: f64 = if a_lo <= 1.0 { a_lo } else { 1.0 }
    let e_lo: f64 = if solar_elev >= 0.0 { solar_elev } else { 0.0 }
    let ec: f64 = if e_lo <= 1.5707963267948966 { e_lo } else { 1.5707963267948966 }
    let it: i32 = tc as i32
    let trem: f64 = tc - it as f64
    let oma: f64 = 1.0 - ac
    let omt: f64 = 1.0 - trem
    let w00: f64 = oma * omt
    let w10: f64 = ac * omt
    let w01: f64 = oma * trem
    let w11: f64 = ac * trem
    let se: f64 = ffi.lml_pow(ec / 1.5707963267948966, 0.3333333333333333)
    let off_a0_lo: i64 = (it - 1) as i64 * 54
    let off_a1_lo: i64 = off_a0_lo + 540
    let off_a0_hi: i64 = it as i64 * 54
    let off_a1_hi: i64 = off_a0_hi + 540
    let is10: bool = it == 10
    var i: i64 = 0
    loop {
        let b00: f64 = hosek_blend(ds, off_a0_lo, i, 9, se)
        let b10: f64 = hosek_blend(ds, off_a1_lo, i, 9, se)
        let c1: f64 = ffi.fmuladd_f64(w10, b10, w00 * b00)
        var cf: f64 = 0.0
        if is10 {
            cf = c1
        } else {
            let b01: f64 = hosek_blend(ds, off_a0_hi, i, 9, se)
            let b11: f64 = hosek_blend(ds, off_a1_hi, i, 9, se)
            let c2: f64 = ffi.fmuladd_f64(w01, b01, c1)
            let c3: f64 = ffi.fmuladd_f64(w11, b11, c2)
            cf = c3
        }
        mem.store_f64(cfg + i as usize * 8, cf)
        let i1: i64 = i + 1
        if !(i1 < 9) {
            break
        }
        i = i1
    }
}

fn hosek_cook_rad(ds_rad: usize, turbidity: f64, albedo: f64, solar_elev: f64) -> f64 {
    let t_lo: f64 = if turbidity >= 1.0 { turbidity } else { 1.0 }
    let tc: f64 = if t_lo <= 10.0 { t_lo } else { 10.0 }
    let a_lo: f64 = if albedo >= 0.0 { albedo } else { 0.0 }
    let ac: f64 = if a_lo <= 1.0 { a_lo } else { 1.0 }
    let e_lo: f64 = if solar_elev >= 0.0 { solar_elev } else { 0.0 }
    let ec: f64 = if e_lo <= 1.5707963267948966 { e_lo } else { 1.5707963267948966 }
    let it: i32 = tc as i32
    let trem: f64 = tc - it as f64
    let oma: f64 = 1.0 - ac
    let omt: f64 = 1.0 - trem
    let w00: f64 = oma * omt
    let w10: f64 = ac * omt
    let w01: f64 = oma * trem
    let w11: f64 = ac * trem
    let se: f64 = ffi.lml_pow(ec / 1.5707963267948966, 0.3333333333333333)
    let it_64: i64 = it as i64
    let off_a0_lo: i64 = (it - 1) as i64 * 6
    let off_a1_lo: i64 = off_a0_lo + 60
    let b00: f64 = hosek_blend(ds_rad, off_a0_lo, 0, 1, se)
    let b10: f64 = hosek_blend(ds_rad, off_a1_lo, 0, 1, se)
    let r1: f64 = ffi.fmuladd_f64(w10, b10, w00 * b00)
    if it == 10 {
        return r1
    }
    let off_a0_hi: i64 = it_64 * 6
    let off_a1_hi: i64 = off_a0_hi + 60
    let b01: f64 = hosek_blend(ds_rad, off_a0_hi, 0, 1, se)
    let b11: f64 = hosek_blend(ds_rad, off_a1_hi, 0, 1, se)
    let r2: f64 = ffi.fmuladd_f64(w01, b01, r1)
    let r3: f64 = ffi.fmuladd_f64(w11, b11, r2)
    return r3
}

pub fn imgtool_hosek_init(st: usize, solar_elev: f64, turbidity: f64, albedo: f64) {
    let t_lo: f64 = if turbidity >= 1.0 { turbidity } else { 1.0 }
    let turb_c: f64 = if t_lo <= 10.0 { t_lo } else { 10.0 }
    let a_lo: f64 = if albedo >= 0.0 { albedo } else { 0.0 }
    let alb_c: f64 = if a_lo <= 1.0 { a_lo } else { 1.0 }
    let e_lo: f64 = if solar_elev >= 0.0 { solar_elev } else { 0.0 }
    let elev_c: f64 = if e_lo <= 1.5707963267948966 { e_lo } else { 1.5707963267948966 }
    mem.store_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_TURBIDITY, turb_c)
    mem.store_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_SOLAR_RADIUS, 0.00445058959258554)
    mem.store_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_ALBEDO, alb_c)
    mem.store_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_ELEVATION, elev_c)
    var wl: i64 = 0
    loop {
        hosek_cook_config(imgtool_tables.hosek_datasets() + (wl * 1080) as usize * 8, st + layout.AR_HOSEK_SKY_MODEL_STATE_CONFIGS + (wl * 9) as usize * 8, turb_c, alb_c, elev_c)
        let rv: f64 = hosek_cook_rad(imgtool_tables.hosek_datasets_rad() + (wl * 120) as usize * 8, turb_c, alb_c, elev_c)
        mem.store_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_RADIANCES + wl as usize * 8, rv)
        let esky_p: usize = st + layout.AR_HOSEK_SKY_MODEL_STATE_EMISSION_CORRECTION_FACTOR_SKY + wl as usize * 8
        let esun_p: usize = st + layout.AR_HOSEK_SKY_MODEL_STATE_EMISSION_CORRECTION_FACTOR_SUN + wl as usize * 8
        mem.store_f64(esky_p, 1.0)
        mem.store_f64(esun_p, 1.0)
        let wl1: i64 = wl + 1
        if !(wl1 < 11) {
            break
        }
        wl = wl1
    }
}

fn hosek_get_rad_internal(cfg: usize, cos_t: f64, cos_g: f64, gamma: f64) -> f64 {
    let c0: f64 = mem.load_f64(cfg)
    let c1: f64 = mem.load_f64(cfg + 8)
    let c2: f64 = mem.load_f64(cfg + 16)
    let c3: f64 = mem.load_f64(cfg + 24)
    let c4: f64 = mem.load_f64(cfg + 32)
    let c5: f64 = mem.load_f64(cfg + 40)
    let c6: f64 = mem.load_f64(cfg + 48)
    let c7: f64 = mem.load_f64(cfg + 56)
    let c8: f64 = mem.load_f64(cfg + 64)
    let expM: f64 = ffi.lml_exp(c4 * gamma)
    let rayM: f64 = cos_g * cos_g
    let one_c8: f64 = 1.0 + (c8 * c8)
    let mie_b: f64 = one_c8 - ((2.0 * c8) * cos_g)
    let mie_sq: f64 = ffi.sqrt_f64(mie_b)
    let mie_den: f64 = mie_b * mie_sq
    let mieM: f64 = (1.0 + rayM) / mie_den
    let zenith: f64 = ffi.sqrt_f64(if cos_t > 0.0 { cos_t } else { 0.0 })
    let e1: f64 = ffi.lml_exp(c1 / (cos_t + 0.01))
    let f1: f64 = ffi.fmuladd_f64(c0, e1, 1.0)
    let s0: f64 = ffi.fmuladd_f64(c3, expM, c2)
    let s1: f64 = ffi.fmuladd_f64(c5, rayM, s0)
    let s2: f64 = ffi.fmuladd_f64(c6, mieM, s1)
    let f2: f64 = ffi.fmuladd_f64(c7, zenith, s2)
    return f1 * f2
}

fn hosek_sr_internal(st: usize, turbidity: i32, wl: i32, elev: f64) -> f64 {
    let t_c0: i32 = if turbidity < 0 { 0 } else { turbidity }
    let t_c: i32 = if t_c0 > 9 { 9 } else { t_c0 }
    let w_c0: i32 = if wl < 0 { 0 } else { wl }
    let w_c: i32 = if w_c0 > 10 { 10 } else { w_c0 }
    let ev_lo: f64 = if elev >= 0.0 { elev } else { 0.0 }
    let ev_c: f64 = if ev_lo <= 1.5707963267948966 { ev_lo } else { 1.5707963267948966 }
    let ep: f64 = ffi.lml_pow((2.0 * ev_c) / 3.141592653589793, 0.3333333333333333)
    let ep45: f64 = ep * 45.0
    let ep_lo: f64 = if ep45 >= 0.0 { ep45 } else { 0.0 }
    let pos: i32 = (if ep_lo <= 44.0 { ep_lo } else { 44.0 }) as i32
    let pf: f64 = pos as f64 / 45.0
    let x: f64 = elev - (((pf * pf) * pf) * 1.5707963267948966)
    let wl64: i64 = w_c as i64
    let s_base: i64 = wl64 * 1800
    let t_off: i64 = t_c as i64 * 180
    let p_off: i64 = (pos as i64 + 1) * 4
    let c0: i64 = ((s_base + t_off) + p_off) - 1
    let c1: i64 = c0 - 1
    let c2: i64 = c0 - 2
    let c3: i64 = c0 - 3
    let k0: f64 = mem.load_f64(imgtool_tables.hosek_solar_datasets() + c0 as usize * 8)
    let k1: f64 = mem.load_f64(imgtool_tables.hosek_solar_datasets() + c1 as usize * 8)
    let k2: f64 = mem.load_f64(imgtool_tables.hosek_solar_datasets() + c2 as usize * 8)
    let k3: f64 = mem.load_f64(imgtool_tables.hosek_solar_datasets() + c3 as usize * 8)
    let r2: f64 = ffi.fmuladd_f64(x, k3, k2)
    let r1: f64 = ffi.fmuladd_f64(x, r2, k1)
    let r0: f64 = ffi.fmuladd_f64(x, r1, k0)
    let esun_p: usize = st + layout.AR_HOSEK_SKY_MODEL_STATE_EMISSION_CORRECTION_FACTOR_SUN + wl64 as usize * 8
    let esun: f64 = mem.load_f64(esun_p)
    return r0 * esun
}

pub fn imgtool_hosek_solar_radiance(st: usize, theta: f64, gamma: f64, wavelength: f64) -> f64 {
    let cos_t: f64 = ffi.lml_cos(theta)
    let cos_g: f64 = ffi.lml_cos(gamma)
    let srad: f64 = mem.load_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_SOLAR_RADIUS)
    let srs: f64 = ffi.lml_sin(srad)
    let ar2: f64 = 1.0 / (srs * srs)
    let sg: f64 = ffi.lml_sin(gamma)
    let sc2: f64 = 1.0 - (ar2 * (sg * sg))
    let in_sun0: bool = sc2 > 0.0
    let wl_ge: bool = wavelength >= 320.0
    var direct: f64 = 0.0
    if in_sun0 && (wl_ge && (wavelength <= 720.0)) {
        let sc: f64 = ffi.sqrt_f64(sc2)
        let turb0: f64 = mem.load_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_TURBIDITY)
        let tb_lo: f64 = if turb0 >= 1.0 { turb0 } else { 1.0 }
        let turb: f64 = if tb_lo <= 10.0 { tb_lo } else { 10.0 }
        let tl0: i32 = turb as i32 - 1
        let tf0: f64 = turb - (tl0 + 1) as f64
        let is_t9: bool = tl0 == 9
        let turb_low: i32 = if is_t9 { 8 } else { tl0 }
        let turb_frac: f64 = if is_t9 { 1.0 } else { tf0 }
        let w_idx0: f64 = (wavelength - 320.0) / 40.0
        let wi_lo: f64 = if w_idx0 >= 0.0 { w_idx0 } else { 0.0 }
        let wl0: i32 = (if wi_lo <= 10.0 { wi_lo } else { 10.0 }) as i32
        let w_rem: f64 = ffi.lml_fmod(wavelength, 40.0)
        let wf0: f64 = w_rem / 40.0
        let is_w10: bool = wl0 == 10
        let wl_low: i32 = if is_w10 { 9 } else { wl0 }
        let wl_frac: f64 = if is_w10 { 1.0 } else { wf0 }
        let elev: f64 = 1.5707963267948966 - theta
        let t_hi: i32 = turb_low + 1
        let w_hi: i32 = wl_low + 1
        let s00: f64 = hosek_sr_internal(st, turb_low, wl_low, elev)
        let s01: f64 = hosek_sr_internal(st, turb_low, w_hi, elev)
        let s10: f64 = hosek_sr_internal(st, t_hi, wl_low, elev)
        let s11: f64 = hosek_sr_internal(st, t_hi, w_hi, elev)
        let om_wf: f64 = 1.0 - wl_frac
        let om_tf: f64 = 1.0 - turb_frac
        let r_lo: f64 = ffi.fmuladd_f64(wl_frac, s01, om_wf * s00)
        let r_hi: f64 = ffi.fmuladd_f64(wl_frac, s11, om_wf * s10)
        let dr: f64 = ffi.fmuladd_f64(turb_frac, r_hi, om_tf * r_lo)
        let ld_lo_b: i64 = wl_low as i64 * 6
        let ld_hi_b: i64 = w_hi as i64 * 6
        var li: i64 = 5
        var acc: f64 = 0.0
        var acc_n: f64 = 0.0
        loop {
            let ilo: i64 = ld_lo_b + li
            let ihi: i64 = ld_hi_b + li
            let vlo: f64 = mem.load_f64(imgtool_tables.hosek_limb_darkening() + ilo as usize * 8)
            let vhi: f64 = mem.load_f64(imgtool_tables.hosek_limb_darkening() + ihi as usize * 8)
            let c_ld: f64 = ffi.fmuladd_f64(wl_frac, vhi, om_wf * vlo)
            acc_n = ffi.fmuladd_f64(acc, sc, c_ld)
            let li1: i64 = li - 1
            if !(li1 >= 0) {
                break
            }
            li = li1
            acc = acc_n
        }
        let direct_v: f64 = dr * acc_n
        direct = direct_v
    } else {
        direct = 0.0
    }
    let ws: f64 = (wavelength - 320.0) / 40.0
    let ws_ge0: bool = ws >= 0.0
    if !(ws_ge0 && (ws < 11.0)) {
        return direct
    }
    let low_wl: i32 = ws as i32
    let bad_lo: bool = low_wl < 0
    if bad_lo || (low_wl >= 11) {
        return direct
    }
    let interp: f64 = ffi.lml_fmod(ws, 1.0)
    let lwl64: i64 = low_wl as i64
    let cfg0: usize = st + layout.AR_HOSEK_SKY_MODEL_STATE_CONFIGS + (lwl64 * 9) as usize * 8
    let esky0_p: usize = st + layout.AR_HOSEK_SKY_MODEL_STATE_EMISSION_CORRECTION_FACTOR_SKY + lwl64 as usize * 8
    let rad0: f64 = mem.load_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_RADIANCES + lwl64 as usize * 8)
    let esky0: f64 = mem.load_f64(esky0_p)
    let g0: f64 = hosek_get_rad_internal(cfg0, cos_t, cos_g, gamma)
    let val_low: f64 = (g0 * rad0) * esky0
    if interp < 1e-06 {
        return direct + val_low
    }
    let res0: f64 = (1.0 - interp) * val_low
    let next_wl: i32 = low_wl + 1
    var sky: f64 = 0.0
    if !(next_wl < 11) {
        sky = res0
        return direct + sky
    }
    let nwl64: i64 = next_wl as i64
    let cfg1: usize = st + layout.AR_HOSEK_SKY_MODEL_STATE_CONFIGS + (nwl64 * 9) as usize * 8
    let esky1_p: usize = st + layout.AR_HOSEK_SKY_MODEL_STATE_EMISSION_CORRECTION_FACTOR_SKY + nwl64 as usize * 8
    let rad1: f64 = mem.load_f64(st + layout.AR_HOSEK_SKY_MODEL_STATE_RADIANCES + nwl64 as usize * 8)
    let esky1: f64 = mem.load_f64(esky1_p)
    let g1: f64 = hosek_get_rad_internal(cfg1, cos_t, cos_g, gamma)
    let res1: f64 = ffi.fmuladd_f64(interp, (g1 * rad1) * esky1, res0)
    sky = res1
    return direct + sky
}

pub fn imgtool_equal_area_square_to_sphere(px: f32, py: f32) -> rec.Vec3f {
    let u: f32 = ffi.fmuladd_f32(2.0 as f32, px, -1.0 as f32)
    let v: f32 = ffi.fmuladd_f32(2.0 as f32, py, -1.0 as f32)
    let up: f32 = ffi.fabs_f32(u)
    let vp: f32 = ffi.fabs_f32(v)
    let sd: f32 = 1.0 as f32 - (up + vp)
    let d: f32 = ffi.fabs_f32(sd)
    let r: f32 = 1.0 as f32 - d
    let rz: bool = r == 0.0 as f32
    let phi0: f32 = if rz { 1.0 as f32 } else { ((vp - up) / r) + 1.0 as f32 }
    let phi: f32 = phi0 * 0.7853982 as f32
    let r2: f32 = r * r
    let z: f32 = ffi.copysign_f32(1.0 as f32 - r2, sd)
    let c0: f32 = ffi.lml_cosf(phi)
    let s0: f32 = ffi.lml_sinf(phi)
    let cosPhi: f32 = ffi.copysign_f32(c0, u)
    let sinPhi: f32 = ffi.copysign_f32(s0, v)
    let sq: f32 = ffi.lml_safe_sqrtf(2.0 as f32 - r2)
    let rsq: f32 = r * sq
    let vx: f32 = cosPhi * rsq
    let res: rec.Vec3f = linalg_shims.vec3_make(vx, sinPhi * rsq, z)
    return res
}

pub fn imgtool_wrap_equal_area_square(u0: f32, v0: f32, out_u: usize, out_v: usize) {
    var u1: f32 = 0.0
    var v1: f32 = 0.0
    if u0 < 0.0 as f32 {
        let un: f32 = -u0
        let v_un: f32 = 1.0 as f32 - v0
        u1 = un
        v1 = v_un
    } else {
        if u0 > 1.0 as f32 {
            let uh: f32 = 2.0 as f32 - u0
            let v_uh: f32 = 1.0 as f32 - v0
            u1 = uh
            v1 = v_uh
        } else {
            u1 = u0
            v1 = v0
        }
    }
    var uf: f32 = 0.0
    var vf: f32 = 0.0
    if v1 < 0.0 as f32 {
        let u_vn: f32 = 1.0 as f32 - u1
        let vn: f32 = -v1
        uf = u_vn
        vf = vn
    } else {
        if v1 > 1.0 as f32 {
            let u_vh: f32 = 1.0 as f32 - u1
            let vh: f32 = 2.0 as f32 - v1
            uf = u_vh
            vf = vh
        } else {
            uf = u1
            vf = v1
        }
    }
    mem.store_f32(out_u, uf)
    mem.store_f32(out_v, vf)
}

pub fn imgtool_spherical_theta(v: rec.Vec3f) -> f32 {
    let zc: f32 = float_bits.clampf(v.z, -1.0 as f32, 1.0 as f32)
    let th: f32 = ffi.lml_acosf(zc)
    return th
}

pub fn imgtool_spherical_phi(v: rec.Vec3f) -> f32 {
    let p: f32 = ffi.lml_atan2f(v.y, v.x)
    let neg: bool = p < 0.0 as f32
    let res: f32 = if neg { p + 6.2831855 as f32 } else { p }
    return res
}

// Integrate interleaved (lambda, value) piecewise-linear spectrum against CIE XYZ
pub fn imgtool_piecewise_to_xyz(pairs: usize, nfloats: i32) -> rec.Vec3f {
    var i: i32 = 0
    var sx: f32 = 0.0 as f32
    var sy: f32 = 0.0 as f32
    var sz: f32 = 0.0 as f32
    var sx1: f32 = 0.0
    var sy1: f32 = 0.0
    var sz1: f32 = 0.0
    loop {
        let v: f32 = spectrum.piecewise_linear_eval(pairs, nfloats, (i + 360) as f32)
        let i64_value: i64 = i as i64
        let cx: f32 = mem.load_f32(data.spec_cie_x() + i64_value as usize * 4)
        let cy: f32 = mem.load_f32(data.spec_cie_y() + i64_value as usize * 4)
        let cz: f32 = mem.load_f32(data.spec_cie_z() + i64_value as usize * 4)
        sx1 = ffi.fmuladd_f32(v, cx, sx)
        sy1 = ffi.fmuladd_f32(v, cy, sy)
        sz1 = ffi.fmuladd_f32(v, cz, sz)
        let i1: i32 = i + 1
        if !(i1 < 471) {
            break
        }
        i = i1
        sx = sx1
        sy = sy1
        sz = sz1
    }
    let X: f32 = sx1 / 106.856895 as f32
    let Y: f32 = sy1 / 106.856895 as f32
    let res: rec.Vec3f = linalg_shims.vec3_make(X, Y, sz1 / 106.856895 as f32)
    return res
}

// Exact Spectra::D(temperature) -> SpectrumToXYZ().xy() matching pbrt-v4
pub fn imgtool_daylight_xy(temperature: f32) -> rec.Vec2f {
    let pairs: usize = mem.stack(856, 4)
    let cct: f32 = (temperature * 1.4388 as f32) / 1.438 as f32
    if cct < 4000.0 as f32 {
        let hc: f64 = 6.62606957e-34 * 299792458.0
        let num2: f64 = (2.0 * hc) * 299792458.0
        let kbT: f64 = 1.3806488e-23 * cct as f64
        var bi: i32 = 0
        var bx: f64 = 0.0
        var by: f64 = 0.0
        var bz: f64 = 0.0
        var bx1: f64 = 0.0
        var by1: f64 = 0.0
        var bz1: f64 = 0.0
        loop {
            let l: f64 = (bi + 360) as f64 * 1e-9
            let l2: f64 = l * l
            let l5: f64 = (l2 * l2) * l
            let arg: f64 = hc / (l * kbT)
            let arg_hi: bool = arg > 700.0
            let ex: f64 = ffi.lml_exp(if arg_hi { 700.0 } else { arg })
            let bv: f64 = if arg_hi { 0.0 } else { num2 / (l5 * (ex - 1.0)) }
            let bi64: i64 = bi as i64
            let bcx_f: f32 = mem.load_f32(data.spec_cie_x() + bi64 as usize * 4)
            let bcy_f: f32 = mem.load_f32(data.spec_cie_y() + bi64 as usize * 4)
            let bcz_f: f32 = mem.load_f32(data.spec_cie_z() + bi64 as usize * 4)
            bx1 = ffi.fmuladd_f64(bv, bcx_f as f64, bx)
            by1 = ffi.fmuladd_f64(bv, bcy_f as f64, by)
            bz1 = ffi.fmuladd_f64(bv, bcz_f as f64, bz)
            let bi1: i32 = bi + 1
            if !(bi1 < 471) {
                break
            }
            bi = bi1
            bx = bx1
            by = by1
            bz = bz1
        }
        let bs: f64 = (bx1 + by1) + bz1
        let bs_ok: bool = bs > 0.0
        let brx_d: f64 = bx1 / bs
        let bry_d: f64 = by1 / bs
        let brx: f32 = if bs_ok { brx_d as f32 } else { 0.7347 as f32 }
        let bry: f32 = if bs_ok { bry_d as f32 } else { 0.26529694 as f32 }
        let br0: rec.Vec2f = rec.Vec2f { x: brx, y: 0.0 }
        let br: rec.Vec2f = vec.with_vec2f_1(br0, bry)
        return br
    }
    let cct2: f32 = cct * cct
    let cct3: f32 = cct2 * cct
    let le7000: bool = cct <= 7000.0 as f32
    let a1: f32 = if le7000 { -4.607e9 as f32 } else { -2.0064e9 as f32 }
    let a2: f32 = if le7000 { 2.9678e6 as f32 } else { 1.9018e6 as f32 }
    let a3: f32 = if le7000 { 99.11 as f32 } else { 247.48 as f32 }
    let a4: f32 = if le7000 { 0.244063 as f32 } else { 0.23704 as f32 }
    let t1: f32 = a1 / cct3
    let t2: f32 = a2 / cct2
    let t3: f32 = a3 / cct
    let x: f32 = ((t1 + t2) + t3) + a4
    let y1: f32 = ffi.fmuladd_f32(2.87 as f32, x, -3.0 as f32 * (x * x))
    let y: f32 = y1 - 0.275 as f32
    let m0: f32 = ffi.fmuladd_f32(0.2562 as f32, x, 0.0241 as f32)
    let M: f32 = m0 - (0.7341 as f32 * y)
    let n1a: f32 = ffi.fmuladd_f32(-1.7703 as f32, x, -1.3515 as f32)
    let n1b: f32 = ffi.fmuladd_f32(5.9114 as f32, y, n1a)
    let M1: f32 = n1b / M
    let n2a: f32 = ffi.fmuladd_f32(-31.4424 as f32, x, 0.03 as f32)
    let n2b: f32 = ffi.fmuladd_f32(30.0717 as f32, y, n2a)
    let M2: f32 = n2b / M
    var di: i64 = 0
    loop {
        let lv: f32 = mem.load_f32(imgtool_tables.cie_s_lambda() + di as usize * 4)
        let v0: f32 = mem.load_f32(imgtool_tables.cie_s0() + di as usize * 4)
        let v1: f32 = mem.load_f32(imgtool_tables.cie_s1() + di as usize * 4)
        let v2: f32 = mem.load_f32(imgtool_tables.cie_s2() + di as usize * 4)
        let va: f32 = ffi.fmuladd_f32(v1, M1, v0)
        let vb: f32 = ffi.fmuladd_f32(v2, M2, va)
        let vc: f32 = vb * 0.01 as f32
        let o0: i64 = di << 1
        let o1: i64 = o0 + 1
        mem.store_f32(pairs + o0 as usize * 4, lv)
        mem.store_f32(pairs + o1 as usize * 4, vc)
        let di1: i64 = di + 1
        if !(di1 < 107) {
            break
        }
        di = di1
    }
    let xyz: rec.Vec3f = imgtool_piecewise_to_xyz(pairs, 214)
    let X: f32 = xyz.x
    let Y: f32 = xyz.y
    let s: f32 = (X + Y) + xyz.z
    let rx: f32 = X / s
    let ry: f32 = Y / s
    let r0: rec.Vec2f = rec.Vec2f { x: rx, y: 0.0 }
    let r: rec.Vec2f = vec.with_vec2f_1(r0, ry)
    return r
}
