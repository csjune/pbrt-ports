use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use integrators.bdpt
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.bssrdf
use render.bvh
use render.bxdf
use render.film_aux
use render.film_camera
use render.gbuffer
use render.lights
use render.materials
use render.media
use render.ray_interaction
use render.shapes
use scene.scene
use std.native as mem

fn wf_splat4(v: f32) -> rec.F32x4 {
    let v0: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v0, rec.zero_f32x4())
    return v1
}

fn wf_spec4_is_achrom(v: rec.F32x4) -> bool {
    let v0: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v, rec.zero_f32x4())
    return vec.pack_flagx4(vec.oeq_f32x4_to_flagx4(v, v0)) == 15
}

fn wf_spec4_max(v: rec.F32x4) -> f32 {
    let a: f32 = v.x
    let b: f32 = v.y
    let c: f32 = v.z
    let d: f32 = v.w
    let m0: f32 = if a > b { a } else { b }
    let m1: f32 = if c > d { c } else { d }
    let m: f32 = if m0 > m1 { m0 } else { m1 }
    return m
}

fn wf_exp_neg_dt(s: rec.F32x4, dt_in: f32) -> rec.F32x4 {
    if dt_in <= 0.0 as f32 {
        let o: rec.F32x4 = wf_splat4(1.0 as f32)
        return o
    }
    let dt: f32 = if dt_in < 3.4028235e38 as f32 { dt_in } else { 3.4028235e38 as f32 }
    let vndt: rec.F32x4 = wf_splat4(-dt)
    let is_z: rec.Flagx4 = vec.ole_f32x4_to_flagx4(s, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let arg: rec.F32x4 = vec.select_f32x4(is_z, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, vec.fmul_f32x4(s, vndt))
    let res: rec.F32x4 = spectrum.fast_exp4(arg)
    return res
}

// Sample slots are assigned by real path depth, independent of how many
// null boundaries, collisions or queued shadow rays precede an event.
pub fn dimensions_per_bounce(sc: usize) -> i32 {
    let materials = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let count = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    var i: i32 = 0
    while i < count {
        let material = materials + i as usize * layout.PBRT_MATERIAL_SIZE
        if mem.load_i32(material + layout.PBRT_MATERIAL_KIND) == 10 {
            return 10
        }
        i = i + 1
    }
    return 7
}

// Shading after medium traversal uses -ray.d, even if intersection
// transformed or normalized wo. Vacuum hits keep their surface direction.
pub fn prepare_surface(si: usize, rd: rec.Vec3f, medium: i32) {
    ray_interaction.inherit_medium(si, medium)
    if medium >= 0 {
        codec.write_vec3f(si + layout.SURFACE_INTERACTION_WO, linalg_shims.vec3_neg(rd))
    }
}

// Preserve the direction to the clipped point even when the origin moves past it.
pub fn shadow_continue(si: usize, target: rec.Vec3f, medium: i32) -> rec.Ray {
    ray_interaction.inherit_medium(si, medium)
    return ray_interaction.spawn_ray_to_point(si, target)
}

// A vacuum without null interfaces uses direct division on the CPU.
// Tracked paths normalize transmittance before applying the light term.
pub fn shadow_weight(numerator: rec.F32x4, transmission: rec.F32x4, denominator: f32, opaque_vacuum: bool) -> rec.F32x4 {
    let density = wf_splat4(denominator)
    if opaque_vacuum {
        return vec.fdiv_f32x4(numerator, density)
    }
    return vec.fmul_f32x4(numerator, vec.fdiv_f32x4(transmission, density))
}

fn enqueue_shadow(queue: usize, count: usize, pid: i32, depth: i32, o: rec.Vec3f, d: rec.Vec3f, t_max: f32, medium: i32, numerator: rec.F32x4, ru: rec.F32x4, light_pdf: f32, scattering_pdf: f32, delta: i32) {
    let index = mem.load_i32(count)
    mem.store_i32(count, index + 1)
    let item = queue + index as usize * layout.WF_SHADOW_ITEM_SIZE
    mem.store_i32(item + layout.WF_SHADOW_ITEM_PATH_ID, pid)
    mem.store_i32(item + layout.WF_SHADOW_ITEM_DEPTH, depth)
    codec.write_vec3f(item + layout.WF_SHADOW_ITEM_ORIGIN, o)
    codec.write_vec3f(item + layout.WF_SHADOW_ITEM_DIRECTION, d)
    mem.store_f32(item + layout.WF_SHADOW_ITEM_TIME, t_max)
    mem.store_i32(item + layout.WF_SHADOW_ITEM_MEDIUM, medium)
    codec.write_f32x4(item + layout.WF_SHADOW_ITEM_NUMERATOR, numerator)
    codec.write_f32x4(item + layout.WF_SHADOW_ITEM_RU, ru)
    mem.store_f32(item + layout.WF_SHADOW_ITEM_TOTAL_LIGHT_PDF, light_pdf)
    mem.store_f32(item + layout.WF_SHADOW_ITEM_SCATTERING_PDF, scattering_pdf)
    mem.store_i32(item + layout.WF_SHADOW_ITEM_IS_DELTA, delta)
}

pub fn survive_roulette(beta: rec.F32x4, ru: rec.F32x4, eta_scale: f32, enabled: bool, u: f32) -> rec.F32x4 {
    if !enabled {
        return beta
    }
    let avg = spectrum.spec_avg(ru)
    if !(avg > 0.0) {
        return rec.zero_f32x4()
    }
    let scaled = vec.fdiv_f32x4(vec.fmul_f32x4(beta, wf_splat4(eta_scale)), wf_splat4(avg))
    let peak = wf_spec4_max(scaled)
    if peak >= 1.0 {
        return beta
    }
    let q = 1.0 as f32 - peak
    if u < q || q >= 1.0 {
        return rec.zero_f32x4()
    }
    return vec.fdiv_f32x4(beta, wf_splat4(1.0 as f32 - q))
}

// Disk::PDF and Cylinder::PDF intersect the light with -si.wo. In vacuum
// normalization can change that direction, and a null surface can shift
// the traced ray. Keep the launch origin across transparent boundaries.
pub fn area_pdf(light: usize, meshes: usize, si: usize, p: rec.Vec3f, ns: rec.Vec3f, origin: rec.Vec3f, wi: rec.Vec3f) -> f32 {
    let shape = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    var sample = si
    if shape != 0 {
        let kind = mem.load_i32(shape + layout.PBRT_SHAPE_KIND)
        if kind == 1 || kind == 2 {
            sample = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
            if shapes.shape_intersect(shape, -1, origin, wi, mem.f32_from_bits(0x7f800000), sample) == 0 {
                return 0.0 as f32
            }
        }
    }
    let hit_p = codec.read_vec3f(sample + layout.SURFACE_INTERACTION_P)
    let hit_n = codec.read_vec3f(sample + layout.SURFACE_INTERACTION_NORMAL)
    let uv = codec.read_vec2f(sample + layout.SURFACE_INTERACTION_UV)
    let face = mem.load_i32(sample + layout.SURFACE_INTERACTION_FACE)
    return lights.path_area_pdf(light, meshes, face, p, ns, hit_p, hit_n, wi, uv)
}

fn enqueue_surface(st: usize, pid: i32, depth: i32, si: usize, ctx_n: rec.Vec3f, wi: rec.Vec3f, beta: rec.F32x4, ru: rec.F32x4, rl: rec.F32x4, eta_scale: f32, flags: i32, queue: usize, count: usize) {
    codec.write_f32x4(st + layout.WF_PATH_STATE_BETA, beta)
    codec.write_f32x4(st + layout.WF_PATH_STATE_RU, ru)
    codec.write_f32x4(st + layout.WF_PATH_STATE_RL, rl)
    mem.store_f32(st + layout.WF_PATH_STATE_ETA_SCALE, eta_scale)
    mem.store_i32(st + layout.WF_PATH_STATE_FLAGS, flags)
    mem.store_i32(st + layout.WF_PATH_STATE_DEPTH, depth + 1)
    mem.store_i32(st + layout.WF_PATH_STATE_NON_SPECULAR, 0)
    codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_P, codec.read_vec3f(si + layout.SURFACE_INTERACTION_P))
    codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_NS, codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL))
    codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_N, ctx_n)
    let ray = ray_interaction.spawn_ray(si, wi)
    codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_ORIGIN, ray.origin)
    let index = mem.load_i32(count)
    mem.store_i32(count, index + 1)
    let item = queue + index as usize * layout.WF_RAY_ITEM_SIZE
    mem.store_i32(item + layout.WF_RAY_ITEM_PATH_ID, pid)
    codec.write_vec3f(item + layout.WF_RAY_ITEM_ORIGIN, ray.origin)
    codec.write_vec3f(item + layout.WF_RAY_ITEM_DIRECTION, ray.direction)
    mem.store_i32(item + layout.WF_RAY_ITEM_MEDIUM, ray.medium)
}

