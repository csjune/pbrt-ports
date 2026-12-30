use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims
use render.order
use std.native as mem

fn left_shift3(x0: i32) -> i32 {
    let x1: i32 = if x0 == 1024 { 1023 } else { x0 }
    let a2: i32 = (x1 | (x1 << 16)) & 50331903
    let b2: i32 = (a2 | (a2 << 8)) & 50393103
    let c2: i32 = (b2 | (b2 << 4)) & 51130563
    return (c2 | (c2 << 2)) & 153391689
}

fn encode_morton3(x: f32, y: f32, z: f32) -> i32 {
    let cx0: f32 = if x >= 0.0 as f32 { x } else { 0.0 as f32 }
    let cx: f32 = if cx0 <= 1.0 as f32 { cx0 } else { 1.0 as f32 }
    let cy0: f32 = if y >= 0.0 as f32 { y } else { 0.0 as f32 }
    let cy: f32 = if cy0 <= 1.0 as f32 { cy0 } else { 1.0 as f32 }
    let cz0: f32 = if z >= 0.0 as f32 { z } else { 0.0 as f32 }
    let cz: f32 = if cz0 <= 1.0 as f32 { cz0 } else { 1.0 as f32 }
    let sx: f32 = cx * 1024.0 as f32
    let sy: f32 = cy * 1024.0 as f32
    let sz: f32 = cz * 1024.0 as f32
    let lx: i32 = left_shift3(sx as i32)
    let ly: i32 = left_shift3(sy as i32)
    let lz: i32 = left_shift3(sz as i32)
    let lz2: i32 = lz << 2
    return (lz2 | (ly << 1)) | lx
}

fn v3_ax(v: rec.Vec3f, ax: i32) -> f32 {
    let is0: bool = ax == 0
    let r12: f32 = if ax == 1 { v.y } else { v.z }
    let r: f32 = if is0 { v.x } else { r12 }
    return r
}

fn radix_sort_morton(arr: usize, n: i32) -> i32 {
    let counts: usize = mem.stack(4096, 16)
    let offsets: usize = mem.stack(4096, 16)
    if n <= 1 {
        return 1
    }
    let bytes: i64 = n as i64 * layout.MORTON_PRIM_SIZE as i64
    let tmp: usize = ffi.lml_alloc_zero_with_hugepage_hint(bytes)
    if tmp == 0 {
        return 0
    }
    var pass: i32 = 0
    while !(pass >= 3) {
        let is_odd: bool = (pass & 1) != 0
        let in_p: usize = if is_odd { tmp } else { arr }
        let out_p: usize = if is_odd { arr } else { tmp }
        let shift: i32 = pass * 10
        var zi: i32 = 0
        var ci: i32 = 0
        loop {
            mem.store_i32(counts + zi as i64 as usize * 4, 0)
            let zi1: i32 = zi + 1
            if zi1 < 1024 {
                zi = zi1
                continue
            }
            ci = 0
            break
        }
        var pi: i32 = 0
        var sum: i32 = 0
        loop {
            let mcp: usize = (in_p + ci as i64 as usize * layout.MORTON_PRIM_SIZE) + layout.MORTON_PRIM_PRIMITIVE
            let mc: i32 = mem.load_i32(mcp)
            let bk64: i64 = ((mc as u32 >> shift as u32) as i32 & 1023) as u32 as i64
            let bp: usize = counts + bk64 as usize * 4
            let bv: i32 = mem.load_i32(bp)
            mem.store_i32(bp, bv + 1)
            let ci1: i32 = ci + 1
            if ci1 < n {
                ci = ci1
                continue
            }
            pi = 0
            sum = 0
            break
        }
        var si: i32 = 0
        loop {
            let pi64: i64 = pi as i64
            mem.store_i32(offsets + pi64 as usize * 4, sum)
            let cv2: i32 = mem.load_i32(counts + pi64 as usize * 4)
            let sum1: i32 = sum + cv2
            let pi1: i32 = pi + 1
            if !(pi1 < 1024) {
                si = 0
                break
            }
            pi = pi1
            sum = sum1
        }
        loop {
            let smp: usize = in_p + si as i64 as usize * layout.MORTON_PRIM_SIZE
            let smc: i32 = mem.load_i32(smp + layout.MORTON_PRIM_PRIMITIVE)
            let sbk64: i64 = ((smc as u32 >> shift as u32) as i32 & 1023) as u32 as i64
            let sop: usize = offsets + sbk64 as usize * 4
            let dst_i: i32 = mem.load_i32(sop)
            mem.store_i32(sop, dst_i + 1)
            let mv: rec.MortonPrim = codec.read_morton_prim(smp)
            codec.write_morton_prim(out_p + dst_i as i64 as usize * layout.MORTON_PRIM_SIZE, mv)
            let si1: i32 = si + 1
            if !(si1 < n) {
                break
            }
            si = si1
        }
        let pass1: i32 = pass + 1
        pass = pass1
    }
    mem.copy(arr, tmp, bytes as usize)
    ffi.lml_free(tmp)
    return 1
}

