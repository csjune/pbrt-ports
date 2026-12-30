use render.intersection
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use render.shapes_ext
use render.spherical_rectangle
use std.native as mem

// Shape interpolation and sphere refinement keep their existing contracted
// arithmetic; they are not the medium's Ray::operator()(t).
fn shape_mul_add(o: rec.Vec3f, d: rec.Vec3f, t: f32) -> rec.Vec3f {
    let x: f32 = o.x + (d.x * t)
    let y: f32 = o.y + (d.y * t)
    let z: f32 = o.z + (d.z * t)
    let a: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let b: rec.Vec3f = vec.with_vec3f_1(a, y)
    let p: rec.Vec3f = vec.with_vec3f_2(b, z)
    return p
}

// Helper to load Vec3f at vertex index vi from float* arr
fn load_v3(arr: usize, vi: i32) -> rec.Vec3f {
    let o0: i64 = vi as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let x: f32 = mem.load_f32(arr + o0 as usize * 4)
    let y: f32 = mem.load_f32(arr + o1 as usize * 4)
    let z: f32 = mem.load_f32(arr + o2 as usize * 4)
    let r: rec.Vec3f = linalg_shims.vec3_make(x, y, z)
    return r
}

fn load_v2(arr: usize, vi: i32) -> rec.Vec2f {
    let o0: i64 = vi as i64 << 1
    let o1: i64 = o0 + 1
    let u: f32 = mem.load_f32(arr + o0 as usize * 4)
    let v: f32 = mem.load_f32(arr + o1 as usize * 4)
    let r0: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let r1: rec.Vec2f = vec.with_vec2f_1(r0, v)
    return r1
}

fn v3_comp(v: rec.Vec3f, c: i32) -> f32 {
    let is0: bool = c == 0
    let r0: f32 = if c == 1 { v.y } else { v.z }
    let r: f32 = if is0 { v.x } else { r0 }
    return r
}

pub fn tri_bounds(mesh: usize, tri_idx: i32) -> rec.Bounds3f {
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(idx + o2 as usize * 4)
    let v0: rec.Vec3f = load_v3(P, i0)
    let v1: rec.Vec3f = load_v3(P, i1)
    let v2: rec.Vec3f = load_v3(P, i2)
    let b0: rec.Bounds3f = linalg_shims.bounds3_empty()
    let b1: rec.Bounds3f = linalg_shims.bounds3_union_pt(b0, v0)
    let b2: rec.Bounds3f = linalg_shims.bounds3_union_pt(b1, v1)
    let b3: rec.Bounds3f = linalg_shims.bounds3_union_pt(b2, v2)
    return b3
}

pub fn tri_vertices(mesh: usize, tri_idx: i32) -> rec.Vec3fArray3 {
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(idx + o2 as usize * 4)
    let v0: rec.Vec3f = load_v3(P, i0)
    let v1: rec.Vec3f = load_v3(P, i1)
    let v2: rec.Vec3f = load_v3(P, i2)
    let r0: rec.Vec3fArray3 = rec.Vec3fArray3 { item0: v0, item1: rec.zero_vec3f(), item2: rec.zero_vec3f() }
    let r1: rec.Vec3fArray3 = vec.with_vec3f_array3_1(r0, v1)
    let r: rec.Vec3fArray3 = vec.with_vec3f_array3_2(r1, v2)
    return r
}

pub fn tri_area(mesh: usize, tri_idx: i32) -> f32 {
    let v: rec.Vec3fArray3 = tri_vertices(mesh, tri_idx)
    let v0: rec.Vec3f = v.item0
    let e1: rec.Vec3f = linalg_shims.vec3_sub(v.item1, v0)
    let e2: rec.Vec3f = linalg_shims.vec3_sub(v.item2, v0)
    let exponent: usize = mem.stack(4, 4)
    let cr: rec.Vec3f = intersection.scaled_cross(e1, e2, exponent)
    let len_value: f32 = linalg_shims.vec3_len(cr)
    return ffi.lml_ldexpf(0.5 as f32 * len_value, mem.load_i32(exponent))
}

// Uniformly sample point on triangle; writes *out_p, *out_n, and (if non-null) *out_uv; returns area PDF = 1 / area
fn tri_sample_area_uv(mesh: usize, tri_idx: i32, u: rec.Vec2f, out_p: usize, out_n: usize, out_uv: usize) -> f32 {
    let b: rec.Vec3f = sampling.sample_uniform_triangle_barycentric(u)
    let area: f32 = tri_point_uv(mesh, tri_idx, b, out_p, out_n, out_uv, 0)
    let az: bool = !(area > 0.0 as f32)
    let pdf: f32 = if az { 0.0 as f32 } else { 1.0 as f32 / area }
    return pdf
}

// gamma(n) times the sum of absolute weighted positions. Do not take
// abs after summing: vertex terms can cancel even at a nonzero error.
fn triangle_point_error(s0: rec.Vec3f, s1: rec.Vec3f, s2: rec.Vec3f, n: i32) -> rec.Vec3f {
    let gamma: f32 = float_bits.gamma(n)
    let as0x: f32 = ffi.fabs_f32(s0.x)
    let as1x: f32 = ffi.fabs_f32(s1.x)
    let as2x: f32 = ffi.fabs_f32(s2.x)
    let ex: f32 = gamma * ((as0x + as1x) + as2x)
    let as0y: f32 = ffi.fabs_f32(s0.y)
    let as1y: f32 = ffi.fabs_f32(s1.y)
    let as2y: f32 = ffi.fabs_f32(s2.y)
    let ey: f32 = gamma * ((as0y + as1y) + as2y)
    let as0z: f32 = ffi.fabs_f32(s0.z)
    let as1z: f32 = ffi.fabs_f32(s1.z)
    let as2z: f32 = ffi.fabs_f32(s2.z)
    let pErr: rec.Vec3f = linalg_shims.vec3_make(ex, ey, gamma * ((as0z + as1z) + as2z))
    return pErr
}

// The two sampling laws share point, geometric normal and alpha UVs.
// For emission, also return the interval midpoint and half-width via out_p/out_err.
// Return the face area, not its reciprocal.
pub fn tri_point_uv(mesh: usize, tri_idx: i32, b: rec.Vec3f, out_p: usize, out_n: usize, out_uv: usize, out_err: usize) -> f32 {
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
    let UV: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_UV)
    let idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let rev: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(idx + o2 as usize * 4)
    let v0: rec.Vec3f = load_v3(P, i0)
    let v1: rec.Vec3f = load_v3(P, i1)
    let v2: rec.Vec3f = load_v3(P, i2)
    let b0: f32 = b.x
    let b1: f32 = b.y
    let b2: f32 = b.z
    let s0: rec.Vec3f = linalg_shims.vec3_scale(v0, b0)
    let s1: rec.Vec3f = linalg_shims.vec3_scale(v1, b1)
    let p01: rec.Vec3f = linalg_shims.vec3_add(s0, s1)
    let weighted2: rec.Vec3f = linalg_shims.vec3_scale(v2, b2)
    let pt: rec.Vec3f = linalg_shims.vec3_add(p01, weighted2)
    var sample_p: rec.Vec3f = rec.zero_vec3f()
    if out_err != 0 {
        let s2: rec.Vec3f = linalg_shims.vec3_scale(v2, (1.0 as f32 - b0) - b1)
        let rad: rec.Vec3f = triangle_point_error(s0, s1, s2, 6)
        let interval: rec.Vec3fVec3fResult = point_bounds(pt, rad)
        let mid: rec.Vec3f = interval.a
        codec.write_vec3f(out_err, interval.b)
        sample_p = mid
    } else {
        sample_p = pt
    }
    codec.write_vec3f(out_p, sample_p)
    if out_uv != 0 {
        if UV != 0 {
            let u0_off: i64 = i0 as i64 << 1
            let u1_off: i64 = i1 as i64 << 1
            let u2_off: i64 = i2 as i64 << 1
            let uv0_p: usize = UV + u0_off as usize * 4
            let uv1_p: usize = UV + u1_off as usize * 4
            let uv2_p: usize = UV + u2_off as usize * 4
            let tu0: f32 = mem.load_f32(uv0_p)
            let tv0: f32 = mem.load_f32(uv0_p + 4)
            let tu1: f32 = mem.load_f32(uv1_p)
            let tv1: f32 = mem.load_f32(uv1_p + 4)
            let tu2: f32 = mem.load_f32(uv2_p)
            let tv2: f32 = mem.load_f32(uv2_p + 4)
            let iu0: f32 = b0 * tu0
            let iu1: f32 = iu0 + (b1 * tu1)
            let iu: f32 = iu1 + (b2 * tu2)
            let iv0: f32 = b0 * tv0
            let iv1: f32 = iv0 + (b1 * tv1)
            let iv: f32 = iv1 + (b2 * tv2)
            let uv_r0: rec.Vec2f = rec.Vec2f { x: iu, y: 0.0 }
            let uv_r: rec.Vec2f = vec.with_vec2f_1(uv_r0, iv)
            codec.write_vec2f(out_uv, uv_r)
        } else {
            let duv0: rec.Vec2f = rec.Vec2f { x: b1 + b2, y: 0.0 }
            let duv: rec.Vec2f = vec.with_vec2f_1(duv0, b2)
            codec.write_vec2f(out_uv, duv)
        }
    }
    let e1: rec.Vec3f = linalg_shims.vec3_sub(v1, v0)
    let e2: rec.Vec3f = linalg_shims.vec3_sub(v2, v0)
    let exponent: usize = mem.stack(4, 4)
    let cr: rec.Vec3f = intersection.scaled_cross(e1, e2, exponent)
    let len_value: f32 = linalg_shims.vec3_len(cr)
    let area: f32 = ffi.lml_ldexpf(0.5 as f32 * len_value, mem.load_i32(exponent))
    let gn0: rec.Vec3f = linalg_shims.vec3_normalize(cr)
    let gn_neg: rec.Vec3f = linalg_shims.vec3_neg(gn0)
    let gn_base: rec.Vec3f = if (rev & 1) != 0 { gn_neg } else { gn0 }
    var gn: rec.Vec3f = rec.zero_vec3f()
    if N != 0 {
        let sn0: rec.Vec3f = load_v3(N, i0)
        let sn1: rec.Vec3f = load_v3(N, i1)
        let sn2: rec.Vec3f = load_v3(N, i2)
        let sns0: rec.Vec3f = linalg_shims.vec3_scale(sn0, b0)
        let sns1: rec.Vec3f = linalg_shims.vec3_scale(sn1, b1)
        let sns2: rec.Vec3f = linalg_shims.vec3_scale(sn2, b2)
        let sns01: rec.Vec3f = linalg_shims.vec3_add(sns0, sns1)
        let sns_raw: rec.Vec3f = linalg_shims.vec3_add(sns01, sns2)
        let sns_l2: f32 = linalg_shims.vec3_len_sq(sns_raw)
        let sns_ok: bool = sns_l2 > 0.0 as f32
        let gn_ff: rec.Vec3f = linalg_shims.vec3_face_forward(gn_base, sns_raw)
        let gn_n: rec.Vec3f = if sns_ok { gn_ff } else { gn_base }
        gn = gn_n
    } else {
        gn = gn_base
    }
    codec.write_vec3f(out_n, gn)
    return area
}

// Uniformly sample point on triangle; writes *out_p, *out_n, returns area PDF = 1 / area
pub fn tri_sample_area(mesh: usize, tri_idx: i32, u: rec.Vec2f, out_p: usize, out_n: usize) -> f32 {
    let pdf: f32 = tri_sample_area_uv(mesh, tri_idx, u, out_p, out_n, 0)
    return pdf
}

