use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.scattering
use render.procedural
use render.spherical_rectangle
use std.native as mem

// When present, face IDs immediately follow the 3*n_tris vertex indices.
pub fn tri_has_faces(mesh: usize) -> bool {
    return mem.load_i32(mesh + layout.PBRT_TRI_MESH_ORDER) < 0
}

// Geometry-only callers use raw local IDs. Parsed meshes without a face map
// use the default Ptex face 0, independent of tessellation and BVH order.
pub fn tri_face_index(mesh: usize, tri: i32) -> i32 {
    let order = mem.load_i32(mesh + layout.PBRT_TRI_MESH_ORDER)
    if order >= 0 {
        return if order == 0 { tri } else { 0 }
    }
    let nt = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
    let indices = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    return mem.load_i32(indices + (nt as usize * 3 + tri as usize) * 4)
}

fn ext_lerpf(t: f32, a: f32, b: f32) -> f32 {
    let left: f32 = (1.0 as f32 - t) * a
    return left + (t * b)
}

fn v3_lerp(t: f32, a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let rx: f32 = ext_lerpf(t, a.x, b.x)
    let ry: f32 = ext_lerpf(t, a.y, b.y)
    let rz: f32 = ext_lerpf(t, a.z, b.z)
    let r: rec.Vec3f = linalg_shims.vec3_make(rx, ry, rz)
    return r
}

pub fn bilinear_bounds(shape: usize) -> rec.Bounds3f {
    let d: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    if d == 0 {
        let eb: rec.Bounds3f = linalg_shims.bounds3_empty()
        return eb
    }
    let p00: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P00)
    let p01: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P01)
    let p10: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P10)
    let p11: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P11)
    let b0: rec.Bounds3f = linalg_shims.bounds3_empty()
    let b1: rec.Bounds3f = linalg_shims.bounds3_union_pt(b0, p00)
    let b2: rec.Bounds3f = linalg_shims.bounds3_union_pt(b1, p01)
    let b3: rec.Bounds3f = linalg_shims.bounds3_union_pt(b2, p10)
    let b4: rec.Bounds3f = linalg_shims.bounds3_union_pt(b3, p11)
    return b4
}

pub fn bilinear_area(shape: usize) -> f32 {
    let d: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    if d == 0 {
        return 0.0 as f32
    }
    let p00: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P00)
    let p01: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P01)
    let p10: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P10)
    let p11: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P11)
    if spherical_rectangle.rectangular(p00, p01, p10, p11) {
        let a = linalg_shims.vec3_len(linalg_shims.vec3_sub(p01, p00))
        let b = linalg_shims.vec3_len(linalg_shims.vec3_sub(p10, p00))
        return a * b
    }

    // Construct the same 3 by 3 grid and sum the crossed diagonals.
    // Replacing the cells by midpoint Jacobians changes the rounded flux.
    let grid = mem.stack(192, 16)
    var i: usize = 0
    while i < 16 {
        let u = (i / 4) as f32 / 3.0
        let v = (i % 4) as f32 / 3.0
        let pt = v3_lerp(u, v3_lerp(v, p00, p01), v3_lerp(v, p10, p11))
        codec.write_vec3f(grid + i * layout.VEC3F_SIZE, pt)
        i = i + 1
    }
    var area: f32 = 0.0
    var cell: usize = 0
    while cell < 9 {
        let q = grid + (cell + cell / 3) * layout.VEC3F_SIZE
        let a = linalg_shims.vec3_sub(codec.read_vec3f(q + 5 * layout.VEC3F_SIZE), codec.read_vec3f(q))
        let b = linalg_shims.vec3_sub(codec.read_vec3f(q + 4 * layout.VEC3F_SIZE), codec.read_vec3f(q + layout.VEC3F_SIZE))
        area = area + 0.5 as f32 * linalg_shims.vec3_len(linalg_shims.vec3_cross(a, b))
        cell = cell + 1
    }
    return area
}

// Only coincident corners collapse a patch to a triangle.
fn same_corner(a: rec.Vec3f, b: rec.Vec3f) -> bool {
    return a.x == b.x && a.y == b.y && a.z == b.z
}

fn oriented_patch_normal(du: rec.Vec3f, dv: rec.Vec3f, supplied: bool, shade: rec.Vec3f, reverse: bool) -> rec.Vec3f {
    let n = linalg_shims.vec3_normalize(linalg_shims.vec3_cross(du, dv))
    if supplied {
        return linalg_shims.vec3_face_forward(n, shade)
    }
    return if reverse { linalg_shims.vec3_neg(n) } else { n }
}

fn normal_sum(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f, d: rec.Vec3f) -> rec.Vec3f {
    return linalg_shims.vec3_add(linalg_shims.vec3_add(linalg_shims.vec3_add(a, b), c), d)
}

pub fn bilinear_normal_bounds(shape: usize) -> rec.DirectionCone {
    let all = rec.DirectionCone { axis: linalg_shims.vec3_make(0.0, 0.0, 1.0), cos_theta: -1.0 }
    let d = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    if d == 0 {
        return all
    }
    let p00 = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P00)
    let p10 = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P10)
    let p01 = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P01)
    let p11 = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P11)
    let supplied = mem.load_i32(d + layout.BILINEAR_PATCH_DATA_HAS_NORMALS) != 0
    let orient = mem.load_i32(shape + layout.PBRT_SHAPE_REVERSE_ORIENT)
    let swaps = mem.load_i32(shape + layout.PBRT_SHAPE_SWAPS_HANDEDNESS)
    let reverse = ((orient ^ swaps) & 1) != 0
    var a = rec.zero_vec3f()
    var b = rec.zero_vec3f()
    var c = rec.zero_vec3f()
    var e = rec.zero_vec3f()
    if supplied {
        a = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_N00)
        b = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_N10)
        c = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_N01)
        e = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_N11)
    }
    if same_corner(p00, p10) || same_corner(p10, p11) || same_corner(p11, p01) || same_corner(p01, p00) {
        let du = linalg_shims.vec3_sub(v3_lerp(0.5, p10, p11), v3_lerp(0.5, p00, p01))
        let dv = linalg_shims.vec3_sub(v3_lerp(0.5, p01, p11), v3_lerp(0.5, p00, p10))
        let shade = linalg_shims.vec3_scale(normal_sum(a, b, c, e), 0.25)
        let axis = oriented_patch_normal(du, dv, supplied, shade, reverse)
        return rec.DirectionCone { axis: linalg_shims.vec3_normalize(axis), cos_theta: 1.0 }
    }
    let n00 = oriented_patch_normal(linalg_shims.vec3_sub(p10, p00), linalg_shims.vec3_sub(p01, p00), supplied, a, reverse)
    let n10 = oriented_patch_normal(linalg_shims.vec3_sub(p11, p10), linalg_shims.vec3_sub(p00, p10), supplied, b, reverse)
    let n01 = oriented_patch_normal(linalg_shims.vec3_sub(p00, p01), linalg_shims.vec3_sub(p11, p01), supplied, c, reverse)
    let n11 = oriented_patch_normal(linalg_shims.vec3_sub(p01, p11), linalg_shims.vec3_sub(p10, p11), supplied, e, reverse)
    let n = linalg_shims.vec3_normalize(normal_sum(n00, n10, n01, n11))
    if !(linalg_shims.vec3_len_sq(n) > 0.0) {
        return all
    }
    let lo = ffi.minnum_f32(linalg_shims.vec3_dot(n, n00), linalg_shims.vec3_dot(n, n01))
    let hi = ffi.minnum_f32(linalg_shims.vec3_dot(n, n10), linalg_shims.vec3_dot(n, n11))
    let ct = float_bits.clampf(ffi.minnum_f32(lo, hi), -1.0, 1.0)
    return rec.DirectionCone { axis: linalg_shims.vec3_normalize(n), cos_theta: ct }
}

// P0 stores the mesh face index as bits, independent of the traversal shape ID.
fn blp_face_index(shape: usize) -> i32 {
    let face_f: f32 = mem.load_f32(shape + layout.PBRT_SHAPE_P0)
    return mem.f32_bits(face_f) as i32
}

// Pack a BilinearPatch PbrtShape (kind==3) into a 64-byte 1-cache-line HotBLP record
pub fn blp_pack_hot(shape: usize, shape_id: i32, has_tex: i32, out_hot: usize) {
    let d: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    let p00: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P00)
    let p01: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P01)
    let p10: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P10)
    let p11: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P11)
    let has_n: i32 = mem.load_i32(d + layout.BILINEAR_PATCH_DATA_HAS_NORMALS)
    let has_uv: i32 = mem.load_i32(d + layout.BILINEAR_PATCH_DATA_HAS_UV)
    let f11: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_REVERSE_ORIENT)
    let sw: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_SWAPS_HANDEDNESS)
    let abits: i32 = (f11 as u32 >> 1 as u32) as i32
    let atid_raw: i32 = abits - 1
    let has_a0: bool = abits != 0
    let atid: i32 = if has_a0 && (has_tex != 0) { atid_raw } else { -1 }
    let rev1: i32 = f11 & 1
    let fl_flip: i32 = (rev1 ^ (sw & 1)) << 1
    let fl_n: i32 = (has_n != 0) as i32 << 2
    let flags: i32 = ((has_uv != 0) as i32 | fl_flip) | fl_n
    codec.write_vec3f(out_hot + layout.HOT_BLP_P00, p00)
    codec.write_vec3f(out_hot + layout.HOT_BLP_P10, p10)
    codec.write_vec3f(out_hot + layout.HOT_BLP_P01, p01)
    codec.write_vec3f(out_hot + layout.HOT_BLP_P11, p11)
    mem.store_i32(out_hot + layout.HOT_BLP_SHAPE_ID, shape_id)
    mem.store_i32(out_hot + layout.HOT_BLP_ALPHA_TEX_ID, atid)
    mem.store_i32(out_hot + layout.HOT_BLP_FACE_INDEX, blp_face_index(shape))
    mem.store_i32(out_hot + layout.HOT_BLP_FLAGS, flags)
}

fn blp_abs(p: rec.Vec3f) -> rec.Vec3f {
    let ax: f32 = ffi.fabs_f32(p.x)
    let ay: f32 = ffi.fabs_f32(p.y)
    let az: f32 = ffi.fabs_f32(p.z)
    let v: rec.Vec3f = linalg_shims.vec3_make(ax, ay, az)
    return v
}

fn blp_max_abs(p: rec.Vec3f) -> f32 {
    let a: rec.Vec3f = blp_abs(p)
    let xy: f32 = ffi.maxnum_f32(a.x, a.y)
    let xyz: f32 = ffi.maxnum_f32(xy, a.z)
    return xyz
}

// Determinant of [a b c] (columns), in the order of v4's Determinant<3>.
fn blp_det(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f) -> f32 {
    let ay: f32 = a.y
    let az: f32 = a.z
    let by: f32 = b.y
    let bz: f32 = b.z
    let cy: f32 = c.y
    let cz: f32 = c.z
    let m12: f32 = float_bits.diff_of_products(by, cz, cy, bz)
    let m02: f32 = float_bits.diff_of_products(ay, cz, cy, az)
    let m01: f32 = float_bits.diff_of_products(ay, bz, by, az)
    let d: f32 = float_bits.diff_of_products(a.x, m12, b.x, m02)
    let det: f32 = ffi.fma_f32(c.x, m01, d)
    return det
}

// 4-wide compensated DifferenceOfProducts matching Cross/Dot order.
fn blp_dop4(x: rec.F32x4, y: rec.F32x4, z: rec.F32x4, w: rec.F32x4) -> rec.F32x4 {
    let cd: rec.F32x4 = vec.fmul_f32x4(z, w)
    let p1: rec.F32x4 = ffi.fma_v4f32(x, y, vec.fneg_f32x4(cd))
    let err_value: rec.F32x4 = ffi.fma_v4f32(vec.fneg_f32x4(z), w, cd)
    return vec.fadd_f32x4(p1, err_value)
}

// IntersectBilinearPatch (v4 shapes.h). Retain *both* valid roots for alpha
// rejection, not only the closest. Use tMax as the miss sentinel.
fn blp_root(u: f32, p00: rec.Vec3f, p10: rec.Vec3f, p01: rec.Vec3f, p11: rec.Vec3f, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> rec.F32F32Result {
    let uo: rec.Vec3f = v3_lerp(u, p00, p10)
    let other: rec.Vec3f = v3_lerp(u, p01, p11)
    let ud: rec.Vec3f = linalg_shims.vec3_sub(other, uo)
    let delta: rec.Vec3f = linalg_shims.vec3_sub(uo, ro)
    let perp: rec.Vec3f = linalg_shims.vec3_cross(rd, ud)
    let p2: f32 = linalg_shims.vec3_dot(perp, perp)
    let miss = rec.F32F32Result { a: tmax, b: 0.0 as f32 }
    if !(p2 > 0.0 as f32) {
        return miss
    }
    let vn = blp_det(delta, rd, perp)
    if !(vn >= 0.0 as f32 && vn <= p2) {
        return miss
    }
    let t = blp_det(delta, ud, perp) / p2
    if !(t > 0.0 as f32 && t < tmax) {
        return miss
    }
    // Compare in scene units. The ray speed is not part of the position error.
    let extent = blp_max_abs(ro) + blp_max_abs(p00) + blp_max_abs(p10) + blp_max_abs(p01) + blp_max_abs(p11)
    let gamma = float_bits.gamma(30)
    let bound = gamma * extent
    let distance = t * blp_max_abs(rd)
    if !(distance > bound) {
        return miss
    }
    let v = vn / p2
    if distance * distance <= bound * extent {
        // A rounded root can lie behind the ray on a nearly folded patch.
        let du = v3_lerp(v, linalg_shims.vec3_sub(p10, p00), linalg_shims.vec3_sub(p11, p01))
        let n = linalg_shims.vec3_cross(du, ud)
        let nd = linalg_shims.vec3_dot(n, rd)
        let to_hit = linalg_shims.vec3_add(delta, linalg_shims.vec3_scale(ud, v))
        if nd * linalg_shims.vec3_dot(n, to_hit) < 0.0 as f32 && nd * nd > gamma * linalg_shims.vec3_len_sq(n) * linalg_shims.vec3_len_sq(rd) {
            return miss
        }
    }
    return rec.F32F32Result { a: t, b: v }
}

fn bilinear_solve_scaled(p00: rec.Vec3f, p10: rec.Vec3f, p01: rec.Vec3f, p11: rec.Vec3f, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_t2: usize, out_u2: usize, out_v2: usize) -> i32 {
    let lo: usize = mem.stack(4, 4)
    let hi: usize = mem.stack(4, 4)
    let e: rec.Vec3f = linalg_shims.vec3_sub(p10, p00)
    let f: rec.Vec3f = linalg_shims.vec3_sub(p01, p11)
    let o0: rec.Vec3f = linalg_shims.vec3_sub(p00, ro)
    let o1: rec.Vec3f = linalg_shims.vec3_sub(p10, ro)
    let e0: rec.Vec3f = linalg_shims.vec3_sub(p01, p00)
    let e1: rec.Vec3f = linalg_shims.vec3_sub(p11, p10)
    let rdx: f32 = rd.x
    let rdy: f32 = rd.y
    let rdz: f32 = rd.z
    let ux0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, e.x)
    let ux1: rec.F32x4 = vec.with_f32x4_1(ux0, o0.x)
    let ux: rec.F32x4 = vec.with_f32x4_2(ux1, o1.x)
    let uy0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, e.y)
    let uy1: rec.F32x4 = vec.with_f32x4_1(uy0, o0.y)
    let uy: rec.F32x4 = vec.with_f32x4_2(uy1, o1.y)
    let uz0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, e.z)
    let uz1: rec.F32x4 = vec.with_f32x4_1(uz0, o0.z)
    let uz: rec.F32x4 = vec.with_f32x4_2(uz1, o1.z)
    let vx0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, f.x)
    let vx1: rec.F32x4 = vec.with_f32x4_1(vx0, rdx)
    let vx: rec.F32x4 = vec.with_f32x4_2(vx1, rdx)
    let vy0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, f.y)
    let vy1: rec.F32x4 = vec.with_f32x4_1(vy0, rdy)
    let vy: rec.F32x4 = vec.with_f32x4_2(vy1, rdy)
    let vz0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, f.z)
    let vz1: rec.F32x4 = vec.with_f32x4_1(vz0, rdz)
    let vz: rec.F32x4 = vec.with_f32x4_2(vz1, rdz)
    let cx: rec.F32x4 = blp_dop4(uy, vz, uz, vy)
    let cy: rec.F32x4 = blp_dop4(uz, vx, ux, vz)
    let cz: rec.F32x4 = blp_dop4(ux, vy, uy, vx)
    let dx0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rdx)
    let dx1: rec.F32x4 = vec.with_f32x4_1(dx0, e0.x)
    let dx: rec.F32x4 = vec.with_f32x4_2(dx1, e1.x)
    let dy0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rdy)
    let dy1: rec.F32x4 = vec.with_f32x4_1(dy0, e0.y)
    let dy: rec.F32x4 = vec.with_f32x4_2(dy1, e1.y)
    let dz0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rdz)
    let dz1: rec.F32x4 = vec.with_f32x4_1(dz0, e0.z)
    let dz: rec.F32x4 = vec.with_f32x4_2(dz1, e1.z)
    let px: rec.F32x4 = vec.fmul_f32x4(cx, dx)
    let py: rec.F32x4 = vec.fmul_f32x4(cy, dy)
    let pz: rec.F32x4 = vec.fmul_f32x4(cz, dz)
    let dots: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(px, py), pz)
    let a: f32 = dots.x
    let c: f32 = dots.y
    let has: i32 = float_bits.quadratic(a, dots.z - (a + c), c, lo, hi)
    if has == 0 {
        return 0
    }
    let u0: f32 = mem.load_f32(lo)
    let u1: f32 = mem.load_f32(hi)
    let u0_lo: bool = u0 >= 0.0 as f32
    let u0_ok: bool = u0_lo && (u0 <= 1.0 as f32)
    let u1_lo: bool = u1 >= 0.0 as f32
    let u1_in: bool = u1_lo && (u1 <= 1.0 as f32)
    let u1_ok: bool = u1_in && (u0 < u1 || u0 > u1)
    if !(u0_ok || u1_ok) {
        return 0
    }
    var t0: f32 = 0.0
    var v0: f32 = 0.0
    if u0_ok {
        let r0: rec.F32F32Result = blp_root(u0, p00, p10, p01, p11, ro, rd, tmax)
        let t0r: f32 = r0.a
        let v0r: f32 = r0.b
        t0 = t0r
        v0 = v0r
    } else {
        t0 = tmax
        v0 = 0.0 as f32
    }
    var t1: f32 = 0.0
    var v1: f32 = 0.0
    if u1_ok {
        let r1: rec.F32F32Result = blp_root(u1, p00, p10, p01, p11, ro, rd, tmax)
        let t1r: f32 = r1.a
        let v1r: f32 = r1.b
        t1 = t1r
        v1 = v1r
    } else {
        t1 = tmax
        v1 = 0.0 as f32
    }
    let swap: bool = t1 < t0
    let first_t: f32 = if swap { t1 } else { t0 }
    if !(first_t < tmax) {
        return 0
    }
    let first_u: f32 = if swap { u1 } else { u0 }
    let first_v: f32 = if swap { v1 } else { v0 }
    mem.store_f32(out_t2, first_t)
    mem.store_f32(out_u2, first_u)
    mem.store_f32(out_v2, first_v)
    let second_t: f32 = if swap { t0 } else { t1 }
    if !(second_t < tmax) {
        return 1
    }
    let second_u: f32 = if swap { u0 } else { u1 }
    let second_v: f32 = if swap { v0 } else { v1 }
    mem.store_f32(out_t2 + 4, second_t)
    mem.store_f32(out_u2 + 4, second_u)
    mem.store_f32(out_v2 + 4, second_v)
    return 2
}

// Floor(log2(x)) for positive finite inputs, including subnormals.
fn blp_exponent(x: f32) -> i32 {
    let e = (mem.f32_bits(x) >> 23) as i32
    if e != 0 {
        return e - 127
    }
    return (mem.f32_bits(x * 16777216.0 as f32) >> 23) as i32 - 151
}

// Do not precompute the reciprocal of a potentially subnormal divisor.
fn blp_div(v: rec.Vec3f, scale: f32) -> rec.Vec3f {
    return linalg_shims.vec3_make(v.x / scale, v.y / scale, v.z / scale)
}

// The discriminant squares a triple product. Scale positions and direction
// independently, then test t against the original open endpoint.
fn bilinear_solve_pts(p00: rec.Vec3f, p10: rec.Vec3f, p01: rec.Vec3f, p11: rec.Vec3f, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_t2: usize, out_u2: usize, out_v2: usize) -> i32 {
    let dir = blp_max_abs(rd)
    let m0 = ffi.maxnum_f32(blp_max_abs(p00), blp_max_abs(p10))
    let m1 = ffi.maxnum_f32(blp_max_abs(p01), blp_max_abs(p11))
    let pos = ffi.maxnum_f32(blp_max_abs(ro), ffi.maxnum_f32(m0, m1))
    let limit = 262144.0 as f32
    if ffi.maxnum_f32(pos, dir) <= limit && ffi.minnum_f32(pos, dir) >= 1.0 as f32 / limit {
        return bilinear_solve_scaled(p00, p10, p01, p11, ro, rd, tmax, out_t2, out_u2, out_v2)
    }
    let infinity = mem.f32_from_bits(0x7f800000)
    if !(pos > 0.0 as f32 && dir > 0.0 as f32 && pos < infinity && dir < infinity) {
        return 0
    }
    let pe = blp_exponent(pos)
    let de = blp_exponent(dir)
    let ps = ffi.lml_ldexpf(1.0 as f32, pe)
    let ds = ffi.lml_ldexpf(1.0 as f32, de)
    let t: usize = mem.stack(8, 4)
    let u: usize = mem.stack(8, 4)
    let v: usize = mem.stack(8, 4)
    let hits = bilinear_solve_scaled(blp_div(p00, ps), blp_div(p10, ps), blp_div(p01, ps), blp_div(p11, ps), blp_div(ro, ps), blp_div(rd, ds), infinity, t, u, v)
    var count: i32 = 0
    var i: i32 = 0
    while i < hits {
        let source = i as usize * 4
        let th = ffi.lml_ldexpf(mem.load_f32(t + source), pe - de)
        if th > 0.0 as f32 && th < tmax {
            let dest = count as usize * 4
            mem.store_f32(out_t2 + dest, th)
            mem.store_f32(out_u2 + dest, mem.load_f32(u + source))
            mem.store_f32(out_v2 + dest, mem.load_f32(v + source))
            count = count + 1
        }
        i = i + 1
    }
    return count
}

// Returns 0, 1, or 2 sorted hits into out_t2[0..1], out_u2[0..1], out_v2[0..1].
pub fn blp_intersect_hot(hbp: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_t2: usize, out_u2: usize, out_v2: usize) -> i32 {
    let p00: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P00)
    let p10: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P10)
    let p01: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P01)
    let p11: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P11)
    let nh: i32 = bilinear_solve_pts(p00, p10, p01, p11, ro, rd, tmax, out_t2, out_u2, out_v2)
    return nh
}

