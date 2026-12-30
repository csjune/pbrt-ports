use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use std.native as mem
use tables.storage as data

// A Point3fi is reconstructed from outward-rounded bounds at each space
// change. Its Error() is half their width, not the input radius.
pub fn point_bounds(p: rec.Vec3f, e: rec.Vec3f) -> rec.Vec3fVec3fResult {
    let i0: rec.Interval = float_bits.interval_from_err(p.x, e.x)
    let i1: rec.Interval = float_bits.interval_from_err(p.y, e.y)
    let i2: rec.Interval = float_bits.interval_from_err(p.z, e.z)
    let r: rec.Vec3fVec3fResult = point_intervals(i0, i1, i2)
    return r
}

pub fn point_intervals(i0: rec.Interval, i1: rec.Interval, i2: rec.Interval) -> rec.Vec3fVec3fResult {
    let m0: f64 = (i0.lo + i0.hi) * 0.5
    let err0: f64 = (i0.hi - i0.lo) * 0.5
    let m1: f64 = (i1.lo + i1.hi) * 0.5
    let err1: f64 = (i1.hi - i1.lo) * 0.5
    let m2: f64 = (i2.lo + i2.hi) * 0.5
    let err2: f64 = (i2.hi - i2.lo) * 0.5
    let mid: rec.Vec3f = vec3_make(m0, m1, m2)
    let err_value: rec.Vec3f = vec3_make(err0, err1, err2)
    let r0: rec.Vec3fVec3fResult = rec.Vec3fVec3fResult { a: mid, b: rec.zero_vec3f() }
    let r: rec.Vec3fVec3fResult = vec.with_vec3f_vec3f_result_1(r0, err_value)
    return r
}

pub fn vec3_make(x: f64, y: f64, z: f64) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_vec3_make_f64(x, y, z)
    return r
}

pub fn vec3_add(a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_vec3_add_f64(a, b)
    return r
}

pub fn vec3_sub(a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_vec3_sub_f64(a, b)
    return r
}

pub fn vec3_scale(a: rec.Vec3f, s: f64) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_vec3_scale_f64(a, s)
    return r
}

pub fn vec3_neg(a: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_vec3_neg_f64(a)
    return r
}

pub fn vec3_dot(a: rec.Vec3f, b: rec.Vec3f) -> f64 {
    let r: f64 = shading_dot(a, b)
    return r
}

pub fn vec3_abs_dot(a: rec.Vec3f, b: rec.Vec3f) -> f64 {
    let d: f64 = shading_dot(a, b)
    let r: f64 = ffi.fabs_f64(d)
    return r
}

pub fn vec3_cross(a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let ax: f64 = a.x
    let ay: f64 = a.y
    let az: f64 = a.z
    let bx: f64 = b.x
    let by: f64 = b.y
    let bz: f64 = b.z
    let x: f64 = float_bits.diff_of_products(ay, bz, az, by)
    let y: f64 = float_bits.diff_of_products(az, bx, ax, bz)
    let z: f64 = float_bits.diff_of_products(ax, by, ay, bx)
    let r: rec.Vec3f = vec3_make(x, y, z)
    return r
}

pub fn vec3_len_sq(a: rec.Vec3f) -> f64 {
    let r: f64 = shading_dot(a, a)
    return r
}

// SetShadingGeometry scales both tangents together. The largest finite
// double needs at most 38 divisions. This also bounds infinite inputs
// without rejecting finite tangents whose squared lengths overflow.
pub fn shading_tangents(u: rec.Vec3f, v: rec.Vec3f) -> rec.Vec3fVec3fResult {
    let limit: f64 = 1e16 as f32 as f64
    let divisor: f64 = 1e8 as f64
    var du: rec.Vec3f = u
    var dv: rec.Vec3f = v
    var i: i32 = 0
    while i < 38 && (vec3_len_sq(du) > limit || vec3_len_sq(dv) > limit) {
        du = vec3_make(du.x / divisor, du.y / divisor, du.z / divisor)
        dv = vec3_make(dv.x / divisor, dv.y / divisor, dv.z / divisor)
        i = i + 1
    }
    return rec.Vec3fVec3fResult { a: du, b: dv }
}

pub fn vec3_len(a: rec.Vec3f) -> f64 {
    let sq: f64 = vec3_len_sq(a)
    let r: f64 = ffi.sqrt_f64(sq)
    return r
}

pub fn vec3_normalize(a: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = shading_normalize(a)
    return r
}

pub fn vec3_face_forward(v: rec.Vec3f, ref: rec.Vec3f) -> rec.Vec3f {
    let d: f64 = dot_normal(v, ref)
    let flip: bool = d < 0.0
    let neg: rec.Vec3f = vec3_neg(v)
    let r: rec.Vec3f = if flip { neg } else { v }
    return r
}

pub fn orthonormal_basis_from_unit_vector(v1: rec.Vec3f, out_v2: usize, out_v3: usize) {
    ffi.lml_orthonormal_basis_from_unit_vector_f64(v1, out_v2, out_v3)
}

pub fn angle_between_unit_vectors_rad(v1: rec.Vec3f, v2: rec.Vec3f) -> f64 {
    let obtuse = vec3_dot(v1, v2) < 0.0
    let chord = if obtuse { vec3_add(v1, v2) } else { vec3_sub(v2, v1) }
    let half = ffi.lml_safe_asin_f64(vec3_len(chord) * 0.5)
    let angle = half + half
    return if obtuse { 3.141592653589793 - angle } else { angle }
}

pub fn frame_from_unit_z(z: rec.Vec3f) -> rec.Frame {
    let r: rec.Frame = ffi.lml_frame_from_unit_z_f64(z)
    return r
}

// The local frame uses ordinary vector dots, not the compensated normal dot.
pub fn shading_dot(v: rec.Vec3f, a: rec.Vec3f) -> f64 {
    let px: f64 = v.x * a.x
    let py: f64 = v.y * a.y
    let pz: f64 = v.z * a.z
    return (px + py) + pz
}

// v4 LengthSquared rounds x*x + y*y + z*z separately in traversal and shading.
pub fn shading_normalize(v: rec.Vec3f) -> rec.Vec3f {
    let x: f64 = v.x
    let y: f64 = v.y
    let z: f64 = v.z
    let l2: f64 = shading_dot(v, v)
    let l: f64 = ffi.sqrt_f64(l2)
    let positive: bool = l > 0.0
    if !(positive && (l < mem.f64_from_bits(0x7ff0000000000000))) {
        return rec.zero_vec3f()
    }
    let nx: f64 = x / l
    let ny: f64 = y / l
    let r: rec.Vec3f = vec3_make(nx, ny, z / l)
    return r
}

// v4's Vector3f/Normal3f overload compensates the Y/Z sum. Do not use
// this for Vector3f/Vector3f projections into a local frame.
pub fn dot_normal(v: rec.Vec3f, n: rec.Vec3f) -> f64 {
    let vz: f64 = v.z
    let nz: f64 = n.z
    let zz: f64 = nz * vz
    let err_value: f64 = ffi.fma_f64(nz, vz, -zz)
    let sum: f64 = ffi.fma_f64(n.y, v.y, zz)
    let d: f64 = ffi.fma_f64(n.x, v.x, sum + err_value)
    return d
}

pub fn abs_dot_normal(v: rec.Vec3f, n: rec.Vec3f) -> f64 {
    let d: f64 = dot_normal(v, n)
    let r: f64 = ffi.fabs_f64(d)
    return r
}

