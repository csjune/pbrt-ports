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
    let first = mem.load_i32(mprims + start as usize * layout.MORTON_PRIM_SIZE)
    let last = mem.load_i32(mprims + (end - 1) as usize * layout.MORTON_PRIM_SIZE)
    if first == last || cnt < cap {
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
        // Equal codes form one stable leaf. Use the common 31-bit count
        // layout rather than splitting a large tie at an arbitrary median.
        let compact: i32 = if cnt <= 32767 { cnt } else { (cnt & 32767) | 32768 | ((cnt >> 15) << 16) }
        mem.store_i32(node + layout.LINEAR_BVH_NODE_COUNT, compact)
        return nidx
    }
    var bcur = bit
    while (first & (1 << bcur)) == (last & (1 << bcur)) {
        bcur = bcur - 1
    }
    let mask = 1 << bcur
    var lo = start
    var split = end - 1
    while split - lo > 1 {
        let mid = lo + ((split - lo) >> 1)
        let code = mem.load_i32(mprims + mid as usize * layout.MORTON_PRIM_SIZE)
        if (code & mask) == (first & mask) { lo = mid } else { split = mid }
    }
    let next_bit = bcur - 1
    let ax = bcur % 3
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
    // An interval crossing zero can overflow before normalization.
    let span = high - low
    if span == mem.f32_from_bits(0x7f800000) {
        let half: f32 = 0.5
        return (x * half - low * half) / (high * half - low * half)
    }
    return (x - low) / span
}

// The high 12 Morton bits name at most 4096 treelets. Each descriptor holds
// the root bounds followed by a half-open range in the stable radix order.
fn treelet(roots: usize, i: i32) -> usize {
    return roots + i as usize * (layout.BOUNDS3F_SIZE + 8)
}

fn gather_treelets(mprims: usize, count: i32, roots: usize) -> i32 {
    var first: i32 = 0
    var size: i32 = 0
    while first < count {
        let root = treelet(roots, size)
        let p = mprims + first as usize * layout.MORTON_PRIM_SIZE
        let prefix = mem.load_i32(p) >> 18
        var bounds = codec.read_bounds3f(p + layout.MORTON_PRIM_BOUNDS)
        var last = first + 1
        while last < count {
            let next = mprims + last as usize * layout.MORTON_PRIM_SIZE
            if (mem.load_i32(next) >> 18) != prefix { break }
            bounds = linalg_shims.bounds3_union_box(bounds, codec.read_bounds3f(next + layout.MORTON_PRIM_BOUNDS))
            last = last + 1
        }
        codec.write_bounds3f(root, bounds)
        mem.store_i32(root + layout.BOUNDS3F_SIZE, first)
        mem.store_i32(root + layout.BOUNDS3F_SIZE + 4, last)
        first = last
        size = size + 1
    }
    return size
}

fn treelet_center(bounds: rec.Bounds3f) -> rec.Vec3f {
    // Halve before adding so a finite centroid stays finite.
    let a = linalg_shims.vec3_scale(bounds.lo, 0.5)
    let b = linalg_shims.vec3_scale(bounds.hi, 0.5)
    return linalg_shims.vec3_add(a, b)
}

fn treelet_bucket(bounds: rec.Bounds3f, axis: i32, low: f32, extent: f32) -> i32 {
    let center = v3_ax(treelet_center(bounds), axis)
    let pos = ((center - low) / extent) * 12.0 as f32
    if !(pos > 0.0 as f32) { return 0 }
    if pos >= 12.0 as f32 { return 11 }
    return pos as i32
}

// Partition from both ends. Reordering an equal-cost group changes which
// coincident face wins when the ray enters multiple children at the same t.
fn partition_treelets(roots: usize, start: i32, end: i32, axis: i32, low: f32, extent: f32, cut: i32) -> i32 {
    let temp = mem.stack(6 * 4 + 8, 8)  // Bounds3f and two indices
    var left = start
    var right = end
    while left < right {
        let a = treelet(roots, left)
        if treelet_bucket(codec.read_bounds3f(a), axis, low, extent) <= cut {
            left = left + 1
            continue
        }
        loop {
            right = right - 1
            if right == left { return left }
            let b = treelet(roots, right)
            if treelet_bucket(codec.read_bounds3f(b), axis, low, extent) <= cut {
                mem.copy(temp, a, layout.BOUNDS3F_SIZE + 8)
                mem.copy(a, b, layout.BOUNDS3F_SIZE + 8)
                mem.copy(b, temp, layout.BOUNDS3F_SIZE + 8)
                left = left + 1
                break
            }
        }
    }
    return left
}

