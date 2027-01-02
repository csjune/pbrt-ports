// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use common.check_environment
use common.check_geometry
use common.check_instance_frame
use common.check_lanes
use common.check_minimum
use common.check_parameters
use common.check_records
use common.check_texture_inputs
use common.check_wide_film
use formats.image
use formats.ptex
use integrators.bdpt
use integrators.function_eval
use numeric.float_bits
use numeric.linalg_shims as lin
use numeric.sampling
use numeric.spectrum
use render.bssrdf
use render.bxdf
use render.film_camera
use render.light_setup
use render.lights
use render.materials
use render.procedural
use render.realistic_cam
use scene.parser
use scene.scene
use std.native as mem
use tables.rgb2spec_init
use tables.spectrum_data

fn check_schedule() -> bool {
    // Stratified discards nonsquares. Halton and Sobol keep using
    // intermediate samples but report only the powers of 6 and 2.
    for i in 1..257 {
        let n = i as i32
        let root = ffi.sqrt_f64(n as f64) as i32
        let stratified = if root * root == n { 1 } else { -1 }
        let halton = n == 1 || n == 6 || n == 36 || n == 216
        let sobol = n == 1 || n == 2 || n == 4 || n == 8 || n == 16 || n == 32 || n == 64 || n == 128 || n == 256
        if function_eval.sample_action(6, n, true) != stratified || function_eval.sample_action(2, n, true) != halton as i32 || function_eval.sample_action(4, n, true) != sobol as i32 {
            return false
        }
        for s in 0..7 {
            if function_eval.sample_action(s as i32, n, false) != 1 {
                return false
            }
        }
    }
    return true
}

fn clamped_spectrum() -> bool {
    let pairs = mem.stack(48, 16)
    codec.write_vec2f(pairs, rec.Vec2f { x: 400.0, y: 0.25 })
    codec.write_vec2f(pairs + layout.VEC2F_SIZE, rec.Vec2f { x: 500.0, y: 0.75 })
    codec.write_vec2f(pairs + 2 * layout.VEC2F_SIZE, rec.Vec2f { x: 700.0, y: 0.5 })
    return spectrum_data.eval_spectrum_pairs_clamped(pairs, 6, 350.0) == 0.25 &&
    spectrum_data.eval_spectrum_pairs_clamped(pairs, 6, 425.0) == 0.375 &&
    spectrum_data.eval_spectrum_pairs_clamped(pairs, 6, 500.0) == 0.75 &&
    spectrum_data.eval_spectrum_pairs_clamped(pairs, 6, 600.0) == 0.625 &&
    spectrum_data.eval_spectrum_pairs_clamped(pairs, 6, 810.0) == 0.5 &&
    spectrum_data.eval_spectrum_pairs_clamped(pairs, 2, 810.0) == 0.25
}

fn cpu_helpers() -> bool {
    let s = mem.stack(8, 8)
    let c = mem.stack(8, 8)
    ffi.lml_sincos(-0.5, s, c)
    let sin_error = ffi.fabs_f64(mem.load_f64(s) + 0.479425538604203)
    let cos_error = ffi.fabs_f64(mem.load_f64(c) - 0.8775825618903728)
    return sin_error < 1e-15 && cos_error < 1e-15 && ffi.lml_cbrtf(-27.0) == -3.0 &&
    ffi.lml_cbrtf(0.125) == 0.5 && ffi.lml_safe_acos_f64(1.25) == 0.0 &&
    ffi.lml_safe_acos_f64(-1.25) == 3.141592653589793
}

fn abs_dot() -> bool {
    let a = lin.vec3_make(1.0, -2.0, 3.0)
    let b = lin.vec3_make(-4.0, 1.0, 1.0)
    return lin.vec3_abs_dot(a, b) == 3.0 && lin.vec3_abs_dot(b, a) == 3.0 && lin.vec3_abs_dot(a, a) == 14.0
}

