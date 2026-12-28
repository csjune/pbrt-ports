use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use runtime.args_log
use std.native as mem
use tables.cyhair2pbrt_tables

fn read_exact(fd: i64, buf: usize, n: i64) -> i32 {
    if n <= 0 {
        return 0
    }
    var tot: i64 = 0
    var exit_loop: i32 = 0
    loop {
        if tot >= n {
            exit_loop = 0
            break
        }
        let rem: i64 = n - tot
        let got: i64 = ffi.lml_fs_read(fd, buf + tot as usize, rem)
        let eof: bool = got <= 0
        let tot1: i64 = tot + got
        if eof {
            exit_loop = 1
            break
        }
        tot = tot1
    }
    return (exit_loop == 0) as i32
}

fn flush_buf(fd: i64, buf: usize) -> i32 {
    let len32: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    if len32 <= 0 {
        return 1
    }
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len64: i64 = len32 as i64
    var off: i64 = 0
    var exit_wr_loop: i32 = 0
    loop {
        if off >= len64 {
            exit_wr_loop = 0
            break
        }
        let rem: i64 = len64 - off
        let chunk: i64 = if rem > 1073741824 { 1073741824 } else { rem }
        let wr: i64 = ffi.lml_fs_write(fd, data_value + off as usize, chunk)
        let bad_lo: bool = wr <= 0
        if bad_lo || (wr > chunk) {
            exit_wr_loop = 1
            break
        }
        let off_n: i64 = off + wr
        off = off_n
    }
    if exit_wr_loop == 0 {
        ffi.lml_buf_clear(buf)
        return 1
    }
    ffi.lml_buf_clear(buf)
    return 0
}

fn fmt_f64_fixed6(buf: usize, v: f64) {
    let ftmp: usize = mem.stack(6, 1)
    let av: f64 = ffi.fabs_f64(v)
    if av < 1000000000000.0 {
        ffi.lml_fmt_f64(buf, v, 6)
        return
    }
    if v != v || v != v {
        ffi.lml_buf_push_cstr(buf, mem.literal("NaN"))
        return
    }
    if mem.f64_bits(v) as i64 < 0 {
        ffi.lml_buf_push_u8(buf, 45)
    }
    if av == mem.f64_from_bits(0x7ff0000000000000) {
        ffi.lml_buf_push_cstr(buf, mem.literal("Inf"))
        return
    }
    if av < 4503599627370496.0 {
        let fl: f64 = ffi.floor_f64(av)
        let fint: i64 = (((av - fl) * 1000000.0) + 0.5) as u64 as i64
        let carry: bool = fint as u64 >= 1000000 as u64
        let ip0: i64 = fl as u64 as i64
        let ip: i64 = if carry { ip0 + 1 } else { ip0 }
        let fr: i64 = if carry { 0 } else { fint }
        ffi.lml_fmt_u64(buf, ip)
        ffi.lml_buf_push_u8(buf, 46)
        var fi: i32 = 6
        var fcur: i64 = fr
        loop {
            let fi1: i32 = fi - 1
            let fq: i64 = (fcur as u64 / 10 as u64) as i64
            let fch: u8 = (fcur as u64 % 10 as u64) as i64 as u8 + 48
            mem.store_u8(ftmp + fi1 as u32 as i64 as usize, fch)
            if !(fi1 > 0) {
                break
            }
            fi = fi1
            fcur = fq
        }
        ffi.lml_buf_push_bytes(buf, ftmp, 6)
        return
    }
    if av < 1e+19 {
        ffi.lml_fmt_u64(buf, av as u64 as i64)
        ffi.lml_buf_push_cstr(buf, mem.literal(".000000"))
        return
    }
    if av == 1e+30 {
        ffi.lml_buf_push_cstr(buf, mem.literal("1000000000000000019884624838656.000000"))
        return
    }
    var sv: f64 = av
    var nz: i32 = 0
    while sv >= 1e+18 {
        let sv1: f64 = sv / 10.0
        let nz1: i32 = nz + 1
        sv = sv1
        nz = nz1
    }
    ffi.lml_fmt_u64(buf, sv as u64 as i64)
    var zi: i32 = 0
    while zi < nz {
        ffi.lml_buf_push_u8(buf, 48)
        let zi1: i32 = zi + 1
        zi = zi1
    }
    ffi.lml_buf_push_cstr(buf, mem.literal(".000000"))
}

fn out_buf_flush(buf: usize) {
    flush_buf(1, buf)
}

fn err_buf_flush(buf: usize) {
    flush_buf(2, buf)
}

fn cyhair_free(h: usize) {
    let v0: usize = mem.load_usize(h + layout.CY_HAIR_SEGMENTS)
    let v1: usize = mem.load_usize(h + layout.CY_HAIR_POINTS)
    let v2: usize = mem.load_usize(h + layout.CY_HAIR_THICKNESSES)
    let v3: usize = mem.load_usize(h + layout.CY_HAIR_TRANSPARENCIES)
    let v4: usize = mem.load_usize(h + layout.CY_HAIR_COLORS)
    let v5: usize = mem.load_usize(h + layout.CY_HAIR_STRAND_OFFSETS)
    ffi.lml_free(v0)
    ffi.lml_free(v1)
    ffi.lml_free(v2)
    ffi.lml_free(v3)
    ffi.lml_free(v4)
    ffi.lml_free(v5)
}

