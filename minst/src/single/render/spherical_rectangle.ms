use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use std.native as mem

fn dist2(a: rec.Vec3f, b: rec.Vec3f) -> f32 {
    let d: rec.Vec3f = linalg_shims.vec3_sub(a, b)
    let q: f32 = linalg_shims.vec3_len_sq(d)
    return q
}

pub fn rectangular(p00: rec.Vec3f, p01: rec.Vec3f, p10: rec.Vec3f, p11: rec.Vec3f) -> bool {
    let d0: f32 = dist2(p00, p01)
    let side0: bool = d0 > 0.0 as f32
    let d1: f32 = dist2(p01, p11)
    let sides1: bool = side0 && (d1 > 0.0 as f32)
    let d2: f32 = dist2(p11, p10)
    let sides2: bool = sides1 && (d2 > 0.0 as f32)
    let d3: f32 = dist2(p10, p00)
    if !(sides2 && (d3 > 0.0 as f32)) {
        return false
    }
    let du: rec.Vec3f = linalg_shims.vec3_sub(p10, p00)
    let dv: rec.Vec3f = linalg_shims.vec3_sub(p01, p00)
    let cross: rec.Vec3f = linalg_shims.vec3_cross(du, dv)
    let n: rec.Vec3f = linalg_shims.vec3_normalize(cross)
    let edge: rec.Vec3f = linalg_shims.vec3_sub(p11, p00)
    let diag: rec.Vec3f = linalg_shims.vec3_normalize(edge)
    let deviation: f32 = linalg_shims.abs_dot_normal(diag, n)
    if !(deviation <= 1e-5 as f32) {
        return false
    }
    let s0: rec.Vec3f = linalg_shims.vec3_add(p00, p01)
    let s1: rec.Vec3f = linalg_shims.vec3_add(s0, p10)
    let sum: rec.Vec3f = linalg_shims.vec3_add(s1, p11)
    let center: rec.Vec3f = linalg_shims.vec3_scale(sum, 0.25 as f32)
    let r0: f32 = dist2(p00, center)
    let r1: f32 = dist2(p01, center)
    let abs1: f32 = ffi.fabs_f32(r1 - r0)
    let same1: bool = (abs1 / r0) <= 0.0001 as f32
    let r2: f32 = dist2(p10, center)
    let abs2: f32 = ffi.fabs_f32(r2 - r0)
    let pair2: bool = same1 && ((abs2 / r0) <= 0.0001 as f32)
    let r3: f32 = dist2(p11, center)
    let abs3: f32 = ffi.fabs_f32(r3 - r0)
    return pair2 && ((abs3 / r0) <= 0.0001 as f32)
}

// Return true if the area sampler needs a non-uniform parameter-space PDF.
fn patch_weights(data_value: usize, w: usize) -> bool {
    let p00: rec.Vec3f = codec.read_vec3f(data_value)
    let p01: rec.Vec3f = codec.read_vec3f(data_value + layout.VEC3F_SIZE)
    let p10: rec.Vec3f = codec.read_vec3f(data_value + 2 as usize * layout.VEC3F_SIZE)
    let p11: rec.Vec3f = codec.read_vec3f(data_value + 3 as usize * layout.VEC3F_SIZE)
    let rect: bool = rectangular(p00, p01, p10, p11)
    if rect {
        return false
    }
    let a: rec.Vec3f = linalg_shims.vec3_sub(p10, p00)
    let b: rec.Vec3f = linalg_shims.vec3_sub(p01, p00)
    let c: rec.Vec3f = linalg_shims.vec3_sub(p11, p10)
    let d: rec.Vec3f = linalg_shims.vec3_sub(p11, p01)
    let n0: rec.Vec3f = linalg_shims.vec3_cross(a, b)
    let jac0: f32 = linalg_shims.vec3_len(n0)
    mem.store_f32(w, jac0)
    let n1: rec.Vec3f = linalg_shims.vec3_cross(a, c)
    let jac1: f32 = linalg_shims.vec3_len(n1)
    mem.store_f32(w + 4, jac1)
    let n2: rec.Vec3f = linalg_shims.vec3_cross(b, d)
    let jac2: f32 = linalg_shims.vec3_len(n2)
    mem.store_f32(w + 8, jac2)
    let n3: rec.Vec3f = linalg_shims.vec3_cross(c, d)
    let jac3: f32 = linalg_shims.vec3_len(n3)
    mem.store_f32(w + 12, jac3)
    return true
}

