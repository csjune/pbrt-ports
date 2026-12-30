use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use render.intersection
use render.materials
use render.shapes
use std.native as mem
use tables.storage as data

fn splat4(v: f32) -> rec.F32x4 {
    let a: rec.F32x4 = rec.F32x4 { x: v, y: 0.0, z: 0.0, w: 0.0 }
    let b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(a, rec.zero_f32x4())
    return b
}

fn vmin4(a: rec.F32x4, b: rec.F32x4) -> rec.F32x4 {
    let r: rec.F32x4 = vec.select_f32x4(vec.olt_f32x4_to_flagx4(a, b), a, b)
    return r
}

fn fmax_s(a: f32, b: f32) -> f32 {
    let r: f32 = if a > b { a } else { b }
    return r
}

fn vmax4(a: rec.F32x4, b: rec.F32x4) -> rec.F32x4 {
    let r: rec.F32x4 = vec.select_f32x4(vec.ogt_f32x4_to_flagx4(a, b), a, b)
    return r
}

fn hmax4(v: rec.F32x4) -> f32 {
    let s1: rec.F32x4 = vec.swizzle_f32x4_2_3_0_1(v, rec.zero_f32x4())
    let m1: rec.F32x4 = vmax4(v, s1)
    let s2: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(m1, rec.zero_f32x4())
    let m2: rec.F32x4 = vmax4(m1, s2)
    return m2.x
}

fn hsum4(v: rec.F32x4) -> f32 {
    let s1: rec.F32x4 = vec.swizzle_f32x4_2_3_0_1(v, rec.zero_f32x4())
    let a1: rec.F32x4 = vec.fadd_f32x4(v, s1)
    let s2: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(a1, rec.zero_f32x4())
    return vec.fadd_f32x4(a1, s2).x
}

fn subdiv_v4(v: rec.F32x4) -> rec.V4Pair {
    let half: rec.F32x4 = splat4(0.5 as f32)
    let v1: rec.F32x4 = vec.swizzle_f32x4_1_2_3_3(v, rec.zero_f32x4())
    let v2: rec.F32x4 = vec.swizzle_f32x4_2_3_3_3(v, rec.zero_f32x4())
    let m1: rec.F32x4 = vec.fmul_f32x4(vec.fadd_f32x4(v, v1), half)
    let q1: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(v, vec.fadd_f32x4(v1, v1)), v2)
    let quarter: rec.F32x4 = splat4(0.25 as f32)
    let m2: rec.F32x4 = vec.fmul_f32x4(q1, quarter)
    let d: f32 = v.w
    let b3: f32 = v.y * 3.0 as f32
    let c3: f32 = v.z * 3.0 as f32
    let mid: f32 = (((v.x + b3) + c3) + d) * 0.125 as f32
    let r12: rec.F32x4 = vec.swizzle_f32x4_0_1_6_3(m2, m1)
    let r123: rec.F32x4 = vec.with_f32x4_3(r12, d)
    let r: rec.F32x4 = vec.with_f32x4_0(r123, mid)
    let l01: rec.F32x4 = vec.swizzle_f32x4_0_4_0_4(v, m1)
    let l23: rec.F32x4 = vec.swizzle_f32x4_0_4_0_4(m2, r)
    let l: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(l01, l23)
    let p0: rec.V4Pair = rec.V4Pair { lo: l, hi: rec.zero_f32x4() }
    let p1: rec.V4Pair = vec.with_v4_pair_1(p0, r)
    return p1
}

// Fast <4 x float> SoA ray-space box overlap check (Y-first, then X, then Z)
fn cp4_overlaps_ray_v4(vx: rec.F32x4, vy: rec.F32x4, vz: rec.F32x4, hw: f32, ray_len: f32, scale: f32, tmax: f32) -> bool {
    let nhw: f32 = -hw
    let ys1: rec.F32x4 = vec.swizzle_f32x4_2_3_0_1(vy, rec.zero_f32x4())
    let ymn1: rec.F32x4 = vmin4(vy, ys1)
    let ymx1: rec.F32x4 = vmax4(vy, ys1)
    let ymn1s: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(ymn1, rec.zero_f32x4())
    let ymx1s: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(ymx1, rec.zero_f32x4())
    let ymn2: rec.F32x4 = vmin4(ymn1, ymn1s)
    let ymx2: rec.F32x4 = vmax4(ymx1, ymx1s)
    let oy0: bool = ymx2.x >= nhw
    if !(oy0 && (ymn2.x <= hw)) {
        return false
    }
    let xs1: rec.F32x4 = vec.swizzle_f32x4_2_3_0_1(vx, rec.zero_f32x4())
    let xmn1: rec.F32x4 = vmin4(vx, xs1)
    let xmx1: rec.F32x4 = vmax4(vx, xs1)
    let xmn1s: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(xmn1, rec.zero_f32x4())
    let xmx1s: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(xmx1, rec.zero_f32x4())
    let xmn2: rec.F32x4 = vmin4(xmn1, xmn1s)
    let xmx2: rec.F32x4 = vmax4(xmx1, xmx1s)
    let ox0: bool = xmx2.x >= nhw
    if !(ox0 && (xmn2.x <= hw)) {
        return false
    }
    let zs1: rec.F32x4 = vec.swizzle_f32x4_2_3_0_1(vz, rec.zero_f32x4())
    let zmn1: rec.F32x4 = vmin4(vz, zs1)
    let zmx1: rec.F32x4 = vmax4(vz, zs1)
    let zmn1s: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(zmn1, rec.zero_f32x4())
    let zmx1s: rec.F32x4 = vec.swizzle_f32x4_1_0_3_2(zmx1, rec.zero_f32x4())
    let zmn2: rec.F32x4 = vmin4(zmn1, zmn1s)
    let zmx2: rec.F32x4 = vmax4(zmx1, zmx1s)
    let oz0: bool = zmx2.x >= nhw
    // Compare the bound in the same units as the returned parameter.
    return oz0 && (zmn2.x - hw) / ray_len / scale <= tmax
}

fn v3_lerp(t: f32, a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let omt: f32 = 1.0 as f32 - t
    let rx0: f32 = a.x * omt
    let ry0: f32 = a.y * omt
    let rz0: f32 = a.z * omt
    let rx: f32 = rx0 + (b.x * t)
    let ry: f32 = ry0 + (b.y * t)
    let rz: f32 = rz0 + (b.z * t)
    let v0: rec.Vec3f = rec.Vec3f { x: rx, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, ry)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, rz)
    return v2
}

fn blossom_cubic(cp4: usize, u0: f32, u1: f32, u2: f32) -> rec.Vec3f {
    let p0: rec.Vec3f = codec.read_vec3f(cp4)
    let p1: rec.Vec3f = codec.read_vec3f(cp4 + layout.VEC3F_SIZE)
    let p2: rec.Vec3f = codec.read_vec3f(cp4 + 2 as usize * layout.VEC3F_SIZE)
    let p3: rec.Vec3f = codec.read_vec3f(cp4 + 3 as usize * layout.VEC3F_SIZE)
    let a0: rec.Vec3f = v3_lerp(u0, p0, p1)
    let a1: rec.Vec3f = v3_lerp(u0, p1, p2)
    let a2: rec.Vec3f = v3_lerp(u0, p2, p3)
    let b0: rec.Vec3f = v3_lerp(u1, a0, a1)
    let b1: rec.Vec3f = v3_lerp(u1, a1, a2)
    let r: rec.Vec3f = v3_lerp(u2, b0, b1)
    return r
}

