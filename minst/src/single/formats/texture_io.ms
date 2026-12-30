use abi.calls as ffi
use abi.layout
use common.number
use formats.texture
use std.native as mem

// Use the same decimal conversion as an atof followed by a renderer cast.
pub fn gamma_value(text: usize) -> f32 {
    if text == 0 { return 0.0 as f32 }
    let n: i32 = ffi.lml_str_len(text)
    if n <= 6 { return 0.0 as f32 }
    let first: u8 = mem.load_u8(text)
    if (first != 103) && (first != 71) { return 0.0 as f32 }
    let suffix: usize = mem.literal("amma ")
    var i: usize = 0
    while i < 5 {
        if mem.load_u8(text + i + 1) != mem.load_u8(suffix + i) { return 0.0 as f32 }
        i = i + 1
    }
    let value: usize = mem.stack(8, 8)
    if !number.store(text + 6, (n - 6) as usize, false, true, value) { return 0.0 as f32 }
    let v: f32 = mem.load_f64(value) as f32
    return if v > 0.0 as f32 && (v - v == 0.0 as f32) { v } else { 0.0 as f32 }
}

fn le16(p: usize) -> i32 {
    return mem.load_u8(p) as i32 + mem.load_u8(p + 1) as i32 * 256
}

fn be16(p: usize) -> i32 {
    return mem.load_u8(p) as i32 * 256 + mem.load_u8(p + 1) as i32
}

fn expand5(a: i32) -> u8 {
    let v: i32 = a & 31
    return (v * 8 + v / 4) as u8
}

fn tga_pixel(src: usize, dst: usize, bits: i32, nc: i32) {
    if nc < 3 {
        mem.store_u8(dst, mem.load_u8(src))
        if nc == 2 { mem.store_u8(dst + 1, mem.load_u8(src + 1)) }
    } else {
        if bits <= 16 {
            let pixel: i32 = le16(src)
            mem.store_u8(dst, expand5(pixel / 1024))
            mem.store_u8(dst + 1, expand5(pixel / 32))
            mem.store_u8(dst + 2, expand5(pixel))
        } else {
            mem.store_u8(dst, mem.load_u8(src + 2))
            mem.store_u8(dst + 1, mem.load_u8(src + 1))
            mem.store_u8(dst + 2, mem.load_u8(src))
            if nc == 4 { mem.store_u8(dst + 3, mem.load_u8(src + 3)) }
        }
    }
}

// TGA may contain raw or RLE pixels, with either origin on each axis.
pub fn read_tga(buf: usize, len: usize, img: usize) -> i32 {
    if len < 18 { return 0 }
    let cmap: u8 = mem.load_u8(buf + 1)
    let kind: i32 = mem.load_u8(buf + 2) as i32
    let base: i32 = kind & 7
    let width: i32 = le16(buf + 12)
    let height: i32 = le16(buf + 14)
    let bits: i32 = mem.load_u8(buf + 16) as i32
    let origin: u8 = mem.load_u8(buf + 17)
    if width == 0 || height == 0 || cmap > 1 || kind > 11 || base < 1 || base > 3 { return 0 }
    let pal_first: i32 = le16(buf + 3)
    let pal_count: i32 = le16(buf + 5)
    let pal_bits: i32 = mem.load_u8(buf + 7) as i32
    let pal_step: usize = (pal_bits + 7) as usize / 8
    let step: usize = (bits + 7) as usize / 8
    if base == 1 && (cmap != 1 || pal_count == 0) { return 0 }
    if base != 2 && bits != 8 && bits != 16 { return 0 }
    let depth: i32 = if base == 1 { pal_bits } else { bits }
    if base != 3 && depth != 15 && depth != 16 && depth != 24 && depth != 32 { return 0 }
    var offset: usize = 18 as usize + mem.load_u8(buf) as usize
    let palette: usize = buf + offset
    if cmap == 1 { offset = offset + pal_count as usize * pal_step }
    if offset > len { return 0 }
    let count: usize = width as usize * height as usize
    let rle: bool = kind >= 9
    if (!rle && count * step > len - offset) || (rle && (count + 127) / 128 * (step + 1) > len - offset) { return 0 }
    var nc: i32 = if depth == 32 { 4 } else { 3 }
    if base == 3 { nc = if bits == 16 && (origin & 15) != 0 { 2 } else { 1 } }
    if ffi.lml_img_init(img, width, height, nc, 0, 1) == 0 { return 0 }
    let px: usize = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
    var written: usize = 0
    while written < count {
        var header: u8 = 0
        if rle {
            if offset >= len {
                ffi.lml_img_free(img)
                return 0
            }
            header = mem.load_u8(buf + offset)
            offset = offset + 1
        }
        let run: usize = (header & 127) as usize + 1
        let repeated: bool = (header & 128) != 0
        let size: usize = if repeated { step } else { step * run }
        if run > count - written || size > len - offset {
            ffi.lml_img_free(img)
            return 0
        }
        var k: usize = 0
        while k < run {
            let column: usize = written % width as usize
            let row: usize = written / width as usize
            let x: usize = if (origin & 16) != 0 { width as usize - 1 - column } else { column }
            let y: usize = if (origin & 32) != 0 { row } else { height as usize - 1 - row }
            let dest: usize = px + (y * width as usize + x) * nc as usize
            var src: usize = buf + offset
            if !repeated { src = src + k * step }
            if base == 1 {
                let id: i32 = if step == 1 { mem.load_u8(src) as i32 } else { le16(src) }
                if id < pal_first || id - pal_first >= pal_count {
                    ffi.lml_img_free(img)
                    return 0
                }
                src = palette + (id - pal_first) as usize * pal_step
            }
            tga_pixel(src, dest, depth, nc)
            written = written + 1
            k = k + 1
        }
        offset = offset + size
    }
    return 1
}

