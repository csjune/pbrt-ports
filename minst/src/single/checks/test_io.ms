use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.test_texture
use formats.display
use formats.image
use formats.image_io
use numeric.lanes as vec
use render.procedural
use std.native as mem
use tables.fixtures

fn io_begin(n: usize) {
    mem.store_usize(fixtures.io_name(), n)
    mem.store_i32(fixtures.io_ok(), 1)
}

fn io_check(cond: bool) {
    if cond {
        return
    }
    mem.store_i32(fixtures.io_ok(), 0)
}

fn io_end() {
    let nm: usize = mem.load_usize(fixtures.io_name())
    let ok_value: i32 = mem.load_i32(fixtures.io_ok())
    ffi.lml_test_record(nm, ok_value)
}

fn near_f(a: f32, b: f32, tol: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(a - b)
    return ad <= tol
}

// Compute average of channel c over full image
fn img_avg_ch(img: usize, c: i32) -> f32 {
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    var y: i32 = 0
    var sum: f64 = 0.0
    while !(y >= h) {
        var x: i32 = 0
        var sum_x: f64 = sum
        var sx_n: f64 = 0.0
        loop {
            let v: f32 = ffi.lml_img_get_channel(img, x, y, c, 1)
            sx_n = sum_x + v as f64
            let x1: i32 = x + 1
            if !(x1 < w) {
                break
            }
            x = x1
            sum_x = sx_n
        }
        let y1: i32 = y + 1
        y = y1
        sum = sx_n
    }
    return (sum / (w * h) as f64) as f32
}

// 1. CRC32, Adler32, zlib Compress / Decompress
fn t_zlib() {
    let clen: usize = mem.stack(8, 8)
    let dlen: usize = mem.stack(8, 8)
    io_begin(mem.literal("io/crc32_adler32_zlib"))
    let c: i32 = ffi.lml_crc32(mem.literal("123456789"), 9, 0)
    io_check(c == -873187034)
    let a: i32 = ffi.lml_adler32(mem.literal("Wikipedia"), 9)
    io_check(a == 300286872)
    let src: usize = ffi.lml_alloc_zero(8192)
    let cmp: usize = ffi.lml_alloc_zero(10000)
    let dec: usize = ffi.lml_alloc_zero(8192)
    var fi: i64 = 0
    loop {
        mem.store_u8(src + fi as usize, ((fi % 37) * 7) as u8)
        let fi1: i64 = fi + 1
        if !(fi1 < 8192) {
            break
        }
        fi = fi1
    }
    let cok: i32 = ffi.lml_zlib_compress(src, 8192, cmp, 10000, clen)
    let cl: i64 = mem.load_i64(clen)
    let cok_b: bool = cok != 0
    let shrank: bool = cl < 2000
    io_check(cok_b)
    io_check(shrank)
    let dok: i32 = ffi.lml_zlib_decompress(cmp, cl, dec, 8192, dlen)
    let dl: i64 = mem.load_i64(dlen)
    let dok_b: bool = dok != 0
    let dl_ok: bool = dl == 8192
    io_check(dok_b)
    io_check(dl_ok)
    var vi: i64 = 0
    loop {
        let ba: u8 = mem.load_u8(src + vi as usize)
        let bb: u8 = mem.load_u8(dec + vi as usize)
        io_check(ba == bb)
        let vi1: i64 = vi + 1
        if !(vi1 < 8192) {
            break
        }
        vi = vi1
    }
    ffi.lml_free(src)
    ffi.lml_free(cmp)
    ffi.lml_free(dec)
    io_end()
}

// 2. Real PNG (tex8.png) Decode & Encode/Decode Roundtrip
fn t_png() {
    let im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im2: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    io_begin(mem.literal("io/png_real_and_roundtrip"))
    let rok: i32 = image_io.image_read(mem.literal("tests/data/tex8.png"), im)
    let r_b: bool = rok != 0
    io_check(r_b)
    if r_b {
        let w: i32 = mem.load_i32(im + layout.PBRT_IMAGE_WIDTH)
        let h: i32 = mem.load_i32(im + layout.PBRT_IMAGE_HEIGHT)
        let ch: i32 = mem.load_i32(im + layout.PBRT_IMAGE_CHANNELS)
        let w_ok: bool = w == 256
        let h_ok: bool = h == 256
        let c_ok: bool = ch == 3
        io_check(w_ok)
        io_check(h_ok)
        io_check(c_ok)
        let ar: f32 = img_avg_ch(im, 0)
        let ag: f32 = img_avg_ch(im, 1)
        let ab: f32 = img_avg_ch(im, 2)
        let okr: bool = near_f(ar, 0.49964088 as f32, 0.002 as f32)
        let okg: bool = near_f(ag, 0.500743 as f32, 0.002 as f32)
        let okb: bool = near_f(ab, 0.524627 as f32, 0.002 as f32)
        io_check(okr)
        io_check(okg)
        io_check(okb)
        let wok: i32 = image_io.image_write(mem.literal("build/test_out.png"), im)
        io_check(wok != 0)
        let r2ok: i32 = image_io.image_read(mem.literal("build/test_out.png"), im2)
        let r2_b: bool = r2ok != 0
        io_check(r2_b)
        if r2_b {
            let ar2: f32 = img_avg_ch(im2, 0)
            let ab2: f32 = img_avg_ch(im2, 2)
            let rt_r: bool = near_f(ar, ar2, 0.0001 as f32)
            let rt_b: bool = near_f(ab, ab2, 0.0001 as f32)
            io_check(rt_r)
            io_check(rt_b)
            ffi.lml_img_free(im2)
        }
        ffi.lml_img_free(im)
    }
    io_end()
}

