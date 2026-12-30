use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.diffuse
use integrators.footprint
use formats.image
use integrators.bdpt
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.bvh
use render.bxdf
use render.film_aux
use render.film_camera
use render.light_setup
use render.lights
use render.materials
use render.ray_interaction
use scene.scene
use std.native as mem

fn ao_safe_fptosi_clamped(v: f32, lo: f32, hi: f32) -> i32 {
    let v1: f32 = if v >= lo { v } else { lo }
    let v2: f32 = if v1 <= hi { v1 } else { hi }
    return v2 as i32
}

fn ao_correct_shading_normal(wo: rec.Vec3f, wi: rec.Vec3f, ng: rec.Vec3f, ns: rec.Vec3f) -> f32 {
    let won: f32 = linalg_shims.abs_dot_normal(wo, ns)
    let wig: f32 = linalg_shims.abs_dot_normal(wi, ng)
    let wog: f32 = linalg_shims.abs_dot_normal(wo, ng)
    let win: f32 = linalg_shims.abs_dot_normal(wi, ns)
    let num: f32 = won * wig
    let den: f32 = wog * win
    let ok_value: bool = den > 0.0 as f32
    let r: f32 = if ok_value { num / den } else { 0.0 as f32 }
    return r
}

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

// Only a textured mix needs a footprint. Recover neighboring rays from
// the original camera sample without consuming another sample dimension.
fn ao_mix_diffs(sc: usize, si: usize, ray: rec.Ray, pf: rec.Vec2f, cs: rec.CameraSample) -> rec.TextureDiffs {
    let cam = sc + layout.PBRT_SCENE_CAMERA
    let spp = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let scale = if scene.scene_jitter_disabled(sc, 1) { 1.0 as f32 } else { film_camera.camera_diff_scale(spp) }
    let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 8)
    film_camera.camera_ray_diffs(cam, pf, cs.lens, cs.time, scale, ray.origin, ray.direction, diff)
    let projected = film_camera.project_ray_diffs(si, diff)
    if projected.flag { return projected.value }
    let md = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 8)
    film_camera.camera_find_min_diffs(cam, md)
    return film_camera.si_texture_diffs_approx(cam, ray.time, md, scale, si)
}

fn ao_li(sc: usize, ray0: rec.Ray, swl_p: usize, samp: usize, il: usize, scale: f32, pf: rec.Vec2f, cs: rec.CameraSample) -> rec.F32x4 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let lams: rec.F32x4 = codec.read_f32x4(swl_p + layout.SAMPLED_WAVELENGTHS_LAMBDA)
    let ro0: rec.Vec3f = ray0.origin
    let rd0: rec.Vec3f = ray0.direction
    let rd_lsq: f32 = linalg_shims.vec3_len_sq(rd0)
    if !(rd_lsq > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let extra_i: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
    let extra_f: f32 = mem.load_f32(sc + layout.PBRT_SCENE_EXTRA_FLOAT)
    let max_dist: f32 = if extra_f > 0.0 as f32 { extra_f } else { mem.f32_from_bits(0x7f800000) }
    let use_cos: bool = extra_i == 0
    var ro: rec.Vec3f = ro0
    var exit_retry: i32 = 0
    loop {
        let hit: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd0, mem.f32_from_bits(0x7f800000), si, ray0.time)
        if hit == 0 {
            exit_retry = 0
            break
        }
        let mat_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let mok0: bool = mats != 0
        let mok1: bool = mat_id >= 0
        let mok2: bool = mat_id < n_mats
        if (mok0 && mok1) && mok2 {
            let mk: i32 = mem.load_i32(mats + mat_id as i64 as usize * layout.PBRT_MATERIAL_SIZE)
            // Ordinary surfaces never call GetBSDF, even with --force-diffuse.
            if mk == 9 {
                let textures = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
                let uv = if textures != 0 { ao_mix_diffs(sc, si, ray0, pf, cs) } else { rec.zero_texture_diffs() }
                let id = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id, textures, si, uv)
                if id >= 0 && id < n_mats {
                    let mp = mats + id as usize * layout.PBRT_MATERIAL_SIZE
                    if mem.load_i32(mp) != 6 {
                        // Only the sampler and wavelength changes affect AO.
                        if (mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS) & 65280) != 0 {
                            spectrum.swl_terminate_secondary_ptr(swl_p)
                        }
                        if diffuse.enabled(sc) {
                            film_camera.sampler_get_1d(samp)
                            film_camera.sampler_get_2d(samp)
                        }
                        exit_retry = 1
                        break
                    }
                }
            } else if mk != 6 {
                exit_retry = 1
                break
            }
        }
        let iray: rec.Ray = ray_interaction.spawn_ray(si, rd0)
        let iro: rec.Vec3f = iray.origin
        ro = iro
    }
    if exit_retry == 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let ng: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let n = if linalg_shims.dot_normal(rd0, ng) > 0.0 { linalg_shims.vec3_neg(ng) } else { ng }
    let u: rec.Vec2f = film_camera.sampler_get_2d(samp)
    var wi_loc: rec.Vec3f = rec.zero_vec3f()
    var pdf: f32 = 0.0
    if use_cos {
        let wi_c: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
        let awzc: f32 = ffi.fabs_f32(wi_c.z)
        let pdf_c: f32 = sampling.cosine_hemisphere_pdf(awzc)
        wi_loc = wi_c
        pdf = pdf_c
    } else {
        let wi_u: rec.Vec3f = sampling.sample_uniform_hemisphere(u)
        wi_loc = wi_u
        pdf = 0.15915494 as f32
    }
    if !(pdf > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let fr: rec.Frame = linalg_shims.frame_from_unit_z(n)
    let wi: rec.Vec3f = linalg_shims.frame_from_local(fr, wi_loc)
    let ao_ray: rec.Ray = ray_interaction.spawn_ray(si, wi)
    let occ: i32 = bvh.bvh_intersect_p_at(bvh_2, ao_ray.origin, ao_ray.direction, max_dist, ray0.time)
    if occ != 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let cos_t: f32 = linalg_shims.dot_normal(wi, n)
    let illuminant = spectrum.densely_sampled_eval4(il, lams)
    let scaled = vec.fmul_f32x4(splat4(scale), illuminant)
    let weighted = vec.fmul_f32x4(scaled, splat4(cos_t))
    return vec.fdiv_f32x4(weighted, splat4(3.1415927 as f32 * pdf))
}

