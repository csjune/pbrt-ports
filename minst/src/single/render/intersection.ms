use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.linalg_shims as vec
use std.native as mem

fn larger(a: f32, b: f32) -> f32 {
    return if a > b { a } else { b }
}

fn smaller(a: f32, b: f32) -> f32 {
    return if a < b { a } else { b }
}

fn max_int(a: i32, b: i32) -> i32 {
    return if a > b { a } else { b }
}

// Only change extreme geometry. A power of two retains every significand bit.
pub fn geometry_scale(m: f32) -> f32 {
    if m == 0.0 as f32 || (m >= mem.f32_from_bits(0x30800000) && m <= mem.f32_from_bits(0x4e800000)) {
        return 1.0 as f32
    }
    return larger(mem.f32_from_bits(mem.f32_bits(m) & 0x7f800000), mem.f32_from_bits(0x800000))
}

type Fraction {
    m: f32
    e: i32
}

fn fraction(x: f32) -> Fraction {
    if x == 0.0 as f32 { return Fraction { m: x, e: 0 } }
    let tiny: bool = ffi.fabs_f32(x) < mem.f32_from_bits(0x800000)
    let v: f32 = if tiny { x * mem.f32_from_bits(0x5f800000) } else { x }
    let raw: u32 = mem.f32_bits(v)
    let mantissa: f32 = mem.f32_from_bits((raw & 0x807fffff) | 0x3f000000)
    let bias: i32 = if tiny { 190 } else { 126 }
    let e: i32 = ((raw & 0x7f800000) >> 23) as i32 - bias
    return Fraction { m: mantissa, e: e }
}

// Scale each product independently before subtracting it. This preserves
// small coordinates when two large products cancel.
fn scaled_det(a: f32, b: f32, c: f32, d: f32) -> Fraction {
    let fa: Fraction = fraction(a)
    let fb: Fraction = fraction(b)
    let fc: Fraction = fraction(c)
    let fd: Fraction = fraction(d)
    let left: i32 = if a == 0.0 as f32 || b == 0.0 as f32 { -8192 } else { fa.e + fb.e }
    let right: i32 = if c == 0.0 as f32 || d == 0.0 as f32 { -8192 } else { fc.e + fd.e }
    let common: i32 = max_int(left, right)
    let lhs: f32 = ffi.lml_ldexpf(fa.m, left - common)
    let rhs: f32 = ffi.lml_ldexpf(fc.m, right - common)
    let result: Fraction = fraction(float_bits.diff_of_products(lhs, fb.m, rhs, fd.m))
    let e: i32 = if result.m == 0.0 as f32 { -8192 } else { common + result.e }
    return Fraction { m: result.m, e: e }
}

pub fn scaled_cross(a: rec.Vec3f, b: rec.Vec3f, exponent: usize) -> rec.Vec3f {
    let x: f32 = larger(ffi.fabs_f32(a.x), ffi.fabs_f32(b.x))
    let y: f32 = larger(ffi.fabs_f32(a.y), ffi.fabs_f32(b.y))
    let z: f32 = larger(ffi.fabs_f32(a.z), ffi.fabs_f32(b.z))
    let n: rec.Vec3f = vec.vec3_cross(a, b)
    mem.store_i32(exponent, 0)
    if geometry_scale(x) == 1.0 as f32 && geometry_scale(y) == 1.0 as f32 && geometry_scale(z) == 1.0 as f32 && vec.vec3_len_sq(n) >= mem.f32_from_bits(0x800000) { return n }
    if !(larger(x, larger(y, z)) < mem.f32_from_bits(0x7f800000)) { return n }
    let vx: Fraction = scaled_det(a.y, b.z, a.z, b.y)
    let vy: Fraction = scaled_det(a.z, b.x, a.x, b.z)
    let vz: Fraction = scaled_det(a.x, b.y, a.y, b.x)
    let common: i32 = max_int(vx.e, max_int(vy.e, vz.e))
    mem.store_i32(exponent, common)
    return vec.vec3_make(ffi.lml_ldexpf(vx.m, vx.e - common), ffi.lml_ldexpf(vy.m, vy.e - common), ffi.lml_ldexpf(vz.m, vz.e - common))
}

