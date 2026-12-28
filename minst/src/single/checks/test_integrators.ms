use abi.calls as ffi
use abi.layout
use checks.scene_files
use integrators.simplevol
use integrators.volpath
use render.film_camera
use scene.parser
use scene.scene
use std.native as mem
use tables.rgb2spec_init

fn event_intervals() -> bool {
    if simplevol.sample_mode(0.25 as f32, 0.5 as f32, 0.0 as f32) != 0 {
        return false
    }
    if simplevol.sample_mode(0.25 as f32, 0.5 as f32, 0.25 as f32) != 1 {
        return false
    }
    if simplevol.sample_mode(0.25 as f32, 0.5 as f32, 0.75 as f32) != 2 {
        return false
    }
    if simplevol.sample_mode(0.0 as f32, 0.0 as f32, 0.0 as f32) != 2 {
        return false
    }
    // Normalize over-majorant probabilities and protect the upper endpoint.
    return simplevol.sample_mode(0.5 as f32, 0.75 as f32, 0.4 as f32) == 1 && simplevol.sample_mode(0.5 as f32, 0.5 as f32, 1.0 as f32) == 1
}

fn delta_lights() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    mem.store_usize(sc + layout.PBRT_SCENE_LIGHTS, light)
    mem.store_i32(sc + layout.PBRT_SCENE_N_LIGHTS, 1)
    var kind: i32 = 0
    while kind < 8 {
        mem.store_i32(light + layout.PBRT_LIGHT_KIND, kind)
        let supported: bool = kind >= 3 && kind <= 5
        if simplevol.supported_lights(sc) != supported {
            return false
        }
        kind = kind + 1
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
    let image = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0 as f32, image) == 0 {
        return false
    }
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
    ffi.lml_img_free(image)
    return ffi.fabs_f64(sum / 144.0 - expected) < 0.000006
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
    return volume(text, 0.46548955323911895)
}

fn check_depth() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 0\nMakeNamedMedium \"f\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\nMaterial \"interface\"\nMediumInterface \"f\" \"\"\nTranslate -0.1 0.2 2\nShape \"sphere\" \"float radius\" .9\n")
    return volume(text, 0.3407748922844702)
}

fn check_emission() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3 \"rgb Le\" [.25 .6 .9]\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.4927455112855468)
}

fn check_absorbed() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"homogeneous\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [0 0 0] \"float g\" .3\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.0)
}

fn check_grid() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"uniformgrid\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3 \"point3 p0\" [-1 -1 1] \"point3 p1\" [1 1 3] \"integer nx\" 2 \"integer ny\" 2 \"integer nz\" 2 \"float density\" [0 .2 .5 .8 .2 .1 1 .8]\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.524112190242805)
}

fn check_area() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nAreaLightSource \"diffuse\"\nMaterial \"diffuse\" \"rgb reflectance\" [0 0 0]\nTranslate 0 0 3\nShape \"sphere\" \"float radius\" 1\n")
    return volume(text, 0.8341517754532914)
}

fn check_cloud() -> bool {
    let text = mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 8 \"integer yresolution\" 6\nSampler \"halton\" \"integer seed\" 5 \"integer pixelsamples\" 4\nIntegrator \"simplevolpath\" \"integer maxdepth\" 3\nMakeNamedMedium \"f\" \"string type\" \"cloud\" \"rgb sigma_a\" [.5 .3 .1] \"rgb sigma_s\" [.1 .2 .4] \"float g\" .3 \"point3 p0\" [-1 -1 1] \"point3 p1\" [1 1 3]\nMediumInterface \"f\" \"f\"\nCamera \"perspective\" \"float fov\" 32\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [0.45 0.63 0.8]\n")
    return volume(text, 0.4171797925793928)
}

pub fn test_integrators_all() {
    rgb2spec_init.colorspace_init_builtins()
    ffi.lml_test_record(mem.literal("integrators/delta_intervals"), event_intervals() as i32)
    ffi.lml_test_record(mem.literal("integrators/delta_lights"), delta_lights() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_volume"), check_volume() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_depth"), check_depth() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_emission"), check_emission() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_absorbed"), check_absorbed() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_grid"), check_grid() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_area"), check_area() as i32)
    ffi.lml_test_record(mem.literal("integrators/simplevol_cloud"), check_cloud() as i32)
}
