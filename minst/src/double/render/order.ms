use abi.codec
use abi.layout
use abi.records as rec
use std.native as mem

// A kd-tree event stores its split coordinate and (primitive << 1) | end.
// Equal events compare equivalent. Their relative order comes from the
// same median-of-three partition used to select BVH primitives.
pub const EDGE_SIZE: usize = 2 * 8

pub const EDGE_TAG: usize = 8

// Mesh, shape and curve workers fill separate contiguous ranges. Merge them
// back into declaration order before splitting or selecting an equal hit.
// The output reference array is still unused, so it can hold the permutation.
fn mesh_order(mesh: usize) -> i32 {
    return mem.load_i32(mesh + layout.PBRT_TRI_MESH_ORDER) & 2147483647
}

pub fn restore_shape_order(prims: usize, dest: usize, meshes: usize, nm: i32, shapes: usize, ns: i32, nc: i32, nt: i32) {
    let mixed = (nm > 0 && ns + nc > 0) || (ns > 0 && nc > 0)
    if !mixed { return }
    let last_mesh = if nm == 0 { 0 } else { mesh_order(meshes + (nm - 1) as usize * layout.PBRT_TRI_MESH_SIZE) }
    let last_shape = if ns == 0 { nm } else { mem.load_i32(shapes + (ns - 1) as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_ORDER) }
    if last_mesh == nm && last_shape == nm + ns { return }

    var mi: i32 = 0
    var si: i32 = 0
    var ci: i32 = 0
    var tri: i32 = 0
    var next: i32 = 0
    while mi < nm || si < ns || ci < nc {
        let ordinal = mi + si + ci + 1
        let mesh = meshes + mi as usize * layout.PBRT_TRI_MESH_SIZE
        let shape = shapes + si as usize * layout.PBRT_SHAPE_SIZE
        if mi < nm && mesh_order(mesh) == ordinal {
            let n = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
            var i: i32 = 0
            while i < n {
                mem.store_i32(dest + tri as usize * 4, next)
                next = next + 1
                tri = tri + 1
                i = i + 1
            }
            mi = mi + 1
        } else if si < ns && mem.load_i32(shape + layout.PBRT_SHAPE_ORDER) == ordinal {
            mem.store_i32(dest + (nt + si) as usize * 4, next)
            next = next + 1
            si = si + 1
        } else if ci < nc {
            mem.store_i32(dest + (nt + ns + ci) as usize * 4, next)
            next = next + 1
            ci = ci + 1
        } else {
            // Raw builder inputs have no scene order.
            return
        }
    }
    var k: i32 = 0
    while k < next {
        let p = dest + k as usize * 4
        let target = mem.load_i32(p)
        if target == k {
            k = k + 1
        } else {
            let q = dest + target as usize * 4
            exchange(prims, 0, k, target)
            mem.store_i32(p, mem.load_i32(q))
            mem.store_i32(q, target)
        }
    }
}

fn center(base: usize, i: i32, axis: i32) -> f64 {
    let p: usize = base + i as usize * layout.BVH_BUILD_PRIM_SIZE + axis as usize * 8
    return mem.load_f64(p) + mem.load_f64(p + layout.BVH_BUILD_PRIM_PMAX_TID)
}

fn less(base: usize, axis: i32, i: i32, j: i32) -> bool {
    if axis >= 0 { return center(base, i, axis) < center(base, j, axis) }
    let a: usize = base + i as usize * EDGE_SIZE
    let b: usize = base + j as usize * EDGE_SIZE
    let u: f64 = mem.load_f64(a)
    let v: f64 = mem.load_f64(b)
    if u != v { return u < v }
    return (mem.load_i32(a + EDGE_TAG) & 1) < (mem.load_i32(b + EDGE_TAG) & 1)
}

fn exchange(base: usize, axis: i32, i: i32, j: i32) {
    if i == j { return }
    if axis < 0 {
        let a: usize = base + i as usize * EDGE_SIZE
        let b: usize = base + j as usize * EDGE_SIZE
        let t: f64 = mem.load_f64(a)
        let tag: i32 = mem.load_i32(a + EDGE_TAG)
        mem.store_f64(a, mem.load_f64(b))
        mem.store_i32(a + EDGE_TAG, mem.load_i32(b + EDGE_TAG))
        mem.store_f64(b, t)
        mem.store_i32(b + EDGE_TAG, tag)
    } else {
        let a: usize = base + i as usize * layout.BVH_BUILD_PRIM_SIZE
        let b: usize = base + j as usize * layout.BVH_BUILD_PRIM_SIZE
        let value: rec.F64x8 = codec.read_f64x8(a)
        codec.write_f64x8(a, codec.read_f64x8(b))
        codec.write_f64x8(b, value)
    }
}

