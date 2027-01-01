use abi.layout
use abi.records as rec
use std.native as mem

// Field offsets describe packed scene buffers. Accesses can be unaligned.
pub fn read_addr_array3(address: usize) -> rec.AddrArray3 {
    return rec.AddrArray3 { item0: mem.load_usize(address), item1: mem.load_usize(address + 8), item2: mem.load_usize(address + 16) }
}

pub fn write_addr_array3(address: usize, value: rec.AddrArray3) {
    mem.store_usize(address, value.item0)
    mem.store_usize(address + 8, value.item1)
    mem.store_usize(address + 16, value.item2)
}

pub fn read_bdptvertex(address: usize) -> rec.BDPTVertex {
    return rec.BDPTVertex { kind: mem.load_i32(address), delta: mem.load_i32(address + 4), time: mem.load_f64(address + 8), ortho_area: mem.load_f64(address + 16), beta: read_f64x4(address + 32), pdf_forward: mem.load_f64(address + 64), pdf_reverse: mem.load_f64(address + 72), position: read_vec3f(address + 80), position_error: read_vec3f(address + 104), wo: read_vec3f(address + 128), geometric_normal: read_vec3f(address + 152), shading_normal: read_vec3f(address + 176), dpdu: read_vec3f(address + 200), uv: read_vec2f(address + 224), material_id: mem.load_i32(address + 240), light_id: mem.load_i32(address + 244), on_surface: mem.load_i32(address + 248), is_infinite: mem.load_i32(address + 252), regularize: mem.load_i32(address + 256), triangle: mem.load_i32(address + 260), texture_differentials: read_vertex_texture_diffs(address) }
}

pub fn write_bdptvertex(address: usize, value: rec.BDPTVertex) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.delta)
    mem.store_f64(address + 8, value.time)
    mem.store_f64(address + 16, value.ortho_area)
    write_f64x4(address + 32, value.beta)
    mem.store_f64(address + 64, value.pdf_forward)
    mem.store_f64(address + 72, value.pdf_reverse)
    write_vec3f(address + 80, value.position)
    write_vec3f(address + 104, value.position_error)
    write_vec3f(address + 128, value.wo)
    write_vec3f(address + 152, value.geometric_normal)
    write_vec3f(address + 176, value.shading_normal)
    write_vec3f(address + 200, value.dpdu)
    write_vec2f(address + 224, value.uv)
    mem.store_i32(address + 240, value.material_id)
    mem.store_i32(address + 244, value.light_id)
    mem.store_i32(address + 248, value.on_surface)
    mem.store_i32(address + 252, value.is_infinite)
    mem.store_i32(address + 256, value.regularize)
    mem.store_i32(address + 260, value.triangle)
    write_vertex_texture_diffs(address, value.texture_differentials)
}

pub fn read_bvhprim_ref(address: usize) -> rec.BVHPrimRef {
    return rec.BVHPrimRef { mesh_id: mem.load_i32(address), triangle_id: mem.load_i32(address + 4) }
}

pub fn write_bvhprim_ref(address: usize, value: rec.BVHPrimRef) {
    mem.store_i32(address, value.mesh_id)
    mem.store_i32(address + 4, value.triangle_id)
}

pub fn read_bilinear_patch_data(address: usize) -> rec.BilinearPatchData {
    return rec.BilinearPatchData { p00: read_vec3f(address), p01: read_vec3f(address + 24), p10: read_vec3f(address + 48), p11: read_vec3f(address + 72), n00: read_vec3f(address + 96), n01: read_vec3f(address + 120), n10: read_vec3f(address + 144), n11: read_vec3f(address + 168), uv00: read_vec2f(address + 192), uv01: read_vec2f(address + 208), uv10: read_vec2f(address + 224), uv11: read_vec2f(address + 240), has_normals: mem.load_i32(address + 256), has_uv: mem.load_i32(address + 260), distribution: mem.load_usize(address + 264) }
}

pub fn write_bilinear_patch_data(address: usize, value: rec.BilinearPatchData) {
    write_vec3f(address, value.p00)
    write_vec3f(address + 24, value.p01)
    write_vec3f(address + 48, value.p10)
    write_vec3f(address + 72, value.p11)
    write_vec3f(address + 96, value.n00)
    write_vec3f(address + 120, value.n01)
    write_vec3f(address + 144, value.n10)
    write_vec3f(address + 168, value.n11)
    write_vec2f(address + 192, value.uv00)
    write_vec2f(address + 208, value.uv01)
    write_vec2f(address + 224, value.uv10)
    write_vec2f(address + 240, value.uv11)
    mem.store_i32(address + 256, value.has_normals)
    mem.store_i32(address + 260, value.has_uv)
    mem.store_usize(address + 264, value.distribution)
}

pub fn read_bounds2f(address: usize) -> rec.Bounds2f {
    return rec.Bounds2f { x_min: mem.load_f64(address), y_min: mem.load_f64(address + 8), x_max: mem.load_f64(address + 16), y_max: mem.load_f64(address + 24) }
}

pub fn write_bounds2f(address: usize, value: rec.Bounds2f) {
    mem.store_f64(address, value.x_min)
    mem.store_f64(address + 8, value.y_min)
    mem.store_f64(address + 16, value.x_max)
    mem.store_f64(address + 24, value.y_max)
}

pub fn read_bounds3f(address: usize) -> rec.Bounds3f {
    return rec.Bounds3f { lo: read_vec3f(address), hi: read_vec3f(address + 24) }
}

pub fn write_bounds3f(address: usize, value: rec.Bounds3f) {
    write_vec3f(address, value.lo)
    write_vec3f(address + 24, value.hi)
}

pub fn read_bucket(address: usize) -> rec.Bucket {
    return rec.Bucket { sum: mem.load_f64(address), weight: mem.load_f64(address + 8), splat: mem.load_f64(address + 16) }
}

pub fn write_bucket(address: usize, value: rec.Bucket) {
    mem.store_f64(address, value.sum)
    mem.store_f64(address + 8, value.weight)
    mem.store_f64(address + 16, value.splat)
}

pub fn read_byte_array13(address: usize) -> rec.ByteArray13 {
    return rec.ByteArray13 { item0: mem.load_u8(address), item1: mem.load_u8(address + 1), item2: mem.load_u8(address + 2), item3: mem.load_u8(address + 3), item4: mem.load_u8(address + 4), item5: mem.load_u8(address + 5), item6: mem.load_u8(address + 6), item7: mem.load_u8(address + 7), item8: mem.load_u8(address + 8), item9: mem.load_u8(address + 9), item10: mem.load_u8(address + 10), item11: mem.load_u8(address + 11), item12: mem.load_u8(address + 12) }
}

pub fn write_byte_array13(address: usize, value: rec.ByteArray13) {
    mem.store_u8(address, value.item0)
    mem.store_u8(address + 1, value.item1)
    mem.store_u8(address + 2, value.item2)
    mem.store_u8(address + 3, value.item3)
    mem.store_u8(address + 4, value.item4)
    mem.store_u8(address + 5, value.item5)
    mem.store_u8(address + 6, value.item6)
    mem.store_u8(address + 7, value.item7)
    mem.store_u8(address + 8, value.item8)
    mem.store_u8(address + 9, value.item9)
    mem.store_u8(address + 10, value.item10)
    mem.store_u8(address + 11, value.item11)
    mem.store_u8(address + 12, value.item12)
}

pub fn read_byte_array16(address: usize) -> rec.ByteArray16 {
    return rec.ByteArray16 { item0: mem.load_u8(address), item1: mem.load_u8(address + 1), item2: mem.load_u8(address + 2), item3: mem.load_u8(address + 3), item4: mem.load_u8(address + 4), item5: mem.load_u8(address + 5), item6: mem.load_u8(address + 6), item7: mem.load_u8(address + 7), item8: mem.load_u8(address + 8), item9: mem.load_u8(address + 9), item10: mem.load_u8(address + 10), item11: mem.load_u8(address + 11), item12: mem.load_u8(address + 12), item13: mem.load_u8(address + 13), item14: mem.load_u8(address + 14), item15: mem.load_u8(address + 15) }
}

pub fn write_byte_array16(address: usize, value: rec.ByteArray16) {
    mem.store_u8(address, value.item0)
    mem.store_u8(address + 1, value.item1)
    mem.store_u8(address + 2, value.item2)
    mem.store_u8(address + 3, value.item3)
    mem.store_u8(address + 4, value.item4)
    mem.store_u8(address + 5, value.item5)
    mem.store_u8(address + 6, value.item6)
    mem.store_u8(address + 7, value.item7)
    mem.store_u8(address + 8, value.item8)
    mem.store_u8(address + 9, value.item9)
    mem.store_u8(address + 10, value.item10)
    mem.store_u8(address + 11, value.item11)
    mem.store_u8(address + 12, value.item12)
    mem.store_u8(address + 13, value.item13)
    mem.store_u8(address + 14, value.item14)
    mem.store_u8(address + 15, value.item15)
}

pub fn read_byte_array4(address: usize) -> rec.ByteArray4 {
    return rec.ByteArray4 { item0: mem.load_u8(address), item1: mem.load_u8(address + 1), item2: mem.load_u8(address + 2), item3: mem.load_u8(address + 3) }
}

pub fn write_byte_array4(address: usize, value: rec.ByteArray4) {
    mem.store_u8(address, value.item0)
    mem.store_u8(address + 1, value.item1)
    mem.store_u8(address + 2, value.item2)
    mem.store_u8(address + 3, value.item3)
}

pub fn read_byte_array64(address: usize) -> rec.ByteArray64 {
    return rec.ByteArray64 { item0: mem.load_u8(address), item1: mem.load_u8(address + 1), item2: mem.load_u8(address + 2), item3: mem.load_u8(address + 3), item4: mem.load_u8(address + 4), item5: mem.load_u8(address + 5), item6: mem.load_u8(address + 6), item7: mem.load_u8(address + 7), item8: mem.load_u8(address + 8), item9: mem.load_u8(address + 9), item10: mem.load_u8(address + 10), item11: mem.load_u8(address + 11), item12: mem.load_u8(address + 12), item13: mem.load_u8(address + 13), item14: mem.load_u8(address + 14), item15: mem.load_u8(address + 15), item16: mem.load_u8(address + 16), item17: mem.load_u8(address + 17), item18: mem.load_u8(address + 18), item19: mem.load_u8(address + 19), item20: mem.load_u8(address + 20), item21: mem.load_u8(address + 21), item22: mem.load_u8(address + 22), item23: mem.load_u8(address + 23), item24: mem.load_u8(address + 24), item25: mem.load_u8(address + 25), item26: mem.load_u8(address + 26), item27: mem.load_u8(address + 27), item28: mem.load_u8(address + 28), item29: mem.load_u8(address + 29), item30: mem.load_u8(address + 30), item31: mem.load_u8(address + 31), item32: mem.load_u8(address + 32), item33: mem.load_u8(address + 33), item34: mem.load_u8(address + 34), item35: mem.load_u8(address + 35), item36: mem.load_u8(address + 36), item37: mem.load_u8(address + 37), item38: mem.load_u8(address + 38), item39: mem.load_u8(address + 39), item40: mem.load_u8(address + 40), item41: mem.load_u8(address + 41), item42: mem.load_u8(address + 42), item43: mem.load_u8(address + 43), item44: mem.load_u8(address + 44), item45: mem.load_u8(address + 45), item46: mem.load_u8(address + 46), item47: mem.load_u8(address + 47), item48: mem.load_u8(address + 48), item49: mem.load_u8(address + 49), item50: mem.load_u8(address + 50), item51: mem.load_u8(address + 51), item52: mem.load_u8(address + 52), item53: mem.load_u8(address + 53), item54: mem.load_u8(address + 54), item55: mem.load_u8(address + 55), item56: mem.load_u8(address + 56), item57: mem.load_u8(address + 57), item58: mem.load_u8(address + 58), item59: mem.load_u8(address + 59), item60: mem.load_u8(address + 60), item61: mem.load_u8(address + 61), item62: mem.load_u8(address + 62), item63: mem.load_u8(address + 63) }
}

