use abi.calls as ffi
use abi.layout
use abi.records as rec
use std.native as mem
use tables.storage as data

// Encoders use a single-precision rational approximation in both builds.
// Apply the multiplier and round to an integer in the renderer's precision.
pub fn encode_srgb(v: f32) -> f32 {
    if !(v > 0.0 as f32) { return 0.0 as f32 }
    if v >= 1.0 as f32 { return 1.0 as f32 }
    if v <= (0.0031308 as f32) as f32 { return (12.92 as f32) as f32 * v }
    let x: f32 = ffi.sqrt_f32(v) as f32
    var p: f32 = ffi.fma_f32(x, -0.016202083165206348 as f32, 0.7551545191665577 as f32)
    p = ffi.fma_f32(x, p, 2.0041169284241644 as f32)
    p = ffi.fma_f32(x, p, 0.7642611304733891 as f32)
    p = ffi.fma_f32(x, p, 0.03453868659826638 as f32)
    p = ffi.fma_f32(x, p, -0.0016829072605308378 as f32)
    var q: f32 = x + 1.8970238036421054 as f32
    q = ffi.fma_f32(x, q, 0.6085338522168684 as f32)
    q = ffi.fma_f32(x, q, 0.03467195408529984 as f32)
    q = ffi.fma_f32(x, q, -0.00004375359692957097 as f32)
    q = ffi.fma_f32(x, q, 4.178892964897981e-7 as f32)
    return (p / q) as f32 * v
}

pub fn decode_srgb(x: f32) -> f32 {
    if x <= 0.04045 as f32 { return x * (1.0 as f32 / 12.92 as f32) }
    var p: f32 = ffi.fma_f32(x, -36.04572663838034 as f32, -47.46726633009393 as f32)
    p = ffi.fma_f32(x, p, -11.199318357635072 as f32)
    p = ffi.fma_f32(x, p, -0.7386328024653209 as f32)
    p = ffi.fma_f32(x, p, -0.0163933279112946 as f32)
    var q: f32 = x - 18.225745396846637 as f32
    q = ffi.fma_f32(x, q, -59.096406619244426 as f32)
    q = ffi.fma_f32(x, q, -19.140923959601675 as f32)
    q = ffi.fma_f32(x, q, -0.004261480793199332 as f32)
    return p / q * x
}

pub fn remap(x: i32, width: i32, wrap: i32) -> i32 {
    if (x >= 0) && (x < width) { return x }
    if wrap == 0 { return -1 }
    if wrap == 2 {
        let r: i32 = x % width
        return if r < 0 { r + width } else { r }
    }
    return if x < 0 { 0 } else { width - 1 }
}

pub fn decode(pixels: usize, index: usize, fmt: i32, lut: usize) -> f32 {
    if fmt == 2 { return mem.load_f32(pixels + index * 4) as f32 }
    if fmt == 1 {
        let h: i16 = mem.load_i16(pixels + index * 2)
        return ffi.lml_half_to_f32(h) as f32
    }
    let byte: u8 = mem.load_u8(pixels + index)
    if lut != 0 { return mem.load_f32(lut + byte as usize * 4) }
    return byte as f32 / 255.0 as f32
}

