use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.diffuse
use formats.image
use numeric.animated
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.bvh
use render.bxdf
use render.env_map
use render.film_aux
use render.film_camera
use render.light_setup
use render.lights
use render.materials
use render.ray_interaction
use runtime.args_log
use scene.scene
use std.native as mem

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

fn bdpt_compute_splat_scale(sc: usize) -> rec.F32F32Result {
    let film: usize = sc + layout.PBRT_SCENE_FILM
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
    let splat_sc: f32 = if ca_ok { fa / ca } else { 1.0 as f32 }
    let inv_ok: bool = splat_sc > 0.0 as f32
    let inv_splat_sc: f32 = if inv_ok { 1.0 as f32 / splat_sc } else { 1.0 as f32 }
    let r0: rec.F32F32Result = rec.F32F32Result { a: splat_sc, b: 0.0 }
    let r1: rec.F32F32Result = vec.with_f32_f32_result_1(r0, inv_splat_sc)
    return r1
}

// NaN/Inf-safe clamped fptosi -> [0, max_v] (D3-H17)
fn bdpt_safe_fptosi_clamped(v: f32, max_v: i32) -> i32 {
    let hi: i32 = if max_v > 0 { max_v } else { 0 }
    let fin: bool = (v - v) == 0.0 as f32
    if !(fin && (v >= 0.0 as f32)) {
        return 0
    }
    if v >= hi as f32 {
        return hi
    }
    let iv: i32 = v as i32
    let iv1: i32 = if iv < 0 { 0 } else { iv }
    return if iv1 > hi { hi } else { iv1 }
}

// Veach shading-normal non-symmetry correction factor for TransportMode::Importance (D3-M1)
fn bdpt_correct_shading_normal(ng: rec.Vec3f, ns: rec.Vec3f, wo: rec.Vec3f, wi: rec.Vec3f, mode: i32) -> f32 {
    if mode == 0 {
        return 1.0 as f32
    }
    let wo_ns: f32 = linalg_shims.abs_dot_normal(wo, ns)
    let wi_ng: f32 = linalg_shims.abs_dot_normal(wi, ng)
    let wo_ng: f32 = linalg_shims.abs_dot_normal(wo, ng)
    let wi_ns: f32 = linalg_shims.abs_dot_normal(wi, ns)
    let den: f32 = wo_ng * wi_ns
    if !(den > 1.3552527e-20 as f32) {
        return 0.0 as f32
    }
    let q: f32 = (wo_ns * wi_ng) / den
    let r: f32 = if (q - q) == 0.0 as f32 { q } else { 0.0 as f32 }
    return r
}

pub fn mat_is_delta(mats: usize, mat_id: i32) -> i32 {
    let r: i32 = bxdf.mat_is_pure_delta(mats, 2147483647, mat_id)
    return r
}

fn bsdf_f_mode(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo: rec.Vec3f, wi: rec.Vec3f, lams: rec.F32x4, mode: i32) -> rec.F32x4 {
    let p0: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let r: rec.F32x4 = bxdf.bsdf_f_full(mats, mat_id, textures, p0, 0, ns, dpdu, uv, wo, wi, lams, mode)
    return r
}

fn bsdf_sample_mode(mats: usize, mat_id: i32, textures: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo: rec.Vec3f, uc: f32, u: rec.Vec2f, lams: rec.F32x4, mode: i32) -> rec.BSDFSample {
    let p0: rec.Vec3f = linalg_shims.vec3_make(uv.x, uv.y, 0.0 as f32)
    let bs: rec.BSDFSample = bxdf.bsdf_sample_full(mats, mat_id, textures, p0, 0, ns, dpdu, uv, wo, uc, u, lams, mode)
    return bs
}

// v4 computes the cone from the full raster, not the cropped sample bounds.
fn perspective_cos_width(film: usize, th: f32, sx0: f32, sx1: f32, sy0: f32, sy1: f32, rxf: f32, ryf: f32) -> f32 {
    let rx: f32 = mem.load_f32(film + layout.PBRT_FILM_PIXEL_FILTER + layout.PBRT_FILTER_RADIUS_X)
    let ry: f32 = mem.load_f32(film + layout.PBRT_FILM_PIXEL_FILTER + layout.PBRT_FILTER_RADIUS_Y)
    let x: f32 = -rx
    let corner: rec.Vec3f = film_camera.perspective_direction(th, sx0, sx1, sy0, sy1, rxf, ryf, x, -ry)
    return corner.z
}

// FilmBase::SampleBounds is inclusive: filter footprints centered outside
// the crop can still reach the first/last pixel. We and PDF_We must agree.
fn bdpt_in_sample_bounds(film: usize, x: f32, y: f32) -> bool {
    let b: rec.F32x4 = film_camera.film_sample_bounds(film)
    let lo: rec.F32x2 = vec.swizzle_f32x4_0_1(b, rec.zero_f32x4())
    let hi: rec.F32x2 = vec.swizzle_f32x4_2_3(b, rec.zero_f32x4())
    let p0: rec.F32x2 = rec.F32x2 { x, y: 0.0 }
    let p: rec.F32x2 = vec.with_f32x2_1(p0, y)
    let ge: rec.Flagx2 = vec.oge_f32x2_to_flagx2(p, lo)
    let inside: rec.Flagx2 = vec.and_flagx2(ge, vec.ole_f32x2_to_flagx2(p, hi))
    return inside.x && inside.y
}

pub fn bdpt_camera_we(cam: usize, film: usize, time: f32, ro: rec.Vec3f, rd: rec.Vec3f, out_praster: usize) -> f32 {
    if cam == 0 {
        return 0.0 as f32
    }
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let f1 = animated.transform_at(cam, time, frame)
    let f2: usize = cam + layout.PBRT_CAMERA_FOV
    let f3: usize = cam + layout.PBRT_CAMERA_TAN_HALF_FOV
    let f4: usize = cam + layout.PBRT_CAMERA_SCREEN_X0
    let f5: usize = cam + layout.PBRT_CAMERA_SCREEN_X1
    let f6: usize = cam + layout.PBRT_CAMERA_SCREEN_Y0
    let f7: usize = cam + layout.PBRT_CAMERA_SCREEN_Y1
    let f8: usize = cam + layout.PBRT_CAMERA_LENS_RADIUS
    let f9: usize = cam + layout.PBRT_CAMERA_FOCAL_DISTANCE
    let kind: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
    let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let rx_bad: bool = rx <= 0
    if rx_bad || (ry <= 0) {
        return 0.0 as f32
    }
    let m_p: usize = f1 + layout.TRANSFORM_MATRIX
    let mi_p: usize = f1 + layout.TRANSFORM_INVERSE
    let rxf: f32 = rx as f32
    let ryf: f32 = ry as f32
    match kind {
        0 => {
            let zvec: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
            let fwd: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, zvec)
            let cos_t: f32 = linalg_shims.vec3_dot(rd, fwd)
            let th: f32 = mem.load_f32(f3)
            let sx0: f32 = mem.load_f32(f4)
            let sx1: f32 = mem.load_f32(f5)
            let sy0: f32 = mem.load_f32(f6)
            let sy1: f32 = mem.load_f32(f7)
            let width: f32 = perspective_cos_width(film, th, sx0, sx1, sy0, sy1, rxf, ryf)
            if !(cos_t > width) {
                return 0.0 as f32
            }
            let lr: f32 = mem.load_f32(f8)
            let fd: f32 = mem.load_f32(f9)
            let ath: f32 = ffi.fabs_f32(th)
            let th_bad: bool = !(ath > 1e-12 as f32)
            let dx_s: f32 = sx1 - sx0
            let dy_s: f32 = sy1 - sy0
            let sw_a: f32 = ffi.fabs_f32(dx_s * dy_s)
            let sw_bad: bool = !(sw_a > 0.0 as f32)
            let has_l: bool = lr > 0.0 as f32
            let fd_b: bool = has_l && !(fd > 0.0 as f32)
            if (th_bad || sw_bad) || fd_b {
                return 0.0 as f32
            }
            let z_foc: f32 = if has_l { fd } else { 1.0 as f32 }
            let step: rec.Vec3f = linalg_shims.vec3_scale(rd, z_foc / cos_t)
            let pf_w: rec.Vec3f = linalg_shims.vec3_add(ro, step)
            let pf_c = linalg_shims.mat4_apply_inverse_point(mi_p, pf_w)
            let pcz: f32 = pf_c.z
            if !(pcz > 0.0 as f32) {
                return 0.0 as f32
            }
            let den: f32 = pcz * th
            let sx: f32 = pf_c.x / den
            let sy: f32 = pf_c.y / den
            let num_x: f32 = sx - sx0
            let num_y: f32 = sy1 - sy
            let nx: f32 = num_x / dx_s
            let ny: f32 = num_y / dy_s
            let px: f32 = nx * rxf
            let py: f32 = ny * ryf
            if out_praster != 0 {
                let pr0: rec.Vec2f = rec.Vec2f { x: px, y: 0.0 }
                let pr1: rec.Vec2f = vec.with_vec2f_1(pr0, py)
                codec.write_vec2f(out_praster, pr1)
            }
            let in_b: bool = bdpt_in_sample_bounds(film, px, py)
            if !in_b {
                return 0.0 as f32
            }
            let A: f32 = sw_a * (th * th)
            let lens_area: f32 = if has_l { 3.1415927 as f32 * (lr * lr) } else { 1.0 as f32 }
            let c2: f32 = cos_t * cos_t
            let c4: f32 = c2 * c2
            let d1: f32 = (A * lens_area) * c4
            let d1_b: bool = !(d1 > 0.0 as f32)
            let we: f32 = if d1_b { 0.0 as f32 } else { 1.0 as f32 / d1 }
            return we
        }
        1 => {
            let zv_o: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
            let fwd_o0: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, zv_o)
            let fwd_o: rec.Vec3f = linalg_shims.vec3_normalize(fwd_o0)
            let cos_o: f32 = linalg_shims.vec3_dot(rd, fwd_o)
            let sx0_o: f32 = mem.load_f32(f4)
            let sx1_o: f32 = mem.load_f32(f5)
            let sy0_o: f32 = mem.load_f32(f6)
            let sy1_o: f32 = mem.load_f32(f7)
            let lr_o: f32 = mem.load_f32(f8)
            let fd_o: f32 = mem.load_f32(f9)
            let dx_o: f32 = sx1_o - sx0_o
            let dy_o: f32 = sy1_o - sy0_o
            let a_o: f32 = ffi.fabs_f32(dx_o * dy_o)
            if !(a_o > 0.0 as f32) {
                return 0.0 as f32
            }
            if !(lr_o > 0.0 as f32) {
                if !(cos_o >= 0.999 as f32) {
                    return 0.0 as f32
                }
                let ro_co: rec.Vec3f = linalg_shims.mat4_apply_point(mi_p, ro)
                let nx_op1: f32 = (ro_co.x - sx0_o) / dx_o
                let ny_op1: f32 = (sy1_o - ro_co.y) / dy_o
                let px_op: f32 = nx_op1 * rxf
                let py_op: f32 = ny_op1 * ryf
                if out_praster != 0 {
                    let prop0: rec.Vec2f = rec.Vec2f { x: px_op, y: 0.0 }
                    let prop1: rec.Vec2f = vec.with_vec2f_1(prop0, py_op)
                    codec.write_vec2f(out_praster, prop1)
                }
                let gx_op: bool = px_op >= 0.0 as f32
                let lx_op: bool = px_op < rxf
                let gy_op: bool = py_op >= 0.0 as f32
                let ly_op: bool = py_op < ryf
                let okx_op: bool = gx_op && lx_op
                return if okx_op && (gy_op && ly_op) { 1.0 as f32 / a_o } else { 0.0 as f32 }
            }
            let beh_od: bool = !(cos_o > 1e-6 as f32)
            if beh_od || !(fd_o > 0.0 as f32) {
                return 0.0 as f32
            }
            let st_od: rec.Vec3f = linalg_shims.vec3_scale(rd, fd_o / cos_o)
            let pfw_od: rec.Vec3f = linalg_shims.vec3_add(ro, st_od)
            let pfc_od: rec.Vec3f = linalg_shims.mat4_apply_point(mi_p, pfw_od)
            let nx_od0: f32 = pfc_od.x - sx0_o
            let ny_od0: f32 = sy1_o - pfc_od.y
            let nx_od: f32 = nx_od0 / dx_o
            let ny_od: f32 = ny_od0 / dy_o
            let px_od: f32 = nx_od * rxf
            let py_od: f32 = ny_od * ryf
            if out_praster != 0 {
                let prod0: rec.Vec2f = rec.Vec2f { x: px_od, y: 0.0 }
                let prod1: rec.Vec2f = vec.with_vec2f_1(prod0, py_od)
                codec.write_vec2f(out_praster, prod1)
            }
            let gx_od: bool = px_od >= 0.0 as f32
            let lx_od: bool = px_od < rxf
            let gy_od: bool = py_od >= 0.0 as f32
            let ly_od: bool = py_od < ryf
            let okx_od: bool = gx_od && lx_od
            if !(okx_od && (gy_od && ly_od)) {
                return 0.0 as f32
            }
            let la_o: f32 = 3.1415927 as f32 * (lr_o * lr_o)
            let c2_o: f32 = cos_o * cos_o
            let c4_o: f32 = c2_o * c2_o
            let fd2_o: f32 = fd_o * fd_o
            let den_o1: f32 = (a_o * la_o) * c4_o
            let den_ob: bool = !(den_o1 > 0.0 as f32)
            let we_od: f32 = if den_ob { 0.0 as f32 } else { fd2_o / den_o1 }
            return we_od
        }
        2 => {
            let wc_s0: rec.Vec3f = linalg_shims.mat4_apply_vec(mi_p, rd)
            let wc_sl2: f32 = linalg_shims.vec3_len_sq(wc_s0)
            if !(wc_sl2 > 0.0 as f32) {
                return 0.0 as f32
            }
            let wc_s: rec.Vec3f = linalg_shims.vec3_normalize(wc_s0)
            let fov_s: f32 = mem.load_f32(f2)
            var nx_s: f32 = 0.0
            var ny_s: f32 = 0.0
            var we_s: f32 = 0.0
            if fov_s < 0.0 as f32 {
                let wx_r: f32 = wc_s.x
                let wz_r: f32 = wc_s.z
                let wy_r: f32 = float_bits.clampf(wc_s.y, -1.0 as f32, 1.0 as f32)
                let st2_0: f32 = 1.0 as f32 - (wy_r * wy_r)
                let st2: f32 = if st2_0 > 0.0 as f32 { st2_0 } else { 0.0 as f32 }
                let sin_t: f32 = ffi.sqrt_f32(st2)
                if !(sin_t > 1e-6 as f32) {
                    return 0.0 as f32
                }
                let th_r: f32 = ffi.lml_acosf(wy_r)
                let ph_r0: f32 = ffi.lml_atan2f(wz_r, wx_r)
                let ph_neg: bool = ph_r0 < 0.0 as f32
                let ph_r: f32 = if ph_neg { ph_r0 + 6.2831855 as f32 } else { ph_r0 }
                let nx_r: f32 = ph_r * 0.15915494 as f32
                let ny_r: f32 = th_r * 0.31830987 as f32
                let we_r: f32 = 1.0 as f32 / (19.739208 as f32 * sin_t)
                nx_s = nx_r
                ny_s = ny_r
                we_s = we_r
            } else {
                let ea_v: rec.Vec3f = linalg_shims.vec3_make(wc_s.x, wc_s.z, wc_s.y)
                let uv_e: rec.Vec2f = lights.equal_area_sphere_to_square(ea_v)
                let nx_e: f32 = uv_e.x
                let ny_e: f32 = uv_e.y
                nx_s = nx_e
                ny_s = ny_e
                we_s = 0.07957747 as f32
            }
            let px_s0: f32 = nx_s * rxf
            let py_s0: f32 = ny_s * ryf
            let rx_m: f32 = rxf - 0.0001 as f32
            let ry_m: f32 = ryf - 0.0001 as f32
            let px_s1: f32 = if px_s0 > 0.0 as f32 { px_s0 } else { 0.0 as f32 }
            let px_s: f32 = if px_s1 < rx_m { px_s1 } else { rx_m }
            let py_s1: f32 = if py_s0 > 0.0 as f32 { py_s0 } else { 0.0 as f32 }
            let py_s: f32 = if py_s1 < ry_m { py_s1 } else { ry_m }
            if out_praster != 0 {
                let prs0: rec.Vec2f = rec.Vec2f { x: px_s, y: 0.0 }
                let prs1: rec.Vec2f = vec.with_vec2f_1(prs0, py_s)
                codec.write_vec2f(out_praster, prs1)
            }
            let we_out: f32 = if (we_s - we_s) == 0.0 as f32 { we_s } else { 0.0 as f32 }
            return we_out
        }
        _ => {
            return 0.0 as f32
        }
    }
}