// Core analytic ray-bilinear-patch intersection from BilinearPatchData: writes closest t, u, v if hit and returns 1
fn bilinear_solve(d: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_t: usize, out_u: usize, out_v: usize) -> i32 {
    let t2: usize = mem.stack(8, 4)
    let u2: usize = mem.stack(8, 4)
    let v2: usize = mem.stack(8, 4)
    let rd_len: f32 = linalg_shims.vec3_len(rd)
    let z_rd: bool = !(rd_len > 0.0 as f32)
    let tm_bad: bool = !(tmax > 0.0 as f32)
    let ro_nan: bool = ((ro.x + ro.y) + ro.z) != ((ro.x + ro.y) + ro.z) || 0.0 as f32 != 0.0 as f32
    if (z_rd || tm_bad) || ro_nan {
        return 0
    }
    let p00w: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P00)
    let p01w: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P01)
    let p10w: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P10)
    let p11w: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P11)
    let nh: i32 = bilinear_solve_pts(p00w, p10w, p01w, p11w, ro, rd, tmax, t2, u2, v2)
    if !(nh > 0) {
        return 0
    }
    let tf: f32 = mem.load_f32(t2)
    let uf: f32 = mem.load_f32(u2)
    let vf: f32 = mem.load_f32(v2)
    mem.store_f32(out_t, tf)
    mem.store_f32(out_u, uf)
    mem.store_f32(out_v, vf)
    return 1
}

// BilinearPatch::InteractionFromIntersection takes the reciprocal of
// each ST partial independently, not the inverse of the UV Jacobian.
fn blp_inverse_partial(a: f32, b: f32) -> f32 {
    let d: f32 = a - b
    let abs: f32 = ffi.fabs_f32(d)
    let small: bool = abs < 1e-8 as f32
    let den: f32 = if small { 1.0 as f32 } else { d }
    let result: f32 = if small { 0.0 as f32 } else { 1.0 as f32 / den }
    return result
}

fn blp_combine(du: rec.Vec3f, a: f32, dv: rec.Vec3f, b: f32) -> rec.Vec3f {
    let x: rec.Vec3f = linalg_shims.vec3_scale(du, a)
    let y: rec.Vec3f = linalg_shims.vec3_scale(dv, b)
    let r: rec.Vec3f = linalg_shims.vec3_add(x, y)
    return r
}

// Deferred SurfaceInteraction materialization for a winning BilinearPatch hit (runs AT MOST ONCE per ray.)
pub fn bilinear_fill_si(shape: usize, shape_id: i32, rd: rec.Vec3f, t: f32, u: f32, v: f32, out_si: usize) -> rec.Vec3f {
    let d: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    let f4: usize = d + layout.BILINEAR_PATCH_DATA_N00
    let f5: usize = d + layout.BILINEAR_PATCH_DATA_N01
    let f6: usize = d + layout.BILINEAR_PATCH_DATA_N10
    let f7: usize = d + layout.BILINEAR_PATCH_DATA_N11
    let f8: usize = d + layout.BILINEAR_PATCH_DATA_UV00
    let f9: usize = d + layout.BILINEAR_PATCH_DATA_UV01
    let f10: usize = d + layout.BILINEAR_PATCH_DATA_UV10
    let f11: usize = d + layout.BILINEAR_PATCH_DATA_UV11
    let f12: usize = d + layout.BILINEAR_PATCH_DATA_HAS_NORMALS
    let p00: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P00)
    let p01: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P01)
    let p10: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P10)
    let p11: rec.Vec3f = codec.read_vec3f(d + layout.BILINEAR_PATCH_DATA_P11)
    let pv0: rec.Vec3f = v3_lerp(v, p00, p01)
    let pv1: rec.Vec3f = v3_lerp(v, p10, p11)
    let pu0: rec.Vec3f = v3_lerp(u, p00, p10)
    let pu1: rec.Vec3f = v3_lerp(u, p01, p11)
    let p_hit: rec.Vec3f = v3_lerp(u, pv0, pv1)
    let dp_u: rec.Vec3f = linalg_shims.vec3_sub(pv1, pv0)
    let dp_v: rec.Vec3f = linalg_shims.vec3_sub(pu1, pu0)
    let patch_n: rec.Vec3f = linalg_shims.vec3_cross(dp_u, dp_v)
    let has_uv: i32 = mem.load_i32(d + layout.BILINEAR_PATCH_DATA_HAS_UV)
    var uv_fin: rec.Vec2f = rec.zero_vec2f()
    var dpdu: rec.Vec3f = rec.zero_vec3f()
    var dpdv: rec.Vec3f = rec.zero_vec3f()
    var duds: f32 = 0.0
    var dvds: f32 = 0.0
    var dudt: f32 = 0.0
    var dvdt: f32 = 0.0
    if has_uv != 0 {
        let uv00: rec.Vec2f = codec.read_vec2f(f8)
        let uv01: rec.Vec2f = codec.read_vec2f(f9)
        let uv10: rec.Vec2f = codec.read_vec2f(f10)
        let uv11: rec.Vec2f = codec.read_vec2f(f11)
        let u00: f32 = uv00.x
        let v00: f32 = uv00.y
        let u01: f32 = uv01.x
        let v01: f32 = uv01.y
        let u10: f32 = uv10.x
        let v10: f32 = uv10.y
        let u11: f32 = uv11.x
        let v11: f32 = uv11.y
        let su0: f32 = ext_lerpf(u, u00, u10)
        let su1: f32 = ext_lerpf(u, u01, u11)
        let sv0: f32 = ext_lerpf(v, u00, u01)
        let sv1: f32 = ext_lerpf(v, u10, u11)
        let s_coord: f32 = ext_lerpf(u, sv0, sv1)
        let du_ds: f32 = blp_inverse_partial(sv1, sv0)
        let dv_ds: f32 = blp_inverse_partial(su1, su0)
        let tu0: f32 = ext_lerpf(u, v00, v10)
        let tu1: f32 = ext_lerpf(u, v01, v11)
        let tv0: f32 = ext_lerpf(v, v00, v01)
        let tv1: f32 = ext_lerpf(v, v10, v11)
        let t_coord: f32 = ext_lerpf(u, tv0, tv1)
        let du_dt: f32 = blp_inverse_partial(tv1, tv0)
        let dv_dt: f32 = blp_inverse_partial(tu1, tu0)
        let uvi0: rec.Vec2f = rec.Vec2f { x: s_coord, y: 0.0 }
        let uvi: rec.Vec2f = vec.with_vec2f_1(uvi0, t_coord)
        let dpds: rec.Vec3f = blp_combine(dp_u, du_ds, dp_v, dv_ds)
        let dpdt: rec.Vec3f = blp_combine(dp_u, du_dt, dp_v, dv_dt)
        let st_n: rec.Vec3f = linalg_shims.vec3_cross(dpds, dpdt)
        let nz_x: bool = st_n.x < 0.0 as f32 || st_n.x > 0.0 as f32
        let nz_y: bool = st_n.y < 0.0 as f32 || st_n.y > 0.0 as f32
        let nz_z: bool = st_n.z < 0.0 as f32 || st_n.z > 0.0 as f32
        let valid: bool = (nz_x || nz_y) || nz_z
        let orient: f32 = linalg_shims.vec3_dot(patch_n, st_n)
        let flip: bool = orient < 0.0 as f32
        let neg_dt: rec.Vec3f = linalg_shims.vec3_neg(dpdt)
        let dt: rec.Vec3f = if flip { neg_dt } else { dpdt }
        let part_s: rec.Vec3f = if valid { dpds } else { dp_u }
        let part_t: rec.Vec3f = if valid { dt } else { dp_v }
        uv_fin = uvi
        dpdu = part_s
        dpdv = part_t
        duds = du_ds
        dvds = dv_ds
        dudt = du_dt
        dvdt = dv_dt
    } else {
        let uvd0: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
        let uvd: rec.Vec2f = vec.with_vec2f_1(uvd0, v)
        uv_fin = uvd
        dpdu = dp_u
        dpdv = dp_v
        duds = 1.0 as f32
        dvds = 0.0 as f32
        dudt = 0.0 as f32
        dvdt = 1.0 as f32
    }
    var visit_curvature: bool = false
    let nc: rec.Vec3f = linalg_shims.vec3_cross(dpdu, dpdv)
    let ng0: rec.Vec3f = linalg_shims.vec3_normalize(nc)
    let mat_id: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_MAT_ID)
    let al_id: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_AREA_LIGHT_ID)
    let rev_raw: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_REVERSE_ORIENT)
    let sw_raw: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_SWAPS_HANDEDNESS)
    let in_med: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_INSIDE_MED_ID)
    let out_med: i32 = mem.load_i32(shape + layout.PBRT_SHAPE_OUTSIDE_MED_ID)
    let rev: i32 = rev_raw & 1
    let do_flip: bool = (rev ^ (sw_raw & 1)) != 0
    let ng_neg: rec.Vec3f = linalg_shims.vec3_neg(ng0)
    let ng: rec.Vec3f = if do_flip { ng_neg } else { ng0 }
    let has_n: i32 = mem.load_i32(f12)
    var n: rec.Vec3f = rec.zero_vec3f()
    var ns: rec.Vec3f = rec.zero_vec3f()
    var shdu: rec.Vec3f = rec.zero_vec3f()
    var shdv: rec.Vec3f = rec.zero_vec3f()
    var dn_u: rec.Vec3f = rec.zero_vec3f()
    var dn_v: rec.Vec3f = rec.zero_vec3f()
    if has_n != 0 {
        let n00: rec.Vec3f = codec.read_vec3f(f4)
        let n01: rec.Vec3f = codec.read_vec3f(f5)
        let n10: rec.Vec3f = codec.read_vec3f(f6)
        let n11: rec.Vec3f = codec.read_vec3f(f7)
        let nv0: rec.Vec3f = v3_lerp(v, n00, n01)
        let nv1: rec.Vec3f = v3_lerp(v, n10, n11)
        let ns0: rec.Vec3f = v3_lerp(u, nv0, nv1)
        let ns2: f32 = linalg_shims.vec3_len_sq(ns0)
        if ns2 > 0.0 as f32 {
            let nu0: rec.Vec3f = v3_lerp(u, n00, n10)
            let nu1: rec.Vec3f = v3_lerp(u, n01, n11)
            let dnu: rec.Vec3f = linalg_shims.vec3_sub(nv1, nv0)
            let dnv: rec.Vec3f = linalg_shims.vec3_sub(nu1, nu0)
            let ns1: rec.Vec3f = linalg_shims.vec3_normalize(ns0)
            let ng_face: rec.Vec3f = linalg_shims.vec3_face_forward(ng, ns1)
            let unit_n: rec.Vec3f = linalg_shims.vec3_normalize(ng)
            let rotation: rec.Frame = linalg_shims.rotate_from_to_rows(unit_n, ns1)
            // Rotate both tangents using the separately rounded products of v4's Transform.
            let ss: rec.Vec3f = linalg_shims.frame_to_local_unfused(rotation, dpdu)
            let ts: rec.Vec3f = linalg_shims.frame_to_local_unfused(rotation, dpdv)
            n = ng_face
            ns = ns1
            let tangents = linalg_shims.shading_tangents(ss, ts)
            shdu = tangents.a
            shdv = tangents.b
            dn_u = dnu
            dn_v = dnv
        } else {
            visit_curvature = true
        }
    } else {
        visit_curvature = true
    }
    if visit_curvature {
        let d0: rec.Vec3f = linalg_shims.vec3_sub(p00, p01)
        let d1: rec.Vec3f = linalg_shims.vec3_sub(p11, p10)
        let mixed: rec.Vec3f = linalg_shims.vec3_add(d0, d1)
        let E: f32 = linalg_shims.vec3_len_sq(dpdu)
        let F: f32 = linalg_shims.vec3_dot(dpdu, dpdv)
        let G: f32 = linalg_shims.vec3_len_sq(dpdv)
        let f: f32 = linalg_shims.vec3_dot(ng0, mixed)
        let det: f32 = float_bits.diff_of_products(E, G, F, F)
        let is_zero: bool = det == 0.0 as f32
        let div: f32 = if is_zero { 1.0 as f32 } else { det }
        let inv_det: f32 = if is_zero { 0.0 as f32 } else { 1.0 as f32 / div }
        let fF: f32 = f * F
        let neg_f: f32 = -f
        let mfE: f32 = neg_f * E
        let mfG: f32 = neg_f * G
        let ff: f32 = fF * inv_det
        let fe: f32 = mfE * inv_det
        let fg: f32 = mfG * inv_det
        let du_geo: rec.Vec3f = blp_combine(dpdu, ff, dpdv, fe)
        let dv_geo: rec.Vec3f = blp_combine(dpdu, fg, dpdv, ff)
        n = ng
        ns = ng
        shdu = dpdu
        shdv = dpdv
        dn_u = du_geo
        dn_v = dv_geo
    }
    let dnds: rec.Vec3f = blp_combine(dn_u, duds, dn_v, dvds)
    let dndt: rec.Vec3f = blp_combine(dn_u, dudt, dn_v, dvdt)
    let a00: rec.Vec3f = blp_abs(p00)
    let a01: rec.Vec3f = blp_abs(p01)
    let a10: rec.Vec3f = blp_abs(p10)
    let a11: rec.Vec3f = blp_abs(p11)
    let sum0: rec.Vec3f = linalg_shims.vec3_add(a00, a01)
    let sum1: rec.Vec3f = linalg_shims.vec3_add(sum0, a10)
    let sum2: rec.Vec3f = linalg_shims.vec3_add(sum1, a11)
    let g6: f32 = float_bits.gamma(6)
    let pe: rec.Vec3f = linalg_shims.vec3_scale(sum2, g6)
    let wo0: rec.Vec3f = linalg_shims.vec3_neg(rd)
    let wo: rec.Vec3f = linalg_shims.shading_normalize(wo0)
    let bounds: rec.Vec3fVec3fResult = linalg_shims.point_bounds(p_hit, pe)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_P, bounds.a)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_ERROR, bounds.b)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_WO, wo)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_NORMAL, n)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_NORMAL, ns)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDU, dpdu)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDV, dpdv)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDU, shdu)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDV, shdv)
    codec.write_vec2f(out_si + layout.SURFACE_INTERACTION_UV, uv_fin)
    mem.store_f32(out_si + layout.SURFACE_INTERACTION_T, t)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MATERIAL, mat_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_LIGHT, al_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MESH, -1)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_FACE, blp_face_index(shape))
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_INSIDE, in_med)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_OUTSIDE, out_med)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDU, dnds)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDV, dndt)
    // Use the original parametric derivatives for area sampling.
    return patch_n
}

