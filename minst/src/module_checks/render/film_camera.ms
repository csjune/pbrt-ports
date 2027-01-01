// SPDX-License-Identifier: Apache-2.0
fn check_splats(film: usize) -> bool {
    film_set_sensor(film, mem.literal("nikon_d850"))
    let flags = film + layout.PBRT_FILM_FLAGS
    let named = film_sensor_lut(film)
    if (mem.load_i32(flags) & 496) != 208 || named == 0 {
        return false
    }
    film_set_sensor(film, mem.literal("cie1931"))
    if (mem.load_i32(flags) & 496) != 0 || film_sensor_lut(film) == named {
        return false
    }
    film_alloc_splats(film)
    let sums = mem.load_usize(film + layout.PBRT_FILM_SPLATS)
    if sums == 0 {
        return false
    }
    var swl = rec.zero_sampled_wavelengths()
    swl.lambda.x = 555.0
    swl.lambda.y = 555.0
    swl.lambda.z = 555.0
    swl.lambda.w = 555.0
    swl.density.x = 1.0
    swl.density.y = 1.0
    swl.density.z = 1.0
    swl.density.w = 1.0
    let unit = swl.density
    let rgb = spectrum_to_sensor_rgb(unit, swl)
    // CIE XYZ at 555 nm is (0.5120501, 1, 0.005749999). The standalone
    // sRGB conversion preserves its negative blue component.
    if !(ffi.fabs_f64(rgb.x as f64 - 0.119292) < 1e-3 && ffi.fabs_f64(rgb.y as f64 - 1.37991) < 1e-3 && ffi.fabs_f64(rgb.z as f64 + 0.169417) < 1e-3) {
        return false
    }
    var dim = unit
    dim.x = 0.25
    dim.y = 0.25
    dim.z = 0.25
    dim.w = 0.25
    // Pixel zero is outside the crop. The two center splats contribute
    // min(2 * 1, 1.5) + min(2 * 0.25, 1.5) = 2 times the CIE triplet.
    film_set_imaging_ratio(film, 2.0)
    film_add_splat(film, 0, 0, unit, swl)
    film_add_splat(film, 1, 0, unit, swl)
    film_add_splat(film, 1, 0, dim, swl)
    return mem.load_f64(sums) == 0.0 && mem.load_f64(sums + 8) == 0.0 && mem.load_f64(sums + 16) == 0.0 &&
    ffi.fabs_f64(mem.load_f64(sums + 24) - 1.0241002) < 2e-7 && mem.load_f64(sums + 32) == 2.0 &&
    ffi.fabs_f64(mem.load_f64(sums + 40) - 0.011499998) < 2e-9
}

pub fn check_box_sensor_splats() -> bool {
    let film = mem.stack(layout.PBRT_FILM_SIZE, 16)
    let filter = mem.stack(layout.PBRT_FILTER_SIZE, 8)
    codec.write_pbrt_filter(filter, rec.PbrtFilter { kind: 0, radius_x: 0.5, radius_y: 0.5, param_a: 0.0, param_b: 0.0 })
    if film_init(film, 2, 1, 1, 0, 2, 1, 1.5, filter) == 0 {
        return false
    }
    let valid = check_splats(film)
    film_free(film)
    return valid
}
