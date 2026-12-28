use abi.calls as ffi
use abi.layout
use formats.image_io
use runtime.args_log
use std.native as mem
use tools.imgtool.img_ops

pub fn imgtool_erfinv(a: f32) -> f32 {
    let ad: f64 = a as f64
    let m: f32 = (1.0 - (ad * ad)) as f32
    let cl: f32 = if m > 1.1754943e-38 as f32 { m } else { 1.1754943e-38 as f32 }
    let t: f32 = ffi.lml_logf(cl)
    let at: f32 = ffi.fabs_f32(t)
    var p: f32 = 0.0
    if at > 6.125 as f32 {
        let h0: f32 = ffi.fmuladd_f32(3.0369757e-10 as f32, t, 2.932431e-8 as f32)
        let h1: f32 = ffi.fmuladd_f32(h0, t, 1.2215033e-6 as f32)
        let h2: f32 = ffi.fmuladd_f32(h1, t, 2.8410896e-5 as f32)
        let h3: f32 = ffi.fmuladd_f32(h2, t, 0.00039355297 as f32)
        let h4: f32 = ffi.fmuladd_f32(h3, t, 0.0030269881 as f32)
        let h5: f32 = ffi.fmuladd_f32(h4, t, 0.004831858 as f32)
        let h6: f32 = ffi.fmuladd_f32(h5, t, -0.26464614 as f32)
        let h7: f32 = ffi.fmuladd_f32(h6, t, 0.8400165 as f32)
        p = h7
        return a * p
    }
    let l0: f32 = ffi.fmuladd_f32(5.4387783e-9 as f32, t, 1.4328606e-7 as f32)
    let l1: f32 = ffi.fmuladd_f32(l0, t, 1.227754e-6 as f32)
    let l2: f32 = ffi.fmuladd_f32(l1, t, 1.1296263e-7 as f32)
    let l3: f32 = ffi.fmuladd_f32(l2, t, -5.6153196e-5 as f32)
    let l4: f32 = ffi.fmuladd_f32(l3, t, -0.0001476977 as f32)
    let l5: f32 = ffi.fmuladd_f32(l4, t, 0.002314687 as f32)
    let l6: f32 = ffi.fmuladd_f32(l5, t, 0.011539256 as f32)
    let l7: f32 = ffi.fmuladd_f32(l6, t, -0.23201548 as f32)
    let l8: f32 = ffi.fmuladd_f32(l7, t, 0.8862269 as f32)
    p = l8
    return a * p
}

pub fn imgtool_sample_normal(u: f32, mu: f32, sigma: f32) -> f32 {
    let ei: f32 = imgtool_erfinv((2.0 as f32 * u) - 1.0 as f32)
    return mu + ((1.4142135 as f32 * sigma) * ei)
}

// Exact C printf("f", (double)v) formatter for float32 values via lml/core.
pub fn imgtool_fmt_f32_fixed6(buf: usize, v: f32) {
    ffi.lml_fmt_f32_fixed(buf, v, 6)
}

// Flush LmlByteBuf to an open file descriptor, returning 1 on success, 0 on write error.
fn flush_fd_buf(fd: i64, buf: usize) -> i32 {
    let lp: usize = buf + layout.LML_BYTE_BUF_LENGTH
    let data_value: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let len32: i32 = mem.load_i32(lp)
    let len_value: i64 = len32 as i64
    var off: i64 = 0
    var exit_wloop: i32 = 0
    loop {
        if off >= len_value {
            exit_wloop = 0
            break
        }
        var nw: i64 = 0
        loop {
            let rem0: i64 = len_value - off
            let rem: i64 = if rem0 > 1073741824 { 1073741824 } else { rem0 }
            nw = ffi.lml_fs_write(fd, data_value + off as usize, rem)
            if nw == -4 {
                continue
            }
            break
        }
        let bad: bool = nw <= 0
        let off1: i64 = off + nw
        if bad {
            exit_wloop = 1
            break
        }
        off = off1
    }
    if exit_wloop == 0 {
        mem.store_i32(lp, 0)
        return 1
    }
    mem.store_i32(lp, 0)
    return 0
}

