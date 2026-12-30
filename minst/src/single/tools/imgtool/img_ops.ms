use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use runtime.args_log
use std.native as mem

pub fn imgtool_chroma_close(a: f32, b: f32) -> bool {
    let res: bool = ffi.lml_color_chroma_close(a, b)
    return res
}

fn match_colorspace_chroma(c8: usize) -> i32 {
    let rx: f32 = mem.load_f32(c8)
    let ry: f32 = mem.load_f32(c8 + 4)
    let gx: f32 = mem.load_f32(c8 + 8)
    let gy: f32 = mem.load_f32(c8 + 12)
    let bx: f32 = mem.load_f32(c8 + 16)
    let by: f32 = mem.load_f32(c8 + 20)
    let wx: f32 = mem.load_f32(c8 + 24)
    let wy: f32 = mem.load_f32(c8 + 28)
    var id: i32 = 1
    var exit_loop: i32 = 0
    loop {
        let is1: bool = id == 1
        let is2: bool = id == 2
        let nm0: usize = if id == 3 { mem.literal("rec2020") } else { mem.literal("aces2065-1") }
        let nm1: usize = if is2 { mem.literal("dci-p3") } else { nm0 }
        let nm: usize = if is1 { mem.literal("srgb") } else { nm1 }
        let cs: usize = spectrum.colorspace_get_named(nm)
        let crx: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_RED + layout.VEC2F_X)
        let cry: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_RED + layout.VEC2F_Y)
        let cgx: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_GREEN + layout.VEC2F_X)
        let cgy: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_GREEN + layout.VEC2F_Y)
        let cbx: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_BLUE + layout.VEC2F_X)
        let cby: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_BLUE + layout.VEC2F_Y)
        let cwx: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_WHITE + layout.VEC2F_X)
        let cwy: f32 = mem.load_f32(cs + layout.RGB_COLOR_SPACE_WHITE + layout.VEC2F_Y)
        let k0: bool = imgtool_chroma_close(rx, crx)
        let k1: bool = imgtool_chroma_close(ry, cry)
        let k2: bool = imgtool_chroma_close(gx, cgx)
        let k3: bool = imgtool_chroma_close(gy, cgy)
        let k4: bool = imgtool_chroma_close(bx, cbx)
        let k5: bool = imgtool_chroma_close(by, cby)
        let k6: bool = imgtool_chroma_close(wx, cwx)
        let k7: bool = imgtool_chroma_close(wy, cwy)
        let a01: bool = k0 && k1
        let a23: bool = k2 && k3
        let a45: bool = k4 && k5
        let a67: bool = k6 && k7
        let b0: bool = a01 && a23
        if b0 && (a45 && a67) {
            exit_loop = 0
            break
        }
        let id1: i32 = id + 1
        if id1 <= 4 {
            id = id1
            continue
        }
        exit_loop = 1
        break
    }
    return if exit_loop == 0 { id } else { 5 }
}

