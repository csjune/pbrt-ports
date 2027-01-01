// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.layout
use integrators.bdpt
use render.film_camera
use scene.parser
use scene.scene
use std.native as mem

// The point source is outside the sphere. Scattering can light the center,
// but a corner ray misses the medium and a pure absorber cannot return light.
fn pixels(image: usize, scatter: bool) -> bool {
    if mem.load_i32(image + layout.PBRT_IMAGE_WIDTH) != 16 ||
    mem.load_i32(image + layout.PBRT_IMAGE_HEIGHT) != 16 ||
    mem.load_i32(image + layout.PBRT_IMAGE_CHANNELS) != 3 {
        return false
    }
    var green: f64 = 0.0
    var upper: f64 = 0.0
    var lower: f64 = 0.0
    var y: i32 = 0
    while y < 16 {
        var x: i32 = 0
        while x < 16 {
            let corner = (x == 0 || x == 15) && (y == 0 || y == 15)
            let center = x >= 6 && x < 10 && y >= 6 && y < 10
            var c: i32 = 0
            while c < 3 {
                let v = ffi.lml_img_get_channel(image, x, y, c, 3)
                if (mem.f32_bits(v) & 0x7f800000) == 0x7f800000 { return false }
                if (!scatter || corner) && v != 0.0 { return false }
                if c == 1 {
                    if center { green = green + v as f64 }
                    // Light from +Y is attenuated more on the bottom half.
                    if x >= 5 && x <= 10 && y >= 5 && y <= 10 {
                        if y < 8 { upper = upper + v as f64 } else { lower = lower + v as f64 }
                    }
                }
                c = c + 1
            }
            x = x + 1
        }
        y = y + 1
    }
    return !scatter || (green / 16.0 > 0.0 && lower > 0.0 && upper > 2.2 * lower)
}

fn render_medium(path: usize, scatter: bool) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let image = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    scene.scene_init(sc)
    var valid = parser.parse_scene_file(path, sc) != 0 &&
    mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 7 &&
    mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH) == 1 &&
    mem.load_i32(sc + layout.PBRT_SCENE_SPP) == 128 &&
    scene.scene_finalize(sc) != 0
    if valid {
        bdpt.render_bdpt_film(sc)
        valid = film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0, image) != 0
        if valid {
            valid = pixels(image, scatter)
            ffi.lml_img_free(image)
        }
    }
    scene.scene_free(sc)
    return valid
}

pub fn single_scatter() -> bool {
    let fog = render_medium(mem.literal("tests/data/bdpt-single-scatter.pbrt"), true)
    let absorber = render_medium(mem.literal("tests/data/bdpt-absorption.pbrt"), false)
    return fog && absorber
}
