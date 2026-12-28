use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use std.native as mem
use tables.storage as data

fn ewa_texel(img: usize, wrap: i32, x: i32, y: i32, color: bool) -> rec.F64x4 {
    let r: f64 = image_io.image_get_channel(img, x, y, 0, wrap)
    var g: f64 = 0.0
    var b: f64 = 0.0
    if color {
        let green: f64 = image_io.image_get_channel(img, x, y, 1, wrap)
        let blue: f64 = image_io.image_get_channel(img, x, y, 2, wrap)
        g = green
        b = blue
    } else {
        g = r
        b = r
    }
    let p0: rec.F64x4 = rec.F64x4 { x: r, y: 0.0, z: 0.0, w: 0.0 }
    let p1: rec.F64x4 = vec.with_f64x4_1(p0, g)
    let p2: rec.F64x4 = vec.with_f64x4_2(p1, b)
    let p3: rec.F64x4 = vec.with_f64x4_3(p2, 1.0)
    return p3
}

fn ewa_level(img: usize, wrap: i32, color: bool, s: f64, t: f64, sx: f64, tx: f64, sy: f64, ty: f64) -> rec.F64x4 {
    let wi: i32 = mem.load_i32(img)
    let hi: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
    if (wi | hi) == 1 {
        let p: rec.F64x4 = ewa_texel(img, wrap, 0, 0, color)
        return p
    }
    let w: f64 = wi as f64
    let h: f64 = hi as f64
    let s0: f64 = s * w
    let t0: f64 = t * h
    let u: f64 = s0 - 0.5
    let v: f64 = t0 - 0.5
    let ux: f64 = sx * w
    let vx: f64 = tx * h
    let uy: f64 = sy * w
    let vy: f64 = ty * h
    let vx2: f64 = vx * vx
    let a0: f64 = (vx2 + (vy * vy)) + 1.0
    let uvx: f64 = ux * vx
    let b0: f64 = (uvx + (uy * vy)) * -2.0
    let ux2: f64 = ux * ux
    let c0: f64 = (ux2 + (uy * uy)) + 1.0
    let ac: f64 = a0 * c0
    let invf: f64 = 1.0 / (ac - ((b0 * b0) * 0.25))
    let a: f64 = a0 * invf
    let b: f64 = b0 * invf
    let c: f64 = c0 * invf
    let ac4: f64 = (4.0 * a) * c
    let det: f64 = ac4 - (b * b)
    if !(det > 0.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let k: f64 = 2.0 * (1.0 / det)
    let dc: f64 = det * c
    let da: f64 = det * a
    let us: f64 = ffi.sqrt_f64(dc)
    let vs: f64 = ffi.sqrt_f64(da)
    let du: f64 = k * us
    let dv: f64 = k * vs
    let xl: f64 = u - du
    let xr: f64 = u + du
    let yl: f64 = v - dv
    let yr: f64 = v + dv
    let xl_ok: bool = xl > -2147483648.0
    let xr_ok: bool = xr < 2147483648.0
    let yl_ok: bool = yl > -2147483648.0
    let yr_ok: bool = yr < 2147483648.0
    let x_ok: bool = xl_ok && xr_ok
    if !(x_ok && (yl_ok && yr_ok)) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let xlf: f64 = ffi.ceil_f64(xl)
    let xrf: f64 = ffi.floor_f64(xr)
    let ylf: f64 = ffi.ceil_f64(yl)
    let yrf: f64 = ffi.floor_f64(yr)
    let x0: i32 = xlf as i32
    let x1: i32 = xrf as i32
    let y0: i32 = ylf as i32
    let y1: i32 = yrf as i32
    var iy: i32 = y0
    var rows: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var updated: rec.F64x4 = rec.zero_f64x4()
    loop {
        let y: f64 = iy as f64 - v
        let cyy: f64 = c * (y * y)
        var ix: i32 = x0
        var sum: rec.F64x4 = rows
        loop {
            let x: f64 = ix as f64 - u
            let axx: f64 = a * (x * x)
            let r2: f64 = (axx + ((b * x) * y)) + cyy
            if r2 < 1.0 {
                let radius: f64 = ffi.maxnum_f64(r2, 0.0)
                let wp: usize = data.ewa_weights() + (radius * 128.0) as u64 as i64 as usize * 8
                let weight: f64 = mem.load_f64(wp)
                let w0: rec.F64x4 = rec.F64x4 { x: weight, y: 0.0, z: 0.0, w: 0.0 }
                let weights: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(w0, rec.zero_f64x4())
                let texel: rec.F64x4 = ewa_texel(img, wrap, ix, iy, color)
                let total: rec.F64x4 = vec.fadd_f64x4(sum, vec.fmul_f64x4(weights, texel))
                updated = total
            } else {
                updated = sum
            }
            let xnext: i32 = ix + 1
            if !(ix < x1) {
                break
            }
            ix = xnext
            sum = updated
        }
        let ynext: i32 = iy + 1
        if !(iy < y1) {
            break
        }
        iy = ynext
        rows = updated
    }
    if !(updated.w > 0.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let denom: rec.F64x4 = vec.swizzle_f64x4_3_3_3_3(updated, rec.zero_f64x4())
    return vec.fdiv_f64x4(updated, denom)
}

pub fn rect_ewa(mm: usize, s: f64, t: f64, sx: f64, tx: f64, sy: f64, ty: f64, scalar: bool) -> rec.F64x4 {
    let levels: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let count: i32 = mem.load_i32(mm)
    let valid: bool = levels != 0
    if !(valid && (count > 1)) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let wrap: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_WRAP_MODE)
    let w: i32 = mem.load_i32(levels)
    let h: i32 = mem.load_i32(levels + layout.LML_IMAGE_HEIGHT)
    let as_value: f64 = ffi.fabs_f64(s)
    let at: f64 = ffi.fabs_f64(t)
    let sf: bool = as_value < mem.f64_from_bits(0x7ff0000000000000)
    let uv_ok: bool = sf && (at < mem.f64_from_bits(0x7ff0000000000000))
    if !((w != h) && uv_ok) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let xx: f64 = sx * sx
    let xy: f64 = tx * tx
    let yx: f64 = sy * sy
    let yy: f64 = ty * ty
    let len0: f64 = xx + xy
    let len1: f64 = yx + yy
    let swap: bool = len0 < len1
    let long: f64 = if swap { len1 } else { len0 }
    let short: f64 = if swap { len0 } else { len1 }
    let major: f64 = ffi.sqrt_f64(long)
    let minor: f64 = ffi.sqrt_f64(short)
    let nonzero: bool = minor > 0.0
    if !(nonzero && (major < mem.f64_from_bits(0x7ff0000000000000))) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let aniso32: f32 = mem.load_f32(mm + layout.LML_MIP_MAP_MAX_ANISOTROPY)
    let max_ratio: f64 = ffi.maxnum_f64(aniso32 as f64, 1.0)
    let limit: f64 = minor * max_ratio
    let adjust: bool = limit < major
    let scale: f64 = if adjust { major / limit } else { 1.0 }
    let radius: f64 = minor * scale
    if !(radius < 1.0) {
        let cn: i32 = mem.load_i32(levels + layout.LML_IMAGE_CHANNELS)
        let pixel: rec.F64x4 = ewa_texel(levels + (count - 1) as usize * layout.LML_IMAGE_SIZE, wrap, 0, 0, if scalar { false } else { cn >= 3 })
        return pixel
    }
    let s0: f64 = if swap { sy } else { sx }
    let t0: f64 = if swap { ty } else { tx }
    let ds: f64 = if swap { sx } else { sy }
    let dt: f64 = if swap { tx } else { ty }
    let s1: f64 = ds * scale
    let t1: f64 = dt * scale
    let log: f64 = ffi.lml_log(radius)
    let log2: f64 = log * 1.4426950408889634
    let lod: f64 = ffi.maxnum_f64((count - 1) as f64 + log2, 0.0)
    let index: i32 = lod as u32 as i32
    let frac: f64 = lod - index as u32 as f64
    let nc: i32 = mem.load_i32(levels + layout.LML_IMAGE_CHANNELS)
    let color: bool = if scalar { false } else { nc >= 3 }
    let lo: usize = levels + index as usize * layout.LML_IMAGE_SIZE
    let a: rec.F64x4 = ewa_level(lo, wrap, color, s, t, s0, t0, s1, t1)
    if !(frac > 0.0) {
        return a
    }
    let b: rec.F64x4 = ewa_level(lo + layout.LML_IMAGE_SIZE, wrap, color, s, t, s0, t0, s1, t1)
    if !((a.w + b.w) == 2.0) {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let l0: rec.F64x4 = rec.F64x4 { x: (1.0 - frac), y: 0.0, z: 0.0, w: 0.0 }
    let l1: rec.F64x4 = rec.F64x4 { x: frac, y: 0.0, z: 0.0, w: 0.0 }
    let w0: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(l0, rec.zero_f64x4())
    let w1: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(l1, rec.zero_f64x4())
    let p0: rec.F64x4 = vec.fmul_f64x4(w0, a)
    return vec.fadd_f64x4(p0, vec.fmul_f64x4(w1, b))
}
