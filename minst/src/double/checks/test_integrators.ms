use abi.calls as ffi
use abi.codec
use abi.records as rec
use abi.layout
use checks.scene_files
use common.check_bdpt
use formats.image as image_io
use integrators.ao_simple
use integrators.bdpt
use integrators.diffuse
use integrators.mlt
use integrators.path
use integrators.sppm
use integrators.function_eval
use integrators.report
use integrators.simplevol
use integrators.volpath
use integrators.wavefront
use render.film_camera
use render.materials
use scene.parser
use scene.scene
use std.native as mem
use tables.rgb2spec_init
use tables.storage

fn event_intervals() -> bool {
    if simplevol.sample_mode(0.25 as f64, 0.5 as f64, 0.0 as f64) != 0 {
        return false
    }
    if simplevol.sample_mode(0.25 as f64, 0.5 as f64, 0.25 as f64) != 1 {
        return false
    }
    if simplevol.sample_mode(0.25 as f64, 0.5 as f64, 0.75 as f64) != 2 {
        return false
    }
    if simplevol.sample_mode(0.0 as f64, 0.0 as f64, 0.0 as f64) != 2 {
        return false
    }
    // Normalize over-majorant probabilities and protect the upper endpoint.
    return simplevol.sample_mode(0.5 as f64, 0.75 as f64, 0.4 as f64) == 1 && simplevol.sample_mode(0.5 as f64, 0.5 as f64, 1.0 as f64) == 1
}

fn delta_lights() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    mem.fill(sc, 0, layout.PBRT_SCENE_SIZE)
    mem.fill(light, 0, layout.PBRT_LIGHT_SIZE)
    mem.store_usize(sc + layout.PBRT_SCENE_LIGHTS, light)
    mem.store_i32(sc + layout.PBRT_SCENE_N_LIGHTS, 1)
    var kind: i32 = 0
    // Area lights and all infinite variants, including portals, are supported.
    while kind < 9 {
        mem.store_i32(light + layout.PBRT_LIGHT_KIND, kind)
        let supported = (kind >= 3 && kind <= 5) || kind == 8
        if simplevol.supported_lights(sc) != supported {
            return false
        }
        kind = kind + 1
    }
    // An ordinary area light is supported with either sidedness (bit 0).
    // Constant zero alpha (bit 1) makes it a delta-position light in v4.
    mem.store_i32(light + layout.PBRT_LIGHT_KIND, 3)
    var flags: i32 = 1
    while flags <= 3 {
        mem.store_i32(light + layout.PBRT_LIGHT_FLAGS, flags)
        if simplevol.supported_lights(sc) != (flags == 1) {
            return false
        }
        flags = flags + 1
    }
    return true
}

fn read_scene(sc: usize, text: usize) -> bool {
    let file = mem.literal("build/test_tmp/integrator.pbrt")
    if scene_files.write_text(file, text) == 0 {
        return false
    }
    let valid = parser.parse_scene_file(file, sc) != 0
    ffi.lml_fs_remove(file)
    return valid
}

fn verify_volume(sc: usize, text: usize, expected: f64) -> bool {
    if !read_scene(sc, text) {
        return false
    }
    if mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) != 3 {
        return false
    }
    if scene.scene_finalize(sc) == 0 {
        return false
    }
    if !volpath.render_volpath_film(sc) {
        return false
    }
    return mean_match(sc, expected)
}

fn mean_match(sc: usize, expected: f64) -> bool {
    let image = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0 as f64, image) == 0 {
        return false
    }
    let sum = reference_sum(image)
    ffi.lml_img_free(image)
    return ffi.fabs_f64(sum / 144.0 - expected) < 0.000006
}

fn reference_sum(image: usize) -> f64 {
    var sum: f64 = 0.0
    var y: i32 = 0
    while y < 6 {
        var x: i32 = 0
        while x < 8 {
            var c: i32 = 0
            while c < 3 {
                sum = sum + ffi.lml_img_get_channel(image, x, y, c, 3) as f64
                c = c + 1
            }
            x = x + 1
        }
        y = y + 1
    }
    return sum
}

fn volume(text: usize, expected: f64) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let valid = verify_volume(sc, text, expected)
    scene.scene_free(sc)
    return valid
}

// Reference means from v4, seed 0 unless specified, one thread and full-precision PFM output.
fn check_volume() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\nMaterial \"interface\"\nMediumInterface \"f\" \"\"\nTranslate -0.1 0.2 2\nShape \"sphere\" \"float radius\" .9\n")
    return volume(text, 0.4661116347415373)
}

fn check_depth() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 0\nMakeNamedMedium \"f\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\nMaterial \"interface\"\nMediumInterface \"f\" \"\"\nTranslate -0.1 0.2 2\nShape \"sphere\" \"float radius\" .9\n")
    return volume(text, 0.3407744773616691)
}

fn check_emission() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3 \"rgb Le\" [.25 .6 .9]\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.4927449041473058)
}

fn check_absorbed() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [0 0 0] \"float g\" .3\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.0)
}

fn check_grid() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"uniformgrid\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3 \"point3 p0\" [-1 -1 1] \"point3 p1\" [1 1 3] \"integer nx\" 2 \"integer ny\" 2 \"integer nz\" 2 \"float density\" [0 .2 .5 .8 .2 .1 1 .8]\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.516082298998501)
}

fn check_area() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nAreaLightSource \"diffuse\"\nMaterial \"diffuse\" \"rgb reflectance\" [0 0 0]\nTranslate 0 0 3\nShape \"sphere\" \"float radius\" 1\n")
    return volume(text, 0.8341509236860374)
}

fn check_cloud() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"cloud\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3 \"point3 p0\" [-1 -1 1] \"point3 p1\" [1 1 3]\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.4246890883231471)
}