pub fn patch_area_uv(data_value: usize, u: rec.Vec2f) -> rec.Vec2fF32Result {
    let weights: usize = mem.stack(16, 4)
    let dist = mem.load_usize(data_value + layout.BILINEAR_PATCH_DATA_DISTRIBUTION)
    if dist != 0 {
        let sample_uv = sampling.pc2d_sample(dist, u, weights)
        return rec.Vec2fF32Result { a: sample_uv, b: mem.load_f32(weights) }
    }
    let warp: bool = patch_weights(data_value, weights)
    if !warp {
        return rec.Vec2fF32Result { a: u, b: 1.0 }
    }
    let uv: rec.Vec2f = sampling.sample_bilinear(u, weights)
    let pdf = sampling.bilinear_pdf(uv, weights)
    return rec.Vec2fF32Result { a: uv, b: pdf }
}

// Recover parametric coordinates from an interaction's texture coordinates.
// Solve the linear case on the axis with a usable denominator.
fn patch_parameters(data_value: usize, st: rec.Vec2f) -> rec.Vec2f {
    if mem.load_i32(data_value + layout.BILINEAR_PATCH_DATA_HAS_UV) == 0 {
        return st
    }
    let a = codec.read_vec2f(data_value + layout.BILINEAR_PATCH_DATA_UV00)
    let b = codec.read_vec2f(data_value + layout.BILINEAR_PATCH_DATA_UV10)
    let c = codec.read_vec2f(data_value + layout.BILINEAR_PATCH_DATA_UV11)
    let d = codec.read_vec2f(data_value + layout.BILINEAR_PATCH_DATA_UV01)
    let ex = b.x - a.x
    let ey = b.y - a.y
    let fx = d.x - a.x
    let fy = d.y - a.y
    let gx = (a.x - b.x) + (c.x - d.x)
    let gy = (a.y - b.y) + (c.y - d.y)
    let hx = st.x - a.x
    let hy = st.y - a.y
    let k2 = float_bits.diff_of_products(gx, fy, gy, fx)
    let k1 = float_bits.diff_of_products(ex, fy, ey, fx) + float_bits.diff_of_products(hx, gy, hy, gx)
    let k0 = float_bits.diff_of_products(hx, ey, hy, ex)
    if ffi.fabs_f32(k2) < 0.001 as f32 {
        let dx = ex * k1 - gx * k0
        let vertical = ffi.fabs_f32(dx) < 1e-5 as f32
        let den = if vertical { ey * k1 - gy * k0 } else { dx }
        if den == 0.0 || k1 == 0.0 {
            return rec.zero_vec2f()
        }
        let num = if vertical { hy * k1 + fy * k0 } else { hx * k1 + fx * k0 }
        return rec.Vec2f { x: num / den, y: -k0 / k1 }
    }
    let lo = mem.stack(4, 4)
    let hi = mem.stack(4, 4)
    if float_bits.quadratic(k2, k1, k0, lo, hi) == 0 {
        return rec.zero_vec2f()
    }
    let v0 = mem.load_f32(lo)
    let u0 = (hx - fx * v0) / (ex + gx * v0)
    if u0 >= 0.0 && u0 <= 1.0 && v0 >= 0.0 && v0 <= 1.0 {
        return rec.Vec2f { x: u0, y: v0 }
    }
    let v1 = mem.load_f32(hi)
    return rec.Vec2f { x: (hx - fx * v1) / (ex + gx * v1), y: v1 }
}

