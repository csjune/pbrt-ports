use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims
use render.curves
use render.intersection
use render.order
use render.shapes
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

fn hlbvh_build_rec(mprims: usize, start: i32, end: i32, bit: i32, nodes: usize, node_cnt_p: usize, ordered: usize, ord_cnt_p: usize) -> i32 {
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
    if cnt <= 4 {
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
    hlbvh_build_rec(mprims, start, split, next_bit, nodes, node_cnt_p, ordered, ord_cnt_p)
    let right: i32 = hlbvh_build_rec(mprims, split, end, next_bit, nodes, node_cnt_p, ordered, ord_cnt_p)
    mem.store_i32(node + layout.LINEAR_BVH_NODE_OFFSET, right)
    mem.store_i16(node + layout.LINEAR_BVH_NODE_COUNT, 0)
    mem.store_u8(node + layout.LINEAR_BVH_NODE_AXIS, ax as u8)
    return nidx
}

// Public entry: hlbvh_build (same signature as bvh_build_all)
pub fn hlbvh_build(bvh: usize, meshes: usize, n_meshes: i32, shapes_2: usize, n_shapes: i32, curves_2: usize, n_curves: i32) {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let node_cnt: usize = mem.stack(4, 4)
    let ord_cnt: usize = mem.stack(4, 4)
    let f0: usize = bvh + layout.PBRT_BVH_NODES
    let f1: usize = bvh + layout.PBRT_BVH_N_NODES
    let f2: usize = bvh + layout.PBRT_BVH_PRIMS
    let f3: usize = bvh + layout.PBRT_BVH_N_PRIMS
    let f6: usize = bvh + layout.PBRT_BVH_WORLD_BOUNDS
    mem.store_usize(f0, 0)
    mem.store_i32(f1, 0)
    mem.store_usize(f2, 0)
    mem.store_i32(f3, 0)
    mem.store_usize(bvh + layout.PBRT_BVH_MESHES, meshes)
    mem.store_i32(bvh + layout.PBRT_BVH_N_MESHES, n_meshes)
    let eb: rec.Bounds3f = linalg_shims.bounds3_empty()
    codec.write_bounds3f(f6, eb)
    mem.store_usize(bvh + layout.PBRT_BVH_SHAPES, shapes_2)
    mem.store_i32(bvh + layout.PBRT_BVH_N_SHAPES, n_shapes)
    mem.store_usize(bvh + layout.PBRT_BVH_CURVES, curves_2)
    mem.store_i32(bvh + layout.PBRT_BVH_N_CURVES, n_curves)
    mem.store_usize(bvh + layout.PBRT_BVH_KDTREE, 0)
    var mi: i32 = 0
    var ntot0_64: i64 = 0
    while !(mi >= n_meshes) {
        let ntp: usize = (meshes + mi as i64 as usize * layout.PBRT_TRI_MESH_SIZE) + layout.PBRT_TRI_MESH_N_TRIS
        let nt: i32 = mem.load_i32(ntp)
        let ntot_m64: i64 = ntot0_64 + (if nt > 0 { nt } else { 0 }) as i64
        let mi1: i32 = mi + 1
        mi = mi1
        ntot0_64 = ntot_m64
    }
    let ns_c: i32 = if n_shapes > 0 { n_shapes } else { 0 }
    let nc_c: i32 = if n_curves > 0 { n_curves } else { 0 }
    let ntot64: i64 = (ntot0_64 + ns_c as i64) + nc_c as i64
    let empty0: bool = ntot64 <= 0
    if empty0 || (ntot64 > 536870912) {
        return
    }
    let ntot: i32 = ntot64 as i32
    let mprims: usize = ffi.lml_alloc_zero_with_hugepage_hint(ntot64 * layout.MORTON_PRIM_SIZE as i64)
    if mprims == 0 {
        return
    }
    var pmi: i32 = 0
    var pidx_m: i32 = 0
    var wb_m: rec.Bounds3f = eb
    var cb_m: rec.Bounds3f = eb
    var shi: i32 = 0
    var pidx_s: i32 = 0
    var wb_s: rec.Bounds3f = rec.zero_bounds3f()
    var cb_s: rec.Bounds3f = rec.zero_bounds3f()
    loop {
        if pmi >= n_meshes {
            shi = 0
            pidx_s = pidx_m
            wb_s = wb_m
            cb_s = cb_m
            break
        }
        let pmp: usize = meshes + pmi as i64 as usize * layout.PBRT_TRI_MESH_SIZE
        let pnt: i32 = mem.load_i32(pmp + layout.PBRT_TRI_MESH_N_TRIS)
        var ti: i32 = 0
        var pidx_t: i32 = pidx_m
        var wb_t: rec.Bounds3f = wb_m
        var cb_t: rec.Bounds3f = cb_m
        while !(ti >= pnt) {
            let tb: rec.Bounds3f = shapes.tri_bounds(pmp, ti)
            let tp0: rec.Vec3f = tb.lo
            let tp1: rec.Vec3f = tb.hi
            let txs: f32 = tp0.x + tp1.x
            let tys: f32 = tp0.y + tp1.y
            let tzs: f32 = tp0.z + tp1.z
            let tcx: f32 = 0.5 as f32 * txs
            let tcy: f32 = 0.5 as f32 * tys
            let tc: rec.Vec3f = linalg_shims.vec3_make(tcx, tcy, 0.5 as f32 * tzs)
            let wb_t1: rec.Bounds3f = linalg_shims.bounds3_union_box(wb_t, tb)
            let cb_t1: rec.Bounds3f = linalg_shims.bounds3_union_pt(cb_t, tc)
            let dest: usize = mprims + pidx_t as i64 as usize * layout.MORTON_PRIM_SIZE
            mem.store_i32(dest + layout.MORTON_PRIM_MORTON, pmi)
            mem.store_i32(dest + layout.MORTON_PRIM_OFFSET, ti)
            codec.write_bounds3f(dest + layout.MORTON_PRIM_BOUNDS, tb)
            codec.write_vec3f(dest + layout.MORTON_PRIM_CENTROID, tc)
            let pidx_t1: i32 = pidx_t + 1
            let ti1: i32 = ti + 1
            ti = ti1
            pidx_t = pidx_t1
            wb_t = wb_t1
            cb_t = cb_t1
        }
        let pmi1: i32 = pmi + 1
        pmi = pmi1
        pidx_m = pidx_t
        wb_m = wb_t
        cb_m = cb_t
    }
    var cvi: i32 = 0
    var pidx_c: i32 = 0
    var wb_c: rec.Bounds3f = rec.zero_bounds3f()
    var cb_c: rec.Bounds3f = rec.zero_bounds3f()
    loop {
        if shi >= n_shapes {
            cvi = 0
            pidx_c = pidx_s
            wb_c = wb_s
            cb_c = cb_s
            break
        }
        let sb: rec.Bounds3f = shapes.shape_bounds(shapes_2 + shi as i64 as usize * layout.PBRT_SHAPE_SIZE)
        let sp0: rec.Vec3f = sb.lo
        let sp1: rec.Vec3f = sb.hi
        let sxs: f32 = sp0.x + sp1.x
        let sys_value: f32 = sp0.y + sp1.y
        let szs: f32 = sp0.z + sp1.z
        let scx: f32 = 0.5 as f32 * sxs
        let scy: f32 = 0.5 as f32 * sys_value
        let sc: rec.Vec3f = linalg_shims.vec3_make(scx, scy, 0.5 as f32 * szs)
        let wb_s1: rec.Bounds3f = linalg_shims.bounds3_union_box(wb_s, sb)
        let cb_s1: rec.Bounds3f = linalg_shims.bounds3_union_pt(cb_s, sc)
        let sdest: usize = mprims + pidx_s as i64 as usize * layout.MORTON_PRIM_SIZE
        mem.store_i32(sdest + layout.MORTON_PRIM_MORTON, -1)
        mem.store_i32(sdest + layout.MORTON_PRIM_OFFSET, shi)
        codec.write_bounds3f(sdest + layout.MORTON_PRIM_BOUNDS, sb)
        codec.write_vec3f(sdest + layout.MORTON_PRIM_CENTROID, sc)
        let pidx_s1: i32 = pidx_s + 1
        let shi1: i32 = shi + 1
        shi = shi1
        pidx_s = pidx_s1
        wb_s = wb_s1
        cb_s = cb_s1
    }
    while !(cvi >= n_curves) {
        let cvp: usize = curves.curve_resolve(curves_2, cvi as i64, resolved_curve)
        let cvb: rec.Bounds3f = curves.curve_bounds(cvp)
        let cp0: rec.Vec3f = cvb.lo
        let cp1: rec.Vec3f = cvb.hi
        let cxs: f32 = cp0.x + cp1.x
        let cys: f32 = cp0.y + cp1.y
        let czs: f32 = cp0.z + cp1.z
        let ccx: f32 = 0.5 as f32 * cxs
        let ccy: f32 = 0.5 as f32 * cys
        let cc: rec.Vec3f = linalg_shims.vec3_make(ccx, ccy, 0.5 as f32 * czs)
        let wb_c1: rec.Bounds3f = linalg_shims.bounds3_union_box(wb_c, cvb)
        let cb_c1: rec.Bounds3f = linalg_shims.bounds3_union_pt(cb_c, cc)
        let cdest: usize = mprims + pidx_c as i64 as usize * layout.MORTON_PRIM_SIZE
        mem.store_i32(cdest + layout.MORTON_PRIM_MORTON, -2)
        mem.store_i32(cdest + layout.MORTON_PRIM_OFFSET, cvi)
        codec.write_bounds3f(cdest + layout.MORTON_PRIM_BOUNDS, cvb)
        codec.write_vec3f(cdest + layout.MORTON_PRIM_CENTROID, cc)
        let pidx_c1: i32 = pidx_c + 1
        let cvi1: i32 = cvi + 1
        cvi = cvi1
        pidx_c = pidx_c1
        wb_c = wb_c1
        cb_c = cb_c1
    }
    codec.write_bounds3f(f6, wb_c)
    let cmin: rec.Vec3f = cb_c.lo
    let cmax: rec.Vec3f = cb_c.hi
    let mnx: f32 = cmin.x
    let mny: f32 = cmin.y
    let mnz: f32 = cmin.z
    let ex0: f32 = cmax.x - mnx
    let ey0: f32 = cmax.y - mny
    let ez0: f32 = cmax.z - mnz
    let ex: f32 = ffi.maxnum_f32(ex0, 1e-7 as f32)
    let ey: f32 = ffi.maxnum_f32(ey0, 1e-7 as f32)
    let ez: f32 = ffi.maxnum_f32(ez0, 1e-7 as f32)
    var ei: i32 = 0
    loop {
        let emp: usize = mprims + ei as i64 as usize * layout.MORTON_PRIM_SIZE
        let ec: rec.Vec3f = codec.read_vec3f(emp + layout.MORTON_PRIM_CENTROID)
        let dx: f32 = ec.x - mnx
        let dy: f32 = ec.y - mny
        let dz: f32 = ec.z - mnz
        let ox: f32 = dx / ex
        let oy: f32 = dy / ey
        let code: i32 = encode_morton3(ox, oy, dz / ez)
        mem.store_i32(emp, code)
        let ei1: i32 = ei + 1
        if !(ei1 < ntot) {
            break
        }
        ei = ei1
    }
    let sort_ok: i32 = radix_sort_morton(mprims, ntot)
    if sort_ok == 0 {
        ffi.lml_free(mprims)
        return
    }
    let nbytes: i64 = (ntot64 * 2) * layout.LINEAR_BVH_NODE_SIZE as i64
    let pbytes: i64 = ntot64 << 3
    let nodes: usize = ffi.lml_alloc_zero_with_hugepage_hint(nbytes)
    let ordered: usize = ffi.lml_alloc_zero_with_hugepage_hint(pbytes)
    let nd_n: bool = nodes == 0
    if nd_n || (ordered == 0) {
        ffi.lml_free(mprims)
        ffi.lml_free(nodes)
        ffi.lml_free(ordered)
        return
    }
    mem.store_i32(node_cnt, 0)
    mem.store_i32(ord_cnt, 0)
    hlbvh_build_rec(mprims, 0, ntot, 29, nodes, node_cnt, ordered, ord_cnt)
    ffi.lml_free(mprims)
    let nc: i32 = mem.load_i32(node_cnt)
    mem.store_usize(f0, nodes)
    mem.store_i32(f1, nc)
    mem.store_usize(f2, ordered)
    mem.store_i32(f3, ntot)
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

pub fn kdtree_build(bvh: usize, meshes: usize, n_meshes: i32, shapes_2: usize, n_shapes: i32, curves_2: usize, n_curves: i32) {
    kdtree_build_config(bvh, meshes, n_meshes, shapes_2, n_shapes, curves_2, n_curves, 0)
}

pub fn kdtree_build_config(bvh: usize, meshes: usize, n_meshes: i32, shapes_2: usize, n_shapes: i32, curves_2: usize, n_curves: i32, settings: usize) {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let f6: usize = bvh + layout.PBRT_BVH_WORLD_BOUNDS
    let f11: usize = bvh + layout.PBRT_BVH_KDTREE
    mem.store_usize(bvh + layout.PBRT_BVH_NODES, 0)
    mem.store_i32(bvh + layout.PBRT_BVH_N_NODES, 0)
    mem.store_usize(bvh + layout.PBRT_BVH_PRIMS, 0)
    mem.store_i32(bvh + layout.PBRT_BVH_N_PRIMS, 0)
    mem.store_usize(bvh + layout.PBRT_BVH_MESHES, meshes)
    mem.store_i32(bvh + layout.PBRT_BVH_N_MESHES, n_meshes)
    let eb: rec.Bounds3f = linalg_shims.bounds3_empty()
    codec.write_bounds3f(f6, eb)
    mem.store_usize(bvh + layout.PBRT_BVH_SHAPES, shapes_2)
    mem.store_i32(bvh + layout.PBRT_BVH_N_SHAPES, n_shapes)
    mem.store_usize(bvh + layout.PBRT_BVH_CURVES, curves_2)
    mem.store_i32(bvh + layout.PBRT_BVH_N_CURVES, n_curves)
    mem.store_usize(f11, 0)
    var mi: i32 = 0
    var nt0_64: i64 = 0
    while !(mi >= n_meshes) {
        let ntp: usize = (meshes + mi as i64 as usize * layout.PBRT_TRI_MESH_SIZE) + layout.PBRT_TRI_MESH_N_TRIS
        let nt: i32 = mem.load_i32(ntp)
        let nt_m64: i64 = nt0_64 + (if nt > 0 { nt } else { 0 }) as i64
        let mi1: i32 = mi + 1
        mi = mi1
        nt0_64 = nt_m64
    }
    let ns_c: i32 = if n_shapes > 0 { n_shapes } else { 0 }
    let nc_c: i32 = if n_curves > 0 { n_curves } else { 0 }
    let ntot64: i64 = (nt0_64 + ns_c as i64) + nc_c as i64
    let empty0: bool = ntot64 <= 0
    if empty0 || (ntot64 > 536870912) {
        return
    }
    let ntot: i32 = ntot64 as i32
    let kd: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.KD_TREE_SIZE as i64)
    let pr_bytes: i64 = ntot64 << 3
    let pb_bytes: i64 = ntot64 * layout.BOUNDS3F_SIZE as i64
    let id_bytes: i64 = ntot64 << 2
    let prims: usize = ffi.lml_alloc_zero_with_hugepage_hint(pr_bytes)
    let pbounds: usize = ffi.lml_alloc_zero_with_hugepage_hint(pb_bytes)
    let init_ids: usize = ffi.lml_alloc_zero_with_hugepage_hint(id_bytes)
    let kd_n: bool = kd == 0
    let pr_n: bool = prims == 0
    let pb_n: bool = pbounds == 0
    let id_n: bool = init_ids == 0
    let ko01: bool = kd_n || pr_n
    if ko01 || (pb_n || id_n) {
        ffi.lml_free(kd)
        ffi.lml_free(prims)
        ffi.lml_free(pbounds)
        ffi.lml_free(init_ids)
        return
    }
    var pmi: i32 = 0
    var idx_m: i32 = 0
    var wb_m: rec.Bounds3f = eb
    var shi: i32 = 0
    var idx_s: i32 = 0
    var wb_s: rec.Bounds3f = rec.zero_bounds3f()
    loop {
        if pmi >= n_meshes {
            shi = 0
            idx_s = idx_m
            wb_s = wb_m
            break
        }
        let pmp: usize = meshes + pmi as i64 as usize * layout.PBRT_TRI_MESH_SIZE
        let pnt: i32 = mem.load_i32(pmp + layout.PBRT_TRI_MESH_N_TRIS)
        var ti: i32 = 0
        var idx_t: i32 = idx_m
        var wb_t: rec.Bounds3f = wb_m
        while !(ti >= pnt) {
            let tb: rec.Bounds3f = shapes.tri_bounds(pmp, ti)
            let wb_t1: rec.Bounds3f = linalg_shims.bounds3_union_box(wb_t, tb)
            let i64_value: i64 = idx_t as i64
            let prp: usize = prims + i64_value as usize * layout.BVH_PRIM_REF_SIZE
            mem.store_i32(prp + layout.BVH_PRIM_REF_MESH_ID, pmi)
            mem.store_i32(prp + layout.BVH_PRIM_REF_TRIANGLE_ID, ti)
            codec.write_bounds3f(pbounds + i64_value as usize * layout.BOUNDS3F_SIZE, tb)
            mem.store_i32(init_ids + i64_value as usize * 4, idx_t)
            let idx_t1: i32 = idx_t + 1
            let ti1: i32 = ti + 1
            ti = ti1
            idx_t = idx_t1
            wb_t = wb_t1
        }
        let pmi1: i32 = pmi + 1
        pmi = pmi1
        idx_m = idx_t
        wb_m = wb_t
    }
    var cvi: i32 = 0
    var idx_c: i32 = 0
    var wb_c: rec.Bounds3f = rec.zero_bounds3f()
    loop {
        if shi >= n_shapes {
            cvi = 0
            idx_c = idx_s
            wb_c = wb_s
            break
        }
        let sb: rec.Bounds3f = shapes.shape_bounds(shapes_2 + shi as i64 as usize * layout.PBRT_SHAPE_SIZE)
        let wb_s1: rec.Bounds3f = linalg_shims.bounds3_union_box(wb_s, sb)
        let is64: i64 = idx_s as i64
        let sprp: usize = prims + is64 as usize * layout.BVH_PRIM_REF_SIZE
        mem.store_i32(sprp + layout.BVH_PRIM_REF_MESH_ID, -1)
        mem.store_i32(sprp + layout.BVH_PRIM_REF_TRIANGLE_ID, shi)
        codec.write_bounds3f(pbounds + is64 as usize * layout.BOUNDS3F_SIZE, sb)
        mem.store_i32(init_ids + is64 as usize * 4, idx_s)
        let idx_s1: i32 = idx_s + 1
        let shi1: i32 = shi + 1
        shi = shi1
        idx_s = idx_s1
        wb_s = wb_s1
    }
    while !(cvi >= n_curves) {
        let cvp: usize = curves.curve_resolve(curves_2, cvi as i64, resolved_curve)
        let cvb: rec.Bounds3f = curves.curve_bounds(cvp)
        let wb_c1: rec.Bounds3f = linalg_shims.bounds3_union_box(wb_c, cvb)
        let ic64: i64 = idx_c as i64
        let cprp: usize = prims + ic64 as usize * layout.BVH_PRIM_REF_SIZE
        mem.store_i32(cprp + layout.BVH_PRIM_REF_MESH_ID, -2)
        mem.store_i32(cprp + layout.BVH_PRIM_REF_TRIANGLE_ID, cvi)
        codec.write_bounds3f(pbounds + ic64 as usize * layout.BOUNDS3F_SIZE, cvb)
        mem.store_i32(init_ids + ic64 as usize * 4, idx_c)
        let idx_c1: i32 = idx_c + 1
        let cvi1: i32 = cvi + 1
        cvi = cvi1
        idx_c = idx_c1
        wb_c = wb_c1
    }
    mem.store_usize(kd + layout.KD_TREE_PRIMS, prims)
    mem.store_i32(kd + layout.KD_TREE_N_PRIMS, ntot)
    codec.write_bounds3f(kd + layout.KD_TREE_WORLD_BOUNDS, wb_c)
    codec.write_bounds3f(f6, wb_c)
    let root: i32 = kd_build_root(kd, wb_c, pbounds, init_ids, ntot, settings)
    ffi.lml_free(pbounds)
    ffi.lml_free(init_ids)
    if root < 0 {
        kdtree_free(kd)
        return
    }
    mem.store_usize(f11, kd)
}

pub fn kdtree_free(kd: usize) {
    if kd == 0 {
        return
    }
    let p0: usize = mem.load_usize(kd + layout.KD_TREE_NODES)
    let p3: usize = mem.load_usize(kd + layout.KD_TREE_PRIM_INDICES)
    let p6: usize = mem.load_usize(kd + layout.KD_TREE_PRIMS)
    ffi.lml_free(p0)
    ffi.lml_free(p3)
    ffi.lml_free(p6)
    ffi.lml_free(kd)
}

// Ray-AABB slab test returning [t0, t1]; handles d == 0 grazing faces without 0*Inf NaN
fn kd_ray_box(b: rec.Bounds3f, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32, out_t0: usize, out_t1: usize) -> i32 {
    let zero: f32 = 0.0
    if rd.x == zero && rd.y == zero && rd.z == zero { return 0 }
    return intersection.ray_box(b, ro, rd, tmax, true, out_t0, out_t1) as i32
}

pub fn kdtree_intersect(bvh: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f32, out_si: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let todo: usize = mem.stack(768, 8)
    let t0_a: usize = mem.stack(4, 4)
    let t1_a: usize = mem.stack(4, 4)
    let meshes: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let shapes_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let curves_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
    let kd: usize = mem.load_usize(bvh + layout.PBRT_BVH_KDTREE)
    if kd == 0 {
        return 0
    }
    let nodes: usize = mem.load_usize(kd + layout.KD_TREE_NODES)
    let pidxs: usize = mem.load_usize(kd + layout.KD_TREE_PRIM_INDICES)
    let prims: usize = mem.load_usize(kd + layout.KD_TREE_PRIMS)
    let wb: rec.Bounds3f = codec.read_bounds3f(kd + layout.KD_TREE_WORLD_BOUNDS)
    if nodes == 0 {
        return 0
    }
    let bhit: i32 = kd_ray_box(wb, ro, rd, tmax_in, t0_a, t1_a)
    if bhit == 0 {
        return 0
    }
    let rt0: f32 = mem.load_f32(t0_a)
    let rt1: f32 = mem.load_f32(t1_a)
    let ix: f32 = 1.0 as f32 / rd.x
    let iy: f32 = 1.0 as f32 / rd.y
    let inv_d: rec.Vec3f = linalg_shims.vec3_make(ix, iy, 1.0 as f32 / rd.z)
    var node_i: i32 = 0
    var tmin: f32 = rt0
    var tmax: f32 = rt1
    var sp: i32 = 0
    var best_t: f32 = tmax_in
    var hit_any: i32 = 0
    var hit_any_l: i32 = 0
    loop {
        let nd: usize = nodes + node_i as i64 as usize * layout.KD_NODE_SIZE
        let fl: i32 = mem.load_i32(nd + layout.KD_NODE_FLAGS)
        let sp_f: f32 = mem.load_f32(nd + layout.KD_NODE_SPLIT)
        let ax: i32 = fl & 3
        if ax != 3 {
            let above: i32 = (fl as u32 >> 2 as u32) as i32
            let below: i32 = node_i + 1
            let o_ax: f32 = v3_ax(ro, ax)
            let d_ax: f32 = v3_ax(rd, ax)
            let id_ax: f32 = v3_ax(inv_d, ax)
            let parallel: bool = d_ax == 0.0 as f32
            let offset: f32 = sp_f - o_ax
            let on_split: bool = parallel && offset == 0.0 as f32
            let tplane: f32 = if parallel { 0.0 as f32 } else { if ffi.fabs_f32(id_ax) < mem.f32_from_bits(0x7f800000) { offset * id_ax } else { offset / d_ax } }
            let o_lt: bool = o_ax < sp_f
            let o_eq: bool = o_ax == sp_f
            let bfirst: bool = o_lt || (o_eq && (d_ax <= 0.0 as f32))
            let c_first: i32 = if bfirst { below } else { above }
            let c_second: i32 = if bfirst { above } else { below }
            let tp_gt: bool = tplane > tmax
            var next_n: i32 = 0
            var next_tmin: f32 = 0.0
            var next_tmax: f32 = 0.0
            var sp_desc: i32 = 0
            if !on_split && (tp_gt || !(tplane > 0.0 as f32)) {
                next_n = c_first
                next_tmin = tmin
                next_tmax = tmax
                sp_desc = sp
            } else {
                if !on_split && tplane < tmin {
                    next_n = c_second
                    next_tmin = tmin
                    next_tmax = tmax
                    sp_desc = sp
                } else {
                    if sp < 64 {
                        let td_p: usize = todo + sp as i64 as usize * layout.KD_TODO_SIZE
                        mem.store_i32(td_p + layout.KD_TODO_NODE, c_second)
                        mem.store_f32(td_p + layout.KD_TODO_T_MIN, if on_split { tmin } else { tplane })
                        mem.store_f32(td_p + layout.KD_TODO_T_MAX, tmax)
                        let sp1: i32 = sp + 1
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = if on_split { tmax } else { tplane }
                        sp_desc = sp1
                    } else {
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = if on_split { tmax } else { tplane }
                        sp_desc = sp
                    }
                }
            }
            node_i = next_n
            tmin = next_tmin
            tmax = next_tmax
            sp = sp_desc
            continue
        }
        let np_l: i32 = (fl as u32 >> 2 as u32) as i32
        let first_i: i32 = mem.f32_bits(sp_f) as i32
        var li: i32 = 0
        var bt: f32 = best_t
        var ha: i32 = hit_any
        var best_t_l: f32 = 0.0
        loop {
            if li >= np_l {
                best_t_l = bt
                hit_any_l = ha
                break
            }
            let pid: i32 = mem.load_i32(pidxs + (first_i + li) as i64 as usize * 4)
            let pr: usize = prims + pid as i64 as usize * layout.BVH_PRIM_REF_SIZE
            let mid: i32 = mem.load_i32(pr + layout.BVH_PRIM_REF_MESH_ID)
            let subid: i32 = mem.load_i32(pr + layout.BVH_PRIM_REF_TRIANGLE_ID)
            var hr: i32 = 0
            if mid >= 0 {
                let ht: i32 = shapes.tri_intersect(meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE, mid, subid, ro, rd, bt, out_si)
                hr = ht
            } else {
                if mid == -1 {
                    let hs: i32 = shapes.shape_intersect(shapes_2 + subid as i64 as usize * layout.PBRT_SHAPE_SIZE, subid, ro, rd, bt, out_si)
                    hr = hs
                } else {
                    let cvp: usize = curves.curve_resolve(curves_2, subid as i64, resolved_curve)
                    let hc: i32 = curves.curve_intersect(cvp, subid, ro, rd, bt, out_si)
                    hr = hc
                }
            }
            var bt1: f32 = 0.0
            var ha1: i32 = 0
            if hr != 0 {
                let new_t: f32 = mem.load_f32(out_si + layout.SURFACE_INTERACTION_T)
                bt1 = new_t
                ha1 = 1
            } else {
                bt1 = bt
                ha1 = ha
            }
            let li1: i32 = li + 1
            li = li1
            bt = bt1
            ha = ha1
        }
        // Coplanar intervals can overlap. Discard only pending nodes
        // beyond the current hit, preserving any closer sibling.
        while sp > 0 {
            let top: usize = todo + (sp - 1) as usize * layout.KD_TODO_SIZE
            if mem.load_f32(top + layout.KD_TODO_T_MIN) <= best_t_l { break }
            sp = sp - 1
        }
        if sp == 0 { return hit_any_l }
        let sp_pop: i32 = sp - 1
        let ptd: usize = todo + sp_pop as i64 as usize * layout.KD_TODO_SIZE
        let pop_n: i32 = mem.load_i32(ptd + layout.KD_TODO_NODE)
        let pop_t0: f32 = mem.load_f32(ptd + layout.KD_TODO_T_MIN)
        let pop_t1: f32 = mem.load_f32(ptd + layout.KD_TODO_T_MAX)
        node_i = pop_n
        tmin = pop_t0
        tmax = pop_t1
        sp = sp_pop
        best_t = best_t_l
        hit_any = hit_any_l
    }
    return hit_any_l
}

pub fn kdtree_intersect_p(bvh: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f32) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let todo: usize = mem.stack(768, 8)
    let t0_a: usize = mem.stack(4, 4)
    let t1_a: usize = mem.stack(4, 4)
    let meshes: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let shapes_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let curves_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
    let kd: usize = mem.load_usize(bvh + layout.PBRT_BVH_KDTREE)
    if kd == 0 {
        return 0
    }
    let nodes: usize = mem.load_usize(kd + layout.KD_TREE_NODES)
    let pidxs: usize = mem.load_usize(kd + layout.KD_TREE_PRIM_INDICES)
    let prims: usize = mem.load_usize(kd + layout.KD_TREE_PRIMS)
    let wb: rec.Bounds3f = codec.read_bounds3f(kd + layout.KD_TREE_WORLD_BOUNDS)
    if nodes == 0 {
        return 0
    }
    let bhit: i32 = kd_ray_box(wb, ro, rd, tmax_in, t0_a, t1_a)
    if bhit == 0 {
        return 0
    }
    let rt0: f32 = mem.load_f32(t0_a)
    let rt1: f32 = mem.load_f32(t1_a)
    let ix: f32 = 1.0 as f32 / rd.x
    let iy: f32 = 1.0 as f32 / rd.y
    let inv_d: rec.Vec3f = linalg_shims.vec3_make(ix, iy, 1.0 as f32 / rd.z)
    var node_i: i32 = 0
    var tmin: f32 = rt0
    var tmax: f32 = rt1
    var sp: i32 = 0
    var exit_trav_loop: i32 = 0
    loop {
        let nd: usize = nodes + node_i as i64 as usize * layout.KD_NODE_SIZE
        let fl: i32 = mem.load_i32(nd + layout.KD_NODE_FLAGS)
        let sp_f: f32 = mem.load_f32(nd + layout.KD_NODE_SPLIT)
        let ax: i32 = fl & 3
        if ax != 3 {
            let above: i32 = (fl as u32 >> 2 as u32) as i32
            let below: i32 = node_i + 1
            let o_ax: f32 = v3_ax(ro, ax)
            let d_ax: f32 = v3_ax(rd, ax)
            let id_ax: f32 = v3_ax(inv_d, ax)
            let parallel: bool = d_ax == 0.0 as f32
            let offset: f32 = sp_f - o_ax
            let on_split: bool = parallel && offset == 0.0 as f32
            let tplane: f32 = if parallel { 0.0 as f32 } else { if ffi.fabs_f32(id_ax) < mem.f32_from_bits(0x7f800000) { offset * id_ax } else { offset / d_ax } }
            let o_lt: bool = o_ax < sp_f
            let o_eq: bool = o_ax == sp_f
            let bfirst: bool = o_lt || (o_eq && (d_ax <= 0.0 as f32))
            let c_first: i32 = if bfirst { below } else { above }
            let c_second: i32 = if bfirst { above } else { below }
            let tp_gt: bool = tplane > tmax
            var next_n: i32 = 0
            var next_tmin: f32 = 0.0
            var next_tmax: f32 = 0.0
            var sp_desc: i32 = 0
            if !on_split && (tp_gt || !(tplane > 0.0 as f32)) {
                next_n = c_first
                next_tmin = tmin
                next_tmax = tmax
                sp_desc = sp
            } else {
                if !on_split && tplane < tmin {
                    next_n = c_second
                    next_tmin = tmin
                    next_tmax = tmax
                    sp_desc = sp
                } else {
                    if sp < 64 {
                        let td_p: usize = todo + sp as i64 as usize * layout.KD_TODO_SIZE
                        mem.store_i32(td_p + layout.KD_TODO_NODE, c_second)
                        mem.store_f32(td_p + layout.KD_TODO_T_MIN, if on_split { tmin } else { tplane })
                        mem.store_f32(td_p + layout.KD_TODO_T_MAX, tmax)
                        let sp1: i32 = sp + 1
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = if on_split { tmax } else { tplane }
                        sp_desc = sp1
                    } else {
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = if on_split { tmax } else { tplane }
                        sp_desc = sp
                    }
                }
            }
            node_i = next_n
            tmin = next_tmin
            tmax = next_tmax
            sp = sp_desc
            continue
        }
        let np_l: i32 = (fl as u32 >> 2 as u32) as i32
        let first_i: i32 = mem.f32_bits(sp_f) as i32
        var li: i32 = 0
        var exit_leaf_loop: i32 = 0
        loop {
            if li >= np_l {
                exit_leaf_loop = 0
                break
            }
            let pid: i32 = mem.load_i32(pidxs + (first_i + li) as i64 as usize * 4)
            let pr: usize = prims + pid as i64 as usize * layout.BVH_PRIM_REF_SIZE
            let mid: i32 = mem.load_i32(pr + layout.BVH_PRIM_REF_MESH_ID)
            let subid: i32 = mem.load_i32(pr + layout.BVH_PRIM_REF_TRIANGLE_ID)
            var hr: i32 = 0
            if mid >= 0 {
                let ht: i32 = shapes.tri_intersect_p(meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE, subid, ro, rd, tmax_in)
                hr = ht
            } else {
                if mid == -1 {
                    let hs: i32 = shapes.shape_intersect_p(shapes_2 + subid as i64 as usize * layout.PBRT_SHAPE_SIZE, ro, rd, tmax_in)
                    hr = hs
                } else {
                    let cvp: usize = curves.curve_resolve(curves_2, subid as i64, resolved_curve)
                    let hc: i32 = curves.curve_intersect_p(cvp, ro, rd, tmax_in)
                    hr = hc
                }
            }
            if hr != 0 {
                exit_leaf_loop = 1
                break
            }
            let li1: i32 = li + 1
            li = li1
        }
        if exit_leaf_loop != 0 {
            exit_trav_loop = 0
            break
        }
        if sp <= 0 {
            exit_trav_loop = 1
            break
        }
        let sp_pop: i32 = sp - 1
        let ptd: usize = todo + sp_pop as i64 as usize * layout.KD_TODO_SIZE
        let pop_n: i32 = mem.load_i32(ptd + layout.KD_TODO_NODE)
        let pop_t0: f32 = mem.load_f32(ptd + layout.KD_TODO_T_MIN)
        let pop_t1: f32 = mem.load_f32(ptd + layout.KD_TODO_T_MAX)
        node_i = pop_n
        tmin = pop_t0
        tmax = pop_t1
        sp = sp_pop
    }
    return (exit_trav_loop == 0) as i32
}