fn report_digits() -> bool {
    let buf = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(buf)
    var valid = report.append(buf, mem.f64_from_bits(1))
    if valid {
        valid = ffi.lml_str_eq(mem.load_usize(buf), mem.literal("5e-324")) != 0
    }
    ffi.lml_buf_free(buf)
    ffi.lml_buf_init(buf)
    if valid {
        valid = report.append(buf, 0.000001 as f64)
    }
    if valid {
        valid = ffi.lml_str_eq(mem.load_usize(buf), mem.literal("0.000001")) != 0
    }
    ffi.lml_buf_free(buf)
    return valid
}

fn bytes_equal(data: usize, count: i64, expected: usize) -> bool {
    if count != ffi.lml_str_len(expected) as i64 {
        return false
    }
    var i: usize = 0
    while i < count as usize {
        if mem.load_u8(data + i) != mem.load_u8(expected + i) {
            return false
        }
        i = i + 1
    }
    return true
}

// A libm difference in exp() can move the last bit of an FP64 estimate.
// Compare all four Gaussian rows numerically, including their sample counts.
fn gaussian_rows(data: usize, count: i64, expected: usize) -> bool {
    let endp = mem.stack(8, 8)
    let value = mem.stack(8, 8)
    var offset: i64 = 0
    var target = expected
    var row: i32 = 1
    while row <= 4 {
        if offset + 3 > count {
            return false
        }
        if mem.load_u8(data + offset as usize) as i32 != 48 + row || mem.load_u8(data + offset as usize + 1) != 32 {
            return false
        }
        offset = offset + 2
        if ffi.lml_parse_f64_slice(data + offset as usize, count - offset, endp, value) == 0 {
            return false
        }
        let measured = mem.load_f64(value)
        offset = (mem.load_usize(endp) - data) as i64
        if offset >= count || mem.load_u8(data + offset as usize) != 10 {
            return false
        }
        if ffi.lml_parse_f64(target + 2, endp, value) == 0 {
            return false
        }
        if !(ffi.fabs_f64(mem.load_f64(value) - measured) < 2e-15) {
            return false
        }
        target = mem.load_usize(endp) + 1
        offset = offset + 1
        row = row + 1
    }
    return count == offset
}

fn preview_check(path: usize) -> bool {
    let image = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if image_io.image_read(path, image) == 0 {
        return false
    }
    let width = mem.load_i32(image + layout.PBRT_IMAGE_WIDTH)
    let height = mem.load_i32(image + layout.PBRT_IMAGE_HEIGHT)
    let left = ffi.lml_img_get_channel(image, 0, 0, 0, 3)
    let right = ffi.lml_img_get_channel(image, 3, 0, 0, 3)
    ffi.lml_img_free(image)
    return width == 4 && height == 4 && left == 1.0 as f32 && right == 0.0 as f32
}

fn function_case(text: usize, expected: usize, gaussian: bool, preview: bool) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let output = mem.literal("build/test_tmp/function-mse.txt")
    let override_path = mem.literal("build/test_tmp/function-override.txt")
    let image = mem.literal("build/test_tmp/function-preview.png")
    ffi.lml_fs_remove(output)
    ffi.lml_fs_remove(override_path)
    ffi.lml_fs_remove(image)
    scene.scene_init(sc)
    var valid = read_scene(sc, text)
    if valid {
        scene.apply_sampling_options(sc, -1, false)
        valid = scene.scene_finalize(sc) != 0
    }
    if valid {
        let before = mem.load_i32(storage.quiet())
        mem.store_i32(storage.quiet(), 1)
        let target = if preview { override_path } else { output }
        valid = function_eval.render(sc, target) == 1
        mem.store_i32(storage.quiet(), before)
    }
    scene.scene_free(sc)
    if valid {
        let length = mem.stack(8, 8)
        let data = ffi.lml_fs_read_file_alloc(output, length)
        if data == 0 {
            valid = false
        } else {
            if gaussian {
                valid = gaussian_rows(data, mem.load_i64(length), expected)
            } else {
                valid = bytes_equal(data, mem.load_i64(length), expected)
            }
            ffi.lml_free(data)
        }
    }
    if valid && preview {
        valid = ffi.lml_fs_exists(override_path) == 0 && preview_check(image)
    }
    ffi.lml_fs_remove(output)
    ffi.lml_fs_remove(override_path)
    ffi.lml_fs_remove(image)
    return valid
}

fn unknown_integrator() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = read_scene(sc, mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nIntegrator \"function\"\n  Integrator \"unknown-method\"\nWorldBegin\n"))
    if valid {
        valid = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == -1
        let name = mem.load_usize(sc + layout.PBRT_SCENE_INTEGRATOR_NAME)
        valid = valid && mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_NAME) == 0
        if name == 0 {
            valid = false
        } else {
            valid = valid && ffi.lml_str_eq(name, mem.literal("unknown-method")) != 0
        }
        let location = mem.load_usize(sc + layout.PBRT_SCENE_INTEGRATOR_LOCATION)
        valid = valid && location != 0 && ffi.lml_str_eq(location, mem.literal("build/test_tmp/integrator.pbrt:3:3: ")) != 0
    }
    scene.scene_free(sc)
    scene.scene_init(sc)
    valid = valid && read_scene(sc, mem.literal("Integrator \"unknown-method\"\nIntegrator \"volpath\"\nWorldBegin\n"))
    valid = valid && mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 1
    valid = valid && mem.load_usize(sc + layout.PBRT_SCENE_INTEGRATOR_NAME) == 0
    valid = valid && mem.load_usize(sc + layout.PBRT_SCENE_INTEGRATOR_LOCATION) == 0
    scene.scene_free(sc)
    scene.scene_init(sc)
    mem.store_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT, 1)
    valid = valid && read_scene(sc, mem.literal("Integrator \"unknown-method\"\nWorldBegin\n"))
    valid = valid && mem.load_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT) == 1
    valid = valid && mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == -1
    scene.scene_free(sc)
    return valid
}

