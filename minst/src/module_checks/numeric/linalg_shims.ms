// SPDX-License-Identifier: Apache-2.0
fn check_projection_point(actual: rec.Vec3f, expected: rec.Vec3f) -> bool {
    let d = vec3_sub(actual, expected)
    return vec3_dot(d, d) < 1e-10
}

pub fn check_projection() -> bool {
    let m = mem.stack(layout.SQUARE_MATRIX3_SIZE, 32)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    mat3_identity(m)
    let p = vec3_make(1.0, -0.5, 3.0)
    // A 90 degree perspective maps z to 9/8 * (1 - 1/z).
    xform_perspective_fov_deg(90.0, 1.0, 9.0, xf)
    let near = mat4_apply_point(xf, vec3_make(1.0, -0.5, 1.0))
    let middle = mat4_apply_point(xf, p)
    let far = mat4_apply_point(xf, vec3_make(0.0, 0.0, 9.0))
    let restored = mat4_apply_inverse_point(xf + layout.TRANSFORM_INVERSE, middle)
    return check_projection_point(mat3_mul_vec3(m, p), p) &&
    check_projection_point(near, vec3_make(1.0, -0.5, 0.0)) &&
    check_projection_point(middle, vec3_make(1.0 / 3.0, -1.0 / 6.0, 0.75)) &&
    check_projection_point(far, vec3_make(0.0, 0.0, 1.0)) &&
    check_projection_point(restored, p)
}