pub fn cross_for_direction(a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    return scaled_cross(a, b, mem.stack(4, 4))
}

pub fn nondegenerate(a: rec.Vec3f, b: rec.Vec3f, c: rec.Vec3f) -> bool {
    return vec.vec3_len_sq(cross_for_direction(vec.vec3_sub(c, a), vec.vec3_sub(b, a))) != 0.0 as f32
}

fn axis(v: rec.Vec3f, i: i32) -> f32 {
    return if i == 0 { v.x } else { if i == 1 { v.y } else { v.z } }
}

// The first interval includes its far endpoint. Once a leaf has reported
// a hit, the next leaf must begin strictly earlier.
pub fn leaf_hit(box: rec.Bounds3f, ro: rec.Vec3f, rd: rec.Vec3f, t: f32, initial: bool) -> bool {
    return ray_box(box, ro, rd, t, initial, 0, 0)
}

pub fn ray_box(box: rec.Bounds3f, ro: rec.Vec3f, rd: rec.Vec3f, t: f32, initial: bool, out_near: usize, out_far: usize) -> bool {
    let limit: f32 = if initial { ffi.lml_next_float_up(t) } else { t }
    let expand: f32 = 1.0 as f32 + 2.0 as f32 * float_bits.gamma(3)
    var lo: f32 = 0.0
    var hi: f32 = limit
    var i: i32 = 0
    while i < 3 {
        let d: f32 = axis(rd, i)
        let o: f32 = axis(ro, i)
        let mn: f32 = axis(box.lo, i)
        let mx: f32 = axis(box.hi, i)
        if d == 0.0 as f32 {
            if o < mn || o > mx { return false }
        } else {
            let inv: f32 = 1.0 as f32 / d
            let finite: bool = ffi.fabs_f32(inv) < mem.f32_from_bits(0x7f800000)
            let a: f32 = if finite { (mn - o) * inv } else { (mn - o) / d }
            let b: f32 = if finite { (mx - o) * inv } else { (mx - o) / d }
            lo = larger(lo, smaller(a, b))
            hi = smaller(hi, larger(a, b) * expand)
            if lo > hi { return false }
        }
        i = i + 1
    }
    if out_near != 0 { mem.store_f32(out_near, lo) }
    if out_far != 0 { mem.store_f32(out_far, hi) }
    return lo < limit && hi > 0.0 as f32
}

// A pre-order code takes at most 7 three-bit branches and 8 one-bit leaves.
// Branch axes 0..2 are original spatial splits. Axis 3 joins primitives
// belonging to one binary leaf and is never reversed.
fn encode(nodes: usize, index: i32, frontier: usize, n: i32, cursor: usize) -> u32 {
    let shift: u32 = mem.load_i32(cursor) as u32
    var i: i32 = 0
    while i < n {
        if mem.load_i32(frontier + i as usize * 4) == index {
            mem.store_i32(cursor, shift as i32 + 1)
            return 0
        }
        i = i + 1
    }
    let node: usize = nodes + index as usize * layout.LINEAR_BVH_NODE_SIZE
    let count: i32 = mem.load_i16(node + layout.LINEAR_BVH_NODE_COUNT) as u16 as i32
    if count != 0 {
        // A larger leaf spans several blocks and gets one shared bounds test.
        if count > 8 { return 0x80000000 }
        mem.store_i32(cursor, shift as i32 + 4 * count - 3)
        return ((1 as u32 << (3 * (count - 1)) as u32) - 1) << shift
    }
    let split: u32 = mem.load_u8(node + layout.LINEAR_BVH_NODE_AXIS) as u32
    mem.store_i32(cursor, shift as i32 + 3)
    let left: u32 = encode(nodes, index + 1, frontier, n, cursor)
    let right: u32 = encode(nodes, mem.load_i32(node + layout.LINEAR_BVH_NODE_OFFSET), frontier, n, cursor)
    return left | right | ((1 as u32 | (split << 1)) << shift)
}

