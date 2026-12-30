use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.bssrdf
use render.materials
use render.ray_interaction
use render.texture_albedo
use std.native as mem
use tables.spectrum_data

fn safe_eta_b(eta: f32) -> f32 {
    let gt0: bool = eta > 0.0 as f32
    let r: f32 = if gt0 && (eta < mem.f32_from_bits(0x7f800000)) { eta } else { 1.5 as f32 }
    return r
}

// Helper: resolve texture id to constant RGB if constant or unset; returns i1 true if constant
fn mat_const_tex_rgb(textures: usize, n_tex: i32, tid: i32, fallback: rec.Vec3f, out_rgb: usize) -> bool {
    let no0: bool = tid < 0
    let no1: bool = textures == 0
    let no2: bool = tid >= n_tex
    if (no0 || no1) || no2 {
        codec.write_vec3f(out_rgb, fallback)
        return true
    }
    let tp: usize = textures + tid as i64 as usize * layout.PBRT_TEXTURE_SIZE
    let k: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
    if k != 0 {
        return false
    }
    let cv: rec.Vec3f = codec.read_vec3f(tp + layout.PBRT_TEXTURE_VALUE)
    codec.write_vec3f(out_rgb, cv)
    return true
}

// Helper: resolve texture id to constant float if constant or unset; returns i1 true if constant
fn mat_const_tex_float(textures: usize, n_tex: i32, tid: i32, fallback: f32, out_f: usize) -> bool {
    let no0: bool = tid < 0
    let no1: bool = textures == 0
    let no2: bool = tid >= n_tex
    if (no0 || no1) || no2 {
        mem.store_f32(out_f, fallback)
        return true
    }
    let tp: usize = textures + tid as i64 as usize * layout.PBRT_TEXTURE_SIZE
    let k: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
    if k != 0 {
        return false
    }
    let cv: rec.Vec3f = codec.read_vec3f(tp + layout.PBRT_TEXTURE_VALUE)
    let cr: f32 = cv.x
    let cg: f32 = cv.y
    let cb: f32 = cv.z
    let ceq0: bool = cr == cg
    let ceq: bool = ceq0 && (cg == cb)
    let cavg: f32 = if ceq { cr } else { ((cr + cg) + cb) / 3.0 as f32 }
    mem.store_f32(out_f, cavg)
    return true
}

// Named conductor optical constants must not be baked as RGB polynomials.
fn conductor_has_curve(mp: usize) -> bool {
    let eta: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
    let k: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
    let e: bool = eta < -1
    return e || (k < -1)
}

// Pre-bake constant material spectra, remapped TR alphas, and Hair setup once at scene finalize
pub fn material_bake(mp: usize, textures: usize, n_tex: i32) {
    let rgb_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rgb_b: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let ru_a: usize = mem.stack(4, 4)
    let rv_a: usize = mem.stack(4, 4)
    let hmc0_a: usize = mem.stack(4, 4)
    let hmc1_a: usize = mem.stack(4, 4)
    let hmc2_a: usize = mem.stack(4, 4)
    let hsm0_a: usize = mem.stack(1, 1)
    let hsm1_a: usize = mem.stack(1, 1)
    let hsm2_a: usize = mem.stack(1, 1)
    if mp == 0 {
        return
    }
    let b0p: usize = mp + layout.PBRT_MATERIAL_BAKED0
    let b1p: usize = mp + layout.PBRT_MATERIAL_BAKED1
    let b2p: usize = mp + layout.PBRT_MATERIAL_BAKED2
    let bep: usize = mp + layout.PBRT_MATERIAL_BAKED3
    let bfp: usize = mp + layout.PBRT_MATERIAL_BAKED_FLAGS
    let old_f17: i32 = mem.load_i32(bfp)
    let disp_bits: i32 = old_f17 & - 16
    mem.store_i32(bfp, disp_bits)
    let kind: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_KIND)
    let tex_r: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
    let tex_t: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
    let can_r: bool = tex_r as u32 < n_tex as u32
    let can_t: bool = tex_t as u32 < n_tex as u32
    let rid: i32 = if can_r { tex_r } else { -1 }
    let tid: i32 = if can_t { tex_t } else { -1 }
    let mat_space0: usize = materials.material_rgb_space(mp, 0, -1, 0)
    let mat_space1: usize = materials.material_rgb_space(mp, 0, -1, 1)
    let mat_space2: usize = materials.material_rgb_space(mp, 0, -1, 2)
    let rgb_r0: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
    let rgb_t0: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB1)
    let rgb_a0: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB2)
    let ru: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
    let rv: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
    let eta_raw: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ETA)
    let eta: f32 = safe_eta_b(eta_raw)
    let remap: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    match kind {
        0 => {
            let c_d: bool = mat_const_tex_rgb(textures, n_tex, tex_r, rgb_r0, rgb_a)
            if !c_d {
                return
            }
            let cr_d: rec.Vec3f = codec.read_vec3f(rgb_a)
            let p_d_space: usize = materials.material_rgb_space(mp, textures, rid, 0)
            let p_d: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(p_d_space, cr_d)
            codec.write_f32x4(b0p, p_d)
            mem.store_i32(bfp, disp_bits | 1)
            return
        }
        1 => {
            let tr_c: rec.TrowbridgeReitz = make_tr_aniso(ru, rv, remap)
            let ce0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, tr_c.alpha_x)
            let ce1: rec.F32x4 = vec.with_f32x4_1(ce0, tr_c.alpha_y)
            codec.write_f32x4(bep, ce1)
            let c_flags: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
            let c_baked: i32 = disp_bits | (if c_flags == 0 { 8 } else { 0 })
            let c_has_tr: bool = tex_r >= 0
            let c_curves: bool = conductor_has_curve(mp)
            if c_curves || c_has_tr {
                mem.store_i32(bfp, c_baked)
                return
            }
            let p_ce: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space0, rgb_r0)
            let p_ck: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space1, rgb_t0)
            codec.write_f32x4(b0p, p_ce)
            codec.write_f32x4(b1p, p_ck)
            mem.store_i32(bfp, c_baked | 3)
            return
        }
        2 => {
            let tr_e: rec.TrowbridgeReitz = make_tr_aniso(ru, rv, remap)
            let ee0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, tr_e.alpha_x)
            let ee1: rec.F32x4 = vec.with_f32x4_1(ee0, tr_e.alpha_y)
            codec.write_f32x4(bep, ee1)
            let flags = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
            let baked = if flags == 0 { 8 } else { 0 }
            mem.store_i32(bfp, disp_bits | baked)
            return
        }
        3 => {
            let dt_has_sc: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
            let dt_sc_raw: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
            let dt_sc_cl: f32 = materials.clamp_nan_b(dt_sc_raw, 0.0 as f32, 3.4028235e38 as f32)
            let dt_sc: f32 = if dt_has_sc == 1 { dt_sc_cl } else { 1.0 as f32 }
            let c_dr: bool = mat_const_tex_rgb(textures, n_tex, tex_r, rgb_r0, rgb_a)
            let c_dt: bool = mat_const_tex_rgb(textures, n_tex, tex_t, rgb_t0, rgb_b)
            var fl_dt0: i32 = 0
            if c_dr {
                let cr_dt: rec.Vec3f = codec.read_vec3f(rgb_a)
                let p_dr0_space: usize = materials.material_rgb_space(mp, textures, rid, 0)
                let p_dr0: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(p_dr0_space, cr_dt)
                let p_dr: rec.F32x4 = vec.with_f32x4_3(p_dr0, p_dr0.w * dt_sc)
                codec.write_f32x4(b0p, p_dr)
                fl_dt0 = 1
            } else {
                fl_dt0 = 0
            }
            var fl_dt_base: i32 = 0
            if c_dt {
                let ct_dt: rec.Vec3f = codec.read_vec3f(rgb_b)
                let p_dt0_space: usize = materials.material_rgb_space(mp, textures, tid, 1)
                let p_dt0: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(p_dt0_space, ct_dt)
                let p_dt: rec.F32x4 = vec.with_f32x4_3(p_dt0, p_dt0.w * dt_sc)
                codec.write_f32x4(b1p, p_dt)
                let fl_dt1: i32 = fl_dt0 | 2
                if c_dr {
                    let cr_dt2: rec.Vec3f = codec.read_vec3f(rgb_a)
                    let dr0c: f32 = materials.clamp_nan_b(cr_dt2.x, 0.0 as f32, 1.0 as f32)
                    let dr1c: f32 = materials.clamp_nan_b(cr_dt2.y, 0.0 as f32, 1.0 as f32)
                    let dr2c: f32 = materials.clamp_nan_b(cr_dt2.z, 0.0 as f32, 1.0 as f32)
                    let dt0c: f32 = materials.clamp_nan_b(ct_dt.x, 0.0 as f32, 1.0 as f32)
                    let dt1c: f32 = materials.clamp_nan_b(ct_dt.y, 0.0 as f32, 1.0 as f32)
                    let dt2c: f32 = materials.clamp_nan_b(ct_dt.z, 0.0 as f32, 1.0 as f32)
                    let sr_s: f32 = (dr0c + dr1c) + dr2c
                    let st_s: f32 = (dt0c + dt1c) + dt2c
                    let tot_dt: f32 = sr_s + st_s
                    let t_ok: bool = tot_dt > 0.0 as f32
                    let pr_0: f32 = sr_s / tot_dt
                    let pt_0: f32 = st_s / tot_dt
                    let pr_v: f32 = if t_ok { pr_0 } else { 0.0 as f32 }
                    let pt_v: f32 = if t_ok { pt_0 } else { 0.0 as f32 }
                    let de0: rec.F32x4 = rec.F32x4 { x: pr_v, y: 0.0, z: 0.0, w: 0.0 }
                    let de1: rec.F32x4 = vec.with_f32x4_1(de0, pt_v)
                    let de2: rec.F32x4 = vec.with_f32x4_2(de1, tot_dt)
                    let de3: rec.F32x4 = vec.with_f32x4_3(de2, dt_sc)
                    codec.write_f32x4(bep, de3)
                    let fl_dt2: i32 = fl_dt1 | 8
                    fl_dt_base = fl_dt2
                } else {
                    fl_dt_base = fl_dt1
                }
            } else {
                fl_dt_base = fl_dt0
            }
            mem.store_i32(bfp, disp_bits | (fl_dt_base | (if dt_sc > 1.0 as f32 { 4 } else { 0 })))
            return
        }
        4 => {
            let cd_tex_rv: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
            let c_cd_ru: bool = mat_const_tex_float(textures, n_tex, tex_t, ru, ru_a)
            let c_cd_rv: bool = mat_const_tex_float(textures, n_tex, cd_tex_rv, rv, rv_a)
            var fl_cd_tr: i32 = 0
            if c_cd_ru && c_cd_rv {
                let cd_ruc: f32 = mem.load_f32(ru_a)
                let cd_rvc: f32 = mem.load_f32(rv_a)
                let tr_cd: rec.TrowbridgeReitz = make_tr_aniso(cd_ruc, cd_rvc, remap)
                let cde0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, tr_cd.alpha_x)
                let cde1: rec.F32x4 = vec.with_f32x4_1(cde0, tr_cd.alpha_y)
                codec.write_f32x4(bep, cde1)
                fl_cd_tr = 8
            } else {
                fl_cd_tr = 0
            }
            let p_cda: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(mat_space2, rgb_a0)
            codec.write_f32x4(b2p, p_cda)
            let fl_cd_base: i32 = fl_cd_tr | 4
            let c_cd: bool = mat_const_tex_rgb(textures, n_tex, tex_r, rgb_r0, rgb_a)
            if !c_cd {
                mem.store_i32(bfp, disp_bits | fl_cd_base)
                return
            }
            let cr_cd: rec.Vec3f = codec.read_vec3f(rgb_a)
            let p_cdr_space: usize = materials.material_rgb_space(mp, textures, rid, 0)
            let p_cdr: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(p_cdr_space, cr_cd)
            codec.write_f32x4(b0p, p_cdr)
            mem.store_i32(bfp, disp_bits | (fl_cd_base | 1))
            return
        }
        5 => {
            let cc_has_sp: bool = (remap & 65280) != 0
            let cc_has_tr: bool = tex_r >= 0
            let cc_curves: bool = conductor_has_curve(mp)
            let cc_need_dyn: bool = (cc_curves || cc_has_sp) || cc_has_tr
            let p_cca: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(mat_space2, rgb_a0)
            let tr_cct: rec.TrowbridgeReitz = make_tr(ru, remap)
            let tr_ccb: rec.TrowbridgeReitz = make_tr(rv, remap)
            let cce0: rec.F32x4 = rec.F32x4 { x: tr_cct.alpha_x, y: 0.0, z: 0.0, w: 0.0 }
            let cce1: rec.F32x4 = vec.with_f32x4_1(cce0, tr_cct.alpha_y)
            let cce2: rec.F32x4 = vec.with_f32x4_2(cce1, tr_ccb.alpha_x)
            let cce3: rec.F32x4 = vec.with_f32x4_3(cce2, tr_ccb.alpha_y)
            codec.write_f32x4(b2p, p_cca)
            codec.write_f32x4(bep, cce3)
            let cc_axes: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
            let cc_flags: i32 = disp_bits | (if (cc_axes & 1) == 0 { 12 } else { 4 })
            if cc_need_dyn {
                mem.store_i32(bfp, cc_flags)
                return
            }
            let inv_eta: f32 = 1.0 as f32 / eta
            let p_cce0: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space0, rgb_r0)
            let p_cck0: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space1, rgb_t0)
            let sce1: f32 = p_cce0.w * inv_eta
            let sck1: f32 = p_cck0.w * inv_eta
            let p_cce: rec.F32x4 = vec.with_f32x4_3(p_cce0, sce1)
            let p_cck: rec.F32x4 = vec.with_f32x4_3(p_cck0, sck1)
            codec.write_f32x4(b0p, p_cce)
            codec.write_f32x4(b1p, p_cck)
            mem.store_i32(bfp, cc_flags | 3)
            return
        }
        7 => {
            let eum: f32 = rgb_r0.x
            let phe: f32 = rgb_r0.y
            let bm: f32 = float_bits.clampf(ru, 0.01 as f32, 1.0 as f32)
            let bn: f32 = float_bits.clampf(rv, 0.01 as f32, 1.0 as f32)
            let bm2: f32 = bm * bm
            let bm5: f32 = (bm2 * bm2) * bm
            let bm10: f32 = bm5 * bm5
            let bm20: f32 = bm10 * bm10
            let ht0: f32 = 0.726 as f32 * bm
            let ht1: f32 = ht0 + (0.812 as f32 * bm2)
            let ht2: f32 = ht1 + (3.7 as f32 * bm20)
            let v0_h: f32 = ht2 * ht2
            let v1_h: f32 = 0.25 as f32 * v0_h
            let v2_h: f32 = 4.0 as f32 * v0_h
            hair_mp_prep(v0_h, hmc0_a, hsm0_a)
            hair_mp_prep(v1_h, hmc1_a, hsm1_a)
            hair_mp_prep(v2_h, hmc2_a, hsm2_a)
            let mpc0_h: f32 = mem.load_f32(hmc0_a)
            let mpc1_h: f32 = mem.load_f32(hmc1_a)
            let mpc2_h: f32 = mem.load_f32(hmc2_a)
            let sm0_h8: u8 = mem.load_u8(hsm0_a)
            let sm1_h8: u8 = mem.load_u8(hsm1_a)
            let sm2_h8: u8 = mem.load_u8(hsm2_a)
            let sm0_b: bool = sm0_h8 != 0
            let sm1_b: bool = sm1_h8 != 0
            let sm2_b: bool = sm2_h8 != 0
            let sm0_f: i32 = if sm0_b { 2 } else { 0 }
            let sm1_f: i32 = if sm1_b { 4 } else { 0 }
            let sm2_f: i32 = if sm2_b { 8 } else { 0 }
            let sm_mask: i32 = (sm0_f | sm1_f) | sm2_f
            let bn2: f32 = bn * bn
            let bn5: f32 = (bn2 * bn2) * bn
            let bn11: f32 = (bn5 * bn5) * bn
            let bn22: f32 = bn11 * bn11
            let hs0: f32 = 0.265 as f32 * bn
            let hs1: f32 = hs0 + (1.194 as f32 * bn2)
            let sv_h: f32 = 0.62665707 as f32 * (hs1 + (5.372 as f32 * bn22))
            let extents: rec.F32F32Result = hair_cdf_limits(sv_h)
            let cdf_min: f32 = extents.a
            let cdf_max: f32 = extents.b
            let sa0_h: f32 = ffi.lml_sinf(rgb_r0.z * 0.017453292 as f32)
            let ca0_h: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (sa0_h * sa0_h))
            let hd_den: f32 = hair_reflectance_denominator(bn)
            var sa_poly: rec.F32x4 = rec.zero_f32x4()
            var h_is_refl_f3: i32 = 0
            if tex_r == 1 {
                let sa_poly_dir: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space1, rgb_t0)
                sa_poly = sa_poly_dir
                h_is_refl_f3 = 0
            } else {
                if tex_r == 2 {
                    let hcr: f32 = rgb_t0.x
                    let hcg: f32 = rgb_t0.y
                    let h_eq_rg: bool = hcr == hcg
                    if h_eq_rg && (hcg == rgb_t0.z) {
                        let hcr_hi: f32 = ffi.minnum_f32(hcr, 1.0 as f32)
                        let hcr_neg: bool = hcr_hi < 0.0 as f32
                        let hcr_zero: bool = hcr_hi == 0.0 as f32
                        let hcr_pos: f32 = if hcr_neg { 1.0 as f32 } else { hcr_hi }
                        let hcr_pos2: f32 = if hcr_zero { 1.0 as f32 } else { hcr_pos }
                        let hcr_lg: f32 = ffi.lml_logf(hcr_pos2)
                        let hcr_t: f32 = hcr_lg / hd_den
                        let hcr_sa1: f32 = if hcr_zero { mem.f32_from_bits(0x7f800000) } else { hcr_t * hcr_t }
                        let hcr_sa: f32 = if hcr_neg { 0.0 as f32 } else { hcr_sa1 }
                        let hpg0: rec.F32x4 = vec.with_f32x4_2(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 2e18 as f32)
                        let sa_poly_gray: rec.F32x4 = vec.with_f32x4_3(hpg0, hcr_sa)
                        sa_poly = sa_poly_gray
                        h_is_refl_f3 = 0
                    } else {
                        let sa_poly_col: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(mat_space1, rgb_t0)
                        sa_poly = sa_poly_col
                        h_is_refl_f3 = 1
                    }
                } else {
                    let ce_h: f32 = ffi.maxnum_f32(eum, 0.0 as f32)
                    let cp_h: f32 = ffi.maxnum_f32(phe, 0.0 as f32)
                    let sr0_h: f32 = ce_h * 0.419 as f32
                    let sr_h: f32 = sr0_h + (cp_h * 0.187 as f32)
                    let sg0_h: f32 = ce_h * 0.697 as f32
                    let sg_h: f32 = sg0_h + (cp_h * 0.4 as f32)
                    let sb0_h: f32 = ce_h * 1.37 as f32
                    let srgb_h: rec.Vec3f = linalg_shims.vec3_make(sr_h, sg_h, sb0_h + (cp_h * 1.05 as f32))
                    let sa_poly_conc: rec.F32x4 = spectrum.rgb_unbounded_bake(srgb_h)
                    sa_poly = sa_poly_conc
                    h_is_refl_f3 = 0
                }
            }
            mem.store_i32(mp + layout.PBRT_MATERIAL_TEXTURE2, h_is_refl_f3)
            let h_flags: i32 = 1 | sm_mask
            let hv0: rec.F32x4 = rec.F32x4 { x: v0_h, y: 0.0, z: 0.0, w: 0.0 }
            let hv1: rec.F32x4 = vec.with_f32x4_1(hv0, v1_h)
            let hv2: rec.F32x4 = vec.with_f32x4_2(hv1, v2_h)
            let hv3: rec.F32x4 = vec.with_f32x4_3(hv2, sv_h)
            let hr0: rec.F32x4 = rec.F32x4 { x: mpc0_h, y: 0.0, z: 0.0, w: 0.0 }
            let hr1: rec.F32x4 = vec.with_f32x4_1(hr0, mpc1_h)
            let hr2: rec.F32x4 = vec.with_f32x4_2(hr1, mpc2_h)
            let hr3: rec.F32x4 = vec.with_f32x4_3(hr2, cdf_min)
            let he0: rec.F32x4 = rec.F32x4 { x: cdf_max, y: 0.0, z: 0.0, w: 0.0 }
            let he1: rec.F32x4 = vec.with_f32x4_1(he0, sa0_h)
            let he2: rec.F32x4 = vec.with_f32x4_2(he1, ca0_h)
            let he3: rec.F32x4 = vec.with_f32x4_3(he2, hd_den)
            codec.write_f32x4(b0p, sa_poly)
            codec.write_f32x4(b1p, hv3)
            codec.write_f32x4(b2p, hr3)
            codec.write_f32x4(bep, he3)
            mem.store_i32(bfp, disp_bits | h_flags)
            return
        }
        10 => {
            let s_g: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM1)
            bssrdf.bssrdf_table_get_or_create(s_g, eta)
            let tr_s: rec.TrowbridgeReitz = make_tr_aniso(ru, rv, remap)
            let s_etam: f32 = materials.clamp_nan_b(eta, 1.0 as f32, 2.5 as f32)
            let s_fm1: f32 = bssrdf.fresnel_moment1(s_etam)
            let s_fm2: f32 = bssrdf.fresnel_moment2(s_etam)
            let se0: rec.F32x4 = rec.F32x4 { x: tr_s.alpha_x, y: 0.0, z: 0.0, w: 0.0 }
            let se1: rec.F32x4 = vec.with_f32x4_1(se0, tr_s.alpha_y)
            let se2: rec.F32x4 = vec.with_f32x4_2(se1, s_fm1)
            let se3: rec.F32x4 = vec.with_f32x4_3(se2, s_fm2)
            codec.write_f32x4(bep, se3)
            let s_mode: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
            if s_mode != 1 {
                let p_ssa: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space0, rgb_r0)
                let p_sss: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space1, rgb_t0)
                codec.write_f32x4(b0p, p_ssa)
                codec.write_f32x4(b1p, p_sss)
                mem.store_i32(bfp, disp_bits | 11)
                return
            }
            let p_smfp: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(mat_space1, rgb_t0)
            codec.write_f32x4(b1p, p_smfp)
            let c_sr: bool = mat_const_tex_rgb(textures, n_tex, tex_r, rgb_r0, rgb_a)
            if !c_sr {
                mem.store_i32(bfp, disp_bits | 10)
                return
            }
            let cr_sr: rec.Vec3f = codec.read_vec3f(rgb_a)
            let p_sr_space: usize = materials.material_rgb_space(mp, textures, rid, 0)
            let p_sr: rec.F32x4 = spectrum.rgb_albedo_bake_in_space(p_sr_space, cr_sr)
            codec.write_f32x4(b0p, p_sr)
            mem.store_i32(bfp, disp_bits | 11)
            return
        }
        _ => {
            return
        }
    }
}

fn spec_max(s: rec.F32x4) -> f32 {
    let s0: f32 = s.x
    let s1: f32 = s.y
    let s2: f32 = s.z
    let s3: f32 = s.w
    let m01: f32 = if s1 > s0 { s1 } else { s0 }
    let m23: f32 = if s3 > s2 { s3 } else { s2 }
    let m: f32 = if m23 > m01 { m23 } else { m01 }
    return m
}