fn cyhair_load(h: usize, filename: usize) -> i32 {
    let hdr: usize = mem.stack(128, 4)
    let fd: i64 = ffi.lml_fs_open(filename, 0, 0)
    if fd < 0 {
        return 0
    }
    let ok_h: i32 = read_exact(fd, hdr, 128)
    if ok_h != 0 {
        let m0: u8 = mem.load_u8(hdr)
        let m1: u8 = mem.load_u8(hdr + 1)
        let m2: u8 = mem.load_u8(hdr + 2)
        let m3: u8 = mem.load_u8(hdr + 3)
        let ok0: bool = m0 == 72
        let ok1: bool = m1 == 65
        let ok2: bool = m2 == 73
        let ok3: bool = m3 == 82
        let a01: bool = ok0 && ok1
        if a01 && (ok2 && ok3) {
            let num_strands: i32 = mem.load_i32(hdr + 4)
            let total_points: i32 = mem.load_i32(hdr + 8)
            let flags: i32 = mem.load_i32(hdr + 12)
            let def_seg: i32 = mem.load_i32(hdr + 16)
            let def_thk: f32 = mem.load_f32(hdr + 20)
            if !(num_strands < 0) {
                mem.store_i32(h + layout.CY_HAIR_FLAGS, flags)
                mem.store_i32(h + layout.CY_HAIR_NUM_STRANDS, num_strands)
                mem.store_i32(h + layout.CY_HAIR_TOTAL_POINTS, total_points)
                mem.store_i32(h + layout.CY_HAIR_DEFAULT_SEGMENTS, def_seg)
                mem.store_f32(h + layout.CY_HAIR_DEFAULT_THICKNESS, def_thk)
                let f_seg: i32 = flags & 1
                let f_pts: i32 = flags & 2
                let f_thk: i32 = flags & 4
                let f_trn: i32 = flags & 8
                let f_col: i32 = flags & 16
                let has_seg: bool = f_seg != 0
                if f_pts != 0 {
                    let no_seg_info: bool = (def_seg < 1) && true
                    if no_seg_info && !has_seg {
                        args_log.out(mem.literal("No valid segment information in CyHair.\n"))
                    } else {
                        var visit_rd_pts: bool = false
                        let ns64: i64 = num_strands as u32 as i64
                        let tp64: i64 = total_points as u32 as i64
                        if has_seg {
                            var visit_fail_seg: bool = false
                            let seg_bytes: i64 = ns64 << 1
                            let seg_buf: usize = ffi.lml_alloc_zero(seg_bytes)
                            if seg_buf == 0 {
                                visit_fail_seg = true
                            } else {
                                let seg_ok: i32 = read_exact(fd, seg_buf, seg_bytes)
                                if seg_ok == 0 {
                                    visit_fail_seg = true
                                } else {
                                    mem.store_usize(h + layout.CY_HAIR_SEGMENTS, seg_buf)
                                    visit_rd_pts = true
                                }
                            }
                            if visit_fail_seg {
                                ffi.lml_free(seg_buf)
                                args_log.out(mem.literal("Failed to read CyHair segments data.\n"))
                            }
                        } else {
                            visit_rd_pts = true
                        }
                        if visit_rd_pts {
                            var visit_fail_pts: bool = false
                            args_log.out(mem.literal("[CyHair] Has points.\n"))
                            let pts_bytes: i64 = tp64 * 12
                            let pts_buf: usize = ffi.lml_alloc_zero(pts_bytes)
                            if pts_buf == 0 {
                                visit_fail_pts = true
                            } else {
                                let pts_ok: i32 = read_exact(fd, pts_buf, pts_bytes)
                                if pts_ok == 0 {
                                    visit_fail_pts = true
                                } else {
                                    var visit_chk_trn: bool = false
                                    mem.store_usize(h + layout.CY_HAIR_POINTS, pts_buf)
                                    if f_thk != 0 {
                                        var visit_fail_thk: bool = false
                                        args_log.out(mem.literal("[CyHair] Has thickness.\n"))
                                        let thk_bytes: i64 = tp64 << 2
                                        let thk_buf: usize = ffi.lml_alloc_zero(thk_bytes)
                                        if thk_buf == 0 {
                                            visit_fail_thk = true
                                        } else {
                                            let thk_ok: i32 = read_exact(fd, thk_buf, thk_bytes)
                                            if thk_ok == 0 {
                                                visit_fail_thk = true
                                            } else {
                                                mem.store_usize(h + layout.CY_HAIR_THICKNESSES, thk_buf)
                                                visit_chk_trn = true
                                            }
                                        }
                                        if visit_fail_thk {
                                            ffi.lml_free(thk_buf)
                                            args_log.out(mem.literal("Failed to read CyHair thickness data.\n"))
                                        }
                                    } else {
                                        visit_chk_trn = true
                                    }
                                    if visit_chk_trn {
                                        var visit_chk_col: bool = false
                                        if f_trn != 0 {
                                            var visit_fail_trn: bool = false
                                            args_log.out(mem.literal("[CyHair] Has transparency.\n"))
                                            let trn_bytes: i64 = tp64 << 2
                                            let trn_buf: usize = ffi.lml_alloc_zero(trn_bytes)
                                            if trn_buf == 0 {
                                                visit_fail_trn = true
                                            } else {
                                                let trn_ok: i32 = read_exact(fd, trn_buf, trn_bytes)
                                                if trn_ok == 0 {
                                                    visit_fail_trn = true
                                                } else {
                                                    mem.store_usize(h + layout.CY_HAIR_TRANSPARENCIES, trn_buf)
                                                    visit_chk_col = true
                                                }
                                            }
                                            if visit_fail_trn {
                                                ffi.lml_free(trn_buf)
                                                args_log.out(mem.literal("Failed to read CyHair transparencies data.\n"))
                                            }
                                        } else {
                                            visit_chk_col = true
                                        }
                                        if visit_chk_col {
                                            var visit_build_off: bool = false
                                            if f_col != 0 {
                                                var visit_fail_col: bool = false
                                                args_log.out(mem.literal("[CyHair] Has color.\n"))
                                                let col_bytes: i64 = tp64 * 12
                                                let col_buf: usize = ffi.lml_alloc_zero(col_bytes)
                                                if col_buf == 0 {
                                                    visit_fail_col = true
                                                } else {
                                                    let col_ok: i32 = read_exact(fd, col_buf, col_bytes)
                                                    if col_ok == 0 {
                                                        visit_fail_col = true
                                                    } else {
                                                        mem.store_usize(h + layout.CY_HAIR_COLORS, col_buf)
                                                        visit_build_off = true
                                                    }
                                                }
                                                if visit_fail_col {
                                                    ffi.lml_free(col_buf)
                                                    args_log.out(mem.literal("Failed to read CyHair colors data.\n"))
                                                }
                                            } else {
                                                visit_build_off = true
                                            }
                                            if visit_build_off {
                                                ffi.lml_fs_close(fd)
                                                if ns64 == 0 {
                                                    return 1
                                                }
                                                let m_ob: rec.I64FlagResult = vec.umul_with_overflow_i64(ns64, 8)
                                                let off_bytes: i64 = m_ob.value
                                                if m_ob.flag {
                                                    return 0
                                                }
                                                let off_buf: usize = ffi.lml_alloc_zero(off_bytes)
                                                if off_buf == 0 {
                                                    return 0
                                                }
                                                mem.store_usize(h + layout.CY_HAIR_STRAND_OFFSETS, off_buf)
                                                mem.store_i64(off_buf, 0)
                                                let seg_arr: usize = mem.load_usize(h + layout.CY_HAIR_SEGMENTS)
                                                let has_seg_arr: bool = seg_arr != 0
                                                var oi: i64 = 1
                                                var local_prev_off: i64 = 0
                                                var exit_off_loop: i32 = 0
                                                loop {
                                                    if !(oi as u64 < ns64 as u64) {
                                                        exit_off_loop = 0
                                                        break
                                                    }
                                                    let im1: i64 = oi - 1
                                                    var nseg: i32 = 0
                                                    if has_seg_arr {
                                                        let sv16: i16 = mem.load_i16(seg_arr + im1 as usize * 2)
                                                        let sv32: i32 = sv16 as u16 as i32
                                                        nseg = sv32
                                                    } else {
                                                        nseg = def_seg
                                                    }
                                                    let cur_off: i64 = local_prev_off + (nseg as u32 as i64 + 1)
                                                    let ov_off: bool = cur_off as u64 < local_prev_off as u64
                                                    if ov_off || (cur_off as u64 > tp64 as u64) {
                                                        exit_off_loop = 1
                                                        break
                                                    }
                                                    mem.store_i64(off_buf + oi as usize * 8, cur_off)
                                                    let oi1: i64 = oi + 1
                                                    oi = oi1
                                                    local_prev_off = cur_off
                                                }
                                                return (exit_off_loop == 0) as i32
                                            }
                                        }
                                    }
                                }
                            }
                            if visit_fail_pts {
                                ffi.lml_free(pts_buf)
                                args_log.out(mem.literal("Failed to read CyHair points data.\n"))
                            }
                        }
                    }
                } else {
                    args_log.out(mem.literal("No point data in CyHair.\n"))
                }
            }
        }
    }
    ffi.lml_fs_close(fd)
    return 0
}

