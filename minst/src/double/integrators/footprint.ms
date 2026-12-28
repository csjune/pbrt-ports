// A projection is shared by all workers in a render. The primary ray
// supplies exact differentials where possible. Hits without them (including
// paths started at a light) use Camera::Approximate_dp_dxy at the ray time.
use abi.layout
use abi.records as rec
use render.film_camera
use scene.scene
use std.native as mem

pub fn init(sc: usize, ctx: usize) {
    mem.store_usize(ctx + layout.SIMPLE_RENDER_CTX_SCENE, sc)
    let spp = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let scale = if scene.scene_jitter_disabled(sc, 1) { 1.0 as f64 } else { film_camera.camera_diff_scale(spp) }
    mem.store_f64(ctx + layout.SIMPLE_RENDER_CTX_SCALE, scale)
    if mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES) != 0 {
        film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, ctx + layout.SIMPLE_RENDER_CTX_CAMERA_DIFFERENTIALS)
    }
}

// When ray_diff is present its origins are advanced to the tangent plane.
pub fn at_hit(ctx: usize, si: usize, time: f64, ray_diff: usize) -> rec.TextureDiffs {
    let sc = mem.load_usize(ctx + layout.SIMPLE_RENDER_CTX_SCENE)
    if mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES) == 0 {
        return rec.zero_texture_diffs()
    }
    if ray_diff != 0 {
        let projected = film_camera.project_ray_diffs(si, ray_diff)
        if projected.flag { return projected.value }
    }
    let scale = mem.load_f64(ctx + layout.SIMPLE_RENDER_CTX_SCALE)
    let md = ctx + layout.SIMPLE_RENDER_CTX_CAMERA_DIFFERENTIALS
    return film_camera.si_texture_diffs_approx(sc + layout.PBRT_SCENE_CAMERA, time, md, scale, si)
}
