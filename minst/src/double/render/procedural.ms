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

// Only the parser's image wrapper sets bit 1. Bit 0 requests inversion.
pub fn image_scale(d: usize) -> bool {
    return (mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM) & 2) != 0
}

pub fn scale_inverts(d: usize) -> bool {
    return (mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM) & 1) != 0
}

fn invert_channel(value: f64) -> f64 {
    return ffi.maxnum_f64(0.0, 1.0 - value)
}

pub fn finish_scale(value: rec.Vec3f, invert: bool) -> rec.Vec3f {
    if !invert { return value }
    return rec.Vec3f { x: invert_channel(value.x), y: invert_channel(value.y), z: invert_channel(value.z) }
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

// Keep the image-origin reflection outside the shared mapping. Procedural
// textures consume the unwrapped coordinates and the same screen derivatives.
pub fn image_coordinates(tp: usize, p: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs) -> rec.ImageCoordinates {
    let mapping: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_EXTRA)
    let c = mapped_coordinates(tp, mapping, p, uv, footprint)
    return vec.with_image_coordinates_1(c, 1.0 as f64 - c.v)
}

pub fn proc_coordinates(tp: usize, d: usize, p: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs) -> rec.ImageCoordinates {
    let m = d + layout.PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER
    let kind = mem.load_i32(m + layout.IMAGE_MAPPING_KIND)
    let mapping: usize = if kind == 0 { 0 } else { m }
    return mapped_coordinates(tp, mapping, p, uv, footprint)
}

fn mapped_coordinates(tp: usize, mapping: usize, p: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs) -> rec.ImageCoordinates {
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
            // On the axis only the cylinder's height has a defined derivative.
            let az: rec.Vec3f = if off_axis { linalg_shims.vec3_make(gx, x / den, 0.0) } else { rec.zero_vec3f() }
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
                a = su
                b = sv
                // Match the coordinate order (theta / pi, phi / (2 pi)).
                if off_axis {
                    let dir = linalg_shims.vec3_make(xz / r, yz / r, -r)
                    ds = linalg_shims.vec3_scale(dir, scale)
                }
                dt = az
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
    return rec.ImageCoordinates { u: s, v: t0, dudx: dsdx, dvdx: dtdx, dudy: dsdy, dvdy: dtdy }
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
        let freq1: f64 = freq * (1.99 as f32 as f64)
        let i1: i32 = i + 1
        i = i1
        sum = sum1
        amp = amp1
        freq = freq1
    }
    let num: f64 = (n - nint as f64) - (0.3 as f32 as f64)
    let t: f64 = clamp_nan(num / ((0.7 as f32 as f64) - (0.3 as f32 as f64)), 0.0, 1.0)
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
        let acc1: f64 = acc + (o * (0.2 as f32 as f64))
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

pub fn bilerp_weights(c: rec.ImageCoordinates) -> rec.F64x4 {
    let a = 1.0 as f64 - c.u
    let b = 1.0 as f64 - c.v
    return rec.F64x4 { x: a * b, y: c.u * b, z: a * c.v, w: c.u * c.v }
}

pub fn direction_weight(d: usize, fallback: rec.Vec3f, footprint: rec.TextureDiffs) -> f64 {
    let ng = footprint.geometric_normal
    let n = if ng.x == 0.0 && ng.y == 0.0 && ng.z == 0.0 { fallback } else { ng }
    let dir = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V10)
    return linalg_shims.abs_dot_normal(dir, n)
}

// v4 forms its noise arguments from integer cells and binary32 offsets.
pub fn inside_dot(c: rec.ImageCoordinates) -> bool {
    let u = ffi.floor_f64(c.u + 0.5 as f64)
    let v = ffi.floor_f64(c.v + 0.5 as f64)
    let x = u as f32
    let y = v as f32
    let present = linalg_shims.perlin_noise3((x + 0.5 as f32) as f64, (y + 0.5 as f32) as f64, 0.5 as f64)
    if !(present > 0.0 as f64) {
        return false
    }
    let radius = (0.35 as f32 as f64)
    let shift = 0.5 as f64 - radius
    let dx = linalg_shims.perlin_noise3((x + 1.5 as f32) as f64, (y + 2.8 as f32) as f64, 0.5 as f64)
    let dy = linalg_shims.perlin_noise3((x + 4.5 as f32) as f64, (y + 9.8 as f32) as f64, 0.5 as f64)
    let du = c.u - (u + shift * dx)
    let dv = c.v - (v + shift * dy)
    return du * du + dv * dv < radius * radius
}