pub fn imgtool_cmd_assemble(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let out_file: usize = mem.stack(8, 8)
    let im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let full_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let out_meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let wbuf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    if argc < 3 {
        args_log.err_value(mem.literal("imgtool assemble: must specify --outfile and one or more EXR filenames.\n"))
        return 1
    }
    let infiles: usize = ffi.lml_alloc_zero(argc as i64 << 3)
    if infiles == 0 {
        args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
        return 1
    }
    mem.store_usize(out_file, 0)
    mem.store_i32(idx, 2)
    mem.fill(full_im, 0, 40 as usize)
    mem.fill(out_meta, 0, layout.IMG_META_SIZE)
    var nin: i32 = 0
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        var nin_n: i32 = 0
        if r1 > 0 {
            nin_n = nin
        } else {
            let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
            let c0: u8 = mem.load_u8(arg)
            let isf: bool = c0 == 45
            if isf || (c0 == 0) {
                exit_aloop = 1
                break
            }
            mem.store_usize(infiles + nin as i64 as usize * 8, arg)
            let nin1: i32 = nin + 1
            nin_n = nin1
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
        nin = nin_n
    }
    if exit_aloop == 0 {
        let outf: usize = mem.load_usize(out_file)
        let no_out: bool = outf == 0
        if !(no_out || (nin <= 0)) {
            let out_c0: u8 = mem.load_u8(outf)
            if out_c0 != 0 {
                var fi: i32 = 0
                var has_full: i32 = 0
                var full_w: i32 = 0
                var full_h: i32 = 0
                var full_ch: i32 = 0
                var first_cs: i32 = 0
                var seen: usize = 0
                var seen_mult: i64 = 0
                var exit_floop: i32 = 0
                var fn_value: usize = 0
                loop {
                    if fi >= nin {
                        exit_floop = 0
                        break
                    }
                    fn_value = mem.load_usize(infiles + fi as i64 as usize * 8)
                    let flen32: i32 = ffi.lml_str_len(fn_value)
                    let flen: i64 = flen32 as u32 as i64
                    if !(flen >= 4) {
                        exit_floop = 1
                        break
                    }
                    let isexr: i32 = ffi.lml_str_eq_ascii_icase(fn_value + (flen - 4) as usize, mem.literal(".exr"))
                    if isexr == 0 {
                        exit_floop = 1
                        break
                    }
                    let rok: i32 = img_ops.imgtool_read_image_meta(fn_value, im, meta)
                    if rok == 0 {
                        exit_floop = 2
                        break
                    }
                    let m_hpb_p: usize = meta + layout.IMG_META_HAS_PIXEL_BOUNDS
                    let m_x0_p: usize = meta + layout.IMG_META_XMIN
                    let m_y0_p: usize = meta + layout.IMG_META_YMIN
                    let m_x1_p: usize = meta + layout.IMG_META_XMAX_EXCL
                    let m_y1_p: usize = meta + layout.IMG_META_YMAX_EXCL
                    let m_cs_p: usize = meta + layout.IMG_META_CS_ID
                    let m_hfr: i32 = mem.load_i32(meta + layout.IMG_META_HAS_FULL_RES)
                    let m_fw: i32 = mem.load_i32(meta + layout.IMG_META_FULL_W)
                    let m_fh: i32 = mem.load_i32(meta + layout.IMG_META_FULL_H)
                    let fr_ok0: bool = m_hfr != 0
                    let fr_ok1: bool = m_fw > 0
                    let fr_ok2: bool = m_fh > 0
                    var has_full_n: i32 = 0
                    var full_w_n: i32 = 0
                    var full_h_n: i32 = 0
                    var full_ch_n: i32 = 0
                    var first_cs_n: i32 = 0
                    var seen_n: usize = 0
                    var seen_mult_n: i64 = 0
                    if (fr_ok0 && fr_ok1) && fr_ok2 {
                        let m_hpb: i32 = mem.load_i32(m_hpb_p)
                        if m_hpb != 0 {
                            var visit_copy_prep: bool = false
                            var visit_skip_pb_oob: bool = false
                            let px0: i32 = mem.load_i32(m_x0_p)
                            let py0: i32 = mem.load_i32(m_y0_p)
                            let px1: i32 = mem.load_i32(m_x1_p)
                            let py1: i32 = mem.load_i32(m_y1_p)
                            let m_cs: i32 = mem.load_i32(m_cs_p)
                            let iw: i32 = mem.load_i32(im + layout.PBRT_IMAGE_WIDTH)
                            let ih: i32 = mem.load_i32(im + layout.PBRT_IMAGE_HEIGHT)
                            let ich: i32 = mem.load_i32(im + layout.PBRT_IMAGE_CHANNELS)
                            let ifmt: i32 = mem.load_i32(im + layout.PBRT_IMAGE_FORMAT)
                            let ienc: i32 = mem.load_i32(im + layout.PBRT_IMAGE_ENCODING)
                            var cfw: i32 = 0
                            var cfh: i32 = 0
                            var cfch: i32 = 0
                            var cfcs: i32 = 0
                            var cseen: usize = 0
                            if has_full == 0 {
                                let f_x0: bool = px0 >= 0
                                let f_y0: bool = py0 >= 0
                                let f_ox: bool = px0 <= px1
                                let f_oy: bool = py0 <= py1
                                let f_x1: bool = px1 <= m_fw
                                let f_y1: bool = py1 <= m_fh
                                let f_endx: i64 = px0 as i64 + iw as i64
                                let f_endy: i64 = py0 as i64 + ih as i64
                                let f_ex: bool = f_endx <= m_fw as i64
                                let f_ey: bool = f_endy <= m_fh as i64
                                let fa0: bool = f_x0 && f_y0
                                let fa1: bool = f_x1 && f_y1
                                let fa2: bool = f_ex && f_ey
                                let fa3: bool = f_ox && f_oy
                                let fa01: bool = fa0 && fa1
                                if fa01 && (fa2 && fa3) {
                                    let npix_f: i64 = m_fw as i64 * m_fh as i64
                                    if !(npix_f as u64 <= 576460752303423487 as u64) {
                                        exit_floop = 3
                                        break
                                    }
                                    let init_ok: i32 = ffi.lml_img_init(full_im, m_fw, m_fh, ich, ifmt, ienc)
                                    if init_ok == 0 {
                                        exit_floop = 3
                                        break
                                    }
                                    let seen_a: usize = ffi.lml_alloc_zero(npix_f)
                                    if seen_a == 0 {
                                        exit_floop = 3
                                        break
                                    }
                                    mem.store_i32(out_meta + layout.IMG_META_CS_ID, m_cs)
                                    mem.copy(out_meta + layout.IMG_META_CUSTOM_CHROMA, meta + layout.IMG_META_CUSTOM_CHROMA, 32 as usize)
                                    cfw = m_fw
                                    cfh = m_fh
                                    cfch = ich
                                    cfcs = m_cs
                                    cseen = seen_a
                                    visit_copy_prep = true
                                } else {
                                    visit_skip_pb_oob = true
                                }
                            } else {
                                let eq_fw: bool = m_fw == full_w
                                if eq_fw && (m_fh == full_h) {
                                    let c_x0: bool = px0 >= 0
                                    let c_y0: bool = py0 >= 0
                                    let c_ox: bool = px0 <= px1
                                    let c_oy: bool = py0 <= py1
                                    let c_x1: bool = px1 <= full_w
                                    let c_y1: bool = py1 <= full_h
                                    let c_endx: i64 = px0 as i64 + iw as i64
                                    let c_endy: i64 = py0 as i64 + ih as i64
                                    let c_ex: bool = c_endx <= full_w as i64
                                    let c_ey: bool = c_endy <= full_h as i64
                                    let ca0: bool = c_x0 && c_y0
                                    let ca1: bool = c_x1 && c_y1
                                    let ca2: bool = c_ex && c_ey
                                    let ca3: bool = c_ox && c_oy
                                    let ca01: bool = ca0 && ca1
                                    if ca01 && (ca2 && ca3) {
                                        if ich == full_ch {
                                            let csc: i32 = img_ops.imgtool_cs_compat(m_cs, first_cs)
                                            if csc != 0 {
                                                cfw = full_w
                                                cfh = full_h
                                                cfch = full_ch
                                                cfcs = first_cs
                                                cseen = seen
                                                visit_copy_prep = true
                                            } else {
                                                args_log.err_value(mem.literal("Warning: "))
                                                args_log.err_value(fn_value)
                                                args_log.err_value(mem.literal(": color space doesn't match first image's color space. Ignoring this file.\n"))
                                                ffi.lml_img_free(im)
                                                has_full_n = has_full
                                                full_w_n = full_w
                                                full_h_n = full_h
                                                full_ch_n = full_ch
                                                first_cs_n = first_cs
                                                seen_n = seen
                                                seen_mult_n = seen_mult
                                            }
                                        } else {
                                            args_log.err_value(mem.literal("Warning: "))
                                            args_log.err_value(fn_value)
                                            args_log.err_value(mem.literal(": channel count doesn't match first EXR file. Ignoring this file.\n"))
                                            ffi.lml_img_free(im)
                                            has_full_n = has_full
                                            full_w_n = full_w
                                            full_h_n = full_h
                                            full_ch_n = full_ch
                                            first_cs_n = first_cs
                                            seen_n = seen
                                            seen_mult_n = seen_mult
                                        }
                                    } else {
                                        visit_skip_pb_oob = true
                                    }
                                } else {
                                    args_log.err_value(mem.literal("Warning: "))
                                    args_log.err_value(fn_value)
                                    args_log.err_value(mem.literal(": full resolution doesn't match first EXR file. Ignoring this file.\n"))
                                    ffi.lml_img_free(im)
                                    has_full_n = has_full
                                    full_w_n = full_w
                                    full_h_n = full_h
                                    full_ch_n = full_ch
                                    first_cs_n = first_cs
                                    seen_n = seen
                                    seen_mult_n = seen_mult
                                }
                            }
                            if visit_copy_prep {
                                let cfw64: i64 = cfw as i64
                                let has_px0: bool = iw > 0
                                var sm_after: i64 = 0
                                if has_px0 && (ih > 0) {
                                    var cy: i32 = 0
                                    var sm_y: i64 = seen_mult
                                    loop {
                                        if cy >= ih {
                                            sm_after = sm_y
                                            break
                                        }
                                        var cx: i32 = 0
                                        var sm_x: i64 = sm_y
                                        var sm_x_end: i64 = 0
                                        loop {
                                            if cx >= iw {
                                                sm_x_end = sm_x
                                                break
                                            }
                                            let fx: i32 = cx + px0
                                            let fy: i32 = cy + py0
                                            let sp: usize = cseen + ((fy as i64 * cfw64) + fx as i64) as usize
                                            let sv: u8 = mem.load_u8(sp)
                                            let sm_x1: i64 = sm_x + (sv != 0) as i64
                                            mem.store_u8(sp, 1)
                                            var cc: i32 = 0
                                            loop {
                                                let cv: f32 = ffi.lml_img_get_channel(im, cx, cy, cc, 1)
                                                ffi.lml_img_set_channel(full_im, fx, fy, cc, cv)
                                                let cc1: i32 = cc + 1
                                                if !(cc1 < cfch) {
                                                    break
                                                }
                                                cc = cc1
                                            }
                                            let cx1: i32 = cx + 1
                                            cx = cx1
                                            sm_x = sm_x1
                                        }
                                        let cy1: i32 = cy + 1
                                        cy = cy1
                                        sm_y = sm_x_end
                                    }
                                } else {
                                    sm_after = seen_mult
                                }
                                ffi.lml_img_free(im)
                                has_full_n = 1
                                full_w_n = cfw
                                full_h_n = cfh
                                full_ch_n = cfch
                                first_cs_n = cfcs
                                seen_n = cseen
                                seen_mult_n = sm_after
                            }
                            if visit_skip_pb_oob {
                                args_log.err_value(mem.literal("Warning: "))
                                args_log.err_value(fn_value)
                                args_log.err_value(mem.literal(": pixel bounds in EXR file isn't inside the full image. Ignoring this file.\n"))
                                ffi.lml_img_free(im)
                                has_full_n = has_full
                                full_w_n = full_w
                                full_h_n = full_h
                                full_ch_n = full_ch
                                first_cs_n = first_cs
                                seen_n = seen
                                seen_mult_n = seen_mult
                            }
                        } else {
                            args_log.err_value(fn_value)
                            args_log.err_value(mem.literal(": doesn't have pixel bounds in image metadata. Skipping.\n"))
                            ffi.lml_img_free(im)
                            has_full_n = has_full
                            full_w_n = full_w
                            full_h_n = full_h
                            full_ch_n = full_ch
                            first_cs_n = first_cs
                            seen_n = seen
                            seen_mult_n = seen_mult
                        }
                    } else {
                        args_log.err_value(fn_value)
                        args_log.err_value(mem.literal(": doesn't have full resolution in image metadata. Skipping.\n"))
                        ffi.lml_img_free(im)
                        has_full_n = has_full
                        full_w_n = full_w
                        full_h_n = full_h
                        full_ch_n = full_ch
                        first_cs_n = first_cs
                        seen_n = seen
                        seen_mult_n = seen_mult
                    }
                    let fi1: i32 = fi + 1
                    fi = fi1
                    has_full = has_full_n
                    full_w = full_w_n
                    full_h = full_h_n
                    full_ch = full_ch_n
                    first_cs = first_cs_n
                    seen = seen_n
                    seen_mult = seen_mult_n
                }
                match exit_floop {
                    0 => {
                        if has_full == 0 {
                            args_log.err_value(mem.literal("imgtool assemble: no valid EXR images to assemble.\n"))
                            ffi.lml_free(infiles)
                            return 1
                        }
                        let tot_px: i64 = full_w as i64 * full_h as i64
                        var ui: i64 = 0
                        var unseen: i64 = 0
                        var unseen1: i64 = 0
                        loop {
                            let uv: u8 = mem.load_u8(seen + ui as usize)
                            unseen1 = unseen + (uv == 0) as i64
                            let ui1: i64 = ui + 1
                            if !(ui1 < tot_px) {
                                break
                            }
                            ui = ui1
                            unseen = unseen1
                        }
                        ffi.lml_buf_init(wbuf)
                        if seen_mult > 0 {
                            ffi.lml_buf_push_cstr(wbuf, mem.literal("Warning: "))
                            ffi.lml_buf_push_cstr(wbuf, outf)
                            ffi.lml_buf_push_cstr(wbuf, mem.literal(": "))
                            ffi.lml_fmt_i64(wbuf, seen_mult)
                            ffi.lml_buf_push_cstr(wbuf, mem.literal(" pixels present in multiple images.\n"))
                        }
                        if unseen1 > 0 {
                            ffi.lml_buf_push_cstr(wbuf, mem.literal("Warning: "))
                            ffi.lml_buf_push_cstr(wbuf, outf)
                            ffi.lml_buf_push_cstr(wbuf, mem.literal(": "))
                            ffi.lml_fmt_i64(wbuf, unseen1)
                            ffi.lml_buf_push_cstr(wbuf, mem.literal(" pixels not present in any images.\n"))
                        }
                        let wd: usize = mem.load_usize(wbuf + layout.LML_BYTE_BUF_DATA)
                        let wl: i32 = mem.load_i32(wbuf + layout.LML_BYTE_BUF_LENGTH)
                        if wl > 0 {
                            ffi.lml_stderr_write(wd, wl)
                        }
                        ffi.lml_buf_free(wbuf)
                        let wok: i32 = img_ops.imgtool_write_image_exr_meta(outf, full_im, out_meta)
                        ffi.lml_free(seen)
                        ffi.lml_img_free(full_im)
                        ffi.lml_free(infiles)
                        if wok != 0 {
                            return 0
                        }
                        args_log.err_value(mem.literal("imgtool: failed to write "))
                        args_log.err_value(outf)
                        args_log.err_value(mem.literal("\n"))
                        return 1
                    }
                    1 => {
                        args_log.err_value(mem.literal("imgtool assemble: only EXR images include the image bounding boxes that \"assemble\" needs.\n"))
                    }
                    2 => {
                        args_log.err_value(mem.literal("imgtool: failed to read "))
                        args_log.err_value(fn_value)
                        args_log.err_value(mem.literal("\n"))
                    }
                    _ => {
                        args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                        ffi.lml_img_free(im)
                    }
                }
                if seen != 0 {
                    ffi.lml_free(seen)
                }
                ffi.lml_img_free(full_im)
                ffi.lml_free(infiles)
                return 1
            }
        }
    }
    ffi.lml_free(infiles)
    args_log.err_value(mem.literal("imgtool assemble: must specify --outfile and one or more EXR filenames.\n"))
    return 1
}

