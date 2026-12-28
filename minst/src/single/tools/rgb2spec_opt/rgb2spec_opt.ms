use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use runtime.args_log
use std.native as mem
use tables.rgb2spec_opt_tables

fn cie_interp(data_value: usize, x_in: f64) -> f64 {
    let x0: f64 = x_in - 360.0
    let x: f64 = x0 * (94.0 / 470.0)
    let off0: i32 = x as i32
    let off1: i32 = if off0 < 0 { 0 } else { off0 }
    let off: i32 = if off1 > 93 { 93 } else { off1 }
    let w: f64 = x - off as f64
    let omw: f64 = 1.0 - w
    let idx0: i64 = off as i64
    let idx1: i64 = idx0 + 1
    let v0: f64 = mem.load_f64(data_value + idx0 as usize * 8)
    let v1: f64 = mem.load_f64(data_value + idx1 as usize * 8)
    let t1: f64 = w * v1
    return t1 + (omw * v0)
}

fn sigmoid_f64(x: f64) -> f64 {
    let sq: f64 = ffi.sqrt_f64(1.0 + (x * x))
    return ((0.5 * x) / sq) + 0.5
}

fn smoothstep_f64(x: f64) -> f64 {
    let x2: f64 = x * x
    return x2 * (3.0 + (-2.0 * x))
}

fn lab_cbrt(x: f64) -> f64 {
    let bits: i64 = mem.f64_bits(x) as i64
    let biased: i64 = (bits as u64 >> 52 as u64) as i64
    if biased == 2047 {
        return x
    }
    let e: i64 = biased - 1022
    let m: f64 = mem.f64_from_bits(((bits & 4503599627370495) | 4602678819172646912) as u64)
    let y1: f64 = (((-0.14526389938548637 * m) + 0.7849323449766392) * m) + -1.8346927748361308
    let y4: f64 = (((((y1 * m) + 2.4469312256353444) * m) + -2.114994941673713) * m) + 1.508191937815849
    let y5: f64 = (y4 * m) + 0.35489576504391984
    let cube: f64 = (y5 * y5) * y5
    let twom: f64 = m + m
    let twoc: f64 = cube + cube
    let num: f64 = y5 * (twom + cube)
    let root: f64 = num / (m + twoc)
    let q: i64 = e / 3
    let scale: f64 = mem.load_f64(rgb2spec_opt_tables.lab_scale() + ((e % 3) + 2) as usize * 8)
    let power: f64 = mem.f64_from_bits(((q + 1023) << 52) as u64)
    return (root * scale) * power
}

fn lab_f(t: f64) -> f64 {
    let delta: f64 = 6.0 / 29.0
    let d2: f64 = delta * delta
    if t > (d2 * delta) {
        let c: f64 = lab_cbrt(t)
        return c
    }
    let q: f64 = t / (d2 * 3.0)
    return q + (4.0 / 29.0)
}

fn cie_lab(p: usize) {
    let m: usize = mem.load_usize(rgb2spec_opt_tables.rgb_to_xyz_ptr())
    let p0: f64 = mem.load_f64(p)
    let p1p: usize = p + 8
    let p2p: usize = p + 16
    let p1: f64 = mem.load_f64(p1p)
    let p2: f64 = mem.load_f64(p2p)
    let m00: f64 = mem.load_f64(m)
    let m01: f64 = mem.load_f64(m + 8)
    let m02: f64 = mem.load_f64(m + 16)
    let m10: f64 = mem.load_f64(m + 24)
    let m11: f64 = mem.load_f64(m + 32)
    let m12: f64 = mem.load_f64(m + 40)
    let m20: f64 = mem.load_f64(m + 48)
    let m21: f64 = mem.load_f64(m + 56)
    let m22: f64 = mem.load_f64(m + 64)
    let x0: f64 = p0 * m00
    let x1: f64 = x0 + (p1 * m01)
    let X: f64 = x1 + (p2 * m02)
    let y0: f64 = p0 * m10
    let y1: f64 = y0 + (p1 * m11)
    let Y: f64 = y1 + (p2 * m12)
    let z0: f64 = p0 * m20
    let z1: f64 = z0 + (p1 * m21)
    let Z: f64 = z1 + (p2 * m22)
    let Xw: f64 = mem.load_f64(rgb2spec_opt_tables.xyz_whitepoint())
    let Yw: f64 = mem.load_f64(rgb2spec_opt_tables.xyz_whitepoint() + 8)
    let Zw: f64 = mem.load_f64(rgb2spec_opt_tables.xyz_whitepoint() + 16)
    let rx: f64 = X / Xw
    let ry: f64 = Y / Yw
    let rz: f64 = Z / Zw
    let fx: f64 = lab_f(rx)
    let fy: f64 = lab_f(ry)
    let fz: f64 = lab_f(rz)
    let L: f64 = -16.0 + (116.0 * fy)
    let a: f64 = 500.0 * (fx - fy)
    let b: f64 = 200.0 * (fy - fz)
    mem.store_f64(p, L)
    mem.store_f64(p1p, a)
    mem.store_f64(p2p, b)
}

