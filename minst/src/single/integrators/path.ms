use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.diffuse
use formats.image
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.bvh
use render.bxdf
use render.film_aux
use render.film_camera
use render.gbuffer
use render.lights
use render.materials
use render.ray_interaction
use scene.scene
use std.native as mem

// Path and VolPath evaluate GetBSDF before checking the bounce limit. Even
// a final hit on dispersive glass changes the wavelengths returned to film.
// Only first-hit capture needs the remaining surface work at the limit.
pub fn prepare_surface(mat: usize, swl: usize, at_limit: bool, capture: bool) -> bool {
    let flags = mem.load_i32(mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    if (flags & 65280) != 0 {
        spectrum.swl_terminate_secondary_ptr(swl)
    }
    return !at_limit || capture
}

// GetBSDF computes the texture footprint before resolving the mix.
// A selected interface advances the incoming differentials by tHit.
// Project a copy and commit it only for a scattering child.
pub fn resolve_path_mix(mats: usize, n_mats: i32, mat_id: i32, textures: usize, si: usize, ray_diff: usize, cam: usize, md: usize, scale: f32, time: f32) -> rec.TextureDiffsFlagResult {
    let tmp = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    var result = rec.zero_texture_diffs_flag_result()
    if ray_diff != 0 {
        codec.write_pbrt_ray_diff(tmp, codec.read_pbrt_ray_diff(ray_diff))
        result = film_camera.project_ray_diffs(si, tmp)
    }
    if !result.flag {
        let value = if md != 0 && scale > 0.0 {
            film_camera.si_texture_diffs_approx(cam, time, md, scale, si)
        } else {
            film_camera.unfiltered_texture_diffs(si)
        }
        result = rec.TextureDiffsFlagResult { value, flag: false }
    }
    let id = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id, textures, si, result.value)
    if result.flag && id >= 0 && id < n_mats {
        let mat = mats + id as usize * layout.PBRT_MATERIAL_SIZE
        if mem.load_i32(mat) != 6 {
            codec.write_pbrt_ray_diff(ray_diff, codec.read_pbrt_ray_diff(tmp))
        }
    }
    return result
}

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

// Path and SPPM round each product before dividing by the light PDF.
pub fn mis_direct(weight: f32, L: rec.F32x4, fcos: rec.F32x4, pdf: f32) -> rec.F32x4 {
    let weighted = vec.fmul_f32x4(splat4(weight), L)
    return vec.fdiv_f32x4(vec.fmul_f32x4(weighted, fcos), splat4(pdf))
}

pub fn mis_emission(beta: rec.F32x4, weight: f32, Le: rec.F32x4) -> rec.F32x4 {
    return vec.fmul_f32x4(vec.fmul_f32x4(beta, splat4(weight)), Le)
}

fn spec4_max(s: rec.F32x4) -> f32 {
    let s0: f32 = s.x
    let s1: f32 = s.y
    let s2: f32 = s.z
    let s3: f32 = s.w
    let m01: f32 = if s0 > s1 { s0 } else { s1 }
    let m23: f32 = if s2 > s3 { s2 } else { s3 }
    let m: f32 = if m01 > m23 { m01 } else { m23 }
    return m
}

