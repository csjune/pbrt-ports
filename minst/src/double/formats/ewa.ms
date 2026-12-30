use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.texture
use numeric.lanes as vec
use std.native as mem
use tables.storage as data

fn ewa_level(img: usize, lut: usize, wrap: i32, scalar: bool, s: f64, t: f64, sx: f64, tx: f64, sy: f64, ty: f64) -> rec.F64x4 {
    let wi: i32 = mem.load_i32(img)
    let hi: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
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
                let texel: rec.F64x4 = texture.texel(img, lut, ix, iy, wrap, scalar)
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

// Choose axes in normalized UV space, then convert to texels at each
// level. The final 1x1 level still filters its footprint at black edges.
pub fn evaluate(mm: usize, s: f64, t: f64, sx: f64, tx: f64, sy: f64, ty: f64, scalar: bool) -> rec.F64x4 {
    let levels: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let count: i32 = mem.load_i32(mm)
    let wrap: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_WRAP_MODE)
    let lut: usize = texture.table(mm)
    let len0: f64 = sx * sx + tx * tx
    let len1: f64 = sy * sy + ty * ty
    let swap: bool = len0 < len1
    let long: f64 = if swap { len1 } else { len0 }
    let short: f64 = if swap { len0 } else { len1 }
    let major: f64 = ffi.sqrt_f64(long)
    let minor: f64 = ffi.sqrt_f64(short)
    if !(minor > 0.0 as f64) {
        return texture.bilerp(levels, lut, s, t, wrap, scalar)
    }
    let aniso: f64 = mem.load_f64(texture.metadata(mm))
    let limit: f64 = minor * ffi.maxnum_f64(aniso, 1.0 as f64)
    let scale: f64 = if limit < major { major / limit } else { 1.0 as f64 }
    let radius: f64 = minor * scale
    let log2: f64 = ffi.lml_log(radius) * 1.4426950408889634 as f64
    let lod: f64 = ffi.maxnum_f64((count - 1) as f64 + log2, 0.0 as f64)
    let last: usize = levels + (count - 1) as usize * layout.LML_IMAGE_SIZE
    if lod >= count as f64 {
        // Keep the two products when both taps select the last texel.
        let p: rec.F64x4 = texture.texel(last, lut, 0, 0, wrap, scalar)
        let frac: f64 = lod - ffi.floor_f64(lod)
        return texture.blend(p, p, frac)
    }
    let s0: f64 = if swap { sy } else { sx }
    let t0: f64 = if swap { ty } else { tx }
    let ds: f64 = if swap { sx } else { sy }
    let dt: f64 = if swap { tx } else { ty }
    let s1: f64 = ds * scale
    let t1: f64 = dt * scale
    let index: i32 = lod as i32
    let frac: f64 = lod - index as f64
    let lo: usize = levels + index as usize * layout.LML_IMAGE_SIZE
    let a: rec.F64x4 = ewa_level(lo, lut, wrap, scalar, s, t, s0, t0, s1, t1)
    if !(frac > 0.0 as f64) { return a }
    if index + 1 == count {
        return texture.blend(a, texture.texel(last, lut, 0, 0, wrap, scalar), frac)
    }
    let b: rec.F64x4 = ewa_level(lo + layout.LML_IMAGE_SIZE, lut, wrap, scalar, s, t, s0, t0, s1, t1)
    return texture.blend(a, b, frac)
}