// 3. Real EXR (tex32.exr & env.exr) Decode & ZIP Float Encode Roundtrip
fn t_exr() {
    let im1: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im2: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im3: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    io_begin(mem.literal("io/exr_real_and_roundtrip"))
    let ok1: i32 = image_io.image_read(mem.literal("tests/data/tex32.exr"), im1)
    let b1: bool = ok1 != 0
    io_check(b1)
    if b1 {
        let ar1: f32 = img_avg_ch(im1, 0)
        let ag1: f32 = img_avg_ch(im1, 1)
        let ab1: f32 = img_avg_ch(im1, 2)
        let k1r: bool = near_f(ar1, 0.52206993 as f32, 0.001 as f32)
        let k1g: bool = near_f(ag1, 0.56842786 as f32, 0.001 as f32)
        let k1b: bool = near_f(ab1, 0.32498905 as f32, 0.001 as f32)
        io_check(k1r)
        io_check(k1g)
        io_check(k1b)
        ffi.lml_img_free(im1)
        let ok2: i32 = image_io.image_read(mem.literal("tests/data/env.exr"), im2)
        let b2: bool = ok2 != 0
        io_check(b2)
        if b2 {
            let ar2: f32 = img_avg_ch(im2, 0)
            let ag2: f32 = img_avg_ch(im2, 1)
            let ab2: f32 = img_avg_ch(im2, 2)
            let k2r: bool = near_f(ar2, 0.7135797 as f32, 0.001 as f32)
            let k2g: bool = near_f(ag2, 0.7217699 as f32, 0.001 as f32)
            let k2b: bool = near_f(ab2, 0.78905415 as f32, 0.001 as f32)
            io_check(k2r)
            io_check(k2g)
            io_check(k2b)
            let wok: i32 = image_io.image_write(mem.literal("build/test_out.exr"), im2)
            io_check(wok != 0)
            let ok3: i32 = image_io.image_read(mem.literal("build/test_out.exr"), im3)
            let b3: bool = ok3 != 0
            io_check(b3)
            if b3 {
                let v_orig: f32 = ffi.lml_img_get_channel(im2, 73, 41, 1, 1)
                let v_rt: f32 = ffi.lml_img_get_channel(im3, 73, 41, 1, 1)
                io_check(v_orig == v_rt)
                ffi.lml_img_free(im3)
            }
            ffi.lml_img_free(im2)
        }
    }
    io_end()
}

// 4. PFM, QOI, Radiance HDR Roundtrips
fn t_pfm_qoi_hdr() {
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    io_begin(mem.literal("io/pfm_qoi_hdr_roundtrip"))
    ffi.lml_img_init(src, 16, 12, 3, 2, 0)
    ffi.lml_img_set_channel(src, 5, 7, 0, 0.75 as f32)
    ffi.lml_img_set_channel(src, 5, 7, 1, 0.5 as f32)
    ffi.lml_img_set_channel(src, 5, 7, 2, 0.25 as f32)
    image_io.image_write(mem.literal("build/test_out.pfm"), src)
    let rp: i32 = image_io.image_read(mem.literal("build/test_out.pfm"), im)
    let p_ok: bool = rp != 0
    io_check(p_ok)
    if p_ok {
        let pr: f32 = ffi.lml_img_get_channel(im, 5, 7, 0, 1)
        let pb: f32 = ffi.lml_img_get_channel(im, 5, 7, 2, 1)
        let pok1: bool = near_f(pr, 0.75 as f32, 0.0 as f32)
        let pok2: bool = near_f(pb, 0.25 as f32, 0.0 as f32)
        io_check(pok1)
        io_check(pok2)
        ffi.lml_img_free(im)
    }
    image_io.image_write(mem.literal("build/test_out.qoi"), src)
    let rq: i32 = image_io.image_read(mem.literal("build/test_out.qoi"), im)
    let q_ok: bool = rq != 0
    io_check(q_ok)
    if q_ok {
        let qr: f32 = ffi.lml_img_get_channel(im, 5, 7, 0, 1)
        let qok1: bool = near_f(qr, 0.75 as f32, 0.01 as f32)
        io_check(qok1)
        ffi.lml_img_free(im)
    }
    image_io.image_write(mem.literal("build/test_out.hdr"), src)
    let rh: i32 = image_io.image_read(mem.literal("build/test_out.hdr"), im)
    let h_ok: bool = rh != 0
    io_check(h_ok)
    if h_ok {
        let hr: f32 = ffi.lml_img_get_channel(im, 5, 7, 0, 1)
        let hok1: bool = near_f(hr, 0.75 as f32, 0.01 as f32)
        io_check(hok1)
        ffi.lml_img_free(im)
    }
    ffi.lml_img_free(src)
    io_end()
}

// All sRGB and linear alpha codes must round-trip just like the original
// FP32-to-U8 converter. A mipmap must never borrow caller-owned pixels.
fn t_u8_base() {
    let m: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let lin: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ref: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let bytes: usize = mem.stack(1024, 4)
    io_begin(mem.literal("io/mipmap_u8_base"))
    codec.write_pbrt_image(src, rec.PbrtImage { width: 256, height: 1, channels: 4, format: 0, encoding: 1, color_space: 1, pixels: 0, bytes: 1024 })
    mem.store_usize(src + layout.PBRT_IMAGE_PIXELS, bytes)
    var x: i32 = 0
    loop {
        let four: i32 = x * 16843009
        mem.store_i32(bytes + x as usize * 4, four)
        let nx: i32 = x + 1
        if !(nx as u32 < 256 as u32) {
            break
        }
        x = nx
    }
    let r: i32 = ffi.lml_img_convert_format(src, 2, 0, lin)
    let ok_value: bool = r != 0
    io_check(ok_value)
    if ok_value {
        let q: i32 = ffi.lml_img_convert_format(lin, 0, 1, ref)
        ffi.lml_img_free(lin)
        let good: bool = q != 0
        io_check(good)
        if good {
            let b: i32 = image_io.mipmap_init(m, src, 1, 2, 8.0 as f32)
            let built: bool = b != 0
            io_check(built)
            if built {
                let l: usize = mem.load_usize(m + layout.PBRT_MIP_MAP_LEVELS)
                let a: usize = mem.load_usize(l + layout.PBRT_IMAGE_PIXELS)
                let e: usize = mem.load_usize(ref + layout.PBRT_IMAGE_PIXELS)
                let owned: bool = a != bytes
                io_check(owned)
                if owned {
                    var i: i32 = 0
                    loop {
                        let actual: i32 = mem.load_i32(a + i as usize * 4)
                        let expect: i32 = mem.load_i32(e + i as usize * 4)
                        io_check(actual == expect)
                        let next: i32 = i + 1
                        if !(next as u32 < 256 as u32) {
                            break
                        }
                        i = next
                    }
                    image.mipmap_free(m)
                }
            }
            ffi.lml_img_free(ref)
        }
    }
    io_end()
}

