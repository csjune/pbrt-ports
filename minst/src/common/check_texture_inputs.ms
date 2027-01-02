// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use formats.pyramid
use formats.texture_io
use std.native as mem

// 2 x 2 linear RGBA16. At the last pixel, Paeth selects the upper left,
// above and left bytes for R, G and B respectively. Ignore alpha when
// computing the goniometric map. Its RGB means are 1/2, 5/12, 7/12, 1/4.
fn check_paeth() -> bool {
    let raw = mem.stack(96, 8)
    mem.store_u64(raw + 0, 0x0a1a0a0d474e5089 as u64)
    mem.store_u64(raw + 8, 0x524448490d000000 as u64)
    mem.store_u64(raw + 16, 0x0200000002000000 as u64)
    mem.store_u64(raw + 24, 0xd126220000000610 as u64)
    mem.store_u64(raw + 32, 0x4144492400000067 as u64)
    mem.store_u64(raw + 40, 0x001101c1059c7854 as u64)
    mem.store_u64(raw + 48, 0x6c306771b0040820 as u64)
    mem.store_u64(raw + 56, 0xddb4466e19bf3346 as u64)
    mem.store_u64(raw + 64, 0xb56e0ab6f1138c60 as u64)
    mem.store_u64(raw + 72, 0x2717fd0509f4b60f as u64)
    mem.store_u64(raw + 80, 0x4e454900000000ad as u64)
    mem.store_u64(raw + 88, 0x000000826042ae44 as u64)
    let img = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let name = mem.literal("paeth.png")
    if texture_io.decode(raw, 45, img, 1, 0, name) != 0 {
        ffi.lml_img_free(img)
        return false
    }
    if texture_io.decode(raw, 93, img, 1, 0, name) == 0 { return false }
    let src = codec.read_pbrt_image(img)
    var valid = src.width == 2 && src.height == 2 && src.channels == 4 && src.format == 1 &&
    mem.load_u64(src.pixels) == 0x3c0034003a003800 as u64 &&
    mem.load_u64(src.pixels + 8) == 0x3800380000003a00 as u64 &&
    mem.load_u64(src.pixels + 16) == 0x00003c0038003400 as u64 &&
    mem.load_u64(src.pixels + 24) == 0x3400340000003800 as u64
    if valid {
        pyramid.goniometric_map(img)
        let gray = codec.read_pbrt_image(img)
        valid = gray.channels == 1 && gray.bytes == 8 && mem.load_u64(gray.pixels) == 0x340038ab36ab3800 as u64
    }
    ffi.lml_img_free(img)
    return valid
}

// A top-right RLE TGA with 16-bit palette indices 257 and 258. The
// 5-bit RGB triples (31,16,1) and (4,28,22) expand to (255,132,8)
// and (33,231,181). The first color is repeated twice.
fn check_palette() -> bool {
    let raw = mem.stack(32, 8)
    mem.store_u64(raw + 0, 0x1000020101090100 as u64)
    mem.store_u64(raw + 8, 0x0001000300000000 as u64)
    mem.store_u64(raw + 16, 0x018113967e013010 as u64)
    mem.store_u64(raw + 24, 0x0000000001020001 as u64)
    let img = mem.stack(layout.LML_IMAGE_SIZE, 8)
    let name = mem.literal("palette.tga")
    mem.store_u8(raw + 26, 0)
    if texture_io.decode(raw, 28, img, 0, 0, name) != 0 {
        ffi.lml_img_free(img)
        return false
    }
    mem.store_u8(raw + 26, 3)
    if texture_io.decode(raw, 28, img, 0, 0, name) != 0 {
        ffi.lml_img_free(img)
        return false
    }
    mem.store_u8(raw + 26, 2)
    if texture_io.decode(raw, 28, img, 0, 0, name) == 0 { return false }
    let src = codec.read_pbrt_image(img)
    let valid = src.width == 3 && src.height == 1 && src.channels == 3 && src.format == 0 &&
    mem.load_u64(src.pixels) == 0x84ff0884ffb5e721 as u64 && mem.load_u8(src.pixels + 8) == 8
    ffi.lml_img_free(img)
    return valid
}

pub fn run() {
    ffi.lml_test_record(mem.literal("texture/png16_paeth_gonio"), check_paeth() as i32)
    ffi.lml_test_record(mem.literal("texture/tga_palette16"), check_palette() as i32)
}