// Convert inclusive EXR windows to imgtool's exclusive bounds and extent.
fn imgtool_from_metadata(raw: usize, meta: usize) {
    let flags: i32 = mem.load_i32(raw)
    if flags == 0 {
        let tag: i32 = mem.load_i32(raw + layout.LML_EXR_METADATA_FULL_RESOLUTION)
        mem.store_i32(meta, tag)
        return
    }
    if (flags & 4) != 0 {
        let vp: usize = raw + layout.LML_EXR_METADATA_CHROMATICITIES
        let cid: i32 = match_colorspace_chroma(vp)
        mem.store_i32(meta + layout.IMG_META_CS_ID, cid)
        mem.copy(meta + layout.IMG_META_CUSTOM_CHROMA, vp, 32 as usize)
    }
    let data_value: usize = raw + layout.LML_EXR_METADATA_DATA_WINDOW
    let dx0: i32 = mem.load_i32(data_value)
    let dy0: i32 = mem.load_i32(data_value + 4)
    let dx1: i32 = mem.load_i32(data_value + 8)
    let dy1: i32 = mem.load_i32(data_value + 12)
    let dx1_64: i64 = dx1 as i64
    let dy1_64: i64 = dy1 as i64
    let dx1_e64: i64 = dx1_64 + 1
    let dy1_e64: i64 = dy1_64 + 1
    let dw_ox: bool = dx0 as i64 <= dx1_64
    let dw_oy: bool = dy0 as i64 <= dy1_64
    let dw_rx: bool = dx1_e64 <= 2147483647
    let dw_ry: bool = dy1_e64 <= 2147483647
    let dw_o0: bool = dw_ox && dw_oy
    if dw_o0 && (dw_rx && dw_ry) {
        mem.store_i32(meta + layout.IMG_META_HAS_PIXEL_BOUNDS, 1)
        mem.store_i32(meta + layout.IMG_META_XMIN, dx0)
        mem.store_i32(meta + layout.IMG_META_YMIN, dy0)
        mem.store_i32(meta + layout.IMG_META_XMAX_EXCL, dx1_e64 as i32)
        mem.store_i32(meta + layout.IMG_META_YMAX_EXCL, dy1_e64 as i32)
    }
    let display: usize = raw + layout.LML_EXR_METADATA_DISPLAY_WINDOW
    let wx0: i32 = mem.load_i32(display)
    let wy0: i32 = mem.load_i32(display + 4)
    let wx1: i32 = mem.load_i32(display + 8)
    let wy1: i32 = mem.load_i32(display + 12)
    let fw64: i64 = (wx1 as i64 - wx0 as i64) + 1
    let fh64: i64 = (wy1 as i64 - wy0 as i64) + 1
    let fw_lo: bool = fw64 >= 1
    let fw_hi: bool = fw64 <= 2147483647
    let fh_lo: bool = fh64 >= 1
    let fh_hi: bool = fh64 <= 2147483647
    let f_ok0: bool = fw_lo && fw_hi
    if f_ok0 && (fh_lo && fh_hi) {
        mem.store_i32(meta + layout.IMG_META_HAS_FULL_RES, 1)
        mem.store_i32(meta + layout.IMG_META_FULL_W, fw64 as i32)
        mem.store_i32(meta + layout.IMG_META_FULL_H, fh64 as i32)
    }
    let present0: i32 = (flags as u32 >> 3 as u32) as i32 & 1
    let val0: i32 = mem.load_i32(raw + layout.LML_EXR_METADATA_RENDER_TIME)
    mem.store_i32(meta + layout.IMG_META_HAS_RENDER_TIME, present0)
    mem.store_i32(meta + layout.IMG_META_RENDER_TIME, val0)
    let present1: i32 = (flags as u32 >> 4 as u32) as i32 & 1
    let val1: i32 = mem.load_i32(raw + layout.LML_EXR_METADATA_SAMPLES_PER_PIXEL)
    mem.store_i32(meta + layout.IMG_META_HAS_SPP, present1)
    mem.store_i32(meta + layout.IMG_META_SPP, val1)
    let present2: i32 = (flags as u32 >> 5 as u32) as i32 & 1
    let val2: i32 = mem.load_i32(raw + layout.LML_EXR_METADATA_MSE)
    mem.store_i32(meta + layout.IMG_META_HAS_MSE, present2)
    mem.store_i32(meta + layout.IMG_META_MSE, val2)
}

pub fn imgtool_peek_metadata(path: usize, meta: usize) {
    let raw: usize = mem.stack(layout.LML_EXR_METADATA_SIZE, 4)
    mem.fill(meta, 0, layout.IMG_META_SIZE)
    let fd: i64 = ffi.lml_fs_open(path, 0, 0)
    if fd < 0 {
        return
    }
    let hdr0: usize = ffi.lml_alloc_zero(8193)
    if hdr0 == 0 {
        ffi.lml_fs_close(fd)
        return
    }
    let n0: i64 = ffi.lml_fs_read(fd, hdr0, 8192)
    if n0 >= 8 {
        mem.store_u8(hdr0 + n0 as usize, 0)
        let b0: u8 = mem.load_u8(hdr0)
        let b1: u8 = mem.load_u8(hdr0 + 1)
        let b2: u8 = mem.load_u8(hdr0 + 2)
        let b3: u8 = mem.load_u8(hdr0 + 3)
        let png0: bool = b0 == 137
        let png1: bool = b1 == 80
        let png2: bool = b2 == 78
        let png3: bool = b3 == 71
        let pa: bool = png0 && png1
        let is_png: bool = pa && (png2 && png3)
        let q0: bool = b0 == 113
        let q1: bool = b1 == 111
        let q2: bool = b2 == 105
        let q3: bool = b3 == 102
        let qa: bool = q0 && q1
        if is_png || (qa && (q2 && q3)) {
            mem.store_i32(meta + layout.IMG_META_CS_ID, 1)
        } else {
            let magic: i32 = mem.load_i32(hdr0)
            if magic == 20000630 {
                var hdr: usize = hdr0
                var size: i64 = n0
                var cap: i64 = 8192
                var exit_exr_loop: i32 = 0
                var owned: usize = 0
                loop {
                    let read: i32 = ffi.lml_exr_read_metadata(hdr, size, raw)
                    if read != 0 {
                        exit_exr_loop = 0
                        break
                    }
                    if !(cap as u64 < 16777216 as u64) {
                        owned = hdr
                        exit_exr_loop = 1
                        break
                    }
                    let next: i64 = cap << 1
                    let larger: usize = ffi.lml_realloc(hdr, next)
                    if larger == 0 {
                        owned = hdr
                        exit_exr_loop = 1
                        break
                    }
                    let n: i64 = ffi.lml_fs_read(fd, larger + size as usize, next - size)
                    let size2: i64 = size + n
                    if !(n > 0) {
                        owned = larger
                        exit_exr_loop = 1
                        break
                    }
                    hdr = larger
                    size = size2
                    cap = next
                }
                if exit_exr_loop == 0 {
                    imgtool_from_metadata(raw, meta)
                    image_io.read_exr_transforms(hdr, size, meta)
                    owned = hdr
                }
                ffi.lml_fs_close(fd)
                ffi.lml_free(owned)
                return
            }
        }
    }
    ffi.lml_fs_close(fd)
    ffi.lml_free(hdr0)
}