fn ao_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, ctx: usize) {
    let sc = mem.load_usize(ctx)
    let il = mem.load_usize(ctx + 8)
    let scale = mem.load_f32(ctx + 16)
    let swl_p = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 32)
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let w_cam_a: usize = mem.stack(4, 4)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let flt: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    let fw_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let fh_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let ir_raw: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir: f32 = if ir_raw > 0.0 as f32 { ir_raw } else { 1.0 as f32 }
    let mc: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let film_pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let sensor_lut: usize = film_camera.film_sensor_lut(film)
    let has_pix: bool = film_pix != 0
    let fw64: i64 = fw_sr as u32 as i64
    scene.scene_init_sampler(sc, samp, sk, spp, seed)
    film_camera.sampler_set_resolution(samp, fw_sr, fh_sr)
    var py: i32 = y0
    while !(py >= y1) {
        let pyf: f32 = py as f32
        let y_ge0: bool = py >= 0
        let y_ok: bool = (y_ge0 && (py < fh_sr)) && has_pix
        let row_off: i64 = py as u32 as i64 * fw64
        var px: i32 = x0
        while !(px >= x1) {
            let pxf: f32 = px as f32
            let x_ge0: bool = px >= 0
            let pix_ok_e: bool = y_ok && (x_ge0 && (px < fw_sr))
            var s: i32 = 0
            var acc: rec.F64x4 = rec.zero_f64x4()
            var cell_p: usize = 0
            if pix_ok_e {
                let pix_cell: usize = film_pix + (row_off + px as u32 as i64) as usize * 32
                let acc_init: rec.F64x4 = codec.read_f64x4(pix_cell)
                s = 0
                acc = acc_init
                cell_p = pix_cell
            } else {
                s = 0
                acc = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
                cell_p = 0
            }
            while !(s >= spp) {
                film_camera.sampler_start_pixel(samp, px, py, s, 0)
                let sampled_lam: f32 = film_camera.sampler_get_1d(samp)
                let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
                let u_lam: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
                let swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lam)
                codec.write_sampled_wavelengths(swl_p, swl)
                let cs_sample: rec.CameraSample = scene.scene_camera_sample(sc, samp, flt)
                let foff: rec.Vec2f = cs_sample.offset
                let fw: f32 = cs_sample.weight
                let fx: f32 = (pxf + foff.x) + 0.5 as f32
                let fy: f32 = (pyf + foff.y) + 0.5 as f32
                let pf0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
                let pf: rec.Vec2f = vec.with_vec2f_1(pf0, fy)
                let ray: rec.Ray = film_camera.camera_generate_ray_weighted(cam, pf, cs_sample.lens, cs_sample.time, w_cam_a)
                let w_cam: f32 = mem.load_f32(w_cam_a)
                var L: rec.F32x4 = rec.zero_f32x4()
                if w_cam > 0.0 as f32 {
                    let L0: rec.F32x4 = ao_li(sc, ray, swl_p, samp, il, scale, pf, cs_sample)
                    let vw_cam: rec.F32x4 = splat4(w_cam)
                    let L_scaled: rec.F32x4 = vec.fmul_f32x4(L0, vw_cam)
                    L = L_scaled
                } else {
                    L = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                var acc_next: rec.F64x4 = rec.zero_f64x4()
                if pix_ok_e {
                    let swl_out = codec.read_sampled_wavelengths(swl_p)
                    film_aux.spectral_sample(film, px, py, L, swl_out, fw)
                    let acc_new: rec.F64x4 = film_camera.film_accum_sample(acc, sensor_lut, L, swl_out, fw, ir, mc)
                    acc_next = acc_new
                } else {
                    acc_next = acc
                }
                let s1: i32 = s + 1
                s = s1
                acc = acc_next
            }
            if pix_ok_e {
                codec.write_f64x4(cell_p, acc)
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
}

pub fn render_ao_film(sc: usize) -> f32 {
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    // Compute the normalization of the output color space once per render.
    let cs = spectrum.rgb_source_space(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE)
    let scale = 1.0 as f32 / spectrum.colorspace_illuminant_photometric(cs)
    let ctx = mem.stack(24, 8)
    mem.store_usize(ctx, sc)
    mem.store_usize(ctx + 8, mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT))
    mem.store_f32(ctx + 16, scale)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(ao_tile_worker), ctx)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sec)
    return sec
}

pub fn render_ao(sc: usize, out_override: usize) -> i32 {
    render_ao_film(sc)
    let ok_value: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return ok_value
}