// The 30 outer points split off one by one. The balanced fallback
// divides the remaining 16 points at depths 30 through 33.
fn deep_samples(ls: usize) -> bool {
    let sampler = codec.read_pbrt_light_sampler(ls)
    if sampler.bit_trails == 0 || sampler.trail_depths == 0 {
        return false
    }
    let q = lin.vec3_make(0.0, 0.0, 18014398509481984.0)
    let mass = mem.stack(16, 8)
    mem.fill(mass, 0, 16)
    var sum = rec.zero_vec2f().x
    var high = false
    for i in 0..46 {
        let p = lights.light_sampler_pmf(ls, q, rec.zero_vec3f(), i as i32)
        let selected = lights.light_sampler_sample(ls, q, rec.zero_vec3f(), sum + p * 0.5, mass)
        if selected != i as i32 || !(p > 0.0) || codec.read_vec2f(mass).x != p {
            return false
        }
        let path = mem.load_i64(sampler.bit_trails + i as usize * 8)
        let depth = mem.load_i32(sampler.trail_depths + i as usize * 4)
        high = high || (depth >= 34 && (path & 8589934592) != 0)
        sum = sum + p
    }
    return high && sum > 0.99999 && sum < 1.00001
}

fn deep_light_tree() -> bool {
    let ls = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let points = ffi.lml_alloc_zero((46 * layout.PBRT_LIGHT_SIZE) as i64)
    if points == 0 {
        return false
    }
    let box = rec.Bounds3f { lo: rec.zero_vec3f(), hi: lin.vec3_make(18014398509481984.0, 18014398509481984.0, 0.0) }
    var light = rec.zero_pbrt_light()
    light.rgb = lin.vec3_make(1.0, 1.0, 1.0)
    let start = lin.vec3_make(4.1359030627651384e-25, 0.0, 0.0)
    var x = start.x // 2^-81
    for i in 0..46 {
        let p = points + i as usize * layout.PBRT_LIGHT_SIZE
        light.scale = light.scale + 1.0
        light.position_or_direction = lin.vec3_make(x, x, 0.0)
        codec.write_pbrt_light(p, light)
        light_setup.light_preprocess(p, 0, box)
        x = x * 8.0
    }
    light_setup.light_sampler_init(ls, 2, points, 46, 0)
    let valid = deep_samples(ls)
    light_setup.light_sampler_free(ls)
    ffi.lml_free(points)
    return valid
}

fn ptex_rgb() -> bool {
    let pt = mem.stack(layout.PBRT_PTEX_SIZE, 8)
    if ptex.ptex_open(mem.literal("tests/data/rgb-filter.ptx"), pt) == 0 {
        return false
    }
    let tex = mem.stack(layout.PBRT_TEXTURE_SIZE, 16)
    mem.fill(tex, 0, layout.PBRT_TEXTURE_SIZE)
    mem.store_i32(tex, 12)
    mem.store_usize(tex + layout.PBRT_TEXTURE_EXTRA, pt)
    codec.write_vec2f(tex + layout.PBRT_TEXTURE_U_SCALE, rec.Vec2f { x: 1.0, y: 1.0 })
    let uv = rec.Vec2f { x: 0.375, y: 0.625 }
    let valid = ptex.check_ptex_faces(pt) && procedural.check_ptex_selection(tex, uv) && materials.check_material_texture(tex, uv)
    ptex.ptex_free(pt)
    return valid
}

