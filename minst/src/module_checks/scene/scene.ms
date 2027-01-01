// SPDX-License-Identifier: Apache-2.0

fn curve_at(tree: usize, expected: rec.Vec3f) -> bool {
    let ro = rec.Vec3f { x: expected.x, y: expected.y, z: 0.0 }
    let rd = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    if bvh.bvh_intersect(tree, ro, rd, expected.z - 0.25, si) != 0 ||
    bvh.bvh_intersect(tree, ro, rd, expected.z + 0.25, si) == 0 {
        return false
    }
    let hit = codec.read_surface_interaction(si)
    return linalg_shims.vec3_len_sq(linalg_shims.vec3_sub(hit.p, expected)) < 1e-10 &&
    ffi.fabs_f64((hit.t - expected.z) as f64) < 1e-5 && hit.uv.x == 0.5 && hit.uv.y == 0.5
}

fn curve_instances(sc: usize) -> bool {
    let cv = mem.stack(layout.PBRT_CURVE_SIZE, 16)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    mem.fill(cv, 0, layout.PBRT_CURVE_SIZE)
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP0, rec.Vec3f { x: -0.75, y: 0.0, z: 2.0 })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP1, rec.Vec3f { x: -0.25, y: 0.0, z: 2.0 })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP2, rec.Vec3f { x: 0.25, y: 0.0, z: 2.0 })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP3, rec.Vec3f { x: 0.75, y: 0.0, z: 2.0 })
    codec.write_vec2f(cv + layout.PBRT_CURVE_W0, rec.Vec2f { x: 0.25, y: 0.25 })
    codec.write_vec2f(cv + layout.PBRT_CURVE_U_MIN, rec.Vec2f { x: 0.0, y: 1.0 })
    mem.store_i32(cv + layout.PBRT_CURVE_AREA_LIGHT_ID, -1)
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
    curve_at(tree, rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 }) &&
    curve_at(tree, rec.Vec3f { x: 4.0, y: 0.0, z: 5.0 })
}

pub fn check_curve_instances() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene_init(sc)
    let valid = curve_instances(sc)
    scene_free(sc)
    return valid
}
