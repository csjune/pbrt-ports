// SPDX-License-Identifier: Apache-2.0

// A negative face index identifies a strand sampled at its center.
pub fn check_target_at(tree: usize, expected: rec.Vec3f, face: i32) -> bool {
    let ro = rec.Vec3f { x: expected.x, y: expected.y, z: 0.0 }
    let rd = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    if bvh.bvh_intersect_p(tree, ro, rd, expected.z - 0.25) != 0 ||
    bvh.bvh_intersect_p(tree, ro, rd, expected.z + 0.25) == 0 ||
    bvh.bvh_intersect(tree, ro, rd, expected.z - 0.25, si) != 0 ||
    bvh.bvh_intersect(tree, ro, rd, expected.z + 0.25, si) == 0 {
        return false
    }
    let hit = codec.read_surface_interaction(si)
    let target = if face < 0 { hit.uv.x == 0.5 && hit.uv.y == 0.5 } else { hit.face == face }
    return target && linalg_shims.vec3_len_sq(linalg_shims.vec3_sub(hit.p, expected)) < 1e-10 &&
    ffi.fabs_f64((hit.t - expected.z) as f64) < 1e-5
}

fn make_strand(cv: usize, point: rec.Vec3f) {
    mem.fill(cv, 0, layout.PBRT_CURVE_SIZE)
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP0, rec.Vec3f { x: -0.75, y: point.y, z: point.z })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP1, rec.Vec3f { x: -0.25, y: point.y, z: point.z })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP2, rec.Vec3f { x: 0.25, y: point.y, z: point.z })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP3, rec.Vec3f { x: 0.75, y: point.y, z: point.z })
    codec.write_vec2f(cv + layout.PBRT_CURVE_W0, rec.Vec2f { x: 0.25, y: 0.25 })
    codec.write_vec2f(cv + layout.PBRT_CURVE_U_MIN, rec.Vec2f { x: 0.0, y: 1.0 })
    mem.store_i32(cv + layout.PBRT_CURVE_AREA_LIGHT_ID, -1)
}

fn curve_instances(sc: usize) -> bool {
    let cv = mem.stack(layout.PBRT_CURVE_SIZE, 16)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    make_strand(cv, rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 })
    let name = mem.literal("strand")
    let proto = scene_begin_proto(sc, name)
    if proto == 0 || scene_find_proto(sc, name) != proto || scene_add_curve(sc, cv) != 0 || proto_add_curve(proto, cv) != 0 {
        return false
    }
    linalg_shims.xform_translate(rec.Vec3f { x: 4.0, y: 0.0, z: 3.0 }, xf)
    if scene_add_instance(sc, proto, xf, 0) != 0 {
        return false
    }
    // Invalidate the caller's storage before the scene builds either BVH.
    mem.fill(cv, 0, layout.PBRT_CURVE_SIZE)
    linalg_shims.xform_identity(xf)
    let film = sc + layout.PBRT_SCENE_FILM
    mem.store_i32(film + layout.PBRT_FILM_WIDTH, 1)
    mem.store_i32(film + layout.PBRT_FILM_HEIGHT, 1)
    mem.store_i32(film + layout.PBRT_FILM_X1, 1)
    mem.store_i32(film + layout.PBRT_FILM_Y1, 1)
    if scene_finalize(sc) == 0 {
        return false
    }
    let aux = mem.load_usize(sc + layout.PBRT_SCENE_ACCEL_AUX)
    if aux == 0 || mem.load_i32(aux + layout.PBRT_SCENE_AUX_N_INSTANCES) != 1 {
        return false
    }
    let inst = codec.read_pbrt_instance(mem.load_usize(aux + layout.PBRT_SCENE_AUX_INSTANCES))
    let tree = sc + layout.PBRT_SCENE_BVH
    return inst.prototype_bvh == proto + layout.PBRT_PROTO_BVH && inst.motion == 0 &&
    check_target_at(tree, rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 }, -1) &&
    check_target_at(tree, rec.Vec3f { x: 4.0, y: 0.0, z: 5.0 }, -1)
}

pub fn check_curve_instances() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene_init(sc)
    let valid = curve_instances(sc)
    scene_free(sc)
    return valid
}

// One horizontal strand per row. Cross the parallel fill threshold by one
// and check both sides of each 4096-strand batch, including the last row.
pub fn check_parallel_curves() -> bool {
    let curves = ffi.lml_alloc_zero(32769 * layout.PBRT_CURVE_SIZE as i64)
    if curves == 0 { return false }
    var p = rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 }
    var i = 0
    while i < 32769 {
        make_strand(curves + i as usize * layout.PBRT_CURVE_SIZE, p)
        i = i + 1
        p.y = p.y + 1.0
    }
    let tree = mem.stack(layout.PBRT_BVH_SIZE, 32)
    mem.fill(tree, 0, layout.PBRT_BVH_SIZE)
    ffi.lml_parallel_init(2)
    let built = bvh.bvh_build_ex(tree, 0, 0, 0, 0, curves, 32769, 0, 0, 0)
    ffi.lml_parallel_cleanup()
    var valid = built != 0 && mem.load_i32(tree + layout.PBRT_BVH_N_PRIMS) == 32769
    p.y = 0.0
    while valid && p.y <= 32768.0 {
        valid = check_target_at(tree, p, -1)
        p.y = p.y + 4095.0
        if valid && p.y < 32769.0 {
            valid = check_target_at(tree, p, -1)
            p.y = p.y + 1.0
        }
    }
    bvh.bvh_free(tree)
    ffi.lml_free(curves)
    return valid
}
