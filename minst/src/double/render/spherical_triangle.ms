use abi.calls as ffi
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use render.shapes

// SampleLinear with strictly positive weights.
fn tri_linear(u: f64, a: f64, b: f64) -> f64 {
    let v: f64 = 1.0 - u
    let aa: f64 = a * a
    let right: f64 = u * (b * b)
    let root: f64 = ffi.sqrt_f64((v * aa) + right)
    let den: f64 = a + root
    let result: f64 = ffi.minnum_f64((u * (a + b)) / den, 0.9999999999999999)
    return result
}

// BilinearPDF for the specific corner weights {b,b,a,c}. Both sampled and
// inverted coordinates must use the same density and rounding order.
fn tri_warp_pdf(uv: rec.Vec2f, a: f64, b: f64, c: f64) -> f64 {
    let x: f64 = uv.x
    let y: f64 = uv.y
    let ix: f64 = 1.0 - x
    let iy: f64 = 1.0 - y
    let x0: bool = x >= 0.0
    let x1: bool = x <= 1.0
    let y0: bool = y >= 0.0
    let y1: bool = y <= 1.0
    let in_x: bool = x0 && x1
    let inside: bool = in_x && (y0 && y1)
    let p00: f64 = ix * iy
    let p10: f64 = x * iy
    let p01: f64 = ix * y
    let p11: f64 = x * y
    let lower_right: f64 = p10 * b
    let lower: f64 = (p00 * b) + lower_right
    let partial: f64 = (p01 * a) + lower
    let num: f64 = 4.0 * ((p11 * c) + partial)
    let pdf: f64 = if inside { num / (((b + b) + a) + c) } else { 0.0 }
    return pdf
}

// Round each product separately: the sampled point seeds the shadow ray.
fn tri_dot(a: rec.Vec3f, b: rec.Vec3f) -> f64 {
    let y: f64 = a.y * b.y
    let xy: f64 = (a.x * b.x) + y
    return (a.z * b.z) + xy
}

fn tri_unit(v: rec.Vec3f) -> rec.Vec3f {
    let len2: f64 = tri_dot(v, v)
    let len_value: f64 = ffi.sqrt_f64(len2)
    let den: f64 = if len_value == 0.0 { 1.0 } else { len_value }
    let x: f64 = v.x / den
    let y: f64 = v.y / den
    let z: f64 = v.z / den
    let r0: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, y)
    let r2: rec.Vec3f = vec.with_vec3f_2(r1, z)
    return r2
}

fn chord_asin(x: f64) -> f64 {
    let r: f64 = ffi.lml_sampling_asin_f64(x)
    return r
}

fn tri_angle(a: rec.Vec3f, b: rec.Vec3f) -> f64 {
    let dot: f64 = tri_dot(a, b)
    let obtuse: bool = dot < 0.0
    let sum: rec.Vec3f = linalg_shims.vec3_add(a, b)
    let diff: rec.Vec3f = linalg_shims.vec3_sub(b, a)
    let d: rec.Vec3f = if obtuse { sum } else { diff }
    let len2: f64 = tri_dot(d, d)
    let len_value: f64 = ffi.sqrt_f64(len2)
    let half: f64 = chord_asin(len_value * 0.5)
    let theta: f64 = half + half
    let angle: f64 = if obtuse { 3.141592653589793 - theta } else { theta }
    return angle
}

// Use the same uncontracted projection and interpolation for both arcs.
fn arc(a: rec.Vec3f, c: rec.Vec3f, cos: f64) -> rec.Vec3f {
    let dot: f64 = tri_dot(c, a)
    let neg: f64 = -dot
    let ax: f64 = a.x
    let ay: f64 = a.y
    let az: f64 = a.z
    let ox: f64 = (neg * ax) + c.x
    let oy: f64 = (neg * ay) + c.y
    let oz: f64 = (neg * az) + c.z
    let ortho0: rec.Vec3f = rec.Vec3f { x: ox, y: 0.0, z: 0.0 }
    let ortho1: rec.Vec3f = vec.with_vec3f_1(ortho0, oy)
    let ortho2: rec.Vec3f = vec.with_vec3f_2(ortho1, oz)
    let unit: rec.Vec3f = tri_unit(ortho2)
    let sin: f64 = ffi.lml_safe_sqrt_f64((-cos * cos) + 1.0)
    let px: f64 = cos * ax
    let x: f64 = px + (sin * unit.x)
    let py: f64 = cos * ay
    let y: f64 = py + (sin * unit.y)
    let pz: f64 = cos * az
    let z: f64 = pz + (sin * unit.z)
    let r0: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, y)
    let r2: rec.Vec3f = vec.with_vec3f_2(r1, z)
    return r2
}