fn hlbvh_build_rec(mprims: usize, start: i32, end: i32, bit: i32, nodes: usize, node_cnt_p: usize, ordered: usize, ord_cnt_p: usize, cap: i32) -> i32 {
    let nidx: i32 = mem.load_i32(node_cnt_p)
    mem.store_i32(node_cnt_p, nidx + 1)
    let node: usize = nodes + nidx as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
    let cnt: i32 = end - start
    let empty_b: rec.Bounds3f = linalg_shims.bounds3_empty()
    var bi: i32 = start
    var b_acc: rec.Bounds3f = empty_b
    var b_acc1: rec.Bounds3f = rec.zero_bounds3f()
    loop {
        let bp: usize = (mprims + bi as i64 as usize * layout.MORTON_PRIM_SIZE) + layout.MORTON_PRIM_BOUNDS
        let pb: rec.Bounds3f = codec.read_bounds3f(bp)
        b_acc1 = linalg_shims.bounds3_union_box(b_acc, pb)
        let bi1: i32 = bi + 1
        if !(bi1 < end) {
            break
        }
        bi = bi1
        b_acc = b_acc1
    }
    codec.write_bounds3f(node + layout.LINEAR_BVH_NODE_BOUNDS, b_acc1)
    if cnt == 1 || cnt < cap {
        let first_o: i32 = mem.load_i32(ord_cnt_p)
        var li: i32 = start
        var oi: i32 = first_o
        var oi1: i32 = 0
        loop {
            let lmp: usize = mprims + li as i64 as usize * layout.MORTON_PRIM_SIZE
            let lmid: i32 = mem.load_i32(lmp + layout.MORTON_PRIM_MORTON)
            let lpid: i32 = mem.load_i32(lmp + layout.MORTON_PRIM_OFFSET)
            let op: usize = ordered + oi as i64 as usize * layout.BVH_PRIM_REF_SIZE
            mem.store_i32(op + layout.BVH_PRIM_REF_MESH_ID, lmid)
            mem.store_i32(op + layout.BVH_PRIM_REF_TRIANGLE_ID, lpid)
            let li1: i32 = li + 1
            oi1 = oi + 1
            if !(li1 < end) {
                break
            }
            li = li1
            oi = oi1
        }
        mem.store_i32(ord_cnt_p, oi1)
        mem.store_i32(node + layout.LINEAR_BVH_NODE_OFFSET, first_o)
        mem.store_i16(node + layout.LINEAR_BVH_NODE_COUNT, cnt as i16)
        mem.store_u8(node + layout.LINEAR_BVH_NODE_AXIS, 0)
        return nidx
    }
    var visit_median_split: bool = false
    var split: i32 = 0
    var next_bit: i32 = 0
    var ax: i32 = 0
    if bit < 0 {
        visit_median_split = true
    } else {
        let em1: i32 = end - 1
        let mc_s: i32 = mem.load_i32(mprims + start as i64 as usize * layout.MORTON_PRIM_SIZE)
        let mc_e: i32 = mem.load_i32(mprims + em1 as i64 as usize * layout.MORTON_PRIM_SIZE)
        var bcur: i32 = bit
        var exit_bit_scan: i32 = 0
        var mask: i32 = 0
        var ms: i32 = 0
        loop {
            if bcur < 0 {
                exit_bit_scan = 0
                break
            }
            mask = 1 << bcur
            ms = mc_s & mask
            if ms != (mc_e & mask) {
                exit_bit_scan = 1
                break
            }
            let bnext: i32 = bcur - 1
            bcur = bnext
        }
        if exit_bit_scan == 0 {
            visit_median_split = true
        } else {
            var lo: i32 = start
            var hi: i32 = em1
            var lo_n: i32 = 0
            loop {
                let mid: i32 = lo + ((hi - lo) >> 1)
                let mcm: i32 = mem.load_i32(mprims + mid as i64 as usize * layout.MORTON_PRIM_SIZE)
                let same: bool = (mcm & mask) == ms
                lo_n = if same { mid } else { lo }
                let hi_n: i32 = if same { hi } else { mid }
                if !((hi_n - lo_n) > 1) {
                    break
                }
                lo = lo_n
                hi = hi_n
            }
            let split_bs: i32 = lo_n + 1
            let nb_bs: i32 = bcur - 1
            let ax_bs: i32 = bcur % 3
            split = split_bs
            next_bit = nb_bs
            ax = ax_bs
        }
    }
    if visit_median_split {
        let split_m: i32 = start + (cnt >> 1)
        let ax_m: i32 = linalg_shims.bounds3_longest_axis(b_acc1)
        split = split_m
        next_bit = -1
        ax = ax_m
    }
    hlbvh_build_rec(mprims, start, split, next_bit, nodes, node_cnt_p, ordered, ord_cnt_p, cap)
    let right: i32 = hlbvh_build_rec(mprims, split, end, next_bit, nodes, node_cnt_p, ordered, ord_cnt_p, cap)
    mem.store_i32(node + layout.LINEAR_BVH_NODE_OFFSET, right)
    mem.store_i16(node + layout.LINEAR_BVH_NODE_COUNT, 0)
    mem.store_u8(node + layout.LINEAR_BVH_NODE_AXIS, ax as u8)
    return nidx
}