fn mul_mat4_real3(out_q: usize, mat: usize, in_p: usize) {
    let p0x: f32 = mem.load_f32(in_p)
    let p0y: f32 = mem.load_f32(in_p + 4)
    let p0z: f32 = mem.load_f32(in_p + 8)
    let p1x: f32 = mem.load_f32(in_p + 12)
    let p1y: f32 = mem.load_f32(in_p + 16)
    let p1z: f32 = mem.load_f32(in_p + 20)
    let p2x: f32 = mem.load_f32(in_p + 24)
    let p2y: f32 = mem.load_f32(in_p + 28)
    let p2z: f32 = mem.load_f32(in_p + 32)
    let p3x: f32 = mem.load_f32(in_p + 36)
    let p3y: f32 = mem.load_f32(in_p + 40)
    let p3z: f32 = mem.load_f32(in_p + 44)
    var r: i64 = 0
    loop {
        let row: i64 = r << 2
        let m0: f32 = mem.load_f32(mat + row as usize * 4)
        let m1: f32 = mem.load_f32(mat + (row + 1) as usize * 4)
        let m2: f32 = mem.load_f32(mat + (row + 2) as usize * 4)
        let m3: f32 = mem.load_f32(mat + (row + 3) as usize * 4)
        let x0: f32 = m0 * p0x
        let x1: f32 = m1 * p1x
        let x2: f32 = m2 * p2x
        let x3: f32 = m3 * p3x
        let xs2: f32 = ((x0 + x1) + x2) + x3
        let y0: f32 = m0 * p0y
        let y1: f32 = m1 * p1y
        let y2: f32 = m2 * p2y
        let y3: f32 = m3 * p3y
        let ys2: f32 = ((y0 + y1) + y2) + y3
        let z0: f32 = m0 * p0z
        let z1: f32 = m1 * p1z
        let z2: f32 = m2 * p2z
        let z3: f32 = m3 * p3z
        let zs2: f32 = ((z0 + z1) + z2) + z3
        let qbase: i64 = r * 3
        mem.store_f32(out_q + qbase as usize * 4, xs2)
        mem.store_f32(out_q + (qbase + 1) as usize * 4, ys2)
        mem.store_f32(out_q + (qbase + 2) as usize * 4, zs2)
        let r1: i64 = r + 1
        if !(r1 as u64 < 4 as u64) {
            break
        }
        r = r1
    }
}

