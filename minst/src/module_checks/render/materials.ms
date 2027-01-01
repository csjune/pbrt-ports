// SPDX-License-Identifier: Apache-2.0
pub fn check_material_texture(tex: usize, uv: rec.Vec2f) -> bool {
    let p = rec.zero_vec3f()
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let d = rec.zero_texture_diffs()
    let fallback = rec.Vec3f { x: 0.5, y: 0.25, z: 0.75 }
    let unset = eval_texture_rgb(tex, -1, fallback, uv)
    let a = eval_texture_rgb(tex, 0, fallback, uv)
    let b = eval_texture_rgb_full(tex, 0, fallback, p, 1, uv, d, n)
    if unset.x != fallback.x || unset.y != fallback.y || unset.z != fallback.z {
        return false
    }
    // The constant face uses the stored binary32 channel. Filtering the
    // ramp can differ by a final bit when the kernel uses fused operations.
    let green = (128.0 as f32 / 255.0 as f32) as f64
    let blue = (32.0 as f32 / 255.0 as f32) as f64
    return ffi.fabs_f64(a.x as f64 - 64.0 / 255.0) < 1e-7 && ffi.fabs_f64(a.y as f64 - 160.0 / 255.0) < 1e-7 &&
    ffi.fabs_f64(a.z as f64 - 128.0 / 255.0) < 1e-7 && a.z == 2.0 * a.x &&
    b.x == 1.0 && b.y as f64 == green && b.z as f64 == blue
}

fn same_frame_vector(a: rec.Vec3f, b: rec.Vec3f) -> bool {
    return linalg_shims.vec3_len_sq(linalg_shims.vec3_sub(a, b)) < 1e-10
}

fn check_bump_frame(mat: usize, textures: usize, n: rec.Vec3f, du: rec.Vec3f, dv: rec.Vec3f) -> bool {
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    var base = rec.zero_surface_interaction()
    base.normal = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    base.shading_normal = base.normal
    base.dpdu = rec.Vec3f { x: 2.0, y: 0.0, z: 0.0 }
    base.dpdv = rec.Vec3f { x: 0.0, y: 3.0, z: 0.0 }
    base.shading_dpdu = base.dpdu
    base.shading_dpdv = base.dpdv
    codec.write_surface_interaction(si, base)
    apply_bump_map(mat, 1, textures, si)
    let hit = codec.read_surface_interaction(si)
    return same_frame_vector(hit.normal, base.normal) &&
    same_frame_vector(hit.dpdu, base.dpdu) && same_frame_vector(hit.dpdv, base.dpdv) &&
    same_frame_vector(hit.shading_normal, n) &&
    same_frame_vector(hit.shading_dpdu, du) && same_frame_vector(hit.shading_dpdv, dv)
}

pub fn check_bump_maps() -> bool {
    let textures = mem.stack(2 * 88, 16)
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    let corners = mem.stack(layout.PBRT_PROC_TEX_DATA_SIZE, 16)
    // A bilinear height u + 2v gives (2,0,1) x (0,3,2) = (-3,-4,6).
    var height = rec.zero_pbrt_proc_tex_data()
    height.v10 = rec.Vec3f { x: 1.0, y: 1.0, z: 1.0 }
    height.c1 = rec.Vec3f { x: 2.0, y: 2.0, z: 2.0 }
    height.v11 = rec.Vec3f { x: 3.0, y: 3.0, z: 3.0 }
    codec.write_pbrt_proc_tex_data(corners, height)
    var ramp = rec.zero_pbrt_texture()
    ramp.kind = 2
    ramp.u_scale = 1.0
    ramp.v_scale = 1.0
    ramp.extra = corners
    codec.write_pbrt_texture(textures, ramp)
    var material = rec.zero_pbrt_material()
    material.baked_flags = 1 << 4
    codec.write_pbrt_material(mat, material)
    let bumped = rec.Vec3f { x: -0.3841106398, y: -0.5121475197, z: 0.7682212796 }
    if !check_bump_frame(mat, textures, bumped, rec.Vec3f { x: 2.0, y: 0.0, z: 1.0 }, rec.Vec3f { x: 0.0, y: 3.0, z: 2.0 }) {
        return false
    }
    // A normal map takes precedence, preserving the two tangent lengths.
    material.baked_flags = (1 << 4) | (2 << 18)
    codec.write_pbrt_material(mat, material)
    var tilt = rec.zero_pbrt_texture()
    tilt.value = rec.Vec3f { x: 0.875, y: 0.5, z: 1.0 }
    codec.write_pbrt_texture(textures + layout.PBRT_TEXTURE_SIZE, tilt)
    let v = rec.Vec3f { x: 0.0, y: 3.0, z: 0.0 }
    if !check_bump_frame(mat, textures, rec.Vec3f { x: 0.6, y: 0.0, z: 0.8 }, rec.Vec3f { x: 1.6, y: 0.0, z: -1.2 }, v) {
        return false
    }
    // A zero tangent-space normal must leave the original frame intact.
    tilt.value = rec.Vec3f { x: 0.5, y: 0.5, z: 0.5 }
    codec.write_pbrt_texture(textures + layout.PBRT_TEXTURE_SIZE, tilt)
    return check_bump_frame(mat, textures, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, rec.Vec3f { x: 2.0, y: 0.0, z: 0.0 }, v)
}