// A transmitted ray through a subsurface material contributes at its
// probe exit. Reuse the entry's direct, indirect and roulette samples.
fn scatter_subsurface(sc: usize, st: usize, pid: i32, depth: i32, si: usize, material: usize, mat_id: i32, lams: rec.F32x4, beta: rec.F32x4, ru: rec.F32x4, eta_scale: f32, u_light: f32, u_light2: rec.Vec2f, u_indirect: rec.Vec2f, u_rr: f32, shadow_queue: usize, n_shadows: usize, next_queue: usize, n_next: usize) {
    let exit_si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let out_beta = mem.stack(16, 32)
    let out_ru = mem.stack(16, 32)
    let sampler = st + layout.WF_PATH_STATE_SAMPLER
    let ray_time = mem.load_f32(st + layout.WF_PATH_STATE_TIME)
    let uc = film_camera.sampler_get_1d(sampler)
    let u = film_camera.sampler_get_2d(sampler)
    let textures = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    if bssrdf.bssrdf_probe_wavefront(sc + layout.PBRT_SCENE_BVH, material, mat_id, textures, si, lams, uc, u, beta, ru, exit_si, out_beta, out_ru, ray_time) == 0 {
        return
    }
    // The wavefront probe carries the entry interface through the material.
    mem.store_i32(exit_si + layout.SURFACE_INTERACTION_INSIDE, mem.load_i32(si + layout.SURFACE_INTERACTION_INSIDE))
    mem.store_i32(exit_si + layout.SURFACE_INTERACTION_OUTSIDE, mem.load_i32(si + layout.SURFACE_INTERACTION_OUTSIDE))
    let weight = codec.read_f32x4(out_beta)
    let r_u = codec.read_f32x4(out_ru)
    let p = codec.read_vec3f(exit_si + layout.SURFACE_INTERACTION_P)
    let n = codec.read_vec3f(exit_si + layout.SURFACE_INTERACTION_NORMAL)
    let ns = codec.read_vec3f(exit_si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let dpdu = codec.read_vec3f(exit_si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let eta = mem.load_f32(material + layout.PBRT_MATERIAL_ETA)
    let selector = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let ctx_n = lights.light_context_normal(selector, n, ns)
    let bs = bssrdf.bssrdf_sw_sample_world(ns, dpdu, u_indirect, eta)
    if bs.pdf > 0.0 && bs.flags != 0 {
        let cosine = linalg_shims.abs_dot_normal(bs.wi, ns)
        let product = vec.fmul_f32x4(vec.fmul_f32x4(weight, bs.f), wf_splat4(cosine))
        let exit_beta = vec.fdiv_f32x4(product, wf_splat4(bs.pdf))
        let next_beta = survive_roulette(exit_beta, r_u, eta_scale, depth > 1, u_rr)
        if spectrum.spec_is_black(next_beta) == 0 {
            let r_l = vec.fdiv_f32x4(r_u, wf_splat4(bs.pdf))
            enqueue_surface(st, pid, depth, exit_si, ctx_n, bs.wi, next_beta, r_u, r_l, eta_scale, 2, next_queue, n_next)
        }
    }

    // Direct light at the exit is independent of indirect survival.
    let sources = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let count = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    if sources == 0 || count <= 0 {
        return
    }
    let pmf = mem.stack(8, 8)
    let light = lights.light_sampler_sample_remapped(selector, p, ctx_n, u_light, pmf)
    if light.a < 0 || light.a >= count || !(mem.load_f32(pmf) > 0.0) {
        return
    }
    let source = sources + light.a as usize * layout.PBRT_LIGHT_SIZE
    let meshes = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let light_n = mem.stack(layout.VEC3F_SIZE, 8)
    let light_err = mem.stack(layout.VEC3F_SIZE, 8)
    let ls = lights.volpath_sample_li(source, meshes, p, ns, u_light2, light.b, lams, light_n, light_err)
    if ls.valid == 0 || !(ls.pdf > 0.0) || spectrum.spec_is_black(ls.radiance) != 0 {
        return
    }
    let pdf = mem.stack(8, 8)
    let f = bssrdf.bssrdf_sw_f_and_pdf_world(ns, ls.wi, eta, pdf)
    if spectrum.spec_is_black(f) != 0 {
        return
    }
    let cosine = linalg_shims.abs_dot_normal(ls.wi, ns)
    let contribution = vec.fmul_f32x4(vec.fmul_f32x4(weight, f), wf_splat4(cosine))
    let numerator = vec.fmul_f32x4(contribution, ls.radiance)
    let t_max = mem.stack(8, 8)
    let ray = ray_interaction.spawn_ray_to_interaction(exit_si, ls.point, codec.read_vec3f(light_err), codec.read_vec3f(light_n), t_max)
    enqueue_shadow(shadow_queue, n_shadows, pid, depth, ray.origin, ray.direction, mem.load_f32(t_max), ray.medium, numerator, r_u, ls.pdf * mem.load_f32(pmf), mem.load_f32(pdf), ls.is_delta)
}

// Even identity camera motion advances a lens ray by its error bound.
// The medium RNG hashes this adjusted origin.
pub fn transform_camera_ray(motion: usize, camera: rec.Ray) -> rec.Ray {
    let o = mem.stack(layout.VEC3F_SIZE, 16)
    let d = mem.stack(layout.VEC3F_SIZE, 16)
    let limit = mem.stack(8, 8)
    linalg_shims.mat4_apply_ray_tmax(motion, camera.origin, camera.direction, 0.0, o, d, limit)
    return rec.Ray { origin: codec.read_vec3f(o), direction: codec.read_vec3f(d), time: camera.time, medium: camera.medium }
}

fn wf_stage_gen_rays(sc: usize, x0: i32, y0: i32, x1: i32, y1: i32, s_idx: i32, states: usize, ray_q: usize, out_n_rays: usize) -> i32 {
    let motion = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    linalg_shims.mat4_identity(motion)
    let w_cam_a: usize = mem.stack(4, 4)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let flt: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let one4: rec.F32x4 = wf_splat4(1.0 as f32)
    var py: i32 = y0
    var idx_y: i32 = 0
    var rq_y: i32 = 0
    while !(py >= y1) {
        let pyf: f32 = py as f32
        var px: i32 = x0
        var idx_x: i32 = idx_y
        var rq_x: i32 = rq_y
        while !(px >= x1) {
            let st: usize = states + idx_x as i64 as usize * layout.WF_PATH_STATE_SIZE
            let samp: usize = st + layout.WF_PATH_STATE_SAMPLER
            film_camera.sampler_start_pixel(samp, px, py, s_idx, 0)
            let sampled_lam: f32 = film_camera.sampler_get_1d(samp)
            let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
            let u_lu: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
            let swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lu)
            let cs_sample: rec.CameraSample = scene.scene_camera_sample(sc, samp, flt)
            let f_off: rec.Vec2f = cs_sample.offset
            let fx: f32 = (px as f32 + f_off.x) + 0.5 as f32
            let fy: f32 = (pyf + f_off.y) + 0.5 as f32
            let pf0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
            let pf: rec.Vec2f = vec.with_vec2f_1(pf0, fy)
            let camera_ray = film_camera.camera_generate_ray_weighted(cam, pf, cs_sample.lens, cs_sample.time, w_cam_a)
            let ray = transform_camera_ray(motion, camera_ray)
            let w_cam: f32 = mem.load_f32(w_cam_a)
            let w_cam_ok: bool = w_cam > 0.0 as f32
            let ro: rec.Vec3f = ray.origin
            let rd: rec.Vec3f = ray.direction
            let rmed: i32 = ray.medium
            mem.store_i32(st + layout.WF_PATH_STATE_VISIBLE, 0)
            mem.store_i32(st + layout.WF_PATH_STATE_PIXEL_X, px)
            mem.store_i32(st + layout.WF_PATH_STATE_PIXEL_Y, py)
            // Carry absolute shutter time with the path across all surface
            // and volume queues. Shadow ray tMax is a separate distance.
            mem.store_f32(st + layout.WF_PATH_STATE_TIME, ray.time)
            mem.store_f32(st + layout.WF_PATH_STATE_FILTER_WEIGHT, cs_sample.weight)
            codec.write_sampled_wavelengths(st + layout.WF_PATH_STATE_WAVELENGTHS, swl)
            codec.write_f32x4(st + layout.WF_PATH_STATE_RADIANCE, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
            codec.write_f32x4(st + layout.WF_PATH_STATE_BETA, one4)
            codec.write_f32x4(st + layout.WF_PATH_STATE_RU, one4)
            codec.write_f32x4(st + layout.WF_PATH_STATE_RL, one4)
            mem.store_f32(st + layout.WF_PATH_STATE_ETA_SCALE, 1.0 as f32)
            mem.store_i32(st + layout.WF_PATH_STATE_FLAGS, 0)
            mem.store_i32(st + layout.WF_PATH_STATE_DEPTH, 0)
            mem.store_i32(st + layout.WF_PATH_STATE_NON_SPECULAR, 0)
            codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_P, ro)
            codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_N, rec.zero_vec3f())
            codec.write_vec3f(st + layout.WF_PATH_STATE_RAY_DIFFERENTIALS, rd)
            mem.store_f32(st + layout.WF_PATH_STATE_CAMERA_WEIGHT, w_cam)
            var rq_next: i32 = 0
            if w_cam_ok {
                let rq: usize = ray_q + rq_x as i64 as usize * layout.WF_RAY_ITEM_SIZE
                mem.store_i32(rq + layout.WF_RAY_ITEM_PATH_ID, idx_x)
                codec.write_vec3f(rq + layout.WF_RAY_ITEM_ORIGIN, ro)
                codec.write_vec3f(rq + layout.WF_RAY_ITEM_DIRECTION, rd)
                mem.store_i32(rq + layout.WF_RAY_ITEM_MEDIUM, rmed)
                let rq1: i32 = rq_x + 1
                rq_next = rq1
            } else {
                rq_next = rq_x
            }
            let idx1: i32 = idx_x + 1
            let px1: i32 = px + 1
            px = px1
            idx_x = idx1
            rq_x = rq_next
        }
        let py1: i32 = py + 1
        py = py1
        idx_y = idx_x
        rq_y = rq_x
    }
    mem.store_i32(out_n_rays, rq_y)
    return idx_y
}

fn wf_stage_intersect(sc: usize, states: usize, ray_q: usize, n_rays: i32, med_q: usize, n_med_p: usize, miss_q: usize, n_miss_p: usize, hit_q: usize, n_hit_p: usize) {
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let media_ptr: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let n_media: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let hm0: bool = n_media > 0
    let has_media: bool = hm0 && (media_ptr != 0)
    var i: i32 = 0
    while !(i >= n_rays) {
        let rq: usize = ray_q + i as i64 as usize * layout.WF_RAY_ITEM_SIZE
        let pid: i32 = mem.load_i32(rq + layout.WF_RAY_ITEM_PATH_ID)
        let ray_time = mem.load_f32(states + pid as usize * layout.WF_PATH_STATE_SIZE + layout.WF_PATH_STATE_TIME)
        let ro: rec.Vec3f = codec.read_vec3f(rq + layout.WF_RAY_ITEM_ORIGIN)
        let rd: rec.Vec3f = codec.read_vec3f(rq + layout.WF_RAY_ITEM_DIRECTION)
        let med_id: i32 = mem.load_i32(rq + layout.WF_RAY_ITEM_MEDIUM)
        let crd_p: usize = (states + pid as i64 as usize * layout.WF_PATH_STATE_SIZE) + layout.WF_PATH_STATE_RAY_DIFFERENTIALS
        codec.write_vec3f(crd_p, rd)
        let in_med0: bool = med_id >= 0
        if has_media && (in_med0 && (med_id < n_media)) {
            let nm: i32 = mem.load_i32(n_med_p)
            mem.store_i32(n_med_p, nm + 1)
            let mq: usize = med_q + nm as i64 as usize * layout.WF_HIT_ITEM_SIZE
            let hit_m: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), mq + layout.WF_HIT_ITEM_INTERACTION, ray_time)
            mem.store_i32(mq + layout.WF_HIT_ITEM_PATH_ID, pid)
            codec.write_vec3f(mq + layout.WF_HIT_ITEM_ORIGIN, ro)
            codec.write_vec3f(mq + layout.WF_HIT_ITEM_DIRECTION, rd)
            mem.store_i32(mq + layout.WF_HIT_ITEM_MEDIUM, med_id)
            mem.store_i32(mq + layout.WF_HIT_ITEM_HIT, hit_m)
        } else {
            let nh: i32 = mem.load_i32(n_hit_p)
            let hq: usize = hit_q + nh as i64 as usize * layout.WF_HIT_ITEM_SIZE
            let hit_n: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), hq + layout.WF_HIT_ITEM_INTERACTION, ray_time)
            if hit_n != 0 {
                mem.store_i32(n_hit_p, nh + 1)
                mem.store_i32(hq + layout.WF_HIT_ITEM_PATH_ID, pid)
                codec.write_vec3f(hq + layout.WF_HIT_ITEM_ORIGIN, ro)
                codec.write_vec3f(hq + layout.WF_HIT_ITEM_DIRECTION, rd)
                mem.store_i32(hq + layout.WF_HIT_ITEM_MEDIUM, med_id)
                mem.store_i32(hq + layout.WF_HIT_ITEM_HIT, 1)
            } else {
                // Portal emission uses the actual ray origin. This terminal
                // path no longer needs the launch point for area MIS.
                let state = states + pid as usize * layout.WF_PATH_STATE_SIZE
                codec.write_vec3f(state + layout.WF_PATH_STATE_PREVIOUS_ORIGIN, ro)
                let nms: i32 = mem.load_i32(n_miss_p)
                mem.store_i32(n_miss_p, nms + 1)
                mem.store_i32(miss_q + nms as i64 as usize * 4, pid)
            }
        }
        let i1: i32 = i + 1
        i = i1
    }
}