fn partition(base: usize, axis: i32, lo: i32, hi: i32) -> i32 {
    let a: i32 = lo + 1
    let b: i32 = lo + (hi - lo) / 2
    let c: i32 = hi - 1
    let ordered: bool = less(base, axis, a, b)
    let high: i32 = if ordered { b } else { a }
    let low: i32 = if ordered { a } else { b }
    let pivot: i32 = if less(base, axis, high, c) { high } else { if less(base, axis, low, c) { c } else { low } }
    exchange(base, axis, lo, pivot)
    var i: i32 = a
    var j: i32 = hi
    loop {
        while less(base, axis, i, lo) { i = i + 1 }
        j = j - 1
        while less(base, axis, lo, j) { j = j - 1 }
        if i >= j { return i }
        exchange(base, axis, i, j)
        i = i + 1
    }
}

fn insertion(base: usize, axis: i32, lo: i32, hi: i32) {
    var i: i32 = lo + 1
    while i < hi {
        var j: i32 = i
        while j > lo && less(base, axis, j, j - 1) {
            exchange(base, axis, j, j - 1)
            j = j - 1
        }
        i = i + 1
    }
}

// Use the right child on a tie. The original value follows the hole
// downward, then moves back up to its final position in the heap.
fn sift(base: usize, axis: i32, lo: i32, count: i32, root: i32) {
    var i: i32 = root
    while i < count / 2 {
        var child: i32 = 2 * i + 1
        if child + 1 < count && !less(base, axis, lo + child + 1, lo + child) { child = child + 1 }
        exchange(base, axis, lo + i, lo + child)
        i = child
    }
    while i > root {
        let parent: i32 = (i - 1) / 2
        if !less(base, axis, lo + parent, lo + i) { break }
        exchange(base, axis, lo + parent, lo + i)
        i = parent
    }
}

fn heap(base: usize, axis: i32, lo: i32, hi: i32, count: i32) {
    var i: i32 = count / 2
    while i > 0 {
        i = i - 1
        sift(base, axis, lo, count, i)
    }
    var j: i32 = lo + count
    while j < hi {
        if less(base, axis, j, lo) {
            exchange(base, axis, j, lo)
            sift(base, axis, lo, count, 0)
        }
        j = j + 1
    }
}

pub fn floor_log2(n: i32) -> i32 {
    var v: i32 = n
    var depth: i32 = 0
    while v > 1 {
        v = v >> 1
        depth = depth + 1
    }
    return depth
}

fn sort_range(edges: usize, lo: i32, hi: i32, depth: i32) {
    let n: i32 = hi - lo
    if n <= 16 {
        insertion(edges, -1, lo, hi)
        return
    }
    if depth == 0 {
        heap(edges, -1, lo, hi, n)
        var count: i32 = n
        while count > 1 {
            count = count - 1
            exchange(edges, -1, lo, lo + count)
            sift(edges, -1, lo, count, 0)
        }
        return
    }
    let mid: i32 = partition(edges, -1, lo, hi)
    sort_range(edges, lo, mid, depth - 1)
    sort_range(edges, mid, hi, depth - 1)
}

pub fn sort_edges(edges: usize, n: i32) {
    if n > 1 { sort_range(edges, 0, n, 2 * floor_log2(n)) }
}

fn median(base: usize, start: i32, end: i32, axis: i32) -> i32 {
    let nth: i32 = start + (end - start) / 2
    var lo: i32 = start
    var hi: i32 = end
    var depth: i32 = 2 * floor_log2(end - start)
    while hi - lo > 3 {
        if depth == 0 {
            heap(base, axis, lo, hi, nth - lo + 1)
            exchange(base, axis, lo, nth)
            return nth
        }
        let cut: i32 = partition(base, axis, lo, hi)
        if nth < cut { hi = cut } else { lo = cut }
        depth = depth - 1
    }
    insertion(base, axis, lo, hi)
    return nth
}

pub fn split(base: usize, start: i32, end: i32, axis: i32, middle: bool, cmin: f64, cmax: f64) -> i32 {
    if middle {
        let threshold: f64 = (cmin + cmax) * 0.5 as f64
        var i: i32 = start
        var j: i32 = end
        loop {
            while i < j && center(base, i, axis) < threshold { i = i + 1 }
            if i >= j { break }
            j = j - 1
            while i < j && !(center(base, j, axis) < threshold) { j = j - 1 }
            if i >= j { break }
            exchange(base, axis, i, j)
            i = i + 1
        }
        if i > start && i < end { return i }
    }
    return median(base, start, end, axis)
}