fn t_normal_grid() {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    io_begin(mem.literal("io/normal_native_grid"))
    let init: i32 = ffi.lml_img_init(img, 3, 1, 3, 1, 0)
    let ok_value: bool = init != 0
    io_check(ok_value)
    if ok_value {
        ffi.lml_img_set_channel(img, 0, 0, 0, 1.0 as f32)
        ffi.lml_img_set_channel(img, 1, 0, 1, 1.0 as f32)
        ffi.lml_img_set_channel(img, 2, 0, 2, 1.0 as f32)
        let own: i32 = image.normalmap_take(mm, img)
        let taken: bool = own != 0
        io_check(taken)
        ffi.lml_img_free(img)
        if taken {
            let center: rec.Vec3f = image_io.normalmap_rgb(mm, 0.5 as f32, 0.5 as f32)
            io_check(center.y == 1.0 as f32)
            let edge: rec.Vec3f = image_io.normalmap_rgb(mm, -1.0 as f32, 0.5 as f32)
            let red: bool = edge.x == 0.5 as f32
            let blue: bool = edge.z == 0.5 as f32
            io_check(red)
            io_check(blue)
            image.mipmap_free(mm)
        }
    }
    io_end()
}

// The first red and alpha texels are both one. At y=1, their linear
// value is .392065; only red is sRGB-encoded. Half rounds once on store.
fn check_resize_format(src: usize, fmt: i32) {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let built: i32 = image_io.mipmap_init(mm, src, 2, 1, 8.0 as f32)
    let ok_value: bool = built != 0
    io_check(ok_value)
    if !ok_value {
        return
    }
    let base: usize = mem.load_usize(mm + layout.PBRT_MIP_MAP_LEVELS)
    let img: rec.PbrtImage = codec.read_pbrt_image(base)
    io_check(img.format == fmt)
    let r: f32 = ffi.lml_img_get_channel(base, 0, 1, 0, 2)
    let red: bool = near_f(r, 0.39206505 as f32, 0.00390625 as f32)
    io_check(red)
    if fmt == 0 {
        let a: f32 = ffi.lml_img_get_channel(base, 0, 1, 3, 2)
        let linear: bool = near_f(a * 255.0 as f32, 100.0 as f32, 0.0001 as f32)
        io_check(linear)
    }
    image.mipmap_free(mm)
}

// Image::FloatResizeUp on a corner impulse, radius = tau = 2. At (2,2)
// two negative lobes multiply: clipping after the horizontal pass loses it.
fn check_lanczos(wrap: i32, center: f32, tail: f32) {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let built: i32 = image_io.mipmap_init(mm, fixtures.impulse_image(), wrap, 1, 8.0 as f32)
    let ok_value: bool = built != 0
    io_check(ok_value)
    if !ok_value {
        return
    }
    let a: f32 = image.mipmap_lookup_scalar(mm, 0.375 as f32, 0.375 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32)
    let b: f32 = image.mipmap_lookup_scalar(mm, 0.625 as f32, 0.625 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32)
    let c: f32 = image.mipmap_lookup_scalar(mm, 0.375 as f32, 0.625 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32)
    let ca: bool = near_f(a, center, 2e-6 as f32)
    let cb: bool = near_f(b, tail, 2e-6 as f32)
    let cc: bool = c == 0.0 as f32
    io_check(ca)
    io_check(cb)
    io_check(cc)
    image.mipmap_free(mm)
}

fn t_bump_rgb_lod() {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 16)
    let tex: usize = mem.stack(layout.PBRT_TEXTURE_SIZE, 16)
    io_begin(mem.literal("io/bump_rgb_lod"))
    let built: i32 = image_io.mipmap_init(mm, fixtures.bump_image(), 2, 1, 8.0 as f32)
    let ok_value: bool = built != 0
    io_check(ok_value)
    if ok_value {
        codec.write_pbrt_texture(tex, rec.PbrtTexture { kind: 1, flags: 0, value: rec.zero_vec3f(), u_scale: 1.0 as f32, v_scale: 1.0 as f32, u_offset: 0.0 as f32, v_offset: 0.0 as f32, mip_map: 0, extra: 0, rgb_space: 0 })
        mem.store_usize(tex + layout.PBRT_TEXTURE_MIP_MAP, mm)
        let diff: rec.TextureDiffs = rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: rec.F32x4 { x: 0.3125 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.125 as f32 }, dpdx: rec.zero_vec3f(), dpdy: rec.zero_vec3f() }
        let height: f32 = procedural.proc_tex_eval_float_diff(tex, 0, rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.375 as f32, y: 0.625 as f32 }, diff, -1)
        io_check(height == 0.375 as f32)
        image.mipmap_free(mm)
    }
    io_end()
}