// BSDF::LocalToRender rounds the tangent product before adding the
// bitangent and normal products in the reference CPU build.
pub fn bsdf_from_local(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let x: f64 = v.x
    let y: f64 = v.y
    let z: f64 = v.z
    let px: f64 = x * fr.x.x
    let qx: f64 = px + (y * fr.y.x)
    let rx: f64 = qx + (z * fr.z.x)
    let py: f64 = x * fr.x.y
    let qy: f64 = py + (y * fr.y.y)
    let ry: f64 = qy + (z * fr.z.y)
    let pz: f64 = x * fr.x.z
    let qz: f64 = pz + (y * fr.y.z)
    let r: rec.Vec3f = vec3_make(rx, ry, qz + (z * fr.z.z))
    return r
}

// In the camera and BSDF frames, keep the same rounded products as
// the CPU reference before adding each term of the projection.
pub fn frame_to_local_unfused(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let x: f64 = shading_dot(v, fr.x)
    let y: f64 = shading_dot(v, fr.y)
    let z: f64 = shading_dot(v, fr.z)
    let r: rec.Vec3f = vec3_make(x, y, z)
    return r
}

pub fn bsdf_to_local(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = frame_to_local_unfused(fr, v)
    return r
}

pub fn bsdf_to_local_f_wi(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = bsdf_to_local(fr, v)
    return r
}

pub fn bsdf_to_local_pdf_wo(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = bsdf_to_local(fr, v)
    return r
}

pub fn bsdf_to_local_pdf_wi(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = bsdf_to_local(fr, v)
    return r
}

// BSDF::BSDF and NormalMap use FromXZ(Normalize(dpdu), ns). Rebuilding
// the tangent from y changes the local direction hashed by layered walks.
pub fn shading_frame(dpdu: rec.Vec3f, ns: rec.Vec3f) -> rec.Frame {
    let length2: f64 = shading_dot(dpdu, dpdu)
    if length2 > 0.0 {
        let length: f64 = ffi.sqrt_f64(length2)
        let x0: f64 = dpdu.x / length
        let x1: f64 = dpdu.y / length
        let x: rec.Vec3f = vec3_make(x0, x1, dpdu.z / length)
        let y: rec.Vec3f = vec3_cross(ns, x)
        let y2: f64 = vec3_len_sq(y)
        if y2 > 0.0 {
            let fr0: rec.Frame = rec.Frame { x, y: rec.zero_vec3f(), z: rec.zero_vec3f() }
            let fr1: rec.Frame = vec.with_frame_1(fr0, y)
            let fr: rec.Frame = vec.with_frame_2(fr1, ns)
            return fr
        }
    }
    let fallback: rec.Frame = frame_from_unit_z(ns)
    return fallback
}

// A row of RotateFromTo(from, to). Apply the two reflections in the
// reference matrix order; a generic Frame::FromZ rotates the footprint.
fn rotation_row(unit: rec.Vec3f, u: rec.Vec3f, v: rec.Vec3f, ui: f64, vi: f64, a: f64, b: f64, c: f64) -> rec.Vec3f {
    let au: f64 = a * ui
    let bv: f64 = b * vi
    let cv: f64 = c * vi
    let t0: rec.Vec3f = vec3_scale(u, au)
    let t1: rec.Vec3f = vec3_scale(v, bv)
    let t2: rec.Vec3f = vec3_scale(u, cv)
    let r0: rec.Vec3f = vec3_sub(unit, t0)
    let r1: rec.Vec3f = vec3_sub(r0, t1)
    let r: rec.Vec3f = vec3_add(r1, t2)
    return r
}

pub fn rotate_from_to_rows(from: rec.Vec3f, to: rec.Vec3f) -> rec.Frame {
    let x: rec.Vec3f = vec3_make(1.0, 0.0, 0.0)
    let y: rec.Vec3f = vec3_make(0.0, 1.0, 0.0)
    let z: rec.Vec3f = vec3_make(0.0, 0.0, 1.0)
    let ax: f64 = ffi.fabs_f64(from.x)
    let ay: f64 = ffi.fabs_f64(from.y)
    let bx: f64 = ffi.fabs_f64(to.x)
    let by: f64 = ffi.fabs_f64(to.y)
    let ax_ok: bool = ax < 0.7200000286102295
    let bx_ok: bool = bx < 0.7200000286102295
    let ay_ok: bool = ay < 0.7200000286102295
    let by_ok: bool = by < 0.7200000286102295
    let use_x: bool = ax_ok && bx_ok
    let yz: rec.Vec3f = if ay_ok && by_ok { y } else { z }
    let refl: rec.Vec3f = if use_x { x } else { yz }
    let u: rec.Vec3f = vec3_sub(refl, from)
    let v: rec.Vec3f = vec3_sub(refl, to)
    let uu: f64 = vec3_len_sq(u)
    let vv: f64 = vec3_len_sq(v)
    let uv: f64 = vec3_dot(u, v)
    let a: f64 = 2.0 / uu
    let b: f64 = 2.0 / vv
    let num: f64 = 4.0 * uv
    let c: f64 = num / (uu * vv)
    let rx: rec.Vec3f = rotation_row(x, u, v, u.x, v.x, a, b, c)
    let ry: rec.Vec3f = rotation_row(y, u, v, u.y, v.y, a, b, c)
    let rz: rec.Vec3f = rotation_row(z, u, v, u.z, v.z, a, b, c)
    let f0: rec.Frame = rec.Frame { x: rx, y: rec.zero_vec3f(), z: rec.zero_vec3f() }
    let f1: rec.Frame = vec.with_frame_1(f0, ry)
    let f: rec.Frame = vec.with_frame_2(f1, rz)
    return f
}

pub fn frame_to_local(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_frame_to_local_f64(fr, v)
    return r
}

pub fn frame_from_local(fr: rec.Frame, v: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = bsdf_from_local(fr, v)
    return r
}

pub fn octahedral_encode(v: rec.Vec3f) -> i32 {
    let r: i32 = ffi.lml_octahedral_encode_f64(v)
    return r
}

// Compact coordinates and directions use binary32 even in the FP64 port.
pub fn decode_light_coordinate(q: f64, limit: f64, signed: bool) -> f64 {
    let fraction = q as f32 / limit as f32
    let value = if signed { 2.0 as f32 * fraction - 1.0 as f32 } else { fraction }
    return value as f64
}

pub fn octahedral_decode(packed: i32) -> rec.Vec3f {
    let x = decode_light_coordinate((packed & 65535) as f64, 65535.0, true)
    let y = decode_light_coordinate((packed as u32 >> 16 as u32) as f64, 65535.0, true)
    let ax = ffi.fabs_f64(x)
    let ay = ffi.fabs_f64(y)
    let z = 1.0 as f64 - (ax + ay)
    let a = if z < 0.0 { ffi.copysign_f64(1.0 as f64 - ay, x) } else { x }
    let b = if z < 0.0 { ffi.copysign_f64(1.0 as f64 - ax, y) } else { y }
    return vec3_normalize(vec3_make(a, b, z))
}

pub fn bounds3_empty() -> rec.Bounds3f {
    let r: rec.Bounds3f = ffi.lml_bounds3_empty_f64()
    return r
}

pub fn bounds3_union_pt(b: rec.Bounds3f, p: rec.Vec3f) -> rec.Bounds3f {
    let r: rec.Bounds3f = ffi.lml_bounds3_union_pt_f64(b, p)
    return r
}

pub fn bounds3_union_box(a: rec.Bounds3f, b: rec.Bounds3f) -> rec.Bounds3f {
    let r: rec.Bounds3f = ffi.lml_bounds3_union_box_f64(a, b)
    return r
}

pub fn bounds3_surface_area(b: rec.Bounds3f) -> f64 {
    let r: f64 = ffi.lml_bounds3_surface_area_f64(b)
    return r
}