pub fn bdpt_camera_pdf_we(cam: usize, film: usize, time: f32, ro: rec.Vec3f, rd: rec.Vec3f, out_pdf_pos: usize, out_pdf_dir: usize) {
    if cam != 0 {
        let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
        let f1 = animated.transform_at(cam, time, frame)
        let f2: usize = cam + layout.PBRT_CAMERA_FOV
        let f3: usize = cam + layout.PBRT_CAMERA_TAN_HALF_FOV
        let f4: usize = cam + layout.PBRT_CAMERA_SCREEN_X0
        let f5: usize = cam + layout.PBRT_CAMERA_SCREEN_X1
        let f6: usize = cam + layout.PBRT_CAMERA_SCREEN_Y0
        let f7: usize = cam + layout.PBRT_CAMERA_SCREEN_Y1
        let f8: usize = cam + layout.PBRT_CAMERA_LENS_RADIUS
        let f9: usize = cam + layout.PBRT_CAMERA_FOCAL_DISTANCE
        let kind: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
        let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
        let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
        let rx_bad: bool = rx <= 0
        if !(rx_bad || (ry <= 0)) {
            let m_p: usize = f1 + layout.TRANSFORM_MATRIX
            let mi_p: usize = f1 + layout.TRANSFORM_INVERSE
            let rxf: f32 = rx as f32
            let ryf: f32 = ry as f32
            match kind {
                0 => {
                    let zvec: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
                    let fwd: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, zvec)
                    let cos_t: f32 = linalg_shims.vec3_dot(rd, fwd)
                    let th: f32 = mem.load_f32(f3)
                    let sx0: f32 = mem.load_f32(f4)
                    let sx1: f32 = mem.load_f32(f5)
                    let sy0: f32 = mem.load_f32(f6)
                    let sy1: f32 = mem.load_f32(f7)
                    let width: f32 = perspective_cos_width(film, th, sx0, sx1, sy0, sy1, rxf, ryf)
                    if cos_t > width {
                        let lr: f32 = mem.load_f32(f8)
                        let fd: f32 = mem.load_f32(f9)
                        let ath: f32 = ffi.fabs_f32(th)
                        let th_bad: bool = !(ath > 1e-12 as f32)
                        let dx_s: f32 = sx1 - sx0
                        let dy_s: f32 = sy1 - sy0
                        let sw_a: f32 = ffi.fabs_f32(dx_s * dy_s)
                        let sw_bad: bool = !(sw_a > 0.0 as f32)
                        let has_l: bool = lr > 0.0 as f32
                        let fd_b: bool = has_l && !(fd > 0.0 as f32)
                        if !((th_bad || sw_bad) || fd_b) {
                            let z_foc: f32 = if has_l { fd } else { 1.0 as f32 }
                            let step: rec.Vec3f = linalg_shims.vec3_scale(rd, z_foc / cos_t)
                            let pf_w: rec.Vec3f = linalg_shims.vec3_add(ro, step)
                            let pf_c = linalg_shims.mat4_apply_inverse_point(mi_p, pf_w)
                            let pcz: f32 = pf_c.z
                            if pcz > 0.0 as f32 {
                                let den: f32 = pcz * th
                                let sx: f32 = pf_c.x / den
                                let sy: f32 = pf_c.y / den
                                let num_x: f32 = sx - sx0
                                let num_y: f32 = sy1 - sy
                                let nx: f32 = num_x / dx_s
                                let ny: f32 = num_y / dy_s
                                let px: f32 = nx * rxf
                                let in_b: bool = bdpt_in_sample_bounds(film, px, ny * ryf)
                                if in_b {
                                    let A: f32 = sw_a * (th * th)
                                    let lens_area: f32 = if has_l { 3.1415927 as f32 * (lr * lr) } else { 1.0 as f32 }
                                    let p_pos: f32 = 1.0 as f32 / lens_area
                                    let ac3: f32 = A * ((cos_t * cos_t) * cos_t)
                                    if ac3 > 0.0 as f32 {
                                        let p_dir: f32 = 1.0 as f32 / ac3
                                        mem.store_f32(out_pdf_pos, p_pos)
                                        mem.store_f32(out_pdf_dir, p_dir)
                                        return
                                    }
                                }
                            }
                        }
                    }
                }
                1 => {
                    let zv_o: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
                    let fwd_o0: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, zv_o)
                    let fwd_o: rec.Vec3f = linalg_shims.vec3_normalize(fwd_o0)
                    let cos_o: f32 = linalg_shims.vec3_dot(rd, fwd_o)
                    let sx0_o: f32 = mem.load_f32(f4)
                    let sx1_o: f32 = mem.load_f32(f5)
                    let sy0_o: f32 = mem.load_f32(f6)
                    let sy1_o: f32 = mem.load_f32(f7)
                    let lr_o: f32 = mem.load_f32(f8)
                    let fd_o: f32 = mem.load_f32(f9)
                    let dx_o: f32 = sx1_o - sx0_o
                    let dy_o: f32 = sy1_o - sy0_o
                    let a_o: f32 = ffi.fabs_f32(dx_o * dy_o)
                    if a_o > 0.0 as f32 {
                        if lr_o > 0.0 as f32 {
                            let beh_od: bool = !(cos_o > 1e-6 as f32)
                            if !(beh_od || !(fd_o > 0.0 as f32)) {
                                let st_od: rec.Vec3f = linalg_shims.vec3_scale(rd, fd_o / cos_o)
                                let pfw_od: rec.Vec3f = linalg_shims.vec3_add(ro, st_od)
                                let pfc_od: rec.Vec3f = linalg_shims.mat4_apply_point(mi_p, pfw_od)
                                let nx_od0: f32 = pfc_od.x - sx0_o
                                let ny_od0: f32 = sy1_o - pfc_od.y
                                let nx_od: f32 = nx_od0 / dx_o
                                let ny_od: f32 = ny_od0 / dy_o
                                let px_od: f32 = nx_od * rxf
                                let py_od: f32 = ny_od * ryf
                                let gx_od: bool = px_od >= 0.0 as f32
                                let lx_od: bool = px_od < rxf
                                let gy_od: bool = py_od >= 0.0 as f32
                                let ly_od: bool = py_od < ryf
                                let okx_od: bool = gx_od && lx_od
                                if okx_od && (gy_od && ly_od) {
                                    let pp_od: f32 = 1.0 as f32 / (3.1415927 as f32 * (lr_o * lr_o))
                                    let c3_o: f32 = (cos_o * cos_o) * cos_o
                                    let fd2_o: f32 = fd_o * fd_o
                                    let pd_od: f32 = fd2_o / (a_o * c3_o)
                                    mem.store_f32(out_pdf_pos, pp_od)
                                    mem.store_f32(out_pdf_dir, pd_od)
                                    return
                                }
                            }
                        } else {
                            if cos_o >= 0.999 as f32 {
                                let ro_co: rec.Vec3f = linalg_shims.mat4_apply_point(mi_p, ro)
                                let nx_op0: f32 = ro_co.x - sx0_o
                                let ny_op0: f32 = sy1_o - ro_co.y
                                let nx_op: f32 = nx_op0 / dx_o
                                let ny_op: f32 = ny_op0 / dy_o
                                let px_op: f32 = nx_op * rxf
                                let py_op: f32 = ny_op * ryf
                                let gx_op: bool = px_op >= 0.0 as f32
                                let lx_op: bool = px_op < rxf
                                let gy_op: bool = py_op >= 0.0 as f32
                                let ly_op: bool = py_op < ryf
                                let okx_op: bool = gx_op && lx_op
                                if okx_op && (gy_op && ly_op) {
                                    mem.store_f32(out_pdf_pos, 1.0 as f32 / a_o)
                                    mem.store_f32(out_pdf_dir, 0.0 as f32)
                                    return
                                }
                            }
                        }
                    }
                }
                2 => {
                    let wc_s0: rec.Vec3f = linalg_shims.mat4_apply_vec(mi_p, rd)
                    let wc_sl2: f32 = linalg_shims.vec3_len_sq(wc_s0)
                    if wc_sl2 > 0.0 as f32 {
                        let wc_s: rec.Vec3f = linalg_shims.vec3_normalize(wc_s0)
                        let fov_s: f32 = mem.load_f32(f2)
                        if !(fov_s < 0.0 as f32) {
                            mem.store_f32(out_pdf_pos, 1.0 as f32)
                            mem.store_f32(out_pdf_dir, 0.07957747 as f32)
                            return
                        }
                        let wy_r: f32 = float_bits.clampf(wc_s.y, -1.0 as f32, 1.0 as f32)
                        let st2_0: f32 = 1.0 as f32 - (wy_r * wy_r)
                        let st2: f32 = if st2_0 > 0.0 as f32 { st2_0 } else { 0.0 as f32 }
                        let sin_t: f32 = ffi.sqrt_f32(st2)
                        if sin_t > 1e-6 as f32 {
                            let pd_r: f32 = 1.0 as f32 / (19.739208 as f32 * sin_t)
                            mem.store_f32(out_pdf_pos, 1.0 as f32)
                            mem.store_f32(out_pdf_dir, pd_r)
                            return
                        }
                    }
                }
                _ => {
                }
            }
        }
    }
    mem.store_f32(out_pdf_pos, 0.0 as f32)
    mem.store_f32(out_pdf_dir, 0.0 as f32)
}

pub fn bdpt_camera_sample_wi(cam: usize, film: usize, time: f32, ref_p: rec.Vec3f, u: rec.Vec2f, out_sample: usize) -> i32 {
    let pr_a: usize = mem.stack(layout.VEC2F_SIZE, 4)
    if cam == 0 {
        return 0
    }
    var visit_k_lens_disk: bool = false
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let f1 = animated.transform_at(cam, time, frame)
    let m_p: usize = f1 + layout.TRANSFORM_MATRIX
    let mi_p: usize = f1 + layout.TRANSFORM_INVERSE
    let kind: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
    let lr: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let has_l: bool = lr > 0.0 as f32
    var we_f: f32 = 0.0
    var wi_f: rec.Vec3f = rec.zero_vec3f()
    var pdf_f: f32 = 0.0
    var plw_f: rec.Vec3f = rec.zero_vec3f()
    var nl_f: rec.Vec3f = rec.zero_vec3f()
    match kind {
        0 => {
            visit_k_lens_disk = true
        }
        1 => {
            if has_l {
                visit_k_lens_disk = true
            } else {
                let ref_c: rec.Vec3f = linalg_shims.mat4_apply_point(mi_p, ref_p)
                let rcx: f32 = ref_c.x
                let rcy: f32 = ref_c.y
                if !(ref_c.z > 1e-6 as f32) {
                    return 0
                }
                let plc_o: rec.Vec3f = linalg_shims.vec3_make(rcx, rcy, 0.0 as f32)
                let plw_o: rec.Vec3f = linalg_shims.mat4_apply_point(m_p, plc_o)
                let zv_o: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
                let nl_o0: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, zv_o)
                let nl_o: rec.Vec3f = linalg_shims.vec3_normalize(nl_o0)
                let dv_o: rec.Vec3f = linalg_shims.vec3_sub(plw_o, ref_p)
                let d2_o: f32 = linalg_shims.vec3_len_sq(dv_o)
                if !(d2_o > 0.0 as f32) {
                    return 0
                }
                let wi_o: rec.Vec3f = linalg_shims.vec3_normalize(dv_o)
                let nwi_o: rec.Vec3f = linalg_shims.vec3_neg(wi_o)
                let we_o: f32 = bdpt_camera_we(cam, film, time, plw_o, nwi_o, pr_a)
                if !(we_o > 0.0 as f32) {
                    return 0
                }
                we_f = we_o
                wi_f = wi_o
                pdf_f = 1.0 as f32
                plw_f = plw_o
                nl_f = nl_o
            }
        }
        2 => {
            let plw_s: rec.Vec3f = linalg_shims.mat4_apply_point(m_p, rec.zero_vec3f())
            let dv_s: rec.Vec3f = linalg_shims.vec3_sub(plw_s, ref_p)
            let d2_s: f32 = linalg_shims.vec3_len_sq(dv_s)
            if !(d2_s > 0.0 as f32) {
                return 0
            }
            let wi_s: rec.Vec3f = linalg_shims.vec3_normalize(dv_s)
            let nwi_s: rec.Vec3f = linalg_shims.vec3_neg(wi_s)
            let we_s: f32 = bdpt_camera_we(cam, film, time, plw_s, nwi_s, pr_a)
            if !(we_s > 0.0 as f32) {
                return 0
            }
            we_f = we_s
            wi_f = wi_s
            pdf_f = d2_s
            plw_f = plw_s
            nl_f = nwi_s
        }
        _ => {
            return 0
        }
    }
    if visit_k_lens_disk {
        let dsk: rec.Vec2f = sampling.sample_uniform_disk_concentric(u)
        let lr_eff: f32 = if has_l { lr } else { 0.0 as f32 }
        let lx: f32 = dsk.x * lr_eff
        let pl_c: rec.Vec3f = linalg_shims.vec3_make(lx, dsk.y * lr_eff, 0.0 as f32)
        let pl_w: rec.Vec3f = linalg_shims.mat4_apply_point(m_p, pl_c)
        let zvec: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
        let nl: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, zvec)
        let dv: rec.Vec3f = linalg_shims.vec3_sub(pl_w, ref_p)
        let d2: f32 = linalg_shims.vec3_len_sq(dv)
        if !(d2 > 0.0 as f32) {
            return 0
        }
        let wi: rec.Vec3f = linalg_shims.vec3_normalize(dv)
        let ac: f32 = linalg_shims.abs_dot_normal(nl, wi)
        if !(ac > 0.0 as f32) {
            return 0
        }
        let lens_area: f32 = if has_l { 3.1415927 as f32 * (lr * lr) } else { 1.0 as f32 }
        let pdf: f32 = d2 / (ac * lens_area)
        let nwi: rec.Vec3f = linalg_shims.vec3_neg(wi)
        let we: f32 = bdpt_camera_we(cam, film, time, pl_w, nwi, pr_a)
        if !(we > 0.0 as f32) {
            return 0
        }
        we_f = we
        wi_f = wi
        pdf_f = pdf
        plw_f = pl_w
        nl_f = nl
    }
    let pr: rec.Vec2f = codec.read_vec2f(pr_a)
    mem.store_f32(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT, we_f)
    codec.write_vec3f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_WI, wi_f)
    mem.store_f32(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_PDF, pdf_f)
    codec.write_vec2f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_RASTER, pr)
    codec.write_vec3f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_LENS, plw_f)
    codec.write_vec3f(out_sample + layout.BDPT_CAMERA_WI_SAMPLE_LENS_NORMAL, nl_f)
    return 1
}

fn light_is_infinite(light: usize) -> i32 {
    let k: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let k2: bool = k == 2
    let k4: bool = k == 4
    let k5: bool = k == 5
    let k8: bool = k == 8
    let a: bool = k2 || k4
    return (a || (k5 || k8)) as i32
}

fn bdpt_img_le_uv(img: usize, scale: f32, uv: rec.Vec2f, lams: rec.F32x4) -> rec.F32x4 {
    if img == 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let wb: bool = w <= 0
    if wb || (h <= 0) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let xf: f32 = uv.x * w as f32
    let yf: f32 = uv.y * h as f32
    let xfl: f32 = ffi.floor_f32(xf)
    let yfl: f32 = ffi.floor_f32(yf)
    let wm1: i32 = w - 1
    let hm1: i32 = h - 1
    let ix: i32 = bdpt_safe_fptosi_clamped(xfl, wm1)
    let iy: i32 = bdpt_safe_fptosi_clamped(yfl, hm1)
    let r0: f32 = ffi.lml_img_get_channel(img, ix, iy, 0, 3)
    let g0: f32 = ffi.lml_img_get_channel(img, ix, iy, 1, 3)
    let b0: f32 = ffi.lml_img_get_channel(img, ix, iy, 2, 3)
    let r_p: bool = r0 > 0.0 as f32
    let g_p: bool = g0 > 0.0 as f32
    let b_p: bool = b0 > 0.0 as f32
    let r: f32 = if r_p { r0 } else { 0.0 as f32 }
    let g: f32 = if g_p { g0 } else { 0.0 as f32 }
    let b: f32 = if b_p { b0 } else { 0.0 as f32 }
    let rgb: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
    let spec: rec.F32x4 = lights.image_illuminant(img, rgb, lams)
    let vs: rec.F32x4 = splat4(scale)
    return vec.fmul_f32x4(spec, vs)
}