// Normalize colorspace id for pbrt-v4 compatibility comparison (0 unspecified -> 1 sRGB; keep 5 custom distinct).
pub fn imgtool_cs_compat(cs1: i32, cs2: i32) -> i32 {
    let n1: i32 = if cs1 == 0 { 1 } else { cs1 }
    return (n1 == (if cs2 == 0 { 1 } else { cs2 })) as i32
}

pub fn imgtool_read_image_meta(path: usize, out_img: usize, out_meta: usize) -> i32 {
    let raw: usize = mem.stack(layout.LML_EXR_METADATA_SIZE, 4)
    if out_meta != 0 {
        codec.write_img_meta(out_meta, rec.zero_img_meta())
    }
    let ok_value: i32 = image_io.image_read_meta(path, out_img, raw, 0, out_meta)
    if ok_value == 0 {
        return 0
    }
    if out_meta == 0 {
        return 1
    }
    imgtool_from_metadata(raw, out_meta)
    return 1
}

// Write image with optional EXR metadata and camera transforms.
// The encoder emits the offset table and absolute scanline coordinates.
pub fn imgtool_write_image_exr_meta(path: usize, img: usize, meta: usize) -> i32 {
    let out_buf: usize = mem.stack(8, 8)
    let out_len: usize = mem.stack(8, 8)
    let raw: usize = mem.stack(layout.LML_EXR_METADATA_SIZE, 4)
    let tmp_im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let cmat: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let tmp_cs: usize = mem.stack(layout.RGB_COLOR_SPACE_SIZE, 8)
    if meta != 0 {
        let cs_id: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
        let hfr: i32 = mem.load_i32(meta + layout.IMG_META_HAS_FULL_RES)
        let hpb: i32 = mem.load_i32(meta + layout.IMG_META_HAS_PIXEL_BOUNDS)
        let want_cs0: bool = cs_id >= 1
        let want_cs: bool = want_cs0 && (cs_id <= 5)
        let want_fr: bool = hfr != 0
        let want_pb: bool = hpb != 0
        let plen32: i32 = ffi.lml_str_len(path)
        let plen: i64 = plen32 as u32 as i64
        if plen >= 4 {
            let is_exr: i32 = ffi.lml_str_eq_ascii_icase(path + (plen - 4) as usize, mem.literal(".exr"))
            if is_exr != 0 {
                codec.write_lml_exr_metadata(raw, rec.zero_lml_exr_metadata())
                let data_value: usize = raw + layout.LML_EXR_METADATA_DATA_WINDOW
                let display: usize = raw + layout.LML_EXR_METADATA_DISPLAY_WINDOW
                let ch_val: usize = raw + layout.LML_EXR_METADATA_CHROMATICITIES
                let vbit: i32 = if want_fr { 2 } else { 0 }
                let cbit: i32 = if want_cs { 4 } else { 0 }
                let base: i32 = (want_pb as i32 | vbit) | cbit
                if want_pb {
                    let box: rec.I32x4 = codec.read_i32x4(meta + layout.IMG_META_XMIN)
                    codec.write_i32x4(data_value, vec.sub_i32x4(box, rec.I32x4 { x: 0, y: 0, z: 1, w: 1 }))
                }
                if want_fr {
                    let wh: rec.I32x2 = codec.read_i32x2(meta + layout.IMG_META_FULL_W)
                    let max: rec.I32x2 = vec.sub_i32x2(wh, rec.I32x2 { x: 1, y: 1 })
                    codec.write_i32x2(display + 8, max)
                }
                if want_cs {
                    if cs_id == 5 {
                        mem.copy(ch_val, meta + layout.IMG_META_CUSTOM_CHROMA, 32 as usize)
                    } else {
                        let is1: bool = cs_id == 1
                        let is2: bool = cs_id == 2
                        let nm0: usize = if cs_id == 3 { mem.literal("rec2020") } else { mem.literal("aces2065-1") }
                        let nm1: usize = if is2 { mem.literal("dci-p3") } else { nm0 }
                        let nm: usize = if is1 { mem.literal("srgb") } else { nm1 }
                        let cs: usize = spectrum.colorspace_get_named(nm)
                        mem.copy(ch_val, cs, 32 as usize)
                    }
                }
                let present0: i32 = mem.load_i32(meta + layout.IMG_META_HAS_RENDER_TIME)
                let flags0: i32 = base | (if present0 != 0 { 8 } else { 0 })
                let val0: i32 = mem.load_i32(meta + layout.IMG_META_RENDER_TIME)
                mem.store_i32(raw + layout.LML_EXR_METADATA_RENDER_TIME, val0)
                let present1: i32 = mem.load_i32(meta + layout.IMG_META_HAS_SPP)
                let flags1: i32 = flags0 | (if present1 != 0 { 16 } else { 0 })
                let val1: i32 = mem.load_i32(meta + layout.IMG_META_SPP)
                mem.store_i32(raw + layout.LML_EXR_METADATA_SAMPLES_PER_PIXEL, val1)
                let present2: i32 = mem.load_i32(meta + layout.IMG_META_HAS_MSE)
                let flags2: i32 = flags1 | (if present2 != 0 { 32 } else { 0 })
                let val2: i32 = mem.load_i32(meta + layout.IMG_META_MSE)
                mem.store_i32(raw + layout.LML_EXR_METADATA_MSE, val2)
                mem.store_i32(raw, flags2)
                let transforms = mem.load_i32(meta + layout.IMG_META_TRANSFORMS)
                let camera: usize = if (transforms & 1) != 0 { meta + layout.IMG_META_WORLD_TO_CAMERA } else { 0 }
                let ndc: usize = if (transforms & 2) != 0 { meta + layout.IMG_META_WORLD_TO_NDC } else { 0 }
                let ok_value: i32 = ffi.lml_exr_encode_with_transforms(img, 3, raw, camera, ndc, out_buf, out_len)
                if ok_value == 0 {
                    return 0
                }
                let buf: usize = mem.load_usize(out_buf)
                let len_value: i64 = mem.load_i64(out_len)
                let wok2: i32 = image_io.write_entire_file(path, buf, len_value)
                ffi.lml_free(buf)
                return wok2
            }
        }
        let c_ge2: bool = cs_id >= 2
        let need_cs_c: bool = c_ge2 && (cs_id <= 5)
        let img_ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
        if need_cs_c && (img_ch >= 3) {
            args_log.err_value(mem.literal("Warning: "))
            args_log.err_value(path)
            args_log.err_value(mem.literal(": converting pixel colors to sRGB to match output image format.\n"))
            let cl_ok: i32 = imgtool_image_convert_format(img, tmp_im, 2)
            if cl_ok == 0 {
                return 0
            }
            let src_cs: usize = imgtool_meta_to_colorspace(meta, tmp_cs)
            let dst_cs: usize = spectrum.colorspace_srgb()
            imgtool_convert_cs_mat(src_cs, dst_cs, cmat)
            let tw: i32 = mem.load_i32(tmp_im + layout.PBRT_IMAGE_WIDTH)
            let th: i32 = mem.load_i32(tmp_im + layout.PBRT_IMAGE_HEIGHT)
            if tw > 0 {
                var cy: i32 = 0
                while !(cy >= th) {
                    var cx: i32 = 0
                    loop {
                        let vr: f32 = ffi.lml_img_get_channel(tmp_im, cx, cy, 0, 1)
                        let vg: f32 = ffi.lml_img_get_channel(tmp_im, cx, cy, 1, 1)
                        let vb: f32 = ffi.lml_img_get_channel(tmp_im, cx, cy, 2, 1)
                        let vin: rec.Vec3f = linalg_shims.vec3_make(vr, vg, vb)
                        let vout: rec.Vec3f = linalg_shims.mat3_mul_vec3(cmat, vin)
                        ffi.lml_img_set_channel(tmp_im, cx, cy, 0, vout.x)
                        ffi.lml_img_set_channel(tmp_im, cx, cy, 1, vout.y)
                        ffi.lml_img_set_channel(tmp_im, cx, cy, 2, vout.z)
                        let cx1: i32 = cx + 1
                        if !(cx1 < tw) {
                            break
                        }
                        cx = cx1
                    }
                    let cy1: i32 = cy + 1
                    cy = cy1
                }
            }
            let r_cs: i32 = image_io.image_write(path, tmp_im)
            ffi.lml_img_free(tmp_im)
            return r_cs
        }
    }
    let r0: i32 = image_io.image_write(path, img)
    return r0
}