// Draw a colored border box around [bx0, bx1) x [by0, by1) with width bw.
// Clips all 4 border strips against [0, img_w) x [0, img_h) in 64-bit to avoid i32 wraparound.
fn splitn_draw_box(img: usize, bx0: i64, by0: i64, bx1: i64, by1: i64, bw: i64, r: f32, g: f32, b: f32) {
    let w32: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h32: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let iw: i64 = w32 as i64
    let ih: i64 = h32 as i64
    let x_lo: i64 = bx0 - bw
    let x_hi: i64 = bx1 + bw
    let y_lo: i64 = by0 - bw
    let y_hi: i64 = by1 + bw
    let cx_lo: i64 = if x_lo < 0 { 0 } else { x_lo }
    let cx_hi: i64 = if x_hi > iw { iw } else { x_hi }
    let ty_lo: i64 = if y_lo < 0 { 0 } else { y_lo }
    let ty_hi: i64 = if by0 > ih { ih } else { by0 }
    let by_lo: i64 = if by1 < 0 { 0 } else { by1 }
    let by_hi: i64 = if y_hi > ih { ih } else { y_hi }
    let my_lo: i64 = if by0 < 0 { 0 } else { by0 }
    let my_hi: i64 = if by1 > ih { ih } else { by1 }
    let lx_hi: i64 = if bx0 > iw { iw } else { bx0 }
    let rx_lo: i64 = if bx1 < 0 { 0 } else { bx1 }
    var ty: i64 = ty_lo
    var by: i64 = 0
    loop {
        if ty >= ty_hi {
            by = by_lo
            break
        }
        var tx: i64 = cx_lo
        while !(tx >= cx_hi) {
            let tx32: i32 = tx as i32
            let ty32: i32 = ty as i32
            ffi.lml_img_set_channel(img, tx32, ty32, 0, r)
            ffi.lml_img_set_channel(img, tx32, ty32, 1, g)
            ffi.lml_img_set_channel(img, tx32, ty32, 2, b)
            let tx1: i64 = tx + 1
            tx = tx1
        }
        let ty1: i64 = ty + 1
        ty = ty1
    }
    var lx: i64 = 0
    loop {
        if by >= by_hi {
            lx = cx_lo
            break
        }
        var bx: i64 = cx_lo
        while !(bx >= cx_hi) {
            let bx32: i32 = bx as i32
            let by32: i32 = by as i32
            ffi.lml_img_set_channel(img, bx32, by32, 0, r)
            ffi.lml_img_set_channel(img, bx32, by32, 1, g)
            ffi.lml_img_set_channel(img, bx32, by32, 2, b)
            let bx1_n: i64 = bx + 1
            bx = bx1_n
        }
        let by1_n: i64 = by + 1
        by = by1_n
    }
    var rx: i64 = 0
    loop {
        if lx >= lx_hi {
            rx = rx_lo
            break
        }
        var ly: i64 = my_lo
        while !(ly >= my_hi) {
            let lx32: i32 = lx as i32
            let ly32: i32 = ly as i32
            ffi.lml_img_set_channel(img, lx32, ly32, 0, r)
            ffi.lml_img_set_channel(img, lx32, ly32, 1, g)
            ffi.lml_img_set_channel(img, lx32, ly32, 2, b)
            let ly1: i64 = ly + 1
            ly = ly1
        }
        let lx1: i64 = lx + 1
        lx = lx1
    }
    while !(rx >= cx_hi) {
        var ry: i64 = my_lo
        while !(ry >= my_hi) {
            let rx32: i32 = rx as i32
            let ry32: i32 = ry as i32
            ffi.lml_img_set_channel(img, rx32, ry32, 0, r)
            ffi.lml_img_set_channel(img, rx32, ry32, 1, g)
            ffi.lml_img_set_channel(img, rx32, ry32, 2, b)
            let ry1: i64 = ry + 1
            ry = ry1
        }
        let rx1: i64 = rx + 1
        rx = rx1
    }
}