// Each accelerator consumes the same validated, transformed primitives.
// The fourth components of the bounds contain the mesh and primitive IDs.
fn build_box(prim: usize) -> rec.Bounds3f {
    return rec.Bounds3f {
        lo: codec.read_vec3f(prim + layout.BVH_BUILD_PRIM_PMIN_MID),
        hi: codec.read_vec3f(prim + layout.BVH_BUILD_PRIM_PMAX_TID)
    }
}

fn build_mid(prim: usize) -> i32 {
    return mem.load_i32(prim + layout.BVH_BUILD_PRIM_PMIN_MID + layout.VEC3F_SIZE)
}

fn build_tid(prim: usize) -> i32 {
    return mem.load_i32(prim + layout.BVH_BUILD_PRIM_PMAX_TID + layout.VEC3F_SIZE)
}

fn morton_offset(x: f32, low: f32, high: f32) -> f32 {
    if !(high > low) { return 0.0 as f32 }
    return (x - low) / (high - low)
}

pub fn build_hlbvh(prims: usize, count: i32, nodes: usize, ordered: usize, settings: usize) -> i32 {
    let node_count: usize = mem.stack(4, 4)
    let ordered_count: usize = mem.stack(4, 4)
    let mprims: usize = ffi.lml_alloc(count as i64 * layout.MORTON_PRIM_SIZE as i64)
    if mprims == 0 { return 0 }
    var box: rec.Bounds3f = linalg_shims.bounds3_empty()
    var i: i32 = 0
    while i < count {
        let prim: usize = prims + i as usize * layout.BVH_BUILD_PRIM_SIZE
        let bounds: rec.Bounds3f = build_box(prim)
        let half: f32 = 0.5
        let center: rec.Vec3f = linalg_shims.vec3_add(linalg_shims.vec3_scale(bounds.lo, half), linalg_shims.vec3_scale(bounds.hi, half))
        let dest: usize = mprims + i as usize * layout.MORTON_PRIM_SIZE
        mem.store_i32(dest + layout.MORTON_PRIM_MORTON, build_mid(prim))
        mem.store_i32(dest + layout.MORTON_PRIM_OFFSET, build_tid(prim))
        codec.write_bounds3f(dest + layout.MORTON_PRIM_BOUNDS, bounds)
        codec.write_vec3f(dest + layout.MORTON_PRIM_CENTROID, center)
        box = linalg_shims.bounds3_union_pt(box, center)
        i = i + 1
    }
    i = 0
    while i < count {
        let dest: usize = mprims + i as usize * layout.MORTON_PRIM_SIZE
        let c: rec.Vec3f = codec.read_vec3f(dest + layout.MORTON_PRIM_CENTROID)
        let x: f32 = morton_offset(c.x, box.lo.x, box.hi.x)
        let y: f32 = morton_offset(c.y, box.lo.y, box.hi.y)
        let z: f32 = morton_offset(c.z, box.lo.z, box.hi.z)
        mem.store_i32(dest, encode_morton3(x, y, z))
        i = i + 1
    }
    if radix_sort_morton(mprims, count) == 0 {
        ffi.lml_free(mprims)
        return 0
    }
    let limit: i32 = if settings == 0 { 4 } else { mem.load_i32(settings) }
    let cap: i32 = if limit <= 0 { 4 } else { if limit > 255 { 255 } else { limit } }
    mem.store_i32(node_count, 0)
    mem.store_i32(ordered_count, 0)
    hlbvh_build_rec(mprims, 0, count, 29, nodes, node_count, ordered, ordered_count, cap)
    ffi.lml_free(mprims)
    return mem.load_i32(node_count)
}