fn patch_lerp(t: f32, a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let left = linalg_shims.vec3_scale(a, 1.0 as f32 - t)
    let right = linalg_shims.vec3_scale(b, t)
    return linalg_shims.vec3_add(left, right)
}

// Use the same proposal density and Jacobian as the forward sampler.
pub fn patch_area_pdf(data_value: usize, st: rec.Vec2f) -> f32 {
    let uv = patch_parameters(data_value, st)
    let weights = mem.stack(16, 4)
    let dist = mem.load_usize(data_value + layout.BILINEAR_PATCH_DATA_DISTRIBUTION)
    var pdf: f32 = 1.0
    if dist != 0 {
        pdf = sampling.pc2d_pdf(dist, uv)
    } else if patch_weights(data_value, weights) {
        pdf = sampling.bilinear_pdf(uv, weights)
    }
    let p00 = codec.read_vec3f(data_value)
    let p01 = codec.read_vec3f(data_value + layout.BILINEAR_PATCH_DATA_P01)
    let p10 = codec.read_vec3f(data_value + layout.BILINEAR_PATCH_DATA_P10)
    let p11 = codec.read_vec3f(data_value + layout.BILINEAR_PATCH_DATA_P11)
    let pu0 = patch_lerp(uv.y, p00, p01)
    let pu1 = patch_lerp(uv.y, p10, p11)
    let pv0 = patch_lerp(uv.x, p00, p10)
    let pv1 = patch_lerp(uv.x, p01, p11)
    let du = linalg_shims.vec3_sub(pu1, pu0)
    let dv = linalg_shims.vec3_sub(pv1, pv0)
    let jac = linalg_shims.vec3_len(linalg_shims.vec3_cross(du, dv))
    return if jac > 0.0 { pdf / jac } else { 0.0 as f32 }
}

fn rect_angles(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f, d: rec.Vec3f) -> rec.RectAngles {
    let edge0: rec.Vec3f = linalg_shims.vec3_cross(a, b)
    let length0: f32 = linalg_shims.vec3_len_sq(edge0)
    let valid0: bool = length0 > 0.0 as f32
    let edge1: rec.Vec3f = linalg_shims.vec3_cross(b, c)
    let length1: f32 = linalg_shims.vec3_len_sq(edge1)
    let ok1: bool = valid0 && (length1 > 0.0 as f32)
    let edge2: rec.Vec3f = linalg_shims.vec3_cross(c, d)
    let length2: f32 = linalg_shims.vec3_len_sq(edge2)
    let ok2: bool = ok1 && (length2 > 0.0 as f32)
    let edge3: rec.Vec3f = linalg_shims.vec3_cross(d, a)
    let length3: f32 = linalg_shims.vec3_len_sq(edge3)
    if !(ok2 && (length3 > 0.0 as f32)) {
        return rec.zero_rect_angles()
    }
    let n0: rec.Vec3f = linalg_shims.vec3_normalize(edge0)
    let n1: rec.Vec3f = linalg_shims.vec3_normalize(edge1)
    let n2: rec.Vec3f = linalg_shims.vec3_normalize(edge2)
    let n3: rec.Vec3f = linalg_shims.vec3_normalize(edge3)
    let neg0: rec.Vec3f = linalg_shims.vec3_neg(n0)
    let g0: f32 = linalg_shims.angle_between_unit_vectors_rad(neg0, n1)
    let r0: rec.RectAngles = vec.with_rect_angles_0(rec.zero_rect_angles(), g0)
    let neg1: rec.Vec3f = linalg_shims.vec3_neg(n1)
    let g1: f32 = linalg_shims.angle_between_unit_vectors_rad(neg1, n2)
    let r1: rec.RectAngles = vec.with_rect_angles_1(r0, g1)
    let neg2: rec.Vec3f = linalg_shims.vec3_neg(n2)
    let g2: f32 = linalg_shims.angle_between_unit_vectors_rad(neg2, n3)
    let r2: rec.RectAngles = vec.with_rect_angles_2(r1, g2)
    let neg3: rec.Vec3f = linalg_shims.vec3_neg(n3)
    let g3: f32 = linalg_shims.angle_between_unit_vectors_rad(neg3, n0)
    let r3: rec.RectAngles = vec.with_rect_angles_3(r2, g3)
    let r4: rec.RectAngles = vec.with_rect_angles_4(r3, n0.z)
    let r5: rec.RectAngles = vec.with_rect_angles_5(r4, n2.z)
    return r5
}