pub fn bilinear_intersect_p(shape: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> i32 {
    let ta: usize = mem.stack(4, 4)
    let ua: usize = mem.stack(4, 4)
    let va: usize = mem.stack(4, 4)
    let d: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    if d == 0 {
        return 0
    }
    let h: i32 = bilinear_solve(d, ro, rd, tmax, ta, ua, va)
    return h
}

pub fn bilinear_intersect(shape: usize, shape_id: i32, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_si: usize) -> i32 {
    let ta: usize = mem.stack(4, 4)
    let ua: usize = mem.stack(4, 4)
    let va: usize = mem.stack(4, 4)
    let d: usize = mem.load_usize(shape + layout.PBRT_SHAPE_EXTRA)
    if d == 0 {
        return 0
    }
    let h: i32 = bilinear_solve(d, ro, rd, tmax, ta, ua, va)
    if h == 0 {
        return 0
    }
    let t: f32 = mem.load_f32(ta)
    let u: f32 = mem.load_f32(ua)
    let v: f32 = mem.load_f32(va)
    bilinear_fill_si(shape, shape_id, rd, t, u, v, out_si)
    return 1
}

pub fn loopsubdiv_build(verts_in: usize, nv_in: i32, idx_in: usize, ni_in: i32, levels: i32, out_v_p: usize, out_nv_p: usize, out_i_p: usize, out_ni_p: usize) {
    let lo: i32 = ffi.smax_i32(levels, 0)
    let lv: i32 = ffi.smin_i32(lo, 5)
    ffi.lml_mesh_loop_subdivide(verts_in, nv_in, idx_in, (ni_in / 3) * 3, lv, out_v_p, out_nv_p, out_i_p, out_ni_p)
    let idx = mem.load_usize(out_i_p)
    let fallback = mem.load_usize(out_v_p)
    if idx == 0 || fallback == 0 { return }
    let final_nv = mem.load_i32(out_nv_p)
    let final_ni = mem.load_i32(out_ni_p)
    var stride = 1 as i32 << (lv * 2)
    var ni = ni_in / 3 * 3
    if ni as i64 * stride as i64 != final_ni as i64 || nv_in > final_nv { return }

    // LML validates the mesh and builds the same four children as v4.
    // Every fourth index is a parent index. Use these coarser views to
    // apply the ordered v4 stencils without building another edge table.
    let next_nv = mem.stack(4, 4)
    var verts = verts_in
    var nv = nv_in
    loop {
        let result = loop_pass(verts, nv, idx, ni, nv_in, stride, final_nv, next_nv)
        if verts != verts_in { ffi.lml_free(verts) }
        // Keep LML's original result for a non-manifold ring.
        if result == 0 { return }
        if stride == 1 {
            ffi.lml_free(fallback)
            mem.store_usize(out_v_p, result)
            return
        }
        verts = result
        nv = mem.load_i32(next_nv)
        stride = stride / 4
        ni = ni * 4
    }
}

pub fn compute_smooth_normals(verts: usize, nv: i32, idx: usize, ni: i32) -> usize {
    let result: usize = ffi.lml_mesh_smooth_normals_alloc(verts, nv, idx, ni)
    return result
}

// Center first, then one rounded product per neighbor in SDVertex::oneRing order.
fn loop_weight(center: rec.Vec3f, ring: usize, count: i32, boundary: bool, limit: bool) -> rec.Vec3f {
    let n = count as f32
    if boundary {
        let beta: f32 = if limit { 1.0 as f32 / 5.0 as f32 } else { 0.125 }
        let first = codec.read_vec3f(ring)
        let last = codec.read_vec3f(ring + (count - 1) as usize * layout.VEC3F_SIZE)
        let c = linalg_shims.vec3_scale(center, 1.0 as f32 - 2.0 as f32 * beta)
        let p = linalg_shims.vec3_add(c, linalg_shims.vec3_scale(first, beta))
        return linalg_shims.vec3_add(p, linalg_shims.vec3_scale(last, beta))
    }
    let beta: f32 = if count == 3 { 0.1875 } else { 3.0 as f32 / (8.0 as f32 * n) }
    let weight = if limit { 1.0 as f32 / (n + 3.0 as f32 / (8.0 as f32 * beta)) } else { beta }
    var p = linalg_shims.vec3_scale(center, 1.0 as f32 - n * weight)
    var j = 0 as i32
    while j < count {
        let v = codec.read_vec3f(ring + j as usize * layout.VEC3F_SIZE)
        p = linalg_shims.vec3_add(p, linalg_shims.vec3_scale(v, weight))
        j = j + 1
    }
    return p
}

// Each center child lists the three edge vertices in parent order. A
// second visit replaces the boundary midpoint with the interior stencil.
// The wedge buffer is now free to record the first opposite vertex.
fn loop_edges(verts: usize, nv: i32, idx: usize, ni: i32, stride: i32, dest: usize, cap: i32, opposite: usize) -> i32 {
    var cursor = nv
    var face = 0 as i32
    while face < ni {
        let parent = idx + face as usize * stride as usize * 4
        let child = parent + 9 as usize * stride as usize
        var j = 0 as i32
        while j < 3 {
            let mid = mem.load_i32(child + j as usize * stride as usize)
            if mid < nv || mid > cursor || mid >= cap { return 0 }
            let a = mem.load_i32(parent + j as usize * stride as usize * 4)
            let b = mem.load_i32(parent + ((j + 1) % 3) as usize * stride as usize * 4)
            let c = mem.load_i32(parent + ((j + 2) % 3) as usize * stride as usize * 4)
            let p = codec.read_vec3f(verts + a as usize * layout.VEC3F_SIZE)
            let q = codec.read_vec3f(verts + b as usize * layout.VEC3F_SIZE)
            let slot = opposite + (mid - nv) as usize * 4
            let out = dest + mid as usize * layout.VEC3F_SIZE
            if mid == cursor {
                mem.store_i32(slot, c)
                let sum = linalg_shims.vec3_add(linalg_shims.vec3_scale(p, 0.5), linalg_shims.vec3_scale(q, 0.5))
                codec.write_vec3f(out, sum)
                cursor = cursor + 1
            } else {
                let first = mem.load_i32(slot)
                if first < 0 { return 0 }
                mem.store_i32(slot, -1)
                let r = codec.read_vec3f(verts + first as usize * layout.VEC3F_SIZE)
                let s = codec.read_vec3f(verts + c as usize * layout.VEC3F_SIZE)
                let pq = linalg_shims.vec3_add(linalg_shims.vec3_scale(p, 0.375), linalg_shims.vec3_scale(q, 0.375))
                let pqr = linalg_shims.vec3_add(pq, linalg_shims.vec3_scale(r, 0.125))
                codec.write_vec3f(out, linalg_shims.vec3_add(pqr, linalg_shims.vec3_scale(s, 0.125)))
            }
            j = j + 1
        }
        face = face + 3
    }
    return cursor
}

// For a standalone mesh every vertex is a control vertex.
pub fn loopsubdiv_limit_normals(verts: usize, nv: i32, idx: usize, ni: i32) -> usize {
    return loopsubdiv_normals(verts, nv, idx, ni, nv)
}

pub fn loopsubdiv_normals(verts: usize, nv: i32, idx: usize, ni: i32, control_nv: i32) -> usize {
    return loop_pass(verts, nv, idx, ni, control_nv, 1, nv, 0)
}

// Positions and limit tangents must use the same ordered one-ring.
// Only normals use the face-normal fallback for degenerate vertices.
fn loop_pass(verts: usize, nv: i32, idx: usize, ni: i32, control_nv: i32, stride: i32, final_nv: i32, next_nv: usize) -> usize {
    let positions = next_nv != 0
    if stride == 1 && nv != final_nv { return 0 }
    let cap = if stride == 1 { nv } else { ffi.smin_i32(final_nv, nv + ni) }
    let s_acc: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let t_acc: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let fb_acc: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let v_null: bool = verts == 0
    let i_null: bool = idx == 0
    let nv_bad: bool = nv <= 0
    let nt: i32 = ni / 3
    let nt_bad: bool = nt <= 0
    let bad0: bool = v_null || i_null
    if bad0 || (nv_bad || nt_bad) {
        return 0
    }
    let nv64: i64 = nv as i64
    let nw64: i64 = nt as i64 * 3
    let nvp1_64: i64 = nv64 + 1
    let v3_sz: i64 = layout.VEC3F_SIZE as i64
    let out_bytes: i64 = cap as i64 * v3_sz
    let i32_nv_b: i64 = nv64 << 2
    let i32_nvp1_b: i64 = nvp1_64 << 2
    let i32_nw_b: i64 = nw64 << 2
    let out_n: usize = ffi.lml_alloc_zero(out_bytes)
    let deg: usize = ffi.lml_alloc_zero(i32_nv_b)
    let off: usize = ffi.lml_alloc_zero(i32_nvp1_b)
    let cur: usize = ffi.lml_alloc_zero(i32_nv_b)
    let wnext: usize = ffi.lml_alloc_zero(i32_nw_b)
    let wprev: usize = ffi.lml_alloc_zero(i32_nw_b)
    let o0: bool = out_n == 0
    let o1: bool = deg == 0
    let o2: bool = off == 0
    let o3: bool = cur == 0
    let o4: bool = wnext == 0
    let o5: bool = wprev == 0
    let oom0: bool = o0 || o1
    let oom1: bool = o2 || o3
    let oom2: bool = o4 || o5
    if !((oom0 || oom1) || oom2) {
        var dt: i32 = 0
        var exit_deg_loop: i32 = 0
        loop {
            if dt >= nt {
                exit_deg_loop = 0
                break
            }
            let d3: i64 = dt as i64 * 3
            let d3p1: i64 = d3 + 1
            let d3p2: i64 = d3 + 2
            let dv0: i32 = mem.load_i32(idx + d3 as usize * stride as usize * 4)
            let dv1: i32 = mem.load_i32(idx + d3p1 as usize * stride as usize * 4)
            let dv2: i32 = mem.load_i32(idx + d3p2 as usize * stride as usize * 4)
            let ok0: bool = dv0 as u32 < nv as u32
            let ok1: bool = dv1 as u32 < nv as u32
            let ok2: bool = dv2 as u32 < nv as u32
            if !((ok0 && ok1) && ok2) {
                exit_deg_loop = 1
                break
            }
            let dg0p: usize = deg + dv0 as i64 as usize * 4
            let dg0: i32 = mem.load_i32(dg0p)
            mem.store_i32(dg0p, dg0 + 1)
            let dg1p: usize = deg + dv1 as i64 as usize * 4
            let dg1: i32 = mem.load_i32(dg1p)
            mem.store_i32(dg1p, dg1 + 1)
            let dg2p: usize = deg + dv2 as i64 as usize * 4
            let dg2: i32 = mem.load_i32(dg2p)
            mem.store_i32(dg2p, dg2 + 1)
            let dt1: i32 = dt + 1
            dt = dt1
        }
        if exit_deg_loop == 0 {
            mem.store_i32(off, 0)
            var pu: i32 = 0
            var pmax: i32 = 0
            var ps: i32 = 0
            while !(pu >= nv) {
                let pu64: i64 = pu as i64
                mem.store_i32(cur + pu64 as usize * 4, ps)
                let dgu: i32 = mem.load_i32(deg + pu64 as usize * 4)
                let ps1: i32 = ps + dgu
                mem.store_i32(off + (pu64 + 1) as usize * 4, ps1)
                let pmax1: i32 = ffi.smax_i32(pmax, dgu)
                let pu1: i32 = pu + 1
                pu = pu1
                pmax = pmax1
                ps = ps1
            }
            let ring: usize = ffi.lml_alloc_zero((pmax + 2) as i64 * v3_sz)
            if ring != 0 {
                var ft: i32 = 0
                var u: i32 = 0
                loop {
                    if ft >= nt {
                        u = 0
                        break
                    }
                    let f3: i64 = ft as i64 * 3
                    let f3p1: i64 = f3 + 1
                    let f3p2: i64 = f3 + 2
                    let fv0: i32 = mem.load_i32(idx + f3 as usize * stride as usize * 4)
                    let fv1: i32 = mem.load_i32(idx + f3p1 as usize * stride as usize * 4)
                    let fv2: i32 = mem.load_i32(idx + f3p2 as usize * stride as usize * 4)
                    let c0p: usize = cur + fv0 as i64 as usize * 4
                    let c0: i32 = mem.load_i32(c0p)
                    mem.store_i32(c0p, c0 + 1)
                    let c0_64: i64 = c0 as i64
                    mem.store_i32(wnext + c0_64 as usize * 4, fv1)
                    mem.store_i32(wprev + c0_64 as usize * 4, fv2)
                    let c1p: usize = cur + fv1 as i64 as usize * 4
                    let c1: i32 = mem.load_i32(c1p)
                    mem.store_i32(c1p, c1 + 1)
                    let c1_64: i64 = c1 as i64
                    mem.store_i32(wnext + c1_64 as usize * 4, fv2)
                    mem.store_i32(wprev + c1_64 as usize * 4, fv0)
                    let c2p: usize = cur + fv2 as i64 as usize * 4
                    let c2: i32 = mem.load_i32(c2p)
                    mem.store_i32(c2p, c2 + 1)
                    let c2_64: i64 = c2 as i64
                    mem.store_i32(wnext + c2_64 as usize * 4, fv0)
                    mem.store_i32(wprev + c2_64 as usize * 4, fv1)
                    let ft1: i32 = ft + 1
                    ft = ft1
                }
                var valid = true
                while !(u >= nv) {
                    var visit_store_zero: bool = false
                    let u64_value: i64 = u as i64
                    let ustart: i32 = mem.load_i32(off + u64_value as usize * 4)
                    let udeg: i32 = mem.load_i32(deg + u64_value as usize * 4)
                    let out_up: usize = out_n + u64_value as usize * layout.VEC3F_SIZE
                    let pu_v: rec.Vec3f = codec.read_vec3f(verts + u64_value as usize * layout.VEC3F_SIZE)
                    if udeg <= 0 {
                        visit_store_zero = true
                    } else {
                        var bm: i32 = 0
                        var visit_emit_limit_n: bool = false
                        var visit_fallback_init: bool = false
                        var exit_bd_outer: i32 = 0
                        var bm_nv: i32 = 0
                        loop {
                            if bm >= udeg {
                                exit_bd_outer = 0
                                break
                            }
                            bm_nv = mem.load_i32(wnext + (ustart + bm) as i64 as usize * 4)
                            var bm2: i32 = 0
                            var exit_bd_inner: i32 = 0
                            loop {
                                if bm2 >= udeg {
                                    exit_bd_inner = 0
                                    break
                                }
                                let bm2_pv: i32 = mem.load_i32(wprev + (ustart + bm2) as i64 as usize * 4)
                                if bm2_pv == bm_nv {
                                    exit_bd_inner = 1
                                    break
                                }
                                let bm2_1: i32 = bm2 + 1
                                bm2 = bm2_1
                            }
                            if exit_bd_inner == 0 {
                                exit_bd_outer = 1
                                break
                            }
                            let bm1: i32 = bm + 1
                            bm = bm1
                        }
                        if exit_bd_outer == 0 {
                            // v4 starts at the last incident face of each control vertex.
                            // A new edge starts at the center child of its first face,
                            // the third incident wedge. Refinement preserves that order.
                            let start = if u < control_nv || udeg < 3 { udeg - 1 } else { 2 }
                            var iw_cm: i32 = start
                            var iw_cnt: i32 = 0
                            var exit_walk_in_loop: i32 = 0
                            var iw_cnt1: i32 = 0
                            loop {
                                if !(iw_cnt < udeg) {
                                    exit_walk_in_loop = 0
                                    break
                                }
                                let iw_nv: i32 = mem.load_i32(wnext + (ustart + iw_cm) as i64 as usize * 4)
                                let iw_v: rec.Vec3f = codec.read_vec3f(verts + iw_nv as i64 as usize * layout.VEC3F_SIZE)
                                codec.write_vec3f(ring + iw_cnt as i64 as usize * layout.VEC3F_SIZE, iw_v)
                                iw_cnt1 = iw_cnt + 1
                                var iw_m2: i32 = 0
                                var exit_walk_in_search: i32 = 0
                                loop {
                                    if iw_m2 >= udeg {
                                        exit_walk_in_search = 0
                                        break
                                    }
                                    let iw_m2_pv: i32 = mem.load_i32(wprev + (ustart + iw_m2) as i64 as usize * 4)
                                    if iw_m2_pv == iw_nv {
                                        exit_walk_in_search = 1
                                        break
                                    }
                                    let iw_m2_1: i32 = iw_m2 + 1
                                    iw_m2 = iw_m2_1
                                }
                                if exit_walk_in_search == 0 {
                                    exit_walk_in_loop = 1
                                    break
                                }
                                if iw_m2 == start {
                                    exit_walk_in_loop = 2
                                    break
                                }
                                iw_cm = iw_m2
                                iw_cnt = iw_cnt1
                            }
                            match exit_walk_in_loop {
                                0 => {
                                    visit_fallback_init = true
                                }
                                1 => {
                                    visit_fallback_init = true
                                }
                                _ => {
                                    let in_man0: bool = iw_cnt1 == udeg
                                    if in_man0 && udeg >= 3 && positions {
                                        codec.write_vec3f(out_up, loop_weight(pu_v, ring, udeg, false, stride == 1))
                                    } else if in_man0 && udeg >= 3 {
                                        codec.write_vec3f(s_acc, rec.zero_vec3f())
                                        codec.write_vec3f(t_acc, rec.zero_vec3f())
                                        let in_valf: f32 = udeg as f32
                                        var ij: i32 = 0
                                        while !(ij >= udeg) {
                                            let i_ang_sc_pair: rec.F32F32Result = scattering.sincos((6.2831855 as f32 * ij as f32) / in_valf)
                                            let ij_rv: rec.Vec3f = codec.read_vec3f(ring + ij as i64 as usize * layout.VEC3F_SIZE)
                                            let is_sc: rec.Vec3f = linalg_shims.vec3_scale(ij_rv, i_ang_sc_pair.b)
                                            let it_sc: rec.Vec3f = linalg_shims.vec3_scale(ij_rv, i_ang_sc_pair.a)
                                            let is_old: rec.Vec3f = codec.read_vec3f(s_acc)
                                            let it_old: rec.Vec3f = codec.read_vec3f(t_acc)
                                            let is_new: rec.Vec3f = linalg_shims.vec3_add(is_old, is_sc)
                                            let it_new: rec.Vec3f = linalg_shims.vec3_add(it_old, it_sc)
                                            codec.write_vec3f(s_acc, is_new)
                                            codec.write_vec3f(t_acc, it_new)
                                            let ij1: i32 = ij + 1
                                            ij = ij1
                                        }
                                        visit_emit_limit_n = true
                                    } else {
                                        visit_fallback_init = true
                                    }
                                }
                            }
                        } else {
                            let r0_v: rec.Vec3f = codec.read_vec3f(verts + bm_nv as i64 as usize * layout.VEC3F_SIZE)
                            codec.write_vec3f(ring, r0_v)
                            var bw_cm: i32 = bm
                            var bw_cnt: i32 = 1
                            var bw_val: i32 = 0
                            var exit_walk_bd_loop: i32 = 0
                            var bw_cnt1: i32 = 0
                            loop {
                                if !(bw_cnt <= udeg) {
                                    bw_val = bw_cnt
                                    exit_walk_bd_loop = 0
                                    break
                                }
                                let bw_pv: i32 = mem.load_i32(wprev + (ustart + bw_cm) as i64 as usize * 4)
                                let bw_v: rec.Vec3f = codec.read_vec3f(verts + bw_pv as i64 as usize * layout.VEC3F_SIZE)
                                codec.write_vec3f(ring + bw_cnt as i64 as usize * layout.VEC3F_SIZE, bw_v)
                                bw_cnt1 = bw_cnt + 1
                                var bw_m2: i32 = 0
                                var exit_walk_bd_search: i32 = 0
                                loop {
                                    if bw_m2 >= udeg {
                                        exit_walk_bd_search = 0
                                        break
                                    }
                                    if bw_m2 != bw_cm {
                                        let bw_m2_nv: i32 = mem.load_i32(wnext + (ustart + bw_m2) as i64 as usize * 4)
                                        if bw_m2_nv == bw_pv {
                                            exit_walk_bd_search = 1
                                            break
                                        }
                                    }
                                    let bw_m2_1: i32 = bw_m2 + 1
                                    bw_m2 = bw_m2_1
                                }
                                if exit_walk_bd_search == 0 {
                                    exit_walk_bd_loop = 1
                                    break
                                }
                                bw_cm = bw_m2
                                bw_cnt = bw_cnt1
                            }
                            if exit_walk_bd_loop != 0 {
                                bw_val = bw_cnt1
                            }
                            let bd_man0: bool = bw_val == (udeg + 1)
                            if bd_man0 && bw_val >= 2 && positions {
                                codec.write_vec3f(out_up, loop_weight(pu_v, ring, bw_val, true, stride == 1))
                            } else if bd_man0 && bw_val >= 2 {
                                let b_last: i32 = bw_val - 1
                                let br0: rec.Vec3f = codec.read_vec3f(ring)
                                let brlast: rec.Vec3f = codec.read_vec3f(ring + b_last as i64 as usize * layout.VEC3F_SIZE)
                                let bS: rec.Vec3f = linalg_shims.vec3_sub(brlast, br0)
                                codec.write_vec3f(s_acc, bS)
                                if bw_val == 2 {
                                    let br1_2: rec.Vec3f = codec.read_vec3f(ring + layout.VEC3F_SIZE)
                                    let bv2_s: rec.Vec3f = linalg_shims.vec3_add(br0, br1_2)
                                    let bv2_p2: rec.Vec3f = linalg_shims.vec3_scale(pu_v, 2.0 as f32)
                                    let bv2_T: rec.Vec3f = linalg_shims.vec3_sub(bv2_s, bv2_p2)
                                    codec.write_vec3f(t_acc, bv2_T)
                                    visit_emit_limit_n = true
                                } else {
                                    if bw_val == 3 {
                                        let br1_3: rec.Vec3f = codec.read_vec3f(ring + layout.VEC3F_SIZE)
                                        let bv3_T: rec.Vec3f = linalg_shims.vec3_sub(br1_3, pu_v)
                                        codec.write_vec3f(t_acc, bv3_T)
                                        visit_emit_limit_n = true
                                    } else {
                                        if bw_val == 4 {
                                            let br1_4: rec.Vec3f = codec.read_vec3f(ring + layout.VEC3F_SIZE)
                                            let br2_4: rec.Vec3f = codec.read_vec3f(ring + 2 as usize * layout.VEC3F_SIZE)
                                            let br3_4: rec.Vec3f = codec.read_vec3f(ring + 3 as usize * layout.VEC3F_SIZE)
                                            let bv4_0: rec.Vec3f = linalg_shims.vec3_scale(br0, -1.0 as f32)
                                            let bv4_1: rec.Vec3f = linalg_shims.vec3_scale(br1_4, 2.0 as f32)
                                            let bv4_2: rec.Vec3f = linalg_shims.vec3_scale(br2_4, 2.0 as f32)
                                            let bv4_3: rec.Vec3f = linalg_shims.vec3_scale(br3_4, -1.0 as f32)
                                            let bv4_p: rec.Vec3f = linalg_shims.vec3_scale(pu_v, -2.0 as f32)
                                            let bv4_a: rec.Vec3f = linalg_shims.vec3_add(bv4_0, bv4_1)
                                            let bv4_b: rec.Vec3f = linalg_shims.vec3_add(bv4_a, bv4_2)
                                            let bv4_c: rec.Vec3f = linalg_shims.vec3_add(bv4_b, bv4_3)
                                            let bv4_T: rec.Vec3f = linalg_shims.vec3_add(bv4_c, bv4_p)
                                            codec.write_vec3f(t_acc, bv4_T)
                                            visit_emit_limit_n = true
                                        } else {
                                            let b_theta: f32 = 3.1415927 as f32 / b_last as f32
                                            let b_theta_sc_pair: rec.F32F32Result = scattering.sincos(b_theta)
                                            let b_cf: f32 = (2.0 as f32 * b_theta_sc_pair.b) - 2.0 as f32
                                            let bv5_end: rec.Vec3f = linalg_shims.vec3_add(br0, brlast)
                                            let bv5_t0: rec.Vec3f = linalg_shims.vec3_scale(bv5_end, b_theta_sc_pair.a)
                                            codec.write_vec3f(t_acc, bv5_t0)
                                            var bk: i32 = 1
                                            while !(bk >= b_last) {
                                                let bk_sn: f32 = ffi.lml_sinf(bk as f32 * b_theta)
                                                let bk_wt: f32 = b_cf * bk_sn
                                                let bkv: rec.Vec3f = codec.read_vec3f(ring + bk as i64 as usize * layout.VEC3F_SIZE)
                                                let bk_sc: rec.Vec3f = linalg_shims.vec3_scale(bkv, bk_wt)
                                                let bt_old: rec.Vec3f = codec.read_vec3f(t_acc)
                                                let bt_new: rec.Vec3f = linalg_shims.vec3_add(bt_old, bk_sc)
                                                codec.write_vec3f(t_acc, bt_new)
                                                let bk1: i32 = bk + 1
                                                bk = bk1
                                            }
                                            let bt_fin: rec.Vec3f = codec.read_vec3f(t_acc)
                                            let bt_neg: rec.Vec3f = linalg_shims.vec3_neg(bt_fin)
                                            codec.write_vec3f(t_acc, bt_neg)
                                            visit_emit_limit_n = true
                                        }
                                    }
                                }
                            } else {
                                visit_fallback_init = true
                            }
                        }
                        if visit_emit_limit_n {
                            let S_fin: rec.Vec3f = codec.read_vec3f(s_acc)
                            let T_fin: rec.Vec3f = codec.read_vec3f(t_acc)
                            let n_raw: rec.Vec3f = linalg_shims.vec3_cross(T_fin, S_fin)
                            let n_l2: f32 = linalg_shims.vec3_len_sq(n_raw)
                            if n_l2 > 0.0 as f32 {
                                let n_unit: rec.Vec3f = linalg_shims.vec3_normalize(n_raw)
                                codec.write_vec3f(out_up, n_unit)
                            } else {
                                visit_fallback_init = true
                            }
                        }
                        if visit_fallback_init && positions {
                            valid = false
                            break
                        }
                        if visit_fallback_init {
                            codec.write_vec3f(fb_acc, rec.zero_vec3f())
                            var fm: i32 = 0
                            while !(fm >= udeg) {
                                let fm_idx64: i64 = (ustart + fm) as i64
                                let fm_nv: i32 = mem.load_i32(wnext + fm_idx64 as usize * 4)
                                let fm_pv: i32 = mem.load_i32(wprev + fm_idx64 as usize * 4)
                                let fm_p1: rec.Vec3f = codec.read_vec3f(verts + fm_nv as i64 as usize * layout.VEC3F_SIZE)
                                let fm_p2: rec.Vec3f = codec.read_vec3f(verts + fm_pv as i64 as usize * layout.VEC3F_SIZE)
                                let fe1: rec.Vec3f = linalg_shims.vec3_sub(fm_p1, pu_v)
                                let fe2: rec.Vec3f = linalg_shims.vec3_sub(fm_p2, pu_v)
                                let fn_tri: rec.Vec3f = linalg_shims.vec3_cross(fe1, fe2)
                                let fb_old: rec.Vec3f = codec.read_vec3f(fb_acc)
                                let fb_new: rec.Vec3f = linalg_shims.vec3_add(fb_old, fn_tri)
                                codec.write_vec3f(fb_acc, fb_new)
                                let fm1: i32 = fm + 1
                                fm = fm1
                            }
                            let fb_fin: rec.Vec3f = codec.read_vec3f(fb_acc)
                            let fb_l2: f32 = linalg_shims.vec3_len_sq(fb_fin)
                            if fb_l2 > 0.0 as f32 {
                                let fb_unit: rec.Vec3f = linalg_shims.vec3_normalize(fb_fin)
                                codec.write_vec3f(out_up, fb_unit)
                            } else {
                                visit_store_zero = true
                            }
                        }
                    }
                    if visit_store_zero {
                        codec.write_vec3f(out_up, if positions { pu_v } else { rec.zero_vec3f() })
                    }
                    let u1: i32 = u + 1
                    u = u1
                }
                if valid && stride > 1 {
                    let count = loop_edges(verts, nv, idx, ni, stride, out_n, cap, wnext)
                    mem.store_i32(next_nv, count)
                    valid = count != 0
                }
                ffi.lml_free(deg)
                ffi.lml_free(off)
                ffi.lml_free(cur)
                ffi.lml_free(wnext)
                ffi.lml_free(wprev)
                ffi.lml_free(ring)
                if !valid {
                    ffi.lml_free(out_n)
                    return 0
                }
                return out_n
            }
        }
    }
    ffi.lml_free(out_n)
    ffi.lml_free(deg)
    ffi.lml_free(off)
    ffi.lml_free(cur)
    ffi.lml_free(wnext)
    ffi.lml_free(wprev)
    return 0
}

fn disp_mix64(k: i64) -> i64 {
    let h2: i64 = (k ^ (k as u64 >> 30 as u64) as i64) * -4658895280553007687
    let h5: i64 = (h2 ^ (h2 as u64 >> 27 as u64) as i64) * -7723592293110705685
    return h5 ^ (h5 as u64 >> 31 as u64) as i64
}

fn disp_next_pow2(n: i64) -> i64 {
    var c: i64 = 64
    loop {
        let ok_value: bool = c as u64 >= n as u64
        if ok_value || (c as u64 >= 1073741824 as u64) {
            break
        }
        let c2: i64 = c << 1
        c = c2
    }
    return c
}

fn disp_ht_rehash(st: usize) -> i32 {
    let hp_p: usize = st + layout.DISP_STATE_HT_SLOTS
    let cp_p: usize = st + layout.DISP_STATE_HT_CAP
    let oom_p: usize = st + layout.DISP_STATE_OOM_FLAG
    let old_ht: usize = mem.load_usize(hp_p)
    let old_cap: i64 = mem.load_i64(cp_p)
    if !(old_cap as u64 >= 1073741824 as u64) {
        let new_cap: i64 = old_cap << 1
        let new_ht: usize = ffi.lml_alloc_zero(new_cap << 4)
        if new_ht != 0 {
            let new_mask: i64 = new_cap - 1
            var s: i64 = 0
            while !(s as u64 >= old_cap as u64) {
                let osp: usize = old_ht + s as usize * layout.DISP_EDGE_SLOT_SIZE
                let ov: i32 = mem.load_i32(osp + layout.DISP_EDGE_SLOT_VALUE)
                if ov != 0 {
                    let ok_value: i64 = mem.load_i64(osp + layout.DISP_EDGE_SLOT_KEY)
                    let h: i64 = disp_mix64(ok_value)
                    let sl0: i64 = h & new_mask
                    var sl: i64 = sl0
                    var nsp: usize = 0
                    var nvp: usize = 0
                    loop {
                        nsp = new_ht + sl as usize * layout.DISP_EDGE_SLOT_SIZE
                        nvp = nsp + layout.DISP_EDGE_SLOT_VALUE
                        let nv_e: i32 = mem.load_i32(nvp)
                        if nv_e == 0 {
                            break
                        }
                        let sl_n: i64 = (sl + 1) & new_mask
                        sl = sl_n
                    }
                    mem.store_i64(nsp + layout.DISP_EDGE_SLOT_KEY, ok_value)
                    mem.store_i32(nvp, ov)
                }
                let s1: i64 = s + 1
                s = s1
            }
            ffi.lml_free(old_ht)
            mem.store_usize(hp_p, new_ht)
            mem.store_i64(cp_p, new_cap)
            return 1
        }
    }
    mem.store_i32(oom_p, 1)
    return 0
}

fn disp_grow_verts(st: usize) -> i32 {
    let Pp: usize = st + layout.DISP_STATE_P
    let Np: usize = st + layout.DISP_STATE_N
    let Up: usize = st + layout.DISP_STATE_UV
    let cp: usize = st + layout.DISP_STATE_VCAP
    let oom_p: usize = st + layout.DISP_STATE_OOM_FLAG
    let cap: i32 = mem.load_i32(cp)
    if !(cap >= 1073741824) {
        let is_sm: bool = cap < 16
        let is_hi: bool = cap > 536870912
        let ncap: i32 = if is_hi { 1073741824 } else { if is_sm { 32 } else { cap << 1 } }
        let nc64: i64 = ncap as u32 as i64
        let pbytes: i64 = nc64 * layout.VEC3F_SIZE as i64
        let ubytes: i64 = nc64 * layout.VEC2F_SIZE as i64
        let oldP: usize = mem.load_usize(Pp)
        let newP: usize = ffi.lml_realloc(oldP, pbytes)
        if newP != 0 {
            mem.store_usize(Pp, newP)
            let oldN: usize = mem.load_usize(Np)
            let newN: usize = ffi.lml_realloc(oldN, pbytes)
            if newN != 0 {
                mem.store_usize(Np, newN)
                let oldU: usize = mem.load_usize(Up)
                let newU: usize = ffi.lml_realloc(oldU, ubytes)
                if newU != 0 {
                    mem.store_usize(Up, newU)
                    mem.store_i32(cp, ncap)
                    return 1
                }
            }
        }
    }
    mem.store_i32(oom_p, 1)
    return 0
}

fn disp_grow_tris(st: usize) -> i32 {
    let Ip: usize = st + layout.DISP_STATE_I
    let cp: usize = st + layout.DISP_STATE_TCAP
    let oom_p: usize = st + layout.DISP_STATE_OOM_FLAG
    let cap: i32 = mem.load_i32(cp)
    if !(cap >= 715827882) {
        let is_sm: bool = cap < 16
        let is_hi: bool = cap > 357913941
        let ncap: i32 = if is_hi { 715827882 } else { if is_sm { 32 } else { cap << 1 } }
        let ibytes: i64 = ncap as u32 as i64 * 12
        let oldI: usize = mem.load_usize(Ip)
        let newI: usize = ffi.lml_realloc(oldI, ibytes)
        if newI != 0 {
            mem.store_usize(Ip, newI)
            mem.store_i32(cp, ncap)
            return 1
        }
    }
    mem.store_i32(oom_p, 1)
    return 0
}

fn bfs_reserve_verts(st: usize, need: i64) -> i32 {
    let Pp: usize = st + layout.DISP_STATE_P
    let Np: usize = st + layout.DISP_STATE_N
    let Up: usize = st + layout.DISP_STATE_UV
    let cp: usize = st + layout.DISP_STATE_VCAP
    let oom_p: usize = st + layout.DISP_STATE_OOM_FLAG
    let cap32: i32 = mem.load_i32(cp)
    let cap64: i64 = cap32 as u32 as i64
    let enough: bool = need as u64 <= cap64 as u64
    if enough {
        return 1
    }
    if !(need as u64 > 1073741824 as u64) {
        let c_init: i64 = if enough { cap64 } else { cap64 }
        let c0: i64 = if c_init as u64 < 64 as u64 { 64 } else { c_init }
        var nc: i64 = c0
        loop {
            let ok_sz: bool = nc as u64 >= need as u64
            if ok_sz || (nc as u64 >= 1073741824 as u64) {
                break
            }
            let nc2_r: i64 = nc << 1
            let nc2: i64 = if nc2_r as u64 > 1073741824 as u64 { 1073741824 } else { nc2_r }
            nc = nc2
        }
        let pbytes: i64 = nc * layout.VEC3F_SIZE as i64
        let ubytes: i64 = nc * layout.VEC2F_SIZE as i64
        let oldP: usize = mem.load_usize(Pp)
        let newP: usize = ffi.lml_realloc(oldP, pbytes)
        if newP != 0 {
            mem.store_usize(Pp, newP)
            let oldN: usize = mem.load_usize(Np)
            let newN: usize = ffi.lml_realloc(oldN, pbytes)
            if newN != 0 {
                mem.store_usize(Np, newN)
                let oldU: usize = mem.load_usize(Up)
                let newU: usize = ffi.lml_realloc(oldU, ubytes)
                if newU != 0 {
                    mem.store_usize(Up, newU)
                    mem.store_i32(cp, nc as i32)
                    return 1
                }
            }
        }
    }
    mem.store_i32(oom_p, 1)
    return 0
}

fn bfs_reserve_tris(st: usize, need: i64) -> i32 {
    let Ip: usize = st + layout.DISP_STATE_I
    let cp: usize = st + layout.DISP_STATE_TCAP
    let oom_p: usize = st + layout.DISP_STATE_OOM_FLAG
    let cap32: i32 = mem.load_i32(cp)
    let cap64: i64 = cap32 as u32 as i64
    if need as u64 <= cap64 as u64 {
        return 1
    }
    if !(need as u64 > 715827882 as u64) {
        let c0: i64 = if cap64 as u64 < 64 as u64 { 64 } else { cap64 }
        var nc: i64 = c0
        loop {
            let ok_sz: bool = nc as u64 >= need as u64
            if ok_sz || (nc as u64 >= 715827882 as u64) {
                break
            }
            let nc2_r: i64 = nc << 1
            let nc2: i64 = if nc2_r as u64 > 715827882 as u64 { 715827882 } else { nc2_r }
            nc = nc2
        }
        let ibytes: i64 = nc * 12
        let oldI: usize = mem.load_usize(Ip)
        let newI: usize = ffi.lml_realloc(oldI, ibytes)
        if newI != 0 {
            mem.store_usize(Ip, newI)
            mem.store_i32(cp, nc as i32)
            return 1
        }
    }
    mem.store_i32(oom_p, 1)
    return 0
}

fn bfs_rehash_worker(s: i64, e: i64, tid: i32, raw: usize) {
    let old_ht: usize = mem.load_usize(raw + layout.BFS_REHASH_CTX_OLD_HASH)
    let new_ht: usize = mem.load_usize(raw + layout.BFS_REHASH_CTX_NEW_HASH)
    let nmask: i64 = mem.load_i64(raw + layout.BFS_REHASH_CTX_NEW_MASK)
    var i: i64 = s
    while !(i >= e) {
        let osp: usize = old_ht + i as usize * layout.DISP_EDGE_SLOT_SIZE
        let ok_value: i64 = mem.load_i64(osp + layout.DISP_EDGE_SLOT_KEY)
        if ok_value != 0 {
            let ov: i32 = mem.load_i32(osp + layout.DISP_EDGE_SLOT_VALUE)
            let h: i64 = disp_mix64(ok_value)
            let sl0: i64 = h & nmask
            var sl: i64 = sl0
            var nsp: usize = 0
            loop {
                nsp = new_ht + sl as usize * layout.DISP_EDGE_SLOT_SIZE
                let nkp: usize = nsp + layout.DISP_EDGE_SLOT_KEY
                let cur: i64 = mem.atomic_load_i64(nkp)
                if cur == 0 {
                    let cx: rec.I64FlagResult = vec.exchange_i64(nkp, 0, ok_value)
                    if cx.flag {
                        break
                    }
                }
                let sl_n: i64 = (sl + 1) & nmask
                sl = sl_n
            }
            mem.store_i32(nsp + layout.DISP_EDGE_SLOT_VALUE, ov)
        }
        let i1: i64 = i + 1
        i = i1
    }
}

fn bfs_emap_ensure_cap(st: usize, extra: i64) -> i32 {
    let rctx: usize = mem.stack(layout.BFS_REHASH_CTX_SIZE, 8)
    let hp_p: usize = st + layout.DISP_STATE_HT_SLOTS
    let cp_p: usize = st + layout.DISP_STATE_HT_CAP
    let oom_p: usize = st + layout.DISP_STATE_OOM_FLAG
    let old_cap: i64 = mem.load_i64(cp_p)
    let cnt: i64 = mem.load_i64(st + layout.DISP_STATE_HT_CNT)
    let lhs: i64 = ((cnt + extra) + 1) * 10
    var nc: i64 = old_cap
    var exit_sz_loop: i32 = 0
    loop {
        if lhs as u64 < (nc * 7) as u64 {
            exit_sz_loop = 0
            break
        }
        if nc as u64 >= 1073741824 as u64 {
            exit_sz_loop = 1
            break
        }
        let nc2: i64 = nc << 1
        nc = nc2
    }
    if exit_sz_loop == 0 {
        if nc == old_cap {
            return 1
        }
        let new_ht: usize = ffi.lml_alloc_zero(nc << 4)
        if new_ht != 0 {
            let old_ht: usize = mem.load_usize(hp_p)
            let nmask: i64 = nc - 1
            mem.store_usize(rctx + layout.BFS_REHASH_CTX_OLD_HASH, old_ht)
            mem.store_usize(rctx + layout.BFS_REHASH_CTX_NEW_HASH, new_ht)
            mem.store_i64(rctx + layout.BFS_REHASH_CTX_NEW_MASK, nmask)
            if old_cap as u64 >= 65536 as u64 {
                ffi.lml_parallel_for(0, old_cap, 16384, mem.function(bfs_rehash_worker), rctx)
            } else {
                bfs_rehash_worker(0, old_cap, 0, rctx)
            }
            ffi.lml_free(old_ht)
            mem.store_usize(hp_p, new_ht)
            mem.store_i64(cp_p, nc)
            return 1
        }
    }
    mem.store_i32(oom_p, 1)
    return 0
}

fn bfs_new_edge_push(vec_value: usize, e0: i32, e1: i32, slot_idx: i32) -> i32 {
    let dp: usize = vec_value + layout.BFS_NEW_EDGE_VEC_ENTRIES
    let lp: usize = vec_value + layout.BFS_NEW_EDGE_VEC_LENGTH
    let cp: usize = vec_value + layout.BFS_NEW_EDGE_VEC_CAPACITY
    let len_value: i64 = mem.load_i64(lp)
    let cap: i64 = mem.load_i64(cp)
    let need: bool = len_value as u64 >= cap as u64
    var data_value: usize = 0
    if need {
        let z: bool = cap == 0
        let nc: i64 = if z { 256 } else { cap << 1 }
        let nb: i64 = nc * 12
        let old_d: usize = mem.load_usize(dp)
        let new_d: usize = ffi.lml_realloc(old_d, nb)
        if new_d == 0 {
            return 0
        }
        mem.store_usize(dp, new_d)
        mem.store_i64(cp, nc)
        data_value = new_d
    } else {
        let old_d_fast: usize = mem.load_usize(dp)
        data_value = old_d_fast
    }
    let ep: usize = data_value + len_value as usize * layout.BFS_NEW_EDGE_SIZE
    mem.store_i32(ep + layout.BFS_NEW_EDGE_FIRST, e0)
    mem.store_i32(ep + layout.BFS_NEW_EDGE_SECOND, e1)
    mem.store_i32(ep + layout.BFS_NEW_EDGE_SLOT, slot_idx)
    mem.store_i64(lp, len_value + 1)
    return 1
}

// Step 1: Parallel classify triangles (done vs split + longest-edge selection, squared distance)
fn bfs_classify_worker(cs: i64, ce: i64, tid: i32, c: usize) {
    let ch_st: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_START)
    let cur_t: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CUR_TRIS)
    let pts: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_PTS)
    let flags = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLIT_FLAGS)
    let splits: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLITS)
    let ch_done: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_DONE)
    let ch_split: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_SPLIT)
    let ctm: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_RENDER_FROM_OBJECT)
    let fs_i: i32 = mem.load_i32(c + layout.BFS_LEVEL_CTX_FORCE_STOP)
    let force_stop: bool = fs_i != 0
    let max_dist: f32 = mem.load_f32(c + layout.BFS_LEVEL_CTX_MAX_DIST)
    var ch: i64 = cs
    while !(ch >= ce) {
        let ch1: i64 = ch + 1
        let s: i64 = mem.load_i64(ch_st + ch as usize * 8)
        let e: i64 = mem.load_i64(ch_st + ch1 as usize * 8)
        var nd_f: i64 = 0
        var ns_f: i64 = 0
        if force_stop {
            var fi: i64 = s
            while !(fi >= e) {
                let fsp: usize = splits + fi as usize * layout.BFS_SPLIT_TRI_SIZE + layout.BFS_SPLIT_TRI_FIRST
                mem.store_i32(fsp, -1)
                let fi1: i64 = fi + 1
                fi = fi1
            }
            let fnd: i64 = e - s
            nd_f = fnd
            ns_f = 0
        } else {
            var i: i64 = s
            var nd: i64 = 0
            var ns: i64 = 0
            loop {
                if i >= e {
                    nd_f = nd
                    ns_f = ns
                    break
                }
                let t3: i64 = i * 3
                let t3_1: i64 = t3 + 1
                let t3_2: i64 = t3 + 2
                let v0: i32 = mem.load_i32(cur_t + t3 as usize * 4)
                let v1: i32 = mem.load_i32(cur_t + t3_1 as usize * 4)
                let v2: i32 = mem.load_i32(cur_t + t3_2 as usize * 4)
                let pt0: rec.Vec3f = codec.read_vec3f(pts + v0 as u32 as i64 as usize * layout.VEC3F_SIZE)
                let pt1: rec.Vec3f = codec.read_vec3f(pts + v1 as u32 as i64 as usize * layout.VEC3F_SIZE)
                let pt2: rec.Vec3f = codec.read_vec3f(pts + v2 as u32 as i64 as usize * layout.VEC3F_SIZE)
                let edge_index: i32 = disp_split_index(ctm, pt0, pt1, pt2, max_dist)
                let ssp: usize = splits + i as usize * layout.BFS_SPLIT_TRI_SIZE
                var nd_n: i64 = 0
                var ns_n: i64 = 0
                if edge_index >= 0 {
                    let pick01: bool = edge_index == 0
                    let pick12: bool = edge_index == 1
                    let va0: i32 = if pick12 { v1 } else { v2 }
                    let vb0: i32 = if pick12 { v2 } else { v0 }
                    let vc0: i32 = if pick12 { v0 } else { v1 }
                    let a: i32 = if pick01 { v0 } else { va0 }
                    let b: i32 = if pick01 { v1 } else { vb0 }
                    let cv: i32 = if pick01 { v2 } else { vc0 }
                    mem.store_u8(flags + i as usize, 1)
                    mem.store_i32(ssp + layout.BFS_SPLIT_TRI_FIRST, a)
                    mem.store_i32(ssp + layout.BFS_SPLIT_TRI_SECOND, b)
                    mem.store_i32(ssp + layout.BFS_SPLIT_TRI_CORNER, cv)
                    let ns1: i64 = ns + 1
                    nd_n = nd
                    ns_n = ns1
                } else {
                    mem.store_i32(ssp + layout.BFS_SPLIT_TRI_FIRST, -1)
                    let nd1: i64 = nd + 1
                    nd_n = nd1
                    ns_n = ns
                }
                let i1: i64 = i + 1
                i = i1
                nd = nd_n
                ns = ns_n
            }
        }
        mem.store_i64(ch_done + ch as usize * 8, nd_f)
        mem.store_i64(ch_split + ch as usize * 8, ns_f)
        ch = ch1
    }
}

