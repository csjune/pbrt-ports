use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use std.native as mem

fn jacobian(w: rec.Vec3f) -> f32 {
    let x: f32 = w.x
    let y: f32 = w.y
    let xx: f32 = x * x
    let yy: f32 = y * y
    let a: f32 = 1.0 as f32 - xx
    let b: f32 = 1.0 as f32 - yy
    return ((a * (3.1415927 as f32 * 3.1415927 as f32)) * b) / w.z
}

fn angle(u: f32) -> f32 {
    let t: f32 = ffi.lml_tanf((u * 3.1415927 as f32) - 1.5707964 as f32)
    return t
}

pub fn direction(fr: rec.Frame, u: f32, v: f32) -> rec.PortalDir {
    let x: f32 = angle(u)
    let y: f32 = angle(v)
    let xx: f32 = x * x
    let yy: f32 = y * y
    let length: f32 = ffi.sqrt_f32((xx + yy) + 1.0 as f32)
    let ax: f32 = ffi.fabs_f32(x)
    let ay: f32 = ffi.fabs_f32(y)
    let dominant: f32 = ffi.maxnum_f32(ax, ay)
    var len_value: f32 = 0.0
    if length <= dominant {
        let accurate: f32 = float_bits.sum_of_products(x, x, yy, 1.0 as f32)
        let refined: f32 = ffi.sqrt_f32(accurate + 1.0 as f32)
        len_value = refined
    } else {
        len_value = length
    }
    let nx: f32 = x / len_value
    let ny: f32 = y / len_value
    let nz: f32 = 1.0 as f32 / len_value
    let a: rec.Vec3f = rec.Vec3f { x: nx, y: 0.0, z: 0.0 }
    let b: rec.Vec3f = vec.with_vec3f_1(a, ny)
    let w: rec.Vec3f = vec.with_vec3f_2(b, nz)
    let j: f32 = jacobian(w)
    let r: rec.Vec3f = linalg_shims.frame_from_local(fr, w)
    let d0: rec.PortalDir = rec.PortalDir { wi: r, jacobian: 0.0 }
    let d: rec.PortalDir = vec.with_portal_dir_1(d0, j)
    return d
}

fn axis(x: f32, z: f32) -> f32 {
    let a: f32 = ffi.lml_atan2f(x, z)
    let lo: f32 = ffi.maxnum_f32((a + 1.5707964 as f32) / 3.1415927 as f32, 0.0 as f32)
    let u: f32 = ffi.minnum_f32(lo, 1.0 as f32)
    return u
}

fn project(fr: rec.Frame, d: rec.Vec3f) -> rec.PortalMap {
    let wn: rec.Vec3f = linalg_shims.vec3_normalize(d)
    let w: rec.Vec3f = linalg_shims.frame_to_local(fr, wn)
    let z: f32 = w.z
    if !(z > 0.0 as f32) {
        return rec.zero_portal_map()
    }
    let u: f32 = axis(w.x, z)
    let v: f32 = axis(w.y, z)
    let j: f32 = jacobian(w)
    let a: rec.PortalMap = vec.with_portal_map_0_0(rec.zero_portal_map(), u)
    let b: rec.PortalMap = vec.with_portal_map_0_1(a, v)
    let c: rec.PortalMap = vec.with_portal_map_1(b, j)
    return c
}

// The window may cover a fraction of a texel. Interpolate on the padded
// prefix grid in double so a thin sliver near the far edge is not lost.
fn prefix(sat: usize, n: i64, x: f64, y: f64) -> f64 {
    let ix: i64 = x as u64 as i64
    let iy: i64 = y as u64 as i64
    let next_x: bool = ix as u64 < n as u64
    let next_y: bool = iy as u64 < n as u64
    let dx: i64 = next_x as i64
    let stride: i64 = n + 1
    let dy: i64 = if next_y { stride } else { 0 }
    let p: usize = sat + ((iy * stride) + ix) as usize * 8
    let r: usize = p + dy as usize * 8
    let a: f64 = mem.load_f64(p)
    let b: f64 = mem.load_f64(p + dx as usize * 8)
    let c: f64 = mem.load_f64(r)
    let d: f64 = mem.load_f64(r + dx as usize * 8)
    let xf: f64 = ix as u64 as f64
    let yf: f64 = iy as u64 as f64
    let fx: f64 = x - xf
    let fy: f64 = y - yf
    let ab: f64 = b - a
    let cd: f64 = d - c
    let t: f64 = fx * ab
    let u: f64 = fx * cd
    let lo: f64 = a + t
    return lo + (fy * ((c + u) - lo))
}

