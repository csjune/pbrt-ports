use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use common.check_mapping
use common.check_sampling
use formats.image_io
use integrators.bdpt
use integrators.path
use integrators.wavefront
use integrators.sppm
use integrators.volpath
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.bssrdf
use render.bvh
use render.bxdf
use render.film_camera
use render.light_setup
use render.lights
use render.procedural
use render.ray_interaction
use render.shapes
use render.shapes_ext
use render.spherical_triangle
use scene.lexer
use scene.parser
use scene.scene
use std.native as mem
use tables.fixtures
use tables.rgb2spec_init

fn c_begin(name: usize) {
    mem.store_usize(fixtures.c_name(), name)
    mem.store_i32(fixtures.c_ok(), 1)
}

fn c_check(cond: bool) {
    if cond {
        return
    }
    mem.store_i32(fixtures.c_ok(), 0)
}

fn c_end() {
    let n: usize = mem.load_usize(fixtures.c_name())
    let ok_value: i32 = mem.load_i32(fixtures.c_ok())
    ffi.lml_test_record(n, ok_value)
}

fn check_triangle_tangents(width: f32, z: f32, expected: f32) {
    let positions: usize = mem.stack(36, 16)
    let normals: usize = mem.stack(36, 16)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let b: rec.Vec3f = rec.Vec3f { x: width, y: 0.0 as f32, z }
    codec.write_vec3f(positions, rec.zero_vec3f())
    codec.write_vec3f(positions + 12, b)
    codec.write_vec3f(positions + 24, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 })
    let normal: rec.Vec3f = rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }
    codec.write_vec3f(normals, normal)
    codec.write_vec3f(normals + 12, normal)
    codec.write_vec3f(normals + 24, normal)
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions, normals, uv: 0, indices: fixtures.triangle_light_idx(), mat_id: 0, area_light_base: 0, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 })
    let rd: rec.Vec3f = rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: -1.0 as f32 }
    shapes.tri_fill_si(mesh, 0, 0, rd, 1.0 as f32, 0.5 as f32, 0.25 as f32, 0.25 as f32, si)
    chk_vec3_eq(codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDU), b)
    let ss: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let ts: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDV)
    c_check(ss.x == expected && ts.y == expected)
}

// v4 Triangle::InteractionFromIntersection, including squared lengths
// that overflow or underflow and the 1e16f boundary in double precision.
fn test_triangle_shading_tangents() {
    c_begin(mem.literal("core/triangle_shading_tangents"))
    let tiny: f32 = mem.f32_from_bits(0x0d800000)
    let boundary: f32 = 100000000.0 as f32 + 1.0 as f32
    check_triangle_tangents(7.0 as f32, tiny, 7.0 as f32)
    check_triangle_tangents(tiny, 0.0 as f32, 1.0 as f32)
    check_triangle_tangents(boundary, 0.0 as f32, boundary)
    check_triangle_tangents(100002128.0 as f32, 0.0 as f32, mem.f32_from_bits(0x3f8000b3))
    check_triangle_tangents(mem.f32_from_bits(0x71800000), 0.0 as f32, mem.f32_from_bits(0x499abe15))
    c_end()
}

// Test 1: Watertight triangle + y=0 zero-plane grazing shadow ray non-self-intersection
fn test_tri_zero_plane() {
    let P: usize = mem.stack(48, 16)
    let idx: usize = mem.stack(24, 16)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let stmax: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/tri_intersect_zero_plane"))
    let gs0: rec.SurfaceInteraction = vec.with_surface_interaction_1(rec.zero_surface_interaction(), rec.Vec3f { x: 0.0009765626 as f32, y: 0.0009765626 as f32, z: 0.0009765626 as f32 })
    let gs1: rec.SurfaceInteraction = vec.with_surface_interaction_3(gs0, rec.Vec3f { x: -0.505045 as f32, y: -0.48229957 as f32, z: 0.7157631 as f32 })
    let gs2: rec.SurfaceInteraction = vec.with_surface_interaction_13(gs1, 12)
    let gs3: rec.SurfaceInteraction = vec.with_surface_interaction_14(gs2, 17)
    codec.write_surface_interaction(si, gs3)
    let inRay: rec.Ray = ray_interaction.spawn_ray(si, rec.Vec3f { x: -0.7377847 as f32, y: -0.18910465 as f32, z: -0.6480071 as f32 })
    let outRay: rec.Ray = ray_interaction.spawn_ray(si, rec.Vec3f { x: 0.7377847 as f32, y: 0.18910465 as f32, z: 0.6480071 as f32 })
    chk_vec3_eq(inRay.origin, rec.Vec3f { x: 0.0008399865 as f32, y: 0.00080215646 as f32, z: -0.001190451 as f32 })
    chk_vec3_eq(outRay.origin, rec.Vec3f { x: -0.0008399865 as f32, y: -0.00080215646 as f32, z: 0.001190451 as f32 })
    let gi_ok: bool = inRay.medium == 12
    let go_ok: bool = outRay.medium == 17
    c_check(gi_ok)
    c_check(go_ok)
    mem.store_f32(P, -2.0 as f32)
    mem.store_f32(P + 4, 0.0 as f32)
    mem.store_f32(P + 8, -2.0 as f32)
    mem.store_f32(P + 12, 2.0 as f32)
    mem.store_f32(P + 16, 0.0 as f32)
    mem.store_f32(P + 20, -2.0 as f32)
    mem.store_f32(P + 24, 2.0 as f32)
    mem.store_f32(P + 28, 0.0 as f32)
    mem.store_f32(P + 32, 2.0 as f32)
    mem.store_f32(P + 36, -2.0 as f32)
    mem.store_f32(P + 40, 0.0 as f32)
    mem.store_f32(P + 44, 2.0 as f32)
    mem.store_i32(idx, 0)
    mem.store_i32(idx + 4, 2)
    mem.store_i32(idx + 8, 1)
    mem.store_i32(idx + 12, 0)
    mem.store_i32(idx + 16, 3)
    mem.store_i32(idx + 20, 2)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, 4)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, 2)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, P)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, 0)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, 0)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, idx)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, 0)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, 0)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, -1)
    let ro: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.5 as f32, 4.0 as f32)
    let rd0: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, -1.5 as f32, -5.75 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_normalize(rd0)
    let h0: i32 = shapes.tri_intersect(mesh, 0, 0, ro, rd, 100.0 as f32, si)
    c_check(h0 == 1)
    let lt: rec.Vec3f = linalg_shims.vec3_make(1.25 as f32, 2.375 as f32, 1.75 as f32)
    let sr: rec.Ray = ray_interaction.spawn_ray_to(si, lt, stmax)
    let sro: rec.Vec3f = sr.origin
    let srd: rec.Vec3f = sr.direction
    let stm: f32 = mem.load_f32(stmax)
    c_check(stm == 0.9998999834060669 as f32)
    let self0: i32 = shapes.tri_intersect_p(mesh, 0, sro, srd, stm)
    let self1: i32 = shapes.tri_intersect_p(mesh, 1, sro, srd, stm)
    let no_self0: bool = self0 == 0
    let no_self1: bool = self1 == 0
    c_check(no_self0)
    c_check(no_self1)
    let exact: i32 = shapes.tri_intersect(mesh, 0, 0, rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: -1.0 as f32 }, rec.Vec3f { x: 0.0 as f32, y: -1.0 as f32, z: 0.0 as f32 }, 100.0 as f32, si)
    c_check(exact == 1)
    let err_value: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
    let bound_ok: bool = err_value.x == 9.23872e-7 as f32
    let plane_exact: bool = err_value.y == 0.0 as f32
    c_check(bound_ok)
    c_check(plane_exact)
    let rd_up: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let hm: i32 = shapes.tri_intersect_p(mesh, 0, ro, rd_up, 100.0 as f32)
    c_check(hm == 0)
    c_end()
}

// After scaling x by two, the rounded products of the normals cancel.
// The compensated normal dot used by FaceForward is negative.
fn test_instance_normal_sign() {
    c_begin(mem.literal("core/instance_normal_sign"))
    let mesh = mem.stack(layout.PBRT_TRI_MESH_SIZE, 16)
    let blas = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let tlas = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let inst = mem.stack(layout.PBRT_INSTANCE_SIZE, 16)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let p = mem.stack(36, 16)
    let n = mem.stack(36, 16)
    codec.write_vec3f(p, rec.zero_vec3f())
    codec.write_vec3f(p + layout.VEC3F_SIZE, linalg_shims.vec3_make(8.0, -6.0, 0.0))
    codec.write_vec3f(p + 2 as usize * layout.VEC3F_SIZE, linalg_shims.vec3_make(0.0, 0.0, -1.0))
    for i in 0..3 {
        codec.write_vec3f(n + i as usize * layout.VEC3F_SIZE, linalg_shims.vec3_make(16.0, -3.0, 0.0))
    }
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: p, normals: n, uv: 0, indices: fixtures.inst_idx(), mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 })
    let built = bvh.bvh_build(blas, mesh, 1) != 0
    c_check(built)
    if built {
        codec.write_pbrt_instance(inst, rec.zero_pbrt_instance())
        mem.store_usize(inst, blas)
        linalg_shims.xform_scale(2.0, 1.0, 1.0, inst + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT)
        let wrapped = bvh.bvh_build_ex(tlas, 0, 0, 0, 0, 0, 0, inst, 1, 0) != 0
        c_check(wrapped)
        if wrapped {
            let ro = linalg_shims.vec3_make(4.0, 4.0, -0.25)
            let rd = linalg_shims.vec3_make(0.0, -1.0, 0.0)
            let hit = bvh.bvh_intersect(tlas, ro, rd, 8.0, si) != 0
            c_check(hit)
            if hit {
                let ng = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
                let ns = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                c_check(ng.x > 0.0 && ng.y > 0.0)
                c_check(ns.x < 0.0 && ns.y > 0.0)
            }
            bvh.bvh_free(tlas)
        }
        bvh.bvh_free(blas)
    }
    c_end()
}

// Even an identity instance must enclose the transformed hit.
fn test_instance_hit_bounds(mirror: bool, sz: f32) {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 16)
    let blas: usize = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let tlas: usize = mem.stack(layout.PBRT_BVH_SIZE, 16)
    let inst: usize = mem.stack(layout.PBRT_INSTANCE_SIZE, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let name: usize = if sz > 1.0 { mem.literal("core/instance_scaled") } else if mirror { mem.literal("core/instance_mirror") } else { mem.literal("core/instance_hit_bounds") }
    c_begin(name)
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: fixtures.inst_coords(), normals: 0, uv: 0, indices: fixtures.inst_idx(), mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 })
    let brc: i32 = bvh.bvh_build(blas, mesh, 1)
    let built: bool = brc != 0
    c_check(built)
    if built {
        codec.write_pbrt_instance(inst, rec.zero_pbrt_instance())
        mem.store_usize(inst, blas)
        let sx: f32 = if mirror { -1.0 as f32 } else { 1.0 as f32 }
        linalg_shims.xform_scale(sx, 1.0 as f32, sz, inst + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT)
        mem.store_usize(inst + layout.PBRT_INSTANCE_MOTION, 0)
        mem.store_i32(inst + layout.PBRT_INSTANCE_SWAPS_HANDEDNESS, mirror as i32)
        let trc: i32 = bvh.bvh_build_ex(tlas, 0, 0, 0, 0, 0, 0, inst, 1, 0)
        let ok_value: bool = trc != 0
        c_check(ok_value)
        if ok_value {
            let ro: rec.Vec3f = linalg_shims.vec3_make(sx * 0.25 as f32, 0.25 as f32, sz * 2.0)
            let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -sz)
            let any_value: i32 = bvh.bvh_intersect_p(tlas, ro, rd, 8.0 as f32)
            c_check(any_value != 0)
            let near: i32 = bvh.bvh_intersect_p(tlas, ro, rd, 0.5 as f32)
            c_check(near == 0)
            let hit: i32 = bvh.bvh_intersect(tlas, ro, rd, 8.0 as f32, si)
            let found: bool = hit != 0
            c_check(found)
            if found {
                let next: f32 = ffi.lml_next_float_up(1.0 as f32)
                let ulp: f32 = next - 1.0 as f32
                let want_e: f32 = 6.75 as f32 * ulp * sz
                let t: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
                let e: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_ERROR + layout.VEC3F_Z)
                let same_t: bool = t == 1.0
                let same_e: bool = e == want_e
                c_check(same_t)
                c_check(same_e)
                let nz: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_NORMAL + layout.VEC3F_Z)
                c_check(nz == 1.0 as f32)
                let before = ffi.lml_next_float_down(t)
                c_check(bvh.bvh_intersect_p(tlas, ro, rd, t) == 1)
                c_check(bvh.bvh_intersect_p(tlas, ro, rd, before) == 0)
                // Non-unit scale shifts both origins. Both shifts must be restored.
                let nested = mem.stack(layout.PBRT_BVH_SIZE, 16)
                let outer = mem.stack(layout.PBRT_INSTANCE_SIZE, 16)
                codec.write_pbrt_instance(outer, rec.zero_pbrt_instance())
                mem.store_usize(outer, tlas)
                linalg_shims.xform_scale(1.0, 1.0, sz, outer + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT)
                let nested_ok = bvh.bvh_build_ex(nested, 0, 0, 0, 0, 0, 0, outer, 1, 0) != 0
                c_check(nested_ok)
                if nested_ok {
                    let no = linalg_shims.vec3_make(ro.x, ro.y, ro.z * sz)
                    let nd = linalg_shims.vec3_make(rd.x, rd.y, rd.z * sz)
                    c_check(bvh.bvh_intersect(nested, no, nd, 1.0, si) != 0)
                    c_check(mem.load_f32(si + layout.SURFACE_INTERACTION_T) == 1.0)
                    c_check(bvh.bvh_intersect_p(nested, no, nd, before) == 0)
                    c_check(bvh.bvh_intersect_p(nested, no, nd, 1.0) != 0)
                    c_check(bvh.bvh_intersect(nested, no, nd, before, si) == 0)
                    bvh.bvh_free(nested)
                }
            }
            bvh.bvh_free(tlas)
        }
        bvh.bvh_free(blas)
    }
    c_end()
}

fn test_bvh() {
    let P: usize = mem.stack(72, 16)
    let idx: usize = mem.stack(24, 16)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE)
    let bvh_2: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    c_begin(mem.literal("core/bvh_build_and_traverse"))
    bvh.bvh_build(bvh_2, 0, 0)
    let ro0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let rd0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let he: i32 = bvh.bvh_intersect(bvh_2, ro0, rd0, 100.0 as f32, si)
    c_check(he == 0)
    bvh.bvh_free(bvh_2)
    mem.store_f32(P, -1.0 as f32)
    mem.store_f32(P + 4, -1.0 as f32)
    mem.store_f32(P + 8, 1.0 as f32)
    mem.store_f32(P + 12, 1.0 as f32)
    mem.store_f32(P + 16, -1.0 as f32)
    mem.store_f32(P + 20, 1.0 as f32)
    mem.store_f32(P + 24, 0.0 as f32)
    mem.store_f32(P + 28, 1.0 as f32)
    mem.store_f32(P + 32, 1.0 as f32)
    mem.store_f32(P + 36, -1.0 as f32)
    mem.store_f32(P + 40, -1.0 as f32)
    mem.store_f32(P + 44, -1.0 as f32)
    mem.store_f32(P + 48, 1.0 as f32)
    mem.store_f32(P + 52, -1.0 as f32)
    mem.store_f32(P + 56, -1.0 as f32)
    mem.store_f32(P + 60, 0.0 as f32)
    mem.store_f32(P + 64, 1.0 as f32)
    mem.store_f32(P + 68, -1.0 as f32)
    mem.store_i32(idx, 0)
    mem.store_i32(idx + 4, 1)
    mem.store_i32(idx + 8, 2)
    mem.store_i32(idx + 12, 3)
    mem.store_i32(idx + 16, 4)
    mem.store_i32(idx + 20, 5)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, 6)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, 2)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, P)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, 0)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, 0)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, idx)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, 0)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, 0)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, -1)
    let edgeRay: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, -2.0 as f32, -9.0 as f32)
    let shearRay: rec.Vec3f = linalg_shims.vec3_make(-2.0 as f32, -3.0 as f32, -13.0 as f32)
    let scalarHit: i32 = shapes.tri_intersect(mesh, 0, 0, ro0, edgeRay, 100.0 as f32, si)
    c_check(scalarHit == 1)
    let scalarX: f32 = mem.load_f32(si)
    c_check(scalarX == 0.88888884 as f32)
    let brc_1: i32 = bvh.bvh_build(bvh_2, mesh, 1)
    c_check(brc_1 != 0)
    let hb: i32 = bvh.bvh_intersect(bvh_2, ro0, rd0, 100.0 as f32, si)
    c_check(hb == 1)
    let th: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
    let adt: f32 = ffi.fabs_f32(th - 4.0 as f32)
    c_check(adt < 0.001 as f32)
    let edgeHit: i32 = bvh.bvh_intersect(bvh_2, ro0, edgeRay, 100.0 as f32, si)
    c_check(edgeHit == 1)
    let edgeX: f32 = mem.load_f32(si)
    c_check(edgeX == scalarX)
    let shearHit: i32 = bvh.bvh_intersect(bvh_2, ro0, shearRay, 100.0 as f32, si)
    c_check(shearHit == 1)
    let shearX: f32 = mem.load_f32(si)
    c_check(shearX == -0.6153846 as f32)
    let hp: i32 = bvh.bvh_intersect_p(bvh_2, ro0, rd0, 5.0 as f32)
    c_check(hp == 1)
    let hp_s: i32 = bvh.bvh_intersect_p(bvh_2, ro0, rd0, 3.0 as f32)
    c_check(hp_s == 0)
    bvh.bvh_free(bvh_2)
    c_end()
}

// Test 3: All 6 Phase 4 BSDFs (Diffuse, Conductor, Dielectric, DiffTrans, CoatedDiffuse, CoatedConductor)
// Reuse the six unbaked materials below. A rough interface waits until
// the last vertex, a scattering layer is visible immediately, and a black
// replacement or a smooth mirror never creates a visible point.
fn check_sppm_policy(mats: usize, n: rec.Vec3f, wo: rec.Vec3f, lams: rec.F32x4) {
    c_begin(mem.literal("core/sppm_camera_policy"))
    c_check(sppm.roulette_probability(0.96875) == 13421773.0 as f32 / 268435456.0 as f32)
    c_check(sppm.roulette_probability(0.875) == 0.125 as f32)
    c_check(sppm.ray_scale(256, false) == 0.0625 as f32)
    c_check(sppm.ray_scale(256, true) == 1.0 as f32)

    // Even a missing light consumes the same 1D and 2D samples.
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let a = mem.stack(layout.PBRT_SAMPLER_SIZE, 16)
    let b = mem.stack(layout.PBRT_SAMPLER_SIZE, 16)
    mem.fill(sc, 0, layout.PBRT_SCENE_SIZE)
    film_camera.sampler_init(a, 1, 8, 9)
    film_camera.sampler_init(b, 1, 8, 9)
    film_camera.sampler_start_pixel(a, 2, 3, 5, 0)
    film_camera.sampler_start_pixel(b, 2, 3, 5, 0)
    let zero = rec.zero_texture_diffs()
    sppm.sppm_sample_ld(sc, 0, mats, 0, lams, a, zero, 0.5)
    let actual = film_camera.sampler_get_1d(a)
    film_camera.sampler_get_1d(b)
    film_camera.sampler_get_2d(b)
    c_check(actual == film_camera.sampler_get_1d(b))
    let dp = rec.Vec3f { x: 1.0 as f32, y: 0.0, z: 0.0 }
    let p = rec.zero_vec3f()
    let uv = rec.zero_vec2f()
    c_check(sppm.visible(mats, 6, 0, 0, p, 0, n, dp, uv, zero, wo, lams, false))
    c_check(!sppm.visible(mats, 6, 1, 0, p, 0, n, dp, uv, zero, wo, lams, false))
    c_check(sppm.visible(mats, 6, 1, 0, p, 0, n, dp, uv, zero, wo, lams, true))
    c_check(sppm.visible(mats, 6, 2, 0, p, 0, n, dp, uv, zero, wo, lams, true))
    c_check(sppm.visible(mats, 6, 3, 0, p, 0, n, dp, uv, zero, wo, lams, false))
    c_check(sppm.visible(mats, 6, 4, 0, p, 0, n, dp, uv, zero, wo, lams, false))
    c_check(sppm.visible(mats, 6, 5, 0, p, 0, n, dp, uv, zero, wo, lams, false))
    let metal = mats + layout.PBRT_MATERIAL_SIZE
    mem.store_f32(metal + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.0)
    mem.store_f32(metal + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.0)
    c_check(!sppm.visible(mats, 6, 1, 0, p, 0, n, dp, uv, zero, wo, lams, true))
    bxdf.diffuse_spectrum(mats, rec.zero_f32x4())
    c_check(!sppm.visible(mats, 6, 0, 0, p, 0, n, dp, uv, zero, wo, lams, true))
    c_end()
}

fn test_diffuse_sampling_flags() {
    c_begin(mem.literal("core/diffuse_sampling_flags"))
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    let prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let n = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let dp = linalg_shims.vec3_make(1.0, 0.0, 0.0)
    let u = rec.Vec2f { x: 0.5, y: 0.5 }
    let black = rec.zero_f32x4()
    bxdf.diffuse_spectrum(mat, black)
    let ready = bxdf.bsdf_prepare(mat, 0, 0, rec.zero_vec3f(), 0, n, dp, rec.zero_vec2f(), rec.zero_texture_diffs(), n, black, 0, prep)
    c_check(ready != 0)
    if ready != 0 {
        let raw = bxdf.bsdf_sample_diff_reg(mat, 0, 0, rec.zero_vec3f(), 0, n, dp, rec.zero_vec2f(), rec.zero_texture_diffs(), n, 0.5, u, black, 0, 0)
        let cached = bxdf.bsdf_prepared_sample(prep, n, dp, 0.5, u, black, 0)
        c_check(raw.flags == 0 && cached.flags == 0)
        c_check(raw.pdf == 0.0 && cached.pdf == 0.0)
        // Both spectra empty suppress the direct-light dimensions. Either
        // spectrum alone can be sufficient, even with one nonzero wavelength.
        c_check(!bxdf.bsdf_should_sample_direct(true, prep))
        let r = prep + layout.PBRT_PREPARED_BSDF_SPEC0
        let t = prep + layout.PBRT_PREPARED_BSDF_SPEC1
        let dim = rec.F32x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.25 }
        codec.write_f32x4(r, dim)
        c_check(bxdf.bsdf_should_sample_direct(true, prep))
        c_check(!bxdf.bsdf_should_sample_direct(false, prep))
        mem.store_i32(prep + layout.PBRT_PREPARED_BSDF_KIND, 3)
        codec.write_f32x4(r, black)
        codec.write_f32x4(t, black)
        c_check(!bxdf.bsdf_should_sample_direct(true, prep))
        codec.write_f32x4(t, dim)
        c_check(bxdf.bsdf_should_sample_direct(true, prep))
        c_check(bxdf.bsdf_should_sample_direct(true, 0))
    }
    c_end()
}

fn test_bsdf_all6() {
    let mats: usize = ffi.lml_alloc_zero((layout.PBRT_MATERIAL_SIZE * 6) as i64)
    c_begin(mem.literal("core/bsdf_6_materials"))
    let r_col: rec.Vec3f = linalg_shims.vec3_make(0.75 as f32, 0.25 as f32, 0.125 as f32)
    let t_col: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.5 as f32, 0.5 as f32)
    let a_col: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.25 as f32, 0.25 as f32)
    let c_eta: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.875 as f32, 1.5 as f32)
    let c_k: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 2.5 as f32, 2.0 as f32)
    var mi: i32 = 0
    loop {
        let mp: usize = mats + mi as i64 as usize * layout.PBRT_MATERIAL_SIZE
        mem.store_i32(mp + layout.PBRT_MATERIAL_KIND, mi)
        mem.store_i32(mp + layout.PBRT_MATERIAL_TEXTURE0, -1)
        mem.store_i32(mp + layout.PBRT_MATERIAL_TEXTURE1, -1)
        mem.store_i32(mp + layout.PBRT_MATERIAL_TEXTURE2, -1)
        let is_c1: bool = mi == 1
        let is_cond: bool = is_c1 || (mi == 5)
        let v4: rec.Vec3f = if is_cond { c_eta } else { r_col }
        let v5: rec.Vec3f = if is_cond { c_k } else { t_col }
        codec.write_vec3f(mp + layout.PBRT_MATERIAL_RGB0, v4)
        codec.write_vec3f(mp + layout.PBRT_MATERIAL_RGB1, v5)
        codec.write_vec3f(mp + layout.PBRT_MATERIAL_RGB2, a_col)
        mem.store_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.125 as f32)
        mem.store_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.125 as f32)
        mem.store_f32(mp + layout.PBRT_MATERIAL_ETA, 1.5 as f32)
        mem.store_f32(mp + layout.PBRT_MATERIAL_PARAM0, 0.03125 as f32)
        mem.store_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS, 1)
        let mi1: i32 = mi + 1
        if !(mi1 < 6) {
            break
        }
        mi = mi1
    }
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.875 as f32, 0.25 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let wi0: rec.Vec3f = linalg_shims.vec3_make(-0.25 as f32, 0.875 as f32, -0.25 as f32)
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(wi0)
    let uv: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32)
    let u2: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.75 as f32 }, 0.75 as f32)
    var k: i32 = 0
    loop {
        let f: rec.F32x4 = bxdf.bsdf_f(mats, k, 0, ns, uv, wo, wi, lams)
        c_check(f.x >= 0.0 as f32)
        let pdf: f32 = bxdf.bsdf_pdf(mats, k, ns, wo, wi)
        c_check(pdf > 0.0 as f32)
        var si_m: i32 = 0
        var n_val: i32 = 0
        var n_val1: i32 = 0
        loop {
            let bs: rec.BSDFSample = bxdf.bsdf_sample(mats, k, 0, ns, uv, wo, (si_m as f32 + 0.5 as f32) / 16.0 as f32, u2, lams)
            let bs_fl: i32 = bs.flags
            let sp_ok: bool = bs.pdf > 0.0 as f32
            let v_s: bool = sp_ok && (bs_fl != 0)
            n_val1 = n_val + v_s as i32
            let chk_p: bool = v_s && (k >= 4)
            c_check(if chk_p { (bs_fl & 8) != 0 } else { true })
            let si_m1: i32 = si_m + 1
            if !(si_m1 < 16) {
                break
            }
            si_m = si_m1
            n_val = n_val1
        }
        c_check(n_val1 > 0)
        let k1: i32 = k + 1
        if !(k1 < 6) {
            break
        }
        k = k1
    }
    c_end()
    check_sppm_policy(mats, ns, wo, lams)
    ffi.lml_free(mats)
}

// Test 4: All 7 samplers + ZSobol base-4 decorrelation check
fn test_samplers() {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    c_begin(mem.literal("core/samplers_zsobol_decorr"))
    var k: i32 = 0
    loop {
        film_camera.sampler_init(samp, k, 32, 0)
        film_camera.sampler_start_pixel(samp, 7, 13, 5, 0)
        let u1: f32 = film_camera.sampler_get_1d(samp)
        let u2: rec.Vec2f = film_camera.sampler_get_2d(samp)
        let u2x: f32 = u2.x
        let u2y: f32 = u2.y
        let ok1a: bool = u1 >= 0.0 as f32
        let ok1b: bool = u1 < 1.0 as f32
        let ok2a: bool = u2x >= 0.0 as f32
        let ok2b: bool = u2x < 1.0 as f32
        let ok3a: bool = u2y >= 0.0 as f32
        let ok3b: bool = u2y < 1.0 as f32
        let ok1: bool = ok1a && ok1b
        let ok2: bool = ok2a && ok2b
        let ok3: bool = ok3a && ok3b
        c_check((ok1 && ok2) && ok3)
        let k1: i32 = k + 1
        if !(k1 < 7) {
            break
        }
        k = k1
    }
    film_camera.sampler_init(samp, 0, 32, 0)
    var si: i32 = 0
    var cov: f32 = 0.0 as f32
    var cov1: f32 = 0.0
    loop {
        film_camera.sampler_start_pixel(samp, 3, 5, si, 0)
        let a: f32 = film_camera.sampler_get_1d(samp)
        let b: f32 = film_camera.sampler_get_1d(samp)
        let da: f32 = a - 0.5 as f32
        cov1 = cov + (da * (b - 0.5 as f32))
        let si1: i32 = si + 1
        if !(si1 < 32) {
            break
        }
        si = si1
        cov = cov1
    }
    let acov: f32 = ffi.fabs_f32(cov1 / 32.0 as f32)
    c_check(acov < 0.0625 as f32)
    c_end()
}

// Test 5: Filter + RGBFilm splatting & image conversion
fn test_film_filter() {
    let flt: usize = mem.stack(layout.PBRT_FILTER_SIZE, 8)
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let w_a: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/film_filter_splat"))
    film_camera.filter_init_default(flt)
    let u: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32)
    film_camera.filter_sample(flt, u, w_a)
    let fw: f32 = mem.load_f32(w_a)
    c_check(fw > 0.0 as f32)
    let sample: rec.Vec2f = film_camera.filter_sample(flt, rec.Vec2f { x: 0.29492188 as f32, y: 0.8535156 as f32 }, w_a)
    let raster_w: f32 = mem.load_f32(w_a)
    c_check(sample.x == -0.264448643 as f32)
    c_check(sample.y == 0.513703585 as f32)
    c_check(raster_w == 0.942309797 as f32)
    let rc: i32 = film_camera.film_init(film, 4, 4, 0, 0, 4, 4, mem.f32_from_bits(0x7f800000), flt)
    c_check(rc != 0)
    let L: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, 1.0 as f32)
    var si_f: i32 = 0
    loop {
        let swl: rec.SampledWavelengths = spectrum.swl_sample_visible((si_f as f32 + 0.5 as f32) / 16.0 as f32)
        film_camera.film_add_sample(film, 2, 2, L, swl, 1.0 as f32)
        let si_f1: i32 = si_f + 1
        if !(si_f1 < 16) {
            break
        }
        si_f = si_f1
    }
    let rc2: i32 = film_camera.film_to_image(film, 1.0 as f32, img)
    c_check(rc2 != 0)
    let r: f32 = ffi.lml_img_get_channel(img, 2, 2, 0, 0)
    let g: f32 = ffi.lml_img_get_channel(img, 2, 2, 1, 0)
    let b: f32 = ffi.lml_img_get_channel(img, 2, 2, 2, 0)
    let r_ok: bool = r > 0.5 as f32
    let g_ok: bool = g > 0.5 as f32
    let b_ok: bool = b > 0.5 as f32
    c_check(r_ok)
    c_check(g_ok)
    c_check(b_ok)
    ffi.lml_img_free(img)
    film_camera.film_free(film)
    c_end()
}

fn test_compact_meshes() {
    var visit_fail: bool = false
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let refs: usize = mem.stack(672, 4)
    let hit: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    let origins: usize = mem.stack(48, 4)
    codec.write_vec3f_array4(origins, rec.Vec3fArray4 { item0: rec.Vec3f { x: -1.0 as f32, y: 0.25 as f32, z: 0.0 as f32 }, item1: rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, item2: rec.Vec3f { x: 0.0 as f32, y: -1.5 as f32, z: 0.0 as f32 }, item3: rec.Vec3f { x: 1.25 as f32, y: -1.5 as f32, z: 0.0 as f32 } })
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let size: i64 = layout.SURFACE_INTERACTION_SIZE as i64
    c_begin(mem.literal("Core: compact opaque, alpha and instanced triangles; retain emitter"))
    scene.scene_init(sc)
    let parsed: i32 = parser.parse_scene_file(mem.literal("tests/data/compact-meshes.pbrt"), sc)
    if parsed != 0 {
        let ok_value: i32 = scene.scene_finalize(sc)
        let ready: bool = ok_value != 0
        let n: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
        let three: bool = n == 3
        let proto: usize = scene.scene_find_proto(sc, mem.literal("tri"))
        let has_proto: bool = proto != 0
        if (ready && three) && has_proto {
            let proto_mesh: usize = mem.load_usize(proto + layout.PBRT_PROTO_MESHES)
            let proto_pp: usize = proto_mesh + layout.PBRT_TRI_MESH_POSITIONS
            let before: usize = mem.load_usize(proto_pp)
            c_check(before != 0)
            let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
            let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
            let opaque: usize = meshes + layout.PBRT_TRI_MESH_POSITIONS
            let alpha: usize = meshes + layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_POSITIONS
            let emitter: usize = meshes + 2 as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_POSITIONS
            let light: usize = mem.load_usize(emitter)
            let flags: i32 = mem.load_i32(meshes + layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
            c_check(flags as u32 > 1 as u32)
            var i: i32 = 0
            loop {
                let ref: usize = refs + i as usize * layout.SURFACE_INTERACTION_SIZE
                let o: rec.Vec3f = codec.read_vec3f(origins + i as usize * layout.VEC3F_SIZE)
                mem.fill(ref, 0, size as usize)
                let r: i32 = bvh.bvh_intersect(bvh_2, o, rd, 10.0 as f32, ref)
                c_check(r == 1)
                let i1: i32 = i + 1
                if !(i1 as u32 < 4 as u32) {
                    break
                }
                i = i1
            }
            scene.scene_compact_meshes(sc)
            scene.scene_compact_meshes(sc)
            let after: usize = mem.load_usize(proto_pp)
            c_check(after == 0)
            let a: usize = mem.load_usize(opaque)
            let b: usize = mem.load_usize(alpha)
            let c: usize = mem.load_usize(emitter)
            let a_ok: bool = a == 0
            let b_ok: bool = b == 0
            let c_ok: bool = c == light
            let live: bool = c != 0
            c_check(a_ok)
            c_check(b_ok)
            c_check(c_ok)
            c_check(live)
            var j: i32 = 0
            loop {
                let expected: usize = refs + j as usize * layout.SURFACE_INTERACTION_SIZE
                let ro: rec.Vec3f = codec.read_vec3f(origins + j as usize * layout.VEC3F_SIZE)
                mem.fill(hit, 0, size as usize)
                let h: i32 = bvh.bvh_intersect(bvh_2, ro, rd, 10.0 as f32, hit)
                let shadow: i32 = bvh.bvh_intersect_p(bvh_2, ro, rd, 10.0 as f32)
                let hit_ok: bool = h == 1
                let shadow_ok: bool = shadow == 1
                c_check(hit_ok)
                c_check(shadow_ok)
                var k: i64 = 0
                loop {
                    let vx: i32 = mem.load_i32(expected + k as usize)
                    let vy: i32 = mem.load_i32(hit + k as usize)
                    c_check(vx == vy)
                    let k1: i64 = k + 4
                    if !(k1 as u64 < size as u64) {
                        break
                    }
                    k = k1
                }
                let j1: i32 = j + 1
                if !(j1 as u32 < 4 as u32) {
                    break
                }
                j = j1
            }
        } else {
            visit_fail = true
        }
    } else {
        visit_fail = true
    }
    if visit_fail {
        c_check(false)
    }
    scene.scene_free(sc)
    c_end()
}

// The probe camera is at (3,4,5) looking along +X. Its offset distinguishes
// World from CameraWorld. The forward axis distinguishes Camera from both.
fn check_render_space(path: usize, initial: i32, expected: i32) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let parsed = if initial < 0 {
        parser.parse_scene_file(path, sc)
    } else {
        parser.parse_scene_in_space(path, sc, initial)
    }
    c_check(parsed != 0)
    if parsed != 0 {
        let camera = sc + layout.PBRT_SCENE_CAMERA
        let origin = codec.read_vec3f(camera + layout.PBRT_CAMERA_RENDER_ORIGIN)
        let matrix = camera + layout.PBRT_CAMERA_RENDER_FROM_CAMERA + layout.TRANSFORM_MATRIX
        let position = linalg_shims.mat4_apply_point(matrix, rec.zero_vec3f())
        let forward = linalg_shims.mat4_apply_vec(matrix, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 })
        if expected == parser.RENDER_WORLD {
            c_check(origin.x == 0.0 && position.x == 3.0)
        } else {
            c_check(origin.x == 3.0 && position.x == 0.0)
        }
        if expected == parser.RENDER_CAMERA {
            c_check(forward.x == 0.0 && forward.z == 1.0)
        } else {
            c_check(forward.x == 1.0 && forward.z == 0.0)
        }
    }
    scene.scene_free(sc)
}

fn test_render_space() {
    c_begin(mem.literal("core/render_coordinate_system"))
    let path = mem.literal("build/test_tmp/render-space.pbrt")
    c_check(parser.render_space_for_name(mem.literal("Camera")) < 0)
    c_check(parser.render_space_for_name(mem.literal("")) < 0)
    c_check(scene_files.write_text(path, mem.literal("LookAt 3 4 5  4 4 5  0 1 0\nCamera \"perspective\"\nFilm \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\n")) != 0)
    check_render_space(path, -1, parser.RENDER_CAMERA_WORLD)
    check_render_space(path, parser.render_space_for_name(mem.literal("camera")), parser.RENDER_CAMERA)
    check_render_space(path, parser.render_space_for_name(mem.literal("world")), parser.RENDER_WORLD)
    check_render_space(path, parser.render_space_for_name(mem.literal("cameraworld")), parser.RENDER_CAMERA_WORLD)
    c_check(scene_files.write_text(path, mem.literal("Option \"rendercoordsys\" \"world\"\nLookAt 3 4 5  4 4 5  0 1 0\nCamera \"perspective\"\nFilm \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\n")) != 0)
    check_render_space(path, parser.RENDER_CAMERA, parser.RENDER_WORLD)
    c_check(scene_files.write_text(path, mem.literal("LookAt 3 4 5  4 4 5  0 1 0\nCamera \"perspective\"\nOption \"rendercoordsys\" \"world\"\nFilm \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\n")) != 0)
    check_render_space(path, parser.RENDER_CAMERA, parser.RENDER_CAMERA)
    ffi.lml_fs_remove(path)
    c_end()
}