// Step 2: Parallel emit finished leaf triangles into out_tris
fn bfs_emit_done_worker(cs: i64, ce: i64, tid: i32, c: usize) {
    let ch_st: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_START)
    let cur_t: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CUR_TRIS)
    let splits: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLITS)
    let ch_done: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_DONE)
    let out_t: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_OUT_TRIS)
    let done_off: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_DONE_OFF)
    var ch: i64 = cs
    while !(ch >= ce) {
        let cd: i64 = mem.load_i64(ch_done + ch as usize * 8)
        if cd != 0 {
            let chp1: i64 = ch + 1
            let s: i64 = mem.load_i64(ch_st + ch as usize * 8)
            let e: i64 = mem.load_i64(ch_st + chp1 as usize * 8)
            let doff: i64 = mem.load_i64(done_off + ch as usize * 8)
            let dst0: i64 = doff * 3
            var i: i64 = s
            var dst: i64 = dst0
            while !(i >= e) {
                let e0p: usize = splits + i as usize * layout.BFS_SPLIT_TRI_SIZE + layout.BFS_SPLIT_TRI_FIRST
                let e0: i32 = mem.load_i32(e0p)
                var dst_n: i64 = 0
                if e0 < 0 {
                    let t3: i64 = i * 3
                    let t3_1: i64 = t3 + 1
                    let t3_2: i64 = t3 + 2
                    let v0: i32 = mem.load_i32(cur_t + t3 as usize * 4)
                    let v1: i32 = mem.load_i32(cur_t + t3_1 as usize * 4)
                    let v2: i32 = mem.load_i32(cur_t + t3_2 as usize * 4)
                    let d1: i64 = dst + 1
                    let d2: i64 = dst + 2
                    mem.store_i32(out_t + dst as usize * 4, v0)
                    mem.store_i32(out_t + d1 as usize * 4, v1)
                    mem.store_i32(out_t + d2 as usize * 4, v2)
                    let dst3: i64 = dst + 3
                    dst_n = dst3
                } else {
                    dst_n = dst
                }
                let i1: i64 = i + 1
                i = i1
                dst = dst_n
            }
        }
        let ch1: i64 = ch + 1
        ch = ch1
    }
}

// Step 3a: Lock-free parallel edge claim in demand-zeroed DispEdgeSlot hash table
fn bfs_claim_worker(cs: i64, ce: i64, tid: i32, c: usize) {
    let oom_p: usize = c + layout.BFS_LEVEL_CTX_OOM_FLAG
    let ch_st: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_START)
    let splits: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLITS)
    let ch_split: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_SPLIT)
    let ht: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_HT)
    let mask: i64 = mem.load_i64(c + layout.BFS_LEVEL_CTX_HT_MASK)
    let split_slots: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLIT_SLOTS)
    let ch_new_arr: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_NEW_EDGES)
    var ch: i64 = cs
    var exit_ch_loop: i32 = 0
    loop {
        if ch >= ce {
            exit_ch_loop = 0
            break
        }
        let cs_v: i64 = mem.load_i64(ch_split + ch as usize * 8)
        if cs_v != 0 {
            let chp1: i64 = ch + 1
            let s: i64 = mem.load_i64(ch_st + ch as usize * 8)
            let e: i64 = mem.load_i64(ch_st + chp1 as usize * 8)
            let local_vec: usize = ch_new_arr + ch as usize * layout.BFS_NEW_EDGE_VEC_SIZE
            var i: i64 = s
            var exit_tri_loop: i32 = 0
            loop {
                if i >= e {
                    exit_tri_loop = 0
                    break
                }
                let ssp: usize = splits + i as usize * layout.BFS_SPLIT_TRI_SIZE
                let e0: i32 = mem.load_i32(ssp + layout.BFS_SPLIT_TRI_FIRST)
                if !(e0 < 0) {
                    let e1: i32 = mem.load_i32(ssp + layout.BFS_SPLIT_TRI_SECOND)
                    let sw: bool = e0 > e1
                    let v0: i32 = if sw { e1 } else { e0 }
                    let v1: i32 = if sw { e0 } else { e1 }
                    let key: i64 = (v0 as u32 as i64 << 32) | v1 as u32 as i64
                    let h: i64 = disp_mix64(key)
                    let sl0: i64 = h & mask
                    var sl: i64 = sl0
                    var exit_probe: i32 = 0
                    loop {
                        let kp: usize = ht + sl as usize * layout.DISP_EDGE_SLOT_SIZE + layout.DISP_EDGE_SLOT_KEY
                        let cur: i64 = mem.atomic_load_i64(kp)
                        if cur == key {
                            exit_probe = 0
                            break
                        }
                        if cur == 0 {
                            let cx: rec.I64FlagResult = vec.exchange_i64(kp, 0, key)
                            let cx_old: i64 = cx.value
                            if cx.flag {
                                exit_probe = 1
                                break
                            }
                            if cx_old == key {
                                exit_probe = 0
                                break
                            }
                        }
                        let sl_n: i64 = (sl + 1) & mask
                        sl = sl_n
                    }
                    var sl32: i32 = 0
                    if exit_probe == 0 {
                        let sl32_e: i32 = sl as i32
                        sl32 = sl32_e
                    } else {
                        let sl32_n: i32 = sl as i32
                        let pok: i32 = bfs_new_edge_push(local_vec, v0, v1, sl32_n)
                        if pok == 0 {
                            exit_tri_loop = 1
                            break
                        }
                        sl32 = sl32_n
                    }
                    mem.store_i32(split_slots + i as usize * 4, sl32)
                }
                let i1: i64 = i + 1
                i = i1
            }
            if exit_tri_loop != 0 {
                exit_ch_loop = 1
                break
            }
        }
        let ch1: i64 = ch + 1
        ch = ch1
    }
    if exit_ch_loop == 0 {
        return
    }
    mem.atomic_store_i32(oom_p, 1)
}

// Step 3b: Parallel midpoint P/N/UV interpolation & writing vmid into claimed hash slots
fn bfs_midpoint_worker(cs: i64, ce: i64, tid: i32, c: usize) {
    let ht: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_HT)
    let ch_new_arr: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_NEW_EDGES)
    let P: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_P_DATA)
    let N: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_N_DATA)
    let UV: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_UV_DATA)
    let base_v: i64 = mem.load_i64(c + layout.BFS_LEVEL_CTX_BASE_VERT)
    let nv_off: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_NEW_VERT_OFF)
    var ch: i64 = cs
    while !(ch >= ce) {
        let vec_value: usize = ch_new_arr + ch as usize * layout.BFS_NEW_EDGE_VEC_SIZE
        let data_value: usize = mem.load_usize(vec_value + layout.BFS_NEW_EDGE_VEC_ENTRIES)
        let len_value: i64 = mem.load_i64(vec_value + layout.BFS_NEW_EDGE_VEC_LENGTH)
        if len_value > 0 {
            let nvo: i64 = mem.load_i64(nv_off + ch as usize * 8)
            let vbase: i64 = base_v + nvo
            var k: i64 = 0
            while !(k >= len_value) {
                let vmid64: i64 = vbase + k
                let nep: usize = data_value + k as usize * layout.BFS_NEW_EDGE_SIZE
                let e0: i32 = mem.load_i32(nep + layout.BFS_NEW_EDGE_FIRST)
                let e1: i32 = mem.load_i32(nep + layout.BFS_NEW_EDGE_SECOND)
                let sl32: i32 = mem.load_i32(nep + layout.BFS_NEW_EDGE_SLOT)
                let hvp: usize = ht + sl32 as u32 as i64 as usize * layout.DISP_EDGE_SLOT_SIZE + layout.DISP_EDGE_SLOT_VALUE
                mem.store_i32(hvp, vmid64 as i32)
                let e0_64: i64 = e0 as u32 as i64
                let e1_64: i64 = e1 as u32 as i64
                let p0: rec.Vec3f = codec.read_vec3f(P + e0_64 as usize * layout.VEC3F_SIZE)
                let p1: rec.Vec3f = codec.read_vec3f(P + e1_64 as usize * layout.VEC3F_SIZE)
                let spx: f32 = p0.x + p1.x
                let spy: f32 = p0.y + p1.y
                let spz: f32 = p0.z + p1.z
                let mpx: f32 = spx * 0.5 as f32
                let mpy: f32 = spy * 0.5 as f32
                let mpz: f32 = spz * 0.5 as f32
                let mp0: rec.Vec3f = rec.Vec3f { x: mpx, y: 0.0, z: 0.0 }
                let mp1: rec.Vec3f = vec.with_vec3f_1(mp0, mpy)
                let mp2: rec.Vec3f = vec.with_vec3f_2(mp1, mpz)
                codec.write_vec3f(P + vmid64 as usize * layout.VEC3F_SIZE, mp2)
                let n0: rec.Vec3f = codec.read_vec3f(N + e0_64 as usize * layout.VEC3F_SIZE)
                let n1: rec.Vec3f = codec.read_vec3f(N + e1_64 as usize * layout.VEC3F_SIZE)
                let snx: f32 = n0.x + n1.x
                let sny: f32 = n0.y + n1.y
                let snz: f32 = n0.z + n1.z
                let nlx2: f32 = snx * snx
                let nlxy: f32 = nlx2 + (sny * sny)
                let nl2: f32 = nlxy + (snz * snz)
                var fnx: f32 = 0.0
                var fny: f32 = 0.0
                var fnz: f32 = 0.0
                if nl2 > 0.0 as f32 {
                    let disp_nl: f32 = ffi.sqrt_f32(nl2)
                    let unx: f32 = snx / disp_nl
                    let uny: f32 = sny / disp_nl
                    let unz: f32 = snz / disp_nl
                    fnx = unx
                    fny = uny
                    fnz = unz
                } else {
                    fnx = snx
                    fny = sny
                    fnz = snz
                }
                let mn0: rec.Vec3f = rec.Vec3f { x: fnx, y: 0.0, z: 0.0 }
                let mn1: rec.Vec3f = vec.with_vec3f_1(mn0, fny)
                let mn2: rec.Vec3f = vec.with_vec3f_2(mn1, fnz)
                codec.write_vec3f(N + vmid64 as usize * layout.VEC3F_SIZE, mn2)
                let u0: rec.Vec2f = codec.read_vec2f(UV + e0_64 as usize * layout.VEC2F_SIZE)
                let u1: rec.Vec2f = codec.read_vec2f(UV + e1_64 as usize * layout.VEC2F_SIZE)
                let sux: f32 = u0.x + u1.x
                let suy: f32 = u0.y + u1.y
                let mux: f32 = sux * 0.5 as f32
                let muy: f32 = suy * 0.5 as f32
                let mu0: rec.Vec2f = rec.Vec2f { x: mux, y: 0.0 }
                let mu1: rec.Vec2f = vec.with_vec2f_1(mu0, muy)
                codec.write_vec2f(UV + vmid64 as usize * layout.VEC2F_SIZE, mu1)
                let k1: i64 = k + 1
                k = k1
            }
        }
        let ch1: i64 = ch + 1
        ch = ch1
    }
}