// Bounds are in grid units, in the order x0,y0,x1,y1.
fn mass(sat: usize, n: i64, b: rec.F64x4) -> f64 {
    let x0: f64 = b.x
    let y0: f64 = b.y
    let x1: f64 = b.z
    let y1: f64 = b.w
    let a: f64 = prefix(sat, n, x0, y0)
    let c: f64 = prefix(sat, n, x0, y1)
    let d: f64 = prefix(sat, n, x1, y1)
    let e: f64 = prefix(sat, n, x1, y0)
    let hi: f64 = d - c
    return hi - (e - a)
}

// Invert the clipped marginal (axis=0) or conditional (axis=1) CDF.
// Bisect at integer texel edges, then invert the final linear segment.
// Residual mass is carried with the bracket; zero-mass cells are skipped.
fn invert(sat: usize, n: i64, bounds: rec.F64x4, total: f64, u: f32, axis_2: i32) -> f64 {
    let end: i32 = axis_2 + 2
    let low: f64 = vec.at_f64x4(bounds, axis_2 as i32)
    let high: f64 = vec.at_f64x4(bounds, end as i32)
    if n == 1 {
        let lo: f32 = low as f32
        let hi: f32 = high as f32
        let left_term: f32 = (1.0 as f32 - u) * lo
        let clo: f32 = ffi.maxnum_f32(left_term + (u * hi), lo)
        let clamped: f32 = ffi.minnum_f32(clo, hi)
        let coord: f64 = clamped as f64
        if !(coord >= 1.0) {
            return coord
        }
    }
    let target: f64 = u as f64 * total
    var a: f64 = low
    var b: f64 = high
    var ma: f64 = 0.0
    var mb: f64 = total
    loop {
        let ia: i64 = a as u64 as i64
        let mid: i64 = (((ia + b as u64 as i64) + 1) as u64 >> 1 as u64) as i64
        let midf: f64 = mid as u64 as f64
        let above: bool = midf > a
        if !(above && (midf < b)) {
            break
        }
        let region: rec.F64x4 = vec.replace_f64x4(bounds, midf, end as i32)
        let m: f64 = mass(sat, n, region)
        let left: bool = m > target
        let a1: f64 = if left { a } else { midf }
        let b1: f64 = if left { midf } else { b }
        let ma1: f64 = if left { ma } else { m }
        let mb1: f64 = if left { m } else { mb }
        a = a1
        b = b1
        ma = ma1
        mb = mb1
    }
    let offset: f64 = target - ma
    let range: f64 = mb - ma
    let width: f64 = b - a
    return a + (width * (offset / range))
}

fn window(fr: rec.Frame, points: usize, p: rec.Vec3f, n: f64, full: bool) -> rec.F64x4 {
    if full {
        let r0: rec.F64x4 = vec.with_f64x4_2(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, n)
        let r: rec.F64x4 = vec.with_f64x4_3(r0, n)
        return r
    }
    let a: rec.Vec3f = codec.read_vec3f(points)
    let c: rec.Vec3f = codec.read_vec3f(points + 2 as usize * layout.VEC3F_SIZE)
    let pa: rec.Vec3f = linalg_shims.vec3_sub(a, p)
    let pc: rec.Vec3f = linalg_shims.vec3_sub(c, p)
    let qa: rec.PortalMap = project(fr, pa)
    let qc: rec.PortalMap = project(fr, pc)
    let front0: bool = qa.jacobian > 0.0 as f32
    let front: bool = front0 && (qc.jacobian > 0.0 as f32)
    let b0: rec.F32x4 = rec.F32x4 { x: qa.uv.x, y: 0.0, z: 0.0, w: 0.0 }
    let b1: rec.F32x4 = vec.with_f32x4_1(b0, qa.uv.y)
    let b2: rec.F32x4 = vec.with_f32x4_2(b1, qc.uv.x)
    let b3: rec.F32x4 = vec.with_f32x4_3(b2, qc.uv.y)
    let nd: rec.F64x4 = rec.F64x4 { x: n, y: 0.0, z: 0.0, w: 0.0 }
    let nv: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(nd, rec.zero_f64x4())
    let out: rec.F64x4 = if front { vec.fmul_f64x4(vec.fpext_f32x4_to_f64x4(b3), nv) } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
    return out
}