fn t_height_interpolation() {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 16)
    let tex: usize = mem.stack(layout.PBRT_TEXTURE_SIZE, 16)
    io_begin(mem.literal("io/height_interpolation"))
    let built: i32 = image_io.mipmap_init(mm, fixtures.height_image(), 2, 3, 8.0 as f32)
    let ok_value: bool = built != 0
    io_check(ok_value)
    if ok_value {
        codec.write_pbrt_texture(tex, rec.PbrtTexture { kind: 1, flags: 0, value: rec.zero_vec3f(), u_scale: 1.0 as f32, v_scale: 1.0 as f32, u_offset: 0.0 as f32, v_offset: 0.0 as f32, mip_map: 0, extra: 0, rgb_space: 0 })
        mem.store_usize(tex + layout.PBRT_TEXTURE_MIP_MAP, mm)
        let height: f32 = procedural.proc_tex_eval_float_diff(tex, 0, rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.5 as f32, y: 0.546875 as f32 }, rec.zero_texture_diffs(), -1)
        let error: f32 = ffi.fabs_f32(height - 0.23054618 as f32)
        io_check(error <= 0.0 as f32)
        mem.store_i32(mm + layout.PBRT_MIP_MAP_FILTER_MODE, 1)
        let rough: f32 = image.mipmap_lookup_scalar(mm, 0.5 as f32, 0.453125 as f32, 0.03125 as f32, 0.0 as f32, 0.0 as f32, 0.03125 as f32)
        io_check(rough == height)
        image.mipmap_free(mm)
    }
    io_end()
}

fn t_mip_lanczos() {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    io_begin(mem.literal("io/mipmap_lanczos"))
    check_resize_format(fixtures.npot_half_image(), 1)
    check_resize_format(fixtures.npot_rgba_image(), 0)
    check_lanczos(0, 0.153715 as f32, 0.006561838 as f32)
    check_lanczos(1, 0.12482948 as f32, 0.006561838 as f32)
    check_lanczos(2, 0.153715 as f32, 0.014341992 as f32)
    let built: i32 = image_io.mipmap_init(mm, fixtures.impulse8_image(), 2, 1, 8.0 as f32)
    let ok_value: bool = built != 0
    io_check(ok_value)
    if ok_value {
        let v: f32 = image.mipmap_lookup_scalar(mm, 0.875 as f32, 0.5 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32)
        let c: bool = near_f(v * 255.0 as f32, 25.0 as f32, 0.0001 as f32)
        io_check(c)
        image.mipmap_free(mm)
    }
    io_end()
}

fn check_resize_lanes(nc: i32) {
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let channel: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let values: usize = mem.stack(12, 4)
    let packed: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let single: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let a: rec.PbrtImage = vec.with_pbrt_image_2(rec.PbrtImage { width: 3, height: 1, channels: 0, format: 2, encoding: 0, color_space: 1, pixels: fixtures.lanes(), bytes: 48 }, nc)
    codec.write_pbrt_image(src, a)
    let b: rec.PbrtImage = vec.with_pbrt_image_6(rec.PbrtImage { width: 3, height: 1, channels: 1, format: 2, encoding: 0, color_space: 1, pixels: 0, bytes: 12 }, values)
    codec.write_pbrt_image(channel, b)
    let r: i32 = image_io.mipmap_init(packed, src, 2, 1, 8.0 as f32)
    let ok_value: bool = r != 0
    io_check(ok_value)
    if !ok_value {
        return
    }
    var c: i32 = 0
    loop {
        var i: i32 = 0
        loop {
            let v: f32 = ffi.lml_img_get_channel(src, i, 0, c, 2)
            mem.store_f32(values + i as usize * 4, v)
            let in_value: i32 = i + 1
            if !(in_value as u32 < 3 as u32) {
                break
            }
            i = in_value
        }
        let res: i32 = image_io.mipmap_init(single, channel, 2, 1, 8.0 as f32)
        let valid: bool = res != 0
        io_check(valid)
        if !valid {
            break
        }
        let rgb: usize = mem.load_usize(packed + layout.PBRT_MIP_MAP_LEVELS)
        let gray: usize = mem.load_usize(single + layout.PBRT_MIP_MAP_LEVELS)
        var x: i32 = 0
        loop {
            let ref: f32 = ffi.lml_img_get_channel(gray, x, 0, 0, 2)
            let got: f32 = ffi.lml_img_get_channel(rgb, x, 0, c, 2)
            let rb: i32 = mem.f32_bits(ref) as i32
            io_check(rb == mem.f32_bits(got) as i32)
            let xn: i32 = x + 1
            if !(xn as u32 < 4 as u32) {
                break
            }
            x = xn
        }
        image.mipmap_free(single)
        let next: i32 = c + 1
        if !(next as u32 < nc as u32) {
            break
        }
        c = next
    }
    image.mipmap_free(packed)
}

