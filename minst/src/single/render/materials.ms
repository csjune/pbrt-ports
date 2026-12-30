use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use formats.image_io
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.film_camera
use render.procedural
use std.native as mem

pub fn clamp_nan_b(v: f32, lo: f32, hi: f32) -> f32 {
    let v1: f32 = if v >= lo { v } else { lo }
    let v2: f32 = if v1 <= hi { v1 } else { hi }
    return v2
}

pub fn rgb_to_albedo_spec4(rgb_in: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let cs: usize = spectrum.colorspace_srgb()
    let res: rec.F32x4 = albedo_in_space(cs, rgb_in, lams)
    return res
}

// A named texture owns its source space even when referenced by a material
// declared in another scope. A missing texture selects the material literal.
pub fn material_rgb_space(mp: usize, textures: usize, tid: i32, channel: i32) -> usize {
    let has_table: bool = textures != 0
    var slot: usize = 0
    if has_table && (tid >= 0) {
        let tp: usize = textures + tid as u32 as i64 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_RGB_SPACE
        slot = tp
    } else {
        let field_value: usize = mp + layout.PBRT_MATERIAL_RGB_SPACES + channel as usize * 8
        slot = field_value
    }
    let space: usize = spectrum.rgb_source_space(slot)
    return space
}

pub fn albedo_in_space(cs: usize, rgb_in: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let tbl: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let r: f32 = clamp_nan_b(rgb_in.x, 0.0 as f32, 1.0 as f32)
    let g: f32 = clamp_nan_b(rgb_in.y, 0.0 as f32, 1.0 as f32)
    let b: f32 = clamp_nan_b(rgb_in.z, 0.0 as f32, 1.0 as f32)
    let rgb: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
    let poly: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, rgb)
    let spec: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(poly, lams)
    return spec
}

pub fn unbounded_in_space(cs: usize, rgb_in: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let r: f32 = clamp_nan_b(rgb_in.x, 0.0 as f32, 1e30 as f32)
    let g: f32 = clamp_nan_b(rgb_in.y, 0.0 as f32, 1e30 as f32)
    let b: f32 = clamp_nan_b(rgb_in.z, 0.0 as f32, 1e30 as f32)
    let m0: f32 = if g > r { g } else { r }
    let m: f32 = if b > m0 { b } else { m0 }
    if !(m > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let sc: f32 = 2.0 as f32 * m
    let rs: f32 = r / sc
    let gs: f32 = g / sc
    let rgb_n: rec.Vec3f = linalg_shims.vec3_make(rs, gs, b / sc)
    let tbl: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let poly: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, rgb_n)
    let s0: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(poly, lams)
    let v0: rec.F32x4 = rec.F32x4 { x: sc, y: 0.0, z: 0.0, w: 0.0 }
    let vsc: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v0, rec.zero_f32x4())
    return vec.fmul_f32x4(s0, vsc)
}

pub fn rgb_to_unbounded_spec4(rgb_in: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let cs: usize = spectrum.colorspace_srgb()
    let s: rec.F32x4 = unbounded_in_space(cs, rgb_in, lams)
    return s
}

pub fn rgb_to_illuminant_spec4(rgb_in: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let cs: usize = spectrum.colorspace_srgb()
    let s: rec.F32x4 = illuminant_in_space(cs, rgb_in, lams)
    return s
}

pub fn illuminant_in_space(cs: usize, rgb_in: rec.Vec3f, lams: rec.F32x4) -> rec.F32x4 {
    let base: rec.F32x4 = unbounded_in_space(cs, rgb_in, lams)
    let il: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let vil: rec.F32x4 = spectrum.densely_sampled_eval4(il, lams)
    return vec.fmul_f32x4(base, vil)
}

pub fn eval_texture_rgb_full_2(textures: usize, tex_id: i32, fallback: rec.Vec3f, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f) -> rec.Vec3f {
    let no_tex0: bool = tex_id < 0
    if no_tex0 || (textures == 0) {
        return fallback
    }
    let tp: usize = textures + tex_id as i64 as usize * layout.PBRT_TEXTURE_SIZE
    let kind: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
    let is_img: bool = kind == 1
    if kind >= 2 {
        let pr_r: rec.Vec3f = procedural.proc_tex_eval_rgb_diff(textures, tex_id, p, ns, uv, footprint, face_idx)
        return pr_r
    }
    if !is_img {
        let cv: rec.Vec3f = codec.read_vec3f(tp + layout.PBRT_TEXTURE_VALUE)
        return cv
    }
    let mm: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_MIP_MAP)
    if mm == 0 {
        return fallback
    }
    let coords: rec.ImageCoordinates = procedural.image_coordinates(tp, p, uv, footprint)
    let c: rec.Vec3f = image.mipmap_lookup_rgb(mm, coords.u, coords.v, coords.dudx, coords.dvdx, coords.dudy, coords.dvdy)
    return c
}

pub fn eval_texture_rgb_full(textures: usize, tex_id: i32, fallback: rec.Vec3f, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f) -> rec.Vec3f {
    let r: rec.Vec3f = eval_texture_rgb_full_2(textures, tex_id, fallback, p, face_idx, uv, footprint, ns)
    return r
}

fn eval_texture_rgb(textures: usize, tex_id: i32, fallback: rec.Vec3f, uv: rec.Vec2f) -> rec.Vec3f {
    let p_def: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let n_def: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let r: rec.Vec3f = eval_texture_rgb_full_2(textures, tex_id, fallback, p_def, -1, uv, rec.zero_texture_diffs(), n_def)
    return r
}

pub fn eval_texture_float_full_2(textures: usize, tex_id: i32, fallback: f32, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f) -> f32 {
    let no_tex0: bool = tex_id < 0
    if no_tex0 || (textures == 0) {
        return fallback
    }
    let tp: usize = textures + tex_id as i64 as usize * layout.PBRT_TEXTURE_SIZE
    let kind: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
    let is_img: bool = kind == 1
    if kind >= 2 {
        let pr_r: f32 = procedural.proc_tex_eval_float_diff(textures, tex_id, p, ns, uv, footprint, face_idx)
        return pr_r
    }
    if is_img {
        let mm: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_MIP_MAP)
        if mm == 0 {
            return fallback
        }
        let coords: rec.ImageCoordinates = procedural.image_coordinates(tp, p, uv, footprint)
        let v: f32 = image.mipmap_lookup_scalar(mm, coords.u, coords.v, coords.dudx, coords.dvdx, coords.dudy, coords.dvdy)
        return v
    }
    let cv: rec.Vec3f = codec.read_vec3f(tp + layout.PBRT_TEXTURE_VALUE)
    let cr: f32 = cv.x
    let cg: f32 = cv.y
    let cb: f32 = cv.z
    let ceq0: bool = cr == cg
    let ceq: bool = ceq0 && (cg == cb)
    let cavg: f32 = if ceq { cr } else { ((cr + cg) + cb) / 3.0 as f32 }
    return cavg
}

pub fn eval_texture_float_full(textures: usize, tex_id: i32, fallback: f32, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, ns: rec.Vec3f) -> f32 {
    let r: f32 = eval_texture_float_full_2(textures, tex_id, fallback, p, face_idx, uv, rec.zero_texture_diffs(), ns)
    return r
}

// Exact pbrt-v4 NormalMap + BumpMap (materials.h:86-138 + SetShadingGeometry orientationIsAuthoritative=false)
// f17 bit-packing: bits 0..3 = bake flags, bits 4..17 = disp_tid+1, bits 18..31 = nmap_tid+1
pub fn apply_bump_map(mats: usize, n_mats: i32, textures: usize, si: usize) {
    apply_bump_map_diff(mats, n_mats, textures, si, rec.zero_texture_diffs())
}

