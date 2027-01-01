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
