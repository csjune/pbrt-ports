// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use numeric.linalg_shims as lin
use render.film_camera
use scene.parser
use scene.scene
use std.native as mem

// A slit one texel wide admits some primary rays but no complete
// differential pair. The regular mask has a 16x16 transmitting square.
fn write_mask(path: usize, regular: bool) -> bool {
    let data = mem.stack(4108, 16)
    mem.fill(data, 0, 4108)
    if regular {
        mem.copy(data, mem.literal("Pf\n32 32\n-1\n"), 12)
        for y in 8..24 {
            for x in 8..24 {
                mem.store_f32(data + 12 + (32 * y + x) as usize * 4, if y < 16 { 0.5 } else { 2.0 })
            }
        }
        return ffi.lml_fs_write_file_direct_status(path, data, 4108) == 0
    }
    mem.copy(data, mem.literal("Pf\n512 1\n-1\n"), 12)
    mem.store_f32(data + 12 + 257 * 4, 1.0)
    return ffi.lml_fs_write_file_direct_status(path, data, 2060) == 0
}

fn zero(v: rec.Vec3f) -> bool {
    return v.x == 0.0 && v.y == 0.0 && v.z == 0.0
}

fn footprint(cam: usize, pairs: i32) -> bool {
    let md = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 16)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let origins = mem.stack(48, 16)
    mem.fill(md, 165, layout.PBRT_CAM_MIN_DIFF_SIZE)
    film_camera.camera_find_min_diffs(cam, md)
    let min = codec.read_pbrt_cam_min_diff(md)
    let p = rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 }
    codec.write_surface_interaction(si, rec.zero_surface_interaction())
    codec.write_vec3f(si, p)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 })
    let td = film_camera.si_texture_diffs_approx(cam, 0.5, md, 1.0, si)
    film_camera.si_position_diffs(cam, 0.5, md, 1.0, si, origins)
    let ox = codec.read_vec3f(origins)
    let oy = codec.read_vec3f(origins + layout.VEC3F_SIZE)
    if !zero(lin.vec3_sub(ox, lin.vec3_add(p, td.dpdx))) || !zero(lin.vec3_sub(oy, lin.vec3_add(p, td.dpdy))) {
        return false
    }
    if pairs == 0 {
        return zero(min.dx_position) && zero(min.dy_position) && zero(min.dx_direction) && zero(min.dy_direction) &&
        zero(td.dpdx) && zero(td.dpdy)
    }
    // The regular and mixed fixtures have different film aspect ratios.
    var dx = rec.Vec3f { x: 0.01312, y: 0.000454, z: 0.0 }
    var dy = rec.Vec3f { x: -0.000452, y: -0.013802, z: 0.0 }
    if pairs == 15 {
        // Including the lone horizontal neighbor shrinks dx.x to 0.0592466.
        if !(ffi.fabs_f64(td.dpdx.x as f64 - 0.059255) < 0.000002) { return false }
        dx = rec.Vec3f { x: 0.059255, y: 0.0, z: 0.0 }
        dy = rec.Vec3f { x: 0.0, y: -0.059237, z: 0.0 }
    }
    return min.dx_position.x > 0.0 && min.dy_position.y < 0.0 &&
    min.dx_direction.x > 0.0 && min.dy_direction.y < 0.0 &&
    lin.vec3_len_sq(lin.vec3_sub(td.dpdx, dx)) < 1e-10 && lin.vec3_len_sq(lin.vec3_sub(td.dpdy, dy)) < 1e-10
}