fn make_tr_aniso(ru_in: f32, rv_in: f32, remap: i32) -> rec.TrowbridgeReitz {
    let do_r: bool = (remap & 1) != 0
    let rau: f32 = scattering.tr_roughness_to_alpha(ru_in)
    let rav: f32 = scattering.tr_roughness_to_alpha(rv_in)
    let au0: f32 = if do_r { rau } else { ru_in }
    let av0: f32 = if do_r { rav } else { rv_in }
    let au1: f32 = ffi.maxnum_f32(au0, 0.0 as f32)
    let av1: f32 = ffi.maxnum_f32(av0, 0.0 as f32)
    let am: f32 = if au1 > av1 { au1 } else { av1 }
    let rough: bool = am >= 0.001 as f32
    let au_c: f32 = ffi.maxnum_f32(au1, 0.0001 as f32)
    let av_c: f32 = ffi.maxnum_f32(av1, 0.0001 as f32)
    let au: f32 = if rough { au_c } else { au1 }
    let av: f32 = if rough { av_c } else { av1 }
    let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: au, alpha_y: 0.0 }
    let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, av)
    return t1
}

fn make_tr(r_in: f32, remap: i32) -> rec.TrowbridgeReitz {
    let r: rec.TrowbridgeReitz = make_tr_aniso(r_in, r_in, remap)
    return r
}

// Cache only the final log term or the denominator. Folding 1/v into
// the log term changes the cancellation at small longitudinal widths.
fn hair_mp_prep(v: f32, out_c: usize, out_small: usize) {
    if v < 0.1 as f32 {
        let lv2: f32 = ffi.lml_logf(1.0 as f32 / (2.0 as f32 * v))
        mem.store_f32(out_c, lv2)
        mem.store_u8(out_small, 1)
        return
    }
    let sh: f32 = ffi.lml_sinhf(1.0 as f32 / v)
    mem.store_f32(out_c, (sh * 2.0 as f32) * v)
    mem.store_u8(out_small, 0)
}

fn hair_logistic(x: f32, s_in: f32) -> f32 {
    let s_ok: bool = s_in > 0.0 as f32
    let s: f32 = if s_ok { s_in } else { 1.0 as f32 }
    let ax: f32 = ffi.fabs_f32(x)
    let e: f32 = ffi.lml_expf(-ax / s)
    let ope: f32 = 1.0 as f32 + e
    let den: f32 = s * (ope * ope)
    let ok_value: bool = s_ok && (den > 0.0 as f32)
    let r: f32 = if ok_value { e / den } else { 0.0 as f32 }
    return r
}

// Precomputed 1 / (LogisticCDF(+pi, s) - LogisticCDF(-pi, s)) = (1 + e) / (1 - e), e = exp(-pi / s)
// Use the same rounded CDF endpoints for sampling and for the PDF.
fn hair_cdf_limits(s: f32) -> rec.F32F32Result {
    let scale: f32 = if s > 0.0 as f32 { s } else { 1e-6 as f32 }
    let q: f32 = 3.1415927 as f32 / scale
    let nq: f32 = -q
    let a: f32 = ffi.lml_expf(q)
    let b: f32 = ffi.lml_expf(nq)
    let da: f32 = 1.0 as f32 + a
    let db: f32 = 1.0 as f32 + b
    let lo: f32 = 1.0 as f32 / da
    let hi: f32 = 1.0 as f32 / db
    let r0: rec.F32F32Result = rec.F32F32Result { a: lo, b: 0.0 }
    let r1: rec.F32F32Result = vec.with_f32_f32_result_1(r0, hi)
    return r1
}

fn hair_sample_trimmed_logistic(u_in: f32, s: f32, ca: f32, cb: f32) -> f32 {
    let a: f32 = (1.0 as f32 - u_in) * ca
    let lg: f32 = ffi.lml_logf((1.0 as f32 / (a + (u_in * cb))) - 1.0 as f32)
    let x: f32 = materials.clamp_nan_b(-s * lg, -3.1415927 as f32, 3.1415927 as f32)
    return x
}

fn hair_phi(p: i32, go: f32, gt: f32) -> f32 {
    let pf: f32 = p as f32
    let a: f32 = (2.0 as f32 * pf) * gt
    let c: f32 = a - (2.0 as f32 * go)
    return c + (pf * 3.1415927 as f32)
}

fn hair_np(phi: f32, p: i32, s: f32, inv_norm: f32, go: f32, gt: f32) -> f32 {
    let phip: f32 = hair_phi(p, go, gt)
    let dp0: f32 = phi - phip
    let adp: f32 = ffi.fabs_f32(dp0)
    if !(adp < mem.f32_from_bits(0x7f800000)) {
        return 0.0 as f32
    }
    let k: f32 = ffi.floor_f32((dp0 + 3.1415927 as f32) * 0.15915494 as f32)
    let d_cl: f32 = materials.clamp_nan_b(dp0 - (k * 6.2831855 as f32), -3.1415927 as f32, 3.1415927 as f32)
    let num: f32 = hair_logistic(d_cl, s)
    return num * inv_norm
}

// v4 I0 term order, vectorized across lobes only. All factorials and
// denominators fit in i64; only the division and running sum are FP32.
fn hair_i0_4(x: rec.F32x4) -> rec.F32x4 {
    let x2: rec.F32x4 = vec.fmul_f32x4(x, x)
    var i: i64 = 1
    var factorial: i64 = 1
    var p4: i64 = 1
    var power: rec.F32x4 = rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }
    var sum: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    var sum_n: rec.F32x4 = rec.zero_f32x4()
    loop {
        let d1: rec.F32x4 = rec.F32x4 { x: ((factorial * factorial) * p4) as u64 as f32, y: 0.0, z: 0.0, w: 0.0 }
        let dv: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(d1, rec.zero_f32x4())
        sum_n = vec.fadd_f32x4(sum, vec.fdiv_f32x4(power, dv))
        let power_n: rec.F32x4 = vec.fmul_f32x4(power, x2)
        let fac_n: i64 = factorial * i
        let p4_n: i64 = p4 << 2
        let next: i64 = i + 1
        if i == 10 {
            break
        }
        i = next
        factorial = fac_n
        p4 = p4_n
        power = power_n
        sum = sum_n
    }
    return sum_n
}

// Vectorized 4-lobe longitudinal scattering Mp[0..3] in a single <4 x float> pass
fn hair_mp4(cti: f32, ctp4: rec.F32x4, sti: f32, stp4: rec.F32x4, variance: rec.F32x4, mpc4: rec.F32x4, sm4: rec.Flagx4) -> rec.F32x4 {
    let vcti: rec.F32x4 = materials.spec_splat(cti)
    let vsti: rec.F32x4 = materials.spec_splat(sti)
    let cc: rec.F32x4 = vec.fmul_f32x4(vcti, ctp4)
    let ss: rec.F32x4 = vec.fmul_f32x4(vsti, stp4)
    let a4: rec.F32x4 = vec.fdiv_f32x4(cc, variance)
    let b4: rec.F32x4 = vec.fdiv_f32x4(ss, variance)
    let gt12: rec.Flagx4 = vec.ogt_f32x4_to_flagx4(a4, rec.F32x4 { x: 12.0 as f32, y: 12.0 as f32, z: 12.0 as f32, w: 12.0 as f32 })
    let a_poly: rec.F32x4 = vec.select_f32x4(gt12, rec.F32x4 { x: 12.0 as f32, y: 12.0 as f32, z: 12.0 as f32, w: 12.0 as f32 }, a4)
    let i0_4: rec.F32x4 = hair_i0_4(a_poly)
    let a_safe: rec.F32x4 = vec.select_f32x4(gt12, a4, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 })
    let inv_a: rec.F32x4 = vec.fdiv_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, a_safe)
    let log_in: rec.F32x4 = vec.select_f32x4(gt12, inv_a, i0_4)
    let lg4: rec.F32x4 = ffi.lml_log4f(log_in)
    let inv_8a: rec.F32x4 = vec.fmul_f32x4(rec.F32x4 { x: 0.125 as f32, y: 0.125 as f32, z: 0.125 as f32, w: 0.125 as f32 }, inv_a)
    let s0: rec.F32x4 = vec.fsub_f32x4(lg4, rec.F32x4 { x: 1.837877 as f32, y: 1.837877 as f32, z: 1.837877 as f32, w: 1.837877 as f32 })
    let asym: rec.F32x4 = ffi.fmuladd_v4f32(rec.F32x4 { x: 0.5 as f32, y: 0.5 as f32, z: 0.5 as f32, w: 0.5 as f32 }, vec.fadd_f32x4(s0, inv_8a), a4)
    let log_i0: rec.F32x4 = vec.select_f32x4(gt12, asym, lg4)
    let arg_s0: rec.F32x4 = vec.fsub_f32x4(log_i0, b4)
    let inv_v: rec.F32x4 = vec.fdiv_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, variance)
    let arg_s2: rec.F32x4 = vec.fadd_f32x4(vec.fsub_f32x4(arg_s0, inv_v), rec.F32x4 { x: 0.6931 as f32, y: 0.6931 as f32, z: 0.6931 as f32, w: 0.6931 as f32 })
    let arg_s: rec.F32x4 = vec.fadd_f32x4(arg_s2, mpc4)
    let arg: rec.F32x4 = vec.select_f32x4(sm4, arg_s, vec.fneg_f32x4(b4))
    let e4: rec.F32x4 = spectrum.fast_exp4(arg)
    let el_num: rec.F32x4 = vec.fmul_f32x4(e4, i0_4)
    let den: rec.F32x4 = vec.select_f32x4(sm4, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, mpc4)
    let res: rec.F32x4 = vec.select_f32x4(sm4, e4, vec.fdiv_f32x4(el_num, den))
    return res
}

pub fn hair_np_eval(phi: f32, p: i32, s: f32, inv_norm: f32, go: f32, gt: f32) -> f32 {
    let r: f32 = hair_np(phi, p, s, inv_norm, go, gt)
    return r
}

// HairBxDF::SigmaAFromReflectance sums powers, not a Horner polynomial.
fn hair_reflectance_denominator(bn: f32) -> f32 {
    let b2: f32 = bn * bn
    let b3: f32 = b2 * bn
    let b4: f32 = b2 * b2
    let b5: f32 = b4 * bn
    let a1: f32 = 0.215 as f32 * bn
    let a2: f32 = 2.532 as f32 * b2
    let a3: f32 = 10.73 as f32 * b3
    let a4: f32 = 5.574 as f32 * b4
    let a5: f32 = 0.245 as f32 * b5
    return ((((5.969 as f32 - a1) + a2) - a3) + a4) + a5
}

// Exact pbrt-v4 HairBxDF::SigmaAFromReflectance(c, beta_n)
fn hair_sigma_a_from_reflectance(c: rec.F32x4, bn_in: f32) -> rec.F32x4 {
    let bn: f32 = float_bits.clampf(bn_in, 0.01 as f32, 1.0 as f32)
    let denom: f32 = hair_reflectance_denominator(bn)
    let res: rec.F32x4 = materials.hair_sigma_a_from_reflectance_fast(c, denom)
    return res
}

// Compute HairBxDF v[4], s, sin2k[3], cos2k[3], sigma_a(lams)
fn hair_setup(mp: usize, eum: f32, phe: f32, alpha_deg: f32, bm_in: f32, bn_in: f32, lams: rec.F32x4, v4: usize, out_s: usize, sin2k: usize, cos2k: usize, out_sa: usize) {
    let bm: f32 = float_bits.clampf(bm_in, 0.01 as f32, 1.0 as f32)
    let bn: f32 = float_bits.clampf(bn_in, 0.01 as f32, 1.0 as f32)
    let bm2: f32 = bm * bm
    let bm5: f32 = (bm2 * bm2) * bm
    let bm10: f32 = bm5 * bm5
    let bm20: f32 = bm10 * bm10
    let t0: f32 = 0.726 as f32 * bm
    let t1: f32 = t0 + (0.812 as f32 * bm2)
    let t2: f32 = t1 + (3.7 as f32 * bm20)
    let v0: f32 = t2 * t2
    let v1: f32 = 0.25 as f32 * v0
    let v2: f32 = 4.0 as f32 * v0
    mem.store_f32(v4, v0)
    mem.store_f32(v4 + 4, v1)
    mem.store_f32(v4 + 8, v2)
    mem.store_f32(v4 + 12, v2)
    let bn2: f32 = bn * bn
    let bn5: f32 = (bn2 * bn2) * bn
    let bn11: f32 = (bn5 * bn5) * bn
    let bn22: f32 = bn11 * bn11
    let s0: f32 = 0.265 as f32 * bn
    let s1: f32 = s0 + (1.194 as f32 * bn2)
    mem.store_f32(out_s, 0.62665707 as f32 * (s1 + (5.372 as f32 * bn22)))
    let sa0: f32 = ffi.lml_sinf(alpha_deg * 0.017453292 as f32)
    let sa02: f32 = sa0 * sa0
    let ca0: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - sa02)
    let sa1: f32 = (2.0 as f32 * ca0) * sa0
    let ca1: f32 = (ca0 * ca0) - sa02
    let sa2: f32 = (2.0 as f32 * ca1) * sa1
    let ca12: f32 = ca1 * ca1
    let ca2: f32 = ca12 - (sa1 * sa1)
    mem.store_f32(sin2k, sa0)
    mem.store_f32(sin2k + 4, sa1)
    mem.store_f32(sin2k + 8, sa2)
    mem.store_f32(cos2k, ca0)
    mem.store_f32(cos2k + 4, ca1)
    mem.store_f32(cos2k + 8, ca2)
    if mp != 0 {
        let hmode: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
        if hmode == 1 {
            let f5_d: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB1)
            let sa_d_space: usize = materials.material_rgb_space(mp, 0, -1, 1)
            let sa_d: rec.F32x4 = materials.unbounded_in_space(sa_d_space, f5_d, lams)
            codec.write_f32x4(out_sa, sa_d)
            return
        }
        if hmode == 2 {
            let f5_c: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB1)
            let c_spec_space: usize = materials.material_rgb_space(mp, 0, -1, 1)
            let c_spec: rec.F32x4 = materials.albedo_in_space(c_spec_space, f5_c, lams)
            let sa_c: rec.F32x4 = hair_sigma_a_from_reflectance(c_spec, bn)
            codec.write_f32x4(out_sa, sa_c)
            return
        }
    }
    let ce: f32 = ffi.maxnum_f32(eum, 0.0 as f32)
    let cp: f32 = ffi.maxnum_f32(phe, 0.0 as f32)
    let sr0: f32 = ce * 0.419 as f32
    let sr: f32 = sr0 + (cp * 0.187 as f32)
    let sg0: f32 = ce * 0.697 as f32
    let sg: f32 = sg0 + (cp * 0.4 as f32)
    let sb0: f32 = ce * 1.37 as f32
    let srgb: rec.Vec3f = linalg_shims.vec3_make(sr, sg, sb0 + (cp * 1.05 as f32))
    let sa_spec: rec.F32x4 = materials.rgb_to_unbounded_spec4(srgb, lams)
    codec.write_f32x4(out_sa, sa_spec)
}

// Return the cylinder path length and sin(gamma_t).
fn hair_path(sto: f32, cto: f32, eta: f32, h: f32) -> rec.F32F32Result {
    let sto2: f32 = sto * sto
    let stt: f32 = sto / eta
    let ctt0: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (stt * stt))
    let ctt_pos: bool = ctt0 > 0.0 as f32
    let e2sq: f32 = ffi.lml_safe_sqrtf((eta * eta) - sto2)
    let cto_pos: bool = cto > 0.0 as f32
    let etap: f32 = if cto_pos { e2sq / cto } else { mem.f32_from_bits(0x7f800000) }
    let sgt: f32 = h / etap
    let cgt: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (sgt * sgt))
    let path_c: f32 = if ctt_pos { (2.0 as f32 * cgt) / ctt0 } else { mem.f32_from_bits(0x7f800000) }
    let r0: rec.F32F32Result = rec.F32F32Result { a: path_c, b: 0.0 }
    let r1: rec.F32F32Result = vec.with_f32_f32_result_1(r0, sgt)
    return r1
}

// ApPDF recovers sin(theta_o) from its cosine. Share attenuation with
// f only when the resulting path lengths agree after rounding.
fn hair_prepare(sto: f32, cto: f32, eta: f32, h: f32, sa: rec.F32x4, ap4: usize, pdf4: usize) -> f32 {
    let other: usize = mem.stack(64, 16)
    let pair: rec.F32F32Result = hair_path(sto, cto, eta, h)
    let path: f32 = pair.a
    let sgt: f32 = pair.b
    materials.hair_compute_ap(cto, eta, h, sa, path, ap4)
    if pdf4 != 0 {
        let sin: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (cto * cto))
        let pdf_pair: rec.F32F32Result = hair_path(sin, cto, eta, h)
        let pdf_path: f32 = pdf_pair.a
        var weights: usize = 0
        if path == pdf_path {
            weights = ap4
        } else {
            materials.hair_compute_ap(cto, eta, h, sa, pdf_path, other)
            weights = other
        }
        let ap0: rec.F32x4 = codec.read_f32x4(weights)
        let ap1: rec.F32x4 = codec.read_f32x4(weights + 16)
        let ap2: rec.F32x4 = codec.read_f32x4(weights + 32)
        let ap3: rec.F32x4 = codec.read_f32x4(weights + 48)
        let y0: f32 = spectrum.spec_avg(ap0)
        let y1: f32 = spectrum.spec_avg(ap1)
        let y2: f32 = spectrum.spec_avg(ap2)
        let y3: f32 = spectrum.spec_avg(ap3)
        let sum: f32 = ((y0 + y1) + y2) + y3
        let sz: bool = sum <= 0.0 as f32
        let q0: f32 = y0 / sum
        let q1: f32 = y1 / sum
        let q2: f32 = y2 / sum
        let q3: f32 = y3 / sum
        let r0: f32 = if sz { 0.25 as f32 } else { q0 }
        let r1: f32 = if sz { 0.25 as f32 } else { q1 }
        let r2: f32 = if sz { 0.25 as f32 } else { q2 }
        let r3: f32 = if sz { 0.25 as f32 } else { q3 }
        mem.store_f32(pdf4, r0)
        mem.store_f32(pdf4 + 4, r1)
        mem.store_f32(pdf4 + 8, r2)
        mem.store_f32(pdf4 + 12, r3)
    }
    let gt: f32 = ffi.lml_safe_asinf(sgt)
    return gt
}

fn hair_density(weights: rec.F32x4, mp4: rec.F32x4, np4: rec.F32x4) -> f32 {
    let p: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(mp4, weights), np4)
    return ((p.x + p.y) + p.z) + p.w
}

// Unified Hair evaluator (f, PDF or both).
fn hair_eval_core(mp: usize, bflags: i32, wo: rec.Vec3f, wi: rec.Vec3f, h: f32, eta_in: f32, eum: f32, phe: f32, alpha_deg: f32, bm: f32, bn: f32, lams: rec.F32x4, has_sa: bool, pre_sa: rec.F32x4, want_f: i32, out_pdf: usize) -> rec.F32x4 {
    let v4: usize = mem.stack(16, 4)
    let mc_tmp: usize = mem.stack(4, 4)
    let sm_tmp: usize = mem.stack(1, 1)
    let s_a: usize = mem.stack(4, 4)
    let sin2k: usize = mem.stack(12, 4)
    let cos2k: usize = mem.stack(12, 4)
    let sa_a: usize = mem.stack(16, 16)
    let ap4: usize = mem.stack(64, 16)
    let pdf4: usize = mem.stack(16, 16)
    let is_bk_exp: bool = (bflags & 1) != 0
    var sv: f32 = 0.0
    var cdf_min: f32 = 0.0
    var cdf_max: f32 = 0.0
    var sa: rec.F32x4 = rec.zero_f32x4()
    var variance: rec.F32x4 = rec.zero_f32x4()
    var mpc_vec: rec.F32x4 = rec.zero_f32x4()
    var sm_vec: rec.Flagx4 = rec.zero_flagx4()
    var sin_k4: rec.F32x4 = rec.zero_f32x4()
    var cos_k4: rec.F32x4 = rec.zero_f32x4()
    if is_bk_exp {
        let hv: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
        let hr: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED2)
        let he: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
        var sa_bk: rec.F32x4 = rec.zero_f32x4()
        if has_sa {
            sa_bk = pre_sa
        } else {
            let sa_poly: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
            let sa_raw: rec.F32x4 = spectrum.rgb_poly4_eval(sa_poly, lams)
            let bden: f32 = he.w
            let is_refl_b: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
            if is_refl_b != 0 {
                let sa_from_c: rec.F32x4 = materials.hair_sigma_a_from_reflectance_fast(sa_raw, bden)
                sa_bk = sa_from_c
            } else {
                sa_bk = sa_raw
            }
        }
        let baked_v: rec.F32x4 = vec.swizzle_f32x4_0_1_2_2(hv, rec.zero_f32x4())
        let bsv: f32 = hv.w
        let bmc_vec: rec.F32x4 = vec.swizzle_f32x4_0_1_2_2(hr, rec.zero_f32x4())
        let bmin: f32 = hr.w
        let bmax: f32 = he.x
        let bs0: f32 = he.y
        let bc0: f32 = he.z
        let bs02: f32 = bs0 * bs0
        let bc02: f32 = bc0 * bc0
        let bs1: f32 = (2.0 as f32 * bc0) * bs0
        let bc1: f32 = bc02 - bs02
        let bs2: f32 = (2.0 as f32 * bc1) * bs1
        let bc12: f32 = bc1 * bc1
        let bc2: f32 = bc12 - (bs1 * bs1)
        let bsk0: rec.F32x4 = rec.F32x4 { x: -bs1, y: 0.0, z: 0.0, w: 0.0 }
        let bsk1: rec.F32x4 = vec.with_f32x4_1(bsk0, bs0)
        let bsk2: rec.F32x4 = vec.with_f32x4_2(bsk1, bs2)
        let bsk_v: rec.F32x4 = vec.with_f32x4_3(bsk2, 0.0 as f32)
        let bck0: rec.F32x4 = rec.F32x4 { x: bc1, y: 0.0, z: 0.0, w: 0.0 }
        let bck1: rec.F32x4 = vec.with_f32x4_1(bck0, bc0)
        let bck2: rec.F32x4 = vec.with_f32x4_2(bck1, bc2)
        let bck_v: rec.F32x4 = vec.with_f32x4_3(bck2, 1.0 as f32)
        let bsm0_i: i32 = bflags & 2
        let bsm1_i: i32 = bflags & 4
        let bsm2_i: i32 = bflags & 8
        let bsm0_b: bool = bsm0_i != 0
        let bsm1_b: bool = bsm1_i != 0
        let bsm2_b: bool = bsm2_i != 0
        let bsm_v0: rec.Flagx4 = rec.Flagx4 { x: bsm0_b, y: false, z: false, w: false }
        let bsm_v1: rec.Flagx4 = vec.with_flagx4_1(bsm_v0, bsm1_b)
        let bsm_v2: rec.Flagx4 = vec.with_flagx4_2(bsm_v1, bsm2_b)
        let bsm_vec: rec.Flagx4 = vec.with_flagx4_3(bsm_v2, bsm2_b)
        sv = bsv
        cdf_min = bmin
        cdf_max = bmax
        sa = sa_bk
        variance = baked_v
        mpc_vec = bmc_vec
        sm_vec = bsm_vec
        sin_k4 = bsk_v
        cos_k4 = bck_v
    } else {
        hair_setup(mp, eum, phe, alpha_deg, bm, bn, lams, v4, s_a, sin2k, cos2k, sa_a)
        let dv0: f32 = mem.load_f32(v4)
        let dv1: f32 = mem.load_f32(v4 + 4)
        let dv2: f32 = mem.load_f32(v4 + 8)
        hair_mp_prep(dv0, mc_tmp, sm_tmp)
        let dmc0: f32 = mem.load_f32(mc_tmp)
        let dsm0_8: u8 = mem.load_u8(sm_tmp)
        hair_mp_prep(dv1, mc_tmp, sm_tmp)
        let dmc1: f32 = mem.load_f32(mc_tmp)
        let dsm1_8: u8 = mem.load_u8(sm_tmp)
        hair_mp_prep(dv2, mc_tmp, sm_tmp)
        let dmc2: f32 = mem.load_f32(mc_tmp)
        let dsm2_8: u8 = mem.load_u8(sm_tmp)
        let dynamic_v: rec.F32x4 = codec.read_f32x4(v4)
        let dmc_v0: rec.F32x4 = rec.F32x4 { x: dmc0, y: 0.0, z: 0.0, w: 0.0 }
        let dmc_v1: rec.F32x4 = vec.with_f32x4_1(dmc_v0, dmc1)
        let dmc_v2: rec.F32x4 = vec.with_f32x4_2(dmc_v1, dmc2)
        let dmc_vec: rec.F32x4 = vec.with_f32x4_3(dmc_v2, dmc2)
        let dsm0_b: bool = dsm0_8 != 0
        let dsm1_b: bool = dsm1_8 != 0
        let dsm2_b: bool = dsm2_8 != 0
        let dsm_v0: rec.Flagx4 = rec.Flagx4 { x: dsm0_b, y: false, z: false, w: false }
        let dsm_v1: rec.Flagx4 = vec.with_flagx4_1(dsm_v0, dsm1_b)
        let dsm_v2: rec.Flagx4 = vec.with_flagx4_2(dsm_v1, dsm2_b)
        let dsm_vec: rec.Flagx4 = vec.with_flagx4_3(dsm_v2, dsm2_b)
        let ds0: f32 = mem.load_f32(sin2k)
        let ds1: f32 = mem.load_f32(sin2k + 4)
        let ds2: f32 = mem.load_f32(sin2k + 8)
        let dc0: f32 = mem.load_f32(cos2k)
        let dc1: f32 = mem.load_f32(cos2k + 4)
        let dc2: f32 = mem.load_f32(cos2k + 8)
        let dsk0: rec.F32x4 = rec.F32x4 { x: -ds1, y: 0.0, z: 0.0, w: 0.0 }
        let dsk1: rec.F32x4 = vec.with_f32x4_1(dsk0, ds0)
        let dsk2: rec.F32x4 = vec.with_f32x4_2(dsk1, ds2)
        let dsk_v: rec.F32x4 = vec.with_f32x4_3(dsk2, 0.0 as f32)
        let dck0: rec.F32x4 = rec.F32x4 { x: dc1, y: 0.0, z: 0.0, w: 0.0 }
        let dck1: rec.F32x4 = vec.with_f32x4_1(dck0, dc0)
        let dck2: rec.F32x4 = vec.with_f32x4_2(dck1, dc2)
        let dck_v: rec.F32x4 = vec.with_f32x4_3(dck2, 1.0 as f32)
        let dsv: f32 = mem.load_f32(s_a)
        let limits: rec.F32F32Result = hair_cdf_limits(dsv)
        let dmin: f32 = limits.a
        let dmax: f32 = limits.b
        let dsa: rec.F32x4 = codec.read_f32x4(sa_a)
        sv = dsv
        cdf_min = dmin
        cdf_max = dmax
        sa = dsa
        variance = dynamic_v
        mpc_vec = dmc_vec
        sm_vec = dsm_vec
        sin_k4 = dsk_v
        cos_k4 = dck_v
    }
    let sv_cl: f32 = if sv > 0.0 as f32 { sv } else { 1e-6 as f32 }
    let mass: f32 = cdf_max - cdf_min
    let wiz: f32 = wi.z
    let sto: f32 = wo.x + 0.0 as f32
    let cto: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (sto * sto))
    let go: f32 = ffi.lml_safe_asinf(h)
    let sti: f32 = wi.x + 0.0 as f32
    let cti: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (sti * sti))
    let phi_i: f32 = ffi.lml_atan2f(wiz, wi.y)
    let phi_o: f32 = ffi.lml_atan2f(wo.z, wo.y)
    let phi: f32 = phi_i - phi_o
    let eta: f32 = safe_eta_b(eta_in)
    let need_p: bool = out_pdf != 0
    let need_f: bool = want_f != 0
    let pdf_dst: usize = if need_p { pdf4 } else { 0 }
    let gt: f32 = hair_prepare(sto, cto, eta, h, sa, ap4, pdf_dst)
    let vsto: rec.F32x4 = materials.spec_splat(sto)
    let vcto: rec.F32x4 = materials.spec_splat(cto)
    let stp4_0: rec.F32x4 = vec.fmul_f32x4(vsto, cos_k4)
    let stp4: rec.F32x4 = vec.fadd_f32x4(stp4_0, vec.fmul_f32x4(vcto, sin_k4))
    let ctp4_0: rec.F32x4 = vec.fmul_f32x4(vcto, cos_k4)
    let vnsto: rec.F32x4 = materials.spec_splat(-sto)
    let ctp4: rec.F32x4 = ffi.fabs_v4f32(vec.fadd_f32x4(ctp4_0, vec.fmul_f32x4(vnsto, sin_k4)))
    let mp4: rec.F32x4 = hair_mp4(cti, ctp4, sti, stp4, variance, mpc_vec, sm_vec)
    let np4: rec.F32x4 = materials.hair_np4(phi, sv_cl, mass, go, gt)
    if need_p {
        let ap_pdf_v: rec.F32x4 = codec.read_f32x4(pdf4)
        let p_fin: f32 = hair_density(ap_pdf_v, mp4, np4)
        mem.store_f32(out_pdf, p_fin)
    }
    if !need_f {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let result: rec.F32x4 = materials.hair_value(ap4, mp4, np4, wiz)
    return result
}