fn function_validation() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = !read_scene(sc, mem.literal("Integrator \"function\" \"string function\" \"bad-name\"\nWorldBegin\n"))
    scene.scene_free(sc)
    scene.scene_init(sc)
    valid = valid && !read_scene(sc, mem.literal("Integrator \"function\"\nSampler \"sobol\"\nWorldBegin\n"))
    scene.scene_free(sc)
    scene.scene_init(sc)
    valid = valid && read_scene(sc, mem.literal("Integrator \"function\" \"string function\" \"bad-name\"\nIntegrator \"function\"\nWorldBegin\n"))
    if valid {
        let name = mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_NAME)
        valid = name != 0 && scene.function_id(name) == 0
    }
    scene.scene_free(sc)
    return valid
}

// Direct v4 function reports, 4 by 4 pixels and the default seed.
fn report_step() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"unknown\"\nIntegrator \"function\" \"string filename\" \"build/test_tmp/function-mse.txt\" \"bool skipbad\" false \"string imagefilename\" \"build/test_tmp/function-preview.png\"\nWorldBegin\n")
    let expected = mem.literal("1 1\n2 0.5\n3 0.33333333333333326\n4 0.34375\n")
    return function_case(text, expected, false, true)
}

fn report_disk() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"halton\" \"integer pixelsamples\" 12 \"string randomization\" \"owen\"\nIntegrator \"function\" \"string function\" \"disk\" \"bool skipbad\" true\nWorldBegin\n")
    let expected = mem.literal("1 0.5951636838530971\n6 0.039042962329742165\n")
    return function_case(text, expected, false, false)
}

fn report_rotatedcheckerboard() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"paddedsobol\" \"integer pixelsamples\" 6 \"string randomization\" \"owen\"\nIntegrator \"function\" \"string function\" \"rotatedcheckerboard\" \"bool skipbad\" true\nWorldBegin\n")
    let expected = mem.literal("1 0.9998283621947216\n2 0.5623798555987558\n4 0.32805849351778965\n")
    return function_case(text, expected, false, false)
}

fn report_checkerboard() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"pmj02bn\" \"integer pixelsamples\" 5\nIntegrator \"function\" \"string function\" \"checkerboard\" \"bool skipbad\" false\nWorldBegin\n")
    let expected = mem.literal("1 1\n2 0.5\n3 0.44444444444444436\n4 0.34375\n5 0.34\n")
    return function_case(text, expected, false, false)
}

fn report_diagonal() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"stratified\" \"integer xsamples\" 3 \"integer ysamples\" 3\nIntegrator \"function\" \"string function\" \"diagonal\" \"bool skipbad\" true\nWorldBegin\n")
    let expected = mem.literal("1 1\n4 0.078125\n9 0.03703703703703706\n")
    return function_case(text, expected, false, false)
}

fn report_gaussian() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"function\" \"string function\" \"gaussian\" \"bool skipbad\" false\nWorldBegin\n")
    let expected = mem.literal("1 0.3134704129686613\n2 0.18786258056658373\n3 0.10658249842783442\n4 0.0908249704673228\n")
    return function_case(text, expected, true, false)
}

// Start at Sobol dimension two. Choosing and sampling a point light
// consumes three dimensions. Only unblocked media need two more,
// regardless of the number of interfaces crossing the shadow ray.
fn shadow_dimensions(text: usize, medium: i32, dimension: i32, blocked: bool) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = read_scene(sc, text) && scene.scene_finalize(sc) != 0
    if valid {
        let sampler = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
        film_camera.sampler_init(sampler, 3, 8, 7)
        film_camera.sampler_set_resolution(sampler, 8, 8)
        film_camera.sampler_start_pixel(sampler, 4, 4, 0, 2)
        let w = rec.F64x4 { x: 500.0, y: 525.0, z: 550.0, w: 575.0 }
        let ones = rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }
        let wo = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
        let result = volpath.volpath_sample_ld(sc, 0, rec.zero_vec3f(), wo, medium, 0.0, w, sampler, ones, ones)
        valid = mem.load_i32(sampler + layout.PBRT_SAMPLER_DIMENSION) == dimension
        valid = valid && (if blocked { result.x == 0.0 } else { result.x > 0.0 })
    }
    scene.scene_free(sc)
    return valid
}

fn check_shadow_vacuum() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.001 .001 .001] \"rgb sigma_s\" [.003 .003 .003]\nWorldBegin\nLightSource \"point\" \"point3 from\" [0 0 8]\nTranslate 5 0 2\nShape \"sphere\"\n")
    return shadow_dimensions(text, -1, 5, false)
}

fn check_shadow_medium() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.001 .001 .001] \"rgb sigma_s\" [.003 .003 .003]\nWorldBegin\nLightSource \"point\" \"point3 from\" [0 0 8]\nTranslate 5 0 2\nShape \"sphere\"\n")
    return shadow_dimensions(text, 0, 7, false)
}

fn check_shadow_blocked() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.001 .001 .001] \"rgb sigma_s\" [.003 .003 .003]\nWorldBegin\nLightSource \"point\" \"point3 from\" [0 0 8]\nTranslate 0 0 2\nShape \"sphere\"\n")
    return shadow_dimensions(text, 0, 5, true)
}

fn check_shadow_interfaces() -> bool {
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.001 .001 .001] \"rgb sigma_s\" [.003 .003 .003]\nWorldBegin\nLightSource \"point\" \"point3 from\" [0 0 8]\nMaterial \"interface\"\nMediumInterface \"fog\" \"\"\nTranslate 0.25 0 2\nShape \"sphere\"\nTranslate 0 0 4\nShape \"sphere\"\n")
    return shadow_dimensions(text, -1, 7, false)
}

fn option_case(text: usize, sampler: i32, sppm: i32, flags: i32, global_seed: i32) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    mem.store_i32(sc + layout.PBRT_SCENE_SEED, 7)
    mem.store_i32(sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK, 3)
    var valid = read_scene(sc, text)
    if valid {
        valid = mem.load_i32(sc + layout.PBRT_SCENE_SEED) == sampler
        valid = valid && mem.load_i32(sc + layout.PBRT_SCENE_OPTIONS_SEED) == global_seed
        valid = valid && mem.load_i32(sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED) == sppm
        valid = valid && mem.load_i32(sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK) == flags
    }
    scene.scene_free(sc)
    return valid
}