pub fn apply_bump_map_diff(mats: usize, n_mats: i32, textures: usize, si: usize, footprint: rec.TextureDiffs) {
    let uv_diffs: rec.F32x4 = footprint.uv
    let bad0: bool = mats == 0
    let bad1: bool = textures == 0
    let bad2: bool = si == 0
    let bad3: bool = n_mats <= 0
    let b01: bool = bad0 || bad1
    if b01 || (bad2 || bad3) {
        return
    }
    let mat_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
    let m_lo: bool = mat_id < 0
    if m_lo || (mat_id >= n_mats) {
        return
    }
    let bfp: usize = (mats + mat_id as i64 as usize * layout.PBRT_MATERIAL_SIZE) + layout.PBRT_MATERIAL_BAKED_FLAGS
    let f17: i32 = mem.load_i32(bfp)
    let disp_id: i32 = ((f17 as u32 >> 4 as u32) as i32 & 16383) - 1
    let nmap_id: i32 = ((f17 as u32 >> 18 as u32) as i32 & 16383) - 1
    let has_disp: bool = disp_id >= 0
    let has_nmap: bool = nmap_id >= 0
    if !(has_disp || has_nmap) {
        return
    }
    let f4: usize = si + layout.SURFACE_INTERACTION_SHADING_NORMAL
    let f5: usize = si + layout.SURFACE_INTERACTION_SHADING_DPDU
    let f6: usize = si + layout.SURFACE_INTERACTION_SHADING_DPDV
    let p: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_P)
    let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let ns: rec.Vec3f = codec.read_vec3f(f4)
    let dpdu: rec.Vec3f = codec.read_vec3f(f5)
    let dpdv: rec.Vec3f = codec.read_vec3f(f6)
    let uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
    let face_idx: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
    let ns_l2: f32 = linalg_shims.vec3_len_sq(ns)
    let ns_ok0: bool = ns_l2 > 1e-20 as f32
    if !(ns_ok0 && (ns_l2 < mem.f32_from_bits(0x7f800000))) {
        return
    }
    var dpdus: rec.Vec3f = rec.zero_vec3f()
    var dpdvs: rec.Vec3f = rec.zero_vec3f()
    if has_nmap {
        let nm_tex: usize = textures + nmap_id as u32 as i64 as usize * layout.PBRT_TEXTURE_SIZE
        let nm_kind: i32 = mem.load_i32(nm_tex)
        var nm_rgb: rec.Vec3f = rec.zero_vec3f()
        if nm_kind == 1 {
            let nm_map: usize = mem.load_usize(nm_tex + layout.PBRT_TEXTURE_MIP_MAP)
            let nm_native: rec.Vec3f = image_io.normalmap_rgb(nm_map, uv.x, 1.0 as f32 - uv.y)
            nm_rgb = nm_native
        } else {
            let nm_fb: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 1.0 as f32)
            let nm_fallback: rec.Vec3f = eval_texture_rgb_full_2(textures, nmap_id, nm_fb, p, face_idx, uv, rec.zero_texture_diffs(), n)
            nm_rgb = nm_fallback
        }
        let tx: f32 = -1.0 as f32 + (2.0 as f32 * nm_rgb.x)
        let ty: f32 = -1.0 as f32 + (2.0 as f32 * nm_rgb.y)
        let tz: f32 = -1.0 as f32 + (2.0 as f32 * nm_rgb.z)
        let tl2_0: f32 = tx * tx
        let tl2_1: f32 = tl2_0 + (ty * ty)
        let tl2: f32 = tl2_1 + (tz * tz)
        let tl_gt: bool = tl2 > 1e-12 as f32
        if !(tl_gt && (tl2 < mem.f32_from_bits(0x7f800000))) {
            return
        }
        let tlen: f32 = ffi.sqrt_f32(tl2)
        let txn: f32 = tx / tlen
        let tyn: f32 = ty / tlen
        let ns_loc: rec.Vec3f = linalg_shims.vec3_make(txn, tyn, tz / tlen)
        let nm_fr: rec.Frame = linalg_shims.shading_frame(dpdu, ns)
        let ns_w0: rec.Vec3f = linalg_shims.frame_from_local(nm_fr, ns_loc)
        let nw_l2: f32 = linalg_shims.vec3_len_sq(ns_w0)
        let nw_gt: bool = nw_l2 > 1e-20 as f32
        if !(nw_gt && (nw_l2 < mem.f32_from_bits(0x7f800000))) {
            return
        }
        let ulen2: f32 = linalg_shims.vec3_len_sq(dpdu)
        let vlen2: f32 = linalg_shims.vec3_len_sq(dpdv)
        let u_dot_w: f32 = linalg_shims.vec3_dot(dpdu, ns_w0)
        let u_proj_w: rec.Vec3f = linalg_shims.vec3_scale(ns_w0, u_dot_w)
        let dpdu_gs: rec.Vec3f = linalg_shims.vec3_sub(dpdu, u_proj_w)
        let dpdu_unit: rec.Vec3f = linalg_shims.vec3_normalize(dpdu_gs)
        let ulen: f32 = ffi.sqrt_f32(ulen2)
        let dpdu_nm: rec.Vec3f = linalg_shims.vec3_scale(dpdu_unit, ulen)
        let vlen: f32 = ffi.sqrt_f32(vlen2)
        let dpdv_raw: rec.Vec3f = linalg_shims.vec3_cross(ns_w0, dpdu_nm)
        let dpdv_unit: rec.Vec3f = linalg_shims.vec3_normalize(dpdv_raw)
        let dpdv_nm: rec.Vec3f = linalg_shims.vec3_scale(dpdv_unit, vlen)
        dpdus = dpdu_nm
        dpdvs = dpdv_nm
    } else {
        if !has_disp {
            return
        }
        let d0: f32 = procedural.proc_tex_eval_float_diff(textures, disp_id, p, n, uv, footprint, face_idx)
        let u0: f32 = uv.x
        let v0: f32 = uv.y
        let adudx: f32 = ffi.fabs_f32(uv_diffs.x)
        let adudy: f32 = ffi.fabs_f32(uv_diffs.z)
        let du_raw: f32 = 0.5 as f32 * (adudx + adudy)
        let du_pos: bool = du_raw > 0.0 as f32
        let du: f32 = if du_pos && (du_raw < mem.f32_from_bits(0x7f800000)) { du_raw } else { 0.0005 as f32 }
        let advdx: f32 = ffi.fabs_f32(uv_diffs.y)
        let advdy: f32 = ffi.fabs_f32(uv_diffs.w)
        let dv_raw: f32 = 0.5 as f32 * (advdx + advdy)
        let dv_pos: bool = dv_raw > 0.0 as f32
        let dv: f32 = if dv_pos && (dv_raw < mem.f32_from_bits(0x7f800000)) { dv_raw } else { 0.0005 as f32 }
        let uvu0: rec.Vec2f = rec.Vec2f { x: u0 + du, y: 0.0 }
        let uvu: rec.Vec2f = vec.with_vec2f_1(uvu0, v0)
        let du_dp: rec.Vec3f = linalg_shims.vec3_scale(dpdu, du)
        let pu: rec.Vec3f = linalg_shims.vec3_add(p, du_dp)
        let du_v: f32 = procedural.proc_tex_eval_float_diff(textures, disp_id, pu, n, uvu, footprint, face_idx)
        let v_sh: f32 = v0 + dv
        let uvv0: rec.Vec2f = rec.Vec2f { x: u0, y: 0.0 }
        let uvv: rec.Vec2f = vec.with_vec2f_1(uvv0, v_sh)
        let dv_dp: rec.Vec3f = linalg_shims.vec3_scale(dpdv, dv)
        let pv: rec.Vec3f = linalg_shims.vec3_add(p, dv_dp)
        let dv_v: f32 = procedural.proc_tex_eval_float_diff(textures, disp_id, pv, n, uvv, footprint, face_idx)
        let dd_u: f32 = du_v - d0
        let dd_v: f32 = dv_v - d0
        let gu: f32 = dd_u / du
        let gv: f32 = dd_v / dv
        let ns_u: rec.Vec3f = linalg_shims.vec3_scale(ns, gu)
        let ns_v: rec.Vec3f = linalg_shims.vec3_scale(ns, gv)
        let dnu: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDU)
        let dnv: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDV)
        let hu: rec.Vec3f = linalg_shims.vec3_scale(dnu, d0)
        let hv: rec.Vec3f = linalg_shims.vec3_scale(dnv, d0)
        let pu0: rec.Vec3f = linalg_shims.vec3_add(dpdu, ns_u)
        let pv0: rec.Vec3f = linalg_shims.vec3_add(dpdv, ns_v)
        let bump_u: rec.Vec3f = linalg_shims.vec3_add(pu0, hu)
        let bump_v: rec.Vec3f = linalg_shims.vec3_add(pv0, hv)
        dpdus = bump_u
        dpdvs = bump_v
    }
    let ns_raw: rec.Vec3f = linalg_shims.vec3_cross(dpdus, dpdvs)
    let l2: f32 = linalg_shims.vec3_len_sq(ns_raw)
    let gt_eps: bool = l2 > 0.0 as f32
    if !(gt_eps && (l2 < mem.f32_from_bits(0x7f800000))) {
        return
    }
    let ns_unit: rec.Vec3f = linalg_shims.vec3_normalize(ns_raw)
    let n_l2: f32 = linalg_shims.vec3_len_sq(n)
    let ff_ref: rec.Vec3f = if n_l2 > 0.0 as f32 { n } else { ns }
    let ns_new: rec.Vec3f = linalg_shims.vec3_face_forward(ns_unit, ff_ref)
    codec.write_vec3f(f4, ns_new)
    let tangents = linalg_shims.shading_tangents(dpdus, dpdvs)
    codec.write_vec3f(f5, tangents.a)
    codec.write_vec3f(f6, tangents.b)
}

pub fn spec_splat(x: f32) -> rec.F32x4 {
    let v0: rec.F32x4 = rec.F32x4 { x, y: 0.0, z: 0.0, w: 0.0 }
    let v: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(v0, rec.zero_f32x4())
    return v
}

fn fresnel_complex_spec4(cos_i: f32, eta: rec.F32x4, k: rec.F32x4) -> rec.F32x4 {
    let r: rec.F32x4 = scattering.fresnel_complex4(cos_i, eta, k)
    return r
}

pub fn tr_is_smooth(tr: rec.TrowbridgeReitz) -> bool {
    let ax: f32 = tr.alpha_x
    let ay: f32 = tr.alpha_y
    let am: f32 = if ax > ay { ax } else { ay }
    return !(am >= 0.001 as f32)
}

// Conductor f(wo, wi) in local shading space
// Round the spectral products before dividing by the cosine term.
fn conductor_brdf(d: f32, F: rec.F32x4, g: f32, den: f32) -> rec.F32x4 {
    let df = vec.fmul_f32x4(spec_splat(d), F)
    return vec.fdiv_f32x4(vec.fmul_f32x4(df, spec_splat(g)), spec_splat(den))
}