// First sample the subtriangle area, then sample the arc b -> c'.
fn sample_direction(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f, alpha: f64, sum: f64, u: rec.Vec2f) -> rec.Vec3f {
    let x: f64 = u.x
    let one_m_x: f64 = 1.0 - x
    let hi: f64 = x * sum
    let ap_pi: f64 = (one_m_x * 3.141592653589793) + hi
    let sc: rec.F64F64Result = ffi.lml_sampling_sincos_f64(alpha)
    let sa: f64 = sc.a
    let ca: f64 = sc.b
    let ap: rec.F64F64Result = ffi.lml_sampling_sincos_f64(ap_pi)
    let sap: f64 = ap.a
    let cap: f64 = ap.b
    let nsa: f64 = -sa
    let s1: f64 = cap * nsa
    let sp: f64 = (sap * ca) + s1
    let c1: f64 = sap * sa
    let cp: f64 = (cap * ca) + c1
    let k1: f64 = cp + ca
    let ab: f64 = tri_dot(a, b)
    let k2: f64 = (nsa * ab) + sp
    let diff: f64 = float_bits.diff_of_products(k2, cp, k1, sp)
    let prod: f64 = float_bits.sum_of_products(k2, sp, k1, cp)
    let num: f64 = (diff * ca) + k2
    let cbp: f64 = float_bits.clampf(num / (prod * sa), -1.0, 1.0)
    let prime: rec.Vec3f = arc(a, c, cbp)
    let dot: f64 = tri_dot(prime, b)
    let extent: f64 = 1.0 - dot
    let w: rec.Vec3f = arc(b, prime, (-u.y * extent) + 1.0)
    return w
}

// Recover a point on the planar face for UV interpolation and alpha masking.
fn barycentrics(w: rec.Vec3f, p: rec.Vec3f, v0: rec.Vec3f, v1: rec.Vec3f, v2: rec.Vec3f) -> rec.Vec3f {
    let e1: rec.Vec3f = linalg_shims.vec3_sub(v1, v0)
    let e2: rec.Vec3f = linalg_shims.vec3_sub(v2, v0)
    let s1: rec.Vec3f = linalg_shims.vec3_cross(w, e2)
    let div: f64 = tri_dot(s1, e1)
    if !(div < 0.0 || div > 0.0) {
        return rec.Vec3f { x: 0.3333333333333333, y: 0.3333333333333333, z: 0.3333333333333333 }
    }
    let rd: f64 = 1.0 / div
    let s: rec.Vec3f = linalg_shims.vec3_sub(p, v0)
    let s2: rec.Vec3f = linalg_shims.vec3_cross(s, e1)
    let b1n: f64 = tri_dot(s, s1)
    let b2n: f64 = tri_dot(w, s2)
    let b1r: f64 = b1n * rd
    let b2r: f64 = b2n * rd
    let b1: f64 = float_bits.clampf(b1r, 0.0, 1.0)
    let b2: f64 = float_bits.clampf(b2r, 0.0, 1.0)
    let sum: f64 = b1 + b2
    var x: f64 = 0.0
    var y: f64 = 0.0
    if sum > 1.0 {
        let bx: f64 = b1 / sum
        let by: f64 = b2 / (bx + b2)
        x = bx
        y = by
    } else {
        x = b1
        y = b2
    }
    let r0: rec.Vec3f = rec.Vec3f { x: (1.0 - x) - y, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, x)
    let r: rec.Vec3f = vec.with_vec3f_2(r1, y)
    return r
}