// v4 snapshots each medium's transform when the medium is declared.
// A later Option is used by the next Camera and leaves older snapshots intact.
fn test_render_space_declarations() {
    c_begin(mem.literal("core/render_coordinate_declarations"))
    let path = mem.literal("build/test_tmp/render-declarations.pbrt")
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let probe = mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nMakeNamedMedium \"before\" \"string type\" \"homogeneous\"\nTranslate -3 0 0\nCamera \"perspective\"\nIdentity\nMakeNamedMedium \"first\" \"string type\" \"homogeneous\"\nOption \"rendercoordsys\" \"world\"\nMakeNamedMedium \"between\" \"string type\" \"homogeneous\"\nTranslate -4 0 0\nCamera \"perspective\"\nIdentity\nMakeNamedMedium \"last\" \"string type\" \"homogeneous\"\nWorldBegin\n")
    c_check(scene_files.write_text(path, probe) != 0)
    scene.scene_init(sc)
    let parsed = parser.parse_scene_in_space(path, sc, parser.RENDER_CAMERA_WORLD)
    let count = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    c_check(parsed != 0 && count == 4)
    if parsed != 0 && count == 4 {
        let media = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
        for i in 0..4 {
            let medium = media + i as usize * layout.PBRT_MEDIUM_SIZE
            let matrix = medium + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM + layout.TRANSFORM_MATRIX
            let offset = linalg_shims.mat4_apply_point(matrix, rec.zero_vec3f())
            if i == 1 || i == 2 {
                c_check(offset.x == -3.0)
            } else {
                c_check(offset.x == 0.0)
            }
        }
    }
    scene.scene_free(sc)
    c_check(scene_files.write_text(path, mem.literal("Translate -3 0 0\nFilm \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\n")) != 0)
    scene.scene_init(sc)
    c_check(parser.parse_scene_in_space(path, sc, parser.RENDER_CAMERA) != 0)
    let camera = sc + layout.PBRT_SCENE_CAMERA
    let origin = codec.read_vec3f(camera + layout.PBRT_CAMERA_RENDER_ORIGIN)
    let position = linalg_shims.mat4_apply_point(camera + layout.PBRT_CAMERA_RENDER_FROM_CAMERA + layout.TRANSFORM_MATRIX, rec.zero_vec3f())
    c_check(origin.x == 0.0 && position.x == 0.0)
    scene.scene_free(sc)
    ffi.lml_fs_remove(path)
    c_end()
}

// Test 6: .pbrt parser + LightBVH PMF sum + end-to-end 8x8 PathIntegrator render
fn test_parser_path_e2e() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    c_begin(mem.literal("core/parser_and_path_e2e_8x8"))
    let wrc: i32 = scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_mini.pbrt"), mem.literal("LookAt 0 1 3  0 1 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"zsobol\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 4 \"string lightsampler\" \"bvh\"\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0 2.5 1.5 ] \"rgb I\" [ 12 12 12 ]\nLightSource \"infinite\" \"rgb L\" [ 0.2 0.2 0.2 ]\nMaterial \"diffuse\" \"rgb reflectance\" [ 0.7 0.5 0.3 ]\nShape \"trianglemesh\" \"point3 P\" [ -2 0 -2 2 0 -2 2 3 -2 -2 3 -2 ] \"integer indices\" [ 0 1 2 0 2 3 ]\n"))
    c_check(wrc != 0)
    scene.scene_init(sc)
    let prc: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_mini.pbrt"), sc)
    c_check(prc != 0)
    let frc: i32 = scene.scene_finalize(sc)
    c_check(frc != 0)
    check_first_bounce_dimensions(sc)
    let ls_p: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let qpt: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, -1.875 as f32)
    let pmf0: f32 = lights.light_sampler_pmf(ls_p, qpt, rec.zero_vec3f(), 0)
    let pmf1: f32 = lights.light_sampler_pmf(ls_p, qpt, rec.zero_vec3f(), 1)
    let adp: f32 = ffi.fabs_f32((pmf0 + pmf1) - 1.0 as f32)
    c_check(adp < 0.01 as f32)
    path.render_path_film(sc)
    let irc: i32 = film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0 as f32, img)
    c_check(irc != 0)
    let cr: f32 = ffi.lml_img_get_channel(img, 4, 4, 0, 0)
    let cg: f32 = ffi.lml_img_get_channel(img, 4, 4, 1, 0)
    let cb: f32 = ffi.lml_img_get_channel(img, 4, 4, 2, 0)
    let ok_a: bool = cr > 0.0625 as f32
    let ok_b: bool = cr < 10.0 as f32
    let ok_c: bool = cr > cg
    let ok_d: bool = cg > cb
    let ok_e: bool = cb > 0.03125 as f32
    c_check(ok_a)
    c_check(ok_b)
    c_check(ok_c)
    c_check(ok_d)
    c_check(ok_e)
    ffi.lml_img_free(img)
    scene.scene_free(sc)
    c_end()
}

fn test_spline_order() {
    let cdf: usize = mem.stack(32, 8)
    let f: usize = mem.stack(4, 8)
    let pdf: usize = mem.stack(4, 8)
    c_begin(mem.literal("core/spline_order"))
    let inv: f32 = bssrdf.invert_catmull_rom(fixtures.spline_x(), fixtures.spline_v(), 4, 0.0078125 as f32)
    bssrdf.integrate_catmull_rom(fixtures.spline_x(), fixtures.spline_f(), 4, cdf)
    bssrdf.integrate_catmull_rom(fixtures.spline_x(), fixtures.spline_f(), 4, cdf + 16)
    let x: f32 = bssrdf.sample_catmull_rom_2d(fixtures.spline_alpha(), 2, fixtures.spline_x(), 4, fixtures.spline_f(), cdf, 0.0 as f32, 0.3125 as f32, f, pdf)
    let y: f32 = mem.load_f32(f)
    let p: f32 = mem.load_f32(pdf)
    c_check(inv == 0.08782059 as f32)
    c_check(x == 0.8361602 as f32)
    c_check(y == 0.29081208 as f32)
    c_check(p == 0.2791796 as f32)
    c_end()
}

// FromXZ(normalize(dpdu), ns) rotates both local axes. For ns = +Z and
// dpdu = +Y, a local +X goes to +Y, and a local +Y goes to -X.
fn test_sw_tangent() {
    let pdf: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/bssrdf_sw_tangent"))
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let du: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 4.0 as f32, 0.0 as f32)
    let tiny: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1e-7 as f32, 0.0 as f32)
    let a: rec.BSDFSample = bssrdf.bssrdf_sw_sample_world(ns, du, rec.Vec2f { x: 0.75 as f32, y: 0.5 as f32 }, 1.5 as f32)
    let b: rec.BSDFSample = bssrdf.bssrdf_sw_sample_world(ns, tiny, rec.Vec2f { x: 0.5 as f32, y: 0.75 as f32 }, 1.5 as f32)
    let wi: rec.Vec3f = a.wi
    let ok_y: bool = c_ex_close(wi.y, 0.5 as f32)
    let ok_z: bool = c_ex_close(wi.z, 0.8660254 as f32)
    let ok_x: bool = c_ex_close(b.wi.x, -0.5 as f32)
    c_check(ok_y)
    c_check(ok_z)
    c_check(ok_x)
    let f: rec.F32x4 = bssrdf.bssrdf_sw_f_and_pdf_world(ns, wi, 1.5 as f32, pdf)
    let p: f32 = mem.load_f32(pdf)
    let sp: f32 = a.pdf
    let v: f32 = f.x
    let expected: bool = c_ex_close(v, 0.7558291 as f32)
    c_check(expected)
    let match_value: bool = c_ex_close(v, a.f.x)
    let prob: bool = c_ex_close(p, sp)
    let ref: bool = c_ex_close(sp, 0.27566445 as f32)
    c_check(match_value)
    c_check(prob)
    c_check(ref)
    c_end()
}

// v4 NormalizedFresnelBxDF at normal incidence. This Float eta has a
// positive normalization factor below 1e-4; no per-lobe floor applies.
fn test_sw_normalization() {
    c_begin(mem.literal("core/bssrdf_sw_normalization"))
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let du: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let a: rec.BSDFSample = bssrdf.bssrdf_sw_sample_world(ns, du, rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.35186625 as f32)
    let f: rec.F32x4 = bssrdf.bssrdf_sw_f_and_pdf_world(ns, ns, 0.35186625 as f32, 0)
    let v: f32 = f.x
    let equal: bool = v == a.f.x
    let err_value: f32 = ffi.fabs_f32(v - 723.307 as f32)
    let close: bool = err_value < 0.0009765625 as f32
    c_check(equal)
    c_check(close)
    c_end()
}

fn check_mapped_emission(light: usize, dir_x: f32, radiance: f32, pdf: f32, reverse: f32) {
    let le = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let pp = mem.stack(4, 4)
    let pd = mem.stack(4, 4)
    let lams = rec.F32x4 { x: 460.0, y: 550.0, z: 625.0, w: 730.0 }
    let u = rec.Vec2f { x: 0.73828125, y: 0.18359375 }
    let sampled = bdpt.light_sample_le(light, 0, u, rec.zero_vec2f(), 0.0, lams, le)
    c_check(sampled != 0)
    if sampled != 0 {
        let sample = codec.read_light_le_sample(le)
        bdpt.light_pdf_le(light, sample.point, rec.zero_vec3f(), sample.direction, 0, pp, pd, rec.zero_vec2f())
        c_check(sample.direction.x == dir_x)
        c_check(sample.radiance.x == radiance)
        c_check(sample.direction_pdf == pdf)
        c_check(mem.load_f32(pd) == reverse)
    }
}

fn test_mapped_emitters() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    c_begin(mem.literal("core/mapped_emitters"))
    scene.scene_init(sc)
    let ready = parser.parse_scene_file(mem.literal("tests/data/mapped-beams.pbrt"), sc) != 0 && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 4
    c_check(ready)
    if ready {
        let light = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        check_mapped_emission(light, mem.f32_from_bits(0xbca8d210), mem.f32_from_bits(0x3e059f56), mem.f32_from_bits(0x3da32697), mem.f32_from_bits(0x3da32697))
        check_mapped_emission(light + layout.PBRT_LIGHT_SIZE, mem.f32_from_bits(0x3da9914c), mem.f32_from_bits(0x3cc4f3f2), mem.f32_from_bits(0x3dc0046f), mem.f32_from_bits(0x3dc00471))
        check_mapped_emission(light + layout.PBRT_LIGHT_SIZE * 2, mem.f32_from_bits(0x3f3e1dec), mem.f32_from_bits(0x3e5d7847), mem.f32_from_bits(0x3f842630), mem.f32_from_bits(0x3f84262f))
        check_mapped_emission(light + layout.PBRT_LIGHT_SIZE * 3, mem.f32_from_bits(0x3f4727b9), mem.f32_from_bits(0x3daca15c), mem.f32_from_bits(0x3f411f7f), mem.f32_from_bits(0x3f411f7c))
    }
    scene.scene_free(sc)
    c_end()
}

// The CPU samples the bright core and the smooth penumbra separately.
// Direction PDF evaluation transforms the emitted ray back to light space.
// The disks face opposite hemispheres. Transforming both distant-light
// endpoints independently would erase their difference under translation.
fn test_light_directions() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    c_begin(mem.literal("core/light_directions"))
    scene.scene_init(sc)
    let ready = parser.parse_scene_file(mem.literal("tests/data/light-directions.pbrt"), sc) != 0 && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 3
    c_check(ready)
    if ready {
        let ls = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
        let below = linalg_shims.vec3_make(0.0, -4.0, 0.0)
        let above = linalg_shims.vec3_make(0.0, 4.0, 0.0)
        c_check(lights.light_sampler_pmf(ls, below, rec.zero_vec3f(), 0) == 0.5)
        c_check(lights.light_sampler_pmf(ls, below, rec.zero_vec3f(), 1) == 0.0)
        c_check(lights.light_sampler_pmf(ls, above, rec.zero_vec3f(), 1) == 0.5)
        let sun = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS) + 2 * layout.PBRT_LIGHT_SIZE
        let lams = rec.F32x4 { x: 460.0, y: 550.0, z: 625.0, w: 730.0 }
        let li = lights.light_sample_li(sun, 0, below, rec.zero_vec3f(), rec.zero_vec2f(), 0.0, lams, 0)
        let local = linalg_shims.vec3_normalize(linalg_shims.vec3_make(-2.0, 4.0, -1.0))
        let expected = linalg_shims.vec3_normalize(local)
        c_check(li.wi.x == expected.x && li.wi.y == expected.y && li.wi.z == expected.z)
    }
    scene.scene_free(sc)
    c_end()
}

fn test_area_power() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    c_begin(mem.literal("core/area_power"))
    scene.scene_init(sc)
    let ready = parser.parse_scene_file(mem.literal("tests/data/area-power.pbrt"), sc) != 0 && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 1
    c_check(ready)
    if ready {
        let light = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        c_check(mem.load_f32(light + layout.PBRT_LIGHT_SCALE) == mem.f32_from_bits(0x3c357c23))
    }
    scene.scene_free(sc)
    c_end()
}

fn test_spot_oblique() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let le = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let pp = mem.stack(4, 4)
    let pd = mem.stack(4, 4)
    c_begin(mem.literal("core/spot_oblique"))
    scene.scene_init(sc)
    let ready = parser.parse_scene_file(mem.literal("tests/data/spot-tilted.pbrt"), sc) != 0 && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 1
    c_check(ready)
    if ready {
        let light = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let ref_p = linalg_shims.vec3_make(-1.125, -0.875, -2.25)
        let lams = rec.F32x4 { x: 460.0, y: 550.0, z: 625.0, w: 730.0 }
        let li = lights.light_sample_li(light, 0, ref_p, rec.zero_vec3f(), rec.zero_vec2f(), 0.0, lams, 0)
        c_check(li.radiance.x == mem.f32_from_bits(0x3b812f4e))
        let u1 = rec.Vec2f { x: 62.5 as f32 / 257.0, y: 238.5 as f32 / 259.0 }
        let u2 = rec.Vec2f { x: 247.5 as f32 / 256.0, y: 0.0 }
        let tail = bdpt.light_sample_le(light, 0, u1, u2, 0.0, lams, le)
        c_check(tail != 0)
        if tail != 0 {
            let sample = codec.read_light_le_sample(le)
            bdpt.light_pdf_le(light, sample.point, rec.zero_vec3f(), sample.direction, 0, pp, pd, rec.zero_vec2f())
            c_check(sample.point.x == mem.f32_from_bits(0xbf0c7cd2))
            c_check(sample.direction.x == mem.f32_from_bits(0x3eda2800))
            c_check(sample.radiance.x == mem.f32_from_bits(0x3e3f87a4))
            c_check(sample.direction_pdf == mem.f32_from_bits(0x3ff93299))
            c_check(mem.load_f32(pd) == mem.f32_from_bits(0x3ff9329a))
        }
        let cu = rec.Vec2f { x: 0.5 as f32 / 257.0, y: 0.5 as f32 / 259.0 }
        let core = bdpt.light_sample_le(light, 0, cu, rec.zero_vec2f(), 0.0, lams, le)
        c_check(core != 0)
        if core != 0 {
            let center = codec.read_light_le_sample(le)
            c_check(center.direction.x == mem.f32_from_bits(0x3e350b90))
            c_check(center.direction_pdf == mem.f32_from_bits(0x4057d86f))
        }
    }
    scene.scene_free(sc)
    c_end()
}

// The predecessor of one rounds up to one at the interval midpoint.
// A hit exactly at tMax is excluded. Scale dpdv before dividing by r.
fn check_quadric_t(shape: usize, ro: rec.Vec3f, rd: rec.Vec3f, expected: f32) {
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let hit = shapes.shape_intersect(shape, 0, ro, rd, 2.0, si)
    c_check(hit != 0)
    if hit != 0 {
        c_check(mem.load_f32(si + layout.SURFACE_INTERACTION_T) == expected)
    }
}

// Even an affine transform can have an inverse w one step below 1.
fn test_quadric_w() {
    c_begin(mem.literal("core/quadric_w"))
    let shape = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    let xf = shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT
    linalg_shims.xform_scale(107.0, 1.0, 1.0, xf)
    c_check(linalg_shims.mat4_invert(xf, xf + layout.TRANSFORM_INVERSE) != 0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, 1.0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P1, -1.0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P2, 1.0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P3, 6.283185307179586)
    let ro = linalg_shims.vec3_make(0.0, 1.625, 0.5)
    let rd = linalg_shims.vec3_make(0.0, -1.0, 0.0)
    check_quadric_t(shape, ro, rd, 1.625 as f32 - ffi.sqrt_f32(0.75))
    mem.store_i32(shape + layout.PBRT_SHAPE_KIND, 2)
    check_quadric_t(shape, ro, rd, 0.625)
    mem.store_i32(shape + layout.PBRT_SHAPE_KIND, 1)
    mem.store_f32(shape + layout.PBRT_SHAPE_P1, 0.0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P2, 0.0)
    let axial = linalg_shims.vec3_make(0.0, 0.5, 1.625)
    let down = linalg_shims.vec3_make(0.0, 0.0, -1.0)
    check_quadric_t(shape, axial, down, 1.625)
    c_end()
}

fn test_disk_interval() {
    c_begin(mem.literal("core/disk_interval"))
    let disk = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    codec.write_pbrt_shape(disk, rec.zero_pbrt_shape())
    mem.store_i32(disk + layout.PBRT_SHAPE_KIND, 1)
    linalg_shims.xform_identity(disk + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(disk + layout.PBRT_SHAPE_P0, 1.5)
    mem.store_f32(disk + layout.PBRT_SHAPE_P1, 1.0)
    mem.store_f32(disk + layout.PBRT_SHAPE_P3, 6.283185307179586)
    let ro = linalg_shims.vec3_make(0.1875, 0.25, 0.0)
    let rd = linalg_shims.vec3_make(0.0, 0.0, mem.f32_from_bits(0x3f7fffff))
    c_check(shapes.shape_intersect_p(disk, ro, rd, 1.0) == 0)
    let hit = shapes.shape_intersect(disk, 0, ro, rd, 2.0, si)
    c_check(hit != 0)
    if hit != 0 {
        c_check(mem.load_f32(si + layout.SURFACE_INTERACTION_T) == 1.0)
        c_check(mem.load_f32(si + layout.SURFACE_INTERACTION_DPDV) == -0.9)
        // The mix hash uses the exact wo bits, including the sign of zero.
        // v4 scales all three components of the disk's radial derivative.
        let wo = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
        let dpdv = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDV)
        c_check(mem.f32_bits(wo.x) == 0x80000000)
        c_check(mem.f32_bits(wo.y) == 0x80000000)
        c_check(mem.f32_bits(dpdv.z) == 0x80000000)
    }
    c_end()
}

// CPU TabulatedBSSRDF with sigma_a = .46875 and sigma_s = .78125. The two
// stencils round differently and a vector dot for ni changes the final bit.
fn test_bssrdf_oblique_exit() {
    c_begin(mem.literal("core/bssrdf_oblique_exit"))
    let tbl = bssrdf.bssrdf_table_get_or_create(0.0, 1.5)
    c_check(tbl != 0)
    if tbl != 0 {
        let ns = linalg_shims.vec3_make(0.36, 0.48, 0.8)
        let ni = linalg_shims.vec3_make(0.8, 0.48, -0.36)
        let base = linalg_shims.frame_from_unit_z(ns)
        let diff = linalg_shims.vec3_make(0.09375, -0.375, -0.34375)
        let st = rec.F32x4 { x: 1.25, y: 1.25, z: 1.25, w: 1.25 }
        let rho = rec.F32x4 { x: 0.625, y: 0.625, z: 0.625, w: 0.625 }
        let pdfp = mem.stack(32, 32)
        let sp = bssrdf.tabulated_bssrdf_eval_sp(tbl, st, rho, base, diff, ni, pdfp)
        let pdf = codec.read_f32x4(pdfp)
        let radial = bssrdf.tabulated_bssrdf_pdf_sr(tbl, st, rho, 0.09375)
        c_check(sp.x == mem.f32_from_bits(0x3c4db21e))
        c_check(pdf.x == mem.f32_from_bits(0x3df529fc))
        c_check(radial.x == mem.f32_from_bits(0x403e9691))
    }
    c_end()
}

// v4 CPU WeightedReservoirSampler with 300 equally weighted candidates.
// Re-trace through the BVH so an early exit or skipped candidate also fails.
// 0.999 is strictly inside the binary32 quantile in a double build.
// The probe exactly at the limit must not consume a reservoir sample.
fn test_bssrdf_probe_limit() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let pi = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let beta = mem.stack(32, 32)
    let ru = mem.stack(32, 32)
    let sam = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    c_begin(mem.literal("core/bssrdf_probe_limit"))
    scene.scene_init(sc)
    let ready = parser.parse_scene_file(mem.literal("tests/data/subsurface-probe.pbrt"), sc) != 0 && scene.scene_finalize(sc) != 0
    c_check(ready)
    if ready {
        let tree = sc + layout.PBRT_SCENE_BVH
        let hit = bvh.bvh_intersect(tree, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }, 2.0, si)
        c_check(hit != 0)
        if hit != 0 {
            let id = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
            let valid = id >= 0 && id < mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
            c_check(valid)
            if valid {
                let mat = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS) + id as usize * layout.PBRT_MATERIAL_SIZE
                c_check(mem.load_f32(mat + layout.PBRT_MATERIAL_ETA) == 1.33 as f32)
                let tex = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
                film_camera.sampler_init(sam, 3, 8, 7)
                film_camera.sampler_set_resolution(sam, 4, 4)
                film_camera.sampler_start_pixel(sam, 1, 1, 0, 2)
                let swl = spectrum.swl_sample_visible(0.5)
                let inside = rec.Vec2f { x: mem.f32_from_bits(0x3f7fbe76), y: 0.0 }
                let limit = rec.Vec2f { x: 0.999 as f32, y: 0.0 }
                c_check(bssrdf.bssrdf_probe_sample(tree, mat, id, tex, si, rec.zero_texture_diffs(), swl.lambda, 0.75, inside, sam, pi, beta, ru) != 0)
                c_check(bssrdf.bssrdf_probe_sample(tree, mat, id, tex, si, rec.zero_texture_diffs(), swl.lambda, 0.75, limit, sam, pi, beta, ru) == 0)
                c_check(mem.load_i32(sam + layout.PBRT_SAMPLER_DIMENSION) == 3)
            }
        }
    }
    scene.scene_free(sc)
    c_end()
}

fn test_bssrdf_reservoir() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let bvh_2: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let pos: usize = mem.stack(10800, 16)
    let idx: usize = mem.stack(3600, 16)
    c_begin(mem.literal("core/bssrdf_reservoir"))
    var i: i32 = 0
    loop {
        let z: f32 = i as u32 as f32
        let a: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, z)
        let b: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, z)
        let c: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, z)
        let ia: i32 = i * 3
        let ib: i32 = ia + 1
        let ic: i32 = ia + 2
        codec.write_vec3f(pos + ia as usize * layout.VEC3F_SIZE, a)
        codec.write_vec3f(pos + ib as usize * layout.VEC3F_SIZE, b)
        codec.write_vec3f(pos + ic as usize * layout.VEC3F_SIZE, c)
        mem.store_i32(idx + ia as usize * 4, ia)
        mem.store_i32(idx + ib as usize * 4, ib)
        mem.store_i32(idx + ic as usize * 4, ic)
        let next: i32 = i + 1
        if !(next as u32 < 300 as u32) {
            break
        }
        i = next
    }
    let m: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_2(rec.PbrtTriMesh { n_verts: 900, n_tris: 300, positions: 0, normals: 0, uv: 0, indices: 0, mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 }, pos)
    let tri: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_5(m, idx)
    codec.write_pbrt_tri_mesh(mesh, tri)
    let rc: i32 = bvh.bvh_build(bvh_2, mesh, 1)
    let ok_value: bool = rc != 0
    c_check(ok_value)
    let p0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let p1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 300.0 as f32)
    if ok_value {
        var j: i32 = 0
        loop {
            let pdf: f32 = bssrdf.bssrdf_intersect_one(bvh_2, 0, p0, p1, (j as u32 as f32 + 0.5 as f32) / 16.0 as f32, si)
            let same_pdf: bool = pdf == (1.0 as f32 / 300.0 as f32)
            c_check(same_pdf)
            if same_pdf {
                let want: i32 = mem.load_i32(fixtures.c_probe_expected() + j as usize * 4)
                let wantz: f32 = want as u32 as f32
                let hit: rec.Vec3f = codec.read_vec3f(si)
                c_check(hit.z == wantz)
            }
            let jn: i32 = j + 1
            if !(jn as u32 < 16 as u32) {
                break
            }
            j = jn
        }
        let absent: f32 = bssrdf.bssrdf_intersect_one(bvh_2, 1, p0, p1, 0.25 as f32, si)
        c_check(absent == 0.0 as f32)
        bvh.bvh_free(bvh_2)
        codec.write_surface_interaction(si, rec.zero_surface_interaction())
        let rp_val: rec.Vec3f = linalg_shims.vec3_make(-3.25 as f32, 3.25 as f32, -3.25 as f32)
        let rpe_val: rec.Vec3f = linalg_shims.vec3_make(1.9073486e-6 as f32, 1.9073486e-6 as f32, 1.9073486e-6 as f32)
        let rn_val: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_P, rp_val)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_ERROR, rpe_val)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, rn_val)
        let rp2: rec.Vec3f = linalg_shims.vec3_make(-3.2499995 as f32, 3.25 as f32, -3.25 as f32)
        let rray: rec.Ray = ray_interaction.spawn_ray_to_point(si, rp2)
        let rrd: rec.Vec3f = rray.direction
        let rro_ok: bool = rray.origin.z > -3.25 as f32
        let rrdx_ok: bool = rrd.x > 0.0 as f32
        let rrdz_ok: bool = rrd.z == 0.0 as f32
        c_check(rro_ok)
        c_check(rrdx_ok)
        c_check(rrdz_ok)
        let hv0: rec.Vec3f = linalg_shims.vec3_make(-10.0 as f32, -10.0 as f32, -3.2667015 as f32)
        let hv1: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, -10.0 as f32, -3.2667015 as f32)
        let hv2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 10.0 as f32, -3.2667015 as f32)
        codec.write_vec3f(pos, hv0)
        codec.write_vec3f(pos + layout.VEC3F_SIZE, hv1)
        codec.write_vec3f(pos + 2 as usize * layout.VEC3F_SIZE, hv2)
        let hm0: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_2(rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: 0, normals: 0, uv: 0, indices: 0, mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 }, pos)
        let hm1: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_5(hm0, idx)
        codec.write_pbrt_tri_mesh(mesh, hm1)
        let hrc: i32 = bvh.bvh_build(bvh_2, mesh, 1)
        c_check(hrc != 0)
        let hp0: rec.Vec3f = linalg_shims.vec3_make(-3.2594364 as f32, 3.2383816 as f32, -4.0 as f32)
        let hp1: rec.Vec3f = linalg_shims.vec3_make(-3.2594361 as f32, 3.2383814 as f32, -3.2667015 as f32)
        let hpdf: f32 = bssrdf.bssrdf_intersect_one(bvh_2, 0, hp0, hp1, 0.25 as f32, si)
        c_check(hpdf == 1.0 as f32)
        bvh.bvh_free(bvh_2)
    }
    c_end()
}

fn test_bvh_workers() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let one: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let two: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let sa: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let sb: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    c_begin(mem.literal("core/bvh_worker_invariance"))
    let p: usize = ffi.lml_alloc_zero(589824 as i64)
    let ind: usize = ffi.lml_alloc_zero(786432)
    let pa: bool = p != 0
    let ok_value: bool = pa && (ind != 0)
    c_check(ok_value)
    if ok_value {
        var i: i64 = 0
        var j: i64 = 0
        loop {
            let x: f32 = i as u64 as f32
            let x1: f32 = x + 1.0 as f32
            let v: usize = p + i as usize * 36
            let v2: usize = v + 24
            mem.store_f32(v, x)
            mem.store_f32(v + 12, x1)
            mem.store_f32(v2, x)
            mem.store_f32(v2 + 4, 1.0 as f32)
            let in_value: i64 = i + 1
            if in_value as u64 < 16384 as u64 {
                i = in_value
                continue
            }
            j = 0
            break
        }
        loop {
            let a: i32 = ((j as i32 * 1031) & 16383) * 3
            let b: i32 = a + 1
            let c: i32 = a + 2
            let ap: usize = ind + j as usize * 12
            mem.store_i32(ap, a)
            mem.store_i32(ap + 4, b)
            mem.store_i32(ap + 8, c)
            let jn: i64 = j + 1
            if !(jn as u64 < 65536 as u64) {
                break
            }
            j = jn
        }
        let m: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_2(rec.PbrtTriMesh { n_verts: 49152, n_tris: 65536, positions: 0, normals: 0, uv: 0, indices: 0, mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 }, p)
        let mi: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_5(m, ind)
        codec.write_pbrt_tri_mesh(mesh, mi)
        codec.write_pbrt_bvh(one, rec.zero_pbrt_bvh())
        codec.write_pbrt_bvh(two, rec.zero_pbrt_bvh())
        ffi.lml_parallel_init(1)
        let r1: i32 = bvh.bvh_build(one, mesh, 1)
        ffi.lml_parallel_cleanup()
        ffi.lml_parallel_init(2)
        let r2: i32 = bvh.bvh_build(two, mesh, 1)
        ffi.lml_parallel_cleanup()
        let built: bool = (r1 & r2) == 1
        c_check(built)
        let dir: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
        if built {
            var k: i32 = 0
            loop {
                let org: rec.Vec3f = linalg_shims.vec3_make(k as u32 as f32 + 0.25 as f32, 0.25 as f32, 1.0 as f32)
                let ha: i32 = bvh.bvh_intersect(one, org, dir, 2.0 as f32, sa)
                let hb: i32 = bvh.bvh_intersect(two, org, dir, 2.0 as f32, sb)
                let hit: bool = (ha & hb) == 1
                c_check(hit)
                if !hit {
                    break
                }
                let ta: i32 = mem.load_i32(sa + layout.SURFACE_INTERACTION_FACE)
                let tb: i32 = mem.load_i32(sb + layout.SURFACE_INTERACTION_FACE)
                c_check(ta == tb)
                let kn: i32 = k + 251
                if !(kn as u32 < 16384 as u32) {
                    break
                }
                k = kn
            }
        }
        bvh.bvh_free(one)
        bvh.bvh_free(two)
    }
    ffi.lml_free(ind)
    ffi.lml_free(p)
    c_end()
}

fn test_reg_deep_bvh() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE)
    let bvh_2: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    c_begin(mem.literal("core/reg_deep_bvh_stack"))
    let P: usize = ffi.lml_alloc_zero(2880 as i64)
    let idx: usize = ffi.lml_alloc_zero(960)
    let ok_alloc: bool = P != 0
    let ok_a: bool = ok_alloc && (idx != 0)
    c_check(ok_a)
    if ok_a {
        var i: i32 = 0
        var xc: f32 = 6.044629e23 as f32
        loop {
            let s: f32 = xc * 0.125 as f32
            let xm: f32 = xc - s
            let xp: f32 = xc + s
            let vbase: i32 = i * 3
            let fp0: usize = P + (i * 9) as i64 as usize * 4
            mem.store_f32(fp0, xm)
            mem.store_f32(fp0 + 4, -1.0 as f32)
            mem.store_f32(fp0 + 8, 0.0 as f32)
            mem.store_f32(fp0 + 12, xp)
            mem.store_f32(fp0 + 16, -1.0 as f32)
            mem.store_f32(fp0 + 20, 0.0 as f32)
            mem.store_f32(fp0 + 24, xc)
            mem.store_f32(fp0 + 28, 1.0 as f32)
            mem.store_f32(fp0 + 32, 0.0 as f32)
            let ip0: usize = idx + vbase as i64 as usize * 4
            let v1: i32 = vbase + 1
            let v2: i32 = vbase + 2
            mem.store_i32(ip0, vbase)
            mem.store_i32(ip0 + 4, v1)
            mem.store_i32(ip0 + 8, v2)
            let xc_n: f32 = xc * 0.5 as f32
            let i1: i32 = i + 1
            if !(i1 < 80) {
                break
            }
            i = i1
            xc = xc_n
        }
        let m0: usize = mesh + layout.PBRT_TRI_MESH_N_VERTS
        let m1: usize = mesh + layout.PBRT_TRI_MESH_N_TRIS
        let m2: usize = mesh + layout.PBRT_TRI_MESH_POSITIONS
        let m5: usize = mesh + layout.PBRT_TRI_MESH_INDICES
        mem.store_i32(m0, 240)
        mem.store_i32(m1, 80)
        mem.store_usize(m2, P)
        mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, 0)
        mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, 0)
        mem.store_usize(m5, idx)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, 0)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, 0)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, -1)
        mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, -1)
        let brc: i32 = bvh.bvh_build(bvh_2, mesh, 1)
        c_check(brc != 0)
        let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
        let ro0: rec.Vec3f = linalg_shims.vec3_make(6.044629e23 as f32, 0.0 as f32, 1.0 as f32)
        let h0: i32 = bvh.bvh_intersect(bvh_2, ro0, rd, 10.0 as f32, si)
        c_check(h0 == 1)
        let hp0: i32 = bvh.bvh_intersect_p(bvh_2, ro0, rd, 10.0 as f32)
        c_check(hp0 == 1)
        let ro79: rec.Vec3f = linalg_shims.vec3_make(xc, 0.0 as f32, 1.0 as f32)
        let h79: i32 = bvh.bvh_intersect(bvh_2, ro79, rd, 10.0 as f32, si)
        c_check(h79 == 1)
        let rom: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 5.0 as f32, 1.0 as f32)
        let hm: i32 = bvh.bvh_intersect_p(bvh_2, rom, rd, 10.0 as f32)
        c_check(hm == 0)
        bvh.bvh_free(bvh_2)
        ffi.lml_free(P)
        ffi.lml_free(idx)
        let Pc: usize = ffi.lml_alloc_zero(36 as i64)
        let idxc: usize = ffi.lml_alloc_zero(3600)
        let ok_c0: bool = Pc != 0
        let ok_c: bool = ok_c0 && (idxc != 0)
        c_check(ok_c)
        if ok_c {
            mem.store_f32(Pc, -1.0 as f32)
            mem.store_f32(Pc + 4, -1.0 as f32)
            mem.store_f32(Pc + 8, 0.0 as f32)
            mem.store_f32(Pc + 12, 1.0 as f32)
            mem.store_f32(Pc + 16, -1.0 as f32)
            mem.store_f32(Pc + 20, 0.0 as f32)
            mem.store_f32(Pc + 24, 0.0 as f32)
            mem.store_f32(Pc + 28, 1.0 as f32)
            mem.store_f32(Pc + 32, 0.0 as f32)
            var ci: i32 = 0
            loop {
                let cip0: usize = idxc + (ci * 3) as i64 as usize * 4
                mem.store_i32(cip0, 0)
                mem.store_i32(cip0 + 4, 1)
                mem.store_i32(cip0 + 8, 2)
                let ci1: i32 = ci + 1
                if !(ci1 < 300) {
                    break
                }
                ci = ci1
            }
            mem.store_i32(m0, 3)
            mem.store_i32(m1, 300)
            mem.store_usize(m2, Pc)
            mem.store_usize(m5, idxc)
            let brcc: i32 = bvh.bvh_build(bvh_2, mesh, 1)
            c_check(brcc != 0)
            let roc: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 2.0 as f32)
            let hc: i32 = bvh.bvh_intersect(bvh_2, roc, rd, 10.0 as f32, si)
            c_check(hc == 1)
            bvh.bvh_free(bvh_2)
            ffi.lml_free(Pc)
            ffi.lml_free(idxc)
        }
    } else {
        ffi.lml_free(P)
        ffi.lml_free(idx)
    }
    c_end()
}