pub fn conductor_f(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: rec.F32x4, k: rec.F32x4) -> rec.F32x4 {
    let woz: f32 = wo.z
    let wiz: f32 = wi.z
    let same_h: bool = (woz * wiz) > 0.0 as f32
    let smooth: bool = tr_is_smooth(tr)
    if !same_h {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    if smooth {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let cos_o: f32 = ffi.fabs_f32(woz)
    let cos_i: f32 = ffi.fabs_f32(wiz)
    let den: f32 = (4.0 as f32 * cos_o) * cos_i
    let den_bad: bool = !(den > 0.0 as f32)
    let sum_w: rec.Vec3f = linalg_shims.vec3_add(wo, wi)
    let sw2: f32 = linalg_shims.shading_dot(sum_w, sum_w)
    if den_bad || !(sw2 > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let wm0: rec.Vec3f = linalg_shims.shading_normalize(sum_w)
    let neg_wm: bool = wm0.z < 0.0 as f32
    let nwm: rec.Vec3f = linalg_shims.vec3_neg(wm0)
    let wm: rec.Vec3f = if neg_wm { nwm } else { wm0 }
    let d: f32 = scattering.tr_d(tr, wm)
    let g: f32 = scattering.tr_g(tr, wo, wi)
    let wo_wm: f32 = linalg_shims.shading_dot(wo, wm)
    let awo_wm: f32 = ffi.fabs_f32(wo_wm)
    let F: rec.F32x4 = fresnel_complex_spec4(awo_wm, eta, k)
    return conductor_brdf(d, F, g, den)
}

pub fn conductor_pdf(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz) -> f32 {
    let woz: f32 = wo.z
    let same_h: bool = (woz * wi.z) > 0.0 as f32
    let smooth: bool = tr_is_smooth(tr)
    if !same_h {
        return 0.0 as f32
    }
    if smooth {
        return 0.0 as f32
    }
    let sum_w: rec.Vec3f = linalg_shims.vec3_add(wo, wi)
    let sw2: f32 = linalg_shims.shading_dot(sum_w, sum_w)
    if !(sw2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let wm0: rec.Vec3f = linalg_shims.shading_normalize(sum_w)
    let neg_wm: bool = wm0.z < 0.0 as f32
    let nwm: rec.Vec3f = linalg_shims.vec3_neg(wm0)
    let wm: rec.Vec3f = if neg_wm { nwm } else { wm0 }
    let dot: f32 = linalg_shims.shading_dot(wo, wm)
    let adot: f32 = ffi.fabs_f32(dot)
    let cos_o: f32 = ffi.fabs_f32(woz)
    let den_bad0: bool = !(adot > 0.0 as f32)
    if den_bad0 || !(cos_o > 0.0 as f32) {
        return 0.0 as f32
    }
    let d: f32 = scattering.tr_d(tr, wm)
    let lo: f32 = scattering.tr_lambda(tr, wo)
    let pnum: f32 = (((1.0 as f32 / (1.0 as f32 + lo)) / cos_o) * d) * adot
    return pnum / (4.0 as f32 * adot)
}

// Fused Conductor f + pdf sharing wm, D(wm), lambda(wo), and wo.wm (zero duplicate D/lambda.)
pub fn conductor_f_and_pdf(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: rec.F32x4, k: rec.F32x4, out_pdf: usize) -> rec.F32x4 {
    let woz: f32 = wo.z
    let wiz: f32 = wi.z
    let same_h: bool = (woz * wiz) > 0.0 as f32
    let smooth: bool = tr_is_smooth(tr)
    if same_h {
        if !smooth {
            let cos_o: f32 = ffi.fabs_f32(woz)
            let cos_i: f32 = ffi.fabs_f32(wiz)
            let den: f32 = (4.0 as f32 * cos_o) * cos_i
            let den_bad: bool = !(den > 0.0 as f32)
            let sum_w: rec.Vec3f = linalg_shims.vec3_add(wo, wi)
            let sw2: f32 = linalg_shims.shading_dot(sum_w, sum_w)
            if !(den_bad || !(sw2 > 0.0 as f32)) {
                let wm0: rec.Vec3f = linalg_shims.shading_normalize(sum_w)
                let neg_wm: bool = wm0.z < 0.0 as f32
                let nwm: rec.Vec3f = linalg_shims.vec3_neg(wm0)
                let wm: rec.Vec3f = if neg_wm { nwm } else { wm0 }
                let d: f32 = scattering.tr_d(tr, wm)
                let lo: f32 = scattering.tr_lambda(tr, wo)
                let li: f32 = scattering.tr_lambda(tr, wi)
                let lo1: f32 = 1.0 as f32 + lo
                let loli1: f32 = lo1 + li
                let wo_wm: f32 = linalg_shims.shading_dot(wo, wm)
                let awo_wm: f32 = ffi.fabs_f32(wo_wm)
                let F: rec.F32x4 = fresnel_complex_spec4(awo_wm, eta, k)
                let g: f32 = 1.0 as f32 / loli1
                let res: rec.F32x4 = conductor_brdf(d, F, g, den)
                let pden_ok: bool = awo_wm > 0.0 as f32
                let pnum: f32 = (((1.0 as f32 / lo1) / cos_o) * d) * awo_wm
                let pdf: f32 = if pden_ok { pnum / (4.0 as f32 * awo_wm) } else { 0.0 as f32 }
                mem.store_f32(out_pdf, pdf)
                return res
            }
        }
    }
    mem.store_f32(out_pdf, 0.0 as f32)
    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
}

pub fn conductor_sample(wo: rec.Vec3f, u: rec.Vec2f, tr: rec.TrowbridgeReitz, eta: rec.F32x4, k: rec.F32x4) -> rec.BSDFSample {
    let woz: f32 = wo.z
    let smooth: bool = tr_is_smooth(tr)
    if smooth {
        let ac: f32 = ffi.fabs_f32(woz)
        if !(ac > 0.0 as f32) {
            return rec.zero_bsdfsample()
        }
        let nwx: f32 = -wo.x
        let wi_s: rec.Vec3f = linalg_shims.vec3_make(nwx, -wo.y, woz)
        let Fs: rec.F32x4 = fresnel_complex_spec4(ac, eta, k)
        let vc: rec.F32x4 = spec_splat(ac)
        let s0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), vec.fdiv_f32x4(Fs, vc))
        let s1: rec.BSDFSample = vec.with_bsdfsample_1(s0, wi_s)
        let s2: rec.BSDFSample = vec.with_bsdfsample_2(s1, 1.0 as f32)
        let s3: rec.BSDFSample = vec.with_bsdfsample_3(s2, 5)
        let s4: rec.BSDFSample = vec.with_bsdfsample_4(s3, 1.0 as f32)
        return s4
    }
    let wm: rec.Vec3f = scattering.tr_sample_wm(tr, wo, u)
    let wi: rec.Vec3f = scattering.reflect(wo, wm)
    let wiz: f32 = wi.z
    if !((woz * wiz) > 0.0 as f32) {
        return rec.zero_bsdfsample()
    }
    let cos_o: f32 = ffi.fabs_f32(woz)
    let cos_i: f32 = ffi.fabs_f32(wiz)
    let den: f32 = (4.0 as f32 * cos_o) * cos_i
    let wo_wm: f32 = linalg_shims.shading_dot(wo, wm)
    let awo_wm: f32 = ffi.fabs_f32(wo_wm)
    let den_bad: bool = !(den > 0.0 as f32)
    if den_bad || !(awo_wm > 0.0 as f32) {
        return rec.zero_bsdfsample()
    }
    let d: f32 = scattering.tr_d(tr, wm)
    let lo: f32 = scattering.tr_lambda(tr, wo)
    let li: f32 = scattering.tr_lambda(tr, wi)
    let lo1: f32 = 1.0 as f32 + lo
    let loli1: f32 = lo1 + li
    let F: rec.F32x4 = fresnel_complex_spec4(awo_wm, eta, k)
    let g: f32 = 1.0 as f32 / loli1
    let f: rec.F32x4 = conductor_brdf(d, F, g, den)
    let pnum: f32 = (((1.0 as f32 / lo1) / cos_o) * d) * awo_wm
    let pdf: f32 = pnum / (4.0 as f32 * awo_wm)
    let r0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f)
    let r1: rec.BSDFSample = vec.with_bsdfsample_1(r0, wi)
    let r2: rec.BSDFSample = vec.with_bsdfsample_2(r1, pdf)
    let r3: rec.BSDFSample = vec.with_bsdfsample_3(r2, 1)
    let r4: rec.BSDFSample = vec.with_bsdfsample_4(r3, 1.0 as f32)
    return r4
}

// DielectricBxDF: use the same visible-normal density and Jacobian in
// Sample_f, f, PDF and the combined evaluator. A sampled direction uses the
// original wm, since reconstructing it can lose precision near grazing angles.
// Return {scalar BSDF, pdf}; single-output callers can discard the other half.
fn dielectric_lobe(wo: rec.Vec3f, wi: rec.Vec3f, wm: rec.Vec3f, tr: rec.TrowbridgeReitz, ep: f32, R: f32, mode: i32, rt_flags: i32, reflect: bool, sampled: bool, do: f32) -> rec.F32F32Result {
    let woz: f32 = wo.z
    let wiz: f32 = wi.z
    let di: f32 = linalg_shims.shading_dot(wi, wm)
    let side_o: f32 = do * woz
    let side_i: f32 = di * wiz
    let bad_o: bool = !(side_o >= 0.0 as f32)
    if bad_o || !(side_i >= 0.0 as f32) {
        return rec.zero_f32_f32_result()
    }
    let T: f32 = 1.0 as f32 - R
    // DielectricBxDF normalizes after multiplying the microfacet density.
    // A single allowed lobe still needs both rounded operations.
    let r_weight: f32 = if (rt_flags & 1) != 0 { R } else { 0.0 as f32 }
    let t_weight: f32 = if (rt_flags & 2) != 0 { T } else { 0.0 as f32 }
    let sum_weights = r_weight + t_weight
    let total = if sum_weights > 0.0 as f32 { sum_weights } else { 1.0 as f32 }
    let D: f32 = scattering.tr_d(tr, wm)
    let G: f32 = scattering.tr_g(tr, wo, wi)
    let density: f32 = scattering.tr_d_wm(tr, wo, wm)
    var f: f32 = 0.0
    var pdf: f32 = 0.0
    if reflect {
        let abs_o: f32 = ffi.fabs_f32(do)
        let cosines: f32 = (4.0 as f32 * wiz) * woz
        if !(cosines > 0.0 as f32) {
            return rec.zero_f32_f32_result()
        }
        let fr: f32 = ((D * G) * R) / cosines
        let jac_r: f32 = 4.0 as f32 * abs_o
        let safe_r: f32 = if jac_r > 0.0 as f32 { jac_r } else { 1.0 as f32 }
        let pr: f32 = ((density / safe_r) * r_weight) / total
        f = fr
        pdf = pr
    } else {
        let sum: f32 = di + (do / ep)
        let denom: f32 = sum * sum
        let sample_den: f32 = (wiz * woz) * denom
        let den: f32 = if sampled { sample_den } else { (denom * wiz) * woz }
        if !(den < 0.0 as f32) {
            return rec.zero_f32_f32_result()
        }
        let abs_i: f32 = ffi.fabs_f32(di)
        let pt: f32 = ((density * (abs_i / denom)) * t_weight) / total
        let j: f32 = ffi.fabs_f32((di * do) / den)
        let importance: f32 = ((T * D) * G) * j
        let radiance: f32 = importance / (ep * ep)
        let ft: f32 = if mode == 0 { radiance } else { importance }
        f = ft
        pdf = pt
    }
    let a: rec.F32F32Result = rec.F32F32Result { a: f, b: 0.0 }
    let b: rec.F32F32Result = vec.with_f32_f32_result_1(a, pdf)
    return b
}

fn dielectric_eval(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: f32, mode: i32, rt_flags: i32) -> rec.F32F32Result {
    let smooth: bool = tr_is_smooth(tr)
    let eta1: bool = eta == 1.0 as f32
    let eta_bad: bool = !(eta > 0.0 as f32)
    if (smooth || eta1) || eta_bad {
        return rec.zero_f32_f32_result()
    }
    let woz: f32 = wo.z
    let wiz: f32 = wi.z
    let pz: f32 = woz * wiz
    let reflect: bool = pz > 0.0 as f32
    let outside: bool = woz > 0.0 as f32
    let et: f32 = if outside { eta } else { 1.0 as f32 / eta }
    let ep: f32 = if reflect { 1.0 as f32 } else { et }
    let hx: f32 = (wi.x * ep) + wo.x
    let hy: f32 = (wi.y * ep) + wo.y
    let h: rec.Vec3f = linalg_shims.vec3_make(hx, hy, (wiz * ep) + woz)
    let h2: f32 = linalg_shims.shading_dot(h, h)
    let nonzero: bool = h2 > 0.0 as f32
    if !(nonzero && (pz < 0.0 as f32 || pz > 0.0 as f32)) {
        return rec.zero_f32_f32_result()
    }
    let w: rec.Vec3f = linalg_shims.shading_normalize(h)
    let flip: bool = w.z < 0.0 as f32
    let neg: rec.Vec3f = linalg_shims.vec3_neg(w)
    let wm: rec.Vec3f = if flip { neg } else { w }
    let dot: f32 = linalg_shims.shading_dot(wo, wm)
    let R: f32 = scattering.fresnel_dielectric(dot, eta)
    let result: rec.F32F32Result = dielectric_lobe(wo, wi, wm, tr, ep, R, mode, rt_flags, reflect, false, dot)
    return result
}

pub fn dielectric_f_mode(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: f32, mode: i32) -> rec.F32x4 {
    let pair: rec.F32F32Result = dielectric_eval(wo, wi, tr, eta, mode, 3)
    let f: rec.F32x4 = spec_splat(pair.a)
    return f
}

fn dielectric_f(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: f32) -> rec.F32x4 {
    let r: rec.F32x4 = dielectric_f_mode(wo, wi, tr, eta, 0)
    return r
}

fn dielectric_pdf_flags(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: f32, rt_flags: i32) -> f32 {
    let pair: rec.F32F32Result = dielectric_eval(wo, wi, tr, eta, 0, rt_flags)
    return pair.b
}

pub fn dielectric_pdf(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: f32) -> f32 {
    let r: f32 = dielectric_pdf_flags(wo, wi, tr, eta, 3)
    return r
}

pub fn dielectric_f_and_pdf_mode(wo: rec.Vec3f, wi: rec.Vec3f, tr: rec.TrowbridgeReitz, eta: f32, mode: i32, rt_flags: i32, out_pdf: usize) -> rec.F32x4 {
    let pair: rec.F32F32Result = dielectric_eval(wo, wi, tr, eta, mode, rt_flags)
    mem.store_f32(out_pdf, pair.b)
    let f: rec.F32x4 = spec_splat(pair.a)
    return f
}

pub fn dielectric_sample_flags(wo: rec.Vec3f, uc: f32, u: rec.Vec2f, tr: rec.TrowbridgeReitz, eta: f32, mode: i32, rt_flags: i32) -> rec.BSDFSample {
    let ior: usize = mem.stack(4, 4)
    let transmitted: usize = mem.stack(layout.VEC3F_SIZE, 4)
    if !(eta > 0.0 as f32) {
        return rec.zero_bsdfsample()
    }
    let woz: f32 = wo.z
    let smooth: bool = tr_is_smooth(tr)
    let is_sp: bool = smooth || (eta == 1.0 as f32)
    let allow_r_i: i32 = rt_flags & 1
    let allow_t_i: i32 = rt_flags & 2
    let allow_r: bool = allow_r_i != 0
    let allow_t: bool = allow_t_i != 0
    let both_rt: bool = allow_r && allow_t
    if is_sp {
        var visit_spec_t: bool = false
        let R: f32 = scattering.fresnel_dielectric(woz, eta)
        let T: f32 = 1.0 as f32 - R
        var p_r: f32 = 0.0
        var p_t: f32 = 0.0
        if both_rt {
            if uc < R {
                p_r = R
            } else {
                p_t = T
                visit_spec_t = true
            }
        } else {
            if allow_r {
                if !(R > 0.0 as f32) {
                    return rec.zero_bsdfsample()
                }
                p_r = 1.0 as f32
            } else {
                if !allow_t {
                    return rec.zero_bsdfsample()
                }
                if !(T > 0.0 as f32) {
                    return rec.zero_bsdfsample()
                }
                p_t = 1.0 as f32
                visit_spec_t = true
            }
        }
        if visit_spec_t {
            let valid_s: i32 = scattering.refract(wo, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, eta, ior, transmitted)
            if valid_s == 0 {
                return rec.zero_bsdfsample()
            }
            let ep: f32 = mem.load_f32(ior)
            let wi_t: rec.Vec3f = codec.read_vec3f(transmitted)
            let ct_s: f32 = ffi.fabs_f32(wi_t.z)
            if !(ct_s > 0.0 as f32) {
                return rec.zero_bsdfsample()
            }
            let ft_imp: f32 = T / ct_s
            let ft_rad: f32 = ft_imp / (ep * ep)
            let val_t: f32 = if mode != 0 { ft_imp } else { ft_rad }
            let ft: rec.F32x4 = spec_splat(val_t)
            let st0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), ft)
            let st1: rec.BSDFSample = vec.with_bsdfsample_1(st0, wi_t)
            let st2: rec.BSDFSample = vec.with_bsdfsample_2(st1, p_t)
            let st3: rec.BSDFSample = vec.with_bsdfsample_3(st2, 6)
            let st4: rec.BSDFSample = vec.with_bsdfsample_4(st3, ep)
            return st4
        }
        let nwx: f32 = -wo.x
        let wi_r: rec.Vec3f = linalg_shims.vec3_make(nwx, -wo.y, woz)
        let ac: f32 = ffi.fabs_f32(woz)
        if !(ac > 0.0 as f32) {
            return rec.zero_bsdfsample()
        }
        let fr: rec.F32x4 = spec_splat(R / ac)
        let sr0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), fr)
        let sr1: rec.BSDFSample = vec.with_bsdfsample_1(sr0, wi_r)
        let sr2: rec.BSDFSample = vec.with_bsdfsample_2(sr1, p_r)
        let sr3: rec.BSDFSample = vec.with_bsdfsample_3(sr2, 5)
        let sr4: rec.BSDFSample = vec.with_bsdfsample_4(sr3, 1.0 as f32)
        return sr4
    }
    var visit_rough_t: bool = false
    var visit_rough_r: bool = false
    let wm: rec.Vec3f = scattering.tr_sample_wm(tr, wo, u)
    let dot_o: f32 = linalg_shims.shading_dot(wo, wm)
    let Rr: f32 = scattering.fresnel_dielectric(dot_o, eta)
    let Tr: f32 = 1.0 as f32 - Rr
    if both_rt {
        if uc < Rr {
            visit_rough_r = true
        } else {
            visit_rough_t = true
        }
    } else {
        if allow_r {
            if !(Rr > 0.0 as f32) {
                return rec.zero_bsdfsample()
            }
            visit_rough_r = true
        } else {
            if !allow_t {
                return rec.zero_bsdfsample()
            }
            if !(Tr > 0.0 as f32) {
                return rec.zero_bsdfsample()
            }
            visit_rough_t = true
        }
    }
    var wi: rec.Vec3f = rec.zero_vec3f()
    var etap: f32 = 0.0
    var reflect: bool = false
    if visit_rough_t {
        let valid_t: i32 = scattering.refract(wo, wm, eta, ior, transmitted)
        if valid_t == 0 {
            return rec.zero_bsdfsample()
        }
        let ept: f32 = mem.load_f32(ior)
        let wit: rec.Vec3f = codec.read_vec3f(transmitted)
        if !((woz * wit.z) < 0.0 as f32) {
            return rec.zero_bsdfsample()
        }
        wi = wit
        etap = ept
        reflect = false
    }
    if visit_rough_r {
        let wir: rec.Vec3f = scattering.reflect(wo, wm)
        if !((woz * wir.z) > 0.0 as f32) {
            return rec.zero_bsdfsample()
        }
        wi = wir
        etap = 1.0 as f32
        reflect = true
    }
    let flags: i32 = if reflect { 1 } else { 2 }
    let pair: rec.F32F32Result = dielectric_lobe(wo, wi, wm, tr, etap, Rr, mode, rt_flags, reflect, true, dot_o)
    let value: f32 = pair.a
    let pdf: f32 = pair.b
    if !(pdf > 0.0 as f32) {
        return rec.zero_bsdfsample()
    }
    let f: rec.F32x4 = spec_splat(value)
    let bs0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f)
    let bs1: rec.BSDFSample = vec.with_bsdfsample_1(bs0, wi)
    let bs2: rec.BSDFSample = vec.with_bsdfsample_2(bs1, pdf)
    let bs3: rec.BSDFSample = vec.with_bsdfsample_3(bs2, flags)
    let bs4: rec.BSDFSample = vec.with_bsdfsample_4(bs3, etap)
    return bs4
}