pub fn bounds3_longest_axis(b: rec.Bounds3f) -> i32 {
    let r: i32 = ffi.lml_bounds3_longest_axis_f64(b)
    return r
}

pub fn bounds3_intersects_ray(bounds_p: usize, ray_o: rec.Vec3f, inv_d: rec.Vec3f, ray_tmax: f64, dir_is_neg_mask: i32) -> i32 {
    let r: i32 = ffi.lml_bounds3_intersects_ray_f64(bounds_p, ray_o, inv_d, ray_tmax, dir_is_neg_mask)
    return r
}

fn mat3_identity(out: usize) {
    ffi.lml_mat3_identity_f64(out)
}

// Match SquareMatrix<3> products and allow output to alias either input.
pub fn mat3_mul(a: usize, b: usize, out: usize) {
    let result = mem.stack(layout.SQUARE_MATRIX3_SIZE, 16)
    var i: usize = 0
    while i < 3 {
        let row = codec.read_vec3f(a + i * layout.VEC3F_SIZE)
        var j: usize = 0
        while j < 3 {
            let p = b + j * 8
            let first = ffi.fma_f64(row.x, mem.load_f64(p), 0.0)
            let second = ffi.fma_f64(row.y, mem.load_f64(p + layout.VEC3F_SIZE), first)
            let sum = ffi.fma_f64(row.z, mem.load_f64(p + 2 * layout.VEC3F_SIZE), second)
            mem.store_f64(result + (3 * i + j) * 8, sum)
            j = j + 1
        }
        i = i + 1
    }
    mem.copy(out, result, layout.SQUARE_MATRIX3_SIZE)
}

// v4 rounds the products and additions in each row independently.
pub fn mat3_mul_vec3(m: usize, v: rec.Vec3f) -> rec.Vec3f {
    let r0 = codec.read_vec3f(m)
    let r1 = codec.read_vec3f(m + layout.VEC3F_SIZE)
    let r2 = codec.read_vec3f(m + 2 * layout.VEC3F_SIZE)
    return vec3_make(shading_dot(r0, v), shading_dot(r1, v), shading_dot(r2, v))
}

// Keep v4's right-to-left product and summation compensation.
type MatrixProduct {
    value: f64
    error: f64
}

fn matrix_add_product(a: f64, b: f64, tail: MatrixProduct) -> MatrixProduct {
    let ab = a * b
    let product_error = ffi.fma_f64(a, b, -ab)
    let sum = ab + tail.value
    let delta = sum - ab
    let sum_error = (ab - (sum - delta)) + (tail.value - delta)
    return MatrixProduct { value: sum, error: product_error + (tail.error + sum_error) }
}

fn matrix_dot3(a0: f64, b0: f64, a1: f64, b1: f64, a2: f64, b2: f64) -> f64 {
    let p2 = matrix_add_product(a2, b2, MatrixProduct { value: 0.0, error: 0.0 })
    let p1 = matrix_add_product(a1, b1, p2)
    let p0 = matrix_add_product(a0, b0, p1)
    return p0.value + p0.error
}

fn matrix_dot6(a0: f64, b0: f64, a1: f64, b1: f64, a2: f64, b2: f64, a3: f64, b3: f64, a4: f64, b4: f64, a5: f64, b5: f64) -> f64 {
    let p5 = matrix_add_product(a5, b5, MatrixProduct { value: 0.0, error: 0.0 })
    let p4 = matrix_add_product(a4, b4, p5)
    let p3 = matrix_add_product(a3, b3, p4)
    let p2 = matrix_add_product(a2, b2, p3)
    let p1 = matrix_add_product(a1, b1, p2)
    let p0 = matrix_add_product(a0, b0, p1)
    return p0.value + p0.error
}

fn inverse3_cpu(m: usize, out: usize) -> bool {
    let candidate = mem.stack(72, 16)
    let m00 = mem.load_f64(m + 0)
    let m01 = mem.load_f64(m + 8)
    let m02 = mem.load_f64(m + 16)
    let m10 = mem.load_f64(m + 24)
    let m11 = mem.load_f64(m + 32)
    let m12 = mem.load_f64(m + 40)
    let m20 = mem.load_f64(m + 48)
    let m21 = mem.load_f64(m + 56)
    let m22 = mem.load_f64(m + 64)
    let minor12 = float_bits.diff_of_products(m11, m22, m12, m21)
    let minor02 = float_bits.diff_of_products(m10, m22, m12, m20)
    let minor01 = float_bits.diff_of_products(m10, m21, m11, m20)
    let minor = float_bits.diff_of_products(m00, minor12, m01, minor02)
    let determinant = ffi.fma_f64(m02, minor01, minor)
    let inf = mem.f64_from_bits(0x7ff0000000000000)
    if determinant == 0.0 || !(ffi.fabs_f64(determinant) < inf) {
        return false
    }
    let inverse = 1.0 as f64 / determinant
    mem.store_f64(candidate + 0, inverse * float_bits.diff_of_products(m11, m22, m12, m21))
    mem.store_f64(candidate + 8, inverse * float_bits.diff_of_products(m21, m02, m22, m01))
    mem.store_f64(candidate + 16, inverse * float_bits.diff_of_products(m01, m12, m02, m11))
    mem.store_f64(candidate + 24, inverse * float_bits.diff_of_products(m12, m20, m10, m22))
    mem.store_f64(candidate + 32, inverse * float_bits.diff_of_products(m22, m00, m20, m02))
    mem.store_f64(candidate + 40, inverse * float_bits.diff_of_products(m02, m10, m00, m12))
    mem.store_f64(candidate + 48, inverse * float_bits.diff_of_products(m10, m21, m11, m20))
    mem.store_f64(candidate + 56, inverse * float_bits.diff_of_products(m20, m01, m21, m00))
    mem.store_f64(candidate + 64, inverse * float_bits.diff_of_products(m00, m11, m01, m10))
    var i: usize = 0
    while i < 9 {
        if !(ffi.fabs_f64(mem.load_f64(candidate + i * 8)) < inf) {
            return false
        }
        i = i + 1
    }
    mem.copy(out, candidate, 72)
    return true
}