fn kd_alloc_node(kd: usize) -> i32 {
    let np: usize = kd + layout.KD_TREE_NODES
    let cntp: usize = kd + layout.KD_TREE_N_NODES
    let capp: usize = kd + layout.KD_TREE_CAP_NODES
    let cnt: i32 = mem.load_i32(cntp)
    let cap: i32 = mem.load_i32(capp)
    if cnt >= cap {
        if cap >= 268435456 {
            return -1
        }
        let ncap0: i32 = cap * 2
        let ncap: i32 = if cap <= 0 { 1024 } else { ncap0 }
        let nmem: usize = ffi.lml_alloc_zero_with_hugepage_hint(ncap as i64 * layout.KD_NODE_SIZE as i64)
        if nmem == 0 {
            return -1
        }
        let old: usize = mem.load_usize(np)
        if old != 0 {
            mem.copy(nmem, old, (cnt as i64 * layout.KD_NODE_SIZE as i64) as usize)
            ffi.lml_free(old)
        }
        mem.store_usize(np, nmem)
        mem.store_i32(capp, ncap)
    }
    mem.store_i32(cntp, cnt + 1)
    return cnt
}

fn kd_push_indices(kd: usize, ids: usize, count: i32) -> i32 {
    let ap: usize = kd + layout.KD_TREE_PRIM_INDICES
    let cntp: usize = kd + layout.KD_TREE_N_INDICES
    let capp: usize = kd + layout.KD_TREE_CAP_INDICES
    let cnt: i32 = mem.load_i32(cntp)
    let cap: i32 = mem.load_i32(capp)
    let need_n64: i64 = cnt as i64 + count as i64
    if need_n64 > 536870912 {
        return -1
    }
    let need_n: i32 = need_n64 as i32
    if need_n > cap {
        let dbl64: i64 = cap as i64 << 1
        let c0_64: i64 = if cap <= 0 { 1024 } else { dbl64 }
        let ncap64_0: i64 = if c0_64 < need_n64 { need_n64 } else { c0_64 }
        let ncap64: i64 = if ncap64_0 > 536870912 { 536870912 } else { ncap64_0 }
        let ncap: i32 = ncap64 as i32
        let nmem: usize = ffi.lml_alloc_zero_with_hugepage_hint(ncap64 << 2)
        if nmem == 0 {
            return -1
        }
        let old: usize = mem.load_usize(ap)
        if old != 0 {
            mem.copy(nmem, old, (cnt as i64 << 2) as usize)
            ffi.lml_free(old)
        }
        mem.store_usize(ap, nmem)
        mem.store_i32(capp, ncap)
    }
    let arr: usize = mem.load_usize(ap)
    mem.copy(arr + cnt as i64 as usize * 4, ids, (count as i64 << 2) as usize)
    mem.store_i32(cntp, need_n)
    return cnt
}

