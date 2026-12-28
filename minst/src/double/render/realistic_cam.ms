use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use numeric.animated
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use std.native as mem
use tables.storage as data

pub fn realistic_lens_load(path: usize, aperture_diam: f64, focus_dist: f64) -> i32 {
    let flen: usize = mem.stack(8, 8)
    let val: usize = mem.stack(8, 8)
    let endp: usize = mem.stack(8, 8)
    let row: usize = mem.stack(32, 8)
    let cnt0: i32 = mem.atomic_load_i32(data.lens_cnt())
    var cnt: i32 = cnt0
    var exit_cas_slot: i32 = 0
    loop {
        if cnt >= 16 {
            exit_cas_slot = 0
            break
        }
        let cas: rec.I32FlagResult = vec.exchange_i32(data.lens_cnt(), cnt, cnt + 1)
        let cnt_cur: i32 = cas.value
        if cas.flag {
            exit_cas_slot = 1
            break
        }
        cnt = cnt_cur
    }
    if exit_cas_slot == 0 {
        return -1
    }
    let lid: i32 = cnt + 0
    let stk: usize = data.lens_stacks() + lid as i64 as usize * layout.LENS_STACK_SIZE
    let cnt_p: usize = stk + layout.LENS_STACK_COUNT
    let rz_p: usize = stk + layout.LENS_STACK_REAR_Z
    let rr_p: usize = stk + layout.LENS_STACK_REAR_RADIUS
    let orz_p: usize = stk + layout.LENS_STACK_THICKNESS
    mem.store_i32(cnt_p, 0)
    mem.store_f64(rz_p, 0.05)
    mem.store_f64(rr_p, 0.015)
    mem.store_f64(stk + layout.LENS_STACK_FOCUS_DISTANCE, focus_dist)
    mem.store_f64(stk + layout.LENS_STACK_FILM_DIAGONAL, 0.035)
    mem.store_f64(orz_p, 0.05)
    if path != 0 {
        let buf: usize = image.read_entire_file(path, flen)
        if buf != 0 {
            let len_value: i64 = mem.load_i64(flen)
            let end_buf: usize = buf + len_value as usize
            var p: usize = buf
            var ne: i32 = 0
            var ne_fin: i32 = 0
            loop {
                let eof: bool = p >= end_buf
                if eof || (ne >= 32) {
                    ne_fin = ne
                    break
                }
                var pw: usize = p
                var exit_skip_ws: i32 = 0
                var ch: u8 = 0
                loop {
                    if pw >= end_buf {
                        ne_fin = ne
                        exit_skip_ws = 0
                        break
                    }
                    ch = mem.load_u8(pw)
                    let is_sp: bool = ch == 32
                    let is_tb: bool = ch == 9
                    let is_cr: bool = ch == 13
                    let is_nl: bool = ch == 10
                    let w0: bool = is_sp || is_tb
                    if !(w0 || (is_cr || is_nl)) {
                        exit_skip_ws = 1
                        break
                    }
                    let pw1: usize = pw + 1
                    pw = pw1
                }
                if exit_skip_ws == 0 {
                    break
                }
                var p_next: usize = 0
                var ne_next: i32 = 0
                if ch == 35 {
                    var ps: usize = pw
                    var exit_skip_line: i32 = 0
                    var ps1: usize = 0
                    loop {
                        if ps >= end_buf {
                            ne_fin = ne
                            exit_skip_line = 0
                            break
                        }
                        let sc: u8 = mem.load_u8(ps)
                        let snl: bool = sc == 10
                        ps1 = ps + 1
                        if snl {
                            exit_skip_line = 1
                            break
                        }
                        ps = ps1
                    }
                    if exit_skip_line == 0 {
                        break
                    }
                    p_next = ps1
                    ne_next = ne
                } else {
                    var fi: i32 = 0
                    var fp: usize = pw
                    var exit_f_loop: i32 = 0
                    var pbl: usize = 0
                    loop {
                        if fi >= 4 {
                            exit_f_loop = 0
                            break
                        }
                        var fw: usize = fp
                        var exit_f_ws: i32 = 0
                        loop {
                            if fw >= end_buf {
                                ne_fin = ne
                                exit_f_ws = 0
                                break
                            }
                            let fc: u8 = mem.load_u8(fw)
                            let fsp: bool = fc == 32
                            if !(fsp || (fc == 9)) {
                                exit_f_ws = 1
                                break
                            }
                            let fw1: usize = fw + 1
                            fw = fw1
                        }
                        if exit_f_ws == 0 {
                            exit_f_loop = 1
                            break
                        }
                        let ok_f: i32 = ffi.lml_parse_f64(fw, endp, val)
                        if ok_f == 0 {
                            pbl = fw
                            exit_f_loop = 2
                            break
                        }
                        let v: f64 = mem.load_f64(val)
                        mem.store_f64(row + fi as i64 as usize * 8, v)
                        let fp_n: usize = mem.load_usize(endp)
                        let fi1: i32 = fi + 1
                        fi = fi1
                        fp = fp_n
                    }
                    match exit_f_loop {
                        0 => {
                            let rad_mm: f64 = mem.load_f64(row)
                            let thk_mm: f64 = mem.load_f64(row + 8)
                            let eta_v: f64 = mem.load_f64(row + 16)
                            let ap_mm: f64 = mem.load_f64(row + 24)
                            let rad_m: f64 = rad_mm * 0.001
                            let thk_m: f64 = thk_mm * 0.001
                            let apr_m0: f64 = ap_mm * 0.0005
                            let is_stop: bool = rad_mm == 0.0
                            let use_ap: bool = is_stop && (aperture_diam > 0.0)
                            let ap_cl: f64 = ffi.minnum_f64(apr_m0, aperture_diam * 0.0005)
                            let apr_m: f64 = if use_ap { ap_cl } else { apr_m0 }
                            let ep: usize = stk + layout.LENS_STACK_ELEMENTS + ne as i64 as usize * layout.LENS_ELEMENT_SIZE
                            mem.store_f64(ep + layout.LENS_ELEMENT_RADIUS, rad_m)
                            mem.store_f64(ep + layout.LENS_ELEMENT_THICKNESS, thk_m)
                            mem.store_f64(ep + layout.LENS_ELEMENT_ETA, eta_v)
                            mem.store_f64(ep + layout.LENS_ELEMENT_APERTURE, apr_m)
                            let ne1: i32 = ne + 1
                            p_next = fp
                            ne_next = ne1
                        }
                        1 => {
                            break
                        }
                        _ => {
                            var exit_skip_bad_line: i32 = 0
                            var pbl1: usize = 0
                            loop {
                                if pbl >= end_buf {
                                    ne_fin = ne
                                    exit_skip_bad_line = 0
                                    break
                                }
                                let blc: u8 = mem.load_u8(pbl)
                                let blnl: bool = blc == 10
                                pbl1 = pbl + 1
                                if blnl {
                                    exit_skip_bad_line = 1
                                    break
                                }
                                pbl = pbl1
                            }
                            if exit_skip_bad_line == 0 {
                                break
                            }
                            p_next = pbl1
                            ne_next = ne
                        }
                    }
                }
                p = p_next
                ne = ne_next
            }
            ffi.lml_free(buf)
            if ne_fin > 0 {
                mem.store_i32(cnt_p, ne_fin)
                let le: usize = stk + layout.LENS_STACK_ELEMENTS + (ne_fin - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE
                let lth: f64 = mem.load_f64(le + layout.LENS_ELEMENT_THICKNESS)
                let lap: f64 = mem.load_f64(le + layout.LENS_ELEMENT_APERTURE)
                mem.store_f64(rz_p, lth)
                mem.store_f64(rr_p, lap)
                mem.store_f64(orz_p, lth)
                focus_thick_lens(stk, focus_dist)
                compute_exit_pupil_bounds(stk)
                return lid
            }
        }
    }
    let e0: usize = stk + layout.LENS_STACK_ELEMENTS
    let e1: usize = stk + layout.LENS_STACK_ELEMENTS + layout.LENS_ELEMENT_SIZE
    mem.store_f64(e0 + layout.LENS_ELEMENT_RADIUS, 0.05)
    mem.store_f64(e0 + layout.LENS_ELEMENT_THICKNESS, 0.005)
    mem.store_f64(e0 + layout.LENS_ELEMENT_ETA, 1.5)
    mem.store_f64(e0 + layout.LENS_ELEMENT_APERTURE, 0.015)
    mem.store_f64(e1 + layout.LENS_ELEMENT_RADIUS, -0.05)
    mem.store_f64(e1 + layout.LENS_ELEMENT_THICKNESS, 0.05)
    mem.store_f64(e1 + layout.LENS_ELEMENT_ETA, 1.0)
    mem.store_f64(e1 + layout.LENS_ELEMENT_APERTURE, 0.015)
    mem.store_i32(cnt_p, 2)
    mem.store_f64(rz_p, 0.05)
    mem.store_f64(rr_p, 0.015)
    mem.store_f64(orz_p, 0.05)
    focus_thick_lens(stk, focus_dist)
    compute_exit_pupil_bounds(stk)
    return lid
}

pub fn realistic_lens_set_diagonal(lens_id: i32, diag_mm: f64) {
    let ok0: bool = lens_id >= 0
    let ok1: bool = lens_id < 16
    let ok_d: bool = diag_mm > 0.0
    if !((ok0 && ok1) && ok_d) {
        return
    }
    let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
    let diag_p: usize = stk + layout.LENS_STACK_FILM_DIAGONAL
    let old_diag: f64 = mem.load_f64(diag_p)
    let diag_m: f64 = diag_mm * 0.001
    if !(diag_m < old_diag || diag_m > old_diag) {
        return
    }
    mem.store_f64(diag_p, diag_m)
    let fd_p: usize = stk + layout.LENS_STACK_FOCUS_DISTANCE
    let orz: f64 = mem.load_f64(stk + layout.LENS_STACK_THICKNESS)
    mem.store_f64(stk + layout.LENS_STACK_REAR_Z, orz)
    let cnt: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    if cnt > 0 {
        let lth_p: usize = stk + layout.LENS_STACK_ELEMENTS + (cnt - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
        mem.store_f64(lth_p, orz)
    }
    let fdist: f64 = mem.load_f64(fd_p)
    focus_thick_lens(stk, fdist)
    compute_exit_pupil_bounds(stk)
}

pub fn realistic_lens_rear_z(lens_id: i32) -> f64 {
    let ok0: bool = lens_id >= 0
    if !(ok0 && (lens_id < 16)) {
        return 0.0
    }
    let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
    let rz: f64 = mem.load_f64(stk + layout.LENS_STACK_REAR_Z)
    return rz
}

// Intersect ray with spherical lens element centered at (0, 0, zCenter) of radius R
fn lens_intersect_sphere(R: f64, zCenter: f64, ro: rec.Vec3f, rd: rec.Vec3f, out_t: usize, out_n: usize) -> i32 {
    let ox: f64 = ro.x
    let oy: f64 = ro.y
    let oz: f64 = ro.z - zCenter
    let dx: f64 = rd.x
    let dy: f64 = rd.y
    let dz: f64 = rd.z
    let a0: f64 = dx * dx
    let a1: f64 = a0 + (dy * dy)
    let a: f64 = a1 + (dz * dz)
    if !(a > 0.0) {
        return 0
    }
    let b0: f64 = dx * ox
    let b1: f64 = b0 + (dy * oy)
    let b: f64 = 2.0 * (b1 + (dz * oz))
    let c0: f64 = ox * ox
    let c1: f64 = c0 + (oy * oy)
    let c2: f64 = c1 + (oz * oz)
    let c: f64 = c2 - (R * R)
    let b2_d: f64 = b * b
    let disc: f64 = b2_d - ((4.0 * a) * c)
    if !(disc >= 0.0) {
        return 0
    }
    let rdisc: f64 = ffi.sqrt_f64(disc)
    let bn: bool = b < 0.0
    let bmr: f64 = b - rdisc
    let q: f64 = -0.5 * (if bn { bmr } else { b + rdisc })
    let t0a: f64 = q / a
    let qz: bool = q == 0.0
    let t1a: f64 = if qz { t0a } else { c / q }
    let sw: bool = t0a > t1a
    let t0: f64 = if sw { t1a } else { t0a }
    let t1: f64 = if sw { t0a } else { t1a }
    let dz_pos: bool = dz > 0.0
    let t: f64 = if dz_pos != (R > 0.0) { t0 } else { t1 }
    if !(t > 0.0) {
        return 0
    }
    let hx: f64 = ox + (t * dx)
    let hy: f64 = oy + (t * dy)
    let n0: rec.Vec3f = linalg_shims.vec3_make(hx, hy, oz + (t * dz))
    let n1: rec.Vec3f = linalg_shims.vec3_normalize(n0)
    let dot: f64 = linalg_shims.vec3_dot(n1, rd)
    let flip: bool = dot > 0.0
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n1)
    let nf: rec.Vec3f = if flip { nn } else { n1 }
    mem.store_f64(out_t, t)
    codec.write_vec3f(out_n, nf)
    return 1
}

// Trace ray from film (z=0) through lens stack (rear ne-1 .. front 0) in camera space (+z toward scene)
fn trace_lenses_from_film(stk: usize, ro_in: rec.Vec3f, rd_in: rec.Vec3f, out_ro: usize, out_rd: usize) -> i32 {
    let t_a: usize = mem.stack(8, 8)
    let n_a: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let wt_a: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let etap_a: usize = mem.stack(8, 8)
    let ne: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    let i_start: i32 = ne - 1
    var ei: i32 = i_start
    var ro: rec.Vec3f = ro_in
    var rd: rec.Vec3f = rd_in
    var z_prev: f64 = 0.0
    var exit_trace_loop: i32 = 0
    loop {
        if ei < 0 {
            exit_trace_loop = 0
            break
        }
        let el: usize = stk + layout.LENS_STACK_ELEMENTS + ei as i64 as usize * layout.LENS_ELEMENT_SIZE
        let rad: f64 = mem.load_f64(el + layout.LENS_ELEMENT_RADIUS)
        let thk: f64 = mem.load_f64(el + layout.LENS_ELEMENT_THICKNESS)
        let eta_el: f64 = mem.load_f64(el + layout.LENS_ELEMENT_ETA)
        let apr: f64 = mem.load_f64(el + layout.LENS_ELEMENT_APERTURE)
        let z_el: f64 = z_prev + thk
        var ro_n: rec.Vec3f = rec.zero_vec3f()
        var rd_n: rec.Vec3f = rec.zero_vec3f()
        if rad == 0.0 {
            let roz: f64 = ro.z
            let rdz: f64 = rd.z
            if rdz == 0.0 {
                exit_trace_loop = 1
                break
            }
            let ts: f64 = (z_el - roz) / rdz
            if ts < 0.0 {
                exit_trace_loop = 1
                break
            }
            let step_s: rec.Vec3f = linalg_shims.vec3_scale(rd, ts)
            let ph_s: rec.Vec3f = linalg_shims.vec3_add(ro, step_s)
            let sx: f64 = ph_s.x
            let sy: f64 = ph_s.y
            let r2_s0: f64 = sx * sx
            let r2_s: f64 = r2_s0 + (sy * sy)
            if r2_s > (apr * apr) {
                exit_trace_loop = 1
                break
            }
            ro_n = ph_s
            rd_n = rd
        } else {
            let hs: i32 = lens_intersect_sphere(rad, z_el - rad, ro, rd, t_a, n_a)
            if hs == 0 {
                exit_trace_loop = 1
                break
            }
            let t_h: f64 = mem.load_f64(t_a)
            let n_h: rec.Vec3f = codec.read_vec3f(n_a)
            let step_h: rec.Vec3f = linalg_shims.vec3_scale(rd, t_h)
            let ph_h: rec.Vec3f = linalg_shims.vec3_add(ro, step_h)
            let hx: f64 = ph_h.x
            let hy: f64 = ph_h.y
            let r2_h0: f64 = hx * hx
            let r2_h: f64 = r2_h0 + (hy * hy)
            if r2_h > (apr * apr) {
                exit_trace_loop = 1
                break
            }
            let eim1: i32 = ei - 1
            var eta_t: f64 = 0.0
            if eim1 < 0 {
                eta_t = 1.0
            } else {
                let elp: usize = stk + layout.LENS_STACK_ELEMENTS + eim1 as i64 as usize * layout.LENS_ELEMENT_SIZE
                let eta_p0: f64 = mem.load_f64(elp + layout.LENS_ELEMENT_ETA)
                let eta_p: f64 = if eta_p0 <= 0.0 { 1.0 } else { eta_p0 }
                eta_t = eta_p
            }
            let eta_rel: f64 = eta_t / (if eta_el <= 0.0 { 1.0 } else { eta_el })
            let wo_l0: rec.Vec3f = linalg_shims.vec3_neg(rd)
            let wo_l: rec.Vec3f = linalg_shims.vec3_normalize(wo_l0)
            let rok: i32 = scattering.refract(wo_l, n_h, eta_rel, etap_a, wt_a)
            if rok == 0 {
                exit_trace_loop = 1
                break
            }
            let rd_r: rec.Vec3f = codec.read_vec3f(wt_a)
            ro_n = ph_h
            rd_n = rd_r
        }
        let ei1: i32 = ei - 1
        ei = ei1
        ro = ro_n
        rd = rd_n
        z_prev = z_el
    }
    if exit_trace_loop != 0 {
        return 0
    }
    codec.write_vec3f(out_ro, ro)
    codec.write_vec3f(out_rd, rd)
    return 1
}

// Trace ray from scene (+z) through lens stack (front 0 .. rear ne-1) in camera space
fn trace_lenses_from_scene(stk: usize, ro_in: rec.Vec3f, rd_in: rec.Vec3f, front_z: f64, out_ro: usize, out_rd: usize) -> i32 {
    let t_a: usize = mem.stack(8, 8)
    let n_a: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let wt_a: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let etap_a: usize = mem.stack(8, 8)
    let ne: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    var ei: i32 = 0
    var ro: rec.Vec3f = ro_in
    var rd: rec.Vec3f = rd_in
    var z_el: f64 = front_z
    var exit_trace_loop: i32 = 0
    loop {
        if ei >= ne {
            exit_trace_loop = 0
            break
        }
        let el: usize = stk + layout.LENS_STACK_ELEMENTS + ei as i64 as usize * layout.LENS_ELEMENT_SIZE
        let rad: f64 = mem.load_f64(el + layout.LENS_ELEMENT_RADIUS)
        let thk: f64 = mem.load_f64(el + layout.LENS_ELEMENT_THICKNESS)
        let eta_el: f64 = mem.load_f64(el + layout.LENS_ELEMENT_ETA)
        let apr: f64 = mem.load_f64(el + layout.LENS_ELEMENT_APERTURE)
        var ro_n: rec.Vec3f = rec.zero_vec3f()
        var rd_n: rec.Vec3f = rec.zero_vec3f()
        if rad == 0.0 {
            let roz: f64 = ro.z
            let rdz: f64 = rd.z
            if rdz == 0.0 {
                exit_trace_loop = 1
                break
            }
            let ts: f64 = (z_el - roz) / rdz
            if ts < 0.0 {
                exit_trace_loop = 1
                break
            }
            let step_s: rec.Vec3f = linalg_shims.vec3_scale(rd, ts)
            let ph_s: rec.Vec3f = linalg_shims.vec3_add(ro, step_s)
            let sx: f64 = ph_s.x
            let sy: f64 = ph_s.y
            let r2_s0: f64 = sx * sx
            let r2_s: f64 = r2_s0 + (sy * sy)
            if r2_s > (apr * apr) {
                exit_trace_loop = 1
                break
            }
            ro_n = ph_s
            rd_n = rd
        } else {
            let hs: i32 = lens_intersect_sphere(rad, z_el - rad, ro, rd, t_a, n_a)
            if hs == 0 {
                exit_trace_loop = 1
                break
            }
            let t_h: f64 = mem.load_f64(t_a)
            let n_h: rec.Vec3f = codec.read_vec3f(n_a)
            let step_h: rec.Vec3f = linalg_shims.vec3_scale(rd, t_h)
            let ph_h: rec.Vec3f = linalg_shims.vec3_add(ro, step_h)
            let hx: f64 = ph_h.x
            let hy: f64 = ph_h.y
            let r2_h0: f64 = hx * hx
            let r2_h: f64 = r2_h0 + (hy * hy)
            if r2_h > (apr * apr) {
                exit_trace_loop = 1
                break
            }
            var eta_i: f64 = 0.0
            if ei == 0 {
                eta_i = 1.0
            } else {
                let elp: usize = stk + layout.LENS_STACK_ELEMENTS + (ei - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE
                let eta_p0: f64 = mem.load_f64(elp + layout.LENS_ELEMENT_ETA)
                let eta_p: f64 = if eta_p0 <= 0.0 { 1.0 } else { eta_p0 }
                eta_i = eta_p
            }
            let eta_rel: f64 = (if eta_el <= 0.0 { 1.0 } else { eta_el }) / eta_i
            let wo_l0: rec.Vec3f = linalg_shims.vec3_neg(rd)
            let wo_l: rec.Vec3f = linalg_shims.vec3_normalize(wo_l0)
            let rok: i32 = scattering.refract(wo_l, n_h, eta_rel, etap_a, wt_a)
            if rok == 0 {
                exit_trace_loop = 1
                break
            }
            let rd_r: rec.Vec3f = codec.read_vec3f(wt_a)
            ro_n = ph_h
            rd_n = rd_r
        }
        let z_next: f64 = z_el - thk
        let ei1: i32 = ei + 1
        ei = ei1
        ro = ro_n
        rd = rd_n
        z_el = z_next
    }
    if exit_trace_loop != 0 {
        return 0
    }
    codec.write_vec3f(out_ro, ro)
    codec.write_vec3f(out_rd, rd)
    return 1
}

// Thick-lens autofocus matching pbrt-v4 RealisticCamera::FocusThickLens(focusDistance)
fn focus_thick_lens(stk: usize, focus_dist: f64) {
    let ro1: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let rd1: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let ro2: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let rd2: usize = mem.stack(layout.VEC3F_SIZE, 8)
    if !(focus_dist > 0.0) {
        return
    }
    let ne: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    if !(ne > 0) {
        return
    }
    var zi: i32 = 0
    var fz_acc: f64 = 0.0
    var fz_acc1: f64 = 0.0
    loop {
        let zp: usize = stk + layout.LENS_STACK_ELEMENTS + zi as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
        let zth: f64 = mem.load_f64(zp)
        fz_acc1 = fz_acc + zth
        let zi1: i32 = zi + 1
        if !(zi1 < ne) {
            break
        }
        zi = zi1
        fz_acc = fz_acc1
    }
    let rz_p: usize = stk + layout.LENS_STACK_REAR_Z
    let rear_z: f64 = mem.load_f64(rz_p)
    let film_diag: f64 = mem.load_f64(stk + layout.LENS_STACK_FILM_DIAGONAL)
    let parax_x: f64 = film_diag * 0.001
    let ro_sc: rec.Vec3f = linalg_shims.vec3_make(parax_x, 0.0, fz_acc1 + 1.0)
    let rd_sc: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, -1.0)
    let ok1: i32 = trace_lenses_from_scene(stk, ro_sc, rd_sc, fz_acc1, ro1, rd1)
    if ok1 == 0 {
        return
    }
    let ro_fl: rec.Vec3f = linalg_shims.vec3_make(parax_x, 0.0, rear_z - 1.0)
    let rd_fl: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let ok2: i32 = trace_lenses_from_film(stk, ro_fl, rd_fl, ro2, rd2)
    if ok2 == 0 {
        return
    }
    let o1: rec.Vec3f = codec.read_vec3f(ro1)
    let d1: rec.Vec3f = codec.read_vec3f(rd1)
    let o2: rec.Vec3f = codec.read_vec3f(ro2)
    let d2: rec.Vec3f = codec.read_vec3f(rd2)
    let d1x: f64 = d1.x
    let d2x: f64 = d2.x
    let ad1x: f64 = ffi.fabs_f64(d1x)
    let ad2x: f64 = ffi.fabs_f64(d2x)
    let g1: bool = ad1x > 1e-12
    if !(g1 && (ad2x > 1e-12)) {
        return
    }
    let o1x: f64 = o1.x
    let o1z: f64 = o1.z
    let d1z: f64 = d1.z
    let fz0: f64 = - (o1z + ((-o1x / d1x) * d1z))
    let pz0: f64 = - (o1z + (((parax_x - o1x) / d1x) * d1z))
    let pz1: f64 = - (o2.z + (((parax_x - o2.x) / d2x) * d2.z))
    let f_len: f64 = fz0 - pz0
    let t_a0: f64 = pz1 - -focus_dist
    let t_a: f64 = t_a0 - pz0
    let c_val: f64 = t_a * (t_a - (4.0 * f_len))
    if !(c_val > 0.0) {
        return
    }
    let rc: f64 = ffi.sqrt_f64(c_val)
    let new_rz: f64 = rear_z + (0.5 * ((t_a0 + pz0) - rc))
    if !(new_rz > 0.001) {
        return
    }
    let last_th_p: usize = stk + layout.LENS_STACK_ELEMENTS + (ne - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
    mem.store_f64(last_th_p, new_rz)
    mem.store_f64(rz_p, new_rz)
}

fn bound_exit_pupil(stk: usize, film_x0: f64, film_x1: f64) -> rec.Bounds2f {
    let ro_tmp: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let rd_tmp: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let rear_z: f64 = mem.load_f64(stk + layout.LENS_STACK_REAR_Z)
    let rear_r: f64 = mem.load_f64(stk + layout.LENS_STACK_REAR_RADIUS)
    let proj_r: f64 = rear_r * 1.5
    let proj_w: f64 = proj_r * 2.0
    let neg_proj_r: f64 = -proj_r
    var i: i32 = 0
    var min_x: f64 = mem.f64_from_bits(0x7ff0000000000000)
    var min_y: f64 = mem.f64_from_bits(0x7ff0000000000000)
    var max_x: f64 = mem.f64_from_bits(0xfff0000000000000)
    var max_y: f64 = mem.f64_from_bits(0xfff0000000000000)
    while !(i >= 65536) {
        let i64_value: i64 = i as u32 as i64
        let u0: f64 = sampling.radical_inverse_indexed(0, i64_value)
        let u1: f64 = sampling.radical_inverse_indexed(1, i64_value)
        let rx_a: f64 = (1.0 - u0) * neg_proj_r
        let rx: f64 = rx_a + (u0 * proj_r)
        let ry_a: f64 = (1.0 - u1) * neg_proj_r
        let ry: f64 = ry_a + (u1 * proj_r)
        let in_x0: bool = rx >= min_x
        let in_x1: bool = rx <= max_x
        let in_y0: bool = ry >= min_y
        let in_y1: bool = ry <= max_y
        let in_x: bool = in_x0 && in_x1
        var min_x_n: f64 = 0.0
        var min_y_n: f64 = 0.0
        var max_x_n: f64 = 0.0
        var max_y_n: f64 = 0.0
        if in_x && (in_y0 && in_y1) {
            min_x_n = min_x
            min_y_n = min_y
            max_x_n = max_x
            max_y_n = max_y
        } else {
            let t_fx: f64 = (i as f64 + 0.5) / 65536.0
            let fx_a: f64 = (1.0 - t_fx) * film_x0
            let pf: rec.Vec3f = linalg_shims.vec3_make(fx_a + (t_fx * film_x1), 0.0, 0.0)
            let pr: rec.Vec3f = linalg_shims.vec3_make(rx, ry, rear_z)
            let d0: rec.Vec3f = linalg_shims.vec3_sub(pr, pf)
            let d: rec.Vec3f = linalg_shims.vec3_normalize(d0)
            let tr_ok: i32 = trace_lenses_from_film(stk, pf, d, ro_tmp, rd_tmp)
            if tr_ok != 0 {
                let nx0: f64 = ffi.minnum_f64(min_x, rx)
                let ny0: f64 = ffi.minnum_f64(min_y, ry)
                let nx1: f64 = ffi.maxnum_f64(max_x, rx)
                let ny1: f64 = ffi.maxnum_f64(max_y, ry)
                min_x_n = nx0
                min_y_n = ny0
                max_x_n = nx1
                max_y_n = ny1
            } else {
                min_x_n = min_x
                min_y_n = min_y
                max_x_n = max_x
                max_y_n = max_y
            }
        }
        let i1: i32 = i + 1
        i = i1
        min_x = min_x_n
        min_y = min_y_n
        max_x = max_x_n
        max_y = max_y_n
    }
    let vx: bool = min_x <= max_x
    if !(vx && (min_y <= max_y)) {
        let e0: rec.Bounds2f = rec.Bounds2f { x_min: 1.0, y_min: 0.0, x_max: 0.0, y_max: 0.0 }
        let e1: rec.Bounds2f = vec.with_bounds2f_1(e0, 1.0)
        let e2: rec.Bounds2f = vec.with_bounds2f_2(e1, -1.0)
        let e3: rec.Bounds2f = vec.with_bounds2f_3(e2, -1.0)
        return e3
    }
    let pw2: f64 = proj_w * proj_w
    let diag: f64 = ffi.sqrt_f64(pw2 + pw2)
    let exp: f64 = (diag * 2.0) / 256.0
    let bx0: f64 = min_x - exp
    let by0: f64 = min_y - exp
    let bx1: f64 = max_x + exp
    let by1: f64 = max_y + exp
    let b0: rec.Bounds2f = rec.Bounds2f { x_min: bx0, y_min: 0.0, x_max: 0.0, y_max: 0.0 }
    let b1: rec.Bounds2f = vec.with_bounds2f_1(b0, by0)
    let b2: rec.Bounds2f = vec.with_bounds2f_2(b1, bx1)
    let b3: rec.Bounds2f = vec.with_bounds2f_3(b2, by1)
    return b3
}

fn compute_exit_pupil_bounds(stk: usize) {
    let film_diag: f64 = mem.load_f64(stk + layout.LENS_STACK_FILM_DIAGONAL)
    let half_diag: f64 = film_diag * 0.5
    var bi: i32 = 0
    loop {
        let bi1: i32 = bi + 1
        let t0: f64 = bi as f64 / 64.0
        let t1: f64 = bi1 as f64 / 64.0
        let r0: f64 = t0 * half_diag
        let pb: rec.Bounds2f = bound_exit_pupil(stk, r0, t1 * half_diag)
        let dst: usize = stk + layout.LENS_STACK_PUPIL_BOUNDS + bi as u32 as i64 as usize * layout.BOUNDS2F_SIZE
        codec.write_bounds2f(dst, pb)
        if !(bi1 < 64) {
            break
        }
        bi = bi1
    }
}

pub fn realistic_generate_ray_weighted(cam: usize, lens_id: i32, p_film: rec.Vec2f, u_lens: rec.Vec2f, time: f64, med_id: i32, out_weight: usize) -> rec.Ray {
    let ro_out: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let rd_out: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let m_p = animated.transform_at(cam, time, frame)
    let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let lid_ok0: bool = lens_id >= 0
    if lid_ok0 && (lens_id < 16) {
        let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
        let rear_z: f64 = mem.load_f64(stk + layout.LENS_STACK_REAR_Z)
        let px: f64 = p_film.x
        let py: f64 = p_film.y
        let rxf: f64 = rx as f64
        let ryf: f64 = ry as f64
        let diag_px0: f64 = rxf * rxf
        let diag_px: f64 = ffi.sqrt_f64(diag_px0 + (ryf * ryf))
        if diag_px > 0.0 {
            let film_diag: f64 = mem.load_f64(stk + layout.LENS_STACK_FILM_DIAGONAL)
            let mm_per_px: f64 = film_diag / diag_px
            let cx_px: f64 = 0.5 * rxf
            let cy_px: f64 = 0.5 * ryf
            let dx_px: f64 = cx_px - px
            let dy_px: f64 = py - cy_px
            let fx: f64 = dx_px * mm_per_px
            let fy: f64 = dy_px * mm_per_px
            let p_sens: rec.Vec3f = linalg_shims.vec3_make(fx, fy, 0.0)
            let rf2_0: f64 = fx * fx
            let r_film: f64 = ffi.sqrt_f64(rf2_0 + (fy * fy))
            let bin_i0: i32 = ((r_film / (film_diag * 0.5)) * 64.0) as i32
            let bin_i1: i32 = if bin_i0 < 0 { 0 } else { bin_i0 }
            let pb_p: usize = stk + layout.LENS_STACK_PUPIL_BOUNDS + (if bin_i1 > 63 { 63 } else { bin_i1 }) as u32 as i64 as usize * layout.BOUNDS2F_SIZE
            let pb: rec.Bounds2f = codec.read_bounds2f(pb_p)
            let bx0: f64 = pb.x_min
            let by0: f64 = pb.y_min
            let bx1: f64 = pb.x_max
            let by1: f64 = pb.y_max
            let bdx: f64 = bx1 - bx0
            let bdy: f64 = by1 - by0
            let area: f64 = bdx * bdy
            let dx_ok: bool = bdx > 0.0
            let dy_ok: bool = bdy > 0.0
            let ar_ok: bool = area > 0.0
            if (dx_ok && dy_ok) && ar_ok {
                let pdf_ep: f64 = 1.0 / area
                let ux: f64 = u_lens.x
                let uy: f64 = u_lens.y
                let plx_a: f64 = (1.0 - ux) * bx0
                let plx: f64 = plx_a + (ux * bx1)
                let ply_a: f64 = (1.0 - uy) * by0
                let ply: f64 = ply_a + (uy * by1)
                let rf_nz: bool = r_film < 0.0 || r_film > 0.0
                let sin_raw: f64 = fy / r_film
                let cos_raw: f64 = fx / r_film
                let sin_t: f64 = if rf_nz { sin_raw } else { 0.0 }
                let cos_t: f64 = if rf_nz { cos_raw } else { 1.0 }
                let rot_x0: f64 = -sin_t * ply
                let rot_x: f64 = rot_x0 + (cos_t * plx)
                let rot_y0: f64 = cos_t * ply
                let p_pupil: rec.Vec3f = linalg_shims.vec3_make(rot_x, rot_y0 + (sin_t * plx), rear_z)
                let d_init0: rec.Vec3f = linalg_shims.vec3_sub(p_pupil, p_sens)
                let d_init: rec.Vec3f = linalg_shims.vec3_normalize(d_init0)
                let tr_ok: i32 = trace_lenses_from_film(stk, p_sens, d_init, ro_out, rd_out)
                if tr_ok != 0 {
                    if out_weight != 0 {
                        let cos_th: f64 = d_init.z
                        let c2: f64 = cos_th * cos_th
                        let c4: f64 = c2 * c2
                        let w_den: f64 = pdf_ep * (rear_z * rear_z)
                        let w_ok: bool = w_den > 0.0
                        mem.store_f64(out_weight, if w_ok { c4 / w_den } else { 0.0 })
                    }
                    let ro: rec.Vec3f = codec.read_vec3f(ro_out)
                    let rd: rec.Vec3f = codec.read_vec3f(rd_out)
                    var ow = rec.zero_vec3f()
                    if animated.moving(cam) {
                        let limit = mem.stack(8, 8)
                        linalg_shims.mat4_apply_ray_tmax(m_p, ro, rd, 0.0, ro_out, rd_out, limit)
                        ow = codec.read_vec3f(ro_out)
                    } else {
                        ow = linalg_shims.mat4_apply_point(m_p, ro)
                    }
                    let dw0: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, rd)
                    let dw: rec.Vec3f = linalg_shims.vec3_normalize(dw0)
                    let r0: rec.Ray = rec.Ray { origin: ow, direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
                    let r1: rec.Ray = vec.with_ray_1(r0, dw)
                    let r2: rec.Ray = vec.with_ray_2(r1, time)
                    let r3: rec.Ray = vec.with_ray_3(r2, med_id)
                    return r3
                }
            }
        }
    }
    if out_weight != 0 {
        mem.store_f64(out_weight, 0.0)
    }
    let rz0: rec.Ray = rec.Ray { origin: rec.zero_vec3f(), direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let rz1: rec.Ray = vec.with_ray_1(rz0, rec.zero_vec3f())
    let rz2: rec.Ray = vec.with_ray_2(rz1, time)
    let rz3: rec.Ray = vec.with_ray_3(rz2, med_id)
    return rz3
}

fn realistic_generate_ray(cam: usize, lens_id: i32, p_film: rec.Vec2f, u_lens: rec.Vec2f, time: f64, med_id: i32) -> rec.Ray {
    let r: rec.Ray = realistic_generate_ray_weighted(cam, lens_id, p_film, u_lens, time, med_id, 0)
    return r
}

pub fn realistic_camera_sample_wi(cam: usize, time: f64, ref_p: rec.Vec3f, u_lens: rec.Vec2f) -> rec.RealisticCameraWiSample {
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let f1 = animated.transform_at(cam, time, frame)
    let m: usize = f1 + layout.TRANSFORM_MATRIX
    let mi: usize = f1 + layout.TRANSFORM_INVERSE
    let th: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
    let sx0: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_X0)
    let sx1: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_X1)
    let sy0: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_Y0)
    let sy1: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_Y1)
    let lens_r: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let focal_d: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_FOCAL_DISTANCE)
    let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let has_dof: bool = lens_r > 0.0
    var pl_c: rec.Vec3f = rec.zero_vec3f()
    var lens_area: f64 = 0.0
    if has_dof {
        let dsk: rec.Vec2f = sampling.sample_uniform_disk_concentric(u_lens)
        let lx: f64 = dsk.x * lens_r
        let pl_c_d: rec.Vec3f = linalg_shims.vec3_make(lx, dsk.y * lens_r, 0.0)
        let la_d: f64 = 3.141592653589793 * (lens_r * lens_r)
        pl_c = pl_c_d
        lens_area = la_d
    } else {
        let pl_c_p: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 0.0)
        pl_c = pl_c_p
        lens_area = 1.0
    }
    let pl_w: rec.Vec3f = linalg_shims.mat4_apply_point(m, pl_c)
    let dv: rec.Vec3f = linalg_shims.vec3_sub(pl_w, ref_p)
    let d2: f64 = linalg_shims.vec3_len_sq(dv)
    if !(d2 > 0.0) {
        return rec.zero_realistic_camera_wi_sample()
    }
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(dv)
    let nwi: rec.Vec3f = linalg_shims.vec3_neg(wi)
    let w_cam0: rec.Vec3f = linalg_shims.mat4_apply_vec(mi, nwi)
    let w_cam: rec.Vec3f = linalg_shims.vec3_normalize(w_cam0)
    let cos_th: f64 = w_cam.z
    if !(cos_th > 0.0) {
        return rec.zero_realistic_camera_wi_sample()
    }
    let st_f: rec.Vec3f = linalg_shims.vec3_scale(w_cam, (if has_dof { focal_d } else { 1.0 }) / cos_th)
    let pfoc: rec.Vec3f = linalg_shims.vec3_add(pl_c, st_f)
    let pfx: f64 = pfoc.x
    let pfy: f64 = pfoc.y
    let zth: f64 = pfoc.z * th
    let dsx: f64 = sx1 - sx0
    let dsy: f64 = sy1 - sy0
    let zth_b: bool = !(zth < 0.0 || zth > 0.0)
    let dsx_b: bool = !(dsx < 0.0 || dsx > 0.0)
    let dsy_b: bool = !(dsy < 0.0 || dsy > 0.0)
    if (zth_b || dsx_b) || dsy_b {
        return rec.zero_realistic_camera_wi_sample()
    }
    let sx: f64 = pfx / zth
    let sy: f64 = pfy / zth
    let nx: f64 = (sx - sx0) / dsx
    let ny: f64 = (sy1 - sy) / dsy
    let ox0: bool = !(nx >= 0.0)
    let ox1: bool = !(nx < 1.0)
    let oy0: bool = !(ny >= 0.0)
    let oy1: bool = !(ny < 1.0)
    let ox: bool = ox0 || ox1
    if ox || (oy0 || oy1) {
        return rec.zero_realistic_camera_wi_sample()
    }
    let px: f64 = nx * rx as f64
    let py: f64 = ny * ry as f64
    let pr0: rec.Vec2f = rec.Vec2f { x: px, y: 0.0 }
    let pr: rec.Vec2f = vec.with_vec2f_1(pr0, py)
    let aw: f64 = dsx * th
    let A_img: f64 = aw * (dsy * th)
    let c2: f64 = cos_th * cos_th
    let c4: f64 = c2 * c2
    let We: f64 = 1.0 / ((A_img * lens_area) * c4)
    let pdf: f64 = d2 / (lens_area * cos_th)
    let r0: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_0(rec.zero_realistic_camera_wi_sample(), We)
    let r1: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_1(r0, wi)
    let r2: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_2(r1, pdf)
    let r3: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_3(r2, pl_w)
    let r4: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_4(r3, pr)
    let r5: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_5(r4, 1)
    return r5
}