pub fn write_byte_array64(address: usize, value: rec.ByteArray64) {
    mem.store_u8(address, value.item0)
    mem.store_u8(address + 1, value.item1)
    mem.store_u8(address + 2, value.item2)
    mem.store_u8(address + 3, value.item3)
    mem.store_u8(address + 4, value.item4)
    mem.store_u8(address + 5, value.item5)
    mem.store_u8(address + 6, value.item6)
    mem.store_u8(address + 7, value.item7)
    mem.store_u8(address + 8, value.item8)
    mem.store_u8(address + 9, value.item9)
    mem.store_u8(address + 10, value.item10)
    mem.store_u8(address + 11, value.item11)
    mem.store_u8(address + 12, value.item12)
    mem.store_u8(address + 13, value.item13)
    mem.store_u8(address + 14, value.item14)
    mem.store_u8(address + 15, value.item15)
    mem.store_u8(address + 16, value.item16)
    mem.store_u8(address + 17, value.item17)
    mem.store_u8(address + 18, value.item18)
    mem.store_u8(address + 19, value.item19)
    mem.store_u8(address + 20, value.item20)
    mem.store_u8(address + 21, value.item21)
    mem.store_u8(address + 22, value.item22)
    mem.store_u8(address + 23, value.item23)
    mem.store_u8(address + 24, value.item24)
    mem.store_u8(address + 25, value.item25)
    mem.store_u8(address + 26, value.item26)
    mem.store_u8(address + 27, value.item27)
    mem.store_u8(address + 28, value.item28)
    mem.store_u8(address + 29, value.item29)
    mem.store_u8(address + 30, value.item30)
    mem.store_u8(address + 31, value.item31)
    mem.store_u8(address + 32, value.item32)
    mem.store_u8(address + 33, value.item33)
    mem.store_u8(address + 34, value.item34)
    mem.store_u8(address + 35, value.item35)
    mem.store_u8(address + 36, value.item36)
    mem.store_u8(address + 37, value.item37)
    mem.store_u8(address + 38, value.item38)
    mem.store_u8(address + 39, value.item39)
    mem.store_u8(address + 40, value.item40)
    mem.store_u8(address + 41, value.item41)
    mem.store_u8(address + 42, value.item42)
    mem.store_u8(address + 43, value.item43)
    mem.store_u8(address + 44, value.item44)
    mem.store_u8(address + 45, value.item45)
    mem.store_u8(address + 46, value.item46)
    mem.store_u8(address + 47, value.item47)
    mem.store_u8(address + 48, value.item48)
    mem.store_u8(address + 49, value.item49)
    mem.store_u8(address + 50, value.item50)
    mem.store_u8(address + 51, value.item51)
    mem.store_u8(address + 52, value.item52)
    mem.store_u8(address + 53, value.item53)
    mem.store_u8(address + 54, value.item54)
    mem.store_u8(address + 55, value.item55)
    mem.store_u8(address + 56, value.item56)
    mem.store_u8(address + 57, value.item57)
    mem.store_u8(address + 58, value.item58)
    mem.store_u8(address + 59, value.item59)
    mem.store_u8(address + 60, value.item60)
    mem.store_u8(address + 61, value.item61)
    mem.store_u8(address + 62, value.item62)
    mem.store_u8(address + 63, value.item63)
}

pub fn read_bytex8(address: usize) -> rec.Bytex8 {
    return rec.Bytex8 { lane0: mem.load_u8(address), lane1: mem.load_u8(address + 1), lane2: mem.load_u8(address + 2), lane3: mem.load_u8(address + 3), lane4: mem.load_u8(address + 4), lane5: mem.load_u8(address + 5), lane6: mem.load_u8(address + 6), lane7: mem.load_u8(address + 7) }
}

pub fn write_bytex8(address: usize, value: rec.Bytex8) {
    mem.store_u8(address, value.lane0)
    mem.store_u8(address + 1, value.lane1)
    mem.store_u8(address + 2, value.lane2)
    mem.store_u8(address + 3, value.lane3)
    mem.store_u8(address + 4, value.lane4)
    mem.store_u8(address + 5, value.lane5)
    mem.store_u8(address + 6, value.lane6)
    mem.store_u8(address + 7, value.lane7)
}

pub fn read_bytex8_array2(address: usize) -> rec.Bytex8Array2 {
    return rec.Bytex8Array2 { item0: read_bytex8(address), item1: read_bytex8(address + 8) }
}

pub fn write_bytex8_array2(address: usize, value: rec.Bytex8Array2) {
    write_bytex8(address, value.item0)
    write_bytex8(address + 8, value.item1)
}

pub fn read_f32_array8(address: usize) -> rec.F32Array8 {
    return rec.F32Array8 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4), item2: mem.load_f32(address + 8), item3: mem.load_f32(address + 12), item4: mem.load_f32(address + 16), item5: mem.load_f32(address + 20), item6: mem.load_f32(address + 24), item7: mem.load_f32(address + 28) }
}

pub fn write_f32_array8(address: usize, value: rec.F32Array8) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
    mem.store_f32(address + 8, value.item2)
    mem.store_f32(address + 12, value.item3)
    mem.store_f32(address + 16, value.item4)
    mem.store_f32(address + 20, value.item5)
    mem.store_f32(address + 24, value.item6)
    mem.store_f32(address + 28, value.item7)
}

pub fn read_f32x3(address: usize) -> rec.F32x3 {
    return rec.F32x3 { x: mem.load_f32(address), y: mem.load_f32(address + 4), z: mem.load_f32(address + 8) }
}

pub fn write_f32x3(address: usize, value: rec.F32x3) {
    mem.store_f32(address, value.x)
    mem.store_f32(address + 4, value.y)
    mem.store_f32(address + 8, value.z)
}

pub fn read_f64_array12(address: usize) -> rec.F64Array12 {
    return rec.F64Array12 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16), item3: mem.load_f64(address + 24), item4: mem.load_f64(address + 32), item5: mem.load_f64(address + 40), item6: mem.load_f64(address + 48), item7: mem.load_f64(address + 56), item8: mem.load_f64(address + 64), item9: mem.load_f64(address + 72), item10: mem.load_f64(address + 80), item11: mem.load_f64(address + 88) }
}

pub fn write_f64_array12(address: usize, value: rec.F64Array12) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
    mem.store_f64(address + 24, value.item3)
    mem.store_f64(address + 32, value.item4)
    mem.store_f64(address + 40, value.item5)
    mem.store_f64(address + 48, value.item6)
    mem.store_f64(address + 56, value.item7)
    mem.store_f64(address + 64, value.item8)
    mem.store_f64(address + 72, value.item9)
    mem.store_f64(address + 80, value.item10)
    mem.store_f64(address + 88, value.item11)
}

pub fn read_f64_array13(address: usize) -> rec.F64Array13 {
    return rec.F64Array13 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16), item3: mem.load_f64(address + 24), item4: mem.load_f64(address + 32), item5: mem.load_f64(address + 40), item6: mem.load_f64(address + 48), item7: mem.load_f64(address + 56), item8: mem.load_f64(address + 64), item9: mem.load_f64(address + 72), item10: mem.load_f64(address + 80), item11: mem.load_f64(address + 88), item12: mem.load_f64(address + 96) }
}

pub fn write_f64_array13(address: usize, value: rec.F64Array13) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
    mem.store_f64(address + 24, value.item3)
    mem.store_f64(address + 32, value.item4)
    mem.store_f64(address + 40, value.item5)
    mem.store_f64(address + 48, value.item6)
    mem.store_f64(address + 56, value.item7)
    mem.store_f64(address + 64, value.item8)
    mem.store_f64(address + 72, value.item9)
    mem.store_f64(address + 80, value.item10)
    mem.store_f64(address + 88, value.item11)
    mem.store_f64(address + 96, value.item12)
}

pub fn read_f64_array3(address: usize) -> rec.F64Array3 {
    return rec.F64Array3 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16) }
}

pub fn write_f64_array3(address: usize, value: rec.F64Array3) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
}

pub fn read_f64_array4(address: usize) -> rec.F64Array4 {
    return rec.F64Array4 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16), item3: mem.load_f64(address + 24) }
}

pub fn write_f64_array4(address: usize, value: rec.F64Array4) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
    mem.store_f64(address + 24, value.item3)
}

pub fn read_f64_array6(address: usize) -> rec.F64Array6 {
    return rec.F64Array6 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16), item3: mem.load_f64(address + 24), item4: mem.load_f64(address + 32), item5: mem.load_f64(address + 40) }
}

pub fn write_f64_array6(address: usize, value: rec.F64Array6) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
    mem.store_f64(address + 24, value.item3)
    mem.store_f64(address + 32, value.item4)
    mem.store_f64(address + 40, value.item5)
}

pub fn read_f64_array8(address: usize) -> rec.F64Array8 {
    return rec.F64Array8 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16), item3: mem.load_f64(address + 24), item4: mem.load_f64(address + 32), item5: mem.load_f64(address + 40), item6: mem.load_f64(address + 48), item7: mem.load_f64(address + 56) }
}

pub fn write_f64_array8(address: usize, value: rec.F64Array8) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
    mem.store_f64(address + 24, value.item3)
    mem.store_f64(address + 32, value.item4)
    mem.store_f64(address + 40, value.item5)
    mem.store_f64(address + 48, value.item6)
    mem.store_f64(address + 56, value.item7)
}

pub fn read_f64_array9(address: usize) -> rec.F64Array9 {
    return rec.F64Array9 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16), item3: mem.load_f64(address + 24), item4: mem.load_f64(address + 32), item5: mem.load_f64(address + 40), item6: mem.load_f64(address + 48), item7: mem.load_f64(address + 56), item8: mem.load_f64(address + 64) }
}

pub fn write_f64_array9(address: usize, value: rec.F64Array9) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
    mem.store_f64(address + 24, value.item3)
    mem.store_f64(address + 32, value.item4)
    mem.store_f64(address + 40, value.item5)
    mem.store_f64(address + 48, value.item6)
    mem.store_f64(address + 56, value.item7)
    mem.store_f64(address + 64, value.item8)
}

pub fn read_f64x2(address: usize) -> rec.F64x2 {
    return rec.F64x2 { x: mem.load_f64(address), y: mem.load_f64(address + 8) }
}

pub fn write_f64x2(address: usize, value: rec.F64x2) {
    mem.store_f64(address, value.x)
    mem.store_f64(address + 8, value.y)
}

pub fn read_f64x3(address: usize) -> rec.F64x3 {
    return rec.F64x3 { x: mem.load_f64(address), y: mem.load_f64(address + 8), z: mem.load_f64(address + 16) }
}

pub fn write_f64x3(address: usize, value: rec.F64x3) {
    mem.store_f64(address, value.x)
    mem.store_f64(address + 8, value.y)
    mem.store_f64(address + 16, value.z)
}

