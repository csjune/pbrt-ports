use abi.calls as ffi
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use render.shapes
use std.native as mem

// SampleLinear with strictly positive weights.
fn tri_linear(u: f32, a: f32, b: f32) -> f32 {
    let v: f32 = 1.0 as f32 - u
    let aa: f32 = a * a
    let right: f32 = u * (b * b)
    let root: f32 = ffi.sqrt_f32((v * aa) + right)
    let den: f32 = a + root
    let result: f32 = ffi.minnum_f32((u * (a + b)) / den, 0.99999994 as f32)
    return result
}

// BilinearPDF for the specific corner weights {b,b,a,c}. Both sampled and
// inverted coordinates must use the same density and rounding order.
fn tri_warp_pdf(uv: rec.Vec2f, a: f32, b: f32, c: f32) -> f32 {
    let x: f32 = uv.x
    let y: f32 = uv.y
    let ix: f32 = 1.0 as f32 - x
    let iy: f32 = 1.0 as f32 - y
    let x0: bool = x >= 0.0 as f32
    let x1: bool = x <= 1.0 as f32
    let y0: bool = y >= 0.0 as f32
    let y1: bool = y <= 1.0 as f32
    let in_x: bool = x0 && x1
    let inside: bool = in_x && (y0 && y1)
    let p00: f32 = ix * iy
    let p10: f32 = x * iy
    let p01: f32 = ix * y
    let p11: f32 = x * y
    let lower_right: f32 = p10 * b
    let lower: f32 = (p00 * b) + lower_right
    let partial: f32 = (p01 * a) + lower
    let num: f32 = 4.0 as f32 * ((p11 * c) + partial)
    let pdf: f32 = if inside { num / (((b + b) + a) + c) } else { 0.0 as f32 }
    return pdf
}

// Round each product separately: the sampled point seeds the shadow ray.
fn tri_dot(a: rec.Vec3f, b: rec.Vec3f) -> f32 {
    let y: f32 = a.y * b.y
    let xy: f32 = (a.x * b.x) + y
    return (a.z * b.z) + xy
}

fn tri_unit(v: rec.Vec3f) -> rec.Vec3f {
    let len2: f32 = tri_dot(v, v)
    let len_value: f32 = ffi.sqrt_f32(len2)
    let den: f32 = if len_value == 0.0 as f32 { 1.0 as f32 } else { len_value }
    let x: f32 = v.x / den
    let y: f32 = v.y / den
    let z: f32 = v.z / den
    let r0: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, y)
    let r2: rec.Vec3f = vec.with_vec3f_2(r1, z)
    return r2
}

// Half a unit chord is in [0, sqrt(1/2)] after the obtuse-angle fold.
// fdlibm half-angle reduction (c/LICENSES/fdlibm.txt), CPU libm FP32
// polynomial. Keep the separate roundings, including the split root.
fn chord_asin(x: f32) -> f32 {
    let small: bool = x < 0.5 as f32
    let sq: f32 = x * x
    let t: f32 = if small { sq } else { (1.0 as f32 - x) * 0.5 as f32 }
    let p1: f32 = (t * ((t * 0.042166308 as f32) + 0.024179514 as f32)) + 0.045470376 as f32
    let r: f32 = t * ((t * ((t * p1) + 0.074952975 as f32)) + 0.16666752 as f32)
    if small {
        return x + (x * r)
    }
    let root: f32 = ffi.sqrt_f32(t)
    let hi: f32 = mem.f32_from_bits((mem.f32_bits(root) as i32 & - 4096) as u32)
    let rem: f32 = t - (hi * hi)
    let lo: f32 = rem / (root + hi)
    let product: f32 = (root + root) * r
    let corr: f32 = product - (-4.371139e-8 as f32 - (lo + lo))
    return 0.7853982 as f32 - (corr - (0.7853982 as f32 - (hi + hi)))
}

fn tri_angle(a: rec.Vec3f, b: rec.Vec3f) -> f32 {
    let dot: f32 = tri_dot(a, b)
    let obtuse: bool = dot < 0.0 as f32
    let sum: rec.Vec3f = linalg_shims.vec3_add(a, b)
    let diff: rec.Vec3f = linalg_shims.vec3_sub(b, a)
    let d: rec.Vec3f = if obtuse { sum } else { diff }
    let len2: f32 = tri_dot(d, d)
    let len_value: f32 = ffi.sqrt_f32(len2)
    let half: f32 = chord_asin(len_value * 0.5 as f32)
    let theta: f32 = half + half
    let angle: f32 = if obtuse { 3.1415927 as f32 - theta } else { theta }
    return angle
}