pub fn channel(img: usize, x: i32, y: i32, c: i32, wrap: i32, table: usize) -> f32 {
    if img == 0 { return 0.0 as f32 }
    let w: i32 = mem.load_i32(img)
    let h: i32 = mem.load_i32(img + layout.LML_IMAGE_HEIGHT)
    let nc: i32 = mem.load_i32(img + layout.LML_IMAGE_CHANNELS)
    let px: usize = mem.load_usize(img + layout.LML_IMAGE_PIXELS)
    if (c < 0) || (c >= nc) || (w < 1) || (h < 1) || (px == 0) { return 0.0 as f32 }
    // Octahedral environment maps use the same transfer function as textures.
    var ix: i32 = x
    var iy: i32 = y
    if wrap == 3 {
        if x < 0 || x >= w || y < 0 || y >= h {
            let xp = mem.stack(4, 4)
            let yp = mem.stack(4, 4)
            if ffi.lml_img_remap_coords(x, y, w, h, wrap, xp, yp) == 0 { return 0.0 as f32 }
            ix = mem.load_i32(xp)
            iy = mem.load_i32(yp)
        }
    } else {
        ix = remap(x, w, wrap)
        iy = remap(y, h, wrap)
    }
    if (ix < 0) || (iy < 0) { return 0.0 as f32 }
    let offset: usize = (iy as usize * w as usize + ix as usize) * nc as usize + c as usize
    let fmt: i32 = mem.load_i32(img + layout.LML_IMAGE_FORMAT)
    var lut: usize = table
    if (nc == 2 || nc == 4) && c == nc - 1 {
        lut = 0
    } else {
        if (lut == 0) && (mem.load_i32(img + layout.LML_IMAGE_ENCODING) == 1) {
            lut = data.scalar_srgb()
        }
    }
    return decode(px, offset, fmt, lut)
}

// A renderer-owned mip chain has a small trailer after the LML descriptors.
// Float anisotropy survives FP64 builds. Only custom gamma needs a private LUT.
pub fn metadata(mm: usize) -> usize {
    return mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS) + mem.load_i32(mm) as usize * layout.LML_IMAGE_SIZE
}

pub fn table(mm: usize) -> usize {
    return mem.load_usize(metadata(mm) + 8)
}

pub fn texel(img: usize, lut: usize, x: i32, y: i32, wrap: i32, scalar: bool) -> rec.F32x4 {
    let nc: i32 = mem.load_i32(img + layout.LML_IMAGE_CHANNELS)
    if scalar && (nc == 2 || nc == 4) {
        let alpha: f32 = channel(img, x, y, nc - 1, wrap, lut)
        return rec.F32x4 { x: alpha, y: alpha, z: alpha, w: 1.0 as f32 }
    }
    let r: f32 = channel(img, x, y, 0, wrap, lut)
    if nc < 3 { return rec.F32x4 { x: r, y: r, z: r, w: 1.0 as f32 } }
    let g: f32 = channel(img, x, y, 1, wrap, lut)
    let b: f32 = channel(img, x, y, 2, wrap, lut)
    if scalar {
        let mean: f32 = (r + g + b) / 3.0 as f32
        return rec.F32x4 { x: mean, y: mean, z: mean, w: 1.0 as f32 }
    }
    return rec.F32x4 { x: r, y: g, z: b, w: 1.0 as f32 }
}

fn mix4(a: f32, b: f32, c: f32, d: f32, w0: f32, w1: f32, w2: f32, w3: f32) -> f32 {
    return ((w0 * a + w1 * b) + w2 * c) + w3 * d
}

pub fn bilerp(img: usize, lut: usize, s: f32, t: f32, wrap: i32, scalar: bool) -> rec.F32x4 {
    let u: f32 = s * mem.load_i32(img) as f32 - 0.5 as f32
    let v: f32 = t * mem.load_i32(img + layout.LML_IMAGE_HEIGHT) as f32 - 0.5 as f32
    if !(ffi.fabs_f32(u) < 2147483646.0 as f32 && ffi.fabs_f32(v) < 2147483646.0 as f32) {
        return rec.zero_f32x4()
    }
    let ix: i32 = ffi.floor_f32(u) as i32
    let iy: i32 = ffi.floor_f32(v) as i32
    let du: f32 = u - ix as f32
    let dv: f32 = v - iy as f32
    let w0: f32 = (1.0 as f32 - du) * (1.0 as f32 - dv)
    let w1: f32 = du * (1.0 as f32 - dv)
    let w2: f32 = (1.0 as f32 - du) * dv
    let w3: f32 = du * dv
    // RGB means follow per-channel interpolation. Point and EWA take a
    // separate mean at each tap, which has different rounding behavior.
    let mean: bool = scalar && (mem.load_i32(img + layout.LML_IMAGE_CHANNELS) == 3)
    let single: bool = scalar && !mean
    let a: rec.F32x4 = texel(img, lut, ix, iy, wrap, single)
    let b: rec.F32x4 = texel(img, lut, ix + 1, iy, wrap, single)
    let c: rec.F32x4 = texel(img, lut, ix, iy + 1, wrap, single)
    let d: rec.F32x4 = texel(img, lut, ix + 1, iy + 1, wrap, single)
    let r: f32 = mix4(a.x, b.x, c.x, d.x, w0, w1, w2, w3)
    let g: f32 = mix4(a.y, b.y, c.y, d.y, w0, w1, w2, w3)
    let blue: f32 = mix4(a.z, b.z, c.z, d.z, w0, w1, w2, w3)
    if mean {
        let f: f32 = (r + g + blue) / 3.0 as f32
        return rec.F32x4 { x: f, y: f, z: f, w: 1.0 as f32 }
    }
    return rec.F32x4 { x: r, y: g, z: blue, w: 1.0 as f32 }
}

