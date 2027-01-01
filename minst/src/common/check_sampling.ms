// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.layout
use checks.scene_files
use render.film_camera
use scene.parser
use scene.scene
use std.native as mem

fn selected(input: usize, requested: i32, quick: bool, wavefront: bool, count: i32, grid: i32, bootstrap: i32) -> bool {
    let file = mem.literal("build/test_tmp/sampling-options.pbrt")
    if scene_files.write_text(file, input) == 0 {
        return false
    }
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    mem.store_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT, wavefront as i32)
    parser.set_quick_render(quick as i32)
    var valid = parser.parse_scene_file(file, sc) != 0
    parser.set_quick_render(0)
    ffi.lml_fs_remove(file)
    if valid {
        scene.apply_sampling_options(sc, requested, quick)
        valid = mem.load_i32(sc + layout.PBRT_SCENE_SPP) == count &&
        mem.load_i32(sc + layout.PBRT_SCENE_GRID_WIDTH) == grid &&
        mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT) == bootstrap
    }
    scene.scene_free(sc)
    return valid
}

fn precedence() -> bool {
    let independent = mem.literal("Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nSampler \"independent\" \"integer pixelsamples\" 17\nWorldBegin\n")
    let stratified = mem.literal("Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nSampler \"stratified\" \"integer xsamples\" 3 \"integer ysamples\" 5\nWorldBegin\n")
    let mlt = mem.literal("Film \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nSampler \"zsobol\" \"integer pixelsamples\" 31\nIntegrator \"mlt\" \"integer mutationsperpixel\" 51 \"integer bootstrapsamples\" 80\nWorldBegin\n")
    // Explicit --spp drops a Stratified grid even for an equal product.
    // MLT overrides the sampler only on the CPU integrator path.
    return selected(independent, -1, true, false, 17, 0, 0) &&
    selected(independent, 9, true, false, 9, 0, 0) &&
    selected(stratified, -1, false, false, 15, 3, 0) &&
    selected(stratified, 15, false, false, 15, 0, 0) &&
    selected(stratified, 9, true, false, 1, 0, 0) &&
    selected(mlt, -1, true, false, 3, 0, 5) &&
    selected(mlt, 97, true, false, 6, 0, 5) &&
    selected(mlt, -1, false, true, 16, 0, 80) &&
    selected(mlt, 17, true, true, 1, 0, 80)
}

fn boundaries() -> bool {
    var power: i32 = 2
    while power <= 1073741824 {
        if film_camera.effective_spp(0, power - 1) != power / 2 ||
        film_camera.effective_spp(0, power) != power ||
        film_camera.effective_spp(0, power + 1) != power ||
        film_camera.effective_spp(1, power + 1) != power + 1 {
            return false
        }
        if power == 1073741824 {
            break
        }
        power = power * 2
    }
    return film_camera.effective_spp(0, 2147483647) == 1073741824
}

pub fn run() {
    ffi.lml_test_record(mem.literal("core/sampling_option_precedence"), precedence() as i32)
    ffi.lml_test_record(mem.literal("core/zsobol_count_boundaries"), boundaries() as i32)
}