fn wf_stage_sample_medium(sc: usize, states: usize, sample_index: i32, stride: i32, med_q: usize, n_med: i32, miss_q: usize, n_miss_p: usize, hit_q: usize, n_hit_p: usize, sh_q: usize, n_sh_p: usize, next_q: usize, n_next_p: usize, tile_acc_d: usize, tile_acc_t: usize, tile_acc_med: usize) {
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let mcache: usize = mem.stack(layout.MED_RAY_CACHE_SIZE, 16)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let wi_ph_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let p_l_a: usize = mem.stack(4, 4)
    let dt_t_a: usize = mem.stack(4, 4)
    let dt_rl_a: usize = mem.stack(16, 16)
    let dt_g_a: usize = mem.stack(4, 4)
    let dt_L_a: usize = mem.stack(16, 16)
    let ik_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    let ei_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
    let ik_le1: bool = ik_v as u32 <= 1 as u32
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let media_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let n_media: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let one4: rec.F32x4 = wf_splat4(1.0 as f32)
    var i: i32 = 0
    while !(i >= n_med) {
        let mq: usize = med_q + i as i64 as usize * layout.WF_HIT_ITEM_SIZE
        let pid: i32 = mem.load_i32(mq + layout.WF_HIT_ITEM_PATH_ID)
        let ro: rec.Vec3f = codec.read_vec3f(mq + layout.WF_HIT_ITEM_ORIGIN)
        let rd: rec.Vec3f = codec.read_vec3f(mq + layout.WF_HIT_ITEM_DIRECTION)
        let med_id: i32 = mem.load_i32(mq + layout.WF_HIT_ITEM_MEDIUM)
        let hit_fl: i32 = mem.load_i32(mq + layout.WF_HIT_ITEM_HIT)
        let is_hit: bool = hit_fl != 0
        let st: usize = states + pid as i64 as usize * layout.WF_PATH_STATE_SIZE
        let L_p: usize = st + layout.WF_PATH_STATE_RADIANCE
        let b_p: usize = st + layout.WF_PATH_STATE_BETA
        let ru_p: usize = st + layout.WF_PATH_STATE_RU
        let rl_p: usize = st + layout.WF_PATH_STATE_RL
        let sp_p: usize = st + layout.WF_PATH_STATE_FLAGS
        let dp_p: usize = st + layout.WF_PATH_STATE_DEPTH
        let nc_p: usize = st + layout.WF_PATH_STATE_NON_SPECULAR
        let pp_p: usize = st + layout.WF_PATH_STATE_PREVIOUS_P
        let pn_p: usize = st + layout.WF_PATH_STATE_PREVIOUS_N
        let samp: usize = st + layout.WF_PATH_STATE_SAMPLER
        let swl: rec.SampledWavelengths = codec.read_sampled_wavelengths(st + layout.WF_PATH_STATE_WAVELENGTHS)
        let lams: rec.F32x4 = swl.lambda
        let L0: rec.F32x4 = codec.read_f32x4(L_p)
        let b0: rec.F32x4 = codec.read_f32x4(b_p)
        let ru0: rec.F32x4 = codec.read_f32x4(ru_p)
        let rl0: rec.F32x4 = codec.read_f32x4(rl_p)
        let depth: i32 = mem.load_i32(dp_p)
        let si_t: f32 = mem.load_f32((mq + layout.WF_HIT_ITEM_INTERACTION) + layout.SURFACE_INTERACTION_T)
        let tmax0: f32 = if is_hit { si_t } else { mem.f32_from_bits(0x7f800000) }
        let rd_size = media.medium_direction_size(rd)
        let mid_ok0: bool = med_id >= 0
        let mid_ok1: bool = med_id < n_media
        let mid_ok2: bool = media_2 != 0
        if (mid_ok0 && mid_ok1) && mid_ok2 {
            if rd_size > 0.0 as f32 {
                let segment = media.normalize_majorant_ray(rd, tmax0)
                let rd_n = segment.d
                let tmax_m = segment.t_max
                let px = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_X)
                let py = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_Y)
                let seed = mem.load_i32(sc + layout.PBRT_SCENE_OPTIONS_SEED)
                sampling.seed_wavefront_medium_rng(rng, ro, rd, tmax0, px, py, sample_index, depth, seed)
                let um0 = film_camera.rng_uniform_f32(rng)
                var u_mode = film_camera.rng_uniform_f32(rng)
                let med_ptr: usize = media_2 + med_id as i64 as usize * layout.PBRT_MEDIUM_SIZE
                let cached_med_id: i32 = mem.load_i32(tile_acc_med)
                if med_id != cached_med_id {
                    media.medium_nvdb_accs_init(med_ptr, tile_acc_d, tile_acc_t)
                    mem.store_i32(tile_acc_med, med_id)
                }
                var visit_sca_nee: bool = false
                var visit_unsc_route: bool = false
                codec.write_f32x4(dt_L_a, L0)
                codec.write_f32x4(dt_rl_a, rl0)
                let dt_rc: i32 = media.medium_nvdb_delta_track_achrom_emit(med_ptr, ro, rd_n, tmax_m, um0, u_mode, tile_acc_d, tile_acc_t, rng, lams, (depth < max_depth) as i32, b0, ru0, dt_L_a, dt_t_a, dt_rl_a, dt_g_a)
                var mt_sca: f32 = 0.0
                var gm_sca: f32 = 0.0
                var b_sc_f: rec.F32x4 = rec.zero_f32x4()
                var ru_sc_f: rec.F32x4 = rec.zero_f32x4()
                var d1_f: i32 = 0
                if dt_rc >= 0 {
                    let L_dt: rec.F32x4 = codec.read_f32x4(dt_L_a)
                    codec.write_f32x4(L_p, L_dt)
                    if dt_rc != 2 {
                        if dt_rc == 1 {
                            let dt_hmd: bool = depth >= max_depth
                            let dt_bsb: i32 = spectrum.spec_is_black(b0)
                            let dt_rsb: i32 = spectrum.spec_is_black(ru0)
                            if !(dt_hmd || ((dt_bsb | dt_rsb) != 0)) {
                                let dt_t_v: f32 = mem.load_f32(dt_t_a)
                                let dt_g_v: f32 = mem.load_f32(dt_g_a)
                                let d1_dt: i32 = depth + 1
                                mt_sca = dt_t_v
                                gm_sca = dt_g_v
                                b_sc_f = b0
                                ru_sc_f = ru0
                                d1_f = d1_dt
                                visit_sca_nee = true
                            }
                        } else {
                            let rl_dt = codec.read_f32x4(dt_rl_a)
                            codec.write_f32x4(b_p, b0)
                            codec.write_f32x4(ru_p, ru0)
                            codec.write_f32x4(rl_p, rl_dt)
                            let dt_ub: i32 = spectrum.spec_is_black(b0)
                            let dt_uru: i32 = spectrum.spec_is_black(ru0)
                            if !((dt_ub | dt_uru) != 0) {
                                visit_unsc_route = true
                            }
                        }
                    }
                } else {
                    media.medium_iter_init_cached(med_ptr, ro, rd_n, tmax_m, lams, iter, mcache, 1)
                    var Tm_s: rec.F32x4 = one4
                    var L_s: rec.F32x4 = L0
                    var b_s: rec.F32x4 = b0
                    var ru_s: rec.F32x4 = ru0
                    var rl_s: rec.F32x4 = rl0
                    var um_s: f32 = um0
                    var exit_seg_loop: i32 = 0
                    var L_in: rec.F32x4 = rec.zero_f32x4()
                    var b_in: rec.F32x4 = rec.zero_f32x4()
                    var ru_in: rec.F32x4 = rec.zero_f32x4()
                    var tn: f32 = 0.0
                    var Tm_ev: rec.F32x4 = rec.zero_f32x4()
                    var ss: rec.F32x4 = rec.zero_f32x4()
                    var gm: f32 = 0.0
                    var L_em: rec.F32x4 = rec.zero_f32x4()
                    var ss0: f32 = 0.0
                    loop {
                        let seg: rec.MajorantSeg = media.medium_iter_next(iter)
                        let st0: f32 = seg.t_min
                        let st1: f32 = seg.t_max
                        let smaj: rec.F32x4 = seg.sigma_maj
                        if seg.valid == 0 {
                            exit_seg_loop = 0
                            break
                        }
                        let mj0: f32 = smaj.x
                        if mj0 <= 0.0 as f32 {
                            let ez: rec.F32x4 = wf_exp_neg_dt(smaj, st1 - st0)
                            let Tm_zc: rec.F32x4 = vec.fmul_f32x4(Tm_s, ez)
                            Tm_s = Tm_zc
                            continue
                        }
                        var tc: f32 = st0
                        var Tm_in: rec.F32x4 = Tm_s
                        L_in = L_s
                        b_in = b_s
                        ru_in = ru_s
                        var rl_in: rec.F32x4 = rl_s
                        var uin: f32 = um_s
                        var um_n: f32 = 0.0
                        var exit_in_loop: i32 = 0
                        loop {
                            let dt: f32 = sampling.sample_exponential(uin, mj0)
                            tn = tc + dt
                            um_n = film_camera.rng_uniform_f32(rng)
                            if !(tn < st1) {
                                exit_in_loop = 0
                                break
                            }
                            let bblk: i32 = spectrum.spec_is_black(b_in)
                            if bblk != 0 {
                                exit_in_loop = 1
                                break
                            }
                            let ea: rec.F32x4 = wf_exp_neg_dt(smaj, tn - tc)
                            Tm_ev = vec.fmul_f32x4(Tm_in, ea)
                            let mp: rec.MediumProps = media.medium_sample_point_ray(med_ptr, ro, rd_n, tn, lams, tile_acc_d, tile_acc_t, mcache)
                            let sa: rec.F32x4 = mp.sigma_a
                            ss = mp.sigma_s
                            let le: rec.F32x4 = mp.le
                            gm = mp.phase_g
                            let dlt: bool = depth < max_depth
                            let leb: i32 = spectrum.spec_is_black(le)
                            if dlt && (leb == 0) {
                                let pem: f32 = mj0 * Tm_ev.x
                                if pem > 0.0 as f32 {
                                    let vpem: rec.F32x4 = wf_splat4(pem)
                                    let re: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(ru_in, smaj), Tm_ev), vpem)
                                    let re_avg: f32 = spectrum.spec_avg(re)
                                    if re_avg > 0.0 as f32 {
                                        let vre: rec.F32x4 = wf_splat4(pem * re_avg)
                                        let L_em_v: rec.F32x4 = vec.fadd_f32x4(L_in, vec.fdiv_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(b_in, sa), Tm_ev), le), vre))
                                        L_em = L_em_v
                                    } else {
                                        L_em = L_in
                                    }
                                } else {
                                    L_em = L_in
                                }
                            } else {
                                L_em = L_in
                            }
                            ss0 = ss.x
                            let event = media.medium_event_mode(sa.x, ss0, mj0, u_mode)
                            if event == 0 {
                                exit_in_loop = 2
                                break
                            }
                            if event == 1 {
                                exit_in_loop = 3
                                break
                            }
                            let sn: rec.F32x4 = spectrum.spec_clamp_zero(vec.fsub_f32x4(vec.fsub_f32x4(smaj, sa), ss))
                            let pnl: f32 = Tm_ev.x * sn.x
                            if !(pnl > 0.0 as f32) {
                                exit_in_loop = 2
                                break
                            }
                            let vpnl: rec.F32x4 = wf_splat4(pnl)
                            let tmsn: rec.F32x4 = vec.fmul_f32x4(Tm_ev, sn)
                            let tmmj: rec.F32x4 = vec.fmul_f32x4(Tm_ev, smaj)
                            let rsn: rec.F32x4 = vec.fdiv_f32x4(tmsn, vpnl)
                            let rmj: rec.F32x4 = vec.fdiv_f32x4(tmmj, vpnl)
                            let b_nl_g: rec.F32x4 = vec.fmul_f32x4(b_in, rsn)
                            let ru_nl_g: rec.F32x4 = vec.fmul_f32x4(ru_in, rsn)
                            let rl_nl_g: rec.F32x4 = vec.fmul_f32x4(rl_in, rmj)
                            let bnb: i32 = spectrum.spec_is_black(b_nl_g)
                            let rnb: i32 = spectrum.spec_is_black(ru_nl_g)
                            if (bnb | rnb) != 0 {
                                exit_in_loop = 2
                                break
                            }
                            u_mode = film_camera.rng_uniform_f32(rng)
                            tc = tn
                            Tm_in = one4
                            L_in = L_em
                            b_in = b_nl_g
                            ru_in = ru_nl_g
                            rl_in = rl_nl_g
                            uin = um_n
                        }
                        match exit_in_loop {
                            0 => {
                                let ee: rec.F32x4 = wf_exp_neg_dt(smaj, st1 - tc)
                                let Tm_end_c: rec.F32x4 = vec.fmul_f32x4(Tm_in, ee)
                                Tm_s = Tm_end_c
                                L_s = L_in
                                b_s = b_in
                                ru_s = ru_in
                                rl_s = rl_in
                                um_s = um_n
                                continue
                            }
                            1 => {
                                exit_seg_loop = 1
                                break
                            }
                            2 => {
                                exit_seg_loop = 2
                                break
                            }
                            _ => {
                                exit_seg_loop = 3
                                break
                            }
                        }
                    }
                    match exit_seg_loop {
                        0 => {
                            codec.write_f32x4(L_p, L_s)
                            let tmu0: f32 = Tm_s.x
                            if tmu0 > 0.0 as f32 {
                                let vtmu: rec.F32x4 = wf_splat4(tmu0)
                                let urat: rec.F32x4 = vec.fdiv_f32x4(Tm_s, vtmu)
                                let bu: rec.F32x4 = vec.fmul_f32x4(b_s, urat)
                                let ruu: rec.F32x4 = vec.fmul_f32x4(ru_s, urat)
                                let rlu: rec.F32x4 = vec.fmul_f32x4(rl_s, urat)
                                codec.write_f32x4(b_p, bu)
                                codec.write_f32x4(ru_p, ruu)
                                codec.write_f32x4(rl_p, rlu)
                                let bu_blk: i32 = spectrum.spec_is_black(bu)
                                let ruu_blk: i32 = spectrum.spec_is_black(ruu)
                                if !((bu_blk | ruu_blk) != 0) {
                                    visit_unsc_route = true
                                }
                            }
                        }
                        1 => {
                            codec.write_f32x4(L_p, L_in)
                        }
                        2 => {
                            codec.write_f32x4(L_p, L_em)
                        }
                        _ => {
                            codec.write_f32x4(L_p, L_em)
                            if !(depth >= max_depth) {
                                let d1: i32 = depth + 1
                                let psc: f32 = Tm_ev.x * ss0
                                if psc > 0.0 as f32 {
                                    let vpsc: rec.F32x4 = wf_splat4(psc)
                                    let srat: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(Tm_ev, ss), vpsc)
                                    let b_sc: rec.F32x4 = vec.fmul_f32x4(b_in, srat)
                                    let ru_sc: rec.F32x4 = vec.fmul_f32x4(ru_in, srat)
                                    let bsb: i32 = spectrum.spec_is_black(b_sc)
                                    let rsb: i32 = spectrum.spec_is_black(ru_sc)
                                    if !((bsb | rsb) != 0) {
                                        mt_sca = tn
                                        gm_sca = gm
                                        b_sc_f = b_sc
                                        ru_sc_f = ru_sc
                                        d1_f = d1
                                        visit_sca_nee = true
                                    }
                                }
                            }
                        }
                    }
                }
                if visit_sca_nee {
                    let mdp_s: rec.Vec3f = linalg_shims.vec3_scale(rd_n, mt_sca)
                    let mpt: rec.Vec3f = linalg_shims.vec3_add(ro, mdp_s)
                    let wo_m: rec.Vec3f = linalg_shims.vec3_neg(rd)
                    // RaySamples reserves the light and BSDF dimensions at
                    // the actual bounce. Null boundaries consume no slots.
                    film_camera.sampler_start_pixel(samp, px, py, sample_index, 6 + stride * depth)
                    let u_ls = film_camera.sampler_get_1d(samp)
                    let u_l2 = film_camera.sampler_get_2d(samp)
                    if n_lights > 0 && lights_2 != 0 {
                        let pick_lid: rec.I32F32Result = lights.light_sampler_sample_remapped(lsamp, mpt, rec.zero_vec3f(), u_ls, p_l_a)
                        let lid: i32 = pick_lid.a
                        let p_l: f32 = mem.load_f32(p_l_a)
                        let lok0: bool = lid >= 0
                        let lok0b: bool = lid < n_lights
                        let lok1: bool = p_l > 0.0 as f32
                        if (lok0 && lok0b) && lok1 {
                            let ls: rec.LightLiSample = lights.path_sample_li(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, meshes, mpt, rec.zero_vec3f(), u_l2, pick_lid.b, lams)
                            let ls_L: rec.F32x4 = ls.radiance
                            let ls_wi: rec.Vec3f = ls.wi
                            let ls_pdf: f32 = ls.pdf
                            let ls_pl: rec.Vec3f = ls.point
                            let ls_dl: i32 = ls.is_delta
                            let vok: bool = ls.valid != 0
                            let lpok: bool = ls_pdf > 0.0 as f32
                            let lb: i32 = spectrum.spec_is_black(ls_L)
                            let nlb: bool = lb == 0
                            if (vok && lpok) && nlb {
                                let dw: f32 = linalg_shims.vec3_dot(wo_m, ls_wi)
                                let phv: f32 = scattering.hg_p(dw, gm_sca)
                                if phv > 0.0 as f32 {
                                    let vphv: rec.F32x4 = wf_splat4(phv)
                                    let num: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(b_sc_f, vphv), ls_L)
                                    let pl_tot: f32 = p_l * ls_pdf
                                    let srd: rec.Vec3f = linalg_shims.vec3_sub(ls_pl, mpt)
                                    enqueue_shadow(sh_q, n_sh_p, pid, depth, mpt, srd, ray_interaction.shadow_t_max(), med_id, num, ru_sc_f, pl_tot, phv, ls_dl)
                                }
                            }
                        }
                    }
                    // Reserve indirect.uc even though HG only uses indirect.u.
                    film_camera.sampler_get_1d(samp)
                    let u_ph = film_camera.sampler_get_2d(samp)
                    let u_rr = film_camera.sampler_get_1d(samp)
                    let pdf_ph: f32 = scattering.hg_sample(wo_m, gm_sca, u_ph, wi_ph_a)
                    if pdf_ph > 0.0 as f32 {
                        let wi_sc: rec.Vec3f = codec.read_vec3f(wi_ph_a)
                        let vph: rec.F32x4 = wf_splat4(pdf_ph)
                        let rl_sc: rec.F32x4 = vec.fdiv_f32x4(ru_sc_f, vph)
                        var beta = vec.fdiv_f32x4(vec.fmul_f32x4(b_sc_f, vph), vph)
                        let eta = mem.load_f32(st + layout.WF_PATH_STATE_ETA_SCALE)
                        beta = survive_roulette(beta, ru_sc_f, eta, depth >= 1, u_rr)
                        if spectrum.spec_is_black(beta) != 0 {
                            i = i + 1
                            continue
                        }
                        codec.write_f32x4(b_p, beta)
                        codec.write_f32x4(ru_p, ru_sc_f)
                        codec.write_f32x4(rl_p, rl_sc)
                        mem.store_i32(sp_p, 2)
                        mem.store_i32(dp_p, d1_f)
                        mem.store_i32(nc_p, 0)
                        codec.write_vec3f(pp_p, mpt)
                        codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_ORIGIN, mpt)
                        codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_NS, rec.zero_vec3f())
                        codec.write_vec3f(pn_p, rec.zero_vec3f())
                        let nn: i32 = mem.load_i32(n_next_p)
                        mem.store_i32(n_next_p, nn + 1)
                        let nq: usize = next_q + nn as i64 as usize * layout.WF_RAY_ITEM_SIZE
                        mem.store_i32(nq + layout.WF_RAY_ITEM_PATH_ID, pid)
                        codec.write_vec3f(nq + layout.WF_RAY_ITEM_ORIGIN, mpt)
                        codec.write_vec3f(nq + layout.WF_RAY_ITEM_DIRECTION, wi_sc)
                        mem.store_i32(nq + layout.WF_RAY_ITEM_MEDIUM, med_id)
                    }
                }
                if visit_unsc_route {
                    if is_hit {
                        let nh: i32 = mem.load_i32(n_hit_p)
                        mem.store_i32(n_hit_p, nh + 1)
                        mem.copy(hit_q + nh as i64 as usize * layout.WF_HIT_ITEM_SIZE, mq, layout.WF_HIT_ITEM_SIZE as i64 as usize)
                    } else {
                        codec.write_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_ORIGIN, ro)
                        let nms: i32 = mem.load_i32(n_miss_p)
                        mem.store_i32(n_miss_p, nms + 1)
                        mem.store_i32(miss_q + nms as i64 as usize * 4, pid)
                    }
                }
            }
        }
        let i1: i32 = i + 1
        i = i1
    }
}