// Recover the warped square coordinates at a known BSDF/phase-function hit.
fn invert_direction(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f, w: rec.Vec3f, n_ab: rec.Vec3f, ca: rec.Vec3f, alpha: f64, area: f64) -> rec.Vec2f {
    let bw: rec.Vec3f = linalg_shims.vec3_cross(b, w)
    let raw: rec.Vec3f = linalg_shims.vec3_cross(bw, ca)
    let unit: rec.Vec3f = linalg_shims.vec3_normalize(raw)
    let ac: rec.Vec3f = linalg_shims.vec3_add(a, c)
    let side: f64 = linalg_shims.vec3_dot(unit, ac)
    let flip: bool = side < 0.0
    let neg: rec.Vec3f = linalg_shims.vec3_neg(unit)
    let cp: rec.Vec3f = if flip { neg } else { unit }
    let dot: f64 = linalg_shims.vec3_dot(a, cp)
    var x: f64 = 0.0
    if dot > 0.9999984502792358 {
        x = 0.0
    } else {
        let cpb: rec.Vec3f = linalg_shims.vec3_cross(cp, b)
        let acp: rec.Vec3f = linalg_shims.vec3_cross(a, cp)
        let len0: f64 = linalg_shims.vec3_len_sq(cpb)
        let len1: f64 = linalg_shims.vec3_len_sq(acp)
        let ok0: bool = len0 > 0.0
        if !(ok0 && (len1 > 0.0)) {
            return rec.Vec2f { x: 0.5, y: 0.5 }
        }
        let n_cpb: rec.Vec3f = linalg_shims.vec3_normalize(cpb)
        let n_acp: rec.Vec3f = linalg_shims.vec3_normalize(acp)
        let m_cpb: rec.Vec3f = linalg_shims.vec3_neg(n_cpb)
        let beta: f64 = linalg_shims.angle_between_unit_vectors_rad(n_ab, n_cpb)
        let gamma: f64 = linalg_shims.angle_between_unit_vectors_rad(n_acp, m_cpb)
        let ratio: f64 = (((alpha + beta) + gamma) - 3.141592653589793) / area
        x = ratio
    }
    let wb: f64 = linalg_shims.vec3_dot(w, b)
    let pb: f64 = linalg_shims.vec3_dot(cp, b)
    let num: f64 = 1.0 - wb
    let y: f64 = num / (1.0 - pb)
    let u0: f64 = float_bits.clampf(x, 0.0, 1.0)
    let u1: f64 = float_bits.clampf(y, 0.0, 1.0)
    let r0: rec.Vec2f = rec.Vec2f { x: u0, y: 0.0 }
    let r: rec.Vec2f = vec.with_vec2f_1(r0, u1)
    return r
}

