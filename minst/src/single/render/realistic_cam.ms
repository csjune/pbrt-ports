use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.animated
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use std.native as mem
use tables.storage as data

// A file is a flat sequence of radius, thickness, refractive index and
// aperture diameter. Comments and line breaks may occur between fields.
fn read_elements(buf: usize, size: usize, aperture_diam: f32, elements: usize) -> i32 {
    let stop = buf + size
    let next = mem.stack(8, 8)
    let value = mem.stack(4, 4)
    let row = mem.stack(layout.LENS_ELEMENT_SIZE, 8)
    var p = buf
    var column: usize = 0
    var count: i32 = 0
    while p < stop {
        let ch = mem.load_u8(p)
        if ch == 35 {
            while p < stop && mem.load_u8(p) != 10 {
                p = p + 1
            }
        } else if ch == 32 || (ch >= 9 && ch <= 13) {
            p = p + 1
        } else {
            if count >= 32 || ffi.lml_parse_f32(p, next, value) == 0 {
                return -1
            }
            let end = mem.load_usize(next)
            let x = mem.load_f32(value)
            if end <= p || end > stop || !(ffi.fabs_f32(x) < mem.f32_from_bits(0x7f800000)) {
                return -1
            }
            if end < stop {
                let sep = mem.load_u8(end)
                if sep != 35 && sep != 32 && (sep < 9 || sep > 13) {
                    return -1
                }
            }
            p = end
            mem.store_f32(row + column * 4, x)
            column = column + 1
            if column == 4 {
                let radius = mem.load_f32(row) / 1000.0
                let thickness = mem.load_f32(row + 4) / 1000.0
                let eta = mem.load_f32(row + 8)
                var diameter = mem.load_f32(row + 12) / 1000.0
                if radius == 0.0 {
                    diameter = ffi.minnum_f32(diameter, aperture_diam / 1000.0)
                }
                let el = elements + count as usize * layout.LENS_ELEMENT_SIZE
                mem.store_f32(el + layout.LENS_ELEMENT_RADIUS, radius)
                mem.store_f32(el + layout.LENS_ELEMENT_THICKNESS, thickness)
                mem.store_f32(el + layout.LENS_ELEMENT_ETA, eta)
                mem.store_f32(el + layout.LENS_ELEMENT_APERTURE, diameter * 0.5)
                count = count + 1
                column = 0
            }
        }
    }
    return if column == 0 { count } else { -1 }
}

pub fn realistic_lens_load(path: usize, aperture_diam: f32, focus_dist: f32) -> i32 {
    return realistic_lens_load_film(path, aperture_diam, focus_dist, 35.0)
}

// Focus and bound the exit pupil once, using the actual film diagonal in mm.
pub fn realistic_lens_load_film(path: usize, aperture_diam: f32, focus_dist: f32, diagonal: f32) -> i32 {
    if !(diagonal > 0.0 && diagonal < mem.f32_from_bits(0x7f800000)) {
        return -1
    }
    if path == 0 || mem.load_u8(path) == 0 {
        return -1
    }
    let size = mem.stack(8, 8)
    let buf = image_io.read_entire_file(path, size)
    if buf == 0 {
        return -1
    }
    // Validate the complete file before reserving a lens in the scene.
    let elements = mem.stack(layout.LENS_STACK_COUNT, 16)
    let count = read_elements(buf, mem.load_usize(size), aperture_diam, elements)
    ffi.lml_free(buf)
    if count <= 0 {
        return -1
    }
    var id = mem.atomic_load_i32(data.lens_cnt())
    loop {
        if id >= 16 {
            return -1
        }
        let slot = vec.exchange_i32(data.lens_cnt(), id, id + 1)
        if slot.flag {
            break
        }
        id = slot.value
    }
    let stk = data.lens_stacks() + id as usize * layout.LENS_STACK_SIZE
    mem.copy(stk + layout.LENS_STACK_ELEMENTS, elements, count as usize * layout.LENS_ELEMENT_SIZE)
    let rear = elements + (count - 1) as usize * layout.LENS_ELEMENT_SIZE
    let thickness = mem.load_f32(rear + layout.LENS_ELEMENT_THICKNESS)
    let radius = mem.load_f32(rear + layout.LENS_ELEMENT_APERTURE)
    mem.store_i32(stk + layout.LENS_STACK_COUNT, count)
    mem.store_f32(stk + layout.LENS_STACK_REAR_Z, thickness)
    mem.store_f32(stk + layout.LENS_STACK_REAR_RADIUS, radius)
    mem.store_f32(stk + layout.LENS_STACK_THICKNESS, thickness)
    mem.store_f32(stk + layout.LENS_STACK_FOCUS_DISTANCE, focus_dist)
    mem.store_f32(stk + layout.LENS_STACK_FILM_DIAGONAL, diagonal * 0.001)
    focus_thick_lens(stk, focus_dist)
    compute_exit_pupil_bounds(stk)
    return id
}