fn lup_decompose_3(A_rows: usize, P: usize, tol: f64) -> i32 {
    let p3p: usize = P + 12
    mem.store_i32(P, 0)
    mem.store_i32(P + 4, 1)
    mem.store_i32(P + 8, 2)
    mem.store_i32(p3p, 3)
    var i: i64 = 0
    var exit_outer: i32 = 0
    loop {
        if i >= 3 {
            exit_outer = 0
            break
        }
        var k: i64 = i
        var maxA: f64 = 0.0
        var imax: i64 = i
        var maxA_n: f64 = 0.0
        var imax_n: i64 = 0
        loop {
            let rk_ptr: usize = mem.load_usize(A_rows + k as usize * 8)
            let aki: f64 = mem.load_f64(rk_ptr + i as usize * 8)
            let absA: f64 = ffi.fabs_f64(aki)
            let gt: bool = absA > maxA
            maxA_n = if gt { absA } else { maxA }
            imax_n = if gt { k } else { imax }
            let k1: i64 = k + 1
            if !(k1 < 3) {
                break
            }
            k = k1
            maxA = maxA_n
            imax = imax_n
        }
        if !(maxA_n >= tol) {
            exit_outer = 1
            break
        }
        if imax_n != i {
            let pip: usize = P + i as usize * 4
            let pmp: usize = P + imax_n as usize * 4
            let pi: i32 = mem.load_i32(pip)
            let pm: i32 = mem.load_i32(pmp)
            mem.store_i32(pip, pm)
            mem.store_i32(pmp, pi)
            let aip: usize = A_rows + i as usize * 8
            let amp: usize = A_rows + imax_n as usize * 8
            let ai: usize = mem.load_usize(aip)
            let am: usize = mem.load_usize(amp)
            mem.store_usize(aip, am)
            mem.store_usize(amp, ai)
            let pn: i32 = mem.load_i32(p3p)
            mem.store_i32(p3p, pn + 1)
        }
        let ri_p: usize = mem.load_usize(A_rows + i as usize * 8)
        let aii: f64 = mem.load_f64(ri_p + i as usize * 8)
        let j0: i64 = i + 1
        if j0 < 3 {
            var j: i64 = j0
            loop {
                let rj_p: usize = mem.load_usize(A_rows + j as usize * 8)
                let aji_p: usize = rj_p + i as usize * 8
                let aji0: f64 = mem.load_f64(aji_p)
                let aji: f64 = aji0 / aii
                mem.store_f64(aji_p, aji)
                let ek0: i64 = i + 1
                if ek0 < 3 {
                    var ek: i64 = ek0
                    loop {
                        let ajk_p: usize = rj_p + ek as usize * 8
                        let ajk: f64 = mem.load_f64(ajk_p)
                        let aik: f64 = mem.load_f64(ri_p + ek as usize * 8)
                        mem.store_f64(ajk_p, ajk + (-aji * aik))
                        let ek1: i64 = ek + 1
                        if !(ek1 < 3) {
                            break
                        }
                        ek = ek1
                    }
                }
                let j1: i64 = j + 1
                if !(j1 < 3) {
                    break
                }
                j = j1
            }
        }
        let i1: i64 = i + 1
        i = i1
    }
    return (exit_outer == 0) as i32
}