fn magnitude(x: i32) -> i32 {
    return if x < 0 { -x } else { x }
}

fn unfilter(row: usize, prev: usize, bytes: usize, step: usize, tag: u8) -> bool {
    if tag == 0 { return true }
    if tag > 4 { return false }
    var i: usize = 0
    while i < bytes {
        var left: i32 = 0
        var above: i32 = 0
        var corner: i32 = 0
        if i >= step { left = mem.load_u8(row + i - step) as i32 }
        if prev != 0 {
            above = mem.load_u8(prev + i) as i32
            if i >= step { corner = mem.load_u8(prev + i - step) as i32 }
        }
        var add: i32 = left
        if tag == 2 { add = above }
        if tag == 3 { add = (left + above) / 2 }
        if tag == 4 {
            let da: i32 = magnitude(above - corner)
            let db: i32 = magnitude(left - corner)
            let dc: i32 = magnitude(left + above - 2 * corner)
            if db < da { add = above }
            if (dc < da) && (dc < db) { add = corner }
        }
        let x: i32 = mem.load_u8(row + i) as i32 + add
        mem.store_u8(row + i, (x & 255) as u8)
        i = i + 1
    }
    return true
}

fn channel16(src: usize, linear: bool, gamma: f32) -> i16 {
    let v: f32 = be16(src) as f32 / 65535.0 as f32
    if linear { return ffi.lml_f32_to_half(v as f32) }
    if gamma > 0.0 as f32 {
        return ffi.lml_f32_to_half(ffi.lml_powf(v, gamma) as f32)
    }
    return ffi.lml_f32_to_half(texture.decode_srgb(v as f32))
}

// The base decoder validates PNG chunks and owns the output. Read 16-bit
// samples again before half rounding to apply the requested transfer and
// distinguish 65534 alpha from an entirely opaque image. Keep tRNS from LML.
fn write_png16(raw: usize, length: usize, img: usize, color: i32, interlaced: bool, linear: bool, options: usize) -> bool {
    let w: usize = mem.load_i32(img) as usize
    let h: usize = mem.load_i32(img + layout.LML_IMAGE_HEIGHT) as usize
    let nc: usize = mem.load_i32(img + layout.LML_IMAGE_CHANNELS) as usize
    let px: usize = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
    let gray: bool = (color & 2) == 0
    let alpha: bool = (color & 4) != 0
    let nch: usize = if gray { 1 as usize } else { 3 as usize }
    let step: usize = (nch + alpha as usize) * 2
    if nc < nch + alpha as usize || nc > 4 { return false }
    let gamma: f32 = mem.load_f32(options)
    var pass: i32 = if interlaced { 0 } else { 7 }
    var offset: usize = 0
    while pass < 8 {
        let dx: usize = 8 as usize >> (pass / 2) as usize
        let dy: usize = 8 as usize >> ((pass - 1) / 2) as usize
        var x0: usize = 0
        var y0: usize = 0
        if pass < 7 && pass > 0 {
            if (pass & 1) != 0 { x0 = dx / 2 } else { y0 = dy / 2 }
        }
        if x0 < w && y0 < h {
            let bytes: usize = ((w - x0 + dx - 1) / dx) * step
            var last: usize = 0
            var y: usize = y0
            while y < h {
                if offset >= length || bytes >= length - offset { return false }
                let row: usize = raw + offset + 1
                if !unfilter(row, last, bytes, step, mem.load_u8(raw + offset)) { return false }
                var x: usize = x0
                var src: usize = row
                while x < w {
                    let dst: usize = px + (y * w + x) * nc * 2
                    var c: usize = 0
                    while c < nch {
                        mem.store_i16(dst + c * 2, channel16(src + c * 2, linear, gamma))
                        c = c + 1
                    }
                    if gray && nc >= 3 {
                        let value = mem.load_i16(dst)
                        mem.store_i16(dst + 2, value)
                        mem.store_i16(dst + 4, value)
                    }
                    if alpha {
                        let a: usize = src + nch * 2
                        if be16(a) != 65535 { mem.store_i32(options + 8, 1) }
                        mem.store_i16(dst + (nc - 1) * 2, channel16(a, true, gamma))
                    }
                    src = src + step
                    x = x + dx
                }
                offset = offset + bytes + 1
                last = row
                y = y + dy
            }
        }
        pass = pass + 1
    }
    return offset == length
}