// Return {barycentrics, conditional density in sr^-1}. Zero density asks
// BOTH strategies to use uniform area, never a spherical sample with an
// area PDF. Query mode consumes wi (unit, known hit) instead of u.
pub fn tri_spherical(mesh: usize, face: i32, p: rec.Vec3f, ns: rec.Vec3f, u: rec.Vec2f, wi: rec.Vec3f, sample: bool) -> rec.Vec3fF64Result {
    let v: rec.Vec3fArray3 = shapes.tri_vertices(mesh, face)
    let v0: rec.Vec3f = v.item0
    let v1: rec.Vec3f = v.item1
    let v2: rec.Vec3f = v.item2
    let d0: rec.Vec3f = linalg_shims.vec3_sub(v0, p)
    let d1: rec.Vec3f = linalg_shims.vec3_sub(v1, p)
    let d2: rec.Vec3f = linalg_shims.vec3_sub(v2, p)
    let a: rec.Vec3f = tri_unit(d0)
    let b: rec.Vec3f = tri_unit(d1)
    let c: rec.Vec3f = tri_unit(d2)
    let bc: rec.Vec3f = linalg_shims.vec3_cross(b, c)
    let det: f64 = linalg_shims.vec3_dot(a, bc)
    let dot0: f64 = linalg_shims.vec3_dot(a, b)
    let dot1: f64 = linalg_shims.vec3_dot(a, c)
    let dot2: f64 = linalg_shims.vec3_dot(b, c)
    let half: f64 = ffi.lml_atan2(det, ((1.0 + dot0) + dot1) + dot2)
    let omega: f64 = ffi.fabs_f64(2.0 * half)
    let large: bool = omega >= 0.0003000000142492354
    if !(large && (omega <= 6.21999979019165)) {
        return rec.zero_vec3f_f64_result()
    }
    let ab: rec.Vec3f = linalg_shims.vec3_cross(a, b)
    let ca: rec.Vec3f = linalg_shims.vec3_cross(c, a)
    let n_ab: rec.Vec3f = tri_unit(ab)
    let n_bc: rec.Vec3f = tri_unit(bc)
    let n_ca: rec.Vec3f = tri_unit(ca)
    let m_ab: rec.Vec3f = linalg_shims.vec3_neg(n_ab)
    let m_bc: rec.Vec3f = linalg_shims.vec3_neg(n_bc)
    let m_ca: rec.Vec3f = linalg_shims.vec3_neg(n_ca)
    let alpha: f64 = tri_angle(n_ab, m_ca)
    let beta: f64 = tri_angle(n_bc, m_ab)
    let gamma: f64 = tri_angle(n_ca, m_bc)
    let sum: f64 = (alpha + beta) + gamma
    let area: f64 = sum - 3.141592653589793
    if !(area > 0.0) {
        return rec.zero_vec3f_f64_result()
    }
    let n2: f64 = linalg_shims.vec3_len_sq(ns)
    var square: rec.Vec2f = rec.zero_vec2f()
    var factor: f64 = 0.0
    if n2 > 0.0 {
        let da: f64 = linalg_shims.dot_normal(a, ns)
        let db: f64 = linalg_shims.dot_normal(b, ns)
        let dc: f64 = linalg_shims.dot_normal(c, ns)
        let aa: f64 = ffi.fabs_f64(da)
        let bb: f64 = ffi.fabs_f64(db)
        let cc: f64 = ffi.fabs_f64(dc)
        let wa: f64 = ffi.maxnum_f64(aa, 0.01)
        let wb: f64 = ffi.maxnum_f64(bb, 0.01)
        let wc: f64 = ffi.maxnum_f64(cc, 0.01)
        var uv: rec.Vec2f = rec.zero_vec2f()
        if sample {
            let bottom: f64 = wb + wb
            let sy: f64 = tri_linear(u.y, bottom, wa + wc)
            let base_w: f64 = (1.0 - sy) * wb
            let left: f64 = (sy * wa) + base_w
            let sx: f64 = tri_linear(u.x, left, (sy * wc) + base_w)
            let s0: rec.Vec2f = rec.Vec2f { x: sx, y: 0.0 }
            let s: rec.Vec2f = vec.with_vec2f_1(s0, sy)
            uv = s
        } else {
            let q: rec.Vec2f = invert_direction(a, b, c, wi, n_ab, ca, alpha, area)
            uv = q
        }
        let pw: f64 = tri_warp_pdf(uv, wa, wb, wc)
        square = uv
        factor = pw
    } else {
        square = u
        factor = 1.0
    }
    let pdf: f64 = factor * (1.0 / (if sample { area } else { omega }))
    var coords: rec.Vec3f = rec.zero_vec3f()
    if sample {
        let dir: rec.Vec3f = sample_direction(a, b, c, alpha, sum, square)
        let bary: rec.Vec3f = barycentrics(dir, p, v0, v1, v2)
        coords = bary
    } else {
        coords = rec.zero_vec3f()
    }
    let r0: rec.Vec3fF64Result = rec.Vec3fF64Result { a: coords, b: 0.0 }
    let r: rec.Vec3fF64Result = vec.with_vec3f_f64_result_1(r0, pdf)
    return r
}
