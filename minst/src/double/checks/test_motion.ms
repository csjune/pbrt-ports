use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use integrators.bdpt
use numeric.animated
use numeric.linalg_shims as mat
use numeric.spectrum
use render.gbuffer
use render.film_camera as camera
use scene.parser
use scene.scene
use std.native as mem
use tables.rgb2spec_init

fn near(a: f64, b: f64) -> bool {
    return ffi.fabs_f64(a - b) <= 2e-13
}

fn close3(a: rec.Vec3f, b: rec.Vec3f) -> bool {
    return near(a.x, b.x) && near(a.y, b.y) && near(a.z, b.z)
}

fn center(xf: usize) -> rec.Vec3f {
    return mat.mat4_apply_point(xf, rec.zero_vec3f())
}

fn same_transform(a: usize, b: usize) -> bool {
    return !animated.differs(a, b) && !animated.differs(a + layout.TRANSFORM_INVERSE, b + layout.TRANSFORM_INVERSE)
}

fn clamp_and_stationary() -> bool {
    let a = mem.stack(layout.TRANSFORM_SIZE, 16)
    let b = mem.stack(layout.TRANSFORM_SIZE, 16)
    let x = mem.stack(layout.TRANSFORM_SIZE, 16)
    let anim = mem.stack(animated.SIZE, 16)
    mat.xform_translate(mat.vec3_make(-1.0, 3.0, 7.0), a)
    mat.xform_translate(mat.vec3_make(3.0, -1.0, 9.0), b)
    if !animated.init(anim, a, b, 2.0, 6.0) {
        return false
    }
    animated.interpolate(anim, -1.0, x)
    if !same_transform(x, a) {
        return false
    }
    animated.interpolate(anim, 2.0, x)
    if !same_transform(x, a) {
        return false
    }
    animated.interpolate(anim, 3.0, x)
    if !close3(center(x), mat.vec3_make(0.0, 2.0, 7.5)) {
        return false
    }
    animated.interpolate(anim, 6.0, x)
    if !same_transform(x, b) {
        return false
    }
    animated.interpolate(anim, 8.0, x)
    if !same_transform(x, b) || !animated.init(anim, a, a, 2.0, 6.0) {
        return false
    }
    animated.interpolate(anim, 4.0, x)
    if !same_transform(x, a) || !animated.init(anim, a, b, 2.0, 2.0) {
        return false
    }
    // Equal transform times form a step, independently of shutter validity.
    animated.interpolate(anim, 2.0, x)
    if !same_transform(x, a) {
        return false
    }
    animated.interpolate(anim, 3.0, x)
    return same_transform(x, b)
}

fn shortest_rotation() -> bool {
    let a = mem.stack(layout.TRANSFORM_SIZE, 16)
    let b = mem.stack(layout.TRANSFORM_SIZE, 16)
    let x = mem.stack(layout.TRANSFORM_SIZE, 16)
    let anim = mem.stack(animated.SIZE, 16)
    let axis = mat.vec3_make(0.0, 1.0, 0.0)
    let z = mat.vec3_make(0.0, 0.0, 1.0)
    mat.xform_rotate_deg(170.0, axis, a)
    mat.xform_rotate_deg(-170.0, axis, b)
    if !animated.init(anim, a, b, -1.0, 1.0) {
        return false
    }
    animated.interpolate(anim, 0.0, x)
    if !close3(mat.mat4_apply_vec(x, z), mat.vec3_make(0.0, 0.0, -1.0)) {
        return false
    }
    // An exact half turn about Y exercises the largest-diagonal branch.
    mat.xform_identity(a)
    mat.xform_scale(-1.0, 1.0, -1.0, b)
    if !animated.init(anim, a, b, 0.0, 1.0) {
        return false
    }
    animated.interpolate(anim, 0.5, x)
    let rotated = mat.mat4_apply_vec(x, z)
    let original = mat.mat4_apply_vec(x + layout.TRANSFORM_INVERSE, rotated)
    return close3(rotated, mat.vec3_make(1.0, 0.0, 0.0)) && close3(original, z)
}