fn simplepath_li_ex(sc: usize, ray0: rec.Ray, swl: rec.SampledWavelengths, samp: usize, ray_diff: usize, cam_md: usize, scale: f32) -> rec.F32x4 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let stmax_a: usize = mem.stack(4, 4)
    let light_n: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let light_err: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let projected: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    let cam_li: usize = sc + layout.PBRT_SCENE_CAMERA
    let has_rd: bool = ray_diff != 0
    let lams: rec.F32x4 = swl.lambda
    let ro0: rec.Vec3f = ray0.origin
    let rd0: rec.Vec3f = ray0.direction
    let rd_lsq: f32 = linalg_shims.vec3_len_sq(rd0)
    if !(rd_lsq > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let ei: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let b0_i: i32 = ei & 1
    let b1_i: i32 = ei & 2
    let sample_lights: bool = b0_i == 0
    let sample_bsdf: bool = b1_i == 0
    let not_sl: bool = !sample_lights
    let one4: rec.F32x4 = splat4(1.0 as f32)
    var depth: i32 = 0
    var live: bool = has_rd
    var L: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    var beta: rec.F32x4 = one4
    var spec_b: i32 = 1
    var ro: rec.Vec3f = ro0
    var rd: rec.Vec3f = rd0
    var exit_bounce_loop: i32 = 0
    var L_after_emit: rec.F32x4 = rec.zero_f32x4()
    var L_after_nee: rec.F32x4 = rec.zero_f32x4()
    loop {
        let b_blk: i32 = spectrum.spec_is_black(beta)
        if b_blk != 0 {
            exit_bounce_loop = 0
            break
        }
        let hit: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si, ray0.time)
        if hit == 0 {
            exit_bounce_loop = 1
            break
        }
        let si_p: rec.Vec3f = codec.read_vec3f(si)
        // v4 uses the original ray for this BSDF sample. The transformed
        // interaction normalizes wo again, changing layered seeds and roulette.
        let si_wo = linalg_shims.vec3_neg(rd)
        let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        var mats: usize = scene_mats
        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let has_al0: bool = al_id >= 0
        let has_al1: bool = al_id < n_lights
        let has_al2: bool = lights_2 != 0
        let has_al: bool = (has_al0 && has_al1) && has_al2
        if has_al && (not_sl || (spec_b != 0)) {
            let Le_a: rec.F32x4 = lights.light_area_l(lights_2 + al_id as i64 as usize * layout.PBRT_LIGHT_SIZE, si_n, si_uv, si_wo, lams)
            let L_al: rec.F32x4 = vec.fadd_f32x4(L, vec.fmul_f32x4(beta, Le_a))
            L_after_emit = L_al
        } else {
            L_after_emit = L
        }
        if depth >= max_depth {
            exit_bounce_loop = 2
            break
        }
        var visit_fallback: bool = false
        let depth_next: i32 = depth + 1
        var uvd: rec.TextureDiffs = rec.zero_texture_diffs()
        if live {
            let input_diff: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(ray_diff)
            codec.write_pbrt_ray_diff(projected, input_diff)
            let proj: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, projected)
            let uv_proj: rec.TextureDiffs = proj.value
            if proj.flag {
                uvd = uv_proj
            } else {
                visit_fallback = true
            }
        } else {
            visit_fallback = true
        }
        if visit_fallback {
            if cam_md != 0 {
                let uv_approx: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam_li, ray0.time, cam_md, scale, si)
                uvd = uv_approx
            } else {
                uvd = rec.zero_texture_diffs()
            }
        }
        let mok0: bool = mats != 0
        let mok1: bool = mat_id0 >= 0
        let mok2: bool = mat_id0 < n_mats
        if (mok0 && mok1) && mok2 {
            var visit_after_mix: bool = false
            let mp0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk0: i32 = mem.load_i32(mp0)
            var mat_id: i32 = 0
            var mp: usize = 0
            var mk: i32 = 0
            if mk0 == 9 {
                let mat_id_rm: i32 = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id0, textures, si, uvd)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mat_id = mat_id_rm
                    mp = mp_rm
                    mk = mk_rm
                    visit_after_mix = true
                }
            } else {
                mat_id = mat_id0
                mp = mp0
                mk = mk0
                visit_after_mix = true
            }
            if visit_after_mix {
                if mk != 6 {
                    let f17: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let has_bm_e: bool = (f17 & - 16) != 0
                    if has_bm_e {
                        materials.apply_bump_map_diff(mats, n_mats, textures, si, uvd)
                    }
                    let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                    let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
                    if diffuse.enabled(sc) {
                        let forced = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
                        diffuse.prepare(forced, mats, mat_id, textures, si, uvd, lams, samp)
                        mats = forced
                        mat_id = 0
                    }
                    if sample_lights {
                        let u_ls: f32 = film_camera.sampler_get_1d(samp)
                        let nonempty: bool = n_lights > 0
                        if nonempty && (lights_2 != 0) {
                            let u_l2: rec.Vec2f = film_camera.sampler_get_2d(samp)
                            let nlf: f32 = n_lights as f32
                            let lid: i32 = ao_safe_fptosi_clamped(u_ls * nlf, 0.0 as f32, (n_lights - 1) as f32)
                            let p_l: f32 = lights.uniform_light_pmf(n_lights)
                            let ls: rec.LightLiSample = lights.bdpt_sample_li(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, meshes, si_p, si_ns, u_l2, 0.0 as f32, lams, light_n, light_err)
                            let ls_L: rec.F32x4 = ls.radiance
                            let ls_wi: rec.Vec3f = ls.wi
                            let ls_pdf: f32 = ls.pdf
                            let ls_pl: rec.Vec3f = ls.point
                            let v_ok: bool = ls.valid != 0
                            let p_ok: bool = ls_pdf > 0.0 as f32
                            let lblk: i32 = spectrum.spec_is_black(ls_L)
                            let nlblk: bool = lblk == 0
                            if (v_ok && p_ok) && nlblk {
                                let f_n: rec.F32x4 = bxdf.bsdf_f_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, ls_wi, lams, 0)
                                let cos_n: f32 = linalg_shims.abs_dot_normal(ls_wi, si_ns)
                                let vcos_n: rec.F32x4 = splat4(cos_n)
                                let fcos: rec.F32x4 = vec.fmul_f32x4(f_n, vcos_n)
                                let fblk: i32 = spectrum.spec_is_black(fcos)
                                if fblk == 0 {
                                    let sray: rec.Ray = ray_interaction.spawn_ray_to(si, ls_pl, stmax_a)
                                    let sro: rec.Vec3f = sray.origin
                                    let nl: rec.Vec3f = codec.read_vec3f(light_n)
                                    let el: rec.Vec3f = codec.read_vec3f(light_err)
                                    let back: rec.Vec3f = linalg_shims.vec3_sub(sro, ls_pl)
                                    let target: rec.Vec3f = ray_interaction.offset_ray_origin(ls_pl, el, nl, back)
                                    let srd: rec.Vec3f = linalg_shims.vec3_sub(target, sro)
                                    let stmax: f32 = mem.load_f32(stmax_a)
                                    let occl: i32 = bvh.bvh_intersect_p_at(bvh_2, sro, srd, stmax, ray0.time)
                                    if occl == 0 {
                                        let vid: rec.F32x4 = splat4(p_l * ls_pdf)
                                        let L_nee: rec.F32x4 = vec.fadd_f32x4(L_after_emit, vec.fdiv_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(beta, fcos), ls_L), vid))
                                        L_after_nee = L_nee
                                    } else {
                                        L_after_nee = L_after_emit
                                    }
                                } else {
                                    L_after_nee = L_after_emit
                                }
                            } else {
                                L_after_nee = L_after_emit
                            }
                        } else {
                            L_after_nee = L_after_emit
                        }
                    } else {
                        L_after_nee = L_after_emit
                    }
                    var beta_next: rec.F32x4 = rec.zero_f32x4()
                    var spec_b_next: i32 = 0
                    var wi_next: rec.Vec3f = rec.zero_vec3f()
                    if sample_bsdf {
                        let uc: f32 = film_camera.sampler_get_1d(samp)
                        let u_bs: rec.Vec2f = film_camera.sampler_get_2d(samp)
                        let bs: rec.BSDFSample = bxdf.bsdf_sample_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, uc, u_bs, lams, 0)
                        let bs_f: rec.F32x4 = bs.f
                        let bs_wi: rec.Vec3f = bs.wi
                        let bs_pdf: f32 = bs.pdf
                        let bs_fl: i32 = bs.flags
                        let fl_ok: bool = bs_fl != 0
                        let bp_ok: bool = bs_pdf > 0.0 as f32
                        let bf_blk: i32 = spectrum.spec_is_black(bs_f)
                        let nbf_blk: bool = bf_blk == 0
                        if !((fl_ok && bp_ok) && nbf_blk) {
                            exit_bounce_loop = 3
                            break
                        }
                        let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
                        let vcos_b: rec.F32x4 = splat4(cos_b)
                        let vpdf_b: rec.F32x4 = splat4(bs_pdf)
                        let beta_b: rec.F32x4 = vec.fmul_f32x4(beta, vec.fdiv_f32x4(vec.fmul_f32x4(bs_f, vcos_b), vpdf_b))
                        let sp_next_b: i32 = ((bs_fl & 4) != 0) as i32
                        beta_next = beta_b
                        spec_b_next = sp_next_b
                        wi_next = bs_wi
                    } else {
                        let u_un: rec.Vec2f = film_camera.sampler_get_2d(samp)
                        let rt: i32 = bxdf.bsdf_refl_trans(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, lams)
                        var wi_un: rec.Vec3f = rec.zero_vec3f()
                        var pdf_un: f32 = 0.0
                        if rt == 3 {
                            let ws: rec.Vec3f = sampling.sample_uniform_sphere(u_un)
                            wi_un = ws
                            pdf_un = 0.07957747 as f32
                        } else {
                            let wh: rec.Vec3f = sampling.sample_uniform_hemisphere(u_un)
                            let wo_dot: f32 = linalg_shims.vec3_dot(si_wo, si_n)
                            let wi_dot: f32 = linalg_shims.vec3_dot(wh, si_n)
                            let side: f32 = wo_dot * wi_dot
                            let reflect: bool = rt == 1
                            let transmit: bool = rt == 2
                            let opposite: bool = side < 0.0 as f32
                            let same: bool = side > 0.0 as f32
                            let flip_r: bool = reflect && opposite
                            let flip: bool = flip_r || (transmit && same)
                            let neg_wh: rec.Vec3f = linalg_shims.vec3_neg(wh)
                            let folded: rec.Vec3f = if flip { neg_wh } else { wh }
                            wi_un = folded
                            pdf_un = 0.15915494 as f32
                        }
                        let f_un: rec.F32x4 = bxdf.bsdf_f_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, wi_un, lams, 0)
                        let cos_un: f32 = linalg_shims.abs_dot_normal(wi_un, si_ns)
                        let vcos_un: rec.F32x4 = splat4(cos_un)
                        let vpdf_un: rec.F32x4 = splat4(pdf_un)
                        let beta_un: rec.F32x4 = vec.fmul_f32x4(beta, vec.fdiv_f32x4(vec.fmul_f32x4(f_un, vcos_un), vpdf_un))
                        beta_next = beta_un
                        spec_b_next = 0
                        wi_next = wi_un
                    }
                    let nray: rec.Ray = ray_interaction.spawn_ray(si, wi_next)
                    let nro: rec.Vec3f = nray.origin
                    let nrd: rec.Vec3f = nray.direction
                    depth = depth_next
                    live = false
                    L = L_after_nee
                    beta = beta_next
                    spec_b = spec_b_next
                    ro = nro
                    rd = nrd
                    continue
                }
            }
        }
        if live {
            ray_interaction.skip_ray_diffs(si, ray_diff)
        }
        let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
        let iro: rec.Vec3f = iray.origin
        depth = depth_next
        L = L_after_emit
        spec_b = 1
        ro = iro
    }
    match exit_bounce_loop {
        0 => {
            return L
        }
        1 => {
            let add_inf: bool = not_sl || (spec_b != 0)
            let has_inf0: bool = n_inf > 0
            let has_inf1: bool = inf_ids != 0
            let has_inf2: bool = lights_2 != 0
            if !(add_inf && ((has_inf0 && has_inf1) && has_inf2)) {
                return L
            }
            var ii: i32 = 0
            var L_inf: rec.F32x4 = L
            while !(ii >= n_inf) {
                let ilid: i32 = mem.load_i32(inf_ids + ii as i64 as usize * 4)
                let il_ge0: bool = ilid >= 0
                var L_inf1: rec.F32x4 = rec.zero_f32x4()
                if il_ge0 && (ilid < n_lights) {
                    let Le_i: rec.F32x4 = lights.light_le_ray(lights_2 + ilid as i64 as usize * layout.PBRT_LIGHT_SIZE, ro, rd, lams)
                    let L_inf_a: rec.F32x4 = vec.fadd_f32x4(L_inf, vec.fmul_f32x4(beta, Le_i))
                    L_inf1 = L_inf_a
                } else {
                    L_inf1 = L_inf
                }
                let ii1: i32 = ii + 1
                ii = ii1
                L_inf = L_inf1
            }
            return L_inf
        }
        2 => {
            return L_after_emit
        }
        _ => {
            return L_after_nee
        }
    }
}