pub fn read_f64x4(address: usize) -> rec.F64x4 {
    return rec.F64x4 { x: mem.load_f64(address), y: mem.load_f64(address + 8), z: mem.load_f64(address + 16), w: mem.load_f64(address + 24) }
}

pub fn write_f64x4(address: usize, value: rec.F64x4) {
    mem.store_f64(address, value.x)
    mem.store_f64(address + 8, value.y)
    mem.store_f64(address + 16, value.z)
    mem.store_f64(address + 24, value.w)
}

pub fn read_f64x4_array4(address: usize) -> rec.F64x4Array4 {
    return rec.F64x4Array4 { item0: read_f64x4(address), item1: read_f64x4(address + 32), item2: read_f64x4(address + 64), item3: read_f64x4(address + 96) }
}

pub fn write_f64x4_array4(address: usize, value: rec.F64x4Array4) {
    write_f64x4(address, value.item0)
    write_f64x4(address + 32, value.item1)
    write_f64x4(address + 64, value.item2)
    write_f64x4(address + 96, value.item3)
}

pub fn read_f64x8(address: usize) -> rec.F64x8 {
    return rec.F64x8 { lane0: mem.load_f64(address), lane1: mem.load_f64(address + 8), lane2: mem.load_f64(address + 16), lane3: mem.load_f64(address + 24), lane4: mem.load_f64(address + 32), lane5: mem.load_f64(address + 40), lane6: mem.load_f64(address + 48), lane7: mem.load_f64(address + 56) }
}

pub fn write_f64x8(address: usize, value: rec.F64x8) {
    mem.store_f64(address, value.lane0)
    mem.store_f64(address + 8, value.lane1)
    mem.store_f64(address + 16, value.lane2)
    mem.store_f64(address + 24, value.lane3)
    mem.store_f64(address + 32, value.lane4)
    mem.store_f64(address + 40, value.lane5)
    mem.store_f64(address + 48, value.lane6)
    mem.store_f64(address + 56, value.lane7)
}

pub fn read_film_options(address: usize) -> rec.FilmOptions {
    return rec.FilmOptions { white_balance: mem.load_f64(address), color_space: mem.load_usize(address + 8), n_buckets: mem.load_i32(address + 16), wavelength_min: mem.load_f64(address + 24), wavelength_max: mem.load_f64(address + 32) }
}

pub fn write_film_options(address: usize, value: rec.FilmOptions) {
    mem.store_f64(address, value.white_balance)
    mem.store_usize(address + 8, value.color_space)
    mem.store_i32(address + 16, value.n_buckets)
    mem.store_f64(address + 24, value.wavelength_min)
    mem.store_f64(address + 32, value.wavelength_max)
}

pub fn read_frame(address: usize) -> rec.Frame {
    return rec.Frame { x: read_vec3f(address), y: read_vec3f(address + 24), z: read_vec3f(address + 48) }
}

pub fn write_frame(address: usize, value: rec.Frame) {
    write_vec3f(address, value.x)
    write_vec3f(address + 24, value.y)
    write_vec3f(address + 48, value.z)
}

pub fn read_gpixel(address: usize) -> rec.GPixel {
    return rec.GPixel { weight: mem.load_f64(address), albedo: read_f64_array3(address + 8), geometry: read_f64_array13(address + 32), samples: mem.load_i64(address + 136), mean: read_f64_array3(address + 144), s: read_f64_array3(address + 168) }
}

pub fn write_gpixel(address: usize, value: rec.GPixel) {
    mem.store_f64(address, value.weight)
    write_f64_array3(address + 8, value.albedo)
    write_f64_array13(address + 32, value.geometry)
    mem.store_i64(address + 136, value.samples)
    write_f64_array3(address + 144, value.mean)
    write_f64_array3(address + 168, value.s)
}

pub fn read_i16_array8(address: usize) -> rec.I16Array8 {
    return rec.I16Array8 { item0: mem.load_i16(address), item1: mem.load_i16(address + 2), item2: mem.load_i16(address + 4), item3: mem.load_i16(address + 6), item4: mem.load_i16(address + 8), item5: mem.load_i16(address + 10), item6: mem.load_i16(address + 12), item7: mem.load_i16(address + 14) }
}

pub fn write_i16_array8(address: usize, value: rec.I16Array8) {
    mem.store_i16(address, value.item0)
    mem.store_i16(address + 2, value.item1)
    mem.store_i16(address + 4, value.item2)
    mem.store_i16(address + 6, value.item3)
    mem.store_i16(address + 8, value.item4)
    mem.store_i16(address + 10, value.item5)
    mem.store_i16(address + 12, value.item6)
    mem.store_i16(address + 14, value.item7)
}

pub fn read_i16x8(address: usize) -> rec.I16x8 {
    return rec.I16x8 { lane0: mem.load_i16(address), lane1: mem.load_i16(address + 2), lane2: mem.load_i16(address + 4), lane3: mem.load_i16(address + 6), lane4: mem.load_i16(address + 8), lane5: mem.load_i16(address + 10), lane6: mem.load_i16(address + 12), lane7: mem.load_i16(address + 14) }
}

pub fn write_i16x8(address: usize, value: rec.I16x8) {
    mem.store_i16(address, value.lane0)
    mem.store_i16(address + 2, value.lane1)
    mem.store_i16(address + 4, value.lane2)
    mem.store_i16(address + 6, value.lane3)
    mem.store_i16(address + 8, value.lane4)
    mem.store_i16(address + 10, value.lane5)
    mem.store_i16(address + 12, value.lane6)
    mem.store_i16(address + 14, value.lane7)
}

pub fn read_i32_array3(address: usize) -> rec.I32Array3 {
    return rec.I32Array3 { item0: mem.load_i32(address), item1: mem.load_i32(address + 4), item2: mem.load_i32(address + 8) }
}

pub fn write_i32_array3(address: usize, value: rec.I32Array3) {
    mem.store_i32(address, value.item0)
    mem.store_i32(address + 4, value.item1)
    mem.store_i32(address + 8, value.item2)
}

pub fn read_i32_array4(address: usize) -> rec.I32Array4 {
    return rec.I32Array4 { item0: mem.load_i32(address), item1: mem.load_i32(address + 4), item2: mem.load_i32(address + 8), item3: mem.load_i32(address + 12) }
}

pub fn write_i32_array4(address: usize, value: rec.I32Array4) {
    mem.store_i32(address, value.item0)
    mem.store_i32(address + 4, value.item1)
    mem.store_i32(address + 8, value.item2)
    mem.store_i32(address + 12, value.item3)
}

pub fn read_i32_array6(address: usize) -> rec.I32Array6 {
    return rec.I32Array6 { item0: mem.load_i32(address), item1: mem.load_i32(address + 4), item2: mem.load_i32(address + 8), item3: mem.load_i32(address + 12), item4: mem.load_i32(address + 16), item5: mem.load_i32(address + 20) }
}

pub fn write_i32_array6(address: usize, value: rec.I32Array6) {
    mem.store_i32(address, value.item0)
    mem.store_i32(address + 4, value.item1)
    mem.store_i32(address + 8, value.item2)
    mem.store_i32(address + 12, value.item3)
    mem.store_i32(address + 16, value.item4)
    mem.store_i32(address + 20, value.item5)
}

pub fn read_i32_array8(address: usize) -> rec.I32Array8 {
    return rec.I32Array8 { item0: mem.load_i32(address), item1: mem.load_i32(address + 4), item2: mem.load_i32(address + 8), item3: mem.load_i32(address + 12), item4: mem.load_i32(address + 16), item5: mem.load_i32(address + 20), item6: mem.load_i32(address + 24), item7: mem.load_i32(address + 28) }
}

pub fn write_i32_array8(address: usize, value: rec.I32Array8) {
    mem.store_i32(address, value.item0)
    mem.store_i32(address + 4, value.item1)
    mem.store_i32(address + 8, value.item2)
    mem.store_i32(address + 12, value.item3)
    mem.store_i32(address + 16, value.item4)
    mem.store_i32(address + 20, value.item5)
    mem.store_i32(address + 24, value.item6)
    mem.store_i32(address + 28, value.item7)
}

pub fn read_i32_i32_addr_addr_addr_addr_result(address: usize) -> rec.I32I32AddrAddrAddrAddrResult {
    return rec.I32I32AddrAddrAddrAddrResult { part0: mem.load_i32(address), part1: mem.load_i32(address + 4), part2: mem.load_usize(address + 8), part3: mem.load_usize(address + 16), part4: mem.load_usize(address + 24), part5: mem.load_usize(address + 32) }
}

pub fn write_i32_i32_addr_addr_addr_addr_result(address: usize, value: rec.I32I32AddrAddrAddrAddrResult) {
    mem.store_i32(address, value.part0)
    mem.store_i32(address + 4, value.part1)
    mem.store_usize(address + 8, value.part2)
    mem.store_usize(address + 16, value.part3)
    mem.store_usize(address + 24, value.part4)
    mem.store_usize(address + 32, value.part5)
}

pub fn read_i32_i32_f64_result(address: usize) -> rec.I32I32F64Result {
    return rec.I32I32F64Result { a: mem.load_i32(address), b: mem.load_i32(address + 4), c: mem.load_f64(address + 8) }
}

pub fn write_i32_i32_f64_result(address: usize, value: rec.I32I32F64Result) {
    mem.store_i32(address, value.a)
    mem.store_i32(address + 4, value.b)
    mem.store_f64(address + 8, value.c)
}

pub fn read_i32_i32_f64_result_array2(address: usize) -> rec.I32I32F64ResultArray2 {
    return rec.I32I32F64ResultArray2 { item0: read_i32_i32_f64_result(address), item1: read_i32_i32_f64_result(address + 16) }
}

pub fn write_i32_i32_f64_result_array2(address: usize, value: rec.I32I32F64ResultArray2) {
    write_i32_i32_f64_result(address, value.item0)
    write_i32_i32_f64_result(address + 16, value.item1)
}

pub fn read_i32x12(address: usize) -> rec.I32x12 {
    return rec.I32x12 { lane0: mem.load_i32(address), lane1: mem.load_i32(address + 4), lane2: mem.load_i32(address + 8), lane3: mem.load_i32(address + 12), lane4: mem.load_i32(address + 16), lane5: mem.load_i32(address + 20), lane6: mem.load_i32(address + 24), lane7: mem.load_i32(address + 28), lane8: mem.load_i32(address + 32), lane9: mem.load_i32(address + 36), lane10: mem.load_i32(address + 40), lane11: mem.load_i32(address + 44) }
}

pub fn write_i32x12(address: usize, value: rec.I32x12) {
    mem.store_i32(address, value.lane0)
    mem.store_i32(address + 4, value.lane1)
    mem.store_i32(address + 8, value.lane2)
    mem.store_i32(address + 12, value.lane3)
    mem.store_i32(address + 16, value.lane4)
    mem.store_i32(address + 20, value.lane5)
    mem.store_i32(address + 24, value.lane6)
    mem.store_i32(address + 28, value.lane7)
    mem.store_i32(address + 32, value.lane8)
    mem.store_i32(address + 36, value.lane9)
    mem.store_i32(address + 40, value.lane10)
    mem.store_i32(address + 44, value.lane11)
}

pub fn read_i32x2(address: usize) -> rec.I32x2 {
    return rec.I32x2 { x: mem.load_i32(address), y: mem.load_i32(address + 4) }
}

pub fn write_i32x2(address: usize, value: rec.I32x2) {
    mem.store_i32(address, value.x)
    mem.store_i32(address + 4, value.y)
}