fn test_mbvh8_stack_growth() {
    let nodes: usize = mem.stack(5504, 64) // 43 nodes
    let pack: usize = mem.stack(layout.MBVH8_PACK_SIZE, 8)
    let bvh_2: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let prim: usize = mem.stack(16, 8)
    let sphere: usize = mem.stack(416, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    c_begin(mem.literal("core/reg_mbvh8_stack_growth"))
    codec.write_pbrt_shape(sphere, rec.zero_pbrt_shape())
    linalg_shims.xform_identity(sphere + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(sphere + layout.PBRT_SHAPE_P0, 1.0 as f32)
    mem.store_f32(sphere + layout.PBRT_SHAPE_P1, -1.0 as f32)
    mem.store_f32(sphere + layout.PBRT_SHAPE_P2, 1.0 as f32)
    mem.store_f32(sphere + layout.PBRT_SHAPE_P3, 6.2831855 as f32)
    // The terminal leaf hits the smaller concentric sphere at 4.5 before
    // any deferred sibling can supply the nearer hit at 4.
    var inner = codec.read_pbrt_shape(sphere)
    inner.p0 = 0.5
    inner.p1 = -0.5
    inner.p2 = 0.5
    codec.write_pbrt_shape(sphere + layout.PBRT_SHAPE_SIZE, inner)
    codec.write_bvhprim_ref(prim, rec.BVHPrimRef { mesh_id: -1, triangle_id: 0 })
    codec.write_bvhprim_ref(prim + layout.BVH_PRIM_REF_SIZE, rec.BVHPrimRef { mesh_id: -1, triangle_id: 1 })
    codec.write_pbrt_bvh(bvh_2, rec.zero_pbrt_bvh())
    mem.store_usize(bvh_2, pack)
    mem.store_i32(bvh_2 + layout.PBRT_BVH_N_NODES, -43)
    mem.store_usize(bvh_2 + layout.PBRT_BVH_PRIMS, prim)
    mem.store_usize(bvh_2 + layout.PBRT_BVH_SHAPES, sphere)
    codec.write_mbvh8_pack(pack, rec.zero_mbvh8_pack())
    let flags: usize = pack + layout.MBVH8_PACK_CAP_FLAGS
    mem.store_usize(pack + layout.MBVH8_PACK_MBVH_NODES, nodes)
    // A balanced eight-leaf tree with X splits visits lane 0 first for
    // +0 in X. A zero split code would visit the chain last at each node.
    var wide = codec.read_mbvh8_node(fixtures.wide_node())
    wide.pad0 = 0x1090849
    var i: i32 = 0
    loop {
        let next: i32 = i + 1
        let node = vec.with_mbvh8_node_7_0(wide, if next == 40 { 42 } else { next })
        codec.write_mbvh8_node(nodes + i as usize * layout.MBVH8_NODE_SIZE, node)
        if next == 40 {
            break
        }
        i = next
    }
    codec.write_mbvh8_node(nodes + 40 as usize * layout.MBVH8_NODE_SIZE, rec.zero_mbvh8_node())
    let one: rec.MBVH8Node = vec.with_mbvh8_node_1(wide, 1)
    let target: rec.MBVH8Node = vec.with_mbvh8_node_8_0(one, -32767)
    codec.write_mbvh8_node(nodes + 41 as usize * layout.MBVH8_NODE_SIZE, target)
    codec.write_mbvh8_node(nodes + 42 * layout.MBVH8_NODE_SIZE, vec.with_mbvh8_node_7_0(target, 1))
    let ro: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    var case: i32 = 0
    loop {
        mem.store_i32(flags, case & 1)
        // Exercise every pending slot across both stack growths and both
        // traversal variants, moving the nearer sphere to each in turn.
        let pair = case as usize / 2
        let slot = nodes + pair / 7 * layout.MBVH8_NODE_SIZE + layout.MBVH8_NODE_CHILD_IDX + (1 + pair % 7) * 4
        mem.store_i32(slot, 41)
        codec.write_surface_interaction(si, rec.zero_surface_interaction())
        let hit: i32 = bvh.bvh_intersect(bvh_2, ro, rd, 10.0 as f32, si)
        let t: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
        let ok_t: bool = t == 3.9999998 as f32
        c_check(hit == 1)
        c_check(ok_t)
        c_check(mem.load_i32(si + layout.SURFACE_INTERACTION_FACE) == 0)
        // Only the pending sphere is within the shadow segment.
        let shadow: i32 = bvh.bvh_intersect_p(bvh_2, ro, rd, 4.25 as f32)
        c_check(shadow == 1)
        mem.store_i32(slot, 40)
        let miss: i32 = bvh.bvh_intersect_p(bvh_2, ro, rd, 4.25 as f32)
        c_check(miss == 0)
        c_check(bvh.bvh_intersect(bvh_2, ro, rd, 4.25, si) == 0)
        let inc: i32 = case + 1
        if inc == 560 {
            break
        }
        case = inc
    }
    c_end()
}

fn check_tree_probes(data_value: usize, count: i32, checks: i32, p: rec.Vec3f) {
    let lights_2: usize = mem.stack(1728, 16)
    let ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let pmf: usize = mem.stack(4, 4)
    codec.write_pbrt_light_array6(lights_2, rec.zero_pbrt_light_array6())
    let white: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    var i: i32 = 0
    loop {
        let light: usize = lights_2 + i as usize * layout.PBRT_LIGHT_SIZE
        let v: rec.TreeProbe = codec.read_tree_probe(data_value + i as usize * layout.TREE_PROBE_SIZE)
        let xy: rec.Vec3f = linalg_shims.vec3_make(v.x, v.y, 0.0 as f32)
        codec.write_vec3f(light + layout.PBRT_LIGHT_RGB, white)
        mem.store_f32(light + layout.PBRT_LIGHT_SCALE, v.scale)
        codec.write_vec3f(light + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, xy)
        light_setup.light_preprocess(light, 0, rec.zero_bounds3f())
        let next: i32 = i + 1
        if next == count {
            break
        }
        i = next
    }
    light_setup.light_sampler_init(ls, 2, lights_2, count, 0)
    var j: i32 = 0
    loop {
        let q: rec.TreeProbe = codec.read_tree_probe(data_value + j as usize * layout.TREE_PROBE_SIZE)
        let expected: f32 = q.expected_pmf
        let id: i32 = lights.light_sampler_sample(ls, p, rec.zero_vec3f(), q.sample, pmf)
        c_check(id == j)
        let forward: f32 = mem.load_f32(pmf)
        let reverse: f32 = lights.light_sampler_pmf(ls, p, rec.zero_vec3f(), j)
        let a: bool = c_ex_close(forward, expected)
        let b: bool = c_ex_close(reverse, expected)
        c_check(a)
        c_check(b)
        let inc: i32 = j + 1
        if inc == checks {
            break
        }
        j = inc
    }
    light_setup.light_sampler_free(ls)
}

// The normal (23, 65, 13) is close to an octahedral quantization boundary.
// A rounded reciprocal moves its Y code from 53855 to 53856 in FP32.
fn check_triangle_light_axis() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 16)
    let lights_2: usize = mem.stack(576, 16)
    let ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: fixtures.triangle_light_pts(), normals: 0, uv: 0, indices: fixtures.triangle_light_idx(), mat_id: 0, area_light_base: 0, reverse_orient: 0, inside_med_id: 0, outside_med_id: 0, order: 0 })
    let l0: rec.PbrtLight = vec.with_pbrt_light_0(rec.zero_pbrt_light(), 3)
    let l1: rec.PbrtLight = vec.with_pbrt_light_2(l0, rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32 })
    let l2: rec.PbrtLight = vec.with_pbrt_light_3(l1, 1.0 as f32)
    codec.write_pbrt_light(lights_2, l2)
    light_setup.light_preprocess(lights_2, mesh, rec.zero_bounds3f())
    let light: rec.PbrtLight = codec.read_pbrt_light(lights_2)
    codec.write_pbrt_light(lights_2 + layout.PBRT_LIGHT_SIZE, light)
    light_setup.light_sampler_init(ls, 2, lights_2, 2, mesh)
    let tree: usize = mem.load_usize(ls + layout.PBRT_LIGHT_SAMPLER_BVH_DATA)
    let have: bool = tree != 0
    c_check(have)
    if have {
        let pairs: usize = mem.load_usize(tree)
        let built: bool = pairs != 0
        c_check(built)
        if built {
            let expected: rec.Vec3f = linalg_shims.octahedral_decode(-765485787)
            let y: f32 = mem.load_f32(pairs + layout.LIGHT_SIBLING_PAIR_WY)
            c_check(expected.y == y)
        }
    }
    light_setup.light_sampler_free(ls)
}

fn check_receiver_pmf(ls: usize, receiver: rec.Vec3f, n: rec.Vec3f, expected_id: i32, expected: f32) {
    let pmf = mem.stack(4, 4)
    let id = lights.light_sampler_sample(ls, receiver, n, 0.5, pmf)
    c_check(id == expected_id)
    c_check(mem.load_f32(pmf) == expected)
    c_check(lights.light_sampler_pmf(ls, receiver, n, expected_id) == expected)
}

// The light tree merges triangle normals (12,1,4) and (-12,1,4).
// The rotation and normalization order places the x code just below 32768.
fn check_area_cone_pmf() {
    let mesh = mem.stack(layout.PBRT_TRI_MESH_SIZE, 16)
    let pts = mem.stack(108, 16)
    let indices = mem.stack(36, 4)
    let array = mem.stack(864, 32)
    let source = mem.stack(layout.PBRT_EMISSION_SIZE, 16)
    let ls = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 16)
    mem.fill(array, 0, 3 * layout.PBRT_LIGHT_SIZE)
    mem.fill(source, 0, layout.PBRT_EMISSION_SIZE)
    mem.store_f32(source + layout.PBRT_EMISSION_PEAK, 1.0)
    var i: i32 = 0
    while i < 9 {
        mem.store_i32(indices + i as usize * 4, i)
        i = i + 1
    }
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 9, n_tris: 3, positions: pts, normals: 0, uv: 0, indices, mat_id: 0, area_light_base: 0, reverse_orient: 0, inside_med_id: 0, outside_med_id: 0, order: 0 })
    i = 0
    while i < 3 {
        let y: f32 = if i == 0 { 6.0 } else { if i == 1 { -4.0 } else { 2.0 } }
        let z: f32 = if i == 0 { 0.0 } else { if i == 1 { 2.0 } else { 32.0 } }
        let end: f32 = if i == 0 { -6.0 } else { if i == 1 { 8.0 } else { 2.0 } }
        let p = pts + (i * 3) as usize * layout.VEC3F_SIZE
        codec.write_vec3f(p, rec.Vec3f { x: 0.0, y, z })
        codec.write_vec3f(p + layout.VEC3F_SIZE, rec.Vec3f { x: 0.0, y: y - 4.0 as f32, z: z + 1.0 as f32 })
        codec.write_vec3f(p + 2 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: 1.0, y: end, z })
        let lt = array + i as usize * layout.PBRT_LIGHT_SIZE
        mem.store_i32(lt + layout.PBRT_LIGHT_KIND, 3)
        mem.store_i32(lt + layout.PBRT_LIGHT_P1, i)
        mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 1.0)
        mem.store_i32(lt + layout.PBRT_LIGHT_SPECTRUM_KIND, 2)
        mem.store_usize(lt + layout.PBRT_LIGHT_SPECTRUM_TABLE, source)
        light_setup.light_preprocess(lt, mesh, rec.zero_bounds3f())
        i = i + 1
    }
    light_setup.light_sampler_init(ls, 2, array, 3, mesh)
    let tree = mem.load_usize(ls + layout.PBRT_LIGHT_SAMPLER_BVH_DATA)
    c_check(tree != 0)
    if tree != 0 {
        let pairs = mem.load_usize(tree)
        c_check(pairs != 0)
        if pairs != 0 {
            let axis = linalg_shims.octahedral_decode(-1717993473) // 0x99997fff
            c_check(mem.load_f32(pairs + layout.LIGHT_SIBLING_PAIR_WX) == axis.x)
            let p = rec.Vec3f { x: -240.0, y: 0.0, z: 48.0 }
            check_receiver_pmf(ls, p, rec.zero_vec3f(), 1, mem.f32_from_bits(0x3f7cf59d))
        }
    }
    light_setup.light_sampler_free(ls)
}

// CPU v4's three-point light tree, with surface and medium receivers.
fn check_directional_pmf() {
    let count = 6 * layout.PBRT_LIGHT_SIZE
    let array = mem.stack(1728, 32) // 6 * PBRT_LIGHT_SIZE
    let source = mem.stack(layout.PBRT_EMISSION_SIZE, 16)
    let ls = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 16)
    let pmf = mem.stack(4, 4)
    mem.fill(array, 0, count)
    mem.fill(source, 0, layout.PBRT_EMISSION_SIZE)
    mem.store_f32(source + layout.PBRT_EMISSION_PEAK, 1.0)
    let a = linalg_shims.vec3_make(0.0, 2.0, 0.0)
    let b = linalg_shims.vec3_make(1.0, 3.0, -2.0)
    let c = linalg_shims.vec3_make(-1.0, 3.0, -1.0)
    var i: i32 = 0
    loop {
        let p = if i == 0 { a } else { if i == 1 { b } else { c } }
        let lt = array + i as usize * layout.PBRT_LIGHT_SIZE
        mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 1.0)
        codec.write_vec3f(lt + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, p)
        mem.store_i32(lt + layout.PBRT_LIGHT_SPECTRUM_KIND, 2)
        mem.store_usize(lt + layout.PBRT_LIGHT_SPECTRUM_TABLE, source)
        i = i + 1
        if i == 3 { break }
    }
    light_setup.light_sampler_init(ls, 2, array, 3, 0)
    let receiver = linalg_shims.vec3_make(-0.875, -0.75, 1.125)
    let n = linalg_shims.vec3_normalize(linalg_shims.vec3_make(3.0, -4.0, 12.0))
    // Preserve the normal even when its squared length rounds to zero.
    let unscaled = linalg_shims.vec3_make(0.25, -0.75, 0.5)
    let medium = linalg_shims.vec3_make(0.0, 0.0, 0.0)
    let tiny = linalg_shims.vec3_make(0.0, mem.f32_from_bits(0x17800000), 0.0)
    check_receiver_pmf(ls, receiver, n, 1, mem.f32_from_bits(0x3e6aa2c8))
    check_receiver_pmf(ls, receiver, unscaled, 1, mem.f32_from_bits(0x3e3e86dd))
    check_receiver_pmf(ls, receiver, medium, 0, mem.f32_from_bits(0x3f07eba1))
    check_receiver_pmf(ls, receiver, tiny, 2, mem.f32_from_bits(0x3f240646))
    light_setup.light_sampler_free(ls)

    // UniformLightSampler computes 1.f / count before promotion.
    light_setup.light_sampler_init(ls, 0, array, 3, 0)
    let uid = lights.light_sampler_sample(ls, receiver, n, 0.5, pmf)
    let us = mem.load_f32(pmf)
    c_check(uid == 1)
    c_check(us == mem.f32_from_bits(0x3eaaaaab) as f32)
    c_check(lights.light_sampler_pmf(ls, receiver, n, 1) == us)
    light_setup.light_sampler_free(ls)

    // Exclude a black neighbor and a rejected root from the reverse PMF.
    let neighbor = array + layout.PBRT_LIGHT_SIZE
    mem.store_f32(neighbor + layout.PBRT_LIGHT_SCALE, 0.0)
    codec.write_vec3f(neighbor + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, a)
    light_setup.light_sampler_init(ls, 2, array, 2, 0)
    check_receiver_pmf(ls, receiver, medium, 0, 1.0)
    c_check(lights.light_sampler_pmf(ls, receiver, medium, 1) == 0.0)
    c_check(lights.light_sampler_sample(ls, a, n, 0.5, pmf) == -1)
    c_check(lights.light_sampler_pmf(ls, a, n, 0) == 0.0)
    light_setup.light_sampler_free(ls)

    // Five distant lights and one bounded group expose both FP32 and FP64 rounding.
    i = 1
    while i < 6 {
        let distant = array + i as usize * layout.PBRT_LIGHT_SIZE
        mem.copy(distant, array, layout.PBRT_LIGHT_SIZE)
        mem.store_i32(distant + layout.PBRT_LIGHT_KIND, 2)
        i = i + 1
    }
    var kind: i32 = 2
    while kind <= 3 {
        light_setup.light_sampler_init(ls, kind, array, 6, 0)
        let selected = lights.light_sampler_sample(ls, receiver, n, 0.25, pmf)
        let group: f32 = 5.0 as f32 / 6.0 as f32
        let sampled = mem.load_f32(pmf)
        c_check(selected == 2)
        c_check(sampled == group / 5.0 as f32)
        c_check(lights.light_sampler_pmf(ls, receiver, n, selected) == sampled)
        light_setup.light_sampler_free(ls)
        kind = kind + 1
    }
}

// The pole maps to texel (1, 1). Normalizing again would select the black neighbor.
fn check_infinite_pdf() {
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    let dist = mem.stack(layout.PIECEWISE_CONSTANT2D_SIZE, 16)
    let pixels = mem.stack(16, 16)
    let pos = mem.stack(4, 4)
    let dir = mem.stack(4, 4)
    mem.fill(pixels, 0, 16)
    mem.store_f32(pixels + 12, 1.0)
    let ready = light_setup.pc2d_init(dist, pixels, 2, 2) != 0
    c_check(ready)
    if !ready { return }
    mem.fill(light, 0, layout.PBRT_LIGHT_SIZE)
    mem.store_i32(light + layout.PBRT_LIGHT_KIND, 5)
    linalg_shims.xform_identity(light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    mem.store_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION, dist)
    mem.store_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, dist)
    let zero = rec.zero_vec3f()
    let wi = linalg_shims.vec3_make(-0.00048828125, 0.0, 1.0)
    let ray = linalg_shims.vec3_neg(wi)
    let full = lights.light_pdf_li(light, zero, zero, zero, wi, 0, rec.zero_vec2f())
    let comp = lights.light_pdf_li(light, zero, zero, zero, wi, 1, rec.zero_vec2f())
    bdpt.light_pdf_le(light, zero, zero, ray, 0, pos, dir, rec.zero_vec2f())
    c_check(full > 0.0 && comp == full)
    c_check(mem.load_f32(dir) == full)
    c_check(lights.light_infinite_origin_pdf(light, zero, wi) == full)
    mem.store_i32(light + layout.PBRT_LIGHT_KIND, 4)
    let uncompensated = lights.light_pdf_li(light, zero, zero, zero, wi, 0, rec.zero_vec2f())
    c_check(lights.light_infinite_origin_pdf(light, zero, wi) == uncompensated)
    lights.pc2d_free(dist)
}

// Adding the two 2^-53 texels one by one rounds each away in double.
// A separate sum of the second row changes both compensated PDFs.
fn check_infinite_average() {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    let ready = ffi.lml_img_init(img, 2, 2, 3, 2, 0) != 0
    c_check(ready)
    if !ready { return }
    let bright = 0.5 as f32 + 1.0 as f32 / 16777216.0 as f32
    let tiny = 1.0 as f32 / 9007199254740992.0 as f32
    var ch: i32 = 0
    while ch < 3 {
        ffi.lml_img_set_channel(img, 0, 0, ch, 1.0)
        ffi.lml_img_set_channel(img, 1, 0, ch, bright)
        ffi.lml_img_set_channel(img, 0, 1, ch, tiny)
        ffi.lml_img_set_channel(img, 1, 1, ch, tiny)
        ch = ch + 1
    }
    mem.fill(light, 0, layout.PBRT_LIGHT_SIZE)
    mem.store_i32(light + layout.PBRT_LIGHT_KIND, 5)
    mem.store_usize(light + layout.PBRT_LIGHT_AUX, img)
    light_setup.light_preprocess(light, 0, rec.zero_bounds3f())
    let comp = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    let pdf = lights.pc2d_pdf(comp, rec.Vec2f { x: 0.75, y: 0.25 })
    let right = bright
    let avg = (1.0 as f32 + right) * 0.25 as f32
    let integral = ((1.0 as f32 - avg) + (right - avg)) * 0.25 as f32
    c_check(pdf == (right - avg) / integral)
    lights.light_free(light)
    ffi.lml_img_free(img)
}

fn test_light_tree_probes() {
    c_begin(mem.literal("core/light_tree_ordering"))
    let p: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 2.0 as f32)
    check_tree_probes(fixtures.tree_split(), 3, 3, p)
    check_tree_probes(fixtures.tree_partition(), 6, 6, p)
    c_end()
    c_begin(mem.literal("core/infinite_pdf"))
    check_infinite_pdf()
    check_infinite_average()
    c_end()
    c_begin(mem.literal("core/light_tree_quantized"))
    check_directional_pmf()
    check_triangle_light_axis()
    check_area_cone_pmf()
    let near: rec.Vec3f = linalg_shims.vec3_make(0.02 as f32, 0.01 as f32, 0.01 as f32)
    check_tree_probes(fixtures.tree_compact(), 4, 2, near)
    c_end()
}

fn test_spectral_light_bounds() {
    let lights_2: usize = mem.stack(576, 16)
    let ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let pmf: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/spectral_light_bounds"))
    codec.write_pbrt_light_array2(lights_2, rec.zero_pbrt_light_array2())
    let pos: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let red: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let blue: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let rgb1: usize = lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_RGB
    let s0: usize = lights_2 + layout.PBRT_LIGHT_SCALE
    let p1: usize = lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
    let l1: usize = lights_2 + layout.PBRT_LIGHT_SIZE
    codec.write_vec3f(lights_2 + layout.PBRT_LIGHT_RGB, red)
    codec.write_vec3f(rgb1, blue)
    mem.store_f32(s0, 1.0 as f32)
    mem.store_f32(lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    codec.write_vec3f(lights_2 + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, pos)
    codec.write_vec3f(p1, pos)
    light_setup.light_preprocess(lights_2, 0, rec.zero_bounds3f())
    light_setup.light_preprocess(l1, 0, rec.zero_bounds3f())
    var kind: i32 = 2
    loop {
        light_setup.light_sampler_init(ls, kind, lights_2, 2, 0)
        let r: f32 = lights.light_sampler_pmf(ls, rec.zero_vec3f(), rec.zero_vec3f(), 0)
        let ok_value: bool = c_ex_close(r, 0.5634318 as f32)
        c_check(ok_value)
        let sel: i32 = lights.light_sampler_sample(ls, rec.zero_vec3f(), rec.zero_vec3f(), 0.125 as f32, pmf)
        c_check(sel as u32 < 2 as u32)
        let got: f32 = mem.load_f32(pmf)
        let first: bool = sel == 0
        let want: f32 = if first { 0.5634318 as f32 } else { 1.0 as f32 - 0.5634318 as f32 }
        let agree: bool = c_ex_close(got, want)
        c_check(agree)
        light_setup.light_sampler_free(ls)
        if kind != 2 {
            break
        }
        kind = 3
    }
    let rc: i32 = ffi.lml_img_init(img, 4, 1, 1, 2, 0)
    let allocated: bool = rc != 0
    c_check(allocated)
    if allocated {
        ffi.lml_img_set_channel(img, 0, 0, 0, 16777216.0 as f32)
        ffi.lml_img_set_channel(img, 1, 0, 0, 1.0 as f32)
        ffi.lml_img_set_channel(img, 2, 0, 0, 1.0 as f32)
        ffi.lml_img_set_channel(img, 3, 0, 0, 1.0 as f32)
        mem.store_i32(l1, 7)
        codec.write_vec3f(rgb1, red)
        mem.store_usize(l1 + layout.PBRT_LIGHT_AUX, img)
        mem.store_f32(s0, 4194304.0 as f32)
        light_setup.light_preprocess(l1, 0, rec.zero_bounds3f())
        light_setup.light_sampler_init(ls, 3, lights_2, 2, 0)
        let g: f32 = lights.light_sampler_pmf(ls, rec.zero_vec3f(), rec.zero_vec3f(), 0)
        c_check(g == 0.5 as f32)
        light_setup.light_sampler_free(ls)
        lights.light_free(l1)
        ffi.lml_img_free(img)
    }
    c_end()
}

// v4 reservoir, weights 1:0:3. The zero slot advances PCG but cannot win.
fn test_exhaustive_lights() {
    let lights_2: usize = mem.stack(1152, 16)
    let ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let pmf: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/exhaustive_lights"))
    codec.write_pbrt_light_array4(lights_2, rec.zero_pbrt_light_array4())
    let white: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let pos: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    var j: i32 = 0
    loop {
        let f3: usize = lights_2 + j as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE
        let f4: usize = lights_2 + j as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
        codec.write_vec3f(lights_2 + j as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_RGB, white)
        let i0: bool = j == 0
        let i2: bool = j == 2
        let s0: f32 = if i0 { 1.0 as f32 } else { 0.0 as f32 }
        let scale: f32 = if i2 { 3.0 as f32 } else { s0 }
        mem.store_f32(f3, scale)
        codec.write_vec3f(f4, pos)
        let j1: i32 = j + 1
        if !(j1 < 3) {
            break
        }
        j = j1
    }
    light_setup.light_sampler_init(ls, 3, lights_2, 3, 0)
    let p: f32 = lights.light_sampler_pmf(ls, rec.zero_vec3f(), pos, 2)
    let p_ok: bool = c_ex_close(p, 0.75 as f32)
    c_check(p_ok)
    var i: i32 = 0
    var num: i32 = 0
    var bits: i64 = 0
    var valid: bool = true
    var ok_value: bool = false
    var num1: i32 = 0
    var bits1: i64 = 0
    loop {
        let id: i32 = lights.light_sampler_sample(ls, rec.zero_vec3f(), pos, (i as u32 as f32 + 0.5 as f32) / 65536.0 as f32, pmf)
        let prob: f32 = mem.load_f32(pmf)
        let is2: bool = id == 2
        let id_ok: bool = is2 || (id == 0)
        let expected: f32 = if is2 { 0.75 as f32 } else { 0.25 as f32 }
        let pmf_ok: bool = c_ex_close(prob, expected)
        ok_value = valid && (id_ok && pmf_ok)
        num1 = num + is2 as i32
        let low: bool = i as u32 < 64 as u32
        let flag: i64 = 1 << (i & 63) as u32 as i64
        let mask: i64 = if low && is2 { flag } else { 0 }
        bits1 = bits | mask
        let i1: i32 = i + 1
        if !(i1 as u32 < 65536 as u32) {
            break
        }
        i = i1
        num = num1
        bits = bits1
        valid = ok_value
    }
    let nmatch: bool = num1 == 49230
    let order: bool = bits1 == -5138607660245975557
    c_check(nmatch)
    c_check(order)
    c_check(ok_value)
    light_setup.light_sampler_free(ls)
    light_setup.light_sampler_init(ls, 3, lights_2 + layout.PBRT_LIGHT_SIZE, 1, 0)
    let miss: i32 = lights.light_sampler_sample(ls, rec.zero_vec3f(), rec.zero_vec3f(), 0.5 as f32, pmf)
    c_check(miss == -1)
    light_setup.light_sampler_free(ls)
    mem.store_i32(lights_2 + 3 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_KIND, 4)
    light_setup.light_sampler_init(ls, 3, lights_2, 4, 0)
    let inf: i32 = lights.light_sampler_sample(ls, rec.zero_vec3f(), rec.zero_vec3f(), 0.25 as f32, pmf)
    c_check(inf == 3)
    let mixed: f32 = lights.light_sampler_pmf(ls, rec.zero_vec3f(), rec.zero_vec3f(), 2)
    let mixed_ok: bool = c_ex_close(mixed, 0.375 as f32)
    c_check(mixed_ok)
    light_setup.light_sampler_free(ls)
    let near1: usize = lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
    mem.store_f32(lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    let pt0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 2.3841858e-7 as f32)
    let pt1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 4.7683716e-7 as f32)
    codec.write_vec3f(lights_2 + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, pt0)
    codec.write_vec3f(near1, pt1)
    light_setup.light_sampler_init(ls, 2, lights_2, 2, 0)
    let near_prob: f32 = lights.light_sampler_pmf(ls, rec.zero_vec3f(), rec.zero_vec3f(), 0)
    let near_ok: bool = c_ex_close(near_prob, 0.8 as f32)
    c_check(near_ok)
    let near_id: i32 = lights.light_sampler_sample(ls, rec.zero_vec3f(), rec.zero_vec3f(), 0.625 as f32, pmf)
    c_check(near_id as u32 < 2 as u32)
    let actual_prob: f32 = mem.load_f32(pmf)
    let near_want: f32 = if near_id == 0 { 0.8 as f32 } else { 0.2 as f32 }
    let near_same: bool = c_ex_close(actual_prob, near_want)
    c_check(near_same)
    light_setup.light_sampler_free(ls)
    c_end()
}

fn c_ex_close(a: f32, b: f32) -> bool {
    let e: f32 = ffi.fabs_f32(a - b)
    return e < 9.536743e-7 as f32
}

// Regression 2 (D3-C2): deep LightBVH trails.
fn test_reg_lightbvh_depth32() {
    let ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let pmf_s: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/reg_lightbvh_depth32"))
    let lights_2: usize = ffi.lml_alloc_zero((40 as usize * layout.PBRT_LIGHT_SIZE) as i64)
    let ok_l: bool = lights_2 != 0
    c_check(ok_l)
    if ok_l {
        let bmin: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, -1.0 as f32)
        let bmax: rec.Vec3f = linalg_shims.vec3_make(1e7 as f32, 1.0 as f32, 1.0 as f32)
        let wb0: rec.Bounds3f = rec.Bounds3f { lo: bmin, hi: rec.zero_vec3f() }
        let wb: rec.Bounds3f = vec.with_bounds3f_1(wb0, bmax)
        let white: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
        var i: i32 = 0
        var xl: f32 = 1.0 as f32
        loop {
            let lp: usize = lights_2 + i as i64 as usize * layout.PBRT_LIGHT_SIZE
            mem.store_i32(lp + layout.PBRT_LIGHT_KIND, 0)
            codec.write_vec3f(lp + layout.PBRT_LIGHT_RGB, white)
            mem.store_f32(lp + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
            let pos: rec.Vec3f = linalg_shims.vec3_make(xl, 0.0 as f32, 0.0 as f32)
            codec.write_vec3f(lp + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, pos)
            light_setup.light_preprocess(lp, 0, wb)
            let xl_n: f32 = xl * 1.5 as f32
            let i1: i32 = i + 1
            if !(i1 < 40) {
                break
            }
            i = i1
            xl = xl_n
        }
        light_setup.light_sampler_init(ls, 2, lights_2, 40, 0)
        let qpt: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
        let sid: i32 = lights.light_sampler_sample(ls, qpt, rec.zero_vec3f(), 0.375 as f32, pmf_s)
        let sid_lo: bool = sid >= 0
        let sid_ok: bool = sid_lo && (sid < 40)
        let spmf: f32 = mem.load_f32(pmf_s)
        let spmf_ok: bool = spmf > 0.0 as f32
        c_check(sid_ok)
        c_check(spmf_ok)
        var j: i32 = 0
        var psum: f32 = 0.0 as f32
        var psum1: f32 = 0.0
        loop {
            let pj: f32 = lights.light_sampler_pmf(ls, qpt, rec.zero_vec3f(), j)
            c_check(pj >= 0.0 as f32)
            psum1 = psum + pj
            let j1: i32 = j + 1
            if !(j1 < 40) {
                break
            }
            j = j1
            psum = psum1
        }
        let adp: f32 = ffi.fabs_f32(psum1 - 1.0 as f32)
        c_check(adp < 0.01 as f32)
        let oob: f32 = lights.light_sampler_pmf(ls, qpt, rec.zero_vec3f(), 40)
        c_check(oob == 0.0 as f32)
        light_setup.light_sampler_free(ls)
        ffi.lml_free(lights_2)
    }
    c_end()
}

// Identity shading frame, seed 0. Explicit left-to-right RNG draw order.
fn test_layered_streams() {
    let mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let pdf: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/layered_reference_streams"))
    codec.write_pbrt_material(mat, rec.zero_pbrt_material())
    mem.store_i32(mat + layout.PBRT_MATERIAL_SAMPLE_COUNT, 3)
    mem.store_i32(mat + layout.PBRT_MATERIAL_MAX_DEPTH, 10)
    codec.write_pbrt_prepared_bsdf(prep, rec.PbrtPreparedBSDF { kind: 4, flags: 0, f0: 1.5 as f32, f1: 0.3 as f32, frame: rec.Frame { x: rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, y: rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, z: rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 } }, wo_local: rec.Vec3f { x: 0.36 as f32, y: 0.48 as f32, z: 0.8 as f32 }, distribution0: rec.TrowbridgeReitz { alpha_x: 0.27 as f32, alpha_y: 0.54 as f32 }, distribution1: rec.zero_trowbridge_reitz(), spec0: rec.F32x4 { x: 0.7 as f32, y: 0.7 as f32, z: 0.7 as f32, w: 0.7 as f32 }, spec1: rec.F32x4 { x: 0.65 as f32, y: 0.65 as f32, z: 0.65 as f32, w: 0.65 as f32 }, spec2: rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, material: 0, coating_g: 0.25 as f32, wo_pdf: rec.Vec3f { x: 0.36 as f32, y: 0.48 as f32, z: 0.8 as f32 } })
    mem.store_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL, mat)
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let wi: rec.Vec3f = linalg_shims.vec3_make(-0.48 as f32, 0.36 as f32, 0.8 as f32)
    let spec: rec.F32x4 = bxdf.bsdf_prepared_f_and_pdf(prep, ns, wi, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 0, pdf)
    let p: f32 = mem.load_f32(pdf)
    let f_ok: bool = c_ex_close(spec.x, 0.0908382 as f32)
    let p_ok: bool = c_ex_close(p, 0.47917953 as f32)
    c_check(f_ok)
    c_check(p_ok)
    let bs: rec.BSDFSample = bxdf.bsdf_prepared_sample(prep, ns, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 0.825 as f32, rec.Vec2f { x: 0.0625 as f32, y: 0.875 as f32 }, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 0)
    c_check(bs.pdf > 0.0 as f32)
    let x_err: f32 = ffi.fabs_f32(bs.wi.x - -0.7351941 as f32)
    c_check(x_err < 2e-5 as f32)
    let y_err: f32 = ffi.fabs_f32(bs.wi.y - -0.14317164 as f32)
    c_check(y_err < 2e-5 as f32)
    let z_err: f32 = ffi.fabs_f32(bs.wi.z - 0.6625645 as f32)
    c_check(z_err < 2e-5 as f32)
    c_end()
}

// CPU v4 reference. Distinguish the estimated PDF from the density of
// a walk that reaches a rough conductor and exits through the dielectric.
fn check_conductor_walk(d: i32, expected: f32) {
    let mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let pdf: usize = mem.stack(4, 4)
    codec.write_pbrt_material(mat, rec.zero_pbrt_material())
    mem.store_i32(mat + layout.PBRT_MATERIAL_SAMPLE_COUNT, 3)
    mem.store_i32(mat + layout.PBRT_MATERIAL_MAX_DEPTH, d)
    codec.write_pbrt_prepared_bsdf(prep, rec.PbrtPreparedBSDF { kind: 5, flags: 0, f0: 1.5 as f32, f1: 0.3 as f32, frame: rec.Frame { x: rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, y: rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, z: rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 } }, wo_local: rec.Vec3f { x: 0.36 as f32, y: 0.48 as f32, z: 0.8 as f32 }, distribution0: rec.TrowbridgeReitz { alpha_x: 0.27 as f32, alpha_y: 0.54 as f32 }, distribution1: rec.TrowbridgeReitz { alpha_x: 0.32 as f32, alpha_y: 0.48 as f32 }, spec0: rec.F32x4 { x: 0.2 as f32, y: 0.2 as f32, z: 0.2 as f32, w: 0.2 as f32 }, spec1: rec.F32x4 { x: 3.0 as f32, y: 3.0 as f32, z: 3.0 as f32, w: 3.0 as f32 }, spec2: rec.F32x4 { x: 0.65 as f32, y: 0.65 as f32, z: 0.65 as f32, w: 0.65 as f32 }, material: 0, coating_g: 0.25 as f32, wo_pdf: rec.Vec3f { x: 0.36 as f32, y: 0.48 as f32, z: 0.8 as f32 } })
    mem.store_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL, mat)
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let wi: rec.Vec3f = linalg_shims.vec3_make(-0.48 as f32, 0.36 as f32, 0.8 as f32)
    let spec: rec.F32x4 = bxdf.bsdf_prepared_f_and_pdf(prep, ns, wi, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 0, pdf)
    let p: f32 = mem.load_f32(pdf)
    let f_ok: bool = c_ex_close(spec.x, expected)
    let p_ok: bool = c_ex_close(p, 0.3142452 as f32)
    c_check(f_ok)
    c_check(p_ok)
    let bs: rec.BSDFSample = bxdf.bsdf_prepared_sample(prep, ns, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 0.825 as f32, rec.Vec2f { x: 0.25 as f32, y: 0.5 as f32 }, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 0)
    let density: f32 = bs.pdf
    if d == 1 {
        c_check(density == 0.0 as f32)
        return
    }
    let x_err: f32 = ffi.fabs_f32(bs.wi.x - 0.71337056 as f32)
    c_check(x_err < 2e-5 as f32)
    let y_err: f32 = ffi.fabs_f32(bs.wi.y - -0.22264266 as f32)
    c_check(y_err < 2e-5 as f32)
    let z_err: f32 = ffi.fabs_f32(bs.wi.z - 0.6644787 as f32)
    c_check(z_err < 2e-5 as f32)
    let energy_err: f32 = ffi.fabs_f32(bs.f.x - 3.4043481 as f32)
    c_check(energy_err < 2e-5 as f32)
    let density_err: f32 = ffi.fabs_f32(density - 2.5742948 as f32)
    c_check(density_err < 2e-5 as f32)
}