// SampleLe/PDF_Le use the full map; SampleLi/PDF_Li and ray Le are clipped.
// Only BDPT's InfiniteLightDensity evaluates a forward direction outside
// the reference window while still normalizing by the window integral.
pub fn portal_query(data_value: usize, points: usize, p: rec.Vec3f, u: rec.Vec2f, w: rec.Vec3f, sample: bool, full: bool, origin_pdf: bool) -> rec.PortalSample {
    if data_value == 0 {
        return rec.zero_portal_sample()
    }
    let rec_value: rec.Portal = codec.read_portal(data_value)
    let size: i32 = rec_value.resolution
    let n: i64 = size as u32 as i64
    let nf: f64 = n as u64 as f64
    let fr: rec.Frame = rec_value.frame
    let tex: usize = rec_value.rgb
    let sat: usize = rec_value.summed_area_table
    let box: rec.F64x4 = window(fr, points, p, nf, full)
    let total: f64 = mass(sat, n, box)
    if !(total > 0.0) {
        return rec.zero_portal_sample()
    }
    var dir: rec.Vec3f = rec.zero_vec3f()
    var j: f32 = 0.0
    var x: f64 = 0.0
    var y: f64 = 0.0
    if sample {
        let uy: f32 = u.y
        let sx: f64 = invert(sat, n, box, total, u.x, 0)
        let sxgood: bool = sx >= 0.0
        if !(sxgood && (sx < nf)) {
            return rec.zero_portal_sample()
        }
        let lo: f64 = sx as u64 as i64 as u64 as f64
        let hi: f64 = lo + 1.0
        let b0: rec.F64x4 = vec.with_f64x4_0(box, lo)
        let bc: rec.F64x4 = vec.with_f64x4_2(b0, hi)
        let cm: f64 = mass(sat, n, bc)
        if !(cm > 0.0) {
            return rec.zero_portal_sample()
        }
        let sy: f64 = invert(sat, n, bc, cm, uy, 1)
        let uc: f64 = sx / nf
        let vc: f64 = sy / nf
        let d: rec.PortalDir = direction(fr, uc as f32, vc as f32)
        let wi: rec.Vec3f = d.wi
        let js: f32 = d.jacobian
        dir = wi
        j = js
        x = sx
        y = sy
    } else {
        let e: rec.PortalMap = project(fr, w)
        let je: f32 = e.jacobian
        let px: f64 = e.uv.x as f64 * nf
        let py: f64 = e.uv.y as f64 * nf
        dir = w
        j = je
        x = px
        y = py
    }
    let a: bool = x >= box.x
    let b: bool = y >= box.y
    let c: bool = x <= box.z
    let f: bool = y <= box.w
    let ab: bool = a && b
    let inside: bool = ab && (c && f)
    let front: bool = j > 0.0 as f32
    if !((inside || origin_pdf) && front) {
        return rec.zero_portal_sample()
    }
    let ix: i32 = x as u32 as i32
    let iy: i32 = y as u32 as i32
    let end: i32 = size - 1
    let tx: i32 = ffi.smin_i32(ix, end)
    let ty: i32 = ffi.smin_i32(iy, end)
    let ptex: usize = tex + ((ty as u32 as i64 * n) + tx as u32 as i64) as usize * 16
    let rgbw: rec.F32x4 = codec.read_f32x4(ptex)
    let pdf: f32 = (rgbw.w / (total / (nf * nf)) as f32) / j
    let pdfok: f32 = if pdf < mem.f32_from_bits(0x7f800000) { pdf } else { 0.0 as f32 }
    let rc: f32 = ffi.maxnum_f32(rgbw.x, 0.0 as f32)
    let gc: f32 = ffi.maxnum_f32(rgbw.y, 0.0 as f32)
    let bc2: f32 = ffi.maxnum_f32(rgbw.z, 0.0 as f32)
    let q0: rec.PortalSample = rec.PortalSample { direction: dir, pdf: 0.0, radiance: rec.zero_vec3f() }
    let q1: rec.PortalSample = vec.with_portal_sample_1(q0, pdfok)
    let q2: rec.PortalSample = vec.with_portal_sample_2_0(q1, rc)
    let q3: rec.PortalSample = vec.with_portal_sample_2_1(q2, gc)
    let q4: rec.PortalSample = vec.with_portal_sample_2_2(q3, bc2)
    return q4
}