fn copy_r3(dst: usize, di: i64, src: usize, si: i64) {
    let db: i64 = di * 3
    let sb: i64 = si * 3
    let vx: f32 = mem.load_f32(src + sb as usize * 4)
    let vy: f32 = mem.load_f32(src + (sb + 1) as usize * 4)
    let vz: f32 = mem.load_f32(src + (sb + 2) as usize * 4)
    mem.store_f32(dst + db as usize * 4, vx)
    mem.store_f32(dst + (db + 1) as usize * 4, vy)
    mem.store_f32(dst + (db + 2) as usize * 4, vz)
}

fn zero_r3(dst: usize, di: i64) {
    let db: i64 = di * 3
    mem.store_f32(dst + db as usize * 4, 0.0 as f32)
    mem.store_f32(dst + (db + 1) as usize * 4, 0.0 as f32)
    mem.store_f32(dst + (db + 2) as usize * 4, 0.0 as f32)
}

fn catmull_rom_to_bezier(out_q: usize, cps: usize, cps_size: i32, seg_idx: i32) {
    let pbuf: usize = mem.stack(48, 16)
    let s64: i64 = seg_idx as i64
    if cps_size == 2 {
        let sp1: i64 = s64 + 1
        copy_r3(out_q, 0, cps, s64)
        copy_r3(out_q, 3, cps, sp1)
        let b0: i64 = s64 * 3
        let b1: i64 = sp1 * 3
        var c: i64 = 0
        loop {
            let i0: i64 = b0 + c
            let i1: i64 = b1 + c
            let a0: f32 = mem.load_f32(cps + i0 as usize * 4)
            let a1: f32 = mem.load_f32(cps + i1 as usize * 4)
            let t0: f32 = (a0 * 2.0 as f32) / 3.0 as f32
            let q1v: f32 = t0 + (a1 / 3.0 as f32)
            let u0: f32 = a0 / 3.0 as f32
            let q2v: f32 = u0 + ((a1 * 2.0 as f32) / 3.0 as f32)
            let o1: i64 = 3 + c
            let o2: i64 = 6 + c
            mem.store_f32(out_q + o1 as usize * 4, q1v)
            mem.store_f32(out_q + o2 as usize * 4, q2v)
            let c1: i64 = c + 1
            if !(c1 as u64 < 3 as u64) {
                break
            }
            c = c1
        }
        return
    }
    if seg_idx == 0 {
        zero_r3(pbuf, 0)
        copy_r3(pbuf, 1, cps, 0)
        copy_r3(pbuf, 2, cps, 1)
        copy_r3(pbuf, 3, cps, 2)
        mul_mat4_real3(out_q, cyhair2pbrt_tables.c_to_c2_b0(), pbuf)
        return
    }
    if seg_idx == (cps_size - 2) {
        let sm1: i64 = s64 - 1
        let sp1_l: i64 = s64 + 1
        copy_r3(pbuf, 0, cps, sm1)
        copy_r3(pbuf, 1, cps, s64)
        copy_r3(pbuf, 2, cps, sp1_l)
        zero_r3(pbuf, 3)
        mul_mat4_real3(out_q, cyhair2pbrt_tables.c_to_c2_b1(), pbuf)
        return
    }
    let sm1_m: i64 = s64 - 1
    let sp1_m: i64 = s64 + 1
    let sp2_m: i64 = s64 + 2
    copy_r3(pbuf, 0, cps, sm1_m)
    copy_r3(pbuf, 1, cps, s64)
    copy_r3(pbuf, 2, cps, sp1_m)
    copy_r3(pbuf, 3, cps, sp2_m)
    mul_mat4_real3(out_q, cyhair2pbrt_tables.c_to_c2_b(), pbuf)
}