// Step 4: Parallel emit child triangles (e0, vmid, e2) and (vmid, e1, e2) into next_tris
fn bfs_emit_children_worker(cs: i64, ce: i64, tid: i32, c: usize) {
    let ch_st: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_START)
    let splits: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLITS)
    let ch_split: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_CHUNK_SPLIT)
    let ht: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_HT)
    let split_slots: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLIT_SLOTS)
    let next_t: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_NEXT_TRIS)
    let split_off: usize = mem.load_usize(c + layout.BFS_LEVEL_CTX_SPLIT_OFF)
    var ch: i64 = cs
    while !(ch >= ce) {
        let cs_v: i64 = mem.load_i64(ch_split + ch as usize * 8)
        if cs_v != 0 {
            let chp1: i64 = ch + 1
            let s: i64 = mem.load_i64(ch_st + ch as usize * 8)
            let e: i64 = mem.load_i64(ch_st + chp1 as usize * 8)
            let soff: i64 = mem.load_i64(split_off + ch as usize * 8)
            let dst0: i64 = soff * 6
            var i: i64 = s
            var dst: i64 = dst0
            while !(i >= e) {
                let ssp: usize = splits + i as usize * layout.BFS_SPLIT_TRI_SIZE
                let e0: i32 = mem.load_i32(ssp + layout.BFS_SPLIT_TRI_FIRST)
                var dst_n: i64 = 0
                if e0 < 0 {
                    dst_n = dst
                } else {
                    let e1: i32 = mem.load_i32(ssp + layout.BFS_SPLIT_TRI_SECOND)
                    let e2: i32 = mem.load_i32(ssp + layout.BFS_SPLIT_TRI_CORNER)
                    let sl32: i32 = mem.load_i32(split_slots + i as usize * 4)
                    let hvp: usize = ht + sl32 as u32 as i64 as usize * layout.DISP_EDGE_SLOT_SIZE + layout.DISP_EDGE_SLOT_VALUE
                    let vmid: i32 = mem.load_i32(hvp)
                    let d1: i64 = dst + 1
                    let d2: i64 = dst + 2
                    let d3: i64 = dst + 3
                    let d4: i64 = dst + 4
                    let d5: i64 = dst + 5
                    mem.store_i32(next_t + dst as usize * 4, e0)
                    mem.store_i32(next_t + d1 as usize * 4, vmid)
                    mem.store_i32(next_t + d2 as usize * 4, e2)
                    mem.store_i32(next_t + d3 as usize * 4, vmid)
                    mem.store_i32(next_t + d4 as usize * 4, e1)
                    mem.store_i32(next_t + d5 as usize * 4, e2)
                    let dst6: i64 = dst + 6
                    dst_n = dst6
                }
                let i1: i64 = i + 1
                i = i1
                dst = dst_n
            }
        }
        let ch1: i64 = ch + 1
        ch = ch1
    }
}

// Each level retains recursive order. Interleave leaves from different
// levels before summing adjacent normals. Both paths stop at depth 32.
fn disp_emit_leaves(level: usize, src: usize, dst: usize, out: usize) -> usize {
    let flags = mem.load_usize(level + layout.DISP_ORDER_SPLIT)
    let node = mem.load_usize(level + layout.DISP_ORDER_NEXT_NODE)
    mem.store_usize(level + layout.DISP_ORDER_NEXT_NODE, node + 1)
    if mem.load_u8(flags + node) != 0 {
        let child = level + layout.DISP_ORDER_SIZE
        let left = disp_emit_leaves(child, src, dst, out)
        return disp_emit_leaves(child, src, dst, left)
    }
    let face = mem.load_usize(level + layout.DISP_ORDER_NEXT_FACE)
    mem.store_usize(level + layout.DISP_ORDER_NEXT_FACE, face + 1)
    mem.copy(dst + out * 12, src + face * 12, 12)
    return out + 1
}

fn disp_free_order(levels: usize, ends: usize) {
    ffi.lml_free(ends)
    var i: usize = 0
    while i < 33 {
        let flags = mem.load_usize(levels + i * layout.DISP_ORDER_SIZE + layout.DISP_ORDER_SPLIT)
        if flags == 0 {
            break
        }
        ffi.lml_free(flags)
        i += 1
    }
}

// After the vertex triples, store the original face ID of each child.
// DFS records root endpoints while splitting. BFS computes them on replay.
fn disp_finish_order(mesh: usize, levels: usize, ends: usize, src: usize, nt: i32) -> usize {
    let bfs = mem.load_usize(levels + layout.DISP_ORDER_SPLIT) != 0
    let mapped = ends != 0
    if nt <= 0 {
        return src
    }
    if !mapped {
        var mixed = false
        var i: usize = 0
        while i < 33 {
            if mem.load_usize(levels + i * layout.DISP_ORDER_SIZE + layout.DISP_ORDER_NEXT_FACE) != 0 {
                mixed = true
                break
            }
            i += 1
        }
        if !mixed {
            return src
        }
    }
    let stride: i64 = if mapped { 16 } else { 12 }
    let ordered = ffi.lml_alloc(nt as i64 * stride)
    if ordered == 0 {
        return 0
    }
    let nv = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS) as u32
    let roots = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
    let indices = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let ids = ordered + nt as usize * 12
    if !bfs {
        mem.copy(ordered, src, nt as usize * 12)
    }
    var root: i32 = 0
    var first: usize = 0
    while root < roots {
        var stop = first
        if bfs {
            let tri = indices + root as usize * 12
            if mem.load_i32(tri) as u32 < nv && mem.load_i32(tri + 4) as u32 < nv && mem.load_i32(tri + 8) as u32 < nv {
                stop = disp_emit_leaves(levels, src, ordered, first)
            }
        } else {
            stop = mem.load_i32(ends + root as usize * 4) as usize
        }
        if mapped && first < stop {
            let id = tri_face_index(mesh, root)
            var j = first
            while j < stop {
                mem.store_i32(ids + j * 4, id)
                j += 1
            }
        }
        first = stop
        root += 1
    }
    ffi.lml_free(src)
    return ordered
}

// Level-synchronous parallel BFS refinement operating directly on DispState.
// Preserves old_I untouched for OOM rollback; frees all BFS scratch buffers before returning.
// Returns 1 on success (st->nt, st->I, st->nv, st->P/N/UV updated), 0 on OOM.
fn disp_refine_bfs(st: usize, levels: usize, old_I: usize, orig_nv: i32, orig_nt: i32, ctm: usize, max_dist: f32) -> i32 {
    let lctx: usize = mem.stack(layout.BFS_LEVEL_CTX_SIZE, 8)
    let chunk_start: usize = mem.stack(2056, 16)
    let chunk_done: usize = mem.stack(2048, 16)
    let chunk_split: usize = mem.stack(2048, 16)
    let done_off: usize = mem.stack(2048, 16)
    let split_off: usize = mem.stack(2048, 16)
    let new_vert_off: usize = mem.stack(2048, 16)
    let chunk_new_edges: usize = mem.stack(6144, 16)
    let nthreads: i32 = ffi.lml_parallel_num_threads()
    let nt64_0: i64 = orig_nt as i64
    let cur_t0: usize = ffi.lml_alloc(nt64_0 * 12)
    if cur_t0 == 0 {
        return 0
    }
    var si: i64 = 0
    var sv_cnt: i64 = 0
    while !(si >= nt64_0) {
        let s3: i64 = si * 3
        let s3_1: i64 = s3 + 1
        let s3_2: i64 = s3 + 2
        let v0_s: i32 = mem.load_i32(old_I + s3 as usize * 4)
        let v1_s: i32 = mem.load_i32(old_I + s3_1 as usize * 4)
        let v2_s: i32 = mem.load_i32(old_I + s3_2 as usize * 4)
        let ok0: bool = v0_s as u32 < orig_nv as u32
        let ok1: bool = v1_s as u32 < orig_nv as u32
        let ok2: bool = v2_s as u32 < orig_nv as u32
        var sv_cnt_n: i64 = 0
        if (ok0 && ok1) && ok2 {
            let d3: i64 = sv_cnt * 3
            let d3_1: i64 = d3 + 1
            let d3_2: i64 = d3 + 2
            mem.store_i32(cur_t0 + d3 as usize * 4, v0_s)
            mem.store_i32(cur_t0 + d3_1 as usize * 4, v1_s)
            mem.store_i32(cur_t0 + d3_2 as usize * 4, v2_s)
            let sv_cnt1: i64 = sv_cnt + 1
            sv_cnt_n = sv_cnt1
        } else {
            sv_cnt_n = sv_cnt
        }
        let si1: i64 = si + 1
        si = si1
        sv_cnt = sv_cnt_n
    }
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_CHUNK_START, chunk_start)
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_CHUNK_DONE, chunk_done)
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_CHUNK_SPLIT, chunk_split)
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_RENDER_FROM_OBJECT, ctm)
    mem.store_f32(lctx + layout.BFS_LEVEL_CTX_MAX_DIST, max_dist)
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_DONE_OFF, done_off)
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_CHUNK_NEW_EDGES, chunk_new_edges)
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_NEW_VERT_OFF, new_vert_off)
    mem.store_usize(lctx + layout.BFS_LEVEL_CTX_SPLIT_OFF, split_off)
    let sf0: usize = st + layout.DISP_STATE_P
    let sf1: usize = st + layout.DISP_STATE_N
    let sf2: usize = st + layout.DISP_STATE_UV
    let sf3: usize = st + layout.DISP_STATE_NV
    let sf5: usize = st + layout.DISP_STATE_I
    let sf6: usize = st + layout.DISP_STATE_NT
    let sf8: usize = st + layout.DISP_STATE_HT_SLOTS
    let sf9: usize = st + layout.DISP_STATE_HT_CAP
    let sf10: usize = st + layout.DISP_STATE_HT_CNT
    var level: i32 = 0
    var cur_t: usize = cur_t0
    var cur_n: i64 = sv_cnt
    var cur_cap: i64 = nt64_0
    var nxt_t: usize = 0
    var nxt_cap: i64 = 0
    var splits: usize = 0
    var splits_cap: i64 = 0
    var ss_buf: usize = 0
    var ss_cap: i64 = 0
    var exit_level_loop: i32 = 0
    var n_chunks: i64 = 0
    var splits_cur: usize = 0
    var ss_cur: usize = 0
    var sn_t: usize = 0
    loop {
        if !(cur_n > 0) {
            exit_level_loop = 0
            break
        }
        let flags = ffi.lml_alloc_zero(cur_n)
        if flags == 0 {
            exit_level_loop = 1
            break
        }
        let record = levels + level as usize * layout.DISP_ORDER_SIZE
        mem.store_usize(record + layout.DISP_ORDER_SPLIT, flags)
        mem.store_usize(record + layout.DISP_ORDER_NEXT_FACE, mem.load_i32(sf6) as usize)
        let fstop: bool = level >= 32
        if !(cur_n < 4096) {
            let nt4: i64 = (nthreads << 2) as i64
            let nc_sz: i64 = (cur_n as u64 >> 12 as u64) as i64
            let nc0_p: i64 = if nc_sz as u64 > nt4 as u64 { nc_sz } else { nt4 }
            let nc1_p: i64 = if nc0_p < 1 { 1 } else { nc0_p }
            n_chunks = if nc1_p > 256 { 256 } else { nc1_p }
            mem.fill(chunk_new_edges, 0, (n_chunks * 24) as usize)
            var csi: i64 = 0
            loop {
                let off_cs: i64 = ((cur_n * csi) as u64 / n_chunks as u64) as i64
                mem.store_i64(chunk_start + csi as usize * 8, off_cs)
                let csi1: i64 = csi + 1
                if !(csi1 <= n_chunks) {
                    break
                }
                csi = csi1
            }
            var splits_cap_cur: i64 = 0
            if cur_n as u64 <= splits_cap as u64 {
                splits_cur = splits
                splits_cap_cur = splits_cap
            } else {
                let sp_new: usize = ffi.lml_realloc(splits, cur_n * 12)
                if sp_new == 0 {
                    exit_level_loop = 1
                    break
                }
                splits_cur = sp_new
                splits_cap_cur = cur_n
            }
            let P_lvl: usize = mem.load_usize(sf0)
            mem.store_usize(lctx + layout.BFS_LEVEL_CTX_CUR_TRIS, cur_t)
            mem.store_usize(lctx + layout.BFS_LEVEL_CTX_PTS, P_lvl)
            mem.store_usize(lctx + layout.BFS_LEVEL_CTX_SPLIT_FLAGS, flags)
            mem.store_usize(lctx + layout.BFS_LEVEL_CTX_SPLITS, splits_cur)
            mem.store_i32(lctx + layout.BFS_LEVEL_CTX_FORCE_STOP, fstop as i32)
            ffi.lml_parallel_for(0, n_chunks, 1, mem.function(bfs_classify_worker), lctx)
            var p1i: i64 = 0
            var tot_done: i64 = 0
            var tot_split: i64 = 0
            var td_n: i64 = 0
            var ts_n: i64 = 0
            loop {
                mem.store_i64(done_off + p1i as usize * 8, tot_done)
                mem.store_i64(split_off + p1i as usize * 8, tot_split)
                let cd_v1: i64 = mem.load_i64(chunk_done + p1i as usize * 8)
                let cs_v1: i64 = mem.load_i64(chunk_split + p1i as usize * 8)
                td_n = tot_done + cd_v1
                ts_n = tot_split + cs_v1
                let p1i1: i64 = p1i + 1
                if !(p1i1 < n_chunks) {
                    break
                }
                p1i = p1i1
                tot_done = td_n
                tot_split = ts_n
            }
            if td_n as u64 > 0 as u64 {
                let nt_pre_p: i32 = mem.load_i32(sf6)
                let nt_pre_p64: i64 = nt_pre_p as u32 as i64
                let nt_after_p: i64 = nt_pre_p64 + td_n
                let rt_ok_p: i32 = bfs_reserve_tris(st, nt_after_p)
                if rt_ok_p == 0 {
                    exit_level_loop = 2
                    break
                }
                mem.store_i32(sf6, nt_after_p as i32)
                let out_I_p: usize = mem.load_usize(sf5)
                mem.store_usize(lctx + layout.BFS_LEVEL_CTX_OUT_TRIS, out_I_p + (nt_pre_p64 * 3) as usize * 4)
                ffi.lml_parallel_for(0, n_chunks, 1, mem.function(bfs_emit_done_worker), lctx)
            }
            if !(ts_n as u64 > 0 as u64) {
                exit_level_loop = 3
                break
            }
            let em_ok_p: i32 = bfs_emap_ensure_cap(st, ts_n)
            if em_ok_p == 0 {
                exit_level_loop = 2
                break
            }
            var ss_cap_cur: i64 = 0
            if cur_n as u64 <= ss_cap as u64 {
                ss_cur = ss_buf
                ss_cap_cur = ss_cap
            } else {
                let ss_new: usize = ffi.lml_realloc(ss_buf, cur_n << 2)
                if ss_new == 0 {
                    exit_level_loop = 2
                    break
                }
                ss_cur = ss_new
                ss_cap_cur = cur_n
            }
            let ht_p: usize = mem.load_usize(sf8)
            let htc_p: i64 = mem.load_i64(sf9)
            let ht_mask_p: i64 = htc_p - 1
            let lc15: usize = lctx + layout.BFS_LEVEL_CTX_OOM_FLAG
            mem.store_usize(lctx + layout.BFS_LEVEL_CTX_HT, ht_p)
            mem.store_i64(lctx + layout.BFS_LEVEL_CTX_HT_MASK, ht_mask_p)
            mem.store_usize(lctx + layout.BFS_LEVEL_CTX_SPLIT_SLOTS, ss_cur)
            mem.store_i32(lc15, 0)
            ffi.lml_parallel_for(0, n_chunks, 1, mem.function(bfs_claim_worker), lctx)
            let claim_oom: i32 = mem.load_i32(lc15)
            if claim_oom != 0 {
                exit_level_loop = 4
                break
            }
            var p2i: i64 = 0
            var tot_nv: i64 = 0
            var tnv_n: i64 = 0
            loop {
                mem.store_i64(new_vert_off + p2i as usize * 8, tot_nv)
                let cne_lp: usize = chunk_new_edges + p2i as usize * layout.BFS_NEW_EDGE_VEC_SIZE + layout.BFS_NEW_EDGE_VEC_LENGTH
                let cne_l: i64 = mem.load_i64(cne_lp)
                tnv_n = tot_nv + cne_l
                let p2i1: i64 = p2i + 1
                if !(p2i1 < n_chunks) {
                    break
                }
                p2i = p2i1
                tot_nv = tnv_n
            }
            let old_hcnt: i64 = mem.load_i64(sf10)
            mem.store_i64(sf10, old_hcnt + tnv_n)
            let base_v32: i32 = mem.load_i32(sf3)
            let base_v64: i64 = base_v32 as u32 as i64
            let need_v_p: i64 = base_v64 + tnv_n
            let rv_ok_p: i32 = bfs_reserve_verts(st, need_v_p)
            if rv_ok_p == 0 {
                exit_level_loop = 4
                break
            }
            mem.store_i32(sf3, need_v_p as i32)
            if tnv_n as u64 > 0 as u64 {
                let P_m: usize = mem.load_usize(sf0)
                let N_m: usize = mem.load_usize(sf1)
                let U_m: usize = mem.load_usize(sf2)
                mem.store_usize(lctx + layout.BFS_LEVEL_CTX_P_DATA, P_m)
                mem.store_usize(lctx + layout.BFS_LEVEL_CTX_N_DATA, N_m)
                mem.store_usize(lctx + layout.BFS_LEVEL_CTX_UV_DATA, U_m)
                mem.store_i64(lctx + layout.BFS_LEVEL_CTX_BASE_VERT, base_v64)
                ffi.lml_parallel_for(0, n_chunks, 1, mem.function(bfs_midpoint_worker), lctx)
            }
            var fci: i64 = 0
            loop {
                let fcdp: usize = chunk_new_edges + fci as usize * layout.BFS_NEW_EDGE_VEC_SIZE + layout.BFS_NEW_EDGE_VEC_ENTRIES
                let fcd: usize = mem.load_usize(fcdp)
                ffi.lml_free(fcd)
                let fci1: i64 = fci + 1
                if !(fci1 < n_chunks) {
                    break
                }
                fci = fci1
            }
            let nxt_n_par: i64 = ts_n << 1
            var nxt_t_par: usize = 0
            var nxt_cap_par: i64 = 0
            if nxt_n_par as u64 <= nxt_cap as u64 {
                nxt_t_par = nxt_t
                nxt_cap_par = nxt_cap
            } else {
                let pn_ptr: usize = ffi.lml_realloc(nxt_t, nxt_n_par * 12)
                if pn_ptr == 0 {
                    exit_level_loop = 5
                    break
                }
                nxt_t_par = pn_ptr
                nxt_cap_par = nxt_n_par
            }
            mem.store_usize(lctx + layout.BFS_LEVEL_CTX_NEXT_TRIS, nxt_t_par)
            ffi.lml_parallel_for(0, n_chunks, 1, mem.function(bfs_emit_children_worker), lctx)
            let level_par: i32 = level + 1
            level = level_par
            cur_n = nxt_n_par
            nxt_t = cur_t
            cur_t = nxt_t_par
            nxt_cap = cur_cap
            cur_cap = nxt_cap_par
            splits = splits_cur
            splits_cap = splits_cap_cur
            ss_buf = ss_cur
            ss_cap = ss_cap_cur
            continue
        }
        let ser_need_nxt: i64 = cur_n << 1
        var sn_c: i64 = 0
        if ser_need_nxt as u64 <= nxt_cap as u64 {
            sn_t = nxt_t
            sn_c = nxt_cap
        } else {
            let sn_cap0: i64 = nxt_cap << 1
            let sn_cap1: i64 = if sn_cap0 as u64 < ser_need_nxt as u64 { ser_need_nxt } else { sn_cap0 }
            let sn_cap: i64 = if sn_cap1 as u64 < 4096 as u64 { 4096 } else { sn_cap1 }
            let sn_ptr: usize = ffi.lml_realloc(nxt_t, sn_cap * 12)
            if sn_ptr == 0 {
                exit_level_loop = 1
                break
            }
            sn_t = sn_ptr
            sn_c = sn_cap
        }
        let nt_pre_s: i32 = mem.load_i32(sf6)
        let nt_pre_s64: i64 = nt_pre_s as u32 as i64
        let ro_ok: i32 = bfs_reserve_tris(st, nt_pre_s64 + cur_n)
        if ro_ok == 0 {
            exit_level_loop = 6
            break
        }
        let em_ok_s: i32 = bfs_emap_ensure_cap(st, cur_n)
        if em_ok_s == 0 {
            exit_level_loop = 6
            break
        }
        let nv_pre_s: i32 = mem.load_i32(sf3)
        let nv_pre_s64: i64 = nv_pre_s as u32 as i64
        let rv_ok_s: i32 = bfs_reserve_verts(st, nv_pre_s64 + cur_n)
        if rv_ok_s == 0 {
            exit_level_loop = 6
            break
        }
        let P_ser: usize = mem.load_usize(sf0)
        let N_ser: usize = mem.load_usize(sf1)
        let U_ser: usize = mem.load_usize(sf2)
        let I_ser: usize = mem.load_usize(sf5)
        let ht_ser: usize = mem.load_usize(sf8)
        let htc_ser: i64 = mem.load_i64(sf9)
        let hmask_ser: i64 = htc_ser - 1
        let hcnt_ser0: i64 = mem.load_i64(sf10)
        var ri: i64 = 0
        var nt_s: i64 = nt_pre_s64
        var nv_s: i64 = nv_pre_s64
        var hc_s: i64 = hcnt_ser0
        var nn_s: i64 = 0
        while !(ri >= cur_n) {
            var visit_ser_emit_leaf: bool = false
            let r3: i64 = ri * 3
            let r3_1: i64 = r3 + 1
            let r3_2: i64 = r3 + 2
            let sv0: i32 = mem.load_i32(cur_t + r3 as usize * 4)
            let sv1: i32 = mem.load_i32(cur_t + r3_1 as usize * 4)
            let sv2: i32 = mem.load_i32(cur_t + r3_2 as usize * 4)
            var nt_s_n: i64 = 0
            var nv_s_n: i64 = 0
            var hc_s_n: i64 = 0
            var nn_s_n: i64 = 0
            if fstop {
                visit_ser_emit_leaf = true
            } else {
                let spt0: rec.Vec3f = codec.read_vec3f(P_ser + sv0 as u32 as i64 as usize * layout.VEC3F_SIZE)
                let spt1: rec.Vec3f = codec.read_vec3f(P_ser + sv1 as u32 as i64 as usize * layout.VEC3F_SIZE)
                let spt2: rec.Vec3f = codec.read_vec3f(P_ser + sv2 as u32 as i64 as usize * layout.VEC3F_SIZE)
                let edge_index: i32 = disp_split_index(ctm, spt0, spt1, spt2, max_dist)
                if edge_index >= 0 {
                    let spick01: bool = edge_index == 0
                    let spick12: bool = edge_index == 1
                    let sva0: i32 = if spick12 { sv1 } else { sv2 }
                    let svb0: i32 = if spick12 { sv2 } else { sv0 }
                    let svc0: i32 = if spick12 { sv0 } else { sv1 }
                    let sa: i32 = if spick01 { sv0 } else { sva0 }
                    let sb: i32 = if spick01 { sv1 } else { svb0 }
                    let sc_v: i32 = if spick01 { sv2 } else { svc0 }
                    let ssw: bool = sa > sb
                    let sk0: i32 = if ssw { sb } else { sa }
                    let sk1: i32 = if ssw { sa } else { sb }
                    let sk0_64: i64 = sk0 as u32 as i64
                    let sk1_64: i64 = sk1 as u32 as i64
                    let skey: i64 = (sk0_64 << 32) | sk1_64
                    let sh: i64 = disp_mix64(skey)
                    let ssl0: i64 = sh & hmask_ser
                    var ssl: i64 = ssl0
                    var ssp_e: usize = 0
                    var skp: usize = 0
                    var exit_ser_probe: i32 = 0
                    loop {
                        ssp_e = ht_ser + ssl as usize * layout.DISP_EDGE_SLOT_SIZE
                        skp = ssp_e + layout.DISP_EDGE_SLOT_KEY
                        let sek: i64 = mem.load_i64(skp)
                        if sek == skey {
                            exit_ser_probe = 0
                            break
                        }
                        if sek == 0 {
                            exit_ser_probe = 1
                            break
                        }
                        let ssl_n: i64 = (ssl + 1) & hmask_ser
                        ssl = ssl_n
                    }
                    var svmid: i32 = 0
                    var nv_sc: i64 = 0
                    var hc_sc: i64 = 0
                    if exit_ser_probe == 0 {
                        let svmid_h: i32 = mem.load_i32(ssp_e + layout.DISP_EDGE_SLOT_VALUE)
                        svmid = svmid_h
                        nv_sc = nv_s
                        hc_sc = hc_s
                    } else {
                        let svmid_i: i32 = nv_s as i32
                        mem.store_i64(skp, skey)
                        mem.store_i32(ssp_e + layout.DISP_EDGE_SLOT_VALUE, svmid_i)
                        let mp_a: rec.Vec3f = codec.read_vec3f(P_ser + sk0_64 as usize * layout.VEC3F_SIZE)
                        let mp_b: rec.Vec3f = codec.read_vec3f(P_ser + sk1_64 as usize * layout.VEC3F_SIZE)
                        let mspx: f32 = mp_a.x + mp_b.x
                        let mspy: f32 = mp_a.y + mp_b.y
                        let mspz: f32 = mp_a.z + mp_b.z
                        let mmpx: f32 = mspx * 0.5 as f32
                        let mmpy: f32 = mspy * 0.5 as f32
                        let mmpz: f32 = mspz * 0.5 as f32
                        let mpr0: rec.Vec3f = rec.Vec3f { x: mmpx, y: 0.0, z: 0.0 }
                        let mpr1: rec.Vec3f = vec.with_vec3f_1(mpr0, mmpy)
                        let mpr2: rec.Vec3f = vec.with_vec3f_2(mpr1, mmpz)
                        codec.write_vec3f(P_ser + nv_s as usize * layout.VEC3F_SIZE, mpr2)
                        let mn_a: rec.Vec3f = codec.read_vec3f(N_ser + sk0_64 as usize * layout.VEC3F_SIZE)
                        let mn_b: rec.Vec3f = codec.read_vec3f(N_ser + sk1_64 as usize * layout.VEC3F_SIZE)
                        let nsnx: f32 = mn_a.x + mn_b.x
                        let nsny: f32 = mn_a.y + mn_b.y
                        let nsnz: f32 = mn_a.z + mn_b.z
                        let nnlx2: f32 = nsnx * nsnx
                        let nnlxy: f32 = nnlx2 + (nsny * nsny)
                        let nnl2: f32 = nnlxy + (nsnz * nsnz)
                        var nfnx: f32 = 0.0
                        var nfny: f32 = 0.0
                        var nfnz: f32 = 0.0
                        if nnl2 > 0.0 as f32 {
                            let disp_nlen: f32 = ffi.sqrt_f32(nnl2)
                            let nunx: f32 = nsnx / disp_nlen
                            let nuny: f32 = nsny / disp_nlen
                            let nunz: f32 = nsnz / disp_nlen
                            nfnx = nunx
                            nfny = nuny
                            nfnz = nunz
                        } else {
                            nfnx = nsnx
                            nfny = nsny
                            nfnz = nsnz
                        }
                        let mnr0: rec.Vec3f = rec.Vec3f { x: nfnx, y: 0.0, z: 0.0 }
                        let mnr1: rec.Vec3f = vec.with_vec3f_1(mnr0, nfny)
                        let mnr2: rec.Vec3f = vec.with_vec3f_2(mnr1, nfnz)
                        codec.write_vec3f(N_ser + nv_s as usize * layout.VEC3F_SIZE, mnr2)
                        let mu_a: rec.Vec2f = codec.read_vec2f(U_ser + sk0_64 as usize * layout.VEC2F_SIZE)
                        let mu_b: rec.Vec2f = codec.read_vec2f(U_ser + sk1_64 as usize * layout.VEC2F_SIZE)
                        let usx: f32 = mu_a.x + mu_b.x
                        let usy: f32 = mu_a.y + mu_b.y
                        let umx: f32 = usx * 0.5 as f32
                        let umy: f32 = usy * 0.5 as f32
                        let mur0: rec.Vec2f = rec.Vec2f { x: umx, y: 0.0 }
                        let mur1: rec.Vec2f = vec.with_vec2f_1(mur0, umy)
                        codec.write_vec2f(U_ser + nv_s as usize * layout.VEC2F_SIZE, mur1)
                        let nv_s1: i64 = nv_s + 1
                        let hc_s1: i64 = hc_s + 1
                        svmid = svmid_i
                        nv_sc = nv_s1
                        hc_sc = hc_s1
                    }
                    let nc0: i64 = nn_s * 3
                    let nc1: i64 = nc0 + 1
                    let nc2: i64 = nc0 + 2
                    let nc3: i64 = nc0 + 3
                    let nc4: i64 = nc0 + 4
                    let nc5: i64 = nc0 + 5
                    mem.store_i32(sn_t + nc0 as usize * 4, sa)
                    mem.store_i32(sn_t + nc1 as usize * 4, svmid)
                    mem.store_i32(sn_t + nc2 as usize * 4, sc_v)
                    mem.store_i32(sn_t + nc3 as usize * 4, svmid)
                    mem.store_i32(sn_t + nc4 as usize * 4, sb)
                    mem.store_i32(sn_t + nc5 as usize * 4, sc_v)
                    let nn_s2: i64 = nn_s + 2
                    nt_s_n = nt_s
                    nv_s_n = nv_sc
                    hc_s_n = hc_sc
                    mem.store_u8(flags + ri as usize, 1)
                    nn_s_n = nn_s2
                } else {
                    visit_ser_emit_leaf = true
                }
            }
            if visit_ser_emit_leaf {
                let eo0: i64 = nt_s * 3
                let eo1: i64 = eo0 + 1
                let eo2: i64 = eo0 + 2
                mem.store_i32(I_ser + eo0 as usize * 4, sv0)
                mem.store_i32(I_ser + eo1 as usize * 4, sv1)
                mem.store_i32(I_ser + eo2 as usize * 4, sv2)
                let nt_s1: i64 = nt_s + 1
                nt_s_n = nt_s1
                nv_s_n = nv_s
                hc_s_n = hc_s
                nn_s_n = nn_s
            }
            let ri1: i64 = ri + 1
            ri = ri1
            nt_s = nt_s_n
            nv_s = nv_s_n
            hc_s = hc_s_n
            nn_s = nn_s_n
        }
        mem.store_i32(sf6, nt_s as i32)
        mem.store_i32(sf3, nv_s as i32)
        mem.store_i64(sf10, hc_s)
        let level_ser: i32 = level + 1
        level = level_ser
        cur_n = nn_s
        nxt_t = cur_t
        cur_t = sn_t
        nxt_cap = cur_cap
        cur_cap = sn_c
    }
    match exit_level_loop {
        0 => {
            ffi.lml_free(splits)
            ffi.lml_free(ss_buf)
            ffi.lml_free(cur_t)
            ffi.lml_free(nxt_t)
            return 1
        }
        1 => {
            ffi.lml_free(splits)
            ffi.lml_free(ss_buf)
            ffi.lml_free(cur_t)
            ffi.lml_free(nxt_t)
            return 0
        }
        2 => {
            ffi.lml_free(splits_cur)
            ffi.lml_free(ss_buf)
            ffi.lml_free(cur_t)
            ffi.lml_free(nxt_t)
            return 0
        }
        3 => {
            ffi.lml_free(splits_cur)
            ffi.lml_free(ss_buf)
            ffi.lml_free(cur_t)
            ffi.lml_free(nxt_t)
            return 1
        }
        4 => {
            var ffi_value: i64 = 0
            loop {
                let ffdp: usize = chunk_new_edges + ffi_value as usize * layout.BFS_NEW_EDGE_VEC_SIZE + layout.BFS_NEW_EDGE_VEC_ENTRIES
                let ffd: usize = mem.load_usize(ffdp)
                ffi.lml_free(ffd)
                let ffi1: i64 = ffi_value + 1
                if !(ffi1 < n_chunks) {
                    break
                }
                ffi_value = ffi1
            }
        }
        5 => {
        }
        _ => {
            ffi.lml_free(splits)
            ffi.lml_free(ss_buf)
            ffi.lml_free(cur_t)
            ffi.lml_free(sn_t)
            return 0
        }
    }
    ffi.lml_free(splits_cur)
    ffi.lml_free(ss_cur)
    ffi.lml_free(cur_t)
    ffi.lml_free(nxt_t)
    return 0
}