// Backwards-compatible wrapper for colorspace-only EXR writes.
pub fn imgtool_write_image_cs(path: usize, img: usize, cs_id: i32) -> i32 {
    let m: usize = mem.stack(layout.IMG_META_SIZE, 8)
    mem.fill(m, 0, layout.IMG_META_SIZE)
    mem.store_i32(m + layout.IMG_META_CS_ID, cs_id)
    let r: i32 = imgtool_write_image_exr_meta(path, img, m)
    return r
}

pub fn imgtool_image_clone(src: usize, dst: usize) -> i32 {
    let r: i32 = ffi.lml_img_clone(src, dst)
    return r
}

pub fn imgtool_image_convert_format(src: usize, dst: usize, new_fmt: i32) -> i32 {
    let r: i32 = ffi.lml_img_convert_format(src, new_fmt, (new_fmt == 0) as i32, dst)
    return r
}

pub fn imgtool_image_crop(src: usize, dst: usize, x0: i32, y0: i32, x1: i32, y1: i32) -> i32 {
    let r: i32 = ffi.lml_img_crop(src, x0, y0, x1, y1, dst)
    return r
}

pub fn imgtool_image_select_channels(src: usize, dst: usize, ch_idx: usize, n_sel: i32) -> i32 {
    let r: i32 = ffi.lml_img_select_channels(src, ch_idx, n_sel, dst)
    return r
}