fn cubic_subseg(cp4: usize, uMin: f32, uMax: f32, out4: usize) {
    let c0: rec.Vec3f = blossom_cubic(cp4, uMin, uMin, uMin)
    let c1: rec.Vec3f = blossom_cubic(cp4, uMin, uMin, uMax)
    let c2: rec.Vec3f = blossom_cubic(cp4, uMin, uMax, uMax)
    let c3: rec.Vec3f = blossom_cubic(cp4, uMax, uMax, uMax)
    codec.write_vec3f(out4, c0)
    codec.write_vec3f(out4 + layout.VEC3F_SIZE, c1)
    codec.write_vec3f(out4 + 2 as usize * layout.VEC3F_SIZE, c2)
    codec.write_vec3f(out4 + 3 as usize * layout.VEC3F_SIZE, c3)
}

// A short first page avoids large reservations for small instance prototypes.
fn curve_page_index(i: i32, shift: i32) -> rec.I32I32Result {
    let small: bool = i as u32 < 256 as u32
    let j: i32 = i - 256
    let b: i32 = if small { 0 } else { (j as u32 >> shift as u32) as i32 + 1 }
    let k: i32 = if small { i } else { j & ((1 << shift) - 1) }
    let r0: rec.I32I32Result = rec.I32I32Result { a: b, b: 0 }
    let r1: rec.I32I32Result = vec.with_i32_i32_result_1(r0, k)
    return r1
}

fn curve_slot(pages: usize, i: i32, shift: i32, stride: i64) -> usize {
    let idx: rec.I32I32Result = curve_page_index(i, shift)
    let dir: usize = mem.load_usize(pages)
    let base: usize = mem.load_usize(dir + idx.a as usize * 8)
    return base + (idx.b as u32 as i64 * stride) as usize
}

fn curve_reserve(pages: usize, last: i32, shift: i32, stride: i64) -> bool {
    let idx: rec.I32I32Result = curve_page_index(last, shift)
    let b: i32 = idx.a
    let np: usize = pages + layout.CURVE_PAGES_COUNT
    let cp: usize = pages + layout.CURVE_PAGES_CAPACITY
    let n0: i32 = mem.load_i32(np)
    if b as u32 < n0 as u32 {
        return true
    }
    var n: i32 = n0
    var exit_add: i32 = 0
    loop {
        let cap: i32 = mem.load_i32(cp)
        let old: usize = mem.load_usize(pages)
        var dir: usize = 0
        if n == cap {
            let double: i32 = cap << 1
            let newcap: i32 = if cap == 0 { 4 } else { double }
            let new: usize = ffi.lml_realloc(old, newcap as u32 as i64 << 3)
            if new == 0 {
                exit_add = 0
                break
            }
            mem.store_usize(pages, new)
            mem.store_i32(cp, newcap)
            dir = new
        } else {
            dir = old
        }
        let page: usize = ffi.lml_alloc_zero_with_hugepage_hint(stride << (if n == 0 { 8 } else { shift }) as u32 as i64)
        if page == 0 {
            exit_add = 0
            break
        }
        mem.store_usize(dir + n as usize * 8, page)
        let next: i32 = n + 1
        mem.store_i32(np, next)
        if n as u32 < b as u32 {
            n = next
            continue
        }
        exit_add = 1
        break
    }
    return exit_add != 0
}

pub fn curve_store_free(handle: usize) {
    if handle == 0 {
        return
    }
    let store: usize = handle - 1
    var s: i32 = 0
    loop {
        let pages: usize = store + s as usize * layout.CURVE_PAGES_SIZE
        let dir: usize = mem.load_usize(pages)
        let n: i32 = mem.load_i32(pages + layout.CURVE_PAGES_COUNT)
        var i: i32 = 0
        while i != n {
            let page: usize = mem.load_usize(dir + i as usize * 8)
            ffi.lml_free(page)
            let i1: i32 = i + 1
            i = i1
        }
        ffi.lml_free(dir)
        let s1: i32 = s + 1
        if s1 == 3 {
            break
        }
        s = s1
    }
    let xf: usize = mem.load_usize(store + layout.CURVE_STORE_TRANSFORMS)
    var cur: usize = xf
    while cur != 0 {
        let next: usize = mem.load_usize(cur + layout.CURVE_XF_PREVIOUS)
        ffi.lml_free(cur)
        cur = next
    }
    ffi.lml_free(store)
}

// Reserve the full run before publishing any IDs. The parser limits depth
// to seven. The same representation also handles deeper paths across pages,
// up to the 30-bit ID limit in HotCurve. Never shift an unchecked depth.
pub fn curve_append(ap: usize, np: usize, parent_count: usize, curve: usize, depth: i32) -> i32 {
    if depth as u32 > 30 as u32 {
        return -1
    }
    let first: i32 = mem.load_i32(np)
    let count: i32 = 1 << depth
    if first as u32 > (1073741824 - count) as u32 {
        return -1
    }
    let handle: usize = mem.load_usize(ap)
    let empty: bool = handle == 0
    let old: usize = handle - 1
    var store: usize = 0
    if empty {
        let new: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.CURVE_STORE_SIZE as i64)
        if new == 0 {
            return -1
        }
        mem.store_usize(ap, new + 1)
        store = new
    } else {
        store = old
    }
    let refs: usize = store + layout.CURVE_PAGES_SIZE
    let pid: i32 = mem.load_i32(parent_count)
    let end: i32 = first + count
    let last: i32 = end - 1
    let pok: bool = curve_reserve(store, pid, 15, layout.CURVE_PARENT_SIZE as i64)
    let sok: bool = curve_reserve(refs, last, 19, 4)
    if !(pok && sok) {
        return -1
    }
    let src: usize = mem.load_usize(curve + layout.PBRT_CURVE_TRANSFORM)
    let head: usize = store + layout.CURVE_STORE_TRANSFORMS
    let prev: usize = mem.load_usize(head)
    var owned: usize = 0
    if src == 0 {
        owned = 0
    } else {
        var visit_create: bool = false
        if prev == 0 {
            visit_create = true
        } else {
            var k: i64 = 0
            var exit_compare: i32 = 0
            loop {
                let av: i64 = mem.load_i64(prev + k as usize * 8)
                let bv: i64 = mem.load_i64(src + k as usize * 8)
                if av != bv {
                    exit_compare = 0
                    break
                }
                let k1: i64 = k + 1
                if !((k1 << 3) == 128 as i64) {
                    k = k1
                    continue
                }
                owned = prev
                exit_compare = 1
                break
            }
            if exit_compare == 0 {
                visit_create = true
            }
        }
        if visit_create {
            let xf: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.CURVE_XF_SIZE as i64)
            if xf == 0 {
                return -1
            }
            mem.copy(xf, src, 128 as i64 as usize)
            mem.store_usize(xf + layout.CURVE_XF_PREVIOUS, prev)
            mem.store_usize(head, xf)
            owned = xf
        }
    }
    let tp: usize = curve + layout.PBRT_CURVE_CURVE_TYPE
    let ct: i32 = mem.load_i32(tp)
    var rid: i32 = 0
    if (ct & 3) == 2 {
        let ribs: usize = store + 2 as usize * layout.CURVE_PAGES_SIZE
        let nrp: usize = store + layout.CURVE_STORE_COUNT
        let nr: i32 = mem.load_i32(nrp)
        let rok: bool = curve_reserve(ribs, nr, 16, layout.CURVE_RIBBON_SIZE as i64)
        if !rok {
            return -1
        }
        let r: usize = curve_slot(ribs, nr, 16, layout.CURVE_RIBBON_SIZE as i64)
        mem.copy(r, curve + layout.PBRT_CURVE_N0, layout.CURVE_RIBBON_SIZE as i64 as usize)
        mem.store_i32(nrp, nr + 1)
        rid = nr
    } else {
        rid = -1
    }
    let p: usize = curve_slot(store, pid, 15, layout.CURVE_PARENT_SIZE as i64)
    mem.copy(p, curve, layout.CURVE_HEAD_SIZE as i64 as usize)
    mem.copy(p + layout.CURVE_PARENT_METADATA, tp, 24 as usize)
    mem.store_usize(p + layout.CURVE_PARENT_OWNED, owned)
    mem.store_i32(p + layout.CURVE_PARENT_FIRST, first)
    mem.store_i32(p + layout.CURVE_PARENT_DEPTH, depth)
    mem.store_i32(p + layout.CURVE_PARENT_RIBBON_ID, rid)
    var i: i32 = first
    loop {
        let ref: usize = curve_slot(refs, i, 19, 4)
        mem.store_i32(ref, pid)
        let i1: i32 = i + 1
        if !(i1 as u32 < end as u32) {
            break
        }
        i = i1
    }
    mem.store_i32(parent_count, pid + 1)
    mem.store_i32(np, end)
    return first
}

