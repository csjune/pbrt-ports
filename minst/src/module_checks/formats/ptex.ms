// SPDX-License-Identifier: Apache-2.0
// Face 0 is a 4x4 byte ramp, face 1 is a constant RGB triplet.
pub fn check_ptex_faces(pt: usize) -> bool {
    if ptex_num_faces(pt) != 2 || ptex_num_channels(pt) != 3 || ptex_face_is_constant(pt, 0) != 0 || ptex_face_is_constant(pt, 1) == 0 {
        return false
    }
    let point = ptex_eval_scalar(pt, 0, 0.375, 0.625, 0.0, 0.0, 0.0, 0.0)
    let full = ptex_eval_scalar(pt, 0, 0.375, 0.625, 1.0, 0.0, 0.0, 1.0)
    return ffi.fabs_f64(point as f64 - (64.0 + 160.0 + 128.0) / 765.0) < 1e-7 &&
    ffi.fabs_f64(full as f64 - (88.0 + 128.0 + 128.0) / 765.0) < 1e-7
}