// Escaped rays weight the path by the light choice before the directional
// PDF. Area hits combine the two scalar densities first.
pub fn escaped_density(ru: rec.F32x4, rl: rec.F32x4, pmf: f32, pdf_li: f32) -> f32 {
    let chosen = vec.fmul_f32x4(rl, wf_splat4(pmf))
    let weighted = vec.fmul_f32x4(chosen, wf_splat4(pdf_li))
    return spectrum.spec_avg(vec.fadd_f32x4(ru, weighted))
}

fn wf_stage_eval_miss(sc: usize, states: usize, miss_q: usize, n_miss: i32) {
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let no_inf0: bool = n_inf <= 0
    let no_inf1: bool = inf_ids == 0
    let no_inf2: bool = lights_2 == 0
    if (no_inf0 || no_inf1) || no_inf2 {
        return
    }
    var i: i32 = 0
    while !(i >= n_miss) {
        let pid: i32 = mem.load_i32(miss_q + i as i64 as usize * 4)
        let st: usize = states + pid as i64 as usize * layout.WF_PATH_STATE_SIZE
        let L_p: usize = st + layout.WF_PATH_STATE_RADIANCE
        let swl: rec.SampledWavelengths = codec.read_sampled_wavelengths(st + layout.WF_PATH_STATE_WAVELENGTHS)
        let lams: rec.F32x4 = swl.lambda
        let L0: rec.F32x4 = codec.read_f32x4(L_p)
        let beta: rec.F32x4 = codec.read_f32x4(st + layout.WF_PATH_STATE_BETA)
        let ru: rec.F32x4 = codec.read_f32x4(st + layout.WF_PATH_STATE_RU)
        let rl: rec.F32x4 = codec.read_f32x4(st + layout.WF_PATH_STATE_RL)
        let sp_raw_m: i32 = mem.load_i32(st + layout.WF_PATH_STATE_FLAGS)
        let spec_b: i32 = sp_raw_m & 1
        let depth: i32 = mem.load_i32(st + layout.WF_PATH_STATE_DEPTH)
        let local_prev_p: rec.Vec3f = codec.read_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_P)
        let local_prev_n: rec.Vec3f = codec.read_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_N)
        let rd: rec.Vec3f = codec.read_vec3f(st + layout.WF_PATH_STATE_RAY_DIFFERENTIALS)
        var ii: i32 = 0
        let ro = codec.read_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_ORIGIN)
        var Lc = rec.zero_f32x4()
        while !(ii >= n_inf) {
            let ilid: i32 = mem.load_i32(inf_ids + ii as i64 as usize * 4)
            let il_ge0: bool = ilid >= 0
            var Lc1: rec.F32x4 = rec.zero_f32x4()
            if il_ge0 && (ilid < n_lights) {
                let ilt: usize = lights_2 + ilid as i64 as usize * layout.PBRT_LIGHT_SIZE
                let Le: rec.F32x4 = lights.light_le_ray(ilt, ro, rd, lams)
                let ib: i32 = spectrum.spec_is_black(Le)
                if ib != 0 {
                    Lc1 = Lc
                } else {
                    let d0: bool = depth == 0
                    var den: f32 = 0.0
                    if d0 || (spec_b != 0) {
                        let den0: f32 = spectrum.spec_avg(ru)
                        den = den0
                    } else {
                        let pl: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n, ilid)
                        let lpdf: f32 = lights.light_pdf_li(ilt, local_prev_p, local_prev_p, local_prev_n, rd, 1, rec.zero_vec2f())
                        den = escaped_density(ru, rl, pl, lpdf)
                    }
                    if den > 0.0 as f32 {
                        let vden: rec.F32x4 = wf_splat4(den)
                        let La: rec.F32x4 = vec.fadd_f32x4(Lc, vec.fdiv_f32x4(vec.fmul_f32x4(beta, Le), vden))
                        Lc1 = La
                    } else {
                        Lc1 = Lc
                    }
                }
            } else {
                Lc1 = Lc
            }
            let ii1: i32 = ii + 1
            ii = ii1
            Lc = Lc1
        }
        // Sum the environment lights before adding the earlier bounces.
        codec.write_f32x4(L_p, vec.fadd_f32x4(L0, Lc))
        let i1: i32 = i + 1
        i = i1
    }
}