// Unlike the primitive SAH, this level counts treelets, uses a cost of 1/8
// for traversal and always splits. Equal costs keep the first candidate.
fn upper_split(roots: usize, start: i32, end: i32, axis: i32, centers: rec.Bounds3f, bounds: rec.Bounds3f, depth: i32) -> i32 {
    let boxes = mem.stack(12 * 6 * 4, 16)
    let counts = mem.stack(12 * 4, 16)
    let costs = mem.stack(11 * 4, 16)
    let mid = start + ((end - start) >> 1)
    let low = v3_ax(centers.lo, axis)
    let extent = v3_ax(centers.hi, axis) - low
    // Bound the remaining recursion by median splits on a pathological tree.
    let infinity = mem.f32_from_bits(0x7f800000)
    let area = linalg_shims.bounds3_surface_area(bounds)
    if depth >= 64 || !(extent > 0.0 as f32 && extent < infinity && area > 0.0 as f32 && area < infinity) {
        return mid
    }
    let empty = linalg_shims.bounds3_empty()
    mem.fill(counts, 0, 12 * 4)
    var i: i32 = 0
    while i < 12 {
        codec.write_bounds3f(boxes + i as usize * layout.BOUNDS3F_SIZE, empty)
        i = i + 1
    }
    i = start
    while i < end {
        let b = codec.read_bounds3f(treelet(roots, i))
        let slot = treelet_bucket(b, axis, low, extent) as usize
        let n = counts + slot * 4
        mem.store_i32(n, mem.load_i32(n) + 1)
        let box = boxes + slot * layout.BOUNDS3F_SIZE
        codec.write_bounds3f(box, linalg_shims.bounds3_union_box(codec.read_bounds3f(box), b))
        i = i + 1
    }
    var acc = empty
    var count: i32 = 0
    i = 11
    while i > 0 {
        acc = linalg_shims.bounds3_union_box(acc, codec.read_bounds3f(boxes + i as usize * layout.BOUNDS3F_SIZE))
        count = count + mem.load_i32(counts + i as usize * 4)
        i = i - 1
        mem.store_f32(costs + i as usize * 4, (count as f32) * linalg_shims.bounds3_surface_area(acc))
    }
    var best = infinity
    var split: i32 = -1
    acc = empty
    count = 0
    while i < 11 {
        acc = linalg_shims.bounds3_union_box(acc, codec.read_bounds3f(boxes + i as usize * layout.BOUNDS3F_SIZE))
        count = count + mem.load_i32(counts + i as usize * 4)
        let left = (count as f32) * linalg_shims.bounds3_surface_area(acc)
        let right = mem.load_f32(costs + i as usize * 4)
        let cost = 0.125 as f32 + (left + right) / area
        if cost < best {
            best = cost
            split = i
        }
        i = i + 1
    }
    if split < 0 { return mid }
    let cut = partition_treelets(roots, start, end, axis, low, extent, split)
    return if cut > start && cut < end { cut } else { mid }
}

// Emit in DFS order so the common binary and wide traversals see a left
// child immediately after each internal node. Only the low 18 bits remain.
fn build_upper_sah(roots: usize, start: i32, end: i32, mprims: usize, nodes: usize, node_count: usize, ordered: usize, ordered_count: usize, cap: i32, depth: i32) -> i32 {
    if start + 1 == end {
        let range = treelet(roots, start) + layout.BOUNDS3F_SIZE
        let first = mem.load_i32(range)
        let last = mem.load_i32(range + 4)
        return hlbvh_build_rec(mprims, first, last, 17, nodes, node_count, ordered, ordered_count, cap)
    }
    var bounds = linalg_shims.bounds3_empty()
    var centers = bounds
    var i = start
    while i < end {
        let box = codec.read_bounds3f(treelet(roots, i))
        bounds = linalg_shims.bounds3_union_box(bounds, box)
        centers = linalg_shims.bounds3_union_pt(centers, treelet_center(box))
        i = i + 1
    }
    let axis = linalg_shims.bounds3_longest_axis(centers)
    let split = upper_split(roots, start, end, axis, centers, bounds, depth)
    let index = mem.load_i32(node_count)
    mem.store_i32(node_count, index + 1)
    build_upper_sah(roots, start, split, mprims, nodes, node_count, ordered, ordered_count, cap, depth + 1)
    let right = build_upper_sah(roots, split, end, mprims, nodes, node_count, ordered, ordered_count, cap, depth + 1)
    let node = nodes + index as usize * layout.LINEAR_BVH_NODE_SIZE
    codec.write_bounds3f(node + layout.LINEAR_BVH_NODE_BOUNDS, bounds)
    mem.store_i32(node + layout.LINEAR_BVH_NODE_OFFSET, right)
    mem.store_i16(node + layout.LINEAR_BVH_NODE_COUNT, 0)
    mem.store_u8(node + layout.LINEAR_BVH_NODE_AXIS, axis as u8)
    return index
}

pub fn build_hlbvh(prims: usize, count: i32, nodes: usize, ordered: usize, settings: usize) -> i32 {
    let node_count: usize = mem.stack(4, 4)
    let ordered_count: usize = mem.stack(4, 4)
    if count <= 0 { return 0 }
    let capacity: i32 = if count < 4096 { count } else { 4096 }
    let bytes = count as usize * layout.MORTON_PRIM_SIZE
    let mprims = ffi.lml_alloc((bytes + capacity as usize * (layout.BOUNDS3F_SIZE + 8)) as i64)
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
    let roots = mprims + bytes
    let n_roots = gather_treelets(mprims, count, roots)
    build_upper_sah(roots, 0, n_roots, mprims, nodes, node_count, ordered, ordered_count, cap, 0)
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
