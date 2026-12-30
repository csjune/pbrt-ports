use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims
use std.native as mem

// The CPU subtracts the binary32 ShadowEpsilon in the active precision.
pub fn shadow_t_max() -> f64 {
    return 1.0 - (0.0001 as f32 as f64)
}

// Ray::operator()(t) rounds the displacement before adding the origin.
// This point feeds both medium lookups and the shadow-ray RNG.
pub fn ray_at(o: rec.Vec3f, d: rec.Vec3f, t: f64) -> rec.Vec3f {
    let x: f64 = o.x + (d.x * t)
    let y: f64 = o.y + (d.y * t)
    let z: f64 = o.z + (d.z * t)
    let a: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let b: rec.Vec3f = vec.with_vec3f_1(a, y)
    let p: rec.Vec3f = vec.with_vec3f_2(b, z)
    return p
}

// Exact pbrt-v4 OffsetRayOrigin(p, pError, n, w)
pub fn offset_ray_origin(p: rec.Vec3f, pErr: rec.Vec3f, n: rec.Vec3f, w: rec.Vec3f) -> rec.Vec3f {
    let nx: f64 = n.x
    let ny: f64 = n.y
    let nz: f64 = n.z
    let anx: f64 = ffi.fabs_f64(nx)
    let any_value: f64 = ffi.fabs_f64(ny)
    let anz: f64 = ffi.fabs_f64(nz)
    let abs_n: rec.Vec3f = linalg_shims.vec3_make(anx, any_value, anz)
    let d: f64 = linalg_shims.dot_normal(pErr, abs_n)
    let wn: f64 = linalg_shims.dot_normal(w, n)
    let neg: bool = wn < 0.0
    let ds: f64 = if neg { -d } else { d }
    let ox: f64 = ds * nx
    let oy: f64 = ds * ny
    let oz: f64 = ds * nz
    let qx0: f64 = p.x + ox
    let qy0: f64 = p.y + oy
    let qz0: f64 = p.z + oz
    let ux: f64 = ffi.lml_next_double_up(qx0)
    let dx: f64 = ffi.lml_next_double_down(qx0)
    let gx: bool = ox > 0.0
    let qx: f64 = if gx { ux } else { if ox < 0.0 { dx } else { qx0 } }
    let uy: f64 = ffi.lml_next_double_up(qy0)
    let dy: f64 = ffi.lml_next_double_down(qy0)
    let gy: bool = oy > 0.0
    let qy: f64 = if gy { uy } else { if oy < 0.0 { dy } else { qy0 } }
    let uz: f64 = ffi.lml_next_double_up(qz0)
    let dz: f64 = ffi.lml_next_double_down(qz0)
    let gz: bool = oz > 0.0
    let qz: f64 = if gz { uz } else { if oz < 0.0 { dz } else { qz0 } }
    let res: rec.Vec3f = linalg_shims.vec3_make(qx, qy, qz)
    return res
}

// A surface without a medium transition inherits the ray medium, including
// when both sides of an explicit MediumInterface name the same medium.
pub fn inherit_medium(si: usize, medium: i32) {
    let inside = si + layout.SURFACE_INTERACTION_INSIDE
    let outside = si + layout.SURFACE_INTERACTION_OUTSIDE
    if mem.load_i32(inside) == mem.load_i32(outside) {
        mem.store_i32(inside, medium)
        mem.store_i32(outside, medium)
    }
}

pub fn spawn_ray(si: usize, d: rec.Vec3f) -> rec.Ray {
    let p: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
    let pe: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
    let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let in_m: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_INSIDE)
    let out_m: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_OUTSIDE)
    let o: rec.Vec3f = offset_ray_origin(p, pe, n, d)
    let dn: f64 = linalg_shims.dot_normal(d, n)
    let med: i32 = if dn > 0.0 { out_m } else { in_m }
    let r0: rec.Ray = rec.Ray { origin: o, direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let r1: rec.Ray = vec.with_ray_1(r0, d)
    let r2: rec.Ray = vec.with_ray_2(r1, 0.0)
    let r3: rec.Ray = vec.with_ray_3(r2, med)
    return r3
}