fn inverse4_cpu(m: usize, out: usize) -> bool {
    let candidate = mem.stack(128, 16)
    let m00 = mem.load_f64(m + 0)
    let m01 = mem.load_f64(m + 8)
    let m02 = mem.load_f64(m + 16)
    let m03 = mem.load_f64(m + 24)
    let m10 = mem.load_f64(m + 32)
    let m11 = mem.load_f64(m + 40)
    let m12 = mem.load_f64(m + 48)
    let m13 = mem.load_f64(m + 56)
    let m20 = mem.load_f64(m + 64)
    let m21 = mem.load_f64(m + 72)
    let m22 = mem.load_f64(m + 80)
    let m23 = mem.load_f64(m + 88)
    let m30 = mem.load_f64(m + 96)
    let m31 = mem.load_f64(m + 104)
    let m32 = mem.load_f64(m + 112)
    let m33 = mem.load_f64(m + 120)
    let s0 = float_bits.diff_of_products(m00, m11, m10, m01)
    let s1 = float_bits.diff_of_products(m00, m12, m10, m02)
    let s2 = float_bits.diff_of_products(m00, m13, m10, m03)
    let s3 = float_bits.diff_of_products(m01, m12, m11, m02)
    let s4 = float_bits.diff_of_products(m01, m13, m11, m03)
    let s5 = float_bits.diff_of_products(m02, m13, m12, m03)
    let c0 = float_bits.diff_of_products(m20, m31, m30, m21)
    let c1 = float_bits.diff_of_products(m20, m32, m30, m22)
    let c2 = float_bits.diff_of_products(m20, m33, m30, m23)
    let c3 = float_bits.diff_of_products(m21, m32, m31, m22)
    let c4 = float_bits.diff_of_products(m21, m33, m31, m23)
    let c5 = float_bits.diff_of_products(m22, m33, m32, m23)
    let determinant = matrix_dot6(s0, c5, -s1, c4, s2, c3, s3, c2, s5, c0, -s4, c1)
    let inf = mem.f64_from_bits(0x7ff0000000000000)
    if determinant == 0.0 || !(ffi.fabs_f64(determinant) < inf) {
        return false
    }
    let inverse = 1.0 as f64 / determinant
    mem.store_f64(candidate + 0, inverse * matrix_dot3(m11, c5, m13, c3, -m12, c4))
    mem.store_f64(candidate + 8, inverse * matrix_dot3(-m01, c5, m02, c4, -m03, c3))
    mem.store_f64(candidate + 16, inverse * matrix_dot3(m31, s5, m33, s3, -m32, s4))
    mem.store_f64(candidate + 24, inverse * matrix_dot3(-m21, s5, m22, s4, -m23, s3))
    mem.store_f64(candidate + 32, inverse * matrix_dot3(-m10, c5, m12, c2, -m13, c1))
    mem.store_f64(candidate + 40, inverse * matrix_dot3(m00, c5, m03, c1, -m02, c2))
    mem.store_f64(candidate + 48, inverse * matrix_dot3(-m30, s5, m32, s2, -m33, s1))
    mem.store_f64(candidate + 56, inverse * matrix_dot3(m20, s5, m23, s1, -m22, s2))
    mem.store_f64(candidate + 64, inverse * matrix_dot3(m10, c4, m13, c0, -m11, c2))
    mem.store_f64(candidate + 72, inverse * matrix_dot3(-m00, c4, m01, c2, -m03, c0))
    mem.store_f64(candidate + 80, inverse * matrix_dot3(m30, s4, m33, s0, -m31, s2))
    mem.store_f64(candidate + 88, inverse * matrix_dot3(-m20, s4, m21, s2, -m23, s0))
    mem.store_f64(candidate + 96, inverse * matrix_dot3(-m10, c3, m11, c1, -m12, c0))
    mem.store_f64(candidate + 104, inverse * matrix_dot3(m00, c3, m02, c0, -m01, c1))
    mem.store_f64(candidate + 112, inverse * matrix_dot3(-m30, s3, m31, s1, -m32, s0))
    mem.store_f64(candidate + 120, inverse * matrix_dot3(m20, s3, m22, s0, -m21, s1))
    var i: usize = 0
    while i < 16 {
        if !(ffi.fabs_f64(mem.load_f64(candidate + i * 8)) < inf) {
            return false
        }
        i = i + 1
    }
    mem.copy(out, candidate, 128)
    return true
}

pub fn mat3_invert(m: usize, out: usize) -> i32 {
    if inverse3_cpu(m, out) {
        return 1
    }
    let r: i32 = ffi.lml_mat3_invert_compensated_f64(m, out)
    return r
}

pub fn mat4_identity(out: usize) {
    ffi.lml_mat4_identity_f64(out)
}

pub fn mat4_transpose(m: usize, out: usize) {
    ffi.lml_mat4_transpose_f64(m, out)
}

pub fn mat4_mul(a: usize, b: usize, out: usize) {
    ffi.lml_mat4_mul_compensated_f64(a, b, out)
}

// Apply the v4 scale limits to the linear part, independently of translation.
fn extreme_axis(x: f64) -> bool {
    let limit: f64 = 316912650057057350374175801344.0
    return x > 0.0 && (x < 1.0 as f64 / limit || x > limit)
}

fn needs_balance(m: usize) -> bool {
    let last = m + 12 * 8
    if mem.load_f64(last) != 0.0 || mem.load_f64(last + 8) != 0.0 ||
    mem.load_f64(last + 2 * 8) != 0.0 || mem.load_f64(last + 3 * 8) != 1.0 {
        return false
    }
    var i: usize = 0
    while i < 3 {
        var row: f64 = 0.0
        var col: f64 = 0.0
        var j: usize = 0
        while j < 3 {
            row = ffi.maxnum_f64(row, ffi.fabs_f64(mem.load_f64(m + (4 * i + j) * 8)))
            col = ffi.maxnum_f64(col, ffi.fabs_f64(mem.load_f64(m + (4 * j + i) * 8)))
            j = j + 1
        }
        if extreme_axis(row) || extreme_axis(col) {
            return true
        }
        i = i + 1
    }
    return false
}

fn linear_exponent(v: f64) -> i32 {
    let x = ffi.fabs_f64(v)
    let field = (mem.f64_bits(x) >> 52) as i32
    if field != 0 {
        return field - 1023
    }
    // A power-of-two shift normalizes a subnormal without losing bits.
    return (mem.f64_bits(x * 4503599627370496.0) >> 52) as i32 - 1075
}

fn axis_exponent(base: usize, stride: usize, columns: usize) -> i32 {
    var peak: i32 = -8192
    var i: usize = 0
    while i < 3 {
        let v = mem.load_f64(base + i * stride)
        if v != 0.0 {
            let e = linear_exponent(v) - mem.load_i32(columns + 4 * i)
            if e > peak {
                peak = e
            }
        }
        i = i + 1
    }
    if peak == -8192 {
        return 0
    }
    return peak
}

fn balanced_affine(m: usize, out: usize) -> bool {
    let columns = mem.stack(12, 4)
    let rows = mem.stack(12, 4)
    let linear = mem.stack(72, 16)
    let inverse = mem.stack(72, 16)
    let result = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    mem.fill(rows, 0, 12)
    var j: usize = 0
    while j < 3 {
        mem.store_i32(columns + 4 * j, axis_exponent(m + 8 * j, 4 * 8, rows))
        j = j + 1
    }
    var i: usize = 0
    while i < 3 {
        let base = m + i * 4 * 8
        let row = axis_exponent(base, 8, columns)
        mem.store_i32(rows + 4 * i, row)
        j = 0
        while j < 3 {
            // Combining both exponents first keeps the smallest row intact.
            let value = mem.load_f64(base + j * 8)
            let shift = -row - mem.load_i32(columns + 4 * j)
            mem.store_f64(linear + (3 * i + j) * 8, ffi.lml_ldexp(value, shift))
            j = j + 1
        }
        i = i + 1
    }
    if !inverse3_cpu(linear, inverse) {
        return false
    }
    mat4_identity(result)
    let tx = mem.load_f64(m + 3 * 8)
    let ty = mem.load_f64(m + 7 * 8)
    let tz = mem.load_f64(m + 11 * 8)
    i = 0
    while i < 3 {
        let dst = result + i * 4 * 8
        let col = mem.load_i32(columns + 4 * i)
        j = 0
        while j < 3 {
            let value = mem.load_f64(inverse + (i * 3 + j) * 8)
            let shift = -col - mem.load_i32(rows + 4 * j)
            mem.store_f64(dst + j * 8, ffi.lml_ldexp(value, shift))
            j = j + 1
        }
        let dot = matrix_dot3(mem.load_f64(dst), tx, mem.load_f64(dst + 8), ty, mem.load_f64(dst + 2 * 8), tz)
        if !(ffi.fabs_f64(dot) < mem.f64_from_bits(0x7ff0000000000000)) {
            return false
        }
        mem.store_f64(dst + 3 * 8, -dot)
        i = i + 1
    }
    mem.copy(out, result, layout.SQUARE_MATRIX4_SIZE)
    return true
}