pub fn read_i32x4(address: usize) -> rec.I32x4 {
    return rec.I32x4 { x: mem.load_i32(address), y: mem.load_i32(address + 4), z: mem.load_i32(address + 8), w: mem.load_i32(address + 12) }
}

pub fn write_i32x4(address: usize, value: rec.I32x4) {
    mem.store_i32(address, value.x)
    mem.store_i32(address + 4, value.y)
    mem.store_i32(address + 8, value.z)
    mem.store_i32(address + 12, value.w)
}

pub fn read_i32x8(address: usize) -> rec.I32x8 {
    return rec.I32x8 { lane0: mem.load_i32(address), lane1: mem.load_i32(address + 4), lane2: mem.load_i32(address + 8), lane3: mem.load_i32(address + 12), lane4: mem.load_i32(address + 16), lane5: mem.load_i32(address + 20), lane6: mem.load_i32(address + 24), lane7: mem.load_i32(address + 28) }
}

pub fn write_i32x8(address: usize, value: rec.I32x8) {
    mem.store_i32(address, value.lane0)
    mem.store_i32(address + 4, value.lane1)
    mem.store_i32(address + 8, value.lane2)
    mem.store_i32(address + 12, value.lane3)
    mem.store_i32(address + 16, value.lane4)
    mem.store_i32(address + 20, value.lane5)
    mem.store_i32(address + 24, value.lane6)
    mem.store_i32(address + 28, value.lane7)
}

pub fn read_lbprim(address: usize) -> rec.LBPrim {
    return rec.LBPrim { index: mem.load_i32(address), bounds: read_light_bounds(address + 8) }
}

pub fn write_lbprim(address: usize, value: rec.LBPrim) {
    mem.store_i32(address, value.index)
    write_light_bounds(address + 8, value.bounds)
}

pub fn read_light_bounds(address: usize) -> rec.LightBounds {
    return rec.LightBounds { bounds: read_bounds3f(address), direction: read_vec3f(address + 48), flux: mem.load_f64(address + 72), cos_theta_o: mem.load_f64(address + 80), cos_theta_e: mem.load_f64(address + 88), two_sided: mem.load_i32(address + 96) }
}

pub fn write_light_bounds(address: usize, value: rec.LightBounds) {
    write_bounds3f(address, value.bounds)
    write_vec3f(address + 48, value.direction)
    mem.store_f64(address + 72, value.flux)
    mem.store_f64(address + 80, value.cos_theta_o)
    mem.store_f64(address + 88, value.cos_theta_e)
    mem.store_i32(address + 96, value.two_sided)
}

pub fn read_light_le_sample(address: usize) -> rec.LightLeSample {
    return rec.LightLeSample { radiance: read_f64x4(address), point: read_vec3f(address + 32), direction: read_vec3f(address + 56), normal: read_vec3f(address + 80), position_pdf: mem.load_f64(address + 104), direction_pdf: mem.load_f64(address + 112), has_normal: mem.load_i32(address + 120), valid: mem.load_i32(address + 124), position_error: read_vec3f(address + 128), uv: read_vec2f(address + 152) }
}

pub fn write_light_le_sample(address: usize, value: rec.LightLeSample) {
    write_f64x4(address, value.radiance)
    write_vec3f(address + 32, value.point)
    write_vec3f(address + 56, value.direction)
    write_vec3f(address + 80, value.normal)
    mem.store_f64(address + 104, value.position_pdf)
    mem.store_f64(address + 112, value.direction_pdf)
    mem.store_i32(address + 120, value.has_normal)
    mem.store_i32(address + 124, value.valid)
    write_vec3f(address + 128, value.position_error)
    write_vec2f(address + 152, value.uv)
}

pub fn read_linear_bvhnode(address: usize) -> rec.LinearBVHNode {
    return rec.LinearBVHNode { bounds: read_bounds3f(address), offset: mem.load_i32(address + 48), count: mem.load_i16(address + 52), axis: mem.load_u8(address + 54), flags: mem.load_u8(address + 55) }
}

pub fn write_linear_bvhnode(address: usize, value: rec.LinearBVHNode) {
    write_bounds3f(address, value.bounds)
    mem.store_i32(address + 48, value.offset)
    mem.store_i16(address + 52, value.count)
    mem.store_u8(address + 54, value.axis)
    mem.store_u8(address + 55, value.flags)
}

pub fn read_lml_exr_meta56(address: usize) -> rec.LmlExrMeta56 {
    return rec.LmlExrMeta56 { flags: mem.load_i32(address), full_resolution: mem.load_i32(address + 4), data_window: read_i32_array4(address + 8), display_window: read_i32_array4(address + 24), chromaticities: read_i32_array8(address + 40), render_time: mem.load_i32(address + 72), samples_per_pixel: mem.load_i32(address + 76), mse: mem.load_i32(address + 80) }
}

pub fn write_lml_exr_meta56(address: usize, value: rec.LmlExrMeta56) {
    mem.store_i32(address, value.flags)
    mem.store_i32(address + 4, value.full_resolution)
    write_i32_array4(address + 8, value.data_window)
    write_i32_array4(address + 24, value.display_window)
    write_i32_array8(address + 40, value.chromaticities)
    mem.store_i32(address + 72, value.render_time)
    mem.store_i32(address + 76, value.samples_per_pixel)
    mem.store_i32(address + 80, value.mse)
}

pub fn read_lml_exr_metadata(address: usize) -> rec.LmlExrMetadata {
    return rec.LmlExrMetadata { flags: mem.load_i32(address), full_resolution: mem.load_i32(address + 4), data_window: read_i32_array4(address + 8), display_window: read_i32_array4(address + 24), chromaticities: read_f32_array8(address + 40), render_time: mem.load_f32(address + 72), samples_per_pixel: mem.load_i32(address + 76), mse: mem.load_f32(address + 80) }
}

pub fn write_lml_exr_metadata(address: usize, value: rec.LmlExrMetadata) {
    mem.store_i32(address, value.flags)
    mem.store_i32(address + 4, value.full_resolution)
    write_i32_array4(address + 8, value.data_window)
    write_i32_array4(address + 24, value.display_window)
    write_f32_array8(address + 40, value.chromaticities)
    mem.store_f32(address + 72, value.render_time)
    mem.store_i32(address + 76, value.samples_per_pixel)
    mem.store_f32(address + 80, value.mse)
}

pub fn read_lml_image(address: usize) -> rec.LmlImage {
    return rec.LmlImage { width: mem.load_i32(address), height: mem.load_i32(address + 4), channels: mem.load_i32(address + 8), format: mem.load_i32(address + 12), encoding: mem.load_i32(address + 16), color_space: mem.load_i32(address + 20), pixels: mem.load_usize(address + 24), bytes: mem.load_i64(address + 32) }
}

pub fn write_lml_image(address: usize, value: rec.LmlImage) {
    mem.store_i32(address, value.width)
    mem.store_i32(address + 4, value.height)
    mem.store_i32(address + 8, value.channels)
    mem.store_i32(address + 12, value.format)
    mem.store_i32(address + 16, value.encoding)
    mem.store_i32(address + 20, value.color_space)
    mem.store_usize(address + 24, value.pixels)
    mem.store_i64(address + 32, value.bytes)
}

pub fn read_lml_mipmap(address: usize) -> rec.LmlMIPMap {
    return rec.LmlMIPMap { n_levels: mem.load_i32(address), wrap_mode: mem.load_i32(address + 4), filter_mode: mem.load_i32(address + 8), max_anisotropy: mem.load_f32(address + 12), levels: mem.load_usize(address + 16) }
}

pub fn write_lml_mipmap(address: usize, value: rec.LmlMIPMap) {
    mem.store_i32(address, value.n_levels)
    mem.store_i32(address + 4, value.wrap_mode)
    mem.store_i32(address + 8, value.filter_mode)
    mem.store_f32(address + 12, value.max_anisotropy)
    mem.store_usize(address + 16, value.levels)
}

pub fn read_lml_ply_tri_quad_mesh(address: usize) -> rec.LmlPlyTriQuadMesh {
    return rec.LmlPlyTriQuadMesh { n_vertices: mem.load_i32(address), cap_vertices: mem.load_i32(address + 4), positions: mem.load_usize(address + 8), normals: mem.load_usize(address + 16), uv: mem.load_usize(address + 24), n_triangles: mem.load_i32(address + 32), cap_triangles: mem.load_i32(address + 36), triangles: mem.load_usize(address + 40), n_quads: mem.load_i32(address + 48), cap_quads: mem.load_i32(address + 52), quads: mem.load_usize(address + 56), n_faces: mem.load_i32(address + 64), cap_faces: mem.load_i32(address + 68), faces: mem.load_usize(address + 72) }
}

pub fn write_lml_ply_tri_quad_mesh(address: usize, value: rec.LmlPlyTriQuadMesh) {
    mem.store_i32(address, value.n_vertices)
    mem.store_i32(address + 4, value.cap_vertices)
    mem.store_usize(address + 8, value.positions)
    mem.store_usize(address + 16, value.normals)
    mem.store_usize(address + 24, value.uv)
    mem.store_i32(address + 32, value.n_triangles)
    mem.store_i32(address + 36, value.cap_triangles)
    mem.store_usize(address + 40, value.triangles)
    mem.store_i32(address + 48, value.n_quads)
    mem.store_i32(address + 52, value.cap_quads)
    mem.store_usize(address + 56, value.quads)
    mem.store_i32(address + 64, value.n_faces)
    mem.store_i32(address + 68, value.cap_faces)
    mem.store_usize(address + 72, value.faces)
}

pub fn read_mbvh8_node(address: usize) -> rec.MBVH8Node {
    return rec.MBVH8Node { origin: read_f64_array3(address), valid_mask_f: mem.load_i64(address + 24), scale: read_f64_array3(address + 32), pad0: mem.load_i64(address + 56), qx: read_bytex8_array2(address + 64), qy: read_bytex8_array2(address + 80), qz: read_bytex8_array2(address + 96), child_idx: read_i32_array8(address + 112), child_meta: read_i16_array8(address + 144) }
}

pub fn write_mbvh8_node(address: usize, value: rec.MBVH8Node) {
    write_f64_array3(address, value.origin)
    mem.store_i64(address + 24, value.valid_mask_f)
    write_f64_array3(address + 32, value.scale)
    mem.store_i64(address + 56, value.pad0)
    write_bytex8_array2(address + 64, value.qx)
    write_bytex8_array2(address + 80, value.qy)
    write_bytex8_array2(address + 96, value.qz)
    write_i32_array8(address + 112, value.child_idx)
    write_i16_array8(address + 144, value.child_meta)
}

pub fn read_mbvh8_pack(address: usize) -> rec.MBVH8Pack {
    return rec.MBVH8Pack { raw_mbvh: mem.load_usize(address), mbvh_nodes: mem.load_usize(address + 8), n_mbvh: mem.load_i32(address + 16), n_tri8: mem.load_i32(address + 20), raw_tri8: mem.load_usize(address + 24), tri8_verts: mem.load_usize(address + 32), tri8_meta_base: mem.load_usize(address + 40), tri8_prims: mem.load_usize(address + 48), instances: mem.load_usize(address + 56), n_instances: mem.load_i32(address + 64), textures: mem.load_usize(address + 72), raw_hot_curves: mem.load_usize(address + 80), hot_curves: mem.load_usize(address + 88), n_hot_curves: mem.load_i32(address + 96), raw_alpha_verts: mem.load_usize(address + 104), alpha_verts: mem.load_usize(address + 112), alpha_meta_base: mem.load_usize(address + 120), alpha_lanes: mem.load_usize(address + 128), n_alpha_blks: mem.load_i32(address + 136), raw_hot_blps: mem.load_usize(address + 144), hot_blps: mem.load_usize(address + 152), n_hot_blps: mem.load_i32(address + 160), cap_flags: mem.load_i32(address + 164) }
}