fn test_image_coordinates() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    c_begin(mem.literal("core/image_coordinates"))
    scene.scene_init(sc)
    image_io.write_entire_file(mem.literal("build/test_tmp/coords.pfm"), fixtures.k_cc_map(), 16)
    scene_files.write_text(mem.literal("build/test_tmp/coords.pbrt"), mem.literal("WorldBegin\nTranslate -1 0 0\nTexture \"cylindrical\" \"float\" \"imagemap\" \"string filename\" \"coords.pfm\" \"string mapping\" \"cylindrical\"\nTexture \"spherical\" \"float\" \"imagemap\" \"string filename\" \"coords.pfm\" \"string mapping\" \"spherical\"\nTexture \"planar\" \"float\" \"imagemap\" \"string filename\" \"coords.pfm\" \"string mapping\" \"planar\" \"vector3 v1\" [2 3 -1] \"vector3 v2\" [3 0 2] \"float udelta\" [0.25] \"float vdelta\" [-0.5]\n"))
    parser.parse_scene_file(mem.literal("build/test_tmp/coords.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/coords.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/coords.pfm"))
    let nt: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let valid: bool = nt == 3
    c_check(valid)
    if valid {
        let tex: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let d0: rec.TextureDiffs = rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: rec.zero_f32x4(), dpdx: rec.Vec3f { x: 0.0 as f32, y: 2.0 as f32, z: 3.0 as f32 }, dpdy: rec.zero_vec3f() }
        let d: rec.TextureDiffs = vec.with_texture_diffs_2(d0, rec.Vec3f { x: 1.0 as f32, y: -1.0 as f32, z: -2.0 as f32 })
        let invpi: f32 = 1.0 as f32 / 3.1415927 as f32
        let neg: f32 = -0.5 as f32 * invpi
        let tx: f32 = -3.0 as f32 * invpi
        let ty: f32 = 2.0 as f32 * invpi
        let cylinder_c: rec.ImageCoordinates = procedural.image_coordinates(tex, rec.zero_vec3f(), rec.zero_vec2f(), d)
        let cylinder0_ok: bool = c_ex_close(cylinder_c.u, 0.5 as f32)
        c_check(cylinder0_ok)
        let cylinder1_ok: bool = c_ex_close(cylinder_c.v, 1.0 as f32)
        c_check(cylinder1_ok)
        let cylinder2_ok: bool = c_ex_close(cylinder_c.dudx, invpi)
        c_check(cylinder2_ok)
        let cylinder3_ok: bool = c_ex_close(cylinder_c.dvdx, 3.0 as f32)
        c_check(cylinder3_ok)
        let cylinder4_ok: bool = c_ex_close(cylinder_c.dudy, neg)
        c_check(cylinder4_ok)
        let cylinder5_ok: bool = c_ex_close(cylinder_c.dvdy, -2.0 as f32)
        c_check(cylinder5_ok)
        let sphere_c: rec.ImageCoordinates = procedural.image_coordinates(tex + layout.PBRT_TEXTURE_SIZE, rec.zero_vec3f(), rec.zero_vec2f(), d)
        let sphere0_ok: bool = c_ex_close(sphere_c.u, 0.5 as f32)
        c_check(sphere0_ok)
        let sphere1_ok: bool = c_ex_close(sphere_c.v, 1.0 as f32)
        c_check(sphere1_ok)
        let sphere2_ok: bool = c_ex_close(sphere_c.dudx, tx)
        c_check(sphere2_ok)
        let sphere3_ok: bool = c_ex_close(sphere_c.dvdx, invpi)
        c_check(sphere3_ok)
        let sphere4_ok: bool = c_ex_close(sphere_c.dudy, ty)
        c_check(sphere4_ok)
        let sphere5_ok: bool = c_ex_close(sphere_c.dvdy, neg)
        c_check(sphere5_ok)
        let plane_c: rec.ImageCoordinates = procedural.image_coordinates(tex + 2 as usize * layout.PBRT_TEXTURE_SIZE, rec.zero_vec3f(), rec.zero_vec2f(), d)
        let plane0_ok: bool = c_ex_close(plane_c.u, 2.25 as f32)
        c_check(plane0_ok)
        let plane1_ok: bool = c_ex_close(plane_c.v, -1.5 as f32)
        c_check(plane1_ok)
        let plane2_ok: bool = c_ex_close(plane_c.dudx, 3.0 as f32)
        c_check(plane2_ok)
        let plane3_ok: bool = c_ex_close(plane_c.dvdx, 6.0 as f32)
        c_check(plane3_ok)
        let plane4_ok: bool = c_ex_close(plane_c.dudy, 1.0 as f32)
        c_check(plane4_ok)
        let plane5_ok: bool = c_ex_close(plane_c.dvdy, -1.0 as f32)
        c_check(plane5_ok)
    }
    scene.scene_free(sc)
    c_end()
}

fn test_conductor_reflectance() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    c_begin(mem.literal("core/conductor_reflectance"))
    scene.scene_init(sc)
    parser.parse_scene_file(mem.literal("tests/data/conductor-reflectance.pbrt"), sc)
    let nm = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    c_check(nm == 9)
    if nm == 9 {
        let tex = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let n = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
        let lams = rec.F32x4 { x: 430.0 as f32, y: 520.0 as f32, z: 610.0 as f32, w: 680.0 as f32 }
        // Each literal must produce the same spectral k as a named constant.
        var i: i32 = 1
        while i < nm {
            let a = bxdf.bsdf_f(mats, i, tex, n, rec.zero_vec2f(), n, n, lams)
            let b = bxdf.bsdf_f(mats, i + 1, tex, n, rec.zero_vec2f(), n, n, lams)
            c_check(b.x > 0.0 as f32)
            chk_spec4_eq(a, b)
            i = i + 2
        }
    }
    scene.scene_free(sc)
    c_end()
}

fn test_coated_conductor_roughness() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    c_begin(mem.literal("core/coated_conductor_roughness"))
    scene.scene_init(sc)
    image_io.write_entire_file(mem.literal("build/test_tmp/cc_rough.pfm"), fixtures.k_cc_map(), 16)
    scene_files.write_text(mem.literal("build/test_tmp/cc_rough.pbrt"), fixtures.k_cc_rough())
    parser.parse_scene_file(mem.literal("build/test_tmp/cc_rough.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/cc_rough.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/cc_rough.pfm"))
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let valid: bool = nm == 6
    c_check(valid)
    if valid {
        let tex: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let nt = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
        var i: i32 = 1
        while i < nm {
            let material = mats + i as usize * layout.PBRT_MATERIAL_SIZE
            bxdf.material_bake(material, tex, nt)
            // Only the last material has a static roughness distribution.
            let flags = mem.load_i32(material + layout.PBRT_MATERIAL_BAKED_FLAGS)
            c_check(((flags & 8) != 0) == (i == 5))
            i = i + 1
        }
        let n: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
        let du: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
        let top: usize = prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0
        let base: usize = prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1
        let ok1: i32 = bxdf.bsdf_prepare(mats, 1, tex, rec.zero_vec3f(), 0, n, du, rec.zero_vec2f(), rec.zero_texture_diffs(), n, rec.F32x4 { x: 430.0 as f32, y: 520.0 as f32, z: 610.0 as f32, w: 680.0 as f32 }, 0, prep)
        c_check(ok1 != 0)
        let thickness: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
        let g: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_COATING_G)
        let t_ok: bool = thickness == 0.25 as f32
        let g_ok: bool = g == 0.25 as f32
        c_check(t_ok)
        c_check(g_ok)
        let top1: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(top)
        c_check(top1.alpha_x == 0.5 as f32)
        c_check(top1.alpha_y == 0.25 as f32)
        let base1: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(base)
        c_check(base1.alpha_x == 0.75 as f32)
        c_check(base1.alpha_y == 0.5 as f32)
        let ok2: i32 = bxdf.bsdf_prepare(mats, 2, tex, rec.zero_vec3f(), 0, n, du, rec.zero_vec2f(), rec.zero_texture_diffs(), n, rec.F32x4 { x: 430.0 as f32, y: 520.0 as f32, z: 610.0 as f32, w: 680.0 as f32 }, 0, prep)
        c_check(ok2 != 0)
        let top2: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(top)
        c_check(top2.alpha_x == 0.25 as f32)
        c_check(top2.alpha_y == 0.25 as f32)
        let base2: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(base)
        c_check(base2.alpha_x == 0.25 as f32)
        c_check(base2.alpha_y == 0.125 as f32)
        let lams: rec.F32x4 = rec.F32x4 { x: 430.0 as f32, y: 520.0 as f32, z: 610.0 as f32, w: 680.0 as f32 }
        let ok3: i32 = bxdf.bsdf_prepare(mats, 3, tex, rec.zero_vec3f(), 0, n, du, rec.zero_vec2f(), rec.zero_texture_diffs(), n, lams, 0, prep)
        c_check(ok3 != 0)
        let tr3: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(top)
        let ax_ok: bool = tr3.alpha_x == 0.5 as f32
        let ay_ok: bool = tr3.alpha_y == 0.25 as f32
        c_check(ax_ok)
        c_check(ay_ok)
        let sample: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, 3, tex, rec.zero_vec3f(), 0, n, du, rec.zero_vec2f(), rec.zero_texture_diffs(), n, 0.25 as f32, rec.Vec2f { x: 0.25 as f32, y: 0.125 as f32 }, lams, 0, 0)
        let pdf: f32 = sample.pdf
        let density: f32 = bxdf.bsdf_prepared_pdf(prep, n, sample.wi, lams)
        let positive: bool = pdf > 0.0 as f32
        let abs: f32 = ffi.fabs_f32(pdf - density)
        let matches: bool = abs < 3.8146973e-6 as f32
        c_check(positive)
        c_check(matches)
        let rough: i32 = bxdf.mat_is_pure_delta_at(mats, nm, 3, 0, tex, rec.zero_vec3f(), 0, n, rec.zero_vec2f(), rec.zero_texture_diffs(), lams)
        let mirror: i32 = bxdf.mat_is_pure_delta_at(mats, nm, 4, 0, tex, rec.zero_vec3f(), 0, n, rec.zero_vec2f(), rec.zero_texture_diffs(), lams)
        let glossy_ok: bool = rough == 0
        let mirror_ok: bool = mirror == 1
        c_check(glossy_ok)
        c_check(mirror_ok)
        let staticp: usize = mats + 5 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_LAYER_FLAGS
        let flags: i32 = mem.load_i32(staticp)
        c_check(flags == 0)
    }
    scene.scene_free(sc)
    c_end()
}

fn check_to_srgb(id: i32, index: usize, expected: f32) {
    let matrix = mem.stack(layout.SQUARE_MATRIX3_SIZE, 16)
    let src = spectrum.colorspace_for_image(id)
    let dst = spectrum.colorspace_srgb()
    linalg_shims.mat3_mul(dst + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, src + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB, matrix)
    c_check(mem.load_f32(matrix + index * 4) == expected)
}

fn check_sensor_matrix(sid: i32, space: i32, kelvin: f32, index: usize, expected: f32) {
    let film = mem.stack(layout.PBRT_FILM_SIZE, 16)
    let out = mem.stack(layout.SQUARE_MATRIX3_SIZE, 16)
    mem.fill(film, 0, layout.PBRT_FILM_SIZE)
    let cs = spectrum.colorspace_for_image(space)
    mem.store_usize(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE, cs)
    film_camera.film_set_sensor_id(film, sid)
    film_camera.film_set_whitebalance(film, kelvin)
    film_camera.film_output_matrix(film, out)
    c_check(mem.load_f32(out + index * 4) == expected)
}

// Native v4 outputs around the CCT branch points and with D60 output.
fn test_sensor_calibration() {
    c_begin(mem.literal("core/sensor_calibration"))
    check_sensor_matrix(0, 1, 3200.0, 0, mem.f32_from_bits(0x403c8e96))
    check_sensor_matrix(0, 2, 3998.0, 3, mem.f32_from_bits(0xbf5d97b9))
    check_sensor_matrix(0, 3, 6997.0, 1, mem.f32_from_bits(0xbeb20f16))
    check_sensor_matrix(0, 4, 6996.0, 8, mem.f32_from_bits(0x3f5bd708))
    check_sensor_matrix(13, 1, 0.0, 0, mem.f32_from_bits(0x4082497a))
    check_sensor_matrix(13, 4, 3200.0, 2, mem.f32_from_bits(0x3eb25500))
    check_sensor_matrix(1, 3, 8000.0, 1, mem.f32_from_bits(0xbe654d85))
    check_sensor_matrix(17, 2, 3997.0, 7, mem.f32_from_bits(0xbf20e732))
    c_end()
}

fn check_illuminant(id: i32, r: f32, g: f32, b: f32) {
    let cs = spectrum.colorspace_for_image(id)
    let light = mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let swl = spectrum.swl_sample_visible(0.15625)
    let illum = spectrum.densely_sampled_eval4(light, swl.lambda)
    let xyz = spectrum.swl_to_lut4(spectrum.spectrum_cie_xyz_lut(), illum, swl)
    let rgb = linalg_shims.mat3_mul_vec3(cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, xyz)
    c_check(rgb.x == r && rgb.y == g && rgb.z == b)
}

// Exact v4 white-light samples for sRGB, DCI-P3, Rec.2020 and ACES2065-1.
fn test_illuminant_conversion() {
    c_begin(mem.literal("core/illuminant_conversion"))
    check_to_srgb(2, 2, mem.f32_from_bits(0xb3c08c95))
    check_to_srgb(3, 3, mem.f32_from_bits(0xbdff1b6f))
    check_to_srgb(4, 5, mem.f32_from_bits(0xbdbf7706))
    check_to_srgb(4, 6, mem.f32_from_bits(0xbc8cb204))
    check_illuminant(1, 98.3314437866211, 100.75242614746094, 194.76612854003906)
    check_illuminant(2, 98.76119995117188, 100.6720199584961, 186.31048583984375)
    check_illuminant(3, 103.30409240722656, 101.6530532836914, 184.90879821777344)
    check_illuminant(4, 115.45249938964844, 110.1007308959961, 182.3288116455078)
    c_end()
}

fn test_conductor_walk() {
    c_begin(mem.literal("core/coated_conductor_walk"))
    check_conductor_walk(1, 0.06997364 as f32)
    check_conductor_walk(10, 0.08024462 as f32)
    c_end()
}

// Regression 3 (D3-H2): CoatedDiffuse with thickness = 0.0 must still reach diffuse substrate
fn check_surface_delta(mat: usize, lams: rec.F32x4, expected: i32) {
    let n = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let actual = bxdf.mat_is_pure_delta_at(mat, 1, 0, 0, 0, rec.zero_vec3f(), 0, n, rec.zero_vec2f(), rec.zero_texture_diffs(), lams)
    c_check(actual == expected)
}

fn test_reg_coated_thick0() {
    let mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    c_begin(mem.literal("core/reg_coated_thick0"))
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE as i64 as usize)
    mem.store_i32(mat + layout.PBRT_MATERIAL_SAMPLE_COUNT, 1)
    mem.store_i32(mat + layout.PBRT_MATERIAL_MAX_DEPTH, 10)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE3, -1)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE4, -1)
    mem.store_i32(mat + layout.PBRT_MATERIAL_KIND, 4)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE2, -1)
    let refl: rec.Vec3f = linalg_shims.vec3_make(0.875 as f32, 0.875 as f32, 0.875 as f32)
    codec.write_vec3f(mat + layout.PBRT_MATERIAL_RGB0, refl)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.0625 as f32)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.0625 as f32)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ETA, 1.5 as f32)
    mem.store_f32(mat + layout.PBRT_MATERIAL_PARAM0, 0.0 as f32)
    mem.store_i32(mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS, 1)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.9375 as f32, 0.25 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let uv: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32)
    let u2: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.375 as f32, y: 0.625 as f32 }, 0.625 as f32)
    var fi: i32 = 0
    var fsum: f32 = 0.0 as f32
    var fsum1: f32 = 0.0
    loop {
        let ff: f32 = fi as f32
        let dx: f32 = ff * 0.01 as f32
        let dz: f32 = ff * 0.005 as f32
        let wix: f32 = 0.25 as f32 + dx
        let wi0: rec.Vec3f = linalg_shims.vec3_make(wix, 0.9375 as f32, -0.25 as f32 - dz)
        let wi: rec.Vec3f = linalg_shims.vec3_normalize(wi0)
        let f: rec.F32x4 = bxdf.bsdf_f(mat, 0, 0, ns, uv, wo, wi, lams)
        let fav: f32 = spectrum.spec_avg(f)
        fsum1 = fsum + fav
        let fi1: i32 = fi + 1
        if !(fi1 < 16) {
            break
        }
        fi = fi1
        fsum = fsum1
    }
    let favg: f32 = fsum1 / 16.0 as f32
    let f_ok0: bool = favg > 0.0625 as f32
    let f_ok1: bool = favg < 2.0 as f32
    c_check(f_ok0)
    c_check(f_ok1)
    var si: i32 = 0
    var nval: i32 = 0
    var nval1: i32 = 0
    loop {
        let bs: rec.BSDFSample = bxdf.bsdf_sample(mat, 0, 0, ns, uv, wo, (si as f32 + 0.5 as f32) / 16.0 as f32, u2, lams)
        let v0: bool = bs.pdf > 0.0 as f32
        nval1 = nval + (v0 && (bs.flags != 0)) as i32
        let si1: i32 = si + 1
        if !(si1 < 16) {
            break
        }
        si = si1
        nval = nval1
    }
    c_check(nval1 > 0)

    // A smooth coat can still scatter diffusely through its substrate or albedo.
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.0)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.0)
    // A smooth top reflection has a proportional PDF even at normal incidence.
    let coat = bxdf.bsdf_sample(mat, 0, 0, ns, uv, ns, 0.0, u2, lams)
    c_check(coat.flags == 13)
    check_surface_delta(mat, lams, 0)
    codec.write_vec3f(mat + layout.PBRT_MATERIAL_RGB0, rec.zero_vec3f())
    check_surface_delta(mat, lams, 1)
    codec.write_vec3f(mat + layout.PBRT_MATERIAL_RGB2, refl)
    check_surface_delta(mat, lams, 0)
    codec.write_vec3f(mat + layout.PBRT_MATERIAL_RGB2, rec.zero_vec3f())
    mem.store_i32(mat + layout.PBRT_MATERIAL_KIND, 5)
    check_surface_delta(mat, lams, 1)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.25)
    check_surface_delta(mat, lams, 0)
    // Subsurface materials use a dielectric interface.
    mem.store_i32(mat + layout.PBRT_MATERIAL_KIND, 10)
    check_surface_delta(mat, lams, 0)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.0)
    check_surface_delta(mat, lams, 1)
    // Within the table only 470 nm has a unit eta.
    mem.store_i32(mat + layout.PBRT_MATERIAL_KIND, 2)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.25)
    let curve = mem.stack(16 + 4 * 4, 16)
    mem.store_usize(curve, 0)
    mem.store_i32(curve + layout.PBRT_CURVE_CHANNEL, 2)
    mem.store_i32(curve + layout.PBRT_CURVE_COUNT, 4)
    codec.write_f32x4(curve + layout.PBRT_CURVE_PAIRS, rec.F32x4 { x: 470.0, y: 1.0, z: 650.0, w: 1.5 })
    mem.store_usize(mat + layout.PBRT_MATERIAL_SPECTRA, curve)
    mem.store_i32(mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS, 256)
    check_surface_delta(mat, vec.with_f32x4_0(lams, 470.0), 1)
    check_surface_delta(mat, vec.with_f32x4_0(lams, 650.0), 0)
    c_end()
}

fn test_sampler_modes() {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    c_begin(mem.literal("core/sampler_randomization"))
    var i: i64 = 0
    loop {
        let fields: rec.I32Array6 = codec.read_i32_array6(fixtures.sampler_cases() + i as usize * 24)
        film_camera.sampler_init_config(samp, fields.item0, 16, 7, fields.item1, 2, fields.item2)
        film_camera.sampler_set_resolution(samp, 48, 40)
        film_camera.sampler_start_pixel(samp, 5, 7, 3, 0)
        let u: f32 = film_camera.sampler_get_1d(samp)
        let pix: rec.Vec2f = film_camera.sampler_get_pixel_2d(samp)
        let u_bits: i32 = mem.f32_bits(u) as i32
        c_check(u_bits == fields.item3)
        let x_bits: i32 = mem.f32_bits(pix.x) as i32
        c_check(x_bits == fields.item4)
        let y_bits: i32 = mem.f32_bits(pix.y) as i32
        c_check(y_bits == fields.item5)
        let next: i64 = i + 1
        if !(next as u64 < 17 as u64) {
            break
        }
        i = next
    }
    c_end()
}

// Regression 4 (D3-H13): Stratified 2D sampler must spread across 2D strata (not diagonal.)
fn test_reg_stratified_2d() {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    c_begin(mem.literal("core/reg_stratified_2d_spread"))
    film_camera.sampler_init(samp, 6, 16, 0)
    var si: i32 = 0
    var off: i32 = 0
    var off1: i32 = 0
    loop {
        film_camera.sampler_start_pixel(samp, 2, 3, si, 0)
        let u2: rec.Vec2f = film_camera.sampler_get_2d(samp)
        let ux: f32 = u2.x
        let uy: f32 = u2.y
        let ok0: bool = ux >= 0.0 as f32
        let ok1: bool = ux < 1.0 as f32
        let ok2: bool = uy >= 0.0 as f32
        let ok3: bool = uy < 1.0 as f32
        let ok01: bool = ok0 && ok1
        c_check(ok01 && (ok2 && ok3))
        let ad: f32 = ffi.fabs_f32(ux - uy)
        off1 = off + (ad > 0.2 as f32) as i32
        let si1: i32 = si + 1
        if !(si1 < 16) {
            break
        }
        si = si1
        off = off1
    }
    c_check(off1 >= 6)
    c_end()
}

// Two auxiliary rays through an interface and a smooth triangle, followed
// by another textured surface. Use dyadic values so every check is exact.
fn test_specular_differentials() {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    let diff: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    c_begin(mem.literal("core/specular_differentials"))
    let z: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let x: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let y: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let s0: rec.SurfaceInteraction = vec.with_surface_interaction_2(rec.zero_surface_interaction(), z)
    let s1: rec.SurfaceInteraction = vec.with_surface_interaction_3(s0, z)
    let s2: rec.SurfaceInteraction = vec.with_surface_interaction_4(s1, z)
    let s3: rec.SurfaceInteraction = vec.with_surface_interaction_5(s2, x)
    let s4: rec.SurfaceInteraction = vec.with_surface_interaction_6(s3, y)
    let s5: rec.SurfaceInteraction = vec.with_surface_interaction_8(s4, 0.5 as f32)
    let s6: rec.SurfaceInteraction = vec.with_surface_interaction_15(s5, x)
    let surface: rec.SurfaceInteraction = vec.with_surface_interaction_16(s6, rec.Vec3f { x: 0.0 as f32, y: -1.0 as f32, z: 0.0 as f32 })
    codec.write_surface_interaction(si, surface)
    let r0: rec.PbrtRayDiff = rec.PbrtRayDiff { rx_origin: z, ry_origin: rec.zero_vec3f(), rx_direction: rec.zero_vec3f(), ry_direction: rec.zero_vec3f() }
    let r1: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_1(r0, z)
    let r2: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_2(r1, rec.Vec3f { x: 0.125 as f32, y: 0.0 as f32, z: -1.0 as f32 })
    let r: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_3(r2, rec.Vec3f { x: 0.0 as f32, y: 0.25 as f32, z: -1.0 as f32 })
    codec.write_pbrt_ray_diff(diff, r)
    ray_interaction.skip_ray_diffs(si, diff)
    let skipped: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let ox_ok: bool = skipped.rx_origin.x == 0.0625 as f32
    let oy_ok: bool = skipped.ry_origin.y == 0.125 as f32
    c_check(ox_ok)
    c_check(oy_ok)
    let first: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, diff)
    c_check(first.flag)
    let uv: rec.F32x4 = first.value.uv
    let start: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let reflect: bool = ray_interaction.specular_ray_diffs(si, diff, uv, z, 5, 1.0 as f32)
    c_check(reflect)
    codec.write_vec3f(si, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 2.0 as f32 })
    let second: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, diff)
    let eq: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(second.value.uv, rec.F32x4 { x: 0.875 as f32, y: 0.0 as f32, z: 0.0 as f32, w: -0.25 as f32 })
    c_check(vec.pack_flagx4(eq) == 15)
    // The proportional PDF tag must preserve the entire next footprint.
    codec.write_surface_interaction(si, surface)
    codec.write_pbrt_ray_diff(diff, start)
    c_check(ray_interaction.specular_ray_diffs(si, diff, uv, z, 13, 1.0))
    codec.write_vec3f(si, rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 })
    let coated = film_camera.project_ray_diffs(si, diff)
    let same = vec.oeq_f32x4_to_flagx4(coated.value.uv, second.value.uv)
    c_check(vec.pack_flagx4(same) == 15)
    let quadric: rec.SurfaceInteraction = vec.with_surface_interaction_11(surface, -1)
    codec.write_surface_interaction(si, quadric)
    let tilted: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_2_2(start, -0.875 as f32)
    codec.write_pbrt_ray_diff(diff, tilted)
    let front: bool = ray_interaction.specular_ray_diffs(si, diff, uv, nz, 6, 2.0 as f32)
    c_check(front)
    let t: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let tx_ok: bool = t.rx_direction.x == 0.1875 as f32
    let ty_ok: bool = t.ry_direction.y == 0.625 as f32
    let tz_ok: bool = t.rx_direction.z == -0.78125 as f32
    c_check(tx_ok)
    c_check(ty_ok)
    c_check(tz_ok)
    codec.write_pbrt_ray_diff(diff, tilted)
    c_check(ray_interaction.specular_ray_diffs(si, diff, uv, nz, 14, 2.0))
    c_check(codec.read_pbrt_ray_diff(diff).rx_direction.z == t.rx_direction.z)
    let back_si: rec.SurfaceInteraction = vec.with_surface_interaction_4(surface, nz)
    codec.write_surface_interaction(si, back_si)
    codec.write_pbrt_ray_diff(diff, start)
    let back: bool = ray_interaction.specular_ray_diffs(si, diff, uv, nz, 6, 0.5 as f32)
    c_check(back)
    let b: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let bx_ok: bool = b.rx_direction.x == -0.0625 as f32
    let by_ok: bool = b.ry_direction.y == 0.375 as f32
    c_check(bx_ok)
    c_check(by_ok)
    let diffuse: bool = ray_interaction.specular_ray_diffs(si, diff, uv, z, 1, 1.0 as f32)
    c_check(!ray_interaction.specular_ray_diffs(si, diff, uv, z, 9, 1.0))
    c_check(!ray_interaction.specular_ray_diffs(si, diff, uv, z, 21, 1.0))
    let parallel: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_2(r, x)
    codec.write_pbrt_ray_diff(diff, parallel)
    let grazing: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, diff)
    let large: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_1_1(start, 1.3421773e8 as f32)
    codec.write_pbrt_ray_diff(diff, large)
    let huge: bool = ray_interaction.specular_ray_diffs(si, diff, uv, z, 5, 1.0 as f32)
    c_check(!((diffuse || grazing.flag) || huge))

    // A tilted normal distinguishes the compensated normal dot from a vector dot.
    let oblique = linalg_shims.vec3_make(0.36, 0.48, 0.8)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_WO, oblique)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, oblique)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_DNDU, linalg_shims.vec3_make(0.8, -0.6, 0.0))
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_DNDV, linalg_shims.vec3_make(0.48, 0.64, -0.6))
    let angled = rec.F32x4 { x: 0.125, y: -0.09375, z: -0.125, w: 0.3125 }
    let incident = linalg_shims.vec3_make(-0.34375, -0.5625, -0.78515625)
    let rays = vec.with_pbrt_ray_diff_3(start, incident)
    codec.write_pbrt_ray_diff(diff, rays)
    let trans_ok = ray_interaction.specular_ray_diffs(si, diff, angled, linalg_shims.vec3_neg(oblique), 6, 1.5)
    let transmitted = codec.read_pbrt_ray_diff(diff)
    c_check(trans_ok && transmitted.ry_direction.z == -0.7113454937934875)
    codec.write_pbrt_ray_diff(diff, rays)
    let refl_ok = ray_interaction.specular_ray_diffs(si, diff, angled, oblique, 5, 1.0)
    let reflected = codec.read_pbrt_ray_diff(diff)
    c_check(refl_ok && reflected.ry_direction.z == 0.47484374046325684)
    c_end()
}

// CPU v4 picks the first child at a point and the second with the
// projected checkerboard footprint, in both precisions.
// Same orthographic footprint as v4. Filtering a nested checker over a
// full period chooses the solid child; point sampling chooses the interface.
fn test_wavefront_mix_footprint() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    let md = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 4)
    c_begin(mem.literal("core/wavefront_mix_footprint"))
    scene.scene_init(sc)
    let rc = parser.parse_scene_file(mem.literal("tests/data/wavefront-mix.pbrt"), sc)
    let n = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let ready = rc != 0 && n == 5
    c_check(ready)
    if ready {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let tex = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let cam = sc + layout.PBRT_SCENE_CAMERA
        film_camera.camera_find_min_diffs(cam, md)
        let z = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        codec.write_surface_interaction(si, rec.zero_surface_interaction())
        codec.write_vec3f(si, rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 })
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_WO, rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 })
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, z)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 })
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_DPDU, rec.Vec3f { x: 0.0625, y: 0.0, z: 0.0 })
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_DPDV, rec.Vec3f { x: 0.0, y: 0.0625, z: 0.0 })
        codec.write_vec2f(si + layout.SURFACE_INTERACTION_UV, rec.Vec2f { x: 0.25, y: 0.25 })
        let mid = si + layout.SURFACE_INTERACTION_MATERIAL
        mem.store_i32(mid, 4)
        let scale = wavefront.texture_diff_scale(sc)
        let filtered = wavefront.prepare_hit(mats, n, tex, si, cam, md, scale, 0.25, z, -1)
        c_check(mem.load_i32(mid) == 2)
        c_check(filtered.flag)
        c_check(filtered.value.uv.x == 2.0 && filtered.value.uv.w == -2.0)
        c_check(filtered.value.dpdx.x == 0.125)
        mem.store_i32(mid, 4)
        wavefront.prepare_hit(mats, n, tex, si, cam, md, scale, 0.25, z, 0)
        c_check(mem.load_i32(mid) == 2)
        mem.store_i32(sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK, 5)
        mem.store_i32(mid, 4)
        let off = wavefront.texture_diff_scale(sc)
        let point = wavefront.prepare_hit(mats, n, tex, si, cam, md, off, 0.25, z, 0)
        c_check(mem.load_i32(mid) == 1)
        c_check(point.value.dpdx.x == 0.0)
        c_check(point.value.geometric_normal.z == 1.0)

        // The no-aperture footprint is in camera space even with a rotated,
        // nonuniformly scaled view. A finite lens changes directions instead.
        let rot = mem.stack(layout.TRANSFORM_SIZE, 32)
        let stretch = mem.stack(layout.TRANSFORM_SIZE, 32)
        let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
        let ortho = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
        linalg_shims.xform_rotate_deg(23.0, rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 }, rot)
        linalg_shims.xform_scale(2.0, 3.0, 4.0, stretch)
        linalg_shims.xform_mul(rot, stretch, xf)
        film_camera.camera_init(ortho, 1, xf, 90.0, 12, 8, -0.125, 4.0, 0.0, 1.0, -1, 1, -2.0, 4.0, -3.0, 1.0)
        film_camera.camera_find_min_diffs(ortho, md)
        c_check(codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DX_POSITION).x == 0.5)
        c_check(codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DY_POSITION).y == -0.5)
        c_check(codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DX_DIRECTION).x == 0.0)
        film_camera.camera_init(ortho, 1, xf, 90.0, 12, 8, 0.125, 4.0, 0.0, 1.0, -1, 1, -2.0, 4.0, -3.0, 1.0)
        film_camera.camera_find_min_diffs(ortho, md)
        c_check(codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DX_POSITION).x == 0.0)
        c_check(codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DY_POSITION).y == 0.0)
        c_check(codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DX_DIRECTION).x > 0.0)
    }
    scene.scene_free(sc)
    c_end()
}

fn test_orthographic_differentials() {
    c_begin(mem.literal("core/orthographic_differentials"))
    let cam = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
    linalg_shims.xform_identity(xf)
    // Adding a pixel before projection rounds both coordinates to 32.5.
    // A camera-space pixel is exactly 1/4, preserving the subpixel offset.
    let pf = rec.Vec2f { x: ffi.lml_next_float_up(31.5), y: ffi.lml_next_float_down(31.5) }
    let edge = (pf.x - 31.5) * 0.25
    let lens = rec.Vec2f { x: 0.75, y: 0.5 }
    film_camera.camera_init(cam, 1, xf, 90.0, 64, 64, 0.0, 2.0, 0.0, 1.0, -1, 1, -8.0, 8.0, -8.0, 8.0)
    let ray = film_camera.camera_generate_ray(cam, pf, lens, 0.5)
    film_camera.camera_ray_diffs(cam, pf, lens, 0.5, 0.5, ray.origin, ray.direction, diff)
    let parallel = codec.read_pbrt_ray_diff(diff)
    c_check(ray.origin.x == edge - 0.125 && ray.origin.y == edge + 0.125)
    c_check(parallel.rx_origin.x == edge && parallel.ry_origin.y == edge)
    c_check(parallel.rx_origin.y == ray.origin.y && parallel.ry_origin.x == ray.origin.x)
    c_check(parallel.rx_direction.z == 1.0 && parallel.ry_direction.z == 1.0)

    // A finite aperture moves the focal points. Both auxiliary rays start
    // at the same lens point without the main ray's roundoff offset.
    film_camera.camera_init(cam, 1, xf, 90.0, 64, 64, 0.25, 2.0, 0.0, 1.0, -1, 1, -8.0, 8.0, -8.0, 8.0)
    let focused = film_camera.camera_generate_ray(cam, pf, lens, 0.5)
    film_camera.camera_ray_diffs(cam, pf, lens, 0.5, 1.0, focused.origin, focused.direction, diff)
    let cone = codec.read_pbrt_ray_diff(diff)
    c_check(focused.origin.z > 0.0 && cone.rx_origin.z == 0.0 && cone.ry_origin.z == 0.0)
    c_check(cone.rx_origin.x == 0.125 && cone.ry_origin.x == 0.125)
    let rx = linalg_shims.vec3_normalize(rec.Vec3f { x: edge, y: edge + 0.125, z: 2.0 })
    let ry = linalg_shims.vec3_normalize(rec.Vec3f { x: edge - 0.25, y: edge - 0.125, z: 2.0 })
    let dx = focused.direction.x
    let dy = focused.direction.y
    c_check(cone.rx_direction.x == dx + (rx.x - dx))
    c_check(cone.ry_direction.y == dy + (ry.y - dy))
    c_end()
}

fn test_spherical_differentials() {
    c_begin(mem.literal("core/spherical_differentials"))
    let cam = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
    linalg_shims.xform_identity(xf)
    film_camera.camera_init(cam, 2, xf, -1.0, 16, 8, 0.0, 1.0, 0.0, 1.0, -1, 0, -1.0, 1.0, -1.0, 1.0)
    // At this subpixel a reciprocal multiply changes the x derivative
    // in both precisions. Use the .05f offset from CameraBase.
    let pf = rec.Vec2f { x: 3.75, y: 2.25 }
    let lens = rec.zero_vec2f()
    let eps = 0.05 as f32
    let ray = film_camera.camera_generate_ray(cam, pf, lens, 0.5)
    let rx = film_camera.camera_generate_ray(cam, rec.Vec2f { x: pf.x + eps, y: pf.y }, lens, 0.5)
    let ry = film_camera.camera_generate_ray(cam, rec.Vec2f { x: pf.x, y: pf.y + eps }, lens, 0.5)
    film_camera.camera_ray_diffs(cam, pf, lens, 0.5, 1.0, ray.origin, ray.direction, diff)
    let aux = codec.read_pbrt_ray_diff(diff)
    let d = ray.direction
    let dx = d.x + (rx.direction.x - d.x) / eps
    let dy = d.y + (ry.direction.y - d.y) / eps
    c_check(dx < 0.0 && dy > 0.0)
    c_check(aux.rx_direction.x == d.x + (dx - d.x))
    c_check(aux.ry_direction.y == d.y + (dy - d.y))
    c_end()
}

fn test_path_mix_differentials() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    c_begin(mem.literal("core/path_mix_differentials"))
    scene.scene_init(sc)
    let rc = parser.parse_scene_file(mem.literal("tests/data/mix-footprint.pbrt"), sc)
    let n = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let ready = rc != 0 && n == 4
    c_check(ready)
    if ready {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let tex = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let z = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        codec.write_surface_interaction(si, rec.zero_surface_interaction())
        codec.write_vec3f(si, rec.Vec3f { x: 2.0, y: 0.0, z: 0.0 })
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_WO, z)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, z)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, z)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_DPDU, rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 })
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_DPDV, rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 })
        codec.write_vec2f(si + layout.SURFACE_INTERACTION_UV, rec.Vec2f { x: 0.25, y: 0.25 })
        let mid = si + layout.SURFACE_INTERACTION_MATERIAL
        mem.store_i32(mid, 3)
        path.resolve_path_mix(mats, n, 3, tex, si, 0, 0, 0, 0.0, 0.0)
        c_check(mem.load_i32(mid) == 1)
        let o = rec.Vec3f { x: 2.0, y: 0.0, z: 1.0 }
        let dx = rec.Vec3f { x: 2.0, y: 0.0, z: -1.0 }
        let dy = rec.Vec3f { x: 0.0, y: 2.0, z: -1.0 }
        let r = rec.PbrtRayDiff { rx_origin: o, ry_origin: o, rx_direction: dx, ry_direction: dy }
        codec.write_pbrt_ray_diff(diff, r)
        mem.store_i32(mid, 3)
        let filtered = path.resolve_path_mix(mats, n, 3, tex, si, diff, 0, 0, 1.0, 0.0)
        c_check(mem.load_i32(mid) == 2)
        c_check(filtered.flag)
        let uv = filtered.value.uv
        c_check(uv.x == 2.0 && uv.y == 0.0 && uv.z == 0.0 && uv.w == 2.0)
        let projected = codec.read_pbrt_ray_diff(diff)
        c_check(projected.rx_origin.x == 4.0)
        // SkipIntersection needs the incoming ray when the selected child is an interface.
        mem.store_i32(mats + 2 * layout.PBRT_MATERIAL_SIZE, 6)
        codec.write_pbrt_ray_diff(diff, r)
        mem.store_i32(mid, 3)
        path.resolve_path_mix(mats, n, 3, tex, si, diff, 0, 0, 1.0, 0.0)
        let incoming = codec.read_pbrt_ray_diff(diff)
        c_check(mem.load_i32(mid) == 2)
        c_check(incoming.rx_origin.x == 2.0)
    }
    scene.scene_free(sc)
    c_end()
}