pub fn light_sample_le(light: usize, meshes: usize, u1: rec.Vec2f, u2: rec.Vec2f, u_tri: f32, lams: rec.F32x4, out_s: usize) -> i32 {
    var visit_sky_disk: bool = false
    var visit_store_out: bool = false
    let out_err: usize = out_s + layout.LIGHT_LE_SAMPLE_POSITION_ERROR
    codec.write_vec3f(out_err, rec.zero_vec3f())
    let pt_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let pn_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let uv_a: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let map_pdf: usize = mem.stack(4, 4)
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f4: usize = light + layout.PBRT_LIGHT_POSITION_OR_DIRECTION
    let f5: usize = light + layout.PBRT_LIGHT_DIRECTION
    let f6: usize = light + layout.PBRT_LIGHT_P0
    let f7: usize = light + layout.PBRT_LIGHT_P1
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f11: usize = light + layout.PBRT_LIGHT_AUX
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let f14: usize = light + layout.PBRT_LIGHT_SCENE_CENTER
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    let rgb: rec.Vec3f = codec.read_vec3f(light + layout.PBRT_LIGHT_RGB)
    let scale: f32 = mem.load_f32(light + layout.PBRT_LIGHT_SCALE)
    var out_L: rec.F32x4 = rec.zero_f32x4()
    var out_p: rec.Vec3f = rec.zero_vec3f()
    var out_d: rec.Vec3f = rec.zero_vec3f()
    var out_n: rec.Vec3f = rec.zero_vec3f()
    var out_pp: f32 = 0.0
    var out_pd: f32 = 0.0
    var out_hn: i32 = 0
    var out_uv: rec.Vec2f = rec.zero_vec2f()
    var dir_u: rec.Vec3f = rec.zero_vec3f()
    var L_u: rec.F32x4 = rec.zero_f32x4()
    var pdir_u: f32 = 0.0
    match kind {
        0 => {
            let pos_p: rec.Vec3f = codec.read_vec3f(f4)
            let dir_p: rec.Vec3f = sampling.sample_uniform_sphere(u1)
            let spec_p: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let vsc_p: rec.F32x4 = splat4(scale)
            let L_p: rec.F32x4 = vec.fmul_f32x4(spec_p, vsc_p)
            out_L = L_p
            out_p = pos_p
            out_d = dir_p
            out_n = rec.zero_vec3f()
            out_pp = 1.0 as f32
            out_pd = 0.07957747 as f32
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        1 => {
            let pos_s: rec.Vec3f = codec.read_vec3f(f4)
            let ax_s: rec.Vec3f = codec.read_vec3f(f5)
            let ctot_s: f32 = mem.load_f32(f6)
            let cfall_s: f32 = mem.load_f32(f7)
            let wl_s: rec.Vec3f = sampling.sample_uniform_cone(u1, ctot_s)
            let pdir_s: f32 = sampling.uniform_cone_pdf(ctot_s)
            let fr_s: rec.Frame = linalg_shims.frame_from_unit_z(ax_s)
            let dir_s: rec.Vec3f = linalg_shims.frame_from_local(fr_s, wl_s)
            let ct_s: f32 = wl_s.z
            let in_c: bool = ct_s >= cfall_s
            let nf_s: f32 = ct_s - ctot_s
            let df_s: f32 = cfall_s - ctot_s
            let dz_s: bool = df_s <= 0.0 as f32
            let t1_s: f32 = if dz_s { 1.0 as f32 } else { nf_s / df_s }
            let t_s: f32 = float_bits.clampf(t1_s, 0.0 as f32, 1.0 as f32)
            let t2_s: f32 = t_s * t_s
            let fall_s: f32 = if in_c { 1.0 as f32 } else { t2_s * (3.0 as f32 - (2.0 as f32 * t_s)) }
            let spec_s: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let vsf_s: rec.F32x4 = splat4(scale * fall_s)
            let L_s: rec.F32x4 = vec.fmul_f32x4(spec_s, vsf_s)
            out_L = L_s
            out_p = pos_s
            out_d = dir_s
            out_n = rec.zero_vec3f()
            out_pp = 1.0 as f32
            out_pd = pdir_s
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        2 => {
            let wi_d: rec.Vec3f = codec.read_vec3f(f4)
            let rad_d0: f32 = mem.load_f32(f6)
            let rad_d: f32 = if rad_d0 > 0.0001 as f32 { rad_d0 } else { 1.0 as f32 }
            let ctr_d: rec.Vec3f = codec.read_vec3f(f14)
            let fr_d: rec.Frame = linalg_shims.frame_from_unit_z(wi_d)
            let cd_d: rec.Vec2f = sampling.sample_uniform_disk_concentric(u1)
            let dl_d: rec.Vec3f = linalg_shims.vec3_make(cd_d.x, cd_d.y, 0.0 as f32)
            let dw_d: rec.Vec3f = linalg_shims.frame_from_local(fr_d, dl_d)
            let off1_d: rec.Vec3f = linalg_shims.vec3_scale(dw_d, rad_d)
            let pdisk_d: rec.Vec3f = linalg_shims.vec3_add(ctr_d, off1_d)
            let off2_d: rec.Vec3f = linalg_shims.vec3_scale(wi_d, rad_d)
            let pos_d: rec.Vec3f = linalg_shims.vec3_add(pdisk_d, off2_d)
            let dir_d: rec.Vec3f = linalg_shims.vec3_neg(wi_d)
            let ppos_d: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad_d * rad_d))
            let spec_d: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let vsc_d: rec.F32x4 = splat4(scale)
            let L_d: rec.F32x4 = vec.fmul_f32x4(spec_d, vsc_d)
            out_L = L_d
            out_p = pos_d
            out_d = dir_d
            out_n = rec.zero_vec3f()
            out_pp = ppos_d
            out_pd = 1.0 as f32
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        3 => {
            let ts_raw: i32 = mem.load_i32(f9)
            let ts_a: i32 = ts_raw & 1
            let tot_a: f32 = lights.area_sample_position(light, meshes, u1, u_tri, pt_a, pn_a, out_err, uv_a)
            if tot_a > 0.0 as f32 {
                let pl_a: rec.Vec3f = codec.read_vec3f(pt_a)
                let nl_a: rec.Vec3f = codec.read_vec3f(pn_a)
                let ppos_a: f32 = 1.0 as f32 / tot_a
                var wl_a: rec.Vec3f = rec.zero_vec3f()
                var pdir_a: f32 = 0.0
                if ts_a != 0 {
                    let u2x: f32 = u2.x
                    let lt_h: bool = u2x < 0.5 as f32
                    let r_lo0: f32 = u2x * 2.0 as f32
                    let rx_raw: f32 = if lt_h { r_lo0 } else { (u2x - 0.5 as f32) * 2.0 as f32 }
                    let rx_cl: f32 = if rx_raw < 0.99999994 as f32 { rx_raw } else { 0.99999994 as f32 }
                    let u2_r0: rec.Vec2f = rec.Vec2f { x: rx_cl, y: 0.0 }
                    let u2_r: rec.Vec2f = vec.with_vec2f_1(u2_r0, u2.y)
                    let wl_20: rec.Vec3f = sampling.sample_cosine_hemisphere(u2_r)
                    let w2z: f32 = wl_20.z
                    let w2zf: f32 = if lt_h { w2z } else { -w2z }
                    let wl_2: rec.Vec3f = linalg_shims.vec3_make(wl_20.x, wl_20.y, w2zf)
                    let pd_20: f32 = sampling.cosine_hemisphere_pdf(w2z)
                    let pd_2: f32 = pd_20 * 0.5 as f32
                    wl_a = wl_2
                    pdir_a = pd_2
                } else {
                    let wl_1: rec.Vec3f = sampling.sample_cosine_hemisphere(u2)
                    let pd_1: f32 = sampling.cosine_hemisphere_pdf(wl_1.z)
                    wl_a = wl_1
                    pdir_a = pd_1
                }
                if !(pdir_a <= 0.0 as f32) {
                    let fr_a: rec.Frame = linalg_shims.frame_from_unit_z(nl_a)
                    let dir_a: rec.Vec3f = linalg_shims.frame_from_local(fr_a, wl_a)
                    let uv_val: rec.Vec2f = codec.read_vec2f(uv_a)
                    let L_a: rec.F32x4 = lights.light_area_l(light, nl_a, uv_val, dir_a, lams)
                    out_L = L_a
                    out_p = pl_a
                    out_d = dir_a
                    out_n = nl_a
                    out_pp = ppos_a
                    out_pd = pdir_a
                    out_hn = 1
                    out_uv = uv_val
                    visit_store_out = true
                }
            }
        }
        4 => {
            let dir_ui: rec.Vec3f = sampling.sample_uniform_sphere(u1)
            let d_ui: rec.Vec3f = linalg_shims.vec3_neg(dir_ui)
            let l_ui: rec.F32x4 = lights.light_le(light, d_ui, lams)
            dir_u = dir_ui
            L_u = l_ui
            pdir_u = 0.07957747 as f32
            visit_sky_disk = true
        }
        5 => {
            let pc2_i: usize = mem.load_usize(f12)
            if pc2_i != 0 {
                let uv_i: rec.Vec2f = lights.pc2d_sample(pc2_i, u1, map_pdf)
                let mp_i: f32 = mem.load_f32(map_pdf)
                if !(mp_i <= 0.0 as f32) {
                    let wl_i: rec.Vec3f = env_map.equal_area_square_to_sphere(uv_i)
                    let wi_i: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_MATRIX, wl_i)
                    let dir_i: rec.Vec3f = linalg_shims.vec3_neg(wi_i)
                    let rad_i0: f32 = mem.load_f32(f6)
                    let rad_i: f32 = if rad_i0 > 0.0001 as f32 { rad_i0 } else { 1.0 as f32 }
                    let ctr_i: rec.Vec3f = codec.read_vec3f(f14)
                    let fr_i: rec.Frame = linalg_shims.frame_from_unit_z(wi_i)
                    let cd_i: rec.Vec2f = sampling.sample_uniform_disk_concentric(u2)
                    let dl_i: rec.Vec3f = linalg_shims.vec3_make(cd_i.x, cd_i.y, 0.0 as f32)
                    let dw_i: rec.Vec3f = linalg_shims.frame_from_local(fr_i, dl_i)
                    let off1_i: rec.Vec3f = linalg_shims.vec3_scale(dw_i, rad_i)
                    let pdisk_i: rec.Vec3f = linalg_shims.vec3_add(ctr_i, off1_i)
                    let off2_i: rec.Vec3f = linalg_shims.vec3_scale(wi_i, rad_i)
                    let pos_i: rec.Vec3f = linalg_shims.vec3_add(pdisk_i, off2_i)
                    let ppos_i: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad_i * rad_i))
                    let pdir_i: f32 = mp_i / 12.566371 as f32
                    let L_i: rec.F32x4 = lights.image_infinite_le_uv(light, pc2_i, uv_i, lams)
                    out_L = L_i
                    out_p = pos_i
                    out_d = dir_i
                    out_n = rec.zero_vec3f()
                    out_pp = ppos_i
                    out_pd = pdir_i
                    out_hn = 0
                    out_uv = rec.zero_vec2f()
                    visit_store_out = true
                }
            }
        }
        6 => {
            let img_pr: usize = mem.load_usize(f11)
            if img_pr != 0 {
                let pos_pr: rec.Vec3f = codec.read_vec3f(f4)
                let thf_pr: f32 = mem.load_f32(f6)
                let asp_pr: f32 = mem.load_f32(f7)
                if asp_pr > 0.0 as f32 {
                    let ag1_pr: bool = asp_pr > 1.0 as f32
                    let iasp_pr: f32 = 1.0 as f32 / asp_pr
                    let bx_pr: f32 = if ag1_pr { asp_pr } else { 1.0 as f32 }
                    let by_pr: f32 = if ag1_pr { 1.0 as f32 } else { iasp_pr }
                    let ab_pr: f32 = bx_pr * by_pr
                    let th2_pr: f32 = thf_pr * thf_pr
                    let az1_pr: f32 = (4.0 as f32 * ab_pr) * th2_pr
                    if az1_pr > 0.0 as f32 {
                        let sx0_pr: f32 = -1.0 as f32 + (2.0 as f32 * u1.x)
                        let sy0_pr: f32 = 1.0 as f32 + (-2.0 as f32 * u1.y)
                        let sx_pr: f32 = sx0_pr * bx_pr
                        let sy_pr: f32 = sy0_pr * by_pr
                        let dx_pr: f32 = sx_pr * thf_pr
                        let dl_pr: rec.Vec3f = linalg_shims.vec3_make(dx_pr, sy_pr * thf_pr, 1.0 as f32)
                        let wl_pr: rec.Vec3f = linalg_shims.vec3_normalize(dl_pr)
                        let ct_pr: f32 = wl_pr.z
                        let pd_den: f32 = az1_pr * ((ct_pr * ct_pr) * ct_pr)
                        if pd_den > 0.0 as f32 {
                            let pdir_pr: f32 = 1.0 as f32 / pd_den
                            let dir_pr0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_MATRIX, wl_pr)
                            let dir_pr: rec.Vec3f = linalg_shims.vec3_normalize(dir_pr0)
                            let L_pr: rec.F32x4 = bdpt_img_le_uv(img_pr, scale, u1, lams)
                            out_L = L_pr
                            out_p = pos_pr
                            out_d = dir_pr
                            out_n = rec.zero_vec3f()
                            out_pp = 1.0 as f32
                            out_pd = pdir_pr
                            out_hn = 0
                            out_uv = rec.zero_vec2f()
                            visit_store_out = true
                        }
                    }
                }
            }
        }
        7 => {
            var visit_lgn_const: bool = false
            let pos_gn: rec.Vec3f = codec.read_vec3f(f4)
            let dir_gn: rec.Vec3f = sampling.sample_uniform_sphere(u1)
            let img_gn: usize = mem.load_usize(f11)
            var gmult: f32 = 0.0
            if img_gn != 0 {
                let wl_gn0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, dir_gn)
                let wl_gn: rec.Vec3f = linalg_shims.vec3_normalize(wl_gn0)
                let uv_gn: rec.Vec2f = lights.equal_area_sphere_to_square(wl_gn)
                let wg: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_WIDTH)
                let hg: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_HEIGHT)
                let cg: i32 = mem.load_i32(img_gn + layout.PBRT_IMAGE_CHANNELS)
                let wgb: bool = wg <= 0
                if wgb || (hg <= 0) {
                    visit_lgn_const = true
                } else {
                    let xg0: f32 = uv_gn.x * wg as f32
                    let yg0: f32 = uv_gn.y * hg as f32
                    let xgf: f32 = ffi.floor_f32(xg0)
                    let ygf: f32 = ffi.floor_f32(yg0)
                    let wgm1: i32 = wg - 1
                    let hgm1: i32 = hg - 1
                    let ixg: i32 = bdpt_safe_fptosi_clamped(xgf, wgm1)
                    let iyg: i32 = bdpt_safe_fptosi_clamped(ygf, hgm1)
                    let gv0: f32 = ffi.lml_img_get_channel(img_gn, ixg, iyg, 0, 3)
                    if cg >= 3 {
                        let gv1: f32 = ffi.lml_img_get_channel(img_gn, ixg, iyg, 1, 3)
                        let gv2: f32 = ffi.lml_img_get_channel(img_gn, ixg, iyg, 2, 3)
                        let gv_avg: f32 = ((gv0 + gv1) + gv2) * 0.33333334 as f32
                        let gv_r: f32 = if gv_avg > 0.0 as f32 { gv_avg } else { 0.0 as f32 }
                        gmult = gv_r
                    } else {
                        let gv_g: f32 = if gv0 > 0.0 as f32 { gv0 } else { 0.0 as f32 }
                        gmult = gv_g
                    }
                }
            } else {
                visit_lgn_const = true
            }
            if visit_lgn_const {
                gmult = 1.0 as f32
            }
            let spec_gn: rec.F32x4 = lights.light_eval_illum4(light, rgb, lams)
            let vsc_gn: rec.F32x4 = splat4(scale * gmult)
            let L_gn: rec.F32x4 = vec.fmul_f32x4(spec_gn, vsc_gn)
            out_L = L_gn
            out_p = pos_gn
            out_d = dir_gn
            out_n = rec.zero_vec3f()
            out_pp = 1.0 as f32
            out_pd = 0.07957747 as f32
            out_hn = 0
            out_uv = rec.zero_vec2f()
            visit_store_out = true
        }
        8 => {
            let ps: rec.LightLiSample = lights.portal_sample(light, rec.zero_vec3f(), u1, lams, true)
            let pd_portal: f32 = ps.pdf
            let dir_ptl: rec.Vec3f = linalg_shims.vec3_neg(ps.wi)
            let l_ptl: rec.F32x4 = ps.radiance
            if pd_portal > 0.0 as f32 {
                dir_u = dir_ptl
                L_u = l_ptl
                pdir_u = pd_portal
                visit_sky_disk = true
            }
        }
        _ => {
        }
    }
    if visit_sky_disk {
        let rad_u0: f32 = mem.load_f32(f6)
        let rad_u: f32 = if rad_u0 > 0.0001 as f32 { rad_u0 } else { 1.0 as f32 }
        let ctr_u: rec.Vec3f = codec.read_vec3f(f14)
        let ndir_u: rec.Vec3f = linalg_shims.vec3_neg(dir_u)
        let fr_u: rec.Frame = linalg_shims.frame_from_unit_z(ndir_u)
        let cd_u: rec.Vec2f = sampling.sample_uniform_disk_concentric(u2)
        let dl_u: rec.Vec3f = linalg_shims.vec3_make(cd_u.x, cd_u.y, 0.0 as f32)
        let dw_u: rec.Vec3f = linalg_shims.frame_from_local(fr_u, dl_u)
        let off1_u: rec.Vec3f = linalg_shims.vec3_scale(dw_u, rad_u)
        let pdisk_u: rec.Vec3f = linalg_shims.vec3_add(ctr_u, off1_u)
        let off2_u: rec.Vec3f = linalg_shims.vec3_scale(ndir_u, rad_u)
        let pos_u: rec.Vec3f = linalg_shims.vec3_add(pdisk_u, off2_u)
        let ppos_u: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad_u * rad_u))
        out_L = L_u
        out_p = pos_u
        out_d = dir_u
        out_n = rec.zero_vec3f()
        out_pp = ppos_u
        out_pd = pdir_u
        out_hn = 0
        out_uv = rec.zero_vec2f()
        visit_store_out = true
    }
    if visit_store_out {
        codec.write_f32x4(out_s + layout.LIGHT_LE_SAMPLE_RADIANCE, out_L)
        codec.write_vec3f(out_s + layout.LIGHT_LE_SAMPLE_POINT, out_p)
        codec.write_vec3f(out_s + layout.LIGHT_LE_SAMPLE_DIRECTION, out_d)
        codec.write_vec3f(out_s + layout.LIGHT_LE_SAMPLE_NORMAL, out_n)
        mem.store_f32(out_s + layout.LIGHT_LE_SAMPLE_POSITION_PDF, out_pp)
        mem.store_f32(out_s + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF, out_pd)
        mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_HAS_NORMAL, out_hn)
        mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_VALID, 1)
        codec.write_vec2f(out_s + layout.LIGHT_LE_SAMPLE_UV, out_uv)
        return 1
    }
    mem.store_i32(out_s + layout.LIGHT_LE_SAMPLE_VALID, 0)
    return 0
}