fn hair_sample(mp: usize, bflags: i32, wo: rec.Vec3f, uc_in: f32, u: rec.Vec2f, h: f32, eta_in: f32, eum: f32, phe: f32, alpha_deg: f32, bm: f32, bn: f32, lams: rec.F32x4, has_sa: bool, pre_sa: rec.F32x4) -> rec.BSDFSample {
    let v4: usize = mem.stack(16, 4)
    let mc_tmp: usize = mem.stack(4, 4)
    let sm_tmp: usize = mem.stack(1, 1)
    let s_a: usize = mem.stack(4, 4)
    let sin2k: usize = mem.stack(12, 4)
    let cos2k: usize = mem.stack(12, 4)
    let sa_a: usize = mem.stack(16, 16)
    let ap4: usize = mem.stack(64, 16)
    let pdf4: usize = mem.stack(16, 16)
    let is_bk_exp: bool = (bflags & 1) != 0
    var sv: f32 = 0.0
    var cdf_min: f32 = 0.0
    var cdf_max: f32 = 0.0
    var sa: rec.F32x4 = rec.zero_f32x4()
    var variance: rec.F32x4 = rec.zero_f32x4()
    var mpc_vec: rec.F32x4 = rec.zero_f32x4()
    var sm_vec: rec.Flagx4 = rec.zero_flagx4()
    var sin_k4: rec.F32x4 = rec.zero_f32x4()
    var cos_k4: rec.F32x4 = rec.zero_f32x4()
    if is_bk_exp {
        let hv: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
        let hr: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED2)
        let he: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
        var sa_bk: rec.F32x4 = rec.zero_f32x4()
        if has_sa {
            sa_bk = pre_sa
        } else {
            let sa_poly: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
            let sa_raw: rec.F32x4 = spectrum.rgb_poly4_eval(sa_poly, lams)
            let bden: f32 = he.w
            let is_refl_b: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
            if is_refl_b != 0 {
                let sa_from_c: rec.F32x4 = materials.hair_sigma_a_from_reflectance_fast(sa_raw, bden)
                sa_bk = sa_from_c
            } else {
                sa_bk = sa_raw
            }
        }
        let baked_v: rec.F32x4 = vec.swizzle_f32x4_0_1_2_2(hv, rec.zero_f32x4())
        let bsv: f32 = hv.w
        let bmc_vec: rec.F32x4 = vec.swizzle_f32x4_0_1_2_2(hr, rec.zero_f32x4())
        let bmin: f32 = hr.w
        let bmax: f32 = he.x
        let bs0: f32 = he.y
        let bc0: f32 = he.z
        let bs02: f32 = bs0 * bs0
        let bc02: f32 = bc0 * bc0
        let bs1: f32 = (2.0 as f32 * bc0) * bs0
        let bc1: f32 = bc02 - bs02
        let bs2: f32 = (2.0 as f32 * bc1) * bs1
        let bc12: f32 = bc1 * bc1
        let bc2: f32 = bc12 - (bs1 * bs1)
        let bsk0: rec.F32x4 = rec.F32x4 { x: -bs1, y: 0.0, z: 0.0, w: 0.0 }
        let bsk1: rec.F32x4 = vec.with_f32x4_1(bsk0, bs0)
        let bsk2: rec.F32x4 = vec.with_f32x4_2(bsk1, bs2)
        let bsk_v: rec.F32x4 = vec.with_f32x4_3(bsk2, 0.0 as f32)
        let bck0: rec.F32x4 = rec.F32x4 { x: bc1, y: 0.0, z: 0.0, w: 0.0 }
        let bck1: rec.F32x4 = vec.with_f32x4_1(bck0, bc0)
        let bck2: rec.F32x4 = vec.with_f32x4_2(bck1, bc2)
        let bck_v: rec.F32x4 = vec.with_f32x4_3(bck2, 1.0 as f32)
        let bsm0_i: i32 = bflags & 2
        let bsm1_i: i32 = bflags & 4
        let bsm2_i: i32 = bflags & 8
        let bsm0_b: bool = bsm0_i != 0
        let bsm1_b: bool = bsm1_i != 0
        let bsm2_b: bool = bsm2_i != 0
        let bsm_v0: rec.Flagx4 = rec.Flagx4 { x: bsm0_b, y: false, z: false, w: false }
        let bsm_v1: rec.Flagx4 = vec.with_flagx4_1(bsm_v0, bsm1_b)
        let bsm_v2: rec.Flagx4 = vec.with_flagx4_2(bsm_v1, bsm2_b)
        let bsm_vec: rec.Flagx4 = vec.with_flagx4_3(bsm_v2, bsm2_b)
        sv = bsv
        cdf_min = bmin
        cdf_max = bmax
        sa = sa_bk
        variance = baked_v
        mpc_vec = bmc_vec
        sm_vec = bsm_vec
        sin_k4 = bsk_v
        cos_k4 = bck_v
    } else {
        hair_setup(mp, eum, phe, alpha_deg, bm, bn, lams, v4, s_a, sin2k, cos2k, sa_a)
        let dv0: f32 = mem.load_f32(v4)
        let dv1: f32 = mem.load_f32(v4 + 4)
        let dv2: f32 = mem.load_f32(v4 + 8)
        hair_mp_prep(dv0, mc_tmp, sm_tmp)
        let dmc0: f32 = mem.load_f32(mc_tmp)
        let dsm0_8: u8 = mem.load_u8(sm_tmp)
        hair_mp_prep(dv1, mc_tmp, sm_tmp)
        let dmc1: f32 = mem.load_f32(mc_tmp)
        let dsm1_8: u8 = mem.load_u8(sm_tmp)
        hair_mp_prep(dv2, mc_tmp, sm_tmp)
        let dmc2: f32 = mem.load_f32(mc_tmp)
        let dsm2_8: u8 = mem.load_u8(sm_tmp)
        let dynamic_v: rec.F32x4 = codec.read_f32x4(v4)
        let dmc_v0: rec.F32x4 = rec.F32x4 { x: dmc0, y: 0.0, z: 0.0, w: 0.0 }
        let dmc_v1: rec.F32x4 = vec.with_f32x4_1(dmc_v0, dmc1)
        let dmc_v2: rec.F32x4 = vec.with_f32x4_2(dmc_v1, dmc2)
        let dmc_vec: rec.F32x4 = vec.with_f32x4_3(dmc_v2, dmc2)
        let dsm0_b: bool = dsm0_8 != 0
        let dsm1_b: bool = dsm1_8 != 0
        let dsm2_b: bool = dsm2_8 != 0
        let dsm_v0: rec.Flagx4 = rec.Flagx4 { x: dsm0_b, y: false, z: false, w: false }
        let dsm_v1: rec.Flagx4 = vec.with_flagx4_1(dsm_v0, dsm1_b)
        let dsm_v2: rec.Flagx4 = vec.with_flagx4_2(dsm_v1, dsm2_b)
        let dsm_vec: rec.Flagx4 = vec.with_flagx4_3(dsm_v2, dsm2_b)
        let ds0: f32 = mem.load_f32(sin2k)
        let ds1: f32 = mem.load_f32(sin2k + 4)
        let ds2: f32 = mem.load_f32(sin2k + 8)
        let dc0: f32 = mem.load_f32(cos2k)
        let dc1: f32 = mem.load_f32(cos2k + 4)
        let dc2: f32 = mem.load_f32(cos2k + 8)
        let dsk0: rec.F32x4 = rec.F32x4 { x: -ds1, y: 0.0, z: 0.0, w: 0.0 }
        let dsk1: rec.F32x4 = vec.with_f32x4_1(dsk0, ds0)
        let dsk2: rec.F32x4 = vec.with_f32x4_2(dsk1, ds2)
        let dsk_v: rec.F32x4 = vec.with_f32x4_3(dsk2, 0.0 as f32)
        let dck0: rec.F32x4 = rec.F32x4 { x: dc1, y: 0.0, z: 0.0, w: 0.0 }
        let dck1: rec.F32x4 = vec.with_f32x4_1(dck0, dc0)
        let dck2: rec.F32x4 = vec.with_f32x4_2(dck1, dc2)
        let dck_v: rec.F32x4 = vec.with_f32x4_3(dck2, 1.0 as f32)
        let dsv: f32 = mem.load_f32(s_a)
        let limits: rec.F32F32Result = hair_cdf_limits(dsv)
        let dmin: f32 = limits.a
        let dmax: f32 = limits.b
        let dsa: rec.F32x4 = codec.read_f32x4(sa_a)
        sv = dsv
        cdf_min = dmin
        cdf_max = dmax
        sa = dsa
        variance = dynamic_v
        mpc_vec = dmc_vec
        sm_vec = dsm_vec
        sin_k4 = dsk_v
        cos_k4 = dck_v
    }
    let sv_cl: f32 = if sv > 0.0 as f32 { sv } else { 1e-6 as f32 }
    let mass: f32 = cdf_max - cdf_min
    let sto: f32 = wo.x + 0.0 as f32
    let cto: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (sto * sto))
    let phi_o: f32 = ffi.lml_atan2f(wo.z, wo.y)
    let go: f32 = ffi.lml_safe_asinf(h)
    let eta: f32 = safe_eta_b(eta_in)
    let gt: f32 = hair_prepare(sto, cto, eta, h, sa, ap4, pdf4)
    let vsto: rec.F32x4 = materials.spec_splat(sto)
    let vcto: rec.F32x4 = materials.spec_splat(cto)
    let stp4_0: rec.F32x4 = vec.fmul_f32x4(vsto, cos_k4)
    let stp4: rec.F32x4 = vec.fadd_f32x4(stp4_0, vec.fmul_f32x4(vcto, sin_k4))
    let ctp4_0: rec.F32x4 = vec.fmul_f32x4(vcto, cos_k4)
    let vnsto: rec.F32x4 = materials.spec_splat(-sto)
    let ctp4: rec.F32x4 = ffi.fabs_v4f32(vec.fadd_f32x4(ctp4_0, vec.fmul_f32x4(vnsto, sin_k4)))
    let ap_pdf_v: rec.F32x4 = codec.read_f32x4(pdf4)
    let p0v: f32 = ap_pdf_v.x
    let s01: f32 = p0v + ap_pdf_v.y
    let s012: f32 = s01 + ap_pdf_v.z
    let total: f32 = s012 + ap_pdf_v.w
    let up0: f32 = uc_in * total
    let at_end: bool = up0 == total
    let below: f32 = ffi.lml_next_float_down(up0)
    let up: f32 = if at_end { below } else { up0 }
    let c0: bool = up < p0v
    let c1: bool = up < s01
    let c2: bool = up < s012
    let p_sel: i32 = if c0 { 0 } else { if c1 { 1 } else { if c2 { 2 } else { 3 } } }
    let lo23: f32 = if c2 { s01 } else { s012 }
    let lo123: f32 = if c1 { p0v } else { lo23 }
    let prefix: f32 = if c0 { 0.0 as f32 } else { lo123 }
    let uc_rem: f32 = float_bits.clampf((up - prefix) / vec.at_f32x4(ap_pdf_v, p_sel as i32), 0.0 as f32, 0.99999994 as f32)
    let vp_s: f32 = vec.at_f32x4(variance, p_sel as i32)
    let u0: f32 = u.x
    let u0m: f32 = ffi.maxnum_f32(u0, 1e-5 as f32)
    let omu0: f32 = 1.0 as f32 - u0
    let en2ov: f32 = spectrum.fast_exp(-2.0 as f32 / vp_s)
    let lg_v: f32 = ffi.lml_logf(u0m + (omu0 * en2ov))
    let cosT: f32 = 1.0 as f32 + (vp_s * lg_v)
    let sinT: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (cosT * cosT))
    let cosP: f32 = ffi.lml_cosf(6.2831855 as f32 * u.y)
    let sti0: f32 = -cosT * vec.at_f32x4(stp4, p_sel as i32)
    let sti: f32 = sti0 + ((sinT * cosP) * vec.at_f32x4(ctp4, p_sel as i32))
    let cti: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (sti * sti))
    var dphi: f32 = 0.0
    if p_sel < 3 {
        let phip_s: f32 = hair_phi(p_sel, go, gt)
        let tl_s: f32 = hair_sample_trimmed_logistic(uc_rem, sv_cl, cdf_min, cdf_max)
        let dp_l: f32 = phip_s + tl_s
        dphi = dp_l
    } else {
        let dp_u: f32 = 6.2831855 as f32 * uc_rem
        dphi = dp_u
    }
    let sc_pi: rec.F32F32Result = materials.hair_sincos(phi_o + dphi)
    let wiy: f32 = cti * sc_pi.b
    let wiz: f32 = cti * sc_pi.a
    let wi: rec.Vec3f = linalg_shims.vec3_make(sti, wiy, wiz)
    let mp4: rec.F32x4 = hair_mp4(cti, ctp4, sti, stp4, variance, mpc_vec, sm_vec)
    let np4: rec.F32x4 = materials.hair_np4(dphi, sv_cl, mass, go, gt)
    let pdf_fin: f32 = hair_density(ap_pdf_v, mp4, np4)
    let angle: f32 = ffi.lml_atan2f(wiz, wiy)
    let nf: rec.F32x4 = materials.hair_np4(angle - phi_o, sv_cl, mass, go, gt)
    let f_fin: rec.F32x4 = materials.hair_value(ap4, mp4, nf, wiz)
    let r0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_fin)
    let r1: rec.BSDFSample = vec.with_bsdfsample_1(r0, wi)
    let r2: rec.BSDFSample = vec.with_bsdfsample_2(r1, pdf_fin)
    let r3: rec.BSDFSample = vec.with_bsdfsample_3(r2, 1)
    let r4: rec.BSDFSample = vec.with_bsdfsample_4(r3, 1.0 as f32)
    return r4
}

// ThinDielectricBxDF::Sample_f (exact pbrt-v4)
fn thin_dielectric_sample(wo: rec.Vec3f, uc: f32, eta_in: f32) -> rec.BSDFSample {
    let woz: f32 = wo.z
    let ac: f32 = ffi.fabs_f32(woz)
    if !(ac > 0.0 as f32) {
        return rec.zero_bsdfsample()
    }
    let eta: f32 = safe_eta_b(eta_in)
    let R0: f32 = scattering.fresnel_dielectric(ac, eta)
    let T0: f32 = 1.0 as f32 - R0
    let omR2: f32 = 1.0 as f32 - (R0 * R0)
    let lt1_0: bool = R0 < 1.0 as f32
    let lt1: bool = lt1_0 && (omR2 > 0.0 as f32)
    let R: f32 = if lt1 { R0 + (((T0 * T0) * R0) / omR2) } else { R0 }
    let T: f32 = 1.0 as f32 - R
    if !(uc < R) {
        let wit: rec.Vec3f = linalg_shims.vec3_neg(wo)
        let ft: rec.F32x4 = materials.spec_splat(T / ac)
        let st0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), ft)
        let st1: rec.BSDFSample = vec.with_bsdfsample_1(st0, wit)
        let st2: rec.BSDFSample = vec.with_bsdfsample_2(st1, T)
        let st3: rec.BSDFSample = vec.with_bsdfsample_3(st2, 6)
        let st4: rec.BSDFSample = vec.with_bsdfsample_4(st3, 1.0 as f32)
        return st4
    }
    let nwx: f32 = -wo.x
    let wir: rec.Vec3f = linalg_shims.vec3_make(nwx, -wo.y, woz)
    let fr: rec.F32x4 = materials.spec_splat(R / ac)
    let sr0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), fr)
    let sr1: rec.BSDFSample = vec.with_bsdfsample_1(sr0, wir)
    let sr2: rec.BSDFSample = vec.with_bsdfsample_2(sr1, R)
    let sr3: rec.BSDFSample = vec.with_bsdfsample_3(sr2, 5)
    let sr4: rec.BSDFSample = vec.with_bsdfsample_4(sr3, 1.0 as f32)
    return sr4
}

fn maybe_reg_tr(tr: rec.TrowbridgeReitz, reg: i32) -> rec.TrowbridgeReitz {
    let do_r: bool = reg != 0
    if !do_r {
        return tr
    }
    let r: rec.TrowbridgeReitz = scattering.tr_regularize(tr)
    return r
}

// SubsurfaceMaterial::GetBxDF returns a dielectric interface. Only the
// volumetric integrator requests the separate BSSRDF after transmission.
pub fn surface_kind(material: i32) -> i32 {
    return if material == 10 { 2 } else { material }
}

fn mat_is_pure_delta_rec(mats: usize, n_mats: i32, mat_id: i32, reg: i32, depth: i32) -> i32 {
    let bad0: bool = mats == 0
    let bad1: bool = mat_id < 0
    let bad2: bool = mat_id >= n_mats
    let bad3: bool = depth >= n_mats
    let b01: bool = bad0 || bad1
    if b01 || (bad2 || bad3) {
        return 0
    }
    let mp: usize = mats + mat_id as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = surface_kind(mem.load_i32(mp + layout.PBRT_MATERIAL_KIND))
    match kind {
        1 => {
            let flags: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
            let dynamic: bool = flags != 0
            if dynamic || (reg != 0) {
                return 0
            }
            let ru_c: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
            let rv_c: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
            let rm_c: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
            let tr_c: rec.TrowbridgeReitz = make_tr_aniso(ru_c, rv_c, rm_c)
            let sm_c: bool = materials.tr_is_smooth(tr_c)
            return sm_c as i32
        }
        2 => {
            let eta_e: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ETA)
            let rm_e: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
            let no_sp_e: bool = (rm_e & 65280) == 0
            let e1: bool = (eta_e == 1.0 as f32) && no_sp_e
            let axes = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
            if reg != 0 || axes != 0 {
                return e1 as i32
            }
            let ru_e: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
            let rv_e: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
            let tr_e: rec.TrowbridgeReitz = make_tr_aniso(ru_e, rv_e, rm_e)
            let sm_e: bool = materials.tr_is_smooth(tr_e)
            return (sm_e || e1) as i32
        }
        8 => {
            return 1
        }
        9 => {
            let ma: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
            let mb: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
            let d1: i32 = depth + 1
            let da: i32 = mat_is_pure_delta_rec(mats, n_mats, ma, reg, d1)
            let db: i32 = mat_is_pure_delta_rec(mats, n_mats, mb, reg, d1)
            return da & db
        }
        _ => {
            return 0
        }
    }
}