fn option_precedence() -> bool {
    let prefix = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"independent\" \"integer seed\" 5\nIntegrator \"sppm\"\nOption \"seed\" 4\nOption \"disablePixelJitter\" false\nWorldBegin\n")
    if !option_case(prefix, 5, 4, 2, 4) {
        return false
    }
    let explicit = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nOption \"seed\" 10\nSampler \"halton\" \"integer seed\" 0\nIntegrator \"sppm\" \"integer seed\" 11\nOption \"seed\" 8\nOption \"disablewavelengthjitter\" false\nWorldBegin\n")
    if !option_case(explicit, 0, 11, 1, 8) {
        return false
    }
    let repeated = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"halton\" \"integer seed\" 4\nIntegrator \"sppm\" \"integer seed\" 13\nSampler \"zsobol\"\nIntegrator \"sppm\"\nWorldBegin\n")
    return option_case(repeated, 7, 7, 3, 7)
}

fn displaced_triangles(scale: f64) -> i32 {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let old = mem.load_f64(storage.disp_edge_scale())
    parser.set_displacement_edge_scale(scale)
    let text = mem.literal("Option \"displacementedgescale\" 2\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nTexture \"flat\" \"float\" \"constant\" \"float value\" 0\nShape \"plymesh\" \"string filename\" \"edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" 1\n")
    var count: i32 = -1
    if read_scene(sc, text) && mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES) == 1 {
        let mesh = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        count = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
    }
    parser.set_displacement_edge_scale(old)
    scene.scene_free(sc)
    return count
}

fn displacement_scale() -> bool {
    let path = mem.literal("build/test_tmp/edge.ply")
    let ply = mem.literal("ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty float u\nproperty float v\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0 0 0 1 0 0\n1 0 0 0 0 1 1 0\n0 1 0 0 0 1 0 1\n3 0 1 2\n")
    if scene_files.write_text(path, ply) == 0 {
        return false
    }
    // The scene value 2 supersedes 0.25 and 4. Neither should split this triangle.
    let valid = displaced_triangles(0.25 as f64) == 1 && displaced_triangles(4.0 as f64) == 1
    ffi.lml_fs_remove(path)
    return valid
}

fn texture_footprint() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let old = mem.load_i32(storage.disable_tex_filter())
    let text = mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nOption \"disabletexturefiltering\" true\nWorldBegin\n")
    var valid = read_scene(sc, text) && scene.scene_finalize(sc) != 0
    if valid {
        let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
        let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
        let p = rec.Vec3f { x: 2.0, y: 4.0, z: 8.0 }
        mem.fill(si, 0, layout.SURFACE_INTERACTION_SIZE)
        mem.fill(diff, 0, layout.PBRT_RAY_DIFF_SIZE)
        codec.write_vec3f(si, p)
        let projected = film_camera.project_ray_diffs(si, diff)
        let result = codec.read_pbrt_ray_diff(diff)
        valid = projected.flag && projected.value.dpdx.x == 0.0 as f64 && projected.value.uv.x == 0.0 as f64
        valid = valid && result.rx_origin.x == p.x && result.ry_origin.y == p.y
        let fallback = film_camera.si_texture_diffs_approx(sc + layout.PBRT_SCENE_CAMERA, 0.5 as f64, 0, 1.0 as f64, si)
        valid = valid && fallback.dpdy.y == 0.0 as f64 && fallback.uv.z == 0.0 as f64
    }
    scene.scene_free(sc)
    mem.store_i32(storage.disable_tex_filter(), old)
    return valid
}

// v4 rejects a connection when neither reflection nor transmission is
// present. Drawing a sample for a black vertex shifts subsequent paths.
fn bdpt_checker(text: usize) -> bool {
    let current = mem.load_i32(storage.disable_tex_filter())
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = read_scene(sc, text) && scene.scene_finalize(sc) != 0
    if valid {
        bdpt.render_bdpt_film(sc)
        valid = mean_match(sc, 0.696284461611261)
    }
    scene.scene_free(sc)
    mem.store_i32(storage.disable_tex_filter(), current)
    return valid
}

fn check_bdpt_diffuse() -> bool {
    let text = mem.literal("Option \"disabletexturefiltering\" true\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8 \"integer seed\" 7\nIntegrator \"bdpt\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"tex\" \"spectrum\" \"checkerboard\" \"float uscale\" 3 \"float vscale\" 3\nMaterial \"diffuse\" \"texture reflectance\" \"tex\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return bdpt_checker(text)
}

fn check_bdpt_diffusetransmission() -> bool {
    let text = mem.literal("Option \"disabletexturefiltering\" true\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8 \"integer seed\" 7\nIntegrator \"bdpt\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"tex\" \"spectrum\" \"checkerboard\" \"float uscale\" 3 \"float vscale\" 3\nMaterial \"diffusetransmission\" \"rgb transmittance\" [0 0 0] \"texture reflectance\" \"tex\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return bdpt_checker(text)
}

// One-thread, full-precision PFM channel means from the C++ port, using
// the same integrator, sample budget, seed and forced material options.
// Check the complete path so skipped or extra sampler dimensions are visible.
fn reference_render(sc: usize) -> bool {
    let kind = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    match kind {
        0 => {
            path.render_path_film(sc)
        }
        1 => {
            return volpath.render_volpath_film(sc)
        }
        2 => {
            ao_simple.render_simplepath_film(sc)
        }
        4 => {
            ao_simple.render_ao_film(sc)
        }
        5 => {
            ao_simple.render_lightpath_film(sc)
        }
        6 => {
            ao_simple.render_randomwalk_film(sc)
        }
        7 => {
            bdpt.render_bdpt_film(sc)
        }
        8 => {
            mlt.render_mlt_film(sc)
        }
        9 => {
            sppm.render_sppm_film(sc)
        }
        _ => {
            return false
        }
    }
    return true
}

fn reference_case(text: usize, expected: f64, forced: bool) -> bool {
    return check_reference(text, expected, forced, false)
}

fn check_reference(text: usize, expected: f64, forced: bool, queued: bool) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = read_scene(sc, text) && diffuse.enabled(sc) == forced
    if valid {
        scene.apply_sampling_options(sc, -1, false)
        valid = scene.scene_finalize(sc) != 0
    }
    if valid {
        if queued {
            wavefront.render_wavefront_film(sc)
        } else {
            valid = reference_render(sc)
        }
        valid = valid && mean_match(sc, expected)
    }
    scene.scene_free(sc)
    return valid
}

fn diffuse_path() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"conductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6987237313555347, true)
}

