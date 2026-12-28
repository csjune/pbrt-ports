use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.ewa
use formats.image_io
use numeric.lanes as vec
use std.native as mem
use tables.storage as data

pub fn ensure_io_hooks() {
    let done: i32 = mem.atomic_load_i32(data.io_hooks_init())
    if done != 0 {
        return
    }
    ffi.lml_exr_set_global_parallel_hooks(mem.function(ffi.lml_parallel_for), mem.function(ffi.lml_parallel_num_threads), mem.function(ffi.lml_thread_yield))
    ffi.lml_imgproc_set_global_parallel_hooks(mem.function(ffi.lml_parallel_for), mem.function(ffi.lml_parallel_num_threads))
    mem.atomic_store_i32(data.io_hooks_init(), 1)
}

pub fn read_entire_file(path: usize, out_len: usize) -> usize {
    let p: usize = ffi.lml_fs_read_file_alloc(path, out_len)
    return p
}

// pbrt_write_entire_file returns 1 on success, 0 on failure.
pub fn write_entire_file(path: usize, data_value: usize, len_value: i64) -> i32 {
    let rc: i32 = ffi.lml_fs_write_file_direct_status(path, data_value, len_value)
    return (rc == 0) as i32
}

pub fn image_init(img: usize, w: i32, h: i32, ch: i32, fmt: i32, enc: i32) -> i32 {
    let r: i32 = ffi.lml_img_init(img, w, h, ch, fmt, enc)
    return r
}

fn image_free(img: usize) {
    ffi.lml_img_free(img)
}

pub fn image_set_channel(img: usize, x: i32, y: i32, c: i32, val: f64) {
    ffi.lml_img_set_channel(img, x, y, c, val as f32)
}

fn image_bilerp(img: usize, u: f64, v: f64, c: i32, wrap: i32) -> f64 {
    let r: f64 = ffi.lml_img_bilerp_channel_f64(img, u, v, c, wrap)
    return r
}

fn image_bilerp_channel(img: usize, u: f64, v: f64, c: i32, wrap: i32) -> f64 {
    let r: f64 = ffi.lml_img_bilerp_channel_f64(img, u, v, c, wrap)
    return r
}

