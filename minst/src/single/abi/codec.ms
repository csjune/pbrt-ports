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
    return rec.BDPTVertex { kind: mem.load_i32(address), delta: mem.load_i32(address + 4), time: mem.load_f32(address + 8), ortho_area: mem.load_f32(address + 12), beta: read_f32x4(address + 16), pdf_forward: mem.load_f32(address + 32), pdf_reverse: mem.load_f32(address + 36), position: read_vec3f(address + 40), position_error: read_vec3f(address + 52), wo: read_vec3f(address + 64), geometric_normal: read_vec3f(address + 76), shading_normal: read_vec3f(address + 88), dpdu: read_vec3f(address + 100), uv: read_vec2f(address + 112), material_id: mem.load_i32(address + 120), light_id: mem.load_i32(address + 124), on_surface: mem.load_i32(address + 128), is_infinite: mem.load_i32(address + 132), regularize: mem.load_i32(address + 136), triangle: mem.load_i32(address + 140), texture_differentials: read_vertex_texture_diffs(address) }
}

pub fn write_bdptvertex(address: usize, value: rec.BDPTVertex) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.delta)
    mem.store_f32(address + 8, value.time)
    mem.store_f32(address + 12, value.ortho_area)
    write_f32x4(address + 16, value.beta)
    mem.store_f32(address + 32, value.pdf_forward)
    mem.store_f32(address + 36, value.pdf_reverse)
    write_vec3f(address + 40, value.position)
    write_vec3f(address + 52, value.position_error)
    write_vec3f(address + 64, value.wo)
    write_vec3f(address + 76, value.geometric_normal)
    write_vec3f(address + 88, value.shading_normal)
    write_vec3f(address + 100, value.dpdu)
    write_vec2f(address + 112, value.uv)
    mem.store_i32(address + 120, value.material_id)
    mem.store_i32(address + 124, value.light_id)
    mem.store_i32(address + 128, value.on_surface)
    mem.store_i32(address + 132, value.is_infinite)
    mem.store_i32(address + 136, value.regularize)
    mem.store_i32(address + 140, value.triangle)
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
    return rec.BilinearPatchData { p00: read_vec3f(address), p01: read_vec3f(address + 12), p10: read_vec3f(address + 24), p11: read_vec3f(address + 36), n00: read_vec3f(address + 48), n01: read_vec3f(address + 60), n10: read_vec3f(address + 72), n11: read_vec3f(address + 84), uv00: read_vec2f(address + 96), uv01: read_vec2f(address + 104), uv10: read_vec2f(address + 112), uv11: read_vec2f(address + 120), has_normals: mem.load_i32(address + 128), has_uv: mem.load_i32(address + 132), distribution: mem.load_usize(address + 136) }
}

pub fn write_bilinear_patch_data(address: usize, value: rec.BilinearPatchData) {
    write_vec3f(address, value.p00)
    write_vec3f(address + 12, value.p01)
    write_vec3f(address + 24, value.p10)
    write_vec3f(address + 36, value.p11)
    write_vec3f(address + 48, value.n00)
    write_vec3f(address + 60, value.n01)
    write_vec3f(address + 72, value.n10)
    write_vec3f(address + 84, value.n11)
    write_vec2f(address + 96, value.uv00)
    write_vec2f(address + 104, value.uv01)
    write_vec2f(address + 112, value.uv10)
    write_vec2f(address + 120, value.uv11)
    mem.store_i32(address + 128, value.has_normals)
    mem.store_i32(address + 132, value.has_uv)
    mem.store_usize(address + 136, value.distribution)
}

pub fn read_bounds2f(address: usize) -> rec.Bounds2f {
    return rec.Bounds2f { x_min: mem.load_f32(address), y_min: mem.load_f32(address + 4), x_max: mem.load_f32(address + 8), y_max: mem.load_f32(address + 12) }
}

pub fn write_bounds2f(address: usize, value: rec.Bounds2f) {
    mem.store_f32(address, value.x_min)
    mem.store_f32(address + 4, value.y_min)
    mem.store_f32(address + 8, value.x_max)
    mem.store_f32(address + 12, value.y_max)
}

pub fn read_bounds3f(address: usize) -> rec.Bounds3f {
    return rec.Bounds3f { lo: read_vec3f(address), hi: read_vec3f(address + 12) }
}

pub fn write_bounds3f(address: usize, value: rec.Bounds3f) {
    write_vec3f(address, value.lo)
    write_vec3f(address + 12, value.hi)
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

pub fn read_cwd_list_ctx(address: usize) -> rec.CwdListCtx {
    return rec.CwdListCtx { entries: mem.load_usize(address), count: mem.load_i32(address + 8), capacity: mem.load_i32(address + 12), out_of_memory: mem.load_i32(address + 16) }
}

pub fn write_cwd_list_ctx(address: usize, value: rec.CwdListCtx) {
    mem.store_usize(address, value.entries)
    mem.store_i32(address + 8, value.count)
    mem.store_i32(address + 12, value.capacity)
    mem.store_i32(address + 16, value.out_of_memory)
}

pub fn read_cy_hair(address: usize) -> rec.CyHair {
    return rec.CyHair { segments: mem.load_usize(address), points: mem.load_usize(address + 8), thicknesses: mem.load_usize(address + 16), transparencies: mem.load_usize(address + 24), colors: mem.load_usize(address + 32), strand_offsets: mem.load_usize(address + 40), flags: mem.load_i32(address + 48), num_strands: mem.load_i32(address + 52), total_points: mem.load_i32(address + 56), default_segments: mem.load_i32(address + 60), default_thickness: mem.load_f32(address + 64) }
}

pub fn write_cy_hair(address: usize, value: rec.CyHair) {
    mem.store_usize(address, value.segments)
    mem.store_usize(address + 8, value.points)
    mem.store_usize(address + 16, value.thicknesses)
    mem.store_usize(address + 24, value.transparencies)
    mem.store_usize(address + 32, value.colors)
    mem.store_usize(address + 40, value.strand_offsets)
    mem.store_i32(address + 48, value.flags)
    mem.store_i32(address + 52, value.num_strands)
    mem.store_i32(address + 56, value.total_points)
    mem.store_i32(address + 60, value.default_segments)
    mem.store_f32(address + 64, value.default_thickness)
}

pub fn read_f32_array12(address: usize) -> rec.F32Array12 {
    return rec.F32Array12 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4), item2: mem.load_f32(address + 8), item3: mem.load_f32(address + 12), item4: mem.load_f32(address + 16), item5: mem.load_f32(address + 20), item6: mem.load_f32(address + 24), item7: mem.load_f32(address + 28), item8: mem.load_f32(address + 32), item9: mem.load_f32(address + 36), item10: mem.load_f32(address + 40), item11: mem.load_f32(address + 44) }
}

pub fn write_f32_array12(address: usize, value: rec.F32Array12) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
    mem.store_f32(address + 8, value.item2)
    mem.store_f32(address + 12, value.item3)
    mem.store_f32(address + 16, value.item4)
    mem.store_f32(address + 20, value.item5)
    mem.store_f32(address + 24, value.item6)
    mem.store_f32(address + 28, value.item7)
    mem.store_f32(address + 32, value.item8)
    mem.store_f32(address + 36, value.item9)
    mem.store_f32(address + 40, value.item10)
    mem.store_f32(address + 44, value.item11)
}