fn wf_stage_eval_materials(sc: usize, states: usize, sample_index: i32, stride: i32, hit_q: usize, n_hit: i32, sh_q: usize, n_sh_p: usize, next_q: usize, n_next_p: usize, diff_scale: f32, cam_md: usize) {
    let p_l_a: usize = mem.stack(4, 4)
    let light_normal = mem.stack(layout.VEC3F_SIZE, 8)
    let light_error = mem.stack(layout.VEC3F_SIZE, 8)
    let stmax_a: usize = mem.stack(4, 4)
    let spdf_a: usize = mem.stack(4, 4)
    let b_counts: usize = mem.stack(48, 16)
    let h_kinds: usize = mem.stack(64, 16)
    let h_order: usize = mem.stack(256, 16)
    let vis_origins: usize = mem.stack(24, 4)
    let nee_prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let film_g: usize = sc + layout.PBRT_SCENE_FILM
    let vis_flags: i32 = mem.load_i32(film_g + layout.PBRT_FILM_FLAGS)
    let gbuffer_2: bool = (vis_flags & 7) == 1
    let cam_wf: usize = sc + layout.PBRT_SCENE_CAMERA
    let has_wf_diffs: bool = diff_scale > 0.0 as f32
    let ik_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    let ei_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
    let ik_le1: bool = ik_v as u32 <= 1 as u32
    let use_reg_cfg: i32 = (ik_le1 && (ei_v != 0)) as i32
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let ds0: bool = n_hit > 1
    let ds1: bool = n_hit <= 64
    let ds2: bool = mats != 0
    let do_sort: bool = (ds0 && ds1) && ds2
    var i: i32 = 0
    if do_sort {
        mem.fill(b_counts, 0, 48 as usize)
        var sk: i32 = 0
        var pb: i32 = 0
        var poff: i32 = 0
        loop {
            if sk >= n_hit {
                pb = 0
                poff = 0
                break
            }
            let sk64: i64 = sk as u32 as i64
            let smi_p: usize = (hit_q + sk64 as usize * layout.WF_HIT_ITEM_SIZE) + layout.WF_HIT_ITEM_INTERACTION + layout.SURFACE_INTERACTION_MATERIAL
            let smi: i32 = mem.load_i32(smi_p)
            let smi_ok0: bool = smi >= 0
            var sb: i32 = 0
            if smi_ok0 && (smi < n_mats) {
                let smk_raw: i32 = mem.load_i32(mats + smi as i64 as usize * layout.PBRT_MATERIAL_SIZE)
                let smk_cl: i32 = if smk_raw as u32 < 12 as u32 { smk_raw } else { 6 }
                sb = smk_cl
            } else {
                sb = 6
            }
            mem.store_u8(h_kinds + sk64 as usize, sb as u8)
            let bc_p: usize = b_counts + sb as u32 as i64 as usize * 4
            let bc_v: i32 = mem.load_i32(bc_p)
            mem.store_i32(bc_p, bc_v + 1)
            let sk1: i32 = sk + 1
            sk = sk1
        }
        var sc_i: i32 = 0
        loop {
            if pb >= 12 {
                sc_i = 0
                break
            }
            let pbc_p: usize = b_counts + pb as u32 as i64 as usize * 4
            let pbc_v: i32 = mem.load_i32(pbc_p)
            mem.store_i32(pbc_p, poff)
            let poff1: i32 = poff + pbc_v
            let pb1: i32 = pb + 1
            pb = pb1
            poff = poff1
        }
        loop {
            if sc_i >= n_hit {
                i = 0
                break
            }
            let shk8: u8 = mem.load_u8(h_kinds + sc_i as u32 as i64 as usize)
            let sbc_p: usize = b_counts + shk8 as i64 as usize * 4
            let spos: i32 = mem.load_i32(sbc_p)
            mem.store_i32(sbc_p, spos + 1)
            mem.store_i32(h_order + spos as u32 as i64 as usize * 4, sc_i)
            let sc_i1: i32 = sc_i + 1
            sc_i = sc_i1
        }
    } else {
        i = 0
    }
    while !(i >= n_hit) {
        let i64_value: i64 = i as i64
        var hi: i32 = 0
        if do_sort {
            let hi_s: i32 = mem.load_i32(h_order + i64_value as usize * 4)
            hi = hi_s
        } else {
            hi = i
        }
        let hq: usize = hit_q + hi as i64 as usize * layout.WF_HIT_ITEM_SIZE
        let si: usize = hq + layout.WF_HIT_ITEM_INTERACTION
        let pid: i32 = mem.load_i32(hq + layout.WF_HIT_ITEM_PATH_ID)
        let rd: rec.Vec3f = codec.read_vec3f(hq + layout.WF_HIT_ITEM_DIRECTION)
        let hit_med: i32 = mem.load_i32(hq + layout.WF_HIT_ITEM_MEDIUM)
        prepare_surface(si, rd, hit_med)
        let st: usize = states + pid as i64 as usize * layout.WF_PATH_STATE_SIZE
        let path_time = mem.load_f32(st + layout.WF_PATH_STATE_TIME)
        let swl_p: usize = st + layout.WF_PATH_STATE_WAVELENGTHS
        let L_p: usize = st + layout.WF_PATH_STATE_RADIANCE
        let b_p: usize = st + layout.WF_PATH_STATE_BETA
        let rl_p: usize = st + layout.WF_PATH_STATE_RL
        let es_p: usize = st + layout.WF_PATH_STATE_ETA_SCALE
        let sp_p: usize = st + layout.WF_PATH_STATE_FLAGS
        let dp_p: usize = st + layout.WF_PATH_STATE_DEPTH
        let nc_p: usize = st + layout.WF_PATH_STATE_NON_SPECULAR
        let pp_p: usize = st + layout.WF_PATH_STATE_PREVIOUS_P
        let pn_p: usize = st + layout.WF_PATH_STATE_PREVIOUS_N
        let samp: usize = st + layout.WF_PATH_STATE_SAMPLER
        let swl: rec.SampledWavelengths = codec.read_sampled_wavelengths(swl_p)
        let lams: rec.F32x4 = swl.lambda
        let L0: rec.F32x4 = codec.read_f32x4(L_p)
        let beta: rec.F32x4 = codec.read_f32x4(b_p)
        let ru: rec.F32x4 = codec.read_f32x4(st + layout.WF_PATH_STATE_RU)
        let rl: rec.F32x4 = codec.read_f32x4(rl_p)
        let eta_sc: f32 = mem.load_f32(es_p)
        let sp_flags: i32 = mem.load_i32(sp_p)
        let spec_b: i32 = sp_flags & 1
        let any_ns: i32 = (sp_flags as u32 >> 1 as u32) as i32 & 1
        let depth: i32 = mem.load_i32(dp_p)
        let local_prev_p: rec.Vec3f = codec.read_vec3f(pp_p)
        let si_p: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
        let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
        let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let has_al0: bool = al_id >= 0
        let has_al1: bool = al_id < n_lights
        let has_al2: bool = lights_2 != 0
        if (has_al0 && has_al1) && has_al2 {
            let alt: usize = lights_2 + al_id as i64 as usize * layout.PBRT_LIGHT_SIZE
            let Le_al: rec.F32x4 = lights.light_area_l(alt, si_n, si_uv, si_wo, lams)
            let ablk: i32 = spectrum.spec_is_black(Le_al)
            if ablk == 0 {
                let d0a: bool = depth == 0
                var den_a: f32 = 0.0
                if d0a || (spec_b != 0) {
                    let den_a0: f32 = spectrum.spec_avg(ru)
                    den_a = den_a0
                } else {
                    let local_prev_ns: rec.Vec3f = codec.read_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_NS)
                    let local_prev_n_al: rec.Vec3f = codec.read_vec3f(pn_p)
                    let pla: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n_al, al_id)
                    let origin = codec.read_vec3f(st + layout.WF_PATH_STATE_PREVIOUS_ORIGIN)
                    let lpdfa = area_pdf(alt, meshes, si, local_prev_p, local_prev_ns, origin, linalg_shims.vec3_neg(si_wo))
                    let vpla: rec.F32x4 = wf_splat4(pla * lpdfa)
                    let den_a1: f32 = spectrum.spec_avg(vec.fadd_f32x4(ru, vec.fmul_f32x4(rl, vpla)))
                    den_a = den_a1
                }
                if den_a > 0.0 as f32 {
                    let vda: rec.F32x4 = wf_splat4(den_a)
                    codec.write_f32x4(L_p, vec.fadd_f32x4(L0, vec.fdiv_f32x4(vec.fmul_f32x4(beta, Le_al), vda)))
                }
            }
        }
        var visit_iface_push: bool = false
        let mok0: bool = mats != 0
        let mok1: bool = mat_id0 >= 0
        let mok2: bool = mat_id0 < n_mats
        if (mok0 && mok1) && mok2 {
            var visit_after_mix: bool = false
            let mp0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk0: i32 = mem.load_i32(mp0)
            let is_mix_e: bool = mk0 == 9
            var mat_id: i32 = 0
            var mp: usize = 0
            var mk: i32 = 0
            if is_mix_e {
                let mat_id_rm: i32 = bxdf.resolve_mix_material(mats, n_mats, mat_id0, textures, si)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mat_id = mat_id_rm
                    mp = mp_rm
                    mk = mk_rm
                    visit_after_mix = true
                } else {
                    visit_iface_push = true
                }
            } else {
                mat_id = mat_id0
                mp = mp0
                mk = mk0
                visit_after_mix = true
            }
            if visit_after_mix {
                if mk == 6 {
                    visit_iface_push = true
                } else {
                    if !(depth >= max_depth) {
                        let f12_mv: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
                        let has_sp_ex: bool = (f12_mv & 65280) != 0
                        if has_sp_ex {
                            spectrum.swl_terminate_secondary_ptr(swl_p)
                        }
                        let do_reg: i32 = use_reg_cfg & any_ns
                        let f17: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                        let has_bmp0: bool = (f17 & - 16) != 0
                        let t0_v: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        let t1_v: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
                        let t2_v: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
                        let ht0: bool = t0_v >= 0
                        let ht1: bool = t1_v >= 0
                        let is_cd_t: bool = mk == 4
                        let ht2: bool = is_cd_t && (t2_v >= 0)
                        let ht012: bool = (ht0 || ht1) || ht2
                        let layer_flags: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
                        var uv_diffs: rec.TextureDiffs = rec.zero_texture_diffs()
                        if ((ht012 || (layer_flags != 0)) || has_bmp0) && has_wf_diffs {
                            let uvd_w: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam_wf, path_time, cam_md, diff_scale, si)
                            uv_diffs = uvd_w
                        } else {
                            uv_diffs = rec.zero_texture_diffs()
                        }
                        let has_bmp: bool = has_bmp0
                        if has_bmp {
                            materials.apply_bump_map_diff(mats, n_mats, textures, si, uv_diffs)
                        }
                        let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                        let ls_n: rec.Vec3f = lights.light_context_normal(lsamp, si_n, si_ns)
                        let si_dpdu: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
                        if (depth == 0) && gbuffer_2 {
                            film_camera.si_position_diffs(cam_wf, path_time, cam_md, diff_scale, si, vis_origins)
                            gbuffer.visible_capture(st + layout.WF_PATH_STATE_VISIBLE, film_g, cam_wf, path_time, si, vis_origins, true, mats, mat_id, textures, uv_diffs, lams)
                        }
                        let px = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_X)
                        let py = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_Y)
                        film_camera.sampler_start_pixel(samp, px, py, sample_index, 6 + stride * depth)
                        let hl0: bool = n_lights > 0
                        let hl: bool = hl0 && (lights_2 != 0)
                        let isd_i: i32 = bxdf.mat_is_pure_delta_at(mats, n_mats, mat_id, do_reg, textures, si_p, si_tri, si_ns, si_uv, uv_diffs, lams)
                        // GenerateRaySamples reserves the direct-light dimensions
                        // even when a specular interface cannot use the sample.
                        let u_ls = film_camera.sampler_get_1d(samp)
                        let u_l2 = film_camera.sampler_get_2d(samp)
                        if hl && (isd_i == 0) {
                            let mk_is_diel: bool = mk == 2
                            var prep_arg: usize = 0
                            if mk_is_diel || (mk == 3) {
                                let prep_ok_i: i32 = bxdf.bsdf_prepare(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, lams, do_reg, nee_prep)
                                let prep_ptr_d: usize = if prep_ok_i != 0 { nee_prep } else { 0 }
                                prep_arg = prep_ptr_d
                            } else {
                                prep_arg = 0
                            }
                            let ctx_p: rec.Vec3f = bxdf.direct_light_origin(si, prep_arg, mk)
                            let pick_lid: rec.I32F32Result = lights.light_sampler_sample_remapped(lsamp, ctx_p, ls_n, u_ls, p_l_a)
                            let lid: i32 = pick_lid.a
                            let p_l: f32 = mem.load_f32(p_l_a)
                            let lok0: bool = lid >= 0
                            let lok0b: bool = lid < n_lights
                            let lok1: bool = p_l > 0.0 as f32
                            if (lok0 && lok0b) && lok1 {
                                let ls: rec.LightLiSample = lights.volpath_sample_li(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, meshes, ctx_p, si_ns, u_l2, pick_lid.b, lams, light_normal, light_error)
                                let ls_L: rec.F32x4 = ls.radiance
                                let ls_wi: rec.Vec3f = ls.wi
                                let ls_pdf: f32 = ls.pdf
                                let ls_pl: rec.Vec3f = ls.point
                                let ls_dl: i32 = ls.is_delta
                                let vok: bool = ls.valid != 0
                                let lpok: bool = ls_pdf > 0.0 as f32
                                let lb: i32 = spectrum.spec_is_black(ls_L)
                                let nlb: bool = lb == 0
                                if (vok && lpok) && nlb {
                                    let fb: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, ls_wi, lams, 0, do_reg, spdf_a)
                                    let cosb: f32 = linalg_shims.abs_dot_normal(ls_wi, si_ns)
                                    let vcb: rec.F32x4 = wf_splat4(cosb)
                                    let fhat: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(beta, fb), vcb)
                                    let fhb: i32 = spectrum.spec_is_black(fhat)
                                    if fhb == 0 {
                                        var spdf: f32 = 0.0
                                        if ls_dl != 0 {
                                            spdf = 0.0 as f32
                                        } else {
                                            let spdf0: f32 = mem.load_f32(spdf_a)
                                            if spdf0 < 0.0 as f32 {
                                                let spdf1: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, ls_wi, lams, do_reg)
                                                spdf = spdf1
                                            } else {
                                                spdf = spdf0
                                            }
                                        }
                                        // Finite area lights carry an error interval at both ends.
                                        let sray = ray_interaction.spawn_ray_to_interaction(si, ls_pl, codec.read_vec3f(light_error), codec.read_vec3f(light_normal), stmax_a)
                                        let stm: f32 = mem.load_f32(stmax_a)
                                        let num: rec.F32x4 = vec.fmul_f32x4(fhat, ls_L)
                                        let pl_tot: f32 = p_l * ls_pdf
                                        enqueue_shadow(sh_q, n_sh_p, pid, depth, sray.origin, sray.direction, stm, sray.medium, num, ru, pl_tot, spdf, ls_dl)
                                    }
                                }
                            }
                        }
                        let uc: f32 = film_camera.sampler_get_1d(samp)
                        let u_bs: rec.Vec2f = film_camera.sampler_get_2d(samp)
                        let bs: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, uc, u_bs, lams, 0, do_reg)
                        let bs_f: rec.F32x4 = bs.f
                        let bs_wi: rec.Vec3f = bs.wi
                        let bs_pdf: f32 = bs.pdf
                        let bs_fl: i32 = bs.flags
                        let bs_eta: f32 = bs.eta
                        let flok: bool = bs_fl != 0
                        let pok: bool = bs_pdf > 0.0 as f32
                        let fbk: i32 = spectrum.spec_is_black(bs_f)
                        let nfb: bool = fbk == 0
                        if (flok && pok) && nfb {
                            let cosw: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
                            let product = vec.fmul_f32x4(vec.fmul_f32x4(beta, bs_f), wf_splat4(cosw))
                            let beta_up = vec.fdiv_f32x4(product, wf_splat4(bs_pdf))
                            let issp: bool = (bs_fl & 4) != 0
                            let ans_old: i32 = sp_flags & 2
                            let sp_new: i32 = issp as i32 | (ans_old | (if issp { 0 } else { 2 }))
                            var rl_new: rec.F32x4 = rec.zero_f32x4()
                            if issp {
                                rl_new = ru
                            } else {
                                var mpdf0: f32 = 0.0
                                if (bs_fl & 8) != 0 {
                                    let mpdf_p: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, bs_wi, lams, do_reg)
                                    mpdf0 = mpdf_p
                                } else {
                                    mpdf0 = bs_pdf
                                }
                                let mpdf: f32 = if mpdf0 > 0.0 as f32 { mpdf0 } else { bs_pdf }
                                let vmp: rec.F32x4 = wf_splat4(mpdf)
                                let rl_ns: rec.F32x4 = vec.fdiv_f32x4(ru, vmp)
                                rl_new = rl_ns
                            }
                            let istr: bool = (bs_fl & 2) != 0
                            let es_new: f32 = if istr { eta_sc * (bs_eta * bs_eta) } else { eta_sc }
                            let u_rr: f32 = film_camera.sampler_get_1d(samp)
                            let beta_fin = survive_roulette(beta_up, ru, es_new, depth >= 1, u_rr)
                            if spectrum.spec_is_black(beta_fin) == 0 {
                                if istr && mk == 10 {
                                    scatter_subsurface(sc, st, pid, depth, si, mp, mat_id, lams, beta_fin, ru, es_new, u_ls, u_l2, u_bs, u_rr, sh_q, n_sh_p, next_q, n_next_p)
                                } else {
                                    enqueue_surface(st, pid, depth, si, ls_n, bs_wi, beta_fin, ru, rl_new, es_new, sp_new, next_q, n_next_p)
                                }
                            }
                        }
                    }
                }
            }
        } else {
            visit_iface_push = true
        }
        if visit_iface_push {
            mem.store_i32(nc_p, 1)
            let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
            let nni: i32 = mem.load_i32(n_next_p)
            mem.store_i32(n_next_p, nni + 1)
            let nqi: usize = next_q + nni as i64 as usize * layout.WF_RAY_ITEM_SIZE
            mem.store_i32(nqi + layout.WF_RAY_ITEM_PATH_ID, pid)
            codec.write_vec3f(nqi + layout.WF_RAY_ITEM_ORIGIN, iray.origin)
            codec.write_vec3f(nqi + layout.WF_RAY_ITEM_DIRECTION, rd)
            mem.store_i32(nqi + layout.WF_RAY_ITEM_MEDIUM, iray.medium)
        }
        let i1: i32 = i + 1
        i = i1
    }
}

