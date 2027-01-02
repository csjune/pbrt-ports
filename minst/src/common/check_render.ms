// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.path
use integrators.volpath
use integrators.wavefront
use numeric.linalg_shims as lin
use numeric.spectrum
use render.bvh
use render.media
use scene.parser
use scene.scene
use std.native as mem
use tables.fixtures
use tables.rgb2spec_init

fn binary_ray(tree: usize, ro: rec.Vec3f, rd: rec.Vec3f, deferred: bool, mesh: i32) -> bool {
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let interval = if deferred { rec.Vec2f { x: 2.875, y: 3.0 } } else { rec.Vec2f { x: 0.875, y: 1.0 } }
    let before = interval.x
    let distance = interval.y
    if bvh.bvh_intersect(tree, ro, rd, before, si) != 0 || bvh.bvh_intersect_p(tree, ro, rd, before) != 0 {
        return false
    }
    if bvh.bvh_intersect_p(tree, ro, rd, distance) != 1 || bvh.bvh_intersect(tree, ro, rd, 8.0, si) != 1 {
        return false
    }
    let hit = codec.read_surface_interaction(si)
    return hit.t == distance && hit.mesh == mesh
}

// Construct a two-leaf binary tree directly. The normal builder emits wide nodes.
fn binary_bvh() -> bool {
    let tree = mem.stack(layout.PBRT_BVH_SIZE, 16)
    // Reserve the larger of the FP32 and FP64 layouts for the arrays.
    let nodes = mem.stack(3 * 56, 16)
    let refs = mem.stack(2 * 8, 8)
    let meshes = mem.stack(2 * 64, 16)
    let far = mem.stack(3 * 24, 16)
    let lo = lin.vec3_make(0.0, 0.0, 1.0)
    let hi = lin.vec3_make(2.0, 2.0, 3.0)
    let bounds = rec.Bounds3f { lo, hi }
    let lower = rec.Bounds3f { lo, hi: lin.vec3_make(1.0, 1.0, 1.0) }
    let upper = rec.Bounds3f { lo: lin.vec3_make(0.0, 0.0, 3.0), hi }
    codec.write_linear_bvhnode(nodes, rec.LinearBVHNode { bounds, offset: 2, count: 0, axis: 2, flags: 0 })
    codec.write_linear_bvhnode(nodes + layout.LINEAR_BVH_NODE_SIZE, rec.LinearBVHNode { bounds: lower, offset: 0, count: 1, axis: 0, flags: 0 })
    codec.write_linear_bvhnode(nodes + 2 * layout.LINEAR_BVH_NODE_SIZE, rec.LinearBVHNode { bounds: upper, offset: 1, count: 1, axis: 0, flags: 0 })
    codec.write_vec3f(far, upper.lo)
    codec.write_vec3f(far + layout.VEC3F_SIZE, lin.vec3_make(2.0, 0.0, 3.0))
    codec.write_vec3f(far + 2 * layout.VEC3F_SIZE, lin.vec3_make(0.0, 2.0, 3.0))
    for i in 0..2 {
        let pos = if i == 0 { fixtures.inst_coords() } else { far }
        codec.write_pbrt_tri_mesh(meshes + i as usize * layout.PBRT_TRI_MESH_SIZE, rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: pos, normals: 0, uv: 0, indices: fixtures.inst_idx(), mat_id: i as i32, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: i as i32 })
        codec.write_bvhprim_ref(refs + i as usize * layout.BVH_PRIM_REF_SIZE, rec.BVHPrimRef { mesh_id: i as i32, triangle_id: 0 })
    }
    codec.write_pbrt_bvh(tree, rec.PbrtBVH { nodes, n_nodes: 3, prims: refs, n_prims: 2, meshes, n_meshes: 2, world_bounds: bounds, shapes: 0, n_shapes: 0, curves: 0, n_curves: 0, kdtree: 0 })
    let front = lin.vec3_make(0.25, 0.25, 0.0)
    let back = lin.vec3_make(0.25, 0.25, 4.0)
    let up = lin.vec3_make(0.0, 0.0, 1.0)
    let down = lin.vec3_make(0.0, 0.0, -1.0)
    if !binary_ray(tree, front, up, false, 0) || !binary_ray(tree, back, down, false, 1) {
        return false
    }
    // Inside the front bounds but outside that triangle. Pop the far child.
    return binary_ray(tree, lin.vec3_make(0.75, 0.75, 0.0), up, true, 1)
}