pub fn imgtool_image_flip_y_inplace(img: usize) {
    ffi.lml_img_flip_y_inplace(img)
}

// Bilinear lookup with WrapMode2D(Repeat in X, Clamp in Y) for makeequiarea
pub fn imgtool_bilerp_repeat_clamp(img: usize, u: f32, v: f32, c: i32) -> f32 {
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let hm1: i32 = h - 1
    let x0: f32 = ffi.fmuladd_f32(u, w as f32, -0.5 as f32)
    let y0: f32 = ffi.fmuladd_f32(v, h as f32, -0.5 as f32)
    let xf: f32 = ffi.lml_floorf(x0)
    let yf: f32 = ffi.lml_floorf(y0)
    let xi: i32 = xf as i32
    let yi: i32 = yf as i32
    let xi1: i32 = xi + 1
    let yi1: i32 = yi + 1
    let dx: f32 = x0 - xf
    let dy: f32 = y0 - yf
    let rx0a: i32 = xi % w
    let rx0n: bool = rx0a < 0
    let rx0: i32 = if rx0n { rx0a + w } else { rx0a }
    let rx1a: i32 = xi1 % w
    let rx1n: bool = rx1a < 0
    let rx1: i32 = if rx1n { rx1a + w } else { rx1a }
    let y0a: i32 = if yi < 0 { 0 } else { yi }
    let ry0: i32 = if y0a > hm1 { hm1 } else { y0a }
    let y1a: i32 = if yi1 < 0 { 0 } else { yi1 }
    let ry1: i32 = if y1a > hm1 { hm1 } else { y1a }
    let v00: f32 = ffi.lml_img_get_channel(img, rx0, ry0, c, 1)
    let v10: f32 = ffi.lml_img_get_channel(img, rx1, ry0, c, 1)
    let v01: f32 = ffi.lml_img_get_channel(img, rx0, ry1, c, 1)
    let v11: f32 = ffi.lml_img_get_channel(img, rx1, ry1, c, 1)
    let b0: f32 = ffi.lml_lerpf(dx, v00, v10)
    let b1: f32 = ffi.lml_lerpf(dx, v01, v11)
    let res: f32 = ffi.lml_lerpf(dy, b0, b1)
    return res
}

pub fn imgtool_gaussian_filter(src: usize, dst: usize, rad: i32, sigma: f32) -> i32 {
    let r: i32 = ffi.lml_img_gaussian_filter(src, rad, sigma, dst)
    return r
}

pub fn imgtool_image_average(img: usize, out_ch_avg: usize) -> f32 {
    let r: f32 = ffi.lml_img_average(img, out_ch_avg)
    return r
}