pub fn mat4_invert(m: usize, out: usize) -> i32 {
    if needs_balance(m) {
        if balanced_affine(m, out) {
            return 1
        }
    } else if inverse4_cpu(m, out) {
        return 1
    }
    // Retain the prior equilibrated solver for values outside the CPU range.
    let tx: f64 = mem.load_f64(m + 24)
    let ty: f64 = mem.load_f64(m + 56)
    let tz: f64 = mem.load_f64(m + 88)
    let extent: f64 = translation_extent(tx, ty, tz)
    let r: i32 = invert_balanced(m, out, extent)
    return r
}

fn translation_extent(x: f64, y: f64, z: f64) -> f64 {
    let ax: f64 = ffi.fabs_f64(x)
    let ay: f64 = ffi.fabs_f64(y)
    let az: f64 = ffi.fabs_f64(z)
    let xy: f64 = ffi.maxnum_f64(ax, ay)
    let extent: f64 = ffi.maxnum_f64(xy, az)
    return extent
}

fn invert_balanced(m: usize, out: usize, frame_extent: f64) -> i32 {
    let balanced: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    let inverse: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    var i: i64 = 0
    var factors: rec.F64x4 = rec.zero_f64x4()
    var exit_row: i32 = 0
    var scales: rec.F64x4 = rec.zero_f64x4()
    loop {
        let values: rec.F64x4 = codec.read_f64x4(m + i as usize * 32)
        let ax: f64 = ffi.fabs_f64(values.x)
        let ay: f64 = ffi.fabs_f64(values.y)
        let az: f64 = ffi.fabs_f64(values.z)
        let aw: f64 = ffi.fabs_f64(values.w)
        let xy: f64 = ffi.maxnum_f64(ax, ay)
        let zw: f64 = ffi.maxnum_f64(az, aw)
        let row_max: f64 = ffi.maxnum_f64(xy, zw)
        let minimum: f64 = if i as u64 < 3 as u64 { frame_extent } else { 0.0 }
        let norm: f64 = ffi.maxnum_f64(row_max, minimum)
        let positive: bool = norm > 0.0
        if !(positive && (norm < mem.f64_from_bits(0x7ff0000000000000))) {
            exit_row = 0
            break
        }
        let log: f64 = ffi.lml_log2(norm)
        let floor: f64 = ffi.floor_f64(log)
        let factor: f64 = ffi.lml_ldexp(1.0, 0 - floor as i32)
        let lane: rec.F64x4 = rec.F64x4 { x: factor, y: 0.0, z: 0.0, w: 0.0 }
        let splat: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(lane, rec.zero_f64x4())
        let scaled: rec.F64x4 = vec.fmul_f64x4(values, splat)
        let exact: bool = vec.and_all(vec.oeq_f64x4_to_flagx4(vec.fdiv_f64x4(scaled, splat), values))
        if !exact {
            exit_row = 0
            break
        }
        scales = vec.replace_f64x4(factors, factor, i as i32)
        codec.write_f64x4(balanced + i as usize * 32, scaled)
        let next: i64 = i + 1
        if !(next as u64 < 4 as u64) {
            exit_row = 1
            break
        }
        i = next
        factors = scales
    }
    if exit_row != 0 {
        let result: i32 = ffi.lml_mat4_invert_compensated_f64(balanced, inverse)
        if result != 0 {
            var j: i64 = 0
            var exit_unscale: i32 = 0
            loop {
                let src: usize = inverse + j as usize * 32
                let inv: rec.F64x4 = codec.read_f64x4(src)
                let unscaled: rec.F64x4 = vec.fmul_f64x4(inv, scales)
                let valid: bool = vec.and_all(vec.oeq_f64x4_to_flagx4(vec.fdiv_f64x4(unscaled, scales), inv))
                if !valid {
                    exit_unscale = 0
                    break
                }
                codec.write_f64x4(src, unscaled)
                let j1: i64 = j + 1
                if j1 as u64 < 4 as u64 {
                    j = j1
                    continue
                }
                exit_unscale = 1
                break
            }
            if exit_unscale != 0 {
                let mat: rec.SquareMatrix4 = codec.read_square_matrix4(inverse)
                codec.write_square_matrix4(out, mat)
                return 1
            }
        }
    }
    let r: i32 = ffi.lml_mat4_invert_compensated_f64(m, out)
    return r
}

pub fn xform_identity(out: usize) {
    ffi.lml_xform_identity_f64(out)
}

pub fn xform_translate(d: rec.Vec3f, out: usize) {
    ffi.lml_xform_translate_f64(d, out)
}

pub fn xform_scale(sx: f64, sy: f64, sz: f64, out: usize) {
    ffi.lml_xform_scale_f64(sx, sy, sz, out)
}

pub fn xform_rotate_deg(theta_deg: f64, axis: rec.Vec3f, out: usize) {
    // Match the scalar Rotate construction, including the diagonal expression.
    let angle = (3.14159265358979323846 as f64 / 180.0 as f64) * theta_deg
    let s = ffi.lml_sin(angle)
    let c = ffi.lml_cos(angle)
    let a = shading_normalize(axis)
    let d = 1.0 as f64 - c
    let xx = a.x * a.x
    let yy = a.y * a.y
    let zz = a.z * a.z
    let xy = a.x * a.y * d
    let xz = a.x * a.z * d
    let yz = a.y * a.z * d
    let xs = a.x * s
    let ys = a.y * s
    let zs = a.z * s
    let dx = xx + (1.0 as f64 - xx) * c
    let dy = yy + (1.0 as f64 - yy) * c
    let dz = zz + (1.0 as f64 - zz) * c
    let r0 = rec.F64x4 { x: dx, y: xy - zs, z: xz + ys, w: 0.0 }
    let r1 = rec.F64x4 { x: xy + zs, y: dy, z: yz - xs, w: 0.0 }
    let r2 = rec.F64x4 { x: xz - ys, y: yz + xs, z: dz, w: 0.0 }
    let r3 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 1.0 }
    codec.write_f64x4(out, r0)
    codec.write_f64x4(out + 32, r1)
    codec.write_f64x4(out + 64, r2)
    codec.write_f64x4(out + 96, r3)
    mat4_transpose(out, out + layout.TRANSFORM_INVERSE)
}

pub fn xform_mul(t1: usize, t2: usize, out: usize) {
    ffi.lml_xform_mul_compensated_f64(t1, t2, out)
}

fn project_ray_offset(d: rec.Vec3f, delta: rec.Vec3f) -> f64 {
    let len2 = vec3_len_sq(d)
    let projection = vec3_dot(d, delta)
    let inf = mem.f64_from_bits(0x7ff0000000000000)
    if len2 >= mem.f64_from_bits(0x0010000000000000) && len2 < inf && ffi.fabs_f64(projection) < inf {
        return projection / len2
    }
    // Preserve the parameter even if squaring the direction loses its length.
    let scale = ffi.maxnum_f64(ffi.maxnum_f64(ffi.fabs_f64(d.x), ffi.fabs_f64(d.y)), ffi.fabs_f64(d.z))
    if scale == 0.0 {
        return 0.0
    }
    let q = vec3_make(d.x / scale, d.y / scale, d.z / scale)
    return (vec3_dot(q, delta) / vec3_len_sq(q)) / scale
}

// Invert the rounded subtraction. Return the first representable parent limit
// that still admits this local hit after the origin shift.
pub fn restore_ray_parameter(t: f64, dt: f64) -> f64 {
    if dt == 0.0 {
        return t
    }
    let parent = t + dt
    if parent - dt < t {
        return ffi.lml_next_double_up(parent)
    }
    let prev = ffi.lml_next_double_down(parent)
    return if prev - dt >= t { prev } else { parent }
}

fn ray_origin_midpoint(lo: f64, hi: f64, geometry: bool) -> f64 {
    let mid = (lo + hi) * 0.5
    if geometry && ffi.fabs_f64(mid) == mem.f64_from_bits(0x7ff0000000000000) {
        return 0.5 * lo + 0.5 * hi
    }
    return mid
}