// Core watertight test; returns 1 on hit (writes t, b0, b1, b2), 0 on miss.
pub fn tri_intersect_core(ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, v0: rec.Vec3f, v1: rec.Vec3f, v2: rec.Vec3f, out_t: usize, out_b0: usize, out_b1: usize, out_b2: usize) -> i32 {
    if !intersection.nondegenerate(v0, v1, v2) { return 0 }
    let p0t: rec.Vec3f = linalg_shims.vec3_sub(v0, ro)
    let p1t: rec.Vec3f = linalg_shims.vec3_sub(v1, ro)
    let p2t: rec.Vec3f = linalg_shims.vec3_sub(v2, ro)
    let adx: f32 = ffi.fabs_f32(rd.x)
    let ady: f32 = ffi.fabs_f32(rd.y)
    let adz: f32 = ffi.fabs_f32(rd.z)
    let y_gt_x: bool = ady >= adx
    let k0: i32 = y_gt_x as i32
    let m0: f32 = if y_gt_x { ady } else { adx }
    let kz: i32 = if adz >= m0 { 2 } else { k0 }
    let kx0: i32 = kz + 1
    let kx: i32 = if kx0 == 3 { 0 } else { kx0 }
    let ky0: i32 = kx + 1
    let ky: i32 = if ky0 == 3 { 0 } else { ky0 }
    let rdx: f32 = v3_comp(rd, kx)
    let rdy: f32 = v3_comp(rd, ky)
    let rdz: f32 = v3_comp(rd, kz)
    let rdz_z: bool = !(rdz < 0.0 as f32 || rdz > 0.0 as f32)
    let rdxy_u: bool = rdx != rdx || rdy != rdy
    let tm_bad: bool = !(tmax > 0.0 as f32)
    if (rdz_z || rdxy_u) || tm_bad {
        return 0
    }
    let sx: f32 = rdx / rdz
    let sy: f32 = rdy / rdz
    let nsx: f32 = -sx
    let nsy: f32 = -sy
    let sz: f32 = 1.0 as f32 / rdz
    let p0x0: f32 = v3_comp(p0t, kx)
    let p0y0: f32 = v3_comp(p0t, ky)
    let p0z0: f32 = v3_comp(p0t, kz)
    let p1x0: f32 = v3_comp(p1t, kx)
    let p1y0: f32 = v3_comp(p1t, ky)
    let p1z0: f32 = v3_comp(p1t, kz)
    let p2x0: f32 = v3_comp(p2t, kx)
    let p2y0: f32 = v3_comp(p2t, ky)
    let p2z0: f32 = v3_comp(p2t, kz)
    let raw0x: f32 = p0x0 + (nsx * p0z0)
    let raw0y: f32 = p0y0 + (nsy * p0z0)
    let raw1x: f32 = p1x0 + (nsx * p1z0)
    let raw1y: f32 = p1y0 + (nsy * p1z0)
    let raw2x: f32 = p2x0 + (nsx * p2z0)
    let raw2y: f32 = p2y0 + (nsy * p2z0)
    let axis_x: rec.Vec3f = intersection.project_axis(linalg_shims.vec3_make(raw0x, raw1x, raw2x), v0, v1, v2, ro, kx, kz, rdx, rdz)
    let p0x: f32 = axis_x.x
    let p1x: f32 = axis_x.y
    let p2x: f32 = axis_x.z
    let axis_y: rec.Vec3f = intersection.project_axis(linalg_shims.vec3_make(raw0y, raw1y, raw2y), v0, v1, v2, ro, ky, kz, rdy, rdz)
    let p0y: f32 = axis_y.x
    let p1y: f32 = axis_y.y
    let p2y: f32 = axis_y.z
    let e0_f: f32 = float_bits.diff_of_products(p1x, p2y, p1y, p2x)
    let e1_f: f32 = float_bits.diff_of_products(p2x, p0y, p2y, p0x)
    let e2_f: f32 = float_bits.diff_of_products(p0x, p1y, p0y, p1x)
    let z0: bool = e0_f == 0.0 as f32
    let z1: bool = e1_f == 0.0 as f32
    let z2: bool = e2_f == 0.0 as f32
    var e0: f32 = 0.0
    var e1: f32 = 0.0
    var e2: f32 = 0.0
    if (z0 || z1) || z2 {
        let d0x: f64 = p0x as f64
        let d0y: f64 = p0y as f64
        let d1x: f64 = p1x as f64
        let d1y: f64 = p1y as f64
        let d2x: f64 = p2x as f64
        let d2y: f64 = p2y as f64
        let m0a: f64 = d1x * d2y
        let e0_d: f64 = m0a - (d1y * d2x)
        let m1a: f64 = d2x * d0y
        let e1_d: f64 = m1a - (d2y * d0x)
        let m2a: f64 = d0x * d1y
        let e2_d: f64 = m2a - (d0y * d1x)
        let e0_fb: f32 = e0_d as f32
        let e1_fb: f32 = e1_d as f32
        let e2_fb: f32 = e2_d as f32
        e0 = e0_fb
        e1 = e1_fb
        e2 = e2_fb
    } else {
        e0 = e0_f
        e1 = e1_f
        e2 = e2_f
    }
    let lt0: bool = e0 < 0.0 as f32
    let lt1: bool = e1 < 0.0 as f32
    let lt2: bool = e2 < 0.0 as f32
    let gt0: bool = e0 > 0.0 as f32
    let gt1: bool = e1 > 0.0 as f32
    let gt2: bool = e2 > 0.0 as f32
    let any_lt: bool = (lt0 || lt1) || lt2
    if any_lt && ((gt0 || gt1) || gt2) {
        return 0
    }
    let det: f32 = (e0 + e1) + e2
    if !(det < 0.0 as f32 || det > 0.0 as f32) {
        return 0
    }
    let p0z: f32 = sz * p0z0
    let p1z: f32 = sz * p1z0
    let p2z: f32 = sz * p2z0
    let ts0: f32 = e0 * p0z
    let ts1: f32 = ts0 + (e1 * p1z)
    let t_scaled: f32 = ts1 + (e2 * p2z)
    let det_pos: bool = det > 0.0 as f32
    let dt_max: f32 = tmax * det
    let bad_p0: bool = !(t_scaled > 0.0 as f32)
    let bad_p: bool = bad_p0 || !(t_scaled <= dt_max)
    let bad_n0: bool = !(t_scaled < 0.0 as f32)
    let bad_t: bool = if det_pos { bad_p } else { bad_n0 || !(t_scaled >= dt_max) }
    if bad_t {
        return 0
    }
    let inv_det: f32 = 1.0 as f32 / det
    let b0: f32 = e0 * inv_det
    let b1: f32 = e1 * inv_det
    let b2: f32 = e2 * inv_det
    let t: f32 = t_scaled * inv_det
    let ap0z: f32 = ffi.fabs_f32(p0z)
    let ap1z: f32 = ffi.fabs_f32(p1z)
    let ap2z: f32 = ffi.fabs_f32(p2z)
    let mz0: f32 = ffi.maxnum_f32(ap0z, ap1z)
    let maxZt: f32 = ffi.maxnum_f32(mz0, ap2z)
    let g3: f32 = float_bits.gamma(3)
    let deltaZ: f32 = g3 * maxZt
    let ap0x: f32 = ffi.fabs_f32(p0x)
    let ap1x: f32 = ffi.fabs_f32(p1x)
    let ap2x: f32 = ffi.fabs_f32(p2x)
    let mx0: f32 = ffi.maxnum_f32(ap0x, ap1x)
    let maxXt: f32 = ffi.maxnum_f32(mx0, ap2x)
    let ap0y: f32 = ffi.fabs_f32(p0y)
    let ap1y: f32 = ffi.fabs_f32(p1y)
    let ap2y: f32 = ffi.fabs_f32(p2y)
    let my0: f32 = ffi.maxnum_f32(ap0y, ap1y)
    let maxYt: f32 = ffi.maxnum_f32(my0, ap2y)
    let g5: f32 = float_bits.gamma(5)
    let xz: f32 = maxXt + maxZt
    let yz: f32 = maxYt + maxZt
    let deltaX: f32 = g5 * xz
    let deltaY: f32 = g5 * yz
    let g2: f32 = float_bits.gamma(2)
    let de0_t: f32 = (g2 * maxXt) * maxYt
    let de1_t: f32 = de0_t + (deltaY * maxXt)
    let deltaE: f32 = 2.0 as f32 * (de1_t + (deltaX * maxYt))
    let ae0: f32 = ffi.fabs_f32(e0)
    let ae1: f32 = ffi.fabs_f32(e1)
    let ae2: f32 = ffi.fabs_f32(e2)
    let me0: f32 = ffi.maxnum_f32(ae0, ae1)
    let maxE: f32 = ffi.maxnum_f32(me0, ae2)
    let dt0: f32 = (g3 * maxE) * maxZt
    let dt1: f32 = dt0 + (deltaE * maxZt)
    let dt3: f32 = 3.0 as f32 * (dt1 + (deltaZ * maxE))
    let ainv: f32 = ffi.fabs_f32(inv_det)
    if !(t > (dt3 * ainv)) {
        let nearest: f32 = ffi.minnum_f32(p0z, ffi.minnum_f32(p1z, p2z))
        if !(t > 0.0 as f32 && nearest > deltaZ) { return 0 }
    }
    if out_t == 0 { return 1 }
    mem.store_f32(out_t, t)
    mem.store_f32(out_b0, b0)
    mem.store_f32(out_b1, b1)
    mem.store_f32(out_b2, b2)
    return 1
}

pub fn tri_intersect_p(mesh: usize, tri_idx: i32, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> i32 {
    let t: usize = mem.stack(4, 4)
    let b0: usize = mem.stack(4, 4)
    let b1: usize = mem.stack(4, 4)
    let b2: usize = mem.stack(4, 4)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(idx + o2 as usize * 4)
    let v0: rec.Vec3f = load_v3(P, i0)
    let v1: rec.Vec3f = load_v3(P, i1)
    let v2: rec.Vec3f = load_v3(P, i2)
    let ok_value: i32 = tri_intersect_core(ro, rd, tmax, v0, v1, v2, t, b0, b1, b2)
    return ok_value
}

// Compute each component of (a*x - b*y)/det with cancellation compensation.
fn tri_partial(a: f32, x: rec.Vec3f, b: f32, y: rec.Vec3f, inv_det: f32) -> rec.Vec3f {
    let n0: f32 = float_bits.diff_of_products(a, x.x, b, y.x)
    let n1: f32 = float_bits.diff_of_products(a, x.y, b, y.y)
    let n2: f32 = float_bits.diff_of_products(a, x.z, b, y.z)
    let numer: rec.Vec3f = linalg_shims.vec3_make(n0, n1, n2)
    let res: rec.Vec3f = linalg_shims.vec3_scale(numer, inv_det)
    return res
}

// Exact FP32 SoA lane. Successive coordinates are eight floats apart.
fn load_tri8_vertex(x: usize) -> rec.Vec3f {
    let a: f32 = mem.load_f32(x)
    let b: f32 = mem.load_f32(x + 32)
    let c: f32 = mem.load_f32(x + 64)
    let v0: rec.Vec3f = rec.Vec3f { x: a, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, b)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, c)
    return v2
}

pub fn tri_fill_si(mesh: usize, mesh_id: i32, tri_idx: i32, rd: rec.Vec3f, t: f32, b0: f32, b1: f32, b2: f32, out_si: usize) {
    tri_fill_si_lane(mesh, mesh_id, tri_idx, rd, t, b0, b1, b2, out_si, 0)
}