// Neutral coefficients have the same value at all four wavelengths.
// The third component is the weight of the sole emitting voxel.
fn rgb_cell(med: usize, p: rec.Vec3f, expected: rec.Vec3f) -> bool {
    let sw = spectrum.swl_sample_visible(0.5)
    let props = media.medium_sample_point(med, p, sw.lambda)
    let a = props.sigma_a
    let s = props.sigma_s
    let t = media.medium_sample_sigma_t_ray(med, p, lin.vec3_make(1.0, 0.0, 0.0), 0.0, sw.lambda, 0, 0)
    if a.x != expected.x || a.y != a.x || a.z != a.x || a.w != a.x || s.x != expected.y || s.y != s.x || s.z != s.x || s.w != s.x {
        return false
    }
    if t.x != expected.x + expected.y || t.y != t.x || t.z != t.x || t.w != t.x {
        return false
    }
    let il = mem.load_usize(spectrum.colorspace_srgb() + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let white = spectrum.densely_sampled_eval4(il, sw.lambda)
    if white.x <= 0.0 || white.y <= 0.0 || white.z <= 0.0 || white.w <= 0.0 {
        return false
    }
    let le = props.le
    return le.x == white.x * expected.z && le.y == white.y * expected.z && le.z == white.z * expected.z && le.w == white.w * expected.z
}

fn grid_samples(med: usize) -> bool {
    let left = lin.vec3_make(0.25, 0.25, 0.25)
    let middle = lin.vec3_make(0.5, 0.25, 0.25)
    let right = lin.vec3_make(0.75, 0.25, 0.25)
    let edge = lin.vec3_make(0.0, 0.25, 0.25)
    if !rgb_cell(med, left, lin.vec3_make(0.5, 0.5, 1.0)) || !rgb_cell(med, middle, lin.vec3_make(1.0, 0.25, 0.5)) {
        return false
    }
    // The missing neighbor at the lower boundary contributes zero.
    if !rgb_cell(med, right, lin.vec3_make(1.5, 0.0, 0.0)) || !rgb_cell(med, edge, lin.vec3_make(0.25, 0.25, 0.5)) {
        return false
    }
    // All eight weights are positive. At fractions (1/2, 3/4, 7/8)
    // the scaled coefficients are 83/64 and 84/64. Voxel 000 gets 1/64.
    return rgb_cell(med, lin.vec3_make(0.5, 0.625, 0.6875), lin.vec3_make(1.296875, 1.3125, 0.015625))
}

fn rgb_grid() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = parser.parse_scene_file(mem.literal("tests/data/rgb-grid.pbrt"), sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA) == 1
    if valid {
        let med = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
        // Parsing already baked the spectra alongside the majorant grid.
        // Borrow the RGB arrays without the cache. Only the scene owns them.
        let raw = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
        mem.copy(raw, med, layout.PBRT_MEDIUM_SIZE)
        mem.store_usize(raw + layout.PBRT_MEDIUM_MAJORANT_GRID, 0)
        valid = mem.load_usize(med + layout.PBRT_MEDIUM_MAJORANT_GRID) != 0 && grid_samples(med) && grid_samples(raw)
    }
    scene.scene_free(sc)
    return valid
}

