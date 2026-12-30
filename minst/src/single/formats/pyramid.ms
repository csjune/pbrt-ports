use abi.calls as ffi
use abi.layout
use formats.texture
use std.native as mem
use tables.storage as data

// Filter linear f32 pixels. Only the published levels are quantized to
// their source format, so byte or half rounding cannot feed the next level.
fn power_of_two(n: i32) -> i32 {
    var v: i32 = 1
    while v < n { v = v * 2 }
    return v
}

fn sinc(x: f32) -> f32 {
    let a: f32 = x * 3.14159265358979323846 as f32
    if 1.0 as f32 - a * a == 1.0 as f32 { return 1.0 as f32 }
    return ffi.lml_sinf(a) / a
}

fn resize_pass(src: usize, dst: usize, width: i32, height: i32, nc: i32, wrap: i32, horizontal: bool, output: i32) -> bool {
    let old: i32 = if horizontal { width } else { height }
    let step: usize = 5 * 4
    let weights: usize = ffi.lml_alloc(output as i64 * step as i64)
    if weights == 0 { return false }
    var i: i32 = 0
    while i < output {
        let center: f32 = ((i as f32 + 0.5 as f32) * old as f32 / output as f32) as f32
        let first: i32 = ffi.floor_f32((center - 2.0 as f32) + 0.5 as f32) as i32
        let row: usize = weights + i as usize * step
        mem.store_i32(row, first)
        var sum: f32 = 0.0
        var j: i32 = 0
        while j < 4 {
            let x: f32 = ((first + j) as f32 + 0.5 as f32) as f32 - center
            var weight: f32 = 0.0
            if ffi.fabs_f32(x) <= 2.0 as f32 { weight = sinc(x) * sinc(x / 2.0 as f32) }
            mem.store_f32(row + (j + 1) as usize * 4, weight)
            sum = sum + weight
            j = j + 1
        }
        let inv: f32 = 1.0 as f32 / sum
        j = 0
        while j < 4 {
            let p: usize = row + (j + 1) as usize * 4
            mem.store_f32(p, mem.load_f32(p) * inv)
            j = j + 1
        }
        i = i + 1
    }
    let ow: i32 = if horizontal { output } else { width }
    let oh: i32 = if horizontal { height } else { output }
    var y: i32 = 0
    while y < oh {
        var x: i32 = 0
        while x < ow {
            let index: i32 = if horizontal { x } else { y }
            let tap: usize = weights + index as usize * step
            let first_pixel: i32 = mem.load_i32(tap)
            let pixel: usize = (y as usize * ow as usize + x as usize) * nc as usize
            var c: i32 = 0
            while c < nc {
                var filtered: f32 = 0.0
                var j: i32 = 0
                while j < 4 {
                    let k: i32 = texture.remap(first_pixel + j, old, wrap)
                    if k >= 0 {
                        let ix: i32 = if horizontal { k } else { x }
                        let iy: i32 = if horizontal { y } else { k }
                        let off: usize = (iy as usize * width as usize + ix as usize) * nc as usize + c as usize
                        let factor: f32 = mem.load_f32(tap + (j + 1) as usize * 4)
                        filtered = filtered + factor * mem.load_f32(src + off * 4) as f32
                    }
                    j = j + 1
                }
                if !horizontal && filtered < 0.0 as f32 { filtered = 0.0 as f32 }
                mem.store_f32(dst + (pixel + c as usize) * 4, filtered as f32)
                c = c + 1
            }
            x = x + 1
        }
        y = y + 1
    }
    ffi.lml_free(weights)
    return true
}

fn reduce(work: usize, w: i32, h: i32, nc: i32) {
    let nw: usize = if w > 1 { w as usize / 2 } else { 1 as usize }
    let nh: usize = if h > 1 { h as usize / 2 } else { 1 as usize }
    let dx: usize = if w > 1 { nc as usize * 4 } else { 0 as usize }
    let dy: usize = if h > 1 { w as usize * nc as usize * 4 } else { 0 as usize }
    var dst: usize = work
    var y: usize = 0
    while y < nh {
        var x: usize = 0
        while x < nw {
            var src: usize = work + (y * dy + x * dx) * 2
            var c: i32 = 0
            while c < nc {
                let a: f32 = mem.load_f32(src)
                let b: f32 = mem.load_f32(src + dx)
                let d: f32 = mem.load_f32(src + dy)
                let e: f32 = mem.load_f32(src + dx + dy)
                mem.store_f32(dst, 0.25 as f32 * (((a + b) + d) + e))
                src = src + 4
                dst = dst + 4
                c = c + 1
            }
            x = x + 1
        }
        y = y + 1
    }
}

fn encode_byte(value: f32, srgb: bool, inverse: usize) -> u8 {
    if !(value > 0.0 as f32) { return 0 }
    if value >= 1.0 as f32 { return 255 }
    let v: f32 = value as f32
    if inverse != 0 { return mem.load_u8(inverse + (v * 1023.0 as f32) as usize) }
    if srgb {
        let encoded: f32 = texture.encode_srgb(v) * 255.0 as f32
        return (encoded as f64 + 0.5 as f64) as u8
    }
    return (v * 255.0 as f32 + 0.5 as f32) as u8
}