fn simplepath_li(sc: usize, ray0: rec.Ray, swl: rec.SampledWavelengths, samp: usize) -> rec.F32x4 {
    let r: rec.F32x4 = simplepath_li_ex(sc, ray0, swl, samp, 0, 0, 0.0 as f32)
    return r
}

fn simplepath_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, vctx: usize) {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let w_cam_a: usize = mem.stack(4, 4)
    let ray_diff: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    let sc: usize = mem.load_usize(vctx + layout.SIMPLE_RENDER_CTX_SCENE)
    let scale: f32 = mem.load_f32(vctx + layout.SIMPLE_RENDER_CTX_SCALE)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let textured: bool = textures != 0
    let cam_md: usize = if textured { vctx + layout.SIMPLE_RENDER_CTX_CAMERA_DIFFERENTIALS } else { 0 }
    let diff: usize = if textured { ray_diff } else { 0 }
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let flt: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    let fw_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let fh_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let ir_raw: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir: f32 = if ir_raw > 0.0 as f32 { ir_raw } else { 1.0 as f32 }
    let mc: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let film_pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let sensor_lut: usize = film_camera.film_sensor_lut(film)
    let has_pix: bool = film_pix != 0
    let fw64: i64 = fw_sr as u32 as i64
    scene.scene_init_sampler(sc, samp, sk, spp, seed)
    film_camera.sampler_set_resolution(samp, fw_sr, fh_sr)
    var py: i32 = y0
    while !(py >= y1) {
        let pyf: f32 = py as f32
        let y_ge0: bool = py >= 0
        let y_ok: bool = (y_ge0 && (py < fh_sr)) && has_pix
        let row_off: i64 = py as u32 as i64 * fw64
        var px: i32 = x0
        while !(px >= x1) {
            let pxf: f32 = px as f32
            let x_ge0: bool = px >= 0
            let pix_ok_e: bool = y_ok && (x_ge0 && (px < fw_sr))
            var s: i32 = 0
            var acc: rec.F64x4 = rec.zero_f64x4()
            var cell_p: usize = 0
            if pix_ok_e {
                let pix_cell: usize = film_pix + (row_off + px as u32 as i64) as usize * 32
                let acc_init: rec.F64x4 = codec.read_f64x4(pix_cell)
                s = 0
                acc = acc_init
                cell_p = pix_cell
            } else {
                s = 0
                acc = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
                cell_p = 0
            }
            while !(s >= spp) {
                film_camera.sampler_start_pixel(samp, px, py, s, 0)
                let sampled_lam: f32 = film_camera.sampler_get_1d(samp)
                let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
                let u_lam: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
                let swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lam)
                let cs_sample: rec.CameraSample = scene.scene_camera_sample(sc, samp, flt)
                let foff: rec.Vec2f = cs_sample.offset
                let fw: f32 = cs_sample.weight
                let fx: f32 = (pxf + foff.x) + 0.5 as f32
                let fy: f32 = (pyf + foff.y) + 0.5 as f32
                let pf0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
                let pf: rec.Vec2f = vec.with_vec2f_1(pf0, fy)
                let u_time: f32 = cs_sample.time
                let u_lens: rec.Vec2f = cs_sample.lens
                let ray: rec.Ray = film_camera.camera_generate_ray_weighted(cam, pf, u_lens, u_time, w_cam_a)
                let w_cam: f32 = mem.load_f32(w_cam_a)
                var L: rec.F32x4 = rec.zero_f32x4()
                if w_cam > 0.0 as f32 {
                    if textured {
                        film_camera.camera_ray_diffs(cam, pf, u_lens, u_time, scale, ray.origin, ray.direction, ray_diff)
                    }
                    let L0: rec.F32x4 = simplepath_li_ex(sc, ray, swl, samp, diff, cam_md, scale)
                    let vw_cam: rec.F32x4 = splat4(w_cam)
                    let L_scaled: rec.F32x4 = vec.fmul_f32x4(L0, vw_cam)
                    L = L_scaled
                } else {
                    L = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                var acc_next: rec.F64x4 = rec.zero_f64x4()
                if pix_ok_e {
                    film_aux.spectral_sample(film, px, py, L, swl, fw)
                    let acc_new: rec.F64x4 = film_camera.film_accum_sample(acc, sensor_lut, L, swl, fw, ir, mc)
                    acc_next = acc_new
                } else {
                    acc_next = acc
                }
                let s1: i32 = s + 1
                s = s1
                acc = acc_next
            }
            if pix_ok_e {
                codec.write_f64x4(cell_p, acc)
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
}

pub fn render_simplepath_film(sc: usize) -> f32 {
    let ctx: usize = mem.stack(layout.SIMPLE_RENDER_CTX_SIZE, 8)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    footprint.init(sc, ctx)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(simplepath_tile_worker), ctx)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sec)
    return sec
}

pub fn render_simplepath(sc: usize, out_override: usize) -> i32 {
    render_simplepath_film(sc)
    let ok_value: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return ok_value
}

fn randomwalk_li(sc: usize, ray0: rec.Ray, swl: rec.SampledWavelengths, samp: usize, ctx: usize, ray_diff: usize) -> rec.F32x4 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let lams: rec.F32x4 = swl.lambda
    let ro0: rec.Vec3f = ray0.origin
    let rd0: rec.Vec3f = ray0.direction
    let rd_lsq: f32 = linalg_shims.vec3_len_sq(rd0)
    if !(rd_lsq > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let one4: rec.F32x4 = splat4(1.0 as f32)
    var depth: i32 = 0
    var L: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    var beta: rec.F32x4 = one4
    var ro: rec.Vec3f = ro0
    var rd: rec.Vec3f = rd0
    var exit_walk_loop: i32 = 0
    var L_after_emit: rec.F32x4 = rec.zero_f32x4()
    loop {
        let hit: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si, ray0.time)
        if hit == 0 {
            exit_walk_loop = 0
            break
        }
        let si_p: rec.Vec3f = codec.read_vec3f(si)
        // v4 uses the original ray for this BSDF sample. The transformed
        // interaction normalizes wo again, changing layered seeds and roulette.
        let si_wo = linalg_shims.vec3_neg(rd)
        let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        var mats: usize = scene_mats
        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let has_al0: bool = al_id >= 0
        let has_al1: bool = al_id < n_lights
        let has_al2: bool = lights_2 != 0
        if (has_al0 && has_al1) && has_al2 {
            let Le_a: rec.F32x4 = lights.light_area_l(lights_2 + al_id as i64 as usize * layout.PBRT_LIGHT_SIZE, si_n, si_uv, si_wo, lams)
            let L_al: rec.F32x4 = vec.fadd_f32x4(L, vec.fmul_f32x4(beta, Le_a))
            L_after_emit = L_al
        } else {
            L_after_emit = L
        }
        let uvd = footprint.at_hit(ctx, si, ray0.time, if depth == 0 { ray_diff } else { 0 })
        let mok0: bool = mats != 0
        let mok1: bool = mat_id0 >= 0
        let mok2: bool = mat_id0 < n_mats
        if (mok0 && mok1) && mok2 {
            var visit_after_mix: bool = false
            let mp0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk0: i32 = mem.load_i32(mp0)
            var mat_id: i32 = 0
            var mp: usize = 0
            var mk: i32 = 0
            if mk0 == 9 {
                let mat_id_rm: i32 = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id0, textures, si, uvd)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mat_id = mat_id_rm
                    mp = mp_rm
                    mk = mk_rm
                    visit_after_mix = true
                }
            } else {
                mat_id = mat_id0
                mp = mp0
                mk = mk0
                visit_after_mix = true
            }
            if visit_after_mix {
                if mk != 6 {
                    if depth >= max_depth {
                        exit_walk_loop = 1
                        break
                    }
                    let f17: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let has_bm_e: bool = (f17 & - 16) != 0
                    if has_bm_e {
                        materials.apply_bump_map_diff(mats, n_mats, textures, si, uvd)
                    }
                    let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                    let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
                    if diffuse.enabled(sc) {
                        let forced = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
                        diffuse.prepare(forced, mats, mat_id, textures, si, uvd, lams, samp)
                        mats = forced
                        mat_id = 0
                    }
                    let u: rec.Vec2f = film_camera.sampler_get_2d(samp)
                    let wp: rec.Vec3f = sampling.sample_uniform_sphere(u)
                    let f: rec.F32x4 = bxdf.bsdf_f_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, wp, lams, 0)
                    let cos_w: f32 = linalg_shims.abs_dot_normal(wp, si_ns)
                    let vcos: rec.F32x4 = splat4(cos_w)
                    let fcos: rec.F32x4 = vec.fmul_f32x4(f, vcos)
                    let fblk: i32 = spectrum.spec_is_black(fcos)
                    if fblk != 0 {
                        exit_walk_loop = 1
                        break
                    }
                    let fourpi: rec.F32x4 = splat4(12.566371 as f32)
                    let beta_next: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(beta, fcos), fourpi)
                    let nray: rec.Ray = ray_interaction.spawn_ray(si, wp)
                    let nro: rec.Vec3f = nray.origin
                    let nrd: rec.Vec3f = nray.direction
                    let depth_next: i32 = depth + 1
                    depth = depth_next
                    L = L_after_emit
                    beta = beta_next
                    ro = nro
                    rd = nrd
                    continue
                }
            }
        }
        let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
        let iro: rec.Vec3f = iray.origin
        L = L_after_emit
        ro = iro
    }
    if exit_walk_loop != 0 {
        return L_after_emit
    }
    let has_inf0: bool = n_inf > 0
    let has_inf1: bool = inf_ids != 0
    let has_inf2: bool = lights_2 != 0
    if !((has_inf0 && has_inf1) && has_inf2) {
        return L
    }
    var ii: i32 = 0
    var L_inf: rec.F32x4 = L
    while !(ii >= n_inf) {
        let ilid: i32 = mem.load_i32(inf_ids + ii as i64 as usize * 4)
        let il_ge0: bool = ilid >= 0
        var L_inf1: rec.F32x4 = rec.zero_f32x4()
        if il_ge0 && (ilid < n_lights) {
            let Le_i: rec.F32x4 = lights.light_le_ray(lights_2 + ilid as i64 as usize * layout.PBRT_LIGHT_SIZE, ro, rd, lams)
            let L_inf_a: rec.F32x4 = vec.fadd_f32x4(L_inf, vec.fmul_f32x4(beta, Le_i))
            L_inf1 = L_inf_a
        } else {
            L_inf1 = L_inf
        }
        let ii1: i32 = ii + 1
        ii = ii1
        L_inf = L_inf1
    }
    return L_inf
}

