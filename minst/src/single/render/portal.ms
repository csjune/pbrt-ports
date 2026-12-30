use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use std.native as mem

fn jacobian(w: rec.Vec3f) -> f32 {
    // (1-x*x)(1-y*y) = z*z + (x*y)^2 for unit directions. Keep the
    // grazing term even when x or y rounds to one.
    let pi: f32 = 3.14159265358979323846
    let xy = w.x * w.y
    return (pi * pi) * (w.z + (xy * xy) / w.z)
}

fn angle(u: f32) -> f32 {
    // Keep both edges on the correct side of the tangent poles.
    let pi: f32 = 3.14159265358979323846
    let half: f32 = 1.57079632679489661923
    let limit = ffi.lml_next_float_down(half)
    let a = ffi.maxnum_f32(u * pi - half, -limit)
    return ffi.lml_tanf(ffi.minnum_f32(a, limit))
}

pub fn direction(fr: rec.Frame, u: f32, v: f32) -> rec.PortalDir {
    let x: f32 = angle(u)
    let y: f32 = angle(v)
    let xx: f32 = x * x
    let yy: f32 = y * y
    let length: f32 = ffi.sqrt_f32((xx + yy) + 1.0 as f32)
    let nx: f32 = x / length
    let ny: f32 = y / length
    let nz: f32 = 1.0 as f32 / length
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

// Interpret an exact Float(k)/n as the grid boundary k. Neighboring values
// still cover their sub-texel slivers. Powers of two scale exactly.
fn grid_coordinate(p: f32, n: i64) -> f64 {
    let q = p as f64 * (n as u64 as f64)
    if (n & (n - 1)) != 0 {
        let k = (q + 0.5) as u64
        if p == (k as f32) / (n as u64 as f32) { return k as f64 }
    }
    return q
}

// Inclusive first and last cells and their fractional widths.
type PortalSpan {
    a: i64,
    b: i64,
    first: f64,
    last: f64,
}

fn boundary(i: i64, n: i64) -> f32 {
    return (i as u64 as f32) / (n as u64 as f32)
}

fn thin(lo: f32, hi: f32, n: i64, a: f64, b: f64) -> bool {
    if b - a > 2.0 { return false }
    // k is the first grid boundary at or above the clipped low end.
    var k = a as u64 as i64
    if lo > boundary(k, n) { k = k + 1 }
    return k >= n || hi < boundary(k + 1, n)
}

fn cells(lo: f32, hi: f32, n: i64, a: f64, b: f64) -> PortalSpan {
    let nf = n as u64 as f64
    var i = a as u64 as i64
    var j = b as u64 as i64
    if i >= n { i = n - 1 }
    if j >= n { j = n - 1 }
    if i > 0 && lo < boundary(i, n) {
        i = i - 1
    } else if i < n - 1 && lo >= boundary(i + 1, n) {
        i = i + 1
    }
    if j > 0 && hi <= boundary(j, n) {
        j = j - 1
    } else if j < n - 1 && hi > boundary(j + 1, n) {
        j = j + 1
    }
    let cut_left = lo > boundary(i, n)
    let cut_right = hi < boundary(j + 1, n)
    // Distinct endpoints can have identical grid coordinates. Subtract
    // before scaling and give completely covered cells exactly unit width.
    if i == j {
        let width = if cut_left || cut_right { (hi as f64 - lo as f64) * nf } else { 1.0 as f64 }
        return PortalSpan { a: i, b: j, first: width, last: 0.0 }
    }
    let first = if cut_left { (boundary(i + 1, n) as f64 - lo as f64) * nf } else { 1.0 as f64 }
    let last = if cut_right { (hi as f64 - boundary(j, n) as f64) * nf } else { 1.0 as f64 }
    return PortalSpan { a: i, b: j, first, last }
}

fn strip_prefix(sat: usize, n: i64, x0: i64, x1: i64, y: i64) -> f64 {
    let row = sat + (y * (n + 1)) as usize * 8
    return mem.load_f64(row + x1 as usize * 8) - mem.load_f64(row + x0 as usize * 8)
}

fn strip(sat: usize, n: i64, x0: i64, x1: i64, y: PortalSpan) -> f64 {
    let a = strip_prefix(sat, n, x0, x1, y.a)
    let b = strip_prefix(sat, n, x0, x1, y.a + 1)
    var sum = y.first * (b - a)
    if y.b > y.a {
        var c = b
        if y.b > y.a + 1 {
            c = strip_prefix(sat, n, x0, x1, y.b)
            sum = sum + (c - b)
        }
        let d = strip_prefix(sat, n, x0, x1, y.b + 1)
        sum = sum + y.last * (d - c)
    }
    return sum
}

// An interpolated prefix can lose a one-ULP overlap. When either axis
// contains no whole cell, take integer differences before weighting.
fn mass(sat: usize, n: i64, b: rec.F32x4) -> f32 {
    if n <= 0 || !(b.x < b.z && b.y < b.w) { return 0.0 }
    let nf = n as u64 as f64
    let x0 = grid_coordinate(b.x, n)
    let y0 = grid_coordinate(b.y, n)
    let x1 = grid_coordinate(b.z, n)
    let y1 = grid_coordinate(b.w, n)
    var sum: f64 = 0.0
    if thin(b.x, b.z, n, x0, x1) || thin(b.y, b.w, n, y0, y1) {
        let x = cells(b.x, b.z, n, x0, x1)
        let y = cells(b.y, b.w, n, y0, y1)
        sum = x.first * strip(sat, n, x.a, x.a + 1, y)
        if x.b > x.a + 1 { sum = sum + strip(sat, n, x.a + 1, x.b, y) }
        if x.b > x.a { sum = sum + x.last * strip(sat, n, x.b, x.b + 1, y) }
    } else {
        let a = prefix(sat, n, x0, y0)
        let c = prefix(sat, n, x0, y1)
        let d = prefix(sat, n, x1, y1)
        let e = prefix(sat, n, x1, y0)
        sum = (d - c) + (a - e)
    }
    return ffi.maxnum_f64(sum / (nf * nf), 0.0) as f32
}

// Subtract the two integer boundaries before interpolating in y. Rounded
// k/n coordinates would let a bright neighboring column affect this CDF.
fn column_prefix(sat: usize, n: i64, column: i64, row: f64) -> f64 {
    let j = row as u64 as i64
    let dy = row - (j as u64 as f64)
    let stride = n + 1
    let p = sat + (j * stride + column) as usize * 8
    let q = if j < n { p + stride as usize * 8 } else { p }
    let a = mem.load_f64(p + 8) - mem.load_f64(p)
    let b = mem.load_f64(q + 8) - mem.load_f64(q)
    return (1.0 - dy) * a + dy * b
}

fn column_mass(sat: usize, n: i64, column: i64, lo: f32, hi: f32, base: f64, bottom: f64) -> f32 {
    if !(lo < hi) { return 0.0 }
    let nf = n as u64 as f64
    let row = grid_coordinate(hi, n)
    let integral = if thin(lo, hi, n, base, row) {
        strip(sat, n, column, column + 1, cells(lo, hi, n, base, row))
    } else {
        column_prefix(sat, n, column, row) - bottom
    }
    let value = integral / (nf * nf)
    return ffi.maxnum_f64(value, 0.0) as f32
}

// Bisect the cell indices, then interpolate within the selected overlap.
// Returning -1 means no representable point maps back to that same cell.
fn invert(sat: usize, n: i64, bounds: rec.F32x4, total: f32, u: f32, axis: i32, column: i64, base: f64, bottom: f64) -> f32 {
    let nf = n as u64 as f32
    var a = vec.at_f32x4(bounds, axis)
    var b = vec.at_f32x4(bounds, axis + 2)
    var first: i64 = 0
    var end = n
    var pa: f32 = 0.0
    var pb: f32 = 1.0
    while end - first > 1 {
        let mid = first + (end - first) / 2
        let edge = (mid as u64 as f32) / nf
        if edge <= a {
            first = mid
            continue
        }
        if edge >= b {
            end = mid
            continue
        }
        let integral = if axis == 1 {
            column_mass(sat, n, column, bounds.y, edge, base, bottom)
        } else {
            mass(sat, n, vec.with_f32x4_2(bounds, edge))
        }
        // Select the last supported cell for the inclusive endpoint.
        let f = integral / total
        let right = if u == 1.0 { f < 1.0 } else { f <= u }
        if right {
            first = mid
            a = edge
            pa = f
        } else {
            end = mid
            b = edge
            pb = f
        }
    }
    let t = if pb > pa { (u - pa) / (pb - pa) } else { 0.5 as f32 }
    let p = (1.0 as f32 - t) * a + t * b
    var value = ffi.minnum_f32(ffi.maxnum_f32(p, a), b)
    // Multiplication by n can round a valid endpoint into the next cell.
    while value > a && first < n - 1 && ((value * nf) as u64 as i64) > first {
        value = ffi.lml_next_float_down(value)
    }
    while value < b && ((value * nf) as u64 as i64) < first {
        value = ffi.lml_next_float_up(value)
    }
    let index = (value * nf) as u64 as i64
    let cell = if index < n { index } else { n - 1 }
    if cell != first { return -1.0 }
    return value
}

fn corner_extent(p: rec.Vec3f) -> f32 {
    return ffi.maxnum_f32(ffi.fabs_f32(p.x), ffi.maxnum_f32(ffi.fabs_f32(p.y), ffi.fabs_f32(p.z)))
}

// TwoSum(corner, -origin) recovers what was lost in the rounded offset.
// Keep it through the cross product so distinct edges can still be resolved.
fn offset_cross(toward: rec.Vec3f, corner: rec.Vec3f, origin: rec.Vec3f, offset: rec.Vec3f) -> rec.Vec3f {
    let split = linalg_shims.vec3_sub(offset, corner)
    let lost_corner = linalg_shims.vec3_sub(corner, linalg_shims.vec3_sub(offset, split))
    let lost_origin = linalg_shims.vec3_sub(linalg_shims.vec3_neg(origin), split)
    let residual = linalg_shims.vec3_add(lost_corner, lost_origin)
    return linalg_shims.vec3_add(linalg_shims.vec3_cross(toward, offset), linalg_shims.vec3_cross(toward, residual))
}

// Test the complete emission line. The scene disk can lie between the
// aperture and a valid first scatter, so the crossing may have negative t.
fn brackets(a: f32, b: f32) -> bool {
    return (a <= 0.0 && b >= 0.0) || (a >= 0.0 && b <= 0.0)
}

pub fn contains_emission_line(light: usize, origin: rec.Vec3f, toward: rec.Vec3f) -> bool {
    let data_value = mem.load_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION)
    let points = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    let data_record = codec.read_portal(data_value)
    let fr = data_record.frame
    let d = linalg_shims.frame_to_local(fr, toward)
    if !(d.z > 0.0) { return false }
    let p0 = codec.read_vec3f(points)
    let p2 = codec.read_vec3f(points + 2 as usize * layout.VEC3F_SIZE)
    let pa = linalg_shims.vec3_sub(p0, origin)
    let pb = linalg_shims.vec3_sub(p2, origin)
    let a = linalg_shims.frame_to_local(fr, pa)
    let b = linalg_shims.frame_to_local(fr, pb)
    // Switch to the equivalent world-space determinant only when the
    // aperture spans less than about half the available precision.
    let width = ffi.minnum_f32(ffi.fabs_f32(a.x - b.x), ffi.fabs_f32(a.y - b.y))
    let extent = corner_extent(a) + corner_extent(b)
    if width <= ffi.sqrt_f32(float_bits.gamma(8)) * extent {
        let ca = offset_cross(toward, p0, origin, pa)
        let cb = offset_cross(toward, p2, origin, pb)
        let nx = linalg_shims.vec3_cross(fr.x, fr.z)
        let ny = linalg_shims.vec3_cross(fr.y, fr.z)
        let x = brackets(linalg_shims.vec3_dot(ca, nx), linalg_shims.vec3_dot(cb, nx))
        let y = brackets(linalg_shims.vec3_dot(ca, ny), linalg_shims.vec3_dot(cb, ny))
        return x && y
    }
    let ax = float_bits.diff_of_products(d.x, a.z, a.x, d.z)
    let bx = float_bits.diff_of_products(d.x, b.z, b.x, d.z)
    let ay = float_bits.diff_of_products(d.y, a.z, a.y, d.z)
    let by = float_bits.diff_of_products(d.y, b.z, b.y, d.z)
    return brackets(ax, bx) && brackets(ay, by)
}