pub fn write_mbvh8_pack(address: usize, value: rec.MBVH8Pack) {
    mem.store_usize(address, value.raw_mbvh)
    mem.store_usize(address + 8, value.mbvh_nodes)
    mem.store_i32(address + 16, value.n_mbvh)
    mem.store_i32(address + 20, value.n_tri8)
    mem.store_usize(address + 24, value.raw_tri8)
    mem.store_usize(address + 32, value.tri8_verts)
    mem.store_usize(address + 40, value.tri8_meta_base)
    mem.store_usize(address + 48, value.tri8_prims)
    mem.store_usize(address + 56, value.instances)
    mem.store_i32(address + 64, value.n_instances)
    mem.store_usize(address + 72, value.textures)
    mem.store_usize(address + 80, value.raw_hot_curves)
    mem.store_usize(address + 88, value.hot_curves)
    mem.store_i32(address + 96, value.n_hot_curves)
    mem.store_usize(address + 104, value.raw_alpha_verts)
    mem.store_usize(address + 112, value.alpha_verts)
    mem.store_usize(address + 120, value.alpha_meta_base)
    mem.store_usize(address + 128, value.alpha_lanes)
    mem.store_i32(address + 136, value.n_alpha_blks)
    mem.store_usize(address + 144, value.raw_hot_blps)
    mem.store_usize(address + 152, value.hot_blps)
    mem.store_i32(address + 160, value.n_hot_blps)
    mem.store_i32(address + 164, value.cap_flags)
}

pub fn read_mltbootstrap(address: usize) -> rec.MLTBootstrap {
    return rec.MLTBootstrap { weights: mem.load_usize(address), aliases: mem.load_usize(address + 8), count: mem.load_i32(address + 16) }
}

pub fn write_mltbootstrap(address: usize, value: rec.MLTBootstrap) {
    mem.store_usize(address, value.weights)
    mem.store_usize(address + 8, value.aliases)
    mem.store_i32(address + 16, value.count)
}

pub fn read_morton_prim(address: usize) -> rec.MortonPrim {
    return rec.MortonPrim { primitive: mem.load_i32(address), morton: mem.load_i32(address + 4), offset: mem.load_i32(address + 8), bounds: read_bounds3f(address + 16), centroid: read_vec3f(address + 64) }
}

pub fn write_morton_prim(address: usize, value: rec.MortonPrim) {
    mem.store_i32(address, value.primitive)
    mem.store_i32(address + 4, value.morton)
    mem.store_i32(address + 8, value.offset)
    write_bounds3f(address + 16, value.bounds)
    write_vec3f(address + 64, value.centroid)
}

pub fn read_pbrt_bvh(address: usize) -> rec.PbrtBVH {
    return rec.PbrtBVH { nodes: mem.load_usize(address), n_nodes: mem.load_i32(address + 8), prims: mem.load_usize(address + 16), n_prims: mem.load_i32(address + 24), meshes: mem.load_usize(address + 32), n_meshes: mem.load_i32(address + 40), world_bounds: read_bounds3f(address + 48), shapes: mem.load_usize(address + 96), n_shapes: mem.load_i32(address + 104), curves: mem.load_usize(address + 112), n_curves: mem.load_i32(address + 120), kdtree: mem.load_usize(address + 128) }
}

pub fn write_pbrt_bvh(address: usize, value: rec.PbrtBVH) {
    mem.store_usize(address, value.nodes)
    mem.store_i32(address + 8, value.n_nodes)
    mem.store_usize(address + 16, value.prims)
    mem.store_i32(address + 24, value.n_prims)
    mem.store_usize(address + 32, value.meshes)
    mem.store_i32(address + 40, value.n_meshes)
    write_bounds3f(address + 48, value.world_bounds)
    mem.store_usize(address + 96, value.shapes)
    mem.store_i32(address + 104, value.n_shapes)
    mem.store_usize(address + 112, value.curves)
    mem.store_i32(address + 120, value.n_curves)
    mem.store_usize(address + 128, value.kdtree)
}

pub fn read_pbrt_cam_min_diff(address: usize) -> rec.PbrtCamMinDiff {
    return rec.PbrtCamMinDiff { dx_position: read_vec3f(address), dy_position: read_vec3f(address + 24), dx_direction: read_vec3f(address + 48), dy_direction: read_vec3f(address + 72) }
}

pub fn write_pbrt_cam_min_diff(address: usize, value: rec.PbrtCamMinDiff) {
    write_vec3f(address, value.dx_position)
    write_vec3f(address + 24, value.dy_position)
    write_vec3f(address + 48, value.dx_direction)
    write_vec3f(address + 72, value.dy_direction)
}

pub fn read_pbrt_camera(address: usize) -> rec.PbrtCamera {
    return rec.PbrtCamera { kind: mem.load_i32(address), has_screen_window: mem.load_i32(address + 4), motion: mem.load_usize(address + 8), render_from_camera: read_transform(address + 32), fov: mem.load_f64(address + 288), tan_half_fov: mem.load_f64(address + 296), screen_x0: mem.load_f64(address + 304), screen_x1: mem.load_f64(address + 312), screen_y0: mem.load_f64(address + 320), screen_y1: mem.load_f64(address + 328), lens_radius: mem.load_f64(address + 336), focal_distance: mem.load_f64(address + 344), shutter_open: mem.load_f64(address + 352), shutter_close: mem.load_f64(address + 360), res_x: mem.load_i32(address + 368), res_y: mem.load_i32(address + 372), medium_id: mem.load_i32(address + 376), render_origin: read_vec3f(address + 384) }
}

pub fn write_pbrt_camera(address: usize, value: rec.PbrtCamera) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.has_screen_window)
    mem.store_usize(address + 8, value.motion)
    write_transform(address + 32, value.render_from_camera)
    mem.store_f64(address + 288, value.fov)
    mem.store_f64(address + 296, value.tan_half_fov)
    mem.store_f64(address + 304, value.screen_x0)
    mem.store_f64(address + 312, value.screen_x1)
    mem.store_f64(address + 320, value.screen_y0)
    mem.store_f64(address + 328, value.screen_y1)
    mem.store_f64(address + 336, value.lens_radius)
    mem.store_f64(address + 344, value.focal_distance)
    mem.store_f64(address + 352, value.shutter_open)
    mem.store_f64(address + 360, value.shutter_close)
    mem.store_i32(address + 368, value.res_x)
    mem.store_i32(address + 372, value.res_y)
    mem.store_i32(address + 376, value.medium_id)
    write_vec3f(address + 384, value.render_origin)
}

pub fn read_pbrt_film(address: usize) -> rec.PbrtFilm {
    return rec.PbrtFilm { width: mem.load_i32(address), height: mem.load_i32(address + 4), x0: mem.load_i32(address + 8), y0: mem.load_i32(address + 12), x1: mem.load_i32(address + 16), y1: mem.load_i32(address + 20), imaging_ratio: mem.load_f64(address + 24), max_component: mem.load_f64(address + 32), flags: mem.load_i32(address + 40), pixels: mem.load_usize(address + 48), splats: mem.load_usize(address + 56), pixel_filter: read_pbrt_filter(address + 64), options: read_film_options(address + 104), aux: mem.load_usize(address + 144) }
}

pub fn write_pbrt_film(address: usize, value: rec.PbrtFilm) {
    mem.store_i32(address, value.width)
    mem.store_i32(address + 4, value.height)
    mem.store_i32(address + 8, value.x0)
    mem.store_i32(address + 12, value.y0)
    mem.store_i32(address + 16, value.x1)
    mem.store_i32(address + 20, value.y1)
    mem.store_f64(address + 24, value.imaging_ratio)
    mem.store_f64(address + 32, value.max_component)
    mem.store_i32(address + 40, value.flags)
    mem.store_usize(address + 48, value.pixels)
    mem.store_usize(address + 56, value.splats)
    write_pbrt_filter(address + 64, value.pixel_filter)
    write_film_options(address + 104, value.options)
    mem.store_usize(address + 144, value.aux)
}

pub fn read_pbrt_filter(address: usize) -> rec.PbrtFilter {
    return rec.PbrtFilter { kind: mem.load_i32(address), radius_x: mem.load_f64(address + 8), radius_y: mem.load_f64(address + 16), param_a: mem.load_f64(address + 24), param_b: mem.load_f64(address + 32) }
}

pub fn write_pbrt_filter(address: usize, value: rec.PbrtFilter) {
    mem.store_i32(address, value.kind)
    mem.store_f64(address + 8, value.radius_x)
    mem.store_f64(address + 16, value.radius_y)
    mem.store_f64(address + 24, value.param_a)
    mem.store_f64(address + 32, value.param_b)
}

pub fn read_pbrt_image(address: usize) -> rec.PbrtImage {
    return rec.PbrtImage { width: mem.load_i32(address), height: mem.load_i32(address + 4), channels: mem.load_i32(address + 8), format: mem.load_i32(address + 12), encoding: mem.load_i32(address + 16), color_space: mem.load_i32(address + 20), pixels: mem.load_usize(address + 24), bytes: mem.load_i64(address + 32) }
}

pub fn write_pbrt_image(address: usize, value: rec.PbrtImage) {
    mem.store_i32(address, value.width)
    mem.store_i32(address + 4, value.height)
    mem.store_i32(address + 8, value.channels)
    mem.store_i32(address + 12, value.format)
    mem.store_i32(address + 16, value.encoding)
    mem.store_i32(address + 20, value.color_space)
    mem.store_usize(address + 24, value.pixels)
    mem.store_i64(address + 32, value.bytes)
}

pub fn read_pbrt_instance(address: usize) -> rec.PbrtInstance {
    return rec.PbrtInstance { prototype_bvh: mem.load_usize(address), world_from_object: read_transform(address + 32), swaps_handedness: mem.load_i32(address + 288), motion: mem.load_usize(address + 296) }
}

pub fn write_pbrt_instance(address: usize, value: rec.PbrtInstance) {
    mem.store_usize(address, value.prototype_bvh)
    write_transform(address + 32, value.world_from_object)
    mem.store_i32(address + 288, value.swaps_handedness)
    mem.store_usize(address + 296, value.motion)
}

pub fn read_pbrt_light(address: usize) -> rec.PbrtLight {
    return rec.PbrtLight { kind: mem.load_i32(address), render_from_light: read_transform(address + 32), rgb: read_vec3f(address + 288), scale: mem.load_f64(address + 312), position_or_direction: read_vec3f(address + 320), direction: read_vec3f(address + 344), p0: mem.load_f64(address + 368), p1: mem.load_f64(address + 376), mesh_id: mem.load_i32(address + 384), flags: mem.load_i32(address + 388), medium_id: mem.load_i32(address + 392), aux: mem.load_usize(address + 400), full_distribution: mem.load_usize(address + 408), compensated_distribution: mem.load_usize(address + 416), scene_center: read_vec3f(address + 424), photometric_proxy: mem.load_f64(address + 448), polynomial: read_f64_array4(address + 456), spectrum_kind: mem.load_i32(address + 488), spectrum_table: mem.load_usize(address + 496) }
}