fn diagonal(cam: usize, size: rec.Vec2f, primary: i32, complete: i32) -> bool {
    let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
    var accepted: i32 = 0
    var pairs: i32 = 0
    var x_only: i32 = 0
    var cursor = rec.zero_vec2f()
    for i in 0..512 {
        let t = cursor.x / 511.0
        let p = rec.Vec2f { x: t * size.x, y: t * size.y }
        let lens = rec.Vec2f { x: 0.5, y: 0.5 }
        let r = film_camera.camera_generate_ray(cam, p, lens, 0.5)
        if lin.vec3_len_sq(r.direction) > 0.0 {
            accepted = accepted + 1
            film_camera.camera_ray_diffs(cam, p, lens, 0.5, 1.0, r.origin, r.direction, diff)
            let aux = codec.read_pbrt_ray_diff(diff)
            if lin.vec3_len_sq(aux.rx_direction) > 0.0 && lin.vec3_len_sq(aux.ry_direction) > 0.0 {
                pairs = pairs + 1
            } else if complete == 15 {
                // The public pair is cleared even when just one axis is
                // clipped. Probe both sides with the exact binary32 0.05 step.
                let xp = rec.Vec2f { x: p.x + 0.05000000074505806, y: p.y }
                let xm = rec.Vec2f { x: p.x - 0.05000000074505806, y: p.y }
                let yp = rec.Vec2f { x: p.x, y: p.y + 0.05000000074505806 }
                let ym = rec.Vec2f { x: p.x, y: p.y - 0.05000000074505806 }
                let dx = !zero(film_camera.camera_generate_ray(cam, xp, lens, 0.5).direction) ||
                !zero(film_camera.camera_generate_ray(cam, xm, lens, 0.5).direction)
                let dy = !zero(film_camera.camera_generate_ray(cam, yp, lens, 0.5).direction) ||
                !zero(film_camera.camera_generate_ray(cam, ym, lens, 0.5).direction)
                if dx && !dy && zero(aux.rx_direction) && zero(aux.ry_direction) {
                    x_only = x_only + 1
                }
            }
        }
        cursor.x = cursor.x + 1.0
    }
    if complete == 15 && x_only != 1 { return false }
    return accepted == primary && pairs == complete && footprint(cam, complete)
}

fn check(source: usize, size: rec.Vec2f, primary: i32, complete: i32) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let path = mem.literal("build/test_tmp/minimum.pbrt")
    let lens = mem.literal("build/test_tmp/minimum.dat")
    let mask = mem.literal("build/test_tmp/minimum.pfm")
    scene.scene_init(sc)
    let ready = scene_files.write_text(lens, mem.literal("50 5 1.5 20\n-50 2 1 20\n0 45 0 16\n")) != 0 &&
    write_mask(mask, complete == 512) && scene_files.write_text(path, source) != 0 &&
    parser.parse_scene_file(path, sc) != 0 && scene.scene_finalize(sc) != 0
    let cam = sc + layout.PBRT_SCENE_CAMERA
    let valid = ready && mem.load_i32(cam + layout.PBRT_CAMERA_KIND) >= 3 && diagonal(cam, size, primary, complete)
    scene.scene_free(sc)
    ffi.lml_fs_remove(path)
    ffi.lml_fs_remove(mask)
    ffi.lml_fs_remove(lens)
    return valid
}

pub fn run() {
    let partial = mem.literal("Camera \"realistic\" \"string lensfile\" \"minimum.dat\" \"float focusdistance\" 2 \"float aperturediameter\" 16 \"string aperture\" \"minimum.pfm\"\nFilm \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1 \"float diagonal\" 35\nPixelFilter \"box\"\nSampler \"independent\" \"integer pixelsamples\" 1\nWorldBegin\n")
    let mixed = mem.literal("Camera \"realistic\" \"string lensfile\" \"minimum.dat\" \"float focusdistance\" 2 \"float aperturediameter\" 16 \"string aperture\" \"minimum.pfm\"\nFilm \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16 \"float diagonal\" 35\nPixelFilter \"box\"\nSampler \"independent\" \"integer pixelsamples\" 1\nWorldBegin\n")
    let blocked = mem.literal("Camera \"realistic\" \"string lensfile\" \"minimum.dat\" \"float focusdistance\" 2 \"float aperturediameter\" 16 \"string aperture\" \"minimum.pfm\"\nFilm \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 128 \"float diagonal\" 35\nPixelFilter \"box\"\nSampler \"independent\" \"integer pixelsamples\" 1\nWorldBegin\n")
    let regular = mem.literal("Camera \"realistic\" \"string lensfile\" \"minimum.dat\" \"float focusdistance\" 2 \"float aperturediameter\" 16 \"string aperture\" \"minimum.pfm\"\nFilm \"rgb\" \"integer xresolution\" 80 \"integer yresolution\" 40 \"float diagonal\" 35\nPixelFilter \"box\"\nSampler \"independent\" \"integer pixelsamples\" 1\nWorldBegin\n")
    ffi.lml_test_record(mem.literal("camera/minimum_partial"), check(partial, rec.Vec2f { x: 1.0, y: 1.0 }, 16, 0) as i32)
    ffi.lml_test_record(mem.literal("camera/minimum_mixed"), check(mixed, rec.Vec2f { x: 16.0, y: 16.0 }, 16, 15) as i32)
    ffi.lml_test_record(mem.literal("camera/minimum_blocked"), check(blocked, rec.Vec2f { x: 1.0, y: 128.0 }, 0, 0) as i32)
    ffi.lml_test_record(mem.literal("camera/minimum_regular"), check(regular, rec.Vec2f { x: 80.0, y: 40.0 }, 512, 512) as i32)
}