fn diffuse_volpath() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"volpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"dielectric\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6638652038657002, true)
}

fn diffuse_simplepath() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"simplepath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"diffusetransmission\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6667641989058919, true)
}

fn diffuse_randomwalk() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"randomwalk\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"dielectric\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6846470653803812, true)
}

fn diffuse_lightpath() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"lightpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"conductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.618167521018121, true)
}

fn diffuse_ambientocclusion() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"ambientocclusion\"\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"conductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.31826221209485084, true)
}

fn diffuse_bdpt() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"bdpt\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coateddiffuse\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6466056932177808, true)
}

fn diffuse_sppm() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"integer photonsperiteration\" 64\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"conductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.6321842429331608, true)
}

fn diffuse_mlt() -> bool {
    let text = mem.literal("Option \"forcediffuse\" true\nOption \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"mlt\" \"integer maxdepth\" 3 \"integer chains\" 1 \"integer bootstrapsamples\" 256 \"integer mutationsperpixel\" 8\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"conductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6528391354343815, true)
}

fn check_simplepath_subsurface() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"simplepath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.7393384226080444, false)
}

fn check_randomwalk_subsurface() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"randomwalk\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.5978702743434243, false)
}

fn check_lightpath_subsurface() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"lightpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.527608211333346, false)
}

fn check_bdpt_subsurface() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"bdpt\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.7379127113769451, false)
}

fn check_sppm_conductor() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"integer photonsperiteration\" 64\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"conductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\n")
    return reference_case(text, 0.6808806777828269, false)
}

// These 8 x 6 v4 references use a varying checkerboard. Each pair
// exercises direct filtering and per-hit diffuse replacement.
fn check_randomwalk_checker() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"randomwalk\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"c\" \"spectrum\" \"checkerboard\" \"float uscale\" 4 \"float vscale\" 4\nMaterial \"diffuse\" \"texture reflectance\" \"c\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6748172088215748, false)
}

fn check_randomwalk_force_checker() -> bool {
    let text = mem.literal("Option \"seed\" 7\nOption \"forcediffuse\" true\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"randomwalk\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"c\" \"spectrum\" \"checkerboard\" \"float uscale\" 4 \"float vscale\" 4\nMaterial \"diffuse\" \"texture reflectance\" \"c\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.7134709508261747, true)
}

fn check_lightpath_checker() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"lightpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"c\" \"spectrum\" \"checkerboard\" \"float uscale\" 4 \"float vscale\" 4\nMaterial \"diffuse\" \"texture reflectance\" \"c\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.5826943757322928, false)
}

fn check_lightpath_force_checker() -> bool {
    let text = mem.literal("Option \"seed\" 7\nOption \"forcediffuse\" true\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"lightpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"c\" \"spectrum\" \"checkerboard\" \"float uscale\" 4 \"float vscale\" 4\nMaterial \"diffuse\" \"texture reflectance\" \"c\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.5821665204647515, true)
}

fn check_sppm_checker() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"integer photonsperiteration\" 64\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"c\" \"spectrum\" \"checkerboard\" \"float uscale\" 4 \"float vscale\" 4\nMaterial \"diffuse\" \"texture reflectance\" \"c\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.5846608641246954, false)
}

fn check_sppm_force_checker() -> bool {
    let text = mem.literal("Option \"seed\" 7\nOption \"forcediffuse\" true\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"integer photonsperiteration\" 64\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"c\" \"spectrum\" \"checkerboard\" \"float uscale\" 4 \"float vscale\" 4\nMaterial \"diffuse\" \"texture reflectance\" \"c\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.593212615698576, true)
}

fn check_sppm_black_checker() -> bool {
    let text = mem.literal("Option \"seed\" 2\nOption \"disabletexturefiltering\" true\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 16\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"float radius\" .4 \"integer photonsperiteration\" 256\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nTexture \"c\" \"spectrum\" \"checkerboard\" \"float uscale\" 4 \"float vscale\" 4\nMaterial \"diffuse\" \"texture reflectance\" \"c\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.5928311805344291, false)
}

// Layered BSDFs hash the outgoing direction, and SPPM roulette can
// distinguish otherwise identical rays near unit throughput.
fn check_simplepath_coatedconductor() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"simplepath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coatedconductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6869564141250319, false)
}

fn check_randomwalk_coateddiffuse() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"randomwalk\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coateddiffuse\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    var valid = read_scene(sc, text) && !diffuse.enabled(sc)
    if valid {
        scene.apply_sampling_options(sc, -1, false)
        valid = scene.scene_finalize(sc) != 0 && reference_render(sc)
    }
    let image = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if valid {
        valid = film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0 as f64, image) != 0
    }
    scene.scene_free(sc)
    if !valid {
        return false
    }

    // One ULP in the sampled direction can change the layered BSDF's
    // random stream. Check that pixel independently of the rest.
    let r = ffi.lml_img_get_channel(image, 3, 2, 0, 3) as f64
    let g = ffi.lml_img_get_channel(image, 3, 2, 1, 3) as f64
    let b = ffi.lml_img_get_channel(image, 3, 2, 2, 3) as f64
    let rest = (reference_sum(image) - r - g - b) / 141.0
    ffi.lml_img_free(image)
    return r == 0.22021690011024475 && g == 0.29244473576545715 &&
    b == 0.2728542685508728 && ffi.fabs_f64(rest - 0.6387130453759897) < 0.000006
}