pub fn read_f32_array13(address: usize) -> rec.F32Array13 {
    return rec.F32Array13 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4), item2: mem.load_f32(address + 8), item3: mem.load_f32(address + 12), item4: mem.load_f32(address + 16), item5: mem.load_f32(address + 20), item6: mem.load_f32(address + 24), item7: mem.load_f32(address + 28), item8: mem.load_f32(address + 32), item9: mem.load_f32(address + 36), item10: mem.load_f32(address + 40), item11: mem.load_f32(address + 44), item12: mem.load_f32(address + 48) }
}

pub fn write_f32_array13(address: usize, value: rec.F32Array13) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
    mem.store_f32(address + 8, value.item2)
    mem.store_f32(address + 12, value.item3)
    mem.store_f32(address + 16, value.item4)
    mem.store_f32(address + 20, value.item5)
    mem.store_f32(address + 24, value.item6)
    mem.store_f32(address + 28, value.item7)
    mem.store_f32(address + 32, value.item8)
    mem.store_f32(address + 36, value.item9)
    mem.store_f32(address + 40, value.item10)
    mem.store_f32(address + 44, value.item11)
    mem.store_f32(address + 48, value.item12)
}

pub fn read_f32_array2(address: usize) -> rec.F32Array2 {
    return rec.F32Array2 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4) }
}

pub fn write_f32_array2(address: usize, value: rec.F32Array2) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
}

pub fn read_f32_array3(address: usize) -> rec.F32Array3 {
    return rec.F32Array3 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4), item2: mem.load_f32(address + 8) }
}

pub fn write_f32_array3(address: usize, value: rec.F32Array3) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
    mem.store_f32(address + 8, value.item2)
}

pub fn read_f32_array4(address: usize) -> rec.F32Array4 {
    return rec.F32Array4 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4), item2: mem.load_f32(address + 8), item3: mem.load_f32(address + 12) }
}

pub fn write_f32_array4(address: usize, value: rec.F32Array4) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
    mem.store_f32(address + 8, value.item2)
    mem.store_f32(address + 12, value.item3)
}

pub fn read_f32_array6(address: usize) -> rec.F32Array6 {
    return rec.F32Array6 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4), item2: mem.load_f32(address + 8), item3: mem.load_f32(address + 12), item4: mem.load_f32(address + 16), item5: mem.load_f32(address + 20) }
}

pub fn write_f32_array6(address: usize, value: rec.F32Array6) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
    mem.store_f32(address + 8, value.item2)
    mem.store_f32(address + 12, value.item3)
    mem.store_f32(address + 16, value.item4)
    mem.store_f32(address + 20, value.item5)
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

pub fn read_f32_array9(address: usize) -> rec.F32Array9 {
    return rec.F32Array9 { item0: mem.load_f32(address), item1: mem.load_f32(address + 4), item2: mem.load_f32(address + 8), item3: mem.load_f32(address + 12), item4: mem.load_f32(address + 16), item5: mem.load_f32(address + 20), item6: mem.load_f32(address + 24), item7: mem.load_f32(address + 28), item8: mem.load_f32(address + 32) }
}

pub fn write_f32_array9(address: usize, value: rec.F32Array9) {
    mem.store_f32(address, value.item0)
    mem.store_f32(address + 4, value.item1)
    mem.store_f32(address + 8, value.item2)
    mem.store_f32(address + 12, value.item3)
    mem.store_f32(address + 16, value.item4)
    mem.store_f32(address + 20, value.item5)
    mem.store_f32(address + 24, value.item6)
    mem.store_f32(address + 28, value.item7)
    mem.store_f32(address + 32, value.item8)
}

pub fn read_f32x2(address: usize) -> rec.F32x2 {
    return rec.F32x2 { x: mem.load_f32(address), y: mem.load_f32(address + 4) }
}

pub fn write_f32x2(address: usize, value: rec.F32x2) {
    mem.store_f32(address, value.x)
    mem.store_f32(address + 4, value.y)
}

pub fn read_f32x3(address: usize) -> rec.F32x3 {
    return rec.F32x3 { x: mem.load_f32(address), y: mem.load_f32(address + 4), z: mem.load_f32(address + 8) }
}

pub fn write_f32x3(address: usize, value: rec.F32x3) {
    mem.store_f32(address, value.x)
    mem.store_f32(address + 4, value.y)
    mem.store_f32(address + 8, value.z)
}

pub fn read_f32x4(address: usize) -> rec.F32x4 {
    return rec.F32x4 { x: mem.load_f32(address), y: mem.load_f32(address + 4), z: mem.load_f32(address + 8), w: mem.load_f32(address + 12) }
}

pub fn write_f32x4(address: usize, value: rec.F32x4) {
    mem.store_f32(address, value.x)
    mem.store_f32(address + 4, value.y)
    mem.store_f32(address + 8, value.z)
    mem.store_f32(address + 12, value.w)
}

pub fn read_f32x4_array4(address: usize) -> rec.F32x4Array4 {
    return rec.F32x4Array4 { item0: read_f32x4(address), item1: read_f32x4(address + 16), item2: read_f32x4(address + 32), item3: read_f32x4(address + 48) }
}

pub fn write_f32x4_array4(address: usize, value: rec.F32x4Array4) {
    write_f32x4(address, value.item0)
    write_f32x4(address + 16, value.item1)
    write_f32x4(address + 32, value.item2)
    write_f32x4(address + 48, value.item3)
}

pub fn read_f32x8(address: usize) -> rec.F32x8 {
    return rec.F32x8 { lane0: mem.load_f32(address), lane1: mem.load_f32(address + 4), lane2: mem.load_f32(address + 8), lane3: mem.load_f32(address + 12), lane4: mem.load_f32(address + 16), lane5: mem.load_f32(address + 20), lane6: mem.load_f32(address + 24), lane7: mem.load_f32(address + 28) }
}

pub fn write_f32x8(address: usize, value: rec.F32x8) {
    mem.store_f32(address, value.lane0)
    mem.store_f32(address + 4, value.lane1)
    mem.store_f32(address + 8, value.lane2)
    mem.store_f32(address + 12, value.lane3)
    mem.store_f32(address + 16, value.lane4)
    mem.store_f32(address + 20, value.lane5)
    mem.store_f32(address + 24, value.lane6)
    mem.store_f32(address + 28, value.lane7)
}

pub fn read_f64_array3(address: usize) -> rec.F64Array3 {
    return rec.F64Array3 { item0: mem.load_f64(address), item1: mem.load_f64(address + 8), item2: mem.load_f64(address + 16) }
}