fn lup_solve_3(A_rows: usize, P: usize, b: usize, x: usize) {
    let p0: i32 = mem.load_i32(P)
    let p1: i32 = mem.load_i32(P + 4)
    let p2: i32 = mem.load_i32(P + 8)
    let y0: f64 = mem.load_f64(b + p0 as i64 as usize * 8)
    let b1: f64 = mem.load_f64(b + p1 as i64 as usize * 8)
    let b2: f64 = mem.load_f64(b + p2 as i64 as usize * 8)
    let r0: usize = mem.load_usize(A_rows)
    let r1: usize = mem.load_usize(A_rows + 8)
    let r2: usize = mem.load_usize(A_rows + 16)
    let a10: f64 = mem.load_f64(r1)
    let y1: f64 = b1 + (-a10 * y0)
    let a20: f64 = mem.load_f64(r2)
    let a21: f64 = mem.load_f64(r2 + 8)
    let na20: f64 = -a20
    let na21: f64 = -a21
    let y2a: f64 = b2 + (na20 * y0)
    let y2: f64 = y2a + (na21 * y1)
    let a22: f64 = mem.load_f64(r2 + 16)
    let x2: f64 = y2 / a22
    let a11: f64 = mem.load_f64(r1 + 8)
    let a12: f64 = mem.load_f64(r1 + 16)
    let x1: f64 = (y1 + (-a12 * x2)) / a11
    let a00: f64 = mem.load_f64(r0)
    let a01: f64 = mem.load_f64(r0 + 8)
    let a02: f64 = mem.load_f64(r0 + 16)
    let na01: f64 = -a01
    let na02: f64 = -a02
    let x0a: f64 = y0 + (na01 * x1)
    mem.store_f64(x, (x0a + (na02 * x2)) / a00)
    mem.store_f64(x + 8, x1)
    mem.store_f64(x + 16, x2)
}

fn init_tables(gamut_value: i32) {
    let xyz: usize = mem.stack(24, 8)
    mem.store_f64(rgb2spec_opt_tables.xyz_whitepoint(), 0.0)
    let wp1: usize = rgb2spec_opt_tables.xyz_whitepoint() + 8
    let wp2: usize = rgb2spec_opt_tables.xyz_whitepoint() + 16
    mem.store_f64(wp1, 0.0)
    mem.store_f64(wp2, 0.0)
    var ci: i64 = 0
    loop {
        mem.store_f64(rgb2spec_opt_tables.rgb_tbl() + ci as usize * 8, 0.0)
        mem.store_f64(rgb2spec_opt_tables.rgb_tbl() + 2264 + ci as usize * 8, 0.0)
        mem.store_f64(rgb2spec_opt_tables.rgb_tbl() + 4528 + ci as usize * 8, 0.0)
        let ci1: i64 = ci + 1
        if !(ci1 < 283) {
            break
        }
        ci = ci1
    }
    var illum: usize = 0
    var x2r: usize = 0
    var r2x: usize = 0
    match gamut_value {
        1 => {
            illum = rgb2spec_opt_tables.cie_d50()
            x2r = rgb2spec_opt_tables.xyz_to_prophoto_rgb()
            r2x = rgb2spec_opt_tables.prophoto_rgb_to_xyz()
        }
        2 => {
            illum = rgb2spec_opt_tables.cie_d60()
            x2r = rgb2spec_opt_tables.xyz_to_aces2065_1()
            r2x = rgb2spec_opt_tables.aces2065_1_to_xyz()
        }
        3 => {
            illum = rgb2spec_opt_tables.cie_d65()
            x2r = rgb2spec_opt_tables.xyz_to_rec2020()
            r2x = rgb2spec_opt_tables.rec2020_to_xyz()
        }
        4 => {
            illum = rgb2spec_opt_tables.cie_e()
            x2r = rgb2spec_opt_tables.xyz_to_ergb()
            r2x = rgb2spec_opt_tables.ergb_to_xyz()
        }
        5 => {
            illum = rgb2spec_opt_tables.cie_e()
            x2r = rgb2spec_opt_tables.xyz_to_xyz()
            r2x = rgb2spec_opt_tables.xyz_to_xyz()
        }
        6 => {
            illum = rgb2spec_opt_tables.cie_d65()
            x2r = rgb2spec_opt_tables.xyz_to_dcip3()
            r2x = rgb2spec_opt_tables.dcip3_to_xyz()
        }
        _ => {
            illum = rgb2spec_opt_tables.cie_d65()
            x2r = rgb2spec_opt_tables.xyz_to_srgb()
            r2x = rgb2spec_opt_tables.srgb_to_xyz()
        }
    }
    mem.store_usize(rgb2spec_opt_tables.xyz_to_rgb_ptr(), x2r)
    mem.store_usize(rgb2spec_opt_tables.rgb_to_xyz_ptr(), r2x)
    let h: f64 = 470.0 / 282.0
    let base_w: f64 = 0.375 * h
    var i: i64 = 0
    loop {
        let lam: f64 = 360.0 + (i as f64 * h)
        let lam_n: f64 = (lam - 360.0) / 470.0
        mem.store_f64(rgb2spec_opt_tables.lambda_norm() + i as usize * 8, lam_n)
        let vx: f64 = cie_interp(rgb2spec_opt_tables.cie_x(), lam)
        let vy: f64 = cie_interp(rgb2spec_opt_tables.cie_y(), lam)
        let vz: f64 = cie_interp(rgb2spec_opt_tables.cie_z(), lam)
        let I: f64 = cie_interp(illum, lam)
        mem.store_f64(xyz, vx)
        mem.store_f64(xyz + 8, vy)
        mem.store_f64(xyz + 16, vz)
        let is0: bool = i == 0
        let is_edge: bool = is0 || (i == 282)
        let w: f64 = if is_edge { base_w } else { base_w * (if ((i - 1) % 3) == 2 { 2.0 } else { 3.0 }) }
        let w0: f64 = mem.load_f64(rgb2spec_opt_tables.xyz_whitepoint())
        let w1: f64 = mem.load_f64(wp1)
        let w2: f64 = mem.load_f64(wp2)
        let vxI: f64 = vx * I
        let vyI: f64 = vy * I
        let vzI: f64 = vz * I
        let w0n: f64 = w0 + (vxI * w)
        let w1n: f64 = w1 + (vyI * w)
        let w2n: f64 = w2 + (vzI * w)
        mem.store_f64(rgb2spec_opt_tables.xyz_whitepoint(), w0n)
        mem.store_f64(wp1, w1n)
        mem.store_f64(wp2, w2n)
        var k: i64 = 0
        loop {
            let row_off: i64 = k * 3
            let r1_off: i64 = row_off + 1
            let r2_off: i64 = row_off + 2
            let m0: f64 = mem.load_f64(x2r + row_off as usize * 8)
            let m1: f64 = mem.load_f64(x2r + r1_off as usize * 8)
            let m2: f64 = mem.load_f64(x2r + r2_off as usize * 8)
            let tp: usize = rgb2spec_opt_tables.rgb_tbl() + k as usize * 2264 + i as usize * 8
            let prev: f64 = mem.load_f64(tp)
            let nv0: f64 = prev + (((m0 * vx) * I) * w)
            let nv1: f64 = nv0 + (((m1 * vy) * I) * w)
            mem.store_f64(tp, nv1 + (((m2 * vz) * I) * w))
            let k1: i64 = k + 1
            if !(k1 < 3) {
                break
            }
            k = k1
        }
        let i1: i64 = i + 1
        if !(i1 < 283) {
            break
        }
        i = i1
    }
}