fn check_sppm_dielectric() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"integer photonsperiteration\" 64\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"dielectric\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.6730618164357212, false)
}

fn check_sppm_subsurface() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"integer photonsperiteration\" 64\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.6706871150268449, false)
}

fn check_sppm_subsurface_explicit() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"sppm\" \"integer maxdepth\" 3 \"integer photonsperiteration\" 64\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\" \"float eta\" 1.3579234\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.6710202066848675, false)
}

// Smooth coatings require no direct-light proposal. The light and
// bidirectional paths must trace the layer in importance mode.
fn check_path_coatedconductor() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coatedconductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6872077327635553, false)
}

fn check_volpath_coatedconductor() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"volpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coatedconductor\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6875963622911109, false)
}

fn check_lightpath_coateddiffuse() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"lightpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coateddiffuse\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nMaterial \"diffuse\"\nTranslate 1 0 -.35\nShape \"sphere\" \"float radius\" .5\n")
    return reference_case(text, 0.554764842407571, false)
}

fn check_bdpt_coateddiffuse() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"bdpt\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coateddiffuse\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return reference_case(text, 0.6435106713324785, false)
}

// The layered PDF must use the reconstructed connection direction.
// Wavefront keeps the direct dimensions reserved even for a mirror.
fn check_wavefront_medium_area() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"volpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.15 .05 .10] \"rgb sigma_s\" [.10 .25 .2]\nMediumInterface \"fog\" \"fog\"\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"rgb L\" [12 10 8] \"bool twosided\" true\nShape \"trianglemesh\" \"point3 P\" [-2 4 -1 1 4 -1 1 4 1] \"integer indices\" [0 1 2]\nAttributeEnd\nMaterial \"diffuse\" \"rgb reflectance\" [0.6 0.3 0.8]\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.0413015198820277, false, true)
}

fn check_wavefront_medium_interface() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"zsobol\" \"integer pixelsamples\" 8\nIntegrator \"volpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.15 .05 .10] \"rgb sigma_s\" [.10 .25 .2]\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"point\" \"point3 from\" [-0.5 4 0] \"rgb I\" [22 21 20]\nMaterial \"interface\"\nMediumInterface \"fog\" \"\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.0021476249320484, false, true)
}

fn check_wavefront_medium_override() -> bool {
    let text = mem.literal("Option \"seed\" 12\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"halton\" \"integer pixelsamples\" 8\n \"integer seed\" 8\nIntegrator \"volpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.15 .05 .10] \"rgb sigma_s\" [.10 .25 .2]\nMediumInterface \"fog\" \"fog\"\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"point\" \"point3 from\" [-0.5 4 0] \"rgb I\" [22 21 20]\n")
    return check_reference(text, 0.0284999509911156, false, true)
}

// Reference means from v4. An open surface isolates a single reservoir
// candidate so the checks also cover the scattering weight and exit BSDF.
fn check_wavefront_subsurface_rough() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\" \"float roughness\" .17\nTranslate -0.1 0.2 3\nReverseOrientation\nShape \"disk\" \"float radius\" 60\n")
    return check_reference(text, 0.1706936152412608, false, true)
}

fn check_wavefront_subsurface_area() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"rgb L\" [12 10 8] \"bool twosided\" true\nShape \"trianglemesh\" \"point3 P\" [-2 4 -1 1 4 -1 1 4 1] \"integer indices\" [0 1 2]\nAttributeEnd\nMaterial \"subsurface\" \"string name\" \"Skin1\"\nTranslate -0.1 0.2 3\nReverseOrientation\nShape \"disk\" \"float radius\" 60\n")
    return check_reference(text, 0.0318345068212188, false, true)
}

fn check_wavefront_subsurface_interface() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nAttributeBegin\nMaterial \"interface\"\nTranslate .21 .1 1.1\nShape \"sphere\" \"float radius\" .45\nAttributeEnd\nMaterial \"subsurface\" \"string name\" \"Skin1\"\nTranslate -0.1 0.2 3\nReverseOrientation\nShape \"disk\" \"float radius\" 60\n")
    return check_reference(text, 0.1707494207269823, false, true)
}

fn check_wavefront_subsurface_colored() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"rgb reflectance\" [.7 .3 .5] \"rgb mfp\" [.24 .15 .3] \"float eta\" 1.4\nTranslate -0.1 0.2 3\nReverseOrientation\nShape \"disk\" \"float radius\" 60\n")
    return check_reference(text, 0.3480550983674928, false, true)
}

fn check_wavefront_subsurface_unused() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMakeNamedMaterial \"named\" \"string type\" \"subsurface\" \"string name\" \"Skin1\"\nMaterial \"diffuse\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n\nTranslate 1 0 -.7\nShape \"sphere\" \"float radius\" .55\n")
    return check_reference(text, 0.5939118871465325, false, true)
}

fn check_wavefront_subsurface_mix0() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMakeNamedMaterial \"a\" \"string type\" \"subsurface\" \"string name\" \"Skin1\"\nMakeNamedMaterial \"b\" \"string type\" \"diffuse\"\nMaterial \"mix\" \"string materials\" [\"a\" \"b\"] \"float amount\" 0\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6057784026488662, false, true)
}

fn check_wavefront_subsurface_mix1() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMakeNamedMaterial \"a\" \"string type\" \"subsurface\" \"string name\" \"Skin1\"\nMakeNamedMaterial \"b\" \"string type\" \"diffuse\"\nMaterial \"mix\" \"string materials\" [\"a\" \"b\"] \"float amount\" 1\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6686043490966161, false, true)
}

// A sphere admits both entry and exit intersections. The wavefront
// reservoir depends on both endpoints, including diffusion-table rounding.
fn check_wavefront_marble() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Marble\"\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6779871975175209, false, true)
}