fn wf_stage_trace_shadows(sc: usize, states: usize, sample_index: i32, sh_q: usize, n_sh: i32, has_iface: i32, tile_acc_d: usize, tile_acc_t: usize, tile_acc_med: usize) {
    let s_si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let mcache: usize = mem.stack(layout.MED_RAY_CACHE_SIZE, 16)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let rt_tr_a: usize = mem.stack(16, 16)
    let rt_ru_a: usize = mem.stack(16, 16)
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let media_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let n_media: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let hm0: bool = n_media > 0
    let has_media: bool = hm0 && (media_2 != 0)
    let no_iface: bool = has_iface == 0
    let one4: rec.F32x4 = wf_splat4(1.0 as f32)
    var i: i32 = 0
    while !(i >= n_sh) {
        var visit_fast_sh: bool = false
        var visit_tr_done: bool = false
        let sh: usize = sh_q + i as i64 as usize * layout.WF_SHADOW_ITEM_SIZE
        let pid: i32 = mem.load_i32(sh + layout.WF_SHADOW_ITEM_PATH_ID)
        let lro0: rec.Vec3f = codec.read_vec3f(sh + layout.WF_SHADOW_ITEM_ORIGIN)
        let lrd0: rec.Vec3f = codec.read_vec3f(sh + layout.WF_SHADOW_ITEM_DIRECTION)
        let ltm0: f32 = mem.load_f32(sh + layout.WF_SHADOW_ITEM_TIME)
        let lmed0: i32 = mem.load_i32(sh + layout.WF_SHADOW_ITEM_MEDIUM)
        let Ld_num: rec.F32x4 = codec.read_f32x4(sh + layout.WF_SHADOW_ITEM_NUMERATOR)
        let r_p: rec.F32x4 = codec.read_f32x4(sh + layout.WF_SHADOW_ITEM_RU)
        let p_light: f32 = mem.load_f32(sh + layout.WF_SHADOW_ITEM_TOTAL_LIGHT_PDF)
        let scat_pdf: f32 = mem.load_f32(sh + layout.WF_SHADOW_ITEM_SCATTERING_PDF)
        let is_dl_i: i32 = mem.load_i32(sh + layout.WF_SHADOW_ITEM_IS_DELTA)
        let st: usize = states + pid as i64 as usize * layout.WF_PATH_STATE_SIZE
        let ray_time = mem.load_f32(st + layout.WF_PATH_STATE_TIME)
        let L_p: usize = st + layout.WF_PATH_STATE_RADIANCE
        let swl: rec.SampledWavelengths = codec.read_sampled_wavelengths(st + layout.WF_PATH_STATE_WAVELENGTHS)
        let lams: rec.F32x4 = swl.lambda
        var T_fin: rec.F32x4 = rec.zero_f32x4()
        var rl_f0: rec.F32x4 = rec.zero_f32x4()
        var ru_f0: rec.F32x4 = rec.zero_f32x4()
        if has_media {
            if (lmed0 < 0) && no_iface {
                visit_fast_sh = true
            } else {
                var lro: rec.Vec3f = lro0
                var lrd: rec.Vec3f = lrd0
                var lmed: i32 = lmed0
                let ltm: f32 = ltm0
                var T_ray: rec.F32x4 = one4
                var rl_t: rec.F32x4 = one4
                var ru_t: rec.F32x4 = one4
                var rng_ok: bool = false
                var exit_tr_loop: i32 = 0
                loop {
                    let dsize = media.medium_direction_size(lrd)
                    if !(dsize > 0.0 as f32) {
                        T_fin = T_ray
                        rl_f0 = rl_t
                        ru_f0 = ru_t
                        exit_tr_loop = 0
                        break
                    }
                    let shit: i32 = bvh.bvh_intersect_at(bvh_2, lro, lrd, ltm, s_si, ray_time)
                    let is_shit: bool = shit != 0
                    if is_shit {
                        let sm_id: i32 = mem.load_i32(s_si + layout.SURFACE_INTERACTION_MATERIAL)
                        let smok0: bool = mats != 0
                        let smok1: bool = sm_id >= 0
                        let smok2: bool = sm_id < n_mats
                        if (smok0 && smok1) && smok2 {
                            let smk: i32 = mem.load_i32(mats + sm_id as i64 as usize * layout.PBRT_MATERIAL_SIZE)
                            if smk != 6 {
                                exit_tr_loop = 1
                                break
                            }
                        }
                    }
                    let hmed0: bool = lmed >= 0
                    var T_after_med: rec.F32x4 = rec.zero_f32x4()
                    var rl_after_med: rec.F32x4 = rec.zero_f32x4()
                    var ru_after_med: rec.F32x4 = rec.zero_f32x4()
                    var rng_after_med: bool = false
                    if has_media && (hmed0 && (lmed < n_media)) {
                        if !rng_ok {
                            // The path state may already have advanced to the next bounce.
                            let depth = mem.load_i32(sh + layout.WF_SHADOW_ITEM_DEPTH)
                            let px = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_X)
                            let py = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_Y)
                            let seed = mem.load_i32(sc + layout.PBRT_SCENE_OPTIONS_SEED)
                            sampling.seed_shadow_rng(rng, lro0, lrd0, px, py, sample_index, depth, seed)
                        }
                        var end = ltm
                        if is_shit {
                            let hit = codec.read_vec3f(s_si + layout.SURFACE_INTERACTION_P)
                            end = media.shadow_boundary_parameter(lro, lrd, hit)
                        }
                        let segment = media.normalize_majorant_ray(lrd, end)
                        let lrd_u = segment.d
                        let seg_tmax = segment.t_max
                        let med_ptr: usize = media_2 + lmed as i64 as usize * layout.PBRT_MEDIUM_SIZE
                        let sh_cached_med: i32 = mem.load_i32(tile_acc_med)
                        if lmed != sh_cached_med {
                            media.medium_nvdb_accs_init(med_ptr, tile_acc_d, tile_acc_t)
                            mem.store_i32(tile_acc_med, lmed)
                        }
                        var visit_rt_gen_init: bool = false
                        let rt_tmax0: f32 = wf_spec4_max(T_ray)
                        if rt_tmax0 > 0.0 as f32 {
                            let rt_ach: i32 = media.medium_nvdb_ratio_track(med_ptr, lro, lrd_u, seg_tmax, tile_acc_d, rng, T_ray, rl_t, ru_t, rt_tr_a, rt_ru_a)
                            if rt_ach != 0 {
                                let Tr_ach = codec.read_f32x4(rt_tr_a)
                                if spectrum.spec_is_black(Tr_ach) != 0 {
                                    exit_tr_loop = 1
                                    break
                                }
                                let ru_ach = codec.read_f32x4(rt_ru_a)
                                T_after_med = Tr_ach
                                rl_after_med = rl_t
                                ru_after_med = ru_ach
                                rng_after_med = true
                            } else {
                                visit_rt_gen_init = true
                            }
                        } else {
                            visit_rt_gen_init = true
                        }
                        if visit_rt_gen_init {
                            media.medium_iter_init_cached(med_ptr, lro, lrd_u, seg_tmax, lams, iter, mcache, 0)
                            let u_rt0: f32 = film_camera.rng_uniform_f32(rng)
                            var Tm_s: rec.F32x4 = one4
                            var Tr_s: rec.F32x4 = T_ray
                            var rl_s: rec.F32x4 = rl_t
                            var ru_s: rec.F32x4 = ru_t
                            var urt_s: f32 = u_rt0
                            var exit_rt_seg: i32 = 0
                            loop {
                                let seg: rec.MajorantSeg = media.medium_iter_next(iter)
                                let st0: f32 = seg.t_min
                                let st1: f32 = seg.t_max
                                let smaj: rec.F32x4 = seg.sigma_maj
                                if seg.valid == 0 {
                                    exit_rt_seg = 0
                                    break
                                }
                                let mj0: f32 = smaj.x
                                if mj0 <= 0.0 as f32 {
                                    let ez: rec.F32x4 = wf_exp_neg_dt(smaj, st1 - st0)
                                    let Tm_zc: rec.F32x4 = vec.fmul_f32x4(Tm_s, ez)
                                    Tm_s = Tm_zc
                                    continue
                                }
                                var tc: f32 = st0
                                var Tm_in: rec.F32x4 = Tm_s
                                var Tr_in: rec.F32x4 = Tr_s
                                var rl_in: rec.F32x4 = rl_s
                                var ru_in: rec.F32x4 = ru_s
                                var uin: f32 = urt_s
                                var urt_n: f32 = 0.0
                                var exit_rt_in: i32 = 0
                                loop {
                                    let dt: f32 = sampling.sample_exponential(uin, mj0)
                                    let tn: f32 = tc + dt
                                    urt_n = film_camera.rng_uniform_f32(rng)
                                    if !(tn < st1) {
                                        exit_rt_in = 0
                                        break
                                    }
                                    let rt_mp = media.medium_sample_point_ray(med_ptr, lro, lrd_u, tn, lams, tile_acc_d, tile_acc_t, mcache)
                                    let sn: rec.F32x4 = spectrum.spec_clamp_zero(vec.fsub_f32x4(vec.fsub_f32x4(smaj, rt_mp.sigma_a), rt_mp.sigma_s))
                                    let ea: rec.F32x4 = wf_exp_neg_dt(smaj, tn - tc)
                                    let Tm_h: rec.F32x4 = vec.fmul_f32x4(Tm_in, ea)
                                    let prt: f32 = Tm_h.x * mj0
                                    if !(prt > 0.0 as f32) {
                                        exit_rt_in = 1
                                        break
                                    }
                                    let vprt: rec.F32x4 = wf_splat4(prt)
                                    let tmsn: rec.F32x4 = vec.fmul_f32x4(Tm_h, sn)
                                    let tmmj: rec.F32x4 = vec.fmul_f32x4(Tm_h, smaj)
                                    let rsn: rec.F32x4 = vec.fdiv_f32x4(tmsn, vprt)
                                    let rmj: rec.F32x4 = vec.fdiv_f32x4(tmmj, vprt)
                                    let Tr_up: rec.F32x4 = vec.fmul_f32x4(Tr_in, rsn)
                                    let rl_up_g: rec.F32x4 = vec.fmul_f32x4(rl_in, rmj)
                                    let ru_up_g: rec.F32x4 = vec.fmul_f32x4(ru_in, rsn)
                                    let avgr: f32 = spectrum.spec_avg(vec.fadd_f32x4(rl_up_g, ru_up_g))
                                    if !(avgr > 0.0 as f32) {
                                        exit_rt_in = 1
                                        break
                                    }
                                    let trm: f32 = wf_spec4_max(Tr_up)
                                    var Tr_rr: rec.F32x4 = rec.zero_f32x4()
                                    if (trm / avgr) < 0.05 as f32 {
                                        let urr: f32 = film_camera.rng_uniform_f32(rng)
                                        if urr < 0.75 as f32 {
                                            exit_rt_in = 1
                                            break
                                        }
                                        let v4s: rec.F32x4 = wf_splat4(4.0 as f32)
                                        let Tr_sc: rec.F32x4 = vec.fmul_f32x4(Tr_up, v4s)
                                        Tr_rr = Tr_sc
                                    } else {
                                        Tr_rr = Tr_up
                                    }
                                    let tbr: i32 = spectrum.spec_is_black(Tr_rr)
                                    if tbr != 0 {
                                        exit_rt_in = 1
                                        break
                                    }
                                    tc = tn
                                    Tm_in = one4
                                    Tr_in = Tr_rr
                                    rl_in = rl_up_g
                                    ru_in = ru_up_g
                                    uin = urt_n
                                }
                                if exit_rt_in != 0 {
                                    exit_rt_seg = 1
                                    break
                                }
                                let ee: rec.F32x4 = wf_exp_neg_dt(smaj, st1 - tc)
                                let Tm_end_c: rec.F32x4 = vec.fmul_f32x4(Tm_in, ee)
                                Tm_s = Tm_end_c
                                Tr_s = Tr_in
                                rl_s = rl_in
                                ru_s = ru_in
                                urt_s = urt_n
                            }
                            if exit_rt_seg != 0 {
                                exit_tr_loop = 1
                                break
                            }
                            let tmf0: f32 = Tm_s.x
                            if !(tmf0 > 0.0 as f32) {
                                exit_tr_loop = 1
                                break
                            }
                            let vtmf: rec.F32x4 = wf_splat4(tmf0)
                            let trat: rec.F32x4 = vec.fdiv_f32x4(Tm_s, vtmf)
                            let Tr_fm: rec.F32x4 = vec.fmul_f32x4(Tr_s, trat)
                            let rl_fm: rec.F32x4 = vec.fmul_f32x4(rl_s, trat)
                            let ru_fm: rec.F32x4 = vec.fmul_f32x4(ru_s, trat)
                            T_after_med = Tr_fm
                            rl_after_med = rl_fm
                            ru_after_med = ru_fm
                            rng_after_med = true
                        }
                    } else {
                        T_after_med = T_ray
                        rl_after_med = rl_t
                        ru_after_med = ru_t
                        rng_after_med = rng_ok
                    }
                    let tbm: i32 = spectrum.spec_is_black(T_after_med)
                    if tbm != 0 {
                        exit_tr_loop = 1
                        break
                    }
                    if !is_shit {
                        T_fin = T_after_med
                        rl_f0 = rl_after_med
                        ru_f0 = ru_after_med
                        exit_tr_loop = 0
                        break
                    }
                    // Keep the clipped endpoint fixed across null interfaces.
                    let target = ray_interaction.ray_at(lro0, lrd0, ltm0)
                    let nr_sh = shadow_continue(s_si, target, lmed)
                    let lro_n: rec.Vec3f = nr_sh.origin
                    let lrd_n: rec.Vec3f = nr_sh.direction
                    let lmed_n: i32 = nr_sh.medium
                    lro = lro_n
                    lrd = lrd_n
                    lmed = lmed_n
                    T_ray = T_after_med
                    rl_t = rl_after_med
                    ru_t = ru_after_med
                    rng_ok = rng_after_med
                }
                if exit_tr_loop == 0 {
                    visit_tr_done = true
                }
            }
        } else {
            visit_fast_sh = true
        }
        if visit_fast_sh {
            var occ: i32 = 0
            if no_iface {
                let occ_b: i32 = bvh.bvh_intersect_p_at(bvh_2, lro0, lrd0, ltm0, ray_time)
                occ = occ_b
            } else {
                let occ_i: i32 = bdpt.shadow_occluded_ex(sc, lro0, lrd0, ltm0, has_iface, ray_time)
                occ = occ_i
            }
            if occ == 0 {
                T_fin = one4
                rl_f0 = one4
                ru_f0 = one4
                visit_tr_done = true
            }
        }
        if visit_tr_done {
            let vpl: rec.F32x4 = wf_splat4(p_light)
            let vsp: rec.F32x4 = wf_splat4(scat_pdf)
            let rl_f: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(r_p, vpl), rl_f0)
            let ru_f: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(r_p, vsp), ru_f0)
            let is_dl: bool = is_dl_i != 0
            let mvec: rec.F32x4 = if is_dl { rl_f } else { vec.fadd_f32x4(rl_f, ru_f) }
            let den: f32 = spectrum.spec_avg(mvec)
            if den > 0.0 as f32 {
                let ld_c = shadow_weight(Ld_num, T_fin, den, !has_media && no_iface)
                let L_old: rec.F32x4 = codec.read_f32x4(L_p)
                codec.write_f32x4(L_p, vec.fadd_f32x4(L_old, ld_c))
            }
        }
        let i1: i32 = i + 1
        i = i1
    }
}

