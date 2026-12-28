use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.diffuse
use formats.image
use integrators.bdpt
use integrators.simplevol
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
use runtime.args_log
use scene.scene
use std.native as mem

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

fn spec4_is_achrom(v: rec.F32x4) -> bool {
    let v0: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v, rec.zero_f32x4())
    return vec.pack_flagx4(vec.oeq_f32x4_to_flagx4(v, v0)) == 15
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

// Safe exp(-dt * sigma_maj) avoiding 0 * +inf = NaN
fn safe_exp_neg_dt(sig: rec.F32x4, dt_in: f32) -> rec.F32x4 {
    let dt: f32 = if dt_in < 3.4028235e38 as f32 { dt_in } else { 3.4028235e38 as f32 }
    let vndt: rec.F32x4 = splat4(-dt)
    let is_z: rec.Flagx4 = vec.ole_f32x4_to_flagx4(sig, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let arg: rec.F32x4 = vec.select_f32x4(is_z, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, vec.fmul_f32x4(sig, vndt))
    let res: rec.F32x4 = spectrum.fast_exp4(arg)
    return res
}

// Tag Material "interface" (kind == 6) / null-material spheres with bit 1 of swaps_handedness
fn volpath_tag_shape_arr(shapes: usize, n_shapes: i32, mats: usize, n_mats: i32) {
    let s_null: bool = shapes == 0
    if s_null || (n_shapes <= 0) {
        return
    }
    var i: i32 = 0
    loop {
        let sh: usize = shapes + i as i64 as usize * layout.PBRT_SHAPE_SIZE
        let kind: i32 = mem.load_i32(sh + layout.PBRT_SHAPE_KIND)
        if kind == 0 {
            let al_id: i32 = mem.load_i32(sh + layout.PBRT_SHAPE_AREA_LIGHT_ID)
            if al_id < 0 {
                var visit_set_tag: bool = false
                let mat_id: i32 = mem.load_i32(sh + layout.PBRT_SHAPE_MAT_ID)
                if mat_id < 0 {
                    visit_set_tag = true
                } else {
                    let m_ok0: bool = mats != 0
                    if m_ok0 && (mat_id < n_mats) {
                        let mk: i32 = mem.load_i32(mats + mat_id as i64 as usize * layout.PBRT_MATERIAL_SIZE)
                        if mk == 6 {
                            visit_set_tag = true
                        }
                    }
                }
                if visit_set_tag {
                    let swp: usize = sh + layout.PBRT_SHAPE_SWAPS_HANDEDNESS
                    let sw: i32 = mem.load_i32(swp)
                    mem.store_i32(swp, sw | 2)
                }
            }
        }
        let i1: i32 = i + 1
        if !(i1 < n_shapes) {
            break
        }
        i = i1
    }
}

fn volpath_tag_interface_shapes(sc: usize) {
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let shs: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
    let n_shs: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
    volpath_tag_shape_arr(shs, n_shs, mats, n_mats)
    let aux: usize = mem.load_usize(sc + layout.PBRT_SCENE_ACCEL_AUX)
    if aux == 0 {
        return
    }
    let prs: usize = mem.load_usize(aux + layout.PBRT_SCENE_AUX_PROTOTYPES)
    let n_prs: i32 = mem.load_i32(aux + layout.PBRT_SCENE_AUX_N_PROTOTYPES)
    let pr_ok0: bool = prs != 0
    if !(pr_ok0 && (n_prs > 0)) {
        return
    }
    var pi: i32 = 0
    loop {
        let pr: usize = mem.load_usize(prs + pi as i64 as usize * 8)
        if pr != 0 {
            let psh: usize = mem.load_usize(pr + layout.PBRT_PROTO_SHAPES)
            let pnsh: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_SHAPES)
            volpath_tag_shape_arr(psh, pnsh, mats, n_mats)
        }
        let pi1: i32 = pi + 1
        if !(pi1 < n_prs) {
            break
        }
        pi = pi1
    }
}

