use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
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

pub fn rgb_to_vec3(t: rec.F32F32F32Result) -> rec.Vec3f {
    let v0: rec.Vec3f = rec.Vec3f { x: t.a, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, t.b)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, t.c)
    return v2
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

pub fn image_get_channel(img: usize, x: i32, y: i32, c: i32, wrap: i32) -> f32 {
    let r: f32 = ffi.lml_img_get_channel(img, x, y, c, wrap)
    return r
}

pub fn image_bilerp_rgb(img: usize, u: f32, v: f32, wrap: i32) -> rec.Vec3f {
    let t: rec.F32F32F32Result = ffi.lml_img_bilerp_rgb_f32(img, u, v, wrap)
    let r: rec.Vec3f = rgb_to_vec3(t)
    return r
}

// Returns 0 for unspecified/custom chromaticities.
pub fn exr_detect_colorspace(raw: usize) -> i32 {
    let flags: i32 = mem.load_i32(raw)
    if !((flags & 4) != 0) {
        return 0
    }
    let id: i32 = ffi.lml_color_identify(raw + layout.LML_EXR_METADATA_CHROMATICITIES)
    return id
}

pub fn image_read_ex(path: usize, out_img: usize, force_linear: i32) -> i32 {
    let raw: usize = mem.stack(layout.LML_EXR_METADATA_SIZE, 4)
    let r: i32 = image_read_meta(path, out_img, raw, force_linear, 0)
    return r
}

pub fn image_read(path: usize, out_img: usize) -> i32 {
    let r: i32 = image_read_ex(path, out_img, 0)
    return r
}

// The caller initializes the optional ImgMeta before decoding. The EXR
// package leaves absent or mistyped attributes untouched.
pub fn read_exr_transforms(buf: usize, size: i64, meta: usize) {
    if meta != 0 {
        let flags = ffi.lml_exr_read_transforms(buf, size, meta + layout.IMG_META_WORLD_TO_CAMERA, meta + layout.IMG_META_WORLD_TO_NDC)
        if flags > 0 {
            mem.store_i32(meta + layout.IMG_META_TRANSFORMS, flags)
        }
    }
}