pub fn tri_fill_si_lane(mesh: usize, mesh_id: i32, tri_idx: i32, rd: rec.Vec3f, t: f32, b0: f32, b1: f32, b2: f32, out_si: usize, lane: usize) {
    let dpdu_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let dpdv_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
    let UV: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_UV)
    let idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let mat_id: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID)
    let al_base: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE)
    let emissive: bool = al_base >= 0
    let al_id: i32 = if emissive { al_base + tri_idx } else { -1 }
    let rev: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
    let in_med: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID)
    let out_med: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(idx + o2 as usize * 4)
    var v0: rec.Vec3f = rec.zero_vec3f()
    var v1: rec.Vec3f = rec.zero_vec3f()
    var v2: rec.Vec3f = rec.zero_vec3f()
    if lane == 0 {
        let mv0: rec.Vec3f = load_v3(P, i0)
        let mv1: rec.Vec3f = load_v3(P, i1)
        let mv2: rec.Vec3f = load_v3(P, i2)
        v0 = mv0
        v1 = mv1
        v2 = mv2
    } else {
        let pv0: rec.Vec3f = load_tri8_vertex(lane)
        let pv1: rec.Vec3f = load_tri8_vertex(lane + 96)
        let pv2: rec.Vec3f = load_tri8_vertex(lane + 192)
        v0 = pv0
        v1 = pv1
        v2 = pv2
    }
    let s0: rec.Vec3f = linalg_shims.vec3_scale(v0, b0)
    let s1: rec.Vec3f = linalg_shims.vec3_scale(v1, b1)
    let s2: rec.Vec3f = linalg_shims.vec3_scale(v2, b2)
    let p01: rec.Vec3f = linalg_shims.vec3_add(s0, s1)
    let rawPoint: rec.Vec3f = linalg_shims.vec3_add(p01, s2)
    let radius: rec.Vec3f = triangle_point_error(s0, s1, s2, 7)
    let bounds: rec.Vec3fVec3fResult = point_bounds(rawPoint, radius)
    let pHit: rec.Vec3f = bounds.a
    let pErr: rec.Vec3f = bounds.b
    let dp02: rec.Vec3f = linalg_shims.vec3_sub(v0, v2)
    let dp12: rec.Vec3f = linalg_shims.vec3_sub(v1, v2)
    let cr: rec.Vec3f = intersection.cross_for_direction(dp02, dp12)
    let gn0: rec.Vec3f = intersection.normalize_interaction_direction(cr)
    let gn_neg: rec.Vec3f = linalg_shims.vec3_neg(gn0)
    let gn: rec.Vec3f = if (rev & 1) != 0 { gn_neg } else { gn0 }
    let has_n: bool = N != 0
    var n0_in: rec.Vec3f = rec.zero_vec3f()
    var n1_in: rec.Vec3f = rec.zero_vec3f()
    var n2_in: rec.Vec3f = rec.zero_vec3f()
    var ns: rec.Vec3f = rec.zero_vec3f()
    if has_n {
        let n0: rec.Vec3f = load_v3(N, i0)
        let n1: rec.Vec3f = load_v3(N, i1)
        let n2: rec.Vec3f = load_v3(N, i2)
        let ns0: rec.Vec3f = linalg_shims.vec3_scale(n0, b0)
        let ns1: rec.Vec3f = linalg_shims.vec3_scale(n1, b1)
        let ns2: rec.Vec3f = linalg_shims.vec3_scale(n2, b2)
        let ns01: rec.Vec3f = linalg_shims.vec3_add(ns0, ns1)
        let ns_raw: rec.Vec3f = linalg_shims.vec3_add(ns01, ns2)
        let ns_l2: f32 = linalg_shims.vec3_len_sq(ns_raw)
        let ns_ok: bool = ns_l2 > 0.0 as f32
        let ns_norm: rec.Vec3f = intersection.normalize_interaction_direction(ns_raw)
        let ns_c: rec.Vec3f = if ns_ok { ns_norm } else { gn }
        n0_in = n0
        n1_in = n1
        n2_in = n2
        ns = ns_c
    } else {
        n0_in = rec.zero_vec3f()
        n1_in = rec.zero_vec3f()
        n2_in = rec.zero_vec3f()
        ns = gn
    }
    let n_fin: rec.Vec3f = linalg_shims.vec3_face_forward(gn, ns)
    var uv: rec.Vec2f = rec.zero_vec2f()
    var c_u0: f32 = 0.0
    var c_v0: f32 = 0.0
    var c_u1: f32 = 0.0
    var c_v1: f32 = 0.0
    var c_u2: f32 = 0.0
    var c_v2: f32 = 0.0
    if UV != 0 {
        let uv0: rec.Vec2f = load_v2(UV, i0)
        let uv1: rec.Vec2f = load_v2(UV, i1)
        let uv2: rec.Vec2f = load_v2(UV, i2)
        let u0: f32 = uv0.x
        let v0u: f32 = uv0.y
        let u1: f32 = uv1.x
        let v1u: f32 = uv1.y
        let u2: f32 = uv2.x
        let v2u: f32 = uv2.y
        let uu0: f32 = b0 * u0
        let uu1: f32 = uu0 + (b1 * u1)
        let uu: f32 = uu1 + (b2 * u2)
        let vv0: f32 = b0 * v0u
        let vv1: f32 = vv0 + (b1 * v1u)
        let vv: f32 = vv1 + (b2 * v2u)
        let uva: rec.Vec2f = rec.Vec2f { x: uu, y: 0.0 }
        let uv_i: rec.Vec2f = vec.with_vec2f_1(uva, vv)
        uv = uv_i
        c_u0 = u0
        c_v0 = v0u
        c_u1 = u1
        c_v1 = v1u
        c_u2 = u2
        c_v2 = v2u
    } else {
        let du: f32 = b1 + b2
        let dv: f32 = b2 + 0.0 as f32
        let duva: rec.Vec2f = rec.Vec2f { x: du, y: 0.0 }
        let uv_d: rec.Vec2f = vec.with_vec2f_1(duva, dv)
        uv = uv_d
        c_u0 = 0.0 as f32
        c_v0 = 0.0 as f32
        c_u1 = 1.0 as f32
        c_v1 = 0.0 as f32
        c_u2 = 1.0 as f32
        c_v2 = 1.0 as f32
    }
    var visit_fb_deriv: bool = false
    let duv02x: f32 = c_u0 - c_u2
    let duv02y: f32 = c_v0 - c_v2
    let duv12x: f32 = c_u1 - c_u2
    let duv12y: f32 = c_v1 - c_v2
    let det_uv: f32 = float_bits.diff_of_products(duv02x, duv12y, duv02y, duv12x)
    let det_abs: f32 = ffi.fabs_f32(det_uv)
    let uv_det_ok: bool = det_abs >= 1e-9 as f32
    var dpdu: rec.Vec3f = rec.zero_vec3f()
    var dpdv: rec.Vec3f = rec.zero_vec3f()
    if uv_det_ok {
        let inv_uvd: f32 = 1.0 as f32 / det_uv
        let dpdu_uv: rec.Vec3f = tri_partial(duv12y, dp02, duv02y, dp12, inv_uvd)
        let dpdv_uv: rec.Vec3f = tri_partial(duv02x, dp12, duv12x, dp02, inv_uvd)
        let uv_cr: rec.Vec3f = intersection.cross_for_direction(dpdu_uv, dpdv_uv)
        let uv_cr2: f32 = linalg_shims.vec3_len_sq(uv_cr)
        if uv_cr2 > 0.0 as f32 {
            dpdu = dpdu_uv
            dpdv = dpdv_uv
        } else {
            visit_fb_deriv = true
        }
    } else {
        visit_fb_deriv = true
    }
    if visit_fb_deriv {
        let fb_e2: rec.Vec3f = linalg_shims.vec3_sub(v2, v0)
        let fb_e1: rec.Vec3f = linalg_shims.vec3_sub(v1, v0)
        let fb_cr: rec.Vec3f = intersection.cross_for_direction(fb_e2, fb_e1)
        let fb_normal: rec.Vec3f = intersection.normalize_interaction_direction(fb_cr)
        linalg_shims.orthonormal_basis_from_unit_vector(fb_normal, dpdu_a, dpdv_a)
        let dpdu_fb: rec.Vec3f = codec.read_vec3f(dpdu_a)
        let dpdv_fb: rec.Vec3f = codec.read_vec3f(dpdv_a)
        dpdu = dpdu_fb
        dpdv = dpdv_fb
    }
    let wo: rec.Vec3f = linalg_shims.vec3_neg(rd)
    let wo_n: rec.Vec3f = quadric_normalize(wo)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_P, pHit)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_ERROR, pErr)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_WO, wo_n)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_NORMAL, n_fin)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_NORMAL, ns)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDU, dpdu)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDV, dpdv)
    let shdu_p: usize = out_si + layout.SURFACE_INTERACTION_SHADING_DPDU
    let shdv_p: usize = out_si + layout.SURFACE_INTERACTION_SHADING_DPDV
    codec.write_vec3f(shdu_p, dpdu)
    codec.write_vec3f(shdv_p, dpdv)
    codec.write_vec2f(out_si + layout.SURFACE_INTERACTION_UV, uv)
    mem.store_f32(out_si + layout.SURFACE_INTERACTION_T, t)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MATERIAL, mat_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_LIGHT, al_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MESH, if has_n { mesh_id | 1073741824 } else { mesh_id })
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_FACE, tri_idx)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_INSIDE, in_med)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_OUTSIDE, out_med)
    let f15: usize = out_si + layout.SURFACE_INTERACTION_DNDU
    let f16: usize = out_si + layout.SURFACE_INTERACTION_DNDV
    if has_n {
        let ts: rec.Vec3f = intersection.cross_for_direction(ns, dpdu)
        let ts2: f32 = linalg_shims.vec3_len_sq(ts)
        if ts2 > 0.0 as f32 {
            let ss: rec.Vec3f = intersection.cross_for_direction(ts, ns)
            codec.write_vec3f(shdu_p, ss)
            codec.write_vec3f(shdv_p, ts)
        } else {
            linalg_shims.orthonormal_basis_from_unit_vector(ns, shdu_p, shdv_p)
        }
        let dn02: rec.Vec3f = linalg_shims.vec3_sub(n0_in, n2_in)
        let dn12: rec.Vec3f = linalg_shims.vec3_sub(n1_in, n2_in)
        if uv_det_ok {
            let inv_dn: f32 = 1.0 as f32 / det_uv
            let dndu: rec.Vec3f = tri_partial(duv12y, dn02, duv02y, dn12, inv_dn)
            let dndv: rec.Vec3f = tri_partial(duv02x, dn12, duv12x, dn02, inv_dn)
            codec.write_vec3f(f15, dndu)
            codec.write_vec3f(f16, dndv)
            return
        }
        let dn20: rec.Vec3f = linalg_shims.vec3_neg(dn02)
        let dn10: rec.Vec3f = linalg_shims.vec3_sub(n1_in, n0_in)
        let dn: rec.Vec3f = intersection.cross_for_direction(dn20, dn10)
        let dn2: f32 = linalg_shims.vec3_len_sq(dn)
        if dn2 > 0.0 as f32 {
            linalg_shims.orthonormal_basis_from_unit_vector(dn, f15, f16)
            return
        }
    }
    codec.write_vec3f(f15, rec.zero_vec3f())
    codec.write_vec3f(f16, rec.zero_vec3f())
}

pub fn tri_intersect(mesh: usize, mesh_id: i32, tri_idx: i32, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_si: usize) -> i32 {
    let t_v: usize = mem.stack(4, 4)
    let b0_v: usize = mem.stack(4, 4)
    let b1_v: usize = mem.stack(4, 4)
    let b2_v: usize = mem.stack(4, 4)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(idx + o2 as usize * 4)
    let v0: rec.Vec3f = load_v3(P, i0)
    let v1: rec.Vec3f = load_v3(P, i1)
    let v2: rec.Vec3f = load_v3(P, i2)
    let ok_value: i32 = tri_intersect_core(ro, rd, tmax, v0, v1, v2, t_v, b0_v, b1_v, b2_v)
    if ok_value == 0 {
        return 0
    }
    let t: f32 = mem.load_f32(t_v)
    let b0: f32 = mem.load_f32(b0_v)
    let b1: f32 = mem.load_f32(b1_v)
    let b2: f32 = mem.load_f32(b2_v)
    tri_fill_si(mesh, mesh_id, tri_idx, rd, t, b0, b1, b2, out_si)
    return 1
}

pub fn mat4_swaps_handedness(m: usize) -> i32 {
    let r: i32 = ffi.lml_mat4_swaps_handedness(m)
    return r
}

// Transform an object-space Bounds3f by SquareMatrix4 (via lml-ext/linalg)
pub fn xform_apply_bounds(m: usize, b: rec.Bounds3f) -> rec.Bounds3f {
    let r: rec.Bounds3f = ffi.lml_xform_apply_bounds(m, b)
    return r
}

fn mat4_apply_point_affine(m: usize, p: rec.Vec3f) -> rec.Vec3f {
    let vp0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 }, p.x)
    let vp1: rec.F32x4 = vec.with_f32x4_1(vp0, p.y)
    let vp: rec.F32x4 = vec.with_f32x4_2(vp1, p.z)
    let r0: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS)
    let r1: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 16)
    let r2: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 32)
    let r3: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 48)
    let p0: rec.F32x4 = vec.fmul_f32x4(r0, vp)
    let p1: rec.F32x4 = vec.fmul_f32x4(r1, vp)
    let p2: rec.F32x4 = vec.fmul_f32x4(r2, vp)
    let a0: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(p0, p1)
    let a1: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(p0, p1)
    let s01: rec.F32x4 = vec.fadd_f32x4(a0, a1)
    let b0: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(p2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let b1: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(p2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let s23: rec.F32x4 = vec.fadd_f32x4(b0, b1)
    let even: rec.F32x4 = vec.swizzle_f32x4_0_2_4_6(s01, s23)
    let odd: rec.F32x4 = vec.swizzle_f32x4_1_3_5_7(s01, s23)
    let res4: rec.F32x4 = vec.fadd_f32x4(even, odd)
    let ne3: rec.Flagx4 = vec.une_f32x4_to_flagx4(r3, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 })
    let is_aff: bool = vec.pack_flagx4(ne3) == 0
    if !is_aff {
        let p3: rec.F32x4 = vec.fmul_f32x4(r3, vp)
        let w_sh1: rec.F32x4 = vec.swizzle_f32x4_2_3_0_1(p3, rec.zero_f32x4())
        let w_s1: rec.F32x4 = vec.fadd_f32x4(p3, w_sh1)
        let w_sh2: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(w_s1, rec.zero_f32x4())
        let wpf: f32 = vec.fadd_f32x4(w_s1, w_sh2).x
        if !(wpf == 1.0 as f32) {
            let vinv0: rec.F32x4 = rec.F32x4 { x: (1.0 as f32 / wpf), y: 0.0, z: 0.0, w: 0.0 }
            let vinv: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vinv0, rec.zero_f32x4())
            let rdiv: rec.F32x4 = vec.fmul_f32x4(res4, vinv)
            let rp: rec.Vec3f = linalg_shims.vec3_make(rdiv.x, rdiv.y, rdiv.z)
            return rp
        }
    }
    let ra: rec.Vec3f = linalg_shims.vec3_make(res4.x, res4.y, res4.z)
    return ra
}

