// SPDX-License-Identifier: Apache-2.0
use abi.codec
use abi.layout
use abi.records as rec
use numeric.linalg_shims as lin
use render.bvh
use std.native as mem

fn near(a: rec.Vec3f, b: rec.Vec3f) -> bool {
    let diff = lin.vec3_sub(a, b)
    return lin.vec3_dot(diff, diff) < 1e-10
}

fn hit_frame(tree: usize, p: rec.Vec3f, du: rec.Vec3f, dv: rec.Vec3f, n: rec.Vec3f) -> bool {
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let ro = lin.vec3_make(p.x, p.y, p.z + 1.0)
    let rd = lin.vec3_make(0.0, 0.0, -1.0)
    if bvh.bvh_intersect(tree, ro, rd, 2.0, si) == 0 {
        return false
    }
    let uv = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
    let uncertainty = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
    return uv.x == 0.25 && uv.y == 0.25 && uncertainty.x >= 0.0 && uncertainty.y >= 0.0 && uncertainty.z > 0.0 &&
    near(codec.read_vec3f(si + layout.SURFACE_INTERACTION_P), p) &&
    near(codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO), lin.vec3_make(0.0, 0.0, 1.0)) &&
    near(codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL), n) &&
    near(codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL), n) &&
    near(codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDU), du) &&
    near(codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDV), dv)
}

// A second instance applies the exact inverse to the first hit's entire
// surface interaction. Translation affects the point alone, nonuniform
// scale affects the tangent and normal by different factors.
pub fn round_trip() -> bool {
    let points = mem.stack(3 * 24, 16)
    let uv = mem.stack(3 * 16, 16)
    let indices = mem.stack(12, 4)
    codec.write_vec3f(points, lin.vec3_make(0.0, 0.0, 1.0))
    codec.write_vec3f(points + layout.VEC3F_SIZE, lin.vec3_make(2.0, 0.0, 2.0))
    codec.write_vec3f(points + 2 * layout.VEC3F_SIZE, lin.vec3_make(0.0, 2.0, 1.0))
    codec.write_vec2f(uv, rec.Vec2f { x: 0.0, y: 0.0 })
    codec.write_vec2f(uv + layout.VEC2F_SIZE, rec.Vec2f { x: 1.0, y: 0.0 })
    codec.write_vec2f(uv + 2 * layout.VEC2F_SIZE, rec.Vec2f { x: 0.0, y: 1.0 })
    mem.store_i32(indices, 0)
    mem.store_i32(indices + 4, 1)
    mem.store_i32(indices + 8, 2)
    let mesh = mem.stack(layout.PBRT_TRI_MESH_SIZE, 16)
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: points, normals: 0, uv, indices, mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 })
    let base = mem.stack(layout.PBRT_BVH_SIZE, 16)
    if bvh.bvh_build(base, mesh, 1) == 0 {
        return false
    }
    let shifted = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let nested = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let inst = mem.stack(layout.PBRT_INSTANCE_SIZE, 32)
    let inverse = mem.stack(layout.PBRT_INSTANCE_SIZE, 32)
    mem.fill(inst, 0, layout.PBRT_INSTANCE_SIZE)
    mem.fill(inverse, 0, layout.PBRT_INSTANCE_SIZE)
    mem.store_usize(inst, base)
    mem.store_usize(inverse, shifted)
    let xf = inst + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT
    let inv = inverse + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT
    let s = mem.stack(layout.TRANSFORM_SIZE, 32)
    let t = mem.stack(layout.TRANSFORM_SIZE, 32)
    lin.xform_scale(2.0, 4.0, 0.5, s)
    lin.xform_translate(lin.vec3_make(4.0, -3.0, 2.0), t)
    lin.xform_mul(t, s, xf)
    mem.copy(inv, xf + layout.TRANSFORM_INVERSE, layout.SQUARE_MATRIX4_SIZE)
    mem.copy(inv + layout.TRANSFORM_INVERSE, xf, layout.SQUARE_MATRIX4_SIZE)
    let q = lin.vec3_make(5.0, -1.0, 2.625)
    let p = lin.vec3_make(0.5, 0.5, 1.25)
    var valid = near(lin.mat4_apply_inverse_point(inv, q), p)
    let local = hit_frame(base, p, lin.vec3_make(2.0, 0.0, 1.0), lin.vec3_make(0.0, 2.0, 0.0), lin.vec3_make(-0.4472135955, 0.0, 0.894427191))
    if bvh.bvh_build_ex(shifted, 0, 0, 0, 0, 0, 0, inst, 1, 0) != 0 {
        let world = hit_frame(shifted, q, lin.vec3_make(4.0, 0.0, 0.5), lin.vec3_make(0.0, 8.0, 0.0), lin.vec3_make(-0.1240347346, 0.0, 0.9922778767))
        if bvh.bvh_build_ex(nested, 0, 0, 0, 0, 0, 0, inverse, 1, 0) != 0 {
            let back = hit_frame(nested, p, lin.vec3_make(2.0, 0.0, 1.0), lin.vec3_make(0.0, 2.0, 0.0), lin.vec3_make(-0.4472135955, 0.0, 0.894427191))
            valid = valid && local && world && back
            bvh.bvh_free(nested)
        } else {
            valid = false
        }
        bvh.bvh_free(shifted)
    } else {
        valid = false
    }
    bvh.bvh_free(base)
    return valid
}