// d = pTo - Point3f(pFrom), o = OffsetRayOrigin(pFrom, n, d).
// Keeps d unreversed when pTo lies on or within pError of the hit plane.
pub fn spawn_ray_to_point(si: usize, p2: rec.Vec3f) -> rec.Ray {
    let p: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
    let d: rec.Vec3f = linalg_shims.vec3_sub(p2, p)
    let ray: rec.Ray = spawn_ray(si, d)
    return ray
}

// SpawnRayTo(Point3fi, Normal3f, ..., Point3fi, Normal3f) offsets the
// the VolPath transmittance RNG hashes the actual ray, not the sampled wi.
pub fn shadow_direction(o: rec.Vec3f, p: rec.Vec3f, err_value: rec.Vec3f, n: rec.Vec3f) -> rec.Vec3f {
    let back: rec.Vec3f = linalg_shims.vec3_sub(o, p)
    let target: rec.Vec3f = offset_ray_origin(p, err_value, n, back)
    let d: rec.Vec3f = linalg_shims.vec3_sub(target, o)
    return d
}

// Point-only callers have no endpoint interval or normal.
pub fn spawn_ray_to(si: usize, p2: rec.Vec3f, out_tmax: usize) -> rec.Ray {
    let ray: rec.Ray = spawn_to(si, p2, rec.zero_vec3f(), rec.zero_vec3f(), false, out_tmax)
    return ray
}

pub fn spawn_ray_to_interaction(si: usize, p2: rec.Vec3f, err2: rec.Vec3f, n2: rec.Vec3f, out_tmax: usize) -> rec.Ray {
    let ray: rec.Ray = spawn_to(si, p2, err2, n2, true, out_tmax)
    return ray
}

fn spawn_to(si: usize, p2: rec.Vec3f, err2: rec.Vec3f, n2: rec.Vec3f, interaction: bool, out_tmax: usize) -> rec.Ray {
    let p: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
    let pe: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
    let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let in_m: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_INSIDE)
    let out_m: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_OUTSIDE)
    let d0: rec.Vec3f = linalg_shims.vec3_sub(p2, p)
    let o: rec.Vec3f = offset_ray_origin(p, pe, n, d0)
    var d: rec.Vec3f = rec.zero_vec3f()
    if interaction {
        let offset_d: rec.Vec3f = shadow_direction(o, p2, err2, n2)
        d = offset_d
    } else {
        let point_d: rec.Vec3f = linalg_shims.vec3_sub(p2, o)
        d = point_d
    }
    let dn: f64 = linalg_shims.dot_normal(d, n)
    let med: i32 = if dn > 0.0 { out_m } else { in_m }
    mem.store_f64(out_tmax, shadow_t_max())
    let r0: rec.Ray = rec.Ray { origin: o, direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let r1: rec.Ray = vec.with_ray_1(r0, d)
    let r2: rec.Ray = vec.with_ray_2(r1, 0.0)
    let r3: rec.Ray = vec.with_ray_3(r2, med)
    return r3
}

// SurfaceInteraction::SkipIntersection: advance both auxiliary origins by
// the main ray's hit distance without changing their directions.
pub fn skip_ray_diffs(si: usize, diff: usize) {
    let t: f64 = mem.load_f64(si + layout.SURFACE_INTERACTION_T)
    let r: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let tx: rec.Vec3f = linalg_shims.vec3_scale(r.rx_direction, t)
    let ty: rec.Vec3f = linalg_shims.vec3_scale(r.ry_direction, t)
    let x: rec.Vec3f = linalg_shims.vec3_add(r.rx_origin, tx)
    let y: rec.Vec3f = linalg_shims.vec3_add(r.ry_origin, ty)
    codec.write_vec3f(diff, x)
    codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RY_ORIGIN, y)
}