pub fn realistic_lens_set_diagonal(lens_id: i32, diag_mm: f32) {
    let ok0: bool = lens_id >= 0
    let ok1: bool = lens_id < 16
    let ok_d: bool = diag_mm > 0.0 as f32
    if !((ok0 && ok1) && ok_d) {
        return
    }
    let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
    let diag_p: usize = stk + layout.LENS_STACK_FILM_DIAGONAL
    let old_diag: f32 = mem.load_f32(diag_p)
    let diag_m: f32 = diag_mm * 0.001 as f32
    if !(diag_m < old_diag || diag_m > old_diag) {
        return
    }
    mem.store_f32(diag_p, diag_m)
    let fd_p: usize = stk + layout.LENS_STACK_FOCUS_DISTANCE
    let orz: f32 = mem.load_f32(stk + layout.LENS_STACK_THICKNESS)
    mem.store_f32(stk + layout.LENS_STACK_REAR_Z, orz)
    let cnt: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    if cnt > 0 {
        let lth_p: usize = stk + layout.LENS_STACK_ELEMENTS + (cnt - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
        mem.store_f32(lth_p, orz)
    }
    let fdist: f32 = mem.load_f32(fd_p)
    focus_thick_lens(stk, fdist)
    compute_exit_pupil_bounds(stk)
}

pub fn realistic_lens_rear_z(lens_id: i32) -> f32 {
    let ok0: bool = lens_id >= 0
    if !(ok0 && (lens_id < 16)) {
        return 0.0 as f32
    }
    let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
    let rz: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
    return rz
}

// Intersect ray with spherical lens element centered at (0, 0, zCenter) of radius R
fn lens_intersect_sphere(R: f32, zCenter: f32, ro: rec.Vec3f, rd: rec.Vec3f, out_t: usize, out_n: usize) -> i32 {
    let ox: f32 = ro.x
    let oy: f32 = ro.y
    let oz: f32 = ro.z - zCenter
    let dx: f32 = rd.x
    let dy: f32 = rd.y
    let dz: f32 = rd.z
    let a0: f32 = dx * dx
    let a1: f32 = a0 + (dy * dy)
    let a: f32 = a1 + (dz * dz)
    if !(a > 0.0 as f32) {
        return 0
    }
    let b0: f32 = dx * ox
    let b1: f32 = b0 + (dy * oy)
    let b: f32 = 2.0 as f32 * (b1 + (dz * oz))
    let c0: f32 = ox * ox
    let c1: f32 = c0 + (oy * oy)
    let c2: f32 = c1 + (oz * oz)
    let c: f32 = c2 - (R * R)
    let disc = float_bits.diff_of_products(b, b, 4.0 as f32 * a, c)
    if !(disc >= 0.0) {
        return 0
    }
    let root = ffi.sqrt_f32(disc)
    let q = -0.5 as f32 * (b + ffi.copysign_f32(root, b))
    let t0a: f32 = q / a
    let qz: bool = q == 0.0 as f32
    let t1a: f32 = if qz { t0a } else { c / q }
    let sw: bool = t0a > t1a
    let t0: f32 = if sw { t1a } else { t0a }
    let t1: f32 = if sw { t0a } else { t1a }
    let dz_pos: bool = dz > 0.0 as f32
    let t: f32 = if dz_pos != (R > 0.0 as f32) { t0 } else { t1 }
    if !(t >= 0.0) {
        return 0
    }
    let hx: f32 = ox + (t * dx)
    let hy: f32 = oy + (t * dy)
    let n0: rec.Vec3f = linalg_shims.vec3_make(hx, hy, oz + (t * dz))
    let n1: rec.Vec3f = linalg_shims.vec3_normalize(n0)
    let dot: f32 = linalg_shims.vec3_dot(n1, rd)
    let flip: bool = dot > 0.0 as f32
    let nn: rec.Vec3f = linalg_shims.vec3_neg(n1)
    let nf: rec.Vec3f = if flip { nn } else { n1 }
    mem.store_f32(out_t, t)
    codec.write_vec3f(out_n, nf)
    return 1
}

// Trace ray from film (z=0) through lens stack (rear ne-1 .. front 0) in camera space (+z toward scene)
fn trace_lenses_from_film(stk: usize, ro_in: rec.Vec3f, rd_in: rec.Vec3f, out_ro: usize, out_rd: usize) -> i32 {
    let t_a: usize = mem.stack(4, 4)
    let n_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let wt_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let etap_a: usize = mem.stack(4, 4)
    let ne: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    let i_start: i32 = ne - 1
    var ei: i32 = i_start
    var ro: rec.Vec3f = ro_in
    var rd: rec.Vec3f = rd_in
    var z_prev: f32 = 0.0 as f32
    var exit_trace_loop: i32 = 0
    loop {
        if ei < 0 {
            exit_trace_loop = 0
            break
        }
        let el: usize = stk + layout.LENS_STACK_ELEMENTS + ei as i64 as usize * layout.LENS_ELEMENT_SIZE
        let rad: f32 = mem.load_f32(el + layout.LENS_ELEMENT_RADIUS)
        let thk: f32 = mem.load_f32(el + layout.LENS_ELEMENT_THICKNESS)
        let eta_el: f32 = mem.load_f32(el + layout.LENS_ELEMENT_ETA)
        let apr: f32 = mem.load_f32(el + layout.LENS_ELEMENT_APERTURE)
        let z_el: f32 = z_prev + thk
        var ro_n: rec.Vec3f = rec.zero_vec3f()
        var rd_n: rec.Vec3f = rec.zero_vec3f()
        if rad == 0.0 as f32 {
            let roz: f32 = ro.z
            let rdz: f32 = rd.z
            if rdz == 0.0 as f32 {
                exit_trace_loop = 1
                break
            }
            let ts: f32 = (z_el - roz) / rdz
            if ts < 0.0 as f32 {
                exit_trace_loop = 1
                break
            }
            let step_s: rec.Vec3f = linalg_shims.vec3_scale(rd, ts)
            let ph_s: rec.Vec3f = linalg_shims.vec3_add(ro, step_s)
            let sx: f32 = ph_s.x
            let sy: f32 = ph_s.y
            let r2_s0: f32 = sx * sx
            let r2_s: f32 = r2_s0 + (sy * sy)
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
            let t_h: f32 = mem.load_f32(t_a)
            let n_h: rec.Vec3f = codec.read_vec3f(n_a)
            let step_h: rec.Vec3f = linalg_shims.vec3_scale(rd, t_h)
            let ph_h: rec.Vec3f = linalg_shims.vec3_add(ro, step_h)
            let hx: f32 = ph_h.x
            let hy: f32 = ph_h.y
            let r2_h0: f32 = hx * hx
            let r2_h: f32 = r2_h0 + (hy * hy)
            if r2_h > (apr * apr) {
                exit_trace_loop = 1
                break
            }
            let eim1: i32 = ei - 1
            var eta_t: f32 = 0.0
            if eim1 < 0 {
                eta_t = 1.0 as f32
            } else {
                let elp: usize = stk + layout.LENS_STACK_ELEMENTS + eim1 as i64 as usize * layout.LENS_ELEMENT_SIZE
                let eta_p0: f32 = mem.load_f32(elp + layout.LENS_ELEMENT_ETA)
                let eta_p: f32 = if eta_p0 <= 0.0 as f32 { 1.0 as f32 } else { eta_p0 }
                eta_t = eta_p
            }
            let eta_i: f32 = if eta_el <= 0.0 as f32 { 1.0 as f32 } else { eta_el }
            let eta_rel: f32 = eta_t / eta_i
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
fn trace_lenses_from_scene(stk: usize, ro_in: rec.Vec3f, rd_in: rec.Vec3f, front_z: f32, out_ro: usize, out_rd: usize) -> i32 {
    let t_a: usize = mem.stack(4, 4)
    let n_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let wt_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let etap_a: usize = mem.stack(4, 4)
    let ne: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    var ei: i32 = 0
    var ro: rec.Vec3f = ro_in
    var rd: rec.Vec3f = rd_in
    var z_el: f32 = front_z
    var exit_trace_loop: i32 = 0
    loop {
        if ei >= ne {
            exit_trace_loop = 0
            break
        }
        let el: usize = stk + layout.LENS_STACK_ELEMENTS + ei as i64 as usize * layout.LENS_ELEMENT_SIZE
        let rad: f32 = mem.load_f32(el + layout.LENS_ELEMENT_RADIUS)
        let thk: f32 = mem.load_f32(el + layout.LENS_ELEMENT_THICKNESS)
        let eta_el: f32 = mem.load_f32(el + layout.LENS_ELEMENT_ETA)
        let apr: f32 = mem.load_f32(el + layout.LENS_ELEMENT_APERTURE)
        var ro_n: rec.Vec3f = rec.zero_vec3f()
        var rd_n: rec.Vec3f = rec.zero_vec3f()
        if rad == 0.0 as f32 {
            let roz: f32 = ro.z
            let rdz: f32 = rd.z
            if rdz == 0.0 as f32 {
                exit_trace_loop = 1
                break
            }
            let ts: f32 = (z_el - roz) / rdz
            if ts < 0.0 as f32 {
                exit_trace_loop = 1
                break
            }
            let step_s: rec.Vec3f = linalg_shims.vec3_scale(rd, ts)
            let ph_s: rec.Vec3f = linalg_shims.vec3_add(ro, step_s)
            let sx: f32 = ph_s.x
            let sy: f32 = ph_s.y
            let r2_s0: f32 = sx * sx
            let r2_s: f32 = r2_s0 + (sy * sy)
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
            let t_h: f32 = mem.load_f32(t_a)
            let n_h: rec.Vec3f = codec.read_vec3f(n_a)
            let step_h: rec.Vec3f = linalg_shims.vec3_scale(rd, t_h)
            let ph_h: rec.Vec3f = linalg_shims.vec3_add(ro, step_h)
            let hx: f32 = ph_h.x
            let hy: f32 = ph_h.y
            let r2_h0: f32 = hx * hx
            let r2_h: f32 = r2_h0 + (hy * hy)
            if r2_h > (apr * apr) {
                exit_trace_loop = 1
                break
            }
            var eta_i: f32 = 0.0
            if ei == 0 {
                eta_i = 1.0 as f32
            } else {
                let elp: usize = stk + layout.LENS_STACK_ELEMENTS + (ei - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE
                let eta_p0: f32 = mem.load_f32(elp + layout.LENS_ELEMENT_ETA)
                let eta_p: f32 = if eta_p0 <= 0.0 as f32 { 1.0 as f32 } else { eta_p0 }
                eta_i = eta_p
            }
            let eta_t: f32 = if eta_el <= 0.0 as f32 { 1.0 as f32 } else { eta_el }
            let eta_rel: f32 = eta_t / eta_i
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
        let z_next: f32 = z_el - thk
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
fn focus_thick_lens(stk: usize, focus_dist: f32) {
    let ro1: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd1: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let ro2: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd2: usize = mem.stack(layout.VEC3F_SIZE, 4)
    if !(focus_dist > 0.0 as f32) {
        return
    }
    let ne: i32 = mem.load_i32(stk + layout.LENS_STACK_COUNT)
    if !(ne > 0) {
        return
    }
    var zi: i32 = 0
    var fz_acc: f32 = 0.0 as f32
    var fz_acc1: f32 = 0.0
    loop {
        let zp: usize = stk + layout.LENS_STACK_ELEMENTS + zi as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
        let zth: f32 = mem.load_f32(zp)
        fz_acc1 = fz_acc + zth
        let zi1: i32 = zi + 1
        if !(zi1 < ne) {
            break
        }
        zi = zi1
        fz_acc = fz_acc1
    }
    let rz_p: usize = stk + layout.LENS_STACK_REAR_Z
    let rear_z: f32 = mem.load_f32(rz_p)
    let film_diag: f32 = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
    let parax_x: f32 = film_diag * 0.001 as f32
    let ro_sc: rec.Vec3f = linalg_shims.vec3_make(parax_x, 0.0 as f32, fz_acc1 + 1.0 as f32)
    let rd_sc: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    // v4 applies Scale(1, 1, -1) to this ray, including its error
    // offset. We already trace with camera-space z, so keep the offset
    // and cancel the reflection by using the identity transform.
    let identity = mem.stack(layout.TRANSFORM_SIZE, 16)
    let unused = mem.stack(8, 8)
    linalg_shims.xform_identity(identity)
    linalg_shims.mat4_apply_ray_tmax(identity + layout.TRANSFORM_MATRIX, ro_sc, rd_sc, 0.0, ro1, rd1, unused)
    let shifted = codec.read_vec3f(ro1)
    let ok1: i32 = trace_lenses_from_scene(stk, shifted, rd_sc, fz_acc1, ro1, rd1)
    if ok1 == 0 {
        return
    }
    let ro_fl: rec.Vec3f = linalg_shims.vec3_make(parax_x, 0.0 as f32, rear_z - 1.0 as f32)
    let rd_fl: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let ok2: i32 = trace_lenses_from_film(stk, ro_fl, rd_fl, ro2, rd2)
    if ok2 == 0 {
        return
    }
    let o1: rec.Vec3f = codec.read_vec3f(ro1)
    let d1: rec.Vec3f = codec.read_vec3f(rd1)
    let o2: rec.Vec3f = codec.read_vec3f(ro2)
    let d2: rec.Vec3f = codec.read_vec3f(rd2)
    let d1x: f32 = d1.x
    let d2x: f32 = d2.x
    let ad1x: f32 = ffi.fabs_f32(d1x)
    let ad2x: f32 = ffi.fabs_f32(d2x)
    let g1: bool = ad1x > 1e-12 as f32
    if !(g1 && (ad2x > 1e-12 as f32)) {
        return
    }
    let o1x: f32 = o1.x
    let o1z: f32 = o1.z
    let d1z: f32 = d1.z
    let fz0: f32 = - (o1z + ((-o1x / d1x) * d1z))
    let pz0: f32 = - (o1z + (((parax_x - o1x) / d1x) * d1z))
    let pz1: f32 = - (o2.z + (((parax_x - o2.x) / d2x) * d2.z))
    let f_len: f32 = fz0 - pz0
    let t_a0: f32 = pz1 - -focus_dist
    let t_a: f32 = t_a0 - pz0
    let c_val = t_a * (t_a0 - 4.0 as f32 * f_len - pz0)
    if !(c_val > 0.0 as f32) {
        return
    }
    let rc: f32 = ffi.sqrt_f32(c_val)
    let new_rz: f32 = rear_z + (0.5 as f32 * ((t_a0 + pz0) - rc))
    if !(new_rz > 0.001 as f32) {
        return
    }
    let last_th_p: usize = stk + layout.LENS_STACK_ELEMENTS + (ne - 1) as i64 as usize * layout.LENS_ELEMENT_SIZE + layout.LENS_ELEMENT_THICKNESS
    mem.store_f32(last_th_p, new_rz)
    mem.store_f32(rz_p, new_rz)
}

// The v4 exit pupil estimate uses a 1024 x 1024 low-discrepancy
// sequence in each of the 64 radial film intervals.
const PUPIL_SAMPLES: i32 = 1048576

fn bound_exit_pupil(stk: usize, film_x0: f32, film_x1: f32) -> rec.Bounds2f {
    let ro_tmp: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd_tmp: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rear_z: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
    let rear_r: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_RADIUS)
    let proj_r: f32 = rear_r * 1.5 as f32
    let proj_w: f32 = proj_r * 2.0 as f32
    let neg_proj_r: f32 = -proj_r
    var i: i32 = 0
    var min_x: f32 = mem.f32_from_bits(0x7f800000)
    var min_y: f32 = mem.f32_from_bits(0x7f800000)
    var max_x: f32 = mem.f32_from_bits(0xff800000)
    var max_y: f32 = mem.f32_from_bits(0xff800000)
    while i < PUPIL_SAMPLES {
        let i64_value: i64 = i as u32 as i64
        let u0: f32 = sampling.radical_inverse_indexed(0, i64_value)
        let u1: f32 = sampling.radical_inverse_indexed(1, i64_value)
        let rx_a: f32 = (1.0 as f32 - u0) * neg_proj_r
        let rx: f32 = rx_a + (u0 * proj_r)
        let ry_a: f32 = (1.0 as f32 - u1) * neg_proj_r
        let ry: f32 = ry_a + (u1 * proj_r)
        let in_x0: bool = rx >= min_x
        let in_x1: bool = rx <= max_x
        let in_y0: bool = ry >= min_y
        let in_y1: bool = ry <= max_y
        let in_x: bool = in_x0 && in_x1
        var min_x_n: f32 = 0.0
        var min_y_n: f32 = 0.0
        var max_x_n: f32 = 0.0
        var max_y_n: f32 = 0.0
        if in_x && (in_y0 && in_y1) {
            min_x_n = min_x
            min_y_n = min_y
            max_x_n = max_x
            max_y_n = max_y
        } else {
            let t_fx = (i as f32 + 0.5) / (PUPIL_SAMPLES as f32)
            let fx_a: f32 = (1.0 as f32 - t_fx) * film_x0
            let pf: rec.Vec3f = linalg_shims.vec3_make(fx_a + (t_fx * film_x1), 0.0 as f32, 0.0 as f32)
            let pr: rec.Vec3f = linalg_shims.vec3_make(rx, ry, rear_z)
            let d = linalg_shims.vec3_sub(pr, pf)
            let tr_ok = trace_lenses_from_film(stk, pf, d, ro_tmp, rd_tmp)
            if tr_ok != 0 {
                let nx0: f32 = ffi.minnum_f32(min_x, rx)
                let ny0: f32 = ffi.minnum_f32(min_y, ry)
                let nx1: f32 = ffi.maxnum_f32(max_x, rx)
                let ny1: f32 = ffi.maxnum_f32(max_y, ry)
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
        let e0: rec.Bounds2f = rec.Bounds2f { x_min: 1.0 as f32, y_min: 0.0, x_max: 0.0, y_max: 0.0 }
        let e1: rec.Bounds2f = vec.with_bounds2f_1(e0, 1.0 as f32)
        let e2: rec.Bounds2f = vec.with_bounds2f_2(e1, -1.0 as f32)
        let e3: rec.Bounds2f = vec.with_bounds2f_3(e2, -1.0 as f32)
        return e3
    }
    let pw2: f32 = proj_w * proj_w
    let diag: f32 = ffi.sqrt_f32(pw2 + pw2)
    let exp = (diag * 2.0) / ffi.sqrt_f32(PUPIL_SAMPLES as f32)
    let bx0: f32 = min_x - exp
    let by0: f32 = min_y - exp
    let bx1: f32 = max_x + exp
    let by1: f32 = max_y + exp
    let b0: rec.Bounds2f = rec.Bounds2f { x_min: bx0, y_min: 0.0, x_max: 0.0, y_max: 0.0 }
    let b1: rec.Bounds2f = vec.with_bounds2f_1(b0, by0)
    let b2: rec.Bounds2f = vec.with_bounds2f_2(b1, bx1)
    let b3: rec.Bounds2f = vec.with_bounds2f_3(b2, by1)
    return b3
}

fn sample_film_intervals(first: i64, end: i64, tid: i32, stk: usize) {
    let diagonal = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
    var i = first
    while i < end {
        let r0 = (i as f32 / 64.0) * diagonal * 0.5
        let r1 = ((i + 1) as f32 / 64.0) * diagonal * 0.5
        let bounds = bound_exit_pupil(stk, r0, r1)
        codec.write_bounds2f(stk + layout.LENS_STACK_PUPIL_BOUNDS + i as usize * layout.BOUNDS2F_SIZE, bounds)
        i = i + 1
    }
}

fn compute_exit_pupil_bounds(stk: usize) {
    ffi.lml_parallel_for(0, 64, 1, mem.function(sample_film_intervals), stk)
}

pub fn realistic_generate_ray_weighted(cam: usize, lens_id: i32, p_film: rec.Vec2f, u_lens: rec.Vec2f, time: f32, med_id: i32, out_weight: usize) -> rec.Ray {
    let ro_out: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rd_out: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let m_p = animated.transform_at(cam, time, frame)
    let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let lid_ok0: bool = lens_id >= 0
    if lid_ok0 && (lens_id < 16) {
        let stk: usize = data.lens_stacks() + lens_id as i64 as usize * layout.LENS_STACK_SIZE
        let rear_z: f32 = mem.load_f32(stk + layout.LENS_STACK_REAR_Z)
        let px: f32 = p_film.x
        let py: f32 = p_film.y
        let rxf: f32 = rx as f32
        let ryf: f32 = ry as f32
        if rx > 0 && ry > 0 {
            let film_diag = mem.load_f32(stk + layout.LENS_STACK_FILM_DIAGONAL)
            let aspect = ryf / rxf
            let width = ffi.sqrt_f32((film_diag * film_diag) / (1.0 as f32 + aspect * aspect))
            let height = aspect * width
            let u = px / rxf
            let v = py / ryf
            let fx = - ((1.0 as f32 - u) * (-width * 0.5) + u * (width * 0.5))
            let fy = (1.0 as f32 - v) * (-height * 0.5) + v * (height * 0.5)
            let p_sens: rec.Vec3f = linalg_shims.vec3_make(fx, fy, 0.0 as f32)
            let rf2_0: f32 = fx * fx
            let r_film: f32 = ffi.sqrt_f32(rf2_0 + (fy * fy))
            let bin_i0: i32 = ((r_film / (film_diag * 0.5 as f32)) * 64.0 as f32) as i32
            let bin_i1: i32 = if bin_i0 < 0 { 0 } else { bin_i0 }
            let pb_p: usize = stk + layout.LENS_STACK_PUPIL_BOUNDS + (if bin_i1 > 63 { 63 } else { bin_i1 }) as u32 as i64 as usize * layout.BOUNDS2F_SIZE
            let pb: rec.Bounds2f = codec.read_bounds2f(pb_p)
            let bx0: f32 = pb.x_min
            let by0: f32 = pb.y_min
            let bx1: f32 = pb.x_max
            let by1: f32 = pb.y_max
            let bdx: f32 = bx1 - bx0
            let bdy: f32 = by1 - by0
            let area: f32 = bdx * bdy
            let dx_ok: bool = bdx > 0.0 as f32
            let dy_ok: bool = bdy > 0.0 as f32
            let ar_ok: bool = area > 0.0 as f32
            if (dx_ok && dy_ok) && ar_ok {
                let pdf_ep: f32 = 1.0 as f32 / area
                let ux: f32 = u_lens.x
                let uy: f32 = u_lens.y
                let plx_a: f32 = (1.0 as f32 - ux) * bx0
                let plx: f32 = plx_a + (ux * bx1)
                let ply_a: f32 = (1.0 as f32 - uy) * by0
                let ply: f32 = ply_a + (uy * by1)
                let rf_nz: bool = r_film < 0.0 as f32 || r_film > 0.0 as f32
                let sin_raw: f32 = fy / r_film
                let cos_raw: f32 = fx / r_film
                let sin_t: f32 = if rf_nz { sin_raw } else { 0.0 as f32 }
                let cos_t: f32 = if rf_nz { cos_raw } else { 1.0 as f32 }
                let rot_x0: f32 = -sin_t * ply
                let rot_x: f32 = rot_x0 + (cos_t * plx)
                let rot_y0: f32 = cos_t * ply
                let p_pupil: rec.Vec3f = linalg_shims.vec3_make(rot_x, rot_y0 + (sin_t * plx), rear_z)
                let d_init = linalg_shims.vec3_sub(p_pupil, p_sens)
                let tr_ok = trace_lenses_from_film(stk, p_sens, d_init, ro_out, rd_out)
                if tr_ok != 0 {
                    if out_weight != 0 {
                        let cos_th = linalg_shims.vec3_normalize(d_init).z
                        let c2: f32 = cos_th * cos_th
                        let c4: f32 = c2 * c2
                        let w_den: f32 = pdf_ep * (rear_z * rear_z)
                        let w_ok: bool = w_den > 0.0 as f32
                        let w_val: f32 = if w_ok { c4 / w_den } else { 0.0 as f32 }
                        mem.store_f32(out_weight, w_val)
                    }
                    let ro: rec.Vec3f = codec.read_vec3f(ro_out)
                    let rd: rec.Vec3f = codec.read_vec3f(rd_out)
                    // RealisticCamera applies the same origin offset as other
                    // cameras but explicitly normalizes its final direction.
                    let limit = mem.stack(4, 8)
                    linalg_shims.mat4_apply_ray_tmax(m_p, ro, rd, 0.0, ro_out, rd_out, limit)
                    let ow = codec.read_vec3f(ro_out)
                    let dw0 = codec.read_vec3f(rd_out)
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
        mem.store_f32(out_weight, 0.0 as f32)
    }
    let rz0: rec.Ray = rec.Ray { origin: rec.zero_vec3f(), direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let rz1: rec.Ray = vec.with_ray_1(rz0, rec.zero_vec3f())
    let rz2: rec.Ray = vec.with_ray_2(rz1, time)
    let rz3: rec.Ray = vec.with_ray_3(rz2, med_id)
    return rz3
}

fn realistic_generate_ray(cam: usize, lens_id: i32, p_film: rec.Vec2f, u_lens: rec.Vec2f, time: f32, med_id: i32) -> rec.Ray {
    let r: rec.Ray = realistic_generate_ray_weighted(cam, lens_id, p_film, u_lens, time, med_id, 0)
    return r
}

pub fn realistic_camera_sample_wi(cam: usize, time: f32, ref_p: rec.Vec3f, u_lens: rec.Vec2f) -> rec.RealisticCameraWiSample {
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let f1 = animated.transform_at(cam, time, frame)
    let m: usize = f1 + layout.TRANSFORM_MATRIX
    let mi: usize = f1 + layout.TRANSFORM_INVERSE
    let th: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
    let sx0: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X0)
    let sx1: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X1)
    let sy0: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y0)
    let sy1: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y1)
    let lens_r: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let focal_d: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_FOCAL_DISTANCE)
    let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let has_dof: bool = lens_r > 0.0 as f32
    var pl_c: rec.Vec3f = rec.zero_vec3f()
    var lens_area: f32 = 0.0
    if has_dof {
        let dsk: rec.Vec2f = sampling.sample_uniform_disk_concentric(u_lens)
        let lx: f32 = dsk.x * lens_r
        let pl_c_d: rec.Vec3f = linalg_shims.vec3_make(lx, dsk.y * lens_r, 0.0 as f32)
        let la_d: f32 = 3.1415927 as f32 * (lens_r * lens_r)
        pl_c = pl_c_d
        lens_area = la_d
    } else {
        let pl_c_p: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
        pl_c = pl_c_p
        lens_area = 1.0 as f32
    }
    let pl_w: rec.Vec3f = linalg_shims.mat4_apply_point(m, pl_c)
    let dv: rec.Vec3f = linalg_shims.vec3_sub(pl_w, ref_p)
    let d2: f32 = linalg_shims.vec3_len_sq(dv)
    if !(d2 > 0.0 as f32) {
        return rec.zero_realistic_camera_wi_sample()
    }
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(dv)
    let nwi: rec.Vec3f = linalg_shims.vec3_neg(wi)
    let w_cam0: rec.Vec3f = linalg_shims.mat4_apply_vec(mi, nwi)
    let w_cam: rec.Vec3f = linalg_shims.vec3_normalize(w_cam0)
    let cos_th: f32 = w_cam.z
    if !(cos_th > 0.0 as f32) {
        return rec.zero_realistic_camera_wi_sample()
    }
    let ft: f32 = if has_dof { focal_d } else { 1.0 as f32 }
    let st_f: rec.Vec3f = linalg_shims.vec3_scale(w_cam, ft / cos_th)
    let pfoc: rec.Vec3f = linalg_shims.vec3_add(pl_c, st_f)
    let pfx: f32 = pfoc.x
    let pfy: f32 = pfoc.y
    let zth: f32 = pfoc.z * th
    let dsx: f32 = sx1 - sx0
    let dsy: f32 = sy1 - sy0
    let zth_b: bool = !(zth < 0.0 as f32 || zth > 0.0 as f32)
    let dsx_b: bool = !(dsx < 0.0 as f32 || dsx > 0.0 as f32)
    let dsy_b: bool = !(dsy < 0.0 as f32 || dsy > 0.0 as f32)
    if (zth_b || dsx_b) || dsy_b {
        return rec.zero_realistic_camera_wi_sample()
    }
    let sx: f32 = pfx / zth
    let sy: f32 = pfy / zth
    let nx: f32 = (sx - sx0) / dsx
    let ny: f32 = (sy1 - sy) / dsy
    let ox0: bool = !(nx >= 0.0 as f32)
    let ox1: bool = !(nx < 1.0 as f32)
    let oy0: bool = !(ny >= 0.0 as f32)
    let oy1: bool = !(ny < 1.0 as f32)
    let ox: bool = ox0 || ox1
    if ox || (oy0 || oy1) {
        return rec.zero_realistic_camera_wi_sample()
    }
    let px: f32 = nx * rx as f32
    let py: f32 = ny * ry as f32
    let pr0: rec.Vec2f = rec.Vec2f { x: px, y: 0.0 }
    let pr: rec.Vec2f = vec.with_vec2f_1(pr0, py)
    let aw: f32 = dsx * th
    let A_img: f32 = aw * (dsy * th)
    let c2: f32 = cos_th * cos_th
    let c4: f32 = c2 * c2
    let We: f32 = 1.0 as f32 / ((A_img * lens_area) * c4)
    let pdf: f32 = d2 / (lens_area * cos_th)
    let r0: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_0(rec.zero_realistic_camera_wi_sample(), We)
    let r1: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_1(r0, wi)
    let r2: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_2(r1, pdf)
    let r3: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_3(r2, pl_w)
    let r4: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_4(r3, pr)
    let r5: rec.RealisticCameraWiSample = vec.with_realistic_camera_wi_sample_5(r4, 1)
    return r5
}

// Camera::PDF_We helper
pub fn realistic_camera_pdf_we(cam: usize, time: f32, rd_w: rec.Vec3f, out_pdf_pos: usize, out_pdf_dir: usize) {
    let th: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
    let sx0: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X0)
    let sx1: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X1)
    let sy0: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y0)
    let sy1: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y1)
    let lens_r: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let inverse = animated.transform_at(cam, time, frame) + layout.TRANSFORM_INVERSE
    let wc0 = linalg_shims.mat4_apply_vec(inverse, rd_w)
    let wc: rec.Vec3f = linalg_shims.vec3_normalize(wc0)
    let ct: f32 = wc.z
    if ct > 0.0 as f32 {
        let has_dof: bool = lens_r > 0.0 as f32
        let la: f32 = if has_dof { 3.1415927 as f32 * (lens_r * lens_r) } else { 1.0 as f32 }
        let dsx: f32 = sx1 - sx0
        let dsy: f32 = sy1 - sy0
        let aw: f32 = dsx * th
        let A_img: f32 = aw * (dsy * th)
        let den: f32 = A_img * ((ct * ct) * ct)
        if den > 0.0 as f32 {
            let ppos: f32 = 1.0 as f32 / la
            let pdir: f32 = 1.0 as f32 / den
            mem.store_f32(out_pdf_pos, ppos)
            mem.store_f32(out_pdf_dir, pdir)
            return
        }
    }
    mem.store_f32(out_pdf_pos, 0.0 as f32)
    mem.store_f32(out_pdf_dir, 0.0 as f32)
}
