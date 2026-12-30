use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.linalg_shims
use numeric.scattering
use std.native as mem

// Zero-CRT branchless float max (lowers directly to vmaxss, never emits libm fmaxf)
pub fn fmax_z(a: f32, b: f32) -> f32 {
    let r: f32 = if a > b { a } else { b }
    return r
}

pub fn equal_area_square_to_sphere(p: rec.Vec2f) -> rec.Vec3f {
    let u: f32 = -1.0 as f32 + (2.0 as f32 * p.x)
    let v: f32 = -1.0 as f32 + (2.0 as f32 * p.y)
    let up: f32 = ffi.fabs_f32(u)
    let vp: f32 = ffi.fabs_f32(v)
    let sd: f32 = 1.0 as f32 - (up + vp)
    let d: f32 = ffi.fabs_f32(sd)
    let r: f32 = 1.0 as f32 - d
    let rz: bool = r == 0.0 as f32
    let pbase: f32 = if rz { 1.0 as f32 } else { ((vp - up) / r) + 1.0 as f32 }
    let phi: f32 = pbase * 0.7853982 as f32
    let r2: f32 = r * r
    let z: f32 = ffi.copysign_f32(1.0 as f32 - r2, sd)
    let sc: rec.F32F32Result = scattering.fast_sincosf(phi)
    let cphi: f32 = ffi.copysign_f32(sc.b, u)
    let sphi: f32 = ffi.copysign_f32(sc.a, v)
    let sq: f32 = ffi.lml_safe_sqrtf(2.0 as f32 - r2)
    let cr: f32 = cphi * r
    let sr: f32 = sphi * r
    let x: f32 = cr * sq
    let res: rec.Vec3f = linalg_shims.vec3_make(x, sr * sq, z)
    return res
}

pub fn env_prep_rows(darr: usize, ipix: usize, img: usize, row_sums: usize, row_maxs: usize, w64: i64, ich64: i64, mode: i32, y0: i64, y1: i64) {
    if y0 >= y1 {
        return
    }
    match mode {
        2 => {
            var iy32: i64 = y0
            loop {
                let ro32: i64 = iy32 * w64
                var ix32: i64 = 0
                var rs32: f64 = 0.0
                var rm32: f32 = 0.0 as f32
                var rm32_n: f32 = 0.0
                var rs32_n: f64 = 0.0
                loop {
                    let idx32: i64 = ro32 + ix32
                    let ifp0: usize = ipix + (idx32 * ich64) as usize * 4
                    let cr32: f32 = mem.load_f32(ifp0)
                    let cg32: f32 = mem.load_f32(ifp0 + 4)
                    let cb32: f32 = mem.load_f32(ifp0 + 8)
                    let crp32: f32 = fmax_z(cr32, 0.0 as f32)
                    let cgp32: f32 = fmax_z(cg32, 0.0 as f32)
                    let cbp32: f32 = fmax_z(cb32, 0.0 as f32)
                    let m0_32: f32 = fmax_z(crp32, cgp32)
                    let m1_32: f32 = fmax_z(m0_32, cbp32)
                    rm32_n = fmax_z(rm32, m1_32)
                    let val32: f32 = ((crp32 + cgp32) + cbp32) / 3.0 as f32
                    mem.store_f32(darr + idx32 as usize * 4, val32)
                    rs32_n = rs32 + val32 as f64
                    let ix32_n: i64 = ix32 + 1
                    if !(ix32_n < w64) {
                        break
                    }
                    ix32 = ix32_n
                    rs32 = rs32_n
                    rm32 = rm32_n
                }
                mem.store_f64(row_sums + iy32 as usize * 8, rs32_n)
                mem.store_f32(row_maxs + iy32 as usize * 4, rm32_n)
                let iy32_n: i64 = iy32 + 1
                if !(iy32_n < y1) {
                    break
                }
                iy32 = iy32_n
            }
            return
        }
        1 => {
            var iy16: i64 = y0
            loop {
                let ro16: i64 = iy16 * w64
                var ix16: i64 = 0
                var rs16: f64 = 0.0
                var rm16: f32 = 0.0 as f32
                var rm16_n: f32 = 0.0
                var rs16_n: f64 = 0.0
                loop {
                    let idx16: i64 = ro16 + ix16
                    let ihp0: usize = ipix + (idx16 * ich64) as usize * 2
                    let hr0: i16 = mem.load_i16(ihp0)
                    let hg0: i16 = mem.load_i16(ihp0 + 2)
                    let hb0: i16 = mem.load_i16(ihp0 + 4)
                    let crp16: f32 = fmax_z(ffi.lml_half_to_f32(hr0) as f32, 0.0 as f32)
                    let cgp16: f32 = fmax_z(ffi.lml_half_to_f32(hg0) as f32, 0.0 as f32)
                    let cbp16: f32 = fmax_z(ffi.lml_half_to_f32(hb0) as f32, 0.0 as f32)
                    let m0_16: f32 = fmax_z(crp16, cgp16)
                    let m1_16: f32 = fmax_z(m0_16, cbp16)
                    rm16_n = fmax_z(rm16, m1_16)
                    let val16: f32 = ((crp16 + cgp16) + cbp16) / 3.0 as f32
                    mem.store_f32(darr + idx16 as usize * 4, val16)
                    rs16_n = rs16 + val16 as f64
                    let ix16_n: i64 = ix16 + 1
                    if !(ix16_n < w64) {
                        break
                    }
                    ix16 = ix16_n
                    rs16 = rs16_n
                    rm16 = rm16_n
                }
                mem.store_f64(row_sums + iy16 as usize * 8, rs16_n)
                mem.store_f32(row_maxs + iy16 as usize * 4, rm16_n)
                let iy16_n: i64 = iy16 + 1
                if !(iy16_n < y1) {
                    break
                }
                iy16 = iy16_n
            }
            return
        }
        _ => {
            var iys: i64 = y0
            loop {
                let ros: i64 = iys * w64
                let iys32: i32 = iys as i32
                var ixs: i64 = 0
                var rss: f64 = 0.0
                var rms: f32 = 0.0 as f32
                var rms_n: f32 = 0.0
                var rss_n: f64 = 0.0
                loop {
                    let idxs: i64 = ros + ixs
                    let ixs32: i32 = ixs as i32
                    let crs: f32 = image_io.image_get_channel(img, ixs32, iys32, 0, 3)
                    let cgs: f32 = image_io.image_get_channel(img, ixs32, iys32, 1, 3)
                    let cbs: f32 = image_io.image_get_channel(img, ixs32, iys32, 2, 3)
                    let crps: f32 = fmax_z(crs, 0.0 as f32)
                    let cgps: f32 = fmax_z(cgs, 0.0 as f32)
                    let cbps: f32 = fmax_z(cbs, 0.0 as f32)
                    let m0_s: f32 = fmax_z(crps, cgps)
                    let m1_s: f32 = fmax_z(m0_s, cbps)
                    rms_n = fmax_z(rms, m1_s)
                    let vals: f32 = ((crps + cgps) + cbps) / 3.0 as f32
                    mem.store_f32(darr + idxs as usize * 4, vals)
                    rss_n = rss + vals as f64
                    let ixs_n: i64 = ixs + 1
                    if !(ixs_n < w64) {
                        break
                    }
                    ixs = ixs_n
                    rss = rss_n
                    rms = rms_n
                }
                mem.store_f64(row_sums + iys as usize * 8, rss_n)
                mem.store_f32(row_maxs + iys as usize * 4, rms_n)
                let iys_n: i64 = iys + 1
                if !(iys_n < y1) {
                    break
                }
                iys = iys_n
            }
            return
        }
    }
}