// Regression 5: Sensor lookup, sensor-space negative sRGB preservation, MixMaterial stochastic resolution, and ray/UV differentials
fn test_reg_accuracy_parity() {
    let flt: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let mats: usize = ffi.lml_alloc_zero((layout.PBRT_MATERIAL_SIZE * 3) as i64)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let cam: usize = mem.stack(layout.PBRT_CAMERA_SIZE, 16)
    let md: usize = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 4)
    let diff: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    c_begin(mem.literal("core/reg_accuracy_parity_2026"))
    let sid_nk: i32 = film_camera.film_lookup_sensor_id(mem.literal("nikon_d850"))
    let sid_cie: i32 = film_camera.film_lookup_sensor_id(mem.literal("cie1931"))
    let k_nk0: bool = sid_nk >= 1
    let k_nk1: bool = sid_nk <= 17
    let k_cie: bool = sid_cie == 0
    c_check(k_nk0)
    c_check(k_nk1)
    c_check(k_cie)
    film_camera.filter_init_default(flt)
    let fok: i32 = film_camera.film_init(film, 2, 2, 0, 0, 2, 2, 1.0 as f32, flt)
    let fb: bool = fok != 0
    c_check(fb)
    if fb {
        let swl0: rec.SampledWavelengths = rec.SampledWavelengths { lambda: rec.F32x4 { x: 520.0 as f32, y: 520.0 as f32, z: 520.0 as f32, w: 520.0 as f32 }, density: rec.zero_f32x4() }
        let swl520: rec.SampledWavelengths = vec.with_sampled_wavelengths_1(swl0, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 })
        film_camera.film_add_sample(film, 0, 0, rec.F32x4 { x: 100.0 as f32, y: 100.0 as f32, z: 100.0 as f32, w: 100.0 as f32 }, swl520, 1.0 as f32)
        let iok: i32 = film_camera.film_to_image(film, 1.0 as f32, img)
        let ib: bool = iok != 0
        c_check(ib)
        if ib {
            let r520: f32 = ffi.lml_img_get_channel(img, 0, 0, 0, 0)
            let g520: f32 = ffi.lml_img_get_channel(img, 0, 0, 1, 0)
            let kr_neg: bool = r520 < -0.05 as f32
            let kg_pos: bool = g520 > 0.5 as f32
            c_check(kr_neg)
            c_check(kg_pos)
            ffi.lml_img_free(img)
        }
        film_camera.film_free(film)
    }
    let m2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE
    let m2_amt: usize = m2 + layout.PBRT_MATERIAL_ROUGHNESS_U
    mem.store_i32(m2 + layout.PBRT_MATERIAL_KIND, 9)
    mem.store_i32(m2 + layout.PBRT_MATERIAL_TEXTURE0, 0)
    mem.store_i32(m2 + layout.PBRT_MATERIAL_TEXTURE1, 1)
    mem.store_i32(m2 + layout.PBRT_MATERIAL_TEXTURE2, -1)
    mem.store_f32(m2_amt, 0.5 as f32)
    mem.fill(si, 0, layout.SURFACE_INTERACTION_SIZE as i64 as usize)
    let p_si: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.5 as f32, 2.0 as f32)
    let wo_si: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let n_si: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let dpdu_si: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, 0.0 as f32, 0.0 as f32)
    let dpdv_si: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 2.0 as f32, 0.0 as f32)
    let si_n_p: usize = si + layout.SURFACE_INTERACTION_NORMAL
    let si_dpdu_p: usize = si + layout.SURFACE_INTERACTION_DPDU
    let si_dpdv_p: usize = si + layout.SURFACE_INTERACTION_DPDV
    let si_mat_p: usize = si + layout.SURFACE_INTERACTION_MATERIAL
    codec.write_vec3f(si, p_si)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_WO, wo_si)
    codec.write_vec3f(si_n_p, n_si)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, n_si)
    codec.write_vec3f(si_dpdu_p, dpdu_si)
    codec.write_vec3f(si_dpdv_p, dpdv_si)
    mem.store_i32(si_mat_p, 2)
    let r0: i32 = bxdf.resolve_mix_material(mats, 3, 2, 0, si)
    let r1: i32 = bxdf.resolve_mix_material(mats, 3, 2, 0, si)
    let rmat: i32 = mem.load_i32(si_mat_p)
    let km_eq: bool = r0 == r1
    let km_st: bool = r0 == rmat
    let km_0: bool = r0 == 0
    let km_child: bool = km_0 || (r0 == 1)
    c_check(km_eq)
    c_check(km_st)
    c_check(km_child)
    mem.store_f32(m2_amt, 0.375 as f32)
    var mix_i: i32 = 0
    var mix_bits: i64 = 0
    var mix_count: i32 = 0
    var mix_sum: i32 = 0
    var mix_out: i64 = 0
    loop {
        mem.store_f32(si, mix_i as u32 as f32)
        let mix_id: i32 = bxdf.resolve_mix_material(mats, 3, 2, 0, si)
        mix_sum = mix_count + mix_id
        let mix_or: i64 = mix_bits | (mix_id as u32 as i64 << (mix_i & 63) as u32 as i64)
        mix_out = if mix_i as u32 < 64 as u32 { mix_or } else { mix_bits }
        let mix_next: i32 = mix_i + 1
        if !(mix_next as u32 < 65536 as u32) {
            break
        }
        mix_i = mix_next
        mix_bits = mix_out
        mix_count = mix_sum
    }
    let mix_match: bool = mix_out == -6336335869647141534
    let mix_frequency: bool = mix_sum == 24464
    c_check(mix_match)
    c_check(mix_frequency)
    codec.write_vec3f(si, p_si)
    mem.store_f32(m2_amt, 0.5 as f32)
    let ds1: f32 = film_camera.camera_diff_scale(1)
    let ds16: f32 = film_camera.camera_diff_scale(16)
    let kds1: bool = ds1 == 1.0 as f32
    let kds16: bool = ds16 == 0.25 as f32
    c_check(kds1)
    c_check(kds16)
    linalg_shims.xform_identity(xf)
    film_camera.camera_init(cam, 0, xf, 90.0 as f32, 100, 100, 0.25 as f32, 2.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    let lens_ray: rec.Ray = film_camera.camera_generate_ray(cam, rec.Vec2f { x: 50.0 as f32, y: 50.0 as f32 }, rec.Vec2f { x: 0.75 as f32, y: 0.5 as f32 }, 0.5 as f32)
    c_check(lens_ray.origin.z > 0.0 as f32)
    film_camera.camera_init(cam, 0, xf, 90.0 as f32, 100, 100, 0.0 as f32, 1000.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    film_camera.camera_find_min_diffs(cam, md)
    let pf: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 50.0 as f32, y: 50.0 as f32 }, 50.0 as f32)
    let ray: rec.Ray = film_camera.camera_generate_ray(cam, pf, rec.zero_vec2f(), 0.0 as f32)
    let ro: rec.Vec3f = ray.origin
    let p0_z2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 2.0 as f32)
    codec.write_vec3f(si, p0_z2)
    film_camera.camera_ray_diffs(cam, pf, rec.zero_vec2f(), 0.0 as f32, 1.0 as f32, ro, ray.direction, diff)
    let proj: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, diff)
    c_check(proj.flag)
    let adudx_p: f32 = ffi.fabs_f32(proj.value.uv.x)
    let kd_p0: bool = adudx_p > 0.015 as f32
    let kd_p1: bool = adudx_p < 0.025 as f32
    c_check(kd_p0)
    c_check(kd_p1)
    let uvd_a_foot: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam, 0.0, md, 1.0 as f32, si)
    let uvd_a: rec.F32x4 = uvd_a_foot.uv
    let adudx_a: f32 = ffi.fabs_f32(uvd_a.x)
    let advdx_a: f32 = ffi.fabs_f32(uvd_a.y)
    let mag_a: f32 = adudx_a + advdx_a
    let kd_a0: bool = mag_a > 0.005 as f32
    let kd_a1: bool = mag_a < 0.03 as f32
    c_check(kd_a0)
    c_check(kd_a1)
    let off_pf: rec.Vec2f = vec.with_vec2f_0(rec.Vec2f { x: 88.0 as f32, y: 21.0 as f32 }, 88.0 as f32)
    let off_ray: rec.Ray = film_camera.camera_generate_ray(cam, off_pf, rec.zero_vec2f(), 0.5 as f32)
    film_camera.camera_ray_diffs(cam, off_pf, rec.zero_vec2f(), 0.5 as f32, 1.0 as f32, ro, off_ray.direction, diff)
    let off_res: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let auxx_err: f32 = ffi.fabs_f32(off_res.rx_direction.x - 0.5593158 as f32)
    c_check(auxx_err < 1e-6 as f32)
    let auxy_err: f32 = ffi.fabs_f32(off_res.ry_direction.y - 0.4072109 as f32)
    c_check(auxy_err < 1e-6 as f32)
    codec.write_vec3f(si, rec.Vec3f { x: 1.0 as f32, y: 0.5 as f32, z: 2.0 as f32 })
    let oblique_foot: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam, 0.0, md, 1.0 as f32, si)
    let oblique: rec.F32x4 = oblique_foot.uv
    let ob0_err: f32 = ffi.fabs_f32(oblique.x - 0.012000478 as f32)
    c_check(ob0_err < 2e-6 as f32)
    let ob1_err: f32 = ffi.fabs_f32(oblique.y - 0.00018689863 as f32)
    c_check(ob1_err < 2e-6 as f32)
    let ob2_err: f32 = ffi.fabs_f32(oblique.z - -0.006894944 as f32)
    c_check(ob2_err < 2e-6 as f32)
    let ob3_err: f32 = ffi.fabs_f32(oblique.w - -0.009626618 as f32)
    c_check(ob3_err < 2e-6 as f32)
    codec.write_pbrt_cam_min_diff(md, rec.zero_pbrt_cam_min_diff())
    codec.write_vec3f(si, rec.Vec3f { x: 13.0 as f32, y: 9.0 as f32, z: 12.0 as f32 })
    let no_spread: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam, 0.0, md, 1.0 as f32, si)
    let no_uv_eq: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(no_spread.uv, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    c_check(vec.pack_flagx4(no_uv_eq) == 15)
    codec.write_vec3f(si, rec.Vec3f { x: 1.75 as f32, y: 0.25 as f32, z: 0.0 as f32 })
    codec.write_vec3f(si_n_p, rec.Vec3f { x: 0.6 as f32, y: 0.8 as f32, z: 0.0 as f32 })
    let plane_x: rec.PbrtRayDiff = rec.PbrtRayDiff { rx_origin: rec.zero_vec3f(), ry_origin: rec.zero_vec3f(), rx_direction: rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, ry_direction: rec.zero_vec3f() }
    let plane_xy: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_3(plane_x, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 })
    codec.write_pbrt_ray_diff(diff, plane_xy)
    let plane: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, diff)
    let plane_err: f32 = ffi.fabs_f32(plane.value.dpdx.y - 1.3125 as f32)
    c_check(plane_err < 5e-8 as f32)
    codec.write_vec3f(si_n_p, n_si)
    let small_u: rec.Vec3f = linalg_shims.vec3_make(1.4901161e-8 as f32, 0.0 as f32, 0.0 as f32)
    let small_v: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.4901161e-8 as f32, 0.0 as f32)
    codec.write_vec3f(si_dpdu_p, small_u)
    codec.write_vec3f(si_dpdv_p, small_v)
    let small_uv: rec.F32x4 = film_camera.si_uv_diffs_from_dp(si, small_u, small_v)
    let small_ok: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(small_uv, rec.F32x4 { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 })
    c_check(vec.pack_flagx4(small_ok) == 15)
    c_end()
    ffi.lml_free(mats)
}

// Regression 6: Empty file, INT_MIN/overflow/bare +/-, large int->float, bool mismatch, Include cycle
fn test_reg_parser_556_robust() {
    let lex: usize = mem.stack(layout.PBRT_LEX_SIZE, 8)
    let pl: usize = mem.stack(layout.PBRT_PARAM_LIST_SIZE, 8)
    let arena: usize = mem.stack(layout.PBRT_PL_ARENA_SIZE, 8)
    let cnt: usize = mem.stack(4, 4)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    c_begin(mem.literal("core/reg_parser_556_robust"))
    lexer.pl_arena_init(arena)
    lexer.lex_init(lex, mem.literal("\"integer vals\" [ -2147483648 2147483647 0 -1 ] \"integer bad_i\" [ + - 2147483648 -2147483649 ] \"float fvals\" [ 10000000000 ] \"bool b_ok\" [ true false ] \"bool b_bad\" [ 123 \"nope\" ] \"bool b_sbad\" 123 \"integer i_sbad\" -2147483649 \"integer i_smin\" -2147483648"), 254)
    lexer.pl_parse_arena(lex, pl, arena)
    mem.store_i32(cnt, 0)
    let iv: usize = lexer.pl_get_ints(pl, mem.literal("vals"), cnt)
    let iv_c: i32 = mem.load_i32(cnt)
    let ok_ivc: bool = iv_c == 4
    let ok_iv: bool = ok_ivc && (iv != 0)
    c_check(ok_iv)
    if ok_iv {
        let iv0: i32 = mem.load_i32(iv)
        let iv1: i32 = mem.load_i32(iv + 4)
        let iv2: i32 = mem.load_i32(iv + 8)
        let iv3: i32 = mem.load_i32(iv + 12)
        let k_min: bool = iv0 == -2147483648
        let k_max: bool = iv1 == 2147483647
        let k_z: bool = iv2 == 0
        let k_m1: bool = iv3 == -1
        c_check(k_min)
        c_check(k_max)
        c_check(k_z)
        c_check(k_m1)
    }
    mem.store_i32(cnt, -1)
    lexer.pl_get_ints(pl, mem.literal("bad_i"), cnt)
    let bi_c: i32 = mem.load_i32(cnt)
    c_check(bi_c == 0)
    mem.store_i32(cnt, 0)
    let fv: usize = lexer.pl_get_floats(pl, mem.literal("fvals"), cnt)
    let fv_c: i32 = mem.load_i32(cnt)
    let ok_fvc: bool = fv_c == 1
    let ok_fv: bool = ok_fvc && (fv != 0)
    c_check(ok_fv)
    if ok_fv {
        let f0: f32 = mem.load_f32(fv)
        let adf: f32 = ffi.fabs_f32(f0 - 1e10 as f32)
        c_check(adf <= 1024.0 as f32)
    }
    mem.store_i32(cnt, 0)
    let bo: usize = lexer.pl_get_ints(pl, mem.literal("b_ok"), cnt)
    let bo_c: i32 = mem.load_i32(cnt)
    let ok_boc: bool = bo_c == 2
    let ok_bo: bool = ok_boc && (bo != 0)
    c_check(ok_bo)
    if ok_bo {
        let bo0: i32 = mem.load_i32(bo)
        let bo1: i32 = mem.load_i32(bo + 4)
        let k_bo0: bool = bo0 == 1
        let k_bo1: bool = bo1 == 0
        c_check(k_bo0)
        c_check(k_bo1)
    }
    mem.store_i32(cnt, -1)
    lexer.pl_get_ints(pl, mem.literal("b_bad"), cnt)
    let bb_c: i32 = mem.load_i32(cnt)
    c_check(bb_c == 0)
    mem.store_i32(cnt, -1)
    lexer.pl_get_ints(pl, mem.literal("b_sbad"), cnt)
    let bsb_c: i32 = mem.load_i32(cnt)
    c_check(bsb_c == 0)
    mem.store_i32(cnt, -1)
    lexer.pl_get_ints(pl, mem.literal("i_sbad"), cnt)
    let isb_c: i32 = mem.load_i32(cnt)
    c_check(isb_c == 0)
    mem.store_i32(cnt, 0)
    let ism: usize = lexer.pl_get_ints(pl, mem.literal("i_smin"), cnt)
    let ism_c: i32 = mem.load_i32(cnt)
    let ok_ismc: bool = ism_c == 1
    let ok_ism: bool = ok_ismc && (ism != 0)
    c_check(ok_ism)
    if ok_ism {
        let ism0: i32 = mem.load_i32(ism)
        c_check(ism0 == -2147483648)
    }
    lexer.lex_free(lex)
    lexer.pl_arena_free(arena)
    lexer.pl_arena_init(arena)
    lexer.lex_init(lex, mem.literal("\"integer dup_a\" [ 64 ] \"integer dup_a\" [ 128 ] \"integer dup_b\" [ 128 ] \"integer dup_b\" [ 64 ] \"float dup_f\" [ 1.25 ] \"float dup_f\" [ 3.5 ] \"string dup_s\" \"first\" \"string dup_s\" \"second\" \"rgb dup_c\" [ 0.1 0.2 0.3 ] \"rgb dup_c\" [ 0.4 0.5 0.6 ] \"rgb dup_t\" [ 0.2 0.2 0.2 ] \"texture dup_t\" \"tex_last\" \"texture dup_u\" \"tex_first\" \"rgb dup_u\" [ 0.7 0.8 0.9 ]"), 352)
    lexer.pl_parse_arena(lex, pl, arena)
    mem.store_i32(cnt, 0)
    let da: usize = lexer.pl_get_ints(pl, mem.literal("dup_a"), cnt)
    let da_c: i32 = mem.load_i32(cnt)
    let ok_dac: bool = da_c == 1
    let ok_da: bool = ok_dac && (da != 0)
    c_check(ok_da)
    if ok_da {
        let da0: i32 = mem.load_i32(da)
        c_check(da0 == 128)
    }
    mem.store_i32(cnt, 0)
    let db: usize = lexer.pl_get_ints(pl, mem.literal("dup_b"), cnt)
    let db_c: i32 = mem.load_i32(cnt)
    let ok_dbc: bool = db_c == 1
    let ok_db: bool = ok_dbc && (db != 0)
    c_check(ok_db)
    if ok_db {
        let db0: i32 = mem.load_i32(db)
        c_check(db0 == 64)
    }
    mem.store_i32(cnt, 0)
    let dfp: usize = lexer.pl_get_floats(pl, mem.literal("dup_f"), cnt)
    let df_c: i32 = mem.load_i32(cnt)
    let ok_dfc: bool = df_c == 1
    let ok_df: bool = ok_dfc && (dfp != 0)
    c_check(ok_df)
    if ok_df {
        let df_v: f32 = mem.load_f32(dfp)
        c_check(df_v == 3.5 as f32)
    }
    let ds: usize = lexer.pl_get_str(pl, mem.literal("dup_s"), 0)
    let ok_dsp: bool = ds != 0
    c_check(ok_dsp)
    if ok_dsp {
        let ds_eq: i32 = ffi.lml_str_eq(ds, mem.literal("second"))
        c_check(ds_eq != 0)
    }
    mem.store_i32(cnt, 0)
    let dc: usize = lexer.pl_get_floats(pl, mem.literal("dup_c"), cnt)
    let dc_c: i32 = mem.load_i32(cnt)
    let ok_dcc: bool = dc_c == 3
    let ok_dc: bool = ok_dcc && (dc != 0)
    c_check(ok_dc)
    if ok_dc {
        let dc0: f32 = mem.load_f32(dc)
        let dc2: f32 = mem.load_f32(dc + 8)
        let dc0_a: f32 = ffi.fabs_f32(dc0 - 0.4 as f32)
        let k_dc0: bool = dc0_a < 0.001 as f32
        let dc2_a: f32 = ffi.fabs_f32(dc2 - 0.6 as f32)
        let k_dc2: bool = dc2_a < 0.001 as f32
        c_check(k_dc0)
        c_check(k_dc2)
    }
    let dt_tex: usize = lexer.pl_get_tex_name(pl, mem.literal("dup_t"))
    let ok_dtp: bool = dt_tex != 0
    c_check(ok_dtp)
    if ok_dtp {
        let dt_eq: i32 = ffi.lml_str_eq(dt_tex, mem.literal("tex_last"))
        c_check(dt_eq != 0)
    }
    let dt_str: usize = lexer.pl_get_str(pl, mem.literal("dup_t"), mem.literal("fallback"))
    let dt_fb_eq: i32 = ffi.lml_str_eq(dt_str, mem.literal("fallback"))
    c_check(dt_fb_eq != 0)
    let du_tex: usize = lexer.pl_get_tex_name(pl, mem.literal("dup_u"))
    c_check(du_tex == 0)
    mem.store_i32(cnt, 0)
    let du: usize = lexer.pl_get_floats(pl, mem.literal("dup_u"), cnt)
    let du_c: i32 = mem.load_i32(cnt)
    let ok_duc: bool = du_c == 3
    let ok_du: bool = ok_duc && (du != 0)
    c_check(ok_du)
    if ok_du {
        let du0: f32 = mem.load_f32(du)
        let du0_a: f32 = ffi.fabs_f32(du0 - 0.7 as f32)
        c_check(du0_a < 0.001 as f32)
    }
    lexer.lex_free(lex)
    lexer.pl_arena_free(arena)
    let we: i32 = scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_556_empty.pbrt"), fixtures.s_556_empty())
    c_check(we != 0)
    scene.scene_init(sc)
    let pe: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_556_empty.pbrt"), sc)
    c_check(pe != 0)
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_556_empty.pbrt"))
    let a_path = mem.literal("build/test_tmp/test_pbrt_556_cyc_a.pbrt")
    let b_path = mem.literal("build/test_tmp/test_pbrt_556_cyc_b.pbrt")
    let c_path = mem.literal("build/test_tmp/test_pbrt_556_cyc_c.pbrt")

    // Read C -> B -> A first. Both relative spellings must resolve before
    // a parse failure can establish that the loader rejected a cycle.
    c_check(scene_files.write_text(a_path, mem.literal("# leaf\n")) != 0)
    c_check(scene_files.write_text(b_path, mem.literal("Include \"./test_pbrt_556_cyc_a.pbrt\"\n")) != 0)
    c_check(scene_files.write_text(c_path, mem.literal("Include \"../test_tmp/test_pbrt_556_cyc_b.pbrt\"\n")) != 0)
    scene.scene_init(sc)
    c_check(parser.parse_scene_file(c_path, sc) != 0)
    scene.scene_free(sc)

    c_check(scene_files.write_text(a_path, mem.literal("Include \"test_pbrt_556_cyc_a.pbrt\"\n")) != 0)
    c_check(scene_files.write_text(b_path, mem.literal("Include \"./test_pbrt_556_cyc_c.pbrt\"\n")) != 0)
    scene.scene_init(sc)
    c_check(parser.parse_scene_file(a_path, sc) == 0)
    scene.scene_free(sc)
    scene.scene_init(sc)
    c_check(parser.parse_scene_file(b_path, sc) == 0)
    scene.scene_free(sc)
    ffi.lml_fs_remove(a_path)
    ffi.lml_fs_remove(b_path)
    ffi.lml_fs_remove(c_path)
    c_end()
}

fn check_sample_bits(got: f32, expected: usize, i: i64) {
    let want: i32 = mem.load_i32(expected + i as usize * 4)
    c_check(mem.f32_bits(got) as i32 == want)
}

fn test_volpath_rng() {
    let seg: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let sh: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    c_begin(mem.literal("core/volpath_rng_streams"))
    let tr: rec.F32x4 = spectrum.fast_exp4(rec.F32x4 { x: 0.0 as f32, y: -0.25 as f32, z: -1.0 as f32, w: -100.0 as f32 })
    c_check(mem.f32_bits(tr.x) == 1065353216)
    c_check(mem.f32_bits(tr.y) == 1061642109)
    c_check(mem.f32_bits(tr.z) == 1052531378)
    c_check(mem.f32_bits(tr.w) == 27)
    sampling.seed_medium_rng(seg, 0.25 as f32, 0.75 as f32)
    let origin = rec.Vec3f { x: 1.0 as f32, y: -2.0 as f32, z: 0.5 as f32 }
    let direction = rec.Vec3f { x: 0.5 as f32, y: -0.0 as f32, z: -1.0 as f32 }
    // Direct v4 RNG(Hash(o), Hash(d) ^ Hash(x, y, sample, depth, seed)).
    sampling.seed_shadow_rng(sh, origin, direction, 10, 31, 19, 2, -7)
    var i: i64 = 0
    loop {
        let a: f32 = film_camera.rng_uniform_f32(seg)
        let b: f32 = film_camera.rng_uniform_f32(sh)
        check_sample_bits(a, fixtures.v4_segment(), i)
        check_sample_bits(b, fixtures.v4_shadow(), i)
        let next: i64 = i + 1
        if !(next as u64 < 5 as u64) {
            break
        }
        i = next
    }
    sampling.seed_wavefront_medium_rng(sh, origin, direction, 4.0, 10, 31, 19, 2, -7)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1062331104)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1026828124)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1060687156)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1043908202)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1064977629)
    // Exercise each key independently without changing the ray.
    sampling.seed_shadow_rng(sh, origin, direction, 11, 31, 19, 2, -7)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1064593698)
    sampling.seed_shadow_rng(sh, origin, direction, 10, 32, 19, 2, -7)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1058006897)
    sampling.seed_shadow_rng(sh, origin, direction, 10, 31, 20, 2, -7)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1016601873)
    sampling.seed_shadow_rng(sh, origin, direction, 10, 31, 19, 3, -7)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1064669904)
    sampling.seed_shadow_rng(sh, origin, direction, 10, 31, 19, 2, -6)
    c_check(mem.f32_bits(film_camera.rng_uniform_f32(sh)) == 1056350500)
    c_end()
}

// In the one-wall scene both rays hit exactly one diffuse surface and
// escape. Sobol starts at 2. Direct lighting and BSDF use 1+2 each.
// Only VolPath reserves uRR at depth one, even though it cannot terminate.
fn check_first_bounce_dimensions(sc: usize) {
    let sam: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let ray: rec.Ray = film_camera.camera_generate_ray(sc, rec.Vec2f { x: 4.25 as f32, y: 4.0 as f32 }, rec.zero_vec2f(), 0.5 as f32)
    let lambda: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    film_camera.sampler_init(sam, 3, 8, 7)
    film_camera.sampler_set_resolution(sam, 8, 8)
    let dim: usize = sam + layout.PBRT_SAMPLER_DIMENSION
    film_camera.sampler_start_pixel(sam, 4, 4, 0, 2)
    path.path_li(sc, ray, lambda, sam)
    let pd: i32 = mem.load_i32(dim)
    c_check(pd == 8)
    film_camera.sampler_start_pixel(sam, 4, 4, 0, 2)
    volpath.volpath_li(sc, ray, lambda, sam)
    let vd: i32 = mem.load_i32(dim)
    c_check(vd == 9)
}

fn test_mesh_dimensions() {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let power: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    c_begin(mem.literal("core/mesh_light_dimensions"))
    scene.scene_init(sc)
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_light_dims.pbrt"), mem.literal("LookAt 0 1 3  0 1 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"zsobol\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 4 \"string lightsampler\" \"bvh\"\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"rgb L\" [10 10 10] \"bool twosided\" true\nShape \"trianglemesh\" \"point3 P\" [-1 3 1 1 3 1 0 3 0 -1 3 0] \"integer indices\" [0 1 2 0 2 3]\nAttributeEnd\nMaterial \"diffuse\" \"rgb reflectance\" [ 0.7 0.5 0.3 ]\nShape \"trianglemesh\" \"point3 P\" [ -2 0 -2 2 0 -2 2 3 -2 -2 3 -2 ] \"integer indices\" [ 0 1 2 0 2 3 ]\n\n"))
    let pw: bool = w != 0
    c_check(pw)
    if pw {
        let p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/pbrt_minst_light_dims.pbrt"), sc)
        let parsed: bool = p != 0
        c_check(parsed)
        if parsed {
            let f: i32 = scene.scene_finalize(sc)
            let ready: bool = f != 0
            c_check(ready)
            if ready {
                check_first_bounce_dimensions(sc)
                let n: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
                let two: bool = n == 2
                c_check(two)
                if two {
                    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                    let a0: f32 = mem.load_f32(lights_2 + layout.PBRT_LIGHT_P0)
                    let a1: f32 = mem.load_f32(lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_P0)
                    let first: bool = a0 == 1.0 as f32
                    let second: bool = a1 == 0.5 as f32
                    c_check(first)
                    c_check(second)
                    codec.write_pbrt_light_sampler(power, rec.zero_pbrt_light_sampler())
                    light_setup.light_sampler_init(power, 1, lights_2, 2, meshes)
                    let p0: f32 = lights.light_sampler_pmf(power, rec.zero_vec3f(), rec.zero_vec3f(), 0)
                    let p1: f32 = lights.light_sampler_pmf(power, rec.zero_vec3f(), rec.zero_vec3f(), 1)
                    check_abs_error(p0, 0.6666667 as f32, 1e-6 as f32)
                    check_abs_error(p1, 0.33333334 as f32, 1e-6 as f32)
                    light_setup.light_sampler_free(power)
                    let hit: i32 = shapes.tri_intersect(meshes, 0, 1, rec.Vec3f { x: -0.75 as f32, y: -1.0 as f32, z: -2.75 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, 10.0 as f32, si)
                    let found: bool = hit != 0
                    c_check(found)
                    if found {
                        let id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
                        c_check(id == 1)
                    }
                }
            }
        }
    }
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_light_dims.pbrt"))
    c_end()
}

// v4 Filter::Evaluate, Integral and FilterSampler::Sample, including an
// asymmetric Gaussian, an interior point and negative Mitchell/Lanczos lobes.
fn check_abs_error(v: f32, want: f32, tol: f32) {
    let a: f32 = ffi.fabs_f32(v - want)
    c_check(a <= tol)
}

// v4 SampleSphericalTriangle and InvertSphericalTriangleSample values for
// one face. The light PMF (2/3) is not part of the conditional density.
fn check_projected(light: usize, mesh: usize, ns: rec.Vec3f, x: f32, z: f32, fwd: f32, rev: f32) {
    let err_value: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let nl: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let p: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, -2.0 as f32)
    let n: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let s: rec.LightLiSample = lights.path_sample_li(light, mesh, p, ns, rec.Vec2f { x: 0.1875 as f32, y: 0.75 as f32 }, 0.625 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 })
    c_check(s.valid == 1)
    let wi: rec.Vec3f = s.wi
    let pdf: f32 = s.pdf
    let pt: rec.Vec3f = s.point
    let px: f32 = pt.x
    let pz: f32 = pt.z
    let b: rec.LightLiSample = lights.bdpt_sample_li(light, mesh, p, ns, rec.Vec2f { x: 0.1875 as f32, y: 0.75 as f32 }, 0.625 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 }, nl, err_value)
    let bn: rec.Vec3f = codec.read_vec3f(nl)
    let density: bool = b.pdf == pdf
    let xok: bool = b.point.x == px
    let zok: bool = b.point.z == pz
    let normal: bool = bn.y == 1.0 as f32
    c_check(density)
    c_check(xok)
    c_check(zok)
    c_check(normal)
    let query: f32 = lights.path_area_pdf(light, mesh, 73, p, ns, pt, n, wi, rec.zero_vec2f())
    let wrong: f32 = lights.path_area_pdf(light, mesh, 1, p, ns, pt, n, wi, rec.zero_vec2f())
    c_check(wrong == 0.0 as f32)
    check_abs_error(px, x, 3e-5 as f32)
    check_abs_error(pz, z, 3e-5 as f32)
    check_abs_error(pdf, fwd, 0.0003 as f32)
    check_abs_error(query, rev, 0.001 as f32)
}

// Extremely small and nearly hemispherical faces must use the old uniform
// area draw, *and* evaluate its matching converted density at a BSDF hit.
fn check_triangle_fallback(light: usize, mesh: usize, p: rec.Vec3f) {
    let n: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let s: rec.LightLiSample = lights.path_sample_li(light, mesh, p, n, rec.Vec2f { x: 0.25 as f32, y: 0.75 as f32 }, 0.125 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 })
    let ref: rec.LightLiSample = lights.light_sample_li(light, mesh, p, n, rec.Vec2f { x: 0.25 as f32, y: 0.75 as f32 }, 0.125 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 }, 1)
    let pdf: f32 = s.pdf
    let query: f32 = lights.path_area_pdf(light, mesh, 73, p, n, s.point, n, s.wi, rec.zero_vec2f())
    let positive: bool = pdf > 0.0 as f32
    let finite: bool = pdf < mem.f32_from_bits(0x7f800000)
    let same: bool = pdf == ref.pdf
    let reverse: bool = pdf == query
    c_check(positive)
    c_check(finite)
    c_check(same)
    c_check(reverse)
}

// b=(1/4,1/4,1/2) on face 0. The x terms cancel at the sampled point,
// not in its error bound. Check both the stored interval and the ray.
fn check_triangle_emission(light: usize, mesh: usize) {
    let le: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    let valid: i32 = bdpt.light_sample_le(light, mesh, rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, rec.Vec2f { x: 0.25 as f32, y: 0.5 as f32 }, 0.125 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 }, le)
    let ok_value: bool = valid == 1
    c_check(ok_value)
    if !ok_value {
        return
    }
    let sample: rec.LightLeSample = codec.read_light_le_sample(le)
    let p: rec.Vec3f = sample.point
    let e: rec.Vec3f = sample.position_error
    let o: rec.Vec3f = ray_interaction.offset_ray_origin(p, e, sample.normal, sample.direction)
    let x_ok: bool = p.x == 0.0 as f32
    let ex_ok: bool = e.x == 1.7881402e-7 as f32
    let ey_ok: bool = e.y == 1.4305115e-6 as f32
    let y_ok: bool = o.y == 3.0000017 as f32
    c_check(x_ok)
    c_check(ex_ok)
    c_check(ey_ok)
    c_check(y_ok)
}

// CPU v4 visible normals, their density, and the sampled and reconstructed
// dielectric PDFs. The latter two can differ by a few rounding steps.
fn check_ggx_pole(alpha: f32, wo: rec.Vec3f, uc: f32, u: rec.Vec2f, expected: rec.F32x4) {
    let tr = rec.TrowbridgeReitz { alpha_x: alpha, alpha_y: alpha }
    let wm = scattering.tr_sample_wm(tr, wo, u)
    c_check(linalg_shims.shading_dot(wo, wm) * wo.z > 0.0)
    c_check(wm.z == expected.x && scattering.tr_d_wm(tr, wo, wm) == expected.y)
    let m = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
    mem.fill(m, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(m + layout.PBRT_MATERIAL_KIND, 2)
    mem.store_i32(m + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(m + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(m + layout.PBRT_MATERIAL_TEXTURE2, -1)
    mem.store_f32(m + layout.PBRT_MATERIAL_ROUGHNESS_U, alpha)
    mem.store_f32(m + layout.PBRT_MATERIAL_ROUGHNESS_V, alpha)
    mem.store_f32(m + layout.PBRT_MATERIAL_ETA, 1.5)
    bxdf.material_bake(m, 0, 0)
    let n = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let t = linalg_shims.vec3_make(1.0, 0.0, 0.0)
    let s = bxdf.dielectric_sample_world(m, n, t, wo, uc, u, 0)
    c_check(s.pdf == expected.z)
    if expected.z == 0.0 {
        c_check(s.f.x == 0.0)
    } else {
        c_check(s.f.x > 0.0 && bxdf.dielectric_pdf_world(m, n, t, wo, s.wi) == expected.w)
    }
}

fn test_ggx_pole() {
    c_begin(mem.literal("core/ggx_pole"))
    // At either pole the tangent is +X. At exactly 0.99999f the pole
    // branch is still used. One binary32 step below it the tangent is +Y.
    let tr = rec.TrowbridgeReitz { alpha_x: 1.0, alpha_y: 1.0 }
    let u = rec.Vec2f { x: 0.25, y: 0.0 }
    let top = scattering.tr_sample_wm(tr, linalg_shims.vec3_make(0.0, 0.0, 1.0), u)
    let bottom = scattering.tr_sample_wm(tr, linalg_shims.vec3_make(0.0, 0.0, -1.0), u)
    c_check(top.x >= 0.5 && top.y == 0.0 && top.z > 0.0)
    c_check(bottom.x == top.x && bottom.y == top.y && bottom.z == top.z)
    let z = mem.f32_from_bits(0x3f7fff58)
    let below = mem.f32_from_bits(0x3f7fff57)
    let edge = scattering.tr_sample_wm(tr, linalg_shims.vec3_make(ffi.sqrt_f32(1.0 as f32 - z * z), 0.0, z), u)
    let outer = scattering.tr_sample_wm(tr, linalg_shims.vec3_make(ffi.sqrt_f32(1.0 as f32 - below * below), 0.0, below), u)
    c_check(edge.x > 0.5 && outer.y == 0.5)
    // Near-rim coating samples previously produced backfacing normals.
    let wo0 = linalg_shims.vec3_make(mem.f32_from_bits(0xbdee8023), mem.f32_from_bits(0xbcbaceff), mem.f32_from_bits(0xbf7e30ee))
    let u0 = rec.Vec2f { x: mem.f32_from_bits(0x3f7fffa2), y: mem.f32_from_bits(0x3f0c1d61) }
    let ref0 = rec.F32x4 { x: mem.f32_from_bits(0x3e4a13c8), y: mem.f32_from_bits(0x37e99b2a), z: 0.0, w: 0.0 }
    check_ggx_pole(mem.f32_from_bits(0x3d0186e3), wo0, mem.f32_from_bits(0x3f7a7a4c), u0, ref0)
    let wo1 = linalg_shims.vec3_make(mem.f32_from_bits(0x3eb8d17b), mem.f32_from_bits(0xbc0d79ef), mem.f32_from_bits(0xbf6ebab1))
    let u1 = rec.Vec2f { x: mem.f32_from_bits(0x3f7fffac), y: mem.f32_from_bits(0x3f7d3539) }
    let ref1 = rec.F32x4 { x: mem.f32_from_bits(0x3f059e14), y: mem.f32_from_bits(0x3741ad89), z: 0.0, w: 0.0 }
    check_ggx_pole(mem.f32_from_bits(0x3c23d70a), wo1, mem.f32_from_bits(0x3f215cdf), u1, ref1)
    // Actual transmitted samples on the two sides of the interface.
    let wo2 = linalg_shims.shading_normalize(linalg_shims.vec3_make(0.015625, 0.00390625, 1.0))
    let u2 = rec.Vec2f { x: 0.25, y: 0.125 }
    let ref2 = rec.F32x4 { x: mem.f32_from_bits(0x3f7d552f), y: mem.f32_from_bits(0x403c10a5), z: mem.f32_from_bits(0x41c80a24), w: mem.f32_from_bits(0x41c80a1e) }
    check_ggx_pole(0.25, wo2, 0.5, u2, ref2)
    let wo3 = linalg_shims.vec3_neg(wo2)
    let ref3 = rec.F32x4 { x: mem.f32_from_bits(0x3f7d552f), y: mem.f32_from_bits(0x403c10a5), z: mem.f32_from_bits(0x412c83a8), w: mem.f32_from_bits(0x412c83a2) }
    check_ggx_pole(0.25, wo3, 0.5, u2, ref3)
    c_end()
}

// CPU v4 uses binary32 literals for the GGX cutoffs in both precisions.
fn test_ggx_cutoffs() {
    c_begin(mem.literal("core/ggx_cutoffs"))
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat + layout.PBRT_MATERIAL_KIND, 2)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ETA, 1.5)
    let threshold: f32 = 1.0 as f32 / 1000.0 as f32
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_V, threshold)
    c_check((bxdf.dielectric_is_smooth_reg(mat, 0) != 0) == (threshold < 1e-3 as f32))
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.25)
    bxdf.material_bake(mat, 0, 0)
    c_check(mem.load_f32(mat + layout.PBRT_MATERIAL_BAKED3) == 1e-4 as f32)
    let regular = scattering.tr_regularize(rec.TrowbridgeReitz { alpha_x: 0.0, alpha_y: 0.25 })
    c_check(regular.alpha_x == 0.1 as f32)
    c_check(regular.alpha_y == 0.3 as f32)
    let tr = rec.TrowbridgeReitz { alpha_x: 1.0, alpha_y: 1.0 }
    let grazing = rec.Vec3f { x: 1.0, y: 0.0, z: 1.0 as f32 / 10000.0 as f32 }
    c_check(scattering.tr_d(tr, grazing) == 0.0 as f32)
    // After normalization, wh.z lies between 0.99999f and 0.99999 in FP64.
    let tilted = scattering.tr_sample_wm(tr, rec.Vec3f { x: 0.004474, y: 0.0, z: 1.0 }, rec.Vec2f { x: 0.25, y: 0.0 })
    c_check(tilted.x > 0.5 as f32)
    let rim = scattering.tr_sample_wm(tr, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, rec.Vec2f { x: 1.0, y: 0.0 })
    c_check(rim.z == mem.f32_from_bits(0x358637bd))
    c_end()
}