fn mat4_apply_vec_affine(m: usize, v: rec.Vec3f) -> rec.Vec3f {
    let vv0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, v.x)
    let vv1: rec.F32x4 = vec.with_f32x4_1(vv0, v.y)
    let vv: rec.F32x4 = vec.with_f32x4_2(vv1, v.z)
    let r0: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS)
    let r1: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 16)
    let r2: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 32)
    let p0: rec.F32x4 = vec.fmul_f32x4(r0, vv)
    let p1: rec.F32x4 = vec.fmul_f32x4(r1, vv)
    let p2: rec.F32x4 = vec.fmul_f32x4(r2, vv)
    let a0: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(p0, p1)
    let a1: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(p0, p1)
    let s01: rec.F32x4 = vec.fadd_f32x4(a0, a1)
    let b0: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(p2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let b1: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(p2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let s23: rec.F32x4 = vec.fadd_f32x4(b0, b1)
    let even: rec.F32x4 = vec.swizzle_f32x4_0_2_4_6(s01, s23)
    let odd: rec.F32x4 = vec.swizzle_f32x4_1_3_5_7(s01, s23)
    let res4: rec.F32x4 = vec.fadd_f32x4(even, odd)
    let r: rec.Vec3f = linalg_shims.vec3_make(res4.x, res4.y, res4.z)
    return r
}

fn mat4_apply_normal_inline(mi: usize, n: rec.Vec3f) -> rec.Vec3f {
    let r0: rec.F32x4 = codec.read_f32x4(mi + layout.SQUARE_MATRIX4_ROWS)
    let r1: rec.F32x4 = codec.read_f32x4(mi + layout.SQUARE_MATRIX4_ROWS + 16)
    let r2: rec.F32x4 = codec.read_f32x4(mi + layout.SQUARE_MATRIX4_ROWS + 32)
    let v0: rec.F32x4 = rec.F32x4 { x: n.x, y: 0.0, z: 0.0, w: 0.0 }
    let vx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v0, rec.zero_f32x4())
    let v1: rec.F32x4 = rec.F32x4 { x: n.y, y: 0.0, z: 0.0, w: 0.0 }
    let vy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v1, rec.zero_f32x4())
    let v2: rec.F32x4 = rec.F32x4 { x: n.z, y: 0.0, z: 0.0, w: 0.0 }
    let vz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v2, rec.zero_f32x4())
    let p0: rec.F32x4 = vec.fmul_f32x4(r0, vx)
    let p1: rec.F32x4 = vec.fadd_f32x4(p0, vec.fmul_f32x4(r1, vy))
    let p2: rec.F32x4 = vec.fadd_f32x4(p1, vec.fmul_f32x4(r2, vz))
    let r: rec.Vec3f = linalg_shims.vec3_make(p2.x, p2.y, p2.z)
    return r
}

pub fn shape_bounds(shape: usize) -> rec.Bounds3f {
    let kind: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_KIND)
    if kind == 3 {
        let blb: rec.Bounds3f = shapes_ext.bilinear_bounds(shape)
        return blb
    }
    let r: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    let p1: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P1)
    let p2: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P2)
    let nr: f32 = -r
    let is_disk: bool = kind == 1
    let z0: f32 = if is_disk { p1 } else { p1 }
    let z1: f32 = if is_disk { p1 } else { p2 }
    let lo: rec.Vec3f = linalg_shims.vec3_make(nr, nr, z0)
    let hi: rec.Vec3f = linalg_shims.vec3_make(r, r, z1)
    let b0: rec.Bounds3f = rec.Bounds3f { lo, hi: rec.zero_vec3f() }
    let b1: rec.Bounds3f = vec.with_bounds3f_1(b0, hi)
    let wb: rec.Bounds3f = xform_apply_bounds((shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT) + layout.TRANSFORM_MATRIX, b1)
    return wb
}

pub fn shape_area(shape: usize) -> f32 {
    let kind: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_KIND)
    if kind == 3 {
        let bla: f32 = shapes_ext.bilinear_area(shape)
        return bla
    }
    let r: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    let p1: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P1)
    let p2: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P2)
    let phi: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P3)
    if kind != 1 {
        let dz: f32 = p2 - p1
        return (phi * r) * dz
    }
    let r2: f32 = r * r
    let dr2: f32 = r2 - (p2 * p2)
    return (0.5 as f32 * phi) * dr2
}

fn qi_mid(i: rec.Interval) -> f32 {
    return (i.lo + i.hi) * 0.5 as f32
}

// A Point3fi is reconstructed from outward-rounded bounds at each space
// change. Its Error() is half their width, not the input radius.
pub fn point_bounds(p: rec.Vec3f, e: rec.Vec3f) -> rec.Vec3fVec3fResult {
    let i0: rec.Interval = float_bits.interval_from_err(p.x, e.x)
    let i1: rec.Interval = float_bits.interval_from_err(p.y, e.y)
    let i2: rec.Interval = float_bits.interval_from_err(p.z, e.z)
    let r: rec.Vec3fVec3fResult = point_intervals(i0, i1, i2)
    return r
}

fn point_intervals(i0: rec.Interval, i1: rec.Interval, i2: rec.Interval) -> rec.Vec3fVec3fResult {
    let m0: f32 = qi_mid(i0)
    let err0: f32 = (i0.hi - i0.lo) * 0.5 as f32
    let m1: f32 = qi_mid(i1)
    let err1: f32 = (i1.hi - i1.lo) * 0.5 as f32
    let m2: f32 = qi_mid(i2)
    let err2: f32 = (i2.hi - i2.lo) * 0.5 as f32
    let mid: rec.Vec3f = linalg_shims.vec3_make(m0, m1, m2)
    let err_value: rec.Vec3f = linalg_shims.vec3_make(err0, err1, err2)
    let r0: rec.Vec3fVec3fResult = rec.Vec3fVec3fResult { a: mid, b: rec.zero_vec3f() }
    let r: rec.Vec3fVec3fResult = vec.with_vec3f_vec3f_result_1(r0, err_value)
    return r
}

// Point3fi groups the translation with z. Its error bound sums the magnitudes
// in row order and propagates the incoming error separately.
fn point_interval_row(row: rec.F32x4, p: rec.Vec3f, e: rec.Vec3f) -> rec.F32F32Result {
    let a: f32 = row.x
    let b: f32 = row.y
    let c: f32 = row.z
    let d: f32 = row.w
    let ax: f32 = a * p.x
    let by: f32 = b * p.y
    let cz: f32 = c * p.z
    let xy: f32 = ax + by
    let pos: f32 = xy + (cz + d)
    let mx: f32 = ffi.fabs_f32(ax)
    let my: f32 = ffi.fabs_f32(by)
    let mz: f32 = ffi.fabs_f32(cz)
    let mw: f32 = ffi.fabs_f32(d)
    let mag: f32 = ((mx + my) + mz) + mw
    let ma: f32 = ffi.fabs_f32(a)
    let mb: f32 = ffi.fabs_f32(b)
    let mc: f32 = ffi.fabs_f32(c)
    let ea: f32 = ma * e.x
    let eb: f32 = mb * e.y
    let ec: f32 = mc * e.z
    let err_value: f32 = (ea + eb) + ec
    let g: f32 = float_bits.gamma(3)
    let prop: f32 = (1.0 as f32 + g) * err_value
    let radius: f32 = prop + (g * mag)
    let r0: rec.F32F32Result = rec.F32F32Result { a: pos, b: 0.0 }
    let r: rec.F32F32Result = vec.with_f32_f32_result_1(r0, radius)
    return r
}

pub fn transform_hit_bounds(m: usize, p: rec.Vec3f, e: rec.Vec3f) -> rec.Vec3fVec3fResult {
    let xrow: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS)
    let xpair: rec.F32F32Result = point_interval_row(xrow, p, e)
    let yrow: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 16)
    let ypair: rec.F32F32Result = point_interval_row(yrow, p, e)
    let zrow: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 32)
    let zpair: rec.F32F32Result = point_interval_row(zrow, p, e)
    let wrow: rec.F32x4 = codec.read_f32x4(m + layout.SQUARE_MATRIX4_ROWS + 48)
    let wpair: rec.F32F32Result = point_interval_row(wrow, p, e)
    let w: f32 = wpair.a
    let ix: rec.Interval = float_bits.interval_from_err(xpair.a, xpair.b)
    let iy: rec.Interval = float_bits.interval_from_err(ypair.a, ypair.b)
    let iz: rec.Interval = float_bits.interval_from_err(zpair.a, zpair.b)
    var ox: rec.Interval = rec.zero_interval()
    var oy: rec.Interval = rec.zero_interval()
    var oz: rec.Interval = rec.zero_interval()
    if w == 1.0 as f32 {
        ox = ix
        oy = iy
        oz = iz
    } else {
        let wi0: rec.Interval = rec.Interval { lo: w, hi: 0.0 }
        let wi: rec.Interval = vec.with_interval_1(wi0, w)
        let px: rec.Interval = qi_div(ix, wi)
        let py: rec.Interval = qi_div(iy, wi)
        let pz: rec.Interval = qi_div(iz, wi)
        ox = px
        oy = py
        oz = pz
    }
    let r: rec.Vec3fVec3fResult = point_intervals(ox, oy, oz)
    return r
}

fn qi_sqr(i: rec.Interval) -> rec.Interval {
    let l: f32 = i.lo
    let h: f32 = i.hi
    let al: f32 = ffi.fabs_f32(l)
    let ah: f32 = ffi.fabs_f32(h)
    let m: f32 = ffi.minnum_f32(al, ah)
    let n: f32 = ffi.maxnum_f32(al, ah)
    let m2: f32 = m * m
    let n2: f32 = n * n
    let l2: f32 = ffi.lml_next_float_down(m2)
    let hi: f32 = ffi.lml_next_float_up(n2)
    let neg: bool = l <= 0.0 as f32
    let lo: f32 = if neg && (h >= 0.0 as f32) { 0.0 as f32 } else { l2 }
    let v: rec.Interval = rec.Interval { lo, hi: 0.0 }
    let r: rec.Interval = vec.with_interval_1(v, hi)
    return r
}

fn qi_sqrt(i: rec.Interval) -> rec.Interval {
    let lc: f32 = ffi.maxnum_f32(i.lo, 0.0 as f32)
    let a: f32 = ffi.sqrt_f32(lc)
    let b: f32 = ffi.sqrt_f32(i.hi)
    let down: f32 = ffi.lml_next_float_down(a)
    let lo: f32 = ffi.maxnum_f32(down, 0.0 as f32)
    let hi: f32 = ffi.lml_next_float_up(b)
    let v: rec.Interval = rec.Interval { lo, hi: 0.0 }
    let r: rec.Interval = vec.with_interval_1(v, hi)
    return r
}

// min/max commute with a one-ULP outward step. Include all four quotients.
fn qi_div(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let b0: f32 = b.lo
    let b1: f32 = b.hi
    let left: bool = b0 <= 0.0 as f32
    let cross: bool = left && (b1 >= 0.0 as f32)
    let x0: rec.F32x4 = rec.F32x4 { x: a.lo, y: 0.0, z: 0.0, w: 0.0 }
    let x1: rec.F32x4 = vec.with_f32x4_1(x0, a.hi)
    let y0: rec.F32x4 = rec.F32x4 { x: b0, y: 0.0, z: 0.0, w: 0.0 }
    let y1: rec.F32x4 = vec.with_f32x4_1(y0, b1)
    let x: rec.F32x4 = vec.swizzle_f32x4_0_1_0_1(x1, rec.zero_f32x4())
    let y: rec.F32x4 = vec.swizzle_f32x4_0_0_1_1(y1, rec.zero_f32x4())
    let q: rec.F32x4 = vec.fdiv_f32x4(x, y)
    let l: f32 = ffi.vector_reduce_fmin_v4f32(q)
    let h: f32 = ffi.vector_reduce_fmax_v4f32(q)
    let lo: f32 = ffi.lml_next_float_down(l)
    let hi: f32 = ffi.lml_next_float_up(h)
    let v: rec.Interval = rec.Interval { lo, hi: 0.0 }
    let r: rec.Interval = vec.with_interval_1(v, hi)
    let out: rec.Interval = if cross { rec.Interval { lo: mem.f32_from_bits(0xff800000), hi: mem.f32_from_bits(0x7f800000) } } else { r }
    return out
}