// Check raw binary16 (fmt=1) or binary32 (fmt=2) pixel storage for NaN/Inf.
// Pure integer ops keep this accurate in both FP32 and FP64 builds.
pub fn image_has_nonfinite(img: usize) -> i32 {
    if img == 0 {
        return 0
    }
    let w: i32 = mem.load_i32(img + layout.LML_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
    let ch: i32 = mem.load_i32(img + layout.LML_IMAGE_CHANNELS)
    let fmt: i32 = mem.load_i32(img + layout.LML_IMAGE_FORMAT)
    let pix: usize = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
    let bw: bool = w <= 0
    let bh: bool = h <= 0
    let bc: bool = ch <= 0
    let bp: bool = pix == 0
    let bu: bool = fmt == 0
    let b0: bool = bw || bh
    if (b0 || (bc || bp)) || bu {
        return 0
    }
    let total: i64 = (w as u32 as i64 * h as u32 as i64) * ch as u32 as i64
    if fmt == 1 {
        var i16_value: i64 = 0
        var exit_loop_f16: i32 = 0
        loop {
            let v16: i16 = mem.load_i16(pix + i16_value as usize * 2)
            if (v16 & 31744) == 31744 {
                exit_loop_f16 = 0
                break
            }
            let i16_n: i64 = i16_value + 1
            if i16_n as u64 < total as u64 {
                i16_value = i16_n
                continue
            }
            exit_loop_f16 = 1
            break
        }
        return (exit_loop_f16 == 0) as i32
    }
    if fmt != 2 {
        return 0
    }
    var i32_value: i64 = 0
    var exit_loop_f32: i32 = 0
    loop {
        let v32: i32 = mem.load_i32(pix + i32_value as usize * 4)
        if (v32 & 2139095040) == 2139095040 {
            exit_loop_f32 = 0
            break
        }
        let i32_n: i64 = i32_value + 1
        if i32_n as u64 < total as u64 {
            i32_value = i32_n
            continue
        }
        exit_loop_f32 = 1
        break
    }
    return (exit_loop_f32 == 0) as i32
}

fn aces_filmic_fit(x: f64) -> f64 {
    let r: f64 = ffi.lml_aces_filmic_fit_f64(x)
    return r
}

// Returns 0 for unspecified/custom chromaticities.
fn exr_detect_colorspace(raw: usize) -> i32 {
    let flags: i32 = mem.load_i32(raw)
    if !((flags & 4) != 0) {
        return 0
    }
    let id: i32 = ffi.lml_color_identify(raw + layout.LML_EXR_METADATA_CHROMATICITIES)
    return id
}

// In-place 3x3 color-space matrix conversion over contiguous pixel range [p_lo, p_hi)
fn srgb_conv_range(pix: usize, mat: usize, p_lo: i64, p_hi: i64, ch64: i64, fmt: i32) {
    if p_lo >= p_hi {
        return
    }
    let m00: f64 = mem.load_f64(mat)
    let m01: f64 = mem.load_f64(mat + 8)
    let m02: f64 = mem.load_f64(mat + 16)
    let m10: f64 = mem.load_f64(mat + 24)
    let m11: f64 = mem.load_f64(mat + 32)
    let m12: f64 = mem.load_f64(mat + 40)
    let m20: f64 = mem.load_f64(mat + 48)
    let m21: f64 = mem.load_f64(mat + 56)
    let m22: f64 = mem.load_f64(mat + 64)
    let off_start: i64 = p_lo * ch64
    let off_end: i64 = p_hi * ch64
    if fmt == 2 {
        var foff: i64 = off_start
        while !(foff >= off_end) {
            let fp0: usize = pix + foff as usize * 4
            let fp1: usize = fp0 + 4
            let fp2: usize = fp0 + 8
            let fr_f: f32 = mem.load_f32(fp0)
            let fg_f: f32 = mem.load_f32(fp1)
            let fb_f: f32 = mem.load_f32(fp2)
            let fr: f64 = fr_f as f64
            let fg: f64 = fg_f as f64
            let fb: f64 = fb_f as f64
            let fr0: f64 = m00 * fr
            let fr1: f64 = fr0 + (m01 * fg)
            let fr2: f64 = fr1 + (m02 * fb)
            let fg0: f64 = m10 * fr
            let fg1: f64 = fg0 + (m11 * fg)
            let fg2: f64 = fg1 + (m12 * fb)
            let fb0: f64 = m20 * fr
            let fb1: f64 = fb0 + (m21 * fg)
            let fb2: f64 = fb1 + (m22 * fb)
            mem.store_f32(fp0, fr2 as f32)
            mem.store_f32(fp1, fg2 as f32)
            mem.store_f32(fp2, fb2 as f32)
            let foff1: i64 = foff + ch64
            foff = foff1
        }
        return
    }
    if fmt != 1 {
        return
    }
    var hoff: i64 = off_start
    while !(hoff >= off_end) {
        let hp0: usize = pix + hoff as usize * 2
        let hp1: usize = hp0 + 2
        let hp2: usize = hp0 + 4
        let h0: i16 = mem.load_i16(hp0)
        let h1: i16 = mem.load_i16(hp1)
        let h2: i16 = mem.load_i16(hp2)
        let hr: f64 = ffi.lml_half_to_f32(h0) as f64
        let hg: f64 = ffi.lml_half_to_f32(h1) as f64
        let hb: f64 = ffi.lml_half_to_f32(h2) as f64
        let hr0: f64 = m00 * hr
        let hr1: f64 = hr0 + (m01 * hg)
        let hr2: f64 = hr1 + (m02 * hb)
        let hg0: f64 = m10 * hr
        let hg1: f64 = hg0 + (m11 * hg)
        let hg2: f64 = hg1 + (m12 * hb)
        let hb0: f64 = m20 * hr
        let hb1: f64 = hb0 + (m21 * hg)
        let hb2: f64 = hb1 + (m22 * hb)
        mem.store_i16(hp0, ffi.lml_f32_to_half(hr2 as f32))
        mem.store_i16(hp1, ffi.lml_f32_to_half(hg2 as f32))
        mem.store_i16(hp2, ffi.lml_f32_to_half(hb2 as f32))
        let hoff1: i64 = hoff + ch64
        hoff = hoff1
    }
}

fn srgb_conv_row_worker(y0: i64, y1: i64, tid: i32, ctx: usize) {
    let pix: usize = mem.load_usize(ctx + layout.SRGB_CONV_CTX_PIXELS)
    let mat: usize = mem.load_usize(ctx + layout.SRGB_CONV_CTX_MATRIX)
    let w64: i64 = mem.load_i64(ctx + layout.SRGB_CONV_CTX_WIDTH)
    let ch64: i64 = mem.load_i64(ctx + layout.SRGB_CONV_CTX_CHANNELS)
    let fmt: i32 = mem.load_i32(ctx + layout.SRGB_CONV_CTX_FORMAT)
    let p_lo: i64 = y0 * w64
    srgb_conv_range(pix, mat, p_lo, y1 * w64, ch64, fmt)
}

// Convert RGB pixels of a decoded non-sRGB image (DCI-P3=2, Rec2020=3, ACES2065-1=4)
// in-place into Linear sRGB and update img.colorspace to 1 (sRGB). No-op for sRGB/unspecified.
pub fn image_convert_to_srgb(img: usize) {
    let ctx: usize = mem.stack(layout.SRGB_CONV_CTX_SIZE, 8)
    if img == 0 {
        return
    }
    let p0: usize = img + layout.LML_IMAGE_WIDTH
    let p1: usize = img + layout.LML_IMAGE_HEIGHT
    let p2: usize = img + layout.LML_IMAGE_CHANNELS
    let p3: usize = img + layout.LML_IMAGE_FORMAT
    let p5: usize = img + layout.LML_IMAGE_COLOR_SPACE
    let p6: usize = img + layout.LML_IMAGE_PIXELS
    let cs: i32 = mem.load_i32(p5)
    let is_p3: bool = cs == 2
    let is_r20: bool = cs == 3
    let is_aces: bool = cs == 4
    let m0: usize = if is_p3 { data.dcip3_to_srgb() } else { 0 }
    let m1: usize = if is_r20 { data.rec2020_to_srgb() } else { m0 }
    let mat: usize = if is_aces { data.aces_to_srgb() } else { m1 }
    if mat == 0 {
        return
    }
    let w: i32 = mem.load_i32(p0)
    let h: i32 = mem.load_i32(p1)
    let ch: i32 = mem.load_i32(p2)
    let fmt: i32 = mem.load_i32(p3)
    let pix: usize = mem.load_usize(p6)
    let w_ok: bool = w > 0
    let h_ok: bool = h > 0
    let ch_ok: bool = ch >= 3
    let px_ok: bool = pix != 0
    let is_f32: bool = fmt == 2
    let fmt_ok: bool = is_f32 || (fmt == 1)
    let ok0: bool = w_ok && h_ok
    if !((ok0 && (ch_ok && px_ok)) && fmt_ok) {
        return
    }
    let w64: i64 = w as u32 as i64
    let h64: i64 = h as u32 as i64
    let npix: i64 = w64 * h64
    let ch64: i64 = ch as u32 as i64
    let big: bool = npix >= 16384
    let h_gt1: bool = h > 1
    let nt: i32 = ffi.lml_parallel_num_threads()
    let has_mt: bool = nt > 1
    if (big && h_gt1) && has_mt {
        mem.store_usize(ctx + layout.SRGB_CONV_CTX_PIXELS, pix)
        mem.store_usize(ctx + layout.SRGB_CONV_CTX_MATRIX, mat)
        mem.store_i64(ctx + layout.SRGB_CONV_CTX_WIDTH, w64)
        mem.store_i64(ctx + layout.SRGB_CONV_CTX_CHANNELS, ch64)
        mem.store_i32(ctx + layout.SRGB_CONV_CTX_FORMAT, fmt)
        let chunk0: i64 = (4096 as u64 / w64 as u64) as i64
        let chunk: i64 = if chunk0 == 0 { 1 } else { chunk0 }
        ffi.lml_parallel_for(0, h64, chunk, mem.function(srgb_conv_row_worker), ctx)
    } else {
        srgb_conv_range(pix, mat, 0, npix, ch64, fmt)
    }
    mem.store_i32(p5, 1)
}

pub fn image_read_ex(path: usize, out_img: usize, force_linear: i32) -> i32 {
    let raw: usize = mem.stack(layout.LML_EXR_METADATA_SIZE, 8)
    let r: i32 = image_read_meta_ex(path, out_img, raw, force_linear)
    return r
}

pub fn image_read(path: usize, out_img: usize) -> i32 {
    let r: i32 = image_read_ex(path, out_img, 0)
    return r
}

fn image_read_meta(path: usize, out_img: usize, raw: usize) -> i32 {
    let r: i32 = image_read_meta_ex(path, out_img, raw, 0)
    return r
}

// A zero mask indicates a non-EXR image. Encode PNG/QOI's implicit sRGB
// in the optional format tag for imgtool without reopening the file.
fn image_read_meta_ex(path: usize, out_img: usize, raw: usize, force_linear: i32) -> i32 {
    let flen: usize = mem.stack(8, 8)
    let p_null: bool = path == 0
    if p_null || (out_img == 0) {
        return 0
    }
    ensure_io_hooks()
    let buf: usize = ffi.lml_fs_read_file_alloc(path, flen)
    if buf == 0 {
        return 0
    }
    let len_value: i64 = mem.load_i64(flen)
    if !(len_value >= 4) {
        ffi.lml_free(buf)
        return 0
    }
    let b0: u8 = mem.load_u8(buf)
    let b1: u8 = mem.load_u8(buf + 1)
    let b2: u8 = mem.load_u8(buf + 2)
    let b3: u8 = mem.load_u8(buf + 3)
    let ex0: bool = b0 == 118
    let ex1: bool = b1 == 47
    let ex2: bool = b2 == 49
    let ex3: bool = b3 == 1
    let ea: bool = ex0 && ex1
    if ea && (ex2 && ex3) {
        let r_exr: i32 = ffi.lml_exr_decode_with_metadata(buf, len_value, out_img, raw)
        if r_exr != 0 {
            let cs_id: i32 = exr_detect_colorspace(raw)
            mem.store_i32(out_img + layout.LML_IMAGE_COLOR_SPACE, cs_id)
        }
        ffi.lml_free(buf)
        return r_exr
    }
    codec.write_lml_exr_metadata(raw, rec.zero_lml_exr_metadata())
    let signature: i32 = mem.load_i32(buf)
    let png: bool = signature == 1196314761
    mem.store_i32(raw + layout.LML_EXR_METADATA_FULL_RESOLUTION, (png || (signature == 1718185841)) as i32)
    let r_img: i32 = ffi.lml_img_decode_with_flags(buf, len_value, out_img, force_linear)
    ffi.lml_free(buf)
    return r_img
}

// Parse single-part OpenEXR header channels attribute to verify R/G/B exist
// and recover exact source channel indices for non-standard layouts (e.g. BGRZ).
fn exr_find_rgb_channels(buf: usize, len_value: i64, out_r: usize, out_g: usize, out_b: usize, out_a: usize, out_other: usize, out_nch: usize) -> bool {
    if !(len_value >= 9) {
        return false
    }
    let fb: u8 = mem.load_u8(buf + 5)
    if (fb & 16) != 0 {
        return false
    }
    var pos: i64 = 8
    var seen_ch: bool = false
    var exit_attr_loop: i32 = 0
    loop {
        if !(pos < len_value) {
            exit_attr_loop = 0
            break
        }
        let nc0: u8 = mem.load_u8(buf + pos as usize)
        if nc0 == 0 {
            exit_attr_loop = 1
            break
        }
        var ne: i64 = pos
        var exit_scan_name: i32 = 0
        loop {
            if !(ne < len_value) {
                exit_scan_name = 0
                break
            }
            let nec: u8 = mem.load_u8(buf + ne as usize)
            if nec == 0 {
                exit_scan_name = 1
                break
            }
            let ne1: i64 = ne + 1
            ne = ne1
        }
        if exit_scan_name == 0 {
            exit_attr_loop = 0
            break
        }
        let nlen: i64 = ne - pos
        let tstart: i64 = ne + 1
        var te: i64 = tstart
        var exit_scan_type: i32 = 0
        loop {
            if !(te < len_value) {
                exit_scan_type = 0
                break
            }
            let tec: u8 = mem.load_u8(buf + te as usize)
            if tec == 0 {
                exit_scan_type = 1
                break
            }
            let te1: i64 = te + 1
            te = te1
        }
        if exit_scan_type == 0 {
            exit_attr_loop = 0
            break
        }
        let tlen: i64 = te - tstart
        let sp: i64 = te + 1
        if !((len_value - sp) >= 4) {
            exit_attr_loop = 0
            break
        }
        let sz32: i32 = mem.load_i32(buf + sp as usize)
        let sz64: i64 = sz32 as u32 as i64
        let vstart: i64 = sp + 4
        if !(sz64 as u64 <= (len_value - vstart) as u64) {
            exit_attr_loop = 0
            break
        }
        let val_end: i64 = vstart + sz64
        let nl8: bool = nlen == 8
        var seen_ch_n: bool = false
        if nl8 && (tlen == 6) {
            let atp: usize = buf + tstart as usize
            let an64: i64 = mem.load_i64(buf + pos as usize)
            let an_eq: bool = an64 == 8317134136819148899
            let at0: i32 = mem.load_i32(atp)
            let at1: i16 = mem.load_i16(atp + 4)
            let at0_eq: bool = at0 == 1768712291
            if an_eq && (at0_eq && (at1 == 29811)) {
                var cp: i64 = vstart
                var ci: i32 = 0
                var ir: i32 = -1
                var ig: i32 = -1
                var ib: i32 = -1
                var ia: i32 = -1
                var ho: i32 = 0
                var exit_ch_loop: i32 = 0
                loop {
                    if !(cp < val_end) {
                        exit_ch_loop = 0
                        break
                    }
                    let chc0: u8 = mem.load_u8(buf + cp as usize)
                    if chc0 == 0 {
                        exit_ch_loop = 1
                        break
                    }
                    var ce: i64 = cp
                    var exit_ch_scan: i32 = 0
                    loop {
                        if !(ce < val_end) {
                            exit_ch_scan = 0
                            break
                        }
                        let cec: u8 = mem.load_u8(buf + ce as usize)
                        if cec == 0 {
                            exit_ch_scan = 1
                            break
                        }
                        let ce1: i64 = ce + 1
                        ce = ce1
                    }
                    if exit_ch_scan == 0 {
                        exit_ch_loop = 0
                        break
                    }
                    let clen: i64 = ce - cp
                    let c_meta: i64 = ce + 1
                    if !((val_end - c_meta) >= 16) {
                        exit_ch_loop = 0
                        break
                    }
                    var visit_ch_other: bool = false
                    let cnext: i64 = c_meta + 16
                    var ir1: i32 = 0
                    var ig1: i32 = 0
                    var ib1: i32 = 0
                    var ia1: i32 = 0
                    var ho1: i32 = 0
                    if clen == 1 {
                        if chc0 == 82 {
                            if ir >= 0 {
                                exit_ch_loop = 0
                                break
                            }
                            ir1 = ci
                            ig1 = ig
                            ib1 = ib
                            ia1 = ia
                            ho1 = ho
                        } else {
                            if chc0 == 71 {
                                if ig >= 0 {
                                    exit_ch_loop = 0
                                    break
                                }
                                ir1 = ir
                                ig1 = ci
                                ib1 = ib
                                ia1 = ia
                                ho1 = ho
                            } else {
                                if chc0 == 66 {
                                    if ib >= 0 {
                                        exit_ch_loop = 0
                                        break
                                    }
                                    ir1 = ir
                                    ig1 = ig
                                    ib1 = ci
                                    ia1 = ia
                                    ho1 = ho
                                } else {
                                    if chc0 == 65 {
                                        if ia >= 0 {
                                            exit_ch_loop = 0
                                            break
                                        }
                                        ir1 = ir
                                        ig1 = ig
                                        ib1 = ib
                                        ia1 = ci
                                        ho1 = ho
                                    } else {
                                        visit_ch_other = true
                                    }
                                }
                            }
                        }
                    } else {
                        visit_ch_other = true
                    }
                    if visit_ch_other {
                        ir1 = ir
                        ig1 = ig
                        ib1 = ib
                        ia1 = ia
                        ho1 = 1
                    }
                    let ci1: i32 = ci + 1
                    cp = cnext
                    ci = ci1
                    ir = ir1
                    ig = ig1
                    ib = ib1
                    ia = ia1
                    ho = ho1
                }
                if exit_ch_loop == 0 {
                    exit_attr_loop = 0
                    break
                }
                let ok_r: bool = ir >= 0
                let ok_g: bool = ig >= 0
                let ok_b: bool = ib >= 0
                if !((ok_r && ok_g) && ok_b) {
                    exit_attr_loop = 0
                    break
                }
                mem.store_i32(out_r, ir)
                mem.store_i32(out_g, ig)
                mem.store_i32(out_b, ib)
                mem.store_i32(out_a, ia)
                mem.store_i32(out_other, ho)
                mem.store_i32(out_nch, ci)
                seen_ch_n = true
            } else {
                seen_ch_n = seen_ch
            }
        } else {
            seen_ch_n = seen_ch
        }
        pos = val_end
        seen_ch = seen_ch_n
    }
    return if exit_attr_loop == 0 { false } else { seen_ch }
}

// compaction, and extracts exact (R, G, B) for non-standard layouts like (B, G, R, Z).
// - PNG: rejects color_type 0 (Gray) and 4 (Gray+Alpha) before lml_img_decode_with_flags expands them.
// - Other formats: requires decoded ch >= 3; rejects NaN/Inf when reject_nonfinite .= 0.
pub fn image_read_rgb(path: usize, out_img: usize, reject_nonfinite: i32) -> i32 {
    let flen: usize = mem.stack(8, 8)
    let raw: usize = mem.stack(layout.LML_EXR_METADATA_SIZE, 8)
    let ir_a: usize = mem.stack(4, 4)
    let ig_a: usize = mem.stack(4, 4)
    let ib_a: usize = mem.stack(4, 4)
    let ia_a: usize = mem.stack(4, 4)
    let ho_a: usize = mem.stack(4, 4)
    let nc_a: usize = mem.stack(4, 4)
    let tmp: usize = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let p_null: bool = path == 0
    if p_null || (out_img == 0) {
        return 0
    }
    ensure_io_hooks()
    let buf: usize = ffi.lml_fs_read_file_alloc(path, flen)
    if buf == 0 {
        return 0
    }
    let len_value: i64 = mem.load_i64(flen)
    if len_value >= 4 {
        var visit_fail_img: bool = false
        let b0: u8 = mem.load_u8(buf)
        let b1: u8 = mem.load_u8(buf + 1)
        let b2: u8 = mem.load_u8(buf + 2)
        let b3: u8 = mem.load_u8(buf + 3)
        let ex0: bool = b0 == 118
        let ex1: bool = b1 == 47
        let ex2: bool = b2 == 49
        let ex3: bool = b3 == 1
        let ea: bool = ex0 && ex1
        if ea && (ex2 && ex3) {
            let ch_ok: bool = exr_find_rgb_channels(buf, len_value, ir_a, ig_a, ib_a, ia_a, ho_a, nc_a)
            if ch_ok {
                let r_exr: i32 = ffi.lml_exr_decode_with_metadata(buf, len_value, out_img, raw)
                ffi.lml_free(buf)
                if r_exr == 0 {
                    return 0
                }
                let cs_id: i32 = exr_detect_colorspace(raw)
                mem.store_i32(out_img + layout.LML_IMAGE_COLOR_SPACE, cs_id)
                let w: i32 = mem.load_i32(out_img + layout.LML_IMAGE_WIDTH)
                let h: i32 = mem.load_i32(out_img + layout.LML_IMAGE_HEIGHT)
                let ch: i32 = mem.load_i32(out_img + layout.LML_IMAGE_CHANNELS)
                let fmt: i32 = mem.load_i32(out_img + layout.LML_IMAGE_FORMAT)
                let enc: i32 = mem.load_i32(out_img + layout.LML_IMAGE_ENCODING)
                let pix: usize = mem.load_usize(out_img + layout.LML_IMAGE_PIXELS)
                let bw: bool = w <= 0
                let bh: bool = h <= 0
                let bc: bool = ch < 3
                let bp: bool = pix == 0
                let b01: bool = bw || bh
                if b01 || (bc || bp) {
                    visit_fail_img = true
                } else {
                    var visit_exr_map_chk: bool = false
                    if reject_nonfinite != 0 {
                        let nf_e: i32 = image_has_nonfinite(out_img)
                        if nf_e != 0 {
                            visit_fail_img = true
                        } else {
                            visit_exr_map_chk = true
                        }
                    } else {
                        visit_exr_map_chk = true
                    }
                    if visit_exr_map_chk {
                        let ir: i32 = mem.load_i32(ir_a)
                        let ig: i32 = mem.load_i32(ig_a)
                        let ib: i32 = mem.load_i32(ib_a)
                        let ia: i32 = mem.load_i32(ia_a)
                        let ho: i32 = mem.load_i32(ho_a)
                        let nch: i32 = mem.load_i32(nc_a)
                        let no_other: bool = ho == 0
                        let nc_match: bool = nch == ch
                        let is_rgb3: bool = ch == 3
                        let exact3: bool = is_rgb3 && (ia < 0)
                        let is_rgba4: bool = ch == 4
                        let exact34: bool = exact3 || (is_rgba4 && (ia >= 0))
                        if (no_other && nc_match) && exact34 {
                            return 1
                        }
                        let ir_ok: bool = ir < ch
                        let ig_ok: bool = ig < ch
                        let ib_ok: bool = ib < ch
                        let i_rgb: bool = (ir_ok && ig_ok) && ib_ok
                        let is_f16: bool = fmt == 1
                        if i_rgb && (is_f16 || (fmt == 2)) {
                            let ti_ok: i32 = ffi.lml_img_init(tmp, w, h, 3, fmt, enc)
                            if ti_ok != 0 {
                                mem.store_i32(tmp + layout.LML_IMAGE_COLOR_SPACE, cs_id)
                                let dst_px: usize = mem.load_usize(tmp + layout.LML_IMAGE_PIXELS)
                                let npix: i64 = w as u32 as i64 * h as u32 as i64
                                let ch64: i64 = ch as u32 as i64
                                let ir64: i64 = ir as u32 as i64
                                let ig64: i64 = ig as u32 as i64
                                let ib64: i64 = ib as u32 as i64
                                if is_f16 {
                                    var k16: i64 = 0
                                    loop {
                                        let sb16: i64 = k16 * ch64
                                        let db16: i64 = k16 * 3
                                        let sr16: i64 = sb16 + ir64
                                        let sg16: i64 = sb16 + ig64
                                        let sb_16: i64 = sb16 + ib64
                                        let vr16: i16 = mem.load_i16(pix + sr16 as usize * 2)
                                        let vg16: i16 = mem.load_i16(pix + sg16 as usize * 2)
                                        let vb16: i16 = mem.load_i16(pix + sb_16 as usize * 2)
                                        let dp0_16: usize = dst_px + db16 as usize * 2
                                        mem.store_i16(dp0_16, vr16)
                                        mem.store_i16(dp0_16 + 2, vg16)
                                        mem.store_i16(dp0_16 + 4, vb16)
                                        let k16n: i64 = k16 + 1
                                        if !(k16n as u64 < npix as u64) {
                                            break
                                        }
                                        k16 = k16n
                                    }
                                } else {
                                    var k32: i64 = 0
                                    loop {
                                        let sb32: i64 = k32 * ch64
                                        let db32: i64 = k32 * 3
                                        let sr32: i64 = sb32 + ir64
                                        let sg32: i64 = sb32 + ig64
                                        let sb_32: i64 = sb32 + ib64
                                        let vr32: i32 = mem.load_i32(pix + sr32 as usize * 4)
                                        let vg32: i32 = mem.load_i32(pix + sg32 as usize * 4)
                                        let vb32: i32 = mem.load_i32(pix + sb_32 as usize * 4)
                                        let dp0_32: usize = dst_px + db32 as usize * 4
                                        mem.store_i32(dp0_32, vr32)
                                        mem.store_i32(dp0_32 + 4, vg32)
                                        mem.store_i32(dp0_32 + 8, vb32)
                                        let k32n: i64 = k32 + 1
                                        if !(k32n as u64 < npix as u64) {
                                            break
                                        }
                                        k32 = k32n
                                    }
                                }
                                ffi.lml_img_free(out_img)
                                mem.copy(out_img, tmp, 40 as usize)
                                return 1
                            }
                            visit_fail_img = true
                        } else {
                            visit_fail_img = true
                        }
                    }
                }
            }
        } else {
            var visit_do_img: bool = false
            let sig: i32 = mem.load_i32(buf)
            if sig == 1196314761 {
                if len_value >= 26 {
                    let ih: i32 = mem.load_i32(buf + 12)
                    if ih == 1380206665 {
                        let ct: u8 = mem.load_u8(buf + 25)
                        let is_gray: bool = ct == 0
                        if !(is_gray || (ct == 4)) {
                            visit_do_img = true
                        }
                    }
                }
            } else {
                visit_do_img = true
            }
            if visit_do_img {
                let r_img: i32 = ffi.lml_img_decode_with_flags(buf, len_value, out_img, 0)
                ffi.lml_free(buf)
                if r_img == 0 {
                    return 0
                }
                let iw: i32 = mem.load_i32(out_img + layout.LML_IMAGE_WIDTH)
                let ih2: i32 = mem.load_i32(out_img + layout.LML_IMAGE_HEIGHT)
                let ich: i32 = mem.load_i32(out_img + layout.LML_IMAGE_CHANNELS)
                let ipix: usize = mem.load_usize(out_img + layout.LML_IMAGE_PIXELS)
                let ibw: bool = iw <= 0
                let ibh: bool = ih2 <= 0
                let ibc: bool = ich < 3
                let ibp: bool = ipix == 0
                let ib01: bool = ibw || ibh
                if ib01 || (ibc || ibp) {
                    visit_fail_img = true
                } else {
                    if reject_nonfinite == 0 {
                        return 1
                    }
                    let inf: i32 = image_has_nonfinite(out_img)
                    if inf == 0 {
                        return 1
                    }
                    visit_fail_img = true
                }
            }
        }
        if visit_fail_img {
            ffi.lml_img_free(out_img)
            return 0
        }
    }
    ffi.lml_free(buf)
    return 0
}

// All encoders supported here have three-letter extensions.
fn image_extension(path: usize) -> usize {
    let plen_32: i32 = ffi.lml_str_len(path)
    let plen: i64 = plen_32 as u32 as i64
    return if plen >= 4 { path + (plen - 4) as usize } else { 0 }
}

pub fn image_is_exr(path: usize) -> bool {
    let ext: usize = image_extension(path)
    if ext == 0 {
        return false
    }
    let match_value: i32 = ffi.lml_str_eq_ascii_icase(ext, mem.literal(".exr"))
    return match_value != 0
}

pub fn image_write(path: usize, img: usize) -> i32 {
    let ok_value: i32 = image_write_meta(path, img, 0)
    return ok_value
}

pub fn image_write_meta(path: usize, img: usize, metadata: usize) -> i32 {
    return image_write_transforms(path, img, metadata, 0, 0)
}

pub fn image_write_transforms(path: usize, img: usize, metadata: usize, camera: usize, ndc: usize) -> i32 {
    let out_buf: usize = mem.stack(8, 8)
    let out_len: usize = mem.stack(8, 8)
    let p_null: bool = path == 0
    if p_null || (img == 0) {
        return 0
    }
    ensure_io_hooks()
    mem.store_usize(out_buf, 0)
    mem.store_i64(out_len, 0)
    let ext: usize = image_extension(path)
    if ext == 0 {
        return 0
    }
    let is_exr: i32 = ffi.lml_str_eq_ascii_icase(ext, mem.literal(".exr"))
    var enc_ok: i32 = 0
    if is_exr != 0 {
        if metadata == 0 && camera == 0 && ndc == 0 {
            let ok_exr: i32 = ffi.lml_exr_encode(img, out_buf, out_len)
            enc_ok = ok_exr
        } else {
            let ok_film: i32 = ffi.lml_exr_encode_with_transforms(img, 3, metadata, camera, ndc, out_buf, out_len)
            enc_ok = ok_film
        }
    } else {
        let is_png: i32 = ffi.lml_str_eq_ascii_icase(ext, mem.literal(".png"))
        if is_png != 0 {
            let ok_png: i32 = ffi.lml_img_encode(img, 0, out_buf, out_len)
            enc_ok = ok_png
        } else {
            let is_qoi: i32 = ffi.lml_str_eq_ascii_icase(ext, mem.literal(".qoi"))
            if is_qoi != 0 {
                let ok_qoi: i32 = ffi.lml_img_encode(img, 1, out_buf, out_len)
                enc_ok = ok_qoi
            } else {
                let is_pfm: i32 = ffi.lml_str_eq_ascii_icase(ext, mem.literal(".pfm"))
                if is_pfm != 0 {
                    let ok_pfm: i32 = ffi.lml_img_encode(img, 2, out_buf, out_len)
                    enc_ok = ok_pfm
                } else {
                    let is_hdr: i32 = ffi.lml_str_eq_ascii_icase(ext, mem.literal(".hdr"))
                    if is_hdr == 0 {
                        return 0
                    }
                    let ok_hdr: i32 = ffi.lml_img_encode(img, 3, out_buf, out_len)
                    enc_ok = ok_hdr
                }
            }
        }
    }
    if enc_ok == 0 {
        return 0
    }
    let buf: usize = mem.load_usize(out_buf)
    let len_value: i64 = mem.load_i64(out_len)
    let wok: i32 = write_entire_file(path, buf, len_value)
    ffi.lml_free(buf)
    return wok
}

pub fn set_disable_texture_filtering(v: i32) {
    mem.store_i32(data.disable_tex_filter(), v)
}

pub fn set_disable_image_textures(v: i32) {
    mem.store_i32(data.disable_img_tex(), v)
}

// A normal map owns exactly the original image. Transfer its storage to
// the existing mipmap owner so the same cleanup path handles both cases.
pub fn normalmap_take(mm: usize, src: usize) -> i32 {
    let level: usize = ffi.lml_alloc(layout.LML_IMAGE_SIZE as i64)
    if level == 0 {
        return 0
    }
    let img: rec.LmlImage = codec.read_lml_image(src)
    codec.write_lml_image(level, img)
    codec.write_lml_image(src, rec.zero_lml_image())
    let one: rec.LmlMIPMap = vec.with_lml_mipmap_0(rec.zero_lml_mipmap(), 1)
    let repeat: rec.LmlMIPMap = vec.with_lml_mipmap_1(one, 2)
    let bilinear: rec.LmlMIPMap = vec.with_lml_mipmap_2(repeat, 1)
    let map_value: rec.LmlMIPMap = vec.with_lml_mipmap_4(bilinear, level)
    codec.write_lml_mipmap(mm, map_value)
    return 1
}

pub fn mipmap_init(mm: usize, src: usize, wrap: i32, filter_mode: i32, max_aniso: f64) -> i32 {
    ensure_io_hooks()
    let r: i32 = ffi.lml_mipmap_init_f32(mm, src, wrap, filter_mode, max_aniso as f32)
    if r == 0 {
        return r
    }
    let dit: i32 = mem.load_i32(data.disable_img_tex())
    if dit == 0 {
        return r
    }
    let m0: usize = mm + layout.LML_MIP_MAP_N_LEVELS
    let nl: i32 = mem.load_i32(m0)
    let lvls: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let nl_gt1: bool = nl > 1
    if !(nl_gt1 && (lvls != 0)) {
        return r
    }
    let top: i32 = nl - 1
    var ci: i32 = 0
    loop {
        ffi.lml_img_free(lvls + ci as i64 as usize * layout.LML_IMAGE_SIZE)
        let ci1: i32 = ci + 1
        if !(ci1 < top) {
            break
        }
        ci = ci1
    }
    mem.copy(lvls, lvls + top as i64 as usize * layout.LML_IMAGE_SIZE, 40 as usize)
    mem.store_i32(m0, 1)
    return r
}

pub fn mipmap_free(mm: usize) {
    ffi.lml_mipmap_free(mm)
}

// PBRT selects isotropic levels from the maximum normalized derivative.
// LML weights the shorter axis by its relative resolution. Supplying the
// span to both axes leaves it unchanged on the longer one. Keep the real
// derivative vectors for EWA, which also uses their orientation.
fn mipmap_filter(mm: usize, s: f64, t: f64, sx: f64, tx: f64, sy: f64, ty: f64, scalar: bool, force_ewa: bool) -> rec.Vec3f {
    if mm == 0 {
        return rec.zero_vec3f()
    }
    let mode: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_FILTER_MODE)
    var u0: f64 = 0.0
    var v0: f64 = 0.0
    var u1: f64 = 0.0
    var v1: f64 = 0.0
    if (mode == 3) || force_ewa {
        let sample: rec.F64x4 = ewa.rect_ewa(mm, s, t, sx, tx, sy, ty, scalar)
        if sample.w > 0.0 {
            let a0: rec.Vec3f = rec.Vec3f { x: sample.x, y: 0.0, z: 0.0 }
            let a1: rec.Vec3f = vec.with_vec3f_1(a0, sample.y)
            let out: rec.Vec3f = vec.with_vec3f_2(a1, sample.z)
            return out
        }
        if force_ewa {
            let f: rec.F64F64F64Result = ffi.lml_mipmap_lookup_ewa_f64(mm, s, t, sx, tx, sy, ty)
            let forced: rec.Vec3f = image_io.rgb_to_vec3(f)
            return forced
        }
        u0 = sx
        v0 = tx
        u1 = sy
        v1 = ty
    } else {
        let ax: f64 = ffi.fabs_f64(sx)
        let ay: f64 = ffi.fabs_f64(tx)
        let bx: f64 = ffi.fabs_f64(sy)
        let by: f64 = ffi.fabs_f64(ty)
        let x: f64 = ffi.maxnum_f64(ax, ay)
        let y: f64 = ffi.maxnum_f64(bx, by)
        let span: f64 = ffi.maxnum_f64(x, y)
        u0 = span
        v0 = span
        u1 = 0.0
        v1 = 0.0
    }
    if scalar {
        let value: f64 = ffi.lml_mipmap_lookup_scalar_f64(mm, s, t, u0, v0, u1, v1)
        let red: rec.Vec3f = rec.Vec3f { x: value, y: 0.0, z: 0.0 }
        return red
    }
    let c: rec.F64F64F64Result = ffi.lml_mipmap_lookup_rgb_f64(mm, s, t, u0, v0, u1, v1)
    let result: rec.Vec3f = image_io.rgb_to_vec3(c)
    return result
}