fn shifted_ray_axis(lo: f64, hi: f64, shift: f64, geometry: bool) -> f64 {
    // Adding zero can round an interval outward and move the ray off an edge.
    if shift == 0.0 {
        return ray_origin_midpoint(lo, hi, geometry)
    }
    return ray_origin_midpoint(ffi.lml_next_double_down(lo + shift), ffi.lml_next_double_up(hi + shift), geometry)
}

// Only geometry queries start with a known exact ray origin. FastTwoSum
// recovers the smaller addend exactly when the translation did not round.
fn ray_axis_error(affine: bool, diag: f64, off1: f64, off2: f64, a: f64, b: f64, sum: f64, bound: f64) -> f64 {
    if affine && diag == 1.0 && off1 == 0.0 && off2 == 0.0 && ffi.fabs_f64(sum) < mem.f64_from_bits(0x7ff0000000000000) {
        let exact = if ffi.fabs_f64(a) >= ffi.fabs_f64(b) { sum - a == b } else { sum - b == a }
        if exact {
            return 0.0
        }
    }
    return bound
}

// Both forward camera transforms and inverse medium transforms propagate
// Point3fi error, then offset along the unnormalized transformed direction.
pub fn mat4_apply_ray_tmax(mi: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64, out_ro: usize, out_rd: usize, out_tmax: usize) {
    let ignored = mat4_apply_ray_impl(mi, ro, rd, tmax, out_ro, out_rd, out_tmax, false)
}

pub fn mat4_apply_geometry_ray(mi: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64, out_ro: usize, out_rd: usize, out_tmax: usize) -> f64 {
    return mat4_apply_ray_impl(mi, ro, rd, tmax, out_ro, out_rd, out_tmax, true)
}

fn mat4_apply_ray_impl(mi: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64, out_ro: usize, out_rd: usize, out_tmax: usize, geometry: bool) -> f64 {
    let x: f64 = ro.x
    let y: f64 = ro.y
    let z: f64 = ro.z
    let r0: rec.F64x4 = codec.read_f64x4(mi + layout.SQUARE_MATRIX4_ROWS)
    let r1: rec.F64x4 = codec.read_f64x4(mi + layout.SQUARE_MATRIX4_ROWS + 32)
    let r2: rec.F64x4 = codec.read_f64x4(mi + layout.SQUARE_MATRIX4_ROWS + 64)
    let r3: rec.F64x4 = codec.read_f64x4(mi + layout.SQUARE_MATRIX4_ROWS + 96)
    let m00: f64 = r0.x
    let m01: f64 = r0.y
    let m02: f64 = r0.z
    let m03: f64 = r0.w
    let m10: f64 = r1.x
    let m11: f64 = r1.y
    let m12: f64 = r1.z
    let m13: f64 = r1.w
    let m20: f64 = r2.x
    let m21: f64 = r2.y
    let m22: f64 = r2.z
    let m23: f64 = r2.w
    let p00: f64 = m00 * x
    let p01: f64 = m01 * y
    let p02: f64 = m02 * z
    let x01: f64 = p00 + p01
    let xp: f64 = x01 + (p02 + m03)
    let p10: f64 = m10 * x
    let p11: f64 = m11 * y
    let p12: f64 = m12 * z
    let y01: f64 = p10 + p11
    let yp: f64 = y01 + (p12 + m13)
    let p20: f64 = m20 * x
    let p21: f64 = m21 * y
    let p22: f64 = m22 * z
    let z01: f64 = p20 + p21
    let zp: f64 = z01 + (p22 + m23)
    let p30: f64 = r3.x * x
    let p31: f64 = r3.y * y
    let p32: f64 = r3.z * z
    let w01: f64 = p30 + p31
    let wp: f64 = w01 + (p32 + r3.w)
    let a00: f64 = ffi.fabs_f64(p00)
    let a01: f64 = ffi.fabs_f64(p01)
    let a02: f64 = ffi.fabs_f64(p02)
    let a03: f64 = ffi.fabs_f64(m03)
    let ex_bound: f64 = 3.3306690738754706e-16 * (((a00 + a01) + a02) + a03)
    let a10: f64 = ffi.fabs_f64(p10)
    let a11: f64 = ffi.fabs_f64(p11)
    let a12: f64 = ffi.fabs_f64(p12)
    let a13: f64 = ffi.fabs_f64(m13)
    let ey_bound: f64 = 3.3306690738754706e-16 * (((a10 + a11) + a12) + a13)
    let a20: f64 = ffi.fabs_f64(p20)
    let a21: f64 = ffi.fabs_f64(p21)
    let a22: f64 = ffi.fabs_f64(p22)
    let a23: f64 = ffi.fabs_f64(m23)
    let ez_bound: f64 = 3.3306690738754706e-16 * (((a20 + a21) + a22) + a23)
    let affine = geometry && r3.x == 0.0 && r3.y == 0.0 && r3.z == 0.0 && r3.w == 1.0
    let ex = ray_axis_error(affine, m00, m01, m02, x, m03, xp, ex_bound)
    let ey = ray_axis_error(affine, m11, m10, m12, y, m13, yp, ey_bound)
    let ez = ray_axis_error(affine, m22, m20, m21, z, m23, zp, ez_bound)
    let ex0: bool = ex == 0.0
    let lx_s: f64 = xp - ex
    let hx_a: f64 = xp + ex
    let lx_d: f64 = ffi.lml_next_double_down(lx_s)
    let hx_u: f64 = ffi.lml_next_double_up(hx_a)
    let lx0: f64 = if ex0 { xp } else { lx_d }
    let hx0: f64 = if ex0 { xp } else { hx_u }
    let ey0: bool = ey == 0.0
    let ly_s: f64 = yp - ey
    let hy_a: f64 = yp + ey
    let ly_d: f64 = ffi.lml_next_double_down(ly_s)
    let hy_u: f64 = ffi.lml_next_double_up(hy_a)
    let ly0: f64 = if ey0 { yp } else { ly_d }
    let hy0: f64 = if ey0 { yp } else { hy_u }
    let ez0: bool = ez == 0.0
    let lz_s: f64 = zp - ez
    let hz_a: f64 = zp + ez
    let lz_d: f64 = ffi.lml_next_double_down(lz_s)
    let hz_u: f64 = ffi.lml_next_double_up(hz_a)
    let lz0: f64 = if ez0 { zp } else { lz_d }
    let hz0: f64 = if ez0 { zp } else { hz_u }
    var lx1: f64 = 0.0
    var hx1: f64 = 0.0
    var ly1: f64 = 0.0
    var hy1: f64 = 0.0
    var lz1: f64 = 0.0
    var hz1: f64 = 0.0
    if wp == 1.0 {
        lx1 = lx0
        hx1 = hx0
        ly1 = ly0
        hy1 = hy0
        lz1 = lz0
        hz1 = hz0
    } else {
        let xa0: f64 = lx0 / wp
        let xa1: f64 = hx0 / wp
        let xlt: bool = xa0 < xa1
        let xmn: f64 = if xlt { xa0 } else { xa1 }
        let xmx: f64 = if xlt { xa1 } else { xa0 }
        let lx_w: f64 = ffi.lml_next_double_down(xmn)
        let hx_w: f64 = ffi.lml_next_double_up(xmx)
        let ya0: f64 = ly0 / wp
        let ya1: f64 = hy0 / wp
        let ylt: bool = ya0 < ya1
        let ymn: f64 = if ylt { ya0 } else { ya1 }
        let ymx: f64 = if ylt { ya1 } else { ya0 }
        let ly_w: f64 = ffi.lml_next_double_down(ymn)
        let hy_w: f64 = ffi.lml_next_double_up(ymx)
        let za0: f64 = lz0 / wp
        let za1: f64 = hz0 / wp
        let zlt: bool = za0 < za1
        let zmn: f64 = if zlt { za0 } else { za1 }
        let zmx: f64 = if zlt { za1 } else { za0 }
        let lz_w: f64 = ffi.lml_next_double_down(zmn)
        let hz_w: f64 = ffi.lml_next_double_up(zmx)
        lx1 = lx_w
        hx1 = hx_w
        ly1 = ly_w
        hy1 = hy_w
        lz1 = lz_w
        hz1 = hz_w
    }
    let rx_d: f64 = rd.x
    let ry_d: f64 = rd.y
    let rz_d: f64 = rd.z
    let dx_y: f64 = m01 * ry_d
    let dx_xy: f64 = (m00 * rx_d) + dx_y
    let dx: f64 = (m02 * rz_d) + dx_xy
    let dy_y: f64 = m11 * ry_d
    let dy_xy: f64 = (m10 * rx_d) + dy_y
    let dy: f64 = (m12 * rz_d) + dy_xy
    let dz_y: f64 = m21 * ry_d
    let dz_xy: f64 = (m20 * rx_d) + dz_y
    let dz: f64 = (m22 * rz_d) + dz_xy
    let rd_m: rec.Vec3f = vec3_make(dx, dy, dz)
    let original = vec3_make(ray_origin_midpoint(lx1, hx1, geometry), ray_origin_midpoint(ly1, hy1, geometry), ray_origin_midpoint(lz1, hz1, geometry))
    var ro_m = original
    var offset: f64 = 0.0
    if dx != 0.0 || dy != 0.0 || dz != 0.0 {
        let error_value = vec3_make((hx1 - lx1) * 0.5, (hy1 - ly1) * 0.5, (hz1 - lz1) * 0.5)
        let ad = vec3_make(ffi.fabs_f64(dx), ffi.fabs_f64(dy), ffi.fabs_f64(dz))
        let dt = project_ray_offset(ad, error_value)
        let ox = shifted_ray_axis(lx1, hx1, dx * dt, geometry)
        let oy = shifted_ray_axis(ly1, hy1, dy * dt, geometry)
        let oz = shifted_ray_axis(lz1, hz1, dz * dt, geometry)
        ro_m = vec3_make(ox, oy, oz)
        // Use the actual displacement of the rounded interval midpoint.
        offset = ffi.maxnum_f64(0.0, project_ray_offset(rd_m, vec3_sub(ro_m, original)))
    }
    codec.write_vec3f(out_ro, ro_m)
    codec.write_vec3f(out_rd, rd_m)
    mem.store_f64(out_tmax, tmax - offset)
    return offset
}