fn qi_mul(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let a0: f32 = a.lo
    let a1: f32 = a.hi
    let b0: f32 = b.lo
    let b1: f32 = b.hi
    let az0: bool = a0 == 0.0 as f32
    let az: bool = az0 && (a1 == 0.0 as f32)
    let bz0: bool = b0 == 0.0 as f32
    if az || (bz0 && (b1 == 0.0 as f32)) {
        return rec.zero_interval()
    }
    let x0: rec.F32x4 = rec.F32x4 { x: a0, y: 0.0, z: 0.0, w: 0.0 }
    let x1: rec.F32x4 = vec.with_f32x4_1(x0, a1)
    let y0: rec.F32x4 = rec.F32x4 { x: b0, y: 0.0, z: 0.0, w: 0.0 }
    let y1: rec.F32x4 = vec.with_f32x4_1(y0, b1)
    let x: rec.F32x4 = vec.swizzle_f32x4_0_1_0_1(x1, rec.zero_f32x4())
    let y: rec.F32x4 = vec.swizzle_f32x4_0_0_1_1(y1, rec.zero_f32x4())
    let p: rec.F32x4 = vec.fmul_f32x4(x, y)
    let l: f32 = ffi.vector_reduce_fmin_v4f32(p)
    let h: f32 = ffi.vector_reduce_fmax_v4f32(p)
    let lo: f32 = ffi.lml_next_float_down(l)
    let hi: f32 = ffi.lml_next_float_up(h)
    let v: rec.Interval = rec.Interval { lo, hi: 0.0 }
    let r: rec.Interval = vec.with_interval_1(v, hi)
    return r
}

fn qi_scale_pos(a: rec.Interval, s: f32) -> rec.Interval {
    let a0: f32 = a.lo
    let a1: f32 = a.hi
    let az0: bool = a0 == 0.0 as f32
    if az0 && (a1 == 0.0 as f32) {
        return rec.zero_interval()
    }
    let p0: f32 = a0 * s
    let p1: f32 = a1 * s
    let lo: f32 = ffi.lml_next_float_down(p0)
    let hi: f32 = ffi.lml_next_float_up(p1)
    let v: rec.Interval = rec.Interval { lo, hi: 0.0 }
    let r: rec.Interval = vec.with_interval_1(v, hi)
    return r
}

fn qi_scale_neg(a: rec.Interval, s: f32) -> rec.Interval {
    let a0: f32 = a.lo
    let a1: f32 = a.hi
    let az0: bool = a0 == 0.0 as f32
    if az0 && (a1 == 0.0 as f32) {
        return rec.zero_interval()
    }
    let p0: f32 = a1 * s
    let p1: f32 = a0 * s
    let lo: f32 = ffi.lml_next_float_down(p0)
    let hi: f32 = ffi.lml_next_float_up(p1)
    let v: rec.Interval = rec.Interval { lo, hi: 0.0 }
    let r: rec.Interval = vec.with_interval_1(v, hi)
    return r
}

// Transform exact world coordinates into object-space intervals. Affine
// translation contributes to the point error only, never to the vector.
fn qi_transform(row: rec.F32x4, p: rec.Vec3f, point: bool) -> rec.Interval {
    let a: f32 = row.x * p.x
    let b: f32 = row.y * p.y
    let c: f32 = row.z * p.z
    let d: f32 = if point { row.w } else { 0.0 as f32 }
    let ab: f32 = a + b
    let s: f32 = ab + (c + d)
    let aa: f32 = ffi.fabs_f32(a)
    let bb: f32 = ffi.fabs_f32(b)
    let cc: f32 = ffi.fabs_f32(c)
    let dd: f32 = ffi.fabs_f32(d)
    let sum4: f32 = ((aa + bb) + cc) + dd
    let gamma: f32 = float_bits.gamma(3)
    let i: rec.Interval = float_bits.interval_from_err(s, gamma * sum4)
    return i
}

fn quadric_roots(mi: usize, ro: rec.Vec3f, rd: rec.Vec3f, radius: f32, tmax: f32, sphere: bool) -> rec.QuadricRoots {
    let rowx: rec.F32x4 = codec.read_f32x4(mi)
    let ox: rec.Interval = qi_transform(rowx, ro, true)
    let dx: rec.Interval = qi_transform(rowx, rd, false)
    let rowy: rec.F32x4 = codec.read_f32x4(mi + 16)
    let oy: rec.Interval = qi_transform(rowy, ro, true)
    let dy: rec.Interval = qi_transform(rowy, rd, false)
    let rowz: rec.F32x4 = codec.read_f32x4(mi + 32)
    let oz: rec.Interval = qi_transform(rowz, ro, true)
    let dz: rec.Interval = qi_transform(rowz, rd, false)
    let r0: rec.Interval = rec.Interval { lo: radius, hi: 0.0 }
    let r: rec.Interval = vec.with_interval_1(r0, radius)
    let ax: rec.Interval = qi_sqr(dx)
    let ay: rec.Interval = qi_sqr(dy)
    let az: rec.Interval = qi_sqr(dz)
    let axy: rec.Interval = float_bits.interval_add(ax, ay)
    let axyz: rec.Interval = float_bits.interval_add(axy, az)
    let a: rec.Interval = if sphere { axyz } else { axy }
    let odx: rec.Interval = qi_mul(dx, ox)
    let ody: rec.Interval = qi_mul(dy, oy)
    let odz: rec.Interval = qi_mul(dz, oz)
    let odxy: rec.Interval = float_bits.interval_add(odx, ody)
    let odxyz: rec.Interval = float_bits.interval_add(odxy, odz)
    let od: rec.Interval = if sphere { odxyz } else { odxy }
    let oox: rec.Interval = qi_sqr(ox)
    let ooy: rec.Interval = qi_sqr(oy)
    let ooz: rec.Interval = qi_sqr(oz)
    let ooxy: rec.Interval = float_bits.interval_add(oox, ooy)
    let ooxyz: rec.Interval = float_bits.interval_add(ooxy, ooz)
    let oo: rec.Interval = if sphere { ooxyz } else { ooxy }
    let b: rec.Interval = qi_scale_pos(od, 2.0 as f32)
    let rsq: rec.Interval = qi_sqr(r)
    let c: rec.Interval = float_bits.interval_sub(oo, rsq)
    let a2: rec.Interval = qi_scale_pos(a, 2.0 as f32)
    let f: rec.Interval = qi_div(b, a2)
    let fdx: rec.Interval = qi_mul(f, dx)
    let vx: rec.Interval = float_bits.interval_sub(ox, fdx)
    let fdy: rec.Interval = qi_mul(f, dy)
    let vy: rec.Interval = float_bits.interval_sub(oy, fdy)
    let fdz: rec.Interval = qi_mul(f, dz)
    let vz: rec.Interval = float_bits.interval_sub(oz, fdz)
    let len2x: rec.Interval = qi_sqr(vx)
    let len2y: rec.Interval = qi_sqr(vy)
    let len2z: rec.Interval = qi_sqr(vz)
    let len2xy: rec.Interval = float_bits.interval_add(len2x, len2y)
    let len2xyz: rec.Interval = float_bits.interval_add(len2xy, len2z)
    let len2: rec.Interval = if sphere { len2xyz } else { len2xy }
    let len_value: rec.Interval = qi_sqrt(len2)
    let a4: rec.Interval = qi_scale_pos(a, 4.0 as f32)
    let sum: rec.Interval = float_bits.interval_add(r, len_value)
    let part: rec.Interval = qi_mul(a4, sum)
    let diff: rec.Interval = float_bits.interval_sub(r, len_value)
    let disc: rec.Interval = qi_mul(part, diff)
    if !(disc.lo >= 0.0 as f32) {
        return rec.zero_quadric_roots()
    }
    let sqrt: rec.Interval = qi_sqrt(disc)
    let bm: f32 = qi_mid(b)
    let neg: bool = bm < 0.0 as f32
    let minus: rec.Interval = float_bits.interval_sub(b, sqrt)
    let plus: rec.Interval = float_bits.interval_add(b, sqrt)
    let term: rec.Interval = if neg { minus } else { plus }
    let q: rec.Interval = qi_scale_neg(term, -0.5 as f32)
    let u: rec.Interval = qi_div(q, a)
    let v: rec.Interval = qi_div(c, q)
    let swap: bool = u.lo > v.lo
    let t0: rec.Interval = if swap { v } else { u }
    let t1: rec.Interval = if swap { u } else { v }
    let h0: f32 = t0.hi
    let h1: f32 = t1.hi
    let inside: bool = t0.lo <= 0.0 as f32
    let end: f32 = if inside { h1 } else { h0 }
    let positive: bool = t1.lo > 0.0 as f32
    let fits: bool = end <= tmax
    if !((fits && (h0 <= tmax)) && positive) {
        return rec.zero_quadric_roots()
    }
    let omx: f32 = qi_mid(ox)
    let omy: f32 = qi_mid(oy)
    let omz: f32 = qi_mid(oz)
    let oi: rec.Vec3f = linalg_shims.vec3_make(omx, omy, omz)
    let dmx: f32 = qi_mid(dx)
    let dmy: f32 = qi_mid(dy)
    let dmz: f32 = qi_mid(dz)
    let di: rec.Vec3f = linalg_shims.vec3_make(dmx, dmy, dmz)
    let near: f32 = qi_mid(t0)
    let far: f32 = qi_mid(t1)
    let first: f32 = if inside { far } else { near }
    let can_retry: bool = h1 <= tmax
    let retry: bool = can_retry && !inside
    let res0: rec.QuadricRoots = vec.with_quadric_roots_0(rec.zero_quadric_roots(), oi)
    let res1: rec.QuadricRoots = vec.with_quadric_roots_1(res0, di)
    let res2: rec.QuadricRoots = vec.with_quadric_roots_2(res1, first)
    let res3: rec.QuadricRoots = vec.with_quadric_roots_3(res2, far)
    let res4: rec.QuadricRoots = vec.with_quadric_roots_4(res3, retry)
    let res5: rec.QuadricRoots = vec.with_quadric_roots_5(res4, true)
    return res5
}

// Match the CPU's separate rounding for the point and both normalizations.
// One ulp in a surface frame can change a layered material's RNG seed.
fn quadric_length(v: rec.Vec3f) -> f32 {
    let x: f32 = v.x
    let y: f32 = v.y
    let z: f32 = v.z
    let yy: f32 = y * y
    let xx: f32 = x * x
    let zz: f32 = z * z
    let len_value: f32 = ffi.sqrt_f32((xx + yy) + zz)
    return len_value
}

fn quadric_normalize(v: rec.Vec3f) -> rec.Vec3f {
    let l: f32 = quadric_length(v)
    let positive: bool = l > 0.0 as f32
    if !(positive && (l < mem.f32_from_bits(0x7f800000))) {
        return rec.zero_vec3f()
    }
    let nx: f32 = v.x / l
    let ny: f32 = v.y / l
    let n: rec.Vec3f = linalg_shims.vec3_make(nx, ny, v.z / l)
    return n
}

fn sphere_basic_intersect(shape: usize, ro_w: rec.Vec3f, rd_w: rec.Vec3f, tmax: f32, out_t: usize, out_p: usize, out_phi: usize) -> i32 {
    let rad: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    let zmin: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P1)
    let zmax: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P2)
    let phimax: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P3)
    let roots: rec.QuadricRoots = quadric_roots((shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT) + layout.TRANSFORM_INVERSE, ro_w, rd_w, rad, tmax, true)
    let oi: rec.Vec3f = roots.origin
    let di: rec.Vec3f = roots.direction
    let th0: f32 = roots.t0
    let t1: f32 = roots.t1
    let last: bool = !roots.retry
    if !roots.valid {
        return 0
    }
    let nrad: f32 = -rad
    let full_z0: bool = zmin <= nrad
    let full_z: bool = full_z0 && (zmax >= rad)
    let full_phi: bool = phimax >= 6.2831855 as f32
    let no_out_p: bool = out_p == 0
    let skip_phi: bool = full_phi && (out_phi == 0)
    if (full_z && skip_phi) && no_out_p {
        if out_t == 0 {
            return 1
        }
        mem.store_f32(out_t, th0)
        return 1
    }
    var thf: f32 = th0
    var is_second: bool = last
    var ph: rec.Vec3f = rec.zero_vec3f()
    var phi_fin: f32 = 0.0
    var exit_test_hit: i32 = 0
    loop {
        let ph0: rec.Vec3f = shape_mul_add(oi, di, thf)
        let plen: f32 = quadric_length(ph0)
        let plen_ok: bool = plen > 0.0 as f32
        let pscale: f32 = if plen_ok { rad / plen } else { 1.0 as f32 }
        let ph1: rec.Vec3f = linalg_shims.vec3_scale(ph0, pscale)
        let px0: f32 = ph1.x
        let py: f32 = ph1.y
        let pz: f32 = ph1.z
        let zx: bool = px0 == 0.0 as f32
        let zxy: bool = zx && (py == 0.0 as f32)
        let px: f32 = if zxy { 1e-5 as f32 * rad } else { px0 }
        ph = linalg_shims.vec3_make(px, py, pz)
        let cz0: bool = zmin > nrad
        let clip_z0: bool = cz0 && !(pz >= zmin)
        let cz2: bool = zmax < rad
        let cl0: bool = clip_z0 || (cz2 && !(pz <= zmax))
        if skip_phi {
            if !(cl0 || (pz != pz || pz != pz)) {
                phi_fin = 0.0 as f32
                exit_test_hit = 0
                break
            }
        } else {
            let phi0: f32 = ffi.lml_atan2f(py, px)
            let phi_neg: bool = phi0 < 0.0 as f32
            let phi_v: f32 = if phi_neg { phi0 + 6.2831855 as f32 } else { phi0 }
            let clip_p: bool = !(phi_v <= phimax)
            let ph_nan: bool = pz != pz || phi_v != phi_v
            if !((cl0 || clip_p) || ph_nan) {
                phi_fin = phi_v
                exit_test_hit = 0
                break
            }
        }
        if is_second {
            exit_test_hit = 1
            break
        }
        thf = t1
        is_second = true
    }
    if exit_test_hit != 0 {
        return 0
    }
    if out_t != 0 {
        mem.store_f32(out_t, thf)
    }
    if out_p != 0 {
        codec.write_vec3f(out_p, ph)
    }
    if out_phi == 0 {
        return 1
    }
    mem.store_f32(out_phi, phi_fin)
    return 1
}