fn wf_stage_update_film(sc: usize, states: usize, n_paths: i32) {
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let ir_p: usize = film + layout.PBRT_FILM_IMAGING_RATIO
    let mc_p: usize = film + layout.PBRT_FILM_MAX_COMPONENT
    let fw_i: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let fh_i: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let film_pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    if film_pix == 0 {
        return
    }
    let ir_raw: f32 = mem.load_f32(ir_p)
    let ir: f32 = if ir_raw > 0.0 as f32 { ir_raw } else { 1.0 as f32 }
    let mc: f32 = mem.load_f32(mc_p)
    let sensor_lut: usize = film_camera.film_sensor_lut(film)
    let fw64: i64 = fw_i as u32 as i64
    var i: i32 = 0
    while !(i >= n_paths) {
        let st: usize = states + i as i64 as usize * layout.WF_PATH_STATE_SIZE
        let px: i32 = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_X)
        let py: i32 = mem.load_i32(st + layout.WF_PATH_STATE_PIXEL_Y)
        let x_ok: bool = px as u32 < fw_i as u32
        let in_b_e: bool = x_ok && (py as u32 < fh_i as u32)
        if in_b_e {
            let fw: f32 = mem.load_f32(st + layout.WF_PATH_STATE_FILTER_WEIGHT)
            let swl: rec.SampledWavelengths = codec.read_sampled_wavelengths(st + layout.WF_PATH_STATE_WAVELENGTHS)
            let L0: rec.F32x4 = codec.read_f32x4(st + layout.WF_PATH_STATE_RADIANCE)
            let w_cam: f32 = mem.load_f32(st + layout.WF_PATH_STATE_CAMERA_WEIGHT)
            let vw_cam: rec.F32x4 = wf_splat4(w_cam)
            let L: rec.F32x4 = vec.fmul_f32x4(L0, vw_cam)
            let cell: usize = film_pix + ((py as u32 as i64 * fw64) + px as u32 as i64) as usize * 32
            let old_v: rec.F64x4 = codec.read_f64x4(cell)
            gbuffer.gbuffer_add(film, st + layout.WF_PATH_STATE_VISIBLE, px, py, sensor_lut, L, swl, fw, ir, mc)
            film_aux.spectral_sample(film, px, py, L, swl, fw)
            let new_v: rec.F64x4 = film_camera.film_accum_sample(old_v, sensor_lut, L, swl, fw, ir, mc)
            codec.write_f64x4(cell, new_v)
        }
        let i1: i32 = i + 1
        i = i1
    }
}