// SphericalQuadArea starts at the first vertex, unlike the sampling frame.
fn quad_area(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f, d: rec.Vec3f) -> f32 {
    let angles: rec.RectAngles = rect_angles(a, b, c, d)
    let sum: f32 = ((angles.gamma3 + angles.gamma0) + angles.gamma1) + angles.gamma2
    let area: f32 = ffi.fabs_f32(sum - 6.2831855 as f32)
    let result: f32 = if sum == 0.0 as f32 { 0.0 as f32 } else { area }
    return result
}

// Evaluate both candidate y values for the inverse mapping, as in
// InvertSphericalRectangleSample. The sign cannot be recovered by squaring.
fn y_error(u: f32, h0: f32, h1: f32, dd: f32, y: f32) -> f32 {
    let a: f32 = (1.0 as f32 - u) * h0
    let h: f32 = a + (u * h1)
    let top: f32 = h * dd
    let root: f32 = ffi.sqrt_f32(1.0 as f32 - (h * h))
    let error: f32 = ffi.fabs_f32((top / root) - y)
    return error
}

// Map the supplied hit back into the square used by SampleBilinear.
fn invert_rect(angles: rec.RectAngles, xv: f32, yv: f32, x0: f32, x1: f32, y0: f32, y1: f32, z0: f32, flat: rec.Vec2f) -> rec.Vec2f {
    let sum1: f64 = angles.gamma0 as f64 + angles.gamma1 as f64
    let g2: f32 = angles.gamma2
    let sum2: f64 = sum1 + g2 as f64
    let g3: f32 = angles.gamma3
    let solid: f32 = ((sum2 + g3 as f64) - 6.2831854820251465) as f32
    if solid < 0.001 as f32 {
        return flat
    }
    let x: f32 = float_bits.clampf(xv, x0, x1)
    let xu: f32 = if x == 0.0 as f32 { 1e-10 as f32 } else { x }
    let z2: f32 = z0 * z0
    let x2: f32 = xu * xu
    let b0: f32 = angles.b0
    let b1: f32 = angles.b1
    let invcu2: f32 = 1.0 as f32 + (z2 / x2)
    let fu2: f32 = invcu2 - (b0 * b0)
    let absfu: f32 = ffi.sqrt_f32(fu2)
    let fu: f32 = ffi.copysign_f32(absfu, xu)
    let diff: f32 = float_bits.diff_of_products(b0, b0, b1, b1)
    let root: f32 = ffi.lml_safe_sqrtf(diff + fu2)
    let neg: f32 = - (b1 * fu)
    let scaledroot: f32 = b0 * root
    let signedroot: f32 = ffi.copysign_f32(scaledroot, fu * b0)
    let ya: f32 = neg - signedroot
    let bb: f32 = b0 * b1
    let m: f32 = ffi.fabs_f32(fu)
    let theta: f32 = ffi.lml_atan2f(ya, bb - (root * m))
    let positive: bool = theta > 0.0 as f32
    let theta2: f32 = if positive { theta - 6.2831855 as f32 } else { theta }
    let au: f32 = if fu == 0.0 as f32 { 3.1415927 as f32 } else { theta2 }
    let u: f32 = float_bits.clampf(((au + g2) + g3) / solid, 0.0 as f32, 1.0 as f32)
    let dd2: f32 = x2 + z2
    let dd: f32 = ffi.sqrt_f32(dd2)
    let dist0: f32 = ffi.sqrt_f32(dd2 + (y0 * y0))
    let h0: f32 = y0 / dist0
    let dist1: f32 = ffi.sqrt_f32(dd2 + (y1 * y1))
    let h1: f32 = y1 / dist1
    let yv2: f32 = yv * yv
    let hdelta: f32 = h0 - h1
    let den: f32 = hdelta * hdelta
    let diffh: f32 = float_bits.diff_of_products(h0, h0, h0, h1)
    let hyp: f32 = dd2 + yv2
    let absdh: f32 = ffi.fabs_f32(hdelta)
    let rad: f32 = ffi.sqrt_f32(yv2 * hyp)
    let part: f32 = (absdh * rad) / hyp
    let minus: f32 = (diffh - part) / den
    let plus: f32 = (diffh + part) / den
    let errlo: f32 = y_error(minus, h0, h1, dd, yv)
    let errhi: f32 = y_error(plus, h0, h1, dd, yv)
    let v: f32 = if errlo < errhi { minus } else { plus }
    let result0: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let result: rec.Vec2f = vec.with_vec2f_1(result0, v)
    return result
}