fn eval_residual(coeffs: usize, rgb: usize, residual: usize) {
    let out: usize = mem.stack(24, 8)
    let c0: f64 = mem.load_f64(coeffs)
    let c1: f64 = mem.load_f64(coeffs + 8)
    let c2: f64 = mem.load_f64(coeffs + 16)
    var i: i64 = 0
    var o0: f64 = 0.0
    var o1: f64 = 0.0
    var o2: f64 = 0.0
    var o0n: f64 = 0.0
    var o1n: f64 = 0.0
    var o2n: f64 = 0.0
    loop {
        let lam: f64 = mem.load_f64(rgb2spec_opt_tables.lambda_norm() + i as usize * 8)
        let s: f64 = sigmoid_f64(c2 + ((c1 + (c0 * lam)) * lam))
        let r0: f64 = mem.load_f64(rgb2spec_opt_tables.rgb_tbl() + i as usize * 8)
        let r1: f64 = mem.load_f64(rgb2spec_opt_tables.rgb_tbl() + 2264 + i as usize * 8)
        let r2: f64 = mem.load_f64(rgb2spec_opt_tables.rgb_tbl() + 4528 + i as usize * 8)
        let p0s: f64 = r0 * s
        let p1s: f64 = r1 * s
        let p2s: f64 = r2 * s
        o0n = o0 + p0s
        o1n = o1 + p1s
        o2n = o2 + p2s
        let i1: i64 = i + 1
        if !(i1 < 283) {
            break
        }
        i = i1
        o0 = o0n
        o1 = o1n
        o2 = o2n
    }
    let out1p: usize = out + 8
    let out2p: usize = out + 16
    mem.store_f64(out, o0n)
    mem.store_f64(out1p, o1n)
    mem.store_f64(out2p, o2n)
    cie_lab(out)
    let rgb0: f64 = mem.load_f64(rgb)
    let rgb1: f64 = mem.load_f64(rgb + 8)
    let rgb2: f64 = mem.load_f64(rgb + 16)
    let res1p: usize = residual + 8
    let res2p: usize = residual + 16
    mem.store_f64(residual, rgb0)
    mem.store_f64(res1p, rgb1)
    mem.store_f64(res2p, rgb2)
    cie_lab(residual)
    let l0: f64 = mem.load_f64(out)
    let l1: f64 = mem.load_f64(out1p)
    let l2: f64 = mem.load_f64(out2p)
    let t0: f64 = mem.load_f64(residual)
    let t1: f64 = mem.load_f64(res1p)
    let t2: f64 = mem.load_f64(res2p)
    let d0: f64 = t0 - l0
    let d1: f64 = t1 - l1
    let d2: f64 = t2 - l2
    mem.store_f64(residual, d0)
    mem.store_f64(res1p, d1)
    mem.store_f64(res2p, d2)
}