// Build "crops-<outfile>" (inserting "crops-" right after last '/' if a directory is present).
fn make_crops_path(outfile: usize) -> usize {
    let len32: i32 = ffi.lml_str_len(outfile)
    let len_value: i64 = len32 as u32 as i64
    var i: i64 = 0
    var last_sl: i64 = -1
    while !(i >= len_value) {
        let ch: u8 = mem.load_u8(outfile + i as usize)
        let issl0: bool = ch == 47
        let last_sl1: i64 = if issl0 || (ch == 92) { i } else { last_sl }
        let i1: i64 = i + 1
        i = i1
        last_sl = last_sl1
    }
    let out: usize = ffi.lml_alloc_zero(len_value + 7)
    if out == 0 {
        return 0
    }
    if !(last_sl >= 0) {
        mem.copy(out, mem.literal("crops-"), 6 as usize)
        mem.copy(out + 6, outfile, len_value as usize)
        return out
    }
    let dir_len: i64 = last_sl + 1
    mem.copy(out, outfile, dir_len as usize)
    mem.copy(out + dir_len as usize, mem.literal("crops-"), 6 as usize)
    mem.copy(out + (dir_len + 6) as usize, outfile + dir_len as usize, (len_value - dir_len) as usize)
    return out
}

pub fn imgtool_cmd_splitn(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let out_file: usize = mem.stack(8, 8)
    let crop_size: usize = mem.stack(4, 4)
    let crop_str: usize = mem.stack(8, 8)
    let crop_pair: usize = mem.stack(8, 4)
    let crop_x: usize = mem.stack(12, 4)
    let crop_y: usize = mem.stack(12, 4)
    let meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let out_meta: usize = mem.stack(layout.IMG_META_SIZE, 8)
    let result: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let crops_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if argc < 3 {
        args_log.err_value(mem.literal("imgtool splitn: must specify --outfile and one or more input filenames.\n"))
        return 1
    }
    let infiles: usize = ffi.lml_alloc_zero(argc as i64 << 3)
    if infiles == 0 {
        args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
        return 1
    }
    mem.store_usize(out_file, 0)
    mem.store_i32(crop_size, 96)
    mem.store_usize(crop_str, 0)
    mem.store_i32(idx, 2)
    mem.fill(out_meta, 0, layout.IMG_META_SIZE)
    mem.fill(result, 0, 40 as usize)
    mem.fill(crops_im, 0, 40 as usize)
    var nin: i32 = 0
    var ncrops: i32 = 0
    var visit_bad_req: bool = false
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("outfile"), out_file)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        var nin_n: i32 = 0
        var ncrops_n: i32 = 0
        if r1 > 0 {
            nin_n = nin
            ncrops_n = ncrops
        } else {
            let r2: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("cropsize"), crop_size)
            if r2 < 0 {
                exit_aloop = 2
                break
            }
            if r2 > 0 {
                nin_n = nin
                ncrops_n = ncrops
            } else {
                let r3: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("crop"), crop_str)
                if r3 < 0 {
                    exit_aloop = 2
                    break
                }
                if r3 > 0 {
                    if ncrops >= 3 {
                        exit_aloop = 2
                        break
                    }
                    let cs_p: usize = mem.load_usize(crop_str)
                    let pcok: i32 = img_ops.imgtool_parse_csv_i32s(cs_p, crop_pair, 2)
                    if pcok == 0 {
                        exit_aloop = 2
                        break
                    }
                    let cvx: i32 = mem.load_i32(crop_pair)
                    let cvy: i32 = mem.load_i32(crop_pair + 4)
                    let nc64: i64 = ncrops as i64
                    mem.store_i32(crop_x + nc64 as usize * 4, cvx)
                    mem.store_i32(crop_y + nc64 as usize * 4, cvy)
                    let ncrops1: i32 = ncrops + 1
                    nin_n = nin
                    ncrops_n = ncrops1
                } else {
                    let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                    let c0: u8 = mem.load_u8(arg)
                    let isf: bool = c0 == 45
                    if isf || (c0 == 0) {
                        exit_aloop = 1
                        break
                    }
                    mem.store_usize(infiles + nin as i64 as usize * 8, arg)
                    let nin1: i32 = nin + 1
                    nin_n = nin1
                    ncrops_n = ncrops
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
        nin = nin_n
        ncrops = ncrops_n
    }
    match exit_aloop {
        0 => {
            let outf: usize = mem.load_usize(out_file)
            let csz: i32 = mem.load_i32(crop_size)
            let no_out: bool = outf == 0
            if no_out || (nin <= 0) {
                visit_bad_req = true
            } else {
                let out_c0: u8 = mem.load_u8(outf)
                if out_c0 == 0 {
                    visit_bad_req = true
                } else {
                    if !(csz <= 0) {
                        var visit_alloc_imgs: bool = false
                        if ncrops > 0 {
                            let nin64_v: i64 = nin as i64
                            let ncr64_v: i64 = ncrops as i64
                            let cbox_v: i64 = csz as i64 + 10
                            let nm1_v: i64 = nin64_v - 1
                            let ncm1_v: i64 = ncr64_v - 1
                            let xcr_a: i64 = cbox_v * nin64_v
                            let xcr_v: i64 = xcr_a + (6 * nm1_v)
                            let ycr_a: i64 = cbox_v * ncr64_v
                            let ycr_v: i64 = ycr_a + (6 * ncm1_v)
                            let xv_ok0: bool = xcr_v >= 1
                            let xv_ok1: bool = xcr_v <= 2147483647
                            let yv_ok0: bool = ycr_v >= 1
                            let yv_ok1: bool = ycr_v <= 2147483647
                            let xv_ok: bool = xv_ok0 && xv_ok1
                            if xv_ok && (yv_ok0 && yv_ok1) {
                                if (xcr_v * ycr_v) as u64 <= 768614336404564650 as u64 {
                                    visit_alloc_imgs = true
                                }
                            }
                        } else {
                            visit_alloc_imgs = true
                        }
                        if visit_alloc_imgs {
                            let nin64: i64 = nin as i64
                            let images: usize = ffi.lml_alloc_zero(nin64 * layout.PBRT_IMAGE_SIZE as i64)
                            if images == 0 {
                                ffi.lml_free(infiles)
                                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                                return 1
                            }
                            var ri: i32 = 0
                            var w: i32 = 0
                            var h: i32 = 0
                            var ch: i32 = 0
                            var fmt: i32 = 0
                            var enc: i32 = 0
                            var cs0: i32 = 0
                            var visit_free_loaded_err: bool = false
                            var exit_rd_loop: i32 = 0
                            var fn_value: usize = 0
                            loop {
                                if ri >= nin {
                                    exit_rd_loop = 0
                                    break
                                }
                                let ri64: i64 = ri as i64
                                fn_value = mem.load_usize(infiles + ri64 as usize * 8)
                                let imp: usize = images + ri64 as usize * layout.PBRT_IMAGE_SIZE
                                let rok: i32 = img_ops.imgtool_read_image_meta(fn_value, imp, meta)
                                if rok == 0 {
                                    exit_rd_loop = 1
                                    break
                                }
                                let iw: i32 = mem.load_i32(imp + layout.PBRT_IMAGE_WIDTH)
                                let ih: i32 = mem.load_i32(imp + layout.PBRT_IMAGE_HEIGHT)
                                let ic: i32 = mem.load_i32(imp + layout.PBRT_IMAGE_CHANNELS)
                                let ifm: i32 = mem.load_i32(imp + layout.PBRT_IMAGE_FORMAT)
                                let ien: i32 = mem.load_i32(imp + layout.PBRT_IMAGE_ENCODING)
                                let mcs: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
                                var w_n: i32 = 0
                                var h_n: i32 = 0
                                var ch_n: i32 = 0
                                var fmt_n: i32 = 0
                                var enc_n: i32 = 0
                                var cs0_n: i32 = 0
                                if ri == 0 {
                                    mem.store_i32(out_meta + layout.IMG_META_CS_ID, mcs)
                                    mem.copy(out_meta + layout.IMG_META_CUSTOM_CHROMA, meta + layout.IMG_META_CUSTOM_CHROMA, 32 as usize)
                                    w_n = iw
                                    h_n = ih
                                    ch_n = ic
                                    fmt_n = ifm
                                    enc_n = ien
                                    cs0_n = mcs
                                } else {
                                    let ew: bool = iw == w
                                    let eh: bool = ih == h
                                    let ec: bool = ic == ch
                                    let ecs_i: i32 = img_ops.imgtool_cs_compat(mcs, cs0)
                                    let ecs: bool = ecs_i != 0
                                    let c01: bool = ew && eh
                                    if !(c01 && (ec && ecs)) {
                                        exit_rd_loop = 2
                                        break
                                    }
                                    w_n = w
                                    h_n = h
                                    ch_n = ch
                                    fmt_n = fmt
                                    enc_n = enc
                                    cs0_n = cs0
                                }
                                let ri1: i32 = ri + 1
                                ri = ri1
                                w = w_n
                                h = h_n
                                ch = ch_n
                                fmt = fmt_n
                                enc = enc_n
                                cs0 = cs0_n
                            }
                            var n_to_free: i32 = 0
                            var nf_tot: i32 = 0
                            var rc_out: i32 = 0
                            match exit_rd_loop {
                                0 => {
                                    let has_cr: bool = ncrops > 0
                                    if has_cr && (ch < 3) {
                                        args_log.err_value(mem.literal("imgtool splitn: --crop requires 3+ channel RGB images.\n"))
                                        n_to_free = nin
                                        visit_free_loaded_err = true
                                    } else {
                                        let rok_res: i32 = ffi.lml_img_init(result, w, h, ch, fmt, enc)
                                        if rok_res != 0 {
                                            let wf: f32 = w as f32
                                            let hf: f32 = h as f32
                                            let nf: f32 = nin as f32
                                            let nm1: i32 = nin - 1
                                            let wh_pos0: bool = w > 0
                                            if wh_pos0 && (h > 0) {
                                                var sy: i32 = 0
                                                while !(sy >= h) {
                                                    var sim: i32 = 0
                                                    var sx: i32 = 0
                                                    while !(sim >= nin) {
                                                        let src_im: usize = images + sim as i64 as usize * layout.PBRT_IMAGE_SIZE
                                                        var sx_after: i32 = 0
                                                        if sim == nm1 {
                                                            var lx: i32 = sx
                                                            loop {
                                                                if lx >= w {
                                                                    sx_after = lx
                                                                    break
                                                                }
                                                                var lc: i32 = 0
                                                                loop {
                                                                    let lv: f32 = ffi.lml_img_get_channel(src_im, lx, sy, lc, 1)
                                                                    ffi.lml_img_set_channel(result, lx, sy, lc, lv)
                                                                    let lc1: i32 = lc + 1
                                                                    if !(lc1 < ch) {
                                                                        break
                                                                    }
                                                                    lc = lc1
                                                                }
                                                                let lx1: i32 = lx + 1
                                                                lx = lx1
                                                            }
                                                        } else {
                                                            let t1: f32 = ((sim + 1) as f32 / nf) * wf
                                                            let t2: f32 = (((2.0 as f32 * (sy as f32 / hf)) - 1.0 as f32) * wf) / -15.0 as f32
                                                            let x1: i32 = (t1 + t2) as i32
                                                            let lim1_r: i32 = x1 - 3
                                                            let lim1: i32 = if lim1_r > w { w } else { lim1_r }
                                                            let lim2_r: i32 = x1 + 3
                                                            let lim2: i32 = if lim2_r > w { w } else { lim2_r }
                                                            var mx: i32 = sx
                                                            var px: i32 = 0
                                                            loop {
                                                                if mx >= lim1 {
                                                                    px = mx
                                                                    break
                                                                }
                                                                var mc: i32 = 0
                                                                loop {
                                                                    let mv: f32 = ffi.lml_img_get_channel(src_im, mx, sy, mc, 1)
                                                                    ffi.lml_img_set_channel(result, mx, sy, mc, mv)
                                                                    let mc1: i32 = mc + 1
                                                                    if !(mc1 < ch) {
                                                                        break
                                                                    }
                                                                    mc = mc1
                                                                }
                                                                let mx1: i32 = mx + 1
                                                                mx = mx1
                                                            }
                                                            loop {
                                                                if px >= lim2 {
                                                                    sx_after = px
                                                                    break
                                                                }
                                                                var pc: i32 = 0
                                                                loop {
                                                                    ffi.lml_img_set_channel(result, px, sy, pc, 0.0 as f32)
                                                                    let pc1: i32 = pc + 1
                                                                    if !(pc1 < ch) {
                                                                        break
                                                                    }
                                                                    pc = pc1
                                                                }
                                                                let px1: i32 = px + 1
                                                                px = px1
                                                            }
                                                        }
                                                        let sim1: i32 = sim + 1
                                                        sim = sim1
                                                        sx = sx_after
                                                    }
                                                    let sy1: i32 = sy + 1
                                                    sy = sy1
                                                }
                                            }
                                            var visit_write_results: bool = false
                                            var visit_free_res_err: bool = false
                                            if has_cr {
                                                let csz64: i64 = csz as i64
                                                let ncr64: i64 = ncrops as i64
                                                let c_box64: i64 = csz64 + 10
                                                let xcr0_64: i64 = c_box64 * nin64
                                                let xcr_64: i64 = xcr0_64 + (6 * nm1 as i64)
                                                let ncm1_64: i64 = ncr64 - 1
                                                let ycr0_64: i64 = c_box64 * ncr64
                                                let ycr_64: i64 = ycr0_64 + (6 * ncm1_64)
                                                let xcr: i32 = xcr_64 as i32
                                                let ycr: i32 = ycr_64 as i32
                                                let cok_im: i32 = ffi.lml_img_init(crops_im, xcr, ycr, 3, 2, 0)
                                                if cok_im != 0 {
                                                    var wy: i32 = 0
                                                    var ci: i32 = 0
                                                    loop {
                                                        if wy >= ycr {
                                                            ci = 0
                                                            break
                                                        }
                                                        var wx: i32 = 0
                                                        loop {
                                                            ffi.lml_img_set_channel(crops_im, wx, wy, 0, 1.0 as f32)
                                                            ffi.lml_img_set_channel(crops_im, wx, wy, 1, 1.0 as f32)
                                                            ffi.lml_img_set_channel(crops_im, wx, wy, 2, 1.0 as f32)
                                                            let wx1: i32 = wx + 1
                                                            if !(wx1 < xcr) {
                                                                break
                                                            }
                                                            wx = wx1
                                                        }
                                                        let wy1: i32 = wy + 1
                                                        wy = wy1
                                                    }
                                                    while !(ci >= ncrops) {
                                                        let ci64: i64 = ci as i64
                                                        let cx0: i32 = mem.load_i32(crop_x + ci64 as usize * 4)
                                                        let cy0: i32 = mem.load_i32(crop_y + ci64 as usize * 4)
                                                        let cx0_64: i64 = cx0 as i64
                                                        let cy0_64: i64 = cy0 as i64
                                                        let cx1_64: i64 = cx0_64 + csz64
                                                        let cy1_64: i64 = cy0_64 + csz64
                                                        let is_c0: bool = ci == 0
                                                        let is_c1: bool = ci == 1
                                                        let er: f32 = if is_c0 { 0.8 as f32 } else { 0.15 as f32 }
                                                        let eg: f32 = if is_c1 { 0.8 as f32 } else { 0.15 as f32 }
                                                        let eb: f32 = if ci == 2 { 0.8 as f32 } else { 0.15 as f32 }
                                                        splitn_draw_box(result, cx0_64, cy0_64, cx1_64, cy1_64, 5, er, eg, eb)
                                                        let stride64: i64 = csz64 + 16
                                                        let oy_in64: i64 = (ci64 * stride64) + 5
                                                        let oy_end64: i64 = oy_in64 + csz64
                                                        let oy_in: i32 = oy_in64 as i32
                                                        let w_max64: i64 = w as i64 - 1
                                                        let h_max64: i64 = h as i64 - 1
                                                        var ii: i32 = 0
                                                        while !(ii >= nin) {
                                                            let ii64: i64 = ii as i64
                                                            let ox_in64: i64 = (ii64 * stride64) + 5
                                                            let ox_end64: i64 = ox_in64 + csz64
                                                            let ox_in: i32 = ox_in64 as i32
                                                            splitn_draw_box(crops_im, ox_in64, oy_in64, ox_end64, oy_end64, 5, er, eg, eb)
                                                            let cim_src: usize = images + ii64 as usize * layout.PBRT_IMAGE_SIZE
                                                            var dy: i32 = 0
                                                            while !(dy >= csz) {
                                                                let sy_r64: i64 = cy0_64 + dy as i64
                                                                let sy_cl0: i64 = if sy_r64 < 0 { 0 } else { sy_r64 }
                                                                let sy_cl: i64 = if sy_cl0 > h_max64 { h_max64 } else { sy_cl0 }
                                                                let sy_c: i32 = sy_cl as i32
                                                                let oy_c: i32 = oy_in + dy
                                                                var dx: i32 = 0
                                                                loop {
                                                                    let sx_r64: i64 = cx0_64 + dx as i64
                                                                    let sx_cl0: i64 = if sx_r64 < 0 { 0 } else { sx_r64 }
                                                                    let sx_cl: i64 = if sx_cl0 > w_max64 { w_max64 } else { sx_cl0 }
                                                                    let sx_c: i32 = sx_cl as i32
                                                                    let ox_c: i32 = ox_in + dx
                                                                    let vr: f32 = ffi.lml_img_get_channel(cim_src, sx_c, sy_c, 0, 1)
                                                                    let vg: f32 = ffi.lml_img_get_channel(cim_src, sx_c, sy_c, 1, 1)
                                                                    let vb: f32 = ffi.lml_img_get_channel(cim_src, sx_c, sy_c, 2, 1)
                                                                    ffi.lml_img_set_channel(crops_im, ox_c, oy_c, 0, vr)
                                                                    ffi.lml_img_set_channel(crops_im, ox_c, oy_c, 1, vg)
                                                                    ffi.lml_img_set_channel(crops_im, ox_c, oy_c, 2, vb)
                                                                    let dx1: i32 = dx + 1
                                                                    if !(dx1 < csz) {
                                                                        break
                                                                    }
                                                                    dx = dx1
                                                                }
                                                                let dy1: i32 = dy + 1
                                                                dy = dy1
                                                            }
                                                            let ii1: i32 = ii + 1
                                                            ii = ii1
                                                        }
                                                        let ci1: i32 = ci + 1
                                                        ci = ci1
                                                    }
                                                    visit_write_results = true
                                                } else {
                                                    visit_free_res_err = true
                                                }
                                            } else {
                                                visit_write_results = true
                                            }
                                            var rc_fin: i32 = 0
                                            if visit_write_results {
                                                let wok1: i32 = img_ops.imgtool_write_image_exr_meta(outf, result, out_meta)
                                                if wok1 != 0 {
                                                    if has_cr {
                                                        let cpath: usize = make_crops_path(outf)
                                                        if cpath == 0 {
                                                            visit_free_res_err = true
                                                        } else {
                                                            let wok2: i32 = img_ops.imgtool_write_image_exr_meta(cpath, crops_im, out_meta)
                                                            let wg2: bool = wok2 != 0
                                                            if !wg2 {
                                                                args_log.err_value(mem.literal("imgtool: failed to write "))
                                                                args_log.err_value(cpath)
                                                                args_log.err_value(mem.literal("\n"))
                                                            }
                                                            ffi.lml_free(cpath)
                                                            let rc_cr: i32 = if wg2 { 0 } else { 1 }
                                                            rc_fin = rc_cr
                                                        }
                                                    } else {
                                                        rc_fin = 0
                                                    }
                                                } else {
                                                    args_log.err_value(mem.literal("imgtool: failed to write "))
                                                    args_log.err_value(outf)
                                                    args_log.err_value(mem.literal("\n"))
                                                    rc_fin = 1
                                                }
                                            }
                                            if visit_free_res_err {
                                                args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                                                rc_fin = 1
                                            }
                                            ffi.lml_img_free(crops_im)
                                            ffi.lml_img_free(result)
                                            nf_tot = nin
                                            rc_out = rc_fin
                                        } else {
                                            args_log.err_value(mem.literal("imgtool: failed to allocate image buffer.\n"))
                                            n_to_free = nin
                                            visit_free_loaded_err = true
                                        }
                                    }
                                }
                                1 => {
                                    args_log.err_value(mem.literal("imgtool: failed to read "))
                                    args_log.err_value(fn_value)
                                    args_log.err_value(mem.literal("\n"))
                                    n_to_free = ri
                                    visit_free_loaded_err = true
                                }
                                _ => {
                                    args_log.err_value(mem.literal("imgtool splitn: incompatible image resolution, channels, or color space.\n"))
                                    let ri_inc: i32 = ri + 1
                                    n_to_free = ri_inc
                                    visit_free_loaded_err = true
                                }
                            }
                            if visit_free_loaded_err {
                                nf_tot = n_to_free
                                rc_out = 1
                            }
                            var fi: i32 = 0
                            while !(fi >= nf_tot) {
                                ffi.lml_img_free(images + fi as i64 as usize * layout.PBRT_IMAGE_SIZE)
                                let fi1: i32 = fi + 1
                                fi = fi1
                            }
                            ffi.lml_free(images)
                            ffi.lml_free(infiles)
                            return rc_out
                        }
                    }
                }
            }
        }
        1 => {
            visit_bad_req = true
        }
        _ => {
        }
    }
    if visit_bad_req {
        ffi.lml_free(infiles)
        args_log.err_value(mem.literal("imgtool splitn: must specify --outfile and one or more input filenames.\n"))
        return 1
    }
    ffi.lml_free(infiles)
    args_log.err_value(mem.literal("imgtool splitn: --crop requires x,y (at most 3 crops) and --cropsize > 0.\n"))
    return 1
}

