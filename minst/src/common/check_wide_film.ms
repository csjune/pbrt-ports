// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.spectrum
use render.film_camera
use scene.scene
use std.native as mem

fn metadata_matches(raw: usize) -> bool {
    let md = codec.read_lml_exr_metadata(raw)
    let window = md.data_window
    let full = md.display_window
    let c = md.chromaticities
    return (md.flags & 23) == 23 && md.samples_per_pixel == 16 &&
    window.item0 == 1 && window.item1 == 1 && window.item2 == 128 && window.item3 == 128 &&
    full.item0 == 0 && full.item1 == 0 && full.item2 == 129 && full.item3 == 129 &&
    c.item0 == 0.708 as f32 && c.item1 == 0.292 as f32 && c.item2 == 0.17 as f32 && c.item3 == 0.797 as f32 &&
    c.item4 == 0.131 as f32 && c.item5 == 0.046 as f32
}

fn primary_matches(img: usize, x: i32, y: i32, exr: bool, scale: f64) -> bool {
    let r = ffi.lml_img_get_channel(img, x, y, 0, 0) as f64
    let g = ffi.lml_img_get_channel(img, x, y, 1, 0) as f64
    let b = ffi.lml_img_get_channel(img, x, y, 2, 0) as f64
    // The CIE XYZ triplet at 555 nm, in linear Rec.2020 (EXR) or sRGB (PFM).
    let red: f64 = if exr { 0.52189 } else { 0.119292 }
    let green: f64 = if exr { 1.27518 } else { 1.37991 }
    let blue: f64 = if exr { -0.02832 } else { -0.169417 }
    return ffi.fabs_f64(r - scale * red) < 1e-3 &&
    ffi.fabs_f64(g - scale * green) < 1e-3 && ffi.fabs_f64(b - scale * blue) < 1e-3
}

fn check_file(sc: usize, name: usize, exr: bool) -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 16)
    let md = mem.stack(layout.LML_EXR_METADATA_SIZE, 8)
    let size = mem.stack(8, 8)
    let wrote = scene.scene_write_film(sc, name, 1.0) != 0
    let data = if wrote { ffi.lml_fs_read_file_alloc(name, size) } else { 0 }
    ffi.lml_fs_remove(name)
    if data == 0 {
        return false
    }
    let count = mem.load_i64(size)
    let read = if exr { ffi.lml_exr_decode_with_metadata(data, count, img, md) } else { ffi.lml_img_decode_with_flags(data, count, img, 0) }
    ffi.lml_free(data)
    if read == 0 {
        return false
    }
    let picture = codec.read_pbrt_image(img)
    let valid = picture.width == 128 && picture.height == 128 && picture.channels == 3 &&
    (!exr || metadata_matches(md)) && primary_matches(img, 0, 0, exr, 1.0) &&
    primary_matches(img, 127, 127, exr, 0.5) && primary_matches(img, 0, 127, exr, 0.0)
    ffi.lml_img_free(img)
    return valid
}

pub fn wide_film() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let film = sc + layout.PBRT_SCENE_FILM
    let kernel = mem.stack(layout.PBRT_FILTER_SIZE, 8)
    codec.write_pbrt_filter(kernel, rec.PbrtFilter { kind: 0, radius_x: 0.5, radius_y: 0.5, param_a: 0.0, param_b: 0.0 })
    if film_camera.film_init(film, 130, 130, 1, 1, 129, 129, 4.0, kernel) == 0 {
        scene.scene_free(sc)
        return false
    }
    mem.store_usize(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE, spectrum.colorspace_for_image(3))
    var swl = rec.zero_sampled_wavelengths()
    swl.lambda.x = 555.0
    swl.lambda.y = 555.0
    swl.lambda.z = 555.0
    swl.lambda.w = 555.0
    swl.density.x = 1.0
    swl.density.y = 1.0
    swl.density.z = 1.0
    swl.density.w = 1.0
    film_camera.film_add_sample(film, 1, 1, swl.density, swl, 2.0)
    film_camera.film_add_sample(film, 128, 128, swl.density, swl, 1.0)
    film_camera.film_add_sample(film, 128, 128, rec.zero_sampled_wavelengths().density, swl, 1.0)
    // The 128 x 128 crop reaches the parallel row conversion threshold.
    ffi.lml_parallel_init(2)
    let pfm = check_file(sc, mem.literal("build/test_tmp/wide.pfm"), false)
    let exr = check_file(sc, mem.literal("build/test_tmp/wide.exr"), true)
    ffi.lml_parallel_cleanup()
    scene.scene_free(sc)
    return pfm && exr
}
