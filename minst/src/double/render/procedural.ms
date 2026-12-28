use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use formats.ptex
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use std.native as mem
use tables.storage as data

fn v3_avg(v: rec.Vec3f) -> f64 {
    let r: f64 = v.x
    let g: f64 = v.y
    let b: f64 = v.z
    let eq0: bool = r == g
    return if eq0 && (g == b) { r } else { ((r + g) + b) / 3.0 }
}

fn v3_mul(a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let rx: f64 = a.x * b.x
    let ry: f64 = a.y * b.y
    let r: rec.Vec3f = linalg_shims.vec3_make(rx, ry, a.z * b.z)
    return r
}

fn v3_lerp_t(t: f64, a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let rx: f64 = float_bits.lerp(t, a.x, b.x)
    let ry: f64 = float_bits.lerp(t, a.y, b.y)
    let rz: f64 = float_bits.lerp(t, a.z, b.z)
    let r: rec.Vec3f = linalg_shims.vec3_make(rx, ry, rz)
    return r
}

fn clamp_nan(v: f64, lo: f64, hi: f64) -> f64 {
    let v1: f64 = if v >= lo { v } else { lo }
    return if v1 <= hi { v1 } else { hi }
}

// Exact parity of floor(x) without fptosi UB: for |floor(x)| >= 2^24 every finite float is even
fn safe_floor_parity(x: f64) -> i32 {
    let fx: f64 = ffi.floor_f64(x)
    let afx: f64 = ffi.fabs_f64(fx)
    return (if afx < 16777216.0 { fx } else { 0.0 }) as i32 & 1
}

fn eval_scaled_uv(tp: usize, uv: rec.Vec2f) -> rec.Vec2f {
    let us: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_U_SCALE)
    let vs: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_V_SCALE)
    let ud: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_U_OFFSET)
    let vd: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_V_OFFSET)
    let su: f64 = ud + (uv.x * us)
    let sv: f64 = vd + (uv.y * vs)
    let r0: rec.Vec2f = rec.Vec2f { x: su, y: 0.0 }
    let r1: rec.Vec2f = vec.with_vec2f_1(r0, sv)
    return r1
}