// Look up split midpoint vertex for edge (a, b), or create and interpolate P/N/UV if new.
// Returns vmid (>= 1) on success, or -1 on OOM.
fn disp_get_or_split_edge(st: usize, a: i32, b: i32) -> i32 {
    let sw: bool = a > b
    let v0: i32 = if sw { b } else { a }
    let v1: i32 = if sw { a } else { b }
    let v0_64: i64 = v0 as u32 as i64
    let v1_64: i64 = v1 as u32 as i64
    let key: i64 = (v0_64 << 32) | v1_64
    let h: i64 = disp_mix64(key)
    let hp_p: usize = st + layout.DISP_STATE_HT_SLOTS
    let cp_p: usize = st + layout.DISP_STATE_HT_CAP
    let cnt_p: usize = st + layout.DISP_STATE_HT_CNT
    let ht: usize = mem.load_usize(hp_p)
    let ht_cap: i64 = mem.load_i64(cp_p)
    let mask: i64 = ht_cap - 1
    let sl0: i64 = h & mask
    var sl: i64 = sl0
    var val: i32 = 0
    var exit_probe: i32 = 0
    loop {
        let sp: usize = ht + sl as usize * layout.DISP_EDGE_SLOT_SIZE
        val = mem.load_i32(sp + layout.DISP_EDGE_SLOT_VALUE)
        if val == 0 {
            exit_probe = 0
            break
        }
        let ek: i64 = mem.load_i64(sp + layout.DISP_EDGE_SLOT_KEY)
        if ek == key {
            exit_probe = 1
            break
        }
        let sl_n: i64 = (sl + 1) & mask
        sl = sl_n
    }
    if exit_probe != 0 {
        return val
    }
    let ht_cnt: i64 = mem.load_i64(cnt_p)
    let lhs: i64 = ht_cnt << 4
    let need_rh: bool = lhs as u64 >= (ht_cap * 11) as u64
    var ins_ht: usize = 0
    var ins_sl: i64 = 0
    if need_rh {
        let rok: i32 = disp_ht_rehash(st)
        if rok == 0 {
            return -1
        }
        let ht2: usize = mem.load_usize(hp_p)
        let ht_cap2: i64 = mem.load_i64(cp_p)
        let mask2: i64 = ht_cap2 - 1
        let rsl0: i64 = h & mask2
        var rsl: i64 = rsl0
        loop {
            let rvp: usize = (ht2 + rsl as usize * layout.DISP_EDGE_SLOT_SIZE) + layout.DISP_EDGE_SLOT_VALUE
            let rval: i32 = mem.load_i32(rvp)
            if rval == 0 {
                ins_ht = ht2
                ins_sl = rsl
                break
            }
            let rsl_n: i64 = (rsl + 1) & mask2
            rsl = rsl_n
        }
    } else {
        ins_ht = ht
        ins_sl = sl
    }
    let nv_p: usize = st + layout.DISP_STATE_NV
    let nv: i32 = mem.load_i32(nv_p)
    let vcap: i32 = mem.load_i32(st + layout.DISP_STATE_VCAP)
    let need_gv: bool = nv >= vcap
    if need_gv {
        let gok: i32 = disp_grow_verts(st)
        if gok == 0 {
            return -1
        }
    }
    let P: usize = mem.load_usize(st + layout.DISP_STATE_P)
    let N: usize = mem.load_usize(st + layout.DISP_STATE_N)
    let UV: usize = mem.load_usize(st + layout.DISP_STATE_UV)
    let vmid64: i64 = nv as i64
    let p0: rec.Vec3f = codec.read_vec3f(P + v0_64 as usize * layout.VEC3F_SIZE)
    let p1: rec.Vec3f = codec.read_vec3f(P + v1_64 as usize * layout.VEC3F_SIZE)
    let spx: f32 = p0.x + p1.x
    let spy: f32 = p0.y + p1.y
    let spz: f32 = p0.z + p1.z
    let mpx: f32 = spx * 0.5 as f32
    let mpy: f32 = spy * 0.5 as f32
    let mpz: f32 = spz * 0.5 as f32
    let mp0: rec.Vec3f = rec.Vec3f { x: mpx, y: 0.0, z: 0.0 }
    let mp1: rec.Vec3f = vec.with_vec3f_1(mp0, mpy)
    let mp2: rec.Vec3f = vec.with_vec3f_2(mp1, mpz)
    codec.write_vec3f(P + vmid64 as usize * layout.VEC3F_SIZE, mp2)
    let n0: rec.Vec3f = codec.read_vec3f(N + v0_64 as usize * layout.VEC3F_SIZE)
    let n1: rec.Vec3f = codec.read_vec3f(N + v1_64 as usize * layout.VEC3F_SIZE)
    let snx: f32 = n0.x + n1.x
    let sny: f32 = n0.y + n1.y
    let snz: f32 = n0.z + n1.z
    let nlx2: f32 = snx * snx
    let nlxy: f32 = nlx2 + (sny * sny)
    let nl2: f32 = nlxy + (snz * snz)
    var fnx: f32 = 0.0
    var fny: f32 = 0.0
    var fnz: f32 = 0.0
    if nl2 > 0.0 as f32 {
        let disp_nl: f32 = ffi.sqrt_f32(nl2)
        let unx: f32 = snx / disp_nl
        let uny: f32 = sny / disp_nl
        let unz: f32 = snz / disp_nl
        fnx = unx
        fny = uny
        fnz = unz
    } else {
        fnx = snx
        fny = sny
        fnz = snz
    }
    let mn0: rec.Vec3f = rec.Vec3f { x: fnx, y: 0.0, z: 0.0 }
    let mn1: rec.Vec3f = vec.with_vec3f_1(mn0, fny)
    let mn2: rec.Vec3f = vec.with_vec3f_2(mn1, fnz)
    codec.write_vec3f(N + vmid64 as usize * layout.VEC3F_SIZE, mn2)
    let u0: rec.Vec2f = codec.read_vec2f(UV + v0_64 as usize * layout.VEC2F_SIZE)
    let u1: rec.Vec2f = codec.read_vec2f(UV + v1_64 as usize * layout.VEC2F_SIZE)
    let sux: f32 = u0.x + u1.x
    let suy: f32 = u0.y + u1.y
    let mux: f32 = sux * 0.5 as f32
    let muy: f32 = suy * 0.5 as f32
    let mu0: rec.Vec2f = rec.Vec2f { x: mux, y: 0.0 }
    let mu1: rec.Vec2f = vec.with_vec2f_1(mu0, muy)
    codec.write_vec2f(UV + vmid64 as usize * layout.VEC2F_SIZE, mu1)
    mem.store_i32(nv_p, nv + 1)
    let dsp: usize = ins_ht + ins_sl as usize * layout.DISP_EDGE_SLOT_SIZE
    mem.store_i64(dsp + layout.DISP_EDGE_SLOT_KEY, key)
    mem.store_i32(dsp + layout.DISP_EDGE_SLOT_VALUE, nv)
    mem.store_i64(cnt_p, ht_cnt + 1)
    return nv
}

// v4 compares distances between transformed endpoints, including translation
// and the homogeneous divide. Transform each vertex once per triangle.
fn disp_metric_point(ctm: usize, p: rec.Vec3f) -> rec.Vec3f {
    if ctm == 0 {
        return p
    }
    let v: rec.Vec3f = linalg_shims.mat4_apply_point(ctm, p)
    return v
}

// Rescale extreme lengths to prevent underflow or overflow when squaring.
fn disp_edge_dist(a: rec.Vec3f, b: rec.Vec3f) -> f32 {
    let d: rec.Vec3f = linalg_shims.vec3_sub(b, a)
    let wx: f32 = d.x
    let wy: f32 = d.y
    let wz: f32 = d.z
    let abx: f32 = ffi.fabs_f32(wx)
    let aby: f32 = ffi.fabs_f32(wy)
    let abz: f32 = ffi.fabs_f32(wz)
    let m0: f32 = ffi.maxnum_f32(abx, aby)
    let m: f32 = ffi.maxnum_f32(m0, abz)
    let is_z: bool = m == 0.0 as f32
    if is_z || !(m < mem.f32_from_bits(0x7f800000)) {
        return m
    }
    let ge_lo: bool = m >= 1.0e-18 as f32
    if ge_lo && (m <= 1.0e18 as f32) {
        let wxx: f32 = wx * wx
        let wxy: f32 = wxx + (wy * wy)
        let wl: f32 = ffi.sqrt_f32(wxy + (wz * wz))
        return wl
    }
    let sx: f32 = wx / m
    let sy: f32 = wy / m
    let sz: f32 = wz / m
    let sxx: f32 = sx * sx
    let sxy: f32 = sxx + (sy * sy)
    let sl: f32 = ffi.sqrt_f32(sxy + (sz * sz))
    return m * sl
}

// Return the longest edge (01, 12, 20) or -1 for a leaf. Test the
// object-space midpoint after transformation because large translations
// can round it to either endpoint, preventing further subdivision.
fn disp_split_index(ctm: usize, p0: rec.Vec3f, p1: rec.Vec3f, p2: rec.Vec3f, limit: f32) -> i32 {
    let m0: rec.Vec3f = disp_metric_point(ctm, p0)
    let m1: rec.Vec3f = disp_metric_point(ctm, p1)
    let m2: rec.Vec3f = disp_metric_point(ctm, p2)
    let d01: f32 = disp_edge_dist(m0, m1)
    let d12: f32 = disp_edge_dist(m1, m2)
    let d20: f32 = disp_edge_dist(m2, m0)
    let inf: f32 = mem.f32_from_bits(0x7f800000)
    if !(d01 < inf && d12 < inf && d20 < inf) {
        return -1
    }
    let first: bool = d01 > d12
    let d: f32 = if first { d01 } else { d12 }
    let either: bool = d > d20
    let longest: f32 = if either { d } else { d20 }
    if !(longest >= limit) {
        return -1
    }
    let a: rec.Vec3f = if !either { p2 } else if first { p0 } else { p1 }
    let b: rec.Vec3f = if !either { p0 } else if first { p1 } else { p2 }
    let ma: rec.Vec3f = if !either { m2 } else if first { m0 } else { m1 }
    let mb: rec.Vec3f = if !either { m0 } else if first { m1 } else { m2 }
    let mid: rec.Vec3f = linalg_shims.vec3_scale(linalg_shims.vec3_add(a, b), 0.5 as f32)
    let mm: rec.Vec3f = disp_metric_point(ctm, mid)
    if !(disp_edge_dist(ma, mm) < longest && disp_edge_dist(mm, mb) < longest) {
        return -1
    }
    return if !either { 2 } else if first { 0 } else { 1 }
}

