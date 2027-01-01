// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.records as rec
use numeric.lanes as vec
use render.procedural
use std.native as mem

fn integer_lanes() -> bool {
    // Extract the four bytes with distinct shift counts. The high byte
    // of a negative value needs a logical right shift.
    let word = rec.I32x4 { x: 0x12345678, y: 0x12345678, z: 0x12345678, w: 0xfe345678 as i32 }
    let shifts = rec.I32x4 { x: 0, y: 8, z: 16, w: 24 }
    let shifted = vec.lshr_i32x4(word, shifts)
    if shifted.x != 0x12345678 || shifted.y != 0x123456 || shifted.z != 0x1234 || shifted.w != 0xfe {
        return false
    }
    let bytes = vec.and_i32x4(shifted, rec.I32x4 { x: 255, y: 255, z: 255, w: 255 })
    let packed = vec.shl_i32x4(bytes, shifts)
    if packed.x != 0x78 || packed.y != 0x5600 || packed.z != 0x340000 || packed.w != 0xfe000000 as i32 {
        return false
    }
    let bits = vec.or_i32x4(bytes, rec.I32x4 { x: 1, y: 8, z: 4, w: 0 })
    let sum = vec.add_i32x4(bits, rec.I32x4 { x: -122, y: -94, z: -51, w: -256 })
    if sum.x != -1 || sum.y != 0 || sum.z != 1 || sum.w != -2 {
        return false
    }
    let le = vec.sle_i32x4_to_flagx4(sum, rec.zero_i32x4())
    let ge = vec.sge_i32x4_to_flagx4(sum, rec.zero_i32x4())
    let enabled = vec.with_flagx4_0(ge, true)
    return le.x && le.y && !le.z && le.w && !ge.x && ge.y && ge.z && !ge.w &&
    enabled.x && enabled.y && enabled.z && !enabled.w
}

fn floating_lanes() -> bool {
    // Preserve a signed zero and a NaN payload through the bit cast.
    let bits = rec.I32x4 { x: 0x80000000 as i32, y: 0x3f800000, z: 0xc0200000 as i32, w: 0x7fc12345 }
    let value = vec.bitcast_i32x4_to_f32x4(bits)
    let roundtrip = vec.bitcast_f32x4_to_i32x4(value)
    let less = vec.ult_f32x4_to_flagx4(value, rec.zero_f32x4())
    if value.x != 0.0 || value.y != 1.0 || value.z != -2.5 || roundtrip.x != bits.x || roundtrip.w != bits.w ||
    less.x || less.y || !less.z || !less.w {
        return false
    }
    // The value in lane zero is not representable in binary32.
    let a = vec.with_f64x4_0(rec.zero_f64x4(), 1.0000000000000002)
    let b = vec.with_f64x4_2(a, -2.0)
    let c = vec.replace_f64x4(vec.replace_f64x4(b, 0.5, 1), 4.0, 3)
    let broadcast = vec.swizzle_f64x4_0_0_0_0(c, rec.zero_f64x4())
    let result = vec.fmul_f64x4(broadcast, c)
    return a.z == 0.0 && b.y == 0.0 && b.w == 0.0 &&
    result.x == 1.0000000000000004 && result.y == 0.5000000000000001 &&
    result.z == -2.0000000000000004 && result.w == 4.000000000000001
}