fn randomwalk_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, ctx: usize) {
    let sc = mem.load_usize(ctx + layout.SIMPLE_RENDER_CTX_SCENE)
    let scale = mem.load_f32(ctx + layout.SIMPLE_RENDER_CTX_SCALE)
    let ray_diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 8)
    let textured = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES) != 0
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let w_cam_a: usize = mem.stack(4, 4)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let flt: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    let fw_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let fh_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let ir_raw: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir: f32 = if ir_raw > 0.0 as f32 { ir_raw } else { 1.0 as f32 }
    let mc: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let film_pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let sensor_lut: usize = film_camera.film_sensor_lut(film)
    let has_pix: bool = film_pix != 0
    let fw64: i64 = fw_sr as u32 as i64
    scene.scene_init_sampler(sc, samp, sk, spp, seed)
    film_camera.sampler_set_resolution(samp, fw_sr, fh_sr)
    var py: i32 = y0
    while !(py >= y1) {
        let pyf: f32 = py as f32
        let y_ge0: bool = py >= 0
        let y_ok: bool = (y_ge0 && (py < fh_sr)) && has_pix
        let row_off: i64 = py as u32 as i64 * fw64
        var px: i32 = x0
        while !(px >= x1) {
            let pxf: f32 = px as f32
            let x_ge0: bool = px >= 0
            let pix_ok_e: bool = y_ok && (x_ge0 && (px < fw_sr))
            var s: i32 = 0
            var acc: rec.F64x4 = rec.zero_f64x4()
            var cell_p: usize = 0
            if pix_ok_e {
                let pix_cell: usize = film_pix + (row_off + px as u32 as i64) as usize * 32
                let acc_init: rec.F64x4 = codec.read_f64x4(pix_cell)
                s = 0
                acc = acc_init
                cell_p = pix_cell
            } else {
                s = 0
                acc = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
                cell_p = 0
            }
            while !(s >= spp) {
                film_camera.sampler_start_pixel(samp, px, py, s, 0)
                let sampled_lam: f32 = film_camera.sampler_get_1d(samp)
                let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
                let u_lam: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
                let swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lam)
                let cs_sample: rec.CameraSample = scene.scene_camera_sample(sc, samp, flt)
                let foff: rec.Vec2f = cs_sample.offset
                let fw: f32 = cs_sample.weight
                let fx: f32 = (pxf + foff.x) + 0.5 as f32
                let fy: f32 = (pyf + foff.y) + 0.5 as f32
                let pf0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
                let pf: rec.Vec2f = vec.with_vec2f_1(pf0, fy)
                let ray: rec.Ray = film_camera.camera_generate_ray_weighted(cam, pf, cs_sample.lens, cs_sample.time, w_cam_a)
                let w_cam: f32 = mem.load_f32(w_cam_a)
                var L: rec.F32x4 = rec.zero_f32x4()
                if w_cam > 0.0 as f32 {
                    if textured {
                        film_camera.camera_ray_diffs(cam, pf, cs_sample.lens, cs_sample.time, scale, ray.origin, ray.direction, ray_diff)
                    }
                    let L0: rec.F32x4 = randomwalk_li(sc, ray, swl, samp, ctx, ray_diff)
                    let vw_cam: rec.F32x4 = splat4(w_cam)
                    let L_scaled: rec.F32x4 = vec.fmul_f32x4(L0, vw_cam)
                    L = L_scaled
                } else {
                    L = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                var acc_next: rec.F64x4 = rec.zero_f64x4()
                if pix_ok_e {
                    film_aux.spectral_sample(film, px, py, L, swl, fw)
                    let acc_new: rec.F64x4 = film_camera.film_accum_sample(acc, sensor_lut, L, swl, fw, ir, mc)
                    acc_next = acc_new
                } else {
                    acc_next = acc
                }
                let s1: i32 = s + 1
                s = s1
                acc = acc_next
            }
            if pix_ok_e {
                codec.write_f64x4(cell_p, acc)
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
}

pub fn render_randomwalk_film(sc: usize) -> f32 {
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    let ctx = mem.stack(layout.SIMPLE_RENDER_CTX_SIZE, 8)
    footprint.init(sc, ctx)
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(randomwalk_tile_worker), ctx)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sec)
    return sec
}