pub fn light_pdf_le(light: usize, p: rec.Vec3f, n: rec.Vec3f, d: rec.Vec3f, has_n: i32, out_pdf_pos: usize, out_pdf_dir: usize) {
    var visit_p_sky: bool = false
    let f1: usize = light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT
    let f5: usize = light + layout.PBRT_LIGHT_DIRECTION
    let f6: usize = light + layout.PBRT_LIGHT_P0
    let f7: usize = light + layout.PBRT_LIGHT_P1
    let f9: usize = light + layout.PBRT_LIGHT_FLAGS
    let f12: usize = light + layout.PBRT_LIGHT_FULL_DISTRIBUTION
    let kind: i32 = mem.load_i32(light + layout.PBRT_LIGHT_KIND)
    var dir_pdf: f32 = 0.0
    match kind {
        0 => {
            mem.store_f32(out_pdf_pos, 0.0 as f32)
            mem.store_f32(out_pdf_dir, 0.07957747 as f32)
            return
        }
        7 => {
            mem.store_f32(out_pdf_pos, 0.0 as f32)
            mem.store_f32(out_pdf_dir, 0.07957747 as f32)
            return
        }
        1 => {
            let ax_s: rec.Vec3f = codec.read_vec3f(f5)
            let ctot_s: f32 = mem.load_f32(f6)
            let ct_s: f32 = linalg_shims.vec3_dot(d, ax_s)
            let in_s: bool = ct_s >= ctot_s
            let up_s: f32 = sampling.uniform_cone_pdf(ctot_s)
            let pd_s: f32 = if in_s { up_s } else { 0.0 as f32 }
            mem.store_f32(out_pdf_pos, 0.0 as f32)
            mem.store_f32(out_pdf_dir, pd_s)
            return
        }
        2 => {
            let rad_d0: f32 = mem.load_f32(f6)
            let rad_d: f32 = if rad_d0 > 0.0001 as f32 { rad_d0 } else { 1.0 as f32 }
            mem.store_f32(out_pdf_pos, 1.0 as f32 / (3.1415927 as f32 * (rad_d * rad_d)))
            mem.store_f32(out_pdf_dir, 0.0 as f32)
            return
        }
        3 => {
            let tot_a: f32 = lights.area_measure(light, p, n)
            let ts_raw: i32 = mem.load_i32(f9)
            let ts_a: i32 = ts_raw & 1
            if tot_a > 0.0 as f32 {
                let pp_a: f32 = 1.0 as f32 / tot_a
                let dn_a: f32 = linalg_shims.vec3_dot(n, d)
                let adn_a: f32 = ffi.fabs_f32(dn_a)
                let is_ts: bool = ts_a != 0
                let cos_eff: f32 = if is_ts { adn_a } else { dn_a }
                let pos_c: bool = cos_eff > 0.0 as f32
                let cp_a0: f32 = sampling.cosine_hemisphere_pdf(cos_eff)
                let cp_a1: f32 = if is_ts { cp_a0 * 0.5 as f32 } else { cp_a0 }
                let pd_a: f32 = if pos_c { cp_a1 } else { 0.0 as f32 }
                mem.store_f32(out_pdf_pos, pp_a)
                mem.store_f32(out_pdf_dir, pd_a)
                return
            }
        }
        4 => {
            dir_pdf = 0.07957747 as f32
            visit_p_sky = true
        }
        5 => {
            let rad_i0: f32 = mem.load_f32(f6)
            let rad_i: f32 = if rad_i0 > 0.0001 as f32 { rad_i0 } else { 1.0 as f32 }
            let pc2_i: usize = mem.load_usize(f12)
            let pp_i: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad_i * rad_i))
            if pc2_i == 0 {
                mem.store_f32(out_pdf_pos, pp_i)
                mem.store_f32(out_pdf_dir, 0.0 as f32)
                return
            }
            let nd_i: rec.Vec3f = linalg_shims.vec3_neg(d)
            let wl_i0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, nd_i)
            let wl_i: rec.Vec3f = linalg_shims.vec3_normalize(wl_i0)
            let uv_i: rec.Vec2f = lights.equal_area_sphere_to_square(wl_i)
            let mp_i: f32 = lights.pc2d_pdf(pc2_i, uv_i)
            let pd_i: f32 = mp_i / 12.566371 as f32
            mem.store_f32(out_pdf_pos, pp_i)
            mem.store_f32(out_pdf_dir, pd_i)
            return
        }
        6 => {
            let wl_p0: rec.Vec3f = linalg_shims.mat4_apply_vec(f1 + layout.TRANSFORM_INVERSE, d)
            let wl_p: rec.Vec3f = linalg_shims.vec3_normalize(wl_p0)
            let wlz_p: f32 = wl_p.z
            if !(wlz_p <= 0.001 as f32) {
                let thf_p: f32 = mem.load_f32(f6)
                let asp_p: f32 = mem.load_f32(f7)
                let athf_p: f32 = ffi.fabs_f32(thf_p)
                let thf_pb: bool = !(athf_p > 1e-12 as f32)
                if !(thf_pb || !(asp_p > 0.0 as f32)) {
                    let den_p: f32 = wlz_p * thf_p
                    let sx_p: f32 = wl_p.x / den_p
                    let sy_p: f32 = wl_p.y / den_p
                    let ag1_p: bool = asp_p > 1.0 as f32
                    let iasp_p: f32 = 1.0 as f32 / asp_p
                    let bx_p: f32 = if ag1_p { asp_p } else { 1.0 as f32 }
                    let by_p: f32 = if ag1_p { 1.0 as f32 } else { iasp_p }
                    let asx_p: f32 = ffi.fabs_f32(sx_p)
                    let asy_p: f32 = ffi.fabs_f32(sy_p)
                    let ox_p: bool = !(asx_p <= bx_p)
                    if !(ox_p || !(asy_p <= by_p)) {
                        let ab_p: f32 = bx_p * by_p
                        let th2_p: f32 = thf_p * thf_p
                        let az1_p: f32 = (4.0 as f32 * ab_p) * th2_p
                        if az1_p > 0.0 as f32 {
                            let pden_p: f32 = az1_p * ((wlz_p * wlz_p) * wlz_p)
                            if pden_p > 0.0 as f32 {
                                let pd_pr: f32 = 1.0 as f32 / pden_p
                                mem.store_f32(out_pdf_pos, 0.0 as f32)
                                mem.store_f32(out_pdf_dir, pd_pr)
                                return
                            }
                        }
                    }
                }
            }
        }
        8 => {
            let sky: rec.Vec3f = linalg_shims.vec3_neg(d)
            let pd_sky: f32 = lights.portal_emission_pdf(light, sky)
            if pd_sky > 0.0 as f32 {
                dir_pdf = pd_sky
                visit_p_sky = true
            }
        }
        _ => {
        }
    }
    if visit_p_sky {
        let rad_u0: f32 = mem.load_f32(f6)
        let rad_u: f32 = if rad_u0 > 0.0001 as f32 { rad_u0 } else { 1.0 as f32 }
        mem.store_f32(out_pdf_pos, 1.0 as f32 / (3.1415927 as f32 * (rad_u * rad_u)))
        mem.store_f32(out_pdf_dir, dir_pdf)
        return
    }
    mem.store_f32(out_pdf_pos, 0.0 as f32)
    mem.store_f32(out_pdf_dir, 0.0 as f32)
}

fn infinite_light_density(sc: usize, power_ls: usize, w_into_scene: rec.Vec3f, time: f32) -> f32 {
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let xf = animated.transform_at(sc + layout.PBRT_SCENE_CAMERA, time, frame)
    let ref: rec.Vec3f = linalg_shims.mat4_apply_point(xf, rec.zero_vec3f())
    let sky: rec.Vec3f = linalg_shims.vec3_neg(w_into_scene)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let nl_b: bool = lights_2 == 0
    if nl_b || (inf_ids == 0) {
        return 0.0 as f32
    }
    var i: i32 = 0
    var sum: f32 = 0.0 as f32
    while !(i >= n_inf) {
        let lid: i32 = mem.load_i32(inf_ids + i as i64 as usize * 4)
        let lok0: bool = lid >= 0
        var sum1: f32 = 0.0
        if lok0 && (lid < n_lights) {
            let lpdf: f32 = lights.light_infinite_origin_pdf(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, ref, sky)
            let pmf: f32 = lights.light_sampler_pmf(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), lid)
            let sum_a: f32 = sum + (lpdf * pmf)
            sum1 = sum_a
        } else {
            sum1 = sum
        }
        let i1: i32 = i + 1
        i = i1
        sum = sum1
    }
    return sum
}

fn vertex_convert_density(cur: usize, pdf: f32, next: usize) -> f32 {
    let n_inf: i32 = mem.load_i32(next + layout.BDPT_VERTEX_IS_INFINITE)
    if n_inf != 0 {
        return pdf
    }
    let nng_p: usize = next + layout.BDPT_VERTEX_GEOMETRIC_NORMAL
    let nos_p: usize = next + layout.BDPT_VERTEX_ON_SURFACE
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let w: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let d2: f32 = linalg_shims.vec3_len_sq(w)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let inv_d2: f32 = 1.0 as f32 / d2
    let nos: i32 = mem.load_i32(nos_p)
    var pdf_f: f32 = 0.0
    if nos == 0 {
        pdf_f = pdf
        return pdf_f * inv_d2
    }
    let inv_d: f32 = ffi.sqrt_f32(inv_d2)
    let wn: rec.Vec3f = linalg_shims.vec3_scale(w, inv_d)
    let nng: rec.Vec3f = codec.read_vec3f(nng_p)
    let ac: f32 = linalg_shims.abs_dot_normal(nng, wn)
    let pdf_c: f32 = pdf * ac
    pdf_f = pdf_c
    return pdf_f * inv_d2
}

fn vertex_is_connectible(sc: usize, v: usize, lams: rec.F32x4) -> bool {
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    match t {
        0 => {
            return true
        }
        1 => {
            let lid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
            let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
            let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
            let has_l0: bool = lid >= 0
            let has_l1: bool = lid < n_lights
            let has_l2: bool = lights_2 != 0
            if !((has_l0 && has_l1) && has_l2) {
                return false
            }
            let kp: usize = (lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE) + layout.PBRT_LIGHT_KIND
            let lk: i32 = mem.load_i32(kp)
            return lk != 2
        }
        2 => {
            let mid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_MATERIAL_ID)
            let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
            let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
            let regularize: i32 = mem.load_i32(v + layout.BDPT_VERTEX_REGULARIZE)
            let tex: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
            let pos: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_POSITION)
            let ns: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL)
            let uv: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
            let face: i32 = mem.load_i32(v + layout.BDPT_VERTEX_TRIANGLE)
            let footprint: rec.TextureDiffs = codec.read_texture_diffs(v + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS)
            if mats == 0 || mid as u32 >= n_mats as u32 {
                return false
            }
            if diffuse.enabled(sc) {
                return spectrum.spec_is_black(footprint.uv) == 0
            }
            // A black diffuse vertex has no scattering flags in v4. It
            // cannot be connected, so it must not consume a light sample.
            let kind = mem.load_i32(mats + mid as usize * layout.PBRT_MATERIAL_SIZE)
            if kind == 0 || kind == 3 {
                let prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
                let wo = codec.read_vec3f(v + layout.BDPT_VERTEX_WO)
                let dpdu = codec.read_vec3f(v + layout.BDPT_VERTEX_DPDU)
                if bxdf.bsdf_prepare(mats, mid, tex, pos, face, ns, dpdu, uv, footprint, wo, lams, regularize, prep) == 0 {
                    return false
                }
                let reflected = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                if spectrum.spec_is_black(reflected) == 0 {
                    return true
                }
                if kind == 0 {
                    return false
                }
                let transmitted = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                return spectrum.spec_is_black(transmitted) == 0
            }
            let is_d: i32 = bxdf.mat_is_pure_delta_at(mats, n_mats, mid, regularize, tex, pos, face, ns, uv, footprint)
            return is_d == 0
        }
        _ => {
            return false
        }
    }
}

fn vertex_is_light(v: usize) -> bool {
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    let lid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
    let is_lt: bool = t == 1
    let is_sf: bool = t == 2
    return is_lt || (is_sf && (lid >= 0))
}

fn vertex_is_delta_light(sc: usize, v: usize) -> bool {
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    let lid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let is_l: bool = t == 1
    let ok_id0: bool = lid >= 0
    let ok_id1: bool = lid < n_lights
    let ok_lp: bool = lights_2 != 0
    let ok0: bool = is_l && ok_id0
    if !(ok0 && (ok_id1 && ok_lp)) {
        return false
    }
    let dl: i32 = lights.light_is_delta(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE)
    return dl != 0
}

// CPU ConnectBDPT, s=1. Only SampleLi sees the offset. Vertex fields 5..8
// are the SurfaceInteraction prefix (p, error, wo, ng) read by the shared
// direct-light helper. The walk already resolved Mix and bump mapping.
pub fn bdpt_light_origin(sc: usize, v: usize, lams: rec.F32x4) -> rec.Vec3f {
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    let pp: usize = v + layout.BDPT_VERTEX_POSITION
    let p: rec.Vec3f = codec.read_vec3f(pp)
    let type_value: i32 = mem.load_i32(v)
    if type_value != 2 {
        return p
    }
    let mid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_MATERIAL_ID)
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let has: bool = mats != 0
    if !(has && (mid as u32 < n as u32)) {
        return p
    }
    let mat: usize = mats + mid as u32 as i64 as usize * layout.PBRT_MATERIAL_SIZE
    let kind: i32 = if diffuse.enabled(sc) { 0 } else { bxdf.surface_kind(mem.load_i32(mat)) }
    var bsdf: usize = 0
    if kind == 2 || kind == 3 {
        let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let wo: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_WO)
        let ns: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL)
        let dpdu: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_DPDU)
        let uv: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
        let tri: i32 = mem.load_i32(v + layout.BDPT_VERTEX_TRIANGLE)
        let uvd: rec.TextureDiffs = codec.read_texture_diffs(v + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS)
        let regularize: i32 = mem.load_i32(v + layout.BDPT_VERTEX_REGULARIZE)
        let ready: i32 = bxdf.bsdf_prepare(mats, mid, texs, p, tri, ns, dpdu, uv, uvd, wo, lams, regularize, prep)
        if ready == 0 {
            return p
        }
        bsdf = prep
    } else {
        bsdf = 0
    }
    let ctx: rec.Vec3f = bxdf.direct_light_origin(pp, bsdf, kind)
    return ctx
}

fn vertex_f_and_pdf_lam(sc: usize, v: usize, next: usize, lams: rec.F32x4, mode: i32, out_pdf: usize) -> rec.F32x4 {
    mem.store_f32(out_pdf, -1.0 as f32)
    let vp: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let dv: rec.Vec3f = linalg_shims.vec3_sub(np, vp)
    let d2: f32 = linalg_shims.vec3_len_sq(dv)
    if !(d2 > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(dv)
    let t: i32 = mem.load_i32(v + layout.BDPT_VERTEX_KIND)
    if t != 2 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let wo: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_WO)
    let ns: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL)
    let dpdu: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_DPDU)
    let uv: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
    var mid: i32 = mem.load_i32(v + layout.BDPT_VERTEX_MATERIAL_ID)
    var mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let mok0: bool = mid >= 0
    let mok1: bool = mid < n_mats
    let mok2: bool = mats != 0
    if !((mok0 && mok1) && mok2) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let tri: i32 = mem.load_i32(v + layout.BDPT_VERTEX_TRIANGLE)
    let uvd: rec.TextureDiffs = codec.read_texture_diffs(v + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS)
    if diffuse.enabled(sc) {
        mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
        bxdf.diffuse_spectrum(mats, uvd.uv)
        mid = 0
    }
    let regularize: i32 = mem.load_i32(v + layout.BDPT_VERTEX_REGULARIZE)
    let f: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, mid, texs, vp, tri, ns, dpdu, uv, uvd, wo, wi, lams, mode, regularize, out_pdf)
    return f
}

fn vertex_le(sc: usize, v: usize, prev: usize, lams: rec.F32x4) -> rec.F32x4 {
    let isl: bool = vertex_is_light(v)
    if !isl {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let vp: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_POSITION)
    let pp: rec.Vec3f = codec.read_vec3f(prev + layout.BDPT_VERTEX_POSITION)
    let dv: rec.Vec3f = linalg_shims.vec3_sub(pp, vp)
    let d2: f32 = linalg_shims.vec3_len_sq(dv)
    if !(d2 > 0.0 as f32) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let w: rec.Vec3f = linalg_shims.vec3_normalize(dv)
    let is_inf_i: i32 = mem.load_i32(v + layout.BDPT_VERTEX_IS_INFINITE)
    if is_inf_i == 0 {
        let lid_a: i32 = mem.load_i32(v + layout.BDPT_VERTEX_LIGHT_ID)
        let lights_a: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let n_lights_a: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
        let ok_a0: bool = lid_a >= 0
        let ok_a1: bool = lid_a < n_lights_a
        let ok_a2: bool = lights_a != 0
        if !((ok_a0 && ok_a1) && ok_a2) {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let ng_a: rec.Vec3f = codec.read_vec3f(v + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
        let uv_a: rec.Vec2f = codec.read_vec2f(v + layout.BDPT_VERTEX_UV)
        let le_a: rec.F32x4 = lights.light_area_l(lights_a + lid_a as i64 as usize * layout.PBRT_LIGHT_SIZE, ng_a, uv_a, w, lams)
        return le_a
    }
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let inf_ids: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    let n_inf: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS)
    let nl_b: bool = lights_2 == 0
    if nl_b || (inf_ids == 0) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let ray_d: rec.Vec3f = linalg_shims.vec3_neg(w)
    var i: i32 = 0
    var sum: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    while !(i >= n_inf) {
        let lid: i32 = mem.load_i32(inf_ids + i as i64 as usize * 4)
        let lok0: bool = lid >= 0
        var sum1: rec.F32x4 = rec.zero_f32x4()
        if lok0 && (lid < n_lights) {
            let le_i: rec.F32x4 = lights.light_le_ray(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, vp, ray_d, lams)
            let sum_a: rec.F32x4 = vec.fadd_f32x4(sum, le_i)
            sum1 = sum_a
        } else {
            sum1 = sum
        }
        let i1: i32 = i + 1
        i = i1
        sum = sum1
    }
    return sum
}

fn vertex_pdf_light(sc: usize, cur: usize, next: usize) -> f32 {
    let pp: usize = mem.stack(4, 4)
    let pd: usize = mem.stack(4, 4)
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let w0: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let d2: f32 = linalg_shims.vec3_len_sq(w0)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let inv_d2: f32 = 1.0 as f32 / d2
    let inv_d: f32 = ffi.sqrt_f32(inv_d2)
    let w: rec.Vec3f = linalg_shims.vec3_scale(w0, inv_d)
    let is_inf_i: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_IS_INFINITE)
    var pdf0: f32 = 0.0
    if is_inf_i != 0 {
        let wb: rec.Bounds3f = codec.read_bounds3f(sc + layout.PBRT_SCENE_BVH + layout.PBRT_BVH_WORLD_BOUNDS)
        let mn: rec.Vec3f = wb.lo
        let mx: rec.Vec3f = wb.hi
        let wb_empty: bool = !(mn.x <= mx.x)
        let sum: rec.Vec3f = linalg_shims.vec3_add(mn, mx)
        let ctr: rec.Vec3f = linalg_shims.vec3_scale(sum, 0.5 as f32)
        let diag: rec.Vec3f = linalg_shims.vec3_sub(mx, ctr)
        let rad0: f32 = linalg_shims.vec3_len(diag)
        let rad1: f32 = if rad0 > 1.0 as f32 { rad0 } else { 1.0 as f32 }
        let rad: f32 = if wb_empty || !((rad1 - rad1) == 0.0 as f32) { 1.0 as f32 } else { rad1 }
        let pdf_inf: f32 = 1.0 as f32 / (3.1415927 as f32 * (rad * rad))
        pdf0 = pdf_inf
    } else {
        let lid: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_LIGHT_ID)
        let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
        let ok_l0: bool = lid >= 0
        let ok_l1: bool = lid < n_lights
        let ok_l2: bool = lights_2 != 0
        if !((ok_l0 && ok_l1) && ok_l2) {
            return 0.0 as f32
        }
        let ng: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
        let os: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_ON_SURFACE)
        light_pdf_le(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, cp, ng, w, os, pp, pd)
        let pdir: f32 = mem.load_f32(pd)
        let pdf_fin: f32 = pdir * inv_d2
        pdf0 = pdf_fin
    }
    let nos: i32 = mem.load_i32(next + layout.BDPT_VERTEX_ON_SURFACE)
    if nos == 0 {
        return pdf0
    }
    let nng: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
    let ac: f32 = linalg_shims.abs_dot_normal(nng, w)
    return pdf0 * ac
}

fn vertex_pdf_light_origin(sc: usize, power_ls: usize, cur: usize, next: usize) -> f32 {
    let pp: usize = mem.stack(4, 4)
    let pd: usize = mem.stack(4, 4)
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let w0: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let d2: f32 = linalg_shims.vec3_len_sq(w0)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let w: rec.Vec3f = linalg_shims.vec3_normalize(w0)
    let is_inf_i: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_IS_INFINITE)
    if is_inf_i != 0 {
        let r_inf: f32 = infinite_light_density(sc, power_ls, w, mem.load_f32(cur + layout.BDPT_VERTEX_TIME))
        return r_inf
    }
    let lid: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_LIGHT_ID)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let ok_l0: bool = lid >= 0
    let ok_l1: bool = lid < n_lights
    let ok_l2: bool = lights_2 != 0
    if !((ok_l0 && ok_l1) && ok_l2) {
        return 0.0 as f32
    }
    let ng: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
    let os: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_ON_SURFACE)
    light_pdf_le(lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE, cp, ng, w, os, pp, pd)
    let ppos: f32 = mem.load_f32(pp)
    let pmf: f32 = lights.light_sampler_pmf(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), lid)
    return ppos * pmf
}