fn t_mip_footprint() {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    io_begin(mem.literal("io/mipmap_footprint"))
    let ok_value: i32 = image_io.mipmap_init(mm, fixtures.rect_image(), 1, 1, 8.0 as f32)
    let built: bool = ok_value != 0
    io_check(built)
    if built {
        let rgb: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.5 as f32, 0.125 as f32, 0.25 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32)
        io_check(rgb.x == 0.5 as f32)
        let v: f32 = image.mipmap_lookup_scalar(mm, 0.5 as f32, 0.125 as f32, 0.0 as f32, 0.0 as f32, -0.25 as f32, 0.0 as f32)
        io_check(v == 0.5 as f32)
        let mode: usize = mm + layout.PBRT_MIP_MAP_FILTER_MODE
        mem.store_i32(mode, 2)
        let base: f32 = image.mipmap_lookup_scalar(mm, 0.5 as f32, 0.125 as f32, 0.0 as f32, 0.1875 as f32, 0.0 as f32, 0.0 as f32)
        let base_abs: f32 = ffi.fabs_f32(base - 0.70751876 as f32)
        io_check(base_abs < 0.0001 as f32)
        let upper: f32 = image.mipmap_lookup_scalar(mm, 0.5 as f32, 0.125 as f32, 0.0 as f32, 0.0 as f32, -0.375 as f32, 0.0 as f32)
        let tall: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.5 as f32, 0.125 as f32, 0.0 as f32, 0.375 as f32, 0.0 as f32, 0.0 as f32)
        io_check(upper == tall.x)
        let upper_abs: f32 = ffi.fabs_f32(upper - 0.35375938 as f32)
        io_check(upper_abs < 0.0001 as f32)
        let at0: f32 = image.mipmap_lookup_scalar(mm, 0.5 as f32, 0.125 as f32, 0.0 as f32, 0.125 as f32, 0.0 as f32, 0.0 as f32)
        io_check(at0 == 1.0 as f32)
        mem.store_i32(mode, 3)
        let ewa_value: f32 = image.mipmap_lookup_scalar(mm, 0.5 as f32, 0.125 as f32, 0.375 as f32, 0.0 as f32, 0.0 as f32, 0.375 as f32)
        let ewa_rgb: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.5 as f32, 0.125 as f32, 0.0 as f32, -0.375 as f32, 0.375 as f32, 0.0 as f32)
        io_check(ewa_value == ewa_rgb.x)
        let ewa_abs: f32 = ffi.fabs_f32(ewa_value - 0.6107812 as f32)
        io_check(ewa_abs < 1e-6 as f32)
        image.mipmap_free(mm)
    }
    io_end()
}

fn t_u8_mipmap() {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    io_begin(mem.literal("io/mipmap_u8_reductions"))
    let ok_value: i32 = image_io.mipmap_init(mm, fixtures.u8_image(), 2, 2, 8.0 as f32)
    let built: bool = ok_value != 0
    io_check(built)
    if built {
        let lp: usize = mm + layout.PBRT_MIP_MAP_LEVELS
        let levels: usize = mem.load_usize(lp)
        let m: f32 = ffi.lml_img_get_channel(levels + layout.PBRT_IMAGE_SIZE, 0, 0, 0, 1)
        io_check(m == (1.0 as f32 / 255.0 as f32))
        let top: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.5 as f32, 0.5 as f32, 1.0 as f32, 0.0 as f32, 0.0 as f32, 1.0 as f32)
        io_check(top.x == 0.0 as f32)
        image.mipmap_free(mm)
        let ok2: i32 = image_io.mipmap_init(mm, fixtures.rgba_image(), 1, 2, 8.0 as f32)
        let built2: bool = ok2 != 0
        io_check(built2)
        if built2 {
            let rgba: usize = mem.load_usize(lp)
            let last: usize = rgba + layout.PBRT_IMAGE_SIZE
            let rgb: f32 = ffi.lml_img_get_channel(last, 0, 0, 0, 1)
            let a: f32 = ffi.lml_img_get_channel(last, 0, 0, 3, 1)
            let rgb_ok: bool = near_f(rgb, 0.5028865 as f32, 0.0001 as f32)
            let a_ok: bool = a == (128.0 as f32 / 255.0 as f32)
            io_check(rgb_ok)
            io_check(a_ok)
            image.mipmap_free(mm)
        }
    }
    io_end()
}

fn t_mipmap() {
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    io_begin(mem.literal("io/mipmap_trilinear"))
    ffi.lml_img_init(src, 8, 8, 3, 2, 0)
    var y: i32 = 0
    while !(y >= 8) {
        var x: i32 = 0
        loop {
            let val: f32 = if ((x + y) & 1) != 0 { 1.0 as f32 } else { 0.0 as f32 }
            ffi.lml_img_set_channel(src, x, y, 0, val)
            ffi.lml_img_set_channel(src, x, y, 1, val)
            ffi.lml_img_set_channel(src, x, y, 2, val)
            let x1: i32 = x + 1
            if !(x1 < 8) {
                break
            }
            x = x1
        }
        let y1: i32 = y + 1
        y = y1
    }
    let mok: i32 = image_io.mipmap_init(mm, src, 2, 2, 8.0 as f32)
    io_check(mok != 0)
    let c_top: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.5 as f32, 0.5 as f32, 1.0 as f32, 0.0 as f32, 0.0 as f32, 1.0 as f32)
    let ok_top: bool = near_f(c_top.x, 0.5 as f32, 0.0001 as f32)
    io_check(ok_top)
    image.mipmap_free(mm)
    ffi.lml_img_free(src)
    io_end()
}