// Core Disk intersection (object space); skips atan2f when phimax >= 2*pi and out_phi == null.
fn disk_basic_intersect(shape: usize, ro_w: rec.Vec3f, rd_w: rec.Vec3f, tmax: f32, out_t: usize, out_p: usize, out_phi: usize) -> i32 {
    let mi: usize = (shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT) + layout.TRANSFORM_INVERSE
    let rad: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    let ht: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P1)
    let irad: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P2)
    let phimax: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P3)
    let oi: rec.Vec3f = mat4_apply_point_affine(mi, ro_w)
    let di: rec.Vec3f = mat4_apply_vec_affine(mi, rd_w)
    let diz: f32 = di.z
    if !(diz < 0.0 as f32 || diz > 0.0 as f32) {
        return 0
    }
    let t: f32 = (ht - oi.z) / diz
    let le0: bool = !(t > 0.0 as f32)
    if le0 || !(t <= tmax) {
        return 0
    }
    let px: f32 = oi.x + (t * di.x)
    let py: f32 = oi.y + (t * di.y)
    let px2: f32 = px * px
    let d2: f32 = px2 + (py * py)
    let r2: f32 = rad * rad
    let ir2: f32 = irad * irad
    let gt_r: bool = !(d2 <= r2)
    if gt_r || !(d2 >= ir2) {
        return 0
    }
    let full_phi: bool = phimax >= 6.2831855 as f32
    var phi_fin: f32 = 0.0
    if (full_phi && out_phi == 0) || (px == 0.0 as f32 && py == 0.0 as f32) {
        phi_fin = 0.0 as f32
    } else {
        let phi0: f32 = ffi.lml_atan2f(py, px)
        let pneg: bool = phi0 < 0.0 as f32
        let phi: f32 = if pneg { phi0 + 6.2831855 as f32 } else { phi0 }
        if !(phi <= phimax) {
            return 0
        }
        phi_fin = phi
    }
    if out_t != 0 {
        mem.store_f32(out_t, t)
    }
    if out_p != 0 {
        let ph: rec.Vec3f = linalg_shims.vec3_make(px, py, ht)
        codec.write_vec3f(out_p, ph)
    }
    if out_phi == 0 {
        return 1
    }
    mem.store_f32(out_phi, phi_fin)
    return 1
}

// Cylinder in object space; skips atan2f/reproj when full phi & intersect_p.
fn cylinder_basic_intersect(shape: usize, ro_w: rec.Vec3f, rd_w: rec.Vec3f, tmax: f32, out_t: usize, out_p: usize, out_phi: usize) -> i32 {
    let rad: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    let zmin: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P1)
    let zmax: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P2)
    let phimax: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P3)
    let roots: rec.QuadricRoots = quadric_roots((shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT) + layout.TRANSFORM_INVERSE, ro_w, rd_w, rad, tmax, false)
    let oi: rec.Vec3f = roots.origin
    let di: rec.Vec3f = roots.direction
    let th0: f32 = roots.t0
    let t1: f32 = roots.t1
    let last: bool = !roots.retry
    if !roots.valid {
        return 0
    }
    let oix: f32 = oi.x
    let oiy: f32 = oi.y
    let dix: f32 = di.x
    let diy: f32 = di.y
    let full_phi: bool = phimax >= 6.2831855 as f32
    let no_ophi: bool = out_phi == 0
    let no_op: bool = out_p == 0
    let skip_phi: bool = full_phi && no_ophi
    let skip_reproj: bool = skip_phi && no_op
    let oiz: f32 = oi.z
    let diz: f32 = di.z
    var thf: f32 = th0
    var is2: bool = last
    var pz: f32 = 0.0
    var exit_test_h: i32 = 0
    var py: f32 = 0.0
    var px: f32 = 0.0
    var phi_fin: f32 = 0.0
    loop {
        pz = oiz + (diz * thf)
        let cz0: bool = !(pz >= zmin)
        if !(cz0 || !(pz <= zmax)) {
            if skip_reproj {
                exit_test_h = 0
                break
            }
            let px0: f32 = oix + (dix * thf)
            let py0: f32 = oiy + (diy * thf)
            let px2: f32 = px0 * px0
            let hr: f32 = ffi.sqrt_f32(px2 + (py0 * py0))
            let hr_ok: bool = hr > 0.0 as f32
            let rsc: f32 = if hr_ok { rad / hr } else { 1.0 as f32 }
            let px1: f32 = px0 * rsc
            py = py0 * rsc
            let zx: bool = px1 == 0.0 as f32
            let zxy: bool = zx && (py == 0.0 as f32)
            px = if zxy { 1e-5 as f32 * rad } else { px1 }
            if skip_phi {
                phi_fin = 0.0 as f32
                exit_test_h = 1
                break
            }
            let phi0: f32 = ffi.lml_atan2f(py, px)
            let pn: bool = phi0 < 0.0 as f32
            let phi: f32 = if pn { phi0 + 6.2831855 as f32 } else { phi0 }
            if phi <= phimax {
                phi_fin = phi
                exit_test_h = 1
                break
            }
        }
        if is2 {
            exit_test_h = 2
            break
        }
        thf = t1
        is2 = true
    }
    match exit_test_h {
        0 => {
            if out_t == 0 {
                return 1
            }
            mem.store_f32(out_t, thf)
            return 1
        }
        1 => {
            if out_t != 0 {
                mem.store_f32(out_t, thf)
            }
            if out_p != 0 {
                let ph: rec.Vec3f = linalg_shims.vec3_make(px, py, pz)
                codec.write_vec3f(out_p, ph)
            }
            if out_phi == 0 {
                return 1
            }
            mem.store_f32(out_phi, phi_fin)
            return 1
        }
        _ => {
            return 0
        }
    }
}

pub fn shape_intersect_p(shape: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> i32 {
    let kind: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_KIND)
    match kind {
        0 => {
            let rs: i32 = sphere_basic_intersect(shape, ro, rd, tmax, 0, 0, 0)
            return rs
        }
        1 => {
            let rk: i32 = disk_basic_intersect(shape, ro, rd, tmax, 0, 0, 0)
            return rk
        }
        2 => {
            let rc: i32 = cylinder_basic_intersect(shape, ro, rd, tmax, 0, 0, 0)
            return rc
        }
        3 => {
            let rbl: i32 = shapes_ext.bilinear_intersect_p(shape, ro, rd, tmax)
            return rbl
        }
        _ => {
            return 0
        }
    }
}

// Normal derivatives in object space, from v4's first and second
// fundamental forms. Only the determinant uses DifferenceOfProducts.
fn quadric_normal_partials(du: rec.Vec3f, dv: rec.Vec3f, n: rec.Vec3f, duu: rec.Vec3f, duv: rec.Vec3f, dvv: rec.Vec3f) -> rec.Vec3fVec3fResult {
    let E: f32 = linalg_shims.vec3_dot(du, du)
    let F: f32 = linalg_shims.vec3_dot(du, dv)
    let G: f32 = linalg_shims.vec3_dot(dv, dv)
    let e: f32 = linalg_shims.vec3_dot(n, duu)
    let f: f32 = linalg_shims.vec3_dot(n, duv)
    let g: f32 = linalg_shims.vec3_dot(n, dvv)
    let det: f32 = float_bits.diff_of_products(E, G, F, F)
    let zero: bool = det == 0.0 as f32
    let safe: f32 = if zero { 1.0 as f32 } else { det }
    let scale: f32 = if zero { 0.0 as f32 } else { 1.0 as f32 / safe }
    let fF: f32 = f * F
    let eG: f32 = e * G
    let eF: f32 = e * F
    let fE: f32 = f * E
    let gF: f32 = g * F
    let fG: f32 = f * G
    let gE: f32 = g * E
    let a: f32 = fF - eG
    let b: f32 = eF - fE
    let c: f32 = gF - fG
    let d: f32 = fF - gE
    let ua: f32 = a * scale
    let ub: f32 = b * scale
    let vc: f32 = c * scale
    let vd: f32 = d * scale
    let u0: rec.Vec3f = linalg_shims.vec3_scale(du, ua)
    let u1: rec.Vec3f = linalg_shims.vec3_scale(dv, ub)
    let v0: rec.Vec3f = linalg_shims.vec3_scale(du, vc)
    let v1: rec.Vec3f = linalg_shims.vec3_scale(dv, vd)
    let nu: rec.Vec3f = linalg_shims.vec3_add(u0, u1)
    let nv: rec.Vec3f = linalg_shims.vec3_add(v0, v1)
    let out0: rec.Vec3fVec3fResult = rec.Vec3fVec3fResult { a: nu, b: rec.zero_vec3f() }
    let out: rec.Vec3fVec3fResult = vec.with_vec3f_vec3f_result_1(out0, nv)
    return out
}

