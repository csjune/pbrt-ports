// SPDX-License-Identifier: Apache-2.0
// Importance and radiance differ by eta^2 for specular transmission.
// A delta lobe has no finite value under ordinary BSDF evaluation.
pub fn check_transport_modes() -> bool {
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat, 2)
    codec.write_vec2f(mat + layout.PBRT_MATERIAL_ETA, rec.Vec2f { x: 1.5, y: 0.0 })
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let t = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let u = rec.Vec2f { x: 0.5, y: 0.5 }
    let wl = spectrum.swl_sample_visible(0.25).lambda
    let rad = bsdf_sample_mode(mat, 0, 0, n, t, u, n, 0.5, u, wl, 0)
    let imp = bsdf_sample_mode(mat, 0, 0, n, t, u, n, 0.5, u, wl, 1)
    let delta = bsdf_f_mode(mat, 0, 0, n, t, u, n, imp.wi, wl, 1)
    if rad.flags != 6 || imp.flags != 6 || rad.eta != 1.5 || imp.eta != 1.5 || rad.wi.z != -1.0 || imp.wi.z != -1.0 {
        return false
    }
    if !(imp.pdf > 0.9599999 && imp.pdf < 0.9600001 && rad.pdf == imp.pdf && imp.f.x == imp.pdf &&
        rad.f.x == imp.f.x / 2.25 && rad.f.y == rad.f.x && rad.f.z == rad.f.x && rad.f.w == rad.f.x) {
        return false
    }
    return delta.x == 0.0 && delta.y == 0.0 && delta.z == 0.0 && delta.w == 0.0
}