// These two rotations differ by a half turn about an oblique axis.
// v4 changes the frame at the midpoint and decomposes the endpoints
// again. Rounding during either decomposition can reverse the arc.
fn half_turn_regression() -> bool {
    let a = mem.stack(layout.TRANSFORM_SIZE, 16)
    let b = mem.stack(layout.TRANSFORM_SIZE, 16)
    let world = mem.stack(animated.SIZE, 16)
    let render = mem.stack(animated.SIZE, 16)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 16)
    mat.xform_identity(a)
    mat.xform_identity(b)
    codec.write_f64x4(a, rec.F64x4 { x: 0.55605323577858323, y: 0.83103027116364425, z: 0.013909974473283571, w: 0.0 })
    codec.write_f64x4(a + 32, rec.F64x4 { x: 0.80143099670984486, y: -0.54053284888244746, z: 0.2559933530224765, w: 0.0 })
    codec.write_f64x4(a + 64, rec.F64x4 { x: 0.2202570237082852, y: -0.13119804757962505, z: -0.96657845818043286, w: 0.0 })
    codec.write_f64x4(b, rec.F64x4 { x: -0.70933827363884538, y: -0.43993119356459209, z: -0.5507265732465576, w: 0.0 })
    codec.write_f64x4(b + 32, rec.F64x4 { x: -0.49021320961615145, y: -0.25352370852090061, z: 0.83391650561410569, w: 0.0 })
    codec.write_f64x4(b + 64, rec.F64x4 { x: -0.50648812687850209, y: 0.86150233554334765, z: -0.035826012678829844, w: 0.0 })
    if mat.mat4_invert(a, a + layout.TRANSFORM_INVERSE) == 0 || mat.mat4_invert(b, b + layout.TRANSFORM_INVERSE) == 0 {
        return false
    }
    if !animated.init(world, a, b, 0.0, 1.0) || !animated.camera_frame(world, animated.CAMERA, render, xf) {
        return false
    }
    let z = mat.vec3_make(0.0, 0.0, 1.0)
    animated.interpolate(render, 0.125, xf)
    if !close3(mat.mat4_apply_vec(xf, z), mat.vec3_make(-0.42076297807649088, -0.48670405928093585, 0.76555710104450114)) {
        return false
    }
    animated.interpolate(render, 0.5, xf)
    return close3(mat.mat4_apply_vec(xf, z), mat.vec3_make(0.0, 0.0, 1.0))
}

fn shear_and_scale() -> bool {
    let a = mem.stack(layout.TRANSFORM_SIZE, 16)
    let b = mem.stack(layout.TRANSFORM_SIZE, 16)
    let x = mem.stack(layout.TRANSFORM_SIZE, 16)
    let anim = mem.stack(animated.SIZE, 16)
    mat.xform_identity(a)
    // Symmetric positive definite scale/shear has identity polar rotation.
    mat.xform_scale(1.5, 2.0, 0.5, b)
    mem.store_f64(b + 8, 0.25)
    mem.store_f64(b + 32, 0.25)
    mem.store_f64(b + 3 * 8, 8.0)
    if mat.mat4_invert(b, b + layout.TRANSFORM_INVERSE) == 0 || !animated.init(anim, a, b, 1.0, 5.0) {
        return false
    }
    animated.interpolate(anim, 2.0, x)
    let p = mat.vec3_make(2.0, 1.0, -1.0)
    let mapped = mat.mat4_apply_point(x, p)
    let restored = mat.mat4_apply_inverse_point(x + layout.TRANSFORM_INVERSE, mapped)
    let expected = mat.vec3_make(4.3125, 1.375, -0.875)
    if mat.vec3_len(mat.vec3_sub(mapped, expected)) > 2e-8 || mat.vec3_len(mat.vec3_sub(restored, p)) > 2e-8 {
        return false
    }
    // A singular linear component cannot be decomposed at an endpoint.
    mem.store_f64(b + 10 * 8, 0.0)
    return !animated.init(anim, a, b, 0.0, 1.0)
}

fn render_frames() -> bool {
    let a = mem.stack(layout.TRANSFORM_SIZE, 16)
    let b = mem.stack(layout.TRANSFORM_SIZE, 16)
    let world = mem.stack(animated.SIZE, 16)
    let render = mem.stack(animated.SIZE, 16)
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let result = mem.stack(layout.TRANSFORM_SIZE, 16)
    mat.xform_identity(a)
    mat.xform_rotate_deg(90.0, mat.vec3_make(0.0, 1.0, 0.0), b)
    mem.store_f64(b + 3 * 8, 4.0)
    if mat.mat4_invert(b, b + layout.TRANSFORM_INVERSE) == 0 || !animated.init(world, a, b, 2.0, 6.0) {
        return false
    }
    let z = mat.vec3_make(0.0, 0.0, 1.0)
    let diagonal = mat.vec3_make(0.7071067811865476, 0.0, 0.7071067811865476)
    var mode: i32 = 0
    while mode <= 2 {
        if !animated.camera_frame(world, mode, render, frame) {
            return false
        }
        animated.interpolate(render, 4.0, result)
        let x: f64 = if mode == parser.RENDER_WORLD { 2.0 } else { 0.0 }
        let expected = if mode == parser.RENDER_CAMERA { z } else { diagonal }
        if !close3(center(result), mat.vec3_make(x, 0.0, 0.0)) || !close3(mat.mat4_apply_vec(result, z), expected) {
            return false
        }
        let origin = mat.mat4_apply_point(frame, center(result))
        if !close3(origin, mat.vec3_make(2.0, 0.0, 0.0)) {
            return false
        }
        mode = mode + 1
    }
    return true
}

fn read_scene(sc: usize, source: usize) -> bool {
    let path = mem.literal("build/test_tmp/camera_motion.pbrt")
    if scene_files.write_text(path, source) == 0 {
        return false
    }
    let valid = parser.parse_scene_file(path, sc) != 0
    ffi.lml_fs_remove(path)
    return valid
}