// FP32 entry points take the original normalized UV derivatives and blend
// levels 0 and 1 when 0 < lod < 1 for trilinear filtering.
pub fn mipmap_lookup_rgb(mm: usize, s: f64, t: f64, dsdx: f64, dtdx: f64, dsdy: f64, dtdy: f64) -> rec.Vec3f {
    let lod: f64 = image_io.mipmap_trilin_base_lod(mm, s, t, dsdx, dtdx, dsdy, dtdy)
    if !(lod > 0.0) {
        let r: rec.Vec3f = mipmap_filter(mm, s, t, dsdx, dtdx, dsdy, dtdy, false, false)
        return r
    }
    let wrap: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_WRAP_MODE)
    let lvls: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let a: rec.F64F64F64Result = ffi.lml_img_bilerp_rgb_f64(lvls, s, t, wrap)
    let b: rec.F64F64F64Result = ffi.lml_img_bilerp_rgb_f64(lvls + layout.LML_IMAGE_SIZE, s, t, wrap)
    let om: f64 = 1.0 - lod
    let m0: f64 = om * a.a
    let m1: f64 = om * a.b
    let m2: f64 = om * a.c
    let o0: f64 = m0 + (lod * b.a)
    let o1: f64 = m1 + (lod * b.b)
    let o2: f64 = m2 + (lod * b.c)
    let v0: rec.Vec3f = rec.Vec3f { x: o0, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, o1)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, o2)
    return v2
}