fn eval_jacobian(coeffs: usize, rgb: usize, J_rows: usize) {
    let r0: usize = mem.stack(24, 8)
    let r1: usize = mem.stack(24, 8)
    let tmp: usize = mem.stack(24, 8)
    let c0: f64 = mem.load_f64(coeffs)
    let c1: f64 = mem.load_f64(coeffs + 8)
    let c2: f64 = mem.load_f64(coeffs + 16)
    let t1p: usize = tmp + 8
    let t2p: usize = tmp + 16
    let two_eps: f64 = 2.0 * 0.0001
    var i: i64 = 0
    loop {
        mem.store_f64(tmp, c0)
        mem.store_f64(t1p, c1)
        mem.store_f64(t2p, c2)
        let tip: usize = tmp + i as usize * 8
        let base_v: f64 = mem.load_f64(tip)
        mem.store_f64(tip, base_v - 0.0001)
        eval_residual(tmp, rgb, r0)
        mem.store_f64(tmp, c0)
        mem.store_f64(t1p, c1)
        mem.store_f64(t2p, c2)
        mem.store_f64(tip, base_v + 0.0001)
        eval_residual(tmp, rgb, r1)
        let jr0: usize = mem.load_usize(J_rows)
        let jr1: usize = mem.load_usize(J_rows + 8)
        let jr2: usize = mem.load_usize(J_rows + 16)
        let a0: f64 = mem.load_f64(r0)
        let b0: f64 = mem.load_f64(r1)
        let q0: f64 = (b0 - a0) / two_eps
        mem.store_f64(jr0 + i as usize * 8, q0)
        let a1: f64 = mem.load_f64(r0 + 8)
        let b1: f64 = mem.load_f64(r1 + 8)
        let q1: f64 = (b1 - a1) / two_eps
        mem.store_f64(jr1 + i as usize * 8, q1)
        let a2: f64 = mem.load_f64(r0 + 16)
        let b2: f64 = mem.load_f64(r1 + 16)
        let q2: f64 = (b2 - a2) / two_eps
        mem.store_f64(jr2 + i as usize * 8, q2)
        let i1: i64 = i + 1
        if !(i1 < 3) {
            break
        }
        i = i1
    }
}

fn gauss_newton(rgb: usize, coeffs: usize, it: i32) -> i32 {
    let J_data: usize = mem.stack(72, 8)
    let J_rows: usize = mem.stack(24, 8)
    let residual: usize = mem.stack(24, 8)
    let x: usize = mem.stack(24, 8)
    let P: usize = mem.stack(16, 4)
    let row1: usize = J_data + 24
    let row2: usize = J_data + 48
    let jr1p: usize = J_rows + 8
    let jr2p: usize = J_rows + 16
    let res1p: usize = residual + 8
    let res2p: usize = residual + 16
    let x1p: usize = x + 8
    let x2p: usize = x + 16
    let c1p: usize = coeffs + 8
    let c2p: usize = coeffs + 16
    var i: i32 = 0
    var exit_loop: i32 = 0
    loop {
        if i >= it {
            exit_loop = 0
            break
        }
        mem.store_usize(J_rows, J_data)
        mem.store_usize(jr1p, row1)
        mem.store_usize(jr2p, row2)
        eval_residual(coeffs, rgb, residual)
        eval_jacobian(coeffs, rgb, J_rows)
        let rv: i32 = lup_decompose_3(J_rows, P, 1e-15)
        if rv != 1 {
            exit_loop = 1
            break
        }
        lup_solve_3(J_rows, P, residual, x)
        let c0: f64 = mem.load_f64(coeffs)
        let c1: f64 = mem.load_f64(c1p)
        let c2: f64 = mem.load_f64(c2p)
        let dx0: f64 = mem.load_f64(x)
        let dx1: f64 = mem.load_f64(x1p)
        let dx2: f64 = mem.load_f64(x2p)
        let nc0: f64 = c0 - dx0
        let nc1: f64 = c1 - dx1
        let nc2: f64 = c2 - dx2
        let re0: f64 = mem.load_f64(residual)
        let re1: f64 = mem.load_f64(res1p)
        let re2: f64 = mem.load_f64(res2p)
        let r0s: f64 = re0 * re0
        let r1s: f64 = r0s + (re1 * re1)
        let r: f64 = r1s + (re2 * re2)
        let m01: f64 = if nc0 < nc1 { nc1 } else { nc0 }
        let max_c: f64 = if m01 < nc2 { nc2 } else { m01 }
        let clamp: bool = max_c > 200.0
        let sc: f64 = 200.0 / max_c
        let fc0: f64 = nc0 * sc
        let fc1: f64 = nc1 * sc
        let fc2: f64 = nc2 * sc
        let sc0: f64 = if clamp { fc0 } else { nc0 }
        let sc1: f64 = if clamp { fc1 } else { nc1 }
        let sc2: f64 = if clamp { fc2 } else { nc2 }
        mem.store_f64(coeffs, sc0)
        mem.store_f64(c1p, sc1)
        mem.store_f64(c2p, sc2)
        if r < 1e-06 {
            exit_loop = 0
            break
        }
        let i1: i32 = i + 1
        i = i1
    }
    if exit_loop == 0 {
        return 1
    }
    args_log.err_value(mem.literal("Error: LU decomposition failed!\n"))
    return 0
}

