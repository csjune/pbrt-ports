// SPDX-License-Identifier: Apache-2.0
// Parse directly so a cached material cannot hide a truncated input or a
// failed retry. The parser owns its tables after the source buffer is freed.
pub fn check_measured_tensor_retry() -> bool {
    let size = mem.stack(8, 8)
    let buf: usize = ffi.lml_fs_read_file_alloc(mem.literal("tests/data/measured.bsdf"), size)
    if buf == 0 { return false }
    let len = mem.load_i64(size)
    // Even the truncated view must contain the 18-byte tensor header.
    if len < 2 * 18 {
        ffi.lml_free(buf)
        return false
    }
    let truncated = rgl_parse_tensor(buf, len / 2)
    let rejected = truncated == 0
    rgl_free(truncated)
    let table = rgl_parse_tensor(buf, len)
    ffi.lml_free(buf)
    if table == 0 { return false }
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    var wl = rec.zero_sampled_wavelengths().lambda
    wl.x = 362.70001220703125
    wl.y = 828.125
    wl.z = wl.x
    wl.w = wl.y
    let f = rgl_bsdf_f(table, n, n, wl)
    rgl_free(table)
    return rejected && f.x * 9.0 == 0.75 && f.y * 9.0 == 0.78125 && f.z == f.x && f.w == f.y
}

// At normal incidence the RGL table gives NDF=1/2, sigma=9/16, and
// spectral values 3/8 and 25/64 at the two stored binary32 knots.
pub fn check_measured_normal() -> bool {
    let id = measured_bsdf_load(mem.literal("tests/data/measured.bsdf"))
    if id < 0 {
        return false
    }
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE0, id)
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let back = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
    var wl = rec.zero_sampled_wavelengths().lambda
    wl.x = 360.0
    wl.y = 362.70001220703125
    wl.z = (wl.y + 828.125) * 0.5
    wl.w = 830.0
    let f = measured_bsdf_f(mat, n, n, wl)
    if f.x != f.y || f.x * 9.0 != 0.75 || f.z * 9.0 != 0.765625 || f.w * 9.0 != 0.78125 {
        return false
    }
    let blocked = measured_bsdf_f(mat, n, back, wl)
    if blocked.x != 0.0 || blocked.y != 0.0 || blocked.z != 0.0 || blocked.w != 0.0 || measured_bsdf_pdf(mat, n, back) != 0.0 {
        return false
    }
    let u = rec.Vec2f { x: 0.328125, y: 0.453125 }
    let sample = measured_bsdf_sample(mat, n, u, wl)
    let v = measured_bsdf_f(mat, n, sample.wi, wl)
    // Inverting the sampled direction uses binary32 CDF entries even in
    // double precision. Compare relative errors with a bound of 2^-22.
    if !(sample.pdf > 0.11898354 && sample.pdf < 0.11898360 && sample.f.x > 0.12368578 && sample.f.x < 0.12368583 &&
        sample.f.x == sample.f.y && sample.f.z > 0.13592381 && sample.f.z < 0.13592388 && sample.f.w > 0.14816184 && sample.f.w < 0.14816190) {
        return false
    }
    let pdf = measured_bsdf_pdf(mat, n, sample.wi)
    let eps: f64 = 0.0000002384185791015625
    return ffi.fabs_f64(pdf as f64 / sample.pdf as f64 - 1.0) <= eps &&
    ffi.fabs_f64(v.x as f64 / sample.f.x as f64 - 1.0) <= eps && ffi.fabs_f64(v.y as f64 / sample.f.y as f64 - 1.0) <= eps &&
    ffi.fabs_f64(v.z as f64 / sample.f.z as f64 - 1.0) <= eps && ffi.fabs_f64(v.w as f64 / sample.f.w as f64 - 1.0) <= eps
}
