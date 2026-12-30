use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.texture
use numeric.lanes as vec
use std.native as mem

pub fn rgb_to_vec3(t: rec.F64F64F64Result) -> rec.Vec3f {
    let v0: rec.Vec3f = rec.Vec3f { x: t.a, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, t.b)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, t.c)
    return v2
}

pub fn image_get_channel(img: usize, x: i32, y: i32, c: i32, wrap: i32) -> f64 {
    return texture.channel(img, x, y, c, wrap, 0)
}

pub fn image_bilerp_rgb(img: usize, u: f64, v: f64, wrap: i32) -> rec.Vec3f {
    if img == 0 { return rec.zero_vec3f() }
    let p: rec.F64x4 = texture.bilerp(img, 0, u, v, wrap, false)
    return rec.Vec3f { x: p.x, y: p.y, z: p.z }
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