fn volpath_sample_ld_ex(sc: usize, si_ptr: usize, uv_diffs: rec.TextureDiffs, p_med: rec.Vec3f, wo_med: rec.Vec3f, med_id: i32, g_med: f32, lams: rec.F32x4, samp: usize, beta: rec.F32x4, r_p: rec.F32x4, has_iface: i32, bsdf_mode: i32, do_reg: i32, tile_acc_d: usize, tile_acc_t: usize, tile_acc_med: usize, prep_bsdf: usize) -> rec.F32x4 {
    let p_l_a: usize = mem.stack(4, 4)
    let sp_a: usize = mem.stack(4, 4)
    let ltmax_a: usize = mem.stack(4, 4)
    let light_n: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let light_err: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rt_tr_a: usize = mem.stack(4, 4)
    let rt_rl_a: usize = mem.stack(4, 4)
    let rt_ru_a: usize = mem.stack(4, 4)
    let s_si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let mcache: usize = mem.stack(layout.MED_RAY_CACHE_SIZE, 16)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let media_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let n_media: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let no_l0: bool = n_lights <= 0
    if no_l0 || (lights_2 == 0) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let is_surf: bool = si_ptr != 0
    var ctx_p: rec.Vec3f = rec.zero_vec3f()
    var ref_p: rec.Vec3f = rec.zero_vec3f()
    var ref_wo: rec.Vec3f = rec.zero_vec3f()
    var ls_norm: rec.Vec3f = rec.zero_vec3f()
    var ref_ns: rec.Vec3f = rec.zero_vec3f()
    var ref_dpdu: rec.Vec3f = rec.zero_vec3f()
    var ref_uv: rec.Vec2f = rec.zero_vec2f()
    var ref_mat: i32 = 0
    var ref_tri: i32 = 0
    if is_surf {
        let ref_p_s: rec.Vec3f = codec.read_vec3f(si_ptr + layout.SURFACE_INTERACTION_P)
        let wo_s: rec.Vec3f = codec.read_vec3f(si_ptr + layout.SURFACE_INTERACTION_WO)
        let ns_s: rec.Vec3f = codec.read_vec3f(si_ptr + layout.SURFACE_INTERACTION_SHADING_NORMAL)
        let ng_s: rec.Vec3f = codec.read_vec3f(si_ptr + layout.SURFACE_INTERACTION_NORMAL)
        let ls_n: rec.Vec3f = lights.light_context_normal(lsamp, ng_s, ns_s)
        let dpdu_s: rec.Vec3f = codec.read_vec3f(si_ptr + layout.SURFACE_INTERACTION_SHADING_DPDU)
        let uv_s: rec.Vec2f = codec.read_vec2f(si_ptr + layout.SURFACE_INTERACTION_UV)
        let mat_s: i32 = mem.load_i32(si_ptr + layout.SURFACE_INTERACTION_MATERIAL)
        let tri_s: i32 = mem.load_i32(si_ptr + layout.SURFACE_INTERACTION_FACE)
        let valid_mats: bool = mats != 0
        if !(valid_mats && (mat_s as u32 < n_mats as u32)) {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let mat: usize = mats + mat_s as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
        let material_kind: i32 = mem.load_i32(mat)
        let ctx_surface: rec.Vec3f = bxdf.direct_light_origin(si_ptr, prep_bsdf, if bsdf_mode == 2 || diffuse.enabled(sc) { 0 } else { material_kind })
        ctx_p = ctx_surface
        ref_p = ref_p_s
        ref_wo = wo_s
        ls_norm = ls_n
        ref_ns = ns_s
        ref_dpdu = dpdu_s
        ref_uv = uv_s
        ref_mat = mat_s
        ref_tri = tri_s
    } else {
        ctx_p = p_med
        ref_p = p_med
        ref_wo = wo_med
        ls_norm = rec.zero_vec3f()
        ref_ns = rec.zero_vec3f()
        ref_dpdu = rec.zero_vec3f()
        ref_uv = rec.zero_vec2f()
        ref_mat = -1
        ref_tri = -1
    }
    let u_ls: f32 = film_camera.sampler_get_1d(samp)
    let u_l2: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let pick_lid: rec.I32F32Result = lights.light_sampler_sample_remapped(lsamp, ctx_p, ls_norm, u_ls, p_l_a)
    let lid: i32 = pick_lid.a
    let p_l: f32 = mem.load_f32(p_l_a)
    let lid_ok0: bool = lid >= 0
    let lid_ok1: bool = lid < n_lights
    let pl_ok: bool = p_l > 0.0 as f32
    if !((lid_ok0 && lid_ok1) && pl_ok) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let ls: rec.LightLiSample = lights.volpath_sample_li(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, meshes, ctx_p, ref_ns, u_l2, pick_lid.b, lams, light_n, light_err)
    let ls_L: rec.F32x4 = ls.radiance
    let ls_wi: rec.Vec3f = ls.wi
    let ls_pdf: f32 = ls.pdf
    let ls_pl: rec.Vec3f = ls.point
    let ls_delta: i32 = ls.is_delta
    let v_ok: bool = ls.valid != 0
    let lp_ok: bool = ls_pdf > 0.0 as f32
    let lblk: i32 = spectrum.spec_is_black(ls_L)
    let not_lb: bool = lblk == 0
    if !((v_ok && lp_ok) && not_lb) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let p_light: f32 = p_l * ls_pdf
    var f_hat: rec.F32x4 = rec.zero_f32x4()
    var scat_pdf: f32 = 0.0
    if is_surf {
        var f_b: rec.F32x4 = rec.zero_f32x4()
        match bsdf_mode {
            1 => {
                let f_b_diel: rec.F32x4 = bxdf.dielectric_f_and_pdf_world_reg(mats + ref_mat as i64 as usize * layout.PBRT_MATERIAL_SIZE, ref_ns, ref_dpdu, ref_wo, ls_wi, 0, lams.x, do_reg, sp_a)
                f_b = f_b_diel
            }
            2 => {
                let reta_p: usize = (mats + ref_mat as i64 as usize * layout.PBRT_MATERIAL_SIZE) + layout.PBRT_MATERIAL_ETA
                let reta_w: f32 = mem.load_f32(reta_p)
                let f_b_sw: rec.F32x4 = bssrdf.bssrdf_sw_f_and_pdf_world(ref_ns, ls_wi, reta_w, sp_a)
                f_b = f_b_sw
            }
            _ => {
                if prep_bsdf != 0 {
                    let f_b_prep: rec.F32x4 = bxdf.bsdf_prepared_f_and_pdf(prep_bsdf, ref_ns, ls_wi, lams, 0, sp_a)
                    f_b = f_b_prep
                } else {
                    let f_b_std: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, ref_mat, textures, ref_p, ref_tri, ref_ns, ref_dpdu, ref_uv, uv_diffs, ref_wo, ls_wi, lams, 0, do_reg, sp_a)
                    f_b = f_b_std
                }
            }
        }
        let cos_b: f32 = linalg_shims.abs_dot_normal(ls_wi, ref_ns)
        let vcos_b: rec.F32x4 = splat4(cos_b)
        let fh_s: rec.F32x4 = vec.fmul_f32x4(f_b, vcos_b)
        let sp_s: f32 = mem.load_f32(sp_a)
        f_hat = fh_s
        scat_pdf = sp_s
    } else {
        let dw_p: f32 = linalg_shims.vec3_dot(ref_wo, ls_wi)
        let ph_v: f32 = scattering.hg_p(dw_p, g_med)
        let fh_m: rec.F32x4 = splat4(ph_v)
        f_hat = fh_m
        scat_pdf = ph_v
    }
    let fblk: i32 = spectrum.spec_is_black(f_hat)
    if fblk != 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let endpoint_n: rec.Vec3f = codec.read_vec3f(light_n)
    let ls_err: rec.Vec3f = codec.read_vec3f(light_err)
    var lro0: rec.Vec3f = rec.zero_vec3f()
    var lrd0: rec.Vec3f = rec.zero_vec3f()
    var lmed0: i32 = 0
    var ltm0: f32 = 0.0
    if is_surf {
        let sr_s: rec.Ray = ray_interaction.spawn_ray_to_interaction(si_ptr, ls_pl, ls_err, endpoint_n, ltmax_a)
        let sro_s: rec.Vec3f = sr_s.origin
        let srd_s: rec.Vec3f = sr_s.direction
        let smed_s: i32 = sr_s.medium
        let stm_s: f32 = mem.load_f32(ltmax_a)
        lro0 = sro_s
        lrd0 = srd_s
        lmed0 = smed_s
        ltm0 = stm_s
    } else {
        let srd_m: rec.Vec3f = ray_interaction.shadow_direction(p_med, ls_pl, ls_err, endpoint_n)
        lro0 = p_med
        lrd0 = srd_m
        lmed0 = med_id
        ltm0 = 0.9999 as f32
    }
    let one4: rec.F32x4 = splat4(1.0 as f32)
    let hm0: bool = n_media > 0
    let no_med: bool = !(hm0 && (media_2 != 0))
    let vac_and_nomed: bool = no_med && (lmed0 < 0)
    var T_fin: rec.F32x4 = rec.zero_f32x4()
    var rl_fin0: rec.F32x4 = rec.zero_f32x4()
    var ru_fin0: rec.F32x4 = rec.zero_f32x4()
    if vac_and_nomed && (has_iface == 0) {
        let d2_f: f32 = linalg_shims.vec3_len_sq(lrd0)
        if d2_f > 0.0 as f32 {
            let occ_f: i32 = bvh.bvh_intersect_p(bvh_2, lro0, lrd0, ltm0)
            if occ_f != 0 {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            T_fin = one4
            rl_fin0 = one4
            ru_fin0 = one4
        } else {
            T_fin = one4
            rl_fin0 = one4
            ru_fin0 = one4
        }
    } else {
        var lro: rec.Vec3f = lro0
        var lrd: rec.Vec3f = lrd0
        var lmed: i32 = lmed0
        var ltm: f32 = ltm0
        var T_ray: rec.F32x4 = one4
        var rl_t: rec.F32x4 = one4
        var ru_t: rec.F32x4 = one4
        var rng_ready: bool = false
        var exit_tr_loop: i32 = 0
        loop {
            let d2: f32 = media.majorant_len_sq(lrd)
            if !(d2 > 0.0 as f32) {
                T_fin = T_ray
                rl_fin0 = rl_t
                ru_fin0 = ru_t
                exit_tr_loop = 0
                break
            }
            let shit: i32 = bvh.bvh_intersect(bvh_2, lro, lrd, ltm, s_si)
            let is_shit: bool = shit != 0
            if is_shit {
                let sm_id: i32 = mem.load_i32(s_si + layout.SURFACE_INTERACTION_MATERIAL)
                let sm_ok0: bool = mats != 0
                let sm_ok1: bool = sm_id >= 0
                let sm_ok2: bool = sm_id < n_mats
                if (sm_ok0 && sm_ok1) && sm_ok2 {
                    let smk: i32 = mem.load_i32(mats + sm_id as i64 as usize * layout.PBRT_MATERIAL_SIZE)
                    if smk != 6 {
                        exit_tr_loop = 1
                        break
                    }
                }
            }
            let has_med0: bool = lmed >= 0
            let has_med1: bool = lmed < n_media
            let has_med2: bool = media_2 != 0
            var T_after_med: rec.F32x4 = rec.zero_f32x4()
            var rl_after_med: rec.F32x4 = rec.zero_f32x4()
            var ru_after_med: rec.F32x4 = rec.zero_f32x4()
            var rng_after_med: bool = false
            if (has_med0 && has_med1) && has_med2 {
                let st_hit: f32 = mem.load_f32(s_si + layout.SURFACE_INTERACTION_T)
                let seg_tmax_raw: f32 = if is_shit { st_hit } else { ltm }
                let dlen: f32 = ffi.sqrt_f32(d2)
                if !(dlen > 0.0 as f32) {
                    exit_tr_loop = 1
                    break
                }
                if !rng_ready {
                    // A vacuum or opaque blocker consumes no shadow samples.
                    // Keep this stream across the remaining medium boundaries.
                    let u0 = film_camera.sampler_get_1d(samp)
                    let u1 = film_camera.sampler_get_1d(samp)
                    sampling.seed_medium_rng(rng, u0, u1)
                }
                let lrd_unit: rec.Vec3f = media.majorant_unit(lrd, dlen)
                let seg_tmax_n: f32 = seg_tmax_raw * dlen
                let med_ptr: usize = media_2 + lmed as i64 as usize * layout.PBRT_MEDIUM_SIZE
                let sh_cached_med: i32 = mem.load_i32(tile_acc_med)
                if lmed != sh_cached_med {
                    media.medium_nvdb_accs_init(med_ptr, tile_acc_d, tile_acc_t)
                    mem.store_i32(tile_acc_med, lmed)
                }
                var visit_rt_gen_init: bool = false
                let rt_tmax0: f32 = spec4_max(T_ray)
                if rt_tmax0 > 0.0 as f32 {
                    let rt_rl_avg: f32 = spectrum.spec_avg(rl_t)
                    let rt_ru_avg: f32 = spectrum.spec_avg(ru_t)
                    let rt_rl_n: f32 = rt_rl_avg / rt_tmax0
                    let rt_ru_n: f32 = rt_ru_avg / rt_tmax0
                    let rt_ach: i32 = media.medium_nvdb_ratio_track_achrom(med_ptr, lro, lrd_unit, seg_tmax_n, tile_acc_d, rng, 1.0 as f32, rt_rl_n, rt_ru_n, rt_tr_a, rt_rl_a, rt_ru_a)
                    if rt_ach != 0 {
                        let rt_sc_tr: f32 = mem.load_f32(rt_tr_a)
                        if !(rt_sc_tr > 0.0 as f32) {
                            exit_tr_loop = 1
                            break
                        }
                        let rt_vtr: rec.F32x4 = splat4(rt_sc_tr)
                        let Tr_ach: rec.F32x4 = vec.fmul_f32x4(T_ray, rt_vtr)
                        let rt_ru_raw: f32 = mem.load_f32(rt_ru_a)
                        let rt_has_ru: bool = rt_ru_n > 0.0 as f32
                        let rt_ru_den: f32 = if rt_has_ru { rt_ru_n } else { 1.0 as f32 }
                        let rt_sc_ru: f32 = if rt_has_ru { rt_ru_raw / rt_ru_den } else { 0.0 as f32 }
                        let rt_vru: rec.F32x4 = splat4(rt_sc_ru)
                        let ru_ach: rec.F32x4 = vec.fmul_f32x4(ru_t, rt_vru)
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
                    media.medium_iter_init_cached(med_ptr, lro, lrd_unit, seg_tmax_n, lams, iter, mcache, 0)
                    let u_rt0: f32 = film_camera.rng_uniform_f32(rng)
                    var T_maj_s: rec.F32x4 = one4
                    var Tr_s: rec.F32x4 = T_ray
                    var rl_s: rec.F32x4 = rl_t
                    var ru_s: rec.F32x4 = ru_t
                    var u_rt_s: f32 = u_rt0
                    var exit_rt_seg_loop: i32 = 0
                    loop {
                        let seg: rec.MajorantSeg = media.medium_iter_next(iter)
                        let seg_t0: f32 = seg.t_min
                        let seg_t1: f32 = seg.t_max
                        let seg_maj: rec.F32x4 = seg.sigma_maj
                        if seg.valid == 0 {
                            exit_rt_seg_loop = 0
                            break
                        }
                        let maj0: f32 = seg_maj.x
                        if maj0 <= 0.0 as f32 {
                            let ez: rec.F32x4 = safe_exp_neg_dt(seg_maj, seg_t1 - seg_t0)
                            let T_maj_zc: rec.F32x4 = vec.fmul_f32x4(T_maj_s, ez)
                            T_maj_s = T_maj_zc
                            continue
                        }
                        var t_cur: f32 = seg_t0
                        var T_maj_in: rec.F32x4 = T_maj_s
                        var Tr_in: rec.F32x4 = Tr_s
                        var rl_in: rec.F32x4 = rl_s
                        var ru_in: rec.F32x4 = ru_s
                        var u_in: f32 = u_rt_s
                        var u_rt_n: f32 = 0.0
                        var exit_rt_in_loop: i32 = 0
                        loop {
                            let dt_step: f32 = sampling.sample_exponential(u_in, maj0)
                            let t_next: f32 = t_cur + dt_step
                            u_rt_n = film_camera.rng_uniform_f32(rng)
                            if !(t_next < seg_t1) {
                                exit_rt_in_loop = 0
                                break
                            }
                            let st_r: rec.F32x4 = media.medium_sample_sigma_t_ray(med_ptr, lro, lrd_unit, t_next, lams, tile_acc_d, mcache)
                            let sn_r: rec.F32x4 = spectrum.spec_clamp_zero(vec.fsub_f32x4(seg_maj, st_r))
                            let ea: rec.F32x4 = safe_exp_neg_dt(seg_maj, t_next - t_cur)
                            let Tm_hit: rec.F32x4 = vec.fmul_f32x4(T_maj_in, ea)
                            let pdf_rt: f32 = Tm_hit.x * maj0
                            if !(pdf_rt > 0.0 as f32) {
                                exit_rt_in_loop = 1
                                break
                            }
                            let vpdf_rt: rec.F32x4 = splat4(pdf_rt)
                            let tm_sn: rec.F32x4 = vec.fmul_f32x4(Tm_hit, sn_r)
                            let tm_mj: rec.F32x4 = vec.fmul_f32x4(Tm_hit, seg_maj)
                            let r_sn_g: rec.F32x4 = vec.fdiv_f32x4(tm_sn, vpdf_rt)
                            let r_mj_g: rec.F32x4 = vec.fdiv_f32x4(tm_mj, vpdf_rt)
                            let Tr_up: rec.F32x4 = vec.fmul_f32x4(Tr_in, r_sn_g)
                            let rl_up_g: rec.F32x4 = vec.fmul_f32x4(rl_in, r_mj_g)
                            let ru_up_g: rec.F32x4 = vec.fmul_f32x4(ru_in, r_sn_g)
                            let avg_rr: f32 = spectrum.spec_avg(vec.fadd_f32x4(rl_up_g, ru_up_g))
                            if !(avg_rr > 0.0 as f32) {
                                exit_rt_in_loop = 1
                                break
                            }
                            let tr_max: f32 = spec4_max(Tr_up)
                            var Tr_rr: rec.F32x4 = rec.zero_f32x4()
                            if (tr_max / avg_rr) < 0.05 as f32 {
                                let u_rr: f32 = film_camera.rng_uniform_f32(rng)
                                if u_rr < 0.75 as f32 {
                                    exit_rt_in_loop = 1
                                    break
                                }
                                let v4_sc: rec.F32x4 = splat4(4.0 as f32)
                                let Tr_sc: rec.F32x4 = vec.fmul_f32x4(Tr_up, v4_sc)
                                Tr_rr = Tr_sc
                            } else {
                                Tr_rr = Tr_up
                            }
                            let tb_r: i32 = spectrum.spec_is_black(Tr_rr)
                            if tb_r != 0 {
                                exit_rt_in_loop = 1
                                break
                            }
                            t_cur = t_next
                            T_maj_in = one4
                            Tr_in = Tr_rr
                            rl_in = rl_up_g
                            ru_in = ru_up_g
                            u_in = u_rt_n
                        }
                        if exit_rt_in_loop != 0 {
                            exit_rt_seg_loop = 1
                            break
                        }
                        let ee: rec.F32x4 = safe_exp_neg_dt(seg_maj, seg_t1 - t_cur)
                        let T_maj_end_c: rec.F32x4 = vec.fmul_f32x4(T_maj_in, ee)
                        T_maj_s = T_maj_end_c
                        Tr_s = Tr_in
                        rl_s = rl_in
                        ru_s = ru_in
                        u_rt_s = u_rt_n
                    }
                    if exit_rt_seg_loop != 0 {
                        exit_tr_loop = 1
                        break
                    }
                    let tm_f0: f32 = T_maj_s.x
                    if !(tm_f0 > 0.0 as f32) {
                        exit_tr_loop = 1
                        break
                    }
                    let vtm0: rec.F32x4 = splat4(tm_f0)
                    let tr_rat: rec.F32x4 = vec.fdiv_f32x4(T_maj_s, vtm0)
                    let Tr_fm: rec.F32x4 = vec.fmul_f32x4(Tr_s, tr_rat)
                    let rl_fm: rec.F32x4 = vec.fmul_f32x4(rl_s, tr_rat)
                    let ru_fm: rec.F32x4 = vec.fmul_f32x4(ru_s, tr_rat)
                    T_after_med = Tr_fm
                    rl_after_med = rl_fm
                    ru_after_med = ru_fm
                    rng_after_med = true
                }
            } else {
                T_after_med = T_ray
                rl_after_med = rl_t
                ru_after_med = ru_t
                rng_after_med = rng_ready
            }
            let tb_m: i32 = spectrum.spec_is_black(T_after_med)
            if tb_m != 0 {
                exit_tr_loop = 1
                break
            }
            if !is_shit {
                T_fin = T_after_med
                rl_fin0 = rl_after_med
                ru_fin0 = ru_after_med
                exit_tr_loop = 0
                break
            }
            let sh_inm_p: usize = s_si + layout.SURFACE_INTERACTION_INSIDE
            let sh_outm_p: usize = s_si + layout.SURFACE_INTERACTION_OUTSIDE
            let sh_inm: i32 = mem.load_i32(sh_inm_p)
            let sh_outm: i32 = mem.load_i32(sh_outm_p)
            let sh_in_neg: bool = sh_inm < 0
            if sh_in_neg && (sh_outm < 0) {
                mem.store_i32(sh_inm_p, lmed)
                mem.store_i32(sh_outm_p, lmed)
            }
            let nr_sh: rec.Ray = ray_interaction.spawn_ray_to_interaction(s_si, ls_pl, ls_err, endpoint_n, ltmax_a)
            let lro_n: rec.Vec3f = nr_sh.origin
            let lrd_n: rec.Vec3f = nr_sh.direction
            let lmed_n: i32 = nr_sh.medium
            let ltm_n: f32 = mem.load_f32(ltmax_a)
            lro = lro_n
            lrd = lrd_n
            lmed = lmed_n
            ltm = ltm_n
            T_ray = T_after_med
            rl_t = rl_after_med
            ru_t = ru_after_med
            rng_ready = rng_after_med
        }
        if exit_tr_loop != 0 {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
    }
    let is_dl: bool = ls_delta != 0
    let not_dl: bool = !is_dl
    var scat_pdf_fin: f32 = 0.0
    if ((scat_pdf < 0.0 as f32) && is_surf) && not_dl {
        if prep_bsdf != 0 {
            let sp_fb_p: f32 = bxdf.bsdf_prepared_pdf(prep_bsdf, ref_ns, ls_wi, lams)
            scat_pdf_fin = sp_fb_p
        } else {
            let sp_fb: f32 = bxdf.bsdf_pdf_diff_reg(mats, ref_mat, textures, ref_p, ref_tri, ref_ns, ref_dpdu, ref_uv, uv_diffs, ref_wo, ls_wi, lams, do_reg)
            scat_pdf_fin = sp_fb
        }
    } else {
        scat_pdf_fin = scat_pdf
    }
    let vpl: rec.F32x4 = splat4(p_light)
    let vsp: rec.F32x4 = splat4(scat_pdf_fin)
    let rl_fin: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(rl_fin0, r_p), vpl)
    let rl_sum: rec.F32x4 = vec.fadd_f32x4(rl_fin, vec.fmul_f32x4(vec.fmul_f32x4(ru_fin0, r_p), vsp))
    let mis_vec: rec.F32x4 = if is_dl { rl_fin } else { rl_sum }
    let denom: f32 = spectrum.spec_avg(mis_vec)
    if !(denom > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let vden: rec.F32x4 = splat4(denom)
    let c2: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(beta, f_hat), T_fin), ls_L)
    return vec.fdiv_f32x4(c2, vden)
}

pub fn volpath_sample_ld(sc: usize, si_ptr: usize, p_med: rec.Vec3f, wo_med: rec.Vec3f, med_id: i32, g_med: f32, lams: rec.F32x4, samp: usize, beta: rec.F32x4, r_p: rec.F32x4) -> rec.F32x4 {
    let acc_d: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let acc_t: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let acc_med: usize = mem.stack(4, 4)
    mem.store_i32(acc_med, -1)
    let hi: i32 = bdpt.scene_has_interface(sc)
    let r: rec.F32x4 = volpath_sample_ld_ex(sc, si_ptr, rec.zero_texture_diffs(), p_med, wo_med, med_id, g_med, lams, samp, beta, r_p, hi, 0, 0, acc_d, acc_t, acc_med, 0)
    return r
}

fn volpath_sss_step(sc: usize, mp_chk: usize, mat_id: i32, si: usize, uv_diffs: rec.TextureDiffs, med_id: i32, lams: rec.F32x4, samp: usize, has_iface: i32, L_after_nee: rec.F32x4, beta_up: rec.F32x4, ru_post: rec.F32x4, tile_acc_d: usize, tile_acc_t: usize, tile_acc_med: usize, out: usize) {
    let pi_si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let sss_wt: usize = mem.stack(16, 16)
    let sss_ru_sc: usize = mem.stack(16, 16)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let u_p1: f32 = film_camera.sampler_get_1d(samp)
    let u_p2: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let p_ok: i32 = bssrdf.bssrdf_probe_sample(sc + layout.PBRT_SCENE_BVH, mp_chk, mat_id, textures, si, uv_diffs, lams, u_p1, u_p2, samp, pi_si, sss_wt, sss_ru_sc)
    if p_ok == 0 {
        codec.write_f32x4(out + layout.VOLPATH_SSS_OUT_RADIANCE, L_after_nee)
        mem.store_i32(out + layout.VOLPATH_SSS_OUT_VALID, 0)
        return
    }
    let pi_inm_p: usize = pi_si + layout.SURFACE_INTERACTION_INSIDE
    let pi_outm_p: usize = pi_si + layout.SURFACE_INTERACTION_OUTSIDE
    let pi_inm: i32 = mem.load_i32(pi_inm_p)
    let pi_outm: i32 = mem.load_i32(pi_outm_p)
    let pi_in_neg: bool = pi_inm < 0
    if pi_in_neg && (pi_outm < 0) {
        mem.store_i32(pi_inm_p, med_id)
        mem.store_i32(pi_outm_p, med_id)
    }
    let wt_v: rec.F32x4 = codec.read_f32x4(sss_wt)
    let ru_sc_v: rec.F32x4 = codec.read_f32x4(sss_ru_sc)
    let beta_sss: rec.F32x4 = vec.fmul_f32x4(beta_up, wt_v)
    let ru_sss: rec.F32x4 = vec.fmul_f32x4(ru_post, ru_sc_v)
    let pi_ns: rec.Vec3f = codec.read_vec3f(pi_si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let sss_eta: f32 = mem.load_f32(mp_chk + layout.PBRT_MATERIAL_ETA)
    let hl0: bool = n_lights > 0
    var L_after_sss_nee: rec.F32x4 = rec.zero_f32x4()
    if hl0 && (lights_2 != 0) {
        let Ld_sw: rec.F32x4 = volpath_sample_ld_ex(sc, pi_si, rec.zero_texture_diffs(), rec.zero_vec3f(), rec.zero_vec3f(), -1, 0.0 as f32, lams, samp, beta_sss, ru_sss, has_iface, 2, 0, tile_acc_d, tile_acc_t, tile_acc_med, 0)
        let L_sss_nee: rec.F32x4 = vec.fadd_f32x4(L_after_nee, Ld_sw)
        L_after_sss_nee = L_sss_nee
    } else {
        L_after_sss_nee = L_after_nee
    }
    film_camera.sampler_get_1d(samp)
    let u_sw: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let pi_dpdu: rec.Vec3f = codec.read_vec3f(pi_si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let sw_s: rec.BSDFSample = bssrdf.bssrdf_sw_sample_world(pi_ns, pi_dpdu, u_sw, sss_eta)
    let sw_f: rec.F32x4 = sw_s.f
    let sw_wi: rec.Vec3f = sw_s.wi
    let sw_pdf: f32 = sw_s.pdf
    let sw_fl_ok: bool = sw_s.flags != 0
    let sw_p_ok: bool = sw_pdf > 0.0 as f32
    let sw_blk: i32 = spectrum.spec_is_black(sw_f)
    let sw_nblk: bool = sw_blk == 0
    if !((sw_fl_ok && sw_p_ok) && sw_nblk) {
        codec.write_f32x4(out + layout.VOLPATH_SSS_OUT_RADIANCE, L_after_sss_nee)
        mem.store_i32(out + layout.VOLPATH_SSS_OUT_VALID, 0)
        return
    }
    let cos_swi: f32 = linalg_shims.abs_dot_normal(sw_wi, pi_ns)
    let vcos_sw: rec.F32x4 = splat4(cos_swi)
    let vsw_p: rec.F32x4 = splat4(sw_pdf)
    let beta_sw: rec.F32x4 = vec.fmul_f32x4(beta_sss, vec.fdiv_f32x4(vec.fmul_f32x4(sw_f, vcos_sw), vsw_p))
    let rl_sw: rec.F32x4 = vec.fdiv_f32x4(ru_sss, vsw_p)
    mem.copy(si, pi_si, layout.SURFACE_INTERACTION_SIZE as i64 as usize)
    codec.write_f32x4(out + layout.VOLPATH_SSS_OUT_RADIANCE, L_after_sss_nee)
    codec.write_f32x4(out + layout.VOLPATH_SSS_OUT_BETA, beta_sw)
    codec.write_f32x4(out + layout.VOLPATH_SSS_OUT_RU, ru_sss)
    codec.write_f32x4(out + layout.VOLPATH_SSS_OUT_RL, rl_sw)
    codec.write_vec3f(out + layout.VOLPATH_SSS_OUT_WI, sw_wi)
    mem.store_i32(out + layout.VOLPATH_SSS_OUT_VALID, 1)
}

fn volpath_li_ex(sc: usize, ray0: rec.Ray, swl_p: usize, samp: usize, has_iface: i32, tile_acc_d: usize, tile_acc_t: usize, tile_acc_med: usize, pfilm: rec.Vec2f, ulens: rec.Vec2f, utime: f32, diff_scale: f32, cam_md: usize, visible: usize) -> rec.F32x4 {
    let ray_diff: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let prep_bsdf: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let sss_out: usize = mem.stack(layout.VOLPATH_SSS_OUT_SIZE, 16)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let mcache: usize = mem.stack(layout.MED_RAY_CACHE_SIZE, 16)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let wi_ph_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let dt_t_a: usize = mem.stack(4, 4)
    let dt_rl_a: usize = mem.stack(4, 4)
    let dt_g_a: usize = mem.stack(4, 4)
    let dt_L_a: usize = mem.stack(16, 16)
    let lams: rec.F32x4 = codec.read_f32x4(swl_p + layout.SAMPLED_WAVELENGTHS_LAMBDA)
    let lam0: f32 = lams.x
    let ro0: rec.Vec3f = ray0.origin
    let rd0: rec.Vec3f = ray0.direction
    let med0: i32 = ray0.medium
    let cam_li: usize = sc + layout.PBRT_SCENE_CAMERA
    let has_diffs_cfg: bool = diff_scale > 0.0 as f32
    let ik_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    let ei_v: i32 = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
    let ik_le1: bool = ik_v as u32 <= 1 as u32
    let use_reg_cfg: i32 = (ik_le1 && (ei_v != 0)) as i32
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let lsamp: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let textures: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let media_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let n_media: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let one4: rec.F32x4 = splat4(1.0 as f32)
    let scene_tex: bool = textures != 0
    let vis_active: bool = visible != 0
    let enable_diffs: bool = has_diffs_cfg && (scene_tex || vis_active)
    var live_diff: bool = enable_diffs
    var depth: i32 = 0
    var through_interface: i32 = 0
    var L: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    var beta: rec.F32x4 = one4
    var r_u: rec.F32x4 = one4
    var r_l: rec.F32x4 = one4
    var eta_sc: f32 = 1.0 as f32
    var spec_b: i32 = 0
    var any_ns: i32 = 0
    var local_prev_p: rec.Vec3f = ro0
    var local_prev_n: rec.Vec3f = rec.zero_vec3f()
    var local_prev_ns: rec.Vec3f = rec.zero_vec3f()
    var ro: rec.Vec3f = ro0
    var rd: rec.Vec3f = rd0
    var med_id: i32 = med0
    var exit_bounce_loop: i32 = 0
    var L_dt: rec.F32x4 = rec.zero_f32x4()
    var L_post: rec.F32x4 = rec.zero_f32x4()
    var beta_post: rec.F32x4 = rec.zero_f32x4()
    var ru_post: rec.F32x4 = rec.zero_f32x4()
    var rl_post: rec.F32x4 = rec.zero_f32x4()
    var L_ms: rec.F32x4 = rec.zero_f32x4()
    var L_in: rec.F32x4 = rec.zero_f32x4()
    var L_em: rec.F32x4 = rec.zero_f32x4()
    var L_med_sc: rec.F32x4 = rec.zero_f32x4()
    var L_after_al: rec.F32x4 = rec.zero_f32x4()
    var L_after_nee: rec.F32x4 = rec.zero_f32x4()
    var L_after_sss_nee: rec.F32x4 = rec.zero_f32x4()
    var L_cur_surf: rec.F32x4 = rec.zero_f32x4()
    loop {
        let rd_len_sq: f32 = media.majorant_len_sq(rd)
        if !(rd_len_sq > 0.0 as f32) {
            exit_bounce_loop = 0
            break
        }
        let hit: i32 = bvh.bvh_intersect(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si)
        let is_hit: bool = hit != 0
        let in_med0: bool = med_id >= 0
        let in_med1: bool = med_id < n_media
        let in_med2: bool = media_2 != 0
        if (in_med0 && in_med1) && in_med2 {
            let si_t: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
            let tmax_m0: f32 = if is_hit { si_t } else { mem.f32_from_bits(0x7f800000) }
            let rd_len: f32 = ffi.sqrt_f32(rd_len_sq)
            if !(rd_len > 0.0 as f32) {
                exit_bounce_loop = 0
                break
            }
            let rd_n: rec.Vec3f = media.majorant_unit(rd, rd_len)
            let tmax_m: f32 = tmax_m0 * rd_len
            let u_h0: f32 = film_camera.sampler_get_1d(samp)
            let u_h1: f32 = film_camera.sampler_get_1d(samp)
            sampling.seed_medium_rng(rng, u_h0, u_h1)
            let u_maj0: f32 = film_camera.sampler_get_1d(samp)
            let med_p: usize = media_2 + med_id as i64 as usize * layout.PBRT_MEDIUM_SIZE
            let cached_med_id: i32 = mem.load_i32(tile_acc_med)
            if med_id != cached_med_id {
                media.medium_nvdb_accs_init(med_p, tile_acc_d, tile_acc_t)
                mem.store_i32(tile_acc_med, med_id)
            }
            var visit_m_sca_nee: bool = false
            codec.write_f32x4(dt_L_a, L)
            let dt_ru_avg: f32 = spectrum.spec_avg(r_u)
            let dt_ru_pos: bool = dt_ru_avg > 0.0 as f32
            let dt_ru_den: f32 = if dt_ru_pos { dt_ru_avg } else { 1.0 as f32 }
            let dt_iru: f32 = if dt_ru_pos { 1.0 as f32 / dt_ru_den } else { 0.0 as f32 }
            let dt_rc: i32 = media.medium_nvdb_delta_track_achrom_emit(med_p, ro, rd_n, tmax_m, u_maj0, -1.0, tile_acc_d, tile_acc_t, rng, lams, (depth < max_depth) as i32, beta, dt_iru, dt_L_a, dt_t_a, dt_rl_a, dt_g_a)
            var mt_sca: f32 = 0.0
            var g_sca: f32 = 0.0
            var L_sca_in: rec.F32x4 = rec.zero_f32x4()
            var beta_med_sc_f: rec.F32x4 = rec.zero_f32x4()
            var ru_med_sc_f: rec.F32x4 = rec.zero_f32x4()
            var depth_med_f: i32 = 0
            if dt_rc >= 0 {
                L_dt = codec.read_f32x4(dt_L_a)
                if dt_rc == 2 {
                    exit_bounce_loop = 4
                    break
                }
                if dt_rc == 1 {
                    let dt_hit_md: bool = depth >= max_depth
                    let dt_b_blk: i32 = spectrum.spec_is_black(beta)
                    let dt_ru_blk: i32 = spectrum.spec_is_black(r_u)
                    if dt_hit_md || ((dt_b_blk | dt_ru_blk) != 0) {
                        exit_bounce_loop = 4
                        break
                    }
                    let dt_t_v: f32 = mem.load_f32(dt_t_a)
                    let dt_g_v: f32 = mem.load_f32(dt_g_a)
                    let depth_dt: i32 = depth + 1
                    mt_sca = dt_t_v
                    g_sca = dt_g_v
                    L_sca_in = L_dt
                    beta_med_sc_f = beta
                    ru_med_sc_f = r_u
                    depth_med_f = depth_dt
                    visit_m_sca_nee = true
                } else {
                    let dt_rl_sc: f32 = mem.load_f32(dt_rl_a)
                    let dt_vrl: rec.F32x4 = splat4(dt_rl_sc)
                    let rl_dt: rec.F32x4 = vec.fmul_f32x4(r_l, dt_vrl)
                    let dt_ub_blk: i32 = spectrum.spec_is_black(beta)
                    let dt_uru_blk: i32 = spectrum.spec_is_black(r_u)
                    if (dt_ub_blk | dt_uru_blk) != 0 {
                        exit_bounce_loop = 4
                        break
                    }
                    L_post = L_dt
                    beta_post = beta
                    ru_post = r_u
                    rl_post = rl_dt
                }
            } else {
                media.medium_iter_init_cached(med_p, ro, rd_n, tmax_m, lams, iter, mcache, 1)
                var Tm_s: rec.F32x4 = one4
                L_ms = L
                var b_ms: rec.F32x4 = beta
                var ru_ms: rec.F32x4 = r_u
                var rl_ms: rec.F32x4 = r_l
                var um_s: f32 = u_maj0
                var exit_m_seg_loop: i32 = 0
                var b_in: rec.F32x4 = rec.zero_f32x4()
                var ru_in: rec.F32x4 = rec.zero_f32x4()
                var mt_next: f32 = 0.0
                var Tm_ev: rec.F32x4 = rec.zero_f32x4()
                var ss_m: rec.F32x4 = rec.zero_f32x4()
                var g_m: f32 = 0.0
                var ss0: f32 = 0.0
                loop {
                    let mseg: rec.MajorantSeg = media.medium_iter_next(iter)
                    let ms_t0: f32 = mseg.t_min
                    let ms_t1: f32 = mseg.t_max
                    let ms_maj: rec.F32x4 = mseg.sigma_maj
                    if mseg.valid == 0 {
                        exit_m_seg_loop = 0
                        break
                    }
                    let mm0: f32 = ms_maj.x
                    if mm0 <= 0.0 as f32 {
                        let mez: rec.F32x4 = safe_exp_neg_dt(ms_maj, ms_t1 - ms_t0)
                        let Tm_zc: rec.F32x4 = vec.fmul_f32x4(Tm_s, mez)
                        Tm_s = Tm_zc
                        continue
                    }
                    var mt_cur: f32 = ms_t0
                    var Tm_in: rec.F32x4 = Tm_s
                    L_in = L_ms
                    b_in = b_ms
                    ru_in = ru_ms
                    var rl_in: rec.F32x4 = rl_ms
                    var u_in_m: f32 = um_s
                    var u_maj_n: f32 = 0.0
                    var exit_m_in_loop: i32 = 0
                    loop {
                        let mdt_st: f32 = sampling.sample_exponential(u_in_m, mm0)
                        mt_next = mt_cur + mdt_st
                        u_maj_n = film_camera.rng_uniform_f32(rng)
                        if !(mt_next < ms_t1) {
                            exit_m_in_loop = 0
                            break
                        }
                        let b_blk: i32 = spectrum.spec_is_black(b_in)
                        if b_blk != 0 {
                            exit_m_in_loop = 1
                            break
                        }
                        let mea: rec.F32x4 = safe_exp_neg_dt(ms_maj, mt_next - mt_cur)
                        Tm_ev = vec.fmul_f32x4(Tm_in, mea)
                        let mp: rec.MediumProps = media.medium_sample_point_ray(med_p, ro, rd_n, mt_next, lams, tile_acc_d, tile_acc_t, mcache)
                        let sa_m: rec.F32x4 = mp.sigma_a
                        ss_m = mp.sigma_s
                        let le_m: rec.F32x4 = mp.le
                        g_m = mp.phase_g
                        let d_lt_md: bool = depth < max_depth
                        let le_blk: i32 = spectrum.spec_is_black(le_m)
                        if d_lt_md && (le_blk == 0) {
                            let pdf_em: f32 = mm0 * Tm_ev.x
                            if pdf_em > 0.0 as f32 {
                                let vpe: rec.F32x4 = splat4(pdf_em)
                                let bp: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(b_in, Tm_ev), vpe)
                                let re: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(ru_in, ms_maj), Tm_ev), vpe)
                                let re_avg: f32 = spectrum.spec_avg(re)
                                if re_avg > 0.0 as f32 {
                                    let vre: rec.F32x4 = splat4(re_avg)
                                    let L_em_v: rec.F32x4 = vec.fadd_f32x4(L_in, vec.fdiv_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(bp, sa_m), le_m), vre))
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
                        ss0 = ss_m.x
                        let p_abs: f32 = sa_m.x / mm0
                        let p_sca: f32 = ss0 / mm0
                        let p_as: f32 = p_abs + p_sca
                        let p_nul0: f32 = (1.0 as f32 - p_abs) - p_sca
                        let p_nul: f32 = if p_nul0 > 0.0 as f32 { p_nul0 } else { 0.0 as f32 }
                        let p_tot: f32 = p_as + p_nul
                        let um_ev: f32 = film_camera.rng_uniform_f32(rng)
                        let um_sc: f32 = um_ev * p_tot
                        if um_sc < p_abs {
                            exit_m_in_loop = 2
                            break
                        }
                        if um_sc < p_as {
                            exit_m_in_loop = 3
                            break
                        }
                        let sn_m: rec.F32x4 = spectrum.spec_clamp_zero(vec.fsub_f32x4(ms_maj, vec.fadd_f32x4(sa_m, ss_m)))
                        let pdf_nl: f32 = Tm_ev.x * sn_m.x
                        if !(pdf_nl > 0.0 as f32) {
                            exit_m_in_loop = 2
                            break
                        }
                        let vpnl: rec.F32x4 = splat4(pdf_nl)
                        let tm_sn_m: rec.F32x4 = vec.fmul_f32x4(Tm_ev, sn_m)
                        let tm_mj_m: rec.F32x4 = vec.fmul_f32x4(Tm_ev, ms_maj)
                        let r_sn_m: rec.F32x4 = vec.fdiv_f32x4(tm_sn_m, vpnl)
                        let r_mj_m: rec.F32x4 = vec.fdiv_f32x4(tm_mj_m, vpnl)
                        let b_null_g: rec.F32x4 = vec.fmul_f32x4(b_in, r_sn_m)
                        let ru_null_g: rec.F32x4 = vec.fmul_f32x4(ru_in, r_sn_m)
                        let rl_null_g: rec.F32x4 = vec.fmul_f32x4(rl_in, r_mj_m)
                        let bn_blk: i32 = spectrum.spec_is_black(b_null_g)
                        let rn_blk: i32 = spectrum.spec_is_black(ru_null_g)
                        if (bn_blk | rn_blk) != 0 {
                            exit_m_in_loop = 2
                            break
                        }
                        mt_cur = mt_next
                        Tm_in = one4
                        L_in = L_em
                        b_in = b_null_g
                        ru_in = ru_null_g
                        rl_in = rl_null_g
                        u_in_m = u_maj_n
                    }
                    match exit_m_in_loop {
                        0 => {
                            let mee: rec.F32x4 = safe_exp_neg_dt(ms_maj, ms_t1 - mt_cur)
                            let Tm_end_c: rec.F32x4 = vec.fmul_f32x4(Tm_in, mee)
                            Tm_s = Tm_end_c
                            L_ms = L_in
                            b_ms = b_in
                            ru_ms = ru_in
                            rl_ms = rl_in
                            um_s = u_maj_n
                            continue
                        }
                        1 => {
                            exit_m_seg_loop = 1
                            break
                        }
                        2 => {
                            exit_m_seg_loop = 2
                            break
                        }
                        _ => {
                            exit_m_seg_loop = 3
                            break
                        }
                    }
                }
                match exit_m_seg_loop {
                    0 => {
                        let tm_u0: f32 = Tm_s.x
                        if !(tm_u0 > 0.0 as f32) {
                            exit_bounce_loop = 1
                            break
                        }
                        let vtmu0: rec.F32x4 = splat4(tm_u0)
                        let unsc_rat: rec.F32x4 = vec.fdiv_f32x4(Tm_s, vtmu0)
                        let b_unsc: rec.F32x4 = vec.fmul_f32x4(b_ms, unsc_rat)
                        let ru_unsc: rec.F32x4 = vec.fmul_f32x4(ru_ms, unsc_rat)
                        let rl_unsc: rec.F32x4 = vec.fmul_f32x4(rl_ms, unsc_rat)
                        let bu_blk: i32 = spectrum.spec_is_black(b_unsc)
                        let ruu_blk: i32 = spectrum.spec_is_black(ru_unsc)
                        if (bu_blk | ruu_blk) != 0 {
                            exit_bounce_loop = 1
                            break
                        }
                        L_post = L_ms
                        beta_post = b_unsc
                        ru_post = ru_unsc
                        rl_post = rl_unsc
                    }
                    1 => {
                        exit_bounce_loop = 2
                        break
                    }
                    2 => {
                        exit_bounce_loop = 3
                        break
                    }
                    _ => {
                        if depth >= max_depth {
                            exit_bounce_loop = 3
                            break
                        }
                        let depth_med: i32 = depth + 1
                        let pdf_sc: f32 = Tm_ev.x * ss0
                        if !(pdf_sc > 0.0 as f32) {
                            exit_bounce_loop = 3
                            break
                        }
                        let vpsc: rec.F32x4 = splat4(pdf_sc)
                        let sc_rat: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(Tm_ev, ss_m), vpsc)
                        let beta_med_sc: rec.F32x4 = vec.fmul_f32x4(b_in, sc_rat)
                        let ru_med_sc: rec.F32x4 = vec.fmul_f32x4(ru_in, sc_rat)
                        let bs_blk: i32 = spectrum.spec_is_black(beta_med_sc)
                        let rs_blk: i32 = spectrum.spec_is_black(ru_med_sc)
                        if (bs_blk | rs_blk) != 0 {
                            exit_bounce_loop = 3
                            break
                        }
                        mt_sca = mt_next
                        g_sca = g_m
                        L_sca_in = L_em
                        beta_med_sc_f = beta_med_sc
                        ru_med_sc_f = ru_med_sc
                        depth_med_f = depth_med
                        visit_m_sca_nee = true
                    }
                }
            }
            if visit_m_sca_nee {
                let mpt: rec.Vec3f = ray_interaction.ray_at(ro, rd_n, mt_sca)
                let wo_m: rec.Vec3f = linalg_shims.vec3_neg(rd)
                let Ld_med: rec.F32x4 = volpath_sample_ld_ex(sc, 0, rec.zero_texture_diffs(), mpt, wo_m, med_id, g_sca, lams, samp, beta_med_sc_f, ru_med_sc_f, has_iface, 0, 0, tile_acc_d, tile_acc_t, tile_acc_med, 0)
                L_med_sc = vec.fadd_f32x4(L_sca_in, Ld_med)
                let u_ph: rec.Vec2f = film_camera.sampler_get_2d(samp)
                let pdf_ph: f32 = scattering.hg_sample(wo_m, g_sca, u_ph, wi_ph_a)
                if !(pdf_ph > 0.0 as f32) {
                    exit_bounce_loop = 10
                    break
                }
                let wi_med_sc: rec.Vec3f = codec.read_vec3f(wi_ph_a)
                let phase_density: rec.F32x4 = splat4(pdf_ph)
                let rl_med_sc: rec.F32x4 = vec.fdiv_f32x4(ru_med_sc_f, phase_density)
                live_diff = false
                depth = depth_med_f
                through_interface = 0
                L = L_med_sc
                beta = beta_med_sc_f
                r_u = ru_med_sc_f
                r_l = rl_med_sc
                spec_b = 0
                any_ns = 1
                local_prev_p = mpt
                local_prev_n = rec.zero_vec3f()
                local_prev_ns = rec.zero_vec3f()
                ro = mpt
                rd = wi_med_sc
                continue
            }
        } else {
            L_post = L
            beta_post = beta
            ru_post = r_u
            rl_post = r_l
        }
        if !is_hit {
            exit_bounce_loop = 5
            break
        }
        let si_inm_p: usize = si + layout.SURFACE_INTERACTION_INSIDE
        let si_outm_p: usize = si + layout.SURFACE_INTERACTION_OUTSIDE
        let si_inm: i32 = mem.load_i32(si_inm_p)
        let si_outm: i32 = mem.load_i32(si_outm_p)
        let inm_neg: bool = si_inm < 0
        if inm_neg && (si_outm < 0) {
            mem.store_i32(si_inm_p, med_id)
            mem.store_i32(si_outm_p, med_id)
        }
        let si_p_ptr: usize = si + layout.SURFACE_INTERACTION_P
        let si_n_ptr: usize = si + layout.SURFACE_INTERACTION_NORMAL
        let si_mat_ptr: usize = si + layout.SURFACE_INTERACTION_MATERIAL
        let si_p: rec.Vec3f = codec.read_vec3f(si_p_ptr)
        let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
        let si_n: rec.Vec3f = codec.read_vec3f(si_n_ptr)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        var mats: usize = scene_mats
        let mat_id0: i32 = mem.load_i32(si_mat_ptr)
        let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let has_al0: bool = al_id >= 0
        let has_al1: bool = al_id < n_lights
        let has_al2: bool = lights_2 != 0
        if (has_al0 && has_al1) && has_al2 {
            let alt: usize = lights_2 + al_id as i64 as usize * layout.PBRT_LIGHT_SIZE
            let Le_al: rec.F32x4 = lights.light_area_l(alt, si_n, si_uv, si_wo, lams)
            let ablk: i32 = spectrum.spec_is_black(Le_al)
            if ablk != 0 {
                L_after_al = L_post
            } else {
                let d0_a: bool = depth == 0
                var den_a: f32 = 0.0
                if d0_a || (spec_b != 0) {
                    let den_anm: f32 = spectrum.spec_avg(ru_post)
                    den_a = den_anm
                } else {
                    let pl_a: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n, al_id)
                    let light_meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                    let lpdf_a: f32 = lights.path_area_pdf(alt, light_meshes, si_tri, local_prev_p, local_prev_ns, si_p, si_n, rd)
                    let vpla: rec.F32x4 = splat4(pl_a * lpdf_a)
                    let den_am: f32 = spectrum.spec_avg(vec.fadd_f32x4(ru_post, vec.fmul_f32x4(rl_post, vpla)))
                    den_a = den_am
                }
                if den_a > 0.0 as f32 {
                    let vda: rec.F32x4 = splat4(den_a)
                    let L_al: rec.F32x4 = vec.fadd_f32x4(L_post, vec.fdiv_f32x4(vec.fmul_f32x4(beta_post, Le_al), vda))
                    L_after_al = L_al
                } else {
                    L_after_al = L_post
                }
            }
        } else {
            L_after_al = L_post
        }
        if live_diff && ((depth | through_interface) == 0) {
            film_camera.camera_ray_diffs(cam_li, pfilm, ulens, utime, diff_scale, ro0, rd0, ray_diff)
        }
        let mat_ok0: bool = mats != 0
        let mat_ok1: bool = mat_id0 >= 0
        let mat_ok2: bool = mat_id0 < n_mats
        if (mat_ok0 && mat_ok1) && mat_ok2 {
            var visit_after_mix: bool = false
            let mp_chk0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk_chk0: i32 = mem.load_i32(mp_chk0)
            let is_mix_e: bool = mk_chk0 == 9
            var mat_id: i32 = 0
            var mp_chk: usize = 0
            var mk_chk: i32 = 0
            if is_mix_e {
                let mat_id_rm: i32 = bxdf.resolve_mix_material(mats, n_mats, mat_id0, textures, si)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mem.store_i32(si_mat_ptr, mat_id_rm)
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
                if mk_chk != 6 {
                    let hit_max: bool = depth >= max_depth
                    let capture: bool = vis_active && (depth == 0)
                    if hit_max && !capture {
                        exit_bounce_loop = 6
                        break
                    }
                    let f12_mv: i32 = mem.load_i32(mp_chk + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
                    let has_sp_ex: bool = (f12_mv & 65280) != 0
                    if has_sp_ex {
                        spectrum.swl_terminate_secondary_ptr(swl_p)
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
                    if live_diff {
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
                            uv_diffs = rec.zero_texture_diffs()
                            can_carry = false
                        }
                    }
                    let has_bm_e: bool = has_bm
                    if has_bm_e {
                        materials.apply_bump_map_diff(mats, n_mats, textures, si, uv_diffs)
                    }
                    let si_ns_ptr: usize = si + layout.SURFACE_INTERACTION_SHADING_NORMAL
                    let si_ns: rec.Vec3f = codec.read_vec3f(si_ns_ptr)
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
                            exit_bounce_loop = 6
                            break
                        }
                    }
                    let depth_surf: i32 = depth + 1
                    let has_lights0: bool = n_lights > 0
                    let has_lights: bool = has_lights0 && (lights_2 != 0)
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
                    let run_nee: bool = has_lights && (is_delta_i == 0)
                    let is_cd_p: bool = mk_chk == 4
                    let want_prep0: bool = run_nee || (is_cd_p || (mk_chk == 5))
                    var is_prep: bool = false
                    if want_prep0 && !is_sss {
                        let prep_ok_i: i32 = bxdf.bsdf_prepare(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, lams, do_reg, prep_bsdf)
                        let prep_ok: bool = prep_ok_i != 0
                        is_prep = prep_ok
                    } else {
                        is_prep = false
                    }
                    let prep_arg: usize = if is_prep { prep_bsdf } else { 0 }
                    if run_nee {
                        let Ld_s: rec.F32x4 = volpath_sample_ld_ex(sc, si, uv_diffs, rec.zero_vec3f(), rec.zero_vec3f(), -1, 0.0 as f32, lams, samp, beta_post, ru_post, has_iface, is_sss as i32, do_reg, tile_acc_d, tile_acc_t, tile_acc_med, prep_arg)
                        let L_nee: rec.F32x4 = vec.fadd_f32x4(L_after_al, Ld_s)
                        L_after_nee = L_nee
                    } else {
                        L_after_nee = L_after_al
                    }
                    let uc: f32 = film_camera.sampler_get_1d(samp)
                    let u_bs: rec.Vec2f = film_camera.sampler_get_2d(samp)
                    var bs: rec.BSDFSample = rec.zero_bsdfsample()
                    if is_sss {
                        let bs_s: rec.BSDFSample = bxdf.dielectric_sample_world_reg(mp_chk, si_ns, si_dpdu, si_wo, uc, u_bs, 0, lam0, do_reg)
                        bs = bs_s
                    } else {
                        if is_prep {
                            let bs_p: rec.BSDFSample = bxdf.bsdf_prepared_sample(prep_bsdf, si_ns, si_dpdu, uc, u_bs, lams, 0)
                            bs = bs_p
                        } else {
                            let bs_d: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, uc, u_bs, lams, 0, do_reg)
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
                    if !((fl_ok && pdf_ok) && not_bblk) {
                        exit_bounce_loop = 7
                        break
                    }
                    let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
                    let cos4_b: rec.F32x4 = splat4(cos_b)
                    let pdf4_b: rec.F32x4 = splat4(bs_pdf)
                    let beta_up: rec.F32x4 = vec.fmul_f32x4(beta_post, vec.fdiv_f32x4(vec.fmul_f32x4(bs_f, cos4_b), pdf4_b))
                    let is_sp: bool = (bs_fl & 4) != 0
                    let spec_b_surf: i32 = is_sp as i32
                    let any_ns_surf: i32 = any_ns | !is_sp as i32
                    var rl_surf: rec.F32x4 = rec.zero_f32x4()
                    if is_sp {
                        rl_surf = ru_post
                    } else {
                        let is_prop_e: bool = (bs_fl & 8) != 0
                        var mis_pdf0: f32 = 0.0
                        if is_prop_e {
                            if is_prep {
                                let pdf_mis_pp: f32 = bxdf.bsdf_prepared_pdf(prep_bsdf, si_ns, bs_wi, lams)
                                mis_pdf0 = pdf_mis_pp
                            } else {
                                let pdf_mis_p: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, textures, si_p, si_tri, si_ns, si_dpdu, si_uv, uv_diffs, si_wo, bs_wi, lams, do_reg)
                                mis_pdf0 = pdf_mis_p
                            }
                        } else {
                            mis_pdf0 = bs_pdf
                        }
                        let mis_pdf: f32 = if mis_pdf0 > 0.0 as f32 { mis_pdf0 } else { bs_pdf }
                        let vmis: rec.F32x4 = splat4(mis_pdf)
                        let rl_nonspec: rec.F32x4 = vec.fdiv_f32x4(ru_post, vmis)
                        rl_surf = rl_nonspec
                    }
                    let is_tr: bool = (bs_fl & 2) != 0
                    let eta_sc_surf: f32 = if is_tr { eta_sc * (bs_eta * bs_eta) } else { eta_sc }
                    let do_sss_e: bool = is_sss && is_tr
                    var cur_p_surf: rec.Vec3f = rec.zero_vec3f()
                    var cur_ng_surf: rec.Vec3f = rec.zero_vec3f()
                    var cur_ns_surf: rec.Vec3f = rec.zero_vec3f()
                    var cur_wi_surf: rec.Vec3f = rec.zero_vec3f()
                    var beta_cur_surf: rec.F32x4 = rec.zero_f32x4()
                    var ru_cur_surf: rec.F32x4 = rec.zero_f32x4()
                    var rl_cur_surf: rec.F32x4 = rec.zero_f32x4()
                    var spec_b_cur: i32 = 0
                    var any_ns_cur: i32 = 0
                    if do_sss_e {
                        volpath_sss_step(sc, mp_chk, mat_id, si, uv_diffs, med_id, lams, samp, has_iface, L_after_nee, beta_up, ru_post, tile_acc_d, tile_acc_t, tile_acc_med, sss_out)
                        L_after_sss_nee = codec.read_f32x4(sss_out + layout.VOLPATH_SSS_OUT_RADIANCE)
                        let sss_ok_i: i32 = mem.load_i32(sss_out + layout.VOLPATH_SSS_OUT_VALID)
                        if sss_ok_i == 0 {
                            exit_bounce_loop = 8
                            break
                        }
                        let beta_sw: rec.F32x4 = codec.read_f32x4(sss_out + layout.VOLPATH_SSS_OUT_BETA)
                        let ru_sss: rec.F32x4 = codec.read_f32x4(sss_out + layout.VOLPATH_SSS_OUT_RU)
                        let rl_sw: rec.F32x4 = codec.read_f32x4(sss_out + layout.VOLPATH_SSS_OUT_RL)
                        let sw_wi: rec.Vec3f = codec.read_vec3f(sss_out + layout.VOLPATH_SSS_OUT_WI)
                        let pi_p: rec.Vec3f = codec.read_vec3f(si_p_ptr)
                        let pi_ns: rec.Vec3f = codec.read_vec3f(si_ns_ptr)
                        let pi_ng: rec.Vec3f = codec.read_vec3f(si_n_ptr)
                        cur_p_surf = pi_p
                        cur_ng_surf = pi_ng
                        cur_ns_surf = pi_ns
                        cur_wi_surf = sw_wi
                        L_cur_surf = L_after_sss_nee
                        beta_cur_surf = beta_sw
                        ru_cur_surf = ru_sss
                        rl_cur_surf = rl_sw
                        spec_b_cur = 0
                        any_ns_cur = 1
                    } else {
                        cur_p_surf = si_p
                        cur_ng_surf = si_n
                        cur_ns_surf = si_ns
                        cur_wi_surf = bs_wi
                        L_cur_surf = L_after_nee
                        beta_cur_surf = beta_up
                        ru_cur_surf = ru_post
                        rl_cur_surf = rl_surf
                        spec_b_cur = spec_b_surf
                        any_ns_cur = any_ns_surf
                    }
                    let local_prev_ls_n: rec.Vec3f = lights.light_context_normal(lsamp, cur_ng_surf, cur_ns_surf)
                    let u_rr_s: f32 = film_camera.sampler_get_1d(samp)
                    var beta_surf: rec.F32x4 = rec.zero_f32x4()
                    if depth_surf > 1 {
                        let ru_avg: f32 = spectrum.spec_avg(ru_cur_surf)
                        if ru_avg > 0.0 as f32 {
                            let rr_sc: f32 = eta_sc_surf / ru_avg
                            let b_surf_max: f32 = spec4_max(beta_cur_surf)
                            let rr_max: f32 = b_surf_max * rr_sc
                            if rr_max < 1.0 as f32 {
                                let q0: f32 = 1.0 as f32 - rr_max
                                let q1: f32 = if q0 >= 0.0 as f32 { q0 } else { 0.0 as f32 }
                                let q: f32 = if q1 <= 1.0 as f32 { q1 } else { 1.0 as f32 }
                                if !(u_rr_s >= q) {
                                    exit_bounce_loop = 9
                                    break
                                }
                                let omq: f32 = 1.0 as f32 - q
                                if !(omq > 0.0 as f32) {
                                    exit_bounce_loop = 9
                                    break
                                }
                                let survival: rec.F32x4 = splat4(omq)
                                let beta_rr: rec.F32x4 = vec.fdiv_f32x4(beta_cur_surf, survival)
                                beta_surf = beta_rr
                            } else {
                                beta_surf = beta_cur_surf
                            }
                        } else {
                            beta_surf = beta_cur_surf
                        }
                    } else {
                        beta_surf = beta_cur_surf
                    }
                    let nray: rec.Ray = ray_interaction.spawn_ray(si, cur_wi_surf)
                    let nro_surf: rec.Vec3f = nray.origin
                    let nrd_surf: rec.Vec3f = nray.direction
                    let nmed_surf: i32 = nray.medium
                    var keep_diff: bool = false
                    if can_carry && (spec_b_cur != 0) {
                        let spawned: bool = ray_interaction.specular_ray_diffs(si, ray_diff, uv_diffs.uv, bs_wi, bs_fl, bs_eta)
                        keep_diff = spawned
                    } else {
                        keep_diff = false
                    }
                    live_diff = keep_diff
                    depth = depth_surf
                    through_interface = 0
                    L = L_cur_surf
                    beta = beta_surf
                    r_u = ru_cur_surf
                    r_l = rl_cur_surf
                    eta_sc = eta_sc_surf
                    spec_b = spec_b_cur
                    any_ns = any_ns_cur
                    local_prev_p = cur_p_surf
                    local_prev_n = local_prev_ls_n
                    local_prev_ns = cur_ns_surf
                    ro = nro_surf
                    rd = nrd_surf
                    med_id = nmed_surf
                    continue
                }
            }
        }
        if live_diff {
            ray_interaction.skip_ray_diffs(si, ray_diff)
        }
        let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
        let iro: rec.Vec3f = iray.origin
        let imed_next: i32 = iray.medium
        through_interface = 1
        L = L_after_al
        beta = beta_post
        r_u = ru_post
        r_l = rl_post
        ro = iro
        med_id = imed_next
    }
    match exit_bounce_loop {
        0 => {
            return L
        }
        1 => {
            return L_ms
        }
        2 => {
            return L_in
        }
        3 => {
            return L_em
        }
        4 => {
            return L_dt
        }
        5 => {
            let has_inf0: bool = n_inf > 0
            let has_inf1: bool = inf_ids != 0
            let has_inf2: bool = lights_2 != 0
            if !((has_inf0 && has_inf1) && has_inf2) {
                return L_post
            }
            var ii: i32 = 0
            var L_inf: rec.F32x4 = L_post
            while !(ii >= n_inf) {
                let ilid: i32 = mem.load_i32(inf_ids + ii as i64 as usize * 4)
                let il_ge0: bool = ilid >= 0
                var L_inf1: rec.F32x4 = rec.zero_f32x4()
                if il_ge0 && (ilid < n_lights) {
                    let ilt: usize = lights_2 + ilid as i64 as usize * layout.PBRT_LIGHT_SIZE
                    let Le_inf: rec.F32x4 = lights.light_le_ray(ilt, ro, rd, lams)
                    let iblk: i32 = spectrum.spec_is_black(Le_inf)
                    if iblk != 0 {
                        L_inf1 = L_inf
                    } else {
                        let d0_i: bool = depth == 0
                        var den_i: f32 = 0.0
                        if d0_i || (spec_b != 0) {
                            let den_inm: f32 = spectrum.spec_avg(ru_post)
                            den_i = den_inm
                        } else {
                            let pl_i: f32 = lights.light_sampler_pmf(lsamp, local_prev_p, local_prev_n, ilid)
                            let lpdf_i: f32 = lights.light_pdf_li(ilt, local_prev_p, local_prev_p, local_prev_n, rd, 1)
                            let vpli: rec.F32x4 = splat4(pl_i * lpdf_i)
                            let den_im: f32 = spectrum.spec_avg(vec.fadd_f32x4(ru_post, vec.fmul_f32x4(rl_post, vpli)))
                            den_i = den_im
                        }
                        if den_i > 0.0 as f32 {
                            let vdi: rec.F32x4 = splat4(den_i)
                            let L_ia: rec.F32x4 = vec.fadd_f32x4(L_inf, vec.fdiv_f32x4(vec.fmul_f32x4(beta_post, Le_inf), vdi))
                            L_inf1 = L_ia
                        } else {
                            L_inf1 = L_inf
                        }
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
        6 => {
            return L_after_al
        }
        7 => {
            return L_after_nee
        }
        8 => {
            return L_after_sss_nee
        }
        9 => {
            return L_cur_surf
        }
        _ => {
            return L_med_sc
        }
    }
}

pub fn volpath_li(sc: usize, ray0: rec.Ray, swl: rec.SampledWavelengths, samp: usize) -> rec.F32x4 {
    let swl_a: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    let acc_d: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let acc_t: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let acc_med: usize = mem.stack(4, 4)
    codec.write_sampled_wavelengths(swl_a, swl)
    mem.store_i32(acc_med, -1)
    if mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 3 {
        let failed: usize = mem.stack(4, 4)
        mem.store_i32(failed, 0)
        return simplevol.li(sc, ray0, swl_a, samp, acc_d, acc_t, acc_med, rec.zero_vec2f(), rec.zero_vec2f(), 0.0 as f32, 0.0 as f32, 0, failed)
    }
    let hi: i32 = bdpt.scene_has_interface(sc)
    let r: rec.F32x4 = volpath_li_ex(sc, ray0, swl_a, samp, hi, acc_d, acc_t, acc_med, rec.zero_vec2f(), rec.zero_vec2f(), 0.0 as f32, 0.0 as f32, 0, 0)
    return r
}

fn volpath_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, vctx: usize) {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let vis_storage: usize = mem.stack(layout.VISIBLE_SIZE, 16)
    let swl_a: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    let w_cam_a: usize = mem.stack(4, 4)
    let stk_acc_d: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let stk_acc_t: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let stk_acc_med: usize = mem.stack(4, 4)
    let cam_md: usize = vctx + layout.VOLPATH_RENDER_CTX_CAMERA_DIFFERENTIALS
    let sc: usize = mem.load_usize(vctx + layout.VOLPATH_RENDER_CTX_SCENE)
    let simple: bool = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 3
    let failed: usize = vctx + layout.VOLPATH_RENDER_CTX_SCATTER_ERROR
    let has_iface: i32 = mem.load_i32(vctx + layout.VOLPATH_RENDER_CTX_HAS_INTERFACE)
    let diff_scale: f32 = mem.load_f32(vctx + layout.VOLPATH_RENDER_CTX_DIFFERENTIAL_SCALE)
    let wa_base: usize = mem.load_usize(vctx + layout.VOLPATH_RENDER_CTX_WORKER_ACCUMULATORS)
    let has_wa: bool = wa_base != 0
    var tile_acc_d: usize = 0
    var tile_acc_t: usize = 0
    var tile_acc_med: usize = 0
    if has_wa && (tid as u32 < 128 as u32) {
        let wa: usize = wa_base + tid as u32 as i64 as usize * layout.VOLPATH_WORKER_ACC_SIZE
        let wa_d: usize = wa + layout.VOLPATH_WORKER_ACC_DIRECT
        let wa_t: usize = wa + layout.VOLPATH_WORKER_ACC_TOTAL
        let wa_m: usize = wa + layout.VOLPATH_WORKER_ACC_MEDIUM
        tile_acc_d = wa_d
        tile_acc_t = wa_t
        tile_acc_med = wa_m
    } else {
        mem.store_i32(stk_acc_med, -1)
        tile_acc_d = stk_acc_d
        tile_acc_t = stk_acc_t
        tile_acc_med = stk_acc_med
    }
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
            var si_idx: i32 = 0
            var acc: rec.F64x4 = rec.zero_f64x4()
            var cell_p: usize = 0
            if pix_ok_e {
                let pix_cell: usize = film_pix + (row_off + px as u32 as i64) as usize * 32
                let acc_init: rec.F64x4 = codec.read_f64x4(pix_cell)
                si_idx = 0
                acc = acc_init
                cell_p = pix_cell
            } else {
                si_idx = 0
                acc = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
                cell_p = 0
            }
            while !(si_idx >= spp) {
                film_camera.sampler_start_pixel(samp, px, py, si_idx, 0)
                let sampled_lam: f32 = film_camera.sampler_get_1d(samp)
                let fixed_wave: bool = scene.scene_jitter_disabled(sc, 2)
                let u_lu: f32 = if fixed_wave { 0.5 as f32 } else { sampled_lam }
                let swl: rec.SampledWavelengths = film_aux.film_wavelengths(film, u_lu)
                let cs_sample: rec.CameraSample = scene.scene_camera_sample(sc, samp, flt)
                let f_off: rec.Vec2f = cs_sample.offset
                let fw: f32 = cs_sample.weight
                let fx: f32 = (pxf + f_off.x) + 0.5 as f32
                let fy: f32 = (pyf + f_off.y) + 0.5 as f32
                let pfilm0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
                let pfilm: rec.Vec2f = vec.with_vec2f_1(pfilm0, fy)
                let u_time: f32 = cs_sample.time
                let u_lens: rec.Vec2f = cs_sample.lens
                let ray: rec.Ray = film_camera.camera_generate_ray_weighted(cam, pfilm, u_lens, u_time, w_cam_a)
                let w_cam: f32 = mem.load_f32(w_cam_a)
                let w_cam_ok: bool = w_cam > 0.0 as f32
                codec.write_sampled_wavelengths(swl_a, swl)
                mem.store_i32(vis_storage, 0)
                var L: rec.F32x4 = rec.zero_f32x4()
                if w_cam_ok {
                    var L0: rec.F32x4 = rec.zero_f32x4()
                    if simple {
                        if mem.atomic_load_i32(failed) != 0 {
                            return
                        }
                        L0 = simplevol.li(sc, ray, swl_a, samp, tile_acc_d, tile_acc_t, tile_acc_med, pfilm, u_lens, u_time, diff_scale, cam_md, failed)
                    } else {
                        L0 = volpath_li_ex(sc, ray, swl_a, samp, has_iface, tile_acc_d, tile_acc_t, tile_acc_med, pfilm, u_lens, u_time, diff_scale, cam_md, visible)
                    }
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
                let si1: i32 = si_idx + 1
                si_idx = si1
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

pub fn render_volpath_film(sc: usize) -> bool {
    if mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND) == 3 {
        if !simplevol.supported_lights(sc) {
            args_log.err_value(mem.literal("pbrt: SimpleVolPathIntegrator only supports area and infinite light sources\n"))
            return false
        }
    }
    let ctx: usize = mem.stack(layout.VOLPATH_RENDER_CTX_SIZE, 8)
    let worker_accs: usize = mem.stack(24576, 64)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let hi: i32 = bdpt.scene_has_interface(sc)
    volpath_tag_interface_shapes(sc)
    let spp_r: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let nmed_r: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let ds_sampled: f32 = film_camera.camera_diff_scale(spp_r)
    let fixed_pixel: bool = scene.scene_jitter_disabled(sc, 1)
    let ds_r: f32 = if fixed_pixel { 1.0 as f32 } else { ds_sampled }
    let c4: usize = ctx + layout.VOLPATH_RENDER_CTX_WORKER_ACCUMULATORS
    mem.store_usize(ctx + layout.VOLPATH_RENDER_CTX_SCENE, sc)
    mem.store_i32(ctx + layout.VOLPATH_RENDER_CTX_HAS_INTERFACE, hi)
    mem.store_f32(ctx + layout.VOLPATH_RENDER_CTX_DIFFERENTIAL_SCALE, ds_r)
    film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, ctx + layout.VOLPATH_RENDER_CTX_CAMERA_DIFFERENTIALS)
    if nmed_r > 0 {
        var wi: i64 = 0
        loop {
            let wmp: usize = worker_accs + wi as usize * layout.VOLPATH_WORKER_ACC_SIZE + layout.VOLPATH_WORKER_ACC_MEDIUM
            mem.store_i32(wmp, -1)
            let wi1: i64 = wi + 1
            if !(wi1 < 128) {
                break
            }
            wi = wi1
        }
        mem.store_usize(c4, worker_accs)
    } else {
        mem.store_usize(c4, 0)
    }
    let failed: usize = ctx + layout.VOLPATH_RENDER_CTX_SCATTER_ERROR
    mem.store_i32(failed, 0)
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(volpath_tile_worker), ctx)
    if mem.atomic_load_i32(failed) != 0 {
        args_log.err_value(mem.literal("pbrt: SimpleVolPathIntegrator doesn't support surface scattering.\n"))
        return false
    }
    return true
}

pub fn render_volpath(sc: usize, out_override: usize) -> i32 {
    let t0: i64 = ffi.lml_time_monotonic_ns()
    if !render_volpath_film(sc) {
        return -1
    }
    let t1: i64 = ffi.lml_time_monotonic_ns()
    image.exr_set_default_render_time_sec(((t1 - t0) as f64 * 1e-9) as f32)
    let wok: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return wok
}