// The same image footprint is used for direct, nested and displaced lookups.
// v4 reflects the coordinate with respect to the image origin after mapping.
pub fn image_coordinates(tp: usize, p: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs) -> rec.ImageCoordinates {
    let mapping: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_EXTRA)
    var s: f64 = 0.0
    var t0: f64 = 0.0
    var dsdx: f64 = 0.0
    var dtdx: f64 = 0.0
    var dsdy: f64 = 0.0
    var dtdy: f64 = 0.0
    if mapping == 0 {
        let st: rec.Vec2f = eval_scaled_uv(tp, uv)
        let u: f64 = st.x
        let v: f64 = st.y
        let us: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_U_SCALE)
        let vs: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_V_SCALE)
        let diffs: rec.F64x4 = footprint.uv
        let ux: f64 = us * diffs.x
        let vx: f64 = vs * diffs.y
        let uy: f64 = us * diffs.z
        let vy: f64 = vs * diffs.w
        s = u
        t0 = v
        dsdx = ux
        dtdx = vx
        dsdy = uy
        dtdy = vy
    } else {
        let pt: rec.Vec3f = linalg_shims.mat4_apply_point(mapping, p)
        let dpdx: rec.Vec3f = linalg_shims.mat4_apply_vec(mapping, footprint.dpdx)
        let dpdy: rec.Vec3f = linalg_shims.mat4_apply_vec(mapping, footprint.dpdy)
        let kind: i32 = mem.load_i32(mapping + layout.IMAGE_MAPPING_KIND)
        var a: f64 = 0.0
        var b: f64 = 0.0
        var ds: rec.Vec3f = rec.zero_vec3f()
        var dt: rec.Vec3f = rec.zero_vec3f()
        if kind == 3 {
            let v1: rec.Vec3f = codec.read_vec3f(mapping + layout.IMAGE_MAPPING_OFFSET_U)
            let v2: rec.Vec3f = codec.read_vec3f(mapping + layout.IMAGE_MAPPING_OFFSET_V)
            let ud: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_U_OFFSET)
            let vd: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_V_OFFSET)
            let u0: f64 = linalg_shims.vec3_dot(pt, v1)
            let v0: f64 = linalg_shims.vec3_dot(pt, v2)
            let pu: f64 = ud + u0
            let pv: f64 = vd + v0
            a = pu
            b = pv
            ds = v1
            dt = v2
        } else {
            let x: f64 = pt.x
            let y: f64 = pt.y
            let z: f64 = pt.z
            let xx: f64 = x * x
            let xy: f64 = xx + (y * y)
            let off_axis: bool = xy > 0.0
            let r2: f64 = if off_axis { xy } else { 1.0 }
            let den: f64 = 6.283185307179586 * r2
            let gx: f64 = -y / den
            let az: rec.Vec3f = linalg_shims.vec3_make(gx, x / den, 0.0)
            if kind == 2 {
                let angle: f64 = ffi.lml_atan2(y, x)
                let cu: f64 = (3.141592653589793 + angle) * 0.15915494309189535
                a = cu
                b = z
                ds = az
                dt = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
            } else {
                let unit: rec.Vec3f = linalg_shims.vec3_normalize(pt)
                let theta: f64 = float_bits.safe_acosf(unit.z)
                let phi0: f64 = ffi.lml_atan2(unit.y, unit.x)
                let neg: bool = phi0 < 0.0
                let phi: f64 = if neg { phi0 + 6.283185307179586 } else { phi0 }
                let su: f64 = theta * 0.3183098861837907
                let sv: f64 = phi * 0.15915494309189535
                let r: f64 = ffi.sqrt_f64(r2)
                let scale: f64 = 1.0 / (3.141592653589793 * (r2 + (z * z)))
                let xz: f64 = x * z
                let yz: f64 = y * z
                let tx: f64 = xz / r
                let ty: f64 = yz / r
                let dir: rec.Vec3f = linalg_shims.vec3_make(tx, ty, if off_axis { -r } else { 0.0 })
                let elevation: rec.Vec3f = linalg_shims.vec3_scale(dir, scale)
                a = su
                b = sv
                ds = az
                dt = elevation
            }
        }
        let ax: f64 = linalg_shims.vec3_dot(ds, dpdx)
        let bx: f64 = linalg_shims.vec3_dot(dt, dpdx)
        let ay: f64 = linalg_shims.vec3_dot(ds, dpdy)
        let by: f64 = linalg_shims.vec3_dot(dt, dpdy)
        s = a
        t0 = b
        dsdx = ax
        dtdx = bx
        dsdy = ay
        dtdy = by
    }
    let t: f64 = 1.0 - t0
    let c0: rec.ImageCoordinates = vec.with_image_coordinates_0(rec.zero_image_coordinates(), s)
    let c1: rec.ImageCoordinates = vec.with_image_coordinates_1(c0, t)
    let c2: rec.ImageCoordinates = vec.with_image_coordinates_2(c1, dsdx)
    let c3: rec.ImageCoordinates = vec.with_image_coordinates_3(c2, dtdx)
    let c4: rec.ImageCoordinates = vec.with_image_coordinates_4(c3, dsdy)
    let c5: rec.ImageCoordinates = vec.with_image_coordinates_5(c4, dtdy)
    return c5
}

fn safe_fptosi_nonneg(x: f64) -> i32 {
    let x1: f64 = if x >= 0.0 { x } else { 0.0 }
    return (if x1 <= 2147483392.0 { x1 } else { 2147483392.0 }) as i32
}