// Use the same uncontracted projection and interpolation for both arcs.
fn arc(a: rec.Vec3f, c: rec.Vec3f, cos: f32) -> rec.Vec3f {
    let dot: f32 = tri_dot(c, a)
    let neg: f32 = -dot
    let ax: f32 = a.x
    let ay: f32 = a.y
    let az: f32 = a.z
    let ox: f32 = (neg * ax) + c.x
    let oy: f32 = (neg * ay) + c.y
    let oz: f32 = (neg * az) + c.z
    let ortho0: rec.Vec3f = rec.Vec3f { x: ox, y: 0.0, z: 0.0 }
    let ortho1: rec.Vec3f = vec.with_vec3f_1(ortho0, oy)
    let ortho2: rec.Vec3f = vec.with_vec3f_2(ortho1, oz)
    let unit: rec.Vec3f = tri_unit(ortho2)
    let sin: f32 = ffi.lml_safe_sqrtf((-cos * cos) + 1.0 as f32)
    let px: f32 = cos * ax
    let x: f32 = px + (sin * unit.x)
    let py: f32 = cos * ay
    let y: f32 = py + (sin * unit.y)
    let pz: f32 = cos * az
    let z: f32 = pz + (sin * unit.z)
    let r0: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, y)
    let r2: rec.Vec3f = vec.with_vec3f_2(r1, z)
    return r2
}

// First sample the subtriangle area, then sample the arc b -> c'.
fn sample_direction(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f, alpha: f32, sum: f32, u: rec.Vec2f) -> rec.Vec3f {
    let x: f32 = u.x
    let one_m_x: f32 = 1.0 as f32 - x
    let hi: f32 = x * sum
    let ap_pi: f32 = (one_m_x * 3.1415927 as f32) + hi
    let sc: rec.F32F32Result = ffi.lml_sampling_sincosf(alpha)
    let sa: f32 = sc.a
    let ca: f32 = sc.b
    let ap: rec.F32F32Result = ffi.lml_sampling_sincosf(ap_pi)
    let sap: f32 = ap.a
    let cap: f32 = ap.b
    let nsa: f32 = -sa
    let s1: f32 = cap * nsa
    let sp: f32 = (sap * ca) + s1
    let c1: f32 = sap * sa
    let cp: f32 = (cap * ca) + c1
    let k1: f32 = cp + ca
    let ab: f32 = tri_dot(a, b)
    let k2: f32 = (nsa * ab) + sp
    let diff: f32 = float_bits.diff_of_products(k2, cp, k1, sp)
    let prod: f32 = float_bits.sum_of_products(k2, sp, k1, cp)
    let num: f32 = (diff * ca) + k2
    let cbp: f32 = float_bits.clampf(num / (prod * sa), -1.0 as f32, 1.0 as f32)
    let prime: rec.Vec3f = arc(a, c, cbp)
    let dot: f32 = tri_dot(prime, b)
    let extent: f32 = 1.0 as f32 - dot
    let w: rec.Vec3f = arc(b, prime, (-u.y * extent) + 1.0 as f32)
    return w
}