fn marble_control(i: i32) -> rec.Vec3f {
    match i {
        3 => { return linalg_shims.vec3_make((0.5 as f32 as f64), (0.5 as f32 as f64), (0.5 as f32 as f64)) }
        4 => { return linalg_shims.vec3_make((0.6 as f32 as f64), (0.59 as f32 as f64), (0.58 as f32 as f64)) }
        7 => { return linalg_shims.vec3_make((0.2 as f32 as f64), (0.2 as f32 as f64), (0.33 as f32 as f64)) }
        _ => { return linalg_shims.vec3_make((0.58 as f32 as f64), (0.58 as f32 as f64), (0.6 as f32 as f64)) }
    }
}

// Evaluate one of six overlapping cubic Bezier segments by de Casteljau.
fn marble_color(sm: f64) -> rec.Vec3f {
    let t = (0.5 as f64 + 0.5 as f64 * sm) * 6.0 as f64
    let i = clamp_nan(ffi.floor_f64(t), 0.0 as f64, 5.0 as f64) as i32
    let f = t - i as f64
    let a = marble_control(i)
    let b = marble_control(i + 1)
    let c = marble_control(i + 2)
    let e = marble_control(i + 3)
    let ab = v3_lerp_t(f, a, b)
    let bc = v3_lerp_t(f, b, c)
    let ce = v3_lerp_t(f, c, e)
    let abc = v3_lerp_t(f, ab, bc)
    let bce = v3_lerp_t(f, bc, ce)
    return linalg_shims.vec3_scale(v3_lerp_t(f, abc, bce), 1.5 as f64)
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
    let coord = proc_coordinates(tp, d, p, uv, footprint)
    let fs = checker_axis(coord.u, coord.dudx, coord.dudy)
    let ft = checker_axis(coord.v, coord.dvdx, coord.dvdy)
    return 0.5 - ((fs * ft) * 0.5)
}

pub fn proc_tex_eval_rec(texs: usize, tid: i32, p: rec.Vec3f, n: rec.Vec3f, uv: rec.Vec2f, footprint: rec.TextureDiffs, face_idx: i32) -> rec.Vec3f {
    let null_t: bool = texs == 0
    if null_t || (tid < 0) {
        return rec.zero_vec3f()
    }
    let tp: usize = texs + tid as u32 as i64 as usize * layout.PBRT_TEXTURE_SIZE
    let kind: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
    if kind != 0 && kind != 13 {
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
                            let coord = proc_coordinates(tp, d, p, uv, footprint)
                            let w = bilerp_weights(coord)
                            let bl_c0: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                            let bl_c1: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C1)
                            let bl_c2: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V10)
                            let bl_c3: rec.Vec3f = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_V11)
                            let a = linalg_shims.vec3_scale(bl_c0, w.x)
                            let b = linalg_shims.vec3_scale(bl_c2, w.y)
                            let c = linalg_shims.vec3_scale(bl_c1, w.z)
                            let e = linalg_shims.vec3_scale(bl_c3, w.w)
                            let ab = linalg_shims.vec3_add(a, b)
                            let blr = linalg_shims.vec3_add(linalg_shims.vec3_add(ab, c), e)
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
                            return finish_scale(v3_mul(sa, sb), scale_inverts(d))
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
                            let amt: f64 = eval_child_float(texs, mx_tc, mx_f0, p, n, uv, footprint, face_idx, tid)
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
                            let ps_w: rec.Vec3f = linalg_shims.vec3_scale(mapped_do_windy, (0.1 as f32 as f64))
                            let wstr0: f64 = proc_fractal(d, footprint, (0.1 as f32 as f64), ps_w, 3, 0.5, false)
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
                            let m_res = marble_color(sm)
                            return m_res
                        }
                        10 => {
                            let st = proc_coordinates(tp, d, p, uv, footprint)
                            if inside_dot(st) {
                                let di_ta = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_A)
                                let di_c0 = codec.read_vec3f(d + layout.PBRT_PROC_TEX_DATA_C0)
                                return eval_child_rgb(texs, di_ta, di_c0, p, n, uv, footprint, face_idx, tid)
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
                            let d_cl = direction_weight(d, n, footprint)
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
    if kind != 0 && kind != 13 {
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
                        let scaled = t0 * t1
                        return if scale_inverts(d) { invert_channel(scaled) } else { scaled }
                    }
                    let tc: i32 = mem.load_i32(d + layout.PBRT_PROC_TEX_DATA_TEX_C)
                    let p0: f64 = mem.load_f64(d + layout.PBRT_PROC_TEX_DATA_P0)
                    let amt: f64 = eval_child_float(texs, tc, p0, p, n, uv, footprint, face_idx, tid)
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