pub fn write_f64_array3(address: usize, value: rec.F64Array3) {
    mem.store_f64(address, value.item0)
    mem.store_f64(address + 8, value.item1)
    mem.store_f64(address + 16, value.item2)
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

pub fn read_film_options(address: usize) -> rec.FilmOptions {
    return rec.FilmOptions { white_balance: mem.load_f32(address), color_space: mem.load_usize(address + 8), n_buckets: mem.load_i32(address + 16), wavelength_min: mem.load_f32(address + 20), wavelength_max: mem.load_f32(address + 24) }
}

pub fn write_film_options(address: usize, value: rec.FilmOptions) {
    mem.store_f32(address, value.white_balance)
    mem.store_usize(address + 8, value.color_space)
    mem.store_i32(address + 16, value.n_buckets)
    mem.store_f32(address + 20, value.wavelength_min)
    mem.store_f32(address + 24, value.wavelength_max)
}

pub fn read_frame(address: usize) -> rec.Frame {
    return rec.Frame { x: read_vec3f(address), y: read_vec3f(address + 12), z: read_vec3f(address + 24) }
}

pub fn write_frame(address: usize, value: rec.Frame) {
    write_vec3f(address, value.x)
    write_vec3f(address + 12, value.y)
    write_vec3f(address + 24, value.z)
}

pub fn read_gpixel(address: usize) -> rec.GPixel {
    return rec.GPixel { weight: mem.load_f64(address), albedo: read_f64_array3(address + 8), geometry: read_f32_array13(address + 32), samples: mem.load_i64(address + 88), mean: read_f32_array3(address + 96), s: read_f32_array3(address + 108) }
}

pub fn write_gpixel(address: usize, value: rec.GPixel) {
    mem.store_f64(address, value.weight)
    write_f64_array3(address + 8, value.albedo)
    write_f32_array13(address + 32, value.geometry)
    mem.store_i64(address + 88, value.samples)
    write_f32_array3(address + 96, value.mean)
    write_f32_array3(address + 108, value.s)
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

pub fn read_i32_i32_f32_result(address: usize) -> rec.I32I32F32Result {
    return rec.I32I32F32Result { a: mem.load_i32(address), b: mem.load_i32(address + 4), c: mem.load_f32(address + 8) }
}

pub fn write_i32_i32_f32_result(address: usize, value: rec.I32I32F32Result) {
    mem.store_i32(address, value.a)
    mem.store_i32(address + 4, value.b)
    mem.store_f32(address + 8, value.c)
}

pub fn read_i32_i32_f32_result_array2(address: usize) -> rec.I32I32F32ResultArray2 {
    return rec.I32I32F32ResultArray2 { item0: read_i32_i32_f32_result(address), item1: read_i32_i32_f32_result(address + 12) }
}

pub fn write_i32_i32_f32_result_array2(address: usize, value: rec.I32I32F32ResultArray2) {
    write_i32_i32_f32_result(address, value.item0)
    write_i32_i32_f32_result(address + 12, value.item1)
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

pub fn read_img_meta(address: usize) -> rec.ImgMeta {
    return rec.ImgMeta { cs_id: mem.load_i32(address), has_full_res: mem.load_i32(address + 4), full_w: mem.load_i32(address + 8), full_h: mem.load_i32(address + 12), has_pixel_bounds: mem.load_i32(address + 16), xmin: mem.load_i32(address + 20), ymin: mem.load_i32(address + 24), xmax_excl: mem.load_i32(address + 28), ymax_excl: mem.load_i32(address + 32), has_render_time: mem.load_i32(address + 36), render_time: mem.load_f32(address + 40), has_spp: mem.load_i32(address + 44), spp: mem.load_i32(address + 48), has_mse: mem.load_i32(address + 52), mse: mem.load_f32(address + 56), custom_chroma: read_f32_array8(address + 60), transforms: mem.load_i32(address + 92), world_to_camera: read_square_matrix4(address + 96), world_to_ndc: read_square_matrix4(address + 160) }
}

pub fn write_img_meta(address: usize, value: rec.ImgMeta) {
    mem.store_i32(address, value.cs_id)
    mem.store_i32(address + 4, value.has_full_res)
    mem.store_i32(address + 8, value.full_w)
    mem.store_i32(address + 12, value.full_h)
    mem.store_i32(address + 16, value.has_pixel_bounds)
    mem.store_i32(address + 20, value.xmin)
    mem.store_i32(address + 24, value.ymin)
    mem.store_i32(address + 28, value.xmax_excl)
    mem.store_i32(address + 32, value.ymax_excl)
    mem.store_i32(address + 36, value.has_render_time)
    mem.store_f32(address + 40, value.render_time)
    mem.store_i32(address + 44, value.has_spp)
    mem.store_i32(address + 48, value.spp)
    mem.store_i32(address + 52, value.has_mse)
    mem.store_f32(address + 56, value.mse)
    write_f32_array8(address + 60, value.custom_chroma)
    mem.store_i32(address + 92, value.transforms)
    write_square_matrix4(address + 96, value.world_to_camera)
    write_square_matrix4(address + 160, value.world_to_ndc)
}

pub fn read_lbprim(address: usize) -> rec.LBPrim {
    return rec.LBPrim { index: mem.load_i32(address), bounds: read_light_bounds(address + 4) }
}

pub fn write_lbprim(address: usize, value: rec.LBPrim) {
    mem.store_i32(address, value.index)
    write_light_bounds(address + 4, value.bounds)
}

pub fn read_light_bounds(address: usize) -> rec.LightBounds {
    return rec.LightBounds { bounds: read_bounds3f(address), direction: read_vec3f(address + 24), flux: mem.load_f32(address + 36), cos_theta_o: mem.load_f32(address + 40), cos_theta_e: mem.load_f32(address + 44), two_sided: mem.load_i32(address + 48) }
}

pub fn write_light_bounds(address: usize, value: rec.LightBounds) {
    write_bounds3f(address, value.bounds)
    write_vec3f(address + 24, value.direction)
    mem.store_f32(address + 36, value.flux)
    mem.store_f32(address + 40, value.cos_theta_o)
    mem.store_f32(address + 44, value.cos_theta_e)
    mem.store_i32(address + 48, value.two_sided)
}

pub fn read_light_le_sample(address: usize) -> rec.LightLeSample {
    return rec.LightLeSample { radiance: read_f32x4(address), point: read_vec3f(address + 16), direction: read_vec3f(address + 28), normal: read_vec3f(address + 40), position_pdf: mem.load_f32(address + 52), direction_pdf: mem.load_f32(address + 56), has_normal: mem.load_i32(address + 60), valid: mem.load_i32(address + 64), position_error: read_vec3f(address + 68), uv: read_vec2f(address + 80) }
}

pub fn write_light_le_sample(address: usize, value: rec.LightLeSample) {
    write_f32x4(address, value.radiance)
    write_vec3f(address + 16, value.point)
    write_vec3f(address + 28, value.direction)
    write_vec3f(address + 40, value.normal)
    mem.store_f32(address + 52, value.position_pdf)
    mem.store_f32(address + 56, value.direction_pdf)
    mem.store_i32(address + 60, value.has_normal)
    mem.store_i32(address + 64, value.valid)
    write_vec3f(address + 68, value.position_error)
    write_vec2f(address + 80, value.uv)
}

pub fn read_linear_bvhnode(address: usize) -> rec.LinearBVHNode {
    return rec.LinearBVHNode { bounds: read_bounds3f(address), offset: mem.load_i32(address + 24), count: mem.load_i16(address + 28), axis: mem.load_u8(address + 30), flags: mem.load_u8(address + 31) }
}

pub fn write_linear_bvhnode(address: usize, value: rec.LinearBVHNode) {
    write_bounds3f(address, value.bounds)
    mem.store_i32(address + 24, value.offset)
    mem.store_i16(address + 28, value.count)
    mem.store_u8(address + 30, value.axis)
    mem.store_u8(address + 31, value.flags)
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
    return rec.MBVH8Node { origin: read_f32_array3(address), valid_mask_f: mem.load_i32(address + 12), scale: read_f32_array3(address + 16), pad0: mem.load_i32(address + 28), qx: read_bytex8_array2(address + 32), qy: read_bytex8_array2(address + 48), qz: read_bytex8_array2(address + 64), child_idx: read_i32_array8(address + 80), child_meta: read_i16_array8(address + 112) }
}

pub fn write_mbvh8_node(address: usize, value: rec.MBVH8Node) {
    write_f32_array3(address, value.origin)
    mem.store_i32(address + 12, value.valid_mask_f)
    write_f32_array3(address + 16, value.scale)
    mem.store_i32(address + 28, value.pad0)
    write_bytex8_array2(address + 32, value.qx)
    write_bytex8_array2(address + 48, value.qy)
    write_bytex8_array2(address + 64, value.qz)
    write_i32_array8(address + 80, value.child_idx)
    write_i16_array8(address + 112, value.child_meta)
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
    return rec.MortonPrim { primitive: mem.load_i32(address), morton: mem.load_i32(address + 4), offset: mem.load_i32(address + 8), bounds: read_bounds3f(address + 12), centroid: read_vec3f(address + 36) }
}

pub fn write_morton_prim(address: usize, value: rec.MortonPrim) {
    mem.store_i32(address, value.primitive)
    mem.store_i32(address + 4, value.morton)
    mem.store_i32(address + 8, value.offset)
    write_bounds3f(address + 12, value.bounds)
    write_vec3f(address + 36, value.centroid)
}

pub fn read_pbrt_bvh(address: usize) -> rec.PbrtBVH {
    return rec.PbrtBVH { nodes: mem.load_usize(address), n_nodes: mem.load_i32(address + 8), prims: mem.load_usize(address + 16), n_prims: mem.load_i32(address + 24), meshes: mem.load_usize(address + 32), n_meshes: mem.load_i32(address + 40), world_bounds: read_bounds3f(address + 44), shapes: mem.load_usize(address + 72), n_shapes: mem.load_i32(address + 80), curves: mem.load_usize(address + 88), n_curves: mem.load_i32(address + 96), kdtree: mem.load_usize(address + 104) }
}

pub fn write_pbrt_bvh(address: usize, value: rec.PbrtBVH) {
    mem.store_usize(address, value.nodes)
    mem.store_i32(address + 8, value.n_nodes)
    mem.store_usize(address + 16, value.prims)
    mem.store_i32(address + 24, value.n_prims)
    mem.store_usize(address + 32, value.meshes)
    mem.store_i32(address + 40, value.n_meshes)
    write_bounds3f(address + 44, value.world_bounds)
    mem.store_usize(address + 72, value.shapes)
    mem.store_i32(address + 80, value.n_shapes)
    mem.store_usize(address + 88, value.curves)
    mem.store_i32(address + 96, value.n_curves)
    mem.store_usize(address + 104, value.kdtree)
}

pub fn read_pbrt_cam_min_diff(address: usize) -> rec.PbrtCamMinDiff {
    return rec.PbrtCamMinDiff { dx_position: read_vec3f(address), dy_position: read_vec3f(address + 12), dx_direction: read_vec3f(address + 24), dy_direction: read_vec3f(address + 36) }
}

pub fn write_pbrt_cam_min_diff(address: usize, value: rec.PbrtCamMinDiff) {
    write_vec3f(address, value.dx_position)
    write_vec3f(address + 12, value.dy_position)
    write_vec3f(address + 24, value.dx_direction)
    write_vec3f(address + 36, value.dy_direction)
}

pub fn read_pbrt_camera(address: usize) -> rec.PbrtCamera {
    return rec.PbrtCamera { kind: mem.load_i32(address), has_screen_window: mem.load_i32(address + 4), motion: mem.load_usize(address + 8), render_from_camera: read_transform(address + 16), fov: mem.load_f32(address + 144), tan_half_fov: mem.load_f32(address + 148), screen_x0: mem.load_f32(address + 152), screen_x1: mem.load_f32(address + 156), screen_y0: mem.load_f32(address + 160), screen_y1: mem.load_f32(address + 164), lens_radius: mem.load_f32(address + 168), focal_distance: mem.load_f32(address + 172), shutter_open: mem.load_f32(address + 176), shutter_close: mem.load_f32(address + 180), res_x: mem.load_i32(address + 184), res_y: mem.load_i32(address + 188), medium_id: mem.load_i32(address + 192), render_origin: read_vec3f(address + 196) }
}

pub fn write_pbrt_camera(address: usize, value: rec.PbrtCamera) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.has_screen_window)
    mem.store_usize(address + 8, value.motion)
    write_transform(address + 16, value.render_from_camera)
    mem.store_f32(address + 144, value.fov)
    mem.store_f32(address + 148, value.tan_half_fov)
    mem.store_f32(address + 152, value.screen_x0)
    mem.store_f32(address + 156, value.screen_x1)
    mem.store_f32(address + 160, value.screen_y0)
    mem.store_f32(address + 164, value.screen_y1)
    mem.store_f32(address + 168, value.lens_radius)
    mem.store_f32(address + 172, value.focal_distance)
    mem.store_f32(address + 176, value.shutter_open)
    mem.store_f32(address + 180, value.shutter_close)
    mem.store_i32(address + 184, value.res_x)
    mem.store_i32(address + 188, value.res_y)
    mem.store_i32(address + 192, value.medium_id)
    write_vec3f(address + 196, value.render_origin)
}

pub fn read_pbrt_film(address: usize) -> rec.PbrtFilm {
    return rec.PbrtFilm { width: mem.load_i32(address), height: mem.load_i32(address + 4), x0: mem.load_i32(address + 8), y0: mem.load_i32(address + 12), x1: mem.load_i32(address + 16), y1: mem.load_i32(address + 20), imaging_ratio: mem.load_f32(address + 24), max_component: mem.load_f32(address + 28), flags: mem.load_i32(address + 32), pixels: mem.load_usize(address + 40), splats: mem.load_usize(address + 48), pixel_filter: read_pbrt_filter(address + 56), options: read_film_options(address + 80), aux: mem.load_usize(address + 112) }
}

pub fn write_pbrt_film(address: usize, value: rec.PbrtFilm) {
    mem.store_i32(address, value.width)
    mem.store_i32(address + 4, value.height)
    mem.store_i32(address + 8, value.x0)
    mem.store_i32(address + 12, value.y0)
    mem.store_i32(address + 16, value.x1)
    mem.store_i32(address + 20, value.y1)
    mem.store_f32(address + 24, value.imaging_ratio)
    mem.store_f32(address + 28, value.max_component)
    mem.store_i32(address + 32, value.flags)
    mem.store_usize(address + 40, value.pixels)
    mem.store_usize(address + 48, value.splats)
    write_pbrt_filter(address + 56, value.pixel_filter)
    write_film_options(address + 80, value.options)
    mem.store_usize(address + 112, value.aux)
}

pub fn read_pbrt_filter(address: usize) -> rec.PbrtFilter {
    return rec.PbrtFilter { kind: mem.load_i32(address), radius_x: mem.load_f32(address + 4), radius_y: mem.load_f32(address + 8), param_a: mem.load_f32(address + 12), param_b: mem.load_f32(address + 16) }
}

pub fn write_pbrt_filter(address: usize, value: rec.PbrtFilter) {
    mem.store_i32(address, value.kind)
    mem.store_f32(address + 4, value.radius_x)
    mem.store_f32(address + 8, value.radius_y)
    mem.store_f32(address + 12, value.param_a)
    mem.store_f32(address + 16, value.param_b)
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
    return rec.PbrtInstance { prototype_bvh: mem.load_usize(address), world_from_object: read_transform(address + 16), swaps_handedness: mem.load_i32(address + 144), motion: mem.load_usize(address + 152) }
}

pub fn write_pbrt_instance(address: usize, value: rec.PbrtInstance) {
    mem.store_usize(address, value.prototype_bvh)
    write_transform(address + 16, value.world_from_object)
    mem.store_i32(address + 144, value.swaps_handedness)
    mem.store_usize(address + 152, value.motion)
}

pub fn read_pbrt_light(address: usize) -> rec.PbrtLight {
    return rec.PbrtLight { kind: mem.load_i32(address), render_from_light: read_transform(address + 16), rgb: read_vec3f(address + 144), scale: mem.load_f32(address + 156), position_or_direction: read_vec3f(address + 160), direction: read_vec3f(address + 172), p0: mem.load_f32(address + 184), p1: mem.load_f32(address + 188), mesh_id: mem.load_i32(address + 192), flags: mem.load_i32(address + 196), medium_id: mem.load_i32(address + 200), aux: mem.load_usize(address + 208), full_distribution: mem.load_usize(address + 216), compensated_distribution: mem.load_usize(address + 224), scene_center: read_vec3f(address + 232), photometric_proxy: mem.load_f32(address + 244), polynomial: read_f32_array4(address + 248), spectrum_kind: mem.load_i32(address + 264), spectrum_table: mem.load_usize(address + 272) }
}

pub fn write_pbrt_light(address: usize, value: rec.PbrtLight) {
    mem.store_i32(address, value.kind)
    write_transform(address + 16, value.render_from_light)
    write_vec3f(address + 144, value.rgb)
    mem.store_f32(address + 156, value.scale)
    write_vec3f(address + 160, value.position_or_direction)
    write_vec3f(address + 172, value.direction)
    mem.store_f32(address + 184, value.p0)
    mem.store_f32(address + 188, value.p1)
    mem.store_i32(address + 192, value.mesh_id)
    mem.store_i32(address + 196, value.flags)
    mem.store_i32(address + 200, value.medium_id)
    mem.store_usize(address + 208, value.aux)
    mem.store_usize(address + 216, value.full_distribution)
    mem.store_usize(address + 224, value.compensated_distribution)
    write_vec3f(address + 232, value.scene_center)
    mem.store_f32(address + 244, value.photometric_proxy)
    write_f32_array4(address + 248, value.polynomial)
    mem.store_i32(address + 264, value.spectrum_kind)
    mem.store_usize(address + 272, value.spectrum_table)
}

pub fn read_pbrt_light_array2(address: usize) -> rec.PbrtLightArray2 {
    return rec.PbrtLightArray2 { item0: read_pbrt_light(address), item1: read_pbrt_light(address + 288) }
}

pub fn write_pbrt_light_array2(address: usize, value: rec.PbrtLightArray2) {
    write_pbrt_light(address, value.item0)
    write_pbrt_light(address + 288, value.item1)
}

pub fn read_pbrt_light_array4(address: usize) -> rec.PbrtLightArray4 {
    return rec.PbrtLightArray4 { item0: read_pbrt_light(address), item1: read_pbrt_light(address + 288), item2: read_pbrt_light(address + 576), item3: read_pbrt_light(address + 864) }
}

pub fn write_pbrt_light_array4(address: usize, value: rec.PbrtLightArray4) {
    write_pbrt_light(address, value.item0)
    write_pbrt_light(address + 288, value.item1)
    write_pbrt_light(address + 576, value.item2)
    write_pbrt_light(address + 864, value.item3)
}

pub fn read_pbrt_light_array6(address: usize) -> rec.PbrtLightArray6 {
    return rec.PbrtLightArray6 { item0: read_pbrt_light(address), item1: read_pbrt_light(address + 288), item2: read_pbrt_light(address + 576), item3: read_pbrt_light(address + 864), item4: read_pbrt_light(address + 1152), item5: read_pbrt_light(address + 1440) }
}

pub fn write_pbrt_light_array6(address: usize, value: rec.PbrtLightArray6) {
    write_pbrt_light(address, value.item0)
    write_pbrt_light(address + 288, value.item1)
    write_pbrt_light(address + 576, value.item2)
    write_pbrt_light(address + 864, value.item3)
    write_pbrt_light(address + 1152, value.item4)
    write_pbrt_light(address + 1440, value.item5)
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
    return rec.PbrtMaterial { kind: mem.load_i32(address), texture0: mem.load_i32(address + 4), texture1: mem.load_i32(address + 8), texture2: mem.load_i32(address + 12), rgb0: read_vec3f(address + 16), rgb1: read_vec3f(address + 28), rgb2: read_vec3f(address + 40), roughness_u: mem.load_f32(address + 52), roughness_v: mem.load_f32(address + 56), eta: mem.load_f32(address + 60), param0: mem.load_f32(address + 64), param1: mem.load_f32(address + 68), remap_roughness: mem.load_i32(address + 72), baked0: read_f32_array4(address + 76), baked1: read_f32_array4(address + 92), baked2: read_f32_array4(address + 108), baked3: read_f32_array4(address + 124), baked_flags: mem.load_i32(address + 140), rgb_spaces: read_addr_array3(address + 144), seed: mem.load_i32(address + 168), sample_count: mem.load_i32(address + 172), max_depth: mem.load_i32(address + 176), texture3: mem.load_i32(address + 180), texture4: mem.load_i32(address + 184), layer_params: read_i32_i32_f32_result_array2(address + 188), layer_flags: mem.load_i32(address + 212), spectra: mem.load_usize(address + 216) }
}

pub fn write_pbrt_material(address: usize, value: rec.PbrtMaterial) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.texture0)
    mem.store_i32(address + 8, value.texture1)
    mem.store_i32(address + 12, value.texture2)
    write_vec3f(address + 16, value.rgb0)
    write_vec3f(address + 28, value.rgb1)
    write_vec3f(address + 40, value.rgb2)
    mem.store_f32(address + 52, value.roughness_u)
    mem.store_f32(address + 56, value.roughness_v)
    mem.store_f32(address + 60, value.eta)
    mem.store_f32(address + 64, value.param0)
    mem.store_f32(address + 68, value.param1)
    mem.store_i32(address + 72, value.remap_roughness)
    write_f32_array4(address + 76, value.baked0)
    write_f32_array4(address + 92, value.baked1)
    write_f32_array4(address + 108, value.baked2)
    write_f32_array4(address + 124, value.baked3)
    mem.store_i32(address + 140, value.baked_flags)
    write_addr_array3(address + 144, value.rgb_spaces)
    mem.store_i32(address + 168, value.seed)
    mem.store_i32(address + 172, value.sample_count)
    mem.store_i32(address + 176, value.max_depth)
    mem.store_i32(address + 180, value.texture3)
    mem.store_i32(address + 184, value.texture4)
    write_i32_i32_f32_result_array2(address + 188, value.layer_params)
    mem.store_i32(address + 212, value.layer_flags)
    mem.store_usize(address + 216, value.spectra)
}

