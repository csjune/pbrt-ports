use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims
use render.curves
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

fn kd_build_rec(kd: usize, nbnd: rec.Bounds3f, pbounds: usize, pids: usize, n: i32, depth: i32) -> i32 {
    let nidx: i32 = kd_alloc_node(kd)
    if nidx < 0 {
        return -1
    }
    let is_leaf0: bool = n <= 4
    if !(is_leaf0 || (depth <= 0)) {
        let bmin: rec.Vec3f = nbnd.lo
        let bmax: rec.Vec3f = nbnd.hi
        let ax: i32 = linalg_shims.bounds3_longest_axis(nbnd)
        let lo_a: f32 = v3_ax(bmin, ax)
        let hi_a: f32 = v3_ax(bmax, ax)
        let span: f32 = hi_a - lo_a
        if span > 1e-6 as f32 {
            let sa_tot: f32 = linalg_shims.bounds3_surface_area(nbnd)
            if sa_tot > 0.0 as f32 {
                let inv_sa: f32 = 1.0 as f32 / sa_tot
                let leaf_cost: f32 = 80.0 as f32 * n as f32
                let o1: i32 = (ax + 1) % 3
                let o2: i32 = (ax + 2) % 3
                let d1_hi: f32 = v3_ax(bmax, o1)
                let d1_lo: f32 = v3_ax(bmin, o1)
                let d2_hi: f32 = v3_ax(bmax, o2)
                let d2_lo: f32 = v3_ax(bmin, o2)
                let d1: f32 = d1_hi - d1_lo
                let d2: f32 = d2_hi - d2_lo
                let d1d2: f32 = d1 * d2
                let d1p2: f32 = d1 + d2
                var ci: i32 = 1
                var best_c: f32 = leaf_cost
                var best_t: f32 = 0.0 as f32
                var best_ok: i32 = 0
                while !(ci >= 8) {
                    let t_sp: f32 = lo_a + ((ci as f32 * 0.125 as f32) * span)
                    var pi: i32 = 0
                    var nl: i32 = 0
                    var nr: i32 = 0
                    var nl1: i32 = 0
                    var nr1: i32 = 0
                    loop {
                        let pid: i32 = mem.load_i32(pids + pi as i64 as usize * 4)
                        let pb: rec.Bounds3f = codec.read_bounds3f(pbounds + pid as i64 as usize * layout.BOUNDS3F_SIZE)
                        let plo: f32 = v3_ax(pb.lo, ax)
                        let phi_v: f32 = v3_ax(pb.hi, ax)
                        let in_l: bool = plo <= t_sp
                        let in_r: bool = phi_v >= t_sp
                        nl1 = nl + in_l as i32
                        nr1 = nr + in_r as i32
                        let pi1: i32 = pi + 1
                        if !(pi1 < n) {
                            break
                        }
                        pi = pi1
                        nl = nl1
                        nr = nr1
                    }
                    let dl: f32 = t_sp - lo_a
                    let dr: f32 = hi_a - t_sp
                    let sl: f32 = 2.0 as f32 * (d1d2 + (dl * d1p2))
                    let sr: f32 = 2.0 as f32 * (d1d2 + (dr * d1p2))
                    let pl: f32 = sl * inv_sa
                    let pr: f32 = sr * inv_sa
                    let cl: f32 = pl * nl1 as f32
                    let csum: f32 = cl + (pr * nr1 as f32)
                    let ez0: bool = nl1 == 0
                    let ebon: f32 = if ez0 || (nr1 == 0) { 0.5 as f32 } else { 1.0 as f32 }
                    let cost: f32 = 15.0 as f32 + (ebon * (80.0 as f32 * csum))
                    let red_l: bool = nl1 < n
                    let reduces: bool = red_l || (nr1 < n)
                    let better: bool = (cost < best_c) && reduces
                    let best_c1: f32 = if better { cost } else { best_c }
                    let best_t1: f32 = if better { t_sp } else { best_t }
                    let best_ok1: i32 = if better { 1 } else { best_ok }
                    let ci1: i32 = ci + 1
                    ci = ci1
                    best_c = best_c1
                    best_t = best_t1
                    best_ok = best_ok1
                }
                if best_ok != 0 {
                    let sbytes: i64 = n as i64 << 2
                    let l_ids: usize = ffi.lml_alloc_zero_with_hugepage_hint(sbytes)
                    let r_ids: usize = ffi.lml_alloc_zero_with_hugepage_hint(sbytes)
                    let ln: bool = l_ids == 0
                    if ln || (r_ids == 0) {
                        ffi.lml_free(l_ids)
                        ffi.lml_free(r_ids)
                        return -1
                    }
                    var qi: i32 = 0
                    var ql: i32 = 0
                    var qr: i32 = 0
                    var ql1: i32 = 0
                    var qr1: i32 = 0
                    loop {
                        let qpid: i32 = mem.load_i32(pids + qi as i64 as usize * 4)
                        let qpb: rec.Bounds3f = codec.read_bounds3f(pbounds + qpid as i64 as usize * layout.BOUNDS3F_SIZE)
                        let qlo: f32 = v3_ax(qpb.lo, ax)
                        let qhi: f32 = v3_ax(qpb.hi, ax)
                        if qlo <= best_t {
                            mem.store_i32(l_ids + ql as i64 as usize * 4, qpid)
                            let ql_a: i32 = ql + 1
                            ql1 = ql_a
                        } else {
                            ql1 = ql
                        }
                        if qhi >= best_t {
                            mem.store_i32(r_ids + qr as i64 as usize * 4, qpid)
                            let qr_a: i32 = qr + 1
                            qr1 = qr_a
                        } else {
                            qr1 = qr
                        }
                        let qi1: i32 = qi + 1
                        if !(qi1 < n) {
                            break
                        }
                        qi = qi1
                        ql = ql1
                        qr = qr1
                    }
                    let is_ax0: bool = ax == 0
                    let is_ax1: bool = ax == 1
                    let lmx: f32 = if is_ax0 { best_t } else { bmax.x }
                    let lmy: f32 = if is_ax1 { best_t } else { bmax.y }
                    let is_ax2: bool = ax == 2
                    let lmz: f32 = if is_ax2 { best_t } else { bmax.z }
                    let lmax: rec.Vec3f = linalg_shims.vec3_make(lmx, lmy, lmz)
                    let lb0: rec.Bounds3f = rec.Bounds3f { lo: bmin, hi: rec.zero_vec3f() }
                    let lbnd: rec.Bounds3f = vec.with_bounds3f_1(lb0, lmax)
                    let rmx: f32 = if is_ax0 { best_t } else { bmin.x }
                    let rmy: f32 = if is_ax1 { best_t } else { bmin.y }
                    let rmz: f32 = if is_ax2 { best_t } else { bmin.z }
                    let rmin: rec.Vec3f = linalg_shims.vec3_make(rmx, rmy, rmz)
                    let rb0: rec.Bounds3f = rec.Bounds3f { lo: rmin, hi: rec.zero_vec3f() }
                    let rbnd: rec.Bounds3f = vec.with_bounds3f_1(rb0, bmax)
                    let d1_rec: i32 = depth - 1
                    let lchild: i32 = kd_build_rec(kd, lbnd, pbounds, l_ids, ql1, d1_rec)
                    ffi.lml_free(l_ids)
                    if lchild < 0 {
                        ffi.lml_free(r_ids)
                        return -1
                    }
                    let rchild: i32 = kd_build_rec(kd, rbnd, pbounds, r_ids, qr1, d1_rec)
                    ffi.lml_free(r_ids)
                    if rchild < 0 {
                        return -1
                    }
                    let nodes2: usize = mem.load_usize(kd + layout.KD_TREE_NODES)
                    let nd2: usize = nodes2 + nidx as i64 as usize * layout.KD_NODE_SIZE
                    let fl_i: i32 = (rchild << 2) | ax
                    mem.store_i32(nd2 + layout.KD_NODE_FLAGS, fl_i)
                    mem.store_f32(nd2 + layout.KD_NODE_SPLIT, best_t)
                    return nidx
                }
            }
        }
    }
    let first: i32 = kd_push_indices(kd, pids, n)
    if first < 0 {
        return -1
    }
    let nodes: usize = mem.load_usize(kd + layout.KD_TREE_NODES)
    let nd: usize = nodes + nidx as i64 as usize * layout.KD_NODE_SIZE
    let fl: i32 = (n << 2) | 3
    mem.store_i32(nd + layout.KD_NODE_FLAGS, fl)
    mem.store_f32(nd + layout.KD_NODE_SPLIT, mem.f32_from_bits(first as u32))
    return nidx
}