// metric: 0=MAE, 1=MSE, 2=MRSE. Returns overall mean error; writes max channel error to *out_max.
pub fn imgtool_image_diff_metric(img: usize, ref: usize, metric: i32, out_err_img: usize, out_max: usize) -> f32 {
    let sums: usize = mem.stack(512, 8)
    let want_eimg: bool = out_err_img != 0
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let ch: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
    let bw0: bool = w <= 0
    let bh0: bool = h <= 0
    let bc0: bool = ch <= 0
    if (bw0 || bh0) || bc0 {
        if want_eimg {
            mem.fill(out_err_img, 0, 40 as usize)
        }
        if out_max == 0 {
            return 0.0 as f32
        }
        mem.store_f32(out_max, 0.0 as f32)
        return 0.0 as f32
    }
    mem.fill(sums, 0, 512 as usize)
    if !(ch > 64) {
        var visit_yloop: bool = false
        var y: i32 = 0
        if want_eimg {
            let eok: i32 = ffi.lml_img_init(out_err_img, w, h, ch, 2, 0)
            if eok != 0 {
                y = 0
                visit_yloop = true
            }
        } else {
            y = 0
            visit_yloop = true
        }
        if visit_yloop {
            while !(y >= h) {
                var x: i32 = 0
                while !(x >= w) {
                    var c: i32 = 0
                    loop {
                        let v: f32 = ffi.lml_img_get_channel(img, x, y, c, 1)
                        let vr: f32 = ffi.lml_img_get_channel(ref, x, y, c, 1)
                        let vrd: f64 = vr as f64
                        let diff: f64 = v as f64 - vrd
                        var err_value: f64 = 0.0
                        if metric == 0 {
                            let e_mae: f64 = ffi.fabs_f64(diff)
                            err_value = e_mae
                        } else {
                            let sq: f64 = diff * diff
                            if metric == 1 {
                                err_value = sq
                            } else {
                                let den0: f64 = vrd + 0.01
                                let e_mrse: f64 = sq / (den0 * den0)
                                err_value = e_mrse
                            }
                        }
                        let aerr: f64 = ffi.fabs_f64(err_value)
                        if !(aerr == mem.f64_from_bits(0x7ff0000000000000)) {
                            let sp: usize = sums + c as i64 as usize * 8
                            let cur: f64 = mem.load_f64(sp)
                            mem.store_f64(sp, cur + err_value)
                            if want_eimg {
                                ffi.lml_img_set_channel(out_err_img, x, y, c, err_value as f32)
                            }
                        }
                        let c1: i32 = c + 1
                        if !(c1 < ch) {
                            break
                        }
                        c = c1
                    }
                    let x1: i32 = x + 1
                    x = x1
                }
                let y1: i32 = y + 1
                y = y1
            }
            let whd: f64 = (w as i64 * h as i64) as f64
            var rc: i32 = 0
            var rtot: f32 = 0.0 as f32
            var rmax: f32 = 0.0 as f32
            var rtot1: f32 = 0.0
            var rmax1: f32 = 0.0
            loop {
                let rsum: f64 = mem.load_f64(sums + rc as i64 as usize * 8)
                let rf: f32 = (rsum / whd) as f32
                rtot1 = rtot + rf
                let rf_nan: bool = rf != rf || rf != rf
                let rm_nan: bool = rmax != rmax || rmax != rmax
                let take_rf0: bool = (rf > rmax) || rf_nan
                rmax1 = if take_rf0 && !rm_nan { rf } else { rmax }
                let rc1: i32 = rc + 1
                if !(rc1 < ch) {
                    break
                }
                rc = rc1
                rtot = rtot1
                rmax = rmax1
            }
            if out_max == 0 {
                return rtot1 / ch as f32
            }
            mem.store_f32(out_max, rmax1)
            return rtot1 / ch as f32
        }
    }
    if want_eimg {
        mem.fill(out_err_img, 0, 40 as usize)
    }
    if out_max == 0 {
        return mem.f32_from_bits(0x7fc00000)
    }
    mem.store_f32(out_max, mem.f32_from_bits(0x7fc00000))
    return mem.f32_from_bits(0x7fc00000)
}

pub fn imgtool_white_balance_rgb(sx: f32, sy: f32, cs: usize, out: usize) {
    let wb = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let tmp = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let target = codec.read_vec2f(cs + layout.RGB_COLOR_SPACE_WHITE)
    spectrum.white_balance_mat(rec.Vec2f { x: sx, y: sy }, target, wb)
    linalg_shims.mat3_mul(cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, wb, tmp)
    linalg_shims.mat3_mul(tmp, cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB, out)
}

pub fn imgtool_convert_cs_mat(src_cs: usize, dst_cs: usize, out_m: usize) {
    ffi.lml_color_rgb_conversion_matrix(src_cs, dst_cs, out_m)
}

// Resolve ImgMeta to an RGBColorSpace*, constructing a temporary RGBColorSpace in *tmp_cs
// when cs_id == 5 (custom EXR chromaticities) and falling back to sRGB on invalid/singular chroma.
pub fn imgtool_meta_to_colorspace(meta: usize, tmp_cs: usize) -> usize {
    if meta != 0 {
        let cs_id: i32 = mem.load_i32(meta + layout.IMG_META_CS_ID)
        if cs_id != 5 {
            let is2: bool = cs_id == 2
            let is3: bool = cs_id == 3
            let nm0: usize = if cs_id == 4 { mem.literal("aces2065-1") } else { mem.literal("srgb") }
            let nm1: usize = if is3 { mem.literal("rec2020") } else { nm0 }
            let nm: usize = if is2 { mem.literal("dci-p3") } else { nm1 }
            let std_cs: usize = spectrum.colorspace_get_named(nm)
            return std_cs
        }
        if tmp_cs != 0 {
            let built: i32 = ffi.lml_color_init(meta + layout.IMG_META_CUSTOM_CHROMA, tmp_cs)
            if built != 0 {
                mem.store_usize(tmp_cs + layout.RGB_COLOR_SPACE_ILLUMINANT, 0)
                mem.store_usize(tmp_cs + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE, 0)
                return tmp_cs
            }
        }
    }
    let def_cs: usize = spectrum.colorspace_srgb()
    return def_cs
}

