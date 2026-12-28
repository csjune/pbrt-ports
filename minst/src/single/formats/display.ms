use abi.calls as ffi
use abi.layout
use std.native as mem

pub fn display_parse_hostport(hp: usize, out_ip_be: usize, out_port: usize) -> i32 {
    let res: i32 = ffi.lml_ipv4_parse_endpoint(hp, out_ip_be, out_port)
    return res
}

fn push_u32_le(buf: usize, v: i32) -> i32 {
    let tmp: usize = mem.stack(4, 4)
    mem.store_i32(tmp, v)
    let r: i32 = ffi.lml_buf_push_bytes(buf, tmp, 4)
    return r
}

fn push_f32_le(buf: usize, v: f32) -> i32 {
    let tmp: usize = mem.stack(4, 4)
    mem.store_f32(tmp, v)
    let r: i32 = ffi.lml_buf_push_bytes(buf, tmp, 4)
    return r
}

fn display_ch_name(nch: i32, ch: i32) -> usize {
    if nch == 1 {
        return mem.literal("Y")
    }
    match ch {
        0 => {
            return mem.literal("R")
        }
        1 => {
            return mem.literal("G")
        }
        2 => {
            return mem.literal("B")
        }
        _ => {
            return mem.literal("A")
        }
    }
}