// Resolve the original parent with its dyadic parameter interval.
pub fn curve_resolve(base: usize, index: i64, dst: usize) -> usize {
    if !((base as i64 & 1) != 0) {
        return base + index as usize * layout.PBRT_CURVE_SIZE
    }
    let store: usize = base - 1
    let id: i32 = index as i32
    let ref: usize = curve_slot(store + layout.CURVE_PAGES_SIZE, id, 19, 4)
    let pid: i32 = mem.load_i32(ref)
    let parent: usize = curve_slot(store, pid, 15, layout.CURVE_PARENT_SIZE as i64)
    let first: i32 = mem.load_i32(parent + layout.CURVE_PARENT_FIRST)
    let depth: i32 = mem.load_i32(parent + layout.CURVE_PARENT_DEPTH)
    let rid: i32 = mem.load_i32(parent + layout.CURVE_PARENT_RIBBON_ID)
    let path: i32 = id - first
    mem.copy(dst + layout.PBRT_CURVE_CURVE_TYPE, parent + layout.CURVE_PARENT_METADATA, 24 as usize)
    if rid >= 0 {
        let r: usize = curve_slot(store + 2 as usize * layout.CURVE_PAGES_SIZE, rid, 16, layout.CURVE_RIBBON_SIZE as i64)
        mem.copy(dst + layout.PBRT_CURVE_N0, r, layout.CURVE_RIBBON_SIZE as i64 as usize)
    }
    mem.copy(dst, parent, layout.CURVE_HEAD_SIZE as i64 as usize)
    let xf: usize = mem.load_usize(parent + layout.CURVE_PARENT_OWNED)
    mem.store_usize(dst + layout.PBRT_CURVE_TRANSFORM, xf)
    let count: f32 = (1 << depth) as u32 as f32
    let path1: i32 = path + 1
    let a: f32 = path as u32 as f32
    let b: f32 = path1 as u32 as f32
    let u0: f32 = a / count
    let u1: f32 = b / count
    mem.store_f32(dst + layout.PBRT_CURVE_U_MIN, u0)
    mem.store_f32(dst + layout.PBRT_CURVE_U_MAX, u1)
    return dst
}

fn eval_cubic_deriv_vals(p0: rec.Vec3f, p1: rec.Vec3f, p2: rec.Vec3f, p3: rec.Vec3f, u: f32, out_d: usize) -> rec.Vec3f {
    let a0: rec.Vec3f = v3_lerp(u, p0, p1)
    let a1: rec.Vec3f = v3_lerp(u, p1, p2)
    let a2: rec.Vec3f = v3_lerp(u, p2, p3)
    let b0: rec.Vec3f = v3_lerp(u, a0, a1)
    let b1: rec.Vec3f = v3_lerp(u, a1, a2)
    if out_d != 0 {
        let df: rec.Vec3f = linalg_shims.vec3_sub(b1, b0)
        let l2: f32 = linalg_shims.vec3_len_sq(df)
        let gt0: bool = l2 > 0.0 as f32
        let d3: rec.Vec3f = linalg_shims.vec3_scale(df, 3.0 as f32)
        let fb: rec.Vec3f = linalg_shims.vec3_sub(p3, p0)
        let dv: rec.Vec3f = if gt0 { d3 } else { fb }
        codec.write_vec3f(out_d, dv)
    }
    let pt: rec.Vec3f = v3_lerp(u, b0, b1)
    return pt
}

