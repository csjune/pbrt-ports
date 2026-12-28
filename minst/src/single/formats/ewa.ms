use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use std.native as mem
use tables.storage as data

fn ewa_texel(img: usize, wrap: i32, x: i32, y: i32, color: bool) -> rec.F32x4 {
    let r: f32 = image_io.image_get_channel(img, x, y, 0, wrap)
    var g: f32 = 0.0
    var b: f32 = 0.0
    if color {
        let green: f32 = image_io.image_get_channel(img, x, y, 1, wrap)
        let blue: f32 = image_io.image_get_channel(img, x, y, 2, wrap)
        g = green
        b = blue
    } else {
        g = r
        b = r
    }
    let p0: rec.F32x4 = rec.F32x4 { x: r, y: 0.0, z: 0.0, w: 0.0 }
    let p1: rec.F32x4 = vec.with_f32x4_1(p0, g)
    let p2: rec.F32x4 = vec.with_f32x4_2(p1, b)
    let p3: rec.F32x4 = vec.with_f32x4_3(p2, 1.0 as f32)
    return p3
}

fn ewa_level(img: usize, wrap: i32, color: bool, s: f32, t: f32, sx: f32, tx: f32, sy: f32, ty: f32) -> rec.F32x4 {
    let wi: i32 = mem.load_i32(img)
    let hi: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
    if (wi | hi) == 1 {
        let p: rec.F32x4 = ewa_texel(img, wrap, 0, 0, color)
        return p
    }
    let w: f32 = wi as f32
    let h: f32 = hi as f32
    let s0: f32 = s * w
    let t0: f32 = t * h
    let u: f32 = s0 - 0.5 as f32
    let v: f32 = t0 - 0.5 as f32
    let ux: f32 = sx * w
    let vx: f32 = tx * h
    let uy: f32 = sy * w
    let vy: f32 = ty * h
    let vx2: f32 = vx * vx
    let a0: f32 = (vx2 + (vy * vy)) + 1.0 as f32
    let uvx: f32 = ux * vx
    let b0: f32 = (uvx + (uy * vy)) * -2.0 as f32
    let ux2: f32 = ux * ux
    let c0: f32 = (ux2 + (uy * uy)) + 1.0 as f32
    let ac: f32 = a0 * c0
    let invf: f32 = 1.0 as f32 / (ac - ((b0 * b0) * 0.25 as f32))
    let a: f32 = a0 * invf
    let b: f32 = b0 * invf
    let c: f32 = c0 * invf
    let ac4: f32 = (4.0 as f32 * a) * c
    let det: f32 = ac4 - (b * b)
    if !(det > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let k: f32 = 2.0 as f32 * (1.0 as f32 / det)
    let dc: f32 = det * c
    let da: f32 = det * a
    let us: f32 = ffi.sqrt_f32(dc)
    let vs: f32 = ffi.sqrt_f32(da)
    let du: f32 = k * us
    let dv: f32 = k * vs
    let xl: f32 = u - du
    let xr: f32 = u + du
    let yl: f32 = v - dv
    let yr: f32 = v + dv
    let xl_ok: bool = xl > -2.1474836e9 as f32
    let xr_ok: bool = xr < 2.1474836e9 as f32
    let yl_ok: bool = yl > -2.1474836e9 as f32
    let yr_ok: bool = yr < 2.1474836e9 as f32
    let x_ok: bool = xl_ok && xr_ok
    if !(x_ok && (yl_ok && yr_ok)) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let xlf: f32 = ffi.ceil_f32(xl)
    let xrf: f32 = ffi.floor_f32(xr)
    let ylf: f32 = ffi.ceil_f32(yl)
    let yrf: f32 = ffi.floor_f32(yr)
    let x0: i32 = xlf as i32
    let x1: i32 = xrf as i32
    let y0: i32 = ylf as i32
    let y1: i32 = yrf as i32
    var iy: i32 = y0
    var rows: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    var updated: rec.F32x4 = rec.zero_f32x4()
    loop {
        let y: f32 = iy as f32 - v
        let cyy: f32 = c * (y * y)
        var ix: i32 = x0
        var sum: rec.F32x4 = rows
        loop {
            let x: f32 = ix as f32 - u
            let axx: f32 = a * (x * x)
            let r2: f32 = (axx + ((b * x) * y)) + cyy
            if r2 < 1.0 as f32 {
                let radius: f32 = ffi.maxnum_f32(r2, 0.0 as f32)
                let wp: usize = data.ewa_weights() + (radius * 128.0 as f32) as u64 as i64 as usize * 4
                let weight: f32 = mem.load_f32(wp)
                let w0: rec.F32x4 = rec.F32x4 { x: weight, y: 0.0, z: 0.0, w: 0.0 }
                let weights: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(w0, rec.zero_f32x4())
                let texel: rec.F32x4 = ewa_texel(img, wrap, ix, iy, color)
                let total: rec.F32x4 = vec.fadd_f32x4(sum, vec.fmul_f32x4(weights, texel))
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
    if !(updated.w > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let denom: rec.F32x4 = vec.swizzle_f32x4_3_3_3_3(updated, rec.zero_f32x4())
    return vec.fdiv_f32x4(updated, denom)
}

pub fn rect_ewa(mm: usize, s: f32, t: f32, sx: f32, tx: f32, sy: f32, ty: f32, scalar: bool) -> rec.F32x4 {
    let levels: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let count: i32 = mem.load_i32(mm)
    let valid: bool = levels != 0
    if !(valid && (count > 1)) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let wrap: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_WRAP_MODE)
    let w: i32 = mem.load_i32(levels)
    let h: i32 = mem.load_i32(levels + layout.LML_IMAGE_HEIGHT)
    let as_value: f32 = ffi.fabs_f32(s)
    let at: f32 = ffi.fabs_f32(t)
    let sf: bool = as_value < mem.f32_from_bits(0x7f800000)
    let uv_ok: bool = sf && (at < mem.f32_from_bits(0x7f800000))
    if !((w != h) && uv_ok) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let xx: f32 = sx * sx
    let xy: f32 = tx * tx
    let yx: f32 = sy * sy
    let yy: f32 = ty * ty
    let len0: f32 = xx + xy
    let len1: f32 = yx + yy
    let swap: bool = len0 < len1
    let long: f32 = if swap { len1 } else { len0 }
    let short: f32 = if swap { len0 } else { len1 }
    let major: f32 = ffi.sqrt_f32(long)
    let minor: f32 = ffi.sqrt_f32(short)
    let nonzero: bool = minor > 0.0 as f32
    if !(nonzero && (major < mem.f32_from_bits(0x7f800000))) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let aniso: f32 = mem.load_f32(mm + layout.LML_MIP_MAP_MAX_ANISOTROPY)
    let max_ratio: f32 = ffi.maxnum_f32(aniso, 1.0 as f32)
    let limit: f32 = minor * max_ratio
    let adjust: bool = limit < major
    let scale: f32 = if adjust { major / limit } else { 1.0 as f32 }
    let radius: f32 = minor * scale
    if !(radius < 1.0 as f32) {
        let cn: i32 = mem.load_i32(levels + layout.LML_IMAGE_CHANNELS)
        let pixel: rec.F32x4 = ewa_texel(levels + (count - 1) as usize * layout.LML_IMAGE_SIZE, wrap, 0, 0, if scalar { false } else { cn >= 3 })
        return pixel
    }
    let s0: f32 = if swap { sy } else { sx }
    let t0: f32 = if swap { ty } else { tx }
    let ds: f32 = if swap { sx } else { sy }
    let dt: f32 = if swap { tx } else { ty }
    let s1: f32 = ds * scale
    let t1: f32 = dt * scale
    let log: f32 = ffi.lml_logf(radius)
    let log2: f32 = log * 1.442695 as f32
    let lod: f32 = ffi.maxnum_f32((count - 1) as f32 + log2, 0.0 as f32)
    let index: i32 = lod as u32 as i32
    let frac: f32 = lod - index as u32 as f32
    let nc: i32 = mem.load_i32(levels + layout.LML_IMAGE_CHANNELS)
    let color: bool = if scalar { false } else { nc >= 3 }
    let lo: usize = levels + index as usize * layout.LML_IMAGE_SIZE
    let a: rec.F32x4 = ewa_level(lo, wrap, color, s, t, s0, t0, s1, t1)
    if !(frac > 0.0 as f32) {
        return a
    }
    let b: rec.F32x4 = ewa_level(lo + layout.LML_IMAGE_SIZE, wrap, color, s, t, s0, t0, s1, t1)
    if !((a.w + b.w) == 2.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let l0: rec.F32x4 = rec.F32x4 { x: (1.0 as f32 - frac), y: 0.0, z: 0.0, w: 0.0 }
    let l1: rec.F32x4 = rec.F32x4 { x: frac, y: 0.0, z: 0.0, w: 0.0 }
    let w0: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(l0, rec.zero_f32x4())
    let w1: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(l1, rec.zero_f32x4())
    let p0: rec.F32x4 = vec.fmul_f32x4(w0, a)
    return vec.fadd_f32x4(p0, vec.fmul_f32x4(w1, b))
}