// Exact O(orig_nt) subdivision triangle estimator (matches pbrt-v4o TriQuadMesh::DisplaceImpl)
fn disp_estimate_tris_raw(P: usize, orig_nv: i32, I: usize, orig_nt: i32, ctm: usize, edge_length: f32) -> f64 {
    let v_ok: bool = orig_nv > 0
    let t_ok: bool = orig_nt > 0
    let p_ok: bool = P != 0
    let i_ok: bool = I != 0
    let c0: bool = v_ok && t_ok
    if !(c0 && (p_ok && i_ok)) {
        return 0.0
    }
    let el_pos: bool = edge_length > 0.0 as f32
    if !(el_pos && (edge_length < mem.f32_from_bits(0x7f800000))) {
        return orig_nt as f64
    }
    let inv_el: f64 = 1.0 / edge_length as f64
    let nidx: i64 = orig_nt as i64 * 3
    var idx: i64 = 0
    var est: f64 = 0.0
    while !(idx >= nidx) {
        let idx1: i64 = idx + 1
        let idx2: i64 = idx + 2
        let sv0: i32 = mem.load_i32(I + idx as usize * 4)
        let sv1: i32 = mem.load_i32(I + idx1 as usize * 4)
        let sv2: i32 = mem.load_i32(I + idx2 as usize * 4)
        let ok0: bool = sv0 as u32 < orig_nv as u32
        let ok1: bool = sv1 as u32 < orig_nv as u32
        let ok2: bool = sv2 as u32 < orig_nv as u32
        var est_n: f64 = 0.0
        if (ok0 && ok1) && ok2 {
            let p0: rec.Vec3f = codec.read_vec3f(P + sv0 as u32 as i64 as usize * layout.VEC3F_SIZE)
            let p1: rec.Vec3f = codec.read_vec3f(P + sv1 as u32 as i64 as usize * layout.VEC3F_SIZE)
            let p2: rec.Vec3f = codec.read_vec3f(P + sv2 as u32 as i64 as usize * layout.VEC3F_SIZE)
            let metric0: rec.Vec3f = disp_metric_point(ctm, p0)
            let metric1: rec.Vec3f = disp_metric_point(ctm, p1)
            let metric2: rec.Vec3f = disp_metric_point(ctm, p2)
            let d01: f32 = disp_edge_dist(metric0, metric1)
            let d12: f32 = disp_edge_dist(metric1, metric2)
            let d20: f32 = disp_edge_dist(metric2, metric0)
            let f01: bool = d01 < mem.f32_from_bits(0x7f800000)
            let f12: bool = d12 < mem.f32_from_bits(0x7f800000)
            let f20: bool = d20 < mem.f32_from_bits(0x7f800000)
            let all_fin: bool = (f01 && f12) && f20
            let d012: f32 = ffi.maxnum_f32(d01, d12)
            let dmax: f32 = ffi.maxnum_f32(d012, d20)
            let ge: bool = all_fin && (dmax >= edge_length)
            let ratio: f64 = dmax as f64 * inv_el
            let est_c: f64 = est + (if ge { ratio * ratio } else { 1.0 })
            est_n = est_c
        } else {
            est_n = est
        }
        let idx3: i64 = idx + 3
        idx = idx3
        est = est_n
    }
    return est
}

// Public O(orig_nt) estimator for sorting deferred displacement queues largest-first
pub fn displace_estimate_tris(mesh: usize, ctm: usize, edge_length: f32) -> f64 {
    if mesh == 0 {
        return 0.0
    }
    let nv: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS)
    let nt: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let I: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    if !(edge_length > 0.0 as f32) {
        return (if nt > 0 { nt } else { 0 }) as f64
    }
    let est: f64 = disp_estimate_tris_raw(P, nv, I, nt, ctm, edge_length)
    return est
}

// Parallel worker: normalize accumulated vertex normals in-place (exact pbrt-v4 ComputeNormals)
fn disp_norm_worker(start: i64, end: i64, tid: i32, job: usize) {
    let N: usize = mem.load_usize(job + layout.DISP_NORM_CTX_NORMALS)
    var i: i64 = start
    while !(i >= end) {
        let p: usize = N + i as usize * layout.VEC3F_SIZE
        let v: rec.Vec3f = codec.read_vec3f(p)
        let unit: rec.Vec3f = linalg_shims.shading_normalize(v)
        codec.write_vec3f(p, unit)
        let i1: i64 = i + 1
        i = i1
    }
}

// Independent faces can run in parallel. Store one contribution per face in
// index order and reduce in that order, never in scheduler order. With no
// scratch (small meshes or allocation failure) reduce immediately instead.
fn disp_accum_worker(start: i64, end: i64, tid: i32, job: usize) {
    let faces: usize = mem.load_usize(job + layout.DISP_ACCUM_CTX_FACES)
    let stage: bool = faces != 0
    let P: usize = mem.load_usize(job + layout.DISP_ACCUM_CTX_POSITIONS)
    let N: usize = mem.load_usize(job + layout.DISP_ACCUM_CTX_NORMALS)
    let I: usize = mem.load_usize(job + layout.DISP_ACCUM_CTX_INDICES)
    let nv: i32 = mem.load_i32(job + layout.DISP_ACCUM_CTX_N_VERTICES)
    let idx_s: i64 = start * 3
    let idx_e: i64 = end * 3
    if !(idx_s < idx_e) {
        return
    }
    var idx: i64 = idx_s
    loop {
        let idx1: i64 = idx + 1
        let idx2: i64 = idx + 2
        let i0: i32 = mem.load_i32(I + idx as usize * 4)
        let i1: i32 = mem.load_i32(I + idx1 as usize * 4)
        let i2: i32 = mem.load_i32(I + idx2 as usize * 4)
        let ok0: bool = i0 as u32 < nv as u32
        let ok1: bool = i1 as u32 < nv as u32
        let ok2: bool = i2 as u32 < nv as u32
        if (ok0 && ok1) && ok2 {
            let i0_64: i64 = i0 as u32 as i64
            let i1_64: i64 = i1 as u32 as i64
            let i2_64: i64 = i2 as u32 as i64
            let a: rec.Vec3f = codec.read_vec3f(P + i0_64 as usize * layout.VEC3F_SIZE)
            let b: rec.Vec3f = codec.read_vec3f(P + i1_64 as usize * layout.VEC3F_SIZE)
            let c: rec.Vec3f = codec.read_vec3f(P + i2_64 as usize * layout.VEC3F_SIZE)
            let bx: f32 = b.x
            let by: f32 = b.y
            let bz: f32 = b.z
            let v10x: f32 = bx - a.x
            let v10y: f32 = by - a.y
            let v10z: f32 = bz - a.z
            let v21x: f32 = c.x - bx
            let v21y: f32 = c.y - by
            let v21z: f32 = c.z - bz
            let vnx0: f32 = float_bits.diff_of_products(v10y, v21z, v10z, v21y)
            let vny0: f32 = float_bits.diff_of_products(v10z, v21x, v10x, v21z)
            let vnz0: f32 = float_bits.diff_of_products(v10x, v21y, v10y, v21x)
            let l2_0: f32 = vnx0 * vnx0
            let l2_1: f32 = l2_0 + (vny0 * vny0)
            let l2: f32 = l2_1 + (vnz0 * vnz0)
            if l2 > 0.0 as f32 {
                let disp_face_len: f32 = ffi.sqrt_f32(l2)
                let vnx: f32 = vnx0 / disp_face_len
                let vny: f32 = vny0 / disp_face_len
                let vnz: f32 = vnz0 / disp_face_len
                let v0: rec.Vec3f = rec.Vec3f { x: vnx, y: 0.0, z: 0.0 }
                let v1: rec.Vec3f = vec.with_vec3f_1(v0, vny)
                let v: rec.Vec3f = vec.with_vec3f_2(v1, vnz)
                if stage {
                    let face: usize = faces + (idx as u64 / 3 as u64) as i64 as usize * layout.VEC3F_SIZE
                    codec.write_vec3f(face, v)
                } else {
                    disp_add_face(N, i0_64, i1_64, i2_64, v)
                }
            }
        }
        let idx3: i64 = idx + 3
        if !(idx3 < idx_e) {
            break
        }
        idx = idx3
    }
}

fn disp_add_face(N: usize, i0_64: i64, i1_64: i64, i2_64: i64, v: rec.Vec3f) {
    let vnx: f32 = v.x
    let vny: f32 = v.y
    let vnz: f32 = v.z
    let na_p: usize = N + i0_64 as usize * layout.VEC3F_SIZE
    let nb_p: usize = N + i1_64 as usize * layout.VEC3F_SIZE
    let nc_p: usize = N + i2_64 as usize * layout.VEC3F_SIZE
    let na: rec.Vec3f = codec.read_vec3f(na_p)
    let nb: rec.Vec3f = codec.read_vec3f(nb_p)
    let nc_v: rec.Vec3f = codec.read_vec3f(nc_p)
    let nax1: f32 = na.x + vnx
    let nay1: f32 = na.y + vny
    let naz1: f32 = na.z + vnz
    let nbx1: f32 = nb.x + vnx
    let nby1: f32 = nb.y + vny
    let nbz1: f32 = nb.z + vnz
    let ncx1: f32 = nc_v.x + vnx
    let ncy1: f32 = nc_v.y + vny
    let ncz1: f32 = nc_v.z + vnz
    let na_r0: rec.Vec3f = rec.Vec3f { x: nax1, y: 0.0, z: 0.0 }
    let na_r1: rec.Vec3f = vec.with_vec3f_1(na_r0, nay1)
    let na_r2: rec.Vec3f = vec.with_vec3f_2(na_r1, naz1)
    let nb_r0: rec.Vec3f = rec.Vec3f { x: nbx1, y: 0.0, z: 0.0 }
    let nb_r1: rec.Vec3f = vec.with_vec3f_1(nb_r0, nby1)
    let nb_r2: rec.Vec3f = vec.with_vec3f_2(nb_r1, nbz1)
    let nc_r0: rec.Vec3f = rec.Vec3f { x: ncx1, y: 0.0, z: 0.0 }
    let nc_r1: rec.Vec3f = vec.with_vec3f_1(nc_r0, ncy1)
    let nc_r2: rec.Vec3f = vec.with_vec3f_2(nc_r1, ncz1)
    codec.write_vec3f(na_p, na_r2)
    codec.write_vec3f(nb_p, nb_r2)
    codec.write_vec3f(nc_p, nc_r2)
}

pub fn displacement_accum_normals(P: usize, N: usize, nv: i32, I: usize, nt: i32) {
    let ac: usize = mem.stack(layout.DISP_ACCUM_CTX_SIZE, 8)
    mem.fill(N, 0, (nv as i64 * layout.VEC3F_SIZE as i64) as usize)
    let nt64: i64 = nt as i64
    if !(nt64 > 0) {
        return
    }
    let c4: usize = ac + layout.DISP_ACCUM_CTX_FACES
    mem.store_usize(ac + layout.DISP_ACCUM_CTX_POSITIONS, P)
    mem.store_usize(ac + layout.DISP_ACCUM_CTX_NORMALS, N)
    mem.store_usize(ac + layout.DISP_ACCUM_CTX_INDICES, I)
    mem.store_i32(ac + layout.DISP_ACCUM_CTX_N_VERTICES, nv)
    if nt64 >= 32768 {
        let faces: usize = ffi.lml_alloc_zero(nt64 * layout.VEC3F_SIZE as i64)
        if faces != 0 {
            mem.store_usize(c4, faces)
            ffi.lml_parallel_for(0, nt64, 4096, mem.function(disp_accum_worker), ac)
            var f: i64 = 0
            loop {
                let src: usize = faces + f as usize * layout.VEC3F_SIZE
                let v: rec.Vec3f = codec.read_vec3f(src)
                // Invalid and degenerate faces leave a zero slot. Check all three
                // components at renderer precision, including axis-aligned normals.
                if v.x != 0.0 || v.y != 0.0 || v.z != 0.0 {
                    let p0: usize = I + (f * 3) as usize * 4
                    let a: i32 = mem.load_i32(p0)
                    let b: i32 = mem.load_i32(p0 + 4)
                    let c: i32 = mem.load_i32(p0 + 8)
                    disp_add_face(N, a as u32 as i64, b as u32 as i64, c as u32 as i64, v)
                }
                let f1: i64 = f + 1
                if !(f1 as u64 < nt64 as u64) {
                    break
                }
                f = f1
            }
            ffi.lml_free(faces)
            return
        }
    }
    mem.store_usize(c4, 0)
    disp_accum_worker(0, nt64, 0, ac)
}

// Exact pbrt-v4 TriQuadMesh::ComputeNormals() into existing N buffer (size >= nv)
fn disp_compute_normals_inplace(P: usize, N: usize, nv: i32, I: usize, nt: i32) {
    let nc: usize = mem.stack(layout.DISP_NORM_CTX_SIZE, 8)
    displacement_accum_normals(P, N, nv, I, nt)
    mem.store_usize(nc, N)
    let nv64: i64 = nv as i64
    if nv64 >= 4096 {
        ffi.lml_parallel_for(0, nv64, 4096, mem.function(disp_norm_worker), nc)
        return
    }
    disp_norm_worker(0, nv64, 0, nc)
}

// Parallel worker: evaluate float displacement texture at every vertex and displace P[i] += d * N[i]
fn disp_eval_worker(start: i64, end: i64, tid: i32, job: usize) {
    let P: usize = mem.load_usize(job + layout.DISP_EVAL_CTX_POSITIONS)
    let N: usize = mem.load_usize(job + layout.DISP_EVAL_CTX_NORMALS)
    let UV: usize = mem.load_usize(job + layout.DISP_EVAL_CTX_UV)
    let texs: usize = mem.load_usize(job + layout.DISP_EVAL_CTX_TEXTURES)
    let dtid: i32 = mem.load_i32(job + layout.DISP_EVAL_CTX_TEXTURE_ID)
    var i: i64 = start
    while !(i >= end) {
        let pp: usize = P + i as usize * layout.VEC3F_SIZE
        let pv: rec.Vec3f = codec.read_vec3f(pp)
        let nv: rec.Vec3f = codec.read_vec3f(N + i as usize * layout.VEC3F_SIZE)
        let uv: rec.Vec2f = codec.read_vec2f(UV + i as usize * layout.VEC2F_SIZE)
        let d0: f32 = procedural.proc_tex_eval_float_diff(texs, dtid, pv, nv, uv, rec.zero_texture_diffs(), -1)
        let d: f32 = if (d0 == d0 && 0.0 as f32 == 0.0 as f32) { d0 } else { 0.0 as f32 }
        let qx: f32 = pv.x + (d * nv.x)
        let qy: f32 = pv.y + (d * nv.y)
        let qz: f32 = pv.z + (d * nv.z)
        let r0: rec.Vec3f = rec.Vec3f { x: qx, y: 0.0, z: 0.0 }
        let r1: rec.Vec3f = vec.with_vec3f_1(r0, qy)
        let r2: rec.Vec3f = vec.with_vec3f_2(r1, qz)
        codec.write_vec3f(pp, r2)
        let i1: i64 = i + 1
        i = i1
    }
}

// TriQuadMesh normalizes its face sums in object space. TriangleMesh
// transforms these normals without changing their relative lengths before
// interpolation. Meshes that skip displacement use the authored normals.
fn disp_object_normal(n: rec.Vec3f, accumulated: bool) -> rec.Vec3f {
    if !accumulated {
        return n
    }
    let unit: rec.Vec3f = linalg_shims.shading_normalize(n)
    return unit
}

// Keep the point and normal transforms in a single pass.
fn disp_xform_worker(start: i64, end: i64, tid: i32, job: usize) {
    let accumulated: bool = mem.load_u8(job + layout.DISP_XFORM_CTX_ACCUMULATED) != 0
    let P: usize = mem.load_usize(job + layout.DISP_XFORM_CTX_POSITIONS)
    let N: usize = mem.load_usize(job + layout.DISP_XFORM_CTX_NORMALS)
    let ctm: usize = mem.load_usize(job + layout.DISP_XFORM_CTX_TRANSFORM)
    let ctm_m: usize = ctm + layout.TRANSFORM_MATRIX
    let ctm_mi: usize = ctm + layout.TRANSFORM_INVERSE
    let has_N: bool = N != 0
    let r0: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS)
    let r1: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS + 16)
    let r2: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS + 32)
    let r3: rec.F32x4 = codec.read_f32x4(ctm_m + layout.SQUARE_MATRIX4_ROWS + 48)
    let ne0: rec.Flagx4 = vec.une_f32x4_to_flagx4(r0, rec.F32x4 { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let ne1: rec.Flagx4 = vec.une_f32x4_to_flagx4(r1, rec.F32x4 { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let ne2: rec.Flagx4 = vec.une_f32x4_to_flagx4(r2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32, w: 0.0 as f32 })
    let ne3: rec.Flagx4 = vec.une_f32x4_to_flagx4(r3, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 })
    let o01: rec.Flagx4 = vec.or_flagx4(ne0, ne1)
    if vec.pack_flagx4(vec.or_flagx4(o01, vec.or_flagx4(ne2, ne3))) == 0 {
        if !(has_N && accumulated) {
            return
        }
        var ii: i64 = start
        while !(ii >= end) {
            let inp: usize = N + ii as usize * layout.VEC3F_SIZE
            let in0: rec.Vec3f = codec.read_vec3f(inp)
            let in_unit: rec.Vec3f = linalg_shims.shading_normalize(in0)
            codec.write_vec3f(inp, in_unit)
            let ii1: i64 = ii + 1
            ii = ii1
        }
        return
    }
    let is_aff: bool = vec.pack_flagx4(ne3) == 0
    if !is_aff {
        var i: i64 = start
        while !(i >= end) {
            let pp: usize = P + i as usize * layout.VEC3F_SIZE
            let p0: rec.Vec3f = codec.read_vec3f(pp)
            let pw: rec.Vec3f = linalg_shims.mat4_apply_point(ctm_m, p0)
            codec.write_vec3f(pp, pw)
            if has_N {
                let np: usize = N + i as usize * layout.VEC3F_SIZE
                let sum: rec.Vec3f = codec.read_vec3f(np)
                let n0: rec.Vec3f = disp_object_normal(sum, accumulated)
                let nw0: rec.Vec3f = linalg_shims.xform_apply_normal(ctm, n0)
                codec.write_vec3f(np, nw0)
            }
            let i1: i64 = i + 1
            i = i1
        }
        return
    }
    let t01_lo: rec.F32x4 = vec.swizzle_f32x4_0_4_1_5(r0, r1)
    let t01_hi: rec.F32x4 = vec.swizzle_f32x4_2_6_3_7(r0, r1)
    let t23_lo: rec.F32x4 = vec.swizzle_f32x4_0_4_1_5(r2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let t23_hi: rec.F32x4 = vec.swizzle_f32x4_2_6_3_7(r2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let c0: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(t01_lo, t23_lo)
    let c1: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(t01_lo, t23_lo)
    let c2: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(t01_hi, t23_hi)
    let c3: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(t01_hi, t23_hi)
    if !has_N {
        var ap_i: i64 = start
        while !(ap_i >= end) {
            let app: usize = P + ap_i as usize * layout.VEC3F_SIZE
            let ap0: rec.Vec3f = codec.read_vec3f(app)
            let apvx0: rec.F32x4 = rec.F32x4 { x: ap0.x, y: 0.0, z: 0.0, w: 0.0 }
            let apvx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(apvx0, rec.zero_f32x4())
            let apvy0: rec.F32x4 = rec.F32x4 { x: ap0.y, y: 0.0, z: 0.0, w: 0.0 }
            let apvy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(apvy0, rec.zero_f32x4())
            let apvz0: rec.F32x4 = rec.F32x4 { x: ap0.z, y: 0.0, z: 0.0, w: 0.0 }
            let apvz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(apvz0, rec.zero_f32x4())
            let apw0_mul: rec.F32x4 = vec.fmul_f32x4(c0, apvx)
            let apw1: rec.F32x4 = vec.fadd_f32x4(apw0_mul, vec.fmul_f32x4(c1, apvy))
            let apw2: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(apw1, vec.fmul_f32x4(c2, apvz)), c3)
            let apr0: rec.Vec3f = rec.Vec3f { x: apw2.x, y: 0.0, z: 0.0 }
            let apr1: rec.Vec3f = vec.with_vec3f_1(apr0, apw2.y)
            let apr2: rec.Vec3f = vec.with_vec3f_2(apr1, apw2.z)
            codec.write_vec3f(app, apr2)
            let ap_i1: i64 = ap_i + 1
            ap_i = ap_i1
        }
        return
    }
    let ir0: rec.F32x4 = codec.read_f32x4(ctm_mi + layout.SQUARE_MATRIX4_ROWS)
    let ir1: rec.F32x4 = codec.read_f32x4(ctm_mi + layout.SQUARE_MATRIX4_ROWS + 16)
    let ir2: rec.F32x4 = codec.read_f32x4(ctm_mi + layout.SQUARE_MATRIX4_ROWS + 32)
    var pn_i: i64 = start
    while !(pn_i >= end) {
        let pn_pp: usize = P + pn_i as usize * layout.VEC3F_SIZE
        let pn_p0: rec.Vec3f = codec.read_vec3f(pn_pp)
        let pn_vx0: rec.F32x4 = rec.F32x4 { x: pn_p0.x, y: 0.0, z: 0.0, w: 0.0 }
        let pn_vx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pn_vx0, rec.zero_f32x4())
        let pn_vy0: rec.F32x4 = rec.F32x4 { x: pn_p0.y, y: 0.0, z: 0.0, w: 0.0 }
        let pn_vy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pn_vy0, rec.zero_f32x4())
        let pn_vz0: rec.F32x4 = rec.F32x4 { x: pn_p0.z, y: 0.0, z: 0.0, w: 0.0 }
        let pn_vz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pn_vz0, rec.zero_f32x4())
        let pn_w0_mul: rec.F32x4 = vec.fmul_f32x4(c0, pn_vx)
        let pn_w1: rec.F32x4 = vec.fadd_f32x4(pn_w0_mul, vec.fmul_f32x4(c1, pn_vy))
        let pn_w2: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(pn_w1, vec.fmul_f32x4(c2, pn_vz)), c3)
        let pn_r0: rec.Vec3f = rec.Vec3f { x: pn_w2.x, y: 0.0, z: 0.0 }
        let pn_r1: rec.Vec3f = vec.with_vec3f_1(pn_r0, pn_w2.y)
        let pn_r2: rec.Vec3f = vec.with_vec3f_2(pn_r1, pn_w2.z)
        codec.write_vec3f(pn_pp, pn_r2)
        let pn_np: usize = N + pn_i as usize * layout.VEC3F_SIZE
        let pn_sum: rec.Vec3f = codec.read_vec3f(pn_np)
        let pn_n0: rec.Vec3f = disp_object_normal(pn_sum, accumulated)
        let pn_nvx0: rec.F32x4 = rec.F32x4 { x: pn_n0.x, y: 0.0, z: 0.0, w: 0.0 }
        let pn_nvx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pn_nvx0, rec.zero_f32x4())
        let pn_nvy0: rec.F32x4 = rec.F32x4 { x: pn_n0.y, y: 0.0, z: 0.0, w: 0.0 }
        let pn_nvy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pn_nvy0, rec.zero_f32x4())
        let pn_nvz0: rec.F32x4 = rec.F32x4 { x: pn_n0.z, y: 0.0, z: 0.0, w: 0.0 }
        let pn_nvz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pn_nvz0, rec.zero_f32x4())
        let pn_nw0: rec.F32x4 = vec.fmul_f32x4(ir0, pn_nvx)
        let pn_nw1: rec.F32x4 = vec.fadd_f32x4(pn_nw0, vec.fmul_f32x4(ir1, pn_nvy))
        let pn_nw2: rec.F32x4 = vec.fadd_f32x4(pn_nw1, vec.fmul_f32x4(ir2, pn_nvz))
        let pn_rr0: rec.Vec3f = rec.Vec3f { x: pn_nw2.x, y: 0.0, z: 0.0 }
        let pn_rr1: rec.Vec3f = vec.with_vec3f_1(pn_rr0, pn_nw2.y)
        let pn_rr2: rec.Vec3f = vec.with_vec3f_2(pn_rr1, pn_nw2.z)
        codec.write_vec3f(pn_np, pn_rr2)
        let pn_i1: i64 = pn_i + 1
        pn_i = pn_i1
    }
}