pub fn write_pbrt_light(address: usize, value: rec.PbrtLight) {
    mem.store_i32(address, value.kind)
    write_transform(address + 32, value.render_from_light)
    write_vec3f(address + 288, value.rgb)
    mem.store_f64(address + 312, value.scale)
    write_vec3f(address + 320, value.position_or_direction)
    write_vec3f(address + 344, value.direction)
    mem.store_f64(address + 368, value.p0)
    mem.store_f64(address + 376, value.p1)
    mem.store_i32(address + 384, value.mesh_id)
    mem.store_i32(address + 388, value.flags)
    mem.store_i32(address + 392, value.medium_id)
    mem.store_usize(address + 400, value.aux)
    mem.store_usize(address + 408, value.full_distribution)
    mem.store_usize(address + 416, value.compensated_distribution)
    write_vec3f(address + 424, value.scene_center)
    mem.store_f64(address + 448, value.photometric_proxy)
    write_f64_array4(address + 456, value.polynomial)
    mem.store_i32(address + 488, value.spectrum_kind)
    mem.store_usize(address + 496, value.spectrum_table)
}

pub fn read_pbrt_light_array2(address: usize) -> rec.PbrtLightArray2 {
    return rec.PbrtLightArray2 { item0: read_pbrt_light(address), item1: read_pbrt_light(address + 512) }
}

pub fn write_pbrt_light_array2(address: usize, value: rec.PbrtLightArray2) {
    write_pbrt_light(address, value.item0)
    write_pbrt_light(address + 512, value.item1)
}

pub fn read_pbrt_light_array4(address: usize) -> rec.PbrtLightArray4 {
    return rec.PbrtLightArray4 { item0: read_pbrt_light(address), item1: read_pbrt_light(address + 512), item2: read_pbrt_light(address + 1024), item3: read_pbrt_light(address + 1536) }
}

pub fn write_pbrt_light_array4(address: usize, value: rec.PbrtLightArray4) {
    write_pbrt_light(address, value.item0)
    write_pbrt_light(address + 512, value.item1)
    write_pbrt_light(address + 1024, value.item2)
    write_pbrt_light(address + 1536, value.item3)
}

pub fn read_pbrt_light_array6(address: usize) -> rec.PbrtLightArray6 {
    return rec.PbrtLightArray6 { item0: read_pbrt_light(address), item1: read_pbrt_light(address + 512), item2: read_pbrt_light(address + 1024), item3: read_pbrt_light(address + 1536), item4: read_pbrt_light(address + 2048), item5: read_pbrt_light(address + 2560) }
}

pub fn write_pbrt_light_array6(address: usize, value: rec.PbrtLightArray6) {
    write_pbrt_light(address, value.item0)
    write_pbrt_light(address + 512, value.item1)
    write_pbrt_light(address + 1024, value.item2)
    write_pbrt_light(address + 1536, value.item3)
    write_pbrt_light(address + 2048, value.item4)
    write_pbrt_light(address + 2560, value.item5)
}

pub fn read_pbrt_light_sampler(address: usize) -> rec.PbrtLightSampler {
    return rec.PbrtLightSampler { kind: mem.load_i32(address), n_lights: mem.load_i32(address + 4), lights: mem.load_usize(address + 8), power: read_power_alias(address + 16), bvh_data: mem.load_usize(address + 48), n_pairs: mem.load_i32(address + 56), infinite_indices: mem.load_usize(address + 64), n_infinite: mem.load_i32(address + 72), bit_trails: mem.load_usize(address + 80), trail_depths: mem.load_usize(address + 88), infinite_flags: mem.load_usize(address + 96) }
}

pub fn write_pbrt_light_sampler(address: usize, value: rec.PbrtLightSampler) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.n_lights)
    mem.store_usize(address + 8, value.lights)
    write_power_alias(address + 16, value.power)
    mem.store_usize(address + 48, value.bvh_data)
    mem.store_i32(address + 56, value.n_pairs)
    mem.store_usize(address + 64, value.infinite_indices)
    mem.store_i32(address + 72, value.n_infinite)
    mem.store_usize(address + 80, value.bit_trails)
    mem.store_usize(address + 88, value.trail_depths)
    mem.store_usize(address + 96, value.infinite_flags)
}

pub fn read_pbrt_material(address: usize) -> rec.PbrtMaterial {
    return rec.PbrtMaterial { kind: mem.load_i32(address), texture0: mem.load_i32(address + 4), texture1: mem.load_i32(address + 8), texture2: mem.load_i32(address + 12), rgb0: read_vec3f(address + 16), rgb1: read_vec3f(address + 40), rgb2: read_vec3f(address + 64), roughness_u: mem.load_f64(address + 88), roughness_v: mem.load_f64(address + 96), eta: mem.load_f64(address + 104), param0: mem.load_f64(address + 112), param1: mem.load_f64(address + 120), remap_roughness: mem.load_i32(address + 128), baked0: read_f64_array4(address + 136), baked1: read_f64_array4(address + 168), baked2: read_f64_array4(address + 200), baked3: read_f64_array4(address + 232), baked_flags: mem.load_i32(address + 264), rgb_spaces: read_addr_array3(address + 272), seed: mem.load_i32(address + 296), sample_count: mem.load_i32(address + 300), max_depth: mem.load_i32(address + 304), texture3: mem.load_i32(address + 308), texture4: mem.load_i32(address + 312), layer_params: read_i32_i32_f64_result_array2(address + 320), layer_flags: mem.load_i32(address + 352), spectra: mem.load_usize(address + 360) }
}

pub fn write_pbrt_material(address: usize, value: rec.PbrtMaterial) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.texture0)
    mem.store_i32(address + 8, value.texture1)
    mem.store_i32(address + 12, value.texture2)
    write_vec3f(address + 16, value.rgb0)
    write_vec3f(address + 40, value.rgb1)
    write_vec3f(address + 64, value.rgb2)
    mem.store_f64(address + 88, value.roughness_u)
    mem.store_f64(address + 96, value.roughness_v)
    mem.store_f64(address + 104, value.eta)
    mem.store_f64(address + 112, value.param0)
    mem.store_f64(address + 120, value.param1)
    mem.store_i32(address + 128, value.remap_roughness)
    write_f64_array4(address + 136, value.baked0)
    write_f64_array4(address + 168, value.baked1)
    write_f64_array4(address + 200, value.baked2)
    write_f64_array4(address + 232, value.baked3)
    mem.store_i32(address + 264, value.baked_flags)
    write_addr_array3(address + 272, value.rgb_spaces)
    mem.store_i32(address + 296, value.seed)
    mem.store_i32(address + 300, value.sample_count)
    mem.store_i32(address + 304, value.max_depth)
    mem.store_i32(address + 308, value.texture3)
    mem.store_i32(address + 312, value.texture4)
    write_i32_i32_f64_result_array2(address + 320, value.layer_params)
    mem.store_i32(address + 352, value.layer_flags)
    mem.store_usize(address + 360, value.spectra)
}

pub fn read_pbrt_medium(address: usize) -> rec.PbrtMedium {
    return rec.PbrtMedium { kind: mem.load_i32(address), render_from_medium: read_transform(address + 32), bounds: read_bounds3f(address + 288), sigma_a_rgb: read_vec3f(address + 336), sigma_s_rgb: read_vec3f(address + 360), le_rgb: read_vec3f(address + 384), sigma_scale: mem.load_f64(address + 408), le_scale: mem.load_f64(address + 416), g: mem.load_f64(address + 424), temperature_offset: mem.load_f64(address + 432), temperature_scale: mem.load_f64(address + 440), nx: mem.load_i32(address + 448), ny: mem.load_i32(address + 452), nz: mem.load_i32(address + 456), density: mem.load_usize(address + 464), temperature: mem.load_usize(address + 472), emission_scale: mem.load_usize(address + 480), sigma_a_grid: mem.load_usize(address + 488), sigma_s_grid: mem.load_usize(address + 496), le_grid: mem.load_usize(address + 504), majorant_grid: mem.load_usize(address + 512), is_emissive: mem.load_i32(address + 520), cloud_density: mem.load_f64(address + 528), cloud_wispiness: mem.load_f64(address + 536), cloud_frequency: mem.load_f64(address + 544), rgb_spaces: read_addr_array3(address + 552), sigma_a_table: mem.load_usize(address + 576), sigma_s_table: mem.load_usize(address + 584) }
}

pub fn write_pbrt_medium(address: usize, value: rec.PbrtMedium) {
    mem.store_i32(address, value.kind)
    write_transform(address + 32, value.render_from_medium)
    write_bounds3f(address + 288, value.bounds)
    write_vec3f(address + 336, value.sigma_a_rgb)
    write_vec3f(address + 360, value.sigma_s_rgb)
    write_vec3f(address + 384, value.le_rgb)
    mem.store_f64(address + 408, value.sigma_scale)
    mem.store_f64(address + 416, value.le_scale)
    mem.store_f64(address + 424, value.g)
    mem.store_f64(address + 432, value.temperature_offset)
    mem.store_f64(address + 440, value.temperature_scale)
    mem.store_i32(address + 448, value.nx)
    mem.store_i32(address + 452, value.ny)
    mem.store_i32(address + 456, value.nz)
    mem.store_usize(address + 464, value.density)
    mem.store_usize(address + 472, value.temperature)
    mem.store_usize(address + 480, value.emission_scale)
    mem.store_usize(address + 488, value.sigma_a_grid)
    mem.store_usize(address + 496, value.sigma_s_grid)
    mem.store_usize(address + 504, value.le_grid)
    mem.store_usize(address + 512, value.majorant_grid)
    mem.store_i32(address + 520, value.is_emissive)
    mem.store_f64(address + 528, value.cloud_density)
    mem.store_f64(address + 536, value.cloud_wispiness)
    mem.store_f64(address + 544, value.cloud_frequency)
    write_addr_array3(address + 552, value.rgb_spaces)
    mem.store_usize(address + 576, value.sigma_a_table)
    mem.store_usize(address + 584, value.sigma_s_table)
}

pub fn read_pbrt_prepared_bsdf(address: usize) -> rec.PbrtPreparedBSDF {
    return rec.PbrtPreparedBSDF { kind: mem.load_i32(address), flags: mem.load_i32(address + 4), f0: mem.load_f64(address + 8), f1: mem.load_f64(address + 16), frame: read_frame(address + 24), wo_local: read_vec3f(address + 96), distribution0: read_trowbridge_reitz(address + 120), distribution1: read_trowbridge_reitz(address + 136), spec0: read_f64x4(address + 160), spec1: read_f64x4(address + 192), spec2: read_f64x4(address + 224), material: mem.load_usize(address + 256), coating_g: mem.load_f64(address + 264), wo_pdf: read_vec3f(address + 272) }
}

pub fn write_pbrt_prepared_bsdf(address: usize, value: rec.PbrtPreparedBSDF) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.flags)
    mem.store_f64(address + 8, value.f0)
    mem.store_f64(address + 16, value.f1)
    write_frame(address + 24, value.frame)
    write_vec3f(address + 96, value.wo_local)
    write_trowbridge_reitz(address + 120, value.distribution0)
    write_trowbridge_reitz(address + 136, value.distribution1)
    write_f64x4(address + 160, value.spec0)
    write_f64x4(address + 192, value.spec1)
    write_f64x4(address + 224, value.spec2)
    mem.store_usize(address + 256, value.material)
    mem.store_f64(address + 264, value.coating_g)
    write_vec3f(address + 272, value.wo_pdf)
}