// Forward mapping in the rectangle's local frame, z pointing against it.
fn sample_rect(angles: rec.RectAngles, x0: f32, x1: f32, y0: f32, y1: f32, z0: f32, u: rec.Vec2f) -> rec.Vec2f {
    let ux: f32 = u.x
    let b0: f32 = angles.b0
    let g01: f32 = (angles.gamma0 + angles.gamma1) - 6.2831855 as f32
    let g23: f32 = angles.gamma2 + angles.gamma3
    let tail: f32 = (ux - 1.0 as f32) * g23
    let au_sc_pair: rec.F32F32Result = scattering.sincos(tail + (ux * g01))
    let nb1: f32 = -angles.b1
    let top: f32 = nb1 + (au_sc_pair.b * b0)
    let fu: f32 = top / au_sc_pair.a
    let b02: f32 = b0 * b0
    let len_value: f32 = ffi.sqrt_f32(b02 + (fu * fu))
    let s: f32 = ffi.copysign_f32(1.0 as f32 / len_value, fu)
    let cu: f32 = float_bits.clampf(s, -0.99999994 as f32, 0.99999994 as f32)
    let cx: f32 = -cu * z0
    let sinx: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (cu * cu))
    let xu: f32 = float_bits.clampf(cx / sinx, x0, x1)
    let z2: f32 = z0 * z0
    let dd: f32 = ffi.sqrt_f32(z2 + (xu * xu))
    let dd2: f32 = dd * dd
    let dist0: f32 = ffi.sqrt_f32(dd2 + (y0 * y0))
    let h0: f32 = y0 / dist0
    let dist1: f32 = ffi.sqrt_f32(dd2 + (y1 * y1))
    let hv: f32 = h0 + (u.y * ((y1 / dist1) - h0))
    let hv2: f32 = hv * hv
    var v: f32 = 0.0
    if hv2 < 0.999999 as f32 {
        let yh: f32 = hv * dd
        let sy: f32 = ffi.sqrt_f32(1.0 as f32 - hv2)
        let yv: f32 = yh / sy
        v = yv
    } else {
        v = y1
    }
    let xy0: rec.Vec2f = rec.Vec2f { x: xu, y: 0.0 }
    let xy: rec.Vec2f = vec.with_vec2f_1(xy0, v)
    return xy
}

fn param_uv(p: rec.Vec3f, p00: rec.Vec3f, eu: rec.Vec3f, ev: rec.Vec3f) -> rec.Vec2f {
    let offset: rec.Vec3f = linalg_shims.vec3_sub(p, p00)
    let numu: f32 = linalg_shims.vec3_dot(offset, eu)
    let denu: f32 = linalg_shims.vec3_len_sq(eu)
    let u: f32 = numu / denu
    let numv: f32 = linalg_shims.vec3_dot(offset, ev)
    let denv: f32 = linalg_shims.vec3_len_sq(ev)
    let v: f32 = numv / denv
    let uv0: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(uv0, v)
    return uv
}