pub fn curve_bounds(curve: usize) -> rec.Bounds3f {
    let seg: usize = mem.stack(48, 4)
    let w0: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W0)
    let w1: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W1)
    let u0: f32 = mem.load_f32(curve + layout.PBRT_CURVE_U_MIN)
    let u1: f32 = mem.load_f32(curve + layout.PBRT_CURVE_U_MAX)
    let ct_raw: i32 = mem.load_i32(curve + layout.PBRT_CURVE_CURVE_TYPE)
    let is_pre: bool = (ct_raw & 256) != 0
    let u0z: bool = u0 == 0.0 as f32
    var src: usize = 0
    if is_pre || (u0z && (u1 == 1.0 as f32)) {
        src = curve
    } else {
        cubic_subseg(curve, u0, u1, seg)
        src = seg
    }
    let s0: rec.Vec3f = codec.read_vec3f(src)
    let s1: rec.Vec3f = codec.read_vec3f(src + layout.VEC3F_SIZE)
    let s2: rec.Vec3f = codec.read_vec3f(src + 2 as usize * layout.VEC3F_SIZE)
    let s3: rec.Vec3f = codec.read_vec3f(src + 3 as usize * layout.VEC3F_SIZE)
    let x0: f32 = s0.x
    let y0: f32 = s0.y
    let z0: f32 = s0.z
    let x1: f32 = s1.x
    let y1: f32 = s1.y
    let z1: f32 = s1.z
    let x2: f32 = s2.x
    let y2: f32 = s2.y
    let z2: f32 = s2.z
    let x3: f32 = s3.x
    let y3: f32 = s3.y
    let z3: f32 = s3.z
    let mnx01: f32 = ffi.minnum_f32(x0, x1)
    let mnx23: f32 = ffi.minnum_f32(x2, x3)
    let mnx0: f32 = ffi.minnum_f32(mnx01, mnx23)
    let mny01: f32 = ffi.minnum_f32(y0, y1)
    let mny23: f32 = ffi.minnum_f32(y2, y3)
    let mny0: f32 = ffi.minnum_f32(mny01, mny23)
    let mnz01: f32 = ffi.minnum_f32(z0, z1)
    let mnz23: f32 = ffi.minnum_f32(z2, z3)
    let mnz0: f32 = ffi.minnum_f32(mnz01, mnz23)
    let mxx01: f32 = ffi.maxnum_f32(x0, x1)
    let mxx23: f32 = ffi.maxnum_f32(x2, x3)
    let mxx0: f32 = ffi.maxnum_f32(mxx01, mxx23)
    let mxy01: f32 = ffi.maxnum_f32(y0, y1)
    let mxy23: f32 = ffi.maxnum_f32(y2, y3)
    let mxy0: f32 = ffi.maxnum_f32(mxy01, mxy23)
    let mxz01: f32 = ffi.maxnum_f32(z0, z1)
    let mxz23: f32 = ffi.maxnum_f32(z2, z3)
    let mxz0: f32 = ffi.maxnum_f32(mxz01, mxz23)
    let wa_a: f32 = (1.0 as f32 - u0) * w0
    let wa: f32 = wa_a + (u0 * w1)
    let wb_a: f32 = (1.0 as f32 - u1) * w0
    let wm: f32 = ffi.maxnum_f32(wa, wb_a + (u1 * w1))
    let hw: f32 = wm * 0.5 as f32
    let mnx: f32 = mnx0 - hw
    let mny: f32 = mny0 - hw
    let mnz: f32 = mnz0 - hw
    let mxx: f32 = mxx0 + hw
    let mxy: f32 = mxy0 + hw
    let mxz: f32 = mxz0 + hw
    let vn0: rec.Vec3f = rec.Vec3f { x: mnx, y: 0.0, z: 0.0 }
    let vn1: rec.Vec3f = vec.with_vec3f_1(vn0, mny)
    let vn: rec.Vec3f = vec.with_vec3f_2(vn1, mnz)
    let vx0: rec.Vec3f = rec.Vec3f { x: mxx, y: 0.0, z: 0.0 }
    let vx1: rec.Vec3f = vec.with_vec3f_1(vx0, mxy)
    let vx: rec.Vec3f = vec.with_vec3f_2(vx1, mxz)
    let r0: rec.Bounds3f = rec.Bounds3f { lo: vn, hi: rec.zero_vec3f() }
    let r1: rec.Bounds3f = vec.with_bounds3f_1(r0, vx)
    let xf: usize = mem.load_usize(curve + layout.PBRT_CURVE_TRANSFORM)
    if xf == 0 {
        return r1
    }
    let world: rec.Bounds3f = shapes.xform_apply_bounds(xf, r1)
    return world
}

// Iterative subdivision in ray space. All stack intervals use parent u.
// A null distance output requests a shadow test with identical hit criteria.
fn curve_lerp(u: f32, a: f32, b: f32) -> f32 {
    let x: f32 = (1.0 as f32 - u) * a
    return x + (u * b)
}