pub fn kdtree_build(bvh: usize, meshes: usize, n_meshes: i32, shapes_2: usize, n_shapes: i32, curves_2: usize, n_curves: i32) {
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
    let root: i32 = kd_build_rec(kd, wb_c, pbounds, init_ids, ntot, 24)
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
    let p0: rec.Vec3f = b.lo
    let p1: rec.Vec3f = b.hi
    let ox: f32 = ro.x
    let oy: f32 = ro.y
    let oz: f32 = ro.z
    let dx: f32 = rd.x
    let dy: f32 = rd.y
    let dz: f32 = rd.z
    let d2x: f32 = dx * dx
    let d2y: f32 = dy * dy
    let d2z: f32 = dz * dz
    let zdir: bool = !(((d2x + d2y) + d2z) > 0.0 as f32)
    let tm_bad: bool = !(tmax > 0.0 as f32)
    let ro_nan: bool = ((ox + oy) + oz) != ((ox + oy) + oz) || 0.0 as f32 != 0.0 as f32
    if (zdir || tm_bad) || ro_nan {
        return 0
    }
    let bx0: f32 = p0.x
    let by0: f32 = p0.y
    let bz0: f32 = p0.z
    let bx1: f32 = p1.x
    let by1: f32 = p1.y
    let bz1: f32 = p1.z
    var txmin: f32 = 0.0
    var txmax: f32 = 0.0
    if dx == 0.0 as f32 {
        let x_lt: bool = !(ox >= bx0)
        if x_lt || !(ox <= bx1) {
            return 0
        }
        txmin = mem.f32_from_bits(0xff800000)
        txmax = mem.f32_from_bits(0x7f800000)
    } else {
        let ix: f32 = 1.0 as f32 / dx
        let tx0a: f32 = bx0 - ox
        let tx1a: f32 = bx1 - ox
        let tx0b: f32 = tx0a * ix
        let tx1b: f32 = tx1a * ix
        let txmin_nz: f32 = ffi.minnum_f32(tx0b, tx1b)
        let txmax_nz: f32 = ffi.maxnum_f32(tx0b, tx1b)
        txmin = txmin_nz
        txmax = txmax_nz
    }
    var tymin: f32 = 0.0
    var tymax: f32 = 0.0
    if dy == 0.0 as f32 {
        let y_lt: bool = !(oy >= by0)
        if y_lt || !(oy <= by1) {
            return 0
        }
        tymin = mem.f32_from_bits(0xff800000)
        tymax = mem.f32_from_bits(0x7f800000)
    } else {
        let iy: f32 = 1.0 as f32 / dy
        let ty0a: f32 = by0 - oy
        let ty1a: f32 = by1 - oy
        let ty0b: f32 = ty0a * iy
        let ty1b: f32 = ty1a * iy
        let tymin_nz: f32 = ffi.minnum_f32(ty0b, ty1b)
        let tymax_nz: f32 = ffi.maxnum_f32(ty0b, ty1b)
        tymin = tymin_nz
        tymax = tymax_nz
    }
    var tzmin: f32 = 0.0
    var tzmax: f32 = 0.0
    if dz == 0.0 as f32 {
        let z_lt: bool = !(oz >= bz0)
        if z_lt || !(oz <= bz1) {
            return 0
        }
        tzmin = mem.f32_from_bits(0xff800000)
        tzmax = mem.f32_from_bits(0x7f800000)
    } else {
        let iz: f32 = 1.0 as f32 / dz
        let tz0a: f32 = bz0 - oz
        let tz1a: f32 = bz1 - oz
        let tz0b: f32 = tz0a * iz
        let tz1b: f32 = tz1a * iz
        let tzmin_nz: f32 = ffi.minnum_f32(tz0b, tz1b)
        let tzmax_nz: f32 = ffi.maxnum_f32(tz0b, tz1b)
        tzmin = tzmin_nz
        tzmax = tzmax_nz
    }
    let un0: bool = txmin != txmin || txmax != txmax
    let un1: bool = tymin != tymin || tymax != tymax
    let un2: bool = tzmin != tzmin || tzmax != tzmax
    if (un0 || un1) || un2 {
        return 0
    }
    let t0a: f32 = ffi.maxnum_f32(0.0 as f32, txmin)
    let t0b: f32 = ffi.maxnum_f32(t0a, tymin)
    let t0: f32 = ffi.maxnum_f32(t0b, tzmin)
    let t1a: f32 = ffi.minnum_f32(tmax, txmax)
    let t1b: f32 = ffi.minnum_f32(t1a, tymax)
    let t1: f32 = ffi.minnum_f32(t1b, tzmax)
    if !(t0 <= t1) {
        return 0
    }
    mem.store_f32(out_t0, t0)
    mem.store_f32(out_t1, t1)
    return 1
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
    var exit_trav_loop: i32 = 0
    var hit_any_l: i32 = 0
    loop {
        if !(tmin <= best_t) {
            exit_trav_loop = 0
            break
        }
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
            let tplane: f32 = (sp_f - o_ax) * id_ax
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
            if tp_gt || !(tplane > 0.0 as f32) {
                next_n = c_first
                next_tmin = tmin
                next_tmax = tmax
                sp_desc = sp
            } else {
                if tplane < tmin {
                    next_n = c_second
                    next_tmin = tmin
                    next_tmax = tmax
                    sp_desc = sp
                } else {
                    if sp < 64 {
                        let td_p: usize = todo + sp as i64 as usize * layout.KD_TODO_SIZE
                        mem.store_i32(td_p + layout.KD_TODO_NODE, c_second)
                        mem.store_f32(td_p + layout.KD_TODO_T_MIN, tplane)
                        mem.store_f32(td_p + layout.KD_TODO_T_MAX, tmax)
                        let sp1: i32 = sp + 1
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = tplane
                        sp_desc = sp1
                    } else {
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = tplane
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
        best_t = best_t_l
        hit_any = hit_any_l
    }
    return if exit_trav_loop == 0 { hit_any } else { hit_any_l }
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
            let tplane: f32 = (sp_f - o_ax) * id_ax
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
            if tp_gt || !(tplane > 0.0 as f32) {
                next_n = c_first
                next_tmin = tmin
                next_tmax = tmax
                sp_desc = sp
            } else {
                if tplane < tmin {
                    next_n = c_second
                    next_tmin = tmin
                    next_tmax = tmax
                    sp_desc = sp
                } else {
                    if sp < 64 {
                        let td_p: usize = todo + sp as i64 as usize * layout.KD_TODO_SIZE
                        mem.store_i32(td_p + layout.KD_TODO_NODE, c_second)
                        mem.store_f32(td_p + layout.KD_TODO_T_MIN, tplane)
                        mem.store_f32(td_p + layout.KD_TODO_T_MAX, tmax)
                        let sp1: i32 = sp + 1
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = tplane
                        sp_desc = sp1
                    } else {
                        next_n = c_first
                        next_tmin = tmin
                        next_tmax = tplane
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