fn mipmap_lookup_ewa(mm: usize, s: f64, t: f64, dsdx: f64, dtdx: f64, dsdy: f64, dtdy: f64) -> rec.Vec3f {
    let r: rec.Vec3f = mipmap_filter(mm, s, t, dsdx, dtdx, dsdy, dtdy, false, true)
    return r
}

fn scalar_srgb_table() -> usize {
    let state: i32 = mem.atomic_load_i32(data.scalar_srgb_state())
    if state == 2 {
        return data.scalar_srgb()
    }
    let cx: rec.I32FlagResult = vec.exchange_i32(data.scalar_srgb_state(), 0, 1)
    if !cx.flag {
        loop {
            let updated: i32 = mem.atomic_load_i32(data.scalar_srgb_state())
            if updated == 2 {
                break
            }
        }
        return data.scalar_srgb()
    }
    var i: i32 = 0
    loop {
        let u: f64 = i as u32 as f64 / 255.0
        var value: f64 = 0.0
        if i as u32 < 11 as u32 {
            let l: f64 = u / 12.92
            value = l
        } else {
            let v: f64 = ffi.lml_pow((u + 0.055) / 1.055, 2.4)
            value = v
        }
        mem.store_f64(data.scalar_srgb() + i as usize * 8, value)
        let next: i32 = i + 1
        if !(next as u32 < 256 as u32) {
            break
        }
        i = next
    }
    mem.atomic_store_i32(data.scalar_srgb_state(), 2)
    return data.scalar_srgb()
}