type KdSettings {
    maximum: i32,
    intersect_cost: f32,
    traversal_cost: f32,
    bonus: f32,
}

type KdCut {
    offset: i32,
    cost: f32,
}

fn kd_with_axis(v: rec.Vec3f, axis: i32, value: f32) -> rec.Vec3f {
    if axis == 0 { return linalg_shims.vec3_make(value, v.y, v.z) }
    if axis == 1 { return vec.with_vec3f_1(v, value) }
    return vec.with_vec3f_2(v, value)
}

// Sort both events of each primitive. Start precedes end at an equal
// coordinate. Edges at the split itself do not enter either child's list.
fn kd_cut(box: rec.Bounds3f, axis: i32, bounds: usize, ids: usize, n: i32, edges: usize, options: KdSettings) -> KdCut {
    var i: i32 = 0
    while i < n {
        let id: i32 = mem.load_i32(ids + i as usize * 4)
        let b: rec.Bounds3f = codec.read_bounds3f(bounds + id as usize * layout.BOUNDS3F_SIZE)
        let at: usize = edges + 2 * i as usize * order.EDGE_SIZE
        mem.store_f32(at, v3_ax(b.lo, axis))
        mem.store_i32(at + order.EDGE_TAG, id << 1)
        mem.store_f32(at + order.EDGE_SIZE, v3_ax(b.hi, axis))
        mem.store_i32(at + order.EDGE_SIZE + order.EDGE_TAG, (id << 1) | 1)
        i = i + 1
    }
    order.sort_edges(edges, 2 * n)
    let d: rec.Vec3f = linalg_shims.vec3_sub(box.hi, box.lo)
    let a: f32 = v3_ax(d, (axis + 1) % 3)
    let b: f32 = v3_ax(d, (axis + 2) % 3)
    let lo: f32 = v3_ax(box.lo, axis)
    let hi: f32 = v3_ax(box.hi, axis)
    let one: f32 = 1.0
    let two: f32 = 2.0
    let area: f32 = two * (d.x * d.y + d.x * d.z + d.y * d.z)
    let inv: f32 = one / area
    var best: f32 = mem.f32_from_bits(0x7f800000)
    var offset: i32 = -1
    var below: i32 = 0
    var above: i32 = n
    i = 0
    while i < 2 * n {
        let e: usize = edges + i as usize * order.EDGE_SIZE
        let point: f32 = mem.load_f32(e)
        let ending: i32 = mem.load_i32(e + order.EDGE_TAG) & 1
        above = above - ending
        if point > lo && point < hi {
            let left: f32 = two * (a * b + (point - lo) * (a + b)) * inv
            let right: f32 = two * (a * b + (hi - point) * (a + b)) * inv
            let empty: f32 = if below == 0 || above == 0 { options.bonus } else { 0.0 as f32 }
            let cost: f32 = options.traversal_cost + options.intersect_cost * (one - empty) * (left * below as f32 + right * above as f32)
            if cost < best {
                best = cost
                offset = i
            }
        }
        below = below + 1 - ending
        i = i + 1
    }
    return KdCut { offset: offset, cost: best }
}