// Recover a point on the planar face for UV interpolation and alpha masking.
fn barycentrics(w: rec.Vec3f, p: rec.Vec3f, v0: rec.Vec3f, v1: rec.Vec3f, v2: rec.Vec3f) -> rec.Vec3f {
    let e1: rec.Vec3f = linalg_shims.vec3_sub(v1, v0)
    let e2: rec.Vec3f = linalg_shims.vec3_sub(v2, v0)
    let s1: rec.Vec3f = linalg_shims.vec3_cross(w, e2)
    let div: f32 = tri_dot(s1, e1)
    if !(div < 0.0 as f32 || div > 0.0 as f32) {
        return rec.Vec3f { x: 0.33333334 as f32, y: 0.33333334 as f32, z: 0.33333334 as f32 }
    }
    let rd: f32 = 1.0 as f32 / div
    let s: rec.Vec3f = linalg_shims.vec3_sub(p, v0)
    let s2: rec.Vec3f = linalg_shims.vec3_cross(s, e1)
    let b1n: f32 = tri_dot(s, s1)
    let b2n: f32 = tri_dot(w, s2)
    let b1r: f32 = b1n * rd
    let b2r: f32 = b2n * rd
    let b1: f32 = float_bits.clampf(b1r, 0.0 as f32, 1.0 as f32)
    let b2: f32 = float_bits.clampf(b2r, 0.0 as f32, 1.0 as f32)
    let sum: f32 = b1 + b2
    var x: f32 = 0.0
    var y: f32 = 0.0
    if sum > 1.0 as f32 {
        let bx: f32 = b1 / sum
        let by: f32 = b2 / (bx + b2)
        x = bx
        y = by
    } else {
        x = b1
        y = b2
    }
    let r0: rec.Vec3f = rec.Vec3f { x: (1.0 as f32 - x) - y, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, x)
    let r: rec.Vec3f = vec.with_vec3f_2(r1, y)
    return r
}

// Recover the warped square coordinates at a known BSDF/phase-function hit.
fn invert_direction(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f, w: rec.Vec3f, n_ab: rec.Vec3f, ca: rec.Vec3f, alpha: f32, area: f32) -> rec.Vec2f {
    let bw: rec.Vec3f = linalg_shims.vec3_cross(b, w)
    let raw: rec.Vec3f = linalg_shims.vec3_cross(bw, ca)
    let unit: rec.Vec3f = linalg_shims.vec3_normalize(raw)
    let ac: rec.Vec3f = linalg_shims.vec3_add(a, c)
    let side: f32 = linalg_shims.vec3_dot(unit, ac)
    let flip: bool = side < 0.0 as f32
    let neg: rec.Vec3f = linalg_shims.vec3_neg(unit)
    let cp: rec.Vec3f = if flip { neg } else { unit }
    let dot: f32 = linalg_shims.vec3_dot(a, cp)
    var x: f32 = 0.0
    if dot > 0.99999845 as f32 {
        x = 0.0 as f32
    } else {
        let cpb: rec.Vec3f = linalg_shims.vec3_cross(cp, b)
        let acp: rec.Vec3f = linalg_shims.vec3_cross(a, cp)
        let len0: f32 = linalg_shims.vec3_len_sq(cpb)
        let len1: f32 = linalg_shims.vec3_len_sq(acp)
        let ok0: bool = len0 > 0.0 as f32
        if !(ok0 && (len1 > 0.0 as f32)) {
            return rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }
        }
        let n_cpb: rec.Vec3f = linalg_shims.vec3_normalize(cpb)
        let n_acp: rec.Vec3f = linalg_shims.vec3_normalize(acp)
        let m_cpb: rec.Vec3f = linalg_shims.vec3_neg(n_cpb)
        let beta: f32 = linalg_shims.angle_between_unit_vectors_rad(n_ab, n_cpb)
        let gamma: f32 = linalg_shims.angle_between_unit_vectors_rad(n_acp, m_cpb)
        let ratio: f32 = (((alpha + beta) + gamma) - 3.1415927 as f32) / area
        x = ratio
    }
    let wb: f32 = linalg_shims.vec3_dot(w, b)
    let pb: f32 = linalg_shims.vec3_dot(cp, b)
    let num: f32 = 1.0 as f32 - wb
    let y: f32 = num / (1.0 as f32 - pb)
    let u0: f32 = float_bits.clampf(x, 0.0 as f32, 1.0 as f32)
    let u1: f32 = float_bits.clampf(y, 0.0 as f32, 1.0 as f32)
    let r0: rec.Vec2f = rec.Vec2f { x: u0, y: 0.0 }
    let r: rec.Vec2f = vec.with_vec2f_1(r0, u1)
    return r
}