fn path_li_ex(sc: usize, ray0: rec.Ray, swl_p: usize, samp: usize, pfilm: rec.Vec2f, ulens: rec.Vec2f, utime: f32, diff_scale: f32, cam_md: usize, visible: usize) -> rec.F32x4 {
    let ray_diff: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let prep_bsdf: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let p_l_a: usize = mem.stack(4, 4)
    let stmax_a: usize = mem.stack(4, 4)
    let light_n = mem.stack(layout.VEC3F_SIZE, 4)
    let light_err = mem.stack(layout.VEC3F_SIZE, 4)
    let nee_bpdf_a: usize = mem.stack(4, 4)
    let lams: rec.F32x4 = codec.read_f32x4(swl_p + layout.SAMPLED_WAVELENGTHS_LAMBDA)
    let lam0: f32 = lams.x
    let ro0: rec.Vec3f = ray0.origin
    let rd0: rec.Vec3f = ray0.direction
    let cam_li: usize = sc + layout.PBRT_SCENE_CAMERA
    let has_diffs_cfg: bool = diff_scale > 0.0 as f32
    let ik_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    let ei_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
    let ik_le1: bool = ik_v as u32 <= 1 as u32
    let use_reg_cfg: i32 = (ik_le1 && (ei_v != 0)) as i32
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let has_lights0: bool = n_lights > 0
    let has_lights1: bool = lights_2 != 0
    let has_lights: bool = has_lights0 && has_lights1
    let one4: rec.F32x4 = splat4(1.0 as f32)
    let scene_tex: bool = textures != 0
    let vis_active: bool = visible != 0
    let enable_diffs: bool = has_diffs_cfg && (scene_tex || vis_active)
    var live_diff: bool = enable_diffs
    var depth: i32 = 0
    var through_interface: i32 = 0
    var L: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    var beta: rec.F32x4 = one4
    var eta_sc: f32 = 1.0 as f32
    var spec_b: i32 = 0
    var any_ns: i32 = 0
    var local_prev_pdf: f32 = 0.0 as f32
    var local_prev_p: rec.Vec3f = ro0
    var local_prev_n: rec.Vec3f = rec.zero_vec3f()
    var local_prev_ns: rec.Vec3f = rec.zero_vec3f()
    var ro: rec.Vec3f = ro0
    var rd: rec.Vec3f = rd0
    var exit_bounce_loop: i32 = 0
    var L_after_emit: rec.F32x4 = rec.zero_f32x4()
    var L_after_nee: rec.F32x4 = rec.zero_f32x4()
    loop {
        let hit: i32 = bvh.bvh_intersect_at(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si, ray0.time)
        let is_hit_e: bool = hit != 0
        if !is_hit_e {
            exit_bounce_loop = 0
            break
        }
        let si_p: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
        let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
        let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        var mats: usize = scene_mats
        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let has_al0: bool = al_id >= 0
        let has_al_e: bool = (has_al0 && (al_id < n_lights)) && has_lights1
        if has_al_e {
            let alt: usize = lights_2 + al_id as u32 as i64 as usize * layout.PBRT_LIGHT_SIZE
            let Le_al: rec.F32x4 = lights.light_area_hit(alt, meshes, si_p, si_n, si_uv, si_wo, lams)
            let ablk: i32 = spectrum.spec_is_black(Le_al)
            if ablk != 0 {
                L_after_emit = L
            } else {
                let d0_a: bool = depth == 0
                var wa_f: f32 = 0.0
                if d0_a || (spec_b != 0) {
                    wa_f = 1.0 as f32
                } else {
                    let pl_a: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n, al_id)
                    let lpdf_a: f32 = lights.path_area_pdf(alt, meshes, si_tri, local_prev_p, local_prev_ns, si_p, si_n, rd, si_uv)
                    let w_a: f32 = sampling.power_heuristic(1, local_prev_pdf, 1, pl_a * lpdf_a)
                    wa_f = w_a
                }
                let L_al: rec.F32x4 = vec.fadd_f32x4(L, mis_emission(beta, wa_f, Le_al))
                L_after_emit = L_al
            }
        } else {
            L_after_emit = L
        }
        if live_diff && ((depth | through_interface) == 0) {
            film_camera.camera_ray_diffs(cam_li, pfilm, ulens, utime, diff_scale, ro0, rd0, ray_diff)
        }
        let mat_ok0: bool = mats != 0
        let mat_ok1: bool = mat_id0 >= 0
        let mat_ok2: bool = mat_id0 < n_mats
        let mat_ok_e: bool = (mat_ok0 && mat_ok1) && mat_ok2
        if mat_ok_e {
            var visit_after_mix: bool = false
            let mp_chk0: usize = mats + mat_id0 as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk_chk0: i32 = mem.load_i32(mp_chk0)
            let is_mix_e: bool = mk_chk0 == 9
            var mat_id: i32 = 0
            var mp_chk: usize = 0
            var mk_chk: i32 = 0
            var mixed = rec.zero_texture_diffs_flag_result()
            if is_mix_e {
                let diff_in: usize = if live_diff { ray_diff } else { 0 }
                mixed = resolve_path_mix(mats, n_mats, mat_id0, textures, si, diff_in, cam_li, cam_md, diff_scale, ray0.time)
                let mat_id_rm = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mat_id = mat_id_rm
                    mp_chk = mp_rm
                    mk_chk = mk_rm
                    visit_after_mix = true
                }
            } else {
                mat_id = mat_id0
                mp_chk = mp_chk0
                mk_chk = mk_chk0
                visit_after_mix = true
            }
            if visit_after_mix {
                let is_iface_e: bool = mk_chk == 6
                if !is_iface_e {
                    let hit_max: bool = depth >= max_depth
                    let capture: bool = vis_active && (depth == 0)
                    if !prepare_surface(mp_chk, swl_p, hit_max, capture) {
                        exit_bounce_loop = 1
                        break
                    }
                    var visit_uvd_approx: bool = false
                    let do_reg: i32 = use_reg_cfg & any_ns
                    let f17: i32 = mem.load_i32(mp_chk + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let has_bm: bool = (f17 & - 16) != 0
                    let t0_v: i32 = mem.load_i32(mp_chk + layout.PBRT_MATERIAL_TEXTURE0)
                    let t1_v: i32 = mem.load_i32(mp_chk + layout.PBRT_MATERIAL_TEXTURE1)
                    let t2_v: i32 = mem.load_i32(mp_chk + layout.PBRT_MATERIAL_TEXTURE2)
                    let ht0: bool = t0_v >= 0
                    let ht1: bool = t1_v >= 0
                    let is_cd_t: bool = mk_chk == 4
                    let ht2: bool = is_cd_t && (t2_v >= 0)
                    let ht012: bool = (ht0 || ht1) || ht2
                    let layer_flags: i32 = mem.load_i32(mp_chk + layout.PBRT_MATERIAL_LAYER_FLAGS)
                    let has_tex: bool = (ht012 || (layer_flags != 0)) || has_bm
                    var uv_diffs: rec.TextureDiffs = rec.zero_texture_diffs()
                    var can_carry: bool = false
                    if is_mix_e {
                        uv_diffs = mixed.value
                        can_carry = mixed.flag
                    } else if live_diff {
                        let projected: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, ray_diff)
                        let uvd_p: rec.TextureDiffs = projected.value
                        if projected.flag {
                            uv_diffs = uvd_p
                            can_carry = true
                        } else {
                            visit_uvd_approx = true
                        }
                    } else {
                        visit_uvd_approx = true
                    }
                    if visit_uvd_approx {
                        let has_md: bool = cam_md != 0
                        if (has_tex && has_diffs_cfg) && has_md {
                            let uvd_a: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam_li, ray0.time, cam_md, diff_scale, si)
                            uv_diffs = uvd_a
                            can_carry = false
                        } else {
                            uv_diffs = film_camera.unfiltered_texture_diffs(si)
                            can_carry = false
                        }
                    }
                    let has_bm_e: bool = has_bm
                    if has_bm_e {
                        materials.apply_bump_map_diff(mats, n_mats, textures, si, uv_diffs)
                    }
                    let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
                    let ls_n: rec.Vec3f = lights.light_context_normal(lsamp, si_n, si_ns)
                    let si_dpdu: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
                    if diffuse.enabled(sc) {
                        let forced = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
                        diffuse.prepare(forced, mats, mat_id, textures, si, uv_diffs, lams, samp)
                        mats = forced
                        mat_id = 0
                        mp_chk = forced
                        mk_chk = 0
                    }
                    if capture {
                        let approx_vis: bool = cam_md != 0
                        let fallback: bool = !can_carry && approx_vis
                        if fallback {
                            film_camera.si_position_diffs(cam_li, ray0.time, cam_md, diff_scale, si, ray_diff)
                        }
                        let have_dp: bool = can_carry || fallback
                        gbuffer.visible_capture(visible, sc + layout.PBRT_SCENE_FILM, cam_li, ray0.time, si, ray_diff, have_dp, mats, mat_id, textures, uv_diffs, lams)
                        if hit_max {
                            exit_bounce_loop = 1
                            break
                        }
                    }
                    let depth_next: i32 = depth + 1
                    let is_sss: bool = mk_chk == 10
                    let is_sss_e: bool = is_sss
                    var is_delta_i: i32 = 0
                    if is_sss_e {
                        let id_sss: i32 = bxdf.dielectric_is_smooth_reg(mp_chk, do_reg)
                        is_delta_i = id_sss
                    } else {
                        let id_std: i32 = bxdf.mat_is_pure_delta_at(mats, n_mats, mat_id, do_reg, textures, si_p, si_tri, si_ns, si_uv, uv_diffs, lams)
                        is_delta_i = id_std
                    }
                    let do_nee: bool = has_lights && (is_delta_i == 0)
                    let is_cd_p: bool = mk_chk == 4
                    let want_prep0: bool = do_nee || (is_cd_p || (mk_chk == 5))
                    var is_prep: bool = false
                    if want_prep0 && !is_sss {
                        let prep_ok_i: i32 = bxdf.bsdf_prepare(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, lams, do_reg, prep_bsdf)
                        let prep_ok: bool = prep_ok_i != 0
                        is_prep = prep_ok
                    } else {
                        is_prep = false
                    }
                    let nee_prep: usize = if is_prep { prep_bsdf } else { 0 }
                    if bxdf.bsdf_should_sample_direct(do_nee, nee_prep) {
                        let ctx_p: rec.Vec3f = bxdf.direct_light_origin(si, nee_prep, mk_chk)
                        let u_ls: f32 = film_camera.sampler_get_1d(samp)
                        let u_l2: rec.Vec2f = film_camera.sampler_get_2d(samp)
                        let pick_lid: rec.I32F32Result = lights.light_sampler_sample_remapped(lsamp, ctx_p, ls_n, u_ls, p_l_a)
                        let lid: i32 = pick_lid.a
                        let p_l: f32 = mem.load_f32(p_l_a)
                        let lid_ok0: bool = lid >= 0
                        let lid_ok1: bool = lid < n_lights
                        let pl_ok: bool = p_l > 0.0 as f32
                        if (lid_ok0 && lid_ok1) && pl_ok {
                            let lt_n: usize = lights_2 + lid as u32 as i64 as usize * layout.PBRT_LIGHT_SIZE
                            let ls: rec.LightLiSample = lights.volpath_sample_li(lt_n, meshes, ctx_p, si_ns, u_l2, pick_lid.b, lams, light_n, light_err)
                            let ls_L: rec.F32x4 = ls.radiance
                            let ls_wi: rec.Vec3f = ls.wi
                            let ls_pdf: f32 = ls.pdf
                            let ls_pl: rec.Vec3f = ls.point
                            let ls_delta: i32 = ls.is_delta
                            let v_ok: bool = ls.valid != 0
                            if v_ok && (ls_pdf > 0.0 as f32) {
                                let lblk: i32 = spectrum.spec_is_black(ls_L)
                                if lblk == 0 {
                                    var f_nee: rec.F32x4 = rec.zero_f32x4()
                                    if is_sss_e {
                                        let f_nee_s: rec.F32x4 = bxdf.dielectric_f_and_pdf_world_reg(mp_chk, si_ns, si_dpdu, si_wo, ls_wi, 0, lam0, do_reg, nee_bpdf_a)
                                        f_nee = f_nee_s
                                    } else {
                                        if is_prep {
                                            let f_nee_p: rec.F32x4 = bxdf.bsdf_prepared_f_and_pdf(prep_bsdf, si_ns, ls_wi, lams, 0, nee_bpdf_a)
                                            f_nee = f_nee_p
                                        } else {
                                            let f_nee_d: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, ls_wi, lams, 0, do_reg, nee_bpdf_a)
                                            f_nee = f_nee_d
                                        }
                                    }
                                    let cos_n: f32 = linalg_shims.abs_dot_normal(ls_wi, si_ns)
                                    let vcos_n: rec.F32x4 = splat4(cos_n)
                                    let fcos: rec.F32x4 = vec.fmul_f32x4(f_nee, vcos_n)
                                    let fblk: i32 = spectrum.spec_is_black(fcos)
                                    if fblk == 0 {
                                        let sray: rec.Ray = ray_interaction.spawn_ray_to_interaction(si, ls_pl, codec.read_vec3f(light_err), codec.read_vec3f(light_n), stmax_a)
                                        let stmax: f32 = mem.load_f32(stmax_a)
                                        let occl: i32 = bvh.bvh_intersect_p_at(bvh_2, sray.origin, sray.direction, stmax, ray0.time)
                                        if occl == 0 {
                                            let p_light: f32 = p_l * ls_pdf
                                            var wn: f32 = 0.0
                                            if ls_delta != 0 {
                                                wn = 1.0 as f32
                                            } else {
                                                let bpdf_0: f32 = mem.load_f32(nee_bpdf_a)
                                                let need_def_e: bool = bpdf_0 < 0.0 as f32
                                                var bpdf_n: f32 = 0.0
                                                if need_def_e {
                                                    if is_prep {
                                                        let bpdf_fb_p: f32 = bxdf.bsdf_prepared_pdf(prep_bsdf, si_ns, ls_wi, lams)
                                                        bpdf_n = bpdf_fb_p
                                                    } else {
                                                        let bpdf_fb: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, ls_wi, lams, do_reg)
                                                        bpdf_n = bpdf_fb
                                                    }
                                                } else {
                                                    bpdf_n = bpdf_0
                                                }
                                                let wn_m: f32 = sampling.power_heuristic(1, p_light, 1, bpdf_n)
                                                wn = wn_m
                                            }
                                            let Ld = mis_direct(wn, ls_L, fcos, p_light)
                                            let t2_n = vec.fmul_f32x4(beta, Ld)
                                            let L_nee: rec.F32x4 = vec.fadd_f32x4(L_after_emit, t2_n)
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
                    } else {
                        L_after_nee = L_after_emit
                    }
                    let sample_wo: rec.Vec3f = linalg_shims.vec3_neg(rd)
                    let uc: f32 = film_camera.sampler_get_1d(samp)
                    let u_bs: rec.Vec2f = film_camera.sampler_get_2d(samp)
                    var bs: rec.BSDFSample = rec.zero_bsdfsample()
                    if is_sss_e {
                        let bs_s: rec.BSDFSample = bxdf.dielectric_sample_world_reg(mp_chk, si_ns, si_dpdu, sample_wo, uc, u_bs, 0, lam0, do_reg)
                        bs = bs_s
                    } else {
                        if is_prep {
                            bxdf.bsdf_prepared_set_wo(prep_bsdf, si_ns, sample_wo)
                            let bs_p: rec.BSDFSample = bxdf.bsdf_prepared_sample(prep_bsdf, si_ns, si_dpdu, uc, u_bs, lams, 0)
                            bs = bs_p
                        } else {
                            let bs_d: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, sample_wo, uc, u_bs, lams, 0, do_reg)
                            bs = bs_d
                        }
                    }
                    let bs_f: rec.F32x4 = bs.f
                    let bs_wi: rec.Vec3f = bs.wi
                    let bs_pdf: f32 = bs.pdf
                    let bs_fl: i32 = bs.flags
                    let bs_eta: f32 = bs.eta
                    let fl_ok: bool = bs_fl != 0
                    let pdf_ok: bool = bs_pdf > 0.0 as f32
                    let bblk: i32 = spectrum.spec_is_black(bs_f)
                    let not_bblk: bool = bblk == 0
                    let bs_ok_e: bool = (fl_ok && pdf_ok) && not_bblk
                    if !bs_ok_e {
                        exit_bounce_loop = 2
                        break
                    }
                    let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
                    let cos4_b: rec.F32x4 = splat4(cos_b)
                    let pdf4_b: rec.F32x4 = splat4(bs_pdf)
                    let beta_up: rec.F32x4 = vec.fmul_f32x4(beta, vec.fdiv_f32x4(vec.fmul_f32x4(bs_f, cos4_b), pdf4_b))
                    let is_sp: bool = (bs_fl & 4) != 0
                    let spec_b_next: i32 = is_sp as i32
                    let any_ns_next: i32 = any_ns | !is_sp as i32
                    let is_tr: bool = (bs_fl & 2) != 0
                    let eta_sc_next: f32 = if is_tr { eta_sc * (bs_eta * bs_eta) } else { eta_sc }
                    let is_prop_e: bool = (bs_fl & 8) != 0
                    var mis_pdf_b: f32 = 0.0
                    if is_prop_e {
                        if is_prep {
                            let pdf_mis_pp: f32 = bxdf.bsdf_prepared_pdf(prep_bsdf, si_ns, bs_wi, lams)
                            mis_pdf_b = pdf_mis_pp
                        } else {
                            let pdf_mis_p: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, sample_wo, bs_wi, lams, do_reg)
                            mis_pdf_b = pdf_mis_p
                        }
                    } else {
                        mis_pdf_b = bs_pdf
                    }
                    var beta_next: rec.F32x4 = rec.zero_f32x4()
                    if depth_next > 1 {
                        let ves: rec.F32x4 = splat4(eta_sc_next)
                        let max_rr: f32 = spec4_max(vec.fmul_f32x4(beta_up, ves))
                        if max_rr < 1.0 as f32 {
                            let q0: f32 = 1.0 as f32 - max_rr
                            let q1: f32 = if q0 >= 0.0 as f32 { q0 } else { 0.0 as f32 }
                            let q: f32 = if q1 <= 1.0 as f32 { q1 } else { 1.0 as f32 }
                            let u_rr: f32 = film_camera.sampler_get_1d(samp)
                            if !(u_rr >= q) {
                                exit_bounce_loop = 3
                                break
                            }
                            let omq: f32 = 1.0 as f32 - q
                            if !(omq > 0.0 as f32) {
                                exit_bounce_loop = 3
                                break
                            }
                            let survival: rec.F32x4 = splat4(omq)
                            let beta_rr: rec.F32x4 = vec.fdiv_f32x4(beta_up, survival)
                            beta_next = beta_rr
                        } else {
                            beta_next = beta_up
                        }
                    } else {
                        beta_next = beta_up
                    }
                    let nray: rec.Ray = ray_interaction.spawn_ray(si, bs_wi)
                    let nro: rec.Vec3f = nray.origin
                    let nrd: rec.Vec3f = nray.direction
                    var keep_diff: bool = false
                    if can_carry && (spec_b_next != 0) {
                        let spawned: bool = ray_interaction.specular_ray_diffs(si, ray_diff, uv_diffs.uv, bs_wi, bs_fl, bs_eta)
                        keep_diff = spawned
                    } else {
                        keep_diff = false
                    }
                    live_diff = keep_diff
                    depth = depth_next
                    through_interface = 0
                    L = L_after_nee
                    beta = beta_next
                    eta_sc = eta_sc_next
                    spec_b = spec_b_next
                    any_ns = any_ns_next
                    local_prev_pdf = mis_pdf_b
                    local_prev_p = si_p
                    local_prev_n = ls_n
                    local_prev_ns = si_ns
                    ro = nro
                    rd = nrd
                    continue
                }
            }
        }
        if live_diff {
            ray_interaction.skip_ray_diffs(si, ray_diff)
        }
        let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
        let iro: rec.Vec3f = iray.origin
        through_interface = 1
        L = L_after_emit
        spec_b = 1
        ro = iro
    }
    match exit_bounce_loop {
        0 => {
            let has_inf0: bool = n_inf > 0
            if !((has_inf0 && (inf_ids != 0)) && has_lights1) {
                return L
            }
            var ii: i32 = 0
            var L_inf: rec.F32x4 = L
            while !(ii >= n_inf) {
                let ilid: i32 = mem.load_i32(inf_ids + ii as u32 as i64 as usize * 4)
                let il_ge0: bool = ilid >= 0
                var L_inf1: rec.F32x4 = rec.zero_f32x4()
                if il_ge0 && (ilid < n_lights) {
                    let ilt: usize = lights_2 + ilid as u32 as i64 as usize * layout.PBRT_LIGHT_SIZE
                    let Le_inf: rec.F32x4 = lights.light_le_ray(ilt, ro, rd, lams)
                    let iblk: i32 = spectrum.spec_is_black(Le_inf)
                    if iblk != 0 {
                        L_inf1 = L_inf
                    } else {
                        let d0_i: bool = depth == 0
                        var wi_f: f32 = 0.0
                        if d0_i || (spec_b != 0) {
                            wi_f = 1.0 as f32
                        } else {
                            let pl_i: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n, ilid)
                            let lpdf_i: f32 = lights.light_pdf_li(ilt, local_prev_p, local_prev_p, local_prev_n, rd, 1, rec.zero_vec2f())
                            let w_i: f32 = sampling.power_heuristic(1, local_prev_pdf, 1, pl_i * lpdf_i)
                            wi_f = w_i
                        }
                        let L_ia: rec.F32x4 = vec.fadd_f32x4(L_inf, mis_emission(beta, wi_f, Le_inf))
                        L_inf1 = L_ia
                    }
                } else {
                    L_inf1 = L_inf
                }
                let ii1: i32 = ii + 1
                ii = ii1
                L_inf = L_inf1
            }
            return L_inf
        }
        1 => {
            return L_after_emit
        }
        2 => {
            return L_after_nee
        }
        _ => {
            return L_after_nee
        }
    }
}

