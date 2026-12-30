use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use numeric.linalg_shims
use render.lights
use render.portal
use std.native as mem

// v4 RemapPixelCoords mirrors -1 to 1, not 0, on the negative edges.
// Bilerp only visits [-1, n] and the source image is square.
fn portal_tap(img: usize, x: i32, y: i32, ch: i32) -> f64 {
    let n: i32 = mem.load_i32(img)
    let m: i32 = n - 1
    let xl: bool = x < 0
    let xh: bool = x >= n
    let xo: bool = xl || xh
    let xa: i32 = if xh { m } else { if xl { 1 } else { x } }
    let ya: i32 = if xo { m - y } else { y }
    let yl: bool = ya < 0
    let yh: bool = ya >= n
    let yo: bool = yl || yh
    let yr: i32 = if yh { m } else { if yl { 1 } else { ya } }
    let v: f64 = image_io.image_get_channel(img, if yo { m - xa } else { xa }, yr, ch, 1)
    return v
}

// Image::BilerpChannel at texel centers with octahedral seam wrapping.
fn bilerp(img: usize, ch: i32, x: f64, y: f64) -> f64 {
    let xf: f64 = ffi.floor_f64(x)
    let yf: f64 = ffi.floor_f64(y)
    let ix: i32 = xf as i32
    let iy: i32 = yf as i32
    let jx: i32 = ix + 1
    let jy: i32 = iy + 1
    let dx: f64 = x - xf
    let dy: f64 = y - yf
    let ax: f64 = 1.0 - dx
    let ay: f64 = 1.0 - dy
    let a: f64 = portal_tap(img, ix, iy, ch)
    let b: f64 = portal_tap(img, jx, iy, ch)
    let c: f64 = portal_tap(img, ix, jy, ch)
    let d: f64 = portal_tap(img, jx, jy, ch)
    let aa: f64 = ax * ay
    let ba: f64 = dx * ay
    let ab: f64 = ax * dy
    let bb: f64 = dx * dy
    let p: f64 = aa * a
    let q: f64 = ba * b
    let r: f64 = ab * c
    let s: f64 = bb * d
    return ((p + q) + r) + s
}

fn resample(image: usize, inv: usize, fr: rec.Frame, n: f64, x: i64, y: i64) -> rec.F64x4 {
    // The image grid uses float centers and stores RGB texels as floats.
    let nf: f32 = n as f32
    let u: f32 = (x as u64 as f32 + 0.5 as f32) / nf
    let v: f32 = (y as u64 as f32 + 0.5 as f32) / nf
    let rd: rec.PortalDir = portal.direction(fr, u as f64, v as f64)
    let local: rec.Vec3f = linalg_shims.mat4_apply_vec(inv, rd.wi)
    let unit: rec.Vec3f = linalg_shims.vec3_normalize(local)
    let uv: rec.Vec2f = lights.equal_area_sphere_to_square(unit)
    let sx: f64 = uv.x * n
    let sy: f64 = uv.y * n
    let px: f64 = sx - 0.5
    let py: f64 = sy - 0.5
    let r: f64 = bilerp(image, 0, px, py) as f32 as f64
    let g: f64 = bilerp(image, 1, px, py) as f32 as f64
    let b: f64 = bilerp(image, 2, px, py) as f32 as f64
    let weight: f64 = ffi.maxnum_f64((((r + g) + b) / 3.0) * rd.jacobian, 0.0)
    let p: rec.F64x4 = rec.F64x4 { x: r, y: 0.0, z: 0.0, w: 0.0 }
    let q: rec.F64x4 = vec.with_f64x4_1(p, g)
    let s: rec.F64x4 = vec.with_f64x4_2(q, b)
    let t: rec.F64x4 = vec.with_f64x4_3(s, weight)
    return t
}