// v4 FBm and Turbulence use the two screen differentials in the leaf's
// texture space. Only the last visible octave is partially weighted.
fn proc_fractal(data_value: usize, footprint: rec.TextureDiffs, scale: f64, p: rec.Vec3f, octaves: i32, omega: f64, turbulence: bool) -> f64 {
    let m: usize = data_value + layout.PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER
    let dx0: rec.Vec3f = linalg_shims.mat4_apply_vec(m, footprint.dpdx)
    let dy0: rec.Vec3f = linalg_shims.mat4_apply_vec(m, footprint.dpdy)
    let tx: rec.Vec3f = linalg_shims.vec3_scale(dx0, scale)
    let ty: rec.Vec3f = linalg_shims.vec3_scale(dy0, scale)
    let lx: f64 = linalg_shims.vec3_dot(tx, tx)
    let ly: f64 = linalg_shims.vec3_dot(ty, ty)
    let len2: f64 = ffi.maxnum_f64(lx, ly)
    let has_size: bool = len2 > 0.0
    let ln: f64 = ffi.lml_log(if has_size { len2 } else { 1.0 })
    let n0: f64 = -1.0 - ((ln * 1.4426950408889634) * 0.5)
    let count: i32 = if octaves > 0 { octaves } else { 0 }
    let limit: i32 = if count > 32 { 32 } else { count }
    let max: f64 = limit as f64
    let n: f64 = clamp_nan(if has_size { n0 } else { max }, 0.0, max)
    let nint: i32 = n as i32
    let px: f64 = p.x
    let py: f64 = p.y
    let pz: f64 = p.z
    var i: i32 = 0
    var sum: f64 = 0.0
    var amp: f64 = 1.0
    var freq: f64 = 1.0
    var abs: f64 = 0.0
    var v: f64 = 0.0
    loop {
        let qx: f64 = px * freq
        let qy: f64 = py * freq
        let nv: f64 = linalg_shims.perlin_noise3(qx, qy, pz * freq)
        abs = ffi.fabs_f64(nv)
        v = if turbulence { abs } else { nv }
        if !(i < nint) {
            break
        }
        let sum1: f64 = sum + (amp * v)
        let amp1: f64 = amp * omega
        let freq1: f64 = freq * 1.99
        let i1: i32 = i + 1
        i = i1
        sum = sum1
        amp = amp1
        freq = freq1
    }
    let num: f64 = (n - nint as f64) - 0.3
    let t: f64 = clamp_nan(num / (0.7 - 0.3), 0.0, 1.0)
    let t2: f64 = t * t
    let w: f64 = t2 * (3.0 - (2.0 * t))
    if !turbulence {
        return sum + ((amp * w) * v)
    }
    let mix: f64 = float_bits.lerp(w, 0.2, abs)
    let start: f64 = sum + (amp * mix)
    var j: i32 = nint
    var acc: f64 = start
    var o: f64 = amp
    while j < limit {
        let acc1: f64 = acc + (o * 0.2)
        let o1: f64 = o * omega
        let j1: i32 = j + 1
        j = j1
        acc = acc1
        o = o1
    }
    return acc
}

// The parser appends the parent after resolving its children. Requiring
// strictly decreasing IDs rejects cycles without truncating valid DAGs.
fn eval_child_rgb(texs: usize, tid: i32, fallback: rec.Vec3f, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32, parent: i32) -> rec.Vec3f {
    let bad0: bool = texs == 0
    let bad1: bool = tid < 0
    let bad2: bool = tid >= parent
    if (bad0 || bad1) || bad2 {
        return fallback
    }
    let r: rec.Vec3f = proc_tex_eval_rec(texs, tid, p, n, uv, footprint, face_idx)
    return r
}

// Map only the leaf's own 3D evaluation. Children may have been declared
// in a different coordinate system, so they still receive the render point.
fn map_texture_point(data_value: usize, p: rec.Vec3f) -> rec.Vec3f {
    let pt: rec.Vec3f = linalg_shims.mat4_apply_point(data_value + layout.PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER, p)
    return pt
}