fn check_knot(knots: usize, size: i32, x: f32, idx: i32, left: f32, right: f32) {
    let pw: rec.ParamWeight = bssrdf.measured_param_weights(knots, size, x)
    let a: bool = pw.index == idx
    let b: bool = pw.weight0 == left
    let c: bool = pw.weight1 == right
    c_check(a)
    c_check(b)
    c_check(c)
}

// A zero-density endpoint must remain strictly outside the sampled point.
fn check_measured_axis(i: i32, n: i32, t: f32) {
    let s = bssrdf.measured_project_axis(i, n, t, t, 1.0 as f32 - t)
    let back = s.x * (n as f32) - (i as f32)
    c_check(back > 0.0 as f32 && back < 1.0 as f32 && s.y == back)
}

fn test_measured_knots() {
    c_begin(mem.literal("core/measured_knots"))
    // A 4-wide [1,k,0,0] table ends on an empty cell. The mirror
    // case has a leading plateau in a 32-wide table. Some widths
    // need two successive representable steps to avoid the boundary.
    check_measured_axis(1, 3, 1.0)
    check_measured_axis(14, 31, 0.0)
    check_measured_axis(5, 6, 0.0)
    check_measured_axis(4, 11, 1.0)
    check_measured_axis(1, 3, 0.0)
    check_measured_axis(4, 6, 1.0)
    check_knot(fixtures.near_knots(), 1, 1.0 as f32, 0, 1.0 as f32, 0.0 as f32)
    check_knot(fixtures.near_knots(), 3, -1.0 as f32, 0, 1.0 as f32, 0.0 as f32)
    check_knot(fixtures.near_knots(), 3, 1.0 as f32, 0, 0.00048804283 as f32, 0.99951196 as f32)
    check_knot(fixtures.near_knots(), 3, 1.0004883 as f32, 1, 1.0 as f32, 0.0 as f32)
    check_knot(fixtures.near_knots(), 3, 1.5002441 as f32, 1, 0.5 as f32, 0.5 as f32)
    check_knot(fixtures.near_knots(), 3, 3.0 as f32, 1, 0.0 as f32, 1.0 as f32)
    check_knot(fixtures.wide_knots(), 2, 0.0625 as f32, 0, 0.93749994 as f32, 0.06250006 as f32)
    c_end()
}

fn check_measured_angle(mat: usize, wo: rec.Vec3f, u: rec.Vec2f, wl: rec.F32x4, expected_f: f32, expected_p: f32) {
    let s = bssrdf.measured_bsdf_sample(mat, wo, u, wl)
    let v = bssrdf.measured_bsdf_f_and_pdf(mat, wo, s.wi, wl, 0)
    c_check(s.f.x == v.x && s.f.y == v.y && s.f.z == v.z && s.f.w == v.w)
    c_check(s.pdf == bssrdf.measured_bsdf_pdf(mat, wo, s.wi))
    c_check(s.f.x == expected_f && s.pdf == expected_p)
}

// Nonuniform 2x2 RGL table, one phi, two theta knots, 362.7f and 828.125f nm.
// Check all four lanes and both density paths against CPU v4.
fn test_measured_brdf() {
    c_begin(mem.literal("core/measured_brdf"))
    let id = bssrdf.measured_bsdf_load(mem.literal("tests/data/measured.bsdf"))
    c_check(id >= 0)
    if id < 0 {
        c_end()
        return
    }
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    let pdf = mem.stack(4, 4)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE0, id)
    let wo = rec.Vec3f { x: 0.36, y: 0.48, z: 0.8 }
    let wi = rec.Vec3f { x: -wo.y, y: wo.x, z: wo.z }
    let u = rec.Vec2f { x: 0.328125, y: 0.453125 }
    let wl = rec.F32x4 { x: 409.875, y: 534.125, z: 627.75, w: 765.0 }
    let f = bssrdf.measured_bsdf_f_and_pdf(mat, wo, wi, wl, pdf)
    let p = mem.load_f32(pdf)
    let sample = bssrdf.measured_bsdf_sample(mat, wo, u, wl)
    let pole = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let pole_pdf = bssrdf.measured_bsdf_pdf(mat, pole, pole)
    c_check(bssrdf.measured_bsdf_pdf(mat, wo, wi) == p)
    c_check(f.x == mem.f32_from_bits(0x3e0c0978))
    c_check(f.y == mem.f32_from_bits(0x3e11e06d))
    c_check(f.z == mem.f32_from_bits(0x3e1646e7))
    c_check(f.w == mem.f32_from_bits(0x3e1cba45))
    c_check(p == mem.f32_from_bits(0x3d717aee))
    c_check(sample.wi.x == mem.f32_from_bits(0xbe02ebf9))
    c_check(sample.wi.y == mem.f32_from_bits(0xbe2bad8e))
    c_check(sample.wi.z == mem.f32_from_bits(0x3f7a3ec1))
    c_check(sample.f.x == mem.f32_from_bits(0x3dd22df7))
    c_check(sample.f.y == mem.f32_from_bits(0x3dd9c936))
    c_check(sample.f.z == mem.f32_from_bits(0x3ddf847f))
    c_check(sample.f.w == mem.f32_from_bits(0x3de7eb79))
    c_check(sample.pdf == mem.f32_from_bits(0x3e30dfd7))
    c_check(pole_pdf == mem.f32_from_bits(0x4822c2ab))
    // The VNDF row inversion rounds just above one. Keep the small azimuth offset.
    let edge_z: f32 = 0.734375
    let edge_wo = rec.Vec3f { x: ffi.sqrt_f32(1.0 as f32 - edge_z * edge_z), y: 0.0, z: edge_z }
    let edge = bssrdf.measured_bsdf_sample(mat, edge_wo, rec.Vec2f { x: 0.25, y: mem.f32_from_bits(0x3f7fffff) }, wl)
    let reval = bssrdf.measured_bsdf_f_and_pdf(mat, edge_wo, edge.wi, wl, pdf)
    c_check(reval.x == edge.f.x)
    c_check(bssrdf.measured_bsdf_pdf(mat, edge_wo, edge.wi) == edge.pdf)
    c_check(edge.wi.x == mem.f32_from_bits(0xbf582586))
    c_check(edge.wi.y == mem.f32_from_bits(0x338a7787))
    c_check(edge.wi.z == mem.f32_from_bits(0x3f092c80))
    c_check(edge.f.x == mem.f32_from_bits(0x3e4bae22))
    c_check(edge.pdf == mem.f32_from_bits(0x3f11ef76))
    // Azimuths 2*Pi*k/8192 for k=856 and 7136 straddle the seam.
    // At the pole, cos(theta_m) rounds to one even for a nonzero tilt.
    let end = mem.f32_from_bits(0x3f7fffff)
    check_measured_angle(mat, rec.Vec3f { x: mem.f32_from_bits(0x3f09a29d), y: mem.f32_from_bits(0x3ed41e4c), z: edge_z }, rec.Vec2f { x: 0.25, y: 1.0 as f32 - end }, wl, mem.f32_from_bits(0x3e2087ac), mem.f32_from_bits(0x3ee76e09))
    check_measured_angle(mat, rec.Vec3f { x: mem.f32_from_bits(0x3eefa087), y: mem.f32_from_bits(0xbefbb024), z: edge_z }, rec.Vec2f { x: 0.25, y: end }, wl, mem.f32_from_bits(0x3e5f4d4d), mem.f32_from_bits(0x3f11ef79))
    check_measured_angle(mat, pole, rec.Vec2f { x: 0.0078125, y: 0.25 }, wl, mem.f32_from_bits(0x3da448a6), mem.f32_from_bits(0x453d85b6))
    // The 3x3 VNDF has theta slices at 0, .5, .875, 1. The first is the
    // outer product of (7,3,7), the middle two of (2,0,2), and the last is
    // zero. The uniform 2x2 luminance is 2^-128 on the first slice and 1
    // elsewhere. Only the middle spectra vary from 1 to 2 along y.
    let cell_id = bssrdf.measured_bsdf_load(mem.literal("tests/data/measured-cell.bsdf"))
    c_check(cell_id >= 0)
    if cell_id >= 0 {
        mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE0, cell_id)
        // Preserve exact interior knots with positive density on both sides.
        let row = bssrdf.measured_bsdf_sample(mat, pole, rec.Vec2f { x: 0.25, y: 0.5 }, wl)
        c_check(row.pdf == mem.f32_from_bits(0x3f229f89))
        let column = bssrdf.measured_bsdf_sample(mat, pole, rec.Vec2f { x: 0.5, y: 0.875 }, wl)
        c_check(column.pdf == mem.f32_from_bits(0x3d5beabc))
        // A zero-density knot stays on the positive side of the interval.
        let sparse = bssrdf.measured_bsdf_sample(mat, edge_wo, rec.Vec2f { x: 0.5, y: 0.5 }, wl)
        c_check(sparse.pdf == mem.f32_from_bits(0x26907c81))
        // An empty conditional row inverts to (0,0), not the middle spectrum.
        let mirror = rec.Vec3f { x: -edge_wo.x, y: 0.0, z: edge_z }
        let empty_f = bssrdf.measured_bsdf_f_and_pdf(mat, edge_wo, mirror, wl, pdf)
        c_check(empty_f.x == mem.f32_from_bits(0x3eae4c41))
        c_check(mem.load_f32(pdf) == 0.0)
        // An all-zero VNDF must produce no sample.
        let zero_wo = rec.Vec3f { x: ffi.sqrt_f32(0.75), y: 0.0, z: 0.5 }
        let zero_s = bssrdf.measured_bsdf_sample(mat, zero_wo, rec.Vec2f { x: 0.5, y: 0.5 }, wl)
        c_check(zero_s.pdf == 0.0)
    }
    c_end()
}

fn uv_reference(a: f32, b: f32, c: f32) -> f32 {
    let p: f32 = a * -2.0 as f32
    let q: f32 = b * 1.125 as f32
    let r: f32 = c * 0.75 as f32
    return (p + q) + r
}

// With constant UVs, v4 passes the full cross product to CoordinateSystem.
// The 2^-100 component exercises geometry scaling. Cross.x must stay 1/4.
fn test_flat_uv_derivative() {
    c_begin(mem.literal("core/flat_uv_derivative"))
    let mesh = mem.stack(layout.PBRT_TRI_MESH_SIZE, 16)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let uv = mem.stack(24, 16)
    let n = mem.stack(36, 16)
    mem.fill(uv, 0, 24)
    codec.write_vec3f(n, linalg_shims.vec3_make(0.0, 0.0, 1.0))
    codec.write_vec3f(n + layout.VEC3F_SIZE, linalg_shims.vec3_make(0.0, 0.125, 1.0))
    codec.write_vec3f(n + 2 as usize * layout.VEC3F_SIZE, linalg_shims.vec3_make(mem.f32_from_bits(0x0d800000), 0.0, -1.0))
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: fixtures.tri_p(), normals: n, uv, indices: fixtures.tri_i(), mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 })
    shapes.tri_fill_si(mesh, 0, 0, linalg_shims.vec3_make(0.0, -1.0, 0.0), 1.0, 0.5, 0.25, 0.25, si)
    let du = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDU)
    let dv = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDV)
    c_check(du.x == 0.9375 && du.z == -0.25 && dv.y == 1.0)
    c_end()
}

fn test_uv_order() {
    let p: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let n: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let uv: usize = mem.stack(layout.VEC2F_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let hit_uv: usize = si + layout.SURFACE_INTERACTION_UV
    c_begin(mem.literal("core/uv_order"))
    var i: i32 = 1
    loop {
        let b: f32 = i as u32 as f32 / 257.0 as f32
        let a: f32 = (1.0 as f32 - b) * 0.5 as f32
        let w0: rec.Vec3f = rec.Vec3f { x: a, y: 0.0, z: 0.0 }
        let w1: rec.Vec3f = vec.with_vec3f_1(w0, b)
        let w: rec.Vec3f = vec.with_vec3f_2(w1, a)
        shapes.tri_point_uv(fixtures.uv_order_mesh(), 0, w, p, n, uv, 0)
        let actual: f32 = mem.load_f32(uv)
        let expected: f32 = uv_reference(a, b, a)
        c_check(actual == expected)
        shapes.tri_fill_si(fixtures.uv_order_mesh(), 0, 0, rec.Vec3f { x: 0.0 as f32, y: -1.0 as f32, z: 0.0 as f32 }, 1.0 as f32, a, b, a, si)
        let hit_u: f32 = mem.load_f32(hit_uv)
        c_check(hit_u == expected)
        let next: i32 = i + 1
        if !(next as u32 < 257 as u32) {
            break
        }
        i = next
    }
    c_end()
}

fn test_triangle_medium_vertex() {
    let pos: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let normal: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let error: usize = mem.stack(layout.VEC3F_SIZE, 4)
    c_begin(mem.literal("core/tri_medium_fp"))
    let r: rec.Vec3fF32Result = spherical_triangle.tri_spherical(fixtures.tri_mesh(), 0, rec.Vec3f { x: -0.5330631 as f32, y: 0.23205437 as f32, z: 1.300216 as f32 }, rec.zero_vec3f(), rec.Vec2f { x: 0.36025775 as f32, y: 0.65879196 as f32 }, rec.zero_vec3f(), true)
    check_abs_error(r.a.x, 0.57984614 as f32, 0.0 as f32)
    check_abs_error(r.a.y, 0.20503065 as f32, 0.0 as f32)
    check_abs_error(r.a.z, 0.21512319 as f32, 0.0 as f32)
    check_abs_error(r.b, 10.040633 as f32, 0.0 as f32)
    shapes.tri_point_uv(fixtures.tri_mesh(), 0, rec.Vec3f { x: 0.40808374 as f32, y: 0.25981888 as f32, z: 0.33209735 as f32 }, pos, normal, 0, error)
    let pt: rec.Vec3f = codec.read_vec3f(pos)
    let rad: rec.Vec3f = codec.read_vec3f(error)
    check_abs_error(pt.x, -0.22425121 as f32, 0.0 as f32)
    check_abs_error(pt.y, 2.4 as f32, 0.0 as f32)
    check_abs_error(pt.z, 4.6641946 as f32, 0.0 as f32)
    check_abs_error(rad.y, 1.1920929e-6 as f32, 0.0 as f32)
    let warp: rec.Vec3fF32Result = spherical_triangle.tri_spherical(fixtures.tri_mesh(), 0, rec.Vec3f { x: 0.62196875 as f32, y: -1.5999992 as f32, z: 3.8704476 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, rec.Vec2f { x: 0.68467313 as f32, y: 0.9342823 as f32 }, rec.zero_vec3f(), true)
    check_abs_error(warp.a.x, 0.3001855 as f32, 0.0 as f32)
    check_abs_error(warp.a.y, 0.039830945 as f32, 0.0 as f32)
    check_abs_error(warp.a.z, 0.6599836 as f32, 0.0 as f32)
    check_abs_error(warp.b, 5.8341594 as f32, 0.0 as f32)
    let tilt: rec.Vec3fF32Result = spherical_triangle.tri_spherical(fixtures.tri_mesh(), 0, rec.Vec3f { x: -0.2195854 as f32, y: -0.4857718 as f32, z: 5.1468368 as f32 }, rec.Vec3f { x: -0.89948076 as f32, y: 0.39278474 as f32, z: -0.19145393 as f32 }, rec.Vec2f { x: 0.56119263 as f32, y: 0.78822565 as f32 }, rec.zero_vec3f(), true)
    c_check(tilt.a.x == mem.f32_from_bits(0x3f143890))
    c_check(tilt.a.y == mem.f32_from_bits(0x3d89357b))
    c_check(tilt.a.z == mem.f32_from_bits(0x3eb54183))
    c_check(tilt.b == mem.f32_from_bits(0x40c5ad70))
    let wide: rec.Vec3fF32Result = spherical_triangle.tri_spherical(fixtures.wide_tri(), 0, rec.Vec3f { x: 0.030325651 as f32, y: 2.184459 as f32, z: 5.571776 as f32 }, rec.zero_vec3f(), rec.Vec2f { x: 0.94554347 as f32, y: 0.9478341 as f32 }, rec.zero_vec3f(), true)
    let weights: rec.Vec3f = wide.a
    check_abs_error(weights.x, 0.09353781 as f32, 0.0 as f32)
    check_abs_error(weights.y, 0.30604848 as f32, 0.0 as f32)
    check_abs_error(weights.z, 0.6004137 as f32, 0.0 as f32)
    shapes.tri_point_uv(fixtures.wide_tri(), 0, weights, pos, normal, 0, error)
    let wide_p: rec.Vec3f = codec.read_vec3f(pos)
    check_abs_error(wide_p.z, 5.8129244 as f32, 0.0 as f32)
    c_end()
}

// A geometric normal and a tangent shading normal intentionally disagree.
// Only BSDFs with exactly one active side offset the sampling context.
fn check_origin_side(si: usize, prep: usize, kind: i32, expected: f32) {
    let o: rec.Vec3f = bxdf.direct_light_origin(si, prep, kind)
    check_abs_error(o.y, expected, 0.0 as f32)
}

// (0.75 * 0.625) / 9 differs by one ulp from (0.75 / 9) * 0.625.
fn check_delta_attenuation(kind: i32) {
    let lt = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    let source = mem.stack(layout.PBRT_EMISSION_SIZE, 16)
    mem.fill(lt, 0, layout.PBRT_LIGHT_SIZE)
    mem.fill(source, 0, layout.PBRT_EMISSION_SIZE)
    mem.store_f32(source + layout.PBRT_EMISSION_VALUES, 0.625)
    mem.store_i32(lt + layout.PBRT_LIGHT_KIND, kind)
    mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 0.75)
    codec.write_vec3f(lt + layout.PBRT_LIGHT_DIRECTION, linalg_shims.vec3_make(0.0, 0.0, 1.0))
    mem.store_i32(lt + layout.PBRT_LIGHT_SPECTRUM_KIND, 2)
    mem.store_usize(lt + layout.PBRT_LIGHT_SPECTRUM_TABLE, source)
    let p = linalg_shims.vec3_make(0.0, 0.0, 3.0)
    let li = lights.path_sample_li(lt, 0, p, rec.zero_vec3f(), rec.zero_vec2f(), 0.5, lights.splat4(360.0))
    c_check(li.radiance.x == 0.46875 as f32 / 9.0 as f32)
}

fn test_light_origin() {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    c_begin(mem.literal("core/light_origin"))
    check_delta_attenuation(0)
    check_delta_attenuation(1)
    check_delta_attenuation(7)
    codec.write_surface_interaction(si, rec.zero_surface_interaction())
    codec.write_pbrt_prepared_bsdf(prep, rec.zero_pbrt_prepared_bsdf())
    let wo: usize = si + layout.SURFACE_INTERACTION_WO
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_ERROR, rec.Vec3f { x: 0.0 as f32, y: 0.125 as f32, z: 0.0 as f32 })
    codec.write_vec3f(wo, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 })
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 })
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 })
    let r: usize = prep + layout.PBRT_PREPARED_BSDF_SPEC0
    check_origin_side(si, 0, 5, 0.12500001 as f32)
    check_origin_side(si, prep, 3, 0.0 as f32)
    codec.write_f32x4(r, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.25 as f32, w: 0.0 as f32 })
    check_origin_side(si, prep, 3, 0.12500001 as f32)
    codec.write_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.25 as f32 })
    check_origin_side(si, prep, 3, 0.0 as f32)
    codec.write_f32x4(r, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    check_origin_side(si, prep, 3, -0.12500001 as f32)
    let eta: usize = prep + layout.PBRT_PREPARED_BSDF_F0
    mem.store_f32(eta, 1.5 as f32)
    check_origin_side(si, prep, 2, 0.0 as f32)
    mem.store_f32(eta, 1.0 as f32)
    check_origin_side(si, prep, 2, -0.12500001 as f32)
    codec.write_vec3f(wo, rec.Vec3f { x: 0.0 as f32, y: -1.0 as f32, z: 0.0 as f32 })
    check_origin_side(si, 0, 1, -0.12500001 as f32)

    // Alpha tests hash the exact shadow direction. Both ends of the
    // segment must leave their position intervals before subtraction.
    let limit = mem.stack(4, 4)
    let target = linalg_shims.vec3_make(0.0, 2.0, 0.0)
    let error = linalg_shims.vec3_make(0.0, 0.25, 0.0)
    let nl = linalg_shims.vec3_make(0.0, -1.0, 0.0)
    let ray = ray_interaction.spawn_ray_to_interaction(si, target, error, nl, limit)
    c_check(ray.origin.y == ffi.lml_next_float_up(0.125))
    c_check(ray.direction.y == -ffi.lml_next_float_up(-1.625))
    c_end()
}

fn check_patch(light: usize, height: f32, ns: rec.Vec3f, x: f32, z: f32, forward: f32, reverse: f32) {
    let err_value: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let nl: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let p: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, height, -2.0 as f32)
    let s: rec.LightLiSample = lights.path_sample_li(light, 0, p, ns, rec.Vec2f { x: 0.1875 as f32, y: 0.75 as f32 }, 0.625 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 })
    let b: rec.LightLiSample = lights.bdpt_sample_li(light, 0, p, ns, rec.Vec2f { x: 0.1875 as f32, y: 0.75 as f32 }, 0.625 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 }, nl, err_value)
    let pt: rec.Vec3f = s.point
    let bn: rec.Vec3f = codec.read_vec3f(nl)
    let rev: f32 = lights.path_area_pdf(light, 0, 0, p, ns, pt, bn, s.wi, rec.zero_vec2f())
    check_abs_error(bn.y, -1.0 as f32, 1e-6 as f32)
    check_abs_error(pt.x, x, 3e-5 as f32)
    check_abs_error(pt.z, z, 3e-5 as f32)
    let tol: f32 = if height < 0.0 as f32 { 0.015625 as f32 } else { 3e-5 as f32 }
    check_abs_error(s.pdf, forward, tol)
    check_abs_error(b.pdf, forward, tol)
    check_abs_error(rev, reverse, tol)
}

// Reference densities and endpoint bounds from v4. The rectangle samples
// solid angle, while the warped patch applies the local area Jacobian.
fn check_patch_density(light: usize, p: rec.Vec3f, x: f32, y: f32, want: f32, error_y: f32) {
    let err_value = mem.stack(layout.VEC3F_SIZE, 4)
    let nl = mem.stack(layout.VEC3F_SIZE, 4)
    let ns = linalg_shims.vec3_normalize(rec.Vec3f { x: 0.0, y: 2.0, z: -1.0 })
    let u = rec.Vec2f { x: x / 257.0, y: y / 257.0 }
    let s = lights.bdpt_sample_li(light, 0, p, ns, u, 0.625, rec.F32x4 { x: 460.0, y: 510.0, z: 550.0, w: 610.0 }, nl, err_value)
    let pe = codec.read_vec3f(err_value)
    c_check(s.pdf == want)
    c_check(pe.y == error_y)
}

fn test_patch_incident() {
    let patch: usize = mem.stack(layout.BILINEAR_PATCH_DATA_SIZE, 8)
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let light: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    c_begin(mem.literal("core/patch_incident"))
    codec.write_bilinear_patch_data(patch, rec.zero_bilinear_patch_data())
    codec.write_vec3f(patch, rec.Vec3f { x: -2.0 as f32, y: 4.0 as f32, z: -1.0 as f32 })
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P01, rec.Vec3f { x: -2.0 as f32, y: 4.0 as f32, z: 1.0 as f32 })
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P10, rec.Vec3f { x: 1.0 as f32, y: 4.0 as f32, z: -1.0 as f32 })
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P11, rec.Vec3f { x: 1.0 as f32, y: 4.0 as f32, z: 1.0 as f32 })
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    mem.store_i32(shape, 3)
    mem.store_usize(shape + layout.PBRT_SHAPE_EXTRA, patch)
    c_check(shapes_ext.bilinear_area(shape) == 6.0)
    codec.write_pbrt_light(light, rec.zero_pbrt_light())
    mem.store_i32(light, 3)
    codec.write_vec3f(light + layout.PBRT_LIGHT_RGB, rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32 })
    mem.store_f32(light + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, shape)
    mem.store_f32(light + layout.PBRT_LIGHT_P0, 6.0 as f32)
    let nx: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let ny: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    check_patch(light, 1.0 as f32, rec.zero_vec3f(), -1.3166965 as f32, 0.3295107 as f32, 2.8402684 as f32, 2.8402684 as f32)
    check_patch(light, 1.0 as f32, ny, -1.2939383 as f32, 0.2717874 as f32, 2.6080737 as f32, 2.6080735 as f32)
    check_patch(light, 1.0 as f32, nx, -1.4418289 as f32, 0.27857733 as f32, 3.2364335 as f32, 3.2364337 as f32)
    check_patch(light, -500.0 as f32, ny, -1.4375 as f32, 0.5 as f32, 42338.08 as f32, 42338.08 as f32)
    check_patch_density(light, rec.Vec3f { x: -2.375, y: 0.0, z: -0.75 }, 178.5, 241.5, 3.168881893157959, 0.0)
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P11, rec.Vec3f { x: 1.0, y: 4.9, z: 1.0 })
    check_patch_density(light, rec.Vec3f { x: -3.875, y: 0.0, z: -0.625 }, 73.5, 236.5, 7.419070243835449, 6.67572021484375e-6)

    // The same point under an axis swap and a non-affine UV map.
    let base = lights.area_pdf(light, rec.Vec2f { x: 0.25, y: 0.75 })
    let swapped = rec.Vec2f { x: 0.75, y: 0.25 }
    c_check(base != lights.area_pdf(light, swapped))
    mem.store_i32(patch + layout.BILINEAR_PATCH_DATA_HAS_UV, 1)
    codec.write_vec2f(patch + layout.BILINEAR_PATCH_DATA_UV01, rec.Vec2f { x: 1.0, y: 0.0 })
    codec.write_vec2f(patch + layout.BILINEAR_PATCH_DATA_UV10, rec.Vec2f { x: 0.0, y: 1.0 })
    codec.write_vec2f(patch + layout.BILINEAR_PATCH_DATA_UV11, rec.Vec2f { x: 1.0, y: 1.0 })
    c_check(base == lights.area_pdf(light, swapped))
    codec.write_vec2f(patch + layout.BILINEAR_PATCH_DATA_UV01, rec.Vec2f { x: 0.0, y: 1.0 })
    codec.write_vec2f(patch + layout.BILINEAR_PATCH_DATA_UV10, rec.Vec2f { x: 1.0, y: 0.0 })
    codec.write_vec2f(patch + layout.BILINEAR_PATCH_DATA_UV11, rec.Vec2f { x: 2.0, y: 1.0 })
    c_check(base == lights.area_pdf(light, rec.Vec2f { x: 0.4375, y: 0.75 }))

    // v4 normal cone and 3 by 3 area for a warped patch.
    codec.write_vec3f(patch, rec.zero_vec3f())
    let right = linalg_shims.vec3_make(2.0, 0.0, 0.0)
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P10, right)
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P01, linalg_shims.vec3_make(0.0, 2.0, 0.0))
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P11, linalg_shims.vec3_make(2.6875, 2.0, -1.5))
    let cone = shapes_ext.bilinear_normal_bounds(shape)
    c_check(cone.axis.x == mem.f32_from_bits(0x3e7e40e6))
    c_check(cone.cos_theta == mem.f32_from_bits(0x3f68ca1a))
    c_check(shapes_ext.bilinear_area(shape) == mem.f32_from_bits(0x40a803a3))

    // A collapsed edge gives one oriented normal. Vertex normals take
    // precedence over the reverse-orientation bit.
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_P11, right)
    mem.store_i32(shape + layout.PBRT_SHAPE_REVERSE_ORIENT, 1)
    let tri = shapes_ext.bilinear_normal_bounds(shape)
    c_check(tri.axis.z == -1.0 && tri.cos_theta == 1.0)
    codec.write_vec3f(patch + layout.BILINEAR_PATCH_DATA_N00, linalg_shims.vec3_make(0.0, 0.0, 1.0))
    mem.store_i32(patch + layout.BILINEAR_PATCH_DATA_HAS_NORMALS, 1)
    c_check(shapes_ext.bilinear_normal_bounds(shape).axis.z == 1.0)
    c_end()
}

fn test_triangle_incident() {
    let light: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    c_begin(mem.literal("core/triangle_incident_mis"))
    // Both triangles use Ptex face 73. Reverse PDFs still use local geometry.
    let mapped = mem.stack(32, 4)
    mem.copy(mapped, fixtures.tri_idx(), 24)
    mem.store_i32(mapped + 24, 73)
    mem.store_i32(mapped + 28, 73)
    codec.write_pbrt_tri_mesh(mesh, rec.PbrtTriMesh { n_verts: 4, n_tris: 2, positions: fixtures.tri_pos(), normals: 0, uv: 0, indices: mapped, mat_id: 0, area_light_base: 0, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: -2147483647 })
    codec.write_pbrt_light(light, rec.zero_pbrt_light())
    mem.store_i32(light, 3)
    codec.write_vec3f(light + layout.PBRT_LIGHT_RGB, rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32 })
    mem.store_f32(light + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_i32(light + layout.PBRT_LIGHT_FLAGS, 1)
    light_setup.light_preprocess(light, mesh, rec.zero_bounds3f())
    let nx: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    check_triangle_emission(light, mesh)
    check_projected(light, mesh, rec.zero_vec3f(), -0.5353063 as f32, 0.7991763 as f32, 18.55107 as f32, 18.551025 as f32)
    check_projected(light, mesh, nz, -0.53583986 as f32, 0.80686444 as f32, 18.811829 as f32, 18.81181 as f32)
    check_projected(light, mesh, nx, -0.51413757 as f32, 0.86350673 as f32, 22.320156 as f32, 22.320353 as f32)
    check_triangle_fallback(light, mesh, rec.Vec3f { x: 0.0 as f32, y: -1024.0 as f32, z: 0.5 as f32 })
    check_triangle_fallback(light, mesh, rec.Vec3f { x: 0.0 as f32, y: 2.9990234 as f32, z: 0.5 as f32 })
    let other: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    codec.write_pbrt_light(other, rec.zero_pbrt_light())
    mem.store_i32(other, 3)
    codec.write_vec3f(other + layout.PBRT_LIGHT_RGB, rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32 })
    mem.store_f32(other + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_i32(other + layout.PBRT_LIGHT_P1, 1)
    mem.store_i32(other + layout.PBRT_LIGHT_FLAGS, 1)
    light_setup.light_preprocess(other, mesh, rec.zero_bounds3f())
    let p: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, -2.0 as f32)
    var i: i32 = 0
    var sum: f64 = 0.0
    var acc: f64 = 0.0
    loop {
        let ix: i32 = i & 31
        let iy: i32 = (i as u32 >> 5 as u32) as i32 & 31
        let fx: f32 = ix as u32 as f32
        let fy: f32 = iy as u32 as f32
        let mx: f32 = fx + 0.5 as f32
        let my: f32 = fy + 0.5 as f32
        let x: f32 = mx * 0.03125 as f32
        let y: f32 = my * 0.03125 as f32
        let u0: rec.Vec2f = rec.Vec2f { x, y: 0.0 }
        let u: rec.Vec2f = vec.with_vec2f_1(u0, y)
        let selected: usize = if (i as u32 >> 10 as u32) as i32 == 0 { light } else { other }
        let s: rec.LightLiSample = lights.path_sample_li(selected, mesh, p, nz, u, 0.5 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 })
        acc = sum + (1.0 / s.pdf as f64)
        let next: i32 = i + 1
        if next == 2048 {
            break
        }
        i = next
        sum = acc
    }
    lights.light_free(other)
    check_abs_error((acc / 1024.0) as f32, 0.08647712 as f32, 1e-5 as f32)
    lights.light_free(light)
    c_end()
}

fn check_filter_record(filter_value: rec.PbrtFilter, u: rec.Vec2f, x: f32, y: f32, w: f32) {
    let flt: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    let out: usize = mem.stack(4, 4)
    codec.write_pbrt_filter(flt, filter_value)
    let s: rec.Vec2f = film_camera.filter_sample(flt, u, out)
    let sw: f32 = mem.load_f32(out)
    check_abs_error(s.x, x, 2e-6 as f32)
    check_abs_error(s.y, y, 2e-6 as f32)
    check_abs_error(sw, w, 2e-6 as f32)
}

fn test_filter_table() {
    let flt: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    c_begin(mem.literal("core/v4_filter_sampler"))
    // Preserve CPU rounding in analytic filters before the camera ray is hashed.
    let weight = mem.stack(8, 8)
    let ux = 1.0 as f32 / 24.0
    let u = rec.Vec2f { x: ux, y: 1.0 as f32 - ux }
    codec.write_pbrt_filter(flt, rec.PbrtFilter { kind: 0, radius_x: 0.5, radius_y: 1.125, param_a: 0.0, param_b: 0.0 })
    let box = film_camera.filter_sample(flt, u, weight)
    c_check(box.x == mem.f32_from_bits(0xbeeaaaaa))
    c_check(box.y == 1.03125)
    mem.store_i32(flt + layout.PBRT_FILTER_KIND, 1)
    let tent = film_camera.filter_sample(flt, u, weight)
    c_check(tent.x == mem.f32_from_bits(0xbeb61962))
    c_check(tent.y == mem.f32_from_bits(0x3f4cdc8e))

    film_camera.filter_init_default(flt)
    let center: f32 = film_camera.filter_eval(flt, rec.zero_vec2f())
    let area: f32 = film_camera.filter_integral(flt)
    check_abs_error(center, 0.622553945 as f32, 2e-7 as f32)
    check_abs_error(area, 0.942276239 as f32, 3e-7 as f32)
    check_filter_record(rec.PbrtFilter { kind: 2, radius_x: 1.5 as f32, radius_y: 1.5 as f32, param_a: 0.5 as f32, param_b: 0.0 as f32 }, rec.Vec2f { x: 0.875 as f32, y: 0.3125 as f32 }, 0.560583353 as f32, -0.239737332 as f32, 0.942309737 as f32)
    check_filter_record(rec.PbrtFilter { kind: 2, radius_x: 1.25 as f32, radius_y: 2.25 as f32, param_a: 0.7 as f32, param_b: 0.0 as f32 }, rec.Vec2f { x: 0.1875 as f32, y: 0.75 as f32 }, -0.483126402 as f32, 0.467033803 as f32, 0.626520336 as f32)
    check_filter_record(rec.PbrtFilter { kind: 3, radius_x: 2.0 as f32, radius_y: 2.0 as f32, param_a: 0.33333334 as f32, param_b: 0.33333334 as f32 }, rec.Vec2f { x: 0.01 as f32, y: 0.5 as f32 }, -1.4192588 as f32, -5.9604645e-8 as f32, -1.1448681 as f32)
    check_filter_record(rec.PbrtFilter { kind: 4, radius_x: 4.0 as f32, radius_y: 4.0 as f32, param_a: 3.0 as f32, param_b: 0.0 as f32 }, rec.Vec2f { x: 0.01 as f32, y: 0.5 as f32 }, -2.43299 as f32, 0.0 as f32, 1.8766159 as f32)
    check_filter_record(rec.PbrtFilter { kind: 4, radius_x: 4.0 as f32, radius_y: 4.0 as f32, param_a: 3.0 as f32, param_b: 0.0 as f32 }, rec.Vec2f { x: 0.875 as f32, y: 0.3125 as f32 }, 0.66958094 as f32, -0.2685796 as f32, 1.8766159 as f32)
    check_filter_record(rec.PbrtFilter { kind: 4, radius_x: 9.0 as f32, radius_y: 2.0 as f32, param_a: 3.0 as f32, param_b: 0.0 as f32 }, rec.Vec2f { x: 0.39257812 as f32, y: 0.001953125 as f32 }, -0.15372038 as f32, -1.8553288 as f32, -1.8625923 as f32)
    check_filter_record(rec.PbrtFilter { kind: 3, radius_x: 33.0 as f32, radius_y: 32.0 as f32, param_a: 0.33333334 as f32, param_b: 0.33333334 as f32 }, rec.Vec2f { x: 0.125 as f32, y: 0.75 as f32 }, -8.95789 as f32, 5.16074 as f32, 302.23682 as f32)
    check_filter_record(rec.PbrtFilter { kind: 3, radius_x: 129.0 as f32, radius_y: 2.0 as f32, param_a: 0.33333334 as f32, param_b: 0.33333334 as f32 }, rec.Vec2f { x: 0.01 as f32, y: 0.5 as f32 }, -91.54941 as f32, -5.9604645e-8 as f32, -73.84301 as f32)
    c_end()
}