// Preserve the footprint of each scalar lookup. A zero footprint (as
// supplied for PLY displacement) selects the base level for bilerp.
pub fn mipmap_lookup_scalar(mm: usize, u: f64, v: f64, ds0: f64, dt0: f64, ds1: f64, dt1: f64) -> f64 {
    if mm == 0 {
        return 0.0
    }
    let levels: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let mode: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_FILTER_MODE)
    let filtered: bool = mode != 0
    let nl: i32 = mem.load_i32(mm)
    let want: bool = (nl > 1) && filtered
    if want && (levels != 0) {
        var visit_validate: bool = false
        var img: usize = 0
        if mode == 1 {
            let lf: f64 = image_io.mipmap_isotropic_lod(nl, ds0, dt0, ds1, dt1)
            if lf < (nl - 1) as f64 {
                let clamped: f64 = ffi.maxnum_f64(lf, 0.0)
                let selected: usize = levels + clamped as u64 as i64 as usize * layout.LML_IMAGE_SIZE
                img = selected
                visit_validate = true
            }
        } else {
            let z0: bool = ds0 == 0.0
            let z1: bool = dt0 == 0.0
            let z2: bool = ds1 == 0.0
            let z3: bool = dt1 == 0.0
            let zx: bool = z0 && z1
            if zx && (z2 && z3) {
                img = levels
                visit_validate = true
            }
        }
        if visit_validate {
            let ok_img: i32 = ffi.lml_img_validate(img)
            if ok_img != 0 {
                let ch: i32 = mem.load_i32(img + layout.LML_IMAGE_CHANNELS)
                let fmt: i32 = mem.load_i32(img + layout.LML_IMAGE_FORMAT)
                let gray: bool = ch == 1
                let rgb: bool = ch == 3
                let rgba: bool = ch == 4
                let supported: bool = gray || (rgb || rgba)
                if supported && (fmt == 0) {
                    let w: i32 = mem.load_i32(img)
                    let h: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
                    let su: f64 = u * w as f64
                    let sv: f64 = v * h as f64
                    let x: f64 = su - 0.5
                    let y: f64 = sv - 0.5
                    let ax: f64 = ffi.fabs_f64(x)
                    let ay: f64 = ffi.fabs_f64(y)
                    let xok: bool = ax < 2147483648.0
                    if xok && (ay < 2147483648.0) {
                        let xi: f64 = ffi.floor_f64(x)
                        let yi: f64 = ffi.floor_f64(y)
                        let ix: i32 = xi as i32
                        let iy: i32 = yi as i32
                        let dx: f64 = x - xi
                        let dy: f64 = y - yi
                        let sx: f64 = 1.0 - dx
                        let sy: f64 = 1.0 - dy
                        let w00: f64 = sx * sy
                        let w10: f64 = dx * sy
                        let w01: f64 = sx * dy
                        let w11: f64 = dx * dy
                        let wrap: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_WRAP_MODE)
                        let enc: i32 = mem.load_i32(img + layout.LML_IMAGE_ENCODING)
                        var lut: usize = 0
                        if enc == 1 {
                            let table: usize = scalar_srgb_table()
                            lut = table
                        } else {
                            lut = 0
                        }
                        let pix: usize = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
                        let x1: i32 = ix + 1
                        let y1: i32 = iy + 1
                        let stride: i64 = ch as u32 as i64
                        let first: i64 = if rgba { 3 } else { 0 }
                        var cidx: i64 = first
                        var sum: f64 = 0.0
                        var acc: f64 = 0.0
                        loop {
                            let cpix: usize = pix + cidx as usize
                            let a: f64 = image_io.scalar_byte(cpix, stride, w, h, wrap, lut, ix, iy)
                            let b: f64 = image_io.scalar_byte(cpix, stride, w, h, wrap, lut, x1, iy)
                            let c: f64 = image_io.scalar_byte(cpix, stride, w, h, wrap, lut, ix, y1)
                            let d: f64 = image_io.scalar_byte(cpix, stride, w, h, wrap, lut, x1, y1)
                            let wa: f64 = w00 * a
                            let wb: f64 = w10 * b
                            let wc: f64 = w01 * c
                            let wd: f64 = w11 * d
                            acc = sum + (((wa + wb) + wc) + wd)
                            let next: i64 = cidx + 1
                            if !(next as u64 < stride as u64) {
                                break
                            }
                            cidx = next
                            sum = acc
                        }
                        return if rgb { acc / 3.0 } else { acc }
                    }
                }
            }
        }
    }
    let generic: f64 = scalar_fallback(mm, u, v, ds0, dt0, ds1, dt1)
    return generic
}