pub fn blend(a: rec.F32x4, b: rec.F32x4, frac: f32) -> rec.F32x4 {
    let inv: f32 = 1.0 as f32 - frac
    return rec.F32x4 { x: inv * a.x + frac * b.x, y: inv * a.y + frac * b.y, z: inv * a.z + frac * b.z, w: 1.0 as f32 }
}

fn nearest(x: f32) -> i32 {
    let abs: f32 = ffi.fabs_f32(x)
    let base: f32 = ffi.floor_f32(abs)
    let rounded: i32 = base as i32 + ((abs - base) >= 0.5 as f32) as i32
    return if x < 0.0 as f32 { -rounded } else { rounded }
}

pub fn isotropic(mm: usize, s: f32, t: f32, sx: f32, tx: f32, sy: f32, ty: f32, scalar: bool) -> rec.F32x4 {
    let count: i32 = mem.load_i32(mm)
    let levels: usize = mem.load_usize(mm + layout.LML_MIP_MAP_LEVELS)
    let lut: usize = table(mm)
    let wrap: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_WRAP_MODE)
    let mode: i32 = mem.load_i32(mm + layout.LML_MIP_MAP_FILTER_MODE)
    let dx: f32 = ffi.maxnum_f32(ffi.fabs_f32(sx), ffi.fabs_f32(tx))
    let dy: f32 = ffi.maxnum_f32(ffi.fabs_f32(sy), ffi.fabs_f32(ty))
    let width: f32 = ffi.maxnum_f32(2.0 as f32 * ffi.maxnum_f32(dx, dy), 1e-8 as f32)
    let lod: f32 = (count - 1) as f32 + ffi.lml_logf(width) * 1.4426950408889634 as f32
    if lod >= (count - 1) as f32 {
        return texel(levels + (count - 1) as usize * layout.LML_IMAGE_SIZE, lut, 0, 0, wrap, scalar)
    }
    let index: i32 = if lod > 0.0 as f32 { lod as i32 } else { 0 }
    let img: usize = levels + index as usize * layout.LML_IMAGE_SIZE
    if mode == 0 {
        let u: f32 = s * mem.load_i32(img) as f32 - 0.5 as f32
        let v: f32 = t * mem.load_i32(img + layout.LML_IMAGE_HEIGHT) as f32 - 0.5 as f32
        if !(ffi.fabs_f32(u) < 2147483646.0 as f32 && ffi.fabs_f32(v) < 2147483646.0 as f32) {
            return rec.zero_f32x4()
        }
        return texel(img, lut, nearest(u), nearest(v), wrap, scalar)
    }
    let a: rec.F32x4 = bilerp(img, lut, s, t, wrap, scalar)
    if (mode == 1) || !(lod > 0.0 as f32) { return a }
    let b: rec.F32x4 = bilerp(img + layout.LML_IMAGE_SIZE, lut, s, t, wrap, scalar)
    return blend(a, b, lod - index as f32)
}