pub fn imgtool_cmd_noisybit(argc: i32, argv: usize) -> i32 {
    let idx: usize = mem.stack(4, 4)
    let pix_str: usize = mem.stack(8, 8)
    let pix: usize = mem.stack(8, 4)
    let width: usize = mem.stack(4, 4)
    let sigma: usize = mem.stack(4, 4)
    let n_inst: usize = mem.stack(4, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let pyp: usize = pix + 4
    mem.store_i32(pix, 0)
    mem.store_i32(pyp, 0)
    mem.store_i32(width, 10)
    mem.store_f32(sigma, 1.0 as f32)
    mem.store_i32(n_inst, 100)
    mem.store_usize(pix_str, 0)
    mem.store_i32(idx, 2)
    var fname: usize = 0
    var exit_aloop: i32 = 0
    loop {
        let i: i32 = mem.load_i32(idx)
        if i >= argc {
            exit_aloop = 0
            break
        }
        let r1: i32 = img_ops.imgtool_arg_str(argc, argv, idx, mem.literal("pixel"), pix_str)
        if r1 < 0 {
            exit_aloop = 1
            break
        }
        var fname_n: usize = 0
        if r1 > 0 {
            let psp: usize = mem.load_usize(pix_str)
            let ppok: i32 = img_ops.imgtool_parse_csv_i32s(psp, pix, 2)
            if ppok == 0 {
                exit_aloop = 1
                break
            }
            fname_n = fname
        } else {
            let r2: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("width"), width)
            if r2 < 0 {
                exit_aloop = 1
                break
            }
            if r2 > 0 {
                fname_n = fname
            } else {
                let r3: i32 = img_ops.imgtool_arg_f32(argc, argv, idx, mem.literal("sigma"), sigma)
                if r3 < 0 {
                    exit_aloop = 1
                    break
                }
                if r3 > 0 {
                    fname_n = fname
                } else {
                    let r4: i32 = img_ops.imgtool_arg_i32(argc, argv, idx, mem.literal("n"), n_inst)
                    if r4 < 0 {
                        exit_aloop = 1
                        break
                    }
                    if r4 > 0 {
                        fname_n = fname
                    } else {
                        let arg: usize = mem.load_usize(argv + i as i64 as usize * 8)
                        let c0: u8 = mem.load_u8(arg)
                        if c0 == 45 {
                            exit_aloop = 1
                            break
                        }
                        if fname != 0 {
                            exit_aloop = 1
                            break
                        }
                        fname_n = arg
                    }
                }
            }
        }
        let inow: i32 = mem.load_i32(idx)
        mem.store_i32(idx, inow + 1)
        fname = fname_n
    }
    if exit_aloop == 0 {
        if fname != 0 {
            let fn_c0: u8 = mem.load_u8(fname)
            if fn_c0 != 0 {
                let rok: i32 = image_io.image_read(fname, img)
                if rok == 0 {
                    args_log.err_value(mem.literal("imgtool: failed to read "))
                    args_log.err_value(fname)
                    args_log.err_value(mem.literal("\n"))
                    return 1
                }
                let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
                let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
                let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
                if ch < 3 {
                    args_log.err_value(mem.literal("imgtool noisybit: image must have at least 3 channels (R, G, B).\n"))
                    ffi.lml_img_free(img)
                    return 1
                }
                let px: i32 = mem.load_i32(pix)
                let py: i32 = mem.load_i32(pyp)
                let rad: i32 = mem.load_i32(width)
                let n: i32 = mem.load_i32(n_inst)
                let px64_b: i64 = px as i64
                let py64_b: i64 = py as i64
                let rad64_b: i64 = rad as i64
                let rad_neg: bool = rad64_b < 0
                let xlo: i64 = px64_b - rad64_b
                let xhi: i64 = px64_b + rad64_b
                let ylo: i64 = py64_b - rad64_b
                let yhi: i64 = py64_b + rad64_b
                let b0: bool = xlo < 0
                let b1: bool = xhi >= w as i64
                let b2: bool = ylo < 0
                let b3: bool = yhi >= h as i64
                let o01: bool = b0 || b1
                if rad_neg || (o01 || (b2 || b3)) {
                    ffi.lml_buf_init(buf)
                    ffi.lml_buf_push_cstr(buf, fname)
                    ffi.lml_buf_push_cstr(buf, mem.literal(": pixel ("))
                    ffi.lml_fmt_i64(buf, px as i64)
                    ffi.lml_buf_push_cstr(buf, mem.literal(", "))
                    ffi.lml_fmt_i64(buf, py as i64)
                    ffi.lml_buf_push_cstr(buf, mem.literal(") with width "))
                    ffi.lml_fmt_i64(buf, rad as i64)
                    ffi.lml_buf_push_cstr(buf, mem.literal(" doesn't work with resolution ("))
                    ffi.lml_fmt_i64(buf, w as i64)
                    ffi.lml_buf_push_cstr(buf, mem.literal(", "))
                    ffi.lml_fmt_i64(buf, h as i64)
                    ffi.lml_buf_push_cstr(buf, mem.literal(").\n"))
                    let ed: usize = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
                    let el: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
                    ffi.lml_stderr_write(ed, el)
                    ffi.lml_buf_free(buf)
                    ffi.lml_img_free(img)
                    return 1
                }
                let side: i64 = (rad as i64 << 1) + 1
                let npix: i64 = side * side
                let n3: i64 = n as i64 * 3
                let n_le0: bool = n <= 0
                if n_le0 || (n3 < npix) {
                    args_log.err_value(mem.literal("imgtool noisybit: 3 * n must be >= (2 * width + 1)^2.\n"))
                    ffi.lml_img_free(img)
                    return 1
                }
                ffi.lml_rng_init_default(rng)
                ffi.lml_buf_init(buf)
                let blp: usize = buf + layout.LML_BYTE_BUF_LENGTH
                let fd_m: i64 = ffi.lml_fs_open(mem.literal("m.csv"), 1, 420)
                if fd_m < 0 {
                    args_log.err_value(mem.literal("imgtool: failed to write "))
                    args_log.err_value(mem.literal("m.csv"))
                    args_log.err_value(mem.literal("\n"))
                    ffi.lml_buf_free(buf)
                    ffi.lml_img_free(img)
                    return 1
                }
                var mi: i32 = 0
                var exit_m_iloop: i32 = 0
                loop {
                    if mi >= n {
                        exit_m_iloop = 0
                        break
                    }
                    var mc: i32 = 0
                    var exit_m_cloop: i32 = 0
                    loop {
                        if mc >= 3 {
                            exit_m_cloop = 0
                            break
                        }
                        let neg_r: i32 = 0 - rad
                        var dx: i32 = neg_r
                        while !(dx > rad) {
                            var dy: i32 = neg_r
                            loop {
                                let u: f32 = ffi.lml_rng_uniform_f32(rng)
                                let noise: f32 = imgtool_sample_normal(u, 0.0 as f32, 0.1 as f32)
                                let sx: i32 = px + dx
                                let pv: f32 = ffi.lml_img_get_channel(img, sx, py + dy, mc, 1)
                                let val: f32 = pv + noise
                                let gt_x: bool = dx > neg_r
                                let pfx: u8 = if gt_x || (dy > neg_r) { 44 } else { 32 }
                                ffi.lml_buf_push_u8(buf, pfx)
                                imgtool_fmt_f32_fixed6(buf, val)
                                ffi.lml_buf_push_u8(buf, 32)
                                let dy1: i32 = dy + 1
                                if !(dy1 <= rad) {
                                    break
                                }
                                dy = dy1
                            }
                            let dx1: i32 = dx + 1
                            dx = dx1
                        }
                        ffi.lml_buf_push_u8(buf, 10)
                        let bl: i32 = mem.load_i32(blp)
                        if bl >= 65536 {
                            let fok: i32 = flush_fd_buf(fd_m, buf)
                            if fok == 0 {
                                exit_m_cloop = 1
                                break
                            }
                        }
                        let mc1: i32 = mc + 1
                        mc = mc1
                    }
                    if exit_m_cloop != 0 {
                        exit_m_iloop = 1
                        break
                    }
                    let mi1: i32 = mi + 1
                    mi = mi1
                }
                if exit_m_iloop == 0 {
                    let fok_e: i32 = flush_fd_buf(fd_m, buf)
                    let cl_m: i32 = ffi.lml_fs_close(fd_m)
                    let fg_e0: bool = fok_e != 0
                    if fg_e0 && (cl_m == 0) {
                        let fd_b: i64 = ffi.lml_fs_open(mem.literal("b.csv"), 1, 420)
                        if fd_b < 0 {
                            args_log.err_value(mem.literal("imgtool: failed to write "))
                            args_log.err_value(mem.literal("b.csv"))
                            args_log.err_value(mem.literal("\n"))
                            ffi.lml_buf_free(buf)
                            ffi.lml_img_free(img)
                            return 1
                        }
                        var bi: i32 = 0
                        var exit_b_iloop: i32 = 0
                        loop {
                            if bi >= n {
                                exit_b_iloop = 0
                                break
                            }
                            var bc: i32 = 0
                            loop {
                                let bv: f32 = ffi.lml_img_get_channel(img, px, py, bc, 1)
                                imgtool_fmt_f32_fixed6(buf, bv)
                                ffi.lml_buf_push_u8(buf, 10)
                                let bc1: i32 = bc + 1
                                if !(bc1 < 3) {
                                    break
                                }
                                bc = bc1
                            }
                            let bl_b: i32 = mem.load_i32(blp)
                            if bl_b >= 65536 {
                                let bfok: i32 = flush_fd_buf(fd_b, buf)
                                if bfok == 0 {
                                    exit_b_iloop = 1
                                    break
                                }
                            }
                            let bi1: i32 = bi + 1
                            bi = bi1
                        }
                        if exit_b_iloop == 0 {
                            let bfok_e: i32 = flush_fd_buf(fd_b, buf)
                            let cl_b: i32 = ffi.lml_fs_close(fd_b)
                            ffi.lml_buf_free(buf)
                            ffi.lml_img_free(img)
                            let bfg_e0: bool = bfok_e != 0
                            if bfg_e0 && (cl_b == 0) {
                                return 0
                            }
                        } else {
                            ffi.lml_fs_close(fd_b)
                            ffi.lml_buf_free(buf)
                            ffi.lml_img_free(img)
                        }
                        args_log.err_value(mem.literal("imgtool: failed to write "))
                        args_log.err_value(mem.literal("b.csv"))
                        args_log.err_value(mem.literal("\n"))
                        return 1
                    }
                } else {
                    ffi.lml_fs_close(fd_m)
                }
                args_log.err_value(mem.literal("imgtool: failed to write "))
                args_log.err_value(mem.literal("m.csv"))
                args_log.err_value(mem.literal("\n"))
                ffi.lml_buf_free(buf)
                ffi.lml_img_free(img)
                return 1
            }
        }
    }
    args_log.err_value(mem.literal("imgtool noisybit: usage: imgtool noisybit [--pixel x,y] [--width w] [--sigma s] [--n N] <filename>\n"))
    return 1
}