fn curve_subdiv_hot(rx: rec.F32x4, ry: rec.F32x4, rz: rec.F32x4, curve: usize, dir: rec.Vec3f, ray_len: f32, tmax_in: f32, ray_scale: f32, offset: f32, out_t: usize, out_local: usize, out_s: usize, out_v: usize, out_hw: usize, out_nhit: usize) -> i32 {
    let leaf_d: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let st_x: usize = mem.stack(192, 16)
    let st_y: usize = mem.stack(192, 16)
    let st_z: usize = mem.stack(192, 16)
    let st_s0: usize = mem.stack(48, 4)
    let st_s1: usize = mem.stack(48, 4)
    let st_wa: usize = mem.stack(48, 4)
    let st_wb: usize = mem.stack(48, 4)
    let st_dep: usize = mem.stack(48, 4)
    let w0: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W0)
    let w1: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W1)
    let u0: f32 = mem.load_f32(curve + layout.PBRT_CURVE_U_MIN)
    let u1: f32 = mem.load_f32(curve + layout.PBRT_CURVE_U_MAX)
    let wa: f32 = curve_lerp(u0, w0, w1)
    let wb: f32 = curve_lerp(u1, w0, w1)
    let n2_4: rec.F32x4 = splat4(-2.0 as f32)
    let p0xy: rec.F32x4 = vec.swizzle_f32x4_0_1_4_5(rx, ry)
    let p1xy: rec.F32x4 = vec.swizzle_f32x4_1_2_5_6(rx, ry)
    let p2xy: rec.F32x4 = vec.swizzle_f32x4_2_3_6_7(rx, ry)
    let axy: rec.F32x4 = ffi.fabs_v4f32(vec.fadd_f32x4(vec.fadd_f32x4(p0xy, vec.fmul_f32x4(n2_4, p1xy)), p2xy))
    let p0z: rec.F32x4 = vec.swizzle_f32x4_0_1_0_1(rz, rec.zero_f32x4())
    let p1z: rec.F32x4 = vec.swizzle_f32x4_1_2_1_2(rz, rec.zero_f32x4())
    let p2z: rec.F32x4 = vec.swizzle_f32x4_2_3_2_3(rz, rec.zero_f32x4())
    let azv: rec.F32x4 = ffi.fabs_v4f32(vec.fadd_f32x4(vec.fadd_f32x4(p0z, vec.fmul_f32x4(n2_4, p1z)), p2z))
    let mall: rec.F32x4 = vmax4(axy, azv)
    let L0: f32 = hmax4(mall)
    let width: f32 = fmax_s(w0, w1)
    let den: f32 = (width * 0.05 as f32) * 8.0 as f32
    let arg: f32 = (L0 * 8.485281 as f32) / den
    var max_depth: i32 = 0
    if arg > 1.0 as f32 {
        let bits: i32 = mem.f32_bits(arg) as i32
        let e_raw: i32 = (bits as u32 >> 23 as u32) as i32 - 127
        let r0_d: i32 = (e_raw + ((bits & 8388607) >= 3474675) as i32) >> 1
        let c0_d: i32 = if r0_d < 0 { 0 } else { r0_d }
        let md_c: i32 = if c0_d > 10 { 10 } else { c0_d }
        max_depth = md_c
    } else {
        max_depth = 0
    }
    let kind: i32 = mem.load_i32(curve + layout.PBRT_CURVE_CURVE_TYPE)
    let is_rib: bool = (kind & 3) == 2
    let is_shadow: bool = out_t == 0
    var sp: i32 = 0
    var cx: rec.F32x4 = rx
    var cy: rec.F32x4 = ry
    var cz: rec.F32x4 = rz
    var s0: f32 = u0
    var s1: f32 = u1
    var w_a: f32 = wa
    var w_b: f32 = wb
    var dep: i32 = max_depth
    var tmax_cur: f32 = tmax_in
    var hit_any: i32 = 0
    var best_s: f32 = 0.0 as f32
    var best_v: f32 = 0.0 as f32
    var best_hw: f32 = 0.0 as f32
    var best_nhit: rec.Vec3f = rec.zero_vec3f()
    var tmax_pop: f32 = 0.0
    var hit_pop: i32 = 0
    var bs_pop: f32 = 0.0
    var bv_pop: f32 = 0.0
    var bhw_pop: f32 = 0.0
    var bnh_pop: rec.Vec3f = rec.zero_vec3f()
    var exit_node_eval: i32 = 0
    loop {
        if dep > 0 {
            let px: rec.V4Pair = subdiv_v4(cx)
            let py: rec.V4Pair = subdiv_v4(cy)
            let pz: rec.V4Pair = subdiv_v4(cz)
            let lx: rec.F32x4 = px.lo
            let rx_s: rec.F32x4 = px.hi
            let ly: rec.F32x4 = py.lo
            let ry_s: rec.F32x4 = py.hi
            let lz: rec.F32x4 = pz.lo
            let rz_s: rec.F32x4 = pz.hi
            let smid: f32 = (s0 + s1) * 0.5 as f32
            let wmid: f32 = curve_lerp(smid, w0, w1)
            let dm1: i32 = dep - 1
            let wm0: f32 = fmax_s(w_a, wmid)
            let hw0: f32 = wm0 * 0.5 as f32
            let wm1: f32 = fmax_s(wmid, w_b)
            let hw1: f32 = wm1 * 0.5 as f32
            let ov0: bool = cp4_overlaps_ray_v4(lx, ly, lz, hw0, ray_len, ray_scale, tmax_in)
            let ov1: bool = cp4_overlaps_ray_v4(rx_s, ry_s, rz_s, hw1, ray_len, ray_scale, tmax_in)
            if ov0 {
                var sp_sub: i32 = 0
                if ov1 {
                    let sp64: i64 = sp as u32 as i64
                    codec.write_f32x4(st_x + sp64 as usize * 16, rx_s)
                    codec.write_f32x4(st_y + sp64 as usize * 16, ry_s)
                    codec.write_f32x4(st_z + sp64 as usize * 16, rz_s)
                    mem.store_f32(st_s0 + sp64 as usize * 4, smid)
                    mem.store_f32(st_s1 + sp64 as usize * 4, s1)
                    mem.store_f32(st_wa + sp64 as usize * 4, wmid)
                    mem.store_f32(st_wb + sp64 as usize * 4, w_b)
                    mem.store_i32(st_dep + sp64 as usize * 4, dm1)
                    let sp_inc: i32 = sp + 1
                    sp_sub = sp_inc
                } else {
                    sp_sub = sp
                }
                sp = sp_sub
                cx = lx
                cy = ly
                cz = lz
                s1 = smid
                w_b = wmid
                dep = dm1
                continue
            }
            if ov1 {
                let sp_sub1: i32 = sp + 0
                sp = sp_sub1
                cx = rx_s
                cy = ry_s
                cz = rz_s
                s0 = smid
                w_a = wmid
                dep = dm1
                continue
            }
            tmax_pop = tmax_cur
            hit_pop = hit_any
            bs_pop = best_s
            bv_pop = best_v
            bhw_pop = best_hw
            bnh_pop = best_nhit
        } else {
            // Leave axial distances in object units while scaling the width
            // and transverse coordinates together before forming products.
            let span = hmax4(vmax4(ffi.fabs_v4f32(cx), ffi.fabs_v4f32(cy)))
            let plane_scale = intersection.geometry_scale(fmax_s(width, span))
            var px_leaf = cx
            var py_leaf = cy
            if plane_scale != 1.0 {
                let scales = splat4(plane_scale)
                px_leaf = vec.fdiv_f32x4(cx, scales)
                py_leaf = vec.fdiv_f32x4(cy, scales)
            }
            let c0x = px_leaf.x
            let c1x = px_leaf.y
            let c2x = px_leaf.z
            let c3x = px_leaf.w
            let c0y = py_leaf.x
            let c1y = py_leaf.y
            let c2y = py_leaf.z
            let c3y = py_leaf.w
            let dy0: f32 = c1y - c0y
            let nc0y: f32 = -c0y
            let dx0_e: f32 = c0x - c1x
            let e0a: f32 = dy0 * nc0y
            if !((e0a + (c0x * dx0_e)) >= 0.0 as f32) {
                tmax_pop = tmax_cur
                hit_pop = hit_any
                bs_pop = best_s
                bv_pop = best_v
                bhw_pop = best_hw
                bnh_pop = best_nhit
            } else {
                let dy1: f32 = c2y - c3y
                let nc3y: f32 = -c3y
                let dx1_e: f32 = c3x - c2x
                let e1a: f32 = dy1 * nc3y
                if !((e1a + (c3x * dx1_e)) >= 0.0 as f32) {
                    tmax_pop = tmax_cur
                    hit_pop = hit_any
                    bs_pop = best_s
                    bv_pop = best_v
                    bhw_pop = best_hw
                    bnh_pop = best_nhit
                } else {
                    let sx: f32 = c3x - c0x
                    let sy: f32 = c3y - c0y
                    let sx2: f32 = sx * sx
                    let denom: f32 = sx2 + (sy * sy)
                    if !(denom > 0.0 as f32) {
                        tmax_pop = tmax_cur
                        hit_pop = hit_any
                        bs_pop = best_s
                        bv_pop = best_v
                        bhw_pop = best_hw
                        bnh_pop = best_nhit
                    } else {
                        let wn: f32 = float_bits.sum_of_products(-c0x, sx, nc0y, sy)
                        let w: f32 = wn / denom
                        let wc0: f32 = if w >= 0.0 as f32 { w } else { 0.0 as f32 }
                        let wc: f32 = if wc0 <= 1.0 as f32 { wc0 } else { 1.0 as f32 }
                        let s_raw: f32 = curve_lerp(w, s0, s1)
                        let s_hit: f32 = float_bits.clampf(s_raw, s0, s1)
                        let hw_raw: f32 = curve_lerp(s_hit, w0, w1)
                        var hit_w: f32 = 0.0
                        var nhit: rec.Vec3f = rec.zero_vec3f()
                        if is_rib {
                            let n0: rec.Vec3f = codec.read_vec3f(curve + layout.PBRT_CURVE_N0)
                            let n1: rec.Vec3f = codec.read_vec3f(curve + layout.PBRT_CURVE_N1)
                            let na: f32 = mem.load_f32(curve + layout.PBRT_CURVE_NORM_ANGLE)
                            let inv_sa: f32 = mem.load_f32(curve + layout.PBRT_CURVE_INV_SIN_NORM_ANGLE)
                            var nhit_r: rec.Vec3f = rec.zero_vec3f()
                            if na == 0.0 as f32 {
                                nhit_r = n0
                            } else {
                                let a0_s: f32 = (1.0 as f32 - s_hit) * na
                                let a1_s: f32 = s_hit * na
                                let s0_r: f32 = ffi.lml_sinf(a0_s)
                                let s1_r: f32 = ffi.lml_sinf(a1_s)
                                let s0_sc: f32 = s0_r * inv_sa
                                let s1_sc: f32 = s1_r * inv_sa
                                let rn0: rec.Vec3f = linalg_shims.vec3_scale(n0, s0_sc)
                                let rn1: rec.Vec3f = linalg_shims.vec3_scale(n1, s1_sc)
                                let rns: rec.Vec3f = linalg_shims.vec3_add(rn0, rn1)
                                nhit_r = rns
                            }
                            let cf_r: f32 = linalg_shims.abs_dot_normal(dir, nhit_r)
                            let hw_rib: f32 = hw_raw * (cf_r / ray_len)
                            hit_w = hw_rib
                            nhit = nhit_r
                        } else {
                            hit_w = hw_raw
                            nhit = rec.zero_vec3f()
                        }
                        let plane_width = hit_w / plane_scale
                        if !(plane_width > 0.0) {
                            tmax_pop = tmax_cur
                            hit_pop = hit_any
                            bs_pop = best_s
                            bv_pop = best_v
                            bhw_pop = best_hw
                            bnh_pop = best_nhit
                        } else {
                            let leaf0: rec.Vec3f = linalg_shims.vec3_make(c0x, c0y, cz.x)
                            let leaf1: rec.Vec3f = linalg_shims.vec3_make(c1x, c1y, cz.y)
                            let leaf2: rec.Vec3f = linalg_shims.vec3_make(c2x, c2y, cz.z)
                            let leaf3: rec.Vec3f = linalg_shims.vec3_make(c3x, c3y, cz.w)
                            let pc: rec.Vec3f = eval_cubic_deriv_vals(leaf0, leaf1, leaf2, leaf3, wc, leaf_d)
                            let pcx: f32 = pc.x
                            let pcy: f32 = pc.y
                            let pcx2: f32 = pcx * pcx
                            let dist2: f32 = pcx2 + (pcy * pcy)
                            if !(dist2 <= ((plane_width * plane_width) * 0.25 as f32)) {
                                tmax_pop = tmax_cur
                                hit_pop = hit_any
                                bs_pop = best_s
                                bv_pop = best_v
                                bhw_pop = best_hw
                                bnh_pop = best_nhit
                            } else {
                                let pcz: f32 = pc.z
                                let t_hit: f32 = pcz / ray_len
                                let z_lt0: bool = !(pcz >= 0.0 as f32)
                                if z_lt0 || !(t_hit / ray_scale <= tmax_in) {
                                    tmax_pop = tmax_cur
                                    hit_pop = hit_any
                                    bs_pop = best_s
                                    bv_pop = best_v
                                    bhw_pop = best_hw
                                    bnh_pop = best_nhit
                                } else {
                                    if is_shadow {
                                        exit_node_eval = 0
                                        break
                                    }
                                    if hit_any != 0 && !(t_hit <= tmax_cur) {
                                        tmax_pop = tmax_cur
                                        hit_pop = hit_any
                                        bs_pop = best_s
                                        bv_pop = best_v
                                        bhw_pop = best_hw
                                        bnh_pop = best_nhit
                                    } else {
                                        let dp: rec.Vec3f = codec.read_vec3f(leaf_d)
                                        let dist: f32 = ffi.sqrt_f32(dist2)
                                        let ef0: f32 = dp.x * -pcy
                                        let ef: f32 = ef0 + (pcx * dp.y)
                                        let dw_r: f32 = dist / plane_width
                                        let v_pos: f32 = 0.5 as f32 + dw_r
                                        let v_neg: f32 = 0.5 as f32 - dw_r
                                        let v_hit: f32 = if ef > 0.0 as f32 { v_pos } else { v_neg }
                                        tmax_pop = t_hit
                                        hit_pop = 1
                                        bs_pop = s_hit
                                        bv_pop = v_hit
                                        bhw_pop = hit_w
                                        bnh_pop = nhit
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        if sp <= 0 {
            exit_node_eval = 1
            break
        }
        let sp_pop: i32 = sp - 1
        let sp_p64: i64 = sp_pop as u32 as i64
        let pop_x: rec.F32x4 = codec.read_f32x4(st_x + sp_p64 as usize * 16)
        let pop_y: rec.F32x4 = codec.read_f32x4(st_y + sp_p64 as usize * 16)
        let pop_z: rec.F32x4 = codec.read_f32x4(st_z + sp_p64 as usize * 16)
        let pop_s0: f32 = mem.load_f32(st_s0 + sp_p64 as usize * 4)
        let pop_s1: f32 = mem.load_f32(st_s1 + sp_p64 as usize * 4)
        let pop_wa: f32 = mem.load_f32(st_wa + sp_p64 as usize * 4)
        let pop_wb: f32 = mem.load_f32(st_wb + sp_p64 as usize * 4)
        let pop_dep: i32 = mem.load_i32(st_dep + sp_p64 as usize * 4)
        sp = sp_pop
        cx = pop_x
        cy = pop_y
        cz = pop_z
        s0 = pop_s0
        s1 = pop_s1
        w_a = pop_wa
        w_b = pop_wb
        dep = pop_dep
        tmax_cur = tmax_pop
        hit_any = hit_pop
        best_s = bs_pop
        best_v = bv_pop
        best_hw = bhw_pop
        best_nhit = bnh_pop
    }
    if exit_node_eval == 0 {
        return 1
    }
    if hit_pop == 0 {
        return 0
    }
    // Preserve the local winner for evaluating the shifted, scaled ray.
    mem.store_f32(out_local, tmax_pop)
    mem.store_f32(out_t, linalg_shims.restore_ray_parameter(tmax_pop / ray_scale, offset))
    mem.store_f32(out_s, bs_pop)
    mem.store_f32(out_v, bv_pop)
    mem.store_f32(out_hw, bhw_pop)
    codec.write_vec3f(out_nhit, bnh_pop)
    return 1
}

fn curve_extent(v: rec.Vec3f) -> f32 {
    return fmax_s(fmax_s(ffi.fabs_f32(v.x), ffi.fabs_f32(v.y)), ffi.fabs_f32(v.z))
}

fn curve_divide(v: rec.Vec3f, scale: f32) -> rec.Vec3f {
    if scale == 1.0 {
        return v
    }
    return rec.Vec3f { x: v.x / scale, y: v.y / scale, z: v.z / scale }
}

// Project the actual sub-curve (not the parent chord) with v4 LookAt.
// Direct callers without a transform still need the identity ray offset.
fn curve_frame(curve: usize, ro: rec.Vec3f, rd: rec.Vec3f, origin: usize, direction: usize, seg: usize, frame: usize, out_offset: usize) -> f32 {
    let unused: usize = mem.stack(4, 4)
    let fbx: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let fby: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let xf: usize = mem.load_usize(curve + layout.PBRT_CURVE_TRANSFORM)
    let identity: bool = xf == 0
    let matrix: usize = if identity { data.curve_identity() } else { xf + 64 }
    let offset = linalg_shims.mat4_apply_ray_offset(matrix, ro, rd, 0.0, origin, direction, unused)
    mem.store_f32(out_offset, offset)
    let o: rec.Vec3f = codec.read_vec3f(origin)
    // Keep the same segment when the squared length cannot be represented.
    let raw_d = codec.read_vec3f(direction)
    let len_sq = linalg_shims.vec3_len_sq(raw_d)
    var scale: f32 = 1.0
    if len_sq < mem.f32_from_bits(0x800000) || !(len_sq < mem.f32_from_bits(0x7f800000)) {
        scale = curve_extent(raw_d)
        if !(scale > 0.0 && scale < mem.f32_from_bits(0x7f800000)) {
            return 0.0
        }
    }
    let d = curve_divide(raw_d, scale)
    codec.write_vec3f(direction, d)
    let a: f32 = mem.load_f32(curve + layout.PBRT_CURVE_U_MIN)
    let b: f32 = mem.load_f32(curve + layout.PBRT_CURVE_U_MAX)
    cubic_subseg(curve, a, b, seg)
    let p0: rec.Vec3f = codec.read_vec3f(seg)
    let p3: rec.Vec3f = codec.read_vec3f(seg + 3 as usize * layout.VEC3F_SIZE)
    let delta: rec.Vec3f = linalg_shims.vec3_sub(p3, p0)
    let dx: rec.Vec3f = intersection.cross_for_direction(d, delta)
    let len2: f32 = linalg_shims.vec3_len_sq(dx)
    var up: rec.Vec3f = rec.zero_vec3f()
    if len2 == 0.0 as f32 {
        linalg_shims.orthonormal_basis_from_unit_vector(intersection.normalize_interaction_direction(d), fbx, fby)
        let alt: rec.Vec3f = codec.read_vec3f(fbx)
        up = alt
    } else {
        up = dx
    }
    let look: rec.Vec3f = linalg_shims.vec3_add(o, d)
    // A unit step can disappear when added to a distant origin.
    if scale != 1.0 || (look.x == o.x && look.y == o.y && look.z == o.z) {
        var i: usize = 0
        while i < 4 {
            let addr = seg + i * layout.VEC3F_SIZE
            let point = codec.read_vec3f(addr)
            codec.write_vec3f(addr, linalg_shims.vec3_sub(point, o))
            i = i + 1
        }
        linalg_shims.xform_look_at(rec.zero_vec3f(), d, up, frame)
    } else {
        linalg_shims.xform_look_at(o, look, up, frame)
    }
    return scale
}

pub fn curve_intersect_hot(id: usize, base: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_t: usize, out_local: usize, out_s: usize, out_v: usize, out_hw: usize, out_nhit: usize) -> i32 {
    let tmp: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let idx: i32 = mem.load_i32(id)
    let curve: usize = curve_resolve(base, idx as u32 as i64, tmp)
    let hit: i32 = curve_intersect_raw(curve, ro, rd, tmax, out_t, out_local, out_s, out_v, out_hw, out_nhit)
    return hit
}

pub fn curve_intersect_raw(curve: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_t: usize, out_local: usize, out_s: usize, out_v: usize, out_hw: usize, out_nhit: usize) -> i32 {
    let origin: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let direction: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let seg: usize = mem.stack(48, 4)
    let frame: usize = mem.stack(128, 32)
    let offset_p = mem.stack(4, 4)
    let ray_scale = curve_frame(curve, ro, rd, origin, direction, seg, frame, offset_p)
    let d: rec.Vec3f = codec.read_vec3f(direction)
    let len_value: f32 = linalg_shims.vec3_len(d)
    let w0: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W0)
    let w1: f32 = mem.load_f32(curve + layout.PBRT_CURVE_W1)
    let width: f32 = fmax_s(w0, w1)
    let wide: bool = width > 0.0 as f32
    if !(ray_scale > 0.0 && wide && (len_value > 0.0 as f32)) {
        return 0
    }
    let b0: rec.Vec3f = codec.read_vec3f(seg)
    let p0: rec.Vec3f = linalg_shims.mat4_apply_point(frame, b0)
    let rx0: rec.F32x4 = rec.F32x4 { x: p0.x, y: 0.0, z: 0.0, w: 0.0 }
    let ry0: rec.F32x4 = rec.F32x4 { x: p0.y, y: 0.0, z: 0.0, w: 0.0 }
    let rz0: rec.F32x4 = rec.F32x4 { x: p0.z, y: 0.0, z: 0.0, w: 0.0 }
    let b1: rec.Vec3f = codec.read_vec3f(seg + layout.VEC3F_SIZE)
    let p1: rec.Vec3f = linalg_shims.mat4_apply_point(frame, b1)
    let rx1: rec.F32x4 = vec.with_f32x4_1(rx0, p1.x)
    let ry1: rec.F32x4 = vec.with_f32x4_1(ry0, p1.y)
    let rz1: rec.F32x4 = vec.with_f32x4_1(rz0, p1.z)
    let b2: rec.Vec3f = codec.read_vec3f(seg + 2 as usize * layout.VEC3F_SIZE)
    let p2: rec.Vec3f = linalg_shims.mat4_apply_point(frame, b2)
    let rx2: rec.F32x4 = vec.with_f32x4_2(rx1, p2.x)
    let ry2: rec.F32x4 = vec.with_f32x4_2(ry1, p2.y)
    let rz2: rec.F32x4 = vec.with_f32x4_2(rz1, p2.z)
    let b3: rec.Vec3f = codec.read_vec3f(seg + 3 as usize * layout.VEC3F_SIZE)
    let p3: rec.Vec3f = linalg_shims.mat4_apply_point(frame, b3)
    let rx3: rec.F32x4 = vec.with_f32x4_3(rx2, p3.x)
    let ry3: rec.F32x4 = vec.with_f32x4_3(ry2, p3.y)
    let rz3: rec.F32x4 = vec.with_f32x4_3(rz2, p3.z)
    let hw: f32 = width * 0.5 as f32
    let offset = mem.load_f32(offset_p)
    let limit = tmax - offset
    let overlap: bool = cp4_overlaps_ray_v4(rx3, ry3, rz3, hw, len_value, ray_scale, limit)
    if !overlap {
        return 0
    }
    let hit: i32 = curve_subdiv_hot(rx3, ry3, rz3, curve, d, len_value, limit, ray_scale, offset, out_t, out_local, out_s, out_v, out_hw, out_nhit)
    return hit
}

// Rotate dpdvPlane around dpduPlane. Match the separately rounded axis length
// and matrix products of v4 Rotate. The input lies in the xy plane.
fn curve_rotate_plane(theta: f32, axis: rec.Vec3f, v: rec.Vec3f) -> rec.Vec3f {
    let unit: rec.Vec3f = linalg_shims.vec3_normalize(axis)
    let x: f32 = unit.x
    let y: f32 = unit.y
    let z: f32 = unit.z
    let sc: rec.F32F32Result = materials.hair_sincos(theta * 0.017453292 as f32)
    let s: f32 = sc.a
    let c: f32 = sc.b
    let omc: f32 = 1.0 as f32 - c
    let xx: f32 = x * x
    let yy: f32 = y * y
    let xy: f32 = x * y
    let xz: f32 = x * z
    let yz: f32 = y * z
    let omxx: f32 = 1.0 as f32 - xx
    let omyy: f32 = 1.0 as f32 - yy
    let cx: f32 = omxx * c
    let cy: f32 = omyy * c
    let tx: f32 = xz * omc
    let ty: f32 = yz * omc
    let tz: f32 = xy * omc
    let sx: f32 = x * s
    let sy: f32 = y * s
    let sz: f32 = z * s
    let m00: f32 = xx + cx
    let m01: f32 = tz - sz
    let m10: f32 = tz + sz
    let m11: f32 = yy + cy
    let m20: f32 = tx - sy
    let m21: f32 = ty + sx
    let vx: f32 = v.x
    let vy: f32 = v.y
    let ax: f32 = m00 * vx
    let ay: f32 = m01 * vy
    let bx: f32 = m10 * vx
    let by: f32 = m11 * vy
    let dx: f32 = m20 * vx
    let dy: f32 = m21 * vy
    let rx: f32 = ax + ay
    let ry: f32 = bx + by
    let r: rec.Vec3f = linalg_shims.vec3_make(rx, ry, dx + dy)
    return r
}

// Deferred SurfaceInteraction construction (called AT MOST ONCE per ray on final winning curve.)
pub fn curve_fill_si(curve: usize, curve_id: i32, ro: rec.Vec3f, rd: rec.Vec3f, t_hit: f32, local_t: f32, u_hit: f32, v_hit: f32, hw_hit: f32, nhit: rec.Vec3f, out_si: usize) {
    let origin: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let direction: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let seg: usize = mem.stack(48, 4)
    let frame: usize = mem.stack(128, 32)
    let parent_du: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let offset_p = mem.stack(4, 4)
    let ray_scale = curve_frame(curve, ro, rd, origin, direction, seg, frame, offset_p)
    let o: rec.Vec3f = codec.read_vec3f(origin)
    let d: rec.Vec3f = codec.read_vec3f(direction)
    let xf: usize = mem.load_usize(curve + layout.PBRT_CURVE_TRANSFORM)
    let q0: rec.Vec3f = codec.read_vec3f(curve)
    let q1: rec.Vec3f = codec.read_vec3f(curve + layout.VEC3F_SIZE)
    let q2: rec.Vec3f = codec.read_vec3f(curve + 2 as usize * layout.VEC3F_SIZE)
    let q3: rec.Vec3f = codec.read_vec3f(curve + 3 as usize * layout.VEC3F_SIZE)
    eval_cubic_deriv_vals(q0, q1, q2, q3, u_hit, parent_du)
    let du: rec.Vec3f = codec.read_vec3f(parent_du)
    let tangent = curve_divide(du, intersection.geometry_scale(curve_extent(du)))
    let type_value: i32 = mem.load_i32(curve + layout.PBRT_CURVE_CURVE_TYPE)
    let kind: i32 = type_value & 3
    var dv: rec.Vec3f = rec.zero_vec3f()
    if kind == 2 {
        let nr: rec.Vec3f = linalg_shims.vec3_cross(nhit, tangent)
        let nr1: rec.Vec3f = intersection.normalize_interaction_direction(nr)
        let vr: rec.Vec3f = linalg_shims.vec3_scale(nr1, hw_hit)
        dv = vr
    } else {
        let dx: rec.Vec3f = linalg_shims.mat4_apply_vec(frame, tangent)
        let perp: rec.Vec3f = linalg_shims.vec3_make(-dx.y, dx.x, 0.0 as f32)
        let perp1: rec.Vec3f = intersection.normalize_interaction_direction(perp)
        let v0: rec.Vec3f = linalg_shims.vec3_scale(perp1, hw_hit)
        var v: rec.Vec3f = rec.zero_vec3f()
        if kind == 1 {
            let theta: f32 = curve_lerp(v_hit, -90.0 as f32, 90.0 as f32)
            let vrot: rec.Vec3f = curve_rotate_plane(theta, dx, v0)
            v = vrot
        } else {
            v = v0
        }
        let vf: rec.Vec3f = linalg_shims.mat4_apply_vec(frame + 64, v)
        dv = vf
    }
    let cross: rec.Vec3f = intersection.cross_for_direction(du, dv)
    let n_raw: rec.Vec3f = intersection.normalize_interaction_direction(cross)
    let mat_id: i32 = mem.load_i32(curve + layout.PBRT_CURVE_MAT_ID)
    let al_id: i32 = mem.load_i32(curve + layout.PBRT_CURVE_AREA_LIGHT_ID)
    let rev: i32 = mem.load_i32(curve + layout.PBRT_CURVE_REVERSE_ORIENT)
    let in_med: i32 = mem.load_i32(curve + layout.PBRT_CURVE_INSIDE_MED_ID)
    let out_med: i32 = mem.load_i32(curve + layout.PBRT_CURVE_OUTSIDE_MED_ID)
    let do_rev: bool = rev != 0
    let n_neg: rec.Vec3f = linalg_shims.vec3_neg(n_raw)
    let n: rec.Vec3f = if do_rev { n_neg } else { n_raw }
    let dt: rec.Vec3f = linalg_shims.vec3_scale(d, local_t)
    let point: rec.Vec3f = linalg_shims.vec3_add(o, dt)
    let radius: rec.Vec3f = linalg_shims.vec3_make(hw_hit, hw_hit, hw_hit)
    let obj: rec.Vec3fVec3fResult = linalg_shims.point_bounds(point, radius)
    let neg: rec.Vec3f = linalg_shims.vec3_neg(d)
    let unit: rec.Vec3f = intersection.normalize_interaction_direction(neg)
    let matrix: usize = if xf == 0 { data.curve_identity() } else { xf }
    let render: rec.Vec3fVec3fResult = shapes.transform_hit_bounds(matrix, obj.a, obj.b)
    let nw0: rec.Vec3f = linalg_shims.xform_apply_normal(matrix, n)
    let n_fin: rec.Vec3f = intersection.normalize_interaction_direction(nw0)
    let ww0: rec.Vec3f = linalg_shims.mat4_apply_vec(matrix, unit)
    let wo: rec.Vec3f = intersection.normalize_interaction_direction(ww0)
    let dpdu: rec.Vec3f = linalg_shims.mat4_apply_vec(matrix, du)
    let dpdv: rec.Vec3f = linalg_shims.mat4_apply_vec(matrix, dv)
    let uv0: rec.Vec2f = rec.Vec2f { x: u_hit, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(uv0, v_hit)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_P, render.a)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_ERROR, render.b)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_WO, wo)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_NORMAL, n_fin)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_NORMAL, n_fin)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDU, dpdu)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDV, dpdv)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDU, dpdu)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDV, dpdv)
    codec.write_vec2f(out_si + layout.SURFACE_INTERACTION_UV, uv)
    mem.store_f32(out_si + layout.SURFACE_INTERACTION_T, t_hit)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MATERIAL, mat_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_LIGHT, al_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_MESH, -2)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_FACE, curve_id)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_INSIDE, in_med)
    mem.store_i32(out_si + layout.SURFACE_INTERACTION_OUTSIDE, out_med)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDU, rec.zero_vec3f())
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DNDV, rec.zero_vec3f())
}

