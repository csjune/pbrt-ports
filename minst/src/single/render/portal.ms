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
    let w: rec.Vec3f = linalg_shims.frame_to_local(fr, d)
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
    let lx: f64 = 1.0 - fx
    let ly: f64 = 1.0 - fy
    return ((((lx * ly) * a) + ((lx * fy) * c)) + ((fx * ly) * b)) + ((fx * fy) * d)
}

// The CDF and search bounds use normalized renderer coordinates. Interpolate
// and difference the prefix sums in double before converting the integral.
fn mass(sat: usize, n: i64, b: rec.F32x4) -> f32 {
    let nf: f64 = n as u64 as f64
    let x0: f64 = b.x as f64 * nf
    let y0: f64 = b.y as f64 * nf
    let x1: f64 = b.z as f64 * nf
    let y1: f64 = b.w as f64 * nf
    let a: f64 = prefix(sat, n, x0, y0)
    let c: f64 = prefix(sat, n, x0, y1)
    let d: f64 = prefix(sat, n, x1, y1)
    let e: f64 = prefix(sat, n, x1, y0)
    let value: f64 = ((d - c) + (a - e)) / (nf * nf)
    return ffi.maxnum_f64(value, 0.0) as f32
}

// Bisect the marginal or conditional CDF until both endpoints belong to
// one texel. Keep the CDFs at the endpoints to invert the last segment.
fn invert(sat: usize, n: i64, bounds: rec.F32x4, total: f32, u: f32, axis_2: i32) -> f32 {
    let end: i32 = axis_2 + 2
    let nf: f32 = n as u64 as f32
    var lo: f32 = vec.at_f32x4(bounds, axis_2)
    var hi: f32 = vec.at_f32x4(bounds, end)
    var plo: f32 = 0.0 as f32
    var phi: f32 = 1.0 as f32
    var i: i32 = 0
    loop {
        let cells: f32 = ffi.ceil_f32(nf * hi) - ffi.floor_f32(nf * lo)
        if !(i < 64 && (cells > 1.0 as f32)) {
            break
        }
        let mid: f32 = 0.5 as f32 * (lo + hi)
        let region: rec.F32x4 = vec.replace_f32x4(bounds, mid, end)
        let pm: f32 = mass(sat, n, region) / total
        if pm > u {
            hi = mid
            phi = pm
        } else {
            lo = mid
            plo = pm
        }
        i = i + 1
    }
    let den: f32 = phi - plo
    let t: f32 = if den > 0.0 as f32 { (u - plo) / den } else { 0.5 as f32 }
    let point: f32 = ((1.0 as f32 - t) * lo) + (t * hi)
    return ffi.minnum_f32(ffi.maxnum_f32(point, lo), hi)
}

fn window(fr: rec.Frame, points: usize, p: rec.Vec3f, full: bool) -> rec.F32x4 {
    if full {
        return rec.F32x4 { x: 0.0, y: 0.0, z: 1.0, w: 1.0 }
    }
    let a: rec.Vec3f = codec.read_vec3f(points)
    let c: rec.Vec3f = codec.read_vec3f(points + 2 as usize * layout.VEC3F_SIZE)
    let pa: rec.Vec3f = linalg_shims.vec3_sub(a, p)
    let pc: rec.Vec3f = linalg_shims.vec3_sub(c, p)
    let qa: rec.PortalMap = project(fr, linalg_shims.vec3_normalize(pa))
    let qc: rec.PortalMap = project(fr, linalg_shims.vec3_normalize(pc))
    let front0: bool = qa.jacobian > 0.0 as f32
    let front: bool = front0 && (qc.jacobian > 0.0 as f32)
    let b0: rec.F32x4 = rec.F32x4 { x: qa.uv.x, y: 0.0, z: 0.0, w: 0.0 }
    let b1: rec.F32x4 = vec.with_f32x4_1(b0, qa.uv.y)
    let b2: rec.F32x4 = vec.with_f32x4_2(b1, qc.uv.x)
    let b3: rec.F32x4 = vec.with_f32x4_3(b2, qc.uv.y)
    let out: rec.F32x4 = if front { b3 } else { rec.zero_f32x4() }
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
    let nf: f32 = n as u64 as f32
    let fr: rec.Frame = rec_value.frame
    let tex: usize = rec_value.rgb
    let sat: usize = rec_value.summed_area_table
    let box: rec.F32x4 = window(fr, points, p, full)
    let total: f32 = mass(sat, n, box)
    if !(total > 0.0 as f32) {
        return rec.zero_portal_sample()
    }
    var dir: rec.Vec3f = rec.zero_vec3f()
    var j: f32 = 0.0 as f32
    var x: f32 = 0.0 as f32
    var y: f32 = 0.0 as f32
    if sample {
        let sx: f32 = invert(sat, n, box, total, u.x, 0)
        let scaled: f32 = sx * nf
        var lo: f32 = ffi.floor_f32(scaled) / nf
        var hi: f32 = ffi.ceil_f32(scaled) / nf
        if lo == hi {
            let step: f32 = 1.0 as f32 / nf
            if hi < 1.0 as f32 {
                hi = ffi.minnum_f32(1.0 as f32, hi + step)
            } else {
                lo = ffi.maxnum_f32(0.0 as f32, lo - step)
            }
        }
        let b0: rec.F32x4 = vec.with_f32x4_0(box, lo)
        let bc: rec.F32x4 = vec.with_f32x4_2(b0, hi)
        let cm: f32 = mass(sat, n, bc)
        if !(cm > 0.0 as f32) {
            return rec.zero_portal_sample()
        }
        let sy: f32 = invert(sat, n, bc, cm, u.y, 1)
        let d: rec.PortalDir = direction(fr, sx, sy)
        dir = d.wi
        j = d.jacobian
        x = sx
        y = sy
    } else {
        // PDF_Li takes the supplied direction, while PDF_Le takes a ray.
        let wi: rec.Vec3f = if full { linalg_shims.vec3_normalize(w) } else { w }
        let e: rec.PortalMap = project(fr, wi)
        dir = w
        j = e.jacobian
        x = e.uv.x
        y = e.uv.y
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
    let ix: i32 = (x * nf) as u32 as i32
    let iy: i32 = (y * nf) as u32 as i32
    let end: i32 = size - 1
    let tx: i32 = ffi.smin_i32(ix, end)
    let ty: i32 = ffi.smin_i32(iy, end)
    let ptex: usize = tex + ((ty as u32 as i64 * n) + tx as u32 as i64) as usize * 16
    let rgbw: rec.F32x4 = codec.read_f32x4(ptex)
    let pdf: f32 = (rgbw.w / total) / j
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