// 6. PLY Binary Write/Read & ASCII Quad Fan Triangulation
fn t_ply() {
    let m_in: usize = mem.stack(layout.PBRT_TRI_MESH_DATA_SIZE, 8)
    let m_bin: usize = mem.stack(layout.PBRT_TRI_MESH_DATA_SIZE, 8)
    let m_asc: usize = mem.stack(layout.PBRT_TRI_MESH_DATA_SIZE, 8)
    let P: usize = mem.stack(48, 4)
    let UV: usize = mem.stack(32, 4)
    let idx: usize = mem.stack(24, 4)
    io_begin(mem.literal("io/ply_bin_and_ascii_ok"))
    codec.write_f32_array12(P, rec.zero_f32_array12())
    mem.store_f32(P + 12, 2.0 as f32)
    mem.store_f32(P + 24, 2.0 as f32)
    mem.store_f32(P + 28, 3.0 as f32)
    mem.store_f32(P + 40, 3.0 as f32)
    codec.write_f32_array8(UV, rec.zero_f32_array8())
    mem.store_f32(UV + 24, 0.5 as f32)
    mem.store_i32(idx, 0)
    mem.store_i32(idx + 4, 1)
    mem.store_i32(idx + 8, 2)
    mem.store_i32(idx + 12, 0)
    mem.store_i32(idx + 16, 2)
    mem.store_i32(idx + 20, 3)
    mem.store_i32(m_in + layout.PBRT_TRI_MESH_DATA_N_VERTS, 4)
    mem.store_i32(m_in + layout.PBRT_TRI_MESH_DATA_N_TRIS, 2)
    mem.store_usize(m_in + layout.PBRT_TRI_MESH_DATA_POSITIONS, P)
    mem.store_usize(m_in + layout.PBRT_TRI_MESH_DATA_NORMALS, 0)
    mem.store_usize(m_in + layout.PBRT_TRI_MESH_DATA_UV, UV)
    mem.store_usize(m_in + layout.PBRT_TRI_MESH_DATA_INDICES, idx)
    let wok: i32 = image.ply_write_binary(mem.literal("build/test_out.ply"), m_in)
    io_check(wok != 0)
    let rok: i32 = image.ply_read(mem.literal("build/test_out.ply"), m_bin)
    let rb: bool = rok != 0
    io_check(rb)
    if rb {
        let bv: i32 = mem.load_i32(m_bin + layout.PBRT_TRI_MESH_DATA_N_VERTS)
        let bt: i32 = mem.load_i32(m_bin + layout.PBRT_TRI_MESH_DATA_N_TRIS)
        let bp: usize = mem.load_usize(m_bin + layout.PBRT_TRI_MESH_DATA_POSITIONS)
        let bu: usize = mem.load_usize(m_bin + layout.PBRT_TRI_MESH_DATA_UV)
        let bv_ok: bool = bv == 4
        let bt_ok: bool = bt == 2
        io_check(bv_ok)
        io_check(bt_ok)
        let v7: f32 = mem.load_f32(bp + 28)
        let v7_ok: bool = near_f(v7, 3.0 as f32, 0.0 as f32)
        io_check(v7_ok)
        let uv6: f32 = mem.load_f32(bu + 24)
        let uv6_ok: bool = near_f(uv6, 0.5 as f32, 0.0 as f32)
        io_check(uv6_ok)
        image.trimesh_free(m_bin)
    }
    image_io.write_entire_file(mem.literal("build/test_asc.ply"), mem.literal("ply\nformat ascii 1.0\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0\n1 0 0\n1 1 0\n0 1 0\n4 0 1 2 3\n"), 188)
    let ra: i32 = image.ply_read(mem.literal("build/test_asc.ply"), m_asc)
    let rab: bool = ra != 0
    io_check(rab)
    if rab {
        let av: i32 = mem.load_i32(m_asc + layout.PBRT_TRI_MESH_DATA_N_VERTS)
        let at: i32 = mem.load_i32(m_asc + layout.PBRT_TRI_MESH_DATA_N_TRIS)
        let ai: usize = mem.load_usize(m_asc + layout.PBRT_TRI_MESH_DATA_INDICES)
        let av_ok: bool = av == 4
        let at_ok: bool = at == 2
        io_check(av_ok)
        io_check(at_ok)
        let ai5: i32 = mem.load_i32(ai + 20)
        io_check(ai5 == 3)
        image.trimesh_free(m_asc)
    }
    io_end()
}

