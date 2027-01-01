use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.ewa
use formats.image
use formats.pyramid
use formats.texture
use formats.texture_io
use std.native as mem
use tables.storage

// Reference bits come from CPU MIPMap::Filter on the same raw pixel grids.
fn check_resize(vertical: bool) -> bool {
    let src: usize = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let w: i32 = if vertical { 2 } else { 3 }
    let h: i32 = if vertical { 3 } else { 2 }
    if ffi.lml_img_init(src, w, h, 1, 2, 0) == 0 { return false }
    let px: usize = mem.load_usize(src + layout.LML_IMAGE_PIXELS)
    mem.store_f32(px, 0.25 as f32)
    mem.store_f32(px + 4, 0.75 as f32)
    mem.store_f32(px + 8, 0.5 as f32)
    mem.store_f32(px + 12, 1.0 as f32)
    mem.store_f32(px + 16, 0.0 as f32)
    mem.store_f32(px + 20, 0.125 as f32)
    let made: i32 = pyramid.build(mm, src, 2, 0, 8.0 as f64, 0.0 as f64, false)
    ffi.lml_img_free(src)
    if made == 0 { return false }
    let z: f64 = 0.0
    let v: f64 = image.mipmap_lookup_scalar(mm, 0.125 as f64, 0.125 as f64, z, z, z, z)
    image.mipmap_free(mm)
    let expected: u64 = if vertical { 0x3fcac6e960000000 as u64 } else { 0x3fcf0f76c0000000 as u64 }
    return mem.f64_bits(v) == expected
}

fn check_rgba() -> bool {
    let src: usize = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    if ffi.lml_img_init(src, 2, 2, 4, 0, 1) == 0 { return false }
    let px: usize = mem.load_usize(src + layout.LML_IMAGE_PIXELS)
    // (21,141,202,68), (106,15,238,255), (255,128,0,123), (35,56,76,197)
    mem.store_u64(px + 0, 0xffee0f6a44ca8d15 as u64)
    mem.store_u64(px + 8, 0xc54c38237b0080ff as u64)
    let z: f64 = 0.0
    var success: bool = false
    if pyramid.build(mm, src, 0, 3, 8.0 as f64, z, false) != 0 {
        let gray: f64 = image.mipmap_lookup_scalar(mm, 0.3125 as f64, 0.75 as f64, 0.5 as f64, 0.125 as f64, 0.03125 as f64, 0.0625 as f64)
        let rgb: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.3125 as f64, 0.75 as f64, 0.5 as f64, 0.125 as f64, 0.03125 as f64, 0.0625 as f64)
        let last: f64 = image.mipmap_lookup_scalar(mm, 0.0625 as f64, 0.9375 as f64, 1.25 as f64, z, z, 1.25 as f64)
        success = (mem.f64_bits(gray) == 0x3fe001b00d27b6a8) && (mem.f64_bits(rgb.x) == 0x3fe4aeab55898802)
        success = success && mem.f64_bits(last) == 0x3fd451c1d9a279b2
        image.mipmap_free(mm)
        // Explicit EWA overrides the nearest filter on the same image.
        if pyramid.build(mm, src, 0, 0, 8.0, z, false) != 0 {
            let nearest = image.mipmap_lookup_rgb(mm, 0.3125, 0.75, 0.5, 0.125, 0.03125, 0.0625)
            let forced = ewa.evaluate(mm, 0.3125, 0.75, 0.5, 0.125, 0.03125, 0.0625, false)
            success = success && nearest.x != rgb.x && forced.x == rgb.x
            image.mipmap_free(mm)
        } else { success = false }
    }
    let gamma: f64 = texture_io.gamma_value(mem.literal("gamma 2.2"))
    if pyramid.build(mm, src, 1, 0, 8.0 as f64, gamma, false) != 0 {
        let a: f64 = image.mipmap_lookup_scalar(mm, 0.25 as f64, 0.25 as f64, z, z, z, z)
        let color: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.25 as f64, 0.25 as f64, z, z, z, z)
        success = success && mem.f64_bits(a) == 0x3fd1111111111111
        success = success && mem.f64_bits(color.x) == 0x3f70dc1fe000cb2e
        image.mipmap_free(mm)
    } else { success = false }
    mem.store_i32(src + layout.LML_IMAGE_ENCODING, 0)
    mem.store_u8(px + 3, 255)
    mem.store_u8(px + 11, 255)
    mem.store_u8(px + 15, 255)
    if pyramid.build(mm, src, 1, 0, 8.0 as f64, z, false) != 0 {
        let mean: f64 = image.mipmap_lookup_scalar(mm, 0.25 as f64, 0.25 as f64, z, z, z, z)
        success = success && mem.f64_bits(mean) == 0x3fde73c91e73c91f
        image.mipmap_free(mm)
    } else { success = false }
    ffi.lml_img_free(src)
    return success
}