pub fn render_randomwalk(sc: usize, out_override: usize) -> i32 {
    render_randomwalk_film(sc)
    let ok_value: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return ok_value
}

// The visible sky is a filtered camera sample. Restart the sampler before
// tracing the independent light path so its dimensions stay unchanged.
fn lightpath_environment(sc: usize, px: i32, py: i32, samp: usize) {
    let film = sc + layout.PBRT_SCENE_FILM
    let u = film_camera.sampler_get_1d(samp)
    let swl = film_aux.film_wavelengths(film, if scene.scene_jitter_disabled(sc, 2) { 0.5 as f32 } else { u })
    let cs = scene.scene_camera_sample(sc, samp, film + layout.PBRT_FILM_PIXEL_FILTER)
    let pf = rec.Vec2f { x: (px as f32 + cs.offset.x) + 0.5 as f32, y: (py as f32 + cs.offset.y) + 0.5 as f32 }
    let weight = mem.stack(4, 4)
    let ray = film_camera.camera_generate_ray_weighted(sc + layout.PBRT_SCENE_CAMERA, pf, cs.lens, cs.time, weight)
    let w = mem.load_f32(weight)
    var sky = rec.zero_f32x4()
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    var ro = ray.origin
    while w > 0.0 as f32 {
        if bvh.bvh_intersect_at(sc + layout.PBRT_SCENE_BVH, ro, ray.direction, mem.f32_from_bits(0x7f800000), si, ray.time) == 0 {
            let list = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
            let lights_ptr = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
            let count = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
            var i: i32 = 0
            while i < mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS) {
                let id = mem.load_i32(list + i as usize * 4)
                if id >= 0 && id < count {
                    let le = lights.light_le_ray(lights_ptr + id as usize * layout.PBRT_LIGHT_SIZE, ro, ray.direction, swl.lambda)
                    sky = vec.fadd_f32x4(sky, vec.fmul_f32x4(splat4(w), le))
                }
                i = i + 1
            }
            break
        }
        let mid = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        if mid < 0 || mid >= mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS) {
            break
        }
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        if mem.load_i32(mats + mid as usize * layout.PBRT_MATERIAL_SIZE) != 6 {
            break
        }
        ro = ray_interaction.spawn_ray(si, ray.direction).origin
    }
    film_camera.film_add_sample(film, px, py, sky, swl, cs.weight)
}