// Transform::ApplyInverse(Point3f) groups z with translation. The caller
// supplies the inverse matrix. Forward points retain their own addition order.
fn inverse_point_row(m: usize, i: i64, p: rec.F64x4) -> f64 {
    let row: rec.F64x4 = codec.read_f64x4(m + layout.SQUARE_MATRIX4_ROWS + i as usize * 32)
    let v: rec.F64x4 = vec.fmul_f64x4(row, p)
    let xy: f64 = v.x + v.y
    return xy + (v.z + v.w)
}

pub fn mat4_apply_inverse_point(m: usize, p: rec.Vec3f) -> rec.Vec3f {
    let v0: rec.F64x4 = rec.F64x4 { x: p.x, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F64x4 = vec.with_f64x4_1(v0, p.y)
    let v2: rec.F64x4 = vec.with_f64x4_2(v1, p.z)
    let v: rec.F64x4 = vec.with_f64x4_3(v2, 1.0)
    let xp: f64 = inverse_point_row(m, 0, v)
    let yp: f64 = inverse_point_row(m, 1, v)
    let zp: f64 = inverse_point_row(m, 2, v)
    let wp: f64 = inverse_point_row(m, 3, v)
    var u: f64 = 0.0
    var vout: f64 = 0.0
    var w: f64 = 0.0
    if wp == 1.0 {
        u = xp
        vout = yp
        w = zp
    } else {
        let xx: f64 = xp / wp
        let yy: f64 = yp / wp
        let zz: f64 = zp / wp
        u = xx
        vout = yy
        w = zz
    }
    let r0: rec.Vec3f = rec.Vec3f { x: u, y: 0.0, z: 0.0 }
    let r1: rec.Vec3f = vec.with_vec3f_1(r0, vout)
    let r: rec.Vec3f = vec.with_vec3f_2(r1, w)
    return r
}

pub fn mat4_apply_point(m: usize, p: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_mat4_apply_point_f64(m, p)
    return r
}

// Transform::Apply(Vector3f) uses separate products and left-to-right sums.
pub fn mat4_apply_vec(m: usize, v: rec.Vec3f) -> rec.Vec3f {
    let vx: f64 = v.x
    let vy: f64 = v.y
    let vz: f64 = v.z
    let r0: rec.F64x4 = codec.read_f64x4(m + layout.SQUARE_MATRIX4_ROWS)
    let r1: rec.F64x4 = codec.read_f64x4(m + layout.SQUARE_MATRIX4_ROWS + 32)
    let r2: rec.F64x4 = codec.read_f64x4(m + layout.SQUARE_MATRIX4_ROWS + 64)
    let x_y: f64 = r0.y * vy
    let x_xy: f64 = (r0.x * vx) + x_y
    let rx: f64 = (r0.z * vz) + x_xy
    let y_y: f64 = r1.y * vy
    let y_xy: f64 = (r1.x * vx) + y_y
    let ry: f64 = (r1.z * vz) + y_xy
    let z_y: f64 = r2.y * vy
    let z_xy: f64 = (r2.x * vx) + z_y
    let rz: f64 = (r2.z * vz) + z_xy
    let o0: rec.Vec3f = rec.Vec3f { x: rx, y: 0.0, z: 0.0 }
    let o1: rec.Vec3f = vec.with_vec3f_1(o0, ry)
    let o2: rec.Vec3f = vec.with_vec3f_2(o1, rz)
    return o2
}

pub fn xform_apply_normal(xf: usize, n: rec.Vec3f) -> rec.Vec3f {
    let r0: rec.F64x4 = codec.read_f64x4(xf + layout.SQUARE_MATRIX4_SIZE + layout.SQUARE_MATRIX4_ROWS)
    let v0: rec.F64x4 = rec.F64x4 { x: n.x, y: 0.0, z: 0.0, w: 0.0 }
    let s0: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(v0, rec.zero_f64x4())
    let t0: rec.F64x4 = vec.fmul_f64x4(r0, s0)
    let r1: rec.F64x4 = codec.read_f64x4(xf + layout.SQUARE_MATRIX4_SIZE + layout.SQUARE_MATRIX4_ROWS + 32)
    let v1: rec.F64x4 = rec.F64x4 { x: n.y, y: 0.0, z: 0.0, w: 0.0 }
    let s1: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(v1, rec.zero_f64x4())
    let t1: rec.F64x4 = vec.fmul_f64x4(r1, s1)
    let r2: rec.F64x4 = codec.read_f64x4(xf + layout.SQUARE_MATRIX4_SIZE + layout.SQUARE_MATRIX4_ROWS + 64)
    let v2: rec.F64x4 = rec.F64x4 { x: n.z, y: 0.0, z: 0.0, w: 0.0 }
    let s2: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(v2, rec.zero_f64x4())
    let t2: rec.F64x4 = vec.fmul_f64x4(r2, s2)
    let sum: rec.F64x4 = vec.fadd_f64x4(vec.fadd_f64x4(t0, t1), t2)
    let o0: rec.Vec3f = rec.Vec3f { x: sum.x, y: 0.0, z: 0.0 }
    let o1: rec.Vec3f = vec.with_vec3f_1(o0, sum.y)
    let out: rec.Vec3f = vec.with_vec3f_2(o1, sum.z)
    return out
}

// LookAt is used for camera setup and per-ray curve frames. As in v4,
// round each product in the three normalization lengths separately. The
// generic compensated LookAt still permits contraction in those reductions.
pub fn xform_look_at(pos: rec.Vec3f, look: rec.Vec3f, up: rec.Vec3f, out: usize) {
    try_xform_look_at(pos, look, up, out)
}

// Keep the identity fallback for geometry. The parser also needs to know
// whether it came from a degenerate view direction or up vector.
pub fn try_xform_look_at(pos: rec.Vec3f, look: rec.Vec3f, up: rec.Vec3f, out: usize) -> bool {
    let delta: rec.Vec3f = vec3_sub(look, pos)
    let dir: rec.Vec3f = shading_normalize(delta)
    let upn: rec.Vec3f = shading_normalize(up)
    let axis: rec.Vec3f = vec3_cross(upn, dir)
    let right: rec.Vec3f = shading_normalize(axis)
    let vertical: rec.Vec3f = vec3_cross(dir, right)
    let world: usize = out + 128
    let r00: rec.F64x4 = rec.F64x4 { x: right.x, y: 0.0, z: 0.0, w: 0.0 }
    let r01: rec.F64x4 = vec.with_f64x4_1(r00, vertical.x)
    let r02: rec.F64x4 = vec.with_f64x4_2(r01, dir.x)
    let pos0: f64 = pos.x
    let r03: rec.F64x4 = vec.with_f64x4_3(r02, pos0)
    codec.write_f64x4(world, r03)
    let r10: rec.F64x4 = rec.F64x4 { x: right.y, y: 0.0, z: 0.0, w: 0.0 }
    let r11: rec.F64x4 = vec.with_f64x4_1(r10, vertical.y)
    let r12: rec.F64x4 = vec.with_f64x4_2(r11, dir.y)
    let pos1: f64 = pos.y
    let r13: rec.F64x4 = vec.with_f64x4_3(r12, pos1)
    codec.write_f64x4(world + 32, r13)
    let r20: rec.F64x4 = rec.F64x4 { x: right.z, y: 0.0, z: 0.0, w: 0.0 }
    let r21: rec.F64x4 = vec.with_f64x4_1(r20, vertical.z)
    let r22: rec.F64x4 = vec.with_f64x4_2(r21, dir.z)
    let pos2: f64 = pos.z
    let r23: rec.F64x4 = vec.with_f64x4_3(r22, pos2)
    codec.write_f64x4(world + 64, r23)
    codec.write_f64x4(world + 96, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 1.0 })
    if mat4_invert(world, out) != 0 {
        return true
    }
    xform_identity(out)
    return false
}