// 7. MIPMap Non-Square WrapMode::Black, NaN Differentials, Filter Modes, File I/O
fn t_io_mipmap_and_fs_regressions() {
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let src2: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let mm_pt: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let mm_bl: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let mm_ew: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    io_begin(mem.literal("io/mipmap_nonsq_nan_filter_fs"))
    let ok0: i32 = ffi.lml_img_init(src, 8, 2, 3, 2, 0)
    let b0: bool = ok0 != 0
    io_check(b0)
    if b0 {
        var ny: i32 = 0
        while !(ny >= 2) {
            var nx: i32 = 0
            loop {
                ffi.lml_img_set_channel(src, nx, ny, 0, 1.0 as f32)
                ffi.lml_img_set_channel(src, nx, ny, 1, 1.0 as f32)
                ffi.lml_img_set_channel(src, nx, ny, 2, 1.0 as f32)
                let nx1: i32 = nx + 1
                if !(nx1 < 8) {
                    break
                }
                nx = nx1
            }
            let ny1: i32 = ny + 1
            ny = ny1
        }
        let mok: i32 = image_io.mipmap_init(mm, src, 0, 2, 8.0 as f32)
        let mb: bool = mok != 0
        io_check(mb)
        if mb {
            let c_top: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.5 as f32, 0.5 as f32, 1.0 as f32, 0.0 as f32, 0.0 as f32, 1.0 as f32)
            let kr: bool = near_f(c_top.x, 1.0 as f32, 0.0001 as f32)
            let kg: bool = near_f(c_top.y, 1.0 as f32, 0.0001 as f32)
            let kb: bool = near_f(c_top.z, 1.0 as f32, 0.0001 as f32)
            io_check(kr)
            io_check(kg)
            io_check(kb)
            let qnan: f32 = mem.f32_from_bits(2143289344 as u32)
            let c_nan: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.5 as f32, 0.5 as f32, qnan, qnan, qnan, qnan)
            let rn: f32 = c_nan.x
            io_check(rn == rn)
            let c_nan2: rec.Vec3f = image.mipmap_lookup_rgb(mm, qnan, qnan, 0.125 as f32, 0.0 as f32, 0.0 as f32, 0.125 as f32)
            let rn2: f32 = c_nan2.x
            io_check(rn2 == rn2)
            image.mipmap_free(mm)
            let ok2: i32 = ffi.lml_img_init(src2, 2, 2, 3, 2, 0)
            let b2: bool = ok2 != 0
            io_check(b2)
            if b2 {
                ffi.lml_img_set_channel(src2, 0, 0, 0, 0.0 as f32)
                ffi.lml_img_set_channel(src2, 0, 1, 0, 0.0 as f32)
                ffi.lml_img_set_channel(src2, 1, 0, 0, 1.0 as f32)
                ffi.lml_img_set_channel(src2, 1, 1, 0, 1.0 as f32)
                let mpt_ok: i32 = image_io.mipmap_init(mm_pt, src2, 2, 0, 8.0 as f32)
                let mbl_ok: i32 = image_io.mipmap_init(mm_bl, src2, 2, 1, 8.0 as f32)
                let mew_ok: i32 = image_io.mipmap_init(mm_ew, src, 1, 3, 8.0 as f32)
                let m_ok_b: bool = ((mpt_ok & mbl_ok) & mew_ok) != 0
                io_check(m_ok_b)
                if m_ok_b {
                    let c_pt0: rec.Vec3f = image.mipmap_lookup_rgb(mm_pt, 0.125 as f32, 0.125 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32)
                    let k_pt0: bool = near_f(c_pt0.x, 0.0 as f32, 0.0001 as f32)
                    io_check(k_pt0)
                    let c_pt: rec.Vec3f = image.mipmap_lookup_rgb(mm_pt, 0.125 as f32, 0.125 as f32, 1.0 as f32, 0.0 as f32, 0.0 as f32, 1.0 as f32)
                    let k_pt: bool = near_f(c_pt.x, 0.5 as f32, 0.0001 as f32)
                    io_check(k_pt)
                    let c_bl: rec.Vec3f = image.mipmap_lookup_rgb(mm_bl, 0.5 as f32, 0.5 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32, 0.0 as f32)
                    let k_bl: bool = near_f(c_bl.x, 0.5 as f32, 0.0001 as f32)
                    io_check(k_bl)
                    let c_ew: rec.Vec3f = image.mipmap_lookup_rgb(mm_ew, 0.5 as f32, 0.5 as f32, 0.03125 as f32, 0.0 as f32, 0.0 as f32, 0.5 as f32)
                    let k_ew: bool = near_f(c_ew.x, 1.0 as f32, 0.0001 as f32)
                    io_check(k_ew)
                    image.mipmap_free(mm_pt)
                    image.mipmap_free(mm_bl)
                    image.mipmap_free(mm_ew)
                }
                ffi.lml_img_free(src2)
            }
        }
        ffi.lml_img_free(src)
    }
    let wn: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_neg.bin"), mem.literal("Wikipedia"), -22)
    io_check(wn == 0)
    let wnull: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_neg.bin"), 0, 4)
    io_check(wnull == 0)
    io_end()
}

// 8. EXR 2-Channel Encode Roundtrip & Unsupported Codec / Short-Raw Hardening
fn t_io_exr_2ch_and_codec_regressions() {
    let src: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let dec: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ebuf: usize = mem.stack(8, 8)
    let elen: usize = mem.stack(8, 8)
    io_begin(mem.literal("io/exr_2ch_encode_and_hardening"))
    let ok0: i32 = ffi.lml_img_init(src, 4, 3, 2, 2, 0)
    let b0: bool = ok0 != 0
    io_check(b0)
    if b0 {
        ffi.lml_img_set_channel(src, 1, 2, 0, 1.25 as f32)
        ffi.lml_img_set_channel(src, 1, 2, 1, 2.5 as f32)
        ffi.lml_img_set_channel(src, 3, 0, 0, 0.5 as f32)
        ffi.lml_img_set_channel(src, 3, 0, 1, 3.75 as f32)
        mem.store_usize(ebuf, 0)
        mem.store_i64(elen, 0)
        let eok: i32 = image_io.exr_encode(src, ebuf, elen)
        let eb: bool = eok != 0
        io_check(eb)
        if eb {
            let bp: usize = mem.load_usize(ebuf)
            let bl: i64 = mem.load_i64(elen)
            let dok: i32 = image_io.exr_decode(bp, bl, dec)
            ffi.lml_free(bp)
            let db: bool = dok != 0
            io_check(db)
            if db {
                let dw: i32 = mem.load_i32(dec + layout.PBRT_IMAGE_WIDTH)
                let dh: i32 = mem.load_i32(dec + layout.PBRT_IMAGE_HEIGHT)
                let dc: i32 = mem.load_i32(dec + layout.PBRT_IMAGE_CHANNELS)
                let kw: bool = dw == 4
                let kh: bool = dh == 3
                let kc: bool = dc == 2
                io_check(kw)
                io_check(kh)
                io_check(kc)
                let v0: f32 = ffi.lml_img_get_channel(dec, 1, 2, 0, 1)
                let v1: f32 = ffi.lml_img_get_channel(dec, 1, 2, 1, 1)
                let v2: f32 = ffi.lml_img_get_channel(dec, 3, 0, 0, 1)
                let v3: f32 = ffi.lml_img_get_channel(dec, 3, 0, 1, 1)
                let k0: bool = v0 == 1.25 as f32
                let k1: bool = v1 == 2.5 as f32
                let k2: bool = v2 == 0.5 as f32
                let k3: bool = v3 == 3.75 as f32
                io_check(k0)
                io_check(k1)
                io_check(k2)
                io_check(k3)
                ffi.lml_img_free(dec)
            }
        }
        ffi.lml_img_free(src)
    }
    let r_c6: i32 = image_io.exr_decode(fixtures.c_exr_comp6(), 132, dec)
    io_check(r_c6 == 0)
    let r_ns: i32 = image_io.exr_decode(fixtures.c_exr_none_short(), 131, dec)
    io_check(r_ns == 0)
    let r_en: i32 = image_io.exr_encode(0, ebuf, elen)
    io_check(r_en == 0)
    let r_dn: i32 = image_io.exr_decode(0, 16, dec)
    io_check(r_dn == 0)
    io_end()
}