fn lightpath_eval_sample(sc: usize, power_ls: usize, crop_scale: f32, samp: usize, projection: usize) {
    let p_l_a: usize = mem.stack(4, 4)
    let les: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    let cs: usize = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let stmax_a: usize = mem.stack(4, 4)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let md_p: usize = sc + layout.PBRT_SCENE_MAX_DEPTH
    let meshes_p: usize = sc + layout.PBRT_SCENE_MESHES
    let texs_p: usize = sc + layout.PBRT_SCENE_TEXTURES
    let mats_p: usize = sc + layout.PBRT_SCENE_MATERIALS
    let nmats_p: usize = sc + layout.PBRT_SCENE_N_MATERIALS
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let nol0: bool = n_lights <= 0
    if nol0 || (lights_2 == 0) {
        return
    }
    let max_depth: i32 = mem.load_i32(md_p)
    let meshes: usize = mem.load_usize(meshes_p)
    let textures: usize = mem.load_usize(texs_p)
    let scene_mats = mem.load_usize(mats_p)
    let n_mats: i32 = mem.load_i32(nmats_p)
    let sampled_lam: f32 = film_camera.sampler_get_1d(samp)
    let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
    let u_lam: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
    let swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lam)
    let lams: rec.F32x4 = swl.lambda
    let u_ls: f32 = film_camera.sampler_get_1d(samp)
    let pick: rec.I32F32Result = lights.light_sampler_sample_remapped(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), u_ls, p_l_a)
    let lid: i32 = pick.a
    let u_tri: f32 = pick.b
    let p_l: f32 = mem.load_f32(p_l_a)
    let l_ok0: bool = lid >= 0
    let l_ok0b: bool = lid < n_lights
    let l_ok1: bool = p_l > 0.0 as f32
    if !((l_ok0 && l_ok0b) && l_ok1) {
        return
    }
    // Light tracing samples the shutter once before sampling emission.
    let path_time = film_camera.camera_sample_time(cam, film_camera.sampler_get_1d(samp))
    let ul0: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let ul1: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let lt: usize = lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE
    let ok_le: i32 = bdpt.light_sample_le(lt, meshes, ul0, ul1, u_tri, lams, les)
    if ok_le == 0 {
        return
    }
    let le_L: rec.F32x4 = codec.read_f32x4(les + layout.LIGHT_LE_SAMPLE_RADIANCE)
    let le_p: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POINT)
    let le_d: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_DIRECTION)
    let le_n: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_NORMAL)
    let le_pp: f32 = mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF)
    let le_pd: f32 = mem.load_f32(les + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF)
    let le_hn: i32 = mem.load_i32(les + layout.LIGHT_LE_SAMPLE_HAS_NORMAL)
    let pp_pos: bool = le_pp > 0.0 as f32
    let pd_pos: bool = le_pd > 0.0 as f32
    let lblk: i32 = spectrum.spec_is_black(le_L)
    let nlblk: bool = lblk == 0
    if !((pp_pos && pd_pos) && nlblk) {
        return
    }
    let perr: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POSITION_ERROR)
    let has_n: bool = le_hn != 0
    if has_n && mem.load_i32(lt) == 3 && lights.light_is_delta(lt) == 0 {
        let u_c0 = film_camera.sampler_get_2d(samp)
        if bdpt.bdpt_camera_sample_wi(cam, film, path_time, le_p, u_c0, cs) != 0 {
            let c0_wi = mem.load_f32(cs)
            let c0_dir = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_WI)
            let c0_pdf = mem.load_f32(cs + layout.BDPT_CAMERA_WI_SAMPLE_PDF)
            let c0_pr = codec.read_vec2f(cs + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
            let c0_pl = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_LENS)
            let cosine = linalg_shims.abs_dot_normal(le_n, c0_dir)
            if c0_pdf > 0.0 as f32 && cosine > 0.0 as f32 {
                let le_uv = codec.read_vec2f(les + layout.LIGHT_LE_SAMPLE_UV)
                let Le_dv = lights.light_area_l(lt, le_n, le_uv, c0_dir, lams)
                let dv_o = ray_interaction.offset_ray_origin(le_p, perr, le_n, c0_dir)
                let dv_d = linalg_shims.vec3_sub(c0_pl, dv_o)
                if spectrum.spec_is_black(Le_dv) == 0 && bvh.bvh_intersect_p_at(bvh_2, dv_o, dv_d, ray_interaction.shadow_t_max(), path_time) == 0 {
                    // The emitted point came from SampleLe, so use its area density.
                    let numerator = vec.fmul_f32x4(vec.fmul_f32x4(Le_dv, splat4(cosine)), splat4(c0_wi))
                    let L = vec.fdiv_f32x4(numerator, splat4(p_l * le_pp * c0_pdf))
                    film_camera.film_add_splat_f(film, c0_pr, vec.fmul_f32x4(L, splat4(crop_scale)), swl)
                }
            }
        }
    }
    var acos: f32 = 0.0
    var ro_init: rec.Vec3f = rec.zero_vec3f()
    if has_n {
        let acos_a: f32 = linalg_shims.abs_dot_normal(le_n, le_d)
        let ro_a: rec.Vec3f = ray_interaction.offset_ray_origin(le_p, perr, le_n, le_d)
        acos = acos_a
        ro_init = ro_a
    } else {
        acos = 1.0 as f32
        ro_init = le_p
    }
    let den_i: f32 = (p_l * le_pp) * le_pd
    if !(den_i > 0.0 as f32) {
        return
    }
    let beta0 = vec.fdiv_f32x4(vec.fmul_f32x4(le_L, splat4(acos)), splat4(den_i))
    var depth: i32 = 0
    var beta: rec.F32x4 = beta0
    var ro: rec.Vec3f = ro_init
    var rd: rec.Vec3f = le_d
    loop {
        let b_blk: i32 = spectrum.spec_is_black(beta)
        if b_blk != 0 {
            break
        }
        let hit: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si, path_time)
        if hit == 0 {
            break
        }
        let si_p: rec.Vec3f = codec.read_vec3f(si)
        let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
        let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        var mats: usize = scene_mats
        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let uvd = footprint.at_hit(projection, si, path_time, 0)
        let mok0: bool = mats != 0
        let mok1: bool = mat_id0 >= 0
        let mok2: bool = mat_id0 < n_mats
        if (mok0 && mok1) && mok2 {
            var visit_after_mix: bool = false
            let mp0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk0: i32 = mem.load_i32(mp0)
            var mat_id: i32 = 0
            var mp: usize = 0
            var mk: i32 = 0
            if mk0 == 9 {
                let mat_id_rm: i32 = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id0, textures, si, uvd)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mat_id = mat_id_rm
                    mp = mp_rm
                    mk = mk_rm
                    visit_after_mix = true
                }
            } else {
                mat_id = mat_id0
                mp = mp0
                mk = mk0
                visit_after_mix = true
            }
            if visit_after_mix {
                if mk != 6 {
                    if depth >= max_depth {
                        break
                    }
                    let f17_l: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let has_bm_le: bool = (f17_l & - 16) != 0
                    if has_bm_le {
                        materials.apply_bump_map_diff(mats, n_mats, textures, si, uvd)
                    }
                    let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                    let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
                    if diffuse.enabled(sc) {
                        let forced = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
                        diffuse.prepare(forced, mats, mat_id, textures, si, uvd, lams, samp)
                        mats = forced
                        mat_id = 0
                    }
                    let depth_next: i32 = depth + 1
                    let is_d: i32 = bxdf.mat_is_pure_delta_at(mats, n_mats, mat_id, 0, textures, si_p, si_tri, si_ns, si_uv, uvd, lams)
                    // v4 samples the camera before testing the BSDF. The
                    // direction is unused on a delta lobe but advances the path.
                    let u_c = film_camera.sampler_get_2d(samp)
                    if is_d == 0 {
                        let ok_c: i32 = bdpt.bdpt_camera_sample_wi(cam, film, path_time, si_p, u_c, cs)
                        if ok_c != 0 {
                            let c_wi: f32 = mem.load_f32(cs)
                            let c_dir: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_WI)
                            let c_pdf: f32 = mem.load_f32(cs + layout.BDPT_CAMERA_WI_SAMPLE_PDF)
                            let c_pr: rec.Vec2f = codec.read_vec2f(cs + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
                            let c_pl: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_LENS)
                            if c_pdf > 0.0 as f32 {
                                let f_c: rec.F32x4 = bxdf.bsdf_f_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, c_dir, lams, 1)
                                let csn_c: f32 = ao_correct_shading_normal(si_wo, c_dir, si_n, si_ns)
                                let cos_c: f32 = linalg_shims.abs_dot_normal(c_dir, si_ns)
                                let projected = vec.fmul_f32x4(vec.fmul_f32x4(beta, f_c), splat4(cos_c))
                                let sensor = vec.fmul_f32x4(vec.fmul_f32x4(projected, splat4(csn_c)), splat4(c_wi))
                                let L_c = vec.fmul_f32x4(vec.fdiv_f32x4(sensor, splat4(c_pdf)), splat4(crop_scale))
                                let c_blk: i32 = spectrum.spec_is_black(L_c)
                                if c_blk == 0 {
                                    let sray: rec.Ray = ray_interaction.spawn_ray_to(si, c_pl, stmax_a)
                                    let stmax: f32 = mem.load_f32(stmax_a)
                                    let occ: i32 = bvh.bvh_intersect_p_at(bvh_2, sray.origin, sray.direction, stmax, path_time)
                                    if occ == 0 {
                                        film_camera.film_add_splat_f(film, c_pr, L_c, swl)
                                    }
                                }
                            }
                        }
                    }
                    let uc: f32 = film_camera.sampler_get_1d(samp)
                    let u_bs: rec.Vec2f = film_camera.sampler_get_2d(samp)
                    let bs: rec.BSDFSample = bxdf.bsdf_sample_diff(mats, mat_id, textures, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, uc, u_bs, lams, 1)
                    let bs_f: rec.F32x4 = bs.f
                    let bs_wi: rec.Vec3f = bs.wi
                    let bs_pdf: f32 = bs.pdf
                    let fl_ok: bool = bs.flags != 0
                    let bp_ok: bool = bs_pdf > 0.0 as f32
                    let bf_blk: i32 = spectrum.spec_is_black(bs_f)
                    let nbf_blk: bool = bf_blk == 0
                    if !((fl_ok && bp_ok) && nbf_blk) {
                        break
                    }
                    let csn_b: f32 = ao_correct_shading_normal(si_wo, bs_wi, si_n, si_ns)
                    let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
                    let cos4_b: rec.F32x4 = splat4(cos_b)
                    let pdf4_b: rec.F32x4 = splat4(bs_pdf)
                    let weight_b: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(bs_f, cos4_b), pdf4_b)
                    let correction: rec.F32x4 = splat4(csn_b)
                    let beta_next: rec.F32x4 = vec.fmul_f32x4(beta, vec.fmul_f32x4(weight_b, correction))
                    let nray: rec.Ray = ray_interaction.spawn_ray(si, bs_wi)
                    let nro: rec.Vec3f = nray.origin
                    let nrd: rec.Vec3f = nray.direction
                    depth = depth_next
                    beta = beta_next
                    ro = nro
                    rd = nrd
                    continue
                }
            }
        }
        let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
        let iro: rec.Vec3f = iray.origin
        ro = iro
    }
}