// A null interface is not a scatter. Apply this only at the first real
// surface or medium vertex, before any direction change.
pub fn accepts_first_scatter(light: usize, p: rec.Vec3f) -> bool {
    if mem.load_i32(light + layout.PBRT_LIGHT_KIND) != 8 { return true }
    let data_value = mem.load_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION)
    let points = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    let data_record = codec.read_portal(data_value)
    let axis_z = data_record.frame.z
    let a = linalg_shims.vec3_sub(codec.read_vec3f(points), p)
    let b = linalg_shims.vec3_sub(codec.read_vec3f(points + 2 as usize * layout.VEC3F_SIZE), p)
    return linalg_shims.vec3_dot(a, axis_z) > 0.0 && linalg_shims.vec3_dot(b, axis_z) > 0.0
}

fn window(fr: rec.Frame, points: usize, p: rec.Vec3f, full: bool) -> rec.F32x4 {
    if full {
        return rec.F32x4 { x: 0.0, y: 0.0, z: 1.0, w: 1.0 }
    }
    let a: rec.Vec3f = codec.read_vec3f(points)
    let c: rec.Vec3f = codec.read_vec3f(points + 2 as usize * layout.VEC3F_SIZE)
    let pa: rec.Vec3f = linalg_shims.vec3_sub(a, p)
    let pc: rec.Vec3f = linalg_shims.vec3_sub(c, p)
    // A corner is visible if its local z is positive, regardless of the Jacobian.
    let la = linalg_shims.frame_to_local(fr, linalg_shims.vec3_normalize(pa))
    let lc = linalg_shims.frame_to_local(fr, linalg_shims.vec3_normalize(pc))
    if !(la.z > 0.0 && lc.z > 0.0) { return rec.zero_f32x4() }
    let au = axis(la.x, la.z)
    let av = axis(la.y, la.z)
    let cu = axis(lc.x, lc.z)
    let cv = axis(lc.y, lc.z)
    return rec.F32x4 {
        x: ffi.minnum_f32(au, cu), y: ffi.minnum_f32(av, cv),
        z: ffi.maxnum_f32(au, cu), w: ffi.maxnum_f32(av, cv)
    }
}