fn motion_scene(sc: usize) -> bool {
    // TransformTimes, MediumInterface and CoordinateSystem are all
    // deliberately changed after the camera has seen their original values.
    return read_scene(sc, mem.literal("Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 24\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [0.1 0.1 0.1]\nMediumInterface \"fog\" \"fog\"\nTransformTimes 2 6\nActiveTransform EndTime\nTranslate -4 0 0\nActiveTransform All\nCoordinateSystem \"scan\"\nIdentity\nCoordSysTransform \"scan\"\nCamera \"perspective\" \"float fov\" 45 \"float shutteropen\" 1 \"float shutterclose\" 7\nMediumInterface \"\" \"\"\nIdentity\nCoordinateSystem \"scan\"\nTransformTimes 20 30\nWorldBegin\nLightSource \"infinite\"\n"))
}

fn camera_attributes() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let view = mem.stack(64, 16)
    let ndc = mem.stack(64, 16)
    scene.scene_init(sc)
    var valid = motion_scene(sc)
    if valid {
        // Shutter open is one quarter into the movement, so world x=1
        // maps to camera x=0, independent of the midpoint render frame.
        let cam = sc + layout.PBRT_SCENE_CAMERA
        mem.store_f64(cam + layout.PBRT_CAMERA_SHUTTER_OPEN, 3.0)
        mem.store_i32(cam + layout.PBRT_CAMERA_KIND, 1)
        valid = animated.camera_metadata(cam, view, ndc)
        valid = valid && mem.load_f32(view) == 1.0 && mem.load_f32(view + 12) == -1.0
        valid = valid && mem.load_f32(ndc) == 0.5 && mem.load_f32(ndc + 12) == 0.0
        valid = valid && mem.load_f32(ndc + 28) == 0.5 && mem.load_f32(ndc + 60) == 1.0
        // Spherical cameras have only worldToCamera.
        mem.store_i32(cam + layout.PBRT_CAMERA_KIND, 2)
        mem.store_f32(ndc, 9.0)
        valid = valid && !animated.camera_metadata(cam, view, ndc)
        valid = valid && mem.load_f32(ndc) == 9.0 && mem.load_f32(view + 12) == -1.0
    }
    scene.scene_free(sc)
    return valid
}

fn camera_declaration() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = motion_scene(sc)
    if valid {
        let cam = sc + layout.PBRT_SCENE_CAMERA
        let pf = rec.Vec2f { x: 16.0, y: 12.0 }
        let lens = rec.Vec2f { x: 0.5, y: 0.5 }
        let a = camera.camera_generate_ray(cam, pf, lens, 0.0)
        let b = camera.camera_generate_ray(cam, pf, lens, 0.5)
        let c = camera.camera_generate_ray(cam, pf, lens, 0.75)
        let d = camera.camera_generate_ray(cam, pf, lens, 1.0)
        valid = animated.moving(cam) && a.time == 1.0 && b.time == 4.0 && c.time == 5.5 && d.time == 7.0
        valid = valid && near(a.origin.x, -2.0) && near(b.origin.x, 0.0) && near(c.origin.x, 1.5) && near(d.origin.x, 2.0)
        valid = valid && a.medium == 0 && b.medium == 0 && c.medium == 0 && d.medium == 0
        valid = valid && near(center(animated.world_frame(cam)).x, 2.0)
        let motion = mem.load_usize(cam + layout.PBRT_CAMERA_MOTION)
        let film = sc + layout.PBRT_SCENE_FILM
        camera.film_free(film)
        valid = valid && scene.scene_finalize(sc) != 0
        valid = valid && mem.load_usize(cam + layout.PBRT_CAMERA_MOTION) == motion
        let resized = camera.camera_generate_ray(cam, pf, lens, 0.75)
        valid = valid && resized.time == c.time && close3(resized.origin, c.origin)
    }
    scene.scene_free(sc)
    return valid
}

fn named_camera() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    // The second Camera sees the inverse of the first one's two endpoints.
    let src = mem.literal("Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nActiveTransform EndTime\nTranslate -4 0 0\nActiveTransform All\nCamera \"perspective\"\nIdentity\nCoordSysTransform \"camera\"\nCamera \"perspective\"\nWorldBegin\n")
    var valid = read_scene(sc, src)
    if valid {
        let cam = sc + layout.PBRT_SCENE_CAMERA
        let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
        let end = animated.transform_at(cam, 1.0, frame)
        valid = animated.moving(cam) && near(center(end).x, -2.0)
    }
    scene.scene_free(sc)
    scene.scene_init(sc)
    let still = mem.literal("Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nActiveTransform EndTime\nTranslate 2 0 0\nActiveTransform All\nCamera \"perspective\"\nIdentity\nCamera \"perspective\"\nWorldBegin\n")
    valid = valid && read_scene(sc, still) && !animated.moving(sc + layout.PBRT_SCENE_CAMERA)
    scene.scene_free(sc)
    return valid
}

fn shutter_validity() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let closed = read_scene(sc, mem.literal("Camera \"perspective\" \"float shutteropen\" 1 \"float shutterclose\" 1\nWorldBegin\n"))
    scene.scene_free(sc)
    scene.scene_init(sc)
    let reversed = read_scene(sc, mem.literal("ActiveTransform EndTime\nTranslate 2 0 0\nCamera \"perspective\" \"float shutteropen\" 3 \"float shutterclose\" 1\nWorldBegin\n"))
    scene.scene_free(sc)
    scene.scene_init(sc)
    let replaced = read_scene(sc, mem.literal("Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nCamera \"perspective\" \"float shutteropen\" 3\nCamera \"perspective\"\nWorldBegin\n"))
    scene.scene_free(sc)
    return !closed && !reversed && replaced
}