// Connect to tev DisplayServer and stream CreateImage + bounded 128x128 tiled UpdateImage packets.
// Returns 1 on success, 0 on error/unreachable.
pub fn display_send_image(host_port: usize, title: usize, img: usize) -> i32 {
    let ip_a: usize = mem.stack(4, 4)
    let port_a: usize = mem.stack(4, 4)
    let pkt: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let bad_hp: bool = host_port == 0
    let bad_img: bool = img == 0
    let bad_t: bool = title == 0
    if (bad_hp || bad_img) || bad_t {
        return 0
    }
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let img_ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
    let img_pix: usize = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    let w_pos: bool = w > 0
    let h_pos: bool = h > 0
    let c_pos: bool = img_ch > 0
    let p_nn: bool = img_pix != 0
    let wh_pos: bool = w_pos && h_pos
    if !(wh_pos && (c_pos && p_nn)) {
        return 0
    }
    let pok: i32 = display_parse_hostport(host_port, ip_a, port_a)
    if pok == 0 {
        return 0
    }
    let ip_be: i32 = mem.load_i32(ip_a)
    let port_h: i32 = mem.load_i32(port_a)
    let fd: i64 = ffi.lml_tcp_connect_ipv4(ip_be, port_h, 5)
    if fd < 0 {
        return 0
    }
    var visit_free_pkt_fail: bool = false
    let nch: i32 = if img_ch > 4 { 4 } else { img_ch }
    ffi.lml_buf_init(pkt)
    let c0: i32 = push_u32_le(pkt, 0)
    let c1: i32 = ffi.lml_buf_push_u8(pkt, 4)
    let c2: i32 = ffi.lml_buf_push_u8(pkt, 1)
    let c3: i32 = ffi.lml_buf_push_cstr(pkt, title)
    let c4: i32 = ffi.lml_buf_push_u8(pkt, 0)
    let c5: i32 = push_u32_le(pkt, w)
    let c6: i32 = push_u32_le(pkt, h)
    let c7: i32 = push_u32_le(pkt, nch)
    let ca0: i32 = c0 & c1
    let ca1: i32 = c2 & c3
    let ca2: i32 = c4 & c5
    let ca3: i32 = c6 & c7
    let ca01: i32 = ca0 & ca1
    if (ca01 & (ca2 & ca3)) != 0 {
        var cci: i32 = 0
        var exit_cr_ch_loop: i32 = 0
        loop {
            if cci >= nch {
                exit_cr_ch_loop = 0
                break
            }
            let ccn: usize = display_ch_name(nch, cci)
            let ce0: i32 = ffi.lml_buf_push_cstr(pkt, ccn)
            let ce1: i32 = ffi.lml_buf_push_u8(pkt, 0)
            if !((ce0 & ce1) != 0) {
                exit_cr_ch_loop = 1
                break
            }
            let cci1: i32 = cci + 1
            cci = cci1
        }
        if exit_cr_ch_loop == 0 {
            let data0: usize = mem.load_usize(pkt + layout.LML_BYTE_BUF_DATA)
            let len0: i32 = mem.load_i32(pkt + layout.LML_BYTE_BUF_LENGTH)
            let d0_nn: bool = data0 != 0
            if d0_nn && (len0 >= 4) {
                mem.store_i32(data0, len0)
                let ok_w0: i32 = ffi.lml_tcp_send_all(fd, data0, len0 as i64)
                ffi.lml_buf_free(pkt)
                if ok_w0 != 0 {
                    var ch: i32 = 0
                    var exit_ch_loop: i32 = 0
                    loop {
                        if ch >= nch {
                            exit_ch_loop = 0
                            break
                        }
                        let ch_name: usize = display_ch_name(nch, ch)
                        var ty: i32 = 0
                        var exit_ty_loop: i32 = 0
                        loop {
                            if ty >= h {
                                exit_ty_loop = 0
                                break
                            }
                            let rem_h: i32 = h - ty
                            let th: i32 = if rem_h > 128 { 128 } else { rem_h }
                            var tx: i32 = 0
                            var exit_tx_loop: i32 = 0
                            loop {
                                if tx >= w {
                                    exit_tx_loop = 0
                                    break
                                }
                                let rem_w: i32 = w - tx
                                let tw: i32 = if rem_w > 128 { 128 } else { rem_w }
                                ffi.lml_buf_init(pkt)
                                let u0: i32 = push_u32_le(pkt, 0)
                                let u1: i32 = ffi.lml_buf_push_u8(pkt, 3)
                                let u2: i32 = ffi.lml_buf_push_u8(pkt, 0)
                                let u3: i32 = ffi.lml_buf_push_cstr(pkt, title)
                                let u4: i32 = ffi.lml_buf_push_u8(pkt, 0)
                                let u5: i32 = ffi.lml_buf_push_cstr(pkt, ch_name)
                                let u6: i32 = ffi.lml_buf_push_u8(pkt, 0)
                                let u7: i32 = push_u32_le(pkt, tx)
                                let u8_value: i32 = push_u32_le(pkt, ty)
                                let u9: i32 = push_u32_le(pkt, tw)
                                let u10: i32 = push_u32_le(pkt, th)
                                let ua0: i32 = u0 & u1
                                let ua1: i32 = u2 & u3
                                let ua2: i32 = u4 & u5
                                let ua3: i32 = u6 & u7
                                let ua4: i32 = u8_value & u9
                                let ua01: i32 = ua0 & ua1
                                let ua23: i32 = ua2 & ua3
                                let ua45: i32 = ua4 & u10
                                if !(((ua01 & ua23) & ua45) != 0) {
                                    exit_tx_loop = 1
                                    break
                                }
                                var ly: i32 = 0
                                var exit_y_loop: i32 = 0
                                loop {
                                    if ly >= th {
                                        exit_y_loop = 0
                                        break
                                    }
                                    var lx: i32 = 0
                                    var exit_x_loop: i32 = 0
                                    loop {
                                        if lx >= tw {
                                            exit_x_loop = 0
                                            break
                                        }
                                        let px: i32 = tx + lx
                                        let vc: f32 = ffi.lml_img_get_channel(img, px, ty + ly, ch, 1)
                                        let pf_ok: i32 = push_f32_le(pkt, vc)
                                        if pf_ok == 0 {
                                            exit_x_loop = 1
                                            break
                                        }
                                        let lx1: i32 = lx + 1
                                        lx = lx1
                                    }
                                    if exit_x_loop != 0 {
                                        exit_y_loop = 1
                                        break
                                    }
                                    let ly1: i32 = ly + 1
                                    ly = ly1
                                }
                                if exit_y_loop != 0 {
                                    exit_tx_loop = 1
                                    break
                                }
                                let data1: usize = mem.load_usize(pkt + layout.LML_BYTE_BUF_DATA)
                                let len1: i32 = mem.load_i32(pkt + layout.LML_BYTE_BUF_LENGTH)
                                let d1_nn: bool = data1 != 0
                                if !(d1_nn && (len1 >= 4)) {
                                    exit_tx_loop = 1
                                    break
                                }
                                mem.store_i32(data1, len1)
                                let ok_w1: i32 = ffi.lml_tcp_send_all(fd, data1, len1 as i64)
                                ffi.lml_buf_free(pkt)
                                if ok_w1 == 0 {
                                    exit_tx_loop = 2
                                    break
                                }
                                let tx1: i32 = tx + 128
                                tx = tx1
                            }
                            match exit_tx_loop {
                                0 => {
                                    let ty1: i32 = ty + 128
                                    ty = ty1
                                    continue
                                }
                                1 => {
                                    exit_ty_loop = 1
                                    break
                                }
                                _ => {
                                    exit_ty_loop = 2
                                    break
                                }
                            }
                        }
                        match exit_ty_loop {
                            0 => {
                                let ch1: i32 = ch + 1
                                ch = ch1
                                continue
                            }
                            1 => {
                                exit_ch_loop = 1
                                break
                            }
                            _ => {
                                exit_ch_loop = 2
                                break
                            }
                        }
                    }
                    match exit_ch_loop {
                        0 => {
                            ffi.lml_tcp_close(fd)
                            return 1
                        }
                        1 => {
                            visit_free_pkt_fail = true
                        }
                        _ => {
                        }
                    }
                }
            } else {
                visit_free_pkt_fail = true
            }
        } else {
            visit_free_pkt_fail = true
        }
    } else {
        visit_free_pkt_fail = true
    }
    if visit_free_pkt_fail {
        ffi.lml_buf_free(pkt)
    }
    ffi.lml_tcp_close(fd)
    return 0
}
