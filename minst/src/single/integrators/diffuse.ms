use abi.layout
use abi.records as rec
use render.bxdf
use render.film_camera
use std.native as mem

pub fn enabled(sc: usize) -> bool {
    return (mem.load_i32(sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK) & 8) != 0
}

// Check only after parsing every input file. A scene Option may override
// a command-line default in either direction before the render starts.
pub fn conflicts_with_wavefront(sc: usize) -> bool {
    return enabled(sc) && mem.load_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT) != 0
}

// SurfaceInteraction::GetBSDF consumes these dimensions for every real
// BSDF, even when the source is diffuse. Never mutate scene materials.
pub fn prepare(target: usize, mats: usize, id: i32, textures: usize, si: usize, footprint: rec.TextureDiffs, lams: rec.F32x4, samp: usize) {
    let uc = film_camera.sampler_get_1d(samp)
    let u = film_camera.sampler_get_2d(samp)
    let rho = bxdf.rho_sample(mats, id, textures, si, footprint, lams, uc, u)
    bxdf.diffuse_spectrum(target, rho)
}