// A layered BSDF is diffuse if its participating layer or a diffuse
// substrate scatters. Otherwise a rough interface is glossy. A pair of
// smooth interfaces only supports specular transport.
pub fn coating_class(mp: usize, kind: i32, reg: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, lams: rec.F32x4) -> i32 {
    let flags = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let albedo = materials.mat_eval_albedo_r2(mp, flags, lams)
    if spectrum.spec_is_black(albedo) == 0 { return 2 }
    var top = rec.zero_trowbridge_reitz()
    if kind == 4 {
        let base = mat_eval_albedo_r0(mp, flags, textures, p, face_idx, uv, footprint, ns, lams)
        if spectrum.spec_is_black(base) == 0 { return 2 }
        top = mat_load_tr0_cdiff(mp, flags, textures, p, face_idx, uv, footprint, ns)
    } else {
        let bottom = mat_load_roughness_layer(mp, flags, 1, textures, p, face_idx, uv, footprint, ns)
        if !materials.tr_is_smooth(maybe_reg_tr(bottom, reg)) { return 1 }
        top = mat_load_roughness_layer(mp, flags, 0, textures, p, face_idx, uv, footprint, ns)
    }
    let eta = mat_load_eta_lam(mp, lams.x)
    return if eta == 1.0 as f32 || materials.tr_is_smooth(maybe_reg_tr(top, reg)) { 0 } else { 1 }
}

// Decide whether to draw a direct-light sample using the same roughness
// and footprint that will be used for scattering. In particular, a texture
// can alternate between mirror and glossy regions of a single conductor.
pub fn mat_is_pure_delta_at(mats: usize, n_mats: i32, mat_id: i32, reg: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, lams: rec.F32x4) -> i32 {
    let valid: bool = mat_id as u32 < n_mats as u32
    if !(valid && (mats != 0)) {
        return 0
    }
    let mp: usize = mats + mat_id as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = surface_kind(mem.load_i32(mp))
    if kind == 4 || kind == 5 {
        return (coating_class(mp, kind, reg, textures, p, face_idx, ns, uv, footprint, lams) == 0) as i32
    }
    var fallback: i32 = 0
    match kind {
        1 => {
            let bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            let raw: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
            let tr: rec.TrowbridgeReitz = maybe_reg_tr(raw, reg)
            let smooth: bool = materials.tr_is_smooth(tr)
            return smooth as i32
        }
        2 => {
            let axes = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
            let matched = mat_is_pure_delta_reg(mats, n_mats, mat_id, reg)
            if axes == 0 || matched != 0 {
                return matched
            }
            let bf = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            let raw = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
            let tr = maybe_reg_tr(raw, reg)
            return materials.tr_is_smooth(tr) as i32
        }
        9 => {
            fallback = mat_is_pure_delta_reg(mats, n_mats, mat_id, reg)
            return fallback
        }
        8 => {
            return 1
        }
        _ => {
            return 0
        }
    }
}

pub fn mat_is_pure_delta_reg(mats: usize, n_mats: i32, mat_id: i32, reg: i32) -> i32 {
    let r: i32 = mat_is_pure_delta_rec(mats, n_mats, mat_id, reg, 0)
    return r
}

pub fn mat_is_pure_delta(mats: usize, n_mats: i32, mat_id: i32) -> i32 {
    let r: i32 = mat_is_pure_delta_rec(mats, n_mats, mat_id, 0, 0)
    return r
}

// Dielectric interface helpers for SubsurfaceMaterial BSSRDF entry in path/volpath
pub fn dielectric_is_smooth_reg(mp: usize, reg: i32) -> i32 {
    if mp == 0 {
        return 1
    }
    let bflags: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let eta: f32 = mat_load_eta(mp)
    let e1: bool = eta == 1.0 as f32
    if reg != 0 {
        return e1 as i32
    }
    let tr: rec.TrowbridgeReitz = mat_load_tr0_aniso(mp, bflags)
    let sm: bool = materials.tr_is_smooth(tr)
    return (sm || e1) as i32
}

fn dielectric_is_smooth(mp: usize) -> i32 {
    let r: i32 = dielectric_is_smooth_reg(mp, 0)
    return r
}

pub fn dielectric_f_and_pdf_world_reg(mp: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, mode: i32, lam0: f32, reg: i32, out_pdf: usize) -> rec.F32x4 {
    if mp == 0 {
        if out_pdf == 0 {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        mem.store_f32(out_pdf, 0.0 as f32)
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
    let wo: rec.Vec3f = linalg_shims.bsdf_to_local(fr, wo_w)
    let wi: rec.Vec3f = linalg_shims.bsdf_to_local_f_wi(fr, wi_w)
    let bflags: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let eta: f32 = mat_load_eta_lam(mp, lam0)
    let tr0: rec.TrowbridgeReitz = mat_load_tr0_aniso(mp, bflags)
    let tr: rec.TrowbridgeReitz = maybe_reg_tr(tr0, reg)
    if out_pdf == 0 {
        let rf: rec.F32x4 = materials.dielectric_f_mode(wo, wi, tr, eta, mode)
        return rf
    }
    let rfp: rec.F32x4 = materials.dielectric_f_mode(wo, wi, tr, eta, mode)
    let wo_pd: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
    let wi_pd: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
    let p_dp: f32 = materials.dielectric_pdf(wo_pd, wi_pd, tr, eta)
    mem.store_f32(out_pdf, p_dp)
    return rfp
}

pub fn dielectric_f_and_pdf_world(mp: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, mode: i32, out_pdf: usize) -> rec.F32x4 {
    let r: rec.F32x4 = dielectric_f_and_pdf_world_reg(mp, ns, dpdu, wo_w, wi_w, mode, 550.0 as f32, 0, out_pdf)
    return r
}

pub fn dielectric_pdf_world(mp: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, wo_w: rec.Vec3f, wi_w: rec.Vec3f) -> f32 {
    if mp == 0 {
        return 0.0 as f32
    }
    let fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
    let wo: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
    let wi: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
    let bflags: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let eta: f32 = mat_load_eta(mp)
    let tr: rec.TrowbridgeReitz = mat_load_tr0_aniso(mp, bflags)
    let p: f32 = materials.dielectric_pdf(wo, wi, tr, eta)
    return p
}

pub fn dielectric_sample_world_reg(mp: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, mode: i32, lam0: f32, reg: i32) -> rec.BSDFSample {
    if mp == 0 {
        return rec.zero_bsdfsample()
    }
    let fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
    let wo: rec.Vec3f = linalg_shims.bsdf_to_local(fr, wo_w)
    let bflags: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let eta: f32 = mat_load_eta_lam(mp, lam0)
    let tr0: rec.TrowbridgeReitz = mat_load_tr0_aniso(mp, bflags)
    let tr: rec.TrowbridgeReitz = maybe_reg_tr(tr0, reg)
    let bs: rec.BSDFSample = materials.dielectric_sample_flags(wo, uc, u, tr, eta, mode, 3)
    let wi_w: rec.Vec3f = linalg_shims.bsdf_from_local(fr, bs.wi)
    let bs_w: rec.BSDFSample = vec.with_bsdfsample_1(bs, wi_w)
    return bs_w
}

pub fn dielectric_sample_world(mp: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, mode: i32) -> rec.BSDFSample {
    let r: rec.BSDFSample = dielectric_sample_world_reg(mp, ns, dpdu, wo_w, uc, u, mode, 550.0 as f32, 0)
    return r
}

// Lazy helpers to read pre-baked spectra & TR alphas with unbaked fallback (zero unneeded field loads.)
fn mat_load_eta(mp: usize) -> f32 {
    let eta_raw: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ETA)
    let eta: f32 = safe_eta_b(eta_raw)
    return eta
}

fn mat_eval_spectral_eta(mp: usize, sp_id: i32, f12: i32, lam0: f32) -> f32 {
    var v: f32 = 0.0
    if sp_id <= 88 {
        let v_nm: f32 = spectrum_data.named_spectrum_eval(sp_id - 1, lam0)
        v = v_nm
    } else {
        if sp_id == 89 {
            let cnt: i32 = (f12 as u32 >> 16 as u32) as i32 & 255
            let v_in: f32 = spectrum_data.eval_spectrum_pairs_clamped(mp + layout.PBRT_MATERIAL_BAKED0, cnt, lam0)
            v = v_in
        } else {
            let v_fb: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ETA)
            v = v_fb
        }
    }
    let ok0: bool = v > 0.0 as f32
    let res: f32 = if ok0 && (v < mem.f32_from_bits(0x7f800000)) { v } else { 1.0 as f32 }
    return res
}

fn mat_load_eta_lam(mp: usize, lam0: f32) -> f32 {
    let f12: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let sp_id: i32 = (f12 as u32 >> 8 as u32) as i32 & 255
    let is_sp: bool = sp_id != 0
    if is_sp {
        let es: f32 = mat_eval_spectral_eta(mp, sp_id, f12, lam0)
        return es
    }
    let ec: f32 = mat_load_eta(mp)
    return ec
}

pub fn mat_eval_eta(mp: usize, lam0: f32) -> f32 {
    if mp == 0 {
        return 1.5 as f32
    }
    let r: f32 = mat_load_eta_lam(mp, lam0)
    return r
}

fn eval_roughness_axes(tu: i32, tv: i32, ru_fb: f32, rv_fb: f32, remap: i32, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f) -> rec.TrowbridgeReitz {
    let ru: f32 = materials.eval_texture_float_full_2(textures, tu, ru_fb, p, face_idx, uv, footprint, ns)
    let same_t: bool = tv == tu
    let tv_has: bool = tv >= 0
    var rv: f32 = 0.0
    if same_t && (tv_has || (rv_fb == ru_fb)) {
        rv = ru
    } else {
        let rv_e: f32 = materials.eval_texture_float_full_2(textures, tv, rv_fb, p, face_idx, uv, footprint, ns)
        rv = rv_e
    }
    let r: rec.TrowbridgeReitz = make_tr_aniso(ru, rv, remap)
    return r
}

fn mat_load_tr0_cdiff(mp: usize, bflags: i32, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f) -> rec.TrowbridgeReitz {
    let is_b_exp: bool = (bflags & 8) != 0
    if is_b_exp {
        let ev: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
        let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: ev.x, alpha_y: 0.0 }
        let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, ev.y)
        return t1
    }
    let tu: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
    let tv: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
    let ru_fb: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
    let rv_fb: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
    let remap: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let slopes: rec.TrowbridgeReitz = eval_roughness_axes(tu, tv, ru_fb, rv_fb, remap, textures, p, face_idx, uv, footprint, ns)
    return slopes
}

fn mat_load_tr0_aniso(mp: usize, bflags: i32) -> rec.TrowbridgeReitz {
    let is_b_exp: bool = (bflags & 8) != 0
    if is_b_exp {
        let ev: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
        let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: ev.x, alpha_y: 0.0 }
        let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, ev.y)
        return t1
    }
    let ru: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
    let rv: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
    let remap: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let r: rec.TrowbridgeReitz = make_tr_aniso(ru, rv, remap)
    return r
}

// Layer 0 is a bare surface or the coating. Layer 1 is the metal
// under a coating. All slopes use the same footprint as the rest of the BSDF.
fn mat_load_roughness_layer(mp: usize, bflags: i32, layer: i32, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f) -> rec.TrowbridgeReitz {
    let is_b: bool = (bflags & 8) != 0
    let bottom: bool = layer == 1
    if is_b {
        let ev: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
        let x: i32 = layer << 1
        let y: i32 = x + 1
        let t0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: vec.at_f32x4(ev, x as i32), alpha_y: 0.0 }
        let t1: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t0, vec.at_f32x4(ev, y as i32))
        return t1
    }
    let rup: usize = if bottom { mp + layout.PBRT_MATERIAL_ROUGHNESS_V } else { mp + layout.PBRT_MATERIAL_ROUGHNESS_U }
    let ru_fb: f32 = mem.load_f32(rup)
    let remap: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let flag: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_LAYER_FLAGS)
    if (flag & 1) != 0 {
        let a: rec.I32I32F32Result = codec.read_i32_i32_f32_result(mp + layout.PBRT_MATERIAL_LAYER_PARAMS + layer as usize * 12)
        let slopes: rec.TrowbridgeReitz = eval_roughness_axes(a.a, a.b, ru_fb, a.c, remap, textures, p, face_idx, uv, footprint, ns)
        return slopes
    }
    let kind: i32 = mem.load_i32(mp)
    if kind == 1 || kind == 2 {
        let aniso: rec.TrowbridgeReitz = mat_load_tr0_aniso(mp, bflags)
        return aniso
    }
    let r: rec.TrowbridgeReitz = make_tr(ru_fb, remap)
    return r
}

// A hit-local diffuse replacement holds four sampled wavelengths. The
// ordinary diffuse bake sets only bit 0 for an RGB polynomial. Bit 1 is
// reserved for an already evaluated spectrum on this temporary material.
pub fn diffuse_spectrum(target: usize, rho: rec.F32x4) {
    mem.fill(target, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(target + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(target + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(target + layout.PBRT_MATERIAL_TEXTURE2, -1)
    mem.store_i32(target + layout.PBRT_MATERIAL_BAKED_FLAGS, 2)
    codec.write_f32x4(target + layout.PBRT_MATERIAL_BAKED0, rho)
}

// v4's directional-hemispherical reflectance estimate, evaluated before
// path regularization using the actual shading frame and texture footprint.
pub fn rho_sample(mats: usize, id: i32, textures: usize, si: usize, footprint: rec.TextureDiffs, lams: rec.F32x4, uc: f32, u: rec.Vec2f) -> rec.F32x4 {
    let p = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
    let face = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
    let ns = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let dpdu = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let uv = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
    let wo = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
    let bs = bsdf_sample_rec(mats, id, textures, p, face, ns, dpdu, uv, footprint, wo, uc, u, lams, 0, 0, 2147483647, true)
    if bs.flags == 0 || !(bs.pdf > 0.0 as f32) {
        return rec.zero_f32x4()
    }
    let cosine = materials.spec_splat(ffi.fabs_f32(bs.wi.z))
    return vec.fdiv_f32x4(vec.fmul_f32x4(bs.f, cosine), materials.spec_splat(bs.pdf))
}

fn mat_eval_albedo_r0(mp: usize, bflags: i32, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    if bflags == 2 && mem.load_i32(mp + layout.PBRT_MATERIAL_KIND) == 0 {
        return codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
    }
    if (bflags & 1) != 0 {
        let poly: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
        let sb: rec.F32x4 = spectrum.rgb_poly4_eval(poly, lams)
        return sb
    }
    let tex_r: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
    let rgb_r0: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
    let sd_space: usize = materials.material_rgb_space(mp, textures, tex_r, 0)
    let sd: rec.F32x4 = texture_albedo.texture_albedo(textures, tex_r, sd_space, rgb_r0, p, ns, uv, footprint, face_idx, lams)
    // Bound the material after evaluating the complete texture, including extrapolation.
    let low = ffi.maxnum_v4f32(sd, rec.zero_f32x4())
    return ffi.minnum_v4f32(low, materials.spec_splat(1.0 as f32))
}

// Convert textured conductor/coatedconductor reflectance r(lambda) to k = 2*sqrt(r)/sqrt(1-r) (eta = 1),
// matching pbrt-v4 ConductorMaterial::GetBxDF & CoatedConductorMaterial::GetBxDF
fn cond_eval_tex_refl_k(mp: usize, textures: usize, tex_r: i32, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let grey: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let r0_space: usize = materials.material_rgb_space(mp, textures, tex_r, 0)
    let r0: rec.F32x4 = texture_albedo.texture_albedo(textures, tex_r, r0_space, grey, p, ns, uv, footprint, face_idx, lams)
    let z4: rec.F32x4 = materials.spec_splat(0.0 as f32)
    let hi4: rec.F32x4 = materials.spec_splat(0.9999 as f32)
    let one4: rec.F32x4 = materials.spec_splat(1.0 as f32)
    let two4: rec.F32x4 = materials.spec_splat(2.0 as f32)
    let r1: rec.F32x4 = ffi.maxnum_v4f32(r0, z4)
    let r: rec.F32x4 = ffi.minnum_v4f32(r1, hi4)
    let omr: rec.F32x4 = vec.fsub_f32x4(one4, r)
    let sr: rec.F32x4 = ffi.sqrt_v4f32(r)
    let somr: rec.F32x4 = ffi.sqrt_v4f32(omr)
    return vec.fdiv_f32x4(vec.fmul_f32x4(two4, sr), somr)
}

// Mix children are looked up before the parent is appended. The current
// node ID therefore bounds child IDs; the root has no enclosing node.
fn bsdf_f_and_pdf_rec(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, mode: i32, reg: i32, parent: i32, out_pdf: usize) -> rec.F32x4 {
    let pa_a: usize = mem.stack(4, 4)
    let pb_a: usize = mem.stack(4, 4)
    let bad0: bool = mats == 0
    let bad1: bool = mat_id < 0
    let bad2: bool = mat_id >= parent
    if !((bad0 || bad1) || bad2) {
        var visit_m_diff: bool = false
        let mp: usize = mats + mat_id as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
        let kind: i32 = surface_kind(mem.load_i32(mp))
        let want_pdf: bool = out_pdf != 0
        match kind {
            0 => {
                visit_m_diff = true
            }
            3 => {
                let woz_dt: f32 = linalg_shims.vec3_dot(wo_w, ns)
                let wiz_dt: f32 = linalg_shims.vec3_dot(wi_w, ns)
                let sh_dt: bool = (woz_dt * wiz_dt) > 0.0 as f32
                let dt_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                let ipi_dt: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
                var fdt_res: rec.F32x4 = rec.zero_f32x4()
                if sh_dt {
                    var sr_dt: rec.F32x4 = rec.zero_f32x4()
                    if (dt_bf & 1) != 0 {
                        let sr_dt_b: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED0, dt_bf, lams)
                        sr_dt = sr_dt_b
                    } else {
                        let dt_tr: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        let dt_rgbr: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
                        let dt_th_r: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
                        let sr_dt_d0_space: usize = materials.material_rgb_space(mp, textures, dt_tr, 0)
                        let sr_dt_d0: rec.F32x4 = texture_albedo.texture_albedo(textures, dt_tr, sr_dt_d0_space, dt_rgbr, p, ns, uv, footprint, face_idx, lams)
                        let sr_dt_d: rec.F32x4 = materials.dtrans_apply_scale(sr_dt_d0, mp, dt_th_r)
                        sr_dt = sr_dt_d
                    }
                    let fdt_r: rec.F32x4 = vec.fmul_f32x4(sr_dt, ipi_dt)
                    fdt_res = fdt_r
                } else {
                    var st_dt: rec.F32x4 = rec.zero_f32x4()
                    if (dt_bf & 2) != 0 {
                        let st_dt_b: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED1, dt_bf, lams)
                        st_dt = st_dt_b
                    } else {
                        let dt_tt: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
                        let dt_rgbt: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB1)
                        let dt_th_t: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
                        let st_dt_d0_space: usize = materials.material_rgb_space(mp, textures, dt_tt, 1)
                        let st_dt_d0: rec.F32x4 = texture_albedo.texture_albedo(textures, dt_tt, st_dt_d0_space, dt_rgbt, p, ns, uv, footprint, face_idx, lams)
                        let st_dt_d: rec.F32x4 = materials.dtrans_apply_scale(st_dt_d0, mp, dt_th_t)
                        st_dt = st_dt_d
                    }
                    let fdt_t: rec.F32x4 = vec.fmul_f32x4(st_dt, ipi_dt)
                    fdt_res = fdt_t
                }
                if !want_pdf {
                    return fdt_res
                }
                if !((dt_bf & 8) != 0) {
                    mem.store_f32(out_pdf, -1.0 as f32)
                    return fdt_res
                }
                let dt_ev: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
                let dt_tok: bool = dt_ev.z > 0.0 as f32
                let dt_wt: f32 = if sh_dt { dt_ev.x } else { dt_ev.y }
                let dt_aci: f32 = ffi.fabs_f32(wiz_dt)
                let dt_cp: f32 = sampling.cosine_hemisphere_pdf(dt_aci)
                let dt_pf: f32 = if dt_tok { dt_wt * dt_cp } else { 0.0 as f32 }
                mem.store_f32(out_pdf, dt_pf)
                return fdt_res
            }
            6 => {
            }
            8 => {
            }
            9 => {
                let tex_r_mx: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                let tex_t_mx: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
                let amt_tid_f: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
                let ru_mx: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
                let amt0_f: f32 = materials.eval_texture_float_full_2(textures, amt_tid_f, ru_mx, p, face_idx, uv, footprint, ns)
                let amt_f: f32 = materials.clamp_nan_b(amt0_f, 0.0 as f32, 1.0 as f32)
                let oma_f: f32 = 1.0 as f32 - amt_f
                mem.store_f32(pa_a, 0.0 as f32)
                mem.store_f32(pb_a, 0.0 as f32)
                let pa_dst: usize = if want_pdf { pa_a } else { 0 }
                let pb_dst: usize = if want_pdf { pb_a } else { 0 }
                let safe_a_f: bool = tex_r_mx != mat_id
                var fa_r: rec.F32x4 = rec.zero_f32x4()
                if safe_a_f && (tex_r_mx >= 0) {
                    let fa_v: rec.F32x4 = bsdf_f_and_pdf_rec(mats, tex_r_mx, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, mode, reg, mat_id, pa_dst)
                    fa_r = fa_v
                } else {
                    fa_r = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let safe_b_f: bool = tex_t_mx != mat_id
                var fb_r: rec.F32x4 = rec.zero_f32x4()
                if safe_b_f && (tex_t_mx >= 0) {
                    let fb_v: rec.F32x4 = bsdf_f_and_pdf_rec(mats, tex_t_mx, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, mode, reg, mat_id, pb_dst)
                    fb_r = fb_v
                } else {
                    fb_r = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let voma_f: rec.F32x4 = materials.spec_splat(oma_f)
                let vamt_f: rec.F32x4 = materials.spec_splat(amt_f)
                let ma_f: rec.F32x4 = vec.fmul_f32x4(fa_r, voma_f)
                let mf_r: rec.F32x4 = vec.fadd_f32x4(ma_f, vec.fmul_f32x4(fb_r, vamt_f))
                if !want_pdf {
                    return mf_r
                }
                let pav: f32 = mem.load_f32(pa_a)
                let pbv: f32 = mem.load_f32(pb_a)
                let def_a: bool = pav < 0.0 as f32
                let any_def: bool = def_a || (pbv < 0.0 as f32)
                let pm0: f32 = oma_f * pav
                let pm_out: f32 = if any_def { -1.0 as f32 } else { pm0 + (amt_f * pbv) }
                mem.store_f32(out_pdf, pm_out)
                return mf_r
            }
            _ => {
                let fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
                let wo: rec.Vec3f = linalg_shims.bsdf_to_local(fr, wo_w)
                let wi: rec.Vec3f = linalg_shims.bsdf_to_local_f_wi(fr, wi_w)
                match kind {
                    1 => {
                        let c_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                        let tr_c0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, c_bf, 0, textures, p, face_idx, uv, footprint, ns)
                        let tr_c: rec.TrowbridgeReitz = maybe_reg_tr(tr_c0, reg)
                        var eta_c: rec.F32x4 = rec.zero_f32x4()
                        var k_c: rec.F32x4 = rec.zero_f32x4()
                        if (c_bf & 1) != 0 {
                            let c_pe: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                            let c_pk: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                            let eta_c_bk: rec.F32x4 = spectrum.rgb_poly4_eval(c_pe, lams)
                            let k_c_bk: rec.F32x4 = spectrum.rgb_poly4_eval(c_pk, lams)
                            eta_c = eta_c_bk
                            k_c = k_c_bk
                        } else {
                            let c_tr: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                            let c_htr0: bool = c_tr >= 0
                            if c_htr0 && (textures != 0) {
                                let eta_c_tx: rec.F32x4 = materials.spec_splat(1.0 as f32)
                                let k_c_tx: rec.F32x4 = cond_eval_tex_refl_k(mp, textures, c_tr, p, face_idx, uv, footprint, ns, lams)
                                eta_c = eta_c_tx
                                k_c = k_c_tx
                            } else {
                                let eta_c_ek: rec.F32x4 = materials.conductor_optical_constant(mp, 0, lams)
                                let k_c_ek: rec.F32x4 = materials.conductor_optical_constant(mp, 1, lams)
                                eta_c = eta_c_ek
                                k_c = k_c_ek
                            }
                        }
                        if want_pdf {
                            let fc_fp: rec.F32x4 = materials.conductor_f_and_pdf(wo, wi, tr_c, eta_c, k_c, out_pdf)
                            return fc_fp
                        }
                        let fc: rec.F32x4 = materials.conductor_f(wo, wi, tr_c, eta_c, k_c)
                        return fc
                    }
                    2 => {
                        let e_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                        let e_eta: f32 = mat_load_eta_lam(mp, lams.x)
                        let tr_e0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, e_bf, 0, textures, p, face_idx, uv, footprint, ns)
                        let tr_e: rec.TrowbridgeReitz = maybe_reg_tr(tr_e0, reg)
                        if want_pdf {
                            let fe_fp: rec.F32x4 = materials.dielectric_f_and_pdf_mode(wo, wi, tr_e, e_eta, mode, 3, out_pdf)
                            return fe_fp
                        }
                        let fe: rec.F32x4 = materials.dielectric_f_mode(wo, wi, tr_e, e_eta, mode)
                        return fe
                    }
                    4 => {
                        let cd_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                        let cd_options: rec.Vec2f = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                        let cd_eta: f32 = mat_load_eta_lam(mp, lams.x)
                        let tr_cd0: rec.TrowbridgeReitz = mat_load_tr0_cdiff(mp, cd_bf, textures, p, face_idx, uv, footprint, ns)
                        let tr_cd: rec.TrowbridgeReitz = maybe_reg_tr(tr_cd0, reg)
                        let sr_cd: rec.F32x4 = mat_eval_albedo_r0(mp, cd_bf, textures, p, face_idx, uv, footprint, ns, lams)
                        let alb_cd: rec.F32x4 = materials.mat_eval_albedo_r2(mp, cd_bf, lams)
                        let cd_wo_p: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
                        let cd_wi_p: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
                        let fcd: rec.F32x4 = materials.coated_f_and_pdf(wo, wi, cd_wo_p, cd_wi_p, tr_cd, cd_eta, 0, sr_cd, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rec.zero_trowbridge_reitz(), cd_options.x, alb_cd, mp, cd_options.y, mode, out_pdf)
                        return fcd
                    }
                    5 => {
                        let cc_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                        let cc_options: rec.Vec2f = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                        let cc_th: f32 = cc_options.x
                        let cc_g: f32 = cc_options.y
                        let cc_eta: f32 = mat_load_eta_lam(mp, lams.x)
                        let tr_cc_t0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, cc_bf, 0, textures, p, face_idx, uv, footprint, ns)
                        let tr_cc_b0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, cc_bf, 1, textures, p, face_idx, uv, footprint, ns)
                        let tr_cc_t: rec.TrowbridgeReitz = maybe_reg_tr(tr_cc_t0, reg)
                        let tr_cc_b: rec.TrowbridgeReitz = maybe_reg_tr(tr_cc_b0, reg)
                        var eta_cc: rec.F32x4 = rec.zero_f32x4()
                        var k_cc: rec.F32x4 = rec.zero_f32x4()
                        if (cc_bf & 1) != 0 {
                            let cc_pe: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                            let cc_pk: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                            let eta_cc_b: rec.F32x4 = spectrum.rgb_poly4_eval(cc_pe, lams)
                            let k_cc_b: rec.F32x4 = spectrum.rgb_poly4_eval(cc_pk, lams)
                            eta_cc = eta_cc_b
                            k_cc = k_cc_b
                        } else {
                            let cc_tr: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                            let cc_htr0: bool = cc_tr >= 0
                            var eta_cc0: rec.F32x4 = rec.zero_f32x4()
                            var k_cc0: rec.F32x4 = rec.zero_f32x4()
                            if cc_htr0 && (textures != 0) {
                                let eta_cc_tx0: rec.F32x4 = materials.spec_splat(1.0 as f32)
                                let k_cc_tx0: rec.F32x4 = cond_eval_tex_refl_k(mp, textures, cc_tr, p, face_idx, uv, footprint, ns, lams)
                                eta_cc0 = eta_cc_tx0
                                k_cc0 = k_cc_tx0
                            } else {
                                let eta_cc_ek0: rec.F32x4 = materials.conductor_optical_constant(mp, 0, lams)
                                let k_cc_ek0: rec.F32x4 = materials.conductor_optical_constant(mp, 1, lams)
                                eta_cc0 = eta_cc_ek0
                                k_cc0 = k_cc_ek0
                            }
                            let v_ieta_f: rec.F32x4 = materials.spec_splat(cc_eta)
                            let eta_cc_d: rec.F32x4 = vec.fdiv_f32x4(eta_cc0, v_ieta_f)
                            let k_cc_d: rec.F32x4 = vec.fdiv_f32x4(k_cc0, v_ieta_f)
                            eta_cc = eta_cc_d
                            k_cc = k_cc_d
                        }
                        let alb_cc: rec.F32x4 = materials.mat_eval_albedo_r2(mp, cc_bf, lams)
                        let cc_wo_p: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
                        let cc_wi_p: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
                        let fcc: rec.F32x4 = materials.coated_f_and_pdf(wo, wi, cc_wo_p, cc_wi_p, tr_cc_t, cc_eta, 1, eta_cc, k_cc, tr_cc_b, cc_th, alb_cc, mp, cc_g, mode, out_pdf)
                        return fcc
                    }
                    7 => {
                        let h_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                        let h_eta: f32 = mat_load_eta(mp)
                        let h_v: f32 = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                        let h_is_bk_exp: bool = (h_bf & 1) != 0
                        if h_is_bk_exp {
                            let fh_bk: rec.F32x4 = hair_eval_core(mp, h_bf, wo, wi, h_v, h_eta, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 1, out_pdf)
                            return fh_bk
                        }
                        let h_rgb0: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
                        let h_ru: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
                        let h_rv: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
                        let fh: rec.F32x4 = hair_eval_core(mp, h_bf, wo, wi, h_v, h_eta, h_rgb0.x, h_rgb0.y, h_rgb0.z, h_ru, h_rv, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 1, out_pdf)
                        return fh
                    }
                    11 => {
                        let f_ms: rec.F32x4 = bssrdf.measured_bsdf_f_and_pdf(mp, wo, wi, lams, out_pdf)
                        return f_ms
                    }
                    _ => {
                        visit_m_diff = true
                    }
                }
            }
        }
        if visit_m_diff {
            let woz_d: f32 = linalg_shims.vec3_dot(wo_w, ns)
            let wiz_d: f32 = linalg_shims.vec3_dot(wi_w, ns)
            if (woz_d * wiz_d) > 0.0 as f32 {
                let d_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                let sr_d: rec.F32x4 = mat_eval_albedo_r0(mp, d_bf, textures, p, face_idx, uv, footprint, ns, lams)
                let ipi: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
                let fd: rec.F32x4 = vec.fmul_f32x4(sr_d, ipi)
                if !want_pdf {
                    return fd
                }
                let aci_d: f32 = ffi.fabs_f32(wiz_d)
                let pd_d: f32 = sampling.cosine_hemisphere_pdf(aci_d)
                mem.store_f32(out_pdf, pd_d)
                return fd
            }
        }
    }
    if out_pdf == 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    mem.store_f32(out_pdf, 0.0 as f32)
    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
}