pub fn read_pbrt_prepared_bsdf(address: usize) -> rec.PbrtPreparedBSDF {
    return rec.PbrtPreparedBSDF { kind: mem.load_i32(address), flags: mem.load_i32(address + 4), f0: mem.load_f32(address + 8), f1: mem.load_f32(address + 12), frame: read_frame(address + 16), wo_local: read_vec3f(address + 52), distribution0: read_trowbridge_reitz(address + 64), distribution1: read_trowbridge_reitz(address + 72), spec0: read_f32x4(address + 80), spec1: read_f32x4(address + 96), spec2: read_f32x4(address + 112), material: mem.load_usize(address + 128), coating_g: mem.load_f32(address + 136), wo_pdf: read_vec3f(address + 140) }
}

pub fn write_pbrt_prepared_bsdf(address: usize, value: rec.PbrtPreparedBSDF) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.flags)
    mem.store_f32(address + 8, value.f0)
    mem.store_f32(address + 12, value.f1)
    write_frame(address + 16, value.frame)
    write_vec3f(address + 52, value.wo_local)
    write_trowbridge_reitz(address + 64, value.distribution0)
    write_trowbridge_reitz(address + 72, value.distribution1)
    write_f32x4(address + 80, value.spec0)
    write_f32x4(address + 96, value.spec1)
    write_f32x4(address + 112, value.spec2)
    mem.store_usize(address + 128, value.material)
    mem.store_f32(address + 136, value.coating_g)
    write_vec3f(address + 140, value.wo_pdf)
}

