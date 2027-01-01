// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use render.light_setup
use render.lights
use std.native as mem

fn distribution_sample(table: usize, u: rec.Vec2f, expected: rec.Vec2f, density: f64) -> bool {
    let pdf = mem.stack(layout.VEC2F_SIZE, 8)
    codec.write_vec2f(pdf, rec.Vec2f { x: -1.0, y: -1.0 })
    let p = lights.pc2d_sample(table, u, pdf)
    let mass = codec.read_vec2f(pdf).x
    return ffi.fabs_f64((p.x - expected.x) as f64) < 1e-6 && ffi.fabs_f64((p.y - expected.y) as f64) < 1e-6 &&
    mass as f64 == density && lights.pc2d_pdf(table, p) == mass
}

fn environment(format: i32) -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 16)
    if image.image_init(img, 128, 128, 4, format, 0) == 0 {
        return false
    }
    // Clipping negative channels before taking the RGB mean yields 5 in
    // the first quadrant and 1 elsewhere. Alpha is not a radiance channel.
    for y in 0..128 {
        for x in 0..128 {
            let bright = x < 64 && y < 64
            image.image_set_channel(img, x as i32, y as i32, 0, if bright { 4.0 } else { -2.0 })
            image.image_set_channel(img, x as i32, y as i32, 1, if bright { 5.0 } else { 1.0 })
            image.image_set_channel(img, x as i32, y as i32, 2, if bright { 6.0 } else { 2.0 })
            image.image_set_channel(img, x as i32, y as i32, 3, if bright { 0.0 } else { 1.0 })
        }
    }
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    var source = rec.zero_pbrt_light()
    source.kind = 5
    source.aux = img
    source.scale = 1.0
    source.rgb = rec.Vec3f { x: 1.0, y: 1.0, z: 1.0 }
    codec.write_pbrt_light(light, source)
    let bounds = rec.Bounds3f { lo: rec.zero_vec3f(), hi: rec.Vec3f { x: 2.0, y: 2.0, z: 2.0 } }
    light_setup.light_preprocess(light, 0, bounds)
    let built = codec.read_pbrt_light(light)
    let full = built.full_distribution
    let comp = built.compensated_distribution
    // The full density integrates to (2.5 + 3 * 0.5) / 4 = 1.
    // After subtracting the average only the bright quadrant remains.
    let dark = rec.Vec2f { x: 0.9375, y: 0.75 }
    let valid = full != 0 && comp != 0 && full != comp &&
    distribution_sample(full, rec.Vec2f { x: 0.625, y: 0.375 }, rec.Vec2f { x: 0.375, y: 0.25 }, 2.5) &&
    distribution_sample(full, rec.Vec2f { x: 0.9375, y: 0.875 }, dark, 0.5) &&
    distribution_sample(comp, rec.Vec2f { x: 0.5, y: 0.5 }, rec.Vec2f { x: 0.25, y: 0.25 }, 4.0) &&
    lights.pc2d_pdf(comp, dark) == 0.0
    lights.light_free(light)
    ffi.lml_img_free(img)
    return valid
}

fn rgb_primary(img: usize, coord: i32, expected: rec.Vec3f, alpha: f64) -> bool {
    let r = ffi.lml_img_get_channel(img, coord, coord, 0, 0)
    let g = ffi.lml_img_get_channel(img, coord, coord, 1, 0)
    let b = ffi.lml_img_get_channel(img, coord, coord, 2, 0)
    return ffi.fabs_f64(r as f64 - expected.x as f64) < 1e-6 &&
    ffi.fabs_f64(g as f64 - expected.y as f64) < 1e-6 &&
    ffi.fabs_f64(b as f64 - expected.z as f64) < 1e-6 &&
    ffi.lml_img_get_channel(img, coord, coord, 3, 0) as f64 == alpha
}

fn convert_image(space: i32, size: i32, red: rec.Vec3f, blue: rec.Vec3f) -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 16)
    if image.image_init(img, size, size, 4, 2, 0) == 0 {
        return false
    }
    let end = size - 1
    let tag = img + layout.PBRT_IMAGE_COLOR_SPACE
    mem.store_i32(tag, space)
    image.image_set_channel(img, 0, 0, 0, 1.0)
    image.image_set_channel(img, 0, 0, 3, 0.25)
    image.image_set_channel(img, end, end, 2, 1.0)
    image.image_set_channel(img, end, end, 3, 0.75)
    image.image_convert_to_srgb(img)
    let converted = mem.load_i32(tag) == 1 && rgb_primary(img, 0, red, 0.25) && rgb_primary(img, end, blue, 0.75)
    image.image_convert_to_srgb(img)
    let repeat = rgb_primary(img, 0, red, 0.25) && rgb_primary(img, end, blue, 0.75)
    ffi.lml_img_free(img)
    return converted && repeat
}

pub fn run() {
    ffi.lml_parallel_init(2)
    let full = environment(2)
    let half = environment(1)
    let p3 = convert_image(2, 2, rec.Vec3f { x: 1.2248998, y: -0.0420634, z: -0.0196448 }, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0982985 })
    let rec2020 = convert_image(3, 128, rec.Vec3f { x: 1.6603602, y: -0.1245638, z: -0.0181567 }, rec.Vec3f { x: -0.0728223, y: -0.0083478, z: 1.1187586 })
    let aces = convert_image(4, 2, rec.Vec3f { x: 2.5579488, y: -0.2779897, z: -0.0171747 }, rec.Vec3f { x: -0.3917446, y: -0.0934886, z: 1.0812682 })
    ffi.lml_parallel_cleanup()
    ffi.lml_test_record(mem.literal("lights/compensated_environment"), (full && half) as i32)
    ffi.lml_test_record(mem.literal("io/convert_primaries"), (p3 && rec2020 && aces) as i32)
}