// A sample must project back into both the clipped window and its original
// texel. PDF_Li uses the direction as given, Le and PDF_Le normalize the ray.
type PortalDraw {
    uv: rec.Vec2f,
    dir: rec.PortalDir,
}

fn near_edge(p: f32, lo: f32, hi: f32, n: f32, error: f32) -> bool {
    let t = p * n
    let f = t - ffi.floor_f32(t)
    return ffi.minnum_f32(p - lo, hi - p) <= error || ffi.minnum_f32(f, 1.0 as f32 - f) <= error * n
}

fn miss(p: f32, a: f32, b: f32, lo: f32, hi: f32, n: f32) -> i32 {
    let cell = ffi.minnum_f32(ffi.floor_f32(p * n), n - 1.0 as f32)
    let q = ffi.minnum_f32(a, b)
    let r = ffi.maxnum_f32(a, b)
    if q < lo || q * n < cell { return -1 }
    if r > hi || (cell < n - 1.0 as f32 && r * n >= cell + 1.0 as f32) { return 1 }
    return 0
}

fn retry(p: f32, a: f32, b: f32, lo: f32, hi: f32, n: f32, side: i32, pole: f32, k: i32) -> f32 {
    let cell = ffi.minnum_f32(ffi.floor_f32(p * n), n - 1.0 as f32)
    let left = ffi.maxnum_f32(lo, cell / n)
    let right = ffi.minnum_f32(hi, (cell + 1.0 as f32) / n)
    var center = (left + right) * 0.5 as f32
    // The midpoint of a one-ULP overlap may round into another texel.
    while center > p && ffi.floor_f32(center * n) > cell {
        center = ffi.lml_next_float_down(center)
    }
    while center < p && ffi.floor_f32(center * n) < cell {
        center = ffi.lml_next_float_up(center)
    }
    // A rounded dominant component at a pole can erase the other coordinate.
    if p < pole && p < center { return ffi.minnum_f32(center, pole) }
    if p > 1.0 as f32 - pole && p > center { return ffi.maxnum_f32(center, 1.0 as f32 - pole) }
    if side == 0 { return p }
    if k == 6 {
        let mid = (lo + hi) * 0.5 as f32
        if ffi.floor_f32(mid * n) == cell { return mid }
        return center
    }
    if k >= 7 {
        var neighbor = if k == 7 { lo } else { hi }
        if ffi.floor_f32(neighbor * n) != cell {
            neighbor = if k == 7 { ffi.lml_next_float_down(center) } else { ffi.lml_next_float_up(center) }
        }
        if neighbor >= lo && neighbor <= hi && ffi.floor_f32(neighbor * n) == cell { return neighbor }
        return center
    }
    let q = if side < 0 { ffi.minnum_f32(a, b) } else { ffi.maxnum_f32(a, b) }
    let corrected = p + (p - q)
    if side < 0 { return ffi.minnum_f32(center, ffi.lml_next_float_up(corrected)) }
    return ffi.maxnum_f32(center, ffi.lml_next_float_down(corrected))
}

