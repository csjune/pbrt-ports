// SPDX-License-Identifier: Apache-2.0
pub fn check_ptex_selection(tex: usize, uv: rec.Vec2f) -> bool {
    let p = linalg_shims.vec3_make(0.0, 0.0, 0.0)
    let n = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let rgb = proc_tex_eval_rgb_face(tex, 0, p, n, uv, 1)
    let grey = proc_tex_eval_float_face(tex, 0, p, n, uv, 1)
    return rgb.x == 1.0 && ffi.fabs_f64(rgb.y as f64 - 128.0 / 255.0) < 1e-7 &&
    ffi.fabs_f64(rgb.z as f64 - 32.0 / 255.0) < 1e-7 && ffi.fabs_f64(grey as f64 - 415.0 / 765.0) < 1e-7
}