fn dielectric_sample(wo: rec.Vec3f, uc: f32, u: rec.Vec2f, tr: rec.TrowbridgeReitz, eta: f32) -> rec.BSDFSample {
    let r: rec.BSDFSample = dielectric_sample_flags(wo, uc, u, tr, eta, 0, 3)
    return r
}

pub fn coating_parameters(mp: usize, textures: usize, p: rec.Vec3f, face_idx: i32, uv: rec.Vec2f, footprint: rec.TextureDiffs, ns: rec.Vec3f) -> rec.Vec2f {
    let t: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM0)
    let g: f32 = mem.load_f32(mp + layout.PBRT_MATERIAL_PARAM1)
    let tid: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE3)
    let gid: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_TEXTURE4)
    let thick: f32 = eval_texture_float_full_2(textures, tid, t, p, face_idx, uv, footprint, ns)
    let phase_value: f32 = eval_texture_float_full_2(textures, gid, g, p, face_idx, uv, footprint, ns)
    let th: f32 = ffi.maxnum_f32(thick, 1.1754943e-38 as f32)
    let gg: f32 = clamp_nan_b(phase_value, -1.0 as f32, 1.0 as f32)
    let r0: rec.Vec2f = rec.Vec2f { x: th, y: 0.0 }
    let r: rec.Vec2f = vec.with_vec2f_1(r0, gg)
    return r
}

// Seed the same PCG stream as v4 Hash(seed, wo), Hash(wi). PDF swaps
// the vectors, Sample_f packs (uc, u.x, u.y) in the second 12-byte key.
fn layer_rng(rng: usize, mp: usize, first: rec.Vec3f, second: rec.Vec3f) {
    let k1: usize = mem.stack(16, 8)
    let k2: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let seed: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_SEED)
    mem.store_i32(k1, seed)
    codec.write_vec3f(k1 + 4, first)
    codec.write_vec3f(k2, second)
    let seq: i64 = ffi.lml_murmur_hash64a(k1, 16 as i64, 0)
    let offset: i64 = ffi.lml_murmur_hash64a(k2, layout.VEC3F_SIZE as i64, 0)
    ffi.lml_rng_set_sequence(rng, seq, offset)
}

fn layer_tr(dz: f32, wz: f32) -> f32 {
    let adz: f32 = ffi.fabs_f32(dz)
    if adz <= 1.1754943e-38 as f32 {
        return 1.0 as f32
    }
    let awz: f32 = ffi.fabs_f32(wz)
    let res: f32 = spectrum.fast_exp(- (adz / awz))
    return res
}

fn spec4_max_c(s: rec.F32x4) -> f32 {
    let m01: f32 = ffi.maxnum_f32(s.x, s.y)
    let m23: f32 = ffi.maxnum_f32(s.z, s.w)
    let m: f32 = ffi.maxnum_f32(m01, m23)
    return m
}

fn bottom_f(wo: rec.Vec3f, wi: rec.Vec3f, is_cond: i32, base_a: rec.F32x4, base_b: rec.F32x4, tr_bot: rec.TrowbridgeReitz) -> rec.F32x4 {
    if is_cond != 0 {
        let fc: rec.F32x4 = conductor_f(wo, wi, tr_bot, base_a, base_b)
        return fc
    }
    let sh: bool = (wo.z * wi.z) > 0.0 as f32
    let ipi: rec.F32x4 = spec_splat(0.31830987 as f32)
    let res: rec.F32x4 = if sh { vec.fmul_f32x4(base_a, ipi) } else { rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 } }
    return res
}

fn bottom_pdf(wo: rec.Vec3f, wi: rec.Vec3f, is_cond: i32, tr_bot: rec.TrowbridgeReitz) -> f32 {
    if is_cond != 0 {
        let pc: f32 = conductor_pdf(wo, wi, tr_bot)
        return pc
    }
    let wiz: f32 = wi.z
    let sh: bool = (wo.z * wiz) > 0.0 as f32
    let aci: f32 = ffi.fabs_f32(wiz)
    let pd: f32 = sampling.cosine_hemisphere_pdf(aci)
    let res: f32 = if sh { pd } else { 0.0 as f32 }
    return res
}

fn bottom_f_and_pdf(wo: rec.Vec3f, wi: rec.Vec3f, is_cond: i32, base_a: rec.F32x4, base_b: rec.F32x4, tr_bot: rec.TrowbridgeReitz, out_pdf: usize) -> rec.F32x4 {
    if is_cond != 0 {
        let fc: rec.F32x4 = conductor_f_and_pdf(wo, wi, tr_bot, base_a, base_b, out_pdf)
        return fc
    }
    let wiz: f32 = wi.z
    let sh: bool = (wo.z * wiz) > 0.0 as f32
    let aci: f32 = ffi.fabs_f32(wiz)
    let pd: f32 = sampling.cosine_hemisphere_pdf(aci)
    let p_res: f32 = if sh { pd } else { 0.0 as f32 }
    mem.store_f32(out_pdf, p_res)
    let ipi: rec.F32x4 = spec_splat(0.31830987 as f32)
    let f_res: rec.F32x4 = if sh { vec.fmul_f32x4(base_a, ipi) } else { rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 } }
    return f_res
}

fn bottom_sample(wo: rec.Vec3f, u: rec.Vec2f, is_cond: i32, base_a: rec.F32x4, base_b: rec.F32x4, tr_bot: rec.TrowbridgeReitz) -> rec.BSDFSample {
    if is_cond != 0 {
        let sc: rec.BSDFSample = conductor_sample(wo, u, tr_bot, base_a, base_b)
        return sc
    }
    let wi0: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
    let dz: f32 = wi0.z
    let ndz: f32 = -dz
    let dzf: f32 = if wo.z < 0.0 as f32 { ndz } else { dz }
    let wi: rec.Vec3f = linalg_shims.vec3_make(wi0.x, wi0.y, dzf)
    let ipi: rec.F32x4 = spec_splat(0.31830987 as f32)
    let fd: rec.F32x4 = vec.fmul_f32x4(base_a, ipi)
    let pd: f32 = sampling.cosine_hemisphere_pdf(dz)
    let r0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), fd)
    let r1: rec.BSDFSample = vec.with_bsdfsample_1(r0, wi)
    let r2: rec.BSDFSample = vec.with_bsdfsample_2(r1, pd)
    let r3: rec.BSDFSample = vec.with_bsdfsample_3(r2, 1)
    let r4: rec.BSDFSample = vec.with_bsdfsample_4(r3, 1.0 as f32)
    return r4
}

// Preserve v4's operation order. The subsequent roulette test is strict:
// one rounding near 0.25 can change all later random draws in this walk.
fn layer_weight(value: rec.F32x4, cosine: f32, pdf: f32) -> rec.F32x4 {
    let weighted = vec.fmul_f32x4(value, spec_splat(cosine))
    return vec.fdiv_f32x4(weighted, spec_splat(pdf))
}