pub fn read_pbrt_proc_tex_data(address: usize) -> rec.PbrtProcTexData {
    return rec.PbrtProcTexData { tex_a: mem.load_i32(address), tex_b: mem.load_i32(address + 4), tex_c: mem.load_i32(address + 8), octaves_or_dim: mem.load_i32(address + 12), c0: read_vec3f(address + 16), c1: read_vec3f(address + 28), v10: read_vec3f(address + 40), v11: read_vec3f(address + 52), p0: mem.load_f32(address + 64), p1: mem.load_f32(address + 68), p2: mem.load_f32(address + 72), p3: mem.load_f32(address + 76), texture_from_render: read_square_matrix4(address + 80), mapping_u: read_vec3f(address + 144), mapping_v: read_vec3f(address + 156), mapping_kind: mem.load_i32(address + 168) }
}

pub fn write_pbrt_proc_tex_data(address: usize, value: rec.PbrtProcTexData) {
    mem.store_i32(address, value.tex_a)
    mem.store_i32(address + 4, value.tex_b)
    mem.store_i32(address + 8, value.tex_c)
    mem.store_i32(address + 12, value.octaves_or_dim)
    write_vec3f(address + 16, value.c0)
    write_vec3f(address + 28, value.c1)
    write_vec3f(address + 40, value.v10)
    write_vec3f(address + 52, value.v11)
    mem.store_f32(address + 64, value.p0)
    mem.store_f32(address + 68, value.p1)
    mem.store_f32(address + 72, value.p2)
    mem.store_f32(address + 76, value.p3)
    write_square_matrix4(address + 80, value.texture_from_render)
    write_vec3f(address + 144, value.mapping_u)
    write_vec3f(address + 156, value.mapping_v)
    mem.store_i32(address + 168, value.mapping_kind)
}