// Return {barycentrics, conditional density in sr^-1}. Zero density asks
// BOTH strategies to use uniform area, never a spherical sample with an
// area PDF. Query mode consumes wi (unit, known hit) instead of u.
pub fn tri_spherical(mesh: usize, face: i32, p: rec.Vec3f, ns: rec.Vec3f, u: rec.Vec2f, wi: rec.Vec3f, sample: bool) -> rec.Vec3fF32Result {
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
    let det: f32 = linalg_shims.vec3_dot(a, bc)
    let dot0: f32 = linalg_shims.vec3_dot(a, b)
    let dot1: f32 = linalg_shims.vec3_dot(a, c)
    let dot2: f32 = linalg_shims.vec3_dot(b, c)
    let half: f32 = ffi.lml_atan2f(det, ((1.0 as f32 + dot0) + dot1) + dot2)
    let omega: f32 = ffi.fabs_f32(2.0 as f32 * half)
    let large: bool = omega >= 0.0003 as f32
    if !(large && (omega <= 6.22 as f32)) {
        return rec.zero_vec3f_f32_result()
    }
    let ab: rec.Vec3f = linalg_shims.vec3_cross(a, b)
    let ca: rec.Vec3f = linalg_shims.vec3_cross(c, a)
    let n_ab: rec.Vec3f = tri_unit(ab)
    let n_bc: rec.Vec3f = tri_unit(bc)
    let n_ca: rec.Vec3f = tri_unit(ca)
    let m_ab: rec.Vec3f = linalg_shims.vec3_neg(n_ab)
    let m_bc: rec.Vec3f = linalg_shims.vec3_neg(n_bc)
    let m_ca: rec.Vec3f = linalg_shims.vec3_neg(n_ca)
    let alpha: f32 = tri_angle(n_ab, m_ca)
    let beta: f32 = tri_angle(n_bc, m_ab)
    let gamma: f32 = tri_angle(n_ca, m_bc)
    let sum: f32 = (alpha + beta) + gamma
    let area: f32 = sum - 3.1415927 as f32
    if !(area > 0.0 as f32) {
        return rec.zero_vec3f_f32_result()
    }
    let n2: f32 = linalg_shims.vec3_len_sq(ns)
    var square: rec.Vec2f = rec.zero_vec2f()
    var factor: f32 = 0.0
    if n2 > 0.0 as f32 {
        let da: f32 = linalg_shims.dot_normal(a, ns)
        let db: f32 = linalg_shims.dot_normal(b, ns)
        let dc: f32 = linalg_shims.dot_normal(c, ns)
        let aa: f32 = ffi.fabs_f32(da)
        let bb: f32 = ffi.fabs_f32(db)
        let cc: f32 = ffi.fabs_f32(dc)
        let wa: f32 = ffi.maxnum_f32(aa, 0.01 as f32)
        let wb: f32 = ffi.maxnum_f32(bb, 0.01 as f32)
        let wc: f32 = ffi.maxnum_f32(cc, 0.01 as f32)
        var uv: rec.Vec2f = rec.zero_vec2f()
        if sample {
            let bottom: f32 = wb + wb
            let sy: f32 = tri_linear(u.y, bottom, wa + wc)
            let base_w: f32 = (1.0 as f32 - sy) * wb
            let left: f32 = (sy * wa) + base_w
            let sx: f32 = tri_linear(u.x, left, (sy * wc) + base_w)
            let s0: rec.Vec2f = rec.Vec2f { x: sx, y: 0.0 }
            let s: rec.Vec2f = vec.with_vec2f_1(s0, sy)
            uv = s
        } else {
            let q: rec.Vec2f = invert_direction(a, b, c, wi, n_ab, ca, alpha, area)
            uv = q
        }
        let pw: f32 = tri_warp_pdf(uv, wa, wb, wc)
        square = uv
        factor = pw
    } else {
        square = u
        factor = 1.0 as f32
    }
    let base: f32 = if sample { area } else { omega }
    let pdf: f32 = factor * (1.0 as f32 / base)
    var coords: rec.Vec3f = rec.zero_vec3f()
    if sample {
        let dir: rec.Vec3f = sample_direction(a, b, c, alpha, sum, square)
        let bary: rec.Vec3f = barycentrics(dir, p, v0, v1, v2)
        coords = bary
    } else {
        coords = rec.zero_vec3f()
    }
    let r0: rec.Vec3fF32Result = rec.Vec3fF32Result { a: coords, b: 0.0 }
    let r: rec.Vec3fF32Result = vec.with_vec3f_f32_result_1(r0, pdf)
    return r
}