fn xform_perspective_fov_deg(fov_deg: f64, n: f64, f: f64, out: usize) {
    ffi.lml_xform_perspective_fov_deg_f64(fov_deg, n, f, out)
}

fn noise_hash(i: i32) -> i32 {
    let byte: u8 = mem.load_u8(data.noise_perm() + (i & 255) as usize)
    return byte as i32
}

// Reduce only the integer cell index. This preserves the fractional
// offset for negative inputs and avoids overflowing a signed conversion.
fn noise_cell(in_value: f64) -> rec.I32F64Result {
    let abs: f64 = ffi.fabs_f64(in_value)
    let x: f64 = if abs < mem.f64_from_bits(0x7ff0000000000000) { in_value } else { 0.0 }
    let ix: f64 = ffi.floor_f64(x)
    let dx: f64 = x - ix
    let block: f64 = ffi.floor_f64(ix * 0.00390625)
    let r0: rec.I32F64Result = rec.I32F64Result { a: (ix - (block * 256.0)) as i32, b: 0.0 }
    let r1: rec.I32F64Result = vec.with_i32_f64_result_1(r0, dx)
    return r1
}

fn noise_weight(t: f64) -> f64 {
    let t2: f64 = t * t
    let t3: f64 = t2 * t
    let t4: f64 = t2 * t2
    let a: f64 = 6.0 * (t4 * t)
    let b: f64 = 15.0 * t4
    let c: f64 = 10.0 * t3
    return (a - b) + c
}

fn noise_grad(x: i32, y: i32, z: i32, dx: f64, dy: f64, dz: f64) -> f64 {
    let hx: i32 = noise_hash(x)
    let hy: i32 = noise_hash(hx + y)
    let hz: i32 = noise_hash(hy + z)
    let h: i32 = hz & 15
    let extra: bool = (h & 14) == 12
    let lt8: bool = h as u32 < 8 as u32
    let lt4: bool = h as u32 < 4 as u32
    let use_x: bool = lt8 || extra
    let use_y: bool = lt4 || extra
    let u: f64 = if use_x { dx } else { dy }
    let v: f64 = if use_y { dy } else { dz }
    let nu: f64 = -u
    let nv: f64 = -v
    let neg1: bool = (h & 2) != 0
    let su: f64 = if ((h & 1) != 0) { nu } else { u }
    return su + (if neg1 { nv } else { v })
}

pub fn perlin_noise3(x: f64, y: f64, z: f64) -> f64 {
    let xc: rec.I32F64Result = noise_cell(x)
    let ix0: i32 = xc.a
    let dx0: f64 = xc.b
    let ix1: i32 = ix0 + 1
    let dx1: f64 = dx0 - 1.0
    let wx: f64 = noise_weight(dx0)
    let yc: rec.I32F64Result = noise_cell(y)
    let iy0: i32 = yc.a
    let dy0: f64 = yc.b
    let iy1: i32 = iy0 + 1
    let dy1: f64 = dy0 - 1.0
    let wy: f64 = noise_weight(dy0)
    let zc: rec.I32F64Result = noise_cell(z)
    let iz0: i32 = zc.a
    let dz0: f64 = zc.b
    let iz1: i32 = iz0 + 1
    let dz1: f64 = dz0 - 1.0
    let wz: f64 = noise_weight(dz0)
    let g000: f64 = noise_grad(ix0, iy0, iz0, dx0, dy0, dz0)
    let g100: f64 = noise_grad(ix1, iy0, iz0, dx1, dy0, dz0)
    let x00: f64 = float_bits.lerp(wx, g000, g100)
    let g010: f64 = noise_grad(ix0, iy1, iz0, dx0, dy1, dz0)
    let g110: f64 = noise_grad(ix1, iy1, iz0, dx1, dy1, dz0)
    let x10: f64 = float_bits.lerp(wx, g010, g110)
    let y0: f64 = float_bits.lerp(wy, x00, x10)
    let g001: f64 = noise_grad(ix0, iy0, iz1, dx0, dy0, dz1)
    let g101: f64 = noise_grad(ix1, iy0, iz1, dx1, dy0, dz1)
    let x01: f64 = float_bits.lerp(wx, g001, g101)
    let g011: f64 = noise_grad(ix0, iy1, iz1, dx0, dy1, dz1)
    let g111: f64 = noise_grad(ix1, iy1, iz1, dx1, dy1, dz1)
    let x11: f64 = float_bits.lerp(wx, g011, g111)
    let y1: f64 = float_bits.lerp(wy, x01, x11)
    let r: f64 = float_bits.lerp(wz, y0, y1)
    return r
}

pub fn eval_cubic_bezier(cp4: usize, u: f64, out_deriv: usize) -> rec.Vec3f {
    let r: rec.Vec3f = ffi.lml_eval_cubic_bezier_f64(cp4, u, out_deriv)
    return r
}