pub fn read_pbrt_ray_diff(address: usize) -> rec.PbrtRayDiff {
    return rec.PbrtRayDiff { rx_origin: read_vec3f(address), ry_origin: read_vec3f(address + 12), rx_direction: read_vec3f(address + 24), ry_direction: read_vec3f(address + 36) }
}

pub fn write_pbrt_ray_diff(address: usize, value: rec.PbrtRayDiff) {
    write_vec3f(address, value.rx_origin)
    write_vec3f(address + 12, value.ry_origin)
    write_vec3f(address + 24, value.rx_direction)
    write_vec3f(address + 36, value.ry_direction)
}

pub fn read_pbrt_scene(address: usize) -> rec.PbrtScene {
    return rec.PbrtScene { camera: read_pbrt_camera(address), film: read_pbrt_film(address + 208), sampler_kind: mem.load_i32(address + 328), spp: mem.load_i32(address + 332), integrator_kind: mem.load_i32(address + 336), max_depth: mem.load_i32(address + 340), light_sampler_kind: mem.load_i32(address + 344), output_filename: mem.load_usize(address + 352), base_dir: mem.load_usize(address + 360), meshes: mem.load_usize(address + 368), n_meshes: mem.load_i32(address + 376), cap_meshes: mem.load_i32(address + 380), textures: mem.load_usize(address + 384), n_textures: mem.load_i32(address + 392), cap_textures: mem.load_i32(address + 396), materials: mem.load_usize(address + 400), n_materials: mem.load_i32(address + 408), cap_materials: mem.load_i32(address + 412), lights: mem.load_usize(address + 416), n_lights: mem.load_i32(address + 424), cap_lights: mem.load_i32(address + 428), bvh: read_pbrt_bvh(address + 432), light_sampler: read_pbrt_light_sampler(address + 544), media: mem.load_usize(address + 648), n_media: mem.load_i32(address + 656), cap_media: mem.load_i32(address + 660), curves: mem.load_usize(address + 664), n_curves: mem.load_i32(address + 672), n_curve_parents: mem.load_i32(address + 676), shapes: mem.load_usize(address + 680), n_shapes: mem.load_i32(address + 688), cap_shapes: mem.load_i32(address + 692), seed: mem.load_i32(address + 696), use_wavefront: mem.load_i32(address + 700), extra_int: mem.load_i32(address + 704), extra_float: mem.load_f32(address + 708), images: mem.load_usize(address + 712), n_images: mem.load_i32(address + 720), cap_images: mem.load_i32(address + 724), infinite_light_ids: mem.load_usize(address + 728), n_infinite_lights: mem.load_i32(address + 736), accel_kind: mem.load_i32(address + 740), accel_aux: mem.load_usize(address + 744), chains_or_permutation_seed: mem.load_i32(address + 752), large_step_probability: mem.load_f32(address + 756), randomization: mem.load_i32(address + 760), grid_width: mem.load_i32(address + 764), disable_stratified_jitter: mem.load_i32(address + 768), disabled_jitter_mask: mem.load_i32(address + 772), regularize: mem.load_i32(address + 776) }
}