fn layer_connection(beta: rec.F32x4, scatter: rec.F32x4, factor: f32, weight: f32, attenuation: f32, incoming: rec.F32x4, pdf: f32) -> rec.F32x4 {
    let scattered = vec.fmul_f32x4(vec.fmul_f32x4(beta, scatter), spec_splat(factor))
    let weighted = vec.fmul_f32x4(scattered, spec_splat(weight))
    let attenuated = vec.fmul_f32x4(weighted, spec_splat(attenuation))
    return vec.fdiv_f32x4(vec.fmul_f32x4(attenuated, incoming), spec_splat(pdf))
}

// The optional PDF has its own deterministic RNG stream.
pub fn coated_f_and_pdf(wo_in: rec.Vec3f, wi_in: rec.Vec3f, wo_pdf_in: rec.Vec3f, wi_pdf_in: rec.Vec3f, tr_top: rec.TrowbridgeReitz, eta_top: f32, is_cond: i32, base_a: rec.F32x4, base_b: rec.F32x4, tr_bot: rec.TrowbridgeReitz, thickness: f32, albedo: rec.F32x4, mp: usize, g: f32, mode: i32, out_pdf: usize) -> rec.F32x4 {
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let ps_wi_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let bpdf_a: usize = mem.stack(4, 4)
    let want_pdf: bool = out_pdf != 0
    let flip: bool = wo_in.z < 0.0 as f32
    let nwo: rec.Vec3f = linalg_shims.vec3_neg(wo_in)
    let nwi: rec.Vec3f = linalg_shims.vec3_neg(wi_in)
    let wo: rec.Vec3f = if flip { nwo } else { wo_in }
    let wi: rec.Vec3f = if flip { nwi } else { wi_in }
    if !((wo.z * wi.z) > 0.0 as f32) {
        if !want_pdf {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let pdf_r0: f32 = coated_pdf(wo_pdf_in, wi_pdf_in, tr_top, eta_top, is_cond, base_a, base_b, tr_bot, mp)
        mem.store_f32(out_pdf, pdf_r0)
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let tsm: bool = tr_is_smooth(tr_top)
    let top_spec: bool = tsm || (eta_top == 1.0 as f32)
    let bsm: bool = tr_is_smooth(tr_bot)
    let bot_spec: bool = (is_cond != 0) && bsm
    let count: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_SAMPLE_COUNT)
    let samples_value: i32 = ffi.smax_i32(count, 1)
    let max_depth: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_MAX_DEPTH)
    let top: rec.F32x4 = dielectric_f_mode(wo, wi, tr_top, eta_top, mode)
    let ns4: rec.F32x4 = spec_splat(samples_value as f32)
    let initial: rec.F32x4 = vec.fmul_f32x4(ns4, top)
    layer_rng(rng, mp, wo, wi)
    var trial: i32 = 0
    var f_init: rec.F32x4 = initial
    var f_out: rec.F32x4 = rec.zero_f32x4()
    loop {
        var visit_ret_init: bool = false
        let uc0: f32 = film_camera.rng_uniform_f32(rng)
        let u0x: f32 = film_camera.rng_uniform_f32(rng)
        let u0y: f32 = film_camera.rng_uniform_f32(rng)
        let u0a: rec.Vec2f = rec.Vec2f { x: u0x, y: 0.0 }
        let u0: rec.Vec2f = vec.with_vec2f_1(u0a, u0y)
        let wos: rec.BSDFSample = dielectric_sample_flags(wo, uc0, u0, tr_top, eta_top, mode, 2)
        let wos_f: rec.F32x4 = wos.f
        let wos_wi: rec.Vec3f = wos.wi
        let wos_pdf: f32 = wos.pdf
        let wos_wiz: f32 = wos_wi.z
        let wos_blk: i32 = spectrum.spec_is_black(wos_f)
        let wos_ok0: bool = wos_blk == 0
        let wos_ok1: bool = wos_pdf > 0.0 as f32
        let wos_ok2: bool = wos_wiz < 0.0 as f32 || wos_wiz > 0.0 as f32
        if (wos_ok0 && wos_ok1) && wos_ok2 {
            let uc1: f32 = film_camera.rng_uniform_f32(rng)
            let u1x: f32 = film_camera.rng_uniform_f32(rng)
            let u1y: f32 = film_camera.rng_uniform_f32(rng)
            let u1a: rec.Vec2f = rec.Vec2f { x: u1x, y: 0.0 }
            let u1: rec.Vec2f = vec.with_vec2f_1(u1a, u1y)
            let wis: rec.BSDFSample = dielectric_sample_flags(wi, uc1, u1, tr_top, eta_top, (1 - mode), 2)
            let wis_f: rec.F32x4 = wis.f
            let wis_wi: rec.Vec3f = wis.wi
            let wis_pdf: f32 = wis.pdf
            let wis_wiz: f32 = wis_wi.z
            let wis_blk: i32 = spectrum.spec_is_black(wis_f)
            let wis_ok0: bool = wis_blk == 0
            let wis_ok1: bool = wis_pdf > 0.0 as f32
            let wis_ok2: bool = wis_wiz < 0.0 as f32 || wis_wiz > 0.0 as f32
            if (wis_ok0 && wis_ok1) && wis_ok2 {
                let awos_z: f32 = ffi.fabs_f32(wos_wiz)
                let beta0 = layer_weight(wos_f, awos_z, wos_pdf)
                let alb_blk: i32 = spectrum.spec_is_black(albedo)
                let has_alb: bool = alb_blk == 0
                let nwis_wi: rec.Vec3f = linalg_shims.vec3_neg(wis_wi)
                let awis_z: f32 = ffi.fabs_f32(wis_wiz)
                var depth: i32 = 0
                var f_acc: rec.F32x4 = f_init
                var beta: rec.F32x4 = beta0
                var z: f32 = thickness
                var cur_top: bool = true
                var w: rec.Vec3f = wos_wi
                var exit_loop: i32 = 0
                var f_after_b1: rec.F32x4 = rec.zero_f32x4()
                loop {
                    if depth >= max_depth {
                        exit_loop = 0
                        break
                    }
                    let depth_n: i32 = depth + 1
                    let gt3: bool = depth > 3
                    let bmax: f32 = spec4_max_c(beta)
                    var beta_m0: rec.F32x4 = rec.zero_f32x4()
                    if gt3 && (bmax < 0.25 as f32) {
                        let q: f32 = clamp_nan_b(1.0 as f32 - bmax, 0.0 as f32, 1.0 as f32)
                        let u_rr: f32 = film_camera.rng_uniform_f32(rng)
                        if !(u_rr >= q) {
                            exit_loop = 0
                            break
                        }
                        let omq: f32 = 1.0 as f32 - q
                        if !(omq > 0.0 as f32) {
                            exit_loop = 0
                            break
                        }
                        let beta_rr = vec.fdiv_f32x4(beta, spec_splat(omq))
                        beta_m0 = beta_rr
                    } else {
                        beta_m0 = beta
                    }
                    let wz: f32 = w.z
                    var z_if: f32 = 0.0
                    var is_exit: bool = false
                    var beta_if: rec.F32x4 = rec.zero_f32x4()
                    if has_alb {
                        var visit_med_cont: bool = false
                        let u_exp: f32 = film_camera.rng_uniform_f32(rng)
                        let awz: f32 = ffi.fabs_f32(wz)
                        let dz: f32 = sampling.sample_exponential(u_exp, 1.0 as f32 / awz)
                        let wz_pos: bool = wz > 0.0 as f32
                        let zp_up: f32 = z + dz
                        let zp: f32 = if wz_pos { zp_up } else { z - dz }
                        var f_med: rec.F32x4 = rec.zero_f32x4()
                        var beta_med: rec.F32x4 = rec.zero_f32x4()
                        var z_med: f32 = 0.0
                        var w_med: rec.Vec3f = rec.zero_vec3f()
                        if zp == z {
                            f_med = f_acc
                            beta_med = beta_m0
                            z_med = z
                            w_med = w
                            visit_med_cont = true
                        } else {
                            let gt0: bool = zp > 0.0 as f32
                            if gt0 && (zp < thickness) {
                                let nw_m: rec.Vec3f = linalg_shims.vec3_neg(w)
                                let ct_m: f32 = linalg_shims.vec3_dot(nw_m, nwis_wi)
                                let ph_p: f32 = scattering.hg_p(ct_m, g)
                                let wt_m_mis: f32 = sampling.power_heuristic(1, wis_pdf, 1, ph_p)
                                let wt_m: f32 = if top_spec { 1.0 as f32 } else { wt_m_mis }
                                let dz_ex: f32 = zp - thickness
                                let tr_ex: f32 = layer_tr(dz_ex, wis_wiz)
                                let cm2 = layer_connection(beta_m0, albedo, ph_p, wt_m, tr_ex, wis_f, wis_pdf)
                                let f_m1: rec.F32x4 = vec.fadd_f32x4(f_acc, cm2)
                                let upx: f32 = film_camera.rng_uniform_f32(rng)
                                let upy: f32 = film_camera.rng_uniform_f32(rng)
                                let upa: rec.Vec2f = rec.Vec2f { x: upx, y: 0.0 }
                                let up: rec.Vec2f = vec.with_vec2f_1(upa, upy)
                                let ps_pdf: f32 = scattering.hg_sample(nw_m, g, up, ps_wi_a)
                                let ps_wi: rec.Vec3f = codec.read_vec3f(ps_wi_a)
                                let ps_wiz: f32 = ps_wi.z
                                let ps_ok0: bool = ps_pdf > 0.0 as f32
                                if ps_ok0 && (ps_wiz < 0.0 as f32 || ps_wiz > 0.0 as f32) {
                                    let beta_ms = vec.fmul_f32x4(beta_m0, layer_weight(albedo, ps_pdf, ps_pdf))
                                    let head_up: bool = ps_wiz > 0.0 as f32
                                    if head_up && !top_spec {
                                        let nps_wi: rec.Vec3f = linalg_shims.vec3_neg(ps_wi)
                                        let fex_m: rec.F32x4 = dielectric_f_mode(nps_wi, wi, tr_top, eta_top, mode)
                                        let fex_blk: i32 = spectrum.spec_is_black(fex_m)
                                        if fex_blk == 0 {
                                            let ex_pdf_m: f32 = dielectric_pdf_flags(wi, nps_wi, tr_top, eta_top, 2)
                                            let wt_m2: f32 = sampling.power_heuristic(1, ps_pdf, 1, ex_pdf_m)
                                            let tr_ex2: f32 = layer_tr(dz_ex, ps_wiz)
                                            let vtr_m2: rec.F32x4 = spec_splat(tr_ex2)
                                            let vwt_m2: rec.F32x4 = spec_splat(wt_m2)
                                            let am2: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(beta_ms, vtr_m2), fex_m), vwt_m2)
                                            let f_m2: rec.F32x4 = vec.fadd_f32x4(f_m1, am2)
                                            f_med = f_m2
                                            beta_med = beta_ms
                                            z_med = zp
                                            w_med = ps_wi
                                            visit_med_cont = true
                                        } else {
                                            f_med = f_m1
                                            beta_med = beta_ms
                                            z_med = zp
                                            w_med = ps_wi
                                            visit_med_cont = true
                                        }
                                    } else {
                                        f_med = f_m1
                                        beta_med = beta_ms
                                        z_med = zp
                                        w_med = ps_wi
                                        visit_med_cont = true
                                    }
                                } else {
                                    f_med = f_m1
                                    beta_med = beta_m0
                                    z_med = z
                                    w_med = w
                                    visit_med_cont = true
                                }
                            } else {
                                let z_cl: f32 = if wz_pos { thickness } else { 0.0 as f32 }
                                z_if = z_cl
                                is_exit = wz_pos
                                beta_if = beta_m0
                            }
                        }
                        if visit_med_cont {
                            depth = depth_n
                            f_acc = f_med
                            beta = beta_med
                            z = z_med
                            w = w_med
                            continue
                        }
                    } else {
                        let at_top_abs: bool = !cur_top
                        let z_abs: f32 = if at_top_abs { thickness } else { 0.0 as f32 }
                        let tr_a: f32 = layer_tr(thickness, wz)
                        let vtr_a: rec.F32x4 = spec_splat(tr_a)
                        let beta_abs: rec.F32x4 = vec.fmul_f32x4(beta_m0, vtr_a)
                        z_if = z_abs
                        is_exit = at_top_abs
                        beta_if = beta_abs
                    }
                    let nw_if: rec.Vec3f = linalg_shims.vec3_neg(w)
                    if is_exit {
                        let uc_tr: f32 = film_camera.rng_uniform_f32(rng)
                        let utx: f32 = film_camera.rng_uniform_f32(rng)
                        let uty: f32 = film_camera.rng_uniform_f32(rng)
                        let uta: rec.Vec2f = rec.Vec2f { x: utx, y: 0.0 }
                        let ut: rec.Vec2f = vec.with_vec2f_1(uta, uty)
                        let bs_tr: rec.BSDFSample = dielectric_sample_flags(nw_if, uc_tr, ut, tr_top, eta_top, mode, 1)
                        let tr_f: rec.F32x4 = bs_tr.f
                        let w_tr: rec.Vec3f = bs_tr.wi
                        let tr_pdf: f32 = bs_tr.pdf
                        let tr_wz: f32 = w_tr.z
                        let tr_blk: i32 = spectrum.spec_is_black(tr_f)
                        let tr_ok0: bool = tr_blk == 0
                        let tr_ok1: bool = tr_pdf > 0.0 as f32
                        let tr_ok2: bool = tr_wz < 0.0 as f32 || tr_wz > 0.0 as f32
                        if !((tr_ok0 && tr_ok1) && tr_ok2) {
                            exit_loop = 0
                            break
                        }
                        let atr_z: f32 = ffi.fabs_f32(tr_wz)
                        let beta_tr = vec.fmul_f32x4(beta_if, layer_weight(tr_f, atr_z, tr_pdf))
                        depth = depth_n
                        beta = beta_tr
                        z = z_if
                        cur_top = true
                        w = w_tr
                        continue
                    }
                    if bot_spec {
                        f_after_b1 = f_acc
                    } else {
                        let bf1: rec.F32x4 = bottom_f_and_pdf(nw_if, nwis_wi, is_cond, base_a, base_b, tr_bot, bpdf_a)
                        let bpdf1: f32 = mem.load_f32(bpdf_a)
                        let wt_b1_m: f32 = sampling.power_heuristic(1, wis_pdf, 1, bpdf1)
                        let wt_b1: f32 = if top_spec { 1.0 as f32 } else { wt_b1_m }
                        let tr_b1: f32 = layer_tr(thickness, wis_wiz)
                        let cb2 = layer_connection(beta_if, bf1, awis_z, wt_b1, tr_b1, wis_f, wis_pdf)
                        let f_b1: rec.F32x4 = vec.fadd_f32x4(f_acc, cb2)
                        f_after_b1 = f_b1
                    }
                    film_camera.rng_uniform_f32(rng)
                    let ubx: f32 = film_camera.rng_uniform_f32(rng)
                    let uby: f32 = film_camera.rng_uniform_f32(rng)
                    let uba: rec.Vec2f = rec.Vec2f { x: ubx, y: 0.0 }
                    let ub: rec.Vec2f = vec.with_vec2f_1(uba, uby)
                    let bs_br: rec.BSDFSample = bottom_sample(nw_if, ub, is_cond, base_a, base_b, tr_bot)
                    let br_f: rec.F32x4 = bs_br.f
                    let w_br: rec.Vec3f = bs_br.wi
                    let br_pdf: f32 = bs_br.pdf
                    let br_wz: f32 = w_br.z
                    let br_blk: i32 = spectrum.spec_is_black(br_f)
                    let br_ok0: bool = br_blk == 0
                    let br_ok1: bool = br_pdf > 0.0 as f32
                    let br_ok2: bool = br_wz < 0.0 as f32 || br_wz > 0.0 as f32
                    if !((br_ok0 && br_ok1) && br_ok2) {
                        exit_loop = 1
                        break
                    }
                    let abr_z: f32 = ffi.fabs_f32(br_wz)
                    let beta_br = vec.fmul_f32x4(beta_if, layer_weight(br_f, abr_z, br_pdf))
                    var f_bot_fin: rec.F32x4 = rec.zero_f32x4()
                    if top_spec {
                        f_bot_fin = f_after_b1
                    } else {
                        let nw_br: rec.Vec3f = linalg_shims.vec3_neg(w_br)
                        let fex_b: rec.F32x4 = dielectric_f_mode(nw_br, wi, tr_top, eta_top, mode)
                        let fexb_blk: i32 = spectrum.spec_is_black(fex_b)
                        if fexb_blk == 0 {
                            let expdf_b: f32 = dielectric_pdf_flags(wi, nw_br, tr_top, eta_top, 2)
                            let wt_b2_m: f32 = sampling.power_heuristic(1, br_pdf, 1, expdf_b)
                            let wt_b2: f32 = if bot_spec { 1.0 as f32 } else { wt_b2_m }
                            let tr_b2: f32 = layer_tr(thickness, br_wz)
                            let vtr_b2: rec.F32x4 = spec_splat(tr_b2)
                            let vwt_b2: rec.F32x4 = spec_splat(wt_b2)
                            let cb2_2: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(beta_br, vtr_b2), fex_b), vwt_b2)
                            let f_b2: rec.F32x4 = vec.fadd_f32x4(f_after_b1, cb2_2)
                            f_bot_fin = f_b2
                        } else {
                            f_bot_fin = f_after_b1
                        }
                    }
                    depth = depth_n
                    f_acc = f_bot_fin
                    beta = beta_br
                    z = z_if
                    cur_top = false
                    w = w_br
                }
                f_out = if exit_loop == 0 { f_acc } else { f_after_b1 }
            } else {
                visit_ret_init = true
            }
        } else {
            visit_ret_init = true
        }
        if visit_ret_init {
            f_out = f_init
        }
        let next_trial: i32 = trial + 1
        if !(next_trial < samples_value) {
            break
        }
        trial = next_trial
        f_init = f_out
    }
    let result: rec.F32x4 = vec.fdiv_f32x4(f_out, ns4)
    if !want_pdf {
        return result
    }
    let pdf: f32 = coated_pdf(wo_pdf_in, wi_pdf_in, tr_top, eta_top, is_cond, base_a, base_b, tr_bot, mp)
    mem.store_f32(out_pdf, pdf)
    return result
}