pub fn path_li(sc: usize, ray0: rec.Ray, swl: rec.SampledWavelengths, samp: usize) -> rec.F32x4 {
    let swl_a: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    codec.write_sampled_wavelengths(swl_a, swl)
    let r: rec.F32x4 = path_li_ex(sc, ray0, swl_a, samp, rec.zero_vec2f(), rec.zero_vec2f(), 0.0 as f32, 0.0 as f32, 0, 0)
    return r
}

fn path_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, vctx: usize) {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let vis_storage: usize = mem.stack(layout.VISIBLE_SIZE, 16)
    let swl_a: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    let w_cam_a: usize = mem.stack(4, 4)
    let cam_md: usize = vctx + layout.PATH_RENDER_CTX_CAMERA_DIFFERENTIALS
    let sc: usize = mem.load_usize(vctx + layout.PATH_RENDER_CTX_SCENE)
    let diff_scale: f32 = mem.load_f32(vctx + layout.PATH_RENDER_CTX_DIFFERENTIAL_SCALE)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let vis_flags: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
    let gbuffer_2: bool = (vis_flags & 7) == 1
    let visible: usize = if gbuffer_2 { vis_storage } else { 0 }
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
                let p_film0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
                let p_film: rec.Vec2f = vec.with_vec2f_1(p_film0, fy)
                let u_time: f32 = cs_sample.time
                let u_lens: rec.Vec2f = cs_sample.lens
                let ray: rec.Ray = film_camera.camera_generate_ray_weighted(cam, p_film, u_lens, u_time, w_cam_a)
                let w_cam: f32 = mem.load_f32(w_cam_a)
                let w_cam_ok: bool = w_cam > 0.0 as f32
                codec.write_sampled_wavelengths(swl_a, swl)
                mem.store_i32(vis_storage, 0)
                var L: rec.F32x4 = rec.zero_f32x4()
                if w_cam_ok {
                    let L0: rec.F32x4 = path_li_ex(sc, ray, swl_a, samp, p_film, u_lens, u_time, diff_scale, cam_md, visible)
                    let vw_cam: rec.F32x4 = splat4(w_cam)
                    let L_scaled: rec.F32x4 = vec.fmul_f32x4(L0, vw_cam)
                    L = L_scaled
                } else {
                    L = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                var acc_next: rec.F64x4 = rec.zero_f64x4()
                if pix_ok_e {
                    let swl_out: rec.SampledWavelengths = codec.read_sampled_wavelengths(swl_a)
                    if gbuffer_2 {
                        gbuffer.gbuffer_add(film, visible, px, py, sensor_lut, L, swl_out, fw, ir, mc)
                    }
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

pub fn render_path_film(sc: usize) -> f32 {
    let ctx: usize = mem.stack(layout.PATH_RENDER_CTX_SIZE, 8)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let spp_r: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let ds_sampled: f32 = film_camera.camera_diff_scale(spp_r)
    let fixed_pixel: bool = scene.scene_jitter_disabled(sc, 1)
    let ds_r: f32 = if fixed_pixel { 1.0 as f32 } else { ds_sampled }
    mem.store_usize(ctx + layout.PATH_RENDER_CTX_SCENE, sc)
    mem.store_f32(ctx + layout.PATH_RENDER_CTX_DIFFERENTIAL_SCALE, ds_r)
    film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, ctx + layout.PATH_RENDER_CTX_CAMERA_DIFFERENTIALS)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(path_tile_worker), ctx)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sec)
    return sec
}

pub fn render_path(sc: usize, out_path_override: usize) -> i32 {
    render_path_film(sc)
    let spp_raw: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let wok: i32 = scene.scene_write_film(sc, out_path_override, 1.0 as f32 / (if spp_raw > 0 { spp_raw } else { 1 }) as f32)
    return wok
}