pub fn shape_intersect(shape: usize, shape_id: i32, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_si: usize) -> i32 {
    let t_a: usize = mem.stack(4, 4)
    let p_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let phi_a: usize = mem.stack(4, 4)
    let xfp: usize = shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT
    let m: usize = xfp + layout.TRANSFORM_MATRIX
    let p0p: usize = shape + layout.PBRT_SHAPE_P0
    let p1p: usize = shape + layout.PBRT_SHAPE_P1
    let p2p: usize = shape + layout.PBRT_SHAPE_P2
    let p3p: usize = shape + layout.PBRT_SHAPE_P3
    let p4p: usize = shape + layout.PBRT_SHAPE_P4
    let p5p: usize = shape + layout.PBRT_SHAPE_P5
    let mp: usize = shape + layout.PBRT_SHAPE_MAT_ID
    let alp: usize = shape + layout.PBRT_SHAPE_AREA_LIGHT_ID
    let rvp: usize = shape + layout.PBRT_SHAPE_REVERSE_ORIENT
    let swp: usize = shape + layout.PBRT_SHAPE_SWAPS_HANDEDNESS
    let imp: usize = shape + layout.PBRT_SHAPE_INSIDE_MED_ID
    let omp: usize = shape + layout.PBRT_SHAPE_OUTSIDE_MED_ID
    let kind: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_KIND)
    var raw_p: rec.Vec3f = rec.zero_vec3f()
    var raw_e: rec.Vec3f = rec.zero_vec3f()
    var n_obj0: rec.Vec3f = rec.zero_vec3f()
    var dpdu_obj: rec.Vec3f = rec.zero_vec3f()
    var dpdv_obj: rec.Vec3f = rec.zero_vec3f()
    var dn: rec.Vec3fVec3fResult = rec.zero_vec3f_vec3f_result()
    var u_fin: f32 = 0.0
    var v_fin: f32 = 0.0
    match kind {
        0 => {
            let mat_s0: i32 = mem.load_i32(mp)
            let al_s0: i32 = mem.load_i32(alp)
            let sw_s0: i32 = mem.load_i32(swp)
            let no_al_s: bool = al_s0 < 0
            let if_sw_b: bool = (sw_s0 & 2) != 0
            if (if_sw_b || (mat_s0 < 0)) && no_al_s {
                let hsi: i32 = sphere_basic_intersect(shape, ro, rd, tmax, t_a, p_a, 0)
                if hsi == 0 {
                    return 0
                }
                let p_si: rec.Vec3f = codec.read_vec3f(p_a)
                let g5_i: f32 = float_bits.gamma(5)
                let apx_i: f32 = ffi.fabs_f32(p_si.x)
                let apy_i: f32 = ffi.fabs_f32(p_si.y)
                let apz_i: f32 = ffi.fabs_f32(p_si.z)
                let ex_i: f32 = g5_i * apx_i
                let ey_i: f32 = g5_i * apy_i
                let pe_si: rec.Vec3f = linalg_shims.vec3_make(ex_i, ey_i, g5_i * apz_i)
                let t_si: f32 = mem.load_f32(t_a)
                let rev_i: i32 = mem.load_i32(rvp)
                let in_med_i: i32 = mem.load_i32(imp)
                let out_med_i: i32 = mem.load_i32(omp)
                let do_flip_i: bool = ((rev_i ^ sw_s0) & 1) != 0
                let nn_si: rec.Vec3f = linalg_shims.vec3_neg(p_si)
                let n_obj_i: rec.Vec3f = if do_flip_i { nn_si } else { p_si }
                let obj_i: rec.Vec3fVec3fResult = point_bounds(p_si, pe_si)
                let render_i: rec.Vec3fVec3fResult = transform_hit_bounds(m, obj_i.a, obj_i.b)
                let n_w0_i: rec.Vec3f = mat4_apply_normal_inline(xfp + layout.TRANSFORM_INVERSE, n_obj_i)
                let n_w_i: rec.Vec3f = quadric_normalize(n_w0_i)
                let wo0_i: rec.Vec3f = linalg_shims.vec3_neg(rd)
                let wo_i: rec.Vec3f = quadric_normalize(wo0_i)
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_P, render_i.a)
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_ERROR, render_i.b)
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_WO, wo_i)
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_NORMAL, n_w_i)
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_NORMAL, n_w_i)
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDU, rec.zero_vec3f())
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDV, rec.zero_vec3f())
                codec.write_vec2f(out_si + layout.SURFACE_INTERACTION_UV, rec.zero_vec2f())
                mem.store_f32(out_si + layout.SURFACE_INTERACTION_T, t_si)
                mem.store_i32(out_si + layout.SURFACE_INTERACTION_MATERIAL, mat_s0)
                mem.store_i32(out_si + layout.SURFACE_INTERACTION_LIGHT, al_s0)
                mem.store_i32(out_si + layout.SURFACE_INTERACTION_MESH, -1)
                mem.store_i32(out_si + layout.SURFACE_INTERACTION_FACE, shape_id)
                mem.store_i32(out_si + layout.SURFACE_INTERACTION_INSIDE, in_med_i)
                mem.store_i32(out_si + layout.SURFACE_INTERACTION_OUTSIDE, out_med_i)
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDU, rec.zero_vec3f())
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDV, rec.zero_vec3f())
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDU, rec.zero_vec3f())
                codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDV, rec.zero_vec3f())
                return 1
            }
            let hs: i32 = sphere_basic_intersect(shape, ro, rd, tmax, t_a, p_a, phi_a)
            if hs == 0 {
                return 0
            }
            let rad_s: f32 = mem.load_f32(p0p)
            let pm_s: f32 = mem.load_f32(p3p)
            let tz0: f32 = mem.load_f32(p4p)
            let tz1: f32 = mem.load_f32(p5p)
            let p_s: rec.Vec3f = codec.read_vec3f(p_a)
            let phi_s: f32 = mem.load_f32(phi_a)
            let px_s: f32 = p_s.x
            let py_s: f32 = p_s.y
            let pz_s: f32 = p_s.z
            let u_s_ok: bool = pm_s < 0.0 as f32 || pm_s > 0.0 as f32
            let u_s: f32 = if u_s_ok { phi_s / pm_s } else { 0.0 as f32 }
            let ct_s: f32 = float_bits.clampf(pz_s / rad_s, -1.0 as f32, 1.0 as f32)
            let th_s: f32 = float_bits.safe_acosf(ct_s)
            let dtz: f32 = tz1 - tz0
            let v_s0: f32 = th_s - tz0
            let dtz_ok: bool = dtz < 0.0 as f32 || dtz > 0.0 as f32
            let v_s: f32 = if dtz_ok { v_s0 / dtz } else { 0.0 as f32 }
            let zr2: f32 = py_s * py_s
            let zr: f32 = ffi.sqrt_f32((px_s * px_s) + zr2)
            let zr_safe: f32 = if zr > 0.0 as f32 { zr } else { 1.0 as f32 }
            let cosP: f32 = px_s / zr_safe
            let sinP: f32 = py_s / zr_safe
            let npm: f32 = -pm_s
            let dux_s: f32 = npm * py_s
            let dpdu_s: rec.Vec3f = linalg_shims.vec3_make(dux_s, pm_s * px_s, 0.0 as f32)
            let st_s: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (ct_s * ct_s))
            let dvx0: f32 = pz_s * cosP
            let dvy0: f32 = pz_s * sinP
            let dvz1: f32 = - (rad_s * st_s)
            let dvx_s: f32 = dtz * dvx0
            let dvy_s: f32 = dtz * dvy0
            let dpdv_s: rec.Vec3f = linalg_shims.vec3_make(dvx_s, dvy_s, dtz * dvz1)
            let cr_s: rec.Vec3f = linalg_shims.vec3_cross(dpdu_s, dpdv_s)
            let ns_tangent: rec.Vec3f = quadric_normalize(cr_s)
            let ns_len: f32 = linalg_shims.vec3_len_sq(ns_tangent)
            let n_s: rec.Vec3f = if ns_len > 0.0 as f32 { ns_tangent } else { p_s }
            let xy_s: rec.Vec3f = vec.with_vec3f_2(p_s, 0.0 as f32)
            let duu_s: rec.Vec3f = linalg_shims.vec3_scale(xy_s, npm * pm_s)
            let azimuth: rec.Vec3f = linalg_shims.vec3_make(-sinP, cosP, 0.0 as f32)
            let duv_s: rec.Vec3f = linalg_shims.vec3_scale(azimuth, (dtz * pz_s) * pm_s)
            let dvv_s: rec.Vec3f = linalg_shims.vec3_scale(p_s, - (dtz * dtz))
            let dn_s: rec.Vec3fVec3fResult = quadric_normal_partials(dpdu_s, dpdv_s, ns_tangent, duu_s, duv_s, dvv_s)
            let g5: f32 = float_bits.gamma(5)
            let apx_s: f32 = ffi.fabs_f32(px_s)
            let apy_s: f32 = ffi.fabs_f32(py_s)
            let apz_s: f32 = ffi.fabs_f32(pz_s)
            let ex_s: f32 = g5 * apx_s
            let ey_s: f32 = g5 * apy_s
            let pe_s: rec.Vec3f = linalg_shims.vec3_make(ex_s, ey_s, g5 * apz_s)
            raw_p = p_s
            raw_e = pe_s
            n_obj0 = n_s
            dpdu_obj = dpdu_s
            dpdv_obj = dpdv_s
            dn = dn_s
            u_fin = u_s
            v_fin = v_s
        }
        1 => {
            let hk: i32 = disk_basic_intersect(shape, ro, rd, tmax, t_a, p_a, phi_a)
            if hk == 0 {
                return 0
            }
            let rad_k: f32 = mem.load_f32(p0p)
            let ir_k: f32 = mem.load_f32(p2p)
            let pm_k: f32 = mem.load_f32(p3p)
            let p_k: rec.Vec3f = codec.read_vec3f(p_a)
            let phi_k: f32 = mem.load_f32(phi_a)
            let px_k: f32 = p_k.x
            let py_k: f32 = p_k.y
            let pm_k_ok: bool = pm_k < 0.0 as f32 || pm_k > 0.0 as f32
            let u_k: f32 = if pm_k_ok { phi_k / pm_k } else { 0.0 as f32 }
            let rk2a: f32 = px_k * px_k
            let r_hit: f32 = ffi.sqrt_f32(rk2a + (py_k * py_k))
            let dr_k: f32 = rad_k - ir_k
            let v_k0: f32 = rad_k - r_hit
            let dr_k_ok: bool = dr_k < 0.0 as f32 || dr_k > 0.0 as f32
            let v_k: f32 = if dr_k_ok { v_k0 / dr_k } else { 0.0 as f32 }
            // At the center use the tangent at (radius, 0) and the phi=0 radial direction.
            let rh_pos: bool = r_hit > 0.0 as f32
            let dpdu_k: rec.Vec3f = if rh_pos {
                linalg_shims.vec3_make(-pm_k * py_k, pm_k * px_k, 0.0 as f32)
            } else {
                linalg_shims.vec3_make(0.0 as f32, pm_k * rad_k, 0.0 as f32)
            }
            let sc_k0: f32 = ir_k - rad_k
            let sc_k: f32 = if rh_pos { sc_k0 / r_hit } else { 0.0 as f32 }
            let dvx_k0: f32 = px_k * sc_k
            let dvy_k0: f32 = py_k * sc_k
            let dvx_k: f32 = if rh_pos { dvx_k0 } else { sc_k0 }
            let dvy_k: f32 = if rh_pos { dvy_k0 } else { 0.0 as f32 }
            let dpdv_k: rec.Vec3f = linalg_shims.vec3_make(dvx_k, dvy_k, 0.0 as f32)
            let n_k: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
            let pe_k: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
            raw_p = p_k
            raw_e = pe_k
            n_obj0 = n_k
            dpdu_obj = dpdu_k
            dpdv_obj = dpdv_k
            dn = rec.zero_vec3f_vec3f_result()
            u_fin = u_k
            v_fin = v_k
        }
        2 => {
            let hc: i32 = cylinder_basic_intersect(shape, ro, rd, tmax, t_a, p_a, phi_a)
            if hc == 0 {
                return 0
            }
            let z0_c: f32 = mem.load_f32(p1p)
            let z1_c: f32 = mem.load_f32(p2p)
            let pm_c: f32 = mem.load_f32(p3p)
            let p_c: rec.Vec3f = codec.read_vec3f(p_a)
            let phi_c: f32 = mem.load_f32(phi_a)
            let px_c: f32 = p_c.x
            let py_c: f32 = p_c.y
            let pm_c_ok: bool = pm_c < 0.0 as f32 || pm_c > 0.0 as f32
            let u_c: f32 = if pm_c_ok { phi_c / pm_c } else { 0.0 as f32 }
            let dz_c: f32 = z1_c - z0_c
            let v_c0: f32 = p_c.z - z0_c
            let dz_c_ok: bool = dz_c < 0.0 as f32 || dz_c > 0.0 as f32
            let v_c: f32 = if dz_c_ok { v_c0 / dz_c } else { 0.0 as f32 }
            let npm_c: f32 = -pm_c
            let dux_c: f32 = npm_c * py_c
            let dpdu_c: rec.Vec3f = linalg_shims.vec3_make(dux_c, pm_c * px_c, 0.0 as f32)
            let dpdv_c: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, dz_c)
            let n_c0: rec.Vec3f = linalg_shims.vec3_make(px_c, py_c, 0.0 as f32)
            let cr_c: rec.Vec3f = linalg_shims.vec3_cross(dpdu_c, dpdv_c)
            let n_c: rec.Vec3f = quadric_normalize(cr_c)
            let duu_c: rec.Vec3f = linalg_shims.vec3_scale(n_c0, npm_c * pm_c)
            let dn_c: rec.Vec3fVec3fResult = quadric_normal_partials(dpdu_c, dpdv_c, n_c, duu_c, rec.zero_vec3f(), rec.zero_vec3f())
            let g3_c: f32 = float_bits.gamma(3)
            let apx_c: f32 = ffi.fabs_f32(px_c)
            let apy_c: f32 = ffi.fabs_f32(py_c)
            let ex_c: f32 = g3_c * apx_c
            let pe_c: rec.Vec3f = linalg_shims.vec3_make(ex_c, g3_c * apy_c, 0.0 as f32)
            raw_p = p_c
            raw_e = pe_c
            n_obj0 = n_c
            dpdu_obj = dpdu_c
            dpdv_obj = dpdv_c
            dn = dn_c
            u_fin = u_c
            v_fin = v_c
        }
        3 => {
            let hbl: i32 = shapes_ext.bilinear_intersect(shape, shape_id, ro, rd, tmax, out_si)
            return hbl
        }
        _ => {
            return 0
        }
    }
    let t_fin: f32 = mem.load_f32(t_a)
    let mat_id: i32 = mem.load_i32(mp)
    let al_id: i32 = mem.load_i32(alp)
    let rev: i32 = mem.load_i32(rvp)
    let sw: i32 = mem.load_i32(swp)
    let in_med: i32 = mem.load_i32(imp)
    let out_med: i32 = mem.load_i32(omp)
    let do_flip: bool = ((rev ^ sw) & 1) != 0
    let nn_obj: rec.Vec3f = linalg_shims.vec3_neg(n_obj0)
    let n_obj: rec.Vec3f = if do_flip { nn_obj } else { n_obj0 }
    let mi_fin: usize = xfp + layout.TRANSFORM_INVERSE
    let object: rec.Vec3fVec3fResult = point_bounds(raw_p, raw_e)
    let render: rec.Vec3fVec3fResult = transform_hit_bounds(m, object.a, object.b)
    let n_w0: rec.Vec3f = mat4_apply_normal_inline(mi_fin, n_obj)
    let n_w: rec.Vec3f = quadric_normalize(n_w0)
    let dpdu_w: rec.Vec3f = mat4_apply_vec_affine(m, dpdu_obj)
    let dpdv_w: rec.Vec3f = mat4_apply_vec_affine(m, dpdv_obj)
    let wo0: rec.Vec3f = linalg_shims.vec3_neg(rd)
    let wo_obj0: rec.Vec3f = mat4_apply_vec_affine(mi_fin, wo0)
    let wo_obj: rec.Vec3f = quadric_normalize(wo_obj0)
    let wo_w0: rec.Vec3f = mat4_apply_vec_affine(m, wo_obj)
    let wo: rec.Vec3f = quadric_normalize(wo_w0)
    let dndu: rec.Vec3f = mat4_apply_normal_inline(mi_fin, dn.a)
    let dndv: rec.Vec3f = mat4_apply_normal_inline(mi_fin, dn.b)
    let uv0: rec.Vec2f = rec.Vec2f { x: u_fin, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(uv0, v_fin)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_P, render.a)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_ERROR, render.b)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_WO, wo)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_NORMAL, n_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_NORMAL, n_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDU, dpdu_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDV, dpdv_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDU, dpdu_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDV, dpdv_w)
    codec.write_vec2f(out_si + layout.SURFACE_INTERACTION_UV, uv)
    mem.store_f32(out_si + layout.SURFACE_INTERACTION_T, t_fin)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MATERIAL, mat_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_LIGHT, al_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MESH, -1)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_FACE, shape_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_INSIDE, in_med)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_OUTSIDE, out_med)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDU, dndu)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDV, dndv)
    return 1
}