fn disp_apply_ctm(P: usize, N: usize, nv: i32, ctm: usize, accumulated: bool) {
    let xc: usize = mem.stack(layout.DISP_XFORM_CTX_SIZE, 8)
    let no_c: bool = ctm == 0
    let no_p: bool = P == 0
    let no_v: bool = nv <= 0
    if (no_c || no_p) || no_v {
        return
    }
    mem.store_u8(xc + layout.DISP_XFORM_CTX_ACCUMULATED, accumulated as u8)
    mem.store_usize(xc + layout.DISP_XFORM_CTX_POSITIONS, P)
    mem.store_usize(xc + layout.DISP_XFORM_CTX_NORMALS, N)
    mem.store_usize(xc + layout.DISP_XFORM_CTX_TRANSFORM, ctm)
    let nv64: i64 = nv as i64
    if nv64 >= 4096 {
        ffi.lml_parallel_for(0, nv64, 4096, mem.function(disp_xform_worker), xc)
        return
    }
    disp_xform_worker(0, nv64, 0, xc)
}

// Stage 1: Ensure normals, pre-size buffers/HT via O(orig_nt) estimator, run longest-edge bisection
// refine, free HT & old_I, and update mesh nv/nt/P/N/UV/I.
// Returns: 1 = refined (caller runs eval + accum_normals + norm_xform),
// 2 = skipped (caller only runs apply_ctm),
// 0 = OOM (original mesh valid; caller only runs apply_ctm).
pub fn displace_mesh_refine(mesh: usize, ctm: usize, textures: usize, n_textures: i32, disp_tid: i32, edge_length: f32) -> i32 {
    let st: usize = mem.stack(layout.DISP_STATE_SIZE, 8)
    let stk: usize = mem.stack(4096, 16)
    if mesh == 0 {
        return 2
    }
    let mf0: usize = mesh + layout.PBRT_TRI_MESH_N_VERTS
    let mf1: usize = mesh + layout.PBRT_TRI_MESH_N_TRIS
    let mf2: usize = mesh + layout.PBRT_TRI_MESH_POSITIONS
    let mf3: usize = mesh + layout.PBRT_TRI_MESH_NORMALS
    let mf4: usize = mesh + layout.PBRT_TRI_MESH_UV
    let mf5: usize = mesh + layout.PBRT_TRI_MESH_INDICES
    let orig_nv: i32 = mem.load_i32(mf0)
    let orig_nt: i32 = mem.load_i32(mf1)
    let orig_P: usize = mem.load_usize(mf2)
    let orig_N: usize = mem.load_usize(mf3)
    let orig_UV: usize = mem.load_usize(mf4)
    let old_I: usize = mem.load_usize(mf5)
    let v_ok: bool = orig_nv > 0
    let t_ok: bool = orig_nt > 0
    let p_ok: bool = orig_P != 0
    let i_ok: bool = old_I != 0
    let u_ok: bool = orig_UV != 0
    let tx_ok: bool = textures != 0
    let id_lo: bool = disp_tid >= 0
    let id_hi: bool = disp_tid < n_textures
    let el_ok: bool = edge_length > 0.0 as f32
    let c0: bool = v_ok && t_ok
    let c1: bool = p_ok && i_ok
    let c2: bool = u_ok && tx_ok
    let c3: bool = id_lo && id_hi
    let c01: bool = c0 && c1
    if !((c01 && (c2 && c3)) && el_ok) {
        return 2
    }
    var cur_N0: usize = 0
    if orig_N != 0 {
        cur_N0 = orig_N
    } else {
        let new_N0: usize = ffi.lml_alloc_zero(orig_nv as i64 * layout.VEC3F_SIZE as i64)
        if new_N0 == 0 {
            return 0
        }
        disp_compute_normals_inplace(orig_P, new_N0, orig_nv, old_I, orig_nt)
        mem.store_usize(mf3, new_N0)
        cur_N0 = new_N0
    }
    let est_tris: f64 = disp_estimate_tris_raw(orig_P, orig_nv, old_I, orig_nt, ctm, edge_length)
    let min_t: i32 = if orig_nt < 16 { 16 } else { orig_nt }
    let min_t_d: f64 = min_t as f64
    let est_t_d: f64 = est_tris * 1.5
    let t_hi: bool = est_t_d >= 125829120.0
    let t_cl: f64 = if t_hi { 125829120.0 } else { if est_t_d > min_t_d { est_t_d } else { min_t_d } }
    let tcap_est: i32 = t_cl as i32
    let out_I_e: usize = ffi.lml_alloc(tcap_est as u32 as i64 * 12)
    let oi_e_null: bool = out_I_e == 0
    var out_I0: usize = 0
    var tcap0: i32 = 0
    if oi_e_null && (tcap_est > min_t) {
        let out_I_fb: usize = ffi.lml_alloc(min_t as u32 as i64 * 12)
        out_I0 = out_I_fb
        tcap0 = min_t
    } else {
        out_I0 = out_I_e
        tcap0 = tcap_est
    }
    if out_I0 == 0 {
        return 0
    }
    let nv64_0: i64 = orig_nv as i64
    let ht_min_raw: i64 = nv64_0 << 1
    let ht_min_req: i64 = if ht_min_raw as u64 < 64 as u64 { 64 } else { ht_min_raw }
    let ht_min_cap: i64 = disp_next_pow2(ht_min_req)
    let ht_min_d: f64 = ht_min_req as u64 as f64
    let est_ht_d: f64 = est_tris * 2.0
    let ht_hi: bool = est_ht_d >= 134217728.0
    let ht_cl0: f64 = if est_ht_d > ht_min_d { est_ht_d } else { ht_min_d }
    let ht_cap_e: i64 = disp_next_pow2((if ht_hi { 134217728.0 } else { ht_cl0 }) as u64 as i64)
    let ht_s_e: usize = ffi.lml_alloc_zero(ht_cap_e << 4)
    let ht_e_null: bool = ht_s_e == 0
    var ht_s0: usize = 0
    var ht_cap0: i64 = 0
    if ht_e_null && (ht_cap_e as u64 > ht_min_cap as u64) {
        let ht_s_fb: usize = ffi.lml_alloc_zero(ht_min_cap << 4)
        ht_s0 = ht_s_fb
        ht_cap0 = ht_min_cap
    } else {
        ht_s0 = ht_s_e
        ht_cap0 = ht_cap_e
    }
    if ht_s0 == 0 {
        ffi.lml_free(out_I0)
        ffi.lml_free(ht_s0)
        return 0
    }
    let est_av_d: f64 = est_tris * 0.875
    let av_pos: bool = est_av_d > 0.0
    let av_hi: bool = est_av_d >= 62914560.0
    let av_cl: f64 = if av_hi { 62914560.0 } else { if av_pos { est_av_d } else { 0.0 } }
    let vcap_sum: i64 = nv64_0 + av_cl as i32 as u32 as i64
    let vcap_c64: i64 = if vcap_sum as u64 > 1073741824 as u64 { 1073741824 } else { vcap_sum }
    let vcap_want: i32 = vcap_c64 as i32
    var init_P: usize = 0
    var init_N: usize = 0
    var init_U: usize = 0
    var init_vc: i32 = 0
    if vcap_want > orig_nv {
        let vp_bytes: i64 = vcap_c64 * layout.VEC3F_SIZE as i64
        let vu_bytes: i64 = vcap_c64 * layout.VEC2F_SIZE as i64
        let pg_P: usize = ffi.lml_realloc(orig_P, vp_bytes)
        if pg_P != 0 {
            let pg_N: usize = ffi.lml_realloc(cur_N0, vp_bytes)
            if pg_N != 0 {
                let pg_U: usize = ffi.lml_realloc(orig_UV, vu_bytes)
                let pg_U_ok: bool = pg_U != 0
                let vcap_fin: i32 = if pg_U_ok { vcap_want } else { orig_nv }
                let u_fin: usize = if pg_U_ok { pg_U } else { orig_UV }
                init_P = pg_P
                init_N = pg_N
                init_U = u_fin
                init_vc = vcap_fin
            } else {
                init_P = pg_P
                init_N = cur_N0
                init_U = orig_UV
                init_vc = orig_nv
            }
        } else {
            init_P = orig_P
            init_N = cur_N0
            init_U = orig_UV
            init_vc = orig_nv
        }
    } else {
        init_P = orig_P
        init_N = cur_N0
        init_U = orig_UV
        init_vc = orig_nv
    }
    var visit_refine_oom: bool = false
    let sf0: usize = st + layout.DISP_STATE_P
    let sf1: usize = st + layout.DISP_STATE_N
    let sf2: usize = st + layout.DISP_STATE_UV
    let sf3: usize = st + layout.DISP_STATE_NV
    let sf5: usize = st + layout.DISP_STATE_I
    let sf6: usize = st + layout.DISP_STATE_NT
    let sf7: usize = st + layout.DISP_STATE_TCAP
    let sf8: usize = st + layout.DISP_STATE_HT_SLOTS
    mem.store_usize(sf0, init_P)
    mem.store_usize(sf1, init_N)
    mem.store_usize(sf2, init_U)
    mem.store_i32(sf3, orig_nv)
    mem.store_i32(st + layout.DISP_STATE_VCAP, init_vc)
    mem.store_usize(sf5, out_I0)
    mem.store_i32(sf6, 0)
    mem.store_i32(sf7, tcap0)
    mem.store_usize(sf8, ht_s0)
    mem.store_i64(st + layout.DISP_STATE_HT_CAP, ht_cap0)
    mem.store_i64(st + layout.DISP_STATE_HT_CNT, 0)
    mem.store_i32(st + layout.DISP_STATE_OOM_FLAG, 0)
    let levels = mem.stack(layout.DISP_ORDER_TABLE_SIZE, 8)
    mem.fill(levels, 0, layout.DISP_ORDER_TABLE_SIZE)
    let mapped = tri_has_faces(mesh)
    let ends: usize = if mapped { ffi.lml_alloc(orig_nt as i64 * 4) } else { 0 }
    let nth_r: i32 = ffi.lml_parallel_num_threads()
    let mt_r: bool = nth_r > 1
    var P_fin: usize = 0
    var I_fin: usize = 0
    var nt_fin: i32 = 0
    if mapped && ends == 0 {
        visit_refine_oom = true
    } else if mt_r && (est_tris >= 8192.0) {
        let bfs_ok: i32 = disp_refine_bfs(st, levels, old_I, orig_nv, orig_nt, ctm, edge_length)
        if bfs_ok != 0 {
            let P_bfs: usize = mem.load_usize(sf0)
            let I_bfs: usize = mem.load_usize(sf5)
            let nt_bfs: i32 = mem.load_i32(sf6)
            P_fin = P_bfs
            I_fin = I_bfs
            nt_fin = nt_bfs
        } else {
            visit_refine_oom = true
        }
    } else {
        let old_nt64: i64 = orig_nt as i64
        var ti: i64 = 0
        var P_tri: usize = init_P
        var I_tri: usize = out_I0
        var nt_tri: i32 = 0
        var tc_tri: i32 = tcap0
        var exit_tri_loop: i32 = 0
        loop {
            if ti >= old_nt64 {
                P_fin = P_tri
                I_fin = I_tri
                nt_fin = nt_tri
                exit_tri_loop = 0
                break
            }
            let t3: i64 = ti * 3
            let t3_1: i64 = t3 + 1
            let t3_2: i64 = t3 + 2
            let sv0: i32 = mem.load_i32(old_I + t3 as usize * 4)
            let sv1: i32 = mem.load_i32(old_I + t3_1 as usize * 4)
            let sv2: i32 = mem.load_i32(old_I + t3_2 as usize * 4)
            let ok_sv0: bool = sv0 as u32 < orig_nv as u32
            let ok_sv1: bool = sv1 as u32 < orig_nv as u32
            let ok_sv2: bool = sv2 as u32 < orig_nv as u32
            var P_tri_end: usize = 0
            var I_tri_end: usize = 0
            var nt_tri_end: i32 = 0
            var tc_tri_end: i32 = 0
            if (ok_sv0 && ok_sv1) && ok_sv2 {
                mem.store_i32(stk, sv0)
                mem.store_i32(stk + 4, sv1)
                mem.store_i32(stk + 8, sv2)
                mem.store_i32(stk + 12, 0)
                var sp: i32 = 1
                var P_cur: usize = P_tri
                var I_cur: usize = I_tri
                var nt_cur: i32 = nt_tri
                var tc_cur: i32 = tc_tri
                var exit_dfs_loop: i32 = 0
                loop {
                    if sp <= 0 {
                        P_tri_end = P_cur
                        I_tri_end = I_cur
                        nt_tri_end = nt_cur
                        tc_tri_end = tc_cur
                        exit_dfs_loop = 0
                        break
                    }
                    let sp_pop: i32 = sp - 1
                    let sp64: i64 = sp_pop as u32 as i64
                    let qp0: usize = stk + sp64 as usize * 16
                    let qp1: usize = stk + sp64 as usize * 16 + 4
                    let qp2: usize = stk + sp64 as usize * 16 + 8
                    let qp3: usize = stk + sp64 as usize * 16 + 12
                    let v0: i32 = mem.load_i32(qp0)
                    let v1: i32 = mem.load_i32(qp1)
                    let v2: i32 = mem.load_i32(qp2)
                    let dep: i32 = mem.load_i32(qp3)
                    let p0: rec.Vec3f = codec.read_vec3f(P_cur + v0 as u32 as i64 as usize * layout.VEC3F_SIZE)
                    let p1: rec.Vec3f = codec.read_vec3f(P_cur + v1 as u32 as i64 as usize * layout.VEC3F_SIZE)
                    let p2: rec.Vec3f = codec.read_vec3f(P_cur + v2 as u32 as i64 as usize * layout.VEC3F_SIZE)
                    let edge_index: i32 = disp_split_index(ctm, p0, p1, p2, edge_length)
                    let dep_ok: bool = dep < 32
                    let lim_ok: bool = dep_ok && (sp_pop < 254)
                    var sp_next: i32 = 0
                    var P_next: usize = 0
                    var I_next: usize = 0
                    var nt_next: i32 = 0
                    var tc_next: i32 = 0
                    if edge_index >= 0 && lim_ok {
                        let pick01: bool = edge_index == 0
                        let pick12: bool = edge_index == 1
                        let va0: i32 = if pick12 { v1 } else { v2 }
                        let vb0: i32 = if pick12 { v2 } else { v0 }
                        let vc0: i32 = if pick12 { v0 } else { v1 }
                        let a: i32 = if pick01 { v0 } else { va0 }
                        let b: i32 = if pick01 { v1 } else { vb0 }
                        let c: i32 = if pick01 { v2 } else { vc0 }
                        let vmid: i32 = disp_get_or_split_edge(st, a, b)
                        let vm_bad: bool = vmid < 0
                        if vm_bad {
                            exit_dfs_loop = 1
                            break
                        }
                        let P_sp: usize = mem.load_usize(sf0)
                        let dep1: i32 = dep + 1
                        mem.store_i32(qp0, vmid)
                        mem.store_i32(qp1, b)
                        mem.store_i32(qp2, c)
                        mem.store_i32(qp3, dep1)
                        let sph64: i64 = (sp_pop + 1) as u32 as i64
                        mem.store_i32(stk + sph64 as usize * 16, a)
                        mem.store_i32(stk + sph64 as usize * 16 + 4, vmid)
                        mem.store_i32(stk + sph64 as usize * 16 + 8, c)
                        mem.store_i32(stk + sph64 as usize * 16 + 12, dep1)
                        let sp_p2: i32 = sp_pop + 2
                        sp_next = sp_p2
                        P_next = P_sp
                        I_next = I_cur
                        nt_next = nt_cur
                        tc_next = tc_cur
                    } else {
                        let need_t: bool = nt_cur >= tc_cur
                        var I_em: usize = 0
                        var tc_em: i32 = 0
                        if need_t {
                            mem.store_i32(sf6, nt_cur)
                            let gt_ok: i32 = disp_grow_tris(st)
                            if gt_ok == 0 {
                                exit_dfs_loop = 1
                                break
                            }
                            let I_grow: usize = mem.load_usize(sf5)
                            let tc_grow: i32 = mem.load_i32(sf7)
                            I_em = I_grow
                            tc_em = tc_grow
                        } else {
                            I_em = I_cur
                            tc_em = tc_cur
                        }
                        let eo0: i64 = nt_cur as i64 * 3
                        let eo1: i64 = eo0 + 1
                        let eo2: i64 = eo0 + 2
                        mem.store_i32(I_em + eo0 as usize * 4, v0)
                        mem.store_i32(I_em + eo1 as usize * 4, v1)
                        mem.store_i32(I_em + eo2 as usize * 4, v2)
                        let nt_em: i32 = nt_cur + 1
                        sp_next = sp_pop
                        P_next = P_cur
                        I_next = I_em
                        nt_next = nt_em
                        tc_next = tc_em
                    }
                    sp = sp_next
                    P_cur = P_next
                    I_cur = I_next
                    nt_cur = nt_next
                    tc_cur = tc_next
                }
                if exit_dfs_loop != 0 {
                    exit_tri_loop = 1
                    break
                }
            } else {
                P_tri_end = P_tri
                I_tri_end = I_tri
                nt_tri_end = nt_tri
                tc_tri_end = tc_tri
            }
            if mapped {
                mem.store_i32(ends + ti as usize * 4, nt_tri_end)
            }
            let ti1: i64 = ti + 1
            ti = ti1
            P_tri = P_tri_end
            I_tri = I_tri_end
            nt_tri = nt_tri_end
            tc_tri = tc_tri_end
        }
        if exit_tri_loop != 0 {
            visit_refine_oom = true
        }
    }
    if !visit_refine_oom {
        ffi.lml_free(mem.load_usize(sf8))
        mem.store_usize(sf8, 0)
        I_fin = disp_finish_order(mesh, levels, ends, I_fin, nt_fin)
        if I_fin == 0 {
            visit_refine_oom = true
        }
    }
    disp_free_order(levels, ends)
    if visit_refine_oom {
        let ok_ht: usize = mem.load_usize(sf8)
        let ok_oi: usize = mem.load_usize(sf5)
        let ok_P: usize = mem.load_usize(sf0)
        let ok_N: usize = mem.load_usize(sf1)
        let ok_U: usize = mem.load_usize(sf2)
        ffi.lml_free(ok_ht)
        ffi.lml_free(ok_oi)
        mem.store_usize(mf2, ok_P)
        mem.store_usize(mf3, ok_N)
        mem.store_usize(mf4, ok_U)
        return 0
    }
    ffi.lml_free(old_I)
    let fin_N: usize = mem.load_usize(sf1)
    let fin_U: usize = mem.load_usize(sf2)
    let fin_nv: i32 = mem.load_i32(sf3)
    mem.store_i32(mf0, fin_nv)
    mem.store_i32(mf1, nt_fin)
    mem.store_usize(mf2, P_fin)
    mem.store_usize(mf3, fin_N)
    mem.store_usize(mf4, fin_U)
    mem.store_usize(mf5, I_fin)
    return 1
}

// Stage 2: Parallel texture evaluation P[i] += d * N[i] across all vertices (call on main thread -> all cores.)
pub fn displace_mesh_eval(mesh: usize, textures: usize, disp_tid: i32) {
    let ec: usize = mem.stack(layout.DISP_EVAL_CTX_SIZE, 8)
    let b0: bool = mesh == 0
    if b0 || (textures == 0) {
        return
    }
    let nv: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
    let U: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_UV)
    let ok0: bool = nv > 0
    let ok1: bool = P != 0
    let ok2: bool = N != 0
    let ok3: bool = U != 0
    let c0: bool = ok0 && ok1
    if !(c0 && (ok2 && ok3)) {
        return
    }
    mem.store_usize(ec + layout.DISP_EVAL_CTX_POSITIONS, P)
    mem.store_usize(ec + layout.DISP_EVAL_CTX_NORMALS, N)
    mem.store_usize(ec + layout.DISP_EVAL_CTX_UV, U)
    mem.store_usize(ec + layout.DISP_EVAL_CTX_TEXTURES, textures)
    mem.store_i32(ec + layout.DISP_EVAL_CTX_TEXTURE_ID, disp_tid)
    let nv64: i64 = nv as i64
    if nv64 >= 4096 {
        ffi.lml_parallel_for(0, nv64, 4096, mem.function(disp_eval_worker), ec)
        return
    }
    disp_eval_worker(0, nv64, 0, ec)
}

// Stage 3: Zero N and accumulate unit face normals per triangle (parallelizable across distinct meshes.)
pub fn displace_mesh_accum_normals(mesh: usize) {
    if mesh == 0 {
        return
    }
    let nv: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS)
    let nt: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
    let I: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let ok0: bool = nv > 0
    let ok1: bool = P != 0
    let ok2: bool = N != 0
    let ok3: bool = I != 0
    let c0: bool = ok0 && ok1
    if !(c0 && (ok2 && ok3)) {
        return
    }
    displacement_accum_normals(P, N, nv, I, nt)
}

// Stage 4: Fused parallel normalize(N) + CTM transform(P, N) in a single pass across all cores.
pub fn displace_mesh_norm_xform(mesh: usize, ctm: usize) {
    let nc: usize = mem.stack(layout.DISP_NORM_CTX_SIZE, 8)
    if mesh == 0 {
        return
    }
    let nv: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
    if !(nv > 0) {
        return
    }
    if ctm != 0 {
        disp_apply_ctm(P, N, nv, ctm, true)
        return
    }
    if N == 0 {
        return
    }
    mem.store_usize(nc, N)
    let nv64: i64 = nv as i64
    if nv64 >= 4096 {
        ffi.lml_parallel_for(0, nv64, 4096, mem.function(disp_norm_worker), nc)
        return
    }
    disp_norm_worker(0, nv64, 0, nc)
}

// Apply CTM transform to mesh P/N in parallel (for skipped or OOM meshes)
pub fn displace_mesh_apply_ctm(mesh: usize, ctm: usize) {
    let b0: bool = mesh == 0
    if b0 || (ctm == 0) {
        return
    }
    let nv: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
    disp_apply_ctm(P, N, nv, ctm, false)
}

// Stage 2-4 convenience wrapper for single-mesh finish after pbrt_displace_mesh_refine
fn displace_mesh_finish(mesh: usize, ctm: usize, textures: usize, n_textures: i32, disp_tid: i32, stage1_rc: i32) {
    if stage1_rc != 1 {
        displace_mesh_apply_ctm(mesh, ctm)
        return
    }
    displace_mesh_eval(mesh, textures, disp_tid)
    displace_mesh_accum_normals(mesh)
    displace_mesh_norm_xform(mesh, ctm)
}

// Public entrypoint: Displace a PbrtTriMesh in-place matching pbrt-v4 TriQuadMesh::Displace / Refine.
// If ctm .= null, edge distances are measured in render space (ctm * edge), displacement & normal
// recomputation run in object space (matching pbrt-v4), and final P/N are transformed by ctm.
// If ctm == null, P/N are assumed already in render space.
// Returns 1 on success (or graceful skip), 0 on OOM (leaving original mesh valid and transformed).
pub fn displace_mesh(mesh: usize, ctm: usize, textures: usize, n_textures: i32, disp_tid: i32, edge_length: f32) -> i32 {
    let rc: i32 = displace_mesh_refine(mesh, ctm, textures, n_textures, disp_tid, edge_length)
    displace_mesh_finish(mesh, ctm, textures, n_textures, disp_tid, rc)
    return (rc != 0) as i32
}