pub fn coated_pdf(wo_in: rec.Vec3f, wi_in: rec.Vec3f, tr_top: rec.TrowbridgeReitz, eta_top: f32, is_cond: i32, base_a: rec.F32x4, base_b: rec.F32x4, tr_bot: rec.TrowbridgeReitz, mp: usize) -> f32 {
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let flip: bool = wo_in.z < 0.0 as f32
    let nwo: rec.Vec3f = linalg_shims.vec3_neg(wo_in)
    let nwi: rec.Vec3f = linalg_shims.vec3_neg(wi_in)
    let wo: rec.Vec3f = if flip { nwo } else { wo_in }
    let wi: rec.Vec3f = if flip { nwi } else { wi_in }
    let base: f32 = (1.0 as f32 - 0.9 as f32) * 0.07957747 as f32
    if !((wo.z * wi.z) > 0.0 as f32) {
        return base
    }
    let count: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_SAMPLE_COUNT)
    let samples_value: i32 = ffi.smax_i32(count, 1)
    let nsamples: f32 = samples_value as f32
    layer_rng(rng, mp, wi, wo)
    let entrance: f32 = dielectric_pdf_flags(wo, wi, tr_top, eta_top, 1)
    let initial: f32 = nsamples * entrance
    var trial: i32 = 0
    var p_top: f32 = initial
    var pdf_sum: f32 = 0.0
    loop {
        let uc0: f32 = film_camera.rng_uniform_f32(rng)
        let u0x: f32 = film_camera.rng_uniform_f32(rng)
        let u0y: f32 = film_camera.rng_uniform_f32(rng)
        let u0a: rec.Vec2f = rec.Vec2f { x: u0x, y: 0.0 }
        let u0: rec.Vec2f = vec.with_vec2f_1(u0a, u0y)
        let wos: rec.BSDFSample = dielectric_sample_flags(wo, uc0, u0, tr_top, eta_top, 0, 2)
        let uc1: f32 = film_camera.rng_uniform_f32(rng)
        let u1x: f32 = film_camera.rng_uniform_f32(rng)
        let u1y: f32 = film_camera.rng_uniform_f32(rng)
        let u1a: rec.Vec2f = rec.Vec2f { x: u1x, y: 0.0 }
        let u1: rec.Vec2f = vec.with_vec2f_1(u1a, u1y)
        let wis: rec.BSDFSample = dielectric_sample_flags(wi, uc1, u1, tr_top, eta_top, 1, 2)
        let wis_p: f32 = wis.pdf
        let wos_ok: bool = wos.pdf > 0.0 as f32
        if wos_ok && (wis_p > 0.0 as f32) && spectrum.spec_is_black(wos.f) == 0 && spectrum.spec_is_black(wis.f) == 0 {
            let nwos: rec.Vec3f = linalg_shims.vec3_neg(wos.wi)
            let nwis: rec.Vec3f = linalg_shims.vec3_neg(wis.wi)
            let tsm: bool = tr_is_smooth(tr_top)
            if tsm || (eta_top == 1.0 as f32) {
                let pr_s: f32 = bottom_pdf(nwos, nwis, is_cond, tr_bot)
                let sum_s: f32 = p_top + pr_s
                pdf_sum = sum_s
            } else {
                film_camera.rng_uniform_f32(rng)
                let u2x: f32 = film_camera.rng_uniform_f32(rng)
                let u2y: f32 = film_camera.rng_uniform_f32(rng)
                let u2a: rec.Vec2f = rec.Vec2f { x: u2x, y: 0.0 }
                let u2: rec.Vec2f = vec.with_vec2f_1(u2a, u2y)
                let rs: rec.BSDFSample = bottom_sample(nwos, u2, is_cond, base_a, base_b, tr_bot)
                let rs_p: f32 = rs.pdf
                if rs_p > 0.0 as f32 && spectrum.spec_is_black(rs.f) == 0 {
                    let nrs: rec.Vec3f = linalg_shims.vec3_neg(rs.wi)
                    let bsm: bool = tr_is_smooth(tr_bot)
                    if (is_cond != 0) && bsm {
                        let pt_sb: f32 = dielectric_pdf_flags(nrs, wi, tr_top, eta_top, 3)
                        let sum_sb: f32 = p_top + pt_sb
                        pdf_sum = sum_sb
                    } else {
                        let rPDF: f32 = bottom_pdf(nwos, nwis, is_cond, tr_bot)
                        let wt_r: f32 = sampling.power_heuristic(1, wis_p, 1, rPDF)
                        let t_r: f32 = wt_r * rPDF
                        let tPDF: f32 = dielectric_pdf_flags(nrs, wi, tr_top, eta_top, 3)
                        let wt_t: f32 = sampling.power_heuristic(1, rs_p, 1, tPDF)
                        let t_t: f32 = wt_t * tPDF
                        let sum_m: f32 = (p_top + t_r) + t_t
                        pdf_sum = sum_m
                    }
                } else {
                    pdf_sum = p_top
                }
            }
        } else {
            pdf_sum = p_top
        }
        let next_trial: i32 = trial + 1
        if !(next_trial < samples_value) {
            break
        }
        trial = next_trial
        p_top = pdf_sum
    }
    let avg: f32 = pdf_sum / nsamples
    return base + (0.9 as f32 * avg)
}

