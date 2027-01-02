use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.diffuse
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.bvh
use render.bxdf
use render.film_camera
use render.lights
use render.materials
use render.media
use render.ray_interaction
use std.native as mem

pub fn supported_lights(sc: usize) -> bool {
    let list: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let count: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    var index: i32 = 0
    while index < count {
        if lights.light_is_delta(list + index as usize * layout.PBRT_LIGHT_SIZE) != 0 {
            return false
        }
        index = index + 1
    }
    return true
}

// SampleDiscrete with the same half-open intervals and rounding as v4.
// A local majorant can be slightly smaller than the extinction coefficient.
pub fn sample_mode(absorb: f64, scatter: f64, u: f64) -> i32 {
    let residual: f64 = (1.0 as f64 - absorb) - scatter
    let extinction: f64 = absorb + scatter
    let total: f64 = if residual > 0.0 as f64 { extinction + residual } else { extinction }
    var target: f64 = u * total
    if target == total {
        target = ffi.lml_add_then_next_down_f64(total, 0.0 as f64)
    }
    if target < absorb {
        return 0
    }
    if target < extinction {
        return 1
    }
    return 2
}

// Null materials pass the ray through. A real BSDF may still return no
// sample (for example black diffuse on a light), which ends the path normally.
fn surface(sc: usize, si: usize, samp: usize, lams: rec.F64x4, uv: rec.TextureDiffs) -> i32 {
    var mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let count: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    var id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
    if id < 0 || id >= count || mats == 0 {
        return 0
    }
    if mem.load_i32(mats + id as usize * layout.PBRT_MATERIAL_SIZE) == 9 {
        id = bxdf.resolve_mix_material_diff(mats, count, id, textures, si, uv)
        if id < 0 || id >= count {
            return 0
        }
        mem.store_i32(si + layout.SURFACE_INTERACTION_MATERIAL, id)
    }
    let material: usize = mats + id as usize * layout.PBRT_MATERIAL_SIZE
    var kind: i32 = mem.load_i32(material)
    if kind == 6 {
        return 0
    }
    if (mem.load_i32(material + layout.PBRT_MATERIAL_BAKED_FLAGS) & - 16) != 0 {
        materials.apply_bump_map_diff(mats, count, textures, si, uv)
    }

    if diffuse.enabled(sc) {
        let forced = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
        diffuse.prepare(forced, mats, id, textures, si, uv, lams, samp)
        mats = forced
        id = 0
        kind = 0
    }
    let ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let dpdu: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
    let uc: f64 = film_camera.sampler_get_1d(samp)
    let u: rec.Vec2f = film_camera.sampler_get_2d(samp)
    var bs: rec.BSDFSample = rec.zero_bsdfsample()
    if kind == 10 {
        bs = bxdf.dielectric_sample_world_reg(material, ns, dpdu, wo, uc, u, 0, lams.x, 0)
    } else {
        let p: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
        let face: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let st: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        bs = bxdf.bsdf_sample_diff_reg(mats, id, textures, p, face, ns, dpdu, st, uv, wo, uc, u, lams, 0, 0)
    }
    if bs.flags != 0 && bs.pdf > 0.0 as f64 && spectrum.spec_is_black(bs.f) == 0 {
        return -1
    }
    return 1
}