// Error radius before constructing the Point3fi interval. The cylinder
// uses the radial component only; the disk has an exact object-space point.
fn emitter_error(p: rec.Vec3f, terms: i32) -> rec.Vec3f {
    let ax: f32 = ffi.fabs_f32(p.x)
    let ay: f32 = ffi.fabs_f32(p.y)
    let az: f32 = ffi.fabs_f32(p.z)
    let ap: rec.Vec3f = linalg_shims.vec3_make(ax, ay, az)
    let g: f32 = float_bits.gamma(terms)
    let e: rec.Vec3f = linalg_shims.vec3_scale(ap, g)
    return e
}

fn emitter_azimuth(x: f32, y: f32, limit: f32) -> f32 {
    let a: f32 = ffi.lml_atan2f(y, x)
    let neg: bool = a < 0.0 as f32
    let phi: f32 = if neg { a + 6.2831855 as f32 } else { a }
    return phi / limit
}

fn emitter_sphere_uv(shape: usize, p: rec.Vec3f, radius: f32) -> rec.Vec2f {
    let limit: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P3)
    let t0: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P4)
    let t1: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P5)
    let u: f32 = emitter_azimuth(p.x, p.y, limit)
    let theta: f32 = float_bits.safe_acosf(p.z / radius)
    let dt: f32 = t1 - t0
    let v: f32 = (theta - t0) / dt
    let u0: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(u0, v)
    return uv
}

// Outside a sphere Sample(ctx,u) is uniform over the subtended cone.
// Return 0 for the area fallback. Null outputs query Sphere::PDF only.
pub fn sphere_cone(shape: usize, ref: rec.Vec3f, u: rec.Vec2f, out_p: usize, out_n: usize, out_uv: usize, out_err: usize) -> f32 {
    let kind: i32 = mem.load_i32(shape)
    if kind != 0 {
        return 0.0 as f32
    }
    let xf: usize = shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT
    let r: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    let center: rec.Vec3f = mat4_apply_point_affine(xf, rec.zero_vec3f())
    let to: rec.Vec3f = linalg_shims.vec3_sub(center, ref)
    let d2: f32 = linalg_shims.vec3_len_sq(to)
    let r2: f32 = r * r
    if !(d2 > r2) {
        return 0.0 as f32
    }
    let generate: bool = out_p != 0
    let d: f32 = ffi.sqrt_f32(d2)
    let smax: f32 = r / d
    let sample_s2: f32 = smax * smax
    let s2max: f32 = if generate { sample_s2 } else { r2 / d2 }
    let cmax: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - s2max)
    let small: bool = s2max < 0.00068523 as f32
    let width0: f32 = 1.0 as f32 - cmax
    let width: f32 = if small { s2max * 0.5 as f32 } else { width0 }
    let pdf: f32 = 1.0 as f32 / (6.2831855 as f32 * width)
    if !generate {
        return pdf
    }
    let x: f32 = u.x
    let c0: f32 = 1.0 as f32 + (-width0 * x)
    let s20: f32 = 1.0 as f32 - (c0 * c0)
    let s21: f32 = s2max * x
    let s2: f32 = if small { s21 } else { s20 }
    let c1: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - s21)
    let c: f32 = if small { c1 } else { c0 }
    let a: f32 = s2 / smax
    let rad: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (s2 / s2max))
    let ca: f32 = a + (c * rad)
    let sa: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (ca * ca))
    let phi_sc_pair: rec.F32F32Result = scattering.sincos(u.y * 6.2831855 as f32)
    let wx: f32 = phi_sc_pair.b * sa
    let w: rec.Vec3f = linalg_shims.vec3_make(wx, phi_sc_pair.a * sa, ca)
    let mw: rec.Vec3f = linalg_shims.vec3_neg(w)
    let axis: rec.Vec3f = linalg_shims.vec3_normalize(to)
    let frame: rec.Frame = linalg_shims.frame_from_unit_z(axis)
    let n: rec.Vec3f = linalg_shims.frame_from_local(frame, mw)
    let offset: rec.Vec3f = linalg_shims.vec3_scale(n, r)
    let p: rec.Vec3f = linalg_shims.vec3_add(center, offset)
    let rp_err: rec.Vec3f = emitter_error(p, 5)
    let pi: rec.Vec3fVec3fResult = point_bounds(p, rp_err)
    let obj: rec.Vec3f = mat4_apply_point_affine(xf + layout.TRANSFORM_INVERSE, p)
    let uv: rec.Vec2f = emitter_sphere_uv(shape, obj, r)
    let rv: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_REVERSE_ORIENT)
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n)
    let normal: rec.Vec3f = if ((rv & 1) != 0) { nn } else { n }
    codec.write_vec3f(out_p, pi.a)
    codec.write_vec3f(out_err, pi.b)
    codec.write_vec3f(out_n, normal)
    codec.write_vec2f(out_uv, uv)
    return pdf
}

pub fn shape_sample_emitter(shape: usize, u: rec.Vec2f, out_p: usize, out_n: usize, out_uv: usize, out_err: usize) -> i32 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let x: f32 = u.x
    let y: f32 = u.y
    let kind: i32 = mem.load_i32(shape)
    if kind == 3 {
        let data_value: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
        let patch_uv: rec.Vec2f = spherical_rectangle.patch_area_uv(data_value, u)
        let zaxis: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
        shapes_ext.bilinear_fill_si(shape, -1, zaxis, 0.0 as f32, patch_uv.x, patch_uv.y, si)
        let face: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_P0)
        let ebl: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
        codec.write_vec3f(out_err, ebl)
        let pbl: rec.Vec3f = codec.read_vec3f(si)
        let nbl: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let st: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        codec.write_vec3f(out_p, pbl)
        codec.write_vec3f(out_n, nbl)
        codec.write_vec2f(out_uv, st)
        return face
    }
    let xf: usize = shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT
    let r: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    let a: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P1)
    let b: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P2)
    let pm: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P3)
    var obj: rec.Vec3f = rec.zero_vec3f()
    var error: rec.Vec3f = rec.zero_vec3f()
    var no: rec.Vec3f = rec.zero_vec3f()
    var uv: rec.Vec2f = rec.zero_vec2f()
    match kind {
        0 => {
            let dir: rec.Vec3f = sampling.sample_uniform_sphere(u)
            let sp0: rec.Vec3f = linalg_shims.vec3_scale(dir, r)
            let len_value: f32 = linalg_shims.vec3_len(sp0)
            let sp: rec.Vec3f = linalg_shims.vec3_scale(sp0, r / len_value)
            let se: rec.Vec3f = emitter_error(sp, 5)
            let suv: rec.Vec2f = emitter_sphere_uv(shape, sp, r)
            obj = sp
            error = se
            no = sp
            uv = suv
        }
        1 => {
            let pd: rec.Vec2f = sampling.sample_uniform_disk_concentric(u)
            let dx: f32 = pd.x
            let dy: f32 = pd.y
            let px: f32 = r * dx
            let py: f32 = r * dy
            let dp: rec.Vec3f = linalg_shims.vec3_make(px, py, a)
            let du: f32 = emitter_azimuth(dx, dy, pm)
            let xx: f32 = px * px
            let rd: f32 = ffi.sqrt_f32(xx + (py * py))
            let d0: f32 = r - rd
            let dv: f32 = d0 / (r - b)
            let du0: rec.Vec2f = rec.Vec2f { x: du, y: 0.0 }
            let duv: rec.Vec2f = vec.with_vec2f_1(du0, dv)
            obj = dp
            error = rec.zero_vec3f()
            no = rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }
            uv = duv
        }
        _ => {
            let z0: f32 = (1.0 as f32 - x) * a
            let z: f32 = z0 + (x * b)
            let phi: f32 = y * pm
            let phi_sc_pair: rec.F32F32Result = scattering.sincos(phi)
            let cx: f32 = phi_sc_pair.b * r
            let cn0: rec.Vec3f = linalg_shims.vec3_make(cx, phi_sc_pair.a * r, 0.0 as f32)
            let hr: f32 = linalg_shims.vec3_len(cn0)
            let cn: rec.Vec3f = linalg_shims.vec3_scale(cn0, r / hr)
            let cp: rec.Vec3f = vec.with_vec3f_2(cn, z)
            let ce: rec.Vec3f = emitter_error(cn, 3)
            let cu: f32 = phi / pm
            let dz: f32 = z - a
            let cv: f32 = dz / (b - a)
            let cu0: rec.Vec2f = rec.Vec2f { x: cu, y: 0.0 }
            let cuv: rec.Vec2f = vec.with_vec2f_1(cu0, cv)
            obj = cp
            error = ce
            no = cn
            uv = cuv
        }
    }
    let bounds: rec.Vec3fVec3fResult = point_bounds(obj, error)
    let render: rec.Vec3fVec3fResult = transform_hit_bounds(xf, bounds.a, bounds.b)
    let nw: rec.Vec3f = linalg_shims.xform_apply_normal(xf, no)
    let n: rec.Vec3f = linalg_shims.vec3_normalize(nw)
    let rv: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_REVERSE_ORIENT)
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n)
    let normal: rec.Vec3f = if ((rv & 1) != 0) { nn } else { n }
    codec.write_vec3f(out_p, render.a)
    codec.write_vec3f(out_err, render.b)
    codec.write_vec3f(out_n, normal)
    codec.write_vec2f(out_uv, uv)
    return 0
}

// v4 reports object Area() on quadrics, including scaled ones (discouraged
// by v4). A warped bilinear patch has a position-dependent area density.
pub fn shape_emitter_measure(shape: usize, p: rec.Vec3f, n: rec.Vec3f, area: f32) -> f32 {
    let kind: i32 = mem.load_i32(shape)
    if kind != 3 {
        return area
    }
    let data_value: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    let p00: rec.Vec3f = codec.read_vec3f(data_value)
    let p01: rec.Vec3f = codec.read_vec3f(data_value + layout.VEC3F_SIZE)
    let p10: rec.Vec3f = codec.read_vec3f(data_value + 2 as usize * layout.VEC3F_SIZE)
    let p11: rec.Vec3f = codec.read_vec3f(data_value + 3 as usize * layout.VEC3F_SIZE)
    let B: rec.Vec3f = linalg_shims.vec3_sub(p10, p00)
    let C: rec.Vec3f = linalg_shims.vec3_sub(p01, p00)
    let E: rec.Vec3f = linalg_shims.vec3_sub(p11, p01)
    let D: rec.Vec3f = linalg_shims.vec3_sub(E, B)
    let P: rec.Vec3f = linalg_shims.vec3_sub(p, p00)
    let A: rec.Vec3f = linalg_shims.vec3_cross(B, C)
    let U: rec.Vec3f = linalg_shims.vec3_cross(B, D)
    let H: rec.Vec3f = linalg_shims.vec3_cross(P, D)
    let K: rec.Vec3f = linalg_shims.vec3_cross(P, C)
    let delta: rec.Vec3f = linalg_shims.vec3_sub(A, H)
    let base: f32 = linalg_shims.vec3_len_sq(delta)
    let uk: f32 = linalg_shims.vec3_dot(U, K)
    let j2: f32 = ffi.fmuladd_f32(4.0 as f32, uk, base)
    let j: f32 = ffi.lml_safe_sqrtf(j2)
    let measure: f32 = spherical_rectangle.patch_area_measure(data_value, P, n, B, C, D, j)
    return measure
}