fn kd_leaf(kd: usize, index: i32, ids: usize, n: i32) -> i32 {
    let first: i32 = if n > 0 { kd_push_indices(kd, ids, n) } else { 0 }
    if first < 0 { return -1 }
    let node: usize = mem.load_usize(kd + layout.KD_TREE_NODES) + index as usize * layout.KD_NODE_SIZE
    mem.store_i32(node + layout.KD_NODE_FLAGS, (n << 2) | 3)
    mem.store_f32(node + layout.KD_NODE_SPLIT, mem.f32_from_bits(first as u32))
    return index
}

fn kd_build_rec(kd: usize, box: rec.Bounds3f, bounds: usize, ids: usize, n: i32, depth: i32, edges: usize, options: KdSettings, bad: i32) -> i32 {
    let index: i32 = kd_alloc_node(kd)
    if index < 0 { return -1 }
    if n <= options.maximum || depth <= 0 { return kd_leaf(kd, index, ids, n) }
    let d: rec.Vec3f = linalg_shims.vec3_sub(box.hi, box.lo)
    var axis: i32 = if d.x > d.y && d.x > d.z { 0 } else { if d.y > d.z { 1 } else { 2 } }
    var cut: KdCut = kd_cut(box, axis, bounds, ids, n, edges, options)
    var retries: i32 = 0
    while cut.offset < 0 && retries < 2 {
        axis = (axis + 1) % 3
        cut = kd_cut(box, axis, bounds, ids, n, edges, options)
        retries = retries + 1
    }
    let leaf_cost: f32 = options.intersect_cost * n as f32
    let bad_next: i32 = if cut.cost > leaf_cost { bad + 1 } else { bad }
    if cut.offset < 0 || bad_next >= 3 || (n < 16 && cut.cost > 4.0 as f32 * leaf_cost) {
        return kd_leaf(kd, index, ids, n)
    }

    // Once the events are built, the input ID array can hold the lower
    // child. Keep only the upper child across the recursive call.
    let right: usize = ffi.lml_alloc(n as i64 * 4)
    if right == 0 { return -1 }
    let value: f32 = mem.load_f32(edges + cut.offset as usize * order.EDGE_SIZE)
    var below: i32 = 0
    var above: i32 = 0
    var i: i32 = 0
    while i < 2 * n {
        let tag: i32 = mem.load_i32(edges + i as usize * order.EDGE_SIZE + order.EDGE_TAG)
        if i < cut.offset && (tag & 1) == 0 {
            mem.store_i32(ids + below as usize * 4, tag >> 1)
            below = below + 1
        }
        if i > cut.offset && (tag & 1) != 0 {
            mem.store_i32(right + above as usize * 4, tag >> 1)
            above = above + 1
        }
        i = i + 1
    }
    let lower: rec.Bounds3f = rec.Bounds3f { lo: box.lo, hi: kd_with_axis(box.hi, axis, value) }
    let upper: rec.Bounds3f = rec.Bounds3f { lo: kd_with_axis(box.lo, axis, value), hi: box.hi }
    let l: i32 = kd_build_rec(kd, lower, bounds, ids, below, depth - 1, edges, options, bad_next)
    if l < 0 {
        ffi.lml_free(right)
        return -1
    }
    let r: i32 = kd_build_rec(kd, upper, bounds, right, above, depth - 1, edges, options, bad_next)
    ffi.lml_free(right)
    if r < 0 { return -1 }
    let node: usize = mem.load_usize(kd + layout.KD_TREE_NODES) + index as usize * layout.KD_NODE_SIZE
    mem.store_i32(node + layout.KD_NODE_FLAGS, (r << 2) | axis)
    mem.store_f32(node + layout.KD_NODE_SPLIT, value)
    return index
}