pub fn li(sc: usize, ray: rec.Ray, wavelengths: usize, samp: usize, acc_d: usize, acc_t: usize, acc_medium: usize, pfilm: rec.Vec2f, lens: rec.Vec2f, time: f64, scale: f64, cam_md: usize, failed: usize) -> rec.F64x4 {
    spectrum.swl_terminate_secondary_ptr(wavelengths)
    let lams: rec.F64x4 = codec.read_f64x4(wavelengths + layout.SAMPLED_WAVELENGTHS_LAMBDA)
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let light_list: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let light_count: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let medium_list: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let medium_count: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let camera: usize = sc + layout.PBRT_SCENE_CAMERA
    let ray_diff: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let cache: usize = mem.stack(layout.MED_RAY_CACHE_SIZE, 16)
    let wi: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let infinity: f64 = mem.f64_from_bits(0x7ff0000000000000)
    var depth: i32 = 0
    var ro: rec.Vec3f = ray.origin
    var rd: rec.Vec3f = ray.direction
    var medium: i32 = ray.medium
    var radiance: rec.F64x4 = rec.zero_f64x4()
    let has_diffs: bool = scale > 0.0 as f64 && mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES) != 0
    if has_diffs {
        film_camera.camera_ray_diffs(camera, pfilm, lens, time, scale, ro, rd, ray_diff)
    }
    loop {
        let len_sq: f64 = media.majorant_len_sq(rd)
        if !(len_sq > 0.0 as f64) {
            return radiance
        }
        let hit: bool = bvh.bvh_intersect_at(sc + layout.PBRT_SCENE_BVH, ro, rd, infinity, si, ray.time) != 0
        var scattered: bool = false
        if medium >= 0 && medium < medium_count {
            let med: usize = medium_list + medium as usize * layout.PBRT_MEDIUM_SIZE
            if mem.load_i32(acc_medium) != medium {
                media.medium_nvdb_accs_init(med, acc_d, acc_t)
                mem.store_i32(acc_medium, medium)
            }
            let seed0: f64 = film_camera.sampler_get_1d(samp)
            let seed1: f64 = film_camera.sampler_get_1d(samp)
            sampling.seed_medium_rng(rng, seed0, seed1)
            var u: f64 = film_camera.sampler_get_1d(samp)
            var u_mode: f64 = film_camera.sampler_get_1d(samp)
            let length: f64 = ffi.sqrt_f64(len_sq)
            let unit: rec.Vec3f = media.majorant_unit(rd, length)
            let limit: f64 = if hit { mem.load_f64(si + layout.SURFACE_INTERACTION_T) * length } else { infinity }
            media.medium_iter_init_cached(med, ro, unit, limit, lams, iter, cache, 1)
            while !scattered {
                let seg: rec.MajorantSeg = media.medium_iter_next(iter)
                if seg.valid == 0 {
                    break
                }
                let majorant: f64 = seg.sigma_maj.x
                if !(majorant > 0.0 as f64) {
                    continue
                }
                var t: f64 = seg.t_min
                loop {
                    t = t + sampling.sample_exponential(u, majorant)
                    // SampleT_maj advances the RNG before testing the segment end.
                    u = film_camera.rng_uniform_f32(rng)
                    if !(t < seg.t_max) {
                        break
                    }
                    let mp: rec.MediumProps = media.medium_sample_point_ray(med, ro, unit, t, lams, acc_d, acc_t, cache)
                    let mode: i32 = sample_mode(mp.sigma_a.x / majorant, mp.sigma_s.x / majorant, u_mode)
                    if mode == 0 {
                        return vec.fadd_f64x4(radiance, mp.le)
                    }
                    if mode == 1 {
                        if depth >= max_depth {
                            return radiance
                        }
                        depth = depth + 1
                        let ux: f64 = film_camera.rng_uniform_f32(rng)
                        let uy: f64 = film_camera.rng_uniform_f32(rng)
                        let phase_u: rec.Vec2f = rec.Vec2f { x: ux, y: uy }
                        let wo: rec.Vec3f = linalg_shims.vec3_neg(rd)
                        // HG samples its own density. The p / PDF factor is one.
                        if !(scattering.hg_sample(wo, mp.phase_g, phase_u, wi) > 0.0 as f64) {
                            return radiance
                        }
                        ro = ray_interaction.ray_at(ro, unit, t)
                        rd = codec.read_vec3f(wi)
                        scattered = true
                        break
                    }
                    u_mode = film_camera.rng_uniform_f32(rng)
                }
            }
        }
        if scattered {
            continue
        }
        if !hit {
            let ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
            let count: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
            var index: i32 = 0
            while index < count {
                let id: i32 = mem.load_i32(ids + index as usize * 4)
                if id >= 0 && id < light_count {
                    let light: usize = light_list + id as usize * layout.PBRT_LIGHT_SIZE
                    radiance = vec.fadd_f64x4(radiance, lights.light_le_ray(light, ro, rd, lams))
                }
                index = index + 1
            }
            return radiance
        }
        let emitter: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        if emitter >= 0 && emitter < light_count {
            let light: usize = light_list + emitter as usize * layout.PBRT_LIGHT_SIZE
            let normal: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
            let st: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
            let wo: rec.Vec3f = linalg_shims.vec3_neg(rd)
            radiance = vec.fadd_f64x4(radiance, lights.light_area_hit(light, mem.load_usize(sc + layout.PBRT_SCENE_MESHES), codec.read_vec3f(si + layout.SURFACE_INTERACTION_P), normal, st, wo, lams))
        }
        var uv: rec.TextureDiffs = rec.zero_texture_diffs()
        // Only the unscattered camera path can project its neighboring rays.
        let live_diffs: bool = has_diffs && depth == 0
        var approximate: bool = has_diffs
        if live_diffs {
            let projected: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, ray_diff)
            if projected.flag {
                uv = projected.value
                approximate = false
            }
        }
        if approximate && cam_md != 0 {
            uv = film_camera.si_texture_diffs_approx(camera, ray.time, cam_md, scale, si)
        }
        let action: i32 = surface(sc, si, samp, lams, uv)
        if action != 0 {
            if action < 0 {
                mem.atomic_store_i32(failed, 1)
            }
            return radiance
        }
        if live_diffs {
            ray_interaction.skip_ray_diffs(si, ray_diff)
        }
        let inside: usize = si + layout.SURFACE_INTERACTION_INSIDE
        let outside: usize = si + layout.SURFACE_INTERACTION_OUTSIDE
        if mem.load_i32(inside) < 0 && mem.load_i32(outside) < 0 {
            mem.store_i32(inside, medium)
            mem.store_i32(outside, medium)
        }
        let next: rec.Ray = ray_interaction.spawn_ray(si, rd)
        ro = next.origin
        medium = next.medium
    }
    return radiance
}