pub fn tree_code(nodes: usize, root: i32, frontier: usize, count: i32) -> u32 {
    let cursor: usize = mem.stack(4, 4)
    mem.store_i32(cursor, 0)
    return encode(nodes, root, frontier, count, cursor)
}

pub fn octant(rd: rec.Vec3f) -> u32 {
    let nx: u32 = (mem.f32_bits(rd.x) >> 31) as u32
    let ny: u32 = (mem.f32_bits(rd.y) >> 31) as u32
    let nz: u32 = (mem.f32_bits(rd.z) >> 31) as u32
    return nx | (ny << 1) | (nz << 2)
}

type Groups {
    bits: u64
    width: u64
}

fn decode(code: usize, signs: u32, lane: usize) -> Groups {
    let bits: u32 = mem.load_i32(code) as u32
    if (bits & 1) == 0 {
        let i: i32 = mem.load_i32(lane)
        mem.store_i32(lane, i + 1)
        mem.store_i32(code, (bits >> 1) as i32)
        return Groups { bits: 1 as u64 << i as u64, width: 8 }
    }
    let split: u32 = (bits >> 1) & 3
    mem.store_i32(code, (bits >> 3) as i32)
    let a: Groups = decode(code, signs, lane)
    let b: Groups = decode(code, signs, lane)
    if split == 3 { return Groups { bits: a.bits | b.bits, width: 8 } }
    let reverse: bool = (signs & (1 as u32 << split)) != 0
    let ordered: u64 = if reverse { b.bits | (a.bits << b.width) } else { a.bits | (b.bits << a.width) }
    return Groups { bits: ordered, width: a.width + b.width }
}

// Each byte is one leaf's mask. The least significant byte is visited first.
pub fn groups(tree: u32, signs: u32) -> u64 {
    if tree == 0 { return 1 }
    let code: usize = mem.stack(4, 4)
    let lane: usize = mem.stack(4, 4)
    mem.store_i32(code, tree as i32)
    mem.store_i32(lane, 0)
    return decode(code, signs, lane).bits
}

pub fn vertex(blk: usize, lane: usize) -> rec.Vec3f {
    let p: usize = blk + lane * 4
    return vec.vec3_make(mem.load_f32(p), mem.load_f32(p + 32), mem.load_f32(p + 64))
}

pub fn triangle_bounds(blk: usize, group: u8) -> rec.Bounds3f {
    var box: rec.Bounds3f = vec.bounds3_empty()
    var lanes: u8 = group
    while lanes != 0 {
        let lane: usize = ffi.cttz_i8(lanes, true) as usize
        box = vec.bounds3_union_pt(box, vertex(blk, lane))
        box = vec.bounds3_union_pt(box, vertex(blk + layout.TRI8_VERTS_V1, lane))
        box = vec.bounds3_union_pt(box, vertex(blk + layout.TRI8_VERTS_V2, lane))
        lanes = lanes & (lanes - 1)
    }
    return box
}

pub fn valid_lane(blk: usize, lane: usize) -> bool {
    return nondegenerate(vertex(blk, lane), vertex(blk + layout.TRI8_VERTS_V1, lane), vertex(blk + layout.TRI8_VERTS_V2, lane))
}

pub fn normalize_interaction_direction(v: rec.Vec3f) -> rec.Vec3f {
    let length2: f32 = vec.vec3_len_sq(v)
    if length2 < mem.f32_from_bits(0x800000) || length2 == mem.f32_from_bits(0x7f800000) {
        let m: f32 = larger(ffi.fabs_f32(v.x), larger(ffi.fabs_f32(v.y), ffi.fabs_f32(v.z)))
        if m == 0.0 as f32 { return v }
        return vec.vec3_normalize(vec.vec3_make(v.x / m, v.y / m, v.z / m))
    }
    return vec.vec3_normalize(v)
}