fn reproject(fr: rec.Frame, box: rec.F32x4, n: f32, sx: f32, sy: f32, emitted: bool) -> PortalDraw {
    var uv = rec.Vec2f { x: sx, y: sy }
    var d = direction(fr, sx, sy)
    let error = float_bits.gamma(8) + ffi.fabs_f32(linalg_shims.vec3_dot(fr.x, fr.y))
    let z = linalg_shims.vec3_dot(fr.z, d.wi)
    if z > 0.0 && !near_edge(sx, box.x, box.z, n, error / z) && !near_edge(sy, box.y, box.w, n, error / z) {
        return PortalDraw { uv, dir: d }
    }

    // Correct the projected residual first. If rounding stalls, try the
    // interior and the two ends of the overlap before giving up.
    var k: i32 = 0
    while k <= 9 {
        let direct = project(fr, d.wi)
        let length = linalg_shims.vec3_len(d.wi)
        var ray = direct
        if length != 1.0 {
            let wi = rec.Vec3f { x: d.wi.x / length, y: d.wi.y / length, z: d.wi.z / length }
            ray = project(fr, wi)
        }
        let valid = direct.jacobian > 0.0 && ray.jacobian > 0.0
        let a = if direct.jacobian > 0.0 { direct.uv } else { uv }
        let b = if ray.jacobian > 0.0 { ray.uv } else { uv }
        let mx = miss(uv.x, a.x, b.x, box.x, box.z, n)
        let my = miss(uv.y, a.y, b.y, box.y, box.w, n)
        if valid && mx == 0 && my == 0 {
            if k != 0 {
                let jac = if emitted { ray.jacobian } else { direct.jacobian }
                d = rec.PortalDir { wi: d.wi, jacobian: jac }
            }
            return PortalDraw { uv, dir: d }
        }
        if k == 9 { break }
        let px = if valid && my == 0 { 0.0 as f32 } else { error * n }
        let py = if valid && mx == 0 { 0.0 as f32 } else { error * n }
        let nx = retry(uv.x, a.x, b.x, box.x, box.z, n, mx, px, k)
        let ny = retry(uv.y, a.y, b.y, box.y, box.w, n, my, py, k)
        if nx == uv.x && ny == uv.y {
            if k < 6 { k = 5 }
        } else {
            uv = rec.Vec2f { x: nx, y: ny }
            d = direction(fr, nx, ny)
        }
        k = k + 1
    }
    return PortalDraw { uv, dir: rec.zero_portal_dir() }
}

// SampleLe, PDF_Le and BDPT emission use the full map.
// SampleLi, PDF_Li and ray Le are clipped to the window.
pub fn portal_query(data_value: usize, points: usize, p: rec.Vec3f, u: rec.Vec2f, w: rec.Vec3f, sample: bool, full: bool) -> rec.PortalSample {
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
        let sx = invert(sat, n, box, total, u.x, 0, 0, 0.0, 0.0)
        if !(sx >= 0.0) { return rec.zero_portal_sample() }
        let index = (sx * nf) as u64 as i64
        let column = if index < n { index } else { n - 1 }
        let base = grid_coordinate(box.y, n)
        let bottom = column_prefix(sat, n, column, base)
        let cm = column_mass(sat, n, column, box.y, box.w, base, bottom)
        if !(cm > 0.0 as f32) {
            return rec.zero_portal_sample()
        }
        let sy = invert(sat, n, box, cm, u.y, 1, column, base, bottom)
        if !(sy >= 0.0) { return rec.zero_portal_sample() }
        let draw = reproject(fr, box, nf, sx, sy, full)
        dir = draw.dir.wi
        j = draw.dir.jacobian
        x = draw.uv.x
        y = draw.uv.y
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
    if !(inside && front) {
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