pub fn read_pbrt_proc_tex_data(address: usize) -> rec.PbrtProcTexData {
    return rec.PbrtProcTexData { tex_a: mem.load_i32(address), tex_b: mem.load_i32(address + 4), tex_c: mem.load_i32(address + 8), octaves_or_dim: mem.load_i32(address + 12), c0: read_vec3f(address + 16), c1: read_vec3f(address + 40), v10: read_vec3f(address + 64), v11: read_vec3f(address + 88), p0: mem.load_f64(address + 112), p1: mem.load_f64(address + 120), p2: mem.load_f64(address + 128), p3: mem.load_f64(address + 136), texture_from_render: read_square_matrix4(address + 160), mapping_u: read_vec3f(address + 288), mapping_v: read_vec3f(address + 312), mapping_kind: mem.load_i32(address + 336) }
}

pub fn write_pbrt_proc_tex_data(address: usize, value: rec.PbrtProcTexData) {
    mem.store_i32(address, value.tex_a)
    mem.store_i32(address + 4, value.tex_b)
    mem.store_i32(address + 8, value.tex_c)
    mem.store_i32(address + 12, value.octaves_or_dim)
    write_vec3f(address + 16, value.c0)
    write_vec3f(address + 40, value.c1)
    write_vec3f(address + 64, value.v10)
    write_vec3f(address + 88, value.v11)
    mem.store_f64(address + 112, value.p0)
    mem.store_f64(address + 120, value.p1)
    mem.store_f64(address + 128, value.p2)
    mem.store_f64(address + 136, value.p3)
    write_square_matrix4(address + 160, value.texture_from_render)
    write_vec3f(address + 288, value.mapping_u)
    write_vec3f(address + 312, value.mapping_v)
    mem.store_i32(address + 336, value.mapping_kind)
}

pub fn read_pbrt_ray_diff(address: usize) -> rec.PbrtRayDiff {
    return rec.PbrtRayDiff { rx_origin: read_vec3f(address), ry_origin: read_vec3f(address + 24), rx_direction: read_vec3f(address + 48), ry_direction: read_vec3f(address + 72) }
}

pub fn write_pbrt_ray_diff(address: usize, value: rec.PbrtRayDiff) {
    write_vec3f(address, value.rx_origin)
    write_vec3f(address + 24, value.ry_origin)
    write_vec3f(address + 48, value.rx_direction)
    write_vec3f(address + 72, value.ry_direction)
}

pub fn read_pbrt_scene(address: usize) -> rec.PbrtScene {
    return rec.PbrtScene { camera: read_pbrt_camera(address), film: read_pbrt_film(address + 416), sampler_kind: mem.load_i32(address + 568), spp: mem.load_i32(address + 572), integrator_kind: mem.load_i32(address + 576), max_depth: mem.load_i32(address + 580), light_sampler_kind: mem.load_i32(address + 584), output_filename: mem.load_usize(address + 592), base_dir: mem.load_usize(address + 600), meshes: mem.load_usize(address + 608), n_meshes: mem.load_i32(address + 616), cap_meshes: mem.load_i32(address + 620), textures: mem.load_usize(address + 624), n_textures: mem.load_i32(address + 632), cap_textures: mem.load_i32(address + 636), materials: mem.load_usize(address + 640), n_materials: mem.load_i32(address + 648), cap_materials: mem.load_i32(address + 652), lights: mem.load_usize(address + 656), n_lights: mem.load_i32(address + 664), cap_lights: mem.load_i32(address + 668), bvh: read_pbrt_bvh(address + 672), light_sampler: read_pbrt_light_sampler(address + 808), media: mem.load_usize(address + 912), n_media: mem.load_i32(address + 920), cap_media: mem.load_i32(address + 924), curves: mem.load_usize(address + 928), n_curves: mem.load_i32(address + 936), n_curve_parents: mem.load_i32(address + 940), shapes: mem.load_usize(address + 944), n_shapes: mem.load_i32(address + 952), cap_shapes: mem.load_i32(address + 956), seed: mem.load_i32(address + 960), use_wavefront: mem.load_i32(address + 964), extra_int: mem.load_i32(address + 968), extra_float: mem.load_f64(address + 976), images: mem.load_usize(address + 984), n_images: mem.load_i32(address + 992), cap_images: mem.load_i32(address + 996), infinite_light_ids: mem.load_usize(address + 1000), n_infinite_lights: mem.load_i32(address + 1008), accel_kind: mem.load_i32(address + 1012), accel_aux: mem.load_usize(address + 1016), chains_or_permutation_seed: mem.load_i32(address + 1024), large_step_probability: mem.load_f64(address + 1032), randomization: mem.load_i32(address + 1040), grid_width: mem.load_i32(address + 1044), disable_stratified_jitter: mem.load_i32(address + 1048), disabled_jitter_mask: mem.load_i32(address + 1052), regularize: mem.load_i32(address + 1056) }
}

pub fn write_pbrt_scene(address: usize, value: rec.PbrtScene) {
    write_pbrt_camera(address, value.camera)
    write_pbrt_film(address + 416, value.film)
    mem.store_i32(address + 568, value.sampler_kind)
    mem.store_i32(address + 572, value.spp)
    mem.store_i32(address + 576, value.integrator_kind)
    mem.store_i32(address + 580, value.max_depth)
    mem.store_i32(address + 584, value.light_sampler_kind)
    mem.store_usize(address + 592, value.output_filename)
    mem.store_usize(address + 600, value.base_dir)
    mem.store_usize(address + 608, value.meshes)
    mem.store_i32(address + 616, value.n_meshes)
    mem.store_i32(address + 620, value.cap_meshes)
    mem.store_usize(address + 624, value.textures)
    mem.store_i32(address + 632, value.n_textures)
    mem.store_i32(address + 636, value.cap_textures)
    mem.store_usize(address + 640, value.materials)
    mem.store_i32(address + 648, value.n_materials)
    mem.store_i32(address + 652, value.cap_materials)
    mem.store_usize(address + 656, value.lights)
    mem.store_i32(address + 664, value.n_lights)
    mem.store_i32(address + 668, value.cap_lights)
    write_pbrt_bvh(address + 672, value.bvh)
    write_pbrt_light_sampler(address + 808, value.light_sampler)
    mem.store_usize(address + 912, value.media)
    mem.store_i32(address + 920, value.n_media)
    mem.store_i32(address + 924, value.cap_media)
    mem.store_usize(address + 928, value.curves)
    mem.store_i32(address + 936, value.n_curves)
    mem.store_i32(address + 940, value.n_curve_parents)
    mem.store_usize(address + 944, value.shapes)
    mem.store_i32(address + 952, value.n_shapes)
    mem.store_i32(address + 956, value.cap_shapes)
    mem.store_i32(address + 960, value.seed)
    mem.store_i32(address + 964, value.use_wavefront)
    mem.store_i32(address + 968, value.extra_int)
    mem.store_f64(address + 976, value.extra_float)
    mem.store_usize(address + 984, value.images)
    mem.store_i32(address + 992, value.n_images)
    mem.store_i32(address + 996, value.cap_images)
    mem.store_usize(address + 1000, value.infinite_light_ids)
    mem.store_i32(address + 1008, value.n_infinite_lights)
    mem.store_i32(address + 1012, value.accel_kind)
    mem.store_usize(address + 1016, value.accel_aux)
    mem.store_i32(address + 1024, value.chains_or_permutation_seed)
    mem.store_f64(address + 1032, value.large_step_probability)
    mem.store_i32(address + 1040, value.randomization)
    mem.store_i32(address + 1044, value.grid_width)
    mem.store_i32(address + 1048, value.disable_stratified_jitter)
    mem.store_i32(address + 1052, value.disabled_jitter_mask)
    mem.store_i32(address + 1056, value.regularize)
}

pub fn read_pbrt_shape(address: usize) -> rec.PbrtShape {
    return rec.PbrtShape { kind: mem.load_i32(address), render_from_object: read_transform(address + 32), p0: mem.load_f64(address + 288), p1: mem.load_f64(address + 296), p2: mem.load_f64(address + 304), p3: mem.load_f64(address + 312), p4: mem.load_f64(address + 320), p5: mem.load_f64(address + 328), extra: mem.load_usize(address + 336), mat_id: mem.load_i32(address + 344), area_light_id: mem.load_i32(address + 348), reverse_orient: mem.load_i32(address + 352), swaps_handedness: mem.load_i32(address + 356), inside_med_id: mem.load_i32(address + 360), outside_med_id: mem.load_i32(address + 364) }
}

pub fn write_pbrt_shape(address: usize, value: rec.PbrtShape) {
    mem.store_i32(address, value.kind)
    write_transform(address + 32, value.render_from_object)
    mem.store_f64(address + 288, value.p0)
    mem.store_f64(address + 296, value.p1)
    mem.store_f64(address + 304, value.p2)
    mem.store_f64(address + 312, value.p3)
    mem.store_f64(address + 320, value.p4)
    mem.store_f64(address + 328, value.p5)
    mem.store_usize(address + 336, value.extra)
    mem.store_i32(address + 344, value.mat_id)
    mem.store_i32(address + 348, value.area_light_id)
    mem.store_i32(address + 352, value.reverse_orient)
    mem.store_i32(address + 356, value.swaps_handedness)
    mem.store_i32(address + 360, value.inside_med_id)
    mem.store_i32(address + 364, value.outside_med_id)
}

pub fn read_pbrt_texture(address: usize) -> rec.PbrtTexture {
    return rec.PbrtTexture { kind: mem.load_i32(address), flags: mem.load_i32(address + 4), value: read_vec3f(address + 8), u_scale: mem.load_f64(address + 32), v_scale: mem.load_f64(address + 40), u_offset: mem.load_f64(address + 48), v_offset: mem.load_f64(address + 56), mip_map: mem.load_usize(address + 64), extra: mem.load_usize(address + 72), rgb_space: mem.load_usize(address + 80) }
}

pub fn write_pbrt_texture(address: usize, value: rec.PbrtTexture) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.flags)
    write_vec3f(address + 8, value.value)
    mem.store_f64(address + 32, value.u_scale)
    mem.store_f64(address + 40, value.v_scale)
    mem.store_f64(address + 48, value.u_offset)
    mem.store_f64(address + 56, value.v_offset)
    mem.store_usize(address + 64, value.mip_map)
    mem.store_usize(address + 72, value.extra)
    mem.store_usize(address + 80, value.rgb_space)
}

pub fn read_pbrt_tri_mesh(address: usize) -> rec.PbrtTriMesh {
    return rec.PbrtTriMesh { n_verts: mem.load_i32(address), n_tris: mem.load_i32(address + 4), positions: mem.load_usize(address + 8), normals: mem.load_usize(address + 16), uv: mem.load_usize(address + 24), indices: mem.load_usize(address + 32), mat_id: mem.load_i32(address + 40), area_light_base: mem.load_i32(address + 44), reverse_orient: mem.load_i32(address + 48), inside_med_id: mem.load_i32(address + 52), outside_med_id: mem.load_i32(address + 56), order: mem.load_i32(address + 60) }
}