fn lightpath_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, vctx: usize) {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let sc: usize = mem.load_usize(vctx + layout.LIGHT_PATH_CTX_SCENE)
    let power_ls: usize = mem.load_usize(vctx + layout.LIGHT_PATH_CTX_POWER_SAMPLER)
    let crop_sc: f32 = mem.load_f32(vctx + layout.LIGHT_PATH_CTX_CROP_SCALE)
    let has_sky = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS) > 0
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    scene.scene_init_sampler(sc, samp, sk, spp, seed)
    let res_x: i32 = mem.load_i32(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_WIDTH)
    let res_y: i32 = mem.load_i32(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_HEIGHT)
    film_camera.sampler_set_resolution(samp, res_x, res_y)
    var py: i32 = y0
    while !(py >= y1) {
        var px: i32 = x0
        while !(px >= x1) {
            var s: i32 = 0
            while !(s >= spp) {
                film_camera.sampler_start_pixel(samp, px, py, s, 0)
                if has_sky {
                    lightpath_environment(sc, px, py, samp)
                    film_camera.sampler_start_pixel(samp, px, py, s, 0)
                }
                lightpath_eval_sample(sc, power_ls, crop_sc, samp, vctx + layout.LIGHT_PATH_CTX_PROJECTION)
                let s1: i32 = s + 1
                s = s1
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
}

pub fn render_lightpath_film(sc: usize) -> f32 {
    let power_ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let ctx: usize = mem.stack(layout.LIGHT_PATH_CTX_SIZE, 8)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    film_camera.film_alloc_splats(film)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    mem.fill(power_ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE as i64 as usize)
    light_setup.light_sampler_init(power_ls, 1, lights_2, n_lights, meshes)
    let fw: i32 = mem.load_i32(film)
    let fh: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let cw: i32 = x1 - x0
    let ch: i32 = y1 - y0
    let fa: f32 = fw as f32 * fh as f32
    let ca: f32 = cw as f32 * ch as f32
    let ca_ok: bool = ca > 0.0 as f32
    let crop_sc: f32 = if ca_ok { fa / ca } else { 1.0 as f32 }
    mem.store_usize(ctx + layout.LIGHT_PATH_CTX_SCENE, sc)
    footprint.init(sc, ctx + layout.LIGHT_PATH_CTX_PROJECTION)
    mem.store_usize(ctx + layout.LIGHT_PATH_CTX_POWER_SAMPLER, power_ls)
    mem.store_f32(ctx + layout.LIGHT_PATH_CTX_CROP_SCALE, crop_sc)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(lightpath_tile_worker), ctx)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    light_setup.light_sampler_free(power_ls)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    bdpt.film_scale_splats(film, 1.0 as f32 / (if spp > 0 { spp } else { 1 }) as f32)
    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sec)
    return sec
}

pub fn render_lightpath(sc: usize, out_override: usize) -> i32 {
    render_lightpath_film(sc)
    let ok_value: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return ok_value
}