// Linear binary nodes are numbered in depth-first order. Restore that order
// after the greedy wide-node expansion so lane i matches the i-th tree leaf.
pub fn sort_frontier(slots: usize, count: i32) {
    var i: i32 = 1
    while i < count {
        let x: i32 = mem.load_i32(slots + i as usize * 4)
        var j: i32 = i
        while j > 0 {
            let previous: i32 = mem.load_i32(slots + (j - 1) as usize * 4)
            if previous <= x { break }
            mem.store_i32(slots + j as usize * 4, previous)
            j = j - 1
        }
        mem.store_i32(slots + j as usize * 4, x)
        i = i + 1
    }
}

// One bit per child, one byte per visit. Inverting the three signs gives
// the reverse order for a LIFO traversal stack.
pub fn active_children(node: usize, mask: u8, signs: u32) -> u64 {
    if (mask & (mask - 1)) == 0 { return mask as u64 }
    let code: u32 = mem.load_i32(node + layout.MBVH8_NODE_PAD0) as u32
    var order: u64 = if code == 0 { 0x8040201008040201 as u64 } else { groups(code, signs) }
    var result: u64 = 0
    var shift: u64 = 0
    while order != 0 {
        let byte: u8 = order as u8 & mask
        if byte != 0 {
            result = result | (byte as u64 << shift)
            shift = shift + 8
        }
        order = order >> 8
    }
    return result
}

fn residual(a: f32, b: f32, sum: f32) -> f32 {
    let part: f32 = sum - a
    return (a - (sum - part)) + (b - part)
}

fn project_one(p: rec.Vec3f, o: rec.Vec3f, k: i32, kz: i32, dx: f32, dz: f32) -> f32 {
    let px: f32 = axis(p, k)
    let pz: f32 = axis(p, kz)
    let ox: f32 = -axis(o, k)
    let oz: f32 = -axis(o, kz)
    let x: f32 = px + ox
    let z: f32 = pz + oz
    let ex: f32 = residual(px, ox, x)
    let ez: f32 = residual(pz, oz, z)
    let base: f32 = float_bits.diff_of_products(x, dz, z, dx)
    let tail: f32 = float_bits.diff_of_products(ex, dz, ez, dx)
    return (base + tail) / dz
}

fn magnitude(v: rec.Vec3f) -> f32 {
    return larger(ffi.fabs_f32(v.x), larger(ffi.fabs_f32(v.y), ffi.fabs_f32(v.z)))
}

// Translation may erase an entire transverse axis before shear cancels it.
// Recover only collapsed axes and leave the longitudinal parameter unchanged.
pub fn project_axis(raw: rec.Vec3f, v0: rec.Vec3f, v1: rec.Vec3f, v2: rec.Vec3f, origin: rec.Vec3f, k: i32, kz: i32, dk: f32, dz: f32) -> rec.Vec3f {
    var values: rec.Vec3f = raw
    var m: f32 = magnitude(raw)
    if m == 0.0 as f32 && dk != 0.0 as f32 && dz != 0.0 as f32 && ffi.fabs_f32(dz) < mem.f32_from_bits(0x7f800000) {
        let z: Fraction = fraction(dz)
        let dx: f32 = ffi.lml_ldexpf(dk, -z.e)
        let a: f32 = project_one(v0, origin, k, kz, dx, z.m)
        let b: f32 = project_one(v1, origin, k, kz, dx, z.m)
        let c: f32 = project_one(v2, origin, k, kz, dx, z.m)
        values = vec.vec3_make(a, b, c)
        m = magnitude(values)
    }
    let scale: f32 = geometry_scale(m)
    if scale == 1.0 as f32 { return values }
    return vec.vec3_make(values.x / scale, values.y / scale, values.z / scale)
}