// Average the original RGB channels before any color-space transform.
// Compact in place and preserve the file's component format and transfer.
pub fn goniometric_map(img: usize) {
    let w = mem.load_i32(img)
    let h = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
    let nc = mem.load_i32(img + layout.LML_IMAGE_CHANNELS)
    let pixels = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
    if nc < 3 || w <= 0 || h <= 0 || pixels == 0 { return }
    let fmt = mem.load_i32(img + layout.LML_IMAGE_FORMAT)
    let srgb = mem.load_i32(img + layout.LML_IMAGE_ENCODING) == 1
    var y: i32 = 0
    while y < h {
        var x: i32 = 0
        while x < w {
            let r = texture.channel(img, x, y, 0, 1, 0)
            let g = texture.channel(img, x, y, 1, 1, 0)
            let b = texture.channel(img, x, y, 2, 1, 0)
            let mean = ((r + g) + b) / 3.0
            let i = y as usize * w as usize + x as usize
            if fmt == 2 {
                mem.store_f32(pixels + i * 4, mean as f32)
            } else if fmt == 1 {
                mem.store_i16(pixels + i * 2, ffi.lml_f32_to_half(mean as f32))
            } else {
                mem.store_u8(pixels + i, encode_byte(mean, srgb, 0))
            }
            x = x + 1
        }
        y = y + 1
    }
    let stride: usize = if fmt == 2 { 4 } else if fmt == 1 { 2 } else { 1 }
    mem.store_usize(img + layout.PBRT_IMAGE_BYTES, w as usize * h as usize * stride)
    mem.store_i32(img + layout.LML_IMAGE_CHANNELS, 1)
}

fn publish(image: usize, work: usize, original: usize, src_nc: i32, inverse: usize) {
    let dst: usize = mem.load_usize(image + layout.LML_IMAGE_PIXELS)
    let fmt: i32 = mem.load_i32(image + layout.LML_IMAGE_FORMAT)
    let nc: i32 = mem.load_i32(image + layout.LML_IMAGE_CHANNELS)
    let count: usize = mem.load_i32(image) as usize * mem.load_i32(image + layout.LML_IMAGE_HEIGHT) as usize
    if fmt == 2 {
        mem.copy(dst, work, count * nc as usize * 4)
        return
    }
    if fmt == 1 {
        var k: usize = 0
        while k < count * nc as usize {
            mem.store_i16(dst + k * 2, ffi.lml_f32_to_half(mem.load_f32(work + k * 4)))
            k = k + 1
        }
        return
    }
    if (original != 0) && (src_nc == nc) {
        mem.copy(dst, original, count * nc as usize)
        return
    }
    let srgb: bool = mem.load_i32(image + layout.LML_IMAGE_ENCODING) == 1
    var i: usize = 0
    while i < count {
        var c: i32 = 0
        while c < nc {
            let index: usize = i * nc as usize + c as usize
            if original != 0 {
                mem.store_u8(dst + index, mem.load_u8(original + i * src_nc as usize + c as usize))
            } else {
                let alpha: bool = (nc == 2 || nc == 4) && c == nc - 1
                let inv: usize = if alpha { 0 as usize } else { inverse }
                let v: f32 = mem.load_f32(work + index * 4)
                mem.store_u8(dst + index, encode_byte(v, srgb && !alpha, inv))
            }
            c = c + 1
        }
        i = i + 1
    }
}

fn gamma_tables(lut: usize, inverse: usize, gamma: f32) {
    var i: i32 = 0
    while i < 256 {
        let v: f32 = i as f32 / 255.0 as f32
        mem.store_f32(lut + i as usize * 4, ffi.lml_powf(v, gamma))
        i = i + 1
    }
    let power: f32 = 1.0 as f32 / gamma
    i = 0
    while i < 1024 {
        let x: f32 = ffi.lml_powf(i as f32 / 1023.0 as f32, power)
        mem.store_u8(inverse + i as usize, (255.0 as f32 * x + 0.5 as f32) as u8)
        i = i + 1
    }
}

fn channels(px: usize, count: usize, nc: i32, fmt: i32, keep_alpha: bool) -> i32 {
    if keep_alpha || (nc != 2 && nc != 4) { return nc }
    var i: usize = 0
    while i < count {
        let index: usize = i * nc as usize + (nc - 1) as usize
        if texture.decode(px, index, fmt, 0) != 1.0 as f32 { return nc }
        i = i + 1
    }
    return nc - 1
}