pub fn env_prep_worker(y0: i64, y1: i64, tid: i32, ctx: usize) {
    let darr: usize = mem.load_usize(ctx + layout.ENV_PREP_CTX_DISTRIBUTION)
    let ipix: usize = mem.load_usize(ctx + layout.ENV_PREP_CTX_PIXELS)
    let img: usize = mem.load_usize(ctx + layout.ENV_PREP_CTX_IMAGE)
    let row_sums: usize = mem.load_usize(ctx + layout.ENV_PREP_CTX_ROW_SUMS)
    let row_maxs: usize = mem.load_usize(ctx + layout.ENV_PREP_CTX_ROW_MAXIMA)
    let w64: i64 = mem.load_i64(ctx + layout.ENV_PREP_CTX_WIDTH)
    let ich64: i64 = mem.load_i64(ctx + layout.ENV_PREP_CTX_CHANNELS)
    let mode: i32 = mem.load_i32(ctx + layout.ENV_PREP_CTX_MODE)
    env_prep_rows(darr, ipix, img, row_sums, row_maxs, w64, ich64, mode, y0, y1)
}

pub fn env_comp_rows(darr: usize, row_any: usize, w64: i64, avg: f32, y0: i64, y1: i64) {
    var iy: i64 = y0
    while !(iy >= y1) {
        let base: i64 = iy * w64
        var ix: i64 = 0
        var ap: i32 = 0
        var ap1: i32 = 0
        loop {
            let cdp: usize = darr + (base + ix) as usize * 4
            let cv: f32 = mem.load_f32(cdp)
            let ccl: f32 = fmax_z(cv - avg, 0.0 as f32)
            mem.store_f32(cdp, ccl)
            ap1 = ap | (ccl > 0.0 as f32) as i32
            let ix_n: i64 = ix + 1
            if !(ix_n < w64) {
                break
            }
            ix = ix_n
            ap = ap1
        }
        mem.store_i32(row_any + iy as usize * 4, ap1)
        let iy_n: i64 = iy + 1
        iy = iy_n
    }
}

pub fn env_comp_worker(y0: i64, y1: i64, tid: i32, ctx: usize) {
    let darr: usize = mem.load_usize(ctx + layout.ENV_COMP_CTX_DISTRIBUTION)
    let row_any: usize = mem.load_usize(ctx + layout.ENV_COMP_CTX_ROW_ACTIVE)
    let w64: i64 = mem.load_i64(ctx + layout.ENV_COMP_CTX_WIDTH)
    let avg: f32 = mem.load_f32(ctx + layout.ENV_COMP_CTX_AVERAGE)
    env_comp_rows(darr, row_any, w64, avg, y0, y1)
}
