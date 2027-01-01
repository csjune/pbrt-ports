// SPDX-License-Identifier: Apache-2.0
pub fn check_diffuse_dispatch() -> bool {
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE0, -1)
    codec.write_vec3f(mat + layout.PBRT_MATERIAL_RGB0, rec.Vec3f { x: 0.5, y: 0.5, z: 0.5 })
    let p = rec.zero_vec3f()
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let t = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let uv = rec.Vec2f { x: 0.5, y: 0.5 }
    let wi = rec.Vec3f { x: 0.8660254037844386, y: 0.0, z: 0.5 }
    let back = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
    let d = rec.zero_texture_diffs()
    let wl = spectrum.swl_sample_visible(0.25).lambda
    let pdf = mem.stack(layout.VEC2F_SIZE, 8)
    codec.write_vec2f(pdf, rec.Vec2f { x: -1.0, y: -1.0 })
    let a = bsdf_f_and_pdf_diff(mat, 0, 0, p, 3, n, t, uv, d, n, wi, wl, 0, pdf)
    let pa = codec.read_vec2f(pdf).x
    codec.write_vec2f(pdf, rec.Vec2f { x: -1.0, y: -1.0 })
    let b = bsdf_f_and_pdf_full(mat, 0, 0, p, 3, n, t, uv, n, wi, wl, 1, pdf)
    let pb = codec.read_vec2f(pdf).x
    let c = bsdf_f_full(mat, 0, 0, p, 3, n, t, uv, n, wi, wl, 0)
    // At 60 degrees the cosine PDF and the grey Lambertian BRDF are 1/(2 pi).
    if !(pa > 0.15915491 && pa < 0.15915498 && pa == pb && pa == bsdf_pdf_diff(mat, 0, 0, p, 3, n, t, uv, d, n, wi, wl) && pa == bsdf_pdf_full(mat, 0, 0, p, 3, n, t, uv, n, wi, wl)) {
        return false
    }
    if a.x != pa || a.y != pa || a.z != pa || a.w != pa || b.x != pa || b.y != pa || b.z != pa || b.w != pa ||
    c.x != pa || c.y != pa || c.z != pa || c.w != pa {
        return false
    }
    let off = bsdf_f_and_pdf_full(mat, 0, 0, p, 3, n, t, uv, n, back, wl, 0, pdf)
    if codec.read_vec2f(pdf).x != 0.0 || off.x != 0.0 || off.y != 0.0 || off.z != 0.0 || off.w != 0.0 {
        return false
    }
    let s = bsdf_sample_full(mat, 0, 0, p, 3, n, t, uv, n, 0.25, uv, wl, 0)
    return s.flags == 1 && s.eta == 1.0 && s.pdf == pa + pa && s.wi.z == 1.0 &&
    s.f.x == pa && s.f.y == pa && s.f.z == pa && s.f.w == pa
}

// For eta=1.5 the front surface reflects 1/25. Summing the internal
// reflections of a thin sheet gives 1/13 reflection, 12/13 transmission.
pub fn check_thin_sheet() -> bool {
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let r = thin_dielectric_sample(n, 0.0, 1.5)
    let t = thin_dielectric_sample(n, 0.5, 1.5)
    if r.flags != 5 || t.flags != 6 || r.wi.z != 1.0 || t.wi.z != -1.0 || r.eta != 1.0 || t.eta != 1.0 {
        return false
    }
    if !(r.pdf > 0.07692306 && r.pdf < 0.07692310 && t.pdf == 1.0 - r.pdf && r.f.x == r.pdf && t.f.x == t.pdf) {
        return false
    }
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat, 2)
    codec.write_vec2f(mat + layout.PBRT_MATERIAL_ETA, rec.Vec2f { x: 1.5, y: 0.0 })
    let smooth = dielectric_is_smooth(mat)
    codec.write_vec2f(mat + layout.PBRT_MATERIAL_ROUGHNESS_U, rec.Vec2f { x: 0.25, y: 0.5 })
    let rough = dielectric_is_smooth(mat)
    codec.write_vec2f(mat + layout.PBRT_MATERIAL_ETA, rec.Vec2f { x: 1.0, y: 0.0 })
    return smooth == 1 && rough == 0 && dielectric_is_smooth(mat) == 1
}

// At beta_n=0.5 the HairBxDF denominator is 5.50928125. Compare the
// color parameter with sigma_a=(log(color)/5.50928125)^2 at normal incidence.
fn hair_response(mode: i32, color: rec.Vec3f) -> rec.Vec2f {
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
    var m = rec.zero_pbrt_material()
    m.kind = 7
    m.texture0 = mode
    m.rgb1 = color
    m.eta = 1.5
    m.roughness_u = 0.25
    m.roughness_v = 0.5
    codec.write_pbrt_material(mat, m)
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let t = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let wi = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
    let uv = rec.Vec2f { x: 0.5, y: 0.5 }
    let out = mem.stack(layout.VEC2F_SIZE, 8)
    codec.write_vec2f(out, rec.Vec2f { x: -1.0, y: -1.0 })
    let wl = spectrum.swl_sample_visible(0.25).lambda
    let f = bsdf_f_and_pdf_full(mat, 0, 0, rec.zero_vec3f(), 3, n, t, uv, n, wi, wl, 0, out)
    if f.y != f.x || f.z != f.x || f.w != f.x {
        return rec.zero_vec2f()
    }
    return rec.Vec2f { x: f.x, y: codec.read_vec2f(out).x }
}

fn hair_matches(a: rec.Vec2f, b: rec.Vec2f) -> bool {
    return a.x > 0.0 && a.y > 0.0 &&
    ffi.fabs_f64((a.x - b.x) as f64) < 1e-5 && ffi.fabs_f64((a.y - b.y) as f64) < 1e-5
}

pub fn check_hair_absorption() -> bool {
    let grey = hair_response(2, rec.Vec3f { x: 0.5, y: 0.5, z: 0.5 })
    let a = hair_response(1, rec.Vec3f { x: 0.015829275381012833, y: 0.015829275381012833, z: 0.015829275381012833 })
    let dark = hair_response(2, rec.Vec3f { x: 0.25, y: 0.25, z: 0.25 })
    let b = hair_response(1, rec.Vec3f { x: 0.06331710152405133, y: 0.06331710152405133, z: 0.06331710152405133 })
    return grey.x > dark.x && hair_matches(grey, a) && hair_matches(dark, b)
}