// Immutable after preprocessing. A zero border represents an empty prefix.
pub fn portal_init(points: usize, image: usize, inv: usize) -> usize {
    let noimg: bool = image == 0
    if noimg || (points == 0) {
        return 0
    }
    let n: i32 = mem.load_i32(image)
    let h: i32 = mem.load_i32(image + layout.PBRT_IMAGE_HEIGHT)
    let square: bool = n == h
    let dim: bool = square && (n > 0)
    let a: rec.Vec3f = codec.read_vec3f(points)
    let b: rec.Vec3f = codec.read_vec3f(points + layout.VEC3F_SIZE)
    let d: rec.Vec3f = codec.read_vec3f(points + 3 as usize * layout.VEC3F_SIZE)
    let ab: rec.Vec3f = linalg_shims.vec3_sub(b, a)
    let ad: rec.Vec3f = linalg_shims.vec3_sub(d, a)
    let vx: rec.Vec3f = linalg_shims.vec3_normalize(ad)
    let vy: rec.Vec3f = linalg_shims.vec3_normalize(ab)
    let vz: rec.Vec3f = linalg_shims.vec3_cross(vx, vy)
    let len_value: f64 = linalg_shims.vec3_len(vz)
    if !(dim && (len_value > 0.999)) {
        return 0
    }
    let n64: i64 = n as u32 as i64
    let n2: i64 = n64 * n64
    if !(n2 as u64 < 384307167000000000 as u64) {
        return 0
    }
    let stride: i64 = n64 + 1
    let count: i64 = stride * stride
    let bytes: i64 = ((layout.PORTAL_SIZE + n2 as usize * 32) + count as usize * 8) as i64
    let ctx: usize = ffi.lml_alloc_zero(bytes)
    if ctx == 0 {
        return 0
    }
    let f0: rec.Frame = rec.Frame { x: vx, y: rec.zero_vec3f(), z: rec.zero_vec3f() }
    let f1: rec.Frame = vec.with_frame_1(f0, vy)
    let frame: rec.Frame = vec.with_frame_2(f1, vz)
    let rgb: usize = ctx + layout.PORTAL_SIZE
    let sat: usize = rgb + n2 as usize * 32
    let r0: rec.Portal = rec.Portal { resolution: n, frame: rec.zero_frame(), rgb: 0, summed_area_table: 0 }
    let r1: rec.Portal = vec.with_portal_1(r0, frame)
    let r2: rec.Portal = vec.with_portal_2(r1, rgb)
    let rec_value: rec.Portal = vec.with_portal_3(r2, sat)
    codec.write_portal(ctx, rec_value)
    let nf: f64 = n as f64
    var y: i64 = 0
    loop {
        let base: i64 = y * n64
        let row: i64 = y * stride
        var x: i64 = 0
        loop {
            let v: rec.F64x4 = resample(image, inv, frame, nf, x, y)
            let weight: f64 = v.w
            codec.write_f64x4(rgb + (base + x) as usize * 32, v)
            let p00: usize = sat + (row + x) as usize * 8
            let p01: usize = p00 + stride as usize * 8
            let above: f64 = mem.load_f64(p00 + 8)
            let left: f64 = mem.load_f64(p01)
            let corner: f64 = mem.load_f64(p00)
            mem.store_f64(p01 + 8, ((weight + left) + above) - corner)
            let xn: i64 = x + 1
            if !(xn as u64 < n64 as u64) {
                break
            }
            x = xn
        }
        let yn: i64 = y + 1
        if !(yn as u64 < n64 as u64) {
            break
        }
        y = yn
    }
    return ctx
}

pub fn portal_phi(data_value: usize, points: usize, image: usize, scale: f64, lambda: rec.F64x4) -> rec.F64x4 {
    if data_value == 0 {
        return rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    }
    let portal_2: rec.Portal = codec.read_portal(data_value)
    let n: i32 = portal_2.resolution
    let fr: rec.Frame = portal_2.frame
    let rgb: usize = portal_2.rgb
    let nf: f64 = n as u32 as f64
    let n64: i64 = n as u32 as i64
    let count: i64 = n64 * n64
    var i: i64 = 0
    var sum: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
    var sum1: rec.F64x4 = rec.zero_f64x4()
    loop {
        let x: i64 = (i as u64 % n64 as u64) as i64
        let y: i64 = (i as u64 / n64 as u64) as i64
        let xf: f64 = x as u64 as f64
        let yf: f64 = y as u64 as f64
        let xc: f64 = xf + 0.5
        let yc: f64 = yf + 0.5
        let u: f64 = xc / nf
        let rd: rec.PortalDir = portal.direction(fr, u, yc / nf)
        let j: f64 = rd.jacobian
        if j > 0.0 {
            let texel: rec.F64x4 = codec.read_f64x4(rgb + i as usize * 32)
            let r: f64 = ffi.maxnum_f64(texel.x, 0.0)
            let g: f64 = ffi.maxnum_f64(texel.y, 0.0)
            let b: f64 = ffi.maxnum_f64(texel.z, 0.0)
            let rr: rec.Vec3f = rec.Vec3f { x: r, y: 0.0, z: 0.0 }
            let rg: rec.Vec3f = vec.with_vec3f_1(rr, g)
            let color: rec.Vec3f = vec.with_vec3f_2(rg, b)
            let spec: rec.F64x4 = lights.image_illuminant(image, color, lambda)
            let j0: rec.F64x4 = rec.F64x4 { x: j, y: 0.0, z: 0.0, w: 0.0 }
            let j4: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(j0, rec.zero_f64x4())
            let plus: rec.F64x4 = vec.fadd_f64x4(sum, vec.fdiv_f64x4(spec, j4))
            sum1 = plus
        } else {
            sum1 = sum
        }
        let next: i64 = i + 1
        if !(next as u64 < count as u64) {
            break
        }
        i = next
        sum = sum1
    }
    let a: rec.Vec3f = codec.read_vec3f(points)
    let b1: rec.Vec3f = codec.read_vec3f(points + layout.VEC3F_SIZE)
    let d: rec.Vec3f = codec.read_vec3f(points + 3 as usize * layout.VEC3F_SIZE)
    let ab: rec.Vec3f = linalg_shims.vec3_sub(b1, a)
    let ad: rec.Vec3f = linalg_shims.vec3_sub(d, a)
    let width: f64 = linalg_shims.vec3_len(ab)
    let height: f64 = linalg_shims.vec3_len(ad)
    let k0: rec.F64x4 = rec.F64x4 { x: (scale * (width * height)), y: 0.0, z: 0.0, w: 0.0 }
    let k4: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(k0, rec.zero_f64x4())
    let scaled: rec.F64x4 = vec.fmul_f64x4(k4, sum1)
    let c0: rec.F64x4 = rec.F64x4 { x: count as u64 as f64, y: 0.0, z: 0.0, w: 0.0 }
    let c4: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(c0, rec.zero_f64x4())
    return vec.fdiv_f64x4(scaled, c4)
}
