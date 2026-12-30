use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims
use std.native as mem

// The CPU subtracts the binary32 ShadowEpsilon in the active precision.
pub fn shadow_t_max() -> f32 {
    return 1.0 as f32 - 0.0001 as f32
}

// Ray::operator()(t) rounds the displacement before adding the origin.
// This point feeds both medium lookups and the shadow-ray RNG.
pub fn ray_at(o: rec.Vec3f, d: rec.Vec3f, t: f32) -> rec.Vec3f {
    let x: f32 = o.x + (d.x * t)
    let y: f32 = o.y + (d.y * t)
    let z: f32 = o.z + (d.z * t)
    let a: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let b: rec.Vec3f = vec.with_vec3f_1(a, y)
    let p: rec.Vec3f = vec.with_vec3f_2(b, z)
    return p
}

// Exact pbrt-v4 OffsetRayOrigin(p, pError, n, w)
pub fn offset_ray_origin(p: rec.Vec3f, pErr: rec.Vec3f, n: rec.Vec3f, w: rec.Vec3f) -> rec.Vec3f {
    let nx: f32 = n.x
    let ny: f32 = n.y
    let nz: f32 = n.z
    let anx: f32 = ffi.fabs_f32(nx)
    let any_value: f32 = ffi.fabs_f32(ny)
    let anz: f32 = ffi.fabs_f32(nz)
    let abs_n: rec.Vec3f = linalg_shims.vec3_make(anx, any_value, anz)
    let d: f32 = linalg_shims.dot_normal(pErr, abs_n)
    let wn: f32 = linalg_shims.dot_normal(w, n)
    let neg: bool = wn < 0.0 as f32
    let ds: f32 = if neg { -d } else { d }
    let ox: f32 = ds * nx
    let oy: f32 = ds * ny
    let oz: f32 = ds * nz
    let qx0: f32 = p.x + ox
    let qy0: f32 = p.y + oy
    let qz0: f32 = p.z + oz
    let ux: f32 = ffi.lml_next_float_up(qx0)
    let dx: f32 = ffi.lml_next_float_down(qx0)
    let gx: bool = ox > 0.0 as f32
    let qx1: f32 = if ox < 0.0 as f32 { dx } else { qx0 }
    let qx: f32 = if gx { ux } else { qx1 }
    let uy: f32 = ffi.lml_next_float_up(qy0)
    let dy: f32 = ffi.lml_next_float_down(qy0)
    let gy: bool = oy > 0.0 as f32
    let qy1: f32 = if oy < 0.0 as f32 { dy } else { qy0 }
    let qy: f32 = if gy { uy } else { qy1 }
    let uz: f32 = ffi.lml_next_float_up(qz0)
    let dz: f32 = ffi.lml_next_float_down(qz0)
    let gz: bool = oz > 0.0 as f32
    let qz1: f32 = if oz < 0.0 as f32 { dz } else { qz0 }
    let qz: f32 = if gz { uz } else { qz1 }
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
    let dn: f32 = linalg_shims.dot_normal(d, n)
    let med: i32 = if dn > 0.0 as f32 { out_m } else { in_m }
    let r0: rec.Ray = rec.Ray { origin: o, direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let r1: rec.Ray = vec.with_ray_1(r0, d)
    let r2: rec.Ray = vec.with_ray_2(r1, 0.0 as f32)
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
    let dn: f32 = linalg_shims.dot_normal(d, n)
    let med: i32 = if dn > 0.0 as f32 { out_m } else { in_m }
    mem.store_f32(out_tmax, shadow_t_max())
    let r0: rec.Ray = rec.Ray { origin: o, direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let r1: rec.Ray = vec.with_ray_1(r0, d)
    let r2: rec.Ray = vec.with_ray_2(r1, 0.0 as f32)
    let r3: rec.Ray = vec.with_ray_3(r2, med)
    return r3
}

// SurfaceInteraction::SkipIntersection: advance both auxiliary origins by
// the main ray's hit distance without changing their directions.
pub fn skip_ray_diffs(si: usize, diff: usize) {
    let t: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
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
fn specular_direction(rd: rec.Vec3f, wo: rec.Vec3f, wi: rec.Vec3f, n: rec.Vec3f, dndu: rec.Vec3f, dndv: rec.Vec3f, du: f32, dv: f32, transmit: bool, eta: f32) -> rec.Vec3f {
    let nu: rec.Vec3f = linalg_shims.vec3_scale(dndu, du)
    let nv: rec.Vec3f = linalg_shims.vec3_scale(dndv, dv)
    let dn: rec.Vec3f = linalg_shims.vec3_add(nu, nv)
    let neg_rd: rec.Vec3f = linalg_shims.vec3_neg(rd)
    let dwo: rec.Vec3f = linalg_shims.vec3_sub(neg_rd, wo)
    let cos_o: f32 = linalg_shims.dot_normal(wo, n)
    let a: f32 = linalg_shims.dot_normal(dwo, n)
    let b: f32 = linalg_shims.dot_normal(wo, dn)
    let dcos: f32 = a + b
    if !transmit {
        let base_r: rec.Vec3f = linalg_shims.vec3_sub(wi, dwo)
        let r1: rec.Vec3f = linalg_shims.vec3_scale(dn, cos_o)
        let r2: rec.Vec3f = linalg_shims.vec3_scale(n, dcos)
        let r3: rec.Vec3f = linalg_shims.vec3_add(r1, r2)
        let r4: rec.Vec3f = linalg_shims.vec3_scale(r3, 2.0 as f32)
        let r: rec.Vec3f = linalg_shims.vec3_add(base_r, r4)
        return r
    }
    let back: bool = cos_o < 0.0 as f32
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n)
    let ndn: rec.Vec3f = linalg_shims.vec3_neg(dn)
    let nt: rec.Vec3f = if back { nn } else { n }
    let dnt: rec.Vec3f = if back { ndn } else { dn }
    let dcos_t: f32 = if back { -dcos } else { dcos }
    let co: f32 = ffi.fabs_f32(cos_o)
    let ci: f32 = linalg_shims.dot_normal(wi, nt)
    let abs_ci: f32 = ffi.fabs_f32(ci)
    let mu: f32 = (co / eta) - abs_ci
    let inv_eta: f32 = 1.0 as f32 / eta
    let dmu: f32 = dcos_t * (inv_eta + (((1.0 as f32 / (eta * eta)) * co) / ci))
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
pub fn specular_ray_diffs(si: usize, diff: usize, uv: rec.F32x4, wi: rec.Vec3f, flags: i32, eta: f32) -> bool {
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
    let x2: f32 = linalg_shims.vec3_len_sq(x)
    let y2: f32 = linalg_shims.vec3_len_sq(y)
    let ox2: f32 = linalg_shims.vec3_len_sq(r.rx_origin)
    let oy2: f32 = linalg_shims.vec3_len_sq(r.ry_origin)
    let x_ok: bool = x2 <= 1e16 as f32
    let y_ok: bool = y2 <= 1e16 as f32
    let ox_ok: bool = ox2 <= 1e16 as f32
    let oy_ok: bool = oy2 <= 1e16 as f32
    let dirs_ok: bool = x_ok && y_ok
    let ok_value: bool = dirs_ok && (ox_ok && oy_ok)
    codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RX_DIRECTION, x)
    codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RY_DIRECTION, y)
    return ok_value
}