pub fn write_pbrt_tri_mesh(address: usize, value: rec.PbrtTriMesh) {
    mem.store_i32(address, value.n_verts)
    mem.store_i32(address + 4, value.n_tris)
    mem.store_usize(address + 8, value.positions)
    mem.store_usize(address + 16, value.normals)
    mem.store_usize(address + 24, value.uv)
    mem.store_usize(address + 32, value.indices)
    mem.store_i32(address + 40, value.mat_id)
    mem.store_i32(address + 44, value.area_light_base)
    mem.store_i32(address + 48, value.reverse_orient)
    mem.store_i32(address + 52, value.inside_med_id)
    mem.store_i32(address + 56, value.outside_med_id)
    mem.store_i32(address + 60, value.order)
}

pub fn read_portal(address: usize) -> rec.Portal {
    return rec.Portal { resolution: mem.load_i32(address), frame: read_frame(address + 8), rgb: mem.load_usize(address + 80), summed_area_table: mem.load_usize(address + 88) }
}

pub fn write_portal(address: usize, value: rec.Portal) {
    mem.store_i32(address, value.resolution)
    write_frame(address + 8, value.frame)
    mem.store_usize(address + 80, value.rgb)
    mem.store_usize(address + 88, value.summed_area_table)
}

pub fn read_power_alias(address: usize) -> rec.PowerAlias {
    return rec.PowerAlias { pmf: mem.load_usize(address), thresholds: mem.load_usize(address + 8), indices: mem.load_usize(address + 16), sum: mem.load_f64(address + 24) }
}

pub fn write_power_alias(address: usize, value: rec.PowerAlias) {
    mem.store_usize(address, value.pmf)
    mem.store_usize(address + 8, value.thresholds)
    mem.store_usize(address + 16, value.indices)
    mem.store_f64(address + 24, value.sum)
}

pub fn read_rgbcolor_space(address: usize) -> rec.RGBColorSpace {
    return rec.RGBColorSpace { red: read_vec2f(address), green: read_vec2f(address + 16), blue: read_vec2f(address + 32), white: read_vec2f(address + 48), xyz_from_rgb: read_square_matrix3(address + 64), rgb_from_xyz: read_square_matrix3(address + 136), illuminant: mem.load_usize(address + 208), spectrum_table: mem.load_usize(address + 216) }
}

pub fn write_rgbcolor_space(address: usize, value: rec.RGBColorSpace) {
    write_vec2f(address, value.red)
    write_vec2f(address + 16, value.green)
    write_vec2f(address + 32, value.blue)
    write_vec2f(address + 48, value.white)
    write_square_matrix3(address + 64, value.xyz_from_rgb)
    write_square_matrix3(address + 136, value.rgb_from_xyz)
    mem.store_usize(address + 208, value.illuminant)
    mem.store_usize(address + 216, value.spectrum_table)
}

pub fn read_sppmdeposit(address: usize) -> rec.SPPMDeposit {
    return rec.SPPMDeposit { pixel: mem.load_i32(address), value: read_vec3f(address + 8) }
}

pub fn write_sppmdeposit(address: usize, value: rec.SPPMDeposit) {
    mem.store_i32(address, value.pixel)
    write_vec3f(address + 8, value.value)
}

pub fn read_sampled_wavelengths(address: usize) -> rec.SampledWavelengths {
    return rec.SampledWavelengths { lambda: read_f64x4(address), density: read_f64x4(address + 32) }
}

pub fn write_sampled_wavelengths(address: usize, value: rec.SampledWavelengths) {
    write_f64x4(address, value.lambda)
    write_f64x4(address + 32, value.density)
}

pub fn read_square_matrix3(address: usize) -> rec.SquareMatrix3 {
    return rec.SquareMatrix3 { elements: read_f64_array9(address) }
}

pub fn write_square_matrix3(address: usize, value: rec.SquareMatrix3) {
    write_f64_array9(address, value.elements)
}

pub fn read_square_matrix4(address: usize) -> rec.SquareMatrix4 {
    return rec.SquareMatrix4 { rows: read_f64x4_array4(address) }
}

pub fn write_square_matrix4(address: usize, value: rec.SquareMatrix4) {
    write_f64x4_array4(address, value.rows)
}

pub fn read_surface_interaction(address: usize) -> rec.SurfaceInteraction {
    return rec.SurfaceInteraction { p: read_vec3f(address), error: read_vec3f(address + 24), wo: read_vec3f(address + 48), normal: read_vec3f(address + 72), shading_normal: read_vec3f(address + 96), dpdu: read_vec3f(address + 120), dpdv: read_vec3f(address + 144), uv: read_vec2f(address + 168), t: mem.load_f64(address + 184), material: mem.load_i32(address + 192), light: mem.load_i32(address + 196), mesh: mem.load_i32(address + 200), face: mem.load_i32(address + 204), inside: mem.load_i32(address + 208), outside: mem.load_i32(address + 212), dndu: read_vec3f(address + 216), dndv: read_vec3f(address + 240), shading_dpdu: read_vec3f(address + 264), shading_dpdv: read_vec3f(address + 288) }
}

pub fn write_surface_interaction(address: usize, value: rec.SurfaceInteraction) {
    write_vec3f(address, value.p)
    write_vec3f(address + 24, value.error)
    write_vec3f(address + 48, value.wo)
    write_vec3f(address + 72, value.normal)
    write_vec3f(address + 96, value.shading_normal)
    write_vec3f(address + 120, value.dpdu)
    write_vec3f(address + 144, value.dpdv)
    write_vec2f(address + 168, value.uv)
    mem.store_f64(address + 184, value.t)
    mem.store_i32(address + 192, value.material)
    mem.store_i32(address + 196, value.light)
    mem.store_i32(address + 200, value.mesh)
    mem.store_i32(address + 204, value.face)
    mem.store_i32(address + 208, value.inside)
    mem.store_i32(address + 212, value.outside)
    write_vec3f(address + 216, value.dndu)
    write_vec3f(address + 240, value.dndv)
    write_vec3f(address + 264, value.shading_dpdu)
    write_vec3f(address + 288, value.shading_dpdv)
}

fn read_derivatives(address: usize, ng: rec.Vec3f) -> rec.TextureDiffs {
    return rec.TextureDiffs { uv: read_f64x4(address), dpdx: read_vec3f(address + 32), dpdy: read_vec3f(address + 56), geometric_normal: ng }
}

fn write_derivatives(address: usize, value: rec.TextureDiffs) {
    write_f64x4(address, value.uv)
    write_vec3f(address + 32, value.dpdx)
    write_vec3f(address + 56, value.dpdy)
}

// BDPT already saves the facet normal in its own field.
pub fn read_vertex_texture_diffs(vertex: usize) -> rec.TextureDiffs {
    let ng = read_vec3f(vertex + layout.BDPT_VERTEX_GEOMETRIC_NORMAL)
    return read_derivatives(vertex + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS, ng)
}

pub fn write_vertex_texture_diffs(vertex: usize, value: rec.TextureDiffs) {
    write_derivatives(vertex + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS, value)
}

// SPPM keeps each visible point's texture footprint in a separate array.
pub fn read_texture_diffs(address: usize) -> rec.TextureDiffs {
    return read_derivatives(address, read_vec3f(address + 80))
}

pub fn write_texture_diffs(address: usize, value: rec.TextureDiffs) {
    write_derivatives(address, value)
    write_vec3f(address + 80, value.geometric_normal)
}

pub fn read_transform(address: usize) -> rec.Transform {
    return rec.Transform { matrix: read_square_matrix4(address), inverse: read_square_matrix4(address + 128) }
}

pub fn write_transform(address: usize, value: rec.Transform) {
    write_square_matrix4(address, value.matrix)
    write_square_matrix4(address + 128, value.inverse)
}

pub fn read_trowbridge_reitz(address: usize) -> rec.TrowbridgeReitz {
    return rec.TrowbridgeReitz { alpha_x: mem.load_f64(address), alpha_y: mem.load_f64(address + 8) }
}

pub fn write_trowbridge_reitz(address: usize, value: rec.TrowbridgeReitz) {
    mem.store_f64(address, value.alpha_x)
    mem.store_f64(address + 8, value.alpha_y)
}

pub fn read_vec2f(address: usize) -> rec.Vec2f {
    return rec.Vec2f { x: mem.load_f64(address), y: mem.load_f64(address + 8) }
}

pub fn write_vec2f(address: usize, value: rec.Vec2f) {
    mem.store_f64(address, value.x)
    mem.store_f64(address + 8, value.y)
}

pub fn read_vec2f_array3(address: usize) -> rec.Vec2fArray3 {
    return rec.Vec2fArray3 { item0: read_vec2f(address), item1: read_vec2f(address + 16), item2: read_vec2f(address + 32) }
}

pub fn write_vec2f_array3(address: usize, value: rec.Vec2fArray3) {
    write_vec2f(address, value.item0)
    write_vec2f(address + 16, value.item1)
    write_vec2f(address + 32, value.item2)
}

pub fn read_vec3f(address: usize) -> rec.Vec3f {
    return rec.Vec3f { x: mem.load_f64(address), y: mem.load_f64(address + 8), z: mem.load_f64(address + 16) }
}

pub fn write_vec3f(address: usize, value: rec.Vec3f) {
    mem.store_f64(address, value.x)
    mem.store_f64(address + 8, value.y)
    mem.store_f64(address + 16, value.z)
}

pub fn read_vec3f_array3(address: usize) -> rec.Vec3fArray3 {
    return rec.Vec3fArray3 { item0: read_vec3f(address), item1: read_vec3f(address + 24), item2: read_vec3f(address + 48) }
}

pub fn write_vec3f_array3(address: usize, value: rec.Vec3fArray3) {
    write_vec3f(address, value.item0)
    write_vec3f(address + 24, value.item1)
    write_vec3f(address + 48, value.item2)
}

pub fn read_vec3f_array4(address: usize) -> rec.Vec3fArray4 {
    return rec.Vec3fArray4 { item0: read_vec3f(address), item1: read_vec3f(address + 24), item2: read_vec3f(address + 48), item3: read_vec3f(address + 72) }
}

pub fn write_vec3f_array4(address: usize, value: rec.Vec3fArray4) {
    write_vec3f(address, value.item0)
    write_vec3f(address + 24, value.item1)
    write_vec3f(address + 48, value.item2)
    write_vec3f(address + 72, value.item3)
}

pub fn read_visible(address: usize) -> rec.Visible {
    return rec.Visible { valid: mem.load_i32(address), geometry: read_f64_array13(address + 8), rho: read_f64x4(address + 128) }
}

pub fn write_visible(address: usize, value: rec.Visible) {
    mem.store_i32(address, value.valid)
    write_f64_array13(address + 8, value.geometry)
    write_f64x4(address + 128, value.rho)
}

pub fn read_wide_key(address: usize) -> rec.WideKey {
    return rec.WideKey { lo: mem.load_i64(address), hi: mem.load_i64(address + 8) }
}

pub fn write_wide_key(address: usize, value: rec.WideKey) {
    mem.store_i64(address, value.lo)
    mem.store_i64(address + 8, value.hi)
}

pub fn read_tree_probe(address: usize) -> rec.TreeProbe {
    return rec.TreeProbe { x: mem.load_f64(address), y: mem.load_f64(address + 8), scale: mem.load_f64(address + 16), sample: mem.load_f64(address + 24), expected_pmf: mem.load_f64(address + 32) }
}

pub fn write_tree_probe(address: usize, value: rec.TreeProbe) {
    mem.store_f64(address, value.x)
    mem.store_f64(address + 8, value.y)
    mem.store_f64(address + 16, value.scale)
    mem.store_f64(address + 24, value.sample)
    mem.store_f64(address + 32, value.expected_pmf)
}