// Identity camera, 42 degrees at 48x48. v4 CPU GenerateRayDifferential
// reference values, not algebraically equivalent normalized-device rays.
fn test_raster() {
    let cam: usize = mem.stack(layout.PBRT_CAMERA_SIZE, 16)
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let aux: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    c_begin(mem.literal("core/perspective_raster"))
    linalg_shims.xform_identity(xf)
    film_camera.camera_init(cam, 0, xf, 42.0 as f32, 48, 48, 0.0 as f32, 100.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    let r0: rec.Ray = film_camera.camera_generate_ray(cam, rec.Vec2f { x: -1.0 as f32, y: -1.0 as f32 }, rec.zero_vec2f(), 0.5 as f32)
    c_check(r0.direction.x == -0.3480619 as f32)
    c_check(r0.direction.y == 0.3480619 as f32)
    c_check(r0.direction.z == 0.87046295 as f32)
    let r1: rec.Ray = film_camera.camera_generate_ray(cam, rec.Vec2f { x: 24.242811 as f32, y: 24.260263 as f32 }, rec.zero_vec2f(), 0.5 as f32)
    c_check(r1.direction.x == 0.0038835676 as f32)
    c_check(r1.direction.y == -0.0041626915 as f32)
    c_check(r1.direction.z == 0.9999838 as f32)
    let r2: rec.Ray = film_camera.camera_generate_ray(cam, rec.Vec2f { x: 15.302616 as f32, y: 34.99331 as f32 }, rec.zero_vec2f(), 0.5 as f32)
    c_check(r2.direction.x == -0.13573904 as f32)
    c_check(r2.direction.y == -0.17157133 as f32)
    c_check(r2.direction.z == 0.97577566 as f32)
    film_camera.camera_init(cam, 0, xf, 36.0 as f32, 24, 16, 0.0 as f32, 10.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.5 as f32, 1.5 as f32, -1.0 as f32, 1.0 as f32)
    let oblique: rec.Ray = film_camera.camera_generate_ray(cam, rec.Vec2f { x: 9.0 as f32, y: 5.0 as f32 }, rec.zero_vec2f(), 0.5 as f32)
    film_camera.camera_ray_diffs(cam, rec.Vec2f { x: 9.0 as f32, y: 5.0 as f32 }, rec.zero_vec2f(), 0.5 as f32, 1.0 as f32, rec.zero_vec3f(), oblique.direction, aux)
    let rays: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(aux)
    c_check(rays.rx_direction.x == -0.080372676 as f32)
    c_check(rays.ry_direction.y == 0.0803727 as f32)
    linalg_shims.xform_look_at(rec.Vec3f { x: 0.0 as f32, y: 1.6 as f32, z: -5.0 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 0.95 as f32, z: 0.5 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, xf)
    let look: rec.Transform = codec.read_transform(xf)
    let pose0: rec.Transform = rec.Transform { matrix: look.inverse, inverse: rec.zero_square_matrix4() }
    let pose: rec.Transform = vec.with_transform_1(pose0, look.matrix)
    codec.write_transform(xf, pose)
    film_camera.camera_init(cam, 0, xf, 36.0 as f32, 24, 16, 0.0 as f32, 10.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.5 as f32, 1.5 as f32, -1.0 as f32, 1.0 as f32)
    let film0: rec.Vec2f = rec.Vec2f { x: 9.343466 as f32, y: 0.0 }
    let film: rec.Vec2f = vec.with_vec2f_1(film0, 3.6565347 as f32)
    let tilted: rec.Ray = film_camera.camera_generate_ray(cam, film, rec.zero_vec2f(), 0.5 as f32)
    let dir: rec.Vec3f = tilted.direction
    let dy_ok: bool = dir.y == 0.05662737 as f32
    let dz_ok: bool = dir.z == 0.9927886 as f32
    c_check(dy_ok)
    c_check(dz_ok)
    film_camera.camera_ray_diffs(cam, film, rec.zero_vec2f(), 0.5 as f32, 1.0 as f32, tilted.origin, dir, aux)
    let tilt_aux: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(aux)
    let rx_ok: bool = tilt_aux.rx_direction.y == 0.056821555 as f32
    let ry_ok: bool = tilt_aux.ry_direction.z == 0.9941839 as f32
    c_check(rx_ok)
    c_check(ry_ok)
    linalg_shims.xform_scale(1.0 as f32, 1.0 as f32, 2.0 as f32, xf)
    film_camera.camera_init(cam, 0, xf, 90.0 as f32, 8, 8, 0.0 as f32, 100.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    let scaled: rec.Ray = film_camera.camera_generate_ray(cam, rec.Vec2f { x: 4.0 as f32, y: 4.0 as f32 }, rec.zero_vec2f(), 0.5 as f32)
    // PerspectiveCamera normalizes in camera space. Transforming the
    // center ray by render-from-camera Scale(1, 1, 2) preserves that scale.
    c_check(scaled.direction.z == 2.0 as f32)
    c_end()
}

// Resume the continuous stream, including the first light after the six
// camera dimensions, for independent and stratified sampling.
fn check_rng_restart(s: usize, kind: i32, no_jitter: i32, dim: i32) {
    film_camera.sampler_init_config(s, kind, 16, 7, 0, 4, no_jitter)
    film_camera.sampler_start_pixel(s, 5, 7, 3, 0)
    var i: i32 = 0
    while i < dim {
        let skip = film_camera.sampler_get_1d(s)
        i = i + 1
    }
    let pick = film_camera.sampler_get_1d(s)
    let uv = film_camera.sampler_get_2d(s)
    film_camera.sampler_start_pixel(s, 5, 7, 3, dim)
    let resumed = film_camera.sampler_get_1d(s)
    let pair = film_camera.sampler_get_2d(s)
    c_check(pick == resumed)
    c_check(uv.x == pair.x)
    c_check(uv.y == pair.y)
}

fn test_rng_restart() {
    let s = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    c_begin(mem.literal("core/sampler_rng_restart"))
    check_rng_restart(s, 1, 0, 1)
    check_rng_restart(s, 1, 0, 6)
    check_rng_restart(s, 1, 0, 13)
    check_rng_restart(s, 6, 0, 1)
    check_rng_restart(s, 6, 0, 6)
    check_rng_restart(s, 6, 0, 13)
    check_rng_restart(s, 6, 1, 1)
    check_rng_restart(s, 6, 1, 6)
    check_rng_restart(s, 6, 1, 13)
    c_end()
}

// Direct v4 PMJ02BNSampler samples. Cover the first tile, non-power-of-four
// counts, later dimensions that permute the sample index, and a one-pixel tile.
fn check_pmj(spp: i32, x: i32, y: i32, index: i32, dim: i32, px: f32, py: f32, value: f32, u: f32, v: f32) {
    let sampler = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    film_camera.sampler_init(sampler, 5, spp, 7)
    film_camera.sampler_start_pixel(sampler, x, y, index, dim)
    let pixel = film_camera.sampler_get_pixel_2d(sampler)
    let scalar = film_camera.sampler_get_1d(sampler)
    let pair = film_camera.sampler_get_2d(sampler)
    let again = film_camera.sampler_get_pixel_2d(sampler)
    c_check(pixel.x == px && pixel.y == py)
    c_check(scalar == value && pair.x == u && pair.y == v)
    c_check(again.x == px && again.y == py)
}

fn test_sample_counts() {
    c_begin(mem.literal("core/sampler_and_quick_counts"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    mem.fill(sc, 0, layout.PBRT_SCENE_SIZE)
    let spp = sc + layout.PBRT_SCENE_SPP
    let sampler = sc + layout.PBRT_SCENE_SAMPLER_KIND
    let state = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    var kind: i32 = 0
    while kind <= 6 {
        mem.store_i32(sampler, kind)
        mem.store_i32(spp, 17)
        scene.apply_sampling_options(sc, -1, false)
        let expected: i32 = if kind == 0 { 16 } else { 17 }
        c_check(mem.load_i32(spp) == expected)
        film_camera.sampler_init(state, kind, 17, 0)
        c_check(mem.load_i32(state + layout.PBRT_SAMPLER_SPP) == expected)
        scene.apply_sampling_options(sc, 9, true)
        c_check(mem.load_i32(spp) == (if kind == 1 { 9 } else { 1 }))
        kind = kind + 1
    }
    mem.store_i32(sampler, 0)
    mem.store_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND, 8)
    mem.store_i32(sc + layout.PBRT_SCENE_EXTRA_INT, 80)
    scene.apply_sampling_options(sc, 97, true)
    c_check(mem.load_i32(spp) == 6)
    c_check(mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT) == 5)
    scene.apply_sampling_options(sc, 97, false)
    c_check(mem.load_i32(spp) == 97)
    mem.store_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT, 1)
    scene.apply_sampling_options(sc, 97, false)
    c_check(mem.load_i32(spp) == 64)
    c_end()
}

fn test_pmj_pixels() {
    c_begin(mem.literal("core/pmj_pixel_tiles_and_dimensions"))
    check_pmj(1, 13, 29, 0, 0, 0.4892082214355469, 0.5744075775146484, 0.4422064423561096, 0.558783769607544, 0.7486914992332458)
    check_pmj(3, 422, 156, 2, 6, 0.6198005676269531, 0.14460182189941406, 0.6660003662109375, 0.12137210369110107, 0.5700563788414001)
    check_pmj(5, 13, 29, 0, 0, 0.7501821517944336, 0.5789070129394531, 0.08844128996133804, 0.558783769607544, 0.7486914992332458)
    check_pmj(17, 530, 612, 2, 11, 0.34755516052246094, 0.28179311752319336, 0.9741789698600769, 0.7984801530838013, 0.8837676644325256)
    check_pmj(4096, 90, 556, 168, 7, 0.4018383026123047, 0.5147846937179565, 0.515819787979126, 0.2385118007659912, 0.49181386828422546)
    check_pmj(65536, 6, 628, 9243, 6, 0.5352985858917236, 0.6270848512649536, 0.8092761039733887, 0.5111926794052124, 0.7561726570129395)
    c_end()
}

fn test_v4_sampler_sequences() {
    let s: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    c_begin(mem.literal("core/v4_sampler_sequences"))
    c_check(layout.PBRT_SAMPLER_SIZE as i64 == 624)
    var k: i32 = 0
    loop {
        let row: usize = fixtures.v4_samples() + k as usize * 36
        film_camera.sampler_init(s, k, 1024, 7)
        film_camera.sampler_set_resolution(s, 48, 40)
        film_camera.sampler_start_pixel(s, 5, 7, 1023, 0)
        film_camera.sampler_start_pixel(s, 5, 7, 3, 0)
        let lambda: f32 = film_camera.sampler_get_1d(s)
        let pixel: rec.Vec2f = film_camera.sampler_get_pixel_2d(s)
        let time: f32 = film_camera.sampler_get_1d(s)
        let lens: rec.Vec2f = film_camera.sampler_get_2d(s)
        let pick: f32 = film_camera.sampler_get_1d(s)
        let light: rec.Vec2f = film_camera.sampler_get_2d(s)
        check_sample_bits(lambda, row, 0)
        check_sample_bits(pixel.x, row, 1)
        check_sample_bits(pixel.y, row, 2)
        check_sample_bits(time, row, 3)
        check_sample_bits(lens.x, row, 4)
        check_sample_bits(lens.y, row, 5)
        check_sample_bits(pick, row, 6)
        check_sample_bits(light.x, row, 7)
        check_sample_bits(light.y, row, 8)
        let next: i32 = k + 1
        if !(next as u32 < 4 as u32) {
            break
        }
        k = next
    }
    film_camera.sampler_init(s, 2, 1024, 7)
    film_camera.sampler_set_resolution(s, 48, 40)
    film_camera.sampler_start_pixel(s, 5, 7, 3, 999)
    let pair: rec.Vec2f = film_camera.sampler_get_2d(s)
    let h: usize = fixtures.v4_samples() + 72
    check_sample_bits(pair.x, h, 0)
    check_sample_bits(pair.y, h, 3)
    film_camera.sampler_set_resolution(s, 17, 1)
    film_camera.sampler_start_pixel(s, 5, 0, 3, 0)
    let hu: f32 = film_camera.sampler_get_1d(s)
    c_check(mem.f32_bits(hu) as i32 == 1061270554)
    c_end()
}

// Bit-exact PbrtSampler (kind == 3, Sobol) 8-wide lazy block cache test across 1D/2D & dim>=1024 wrap
fn test_sobol_sampler_simd8() {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    c_begin(mem.literal("core/sobol_sampler_simd8_ok"))
    film_camera.sampler_init(samp, 3, 1024, 77)
    film_camera.sampler_set_resolution(samp, 48, 40)
    film_camera.sampler_start_pixel(samp, 17, 29, 313, 0)
    var d: i32 = 0
    loop {
        let got: f32 = film_camera.sampler_get_1d(samp)
        let dm: i32 = d + 2
        let h64: i64 = ffi.lml_hash_u64(330712481792 | dm as u32 as i64, 0)
        let ref: f32 = sampling.sobol_sample(1285858, dm, h64 as i32, 1)
        let gu: i32 = mem.f32_bits(got) as i32
        c_check(gu == mem.f32_bits(ref) as i32)
        let d1: i32 = d + 1
        if !(d1 < 32) {
            break
        }
        d = d1
    }
    film_camera.sampler_start_pixel(samp, 17, 29, 313, 1019)
    var i2: i32 = 0
    loop {
        let first: bool = i2 as u32 < 4 as u32
        let before: i32 = 1019 + i2
        let dm0: i32 = if first { before } else { i2 - 2 }
        let dm1: i32 = dm0 + 1
        let v2: rec.Vec2f = film_camera.sampler_get_2d(samp)
        let key0: i64 = 330712481792 | dm0 as u32 as i64
        let key1: i64 = 330712481792 | dm1 as u32 as i64
        let h0: i64 = ffi.lml_hash_u64(key0, 0)
        let h1: i64 = ffi.lml_hash_u64(key1, 0)
        let rx: f32 = sampling.sobol_sample(1285858, dm0, h0 as i32, 1)
        let ry: f32 = sampling.sobol_sample(1285858, dm1, h1 as i32, 1)
        let gxu: i32 = mem.f32_bits(v2.x) as i32
        let rxu: i32 = mem.f32_bits(rx) as i32
        let gyu: i32 = mem.f32_bits(v2.y) as i32
        let ryu: i32 = mem.f32_bits(ry) as i32
        let eqx: bool = gxu == rxu
        let eqy: bool = gyu == ryu
        c_check(eqx)
        c_check(eqy)
        let i2_n: i32 = i2 + 2
        if !(i2_n < 20) {
            break
        }
        i2 = i2_n
    }
    film_camera.sampler_start_pixel(samp, 17, 29, 313, 7)
    let xy: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let h7: i64 = ffi.lml_hash_u64(330712481799, 0)
    let h8: i64 = ffi.lml_hash_u64(330712481800, 0)
    let x7: f32 = sampling.sobol_sample(1285858, 7, h7 as i32, 1)
    let y8: f32 = sampling.sobol_sample(1285858, 8, h8 as i32, 1)
    chk_f32_eq(xy.x, x7)
    chk_f32_eq(xy.y, y8)
    c_end()
}

// Bit-exact Prepared BSDF test across all 7 prepared material kinds (+ unbaked/baked + regularized)
fn chk_spec4_eq(a: rec.F32x4, b: rec.F32x4) {
    let ai: rec.I32x4 = vec.bitcast_f32x4_to_i32x4(a)
    let eb: u8 = vec.pack_flagx4(vec.eq_i32x4_to_flagx4(ai, vec.bitcast_f32x4_to_i32x4(b)))
    c_check(eb == 15)
}

fn chk_f32_eq(a: f32, b: f32) {
    let ai: i32 = mem.f32_bits(a) as i32
    c_check(ai == mem.f32_bits(b) as i32)
}

fn chk_vec3_eq(a: rec.Vec3f, b: rec.Vec3f) {
    chk_f32_eq(a.x, b.x)
    chk_f32_eq(a.y, b.y)
    chk_f32_eq(a.z, b.z)
}

// v4 DielectricBxDF::Sample_f, eta=1.5, radiance, uc=.75. Check both
// orientations. tx is a single division; unlike tz it has no FMA dependence.
fn check_glass_delta(mat: usize, x: f32, z: f32, tx: f32, tz: f32, pdf: f32, f: f32, eta: f32) {
    let n: rec.Vec3f = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 as f32 }
    let t: rec.Vec3f = rec.Vec3f { x: 1.0 as f32, y: 0.0, z: 0.0 }
    let o: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let wo: rec.Vec3f = vec.with_vec3f_2(o, z)
    let bs: rec.BSDFSample = bxdf.dielectric_sample_world(mat, n, t, wo, 0.75 as f32, rec.zero_vec2f(), 0)
    chk_f32_eq(bs.wi.x, tx)
    chk_f32_eq(bs.eta, eta)
    let dz: f32 = bs.wi.z - tz
    let dp: f32 = bs.pdf - pdf
    let df: f32 = bs.f.x - f
    let az: f32 = ffi.fabs_f32(dz)
    let ap: f32 = ffi.fabs_f32(dp)
    let af: f32 = ffi.fabs_f32(df)
    let z_ok: bool = az <= 2.3841858e-7 as f32
    let p_ok: bool = ap <= 2.3841858e-7 as f32
    let f_ok: bool = af <= 9.536743e-7 as f32
    c_check(z_ok)
    c_check(p_ok)
    c_check(f_ok)
}

// For a sampled glossy direction the reconstructed microfacet normal can
// differ by a few ulps. Both evaluation entry points must return the same PDF.
fn check_glass_glossy(mat: usize, uc: f32, mode: i32) {
    let pdf: usize = mem.stack(4, 4)
    let n: rec.Vec3f = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 as f32 }
    let t: rec.Vec3f = rec.Vec3f { x: 1.0 as f32, y: 0.0, z: 0.0 }
    let wo: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.0 as f32, 0.8660254 as f32)
    let bs: rec.BSDFSample = bxdf.dielectric_sample_world(mat, n, t, wo, uc, rec.Vec2f { x: 0.375 as f32, y: 0.625 as f32 }, mode)
    let wi: rec.Vec3f = bs.wi
    let p: f32 = bs.pdf
    let g: rec.F32x4 = bxdf.dielectric_f_and_pdf_world(mat, n, t, wo, wi, mode, pdf)
    let p1: f32 = mem.load_f32(pdf)
    let p2: f32 = bxdf.dielectric_pdf_world(mat, n, t, wo, wi)
    chk_f32_eq(p1, p2)
    c_check(p > 0.0 as f32)
    let pr: f32 = p1 / p
    let fr: f32 = g.x / bs.f.x
    let dp: f32 = pr - 1.0 as f32
    let df: f32 = fr - 1.0 as f32
    let ap: f32 = ffi.fabs_f32(dp)
    let af: f32 = ffi.fabs_f32(df)
    let p_ok: bool = ap <= 1.5258789e-5 as f32
    let f_ok: bool = af <= 1.5258789e-5 as f32
    c_check(p_ok)
    c_check(f_ok)
}

fn test_glass_transport() {
    let mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    c_begin(mem.literal("core/dielectric_transport"))
    codec.write_pbrt_material(mat, rec.zero_pbrt_material())
    mem.store_f32(mat + layout.PBRT_MATERIAL_ETA, 1.5 as f32)
    check_glass_delta(mat, 0.8660254 as f32, 0.5 as f32, -0.57735026 as f32, -0.81649655 as f32, 0.91081333 as f32, 0.495784 as f32, 1.5 as f32)
    check_glass_delta(mat, 0.78062475 as f32, 0.625 as f32, -0.5204165 as f32, -0.85391253 as f32, 0.9396983 as f32, 0.4890942 as f32, 1.5 as f32)
    check_glass_delta(mat, 0.48412293 as f32, 0.875 as f32, -0.32274863 as f32, -0.9464847 as f32, 0.9586986 as f32, 0.4501798 as f32, 1.5 as f32)
    check_glass_delta(mat, 0.34798527 as f32, 0.9375 as f32, -0.23199017 as f32, -0.9727181 as f32, 0.9597128 as f32, 0.4385022 as f32, 1.5 as f32)
    check_glass_delta(mat, 0.48412293 as f32, -0.875 as f32, -0.72618437 as f32, 0.68750006 as f32, 0.94781256 as f32, 3.1019316 as f32, 0.6666667 as f32)
    check_glass_delta(mat, 0.34798527 as f32, -0.9375 as f32, -0.5219779 as f32, 0.852959 as f32, 0.958116 as f32, 2.527391 as f32, 0.6666667 as f32)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.25 as f32)
    mem.store_f32(mat + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.5 as f32)
    check_glass_glossy(mat, 0.0 as f32, 0)
    check_glass_glossy(mat, 0.75 as f32, 0)
    check_glass_glossy(mat, 0.75 as f32, 1)
    c_end()
}

fn test_prepared_bsdf_parity() {
    let mats: usize = ffi.lml_alloc_zero((layout.PBRT_MATERIAL_SIZE * 9) as i64)
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let p_ref: usize = mem.stack(4, 4)
    let p_got: usize = mem.stack(4, 4)
    c_begin(mem.literal("core/prepared_bsdf_bitexact"))
    var ii: i32 = 0
    loop {
        let mp0: usize = mats + ii as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
        mem.store_i32(mp0 + layout.PBRT_MATERIAL_TEXTURE0, -1)
        mem.store_i32(mp0 + layout.PBRT_MATERIAL_TEXTURE1, -1)
        mem.store_i32(mp0 + layout.PBRT_MATERIAL_TEXTURE2, -1)
        let c0: rec.Vec3f = linalg_shims.vec3_make(0.625 as f32, 0.375 as f32, 0.25 as f32)
        let c1: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.5 as f32, 0.125 as f32)
        let c2: rec.Vec3f = linalg_shims.vec3_make(0.125 as f32, 0.25 as f32, 0.5 as f32)
        codec.write_vec3f(mp0 + layout.PBRT_MATERIAL_RGB0, c0)
        codec.write_vec3f(mp0 + layout.PBRT_MATERIAL_RGB1, c1)
        codec.write_vec3f(mp0 + layout.PBRT_MATERIAL_RGB2, c2)
        mem.store_f32(mp0 + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.25 as f32)
        mem.store_f32(mp0 + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.125 as f32)
        mem.store_f32(mp0 + layout.PBRT_MATERIAL_ETA, 1.5 as f32)
        mem.store_f32(mp0 + layout.PBRT_MATERIAL_PARAM0, 0.5 as f32)
        mem.store_i32(mp0 + layout.PBRT_MATERIAL_REMAP_ROUGHNESS, 1)
        let ii1: i32 = ii + 1
        if !(ii1 < 9) {
            break
        }
        ii = ii1
    }
    let k2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    let k3: usize = mats + 3 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    let k4: usize = mats + 4 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    let k5: usize = mats + 5 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    let k6: usize = mats + 6 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    let k7: usize = mats + 7 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    let k8: usize = mats + 8 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
    mem.store_i32(mats + layout.PBRT_MATERIAL_KIND, 0)
    mem.store_i32(mats + layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND, 1)
    mem.store_i32(k2, 2)
    mem.store_i32(k3, 3)
    mem.store_i32(k4, 3)
    mem.store_i32(k5, 4)
    mem.store_i32(k6, 5)
    let cd_count: usize = mats + 5 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_SAMPLE_COUNT
    let cd_depth: usize = mats + 5 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_MAX_DEPTH
    let cc_count: usize = mats + 6 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_SAMPLE_COUNT
    let cc_depth: usize = mats + 6 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_MAX_DEPTH
    let cc_seed: usize = mats + 6 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_SEED
    let cc_g: usize = mats + 6 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_PARAM1
    mem.store_i32(cd_count, 4)
    mem.store_i32(cd_depth, 10)
    mem.store_i32(cc_count, 3)
    mem.store_i32(cc_depth, 3)
    mem.store_i32(cc_seed, 7)
    mem.store_f32(cc_g, 0.5 as f32)
    mem.store_i32(k7, 7)
    mem.store_i32(k8, 8)
    let h_r0p: usize = mats + 7 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_RGB0
    let h_v0: rec.Vec3f = linalg_shims.vec3_make(0.3 as f32, 0.2 as f32, 2.0 as f32)
    codec.write_vec3f(h_r0p, h_v0)
    let c6_e: usize = mats + 6 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_RGB0
    let c6_k: usize = mats + 6 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_RGB1
    let ce: rec.Vec3f = linalg_shims.vec3_make(1.5 as f32, 1.25 as f32, 1.0 as f32)
    let ck: rec.Vec3f = linalg_shims.vec3_make(3.5 as f32, 2.5 as f32, 2.0 as f32)
    codec.write_vec3f(mats + layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_RGB0, ce)
    codec.write_vec3f(mats + layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_RGB1, ck)
    codec.write_vec3f(c6_e, ce)
    codec.write_vec3f(c6_k, ck)
    let m5p: usize = mats + 5 as usize * layout.PBRT_MATERIAL_SIZE
    let m7p: usize = mats + 7 as usize * layout.PBRT_MATERIAL_SIZE
    bxdf.material_bake(mats, 0, 0)
    bxdf.material_bake(mats + layout.PBRT_MATERIAL_SIZE, 0, 0)
    bxdf.material_bake(mats + 2 as usize * layout.PBRT_MATERIAL_SIZE, 0, 0)
    bxdf.material_bake(mats + 4 as usize * layout.PBRT_MATERIAL_SIZE, 0, 0)
    bxdf.material_bake(mats + 6 as usize * layout.PBRT_MATERIAL_SIZE, 0, 0)
    bxdf.material_bake(m7p, 0, 0)
    let hair_params: rec.F32x4 = codec.read_f32x4(m7p + layout.PBRT_MATERIAL_BAKED3)
    let h1d: f32 = 0.215 as f32 * 0.125 as f32
    let h2d: f32 = 2.532 as f32 * 0.015625 as f32
    let h3d: f32 = 10.73 as f32 * 0.001953125 as f32
    let h4d: f32 = 5.574 as f32 * 0.00024414062 as f32
    let h5d: f32 = 0.245 as f32 * 3.0517578e-5 as f32
    let hair_ok: bool = hair_params.w == (((((5.969 as f32 - h1d) + h2d) - h3d) + h4d) + h5d)
    c_check(hair_ok)
    let p: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, -0.5 as f32, 1.25 as f32)
    let ns0: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.5 as f32, 0.75 as f32)
    let ns: rec.Vec3f = linalg_shims.vec3_normalize(ns0)
    let dpdu: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -0.25 as f32, 0.125 as f32)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.375 as f32, 0.25 as f32, 0.875 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let wi0: rec.Vec3f = linalg_shims.vec3_make(-0.25 as f32, 0.625 as f32, 0.5 as f32)
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(wi0)
    let uv0: rec.Vec2f = rec.Vec2f { x: 0.375 as f32, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(uv0, 0.625 as f32)
    let u0: rec.Vec2f = rec.Vec2f { x: 0.3125 as f32, y: 0.0 }
    let u: rec.Vec2f = vec.with_vec2f_1(u0, 0.6875 as f32)
    let lams: rec.F32x4 = rec.F32x4 { x: 430.0 as f32, y: 520.0 as f32, z: 610.0 as f32, w: 680.0 as f32 }
    let axis_z: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let frame_p: usize = prep + layout.PBRT_PREPARED_BSDF_FRAME
    let res_du: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 4.0 as f32, 1e-5 as f32)
    let res_prepared: i32 = bxdf.bsdf_prepare(mats, 1, 0, p, 0, axis_z, res_du, uv, rec.zero_texture_diffs(), wo, lams, 0, prep)
    c_check(res_prepared == 1)
    let res_fr: rec.Frame = codec.read_frame(frame_p)
    let tiny_du: rec.Vec3f = linalg_shims.vec3_make(3e-8 as f32, 4e-8 as f32, 0.0 as f32)
    let tiny_prepared: i32 = bxdf.bsdf_prepare(mats, 1, 0, p, 0, axis_z, tiny_du, uv, rec.zero_texture_diffs(), wo, lams, 0, prep)
    c_check(tiny_prepared == 1)
    let tiny_fr: rec.Frame = codec.read_frame(frame_p)
    chk_f32_eq(res_fr.x.z, 2e-6 as f32)
    chk_f32_eq(tiny_fr.x.y, 0.8 as f32)
    chk_f32_eq(tiny_fr.y.x, -0.8 as f32)
    let alpha_u: usize = m5p + layout.PBRT_MATERIAL_ROUGHNESS_U
    let alpha_v: usize = m5p + layout.PBRT_MATERIAL_ROUGHNESS_V
    let alpha_remap: usize = m5p + layout.PBRT_MATERIAL_REMAP_ROUGHNESS
    let alpha_tr: usize = prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0
    let root2: f32 = scattering.tr_roughness_to_alpha(2.0 as f32)
    mem.store_f32(alpha_u, 2.0 as f32)
    mem.store_f32(alpha_v, 0.25 as f32)
    mem.store_i32(alpha_remap, 1)
    let alpha_ok0: i32 = bxdf.bsdf_prepare(mats, 5, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, lams, 0, prep)
    c_check(alpha_ok0 == 1)
    let alpha_value0: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(alpha_tr)
    chk_f32_eq(alpha_value0.alpha_x, root2)
    chk_f32_eq(alpha_value0.alpha_y, 0.5 as f32)
    mem.store_f32(alpha_u, 0.5 as f32)
    mem.store_f32(alpha_v, 2.0 as f32)
    mem.store_i32(alpha_remap, 0)
    let alpha_ok1: i32 = bxdf.bsdf_prepare(mats, 5, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, lams, 0, prep)
    c_check(alpha_ok1 == 1)
    let alpha_value1: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(alpha_tr)
    chk_f32_eq(alpha_value1.alpha_x, 0.5 as f32)
    chk_f32_eq(alpha_value1.alpha_y, 2.0 as f32)
    mem.store_f32(alpha_u, 0.0 as f32)
    mem.store_f32(alpha_v, 0.0 as f32)
    mem.store_i32(alpha_remap, 0)
    let alpha_ok2: i32 = bxdf.bsdf_prepare(mats, 5, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, lams, 0, prep)
    c_check(alpha_ok2 == 1)
    let alpha_value2: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(alpha_tr)
    chk_f32_eq(alpha_value2.alpha_x, 0.0 as f32)
    chk_f32_eq(alpha_value2.alpha_y, 0.0 as f32)
    mem.store_f32(alpha_u, 0.25 as f32)
    mem.store_f32(alpha_v, 0.125 as f32)
    mem.store_i32(alpha_remap, 1)
    bxdf.material_bake(m5p, 0, 0)
    let fb_r: i32 = bxdf.bsdf_prepare(mats, 8, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, lams, 0, prep)
    c_check(fb_r == 0)
    var mi: i32 = 0
    var reg: i32 = 0
    loop {
        let ok_p: i32 = bxdf.bsdf_prepare(mats, mi, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, lams, reg, prep)
        c_check(ok_p == 1)
        let f_ref: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, mi, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, wi, lams, 0, reg, p_ref)
        let f_got: rec.F32x4 = bxdf.bsdf_prepared_f_and_pdf(prep, ns, wi, lams, 0, p_got)
        chk_spec4_eq(f_got, f_ref)
        let pr0: f32 = mem.load_f32(p_ref)
        let pg0: f32 = mem.load_f32(p_got)
        let pdf_ref: f32 = bxdf.bsdf_pdf_diff_reg(mats, mi, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, wi, lams, reg)
        let pdf_got: f32 = bxdf.bsdf_prepared_pdf(prep, ns, wi, lams)
        let pr_exp: f32 = if pr0 < 0.0 as f32 { pdf_ref } else { pr0 }
        chk_f32_eq(pg0, pr_exp)
        chk_f32_eq(pdf_got, pdf_ref)
        let layer: bool = (mi - 5) as u32 < 2 as u32
        c_check(if layer { pr0 == pdf_ref } else { true })
        let next_wo: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
        var sample_wo: rec.Vec3f = wo
        var changed: bool = false
        loop {
            let bs_ref: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, mi, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), sample_wo, 0.375 as f32, u, lams, 0, reg)
            let bs_got: rec.BSDFSample = bxdf.bsdf_prepared_sample(prep, ns, dpdu, 0.375 as f32, u, lams, 0)
            chk_spec4_eq(bs_got.f, bs_ref.f)
            chk_vec3_eq(bs_got.wi, bs_ref.wi)
            chk_f32_eq(bs_got.pdf, bs_ref.pdf)
            c_check(bs_got.flags == bs_ref.flags)
            chk_f32_eq(bs_got.eta, bs_ref.eta)
            if changed {
                break
            }
            bxdf.bsdf_prepared_set_wo(prep, ns, next_wo)
            let next_pdf_ref: f32 = bxdf.bsdf_pdf_diff_reg(mats, mi, 0, p, 0, ns, dpdu, uv, rec.zero_texture_diffs(), next_wo, wi, lams, reg)
            let next_pdf_got: f32 = bxdf.bsdf_prepared_pdf(prep, ns, wi, lams)
            chk_f32_eq(next_pdf_got, next_pdf_ref)
            sample_wo = next_wo
            changed = true
        }
        let reg_was0: bool = reg == 0
        let reg1: i32 = reg_was0 as i32
        let mi1: i32 = if reg_was0 { mi } else { mi + 1 }
        if !(mi1 < 8) {
            break
        }
        mi = mi1
        reg = reg1
    }
    c_end()
    ffi.lml_free(mats)
}

// Test 15: Exact Full-Importance LightBVH (PMF sum == 1.0, surface normal, directional cone, twoSided, spot, 1-leaf cull)
// Check the conditional draw inside the chosen interval or alias branch.
fn check_remap(ls: usize, u: f32, want: f32, prob: f32) {
    let a: usize = mem.stack(4, 4)
    let b: usize = mem.stack(4, 4)
    let r: rec.I32F32Result = lights.light_sampler_sample_remapped(ls, rec.zero_vec3f(), rec.zero_vec3f(), u, a)
    let id: i32 = r.a
    let id2: i32 = lights.light_sampler_sample(ls, rec.zero_vec3f(), rec.zero_vec3f(), u, b)
    let eq: bool = id == id2
    let ok_value: bool = id >= 0
    c_check(eq)
    c_check(ok_value)
    let pmf: f32 = mem.load_f32(a)
    let pmf2: f32 = lights.light_sampler_pmf(ls, rec.zero_vec3f(), rec.zero_vec3f(), id)
    check_abs_error(pmf, prob, 2.3841858e-7 as f32)
    check_abs_error(pmf2, pmf, 2.3841858e-7 as f32)
    check_abs_error(r.b, want, 2.3841858e-7 as f32)
}