pub fn bsdf_f_and_pdf_diff_reg(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, mode: i32, reg: i32, out_pdf: usize) -> rec.F32x4 {
    let r: rec.F32x4 = bsdf_f_and_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, mode, reg, 2147483647, out_pdf)
    return r
}

fn bsdf_f_and_pdf_diff(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, mode: i32, out_pdf: usize) -> rec.F32x4 {
    let r: rec.F32x4 = bsdf_f_and_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, mode, 0, 2147483647, out_pdf)
    return r
}

pub fn bsdf_f_diff(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, mode: i32) -> rec.F32x4 {
    let r: rec.F32x4 = bsdf_f_and_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, mode, 0, 2147483647, 0)
    return r
}

fn bsdf_f_and_pdf_full(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, mode: i32, out_pdf: usize) -> rec.F32x4 {
    let r: rec.F32x4 = bsdf_f_and_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, rec.zero_texture_diffs(), wo_w, wi_w, lams, mode, 0, 2147483647, out_pdf)
    return r
}

pub fn bsdf_f_full(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, mode: i32) -> rec.F32x4 {
    let r: rec.F32x4 = bsdf_f_and_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, rec.zero_texture_diffs(), wo_w, wi_w, lams, mode, 0, 2147483647, 0)
    return r
}

pub fn bsdf_f_ex(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let p_def: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let r: rec.F32x4 = bsdf_f_and_pdf_rec(mats, mat_id, textures, p_def, -1, ns, dpdu, uv, rec.zero_texture_diffs(), wo_w, wi_w, lams, 0, 0, 2147483647, 0)
    return r
}

pub fn bsdf_f(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let r: rec.F32x4 = bsdf_f_ex(mats, mat_id, textures, ns, rec.zero_vec3f(), uv, wo_w, wi_w, lams)
    return r
}

fn bsdf_pdf_rec(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, reg: i32, parent: i32) -> f32 {
    let hp_out: usize = mem.stack(4, 4)
    let bad0: bool = mats == 0
    let bad1: bool = mat_id < 0
    let bad2: bool = mat_id >= parent
    if (bad0 || bad1) || bad2 {
        return 0.0 as f32
    }
    let mp: usize = mats + mat_id as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = surface_kind(mem.load_i32(mp))
    match kind {
        0 => {
        }
        3 => {
            let woz_pdt: f32 = linalg_shims.vec3_dot(wo_w, ns)
            let wiz_pdt: f32 = linalg_shims.vec3_dot(wi_w, ns)
            let pdt_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            if (pdt_bf & 8) != 0 {
                let pdt_ev: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
                let pr_f: f32 = pdt_ev.x
                let pt_f: f32 = pdt_ev.y
                if !(pdt_ev.z > 0.0 as f32) {
                    return 0.0 as f32
                }
                let wt_f: f32 = if (woz_pdt * wiz_pdt) > 0.0 as f32 { pr_f } else { pt_f }
                let aci_dtf: f32 = ffi.fabs_f32(wiz_pdt)
                let cp_f: f32 = sampling.cosine_hemisphere_pdf(aci_dtf)
                return wt_f * cp_f
            }
            let pdt_ma: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
            let pdt_mb: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
            let rgb_r_fb: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
            let rgb_t_fb: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB1)
            let rgb_r: rec.Vec3f = materials.eval_texture_rgb_full_2(textures, pdt_ma, rgb_r_fb, p, face_idx, uv, footprint, ns)
            let rgb_t: rec.Vec3f = materials.eval_texture_rgb_full_2(textures, pdt_mb, rgb_t_fb, p, face_idx, uv, footprint, ns)
            let r0: f32 = materials.clamp_nan_b(rgb_r.x, 0.0 as f32, 1.0 as f32)
            let r1: f32 = materials.clamp_nan_b(rgb_r.y, 0.0 as f32, 1.0 as f32)
            let r2: f32 = materials.clamp_nan_b(rgb_r.z, 0.0 as f32, 1.0 as f32)
            let t0: f32 = materials.clamp_nan_b(rgb_t.x, 0.0 as f32, 1.0 as f32)
            let t1: f32 = materials.clamp_nan_b(rgb_t.y, 0.0 as f32, 1.0 as f32)
            let t2: f32 = materials.clamp_nan_b(rgb_t.z, 0.0 as f32, 1.0 as f32)
            let sr: f32 = (r0 + r1) + r2
            let st: f32 = (t0 + t1) + t2
            let sum: f32 = sr + st
            if !(sum > 0.0 as f32) {
                return 0.0 as f32
            }
            let pr: f32 = sr / sum
            let pt: f32 = st / sum
            let wt: f32 = if (woz_pdt * wiz_pdt) > 0.0 as f32 { pr } else { pt }
            let aci_dt: f32 = ffi.fabs_f32(wiz_pdt)
            let cp: f32 = sampling.cosine_hemisphere_pdf(aci_dt)
            return wt * cp
        }
        6 => {
            return 0.0 as f32
        }
        8 => {
            return 0.0 as f32
        }
        9 => {
            let pma: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
            let pmb: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
            let pamt_tid: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
            let ru_pm: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
            let pamt0: f32 = materials.eval_texture_float_full_2(textures, pamt_tid, ru_pm, p, face_idx, uv, footprint, ns)
            let pamt: f32 = materials.clamp_nan_b(pamt0, 0.0 as f32, 1.0 as f32)
            let poma: f32 = 1.0 as f32 - pamt
            let psa0: bool = pma != mat_id
            var pa_r: f32 = 0.0
            if psa0 && (pma >= 0) {
                let pa_v: f32 = bsdf_pdf_rec(mats, pma, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, reg, mat_id)
                pa_r = pa_v
            } else {
                pa_r = 0.0 as f32
            }
            let psb0: bool = pmb != mat_id
            var pb_r: f32 = 0.0
            if psb0 && (pmb >= 0) {
                let pb_v: f32 = bsdf_pdf_rec(mats, pmb, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, reg, mat_id)
                pb_r = pb_v
            } else {
                pb_r = 0.0 as f32
            }
            let pm0: f32 = poma * pa_r
            return pm0 + (pamt * pb_r)
        }
        _ => {
            let fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
            let wo: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
            let wi: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
            match kind {
                1 => {
                    let pc_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let tr_c0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, pc_bf, 0, textures, p, face_idx, uv, footprint, ns)
                    let tr_c: rec.TrowbridgeReitz = maybe_reg_tr(tr_c0, reg)
                    let pc: f32 = materials.conductor_pdf(wo, wi, tr_c)
                    return pc
                }
                2 => {
                    let pe_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let pe_eta: f32 = mat_load_eta_lam(mp, lams.x)
                    let tr_e0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, pe_bf, 0, textures, p, face_idx, uv, footprint, ns)
                    let tr_e: rec.TrowbridgeReitz = maybe_reg_tr(tr_e0, reg)
                    let pe: f32 = materials.dielectric_pdf(wo, wi, tr_e, pe_eta)
                    return pe
                }
                4 => {
                    let pcd_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let pcd_eta: f32 = mat_load_eta_lam(mp, lams.x)
                    let tr_cd0: rec.TrowbridgeReitz = mat_load_tr0_cdiff(mp, pcd_bf, textures, p, face_idx, uv, footprint, ns)
                    let tr_cd: rec.TrowbridgeReitz = maybe_reg_tr(tr_cd0, reg)
                    let pcd: f32 = materials.coated_pdf(wo, wi, tr_cd, pcd_eta, 0, rec.zero_trowbridge_reitz(), mp)
                    return pcd
                }
                5 => {
                    let pcc_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let pcc_eta: f32 = mat_load_eta_lam(mp, lams.x)
                    let tr_cct0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, pcc_bf, 0, textures, p, face_idx, uv, footprint, ns)
                    let tr_ccb0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, pcc_bf, 1, textures, p, face_idx, uv, footprint, ns)
                    let tr_cct: rec.TrowbridgeReitz = maybe_reg_tr(tr_cct0, reg)
                    let tr_ccb: rec.TrowbridgeReitz = maybe_reg_tr(tr_ccb0, reg)
                    let pcc: f32 = materials.coated_pdf(wo, wi, tr_cct, pcc_eta, 1, tr_ccb, mp)
                    return pcc
                }
                7 => {
                    let ph_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let ph_eta: f32 = mat_load_eta(mp)
                    let h_p: f32 = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                    let ph_is_bk_exp: bool = (ph_bf & 1) != 0
                    if ph_is_bk_exp {
                        hair_eval_core(mp, ph_bf, wo, wi, h_p, ph_eta, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 0, hp_out)
                        let ph_rb: f32 = mem.load_f32(hp_out)
                        return ph_rb
                    }
                    let hp_v: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
                    let ph_ru: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
                    let ph_rv: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
                    hair_eval_core(mp, ph_bf, wo, wi, h_p, ph_eta, hp_v.x, hp_v.y, hp_v.z, ph_ru, ph_rv, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 0, hp_out)
                    let ph_r: f32 = mem.load_f32(hp_out)
                    return ph_r
                }
                11 => {
                    let p_ms: f32 = bssrdf.measured_bsdf_pdf(mp, wo, wi)
                    return p_ms
                }
                _ => {
                }
            }
        }
    }
    let woz_pd: f32 = linalg_shims.vec3_dot(wo_w, ns)
    let wiz_pd: f32 = linalg_shims.vec3_dot(wi_w, ns)
    let sh: bool = (woz_pd * wiz_pd) > 0.0 as f32
    let aci: f32 = ffi.fabs_f32(wiz_pd)
    let pd: f32 = sampling.cosine_hemisphere_pdf(aci)
    let rd: f32 = if sh { pd } else { 0.0 as f32 }
    return rd
}

pub fn bsdf_pdf_diff_reg(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, reg: i32) -> f32 {
    let r: f32 = bsdf_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, reg, 2147483647)
    return r
}

fn bsdf_pdf_diff(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4) -> f32 {
    let r: f32 = bsdf_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, wi_w, lams, 0, 2147483647)
    return r
}

pub fn bsdf_pdf_full(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4) -> f32 {
    let r: f32 = bsdf_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, rec.zero_texture_diffs(), wo_w, wi_w, lams, 0, 2147483647)
    return r
}

pub fn bsdf_pdf_ex(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4) -> f32 {
    let p_def: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let r: f32 = bsdf_pdf_rec(mats, mat_id, textures, p_def, -1, ns, dpdu, uv, rec.zero_texture_diffs(), wo_w, wi_w, lams, 0, 2147483647)
    return r
}

pub fn bsdf_pdf(mats: usize, mat_id: i32, ns: rec.Vec3f, wo_w: rec.Vec3f, wi_w: rec.Vec3f) -> f32 {
    let lams_def: rec.F32x4 = materials.spec_splat(550.0 as f32)
    let r: f32 = bsdf_pdf_ex(mats, mat_id, 0, ns, rec.zero_vec3f(), rec.zero_vec2f(), wo_w, wi_w, lams_def)
    return r
}