// One screen axis of v4 SurfaceInteraction::SpawnRay. eta is the actual
// relative IOR of the sample, including when the ray leaves a dielectric.
fn specular_direction(rd: rec.Vec3f, wo: rec.Vec3f, wi: rec.Vec3f, n: rec.Vec3f, dndu: rec.Vec3f, dndv: rec.Vec3f, du: f64, dv: f64, transmit: bool, eta: f64) -> rec.Vec3f {
    let nu: rec.Vec3f = linalg_shims.vec3_scale(dndu, du)
    let nv: rec.Vec3f = linalg_shims.vec3_scale(dndv, dv)
    let dn: rec.Vec3f = linalg_shims.vec3_add(nu, nv)
    let neg_rd: rec.Vec3f = linalg_shims.vec3_neg(rd)
    let dwo: rec.Vec3f = linalg_shims.vec3_sub(neg_rd, wo)
    let cos_o: f64 = linalg_shims.dot_normal(wo, n)
    let a: f64 = linalg_shims.dot_normal(dwo, n)
    let b: f64 = linalg_shims.dot_normal(wo, dn)
    let dcos: f64 = a + b
    if !transmit {
        let base_r: rec.Vec3f = linalg_shims.vec3_sub(wi, dwo)
        let r1: rec.Vec3f = linalg_shims.vec3_scale(dn, cos_o)
        let r2: rec.Vec3f = linalg_shims.vec3_scale(n, dcos)
        let r3: rec.Vec3f = linalg_shims.vec3_add(r1, r2)
        let r4: rec.Vec3f = linalg_shims.vec3_scale(r3, 2.0)
        let r: rec.Vec3f = linalg_shims.vec3_add(base_r, r4)
        return r
    }
    let back: bool = cos_o < 0.0
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n)
    let ndn: rec.Vec3f = linalg_shims.vec3_neg(dn)
    let nt: rec.Vec3f = if back { nn } else { n }
    let dnt: rec.Vec3f = if back { ndn } else { dn }
    let dcos_t: f64 = if back { -dcos } else { dcos }
    let co: f64 = ffi.fabs_f64(cos_o)
    let ci: f64 = linalg_shims.dot_normal(wi, nt)
    let abs_ci: f64 = ffi.fabs_f64(ci)
    let mu: f64 = (co / eta) - abs_ci
    let inv_eta: f64 = 1.0 / eta
    let dmu: f64 = dcos_t * (inv_eta + (((1.0 / (eta * eta)) * co) / ci))
    let eta_dwo: rec.Vec3f = linalg_shims.vec3_scale(dwo, eta)
    let base_t: rec.Vec3f = linalg_shims.vec3_sub(wi, eta_dwo)
    let t1: rec.Vec3f = linalg_shims.vec3_scale(dnt, mu)
    let t2: rec.Vec3f = linalg_shims.vec3_scale(nt, dmu)
    let t3: rec.Vec3f = linalg_shims.vec3_add(t1, t2)
    let t: rec.Vec3f = linalg_shims.vec3_add(base_t, t3)
    return t
}

// Projection has already advanced the origins. v4 propagates differentials
// for a pure delta sample on any surface, including analytic shapes.
// Planar and constant-normal surfaces have zero normal derivatives.
pub fn specular_ray_diffs(si: usize, diff: usize, uv: rec.F64x4, wi: rec.Vec3f, flags: i32, eta: f64) -> bool {
    // pdfIsProportional (bit 3) is independent of the sampled lobe.
    let lobe = flags & - 9
    let refl: bool = lobe == 5
    let trans: bool = lobe == 6
    if !(refl || trans) {
        return false
    }
    let wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
    let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let dndu: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDU)
    let dndv: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDV)
    let r: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let x: rec.Vec3f = specular_direction(r.rx_direction, wo, wi, n, dndu, dndv, uv.x, uv.y, trans, eta)
    let y: rec.Vec3f = specular_direction(r.ry_direction, wo, wi, n, dndu, dndv, uv.z, uv.w, trans, eta)
    let x2: f64 = linalg_shims.vec3_len_sq(x)
    let y2: f64 = linalg_shims.vec3_len_sq(y)
    let ox2: f64 = linalg_shims.vec3_len_sq(r.rx_origin)
    let oy2: f64 = linalg_shims.vec3_len_sq(r.ry_origin)
    // v4 promotes the binary32 length limit.
    let limit: f64 = 1e16 as f32 as f64
    let x_ok: bool = x2 <= limit
    let y_ok: bool = y2 <= limit
    let ox_ok: bool = ox2 <= limit
    let oy_ok: bool = oy2 <= limit
    let dirs_ok: bool = x_ok && y_ok
    let ok_value: bool = dirs_ok && (ox_ok && oy_ok)
    codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RX_DIRECTION, x)
    codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RY_DIRECTION, y)
    return ok_value
}