// The iterative traversal stack holds 64 outstanding splits.
fn kd_build_root(kd: usize, box: rec.Bounds3f, bounds: usize, ids: usize, n: i32, settings: usize) -> i32 {
    var depth: i32 = -1
    var opt: KdSettings = KdSettings { maximum: 1, intersect_cost: 5.0 as f32, traversal_cost: 1.0 as f32, bonus: 0.5 as f32 }
    if settings != 0 {
        let limit: i32 = mem.load_i32(settings)
        depth = mem.load_i32(settings + 4)
        opt = KdSettings { maximum: if limit > 0 { limit } else { 1 }, intersect_cost: mem.load_i32(settings + 8) as f32, traversal_cost: mem.load_i32(settings + 12) as f32, bonus: mem.load_f32(settings + 16) }
    }
    if depth <= 0 { depth = 8 + (13 * order.floor_log2(n) + 5) / 10 }
    if depth > 64 { depth = 64 }
    if n <= opt.maximum { return kd_build_rec(kd, box, bounds, ids, n, depth, 0, opt, 0) }
    let edges: usize = ffi.lml_alloc(n as i64 * 2 * order.EDGE_SIZE as i64)
    if edges == 0 { return -1 }
    let root: i32 = kd_build_rec(kd, box, bounds, ids, n, depth, edges, opt, 0)
    ffi.lml_free(edges)
    return root
}

// The parent BVH owns ordered[] for all tree types. Kd nodes hold
// ranges of indices into that table, including duplicated references.
pub fn build_kdtree(prims: usize, count: i32, ordered: usize, settings: usize) -> usize {
    let kd: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.KD_TREE_SIZE as i64)
    let bounds: usize = ffi.lml_alloc(count as i64 * layout.BOUNDS3F_SIZE as i64)
    let ids: usize = ffi.lml_alloc(count as i64 * 4)
    if kd == 0 || bounds == 0 || ids == 0 {
        ffi.lml_free(kd)
        ffi.lml_free(bounds)
        ffi.lml_free(ids)
        return 0
    }
    var box: rec.Bounds3f = linalg_shims.bounds3_empty()
    var i: i32 = 0
    while i < count {
        let prim: usize = prims + i as usize * layout.BVH_BUILD_PRIM_SIZE
        let dest: usize = ordered + i as usize * layout.BVH_PRIM_REF_SIZE
        let b: rec.Bounds3f = build_box(prim)
        mem.store_i32(dest + layout.BVH_PRIM_REF_MESH_ID, build_mid(prim))
        mem.store_i32(dest + layout.BVH_PRIM_REF_TRIANGLE_ID, build_tid(prim))
        codec.write_bounds3f(bounds + i as usize * layout.BOUNDS3F_SIZE, b)
        mem.store_i32(ids + i as usize * 4, i)
        box = linalg_shims.bounds3_union_box(box, b)
        i = i + 1
    }
    codec.write_bounds3f(kd + layout.KD_TREE_WORLD_BOUNDS, box)
    mem.store_usize(kd + layout.KD_TREE_PRIMS, ordered)
    mem.store_i32(kd + layout.KD_TREE_N_PRIMS, count)
    let root: i32 = kd_build_root(kd, box, bounds, ids, count, settings)
    ffi.lml_free(bounds)
    ffi.lml_free(ids)
    if root < 0 {
        kdtree_free(kd)
        return 0
    }
    return kd
}

pub fn kdtree_free(kd: usize) {
    if kd == 0 { return }
    ffi.lml_free(mem.load_usize(kd + layout.KD_TREE_NODES))
    ffi.lml_free(mem.load_usize(kd + layout.KD_TREE_PRIM_INDICES))
    ffi.lml_free(kd)
}