fn star_stop() -> bool {
    if !realistic_cam.builtin_aperture(mem.literal("gaussian")) ||
    !realistic_cam.builtin_aperture(mem.literal("square")) ||
    !realistic_cam.builtin_aperture(mem.literal("pentagon")) ||
    !realistic_cam.builtin_aperture(mem.literal("star")) ||
    realistic_cam.builtin_aperture(mem.literal("external.exr")) {
        return false
    }
    let file = mem.literal("build/test_tmp/star.dat")
    if scene_files.write_text(file, mem.literal("0 45 0 16\n")) == 0 {
        return false
    }
    let id = realistic_cam.realistic_lens_load_mask(file, 16.0, 2.0, 35.0, mem.literal("star"))
    ffi.lml_fs_remove(file)
    if id < 0 {
        return false
    }
    let cam = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    lin.xform_identity(xf)
    film_camera.camera_init(cam, id + 3, xf, 45.0, 64, 64, 0.0, 2.0, 0.0, 1.0, 7, 0, -1.0, 1.0, -1.0, 1.0)
    // With one planar stop there is no refraction. The star has a tip on
    // the negative x axis and a notch on the positive x axis.
    let weights = mem.stack(layout.VEC2F_SIZE, 8)
    codec.write_vec2f(weights, rec.Vec2f { x: -1.0, y: -1.0 })
    let p = rec.Vec2f { x: 32.0, y: 32.0 }
    let u = rec.Vec2f { x: 0.125, y: 0.5 }
    let left = realistic_cam.realistic_generate_ray_weighted(cam, id, p, u, 0.25, 7, weights, 0)
    let plain = film_camera.camera_generate_ray(cam, p, u, 0.25)
    let right = realistic_cam.realistic_generate_ray_weighted(cam, id, p, rec.Vec2f { x: 0.875, y: 0.5 }, 0.25, 7, weights + layout.VEC2F_SIZE / 2, 0)
    let w = codec.read_vec2f(weights)
    realistic_cam.realistic_lens_release(id)
    let o = left.origin
    let d = left.direction
    let blocked = right.direction
    return w.x > 0.25 && w.x < 0.375 && w.y == 0.0 &&
    d.x < -0.125 && d.z > 0.96875 &&
    ffi.fabs_f64(o.z as f64 - 0.045) < 1e-6 &&
    ffi.fabs_f64((o.x / o.z * d.z - d.x) as f64) < 1e-6 &&
    plain.origin.x == o.x && plain.origin.y == o.y && plain.origin.z == o.z &&
    plain.direction.x == d.x && plain.direction.y == d.y && plain.direction.z == d.z &&
    blocked.x == 0.0 && blocked.y == 0.0 && blocked.z == 0.0 &&
    right.time == 0.25 && right.medium == 7
}

fn gzip_scene(path: usize, expected_lights: i32) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let parsed = parser.parse_scene_file(path, sc) != 0
    var valid = expected_lights < 0 && !parsed
    if expected_lights >= 0 && parsed {
        let filename = mem.load_usize(sc + layout.PBRT_SCENE_OUTPUT_FILENAME)
        let film = sc + layout.PBRT_SCENE_FILM
        valid = filename != 0 && ffi.lml_str_eq(filename, mem.literal("split-name.exr")) != 0 &&
        mem.load_i32(film + layout.PBRT_FILM_WIDTH) == 7 &&
        mem.load_i32(film + layout.PBRT_FILM_HEIGHT) == 5 &&
        mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES) == 1 &&
        mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == expected_lights
    }
    scene.scene_free(sc)
    return valid
}

fn gzip_case(data: usize, n: i64, lights: i32) -> bool {
    let child = mem.literal("build/test_tmp/gzip-input.pbrt.gz")
    if ffi.lml_fs_write_file_direct_status(child, data, n) != 0 { return false }
    let direct = gzip_scene(child, lights)
    let included = gzip_scene(mem.literal("build/test_tmp/gzip-root.pbrt"), lights)
    return direct && included
}

// The first three members (84, 20, 56 bytes) split the Film filename
// across an empty member and form a valid scene with one sphere.
// The final 56-byte member adds a light. Damage must invalidate the scene.
fn gzip_members() -> bool {
    let count = mem.stack(8, 8)
    let data: usize = ffi.lml_fs_read_file_alloc(mem.literal("tests/data/gzip-members.pbrt.gz"), count)
    if data == 0 { return false }
    let n = mem.load_i64(count)
    let root = mem.literal("build/test_tmp/gzip-root.pbrt")
    var valid = false
    if n == 216 && scene_files.write_text(root, mem.literal("Include \"gzip-input.pbrt.gz\"\n")) != 0 {
        let prefix = gzip_case(data, 160, 0)
        let complete = gzip_case(data, n, 1)
        let truncated = gzip_case(data, n - 1, -1)
        let crc = data + (n as usize) - 8
        let saved = mem.load_u8(crc)
        mem.store_u8(crc, saved ^ 1)
        let bad_crc = gzip_case(data, n, -1)
        mem.store_u8(crc, saved)
        let size = crc + 4
        mem.store_u8(size, mem.load_u8(size) ^ 1)
        let bad_size = gzip_case(data, n, -1)
        valid = prefix && complete && truncated && bad_crc && bad_size
        ffi.lml_fs_remove(mem.literal("build/test_tmp/gzip-input.pbrt.gz"))
    }
    ffi.lml_fs_remove(root)
    ffi.lml_free(data)
    return valid
}