// Camera::PDF_We helper
pub fn realistic_camera_pdf_we(cam: usize, time: f64, rd_w: rec.Vec3f, out_pdf_pos: usize, out_pdf_dir: usize) {
    let th: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
    let sx0: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_X0)
    let sx1: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_X1)
    let sy0: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_Y0)
    let sy1: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_Y1)
    let lens_r: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let inverse = animated.transform_at(cam, time, frame) + layout.TRANSFORM_INVERSE
    let wc0 = linalg_shims.mat4_apply_vec(inverse, rd_w)
    let wc: rec.Vec3f = linalg_shims.vec3_normalize(wc0)
    let ct: f64 = wc.z
    if ct > 0.0 {
        let has_dof: bool = lens_r > 0.0
        let la: f64 = if has_dof { 3.141592653589793 * (lens_r * lens_r) } else { 1.0 }
        let dsx: f64 = sx1 - sx0
        let dsy: f64 = sy1 - sy0
        let aw: f64 = dsx * th
        let A_img: f64 = aw * (dsy * th)
        let den: f64 = A_img * ((ct * ct) * ct)
        if den > 0.0 {
            let ppos: f64 = 1.0 / la
            let pdir: f64 = 1.0 / den
            mem.store_f64(out_pdf_pos, ppos)
            mem.store_f64(out_pdf_dir, pdir)
            return
        }
    }
    mem.store_f64(out_pdf_pos, 0.0)
    mem.store_f64(out_pdf_dir, 0.0)
}