fn check_wavefront_scaled_mfp() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"rgb reflectance\" [.7 .3 .5] \"rgb mfp\" [.24 .15 .3] \"float eta\" 1.4 \"float scale\" 1.7\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6535240764626198, false, true)
}

fn check_volpath_scaled_skin() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"zsobol\" \"integer pixelsamples\" 8\nIntegrator \"volpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"subsurface\" \"string name\" \"Skin1\" \"float scale\" 17\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6182268305112504, false, false)
}

// The raw ray direction reaches the glass through the medium queue.
// A second normalization changes the subsequent free-flight sample.
fn check_wavefront_fog_glass() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"volpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [.2 .15 .1] \"rgb sigma_a\" [.05 .18 .3]\nMediumInterface \"fog\" \"fog\"\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"point\" \"point3 from\" [-.5 3 0] \"rgb I\" [22 21 20]\nMaterial \"dielectric\" \"float eta\" 1.33\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.0275687643769642, false, true)
}

fn check_wavefront_mirror() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"path\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coatedconductor\" \nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6877371906820271, false, true)
}

fn check_bdpt_rough_layer() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"bdpt\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coateddiffuse\" \"float roughness\" 0.2\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6319755954254005, false, false)
}

fn check_bdpt_rough_conductor() -> bool {
    let text = mem.literal("Option \"seed\" 7\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 6 \"bool savefp16\" false\nSampler \"independent\" \"integer pixelsamples\" 8\nIntegrator \"bdpt\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 43\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.7 0.9 0.6]\nMaterial \"coatedconductor\" \"float interface.roughness\" 0.2\nTranslate -0.1 0.2 3\nShape \"sphere\" \"float radius\" .7\n")
    return check_reference(text, 0.6483621029183269, false, false)
}

// These directions produced different continuation decisions near beta=0.25.
// The layered walk hashes every bit of both vectors. Keep the v4 inputs
// exact and test both radiance and importance transport.
fn layer_trial(wo: rec.Vec3f, wi: rec.Vec3f, mode: i32, expected: f64) -> bool {
    let material = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
    mem.fill(material, 0 as u8, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(material + layout.PBRT_MATERIAL_SEED, 7)
    mem.store_i32(material + layout.PBRT_MATERIAL_MAX_DEPTH, 10)
    mem.store_i32(material + layout.PBRT_MATERIAL_SAMPLE_COUNT, 1)
    let tr = rec.zero_trowbridge_reitz()
    let grey = rec.F64x4 { x: 0.5, y: 0.5, z: 0.5, w: 0.5 }
    let f = materials.coated_f_and_pdf(wo, wi, wo, wi, tr, 1.5 as f64, 0, grey, grey, tr, 0.1 as f64, grey, material, 0.0 as f64, mode, 0)
    return ffi.fabs_f64(f.x - expected) < 0.00000000000001
}

fn layer_roulette() -> bool {
    let wo0 = rec.Vec3f { x: mem.f64_from_bits(0x3fb637af37bcde69), y: mem.f64_from_bits(0xbfd682ecedbc4d8d), z: mem.f64_from_bits(0x3fedd37b28d31c74) }
    let wi0 = rec.Vec3f { x: mem.f64_from_bits(0xbfd808533339db00), y: mem.f64_from_bits(0x3fe70a6b8d2bc712), z: mem.f64_from_bits(0x3fe2aca97321f832) }
    if !layer_trial(wo0, wi0, 0, 0.26892937432621961 as f64) { return false }
    let wo1 = rec.Vec3f { x: mem.f64_from_bits(0x3fd95607c909b13a), y: mem.f64_from_bits(0xbfd6007ad5edf2b1), z: mem.f64_from_bits(0x3feb3fb5607c6b78) }
    let wi1 = rec.Vec3f { x: mem.f64_from_bits(0x3fb3514ff5a975a9), y: mem.f64_from_bits(0xbfef2394bdec1dae), z: mem.f64_from_bits(0x3fcbddbb6049e68a) }
    if !layer_trial(wo1, wi1, 1, 0.16490733964122928 as f64) { return false }
    return true
}

fn forced_wavefront(default_force: bool, text: usize, expected: bool) -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    mem.store_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT, 1)
    mem.store_i32(sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK, if default_force { 8 } else { 0 })
    let valid = read_scene(sc, text) && diffuse.conflicts_with_wavefront(sc) == expected
    mem.store_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT, 0)
    let ordinary = !diffuse.conflicts_with_wavefront(sc)
    scene.scene_free(sc)
    return valid && ordinary
}

fn check_forced_wavefront() -> bool {
    let plain = mem.literal("WorldBegin\n")
    let enable = mem.literal("Option \"forcediffuse\" true\nWorldBegin\n")
    let disable = mem.literal("Option \"forcediffuse\" false\nWorldBegin\n")
    return forced_wavefront(false, plain, false) && forced_wavefront(true, plain, true) && forced_wavefront(false, enable, true) && forced_wavefront(true, disable, false)
}