fn scalar_fallback(mm: usize, u: f64, v: f64, du0: f64, dv0: f64, du1: f64, dv1: f64) -> f64 {
    let lod: f64 = image_io.mipmap_trilin_base_lod(mm, u, v, du0, dv0, du1, dv1)
    if !(lod > 0.0) {
        let filtered: rec.Vec3f = mipmap_filter(mm, u, v, du0, dv0, du1, dv1, true, false)
        return filtered.x
    }
    let wrap: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_WRAP_MODE)
    let lvls: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let a: f64 = image_io.mipmap_bilerp_scalar(lvls, u, v, wrap)
    let b: f64 = image_io.mipmap_bilerp_scalar(lvls + layout.LML_IMAGE_SIZE, u, v, wrap)
    let m: f64 = (1.0 - lod) * a
    return m + (lod * b)
}

pub fn film_render_time() -> f64 {
    let v: f64 = mem.load_f64(data.film_seconds())
    return v
}

pub fn exr_set_default_render_time_sec(sec: f64) {
    mem.store_f64(data.film_seconds(), sec)
    ffi.lml_exr_set_default_render_time_sec(sec as f32)
}

pub fn exr_decode(buf: usize, len_value: i64, out_img: usize) -> i32 {
    ensure_io_hooks()
    let r: i32 = ffi.lml_exr_decode(buf, len_value, out_img)
    if r == 0 {
        return r
    }
    let cs_id: i32 = exr_detect_colorspace(buf)
    mem.store_i32(out_img + layout.LML_IMAGE_COLOR_SPACE, cs_id)
    return r
}