pub fn coated_sample(wo_in: rec.Vec3f, uc: f32, u: rec.Vec2f, tr_top: rec.TrowbridgeReitz, eta_top: f32, is_cond: i32, base_a: rec.F32x4, base_b: rec.F32x4, tr_bot: rec.TrowbridgeReitz, thickness: f32, albedo: rec.F32x4, mp: usize, g: f32, mode: i32) -> rec.BSDFSample {
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let ps_wi_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let flip: bool = wo_in.z < 0.0 as f32
    let nwo: rec.Vec3f = linalg_shims.vec3_neg(wo_in)
    let wo: rec.Vec3f = if flip { nwo } else { wo_in }
    let bs0: rec.BSDFSample = dielectric_sample_flags(wo, uc, u, tr_top, eta_top, mode, 3)
    let f0: rec.F32x4 = bs0.f
    let w0: rec.Vec3f = bs0.wi
    let p0: f32 = bs0.pdf
    let fl0: i32 = bs0.flags
    let w0z: f32 = w0.z
    let f0_blk: i32 = spectrum.spec_is_black(f0)
    let ok0_a: bool = f0_blk == 0
    let ok0_b: bool = p0 > 0.0 as f32
    let ok0_c: bool = w0z < 0.0 as f32 || w0z > 0.0 as f32
    if !((ok0_a && ok0_b) && ok0_c) {
        return rec.zero_bsdfsample()
    }
    if (fl0 & 1) != 0 {
        let nw0: rec.Vec3f = linalg_shims.vec3_neg(w0)
        let wi_r_ret: rec.Vec3f = if flip { nw0 } else { w0 }
        let fl_r_ret: i32 = fl0 | 8
        let rr0: rec.BSDFSample = vec.with_bsdfsample_1(bs0, wi_r_ret)
        let rr1: rec.BSDFSample = vec.with_bsdfsample_3(rr0, fl_r_ret)
        return rr1
    }
    let spec0: bool = (fl0 & 4) != 0
    let uv3: rec.Vec3f = linalg_shims.vec3_make(uc, u.x, u.y)
    let max_depth: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_MAX_DEPTH)
    layer_rng(rng, mp, wo, uv3)
    let aw0z: f32 = ffi.fabs_f32(w0z)
    let vaw0z: rec.F32x4 = spec_splat(aw0z)
    let f_start: rec.F32x4 = vec.fmul_f32x4(f0, vaw0z)
    let alb_blk: i32 = spectrum.spec_is_black(albedo)
    let has_alb: bool = alb_blk == 0
    var depth: i32 = 0
    var f_cur: rec.F32x4 = f_start
    var pdf_cur: f32 = p0
    var z: f32 = thickness
    var cur_top: bool = true
    var w: rec.Vec3f = w0
    var spec_p: bool = spec0
    var exit_loop: i32 = 0
    var bs_w: rec.Vec3f = rec.zero_vec3f()
    var bs_wz: f32 = 0.0
    var f_if: rec.F32x4 = rec.zero_f32x4()
    var pdf_if: f32 = 0.0
    var spec_if: bool = false
    loop {
        let done: bool = depth >= max_depth
        if done || !(pdf_cur > 0.0 as f32) {
            exit_loop = 0
            break
        }
        let depth_n: i32 = depth + 1
        let gt3_exp: bool = depth > 3
        var pdf_m0: f32 = 0.0
        if gt3_exp {
            let fmax: f32 = spec4_max_c(f_cur)
            let rrb: f32 = fmax / pdf_cur
            if rrb < 0.25 as f32 {
                let q: f32 = clamp_nan_b(1.0 as f32 - rrb, 0.0 as f32, 1.0 as f32)
                let u_rr: f32 = film_camera.rng_uniform_f32(rng)
                if !(u_rr >= q) {
                    exit_loop = 0
                    break
                }
                let omq: f32 = 1.0 as f32 - q
                if !(omq > 0.0 as f32) {
                    exit_loop = 0
                    break
                }
                let pdf_rr: f32 = pdf_cur * omq
                pdf_m0 = pdf_rr
            } else {
                pdf_m0 = pdf_cur
            }
        } else {
            pdf_m0 = pdf_cur
        }
        let wz: f32 = w.z
        if !(wz < 0.0 as f32 || wz > 0.0 as f32) {
            exit_loop = 0
            break
        }
        var z_if: f32 = 0.0
        var at_top_if: bool = false
        var f_if0: rec.F32x4 = rec.zero_f32x4()
        if has_alb {
            let u_exp: f32 = film_camera.rng_uniform_f32(rng)
            let awz: f32 = ffi.fabs_f32(wz)
            let dz: f32 = sampling.sample_exponential(u_exp, 1.0 as f32 / awz)
            let wz_pos: bool = wz > 0.0 as f32
            let zp_up: f32 = z + dz
            let zp: f32 = if wz_pos { zp_up } else { z - dz }
            if zp == z {
                exit_loop = 0
                break
            }
            let gt0: bool = zp > 0.0 as f32
            if gt0 && (zp < thickness) {
                let nw_m: rec.Vec3f = linalg_shims.vec3_neg(w)
                let upx: f32 = film_camera.rng_uniform_f32(rng)
                let upy: f32 = film_camera.rng_uniform_f32(rng)
                let upa: rec.Vec2f = rec.Vec2f { x: upx, y: 0.0 }
                let up: rec.Vec2f = vec.with_vec2f_1(upa, upy)
                let ps_pdf: f32 = scattering.hg_sample(nw_m, g, up, ps_wi_a)
                let ps_wi: rec.Vec3f = codec.read_vec3f(ps_wi_a)
                let ps_ok0: bool = ps_pdf > 0.0 as f32
                if !(ps_ok0 && (ps_wi.z < 0.0 as f32 || ps_wi.z > 0.0 as f32)) {
                    exit_loop = 0
                    break
                }
                let vpsp: rec.F32x4 = spec_splat(ps_pdf)
                let f_ms: rec.F32x4 = vec.fmul_f32x4(f_cur, vec.fmul_f32x4(albedo, vpsp))
                let pdf_ms: f32 = pdf_m0 * ps_pdf
                depth = depth_n
                f_cur = f_ms
                pdf_cur = pdf_ms
                z = zp
                w = ps_wi
                spec_p = false
                continue
            }
            let z_cl: f32 = if wz_pos { thickness } else { 0.0 as f32 }
            z_if = z_cl
            at_top_if = wz_pos
            f_if0 = f_cur
        } else {
            let at_top_abs: bool = !cur_top
            let z_abs: f32 = if at_top_abs { thickness } else { 0.0 as f32 }
            let tr_a: f32 = layer_tr(thickness, wz)
            let vtr_a: rec.F32x4 = spec_splat(tr_a)
            let f_abs: rec.F32x4 = vec.fmul_f32x4(f_cur, vtr_a)
            z_if = z_abs
            at_top_if = at_top_abs
            f_if0 = f_abs
        }
        let nw_if: rec.Vec3f = linalg_shims.vec3_neg(w)
        let uc_if: f32 = film_camera.rng_uniform_f32(rng)
        let uix: f32 = film_camera.rng_uniform_f32(rng)
        let uiy: f32 = film_camera.rng_uniform_f32(rng)
        let uia: rec.Vec2f = rec.Vec2f { x: uix, y: 0.0 }
        let ui: rec.Vec2f = vec.with_vec2f_1(uia, uiy)
        var bs_if: rec.BSDFSample = rec.zero_bsdfsample()
        if at_top_if {
            let bs_t: rec.BSDFSample = dielectric_sample_flags(nw_if, uc_if, ui, tr_top, eta_top, mode, 3)
            bs_if = bs_t
        } else {
            let bs_b: rec.BSDFSample = bottom_sample(nw_if, ui, is_cond, base_a, base_b, tr_bot)
            bs_if = bs_b
        }
        let bs_f: rec.F32x4 = bs_if.f
        bs_w = bs_if.wi
        let bs_p: f32 = bs_if.pdf
        let bs_fl: i32 = bs_if.flags
        bs_wz = bs_w.z
        let bs_blk: i32 = spectrum.spec_is_black(bs_f)
        let bs_ok0: bool = bs_blk == 0
        let bs_ok1: bool = bs_p > 0.0 as f32
        let bs_ok2: bool = bs_wz < 0.0 as f32 || bs_wz > 0.0 as f32
        if !((bs_ok0 && bs_ok1) && bs_ok2) {
            exit_loop = 0
            break
        }
        f_if = vec.fmul_f32x4(f_if0, bs_f)
        pdf_if = pdf_m0 * bs_p
        spec_if = spec_p && ((bs_fl & 4) != 0)
        if (bs_fl & 2) != 0 {
            exit_loop = 1
            break
        }
        let abswz: f32 = ffi.fabs_f32(bs_wz)
        let vabswz: rec.F32x4 = spec_splat(abswz)
        let f_if_r: rec.F32x4 = vec.fmul_f32x4(f_if, vabswz)
        depth = depth_n
        f_cur = f_if_r
        pdf_cur = pdf_if
        z = z_if
        cur_top = at_top_if
        w = bs_w
        spec_p = spec_if
    }
    if exit_loop == 0 {
        return rec.zero_bsdfsample()
    }
    let fl_rt: i32 = if (wo.z * bs_wz) > 0.0 as f32 { 1 } else { 2 }
    let fl_e: i32 = (fl_rt | (if spec_if { 4 } else { 0 })) | 8
    let nbs_w: rec.Vec3f = linalg_shims.vec3_neg(bs_w)
    let w_ret: rec.Vec3f = if flip { nbs_w } else { bs_w }
    let r0: rec.BSDFSample = vec.with_bsdfsample_0(rec.zero_bsdfsample(), f_if)
    let r1: rec.BSDFSample = vec.with_bsdfsample_1(r0, w_ret)
    let r2: rec.BSDFSample = vec.with_bsdfsample_2(r1, pdf_if)
    let r3: rec.BSDFSample = vec.with_bsdfsample_3(r2, fl_e)
    let r4: rec.BSDFSample = vec.with_bsdfsample_4(r3, 1.0 as f32)
    return r4
}

pub fn hair_sincos(x: f32) -> rec.F32F32Result {
    return ffi.lml_sampling_sincosf(x)
}

// Bounded reduction for Np. Sampled and evaluated azimuths are at most
// three full turns from the principal interval for p = 0, 1, 2.
fn hair_wrap_turn(v: rec.F32x4) -> rec.F32x4 {
    let pi: rec.F32x4 = spec_splat(3.1415927 as f32)
    let neg: rec.F32x4 = vec.fneg_f32x4(pi)
    let turn: rec.F32x4 = spec_splat(6.2831855 as f32)
    let hi: rec.Flagx4 = vec.ogt_f32x4_to_flagx4(v, pi)
    let v1: rec.F32x4 = vec.select_f32x4(hi, vec.fsub_f32x4(v, turn), v)
    let lo: rec.Flagx4 = vec.olt_f32x4_to_flagx4(v1, neg)
    let v2: rec.F32x4 = vec.select_f32x4(lo, vec.fadd_f32x4(v1, turn), v1)
    return v2
}