fn no_pixel_jitter() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let sampler = mem.stack(layout.PBRT_SAMPLER_SIZE, 16)
    scene.scene_init(sc)
    var valid = motion_scene(sc)
    if valid {
        let filter = sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_PIXEL_FILTER
        camera.sampler_init(sampler, 0, 16, 71)
        camera.sampler_set_resolution(sampler, 32, 24)
        camera.sampler_start_pixel(sampler, 1, 2, 5, 0)
        scene.scene_camera_sample(sc, sampler, filter)
        let dim = mem.load_i32(sampler + layout.PBRT_SAMPLER_DIMENSION)
        let next = camera.sampler_get_1d(sampler)
        mem.store_i32(sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK, 1)
        camera.sampler_start_pixel(sampler, 1, 2, 5, 0)
        let fixed = scene.scene_camera_sample(sc, sampler, filter)
        valid = fixed.offset.x == 0.0 && fixed.offset.y == 0.0 && fixed.weight == 1.0
        valid = valid && fixed.time == 0.5 && fixed.lens.x == 0.5 && fixed.lens.y == 0.5
        valid = valid && mem.load_i32(sampler + layout.PBRT_SAMPLER_DIMENSION) == dim && camera.sampler_get_1d(sampler) == next
    }
    scene.scene_free(sc)
    return valid
}

fn projection(sc: usize, lens_radius: f64) -> bool {
    let cam = sc + layout.PBRT_SCENE_CAMERA
    let film = sc + layout.PBRT_SCENE_FILM
    let raster = mem.stack(layout.VEC2F_SIZE, 8)
    let pp = mem.stack(8, 8)
    let pd = mem.stack(8, 8)
    let sample = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 16)
    let pf = rec.Vec2f { x: 12.5, y: 10.75 }
    let lens = rec.Vec2f { x: 0.625, y: 0.25 }
    mem.store_f64(cam + layout.PBRT_CAMERA_LENS_RADIUS, lens_radius)
    mem.store_f64(cam + layout.PBRT_CAMERA_FOCAL_DISTANCE, 4.0)
    let ray = camera.camera_generate_ray(cam, pf, lens, 0.75)
    let weight = bdpt.bdpt_camera_we(cam, film, ray.time, ray.origin, ray.direction, raster)
    let xy = codec.read_vec2f(raster)
    if !(weight > 0.0) || ffi.fabs_f64(xy.x - pf.x) > 0.0002 || ffi.fabs_f64(xy.y - pf.y) > 0.0002 {
        return false
    }
    bdpt.bdpt_camera_pdf_we(cam, film, ray.time, ray.origin, ray.direction, pp, pd)
    let density = mem.load_f64(pp) * mem.load_f64(pd)
    if !(density > 0.0) || !near(weight * ray.direction.z / density, 1.0) {
        return false
    }
    let focus = mat.vec3_add(ray.origin, mat.vec3_scale(ray.direction, 4.0 as f64 / ray.direction.z))
    if bdpt.bdpt_camera_sample_wi(cam, film, ray.time, focus, lens, sample) == 0 {
        return false
    }
    let pixel = codec.read_vec2f(sample + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
    let point = codec.read_vec3f(sample + layout.BDPT_CAMERA_WI_SAMPLE_LENS)
    if ffi.fabs_f64(pixel.x - pf.x) > 0.0002 || ffi.fabs_f64(pixel.y - pf.y) > 0.0002 || !close3(point, ray.origin) {
        return false
    }
    // The same ray does not project onto the film at the opening time.
    let wrong = bdpt.bdpt_camera_we(cam, film, 1.0, ray.origin, ray.direction, raster)
    bdpt.bdpt_camera_pdf_we(cam, film, 1.0, ray.origin, ray.direction, pp, pd)
    return wrong == 0.0 && mem.load_f64(pp) == 0.0 && mem.load_f64(pd) == 0.0
}

fn projection_samples() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let valid = motion_scene(sc) && projection(sc, 0.0) && projection(sc, 0.125)
    scene.scene_free(sc)
    return valid
}

fn differential_and_vertices() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = motion_scene(sc)
    if valid {
        let cam = sc + layout.PBRT_SCENE_CAMERA
        let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
        let pf = rec.Vec2f { x: 16.0, y: 12.0 }
        let lens = rec.Vec2f { x: 0.5, y: 0.5 }
        let ray = camera.camera_generate_ray(cam, pf, lens, 0.75)
        camera.camera_ray_diffs(cam, pf, lens, 0.75, 1.0, ray.origin, ray.direction, diff)
        let aux = codec.read_pbrt_ray_diff(diff)
        let expected = mat.vec3_make(1.5, 0.0, 0.0)
        valid = close3(aux.rx_origin, expected) && close3(aux.ry_origin, expected)
        valid = valid && aux.rx_direction.x > ray.direction.x && aux.ry_direction.y < ray.direction.y
        let path = mem.stack(layout.BDPT_VERTEX_SIZE, 32)
        let packet = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 32)
        codec.write_sampled_wavelengths(packet, rec.zero_sampled_wavelengths())
        let count = bdpt.bdpt_gen_camera_subpath(sc, ray, packet, 0, mem.function(camera.sampler_get_1d), mem.function(camera.sampler_get_2d), 1, path, 0, 1.0, diff)
        valid = valid && count == 1 && mem.load_f64(path + layout.BDPT_VERTEX_TIME) == ray.time
        valid = valid && codec.read_bdptvertex(path).time == ray.time
    }
    scene.scene_free(sc)
    return valid
}