pub fn write_pbrt_scene(address: usize, value: rec.PbrtScene) {
    write_pbrt_camera(address, value.camera)
    write_pbrt_film(address + 208, value.film)
    mem.store_i32(address + 328, value.sampler_kind)
    mem.store_i32(address + 332, value.spp)
    mem.store_i32(address + 336, value.integrator_kind)
    mem.store_i32(address + 340, value.max_depth)
    mem.store_i32(address + 344, value.light_sampler_kind)
    mem.store_usize(address + 352, value.output_filename)
    mem.store_usize(address + 360, value.base_dir)
    mem.store_usize(address + 368, value.meshes)
    mem.store_i32(address + 376, value.n_meshes)
    mem.store_i32(address + 380, value.cap_meshes)
    mem.store_usize(address + 384, value.textures)
    mem.store_i32(address + 392, value.n_textures)
    mem.store_i32(address + 396, value.cap_textures)
    mem.store_usize(address + 400, value.materials)
    mem.store_i32(address + 408, value.n_materials)
    mem.store_i32(address + 412, value.cap_materials)
    mem.store_usize(address + 416, value.lights)
    mem.store_i32(address + 424, value.n_lights)
    mem.store_i32(address + 428, value.cap_lights)
    write_pbrt_bvh(address + 432, value.bvh)
    write_pbrt_light_sampler(address + 544, value.light_sampler)
    mem.store_usize(address + 648, value.media)
    mem.store_i32(address + 656, value.n_media)
    mem.store_i32(address + 660, value.cap_media)
    mem.store_usize(address + 664, value.curves)
    mem.store_i32(address + 672, value.n_curves)
    mem.store_i32(address + 676, value.n_curve_parents)
    mem.store_usize(address + 680, value.shapes)
    mem.store_i32(address + 688, value.n_shapes)
    mem.store_i32(address + 692, value.cap_shapes)
    mem.store_i32(address + 696, value.seed)
    mem.store_i32(address + 700, value.use_wavefront)
    mem.store_i32(address + 704, value.extra_int)
    mem.store_f32(address + 708, value.extra_float)
    mem.store_usize(address + 712, value.images)
    mem.store_i32(address + 720, value.n_images)
    mem.store_i32(address + 724, value.cap_images)
    mem.store_usize(address + 728, value.infinite_light_ids)
    mem.store_i32(address + 736, value.n_infinite_lights)
    mem.store_i32(address + 740, value.accel_kind)
    mem.store_usize(address + 744, value.accel_aux)
    mem.store_i32(address + 752, value.chains_or_permutation_seed)
    mem.store_f32(address + 756, value.large_step_probability)
    mem.store_i32(address + 760, value.randomization)
    mem.store_i32(address + 764, value.grid_width)
    mem.store_i32(address + 768, value.disable_stratified_jitter)
    mem.store_i32(address + 772, value.disabled_jitter_mask)
    mem.store_i32(address + 776, value.regularize)
}

pub fn read_pbrt_shape(address: usize) -> rec.PbrtShape {
    return rec.PbrtShape { kind: mem.load_i32(address), render_from_object: read_transform(address + 16), p0: mem.load_f32(address + 144), p1: mem.load_f32(address + 148), p2: mem.load_f32(address + 152), p3: mem.load_f32(address + 156), p4: mem.load_f32(address + 160), p5: mem.load_f32(address + 164), extra: mem.load_usize(address + 168), mat_id: mem.load_i32(address + 176), area_light_id: mem.load_i32(address + 180), reverse_orient: mem.load_i32(address + 184), swaps_handedness: mem.load_i32(address + 188), inside_med_id: mem.load_i32(address + 192), outside_med_id: mem.load_i32(address + 196) }
}

pub fn write_pbrt_shape(address: usize, value: rec.PbrtShape) {
    mem.store_i32(address, value.kind)
    write_transform(address + 16, value.render_from_object)
    mem.store_f32(address + 144, value.p0)
    mem.store_f32(address + 148, value.p1)
    mem.store_f32(address + 152, value.p2)
    mem.store_f32(address + 156, value.p3)
    mem.store_f32(address + 160, value.p4)
    mem.store_f32(address + 164, value.p5)
    mem.store_usize(address + 168, value.extra)
    mem.store_i32(address + 176, value.mat_id)
    mem.store_i32(address + 180, value.area_light_id)
    mem.store_i32(address + 184, value.reverse_orient)
    mem.store_i32(address + 188, value.swaps_handedness)
    mem.store_i32(address + 192, value.inside_med_id)
    mem.store_i32(address + 196, value.outside_med_id)
}

pub fn read_pbrt_texture(address: usize) -> rec.PbrtTexture {
    return rec.PbrtTexture { kind: mem.load_i32(address), flags: mem.load_i32(address + 4), value: read_vec3f(address + 8), u_scale: mem.load_f32(address + 20), v_scale: mem.load_f32(address + 24), u_offset: mem.load_f32(address + 28), v_offset: mem.load_f32(address + 32), mip_map: mem.load_usize(address + 40), extra: mem.load_usize(address + 48), rgb_space: mem.load_usize(address + 56) }
}

pub fn write_pbrt_texture(address: usize, value: rec.PbrtTexture) {
    mem.store_i32(address, value.kind)
    mem.store_i32(address + 4, value.flags)
    write_vec3f(address + 8, value.value)
    mem.store_f32(address + 20, value.u_scale)
    mem.store_f32(address + 24, value.v_scale)
    mem.store_f32(address + 28, value.u_offset)
    mem.store_f32(address + 32, value.v_offset)
    mem.store_usize(address + 40, value.mip_map)
    mem.store_usize(address + 48, value.extra)
    mem.store_usize(address + 56, value.rgb_space)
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
    return rec.Portal { resolution: mem.load_i32(address), frame: read_frame(address + 4), rgb: mem.load_usize(address + 40), summed_area_table: mem.load_usize(address + 48) }
}

pub fn write_portal(address: usize, value: rec.Portal) {
    mem.store_i32(address, value.resolution)
    write_frame(address + 4, value.frame)
    mem.store_usize(address + 40, value.rgb)
    mem.store_usize(address + 48, value.summed_area_table)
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
    return rec.RGBColorSpace { red: read_vec2f(address), green: read_vec2f(address + 8), blue: read_vec2f(address + 16), white: read_vec2f(address + 24), xyz_from_rgb: read_square_matrix3(address + 32), rgb_from_xyz: read_square_matrix3(address + 68), illuminant: mem.load_usize(address + 104), spectrum_table: mem.load_usize(address + 112) }
}

pub fn write_rgbcolor_space(address: usize, value: rec.RGBColorSpace) {
    write_vec2f(address, value.red)
    write_vec2f(address + 8, value.green)
    write_vec2f(address + 16, value.blue)
    write_vec2f(address + 24, value.white)
    write_square_matrix3(address + 32, value.xyz_from_rgb)
    write_square_matrix3(address + 68, value.rgb_from_xyz)
    mem.store_usize(address + 104, value.illuminant)
    mem.store_usize(address + 112, value.spectrum_table)
}

pub fn read_sppmdeposit(address: usize) -> rec.SPPMDeposit {
    return rec.SPPMDeposit { pixel: mem.load_i32(address), value: read_vec3f(address + 4) }
}

pub fn write_sppmdeposit(address: usize, value: rec.SPPMDeposit) {
    mem.store_i32(address, value.pixel)
    write_vec3f(address + 4, value.value)
}

pub fn read_sampled_wavelengths(address: usize) -> rec.SampledWavelengths {
    return rec.SampledWavelengths { lambda: read_f32x4(address), density: read_f32x4(address + 16) }
}

pub fn write_sampled_wavelengths(address: usize, value: rec.SampledWavelengths) {
    write_f32x4(address, value.lambda)
    write_f32x4(address + 16, value.density)
}

pub fn read_square_matrix3(address: usize) -> rec.SquareMatrix3 {
    return rec.SquareMatrix3 { elements: read_f32_array9(address) }
}

pub fn write_square_matrix3(address: usize, value: rec.SquareMatrix3) {
    write_f32_array9(address, value.elements)
}

pub fn read_square_matrix4(address: usize) -> rec.SquareMatrix4 {
    return rec.SquareMatrix4 { rows: read_f32x4_array4(address) }
}

pub fn write_square_matrix4(address: usize, value: rec.SquareMatrix4) {
    write_f32x4_array4(address, value.rows)
}