fn match_dir_cb(dname: usize, is_dir: i32, vctx: usize) -> i32 {
    if is_dir != 0 {
        return 0
    }
    let pfx: usize = mem.load_usize(vctx + layout.MATCH_DIR_CTX_PREFIX)
    let m: i32 = ffi.lml_str_starts_with(dname, pfx)
    if m == 0 {
        return 0
    }
    var visit_make_path: bool = false
    let arr_p: usize = vctx + layout.MATCH_DIR_CTX_ENTRIES
    let cnt_p: usize = vctx + layout.MATCH_DIR_CTX_COUNT
    let cap_p: usize = vctx + layout.MATCH_DIR_CTX_CAPACITY
    let arr_c: usize = mem.load_usize(arr_p)
    let cnt_c: i32 = mem.load_i32(cnt_p)
    let cap_c: i32 = mem.load_i32(cap_p)
    var arr_a: usize = 0
    if cnt_c >= cap_c {
        if !(cap_c >= 1073741824) {
            let cap_g: i32 = cap_c << 1
            let arr_g: usize = ffi.lml_realloc(arr_c, cap_g as i64 << 3)
            if arr_g != 0 {
                mem.store_usize(arr_p, arr_g)
                mem.store_i32(cap_p, cap_g)
                arr_a = arr_g
                visit_make_path = true
            }
        }
    } else {
        arr_a = arr_c
        visit_make_path = true
    }
    if visit_make_path {
        var visit_store_f: bool = false
        let ud: i32 = mem.load_i32(vctx + layout.MATCH_DIR_CTX_USER_DATA)
        var fstr: usize = 0
        if ud != 0 {
            let dir_p: usize = mem.load_usize(vctx + layout.MATCH_DIR_CTX_DIRECTORY)
            let dir_l: i64 = mem.load_i64(vctx + layout.MATCH_DIR_CTX_LENGTH)
            let dn_l32: i32 = ffi.lml_str_len(dname)
            let dn_l: i64 = dn_l32 as u32 as i64
            let last_c: u8 = mem.load_u8(dir_p + (dir_l - 1) as usize)
            let ends_sl0: bool = last_c == 47
            let ends_sl: bool = ends_sl0 || (last_c == 92)
            let add_sl: i64 = if ends_sl { 0 } else { 1 }
            let j0: i64 = dir_l + add_sl
            let fstr_d: usize = ffi.lml_alloc_zero((j0 + dn_l) + 1)
            if fstr_d != 0 {
                mem.copy(fstr_d, dir_p, dir_l as usize)
                if !ends_sl {
                    mem.store_u8(fstr_d + dir_l as usize, 47)
                }
                mem.copy(fstr_d + j0 as usize, dname, dn_l as usize)
                fstr = fstr_d
                visit_store_f = true
            }
        } else {
            let fstr_n: usize = ffi.lml_strdup(dname)
            if fstr_n != 0 {
                fstr = fstr_n
                visit_store_f = true
            }
        }
        if visit_store_f {
            mem.store_usize(arr_a + cnt_c as i64 as usize * 8, fstr)
            mem.store_i32(cnt_p, cnt_c + 1)
            return 0
        }
    }
    mem.store_i32(vctx + layout.MATCH_DIR_CTX_OUT_OF_MEMORY, 1)
    return 1
}