fn projection_window(src: usize, kind: i32, x: f64, y: f64) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = read_scene(sc, src)
    if valid {
        let cam = codec.read_pbrt_camera(sc + layout.PBRT_SCENE_CAMERA)
        valid = cam.kind == kind && cam.has_screen_window == 1
        valid = valid && cam.screen_x0 == -x && cam.screen_x1 == x && cam.screen_y0 == -y && cam.screen_y1 == y
    }
    scene.scene_free(sc)
    return valid
}

fn camera_windows() -> bool {
    let vertical = mem.literal("Film \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 8\nCamera \"perspective\" \"float frameaspectratio\" 0.5\nWorldBegin\n")
    let wide = mem.literal("Film \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 8\nCamera \"orthographic\" \"float frameaspectratio\" 2\nWorldBegin\n")
    let explicit = mem.literal("Film \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 8\nCamera \"perspective\" \"float screenwindow\" [-3 3 -4 4] \"float frameaspectratio\" 2\nWorldBegin\n")
    let truncated = mem.literal("Film \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 8\nCamera \"orthographic\" \"float frameaspectratio\" 0.5 \"float screenwindow\" [-3 3 -4]\nWorldBegin\n")
    let extra = mem.literal("Film \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 8\nCamera \"perspective\" \"float frameaspectratio\" 2 \"float screenwindow\" [-3 3 -4 4 0]\nWorldBegin\n")
    return projection_window(vertical, 0, 1.0, 2.0) && projection_window(wide, 1, 2.0, 1.0) && projection_window(explicit, 0, 3.0, 4.0) && projection_window(truncated, 1, 1.0, 2.0) && projection_window(extra, 0, 2.0, 1.0)
}

fn camera_rejected(src: usize) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let rejected = !read_scene(sc, src)
    scene.scene_free(sc)
    return rejected
}

fn camera_validation() -> bool {
    let unknown = mem.literal("Camera \"missing\"\nWorldBegin\n")
    let mapping = mem.literal("Camera \"spherical\" \"string mapping\" \"unknown\"\nWorldBegin\n")
    let multiple = mem.literal("Camera \"perspective\" \"float frameaspectratio\" [1 2]\nWorldBegin\n")
    let zero = mem.literal("Camera \"orthographic\" \"float frameaspectratio\" 0\nWorldBegin\n")
    // A later declaration replaces even an invalid type, projection or
    // lens. A valid explicit window overrides an unusable aspect ratio.
    let replaced = mem.literal("Film \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 8\nCamera \"missing\"\nCamera \"spherical\" \"string mapping\" \"unknown\"\nCamera \"realistic\" \"string lensfile\" \"absent.dat\"\nCamera \"perspective\" \"float frameaspectratio\" 0 \"float screenwindow\" [-2 2 -3 3]\nWorldBegin\n")
    return camera_rejected(unknown) && camera_rejected(mapping) && camera_rejected(multiple) && camera_rejected(zero) && projection_window(replaced, 0, 2.0, 3.0)
}