pub fn exr_encode(img: usize, out_buf: usize, out_len: usize) -> i32 {
    ensure_io_hooks()
    let r: i32 = ffi.lml_exr_encode(img, out_buf, out_len)
    return r
}

pub fn exr_lines_per_block(comp: i32) -> i32 {
    let r: i32 = ffi.lml_exr_lines_per_block(comp)
    return r
}

pub fn exr_huffman_decompress_u16(src: usize, src_len: i64, dst_u16: usize, dst_count: i64) -> i32 {
    let r: i32 = ffi.lml_exr_huffman_decompress_u16(src, src_len, dst_u16, dst_count)
    return r
}

pub fn exr_wav2d_decode_inplace(buf: usize, i0: i64, nx: i32, ox: i32, ny: i32, oy: i32, mx: i16) {
    ffi.lml_exr_wav2d_decode_inplace(buf, i0, nx, ox, ny, oy, mx)
}

pub fn exr_piz_decompress(src: usize, src_len: i64, dst: usize, dst_len: i64, ch_types: usize, n_ch: i32, width: i32, height: i32) -> i32 {
    let r: i32 = ffi.lml_exr_piz_decompress(src, src_len, dst, dst_len, ch_types, n_ch, width, height)
    return r
}

pub fn exr_pxr24_decompress(src: usize, src_len: i64, dst: usize, dst_len: i64, ch_types: usize, n_ch: i32, width: i32, height: i32) -> i32 {
    let r: i32 = ffi.lml_exr_pxr24_decompress(src, src_len, dst, dst_len, ch_types, n_ch, width, height)
    return r
}