// Triangle-filtered checker, v4 textures.cpp::Checkerboard. The two
// derivatives are screen directions, not axes of the mapped texture.
fn checker_integral(x: f64) -> f64 {
    let half: f64 = x * 0.5
    let cell: f64 = ffi.floor_f64(half)
    let y: f64 = (half - cell) - 0.5
    let a: f64 = ffi.fabs_f64(y)
    return half + (y * (1.0 - (a * 2.0)))
}

fn checker_axis(x: f64, dx: f64, dy: f64) -> f64 {
    let ax: f64 = ffi.fabs_f64(dx)
    let ay: f64 = ffi.fabs_f64(dy)
    let bound: f64 = ffi.maxnum_f64(ax, ay)
    let r: f64 = bound * 1.5
    let lo: f64 = x - r
    let hi: f64 = x + r
    let a: f64 = ffi.floor_f64(lo)
    let b: f64 = ffi.floor_f64(hi)
    if a == b {
        let parity: i32 = safe_floor_parity(x)
        return if parity == 0 { 1.0 } else { -1.0 }
    }
    let dhi: f64 = checker_integral(hi)
    let dc: f64 = checker_integral(x)
    let dlo: f64 = checker_integral(lo)
    let sum: f64 = (dhi - (dc * 2.0)) + dlo
    return sum / (r * r)
}

pub fn checker_weight(tp: usize, d: usize, p: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs) -> f64 {
    let dim: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM)
    if dim == 3 {
        let m: usize = d + layout.PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER
        let pt: rec.Vec3f = map_texture_point(d, p)
        let dtx: rec.Vec3f = linalg_shims.mat4_apply_vec(m, footprint.dpdx)
        let dty: rec.Vec3f = linalg_shims.mat4_apply_vec(m, footprint.dpdy)
        let fx: f64 = checker_axis(pt.x, dtx.x, dty.x)
        let fy: f64 = checker_axis(pt.y, dtx.y, dty.y)
        let fz: f64 = checker_axis(pt.z, dtx.z, dty.z)
        return 0.5 - (((0.5 * fx) * fy) * fz)
    }
    let coord: rec.Vec2f = eval_scaled_uv(tp, uv)
    let us: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_U_SCALE)
    let vs: f64 = mem.load_f64(tp + layout.PBRT_TEXTURE_V_SCALE)
    let duv: rec.F64x4 = footprint.uv
    let sx: f64 = duv.x * us
    let sy: f64 = duv.z * us
    let tx: f64 = duv.y * vs
    let ty: f64 = duv.w * vs
    let fs: f64 = checker_axis(coord.x, sx, sy)
    let ft: f64 = checker_axis(coord.y, tx, ty)
    return 0.5 - ((fs * ft) * 0.5)
}