// The parser must retain failed constructors through concatenation and
// named transforms, but a later Camera can replace both motion and errors.
fn camera_transforms() -> bool {
    if !camera_rejected(mem.literal("ActiveTransform EndTime Transform [1 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("Scale 1 0 1\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("Transform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1]\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("Transform [0 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("ActiveTransform StartTime Scale 0 1 1 ActiveTransform All\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("ActiveTransform EndTime Scale 0 1 1 ActiveTransform All\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("Rotate 17 1 2 3 Scale 0 1 1 Rotate 43 2 3 4\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("ConcatTransform [1 0 0 0  0 0 0 0  0 0 1 0  0 0 0 1] CoordinateSystem \"bad\" Identity CoordSysTransform \"bad\"\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("Rotate 32 0 0 0\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("LookAt 2 3 4 2 3 4 0 1 0\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("LookAt 0 0 0 0 0 1 0 0 0\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("LookAt 0 0 0 0 0 1 0 0 -2\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("LookAt 0 0 0 1 2 3 3 6 9\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("LookAt 0 0 0 1 2 3 -7 -14 -21\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    // Keep near-parallel and differently scaled inputs with a real cross product.
    if camera_rejected(mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nLookAt 0 0 0 1 2 3 1 2 3.0000002384185791015625\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if camera_rejected(mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nLookAt 0 0 0 1e-150 0 0 1e-150 1e-176 0\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if camera_rejected(mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nLookAt 0 0 0 1e150 0 0 1e150 1e149 0\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1 Scale 1e32 1 1\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    if !camera_rejected(mem.literal("Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1 Scale 1e-32 1 1\nCamera \"perspective\"\nWorldBegin\n")) {
        return false
    }
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let replaced = read_scene(sc, mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nActiveTransform EndTime Translate 1 0 0 ActiveTransform All\nCamera \"perspective\"\nIdentity\nActiveTransform StartTime Transform [1 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0] ActiveTransform All\nCamera \"realistic\"\nIdentity\nCamera \"perspective\"\nWorldBegin\nScale 1 0 1\n"))
    let identity = mem.stack(layout.TRANSFORM_SIZE, 16)
    mat.xform_identity(identity)
    let cam = sc + layout.PBRT_SCENE_CAMERA
    let scratch = mem.stack(layout.TRANSFORM_SIZE, 16)
    let stationary = replaced && !animated.moving(cam) && same_transform(animated.transform_at(cam, 0.0, scratch), identity)
    scene.scene_free(sc)
    let static_only = mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nTransform [1 0 0 1  0 1 0 0  0 0 1 0  1 0 0 0]\nCamera \"perspective\"\nWorldBegin\n")
    let projective = mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nTransform [1 0 0 0.5  0 1 0 0  0 0 1 0  0 0 0 1]\nCamera \"perspective\"\nWorldBegin\n")
    let extreme = mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nScale 1e-30 1e30 -1\nCamera \"perspective\"\nWorldBegin\n")
    return stationary && !camera_rejected(static_only) && !camera_rejected(projective) && !camera_rejected(extreme)
}

fn lens_file_validation() -> bool {
    let missing = mem.literal("Camera \"realistic\"\nWorldBegin\n")
    let empty = mem.literal("Camera \"realistic\" \"string lensfile\" \"\"\nWorldBegin\n")
    let src = mem.literal("Camera \"realistic\" \"string lensfile\" \"invalid_lens.dat\"\nWorldBegin\n")
    let path = mem.literal("build/test_tmp/invalid_lens.dat")
    ffi.lml_fs_remove(path)
    if !camera_rejected(missing) || !camera_rejected(empty) || !camera_rejected(src) {
        return false
    }
    // A truncated final group must not silently produce a partial lens.
    if scene_files.write_text(path, mem.literal("50 5 1.5 30\n0 2 1.0\n")) == 0 {
        return false
    }
    let rejected = camera_rejected(src)
    ffi.lml_fs_remove(path)
    return rejected
}

fn explicit_window_resize() -> bool {
    // Coinciding with the original film aspect does not make the requested
    // projection implicit. Rebuilding the film must preserve its extent.
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let src = mem.literal("Film \"rgb\" \"integer xresolution\" 24 \"integer yresolution\" 16\nCamera \"perspective\" \"float screenwindow\" [-1.5 1.5 -1 1]\nWorldBegin\nLightSource \"infinite\"\n")
    var valid = read_scene(sc, src)
    if valid {
        let film = sc + layout.PBRT_SCENE_FILM
        camera.film_free(film)
        mem.store_i32(film + layout.PBRT_FILM_WIDTH, 16)
        valid = scene.scene_finalize(sc) != 0
        let cam = codec.read_pbrt_camera(sc + layout.PBRT_SCENE_CAMERA)
        valid = valid && cam.has_screen_window == 1 && cam.screen_x0 == -1.5 && cam.screen_x1 == 1.5
    }
    scene.scene_free(sc)
    return valid
}

fn camera_vertex(sc: usize, ray: rec.Ray, cos_theta: f64) -> bool {
    let film = sc + layout.PBRT_SCENE_FILM
    let cam = sc + layout.PBRT_SCENE_CAMERA
    let pp = mem.stack(8, 8)
    let pd = mem.stack(8, 8)
    let path = mem.stack(layout.BDPT_VERTEX_SIZE, 32)
    let we = bdpt.bdpt_camera_we(cam, film, ray.time, ray.origin, ray.direction, 0)
    bdpt.bdpt_camera_pdf_we(cam, film, ray.time, ray.origin, ray.direction, pp, pd)
    if cos_theta > 0.0 {
        // The optical axis still projects to the film center after scaling.
        // Check the complete pinhole importance and directional density.
        let th = mem.load_f64(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
        let area = 4.0 * (32.0 / 24.0) * th * th
        let c3 = cos_theta * cos_theta * cos_theta
        if !near(we * area * c3 * cos_theta, 1.0) || mem.load_f64(pp) != 1.0 || !near(mem.load_f64(pd) * area * c3, 1.0) {
            return false
        }
    } else if we != 0.0 || mem.load_f64(pp) != 0.0 || mem.load_f64(pd) != 0.0 {
        return false
    }
    // A perspective camera endpoint remains non-delta, even if the
    // reverse strategy has no support for this particular ray.
    let packet = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 32)
    codec.write_sampled_wavelengths(packet, rec.zero_sampled_wavelengths())
    let count = bdpt.bdpt_gen_camera_subpath(sc, ray, packet, 0, mem.function(camera.sampler_get_1d), mem.function(camera.sampler_get_2d), 1, path, 0, 1.0, 0)
    return count == 1 && mem.load_i32(path + layout.BDPT_VERTEX_DELTA) == 0
}

fn perspective_support(sc: usize, time: f64, z: f64) -> bool {
    let cam = sc + layout.PBRT_SCENE_CAMERA
    let pf = rec.Vec2f { x: 16.0, y: 12.0 }
    let lens = rec.Vec2f { x: 0.5, y: 0.5 }
    let ray = camera.camera_generate_ray(cam, pf, lens, time)
    let reverse = rec.Ray { origin: ray.origin, direction: mat.vec3_neg(ray.direction), time: ray.time, medium: ray.medium }
    return near(ray.direction.z, z) && camera_vertex(sc, ray, z * z) && camera_vertex(sc, reverse, 0.0)
}

fn scaled_camera_importance() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let motion = mem.literal("Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 24\nActiveTransform EndTime\nScale 1.25 0.75 2\nActiveTransform All\nCamera \"perspective\" \"float fov\" 45\nWorldBegin\n")
    var valid = read_scene(sc, motion)
    // Scale acts on camera-from-world. The inverse endpoint maps
    // (0, 0, 1) to (0, 0, 0.5). The ray and forward axis both carry
    // that scale, so their dot product is 0.25, still inside the raster.
    valid = valid && perspective_support(sc, 0.0, 1.0)
    valid = valid && perspective_support(sc, 0.5, 0.75)
    valid = valid && perspective_support(sc, 1.0, 0.5)
    scene.scene_free(sc)
    scene.scene_init(sc)
    let still = mem.literal("Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 24\nScale 1.25 0.75 2\nCamera \"perspective\" \"float fov\" 45\nWorldBegin\n")
    valid = valid && read_scene(sc, still) && perspective_support(sc, 0.5, 0.5)
    scene.scene_free(sc)
    return valid
}

fn realistic_motion() -> bool {
    // Exercise a real lens stack. A pure camera translation must preserve
    // lens throughput, direction and the lens-relative exit point.
    let file = mem.literal("build/test_tmp/motion_lens.dat")
    if scene_files.write_text(file, mem.literal("50 5 1.5 30\n0 2 1.0 20\n-50 50 1.0 30\n")) == 0 {
        return false
    }
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let source = mem.literal("Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 24\nTransformTimes 2 6\nActiveTransform EndTime\nTranslate -4 0 0\nActiveTransform All\nCamera \"realistic\" \"string lensfile\" \"motion_lens.dat\" \"float aperturediameter\" 10 \"float focusdistance\" 10 \"float shutteropen\" 1 \"float shutterclose\" 7\nWorldBegin\n")
    var valid = read_scene(sc, source)
    ffi.lml_fs_remove(file)
    if valid {
        let cam = sc + layout.PBRT_SCENE_CAMERA
        let pf = rec.Vec2f { x: 16.0, y: 12.0 }
        let lens = rec.Vec2f { x: 0.5, y: 0.5 }
        let weight = mem.stack(8, 8)
        let first = camera.camera_generate_ray_weighted(cam, pf, lens, 0.0, weight)
        let throughput = mem.load_f64(weight)
        let last = camera.camera_generate_ray_weighted(cam, pf, lens, 0.75, weight)
        valid = mem.load_i32(cam + layout.PBRT_CAMERA_KIND) >= 3 && throughput > 0.0 && throughput == mem.load_f64(weight)
        valid = valid && first.time == 1.0 && last.time == 5.5 && first.direction.z > 0.5
        valid = valid && close3(first.direction, last.direction) && near(last.origin.x - first.origin.x, 3.5)
        // v4 RealisticCamera::GenerateRay for this doublet and 35 mm film.
        // An off-axis sample checks another exit pupil interval and refraction.
        valid = valid && ffi.fabs_f64(throughput - 0.0048332946011755747) < 2e-14 && near(first.origin.z, 0.1523201252385421)
        let off_axis = rec.Vec2f { x: 32.0 * 0.675, y: 24.0 * 0.275 }
        let pupil = rec.Vec2f { x: 0.65, y: 0.3 }
        let ray = camera.camera_generate_ray_weighted(cam, off_axis, pupil, 0.0, weight)
        valid = valid && ffi.fabs_f64(mem.load_f64(weight) - 0.0048189689068600782) < 2e-14
        valid = valid && close3(ray.origin, rec.Vec3f { x: -2.0024477979935651, y: 0.00057810426076126584, z: 0.15225682608870156 })
        valid = valid && close3(ray.direction, rec.Vec3f { x: 0.04870675745586657, y: 0.046404743054039375, z: 0.99773455969021341 })
    }
    scene.scene_free(sc)
    return valid
}

fn camera_kinds() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = motion_scene(sc)
    if valid {
        let cam = sc + layout.PBRT_SCENE_CAMERA
        let pf = rec.Vec2f { x: 16.0, y: 12.0 }
        let lens = rec.Vec2f { x: 0.5, y: 0.5 }
        var kind: i32 = 0
        while kind < 3 {
            mem.store_i32(cam + layout.PBRT_CAMERA_KIND, kind)
            let first = camera.camera_generate_ray(cam, pf, lens, 0.0)
            let last = camera.camera_generate_ray(cam, pf, lens, 1.0)
            valid = valid && near(last.origin.x - first.origin.x, 4.0) && close3(first.direction, last.direction)
            valid = valid && first.time == 1.0 && last.time == 7.0 && first.medium == last.medium
            kind = kind + 1
        }
    }
    scene.scene_free(sc)
    return valid
}

fn gbuffer_frames() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    // At the midpoint the camera is at (2,0,0), looking along world +X.
    // The camera frame advances 1 along render +Z by time 5.
    let src = mem.literal("Option \"rendercoordsys\" \"camera\"\nFilm \"gbuffer\" \"integer xresolution\" 16 \"integer yresolution\" 12\nTransformTimes 2 6\nLookAt 0 0 0 1 0 0 0 1 0\nActiveTransform EndTime\nTranslate -4 0 0\nActiveTransform All\nCamera \"perspective\" \"float shutteropen\" 2 \"float shutterclose\" 6\nWorldBegin\nMaterial \"diffuse\"\n")
    var valid = read_scene(sc, src)
    if valid {
        let cam = sc + layout.PBRT_SCENE_CAMERA
        let film = sc + layout.PBRT_SCENE_FILM
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
        let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
        let visible = mem.stack(layout.VISIBLE_SIZE, 16)
        let p = mat.vec3_make(0.25, 0.5, 2.0)
        let z = mat.vec3_make(0.0, 0.0, 1.0)
        let x = mat.vec3_make(1.0, 0.0, 0.0)
        let wavelengths = spectrum.swl_sample_visible(0.5)
        mem.fill(si, 0, layout.SURFACE_INTERACTION_SIZE)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_P, p)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, z)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, z)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_WO, z)
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU, x)
        codec.write_vec3f(diff, mat.vec3_make(0.375, 0.5, 2.0))
        codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RY_ORIGIN, mat.vec3_make(0.25, 0.625, 2.0))
        let geom = visible + layout.VISIBLE_GEOMETRY
        if mats == 0 {
            valid = false
        } else {
            let flags = film + layout.PBRT_FILM_FLAGS
            mem.store_i32(flags, mem.load_i32(flags) & - 513)
            gbuffer.visible_capture(visible, film, cam, 5.0, si, diff, true, mats, 0, 0, rec.zero_texture_diffs(), wavelengths.lambda)
            valid = close3(codec.read_vec3f(geom), mat.vec3_make(0.25, 0.5, 1.0))
            valid = valid && close3(codec.read_vec3f(geom + 5 * 8), z)
            mem.store_i32(flags, mem.load_i32(flags) | 512)
            gbuffer.visible_capture(visible, film, cam, 5.0, si, diff, true, mats, 0, 0, rec.zero_texture_diffs(), wavelengths.lambda)
            valid = valid && close3(codec.read_vec3f(geom), mat.vec3_make(4.0, 0.5, -0.25))
            valid = valid && close3(codec.read_vec3f(geom + 5 * 8), x)
            valid = valid && near(mem.load_f64(geom + 3 * 8), -0.125)
        }
    }
    scene.scene_free(sc)
    return valid
}