pub fn curve_intersect(curve: usize, curve_id: i32, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_si: usize) -> i32 {
    let local_p = mem.stack(4, 4)
    let t_a: usize = mem.stack(4, 4)
    let s_a: usize = mem.stack(4, 4)
    let v_a: usize = mem.stack(4, 4)
    let hw_a: usize = mem.stack(4, 4)
    let nh_a: usize = mem.stack(layout.VEC3F_SIZE, 4)
    if !(tmax > 0.0 as f32) {
        return 0
    }
    if out_si == 0 {
        let rs: i32 = curve_intersect_raw(curve, ro, rd, tmax, 0, 0, 0, 0, 0, 0)
        return rs
    }
    let rh: i32 = curve_intersect_raw(curve, ro, rd, tmax, t_a, local_p, s_a, v_a, hw_a, nh_a)
    if rh == 0 {
        return 0
    }
    let th: f32 = mem.load_f32(t_a)
    let sh: f32 = mem.load_f32(s_a)
    let vh: f32 = mem.load_f32(v_a)
    let hwh: f32 = mem.load_f32(hw_a)
    let nh: rec.Vec3f = codec.read_vec3f(nh_a)
    curve_fill_si(curve, curve_id, ro, rd, th, mem.load_f32(local_p), sh, vh, hwh, nh, out_si)
    return 1
}

pub fn curve_intersect_p(curve: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> i32 {
    if !(tmax > 0.0 as f32) {
        return 0
    }
    let r: i32 = curve_intersect_raw(curve, ro, rd, tmax, 0, 0, 0, 0, 0, 0)
    return r
}