// 9. PLY Hardening (Trunc/OOB/Non-NUL .ply.gz/70-gon) & display parse_hostport
fn t_io_ply_and_display_regressions() {
    let m: usize = mem.stack(layout.PBRT_TRI_MESH_DATA_SIZE, 8)
    let ip: usize = mem.stack(4, 4)
    let port: usize = mem.stack(4, 4)
    io_begin(mem.literal("io/ply_hardening_gz_ngon_display"))
    image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_trunc.ply"), fixtures.c_ply_bin_trunc(), 179)
    let r1: i32 = image.ply_read(mem.literal("build/test_tmp/pbrt_d1_trunc.ply"), m)
    io_check(r1 == 0)
    image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_oob.ply"), fixtures.c_ply_bin_oob(), 218)
    let r2: i32 = image.ply_read(mem.literal("build/test_tmp/pbrt_d1_oob.ply"), m)
    io_check(r2 == 0)
    image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_ok.ply.gz"), fixtures.c_ply_gz_ok(), 129)
    let r3: i32 = image.ply_read(mem.literal("build/test_tmp/pbrt_d1_ok.ply.gz"), m)
    let k3: bool = r3 != 0
    io_check(k3)
    if k3 {
        let v3: i32 = mem.load_i32(m + layout.PBRT_TRI_MESH_DATA_N_VERTS)
        let t3: i32 = mem.load_i32(m + layout.PBRT_TRI_MESH_DATA_N_TRIS)
        let kv3: bool = v3 == 3
        let kt3: bool = t3 == 1
        io_check(kv3)
        io_check(kt3)
        image.trimesh_free(m)
    }
    image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_bad.ply.gz"), fixtures.c_ply_gz_bad(), 129)
    let r4: i32 = image.ply_read(mem.literal("build/test_tmp/pbrt_d1_bad.ply.gz"), m)
    io_check(r4 == 0)
    image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_ngon.ply"), fixtures.c_ply_line(), 922)
    let rl: i32 = image.ply_read(mem.literal("build/test_tmp/pbrt_d1_ngon.ply"), m)
    io_check(rl == 0)
    image_io.write_entire_file(mem.literal("build/test_tmp/pbrt_d1_ngon.ply"), fixtures.c_ply_ngon(), 1086)
    let r5: i32 = image.ply_read(mem.literal("build/test_tmp/pbrt_d1_ngon.ply"), m)
    let k5: bool = r5 != 0
    io_check(k5)
    if k5 {
        let v5: i32 = mem.load_i32(m + layout.PBRT_TRI_MESH_DATA_N_VERTS)
        let t5: i32 = mem.load_i32(m + layout.PBRT_TRI_MESH_DATA_N_TRIS)
        let i5: usize = mem.load_usize(m + layout.PBRT_TRI_MESH_DATA_INDICES)
        let kv5: bool = v5 == 70
        let kt5: bool = t5 == 68
        io_check(kv5)
        io_check(kt5)
        let last_v: i32 = mem.load_i32(i5 + 812)
        io_check(last_v == 69)
        image.trimesh_free(m)
    }
    mem.store_i32(ip, 0)
    mem.store_i32(port, 0)
    let dp1: i32 = display.display_parse_hostport(mem.literal("localhost:14158"), ip, port)
    let dip1: i32 = mem.load_i32(ip)
    let dpt1: i32 = mem.load_i32(port)
    let kd1: bool = dp1 == 1
    let kdi1: bool = dip1 == 16777343
    let kdp1: bool = dpt1 == 14158
    io_check(kd1)
    io_check(kdi1)
    io_check(kdp1)
    let dp2: i32 = display.display_parse_hostport(mem.literal("127.0.0.1:8080"), ip, port)
    let dip2: i32 = mem.load_i32(ip)
    let dpt2: i32 = mem.load_i32(port)
    let kd2: bool = dp2 == 1
    let kdi2: bool = dip2 == 16777343
    let kdp2: bool = dpt2 == 8080
    io_check(kd2)
    io_check(kdi2)
    io_check(kdp2)
    mem.store_i32(port, 4242)
    let dp3: i32 = display.display_parse_hostport(mem.literal("999.0.0.1:14158"), ip, port)
    let dpt3: i32 = mem.load_i32(port)
    let kd3: bool = dp3 == 0
    let kdp3: bool = dpt3 == 4242
    io_check(kd3)
    io_check(kdp3)
    let dp4: i32 = display.display_parse_hostport(mem.literal("127.0.0.1:0"), ip, port)
    let dpt4: i32 = mem.load_i32(port)
    let kd4: bool = dp4 == 0
    let kdp4: bool = dpt4 == 4242
    let dp5: i32 = display.display_parse_hostport(0, ip, port)
    let kd5: bool = dp5 == 0
    io_check(kd4)
    io_check(kdp4)
    io_check(kd5)
    io_end()
}

pub fn test_io_all() {
    test_texture.test_texture()
    t_zlib()
    t_png()
    t_exr()
    t_pfm_qoi_hdr()
    t_mipmap()
    t_u8_base()
    t_normal_grid()
    t_height_interpolation()
    t_bump_rgb_lod()
    t_mip_lanczos()
    io_begin(mem.literal("io/mipmap_resize_lanes"))
    check_resize_lanes(3)
    check_resize_lanes(4)
    io_end()
    t_mip_footprint()
    t_u8_mipmap()
    t_ply()
    t_io_mipmap_and_fs_regressions()
    t_io_exr_2ch_and_codec_regressions()
    t_io_ply_and_display_regressions()
}