pub fn hair_np4(phi: f32, s: f32, mass: f32, go: f32, gt: f32) -> rec.F32x4 {
    let vgt: rec.F32x4 = spec_splat(gt)
    let offset: rec.F32x4 = spec_splat(2.0 as f32 * go)
    let angles: rec.F32x4 = vec.fmul_f32x4(vgt, rec.F32x4 { x: 0.0 as f32, y: 2.0 as f32, z: 4.0 as f32, w: 0.0 as f32 })
    let phip4: rec.F32x4 = vec.fadd_f32x4(vec.fsub_f32x4(angles, offset), rec.F32x4 { x: 0.0 as f32, y: 3.1415927 as f32, z: 6.2831855 as f32, w: 0.0 as f32 })
    let vphi: rec.F32x4 = spec_splat(phi)
    let dp0: rec.F32x4 = vec.fsub_f32x4(vphi, phip4)
    let adp: rec.F32x4 = ffi.fabs_v4f32(dp0)
    let fin4: rec.Flagx4 = vec.olt_f32x4_to_flagx4(adp, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) })
    let dp_s: rec.F32x4 = vec.select_f32x4(fin4, dp0, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let d1: rec.F32x4 = hair_wrap_turn(dp_s)
    let d2: rec.F32x4 = hair_wrap_turn(d1)
    let d_cl: rec.F32x4 = hair_wrap_turn(d2)
    let ax: rec.F32x4 = ffi.fabs_v4f32(d_cl)
    let nax: rec.F32x4 = vec.fneg_f32x4(ax)
    let vs: rec.F32x4 = spec_splat(s)
    let e4: rec.F32x4 = ffi.lml_exp4f(vec.fdiv_f32x4(nax, vs))
    let ope: rec.F32x4 = vec.fadd_f32x4(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, e4)
    let logistic: rec.F32x4 = vec.fdiv_f32x4(e4, vec.fmul_f32x4(vs, vec.fmul_f32x4(ope, ope)))
    let vmass: rec.F32x4 = spec_splat(mass)
    let r012: rec.F32x4 = vec.select_f32x4(fin4, vec.fdiv_f32x4(logistic, vmass), rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let res: rec.F32x4 = vec.with_f32x4_3(r012, 0.15915494 as f32)
    return res
}

pub fn hair_sigma_a_from_reflectance_fast(c: rec.F32x4, denom: f32) -> rec.F32x4 {
    let c_neg: rec.Flagx4 = vec.olt_f32x4_to_flagx4(c, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let c_zero: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(c, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let c_hi: rec.Flagx4 = vec.ole_f32x4_to_flagx4(c, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 })
    let cc0: rec.F32x4 = vec.select_f32x4(c_hi, c, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 })
    let cc1: rec.F32x4 = vec.select_f32x4(c_neg, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, cc0)
    let cc: rec.F32x4 = vec.select_f32x4(c_zero, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, cc1)
    let lg: rec.F32x4 = ffi.lml_log4f(cc)
    let vid: rec.F32x4 = spec_splat(denom)
    let t: rec.F32x4 = vec.fdiv_f32x4(lg, vid)
    let res1: rec.F32x4 = vec.select_f32x4(c_zero, rec.F32x4 { x: mem.f32_from_bits(0x7f800000), y: mem.f32_from_bits(0x7f800000), z: mem.f32_from_bits(0x7f800000), w: mem.f32_from_bits(0x7f800000) }, vec.fmul_f32x4(t, t))
    let res: rec.F32x4 = vec.select_f32x4(c_neg, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, res1)
    return res
}

pub fn hair_compute_ap(cto: f32, eta: f32, h: f32, sa: rec.F32x4, path_c: f32, ap4: usize) {
    let vnpath: rec.F32x4 = spec_splat(-path_c)
    let exp_arg0: rec.F32x4 = vec.fmul_f32x4(sa, vnpath)
    let sa_is_z: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(sa, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let vpc_is_z: rec.Flagx4 = rec.Flagx4 { x: (path_c == 0.0 as f32), y: false, z: false, w: false }
    let vpc_z4: rec.Flagx4 = vec.swizzle_flagx4_0_0_0_0(vpc_is_z, rec.zero_flagx4())
    let exp_arg: rec.F32x4 = vec.select_f32x4(vec.or_flagx4(sa_is_z, vpc_z4), rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, exp_arg0)
    let T: rec.F32x4 = ffi.lml_exp4f(exp_arg)
    let cgo: f32 = ffi.lml_safe_sqrtf(1.0 as f32 - (h * h))
    let f: f32 = scattering.fresnel_dielectric(cto * cgo, eta)
    let omf: f32 = 1.0 as f32 - f
    let omf2: f32 = omf * omf
    let vf: rec.F32x4 = spec_splat(f)
    let vomf2: rec.F32x4 = spec_splat(omf2)
    let v1: rec.F32x4 = spec_splat(1.0 as f32)
    let ap0: rec.F32x4 = vec.fadd_f32x4(vf, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let ap1: rec.F32x4 = vec.fmul_f32x4(vomf2, T)
    let tf: rec.F32x4 = vec.fmul_f32x4(T, vf)
    let ap2: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(ap1, T), vf)
    let omtf: rec.F32x4 = vec.fsub_f32x4(v1, tf)
    let ap3: rec.F32x4 = spectrum.spec_safe_div(vec.fmul_f32x4(vec.fmul_f32x4(ap2, vf), T), omtf)
    codec.write_f32x4(ap4, ap0)
    codec.write_f32x4(ap4 + 16, ap1)
    codec.write_f32x4(ap4 + 32, ap2)
    codec.write_f32x4(ap4 + 48, ap3)
}

pub fn hair_value(ap4: usize, mp4: rec.F32x4, np4: rec.F32x4, wiz: f32) -> rec.F32x4 {
    let ap0_v: rec.F32x4 = codec.read_f32x4(ap4)
    let ap1_v: rec.F32x4 = codec.read_f32x4(ap4 + 16)
    let ap2_v: rec.F32x4 = codec.read_f32x4(ap4 + 32)
    let ap3_v: rec.F32x4 = codec.read_f32x4(ap4 + 48)
    let m0: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(mp4, rec.zero_f32x4())
    let ma0: rec.F32x4 = vec.fmul_f32x4(m0, ap0_v)
    let n0: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(np4, rec.zero_f32x4())
    let t0: rec.F32x4 = vec.fmul_f32x4(ma0, n0)
    let m1: rec.F32x4 = vec.swizzle_f32x4_1_1_1_1(mp4, rec.zero_f32x4())
    let ma1: rec.F32x4 = vec.fmul_f32x4(m1, ap1_v)
    let n1: rec.F32x4 = vec.swizzle_f32x4_1_1_1_1(np4, rec.zero_f32x4())
    let t1: rec.F32x4 = vec.fmul_f32x4(ma1, n1)
    let m2: rec.F32x4 = vec.swizzle_f32x4_2_2_2_2(mp4, rec.zero_f32x4())
    let ma2: rec.F32x4 = vec.fmul_f32x4(m2, ap2_v)
    let n2: rec.F32x4 = vec.swizzle_f32x4_2_2_2_2(np4, rec.zero_f32x4())
    let t2: rec.F32x4 = vec.fmul_f32x4(ma2, n2)
    let m3: rec.F32x4 = vec.swizzle_f32x4_3_3_3_3(mp4, rec.zero_f32x4())
    let ma3: rec.F32x4 = vec.fmul_f32x4(m3, ap3_v)
    let twopi: rec.F32x4 = spec_splat(6.2831855 as f32)
    let t3: rec.F32x4 = vec.fdiv_f32x4(ma3, twopi)
    let sum: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(vec.fadd_f32x4(t0, t1), t2), t3)
    let abs: f32 = ffi.fabs_f32(wiz)
    let den: f32 = if abs > 0.0 as f32 { abs } else { 1.0 as f32 }
    let vden: rec.F32x4 = spec_splat(den)
    return vec.fdiv_f32x4(sum, vden)
}

pub fn mat_eval_albedo_r2(mp: usize, bflags: i32, lams: rec.F32x4) -> rec.F32x4 {
    let curve = material_curve(mp, 3)
    if curve != 0 {
        let low = ffi.maxnum_v4f32(spectrum.curve_sample(curve, lams), rec.zero_f32x4())
        return ffi.minnum_v4f32(low, spec_splat(1.0))
    }
    if (bflags & 4) != 0 {
        let poly: rec.F32x4 = codec.read_f32x4(mp + layout.PBRT_MATERIAL_BAKED2)
        let sb: rec.F32x4 = spectrum.rgb_poly4_eval(poly, lams)
        return sb
    }
    let rgb_a0: rec.Vec3f = codec.read_vec3f(mp + layout.PBRT_MATERIAL_RGB2)
    let sd_space: usize = material_rgb_space(mp, 0, -1, 2)
    let sd: rec.F32x4 = albedo_in_space(sd_space, rgb_a0, lams)
    return sd
}

// Evaluate each channel independently at the original, fractional wavelengths.
// This also handles mixed inputs (one named curve and one RGB spectrum).
pub fn material_curve(mp: usize, channel: i32) -> usize {
    var cur = mem.load_usize(mp + layout.PBRT_MATERIAL_SPECTRA)
    while cur != 0 {
        if mem.load_i32(cur + layout.PBRT_CURVE_CHANNEL) == channel {
            if mem.load_i32(cur + layout.PBRT_CURVE_COUNT) == 0 {
                return mem.load_usize(cur + layout.PBRT_CURVE_PAIRS)
            }
            return cur
        }
        cur = mem.load_usize(cur)
    }
    return 0
}

// Channels 0 and 1 are the two type-specific material inputs.
pub fn material_curve_or(mp: usize, channel: i32, lams: rec.F32x4, fallback: rec.F32x4) -> rec.F32x4 {
    let curve = material_curve(mp, channel)
    if curve == 0 {
        return fallback
    }
    return spectrum.curve_sample(curve, lams)
}

pub fn conductor_optical_constant(mp: usize, channel: i32, lams: rec.F32x4) -> rec.F32x4 {
    let is_eta: bool = channel == 0
    let tagp: usize = if is_eta { mp + layout.PBRT_MATERIAL_TEXTURE1 } else { mp + layout.PBRT_MATERIAL_TEXTURE2 }
    let tag: i32 = mem.load_i32(tagp)
    if tag >= -1 {
        let table = material_curve(mp, channel)
        if table != 0 {
            return spectrum.curve_sample(table, lams)
        }
        let rp: usize = if is_eta { mp + layout.PBRT_MATERIAL_RGB0 } else { mp + layout.PBRT_MATERIAL_RGB1 }
        let value: rec.Vec3f = codec.read_vec3f(rp)
        let cs: usize = material_rgb_space(mp, 0, -1, channel)
        let s: rec.F32x4 = unbounded_in_space(cs, value, lams)
        return s
    }
    let id: i32 = -2 - tag
    let v0: f32 = spectrum.named_spectrum_eval(id, lams.x)
    let v1: f32 = spectrum.named_spectrum_eval(id, lams.y)
    let v2: f32 = spectrum.named_spectrum_eval(id, lams.z)
    let v3: f32 = spectrum.named_spectrum_eval(id, lams.w)
    let a: rec.F32x4 = rec.F32x4 { x: v0, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.with_f32x4_1(a, v1)
    let c: rec.F32x4 = vec.with_f32x4_2(b, v2)
    let result: rec.F32x4 = vec.with_f32x4_3(c, v3)
    return result
}