fn test_lightbvh_full_importance() {
    let ls_a: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let ls_b: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let ls_c: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let pmf_out: usize = mem.stack(4, 4)
    let meshes: usize = mem.stack(192, 8)
    let p_m0: usize = mem.stack(36, 4)
    let p_m1: usize = mem.stack(36, 4)
    let p_m2: usize = mem.stack(36, 4)
    let tri_idx: usize = mem.stack(12, 4)
    c_begin(mem.literal("core/lightbvh_full_importance_1"))
    let bmin: rec.Vec3f = linalg_shims.vec3_make(-20.0 as f32, -20.0 as f32, -20.0 as f32)
    let bmax: rec.Vec3f = linalg_shims.vec3_make(20.0 as f32, 20.0 as f32, 20.0 as f32)
    let wb0: rec.Bounds3f = rec.Bounds3f { lo: bmin, hi: rec.zero_vec3f() }
    let wb: rec.Bounds3f = vec.with_bounds3f_1(wb0, bmax)
    let white: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let origin: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let ny: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let nx: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let neg_nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let la: usize = ffi.lml_alloc_zero((2 as usize * layout.PBRT_LIGHT_SIZE) as i64)
    let la_ok: bool = la != 0
    c_check(la_ok)
    if la_ok {
        let la1: usize = la + layout.PBRT_LIGHT_SIZE
        let la0_f3: usize = la + layout.PBRT_LIGHT_SCALE
        mem.store_i32(la + layout.PBRT_LIGHT_KIND, 0)
        codec.write_vec3f(la + layout.PBRT_LIGHT_RGB, white)
        mem.store_f32(la0_f3, 1.0 as f32)
        let pos_a0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 10.0 as f32, 0.0 as f32)
        codec.write_vec3f(la + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, pos_a0)
        light_setup.light_preprocess(la, 0, wb)
        let la1_f3: usize = la1 + layout.PBRT_LIGHT_SCALE
        mem.store_i32(la1 + layout.PBRT_LIGHT_KIND, 0)
        codec.write_vec3f(la1 + layout.PBRT_LIGHT_RGB, white)
        mem.store_f32(la1_f3, 1.0 as f32)
        let pos_a1: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, 0.0 as f32, 0.0 as f32)
        codec.write_vec3f(la1 + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, pos_a1)
        light_setup.light_preprocess(la1, 0, wb)
        light_setup.light_sampler_init(ls_a, 2, la, 2, 0)
        check_remap(ls_a, 0.125 as f32, 0.25 as f32, 0.5 as f32)
        check_remap(ls_a, 0.875 as f32, 0.75 as f32, 0.5 as f32)
        let am0: f32 = lights.light_sampler_pmf(ls_a, origin, rec.zero_vec3f(), 0)
        let am1: f32 = lights.light_sampler_pmf(ls_a, origin, rec.zero_vec3f(), 1)
        let adam0: f32 = ffi.fabs_f32(am0 - 0.5 as f32)
        let ok_am0: bool = adam0 < 0.0001 as f32
        let adam1: f32 = ffi.fabs_f32(am1 - 0.5 as f32)
        let ok_am1: bool = adam1 < 0.0001 as f32
        c_check(ok_am0)
        c_check(ok_am1)
        let ay0: f32 = lights.light_sampler_pmf(ls_a, origin, ny, 0)
        let ay1: f32 = lights.light_sampler_pmf(ls_a, origin, ny, 1)
        let aday0: f32 = ffi.fabs_f32(ay0 - 1.0 as f32)
        let ok_ay0: bool = aday0 < 0.0001 as f32
        let ok_ay1: bool = ay1 == 0.0 as f32
        c_check(ok_ay0)
        c_check(ok_ay1)
        let ax0: f32 = lights.light_sampler_pmf(ls_a, origin, nx, 0)
        let ax1: f32 = lights.light_sampler_pmf(ls_a, origin, nx, 1)
        let ok_ax0: bool = ax0 == 0.0 as f32
        let adax1: f32 = ffi.fabs_f32(ax1 - 1.0 as f32)
        let ok_ax1: bool = adax1 < 0.0001 as f32
        c_check(ok_ax0)
        c_check(ok_ax1)
        light_setup.light_sampler_free(ls_a)
        light_setup.light_sampler_init(ls_a, 0, la, 2, 0)
        check_remap(ls_a, 0.125 as f32, 0.25 as f32, 0.5 as f32)
        check_remap(ls_a, 0.5 as f32, 0.0 as f32, 0.5 as f32)
        light_setup.light_sampler_free(ls_a)
        mem.store_f32(la0_f3, 1.0 as f32)
        mem.store_f32(la1_f3, 3.0 as f32)
        light_setup.light_sampler_init(ls_a, 1, la, 2, 0)
        let edge: f32 = lights.light_sampler_pmf(ls_a, origin, rec.zero_vec3f(), 0)
        c_check(edge == 0.25000003 as f32)
        check_remap(ls_a, 0.125 as f32, 0.49999994 as f32, edge)
        check_remap(ls_a, 0.25 as f32, 0.9999999 as f32, edge)
        check_remap(ls_a, edge, 0.0 as f32, 0.75 as f32)
        check_remap(ls_a, 0.375 as f32, 0.5 as f32, 0.75 as f32)
        check_remap(ls_a, 0.8125 as f32, 0.625 as f32, 0.75 as f32)
        light_setup.light_sampler_free(ls_a)
        mem.store_f32(la0_f3, 67108864.0 as f32)
        mem.store_f32(la1_f3, 1.0 as f32)
        light_setup.light_sampler_init(ls_a, 1, la, 2, 0)
        let dim_id: i32 = lights.light_sampler_sample(ls_a, origin, rec.zero_vec3f(), 0.5 as f32, pmf_out)
        let sample_p: f32 = mem.load_f32(pmf_out)
        let inverse_p: f32 = lights.light_sampler_pmf(ls_a, origin, rec.zero_vec3f(), 1)
        let dim_ok: bool = dim_id == 1
        let tiny: bool = sample_p == 1.4901161e-8 as f32
        let equal: bool = sample_p == inverse_p
        c_check(dim_ok)
        c_check(tiny)
        c_check(equal)
        light_setup.light_sampler_free(ls_a)
        mem.store_f32(la0_f3, 0.0 as f32)
        mem.store_f32(la1_f3, 9.094947e-13 as f32)
        light_setup.light_sampler_init(ls_a, 1, la, 2, 0)
        let dark_p: f32 = lights.light_sampler_pmf(ls_a, origin, rec.zero_vec3f(), 0)
        let tiny_p: f32 = lights.light_sampler_pmf(ls_a, origin, rec.zero_vec3f(), 1)
        let dark_ok: bool = dark_p == 0.0 as f32
        let tiny_ok: bool = tiny_p == 1.0 as f32
        c_check(dark_ok)
        c_check(tiny_ok)
        light_setup.light_sampler_free(ls_a)
        mem.store_f32(la1_f3, 0.0 as f32)
        light_setup.light_sampler_init(ls_a, 1, la, 2, 0)
        check_remap(ls_a, 0.375 as f32, 0.75 as f32, 0.5 as f32)
        light_setup.light_sampler_free(ls_a)
        ffi.lml_free(la)
        mem.store_i32(tri_idx, 0)
        mem.store_i32(tri_idx + 4, 1)
        mem.store_i32(tri_idx + 8, 2)
        codec.write_f32_array9(p_m0, rec.F32Array9 { item0: -2.5 as f32, item1: -0.5 as f32, item2: 0.0 as f32, item3: -1.5 as f32, item4: -0.5 as f32, item5: 0.0 as f32, item6: -2.0 as f32, item7: 0.5 as f32, item8: 0.0 as f32 })
        codec.write_f32_array9(p_m1, rec.F32Array9 { item0: 1.5 as f32, item1: -0.5 as f32, item2: 0.0 as f32, item3: 2.0 as f32, item4: 0.5 as f32, item5: 0.0 as f32, item6: 2.5 as f32, item7: -0.5 as f32, item8: 0.0 as f32 })
        codec.write_f32_array9(p_m2, rec.F32Array9 { item0: -0.5 as f32, item1: -0.5 as f32, item2: 0.0 as f32, item3: 0.5 as f32, item4: -0.5 as f32, item5: 0.0 as f32, item6: 0.0 as f32, item7: 0.5 as f32, item8: 0.0 as f32 })
        mem.fill(meshes, 0, (3 as usize * layout.PBRT_TRI_MESH_SIZE) as i64 as usize)
        let m1: usize = meshes + layout.PBRT_TRI_MESH_SIZE
        let m2: usize = meshes + 2 as usize * layout.PBRT_TRI_MESH_SIZE
        mem.store_i32(meshes, 3)
        mem.store_i32(meshes + layout.PBRT_TRI_MESH_N_TRIS, 1)
        mem.store_usize(meshes + layout.PBRT_TRI_MESH_POSITIONS, p_m0)
        mem.store_usize(meshes + layout.PBRT_TRI_MESH_INDICES, tri_idx)
        mem.store_i32(m1, 3)
        mem.store_i32(m1 + layout.PBRT_TRI_MESH_N_TRIS, 1)
        mem.store_usize(m1 + layout.PBRT_TRI_MESH_POSITIONS, p_m1)
        mem.store_usize(m1 + layout.PBRT_TRI_MESH_INDICES, tri_idx)
        mem.store_i32(m2, 3)
        mem.store_i32(m2 + layout.PBRT_TRI_MESH_N_TRIS, 1)
        mem.store_usize(m2 + layout.PBRT_TRI_MESH_POSITIONS, p_m2)
        mem.store_usize(m2 + layout.PBRT_TRI_MESH_INDICES, tri_idx)
        let lb: usize = ffi.lml_alloc_zero((6 as usize * layout.PBRT_LIGHT_SIZE) as i64)
        let lb_ok: bool = lb != 0
        c_check(lb_ok)
        if lb_ok {
            mem.store_i32(lb, 3)
            codec.write_vec3f(lb + layout.PBRT_LIGHT_RGB, white)
            mem.store_f32(lb + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
            mem.store_i32(lb + layout.PBRT_LIGHT_MESH_ID, 0)
            mem.store_i32(lb + layout.PBRT_LIGHT_FLAGS, 0)
            let l1: usize = lb + layout.PBRT_LIGHT_SIZE
            mem.store_i32(l1, 3)
            codec.write_vec3f(l1 + layout.PBRT_LIGHT_RGB, white)
            mem.store_f32(l1 + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
            mem.store_i32(l1 + layout.PBRT_LIGHT_MESH_ID, 1)
            mem.store_i32(l1 + layout.PBRT_LIGHT_FLAGS, 0)
            let l2: usize = lb + 2 as usize * layout.PBRT_LIGHT_SIZE
            mem.store_i32(l2, 3)
            codec.write_vec3f(l2 + layout.PBRT_LIGHT_RGB, white)
            mem.store_f32(l2 + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
            mem.store_i32(l2 + layout.PBRT_LIGHT_MESH_ID, 2)
            mem.store_i32(l2 + layout.PBRT_LIGHT_FLAGS, 1)
            let l3: usize = lb + 3 as usize * layout.PBRT_LIGHT_SIZE
            mem.store_i32(l3, 1)
            codec.write_vec3f(l3 + layout.PBRT_LIGHT_RGB, white)
            mem.store_f32(l3 + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
            codec.write_vec3f(l3 + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, origin)
            codec.write_vec3f(l3 + layout.PBRT_LIGHT_DIRECTION, nz)
            mem.store_f32(l3 + layout.PBRT_LIGHT_P0, 0.75 as f32)
            mem.store_f32(l3 + layout.PBRT_LIGHT_P1, 0.875 as f32)
            let l4: usize = lb + 4 as usize * layout.PBRT_LIGHT_SIZE
            mem.store_i32(l4, 0)
            codec.write_vec3f(l4 + layout.PBRT_LIGHT_RGB, white)
            mem.store_f32(l4 + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
            let pos_l4: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 5.0 as f32, 0.0 as f32)
            codec.write_vec3f(l4 + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, pos_l4)
            let l5: usize = lb + 5 as usize * layout.PBRT_LIGHT_SIZE
            mem.store_i32(l5, 4)
            codec.write_vec3f(l5 + layout.PBRT_LIGHT_RGB, white)
            mem.store_f32(l5 + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
            var pi: i32 = 0
            loop {
                light_setup.light_preprocess(lb + pi as i64 as usize * layout.PBRT_LIGHT_SIZE, meshes, wb)
                let pi1: i32 = pi + 1
                if !(pi1 < 6) {
                    break
                }
                pi = pi1
            }
            light_setup.light_sampler_init(ls_b, 2, lb, 6, meshes)
            let p_front: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 10.0 as f32)
            let p_back: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -10.0 as f32)
            let qf0: f32 = lights.light_sampler_pmf(ls_b, p_front, neg_nz, 0)
            let qf1: f32 = lights.light_sampler_pmf(ls_b, p_front, neg_nz, 1)
            let qf2: f32 = lights.light_sampler_pmf(ls_b, p_front, neg_nz, 2)
            let qf3: f32 = lights.light_sampler_pmf(ls_b, p_front, neg_nz, 3)
            let qf4: f32 = lights.light_sampler_pmf(ls_b, p_front, neg_nz, 4)
            let qf5: f32 = lights.light_sampler_pmf(ls_b, p_front, neg_nz, 5)
            let ok_qf0: bool = qf0 > 0.0 as f32
            let ok_qf1: bool = qf1 == 0.0 as f32
            let ok_qf2: bool = qf2 > 0.0 as f32
            let ok_qf3: bool = qf3 > 0.0 as f32
            let ok_qf4: bool = qf4 > 0.0 as f32
            let adqf5: f32 = ffi.fabs_f32(qf5 - 0.5 as f32)
            let ok_qf5: bool = adqf5 < 0.0001 as f32
            let sf01: f32 = qf0 + qf1
            let sf23: f32 = qf2 + qf3
            let sf45: f32 = qf4 + qf5
            let adsf: f32 = ffi.fabs_f32(((sf01 + sf23) + sf45) - 1.0 as f32)
            let ok_sf: bool = adsf < 0.0001 as f32
            c_check(ok_qf0)
            c_check(ok_qf1)
            c_check(ok_qf2)
            c_check(ok_qf3)
            c_check(ok_qf4)
            c_check(ok_qf5)
            c_check(ok_sf)
            let qa0: f32 = lights.light_sampler_pmf(ls_b, p_front, nx, 0)
            let qa2: f32 = lights.light_sampler_pmf(ls_b, p_front, nx, 2)
            let qa3: f32 = lights.light_sampler_pmf(ls_b, p_front, nx, 3)
            let qa4: f32 = lights.light_sampler_pmf(ls_b, p_front, nx, 4)
            let ok_qa0: bool = qa0 > 0.0 as f32
            let ok_qa2: bool = qa2 > 0.0 as f32
            let ok_qa3: bool = qa3 == 0.0 as f32
            let ok_qa4: bool = qa4 == 0.0 as f32
            c_check(ok_qa0)
            c_check(ok_qa2)
            c_check(ok_qa3)
            c_check(ok_qa4)
            let qb0: f32 = lights.light_sampler_pmf(ls_b, p_back, rec.zero_vec3f(), 0)
            let qb1: f32 = lights.light_sampler_pmf(ls_b, p_back, rec.zero_vec3f(), 1)
            let qb2: f32 = lights.light_sampler_pmf(ls_b, p_back, rec.zero_vec3f(), 2)
            let qb3: f32 = lights.light_sampler_pmf(ls_b, p_back, rec.zero_vec3f(), 3)
            let qb4: f32 = lights.light_sampler_pmf(ls_b, p_back, rec.zero_vec3f(), 4)
            let qb5: f32 = lights.light_sampler_pmf(ls_b, p_back, rec.zero_vec3f(), 5)
            let ok_qb0: bool = qb0 == 0.0 as f32
            let ok_qb1: bool = qb1 > 0.0 as f32
            let ok_qb2: bool = qb2 > 0.0 as f32
            let ok_qb3: bool = qb3 == 0.0 as f32
            let ok_qb4: bool = qb4 > 0.0 as f32
            let sb01: f32 = qb0 + qb1
            let sb23: f32 = qb2 + qb3
            let sb45: f32 = qb4 + qb5
            let adsb: f32 = ffi.fabs_f32(((sb01 + sb23) + sb45) - 1.0 as f32)
            let ok_sb: bool = adsb < 0.0001 as f32
            c_check(ok_qb0)
            c_check(ok_qb1)
            c_check(ok_qb2)
            c_check(ok_qb3)
            c_check(ok_qb4)
            c_check(ok_sb)
            var sk: i32 = 0
            loop {
                let su: f32 = (sk as f32 + 0.5 as f32) * 0.0625 as f32
                let id_f: i32 = lights.light_sampler_sample(ls_b, p_front, neg_nz, su, pmf_out)
                let sp_f: f32 = mem.load_f32(pmf_out)
                let pf_ref: f32 = lights.light_sampler_pmf(ls_b, p_front, neg_nz, id_f)
                let adf_sp: f32 = ffi.fabs_f32(sp_f - pf_ref)
                let ok_sp_f0: bool = id_f >= 0
                c_check(ok_sp_f0 && (adf_sp < 0.0001 as f32))
                let id_b: i32 = lights.light_sampler_sample(ls_b, p_back, rec.zero_vec3f(), su, pmf_out)
                let sp_b: f32 = mem.load_f32(pmf_out)
                let pb_ref: f32 = lights.light_sampler_pmf(ls_b, p_back, rec.zero_vec3f(), id_b)
                let adb_sp: f32 = ffi.fabs_f32(sp_b - pb_ref)
                let ok_sp_b0: bool = id_b >= 0
                c_check(ok_sp_b0 && (adb_sp < 0.0001 as f32))
                let sk1: i32 = sk + 1
                if !(sk1 < 16) {
                    break
                }
                sk = sk1
            }
            light_setup.light_sampler_init(ls_c, 2, lb, 1, meshes)
            let c_id_f: i32 = lights.light_sampler_sample(ls_c, p_front, rec.zero_vec3f(), 0.5 as f32, pmf_out)
            let c_pmf_f: f32 = mem.load_f32(pmf_out)
            let c_p_f: f32 = lights.light_sampler_pmf(ls_c, p_front, rec.zero_vec3f(), 0)
            let ok_cf0: bool = c_id_f == 0
            let ok_cf1: bool = c_pmf_f == 1.0 as f32
            let ok_cf2: bool = c_p_f == 1.0 as f32
            c_check(ok_cf0)
            c_check(ok_cf1)
            c_check(ok_cf2)
            let c_id_b: i32 = lights.light_sampler_sample(ls_c, p_back, rec.zero_vec3f(), 0.5 as f32, pmf_out)
            let c_pmf_b: f32 = mem.load_f32(pmf_out)
            let c_p_b: f32 = lights.light_sampler_pmf(ls_c, p_back, rec.zero_vec3f(), 0)
            let ok_cb0: bool = c_id_b == -1
            let ok_cb1: bool = c_pmf_b == 0.0 as f32
            let ok_cb2: bool = c_p_b == 0.0 as f32
            c_check(ok_cb0)
            c_check(ok_cb1)
            c_check(ok_cb2)
            light_setup.light_sampler_free(ls_c)
            light_setup.light_sampler_free(ls_b)
            var fi: i32 = 0
            loop {
                lights.light_free(lb + fi as i64 as usize * layout.PBRT_LIGHT_SIZE)
                let fi1: i32 = fi + 1
                if !(fi1 < 6) {
                    break
                }
                fi = fi1
            }
            ffi.lml_free(lb)
        }
    }
    c_end()
}

fn chk_f32_bits(got: f32, want: f32) {
    let gb: i32 = mem.f32_bits(got) as i32
    c_check(gb == mem.f32_bits(want) as i32)
}

fn test_coating_dielectric_conductor_parity() {
    let mats: usize = ffi.lml_alloc_zero((layout.PBRT_MATERIAL_SIZE * 3) as i64)
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let p_fp: usize = mem.stack(4, 4)
    let p_cfp: usize = mem.stack(4, 4)
    c_begin(fixtures.n_c16())
    mem.store_i32(mats + layout.PBRT_MATERIAL_KIND, 4)
    mem.store_i32(mats + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(mats + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(mats + layout.PBRT_MATERIAL_TEXTURE2, -1)
    let v05: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let v08: rec.Vec3f = linalg_shims.vec3_make(0.8 as f32, 0.8 as f32, 0.8 as f32)
    codec.write_vec3f(mats + layout.PBRT_MATERIAL_RGB0, v05)
    codec.write_vec3f(mats + layout.PBRT_MATERIAL_RGB2, v08)
    mem.store_f32(mats + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.16 as f32)
    mem.store_f32(mats + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.16 as f32)
    mem.store_f32(mats + layout.PBRT_MATERIAL_ETA, 1.5 as f32)
    mem.store_f32(mats + layout.PBRT_MATERIAL_PARAM0, 0.6 as f32)
    mem.store_i32(mats + layout.PBRT_MATERIAL_REMAP_ROUGHNESS, 1)
    mem.store_i32(mats + layout.PBRT_MATERIAL_SAMPLE_COUNT, 1)
    mem.store_i32(mats + layout.PBRT_MATERIAL_MAX_DEPTH, 10)
    bxdf.material_bake(mats, 0, 0)
    let m1: usize = mats + layout.PBRT_MATERIAL_SIZE
    mem.store_i32(m1 + layout.PBRT_MATERIAL_KIND, 2)
    mem.store_i32(m1 + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(m1 + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(m1 + layout.PBRT_MATERIAL_TEXTURE2, -1)
    mem.store_f32(m1 + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.1 as f32)
    mem.store_f32(m1 + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.1 as f32)
    mem.store_f32(m1 + layout.PBRT_MATERIAL_ETA, 1.5 as f32)
    bxdf.material_bake(m1, 0, 0)
    let m2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE
    mem.store_i32(m2 + layout.PBRT_MATERIAL_KIND, 1)
    mem.store_i32(m2 + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(m2 + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(m2 + layout.PBRT_MATERIAL_TEXTURE2, -1)
    let v10: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    codec.write_vec3f(m2 + layout.PBRT_MATERIAL_RGB0, v10)
    codec.write_vec3f(m2 + layout.PBRT_MATERIAL_RGB1, v10)
    mem.store_f32(m2 + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.004 as f32)
    mem.store_f32(m2 + layout.PBRT_MATERIAL_ROUGHNESS_V, 0.004 as f32)
    bxdf.material_bake(m2, 0, 0)
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.7431169 as f32, -0.39465404 as f32, -0.5403938 as f32)
    let dpdu: rec.Vec3f = linalg_shims.vec3_make(1.9837475 as f32, 3.735313 as f32, 0.0 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_make(0.6266299 as f32, -0.21669622 as f32, -0.7485838 as f32)
    let wi: rec.Vec3f = linalg_shims.vec3_make(0.68129224 as f32, 0.03290907 as f32, -0.7312714 as f32)
    let lams: rec.F32x4 = rec.F32x4 { x: 550.0 as f32, y: 550.0 as f32, z: 550.0 as f32, w: 550.0 as f32 }
    let f_cd: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, 0, 0, rec.zero_vec3f(), 0, ns, dpdu, rec.zero_vec2f(), rec.zero_texture_diffs(), wo, wi, lams, 0, 0, p_fp)
    let p_cd0: f32 = mem.load_f32(p_fp)
    chk_f32_bits(f_cd.x, 0.04975381 as f32)
    chk_f32_bits(p_cd0, 0.4368942 as f32)
    let p_cd_only: f32 = bxdf.bsdf_pdf_diff_reg(mats, 0, 0, rec.zero_vec3f(), 0, ns, dpdu, rec.zero_vec2f(), rec.zero_texture_diffs(), wo, wi, lams, 0)
    chk_f32_bits(p_cd_only, 0.4368942 as f32)
    let pok: i32 = bxdf.bsdf_prepare(mats, 0, 0, rec.zero_vec3f(), 0, ns, dpdu, rec.zero_vec2f(), rec.zero_texture_diffs(), wo, lams, 0, prep)
    c_check(pok == 1)
    let fp_pr: rec.F32x4 = bxdf.bsdf_prepared_f_and_pdf(prep, ns, wi, lams, 0, p_fp)
    let pp_pr0: f32 = mem.load_f32(p_fp)
    chk_f32_bits(fp_pr.x, 0.04975381 as f32)
    chk_f32_bits(pp_pr0, 0.4368942 as f32)
    let po_pr: f32 = bxdf.bsdf_prepared_pdf(prep, ns, wi, lams)
    chk_f32_bits(po_pr, 0.4368942 as f32)
    let id_n: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let id_t: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)

    // v4, one oblique coated diffuse direction. Single-lobe Fresnel weighting
    // changes the PDF here. Transport mode also changes the roulette decision.
    let coat_w = linalg_shims.vec3_make(0.36 as f32, -0.8 as f32, 0.48 as f32)
    let coat_fr = bxdf.bsdf_f_and_pdf_diff_reg(mats, 0, 0, rec.zero_vec3f(), 0, id_n, id_t, rec.zero_vec2f(), rec.zero_texture_diffs(), coat_w, coat_w, lams, 0, 0, p_fp)
    let coat_pdf = mem.load_f32(p_fp)
    chk_f32_bits(coat_fr.x, 0.056598417460918427)
    chk_f32_bits(coat_pdf, 0.269072026014328)
    let coat_ready = bxdf.bsdf_prepare(mats, 0, 0, rec.zero_vec3f(), 0, id_n, id_t, rec.zero_vec2f(), rec.zero_texture_diffs(), coat_w, lams, 0, prep)
    c_check(coat_ready == 1)
    let coat_fi = bxdf.bsdf_prepared_f_and_pdf(prep, id_n, coat_w, lams, 1, p_fp)
    chk_f32_bits(coat_fi.x, 0.05659842491149902)
    chk_f32_bits(mem.load_f32(p_fp), coat_pdf)
    let coat_bs = bxdf.bsdf_prepared_sample(prep, id_n, id_t, 0.125, rec.Vec2f { x: 0.5, y: 0.375 }, lams, 1)
    chk_f32_bits(coat_bs.f.x, 0.0018652667058631778)
    chk_f32_bits(coat_bs.pdf, 0.0013549713185057044)

    // A black base cannot supply a reflection. A single active lane can.
    codec.write_vec3f(mats + layout.PBRT_MATERIAL_RGB0, rec.zero_vec3f())
    bxdf.material_bake(mats, 0, 0)
    bxdf.bsdf_f_and_pdf_diff_reg(mats, 0, 0, rec.zero_vec3f(), 0, id_n, id_t, rec.zero_vec2f(), rec.zero_texture_diffs(), coat_w, coat_w, lams, 0, 0, p_fp)
    let black_pdf = mem.load_f32(p_fp)
    chk_f32_bits(black_pdf, 0.040749922394752502)
    let black_raw = bxdf.bsdf_pdf_diff_reg(mats, 0, 0, rec.zero_vec3f(), 0, id_n, id_t, rec.zero_vec2f(), rec.zero_texture_diffs(), coat_w, coat_w, lams, 0)
    chk_f32_bits(black_raw, black_pdf)
    let black_ready = bxdf.bsdf_prepare(mats, 0, 0, rec.zero_vec3f(), 0, id_n, id_t, rec.zero_vec2f(), rec.zero_texture_diffs(), coat_w, lams, 0, prep)
    c_check(black_ready == 1)
    chk_f32_bits(bxdf.bsdf_prepared_pdf(prep, id_n, coat_w, lams), black_pdf)
    bxdf.bsdf_prepared_f_and_pdf(prep, id_n, coat_w, lams, 0, p_fp)
    chk_f32_bits(mem.load_f32(p_fp), black_pdf)
    let back = linalg_shims.vec3_make(0.0, 0.0, -1.0)
    chk_f32_bits(bxdf.bsdf_prepared_pdf(prep, id_n, back, lams), 0.00795774906873703)
    codec.write_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0, rec.F32x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.5 })
    chk_f32_bits(bxdf.bsdf_prepared_pdf(prep, id_n, coat_w, lams), coat_pdf)

    let dwo: rec.Vec3f = linalg_shims.vec3_make(-0.736019 as f32, -0.15664035 as f32, 0.65858924 as f32)
    let du0: rec.Vec2f = rec.Vec2f { x: 0.10431221 as f32, y: 0.0 }
    let du: rec.Vec2f = vec.with_vec2f_1(du0, 0.8217762 as f32)
    let bst: rec.BSDFSample = bxdf.dielectric_sample_world(m1, id_n, id_t, dwo, 0.22936463 as f32, du, 0)
    let bst_w: rec.Vec3f = bst.wi
    chk_f32_bits(bst.f.x, 56.939373 as f32)
    chk_f32_bits(bst.pdf, 109.55985 as f32)
    chk_f32_bits(bst_w.x, 0.5068709 as f32)
    chk_f32_bits(bst_w.y, 0.11444859 as f32)
    chk_f32_bits(bst_w.z, -0.8543907 as f32)
    let bsr: rec.BSDFSample = bxdf.dielectric_sample_world(m1, id_n, id_t, dwo, 0.01 as f32, du, 0)
    let bsr_w: rec.Vec3f = bsr.wi
    chk_f32_bits(bsr.f.x, 0.593254 as f32)
    chk_f32_bits(bsr.pdf, 0.42850417 as f32)
    chk_f32_bits(bsr_w.x, 0.6822504 as f32)
    chk_f32_bits(bsr_w.y, 0.123360455 as f32)
    chk_f32_bits(bsr_w.z, 0.7206361 as f32)
    let cwo: rec.Vec3f = linalg_shims.vec3_make(-0.119135745 as f32, -0.9505102 as f32, 0.28694433 as f32)
    let cwi: rec.Vec3f = linalg_shims.vec3_make(0.29619515 as f32, -0.33873588 as f32, 0.8930434 as f32)
    let cp: f32 = bxdf.bsdf_pdf_diff_reg(mats, 2, 0, rec.zero_vec3f(), 0, id_n, id_t, rec.zero_vec2f(), rec.zero_texture_diffs(), cwo, cwi, lams, 0)
    chk_f32_bits(cp, 1.4732123e-5 as f32)
    bxdf.bsdf_f_and_pdf_diff_reg(mats, 2, 0, rec.zero_vec3f(), 0, id_n, id_t, rec.zero_vec2f(), rec.zero_texture_diffs(), cwo, cwi, lams, 0, 0, p_cfp)
    let cfp: f32 = mem.load_f32(p_cfp)
    chk_f32_bits(cfp, 1.4732123e-5 as f32)
    c_end()
    ffi.lml_free(mats)
}

fn test_area_light_cpu_norm() {
    let verts: usize = mem.stack(36, 4)
    let idx: usize = mem.stack(12, 4)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let light: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    c_begin(mem.literal("core/area_light_cpu_norm"))
    codec.write_vec3f(verts, rec.Vec3f { x: 1.2012006 as f32, y: 2.4078 as f32, z: 1.7694 as f32 })
    codec.write_vec3f(verts + layout.VEC3F_SIZE, rec.Vec3f { x: 1.2002 as f32, y: 2.4078 as f32, z: 1.7704006 as f32 })
    codec.write_vec3f(verts + 2 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: 1.2002 as f32, y: 2.4078 as f32, z: 1.7694 as f32 })
    mem.store_i32(idx, 0)
    mem.store_i32(idx + 4, 1)
    mem.store_i32(idx + 8, 2)
    let m0: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_2(rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: 0, normals: 0, uv: 0, indices: 0, mat_id: 0, area_light_base: 0, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 }, verts)
    let m1: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_5(m0, idx)
    codec.write_pbrt_tri_mesh(mesh, m1)
    codec.write_pbrt_light(light, rec.zero_pbrt_light())
    mem.store_i32(light, 3)
    codec.write_vec3f(light + layout.PBRT_LIGHT_RGB, rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32 })
    mem.store_f32(light + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_i32(light + layout.PBRT_LIGHT_FLAGS, 1)
    light_setup.light_preprocess(light, mesh, rec.zero_bounds3f())
    let s: rec.LightLiSample = lights.path_sample_li(light, mesh, rec.zero_vec3f(), rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, rec.zero_vec2f(), 0.5 as f32, rec.F32x4 { x: 460.0 as f32, y: 510.0 as f32, z: 550.0 as f32, w: 610.0 as f32 })
    c_check(s.valid == 1)
    let pt: rec.Vec3f = s.point
    chk_f32_bits(pt.x, 1.2002 as f32)
    chk_f32_bits(pt.y, 2.4078 as f32)
    chk_f32_bits(pt.z, 1.7694 as f32)
    let wi: rec.Vec3f = s.wi
    chk_f32_bits(wi.x, 0.37272647 as f32)
    chk_f32_bits(wi.y, 0.74775106 as f32)
    chk_f32_bits(wi.z, 0.5494936 as f32)
    c_end()
}

// 10 triangles spanning [-10000, 0] in X with a target quad at y = 0, x in [-1, 0].
// Rays starting just inside bmax.x with dx > 0 stress cancellation in MBVH8 slab tests.
fn test_mbvh8_slab_cancellation() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE)
    let bvh_2: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let dxs: usize = mem.stack(20, 4)
    c_begin(mem.literal("core/mbvh8_slab_cancellation"))
    codec.write_pbrt_bvh(bvh_2, rec.zero_pbrt_bvh())
    let P: usize = ffi.lml_alloc_zero(360 as i64)
    let idx: usize = ffi.lml_alloc_zero(120)
    mem.store_f32(P, -1.0 as f32)
    mem.store_f32(P + 4, 0.0 as f32)
    mem.store_f32(P + 8, -1.0 as f32)
    mem.store_f32(P + 12, 0.0 as f32)
    mem.store_f32(P + 16, 0.0 as f32)
    mem.store_f32(P + 20, -1.0 as f32)
    mem.store_f32(P + 24, 0.0 as f32)
    mem.store_f32(P + 28, 0.0 as f32)
    mem.store_f32(P + 32, 1.0 as f32)
    mem.store_f32(P + 36, -1.0 as f32)
    mem.store_f32(P + 40, 0.0 as f32)
    mem.store_f32(P + 44, -1.0 as f32)
    mem.store_f32(P + 48, 0.0 as f32)
    mem.store_f32(P + 52, 0.0 as f32)
    mem.store_f32(P + 56, 1.0 as f32)
    mem.store_f32(P + 60, -1.0 as f32)
    mem.store_f32(P + 64, 0.0 as f32)
    mem.store_f32(P + 68, 1.0 as f32)
    var i: i32 = 0
    var k: i32 = 0
    loop {
        let vb: i32 = 6 + (i * 3)
        let y: f32 = i as f32 * 4.0 as f32
        let y1: f32 = y + 1.0 as f32
        let a0: usize = P + (vb as u32 as i64 * 3) as usize * 4
        mem.store_f32(a0, -10000.0 as f32)
        mem.store_f32(a0 + 4, y)
        mem.store_f32(a0 + 8, -1.0 as f32)
        mem.store_f32(a0 + 12, -9999.0 as f32)
        mem.store_f32(a0 + 16, y)
        mem.store_f32(a0 + 20, -1.0 as f32)
        mem.store_f32(a0 + 24, -10000.0 as f32)
        mem.store_f32(a0 + 28, y1)
        mem.store_f32(a0 + 32, 1.0 as f32)
        let i1: i32 = i + 1
        if i1 < 8 {
            i = i1
            continue
        }
        k = 0
        break
    }
    loop {
        mem.store_i32(idx + k as u32 as i64 as usize * 4, k)
        let k1: i32 = k + 1
        if !(k1 < 30) {
            break
        }
        k = k1
    }
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, 30)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, 10)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, P)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, 0)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, 0)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, idx)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_MAT_ID, 0)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT, 0)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_INSIDE_MED_ID, -1)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_OUTSIDE_MED_ID, -1)
    let brc: i32 = bvh.bvh_build(bvh_2, mesh, 1)
    c_check(brc != 0)
    mem.store_f32(dxs, 1e-7 as f32)
    mem.store_f32(dxs + 4, 1e-6 as f32)
    mem.store_f32(dxs + 8, 1e-5 as f32)
    mem.store_f32(dxs + 12, 0.0001 as f32)
    mem.store_f32(dxs + 16, 0.001 as f32)
    var r: i32 = 0
    loop {
        let dx: f32 = mem.load_f32(dxs + r as u32 as i64 as usize * 4)
        let ro: rec.Vec3f = linalg_shims.vec3_make(-2.5 as f32 * dx, -2.0 as f32, 0.25 as f32)
        let rd: rec.Vec3f = linalg_shims.vec3_make(dx, 1.0 as f32, 0.0 as f32)
        let hp: i32 = bvh.bvh_intersect_p(bvh_2, ro, rd, 100.0 as f32)
        c_check(hp == 1)
        let hi: i32 = bvh.bvh_intersect(bvh_2, ro, rd, 100.0 as f32, si)
        c_check(hi == 1)
        let r1: i32 = r + 1
        if !(r1 < 5) {
            break
        }
        r = r1
    }
    let roa: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -2.0 as f32, 0.25 as f32)
    let rda: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let hpa: i32 = bvh.bvh_intersect_p(bvh_2, roa, rda, 100.0 as f32)
    c_check(hpa == 1)
    let hia: i32 = bvh.bvh_intersect(bvh_2, roa, rda, 100.0 as f32, si)
    c_check(hia == 1)
    bvh.bvh_free(bvh_2)
    ffi.lml_free(P)
    ffi.lml_free(idx)
    c_end()
}

pub fn test_core_all() {
    rgb2spec_init.colorspace_init_builtins()
    test_triangle_shading_tangents()
    test_tri_zero_plane()
    test_bvh()
    test_instance_normal_sign()
    test_instance_hit_bounds(false, 1.0)
    test_instance_hit_bounds(true, 1.0)
    test_instance_hit_bounds(false, 2.0)
    test_bvh_workers()
    test_compact_meshes()
    test_diffuse_sampling_flags()
    test_bsdf_all6()
    test_samplers()
    test_film_filter()
    test_render_space()
    test_render_space_declarations()
    test_parser_path_e2e()
    test_reg_deep_bvh()
    test_sw_tangent()
    test_sw_normalization()
    test_mapped_emitters()
    test_light_directions()
    test_area_power()
    test_spot_oblique()
    test_disk_interval()
    test_quadric_w()
    test_bssrdf_oblique_exit()
    test_bssrdf_probe_limit()
    test_bssrdf_reservoir()
    test_mbvh8_stack_growth()
    test_reg_lightbvh_depth32()
    test_light_tree_probes()
    test_spectral_light_bounds()
    test_exhaustive_lights()
    test_sensor_calibration()
    test_illuminant_conversion()
    test_conductor_walk()
    test_layered_streams()
    test_conductor_reflectance()
    test_coated_conductor_roughness()
    test_image_coordinates()
    check_mapping.run()
    test_reg_coated_thick0()
    test_sampler_modes()
    test_reg_stratified_2d()
    test_reg_accuracy_parity()
    test_orthographic_differentials()
    test_spherical_differentials()
    test_path_mix_differentials()
    test_wavefront_mix_footprint()
    test_specular_differentials()
    test_reg_parser_556_robust()
    test_filter_table()
    test_raster()
    test_mesh_dimensions()
    test_spline_order()
    test_ggx_cutoffs()
    test_ggx_pole()
    test_measured_knots()
    test_measured_brdf()
    test_flat_uv_derivative()
    test_uv_order()
    test_triangle_medium_vertex()
    test_light_origin()
    test_patch_incident()
    test_triangle_incident()
    test_rng_restart()
    test_v4_sampler_sequences()
    test_pmj_pixels()
    test_sample_counts()
    check_sampling.run()
    test_volpath_rng()
    test_sobol_sampler_simd8()
    test_glass_transport()
    test_prepared_bsdf_parity()
    test_coating_dielectric_conductor_parity()
    test_area_light_cpu_norm()
    test_lightbvh_full_importance()
    test_mbvh8_slab_cancellation()
}
