// SPDX-License-Identifier: Apache-2.0
pub fn check_spectral_bins() -> bool {
    // Synthetic 1 nm bins. Wavelengths round before the support check.
    let bins = mem.stack(472 * 8, 16)
    mem.fill(bins, 0, 472 * 8)
    codec.write_vec2f(bins, rec.Vec2f { x: 1.0, y: 2.0 })
    codec.write_vec2f(bins + 235 * layout.VEC2F_SIZE, rec.Vec2f { x: 3.0, y: 4.0 })
    var wl = rec.zero_sampled_wavelengths().lambda
    wl.x = 359.5
    wl.y = 360.5
    wl.z = 830.25
    wl.w = 830.5
    let v = densely_sampled_eval4(bins, wl)
    if v.x != 1.0 || v.y != 2.0 || v.z != 3.0 || v.w != 0.0 {
        return false
    }
    return densely_sampled_eval(bins, 359.25) == 0.0 && densely_sampled_eval(bins, wl.x) == v.x &&
    densely_sampled_eval(bins, wl.y) == v.y && densely_sampled_eval(bins, wl.z) == v.z && densely_sampled_eval(bins, wl.w) == v.w
}

pub fn check_neutral_albedo() -> bool {
    let wl = swl_sample_visible(0.375).lambda
    let grey = rgb_albedo_bake(rec.Vec3f { x: 0.5, y: 0.5, z: 0.5 })
    let reflectance = rgb_poly4_eval(grey, wl)
    let lit = rgb_poly4_illum_eval(grey, wl)
    let illuminant = mem.load_usize(colorspace_srgb() + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let white = densely_sampled_eval4(illuminant, wl)
    if reflectance.x != 0.5 || reflectance.y != 0.5 || reflectance.z != 0.5 || reflectance.w != 0.5 {
        return false
    }
    return white.x > 0.0 && white.w > 0.0 && lit.x == white.x * 0.5 && lit.y == white.y * 0.5 && lit.z == white.z * 0.5 && lit.w == white.w * 0.5
}