// Finds all non-directory files matching prefix `base`. Writes heap ptr[] into *out_list, returns count.
pub fn imgtool_matching_filenames(base: usize, out_list: usize) -> i32 {
    let ctx: usize = mem.stack(layout.MATCH_DIR_CTX_SIZE, 8)
    let blen32: i32 = ffi.lml_str_len(base)
    let blen: i64 = blen32 as u32 as i64
    var si: i64 = blen
    var exit_find_slash: i32 = 0
    var si1: i64 = 0
    loop {
        if !(si > 0) {
            exit_find_slash = 0
            break
        }
        si1 = si - 1
        let sc: u8 = mem.load_u8(base + si1 as usize)
        let is_sl0: bool = sc == 47
        if is_sl0 || (sc == 92) {
            exit_find_slash = 1
            break
        }
        si = si1
    }
    var dir_p: usize = 0
    var use_dir: bool = false
    var dir_l: i64 = 0
    var pfx: usize = 0
    if exit_find_slash == 0 {
        dir_p = mem.literal(".")
        use_dir = false
        dir_l = 0
        pfx = base
    } else {
        let dlen: i64 = if si1 == 0 { 1 } else { si1 }
        let dir_heap: usize = ffi.lml_alloc_zero(dlen + 1)
        if dir_heap == 0 {
            mem.store_usize(out_list, 0)
            return 0
        }
        mem.copy(dir_heap, base, dlen as usize)
        let pfx_p: usize = base + (si1 + 1) as usize
        dir_p = dir_heap
        use_dir = true
        dir_l = dlen
        pfx = pfx_p
    }
    let arr0: usize = ffi.lml_alloc_zero(512)
    if arr0 == 0 {
        if use_dir {
            ffi.lml_free(dir_p)
        }
        mem.store_usize(out_list, 0)
        return 0
    }
    let c3: usize = ctx + layout.MATCH_DIR_CTX_OUT_OF_MEMORY
    let c5: usize = ctx + layout.MATCH_DIR_CTX_ENTRIES
    let c6: usize = ctx + layout.MATCH_DIR_CTX_COUNT
    mem.store_usize(ctx + layout.MATCH_DIR_CTX_DIRECTORY, dir_p)
    mem.store_i64(ctx + layout.MATCH_DIR_CTX_LENGTH, dir_l)
    mem.store_i32(ctx + layout.MATCH_DIR_CTX_USER_DATA, use_dir as i32)
    mem.store_i32(c3, 0)
    mem.store_usize(ctx + layout.MATCH_DIR_CTX_PREFIX, pfx)
    mem.store_usize(c5, arr0)
    mem.store_i32(c6, 0)
    mem.store_i32(ctx + layout.MATCH_DIR_CTX_CAPACITY, 64)
    let lrc: i32 = ffi.lml_fs_list_dir(dir_p, mem.function(match_dir_cb), ctx)
    if use_dir {
        ffi.lml_free(dir_p)
    }
    let arr: usize = mem.load_usize(c5)
    let cnt: i32 = mem.load_i32(c6)
    let oom_f: i32 = mem.load_i32(c3)
    let lrc_bad: bool = lrc < 0
    if lrc_bad || (oom_f != 0) {
        var oi: i32 = 0
        while !(oi >= cnt) {
            let os: usize = mem.load_usize(arr + oi as i64 as usize * 8)
            ffi.lml_free(os)
            let oi1: i32 = oi + 1
            oi = oi1
        }
        ffi.lml_free(arr)
        mem.store_usize(out_list, 0)
        return 0
    }
    if cnt > 1 {
        var si_o: i32 = 1
        while !(si_o >= cnt) {
            let key: usize = mem.load_usize(arr + si_o as i64 as usize * 8)
            let j0_s: i32 = si_o - 1
            var sj: i32 = j0_s
            while sj >= 0 {
                let sj64: i64 = sj as i64
                let jv: usize = mem.load_usize(arr + sj64 as usize * 8)
                let c_res: i32 = ffi.lml_str_cmp(jv, key)
                if !(c_res > 0) {
                    break
                }
                mem.store_usize(arr + (sj64 + 1) as usize * 8, jv)
                let sj1: i32 = sj - 1
                sj = sj1
            }
            mem.store_usize(arr + (sj + 1) as i64 as usize * 8, key)
            let si_o1: i32 = si_o + 1
            si_o = si_o1
        }
    }
    if !(cnt <= 0) {
        mem.store_usize(out_list, arr)
        return cnt
    }
    ffi.lml_free(arr)
    mem.store_usize(out_list, 0)
    return 0
}

pub fn imgtool_fmt_f64_general(buf: usize, v_in: f64, sig_in: i32) {
    ffi.lml_fmt_f64_general(buf, v_in, sig_in)
}

pub fn imgtool_fmt_f64_general_pad(buf: usize, v: f64, sig: i32, width: i32) {
    let tmp: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(tmp)
    ffi.lml_fmt_f64_general(tmp, v, sig)
    let len_value: i32 = mem.load_i32(tmp + layout.LML_BYTE_BUF_LENGTH)
    let data_value: usize = mem.load_usize(tmp + layout.LML_BYTE_BUF_DATA)
    let pad: i32 = width - len_value
    if pad > 0 {
        var i: i32 = 0
        loop {
            ffi.lml_buf_push_u8(buf, 32)
            let i1: i32 = i + 1
            if !(i1 < pad) {
                break
            }
            i = i1
        }
    }
    ffi.lml_buf_push_bytes(buf, data_value, len_value)
    ffi.lml_buf_free(tmp)
}

fn imgtool_match_flag(arg: usize, name: usize, out_val: usize) -> i32 {
    let r: i32 = ffi.lml_cli_match_flag(arg, name, out_val)
    return r
}

pub fn imgtool_arg_str(argc: i32, argv: usize, idx_p: usize, name: usize, out_str: usize) -> i32 {
    let r: i32 = ffi.lml_cli_arg_str(argc, argv, idx_p, name, out_str)
    return r
}

pub fn imgtool_arg_i32(argc: i32, argv: usize, idx_p: usize, name: usize, out_v: usize) -> i32 {
    let r: i32 = ffi.lml_cli_arg_i32(argc, argv, idx_p, name, out_v)
    return r
}

pub fn imgtool_arg_f32(argc: i32, argv: usize, idx_p: usize, name: usize, out_v: usize) -> i32 {
    let r: i32 = ffi.lml_cli_arg_f32(argc, argv, idx_p, name, out_v)
    return r
}

pub fn imgtool_arg_bool(argc: i32, argv: usize, idx_p: usize, name: usize, out_b: usize) -> i32 {
    let r: i32 = ffi.lml_cli_arg_bool(argc, argv, idx_p, name, out_b)
    return r
}

pub fn imgtool_parse_csv_i32s(s: usize, out_arr: usize, n: i32) -> i32 {
    let r: i32 = ffi.lml_cli_parse_csv_i32s(s, out_arr, n)
    return r
}

pub fn imgtool_parse_csv_f32s(s: usize, out_arr: usize, n: i32) -> i32 {
    let r: i32 = ffi.lml_cli_parse_csv_f32s(s, out_arr, n)
    return r
}