pub fn exr_dwa_to_linear(h: i16) -> i16 {
    let r: i16 = ffi.lml_exr_dwa_to_linear(h)
    return r
}

fn exr_dwa_idct8x8_inplace(data_value: usize, zeroed_rows: i32) {
    ffi.lml_exr_dwa_idct8x8_inplace(data_value, zeroed_rows)
}

pub fn exr_dwa_decompress(src: usize, src_len: i64, dst: usize, dst_len: i64, channels: usize, n_ch: i32, width: i32, height: i32) -> i32 {
    let r: i32 = ffi.lml_exr_dwa_decompress(src, src_len, dst, dst_len, channels, n_ch, width, height)
    return r
}

pub fn exr_decompress_block(comp: i32, src: usize, src_len: i64, dst: usize, dst_len: i64, channels: usize, n_ch: i32, width: i32, height: i32) -> i32 {
    let r: i32 = ffi.lml_exr_decompress_block(comp, src, src_len, dst, dst_len, channels, n_ch, width, height)
    return r
}

pub fn exr_decode_interleaved_f32_alloc(buf: usize, len_value: i64, out_w: usize, out_h: usize, out_nch: usize, out_fmt: usize, out_pixels_f32: usize) -> i32 {
    ensure_io_hooks()
    let r: i32 = ffi.lml_exr_decode_interleaved_f32_alloc(buf, len_value, out_w, out_h, out_nch, out_fmt, out_pixels_f32)
    return r
}

pub fn trimesh_free(m: usize) {
    ffi.lml_ply_free(m)
}

fn ply_promote_arr(src: usize, count: i64, oom_flag: usize) -> usize {
    if src == 0 {
        return 0
    }
    if !(count <= 0) {
        let dst: usize = ffi.lml_alloc(count << 3)
        if dst != 0 {
            var i: i64 = 0
            loop {
                let v: f32 = mem.load_f32(src + i as usize * 4)
                mem.store_f64(dst + i as usize * 8, v as f64)
                let i1: i64 = i + 1
                if !(i1 < count) {
                    break
                }
                i = i1
            }
            ffi.lml_free(src)
            return dst
        }
        mem.store_i32(oom_flag, 1)
    }
    ffi.lml_free(src)
    return 0
}

fn ply_demote_arr(src: usize, count: i64, oom_flag: usize) -> usize {
    let is_null: bool = src == 0
    if is_null || (count <= 0) {
        return 0
    }
    let dst: usize = ffi.lml_alloc(count << 2)
    if dst == 0 {
        mem.store_i32(oom_flag, 1)
        return 0
    }
    var i: i64 = 0
    loop {
        let v: f64 = mem.load_f64(src + i as usize * 8)
        mem.store_f32(dst + i as usize * 4, v as f32)
        let i1: i64 = i + 1
        if !(i1 < count) {
            break
        }
        i = i1
    }
    return dst
}

pub fn ply_promote_f32_to_f64(m: usize) -> i32 {
    let oom: usize = mem.stack(4, 4)
    mem.store_i32(oom, 0)
    if m != 0 {
        let nv: i32 = mem.load_i32(m)
        let nv64: i64 = nv as i64
        let n3: i64 = nv64 * 3
        let n2: i64 = nv64 * 2
        let pp: usize = m + 8
        let np: usize = m + 16
        let up: usize = m + 24
        let p0: usize = mem.load_usize(pp)
        let n0: usize = mem.load_usize(np)
        let u0: usize = mem.load_usize(up)
        let p1: usize = ply_promote_arr(p0, n3, oom)
        let n1: usize = ply_promote_arr(n0, n3, oom)
        let u1: usize = ply_promote_arr(u0, n2, oom)
        mem.store_usize(pp, p1)
        mem.store_usize(np, n1)
        mem.store_usize(up, u1)
    }
    let failed: i32 = mem.load_i32(oom)
    return (failed == 0) as i32
}

pub fn ply_read(path: usize, out_mesh: usize) -> i32 {
    let r: i32 = ffi.lml_ply_read_file(path, out_mesh)
    if r == 0 {
        return 0
    }
    let pok: i32 = ply_promote_f32_to_f64(out_mesh)
    if pok != 0 {
        return r
    }
    ffi.lml_ply_free(out_mesh)
    return 0
}

pub fn ply_write_file(path: usize, mesh: usize) -> i32 {
    let oom: usize = mem.stack(4, 4)
    let tmp: usize = mem.stack(40, 8)
    if mesh == 0 {
        return 0
    }
    mem.store_i32(oom, 0)
    let nv: i32 = mem.load_i32(mesh)
    let nt: i32 = mem.load_i32(mesh + 4)
    let nv64: i64 = nv as i64
    let n3: i64 = nv64 * 3
    let n2: i64 = nv64 * 2
    let p0: usize = mem.load_usize(mesh + 8)
    let n0: usize = mem.load_usize(mesh + 16)
    let u0: usize = mem.load_usize(mesh + 24)
    let idx: usize = mem.load_usize(mesh + 32)
    let pf: usize = ply_demote_arr(p0, n3, oom)
    let nf: usize = ply_demote_arr(n0, n3, oom)
    let uf: usize = ply_demote_arr(u0, n2, oom)
    let failed: i32 = mem.load_i32(oom)
    if failed != 0 {
        ffi.lml_free(pf)
        ffi.lml_free(nf)
        ffi.lml_free(uf)
        return 0
    }
    let t0: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_0(rec.zero_i32_i32_addr_addr_addr_addr_result(), nv)
    let t1: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_1(t0, nt)
    let t2: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_2(t1, pf)
    let t3: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_3(t2, nf)
    let t4: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_4(t3, uf)
    let t5: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_5(t4, idx)
    codec.write_i32_i32_addr_addr_addr_addr_result(tmp, t5)
    let r: i32 = ffi.lml_ply_write_file(path, tmp)
    ffi.lml_free(pf)
    ffi.lml_free(nf)
    ffi.lml_free(uf)
    return r
}

pub fn ply_write_binary(path: usize, mesh: usize) -> i32 {
    let r: i32 = ply_write_file(path, mesh)
    return r
}

pub fn ply_free(m: usize) {
    ffi.lml_ply_free(m)
}

fn ply_read_buf(data_value: usize, len_value: i64, out_mesh: usize) -> i32 {
    let r: i32 = ffi.lml_ply_read_buf(data_value, len_value, out_mesh)
    if r == 0 {
        return 0
    }
    let pok: i32 = ply_promote_f32_to_f64(out_mesh)
    if pok != 0 {
        return r
    }
    ffi.lml_ply_free(out_mesh)
    return 0
}

pub fn ply_read_file(path: usize, out_mesh: usize) -> i32 {
    let r: i32 = ffi.lml_ply_read_file(path, out_mesh)
    if r == 0 {
        return 0
    }
    let pok: i32 = ply_promote_f32_to_f64(out_mesh)
    if pok != 0 {
        return r
    }
    ffi.lml_ply_free(out_mesh)
    return 0
}