fn vertex_pdf(sc: usize, cur: usize, prev: usize, next: usize, lams: rec.F32x4) -> f32 {
    let cam_pp: usize = mem.stack(4, 4)
    let cam_pd: usize = mem.stack(4, 4)
    let t: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_KIND)
    if t == 1 {
        let rl: f32 = vertex_pdf_light(sc, cur, next)
        return rl
    }
    let cp: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_POSITION)
    let np: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION)
    let wn0: rec.Vec3f = linalg_shims.vec3_sub(np, cp)
    let dn2: f32 = linalg_shims.vec3_len_sq(wn0)
    if !(dn2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let wn: rec.Vec3f = linalg_shims.vec3_normalize(wn0)
    if t == 0 {
        let cam: usize = sc + layout.PBRT_SCENE_CAMERA
        bdpt_camera_pdf_we(cam, sc + layout.PBRT_SCENE_FILM, mem.load_f32(cur + layout.BDPT_VERTEX_TIME), cp, wn, cam_pp, cam_pd)
        let ck: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
        let clr: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
        let is_op0: bool = ck == 1
        if !(is_op0 && !(clr > 0.0 as f32)) {
            let cpd: f32 = mem.load_f32(cam_pd)
            let rc: f32 = vertex_convert_density(cur, cpd, next)
            return rc
        }
        let n_inf_c: i32 = mem.load_i32(next + layout.BDPT_VERTEX_IS_INFINITE)
        if n_inf_c != 0 {
            return 0.0 as f32
        }
        let cpp: f32 = mem.load_f32(cam_pp)
        let nos_c: i32 = mem.load_i32(next + layout.BDPT_VERTEX_ON_SURFACE)
        if nos_c == 0 {
            return cpp
        }
        let nng_c: rec.Vec3f = codec.read_vec3f(next + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
        let ac_oc: f32 = linalg_shims.abs_dot_normal(nng_c, wn)
        return cpp * ac_oc
    }
    if prev == 0 {
        return 0.0 as f32
    }
    let pp: rec.Vec3f = codec.read_vec3f(prev + layout.BDPT_VERTEX_POSITION)
    let wp0: rec.Vec3f = linalg_shims.vec3_sub(pp, cp)
    let dp2: f32 = linalg_shims.vec3_len_sq(wp0)
    if !(dp2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let wp: rec.Vec3f = linalg_shims.vec3_normalize(wp0)
    let ns: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_SHADING_NORMAL)
    let dpdu: rec.Vec3f = codec.read_vec3f(cur + layout.BDPT_VERTEX_DPDU)
    let uv: rec.Vec2f = codec.read_vec2f(cur + layout.BDPT_VERTEX_UV)
    var mid: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_MATERIAL_ID)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    var mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let mok0: bool = mid >= 0
    let mok1: bool = mid < n_mats
    let mok2: bool = mats != 0
    if !((mok0 && mok1) && mok2) {
        return 0.0 as f32
    }
    let tri: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_TRIANGLE)
    let uvd: rec.TextureDiffs = codec.read_texture_diffs(cur + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS)
    if diffuse.enabled(sc) {
        mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
        bxdf.diffuse_spectrum(mats, uvd.uv)
        mid = 0
    }
    let regularize: i32 = mem.load_i32(cur + layout.BDPT_VERTEX_REGULARIZE)
    let bpdf: f32 = bxdf.bsdf_pdf_diff_reg(mats, mid, texs, cp, tri, ns, dpdu, uv, uvd, wp, wn, lams, regularize)
    let rs: f32 = vertex_convert_density(cur, bpdf, next)
    return rs
}

// Shared shadow-ray helper skipping Interface (kind == 6) null-scattering boundaries
pub fn scene_has_interface(sc: usize) -> i32 {
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let empty0: bool = nm <= 0
    if empty0 || (mats == 0) {
        return 0
    }
    var i: i32 = 0
    var exit_loop: i32 = 0
    loop {
        if i >= nm {
            exit_loop = 0
            break
        }
        let k: i32 = mem.load_i32(mats + i as i64 as usize * layout.PBRT_MATERIAL_SIZE)
        if k == 6 {
            exit_loop = 1
            break
        }
        let i1: i32 = i + 1
        i = i1
    }
    return (exit_loop != 0) as i32
}

fn bdpt_shadow_occluded_slow(sc: usize, ro0: rec.Vec3f, rd: rec.Vec3f, tmax0: f32) -> i32 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    var ro: rec.Vec3f = ro0
    var rem_t: f32 = tmax0
    var exit_loop: i32 = 0
    loop {
        if !(rem_t > 0.0 as f32) {
            exit_loop = 0
            break
        }
        let hit: i32 = bvh.bvh_intersect(bvh_2, ro, rd, rem_t, si)
        if hit == 0 {
            exit_loop = 0
            break
        }
        let mid: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let vm0: bool = mid >= 0
        let vm1: bool = mid < n_mats
        let vm2: bool = mats != 0
        if !((vm0 && vm1) && vm2) {
            exit_loop = 1
            break
        }
        let mk: i32 = mem.load_i32(mats + mid as i64 as usize * layout.PBRT_MATERIAL_SIZE)
        if mk != 6 {
            exit_loop = 1
            break
        }
        let thit: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
        let rem_next: f32 = rem_t - thit
        let nray: rec.Ray = ray_interaction.spawn_ray(si, rd)
        let nro: rec.Vec3f = nray.origin
        ro = nro
        rem_t = rem_next
    }
    return (exit_loop != 0) as i32
}

pub fn shadow_occluded_ex(sc: usize, ro0: rec.Vec3f, rd: rec.Vec3f, tmax0: f32, has_iface: i32) -> i32 {
    let no_if: bool = has_iface == 0
    if no_if {
        let occ_f: i32 = bvh.bvh_intersect_p(sc + layout.PBRT_SCENE_BVH, ro0, rd, tmax0)
        return occ_f
    }
    let occ_s: i32 = bdpt_shadow_occluded_slow(sc, ro0, rd, tmax0)
    return occ_s
}