fn bsdf_sample_rec(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4, mode: i32, reg: i32, parent: i32, local_sample: bool) -> rec.BSDFSample {
    let pmix_a: usize = mem.stack(4, 4)
    let bad0: bool = mats == 0
    let bad1: bool = mat_id < 0
    let bad2: bool = mat_id >= parent
    if (bad0 || bad1) || bad2 {
        return rec.zero_bsdfsample()
    }
    let mp: usize = mats + mat_id as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = surface_kind(mem.load_i32(mp))
    match kind {
        6 => {
            return rec.zero_bsdfsample()
        }
        9 => {
            let tex_r_sm: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
            let tex_t_sm: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
            let samt_tid: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
            let ru_sm: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
            let samt0: f32 = materials.eval_texture_float_full_2(textures, samt_tid, ru_sm, p, face_idx, uv, footprint, ns)
            let samt: f32 = materials.clamp_nan_b(samt0, 0.0 as f32, 1.0 as f32)
            let soma: f32 = 1.0 as f32 - samt
            let pick_b: bool = uc < samt
            let sel_mid: i32 = if pick_b { tex_t_sm } else { tex_r_sm }
            let sel_prob: f32 = if pick_b { samt } else { soma }
            if !(sel_prob > 0.0 as f32) {
                return rec.zero_bsdfsample()
            }
            let uc_b: f32 = uc / sel_prob
            let uc_rem0: f32 = if pick_b { uc_b } else { (uc - samt) / sel_prob }
            let uc_rem: f32 = materials.clamp_nan_b(uc_rem0, 0.0 as f32, 0.99999994 as f32)
            let sm_ok0: bool = sel_mid != mat_id
            if !(sm_ok0 && (sel_mid >= 0)) {
                return rec.zero_bsdfsample()
            }
            let sm_res: rec.BSDFSample = bsdf_sample_rec(mats, sel_mid, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, uc_rem, u, lams, mode, reg, mat_id, false)
            let sm_pdf: f32 = sm_res.pdf
            let sm_fl: i32 = sm_res.flags
            if !(sm_pdf > 0.0 as f32) {
                return rec.zero_bsdfsample()
            }
            if !((sm_fl & 4) == 0) {
                let vsp: rec.F32x4 = materials.spec_splat(sel_prob)
                let sm_f1: rec.F32x4 = vec.fmul_f32x4(sm_res.f, vsp)
                let sm_p1: f32 = sm_pdf * sel_prob
                let rs0: rec.BSDFSample = vec.with_bsdfsample_0(sm_res, sm_f1)
                let rs1: rec.BSDFSample = vec.with_bsdfsample_2(rs0, sm_p1)
                return rs1
            }
            let sm_wi: rec.Vec3f = sm_res.wi
            let f_mix: rec.F32x4 = bsdf_f_and_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, sm_wi, lams, mode, reg, parent, pmix_a)
            let p_mix0: f32 = mem.load_f32(pmix_a)
            var p_mix: f32 = 0.0
            if p_mix0 < 0.0 as f32 {
                let p_mix_fb: f32 = bsdf_pdf_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, sm_wi, lams, reg, parent)
                p_mix = p_mix_fb
            } else {
                p_mix = p_mix0
            }
            if !(p_mix > 0.0 as f32) {
                return rec.zero_bsdfsample()
            }
            let rm0: rec.BSDFSample = vec.with_bsdfsample_0(sm_res, f_mix)
            let rm1: rec.BSDFSample = vec.with_bsdfsample_2(rm0, p_mix)
            return rm1
        }
        _ => {
            let fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
            let wo: rec.Vec3f = linalg_shims.bsdf_to_local(fr, wo_w)
            let woz: f32 = wo.z
            if local_sample {
                if woz == 0.0 as f32 {
                    return rec.zero_bsdfsample()
                }
            }
            var bs: rec.BSDFSample = rec.zero_bsdfsample()
            match kind {
                1 => {
                    let sc_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let tr_c0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, sc_bf, 0, textures, p, face_idx, uv, footprint, ns)
                    let tr_c: rec.TrowbridgeReitz = maybe_reg_tr(tr_c0, reg)
                    var eta_c: rec.F32x4 = rec.zero_f32x4()
                    var k_c: rec.F32x4 = rec.zero_f32x4()
                    if (sc_bf & 1) != 0 {
                        let sc_pe: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        let sc_pk: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        let eta_c_sb: rec.F32x4 = spectrum.rgb_poly4_eval(sc_pe, lams)
                        let k_c_sb: rec.F32x4 = spectrum.rgb_poly4_eval(sc_pk, lams)
                        eta_c = eta_c_sb
                        k_c = k_c_sb
                    } else {
                        let sc_tr: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        let sc_htr0: bool = sc_tr >= 0
                        if sc_htr0 && (textures != 0) {
                            let eta_c_st: rec.F32x4 = materials.spec_splat(1.0 as f32)
                            let k_c_st: rec.F32x4 = cond_eval_tex_refl_k(mp, textures, sc_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_c = eta_c_st
                            k_c = k_c_st
                        } else {
                            let eta_c_se: rec.F32x4 = materials.conductor_optical_constant(mp, 0, lams)
                            let k_c_se: rec.F32x4 = materials.conductor_optical_constant(mp, 1, lams)
                            eta_c = eta_c_se
                            k_c = k_c_se
                        }
                    }
                    let sc_s: rec.BSDFSample = materials.conductor_sample(wo, u, tr_c, eta_c, k_c)
                    bs = sc_s
                }
                2 => {
                    let se_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let se_eta: f32 = mat_load_eta_lam(mp, lams.x)
                    let tr_e0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, se_bf, 0, textures, p, face_idx, uv, footprint, ns)
                    let tr_e: rec.TrowbridgeReitz = maybe_reg_tr(tr_e0, reg)
                    let se_s: rec.BSDFSample = materials.dielectric_sample_flags(wo, uc, u, tr_e, se_eta, mode, 3)
                    bs = se_s
                }
                3 => {
                    let sdt_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    var pr: f32 = 0.0
                    var pt: f32 = 0.0
                    var sdt_tr_v: i32 = 0
                    var sdt_tt_v: i32 = 0
                    var cr_dt_v: rec.Vec3f = rec.zero_vec3f()
                    var ct_dt_v: rec.Vec3f = rec.zero_vec3f()
                    if (sdt_bf & 8) != 0 {
                        let sdt_ev: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
                        let pr_sf: f32 = sdt_ev.x
                        let pt_sf: f32 = sdt_ev.y
                        if !(sdt_ev.z > 0.0 as f32) {
                            return rec.zero_bsdfsample()
                        }
                        pr = pr_sf
                        pt = pt_sf
                        sdt_tr_v = -1
                        sdt_tt_v = -1
                        cr_dt_v = rec.zero_vec3f()
                        ct_dt_v = rec.zero_vec3f()
                    } else {
                        let sdt_tr: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        let sdt_tt: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
                        let sdt_rgbr: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
                        let sdt_rgbt: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB1)
                        let cr_dt_s: rec.Vec3f = materials.eval_texture_rgb_full_2(textures, sdt_tr, sdt_rgbr, p, face_idx, uv, footprint, ns)
                        let ct_dt_s: rec.Vec3f = materials.eval_texture_rgb_full_2(textures, sdt_tt, sdt_rgbt, p, face_idx, uv, footprint, ns)
                        let r0: f32 = materials.clamp_nan_b(cr_dt_s.x, 0.0 as f32, 1.0 as f32)
                        let r1: f32 = materials.clamp_nan_b(cr_dt_s.y, 0.0 as f32, 1.0 as f32)
                        let r2: f32 = materials.clamp_nan_b(cr_dt_s.z, 0.0 as f32, 1.0 as f32)
                        let t0: f32 = materials.clamp_nan_b(ct_dt_s.x, 0.0 as f32, 1.0 as f32)
                        let t1: f32 = materials.clamp_nan_b(ct_dt_s.y, 0.0 as f32, 1.0 as f32)
                        let t2: f32 = materials.clamp_nan_b(ct_dt_s.z, 0.0 as f32, 1.0 as f32)
                        let sr_sum: f32 = (r0 + r1) + r2
                        let st_sum: f32 = (t0 + t1) + t2
                        let tot: f32 = sr_sum + st_sum
                        if !(tot > 0.0 as f32) {
                            return rec.zero_bsdfsample()
                        }
                        let pr_sd: f32 = sr_sum / tot
                        let pt_sd: f32 = st_sum / tot
                        pr = pr_sd
                        pt = pt_sd
                        sdt_tr_v = sdt_tr
                        sdt_tt_v = sdt_tt
                        cr_dt_v = cr_dt_s
                        ct_dt_v = ct_dt_s
                    }
                    let wi_dt0: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
                    let dtx: f32 = wi_dt0.x
                    let dty: f32 = wi_dt0.y
                    let dtz: f32 = wi_dt0.z
                    let ndtz: f32 = -dtz
                    let do_r: bool = uc < pr
                    let wo_neg_dt: bool = woz < 0.0 as f32
                    if do_r {
                        let zr: f32 = if wo_neg_dt { ndtz } else { dtz }
                        let wir_dt: rec.Vec3f = linalg_shims.vec3_make(dtx, dty, zr)
                        var srdt: rec.F32x4 = rec.zero_f32x4()
                        if (sdt_bf & 1) != 0 {
                            let srdt_b: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED0, sdt_bf, lams)
                            srdt = srdt_b
                        } else {
                            let sdt_th_r: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
                            let srdt_d0_space: usize = materials.material_rgb_space(mp, textures, sdt_tr_v, 0)
                            let srdt_d0: rec.F32x4 = texture_albedo.texture_albedo(textures, sdt_tr_v, srdt_d0_space, cr_dt_v, p, ns, uv, footprint, face_idx, lams)
                            let srdt_d: rec.F32x4 = materials.dtrans_apply_scale(srdt_d0, mp, sdt_th_r)
                            srdt = srdt_d
                        }
                        let ipir: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
                        let f_dtr: rec.F32x4 = vec.fmul_f32x4(srdt, ipir)
                        let cp_r: f32 = sampling.cosine_hemisphere_pdf(dtz)
                        let pdf_dtr: f32 = cp_r * pr
                        let sra0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_dtr)
                        let sra1: rec.BSDFSample = vec.with_bsdfsample_1(sra0, wir_dt)
                        let sra2: rec.BSDFSample = vec.with_bsdfsample_2(sra1, pdf_dtr)
                        let sra3: rec.BSDFSample = vec.with_bsdfsample_3(sra2, 1)
                        let sra4: rec.BSDFSample = vec.with_bsdfsample_4(sra3, 1.0 as f32)
                        bs = sra4
                    } else {
                        let zt: f32 = if wo_neg_dt { dtz } else { ndtz }
                        let wit_dt: rec.Vec3f = linalg_shims.vec3_make(dtx, dty, zt)
                        var stdt: rec.F32x4 = rec.zero_f32x4()
                        if (sdt_bf & 2) != 0 {
                            let stdt_b: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED1, sdt_bf, lams)
                            stdt = stdt_b
                        } else {
                            let sdt_th_t: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
                            let stdt_d0_space: usize = materials.material_rgb_space(mp, textures, sdt_tt_v, 1)
                            let stdt_d0: rec.F32x4 = texture_albedo.texture_albedo(textures, sdt_tt_v, stdt_d0_space, ct_dt_v, p, ns, uv, footprint, face_idx, lams)
                            let stdt_d: rec.F32x4 = materials.dtrans_apply_scale(stdt_d0, mp, sdt_th_t)
                            stdt = stdt_d
                        }
                        let ipit: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
                        let f_dtt: rec.F32x4 = vec.fmul_f32x4(stdt, ipit)
                        let cp_t: f32 = sampling.cosine_hemisphere_pdf(dtz)
                        let pdf_dtt: f32 = cp_t * pt
                        let sta0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_dtt)
                        let sta1: rec.BSDFSample = vec.with_bsdfsample_1(sta0, wit_dt)
                        let sta2: rec.BSDFSample = vec.with_bsdfsample_2(sta1, pdf_dtt)
                        let sta3: rec.BSDFSample = vec.with_bsdfsample_3(sta2, 2)
                        let sta4: rec.BSDFSample = vec.with_bsdfsample_4(sta3, 1.0 as f32)
                        bs = sta4
                    }
                }
                4 => {
                    let scd_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let scd_options: rec.Vec2f = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    let scd_eta: f32 = mat_load_eta_lam(mp, lams.x)
                    let tr_cd0: rec.TrowbridgeReitz = mat_load_tr0_cdiff(mp, scd_bf, textures, p, face_idx, uv, footprint, ns)
                    let tr_cd: rec.TrowbridgeReitz = maybe_reg_tr(tr_cd0, reg)
                    let sr_cd: rec.F32x4 = mat_eval_albedo_r0(mp, scd_bf, textures, p, face_idx, uv, footprint, ns, lams)
                    let alb_cd: rec.F32x4 = materials.mat_eval_albedo_r2(mp, scd_bf, lams)
                    let scd_s: rec.BSDFSample = materials.coated_sample(wo, uc, u, tr_cd, scd_eta, 0, sr_cd, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rec.zero_trowbridge_reitz(), scd_options.x, alb_cd, mp, scd_options.y, mode)
                    bs = scd_s
                }
                5 => {
                    let scc_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let scc_options: rec.Vec2f = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    let scc_th: f32 = scc_options.x
                    let scc_g: f32 = scc_options.y
                    let scc_eta: f32 = mat_load_eta_lam(mp, lams.x)
                    let tr_cct0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, scc_bf, 0, textures, p, face_idx, uv, footprint, ns)
                    let tr_ccb0: rec.TrowbridgeReitz = mat_load_roughness_layer(mp, scc_bf, 1, textures, p, face_idx, uv, footprint, ns)
                    let tr_cct: rec.TrowbridgeReitz = maybe_reg_tr(tr_cct0, reg)
                    let tr_ccb: rec.TrowbridgeReitz = maybe_reg_tr(tr_ccb0, reg)
                    var eta_cc: rec.F32x4 = rec.zero_f32x4()
                    var k_cc: rec.F32x4 = rec.zero_f32x4()
                    if (scc_bf & 1) != 0 {
                        let scc_pe: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        let scc_pk: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        let eta_cc_sb: rec.F32x4 = spectrum.rgb_poly4_eval(scc_pe, lams)
                        let k_cc_sb: rec.F32x4 = spectrum.rgb_poly4_eval(scc_pk, lams)
                        eta_cc = eta_cc_sb
                        k_cc = k_cc_sb
                    } else {
                        let scc_tr: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        let scc_htr0: bool = scc_tr >= 0
                        var eta_cc0_s: rec.F32x4 = rec.zero_f32x4()
                        var k_cc0_s: rec.F32x4 = rec.zero_f32x4()
                        if scc_htr0 && (textures != 0) {
                            let eta_cc_stx0: rec.F32x4 = materials.spec_splat(1.0 as f32)
                            let k_cc_stx0: rec.F32x4 = cond_eval_tex_refl_k(mp, textures, scc_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_cc0_s = eta_cc_stx0
                            k_cc0_s = k_cc_stx0
                        } else {
                            let eta_cc_sek0: rec.F32x4 = materials.conductor_optical_constant(mp, 0, lams)
                            let k_cc_sek0: rec.F32x4 = materials.conductor_optical_constant(mp, 1, lams)
                            eta_cc0_s = eta_cc_sek0
                            k_cc0_s = k_cc_sek0
                        }
                        let v_ieta_s: rec.F32x4 = materials.spec_splat(scc_eta)
                        let eta_cc_sd: rec.F32x4 = vec.fdiv_f32x4(eta_cc0_s, v_ieta_s)
                        let k_cc_sd: rec.F32x4 = vec.fdiv_f32x4(k_cc0_s, v_ieta_s)
                        eta_cc = eta_cc_sd
                        k_cc = k_cc_sd
                    }
                    let alb_cc: rec.F32x4 = materials.mat_eval_albedo_r2(mp, scc_bf, lams)
                    let scc_s: rec.BSDFSample = materials.coated_sample(wo, uc, u, tr_cct, scc_eta, 1, eta_cc, k_cc, tr_ccb, scc_th, alb_cc, mp, scc_g, mode)
                    bs = scc_s
                }
                7 => {
                    let sh_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let sh_eta: f32 = mat_load_eta(mp)
                    let h_s: f32 = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                    let sh_is_bk_exp: bool = (sh_bf & 1) != 0
                    if sh_is_bk_exp {
                        let sh_sb: rec.BSDFSample = hair_sample(mp, sh_bf, wo, uc, u, h_s, sh_eta, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
                        bs = sh_sb
                    } else {
                        let sh_rgb0: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
                        let sh_ru: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
                        let sh_rv: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
                        let sh_sd: rec.BSDFSample = hair_sample(mp, sh_bf, wo, uc, u, h_s, sh_eta, sh_rgb0.x, sh_rgb0.y, sh_rgb0.z, sh_ru, sh_rv, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
                        bs = sh_sd
                    }
                }
                8 => {
                    let std_eta: f32 = mat_load_eta_lam(mp, lams.x)
                    let std_s: rec.BSDFSample = thin_dielectric_sample(wo, uc, std_eta)
                    bs = std_s
                }
                11 => {
                    let ms_s: rec.BSDFSample = bssrdf.measured_bsdf_sample(mp, wo, u, lams)
                    bs = ms_s
                }
                _ => {
                    let sd_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                    let wi_d0: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
                    let wo_neg: bool = woz < 0.0 as f32
                    let dz: f32 = wi_d0.z
                    let dzf: f32 = if wo_neg { -dz } else { dz }
                    let wi_dl: rec.Vec3f = linalg_shims.vec3_make(wi_d0.x, wi_d0.y, dzf)
                    let sr_d: rec.F32x4 = mat_eval_albedo_r0(mp, sd_bf, textures, p, face_idx, uv, footprint, ns, lams)
                    let ipi: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
                    let f_d: rec.F32x4 = vec.fmul_f32x4(sr_d, ipi)
                    let pdf_d: f32 = sampling.cosine_hemisphere_pdf(dz)
                    let sd0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_d)
                    let sd1: rec.BSDFSample = vec.with_bsdfsample_1(sd0, wi_dl)
                    let sd2: rec.BSDFSample = vec.with_bsdfsample_2(sd1, pdf_d)
                    let sd3: rec.BSDFSample = vec.with_bsdfsample_3(sd2, 1)
                    let sd4: rec.BSDFSample = vec.with_bsdfsample_4(sd3, 1.0 as f32)
                    bs = sd4
                }
            }
            if local_sample {
                return bs
            }
            let wi_w: rec.Vec3f = linalg_shims.bsdf_from_local(fr, bs.wi)
            let bs_w: rec.BSDFSample = vec.with_bsdfsample_1(bs, wi_w)
            return bs_w
        }
    }
}

pub fn bsdf_sample_diff_reg(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4, mode: i32, reg: i32) -> rec.BSDFSample {
    let r: rec.BSDFSample = bsdf_sample_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, uc, u, lams, mode, reg, 2147483647, false)
    return r
}

pub fn bsdf_sample_diff(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4, mode: i32) -> rec.BSDFSample {
    let r: rec.BSDFSample = bsdf_sample_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, footprint, wo_w, uc, u, lams, mode, 0, 2147483647, false)
    return r
}

pub fn bsdf_sample_full(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4, mode: i32) -> rec.BSDFSample {
    let r: rec.BSDFSample = bsdf_sample_rec(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, rec.zero_texture_diffs(), wo_w, uc, u, lams, mode, 0, 2147483647, false)
    return r
}

pub fn bsdf_sample_ex(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4) -> rec.BSDFSample {
    let p_def: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let r: rec.BSDFSample = bsdf_sample_rec(mats, mat_id, textures, p_def, -1, ns, dpdu, uv, rec.zero_texture_diffs(), wo_w, uc, u, lams, 0, 0, 2147483647, false)
    return r
}

pub fn bsdf_sample(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, uv: rec.Vec2f, wo_w: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4) -> rec.BSDFSample {
    let r: rec.BSDFSample = bsdf_sample_ex(mats, mat_id, textures, ns, rec.zero_vec3f(), uv, wo_w, uc, u, lams)
    return r
}

// v4 HashFloat(p, wo, m0, m1). Preserve the Float bit patterns and the two
// 64-bit handles, using stable material IDs rather than process addresses.
fn mix_hash_u(p: rec.Vec3f, wo: rec.Vec3f, m0: i64, m1: i64) -> f32 {
    let key: usize = mem.stack(40, 8)
    codec.write_vec3f(key, p)
    codec.write_vec3f(key + 12, wo)
    mem.store_i64(key + 24, m0)
    mem.store_i64(key + 32, m1)
    let hash: i64 = ffi.lml_murmur_hash64a(key, 40 as i64, 0)
    return hash as i32 as u32 as f32 * 2.3283064e-10 as f32
}

// Stochastically resolve Material "mix" (kind == 9) to a concrete child material id (matching v4 MixMaterial::ChooseMaterial).
// Writes resolved id into si->mat_id (field 9) and returns it.
pub fn resolve_mix_material(mats: usize, n_mats: i32, mat_id: i32, textures: usize, si: usize) -> i32 {
    let r: i32 = resolve_mix_material_diff(mats, n_mats, mat_id, textures, si, rec.zero_texture_diffs())
    return r
}

pub fn resolve_mix_material_diff(mats: usize, n_mats: i32, mat_id: i32, textures: usize, si: usize, footprint: rec.TextureDiffs) -> i32 {
    let si_p: rec.Vec3f = codec.read_vec3f(si)
    let si_mat_p: usize = si + layout.SURFACE_INTERACTION_MATERIAL
    let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
    let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
    let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
    var cur: i32 = mat_id
    var dep: i32 = 0
    loop {
        let ok0: bool = cur >= 0
        let ok1: bool = cur < n_mats
        let ok2: bool = dep < n_mats
        if !((ok0 && ok1) && ok2) {
            break
        }
        let mp: usize = mats + cur as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
        let mk: i32 = mem.load_i32(mp)
        if mk != 9 {
            break
        }
        let m0: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
        let m1: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
        let atid: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
        let ru: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
        let amt0: f32 = materials.eval_texture_float_full_2(textures, atid, ru, si_p, si_tri, si_uv, footprint, si_ns)
        var next: i32 = 0
        if !(amt0 > 0.0 as f32) {
            next = m0
        } else {
            if amt0 >= 1.0 as f32 {
                next = m1
            } else {
                let named = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED1) == 1
                let k0 = if named { mem.load_i64(mp + layout.PBRT_MATERIAL_BAKED0) } else { m0 as i64 }
                let k1 = if named { mem.load_i64(mp + layout.PBRT_MATERIAL_BAKED0 + 8) } else { m1 as i64 }
                let u: f32 = mix_hash_u(si_p, si_wo, k0, k1)
                let picked: i32 = if amt0 < u { m0 } else { m1 }
                next = picked
            }
        }
        let dep1: i32 = dep + 1
        cur = next
        dep = dep1
    }
    mem.store_i32(si_mat_p, cur)
    return cur
}

// PathIntegrator::SampleLd and VolPathIntegrator::SampleLd move only the
// light-sampling context. Do not move the shading point or the continuation
// MIS context. The BSSRDF exit lobe is reflective, its entry is dielectric.
pub fn direct_light_origin(si: usize, prep: usize, kind: i32) -> rec.Vec3f {
    var visit_reflect: bool = false
    var visit_transmit: bool = false
    let p: rec.Vec3f = codec.read_vec3f(si)
    match kind {
        0 => {
            visit_reflect = true
        }
        1 => {
            visit_reflect = true
        }
        4 => {
            visit_reflect = true
        }
        5 => {
            visit_reflect = true
        }
        7 => {
            visit_reflect = true
        }
        11 => {
            visit_reflect = true
        }
        2 => {
            if prep == 0 {
                return p
            }
            let ior: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
            if !(ior == 1.0 as f32) {
                return p
            }
            visit_transmit = true
        }
        3 => {
            if prep == 0 {
                return p
            }
            let r: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
            let t: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
            let r_zero: i32 = spectrum.spec_is_black(r)
            let t_zero: i32 = spectrum.spec_is_black(t)
            if r_zero == t_zero {
                return p
            }
            if r_zero == 0 {
                visit_reflect = true
            } else {
                visit_transmit = true
            }
        }
        _ => {
            return p
        }
    }
    var flip: bool = false
    if visit_reflect {
        flip = false
    }
    if visit_transmit {
        flip = true
    }
    let err_value: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
    let wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
    let ng: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let back: rec.Vec3f = linalg_shims.vec3_neg(wo)
    let dir: rec.Vec3f = if flip { back } else { wo }
    let ctx: rec.Vec3f = ray_interaction.offset_ray_origin(p, err_value, ng, dir)
    return ctx
}

