use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use std.native as mem

pub fn rgb_to_vec3(t: rec.F64F64F64Result) -> rec.Vec3f {
    let v0: rec.Vec3f = rec.Vec3f { x: t.a, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, t.b)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, t.c)
    return v2
}

pub fn image_get_channel(img: usize, x: i32, y: i32, c: i32, wrap: i32) -> f64 {
    let r_f32_: f32 = ffi.lml_img_get_channel(img, x, y, c, wrap)
    return r_f32_ as f64
}

pub fn image_bilerp_rgb(img: usize, u: f64, v: f64, wrap: i32) -> rec.Vec3f {
    let t: rec.F64F64F64Result = ffi.lml_img_bilerp_rgb_f64(img, u, v, wrap)
    let r: rec.Vec3f = rgb_to_vec3(t)
    return r
}

// v4 repeats the integer texels, not the UVs. Reducing UVs before
// scaling changes the fractional weights on non-power-of-two images.
fn normal_channel(img: usize, x: i32, y: i32, c: i32, w00: f64, w10: f64, w01: f64, w11: f64) -> f64 {
    let x1: i32 = x + 1
    let y1: i32 = y + 1
    let a: f64 = image_get_channel(img, x, y, c, 2)
    let b: f64 = image_get_channel(img, x1, y, c, 2)
    let c0: f64 = image_get_channel(img, x, y1, c, 2)
    let d: f64 = image_get_channel(img, x1, y1, c, 2)
    let wa: f64 = w00 * a
    let wb: f64 = w10 * b
    let wc: f64 = w01 * c0
    let wd: f64 = w11 * d
    return ((wa + wb) + wc) + wd
}

pub fn normalmap_rgb(mm: usize, u: f64, v: f64) -> rec.Vec3f {
    if mm == 0 {
        return rec.Vec3f { x: 0.5, y: 0.5, z: 1.0 }
    }
    let img: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    if img == 0 {
        return rec.Vec3f { x: 0.5, y: 0.5, z: 1.0 }
    }
    let w: i32 = mem.load_i32(img)
    let h: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
    let su: f64 = u * w as f64
    let sv: f64 = v * h as f64
    let x: f64 = su - 0.5
    let y: f64 = sv - 0.5
    let ax: f64 = ffi.fabs_f64(x)
    let ay: f64 = ffi.fabs_f64(y)
    let xok: bool = ax < 2147483648.0
    if !(xok && (ay < 2147483648.0)) {
        return rec.Vec3f { x: 0.5, y: 0.5, z: 1.0 }
    }
    let xi: f64 = ffi.floor_f64(x)
    let yi: f64 = ffi.floor_f64(y)
    let ix: i32 = xi as i32
    let iy: i32 = yi as i32
    let dx: f64 = x - xi
    let dy: f64 = y - yi
    let sx: f64 = 1.0 - dx
    let sy: f64 = 1.0 - dy
    let w00: f64 = sx * sy
    let w10: f64 = dx * sy
    let w01: f64 = sx * dy
    let w11: f64 = dx * dy
    let r: f64 = normal_channel(img, ix, iy, 0, w00, w10, w01, w11)
    let g: f64 = normal_channel(img, ix, iy, 1, w00, w10, w01, w11)
    let b: f64 = normal_channel(img, ix, iy, 2, w00, w10, w01, w11)
    let c1: rec.Vec3f = rec.Vec3f { x: r, y: 0.0, z: 0.0 }
    let c2: rec.Vec3f = vec.with_vec3f_1(c1, g)
    let rgb: rec.Vec3f = vec.with_vec3f_2(c2, b)
    return rgb
}

pub fn mipmap_isotropic_lod(nl: i32, sx: f64, tx: f64, sy: f64, ty: f64) -> f64 {
    let sx_abs: f64 = ffi.fabs_f64(sx)
    let tx_abs: f64 = ffi.fabs_f64(tx)
    let sy_abs: f64 = ffi.fabs_f64(sy)
    let ty_abs: f64 = ffi.fabs_f64(ty)
    let x: f64 = ffi.maxnum_f64(sx_abs, tx_abs)
    let y: f64 = ffi.maxnum_f64(sy_abs, ty_abs)
    let size: f64 = ffi.maxnum_f64(x, y)
    let width: f64 = ffi.maxnum_f64(size * 2.0, 1e-8)
    let ln: f64 = ffi.lml_log(width)
    return (nl - 1) as f64 + (ln * 1.4426950408889634)
}

// Compute isotropic trilinear LOD when 0 < lod < 1 so base-level transitions
// blend levels 0 and 1 instead of snapping to level 0 (matches pbrt-v4).
pub fn mipmap_trilin_base_lod(mm: usize, s: f64, t: f64, sx: f64, tx: f64, sy: f64, ty: f64) -> f64 {
    let null: bool = mm == 0
    if null || (s != s || t != t) {
        return -1.0
    }
    let mode: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_FILTER_MODE)
    let is_tri: bool = mode == 2
    let nl: i32 = mem.load_i32(mm)
    let has2: bool = nl >= 2
    let lvls: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let lvls_ok: bool = lvls != 0
    if !((is_tri && has2) && lvls_ok) {
        return -1.0
    }
    let lod: f64 = mipmap_isotropic_lod(nl, sx, tx, sy, ty)
    let gt0: bool = lod > 0.0
    return if gt0 && (lod < 1.0) { lod } else { -1.0 }
}

pub fn mipmap_bilerp_scalar(img: usize, u: f64, v: f64, wrap: i32) -> f64 {
    let n: i32 = mem.load_i32(img + layout.LML_IMAGE_CHANNELS)
    match n {
        1 => {
            let v0: f64 = ffi.lml_img_bilerp_channel_f64(img, u, v, 0, wrap)
            return v0
        }
        2 => {
            let p2: rec.F64F64F64Result = ffi.lml_img_bilerp_rgb_f64(img, u, v, wrap)
            return (p2.a + p2.b) * 0.5
        }
        4 => {
            let v3: f64 = ffi.lml_img_bilerp_channel_f64(img, u, v, 3, wrap)
            return v3
        }
        _ => {
            let p3: rec.F64F64F64Result = ffi.lml_img_bilerp_rgb_f64(img, u, v, wrap)
            return ((p3.a + p3.b) + p3.c) / 3.0
        }
    }
}

pub fn scalar_byte(pixels: usize, stride: i64, w: i32, h: i32, wrap: i32, table: usize, x: i32, y: i32) -> f64 {
    let xp: usize = mem.stack(4, 4)
    let yp: usize = mem.stack(4, 4)
    let remap: i32 = ffi.lml_img_remap_coords(x, y, w, h, wrap, xp, yp)
    if remap == 0 {
        return 0.0
    }
    let ix: i32 = mem.load_i32(xp)
    let iy: i32 = mem.load_i32(yp)
    let pixel: i64 = (iy as u32 as i64 * w as u32 as i64) + ix as u32 as i64
    let b: u8 = mem.load_u8(pixels + (pixel * stride) as usize)
    if table == 0 {
        return b as f64 / 255.0
    }
    let v: f64 = mem.load_f64(table + b as i32 as usize * 8)
    return v
}