// BilinearPatch::Sample(ctx,u) / PDF(ctx,wi). Return {position,uv,pdf/sr}.
// A negative density requests area sampling. Zero is a rejected sample, not
// another proposal. The reverse caller has already intersected this emitter.
pub fn patch_incident(data_value: usize, p: rec.Vec3f, ns: rec.Vec3f, u: rec.Vec2f, hit: rec.Vec3f, sample: bool) -> rec.Vec3fVec2fF32Result {
    let w: usize = mem.stack(16, 4)
    let p00: rec.Vec3f = codec.read_vec3f(data_value)
    let p01: rec.Vec3f = codec.read_vec3f(data_value + layout.VEC3F_SIZE)
    let p10: rec.Vec3f = codec.read_vec3f(data_value + 2 as usize * layout.VEC3F_SIZE)
    let p11: rec.Vec3f = codec.read_vec3f(data_value + 3 as usize * layout.VEC3F_SIZE)
    // Mapped rectangles also use the area proposal for incident light.
    let dist = mem.load_usize(data_value + layout.BILINEAR_PATCH_DATA_DISTRIBUTION)
    if dist != 0 || !rectangular(p00, p01, p10, p11) {
        return rec.Vec3fVec2fF32Result { a: rec.zero_vec3f(), b: rec.zero_vec2f(), c: -1.0 as f32 }
    }
    let d00: rec.Vec3f = linalg_shims.vec3_sub(p00, p)
    let v00: rec.Vec3f = linalg_shims.vec3_normalize(d00)
    let d01: rec.Vec3f = linalg_shims.vec3_sub(p01, p)
    let v01: rec.Vec3f = linalg_shims.vec3_normalize(d01)
    let d10: rec.Vec3f = linalg_shims.vec3_sub(p10, p)
    let v10: rec.Vec3f = linalg_shims.vec3_normalize(d10)
    let d11: rec.Vec3f = linalg_shims.vec3_sub(p11, p)
    let v11: rec.Vec3f = linalg_shims.vec3_normalize(d11)
    let area: f32 = quad_area(v00, v10, v11, v01)
    if !(area > 0.0001 as f32) {
        return rec.Vec3fVec2fF32Result { a: rec.zero_vec3f(), b: rec.zero_vec2f(), c: -1.0 as f32 }
    }
    let ns2: f32 = linalg_shims.vec3_len_sq(ns)
    let weighted: bool = ns2 > 0.0 as f32
    if !(weighted || sample) {
        let medium_result: rec.Vec3fVec2fF32Result = rec.Vec3fVec2fF32Result { a: rec.zero_vec3f(), b: rec.zero_vec2f(), c: 1.0 as f32 / area }
        return medium_result
    }
    let eu: rec.Vec3f = linalg_shims.vec3_sub(p10, p00)
    let ev: rec.Vec3f = linalg_shims.vec3_sub(p01, p00)
    let tx: rec.Vec3f = linalg_shims.vec3_normalize(eu)
    let ty: rec.Vec3f = linalg_shims.vec3_normalize(ev)
    let tz: rec.Vec3f = linalg_shims.vec3_cross(tx, ty)
    let x0: f32 = linalg_shims.vec3_dot(d00, tx)
    let y0: f32 = linalg_shims.vec3_dot(d00, ty)
    let z: f32 = linalg_shims.vec3_dot(d00, tz)
    let absz: f32 = ffi.fabs_f32(z)
    let z0: f32 = -absz
    let width: f32 = linalg_shims.vec3_len(eu)
    let x1: f32 = x0 + width
    let height: f32 = linalg_shims.vec3_len(ev)
    let y1: f32 = y0 + height
    let local00: rec.Vec3f = linalg_shims.vec3_make(x0, y0, z0)
    let local10: rec.Vec3f = linalg_shims.vec3_make(x1, y0, z0)
    let local11: rec.Vec3f = linalg_shims.vec3_make(x1, y1, z0)
    let local01: rec.Vec3f = linalg_shims.vec3_make(x0, y1, z0)
    let angles: rec.RectAngles = rect_angles(local00, local10, local11, local01)
    var uv: rec.Vec2f = rec.zero_vec2f()
    var weight: f32 = 0.0
    if weighted {
        let cos00: f32 = linalg_shims.abs_dot_normal(v00, ns)
        let weight00: f32 = ffi.maxnum_f32(0.01 as f32, cos00)
        mem.store_f32(w, weight00)
        let cos10: f32 = linalg_shims.abs_dot_normal(v10, ns)
        let weight10: f32 = ffi.maxnum_f32(0.01 as f32, cos10)
        mem.store_f32(w + 4, weight10)
        let cos01: f32 = linalg_shims.abs_dot_normal(v01, ns)
        let weight01: f32 = ffi.maxnum_f32(0.01 as f32, cos01)
        mem.store_f32(w + 8, weight01)
        let cos11: f32 = linalg_shims.abs_dot_normal(v11, ns)
        let weight11: f32 = ffi.maxnum_f32(0.01 as f32, cos11)
        mem.store_f32(w + 12, weight11)
        if !sample {
            let rel: rec.Vec3f = linalg_shims.vec3_sub(hit, p)
            let xv: f32 = linalg_shims.vec3_dot(rel, tx)
            let yv: f32 = linalg_shims.vec3_dot(rel, ty)
            let flat: rec.Vec2f = param_uv(hit, p00, eu, ev)
            let unwarped: rec.Vec2f = invert_rect(angles, xv, yv, x0, x1, y0, y1, z0, flat)
            let rev_w: f32 = sampling.bilinear_pdf(unwarped, w)
            let reverse: rec.Vec3fVec2fF32Result = rec.Vec3fVec2fF32Result { a: rec.zero_vec3f(), b: rec.zero_vec2f(), c: rev_w * (1.0 as f32 / area) }
            return reverse
        }
        let warped: rec.Vec2f = sampling.sample_bilinear(u, w)
        let factor: f32 = sampling.bilinear_pdf(warped, w)
        uv = warped
        weight = factor
    } else {
        uv = u
        weight = 1.0 as f32
    }
    let solid: f32 = (((angles.gamma0 + angles.gamma1) + angles.gamma2) + angles.gamma3) - 6.2831855 as f32
    if !(solid > 0.0 as f32) {
        return rec.zero_vec3f_vec2f_f32_result()
    }
    let density: f32 = weight * (1.0 as f32 / solid)
    var pos: rec.Vec3f = rec.zero_vec3f()
    if solid < 0.001 as f32 {
        let ux: rec.Vec3f = linalg_shims.vec3_scale(eu, uv.x)
        let uy: rec.Vec3f = linalg_shims.vec3_scale(ev, uv.y)
        let linx: rec.Vec3f = linalg_shims.vec3_add(p00, ux)
        let base: rec.Vec3f = linalg_shims.vec3_add(linx, uy)
        pos = base
    } else {
        let xy: rec.Vec2f = sample_rect(angles, x0, x1, y0, y1, z0, uv)
        let lx: rec.Vec3f = linalg_shims.vec3_scale(tx, xy.x)
        let ly: rec.Vec3f = linalg_shims.vec3_scale(ty, xy.y)
        let lz: rec.Vec3f = linalg_shims.vec3_scale(tz, z)
        let sumxy: rec.Vec3f = linalg_shims.vec3_add(lx, ly)
        let local: rec.Vec3f = linalg_shims.vec3_add(sumxy, lz)
        let point: rec.Vec3f = linalg_shims.vec3_add(p, local)
        pos = point
    }
    let st: rec.Vec2f = param_uv(pos, p00, eu, ev)
    let r0: rec.Vec3fVec2fF32Result = rec.Vec3fVec2fF32Result { a: pos, b: rec.zero_vec2f(), c: 0.0 }
    let r1: rec.Vec3fVec2fF32Result = vec.with_vec3f_vec2f_f32_result_1(r0, st)
    let result: rec.Vec3fVec2fF32Result = vec.with_vec3f_vec2f_f32_result_2(r1, density)
    return result
}