fn store_poly(out_buf: usize, l: i64, res: i64, k: i64, j: i64, i: i64, coeffs: usize) {
    let c1: f64 = 1.0 / 470.0
    let c1_sq: f64 = c1 * c1
    let c0c1: f64 = 360.0 * c1
    let c0c1_sq: f64 = c0c1 * c0c1
    let A: f64 = mem.load_f64(coeffs)
    let B: f64 = mem.load_f64(coeffs + 8)
    let C: f64 = mem.load_f64(coeffs + 16)
    let p0_d: f64 = A * c1_sq
    let t1b: f64 = - ((2.0 * A) * 360.0) * c1_sq
    let p1_d: f64 = t1b + (B * c1)
    let t2b: f64 = C + (- (B * 360.0) * c1)
    let p2_d: f64 = t2b + (A * c0c1_sq)
    let off: i64 = ((((((l * res) + k) * res) + j) * res) + i) * 3
    let off1: i64 = off + 1
    let off2: i64 = off + 2
    mem.store_f32(out_buf + off as usize * 4, p0_d as f32)
    mem.store_f32(out_buf + off1 as usize * 4, p1_d as f32)
    mem.store_f32(out_buf + off2 as usize * 4, p2_d as f32)
}

fn row_worker(j_start: i64, j_end: i64, tid: i32, ctx: usize) {
    let coeffs: usize = mem.stack(24, 8)
    let rgb: usize = mem.stack(24, 8)
    let l32: i32 = mem.load_i32(ctx + layout.WORKER_CTX_GAMUT)
    let res32: i32 = mem.load_i32(ctx + layout.WORKER_CTX_RESOLUTION)
    let scale: usize = mem.load_usize(ctx + layout.WORKER_CTX_SCALE)
    let out_buf: usize = mem.load_usize(ctx + layout.WORKER_CTX_OUTPUT)
    let l: i64 = l32 as i64
    let res: i64 = res32 as i64
    let res_m1_d: f64 = (res - 1) as f64
    let start: i64 = res / 5
    let l1m: i64 = (l + 1) % 3
    let l2m: i64 = (l + 2) % 3
    let c1p: usize = coeffs + 8
    let c2p: usize = coeffs + 16
    let rl_p: usize = rgb + l as usize * 8
    let rl1_p: usize = rgb + l1m as usize * 8
    let rl2_p: usize = rgb + l2m as usize * 8
    var j: i64 = j_start
    while !(j >= j_end) {
        let y: f64 = j as f64 / res_m1_d
        var i: i64 = 0
        while !(i >= res) {
            let x: f64 = i as f64 / res_m1_d
            mem.store_f64(coeffs, 0.0)
            mem.store_f64(c1p, 0.0)
            mem.store_f64(c2p, 0.0)
            var ku: i64 = start
            while !(ku >= res) {
                let bfu: f32 = mem.load_f32(scale + ku as usize * 4)
                let bu: f64 = bfu as f64
                let xbu: f64 = x * bu
                let ybu: f64 = y * bu
                mem.store_f64(rl_p, bu)
                mem.store_f64(rl1_p, xbu)
                mem.store_f64(rl2_p, ybu)
                let oku: i32 = gauss_newton(rgb, coeffs, 15)
                if oku == 0 {
                    mem.atomic_store_i32(rgb2spec_opt_tables.lu_failed(), 1)
                }
                store_poly(out_buf, l, res, ku, j, i, coeffs)
                let ku1: i64 = ku + 1
                ku = ku1
            }
            mem.store_f64(coeffs, 0.0)
            mem.store_f64(c1p, 0.0)
            mem.store_f64(c2p, 0.0)
            var kd: i64 = start
            while !(kd < 0) {
                let bfd: f32 = mem.load_f32(scale + kd as usize * 4)
                let bd: f64 = bfd as f64
                let xbd: f64 = x * bd
                let ybd: f64 = y * bd
                mem.store_f64(rl_p, bd)
                mem.store_f64(rl1_p, xbd)
                mem.store_f64(rl2_p, ybd)
                let okd: i32 = gauss_newton(rgb, coeffs, 15)
                if okd == 0 {
                    mem.atomic_store_i32(rgb2spec_opt_tables.lu_failed(), 1)
                }
                store_poly(out_buf, l, res, kd, j, i, coeffs)
                let kd1: i64 = kd - 1
                kd = kd1
            }
            let i1: i64 = i + 1
            i = i1
        }
        let j1: i64 = j + 1
        j = j1
    }
}