pub fn proc_tex_eval_rec(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32) -> rec.Vec3f {
    let null_t: bool = texs == 0
    if null_t || (tid < 0) {
        return rec.zero_vec3f()
    }
    let tp: usize = texs + tid as u32 as i64 as usize * layout.PBRT_TEXTURE_SIZE
    let kind: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
    if kind != 0 {
        if kind == 1 {
            let mm: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_MIP_MAP)
            if mm != 0 {
                let coords: rec.ImageCoordinates = image_coordinates(tp, p, uv, footprint)
                let im_r: rec.Vec3f = image.mipmap_lookup_rgb(mm, coords.u, coords.v, coords.dudx, coords.dvdx, coords.dudy, coords.dvdy)
                return im_r
            }
        } else {
            let d: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_EXTRA)
            if d != 0 {
                if kind == 12 {
                    let nf_pt: i32 = ptex.ptex_num_faces(d)
                    if nf_pt > 0 {
                        var fid1: i32 = 0
                        if face_idx >= 0 {
                            fid1 = face_idx
                        } else {
                            let pzf: f64 = ffi.floor_f64(p.z)
                            let fid_pz: i32 = safe_fptosi_nonneg(pzf)
                            fid1 = fid_pz
                        }
                        let fid_oob_exp: bool = fid1 as u32 >= nf_pt as u32
                        var fid: i32 = 0
                        if fid_oob_exp {
                            let fid_m: i32 = (fid1 as u32 % nf_pt as u32) as i32
                            fid = fid_m
                        } else {
                            fid = fid1
                        }
                        let pt_uv: rec.Vec2f = eval_scaled_uv(tp, uv)
                        let pt_su: f64 = pt_uv.x
                        let pt_sv: f64 = pt_uv.y
                        let fu_pt0: f64 = ffi.floor_f64(pt_su)
                        let fv_pt0: f64 = ffi.floor_f64(pt_sv)
                        let u_pt0: f64 = pt_su - fu_pt0
                        let v_pt0: f64 = pt_sv - fv_pt0
                        let u_pt: f64 = clamp_nan(u_pt0, 0.0, 1.0)
                        let v_pt: f64 = clamp_nan(v_pt0, 0.0, 1.0)
                        let pt_rgb: rec.Vec3f = ptex.ptex_eval_rgb(d, fid, u_pt, v_pt, 0.0, 0.0, 0.0, 0.0)
                        return pt_rgb
                    }
                } else {
                    match kind {
                        2 => {
                            let bl_uv: rec.Vec2f = eval_scaled_uv(tp, uv)
                            let bl_su: f64 = bl_uv.x
                            let bl_sv: f64 = bl_uv.y
                            let bfu: f64 = ffi.floor_f64(bl_su)
                            let bfv: f64 = ffi.floor_f64(bl_sv)
                            let fu0: f64 = bl_su - bfu
                            let fv0: f64 = bl_sv - bfv
                            let fu: f64 = clamp_nan(fu0, 0.0, 1.0)
                            let fv: f64 = clamp_nan(fv0, 0.0, 1.0)
                            let bl_c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                            let bl_c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                            let bl_c2: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V10)
                            let bl_c3: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V11)
                            let bl0: rec.Vec3f = v3_lerp_t(fu, bl_c0, bl_c2)
                            let bl1: rec.Vec3f = v3_lerp_t(fu, bl_c1, bl_c3)
                            let blr: rec.Vec3f = v3_lerp_t(fv, bl0, bl1)
                            return blr
                        }
                        3 => {
                            let cw: f64 = checker_weight(tp, d, p, uv, footprint)
                            var ca: rec.Vec3f = rec.zero_vec3f()
                            if cw == 1.0 {
                                ca = rec.zero_vec3f()
                            } else {
                                let ck_ta: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_A)
                                let ck_c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                                let cr0: rec.Vec3f = eval_child_rgb(texs, ck_ta, ck_c0, p, n, uv, footprint, face_idx, tid)
                                if cw == 0.0 {
                                    return cr0
                                }
                                ca = cr0
                            }
                            let ck_tb: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_B)
                            let ck_c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                            let cr1: rec.Vec3f = eval_child_rgb(texs, ck_tb, ck_c1, p, n, uv, footprint, face_idx, tid)
                            let cc: rec.Vec3f = v3_lerp_t(cw, ca, cr1)
                            return cc
                        }
                        4 => {
                            let sc_ta: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_A)
                            let sc_tb: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_B)
                            let sc_c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                            let sc_c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                            let sa: rec.Vec3f = eval_child_rgb(texs, sc_ta, sc_c0, p, n, uv, footprint, face_idx, tid)
                            let sb: rec.Vec3f = eval_child_rgb(texs, sc_tb, sc_c1, p, n, uv, footprint, face_idx, tid)
                            let sr: rec.Vec3f = v3_mul(sa, sb)
                            return sr
                        }
                        5 => {
                            let mx_ta: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_A)
                            let mx_tb: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_B)
                            let mx_tc: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_C)
                            let mx_c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                            let mx_c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                            let mx_f0: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P0)
                            let ma: rec.Vec3f = eval_child_rgb(texs, mx_ta, mx_c0, p, n, uv, footprint, face_idx, tid)
                            let mb: rec.Vec3f = eval_child_rgb(texs, mx_tb, mx_c1, p, n, uv, footprint, face_idx, tid)
                            let amt0: f64 = eval_child_float(texs, mx_tc, mx_f0, p, n, uv, footprint, face_idx, tid)
                            let amt: f64 = clamp_nan(amt0, 0.0, 1.0)
                            let mr: rec.Vec3f = v3_lerp_t(amt, ma, mb)
                            return mr
                        }
                        6 => {
                            let mapped_do_fbm: rec.Vec3f = map_texture_point(d, p)
                            let fb_i3: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM)
                            let fb_f0: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P0)
                            let fv_r: f64 = proc_fractal(d, footprint, 1.0, mapped_do_fbm, fb_i3, fb_f0, false)
                            let fr_v: rec.Vec3f = linalg_shims.vec3_make(fv_r, fv_r, fv_r)
                            return fr_v
                        }
                        7 => {
                            let mapped_do_wrinkled: rec.Vec3f = map_texture_point(d, p)
                            let wr_i3: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM)
                            let wr_f0: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P0)
                            let wv_r: f64 = proc_fractal(d, footprint, 1.0, mapped_do_wrinkled, wr_i3, wr_f0, true)
                            let wr_v: rec.Vec3f = linalg_shims.vec3_make(wv_r, wv_r, wv_r)
                            return wr_v
                        }
                        8 => {
                            let mapped_do_windy: rec.Vec3f = map_texture_point(d, p)
                            let ps_w: rec.Vec3f = linalg_shims.vec3_scale(mapped_do_windy, 0.1)
                            let wstr0: f64 = proc_fractal(d, footprint, 0.1, ps_w, 3, 0.5, false)
                            let wstr: f64 = ffi.fabs_f64(wstr0)
                            let wh: f64 = proc_fractal(d, footprint, 1.0, mapped_do_windy, 6, 0.5, false)
                            let wv: f64 = wstr * wh
                            let w_res: rec.Vec3f = linalg_shims.vec3_make(wv, wv, wv)
                            return w_res
                        }
                        9 => {
                            let mapped_do_marble: rec.Vec3f = map_texture_point(d, p)
                            let mb_i3: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM)
                            let mb_f0: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P0)
                            let mb_f1: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P1)
                            let mb_f2: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P2)
                            let pm: rec.Vec3f = linalg_shims.vec3_scale(mapped_do_marble, mb_f1)
                            let fm: f64 = proc_fractal(d, footprint, mb_f1, pm, mb_i3, mb_f0, false)
                            let sm: f64 = ffi.lml_sin(pm.y + (mb_f2 * fm))
                            let ts: f64 = clamp_nan((0.5 * (1.0 + sm)) * 8.0, 0.0, 8.0)
                            let tf0: f64 = ffi.floor_f64(ts)
                            let tf: f64 = clamp_nan(tf0, 0.0, 7.0)
                            let ti: i32 = tf as i32
                            let frac: f64 = clamp_nan(ts - ti as f64, 0.0, 1.0)
                            let ti_n: i32 = ti + 1
                            let o0: i32 = ti * 3
                            let o1: i32 = ti_n * 3
                            let a0p: usize = data.marble_c() + o0 as u32 as i64 as usize * 8
                            let b0p: usize = data.marble_c() + o1 as u32 as i64 as usize * 8
                            let ar: f64 = mem.load_f64(a0p)
                            let ag: f64 = mem.load_f64(a0p + 8)
                            let ab: f64 = mem.load_f64(a0p + 16)
                            let br_v: f64 = mem.load_f64(b0p)
                            let bg: f64 = mem.load_f64(b0p + 8)
                            let bb: f64 = mem.load_f64(b0p + 16)
                            let mr_r: f64 = float_bits.lerp(frac, ar, br_v)
                            let mg_r: f64 = float_bits.lerp(frac, ag, bg)
                            let mb_r: f64 = float_bits.lerp(frac, ab, bb)
                            let m_res: rec.Vec3f = linalg_shims.vec3_make(mr_r, mg_r, mb_r)
                            return m_res
                        }
                        10 => {
                            let dt_uv: rec.Vec2f = eval_scaled_uv(tp, uv)
                            let dt_su: f64 = dt_uv.x
                            let dt_sv: f64 = dt_uv.y
                            let duf: f64 = ffi.floor_f64(dt_su)
                            let dvf: f64 = ffi.floor_f64(dt_sv)
                            let cell_u: f64 = duf + 0.5
                            let cell_v: f64 = dvf + 0.5
                            let n_has: f64 = linalg_shims.perlin_noise3(cell_u, cell_v, 0.5)
                            if n_has > 0.0 {
                                let dx_d: f64 = dt_su - cell_u
                                let dy_d: f64 = dt_sv - cell_v
                                let dx2: f64 = dx_d * dx_d
                                if (dx2 + (dy_d * dy_d)) < 0.125 {
                                    let di_ta: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_A)
                                    let di_c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                                    let di_r: rec.Vec3f = eval_child_rgb(texs, di_ta, di_c0, p, n, uv, footprint, face_idx, tid)
                                    return di_r
                                }
                            }
                            let do_tb: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_B)
                            let do_c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                            let do_r: rec.Vec3f = eval_child_rgb(texs, do_tb, do_c1, p, n, uv, footprint, face_idx, tid)
                            return do_r
                        }
                        11 => {
                            let dm_ta: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_A)
                            let dm_tb: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_B)
                            let dm_c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                            let dm_c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                            let dm_c2: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V10)
                            let d_dot: f64 = linalg_shims.vec3_dot(n, dm_c2)
                            let d_abs: f64 = ffi.fabs_f64(d_dot)
                            let d_cl: f64 = clamp_nan(d_abs, 0.0, 1.0)
                            let da_r: rec.Vec3f = eval_child_rgb(texs, dm_ta, dm_c0, p, n, uv, footprint, face_idx, tid)
                            let db_r: rec.Vec3f = eval_child_rgb(texs, dm_tb, dm_c1, p, n, uv, footprint, face_idx, tid)
                            let dm_r: rec.Vec3f = v3_lerp_t(d_cl, db_r, da_r)
                            return dm_r
                        }
                        _ => {
                        }
                    }
                }
            }
        }
    }
    let cval: rec.Vec3f = codec.read_vec3f(tp + layout.PBRT_TEXTURE_VALUE)
    return cval
}