pub fn bsdf_prepare(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, wo_w: rec.Vec3f, lams: rec.F32x4, reg: i32, out: usize) -> i32 {
    let bad0: bool = mats == 0
    if bad0 || (mat_id < 0) {
        return 0
    }
    let mp: usize = mats + mat_id as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = surface_kind(mem.load_i32(mp))
    var fr: rec.Frame = rec.zero_frame()
    var wo: rec.Vec3f = rec.zero_vec3f()
    var wo_pdf: rec.Vec3f = rec.zero_vec3f()
    var bf: i32 = 0
    var tr_c0: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var tr_c: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var c_pe: rec.F32x4 = rec.zero_f32x4()
    var c_pk: rec.F32x4 = rec.zero_f32x4()
    var eta_c_bk: rec.F32x4 = rec.zero_f32x4()
    var k_c_bk: rec.F32x4 = rec.zero_f32x4()
    var eta_c: rec.F32x4 = rec.zero_f32x4()
    var k_c: rec.F32x4 = rec.zero_f32x4()
    var c_tr: i32 = 0
    var c_htr0: bool = false
    var eta_c_tx: rec.F32x4 = rec.zero_f32x4()
    var k_c_tx: rec.F32x4 = rec.zero_f32x4()
    var eta_c_ek: rec.F32x4 = rec.zero_f32x4()
    var k_c_ek: rec.F32x4 = rec.zero_f32x4()
    var e_eta: f32 = 0.0
    var tr_e0: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var tr_e: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var cd_options: rec.Vec2f = rec.zero_vec2f()
    var cd_eta: f32 = 0.0
    var tr_cd0: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var tr_cd: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var sr_cd: rec.F32x4 = rec.zero_f32x4()
    var alb_cd: rec.F32x4 = rec.zero_f32x4()
    var cc_options: rec.Vec2f = rec.zero_vec2f()
    var cc_th: f32 = 0.0
    var cc_eta: f32 = 0.0
    var tr_cct0: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var tr_ccb0: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var tr_cct: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var tr_ccb: rec.TrowbridgeReitz = rec.zero_trowbridge_reitz()
    var cc_pe: rec.F32x4 = rec.zero_f32x4()
    var cc_pk: rec.F32x4 = rec.zero_f32x4()
    var eta_cc_b: rec.F32x4 = rec.zero_f32x4()
    var k_cc_b: rec.F32x4 = rec.zero_f32x4()
    var eta_cc: rec.F32x4 = rec.zero_f32x4()
    var k_cc: rec.F32x4 = rec.zero_f32x4()
    var cc_tr: i32 = 0
    var cc_htr0: bool = false
    var eta_cc_tx0: rec.F32x4 = rec.zero_f32x4()
    var k_cc_tx0: rec.F32x4 = rec.zero_f32x4()
    var eta_cc0: rec.F32x4 = rec.zero_f32x4()
    var k_cc0: rec.F32x4 = rec.zero_f32x4()
    var eta_cc_ek0: rec.F32x4 = rec.zero_f32x4()
    var k_cc_ek0: rec.F32x4 = rec.zero_f32x4()
    var v_ieta: rec.F32x4 = rec.zero_f32x4()
    var eta_cc_d: rec.F32x4 = rec.zero_f32x4()
    var k_cc_d: rec.F32x4 = rec.zero_f32x4()
    var alb_cc: rec.F32x4 = rec.zero_f32x4()
    var h_eta: f32 = 0.0
    var h_v: f32 = 0.0
    var h_is_bk_e: bool = false
    var hbep: usize = 0
    var h_poly: rec.F32x4 = rec.zero_f32x4()
    var h_sa_raw: rec.F32x4 = rec.zero_f32x4()
    var h_is_refl_b: i32 = 0
    var h_ev: rec.F32x4 = rec.zero_f32x4()
    var h_sa_c: rec.F32x4 = rec.zero_f32x4()
    var h_sa: rec.F32x4 = rec.zero_f32x4()
    match kind {
        0 => {
            let d_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            let woz_d: f32 = linalg_shims.vec3_dot(wo_w, ns)
            let sr_d: rec.F32x4 = mat_eval_albedo_r0(mp, d_bf, textures, p, face_idx, uv, footprint, ns, lams)
            let d_wo_v: rec.Vec3f = linalg_shims.vec3_make(woz_d, 0.0 as f32, 0.0 as f32)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_KIND, 0)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_FLAGS, d_bf)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_LOCAL, d_wo_v)
            codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, sr_d)
            return 1
        }
        1 => {
            fr = linalg_shims.shading_frame(dpdu, ns)
            wo = linalg_shims.bsdf_to_local(fr, wo_w)
            wo_pdf = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
            bf = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_KIND, kind)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_FLAGS, bf)
            codec.write_frame(out + layout.PBRT_PREPARED_BSDF_FRAME, fr)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_LOCAL, wo)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_PDF, wo_pdf)
            match kind {
                1 => {
                    tr_c0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_c = maybe_reg_tr(tr_c0, reg)
                    if (bf & 1) != 0 {
                        c_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        c_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_c_bk = spectrum.rgb_poly4_eval(c_pe, lams)
                        k_c_bk = spectrum.rgb_poly4_eval(c_pk, lams)
                        eta_c = eta_c_bk
                        k_c = k_c_bk
                    } else {
                        c_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        c_htr0 = c_tr >= 0
                        if c_htr0 && (textures != 0) {
                            eta_c_tx = materials.spec_splat(1.0 as f32)
                            k_c_tx = cond_eval_tex_refl_k(mp, textures, c_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_c = eta_c_tx
                            k_c = k_c_tx
                        } else {
                            eta_c_ek = materials.conductor_optical_constant(mp, 0, lams)
                            k_c_ek = materials.conductor_optical_constant(mp, 1, lams)
                            eta_c = eta_c_ek
                            k_c = k_c_ek
                        }
                    }
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_c)
                    return 1
                }
                2 => {
                    e_eta = mat_load_eta_lam(mp, lams.x)
                    tr_e0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_e = maybe_reg_tr(tr_e0, reg)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, e_eta)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_e)
                    return 1
                }
                4 => {
                    cd_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cd_options.y)
                    cd_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cd0 = mat_load_tr0_cdiff(mp, bf, textures, p, face_idx, uv, footprint, ns)
                    tr_cd = maybe_reg_tr(tr_cd0, reg)
                    sr_cd = mat_eval_albedo_r0(mp, bf, textures, p, face_idx, uv, footprint, ns, lams)
                    alb_cd = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cd_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cd_options.x)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, sr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, alb_cd)
                    return 1
                }
                5 => {
                    cc_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    cc_th = cc_options.x
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cc_options.y)
                    cc_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cct0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_ccb0 = mat_load_roughness_layer(mp, bf, 1, textures, p, face_idx, uv, footprint, ns)
                    tr_cct = maybe_reg_tr(tr_cct0, reg)
                    tr_ccb = maybe_reg_tr(tr_ccb0, reg)
                    if (bf & 1) != 0 {
                        cc_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        cc_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_cc_b = spectrum.rgb_poly4_eval(cc_pe, lams)
                        k_cc_b = spectrum.rgb_poly4_eval(cc_pk, lams)
                        eta_cc = eta_cc_b
                        k_cc = k_cc_b
                    } else {
                        cc_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        cc_htr0 = cc_tr >= 0
                        if cc_htr0 && (textures != 0) {
                            eta_cc_tx0 = materials.spec_splat(1.0 as f32)
                            k_cc_tx0 = cond_eval_tex_refl_k(mp, textures, cc_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_cc0 = eta_cc_tx0
                            k_cc0 = k_cc_tx0
                        } else {
                            eta_cc_ek0 = materials.conductor_optical_constant(mp, 0, lams)
                            k_cc_ek0 = materials.conductor_optical_constant(mp, 1, lams)
                            eta_cc0 = eta_cc_ek0
                            k_cc0 = k_cc_ek0
                        }
                        v_ieta = materials.spec_splat(cc_eta)
                        eta_cc_d = vec.fdiv_f32x4(eta_cc0, v_ieta)
                        k_cc_d = vec.fdiv_f32x4(k_cc0, v_ieta)
                        eta_cc = eta_cc_d
                        k_cc = k_cc_d
                    }
                    alb_cc = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cc_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cc_th)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cct)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1, tr_ccb)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC2, alb_cc)
                    return 1
                }
                7 => {
                    h_eta = mat_load_eta(mp)
                    h_v = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, h_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, h_v)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    h_is_bk_e = (bf & 1) != 0
                    if !h_is_bk_e {
                        return 1
                    }
                    hbep = mp + layout.PBRT_MATERIAL_BAKED3
                    h_poly = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                    h_sa_raw = spectrum.rgb_poly4_eval(h_poly, lams)
                    h_is_refl_b = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
                    if h_is_refl_b != 0 {
                        h_ev = codec.read_f32x4(hbep)
                        h_sa_c = materials.hair_sigma_a_from_reflectance_fast(h_sa_raw, h_ev.w)
                        h_sa = h_sa_c
                    } else {
                        h_sa = h_sa_raw
                    }
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, h_sa)
                    return 1
                }
                _ => {
                    return 0
                }
            }
        }
        2 => {
            fr = linalg_shims.shading_frame(dpdu, ns)
            wo = linalg_shims.bsdf_to_local(fr, wo_w)
            wo_pdf = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
            bf = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_KIND, kind)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_FLAGS, bf)
            codec.write_frame(out + layout.PBRT_PREPARED_BSDF_FRAME, fr)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_LOCAL, wo)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_PDF, wo_pdf)
            match kind {
                1 => {
                    tr_c0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_c = maybe_reg_tr(tr_c0, reg)
                    if (bf & 1) != 0 {
                        c_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        c_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_c_bk = spectrum.rgb_poly4_eval(c_pe, lams)
                        k_c_bk = spectrum.rgb_poly4_eval(c_pk, lams)
                        eta_c = eta_c_bk
                        k_c = k_c_bk
                    } else {
                        c_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        c_htr0 = c_tr >= 0
                        if c_htr0 && (textures != 0) {
                            eta_c_tx = materials.spec_splat(1.0 as f32)
                            k_c_tx = cond_eval_tex_refl_k(mp, textures, c_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_c = eta_c_tx
                            k_c = k_c_tx
                        } else {
                            eta_c_ek = materials.conductor_optical_constant(mp, 0, lams)
                            k_c_ek = materials.conductor_optical_constant(mp, 1, lams)
                            eta_c = eta_c_ek
                            k_c = k_c_ek
                        }
                    }
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_c)
                    return 1
                }
                2 => {
                    e_eta = mat_load_eta_lam(mp, lams.x)
                    tr_e0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_e = maybe_reg_tr(tr_e0, reg)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, e_eta)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_e)
                    return 1
                }
                4 => {
                    cd_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cd_options.y)
                    cd_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cd0 = mat_load_tr0_cdiff(mp, bf, textures, p, face_idx, uv, footprint, ns)
                    tr_cd = maybe_reg_tr(tr_cd0, reg)
                    sr_cd = mat_eval_albedo_r0(mp, bf, textures, p, face_idx, uv, footprint, ns, lams)
                    alb_cd = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cd_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cd_options.x)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, sr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, alb_cd)
                    return 1
                }
                5 => {
                    cc_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    cc_th = cc_options.x
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cc_options.y)
                    cc_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cct0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_ccb0 = mat_load_roughness_layer(mp, bf, 1, textures, p, face_idx, uv, footprint, ns)
                    tr_cct = maybe_reg_tr(tr_cct0, reg)
                    tr_ccb = maybe_reg_tr(tr_ccb0, reg)
                    if (bf & 1) != 0 {
                        cc_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        cc_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_cc_b = spectrum.rgb_poly4_eval(cc_pe, lams)
                        k_cc_b = spectrum.rgb_poly4_eval(cc_pk, lams)
                        eta_cc = eta_cc_b
                        k_cc = k_cc_b
                    } else {
                        cc_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        cc_htr0 = cc_tr >= 0
                        if cc_htr0 && (textures != 0) {
                            eta_cc_tx0 = materials.spec_splat(1.0 as f32)
                            k_cc_tx0 = cond_eval_tex_refl_k(mp, textures, cc_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_cc0 = eta_cc_tx0
                            k_cc0 = k_cc_tx0
                        } else {
                            eta_cc_ek0 = materials.conductor_optical_constant(mp, 0, lams)
                            k_cc_ek0 = materials.conductor_optical_constant(mp, 1, lams)
                            eta_cc0 = eta_cc_ek0
                            k_cc0 = k_cc_ek0
                        }
                        v_ieta = materials.spec_splat(cc_eta)
                        eta_cc_d = vec.fdiv_f32x4(eta_cc0, v_ieta)
                        k_cc_d = vec.fdiv_f32x4(k_cc0, v_ieta)
                        eta_cc = eta_cc_d
                        k_cc = k_cc_d
                    }
                    alb_cc = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cc_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cc_th)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cct)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1, tr_ccb)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC2, alb_cc)
                    return 1
                }
                7 => {
                    h_eta = mat_load_eta(mp)
                    h_v = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, h_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, h_v)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    h_is_bk_e = (bf & 1) != 0
                    if !h_is_bk_e {
                        return 1
                    }
                    hbep = mp + layout.PBRT_MATERIAL_BAKED3
                    h_poly = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                    h_sa_raw = spectrum.rgb_poly4_eval(h_poly, lams)
                    h_is_refl_b = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
                    if h_is_refl_b != 0 {
                        h_ev = codec.read_f32x4(hbep)
                        h_sa_c = materials.hair_sigma_a_from_reflectance_fast(h_sa_raw, h_ev.w)
                        h_sa = h_sa_c
                    } else {
                        h_sa = h_sa_raw
                    }
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, h_sa)
                    return 1
                }
                _ => {
                    return 0
                }
            }
        }
        4 => {
            fr = linalg_shims.shading_frame(dpdu, ns)
            wo = linalg_shims.bsdf_to_local(fr, wo_w)
            wo_pdf = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
            bf = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_KIND, kind)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_FLAGS, bf)
            codec.write_frame(out + layout.PBRT_PREPARED_BSDF_FRAME, fr)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_LOCAL, wo)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_PDF, wo_pdf)
            match kind {
                1 => {
                    tr_c0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_c = maybe_reg_tr(tr_c0, reg)
                    if (bf & 1) != 0 {
                        c_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        c_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_c_bk = spectrum.rgb_poly4_eval(c_pe, lams)
                        k_c_bk = spectrum.rgb_poly4_eval(c_pk, lams)
                        eta_c = eta_c_bk
                        k_c = k_c_bk
                    } else {
                        c_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        c_htr0 = c_tr >= 0
                        if c_htr0 && (textures != 0) {
                            eta_c_tx = materials.spec_splat(1.0 as f32)
                            k_c_tx = cond_eval_tex_refl_k(mp, textures, c_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_c = eta_c_tx
                            k_c = k_c_tx
                        } else {
                            eta_c_ek = materials.conductor_optical_constant(mp, 0, lams)
                            k_c_ek = materials.conductor_optical_constant(mp, 1, lams)
                            eta_c = eta_c_ek
                            k_c = k_c_ek
                        }
                    }
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_c)
                    return 1
                }
                2 => {
                    e_eta = mat_load_eta_lam(mp, lams.x)
                    tr_e0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_e = maybe_reg_tr(tr_e0, reg)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, e_eta)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_e)
                    return 1
                }
                4 => {
                    cd_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cd_options.y)
                    cd_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cd0 = mat_load_tr0_cdiff(mp, bf, textures, p, face_idx, uv, footprint, ns)
                    tr_cd = maybe_reg_tr(tr_cd0, reg)
                    sr_cd = mat_eval_albedo_r0(mp, bf, textures, p, face_idx, uv, footprint, ns, lams)
                    alb_cd = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cd_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cd_options.x)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, sr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, alb_cd)
                    return 1
                }
                5 => {
                    cc_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    cc_th = cc_options.x
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cc_options.y)
                    cc_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cct0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_ccb0 = mat_load_roughness_layer(mp, bf, 1, textures, p, face_idx, uv, footprint, ns)
                    tr_cct = maybe_reg_tr(tr_cct0, reg)
                    tr_ccb = maybe_reg_tr(tr_ccb0, reg)
                    if (bf & 1) != 0 {
                        cc_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        cc_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_cc_b = spectrum.rgb_poly4_eval(cc_pe, lams)
                        k_cc_b = spectrum.rgb_poly4_eval(cc_pk, lams)
                        eta_cc = eta_cc_b
                        k_cc = k_cc_b
                    } else {
                        cc_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        cc_htr0 = cc_tr >= 0
                        if cc_htr0 && (textures != 0) {
                            eta_cc_tx0 = materials.spec_splat(1.0 as f32)
                            k_cc_tx0 = cond_eval_tex_refl_k(mp, textures, cc_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_cc0 = eta_cc_tx0
                            k_cc0 = k_cc_tx0
                        } else {
                            eta_cc_ek0 = materials.conductor_optical_constant(mp, 0, lams)
                            k_cc_ek0 = materials.conductor_optical_constant(mp, 1, lams)
                            eta_cc0 = eta_cc_ek0
                            k_cc0 = k_cc_ek0
                        }
                        v_ieta = materials.spec_splat(cc_eta)
                        eta_cc_d = vec.fdiv_f32x4(eta_cc0, v_ieta)
                        k_cc_d = vec.fdiv_f32x4(k_cc0, v_ieta)
                        eta_cc = eta_cc_d
                        k_cc = k_cc_d
                    }
                    alb_cc = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cc_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cc_th)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cct)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1, tr_ccb)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC2, alb_cc)
                    return 1
                }
                7 => {
                    h_eta = mat_load_eta(mp)
                    h_v = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, h_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, h_v)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    h_is_bk_e = (bf & 1) != 0
                    if !h_is_bk_e {
                        return 1
                    }
                    hbep = mp + layout.PBRT_MATERIAL_BAKED3
                    h_poly = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                    h_sa_raw = spectrum.rgb_poly4_eval(h_poly, lams)
                    h_is_refl_b = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
                    if h_is_refl_b != 0 {
                        h_ev = codec.read_f32x4(hbep)
                        h_sa_c = materials.hair_sigma_a_from_reflectance_fast(h_sa_raw, h_ev.w)
                        h_sa = h_sa_c
                    } else {
                        h_sa = h_sa_raw
                    }
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, h_sa)
                    return 1
                }
                _ => {
                    return 0
                }
            }
        }
        5 => {
            fr = linalg_shims.shading_frame(dpdu, ns)
            wo = linalg_shims.bsdf_to_local(fr, wo_w)
            wo_pdf = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
            bf = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_KIND, kind)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_FLAGS, bf)
            codec.write_frame(out + layout.PBRT_PREPARED_BSDF_FRAME, fr)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_LOCAL, wo)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_PDF, wo_pdf)
            match kind {
                1 => {
                    tr_c0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_c = maybe_reg_tr(tr_c0, reg)
                    if (bf & 1) != 0 {
                        c_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        c_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_c_bk = spectrum.rgb_poly4_eval(c_pe, lams)
                        k_c_bk = spectrum.rgb_poly4_eval(c_pk, lams)
                        eta_c = eta_c_bk
                        k_c = k_c_bk
                    } else {
                        c_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        c_htr0 = c_tr >= 0
                        if c_htr0 && (textures != 0) {
                            eta_c_tx = materials.spec_splat(1.0 as f32)
                            k_c_tx = cond_eval_tex_refl_k(mp, textures, c_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_c = eta_c_tx
                            k_c = k_c_tx
                        } else {
                            eta_c_ek = materials.conductor_optical_constant(mp, 0, lams)
                            k_c_ek = materials.conductor_optical_constant(mp, 1, lams)
                            eta_c = eta_c_ek
                            k_c = k_c_ek
                        }
                    }
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_c)
                    return 1
                }
                2 => {
                    e_eta = mat_load_eta_lam(mp, lams.x)
                    tr_e0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_e = maybe_reg_tr(tr_e0, reg)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, e_eta)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_e)
                    return 1
                }
                4 => {
                    cd_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cd_options.y)
                    cd_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cd0 = mat_load_tr0_cdiff(mp, bf, textures, p, face_idx, uv, footprint, ns)
                    tr_cd = maybe_reg_tr(tr_cd0, reg)
                    sr_cd = mat_eval_albedo_r0(mp, bf, textures, p, face_idx, uv, footprint, ns, lams)
                    alb_cd = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cd_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cd_options.x)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, sr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, alb_cd)
                    return 1
                }
                5 => {
                    cc_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    cc_th = cc_options.x
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cc_options.y)
                    cc_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cct0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_ccb0 = mat_load_roughness_layer(mp, bf, 1, textures, p, face_idx, uv, footprint, ns)
                    tr_cct = maybe_reg_tr(tr_cct0, reg)
                    tr_ccb = maybe_reg_tr(tr_ccb0, reg)
                    if (bf & 1) != 0 {
                        cc_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        cc_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_cc_b = spectrum.rgb_poly4_eval(cc_pe, lams)
                        k_cc_b = spectrum.rgb_poly4_eval(cc_pk, lams)
                        eta_cc = eta_cc_b
                        k_cc = k_cc_b
                    } else {
                        cc_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        cc_htr0 = cc_tr >= 0
                        if cc_htr0 && (textures != 0) {
                            eta_cc_tx0 = materials.spec_splat(1.0 as f32)
                            k_cc_tx0 = cond_eval_tex_refl_k(mp, textures, cc_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_cc0 = eta_cc_tx0
                            k_cc0 = k_cc_tx0
                        } else {
                            eta_cc_ek0 = materials.conductor_optical_constant(mp, 0, lams)
                            k_cc_ek0 = materials.conductor_optical_constant(mp, 1, lams)
                            eta_cc0 = eta_cc_ek0
                            k_cc0 = k_cc_ek0
                        }
                        v_ieta = materials.spec_splat(cc_eta)
                        eta_cc_d = vec.fdiv_f32x4(eta_cc0, v_ieta)
                        k_cc_d = vec.fdiv_f32x4(k_cc0, v_ieta)
                        eta_cc = eta_cc_d
                        k_cc = k_cc_d
                    }
                    alb_cc = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cc_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cc_th)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cct)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1, tr_ccb)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC2, alb_cc)
                    return 1
                }
                7 => {
                    h_eta = mat_load_eta(mp)
                    h_v = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, h_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, h_v)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    h_is_bk_e = (bf & 1) != 0
                    if !h_is_bk_e {
                        return 1
                    }
                    hbep = mp + layout.PBRT_MATERIAL_BAKED3
                    h_poly = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                    h_sa_raw = spectrum.rgb_poly4_eval(h_poly, lams)
                    h_is_refl_b = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
                    if h_is_refl_b != 0 {
                        h_ev = codec.read_f32x4(hbep)
                        h_sa_c = materials.hair_sigma_a_from_reflectance_fast(h_sa_raw, h_ev.w)
                        h_sa = h_sa_c
                    } else {
                        h_sa = h_sa_raw
                    }
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, h_sa)
                    return 1
                }
                _ => {
                    return 0
                }
            }
        }
        7 => {
            fr = linalg_shims.shading_frame(dpdu, ns)
            wo = linalg_shims.bsdf_to_local(fr, wo_w)
            wo_pdf = linalg_shims.bsdf_to_local_pdf_wo(fr, wo_w)
            bf = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_KIND, kind)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_FLAGS, bf)
            codec.write_frame(out + layout.PBRT_PREPARED_BSDF_FRAME, fr)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_LOCAL, wo)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_PDF, wo_pdf)
            match kind {
                1 => {
                    tr_c0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_c = maybe_reg_tr(tr_c0, reg)
                    if (bf & 1) != 0 {
                        c_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        c_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_c_bk = spectrum.rgb_poly4_eval(c_pe, lams)
                        k_c_bk = spectrum.rgb_poly4_eval(c_pk, lams)
                        eta_c = eta_c_bk
                        k_c = k_c_bk
                    } else {
                        c_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        c_htr0 = c_tr >= 0
                        if c_htr0 && (textures != 0) {
                            eta_c_tx = materials.spec_splat(1.0 as f32)
                            k_c_tx = cond_eval_tex_refl_k(mp, textures, c_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_c = eta_c_tx
                            k_c = k_c_tx
                        } else {
                            eta_c_ek = materials.conductor_optical_constant(mp, 0, lams)
                            k_c_ek = materials.conductor_optical_constant(mp, 1, lams)
                            eta_c = eta_c_ek
                            k_c = k_c_ek
                        }
                    }
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_c)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_c)
                    return 1
                }
                2 => {
                    e_eta = mat_load_eta_lam(mp, lams.x)
                    tr_e0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_e = maybe_reg_tr(tr_e0, reg)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, e_eta)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_e)
                    return 1
                }
                4 => {
                    cd_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cd_options.y)
                    cd_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cd0 = mat_load_tr0_cdiff(mp, bf, textures, p, face_idx, uv, footprint, ns)
                    tr_cd = maybe_reg_tr(tr_cd0, reg)
                    sr_cd = mat_eval_albedo_r0(mp, bf, textures, p, face_idx, uv, footprint, ns, lams)
                    alb_cd = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cd_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cd_options.x)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, sr_cd)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, alb_cd)
                    return 1
                }
                5 => {
                    cc_options = materials.coating_parameters(mp, textures, p, face_idx, uv, footprint, ns)
                    cc_th = cc_options.x
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_COATING_G, cc_options.y)
                    cc_eta = mat_load_eta_lam(mp, lams.x)
                    tr_cct0 = mat_load_roughness_layer(mp, bf, 0, textures, p, face_idx, uv, footprint, ns)
                    tr_ccb0 = mat_load_roughness_layer(mp, bf, 1, textures, p, face_idx, uv, footprint, ns)
                    tr_cct = maybe_reg_tr(tr_cct0, reg)
                    tr_ccb = maybe_reg_tr(tr_ccb0, reg)
                    if (bf & 1) != 0 {
                        cc_pe = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                        cc_pk = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED1)
                        eta_cc_b = spectrum.rgb_poly4_eval(cc_pe, lams)
                        k_cc_b = spectrum.rgb_poly4_eval(cc_pk, lams)
                        eta_cc = eta_cc_b
                        k_cc = k_cc_b
                    } else {
                        cc_tr = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                        cc_htr0 = cc_tr >= 0
                        if cc_htr0 && (textures != 0) {
                            eta_cc_tx0 = materials.spec_splat(1.0 as f32)
                            k_cc_tx0 = cond_eval_tex_refl_k(mp, textures, cc_tr, p, face_idx, uv, footprint, ns, lams)
                            eta_cc0 = eta_cc_tx0
                            k_cc0 = k_cc_tx0
                        } else {
                            eta_cc_ek0 = materials.conductor_optical_constant(mp, 0, lams)
                            k_cc_ek0 = materials.conductor_optical_constant(mp, 1, lams)
                            eta_cc0 = eta_cc_ek0
                            k_cc0 = k_cc_ek0
                        }
                        v_ieta = materials.spec_splat(cc_eta)
                        eta_cc_d = vec.fdiv_f32x4(eta_cc0, v_ieta)
                        k_cc_d = vec.fdiv_f32x4(k_cc0, v_ieta)
                        eta_cc = eta_cc_d
                        k_cc = k_cc_d
                    }
                    alb_cc = materials.mat_eval_albedo_r2(mp, bf, lams)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, cc_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, cc_th)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0, tr_cct)
                    codec.write_trowbridge_reitz(out + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1, tr_ccb)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, eta_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, k_cc)
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC2, alb_cc)
                    return 1
                }
                7 => {
                    h_eta = mat_load_eta(mp)
                    h_v = materials.clamp_nan_b(-1.0 as f32 + (2.0 as f32 * uv.y), -1.0 as f32, 1.0 as f32)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, h_eta)
                    mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, h_v)
                    mem.store_usize(out + layout.PBRT_PREPARED_BSDF_MATERIAL, mp)
                    h_is_bk_e = (bf & 1) != 0
                    if !h_is_bk_e {
                        return 1
                    }
                    hbep = mp + layout.PBRT_MATERIAL_BAKED3
                    h_poly = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED0)
                    h_sa_raw = spectrum.rgb_poly4_eval(h_poly, lams)
                    h_is_refl_b = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE2)
                    if h_is_refl_b != 0 {
                        h_ev = codec.read_f32x4(hbep)
                        h_sa_c = materials.hair_sigma_a_from_reflectance_fast(h_sa_raw, h_ev.w)
                        h_sa = h_sa_c
                    } else {
                        h_sa = h_sa_raw
                    }
                    codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, h_sa)
                    return 1
                }
                _ => {
                    return 0
                }
            }
        }
        3 => {
            let dt_bf: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
            let woz_dt: f32 = linalg_shims.vec3_dot(wo_w, ns)
            var dt_pr_f: f32 = 0.0
            var dt_pt_f: f32 = 0.0
            var dt_tot_f: f32 = 0.0
            var sr_dt_f: rec.F32x4 = rec.zero_f32x4()
            var st_dt_f: rec.F32x4 = rec.zero_f32x4()
            if (dt_bf & 8) != 0 {
                let dt_ev: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED3)
                let dt_pr_b: f32 = dt_ev.x
                let dt_pt_b: f32 = dt_ev.y
                let dt_tot_b: f32 = dt_ev.z
                let sr_dt_b: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED0, dt_bf, lams)
                let st_dt_b: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED1, dt_bf, lams)
                dt_pr_f = dt_pr_b
                dt_pt_f = dt_pt_b
                dt_tot_f = dt_tot_b
                sr_dt_f = sr_dt_b
                st_dt_f = st_dt_b
            } else {
                let dt_tr: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE0)
                let dt_tt: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE1)
                let dt_rgbr: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB0)
                let dt_rgbt: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB1)
                let cr_dt: rec.Vec3f = materials.eval_texture_rgb_full_2(textures, dt_tr, dt_rgbr, p, face_idx, uv, footprint, ns)
                let ct_dt: rec.Vec3f = materials.eval_texture_rgb_full_2(textures, dt_tt, dt_rgbt, p, face_idx, uv, footprint, ns)
                let r0: f32 = materials.clamp_nan_b(cr_dt.x, 0.0 as f32, 1.0 as f32)
                let r1: f32 = materials.clamp_nan_b(cr_dt.y, 0.0 as f32, 1.0 as f32)
                let r2: f32 = materials.clamp_nan_b(cr_dt.z, 0.0 as f32, 1.0 as f32)
                let t0: f32 = materials.clamp_nan_b(ct_dt.x, 0.0 as f32, 1.0 as f32)
                let t1: f32 = materials.clamp_nan_b(ct_dt.y, 0.0 as f32, 1.0 as f32)
                let t2: f32 = materials.clamp_nan_b(ct_dt.z, 0.0 as f32, 1.0 as f32)
                let sr_sum: f32 = (r0 + r1) + r2
                let st_sum: f32 = (t0 + t1) + t2
                let dt_tot_d: f32 = sr_sum + st_sum
                let dt_tok: bool = dt_tot_d > 0.0 as f32
                let dt_pr_d0: f32 = sr_sum / dt_tot_d
                let dt_pt_d0: f32 = st_sum / dt_tot_d
                let dt_pr_d: f32 = if dt_tok { dt_pr_d0 } else { 0.0 as f32 }
                let dt_pt_d: f32 = if dt_tok { dt_pt_d0 } else { 0.0 as f32 }
                var sr_dt_d: rec.F32x4 = rec.zero_f32x4()
                if (dt_bf & 1) != 0 {
                    let sr_dt_rb: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED0, dt_bf, lams)
                    sr_dt_d = sr_dt_rb
                } else {
                    let dt_th_r: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
                    let sr_dt_d0_space: usize = materials.material_rgb_space(mp, textures, dt_tr, 0)
                    let sr_dt_d0: rec.F32x4 = texture_albedo.texture_albedo(textures, dt_tr, sr_dt_d0_space, dt_rgbr, p, ns, uv, footprint, face_idx, lams)
                    let sr_dt_rd: rec.F32x4 = materials.dtrans_apply_scale(sr_dt_d0, mp, dt_th_r)
                    sr_dt_d = sr_dt_rd
                }
                if (dt_bf & 2) != 0 {
                    let st_dt_tb: rec.F32x4 = materials.dtrans_eval_baked_poly4(mp + layout.PBRT_MATERIAL_BAKED1, dt_bf, lams)
                    dt_pr_f = dt_pr_d
                    dt_pt_f = dt_pt_d
                    dt_tot_f = dt_tot_d
                    sr_dt_f = sr_dt_d
                    st_dt_f = st_dt_tb
                } else {
                    let dt_th_t: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
                    let st_dt_d0_space: usize = materials.material_rgb_space(mp, textures, dt_tt, 1)
                    let st_dt_d0: rec.F32x4 = texture_albedo.texture_albedo(textures, dt_tt, st_dt_d0_space, dt_rgbt, p, ns, uv, footprint, face_idx, lams)
                    let st_dt_td: rec.F32x4 = materials.dtrans_apply_scale(st_dt_d0, mp, dt_th_t)
                    dt_pr_f = dt_pr_d
                    dt_pt_f = dt_pt_d
                    dt_tot_f = dt_tot_d
                    sr_dt_f = sr_dt_d
                    st_dt_f = st_dt_td
                }
            }
            let dt_wo_v: rec.Vec3f = linalg_shims.vec3_make(woz_dt, dt_tot_f, 0.0 as f32)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_KIND, 3)
            mem.store_i32(out + layout.PBRT_PREPARED_BSDF_FLAGS, dt_bf)
            mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F0, dt_pr_f)
            mem.store_f32(out + layout.PBRT_PREPARED_BSDF_F1, dt_pt_f)
            codec.write_vec3f(out + layout.PBRT_PREPARED_BSDF_WO_LOCAL, dt_wo_v)
            codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC0, sr_dt_f)
            codec.write_f32x4(out + layout.PBRT_PREPARED_BSDF_SPEC1, st_dt_f)
            return 1
        }
        _ => {
            return 0
        }
    }
}