fn shadow_occluded(sc: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> i32 {
    let hi: i32 = scene_has_interface(sc)
    let r: i32 = shadow_occluded_ex(sc, ro, rd, tmax, hi)
    return r
}

// Robust two-endpoint shadow ray visibility test between two BDPT vertices (precomputed has_iface)
fn bdpt_unoccluded_ex(sc: usize, v0: usize, v1: usize, has_iface: i32) -> bool {
    let e0_p: usize = v0 + layout.BDPT_VERTEX_POSITION_ERROR
    let n0_p: usize = v0 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL
    let e1_p: usize = v1 + layout.BDPT_VERTEX_POSITION_ERROR
    let n1_p: usize = v1 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL
    let s1_p: usize = v1 + layout.BDPT_VERTEX_ON_SURFACE
    let p0: rec.Vec3f = codec.read_vec3f(v0 + layout.BDPT_VERTEX_POSITION)
    let p1: rec.Vec3f = codec.read_vec3f(v1 + layout.BDPT_VERTEX_POSITION)
    let d01: rec.Vec3f = linalg_shims.vec3_sub(p1, p0)
    let d10: rec.Vec3f = linalg_shims.vec3_neg(d01)
    let s0: i32 = mem.load_i32(v0 + layout.BDPT_VERTEX_ON_SURFACE)
    var ro: rec.Vec3f = rec.zero_vec3f()
    if s0 != 0 {
        let e0: rec.Vec3f = codec.read_vec3f(e0_p)
        let n0: rec.Vec3f = codec.read_vec3f(n0_p)
        let o0: rec.Vec3f = ray_interaction.offset_ray_origin(p0, e0, n0, d01)
        ro = o0
    } else {
        ro = p0
    }
    let s1: i32 = mem.load_i32(s1_p)
    var rt: rec.Vec3f = rec.zero_vec3f()
    if s1 != 0 {
        let e1: rec.Vec3f = codec.read_vec3f(e1_p)
        let n1: rec.Vec3f = codec.read_vec3f(n1_p)
        let o1: rec.Vec3f = ray_interaction.offset_ray_origin(p1, e1, n1, d10)
        rt = o1
    } else {
        rt = p1
    }
    let rd: rec.Vec3f = linalg_shims.vec3_sub(rt, ro)
    let no_if: bool = has_iface == 0
    var occl: i32 = 0
    if no_if {
        let occ_b: i32 = bvh.bvh_intersect_p(sc + layout.PBRT_SCENE_BVH, ro, rd, 0.9999 as f32)
        occl = occ_b
        return occl == 0
    }
    let occ_s: i32 = bdpt_shadow_occluded_slow(sc, ro, rd, 0.9999 as f32)
    occl = occ_s
    return occl == 0
}

fn bdpt_g_ex(sc: usize, v0: usize, v1: usize, has_iface: i32) -> f32 {
    let p0: rec.Vec3f = codec.read_vec3f(v0 + layout.BDPT_VERTEX_POSITION)
    let p1: rec.Vec3f = codec.read_vec3f(v1 + layout.BDPT_VERTEX_POSITION)
    let d: rec.Vec3f = linalg_shims.vec3_sub(p0, p1)
    let d2: f32 = linalg_shims.vec3_len_sq(d)
    if !(d2 > 0.0 as f32) {
        return 0.0 as f32
    }
    let g0: f32 = 1.0 as f32 / d2
    let inv_d: f32 = ffi.sqrt_f32(g0)
    let dn: rec.Vec3f = linalg_shims.vec3_scale(d, inv_d)
    let s0: i32 = mem.load_i32(v0 + layout.BDPT_VERTEX_ON_SURFACE)
    var ga: f32 = 0.0
    if s0 != 0 {
        let ns0: rec.Vec3f = codec.read_vec3f(v0 + layout.BDPT_VERTEX_SHADING_NORMAL)
        let ac0: f32 = linalg_shims.abs_dot_normal(ns0, dn)
        let g1: f32 = g0 * ac0
        ga = g1
    } else {
        ga = g0
    }
    let s1: i32 = mem.load_i32(v1 + layout.BDPT_VERTEX_ON_SURFACE)
    var gf: f32 = 0.0
    if s1 != 0 {
        let ns1: rec.Vec3f = codec.read_vec3f(v1 + layout.BDPT_VERTEX_SHADING_NORMAL)
        let ac1: f32 = linalg_shims.abs_dot_normal(ns1, dn)
        let g2: f32 = ga * ac1
        gf = g2
    } else {
        gf = ga
    }
    if !(gf > 0.0 as f32) {
        return 0.0 as f32
    }
    let vis: bool = bdpt_unoccluded_ex(sc, v0, v1, has_iface)
    let r: f32 = if vis { gf } else { 0.0 as f32 }
    return r
}

// Trace bounces starting at path[1..max_verts-1]; path[0] is already initialized.
// Returns total vertex count in path (1 + bounces).
// Alwaysinline core specialized for direct sampler_get_1d/2d (BDPT) and generic callbacks (MLT).
fn bdpt_random_walk_core(sc: usize, lams: rec.F32x4, ro0: rec.Vec3f, rd0: rec.Vec3f, samp_ctx: usize, fn_1d: usize, fn_2d: usize, beta0: rec.F32x4, pdf0: f32, max_verts: i32, mode: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> i32 {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let projected_ray: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    if !(max_verts > 1) {
        return 1
    }
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let scene_mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let n_mats: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let walk_reg: i32 = mem.load_i32(sc + layout.PBRT_SCENE_REGULARIZE)
    let has_textures: bool = texs != 0
    // Eye and light subpaths share a shutter sample. Keep it on each
    // vertex for later reverse PDFs and lens connections.
    let path_time = mem.load_f32(path + layout.BDPT_VERTEX_TIME)
    let starts_live: bool = ray_diff != 0
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    var live: bool = starts_live
    var regularize: i32 = 0
    var idx: i32 = 1
    var ro: rec.Vec3f = ro0
    var rd: rec.Vec3f = rd0
    var beta: rec.F32x4 = beta0
    var pdf_fwd: f32 = pdf0
    var exit_loop: i32 = 0
    var idx_next: i32 = 0
    loop {
        let blk: i32 = spectrum.spec_is_black(beta)
        if blk != 0 {
            exit_loop = 0
            break
        }
        let hit: i32 = bvh.bvh_intersect(bvh_2, ro, rd, mem.f32_from_bits(0x7f800000), si)
        if hit == 0 {
            exit_loop = 1
            break
        }
        var mats: usize = scene_mats
        let mat_id0: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MATERIAL)
        let m_ok0: bool = mat_id0 >= 0
        let m_ok1: bool = mat_id0 < n_mats
        let m_ok2: bool = mats != 0
        let m_ok: bool = (m_ok0 && m_ok1) && m_ok2
        var uvd: rec.TextureDiffs = rec.zero_texture_diffs()
        var can_carry: bool = false
        if m_ok && has_textures {
            var visit_approximate: bool = false
            if live {
                let incoming: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(ray_diff)
                codec.write_pbrt_ray_diff(projected_ray, incoming)
                let proj: rec.TextureDiffsFlagResult = film_camera.project_ray_diffs(si, projected_ray)
                let uv_proj: rec.TextureDiffs = proj.value
                if proj.flag {
                    uvd = uv_proj
                    can_carry = true
                } else {
                    visit_approximate = true
                }
            } else {
                visit_approximate = true
            }
            if visit_approximate {
                let uv_approx: rec.TextureDiffs = film_camera.si_texture_diffs_approx(cam, path_time, cam_md, diff_scale, si)
                uvd = uv_approx
                can_carry = false
            }
        } else {
            uvd = rec.zero_texture_diffs()
            can_carry = false
        }
        var mat_id: i32 = 0
        if m_ok {
            var visit_after_mix: bool = false
            let mp0: usize = mats + mat_id0 as i64 as usize * layout.PBRT_MATERIAL_SIZE
            let mk0: i32 = mem.load_i32(mp0)
            let is_mix_e: bool = mk0 == 9
            var mat_id_r: i32 = 0
            var mp: usize = 0
            var mk: i32 = 0
            if is_mix_e {
                let mat_id_rm: i32 = bxdf.resolve_mix_material_diff(mats, n_mats, mat_id0, texs, si, uvd)
                let rm_ok0: bool = mat_id_rm >= 0
                if rm_ok0 && (mat_id_rm < n_mats) {
                    let mp_rm: usize = mats + mat_id_rm as i64 as usize * layout.PBRT_MATERIAL_SIZE
                    let mk_rm: i32 = mem.load_i32(mp_rm)
                    mat_id_r = mat_id_rm
                    mp = mp_rm
                    mk = mk_rm
                    visit_after_mix = true
                } else {
                    mat_id = mat_id_rm
                }
            } else {
                mat_id_r = mat_id0
                mp = mp0
                mk = mk0
                visit_after_mix = true
            }
            if visit_after_mix {
                if mk == 6 {
                    if live {
                        ray_interaction.skip_ray_diffs(si, ray_diff)
                    }
                    let iray: rec.Ray = ray_interaction.spawn_ray(si, rd)
                    let iro: rec.Vec3f = iray.origin
                    ro = iro
                    continue
                }
                let f17: i32 = mem.load_i32(mp + layout.PBRT_MATERIAL_BAKED_FLAGS)
                let hb: bool = (f17 & - 16) != 0
                if hb {
                    materials.apply_bump_map_diff(mats, n_mats, texs, si, uvd)
                    mat_id = mat_id_r
                } else {
                    mat_id = mat_id_r
                }
            }
        } else {
            mat_id = mat_id0
        }
        let si_p: rec.Vec3f = codec.read_vec3f(si)
        let si_pe: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
        let si_wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
        let si_n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
        let si_ns: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
        let si_dp: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
        let si_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
        let al_id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
        let si_tri: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
        let i64_value: i64 = idx as i64
        let im1: i64 = i64_value - 1
        let v: usize = path + i64_value as usize * layout.BDPT_VERTEX_SIZE
        let prev: usize = path + im1 as usize * layout.BDPT_VERTEX_SIZE
        let v1: usize = v + layout.BDPT_VERTEX_DELTA
        mem.store_i32(v + layout.BDPT_VERTEX_KIND, 2)
        mem.store_f32(v + layout.BDPT_VERTEX_TIME, path_time)
        mem.store_i32(v1, 0)
        codec.write_f32x4(v + layout.BDPT_VERTEX_BETA, beta)
        mem.store_f32(v + layout.BDPT_VERTEX_PDF_REVERSE, 0.0 as f32)
        codec.write_vec3f(v + layout.BDPT_VERTEX_POSITION, si_p)
        codec.write_vec3f(v + layout.BDPT_VERTEX_POSITION_ERROR, si_pe)
        codec.write_vec3f(v + layout.BDPT_VERTEX_WO, si_wo)
        codec.write_vec3f(v + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, si_n)
        codec.write_vec3f(v + layout.BDPT_VERTEX_SHADING_NORMAL, si_ns)
        codec.write_vec3f(v + layout.BDPT_VERTEX_DPDU, si_dp)
        codec.write_vec2f(v + layout.BDPT_VERTEX_UV, si_uv)
        mem.store_i32(v + layout.BDPT_VERTEX_MATERIAL_ID, mat_id)
        mem.store_i32(v + layout.BDPT_VERTEX_LIGHT_ID, al_id)
        mem.store_i32(v + layout.BDPT_VERTEX_ON_SURFACE, 1)
        mem.store_i32(v + layout.BDPT_VERTEX_REGULARIZE, regularize)
        mem.store_i32(v + layout.BDPT_VERTEX_TRIANGLE, si_tri)
        if m_ok && diffuse.enabled(sc) {
            // Count even a terminal vertex's dimensions. Later connections
            // must see this same BSDF without advancing the sampler again.
            let rho_uc = ffi.sample_f32(fn_1d, samp_ctx)
            let rho_u = ffi.sample_vec2f(fn_2d, samp_ctx)
            let rho = bxdf.rho_sample(mats, mat_id, texs, si, uvd, lams, rho_uc, rho_u)
            mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
            bxdf.diffuse_spectrum(mats, rho)
            mat_id = 0
            // A sampled diffuse spectrum is texture independent. Use the
            // four UV differential lanes for it while the override is active.
            let cached = rec.TextureDiffs { uv: rho, dpdx: rec.zero_vec3f(), dpdy: rec.zero_vec3f() }
            codec.write_texture_diffs(v + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS, cached)
        } else {
            codec.write_texture_diffs(v + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS, uvd)
        }
        mem.store_i32(v + layout.BDPT_VERTEX_IS_INFINITE, 0)
        let pf_conv: f32 = vertex_convert_density(prev, pdf_fwd, v)
        mem.store_f32(v + layout.BDPT_VERTEX_PDF_FORWARD, pf_conv)
        idx_next = idx + 1
        let reached: bool = idx_next >= max_verts
        if reached || !m_ok {
            exit_loop = 2
            break
        }
        let uc: f32 = ffi.sample_f32(fn_1d, samp_ctx)
        let u2: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
        let bs: rec.BSDFSample = bxdf.bsdf_sample_diff_reg(mats, mat_id, texs, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, uc, u2, lams, mode, regularize)
        let bs_f: rec.F32x4 = bs.f
        let bs_wi: rec.Vec3f = bs.wi
        let bs_pdf: f32 = bs.pdf
        let bs_fl: i32 = bs.flags
        let fl_ok: bool = bs_fl != 0
        let pdf_ok: bool = bs_pdf > 0.0 as f32
        let fblk: i32 = spectrum.spec_is_black(bs_f)
        let nfblk: bool = fblk == 0
        if !((fl_ok && pdf_ok) && nfblk) {
            exit_loop = 2
            break
        }
        let cos_b: f32 = linalg_shims.abs_dot_normal(bs_wi, si_ns)
        let csn: f32 = bdpt_correct_shading_normal(si_n, si_ns, si_wo, bs_wi, mode)
        let cos4_b: rec.F32x4 = splat4(cos_b)
        let pdf4_b: rec.F32x4 = splat4(bs_pdf)
        let weight_b: rec.F32x4 = vec.fdiv_f32x4(vec.fmul_f32x4(bs_f, cos4_b), pdf4_b)
        let correction: rec.F32x4 = splat4(csn)
        let beta_next: rec.F32x4 = vec.fmul_f32x4(beta, vec.fmul_f32x4(weight_b, correction))
        let is_sp: bool = (bs_fl & 4) != 0
        var keep: bool = false
        var pdf_fwd_next: f32 = 0.0
        var pdf_rev_use: f32 = 0.0
        if is_sp {
            mem.store_i32(v1, 1)
            var carried: bool = false
            if can_carry {
                let spawned: bool = ray_interaction.specular_ray_diffs(si, projected_ray, uvd.uv, bs_wi, bs_fl, bs.eta)
                let continued: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(projected_ray)
                codec.write_pbrt_ray_diff(ray_diff, continued)
                carried = spawned
            } else {
                carried = false
            }
            keep = carried
            pdf_fwd_next = 0.0 as f32
            pdf_rev_use = 0.0 as f32
        } else {
            var pf_raw: f32 = 0.0
            if (bs_fl & 8) != 0 {
                let pf_p: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, texs, si_p, si_tri, si_ns, si_dp, si_uv, uvd, si_wo, bs_wi, lams, regularize)
                pf_raw = pf_p
            } else {
                pf_raw = bs_pdf
            }
            let pr_raw: f32 = bxdf.bsdf_pdf_diff_reg(mats, mat_id, texs, si_p, si_tri, si_ns, si_dp, si_uv, uvd, bs_wi, si_wo, lams, regularize)
            keep = false
            pdf_fwd_next = pf_raw
            pdf_rev_use = pr_raw
        }
        let reg_next: i32 = if is_sp { regularize } else { walk_reg }
        let pr_conv: f32 = vertex_convert_density(v, pdf_rev_use, prev)
        mem.store_f32(prev + layout.BDPT_VERTEX_PDF_REVERSE, pr_conv)
        let nray: rec.Ray = ray_interaction.spawn_ray(si, bs_wi)
        let nro: rec.Vec3f = nray.origin
        let nrd: rec.Vec3f = nray.direction
        live = keep
        regularize = reg_next
        idx = idx_next
        ro = nro
        rd = nrd
        beta = beta_next
        pdf_fwd = pdf_fwd_next
    }
    match exit_loop {
        0 => {
            return idx
        }
        1 => {
            if mode != 0 {
                return idx
            }
            let ve: usize = path + idx as i64 as usize * layout.BDPT_VERTEX_SIZE
            mem.fill(ve, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
            let e_pos: rec.Vec3f = linalg_shims.vec3_add(ro, rd)
            let e_n: rec.Vec3f = linalg_shims.vec3_neg(rd)
            mem.store_i32(ve + layout.BDPT_VERTEX_KIND, 1)
            mem.store_f32(ve + layout.BDPT_VERTEX_TIME, path_time)
            codec.write_f32x4(ve + layout.BDPT_VERTEX_BETA, beta)
            mem.store_f32(ve + layout.BDPT_VERTEX_PDF_FORWARD, pdf_fwd)
            codec.write_vec3f(ve + layout.BDPT_VERTEX_POSITION, e_pos)
            codec.write_vec3f(ve + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, e_n)
            codec.write_vec3f(ve + layout.BDPT_VERTEX_SHADING_NORMAL, e_n)
            mem.store_i32(ve + layout.BDPT_VERTEX_MATERIAL_ID, -1)
            mem.store_i32(ve + layout.BDPT_VERTEX_LIGHT_ID, -2)
            mem.store_i32(ve + layout.BDPT_VERTEX_IS_INFINITE, 1)
            return idx + 1
        }
        _ => {
            return idx_next
        }
    }
}

fn bdpt_random_walk_direct(sc: usize, lams: rec.F32x4, ro0: rec.Vec3f, rd0: rec.Vec3f, samp_ctx: usize, beta0: rec.F32x4, pdf0: f32, max_verts: i32, mode: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> i32 {
    let r: i32 = bdpt_random_walk_core(sc, lams, ro0, rd0, samp_ctx, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), beta0, pdf0, max_verts, mode, path, cam_md, diff_scale, ray_diff)
    return r
}

fn bdpt_random_walk_generic(sc: usize, lams: rec.F32x4, ro0: rec.Vec3f, rd0: rec.Vec3f, samp_ctx: usize, fn_1d: usize, fn_2d: usize, beta0: rec.F32x4, pdf0: f32, max_verts: i32, mode: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> i32 {
    let r: i32 = bdpt_random_walk_core(sc, lams, ro0, rd0, samp_ctx, fn_1d, fn_2d, beta0, pdf0, max_verts, mode, path, cam_md, diff_scale, ray_diff)
    return r
}

// Camera differentials exist only on the eye walk. Raw-ray callers and
// light paths start with the camera-based approximation instead.
pub fn bdpt_camera_diffs(sc: usize, ray: rec.Ray, pf: rec.Vec2f, lens: rec.Vec2f, time: f32, scale: f32, storage_value: usize) -> usize {
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    if texs == 0 {
        return 0
    }
    film_camera.camera_ray_diffs(sc + layout.PBRT_SCENE_CAMERA, pf, lens, time, scale, ray.origin, ray.direction, storage_value)
    return storage_value
}

fn bdpt_gen_camera_subpath_core(sc: usize, ray: rec.Ray, lams: rec.F32x4, samp_ctx: usize, fn_1d: usize, fn_2d: usize, use_direct: bool, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> i32 {
    let pdf_pos: usize = mem.stack(4, 4)
    let pdf_dir: usize = mem.stack(4, 4)
    if max_verts <= 0 {
        return 0
    }
    let rd: rec.Vec3f = ray.direction
    let rd_lsq: f32 = linalg_shims.vec3_len_sq(rd)
    if !(rd_lsq > 0.0 as f32) {
        return 0
    }
    mem.fill(path, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
    let ro: rec.Vec3f = ray.origin
    let one4: rec.F32x4 = splat4(1.0 as f32)
    mem.store_i32(path + layout.BDPT_VERTEX_KIND, 0)
    mem.store_f32(path + layout.BDPT_VERTEX_TIME, ray.time)
    codec.write_f32x4(path + layout.BDPT_VERTEX_BETA, one4)
    codec.write_vec3f(path + layout.BDPT_VERTEX_POSITION, ro)
    mem.store_i32(path + layout.BDPT_VERTEX_MATERIAL_ID, -1)
    mem.store_i32(path + layout.BDPT_VERTEX_LIGHT_ID, -1)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    bdpt_camera_pdf_we(cam, sc + layout.PBRT_SCENE_FILM, ray.time, ro, rd, pdf_pos, pdf_dir)
    let ppos: f32 = mem.load_f32(pdf_pos)
    let pdir: f32 = mem.load_f32(pdf_dir)
    let ck: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
    let clr: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let is_op0: bool = ck == 1
    let is_op: bool = is_op0 && !(clr > 0.0 as f32)
    // A perspective endpoint is never a delta vertex. A reverse ray
    // outside its projection still has a zero density in MIS.
    let oob_std: bool = ck != 0 && !(pdir > 0.0 as f32)
    mem.store_i32(path + layout.BDPT_VERTEX_DELTA, (if is_op { !(ppos > 0.0 as f32) } else { oob_std }) as i32)
    var n: i32 = 0
    if use_direct {
        let nd: i32 = bdpt_random_walk_direct(sc, lams, ro, rd, samp_ctx, one4, pdir, max_verts, 0, path, cam_md, diff_scale, ray_diff)
        n = nd
    } else {
        let ng: i32 = bdpt_random_walk_generic(sc, lams, ro, rd, samp_ctx, fn_1d, fn_2d, one4, pdir, max_verts, 0, path, cam_md, diff_scale, ray_diff)
        n = ng
    }
    if !(is_op && (n > 1)) {
        return n
    }
    let c1: usize = path + layout.BDPT_VERTEX_SIZE
    let c1_pf: usize = c1 + layout.BDPT_VERTEX_PDF_FORWARD
    let c1_ng_p: usize = c1 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL
    let c1_os: i32 = mem.load_i32(c1 + layout.BDPT_VERTEX_ON_SURFACE)
    var pf_op_f: f32 = 0.0
    if c1_os != 0 {
        let c1_ng: rec.Vec3f = codec.read_vec3f(c1_ng_p)
        let ac_op: f32 = linalg_shims.abs_dot_normal(rd, c1_ng)
        let pf_op: f32 = ppos * ac_op
        pf_op_f = pf_op
    } else {
        pf_op_f = ppos
    }
    mem.store_f32(c1_pf, pf_op_f)
    return n
}

fn bdpt_gen_camera_subpath_direct(sc: usize, ray: rec.Ray, lams: rec.F32x4, samp: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> i32 {
    let r: i32 = bdpt_gen_camera_subpath_core(sc, ray, lams, samp, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), true, max_verts, path, cam_md, diff_scale, ray_diff)
    return r
}

pub fn bdpt_gen_camera_subpath(sc: usize, ray: rec.Ray, lams: rec.F32x4, samp_ctx: usize, fn_1d: usize, fn_2d: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> i32 {
    let r: i32 = bdpt_gen_camera_subpath_core(sc, ray, lams, samp_ctx, fn_1d, fn_2d, false, max_verts, path, cam_md, diff_scale, ray_diff)
    return r
}

fn bdpt_gen_light_subpath_core(sc: usize, power_ls: usize, time: f32, lams: rec.F32x4, samp_ctx: usize, fn_1d: usize, fn_2d: usize, use_direct: bool, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32) -> i32 {
    let p_l_a: usize = mem.stack(4, 4)
    let les: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    if max_verts <= 0 {
        return 0
    }
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    if n_lights <= 0 {
        return 0
    }
    let u_ls: f32 = ffi.sample_f32(fn_1d, samp_ctx)
    let pick: rec.I32F32Result = lights.light_sampler_sample_remapped(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), u_ls, p_l_a)
    let lid: i32 = pick.a
    let p_l: f32 = mem.load_f32(p_l_a)
    let l_ok0: bool = lid >= 0
    let l_ok1: bool = lid < n_lights
    let l_ok2: bool = p_l > 0.0 as f32
    if !((l_ok0 && l_ok1) && l_ok2) {
        return 0
    }
    let ul0: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
    let ul1: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
    let u_tri: f32 = pick.b
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    if lights_2 == 0 {
        return 0
    }
    let lt: usize = lights_2 + lid as i64 as usize * layout.PBRT_LIGHT_SIZE
    let ok_le: i32 = light_sample_le(lt, meshes, ul0, ul1, u_tri, lams, les)
    if ok_le == 0 {
        return 0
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
        return 0
    }
    mem.fill(path, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
    let is_inf_l: i32 = light_is_infinite(lt)
    let pl_pos: f32 = p_l * le_pp
    let perr: rec.Vec3f = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POSITION_ERROR)
    let le_uv: rec.Vec2f = codec.read_vec2f(les + layout.LIGHT_LE_SAMPLE_UV)
    let v3: usize = path + layout.BDPT_VERTEX_PDF_FORWARD
    mem.store_i32(path + layout.BDPT_VERTEX_KIND, 1)
    mem.store_f32(path + layout.BDPT_VERTEX_TIME, time)
    codec.write_f32x4(path + layout.BDPT_VERTEX_BETA, le_L)
    mem.store_f32(v3, pl_pos)
    codec.write_vec3f(path + layout.BDPT_VERTEX_POSITION, le_p)
    codec.write_vec3f(path + layout.BDPT_VERTEX_POSITION_ERROR, perr)
    codec.write_vec3f(path + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, le_n)
    codec.write_vec3f(path + layout.BDPT_VERTEX_SHADING_NORMAL, le_n)
    codec.write_vec2f(path + layout.BDPT_VERTEX_UV, le_uv)
    mem.store_i32(path + layout.BDPT_VERTEX_MATERIAL_ID, -1)
    mem.store_i32(path + layout.BDPT_VERTEX_LIGHT_ID, lid)
    mem.store_i32(path + layout.BDPT_VERTEX_ON_SURFACE, le_hn)
    mem.store_i32(path + layout.BDPT_VERTEX_IS_INFINITE, is_inf_l)
    var acos: f32 = 0.0
    var ro_start: rec.Vec3f = rec.zero_vec3f()
    if le_hn != 0 {
        let acos_a: f32 = linalg_shims.abs_dot_normal(le_n, le_d)
        let ro_a: rec.Vec3f = ray_interaction.offset_ray_origin(le_p, perr, le_n, le_d)
        acos = acos_a
        ro_start = ro_a
    } else {
        acos = 1.0 as f32
        ro_start = le_p
    }
    let vbsc: rec.F32x4 = splat4(acos / (pl_pos * le_pd))
    let beta0: rec.F32x4 = vec.fmul_f32x4(le_L, vbsc)
    var nv: i32 = 0
    if use_direct {
        let nvd: i32 = bdpt_random_walk_direct(sc, lams, ro_start, le_d, samp_ctx, beta0, le_pd, max_verts, 1, path, cam_md, diff_scale, 0)
        nv = nvd
    } else {
        let nvg: i32 = bdpt_random_walk_generic(sc, lams, ro_start, le_d, samp_ctx, fn_1d, fn_2d, beta0, le_pd, max_verts, 1, path, cam_md, diff_scale, 0)
        nv = nvg
    }
    if is_inf_l == 0 {
        return nv
    }
    if nv > 1 {
        let p1: usize = path + layout.BDPT_VERTEX_SIZE
        let p1_pf: usize = p1 + layout.BDPT_VERTEX_PDF_FORWARD
        let p1_ng_p: usize = p1 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL
        let p1_os: i32 = mem.load_i32(p1 + layout.BDPT_VERTEX_ON_SURFACE)
        var pf_i1_f: f32 = 0.0
        if p1_os != 0 {
            let p1_ng: rec.Vec3f = codec.read_vec3f(p1_ng_p)
            let ac_i1: f32 = linalg_shims.abs_dot_normal(le_d, p1_ng)
            let pf_i1: f32 = le_pp * ac_i1
            pf_i1_f = pf_i1
        } else {
            pf_i1_f = le_pp
        }
        mem.store_f32(p1_pf, pf_i1_f)
    }
    let inf_d: f32 = infinite_light_density(sc, power_ls, le_d, time)
    mem.store_f32(v3, inf_d)
    return nv
}

fn bdpt_gen_light_subpath_direct(sc: usize, power_ls: usize, time: f32, lams: rec.F32x4, samp: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32) -> i32 {
    let r: i32 = bdpt_gen_light_subpath_core(sc, power_ls, time, lams, samp, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), true, max_verts, path, cam_md, diff_scale)
    return r
}

pub fn bdpt_gen_light_subpath(sc: usize, power_ls: usize, time: f32, lams: rec.F32x4, samp_ctx: usize, fn_1d: usize, fn_2d: usize, max_verts: i32, path: usize, cam_md: usize, diff_scale: f32) -> i32 {
    let r: i32 = bdpt_gen_light_subpath_core(sc, power_ls, time, lams, samp_ctx, fn_1d, fn_2d, false, max_verts, path, cam_md, diff_scale)
    return r
}

fn remap0(f: f32) -> f32 {
    let r: f32 = if (f < 0.0 as f32 || f > 0.0 as f32) { f } else { 1.0 as f32 }
    return r
}

fn bdpt_mis_weight(sc: usize, power_ls: usize, light_verts: usize, cam_verts: usize, sampled: usize, s: i32, t: i32, lams: rec.F32x4, cached_bpdf_qs: f32, cached_bpdf_pt: f32, splat_sc: f32, inv_splat_sc: f32) -> f32 {
    if (s + t) == 2 {
        return 1.0 as f32
    }
    let has_qs: bool = s > 0
    let has_pt: bool = t > 0
    let has_qsm: bool = s > 1
    let has_ptm: bool = t > 1
    let sm1: i32 = s - 1
    let tm1: i32 = t - 1
    let sm2: i32 = s - 2
    let tm2: i32 = t - 2
    let qs_arr: usize = if has_qs { light_verts + sm1 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let pt_arr: usize = if has_pt { cam_verts + tm1 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let qsm: usize = if has_qsm { light_verts + sm2 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let ptm: usize = if has_ptm { cam_verts + tm2 as i64 as usize * layout.BDPT_VERTEX_SIZE } else { 0 }
    let is_s1: bool = s == 1
    let is_t1: bool = t == 1
    let qs: usize = if is_s1 { sampled } else { qs_arr }
    let pt: usize = if is_t1 { sampled } else { pt_arr }
    var saved_pt_d: i32 = 0
    if has_pt {
        let pt_dp: usize = pt + layout.BDPT_VERTEX_DELTA
        let bak_pt_d: i32 = mem.load_i32(pt_dp)
        mem.store_i32(pt_dp, 0)
        saved_pt_d = bak_pt_d
    } else {
        saved_pt_d = 0
    }
    var saved_qs_d: i32 = 0
    if has_qs {
        let qs_dp: usize = qs + layout.BDPT_VERTEX_DELTA
        let bak_qs_d: i32 = mem.load_i32(qs_dp)
        mem.store_i32(qs_dp, 0)
        saved_qs_d = bak_qs_d
    } else {
        saved_qs_d = 0
    }
    var saved_pt_pr: f32 = 0.0
    if has_pt {
        let pt_prp: usize = pt + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_pt_pr: f32 = mem.load_f32(pt_prp)
        var np_pt: f32 = 0.0
        if has_qs {
            if cached_bpdf_qs >= 0.0 as f32 {
                let np_pt_sc: f32 = vertex_convert_density(qs, cached_bpdf_qs, pt)
                np_pt = np_pt_sc
            } else {
                let np_pt_se: f32 = vertex_pdf(sc, qs, qsm, pt, lams)
                np_pt = np_pt_se
            }
        } else {
            let np_pt_0: f32 = vertex_pdf_light_origin(sc, power_ls, pt, ptm)
            np_pt = np_pt_0
        }
        mem.store_f32(pt_prp, np_pt)
        saved_pt_pr = bak_pt_pr
    } else {
        saved_pt_pr = 0.0 as f32
    }
    var saved_ptm_pr: f32 = 0.0
    if has_ptm {
        let ptm_prp: usize = ptm + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_ptm_pr: f32 = mem.load_f32(ptm_prp)
        var np_ptm: f32 = 0.0
        if has_qs {
            let np_ptm_s: f32 = vertex_pdf(sc, pt, qs, ptm, lams)
            np_ptm = np_ptm_s
        } else {
            let np_ptm_0: f32 = vertex_pdf_light(sc, pt, ptm)
            np_ptm = np_ptm_0
        }
        mem.store_f32(ptm_prp, np_ptm)
        saved_ptm_pr = bak_ptm_pr
    } else {
        saved_ptm_pr = 0.0 as f32
    }
    var saved_qs_pr: f32 = 0.0
    if has_qs {
        let qs_prp: usize = qs + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_qs_pr: f32 = mem.load_f32(qs_prp)
        var np_qs: f32 = 0.0
        if cached_bpdf_pt >= 0.0 as f32 {
            let np_qs_c: f32 = vertex_convert_density(pt, cached_bpdf_pt, qs)
            np_qs = np_qs_c
        } else {
            let np_qs_e: f32 = vertex_pdf(sc, pt, ptm, qs, lams)
            np_qs = np_qs_e
        }
        mem.store_f32(qs_prp, np_qs)
        saved_qs_pr = bak_qs_pr
    } else {
        saved_qs_pr = 0.0 as f32
    }
    var saved_qsm_pr: f32 = 0.0
    if has_qsm {
        let qsm_prp: usize = qsm + layout.BDPT_VERTEX_PDF_REVERSE
        let bak_qsm_pr: f32 = mem.load_f32(qsm_prp)
        let np_qsm: f32 = vertex_pdf(sc, qs, pt, qsm, lams)
        mem.store_f32(qsm_prp, np_qsm)
        saved_qsm_pr = bak_qsm_pr
    } else {
        saved_qsm_pr = 0.0 as f32
    }
    var ci: i32 = tm1
    var ri_c: f32 = 1.0 as f32
    var sum_c: f32 = 0.0 as f32
    var li: i32 = 0
    var ri_l: f32 = 0.0
    var sum_l: f32 = 0.0
    loop {
        if ci <= 0 {
            li = sm1
            ri_l = 1.0 as f32
            sum_l = sum_c
            break
        }
        let ci64: i64 = ci as i64
        let cim1: i64 = ci64 - 1
        let cv: usize = cam_verts + ci64 as usize * layout.BDPT_VERTEX_SIZE
        let cvm_dp: usize = (cam_verts + cim1 as usize * layout.BDPT_VERTEX_SIZE) + layout.BDPT_VERTEX_DELTA
        let cv_pf: f32 = mem.load_f32(cv + layout.BDPT_VERTEX_PDF_FORWARD)
        let cv_pr: f32 = mem.load_f32(cv + layout.BDPT_VERTEX_PDF_REVERSE)
        let cv_d: i32 = mem.load_i32(cv + layout.BDPT_VERTEX_DELTA)
        let cvm_d: i32 = mem.load_i32(cvm_dp)
        let r_num: f32 = remap0(cv_pr)
        let r_den: f32 = remap0(cv_pf)
        let ri_c1: f32 = ri_c * (r_num / r_den)
        let sc_mul: f32 = if ci == 1 { inv_splat_sc } else { 1.0 as f32 }
        let ri_c2: f32 = ri_c1 * sc_mul
        let nd0: bool = cv_d == 0
        let both_nd: bool = nd0 && (cvm_d == 0)
        let sum_c1: f32 = if both_nd { sum_c + ri_c2 } else { sum_c }
        let ci_next: i32 = ci - 1
        ci = ci_next
        ri_c = ri_c2
        sum_c = sum_c1
    }
    while !(li < 0) {
        let li64: i64 = li as i64
        let lv: usize = if is_s1 { sampled } else { light_verts + li64 as usize * layout.BDPT_VERTEX_SIZE }
        let lv_pf: f32 = mem.load_f32(lv + layout.BDPT_VERTEX_PDF_FORWARD)
        let lv_pr: f32 = mem.load_f32(lv + layout.BDPT_VERTEX_PDF_REVERSE)
        let lv_d: i32 = mem.load_i32(lv + layout.BDPT_VERTEX_DELTA)
        let lr_num: f32 = remap0(lv_pr)
        let lr_den: f32 = remap0(lv_pf)
        let ri_l1: f32 = ri_l * (lr_num / lr_den)
        var dl_prev_b: bool = false
        if li > 0 {
            let lvm_dp: usize = (light_verts + (li64 - 1) as usize * layout.BDPT_VERTEX_SIZE) + layout.BDPT_VERTEX_DELTA
            let lvm_d: i32 = mem.load_i32(lvm_dp)
            let dlp_b: bool = lvm_d != 0
            dl_prev_b = dlp_b
        } else {
            let dl0_b: bool = vertex_is_delta_light(sc, lv)
            dl_prev_b = dl0_b
        }
        let lnd0: bool = lv_d == 0
        let lboth: bool = lnd0 && !dl_prev_b
        let sum_l1: f32 = if lboth { sum_l + ri_l1 } else { sum_l }
        let li_next: i32 = li - 1
        li = li_next
        ri_l = ri_l1
        sum_l = sum_l1
    }
    let sum_fin: f32 = if is_t1 { sum_l * splat_sc } else { sum_l }
    let w_raw: f32 = 1.0 as f32 / (1.0 as f32 + sum_fin)
    let w_fin: f32 = if (w_raw - w_raw) == 0.0 as f32 { w_raw } else { 0.0 as f32 }
    if has_qsm {
        mem.store_f32(qsm + layout.BDPT_VERTEX_PDF_REVERSE, saved_qsm_pr)
    }
    if has_qs {
        mem.store_f32(qs + layout.BDPT_VERTEX_PDF_REVERSE, saved_qs_pr)
    }
    if has_ptm {
        mem.store_f32(ptm + layout.BDPT_VERTEX_PDF_REVERSE, saved_ptm_pr)
    }
    if has_pt {
        mem.store_f32(pt + layout.BDPT_VERTEX_PDF_REVERSE, saved_pt_pr)
    }
    if has_qs {
        mem.store_i32(qs + layout.BDPT_VERTEX_DELTA, saved_qs_d)
    }
    if !has_pt {
        return w_fin
    }
    mem.store_i32(pt + layout.BDPT_VERTEX_DELTA, saved_pt_d)
    return w_fin
}

fn bdpt_connect_core(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp_ctx: usize, fn_1d: usize, fn_2d: usize, out_praster: usize, out_has_praster: usize, has_iface: i32, splat_sc: f32, inv_splat_sc: f32) -> rec.F32x4 {
    let sampled: usize = mem.stack(layout.BDPT_VERTEX_SIZE, 16)
    let cs: usize = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let p_l_a: usize = mem.stack(4, 4)
    let err_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let nl_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let bpdf_qs_a: usize = mem.stack(4, 4)
    let bpdf_pt_a: usize = mem.stack(4, 4)
    mem.store_i32(out_has_praster, 0)
    let s_neg: bool = s < 0
    let t_lt1: bool = t < 1
    let s0_t1_a: bool = s == 0
    let s0_bad: bool = s0_t1_a && (t < 2)
    let s1_t1_a: bool = s == 1
    let s11_bad: bool = s1_t1_a && (t == 1)
    let st_b0: bool = s_neg || t_lt1
    if st_b0 || (s0_bad || s11_bad) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let t_gt1: bool = t > 1
    if t_gt1 && (s != 0) {
        let ct_tp: usize = (cam_verts + (t - 1) as i64 as usize * layout.BDPT_VERTEX_SIZE) + layout.BDPT_VERTEX_KIND
        let ct_t: i32 = mem.load_i32(ct_tp)
        if ct_t == 1 {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
    }
    var L_raw: rec.F32x4 = rec.zero_f32x4()
    var c_bpdf_qs: f32 = 0.0
    var c_bpdf_pt: f32 = 0.0
    if s == 0 {
        let tm1_0: i32 = t - 1
        let tm2_0: i32 = t - 2
        let pt_0: usize = cam_verts + tm1_0 as i64 as usize * layout.BDPT_VERTEX_SIZE
        let ptm_0: usize = cam_verts + tm2_0 as i64 as usize * layout.BDPT_VERTEX_SIZE
        let pt0_isl: bool = vertex_is_light(pt_0)
        if !pt0_isl {
            return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
        }
        let le_0: rec.F32x4 = vertex_le(sc, pt_0, ptm_0, lams)
        let b_0: rec.F32x4 = codec.read_f32x4(pt_0 + layout.BDPT_VERTEX_BETA)
        let L_s0: rec.F32x4 = vec.fmul_f32x4(le_0, b_0)
        L_raw = L_s0
        c_bpdf_qs = -1.0 as f32
        c_bpdf_pt = -1.0 as f32
    } else {
        if t == 1 {
            let qs_1: usize = light_verts + (s - 1) as i64 as usize * layout.BDPT_VERTEX_SIZE
            let qs1_c: bool = vertex_is_connectible(sc, qs_1, lams)
            if !qs1_c {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let u_c1: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
            let cam: usize = sc + layout.PBRT_SCENE_CAMERA
            let qs1_p: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_POSITION)
            let ok_c1: i32 = bdpt_camera_sample_wi(cam, sc + layout.PBRT_SCENE_FILM, mem.load_f32(qs_1 + layout.BDPT_VERTEX_TIME), qs1_p, u_c1, cs)
            if ok_c1 == 0 {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let cs_Wi: f32 = mem.load_f32(cs + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT)
            let cs_dir: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_WI)
            let cs_pdf: f32 = mem.load_f32(cs + layout.BDPT_CAMERA_WI_SAMPLE_PDF)
            let cs_pr: rec.Vec2f = codec.read_vec2f(cs + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
            let cs_pl: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_LENS)
            let cs_nl: rec.Vec3f = codec.read_vec3f(cs + layout.BDPT_CAMERA_WI_SAMPLE_LENS_NORMAL)
            if !(cs_pdf > 0.0 as f32) {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            mem.fill(sampled, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
            codec.write_vec2f(out_praster, cs_pr)
            mem.store_i32(out_has_praster, 1)
            let ck_t1: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
            let cam_ons: i32 = if ck_t1 == 2 { 0 } else { 1 }
            let c_beta: rec.F32x4 = splat4(cs_Wi / cs_pdf)
            mem.store_i32(sampled + layout.BDPT_VERTEX_KIND, 0)
            mem.store_f32(sampled + layout.BDPT_VERTEX_TIME, mem.load_f32(qs_1 + layout.BDPT_VERTEX_TIME))
            codec.write_f32x4(sampled + layout.BDPT_VERTEX_BETA, c_beta)
            codec.write_vec3f(sampled + layout.BDPT_VERTEX_POSITION, cs_pl)
            codec.write_vec3f(sampled + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, cs_nl)
            codec.write_vec3f(sampled + layout.BDPT_VERTEX_SHADING_NORMAL, cs_nl)
            mem.store_i32(sampled + layout.BDPT_VERTEX_MATERIAL_ID, -1)
            mem.store_i32(sampled + layout.BDPT_VERTEX_LIGHT_ID, -1)
            mem.store_i32(sampled + layout.BDPT_VERTEX_ON_SURFACE, cam_ons)
            let qs1_b: rec.F32x4 = codec.read_f32x4(qs_1 + layout.BDPT_VERTEX_BETA)
            let qs1_f: rec.F32x4 = vertex_f_and_pdf_lam(sc, qs_1, sampled, lams, 1, bpdf_qs_a)
            let bpdf_qs_t1: f32 = mem.load_f32(bpdf_qs_a)
            let lt1_1: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(qs1_b, qs1_f), c_beta)
            let qs1_os: i32 = mem.load_i32(qs_1 + layout.BDPT_VERTEX_ON_SURFACE)
            var lt1_2: rec.F32x4 = rec.zero_f32x4()
            if qs1_os != 0 {
                let qs1_wo: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_WO)
                let qs1_ng: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
                let qs1_ns: rec.Vec3f = codec.read_vec3f(qs_1 + layout.BDPT_VERTEX_SHADING_NORMAL)
                let ac_t1: f32 = linalg_shims.abs_dot_normal(cs_dir, qs1_ns)
                let csn_t1: f32 = bdpt_correct_shading_normal(qs1_ng, qs1_ns, qs1_wo, cs_dir, 1)
                let vac_t1: rec.F32x4 = splat4(ac_t1 * csn_t1)
                let lt1_c: rec.F32x4 = vec.fmul_f32x4(lt1_1, vac_t1)
                lt1_2 = lt1_c
            } else {
                lt1_2 = lt1_1
            }
            let t1_blk: i32 = spectrum.spec_is_black(lt1_2)
            if t1_blk != 0 {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let v_t1: bool = bdpt_unoccluded_ex(sc, qs_1, sampled, has_iface)
            if !v_t1 {
                return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
            }
            let vcsc: rec.F32x4 = splat4(splat_sc)
            let L_t1: rec.F32x4 = vec.fmul_f32x4(lt1_2, vcsc)
            L_raw = L_t1
            c_bpdf_qs = bpdf_qs_t1
            c_bpdf_pt = -1.0 as f32
        } else {
            if s == 1 {
                let pt_1: usize = cam_verts + (t - 1) as i64 as usize * layout.BDPT_VERTEX_SIZE
                let pt1_c: bool = vertex_is_connectible(sc, pt_1, lams)
                if !pt1_c {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let u_ls1: f32 = ffi.sample_f32(fn_1d, samp_ctx)
                let pick1: rec.I32F32Result = lights.light_sampler_sample_remapped(power_ls, rec.zero_vec3f(), rec.zero_vec3f(), u_ls1, p_l_a)
                let lid1: i32 = pick1.a
                let p_l1: f32 = mem.load_f32(p_l_a)
                let n_lights1: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
                let ok_l10: bool = lid1 >= 0
                let ok_l10b: bool = lid1 < n_lights1
                let ok_l11: bool = p_l1 > 0.0 as f32
                if !((ok_l10 && ok_l10b) && ok_l11) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let u_l2: rec.Vec2f = ffi.sample_vec2f(fn_2d, samp_ctx)
                let u_lt1: f32 = pick1.b
                let lights1: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                let meshes1: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                if lights1 == 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let lt1: usize = lights1 + lid1 as i64 as usize * layout.PBRT_LIGHT_SIZE
                let pt1_p: rec.Vec3f = bdpt_light_origin(sc, pt_1, lams)
                let pt1_ns: rec.Vec3f = codec.read_vec3f(pt_1 + layout.BDPT_VERTEX_SHADING_NORMAL)
                let ls1: rec.LightLiSample = lights.bdpt_sample_li(lt1, meshes1, pt1_p, pt1_ns, u_l2, u_lt1, lams, nl_a, err_a)
                let ls1_L: rec.F32x4 = ls1.radiance
                let ls1_wi: rec.Vec3f = ls1.wi
                let ls1_pdf: f32 = ls1.pdf
                let ls1_pl: rec.Vec3f = ls1.point
                let v1_ok: bool = ls1.valid != 0
                let p1_ok: bool = ls1_pdf > 0.0 as f32
                let lblk1: i32 = spectrum.spec_is_black(ls1_L)
                let nlblk1: bool = lblk1 == 0
                if !((v1_ok && p1_ok) && nlblk1) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                mem.fill(sampled, 0, layout.BDPT_VERTEX_SIZE as i64 as usize)
                let nl1: rec.Vec3f = codec.read_vec3f(nl_a)
                let kind1: i32 = mem.load_i32(lt1)
                let is_inf1: i32 = light_is_infinite(lt1)
                let perr1: rec.Vec3f = codec.read_vec3f(err_a)
                let vid1: rec.F32x4 = splat4(1.0 as f32 / (ls1_pdf * p_l1))
                let l_beta1: rec.F32x4 = vec.fmul_f32x4(ls1_L, vid1)
                mem.store_i32(sampled + layout.BDPT_VERTEX_KIND, 1)
                mem.store_f32(sampled + layout.BDPT_VERTEX_TIME, mem.load_f32(cam_verts + layout.BDPT_VERTEX_TIME))
                codec.write_f32x4(sampled + layout.BDPT_VERTEX_BETA, l_beta1)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_POSITION, ls1_pl)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_POSITION_ERROR, perr1)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, nl1)
                codec.write_vec3f(sampled + layout.BDPT_VERTEX_SHADING_NORMAL, nl1)
                mem.store_i32(sampled + layout.BDPT_VERTEX_MATERIAL_ID, -1)
                mem.store_i32(sampled + layout.BDPT_VERTEX_LIGHT_ID, lid1)
                mem.store_i32(sampled + layout.BDPT_VERTEX_ON_SURFACE, (kind1 == 3) as i32)
                mem.store_i32(sampled + layout.BDPT_VERTEX_IS_INFINITE, is_inf1)
                let pf_s1: f32 = vertex_pdf_light_origin(sc, power_ls, sampled, pt_1)
                mem.store_f32(sampled + layout.BDPT_VERTEX_PDF_FORWARD, pf_s1)
                let pt1_b: rec.F32x4 = codec.read_f32x4(pt_1 + layout.BDPT_VERTEX_BETA)
                let pt1_f: rec.F32x4 = vertex_f_and_pdf_lam(sc, pt_1, sampled, lams, 0, bpdf_pt_a)
                let bpdf_pt_s1: f32 = mem.load_f32(bpdf_pt_a)
                let ls1_1: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(pt1_b, pt1_f), l_beta1)
                let pt1_os: i32 = mem.load_i32(pt_1 + layout.BDPT_VERTEX_ON_SURFACE)
                var L_s1: rec.F32x4 = rec.zero_f32x4()
                if pt1_os != 0 {
                    let ac_s1: f32 = linalg_shims.abs_dot_normal(ls1_wi, pt1_ns)
                    let vac_s1: rec.F32x4 = splat4(ac_s1)
                    let ls1_c: rec.F32x4 = vec.fmul_f32x4(ls1_1, vac_s1)
                    L_s1 = ls1_c
                } else {
                    L_s1 = ls1_1
                }
                let s1_blk: i32 = spectrum.spec_is_black(L_s1)
                if s1_blk != 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let v_s1: bool = bdpt_unoccluded_ex(sc, pt_1, sampled, has_iface)
                if !v_s1 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                L_raw = L_s1
                c_bpdf_qs = -1.0 as f32
                c_bpdf_pt = bpdf_pt_s1
            } else {
                let sm1_g: i32 = s - 1
                let tm1_g: i32 = t - 1
                let qs_g: usize = light_verts + sm1_g as i64 as usize * layout.BDPT_VERTEX_SIZE
                let pt_g: usize = cam_verts + tm1_g as i64 as usize * layout.BDPT_VERTEX_SIZE
                let qsg_c: bool = vertex_is_connectible(sc, qs_g, lams)
                let ptg_c: bool = vertex_is_connectible(sc, pt_g, lams)
                if !(qsg_c && ptg_c) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let qsg_b: rec.F32x4 = codec.read_f32x4(qs_g + layout.BDPT_VERTEX_BETA)
                let ptg_b: rec.F32x4 = codec.read_f32x4(pt_g + layout.BDPT_VERTEX_BETA)
                let fq: rec.F32x4 = vertex_f_and_pdf_lam(sc, qs_g, pt_g, lams, 1, bpdf_qs_a)
                let fq_blk: i32 = spectrum.spec_is_black(fq)
                if fq_blk != 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let fp: rec.F32x4 = vertex_f_and_pdf_lam(sc, pt_g, qs_g, lams, 0, bpdf_pt_a)
                let bpdf_qs_g: f32 = mem.load_f32(bpdf_qs_a)
                let bpdf_pt_g: f32 = mem.load_f32(bpdf_pt_a)
                let lg2: rec.F32x4 = vec.fmul_f32x4(vec.fmul_f32x4(vec.fmul_f32x4(qsg_b, fq), fp), ptg_b)
                let g_blk: i32 = spectrum.spec_is_black(lg2)
                if g_blk != 0 {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let gv: f32 = bdpt_g_ex(sc, qs_g, pt_g, has_iface)
                if !(gv > 0.0 as f32) {
                    return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                let qsg_os: i32 = mem.load_i32(qs_g + layout.BDPT_VERTEX_ON_SURFACE)
                var gv_fin: f32 = 0.0
                if qsg_os != 0 {
                    let qsg_p: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_POSITION)
                    let ptg_p: rec.Vec3f = codec.read_vec3f(pt_g + layout.BDPT_VERTEX_POSITION)
                    let qsg_wo: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_WO)
                    let qsg_ng: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
                    let qsg_ns: rec.Vec3f = codec.read_vec3f(qs_g + layout.BDPT_VERTEX_SHADING_NORMAL)
                    let dq2p: rec.Vec3f = linalg_shims.vec3_sub(ptg_p, qsg_p)
                    let wq2p: rec.Vec3f = linalg_shims.vec3_normalize(dq2p)
                    let csn_g: f32 = bdpt_correct_shading_normal(qsg_ng, qsg_ns, qsg_wo, wq2p, 1)
                    let gv_c: f32 = gv * csn_g
                    gv_fin = gv_c
                } else {
                    gv_fin = gv
                }
                let vgv: rec.F32x4 = splat4(gv_fin)
                let L_gen: rec.F32x4 = vec.fmul_f32x4(lg2, vgv)
                L_raw = L_gen
                c_bpdf_qs = bpdf_qs_g
                c_bpdf_pt = bpdf_pt_g
            }
        }
    }
    let r_blk: i32 = spectrum.spec_is_black(L_raw)
    if r_blk != 0 {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let mw: f32 = bdpt_mis_weight(sc, power_ls, light_verts, cam_verts, sampled, s, t, lams, c_bpdf_qs, c_bpdf_pt, splat_sc, inv_splat_sc)
    let vmw: rec.F32x4 = splat4(mw)
    return vec.fmul_f32x4(L_raw, vmw)
}

fn bdpt_connect_direct(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp: usize, out_praster: usize, out_has_praster: usize, has_iface: i32, splat_sc: f32, inv_splat_sc: f32) -> rec.F32x4 {
    let r: rec.F32x4 = bdpt_connect_core(sc, power_ls, lams, light_verts, cam_verts, s, t, samp, mem.function(film_camera.sampler_get_1d), mem.function(film_camera.sampler_get_2d), out_praster, out_has_praster, has_iface, splat_sc, inv_splat_sc)
    return r
}

pub fn bdpt_connect_ex(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp_ctx: usize, fn_1d: usize, fn_2d: usize, out_praster: usize, out_has_praster: usize, has_iface: i32) -> rec.F32x4 {
    let ss: rec.F32F32Result = bdpt_compute_splat_scale(sc)
    let r: rec.F32x4 = bdpt_connect_core(sc, power_ls, lams, light_verts, cam_verts, s, t, samp_ctx, fn_1d, fn_2d, out_praster, out_has_praster, has_iface, ss.a, ss.b)
    return r
}

fn bdpt_connect(sc: usize, power_ls: usize, lams: rec.F32x4, light_verts: usize, cam_verts: usize, s: i32, t: i32, samp_ctx: usize, fn_1d: usize, fn_2d: usize, out_praster: usize, out_has_praster: usize) -> rec.F32x4 {
    let hi: i32 = scene_has_interface(sc)
    let r: rec.F32x4 = bdpt_connect_ex(sc, power_ls, lams, light_verts, cam_verts, s, t, samp_ctx, fn_1d, fn_2d, out_praster, out_has_praster, hi)
    return r
}

// Return {camera, light, allocation}. The two disjoint paths each have room
// for maxDepth + 2 vertices. Stack space is only an optimization, not a limit.
pub fn bdpt_paths(local: usize, depth: i32) -> rec.AddrAddrAddrResult {
    let md: i32 = if depth < 0 { 0 } else { depth }
    if !(md > 2147483644) {
        var visit_paths: bool = false
        let count: i64 = md as u32 as i64 + 2
        var cam: usize = 0
        var heap: usize = 0
        if count as u64 <= 64 as u64 {
            cam = local
            heap = 0
            visit_paths = true
        } else {
            let mem_value: usize = ffi.lml_alloc(((count << 1) as usize * layout.BDPT_VERTEX_SIZE) as i64)
            if mem_value != 0 {
                cam = mem_value
                heap = mem_value
                visit_paths = true
            }
        }
        if visit_paths {
            let a: rec.AddrAddrAddrResult = rec.AddrAddrAddrResult { a: cam, b: 0, c: 0 }
            let b: rec.AddrAddrAddrResult = vec.with_addr_addr_addr_result_1(a, cam + count as usize * layout.BDPT_VERTEX_SIZE)
            let result: rec.AddrAddrAddrResult = vec.with_addr_addr_addr_result_2(b, heap)
            return result
        }
    }
    args_log.error_exit(mem.literal("BDPT path storage exceeds the available size"))
    return rec.zero_addr_addr_addr_result()
}

fn bdpt_li_ex(sc: usize, power_ls: usize, ray: rec.Ray, swl: rec.SampledWavelengths, samp: usize, has_iface: i32, splat_sc: f32, inv_splat_sc: f32, cam_verts: usize, light_verts: usize, cam_md: usize, diff_scale: f32, ray_diff: usize) -> rec.F32x4 {
    let pr_new: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let has_pr: usize = mem.stack(4, 4)
    let lams: rec.F32x4 = swl.lambda
    let md_raw: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let max_depth: i32 = if md_raw < 0 { 0 } else { md_raw }
    let max_cam: i32 = max_depth + 2
    let max_light: i32 = max_depth + 1
    let n_cam: i32 = bdpt_gen_camera_subpath_direct(sc, ray, lams, samp, max_cam, cam_verts, cam_md, diff_scale, ray_diff)
    let n_light: i32 = bdpt_gen_light_subpath_direct(sc, power_ls, ray.time, lams, samp, max_light, light_verts, cam_md, diff_scale)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    var t: i32 = 1
    var L_tot: rec.F32x4 = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    while !(t > n_cam) {
        var s: i32 = 0
        var L_s: rec.F32x4 = L_tot
        var L_after_s: rec.F32x4 = rec.zero_f32x4()
        loop {
            if s > n_light {
                L_after_s = L_s
                break
            }
            let depth: i32 = (s + t) - 2
            let s_eq1: bool = s == 1
            let both1: bool = s_eq1 && (t == 1)
            var L_s_next: rec.F32x4 = rec.zero_f32x4()
            if both1 || (depth as u32 > max_depth as u32) {
                L_s_next = L_s
            } else {
                let Lp: rec.F32x4 = bdpt_connect_direct(sc, power_ls, lams, light_verts, cam_verts, s, t, samp, pr_new, has_pr, has_iface, splat_sc, inv_splat_sc)
                if t == 1 {
                    let lp_blk: i32 = spectrum.spec_is_black(Lp)
                    let hpr: i32 = mem.load_i32(has_pr)
                    let sp_ok0: bool = lp_blk == 0
                    if sp_ok0 && (hpr != 0) {
                        let pr: rec.Vec2f = codec.read_vec2f(pr_new)
                        film_camera.film_add_splat_f(film, pr, Lp, swl)
                        L_s_next = L_s
                    } else {
                        L_s_next = L_s
                    }
                } else {
                    let L_acc: rec.F32x4 = vec.fadd_f32x4(L_s, Lp)
                    L_s_next = L_acc
                }
            }
            let s1: i32 = s + 1
            s = s1
            L_s = L_s_next
        }
        let t1: i32 = t + 1
        t = t1
        L_tot = L_after_s
    }
    return L_tot
}

fn bdpt_li(sc: usize, power_ls: usize, ray: rec.Ray, swl: rec.SampledWavelengths, samp: usize) -> rec.F32x4 {
    let local_paths: usize = mem.stack(24576, 16)
    let min_diffs: usize = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 4)
    film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, min_diffs)
    let count: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let scale: f32 = film_camera.camera_diff_scale(count)
    let fixed: bool = scene.scene_jitter_disabled(sc, 1)
    let ds: f32 = if fixed { 1.0 as f32 } else { scale }
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let paths: rec.AddrAddrAddrResult = bdpt_paths(local_paths, max_depth)
    let hi: i32 = scene_has_interface(sc)
    let ss: rec.F32F32Result = bdpt_compute_splat_scale(sc)
    let r: rec.F32x4 = bdpt_li_ex(sc, power_ls, ray, swl, samp, hi, ss.a, ss.b, paths.a, paths.b, min_diffs, ds, 0)
    ffi.lml_free(paths.c)
    return r
}

fn bdpt_tile_worker(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, vctx: usize) {
    let rd_storage: usize = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 4)
    let local_paths: usize = mem.stack(24576, 16)
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let w_cam_a: usize = mem.stack(4, 4)
    let cmd_p: usize = vctx + layout.BDPT_RENDER_CTX_CAMERA_DIFFERENTIALS
    let sc: usize = mem.load_usize(vctx + layout.BDPT_RENDER_CTX_SCENE)
    let max_depth: i32 = mem.load_i32(sc + layout.PBRT_SCENE_MAX_DEPTH)
    let paths: rec.AddrAddrAddrResult = bdpt_paths(local_paths, max_depth)
    let cam_verts: usize = paths.a
    let light_verts: usize = paths.b
    let heap: usize = paths.c
    let power_ls: usize = mem.load_usize(vctx + layout.BDPT_RENDER_CTX_POWER_SAMPLER)
    let has_iface: i32 = mem.load_i32(vctx + layout.BDPT_RENDER_CTX_HAS_INTERFACE)
    let splat_sc: f32 = mem.load_f32(vctx + layout.BDPT_RENDER_CTX_SPLAT_SCALE)
    let inv_splat_sc: f32 = mem.load_f32(vctx + layout.BDPT_RENDER_CTX_INVERSE_SPLAT_SCALE)
    let diff_scale: f32 = mem.load_f32(vctx + layout.BDPT_RENDER_CTX_DIFFERENTIAL_SCALE)
    let cam: usize = sc + layout.PBRT_SCENE_CAMERA
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let flt: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let sk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let seed: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
    let fw_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let fh_sr: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let ir0: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir: f32 = if ir0 > 0.0 as f32 { ir0 } else { 1.0 as f32 }
    let mc: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let film_pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let sensor_lut: usize = film_camera.film_sensor_lut(film)
    let fpix_ok: bool = film_pix != 0
    let fw64: i64 = fw_sr as i64
    scene.scene_init_sampler(sc, samp, sk, spp, seed)
    film_camera.sampler_set_resolution(samp, fw_sr, fh_sr)
    var py: i32 = y0
    while !(py >= y1) {
        let pyf: f32 = py as f32
        let py_ge0: bool = py >= 0
        let py_ok: bool = (py_ge0 && (py < fh_sr)) && fpix_ok
        let frow: i64 = py as i64 * fw64
        var px: i32 = x0
        while !(px >= x1) {
            let pxf: f32 = px as f32
            var s: i32 = 0
            var acc_rgbw: rec.F64x4 = rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }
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
                var L: rec.F32x4 = rec.zero_f32x4()
                if w_cam > 0.0 as f32 {
                    let ray_diff: usize = bdpt_camera_diffs(sc, ray, p_film, u_lens, u_time, diff_scale, rd_storage)
                    let L0: rec.F32x4 = bdpt_li_ex(sc, power_ls, ray, swl, samp, has_iface, splat_sc, inv_splat_sc, cam_verts, light_verts, cmd_p, diff_scale, ray_diff)
                    let vw_cam: rec.F32x4 = splat4(w_cam)
                    let L_scaled: rec.F32x4 = vec.fmul_f32x4(L0, vw_cam)
                    L = L_scaled
                } else {
                    L = rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
                }
                film_aux.spectral_sample(film, px, py, L, swl, fw)
                let acc_next: rec.F64x4 = film_camera.film_accum_sample(acc_rgbw, sensor_lut, L, swl, fw, ir, mc)
                let s1: i32 = s + 1
                s = s1
                acc_rgbw = acc_next
            }
            let px_ge0: bool = px >= 0
            if (px_ge0 && (px < fw_sr)) && py_ok {
                let fp: usize = film_pix + (frow + px as i64) as usize * 32
                let cur4: rec.F64x4 = codec.read_f64x4(fp)
                codec.write_f64x4(fp, vec.fadd_f64x4(cur4, acc_rgbw))
            }
            let px1: i32 = px + 1
            px = px1
        }
        let py1: i32 = py + 1
        py = py1
    }
    ffi.lml_free(heap)
}

// Apply the integrator scale without narrowing the accumulated splats.
pub fn film_scale_splats(film: usize, scale: f32) {
    let f0: usize = film + layout.PBRT_FILM_WIDTH
    let f1: usize = film + layout.PBRT_FILM_HEIGHT
    let spl: usize = mem.load_usize(film + layout.PBRT_FILM_SPLATS)
    if spl == 0 {
        return
    }
    let w: i32 = mem.load_i32(f0)
    let h: i32 = mem.load_i32(f1)
    let np: i64 = w as i64 * h as i64
    let n3: i64 = np * 3
    let factor: f64 = scale as f64
    film_aux.spectral_scale(film, np, factor)
    var i: i64 = 0
    while !(i >= n3) {
        let p: usize = spl + i as usize * 8
        let v: f64 = mem.load_f64(p)
        mem.store_f64(p, v * factor)
        let next: i64 = i + 1
        i = next
    }
}

pub fn render_bdpt_film(sc: usize) -> f32 {
    let power_ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let ctx: usize = mem.stack(layout.BDPT_RENDER_CTX_SIZE, 8)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    film_camera.film_alloc_splats(film)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    mem.fill(power_ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE as i64 as usize)
    light_setup.light_sampler_init(power_ls, 1, lights_2, n_lights, meshes)
    let has_iface: i32 = scene_has_interface(sc)
    let ss: rec.F32F32Result = bdpt_compute_splat_scale(sc)
    mem.store_usize(ctx + layout.BDPT_RENDER_CTX_SCENE, sc)
    mem.store_usize(ctx + layout.BDPT_RENDER_CTX_POWER_SAMPLER, power_ls)
    mem.store_i32(ctx + layout.BDPT_RENDER_CTX_HAS_INTERFACE, has_iface)
    mem.store_f32(ctx + layout.BDPT_RENDER_CTX_SPLAT_SCALE, ss.a)
    mem.store_f32(ctx + layout.BDPT_RENDER_CTX_INVERSE_SPLAT_SCALE, ss.b)
    let spp_d: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let ds_sampled: f32 = film_camera.camera_diff_scale(spp_d)
    let fixed_pixel: bool = scene.scene_jitter_disabled(sc, 1)
    let ds_init: f32 = if fixed_pixel { 1.0 as f32 } else { ds_sampled }
    mem.store_f32(ctx + layout.BDPT_RENDER_CTX_DIFFERENTIAL_SCALE, ds_init)
    film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, ctx + layout.BDPT_RENDER_CTX_CAMERA_DIFFERENTIALS)
    let x0: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let t0: i64 = ffi.lml_time_monotonic_ns()
    ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(bdpt_tile_worker), ctx)
    let t1: i64 = ffi.lml_time_monotonic_ns()
    light_setup.light_sampler_free(power_ls)
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    film_scale_splats(film, 1.0 as f32 / (if spp > 0 { spp } else { 1 }) as f32)
    let sec: f32 = ((t1 - t0) as f64 / 1000000000.0) as f32
    image.exr_set_default_render_time_sec(sec)
    return sec
}

pub fn render_bdpt(sc: usize, out_override: usize) -> i32 {
    render_bdpt_film(sc)
    let wok: i32 = scene.scene_write_film(sc, out_override, 1.0 as f32)
    return wok
}