pub fn read_surface_interaction(address: usize) -> rec.SurfaceInteraction {
    return rec.SurfaceInteraction { p: read_vec3f(address), error: read_vec3f(address + 12), wo: read_vec3f(address + 24), normal: read_vec3f(address + 36), shading_normal: read_vec3f(address + 48), dpdu: read_vec3f(address + 60), dpdv: read_vec3f(address + 72), uv: read_vec2f(address + 84), t: mem.load_f32(address + 92), material: mem.load_i32(address + 96), light: mem.load_i32(address + 100), mesh: mem.load_i32(address + 104), face: mem.load_i32(address + 108), inside: mem.load_i32(address + 112), outside: mem.load_i32(address + 116), dndu: read_vec3f(address + 120), dndv: read_vec3f(address + 132), shading_dpdu: read_vec3f(address + 144), shading_dpdv: read_vec3f(address + 156) }
}

pub fn write_surface_interaction(address: usize, value: rec.SurfaceInteraction) {
    write_vec3f(address, value.p)
    write_vec3f(address + 12, value.error)
    write_vec3f(address + 24, value.wo)
    write_vec3f(address + 36, value.normal)
    write_vec3f(address + 48, value.shading_normal)
    write_vec3f(address + 60, value.dpdu)
    write_vec3f(address + 72, value.dpdv)
    write_vec2f(address + 84, value.uv)
    mem.store_f32(address + 92, value.t)
    mem.store_i32(address + 96, value.material)
    mem.store_i32(address + 100, value.light)
    mem.store_i32(address + 104, value.mesh)
    mem.store_i32(address + 108, value.face)
    mem.store_i32(address + 112, value.inside)
    mem.store_i32(address + 116, value.outside)
    write_vec3f(address + 120, value.dndu)
    write_vec3f(address + 132, value.dndv)
    write_vec3f(address + 144, value.shading_dpdu)
    write_vec3f(address + 156, value.shading_dpdv)
}

fn read_derivatives(address: usize, ng: rec.Vec3f) -> rec.TextureDiffs {
    return rec.TextureDiffs { uv: read_f32x4(address), dpdx: read_vec3f(address + 16), dpdy: read_vec3f(address + 28), geometric_normal: ng }
}

fn write_derivatives(address: usize, value: rec.TextureDiffs) {
    write_f32x4(address, value.uv)
    write_vec3f(address + 16, value.dpdx)
    write_vec3f(address + 28, value.dpdy)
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
    return read_derivatives(address, read_vec3f(address + 40))
}

pub fn write_texture_diffs(address: usize, value: rec.TextureDiffs) {
    write_derivatives(address, value)
    write_vec3f(address + 40, value.geometric_normal)
}

pub fn read_transform(address: usize) -> rec.Transform {
    return rec.Transform { matrix: read_square_matrix4(address), inverse: read_square_matrix4(address + 64) }
}

pub fn write_transform(address: usize, value: rec.Transform) {
    write_square_matrix4(address, value.matrix)
    write_square_matrix4(address + 64, value.inverse)
}

pub fn read_tri_quad_mesh(address: usize) -> rec.TriQuadMesh {
    return rec.TriQuadMesh { n_vertices: mem.load_i32(address), cap_vertices: mem.load_i32(address + 4), positions: mem.load_usize(address + 8), normals: mem.load_usize(address + 16), uv: mem.load_usize(address + 24), n_triangles: mem.load_i32(address + 32), cap_triangles: mem.load_i32(address + 36), triangles: mem.load_usize(address + 40), n_quads: mem.load_i32(address + 48), cap_quads: mem.load_i32(address + 52), quads: mem.load_usize(address + 56), n_faces: mem.load_i32(address + 64), cap_faces: mem.load_i32(address + 68), faces: mem.load_usize(address + 72) }
}

pub fn write_tri_quad_mesh(address: usize, value: rec.TriQuadMesh) {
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

pub fn read_trowbridge_reitz(address: usize) -> rec.TrowbridgeReitz {
    return rec.TrowbridgeReitz { alpha_x: mem.load_f32(address), alpha_y: mem.load_f32(address + 4) }
}

pub fn write_trowbridge_reitz(address: usize, value: rec.TrowbridgeReitz) {
    mem.store_f32(address, value.alpha_x)
    mem.store_f32(address + 4, value.alpha_y)
}

pub fn read_vec2f(address: usize) -> rec.Vec2f {
    return rec.Vec2f { x: mem.load_f32(address), y: mem.load_f32(address + 4) }
}

pub fn write_vec2f(address: usize, value: rec.Vec2f) {
    mem.store_f32(address, value.x)
    mem.store_f32(address + 4, value.y)
}

pub fn read_vec2f_array3(address: usize) -> rec.Vec2fArray3 {
    return rec.Vec2fArray3 { item0: read_vec2f(address), item1: read_vec2f(address + 8), item2: read_vec2f(address + 16) }
}

pub fn write_vec2f_array3(address: usize, value: rec.Vec2fArray3) {
    write_vec2f(address, value.item0)
    write_vec2f(address + 8, value.item1)
    write_vec2f(address + 16, value.item2)
}

pub fn read_vec3f(address: usize) -> rec.Vec3f {
    return rec.Vec3f { x: mem.load_f32(address), y: mem.load_f32(address + 4), z: mem.load_f32(address + 8) }
}

pub fn write_vec3f(address: usize, value: rec.Vec3f) {
    mem.store_f32(address, value.x)
    mem.store_f32(address + 4, value.y)
    mem.store_f32(address + 8, value.z)
}

pub fn read_vec3f_array3(address: usize) -> rec.Vec3fArray3 {
    return rec.Vec3fArray3 { item0: read_vec3f(address), item1: read_vec3f(address + 12), item2: read_vec3f(address + 24) }
}

pub fn write_vec3f_array3(address: usize, value: rec.Vec3fArray3) {
    write_vec3f(address, value.item0)
    write_vec3f(address + 12, value.item1)
    write_vec3f(address + 24, value.item2)
}

pub fn read_vec3f_array4(address: usize) -> rec.Vec3fArray4 {
    return rec.Vec3fArray4 { item0: read_vec3f(address), item1: read_vec3f(address + 12), item2: read_vec3f(address + 24), item3: read_vec3f(address + 36) }
}

pub fn write_vec3f_array4(address: usize, value: rec.Vec3fArray4) {
    write_vec3f(address, value.item0)
    write_vec3f(address + 12, value.item1)
    write_vec3f(address + 24, value.item2)
    write_vec3f(address + 36, value.item3)
}

pub fn read_visible(address: usize) -> rec.Visible {
    return rec.Visible { valid: mem.load_i32(address), geometry: read_f32_array13(address + 4), rho: read_f32x4(address + 64) }
}

pub fn write_visible(address: usize, value: rec.Visible) {
    mem.store_i32(address, value.valid)
    write_f32_array13(address + 4, value.geometry)
    write_f32x4(address + 64, value.rho)
}

pub fn read_tree_probe(address: usize) -> rec.TreeProbe {
    return rec.TreeProbe { x: mem.load_f32(address), y: mem.load_f32(address + 4), scale: mem.load_f32(address + 8), sample: mem.load_f32(address + 12), expected_pmf: mem.load_f32(address + 16) }
}

pub fn write_tree_probe(address: usize, value: rec.TreeProbe) {
    mem.store_f32(address, value.x)
    mem.store_f32(address + 4, value.y)
    mem.store_f32(address + 8, value.scale)
    mem.store_f32(address + 12, value.sample)
    mem.store_f32(address + 16, value.expected_pmf)
}