pub fn test_motion_all() {
    rgb2spec_init.colorspace_init_builtins()
    ffi.lml_test_record(mem.literal("motion/clamp_and_stationary"), clamp_and_stationary() as i32)
    ffi.lml_test_record(mem.literal("motion/shortest_rotation"), shortest_rotation() as i32)
    ffi.lml_test_record(mem.literal("motion/half_turn_regression"), half_turn_regression() as i32)
    ffi.lml_test_record(mem.literal("motion/gbuffer_frames"), gbuffer_frames() as i32)
    ffi.lml_test_record(mem.literal("motion/shear_and_scale"), shear_and_scale() as i32)
    ffi.lml_test_record(mem.literal("motion/render_frames"), render_frames() as i32)
    ffi.lml_test_record(mem.literal("motion/camera_declaration"), camera_declaration() as i32)
    ffi.lml_test_record(mem.literal("motion/camera_attributes"), camera_attributes() as i32)
    ffi.lml_test_record(mem.literal("motion/named_camera"), named_camera() as i32)
    ffi.lml_test_record(mem.literal("motion/shutter_validity"), shutter_validity() as i32)
    ffi.lml_test_record(mem.literal("motion/no_pixel_jitter"), no_pixel_jitter() as i32)
    ffi.lml_test_record(mem.literal("motion/projection_samples"), projection_samples() as i32)
    ffi.lml_test_record(mem.literal("motion/differential_and_vertices"), differential_and_vertices() as i32)
    ffi.lml_test_record(mem.literal("motion/scaled_camera_importance"), scaled_camera_importance() as i32)
    ffi.lml_test_record(mem.literal("motion/realistic_motion"), realistic_motion() as i32)
    ffi.lml_test_record(mem.literal("motion/camera_windows"), camera_windows() as i32)
    ffi.lml_test_record(mem.literal("motion/camera_validation"), camera_validation() as i32)
    ffi.lml_test_record(mem.literal("motion/camera_transforms"), camera_transforms() as i32)
    ffi.lml_test_record(mem.literal("motion/lens_file_validation"), lens_file_validation() as i32)
    ffi.lml_test_record(mem.literal("motion/explicit_window_resize"), explicit_window_resize() as i32)
    ffi.lml_test_record(mem.literal("motion/camera_kinds"), camera_kinds() as i32)
}