pub fn run() {
    rgb2spec_init.colorspace_init_builtins()
    ffi.lml_test_record(mem.literal("parser/gzip_members"), gzip_members() as i32)
    check_parameters.run()
    check_records.run()
    check_lanes.run()
    check_minimum.run()
    check_environment.run()
    check_geometry.run()
    check_texture_inputs.run()
    ffi.lml_test_record(mem.literal("lights/deep_bit_trail"), deep_light_tree() as i32)
    ffi.lml_test_record(mem.literal("intersection/instance_frame_round_trip"), check_instance_frame.round_trip() as i32)
    ffi.lml_test_record(mem.literal("intersection/curve_instances"), scene.check_curve_instances() as i32)
    ffi.lml_test_record(mem.literal("material/measured_tensor_retry"), bssrdf.check_measured_tensor_retry() as i32)
    ffi.lml_test_record(mem.literal("material/measured_normal"), bssrdf.check_measured_normal() as i32)
    ffi.lml_test_record(mem.literal("material/bump_maps"), materials.check_bump_maps() as i32)
    ffi.lml_test_record(mem.literal("material/hair_absorption"), bxdf.check_hair_absorption() as i32)
    ffi.lml_test_record(mem.literal("bsdf/diffuse_dispatch"), bxdf.check_diffuse_dispatch() as i32)
    ffi.lml_test_record(mem.literal("bsdf/thin_sheet"), bxdf.check_thin_sheet() as i32)
    ffi.lml_test_record(mem.literal("bsdf/transport_modes"), bdpt.check_transport_modes() as i32)
    ffi.lml_test_record(mem.literal("math/directed_rounding"), float_bits.check_directed_rounding() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_helpers"), cpu_helpers() as i32)
    ffi.lml_test_record(mem.literal("math/projection"), lin.check_projection() as i32)
    ffi.lml_test_record(mem.literal("camera/star_stop"), star_stop() as i32)
    ffi.lml_test_record(mem.literal("film/box_sensor_splats"), film_camera.check_box_sensor_splats() as i32)
    ffi.lml_test_record(mem.literal("film/wide_color_output"), check_wide_film.wide_film() as i32)
    ffi.lml_test_record(mem.literal("math/absolute_dot"), abs_dot() as i32)
    ffi.lml_test_record(mem.literal("sampling/fast_owen"), sampling.check_fast_owen() as i32)
    ffi.lml_test_record(mem.literal("spectrum/clamped_pairs"), clamped_spectrum() as i32)
    ffi.lml_test_record(mem.literal("spectrum/dense_bins"), spectrum.check_spectral_bins() as i32)
    ffi.lml_test_record(mem.literal("spectrum/neutral_albedo"), spectrum.check_neutral_albedo() as i32)
    ffi.lml_test_record(mem.literal("function/six_functions"), function_eval.check_six_functions() as i32)
    ffi.lml_test_record(mem.literal("function/schedule"), check_schedule() as i32)
    ffi.lml_test_record(mem.literal("function/mean_squared_error"), function_eval.check_mean_squared_error() as i32)
    ffi.lml_test_record(mem.literal("texture/ptex_rgb"), ptex_rgb() as i32)
    ffi.lml_test_record(mem.literal("io/bilerp_channels"), image.check_bilerp_channels() as i32)
    ffi.lml_test_record(mem.literal("io/filmic_fit"), image.check_filmic_fit() as i32)
    ffi.lml_test_record(mem.literal("io/dwa_dc"), image.check_dwa_dc() as i32)
    ffi.lml_test_record(mem.literal("io/ply_attributes"), image.check_ply_channels() as i32)
}