fn parse_gamut(s: usize) -> i32 {
    let e0: i32 = ffi.lml_str_eq_ascii_icase(s, mem.literal("sRGB"))
    if e0 != 0 {
        return 0
    }
    let e1: i32 = ffi.lml_str_eq_ascii_icase(s, mem.literal("ProPhotoRGB"))
    if e1 != 0 {
        return 1
    }
    let e2: i32 = ffi.lml_str_eq_ascii_icase(s, mem.literal("ACES2065_1"))
    if e2 != 0 {
        return 2
    }
    let e3: i32 = ffi.lml_str_eq_ascii_icase(s, mem.literal("REC2020"))
    if e3 != 0 {
        return 3
    }
    let e4: i32 = ffi.lml_str_eq_ascii_icase(s, mem.literal("eRGB"))
    if e4 != 0 {
        return 4
    }
    let e5: i32 = ffi.lml_str_eq_ascii_icase(s, mem.literal("XYZ"))
    if e5 != 0 {
        return 5
    }
    let e6: i32 = ffi.lml_str_eq_ascii_icase(s, mem.literal("DCI_P3"))
    return if e6 != 0 { 6 } else { -1 }
}

fn write_all_fd(fd: i64, buf: usize, len_value: i64) -> i32 {
    var off: i64 = 0
    var exit_loop: i32 = 0
    loop {
        if off >= len_value {
            exit_loop = 0
            break
        }
        let rem: i64 = len_value - off
        let chunk: i64 = if rem > 1073741824 { 1073741824 } else { rem }
        let w: i64 = ffi.lml_fs_write(fd, buf + off as usize, chunk)
        let bad_lo: bool = w <= 0
        if bad_lo || (w > chunk) {
            exit_loop = 1
            break
        }
        let off_n: i64 = off + w
        off = off_n
    }
    return (exit_loop == 0) as i32
}

