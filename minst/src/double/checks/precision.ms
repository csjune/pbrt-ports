// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use std.native as mem

pub fn sample_tuple(sample: rec.CameraSample) -> bool {
    var unweighted = rec.zero_vec2f_f64_result()
    unweighted.a = sample.lens
    let uv = vec.with_vec2f_f64_result_1(unweighted, sample.weight)
    let tagged = vec.with_f64_i64_result_1(rec.zero_f64_i64_result(), 4294967297)
    let point = vec.with_vec3f_vec2f_f64_result_1(rec.zero_vec3f_vec2f_f64_result(), uv.a)
    let result = vec.with_vec3f_vec2f_f64_result_2(point, uv.b)
    var channels = rec.zero_f64_f64_f64_result()
    channels.a = result.b.x
    channels.b = result.b.y
    channels.c = result.c
    let rgb = image_io.rgb_to_vec3(channels)
    return unweighted.b == 0.0 && point.c == 0.0 && result.a.z == 0.0 && tagged.a == 0.0 && tagged.b == 4294967297 &&
    rgb.x == 0.875 && rgb.y == 0.125 && rgb.z == 0.25
}

pub fn ordered_masks() -> bool {
    // Signed zero compares equal. NaN is neither ordered equal nor ordered unequal.
    let nan = mem.f64_from_bits(0x7ff8000000000001)
    let a = rec.F64x8 { lane0: -0.0, lane1: 1.0, lane2: -3.0, lane3: nan, lane4: 2.0, lane5: 0.0, lane6: 1.0, lane7: 4.0 }
    let b = rec.F64x8 { lane0: 0.0, lane1: 2.0, lane2: -3.0, lane3: 1.0, lane4: nan, lane5: -2.0, lane6: 0.0, lane7: 4.0 }
    let eq = vec.oeq_f64x8_to_flagx8(a, b)
    let ne = vec.one_f64x8_to_flagx8(a, b)
    let x = rec.F64x2 { x: a.lane0, y: a.lane1 }
    let y = rec.F64x2 { x: b.lane0, y: b.lane1 }
    let le = vec.ole_f64x2_to_flagx2(x, y)
    let ge = vec.oge_f64x2_to_flagx2(x, y)
    return le.x && le.y && ge.x && !ge.y && vec.pack_flagx8(eq) == 0x85 && vec.pack_flagx8(ne) == 0x62
}

fn numeric_arrays() -> bool {
    let p = mem.stack(96, 16)
    var a = rec.zero_f64_array6()
    a.item0 = -2.0
    a.item3 = 0.375
    a.item5 = 16.0
    codec.write_f64_array6(p, a)
    a.item0 = 0.125
    a.item5 = 32.0
    codec.write_f64_array6(p + 48, a)
    let full = codec.read_f64_array12(p)
    let middle = codec.read_f64_array6(p + 24)
    let boundary = codec.read_f64_array8(p + 32)
    return full.item0 == -2.0 && full.item3 == 0.375 && full.item5 == 16.0 && full.item6 == 0.125 && full.item11 == 32.0 &&
    middle.item0 == 0.375 && middle.item1 == 0.0 && middle.item2 == 16.0 && middle.item3 == 0.125 && middle.item5 == 0.0 &&
    boundary.item1 == 16.0 && boundary.item2 == 0.125 && boundary.item7 == 32.0
}

fn wide_keys() -> bool {
    // Bits 63 and 64 are adjacent in the key, but in different words.
    let p = mem.stack(32, 8)
    mem.fill(p, 165, 32)
    let one = rec.WideKey { lo: 1, hi: 0 }
    let bits = rec.WideKey { lo: 63, hi: 0 }
    let edge = vec.shl_key(one, bits)
    let carry = vec.shl_key(edge, one)
    let top = vec.shl_key(carry, bits)
    let key = vec.or_key(vec.or_key(edge, carry), top)
    codec.write_wide_key(p + 8, key)
    if mem.load_u8(p + 7) != 165 || mem.load_u8(p + 24) != 165 ||
    mem.load_i64(p + 8) != -9223372036854775808 || mem.load_i64(p + 16) != -9223372036854775807 { return false }
    let saved = codec.read_wide_key(p + 8)
    let parts = vec.and_key(saved, vec.or_key(edge, carry))
    let down = vec.lshr_key(saved, bits)
    let zero = rec.zero_wide_key()
    let lower = vec.umin_key(carry, edge)
    let upper = vec.umax_key(edge, top)
    return edge.hi == 0 && carry.hi == 1 && carry.lo == 0 && top.lo == 0 &&
    parts.lo == edge.lo && parts.hi == 1 && down.lo == 3 && down.hi == 1 &&
    vec.greater_key(edge, one) && vec.greater_key(one, zero) && !vec.greater_key(saved, saved) &&
    lower.lo == edge.lo && lower.hi == 0 && upper.lo == 0 && upper.hi == -9223372036854775808
}