// Path uses SurfaceInteraction::wo for direct lighting, then -ray.d for
// sampling and its proportional PDF. Keep the prepared material and frame,
// but do not carry the rounded incident direction across that boundary.
pub fn bsdf_prepared_set_wo(prep: usize, ns: rec.Vec3f, wo_w: rec.Vec3f) {
    let kind: i32 = mem.load_i32(prep)
    let out: usize = prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL
    if kind == 0 || kind == 3 {
        let z: f32 = linalg_shims.vec3_dot(wo_w, ns)
        mem.store_f32(out, z)
        return
    }
    let frame: rec.Frame = codec.read_frame(prep + layout.PBRT_PREPARED_BSDF_FRAME)
    let wo: rec.Vec3f = linalg_shims.bsdf_to_local(frame, wo_w)
    let wop: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wo(frame, wo_w)
    codec.write_vec3f(out, wo)
    codec.write_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_PDF, wop)
}

pub fn bsdf_prepared_f_and_pdf(prep: usize, ns: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4, mode: i32, out_pdf: usize) -> rec.F32x4 {
    let kind: i32 = mem.load_i32(prep)
    let want_pdf: bool = out_pdf != 0
    match kind {
        0 => {
            let woz_d: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            let wiz_d: f32 = linalg_shims.vec3_dot(wi_w, ns)
            if (woz_d * wiz_d) > 0.0 as f32 {
                let sr_d: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                let ipi_d: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
                let fd: rec.F32x4 = vec.fmul_f32x4(sr_d, ipi_d)
                if !want_pdf {
                    return fd
                }
                let aci_d: f32 = ffi.fabs_f32(wiz_d)
                let pd_d: f32 = sampling.cosine_hemisphere_pdf(aci_d)
                mem.store_f32(out_pdf, pd_d)
                return fd
            }
        }
        3 => {
            let dt_wo_v: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            let tot_dt: f32 = dt_wo_v.y
            let wiz_dt: f32 = linalg_shims.vec3_dot(wi_w, ns)
            let sh_dt: bool = (dt_wo_v.x * wiz_dt) > 0.0 as f32
            let dt_sp_p: usize = if sh_dt { prep + layout.PBRT_PREPARED_BSDF_SPEC0 } else { prep + layout.PBRT_PREPARED_BSDF_SPEC1 }
            let dt_sp: rec.F32x4 = codec.read_f32x4(dt_sp_p)
            let ipi_dt: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
            let fdt: rec.F32x4 = vec.fmul_f32x4(dt_sp, ipi_dt)
            if !want_pdf {
                return fdt
            }
            let dt_pr: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
            let dt_pt: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
            let dt_tok: bool = tot_dt > 0.0 as f32
            let dt_wt: f32 = if sh_dt { dt_pr } else { dt_pt }
            let dt_aci: f32 = ffi.fabs_f32(wiz_dt)
            let dt_cp: f32 = sampling.cosine_hemisphere_pdf(dt_aci)
            let dt_pf: f32 = if dt_tok { dt_wt * dt_cp } else { 0.0 as f32 }
            mem.store_f32(out_pdf, dt_pf)
            return fdt
        }
        _ => {
            let fr: rec.Frame = codec.read_frame(prep + layout.PBRT_PREPARED_BSDF_FRAME)
            let wo: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            let wi: rec.Vec3f = linalg_shims.bsdf_to_local_f_wi(fr, wi_w)
            match kind {
                1 => {
                    let tr_c: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let eta_c: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                    let k_c: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                    if want_pdf {
                        let fc_fp: rec.F32x4 = materials.conductor_f_and_pdf(wo, wi, tr_c, eta_c, k_c, out_pdf)
                        return fc_fp
                    }
                    let fc: rec.F32x4 = materials.conductor_f(wo, wi, tr_c, eta_c, k_c)
                    return fc
                }
                2 => {
                    let e_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let tr_e: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    if want_pdf {
                        let fe_fp: rec.F32x4 = materials.dielectric_f_and_pdf_mode(wo, wi, tr_e, e_eta, mode, 3, out_pdf)
                        return fe_fp
                    }
                    let fe: rec.F32x4 = materials.dielectric_f_mode(wo, wi, tr_e, e_eta, mode)
                    return fe
                }
                4 => {
                    let cd_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let cd_th: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
                    let tr_cd: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let sr_cd: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                    let alb_cd: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                    let cd_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let cd_g: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_COATING_G)
                    let cd_wo_pdf: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_PDF)
                    let cd_wi_pdf: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
                    let fcd: rec.F32x4 = materials.coated_f_and_pdf(wo, wi, cd_wo_pdf, cd_wi_pdf, tr_cd, cd_eta, 0, sr_cd, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rec.zero_trowbridge_reitz(), cd_th, alb_cd, cd_mp, cd_g, mode, out_pdf)
                    return fcd
                }
                5 => {
                    let cc_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let cc_th: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
                    let tr_cct: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let tr_ccb: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1)
                    let eta_cc: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                    let k_cc: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                    let alb_cc: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC2)
                    let cc_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let cc_g: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_COATING_G)
                    let cc_wo_pdf: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_PDF)
                    let cc_wi_pdf: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
                    let fcc: rec.F32x4 = materials.coated_f_and_pdf(wo, wi, cc_wo_pdf, cc_wi_pdf, tr_cct, cc_eta, 1, eta_cc, k_cc, tr_ccb, cc_th, alb_cc, cc_mp, cc_g, mode, out_pdf)
                    return fcc
                }
                7 => {
                    let h_bf: i32 = mem.load_i32(prep + layout.PBRT_PREPARED_BSDF_FLAGS)
                    let h_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let h_v: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
                    let h_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let h_is_bk_e: bool = (h_bf & 1) != 0
                    if h_is_bk_e {
                        let h_sa: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                        let fh_bk: rec.F32x4 = hair_eval_core(h_mp, h_bf, wo, wi, h_v, h_eta, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, lams, true, h_sa, 1, out_pdf)
                        return fh_bk
                    }
                    let h_rgb0: rec.Vec3f = codec.read_vec3f(h_mp + layout.PBRT_MATERIAL_RGB0)
                    let h_ru: f32 = mem.load_f32(h_mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
                    let h_rv: f32 = mem.load_f32(h_mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
                    let fh: rec.F32x4 = hair_eval_core(h_mp, h_bf, wo, wi, h_v, h_eta, h_rgb0.x, h_rgb0.y, h_rgb0.z, h_ru, h_rv, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 1, out_pdf)
                    return fh
                }
                _ => {
                }
            }
        }
    }
    if !want_pdf {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    mem.store_f32(out_pdf, 0.0 as f32)
    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
}

pub fn bsdf_prepared_pdf(prep: usize, ns: rec.Vec3f, wi_w: rec.Vec3f, lams: rec.F32x4) -> f32 {
    let hp_out: usize = mem.stack(4, 4)
    let kind: i32 = mem.load_i32(prep)
    match kind {
        0 => {
            let woz_d: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            let wiz_d: f32 = linalg_shims.vec3_dot(wi_w, ns)
            let sh_d: bool = (woz_d * wiz_d) > 0.0 as f32
            let aci_d: f32 = ffi.fabs_f32(wiz_d)
            let pd_d: f32 = sampling.cosine_hemisphere_pdf(aci_d)
            let rd_d: f32 = if sh_d { pd_d } else { 0.0 as f32 }
            return rd_d
        }
        3 => {
            let dt_wo_v: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            let woz_dt: f32 = dt_wo_v.x
            if !(dt_wo_v.y > 0.0 as f32) {
                return 0.0 as f32
            }
            let pr_dt: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
            let pt_dt: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
            let wiz_dt: f32 = linalg_shims.vec3_dot(wi_w, ns)
            let wt_dt: f32 = if (woz_dt * wiz_dt) > 0.0 as f32 { pr_dt } else { pt_dt }
            let aci_dt: f32 = ffi.fabs_f32(wiz_dt)
            let cp_dt: f32 = sampling.cosine_hemisphere_pdf(aci_dt)
            return wt_dt * cp_dt
        }
        _ => {
            let fr: rec.Frame = codec.read_frame(prep + layout.PBRT_PREPARED_BSDF_FRAME)
            let wo: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_PDF)
            let wi: rec.Vec3f = linalg_shims.bsdf_to_local_pdf_wi(fr, wi_w)
            match kind {
                1 => {
                    let tr_c: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let pc: f32 = materials.conductor_pdf(wo, wi, tr_c)
                    return pc
                }
                2 => {
                    let e_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let tr_e: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let pe: f32 = materials.dielectric_pdf(wo, wi, tr_e, e_eta)
                    return pe
                }
                4 => {
                    let cd_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let tr_cd: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let cd_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let pcd: f32 = materials.coated_pdf(wo, wi, tr_cd, cd_eta, 0, rec.zero_trowbridge_reitz(), cd_mp)
                    return pcd
                }
                5 => {
                    let cc_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let tr_cct: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let tr_ccb: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1)
                    let cc_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let pcc: f32 = materials.coated_pdf(wo, wi, tr_cct, cc_eta, 1, tr_ccb, cc_mp)
                    return pcc
                }
                7 => {
                    let h_bf: i32 = mem.load_i32(prep + layout.PBRT_PREPARED_BSDF_FLAGS)
                    let h_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let h_v: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
                    let h_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let h_is_bk_e: bool = (h_bf & 1) != 0
                    if h_is_bk_e {
                        let h_sa: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                        hair_eval_core(h_mp, h_bf, wo, wi, h_v, h_eta, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, lams, true, h_sa, 0, hp_out)
                        let ph_rb: f32 = mem.load_f32(hp_out)
                        return ph_rb
                    }
                    let h_rgb0: rec.Vec3f = codec.read_vec3f(h_mp + layout.PBRT_MATERIAL_RGB0)
                    let h_ru: f32 = mem.load_f32(h_mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
                    let h_rv: f32 = mem.load_f32(h_mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
                    hair_eval_core(h_mp, h_bf, wo, wi, h_v, h_eta, h_rgb0.x, h_rgb0.y, h_rgb0.z, h_ru, h_rv, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, 0, hp_out)
                    let ph_r: f32 = mem.load_f32(hp_out)
                    return ph_r
                }
                _ => {
                    return 0.0 as f32
                }
            }
        }
    }
}

pub fn bsdf_prepared_sample(prep: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4, mode: i32) -> rec.BSDFSample {
    let kind: i32 = mem.load_i32(prep)
    match kind {
        0 => {
            let woz_d: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            let sr_d: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
            let fr_d: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
            let wi_d0: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
            let wo_neg_d: bool = woz_d < 0.0 as f32
            let dz: f32 = wi_d0.z
            let dzf: f32 = if wo_neg_d { -dz } else { dz }
            let wi_dl: rec.Vec3f = linalg_shims.vec3_make(wi_d0.x, wi_d0.y, dzf)
            let wi_dw: rec.Vec3f = linalg_shims.bsdf_from_local(fr_d, wi_dl)
            let ipi_d: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
            let f_d: rec.F32x4 = vec.fmul_f32x4(sr_d, ipi_d)
            let pdf_d: f32 = sampling.cosine_hemisphere_pdf(dz)
            let sd0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_d)
            let sd1: rec.BSDFSample = vec.with_bsdfsample_1(sd0, wi_dw)
            let sd2: rec.BSDFSample = vec.with_bsdfsample_2(sd1, pdf_d)
            let sd3: rec.BSDFSample = vec.with_bsdfsample_3(sd2, 1)
            let sd4: rec.BSDFSample = vec.with_bsdfsample_4(sd3, 1.0 as f32)
            return sd4
        }
        3 => {
            let dt_wo_v: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            let woz_dt: f32 = dt_wo_v.x
            if !(dt_wo_v.y > 0.0 as f32) {
                return rec.zero_bsdfsample()
            }
            let pr_dt: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
            let pt_dt: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
            let fr_dt: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
            let wi_dt0: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
            let dtz: f32 = wi_dt0.z
            let ndtz: f32 = -dtz
            let do_r: bool = uc < pr_dt
            let wo_neg_dt: bool = woz_dt < 0.0 as f32
            let zr: f32 = if wo_neg_dt { ndtz } else { dtz }
            let zt: f32 = if wo_neg_dt { dtz } else { ndtz }
            let z_sel: f32 = if do_r { zr } else { zt }
            let wi_dtl: rec.Vec3f = linalg_shims.vec3_make(wi_dt0.x, wi_dt0.y, z_sel)
            let wi_dtw: rec.Vec3f = linalg_shims.bsdf_from_local(fr_dt, wi_dtl)
            let dt_sp_p: usize = if do_r { prep + layout.PBRT_PREPARED_BSDF_SPEC0 } else { prep + layout.PBRT_PREPARED_BSDF_SPEC1 }
            let dt_sp: rec.F32x4 = codec.read_f32x4(dt_sp_p)
            let ipi_dt: rec.F32x4 = materials.spec_splat(0.31830987 as f32)
            let f_dt: rec.F32x4 = vec.fmul_f32x4(dt_sp, ipi_dt)
            let cp_dt: f32 = sampling.cosine_hemisphere_pdf(dtz)
            let prob_dt: f32 = if do_r { pr_dt } else { pt_dt }
            let pdf_dt: f32 = cp_dt * prob_dt
            let fl_dt: i32 = if do_r { 1 } else { 2 }
            let sdt0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_dt)
            let sdt1: rec.BSDFSample = vec.with_bsdfsample_1(sdt0, wi_dtw)
            let sdt2: rec.BSDFSample = vec.with_bsdfsample_2(sdt1, pdf_dt)
            let sdt3: rec.BSDFSample = vec.with_bsdfsample_3(sdt2, fl_dt)
            let sdt4: rec.BSDFSample = vec.with_bsdfsample_4(sdt3, 1.0 as f32)
            return sdt4
        }
        _ => {
            let fr: rec.Frame = codec.read_frame(prep + layout.PBRT_PREPARED_BSDF_FRAME)
            let wo: rec.Vec3f = codec.read_vec3f(prep + layout.PBRT_PREPARED_BSDF_WO_LOCAL)
            var bs: rec.BSDFSample = rec.zero_bsdfsample()
            match kind {
                1 => {
                    let tr_c: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let eta_c: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                    let k_c: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                    let sc_s: rec.BSDFSample = materials.conductor_sample(wo, u, tr_c, eta_c, k_c)
                    bs = sc_s
                }
                2 => {
                    let e_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let tr_e: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let se_s: rec.BSDFSample = materials.dielectric_sample_flags(wo, uc, u, tr_e, e_eta, mode, 3)
                    bs = se_s
                }
                4 => {
                    let cd_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let cd_th: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
                    let tr_cd: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let sr_cd: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                    let alb_cd: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                    let cd_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let cd_g: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_COATING_G)
                    let scd_s: rec.BSDFSample = materials.coated_sample(wo, uc, u, tr_cd, cd_eta, 0, sr_cd, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rec.zero_trowbridge_reitz(), cd_th, alb_cd, cd_mp, cd_g, mode)
                    bs = scd_s
                }
                5 => {
                    let cc_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let cc_th: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
                    let tr_cct: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0)
                    let tr_ccb: rec.TrowbridgeReitz = codec.read_trowbridge_reitz(prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION1)
                    let eta_cc: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                    let k_cc: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                    let alb_cc: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC2)
                    let cc_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let cc_g: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_COATING_G)
                    let scc_s: rec.BSDFSample = materials.coated_sample(wo, uc, u, tr_cct, cc_eta, 1, eta_cc, k_cc, tr_ccb, cc_th, alb_cc, cc_mp, cc_g, mode)
                    bs = scc_s
                }
                7 => {
                    let h_bf: i32 = mem.load_i32(prep + layout.PBRT_PREPARED_BSDF_FLAGS)
                    let h_eta: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0)
                    let h_v: f32 = mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F1)
                    let h_mp: usize = mem.load_usize(prep + layout.PBRT_PREPARED_BSDF_MATERIAL)
                    let h_is_bk_e: bool = (h_bf & 1) != 0
                    if h_is_bk_e {
                        let h_sa: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                        let sh_sb: rec.BSDFSample = hair_sample(h_mp, h_bf, wo, uc, u, h_v, h_eta, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, lams, true, h_sa)
                        bs = sh_sb
                    } else {
                        let h_rgb0: rec.Vec3f = codec.read_vec3f(h_mp + layout.PBRT_MATERIAL_RGB0)
                        let h_ru: f32 = mem.load_f32(h_mp + layout.PBRT_MATERIAL_ROUGHNESS_U)
                        let h_rv: f32 = mem.load_f32(h_mp + layout.PBRT_MATERIAL_ROUGHNESS_V)
                        let sh_sd: rec.BSDFSample = hair_sample(h_mp, h_bf, wo, uc, u, h_v, h_eta, h_rgb0.x, h_rgb0.y, h_rgb0.z, h_ru, h_rv, lams, false, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
                        bs = sh_sd
                    }
                }
                _ => {
                    return rec.zero_bsdfsample()
                }
            }
            let wi_w: rec.Vec3f = linalg_shims.bsdf_from_local(fr, bs.wi)
            let bs_w: rec.BSDFSample = vec.with_bsdfsample_1(bs, wi_w)
            return bs_w
        }
    }
}

// Diffuse reflection (1) and transmission (2) depend on the filtered
// spectra. Black channels carry no scattering flags in v4.
pub fn bsdf_refl_trans(mats: usize, mat_id: i32, textures: usize, p: rec.Vec3f, face_idx: i32, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, uvd: rec.TextureDiffs, wo: rec.Vec3f, lams: rec.F32x4) -> i32 {
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    let mp: usize = mats + mat_id as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = surface_kind(mem.load_i32(mp))
    var eta: f32 = 0.0
    if kind == 0 || kind == 3 {
        if bsdf_prepare(mats, mat_id, textures, p, face_idx, ns, dpdu, uv, uvd, wo, lams, 0, prep) == 0 {
            return 0
        }
        let r = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
        let reflection = (spectrum.spec_is_black(r) == 0) as i32
        if kind == 0 { return reflection }
        let t = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
        return reflection | (if spectrum.spec_is_black(t) == 0 { 2 } else { 0 })
    }
    match kind {
        2 => {
            eta = mat_eval_eta(mp, lams.x)
            return if eta == 1.0 as f32 { 2 } else { 3 }
        }
        8 => {
            return 3
        }
        _ => {
            return 1
        }
    }
}