fn sample_values() -> bool {
    // Construction must leave each previous value intact. Bilerp uses the
    // first two components, independently of the four derivatives.
    let origin = rec.zero_image_coordinates()
    let p = vec.with_image_coordinates_1(vec.with_image_coordinates_0(origin, 0.25), 0.75)
    let dx = vec.with_image_coordinates_3(vec.with_image_coordinates_2(p, -1.0), 2.0)
    let d = vec.with_image_coordinates_5(vec.with_image_coordinates_4(dx, 3.0), -4.0)
    let weights = procedural.bilerp_weights(d)
    if origin.u != 0.0 || origin.v != 0.0 || p.dudx != 0.0 || p.dvdx != 0.0 || dx.dudy != 0.0 || dx.dvdy != 0.0 ||
    d.dudx != -1.0 || d.dvdx != 2.0 || d.dudy != 3.0 || d.dvdy != -4.0 ||
    weights.x != 0.1875 || weights.y != 0.0625 || weights.z != 0.5625 || weights.w != 0.1875 {
        return false
    }
    let empty = rec.zero_realistic_camera_wi_sample()
    let a = vec.with_realistic_camera_wi_sample_0(empty, 2.0)
    let b = vec.with_realistic_camera_wi_sample_1(a, rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 })
    let c = vec.with_realistic_camera_wi_sample_2(b, 0.25)
    let lens = vec.with_realistic_camera_wi_sample_3(c, rec.Vec3f { x: 0.125, y: -0.25, z: 0.5 })
    let raster = vec.with_realistic_camera_wi_sample_4(lens, rec.Vec2f { x: 12.0, y: 34.0 })
    let sample = vec.with_realistic_camera_wi_sample_5(raster, 1)
    return empty.we == 0.0 && a.wi.z == 0.0 && b.pdf == 0.0 && c.p_lens.x == 0.0 && lens.p_raster.y == 0.0 && raster.valid == 0 &&
    sample.we == 2.0 && sample.pdf == 0.25 && sample.valid == 1 &&
    sample.wi.x == 0.0 && sample.wi.y == 0.0 && sample.wi.z == -1.0 &&
    sample.p_lens.x == 0.125 && sample.p_lens.y == -0.25 && sample.p_lens.z == 0.5 &&
    sample.p_raster.x == 12.0 && sample.p_raster.y == 34.0
}

fn packed_storage() -> bool {
    // Put disjoint values at each end of every vector, then verify the
    // byte offsets directly. Keep sentinels around the packed 108 bytes.
    let data = mem.stack(128, 16)
    mem.fill(data, 165, 128)
    let base = data + 8
    var shorts = rec.zero_i16x8()
    shorts.lane0 = -32768
    shorts.lane7 = 32767
    codec.write_i16x8(base, shorts)
    var values = rec.zero_i32x8()
    for i in 0..8 {
        values = vec.replace_i32x8(values, 19 - 7 * i as i32, i as i32)
    }
    codec.write_i32x8(base + 16, values)
    var wide = rec.zero_i32x12()
    wide.lane0 = -9
    wide.lane6 = 13
    wide.lane11 = 0x12345678
    codec.write_i32x12(base + 48, wide)
    codec.write_f32x3(base + 96, rec.F32x3 { x: 0.5, y: -2.0, z: 7.0 })
    if mem.load_u8(base - 1) != 165 || mem.load_u8(base + 108) != 165 {
        return false
    }
    for i in 0..8 {
        let s = if i == 0 { -32768 } else if i == 7 { 32767 } else { 0 }
        if mem.load_i16(base + i as usize * 2) as i32 != s || mem.load_i32(base + 16 + i as usize * 4) != 19 - 7 * i as i32 {
            return false
        }
    }
    for i in 0..12 {
        let expected = if i == 0 { -9 } else if i == 6 { 13 } else if i == 11 { 0x12345678 } else { 0 }
        if mem.load_i32(base + 48 + i as usize * 4) != expected {
            return false
        }
    }
    return mem.load_f32(base + 96) == 0.5 && mem.load_f32(base + 100) == -2.0 && mem.load_f32(base + 104) == 7.0
}

pub fn run() {
    ffi.lml_test_record(mem.literal("math/integer_lanes"), integer_lanes() as i32)
    ffi.lml_test_record(mem.literal("math/floating_lanes"), floating_lanes() as i32)
    ffi.lml_test_record(mem.literal("abi/sample_values"), sample_values() as i32)
    ffi.lml_test_record(mem.literal("abi/packed_storage"), packed_storage() as i32)
}