// Isolate the writer from sampling. The two nonempty pixels lie in
// different ZIP blocks. All other channel values start at zero.
fn fill_aux(film: rec.PbrtFilm, gb: bool) -> bool {
    if film.aux == 0 || film.width != 2 || film.height != 17 {
        return false
    }
    if gb {
        if (film.flags & 7) != 1 || film.pixels == 0 {
            return false
        }
        // Albedo uses the RGB weight. Position and depth use the surface weight.
        mem.store_f64(film.pixels + 3 * 8, 4.0)
        mem.store_f64(film.aux + layout.G_PIXEL_ALBEDO, 1.0)
        mem.store_f64(film.aux, 2.0)
        let geometry = film.aux + layout.G_PIXEL_GEOMETRY
        codec.write_vec3f(geometry, lin.vec3_make(6.0, 4.0, -2.0))
        codec.write_vec3f(geometry + layout.VEC3F_SIZE, lin.vec3_make(-1.0, 2.0, 0.0))
        codec.write_vec3f(geometry + 2 * layout.VEC3F_SIZE, lin.vec3_make(-3.0, 0.0, 0.0))
        let last = film.aux + 33 * layout.G_PIXEL_SIZE
        mem.store_i64(last + layout.G_PIXEL_SAMPLES, 3)
        codec.write_vec3f(last + layout.G_PIXEL_MEAN, lin.vec3_make(2.0, 0.0, 0.0))
        codec.write_vec3f(last + layout.G_PIXEL_S, lin.vec3_make(8.0, 0.0, 0.0))
    } else {
        if (film.flags & 7) != 2 || film.options.n_buckets != 4 {
            return false
        }
        let last = film.aux + 33 * 4 * layout.BUCKET_SIZE
        codec.write_bucket(film.aux + 3 * layout.BUCKET_SIZE, rec.Bucket { sum: 1.0, weight: 4.0, splat: 0.0 })
        codec.write_bucket(last, rec.Bucket { sum: 3.0, weight: 2.0, splat: 0.0 })
        codec.write_bucket(last + layout.BUCKET_SIZE, rec.Bucket { sum: 0.0, weight: 0.0, splat: 1.0 })
    }
    return true
}

fn aux_channels(img: usize, gb: bool) -> bool {
    let header = codec.read_pbrt_image(img)
    if header.width != 2 || header.height != 17 {
        return false
    }
    // The decoder preserves alphabetical order for non-RGB channel sets.
    if gb {
        if header.channels != 25 || header.format != 1 {
            return false
        }
        // Albedo.R, N.Y, P.X and abs(dzdx).
        if ffi.lml_img_get_channel(img, 0, 0, 2, 1) != 0.25 || ffi.lml_img_get_channel(img, 0, 0, 6, 1) != -1.0 {
            return false
        }
        if ffi.lml_img_get_channel(img, 0, 0, 11, 1) != 3.0 || ffi.lml_img_get_channel(img, 0, 0, 21, 1) != 0.5 {
            return false
        }
        // Sample variance = 8 / (3 - 1), relative variance = 4 / 2.
        return ffi.lml_img_get_channel(img, 1, 16, 20, 1) == 4.0 && ffi.lml_img_get_channel(img, 1, 16, 17, 1) == 2.0 && ffi.lml_img_get_channel(img, 1, 16, 16, 1) == 0.0
    }
    if header.channels != 7 || header.format != 2 {
        return false
    }
    // A unit splat with scale 1/2 in a 100 nm bucket.
    let splat = ffi.lml_img_get_channel(img, 1, 16, 4, 1)
    return ffi.lml_img_get_channel(img, 0, 0, 6, 1) == 0.25 && ffi.lml_img_get_channel(img, 1, 16, 3, 1) == 1.5 && splat > 0.534284 && splat < 0.534285 && ffi.lml_img_get_channel(img, 1, 16, 5, 1) == 0.0
}

extern fn lml_exr_read_transforms(data: ptr, size: i64, camera: ptr, ndc: ptr) -> i32

// Both cameras have identity views. The orthographic camera has a half-scale
// NDC transform. The spherical camera has no projection. Both use EXR m44f.
fn aux_transforms(data: usize, size: i64, gb: bool) -> bool {
    let camera = mem.stack(64, 16)
    let ndc = mem.stack(64, 16)
    mem.fill(camera, 0, 64)
    mem.fill(ndc, 0, 64)
    let mask = lml_exr_read_transforms(data, size, camera, ndc)
    if mem.load_f32(camera) != 1.0 { return false }
    if gb { return mask == 3 && mem.load_f32(ndc) == 0.5 }
    return mask == 1 && mem.load_f32(ndc) == 0.0
}