pub fn build(mm: usize, src: usize, wrap: i32, mode: i32, max_aniso: f32, gamma: f32, keep_alpha: bool) -> i32 {
    if (mm == 0) || (mm == src) { return 0 }
    mem.fill(mm, 0, layout.PBRT_MIP_MAP_SIZE)
    if ffi.lml_img_validate(src) == 0 { return 0 }
    let sw: i32 = mem.load_i32(src)
    let sh: i32 = mem.load_i32(src + layout.LML_IMAGE_HEIGHT)
    let src_nc: i32 = mem.load_i32(src + layout.LML_IMAGE_CHANNELS)
    if sw > 1073741824 || sh > 1073741824 || src_nc > 64 { return 0 }
    let fmt: i32 = mem.load_i32(src + layout.LML_IMAGE_FORMAT)
    let enc: i32 = mem.load_i32(src + layout.LML_IMAGE_ENCODING)
    let px: usize = mem.load_usize(src + layout.LML_IMAGE_PIXELS)
    let pixels: usize = sw as usize * sh as usize
    let nc: i32 = channels(px, pixels, src_nc, fmt, keep_alpha)
    var w: i32 = power_of_two(sw)
    var h: i32 = power_of_two(sh)
    var side: i32 = if w > h { w } else { h }
    var count: i32 = 1
    while side > 1 {
        count = count + 1
        side = side / 2
    }
    let collapse: bool = mem.load_i32(data.disable_img_tex()) != 0
    let stored: i32 = if collapse { 1 } else { count }
    let custom: bool = fmt == 0 && gamma > 0.0 as f32
    let extra: usize = if custom { (256 * 4) as usize } else { 0 as usize }
    let descriptors: usize = stored as usize * layout.LML_IMAGE_SIZE
    let area: i64 = w as i64 * h as i64
    if area > 2305843009213693951 as i64 / nc as i64 { return 0 }
    let work: usize = ffi.lml_alloc(area * nc as i64 * 4)
    if work == 0 { return 0 }
    let levels: usize = ffi.lml_alloc_zero((descriptors + 16 + extra) as i64)
    if levels == 0 {
        ffi.lml_free(work)
        return 0
    }
    mem.store_i32(mm, stored)
    mem.store_i32(mm + layout.LML_MIP_MAP_WRAP_MODE, wrap)
    let mode_used: i32 = if mem.load_i32(data.disable_tex_filter()) != 0 { 0 } else { mode }
    mem.store_i32(mm + layout.LML_MIP_MAP_FILTER_MODE, mode_used)
    mem.store_f32(mm + layout.LML_MIP_MAP_MAX_ANISOTROPY, max_aniso as f32)
    mem.store_usize(mm + layout.LML_MIP_MAP_LEVELS, levels)
    let meta: usize = levels + descriptors
    mem.store_f32(meta, max_aniso)
    var lut: usize = 0
    var inverse: usize = 0
    if custom {
        lut = meta + 16
        inverse = mem.stack(1024, 16)
        gamma_tables(lut, inverse, gamma)
    } else {
        if enc == 1 { lut = data.scalar_srgb() }
    }
    mem.store_usize(meta + 8, lut)
    var i: usize = 0
    while i < pixels {
        var c: i32 = 0
        while c < nc {
            let alpha: bool = (nc == 2 || nc == 4) && c == nc - 1
            let decode_lut: usize = if alpha { 0 as usize } else { lut }
            let index: usize = i * src_nc as usize + c as usize
            let value: f32 = texture.decode(px, index, fmt, decode_lut)
            mem.store_f32(work + (i * nc as usize + c as usize) * 4, value as f32)
            c = c + 1
        }
        i = i + 1
    }
    let resize: bool = w != sw || h != sh
    if resize {
        let tmp: usize = ffi.lml_alloc(w as i64 * sh as i64 * nc as i64 * 4)
        var resized: bool = false
        if tmp != 0 {
            resized = resize_pass(work, tmp, sw, sh, nc, wrap, true, w)
            if resized { resized = resize_pass(tmp, work, w, sh, nc, wrap, false, h) }
            ffi.lml_free(tmp)
        }
        if !resized {
            ffi.lml_free(work)
            ffi.lml_mipmap_free(mm)
            return 0
        }
    }
    var j: i32 = 0
    while j < count {
        if !collapse || j == count - 1 {
            let image: usize = if collapse { levels } else { levels + j as usize * layout.LML_IMAGE_SIZE }
            if ffi.lml_img_init(image, w, h, nc, fmt, enc) == 0 {
                ffi.lml_free(work)
                ffi.lml_mipmap_free(mm)
                return 0
            }
            mem.store_i32(image + layout.LML_IMAGE_COLOR_SPACE, mem.load_i32(src + layout.LML_IMAGE_COLOR_SPACE))
            let raw: usize = if j == 0 && !resize { px } else { 0 as usize }
            publish(image, work, raw, src_nc, inverse)
        }
        if j < count - 1 {
            reduce(work, w, h, nc)
            if w > 1 { w = w / 2 }
            if h > 1 { h = h / 2 }
        }
        j = j + 1
    }
    ffi.lml_free(work)
    return 1
}