fn wf_align64(v: i64) -> i64 {
    return (v + 63) & - 64
}

fn wf_pool_worker(wstart: i64, wend: i64, tid: i32, vctx: usize) {
    let n_med_a: usize = mem.stack(4, 4)
    let n_miss_a: usize = mem.stack(4, 4)
    let n_hit_a: usize = mem.stack(4, 4)
    let n_sh_a: usize = mem.stack(4, 4)
    let n_next_a: usize = mem.stack(4, 4)
    let n_rays0_a: usize = mem.stack(4, 4)
    let tile_acc_d: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let tile_acc_t: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let tile_acc_med: usize = mem.stack(4, 4)
    mem.store_i32(tile_acc_med, -1)
    let sc: usize = mem.load_usize(vctx + layout.WF_POOL_CTX_SCENE)
    let has_iface: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_HAS_INTERFACE)
    let fx0: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_X0)
    let fy0: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_Y0)
    let fx1: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_X1)
    let fy1: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_Y1)
    let tile_sz: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_TILE_SIZE)
    let ntx: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_HORIZONTAL_TILES)
    let total_tiles: i32 = mem.load_i32(vctx + layout.WF_POOL_CTX_TOTAL_TILES)
    let next_tile_p: usize = mem.load_usize(vctx + layout.WF_POOL_CTX_NEXT_TILE)
    let cam_md: usize = vctx + layout.WF_POOL_CTX_CAMERA_DIFFERENTIALS
    let diff_scale: f32 = mem.load_f32(vctx + layout.WF_POOL_CTX_DIFFERENTIAL_SCALE)
    let peek: i32 = mem.atomic_load_i32(next_tile_p)
    if peek >= total_tiles {
        return
    }
    let ts64: i64 = tile_sz as u32 as i64
    let cap64: i64 = ts64 * ts64
    let raw_st: i64 = cap64 * layout.WF_PATH_STATE_SIZE as i64
    let raw_rq: i64 = cap64 * layout.WF_RAY_ITEM_SIZE as i64
    let raw_hq: i64 = cap64 * layout.WF_HIT_ITEM_SIZE as i64
    let raw_mq: i64 = cap64 * 4
    let stride = dimensions_per_bounce(sc)
    // A rough subsurface boundary can enqueue direct light at both entry
    // and exit during one iteration, but only one continuation.
    let shadows_per_ray: i64 = if stride == 10 { 2 } else { 1 }
    let raw_sq = cap64 * shadows_per_ray * layout.WF_SHADOW_ITEM_SIZE as i64
    let sz_st: i64 = wf_align64(raw_st)
    let sz_rq: i64 = wf_align64(raw_rq)
    let sz_hq: i64 = wf_align64(raw_hq)
    let sz_mq: i64 = wf_align64(raw_mq)
    let sz_sq: i64 = wf_align64(raw_sq)
    let off_rq0: i64 = 0 + sz_st
    let off_rq1: i64 = off_rq0 + sz_rq
    let off_med: i64 = off_rq1 + sz_rq
    let off_hit: i64 = off_med + sz_hq
    let off_mis: i64 = off_hit + sz_hq
    let off_sh: i64 = off_mis + sz_mq
    let slab_sz: i64 = off_sh + sz_sq
    let slab: usize = ffi.lml_alloc_zero_with_hugepage_hint(slab_sz)
    if slab == 0 {
        return
    }
    let ray_q0: usize = slab + off_rq0 as usize
    let ray_q1: usize = slab + off_rq1 as usize
    let med_q: usize = slab + off_med as usize
    let hit_q: usize = slab + off_hit as usize
    let miss_q: usize = slab + off_mis as usize
    let sh_q: usize = slab + off_sh as usize
    let film_w: usize = sc + layout.PBRT_SCENE_FILM
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    let fw_sr: i32 = mem.load_i32(film_w + layout.PBRT_FILM_WIDTH)
    let fh_sr: i32 = mem.load_i32(film_w + layout.PBRT_FILM_HEIGHT)
    var si_idx: i64 = 0
    while !(si_idx >= cap64) {
        let samp_init: usize = (slab + si_idx as usize * layout.WF_PATH_STATE_SIZE) + layout.WF_PATH_STATE_SAMPLER
        scene.scene_init_sampler(sc, samp_init, sk, spp, seed)
        film_camera.sampler_set_resolution(samp_init, fw_sr, fh_sr)
        let si_next: i64 = si_idx + 1
        si_idx = si_next
    }
    loop {
        let tidx: i32 = mem.atomic_fetch_add_i32(next_tile_p, 1)
        if tidx >= total_tiles {
            break
        }
        let ty: i32 = tidx / ntx
        let dx0: i32 = (tidx % ntx) * tile_sz
        let dy0: i32 = ty * tile_sz
        let bx0: i32 = fx0 + dx0
        let by0: i32 = fy0 + dy0
        let bx1_r: i32 = bx0 + tile_sz
        let by1_r: i32 = by0 + tile_sz
        let bx1_gt: bool = bx1_r > fx1
        let by1_gt: bool = by1_r > fy1
        let bx1: i32 = if bx1_gt { fx1 } else { bx1_r }
        let by1: i32 = if by1_gt { fy1 } else { by1_r }
        var s_idx: i32 = 0
        while !(s_idx >= spp) {
            let n_states: i32 = wf_stage_gen_rays(sc, bx0, by0, bx1, by1, s_idx, slab, ray_q0, n_rays0_a)
            let n_rays0: i32 = mem.load_i32(n_rays0_a)
            var cur_q: usize = ray_q0
            var nxt_q: usize = ray_q1
            var n_cur: i32 = n_rays0
            while n_cur > 0 {
                mem.store_i32(n_med_a, 0)
                mem.store_i32(n_miss_a, 0)
                mem.store_i32(n_hit_a, 0)
                mem.store_i32(n_sh_a, 0)
                mem.store_i32(n_next_a, 0)
                wf_stage_intersect(sc, slab, cur_q, n_cur, med_q, n_med_a, miss_q, n_miss_a, hit_q, n_hit_a)
                let n_med: i32 = mem.load_i32(n_med_a)
                if n_med > 0 {
                    wf_stage_sample_medium(sc, slab, s_idx, stride, med_q, n_med, miss_q, n_miss_a, hit_q, n_hit_a, sh_q, n_sh_a, nxt_q, n_next_a, tile_acc_d, tile_acc_t, tile_acc_med)
                }
                let n_miss: i32 = mem.load_i32(n_miss_a)
                if n_miss > 0 {
                    wf_stage_eval_miss(sc, slab, miss_q, n_miss)
                }
                let n_hit: i32 = mem.load_i32(n_hit_a)
                if n_hit > 0 {
                    wf_stage_eval_materials(sc, slab, s_idx, stride, hit_q, n_hit, sh_q, n_sh_a, nxt_q, n_next_a, diff_scale, cam_md)
                }
                let n_sh: i32 = mem.load_i32(n_sh_a)
                if n_sh > 0 {
                    wf_stage_trace_shadows(sc, slab, s_idx, sh_q, n_sh, has_iface, tile_acc_d, tile_acc_t, tile_acc_med)
                }
                let n_nxt: i32 = mem.load_i32(n_next_a)
                n_cur = n_nxt
                let prev_1: usize = cur_q
                cur_q = nxt_q
                nxt_q = prev_1
            }
            wf_stage_update_film(sc, slab, n_states)
            let s1: i32 = s_idx + 1
            s_idx = s1
        }
    }
    ffi.lml_free(slab)
}

pub fn render_wavefront_film(sc: usize) {
    let ctx: usize = mem.stack(layout.WF_POOL_CTX_SIZE, 8)
    let next_tile: usize = mem.stack(4, 64)
    mem.store_i32(next_tile, 0)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let fw: i32 = x1 - x0
    let fh: i32 = y1 - y0
    let w_ok: bool = fw > 0
    if !(w_ok && (fh > 0)) {
        return
    }
    let tile_sz: i32 = 0 + 8
    let fw_p: i32 = fw + 7
    let fh_p: i32 = fh + 7
    let ntx: i32 = fw_p / 8
    let total_tiles: i32 = ntx * (fh_p / 8)
    let hi: i32 = bdpt.scene_has_interface(sc)
    // Keep full sphere differentials at null interfaces. The normal computed
    // from them offsets the next origin, which is part of the medium RNG key.
    mem.store_usize(ctx + layout.WF_POOL_CTX_SCENE, sc)
    mem.store_i32(ctx + layout.WF_POOL_CTX_HAS_INTERFACE, hi)
    mem.store_i32(ctx + layout.WF_POOL_CTX_X0, x0)
    mem.store_i32(ctx + layout.WF_POOL_CTX_Y0, y0)
    mem.store_i32(ctx + layout.WF_POOL_CTX_X1, x1)
    mem.store_i32(ctx + layout.WF_POOL_CTX_Y1, y1)
    mem.store_i32(ctx + layout.WF_POOL_CTX_TILE_SIZE, tile_sz)
    mem.store_i32(ctx + layout.WF_POOL_CTX_HORIZONTAL_TILES, ntx)
    mem.store_i32(ctx + layout.WF_POOL_CTX_TOTAL_TILES, total_tiles)
    mem.store_usize(ctx + layout.WF_POOL_CTX_NEXT_TILE, next_tile)
    let spp_wfr: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let ds_sampled: f32 = film_camera.camera_diff_scale(spp_wfr)
    let fixed_pixel: bool = scene.scene_jitter_disabled(sc, 1)
    let ds_wfr: f32 = if fixed_pixel { 1.0 as f32 } else { ds_sampled }
    mem.store_f32(ctx + layout.WF_POOL_CTX_DIFFERENTIAL_SCALE, ds_wfr)
    film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, ctx + layout.WF_POOL_CTX_CAMERA_DIFFERENTIALS)
    let nt_pool: i32 = ffi.lml_parallel_num_threads()
    let nw_i: i32 = if nt_pool < total_tiles { nt_pool } else { total_tiles }
    ffi.lml_parallel_for(0, (if nw_i > 0 { nw_i } else { 1 }) as i64, 1, mem.function(wf_pool_worker), ctx)
}

pub fn render_wavefront(sc: usize, out_override: usize) -> i32 {
    let t0: i64 = ffi.lml_time_monotonic_ns()
    render_wavefront_film(sc)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    image.exr_set_default_render_time_sec(((t1 - t0) as f64 * 1e-9) as f32)
    let wok: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return wok
}