pub fn test_integrators_all() {
    ffi.lml_test_record(mem.literal("integrators/wavefront_force_diffuse_conflict"), check_forced_wavefront() as i32)
    rgb2spec_init.colorspace_init_builtins()
    ffi.lml_test_record(mem.literal("integrators/shadow_vacuum"), check_shadow_vacuum() as i32)
    ffi.lml_test_record(mem.literal("integrators/shadow_medium"), check_shadow_medium() as i32)
    ffi.lml_test_record(mem.literal("integrators/shadow_blocked"), check_shadow_blocked() as i32)
    ffi.lml_test_record(mem.literal("integrators/shadow_interfaces"), check_shadow_interfaces() as i32)
    ffi.lml_test_record(mem.literal("integrators/option_precedence"), option_precedence() as i32)
    ffi.lml_test_record(mem.literal("integrators/displacement_scale"), displacement_scale() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_path"), diffuse_path() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_volpath"), diffuse_volpath() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_simplepath"), diffuse_simplepath() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_randomwalk"), diffuse_randomwalk() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_lightpath"), diffuse_lightpath() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_ambientocclusion"), diffuse_ambientocclusion() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_bdpt"), diffuse_bdpt() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_sppm"), diffuse_sppm() as i32)
    ffi.lml_test_record(mem.literal("integrators/force_diffuse_mlt"), diffuse_mlt() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplepath_subsurface"), check_simplepath_subsurface() as i32)
    ffi.lml_test_record(mem.literal("integrators/randomwalk_subsurface"), check_randomwalk_subsurface() as i32)
    ffi.lml_test_record(mem.literal("integrators/lightpath_subsurface"), check_lightpath_subsurface() as i32)
    ffi.lml_test_record(mem.literal("integrators/bdpt_single_scatter"), check_bdpt.single_scatter() as i32)
    ffi.lml_test_record(mem.literal("integrators/bdpt_subsurface"), check_bdpt_subsurface() as i32)
    ffi.lml_test_record(mem.literal("integrators/sppm_conductor"), check_sppm_conductor() as i32)
    ffi.lml_test_record(mem.literal("integrators/randomwalk_checker"), check_randomwalk_checker() as i32)
    ffi.lml_test_record(mem.literal("integrators/randomwalk_force_checker"), check_randomwalk_force_checker() as i32)
    ffi.lml_test_record(mem.literal("integrators/lightpath_checker"), check_lightpath_checker() as i32)
    ffi.lml_test_record(mem.literal("integrators/lightpath_force_checker"), check_lightpath_force_checker() as i32)
    ffi.lml_test_record(mem.literal("integrators/sppm_checker"), check_sppm_checker() as i32)
    ffi.lml_test_record(mem.literal("integrators/sppm_force_checker"), check_sppm_force_checker() as i32)
    ffi.lml_test_record(mem.literal("integrators/sppm_black_checker"), check_sppm_black_checker() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplepath_coatedconductor"), check_simplepath_coatedconductor() as i32)
    ffi.lml_test_record(mem.literal("integrators/randomwalk_coateddiffuse"), check_randomwalk_coateddiffuse() as i32)
    ffi.lml_test_record(mem.literal("integrators/sppm_dielectric"), check_sppm_dielectric() as i32)
    ffi.lml_test_record(mem.literal("integrators/sppm_subsurface"), check_sppm_subsurface() as i32)
    ffi.lml_test_record(mem.literal("integrators/sppm_subsurface_explicit"), check_sppm_subsurface_explicit() as i32)
    ffi.lml_test_record(mem.literal("integrators/path_coatedconductor"), check_path_coatedconductor() as i32)
    ffi.lml_test_record(mem.literal("integrators/volpath_coatedconductor"), check_volpath_coatedconductor() as i32)
    ffi.lml_test_record(mem.literal("integrators/lightpath_coateddiffuse"), check_lightpath_coateddiffuse() as i32)
    ffi.lml_test_record(mem.literal("integrators/bdpt_coateddiffuse"), check_bdpt_coateddiffuse() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_medium_area"), check_wavefront_medium_area() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_medium_interface"), check_wavefront_medium_interface() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_medium_override"), check_wavefront_medium_override() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_subsurface_rough"), check_wavefront_subsurface_rough() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_subsurface_area"), check_wavefront_subsurface_area() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_subsurface_interface"), check_wavefront_subsurface_interface() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_subsurface_colored"), check_wavefront_subsurface_colored() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_subsurface_unused"), check_wavefront_subsurface_unused() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_subsurface_mix0"), check_wavefront_subsurface_mix0() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_subsurface_mix1"), check_wavefront_subsurface_mix1() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_marble"), check_wavefront_marble() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_scaled_mfp"), check_wavefront_scaled_mfp() as i32)
    ffi.lml_test_record(mem.literal("integrators/volpath_scaled_skin"), check_volpath_scaled_skin() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_fog_glass"), check_wavefront_fog_glass() as i32)
    ffi.lml_test_record(mem.literal("integrators/wavefront_mirror"), check_wavefront_mirror() as i32)
    ffi.lml_test_record(mem.literal("integrators/bdpt_rough_layer"), check_bdpt_rough_layer() as i32)
    ffi.lml_test_record(mem.literal("integrators/bdpt_rough_conductor"), check_bdpt_rough_conductor() as i32)
    ffi.lml_test_record(mem.literal("integrators/layer_roulette"), layer_roulette() as i32)
    ffi.lml_test_record(mem.literal("integrators/texture_footprint"), texture_footprint() as i32)
    ffi.lml_test_record(mem.literal("integrators/bdpt_diffusetransmission"), check_bdpt_diffusetransmission() as i32)
    ffi.lml_test_record(mem.literal("integrators/bdpt_diffuse"), check_bdpt_diffuse() as i32)
    ffi.lml_test_record(mem.literal("integrators/delta_intervals"), event_intervals() as i32)
    ffi.lml_test_record(mem.literal("integrators/delta_lights"), delta_lights() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_volume"), check_volume() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_depth"), check_depth() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_emission"), check_emission() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_absorbed"), check_absorbed() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_grid"), check_grid() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_area"), check_area() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_cloud"), check_cloud() as i32)
    ffi.lml_test_record(mem.literal("integrators/report_digits"), report_digits() as i32)
    ffi.lml_test_record(mem.literal("integrators/unknown_integrator"), unknown_integrator() as i32)
    ffi.lml_test_record(mem.literal("integrators/function_validation"), function_validation() as i32)
    ffi.lml_test_record(mem.literal("integrators/report_step"), report_step() as i32)
    ffi.lml_test_record(mem.literal("integrators/report_disk"), report_disk() as i32)
    ffi.lml_test_record(mem.literal("integrators/report_rotatedcheckerboard"), report_rotatedcheckerboard() as i32)
    ffi.lml_test_record(mem.literal("integrators/report_checkerboard"), report_checkerboard() as i32)
    ffi.lml_test_record(mem.literal("integrators/report_diagonal"), report_diagonal() as i32)
    ffi.lml_test_record(mem.literal("integrators/report_gaussian"), report_gaussian() as i32)
}