pub fn entry() -> i32 {
    let res_val: usize = mem.stack(8, 8)
    let endp: usize = mem.stack(8, 8)
    let ctx: usize = mem.stack(layout.WORKER_CTX_SIZE, 8)
    let argc: i32 = ffi.lml_os_argc()
    let argv: usize = ffi.lml_os_argv()
    if argc >= 3 {
        let a1: usize = mem.load_usize(argv + 8)
        let out_path: usize = mem.load_usize(argv + 16)
        let op_c0: u8 = mem.load_u8(out_path)
        if op_c0 != 0 {
            var gamut_value: i32 = 0
            var gname: usize = 0
            if argc >= 4 {
                let gstr: usize = mem.load_usize(argv + 24)
                let gparsed: i32 = parse_gamut(gstr)
                gamut_value = gparsed
                gname = gstr
            } else {
                gamut_value = 0
                gname = mem.literal("sRGB")
            }
            if !(gamut_value >= 0) {
                args_log.err_value(mem.literal("Error: unknown gamut!\n"))
                return 1
            }
            mem.store_i64(res_val, 0)
            mem.store_usize(endp, 0)
            let rok: i32 = ffi.lml_parse_i64(a1, endp, res_val)
            if rok != 0 {
                let ep: usize = mem.load_usize(endp)
                if ep != 0 {
                    let ec: u8 = mem.load_u8(ep)
                    let e_nul: bool = ec == 0
                    let res64: i64 = mem.load_i64(res_val)
                    let r_ge: bool = res64 >= 2
                    if e_nul && (r_ge && (res64 <= 1024)) {
                        args_log.out(mem.literal("Optimizing "))
                        args_log.out(gname)
                        args_log.out(mem.literal(" spectra...\n"))
                        let m_sq: rec.I64FlagResult = vec.umul_with_overflow_i64(res64, res64)
                        let m_cu: rec.I64FlagResult = vec.umul_with_overflow_i64(m_sq.value, res64)
                        let m_dc: rec.I64FlagResult = vec.umul_with_overflow_i64(m_cu.value, 9)
                        let data_cnt: i64 = m_dc.value
                        let tot_floats: i64 = res64 + data_cnt
                        let ov_tf: bool = tot_floats as u64 < data_cnt as u64
                        let m_fb: rec.I64FlagResult = vec.umul_with_overflow_i64(tot_floats, 4)
                        let tot_fbytes: i64 = m_fb.value
                        let ov_tb: bool = tot_fbytes as u64 > 9223372036854775803 as u64
                        let ov_any: bool = ((((m_sq.flag || m_cu.flag) || m_dc.flag) || ov_tf) || m_fb.flag) || ov_tb
                        if !ov_any {
                            let tot_bytes: i64 = 4 + tot_fbytes
                            let buf: usize = ffi.lml_alloc_zero_with_hugepage_hint(tot_bytes)
                            if buf == 0 {
                                args_log.err_value(mem.literal("Error: memory allocation failed!\n"))
                                return 1
                            }
                            init_tables(gamut_value)
                            ffi.lml_parallel_init(0)
                            mem.atomic_store_i32(rgb2spec_opt_tables.lu_failed(), 0)
                            let res32: i32 = res64 as i32
                            mem.store_i32(buf, res32)
                            let scale: usize = buf + 4
                            let out_buf: usize = buf + (4 + (res64 << 2)) as usize
                            let rm1_d: f64 = (res64 - 1) as f64
                            var sk: i64 = 0
                            loop {
                                let ss1: f64 = smoothstep_f64(sk as f64 / rm1_d)
                                let ss2: f64 = smoothstep_f64(ss1)
                                mem.store_f32(scale + sk as usize * 4, ss2 as f32)
                                let sk1: i64 = sk + 1
                                if !(sk1 < res64) {
                                    break
                                }
                                sk = sk1
                            }
                            let ctx_l: usize = ctx + layout.WORKER_CTX_GAMUT
                            mem.store_i32(ctx + layout.WORKER_CTX_RESOLUTION, res32)
                            mem.store_usize(ctx + layout.WORKER_CTX_SCALE, scale)
                            mem.store_usize(ctx + layout.WORKER_CTX_OUTPUT, out_buf)
                            var l: i32 = 0
                            loop {
                                mem.store_i32(ctx_l, l)
                                ffi.lml_parallel_for(0, res64, 1, mem.function(row_worker), ctx)
                                let l1: i32 = l + 1
                                if !(l1 < 3) {
                                    break
                                }
                                l = l1
                            }
                            let lu_err: i32 = mem.atomic_load_i32(rgb2spec_opt_tables.lu_failed())
                            if lu_err != 0 {
                                ffi.lml_free(buf)
                                ffi.lml_parallel_cleanup()
                                return 1
                            }
                            let fd: i64 = ffi.lml_fs_open(out_path, 1, 420)
                            if !(fd >= 0) {
                                args_log.err_value(mem.literal("Error: failed to open output!\n"))
                                ffi.lml_free(buf)
                                ffi.lml_parallel_cleanup()
                                return 1
                            }
                            let wr_ok: i32 = write_all_fd(fd, buf, tot_bytes)
                            let cl_r: i32 = ffi.lml_fs_close(fd)
                            ffi.lml_free(buf)
                            ffi.lml_parallel_cleanup()
                            let w_good: bool = wr_ok != 0
                            if !(w_good && (cl_r >= 0)) {
                                args_log.err_value(mem.literal("Error: failed to write output!\n"))
                                return 1
                            }
                            args_log.out(mem.literal("Wrote table: "))
                            args_log.out(out_path)
                            args_log.out(mem.literal("\n"))
                            return 0
                        }
                    }
                }
            }
            args_log.err_value(mem.literal("Error: invalid resolution!\n"))
            return 1
        }
    }
    args_log.out(mem.literal("Syntax: rgb2spec_opt <resolution> <output> [<gamut>]\n  gamut: sRGB,eRGB,XYZ,ProPhotoRGB,ACES2065_1,REC2020,DCI_P3\n"))
    return 1
}