fn mixed_widths() -> bool {
    let p = mem.stack(24, 8)
    var color = rec.zero_f32x3()
    color.y = mem.f32_from_bits(0x3f800001)
    color.z = -0.5
    codec.write_f64x3(p, vec.fpext_f32x3_to_f64x3(color))
    let read = codec.read_vec3f(p)
    if read.x != 0.0 || read.y != 1.00000011920928955078125 || read.z != -0.5 { return false }
    let value = rec.F32x4 { x: 1.75, y: -2.875, z: mem.f32_from_bits(0x7fc12345), w: -0.0 }
    let zero = rec.zero_f32x4()
    let positive = vec.oge_f32x4_to_flagx4(value, zero)
    let unordered = vec.uno_f32x4_to_flagx4(value, zero)
    let fixed = vec.select_f32x4(unordered, zero, value)
    let delta = vec.fsub_f32x4(fixed, rec.F32x4 { x: 0.5, y: -0.5, z: 0.25, w: -0.25 })
    let scale = vec.fmul_f32x4(delta, rec.F32x4 { x: 2.0, y: 2.0, z: -8.0, w: 5.0 })
    let ints = vec.fptosi_f32x4_to_i32x4(scale)
    let wide = vec.fpext_f32x4_to_f64x4(scale)
    return vec.pack_flagx4(positive) == 9 && vec.pack_flagx4(unordered) == 4 &&
    ints.x == 2 && ints.y == -4 && ints.z == 2 && ints.w == 1 &&
    wide.x == 2.5 && wide.y == -4.75 && wide.z == 2.0 && wide.w == 1.25
}

fn grid_records() -> bool {
    let medium = mem.stack(layout.PBRT_MEDIUM_SIZE, 32)
    let p = mem.stack(40, 8)
    var grid = rec.zero_pbrt_medium()
    grid.nx = 32
    grid.ny = 8
    grid.nz = 4
    grid.g = -0.125
    grid.sigma_scale = 1.0000000000000002
    grid.sigma_s_grid = p
    grid.rgb_spaces.item2 = p + 24
    grid.sigma_a_table = p + 32
    codec.write_pbrt_medium(medium, grid)
    let read = codec.read_pbrt_medium(medium)
    if read.nx != 32 || read.ny != 8 || read.nz != 4 || read.g != -0.125 ||
    read.sigma_scale != 1.0000000000000002 || read.sigma_s_grid != p ||
    read.rgb_spaces.item2 != p + 24 || read.sigma_a_table != p + 32 || read.sigma_s_table != 0 { return false }
    mem.store_i32(p, 32)
    mem.store_i32(p + 4, 8)
    mem.store_usize(p + 8, medium)
    mem.store_usize(p + 16, read.sigma_s_grid)
    mem.store_usize(p + 24, read.rgb_spaces.item2)
    mem.store_usize(p + 32, read.sigma_a_table)
    let result = codec.read_i32_i32_addr_addr_addr_addr_result(p)
    return result.part0 == 32 && result.part1 == 8 && result.part2 == medium && result.part3 == p &&
    result.part4 == p + 24 && result.part5 == p + 32 && mem.load_usize(medium + layout.PBRT_MEDIUM_SIGMA_A_TABLE) == p + 32
}

pub fn run() {
    ffi.lml_test_record(mem.literal("abi/numeric_arrays"), numeric_arrays() as i32)
    ffi.lml_test_record(mem.literal("abi/wide_keys"), wide_keys() as i32)
    ffi.lml_test_record(mem.literal("abi/mixed_widths"), mixed_widths() as i32)
    ffi.lml_test_record(mem.literal("abi/grid_records"), grid_records() as i32)
}