// A zero mask indicates a non-EXR image. Encode PNG/QOI's implicit sRGB
// in the optional format tag for imgtool without reopening the file.
pub fn image_read_meta(path: usize, out_img: usize, raw: usize, force_linear: i32, meta: usize) -> i32 {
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
            read_exr_transforms(buf, len_value, meta)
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

// v4 repeats the integer texels, not the UVs. Reducing UVs before
// scaling changes the fractional weights on non-power-of-two images.
fn normal_channel(img: usize, x: i32, y: i32, c: i32, w00: f32, w10: f32, w01: f32, w11: f32) -> f32 {
    let x1: i32 = x + 1
    let y1: i32 = y + 1
    let a: f32 = image_get_channel(img, x, y, c, 2)
    let b: f32 = image_get_channel(img, x1, y, c, 2)
    let c0: f32 = image_get_channel(img, x, y1, c, 2)
    let d: f32 = image_get_channel(img, x1, y1, c, 2)
    let wa: f32 = w00 * a
    let wb: f32 = w10 * b
    let wc: f32 = w01 * c0
    let wd: f32 = w11 * d
    return ((wa + wb) + wc) + wd
}

pub fn normalmap_rgb(mm: usize, u: f32, v: f32) -> rec.Vec3f {
    if mm == 0 {
        return rec.Vec3f { x: 0.5 as f32, y: 0.5 as f32, z: 1.0 as f32 }
    }
    let img: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    if img == 0 {
        return rec.Vec3f { x: 0.5 as f32, y: 0.5 as f32, z: 1.0 as f32 }
    }
    let w: i32 = mem.load_i32(img)
    let h: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
    let su: f32 = u * w as f32
    let sv: f32 = v * h as f32
    let x: f32 = su - 0.5 as f32
    let y: f32 = sv - 0.5 as f32
    let ax: f32 = ffi.fabs_f32(x)
    let ay: f32 = ffi.fabs_f32(y)
    let xok: bool = ax < 2.1474836e9 as f32
    if !(xok && (ay < 2.1474836e9 as f32)) {
        return rec.Vec3f { x: 0.5 as f32, y: 0.5 as f32, z: 1.0 as f32 }
    }
    let xi: f32 = ffi.floor_f32(x)
    let yi: f32 = ffi.floor_f32(y)
    let ix: i32 = xi as i32
    let iy: i32 = yi as i32
    let dx: f32 = x - xi
    let dy: f32 = y - yi
    let sx: f32 = 1.0 as f32 - dx
    let sy: f32 = 1.0 as f32 - dy
    let w00: f32 = sx * sy
    let w10: f32 = dx * sy
    let w01: f32 = sx * dy
    let w11: f32 = dx * dy
    let r: f32 = normal_channel(img, ix, iy, 0, w00, w10, w01, w11)
    let g: f32 = normal_channel(img, ix, iy, 1, w00, w10, w01, w11)
    let b: f32 = normal_channel(img, ix, iy, 2, w00, w10, w01, w11)
    let c1: rec.Vec3f = rec.Vec3f { x: r, y: 0.0, z: 0.0 }
    let c2: rec.Vec3f = vec.with_vec3f_1(c1, g)
    let rgb: rec.Vec3f = vec.with_vec3f_2(c2, b)
    return rgb
}

pub fn mipmap_init(mm: usize, src: usize, wrap: i32, filter_mode: i32, max_aniso: f32) -> i32 {
    ensure_io_hooks()
    let r: i32 = ffi.lml_mipmap_init_f32(mm, src, wrap, filter_mode, max_aniso)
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

pub fn mipmap_isotropic_lod(nl: i32, sx: f32, tx: f32, sy: f32, ty: f32) -> f32 {
    let sx_abs: f32 = ffi.fabs_f32(sx)
    let tx_abs: f32 = ffi.fabs_f32(tx)
    let sy_abs: f32 = ffi.fabs_f32(sy)
    let ty_abs: f32 = ffi.fabs_f32(ty)
    let x: f32 = ffi.maxnum_f32(sx_abs, tx_abs)
    let y: f32 = ffi.maxnum_f32(sy_abs, ty_abs)
    let size: f32 = ffi.maxnum_f32(x, y)
    let width: f32 = ffi.maxnum_f32(size * 2.0 as f32, 1e-8 as f32)
    let ln: f32 = ffi.lml_logf(width)
    return (nl - 1) as f32 + (ln * 1.442695 as f32)
}

// Compute isotropic trilinear LOD when 0 < lod < 1 so base-level transitions
// blend levels 0 and 1 instead of snapping to level 0 (matches pbrt-v4).
pub fn mipmap_trilin_base_lod(mm: usize, s: f32, t: f32, sx: f32, tx: f32, sy: f32, ty: f32) -> f32 {
    let null: bool = mm == 0
    if null || (s != s || t != t) {
        return -1.0 as f32
    }
    let mode: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_FILTER_MODE)
    let is_tri: bool = mode == 2
    let nl: i32 = mem.load_i32(mm)
    let has2: bool = nl >= 2
    let lvls: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let lvls_ok: bool = lvls != 0
    if !((is_tri && has2) && lvls_ok) {
        return -1.0 as f32
    }
    let lod: f32 = mipmap_isotropic_lod(nl, sx, tx, sy, ty)
    let gt0: bool = lod > 0.0 as f32
    let res: f32 = if gt0 && (lod < 1.0 as f32) { lod } else { -1.0 as f32 }
    return res
}

pub fn mipmap_bilerp_scalar(img: usize, u: f32, v: f32, wrap: i32) -> f32 {
    let n: i32 = mem.load_i32(img + layout.LML_IMAGE_CHANNELS)
    match n {
        1 => {
            let v0: f32 = ffi.lml_img_bilerp_channel_f32(img, u, v, 0, wrap)
            return v0
        }
        2 => {
            let p2: rec.F32F32F32Result = ffi.lml_img_bilerp_rgb_f32(img, u, v, wrap)
            return (p2.a + p2.b) * 0.5 as f32
        }
        4 => {
            let v3: f32 = ffi.lml_img_bilerp_channel_f32(img, u, v, 3, wrap)
            return v3
        }
        _ => {
            let p3: rec.F32F32F32Result = ffi.lml_img_bilerp_rgb_f32(img, u, v, wrap)
            return ((p3.a + p3.b) + p3.c) / 3.0 as f32
        }
    }
}

pub fn scalar_byte(pixels: usize, stride: i64, w: i32, h: i32, wrap: i32, table: usize, x: i32, y: i32) -> f32 {
    let xp: usize = mem.stack(4, 4)
    let yp: usize = mem.stack(4, 4)
    let remap: i32 = ffi.lml_img_remap_coords(x, y, w, h, wrap, xp, yp)
    if remap == 0 {
        return 0.0 as f32
    }
    let ix: i32 = mem.load_i32(xp)
    let iy: i32 = mem.load_i32(yp)
    let pixel: i64 = (iy as u32 as i64 * w as u32 as i64) + ix as u32 as i64
    let b: u8 = mem.load_u8(pixels + (pixel * stride) as usize)
    if table == 0 {
        return b as f32 / 255.0 as f32
    }
    let v: f32 = mem.load_f32(table + b as i32 as usize * 4)
    return v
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

pub fn exr_decode_interleaved_f32_alloc(buf: usize, len_value: i64, out_w: usize, out_h: usize, out_nch: usize, out_fmt: usize, out_pixels_f32: usize) -> i32 {
    ensure_io_hooks()
    let r: i32 = ffi.lml_exr_decode_interleaved_f32_alloc(buf, len_value, out_w, out_h, out_nch, out_fmt, out_pixels_f32)
    return r
}