fn aux_output(gb: bool, parallel: bool) -> bool {
    let source = if gb { mem.literal("tests/data/aux-gbuffer.pbrt") } else { mem.literal("tests/data/aux-spectral.pbrt") }
    let output = mem.literal("build/test_tmp/minst-test-aux.exr")
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    ffi.lml_fs_remove(output)
    var valid = parser.parse_scene_file(source, sc) != 0 && scene.scene_finalize(sc) != 0
    if valid {
        // Non-EXR output must fail without disturbing the film.
        let wrong_format = mem.literal("build/test_tmp/minst-test-aux.png")
        valid = fill_aux(codec.read_pbrt_film(sc + layout.PBRT_SCENE_FILM), gb) &&
        scene.scene_write_film(sc, wrong_format, 0.5) == 0
        ffi.lml_fs_remove(wrong_format)
        ffi.lml_parallel_init(if parallel { 2 } else { 1 })
        // Also exercise the streaming EXR writer with an actual open failure.
        valid = valid && ffi.lml_fs_mkdir_p(output, 493) == 1 &&
        scene.scene_write_film(sc, output, 0.5) == 0 && ffi.lml_fs_remove(output) == 1 &&
        scene.scene_write_film(sc, output, 0.5) == 1
        ffi.lml_parallel_cleanup()
    }
    scene.scene_free(sc)
    if valid {
        let length = mem.stack(8, 8)
        let data = ffi.lml_fs_read_file_alloc(output, length)
        valid = data != 0
        if valid {
            let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
            let size = mem.load_i64(length)
            valid = aux_transforms(data, size, gb) && ffi.lml_exr_decode(data, size, img) != 0
            ffi.lml_free(data)
            if valid {
                valid = aux_channels(img, gb)
                ffi.lml_img_free(img)
            }
        }
    }
    ffi.lml_fs_remove(output)
    return valid
}

// The orthographic rays see the emitter on the left and empty space on the right.
fn retry_pixels(output: usize) -> bool {
    let size = mem.stack(8, 8)
    let data = ffi.lml_fs_read_file_alloc(output, size)
    if data == 0 { return false }
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let decoded = ffi.lml_img_decode_with_flags(data, mem.load_i64(size), img, 0)
    ffi.lml_free(data)
    if decoded == 0 { return false }
    let header = codec.read_pbrt_image(img)
    var valid = header.width == 2 && header.height == 1 && header.channels == 3
    var sum: f32 = 0.0
    var channel: i32 = 0
    while valid && channel < 3 {
        sum = sum + ffi.lml_img_get_channel(img, 0, 0, channel, 3)
        valid = ffi.lml_img_get_channel(img, 1, 0, channel, 3) == 0.0
        channel = channel + 1
    }
    ffi.lml_img_free(img)
    return valid && sum > 0.0 && (mem.f32_bits(sum) & 0x7f800000) != 0x7f800000
}

fn render_to(sc: usize, output: usize) -> i32 {
    if mem.load_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT) != 0 {
        return wavefront.render_wavefront(sc, output)
    }
    if mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 1 {
        return volpath.render_volpath(sc, output)
    }
    return path.render_path(sc, output)
}

fn output_retry(kind: i32, use_wavefront: bool) -> bool {
    let output = mem.literal("build/test_tmp/minst-retry.pfm")
    let fallback = mem.literal("build/test_tmp/retry-default.pfm")
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    ffi.lml_fs_remove(fallback)
    // A directory at the PFM path blocks writes even for privileged users.
    ffi.lml_fs_remove(output)
    var valid = ffi.lml_fs_mkdir_p(output, 493) == 1 &&
    parser.parse_scene_file(mem.literal("tests/data/integrator-retry.pbrt"), sc) != 0
    if valid {
        mem.store_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND, kind)
        mem.store_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT, use_wavefront as i32)
        valid = scene.scene_finalize(sc) != 0 && render_to(sc, output) == 0 && ffi.lml_fs_remove(output) == 1
    }
    if valid {
        let pixels = mem.load_usize(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_PIXELS)
        valid = pixels != 0 && codec.read_f64x4(pixels).w > 0.0
        if valid {
            // Clear the lit pixel so a stale film cannot pass the retry.
            codec.write_f64x4(pixels, rec.zero_f64x4())
            valid = render_to(sc, output) == 1 && ffi.lml_fs_exists(fallback) == 0 && retry_pixels(output)
        }
    }
    scene.scene_free(sc)
    ffi.lml_fs_remove(output)
    ffi.lml_fs_remove(fallback)
    return valid
}

