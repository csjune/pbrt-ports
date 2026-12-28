use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use render.accel_extra
use render.curves
use render.materials
use render.shapes
use render.shapes_ext
use runtime.args_log
use std.native as mem

// Exact inline pbrt_gamma(n) = (n * 2^-24) / (1 - n * 2^-24) -> constant-folds at O3.
fn gamma_const(n: i32) -> f64 {
    let ne: f64 = n as f64 * 1.1102230246251565e-16
    return ne / (1.0 - ne)
}

fn fmin_s(a: f64, b: f64) -> f64 {
    return if a < b { a } else { b }
}

fn fmax_s(a: f64, b: f64) -> f64 {
    return if a > b { a } else { b }
}

fn vmin4(a: rec.F64x4, b: rec.F64x4) -> rec.F64x4 {
    let r: rec.F64x4 = ffi.minimumnum_v4f64(a, b)
    return r
}

fn vmax4(a: rec.F64x4, b: rec.F64x4) -> rec.F64x4 {
    let r: rec.F64x4 = ffi.maximumnum_v4f64(a, b)
    return r
}

fn v4_inf_pos() -> rec.F64x4 {
    return rec.F64x4 { x: mem.f64_from_bits(0x7ff0000000000000), y: mem.f64_from_bits(0x7ff0000000000000), z: mem.f64_from_bits(0x7ff0000000000000), w: 0.0 }
}

fn v4_inf_neg() -> rec.F64x4 {
    return rec.F64x4 { x: mem.f64_from_bits(0xfff0000000000000), y: mem.f64_from_bits(0xfff0000000000000), z: mem.f64_from_bits(0xfff0000000000000), w: 0.0 }
}

fn v4_to_bounds3(mn: rec.F64x4, mx: rec.F64x4) -> rec.Bounds3f {
    let v0: rec.Vec3f = rec.Vec3f { x: mn.x, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, mn.y)
    let vn: rec.Vec3f = vec.with_vec3f_2(v1, mn.z)
    let w0: rec.Vec3f = rec.Vec3f { x: mx.x, y: 0.0, z: 0.0 }
    let w1: rec.Vec3f = vec.with_vec3f_1(w0, mx.y)
    let vx: rec.Vec3f = vec.with_vec3f_2(w1, mx.z)
    let b0: rec.Bounds3f = rec.Bounds3f { lo: vn, hi: rec.zero_vec3f() }
    let b1: rec.Bounds3f = vec.with_bounds3f_1(b0, vx)
    return b1
}

fn box_sa_v4(mn: rec.F64x4, mx: rec.F64x4) -> f64 {
    let mn_z: rec.F64x4 = vec.with_f64x4_3(mn, 0.0)
    let mx_z: rec.F64x4 = vec.with_f64x4_3(mx, 0.0)
    let d: rec.F64x4 = vec.fsub_f64x4(mx_z, mn_z)
    let dx: f64 = d.x
    let dy: f64 = d.y
    let dz: f64 = d.z
    let bx: bool = !(dx >= 0.0)
    let by: bool = !(dy >= 0.0)
    let bz: bool = !(dz >= 0.0)
    let bad: bool = (bx || by) || bz
    let xy: f64 = dx * dy
    let xz: f64 = xy + (dx * dz)
    return if bad { 0.0 } else { 2.0 * (xz + (dy * dz)) }
}

fn v4_max_dim(mn: rec.F64x4, mx: rec.F64x4) -> i32 {
    let d: rec.F64x4 = vec.fsub_f64x4(mx, mn)
    let dx: f64 = d.x
    let dy: f64 = d.y
    let dz: f64 = d.z
    let x_gt_y: bool = dx > dy
    let x_gt_z: bool = dx > dz
    let y_gt_z: bool = dy > dz
    let rx: i32 = if x_gt_z { 0 } else { 2 }
    return if x_gt_y { rx } else { if y_gt_z { 1 } else { 2 } }
}

fn v4_axis(v: rec.F64x4, ax: i32) -> f64 {
    let is0: bool = ax == 0
    let r: f64 = if is0 { v.x } else { if ax == 1 { v.y } else { v.z } }
    return r
}

fn pack_build_prim(dst: usize, mid: i32, tid: i32, box: rec.Bounds3f) {
    let mn: rec.Vec3f = box.lo
    let mx: rec.Vec3f = box.hi
    let mf: f64 = mem.f64_from_bits(mid as u32 as i64 as u64)
    let tf: f64 = mem.f64_from_bits(tid as u32 as i64 as u64)
    let v0: rec.F64x4 = rec.F64x4 { x: mn.x, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F64x4 = vec.with_f64x4_1(v0, mn.y)
    let v2: rec.F64x4 = vec.with_f64x4_2(v1, mn.z)
    let pmin: rec.F64x4 = vec.with_f64x4_3(v2, mf)
    let w0: rec.F64x4 = rec.F64x4 { x: mx.x, y: 0.0, z: 0.0, w: 0.0 }
    let w1: rec.F64x4 = vec.with_f64x4_1(w0, mx.y)
    let w2: rec.F64x4 = vec.with_f64x4_2(w1, mx.z)
    let pmax: rec.F64x4 = vec.with_f64x4_3(w2, tf)
    codec.write_f64x4(dst + layout.BVH_BUILD_PRIM_PMIN_MID, pmin)
    codec.write_f64x4(dst + layout.BVH_BUILD_PRIM_PMAX_TID, pmax)
}

// Vectorized <4 x float> bounds & 2*centroid bounds reduction over bprims[start..end)
fn compute_bounds_v4(bprims: usize, start: i32, end: i32, out_bmin: usize, out_bmax: usize, out_c2min: usize, out_c2max: usize) {
    let inf_p: rec.F64x4 = v4_inf_pos()
    let inf_n: rec.F64x4 = v4_inf_neg()
    let s64: i64 = start as i64
    let e64: i64 = end as i64
    if s64 >= e64 {
        codec.write_f64x4(out_bmin, inf_p)
        codec.write_f64x4(out_bmax, inf_n)
        codec.write_f64x4(out_c2min, inf_p)
        codec.write_f64x4(out_c2max, inf_n)
        return
    }
    var i: i64 = s64
    var bmn: rec.F64x4 = inf_p
    var bmx: rec.F64x4 = inf_n
    var cmn: rec.F64x4 = inf_p
    var cmx: rec.F64x4 = inf_n
    var bmn1: rec.F64x4 = rec.zero_f64x4()
    var bmx1: rec.F64x4 = rec.zero_f64x4()
    var cmn1: rec.F64x4 = rec.zero_f64x4()
    var cmx1: rec.F64x4 = rec.zero_f64x4()
    loop {
        let bp: usize = bprims + i as usize * layout.BVH_BUILD_PRIM_SIZE
        let vmn: rec.F64x4 = codec.read_f64x4(bp + layout.BVH_BUILD_PRIM_PMIN_MID)
        let vmx: rec.F64x4 = codec.read_f64x4(bp + layout.BVH_BUILD_PRIM_PMAX_TID)
        let vmn_z: rec.F64x4 = vec.with_f64x4_3(vmn, 0.0)
        let vmx_z: rec.F64x4 = vec.with_f64x4_3(vmx, 0.0)
        bmn1 = vmin4(bmn, vmn_z)
        bmx1 = vmax4(bmx, vmx_z)
        let c2v: rec.F64x4 = vec.fadd_f64x4(vmn_z, vmx_z)
        cmn1 = vmin4(cmn, c2v)
        cmx1 = vmax4(cmx, c2v)
        let i1: i64 = i + 1
        if !(i1 < e64) {
            break
        }
        i = i1
        bmn = bmn1
        bmx = bmx1
        cmn = cmn1
        cmx = cmx1
    }
    codec.write_f64x4(out_bmin, bmn1)
    codec.write_f64x4(out_bmax, bmx1)
    codec.write_f64x4(out_c2min, cmn1)
    codec.write_f64x4(out_c2max, cmx1)
}

fn box_empty() -> rec.Bounds3f {
    let mn0: rec.Vec3f = rec.Vec3f { x: mem.f64_from_bits(0x7ff0000000000000), y: 0.0, z: 0.0 }
    let mn1: rec.Vec3f = vec.with_vec3f_1(mn0, mem.f64_from_bits(0x7ff0000000000000))
    let mn: rec.Vec3f = vec.with_vec3f_2(mn1, mem.f64_from_bits(0x7ff0000000000000))
    let mx0: rec.Vec3f = rec.Vec3f { x: mem.f64_from_bits(0xfff0000000000000), y: 0.0, z: 0.0 }
    let mx1: rec.Vec3f = vec.with_vec3f_1(mx0, mem.f64_from_bits(0xfff0000000000000))
    let mx: rec.Vec3f = vec.with_vec3f_2(mx1, mem.f64_from_bits(0xfff0000000000000))
    let b0: rec.Bounds3f = rec.Bounds3f { lo: mn, hi: rec.zero_vec3f() }
    let b1: rec.Bounds3f = vec.with_bounds3f_1(b0, mx)
    return b1
}

fn box_union_box(a: rec.Bounds3f, b: rec.Bounds3f) -> rec.Bounds3f {
    let amn: rec.Vec3f = a.lo
    let amx: rec.Vec3f = a.hi
    let bmn: rec.Vec3f = b.lo
    let bmx: rec.Vec3f = b.hi
    let nx: f64 = fmin_s(amn.x, bmn.x)
    let ny: f64 = fmin_s(amn.y, bmn.y)
    let nz: f64 = fmin_s(amn.z, bmn.z)
    let xx: f64 = fmax_s(amx.x, bmx.x)
    let xy: f64 = fmax_s(amx.y, bmx.y)
    let xz: f64 = fmax_s(amx.z, bmx.z)
    let mn0: rec.Vec3f = rec.Vec3f { x: nx, y: 0.0, z: 0.0 }
    let mn1: rec.Vec3f = vec.with_vec3f_1(mn0, ny)
    let mn: rec.Vec3f = vec.with_vec3f_2(mn1, nz)
    let mx0: rec.Vec3f = rec.Vec3f { x: xx, y: 0.0, z: 0.0 }
    let mx1: rec.Vec3f = vec.with_vec3f_1(mx0, xy)
    let mx: rec.Vec3f = vec.with_vec3f_2(mx1, xz)
    let r0: rec.Bounds3f = rec.Bounds3f { lo: mn, hi: rec.zero_vec3f() }
    let r1: rec.Bounds3f = vec.with_bounds3f_1(r0, mx)
    return r1
}

fn box_sa(b: rec.Bounds3f) -> f64 {
    let mn: rec.Vec3f = b.lo
    let mx: rec.Vec3f = b.hi
    let dx: f64 = mx.x - mn.x
    let dy: f64 = mx.y - mn.y
    let dz: f64 = mx.z - mn.z
    let bx: bool = !(dx >= 0.0)
    let by: bool = !(dy >= 0.0)
    let bz: bool = !(dz >= 0.0)
    let bad: bool = (bx || by) || bz
    let xy: f64 = dx * dy
    let xz: f64 = xy + (dx * dz)
    return if bad { 0.0 } else { 2.0 * (xz + (dy * dz)) }
}

fn box_max_dim(b: rec.Bounds3f) -> i32 {
    let mn: rec.Vec3f = b.lo
    let mx: rec.Vec3f = b.hi
    let dx: f64 = mx.x - mn.x
    let dy: f64 = mx.y - mn.y
    let dz: f64 = mx.z - mn.z
    let x_gt_y: bool = dx > dy
    let x_gt_z: bool = dx > dz
    let y_gt_z: bool = dy > dz
    let rx: i32 = if x_gt_z { 0 } else { 2 }
    return if x_gt_y { rx } else { if y_gt_z { 1 } else { 2 } }
}

fn v3_axis(v: rec.Vec3f, ax: i32) -> f64 {
    let is0: bool = ax == 0
    let r: f64 = if is0 { v.x } else { if ax == 1 { v.y } else { v.z } }
    return r
}

// Fast Hoare 2-pointer partition of 32B-aligned bprims[start..end) by ((c2[dim] - c2min) * inv_ext) < thresh
// Simultaneously computes exact <4 x float> (bmin, bmax, c2min, c2max) for both Left and Right children in 1 pass.
fn hoare_partition_bprims_bounds(bprims: usize, start: i32, end: i32, dim: i32, split_thresh2: f64, out_lbmn: usize, out_lbmx: usize, out_lc2mn: usize, out_lc2mx: usize, out_rbmn: usize, out_rbmx: usize, out_rc2mn: usize, out_rc2mx: usize) -> i32 {
    let inf_p: rec.F64x4 = v4_inf_pos()
    let inf_n: rec.F64x4 = v4_inf_neg()
    let dim64: i64 = dim as u32 as i64
    let hi_init: i32 = end - 1
    var lo: i32 = start
    var hi: i32 = hi_init
    var lbmn_o: rec.F64x4 = inf_p
    var lbmx_o: rec.F64x4 = inf_n
    var lc2mn_o: rec.F64x4 = inf_p
    var lc2mx_o: rec.F64x4 = inf_n
    var rbmn_o: rec.F64x4 = inf_p
    var rbmx_o: rec.F64x4 = inf_n
    var rc2mn_o: rec.F64x4 = inf_p
    var rc2mx_o: rec.F64x4 = inf_n
    var li: i32 = 0
    var lbmn_l: rec.F64x4 = rec.zero_f64x4()
    var lbmx_l: rec.F64x4 = rec.zero_f64x4()
    var lc2mn_l: rec.F64x4 = rec.zero_f64x4()
    var lc2mx_l: rec.F64x4 = rec.zero_f64x4()
    var rbmn_fin: rec.F64x4 = rec.zero_f64x4()
    var rbmx_fin: rec.F64x4 = rec.zero_f64x4()
    var rc2mn_fin: rec.F64x4 = rec.zero_f64x4()
    var rc2mx_fin: rec.F64x4 = rec.zero_f64x4()
    var l_mn_z: rec.F64x4 = rec.zero_f64x4()
    var l_mx_z: rec.F64x4 = rec.zero_f64x4()
    var l_c2: rec.F64x4 = rec.zero_f64x4()
    var exit_outer: i32 = 0
    var rbmn_c: rec.F64x4 = rec.zero_f64x4()
    var rbmx_c: rec.F64x4 = rec.zero_f64x4()
    var rc2mn_c: rec.F64x4 = rec.zero_f64x4()
    var rc2mx_c: rec.F64x4 = rec.zero_f64x4()
    loop {
        li = lo
        lbmn_l = lbmn_o
        lbmx_l = lbmx_o
        lc2mn_l = lc2mn_o
        lc2mx_l = lc2mx_o
        var exit_scan_lo: i32 = 0
        var lp0: usize = 0
        var lp1: usize = 0
        var l_mn: rec.F64x4 = rec.zero_f64x4()
        var l_mx: rec.F64x4 = rec.zero_f64x4()
        loop {
            if !(li <= hi) {
                rbmn_fin = rbmn_o
                rbmx_fin = rbmx_o
                rc2mn_fin = rc2mn_o
                rc2mx_fin = rc2mx_o
                exit_scan_lo = 0
                break
            }
            let lp: usize = bprims + li as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
            lp0 = lp + layout.BVH_BUILD_PRIM_PMIN_MID
            lp1 = lp + layout.BVH_BUILD_PRIM_PMAX_TID
            let la0: f64 = mem.load_f64(lp0 + dim64 as usize * 8)
            let la1: f64 = mem.load_f64(lp1 + dim64 as usize * 8)
            let lca: f64 = la0 + la1
            l_mn = codec.read_f64x4(lp0)
            l_mx = codec.read_f64x4(lp1)
            l_mn_z = vec.with_f64x4_3(l_mn, 0.0)
            l_mx_z = vec.with_f64x4_3(l_mx, 0.0)
            l_c2 = vec.fadd_f64x4(l_mn_z, l_mx_z)
            if !(lca < split_thresh2) {
                exit_scan_lo = 1
                break
            }
            let lbmn_la: rec.F64x4 = vmin4(lbmn_l, l_mn_z)
            let lbmx_la: rec.F64x4 = vmax4(lbmx_l, l_mx_z)
            let lc2mn_la: rec.F64x4 = vmin4(lc2mn_l, l_c2)
            let lc2mx_la: rec.F64x4 = vmax4(lc2mx_l, l_c2)
            let li1: i32 = li + 1
            li = li1
            lbmn_l = lbmn_la
            lbmx_l = lbmx_la
            lc2mn_l = lc2mn_la
            lc2mx_l = lc2mx_la
        }
        if exit_scan_lo == 0 {
            exit_outer = 0
            break
        }
        if li >= hi {
            rbmn_c = rbmn_o
            rbmx_c = rbmx_o
            rc2mn_c = rc2mn_o
            rc2mx_c = rc2mx_o
            exit_outer = 1
            break
        }
        var ri: i32 = hi
        var rbmn_h: rec.F64x4 = rbmn_o
        var rbmx_h: rec.F64x4 = rbmx_o
        var rc2mn_h: rec.F64x4 = rc2mn_o
        var rc2mx_h: rec.F64x4 = rc2mx_o
        var exit_scan_hi: i32 = 0
        var rp0: usize = 0
        var rp1: usize = 0
        var r_mn: rec.F64x4 = rec.zero_f64x4()
        var r_mx: rec.F64x4 = rec.zero_f64x4()
        var r_mn_z: rec.F64x4 = rec.zero_f64x4()
        var r_mx_z: rec.F64x4 = rec.zero_f64x4()
        var r_c2: rec.F64x4 = rec.zero_f64x4()
        loop {
            if !(ri > li) {
                rbmn_c = rbmn_h
                rbmx_c = rbmx_h
                rc2mn_c = rc2mn_h
                rc2mx_c = rc2mx_h
                exit_scan_hi = 0
                break
            }
            let rp: usize = bprims + ri as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
            rp0 = rp + layout.BVH_BUILD_PRIM_PMIN_MID
            rp1 = rp + layout.BVH_BUILD_PRIM_PMAX_TID
            let ra0: f64 = mem.load_f64(rp0 + dim64 as usize * 8)
            let ra1: f64 = mem.load_f64(rp1 + dim64 as usize * 8)
            let rca: f64 = ra0 + ra1
            r_mn = codec.read_f64x4(rp0)
            r_mx = codec.read_f64x4(rp1)
            r_mn_z = vec.with_f64x4_3(r_mn, 0.0)
            r_mx_z = vec.with_f64x4_3(r_mx, 0.0)
            r_c2 = vec.fadd_f64x4(r_mn_z, r_mx_z)
            if rca < split_thresh2 {
                exit_scan_hi = 1
                break
            }
            let rbmn_ha: rec.F64x4 = vmin4(rbmn_h, r_mn_z)
            let rbmx_ha: rec.F64x4 = vmax4(rbmx_h, r_mx_z)
            let rc2mn_ha: rec.F64x4 = vmin4(rc2mn_h, r_c2)
            let rc2mx_ha: rec.F64x4 = vmax4(rc2mx_h, r_c2)
            let ri1: i32 = ri - 1
            ri = ri1
            rbmn_h = rbmn_ha
            rbmx_h = rbmx_ha
            rc2mn_h = rc2mn_ha
            rc2mx_h = rc2mx_ha
        }
        if exit_scan_hi == 0 {
            exit_outer = 1
            break
        }
        codec.write_f64x4(lp0, r_mn)
        codec.write_f64x4(lp1, r_mx)
        codec.write_f64x4(rp0, l_mn)
        codec.write_f64x4(rp1, l_mx)
        let lbmn_sw: rec.F64x4 = vmin4(lbmn_l, r_mn_z)
        let lbmx_sw: rec.F64x4 = vmax4(lbmx_l, r_mx_z)
        let lc2mn_sw: rec.F64x4 = vmin4(lc2mn_l, r_c2)
        let lc2mx_sw: rec.F64x4 = vmax4(lc2mx_l, r_c2)
        let rbmn_sw: rec.F64x4 = vmin4(rbmn_h, l_mn_z)
        let rbmx_sw: rec.F64x4 = vmax4(rbmx_h, l_mx_z)
        let rc2mn_sw: rec.F64x4 = vmin4(rc2mn_h, l_c2)
        let rc2mx_sw: rec.F64x4 = vmax4(rc2mx_h, l_c2)
        let lo_next: i32 = li + 1
        let hi_next: i32 = ri - 1
        lo = lo_next
        hi = hi_next
        lbmn_o = lbmn_sw
        lbmx_o = lbmx_sw
        lc2mn_o = lc2mn_sw
        lc2mx_o = lc2mx_sw
        rbmn_o = rbmn_sw
        rbmx_o = rbmx_sw
        rc2mn_o = rc2mn_sw
        rc2mx_o = rc2mx_sw
    }
    if exit_outer != 0 {
        let rbmn_f: rec.F64x4 = vmin4(rbmn_c, l_mn_z)
        let rbmx_f: rec.F64x4 = vmax4(rbmx_c, l_mx_z)
        let rc2mn_f: rec.F64x4 = vmin4(rc2mn_c, l_c2)
        let rc2mx_f: rec.F64x4 = vmax4(rc2mx_c, l_c2)
        rbmn_fin = rbmn_f
        rbmx_fin = rbmx_f
        rc2mn_fin = rc2mn_f
        rc2mx_fin = rc2mx_f
    }
    codec.write_f64x4(out_lbmn, lbmn_l)
    codec.write_f64x4(out_lbmx, lbmx_l)
    codec.write_f64x4(out_lc2mn, lc2mn_l)
    codec.write_f64x4(out_lc2mx, lc2mx_l)
    codec.write_f64x4(out_rbmn, rbmn_fin)
    codec.write_f64x4(out_rbmx, rbmx_fin)
    codec.write_f64x4(out_rc2mn, rc2mn_fin)
    codec.write_f64x4(out_rc2mx, rc2mx_fin)
    return li
}

// Recursive 12-bucket SAH builder directly emitting DFS pre-order LinearBVHNode array.
// Receives exact (bmin, bmax, c2min, c2max) from parent partition (zero bounds_loop.),
// zeroes lane 3 before all FP ops (zero denormal vsubps assists.), and applies the leaf cost after SAH partition selection.
fn bvh_build_rec(bprims: usize, start: i32, end: i32, depth: i32, leaf_stop: i32, bmin_in: rec.F64x4, bmax_in: rec.F64x4, c2min_in: rec.F64x4, c2max_in: rec.F64x4, nodes: usize, node_cnt_p: usize, ordered: usize, ord_cnt_p: usize) -> i32 {
    let bk_min: usize = mem.stack(384, 32)
    let bk_max: usize = mem.stack(384, 32)
    let bk_cnt: usize = mem.stack(48, 16)
    let costs: usize = mem.stack(88, 8)
    let lbmn_a: usize = mem.stack(32, 32)
    let lbmx_a: usize = mem.stack(32, 32)
    let lc2mn_a: usize = mem.stack(32, 32)
    let lc2mx_a: usize = mem.stack(32, 32)
    let rbmn_a: usize = mem.stack(32, 32)
    let rbmx_a: usize = mem.stack(32, 32)
    let rc2mn_a: usize = mem.stack(32, 32)
    let rc2mx_a: usize = mem.stack(32, 32)
    let my_idx: i32 = mem.load_i32(node_cnt_p)
    mem.store_i32(node_cnt_p, my_idx + 1)
    let node_p: usize = nodes + my_idx as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
    let box_n: rec.Bounds3f = v4_to_bounds3(bmin_in, bmax_in)
    let n_prims: i32 = end - start
    codec.write_bounds3f(node_p + layout.LINEAR_BVH_NODE_BOUNDS, box_n)
    let le_leaf: bool = n_prims <= leaf_stop
    let deep_cap: bool = depth >= 126
    if !(le_leaf || (deep_cap && (n_prims <= 8190))) {
        var visit_equal_split: bool = false
        var visit_build_children: bool = false
        let dim: i32 = v4_max_dim(c2min_in, c2max_in)
        let c2min: f64 = v4_axis(c2min_in, dim)
        let c2max: f64 = v4_axis(c2max_in, dim)
        let c2ext: f64 = c2max - c2min
        var mid_f: i32 = 0
        if !(c2ext > 0.0) {
            if !(n_prims <= 255) {
                visit_equal_split = true
            }
        } else {
            if depth >= 64 {
                visit_equal_split = true
            } else {
                if n_prims == 2 {
                    let s1_32: i32 = start + 1
                    let bp0: usize = bprims + start as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
                    let bp1: usize = bprims + s1_32 as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
                    let bp0_0: usize = bp0 + layout.BVH_BUILD_PRIM_PMIN_MID
                    let bp0_1: usize = bp0 + layout.BVH_BUILD_PRIM_PMAX_TID
                    let bp1_0: usize = bp1 + layout.BVH_BUILD_PRIM_PMIN_MID
                    let bp1_1: usize = bp1 + layout.BVH_BUILD_PRIM_PMAX_TID
                    let p0_mn: rec.F64x4 = codec.read_f64x4(bp0_0)
                    let p0_mx: rec.F64x4 = codec.read_f64x4(bp0_1)
                    let p1_mn: rec.F64x4 = codec.read_f64x4(bp1_0)
                    let p1_mx: rec.F64x4 = codec.read_f64x4(bp1_1)
                    let p0_mn_z: rec.F64x4 = vec.with_f64x4_3(p0_mn, 0.0)
                    let p0_mx_z: rec.F64x4 = vec.with_f64x4_3(p0_mx, 0.0)
                    let p1_mn_z: rec.F64x4 = vec.with_f64x4_3(p1_mn, 0.0)
                    let p1_mx_z: rec.F64x4 = vec.with_f64x4_3(p1_mx, 0.0)
                    let c2_0: rec.F64x4 = vec.fadd_f64x4(p0_mn_z, p0_mx_z)
                    let c2_1: rec.F64x4 = vec.fadd_f64x4(p1_mn_z, p1_mx_z)
                    let ca0: f64 = v4_axis(c2_0, dim)
                    let ca1: f64 = v4_axis(c2_1, dim)
                    if ca0 > ca1 {
                        codec.write_f64x4(bp0_0, p1_mn)
                        codec.write_f64x4(bp0_1, p1_mx)
                        codec.write_f64x4(bp1_0, p0_mn)
                        codec.write_f64x4(bp1_1, p0_mx)
                        codec.write_f64x4(lbmn_a, p1_mn_z)
                        codec.write_f64x4(lbmx_a, p1_mx_z)
                        codec.write_f64x4(lc2mn_a, c2_1)
                        codec.write_f64x4(lc2mx_a, c2_1)
                        codec.write_f64x4(rbmn_a, p0_mn_z)
                        codec.write_f64x4(rbmx_a, p0_mx_z)
                        codec.write_f64x4(rc2mn_a, c2_0)
                        codec.write_f64x4(rc2mx_a, c2_0)
                        mid_f = s1_32
                        visit_build_children = true
                    } else {
                        codec.write_f64x4(lbmn_a, p0_mn_z)
                        codec.write_f64x4(lbmx_a, p0_mx_z)
                        codec.write_f64x4(lc2mn_a, c2_0)
                        codec.write_f64x4(lc2mx_a, c2_0)
                        codec.write_f64x4(rbmn_a, p1_mn_z)
                        codec.write_f64x4(rbmx_a, p1_mx_z)
                        codec.write_f64x4(rc2mn_a, c2_1)
                        codec.write_f64x4(rc2mx_a, c2_1)
                        mid_f = s1_32
                        visit_build_children = true
                    }
                } else {
                    let inf_p: rec.F64x4 = v4_inf_pos()
                    let inf_n: rec.F64x4 = v4_inf_neg()
                    var bk: i64 = 0
                    loop {
                        codec.write_f64x4(bk_min + bk as usize * 32, inf_p)
                        codec.write_f64x4(bk_max + bk as usize * 32, inf_n)
                        mem.store_i32(bk_cnt + bk as usize * 4, 0)
                        let bk1: i64 = bk + 1
                        if !(bk1 < 12) {
                            break
                        }
                        bk = bk1
                    }
                    let inv_ext: f64 = 12.0 / c2ext
                    let dim64: i64 = dim as u32 as i64
                    var fi: i32 = start
                    loop {
                        let fp: usize = bprims + fi as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
                        let fp0: usize = fp + layout.BVH_BUILD_PRIM_PMIN_MID
                        let fp1: usize = fp + layout.BVH_BUILD_PRIM_PMAX_TID
                        let fa0: f64 = mem.load_f64(fp0 + dim64 as usize * 8)
                        let fa1: f64 = mem.load_f64(fp1 + dim64 as usize * 8)
                        let fca: f64 = fa0 + fa1
                        let fmn: rec.F64x4 = codec.read_f64x4(fp0)
                        let fmx: rec.F64x4 = codec.read_f64x4(fp1)
                        let fmn_z: rec.F64x4 = vec.with_f64x4_3(fmn, 0.0)
                        let fmx_z: rec.F64x4 = vec.with_f64x4_3(fmx, 0.0)
                        let fpos: f64 = (fca - c2min) * inv_ext
                        let fp0_c: f64 = if fpos >= 0.0 { fpos } else { 0.0 }
                        let bid64: i64 = (if fp0_c <= 11.0 { fp0_c } else { 11.0 }) as i32 as u32 as i64
                        let smn_p: usize = bk_min + bid64 as usize * 32
                        let smx_p: usize = bk_max + bid64 as usize * 32
                        let sc_p: usize = bk_cnt + bid64 as usize * 4
                        let smn: rec.F64x4 = codec.read_f64x4(smn_p)
                        let smx: rec.F64x4 = codec.read_f64x4(smx_p)
                        let sc: i32 = mem.load_i32(sc_p)
                        let smn1: rec.F64x4 = vmin4(smn, fmn_z)
                        let smx1: rec.F64x4 = vmax4(smx, fmx_z)
                        let sc1: i32 = sc + 1
                        codec.write_f64x4(smn_p, smn1)
                        codec.write_f64x4(smx_p, smx1)
                        mem.store_i32(sc_p, sc1)
                        let fi1: i32 = fi + 1
                        if !(fi1 < end) {
                            break
                        }
                        fi = fi1
                    }
                    let sa_total: f64 = box_sa_v4(bmin_in, bmax_in)
                    var si: i64 = 0
                    var lcnt: i32 = 0
                    var lmn: rec.F64x4 = inf_p
                    var lmx: rec.F64x4 = inf_n
                    var ri: i64 = 0
                    var rcnt: i32 = 0
                    var rmn: rec.F64x4 = rec.zero_f64x4()
                    var rmx: rec.F64x4 = rec.zero_f64x4()
                    var best_lr: f64 = 0.0
                    var best_split: i32 = 0
                    loop {
                        let slc: i32 = mem.load_i32(bk_cnt + si as usize * 4)
                        let slmn: rec.F64x4 = codec.read_f64x4(bk_min + si as usize * 32)
                        let slmx: rec.F64x4 = codec.read_f64x4(bk_max + si as usize * 32)
                        let lcnt_n: i32 = lcnt + slc
                        let lmn_n: rec.F64x4 = vmin4(lmn, slmn)
                        let lmx_n: rec.F64x4 = vmax4(lmx, slmx)
                        let lhas: bool = lcnt_n != 0
                        let lmn_s: rec.F64x4 = if lhas { lmn_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
                        let lmx_s: rec.F64x4 = if lhas { lmx_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
                        let lsa: f64 = box_sa_v4(lmn_s, lmx_s)
                        let lcost: f64 = lcnt_n as f64 * lsa
                        mem.store_f64(costs + si as usize * 8, lcost)
                        let si1: i64 = si + 1
                        if si1 < 11 {
                            si = si1
                            lcnt = lcnt_n
                            lmn = lmn_n
                            lmx = lmx_n
                            continue
                        }
                        ri = 10
                        rcnt = 0
                        rmn = inf_p
                        rmx = inf_n
                        best_lr = mem.f64_from_bits(0x7ff0000000000000)
                        best_split = 0
                        break
                    }
                    var best_lr_n: f64 = 0.0
                    var best_s_loop: i32 = 0
                    loop {
                        let ri_p1: i64 = ri + 1
                        let src: i32 = mem.load_i32(bk_cnt + ri_p1 as usize * 4)
                        let srmn: rec.F64x4 = codec.read_f64x4(bk_min + ri_p1 as usize * 32)
                        let srmx: rec.F64x4 = codec.read_f64x4(bk_max + ri_p1 as usize * 32)
                        let rcnt_n: i32 = rcnt + src
                        let rmn_n: rec.F64x4 = vmin4(rmn, srmn)
                        let rmx_n: rec.F64x4 = vmax4(rmx, srmx)
                        let rhas: bool = rcnt_n != 0
                        let rmn_s: rec.F64x4 = if rhas { rmn_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
                        let rmx_s: rec.F64x4 = if rhas { rmx_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
                        let rsa: f64 = box_sa_v4(rmn_s, rmx_s)
                        let rcost: f64 = rcnt_n as f64 * rsa
                        let lc: f64 = mem.load_f64(costs + ri as usize * 8)
                        let tot_lr: f64 = lc + rcost
                        let better: bool = tot_lr < best_lr
                        best_lr_n = if better { tot_lr } else { best_lr }
                        best_s_loop = if better { ri as i32 } else { best_split }
                        let ri1: i64 = ri - 1
                        if !(ri1 >= 0) {
                            break
                        }
                        ri = ri1
                        rcnt = rcnt_n
                        rmn = rmn_n
                        rmx = rmx_n
                        best_lr = best_lr_n
                        best_split = best_s_loop
                    }
                    let sa_pos: bool = sa_total > 0.0
                    let best_c_n: f64 = 0.5 + (if sa_pos { best_lr_n / sa_total } else { 0.0 })
                    let best_s_n: i32 = if sa_pos { best_s_loop } else { 10 }
                    let do_split0: bool = best_c_n < n_prims as f64
                    if do_split0 || (n_prims > 4) {
                        let mid: i32 = hoare_partition_bprims_bounds(bprims, start, end, dim, c2min + ((best_s_n + 1) as f64 * (c2ext / 12.0)), lbmn_a, lbmx_a, lc2mn_a, lc2mx_a, rbmn_a, rbmx_a, rc2mn_a, rc2mx_a)
                        let bad_l: bool = mid == start
                        if bad_l || (mid == end) {
                            let half_m: i32 = start + (n_prims >> 1)
                            compute_bounds_v4(bprims, start, half_m, lbmn_a, lbmx_a, lc2mn_a, lc2mx_a)
                            compute_bounds_v4(bprims, half_m, end, rbmn_a, rbmx_a, rc2mn_a, rc2mx_a)
                            mid_f = half_m
                            visit_build_children = true
                        } else {
                            mid_f = mid
                            visit_build_children = true
                        }
                    }
                }
            }
        }
        if visit_equal_split {
            let eq_mid: i32 = start + (n_prims >> 1)
            compute_bounds_v4(bprims, start, eq_mid, lbmn_a, lbmx_a, lc2mn_a, lc2mx_a)
            compute_bounds_v4(bprims, eq_mid, end, rbmn_a, rbmx_a, rc2mn_a, rc2mx_a)
            mid_f = eq_mid
            visit_build_children = true
        }
        if visit_build_children {
            let lbmn: rec.F64x4 = codec.read_f64x4(lbmn_a)
            let lbmx: rec.F64x4 = codec.read_f64x4(lbmx_a)
            let lc2mn: rec.F64x4 = codec.read_f64x4(lc2mn_a)
            let lc2mx: rec.F64x4 = codec.read_f64x4(lc2mx_a)
            let rbmn: rec.F64x4 = codec.read_f64x4(rbmn_a)
            let rbmx: rec.F64x4 = codec.read_f64x4(rbmx_a)
            let rc2mn: rec.F64x4 = codec.read_f64x4(rc2mn_a)
            let rc2mx: rec.F64x4 = codec.read_f64x4(rc2mx_a)
            let depth1: i32 = depth + 1
            bvh_build_rec(bprims, start, mid_f, depth1, leaf_stop, lbmn, lbmx, lc2mn, lc2mx, nodes, node_cnt_p, ordered, ord_cnt_p)
            let c_right: i32 = bvh_build_rec(bprims, mid_f, end, depth1, leaf_stop, rbmn, rbmx, rc2mn, rc2mx, nodes, node_cnt_p, ordered, ord_cnt_p)
            mem.store_i32(node_p + layout.LINEAR_BVH_NODE_OFFSET, c_right)
            mem.store_i16(node_p + layout.LINEAR_BVH_NODE_COUNT, 0)
            mem.store_u8(node_p + layout.LINEAR_BVH_NODE_AXIS, dim as u8)
            return my_idx
        }
    }
    let first_ord: i32 = mem.load_i32(ord_cnt_p)
    var li: i32 = start
    var oi: i32 = first_ord
    var oi1: i32 = 0
    loop {
        let lsrc_p: usize = bprims + li as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
        let mid_v: i32 = mem.load_i32(lsrc_p + 24)
        let tid_v: i32 = mem.load_i32(lsrc_p + 56)
        let dst_p: usize = ordered + oi as i64 as usize * layout.BVH_PRIM_REF_SIZE
        mem.store_i32(dst_p + layout.BVH_PRIM_REF_MESH_ID, mid_v)
        mem.store_i32(dst_p + layout.BVH_PRIM_REF_TRIANGLE_ID, tid_v)
        let li1: i32 = li + 1
        oi1 = oi + 1
        if !(li1 < end) {
            break
        }
        li = li1
        oi = oi1
    }
    mem.store_i32(ord_cnt_p, oi1)
    mem.store_i32(node_p + layout.LINEAR_BVH_NODE_OFFSET, first_ord)
    mem.store_i16(node_p + layout.LINEAR_BVH_NODE_COUNT, n_prims as i16)
    mem.store_u8(node_p + layout.LINEAR_BVH_NODE_AXIS, 0)
    return my_idx
}

fn fill_tri_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let bprims: usize = mem.load_usize(ctx + layout.FILL_TRI_CTX_PRIMS)
    let fmp: usize = mem.load_usize(ctx + layout.FILL_TRI_CTX_OFFSETS)
    let fm: i32 = mem.load_i32(ctx + layout.FILL_TRI_CTX_MESHES)
    let base: i32 = mem.load_i32(ctx + layout.FILL_TRI_CTX_BASE)
    let base64: i64 = base as i64
    if lo >= hi {
        return
    }
    let nv: i32 = mem.load_i32(fmp + layout.PBRT_TRI_MESH_N_VERTS)
    let P: usize = mem.load_usize(fmp + layout.PBRT_TRI_MESH_POSITIONS)
    let I: usize = mem.load_usize(fmp + layout.PBRT_TRI_MESH_INDICES)
    let m_ok0: bool = P != 0
    let m_ok1: bool = I != 0
    let m_ok2: bool = nv > 0
    let m_ok: bool = (m_ok0 && m_ok1) && m_ok2
    let fm_f: f64 = mem.f64_from_bits(fm as u32 as i64 as u64)
    if !m_ok {
        var ft64_b: i64 = lo
        loop {
            let ft_b: i32 = ft64_b as i32
            let tb: rec.Bounds3f = shapes.tri_bounds(fmp, ft_b)
            pack_build_prim(bprims + (base64 + ft64_b) as usize * layout.BVH_BUILD_PRIM_SIZE, fm, ft_b, tb)
            let ft1_b: i64 = ft64_b + 1
            if !(ft1_b < hi) {
                break
            }
            ft64_b = ft1_b
        }
        return
    }
    var ft64: i64 = lo
    loop {
        let ft: i32 = ft64 as i32
        let o0: i64 = ft64 * 3
        let o1: i64 = o0 + 1
        let o2: i64 = o0 + 2
        let i0: i32 = mem.load_i32(I + o0 as usize * 4)
        let i1: i32 = mem.load_i32(I + o1 as usize * 4)
        let i2: i32 = mem.load_i32(I + o2 as usize * 4)
        let ok0: bool = i0 as u32 < nv as u32
        let ok1: bool = i1 as u32 < nv as u32
        let ok2: bool = i2 as u32 < nv as u32
        let vok: bool = (ok0 && ok1) && ok2
        let dst: usize = bprims + (base64 + ft64) as usize * layout.BVH_BUILD_PRIM_SIZE
        if vok {
            let p0: rec.Vec3f = codec.read_vec3f(P + i0 as u32 as i64 as usize * layout.VEC3F_SIZE)
            let p1: rec.Vec3f = codec.read_vec3f(P + i1 as u32 as i64 as usize * layout.VEC3F_SIZE)
            let p2: rec.Vec3f = codec.read_vec3f(P + i2 as u32 as i64 as usize * layout.VEC3F_SIZE)
            let a0: rec.F64x4 = vec.with_f64x4_0(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, p0.x)
            let a1: rec.F64x4 = vec.with_f64x4_1(a0, p0.y)
            let va: rec.F64x4 = vec.with_f64x4_2(a1, p0.z)
            let b0: rec.F64x4 = vec.with_f64x4_0(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, p1.x)
            let b1: rec.F64x4 = vec.with_f64x4_1(b0, p1.y)
            let vb: rec.F64x4 = vec.with_f64x4_2(b1, p1.z)
            let c0v: rec.F64x4 = vec.with_f64x4_0(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, p2.x)
            let c1v: rec.F64x4 = vec.with_f64x4_1(c0v, p2.y)
            let vc: rec.F64x4 = vec.with_f64x4_2(c1v, p2.z)
            let mn01: rec.F64x4 = vmin4(va, vb)
            let mn012: rec.F64x4 = vmin4(mn01, vc)
            let mx01: rec.F64x4 = vmax4(va, vb)
            let mx012: rec.F64x4 = vmax4(mx01, vc)
            let ft_f: f64 = mem.f64_from_bits(ft as u32 as i64 as u64)
            let pmin: rec.F64x4 = vec.with_f64x4_3(mn012, fm_f)
            let pmax: rec.F64x4 = vec.with_f64x4_3(mx012, ft_f)
            codec.write_f64x4(dst + layout.BVH_BUILD_PRIM_PMIN_MID, pmin)
            codec.write_f64x4(dst + layout.BVH_BUILD_PRIM_PMAX_TID, pmax)
        } else {
            let eb: rec.Bounds3f = linalg_shims.bounds3_empty()
            pack_build_prim(dst, fm, ft, eb)
        }
        let ft1: i64 = ft64 + 1
        if !(ft1 < hi) {
            break
        }
        ft64 = ft1
    }
}

fn fill_curve_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let bprims: usize = mem.load_usize(ctx + layout.FILL_CURVE_CTX_PRIMS)
    let curves_2: usize = mem.load_usize(ctx + layout.FILL_CURVE_CTX_CURVES)
    let base: i32 = mem.load_i32(ctx + layout.FILL_CURVE_CTX_BASE)
    let base64: i64 = base as i64
    if lo >= hi {
        return
    }
    var fc64: i64 = lo
    loop {
        let cvp: usize = curves.curve_resolve(curves_2, fc64, resolved_curve)
        let cb: rec.Bounds3f = curves.curve_bounds(cvp)
        pack_build_prim(bprims + (base64 + fc64) as usize * layout.BVH_BUILD_PRIM_SIZE, -2, fc64 as i32, cb)
        let fc1: i64 = fc64 + 1
        if !(fc1 < hi) {
            break
        }
        fc64 = fc1
    }
}

fn top_bounds_worker(s_lo: i64, s_hi: i64, tid: i32, ctx: usize) {
    let bprims: usize = mem.load_usize(ctx + layout.TOP_BOUNDS_CTX_PRIMS)
    let start: i32 = mem.load_i32(ctx + layout.TOP_BOUNDS_CTX_START)
    let end: i32 = mem.load_i32(ctx + layout.TOP_BOUNDS_CTX_END)
    let nsl: i32 = mem.load_i32(ctx + layout.TOP_BOUNDS_CTX_N_SLICES)
    let out_arr: usize = mem.load_usize(ctx + layout.TOP_BOUNDS_CTX_OUTPUTS)
    let n64: i64 = (end - start) as i64
    let ns64: i64 = nsl as i64
    let st64: i64 = start as i64
    let inf_p: rec.F64x4 = v4_inf_pos()
    let inf_n: rec.F64x4 = v4_inf_neg()
    if s_lo >= s_hi {
        return
    }
    var sl: i64 = s_lo
    loop {
        let i0: i64 = st64 + ((n64 * sl) / ns64)
        let sl1: i64 = sl + 1
        let i1: i64 = st64 + ((n64 * sl1) / ns64)
        var obmn: rec.F64x4 = rec.zero_f64x4()
        var obmx: rec.F64x4 = rec.zero_f64x4()
        var ocmn: rec.F64x4 = rec.zero_f64x4()
        var ocmx: rec.F64x4 = rec.zero_f64x4()
        if i0 < i1 {
            var i: i64 = i0
            var bmn: rec.F64x4 = inf_p
            var bmx: rec.F64x4 = inf_n
            var cmn: rec.F64x4 = inf_p
            var cmx: rec.F64x4 = inf_n
            loop {
                let bp: usize = bprims + i as usize * layout.BVH_BUILD_PRIM_SIZE
                let vmn: rec.F64x4 = codec.read_f64x4(bp + layout.BVH_BUILD_PRIM_PMIN_MID)
                let vmx: rec.F64x4 = codec.read_f64x4(bp + layout.BVH_BUILD_PRIM_PMAX_TID)
                let vmn_z: rec.F64x4 = vec.with_f64x4_3(vmn, 0.0)
                let vmx_z: rec.F64x4 = vec.with_f64x4_3(vmx, 0.0)
                let bmn1: rec.F64x4 = vmin4(bmn, vmn_z)
                let bmx1: rec.F64x4 = vmax4(bmx, vmx_z)
                let c2v: rec.F64x4 = vec.fadd_f64x4(vmn_z, vmx_z)
                let cmn1: rec.F64x4 = vmin4(cmn, c2v)
                let cmx1: rec.F64x4 = vmax4(cmx, c2v)
                let i_n: i64 = i + 1
                if !(i_n < i1) {
                    obmn = bmn1
                    obmx = bmx1
                    ocmn = cmn1
                    ocmx = cmx1
                    break
                }
                i = i_n
                bmn = bmn1
                bmx = bmx1
                cmn = cmn1
                cmx = cmx1
            }
        } else {
            obmn = inf_p
            obmx = inf_n
            ocmn = inf_p
            ocmx = inf_n
        }
        let op: usize = out_arr + sl as usize * layout.TOP_BOUNDS_OUT_SIZE
        codec.write_f64x4(op + layout.TOP_BOUNDS_OUT_BOUNDS_MIN, obmn)
        codec.write_f64x4(op + layout.TOP_BOUNDS_OUT_BOUNDS_MAX, obmx)
        codec.write_f64x4(op + layout.TOP_BOUNDS_OUT_CENTROID_MIN, ocmn)
        codec.write_f64x4(op + layout.TOP_BOUNDS_OUT_CENTROID_MAX, ocmx)
        if !(sl1 < s_hi) {
            break
        }
        sl = sl1
    }
}

fn top_bucket_worker(s_lo: i64, s_hi: i64, tid: i32, ctx: usize) {
    let bprims: usize = mem.load_usize(ctx + layout.TOP_BUCKET_CTX_PRIMS)
    let start: i32 = mem.load_i32(ctx + layout.TOP_BUCKET_CTX_START)
    let end: i32 = mem.load_i32(ctx + layout.TOP_BUCKET_CTX_END)
    let nsl: i32 = mem.load_i32(ctx + layout.TOP_BUCKET_CTX_N_SLICES)
    let dim: i32 = mem.load_i32(ctx + layout.TOP_BUCKET_CTX_DIMENSION)
    let c2min: f64 = mem.load_f64(ctx + layout.TOP_BUCKET_CTX_CENTROID_MIN)
    let inv_ext: f64 = mem.load_f64(ctx + layout.TOP_BUCKET_CTX_INVERSE_EXTENT)
    let slices: usize = mem.load_usize(ctx + layout.TOP_BUCKET_CTX_OUTPUTS)
    let dim64: i64 = dim as u32 as i64
    let n64: i64 = (end - start) as i64
    let ns64: i64 = nsl as i64
    let st64: i64 = start as i64
    let inf_p: rec.F64x4 = v4_inf_pos()
    let inf_n: rec.F64x4 = v4_inf_neg()
    if s_lo >= s_hi {
        return
    }
    var sl: i64 = s_lo
    loop {
        let sl_mn: usize = slices + sl as usize * layout.TOP_BUCKET_SLICE_SIZE + layout.TOP_BUCKET_SLICE_BOUNDS_MIN
        let sl_mx: usize = slices + sl as usize * layout.TOP_BUCKET_SLICE_SIZE + layout.TOP_BUCKET_SLICE_BOUNDS_MAX
        let sl_cn: usize = slices + sl as usize * layout.TOP_BUCKET_SLICE_SIZE + layout.TOP_BUCKET_SLICE_COUNT
        var bk: i64 = 0
        loop {
            codec.write_f64x4(sl_mn + bk as usize * 32, inf_p)
            codec.write_f64x4(sl_mx + bk as usize * 32, inf_n)
            mem.store_i32(sl_cn + bk as usize * 4, 0)
            let bk1: i64 = bk + 1
            if !(bk1 < 12) {
                break
            }
            bk = bk1
        }
        let i0: i64 = st64 + ((n64 * sl) / ns64)
        let sl1: i64 = sl + 1
        let i1: i64 = st64 + ((n64 * sl1) / ns64)
        if i0 < i1 {
            var fi: i64 = i0
            loop {
                let fp: usize = bprims + fi as usize * layout.BVH_BUILD_PRIM_SIZE
                let fp0: usize = fp + layout.BVH_BUILD_PRIM_PMIN_MID
                let fp1: usize = fp + layout.BVH_BUILD_PRIM_PMAX_TID
                let fa0: f64 = mem.load_f64(fp0 + dim64 as usize * 8)
                let fa1: f64 = mem.load_f64(fp1 + dim64 as usize * 8)
                let fca: f64 = fa0 + fa1
                let fmn: rec.F64x4 = codec.read_f64x4(fp0)
                let fmx: rec.F64x4 = codec.read_f64x4(fp1)
                let fmn_z: rec.F64x4 = vec.with_f64x4_3(fmn, 0.0)
                let fmx_z: rec.F64x4 = vec.with_f64x4_3(fmx, 0.0)
                let fpos: f64 = (fca - c2min) * inv_ext
                let fp0_c: f64 = if fpos >= 0.0 { fpos } else { 0.0 }
                let bid64: i64 = (if fp0_c <= 11.0 { fp0_c } else { 11.0 }) as i32 as u32 as i64
                let smn_p: usize = sl_mn + bid64 as usize * 32
                let smx_p: usize = sl_mx + bid64 as usize * 32
                let sc_p: usize = sl_cn + bid64 as usize * 4
                let smn: rec.F64x4 = codec.read_f64x4(smn_p)
                let smx: rec.F64x4 = codec.read_f64x4(smx_p)
                let sc: i32 = mem.load_i32(sc_p)
                let smn1: rec.F64x4 = vmin4(smn, fmn_z)
                let smx1: rec.F64x4 = vmax4(smx, fmx_z)
                let sc1: i32 = sc + 1
                codec.write_f64x4(smn_p, smn1)
                codec.write_f64x4(smx_p, smx1)
                mem.store_i32(sc_p, sc1)
                let fi1: i64 = fi + 1
                if !(fi1 < i1) {
                    break
                }
                fi = fi1
            }
        }
        if !(sl1 < s_hi) {
            break
        }
        sl = sl1
    }
}

// Pass 1 of O(1)-scratch in-place parallel Hoare block partition: each chunk c partitions
// bprims[chunk_start[c]..chunk_start[c+1]) in-place and computes both child SIMD bounds.
fn top_par_hoare_worker(c_lo: i64, c_hi: i64, tid: i32, ctx: usize) {
    let bprims: usize = mem.load_usize(ctx + layout.TOP_HOARE_CTX_BPRIMS)
    let cstart: usize = mem.load_usize(ctx + layout.TOP_HOARE_CTX_CHUNK_START)
    let lcnts: usize = mem.load_usize(ctx + layout.TOP_HOARE_CTX_LEFT_CNT)
    let dim: i32 = mem.load_i32(ctx + layout.TOP_HOARE_CTX_DIM)
    let thresh2: f64 = mem.load_f64(ctx + layout.TOP_HOARE_CTX_SPLIT_THRESH2)
    let pouts: usize = mem.load_usize(ctx + layout.TOP_HOARE_CTX_P_OUTS)
    let inf_p: rec.F64x4 = v4_inf_pos()
    let inf_n: rec.F64x4 = v4_inf_neg()
    if c_lo >= c_hi {
        return
    }
    var c: i64 = c_lo
    loop {
        let c1: i64 = c + 1
        let cs: i32 = mem.load_i32(cstart + c as usize * 4)
        let ce: i32 = mem.load_i32(cstart + c1 as usize * 4)
        let op: usize = pouts + c as usize * layout.TOP_PART_OUT_SIZE
        let op0: usize = op + layout.TOP_PART_OUT_LBMN
        let op1: usize = op + layout.TOP_PART_OUT_LBMX
        let op2: usize = op + layout.TOP_PART_OUT_LC2MN
        let op3: usize = op + layout.TOP_PART_OUT_LC2MX
        let op4: usize = op + layout.TOP_PART_OUT_RBMN
        let op5: usize = op + layout.TOP_PART_OUT_RBMX
        let op6: usize = op + layout.TOP_PART_OUT_RC2MN
        let op7: usize = op + layout.TOP_PART_OUT_RC2MX
        let lcp: usize = lcnts + c as usize * 4
        if cs < ce {
            let mc: i32 = hoare_partition_bprims_bounds(bprims, cs, ce, dim, thresh2, op0, op1, op2, op3, op4, op5, op6, op7)
            mem.store_i32(lcp, mc - cs)
        } else {
            mem.store_i32(lcp, 0)
            codec.write_f64x4(op0, inf_p)
            codec.write_f64x4(op1, inf_n)
            codec.write_f64x4(op2, inf_p)
            codec.write_f64x4(op3, inf_n)
            codec.write_f64x4(op4, inf_p)
            codec.write_f64x4(op5, inf_n)
            codec.write_f64x4(op6, inf_p)
            codec.write_f64x4(op7, inf_n)
        }
        if !(c1 < c_hi) {
            break
        }
        c = c1
    }
}

fn top_par_swap_worker(j_lo: i64, j_hi: i64, tid: i32, ctx: usize) {
    let bprims: usize = mem.load_usize(ctx + layout.TOP_SWAP_CTX_PRIMS)
    let jobs: usize = mem.load_usize(ctx + layout.TOP_SWAP_CTX_JOBS)
    if j_lo >= j_hi {
        return
    }
    var ji: i64 = j_lo
    loop {
        let jp: usize = jobs + ji as usize * layout.SWAP_JOB_SIZE
        let a32: i32 = mem.load_i32(jp + layout.SWAP_JOB_FIRST)
        let b32: i32 = mem.load_i32(jp + layout.SWAP_JOB_SECOND)
        let len32: i32 = mem.load_i32(jp + layout.SWAP_JOB_COUNT)
        if len32 > 0 {
            let len64: i64 = len32 as i64
            let pa0: usize = bprims + a32 as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
            let pb0: usize = bprims + b32 as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
            var k: i64 = 0
            loop {
                let pa: usize = pa0 + k as usize * layout.BVH_BUILD_PRIM_SIZE
                let pb: usize = pb0 + k as usize * layout.BVH_BUILD_PRIM_SIZE
                let va: rec.F64x8 = codec.read_f64x8(pa)
                let vb: rec.F64x8 = codec.read_f64x8(pb)
                codec.write_f64x8(pa, vb)
                codec.write_f64x8(pb, va)
                let k1: i64 = k + 1
                if !(k1 < len64) {
                    break
                }
                k = k1
            }
        }
        let ji1: i64 = ji + 1
        if !(ji1 < j_hi) {
            break
        }
        ji = ji1
    }
}

fn bvh_top_split_ser(bprims: usize, start: i32, end: i32, bmin_in: rec.F64x4, bmax_in: rec.F64x4, c2min_in: rec.F64x4, c2max_in: rec.F64x4, out_dim: usize, out_mid: usize, out_lbmn: usize, out_lbmx: usize, out_lc2mn: usize, out_lc2mx: usize, out_rbmn: usize, out_rbmx: usize, out_rc2mn: usize, out_rc2mx: usize) -> i32 {
    let bk_min: usize = mem.stack(384, 32)
    let bk_max: usize = mem.stack(384, 32)
    let bk_cnt: usize = mem.stack(48, 16)
    let costs: usize = mem.stack(88, 8)
    let n_prims: i32 = end - start
    let inf_p: rec.F64x4 = v4_inf_pos()
    let inf_n: rec.F64x4 = v4_inf_neg()
    let dim: i32 = v4_max_dim(c2min_in, c2max_in)
    let c2min: f64 = v4_axis(c2min_in, dim)
    let c2max: f64 = v4_axis(c2max_in, dim)
    let c2ext: f64 = c2max - c2min
    if !(c2ext > 0.0) {
        if n_prims <= 255 {
            return 0
        }
    } else {
        let inv_ext: f64 = 12.0 / c2ext
        let dim64: i64 = dim as u32 as i64
        var bk: i64 = 0
        var fi: i32 = 0
        loop {
            codec.write_f64x4(bk_min + bk as usize * 32, inf_p)
            codec.write_f64x4(bk_max + bk as usize * 32, inf_n)
            mem.store_i32(bk_cnt + bk as usize * 4, 0)
            let bk1: i64 = bk + 1
            if bk1 < 12 {
                bk = bk1
                continue
            }
            fi = start
            break
        }
        loop {
            let fp: usize = bprims + fi as i64 as usize * layout.BVH_BUILD_PRIM_SIZE
            let fp0: usize = fp + layout.BVH_BUILD_PRIM_PMIN_MID
            let fp1: usize = fp + layout.BVH_BUILD_PRIM_PMAX_TID
            let fa0: f64 = mem.load_f64(fp0 + dim64 as usize * 8)
            let fa1: f64 = mem.load_f64(fp1 + dim64 as usize * 8)
            let fca: f64 = fa0 + fa1
            let fmn: rec.F64x4 = codec.read_f64x4(fp0)
            let fmx: rec.F64x4 = codec.read_f64x4(fp1)
            let fmn_z: rec.F64x4 = vec.with_f64x4_3(fmn, 0.0)
            let fmx_z: rec.F64x4 = vec.with_f64x4_3(fmx, 0.0)
            let fpos: f64 = (fca - c2min) * inv_ext
            let fp0_c: f64 = if fpos >= 0.0 { fpos } else { 0.0 }
            let bid64: i64 = (if fp0_c <= 11.0 { fp0_c } else { 11.0 }) as i32 as u32 as i64
            let smn_p: usize = bk_min + bid64 as usize * 32
            let smx_p: usize = bk_max + bid64 as usize * 32
            let sc_p: usize = bk_cnt + bid64 as usize * 4
            let smn: rec.F64x4 = codec.read_f64x4(smn_p)
            let smx: rec.F64x4 = codec.read_f64x4(smx_p)
            let sc: i32 = mem.load_i32(sc_p)
            let smn1: rec.F64x4 = vmin4(smn, fmn_z)
            let smx1: rec.F64x4 = vmax4(smx, fmx_z)
            let sc1: i32 = sc + 1
            codec.write_f64x4(smn_p, smn1)
            codec.write_f64x4(smx_p, smx1)
            mem.store_i32(sc_p, sc1)
            let fi1: i32 = fi + 1
            if !(fi1 < end) {
                break
            }
            fi = fi1
        }
        let sa_total: f64 = box_sa_v4(bmin_in, bmax_in)
        var si: i64 = 0
        var lcnt: i32 = 0
        var lmn: rec.F64x4 = inf_p
        var lmx: rec.F64x4 = inf_n
        var ri: i64 = 0
        var rcnt: i32 = 0
        var rmn: rec.F64x4 = rec.zero_f64x4()
        var rmx: rec.F64x4 = rec.zero_f64x4()
        var best_lr: f64 = 0.0
        var best_split: i32 = 0
        loop {
            let slc: i32 = mem.load_i32(bk_cnt + si as usize * 4)
            let slmn: rec.F64x4 = codec.read_f64x4(bk_min + si as usize * 32)
            let slmx: rec.F64x4 = codec.read_f64x4(bk_max + si as usize * 32)
            let lcnt_n: i32 = lcnt + slc
            let lmn_n: rec.F64x4 = vmin4(lmn, slmn)
            let lmx_n: rec.F64x4 = vmax4(lmx, slmx)
            let lhas: bool = lcnt_n != 0
            let lmn_s: rec.F64x4 = if lhas { lmn_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let lmx_s: rec.F64x4 = if lhas { lmx_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let lsa: f64 = box_sa_v4(lmn_s, lmx_s)
            let lcost: f64 = lcnt_n as f64 * lsa
            mem.store_f64(costs + si as usize * 8, lcost)
            let si1: i64 = si + 1
            if si1 < 11 {
                si = si1
                lcnt = lcnt_n
                lmn = lmn_n
                lmx = lmx_n
                continue
            }
            ri = 10
            rcnt = 0
            rmn = inf_p
            rmx = inf_n
            best_lr = mem.f64_from_bits(0x7ff0000000000000)
            best_split = 0
            break
        }
        var best_s_loop: i32 = 0
        loop {
            let ri_p1: i64 = ri + 1
            let src: i32 = mem.load_i32(bk_cnt + ri_p1 as usize * 4)
            let srmn: rec.F64x4 = codec.read_f64x4(bk_min + ri_p1 as usize * 32)
            let srmx: rec.F64x4 = codec.read_f64x4(bk_max + ri_p1 as usize * 32)
            let rcnt_n: i32 = rcnt + src
            let rmn_n: rec.F64x4 = vmin4(rmn, srmn)
            let rmx_n: rec.F64x4 = vmax4(rmx, srmx)
            let rhas: bool = rcnt_n != 0
            let rmn_s: rec.F64x4 = if rhas { rmn_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let rmx_s: rec.F64x4 = if rhas { rmx_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let rsa: f64 = box_sa_v4(rmn_s, rmx_s)
            let rcost: f64 = rcnt_n as f64 * rsa
            let lc: f64 = mem.load_f64(costs + ri as usize * 8)
            let tot_lr: f64 = lc + rcost
            let better: bool = tot_lr < best_lr
            let best_lr_n: f64 = if better { tot_lr } else { best_lr }
            best_s_loop = if better { ri as i32 } else { best_split }
            let ri1: i64 = ri - 1
            if !(ri1 >= 0) {
                break
            }
            ri = ri1
            rcnt = rcnt_n
            rmn = rmn_n
            rmx = rmx_n
            best_lr = best_lr_n
            best_split = best_s_loop
        }
        let st_off: f64 = ((if sa_total > 0.0 { best_s_loop } else { 10 }) + 1) as f64 * (c2ext / 12.0)
        let mid: i32 = hoare_partition_bprims_bounds(bprims, start, end, dim, c2min + st_off, out_lbmn, out_lbmx, out_lc2mn, out_lc2mx, out_rbmn, out_rbmx, out_rc2mn, out_rc2mx)
        let bad_l: bool = mid == start
        if !(bad_l || (mid == end)) {
            mem.store_i32(out_dim, dim)
            mem.store_i32(out_mid, mid)
            return 1
        }
    }
    let eq_m: i32 = start + (n_prims >> 1)
    compute_bounds_v4(bprims, start, eq_m, out_lbmn, out_lbmx, out_lc2mn, out_lc2mx)
    compute_bounds_v4(bprims, eq_m, end, out_rbmn, out_rbmx, out_rc2mn, out_rc2mx)
    mem.store_i32(out_dim, dim)
    mem.store_i32(out_mid, eq_m)
    return 1
}

// Flat parallel worker splitting medium frontier nodes (1 node per worker, in-place, zero inner barriers.)
fn top_med_split_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let tmp_dim: usize = mem.stack(4, 4)
    let tmp_mid: usize = mem.stack(4, 4)
    let bprims: usize = mem.load_usize(ctx + layout.TOP_MED_CTX_BPRIMS)
    let top_nodes: usize = mem.load_usize(ctx + layout.TOP_MED_CTX_TOP_NODES)
    let med_ids: usize = mem.load_usize(ctx + layout.TOP_MED_CTX_MED_IDS)
    let med_ok: usize = mem.load_usize(ctx + layout.TOP_MED_CTX_MED_OK)
    let base_id: i32 = mem.load_i32(ctx + layout.TOP_MED_CTX_BASE_ID)
    if lo >= hi {
        return
    }
    var idx: i64 = lo
    loop {
        let u: i32 = mem.load_i32(med_ids + idx as usize * 4)
        let tn: usize = top_nodes + u as i64 as usize * layout.TOP_NODE_SIZE
        let bmn: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_BMIN)
        let bmx: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_BMAX)
        let cmn: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_C2MIN)
        let cmx: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_C2MAX)
        let s: i32 = mem.load_i32(tn + layout.TOP_NODE_START)
        let e: i32 = mem.load_i32(tn + layout.TOP_NODE_END)
        let d: i32 = mem.load_i32(tn + layout.TOP_NODE_DEPTH)
        let L_id: i32 = base_id + (idx as i32 << 1)
        let R_id: i32 = L_id + 1
        let L_tn: usize = top_nodes + L_id as i64 as usize * layout.TOP_NODE_SIZE
        let R_tn: usize = top_nodes + R_id as i64 as usize * layout.TOP_NODE_SIZE
        let okp: usize = med_ok + idx as usize * 4
        let did: i32 = bvh_top_split_ser(bprims, s, e, bmn, bmx, cmn, cmx, tmp_dim, tmp_mid, L_tn + layout.TOP_NODE_BMIN, L_tn + layout.TOP_NODE_BMAX, L_tn + layout.TOP_NODE_C2MIN, L_tn + layout.TOP_NODE_C2MAX, R_tn + layout.TOP_NODE_BMIN, R_tn + layout.TOP_NODE_BMAX, R_tn + layout.TOP_NODE_C2MIN, R_tn + layout.TOP_NODE_C2MAX)
        if did != 0 {
            let dim: i32 = mem.load_i32(tmp_dim)
            let mid: i32 = mem.load_i32(tmp_mid)
            let d1: i32 = d + 1
            mem.store_i32(tn + layout.TOP_NODE_LEFT, L_id)
            mem.store_i32(tn + layout.TOP_NODE_RIGHT, R_id)
            mem.store_i32(tn + layout.TOP_NODE_AXIS, dim)
            mem.store_i32(L_tn + layout.TOP_NODE_LEFT, -1)
            mem.store_i32(L_tn + layout.TOP_NODE_RIGHT, -1)
            mem.store_i32(L_tn + layout.TOP_NODE_START, s)
            mem.store_i32(L_tn + layout.TOP_NODE_END, mid)
            mem.store_i32(L_tn + layout.TOP_NODE_DEPTH, d1)
            mem.store_i32(R_tn + layout.TOP_NODE_LEFT, -1)
            mem.store_i32(R_tn + layout.TOP_NODE_RIGHT, -1)
            mem.store_i32(R_tn + layout.TOP_NODE_START, mid)
            mem.store_i32(R_tn + layout.TOP_NODE_END, e)
            mem.store_i32(R_tn + layout.TOP_NODE_DEPTH, d1)
            mem.store_i32(okp, 1)
        } else {
            mem.store_i32(tn + layout.TOP_NODE_LEFT, -2)
            mem.store_i32(L_tn + layout.TOP_NODE_LEFT, -2)
            mem.store_i32(R_tn + layout.TOP_NODE_LEFT, -2)
            mem.store_i32(okp, 0)
        }
        let idx1: i64 = idx + 1
        if !(idx1 < hi) {
            break
        }
        idx = idx1
    }
}

fn bvh_top_split_par(bprims: usize, start: i32, end: i32, bmin_in: rec.F64x4, bmax_in: rec.F64x4, c2min_in: rec.F64x4, c2max_in: rec.F64x4, out_dim: usize, out_mid: usize, out_lbmn: usize, out_lbmx: usize, out_lc2mn: usize, out_lc2mx: usize, out_rbmn: usize, out_rbmx: usize, out_rc2mn: usize, out_rc2mx: usize) -> i32 {
    let bk_min: usize = mem.stack(384, 32)
    let bk_max: usize = mem.stack(384, 32)
    let bk_cnt: usize = mem.stack(48, 16)
    let costs: usize = mem.stack(88, 8)
    let k_outs: usize = mem.stack(53248, 64)
    let k_ctx: usize = mem.stack(layout.TOP_BUCKET_CTX_SIZE, 8)
    let chunk_start: usize = mem.stack(516, 16)
    let left_cnt: usize = mem.stack(512, 16)
    let p_outs: usize = mem.stack(32768, 64)
    let hp_ctx: usize = mem.stack(layout.TOP_HOARE_CTX_SIZE, 8)
    let misR: usize = mem.stack(1024, 8)
    let misL: usize = mem.stack(1024, 8)
    let jobs: usize = mem.stack(6144, 8)
    let sw_ctx: usize = mem.stack(layout.TOP_SWAP_CTX_SIZE, 8)
    let n_prims: i32 = end - start
    let inf_p: rec.F64x4 = v4_inf_pos()
    let inf_n: rec.F64x4 = v4_inf_neg()
    let dim: i32 = v4_max_dim(c2min_in, c2max_in)
    let c2min: f64 = v4_axis(c2min_in, dim)
    let c2max: f64 = v4_axis(c2max_in, dim)
    let c2ext: f64 = c2max - c2min
    if !(c2ext > 0.0) {
        if n_prims <= 255 {
            return 0
        }
    } else {
        let inv_ext: f64 = 12.0 / c2ext
        let nsl_raw: i32 = n_prims >> 14
        let nsl_a: i32 = if nsl_raw < 16 { 16 } else { nsl_raw }
        let nsl: i32 = if nsl_a > 64 { 64 } else { nsl_a }
        let nsl64: i64 = nsl as i64
        mem.store_usize(k_ctx + layout.TOP_BUCKET_CTX_PRIMS, bprims)
        mem.store_i32(k_ctx + layout.TOP_BUCKET_CTX_START, start)
        mem.store_i32(k_ctx + layout.TOP_BUCKET_CTX_END, end)
        mem.store_i32(k_ctx + layout.TOP_BUCKET_CTX_N_SLICES, nsl)
        mem.store_i32(k_ctx + layout.TOP_BUCKET_CTX_DIMENSION, dim)
        mem.store_f64(k_ctx + layout.TOP_BUCKET_CTX_CENTROID_MIN, c2min)
        mem.store_f64(k_ctx + layout.TOP_BUCKET_CTX_INVERSE_EXTENT, inv_ext)
        mem.store_usize(k_ctx + layout.TOP_BUCKET_CTX_OUTPUTS, k_outs)
        ffi.lml_parallel_for(0, nsl64, 1, mem.function(top_bucket_worker), k_ctx)
        var rbk: i64 = 0
        loop {
            var rsl: i64 = 0
            var rc_acc: i32 = 0
            var rmn_acc: rec.F64x4 = inf_p
            var rmx_acc: rec.F64x4 = inf_n
            var rc_acc1: i32 = 0
            var rmn_acc1: rec.F64x4 = rec.zero_f64x4()
            var rmx_acc1: rec.F64x4 = rec.zero_f64x4()
            loop {
                let sp_mn: usize = k_outs + rsl as usize * layout.TOP_BUCKET_SLICE_SIZE + layout.TOP_BUCKET_SLICE_BOUNDS_MIN + rbk as usize * 32
                let sp_mx: usize = k_outs + rsl as usize * layout.TOP_BUCKET_SLICE_SIZE + layout.TOP_BUCKET_SLICE_BOUNDS_MAX + rbk as usize * 32
                let sp_cn: usize = k_outs + rsl as usize * layout.TOP_BUCKET_SLICE_SIZE + layout.TOP_BUCKET_SLICE_COUNT + rbk as usize * 4
                let spc: i32 = mem.load_i32(sp_cn)
                let smnv: rec.F64x4 = codec.read_f64x4(sp_mn)
                let smxv: rec.F64x4 = codec.read_f64x4(sp_mx)
                rc_acc1 = rc_acc + spc
                rmn_acc1 = vmin4(rmn_acc, smnv)
                rmx_acc1 = vmax4(rmx_acc, smxv)
                let rsl1: i64 = rsl + 1
                if !(rsl1 < nsl64) {
                    break
                }
                rsl = rsl1
                rc_acc = rc_acc1
                rmn_acc = rmn_acc1
                rmx_acc = rmx_acc1
            }
            codec.write_f64x4(bk_min + rbk as usize * 32, rmn_acc1)
            codec.write_f64x4(bk_max + rbk as usize * 32, rmx_acc1)
            mem.store_i32(bk_cnt + rbk as usize * 4, rc_acc1)
            let rbk1: i64 = rbk + 1
            if !(rbk1 < 12) {
                break
            }
            rbk = rbk1
        }
        let sa_total: f64 = box_sa_v4(bmin_in, bmax_in)
        var si: i64 = 0
        var lcnt: i32 = 0
        var lmn: rec.F64x4 = inf_p
        var lmx: rec.F64x4 = inf_n
        var ri: i64 = 0
        var rcnt: i32 = 0
        var rmn: rec.F64x4 = rec.zero_f64x4()
        var rmx: rec.F64x4 = rec.zero_f64x4()
        var best_lr: f64 = 0.0
        var best_split: i32 = 0
        loop {
            let slc: i32 = mem.load_i32(bk_cnt + si as usize * 4)
            let slmn: rec.F64x4 = codec.read_f64x4(bk_min + si as usize * 32)
            let slmx: rec.F64x4 = codec.read_f64x4(bk_max + si as usize * 32)
            let lcnt_n: i32 = lcnt + slc
            let lmn_n: rec.F64x4 = vmin4(lmn, slmn)
            let lmx_n: rec.F64x4 = vmax4(lmx, slmx)
            let lhas: bool = lcnt_n != 0
            let lmn_s: rec.F64x4 = if lhas { lmn_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let lmx_s: rec.F64x4 = if lhas { lmx_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let lsa: f64 = box_sa_v4(lmn_s, lmx_s)
            let lcost: f64 = lcnt_n as f64 * lsa
            mem.store_f64(costs + si as usize * 8, lcost)
            let si1: i64 = si + 1
            if si1 < 11 {
                si = si1
                lcnt = lcnt_n
                lmn = lmn_n
                lmx = lmx_n
                continue
            }
            ri = 10
            rcnt = 0
            rmn = inf_p
            rmx = inf_n
            best_lr = mem.f64_from_bits(0x7ff0000000000000)
            best_split = 0
            break
        }
        var best_s_loop: i32 = 0
        loop {
            let ri_p1: i64 = ri + 1
            let src: i32 = mem.load_i32(bk_cnt + ri_p1 as usize * 4)
            let srmn: rec.F64x4 = codec.read_f64x4(bk_min + ri_p1 as usize * 32)
            let srmx: rec.F64x4 = codec.read_f64x4(bk_max + ri_p1 as usize * 32)
            let rcnt_n: i32 = rcnt + src
            let rmn_n: rec.F64x4 = vmin4(rmn, srmn)
            let rmx_n: rec.F64x4 = vmax4(rmx, srmx)
            let rhas: bool = rcnt_n != 0
            let rmn_s: rec.F64x4 = if rhas { rmn_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let rmx_s: rec.F64x4 = if rhas { rmx_n } else { rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 } }
            let rsa: f64 = box_sa_v4(rmn_s, rmx_s)
            let rcost: f64 = rcnt_n as f64 * rsa
            let lc: f64 = mem.load_f64(costs + ri as usize * 8)
            let tot_lr: f64 = lc + rcost
            let better: bool = tot_lr < best_lr
            let best_lr_n: f64 = if better { tot_lr } else { best_lr }
            best_s_loop = if better { ri as i32 } else { best_split }
            let ri1: i64 = ri - 1
            if !(ri1 >= 0) {
                break
            }
            ri = ri1
            rcnt = rcnt_n
            rmn = rmn_n
            rmx = rmx_n
            best_lr = best_lr_n
            best_split = best_s_loop
        }
        let st_off: f64 = ((if sa_total > 0.0 { best_s_loop } else { 10 }) + 1) as f64 * (c2ext / 12.0)
        let split_thresh2: f64 = c2min + st_off
        let nc_a: i32 = if nsl_raw < 16 { 16 } else { nsl_raw }
        let nc64: i64 = (if nc_a > 128 { 128 } else { nc_a }) as i64
        let np64: i64 = n_prims as i64
        let st64: i64 = start as i64
        var ci: i64 = 0
        loop {
            mem.store_i32(chunk_start + ci as usize * 4, (st64 + ((np64 * ci) / nc64)) as i32)
            let ci1: i64 = ci + 1
            if !(ci1 <= nc64) {
                break
            }
            ci = ci1
        }
        mem.store_usize(hp_ctx + layout.TOP_HOARE_CTX_BPRIMS, bprims)
        mem.store_usize(hp_ctx + layout.TOP_HOARE_CTX_CHUNK_START, chunk_start)
        mem.store_usize(hp_ctx + layout.TOP_HOARE_CTX_LEFT_CNT, left_cnt)
        mem.store_i32(hp_ctx + layout.TOP_HOARE_CTX_DIM, dim)
        mem.store_f64(hp_ctx + layout.TOP_HOARE_CTX_SPLIT_THRESH2, split_thresh2)
        mem.store_usize(hp_ctx + layout.TOP_HOARE_CTX_P_OUTS, p_outs)
        ffi.lml_parallel_for(0, nc64, 1, mem.function(top_par_hoare_worker), hp_ctx)
        var pr_i: i64 = 0
        var tot_l: i32 = 0
        var pr_lbmn: rec.F64x4 = inf_p
        var pr_lbmx: rec.F64x4 = inf_n
        var pr_lc2mn: rec.F64x4 = inf_p
        var pr_lc2mx: rec.F64x4 = inf_n
        var pr_rbmn: rec.F64x4 = inf_p
        var pr_rbmx: rec.F64x4 = inf_n
        var pr_rc2mn: rec.F64x4 = inf_p
        var pr_rc2mx: rec.F64x4 = inf_n
        var tot_l1: i32 = 0
        var pr_lbmn1: rec.F64x4 = rec.zero_f64x4()
        var pr_lbmx1: rec.F64x4 = rec.zero_f64x4()
        var pr_lc2mn1: rec.F64x4 = rec.zero_f64x4()
        var pr_lc2mx1: rec.F64x4 = rec.zero_f64x4()
        var pr_rbmn1: rec.F64x4 = rec.zero_f64x4()
        var pr_rbmx1: rec.F64x4 = rec.zero_f64x4()
        var pr_rc2mn1: rec.F64x4 = rec.zero_f64x4()
        var pr_rc2mx1: rec.F64x4 = rec.zero_f64x4()
        loop {
            let lc_v: i32 = mem.load_i32(left_cnt + pr_i as usize * 4)
            tot_l1 = tot_l + lc_v
            let pr_p: usize = p_outs + pr_i as usize * layout.TOP_PART_OUT_SIZE
            let pr_v0: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_LBMN)
            let pr_v1: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_LBMX)
            let pr_v2: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_LC2MN)
            let pr_v3: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_LC2MX)
            let pr_v4: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_RBMN)
            let pr_v5: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_RBMX)
            let pr_v6: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_RC2MN)
            let pr_v7: rec.F64x4 = codec.read_f64x4(pr_p + layout.TOP_PART_OUT_RC2MX)
            pr_lbmn1 = vmin4(pr_lbmn, pr_v0)
            pr_lbmx1 = vmax4(pr_lbmx, pr_v1)
            pr_lc2mn1 = vmin4(pr_lc2mn, pr_v2)
            pr_lc2mx1 = vmax4(pr_lc2mx, pr_v3)
            pr_rbmn1 = vmin4(pr_rbmn, pr_v4)
            pr_rbmx1 = vmax4(pr_rbmx, pr_v5)
            pr_rc2mn1 = vmin4(pr_rc2mn, pr_v6)
            pr_rc2mx1 = vmax4(pr_rc2mx, pr_v7)
            let pr_i1: i64 = pr_i + 1
            if !(pr_i1 < nc64) {
                break
            }
            pr_i = pr_i1
            tot_l = tot_l1
            pr_lbmn = pr_lbmn1
            pr_lbmx = pr_lbmx1
            pr_lc2mn = pr_lc2mn1
            pr_lc2mx = pr_lc2mx1
            pr_rbmn = pr_rbmn1
            pr_rbmx = pr_rbmx1
            pr_rc2mn = pr_rc2mn1
            pr_rc2mx = pr_rc2mx1
        }
        let par_mid: i32 = start + tot_l1
        let p_bad_l: bool = par_mid == start
        if !(p_bad_l || (par_mid == end)) {
            codec.write_f64x4(out_lbmn, pr_lbmn1)
            codec.write_f64x4(out_lbmx, pr_lbmx1)
            codec.write_f64x4(out_lc2mn, pr_lc2mn1)
            codec.write_f64x4(out_lc2mx, pr_lc2mx1)
            codec.write_f64x4(out_rbmn, pr_rbmn1)
            codec.write_f64x4(out_rbmx, pr_rbmx1)
            codec.write_f64x4(out_rc2mn, pr_rc2mn1)
            codec.write_f64x4(out_rc2mx, pr_rc2mx1)
            var mc_i: i64 = 0
            var n_misR: i64 = 0
            var n_misL: i64 = 0
            var tot_mis: i32 = 0
            var n_misR_n: i64 = 0
            var tot_mis_n: i32 = 0
            var n_misL_n: i64 = 0
            loop {
                let mc_i1: i64 = mc_i + 1
                let mcs: i32 = mem.load_i32(chunk_start + mc_i as usize * 4)
                let mce: i32 = mem.load_i32(chunk_start + mc_i1 as usize * 4)
                let mlc: i32 = mem.load_i32(left_cnt + mc_i as usize * 4)
                let mm: i32 = mcs + mlc
                let rEnd: i32 = if mce < par_mid { mce } else { par_mid }
                if rEnd > mm {
                    let rLen: i32 = rEnd - mm
                    let mr_p: usize = misR + n_misR as usize * layout.SWAP_RANGE_SIZE
                    mem.store_i32(mr_p + layout.SWAP_RANGE_START, mm)
                    mem.store_i32(mr_p + layout.SWAP_RANGE_LENGTH, rLen)
                    let n_misR1: i64 = n_misR + 1
                    let tot_mis1: i32 = tot_mis + rLen
                    n_misR_n = n_misR1
                    tot_mis_n = tot_mis1
                } else {
                    n_misR_n = n_misR
                    tot_mis_n = tot_mis
                }
                let lStart: i32 = if mcs > par_mid { mcs } else { par_mid }
                if mm > lStart {
                    let lLen: i32 = mm - lStart
                    let ml_p: usize = misL + n_misL as usize * layout.SWAP_RANGE_SIZE
                    mem.store_i32(ml_p + layout.SWAP_RANGE_START, lStart)
                    mem.store_i32(ml_p + layout.SWAP_RANGE_LENGTH, lLen)
                    let n_misL1: i64 = n_misL + 1
                    n_misL_n = n_misL1
                } else {
                    n_misL_n = n_misL
                }
                if !(mc_i1 < nc64) {
                    break
                }
                mc_i = mc_i1
                n_misR = n_misR_n
                n_misL = n_misL_n
                tot_mis = tot_mis_n
            }
            if tot_mis_n > 0 {
                let kmj0: i32 = tot_mis_n >> 6
                let kMaxJob: i32 = if kmj0 < 32768 { 32768 } else { kmj0 }
                var ir: i64 = 0
                var il: i64 = 0
                var rOff: i32 = 0
                var lOff: i32 = 0
                var n_jobs: i64 = 0
                loop {
                    let ok_r: bool = ir < n_misR_n
                    if !(ok_r && (il < n_misL_n)) {
                        break
                    }
                    let pr_e: usize = misR + ir as usize * layout.SWAP_RANGE_SIZE
                    let pl_e: usize = misL + il as usize * layout.SWAP_RANGE_SIZE
                    let rBase: i32 = mem.load_i32(pr_e + layout.SWAP_RANGE_START)
                    let rTot: i32 = mem.load_i32(pr_e + layout.SWAP_RANGE_LENGTH)
                    let lBase: i32 = mem.load_i32(pl_e + layout.SWAP_RANGE_START)
                    let lTot: i32 = mem.load_i32(pl_e + layout.SWAP_RANGE_LENGTH)
                    let rRem: i32 = rTot - rOff
                    let lRem: i32 = lTot - lOff
                    let m0: i32 = if rRem < lRem { rRem } else { lRem }
                    let take_value: i32 = if m0 < kMaxJob { m0 } else { kMaxJob }
                    let ja: i32 = rBase + rOff
                    let jb: i32 = lBase + lOff
                    let jp_w: usize = jobs + n_jobs as usize * layout.SWAP_JOB_SIZE
                    mem.store_i32(jp_w + layout.SWAP_JOB_FIRST, ja)
                    mem.store_i32(jp_w + layout.SWAP_JOB_SECOND, jb)
                    mem.store_i32(jp_w + layout.SWAP_JOB_COUNT, take_value)
                    let n_jobs1: i64 = n_jobs + 1
                    let rOff1: i32 = rOff + take_value
                    let rDone: bool = rOff1 == rTot
                    let ir_n: i64 = if rDone { ir + 1 } else { ir }
                    let rOff_n: i32 = if rDone { 0 } else { rOff1 }
                    let lOff1: i32 = lOff + take_value
                    let lDone: bool = lOff1 == lTot
                    let il_n: i64 = if lDone { il + 1 } else { il }
                    let lOff_n: i32 = if lDone { 0 } else { lOff1 }
                    ir = ir_n
                    il = il_n
                    rOff = rOff_n
                    lOff = lOff_n
                    n_jobs = n_jobs1
                }
                mem.store_usize(sw_ctx + layout.TOP_SWAP_CTX_PRIMS, bprims)
                mem.store_usize(sw_ctx + layout.TOP_SWAP_CTX_JOBS, jobs)
                if n_jobs > 1 {
                    ffi.lml_parallel_for(0, n_jobs, 1, mem.function(top_par_swap_worker), sw_ctx)
                } else {
                    top_par_swap_worker(0, n_jobs, 0, sw_ctx)
                }
            }
            mem.store_i32(out_dim, dim)
            mem.store_i32(out_mid, par_mid)
            return 1
        }
    }
    let eq_m: i32 = start + (n_prims >> 1)
    compute_bounds_v4(bprims, start, eq_m, out_lbmn, out_lbmx, out_lc2mn, out_lc2mx)
    compute_bounds_v4(bprims, eq_m, end, out_rbmn, out_rbmx, out_rc2mn, out_rc2mx)
    mem.store_i32(out_dim, dim)
    mem.store_i32(out_mid, eq_m)
    return 1
}

// Parallel subtree build worker: each task k owns disjoint bprims[s..e), ordered[s..e), and tmp_nodes[512 + 2*s .. 512 + 2*e)
// Processes tasks in descending size order via task_order[idx] (LPT scheduling) while writing results by original DFS index k.
fn bvh_build_task_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let local_nc: usize = mem.stack(4, 4)
    let local_oc: usize = mem.stack(4, 4)
    let bprims: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_BPRIMS)
    let tmp_nodes: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_TMP_NODES)
    let ordered: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_ORDERED)
    let top_nodes: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_TOP_NODES)
    let task_top_ids: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_TASK_TOP_IDS)
    let task_src: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_TASK_SRC)
    let task_cnt: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_TASK_CNT)
    let leaf_stop: i32 = mem.load_i32(ctx + layout.BVH_BUILD_TASK_CTX_LEAF_STOP)
    let task_order: usize = mem.load_usize(ctx + layout.BVH_BUILD_TASK_CTX_TASK_ORDER)
    if lo >= hi {
        return
    }
    var idx: i64 = lo
    loop {
        let k32: i32 = mem.load_i32(task_order + idx as usize * 4)
        let k: i64 = k32 as i64
        let u: i32 = mem.load_i32(task_top_ids + k as usize * 4)
        let tn: usize = top_nodes + u as i64 as usize * layout.TOP_NODE_SIZE
        let bmn: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_BMIN)
        let bmx: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_BMAX)
        let cmn: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_C2MIN)
        let cmx: rec.F64x4 = codec.read_f64x4(tn + layout.TOP_NODE_C2MAX)
        let s: i32 = mem.load_i32(tn + layout.TOP_NODE_START)
        let e: i32 = mem.load_i32(tn + layout.TOP_NODE_END)
        let d: i32 = mem.load_i32(tn + layout.TOP_NODE_DEPTH)
        let base_node: i32 = 512 + (s << 1)
        mem.store_i32(local_nc, base_node)
        mem.store_i32(local_oc, s)
        bvh_build_rec(bprims, s, e, d, leaf_stop, bmn, bmx, cmn, cmx, tmp_nodes, local_nc, ordered, local_oc)
        let end_node: i32 = mem.load_i32(local_nc)
        let cnt_k: i32 = end_node - base_node
        mem.store_i32(task_src + k as usize * 4, base_node)
        mem.store_i32(task_cnt + k as usize * 4, cnt_k)
        let idx1: i64 = idx + 1
        if !(idx1 < hi) {
            break
        }
        idx = idx1
    }
}

// Assign exact final DFS pre-order LinearBVHNode offsets across the <=255-node top tree
fn bvh_top_assign_dfs(u: i32, top_nodes: usize, task_cnt: usize, task_dst: usize, task_cur_p: usize, node_cur_p: usize) {
    let up: usize = top_nodes + u as i64 as usize * layout.TOP_NODE_SIZE
    let my_dst: i32 = mem.load_i32(node_cur_p)
    mem.store_i32(up + layout.TOP_NODE_DST_OFF, my_dst)
    let left: i32 = mem.load_i32(up + layout.TOP_NODE_LEFT)
    if !(left < 0) {
        mem.store_i32(node_cur_p, my_dst + 1)
        let right: i32 = mem.load_i32(up + layout.TOP_NODE_RIGHT)
        bvh_top_assign_dfs(left, top_nodes, task_cnt, task_dst, task_cur_p, node_cur_p)
        bvh_top_assign_dfs(right, top_nodes, task_cnt, task_dst, task_cur_p, node_cur_p)
        return
    }
    let k: i32 = mem.load_i32(task_cur_p)
    mem.store_i32(task_cur_p, k + 1)
    let k64: i64 = k as i64
    mem.store_i32(task_dst + k64 as usize * 4, my_dst)
    let cnt: i32 = mem.load_i32(task_cnt + k64 as usize * 4)
    mem.store_i32(node_cur_p, my_dst + cnt)
}

// Parallel compaction worker: copies task k's nodes into exact final DFS positions & adjusts secondChild offsets
fn bvh_reloc_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let src_nodes: usize = mem.load_usize(ctx + layout.BVH_RELOC_CTX_NODES)
    let dst_nodes: usize = mem.load_usize(ctx + layout.BVH_RELOC_CTX_DESTINATION)
    let task_src: usize = mem.load_usize(ctx + layout.BVH_RELOC_CTX_TASK_SOURCE)
    let task_dst: usize = mem.load_usize(ctx + layout.BVH_RELOC_CTX_TASK_DESTINATION)
    let task_cnt: usize = mem.load_usize(ctx + layout.BVH_RELOC_CTX_TASK_COUNT)
    if lo >= hi {
        return
    }
    var k: i64 = lo
    loop {
        let src0: i32 = mem.load_i32(task_src + k as usize * 4)
        let dst0: i32 = mem.load_i32(task_dst + k as usize * 4)
        let cnt: i32 = mem.load_i32(task_cnt + k as usize * 4)
        let delta: i32 = dst0 - src0
        let src0_64: i64 = src0 as i64
        let dst0_64: i64 = dst0 as i64
        let cnt64: i64 = cnt as i64
        if cnt64 > 0 {
            var i: i64 = 0
            loop {
                let si: i64 = src0_64 + i
                let di: i64 = dst0_64 + i
                let nv: rec.LinearBVHNode = codec.read_linear_bvhnode(src_nodes + si as usize * layout.LINEAR_BVH_NODE_SIZE)
                let is_int: bool = nv.count == 0
                let old_off: i32 = nv.offset
                let nv_fix: rec.LinearBVHNode = vec.with_linear_bvhnode_1(nv, if is_int { old_off + delta } else { old_off })
                codec.write_linear_bvhnode(dst_nodes + di as usize * layout.LINEAR_BVH_NODE_SIZE, nv_fix)
                let i1: i64 = i + 1
                if !(i1 < cnt64) {
                    break
                }
                i = i1
            }
        }
        let k1: i64 = k + 1
        if !(k1 < hi) {
            break
        }
        k = k1
    }
}

pub fn bvh_build(bvh: usize, meshes: usize, n_meshes: i32) -> i32 {
    let r: i32 = bvh_build_ex(bvh, meshes, n_meshes, 0, 0, 0, 0, 0, 0, 0)
    return r
}

pub fn bvh_build_all(bvh: usize, meshes: usize, n_meshes: i32, shapes_2: usize, n_shapes: i32, curves_2: usize, n_curves: i32) -> i32 {
    let r: i32 = bvh_build_ex(bvh, meshes, n_meshes, shapes_2, n_shapes, curves_2, n_curves, 0, 0, 0)
    return r
}

pub fn bvh_build_ex(bvh: usize, meshes: usize, n_meshes: i32, shapes_2: usize, n_shapes: i32, curves_2: usize, n_curves: i32, instances: usize, n_instances: i32, textures: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let raw_bprims: usize = mem.stack(8, 8)
    let node_cnt: usize = mem.stack(4, 4)
    let ord_cnt: usize = mem.stack(4, 4)
    let ft_ctx: usize = mem.stack(layout.FILL_TRI_CTX_SIZE, 8)
    let fc_ctx: usize = mem.stack(layout.FILL_CURVE_CTX_SIZE, 8)
    let top_nodes: usize = mem.stack(81920, 32)
    let dfs_stk: usize = mem.stack(2048, 4)
    let task_top_ids: usize = mem.stack(1024, 4)
    let task_src: usize = mem.stack(1024, 4)
    let task_cnt: usize = mem.stack(1024, 4)
    let task_dst: usize = mem.stack(1024, 4)
    let task_order: usize = mem.stack(1024, 4)
    let task_sz: usize = mem.stack(1024, 4)
    let b_outs: usize = mem.stack(8192, 64)
    let b_ctx: usize = mem.stack(layout.TOP_BOUNDS_CTX_SIZE, 8)
    let root_bmn_a: usize = mem.stack(32, 32)
    let root_bmx_a: usize = mem.stack(32, 32)
    let root_c2mn_a: usize = mem.stack(32, 32)
    let root_c2mx_a: usize = mem.stack(32, 32)
    let tmp_dim: usize = mem.stack(4, 4)
    let tmp_mid: usize = mem.stack(4, 4)
    let cur_lvl: usize = mem.stack(1024, 16)
    let nxt_lvl: usize = mem.stack(1024, 16)
    let big_lvl: usize = mem.stack(1024, 16)
    let med_lvl: usize = mem.stack(1024, 16)
    let med_ok: usize = mem.stack(1024, 16)
    let med_ctx: usize = mem.stack(layout.TOP_MED_CTX_SIZE, 8)
    let task_ctx: usize = mem.stack(layout.BVH_BUILD_TASK_CTX_SIZE, 8)
    let reloc_ctx: usize = mem.stack(layout.BVH_RELOC_CTX_SIZE, 8)
    let t_cur: usize = mem.stack(4, 4)
    let n_cur: usize = mem.stack(4, 4)
    let m_ok0: bool = meshes != 0
    let nm_c: i32 = if m_ok0 && (n_meshes > 0) { n_meshes } else { 0 }
    let s_ok0: bool = shapes_2 != 0
    let ns_c: i32 = if s_ok0 && (n_shapes > 0) { n_shapes } else { 0 }
    let c_ok0: bool = curves_2 != 0
    let nc_c: i32 = if c_ok0 && (n_curves > 0) { n_curves } else { 0 }
    let i_ok0: bool = instances != 0
    let ni_c: i32 = if i_ok0 && (n_instances > 0) { n_instances } else { 0 }
    var mi: i32 = 0
    var tot_t64: i64 = 0
    while !(mi >= nm_c) {
        let ntp: usize = (meshes + mi as i64 as usize * layout.PBRT_TRI_MESH_SIZE) + layout.PBRT_TRI_MESH_N_TRIS
        let nt: i32 = mem.load_i32(ntp)
        let tot1_64: i64 = tot_t64 + (if nt > 0 { nt } else { 0 }) as i64
        let mi1: i32 = mi + 1
        mi = mi1
        tot_t64 = tot1_64
    }
    let nc64: i64 = nc_c as i64
    let tot64: i64 = ((tot_t64 + ns_c as i64) + nc64) + ni_c as i64
    if !(tot64 <= 0) {
        var visit_ret_oom: bool = false
        if tot64 > 536870912 {
            visit_ret_oom = true
        } else {
            let n_threads: i32 = ffi.lml_parallel_num_threads()
            let has_mt: bool = n_threads > 1
            let bprims: usize = alloc_aligned64(tot64 * layout.BVH_BUILD_PRIM_SIZE as i64, raw_bprims)
            let ordered: usize = ffi.lml_alloc_zero_with_hugepage_hint(tot64 << 3)
            let nodes: usize = ffi.lml_alloc_zero_with_hugepage_hint(((tot64 << 1) + 512) * layout.LINEAR_BVH_NODE_SIZE as i64)
            let bp_n: bool = bprims == 0
            let ord_n: bool = ordered == 0
            let nd_n: bool = nodes == 0
            if (bp_n || ord_n) || nd_n {
                let raw_bp_f: usize = mem.load_usize(raw_bprims)
                ffi.lml_free(raw_bp_f)
                ffi.lml_free(ordered)
                ffi.lml_free(nodes)
                visit_ret_oom = true
            } else {
                var fm: i32 = 0
                var pidx: i32 = 0
                var fs: i32 = 0
                var pis: i32 = 0
                loop {
                    if fm >= nm_c {
                        fs = 0
                        pis = pidx
                        break
                    }
                    let fmp: usize = meshes + fm as i64 as usize * layout.PBRT_TRI_MESH_SIZE
                    let fnt: i32 = mem.load_i32(fmp + layout.PBRT_TRI_MESH_N_TRIS)
                    var pidx_after: i32 = 0
                    if (fnt >= 32768) && has_mt {
                        mem.store_usize(ft_ctx + layout.FILL_TRI_CTX_PRIMS, bprims)
                        mem.store_usize(ft_ctx + layout.FILL_TRI_CTX_OFFSETS, fmp)
                        mem.store_i32(ft_ctx + layout.FILL_TRI_CTX_MESHES, fm)
                        mem.store_i32(ft_ctx + layout.FILL_TRI_CTX_BASE, pidx)
                        ffi.lml_parallel_for(0, fnt as i64, 4096, mem.function(fill_tri_worker), ft_ctx)
                        let pidx_tpar: i32 = pidx + fnt
                        pidx_after = pidx_tpar
                    } else {
                        var ft: i32 = 0
                        var pi: i32 = pidx
                        loop {
                            if ft >= fnt {
                                pidx_after = pi
                                break
                            }
                            let tb: rec.Bounds3f = shapes.tri_bounds(fmp, ft)
                            pack_build_prim(bprims + pi as i64 as usize * layout.BVH_BUILD_PRIM_SIZE, fm, ft, tb)
                            let ft1: i32 = ft + 1
                            let pi1: i32 = pi + 1
                            ft = ft1
                            pi = pi1
                        }
                    }
                    let fm1: i32 = fm + 1
                    fm = fm1
                    pidx = pidx_after
                }
                while !(fs >= ns_c) {
                    let sb: rec.Bounds3f = shapes.shape_bounds(shapes_2 + fs as i64 as usize * layout.PBRT_SHAPE_SIZE)
                    pack_build_prim(bprims + pis as i64 as usize * layout.BVH_BUILD_PRIM_SIZE, -1, fs, sb)
                    let fs1: i32 = fs + 1
                    let pis1: i32 = pis + 1
                    fs = fs1
                    pis = pis1
                }
                var fi: i32 = 0
                var pii: i32 = 0
                if (nc_c >= 32768) && has_mt {
                    mem.store_usize(fc_ctx + layout.FILL_CURVE_CTX_PRIMS, bprims)
                    mem.store_usize(fc_ctx + layout.FILL_CURVE_CTX_CURVES, curves_2)
                    mem.store_i32(fc_ctx + layout.FILL_CURVE_CTX_BASE, pis)
                    ffi.lml_parallel_for(0, nc64, 4096, mem.function(fill_curve_worker), fc_ctx)
                    let pic_par: i32 = pis + nc_c
                    fi = 0
                    pii = pic_par
                } else {
                    var fc: i32 = 0
                    var pic_s: i32 = pis
                    loop {
                        if fc >= nc_c {
                            fi = 0
                            pii = pic_s
                            break
                        }
                        let cvp: usize = curves.curve_resolve(curves_2, fc as i64, resolved_curve)
                        let cb: rec.Bounds3f = curves.curve_bounds(cvp)
                        pack_build_prim(bprims + pic_s as i64 as usize * layout.BVH_BUILD_PRIM_SIZE, -2, fc, cb)
                        let fc1: i32 = fc + 1
                        let pic1: i32 = pic_s + 1
                        fc = fc1
                        pic_s = pic1
                    }
                }
                while !(fi >= ni_c) {
                    let instp: usize = instances + fi as i64 as usize * layout.PBRT_INSTANCE_SIZE
                    let iproto: usize = mem.load_usize(instp + layout.PBRT_INSTANCE_PROTOTYPE_BVH)
                    var pii_n: i32 = 0
                    if iproto == 0 {
                        pii_n = pii
                    } else {
                        let ipb: rec.Bounds3f = codec.read_bounds3f(iproto + layout.PBRT_BVH_WORLD_BOUNDS)
                        let ipmin: rec.Vec3f = ipb.lo
                        let ipmax: rec.Vec3f = ipb.hi
                        let iex: bool = !(ipmin.x <= ipmax.x)
                        let iey: bool = !(ipmin.y <= ipmax.y)
                        let iez: bool = !(ipmin.z <= ipmax.z)
                        if (iex || iey) || iez {
                            pii_n = pii
                        } else {
                            let ib: rec.Bounds3f = shapes.xform_apply_bounds(instp + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT + layout.TRANSFORM_MATRIX, ipb)
                            pack_build_prim(bprims + pii as i64 as usize * layout.BVH_BUILD_PRIM_SIZE, -3, fi, ib)
                            let pii1: i32 = pii + 1
                            pii_n = pii1
                        }
                    }
                    let fi1: i32 = fi + 1
                    fi = fi1
                    pii = pii_n
                }
                if !(pii <= 0) {
                    var visit_run_ser: bool = false
                    var nodes_fin: usize = 0
                    var nc: i32 = 0
                    if pii >= 32768 {
                        let nsl_r_raw: i32 = pii >> 14
                        let nsl_r_a: i32 = if nsl_r_raw < 16 { 16 } else { nsl_r_raw }
                        let nsl_r: i32 = if nsl_r_a > 64 { 64 } else { nsl_r_a }
                        let nsl_r64: i64 = nsl_r as i64
                        mem.store_usize(b_ctx + layout.TOP_BOUNDS_CTX_PRIMS, bprims)
                        mem.store_i32(b_ctx + layout.TOP_BOUNDS_CTX_START, 0)
                        mem.store_i32(b_ctx + layout.TOP_BOUNDS_CTX_END, pii)
                        mem.store_i32(b_ctx + layout.TOP_BOUNDS_CTX_N_SLICES, nsl_r)
                        mem.store_usize(b_ctx + layout.TOP_BOUNDS_CTX_OUTPUTS, b_outs)
                        ffi.lml_parallel_for(0, nsl_r64, 1, mem.function(top_bounds_worker), b_ctx)
                        let inf_pr: rec.F64x4 = v4_inf_pos()
                        let inf_nr: rec.F64x4 = v4_inf_neg()
                        var rr_i: i64 = 0
                        var rr_bmn: rec.F64x4 = inf_pr
                        var rr_bmx: rec.F64x4 = inf_nr
                        var rr_cmn: rec.F64x4 = inf_pr
                        var rr_cmx: rec.F64x4 = inf_nr
                        var rr_bmn1: rec.F64x4 = rec.zero_f64x4()
                        var rr_bmx1: rec.F64x4 = rec.zero_f64x4()
                        var rr_cmn1: rec.F64x4 = rec.zero_f64x4()
                        var rr_cmx1: rec.F64x4 = rec.zero_f64x4()
                        loop {
                            let rr_p: usize = b_outs + rr_i as usize * layout.TOP_BOUNDS_OUT_SIZE
                            let rr_v0: rec.F64x4 = codec.read_f64x4(rr_p + layout.TOP_BOUNDS_OUT_BOUNDS_MIN)
                            let rr_v1: rec.F64x4 = codec.read_f64x4(rr_p + layout.TOP_BOUNDS_OUT_BOUNDS_MAX)
                            let rr_v2: rec.F64x4 = codec.read_f64x4(rr_p + layout.TOP_BOUNDS_OUT_CENTROID_MIN)
                            let rr_v3: rec.F64x4 = codec.read_f64x4(rr_p + layout.TOP_BOUNDS_OUT_CENTROID_MAX)
                            rr_bmn1 = vmin4(rr_bmn, rr_v0)
                            rr_bmx1 = vmax4(rr_bmx, rr_v1)
                            rr_cmn1 = vmin4(rr_cmn, rr_v2)
                            rr_cmx1 = vmax4(rr_cmx, rr_v3)
                            let rr_i1: i64 = rr_i + 1
                            if !(rr_i1 < nsl_r64) {
                                break
                            }
                            rr_i = rr_i1
                            rr_bmn = rr_bmn1
                            rr_bmx = rr_bmx1
                            rr_cmn = rr_cmn1
                            rr_cmx = rr_cmx1
                        }
                        codec.write_f64x4(top_nodes + layout.TOP_NODE_BMIN, rr_bmn1)
                        codec.write_f64x4(top_nodes + layout.TOP_NODE_BMAX, rr_bmx1)
                        codec.write_f64x4(top_nodes + layout.TOP_NODE_C2MIN, rr_cmn1)
                        codec.write_f64x4(top_nodes + layout.TOP_NODE_C2MAX, rr_cmx1)
                        mem.store_i32(top_nodes + layout.TOP_NODE_LEFT, -1)
                        mem.store_i32(top_nodes + layout.TOP_NODE_RIGHT, -1)
                        mem.store_i32(top_nodes + layout.TOP_NODE_AXIS, 0)
                        mem.store_i32(top_nodes + layout.TOP_NODE_START, 0)
                        mem.store_i32(top_nodes + layout.TOP_NODE_END, pii)
                        mem.store_i32(top_nodes + layout.TOP_NODE_DEPTH, 0)
                        mem.store_i32(top_nodes + layout.TOP_NODE_IN_SCRATCH, 0)
                        mem.store_i32(cur_lvl, 0)
                        let pth0: i32 = pii / 64
                        let par_thresh: i32 = if pth0 < 4096 { 4096 } else { pth0 }
                        let ipt0: i32 = pii >> 5
                        let inner_par_thresh: i32 = if ipt0 < 65536 { 65536 } else { ipt0 }
                        var n_top: i32 = 1
                        var n_leaves: i32 = 1
                        var n_cur_lvl: i32 = 1
                        var n_top_fin: i32 = 0
                        var n_leaves_fin: i32 = 0
                        loop {
                            if !(n_top <= 509) {
                                n_top_fin = n_top
                                n_leaves_fin = n_leaves
                                break
                            }
                            let rem_slots: i32 = (511 - n_top) >> 1
                            var cli: i32 = 0
                            var n_big: i32 = 0
                            var n_med: i32 = 0
                            while !(cli >= n_cur_lvl) {
                                let cl_u: i32 = mem.load_i32(cur_lvl + cli as i64 as usize * 4)
                                let cl_tn: usize = top_nodes + cl_u as i64 as usize * layout.TOP_NODE_SIZE
                                let cl_s: i32 = mem.load_i32(cl_tn + layout.TOP_NODE_START)
                                let cl_e: i32 = mem.load_i32(cl_tn + layout.TOP_NODE_END)
                                let cl_d: i32 = mem.load_i32(cl_tn + layout.TOP_NODE_DEPTH)
                                let cl_sz: i32 = cl_e - cl_s
                                let has_sl: bool = (n_big + n_med) < rem_slots
                                let d_ok: bool = cl_d < 60
                                let sz_ok: bool = cl_sz > par_thresh
                                var n_big_n: i32 = 0
                                var n_med_n: i32 = 0
                                if (has_sl && d_ok) && sz_ok {
                                    if cl_sz >= inner_par_thresh {
                                        mem.store_i32(big_lvl + n_big as i64 as usize * 4, cl_u)
                                        let n_big1: i32 = n_big + 1
                                        n_big_n = n_big1
                                        n_med_n = n_med
                                    } else {
                                        mem.store_i32(med_lvl + n_med as i64 as usize * 4, cl_u)
                                        let n_med1: i32 = n_med + 1
                                        n_big_n = n_big
                                        n_med_n = n_med1
                                    }
                                } else {
                                    n_big_n = n_big
                                    n_med_n = n_med
                                }
                                let cli1: i32 = cli + 1
                                cli = cli1
                                n_big = n_big_n
                                n_med = n_med_n
                            }
                            var bi: i32 = 0
                            var n_top_b: i32 = n_top
                            var n_lvs_b: i32 = n_leaves
                            var n_nxt_b: i32 = 0
                            while !(bi >= n_big) {
                                let bu: i32 = mem.load_i32(big_lvl + bi as i64 as usize * 4)
                                let bu_tn: usize = top_nodes + bu as i64 as usize * layout.TOP_NODE_SIZE
                                let bu_bmn: rec.F64x4 = codec.read_f64x4(bu_tn + layout.TOP_NODE_BMIN)
                                let bu_bmx: rec.F64x4 = codec.read_f64x4(bu_tn + layout.TOP_NODE_BMAX)
                                let bu_cmn: rec.F64x4 = codec.read_f64x4(bu_tn + layout.TOP_NODE_C2MIN)
                                let bu_cmx: rec.F64x4 = codec.read_f64x4(bu_tn + layout.TOP_NODE_C2MAX)
                                let bu_s: i32 = mem.load_i32(bu_tn + layout.TOP_NODE_START)
                                let bu_e: i32 = mem.load_i32(bu_tn + layout.TOP_NODE_END)
                                let bu_d: i32 = mem.load_i32(bu_tn + layout.TOP_NODE_DEPTH)
                                let L_id: i32 = n_top_b + 0
                                let R_id: i32 = n_top_b + 1
                                let L_tn: usize = top_nodes + L_id as i64 as usize * layout.TOP_NODE_SIZE
                                let R_tn: usize = top_nodes + R_id as i64 as usize * layout.TOP_NODE_SIZE
                                let did_sp: i32 = bvh_top_split_par(bprims, bu_s, bu_e, bu_bmn, bu_bmx, bu_cmn, bu_cmx, tmp_dim, tmp_mid, L_tn + layout.TOP_NODE_BMIN, L_tn + layout.TOP_NODE_BMAX, L_tn + layout.TOP_NODE_C2MIN, L_tn + layout.TOP_NODE_C2MAX, R_tn + layout.TOP_NODE_BMIN, R_tn + layout.TOP_NODE_BMAX, R_tn + layout.TOP_NODE_C2MIN, R_tn + layout.TOP_NODE_C2MAX)
                                var n_top_bn: i32 = 0
                                var n_lvs_bn: i32 = 0
                                var n_nxt_bn: i32 = 0
                                if did_sp != 0 {
                                    let sp_dim: i32 = mem.load_i32(tmp_dim)
                                    let sp_mid: i32 = mem.load_i32(tmp_mid)
                                    let d_next: i32 = bu_d + 1
                                    mem.store_i32(bu_tn + layout.TOP_NODE_LEFT, L_id)
                                    mem.store_i32(bu_tn + layout.TOP_NODE_RIGHT, R_id)
                                    mem.store_i32(bu_tn + layout.TOP_NODE_AXIS, sp_dim)
                                    mem.store_i32(L_tn + layout.TOP_NODE_LEFT, -1)
                                    mem.store_i32(L_tn + layout.TOP_NODE_RIGHT, -1)
                                    mem.store_i32(L_tn + layout.TOP_NODE_START, bu_s)
                                    mem.store_i32(L_tn + layout.TOP_NODE_END, sp_mid)
                                    mem.store_i32(L_tn + layout.TOP_NODE_DEPTH, d_next)
                                    mem.store_i32(R_tn + layout.TOP_NODE_LEFT, -1)
                                    mem.store_i32(R_tn + layout.TOP_NODE_RIGHT, -1)
                                    mem.store_i32(R_tn + layout.TOP_NODE_START, sp_mid)
                                    mem.store_i32(R_tn + layout.TOP_NODE_END, bu_e)
                                    mem.store_i32(R_tn + layout.TOP_NODE_DEPTH, d_next)
                                    mem.store_i32(nxt_lvl + n_nxt_b as i64 as usize * 4, L_id)
                                    mem.store_i32(nxt_lvl + (n_nxt_b + 1) as i64 as usize * 4, R_id)
                                    let n_top_ba: i32 = n_top_b + 2
                                    let n_lvs_ba: i32 = n_lvs_b + 1
                                    let n_nxt_ba: i32 = n_nxt_b + 2
                                    n_top_bn = n_top_ba
                                    n_lvs_bn = n_lvs_ba
                                    n_nxt_bn = n_nxt_ba
                                } else {
                                    mem.store_i32(bu_tn + layout.TOP_NODE_LEFT, -2)
                                    n_top_bn = n_top_b
                                    n_lvs_bn = n_lvs_b
                                    n_nxt_bn = n_nxt_b
                                }
                                let bi1: i32 = bi + 1
                                bi = bi1
                                n_top_b = n_top_bn
                                n_lvs_b = n_lvs_bn
                                n_nxt_b = n_nxt_bn
                            }
                            var n_top_after_lvl: i32 = 0
                            var n_leaves_after_lvl: i32 = 0
                            var n_nxt_after_med: i32 = 0
                            if n_med > 0 {
                                mem.store_usize(med_ctx + layout.TOP_MED_CTX_BPRIMS, bprims)
                                mem.store_usize(med_ctx + layout.TOP_MED_CTX_TOP_NODES, top_nodes)
                                mem.store_usize(med_ctx + layout.TOP_MED_CTX_MED_IDS, med_lvl)
                                mem.store_usize(med_ctx + layout.TOP_MED_CTX_MED_OK, med_ok)
                                mem.store_i32(med_ctx + layout.TOP_MED_CTX_BASE_ID, n_top_b)
                                let n_med64: i64 = n_med as i64
                                if n_med > 1 {
                                    ffi.lml_parallel_for(0, n_med64, 1, mem.function(top_med_split_worker), med_ctx)
                                } else {
                                    top_med_split_worker(0, 1, 0, med_ctx)
                                }
                                let n_top_m: i32 = n_top_b + (n_med << 1)
                                var mi_c: i32 = 0
                                var n_lvs_m: i32 = n_lvs_b
                                var n_nxt_m: i32 = n_nxt_b
                                loop {
                                    if mi_c >= n_med {
                                        n_top_after_lvl = n_top_m
                                        n_leaves_after_lvl = n_lvs_m
                                        n_nxt_after_med = n_nxt_m
                                        break
                                    }
                                    let mok: i32 = mem.load_i32(med_ok + mi_c as i64 as usize * 4)
                                    var n_lvs_mn: i32 = 0
                                    var n_nxt_mn: i32 = 0
                                    if mok != 0 {
                                        let mL: i32 = n_top_b + (mi_c << 1)
                                        let mR: i32 = mL + 1
                                        mem.store_i32(nxt_lvl + n_nxt_m as i64 as usize * 4, mL)
                                        mem.store_i32(nxt_lvl + (n_nxt_m + 1) as i64 as usize * 4, mR)
                                        let n_lvs_ma: i32 = n_lvs_m + 1
                                        let n_nxt_ma: i32 = n_nxt_m + 2
                                        n_lvs_mn = n_lvs_ma
                                        n_nxt_mn = n_nxt_ma
                                    } else {
                                        n_lvs_mn = n_lvs_m
                                        n_nxt_mn = n_nxt_m
                                    }
                                    let mi_c1: i32 = mi_c + 1
                                    mi_c = mi_c1
                                    n_lvs_m = n_lvs_mn
                                    n_nxt_m = n_nxt_mn
                                }
                            } else {
                                n_top_after_lvl = n_top_b
                                n_leaves_after_lvl = n_lvs_b
                                n_nxt_after_med = n_nxt_b
                            }
                            if !(n_nxt_after_med > 0) {
                                n_top_fin = n_top_after_lvl
                                n_leaves_fin = n_leaves_after_lvl
                                break
                            }
                            mem.copy(cur_lvl, nxt_lvl, (n_nxt_after_med as i64 << 2) as usize)
                            n_top = n_top_after_lvl
                            n_leaves = n_leaves_after_lvl
                            n_cur_lvl = n_nxt_after_med
                        }
                        if n_leaves_fin <= 1 {
                            visit_run_ser = true
                        } else {
                            mem.store_i32(dfs_stk, 0)
                            var dsp: i32 = 1
                            var ntsk: i32 = 0
                            while !(dsp <= 0) {
                                let dsp1: i32 = dsp - 1
                                let dsp1_64: i64 = dsp1 as i64
                                let du: i32 = mem.load_i32(dfs_stk + dsp1_64 as usize * 4)
                                let dtn: usize = top_nodes + du as i64 as usize * layout.TOP_NODE_SIZE
                                let dl: i32 = mem.load_i32(dtn + layout.TOP_NODE_LEFT)
                                var dsp_n: i32 = 0
                                var ntsk_n: i32 = 0
                                if dl < 0 {
                                    mem.store_i32(task_top_ids + ntsk as i64 as usize * 4, du)
                                    let ntsk1: i32 = ntsk + 1
                                    dsp_n = dsp1
                                    ntsk_n = ntsk1
                                } else {
                                    let dr: i32 = mem.load_i32(dtn + layout.TOP_NODE_RIGHT)
                                    mem.store_i32(dfs_stk + dsp1_64 as usize * 4, dr)
                                    mem.store_i32(dfs_stk + (dsp1 + 1) as i64 as usize * 4, dl)
                                    let dsp_both: i32 = dsp1 + 2
                                    dsp_n = dsp_both
                                    ntsk_n = ntsk
                                }
                                dsp = dsp_n
                                ntsk = ntsk_n
                            }
                            var to_i: i32 = 0
                            var to_si: i32 = 0
                            loop {
                                if to_i >= ntsk {
                                    to_si = 1
                                    break
                                }
                                let to_i64: i64 = to_i as i64
                                mem.store_i32(task_order + to_i64 as usize * 4, to_i)
                                let to_u: i32 = mem.load_i32(task_top_ids + to_i64 as usize * 4)
                                let to_u64: i64 = to_u as i64
                                let to_sp: usize = top_nodes + to_u64 as usize * layout.TOP_NODE_SIZE + layout.TOP_NODE_START
                                let to_ep: usize = top_nodes + to_u64 as usize * layout.TOP_NODE_SIZE + layout.TOP_NODE_END
                                let to_s: i32 = mem.load_i32(to_sp)
                                let to_e: i32 = mem.load_i32(to_ep)
                                let to_sz: i32 = to_e - to_s
                                mem.store_i32(task_sz + to_i64 as usize * 4, to_sz)
                                let to_i1: i32 = to_i + 1
                                to_i = to_i1
                            }
                            while !(to_si >= ntsk) {
                                let to_kid: i32 = mem.load_i32(task_order + to_si as i64 as usize * 4)
                                let to_ksz: i32 = mem.load_i32(task_sz + to_kid as i64 as usize * 4)
                                let to_j0: i32 = to_si - 1
                                var to_j: i32 = to_j0
                                while to_j >= 0 {
                                    let to_pid: i32 = mem.load_i32(task_order + to_j as i64 as usize * 4)
                                    let to_psz: i32 = mem.load_i32(task_sz + to_pid as i64 as usize * 4)
                                    if !(to_psz < to_ksz) {
                                        break
                                    }
                                    mem.store_i32(task_order + (to_j + 1) as i64 as usize * 4, to_pid)
                                    let to_j1: i32 = to_j - 1
                                    to_j = to_j1
                                }
                                mem.store_i32(task_order + (to_j + 1) as i64 as usize * 4, to_kid)
                                let to_si1: i32 = to_si + 1
                                to_si = to_si1
                            }
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_BPRIMS, bprims)
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_TMP_NODES, nodes)
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_ORDERED, ordered)
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_TOP_NODES, top_nodes)
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_TASK_TOP_IDS, task_top_ids)
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_TASK_SRC, task_src)
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_TASK_CNT, task_cnt)
                            mem.store_i32(task_ctx + layout.BVH_BUILD_TASK_CTX_LEAF_STOP, 1)
                            mem.store_usize(task_ctx + layout.BVH_BUILD_TASK_CTX_TASK_ORDER, task_order)
                            let ntsk64: i64 = ntsk as i64
                            ffi.lml_parallel_for(0, ntsk64, 1, mem.function(bvh_build_task_worker), task_ctx)
                            let raw_bp_p: usize = mem.load_usize(raw_bprims)
                            ffi.lml_free(raw_bp_p)
                            mem.store_i32(t_cur, 0)
                            mem.store_i32(n_cur, 0)
                            bvh_top_assign_dfs(0, top_nodes, task_cnt, task_dst, t_cur, n_cur)
                            let tot_nc: i32 = mem.load_i32(n_cur)
                            let final_nodes: usize = ffi.lml_alloc_zero_with_hugepage_hint(tot_nc as i64 * layout.LINEAR_BVH_NODE_SIZE as i64)
                            var par_nodes: usize = 0
                            if final_nodes != 0 {
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_NODES, nodes)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_DESTINATION, final_nodes)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_TASK_SOURCE, task_src)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_TASK_DESTINATION, task_dst)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_TASK_COUNT, task_cnt)
                                ffi.lml_parallel_for(0, ntsk64, 1, mem.function(bvh_reloc_worker), reloc_ctx)
                                ffi.lml_free(nodes)
                                par_nodes = final_nodes
                            } else {
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_NODES, nodes)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_DESTINATION, nodes)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_TASK_SOURCE, task_src)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_TASK_DESTINATION, task_dst)
                                mem.store_usize(reloc_ctx + layout.BVH_RELOC_CTX_TASK_COUNT, task_cnt)
                                bvh_reloc_worker(0, ntsk64, 0, reloc_ctx)
                                par_nodes = nodes
                            }
                            var eti: i32 = 0
                            loop {
                                if eti >= n_top_fin {
                                    nodes_fin = par_nodes
                                    nc = tot_nc
                                    break
                                }
                                let et_tn: usize = top_nodes + eti as i64 as usize * layout.TOP_NODE_SIZE
                                let et_l: i32 = mem.load_i32(et_tn + layout.TOP_NODE_LEFT)
                                if et_l >= 0 {
                                    let et_bmn: rec.F64x4 = codec.read_f64x4(et_tn + layout.TOP_NODE_BMIN)
                                    let et_bmx: rec.F64x4 = codec.read_f64x4(et_tn + layout.TOP_NODE_BMAX)
                                    let et_box: rec.Bounds3f = v4_to_bounds3(et_bmn, et_bmx)
                                    let et_r: i32 = mem.load_i32(et_tn + layout.TOP_NODE_RIGHT)
                                    let et_ax: i32 = mem.load_i32(et_tn + layout.TOP_NODE_AXIS)
                                    let et_dst: i32 = mem.load_i32(et_tn + layout.TOP_NODE_DST_OFF)
                                    let et_rdp: usize = top_nodes + et_r as i64 as usize * layout.TOP_NODE_SIZE + layout.TOP_NODE_DST_OFF
                                    let et_sec: i32 = mem.load_i32(et_rdp)
                                    let dn: usize = par_nodes + et_dst as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
                                    codec.write_bounds3f(dn + layout.LINEAR_BVH_NODE_BOUNDS, et_box)
                                    mem.store_i32(dn + layout.LINEAR_BVH_NODE_OFFSET, et_sec)
                                    mem.store_i16(dn + layout.LINEAR_BVH_NODE_COUNT, 0)
                                    mem.store_u8(dn + layout.LINEAR_BVH_NODE_AXIS, et_ax as u8)
                                }
                                let eti1: i32 = eti + 1
                                eti = eti1
                            }
                        }
                    } else {
                        visit_run_ser = true
                    }
                    if visit_run_ser {
                        compute_bounds_v4(bprims, 0, pii, root_bmn_a, root_bmx_a, root_c2mn_a, root_c2mx_a)
                        let r_bmn_s: rec.F64x4 = codec.read_f64x4(root_bmn_a)
                        let r_bmx_s: rec.F64x4 = codec.read_f64x4(root_bmx_a)
                        let r_cmn_s: rec.F64x4 = codec.read_f64x4(root_c2mn_a)
                        let r_cmx_s: rec.F64x4 = codec.read_f64x4(root_c2mx_a)
                        mem.store_i32(node_cnt, 0)
                        mem.store_i32(ord_cnt, 0)
                        bvh_build_rec(bprims, 0, pii, 0, 1, r_bmn_s, r_bmx_s, r_cmn_s, r_cmx_s, nodes, node_cnt, ordered, ord_cnt)
                        let raw_bp_s: usize = mem.load_usize(raw_bprims)
                        ffi.lml_free(raw_bp_s)
                        let nc_ser: i32 = mem.load_i32(node_cnt)
                        nodes_fin = nodes
                        nc = nc_ser
                    }
                    let wb: rec.Bounds3f = codec.read_bounds3f(nodes_fin)
                    mem.store_usize(bvh + layout.PBRT_BVH_NODES, nodes_fin)
                    mem.store_i32(bvh + layout.PBRT_BVH_N_NODES, nc)
                    mem.store_usize(bvh + layout.PBRT_BVH_PRIMS, ordered)
                    mem.store_i32(bvh + layout.PBRT_BVH_N_PRIMS, pii)
                    mem.store_usize(bvh + layout.PBRT_BVH_MESHES, meshes)
                    mem.store_i32(bvh + layout.PBRT_BVH_N_MESHES, n_meshes)
                    codec.write_bounds3f(bvh + layout.PBRT_BVH_WORLD_BOUNDS, wb)
                    mem.store_usize(bvh + layout.PBRT_BVH_SHAPES, shapes_2)
                    mem.store_i32(bvh + layout.PBRT_BVH_N_SHAPES, n_shapes)
                    mem.store_usize(bvh + layout.PBRT_BVH_CURVES, curves_2)
                    mem.store_i32(bvh + layout.PBRT_BVH_N_CURVES, n_curves)
                    mem.store_usize(bvh + layout.PBRT_BVH_KDTREE, 0)
                    mbvh8_upgrade(bvh, instances, ni_c, textures, tot_t64)
                    return 1
                }
                let raw_bp_e: usize = mem.load_usize(raw_bprims)
                ffi.lml_free(raw_bp_e)
                ffi.lml_free(ordered)
                ffi.lml_free(nodes)
            }
        }
        if visit_ret_oom {
            let eb_o: rec.Bounds3f = linalg_shims.bounds3_empty()
            mem.store_usize(bvh + layout.PBRT_BVH_NODES, 0)
            mem.store_i32(bvh + layout.PBRT_BVH_N_NODES, 0)
            mem.store_usize(bvh + layout.PBRT_BVH_PRIMS, 0)
            mem.store_i32(bvh + layout.PBRT_BVH_N_PRIMS, 0)
            mem.store_usize(bvh + layout.PBRT_BVH_MESHES, meshes)
            mem.store_i32(bvh + layout.PBRT_BVH_N_MESHES, n_meshes)
            codec.write_bounds3f(bvh + layout.PBRT_BVH_WORLD_BOUNDS, eb_o)
            mem.store_usize(bvh + layout.PBRT_BVH_SHAPES, shapes_2)
            mem.store_i32(bvh + layout.PBRT_BVH_N_SHAPES, n_shapes)
            mem.store_usize(bvh + layout.PBRT_BVH_CURVES, curves_2)
            mem.store_i32(bvh + layout.PBRT_BVH_N_CURVES, n_curves)
            mem.store_usize(bvh + layout.PBRT_BVH_KDTREE, 0)
            return 0
        }
    }
    let eb: rec.Bounds3f = linalg_shims.bounds3_empty()
    mem.store_usize(bvh + layout.PBRT_BVH_NODES, 0)
    mem.store_i32(bvh + layout.PBRT_BVH_N_NODES, 0)
    mem.store_usize(bvh + layout.PBRT_BVH_PRIMS, 0)
    mem.store_i32(bvh + layout.PBRT_BVH_N_PRIMS, 0)
    mem.store_usize(bvh + layout.PBRT_BVH_MESHES, meshes)
    mem.store_i32(bvh + layout.PBRT_BVH_N_MESHES, n_meshes)
    codec.write_bounds3f(bvh + layout.PBRT_BVH_WORLD_BOUNDS, eb)
    mem.store_usize(bvh + layout.PBRT_BVH_SHAPES, shapes_2)
    mem.store_i32(bvh + layout.PBRT_BVH_N_SHAPES, n_shapes)
    mem.store_usize(bvh + layout.PBRT_BVH_CURVES, curves_2)
    mem.store_i32(bvh + layout.PBRT_BVH_N_CURVES, n_curves)
    mem.store_usize(bvh + layout.PBRT_BVH_KDTREE, 0)
    return 1
}

fn alloc_aligned64(bytes: i64, out_raw: usize) -> usize {
    let raw: usize = ffi.lml_alloc_zero_with_hugepage_hint(bytes + 64)
    mem.store_usize(out_raw, raw)
    return if raw == 0 { 0 } else { ((raw as i64 + 63) & - 64) as usize }
}

fn splat8(v: f64) -> rec.F64x8 {
    let a: rec.F64x8 = vec.with_f64x8_0(rec.zero_f64x8(), v)
    let b: rec.F64x8 = vec.swizzle_f64x8_0_0_0_0_0_0_0_0(a, rec.zero_f64x8())
    return b
}

// Stores starting block index into *out_first_blk and returns exact triangle count n_tris (>= 1).
fn pack_subtree_tris(bin_root: i32, is_alpha_leaf: bool, bin_nodes: usize, prims: usize, meshes: usize, verts_arr: usize, meta_base_arr: usize, meta_arr: usize, blk_cnt_p: usize, tri_cnt_p: usize, out_first_blk: usize) -> i32 {
    let stk: usize = mem.stack(512, 4)
    let first_blk: i32 = mem.load_i32(blk_cnt_p)
    let first_tri: i32 = mem.load_i32(tri_cnt_p)
    mem.store_i32(out_first_blk, first_blk)
    mem.store_i32(stk, bin_root)
    var sp: i32 = 1
    var lane: i32 = 0
    while !(sp <= 0) {
        let spm1: i32 = sp - 1
        let bn_idx: i32 = mem.load_i32(stk + spm1 as i64 as usize * 4)
        let bnp: usize = bin_nodes + bn_idx as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
        let np16: i16 = mem.load_i16(bnp + layout.LINEAR_BVH_NODE_COUNT)
        let np: i32 = np16 as u16 as i32
        var sp_n: i32 = 0
        var lane_n: i32 = 0
        if np > 0 {
            let first_p: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
            let end_p: i32 = first_p + np
            var pi: i32 = first_p
            var cur_lane: i32 = lane
            loop {
                if pi >= end_p {
                    sp_n = spm1
                    lane_n = cur_lane
                    break
                }
                let pref: usize = prims + pi as i64 as usize * layout.BVH_PRIM_REF_SIZE
                let mid: i32 = mem.load_i32(pref + layout.BVH_PRIM_REF_MESH_ID)
                let tid: i32 = mem.load_i32(pref + layout.BVH_PRIM_REF_TRIANGLE_ID)
                let mp: usize = meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
                let P: usize = mem.load_usize(mp + layout.PBRT_TRI_MESH_POSITIONS)
                let Idx: usize = mem.load_usize(mp + layout.PBRT_TRI_MESH_INDICES)
                let o0: i64 = tid as i64 * 3
                let o1: i64 = o0 + 1
                let o2: i64 = o0 + 2
                let i0: i32 = mem.load_i32(Idx + o0 as usize * 4)
                let i1: i32 = mem.load_i32(Idx + o1 as usize * 4)
                let i2: i32 = mem.load_i32(Idx + o2 as usize * 4)
                let i0_64: i64 = i0 as i64
                let i1_64: i64 = i1 as i64
                let i2_64: i64 = i2 as i64
                let v0_off: i64 = i0_64 * 3
                let v1_off: i64 = i1_64 * 3
                let v2_off: i64 = i2_64 * 3
                let v0y_o: i64 = v0_off + 1
                let v0z_o: i64 = v0_off + 2
                let v1y_o: i64 = v1_off + 1
                let v1z_o: i64 = v1_off + 2
                let v2y_o: i64 = v2_off + 1
                let v2z_o: i64 = v2_off + 2
                let v0x: f64 = mem.load_f64(P + v0_off as usize * 8)
                let v0y: f64 = mem.load_f64(P + v0y_o as usize * 8)
                let v0z: f64 = mem.load_f64(P + v0z_o as usize * 8)
                let v1x: f64 = mem.load_f64(P + v1_off as usize * 8)
                let v1y: f64 = mem.load_f64(P + v1y_o as usize * 8)
                let v1z: f64 = mem.load_f64(P + v1z_o as usize * 8)
                let v2x: f64 = mem.load_f64(P + v2_off as usize * 8)
                let v2y: f64 = mem.load_f64(P + v2y_o as usize * 8)
                let v2z: f64 = mem.load_f64(P + v2z_o as usize * 8)
                let blk_i: i32 = mem.load_i32(blk_cnt_p)
                let tri_i: i32 = mem.load_i32(tri_cnt_p)
                let blk64: i64 = blk_i as i64
                let tri64: i64 = tri_i as i64
                if cur_lane == 0 {
                    mem.store_i32(meta_base_arr + blk64 as usize * 4, tri_i)
                }
                let blk: usize = verts_arr + blk64 as usize * layout.TRI8_VERTS_SIZE
                let l64: i64 = cur_lane as i64
                mem.store_f64(blk + layout.TRI8_VERTS_V0 + l64 as usize * 8, v0x)
                mem.store_f64(blk + layout.TRI8_VERTS_V0 + 64 + l64 as usize * 8, v0y)
                mem.store_f64(blk + layout.TRI8_VERTS_V0 + 128 + l64 as usize * 8, v0z)
                mem.store_f64(blk + layout.TRI8_VERTS_V1 + l64 as usize * 8, v1x)
                mem.store_f64(blk + layout.TRI8_VERTS_V1 + 64 + l64 as usize * 8, v1y)
                mem.store_f64(blk + layout.TRI8_VERTS_V1 + 128 + l64 as usize * 8, v1z)
                mem.store_f64(blk + layout.TRI8_VERTS_V2 + l64 as usize * 8, v2x)
                mem.store_f64(blk + layout.TRI8_VERTS_V2 + 64 + l64 as usize * 8, v2y)
                mem.store_f64(blk + layout.TRI8_VERTS_V2 + 128 + l64 as usize * 8, v2z)
                mem.store_i32(tri_cnt_p, tri_i + 1)
                if is_alpha_leaf {
                    let alane: usize = meta_arr + tri64 as usize * layout.ALPHA_LANE_SIZE
                    mem.store_i32(alane + layout.ALPHA_LANE_MESH_ID, mid)
                    mem.store_i32(alane + layout.ALPHA_LANE_TRI_IDX, tid)
                    let af8: i32 = mem.load_i32(mp + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
                    let aatid: i32 = (af8 as u32 >> 1 as u32) as i32 - 1
                    mem.store_i32(alane + layout.ALPHA_LANE_ALPHA_TID, aatid)
                    if aatid >= 0 {
                        let UV: usize = mem.load_usize(mp + layout.PBRT_TRI_MESH_UV)
                        var su0: f64 = 0.0
                        var sv0: f64 = 0.0
                        var su1: f64 = 0.0
                        var sv1: f64 = 0.0
                        var su2: f64 = 0.0
                        var sv2: f64 = 0.0
                        if UV != 0 {
                            let u0o: i64 = i0_64 << 1
                            let v0o: i64 = u0o | 1
                            let u1o: i64 = i1_64 << 1
                            let v1o: i64 = u1o | 1
                            let u2o: i64 = i2_64 << 1
                            let v2o: i64 = u2o | 1
                            let u0_l: f64 = mem.load_f64(UV + u0o as usize * 8)
                            let v0_l: f64 = mem.load_f64(UV + v0o as usize * 8)
                            let u1_l: f64 = mem.load_f64(UV + u1o as usize * 8)
                            let v1_l: f64 = mem.load_f64(UV + v1o as usize * 8)
                            let u2_l: f64 = mem.load_f64(UV + u2o as usize * 8)
                            let v2_l: f64 = mem.load_f64(UV + v2o as usize * 8)
                            su0 = u0_l
                            sv0 = v0_l
                            su1 = u1_l
                            sv1 = v1_l
                            su2 = u2_l
                            sv2 = v2_l
                        } else {
                            su0 = 0.0
                            sv0 = 0.0
                            su1 = 1.0
                            sv1 = 0.0
                            su2 = 1.0
                            sv2 = 1.0
                        }
                        mem.store_f64(alane + layout.ALPHA_LANE_U0, su0)
                        mem.store_f64(alane + layout.ALPHA_LANE_V0, sv0)
                        mem.store_f64(alane + layout.ALPHA_LANE_U1, su1)
                        mem.store_f64(alane + layout.ALPHA_LANE_V1, sv1)
                        mem.store_f64(alane + layout.ALPHA_LANE_U2, su2)
                        mem.store_f64(alane + layout.ALPHA_LANE_V2, sv2)
                    }
                } else {
                    let om_p: usize = meta_arr + tri64 as usize * layout.BVH_PRIM_REF_SIZE
                    mem.store_i32(om_p + layout.BVH_PRIM_REF_MESH_ID, mid)
                    mem.store_i32(om_p + layout.BVH_PRIM_REF_TRIANGLE_ID, tid)
                }
                let lane1: i32 = cur_lane + 1
                var next_lane: i32 = 0
                if lane1 == 8 {
                    mem.store_i32(blk_cnt_p, blk_i + 1)
                    next_lane = 0
                } else {
                    next_lane = lane1
                }
                let pi1: i32 = pi + 1
                pi = pi1
                cur_lane = next_lane
            }
        } else {
            let sec: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
            let left: i32 = bn_idx + 1
            mem.store_i32(stk + spm1 as i64 as usize * 4, sec)
            mem.store_i32(stk + (spm1 + 1) as i64 as usize * 4, left)
            let sp_both: i32 = spm1 + 2
            sp_n = sp_both
            lane_n = lane
        }
        sp = sp_n
        lane = lane_n
    }
    if lane > 0 {
        let tblk_i: i32 = mem.load_i32(blk_cnt_p)
        mem.store_i32(blk_cnt_p, tblk_i + 1)
    }
    let end_tri: i32 = mem.load_i32(tri_cnt_p)
    return end_tri - first_tri
}

// Pack all curves in a pure-curve binary leaf into contiguous segment IDs
fn pack_leaf_curves(bin_idx: i32, bin_nodes: usize, prims: usize, curves_2: usize, hot_curves: usize, hc_cnt_p: usize, out_first_hc: usize) -> i32 {
    let bnp: usize = bin_nodes + bin_idx as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
    let fp: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
    let np16: i16 = mem.load_i16(bnp + layout.LINEAR_BVH_NODE_COUNT)
    let np: i32 = np16 as u16 as i32
    let first_hc: i32 = mem.load_i32(hc_cnt_p)
    mem.store_i32(out_first_hc, first_hc)
    mem.store_i32(hc_cnt_p, first_hc + np)
    if !(np > 0) {
        return np
    }
    var k: i32 = 0
    loop {
        let tid_p: usize = (prims + (fp + k) as i64 as usize * layout.BVH_PRIM_REF_SIZE) + layout.BVH_PRIM_REF_TRIANGLE_ID
        let cid: i32 = mem.load_i32(tid_p)
        let dst: usize = hot_curves + (first_hc + k) as i64 as usize * layout.HOT_CURVE_SIZE
        mem.store_i32(dst, cid)
        let k1: i32 = k + 1
        if !(k1 < np) {
            break
        }
        k = k1
    }
    return np
}

fn pack_subtree_blps(bin_root: i32, bin_nodes: usize, prims: usize, shapes_2: usize, has_tex: i32, hot_blps: usize, blp_cnt_p: usize, out_first_blp: usize) -> i32 {
    let stk: usize = mem.stack(512, 4)
    let first_blp: i32 = mem.load_i32(blp_cnt_p)
    mem.store_i32(out_first_blp, first_blp)
    mem.store_i32(stk, bin_root)
    var sp: i32 = 1
    var cur_b: i32 = first_blp
    while !(sp <= 0) {
        let spm1: i32 = sp - 1
        let sp64: i64 = spm1 as i64
        let bn_idx: i32 = mem.load_i32(stk + sp64 as usize * 4)
        let bnp: usize = bin_nodes + bn_idx as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
        let np16: i16 = mem.load_i16(bnp + layout.LINEAR_BVH_NODE_COUNT)
        let np: i32 = np16 as u16 as i32
        var sp_n: i32 = 0
        var cur_b_n: i32 = 0
        if np > 0 {
            let first_p: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
            let end_p: i32 = first_p + np
            var pi: i32 = first_p
            var bi: i32 = cur_b
            loop {
                if pi >= end_p {
                    sp_n = spm1
                    cur_b_n = bi
                    break
                }
                let sid_p: usize = (prims + pi as i64 as usize * layout.BVH_PRIM_REF_SIZE) + layout.BVH_PRIM_REF_TRIANGLE_ID
                let sid: i32 = mem.load_i32(sid_p)
                shapes_ext.blp_pack_hot(shapes_2 + sid as i64 as usize * layout.PBRT_SHAPE_SIZE, sid, has_tex, hot_blps + bi as i64 as usize * layout.HOT_BLP_SIZE)
                let bi1: i32 = bi + 1
                let pi1: i32 = pi + 1
                pi = pi1
                bi = bi1
            }
        } else {
            let sec: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
            let left: i32 = bn_idx + 1
            mem.store_i32(stk + sp64 as usize * 4, sec)
            mem.store_i32(stk + (spm1 + 1) as i64 as usize * 4, left)
            let sp_both: i32 = spm1 + 2
            sp_n = sp_both
            cur_b_n = cur_b
        }
        sp = sp_n
        cur_b = cur_b_n
    }
    mem.store_i32(blp_cnt_p, cur_b)
    return cur_b - first_blp
}

// Evaluate expandability + surface area of binary node cb: returns >= 0.0 if expandable, -1.0 if leaf/collapsible
fn eval_slot_sa(cb: i32, bin_nodes: usize, sub_info: usize) -> f64 {
    let cb64: i64 = cb as i64
    let cnode: usize = bin_nodes + cb64 as usize * layout.LINEAR_BVH_NODE_SIZE
    let cnp16: i16 = mem.load_i16(cnode + layout.LINEAR_BVH_NODE_COUNT)
    if cnp16 != 0 {
        return -1.0
    }
    let csi: i32 = mem.load_i32(sub_info + cb64 as usize * 4)
    let cat: i32 = csi & 1073741824
    let cbc: i32 = csi & 134217728
    let cpc: i32 = csi & 134217727
    let c_is_t: bool = cat != 0
    let keep_t8: bool = c_is_t && (cpc <= 8)
    if keep_t8 || (cbc != 0) {
        return -1.0
    }
    let cbox: rec.Bounds3f = codec.read_bounds3f(cnode)
    let area: f64 = box_sa(cbox)
    return area
}

// Greedy surface-area 8-way child selection with cached (sa, is_expandable) in c_sa[8]
fn mbvh8_select_children(bin_idx: i32, bin_nodes: usize, sub_info: usize, c_bin: usize) -> i32 {
    let c_sa: usize = mem.stack(64, 16)
    let b64: i64 = bin_idx as i64
    let bnp: usize = bin_nodes + b64 as usize * layout.LINEAR_BVH_NODE_SIZE
    let np16: i16 = mem.load_i16(bnp + layout.LINEAR_BVH_NODE_COUNT)
    let si_v: i32 = mem.load_i32(sub_info + b64 as usize * 4)
    let all_tri_r: i32 = si_v & 1073741824
    let blp_coll_r: i32 = si_v & 134217728
    let pcnt_r: i32 = si_v & 134217727
    let is_tri_r: bool = all_tri_r != 0
    let tri_leaf_r: bool = is_tri_r && (pcnt_r <= 8)
    let blp_leaf_r: bool = blp_coll_r != 0
    if ((np16 as u16 as i32 > 0) || tri_leaf_r) || blp_leaf_r {
        mem.store_i32(c_bin, bin_idx)
        return 1
    }
    let sec: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
    let left: i32 = bin_idx + 1
    mem.store_i32(c_bin, left)
    mem.store_i32(c_bin + 4, sec)
    let sa0: f64 = eval_slot_sa(left, bin_nodes, sub_info)
    let sa1: f64 = eval_slot_sa(sec, bin_nodes, sub_info)
    mem.store_f64(c_sa, sa0)
    mem.store_f64(c_sa + 8, sa1)
    var nc: i32 = 2
    while !(nc >= 8) {
        var si: i32 = 0
        var best_s: i32 = -1
        var best_a: f64 = -1.0
        var bs_u: i32 = 0
        loop {
            let area: f64 = mem.load_f64(c_sa + si as i64 as usize * 8)
            let better: bool = area > best_a
            bs_u = if better { si } else { best_s }
            let ba_u: f64 = if better { area } else { best_a }
            let si1: i32 = si + 1
            if !(si1 < nc) {
                break
            }
            si = si1
            best_s = bs_u
            best_a = ba_u
        }
        if !(bs_u >= 0) {
            break
        }
        let bs64: i64 = bs_u as i64
        let bs_p: usize = c_bin + bs64 as usize * 4
        let old_cb: i32 = mem.load_i32(bs_p)
        let old_sec_p: usize = (bin_nodes + old_cb as i64 as usize * layout.LINEAR_BVH_NODE_SIZE) + layout.LINEAR_BVH_NODE_OFFSET
        let old_sec: i32 = mem.load_i32(old_sec_p)
        let old_left: i32 = old_cb + 1
        mem.store_i32(bs_p, old_left)
        let nc64: i64 = nc as i64
        mem.store_i32(c_bin + nc64 as usize * 4, old_sec)
        let sa_l: f64 = eval_slot_sa(old_left, bin_nodes, sub_info)
        let sa_r: f64 = eval_slot_sa(old_sec, bin_nodes, sub_info)
        mem.store_f64(c_sa + bs64 as usize * 8, sa_l)
        mem.store_f64(c_sa + nc64 as usize * 8, sa_r)
        let nc1: i32 = nc + 1
        nc = nc1
    }
    return nc
}

// Conservatively quantize 1 axis of an 8-child origin+scale MBVH8 node into (origin, scale, qmin[8], qmax[8])
// Guarantees origin + qmin[i]*scale <= vmin[i] and origin + qmax[i]*scale >= vmax[i] in f32, fma, and f64.
fn quantize_axis(n_c: i32, vmin: rec.F64x8, vmax: rec.F64x8, out_orig: usize, out_scale: usize, out_qmin: usize, out_qmax: usize) {
    var i: i32 = 0
    var pmin: f64 = mem.f64_from_bits(0x7ff0000000000000)
    var pmax: f64 = mem.f64_from_bits(0xfff0000000000000)
    var pmin1: f64 = 0.0
    var pmax1: f64 = 0.0
    loop {
        pmin1 = fmin_s(pmin, vec.at_f64x8(vmin, i as i32))
        pmax1 = fmax_s(pmax, vec.at_f64x8(vmax, i as i32))
        let i1: i32 = i + 1
        if !(i1 < n_c) {
            break
        }
        i = i1
        pmin = pmin1
        pmax = pmax1
    }
    mem.store_f64(out_orig, pmin1)
    let pmin_d: f64 = pmin1
    let pmax_d: f64 = pmax1
    let ext_d: f64 = pmax_d - pmin_d
    let ext_le0: bool = !(ext_d > 0.0)
    if ext_le0 || (ext_d == mem.f64_from_bits(0x7ff0000000000000)) {
        mem.store_f64(out_scale, 0.0)
        var fi: i32 = 0
        var fqn: rec.Bytex8 = rec.Bytex8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }
        var fqn1: rec.Bytex8 = rec.zero_bytex8()
        loop {
            let qv_f: u8 = if fi < n_c { 0 } else { 255 }
            fqn1 = vec.replace_bytex8(fqn, qv_f, fi as i32)
            let fi1: i32 = fi + 1
            if !(fi1 < 8) {
                break
            }
            fi = fi1
            fqn = fqn1
        }
        codec.write_bytex8(out_qmin, fqn1)
        codec.write_bytex8(out_qmax, rec.Bytex8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 })
        return
    }
    let s_raw: f64 = ext_d / 255.0
    let s_init: f64 = if s_raw > 0.0 { s_raw } else { 2.2250738585072014e-308 }
    var scale: f64 = s_init
    var sc_d: f64 = 0.0
    loop {
        let s_fin: bool = scale < mem.f64_from_bits(0x7ff0000000000000)
        let s_top_a: f64 = pmin1 + (255.0 * scale)
        let s_top_f: f64 = ffi.fma_f64(255.0, scale, pmin1)
        sc_d = scale
        let s_top_d: f64 = pmin_d + (255.0 * sc_d)
        let sb0: bool = s_top_a < pmax1
        let sb1: bool = s_top_f < pmax1
        let sb2: bool = s_top_d < pmax_d
        if !(s_fin && ((sb0 || sb1) || sb2)) {
            break
        }
        let s_up: f64 = mem.f64_from_bits((mem.f64_bits(scale) as i64 + 1) as u64)
        scale = s_up
    }
    mem.store_f64(out_scale, scale)
    let inv_s_d: f64 = 1.0 / sc_d
    var qi: i32 = 0
    var qmin_v: rec.Bytex8 = rec.Bytex8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }
    var qmax_v: rec.Bytex8 = rec.Bytex8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }
    var qmin_v1: rec.Bytex8 = rec.zero_bytex8()
    var qmax_v1: rec.Bytex8 = rec.zero_bytex8()
    loop {
        var qb_min: u8 = 0
        var qb_max: u8 = 0
        if qi < n_c {
            let cn: f64 = vec.at_f64x8(vmin, qi as i32)
            let cx: f64 = vec.at_f64x8(vmax, qi as i32)
            let cn_d: f64 = cn
            let cx_d: f64 = cx
            let fn_d: f64 = ffi.floor_f64((cn_d - pmin_d) * inv_s_d)
            let fn0: f64 = if fn_d >= 0.0 { fn_d } else { 0.0 }
            let q0_init: i32 = (if fn0 <= 255.0 { fn0 } else { 255.0 }) as i32
            var q0: i32 = q0_init
            while q0 > 0 {
                let q0f: f64 = q0 as f64
                let q0_a: f64 = pmin1 + (q0f * scale)
                let q0_fma: f64 = ffi.fma_f64(q0f, scale, pmin1)
                let q0_ad: f64 = pmin_d + (q0 as f64 * sc_d)
                let qn_b0: bool = q0_a > cn
                let qn_b1: bool = q0_fma > cn
                let qn_b2: bool = q0_ad > cn_d
                if !((qn_b0 || qn_b1) || qn_b2) {
                    break
                }
                let q0_dec: i32 = q0 - 1
                q0 = q0_dec
            }
            let qmin_b: u8 = q0 as u8
            let fx_d: f64 = ffi.ceil_f64((cx_d - pmin_d) * inv_s_d)
            let fx0: f64 = if fx_d >= 0.0 { fx_d } else { 0.0 }
            let q1_init: i32 = (if fx0 <= 255.0 { fx0 } else { 255.0 }) as i32
            var q1: i32 = q1_init
            while q1 < 255 {
                let q1f: f64 = q1 as f64
                let q1_a: f64 = pmin1 + (q1f * scale)
                let q1_fma: f64 = ffi.fma_f64(q1f, scale, pmin1)
                let q1_ad: f64 = pmin_d + (q1 as f64 * sc_d)
                let qx_b0: bool = q1_a < cx
                let qx_b1: bool = q1_fma < cx
                let qx_b2: bool = q1_ad < cx_d
                if !((qx_b0 || qx_b1) || qx_b2) {
                    break
                }
                let q1_inc: i32 = q1 + 1
                q1 = q1_inc
            }
            let qmax_b: u8 = q1 as u8
            qb_min = qmin_b
            qb_max = qmax_b
        } else {
            qb_min = 255
            qb_max = 0
        }
        qmin_v1 = vec.replace_bytex8(qmin_v, qb_min, qi as i32)
        qmax_v1 = vec.replace_bytex8(qmax_v, qb_max, qi as i32)
        let qi1: i32 = qi + 1
        if !(qi1 < 8) {
            break
        }
        qi = qi1
        qmin_v = qmin_v1
        qmax_v = qmax_v1
    }
    codec.write_bytex8(out_qmin, qmin_v1)
    codec.write_bytex8(out_qmax, qmax_v1)
}

fn mbvh8_quantize_store(mnode: usize, n_c: i32, vminX: rec.F64x8, vmaxX: rec.F64x8, vminY: rec.F64x8, vmaxY: rec.F64x8, vminZ: rec.F64x8, vmaxZ: rec.F64x8) {
    quantize_axis(n_c, vminX, vmaxX, mnode + layout.MBVH8_NODE_ORIGIN, mnode + layout.MBVH8_NODE_SCALE, mnode + layout.MBVH8_NODE_QX, mnode + layout.MBVH8_NODE_QX + 8)
    quantize_axis(n_c, vminY, vmaxY, mnode + layout.MBVH8_NODE_ORIGIN + 8, mnode + layout.MBVH8_NODE_SCALE + 8, mnode + layout.MBVH8_NODE_QY, mnode + layout.MBVH8_NODE_QY + 8)
    quantize_axis(n_c, vminZ, vmaxZ, mnode + layout.MBVH8_NODE_ORIGIN + 16, mnode + layout.MBVH8_NODE_SCALE + 16, mnode + layout.MBVH8_NODE_QZ, mnode + layout.MBVH8_NODE_QZ + 8)
    mem.store_i64(mnode + layout.MBVH8_NODE_VALID_MASK_F, ((1 << n_c) - 1) as u32 as i64 | 4607182418800017408)
    mem.store_i64(mnode + layout.MBVH8_NODE_PAD0, 0)
}

fn mbvh8_collapse_rec(bin_idx: i32, bin_nodes: usize, sub_info: usize, prims: usize, meshes: usize, curves_2: usize, shapes_2: usize, has_tex: i32, mbvh_nodes: usize, mbvh_cnt_p: usize, tri8_verts: usize, tri8_base: usize, tri8_prims: usize, tri8_cnt_p: usize, tri8_tri_cnt_p: usize, alpha_verts: usize, alpha_base: usize, alpha_lanes: usize, alpha_cnt_p: usize, alpha_tri_cnt_p: usize, hot_curves: usize, hc_cnt_p: usize, hot_blps: usize, blp_cnt_p: usize) -> i32 {
    let c_bin: usize = mem.stack(32, 4)
    let first_blk_a: usize = mem.stack(4, 4)
    let first_hc_a: usize = mem.stack(4, 4)
    let first_blp_a: usize = mem.stack(4, 4)
    let my_id: i32 = mem.load_i32(mbvh_cnt_p)
    mem.store_i32(mbvh_cnt_p, my_id + 1)
    let n_c: i32 = mbvh8_select_children(bin_idx, bin_nodes, sub_info, c_bin)
    let mnode: usize = mbvh_nodes + my_id as i64 as usize * layout.MBVH8_NODE_SIZE
    let has_hc_buf: bool = hot_curves != 0
    let has_blp_buf: bool = hot_blps != 0
    var fi: i32 = 0
    var vminX: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
    var vmaxX: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
    var vminY: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
    var vmaxY: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
    var vminZ: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
    var vmaxZ: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
    while !(fi >= n_c) {
        let fi64: i64 = fi as i64
        let fcb: i32 = mem.load_i32(c_bin + fi64 as usize * 4)
        let fcb64: i64 = fcb as i64
        let fnode: usize = bin_nodes + fcb64 as usize * layout.LINEAR_BVH_NODE_SIZE
        let fbox: rec.Bounds3f = codec.read_bounds3f(fnode)
        let fbmin: rec.Vec3f = fbox.lo
        let fbmax: rec.Vec3f = fbox.hi
        let vminX1: rec.F64x8 = vec.replace_f64x8(vminX, fbmin.x, fi as i32)
        let vmaxX1: rec.F64x8 = vec.replace_f64x8(vmaxX, fbmax.x, fi as i32)
        let vminY1: rec.F64x8 = vec.replace_f64x8(vminY, fbmin.y, fi as i32)
        let vmaxY1: rec.F64x8 = vec.replace_f64x8(vmaxY, fbmax.y, fi as i32)
        let vminZ1: rec.F64x8 = vec.replace_f64x8(vminZ, fbmin.z, fi as i32)
        let vmaxZ1: rec.F64x8 = vec.replace_f64x8(vmaxZ, fbmax.z, fi as i32)
        let fnp16: i16 = mem.load_i16(fnode + layout.LINEAR_BVH_NODE_COUNT)
        let fnp: i32 = fnp16 as u16 as i32
        let fsi: i32 = mem.load_i32(sub_info + fcb64 as usize * 4)
        let fat: i32 = fsi & 1073741824
        let fac: i32 = fsi & - 2147483648
        let fha: i32 = fsi & 536870912
        let fbc: i32 = fsi & 134217728
        let fpc: i32 = fsi & 134217727
        let f_all_tri: bool = fat != 0
        let f_all_cv: bool = fac != 0
        let f_has_alpha: bool = fha != 0
        let f_blp_coll: bool = fbc != 0
        let f_is_leaf: bool = fnp > 0
        var c_idx: i32 = 0
        var c_meta: i32 = 0
        if f_all_tri && (f_is_leaf || (fpc <= 8)) {
            if f_has_alpha {
                let n_tris_a: i32 = pack_subtree_tris(fcb, true, bin_nodes, prims, meshes, alpha_verts, alpha_base, alpha_lanes, alpha_cnt_p, alpha_tri_cnt_p, first_blk_a)
                let fblk_a: i32 = mem.load_i32(first_blk_a)
                let tmeta_a: i32 = 16383 + n_tris_a
                c_idx = fblk_a
                c_meta = tmeta_a
            } else {
                let n_tris_o: i32 = pack_subtree_tris(fcb, false, bin_nodes, prims, meshes, tri8_verts, tri8_base, tri8_prims, tri8_cnt_p, tri8_tri_cnt_p, first_blk_a)
                let fblk_o: i32 = mem.load_i32(first_blk_a)
                let tmeta_o: i32 = 1 + n_tris_o
                c_idx = fblk_o
                c_meta = tmeta_o
            }
        } else {
            if f_blp_coll && has_blp_buf {
                let n_blp_p: i32 = pack_subtree_blps(fcb, bin_nodes, prims, shapes_2, has_tex, hot_blps, blp_cnt_p, first_blp_a)
                let fblp: i32 = mem.load_i32(first_blp_a)
                let blpmeta: i32 = 40960 + n_blp_p
                c_idx = fblp
                c_meta = blpmeta
            } else {
                if f_is_leaf {
                    if f_all_cv && has_hc_buf {
                        let n_hc_p: i32 = pack_leaf_curves(fcb, bin_nodes, prims, curves_2, hot_curves, hc_cnt_p, first_hc_a)
                        let fhc: i32 = mem.load_i32(first_hc_a)
                        let hcmeta: i32 = 49152 + n_hc_p
                        c_idx = fhc
                        c_meta = hcmeta
                    } else {
                        let fg_off: i32 = mem.load_i32(fnode + layout.LINEAR_BVH_NODE_OFFSET)
                        let gmeta: i32 = 32768 + fnp
                        c_idx = fg_off
                        c_meta = gmeta
                    }
                } else {
                    let cid: i32 = mbvh8_collapse_rec(fcb, bin_nodes, sub_info, prims, meshes, curves_2, shapes_2, has_tex, mbvh_nodes, mbvh_cnt_p, tri8_verts, tri8_base, tri8_prims, tri8_cnt_p, tri8_tri_cnt_p, alpha_verts, alpha_base, alpha_lanes, alpha_cnt_p, alpha_tri_cnt_p, hot_curves, hc_cnt_p, hot_blps, blp_cnt_p)
                    c_idx = cid
                    c_meta = 1
                }
            }
        }
        mem.store_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + fi64 as usize * 4, c_idx)
        mem.store_i16(mnode + layout.MBVH8_NODE_CHILD_META + fi64 as usize * 2, c_meta as i16)
        let fi1: i32 = fi + 1
        fi = fi1
        vminX = vminX1
        vmaxX = vmaxX1
        vminY = vminY1
        vmaxY = vmaxY1
        vminZ = vminZ1
        vmaxZ = vmaxZ1
    }
    mbvh8_quantize_store(mnode, n_c, vminX, vmaxX, vminY, vmaxY, vminZ, vmaxZ)
    return my_id
}

// Exact dry-run count of MBVH8Node, opaque Tri8Verts/tris, alpha Tri8Verts/tris, HotCurves, and HotBLPs
fn mbvh8_count_rec(bin_idx: i32, bin_nodes: usize, sub_info: usize, mbvh_cnt_p: usize, tri8_cnt_p: usize, tri8_tri_cnt_p: usize, hc_cnt_p: usize, alpha_cnt_p: usize, alpha_tri_cnt_p: usize, blp_cnt_p: usize) {
    let c_bin: usize = mem.stack(32, 4)
    let my_id: i32 = mem.load_i32(mbvh_cnt_p)
    mem.store_i32(mbvh_cnt_p, my_id + 1)
    let n_c: i32 = mbvh8_select_children(bin_idx, bin_nodes, sub_info, c_bin)
    var fi: i32 = 0
    while !(fi >= n_c) {
        let fcb: i32 = mem.load_i32(c_bin + fi as i64 as usize * 4)
        let fcb64: i64 = fcb as i64
        let fnp_p: usize = (bin_nodes + fcb64 as usize * layout.LINEAR_BVH_NODE_SIZE) + layout.LINEAR_BVH_NODE_COUNT
        let fnp16: i16 = mem.load_i16(fnp_p)
        let fnp: i32 = fnp16 as u16 as i32
        let fsi: i32 = mem.load_i32(sub_info + fcb64 as usize * 4)
        let fat: i32 = fsi & 1073741824
        let fac: i32 = fsi & - 2147483648
        let fha: i32 = fsi & 536870912
        let fbc: i32 = fsi & 134217728
        let fpc: i32 = fsi & 134217727
        let f_all_tri: bool = fat != 0
        let f_all_cv: bool = fac != 0
        let f_has_alpha: bool = fha != 0
        let f_blp_coll: bool = fbc != 0
        let f_is_leaf: bool = fnp > 0
        if f_all_tri && (f_is_leaf || (fpc <= 8)) {
            let n_blks: i32 = ((fpc + 7) as u32 >> 3 as u32) as i32
            if f_has_alpha {
                let ac_old: i32 = mem.load_i32(alpha_cnt_p)
                mem.store_i32(alpha_cnt_p, ac_old + n_blks)
                let at_old: i32 = mem.load_i32(alpha_tri_cnt_p)
                mem.store_i32(alpha_tri_cnt_p, at_old + fpc)
            } else {
                let tc_old: i32 = mem.load_i32(tri8_cnt_p)
                mem.store_i32(tri8_cnt_p, tc_old + n_blks)
                let tt_old: i32 = mem.load_i32(tri8_tri_cnt_p)
                mem.store_i32(tri8_tri_cnt_p, tt_old + fpc)
            }
        } else {
            if f_blp_coll {
                let bc_old: i32 = mem.load_i32(blp_cnt_p)
                mem.store_i32(blp_cnt_p, bc_old + fpc)
            } else {
                if f_is_leaf {
                    if f_all_cv {
                        let hc_old: i32 = mem.load_i32(hc_cnt_p)
                        mem.store_i32(hc_cnt_p, hc_old + fnp)
                    }
                } else {
                    mbvh8_count_rec(fcb, bin_nodes, sub_info, mbvh_cnt_p, tri8_cnt_p, tri8_tri_cnt_p, hc_cnt_p, alpha_cnt_p, alpha_tri_cnt_p, blp_cnt_p)
                }
            }
        }
        let fi1: i32 = fi + 1
        fi = fi1
    }
}

// Combine two children's sub_info values at binary interior node i (children i+1 and sec).
// Evaluates pure-BLP subtree collapse (<= 4 patches & (sa_p == 0 || sa_c >= 0.85 * sa_p)) matching c/src/geo/bvh.c.
fn combine_sub_info(i: i32, sec: i32, bin_nodes: usize, lv: i32, rv: i32) -> i32 {
    let flags_all: i32 = (lv & rv) & - 805306368
    let flag_alpha: i32 = (lv | rv) & 536870912
    let lc: i32 = lv & 134217727
    let sc0: i32 = lc + (rv & 134217727)
    let sc: i32 = if sc0 > 134217727 { 134217727 } else { sc0 }
    let is_ab: bool = (flags_all & 268435456) != 0
    var blp_coll: i32 = 0
    if !(is_ab && (sc <= 4)) {
        blp_coll = 0
        return ((flags_all | flag_alpha) | blp_coll) | sc
    }
    let lnp: usize = bin_nodes + (i + 1) as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
    let pbox: rec.Bounds3f = codec.read_bounds3f(bin_nodes + i as i64 as usize * layout.LINEAR_BVH_NODE_SIZE)
    let lbox: rec.Bounds3f = codec.read_bounds3f(lnp)
    let rbox: rec.Bounds3f = codec.read_bounds3f(bin_nodes + sec as i64 as usize * layout.LINEAR_BVH_NODE_SIZE)
    let sa_p: f64 = box_sa(pbox)
    let sa_l: f64 = box_sa(lbox)
    let sa_r: f64 = box_sa(rbox)
    let sa_c: f64 = sa_l + sa_r
    let sa_p_z: bool = sa_p == 0.0
    let cbit: i32 = if sa_p_z || (sa_c >= (0.85 * sa_p)) { 134217728 } else { 0 }
    blp_coll = cbit
    return ((flags_all | flag_alpha) | blp_coll) | sc
}

// Bottom-up sub_info pass over contiguous DFS subtree range [start, end)
// Encodes: bit 31 = all_curve (AND), bit 30 = all_tri (AND, includes alpha.),
// bit 29 = has_alpha (OR, when has_tex .= 0), bit 28 = all_blp (AND),
// bit 27 = blp_collapse (pure-BLP leaf or <=4-patch subtree with sa_c >= 0.85*sa_p),
// bits 0..26 = prim_count (clamped to 134217727)
fn sub_info_range(start: i32, end: i32, bin_nodes: usize, sub_info: usize, prims: usize, meshes: usize, shapes_2: usize, has_tex: i32) {
    let ht_b: bool = has_tex != 0
    let has_sh: bool = shapes_2 != 0
    let i_init: i32 = end - 1
    var i: i32 = i_init
    while !(i < start) {
        let i64_value: i64 = i as i64
        let bnp: usize = bin_nodes + i64_value as usize * layout.LINEAR_BVH_NODE_SIZE
        let np16: i16 = mem.load_i16(bnp + layout.LINEAR_BVH_NODE_COUNT)
        let np: i32 = np16 as u16 as i32
        var val: i32 = 0
        if np > 0 {
            let fp: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
            let ep: i32 = fp + np
            var pi: i32 = fp
            var at: i32 = 1073741824
            var ac: i32 = -2147483648
            var ab: i32 = 268435456
            var ha: i32 = 0
            while !(pi >= ep) {
                let prp: usize = prims + pi as i64 as usize * layout.BVH_PRIM_REF_SIZE
                let mid: i32 = mem.load_i32(prp)
                var at1: i32 = 0
                var ac1: i32 = 0
                var ab1: i32 = 0
                var ha1: i32 = 0
                if mid >= 0 {
                    let f8_p: usize = (meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE) + layout.PBRT_TRI_MESH_REVERSE_ORIENT
                    let f8_v: i32 = mem.load_i32(f8_p)
                    let ha_bit: i32 = if ((f8_v as u32 >> 1 as u32) as i32 != 0) && ht_b { 536870912 } else { 0 }
                    let ha_t: i32 = ha | ha_bit
                    at1 = at
                    ac1 = 0
                    ab1 = 0
                    ha1 = ha_t
                } else {
                    if (mid == -1) && has_sh {
                        let sid: i32 = mem.load_i32(prp + layout.BVH_PRIM_REF_TRIANGLE_ID)
                        let shp: usize = shapes_2 + sid as i64 as usize * layout.PBRT_SHAPE_SIZE
                        let sk: i32 = mem.load_i32(shp + layout.PBRT_SHAPE_KIND)
                        let sex: usize = mem.load_usize(shp + layout.PBRT_SHAPE_EXTRA)
                        let is_k3: bool = sk == 3
                        let ab_sh: i32 = if is_k3 && (sex != 0) { ab } else { 0 }
                        at1 = 0
                        ac1 = 0
                        ab1 = ab_sh
                        ha1 = ha
                    } else {
                        let ac_nt: i32 = if mid == -2 { ac } else { 0 }
                        at1 = 0
                        ac1 = ac_nt
                        ab1 = 0
                        ha1 = ha
                    }
                }
                let pi1: i32 = pi + 1
                pi = pi1
                at = at1
                ac = ac1
                ab = ab1
                ha = ha1
            }
            let ab_fin: i32 = if np <= 8191 { ab } else { 0 }
            let blp_coll_l: i32 = if ab_fin != 0 { 134217728 } else { 0 }
            let linfo: i32 = ((((at | ac) | ab_fin) | blp_coll_l) | ha) | np
            val = linfo
        } else {
            let sec: i32 = mem.load_i32(bnp + layout.LINEAR_BVH_NODE_OFFSET)
            let lv: i32 = mem.load_i32(sub_info + (i + 1) as i64 as usize * 4)
            let rv: i32 = mem.load_i32(sub_info + sec as i64 as usize * 4)
            let iinfo: i32 = combine_sub_info(i, sec, bin_nodes, lv, rv)
            val = iinfo
        }
        mem.store_i32(sub_info + i64_value as usize * 4, val)
        let i_prev: i32 = i - 1
        i = i_prev
    }
}

fn sub_info_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let bin_nodes: usize = mem.load_usize(ctx + layout.SUB_INFO_CTX_NODES)
    let sub_info: usize = mem.load_usize(ctx + layout.SUB_INFO_CTX_SUB_INFO)
    let prims: usize = mem.load_usize(ctx + layout.SUB_INFO_CTX_PRIMS)
    let meshes: usize = mem.load_usize(ctx + layout.SUB_INFO_CTX_MESHES)
    let tasks: usize = mem.load_usize(ctx + layout.SUB_INFO_CTX_TASKS)
    let has_tex: i32 = mem.load_i32(ctx + layout.SUB_INFO_CTX_HAS_TEXTURES)
    let shapes_2: usize = mem.load_usize(ctx + layout.SUB_INFO_CTX_SHAPES)
    if lo >= hi {
        return
    }
    var k: i64 = lo
    loop {
        let tp: usize = tasks + k as usize * layout.SUB_INFO_TASK_SIZE
        let s: i32 = mem.load_i32(tp + layout.SUB_INFO_TASK_START)
        let e: i32 = mem.load_i32(tp + layout.SUB_INFO_TASK_END)
        sub_info_range(s, e, bin_nodes, sub_info, prims, meshes, shapes_2, has_tex)
        let k1: i64 = k + 1
        if !(k1 < hi) {
            break
        }
        k = k1
    }
}

fn mbvh8_count_task_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let cm: usize = mem.stack(4, 4)
    let ct: usize = mem.stack(4, 4)
    let ctt: usize = mem.stack(4, 4)
    let ch: usize = mem.stack(4, 4)
    let ca: usize = mem.stack(4, 4)
    let cat: usize = mem.stack(4, 4)
    let cb: usize = mem.stack(4, 4)
    let bin_nodes: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_BIN_NODES)
    let sub_info: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_SUB_INFO)
    let ftasks: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_FTASKS)
    let cnt_m: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_CNT_M)
    let cnt_t8: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_CNT_T8)
    let cnt_t8t: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_CNT_T8T)
    let cnt_hc: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_CNT_HC)
    let cnt_a: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_CNT_A)
    let cnt_at: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_CNT_AT)
    let cnt_blp: usize = mem.load_usize(ctx + layout.MBVH8_COUNT_CTX_CNT_BLP)
    if lo >= hi {
        return
    }
    var f: i64 = lo
    loop {
        let fp: usize = ftasks + f as usize * layout.MBVH8_FRONTIER_SIZE + layout.MBVH8_FRONTIER_CHILDREN
        let fcb: i32 = mem.load_i32(fp)
        let fcb64: i64 = fcb as i64
        let fnp_p: usize = (bin_nodes + fcb64 as usize * layout.LINEAR_BVH_NODE_SIZE) + layout.LINEAR_BVH_NODE_COUNT
        let fnp16: i16 = mem.load_i16(fnp_p)
        let fnp: i32 = fnp16 as u16 as i32
        let fsi: i32 = mem.load_i32(sub_info + fcb64 as usize * 4)
        let fat: i32 = fsi & 1073741824
        let fac: i32 = fsi & - 2147483648
        let fha: i32 = fsi & 536870912
        let fbc: i32 = fsi & 134217728
        let fpc: i32 = fsi & 134217727
        let f_all_tri: bool = fat != 0
        let f_all_cv: bool = fac != 0
        let f_has_alpha: bool = fha != 0
        let f_blp_coll: bool = fbc != 0
        let f_is_leaf: bool = fnp > 0
        var om: i32 = 0
        var ot: i32 = 0
        var ott: i32 = 0
        var oh: i32 = 0
        var oa: i32 = 0
        var oat: i32 = 0
        var ob: i32 = 0
        if f_all_tri && (f_is_leaf || (fpc <= 8)) {
            let nb: i32 = ((fpc + 7) as u32 >> 3 as u32) as i32
            let nt_t8: i32 = if f_has_alpha { 0 } else { nb }
            let ntt_t8: i32 = if f_has_alpha { 0 } else { fpc }
            let na_t8: i32 = if f_has_alpha { nb } else { 0 }
            let nat_t8: i32 = if f_has_alpha { fpc } else { 0 }
            om = 0
            ot = nt_t8
            ott = ntt_t8
            oh = 0
            oa = na_t8
            oat = nat_t8
            ob = 0
        } else {
            if f_blp_coll {
                om = 0
                ot = 0
                ott = 0
                oh = 0
                oa = 0
                oat = 0
                ob = fpc
            } else {
                if f_is_leaf {
                    let nhc_l: i32 = if f_all_cv { fnp } else { 0 }
                    om = 0
                    ot = 0
                    ott = 0
                    oh = nhc_l
                    oa = 0
                    oat = 0
                    ob = 0
                } else {
                    mem.store_i32(cm, 0)
                    mem.store_i32(ct, 0)
                    mem.store_i32(ctt, 0)
                    mem.store_i32(ch, 0)
                    mem.store_i32(ca, 0)
                    mem.store_i32(cat, 0)
                    mem.store_i32(cb, 0)
                    mbvh8_count_rec(fcb, bin_nodes, sub_info, cm, ct, ctt, ch, ca, cat, cb)
                    let rm_i: i32 = mem.load_i32(cm)
                    let rt_i: i32 = mem.load_i32(ct)
                    let rtt_i: i32 = mem.load_i32(ctt)
                    let rh_i: i32 = mem.load_i32(ch)
                    let ra_i: i32 = mem.load_i32(ca)
                    let rat_i: i32 = mem.load_i32(cat)
                    let rb_i: i32 = mem.load_i32(cb)
                    om = rm_i
                    ot = rt_i
                    ott = rtt_i
                    oh = rh_i
                    oa = ra_i
                    oat = rat_i
                    ob = rb_i
                }
            }
        }
        mem.store_i32(cnt_m + f as usize * 4, om)
        mem.store_i32(cnt_t8 + f as usize * 4, ot)
        mem.store_i32(cnt_t8t + f as usize * 4, ott)
        mem.store_i32(cnt_hc + f as usize * 4, oh)
        mem.store_i32(cnt_a + f as usize * 4, oa)
        mem.store_i32(cnt_at + f as usize * 4, oat)
        mem.store_i32(cnt_blp + f as usize * 4, ob)
        let f1: i64 = f + 1
        if !(f1 < hi) {
            break
        }
        f = f1
    }
}

fn mbvh8_collapse_task_worker(lo: i64, hi: i64, tid: i32, ctx: usize) {
    let cur_m: usize = mem.stack(4, 4)
    let cur_t: usize = mem.stack(4, 4)
    let cur_tt: usize = mem.stack(4, 4)
    let cur_h: usize = mem.stack(4, 4)
    let cur_a: usize = mem.stack(4, 4)
    let cur_at: usize = mem.stack(4, 4)
    let cur_b: usize = mem.stack(4, 4)
    let first_b: usize = mem.stack(4, 4)
    let first_h: usize = mem.stack(4, 4)
    let first_blp: usize = mem.stack(4, 4)
    let bin_nodes: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BIN_NODES)
    let sub_info: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_SUB_INFO)
    let prims: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_PRIMS)
    let meshes: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_MESHES)
    let curves_2: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_CURVES)
    let fin_mbvh: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_MBVH)
    let fin_tri_verts: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_TRI_VERTS)
    let fin_tri_base: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_TRI_BASE)
    let fin_tri_prims: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_TRI_PRIMS)
    let fin_hc: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_HC)
    let ftasks: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FTASKS)
    let base_m: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BASE_M)
    let base_t8: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BASE_T8)
    let base_t8t: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BASE_T8T)
    let base_hc: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BASE_HC)
    let res_idx: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_RES_IDX)
    let res_meta: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_RES_META)
    let fin_alpha_verts: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_ALPHA_VERTS)
    let fin_alpha_base: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_ALPHA_BASE)
    let fin_alpha_lanes: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_ALPHA_LANES)
    let base_a: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BASE_A)
    let base_at: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BASE_AT)
    let ft_order: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FT_ORDER)
    let shapes_2: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_SHAPES)
    let has_tex: i32 = mem.load_i32(ctx + layout.MBVH8_COLLAPSE_CTX_HAS_TEX)
    let fin_blp: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_FIN_BLP)
    let base_blp: usize = mem.load_usize(ctx + layout.MBVH8_COLLAPSE_CTX_BASE_BLP)
    let has_hc_buf: bool = fin_hc != 0
    let has_blp_buf: bool = fin_blp != 0
    if lo >= hi {
        return
    }
    var idx: i64 = lo
    loop {
        let f32_value: i32 = mem.load_i32(ft_order + idx as usize * 4)
        let f: i64 = f32_value as i64
        let fp: usize = ftasks + f as usize * layout.MBVH8_FRONTIER_SIZE + layout.MBVH8_FRONTIER_CHILDREN
        let fcb: i32 = mem.load_i32(fp)
        let bm: i32 = mem.load_i32(base_m + f as usize * 4)
        let bt: i32 = mem.load_i32(base_t8 + f as usize * 4)
        let btt: i32 = mem.load_i32(base_t8t + f as usize * 4)
        let bh: i32 = mem.load_i32(base_hc + f as usize * 4)
        let ba: i32 = mem.load_i32(base_a + f as usize * 4)
        let bat: i32 = mem.load_i32(base_at + f as usize * 4)
        let bb: i32 = mem.load_i32(base_blp + f as usize * 4)
        mem.store_i32(cur_m, bm)
        mem.store_i32(cur_t, bt)
        mem.store_i32(cur_tt, btt)
        mem.store_i32(cur_h, bh)
        mem.store_i32(cur_a, ba)
        mem.store_i32(cur_at, bat)
        mem.store_i32(cur_b, bb)
        let fcb64: i64 = fcb as i64
        let fnode: usize = bin_nodes + fcb64 as usize * layout.LINEAR_BVH_NODE_SIZE
        let fnp16: i16 = mem.load_i16(fnode + layout.LINEAR_BVH_NODE_COUNT)
        let fnp: i32 = fnp16 as u16 as i32
        let fsi: i32 = mem.load_i32(sub_info + fcb64 as usize * 4)
        let fat: i32 = fsi & 1073741824
        let fac: i32 = fsi & - 2147483648
        let fha: i32 = fsi & 536870912
        let fbc: i32 = fsi & 134217728
        let fpc: i32 = fsi & 134217727
        let f_all_tri: bool = fat != 0
        let f_all_cv: bool = fac != 0
        let f_has_alpha: bool = fha != 0
        let f_blp_coll: bool = fbc != 0
        let f_is_leaf: bool = fnp > 0
        var ri: i32 = 0
        var rm: i32 = 0
        if f_all_tri && (f_is_leaf || (fpc <= 8)) {
            if f_has_alpha {
                let n_tris_a: i32 = pack_subtree_tris(fcb, true, bin_nodes, prims, meshes, fin_alpha_verts, fin_alpha_base, fin_alpha_lanes, cur_a, cur_at, first_b)
                let fb_a: i32 = mem.load_i32(first_b)
                let tmeta_a: i32 = 16383 + n_tris_a
                ri = fb_a
                rm = tmeta_a
            } else {
                let n_tris_o: i32 = pack_subtree_tris(fcb, false, bin_nodes, prims, meshes, fin_tri_verts, fin_tri_base, fin_tri_prims, cur_t, cur_tt, first_b)
                let fb_o: i32 = mem.load_i32(first_b)
                let tmeta_o: i32 = 1 + n_tris_o
                ri = fb_o
                rm = tmeta_o
            }
        } else {
            if f_blp_coll && has_blp_buf {
                let nblp: i32 = pack_subtree_blps(fcb, bin_nodes, prims, shapes_2, has_tex, fin_blp, cur_b, first_blp)
                let fblp_i: i32 = mem.load_i32(first_blp)
                let blpmeta: i32 = 40960 + nblp
                ri = fblp_i
                rm = blpmeta
            } else {
                if f_is_leaf {
                    if f_all_cv && has_hc_buf {
                        let nhc: i32 = pack_leaf_curves(fcb, bin_nodes, prims, curves_2, fin_hc, cur_h, first_h)
                        let fh_i: i32 = mem.load_i32(first_h)
                        let hcmeta: i32 = 49152 + nhc
                        ri = fh_i
                        rm = hcmeta
                    } else {
                        let fg_off: i32 = mem.load_i32(fnode + layout.LINEAR_BVH_NODE_OFFSET)
                        let gmeta: i32 = 32768 + fnp
                        ri = fg_off
                        rm = gmeta
                    }
                } else {
                    let cid: i32 = mbvh8_collapse_rec(fcb, bin_nodes, sub_info, prims, meshes, curves_2, shapes_2, has_tex, fin_mbvh, cur_m, fin_tri_verts, fin_tri_base, fin_tri_prims, cur_t, cur_tt, fin_alpha_verts, fin_alpha_base, fin_alpha_lanes, cur_a, cur_at, fin_hc, cur_h, fin_blp, cur_b)
                    ri = cid
                    rm = 1
                }
            }
        }
        mem.store_i32(res_idx + f as usize * 4, ri)
        mem.store_i32(res_meta + f as usize * 4, rm)
        let idx1: i64 = idx + 1
        if !(idx1 < hi) {
            break
        }
        idx = idx1
    }
}

// Parallelizes sub_info (256 tasks), count_rec, and collapse_rec + Tri8Verts/AlphaLane/HotCurve/HotBLP packing (up to 2048 frontiers) for nc >= 16384.
fn mbvh8_upgrade(bvh: usize, instances: usize, n_instances: i32, textures: usize, n_mesh_tris: i64) {
    let raw_m_fin: usize = mem.stack(8, 8)
    let raw_t_fin: usize = mem.stack(8, 8)
    let raw_h_fin: usize = mem.stack(8, 8)
    let raw_a_fin: usize = mem.stack(8, 8)
    let raw_b_fin: usize = mem.stack(8, 8)
    let mbvh_cnt: usize = mem.stack(4, 4)
    let tri8_cnt: usize = mem.stack(4, 4)
    let tri8_tri_cnt: usize = mem.stack(4, 4)
    let hc_cnt: usize = mem.stack(4, 4)
    let alpha_cnt: usize = mem.stack(4, 4)
    let alpha_tri_cnt: usize = mem.stack(4, 4)
    let blp_cnt: usize = mem.stack(4, 4)
    let si_tasks: usize = mem.stack(2048, 4)
    let si_top_int: usize = mem.stack(1024, 4)
    let si_ctx: usize = mem.stack(layout.SUB_INFO_CTX_SIZE, 8)
    let c_ctx: usize = mem.stack(layout.MBVH8_COUNT_CTX_SIZE, 8)
    let w_ctx: usize = mem.stack(layout.MBVH8_COLLAPSE_CTX_SIZE, 8)
    let f0: usize = bvh + layout.PBRT_BVH_NODES
    let f1: usize = bvh + layout.PBRT_BVH_N_NODES
    let f2: usize = bvh + layout.PBRT_BVH_PRIMS
    let bin_nodes: usize = mem.load_usize(f0)
    let nc: i32 = mem.load_i32(f1)
    let prims: usize = mem.load_usize(f2)
    let meshes: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let shapes_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let curves_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
    let has_tex: i32 = (textures != 0) as i32
    let skip0: bool = bin_nodes == 0
    if skip0 || (nc <= 0) {
        return
    }
    let sub_info: usize = ffi.lml_alloc_zero_with_hugepage_hint(nc as i64 << 2)
    if sub_info == 0 {
        return
    }
    let n_threads: i32 = ffi.lml_parallel_num_threads()
    let big_nc: bool = nc >= 16384
    let use_par: bool = big_nc && (n_threads > 1)
    if use_par {
        mem.store_i32(si_tasks + layout.SUB_INFO_TASK_START, 0)
        mem.store_i32(si_tasks + layout.SUB_INFO_TASK_END, nc)
        var n_st: i32 = 1
        var n_ti: i32 = 0
        while n_st < 256 {
            var sk: i32 = 0
            var bsk: i32 = -1
            var bsz: i32 = 512
            while !(sk >= n_st) {
                let stp: usize = si_tasks + sk as i64 as usize * layout.SUB_INFO_TASK_SIZE
                let ss: i32 = mem.load_i32(stp + layout.SUB_INFO_TASK_START)
                let se: i32 = mem.load_i32(stp + layout.SUB_INFO_TASK_END)
                let sz: i32 = se - ss
                let snp_p: usize = bin_nodes + ss as i64 as usize * layout.LINEAR_BVH_NODE_SIZE + layout.LINEAR_BVH_NODE_COUNT
                let snp16: i16 = mem.load_i16(snp_p)
                let s_int: bool = snp16 == 0
                let s_ok: bool = s_int && (sz > bsz)
                let bsk_u: i32 = if s_ok { sk } else { bsk }
                let bsz_u: i32 = if s_ok { sz } else { bsz }
                let bsk_n: i32 = bsk_u
                let bsz_n: i32 = bsz_u
                let sk1: i32 = sk + 1
                sk = sk1
                bsk = bsk_n
                bsz = bsz_n
            }
            if !(bsk >= 0) {
                break
            }
            let btp: usize = si_tasks + bsk as i64 as usize * layout.SUB_INFO_TASK_SIZE
            let bs_p: usize = btp + layout.SUB_INFO_TASK_START
            let be_p: usize = btp + layout.SUB_INFO_TASK_END
            let bs_v: i32 = mem.load_i32(bs_p)
            let be_v: i32 = mem.load_i32(be_p)
            let bsec_p: usize = bin_nodes + bs_v as i64 as usize * layout.LINEAR_BVH_NODE_SIZE + layout.LINEAR_BVH_NODE_OFFSET
            let bsec: i32 = mem.load_i32(bsec_p)
            let bleft: i32 = bs_v + 1
            mem.store_i32(si_top_int + n_ti as i64 as usize * 4, bs_v)
            let n_ti1: i32 = n_ti + 1
            mem.store_i32(bs_p, bleft)
            mem.store_i32(be_p, bsec)
            let atp: usize = si_tasks + n_st as i64 as usize * layout.SUB_INFO_TASK_SIZE
            mem.store_i32(atp + layout.SUB_INFO_TASK_START, bsec)
            mem.store_i32(atp + layout.SUB_INFO_TASK_END, be_v)
            let n_st1: i32 = n_st + 1
            n_st = n_st1
            n_ti = n_ti1
        }
        mem.store_usize(si_ctx + layout.SUB_INFO_CTX_NODES, bin_nodes)
        mem.store_usize(si_ctx + layout.SUB_INFO_CTX_SUB_INFO, sub_info)
        mem.store_usize(si_ctx + layout.SUB_INFO_CTX_PRIMS, prims)
        mem.store_usize(si_ctx + layout.SUB_INFO_CTX_MESHES, meshes)
        mem.store_usize(si_ctx + layout.SUB_INFO_CTX_TASKS, si_tasks)
        mem.store_i32(si_ctx + layout.SUB_INFO_CTX_HAS_TEXTURES, has_tex)
        mem.store_usize(si_ctx + layout.SUB_INFO_CTX_SHAPES, shapes_2)
        ffi.lml_parallel_for(0, n_st as i64, 1, mem.function(sub_info_worker), si_ctx)
        let ti_init: i32 = n_ti - 1
        var tii: i32 = ti_init
        while !(tii < 0) {
            let tidx: i32 = mem.load_i32(si_top_int + tii as i64 as usize * 4)
            let tidx64: i64 = tidx as i64
            let tsec_p: usize = (bin_nodes + tidx64 as usize * layout.LINEAR_BVH_NODE_SIZE) + layout.LINEAR_BVH_NODE_OFFSET
            let tsec: i32 = mem.load_i32(tsec_p)
            let tlv: i32 = mem.load_i32(sub_info + (tidx + 1) as i64 as usize * 4)
            let trv: i32 = mem.load_i32(sub_info + tsec as i64 as usize * 4)
            let tinfo: i32 = combine_sub_info(tidx, tsec, bin_nodes, tlv, trv)
            mem.store_i32(sub_info + tidx64 as usize * 4, tinfo)
            let tii_prev: i32 = tii - 1
            tii = tii_prev
        }
    } else {
        sub_info_range(0, nc, bin_nodes, sub_info, prims, meshes, shapes_2, has_tex)
    }
    var visit_ser_count: bool = false
    var did_par: bool = false
    var par_scr: usize = 0
    var n_mbvh: i32 = 0
    var n_tri8: i32 = 0
    var n_tri8t: i32 = 0
    var n_hc_raw: i32 = 0
    var n_alpha: i32 = 0
    var n_alphat: i32 = 0
    var n_blp_raw: i32 = 0
    var n_ft_fin: i32 = 0
    var n_top_m_fin: i32 = 0
    if use_par {
        let scr: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.MBVH8_PAR_SCRATCH_SIZE as i64)
        if scr == 0 {
            visit_ser_count = true
        } else {
            let top_c_bin: usize = scr + layout.MBVH8_PAR_SCRATCH_TOP_CHILDREN
            let top_n_c: usize = scr + layout.MBVH8_PAR_SCRATCH_N_CHILDREN
            let top_child_top: usize = scr + layout.MBVH8_PAR_SCRATCH_TOP_INDICES
            let ftasks: usize = scr + layout.MBVH8_PAR_SCRATCH_TASKS
            let cnt_m: usize = scr + layout.MBVH8_PAR_SCRATCH_NODE_COUNTS
            let cnt_t8: usize = scr + layout.MBVH8_PAR_SCRATCH_TRI_COUNTS
            let cnt_t8t: usize = scr + layout.MBVH8_PAR_SCRATCH_TRI_PRIM_COUNTS
            let cnt_hc: usize = scr + layout.MBVH8_PAR_SCRATCH_CURVE_COUNTS
            let cnt_a: usize = scr + layout.MBVH8_PAR_SCRATCH_ALPHA_COUNTS
            let cnt_at: usize = scr + layout.MBVH8_PAR_SCRATCH_ALPHA_PRIM_COUNTS
            let base_m: usize = scr + layout.MBVH8_PAR_SCRATCH_NODE_BASE
            let base_t8: usize = scr + layout.MBVH8_PAR_SCRATCH_TRI_BASE
            let base_t8t: usize = scr + layout.MBVH8_PAR_SCRATCH_TRI_PRIM_BASE
            let base_hc: usize = scr + layout.MBVH8_PAR_SCRATCH_CURVE_BASE
            let base_a: usize = scr + layout.MBVH8_PAR_SCRATCH_ALPHA_BASE
            let base_at: usize = scr + layout.MBVH8_PAR_SCRATCH_ALPHA_PRIM_BASE
            let cnt_blp: usize = scr + layout.MBVH8_PAR_SCRATCH_PATCH_COUNTS
            let base_blp: usize = scr + layout.MBVH8_PAR_SCRATCH_PATCH_BASE
            let mtm_raw: i32 = nc >> 12
            let mtm_c0: i32 = if mtm_raw < 32 { 32 } else { mtm_raw }
            let max_top_m: i32 = if mtm_c0 > 256 { 256 } else { mtm_c0 }
            let nc0_m: i32 = mbvh8_select_children(0, bin_nodes, sub_info, top_c_bin)
            mem.store_i32(top_n_c, nc0_m)
            var ic0: i64 = 0
            var n_top_m: i32 = 0
            loop {
                mem.store_i32(top_child_top + ic0 as usize * 4, -1)
                let ic0_1: i64 = ic0 + 1
                if ic0_1 < 8 {
                    ic0 = ic0_1
                    continue
                }
                n_top_m = 1
                break
            }
            while n_top_m < max_top_m {
                var pt: i32 = 0
                var bt_m: i32 = -1
                var bs_m: i32 = -1
                var bp_m: i32 = 256
                while !(pt >= n_top_m) {
                    let pt64: i64 = pt as i64
                    let ptnc: i32 = mem.load_i32(top_n_c + pt64 as usize * 4)
                    var ps: i32 = 0
                    var bt_i: i32 = bt_m
                    var bs_i: i32 = bs_m
                    var bp_i: i32 = bp_m
                    var bt_m_o: i32 = 0
                    var bs_m_o: i32 = 0
                    var bp_m_o: i32 = 0
                    loop {
                        if ps >= ptnc {
                            bt_m_o = bt_i
                            bs_m_o = bs_i
                            bp_m_o = bp_i
                            break
                        }
                        let ps64: i64 = ps as i64
                        let ct_v: i32 = mem.load_i32(top_child_top + pt64 as usize * 32 + ps64 as usize * 4)
                        var bt_i_n: i32 = 0
                        var bs_i_n: i32 = 0
                        var bp_i_n: i32 = 0
                        if ct_v == -1 {
                            let cb_v: i32 = mem.load_i32(top_c_bin + pt64 as usize * 32 + ps64 as usize * 4)
                            let cb64: i64 = cb_v as i64
                            let cnp16_p: usize = bin_nodes + cb64 as usize * layout.LINEAR_BVH_NODE_SIZE + layout.LINEAR_BVH_NODE_COUNT
                            let cnp16: i16 = mem.load_i16(cnp16_p)
                            let cis_int: bool = cnp16 == 0
                            let csi_v: i32 = mem.load_i32(sub_info + cb64 as usize * 4)
                            let cat_v: i32 = csi_v & 1073741824
                            let cbc_v: i32 = csi_v & 134217728
                            let cpc_v: i32 = csi_v & 134217727
                            let ctri: bool = cat_v != 0
                            let c_is_t8: bool = ctri && (cpc_v <= 8)
                            let cand0: bool = cis_int && !(c_is_t8 || (cbc_v != 0))
                            let cand: bool = cand0 && (cpc_v > bp_i)
                            let bt_u: i32 = if cand { pt } else { bt_i }
                            let bs_u: i32 = if cand { ps } else { bs_i }
                            let bp_u: i32 = if cand { cpc_v } else { bp_i }
                            bt_i_n = bt_u
                            bs_i_n = bs_u
                            bp_i_n = bp_u
                        } else {
                            bt_i_n = bt_i
                            bs_i_n = bs_i
                            bp_i_n = bp_i
                        }
                        let ps1: i32 = ps + 1
                        ps = ps1
                        bt_i = bt_i_n
                        bs_i = bs_i_n
                        bp_i = bp_i_n
                    }
                    let pt1: i32 = pt + 1
                    pt = pt1
                    bt_m = bt_m_o
                    bs_m = bs_m_o
                    bp_m = bp_m_o
                }
                if !(bt_m >= 0) {
                    break
                }
                let btm64: i64 = bt_m as i64
                let bsm64: i64 = bs_m as i64
                let exp_cb: i32 = mem.load_i32(top_c_bin + btm64 as usize * 32 + bsm64 as usize * 4)
                let ntm64: i64 = n_top_m as i64
                let new_nc: i32 = mbvh8_select_children(exp_cb, bin_nodes, sub_info, top_c_bin + ntm64 as usize * 32)
                mem.store_i32(top_n_c + ntm64 as usize * 4, new_nc)
                mem.store_i32(top_child_top + btm64 as usize * 32 + bsm64 as usize * 4, n_top_m)
                let n_top_m1: i32 = n_top_m + 1
                var icn: i64 = 0
                loop {
                    mem.store_i32(top_child_top + ntm64 as usize * 32 + icn as usize * 4, -1)
                    let icn1: i64 = icn + 1
                    if icn1 < 8 {
                        icn = icn1
                        continue
                    }
                    n_top_m = n_top_m1
                    break
                }
            }
            var ct_i: i32 = 0
            var n_ft: i32 = 0
            while !(ct_i >= n_top_m) {
                let cti64: i64 = ct_i as i64
                let ctnc: i32 = mem.load_i32(top_n_c + cti64 as usize * 4)
                var cs_i: i32 = 0
                var nft_i: i32 = n_ft
                var n_ft_o: i32 = 0
                loop {
                    if cs_i >= ctnc {
                        n_ft_o = nft_i
                        break
                    }
                    let csi64: i64 = cs_i as i64
                    let c_ctp: usize = top_child_top + cti64 as usize * 32 + csi64 as usize * 4
                    let c_ctv: i32 = mem.load_i32(c_ctp)
                    var nft_n: i32 = 0
                    if c_ctv == -1 {
                        let c_cbv: i32 = mem.load_i32(top_c_bin + cti64 as usize * 32 + csi64 as usize * 4)
                        let ft_e: usize = ftasks + nft_i as i64 as usize * layout.MBVH8_FRONTIER_SIZE
                        mem.store_i32(ft_e + layout.MBVH8_FRONTIER_COUNT, ct_i)
                        mem.store_i32(ft_e + layout.MBVH8_FRONTIER_SLOTS, cs_i)
                        mem.store_i32(ft_e + layout.MBVH8_FRONTIER_CHILDREN, c_cbv)
                        mem.store_i32(c_ctp, -2 - nft_i)
                        let nft1: i32 = nft_i + 1
                        nft_n = nft1
                    } else {
                        nft_n = nft_i
                    }
                    let cs_i1: i32 = cs_i + 1
                    cs_i = cs_i1
                    nft_i = nft_n
                }
                let ct_i1: i32 = ct_i + 1
                ct_i = ct_i1
                n_ft = n_ft_o
            }
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_BIN_NODES, bin_nodes)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_SUB_INFO, sub_info)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_FTASKS, ftasks)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_CNT_M, cnt_m)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_CNT_T8, cnt_t8)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_CNT_T8T, cnt_t8t)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_CNT_HC, cnt_hc)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_CNT_A, cnt_a)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_CNT_AT, cnt_at)
            mem.store_usize(c_ctx + layout.MBVH8_COUNT_CTX_CNT_BLP, cnt_blp)
            ffi.lml_parallel_for(0, n_ft as i64, 1, mem.function(mbvh8_count_task_worker), c_ctx)
            var pf: i32 = 0
            var off_m: i32 = n_top_m
            var off_t8: i32 = 0
            var off_t8t: i32 = 0
            var off_hc: i32 = 0
            var off_a: i32 = 0
            var off_at: i32 = 0
            var off_blp: i32 = 0
            loop {
                if pf >= n_ft {
                    did_par = true
                    par_scr = scr
                    n_mbvh = off_m
                    n_tri8 = off_t8
                    n_tri8t = off_t8t
                    n_hc_raw = off_hc
                    n_alpha = off_a
                    n_alphat = off_at
                    n_blp_raw = off_blp
                    n_ft_fin = n_ft
                    n_top_m_fin = n_top_m
                    break
                }
                let pf64: i64 = pf as i64
                mem.store_i32(base_m + pf64 as usize * 4, off_m)
                mem.store_i32(base_t8 + pf64 as usize * 4, off_t8)
                mem.store_i32(base_t8t + pf64 as usize * 4, off_t8t)
                mem.store_i32(base_hc + pf64 as usize * 4, off_hc)
                mem.store_i32(base_a + pf64 as usize * 4, off_a)
                mem.store_i32(base_at + pf64 as usize * 4, off_at)
                mem.store_i32(base_blp + pf64 as usize * 4, off_blp)
                let cmv: i32 = mem.load_i32(cnt_m + pf64 as usize * 4)
                let ctv: i32 = mem.load_i32(cnt_t8 + pf64 as usize * 4)
                let cttv: i32 = mem.load_i32(cnt_t8t + pf64 as usize * 4)
                let chv: i32 = mem.load_i32(cnt_hc + pf64 as usize * 4)
                let cav: i32 = mem.load_i32(cnt_a + pf64 as usize * 4)
                let catv: i32 = mem.load_i32(cnt_at + pf64 as usize * 4)
                let cblpv: i32 = mem.load_i32(cnt_blp + pf64 as usize * 4)
                let off_m1: i32 = off_m + cmv
                let off_t8_1: i32 = off_t8 + ctv
                let off_t8t_1: i32 = off_t8t + cttv
                let off_hc1: i32 = off_hc + chv
                let off_a1: i32 = off_a + cav
                let off_at1: i32 = off_at + catv
                let off_blp1: i32 = off_blp + cblpv
                let pf1: i32 = pf + 1
                pf = pf1
                off_m = off_m1
                off_t8 = off_t8_1
                off_t8t = off_t8t_1
                off_hc = off_hc1
                off_a = off_a1
                off_at = off_at1
                off_blp = off_blp1
            }
        }
    } else {
        visit_ser_count = true
    }
    if visit_ser_count {
        mem.store_i32(mbvh_cnt, 0)
        mem.store_i32(tri8_cnt, 0)
        mem.store_i32(tri8_tri_cnt, 0)
        mem.store_i32(hc_cnt, 0)
        mem.store_i32(alpha_cnt, 0)
        mem.store_i32(alpha_tri_cnt, 0)
        mem.store_i32(blp_cnt, 0)
        mbvh8_count_rec(0, bin_nodes, sub_info, mbvh_cnt, tri8_cnt, tri8_tri_cnt, hc_cnt, alpha_cnt, alpha_tri_cnt, blp_cnt)
        let n_mbvh_s: i32 = mem.load_i32(mbvh_cnt)
        let n_tri8_s: i32 = mem.load_i32(tri8_cnt)
        let n_tri8t_s: i32 = mem.load_i32(tri8_tri_cnt)
        let n_hc_s: i32 = mem.load_i32(hc_cnt)
        let n_a_s: i32 = mem.load_i32(alpha_cnt)
        let n_at_s: i32 = mem.load_i32(alpha_tri_cnt)
        let n_blp_s: i32 = mem.load_i32(blp_cnt)
        did_par = false
        par_scr = 0
        n_mbvh = n_mbvh_s
        n_tri8 = n_tri8_s
        n_tri8t = n_tri8t_s
        n_hc_raw = n_hc_s
        n_alpha = n_a_s
        n_alphat = n_at_s
        n_blp_raw = n_blp_s
        n_ft_fin = 0
        n_top_m_fin = 0
    }
    let pack: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.MBVH8_PACK_SIZE as i64)
    if pack != 0 {
        let fin_mbvh: usize = alloc_aligned64(n_mbvh as i64 * layout.MBVH8_NODE_SIZE as i64, raw_m_fin)
        if fin_mbvh != 0 {
            var visit_chk_fin_alpha: bool = false
            var visit_fail_fin_tb: bool = false
            var visit_fail_fin_tv: bool = false
            var tb_free: usize = 0
            var fin_tri_verts: usize = 0
            var fin_tri_base: usize = 0
            var fin_tri_prims: usize = 0
            if n_tri8 > 0 {
                let nt8_64: i64 = n_tri8 as i64
                let fin_tv_a: usize = alloc_aligned64(nt8_64 * layout.TRI8_VERTS_SIZE as i64, raw_t_fin)
                if fin_tv_a != 0 {
                    let fin_tb_a: usize = ffi.lml_alloc_zero_with_hugepage_hint(nt8_64 << 2)
                    if fin_tb_a == 0 {
                        visit_fail_fin_tv = true
                    } else {
                        let fin_tp_a: usize = ffi.lml_alloc_zero_with_hugepage_hint(n_tri8t as i64 << 3)
                        if fin_tp_a == 0 {
                            tb_free = fin_tb_a
                            visit_fail_fin_tb = true
                        } else {
                            fin_tri_verts = fin_tv_a
                            fin_tri_base = fin_tb_a
                            fin_tri_prims = fin_tp_a
                            visit_chk_fin_alpha = true
                        }
                    }
                }
            } else {
                mem.store_usize(raw_t_fin, 0)
                fin_tri_verts = 0
                fin_tri_base = 0
                fin_tri_prims = 0
                visit_chk_fin_alpha = true
            }
            if visit_chk_fin_alpha {
                var visit_chk_fin_hc: bool = false
                var visit_fail_fin_av: bool = false
                var fin_alpha_verts: usize = 0
                var fin_alpha_base: usize = 0
                var fin_alpha_lanes: usize = 0
                if n_alpha > 0 {
                    let na64: i64 = n_alpha as i64
                    let fin_av_a: usize = alloc_aligned64(na64 * layout.TRI8_VERTS_SIZE as i64, raw_a_fin)
                    if fin_av_a != 0 {
                        let fin_ab_a: usize = ffi.lml_alloc_zero_with_hugepage_hint(na64 << 2)
                        if fin_ab_a == 0 {
                            visit_fail_fin_av = true
                        } else {
                            let fin_al_a: usize = ffi.lml_alloc_zero_with_hugepage_hint(n_alphat as i64 * layout.ALPHA_LANE_SIZE as i64)
                            if fin_al_a == 0 {
                                ffi.lml_free(fin_ab_a)
                                visit_fail_fin_av = true
                            } else {
                                fin_alpha_verts = fin_av_a
                                fin_alpha_base = fin_ab_a
                                fin_alpha_lanes = fin_al_a
                                visit_chk_fin_hc = true
                            }
                        }
                    }
                } else {
                    mem.store_usize(raw_a_fin, 0)
                    fin_alpha_verts = 0
                    fin_alpha_base = 0
                    fin_alpha_lanes = 0
                    visit_chk_fin_hc = true
                }
                if visit_chk_fin_hc {
                    let has_hc0: bool = n_hc_raw > 0
                    var fin_hc: usize = 0
                    var n_hc_fin: i32 = 0
                    if has_hc0 && (curves_2 != 0) {
                        let fin_hc_a: usize = alloc_aligned64(n_hc_raw as i64 * layout.HOT_CURVE_SIZE as i64, raw_h_fin)
                        let n_hc_a: i32 = if fin_hc_a != 0 { n_hc_raw } else { 0 }
                        fin_hc = fin_hc_a
                        n_hc_fin = n_hc_a
                    } else {
                        mem.store_usize(raw_h_fin, 0)
                        fin_hc = 0
                        n_hc_fin = 0
                    }
                    var visit_dispatch_collapse: bool = false
                    let has_blp0: bool = n_blp_raw > 0
                    var fin_blp: usize = 0
                    var n_blp_fin: i32 = 0
                    if has_blp0 && (shapes_2 != 0) {
                        let fin_blp_a: usize = alloc_aligned64(n_blp_raw as i64 * layout.HOT_BLP_SIZE as i64, raw_b_fin)
                        if fin_blp_a == 0 {
                            let rhf_e: usize = mem.load_usize(raw_h_fin)
                            ffi.lml_free(rhf_e)
                            ffi.lml_free(fin_alpha_lanes)
                            ffi.lml_free(fin_alpha_base)
                            visit_fail_fin_av = true
                        } else {
                            fin_blp = fin_blp_a
                            n_blp_fin = n_blp_raw
                            visit_dispatch_collapse = true
                        }
                    } else {
                        mem.store_usize(raw_b_fin, 0)
                        fin_blp = 0
                        n_blp_fin = 0
                        visit_dispatch_collapse = true
                    }
                    if visit_dispatch_collapse {
                        if did_par {
                            let p_tcb: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TOP_CHILDREN
                            let p_tnc: usize = par_scr + layout.MBVH8_PAR_SCRATCH_N_CHILDREN
                            let p_tct: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TOP_INDICES
                            let p_ft: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TASKS
                            let p_cm: usize = par_scr + layout.MBVH8_PAR_SCRATCH_NODE_COUNTS
                            let p_ct8: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TRI_COUNTS
                            let p_chc: usize = par_scr + layout.MBVH8_PAR_SCRATCH_CURVE_COUNTS
                            let p_ca: usize = par_scr + layout.MBVH8_PAR_SCRATCH_ALPHA_COUNTS
                            let p_bm: usize = par_scr + layout.MBVH8_PAR_SCRATCH_NODE_BASE
                            let p_bt8: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TRI_BASE
                            let p_bt8t: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TRI_PRIM_BASE
                            let p_bhc: usize = par_scr + layout.MBVH8_PAR_SCRATCH_CURVE_BASE
                            let p_ba: usize = par_scr + layout.MBVH8_PAR_SCRATCH_ALPHA_BASE
                            let p_bat: usize = par_scr + layout.MBVH8_PAR_SCRATCH_ALPHA_PRIM_BASE
                            let p_ri: usize = par_scr + layout.MBVH8_PAR_SCRATCH_RESULT_INDICES
                            let p_rm: usize = par_scr + layout.MBVH8_PAR_SCRATCH_RESULT_META
                            let p_fo: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TASK_ORDER
                            let p_fw: usize = par_scr + layout.MBVH8_PAR_SCRATCH_TASK_WEIGHTS
                            let p_cblp: usize = par_scr + layout.MBVH8_PAR_SCRATCH_PATCH_COUNTS
                            let p_bblp: usize = par_scr + layout.MBVH8_PAR_SCRATCH_PATCH_BASE
                            var fto_i: i32 = 0
                            while !(fto_i >= n_ft_fin) {
                                let fto_i64: i64 = fto_i as i64
                                mem.store_i32(p_fo + fto_i64 as usize * 4, fto_i)
                                let fto_cmv: i32 = mem.load_i32(p_cm + fto_i64 as usize * 4)
                                let fto_ctv: i32 = mem.load_i32(p_ct8 + fto_i64 as usize * 4)
                                let fto_chv: i32 = mem.load_i32(p_chc + fto_i64 as usize * 4)
                                let fto_cav: i32 = mem.load_i32(p_ca + fto_i64 as usize * 4)
                                let fto_cbv: i32 = mem.load_i32(p_cblp + fto_i64 as usize * 4)
                                let fto_w: i32 = (((fto_cmv + fto_ctv) + fto_chv) + fto_cav) + fto_cbv
                                mem.store_i32(p_fw + fto_i64 as usize * 4, fto_w)
                                let fto_i1: i32 = fto_i + 1
                                fto_i = fto_i1
                            }
                            let fto_gap0: i32 = n_ft_fin >> 1
                            var fto_gap: i32 = fto_gap0
                            while fto_gap > 0 {
                                var fto_si: i32 = fto_gap
                                while !(fto_si >= n_ft_fin) {
                                    let fto_kid: i32 = mem.load_i32(p_fo + fto_si as i64 as usize * 4)
                                    let fto_kw: i32 = mem.load_i32(p_fw + fto_kid as i64 as usize * 4)
                                    var fto_j: i32 = fto_si
                                    while fto_j >= fto_gap {
                                        let fto_prev: i32 = fto_j - fto_gap
                                        let fto_pid: i32 = mem.load_i32(p_fo + fto_prev as i64 as usize * 4)
                                        let fto_pw: i32 = mem.load_i32(p_fw + fto_pid as i64 as usize * 4)
                                        if !(fto_pw < fto_kw) {
                                            break
                                        }
                                        mem.store_i32(p_fo + fto_j as i64 as usize * 4, fto_pid)
                                        fto_j = fto_prev
                                    }
                                    mem.store_i32(p_fo + fto_j as i64 as usize * 4, fto_kid)
                                    let fto_si1: i32 = fto_si + 1
                                    fto_si = fto_si1
                                }
                                let fto_is2: bool = fto_gap == 2
                                let fto_gap_n: i32 = if fto_is2 { 1 } else { (fto_gap * 5) / 11 }
                                fto_gap = fto_gap_n
                            }
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BIN_NODES, bin_nodes)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_SUB_INFO, sub_info)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_PRIMS, prims)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_MESHES, meshes)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_CURVES, curves_2)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_MBVH, fin_mbvh)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_TRI_VERTS, fin_tri_verts)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_TRI_BASE, fin_tri_base)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_TRI_PRIMS, fin_tri_prims)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_HC, fin_hc)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FTASKS, p_ft)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BASE_M, p_bm)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BASE_T8, p_bt8)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BASE_T8T, p_bt8t)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BASE_HC, p_bhc)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_RES_IDX, p_ri)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_RES_META, p_rm)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_ALPHA_VERTS, fin_alpha_verts)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_ALPHA_BASE, fin_alpha_base)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_ALPHA_LANES, fin_alpha_lanes)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BASE_A, p_ba)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BASE_AT, p_bat)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FT_ORDER, p_fo)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_SHAPES, shapes_2)
                            mem.store_i32(w_ctx + layout.MBVH8_COLLAPSE_CTX_HAS_TEX, has_tex)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_FIN_BLP, fin_blp)
                            mem.store_usize(w_ctx + layout.MBVH8_COLLAPSE_CTX_BASE_BLP, p_bblp)
                            ffi.lml_parallel_for(0, n_ft_fin as i64, 1, mem.function(mbvh8_collapse_task_worker), w_ctx)
                            var et: i32 = 0
                            while !(et >= n_top_m_fin) {
                                let et64: i64 = et as i64
                                let etnc: i32 = mem.load_i32(p_tnc + et64 as usize * 4)
                                let et_mnode: usize = fin_mbvh + et64 as usize * layout.MBVH8_NODE_SIZE
                                var es: i32 = 0
                                var tvnX: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
                                var tvxX: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
                                var tvnY: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
                                var tvxY: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
                                var tvnZ: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
                                var tvxZ: rec.F64x8 = rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 }
                                while !(es >= etnc) {
                                    let es64: i64 = es as i64
                                    let ecb: i32 = mem.load_i32(p_tcb + et64 as usize * 32 + es64 as usize * 4)
                                    let ebox: rec.Bounds3f = codec.read_bounds3f(bin_nodes + ecb as i64 as usize * layout.LINEAR_BVH_NODE_SIZE)
                                    let ebmn: rec.Vec3f = ebox.lo
                                    let ebmx: rec.Vec3f = ebox.hi
                                    let tvnX1: rec.F64x8 = vec.replace_f64x8(tvnX, ebmn.x, es as i32)
                                    let tvxX1: rec.F64x8 = vec.replace_f64x8(tvxX, ebmx.x, es as i32)
                                    let tvnY1: rec.F64x8 = vec.replace_f64x8(tvnY, ebmn.y, es as i32)
                                    let tvxY1: rec.F64x8 = vec.replace_f64x8(tvxY, ebmx.y, es as i32)
                                    let tvnZ1: rec.F64x8 = vec.replace_f64x8(tvnZ, ebmn.z, es as i32)
                                    let tvxZ1: rec.F64x8 = vec.replace_f64x8(tvxZ, ebmx.z, es as i32)
                                    let ect: i32 = mem.load_i32(p_tct + et64 as usize * 32 + es64 as usize * 4)
                                    var sc_idx: i32 = 0
                                    var sc_meta: i32 = 0
                                    if ect >= 0 {
                                        sc_idx = ect
                                        sc_meta = 1
                                    } else {
                                        let f_idx64: i64 = (-2 - ect) as i64
                                        let f_ri: i32 = mem.load_i32(p_ri + f_idx64 as usize * 4)
                                        let f_rm: i32 = mem.load_i32(p_rm + f_idx64 as usize * 4)
                                        sc_idx = f_ri
                                        sc_meta = f_rm
                                    }
                                    mem.store_i32(et_mnode + layout.MBVH8_NODE_CHILD_IDX + es64 as usize * 4, sc_idx)
                                    mem.store_i16(et_mnode + layout.MBVH8_NODE_CHILD_META + es64 as usize * 2, sc_meta as i16)
                                    let es1: i32 = es + 1
                                    es = es1
                                    tvnX = tvnX1
                                    tvxX = tvxX1
                                    tvnY = tvnY1
                                    tvxY = tvxY1
                                    tvnZ = tvnZ1
                                    tvxZ = tvxZ1
                                }
                                mbvh8_quantize_store(et_mnode, etnc, tvnX, tvxX, tvnY, tvxY, tvnZ, tvxZ)
                                let et1: i32 = et + 1
                                et = et1
                            }
                        } else {
                            mem.store_i32(mbvh_cnt, 0)
                            mem.store_i32(tri8_cnt, 0)
                            mem.store_i32(tri8_tri_cnt, 0)
                            mem.store_i32(hc_cnt, 0)
                            mem.store_i32(alpha_cnt, 0)
                            mem.store_i32(alpha_tri_cnt, 0)
                            mem.store_i32(blp_cnt, 0)
                            mbvh8_collapse_rec(0, bin_nodes, sub_info, prims, meshes, curves_2, shapes_2, has_tex, fin_mbvh, mbvh_cnt, fin_tri_verts, fin_tri_base, fin_tri_prims, tri8_cnt, tri8_tri_cnt, fin_alpha_verts, fin_alpha_base, fin_alpha_lanes, alpha_cnt, alpha_tri_cnt, fin_hc, hc_cnt, fin_blp, blp_cnt)
                        }
                        ffi.lml_free(par_scr)
                        let root_si: i32 = mem.load_i32(sub_info)
                        ffi.lml_free(sub_info)
                        let r_at: i32 = root_si & 1073741824
                        let r_ac: i32 = root_si & - 2147483648
                        let r_ab: i32 = root_si & 268435456
                        let r_all_tri: bool = r_at != 0
                        let r_all_cv0: bool = r_ac != 0
                        let r_all_cv: bool = r_all_cv0 && (fin_hc != 0)
                        let r_all_blp0: bool = r_ab != 0
                        let r_all_blp: bool = r_all_blp0 && (fin_blp != 0)
                        let no_gen_leaves: bool = (r_all_tri || r_all_cv) || r_all_blp
                        if no_gen_leaves {
                            ffi.lml_free(prims)
                            mem.store_usize(f2, 0)
                        }
                        let rmf: usize = mem.load_usize(raw_m_fin)
                        let rtf: usize = mem.load_usize(raw_t_fin)
                        let rhf: usize = mem.load_usize(raw_h_fin)
                        let raf: usize = mem.load_usize(raw_a_fin)
                        let rbf: usize = mem.load_usize(raw_b_fin)
                        mem.store_usize(pack + layout.MBVH8_PACK_RAW_MBVH, rmf)
                        mem.store_usize(pack + layout.MBVH8_PACK_MBVH_NODES, fin_mbvh)
                        mem.store_i32(pack + layout.MBVH8_PACK_N_MBVH, n_mbvh)
                        mem.store_i32(pack + layout.MBVH8_PACK_N_TRI8, n_tri8)
                        mem.store_usize(pack + layout.MBVH8_PACK_RAW_TRI8, rtf)
                        mem.store_usize(pack + layout.MBVH8_PACK_TRI8_VERTS, fin_tri_verts)
                        mem.store_usize(pack + layout.MBVH8_PACK_TRI8_META_BASE, fin_tri_base)
                        mem.store_usize(pack + layout.MBVH8_PACK_TRI8_PRIMS, fin_tri_prims)
                        mem.store_usize(pack + layout.MBVH8_PACK_INSTANCES, instances)
                        mem.store_i32(pack + layout.MBVH8_PACK_N_INSTANCES, n_instances)
                        mem.store_usize(pack + layout.MBVH8_PACK_TEXTURES, textures)
                        mem.store_usize(pack + layout.MBVH8_PACK_RAW_HOT_CURVES, rhf)
                        mem.store_usize(pack + layout.MBVH8_PACK_HOT_CURVES, fin_hc)
                        mem.store_i32(pack + layout.MBVH8_PACK_N_HOT_CURVES, n_hc_fin)
                        mem.store_usize(pack + layout.MBVH8_PACK_RAW_ALPHA_VERTS, raf)
                        mem.store_usize(pack + layout.MBVH8_PACK_ALPHA_VERTS, fin_alpha_verts)
                        mem.store_usize(pack + layout.MBVH8_PACK_ALPHA_META_BASE, fin_alpha_base)
                        mem.store_usize(pack + layout.MBVH8_PACK_ALPHA_LANES, fin_alpha_lanes)
                        mem.store_i32(pack + layout.MBVH8_PACK_N_ALPHA_BLKS, n_alpha)
                        mem.store_usize(pack + layout.MBVH8_PACK_RAW_HOT_BLPS, rbf)
                        mem.store_usize(pack + layout.MBVH8_PACK_HOT_BLPS, fin_blp)
                        mem.store_i32(pack + layout.MBVH8_PACK_N_HOT_BLPS, n_blp_fin)
                        let cap_has_gen: bool = !no_gen_leaves
                        let cap_nm: i32 = mem.load_i32(bvh + layout.PBRT_BVH_N_MESHES)
                        let cap_nc: i32 = mem.load_i32(bvh + layout.PBRT_BVH_N_CURVES)
                        let cap_t0: bool = n_tri8 > 0
                        let cap_t1: bool = n_alpha > 0
                        let cap_t2: bool = cap_has_gen && (cap_nm > 0)
                        let cap_has_tris: bool = (cap_t0 || cap_t1) || cap_t2
                        let cap_c0: bool = n_hc_fin > 0
                        let cap_has_curves: bool = cap_c0 || (cap_has_gen && (cap_nc > 0))
                        let cap_r_mv: rec.I16x8 = codec.read_i16x8(fin_mbvh + layout.MBVH8_NODE_CHILD_META)
                        let cap_r_iv: rec.Flagx8 = vec.eq_i16x8_to_flagx8(cap_r_mv, rec.I16x8 { lane0: 1, lane1: 1, lane2: 1, lane3: 1, lane4: 1, lane5: 1, lane6: 1, lane7: 1 })
                        let cap_r_noint: bool = vec.pack_flagx8(cap_r_iv) == 0
                        let cap_leaf_root: bool = (n_mbvh == 1) && cap_r_noint
                        let cap_b0: i32 = cap_has_tris as i32
                        let cap_b1: i32 = if cap_has_curves { 2 } else { 0 }
                        let cap_b2: i32 = if cap_leaf_root { 4 } else { 0 }
                        let cap_012: i32 = (cap_b0 | cap_b1) | cap_b2
                        let cap_b3: i32 = if (n_tri8t + n_alphat) as u32 as i64 == n_mesh_tris { 8 } else { 0 }
                        mem.store_i32(pack + layout.MBVH8_PACK_CAP_FLAGS, cap_012 | cap_b3)
                        ffi.lml_free(bin_nodes)
                        let neg_nm: i32 = 0 - n_mbvh
                        mem.store_usize(f0, pack)
                        mem.store_i32(f1, neg_nm)
                        return
                    }
                }
                if visit_fail_fin_av {
                    let raf_e: usize = mem.load_usize(raw_a_fin)
                    ffi.lml_free(raf_e)
                }
                ffi.lml_free(fin_tri_prims)
                tb_free = fin_tri_base
                visit_fail_fin_tb = true
            }
            if visit_fail_fin_tb {
                ffi.lml_free(tb_free)
                visit_fail_fin_tv = true
            }
            if visit_fail_fin_tv {
                let rtf_e: usize = mem.load_usize(raw_t_fin)
                ffi.lml_free(rtf_e)
            }
            let rmf_e: usize = mem.load_usize(raw_m_fin)
            ffi.lml_free(rmf_e)
        }
        ffi.lml_free(pack)
    }
    ffi.lml_free(par_scr)
    ffi.lml_free(sub_info)
}

pub fn bvh_free(bvh: usize) {
    let f0: usize = bvh + layout.PBRT_BVH_NODES
    let f1: usize = bvh + layout.PBRT_BVH_N_NODES
    let f2: usize = bvh + layout.PBRT_BVH_PRIMS
    let f11: usize = bvh + layout.PBRT_BVH_KDTREE
    let nodes: usize = mem.load_usize(f0)
    let n_nodes: i32 = mem.load_i32(f1)
    let prims: usize = mem.load_usize(f2)
    let kd: usize = mem.load_usize(f11)
    let is_mbvh8: bool = n_nodes < 0
    if is_mbvh8 && (nodes != 0) {
        let raw_m: usize = mem.load_usize(nodes + layout.MBVH8_PACK_RAW_MBVH)
        let raw_t: usize = mem.load_usize(nodes + layout.MBVH8_PACK_RAW_TRI8)
        let tri_base: usize = mem.load_usize(nodes + layout.MBVH8_PACK_TRI8_META_BASE)
        let tri_prims: usize = mem.load_usize(nodes + layout.MBVH8_PACK_TRI8_PRIMS)
        let raw_h: usize = mem.load_usize(nodes + layout.MBVH8_PACK_RAW_HOT_CURVES)
        let raw_a: usize = mem.load_usize(nodes + layout.MBVH8_PACK_RAW_ALPHA_VERTS)
        let alp_base: usize = mem.load_usize(nodes + layout.MBVH8_PACK_ALPHA_META_BASE)
        let alp_lanes: usize = mem.load_usize(nodes + layout.MBVH8_PACK_ALPHA_LANES)
        let raw_b: usize = mem.load_usize(nodes + layout.MBVH8_PACK_RAW_HOT_BLPS)
        ffi.lml_free(raw_m)
        ffi.lml_free(raw_t)
        ffi.lml_free(tri_base)
        ffi.lml_free(tri_prims)
        ffi.lml_free(raw_h)
        ffi.lml_free(raw_a)
        ffi.lml_free(alp_base)
        ffi.lml_free(alp_lanes)
        ffi.lml_free(raw_b)
        ffi.lml_free(nodes)
    } else {
        ffi.lml_free(nodes)
    }
    ffi.lml_free(prims)
    accel_extra.kdtree_free(kd)
    mem.store_usize(f0, 0)
    mem.store_i32(f1, 0)
    mem.store_usize(f2, 0)
    mem.store_usize(f11, 0)
}

fn store_tri_prep(out: usize, kx: i64, ky: i64, kz: i64, vox: rec.F64x8, voy: rec.F64x8, voz: rec.F64x8, vnsx: rec.F64x8, vnsy: rec.F64x8, vsz: rec.F64x8) {
    mem.store_i64(out + layout.TRI_RAY_PREP_KX, kx)
    mem.store_i64(out + layout.TRI_RAY_PREP_KY, ky)
    mem.store_i64(out + layout.TRI_RAY_PREP_KZ, kz)
    codec.write_f64x8(out + layout.TRI_RAY_PREP_OX, vox)
    codec.write_f64x8(out + layout.TRI_RAY_PREP_OY, voy)
    codec.write_f64x8(out + layout.TRI_RAY_PREP_OZ, voz)
    codec.write_f64x8(out + layout.TRI_RAY_PREP_SX, vnsx)
    codec.write_f64x8(out + layout.TRI_RAY_PREP_SY, vnsy)
    codec.write_f64x8(out + layout.TRI_RAY_PREP_SZ, vsz)
}

// Exact pbrt-v4 conservative t > deltaT check for a single hitting triangle lane (zero external calls.)
fn tri_check_deltat(t: f64, inv_det: f64, p0x: f64, p0y: f64, p0z: f64, p1x: f64, p1y: f64, p1z: f64, p2x: f64, p2y: f64, p2z: f64, e0: f64, e1: f64, e2: f64) -> bool {
    let ap0z: f64 = ffi.fabs_f64(p0z)
    let ap1z: f64 = ffi.fabs_f64(p1z)
    let ap2z: f64 = ffi.fabs_f64(p2z)
    let mz0: f64 = fmax_s(ap0z, ap1z)
    let maxZt: f64 = fmax_s(mz0, ap2z)
    let g3: f64 = gamma_const(3)
    let deltaZ: f64 = g3 * maxZt
    let ap0x: f64 = ffi.fabs_f64(p0x)
    let ap1x: f64 = ffi.fabs_f64(p1x)
    let ap2x: f64 = ffi.fabs_f64(p2x)
    let mx0: f64 = fmax_s(ap0x, ap1x)
    let maxXt: f64 = fmax_s(mx0, ap2x)
    let ap0y: f64 = ffi.fabs_f64(p0y)
    let ap1y: f64 = ffi.fabs_f64(p1y)
    let ap2y: f64 = ffi.fabs_f64(p2y)
    let my0: f64 = fmax_s(ap0y, ap1y)
    let maxYt: f64 = fmax_s(my0, ap2y)
    let g5: f64 = gamma_const(5)
    let xz: f64 = maxXt + maxZt
    let yz: f64 = maxYt + maxZt
    let deltaX: f64 = g5 * xz
    let deltaY: f64 = g5 * yz
    let g2: f64 = gamma_const(2)
    let de0: f64 = (g2 * maxXt) * maxYt
    let de1: f64 = de0 + (deltaY * maxXt)
    let deltaE: f64 = 2.0 * (de1 + (deltaX * maxYt))
    let ae0: f64 = ffi.fabs_f64(e0)
    let ae1: f64 = ffi.fabs_f64(e1)
    let ae2: f64 = ffi.fabs_f64(e2)
    let me0: f64 = fmax_s(ae0, ae1)
    let maxE: f64 = fmax_s(me0, ae2)
    let dt0: f64 = (g3 * maxE) * maxZt
    let dt1: f64 = dt0 + (deltaE * maxZt)
    let dt3: f64 = 3.0 * (dt1 + (deltaZ * maxE))
    let ainv: f64 = ffi.fabs_f64(inv_det)
    return t > (dt3 * ainv)
}

// Vector min/max helpers that lower to single AVX2 vminps/vmaxps instructions
fn vmin8(a: rec.F64x8, b: rec.F64x8) -> rec.F64x8 {
    let r: rec.F64x8 = vec.select_f64x8(vec.olt_f64x8_to_flagx8(a, b), a, b)
    return r
}

fn vmax8(a: rec.F64x8, b: rec.F64x8) -> rec.F64x8 {
    let r: rec.F64x8 = vec.select_f64x8(vec.ogt_f64x8_to_flagx8(a, b), a, b)
    return r
}

fn mbvh8_slab_test_aa_cold(node: usize, ro4: rec.F64x4, inv_d4: rec.F64x4, tmax: f64) -> rec.SlabRes {
    let nan_ro: rec.Flagx4 = vec.uno_f64x4_to_flagx4(ro4, ro4)
    let nan_id: rec.Flagx4 = vec.uno_f64x4_to_flagx4(inv_d4, inv_d4)
    let nan_tm: bool = tmax != tmax || tmax != tmax
    let nan_v: rec.Flagx4 = vec.or_flagx4(nan_ro, nan_id)
    if ((nan_v.x || nan_v.y) || nan_v.z) || nan_tm {
        return rec.zero_slab_res()
    }
    let orig4: rec.F64x4 = codec.read_f64x4(node)
    let scl4: rec.F64x4 = codec.read_f64x4(node + layout.MBVH8_NODE_SCALE)
    let valid_mask: u8 = mem.load_u8(node + layout.MBVH8_NODE_VALID_MASK_F)
    let pinf: rec.F64x8 = splat8(mem.f64_from_bits(0x7ff0000000000000))
    let ninf: rec.F64x8 = splat8(mem.f64_from_bits(0xfff0000000000000))
    let v_tmax: rec.F64x8 = splat8(tmax)
    let g2: f64 = gamma_const(2)
    let g3: f64 = gamma_const(3)
    let v_pad: rec.F64x8 = splat8(1.0 + (2.0 * g3))
    let idx: f64 = inv_d4.x
    let nx_idx: i64 = (idx < 0.0) as i64
    let aidx: f64 = ffi.fabs_f64(idx)
    let rox: f64 = ro4.x
    let orx: f64 = orig4.x
    let scx: f64 = scl4.x
    var tx0: rec.F64x8 = rec.zero_f64x8()
    var tx1: rec.F64x8 = rec.zero_f64x8()
    if aidx >= mem.f64_from_bits(0x7ff0000000000000) {
        let qxn0_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QX)
        let qxx0_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QX + 8)
        let qxn0_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qxn0_b)
        let qxx0_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qxx0_b)
        let aorx: f64 = ffi.fabs_f64(orx)
        let m_bx: f64 = ffi.fmuladd_f64(255.0, scx, aorx)
        let e_bx: f64 = g2 * m_bx
        let vorx_n: rec.F64x8 = splat8(orx)
        let vebx: rec.F64x8 = splat8(e_bx)
        let vscx: rec.F64x8 = splat8(scx)
        let bx_mn0: rec.F64x8 = ffi.fmuladd_v8f64(qxn0_f, vscx, vorx_n)
        let bx_mx0: rec.F64x8 = ffi.fmuladd_v8f64(qxx0_f, vscx, vorx_n)
        let bx_mn: rec.F64x8 = vec.fsub_f64x8(bx_mn0, vebx)
        let bx_mx: rec.F64x8 = vec.fadd_f64x8(bx_mx0, vebx)
        let vrox: rec.F64x8 = splat8(rox)
        let xg0: rec.Flagx8 = vec.oge_f64x8_to_flagx8(vrox, bx_mn)
        let xin: rec.Flagx8 = vec.and_flagx8(xg0, vec.ole_f64x8_to_flagx8(vrox, bx_mx))
        let tx0_z: rec.F64x8 = vec.select_f64x8(xin, ninf, pinf)
        let tx1_z: rec.F64x8 = vec.select_f64x8(xin, pinf, ninf)
        tx0 = tx0_z
        tx1 = tx1_z
    } else {
        let fx_idx: i64 = nx_idx ^ 1
        let qxn_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QX + nx_idx as usize * 8)
        let qxf_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QX + fx_idx as usize * 8)
        let qxn_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qxn_b)
        let qxf_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qxf_b)
        let vorx_f: rec.F64x8 = splat8(orx)
        let vscx_f: rec.F64x8 = splat8(scx)
        let vrox_f: rec.F64x8 = splat8(rox)
        let vidx_f: rec.F64x8 = splat8(idx)
        let bnx: rec.F64x8 = ffi.fmuladd_v8f64(qxn_f, vscx_f, vorx_f)
        let bfx: rec.F64x8 = ffi.fmuladd_v8f64(qxf_f, vscx_f, vorx_f)
        let dnx: rec.F64x8 = vec.fsub_f64x8(bnx, vrox_f)
        let dfx: rec.F64x8 = vec.fsub_f64x8(bfx, vrox_f)
        let tx0_n: rec.F64x8 = vec.fmul_f64x8(dnx, vidx_f)
        let tx1_n: rec.F64x8 = vec.fmul_f64x8(dfx, vidx_f)
        tx0 = tx0_n
        tx1 = tx1_n
    }
    let t0_x: rec.F64x8 = vmax8(tx0, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let idy: f64 = inv_d4.y
    let ny_idx: i64 = (idy < 0.0) as i64
    let aidy: f64 = ffi.fabs_f64(idy)
    let roy: f64 = ro4.y
    let ory: f64 = orig4.y
    let scy: f64 = scl4.y
    var ty0: rec.F64x8 = rec.zero_f64x8()
    var ty1: rec.F64x8 = rec.zero_f64x8()
    if aidy >= mem.f64_from_bits(0x7ff0000000000000) {
        let qyn0_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QY)
        let qyx0_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QY + 8)
        let qyn0_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qyn0_b)
        let qyx0_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qyx0_b)
        let aory: f64 = ffi.fabs_f64(ory)
        let m_by: f64 = ffi.fmuladd_f64(255.0, scy, aory)
        let e_by: f64 = g2 * m_by
        let vory_n: rec.F64x8 = splat8(ory)
        let veby: rec.F64x8 = splat8(e_by)
        let vscy: rec.F64x8 = splat8(scy)
        let by_mn0: rec.F64x8 = ffi.fmuladd_v8f64(qyn0_f, vscy, vory_n)
        let by_mx0: rec.F64x8 = ffi.fmuladd_v8f64(qyx0_f, vscy, vory_n)
        let by_mn: rec.F64x8 = vec.fsub_f64x8(by_mn0, veby)
        let by_mx: rec.F64x8 = vec.fadd_f64x8(by_mx0, veby)
        let vroy: rec.F64x8 = splat8(roy)
        let yg0: rec.Flagx8 = vec.oge_f64x8_to_flagx8(vroy, by_mn)
        let yin: rec.Flagx8 = vec.and_flagx8(yg0, vec.ole_f64x8_to_flagx8(vroy, by_mx))
        let ty0_z: rec.F64x8 = vec.select_f64x8(yin, ninf, pinf)
        let ty1_z: rec.F64x8 = vec.select_f64x8(yin, pinf, ninf)
        ty0 = ty0_z
        ty1 = ty1_z
    } else {
        let fy_idx: i64 = ny_idx ^ 1
        let qyn_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QY + ny_idx as usize * 8)
        let qyf_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QY + fy_idx as usize * 8)
        let qyn_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qyn_b)
        let qyf_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qyf_b)
        let vory_f: rec.F64x8 = splat8(ory)
        let vscy_f: rec.F64x8 = splat8(scy)
        let vroy_f: rec.F64x8 = splat8(roy)
        let vidy_f: rec.F64x8 = splat8(idy)
        let bny: rec.F64x8 = ffi.fmuladd_v8f64(qyn_f, vscy_f, vory_f)
        let bfy: rec.F64x8 = ffi.fmuladd_v8f64(qyf_f, vscy_f, vory_f)
        let dny: rec.F64x8 = vec.fsub_f64x8(bny, vroy_f)
        let dfy: rec.F64x8 = vec.fsub_f64x8(bfy, vroy_f)
        let ty0_n: rec.F64x8 = vec.fmul_f64x8(dny, vidy_f)
        let ty1_n: rec.F64x8 = vec.fmul_f64x8(dfy, vidy_f)
        ty0 = ty0_n
        ty1 = ty1_n
    }
    let t0_xy: rec.F64x8 = vmax8(ty0, t0_x)
    let t1_xy: rec.F64x8 = vmin8(ty1, tx1)
    let idz: f64 = inv_d4.z
    let nz_idx: i64 = (idz < 0.0) as i64
    let aidz: f64 = ffi.fabs_f64(idz)
    let roz: f64 = ro4.z
    let orz: f64 = orig4.z
    let scz: f64 = scl4.z
    var tz0: rec.F64x8 = rec.zero_f64x8()
    var tz1: rec.F64x8 = rec.zero_f64x8()
    if aidz >= mem.f64_from_bits(0x7ff0000000000000) {
        let qzn0_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QZ)
        let qzx0_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QZ + 8)
        let qzn0_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qzn0_b)
        let qzx0_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qzx0_b)
        let aorz: f64 = ffi.fabs_f64(orz)
        let m_bz: f64 = ffi.fmuladd_f64(255.0, scz, aorz)
        let e_bz: f64 = g2 * m_bz
        let vorz_n: rec.F64x8 = splat8(orz)
        let vebz: rec.F64x8 = splat8(e_bz)
        let vscz: rec.F64x8 = splat8(scz)
        let bz_mn0: rec.F64x8 = ffi.fmuladd_v8f64(qzn0_f, vscz, vorz_n)
        let bz_mx0: rec.F64x8 = ffi.fmuladd_v8f64(qzx0_f, vscz, vorz_n)
        let bz_mn: rec.F64x8 = vec.fsub_f64x8(bz_mn0, vebz)
        let bz_mx: rec.F64x8 = vec.fadd_f64x8(bz_mx0, vebz)
        let vroz: rec.F64x8 = splat8(roz)
        let zg0: rec.Flagx8 = vec.oge_f64x8_to_flagx8(vroz, bz_mn)
        let zin: rec.Flagx8 = vec.and_flagx8(zg0, vec.ole_f64x8_to_flagx8(vroz, bz_mx))
        let tz0_z: rec.F64x8 = vec.select_f64x8(zin, ninf, pinf)
        let tz1_z: rec.F64x8 = vec.select_f64x8(zin, pinf, ninf)
        tz0 = tz0_z
        tz1 = tz1_z
    } else {
        let fz_idx: i64 = nz_idx ^ 1
        let qzn_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QZ + nz_idx as usize * 8)
        let qzf_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QZ + fz_idx as usize * 8)
        let qzn_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qzn_b)
        let qzf_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qzf_b)
        let vorz_f: rec.F64x8 = splat8(orz)
        let vscz_f: rec.F64x8 = splat8(scz)
        let vroz_f: rec.F64x8 = splat8(roz)
        let vidz_f: rec.F64x8 = splat8(idz)
        let bnz: rec.F64x8 = ffi.fmuladd_v8f64(qzn_f, vscz_f, vorz_f)
        let bfz: rec.F64x8 = ffi.fmuladd_v8f64(qzf_f, vscz_f, vorz_f)
        let dnz: rec.F64x8 = vec.fsub_f64x8(bnz, vroz_f)
        let dfz: rec.F64x8 = vec.fsub_f64x8(bfz, vroz_f)
        let tz0_n: rec.F64x8 = vec.fmul_f64x8(dnz, vidz_f)
        let tz1_n: rec.F64x8 = vec.fmul_f64x8(dfz, vidz_f)
        tz0 = tz0_n
        tz1 = tz1_n
    }
    let t0_f: rec.F64x8 = vmax8(tz0, t0_xy)
    let t1_raw: rec.F64x8 = vmin8(tz1, t1_xy)
    let t1_f: rec.F64x8 = vmin8(vec.fmul_f64x8(t1_raw, v_pad), v_tmax)
    let r0: rec.SlabRes = rec.SlabRes { mask: vec.pack_flagx8(vec.ole_f64x8_to_flagx8(t0_f, t1_f)) & valid_mask, t_near: rec.zero_f64x8() }
    let r1: rec.SlabRes = vec.with_slab_res_1(r0, t0_f)
    return r1
}

fn mbvh8_slab_test(node: usize, is_aa: bool, ro4: rec.F64x4, inv_d4: rec.F64x4, tmax: f64) -> rec.SlabRes {
    if is_aa {
        let aa_r: rec.SlabRes = mbvh8_slab_test_aa_cold(node, ro4, inv_d4, tmax)
        return aa_r
    }
    let orig4: rec.F64x4 = codec.read_f64x4(node)
    let scl4: rec.F64x4 = codec.read_f64x4(node + layout.MBVH8_NODE_SCALE)
    let valid_mask: u8 = mem.load_u8(node + layout.MBVH8_NODE_VALID_MASK_F)
    let qxn_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QX)
    let qxf_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QX + 8)
    let qxn_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qxn_b)
    let qxf_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qxf_b)
    let vorigx: rec.F64x8 = splat8(orig4.x)
    let vsclx: rec.F64x8 = splat8(scl4.x)
    let vrox: rec.F64x8 = splat8(ro4.x)
    let vinvx: rec.F64x8 = splat8(inv_d4.x)
    let bx_a: rec.F64x8 = ffi.fmuladd_v8f64(qxn_f, vsclx, vorigx)
    let bx_b: rec.F64x8 = ffi.fmuladd_v8f64(qxf_f, vsclx, vorigx)
    let dx_a: rec.F64x8 = vec.fsub_f64x8(bx_a, vrox)
    let dx_b: rec.F64x8 = vec.fsub_f64x8(bx_b, vrox)
    let tx_a: rec.F64x8 = vec.fmul_f64x8(dx_a, vinvx)
    let tx_b: rec.F64x8 = vec.fmul_f64x8(dx_b, vinvx)
    let tx0: rec.F64x8 = vmin8(tx_a, tx_b)
    let tx1: rec.F64x8 = vmax8(tx_a, tx_b)
    let t0_x: rec.F64x8 = vmax8(tx0, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let qyn_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QY)
    let qyf_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QY + 8)
    let qyn_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qyn_b)
    let qyf_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qyf_b)
    let vorigy: rec.F64x8 = splat8(orig4.y)
    let vscly: rec.F64x8 = splat8(scl4.y)
    let vroy: rec.F64x8 = splat8(ro4.y)
    let vinvy: rec.F64x8 = splat8(inv_d4.y)
    let by_a: rec.F64x8 = ffi.fmuladd_v8f64(qyn_f, vscly, vorigy)
    let by_b: rec.F64x8 = ffi.fmuladd_v8f64(qyf_f, vscly, vorigy)
    let dy_a: rec.F64x8 = vec.fsub_f64x8(by_a, vroy)
    let dy_b: rec.F64x8 = vec.fsub_f64x8(by_b, vroy)
    let ty_a: rec.F64x8 = vec.fmul_f64x8(dy_a, vinvy)
    let ty_b: rec.F64x8 = vec.fmul_f64x8(dy_b, vinvy)
    let ty0: rec.F64x8 = vmin8(ty_a, ty_b)
    let ty1: rec.F64x8 = vmax8(ty_a, ty_b)
    let t0_xy: rec.F64x8 = vmax8(ty0, t0_x)
    let t1_xy: rec.F64x8 = vmin8(ty1, tx1)
    let qzn_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QZ)
    let qzf_b: rec.Bytex8 = codec.read_bytex8(node + layout.MBVH8_NODE_QZ + 8)
    let qzn_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qzn_b)
    let qzf_f: rec.F64x8 = vec.uitofp_bytex8_to_f64x8(qzf_b)
    let vorigz: rec.F64x8 = splat8(orig4.z)
    let vsclz: rec.F64x8 = splat8(scl4.z)
    let vroz: rec.F64x8 = splat8(ro4.z)
    let vinvz: rec.F64x8 = splat8(inv_d4.z)
    let bz_a: rec.F64x8 = ffi.fmuladd_v8f64(qzn_f, vsclz, vorigz)
    let bz_b: rec.F64x8 = ffi.fmuladd_v8f64(qzf_f, vsclz, vorigz)
    let dz_a: rec.F64x8 = vec.fsub_f64x8(bz_a, vroz)
    let dz_b: rec.F64x8 = vec.fsub_f64x8(bz_b, vroz)
    let tz_a: rec.F64x8 = vec.fmul_f64x8(dz_a, vinvz)
    let tz_b: rec.F64x8 = vec.fmul_f64x8(dz_b, vinvz)
    let tz0: rec.F64x8 = vmin8(tz_a, tz_b)
    let tz1: rec.F64x8 = vmax8(tz_a, tz_b)
    let t0_f: rec.F64x8 = vmax8(tz0, t0_xy)
    let t1_raw: rec.F64x8 = vmin8(tz1, t1_xy)
    let g3: f64 = gamma_const(3)
    let v_pad: rec.F64x8 = splat8(1.0 + (2.0 * g3))
    let t1_pad: rec.F64x8 = vec.fmul_f64x8(t1_raw, v_pad)
    let v_tmax: rec.F64x8 = splat8(tmax)
    let t1_f: rec.F64x8 = vmin8(t1_pad, v_tmax)
    let r0: rec.SlabRes = rec.SlabRes { mask: vec.pack_flagx8(vec.ole_f64x8_to_flagx8(t0_f, t1_f)) & valid_mask, t_near: rec.zero_f64x8() }
    let r1: rec.SlabRes = vec.with_slab_res_1(r0, t0_f)
    return r1
}

fn mbvh8_slab_test_p(node: usize, is_aa: bool, ro4: rec.F64x4, inv_d4: rec.F64x4, tmax: f64) -> u8 {
    let sr: rec.SlabRes = mbvh8_slab_test(node, is_aa, ro4, inv_d4, tmax)
    return sr.mask
}

// the zero-edge FP64 fallback runs after compensation, as in the scalar test.
fn tri8_edge(a: rec.F64x8, b: rec.F64x8, c: rec.F64x8, d: rec.F64x8) -> rec.F64x8 {
    let cd: rec.F64x8 = vec.fmul_f64x8(c, d)
    let ncd: rec.F64x8 = vec.fneg_f64x8(cd)
    let nc: rec.F64x8 = vec.fneg_f64x8(c)
    let diff: rec.F64x8 = ffi.fma_v8f64(a, b, ncd)
    let err_value: rec.F64x8 = ffi.fma_v8f64(nc, d, cd)
    return vec.fadd_f64x8(diff, err_value)
}

fn tri8_dbl_cold(blk: usize, kx: i64, ky: i64, kz: i64, zmask: u8, sox: f64, soy: f64, soz: f64, snsx: f64, snsy: f64, e0_p: usize, e1_p: usize, e2_p: usize) {
    var zm: u8 = zmask
    loop {
        let zl8: u8 = ffi.cttz_i8(zm, true)
        let zl64: i64 = zl8 as i64
        let dv0x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + kx as usize * 64 + zl64 as usize * 8)
        let dv0y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + ky as usize * 64 + zl64 as usize * 8)
        let dv0z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + kz as usize * 64 + zl64 as usize * 8)
        let dv1x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + kx as usize * 64 + zl64 as usize * 8)
        let dv1y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + ky as usize * 64 + zl64 as usize * 8)
        let dv1z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + kz as usize * 64 + zl64 as usize * 8)
        let dv2x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + kx as usize * 64 + zl64 as usize * 8)
        let dv2y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + ky as usize * 64 + zl64 as usize * 8)
        let dv2z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + kz as usize * 64 + zl64 as usize * 8)
        let dp0z0: f64 = dv0z - soz
        let dp1z0: f64 = dv1z - soz
        let dp2z0: f64 = dv2z - soz
        let dp0x0: f64 = dv0x - sox
        let dp0y0: f64 = dv0y - soy
        let dp1x0: f64 = dv1x - sox
        let dp1y0: f64 = dv1y - soy
        let dp2x0: f64 = dv2x - sox
        let dp2y0: f64 = dv2y - soy
        let s0x: f64 = dp0x0 + (snsx * dp0z0)
        let s0y: f64 = dp0y0 + (snsy * dp0z0)
        let s1x: f64 = dp1x0 + (snsx * dp1z0)
        let s1y: f64 = dp1y0 + (snsy * dp1z0)
        let s2x: f64 = dp2x0 + (snsx * dp2z0)
        let s2y: f64 = dp2y0 + (snsy * dp2z0)
        let d0x: f64 = s0x
        let d0y: f64 = s0y
        let d1x: f64 = s1x
        let d1y: f64 = s1y
        let d2x: f64 = s2x
        let d2y: f64 = s2y
        let dm0: f64 = float_bits.diff_of_products(d1x, d2y, d1y, d2x)
        let dm1: f64 = float_bits.diff_of_products(d2x, d0y, d2y, d0x)
        let dm2: f64 = float_bits.diff_of_products(d0x, d1y, d0y, d1x)
        let fe0: f64 = dm0
        let fe1: f64 = dm1
        let fe2: f64 = dm2
        mem.store_f64(e0_p + zl64 as usize * 8, fe0)
        mem.store_f64(e1_p + zl64 as usize * 8, fe1)
        mem.store_f64(e2_p + zl64 as usize * 8, fe2)
        let zm_n: u8 = zm & (zm - 1)
        if zm_n == 0 {
            break
        }
        zm = zm_n
    }
}

// Returns updated best_t in XMM0 (zero hit_state.tmax load/store.).
fn tri8_tchk_closest(blk: usize, bi: i32, flags: i32, pack: usize, bvh: usize, hit_state: usize, dbl_scratch: usize, sox: f64, soy: f64, soz: f64, snsx: f64, snsy: f64, sz_s: f64, cur_tm0: f64) -> f64 {
    let e1_arr: usize = dbl_scratch + 64
    let e2_arr: usize = dbl_scratch + 128
    let kx32: i32 = flags & 3
    let ky32: i32 = (flags as u32 >> 2 as u32) as i32 & 3
    let kz32: i32 = (flags as u32 >> 4 as u32) as i32 & 3
    let kx: i64 = kx32 as u32 as i64
    let ky: i64 = ky32 as u32 as i64
    let kz: i64 = kz32 as u32 as i64
    let is_alpha: bool = (flags & 64) != 0
    let emask: u8 = (flags as u32 >> 8 as u32) as i32 as u8
    let bi64: i64 = bi as i64
    var hm: u8 = emask
    var best_t: f64 = cur_tm0
    var best_t_n: f64 = 0.0
    loop {
        let hl8: u8 = ffi.cttz_i8(hm, true)
        let hl: i32 = hl8 as i32
        let hl64: i64 = hl8 as i64
        let h_e0: f64 = mem.load_f64(dbl_scratch + hl64 as usize * 8)
        let h_e1: f64 = mem.load_f64(e1_arr + hl64 as usize * 8)
        let h_e2: f64 = mem.load_f64(e2_arr + hl64 as usize * 8)
        let s_det: f64 = (h_e0 + h_e1) + h_e2
        let hv0z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + kz as usize * 64 + hl64 as usize * 8)
        let hv1z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + kz as usize * 64 + hl64 as usize * 8)
        let hv2z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + kz as usize * 64 + hl64 as usize * 8)
        let hp0z0: f64 = hv0z - soz
        let hp1z0: f64 = hv1z - soz
        let hp2z0: f64 = hv2z - soz
        let sp0z: f64 = sz_s * hp0z0
        let sp1z: f64 = sz_s * hp1z0
        let sp2z: f64 = sz_s * hp2z0
        let ts0: f64 = h_e0 * sp0z
        let ts1: f64 = ts0 + (h_e1 * sp1z)
        let s_ts: f64 = ts1 + (h_e2 * sp2z)
        let dt_max: f64 = best_t * s_det
        let dpos: bool = s_det > 0.0
        let tp0: bool = s_ts > 0.0
        let hp: bool = tp0 && (s_ts <= dt_max)
        let tn0: bool = s_ts < 0.0
        if if dpos { hp } else { tn0 && (s_ts >= dt_max) } {
            let inv_det: f64 = 1.0 / s_det
            let t_val: f64 = s_ts * inv_det
            let hv0x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + kx as usize * 64 + hl64 as usize * 8)
            let hv0y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + ky as usize * 64 + hl64 as usize * 8)
            let hv1x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + kx as usize * 64 + hl64 as usize * 8)
            let hv1y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + ky as usize * 64 + hl64 as usize * 8)
            let hv2x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + kx as usize * 64 + hl64 as usize * 8)
            let hv2y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + ky as usize * 64 + hl64 as usize * 8)
            let hp0x0: f64 = hv0x - sox
            let hp0y0: f64 = hv0y - soy
            let hp1x0: f64 = hv1x - sox
            let hp1y0: f64 = hv1y - soy
            let hp2x0: f64 = hv2x - sox
            let hp2y0: f64 = hv2y - soy
            let sp0x: f64 = hp0x0 + (snsx * hp0z0)
            let sp0y: f64 = hp0y0 + (snsy * hp0z0)
            let sp1x: f64 = hp1x0 + (snsx * hp1z0)
            let sp1y: f64 = hp1y0 + (snsy * hp1z0)
            let sp2x: f64 = hp2x0 + (snsx * hp2z0)
            let dt_ok: bool = tri_check_deltat(t_val, inv_det, sp0x, sp0y, sp0z, sp1x, sp1y, sp1z, sp2x, hp2y0 + (snsy * hp2z0), sp2z, h_e0, h_e1, h_e2)
            if dt_ok {
                var visit_accept_hit: bool = false
                let b0: f64 = h_e0 * inv_det
                let b1: f64 = h_e1 * inv_det
                let b2: f64 = h_e2 * inv_det
                var hmid: i32 = 0
                var htid: i32 = 0
                if is_alpha {
                    let abase_arr: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_META_BASE)
                    let alanes_arr: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_LANES)
                    let textures_a: usize = mem.load_usize(pack + layout.MBVH8_PACK_TEXTURES)
                    let abase: i32 = mem.load_i32(abase_arr + bi64 as usize * 4)
                    let alane: usize = alanes_arr + (abase + hl) as i64 as usize * layout.ALPHA_LANE_SIZE
                    let amid: i32 = mem.load_i32(alane + layout.ALPHA_LANE_MESH_ID)
                    let atrid: i32 = mem.load_i32(alane + layout.ALPHA_LANE_TRI_IDX)
                    let atid: i32 = mem.load_i32(alane + layout.ALPHA_LANE_ALPHA_TID)
                    let has_at0: bool = atid >= 0
                    if has_at0 && (textures_a != 0) {
                        let meshes_a: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
                        let a_ok: bool = eval_alpha_lane(alane, blk, hl, meshes_a, textures_a, hit_state + layout.MBVH8_HIT_STATE_RO, hit_state + layout.MBVH8_HIT_STATE_RD, t_val, b0, b1, b2)
                        if a_ok {
                            hmid = amid
                            htid = atrid
                            visit_accept_hit = true
                        } else {
                            best_t_n = best_t
                        }
                    } else {
                        hmid = amid
                        htid = atrid
                        visit_accept_hit = true
                    }
                } else {
                    let tbase_arr: usize = mem.load_usize(pack + layout.MBVH8_PACK_TRI8_META_BASE)
                    let tprims_arr: usize = mem.load_usize(pack + layout.MBVH8_PACK_TRI8_PRIMS)
                    let tbase: i32 = mem.load_i32(tbase_arr + bi64 as usize * 4)
                    let tpref: usize = tprims_arr + (tbase + hl) as i64 as usize * layout.BVH_PRIM_REF_SIZE
                    let omid: i32 = mem.load_i32(tpref + layout.BVH_PRIM_REF_MESH_ID)
                    let otid: i32 = mem.load_i32(tpref + layout.BVH_PRIM_REF_TRIANGLE_ID)
                    hmid = omid
                    htid = otid
                    visit_accept_hit = true
                }
                if visit_accept_hit {
                    mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_KIND, 1)
                    mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_HIT, 1)
                    mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WINNING, if is_alpha { bi ^ - 1 } else { bi })
                    mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_LANE, hl)
                    mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_MID, hmid)
                    mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_TID, htid)
                    mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B0, b0)
                    mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B1, b1)
                    mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B2, b2)
                    best_t_n = t_val
                }
            } else {
                best_t_n = best_t
            }
        } else {
            best_t_n = best_t
        }
        let hm_n: u8 = hm & (hm - 1)
        if hm_n == 0 {
            break
        }
        hm = hm_n
        best_t = best_t_n
    }
    return best_t_n
}

fn tri8_tchk_any(blk: usize, bi: i32, flags: i32, pack: usize, bvh: usize, cv_prep: usize, dbl_scratch: usize, sox: f64, soy: f64, soz: f64, snsx: f64, snsy: f64, sz_s: f64, tmax: f64) -> i32 {
    let e1_arr: usize = dbl_scratch + 64
    let e2_arr: usize = dbl_scratch + 128
    let kx32: i32 = flags & 3
    let ky32: i32 = (flags as u32 >> 2 as u32) as i32 & 3
    let kz32: i32 = (flags as u32 >> 4 as u32) as i32 & 3
    let kx: i64 = kx32 as u32 as i64
    let ky: i64 = ky32 as u32 as i64
    let kz: i64 = kz32 as u32 as i64
    let is_alpha: bool = (flags & 64) != 0
    let emask: u8 = (flags as u32 >> 8 as u32) as i32 as u8
    let bi64: i64 = bi as i64
    var hm: u8 = emask
    var exit_hit_loop: i32 = 0
    loop {
        let hl8: u8 = ffi.cttz_i8(hm, true)
        let hl: i32 = hl8 as i32
        let hl64: i64 = hl8 as i64
        let h_e0: f64 = mem.load_f64(dbl_scratch + hl64 as usize * 8)
        let h_e1: f64 = mem.load_f64(e1_arr + hl64 as usize * 8)
        let h_e2: f64 = mem.load_f64(e2_arr + hl64 as usize * 8)
        let s_det: f64 = (h_e0 + h_e1) + h_e2
        let hv0z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + kz as usize * 64 + hl64 as usize * 8)
        let hv1z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + kz as usize * 64 + hl64 as usize * 8)
        let hv2z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + kz as usize * 64 + hl64 as usize * 8)
        let hp0z0: f64 = hv0z - soz
        let hp1z0: f64 = hv1z - soz
        let hp2z0: f64 = hv2z - soz
        let sp0z: f64 = sz_s * hp0z0
        let sp1z: f64 = sz_s * hp1z0
        let sp2z: f64 = sz_s * hp2z0
        let ts0: f64 = h_e0 * sp0z
        let ts1: f64 = ts0 + (h_e1 * sp1z)
        let s_ts: f64 = ts1 + (h_e2 * sp2z)
        let dt_max: f64 = tmax * s_det
        let dpos: bool = s_det > 0.0
        let tp0: bool = s_ts > 0.0
        let hp: bool = tp0 && (s_ts <= dt_max)
        let tn0: bool = s_ts < 0.0
        if if dpos { hp } else { tn0 && (s_ts >= dt_max) } {
            let inv_det: f64 = 1.0 / s_det
            let t_val: f64 = s_ts * inv_det
            let hv0x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + kx as usize * 64 + hl64 as usize * 8)
            let hv0y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + ky as usize * 64 + hl64 as usize * 8)
            let hv1x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + kx as usize * 64 + hl64 as usize * 8)
            let hv1y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + ky as usize * 64 + hl64 as usize * 8)
            let hv2x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + kx as usize * 64 + hl64 as usize * 8)
            let hv2y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + ky as usize * 64 + hl64 as usize * 8)
            let hp0x0: f64 = hv0x - sox
            let hp0y0: f64 = hv0y - soy
            let hp1x0: f64 = hv1x - sox
            let hp1y0: f64 = hv1y - soy
            let hp2x0: f64 = hv2x - sox
            let hp2y0: f64 = hv2y - soy
            let sp0x: f64 = hp0x0 + (snsx * hp0z0)
            let sp0y: f64 = hp0y0 + (snsy * hp0z0)
            let sp1x: f64 = hp1x0 + (snsx * hp1z0)
            let sp1y: f64 = hp1y0 + (snsy * hp1z0)
            let sp2x: f64 = hp2x0 + (snsx * hp2z0)
            let dt_ok: bool = tri_check_deltat(t_val, inv_det, sp0x, sp0y, sp0z, sp1x, sp1y, sp1z, sp2x, hp2y0 + (snsy * hp2z0), sp2z, h_e0, h_e1, h_e2)
            if dt_ok {
                if !is_alpha {
                    exit_hit_loop = 0
                    break
                }
                let abase_arr: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_META_BASE)
                let alanes_arr: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_LANES)
                let textures_a: usize = mem.load_usize(pack + layout.MBVH8_PACK_TEXTURES)
                let abase: i32 = mem.load_i32(abase_arr + bi64 as usize * 4)
                let alane: usize = alanes_arr + (abase + hl) as i64 as usize * layout.ALPHA_LANE_SIZE
                let atid: i32 = mem.load_i32(alane + layout.ALPHA_LANE_ALPHA_TID)
                let has_at0: bool = atid >= 0
                if !(has_at0 && (textures_a != 0)) {
                    exit_hit_loop = 0
                    break
                }
                let b0: f64 = h_e0 * inv_det
                let b1: f64 = h_e1 * inv_det
                let b2: f64 = h_e2 * inv_det
                let meshes_a: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
                let a_ok: bool = eval_alpha_lane(alane, blk, hl, meshes_a, textures_a, cv_prep + layout.CURVE_RAY_PREP_ORIGIN, cv_prep + layout.CURVE_RAY_PREP_RAY_DIRECTION, t_val, b0, b1, b2)
                if a_ok {
                    exit_hit_loop = 0
                    break
                }
            }
        }
        let hm_n: u8 = hm & (hm - 1)
        if hm_n != 0 {
            hm = hm_n
            continue
        }
        exit_hit_loop = 1
        break
    }
    return (exit_hit_loop == 0) as i32
}

fn tri8_test_closest(blk: usize, bi: i32, is_alpha: bool, vm8: u8, kxyz: i32, kx: i64, ky: i64, kz: i64, vox: rec.F64x8, voy: rec.F64x8, voz: rec.F64x8, vnsx: rec.F64x8, vnsy: rec.F64x8, sz_s: f64, cur_tm: f64, pack: usize, bvh: usize, hit_state: usize, dbl_scratch: usize) -> f64 {
    let v1z: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V1 + kz as usize * 64)
    let p1z0: rec.F64x8 = vec.fsub_f64x8(v1z, voz)
    let v1x: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V1 + kx as usize * 64)
    let p1x0: rec.F64x8 = vec.fsub_f64x8(v1x, vox)
    let p1x: rec.F64x8 = vec.fadd_f64x8(p1x0, vec.fmul_f64x8(vnsx, p1z0))
    let v1y: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V1 + ky as usize * 64)
    let p1y0: rec.F64x8 = vec.fsub_f64x8(v1y, voy)
    let p1y: rec.F64x8 = vec.fadd_f64x8(p1y0, vec.fmul_f64x8(vnsy, p1z0))
    let v2z: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V2 + kz as usize * 64)
    let p2z0: rec.F64x8 = vec.fsub_f64x8(v2z, voz)
    let v2x: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V2 + kx as usize * 64)
    let p2x0: rec.F64x8 = vec.fsub_f64x8(v2x, vox)
    let p2x: rec.F64x8 = vec.fadd_f64x8(p2x0, vec.fmul_f64x8(vnsx, p2z0))
    let v2y: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V2 + ky as usize * 64)
    let p2y0: rec.F64x8 = vec.fsub_f64x8(v2y, voy)
    let p2y: rec.F64x8 = vec.fadd_f64x8(p2y0, vec.fmul_f64x8(vnsy, p2z0))
    let e0_f: rec.F64x8 = tri8_edge(p1x, p2y, p1y, p2x)
    let v0z: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V0 + kz as usize * 64)
    let p0z0: rec.F64x8 = vec.fsub_f64x8(v0z, voz)
    let v0x: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V0 + kx as usize * 64)
    let p0x0: rec.F64x8 = vec.fsub_f64x8(v0x, vox)
    let p0x: rec.F64x8 = vec.fadd_f64x8(p0x0, vec.fmul_f64x8(vnsx, p0z0))
    let v0y: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V0 + ky as usize * 64)
    let p0y0: rec.F64x8 = vec.fsub_f64x8(v0y, voy)
    let p0y: rec.F64x8 = vec.fadd_f64x8(p0y0, vec.fmul_f64x8(vnsy, p0z0))
    let e1_f: rec.F64x8 = tri8_edge(p2x, p0y, p2y, p0x)
    let e2_f: rec.F64x8 = tri8_edge(p0x, p1y, p0y, p1x)
    let z0: rec.Flagx8 = vec.oeq_f64x8_to_flagx8(e0_f, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let z1: rec.Flagx8 = vec.oeq_f64x8_to_flagx8(e1_f, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let z2: rec.Flagx8 = vec.oeq_f64x8_to_flagx8(e2_f, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let zmask: u8 = vec.pack_flagx8(vec.or_flagx8(vec.or_flagx8(z0, z1), z2)) & vm8
    var e0: rec.F64x8 = rec.zero_f64x8()
    var e1: rec.F64x8 = rec.zero_f64x8()
    var e2: rec.F64x8 = rec.zero_f64x8()
    if zmask != 0 {
        let de1_p: usize = dbl_scratch + 64
        let de2_p: usize = dbl_scratch + 128
        codec.write_f64x8(dbl_scratch, e0_f)
        codec.write_f64x8(de1_p, e1_f)
        codec.write_f64x8(de2_p, e2_f)
        tri8_dbl_cold(blk, kx, ky, kz, zmask, vox.lane0, voy.lane0, voz.lane0, vnsx.lane0, vnsy.lane0, dbl_scratch, de1_p, de2_p)
        let de0_n: rec.F64x8 = codec.read_f64x8(dbl_scratch)
        let de1_n: rec.F64x8 = codec.read_f64x8(de1_p)
        let de2_n: rec.F64x8 = codec.read_f64x8(de2_p)
        e0 = de0_n
        e1 = de1_n
        e2 = de2_n
    } else {
        e0 = e0_f
        e1 = e1_f
        e2 = e2_f
    }
    let ge0: rec.Flagx8 = vec.oge_f64x8_to_flagx8(e0, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let ge1: rec.Flagx8 = vec.oge_f64x8_to_flagx8(e1, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let ge2: rec.Flagx8 = vec.oge_f64x8_to_flagx8(e2, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let all_ge: rec.Flagx8 = vec.and_flagx8(vec.and_flagx8(ge0, ge1), ge2)
    let le0: rec.Flagx8 = vec.ole_f64x8_to_flagx8(e0, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let le1: rec.Flagx8 = vec.ole_f64x8_to_flagx8(e1, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let le2: rec.Flagx8 = vec.ole_f64x8_to_flagx8(e2, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let same_s: rec.Flagx8 = vec.or_flagx8(all_ge, vec.and_flagx8(vec.and_flagx8(le0, le1), le2))
    let det_nz: rec.Flagx8 = vec.one_f64x8_to_flagx8(vec.fadd_f64x8(vec.fadd_f64x8(e0, e1), e2), rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let emask: u8 = vec.pack_flagx8(vec.and_flagx8(same_s, det_nz)) & vm8
    if emask == 0 {
        return cur_tm
    }
    codec.write_f64x8(dbl_scratch, e0)
    codec.write_f64x8(dbl_scratch + 64, e1)
    codec.write_f64x8(dbl_scratch + 128, e2)
    let ia_f: i32 = if is_alpha { 64 } else { 0 }
    let em_sh: i32 = emask as i32 << 8
    let new_tm: f64 = tri8_tchk_closest(blk, bi, (kxyz | ia_f) | em_sh, pack, bvh, hit_state, dbl_scratch, vox.lane0, voy.lane0, voz.lane0, vnsx.lane0, vnsy.lane0, sz_s, cur_tm)
    return new_tm
}

fn tri8_test_any(blk: usize, bi: i32, is_alpha: bool, vm8: u8, kxyz: i32, kx: i64, ky: i64, kz: i64, vox: rec.F64x8, voy: rec.F64x8, voz: rec.F64x8, vnsx: rec.F64x8, vnsy: rec.F64x8, sz_s: f64, tmax: f64, pack: usize, bvh: usize, cv_prep: usize, dbl_scratch: usize) -> i32 {
    let v1z: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V1 + kz as usize * 64)
    let p1z0: rec.F64x8 = vec.fsub_f64x8(v1z, voz)
    let v1x: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V1 + kx as usize * 64)
    let p1x0: rec.F64x8 = vec.fsub_f64x8(v1x, vox)
    let p1x: rec.F64x8 = vec.fadd_f64x8(p1x0, vec.fmul_f64x8(vnsx, p1z0))
    let v1y: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V1 + ky as usize * 64)
    let p1y0: rec.F64x8 = vec.fsub_f64x8(v1y, voy)
    let p1y: rec.F64x8 = vec.fadd_f64x8(p1y0, vec.fmul_f64x8(vnsy, p1z0))
    let v2z: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V2 + kz as usize * 64)
    let p2z0: rec.F64x8 = vec.fsub_f64x8(v2z, voz)
    let v2x: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V2 + kx as usize * 64)
    let p2x0: rec.F64x8 = vec.fsub_f64x8(v2x, vox)
    let p2x: rec.F64x8 = vec.fadd_f64x8(p2x0, vec.fmul_f64x8(vnsx, p2z0))
    let v2y: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V2 + ky as usize * 64)
    let p2y0: rec.F64x8 = vec.fsub_f64x8(v2y, voy)
    let p2y: rec.F64x8 = vec.fadd_f64x8(p2y0, vec.fmul_f64x8(vnsy, p2z0))
    let e0_f: rec.F64x8 = tri8_edge(p1x, p2y, p1y, p2x)
    let v0z: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V0 + kz as usize * 64)
    let p0z0: rec.F64x8 = vec.fsub_f64x8(v0z, voz)
    let v0x: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V0 + kx as usize * 64)
    let p0x0: rec.F64x8 = vec.fsub_f64x8(v0x, vox)
    let p0x: rec.F64x8 = vec.fadd_f64x8(p0x0, vec.fmul_f64x8(vnsx, p0z0))
    let v0y: rec.F64x8 = codec.read_f64x8(blk + layout.TRI8_VERTS_V0 + ky as usize * 64)
    let p0y0: rec.F64x8 = vec.fsub_f64x8(v0y, voy)
    let p0y: rec.F64x8 = vec.fadd_f64x8(p0y0, vec.fmul_f64x8(vnsy, p0z0))
    let e1_f: rec.F64x8 = tri8_edge(p2x, p0y, p2y, p0x)
    let e2_f: rec.F64x8 = tri8_edge(p0x, p1y, p0y, p1x)
    let z0: rec.Flagx8 = vec.oeq_f64x8_to_flagx8(e0_f, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let z1: rec.Flagx8 = vec.oeq_f64x8_to_flagx8(e1_f, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let z2: rec.Flagx8 = vec.oeq_f64x8_to_flagx8(e2_f, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let zmask: u8 = vec.pack_flagx8(vec.or_flagx8(vec.or_flagx8(z0, z1), z2)) & vm8
    var e0: rec.F64x8 = rec.zero_f64x8()
    var e1: rec.F64x8 = rec.zero_f64x8()
    var e2: rec.F64x8 = rec.zero_f64x8()
    if zmask != 0 {
        let de1_p: usize = dbl_scratch + 64
        let de2_p: usize = dbl_scratch + 128
        codec.write_f64x8(dbl_scratch, e0_f)
        codec.write_f64x8(de1_p, e1_f)
        codec.write_f64x8(de2_p, e2_f)
        tri8_dbl_cold(blk, kx, ky, kz, zmask, vox.lane0, voy.lane0, voz.lane0, vnsx.lane0, vnsy.lane0, dbl_scratch, de1_p, de2_p)
        let de0_n: rec.F64x8 = codec.read_f64x8(dbl_scratch)
        let de1_n: rec.F64x8 = codec.read_f64x8(de1_p)
        let de2_n: rec.F64x8 = codec.read_f64x8(de2_p)
        e0 = de0_n
        e1 = de1_n
        e2 = de2_n
    } else {
        e0 = e0_f
        e1 = e1_f
        e2 = e2_f
    }
    let ge0: rec.Flagx8 = vec.oge_f64x8_to_flagx8(e0, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let ge1: rec.Flagx8 = vec.oge_f64x8_to_flagx8(e1, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let ge2: rec.Flagx8 = vec.oge_f64x8_to_flagx8(e2, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let all_ge: rec.Flagx8 = vec.and_flagx8(vec.and_flagx8(ge0, ge1), ge2)
    let le0: rec.Flagx8 = vec.ole_f64x8_to_flagx8(e0, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let le1: rec.Flagx8 = vec.ole_f64x8_to_flagx8(e1, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let le2: rec.Flagx8 = vec.ole_f64x8_to_flagx8(e2, rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let same_s: rec.Flagx8 = vec.or_flagx8(all_ge, vec.and_flagx8(vec.and_flagx8(le0, le1), le2))
    let det_nz: rec.Flagx8 = vec.one_f64x8_to_flagx8(vec.fadd_f64x8(vec.fadd_f64x8(e0, e1), e2), rec.F64x8 { lane0: 0.0, lane1: 0.0, lane2: 0.0, lane3: 0.0, lane4: 0.0, lane5: 0.0, lane6: 0.0, lane7: 0.0 })
    let emask: u8 = vec.pack_flagx8(vec.and_flagx8(same_s, det_nz)) & vm8
    if emask == 0 {
        return 0
    }
    codec.write_f64x8(dbl_scratch, e0)
    codec.write_f64x8(dbl_scratch + 64, e1)
    codec.write_f64x8(dbl_scratch + 128, e2)
    let ia_f: i32 = if is_alpha { 64 } else { 0 }
    let em_sh: i32 = emask as i32 << 8
    let h: i32 = tri8_tchk_any(blk, bi, (kxyz | ia_f) | em_sh, pack, bvh, cv_prep, dbl_scratch, vox.lane0, voy.lane0, voz.lane0, vnsx.lane0, vnsy.lane0, sz_s, tmax)
    return h
}

// Deterministic SplitMix64 hash of (ro, rd, tHit) -> uniform float in [0, 1) (pbrt-v4 HashFloat)
fn alpha_hash_u(ro: rec.Vec3f, rd: rec.Vec3f, t: f64) -> f64 {
    let ox: f64 = ro.x + 0.0
    let oy: f64 = ro.y + 0.0
    let oz: f64 = ro.z + 0.0
    let dx: f64 = rd.x + 0.0
    let dy: f64 = rd.y + 0.0
    let dz: f64 = rd.z + 0.0
    let tc: f64 = t + 0.0
    let z0: i64 = mem.f64_bits(ox) as i64
    let z1: i64 = mem.f64_bits(oy) as i64
    let z2: i64 = mem.f64_bits(oz) as i64
    let z3: i64 = mem.f64_bits(dx) as i64
    let z4: i64 = mem.f64_bits(dy) as i64
    let z5: i64 = mem.f64_bits(dz) as i64
    let z6: i64 = mem.f64_bits(tc) as i64
    let w0: i64 = z0 ^ ((z1 ^ (z1 as u64 >> 30 as u64) as i64) * -4658895280553007687)
    let w1: i64 = z2 ^ ((z3 ^ (z3 as u64 >> 27 as u64) as i64) * -7723592293110705685)
    let w2: i64 = z4 ^ ((z5 ^ (z5 as u64 >> 31 as u64) as i64) * -7046029254386353131)
    let h0: i64 = w0 + -7046029254386353131
    let h1: i64 = ((h0 ^ (h0 as u64 >> 30 as u64) as i64) * -4658895280553007687) ^ w1
    let h2: i64 = ((h1 ^ (h1 as u64 >> 27 as u64) as i64) * -7723592293110705685) ^ w2
    let h3: i64 = ((h2 ^ (h2 as u64 >> 30 as u64) as i64) * -4658895280553007687) ^ z6
    let h3c: i64 = (h3 ^ (h3 as u64 >> 27 as u64) as i64) * -7723592293110705685
    let h53: i64 = ((h3c ^ (h3c as u64 >> 31 as u64) as i64) as u64 >> 11 as u64) as i64
    return h53 as u64 as f64 * 1.1102230246251565e-16
}

// Load Vec3f from flat float* array at vertex index idx
fn bvh_load_v3(arr: usize, idx: i32) -> rec.Vec3f {
    let off: i64 = idx as i64 * 3
    let o1: i64 = off + 1
    let o2: i64 = off + 2
    let x: f64 = mem.load_f64(arr + off as usize * 8)
    let y: f64 = mem.load_f64(arr + o1 as usize * 8)
    let z: f64 = mem.load_f64(arr + o2 as usize * 8)
    let v0: rec.Vec3f = rec.Vec3f { x, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, y)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, z)
    return v2
}

// Exact pbrt-v4 watertight Woop-Benthin-Wald scalar ray-triangle raw intersection reusing precomputed TriRayPrep.
// When out_t == null (shadow ray), skips writing out_t/b0/b1/b2 and returns 1 on hit.
fn bvh_tri_intersect_raw_prep(prep: usize, tmax: f64, v0: rec.Vec3f, v1: rec.Vec3f, v2: rec.Vec3f, out_t: usize, out_b0: usize, out_b1: usize, out_b2: usize) -> i32 {
    if !(tmax > 0.0) {
        return 0
    }
    let kx64: i64 = mem.load_i64(prep + layout.TRI_RAY_PREP_KX)
    let ky64: i64 = mem.load_i64(prep + layout.TRI_RAY_PREP_KY)
    let kz64: i64 = mem.load_i64(prep + layout.TRI_RAY_PREP_KZ)
    let kx: i32 = kx64 as i32
    let ky: i32 = ky64 as i32
    let kz: i32 = kz64 as i32
    let ox: f64 = mem.load_f64(prep + layout.TRI_RAY_PREP_OX)
    let oy: f64 = mem.load_f64(prep + layout.TRI_RAY_PREP_OY)
    let oz: f64 = mem.load_f64(prep + layout.TRI_RAY_PREP_OZ)
    let nsx: f64 = mem.load_f64(prep + layout.TRI_RAY_PREP_SX)
    let nsy: f64 = mem.load_f64(prep + layout.TRI_RAY_PREP_SY)
    let sz: f64 = mem.load_f64(prep + layout.TRI_RAY_PREP_SZ)
    let v0x: f64 = v3_axis(v0, kx)
    let v0y: f64 = v3_axis(v0, ky)
    let v0z: f64 = v3_axis(v0, kz)
    let v1x: f64 = v3_axis(v1, kx)
    let v1y: f64 = v3_axis(v1, ky)
    let v1z: f64 = v3_axis(v1, kz)
    let v2x: f64 = v3_axis(v2, kx)
    let v2y: f64 = v3_axis(v2, ky)
    let v2z: f64 = v3_axis(v2, kz)
    let p0x0: f64 = v0x - ox
    let p0y0: f64 = v0y - oy
    let p0z0: f64 = v0z - oz
    let p1x0: f64 = v1x - ox
    let p1y0: f64 = v1y - oy
    let p1z0: f64 = v1z - oz
    let p2x0: f64 = v2x - ox
    let p2y0: f64 = v2y - oy
    let p2z0: f64 = v2z - oz
    let p0x: f64 = p0x0 + (nsx * p0z0)
    let p0y: f64 = p0y0 + (nsy * p0z0)
    let p1x: f64 = p1x0 + (nsx * p1z0)
    let p1y: f64 = p1y0 + (nsy * p1z0)
    let p2x: f64 = p2x0 + (nsx * p2z0)
    let p2y: f64 = p2y0 + (nsy * p2z0)
    let e0_f: f64 = float_bits.diff_of_products(p1x, p2y, p1y, p2x)
    let e1_f: f64 = float_bits.diff_of_products(p2x, p0y, p2y, p0x)
    let e2_f: f64 = float_bits.diff_of_products(p0x, p1y, p0y, p1x)
    let z0: bool = e0_f == 0.0
    let z1: bool = e1_f == 0.0
    let z2: bool = e2_f == 0.0
    var e0: f64 = 0.0
    var e1: f64 = 0.0
    var e2: f64 = 0.0
    if (z0 || z1) || z2 {
        let d0x: f64 = p0x
        let d0y: f64 = p0y
        let d1x: f64 = p1x
        let d1y: f64 = p1y
        let d2x: f64 = p2x
        let d2y: f64 = p2y
        let e0_d: f64 = float_bits.diff_of_products(d1x, d2y, d1y, d2x)
        let e1_d: f64 = float_bits.diff_of_products(d2x, d0y, d2y, d0x)
        let e2_d: f64 = float_bits.diff_of_products(d0x, d1y, d0y, d1x)
        let e0_fb: f64 = e0_d
        let e1_fb: f64 = e1_d
        let e2_fb: f64 = e2_d
        e0 = e0_fb
        e1 = e1_fb
        e2 = e2_fb
    } else {
        e0 = e0_f
        e1 = e1_f
        e2 = e2_f
    }
    let lt0: bool = e0 < 0.0
    let lt1: bool = e1 < 0.0
    let lt2: bool = e2 < 0.0
    let gt0: bool = e0 > 0.0
    let gt1: bool = e1 > 0.0
    let gt2: bool = e2 > 0.0
    let any_lt: bool = (lt0 || lt1) || lt2
    if any_lt && ((gt0 || gt1) || gt2) {
        return 0
    }
    let det: f64 = (e0 + e1) + e2
    if !(det < 0.0 || det > 0.0) {
        return 0
    }
    let p0z: f64 = sz * p0z0
    let p1z: f64 = sz * p1z0
    let p2z: f64 = sz * p2z0
    let ts0: f64 = e0 * p0z
    let ts1: f64 = ts0 + (e1 * p1z)
    let t_scaled: f64 = ts1 + (e2 * p2z)
    let det_pos: bool = det > 0.0
    let dt_max: f64 = tmax * det
    let bad_p0: bool = !(t_scaled > 0.0)
    let bad_p: bool = bad_p0 || !(t_scaled <= dt_max)
    let bad_n0: bool = !(t_scaled < 0.0)
    let bad_t: bool = if det_pos { bad_p } else { bad_n0 || !(t_scaled >= dt_max) }
    if bad_t {
        return 0
    }
    let inv_det: f64 = 1.0 / det
    let t: f64 = t_scaled * inv_det
    let dt_ok: bool = tri_check_deltat(t, inv_det, p0x, p0y, p0z, p1x, p1y, p1z, p2x, p2y, p2z, e0, e1, e2)
    if !dt_ok {
        return 0
    }
    if out_t == 0 {
        return 1
    }
    let b0: f64 = e0 * inv_det
    let b1: f64 = e1 * inv_det
    let b2: f64 = e2 * inv_det
    mem.store_f64(out_t, t)
    mem.store_f64(out_b0, b0)
    mem.store_f64(out_b1, b1)
    mem.store_f64(out_b2, b2)
    return 1
}

// Raw mesh triangle test (for non-alpha triangles in mixed generic leaves, reusing precomputed TriRayPrep.)
fn bvh_tri_intersect_mesh(mesh: usize, tri_idx: i32, prep: usize, tmax: f64, out_t: usize, out_b0: usize, out_b1: usize, out_b2: usize) -> i32 {
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let Idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(Idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(Idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(Idx + o2 as usize * 4)
    let v0: rec.Vec3f = bvh_load_v3(P, i0)
    let v1: rec.Vec3f = bvh_load_v3(P, i1)
    let v2: rec.Vec3f = bvh_load_v3(P, i2)
    let ok_value: i32 = bvh_tri_intersect_raw_prep(prep, tmax, v0, v1, v2, out_t, out_b0, out_b1, out_b2)
    return ok_value
}

// Fast Pre-SI Alpha-Cutout triangle test for mixed generic leaves (reuses precomputed TriRayPrep.)
fn tri_alpha_intersect_raw(mesh: usize, tri_idx: i32, prep: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64, textures: usize, alpha_tid: i32, out_t: usize, out_b0: usize, out_b1: usize, out_b2: usize) -> i32 {
    let t_a: usize = mem.stack(8, 8)
    let b0_a: usize = mem.stack(8, 8)
    let b1_a: usize = mem.stack(8, 8)
    let b2_a: usize = mem.stack(8, 8)
    let P: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
    let Idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
    let o0: i64 = tri_idx as i64 * 3
    let o1: i64 = o0 + 1
    let o2: i64 = o0 + 2
    let i0: i32 = mem.load_i32(Idx + o0 as usize * 4)
    let i1: i32 = mem.load_i32(Idx + o1 as usize * 4)
    let i2: i32 = mem.load_i32(Idx + o2 as usize * 4)
    let v0: rec.Vec3f = bvh_load_v3(P, i0)
    let v1: rec.Vec3f = bvh_load_v3(P, i1)
    let v2: rec.Vec3f = bvh_load_v3(P, i2)
    let hit: i32 = bvh_tri_intersect_raw_prep(prep, tmax, v0, v1, v2, t_a, b0_a, b1_a, b2_a)
    if hit == 0 {
        return 0
    }
    let t: f64 = mem.load_f64(t_a)
    let b0: f64 = mem.load_f64(b0_a)
    let b1: f64 = mem.load_f64(b1_a)
    let b2: f64 = mem.load_f64(b2_a)
    let UV: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_UV)
    var uv: rec.Vec2f = rec.zero_vec2f()
    if UV != 0 {
        let u0o: i64 = i0 as i64 << 1
        let v0o: i64 = u0o | 1
        let u1o: i64 = i1 as i64 << 1
        let v1o: i64 = u1o | 1
        let u2o: i64 = i2 as i64 << 1
        let v2o: i64 = u2o | 1
        let u0: f64 = mem.load_f64(UV + u0o as usize * 8)
        let v0u: f64 = mem.load_f64(UV + v0o as usize * 8)
        let u1: f64 = mem.load_f64(UV + u1o as usize * 8)
        let v1u: f64 = mem.load_f64(UV + v1o as usize * 8)
        let u2: f64 = mem.load_f64(UV + u2o as usize * 8)
        let v2u: f64 = mem.load_f64(UV + v2o as usize * 8)
        let uu0: f64 = b0 * u0
        let uu1: f64 = uu0 + (b1 * u1)
        let uu: f64 = uu1 + (b2 * u2)
        let vv0: f64 = b0 * v0u
        let vv1: f64 = vv0 + (b1 * v1u)
        let vv: f64 = vv1 + (b2 * v2u)
        let uva: rec.Vec2f = rec.Vec2f { x: uu, y: 0.0 }
        let uv_i: rec.Vec2f = vec.with_vec2f_1(uva, vv)
        uv = uv_i
    } else {
        let duva: rec.Vec2f = rec.Vec2f { x: b1 + b2, y: 0.0 }
        let uv_d: rec.Vec2f = vec.with_vec2f_1(duva, b2)
        uv = uv_d
    }
    let tk_p: usize = textures + alpha_tid as i64 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_KIND
    let tkind: i32 = mem.load_i32(tk_p)
    var a: f64 = 0.0
    if tkind >= 2 {
        let v0x: f64 = v0.x
        let v0y: f64 = v0.y
        let v0z: f64 = v0.z
        let v1x: f64 = v1.x
        let v1y: f64 = v1.y
        let v1z: f64 = v1.z
        let v2x: f64 = v2.x
        let v2y: f64 = v2.y
        let v2z: f64 = v2.z
        let px0: f64 = b0 * v0x
        let px1: f64 = px0 + (b1 * v1x)
        let px: f64 = px1 + (b2 * v2x)
        let py0: f64 = b0 * v0y
        let py1: f64 = py0 + (b1 * v1y)
        let py: f64 = py1 + (b2 * v2y)
        let pz0: f64 = b0 * v0z
        let pz1: f64 = pz0 + (b1 * v1z)
        let pz: f64 = pz1 + (b2 * v2z)
        let ph0: rec.Vec3f = rec.Vec3f { x: px, y: 0.0, z: 0.0 }
        let ph1: rec.Vec3f = vec.with_vec3f_1(ph0, py)
        let pHit: rec.Vec3f = vec.with_vec3f_2(ph1, pz)
        let e1x: f64 = v1x - v0x
        let e1y: f64 = v1y - v0y
        let e1z: f64 = v1z - v0z
        let e2x: f64 = v2x - v0x
        let e2y: f64 = v2y - v0y
        let e2z: f64 = v2z - v0z
        let crxa: f64 = e1y * e2z
        let crx: f64 = crxa - (e1z * e2y)
        let crya: f64 = e1z * e2x
        let cry: f64 = crya - (e1x * e2z)
        let crza: f64 = e1x * e2y
        let crz: f64 = crza - (e1y * e2x)
        let cr0: rec.Vec3f = rec.Vec3f { x: crx, y: 0.0, z: 0.0 }
        let cr1: rec.Vec3f = vec.with_vec3f_1(cr0, cry)
        let cr: rec.Vec3f = vec.with_vec3f_2(cr1, crz)
        let gn0: rec.Vec3f = linalg_shims.vec3_normalize(cr)
        let gn_neg: rec.Vec3f = linalg_shims.vec3_neg(gn0)
        let rev: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
        let gn: rec.Vec3f = if (rev & 1) != 0 { gn_neg } else { gn0 }
        let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
        var ns_fin: rec.Vec3f = rec.zero_vec3f()
        if N != 0 {
            let n0: rec.Vec3f = bvh_load_v3(N, i0)
            let n1: rec.Vec3f = bvh_load_v3(N, i1)
            let n2: rec.Vec3f = bvh_load_v3(N, i2)
            let nx0: f64 = b0 * n0.x
            let nx1: f64 = nx0 + (b1 * n1.x)
            let nx: f64 = nx1 + (b2 * n2.x)
            let ny0: f64 = b0 * n0.y
            let ny1: f64 = ny0 + (b1 * n1.y)
            let ny: f64 = ny1 + (b2 * n2.y)
            let nz0: f64 = b0 * n0.z
            let nz1: f64 = nz0 + (b1 * n1.z)
            let nz: f64 = nz1 + (b2 * n2.z)
            let nl0: f64 = nx * nx
            let nl1: f64 = nl0 + (ny * ny)
            let nl_ok: bool = (nl1 + (nz * nz)) > 0.0
            let nv0: rec.Vec3f = rec.Vec3f { x: nx, y: 0.0, z: 0.0 }
            let nv1: rec.Vec3f = vec.with_vec3f_1(nv0, ny)
            let nv: rec.Vec3f = vec.with_vec3f_2(nv1, nz)
            let nn: rec.Vec3f = linalg_shims.vec3_normalize(nv)
            let ns_c: rec.Vec3f = if nl_ok { nn } else { gn }
            ns_fin = ns_c
        } else {
            ns_fin = gn
        }
        let a_proc: f64 = materials.eval_texture_float_full(textures, alpha_tid, 1.0, pHit, tri_idx, uv, ns_fin)
        a = a_proc
    } else {
        let a_fast: f64 = materials.eval_texture_float_full(textures, alpha_tid, 1.0, rec.zero_vec3f(), tri_idx, uv, rec.zero_vec3f())
        a = a_fast
    }
    if a < 1.0 {
        if a <= 0.0 {
            return 0
        }
        let u: f64 = alpha_hash_u(ro, rd, t)
        if u > a {
            return 0
        }
    }
    if out_t == 0 {
        return 1
    }
    mem.store_f64(out_t, t)
    mem.store_f64(out_b0, b0)
    mem.store_f64(out_b1, b1)
    mem.store_f64(out_b2, b2)
    return 1
}

fn eval_alpha_lane(alane: usize, blk: usize, hl: i32, meshes: usize, textures: usize, ro_p: usize, rd_p: usize, t_val: f64, b0: f64, b1: f64, b2: f64) -> bool {
    let tri_idx: i32 = mem.load_i32(alane + layout.ALPHA_LANE_TRI_IDX)
    let alpha_tid: i32 = mem.load_i32(alane + layout.ALPHA_LANE_ALPHA_TID)
    let u0: f64 = mem.load_f64(alane + layout.ALPHA_LANE_U0)
    let v0u: f64 = mem.load_f64(alane + layout.ALPHA_LANE_V0)
    let u1: f64 = mem.load_f64(alane + layout.ALPHA_LANE_U1)
    let v1u: f64 = mem.load_f64(alane + layout.ALPHA_LANE_V1)
    let u2: f64 = mem.load_f64(alane + layout.ALPHA_LANE_U2)
    let v2u: f64 = mem.load_f64(alane + layout.ALPHA_LANE_V2)
    let uu0: f64 = b0 * u0
    let uu1: f64 = uu0 + (b1 * u1)
    let uu: f64 = uu1 + (b2 * u2)
    let vv0: f64 = b0 * v0u
    let vv1: f64 = vv0 + (b1 * v1u)
    let vv: f64 = vv1 + (b2 * v2u)
    let uva: rec.Vec2f = rec.Vec2f { x: uu, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(uva, vv)
    let tk_p: usize = textures + alpha_tid as i64 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_KIND
    let tkind: i32 = mem.load_i32(tk_p)
    var a: f64 = 0.0
    if tkind >= 2 {
        let hl64: i64 = hl as u32 as i64
        let v0x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + hl64 as usize * 8)
        let v0y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + 64 + hl64 as usize * 8)
        let v0z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V0 + 128 + hl64 as usize * 8)
        let v1x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + hl64 as usize * 8)
        let v1y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + 64 + hl64 as usize * 8)
        let v1z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V1 + 128 + hl64 as usize * 8)
        let v2x: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + hl64 as usize * 8)
        let v2y: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + 64 + hl64 as usize * 8)
        let v2z: f64 = mem.load_f64(blk + layout.TRI8_VERTS_V2 + 128 + hl64 as usize * 8)
        let px0: f64 = b0 * v0x
        let px1: f64 = px0 + (b1 * v1x)
        let px: f64 = px1 + (b2 * v2x)
        let py0: f64 = b0 * v0y
        let py1: f64 = py0 + (b1 * v1y)
        let py: f64 = py1 + (b2 * v2y)
        let pz0: f64 = b0 * v0z
        let pz1: f64 = pz0 + (b1 * v1z)
        let pz: f64 = pz1 + (b2 * v2z)
        let ph0: rec.Vec3f = rec.Vec3f { x: px, y: 0.0, z: 0.0 }
        let ph1: rec.Vec3f = vec.with_vec3f_1(ph0, py)
        let pHit: rec.Vec3f = vec.with_vec3f_2(ph1, pz)
        let e1x: f64 = v1x - v0x
        let e1y: f64 = v1y - v0y
        let e1z: f64 = v1z - v0z
        let e2x: f64 = v2x - v0x
        let e2y: f64 = v2y - v0y
        let e2z: f64 = v2z - v0z
        let crxa: f64 = e1y * e2z
        let crx: f64 = crxa - (e1z * e2y)
        let crya: f64 = e1z * e2x
        let cry: f64 = crya - (e1x * e2z)
        let crza: f64 = e1x * e2y
        let crz: f64 = crza - (e1y * e2x)
        let cr0: rec.Vec3f = rec.Vec3f { x: crx, y: 0.0, z: 0.0 }
        let cr1: rec.Vec3f = vec.with_vec3f_1(cr0, cry)
        let cr: rec.Vec3f = vec.with_vec3f_2(cr1, crz)
        let gn0: rec.Vec3f = linalg_shims.vec3_normalize(cr)
        let gn_neg: rec.Vec3f = linalg_shims.vec3_neg(gn0)
        let mid: i32 = mem.load_i32(alane + layout.ALPHA_LANE_MESH_ID)
        let mesh: usize = meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
        let rev: i32 = mem.load_i32(mesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
        let gn: rec.Vec3f = if (rev & 1) != 0 { gn_neg } else { gn0 }
        let N: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
        var ns_fin: rec.Vec3f = rec.zero_vec3f()
        if N != 0 {
            let Idx: usize = mem.load_usize(mesh + layout.PBRT_TRI_MESH_INDICES)
            let o0: i64 = tri_idx as i64 * 3
            let o1: i64 = o0 + 1
            let o2: i64 = o0 + 2
            let i0: i32 = mem.load_i32(Idx + o0 as usize * 4)
            let i1: i32 = mem.load_i32(Idx + o1 as usize * 4)
            let i2: i32 = mem.load_i32(Idx + o2 as usize * 4)
            let n0: rec.Vec3f = bvh_load_v3(N, i0)
            let n1: rec.Vec3f = bvh_load_v3(N, i1)
            let n2: rec.Vec3f = bvh_load_v3(N, i2)
            let nx0: f64 = b0 * n0.x
            let nx1: f64 = nx0 + (b1 * n1.x)
            let nx: f64 = nx1 + (b2 * n2.x)
            let ny0: f64 = b0 * n0.y
            let ny1: f64 = ny0 + (b1 * n1.y)
            let ny: f64 = ny1 + (b2 * n2.y)
            let nz0: f64 = b0 * n0.z
            let nz1: f64 = nz0 + (b1 * n1.z)
            let nz: f64 = nz1 + (b2 * n2.z)
            let nl0: f64 = nx * nx
            let nl1: f64 = nl0 + (ny * ny)
            let nl_ok: bool = (nl1 + (nz * nz)) > 0.0
            let nv0: rec.Vec3f = rec.Vec3f { x: nx, y: 0.0, z: 0.0 }
            let nv1: rec.Vec3f = vec.with_vec3f_1(nv0, ny)
            let nv: rec.Vec3f = vec.with_vec3f_2(nv1, nz)
            let nn: rec.Vec3f = linalg_shims.vec3_normalize(nv)
            let ns_c: rec.Vec3f = if nl_ok { nn } else { gn }
            ns_fin = ns_c
        } else {
            ns_fin = gn
        }
        let a_proc: f64 = materials.eval_texture_float_full(textures, alpha_tid, 1.0, pHit, tri_idx, uv, ns_fin)
        a = a_proc
    } else {
        let a_fast: f64 = materials.eval_texture_float_full(textures, alpha_tid, 1.0, rec.zero_vec3f(), tri_idx, uv, rec.zero_vec3f())
        a = a_fast
    }
    if !(a < 1.0) {
        return true
    }
    if a <= 0.0 {
        return false
    }
    let ro: rec.Vec3f = codec.read_vec3f(ro_p)
    let rd: rec.Vec3f = codec.read_vec3f(rd_p)
    let u: f64 = alpha_hash_u(ro, rd, t_val)
    return !(u > a)
}

// Closest-hit traversal into an instanced prototype BLAS
fn inst_intersect(inst: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64, out_si: usize) -> i32 {
    let inst_o: usize = mem.stack(layout.VEC3F_SIZE, 16)
    let inst_d: usize = mem.stack(layout.VEC3F_SIZE, 16)
    let inst_max: usize = mem.stack(8, 8)
    let tmp_si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 8)
    let proto: usize = mem.load_usize(inst + layout.PBRT_INSTANCE_PROTOTYPE_BVH)
    if proto == 0 {
        return 0
    }
    let xf_p: usize = inst + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT
    let m_p: usize = xf_p + layout.TRANSFORM_MATRIX
    linalg_shims.mat4_apply_ray_tmax(xf_p + layout.TRANSFORM_INVERSE, ro, rd, tmax, inst_o, inst_d, inst_max)
    let ro_obj: rec.Vec3f = codec.read_vec3f(inst_o)
    let rd_obj: rec.Vec3f = codec.read_vec3f(inst_d)
    let tmax_obj: f64 = mem.load_f64(inst_max)
    let pnodes: usize = mem.load_usize(proto + layout.PBRT_BVH_NODES)
    let pn_nodes: i32 = mem.load_i32(proto + layout.PBRT_BVH_N_NODES)
    let p_is_m8: bool = pn_nodes < 0
    var hit: i32 = 0
    if p_is_m8 && (pnodes != 0) {
        let hit_f: i32 = mbvh8_intersect(proto, pnodes, ro_obj, rd_obj, tmax_obj, tmp_si)
        hit = hit_f
    } else {
        let hit_g: i32 = bvh_intersect(proto, ro_obj, rd_obj, tmax_obj, tmp_si)
        hit = hit_g
    }
    if hit == 0 {
        return 0
    }
    mem.copy(out_si, tmp_si, layout.SURFACE_INTERACTION_SIZE as i64 as usize)
    let p_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_P)
    let pe_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_ERROR)
    let n_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_NORMAL)
    let ns_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let dpdu_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_DPDU)
    let dpdv_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_DPDV)
    let bounds: rec.Vec3fVec3fResult = shapes.transform_hit_bounds(m_p, p_obj, pe_obj)
    let wo_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_WO)
    let wo_raw: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, wo_obj)
    let wo_w: rec.Vec3f = linalg_shims.shading_normalize(wo_raw)
    let nw0: rec.Vec3f = linalg_shims.xform_apply_normal(xf_p, n_obj)
    let n_w: rec.Vec3f = linalg_shims.shading_normalize(nw0)
    let nsw0: rec.Vec3f = linalg_shims.xform_apply_normal(xf_p, ns_obj)
    let ns_w0: rec.Vec3f = linalg_shims.shading_normalize(nsw0)
    let ndot: f64 = linalg_shims.vec3_dot(ns_w0, n_w)
    let ns_bad: bool = ndot < 0.0
    let ns_w0_neg: rec.Vec3f = linalg_shims.vec3_neg(ns_w0)
    let ns_w: rec.Vec3f = if ns_bad { ns_w0_neg } else { ns_w0 }
    let dpdu_w: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, dpdu_obj)
    let dpdv_w: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, dpdv_obj)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_P, bounds.a)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_ERROR, bounds.b)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_WO, wo_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_NORMAL, n_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_NORMAL, ns_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDU, dpdu_w)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_DPDV, dpdv_w)
    let ss_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let ts_obj: rec.Vec3f = codec.read_vec3f(tmp_si + layout.SURFACE_INTERACTION_SHADING_DPDV)
    let ss_world: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, ss_obj)
    let ts_world: rec.Vec3f = linalg_shims.mat4_apply_vec(m_p, ts_obj)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDU, ss_world)
    codec.write_vec3f(out_si + layout.SURFACE_INTERACTION_SHADING_DPDV, ts_world)
    let op15: usize = out_si + layout.SURFACE_INTERACTION_DNDU
    let op16: usize = out_si + layout.SURFACE_INTERACTION_DNDV
    let du_obj: rec.Vec3f = codec.read_vec3f(op15)
    let dv_obj: rec.Vec3f = codec.read_vec3f(op16)
    let du_w: rec.Vec3f = linalg_shims.xform_apply_normal(xf_p, du_obj)
    let dv_w: rec.Vec3f = linalg_shims.xform_apply_normal(xf_p, dv_obj)
    codec.write_vec3f(op15, du_w)
    codec.write_vec3f(op16, dv_w)
    return 1
}

// Shadow any-hit traversal into an instanced prototype BLAS
fn inst_intersect_p(inst: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let inst_o: usize = mem.stack(layout.VEC3F_SIZE, 16)
    let inst_d: usize = mem.stack(layout.VEC3F_SIZE, 16)
    let inst_max: usize = mem.stack(8, 8)
    let proto: usize = mem.load_usize(inst + layout.PBRT_INSTANCE_PROTOTYPE_BVH)
    if proto == 0 {
        return 0
    }
    let minv_p: usize = (inst + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT) + layout.TRANSFORM_INVERSE
    linalg_shims.mat4_apply_ray_tmax(minv_p, ro, rd, tmax, inst_o, inst_d, inst_max)
    let ro_obj: rec.Vec3f = codec.read_vec3f(inst_o)
    let rd_obj: rec.Vec3f = codec.read_vec3f(inst_d)
    let tmax_obj: f64 = mem.load_f64(inst_max)
    let pnodes: usize = mem.load_usize(proto + layout.PBRT_BVH_NODES)
    let pn_nodes: i32 = mem.load_i32(proto + layout.PBRT_BVH_N_NODES)
    let p_is_m8: bool = pn_nodes < 0
    if p_is_m8 && (pnodes != 0) {
        let hit_f: i32 = mbvh8_intersect_p(proto, pnodes, ro_obj, rd_obj, tmax_obj)
        return hit_f
    }
    let hit_g: i32 = bvh_intersect_p(proto, ro_obj, rd_obj, tmax_obj)
    return hit_g
}

fn bvh_lerpf(t: f64, a: f64, b: f64) -> f64 {
    let r_a: f64 = (1.0 - t) * a
    return r_a + (t * b)
}

fn bvh_v3_lerp(t: f64, a: rec.Vec3f, b: rec.Vec3f) -> rec.Vec3f {
    let rx: f64 = bvh_lerpf(t, a.x, b.x)
    let ry: f64 = bvh_lerpf(t, a.y, b.y)
    let rz: f64 = bvh_lerpf(t, a.z, b.z)
    let v0: rec.Vec3f = rec.Vec3f { x: rx, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, ry)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, rz)
    return v2
}

// Evaluate alpha texture for a candidate HotBLP hit (t_val, u_hit, v_hit)
fn eval_blp_alpha(hbp: usize, shapes_2: usize, textures: usize, ro: rec.Vec3f, rd: rec.Vec3f, t_val: f64, u_hit: f64, v_hit: f64) -> bool {
    let sid: i32 = mem.load_i32(hbp + layout.HOT_BLP_SHAPE_ID)
    let alpha_tid: i32 = mem.load_i32(hbp + layout.HOT_BLP_ALPHA_TEX_ID)
    let face_idx: i32 = mem.load_i32(hbp + layout.HOT_BLP_FACE_INDEX)
    let flags: i32 = mem.load_i32(hbp + layout.HOT_BLP_FLAGS)
    var st: rec.Vec2f = rec.zero_vec2f()
    var bpd_cached: usize = 0
    if (flags & 1) != 0 {
        let sh_ep_u: usize = shapes_2 + sid as i64 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA
        let bpd_u: usize = mem.load_usize(sh_ep_u)
        let uv00: rec.Vec2f = codec.read_vec2f(bpd_u + layout.BILINEAR_PATCH_DATA_UV00)
        let uv01: rec.Vec2f = codec.read_vec2f(bpd_u + layout.BILINEAR_PATCH_DATA_UV01)
        let uv10: rec.Vec2f = codec.read_vec2f(bpd_u + layout.BILINEAR_PATCH_DATA_UV10)
        let uv11: rec.Vec2f = codec.read_vec2f(bpd_u + layout.BILINEAR_PATCH_DATA_UV11)
        let uu0: f64 = bvh_lerpf(u_hit, uv00.x, uv10.x)
        let uu1: f64 = bvh_lerpf(u_hit, uv01.x, uv11.x)
        let uf_i: f64 = bvh_lerpf(v_hit, uu0, uu1)
        let vv0: f64 = bvh_lerpf(u_hit, uv00.y, uv10.y)
        let vv1: f64 = bvh_lerpf(u_hit, uv01.y, uv11.y)
        let vf_i: f64 = bvh_lerpf(v_hit, vv0, vv1)
        let uvi0: rec.Vec2f = rec.Vec2f { x: uf_i, y: 0.0 }
        let uvi: rec.Vec2f = vec.with_vec2f_1(uvi0, vf_i)
        st = uvi
        bpd_cached = bpd_u
    } else {
        let uvd0: rec.Vec2f = rec.Vec2f { x: u_hit, y: 0.0 }
        let uvd: rec.Vec2f = vec.with_vec2f_1(uvd0, v_hit)
        st = uvd
        bpd_cached = 0
    }
    let tk_p: usize = textures + alpha_tid as i64 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_KIND
    let tkind: i32 = mem.load_i32(tk_p)
    var a: f64 = 0.0
    if tkind >= 2 {
        let p00: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P00)
        let p10: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P10)
        let p01: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P01)
        let p11: rec.Vec3f = codec.read_vec3f(hbp + layout.HOT_BLP_P11)
        let pu0: rec.Vec3f = bvh_v3_lerp(u_hit, p00, p10)
        let pu1: rec.Vec3f = bvh_v3_lerp(u_hit, p01, p11)
        let pHit: rec.Vec3f = bvh_v3_lerp(v_hit, pu0, pu1)
        let e10: rec.Vec3f = linalg_shims.vec3_sub(p10, p00)
        let e11: rec.Vec3f = linalg_shims.vec3_sub(p11, p01)
        let dpdu: rec.Vec3f = bvh_v3_lerp(v_hit, e10, e11)
        let e01: rec.Vec3f = linalg_shims.vec3_sub(p01, p00)
        let e11b: rec.Vec3f = linalg_shims.vec3_sub(p11, p10)
        let dpdv: rec.Vec3f = bvh_v3_lerp(u_hit, e01, e11b)
        let nc: rec.Vec3f = linalg_shims.vec3_cross(dpdu, dpdv)
        let ng0: rec.Vec3f = linalg_shims.vec3_normalize(nc)
        let ng_neg: rec.Vec3f = linalg_shims.vec3_neg(ng0)
        let ng: rec.Vec3f = if (flags & 2) != 0 { ng_neg } else { ng0 }
        var ns_fin: rec.Vec3f = rec.zero_vec3f()
        if (flags & 4) != 0 {
            var bpd_n: usize = 0
            if bpd_cached == 0 {
                let sh_ep_n: usize = shapes_2 + sid as i64 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA
                let bpd_nl: usize = mem.load_usize(sh_ep_n)
                bpd_n = bpd_nl
            } else {
                bpd_n = bpd_cached
            }
            let n00: rec.Vec3f = codec.read_vec3f(bpd_n + layout.BILINEAR_PATCH_DATA_N00)
            let n01: rec.Vec3f = codec.read_vec3f(bpd_n + layout.BILINEAR_PATCH_DATA_N01)
            let n10: rec.Vec3f = codec.read_vec3f(bpd_n + layout.BILINEAR_PATCH_DATA_N10)
            let n11: rec.Vec3f = codec.read_vec3f(bpd_n + layout.BILINEAR_PATCH_DATA_N11)
            let nu0: rec.Vec3f = bvh_v3_lerp(u_hit, n00, n10)
            let nu1: rec.Vec3f = bvh_v3_lerp(u_hit, n01, n11)
            let ns0: rec.Vec3f = bvh_v3_lerp(v_hit, nu0, nu1)
            let ns1: rec.Vec3f = linalg_shims.vec3_normalize(ns0)
            let ns_ff: rec.Vec3f = linalg_shims.vec3_face_forward(ns1, ng)
            ns_fin = ns_ff
        } else {
            ns_fin = ng
        }
        let a_proc: f64 = materials.eval_texture_float_full(textures, alpha_tid, 1.0, pHit, face_idx, st, ns_fin)
        a = a_proc
    } else {
        let a_fast: f64 = materials.eval_texture_float_full(textures, alpha_tid, 1.0, rec.zero_vec3f(), face_idx, st, rec.zero_vec3f())
        a = a_fast
    }
    if !(a < 1.0) {
        return true
    }
    if a <= 0.0 {
        return false
    }
    let u_h: f64 = alpha_hash_u(ro, rd, t_val)
    return !(u_h > a)
}

fn mbvh8_leaf_ext_cold(cur_idx: i32, cur_meta: i32, bvh: usize, pack: usize, prep: usize, hit_state: usize, out_si: usize) {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let tmp_t: usize = mem.stack(8, 8)
    let tmp_b0: usize = mem.stack(8, 8)
    let tmp_b1: usize = mem.stack(8, 8)
    let tmp_b2: usize = mem.stack(8, 8)
    let tmp_s: usize = mem.stack(8, 8)
    let tmp_v: usize = mem.stack(8, 8)
    let tmp_hw: usize = mem.stack(8, 8)
    let tmp_nh: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let tmp_t2: usize = mem.stack(16, 8)
    let tmp_u2: usize = mem.stack(16, 8)
    let tmp_v2: usize = mem.stack(16, 8)
    let tmp_hbp: usize = mem.stack(layout.HOT_BLP_SIZE, 8)
    let ro: rec.Vec3f = codec.read_vec3f(hit_state + layout.MBVH8_HIT_STATE_RO)
    let rd: rec.Vec3f = codec.read_vec3f(hit_state + layout.MBVH8_HIT_STATE_RD)
    if cur_meta >= 49152 {
        let hot_curves: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_CURVES)
        let curves_h: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
        let hc_end: i32 = cur_idx + (cur_meta - 49152)
        let hc_last: i32 = hc_end - 1
        let hs_tmp_h: usize = hit_state + layout.MBVH8_HIT_STATE_TMAX
        var hi: i32 = cur_idx
        loop {
            let hi1: i32 = hi + 1
            let pf1_p: usize = hot_curves + (if hi1 < hc_last { hi1 } else { hc_last }) as i64 as usize * layout.HOT_CURVE_SIZE
            let hi2: i32 = hi + 2
            let pf2_p: usize = hot_curves + (if hi2 < hc_last { hi2 } else { hc_last }) as i64 as usize * layout.HOT_CURVE_SIZE
            let hcp: usize = hot_curves + hi as i64 as usize * layout.HOT_CURVE_SIZE
            let hctm: f64 = mem.load_f64(hs_tmp_h)
            let hch: i32 = curves.curve_intersect_hot(hcp, curves_h, ro, rd, hctm, tmp_t, tmp_s, tmp_v, tmp_hw, tmp_nh)
            if hch != 0 {
                let ht: f64 = mem.load_f64(tmp_t)
                let hs: f64 = mem.load_f64(tmp_s)
                let hv: f64 = mem.load_f64(tmp_v)
                let hhw: f64 = mem.load_f64(tmp_hw)
                let hnh: rec.Vec3f = codec.read_vec3f(tmp_nh)
                let hcid: i32 = mem.load_i32(hcp)
                mem.store_f64(hs_tmp_h, ht)
                mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_KIND, 2)
                mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_HIT, 1)
                mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID, hcid)
                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S, hs)
                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V, hv)
                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_HW, hhw)
                codec.write_vec3f(hit_state + layout.MBVH8_HIT_STATE_WIN_NHIT, hnh)
            }
            if !(hi1 < hc_end) {
                break
            }
            hi = hi1
        }
        return
    }
    if cur_meta >= 40960 {
        let hot_blps: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_BLPS)
        let textures_b: usize = mem.load_usize(pack + layout.MBVH8_PACK_TEXTURES)
        let shapes_b: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
        let has_tex_b: bool = textures_b != 0
        let blp_end: i32 = cur_idx + (cur_meta - 40960)
        let blp_last: i32 = blp_end - 1
        let hs_tmp_b: usize = hit_state + layout.MBVH8_HIT_STATE_TMAX
        let hs_wk_b: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_KIND
        let hs_hit_b: usize = hit_state + layout.MBVH8_HIT_STATE_HIT
        let hs_sid_b: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_CID
        let hs_bu_b: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_S
        let hs_bv_b: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_V
        var bi: i32 = cur_idx
        loop {
            let bi1: i32 = bi + 1
            let bpf_p: usize = hot_blps + (if bi1 < blp_last { bi1 } else { blp_last }) as i64 as usize * layout.HOT_BLP_SIZE
            let hbp: usize = hot_blps + bi as i64 as usize * layout.HOT_BLP_SIZE
            let btm: f64 = mem.load_f64(hs_tmp_b)
            let nh_b: i32 = shapes_ext.blp_intersect_hot(hbp, ro, rd, btm, tmp_t2, tmp_u2, tmp_v2)
            if nh_b > 0 {
                var visit_blp_accept: bool = false
                let bat_id: i32 = mem.load_i32(hbp + layout.HOT_BLP_ALPHA_TEX_ID)
                var acc_bt: f64 = 0.0
                var acc_bu: f64 = 0.0
                var acc_bv: f64 = 0.0
                if (bat_id >= 0) && has_tex_b {
                    var bk: i32 = 0
                    var exit_blp_alpha_loop: i32 = 0
                    loop {
                        let bk64: i64 = bk as i64
                        let btk: f64 = mem.load_f64(tmp_t2 + bk64 as usize * 8)
                        let buk: f64 = mem.load_f64(tmp_u2 + bk64 as usize * 8)
                        let bvk: f64 = mem.load_f64(tmp_v2 + bk64 as usize * 8)
                        let ba_pass: bool = eval_blp_alpha(hbp, shapes_b, textures_b, ro, rd, btk, buk, bvk)
                        if ba_pass {
                            acc_bt = btk
                            acc_bu = buk
                            acc_bv = bvk
                            exit_blp_alpha_loop = 0
                            break
                        }
                        let bk1: i32 = bk + 1
                        if bk1 < nh_b {
                            bk = bk1
                            continue
                        }
                        exit_blp_alpha_loop = 1
                        break
                    }
                    if exit_blp_alpha_loop == 0 {
                        visit_blp_accept = true
                    }
                } else {
                    let bt0: f64 = mem.load_f64(tmp_t2)
                    let bu0: f64 = mem.load_f64(tmp_u2)
                    let bv0: f64 = mem.load_f64(tmp_v2)
                    acc_bt = bt0
                    acc_bu = bu0
                    acc_bv = bv0
                    visit_blp_accept = true
                }
                if visit_blp_accept {
                    let bsid: i32 = mem.load_i32(hbp + layout.HOT_BLP_SHAPE_ID)
                    mem.store_f64(hs_tmp_b, acc_bt)
                    mem.store_i32(hs_wk_b, 3)
                    mem.store_i32(hs_hit_b, 1)
                    mem.store_i32(hs_sid_b, bsid)
                    mem.store_f64(hs_bu_b, acc_bu)
                    mem.store_f64(hs_bv_b, acc_bv)
                }
            }
            if !(bi1 < blp_end) {
                break
            }
            bi = bi1
        }
        return
    }
    let instances: usize = mem.load_usize(pack + layout.MBVH8_PACK_INSTANCES)
    let n_instances: i32 = mem.load_i32(pack + layout.MBVH8_PACK_N_INSTANCES)
    let textures_g: usize = mem.load_usize(pack + layout.MBVH8_PACK_TEXTURES)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let meshes: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let shapes_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let curves_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
    let gend: i32 = cur_idx + (cur_meta - 32768)
    let hs_tmp_g: usize = hit_state + layout.MBVH8_HIT_STATE_TMAX
    let hs_wk_g: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_KIND
    let hs_hit_g: usize = hit_state + layout.MBVH8_HIT_STATE_HIT
    var gi: i32 = cur_idx
    loop {
        let gpref: usize = prims + gi as i64 as usize * layout.BVH_PRIM_REF_SIZE
        let gmid: i32 = mem.load_i32(gpref + layout.BVH_PRIM_REF_MESH_ID)
        let gtid: i32 = mem.load_i32(gpref + layout.BVH_PRIM_REF_TRIANGLE_ID)
        let gtm: f64 = mem.load_f64(hs_tmp_g)
        if gmid >= 0 {
            var visit_g_hit_tri: bool = false
            let gmesh: usize = meshes + gmid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
            let gf8: i32 = mem.load_i32(gmesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
            let g_atid: i32 = (gf8 as u32 >> 1 as u32) as i32 - 1
            let g_has_at: bool = g_atid >= 0
            if g_has_at && (textures_g != 0) {
                let gta_ok: i32 = tri_alpha_intersect_raw(gmesh, gtid, prep, ro, rd, gtm, textures_g, g_atid, tmp_t, tmp_b0, tmp_b1, tmp_b2)
                if gta_ok != 0 {
                    visit_g_hit_tri = true
                }
            } else {
                let gt_ok: i32 = bvh_tri_intersect_mesh(gmesh, gtid, prep, gtm, tmp_t, tmp_b0, tmp_b1, tmp_b2)
                if gt_ok != 0 {
                    visit_g_hit_tri = true
                }
            }
            if visit_g_hit_tri {
                let gtt: f64 = mem.load_f64(tmp_t)
                let gtb0: f64 = mem.load_f64(tmp_b0)
                let gtb1: f64 = mem.load_f64(tmp_b1)
                let gtb2: f64 = mem.load_f64(tmp_b2)
                mem.store_f64(hs_tmp_g, gtt)
                mem.store_i32(hs_wk_g, 1)
                mem.store_i32(hs_hit_g, 1)
                mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_MID, gmid)
                mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_TID, gtid)
                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B0, gtb0)
                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B1, gtb1)
                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B2, gtb2)
            }
        } else {
            var visit_g_hit_si: bool = false
            let gis_sh: bool = gmid == -1
            let gtid64: i64 = gtid as i64
            if gis_sh {
                var visit_g_sh_std: bool = false
                let gshp: usize = shapes_2 + gtid64 as usize * layout.PBRT_SHAPE_SIZE
                let gsh_k: i32 = mem.load_i32(gshp + layout.PBRT_SHAPE_KIND)
                if gsh_k == 3 {
                    let gsh_11: i32 = mem.load_i32(gshp + layout.PBRT_SHAPE_REVERSE_ORIENT)
                    let gsh_ex: usize = mem.load_usize(gshp + layout.PBRT_SHAPE_EXTRA)
                    let gsh_ha0: bool = (gsh_11 as u32 >> 1 as u32) as i32 != 0
                    let gsh_ha1: bool = textures_g != 0
                    let gsh_ha2: bool = gsh_ex != 0
                    if (gsh_ha0 && gsh_ha1) && gsh_ha2 {
                        shapes_ext.blp_pack_hot(gshp, gtid, 1, tmp_hbp)
                        let gb_nh: i32 = shapes_ext.blp_intersect_hot(tmp_hbp, ro, rd, gtm, tmp_t2, tmp_u2, tmp_v2)
                        if gb_nh > 0 {
                            var gbk: i32 = 0
                            var gbt: f64 = 0.0
                            var gbu: f64 = 0.0
                            var gbv: f64 = 0.0
                            var exit_gb_aloop: i32 = 0
                            loop {
                                let gbk64: i64 = gbk as i64
                                gbt = mem.load_f64(tmp_t2 + gbk64 as usize * 8)
                                gbu = mem.load_f64(tmp_u2 + gbk64 as usize * 8)
                                gbv = mem.load_f64(tmp_v2 + gbk64 as usize * 8)
                                let gba_ok: bool = eval_blp_alpha(tmp_hbp, shapes_2, textures_g, ro, rd, gbt, gbu, gbv)
                                if gba_ok {
                                    exit_gb_aloop = 0
                                    break
                                }
                                let gbk1: i32 = gbk + 1
                                if gbk1 < gb_nh {
                                    gbk = gbk1
                                    continue
                                }
                                exit_gb_aloop = 1
                                break
                            }
                            if exit_gb_aloop == 0 {
                                mem.store_f64(hs_tmp_g, gbt)
                                mem.store_i32(hs_wk_g, 3)
                                mem.store_i32(hs_hit_g, 1)
                                mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID, gtid)
                                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S, gbu)
                                mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V, gbv)
                            }
                        }
                    } else {
                        visit_g_sh_std = true
                    }
                } else {
                    visit_g_sh_std = true
                }
                if visit_g_sh_std {
                    let gs_ok: i32 = shapes.shape_intersect(gshp, gtid, ro, rd, gtm, out_si)
                    if gs_ok != 0 {
                        visit_g_hit_si = true
                    }
                }
            } else {
                if gmid == -2 {
                    let gcvp: usize = curves.curve_resolve(curves_2, gtid64, resolved_curve)
                    let gc_ok: i32 = curves.curve_intersect_raw(gcvp, ro, rd, gtm, tmp_t, tmp_s, tmp_v, tmp_hw, tmp_nh)
                    if gc_ok != 0 {
                        let gct: f64 = mem.load_f64(tmp_t)
                        let gcs: f64 = mem.load_f64(tmp_s)
                        let gcv: f64 = mem.load_f64(tmp_v)
                        let gchw: f64 = mem.load_f64(tmp_hw)
                        let gcnh: rec.Vec3f = codec.read_vec3f(tmp_nh)
                        mem.store_f64(hs_tmp_g, gct)
                        mem.store_i32(hs_wk_g, 2)
                        mem.store_i32(hs_hit_g, 1)
                        mem.store_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID, gtid)
                        mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S, gcs)
                        mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V, gcv)
                        mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_HW, gchw)
                        codec.write_vec3f(hit_state + layout.MBVH8_HIT_STATE_WIN_NHIT, gcnh)
                    }
                } else {
                    let gis_in0: bool = gmid == -3
                    let gis_in1: bool = instances != 0
                    let gis_in2: bool = gtid >= 0
                    let gis_in3: bool = gtid < n_instances
                    let gis_ia: bool = gis_in0 && gis_in1
                    if gis_ia && (gis_in2 && gis_in3) {
                        let gi_ok: i32 = inst_intersect(instances + gtid64 as usize * layout.PBRT_INSTANCE_SIZE, ro, rd, gtm, out_si)
                        if gi_ok != 0 {
                            visit_g_hit_si = true
                        }
                    }
                }
            }
            if visit_g_hit_si {
                let gnew_t: f64 = mem.load_f64(out_si + layout.SURFACE_INTERACTION_T)
                mem.store_f64(hs_tmp_g, gnew_t)
                mem.store_i32(hs_wk_g, 0)
                mem.store_i32(hs_hit_g, 1)
            }
        }
        let gi1: i32 = gi + 1
        if !(gi1 < gend) {
            break
        }
        gi = gi1
    }
}

// Outlined cold shadow leaf dispatcher (HotCurve+Prefetch, HotBLP+Prefetch, Generic Leaves)
fn mbvh8_leaf_ext_p_cold(cur_idx: i32, cur_meta: i32, bvh: usize, pack: usize, prep: usize, tmax: f64, cv_prep: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let tmp_t2: usize = mem.stack(16, 8)
    let tmp_u2: usize = mem.stack(16, 8)
    let tmp_v2: usize = mem.stack(16, 8)
    let tmp_hbp: usize = mem.stack(layout.HOT_BLP_SIZE, 8)
    let ro: rec.Vec3f = codec.read_vec3f(cv_prep + layout.CURVE_RAY_PREP_ORIGIN)
    let rd: rec.Vec3f = codec.read_vec3f(cv_prep + layout.CURVE_RAY_PREP_RAY_DIRECTION)
    if cur_meta >= 49152 {
        let hot_curves: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_CURVES)
        let curves_h: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
        let hc_end: i32 = cur_idx + (cur_meta - 49152)
        let hc_last: i32 = hc_end - 1
        var hi: i32 = cur_idx
        var exit_hc_loop: i32 = 0
        loop {
            let hi1: i32 = hi + 1
            let pf1_p: usize = hot_curves + (if hi1 < hc_last { hi1 } else { hc_last }) as i64 as usize * layout.HOT_CURVE_SIZE
            let hi2: i32 = hi + 2
            let pf2_p: usize = hot_curves + (if hi2 < hc_last { hi2 } else { hc_last }) as i64 as usize * layout.HOT_CURVE_SIZE
            let hch: i32 = curves.curve_intersect_hot(hot_curves + hi as i64 as usize * layout.HOT_CURVE_SIZE, curves_h, ro, rd, tmax, 0, 0, 0, 0, 0)
            if hch != 0 {
                exit_hc_loop = 0
                break
            }
            if hi1 < hc_end {
                hi = hi1
                continue
            }
            exit_hc_loop = 1
            break
        }
        return (exit_hc_loop == 0) as i32
    }
    if cur_meta >= 40960 {
        let hot_blps: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_BLPS)
        let textures_b: usize = mem.load_usize(pack + layout.MBVH8_PACK_TEXTURES)
        let shapes_b: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
        let has_tex_b: bool = textures_b != 0
        let blp_end: i32 = cur_idx + (cur_meta - 40960)
        let blp_last: i32 = blp_end - 1
        var bi: i32 = cur_idx
        var exit_blp_loop: i32 = 0
        loop {
            let bi1: i32 = bi + 1
            let bpf_p: usize = hot_blps + (if bi1 < blp_last { bi1 } else { blp_last }) as i64 as usize * layout.HOT_BLP_SIZE
            let hbp: usize = hot_blps + bi as i64 as usize * layout.HOT_BLP_SIZE
            let nh_b: i32 = shapes_ext.blp_intersect_hot(hbp, ro, rd, tmax, tmp_t2, tmp_u2, tmp_v2)
            if nh_b > 0 {
                let bat_id: i32 = mem.load_i32(hbp + layout.HOT_BLP_ALPHA_TEX_ID)
                if !((bat_id >= 0) && has_tex_b) {
                    exit_blp_loop = 0
                    break
                }
                var bk: i32 = 0
                var exit_blp_alpha_loop: i32 = 0
                loop {
                    let bk64: i64 = bk as i64
                    let btk: f64 = mem.load_f64(tmp_t2 + bk64 as usize * 8)
                    let buk: f64 = mem.load_f64(tmp_u2 + bk64 as usize * 8)
                    let bvk: f64 = mem.load_f64(tmp_v2 + bk64 as usize * 8)
                    let ba_pass: bool = eval_blp_alpha(hbp, shapes_b, textures_b, ro, rd, btk, buk, bvk)
                    if ba_pass {
                        exit_blp_alpha_loop = 0
                        break
                    }
                    let bk1: i32 = bk + 1
                    if bk1 < nh_b {
                        bk = bk1
                        continue
                    }
                    exit_blp_alpha_loop = 1
                    break
                }
                if exit_blp_alpha_loop == 0 {
                    exit_blp_loop = 0
                    break
                }
            }
            if bi1 < blp_end {
                bi = bi1
                continue
            }
            exit_blp_loop = 1
            break
        }
        return (exit_blp_loop == 0) as i32
    }
    let instances: usize = mem.load_usize(pack + layout.MBVH8_PACK_INSTANCES)
    let n_instances: i32 = mem.load_i32(pack + layout.MBVH8_PACK_N_INSTANCES)
    let textures_g: usize = mem.load_usize(pack + layout.MBVH8_PACK_TEXTURES)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let meshes: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let shapes_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let curves_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
    let gend: i32 = cur_idx + (cur_meta - 32768)
    var gi: i32 = cur_idx
    var exit_gen_loop: i32 = 0
    loop {
        var visit_g_chk: bool = false
        let gpref: usize = prims + gi as i64 as usize * layout.BVH_PRIM_REF_SIZE
        let gmid: i32 = mem.load_i32(gpref + layout.BVH_PRIM_REF_MESH_ID)
        let gtid: i32 = mem.load_i32(gpref + layout.BVH_PRIM_REF_TRIANGLE_ID)
        var gok: i32 = 0
        if gmid >= 0 {
            let gmesh: usize = meshes + gmid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
            let gf8: i32 = mem.load_i32(gmesh + layout.PBRT_TRI_MESH_REVERSE_ORIENT)
            let g_atid: i32 = (gf8 as u32 >> 1 as u32) as i32 - 1
            let g_has_at: bool = g_atid >= 0
            if g_has_at && (textures_g != 0) {
                let gta_ok: i32 = tri_alpha_intersect_raw(gmesh, gtid, prep, ro, rd, tmax, textures_g, g_atid, 0, 0, 0, 0)
                gok = gta_ok
                visit_g_chk = true
            } else {
                let gt_ok: i32 = bvh_tri_intersect_mesh(gmesh, gtid, prep, tmax, 0, 0, 0, 0)
                gok = gt_ok
                visit_g_chk = true
            }
        } else {
            let gis_sh: bool = gmid == -1
            let gtid64: i64 = gtid as i64
            if gis_sh {
                var visit_g_sh_std: bool = false
                let gshp: usize = shapes_2 + gtid64 as usize * layout.PBRT_SHAPE_SIZE
                let gsh_k: i32 = mem.load_i32(gshp + layout.PBRT_SHAPE_KIND)
                if gsh_k == 3 {
                    let gsh_11: i32 = mem.load_i32(gshp + layout.PBRT_SHAPE_REVERSE_ORIENT)
                    let gsh_ex: usize = mem.load_usize(gshp + layout.PBRT_SHAPE_EXTRA)
                    let gsh_ha0: bool = (gsh_11 as u32 >> 1 as u32) as i32 != 0
                    let gsh_ha1: bool = textures_g != 0
                    let gsh_ha2: bool = gsh_ex != 0
                    if (gsh_ha0 && gsh_ha1) && gsh_ha2 {
                        shapes_ext.blp_pack_hot(gshp, gtid, 1, tmp_hbp)
                        let gb_nh: i32 = shapes_ext.blp_intersect_hot(tmp_hbp, ro, rd, tmax, tmp_t2, tmp_u2, tmp_v2)
                        if gb_nh > 0 {
                            var gbk: i32 = 0
                            var exit_gb_aloop: i32 = 0
                            loop {
                                let gbk64: i64 = gbk as i64
                                let gbt: f64 = mem.load_f64(tmp_t2 + gbk64 as usize * 8)
                                let gbu: f64 = mem.load_f64(tmp_u2 + gbk64 as usize * 8)
                                let gbv: f64 = mem.load_f64(tmp_v2 + gbk64 as usize * 8)
                                let gba_ok: bool = eval_blp_alpha(tmp_hbp, shapes_2, textures_g, ro, rd, gbt, gbu, gbv)
                                if gba_ok {
                                    exit_gb_aloop = 0
                                    break
                                }
                                let gbk1: i32 = gbk + 1
                                if gbk1 < gb_nh {
                                    gbk = gbk1
                                    continue
                                }
                                exit_gb_aloop = 1
                                break
                            }
                            if exit_gb_aloop == 0 {
                                exit_gen_loop = 0
                                break
                            }
                        }
                    } else {
                        visit_g_sh_std = true
                    }
                } else {
                    visit_g_sh_std = true
                }
                if visit_g_sh_std {
                    let gs_ok: i32 = shapes.shape_intersect_p(gshp, ro, rd, tmax)
                    gok = gs_ok
                    visit_g_chk = true
                }
            } else {
                if gmid == -2 {
                    let gcvp: usize = curves.curve_resolve(curves_2, gtid64, resolved_curve)
                    let gc_ok: i32 = curves.curve_intersect_raw(gcvp, ro, rd, tmax, 0, 0, 0, 0, 0)
                    gok = gc_ok
                    visit_g_chk = true
                } else {
                    let gis_in0: bool = gmid == -3
                    let gis_in1: bool = instances != 0
                    let gis_in2: bool = gtid >= 0
                    let gis_in3: bool = gtid < n_instances
                    let gis_ia: bool = gis_in0 && gis_in1
                    if gis_ia && (gis_in2 && gis_in3) {
                        let gi_ok: i32 = inst_intersect_p(instances + gtid64 as usize * layout.PBRT_INSTANCE_SIZE, ro, rd, tmax)
                        gok = gi_ok
                        visit_g_chk = true
                    } else {
                        gok = 0
                        visit_g_chk = true
                    }
                }
            }
        }
        if visit_g_chk {
            if gok != 0 {
                exit_gen_loop = 0
                break
            }
        }
        let gi1: i32 = gi + 1
        if gi1 < gend {
            gi = gi1
            continue
        }
        exit_gen_loop = 1
        break
    }
    return (exit_gen_loop == 0) as i32
}

// Only the inline array has capacity 128. Each doubling owns an lml buffer.
fn mbvh8_stack_release(base: usize, cap: i64) {
    if cap == 128 {
        return
    }
    ffi.lml_free(base)
}

fn mbvh8_stack_grow(old: usize, cap: i64, sp: i64, stride: i64) -> usize {
    let new: usize = ffi.lml_alloc((cap << 1) * stride)
    if new == 0 {
        mbvh8_stack_release(old, cap)
        args_log.error_exit(mem.literal("Out of memory growing MBVH8 traversal stack"))
        return 0
    }
    mem.copy(new, old, (sp * stride) as usize)
    mbvh8_stack_release(old, cap)
    return new
}

// Reserve once per multi-hit node before any specialized push sequence.
// The pointer and capacity slots stay local to the inlined traversal.
fn mbvh8_stack_reserve(base_p: usize, cap_p: usize, sp: i64, stride: i64) -> usize {
    let base: usize = mem.load_usize(base_p)
    let cap: i64 = mem.load_i64(cap_p)
    if !((sp + 8) as u64 > cap as u64) {
        return base
    }
    let new: usize = mbvh8_stack_grow(base, cap, sp, stride)
    let next: i64 = cap << 1
    mem.store_usize(base_p, new)
    mem.store_i64(cap_p, next)
    return new
}

fn materialize_tri(bvh: usize, pack: usize, hit_state: usize, rd: rec.Vec3f, t: f64, out_si: usize) {
    let meshes_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let wmid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_MID)
    let wtid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_TID)
    let wb0: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B0)
    let wb1: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B1)
    let wb2: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_B2)
    let wmesh: usize = meshes_fin + wmid as i64 as usize * layout.PBRT_TRI_MESH_SIZE
    let positions: usize = mem.load_usize(wmesh + layout.PBRT_TRI_MESH_POSITIONS)
    var lane_p0x: usize = 0
    if positions == 0 {
        let id: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WINNING)
        let lane: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_LANE)
        let alpha: bool = id < 0
        let bi: i32 = if alpha { id ^ - 1 } else { id }
        let blocks_p: usize = if alpha { pack + layout.MBVH8_PACK_ALPHA_VERTS } else { pack + layout.MBVH8_PACK_TRI8_VERTS }
        let blocks_value: usize = mem.load_usize(blocks_p)
        let p0x: usize = blocks_value + bi as usize * layout.TRI8_VERTS_SIZE + layout.TRI8_VERTS_V0 + lane as usize * 8
        lane_p0x = p0x
    } else {
        lane_p0x = 0
    }
    shapes.tri_fill_si_lane(wmesh, wmid, wtid, rd, t, wb0, wb1, wb2, out_si, lane_p0x)
}

fn mbvh8_intersect_tri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f64, out_si: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let stack_p: usize = mem.stack(8, 8)
    let cap_p: usize = mem.stack(8, 8)
    let inline_stk: usize = mem.stack(2048, 16)
    let t0_arr: usize = mem.stack(64, 32)
    let sort_l: usize = mem.stack(32, 16)
    let sort_t: usize = mem.stack(64, 16)
    let tri_prep: usize = mem.stack(layout.TRI_RAY_PREP_SIZE, 64)
    let hit_state: usize = mem.stack(layout.MBVH8_HIT_STATE_SIZE, 16)
    let dbl_scratch: usize = mem.stack(192, 64)
    mem.store_usize(stack_p, inline_stk)
    mem.store_i64(cap_p, 128)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let tri8_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_TRI8_VERTS)
    let hot_curves: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_CURVES)
    let alpha_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_VERTS)
    let hot_blps: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_BLPS)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let rox: f64 = ro.x
    let roy: f64 = ro.y
    let roz: f64 = ro.z
    let dx: f64 = rd.x
    let dy: f64 = rd.y
    let dz: f64 = rd.z
    let ax: f64 = ffi.fabs_f64(dx)
    let ay: f64 = ffi.fabs_f64(dy)
    let az: f64 = ffi.fabs_f64(dz)
    let x_gt_y: bool = ax > ay
    let x_gt_z: bool = ax > az
    let y_gt_z: bool = ay > az
    let kz_x: i32 = if x_gt_z { 0 } else { 2 }
    let kz32: i32 = if x_gt_y { kz_x } else { if y_gt_z { 1 } else { 2 } }
    let kx0: i32 = kz32 + 1
    let kx_f: i32 = if kx0 == 3 { 0 } else { kx0 }
    let ky0: i32 = kx_f + 1
    let ky_f: i32 = if ky0 == 3 { 0 } else { ky0 }
    let ky_sh: i32 = ky_f << 2
    let kz_sh: i32 = kz32 << 4
    let kxyz: i32 = (kx_f | ky_sh) | kz_sh
    let rdx_t: f64 = v3_axis(rd, kx_f)
    let rdy_t: f64 = v3_axis(rd, ky_f)
    let rdz_t: f64 = v3_axis(rd, kz32)
    let ox_t: f64 = v3_axis(ro, kx_f)
    let oy_t: f64 = v3_axis(ro, ky_f)
    let oz_t: f64 = v3_axis(ro, kz32)
    let dv0: rec.F64x4 = rec.F64x4 { x: dx, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, dy)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, dz)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, rdz_t)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let idx: f64 = inv_raw.x
    let idy: f64 = inv_raw.y
    let idz: f64 = inv_raw.z
    let sz_s: f64 = inv_raw.w
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let sx_t: f64 = rdx_t / rdz_t
    let sy_t: f64 = rdy_t / rdz_t
    let nsx_t: f64 = -sx_t
    let nsy_t: f64 = -sy_t
    let kx: i64 = kx_f as u32 as i64
    let ky: i64 = ky_f as u32 as i64
    let kz: i64 = kz32 as u32 as i64
    let vox: rec.F64x8 = splat8(ox_t)
    let voy: rec.F64x8 = splat8(oy_t)
    let voz: rec.F64x8 = splat8(oz_t)
    let vnsx: rec.F64x8 = splat8(nsx_t)
    let vnsy: rec.F64x8 = splat8(nsy_t)
    if prims != 0 {
        let vsz_c: rec.F64x8 = splat8(sz_s)
        store_tri_prep(tri_prep, kx, ky, kz, vox, voy, voz, vnsx, vnsy, vsz_c)
    }
    let aidx: f64 = ffi.fabs_f64(idx)
    let aidy: f64 = ffi.fabs_f64(idy)
    let aidz: f64 = ffi.fabs_f64(idz)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: rox, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, roy)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, roz)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let hs_tm_p: usize = hit_state + layout.MBVH8_HIT_STATE_TMAX
    let hs_wk_p: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_KIND
    let hs_ht_p: usize = hit_state + layout.MBVH8_HIT_STATE_HIT
    let hs_rl_p: usize = hit_state + layout.MBVH8_HIT_STATE_C_RL
    let hs_ro_p: usize = hit_state + layout.MBVH8_HIT_STATE_RO
    let hs_rd_p: usize = hit_state + layout.MBVH8_HIT_STATE_RD
    mem.store_i32(hs_wk_p, 0)
    mem.store_i32(hs_ht_p, 0)
    var cur_idx: i32 = 0
    var cur_meta: i32 = 1
    var sp: i64 = 0
    var cur_tm: f64 = tmax_in
    var hs_ray_init: bool = false
    var pop_cur_tm: f64 = 0.0
    loop {
        var psp: i64 = 0
        var pop_ray_init: bool = false
        if cur_meta == 1 {
            let mnode: usize = mbvh_nodes + cur_idx as i64 as usize * layout.MBVH8_NODE_SIZE
            let sr: rec.SlabRes = mbvh8_slab_test(mnode, is_aa, ro4, inv_d4, cur_tm)
            let mask: u8 = sr.mask
            let slab_t0: rec.F64x8 = sr.t_near
            if mask != 0 {
                let cnt: u8 = ffi.ctpop_i8(mask)
                var next_idx: i32 = 0
                var next_meta: i32 = 0
                var sp_after: i64 = 0
                if cnt == 1 {
                    let l0_1: u8 = ffi.cttz_i8(mask, true)
                    let l0_64: i64 = l0_1 as i64
                    let c0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + l0_64 as usize * 4)
                    let c0_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + l0_64 as usize * 2)
                    let c0_m: i32 = c0_m16 as u16 as i32
                    next_idx = c0_i
                    next_meta = c0_m
                    sp_after = sp
                } else {
                    let stk: usize = mbvh8_stack_reserve(stack_p, cap_p, sp, layout.MBVH8_STACK_ENTRY_SIZE as i64)
                    codec.write_f64x8(t0_arr, slab_t0)
                    if cnt == 2 {
                        let la8: u8 = ffi.cttz_i8(mask, true)
                        let lb8: u8 = ffi.cttz_i8(mask & (mask - 1), true)
                        let la: i64 = la8 as i64
                        let lb: i64 = lb8 as i64
                        let ta: f64 = mem.load_f64(t0_arr + la as usize * 8)
                        let tb: f64 = mem.load_f64(t0_arr + lb as usize * 8)
                        let a_far: bool = ta > tb
                        let near_l: i64 = if a_far { lb } else { la }
                        let far_l: i64 = if a_far { la } else { lb }
                        let far_t: f64 = if a_far { ta } else { tb }
                        let cn_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + near_l as usize * 4)
                        let cn_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + near_l as usize * 2)
                        let cn_m: i32 = cn_m16 as u16 as i32
                        let cf_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + far_l as usize * 4)
                        let cf_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + far_l as usize * 2)
                        let cf_m: i32 = cf_m16 as u16 as i32
                        if cn_m == 1 {
                            let cn_np: usize = mbvh_nodes + cn_i as i64 as usize * layout.MBVH8_NODE_SIZE
                        } else {
                            if cn_m < 32768 {
                                let cn_va: usize = if cn_m >= 16384 { alpha_verts } else { tri8_verts }
                                let cn_vp: usize = cn_va + cn_i as i64 as usize * layout.TRI8_VERTS_SIZE
                            }
                        }
                        let se2: usize = stk + sp as usize * layout.MBVH8_STACK_ENTRY_SIZE
                        mem.store_i32(se2 + layout.MBVH8_STACK_ENTRY_INDEX, cf_i)
                        mem.store_i32(se2 + layout.MBVH8_STACK_ENTRY_METADATA, cf_m)
                        mem.store_f64(se2 + layout.MBVH8_STACK_ENTRY_FAR_T, far_t)
                        let sp_p2: i64 = sp + 1
                        next_idx = cn_i
                        next_meta = cn_m
                        sp_after = sp_p2
                    } else {
                        if cnt == 3 {
                            let h3_l0_8: u8 = ffi.cttz_i8(mask, true)
                            let h3_r1: u8 = mask & (mask - 1)
                            let h3_l1_8: u8 = ffi.cttz_i8(h3_r1, true)
                            let h3_l2_8: u8 = ffi.cttz_i8(h3_r1 & (h3_r1 - 1), true)
                            let h3_l0: i64 = h3_l0_8 as i64
                            let h3_l1: i64 = h3_l1_8 as i64
                            let h3_l2: i64 = h3_l2_8 as i64
                            let h3_t0: f64 = mem.load_f64(t0_arr + h3_l0 as usize * 8)
                            let h3_t1: f64 = mem.load_f64(t0_arr + h3_l1 as usize * 8)
                            let h3_t2: f64 = mem.load_f64(t0_arr + h3_l2 as usize * 8)
                            let h3_b0: i64 = mem.f64_bits(h3_t0) as i64
                            let h3_b1: i64 = mem.f64_bits(h3_t1) as i64
                            let h3_b2: i64 = mem.f64_bits(h3_t2) as i64
                            let h3_s0: rec.WideKey = vec.shl_key(rec.WideKey { lo: h3_b0, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                            let h3_s1: rec.WideKey = vec.shl_key(rec.WideKey { lo: h3_b1, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                            let h3_s2: rec.WideKey = vec.shl_key(rec.WideKey { lo: h3_b2, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                            let h3_k0: rec.WideKey = vec.or_key(h3_s0, rec.WideKey { lo: h3_l0, hi: 0 })
                            let h3_k1: rec.WideKey = vec.or_key(h3_s1, rec.WideKey { lo: h3_l1, hi: 0 })
                            let h3_k2: rec.WideKey = vec.or_key(h3_s2, rec.WideKey { lo: h3_l2, hi: 0 })
                            let h3_a0: rec.WideKey = vec.umin_key(h3_k0, h3_k1)
                            let h3_a1: rec.WideKey = vec.umax_key(h3_k0, h3_k1)
                            let h3_b1k: rec.WideKey = vec.umin_key(h3_a1, h3_k2)
                            let h3_sk2: rec.WideKey = vec.umax_key(h3_a1, h3_k2)
                            let h3_sk0: rec.WideKey = vec.umin_key(h3_a0, h3_b1k)
                            let h3_sk1: rec.WideKey = vec.umax_key(h3_a0, h3_b1k)
                            let h3_nlw: rec.WideKey = vec.and_key(h3_sk0, rec.WideKey { lo: 7, hi: 0 })
                            let h3_mlw: rec.WideKey = vec.and_key(h3_sk1, rec.WideKey { lo: 7, hi: 0 })
                            let h3_flw: rec.WideKey = vec.and_key(h3_sk2, rec.WideKey { lo: 7, hi: 0 })
                            let h3_nl: i64 = h3_nlw.lo
                            let h3_ml: i64 = h3_mlw.lo
                            let h3_fl: i64 = h3_flw.lo
                            let h3_mt: f64 = mem.f64_from_bits((vec.lshr_key(h3_sk1, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                            let h3_ft: f64 = mem.f64_from_bits((vec.lshr_key(h3_sk2, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                            let n3_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h3_nl as usize * 4)
                            let n3_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h3_nl as usize * 2)
                            let n3_m: i32 = n3_m16 as u16 as i32
                            if n3_m == 1 {
                                let n3_np: usize = mbvh_nodes + n3_i as i64 as usize * layout.MBVH8_NODE_SIZE
                            } else {
                                if n3_m < 32768 {
                                    let n3_va: usize = if n3_m >= 16384 { alpha_verts } else { tri8_verts }
                                    let n3_vp: usize = n3_va + n3_i as i64 as usize * layout.TRI8_VERTS_SIZE
                                }
                            }
                            let f3_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h3_fl as usize * 4)
                            let f3_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h3_fl as usize * 2)
                            let m3_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h3_ml as usize * 4)
                            let m3_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h3_ml as usize * 2)
                            let sp3_1: i64 = sp + 1
                            let se3_0: usize = stk + sp as usize * layout.MBVH8_STACK_ENTRY_SIZE
                            mem.store_i32(se3_0 + layout.MBVH8_STACK_ENTRY_INDEX, f3_i)
                            mem.store_i32(se3_0 + layout.MBVH8_STACK_ENTRY_METADATA, f3_m16 as u16 as i32)
                            mem.store_f64(se3_0 + layout.MBVH8_STACK_ENTRY_FAR_T, h3_ft)
                            let se3_1: usize = stk + sp3_1 as usize * layout.MBVH8_STACK_ENTRY_SIZE
                            mem.store_i32(se3_1 + layout.MBVH8_STACK_ENTRY_INDEX, m3_i)
                            mem.store_i32(se3_1 + layout.MBVH8_STACK_ENTRY_METADATA, m3_m16 as u16 as i32)
                            mem.store_f64(se3_1 + layout.MBVH8_STACK_ENTRY_FAR_T, h3_mt)
                            let sp_p3: i64 = sp + 2
                            next_idx = n3_i
                            next_meta = n3_m
                            sp_after = sp_p3
                        } else {
                            if cnt == 4 {
                                let h4_l0_8: u8 = ffi.cttz_i8(mask, true)
                                let h4_r1: u8 = mask & (mask - 1)
                                let h4_l1_8: u8 = ffi.cttz_i8(h4_r1, true)
                                let h4_r2: u8 = h4_r1 & (h4_r1 - 1)
                                let h4_l2_8: u8 = ffi.cttz_i8(h4_r2, true)
                                let h4_l3_8: u8 = ffi.cttz_i8(h4_r2 & (h4_r2 - 1), true)
                                let h4_l0: i64 = h4_l0_8 as i64
                                let h4_l1: i64 = h4_l1_8 as i64
                                let h4_l2: i64 = h4_l2_8 as i64
                                let h4_l3: i64 = h4_l3_8 as i64
                                let h4_t0: f64 = mem.load_f64(t0_arr + h4_l0 as usize * 8)
                                let h4_t1: f64 = mem.load_f64(t0_arr + h4_l1 as usize * 8)
                                let h4_t2: f64 = mem.load_f64(t0_arr + h4_l2 as usize * 8)
                                let h4_t3: f64 = mem.load_f64(t0_arr + h4_l3 as usize * 8)
                                let h4_b0: i64 = mem.f64_bits(h4_t0) as i64
                                let h4_b1: i64 = mem.f64_bits(h4_t1) as i64
                                let h4_b2: i64 = mem.f64_bits(h4_t2) as i64
                                let h4_b3: i64 = mem.f64_bits(h4_t3) as i64
                                let h4_s0: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b0, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_s1: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b1, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_s2: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b2, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_s3: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b3, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_k0: rec.WideKey = vec.or_key(h4_s0, rec.WideKey { lo: h4_l0, hi: 0 })
                                let h4_k1: rec.WideKey = vec.or_key(h4_s1, rec.WideKey { lo: h4_l1, hi: 0 })
                                let h4_k2: rec.WideKey = vec.or_key(h4_s2, rec.WideKey { lo: h4_l2, hi: 0 })
                                let h4_k3: rec.WideKey = vec.or_key(h4_s3, rec.WideKey { lo: h4_l3, hi: 0 })
                                let h4_a0: rec.WideKey = vec.umin_key(h4_k0, h4_k1)
                                let h4_a1: rec.WideKey = vec.umax_key(h4_k0, h4_k1)
                                let h4_a2: rec.WideKey = vec.umin_key(h4_k2, h4_k3)
                                let h4_a3: rec.WideKey = vec.umax_key(h4_k2, h4_k3)
                                let h4_sk0: rec.WideKey = vec.umin_key(h4_a0, h4_a2)
                                let h4_c2: rec.WideKey = vec.umax_key(h4_a0, h4_a2)
                                let h4_c1: rec.WideKey = vec.umin_key(h4_a1, h4_a3)
                                let h4_sk3: rec.WideKey = vec.umax_key(h4_a1, h4_a3)
                                let h4_sk1: rec.WideKey = vec.umin_key(h4_c1, h4_c2)
                                let h4_sk2: rec.WideKey = vec.umax_key(h4_c1, h4_c2)
                                let h4_nl0w: rec.WideKey = vec.and_key(h4_sk0, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl1w: rec.WideKey = vec.and_key(h4_sk1, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl2w: rec.WideKey = vec.and_key(h4_sk2, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl3w: rec.WideKey = vec.and_key(h4_sk3, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl0: i64 = h4_nl0w.lo
                                let h4_nl1: i64 = h4_nl1w.lo
                                let h4_nl2: i64 = h4_nl2w.lo
                                let h4_nl3: i64 = h4_nl3w.lo
                                let h4_ft1: f64 = mem.f64_from_bits((vec.lshr_key(h4_sk1, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                                let h4_ft2: f64 = mem.f64_from_bits((vec.lshr_key(h4_sk2, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                                let h4_ft3: f64 = mem.f64_from_bits((vec.lshr_key(h4_sk3, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                                let n4_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl0 as usize * 4)
                                let n4_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl0 as usize * 2)
                                let n4_m: i32 = n4_m16 as u16 as i32
                                if n4_m == 1 {
                                    let n4_np: usize = mbvh_nodes + n4_i as i64 as usize * layout.MBVH8_NODE_SIZE
                                } else {
                                    if n4_m < 32768 {
                                        let n4_va: usize = if n4_m >= 16384 { alpha_verts } else { tri8_verts }
                                        let n4_vp: usize = n4_va + n4_i as i64 as usize * layout.TRI8_VERTS_SIZE
                                    }
                                }
                                let f4_3i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl3 as usize * 4)
                                let f4_3m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl3 as usize * 2)
                                let f4_2i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl2 as usize * 4)
                                let f4_2m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl2 as usize * 2)
                                let f4_1i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl1 as usize * 4)
                                let f4_1m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl1 as usize * 2)
                                let sp4_1: i64 = sp + 1
                                let sp4_2: i64 = sp + 2
                                let se4_0: usize = stk + sp as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                mem.store_i32(se4_0 + layout.MBVH8_STACK_ENTRY_INDEX, f4_3i)
                                mem.store_i32(se4_0 + layout.MBVH8_STACK_ENTRY_METADATA, f4_3m16 as u16 as i32)
                                mem.store_f64(se4_0 + layout.MBVH8_STACK_ENTRY_FAR_T, h4_ft3)
                                let se4_1: usize = stk + sp4_1 as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                mem.store_i32(se4_1 + layout.MBVH8_STACK_ENTRY_INDEX, f4_2i)
                                mem.store_i32(se4_1 + layout.MBVH8_STACK_ENTRY_METADATA, f4_2m16 as u16 as i32)
                                mem.store_f64(se4_1 + layout.MBVH8_STACK_ENTRY_FAR_T, h4_ft2)
                                let se4_2: usize = stk + sp4_2 as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                mem.store_i32(se4_2 + layout.MBVH8_STACK_ENTRY_INDEX, f4_1i)
                                mem.store_i32(se4_2 + layout.MBVH8_STACK_ENTRY_METADATA, f4_1m16 as u16 as i32)
                                mem.store_f64(se4_2 + layout.MBVH8_STACK_ENTRY_FAR_T, h4_ft1)
                                let sp_p4: i64 = sp + 3
                                next_idx = n4_i
                                next_meta = n4_m
                                sp_after = sp_p4
                            } else {
                                var em: u8 = mask
                                var ek: i32 = 0
                                var ek1: i32 = 0
                                var si_o: i32 = 0
                                loop {
                                    let el8: u8 = ffi.cttz_i8(em, true)
                                    let etv: f64 = mem.load_f64(t0_arr + el8 as i64 as usize * 8)
                                    let ek64: i64 = ek as i64
                                    mem.store_i32(sort_l + ek64 as usize * 4, el8 as i32)
                                    mem.store_f64(sort_t + ek64 as usize * 8, etv)
                                    ek1 = ek + 1
                                    let em_n: u8 = em & (em - 1)
                                    if em_n == 0 {
                                        si_o = 1
                                        break
                                    }
                                    em = em_n
                                    ek = ek1
                                }
                                while !(si_o >= ek1) {
                                    let so64: i64 = si_o as i64
                                    let key_l: i32 = mem.load_i32(sort_l + so64 as usize * 4)
                                    let key_t: f64 = mem.load_f64(sort_t + so64 as usize * 8)
                                    let sj0: i32 = si_o - 1
                                    var sj: i32 = sj0
                                    while sj >= 0 {
                                        let sj64: i64 = sj as i64
                                        let jt: f64 = mem.load_f64(sort_t + sj64 as usize * 8)
                                        if !(jt < key_t) {
                                            break
                                        }
                                        let jl: i32 = mem.load_i32(sort_l + sj64 as usize * 4)
                                        let sjp1: i64 = sj64 + 1
                                        mem.store_i32(sort_l + sjp1 as usize * 4, jl)
                                        mem.store_f64(sort_t + sjp1 as usize * 8, jt)
                                        let sj_m1: i32 = sj - 1
                                        sj = sj_m1
                                    }
                                    let ins64: i64 = (sj + 1) as i64
                                    mem.store_i32(sort_l + ins64 as usize * 4, key_l)
                                    mem.store_f64(sort_t + ins64 as usize * 8, key_t)
                                    let si_o1: i32 = si_o + 1
                                    si_o = si_o1
                                }
                                let n_push: i32 = ek1 - 1
                                let nl: i32 = mem.load_i32(sort_l + n_push as i64 as usize * 4)
                                let nl64: i64 = nl as i64
                                let nm_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + nl64 as usize * 4)
                                let nm_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + nl64 as usize * 2)
                                let nm_m: i32 = nm_m16 as u16 as i32
                                var pmk: i32 = 0
                                var sp_pm: i64 = 0
                                if nm_m == 1 {
                                    let nm_np: usize = mbvh_nodes + nm_i as i64 as usize * layout.MBVH8_NODE_SIZE
                                    pmk = 0
                                    sp_pm = sp
                                } else {
                                    if nm_m < 32768 {
                                        let nm_va: usize = if nm_m >= 16384 { alpha_verts } else { tri8_verts }
                                        let nm_vp: usize = nm_va + nm_i as i64 as usize * layout.TRI8_VERTS_SIZE
                                        pmk = 0
                                        sp_pm = sp
                                    } else {
                                        pmk = 0
                                        sp_pm = sp
                                    }
                                }
                                loop {
                                    if pmk >= n_push {
                                        next_idx = nm_i
                                        next_meta = nm_m
                                        sp_after = sp_pm
                                        break
                                    }
                                    let pmk64: i64 = pmk as i64
                                    let pl: i32 = mem.load_i32(sort_l + pmk64 as usize * 4)
                                    let pt: f64 = mem.load_f64(sort_t + pmk64 as usize * 8)
                                    let pl64: i64 = pl as i64
                                    let ci: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + pl64 as usize * 4)
                                    let cm16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + pl64 as usize * 2)
                                    let se_pm: usize = stk + sp_pm as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                    mem.store_i32(se_pm + layout.MBVH8_STACK_ENTRY_INDEX, ci)
                                    mem.store_i32(se_pm + layout.MBVH8_STACK_ENTRY_METADATA, cm16 as u16 as i32)
                                    mem.store_f64(se_pm + layout.MBVH8_STACK_ENTRY_FAR_T, pt)
                                    let sp_pm1: i64 = sp_pm + 1
                                    let pmk1: i32 = pmk + 1
                                    pmk = pmk1
                                    sp_pm = sp_pm1
                                }
                            }
                        }
                    }
                }
                cur_idx = next_idx
                cur_meta = next_meta
                sp = sp_after
                continue
            }
            psp = sp
            pop_cur_tm = cur_tm
            pop_ray_init = hs_ray_init
        } else {
            if cur_meta >= 32768 {
                if !hs_ray_init {
                    mem.store_f64(hs_rl_p, 0.0)
                    codec.write_vec3f(hs_ro_p, ro)
                    codec.write_vec3f(hs_rd_p, rd)
                }
                mem.store_f64(hs_tm_p, cur_tm)
                mbvh8_leaf_ext_cold(cur_idx, cur_meta, bvh, pack, tri_prep, hit_state, out_si)
                let ext_tm: f64 = mem.load_f64(hs_tm_p)
                psp = sp
                pop_cur_tm = ext_tm
                pop_ray_init = true
            } else {
                let kx_t8: i32 = kxyz & 3
                let ky_t8: i32 = (kxyz as u32 >> 2 as u32) as i32 & 3
                let kz_t8: i32 = (kxyz as u32 >> 4 as u32) as i32 & 3
                let kx_u: i64 = kx_t8 as u32 as i64
                let ky_u: i64 = ky_t8 as u32 as i64
                let kz_u: i64 = kz_t8 as u32 as i64
                let is_alpha: bool = cur_meta >= 16384
                let n_tris: i32 = cur_meta - (if is_alpha { 16383 } else { 1 })
                let verts_arr: usize = if is_alpha { alpha_verts } else { tri8_verts }
                let t8_ray_init_f: bool = hs_ray_init || is_alpha
                var bi: i32 = 0
                var rem: i32 = 0
                var t8_tm: f64 = 0.0
                if is_alpha && !hs_ray_init {
                    mem.store_f64(hs_rl_p, 0.0)
                    codec.write_vec3f(hs_ro_p, ro)
                    codec.write_vec3f(hs_rd_p, rd)
                    bi = cur_idx
                    rem = n_tris
                    t8_tm = cur_tm
                } else {
                    bi = cur_idx
                    rem = n_tris
                    t8_tm = cur_tm
                }
                loop {
                    let has_next: bool = rem > 8
                    let vm8: u8 = ((1 << (if has_next { 8 } else { rem })) - 1) as u8
                    let bi1: i32 = bi + 1
                    if has_next {
                        let pf_t8p: usize = verts_arr + bi1 as i64 as usize * layout.TRI8_VERTS_SIZE
                    }
                    let t8_tm_n: f64 = tri8_test_closest(verts_arr + bi as i64 as usize * layout.TRI8_VERTS_SIZE, bi, is_alpha, vm8, kxyz, kx_u, ky_u, kz_u, vox, voy, voz, vnsx, vnsy, sz_s, t8_tm, pack, bvh, hit_state, dbl_scratch)
                    let rem_n: i32 = rem - 8
                    if has_next {
                        bi = bi1
                        rem = rem_n
                        t8_tm = t8_tm_n
                        continue
                    }
                    psp = sp
                    pop_cur_tm = t8_tm_n
                    pop_ray_init = t8_ray_init_f
                    break
                }
            }
        }
        var exit_pop_loop: i32 = 0
        var sp_popped: i64 = 0
        var pop_ent: usize = 0
        loop {
            if psp <= 0 {
                exit_pop_loop = 0
                break
            }
            sp_popped = psp - 1
            let pop_base: usize = mem.load_usize(stack_p)
            pop_ent = pop_base + sp_popped as usize * layout.MBVH8_STACK_ENTRY_SIZE
            let pop_t: f64 = mem.load_f64(pop_ent + layout.MBVH8_STACK_ENTRY_FAR_T)
            if pop_t > pop_cur_tm {
                psp = sp_popped
                continue
            }
            exit_pop_loop = 1
            break
        }
        if exit_pop_loop == 0 {
            break
        }
        let pop_idx: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_INDEX)
        let pop_meta: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_METADATA)
        cur_idx = pop_idx
        cur_meta = pop_meta
        sp = sp_popped
        cur_tm = pop_cur_tm
        hs_ray_init = pop_ray_init
    }
    let final_stk: usize = mem.load_usize(stack_p)
    let final_cap: i64 = mem.load_i64(cap_p)
    mbvh8_stack_release(final_stk, final_cap)
    let fin_wk: i32 = mem.load_i32(hs_wk_p)
    if fin_wk == 1 {
        materialize_tri(bvh, pack, hit_state, rd, pop_cur_tm, out_si)
        return 1
    }
    if fin_wk == 2 {
        let curves_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
        let wcid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
        let wcs: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
        let wcv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
        let wchw: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_HW)
        let wcnh: rec.Vec3f = codec.read_vec3f(hit_state + layout.MBVH8_HIT_STATE_WIN_NHIT)
        let wcvp: usize = curves.curve_resolve(curves_fin, wcid as i64, resolved_curve)
        curves.curve_fill_si(wcvp, wcid, ro, rd, pop_cur_tm, wcs, wcv, wchw, wcnh, out_si)
        return 1
    }
    if fin_wk != 3 {
        let fin_hit: i32 = mem.load_i32(hs_ht_p)
        return fin_hit
    }
    let shapes_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let wsid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
    let wbu: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
    let wbv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
    shapes_ext.bilinear_fill_si(shapes_fin + wsid as i64 as usize * layout.PBRT_SHAPE_SIZE, wsid, rd, pop_cur_tm, wbu, wbv, out_si)
    return 1
}

fn mbvh8_intersect_p_tri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let stack_p: usize = mem.stack(8, 8)
    let cap_p: usize = mem.stack(8, 8)
    let inline_stk: usize = mem.stack(1024, 16)
    let tri_prep: usize = mem.stack(layout.TRI_RAY_PREP_SIZE, 64)
    let cv_prep: usize = mem.stack(layout.CURVE_RAY_PREP_SIZE, 16)
    let dbl_scratch: usize = mem.stack(192, 64)
    mem.store_usize(stack_p, inline_stk)
    mem.store_i64(cap_p, 128)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let tri8_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_TRI8_VERTS)
    let hot_curves: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_CURVES)
    let alpha_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_VERTS)
    let hot_blps: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_BLPS)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let rox: f64 = ro.x
    let roy: f64 = ro.y
    let roz: f64 = ro.z
    let dx: f64 = rd.x
    let dy: f64 = rd.y
    let dz: f64 = rd.z
    let ax: f64 = ffi.fabs_f64(dx)
    let ay: f64 = ffi.fabs_f64(dy)
    let az: f64 = ffi.fabs_f64(dz)
    let x_gt_y: bool = ax > ay
    let x_gt_z: bool = ax > az
    let y_gt_z: bool = ay > az
    let kz_x: i32 = if x_gt_z { 0 } else { 2 }
    let kz32: i32 = if x_gt_y { kz_x } else { if y_gt_z { 1 } else { 2 } }
    let kx0: i32 = kz32 + 1
    let kx_f: i32 = if kx0 == 3 { 0 } else { kx0 }
    let ky0: i32 = kx_f + 1
    let ky_f: i32 = if ky0 == 3 { 0 } else { ky0 }
    let ky_sh: i32 = ky_f << 2
    let kz_sh: i32 = kz32 << 4
    let kxyz: i32 = (kx_f | ky_sh) | kz_sh
    let rdx_t: f64 = v3_axis(rd, kx_f)
    let rdy_t: f64 = v3_axis(rd, ky_f)
    let rdz_t: f64 = v3_axis(rd, kz32)
    let ox_t: f64 = v3_axis(ro, kx_f)
    let oy_t: f64 = v3_axis(ro, ky_f)
    let oz_t: f64 = v3_axis(ro, kz32)
    let dv0: rec.F64x4 = rec.F64x4 { x: dx, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, dy)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, dz)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, rdz_t)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let idx: f64 = inv_raw.x
    let idy: f64 = inv_raw.y
    let idz: f64 = inv_raw.z
    let sz_s: f64 = inv_raw.w
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let sx_t: f64 = rdx_t / rdz_t
    let sy_t: f64 = rdy_t / rdz_t
    let nsx_t: f64 = -sx_t
    let nsy_t: f64 = -sy_t
    let kx: i64 = kx_f as u32 as i64
    let ky: i64 = ky_f as u32 as i64
    let kz: i64 = kz32 as u32 as i64
    let vox: rec.F64x8 = splat8(ox_t)
    let voy: rec.F64x8 = splat8(oy_t)
    let voz: rec.F64x8 = splat8(oz_t)
    let vnsx: rec.F64x8 = splat8(nsx_t)
    let vnsy: rec.F64x8 = splat8(nsy_t)
    if prims != 0 {
        let vsz_c: rec.F64x8 = splat8(sz_s)
        store_tri_prep(tri_prep, kx, ky, kz, vox, voy, voz, vnsx, vnsy, vsz_c)
    }
    let aidx: f64 = ffi.fabs_f64(idx)
    let aidy: f64 = ffi.fabs_f64(idy)
    let aidz: f64 = ffi.fabs_f64(idz)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: rox, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, roy)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, roz)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let cv_rl_p: usize = cv_prep + layout.CURVE_RAY_PREP_LENGTH
    let cv_ro_p: usize = cv_prep + layout.CURVE_RAY_PREP_ORIGIN
    let cv_rd_p: usize = cv_prep + layout.CURVE_RAY_PREP_RAY_DIRECTION
    var cur_idx: i32 = 0
    var cur_meta: i32 = 1
    var sp: i64 = 0
    var cv_init: bool = false
    var exit_dispatch: i32 = 0
    loop {
        var pop_cv_init: bool = false
        if cur_meta == 1 {
            let mnode: usize = mbvh_nodes + cur_idx as i64 as usize * layout.MBVH8_NODE_SIZE
            let mask: u8 = mbvh8_slab_test_p(mnode, is_aa, ro4, inv_d4, tmax)
            if mask != 0 {
                var next_idx: i32 = 0
                var next_meta: i32 = 0
                var sp_after: i64 = 0
                if (mask & (mask - 1)) == 0 {
                    let l0_8: u8 = ffi.cttz_i8(mask, true)
                    let l0_64: i64 = l0_8 as i64
                    let c0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + l0_64 as usize * 4)
                    let c0_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + l0_64 as usize * 2)
                    let c0_m: i32 = c0_m16 as u16 as i32
                    next_idx = c0_i
                    next_meta = c0_m
                    sp_after = sp
                } else {
                    let stk: usize = mbvh8_stack_reserve(stack_p, cap_p, sp, layout.MBVH8_STACK_ENTRY_P_SIZE as i64)
                    let meta_v: rec.I16x8 = codec.read_i16x8(mnode + layout.MBVH8_NODE_CHILD_META)
                    let is_int_v: rec.Flagx8 = vec.eq_i16x8_to_flagx8(meta_v, rec.I16x8 { lane0: 1, lane1: 1, lane2: 1, lane3: 1, lane4: 1, lane5: 1, lane6: 1, lane7: 1 })
                    let int_bits: u8 = vec.pack_flagx8(is_int_v)
                    let int_hits: u8 = mask & int_bits
                    let leaf_hits: u8 = mask & (int_bits ^ 255)
                    if leaf_hits != 0 {
                        let lf0_8: u8 = ffi.cttz_i8(leaf_hits, true)
                        let lf0_64: i64 = lf0_8 as i64
                        let lf0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + lf0_64 as usize * 4)
                        let lf0_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + lf0_64 as usize * 2)
                        let lf0_m: i32 = lf0_m16 as u16 as i32
                        let rem_lf: u8 = leaf_hits & (leaf_hits - 1)
                        var sp_after_ih: i64 = 0
                        if int_hits != 0 {
                            var im: u8 = int_hits
                            var sp_ih: i64 = sp
                            loop {
                                let il8: u8 = ffi.cttz_i8(im, true)
                                let ii: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + il8 as i64 as usize * 4)
                                let se_ih: usize = stk + sp_ih as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
                                mem.store_i32(se_ih + layout.MBVH8_STACK_ENTRY_P_INDEX, ii)
                                mem.store_i32(se_ih + layout.MBVH8_STACK_ENTRY_P_METADATA, 1)
                                let sp_ih1: i64 = sp_ih + 1
                                let im_n: u8 = im & (im - 1)
                                if im_n == 0 {
                                    sp_after_ih = sp_ih1
                                    break
                                }
                                im = im_n
                                sp_ih = sp_ih1
                            }
                        } else {
                            sp_after_ih = sp
                        }
                        if rem_lf != 0 {
                            var lm: u8 = rem_lf
                            var sp_lf: i64 = sp_after_ih
                            loop {
                                let ll8: u8 = ffi.cttz_i8(lm, true)
                                let ll64: i64 = ll8 as i64
                                let li: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + ll64 as usize * 4)
                                let lmv16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + ll64 as usize * 2)
                                let se_lf: usize = stk + sp_lf as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
                                mem.store_i32(se_lf + layout.MBVH8_STACK_ENTRY_P_INDEX, li)
                                mem.store_i32(se_lf + layout.MBVH8_STACK_ENTRY_P_METADATA, lmv16 as u16 as i32)
                                let sp_lf1: i64 = sp_lf + 1
                                let lm_n: u8 = lm & (lm - 1)
                                if lm_n != 0 {
                                    lm = lm_n
                                    sp_lf = sp_lf1
                                    continue
                                }
                                next_idx = lf0_i
                                next_meta = lf0_m
                                sp_after = sp_lf1
                                break
                            }
                        } else {
                            next_idx = lf0_i
                            next_meta = lf0_m
                            sp_after = sp_after_ih
                        }
                    } else {
                        let in0_8: u8 = ffi.cttz_i8(int_hits, true)
                        let in0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + in0_8 as i64 as usize * 4)
                        let in0_np: usize = mbvh_nodes + in0_i as i64 as usize * layout.MBVH8_NODE_SIZE
                        let rem_in: u8 = int_hits & (int_hits - 1)
                        var rm: u8 = rem_in
                        var sp_r: i64 = sp
                        loop {
                            let rl8: u8 = ffi.cttz_i8(rm, true)
                            let ri: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + rl8 as i64 as usize * 4)
                            let se_r: usize = stk + sp_r as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
                            mem.store_i32(se_r + layout.MBVH8_STACK_ENTRY_P_INDEX, ri)
                            mem.store_i32(se_r + layout.MBVH8_STACK_ENTRY_P_METADATA, 1)
                            let sp_r1: i64 = sp_r + 1
                            let rm_n: u8 = rm & (rm - 1)
                            if rm_n != 0 {
                                rm = rm_n
                                sp_r = sp_r1
                                continue
                            }
                            next_idx = in0_i
                            next_meta = 1
                            sp_after = sp_r1
                            break
                        }
                    }
                }
                cur_idx = next_idx
                cur_meta = next_meta
                sp = sp_after
                continue
            }
            pop_cv_init = cv_init
        } else {
            if cur_meta >= 32768 {
                if !cv_init {
                    mem.store_f64(cv_rl_p, 0.0)
                    codec.write_vec3f(cv_ro_p, ro)
                    codec.write_vec3f(cv_rd_p, rd)
                }
                let eh: i32 = mbvh8_leaf_ext_p_cold(cur_idx, cur_meta, bvh, pack, tri_prep, tmax, cv_prep)
                if eh != 0 {
                    exit_dispatch = 0
                    break
                }
                pop_cv_init = true
            } else {
                let kx_t8: i32 = kxyz & 3
                let ky_t8: i32 = (kxyz as u32 >> 2 as u32) as i32 & 3
                let kz_t8: i32 = (kxyz as u32 >> 4 as u32) as i32 & 3
                let kx_u: i64 = kx_t8 as u32 as i64
                let ky_u: i64 = ky_t8 as u32 as i64
                let kz_u: i64 = kz_t8 as u32 as i64
                let is_alpha: bool = cur_meta >= 16384
                let n_tris: i32 = cur_meta - (if is_alpha { 16383 } else { 1 })
                let verts_arr: usize = if is_alpha { alpha_verts } else { tri8_verts }
                let t8_cv_init_f: bool = cv_init || is_alpha
                var bi: i32 = 0
                var rem: i32 = 0
                if is_alpha && !cv_init {
                    mem.store_f64(cv_rl_p, 0.0)
                    codec.write_vec3f(cv_ro_p, ro)
                    codec.write_vec3f(cv_rd_p, rd)
                    bi = cur_idx
                    rem = n_tris
                } else {
                    bi = cur_idx
                    rem = n_tris
                }
                var exit_t8_loop: i32 = 0
                loop {
                    let has_next: bool = rem > 8
                    let vm8: u8 = ((1 << (if has_next { 8 } else { rem })) - 1) as u8
                    let bi1: i32 = bi + 1
                    if has_next {
                        let pf_t8p: usize = verts_arr + bi1 as i64 as usize * layout.TRI8_VERTS_SIZE
                    }
                    let gh: i32 = tri8_test_any(verts_arr + bi as i64 as usize * layout.TRI8_VERTS_SIZE, bi, is_alpha, vm8, kxyz, kx_u, ky_u, kz_u, vox, voy, voz, vnsx, vnsy, sz_s, tmax, pack, bvh, cv_prep, dbl_scratch)
                    if gh != 0 {
                        exit_t8_loop = 0
                        break
                    }
                    let rem_n: i32 = rem - 8
                    if has_next {
                        bi = bi1
                        rem = rem_n
                        continue
                    }
                    pop_cv_init = t8_cv_init_f
                    exit_t8_loop = 1
                    break
                }
                if exit_t8_loop == 0 {
                    exit_dispatch = 0
                    break
                }
            }
        }
        if sp <= 0 {
            exit_dispatch = 1
            break
        }
        let sp_popped: i64 = sp - 1
        let pop_base: usize = mem.load_usize(stack_p)
        let pop_ent: usize = pop_base + sp_popped as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
        let pop_idx: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_P_INDEX)
        let pop_meta: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_P_METADATA)
        cur_idx = pop_idx
        cur_meta = pop_meta
        sp = sp_popped
        cv_init = pop_cv_init
    }
    let result: i32 = if exit_dispatch == 0 { 1 } else { 0 }
    let final_stk: usize = mem.load_usize(stack_p)
    let final_cap: i64 = mem.load_i64(cap_p)
    mbvh8_stack_release(final_stk, final_cap)
    return result
}

// Stackless closest-hit traversal for leaf-only triangle-free wide root (e.g. Disney Cloud)
fn mbvh8_intersect_leaf_root_notri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f64, out_si: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let t0_arr: usize = mem.stack(64, 32)
    let keys: usize = mem.stack(128, 16)
    let hit_state: usize = mem.stack(layout.MBVH8_HIT_STATE_SIZE, 16)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let dv0: rec.F64x4 = rec.F64x4 { x: rd.x, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, rd.y)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, rd.z)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, 1.0)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let aidx: f64 = ffi.fabs_f64(inv_raw.x)
    let aidy: f64 = ffi.fabs_f64(inv_raw.y)
    let aidz: f64 = ffi.fabs_f64(inv_raw.z)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: ro.x, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, ro.y)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, ro.z)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let sr: rec.SlabRes = mbvh8_slab_test(mbvh_nodes, is_aa, ro4, inv_d4, tmax_in)
    let mask: u8 = sr.mask
    let slab_t0: rec.F64x8 = sr.t_near
    if mask == 0 {
        return 0
    }
    let hs_tm_p: usize = hit_state + layout.MBVH8_HIT_STATE_TMAX
    let hs_wk_p: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_KIND
    let hs_ht_p: usize = hit_state + layout.MBVH8_HIT_STATE_HIT
    mem.store_i32(hs_wk_p, 0)
    mem.store_i32(hs_ht_p, 0)
    mem.store_f64(hit_state + layout.MBVH8_HIT_STATE_C_RL, 0.0)
    codec.write_vec3f(hit_state + layout.MBVH8_HIT_STATE_RO, ro)
    codec.write_vec3f(hit_state + layout.MBVH8_HIT_STATE_RD, rd)
    var fin_tm: f64 = 0.0
    if (mask & (mask - 1)) == 0 {
        let l0_8: u8 = ffi.cttz_i8(mask, true)
        let l0_64: i64 = l0_8 as i64
        let c0_i: i32 = mem.load_i32(mbvh_nodes + layout.MBVH8_NODE_CHILD_IDX + l0_64 as usize * 4)
        let c0_m16: i16 = mem.load_i16(mbvh_nodes + layout.MBVH8_NODE_CHILD_META + l0_64 as usize * 2)
        mem.store_f64(hs_tm_p, tmax_in)
        mbvh8_leaf_ext_cold(c0_i, c0_m16 as u16 as i32, bvh, pack, 0, hit_state, out_si)
        let tm_one: f64 = mem.load_f64(hs_tm_p)
        fin_tm = tm_one
    } else {
        codec.write_f64x8(t0_arr, slab_t0)
        var em: u8 = mask
        var ek: i32 = 0
        var ek1: i32 = 0
        var si_o: i32 = 0
        loop {
            let el8: u8 = ffi.cttz_i8(em, true)
            let el64: i64 = el8 as i64
            let etv: f64 = mem.load_f64(t0_arr + el64 as usize * 8)
            let es: rec.WideKey = vec.shl_key(rec.WideKey { lo: mem.f64_bits(etv) as i64, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
            let ekey: rec.WideKey = vec.or_key(es, rec.WideKey { lo: el64, hi: 0 })
            codec.write_wide_key(keys + ek as i64 as usize * 16, ekey)
            ek1 = ek + 1
            let em_n: u8 = em & (em - 1)
            if em_n == 0 {
                si_o = 1
                break
            }
            em = em_n
            ek = ek1
        }
        var vi: i32 = 0
        var cur_tm: f64 = 0.0
        loop {
            if si_o >= ek1 {
                vi = 0
                cur_tm = tmax_in
                break
            }
            let kv: rec.WideKey = codec.read_wide_key(keys + si_o as i64 as usize * 16)
            let sj0: i32 = si_o - 1
            var sj: i32 = sj0
            while sj >= 0 {
                let sj64: i64 = sj as i64
                let jkv: rec.WideKey = codec.read_wide_key(keys + sj64 as usize * 16)
                if !vec.greater_key(jkv, kv) {
                    break
                }
                codec.write_wide_key(keys + (sj64 + 1) as usize * 16, jkv)
                let sj_m1: i32 = sj - 1
                sj = sj_m1
            }
            codec.write_wide_key(keys + (sj + 1) as i64 as usize * 16, kv)
            let si_o1: i32 = si_o + 1
            si_o = si_o1
        }
        loop {
            if vi >= ek1 {
                fin_tm = cur_tm
                break
            }
            let vkey: rec.WideKey = codec.read_wide_key(keys + vi as i64 as usize * 16)
            let vt: f64 = mem.f64_from_bits((vec.lshr_key(vkey, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
            if vt > cur_tm {
                fin_tm = cur_tm
                break
            }
            let vl: i64 = (vec.and_key(vkey, rec.WideKey { lo: 7, hi: 0 })).lo
            let ci: i32 = mem.load_i32(mbvh_nodes + layout.MBVH8_NODE_CHILD_IDX + vl as usize * 4)
            let cm16: i16 = mem.load_i16(mbvh_nodes + layout.MBVH8_NODE_CHILD_META + vl as usize * 2)
            mem.store_f64(hs_tm_p, cur_tm)
            mbvh8_leaf_ext_cold(ci, cm16 as u16 as i32, bvh, pack, 0, hit_state, out_si)
            let next_tm: f64 = mem.load_f64(hs_tm_p)
            let vi1: i32 = vi + 1
            vi = vi1
            cur_tm = next_tm
        }
    }
    let fin_wk: i32 = mem.load_i32(hs_wk_p)
    if fin_wk == 2 {
        let curves_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
        let wcid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
        let wcs: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
        let wcv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
        let wchw: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_HW)
        let wcnh: rec.Vec3f = codec.read_vec3f(hit_state + layout.MBVH8_HIT_STATE_WIN_NHIT)
        let wcvp: usize = curves.curve_resolve(curves_fin, wcid as i64, resolved_curve)
        curves.curve_fill_si(wcvp, wcid, ro, rd, fin_tm, wcs, wcv, wchw, wcnh, out_si)
        return 1
    }
    if fin_wk != 3 {
        let fin_hit: i32 = mem.load_i32(hs_ht_p)
        return fin_hit
    }
    let shapes_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let wsid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
    let wbu: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
    let wbv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
    shapes_ext.bilinear_fill_si(shapes_fin + wsid as i64 as usize * layout.PBRT_SHAPE_SIZE, wsid, rd, fin_tm, wbu, wbv, out_si)
    return 1
}

// Stackless shadow traversal for leaf-only triangle-free wide root (zero stack, zero tri prep.)
fn mbvh8_intersect_p_leaf_root_notri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let cv_prep: usize = mem.stack(layout.CURVE_RAY_PREP_SIZE, 16)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let dv0: rec.F64x4 = rec.F64x4 { x: rd.x, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, rd.y)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, rd.z)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, 1.0)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let aidx: f64 = ffi.fabs_f64(inv_raw.x)
    let aidy: f64 = ffi.fabs_f64(inv_raw.y)
    let aidz: f64 = ffi.fabs_f64(inv_raw.z)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: ro.x, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, ro.y)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, ro.z)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let mask: u8 = mbvh8_slab_test_p(mbvh_nodes, is_aa, ro4, inv_d4, tmax)
    if mask == 0 {
        return 0
    }
    mem.store_f64(cv_prep + layout.CURVE_RAY_PREP_LENGTH, 0.0)
    codec.write_vec3f(cv_prep + layout.CURVE_RAY_PREP_ORIGIN, ro)
    codec.write_vec3f(cv_prep + layout.CURVE_RAY_PREP_RAY_DIRECTION, rd)
    var m: u8 = mask
    var exit_loop: i32 = 0
    loop {
        let l8: u8 = ffi.cttz_i8(m, true)
        let l64: i64 = l8 as i64
        let ci: i32 = mem.load_i32(mbvh_nodes + layout.MBVH8_NODE_CHILD_IDX + l64 as usize * 4)
        let cm16: i16 = mem.load_i16(mbvh_nodes + layout.MBVH8_NODE_CHILD_META + l64 as usize * 2)
        let eh: i32 = mbvh8_leaf_ext_p_cold(ci, cm16 as u16 as i32, bvh, pack, 0, tmax, cv_prep)
        if eh != 0 {
            exit_loop = 0
            break
        }
        let m_n: u8 = m & (m - 1)
        if m_n != 0 {
            m = m_n
            continue
        }
        exit_loop = 1
        break
    }
    return (exit_loop == 0) as i32
}

// Stackless closest-hit traversal for leaf-only wide root containing triangles (e.g. small instanced BLAS)
fn mbvh8_intersect_leaf_root_tri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f64, out_si: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let t0_arr: usize = mem.stack(64, 32)
    let keys: usize = mem.stack(128, 16)
    let tri_prep: usize = mem.stack(layout.TRI_RAY_PREP_SIZE, 64)
    let hit_state: usize = mem.stack(layout.MBVH8_HIT_STATE_SIZE, 16)
    let dbl_scratch: usize = mem.stack(192, 64)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let dx: f64 = rd.x
    let dy: f64 = rd.y
    let dz: f64 = rd.z
    let dv0: rec.F64x4 = rec.F64x4 { x: dx, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, dy)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, dz)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, 1.0)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let aidx: f64 = ffi.fabs_f64(inv_raw.x)
    let aidy: f64 = ffi.fabs_f64(inv_raw.y)
    let aidz: f64 = ffi.fabs_f64(inv_raw.z)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: ro.x, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, ro.y)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, ro.z)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let sr: rec.SlabRes = mbvh8_slab_test(mbvh_nodes, is_aa, ro4, inv_d4, tmax_in)
    let mask: u8 = sr.mask
    let slab_t0: rec.F64x8 = sr.t_near
    if mask == 0 {
        return 0
    }
    let tri8_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_TRI8_VERTS)
    let alpha_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_VERTS)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let ax: f64 = ffi.fabs_f64(dx)
    let ay: f64 = ffi.fabs_f64(dy)
    let az: f64 = ffi.fabs_f64(dz)
    let x_gt_y: bool = ax > ay
    let x_gt_z: bool = ax > az
    let y_gt_z: bool = ay > az
    let kz_x: i32 = if x_gt_z { 0 } else { 2 }
    let kz32: i32 = if x_gt_y { kz_x } else { if y_gt_z { 1 } else { 2 } }
    let kx0: i32 = kz32 + 1
    let kx_f: i32 = if kx0 == 3 { 0 } else { kx0 }
    let ky0: i32 = kx_f + 1
    let ky_f: i32 = if ky0 == 3 { 0 } else { ky0 }
    let ky_sh: i32 = ky_f << 2
    let kz_sh: i32 = kz32 << 4
    let kxyz: i32 = (kx_f | ky_sh) | kz_sh
    let rdx_t: f64 = v3_axis(rd, kx_f)
    let rdy_t: f64 = v3_axis(rd, ky_f)
    let ox_t: f64 = v3_axis(ro, kx_f)
    let oy_t: f64 = v3_axis(ro, ky_f)
    let oz_t: f64 = v3_axis(ro, kz32)
    let rdz_t: f64 = v3_axis(rd, kz32)
    let sz_s: f64 = vec.at_f64x4(inv_raw, kz32 as i32)
    let sx_t: f64 = rdx_t / rdz_t
    let sy_t: f64 = rdy_t / rdz_t
    let nsx_t: f64 = -sx_t
    let nsy_t: f64 = -sy_t
    let kx: i64 = kx_f as u32 as i64
    let ky: i64 = ky_f as u32 as i64
    let kz: i64 = kz32 as u32 as i64
    let vox: rec.F64x8 = splat8(ox_t)
    let voy: rec.F64x8 = splat8(oy_t)
    let voz: rec.F64x8 = splat8(oz_t)
    let vnsx: rec.F64x8 = splat8(nsx_t)
    let vnsy: rec.F64x8 = splat8(nsy_t)
    if prims != 0 {
        let vsz_c: rec.F64x8 = splat8(sz_s)
        store_tri_prep(tri_prep, kx, ky, kz, vox, voy, voz, vnsx, vnsy, vsz_c)
    }
    let hs_tm_p: usize = hit_state + layout.MBVH8_HIT_STATE_TMAX
    let hs_wk_p: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_KIND
    let hs_ht_p: usize = hit_state + layout.MBVH8_HIT_STATE_HIT
    let hs_rl_p: usize = hit_state + layout.MBVH8_HIT_STATE_C_RL
    let hs_ro_p: usize = hit_state + layout.MBVH8_HIT_STATE_RO
    let hs_rd_p: usize = hit_state + layout.MBVH8_HIT_STATE_RD
    mem.store_i32(hs_wk_p, 0)
    mem.store_i32(hs_ht_p, 0)
    var n_vis: i32 = 0
    var vi: i32 = 0
    var cur_tm: f64 = 0.0
    var hs_ray_init: bool = false
    if (mask & (mask - 1)) == 0 {
        let l0_8: u8 = ffi.cttz_i8(mask, true)
        codec.write_wide_key(keys, rec.WideKey { lo: l0_8 as i64, hi: 0 })
        n_vis = 1
        vi = 0
        cur_tm = tmax_in
        hs_ray_init = false
    } else {
        codec.write_f64x8(t0_arr, slab_t0)
        var em: u8 = mask
        var ek: i32 = 0
        var ek1: i32 = 0
        var si_o: i32 = 0
        loop {
            let el8: u8 = ffi.cttz_i8(em, true)
            let el64: i64 = el8 as i64
            let etv: f64 = mem.load_f64(t0_arr + el64 as usize * 8)
            let es: rec.WideKey = vec.shl_key(rec.WideKey { lo: mem.f64_bits(etv) as i64, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
            let ekey: rec.WideKey = vec.or_key(es, rec.WideKey { lo: el64, hi: 0 })
            codec.write_wide_key(keys + ek as i64 as usize * 16, ekey)
            ek1 = ek + 1
            let em_n: u8 = em & (em - 1)
            if em_n == 0 {
                si_o = 1
                break
            }
            em = em_n
            ek = ek1
        }
        loop {
            if si_o >= ek1 {
                n_vis = ek1
                vi = 0
                cur_tm = tmax_in
                hs_ray_init = false
                break
            }
            let kv: rec.WideKey = codec.read_wide_key(keys + si_o as i64 as usize * 16)
            let sj0: i32 = si_o - 1
            var sj: i32 = sj0
            while sj >= 0 {
                let sj64: i64 = sj as i64
                let jkv: rec.WideKey = codec.read_wide_key(keys + sj64 as usize * 16)
                if !vec.greater_key(jkv, kv) {
                    break
                }
                codec.write_wide_key(keys + (sj64 + 1) as usize * 16, jkv)
                let sj_m1: i32 = sj - 1
                sj = sj_m1
            }
            codec.write_wide_key(keys + (sj + 1) as i64 as usize * 16, kv)
            let si_o1: i32 = si_o + 1
            si_o = si_o1
        }
    }
    while !(vi >= n_vis) {
        let vkey: rec.WideKey = codec.read_wide_key(keys + vi as i64 as usize * 16)
        let vt: f64 = mem.f64_from_bits((vec.lshr_key(vkey, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
        if vt > cur_tm {
            break
        }
        let vl: i64 = (vec.and_key(vkey, rec.WideKey { lo: 7, hi: 0 })).lo
        let ci: i32 = mem.load_i32(mbvh_nodes + layout.MBVH8_NODE_CHILD_IDX + vl as usize * 4)
        let cm16: i16 = mem.load_i16(mbvh_nodes + layout.MBVH8_NODE_CHILD_META + vl as usize * 2)
        let cm: i32 = cm16 as u16 as i32
        var next_tm: f64 = 0.0
        var next_ri: bool = false
        if cm >= 32768 {
            if !hs_ray_init {
                mem.store_f64(hs_rl_p, 0.0)
                codec.write_vec3f(hs_ro_p, ro)
                codec.write_vec3f(hs_rd_p, rd)
            }
            mem.store_f64(hs_tm_p, cur_tm)
            mbvh8_leaf_ext_cold(ci, cm, bvh, pack, tri_prep, hit_state, out_si)
            let ext_tm: f64 = mem.load_f64(hs_tm_p)
            next_tm = ext_tm
            next_ri = true
        } else {
            let is_alpha: bool = cm >= 16384
            let n_tris: i32 = cm - (if is_alpha { 16383 } else { 1 })
            let verts_arr: usize = if is_alpha { alpha_verts } else { tri8_verts }
            let t8_ri_f: bool = hs_ray_init || is_alpha
            var bi: i32 = 0
            var rem: i32 = 0
            var t8_tm: f64 = 0.0
            if is_alpha && !hs_ray_init {
                mem.store_f64(hs_rl_p, 0.0)
                codec.write_vec3f(hs_ro_p, ro)
                codec.write_vec3f(hs_rd_p, rd)
                bi = ci
                rem = n_tris
                t8_tm = cur_tm
            } else {
                bi = ci
                rem = n_tris
                t8_tm = cur_tm
            }
            loop {
                let has_next: bool = rem > 8
                let t8_tm_n: f64 = tri8_test_closest(verts_arr + bi as i64 as usize * layout.TRI8_VERTS_SIZE, bi, is_alpha, ((1 << (if has_next { 8 } else { rem })) - 1) as u8, kxyz, kx, ky, kz, vox, voy, voz, vnsx, vnsy, sz_s, t8_tm, pack, bvh, hit_state, dbl_scratch)
                let bi1: i32 = bi + 1
                let rem_n: i32 = rem - 8
                if !has_next {
                    next_tm = t8_tm_n
                    next_ri = t8_ri_f
                    break
                }
                bi = bi1
                rem = rem_n
                t8_tm = t8_tm_n
            }
        }
        let vi1: i32 = vi + 1
        vi = vi1
        cur_tm = next_tm
        hs_ray_init = next_ri
    }
    let fin_wk: i32 = mem.load_i32(hs_wk_p)
    if fin_wk == 1 {
        materialize_tri(bvh, pack, hit_state, rd, cur_tm, out_si)
        return 1
    }
    if fin_wk == 2 {
        let curves_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
        let wcid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
        let wcs: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
        let wcv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
        let wchw: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_HW)
        let wcnh: rec.Vec3f = codec.read_vec3f(hit_state + layout.MBVH8_HIT_STATE_WIN_NHIT)
        let wcvp: usize = curves.curve_resolve(curves_fin, wcid as i64, resolved_curve)
        curves.curve_fill_si(wcvp, wcid, ro, rd, cur_tm, wcs, wcv, wchw, wcnh, out_si)
        return 1
    }
    if fin_wk != 3 {
        let fin_hit: i32 = mem.load_i32(hs_ht_p)
        return fin_hit
    }
    let shapes_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let wsid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
    let wbu: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
    let wbv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
    shapes_ext.bilinear_fill_si(shapes_fin + wsid as i64 as usize * layout.PBRT_SHAPE_SIZE, wsid, rd, cur_tm, wbu, wbv, out_si)
    return 1
}

// Stackless shadow traversal for leaf-only wide root containing triangles
fn mbvh8_intersect_p_leaf_root_tri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let tri_prep: usize = mem.stack(layout.TRI_RAY_PREP_SIZE, 64)
    let cv_prep: usize = mem.stack(layout.CURVE_RAY_PREP_SIZE, 16)
    let dbl_scratch: usize = mem.stack(192, 64)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let dx: f64 = rd.x
    let dy: f64 = rd.y
    let dz: f64 = rd.z
    let dv0: rec.F64x4 = rec.F64x4 { x: dx, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, dy)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, dz)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, 1.0)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let aidx: f64 = ffi.fabs_f64(inv_raw.x)
    let aidy: f64 = ffi.fabs_f64(inv_raw.y)
    let aidz: f64 = ffi.fabs_f64(inv_raw.z)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: ro.x, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, ro.y)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, ro.z)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let mask: u8 = mbvh8_slab_test_p(mbvh_nodes, is_aa, ro4, inv_d4, tmax)
    if mask == 0 {
        return 0
    }
    let tri8_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_TRI8_VERTS)
    let alpha_verts: usize = mem.load_usize(pack + layout.MBVH8_PACK_ALPHA_VERTS)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let ax: f64 = ffi.fabs_f64(dx)
    let ay: f64 = ffi.fabs_f64(dy)
    let az: f64 = ffi.fabs_f64(dz)
    let x_gt_y: bool = ax > ay
    let x_gt_z: bool = ax > az
    let y_gt_z: bool = ay > az
    let kz_x: i32 = if x_gt_z { 0 } else { 2 }
    let kz32: i32 = if x_gt_y { kz_x } else { if y_gt_z { 1 } else { 2 } }
    let kx0: i32 = kz32 + 1
    let kx_f: i32 = if kx0 == 3 { 0 } else { kx0 }
    let ky0: i32 = kx_f + 1
    let ky_f: i32 = if ky0 == 3 { 0 } else { ky0 }
    let ky_sh: i32 = ky_f << 2
    let kz_sh: i32 = kz32 << 4
    let kxyz: i32 = (kx_f | ky_sh) | kz_sh
    let rdx_t: f64 = v3_axis(rd, kx_f)
    let rdy_t: f64 = v3_axis(rd, ky_f)
    let ox_t: f64 = v3_axis(ro, kx_f)
    let oy_t: f64 = v3_axis(ro, ky_f)
    let oz_t: f64 = v3_axis(ro, kz32)
    let rdz_t: f64 = v3_axis(rd, kz32)
    let sz_s: f64 = vec.at_f64x4(inv_raw, kz32 as i32)
    let sx_t: f64 = rdx_t / rdz_t
    let sy_t: f64 = rdy_t / rdz_t
    let nsx_t: f64 = -sx_t
    let nsy_t: f64 = -sy_t
    let kx: i64 = kx_f as u32 as i64
    let ky: i64 = ky_f as u32 as i64
    let kz: i64 = kz32 as u32 as i64
    let vox: rec.F64x8 = splat8(ox_t)
    let voy: rec.F64x8 = splat8(oy_t)
    let voz: rec.F64x8 = splat8(oz_t)
    let vnsx: rec.F64x8 = splat8(nsx_t)
    let vnsy: rec.F64x8 = splat8(nsy_t)
    if prims != 0 {
        let vsz_c: rec.F64x8 = splat8(sz_s)
        store_tri_prep(tri_prep, kx, ky, kz, vox, voy, voz, vnsx, vnsy, vsz_c)
    }
    let cv_rl_p: usize = cv_prep + layout.CURVE_RAY_PREP_LENGTH
    let cv_ro_p: usize = cv_prep + layout.CURVE_RAY_PREP_ORIGIN
    let cv_rd_p: usize = cv_prep + layout.CURVE_RAY_PREP_RAY_DIRECTION
    var m: u8 = mask
    var cv_init: bool = false
    var exit_loop: i32 = 0
    loop {
        let l8: u8 = ffi.cttz_i8(m, true)
        let l64: i64 = l8 as i64
        let ci: i32 = mem.load_i32(mbvh_nodes + layout.MBVH8_NODE_CHILD_IDX + l64 as usize * 4)
        let cm16: i16 = mem.load_i16(mbvh_nodes + layout.MBVH8_NODE_CHILD_META + l64 as usize * 2)
        let cm: i32 = cm16 as u16 as i32
        var cv_init_n: bool = false
        if cm >= 32768 {
            if !cv_init {
                mem.store_f64(cv_rl_p, 0.0)
                codec.write_vec3f(cv_ro_p, ro)
                codec.write_vec3f(cv_rd_p, rd)
            }
            let eh: i32 = mbvh8_leaf_ext_p_cold(ci, cm, bvh, pack, tri_prep, tmax, cv_prep)
            if eh != 0 {
                exit_loop = 0
                break
            }
            cv_init_n = true
        } else {
            let is_alpha: bool = cm >= 16384
            let n_tris: i32 = cm - (if is_alpha { 16383 } else { 1 })
            let verts_arr: usize = if is_alpha { alpha_verts } else { tri8_verts }
            let t8_ci_f: bool = cv_init || is_alpha
            var bi: i32 = 0
            var rem: i32 = 0
            if is_alpha && !cv_init {
                mem.store_f64(cv_rl_p, 0.0)
                codec.write_vec3f(cv_ro_p, ro)
                codec.write_vec3f(cv_rd_p, rd)
                bi = ci
                rem = n_tris
            } else {
                bi = ci
                rem = n_tris
            }
            var exit_t8_loop: i32 = 0
            loop {
                let has_next: bool = rem > 8
                let gh: i32 = tri8_test_any(verts_arr + bi as i64 as usize * layout.TRI8_VERTS_SIZE, bi, is_alpha, ((1 << (if has_next { 8 } else { rem })) - 1) as u8, kxyz, kx, ky, kz, vox, voy, voz, vnsx, vnsy, sz_s, tmax, pack, bvh, cv_prep, dbl_scratch)
                if gh != 0 {
                    exit_t8_loop = 0
                    break
                }
                let bi1: i32 = bi + 1
                let rem_n: i32 = rem - 8
                if has_next {
                    bi = bi1
                    rem = rem_n
                    continue
                }
                cv_init_n = t8_ci_f
                exit_t8_loop = 1
                break
            }
            if exit_t8_loop == 0 {
                exit_loop = 0
                break
            }
        }
        let m_n: u8 = m & (m - 1)
        if m_n == 0 {
            exit_loop = 1
            break
        }
        m = m_n
        cv_init = cv_init_n
    }
    return (exit_loop == 0) as i32
}

// ZERO triangle permutation/shear, ZERO 5x live YMMs, ZERO tri_prep/dbl_scratch, direct HotCurve/HotBLP prefetch.
fn mbvh8_intersect_notri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f64, out_si: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let stack_p: usize = mem.stack(8, 8)
    let cap_p: usize = mem.stack(8, 8)
    let inline_stk: usize = mem.stack(2048, 16)
    let t0_arr: usize = mem.stack(64, 32)
    let sort_l: usize = mem.stack(32, 16)
    let sort_t: usize = mem.stack(64, 16)
    let hit_state: usize = mem.stack(layout.MBVH8_HIT_STATE_SIZE, 16)
    mem.store_usize(stack_p, inline_stk)
    mem.store_i64(cap_p, 128)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let hot_curves: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_CURVES)
    let hot_blps: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_BLPS)
    let dv0: rec.F64x4 = rec.F64x4 { x: rd.x, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, rd.y)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, rd.z)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, 1.0)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let aidx: f64 = ffi.fabs_f64(inv_raw.x)
    let aidy: f64 = ffi.fabs_f64(inv_raw.y)
    let aidz: f64 = ffi.fabs_f64(inv_raw.z)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: ro.x, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, ro.y)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, ro.z)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let hs_tm_p: usize = hit_state + layout.MBVH8_HIT_STATE_TMAX
    let hs_wk_p: usize = hit_state + layout.MBVH8_HIT_STATE_WIN_KIND
    let hs_ht_p: usize = hit_state + layout.MBVH8_HIT_STATE_HIT
    let hs_rl_p: usize = hit_state + layout.MBVH8_HIT_STATE_C_RL
    let hs_ro_p: usize = hit_state + layout.MBVH8_HIT_STATE_RO
    let hs_rd_p: usize = hit_state + layout.MBVH8_HIT_STATE_RD
    mem.store_i32(hs_wk_p, 0)
    mem.store_i32(hs_ht_p, 0)
    var cur_idx: i32 = 0
    var cur_meta: i32 = 1
    var sp: i64 = 0
    var cur_tm: f64 = tmax_in
    var hs_ray_init: bool = false
    var pop_cur_tm: f64 = 0.0
    loop {
        var psp: i64 = 0
        var pop_ray_init: bool = false
        if cur_meta == 1 {
            let mnode: usize = mbvh_nodes + cur_idx as i64 as usize * layout.MBVH8_NODE_SIZE
            let sr: rec.SlabRes = mbvh8_slab_test(mnode, is_aa, ro4, inv_d4, cur_tm)
            let mask: u8 = sr.mask
            let slab_t0: rec.F64x8 = sr.t_near
            if mask != 0 {
                let cnt: u8 = ffi.ctpop_i8(mask)
                var next_idx: i32 = 0
                var next_meta: i32 = 0
                var sp_after: i64 = 0
                if cnt == 1 {
                    let l0_1: u8 = ffi.cttz_i8(mask, true)
                    let l0_64: i64 = l0_1 as i64
                    let c0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + l0_64 as usize * 4)
                    let c0_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + l0_64 as usize * 2)
                    let c0_m: i32 = c0_m16 as u16 as i32
                    next_idx = c0_i
                    next_meta = c0_m
                    sp_after = sp
                } else {
                    let stk: usize = mbvh8_stack_reserve(stack_p, cap_p, sp, layout.MBVH8_STACK_ENTRY_SIZE as i64)
                    codec.write_f64x8(t0_arr, slab_t0)
                    if cnt == 2 {
                        let la8: u8 = ffi.cttz_i8(mask, true)
                        let lb8: u8 = ffi.cttz_i8(mask & (mask - 1), true)
                        let la: i64 = la8 as i64
                        let lb: i64 = lb8 as i64
                        let ta: f64 = mem.load_f64(t0_arr + la as usize * 8)
                        let tb: f64 = mem.load_f64(t0_arr + lb as usize * 8)
                        let a_far: bool = ta > tb
                        let near_l: i64 = if a_far { lb } else { la }
                        let far_l: i64 = if a_far { la } else { lb }
                        let far_t: f64 = if a_far { ta } else { tb }
                        let cn_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + near_l as usize * 4)
                        let cn_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + near_l as usize * 2)
                        let cn_m: i32 = cn_m16 as u16 as i32
                        let cf_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + far_l as usize * 4)
                        let cf_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + far_l as usize * 2)
                        let cf_m: i32 = cf_m16 as u16 as i32
                        if cn_m == 1 {
                            let cn_np: usize = mbvh_nodes + cn_i as i64 as usize * layout.MBVH8_NODE_SIZE
                        }
                        let se2: usize = stk + sp as usize * layout.MBVH8_STACK_ENTRY_SIZE
                        mem.store_i32(se2 + layout.MBVH8_STACK_ENTRY_INDEX, cf_i)
                        mem.store_i32(se2 + layout.MBVH8_STACK_ENTRY_METADATA, cf_m)
                        mem.store_f64(se2 + layout.MBVH8_STACK_ENTRY_FAR_T, far_t)
                        let sp_p2: i64 = sp + 1
                        next_idx = cn_i
                        next_meta = cn_m
                        sp_after = sp_p2
                    } else {
                        if cnt == 3 {
                            let h3_l0_8: u8 = ffi.cttz_i8(mask, true)
                            let h3_r1: u8 = mask & (mask - 1)
                            let h3_l1_8: u8 = ffi.cttz_i8(h3_r1, true)
                            let h3_l2_8: u8 = ffi.cttz_i8(h3_r1 & (h3_r1 - 1), true)
                            let h3_l0: i64 = h3_l0_8 as i64
                            let h3_l1: i64 = h3_l1_8 as i64
                            let h3_l2: i64 = h3_l2_8 as i64
                            let h3_t0: f64 = mem.load_f64(t0_arr + h3_l0 as usize * 8)
                            let h3_t1: f64 = mem.load_f64(t0_arr + h3_l1 as usize * 8)
                            let h3_t2: f64 = mem.load_f64(t0_arr + h3_l2 as usize * 8)
                            let h3_b0: i64 = mem.f64_bits(h3_t0) as i64
                            let h3_b1: i64 = mem.f64_bits(h3_t1) as i64
                            let h3_b2: i64 = mem.f64_bits(h3_t2) as i64
                            let h3_s0: rec.WideKey = vec.shl_key(rec.WideKey { lo: h3_b0, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                            let h3_s1: rec.WideKey = vec.shl_key(rec.WideKey { lo: h3_b1, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                            let h3_s2: rec.WideKey = vec.shl_key(rec.WideKey { lo: h3_b2, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                            let h3_k0: rec.WideKey = vec.or_key(h3_s0, rec.WideKey { lo: h3_l0, hi: 0 })
                            let h3_k1: rec.WideKey = vec.or_key(h3_s1, rec.WideKey { lo: h3_l1, hi: 0 })
                            let h3_k2: rec.WideKey = vec.or_key(h3_s2, rec.WideKey { lo: h3_l2, hi: 0 })
                            let h3_a0: rec.WideKey = vec.umin_key(h3_k0, h3_k1)
                            let h3_a1: rec.WideKey = vec.umax_key(h3_k0, h3_k1)
                            let h3_b1k: rec.WideKey = vec.umin_key(h3_a1, h3_k2)
                            let h3_sk2: rec.WideKey = vec.umax_key(h3_a1, h3_k2)
                            let h3_sk0: rec.WideKey = vec.umin_key(h3_a0, h3_b1k)
                            let h3_sk1: rec.WideKey = vec.umax_key(h3_a0, h3_b1k)
                            let h3_nlw: rec.WideKey = vec.and_key(h3_sk0, rec.WideKey { lo: 7, hi: 0 })
                            let h3_mlw: rec.WideKey = vec.and_key(h3_sk1, rec.WideKey { lo: 7, hi: 0 })
                            let h3_flw: rec.WideKey = vec.and_key(h3_sk2, rec.WideKey { lo: 7, hi: 0 })
                            let h3_nl: i64 = h3_nlw.lo
                            let h3_ml: i64 = h3_mlw.lo
                            let h3_fl: i64 = h3_flw.lo
                            let h3_mt: f64 = mem.f64_from_bits((vec.lshr_key(h3_sk1, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                            let h3_ft: f64 = mem.f64_from_bits((vec.lshr_key(h3_sk2, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                            let n3_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h3_nl as usize * 4)
                            let n3_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h3_nl as usize * 2)
                            let n3_m: i32 = n3_m16 as u16 as i32
                            if n3_m == 1 {
                                let n3_np: usize = mbvh_nodes + n3_i as i64 as usize * layout.MBVH8_NODE_SIZE
                            }
                            let f3_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h3_fl as usize * 4)
                            let f3_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h3_fl as usize * 2)
                            let m3_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h3_ml as usize * 4)
                            let m3_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h3_ml as usize * 2)
                            let sp3_1: i64 = sp + 1
                            let se3_0: usize = stk + sp as usize * layout.MBVH8_STACK_ENTRY_SIZE
                            mem.store_i32(se3_0 + layout.MBVH8_STACK_ENTRY_INDEX, f3_i)
                            mem.store_i32(se3_0 + layout.MBVH8_STACK_ENTRY_METADATA, f3_m16 as u16 as i32)
                            mem.store_f64(se3_0 + layout.MBVH8_STACK_ENTRY_FAR_T, h3_ft)
                            let se3_1: usize = stk + sp3_1 as usize * layout.MBVH8_STACK_ENTRY_SIZE
                            mem.store_i32(se3_1 + layout.MBVH8_STACK_ENTRY_INDEX, m3_i)
                            mem.store_i32(se3_1 + layout.MBVH8_STACK_ENTRY_METADATA, m3_m16 as u16 as i32)
                            mem.store_f64(se3_1 + layout.MBVH8_STACK_ENTRY_FAR_T, h3_mt)
                            let sp_p3: i64 = sp + 2
                            next_idx = n3_i
                            next_meta = n3_m
                            sp_after = sp_p3
                        } else {
                            if cnt == 4 {
                                let h4_l0_8: u8 = ffi.cttz_i8(mask, true)
                                let h4_r1: u8 = mask & (mask - 1)
                                let h4_l1_8: u8 = ffi.cttz_i8(h4_r1, true)
                                let h4_r2: u8 = h4_r1 & (h4_r1 - 1)
                                let h4_l2_8: u8 = ffi.cttz_i8(h4_r2, true)
                                let h4_l3_8: u8 = ffi.cttz_i8(h4_r2 & (h4_r2 - 1), true)
                                let h4_l0: i64 = h4_l0_8 as i64
                                let h4_l1: i64 = h4_l1_8 as i64
                                let h4_l2: i64 = h4_l2_8 as i64
                                let h4_l3: i64 = h4_l3_8 as i64
                                let h4_t0: f64 = mem.load_f64(t0_arr + h4_l0 as usize * 8)
                                let h4_t1: f64 = mem.load_f64(t0_arr + h4_l1 as usize * 8)
                                let h4_t2: f64 = mem.load_f64(t0_arr + h4_l2 as usize * 8)
                                let h4_t3: f64 = mem.load_f64(t0_arr + h4_l3 as usize * 8)
                                let h4_b0: i64 = mem.f64_bits(h4_t0) as i64
                                let h4_b1: i64 = mem.f64_bits(h4_t1) as i64
                                let h4_b2: i64 = mem.f64_bits(h4_t2) as i64
                                let h4_b3: i64 = mem.f64_bits(h4_t3) as i64
                                let h4_s0: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b0, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_s1: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b1, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_s2: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b2, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_s3: rec.WideKey = vec.shl_key(rec.WideKey { lo: h4_b3, hi: 0 }, rec.WideKey { lo: 3, hi: 0 })
                                let h4_k0: rec.WideKey = vec.or_key(h4_s0, rec.WideKey { lo: h4_l0, hi: 0 })
                                let h4_k1: rec.WideKey = vec.or_key(h4_s1, rec.WideKey { lo: h4_l1, hi: 0 })
                                let h4_k2: rec.WideKey = vec.or_key(h4_s2, rec.WideKey { lo: h4_l2, hi: 0 })
                                let h4_k3: rec.WideKey = vec.or_key(h4_s3, rec.WideKey { lo: h4_l3, hi: 0 })
                                let h4_a0: rec.WideKey = vec.umin_key(h4_k0, h4_k1)
                                let h4_a1: rec.WideKey = vec.umax_key(h4_k0, h4_k1)
                                let h4_a2: rec.WideKey = vec.umin_key(h4_k2, h4_k3)
                                let h4_a3: rec.WideKey = vec.umax_key(h4_k2, h4_k3)
                                let h4_sk0: rec.WideKey = vec.umin_key(h4_a0, h4_a2)
                                let h4_c2: rec.WideKey = vec.umax_key(h4_a0, h4_a2)
                                let h4_c1: rec.WideKey = vec.umin_key(h4_a1, h4_a3)
                                let h4_sk3: rec.WideKey = vec.umax_key(h4_a1, h4_a3)
                                let h4_sk1: rec.WideKey = vec.umin_key(h4_c1, h4_c2)
                                let h4_sk2: rec.WideKey = vec.umax_key(h4_c1, h4_c2)
                                let h4_nl0w: rec.WideKey = vec.and_key(h4_sk0, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl1w: rec.WideKey = vec.and_key(h4_sk1, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl2w: rec.WideKey = vec.and_key(h4_sk2, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl3w: rec.WideKey = vec.and_key(h4_sk3, rec.WideKey { lo: 7, hi: 0 })
                                let h4_nl0: i64 = h4_nl0w.lo
                                let h4_nl1: i64 = h4_nl1w.lo
                                let h4_nl2: i64 = h4_nl2w.lo
                                let h4_nl3: i64 = h4_nl3w.lo
                                let h4_ft1: f64 = mem.f64_from_bits((vec.lshr_key(h4_sk1, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                                let h4_ft2: f64 = mem.f64_from_bits((vec.lshr_key(h4_sk2, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                                let h4_ft3: f64 = mem.f64_from_bits((vec.lshr_key(h4_sk3, rec.WideKey { lo: 3, hi: 0 })).lo as u64)
                                let n4_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl0 as usize * 4)
                                let n4_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl0 as usize * 2)
                                let n4_m: i32 = n4_m16 as u16 as i32
                                if n4_m == 1 {
                                    let n4_np: usize = mbvh_nodes + n4_i as i64 as usize * layout.MBVH8_NODE_SIZE
                                }
                                let f4_3i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl3 as usize * 4)
                                let f4_3m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl3 as usize * 2)
                                let f4_2i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl2 as usize * 4)
                                let f4_2m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl2 as usize * 2)
                                let f4_1i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + h4_nl1 as usize * 4)
                                let f4_1m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + h4_nl1 as usize * 2)
                                let sp4_1: i64 = sp + 1
                                let sp4_2: i64 = sp + 2
                                let se4_0: usize = stk + sp as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                mem.store_i32(se4_0 + layout.MBVH8_STACK_ENTRY_INDEX, f4_3i)
                                mem.store_i32(se4_0 + layout.MBVH8_STACK_ENTRY_METADATA, f4_3m16 as u16 as i32)
                                mem.store_f64(se4_0 + layout.MBVH8_STACK_ENTRY_FAR_T, h4_ft3)
                                let se4_1: usize = stk + sp4_1 as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                mem.store_i32(se4_1 + layout.MBVH8_STACK_ENTRY_INDEX, f4_2i)
                                mem.store_i32(se4_1 + layout.MBVH8_STACK_ENTRY_METADATA, f4_2m16 as u16 as i32)
                                mem.store_f64(se4_1 + layout.MBVH8_STACK_ENTRY_FAR_T, h4_ft2)
                                let se4_2: usize = stk + sp4_2 as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                mem.store_i32(se4_2 + layout.MBVH8_STACK_ENTRY_INDEX, f4_1i)
                                mem.store_i32(se4_2 + layout.MBVH8_STACK_ENTRY_METADATA, f4_1m16 as u16 as i32)
                                mem.store_f64(se4_2 + layout.MBVH8_STACK_ENTRY_FAR_T, h4_ft1)
                                let sp_p4: i64 = sp + 3
                                next_idx = n4_i
                                next_meta = n4_m
                                sp_after = sp_p4
                            } else {
                                var em: u8 = mask
                                var ek: i32 = 0
                                var ek1: i32 = 0
                                var si_o: i32 = 0
                                loop {
                                    let el8: u8 = ffi.cttz_i8(em, true)
                                    let etv: f64 = mem.load_f64(t0_arr + el8 as i64 as usize * 8)
                                    let ek64: i64 = ek as i64
                                    mem.store_i32(sort_l + ek64 as usize * 4, el8 as i32)
                                    mem.store_f64(sort_t + ek64 as usize * 8, etv)
                                    ek1 = ek + 1
                                    let em_n: u8 = em & (em - 1)
                                    if em_n == 0 {
                                        si_o = 1
                                        break
                                    }
                                    em = em_n
                                    ek = ek1
                                }
                                while !(si_o >= ek1) {
                                    let so64: i64 = si_o as i64
                                    let key_l: i32 = mem.load_i32(sort_l + so64 as usize * 4)
                                    let key_t: f64 = mem.load_f64(sort_t + so64 as usize * 8)
                                    let sj0: i32 = si_o - 1
                                    var sj: i32 = sj0
                                    while sj >= 0 {
                                        let sj64: i64 = sj as i64
                                        let jt: f64 = mem.load_f64(sort_t + sj64 as usize * 8)
                                        if !(jt < key_t) {
                                            break
                                        }
                                        let jl: i32 = mem.load_i32(sort_l + sj64 as usize * 4)
                                        let sjp1: i64 = sj64 + 1
                                        mem.store_i32(sort_l + sjp1 as usize * 4, jl)
                                        mem.store_f64(sort_t + sjp1 as usize * 8, jt)
                                        let sj_m1: i32 = sj - 1
                                        sj = sj_m1
                                    }
                                    let ins64: i64 = (sj + 1) as i64
                                    mem.store_i32(sort_l + ins64 as usize * 4, key_l)
                                    mem.store_f64(sort_t + ins64 as usize * 8, key_t)
                                    let si_o1: i32 = si_o + 1
                                    si_o = si_o1
                                }
                                let n_push: i32 = ek1 - 1
                                let nl: i32 = mem.load_i32(sort_l + n_push as i64 as usize * 4)
                                let nl64: i64 = nl as i64
                                let nm_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + nl64 as usize * 4)
                                let nm_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + nl64 as usize * 2)
                                let nm_m: i32 = nm_m16 as u16 as i32
                                var pmk: i32 = 0
                                var sp_pm: i64 = 0
                                if nm_m == 1 {
                                    let nm_np: usize = mbvh_nodes + nm_i as i64 as usize * layout.MBVH8_NODE_SIZE
                                    pmk = 0
                                    sp_pm = sp
                                } else {
                                    pmk = 0
                                    sp_pm = sp
                                }
                                loop {
                                    if pmk >= n_push {
                                        next_idx = nm_i
                                        next_meta = nm_m
                                        sp_after = sp_pm
                                        break
                                    }
                                    let pmk64: i64 = pmk as i64
                                    let pl: i32 = mem.load_i32(sort_l + pmk64 as usize * 4)
                                    let pt: f64 = mem.load_f64(sort_t + pmk64 as usize * 8)
                                    let pl64: i64 = pl as i64
                                    let ci: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + pl64 as usize * 4)
                                    let cm16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + pl64 as usize * 2)
                                    let se_pm: usize = stk + sp_pm as usize * layout.MBVH8_STACK_ENTRY_SIZE
                                    mem.store_i32(se_pm + layout.MBVH8_STACK_ENTRY_INDEX, ci)
                                    mem.store_i32(se_pm + layout.MBVH8_STACK_ENTRY_METADATA, cm16 as u16 as i32)
                                    mem.store_f64(se_pm + layout.MBVH8_STACK_ENTRY_FAR_T, pt)
                                    let sp_pm1: i64 = sp_pm + 1
                                    let pmk1: i32 = pmk + 1
                                    pmk = pmk1
                                    sp_pm = sp_pm1
                                }
                            }
                        }
                    }
                }
                cur_idx = next_idx
                cur_meta = next_meta
                sp = sp_after
                continue
            }
            psp = sp
            pop_cur_tm = cur_tm
            pop_ray_init = hs_ray_init
        } else {
            if !hs_ray_init {
                mem.store_f64(hs_rl_p, 0.0)
                codec.write_vec3f(hs_ro_p, ro)
                codec.write_vec3f(hs_rd_p, rd)
            }
            mem.store_f64(hs_tm_p, cur_tm)
            mbvh8_leaf_ext_cold(cur_idx, cur_meta, bvh, pack, 0, hit_state, out_si)
            let ext_tm: f64 = mem.load_f64(hs_tm_p)
            psp = sp
            pop_cur_tm = ext_tm
            pop_ray_init = true
        }
        var exit_pop_loop: i32 = 0
        var sp_popped: i64 = 0
        var pop_ent: usize = 0
        loop {
            if psp <= 0 {
                exit_pop_loop = 0
                break
            }
            sp_popped = psp - 1
            let pop_base: usize = mem.load_usize(stack_p)
            pop_ent = pop_base + sp_popped as usize * layout.MBVH8_STACK_ENTRY_SIZE
            let pop_t: f64 = mem.load_f64(pop_ent + layout.MBVH8_STACK_ENTRY_FAR_T)
            if pop_t > pop_cur_tm {
                psp = sp_popped
                continue
            }
            exit_pop_loop = 1
            break
        }
        if exit_pop_loop == 0 {
            break
        }
        let pop_idx: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_INDEX)
        let pop_meta: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_METADATA)
        cur_idx = pop_idx
        cur_meta = pop_meta
        sp = sp_popped
        cur_tm = pop_cur_tm
        hs_ray_init = pop_ray_init
    }
    let final_stk: usize = mem.load_usize(stack_p)
    let final_cap: i64 = mem.load_i64(cap_p)
    mbvh8_stack_release(final_stk, final_cap)
    let fin_wk: i32 = mem.load_i32(hs_wk_p)
    if fin_wk == 2 {
        let curves_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
        let wcid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
        let wcs: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
        let wcv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
        let wchw: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_HW)
        let wcnh: rec.Vec3f = codec.read_vec3f(hit_state + layout.MBVH8_HIT_STATE_WIN_NHIT)
        let wcvp: usize = curves.curve_resolve(curves_fin, wcid as i64, resolved_curve)
        curves.curve_fill_si(wcvp, wcid, ro, rd, pop_cur_tm, wcs, wcv, wchw, wcnh, out_si)
        return 1
    }
    if fin_wk != 3 {
        let fin_hit: i32 = mem.load_i32(hs_ht_p)
        return fin_hit
    }
    let shapes_fin: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let wsid: i32 = mem.load_i32(hit_state + layout.MBVH8_HIT_STATE_WIN_CID)
    let wbu: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_S)
    let wbv: f64 = mem.load_f64(hit_state + layout.MBVH8_HIT_STATE_WIN_V)
    shapes_ext.bilinear_fill_si(shapes_fin + wsid as i64 as usize * layout.PBRT_SHAPE_SIZE, wsid, rd, pop_cur_tm, wbu, wbv, out_si)
    return 1
}

// Triangle-free multi-level CWBVH8 shadow traversal (e.g. Hair / Curves / BLPs)
fn mbvh8_intersect_p_notri(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let stack_p: usize = mem.stack(8, 8)
    let cap_p: usize = mem.stack(8, 8)
    let inline_stk: usize = mem.stack(1024, 16)
    let cv_prep: usize = mem.stack(layout.CURVE_RAY_PREP_SIZE, 16)
    mem.store_usize(stack_p, inline_stk)
    mem.store_i64(cap_p, 128)
    let mbvh_nodes: usize = mem.load_usize(pack + layout.MBVH8_PACK_MBVH_NODES)
    let hot_curves: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_CURVES)
    let hot_blps: usize = mem.load_usize(pack + layout.MBVH8_PACK_HOT_BLPS)
    let dv0: rec.F64x4 = rec.F64x4 { x: rd.x, y: 0.0, z: 0.0, w: 0.0 }
    let dv1: rec.F64x4 = vec.with_f64x4_1(dv0, rd.y)
    let dv2: rec.F64x4 = vec.with_f64x4_2(dv1, rd.z)
    let dv3: rec.F64x4 = vec.with_f64x4_3(dv2, 1.0)
    let inv_raw: rec.F64x4 = vec.fdiv_f64x4(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, dv3)
    let inv_d4: rec.F64x4 = vec.with_f64x4_3(inv_raw, 0.0)
    let aidx: f64 = ffi.fabs_f64(inv_raw.x)
    let aidy: f64 = ffi.fabs_f64(inv_raw.y)
    let aidz: f64 = ffi.fabs_f64(inv_raw.z)
    let ix_aa: bool = !(aidx < 5.764607523034235e17)
    let iy_aa: bool = !(aidy < 5.764607523034235e17)
    let iz_aa: bool = !(aidz < 5.764607523034235e17)
    let is_aa: bool = (ix_aa || iy_aa) || iz_aa
    let ro4_0: rec.F64x4 = rec.F64x4 { x: ro.x, y: 0.0, z: 0.0, w: 0.0 }
    let ro4_1: rec.F64x4 = vec.with_f64x4_1(ro4_0, ro.y)
    let ro4_2: rec.F64x4 = vec.with_f64x4_2(ro4_1, ro.z)
    let ro4: rec.F64x4 = vec.with_f64x4_3(ro4_2, 0.0)
    let cv_rl_p: usize = cv_prep + layout.CURVE_RAY_PREP_LENGTH
    let cv_ro_p: usize = cv_prep + layout.CURVE_RAY_PREP_ORIGIN
    let cv_rd_p: usize = cv_prep + layout.CURVE_RAY_PREP_RAY_DIRECTION
    var cur_idx: i32 = 0
    var cur_meta: i32 = 1
    var sp: i64 = 0
    var cv_init: bool = false
    var exit_dispatch: i32 = 0
    loop {
        var pop_cv_init: bool = false
        if cur_meta == 1 {
            let mnode: usize = mbvh_nodes + cur_idx as i64 as usize * layout.MBVH8_NODE_SIZE
            let mask: u8 = mbvh8_slab_test_p(mnode, is_aa, ro4, inv_d4, tmax)
            if mask != 0 {
                var next_idx: i32 = 0
                var next_meta: i32 = 0
                var sp_after: i64 = 0
                if (mask & (mask - 1)) == 0 {
                    let l0_8: u8 = ffi.cttz_i8(mask, true)
                    let l0_64: i64 = l0_8 as i64
                    let c0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + l0_64 as usize * 4)
                    let c0_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + l0_64 as usize * 2)
                    let c0_m: i32 = c0_m16 as u16 as i32
                    next_idx = c0_i
                    next_meta = c0_m
                    sp_after = sp
                } else {
                    let stk: usize = mbvh8_stack_reserve(stack_p, cap_p, sp, layout.MBVH8_STACK_ENTRY_P_SIZE as i64)
                    let meta_v: rec.I16x8 = codec.read_i16x8(mnode + layout.MBVH8_NODE_CHILD_META)
                    let is_int_v: rec.Flagx8 = vec.eq_i16x8_to_flagx8(meta_v, rec.I16x8 { lane0: 1, lane1: 1, lane2: 1, lane3: 1, lane4: 1, lane5: 1, lane6: 1, lane7: 1 })
                    let int_bits: u8 = vec.pack_flagx8(is_int_v)
                    let int_hits: u8 = mask & int_bits
                    let leaf_hits: u8 = mask & (int_bits ^ 255)
                    if leaf_hits != 0 {
                        let lf0_8: u8 = ffi.cttz_i8(leaf_hits, true)
                        let lf0_64: i64 = lf0_8 as i64
                        let lf0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + lf0_64 as usize * 4)
                        let lf0_m16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + lf0_64 as usize * 2)
                        let lf0_m: i32 = lf0_m16 as u16 as i32
                        let rem_lf: u8 = leaf_hits & (leaf_hits - 1)
                        var sp_after_ih: i64 = 0
                        if int_hits != 0 {
                            var im: u8 = int_hits
                            var sp_ih: i64 = sp
                            loop {
                                let il8: u8 = ffi.cttz_i8(im, true)
                                let ii: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + il8 as i64 as usize * 4)
                                let se_ih: usize = stk + sp_ih as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
                                mem.store_i32(se_ih + layout.MBVH8_STACK_ENTRY_P_INDEX, ii)
                                mem.store_i32(se_ih + layout.MBVH8_STACK_ENTRY_P_METADATA, 1)
                                let sp_ih1: i64 = sp_ih + 1
                                let im_n: u8 = im & (im - 1)
                                if im_n == 0 {
                                    sp_after_ih = sp_ih1
                                    break
                                }
                                im = im_n
                                sp_ih = sp_ih1
                            }
                        } else {
                            sp_after_ih = sp
                        }
                        if rem_lf != 0 {
                            var lm: u8 = rem_lf
                            var sp_lf: i64 = sp_after_ih
                            loop {
                                let ll8: u8 = ffi.cttz_i8(lm, true)
                                let ll64: i64 = ll8 as i64
                                let li: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + ll64 as usize * 4)
                                let lmv16: i16 = mem.load_i16(mnode + layout.MBVH8_NODE_CHILD_META + ll64 as usize * 2)
                                let se_lf: usize = stk + sp_lf as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
                                mem.store_i32(se_lf + layout.MBVH8_STACK_ENTRY_P_INDEX, li)
                                mem.store_i32(se_lf + layout.MBVH8_STACK_ENTRY_P_METADATA, lmv16 as u16 as i32)
                                let sp_lf1: i64 = sp_lf + 1
                                let lm_n: u8 = lm & (lm - 1)
                                if lm_n != 0 {
                                    lm = lm_n
                                    sp_lf = sp_lf1
                                    continue
                                }
                                next_idx = lf0_i
                                next_meta = lf0_m
                                sp_after = sp_lf1
                                break
                            }
                        } else {
                            next_idx = lf0_i
                            next_meta = lf0_m
                            sp_after = sp_after_ih
                        }
                    } else {
                        let in0_8: u8 = ffi.cttz_i8(int_hits, true)
                        let in0_i: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + in0_8 as i64 as usize * 4)
                        let in0_np: usize = mbvh_nodes + in0_i as i64 as usize * layout.MBVH8_NODE_SIZE
                        let rem_in: u8 = int_hits & (int_hits - 1)
                        var rm: u8 = rem_in
                        var sp_r: i64 = sp
                        loop {
                            let rl8: u8 = ffi.cttz_i8(rm, true)
                            let ri: i32 = mem.load_i32(mnode + layout.MBVH8_NODE_CHILD_IDX + rl8 as i64 as usize * 4)
                            let se_r: usize = stk + sp_r as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
                            mem.store_i32(se_r + layout.MBVH8_STACK_ENTRY_P_INDEX, ri)
                            mem.store_i32(se_r + layout.MBVH8_STACK_ENTRY_P_METADATA, 1)
                            let sp_r1: i64 = sp_r + 1
                            let rm_n: u8 = rm & (rm - 1)
                            if rm_n != 0 {
                                rm = rm_n
                                sp_r = sp_r1
                                continue
                            }
                            next_idx = in0_i
                            next_meta = 1
                            sp_after = sp_r1
                            break
                        }
                    }
                }
                cur_idx = next_idx
                cur_meta = next_meta
                sp = sp_after
                continue
            }
            pop_cv_init = cv_init
        } else {
            if !cv_init {
                mem.store_f64(cv_rl_p, 0.0)
                codec.write_vec3f(cv_ro_p, ro)
                codec.write_vec3f(cv_rd_p, rd)
            }
            let eh: i32 = mbvh8_leaf_ext_p_cold(cur_idx, cur_meta, bvh, pack, 0, tmax, cv_prep)
            if eh != 0 {
                exit_dispatch = 0
                break
            }
            pop_cv_init = true
        }
        if sp <= 0 {
            exit_dispatch = 1
            break
        }
        let sp_popped: i64 = sp - 1
        let pop_base: usize = mem.load_usize(stack_p)
        let pop_ent: usize = pop_base + sp_popped as usize * layout.MBVH8_STACK_ENTRY_P_SIZE
        let pop_idx: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_P_INDEX)
        let pop_meta: i32 = mem.load_i32(pop_ent + layout.MBVH8_STACK_ENTRY_P_METADATA)
        cur_idx = pop_idx
        cur_meta = pop_meta
        sp = sp_popped
        cv_init = pop_cv_init
    }
    let result: i32 = if exit_dispatch == 0 { 1 } else { 0 }
    let final_stk: usize = mem.load_usize(stack_p)
    let final_cap: i64 = mem.load_i64(cap_p)
    mbvh8_stack_release(final_stk, final_cap)
    return result
}

// Thin immutable cap_flags dispatchers (used by both top-level BVH and instanced BLASes.)
fn mbvh8_intersect(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f64, out_si: usize) -> i32 {
    let cap: i32 = mem.load_i32(pack + layout.MBVH8_PACK_CAP_FLAGS)
    let is_lr: bool = (cap & 4) != 0
    let has_tris: bool = (cap & 1) != 0
    if is_lr {
        if has_tris {
            let r_lt: i32 = mbvh8_intersect_leaf_root_tri(bvh, pack, ro, rd, tmax_in, out_si)
            return r_lt
        }
        let r_ln: i32 = mbvh8_intersect_leaf_root_notri(bvh, pack, ro, rd, tmax_in, out_si)
        return r_ln
    }
    if has_tris {
        let r_tt: i32 = mbvh8_intersect_tri(bvh, pack, ro, rd, tmax_in, out_si)
        return r_tt
    }
    let r_tn: i32 = mbvh8_intersect_notri(bvh, pack, ro, rd, tmax_in, out_si)
    return r_tn
}

fn mbvh8_intersect_p(bvh: usize, pack: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let cap: i32 = mem.load_i32(pack + layout.MBVH8_PACK_CAP_FLAGS)
    let is_lr: bool = (cap & 4) != 0
    let has_tris: bool = (cap & 1) != 0
    if is_lr {
        if has_tris {
            let r_lt: i32 = mbvh8_intersect_p_leaf_root_tri(bvh, pack, ro, rd, tmax)
            return r_lt
        }
        let r_ln: i32 = mbvh8_intersect_p_leaf_root_notri(bvh, pack, ro, rd, tmax)
        return r_ln
    }
    if has_tris {
        let r_tt: i32 = mbvh8_intersect_p_tri(bvh, pack, ro, rd, tmax)
        return r_tt
    }
    let r_tn: i32 = mbvh8_intersect_p_notri(bvh, pack, ro, rd, tmax)
    return r_tn
}

fn bvh_bin_intersect_cold(bvh: usize, nodes: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f64, out_si: usize) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let stack: usize = mem.stack(512, 4)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let meshes: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let shapes_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let curves_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
    let idx: f64 = 1.0 / rd.x
    let idy: f64 = 1.0 / rd.y
    let idz: f64 = 1.0 / rd.z
    let inv_d: rec.Vec3f = linalg_shims.vec3_make(idx, idy, idz)
    let nx: bool = idx < 0.0
    let ny: bool = idy < 0.0
    let nz: bool = idz < 0.0
    let b1: i32 = ny as i32 << 1
    let b2: i32 = nz as i32 << 2
    let neg_mask: i32 = (nx as i32 | b1) | b2
    var cur: i32 = 0
    var sp: i32 = 0
    var tmax: f64 = tmax_in
    var hit: i32 = 0
    var phit: i32 = 0
    loop {
        var visit_pop: bool = false
        let node_p: usize = nodes + cur as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
        let box_hit: i32 = linalg_shims.bounds3_intersects_ray(node_p, ro, inv_d, tmax, neg_mask)
        var ptmax: f64 = 0.0
        var cur_n: i32 = 0
        var sp_n: i32 = 0
        var tmax_n: f64 = 0.0
        var hit_n: i32 = 0
        if box_hit != 0 {
            let np16: i16 = mem.load_i16(node_p + layout.LINEAR_BVH_NODE_COUNT)
            let np: i32 = np16 as u16 as i32
            if np > 0 {
                let first_p: i32 = mem.load_i32(node_p + layout.LINEAR_BVH_NODE_OFFSET)
                let end_p: i32 = first_p + np
                var pi: i32 = first_p
                var lt: f64 = tmax
                var lh: i32 = hit
                loop {
                    let pref: usize = prims + pi as i64 as usize * layout.BVH_PRIM_REF_SIZE
                    let mid: i32 = mem.load_i32(pref + layout.BVH_PRIM_REF_MESH_ID)
                    let tid: i32 = mem.load_i32(pref + layout.BVH_PRIM_REF_TRIANGLE_ID)
                    var th: i32 = 0
                    if mid >= 0 {
                        let th_t: i32 = shapes.tri_intersect(meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE, mid, tid, ro, rd, lt, out_si)
                        th = th_t
                    } else {
                        let is_sh: bool = mid == -1
                        let tid64: i64 = tid as i64
                        if is_sh {
                            let th_s: i32 = shapes.shape_intersect(shapes_2 + tid64 as usize * layout.PBRT_SHAPE_SIZE, tid, ro, rd, lt, out_si)
                            th = th_s
                        } else {
                            let cv_p: usize = curves.curve_resolve(curves_2, tid64, resolved_curve)
                            let th_c: i32 = curves.curve_intersect(cv_p, tid, ro, rd, lt, out_si)
                            th = th_c
                        }
                    }
                    var lt_n: f64 = 0.0
                    var lh_n: i32 = 0
                    if th != 0 {
                        let new_t: f64 = mem.load_f64(out_si + layout.SURFACE_INTERACTION_T)
                        lt_n = new_t
                        lh_n = 1
                    } else {
                        lt_n = lt
                        lh_n = lh
                    }
                    let pi1: i32 = pi + 1
                    if !(pi1 < end_p) {
                        ptmax = lt_n
                        phit = lh_n
                        break
                    }
                    pi = pi1
                    lt = lt_n
                    lh = lh_n
                }
                visit_pop = true
            } else {
                let sec: i32 = mem.load_i32(node_p + layout.LINEAR_BVH_NODE_OFFSET)
                let ax8: u8 = mem.load_u8(node_p + layout.LINEAR_BVH_NODE_AXIS)
                let go_right_first: bool = ((neg_mask as u32 >> ax8 as i32 as u32) as i32 & 1) != 0
                let left_c: i32 = cur + 1
                let push_c: i32 = if go_right_first { left_c } else { sec }
                let next_c: i32 = if go_right_first { sec } else { left_c }
                if sp < 128 {
                    mem.store_i32(stack + sp as i64 as usize * 4, push_c)
                    let sp1: i32 = sp + 1
                    cur_n = next_c
                    sp_n = sp1
                    tmax_n = tmax
                    hit_n = hit
                } else {
                    cur_n = next_c
                    sp_n = sp
                    tmax_n = tmax
                    hit_n = hit
                }
            }
        } else {
            ptmax = tmax
            phit = hit
            visit_pop = true
        }
        if visit_pop {
            if sp == 0 {
                break
            }
            let spm1: i32 = sp - 1
            let pop_c: i32 = mem.load_i32(stack + spm1 as i64 as usize * 4)
            cur_n = pop_c
            sp_n = spm1
            tmax_n = ptmax
            hit_n = phit
        }
        cur = cur_n
        sp = sp_n
        tmax = tmax_n
        hit = hit_n
    }
    return phit
}

fn bvh_bin_intersect_p_cold(bvh: usize, nodes: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let resolved_curve: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let stack: usize = mem.stack(512, 4)
    let prims: usize = mem.load_usize(bvh + layout.PBRT_BVH_PRIMS)
    let meshes: usize = mem.load_usize(bvh + layout.PBRT_BVH_MESHES)
    let shapes_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_SHAPES)
    let curves_2: usize = mem.load_usize(bvh + layout.PBRT_BVH_CURVES)
    let idx: f64 = 1.0 / rd.x
    let idy: f64 = 1.0 / rd.y
    let idz: f64 = 1.0 / rd.z
    let inv_d: rec.Vec3f = linalg_shims.vec3_make(idx, idy, idz)
    let nx: bool = idx < 0.0
    let ny: bool = idy < 0.0
    let nz: bool = idz < 0.0
    let b1: i32 = ny as i32 << 1
    let b2: i32 = nz as i32 << 2
    let neg_mask: i32 = (nx as i32 | b1) | b2
    var cur: i32 = 0
    var sp: i32 = 0
    var exit_trav_loop: i32 = 0
    loop {
        var visit_pop: bool = false
        let node_p: usize = nodes + cur as i64 as usize * layout.LINEAR_BVH_NODE_SIZE
        let box_hit: i32 = linalg_shims.bounds3_intersects_ray(node_p, ro, inv_d, tmax, neg_mask)
        var cur_n: i32 = 0
        var sp_n: i32 = 0
        if box_hit != 0 {
            let np16: i16 = mem.load_i16(node_p + layout.LINEAR_BVH_NODE_COUNT)
            let np: i32 = np16 as u16 as i32
            if np > 0 {
                let first_p: i32 = mem.load_i32(node_p + layout.LINEAR_BVH_NODE_OFFSET)
                let end_p: i32 = first_p + np
                var pi: i32 = first_p
                var exit_leaf_loop: i32 = 0
                loop {
                    let pref: usize = prims + pi as i64 as usize * layout.BVH_PRIM_REF_SIZE
                    let mid: i32 = mem.load_i32(pref + layout.BVH_PRIM_REF_MESH_ID)
                    let tid: i32 = mem.load_i32(pref + layout.BVH_PRIM_REF_TRIANGLE_ID)
                    var th: i32 = 0
                    if mid >= 0 {
                        let th_t: i32 = shapes.tri_intersect_p(meshes + mid as i64 as usize * layout.PBRT_TRI_MESH_SIZE, tid, ro, rd, tmax)
                        th = th_t
                    } else {
                        let is_sh: bool = mid == -1
                        let tid64: i64 = tid as i64
                        if is_sh {
                            let th_s: i32 = shapes.shape_intersect_p(shapes_2 + tid64 as usize * layout.PBRT_SHAPE_SIZE, ro, rd, tmax)
                            th = th_s
                        } else {
                            let cv_p: usize = curves.curve_resolve(curves_2, tid64, resolved_curve)
                            let th_c: i32 = curves.curve_intersect_p(cv_p, ro, rd, tmax)
                            th = th_c
                        }
                    }
                    if th != 0 {
                        exit_leaf_loop = 0
                        break
                    }
                    let pi1: i32 = pi + 1
                    if pi1 < end_p {
                        pi = pi1
                        continue
                    }
                    exit_leaf_loop = 1
                    break
                }
                if exit_leaf_loop == 0 {
                    exit_trav_loop = 0
                    break
                }
                visit_pop = true
            } else {
                let sec: i32 = mem.load_i32(node_p + layout.LINEAR_BVH_NODE_OFFSET)
                let ax8: u8 = mem.load_u8(node_p + layout.LINEAR_BVH_NODE_AXIS)
                let go_right_first: bool = ((neg_mask as u32 >> ax8 as i32 as u32) as i32 & 1) != 0
                let left_c: i32 = cur + 1
                let push_c: i32 = if go_right_first { left_c } else { sec }
                let next_c: i32 = if go_right_first { sec } else { left_c }
                if sp < 128 {
                    mem.store_i32(stack + sp as i64 as usize * 4, push_c)
                    let sp1: i32 = sp + 1
                    cur_n = next_c
                    sp_n = sp1
                } else {
                    cur_n = next_c
                    sp_n = sp
                }
            }
        } else {
            visit_pop = true
        }
        if visit_pop {
            if sp == 0 {
                exit_trav_loop = 1
                break
            }
            let spm1: i32 = sp - 1
            let pop_c: i32 = mem.load_i32(stack + spm1 as i64 as usize * 4)
            cur_n = pop_c
            sp_n = spm1
        }
        cur = cur_n
        sp = sp_n
    }
    return (exit_trav_loop == 0) as i32
}

pub fn bvh_intersect(bvh: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax_in: f64, out_si: usize) -> i32 {
    let rx_z: f64 = rd.x
    let ry_z: f64 = rd.y
    let rz_z: f64 = rd.z
    let rl0: f64 = rx_z * rx_z
    let rl1: f64 = ry_z * ry_z
    let rl2: f64 = rz_z * rz_z
    let rd_bad: bool = !(((rl0 + rl1) + rl2) > 0.0)
    let ro_nan: bool = ((ro.x + ro.y) + ro.z) != ((ro.x + ro.y) + ro.z) || 0.0 != 0.0
    let tm_bad: bool = !(tmax_in > 0.0)
    if (rd_bad || ro_nan) || tm_bad {
        return 0
    }
    let nodes: usize = mem.load_usize(bvh + layout.PBRT_BVH_NODES)
    let n_nodes: i32 = mem.load_i32(bvh + layout.PBRT_BVH_N_NODES)
    let is_mbvh8: bool = n_nodes < 0
    let nonnull_n: bool = nodes != 0
    if is_mbvh8 && nonnull_n {
        let mr: i32 = mbvh8_intersect(bvh, nodes, ro, rd, tmax_in, out_si)
        return mr
    }
    let kd: usize = mem.load_usize(bvh + layout.PBRT_BVH_KDTREE)
    if kd != 0 {
        let kdr: i32 = accel_extra.kdtree_intersect(bvh, ro, rd, tmax_in, out_si)
        return kdr
    }
    if !((n_nodes > 0) && nonnull_n) {
        return 0
    }
    let br_v: i32 = bvh_bin_intersect_cold(bvh, nodes, ro, rd, tmax_in, out_si)
    return br_v
}

pub fn bvh_intersect_p(bvh: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64) -> i32 {
    let rx_zp: f64 = rd.x
    let ry_zp: f64 = rd.y
    let rz_zp: f64 = rd.z
    let rl0p: f64 = rx_zp * rx_zp
    let rl1p: f64 = ry_zp * ry_zp
    let rl2p: f64 = rz_zp * rz_zp
    let rd_badp: bool = !(((rl0p + rl1p) + rl2p) > 0.0)
    let ro_nanp: bool = ((ro.x + ro.y) + ro.z) != ((ro.x + ro.y) + ro.z) || 0.0 != 0.0
    let tm_badp: bool = !(tmax > 0.0)
    if (rd_badp || ro_nanp) || tm_badp {
        return 0
    }
    let nodes: usize = mem.load_usize(bvh + layout.PBRT_BVH_NODES)
    let n_nodes: i32 = mem.load_i32(bvh + layout.PBRT_BVH_N_NODES)
    let is_mbvh8_p: bool = n_nodes < 0
    let nonnull_np: bool = nodes != 0
    if is_mbvh8_p && nonnull_np {
        let mrp: i32 = mbvh8_intersect_p(bvh, nodes, ro, rd, tmax)
        return mrp
    }
    let kd: usize = mem.load_usize(bvh + layout.PBRT_BVH_KDTREE)
    if kd != 0 {
        let kdr: i32 = accel_extra.kdtree_intersect_p(bvh, ro, rd, tmax)
        return kdr
    }
    if !((n_nodes > 0) && nonnull_np) {
        return 0
    }
    let br_p: i32 = bvh_bin_intersect_p_cold(bvh, nodes, ro, rd, tmax)
    return br_p
}