pub fn proc_tex_eval_rgb_diff(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32) -> rec.Vec3f {
    let r: rec.Vec3f = proc_tex_eval_rec(texs, tid, p, n, uv, footprint, face_idx)
    return r
}

fn proc_tex_eval_rgb_face(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, face_idx: i32) -> rec.Vec3f {
    let r: rec.Vec3f = proc_tex_eval_rec(texs, tid, p, n, uv, rec.zero_texture_diffs(), face_idx)
    return r
}

pub fn proc_tex_eval_rgb(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f) -> rec.Vec3f {
    let r: rec.Vec3f = proc_tex_eval_rec(texs, tid, p, n, uv, rec.zero_texture_diffs(), -1)
    return r
}

// Scalar textures follow the same parent-ID rule as spectrum textures.
pub fn eval_child_float(texs: usize, tid: i32, fallback: f64, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32, parent: i32) -> f64 {
    let bad0: bool = texs == 0
    let bad1: bool = tid < 0
    let bad2: bool = tid >= parent
    if (bad0 || bad1) || bad2 {
        return fallback
    }
    let r: f64 = proc_tex_eval_float_rec(texs, tid, p, n, uv, footprint, face_idx)
    return r
}

fn proc_tex_eval_float_rec(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32) -> f64 {
    let null_t: bool = texs == 0
    if null_t || (tid < 0) {
        return 0.0
    }
    let tp: usize = texs + tid as u32 as i64 as usize * layout.PBRT_TEXTURE_SIZE
    let vp: usize = tp + layout.PBRT_TEXTURE_VALUE
    let mmp: usize = tp + layout.PBRT_TEXTURE_MIP_MAP
    let exp: usize = tp + layout.PBRT_TEXTURE_EXTRA
    let kind: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
    if kind != 0 {
        if kind == 1 {
            let mm: usize = mem.load_usize(mmp)
            if mm != 0 {
                let coords: rec.ImageCoordinates = image_coordinates(tp, p, uv, footprint)
                let im_f: f64 = image.mipmap_lookup_scalar(mm, coords.u, coords.v, coords.dudx, coords.dvdx, coords.dudy, coords.dvdy)
                return im_f
            }
        } else {
            if kind == 12 {
                let d_pt: usize = mem.load_usize(exp)
                if d_pt != 0 {
                    let nf_pt: i32 = ptex.ptex_num_faces(d_pt)
                    if nf_pt > 0 {
                        var fid1: i32 = 0
                        if face_idx >= 0 {
                            fid1 = face_idx
                        } else {
                            let pzf: f64 = ffi.floor_f64(p.z)
                            let fid_pz: i32 = safe_fptosi_nonneg(pzf)
                            fid1 = fid_pz
                        }
                        let fid_oob_exp: bool = fid1 as u32 >= nf_pt as u32
                        var fid: i32 = 0
                        if fid_oob_exp {
                            let fid_m: i32 = (fid1 as u32 % nf_pt as u32) as i32
                            fid = fid_m
                        } else {
                            fid = fid1
                        }
                        let pt_uv: rec.Vec2f = eval_scaled_uv(tp, uv)
                        let pt_su: f64 = pt_uv.x
                        let pt_sv: f64 = pt_uv.y
                        let fu_pt0: f64 = ffi.floor_f64(pt_su)
                        let fv_pt0: f64 = ffi.floor_f64(pt_sv)
                        let u_pt0: f64 = pt_su - fu_pt0
                        let v_pt0: f64 = pt_sv - fv_pt0
                        let u_pt: f64 = clamp_nan(u_pt0, 0.0, 1.0)
                        let v_pt: f64 = clamp_nan(v_pt0, 0.0, 1.0)
                        let pt_f: f64 = ptex.ptex_eval_scalar(d_pt, fid, u_pt, v_pt, 0.0, 0.0, 0.0, 0.0)
                        return pt_f
                    }
                }
            } else {
                let is_sc: bool = kind == 4
                if !(is_sc || (kind == 5)) {
                    let rgb: rec.Vec3f = proc_tex_eval_rec(texs, tid, p, n, uv, footprint, face_idx)
                    let oavg: f64 = v3_avg(rgb)
                    return oavg
                }
                let d: usize = mem.load_usize(exp)
                if d != 0 {
                    let ta: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_A)
                    let tb: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_B)
                    let c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                    let c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                    let t0: f64 = eval_child_float(texs, ta, c0.x, p, n, uv, footprint, face_idx, tid)
                    let t1: f64 = eval_child_float(texs, tb, c1.x, p, n, uv, footprint, face_idx, tid)
                    if is_sc {
                        return t0 * t1
                    }
                    let tc: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_C)
                    let p0: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P0)
                    let amt0: f64 = eval_child_float(texs, tc, p0, p, n, uv, footprint, face_idx, tid)
                    let amt: f64 = clamp_nan(amt0, 0.0, 1.0)
                    let mr: f64 = float_bits.lerp(amt, t0, t1)
                    return mr
                }
            }
        }
    }
    let cval: rec.Vec3f = codec.read_vec3f(vp)
    let cavg: f64 = v3_avg(cval)
    return cavg
}

pub fn proc_tex_eval_float_diff(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32) -> f64 {
    let r: f64 = proc_tex_eval_float_rec(texs, tid, p, n, uv, footprint, face_idx)
    return r
}

fn proc_tex_eval_float_face(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, face_idx: i32) -> f64 {
    let r: f64 = proc_tex_eval_float_rec(texs, tid, p, n, uv, rec.zero_texture_diffs(), face_idx)
    return r
}