fn png16(buf: usize, len: usize, img: usize, linear: bool, options: usize) -> bool {
    if mem.load_i32(img + layout.LML_IMAGE_FORMAT) != 1 { return false }
    let data: usize = ffi.lml_alloc(len as i64)
    if data == 0 { return false }
    var pos: usize = 8
    var size: usize = 0
    while len - pos >= 12 {
        let n: usize = be16(buf + pos) as usize * 65536 + be16(buf + pos + 2) as usize
        if n > len - pos - 12 {
            ffi.lml_free(data)
            return false
        }
        if (be16(buf + pos + 4) == 18756) && (be16(buf + pos + 6) == 16724) {
            mem.copy(data + size, buf + pos + 8, n)
            size = size + n
        }
        pos = pos + n + 12
    }
    let cap: i64 = mem.load_i64(img + layout.PBRT_IMAGE_BYTES) + 7 * mem.load_i32(img + layout.LML_IMAGE_HEIGHT) as i64
    let raw: usize = ffi.lml_alloc(cap)
    if raw == 0 {
        ffi.lml_free(data)
        return false
    }
    let actual: usize = mem.stack(8, 8)
    let status: i32 = ffi.lml_zlib_decompress(data, size as i64, raw, cap, actual)
    ffi.lml_free(data)
    var success: bool = false
    if status != 0 {
        let color: i32 = mem.load_u8(buf + 25) as i32
        success = write_png16(raw, mem.load_usize(actual), img, color, mem.load_u8(buf + 28) != 0, linear, options)
    }
    ffi.lml_free(raw)
    return success
}

fn compact_gray(img: usize) {
    if mem.load_i32(img + layout.LML_IMAGE_CHANNELS) != 4 { return }
    let px: usize = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
    let stride: usize = if mem.load_i32(img + layout.LML_IMAGE_FORMAT) == 1 { 2 as usize } else { 1 as usize }
    let count: usize = mem.load_i32(img) as usize * mem.load_i32(img + layout.LML_IMAGE_HEIGHT) as usize
    var i: usize = 0
    while i < count {
        let from: usize = px + i * 4 * stride
        let to: usize = px + i * 2 * stride
        if stride == 1 {
            mem.store_u8(to, mem.load_u8(from))
            mem.store_u8(to + 1, mem.load_u8(from + 3))
        } else {
            mem.store_i16(to, mem.load_i16(from))
            mem.store_i16(to + 2, mem.load_i16(from + 6))
        }
        i = i + 1
    }
    mem.store_i32(img + layout.LML_IMAGE_CHANNELS, 2)
    mem.store_usize(img + layout.PBRT_IMAGE_BYTES, count * 2 * stride)
}

pub fn decode(buf: usize, len: i64, img: usize, force_linear: i32, options: usize, path: usize) -> i32 {
    let n: i32 = ffi.lml_str_len(path)
    if n >= 4 && ffi.lml_str_eq_ascii_icase(path + (n - 4) as usize, mem.literal(".tga")) != 0 {
        if options != 0 { mem.store_f32(options, 0.0 as f32) }
        return read_tga(buf, len as usize, img)
    }
    let kind: i32 = mem.load_i32(buf)
    let qoi: bool = kind == 1718185841
    let linear: i32 = if qoi && options != 0 { 0 } else { force_linear }
    let status: i32 = ffi.lml_img_decode_with_flags(buf, len, img, linear)
    if status == 0 { return status }
    if qoi && options != 0 { mem.store_f32(options, 0.0 as f32) }
    if kind == 1196314761 && len >= 33 {
        if mem.load_u8(buf + 24) == 16 {
            // Image lights have no texture options but still need the original
            // 16-bit source channels for the renderer's transfer function.
            let defaults = mem.stack(16, 8)
            mem.fill(defaults, 0, 16)
            let params = if options == 0 { defaults } else { options }
            if !png16(buf, len as usize, img, linear != 0, params) {
                ffi.lml_img_free(img)
                return 0
            }
        }
        if options != 0 && (mem.load_u8(buf + 25) & 3) == 0 { compact_gray(img) }
    }
    return status
}