fn check_png() -> bool {
    // Gray 4029 crosses a half-rounding boundary. Alpha 65534 becomes
    // exactly 1 in half storage but must still select the alpha channel.
    let raw: usize = mem.stack(72, 8)
    mem.store_u64(raw + 0, 0x0a1a0a0d474e5089 as u64)
    mem.store_u64(raw + 8, 0x524448490d000000 as u64)
    mem.store_u64(raw + 16, 0x0100000001000000 as u64)
    mem.store_u64(raw + 24, 0xd08ce50000000410 as u64)
    mem.store_u64(raw + 32, 0x4144490d00000041 as u64)
    mem.store_u64(raw + 40, 0xfffbdfe0639c7854 as u64)
    mem.store_u64(raw + 48, 0xa911ca027405001f as u64)
    mem.store_u64(raw + 56, 0x454900000000ded6 as u64)
    mem.store_u64(raw + 64, 0x0000826042ae444e as u64)
    let src: usize = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let opts: usize = mem.stack(16, 8)
    mem.fill(opts, 0, 16)
    if texture_io.decode(raw, 70, src, 0, opts, mem.literal("near.png")) == 0 { return false }
    let keep: bool = mem.load_i32(opts + 8) != 0
    let made: i32 = pyramid.build(mm, src, 1, 0, 8.0 as f64, 0.0 as f64, keep)
    ffi.lml_img_free(src)
    if made == 0 { return false }
    let z: f64 = 0.0
    let v: f64 = image.mipmap_lookup_scalar(mm, 0.25 as f64, 0.25 as f64, z, z, z, z)
    let c: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.25 as f64, 0.25 as f64, z, z, z, z)
    image.mipmap_free(mm)
    return keep && (v == 1.0 as f64) && (mem.f64_bits(c.x) == 0x3f74ac0000000000)
}

fn check_tga() -> bool {
    // RLE, top-right origin. Two repeated red pixels followed by one blue.
    let raw: usize = mem.stack(32, 8)
    mem.store_u64(raw + 0, 0x00000000000a0000 as u64)
    mem.store_u64(raw + 8, 0x0001000300000000 as u64)
    mem.store_u64(raw + 16, 0xff00ff0000813018 as u64)
    mem.store_u64(raw + 24, 0x0000000000000000 as u64)
    let src: usize = mem.stack(layout.LML_IMAGE_SIZE, 8)
    if texture_io.read_tga(raw, 25, src) != 0 {
        ffi.lml_img_free(src)
        return false
    }
    if texture_io.read_tga(raw, 26, src) == 0 { return false }
    let left: f64 = texture.channel(src, 0, 0, 2, 1, 0)
    let right: f64 = texture.channel(src, 2, 0, 0, 1, 0)
    ffi.lml_img_free(src)
    return left == 1.0 as f64 && right == 1.0 as f64
}

fn ramp_image(src: usize) -> bool {
    if ffi.lml_img_init(src, 2, 2, 1, 2, 0) == 0 { return false }
    let px = mem.load_usize(src + layout.LML_IMAGE_PIXELS)
    mem.store_f32(px, 0.0)
    mem.store_f32(px + 4, 1.0)
    mem.store_f32(px + 8, 0.0)
    mem.store_f32(px + 12, 1.0)
    return true
}

// Disabling image textures retains just the average level of this 2x2 ramp.
fn check_disabled_images() -> bool {
    let src = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let mm = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    if !ramp_image(src) { return false }
    let old = mem.load_i32(storage.disable_img_tex())
    image.set_disable_image_textures(1)
    let built = pyramid.build(mm, src, 1, 0, 8.0, 0.0, false)
    image.set_disable_image_textures(old)
    ffi.lml_img_free(src)
    if built == 0 { return false }
    let levels = mem.load_i32(mm)
    let left = image.mipmap_lookup_scalar(mm, 0.25, 0.25, 0.0, 0.0, 0.0, 0.0)
    let right = image.mipmap_lookup_scalar(mm, 0.75, 0.75, 0.0, 0.0, 0.0, 0.0)
    image.mipmap_free(mm)
    return levels == 1 && left == 0.5 && right == 0.5
}

// At zero footprint the requested bilinear filter still interpolates the
// first two texels. Forcing nearest would give zero at this location.
fn check_disabled_filter_mode() -> bool {
    let src = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let mm = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    if !ramp_image(src) { return false }
    let old = mem.load_i32(storage.disable_tex_filter())
    image.set_disable_texture_filtering(1)
    let built = pyramid.build(mm, src, 1, 1, 8.0, 0.0, false)
    image.set_disable_texture_filtering(old)
    ffi.lml_img_free(src)
    if built == 0 { return false }
    let v = image.mipmap_lookup_scalar(mm, 0.375, 0.25, 0.0, 0.0, 0.0, 0.0)
    image.mipmap_free(mm)
    return v == 0.25
}

pub fn test_texture() {
    let byte_value = (texture.encode_srgb(0.25) * 255.0 + 0.5) as i32
    ffi.lml_test_record(mem.literal("texture/srgb_gain"), (byte_value == 137) as i32)
    ffi.lml_test_record(mem.literal("texture/disabled_images"), check_disabled_images() as i32)
    ffi.lml_test_record(mem.literal("texture/disabled_filter_mode"), check_disabled_filter_mode() as i32)
    ffi.lml_test_record(mem.literal("texture/one_axis_resize"), (check_resize(false) && check_resize(true)) as i32)
    ffi.lml_test_record(mem.literal("texture/rgba_ewa_gamma"), check_rgba() as i32)
    ffi.lml_test_record(mem.literal("texture/png16_alpha"), check_png() as i32)
    ffi.lml_test_record(mem.literal("texture/tga_rle"), check_tga() as i32)
}