pub fn entry() -> i32 {
    let hair: usize = mem.stack(layout.CY_HAIR_SIZE, 8)
    let lbuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let obuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let tmp_i64: usize = mem.stack(8, 8)
    let tmp_f64: usize = mem.stack(8, 8)
    let endp: usize = mem.stack(8, 8)
    let qbuf: usize = mem.stack(48, 16)
    let bmin: usize = mem.stack(24, 8)
    let bmax: usize = mem.stack(24, 8)
    let argc: i32 = ffi.lml_os_argc()
    let argv: usize = ffi.lml_os_argv()
    if !(argc <= 2) {
        let a1: usize = mem.load_usize(argv + 8)
        let is_help: i32 = ffi.lml_str_eq(a1, mem.literal("--help"))
        let is_h: i32 = ffi.lml_str_eq(a1, mem.literal("-h"))
        if !((is_help | is_h) != 0) {
            let a2: usize = mem.load_usize(argv + 16)
            let a1_c0: u8 = mem.load_u8(a1)
            let a2_c0: u8 = mem.load_u8(a2)
            let a1_emp: bool = a1_c0 == 0
            if !(a1_emp || (a2_c0 == 0)) {
                var visit_chk_a4: bool = false
                var max_strands: i32 = 0
                if argc > 3 {
                    let a3: usize = mem.load_usize(argv + 24)
                    mem.store_i64(tmp_i64, 0)
                    mem.store_usize(endp, 0)
                    let ok3: i32 = ffi.lml_parse_i64(a3, endp, tmp_i64)
                    if ok3 != 0 {
                        let ep3: usize = mem.load_usize(endp)
                        if ep3 != 0 {
                            let ec3: u8 = mem.load_u8(ep3)
                            let e3_nul: bool = ec3 == 0
                            let v3_64: i64 = mem.load_i64(tmp_i64)
                            let v3_lo: bool = v3_64 >= -2147483648
                            if e3_nul && (v3_lo && (v3_64 <= 2147483647)) {
                                let ms_parsed: i32 = v3_64 as i32
                                max_strands = ms_parsed
                                visit_chk_a4 = true
                            }
                        }
                    }
                } else {
                    max_strands = -1
                    visit_chk_a4 = true
                }
                if visit_chk_a4 {
                    var visit_open_out: bool = false
                    var user_thk: f32 = 0.0
                    if argc > 4 {
                        let a4: usize = mem.load_usize(argv + 32)
                        mem.store_f64(tmp_f64, 0.0)
                        mem.store_usize(endp, 0)
                        let ok4: i32 = ffi.lml_parse_f64(a4, endp, tmp_f64)
                        if ok4 != 0 {
                            let ep4: usize = mem.load_usize(endp)
                            if ep4 != 0 {
                                let ec4: u8 = mem.load_u8(ep4)
                                let e4_nul: bool = ec4 == 0
                                let v4_d: f64 = mem.load_f64(tmp_f64)
                                let v4_abs: f64 = ffi.fabs_f64(v4_d)
                                if e4_nul && (v4_abs < mem.f64_from_bits(0x7ff0000000000000)) {
                                    let thk_parsed: f32 = v4_d as f32
                                    user_thk = thk_parsed
                                    visit_open_out = true
                                }
                            }
                        }
                    } else {
                        user_thk = 1.0 as f32
                        visit_open_out = true
                    }
                    if visit_open_out {
                        let is_stdout: i32 = ffi.lml_str_eq(a2, mem.literal("-"))
                        let use_stdout: bool = is_stdout != 0
                        var out_fd: i64 = 0
                        if use_stdout {
                            out_fd = 1
                        } else {
                            let ffd: i64 = ffi.lml_fs_open(a2, 1, 420)
                            if ffd < 0 {
                                args_log.err_value(a2)
                                args_log.err_value(mem.literal(": unable to open file\n"))
                                return 1
                            }
                            out_fd = ffd
                        }
                        codec.write_cy_hair(hair, rec.zero_cy_hair())
                        mem.store_i32(hair + layout.CY_HAIR_DEFAULT_SEGMENTS, -1)
                        mem.store_f32(hair + layout.CY_HAIR_DEFAULT_THICKNESS, 0.01 as f32)
                        let loaded: i32 = cyhair_load(hair, a1)
                        if loaded == 0 {
                            args_log.err_value(mem.literal("Failed to load CyHair file [ "))
                            args_log.err_value(a1)
                            args_log.err_value(mem.literal(" ]\n"))
                            cyhair_free(hair)
                            if use_stdout {
                                return 1
                            }
                            ffi.lml_fs_close(out_fd)
                            return 1
                        }
                        let pts_arr: usize = mem.load_usize(hair + layout.CY_HAIR_POINTS)
                        let off_arr: usize = mem.load_usize(hair + layout.CY_HAIR_STRAND_OFFSETS)
                        let seg_arr: usize = mem.load_usize(hair + layout.CY_HAIR_SEGMENTS)
                        let orig_ns: i32 = mem.load_i32(hair + layout.CY_HAIR_NUM_STRANDS)
                        let total_pts: i32 = mem.load_i32(hair + layout.CY_HAIR_TOTAL_POINTS)
                        let def_seg: i32 = mem.load_i32(hair + layout.CY_HAIR_DEFAULT_SEGMENTS)
                        let def_thk: f32 = mem.load_f32(hair + layout.CY_HAIR_DEFAULT_THICKNESS)
                        let no_pts: bool = pts_arr == 0
                        if !(no_pts || (off_arr == 0)) {
                            let pos_ms: bool = max_strands > 0
                            let n_strands: i32 = if pos_ms && (max_strands < orig_ns) { max_strands } else { orig_ns }
                            ffi.lml_buf_init(lbuf)
                            ffi.lml_buf_push_cstr(lbuf, mem.literal("[Hair] Convert first "))
                            ffi.lml_fmt_i64(lbuf, n_strands as i64)
                            ffi.lml_buf_push_cstr(lbuf, mem.literal(" strands from "))
                            ffi.lml_fmt_i64(lbuf, max_strands as i64)
                            ffi.lml_buf_push_cstr(lbuf, mem.literal(" strands in the original hair data.\n"))
                            out_buf_flush(lbuf)
                            let has_seg_arr: bool = seg_arr != 0
                            var ci: i32 = 0
                            var ncurves: i64 = 0
                            var max_seg: i32 = 0
                            while ci < n_strands {
                                let ci64: i64 = ci as i64
                                var c_nseg: i32 = 0
                                if has_seg_arr {
                                    let csv16: i16 = mem.load_i16(seg_arr + ci64 as usize * 2)
                                    let csv32: i32 = csv16 as u16 as i32
                                    c_nseg = csv32
                                } else {
                                    c_nseg = def_seg
                                }
                                let max_seg1: i32 = if c_nseg > max_seg { c_nseg } else { max_seg }
                                let has_c: bool = c_nseg >= 1
                                let ncurves1: i64 = if has_c { ncurves + c_nseg as i64 } else { ncurves }
                                let ci1: i32 = ci + 1
                                ci = ci1
                                ncurves = ncurves1
                                max_seg = max_seg1
                            }
                            let m_cpts: rec.I64FlagResult = vec.umul_with_overflow_i64(ncurves, 48)
                            let cpts_bytes: i64 = m_cpts.value
                            let m_crad: rec.I64FlagResult = vec.umul_with_overflow_i64(ncurves, 16)
                            let crad_bytes: i64 = m_crad.value
                            let neg_cpts: bool = cpts_bytes < 0
                            let neg_crad: bool = crad_bytes < 0
                            let ov_c0: bool = m_cpts.flag || m_crad.flag
                            if ov_c0 || (neg_cpts || neg_crad) {
                                ffi.lml_buf_free(lbuf)
                            } else {
                                let cpts_sz: bool = cpts_bytes == 0
                                let cpts_alloc: i64 = if cpts_sz { 4 } else { cpts_bytes }
                                let crad_alloc: i64 = if cpts_sz { 4 } else { crad_bytes }
                                let seg_sz1: i64 = (max_seg as i64 + 1) * 12
                                let seg_alloc: i64 = if seg_sz1 <= 0 { 12 } else { seg_sz1 }
                                let curve_pts: usize = ffi.lml_alloc_zero(cpts_alloc)
                                let curve_rad: usize = ffi.lml_alloc_zero(crad_alloc)
                                let seg_pts: usize = ffi.lml_alloc_zero(seg_alloc)
                                let n_cp: bool = curve_pts == 0
                                let n_cr: bool = curve_rad == 0
                                let n_sp: bool = seg_pts == 0
                                if !((n_cp || n_cr) || n_sp) {
                                    let rad_val: f32 = if user_thk > 0.0 as f32 { user_thk } else { def_thk }
                                    let orig_ns64: i64 = orig_ns as u32 as i64
                                    let tp_u64: i64 = total_pts as u32 as i64
                                    let bmin1: usize = bmin + 8
                                    let bmin2: usize = bmin + 16
                                    let bmax1: usize = bmax + 8
                                    let bmax2: usize = bmax + 16
                                    mem.store_f64(bmin, 1e30)
                                    mem.store_f64(bmin1, 1e30)
                                    mem.store_f64(bmin2, 1e30)
                                    mem.store_f64(bmax, -1e30)
                                    mem.store_f64(bmax1, -1e30)
                                    mem.store_f64(bmax2, -1e30)
                                    let rad_d: f64 = rad_val as f64
                                    var si: i32 = 0
                                    var c_idx: i64 = 0
                                    while si < n_strands {
                                        if (si % 1000) == 0 {
                                            ffi.lml_fmt_i64(lbuf, si as i64)
                                            ffi.lml_buf_push_cstr(lbuf, mem.literal(" / "))
                                            ffi.lml_fmt_u64(lbuf, orig_ns64)
                                            ffi.lml_buf_push_cstr(lbuf, mem.literal("\n"))
                                            out_buf_flush(lbuf)
                                        }
                                        let si64: i64 = si as i64
                                        var nseg: i32 = 0
                                        if has_seg_arr {
                                            let ssv16: i16 = mem.load_i16(seg_arr + si64 as usize * 2)
                                            let ssv32: i32 = ssv16 as u16 as i32
                                            nseg = ssv32
                                        } else {
                                            nseg = def_seg
                                        }
                                        var c_idx_end: i64 = 0
                                        if nseg < 1 {
                                            c_idx_end = c_idx
                                        } else {
                                            let soff: i64 = mem.load_i64(off_arr + si64 as usize * 8)
                                            let npts: i32 = nseg + 1
                                            let npts64: i64 = npts as i64
                                            let end_pt: i64 = soff + npts64
                                            let ep_ov: bool = end_pt as u64 < soff as u64
                                            if ep_ov || (end_pt as u64 > tp_u64 as u64) {
                                                c_idx_end = c_idx
                                            } else {
                                                var gk: i64 = 0
                                                loop {
                                                    let pbase: i64 = (soff + gk) * 3
                                                    let vx: f32 = mem.load_f32(pts_arr + pbase as usize * 4)
                                                    let vy: f32 = mem.load_f32(pts_arr + (pbase + 1) as usize * 4)
                                                    let vz: f32 = mem.load_f32(pts_arr + (pbase + 2) as usize * 4)
                                                    let neg_vy: f32 = -vy
                                                    let dbase: i64 = gk * 3
                                                    mem.store_f32(seg_pts + dbase as usize * 4, vx)
                                                    mem.store_f32(seg_pts + (dbase + 1) as usize * 4, vz)
                                                    mem.store_f32(seg_pts + (dbase + 2) as usize * 4, neg_vy)
                                                    let gk1: i64 = gk + 1
                                                    if !(gk1 as u64 < npts64 as u64) {
                                                        break
                                                    }
                                                    gk = gk1
                                                }
                                                var es: i32 = 0
                                                var ci_cur: i64 = c_idx
                                                loop {
                                                    if !(es < nseg) {
                                                        c_idx_end = ci_cur
                                                        break
                                                    }
                                                    catmull_rom_to_bezier(qbuf, seg_pts, npts, es)
                                                    let cp_base: i64 = ci_cur * 12
                                                    var qj: i64 = 0
                                                    loop {
                                                        let qv: f32 = mem.load_f32(qbuf + qj as usize * 4)
                                                        mem.store_f32(curve_pts + (cp_base + qj) as usize * 4, qv)
                                                        let axis: i64 = (qj as u64 % 3 as u64) as i64
                                                        let qd: f64 = qv as f64
                                                        let lo: f64 = qd - rad_d
                                                        let hi: f64 = qd + rad_d
                                                        let bmnp: usize = bmin + axis as usize * 8
                                                        let bmxp: usize = bmax + axis as usize * 8
                                                        let cur_mn: f64 = mem.load_f64(bmnp)
                                                        let cur_mx: f64 = mem.load_f64(bmxp)
                                                        let lt_mn: bool = lo < cur_mn
                                                        let gt_mx: bool = hi > cur_mx
                                                        let new_mn: f64 = if lt_mn { lo } else { cur_mn }
                                                        let new_mx: f64 = if gt_mx { hi } else { cur_mx }
                                                        mem.store_f64(bmnp, new_mn)
                                                        mem.store_f64(bmxp, new_mx)
                                                        let qj1: i64 = qj + 1
                                                        if !(qj1 as u64 < 12 as u64) {
                                                            break
                                                        }
                                                        qj = qj1
                                                    }
                                                    let cr_base: i64 = ci_cur << 2
                                                    mem.store_f32(curve_rad + cr_base as usize * 4, rad_val)
                                                    mem.store_f32(curve_rad + (cr_base + 1) as usize * 4, rad_val)
                                                    mem.store_f32(curve_rad + (cr_base + 2) as usize * 4, rad_val)
                                                    mem.store_f32(curve_rad + (cr_base + 3) as usize * 4, rad_val)
                                                    let ci_next: i64 = ci_cur + 1
                                                    let es1: i32 = es + 1
                                                    es = es1
                                                    ci_cur = ci_next
                                                }
                                            }
                                        }
                                        let si1: i32 = si + 1
                                        si = si1
                                        c_idx = c_idx_end
                                    }
                                    ffi.lml_buf_init(obuf)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal("# Converted from \""))
                                    ffi.lml_buf_push_cstr(obuf, a1)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal("\" by cyhair2pbrt\n# "))
                                    ffi.lml_buf_push_cstr(obuf, mem.literal("The number of strands = "))
                                    ffi.lml_fmt_i64(obuf, c_idx)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal(". user_thickness = "))
                                    fmt_f64_fixed6(obuf, user_thk as f64)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal("\n# Scene bounds: ("))
                                    let mn0: f64 = mem.load_f64(bmin)
                                    let mn1: f64 = mem.load_f64(bmin1)
                                    let mn2: f64 = mem.load_f64(bmin2)
                                    let mx0: f64 = mem.load_f64(bmax)
                                    let mx1: f64 = mem.load_f64(bmax1)
                                    let mx2: f64 = mem.load_f64(bmax2)
                                    fmt_f64_fixed6(obuf, mn0)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
                                    fmt_f64_fixed6(obuf, mn1)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
                                    fmt_f64_fixed6(obuf, mn2)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal(") - ("))
                                    fmt_f64_fixed6(obuf, mx0)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
                                    fmt_f64_fixed6(obuf, mx1)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal(", "))
                                    fmt_f64_fixed6(obuf, mx2)
                                    ffi.lml_buf_push_cstr(obuf, mem.literal(")\n\n\n"))
                                    var oi: i64 = 0
                                    var visit_fail_write: bool = false
                                    var exit_out_loop: i32 = 0
                                    loop {
                                        if !(oi as u64 < c_idx as u64) {
                                            exit_out_loop = 0
                                            break
                                        }
                                        ffi.lml_buf_push_cstr(obuf, mem.literal("Shape \"curve\" \"string type\" [ \"cylinder\" ] \"point3 P\" [ "))
                                        let ob: i64 = oi * 12
                                        var oj: i64 = 0
                                        loop {
                                            let pv: f32 = mem.load_f32(curve_pts + (ob + oj) as usize * 4)
                                            fmt_f64_fixed6(obuf, pv as f64)
                                            ffi.lml_buf_push_u8(obuf, 32)
                                            let oj1: i64 = oj + 1
                                            if !(oj1 as u64 < 12 as u64) {
                                                break
                                            }
                                            oj = oj1
                                        }
                                        ffi.lml_buf_push_cstr(obuf, mem.literal(" ] \"float width0\" [ "))
                                        let rb: i64 = oi << 2
                                        let w0: f32 = mem.load_f32(curve_rad + rb as usize * 4)
                                        let w1: f32 = mem.load_f32(curve_rad + (rb + 3) as usize * 4)
                                        fmt_f64_fixed6(obuf, w0 as f64)
                                        ffi.lml_buf_push_cstr(obuf, mem.literal(" ] \"float width1\" [ "))
                                        fmt_f64_fixed6(obuf, w1 as f64)
                                        ffi.lml_buf_push_cstr(obuf, mem.literal(" ]\n"))
                                        let olen: i32 = mem.load_i32(obuf + layout.LML_BYTE_BUF_LENGTH)
                                        if olen >= 65536 {
                                            let flr: i32 = flush_buf(out_fd, obuf)
                                            if flr == 0 {
                                                exit_out_loop = 1
                                                break
                                            }
                                        }
                                        let oi1: i64 = oi + 1
                                        oi = oi1
                                    }
                                    if exit_out_loop == 0 {
                                        let fl_end: i32 = flush_buf(out_fd, obuf)
                                        if fl_end == 0 {
                                            visit_fail_write = true
                                        } else {
                                            var visit_print_done: bool = false
                                            ffi.lml_buf_free(obuf)
                                            if use_stdout {
                                                visit_print_done = true
                                            } else {
                                                let cl_r: i32 = ffi.lml_fs_close(out_fd)
                                                if cl_r < 0 {
                                                    args_log.err_value(mem.literal("Failed writing output.\n"))
                                                } else {
                                                    visit_print_done = true
                                                }
                                            }
                                            if visit_print_done {
                                                ffi.lml_buf_push_cstr(lbuf, mem.literal("Converted "))
                                                ffi.lml_fmt_i64(lbuf, c_idx)
                                                ffi.lml_buf_push_cstr(lbuf, mem.literal(" strands.\n"))
                                                err_buf_flush(lbuf)
                                                ffi.lml_buf_free(lbuf)
                                                ffi.lml_free(curve_pts)
                                                ffi.lml_free(curve_rad)
                                                ffi.lml_free(seg_pts)
                                                cyhair_free(hair)
                                                return 0
                                            }
                                        }
                                    } else {
                                        visit_fail_write = true
                                    }
                                    if visit_fail_write {
                                        ffi.lml_buf_free(obuf)
                                        args_log.err_value(mem.literal("Failed writing output.\n"))
                                        if !use_stdout {
                                            ffi.lml_fs_close(out_fd)
                                        }
                                    }
                                    ffi.lml_buf_free(lbuf)
                                    ffi.lml_free(curve_pts)
                                    ffi.lml_free(curve_rad)
                                    ffi.lml_free(seg_pts)
                                    cyhair_free(hair)
                                    return 1
                                }
                                ffi.lml_buf_free(lbuf)
                                ffi.lml_free(curve_pts)
                                ffi.lml_free(curve_rad)
                                ffi.lml_free(seg_pts)
                            }
                        }
                        args_log.err_value(mem.literal("Failed to convert CyHair data\n"))
                        cyhair_free(hair)
                        if use_stdout {
                            return 1
                        }
                        ffi.lml_fs_close(out_fd)
                        return 1
                    }
                }
                args_log.err_value(mem.literal("Invalid numeric argument.\n"))
                return 1
            }
        }
    }
    args_log.err_value(mem.literal("usage: cyhair2pbrt [CyHair filename] [pbrt output filename] (max strands) (thickness)\n"))
    return 1
}