// At 555 nm CIE Y is 1. Two zero densities remove half the unit
// spectrum even when the discarded samples have nonzero radiance.
fn sensor_xyz() -> bool {
    var wl = rec.zero_sampled_wavelengths().lambda
    wl.x = 555.0
    wl.y = 555.0
    wl.z = 555.0
    wl.w = 555.0
    var pdf = rec.zero_sampled_wavelengths().density
    pdf.x = 1.0
    pdf.z = 1.0
    var radiance = pdf
    radiance.y = 10.0
    radiance.w = 20.0
    let value = spectrum.swl_to_xyz_unscaled(radiance, rec.SampledWavelengths { lambda: wl, density: pdf })
    return value.x > 0.256025 && value.x < 0.256026 && value.y == 0.5 && value.z > 0.0028749 && value.z < 0.0028751
}

fn rgb_close(value: rec.Vec3f, reference: rec.Vec3f) -> bool {
    let dx = value.x - reference.x
    let dy = value.y - reference.y
    let dz = value.z - reference.z
    return dx > -0.00005 && dx < 0.00005 && dy > -0.00005 && dy < 0.00005 && dz > -0.00005 && dz < 0.00005
}

// Reference values use 1 nm CIE quadrature from 360 to 830 nm, with
// the sRGB matrix derived from the D65 white point and sRGB primaries.
fn blackbody_rgb() -> bool {
    rgb2spec_init.colorspace_init_builtins()
    let raw = spectrum.spectrum_blackbody_to_rgb_unnorm(3000.0)
    let normalized = spectrum.spectrum_blackbody_to_rgb(3000.0)
    let dark = spectrum.spectrum_blackbody_to_rgb(0.0)
    return rgb_close(raw, lin.vec3_make(0.73662109, 0.35123688, 0.11321507)) && rgb_close(normalized, lin.vec3_make(1.77064419, 0.84428149, 0.27213939)) && dark.x == 0.0 && dark.y == 0.0 && dark.z == 0.0
}

fn equal_energy_rgb() -> bool {
    rgb2spec_init.colorspace_init_builtins()
    let pairs = mem.stack(32, 16) // Two wavelength-value pairs in either precision.
    codec.write_vec2f(pairs, rec.Vec2f { x: 360.0, y: 1.0 })
    codec.write_vec2f(pairs + layout.VEC2F_SIZE, rec.Vec2f { x: 830.0, y: 1.0 })
    let value = spectrum.spectrum_pairs_to_rgb_unnorm(pairs, 4)
    return rgb_close(value, lin.vec3_make(1.20487532, 0.9482379, 0.90919839))
}

pub fn run() {
    ffi.lml_test_record(mem.literal("math/sensor_xyz"), sensor_xyz() as i32)
    ffi.lml_test_record(mem.literal("math/blackbody_rgb"), blackbody_rgb() as i32)
    ffi.lml_test_record(mem.literal("math/equal_energy_rgb"), equal_energy_rgb() as i32)
    ffi.lml_test_record(mem.literal("film/aux_gbuffer"), aux_output(true, false) as i32)
    ffi.lml_test_record(mem.literal("film/aux_spectral"), aux_output(false, false) as i32)
    ffi.lml_test_record(mem.literal("film/aux_gbuffer_parallel"), aux_output(true, true) as i32)
    ffi.lml_test_record(mem.literal("film/aux_spectral_parallel"), aux_output(false, true) as i32)
    ffi.lml_parallel_init(1)
    ffi.lml_test_record(mem.literal("integrators/path_output_retry"), output_retry(0, false) as i32)
    ffi.lml_test_record(mem.literal("integrators/volpath_output_retry"), output_retry(1, false) as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_output_retry"), output_retry(0, true) as i32)
    ffi.lml_parallel_cleanup()
    ffi.lml_test_record(mem.literal("media/rgb_grid"), rgb_grid() as i32)
    ffi.lml_test_record(mem.literal("core/binary_bvh"), binary_bvh() as i32)
}
