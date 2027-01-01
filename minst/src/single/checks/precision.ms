// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image_io
use numeric.lanes as vec
use std.native as mem

pub fn sample_tuple(sample: rec.CameraSample) -> bool {
    var unweighted = rec.zero_vec2f_f32_result()
    unweighted.a = sample.lens
    let uv = vec.with_vec2f_f32_result_1(unweighted, sample.weight)
    let tagged = vec.with_f32_i64_result_1(rec.zero_f32_i64_result(), 4294967297)
    let point = vec.with_vec3f_vec2f_f32_result_1(rec.zero_vec3f_vec2f_f32_result(), uv.a)
    let result = vec.with_vec3f_vec2f_f32_result_2(point, uv.b)
    var channels = rec.zero_f32_f32_f32_result()
    channels.a = result.b.x
    channels.b = result.b.y
    channels.c = result.c
    let rgb = image_io.rgb_to_vec3(channels)
    return unweighted.b == 0.0 && point.c == 0.0 && result.a.z == 0.0 && tagged.a == 0.0 && tagged.b == 4294967297 &&
    rgb.x == 0.875 && rgb.y == 0.125 && rgb.z == 0.25
}

pub fn ordered_masks() -> bool {
    // Signed zero compares equal. NaN is neither ordered equal nor ordered unequal.
    let nan = mem.f32_from_bits(0x7fc00001)
    let a = rec.F32x8 { lane0: -0.0, lane1: 1.0, lane2: -3.0, lane3: nan, lane4: 2.0, lane5: 0.0, lane6: 1.0, lane7: 4.0 }
    let b = rec.F32x8 { lane0: 0.0, lane1: 2.0, lane2: -3.0, lane3: 1.0, lane4: nan, lane5: -2.0, lane6: 0.0, lane7: 4.0 }
    let eq = vec.oeq_f32x8_to_flagx8(a, b)
    let ne = vec.one_f32x8_to_flagx8(a, b)
    let x = rec.F32x2 { x: a.lane0, y: a.lane1 }
    let y = rec.F32x2 { x: b.lane0, y: b.lane1 }
    let le = vec.ole_f32x2_to_flagx2(x, y)
    let ge = vec.oge_f32x2_to_flagx2(x, y)
    return le.x && le.y && ge.x && !ge.y && vec.pack_flagx8(eq) == 0x85 && vec.pack_flagx8(ne) == 0x62
}

fn numeric_arrays() -> bool {
    let p = mem.stack(48, 16)
    var a = rec.zero_f32_array6()
    a.item0 = -2.0
    a.item3 = 0.375
    a.item5 = 16.0
    codec.write_f32_array6(p, a)
    a.item0 = 0.125
    a.item5 = 32.0
    codec.write_f32_array6(p + 24, a)
    let full = codec.read_f32_array12(p)
    let middle = codec.read_f32_array6(p + 12)
    let boundary = codec.read_f32_array2(p + 20)
    return full.item0 == -2.0 && full.item3 == 0.375 && full.item5 == 16.0 && full.item6 == 0.125 && full.item11 == 32.0 &&
    middle.item0 == 0.375 && middle.item1 == 0.0 && middle.item2 == 16.0 && middle.item3 == 0.125 && middle.item5 == 0.0 &&
    boundary.item0 == 16.0 && boundary.item1 == 0.125
}

fn import_records() -> bool {
    let directory = mem.stack(layout.CWD_LIST_CTX_SIZE, 8)
    let strands = mem.stack(layout.CY_HAIR_SIZE, 8)
    let mesh = mem.stack(layout.TRI_QUAD_MESH_SIZE, 8)
    var cwd = rec.zero_cwd_list_ctx()
    cwd.entries = mesh
    cwd.count = 17
    cwd.capacity = 32
    codec.write_cwd_list_ctx(directory, cwd)
    let imported = codec.read_cwd_list_ctx(directory)
    if imported.entries != mesh || imported.count != 17 || imported.capacity != 32 ||
    imported.out_of_memory != 0 || mem.load_i32(directory + 12) != 32 { return false }

    var hair = rec.zero_cy_hair()
    hair.points = mesh
    hair.strand_offsets = directory
    hair.flags = 3
    hair.num_strands = 2
    hair.total_points = 10
    hair.default_segments = 4
    hair.default_thickness = 0.03125
    codec.write_cy_hair(strands, hair)
    let parsed = codec.read_cy_hair(strands)
    if parsed.points != mesh || parsed.segments != 0 || parsed.colors != 0 || parsed.strand_offsets != directory ||
    parsed.flags != 3 || parsed.num_strands != 2 || parsed.total_points != 10 || parsed.default_segments != 4 ||
    parsed.default_thickness != 0.03125 || mem.load_f32(strands + layout.CY_HAIR_DEFAULT_THICKNESS) != 0.03125 { return false }

    var mixed = rec.zero_tri_quad_mesh()
    mixed.n_vertices = 7
    mixed.n_triangles = 1
    mixed.n_quads = 2
    mixed.quads = directory
    mixed.faces = strands
    codec.write_tri_quad_mesh(mesh, mixed)
    let external = codec.read_lml_ply_tri_quad_mesh(mesh)
    let local = codec.read_tri_quad_mesh(mesh)
    return local.n_vertices == 7 && local.n_triangles == 1 && local.n_quads == 2 && local.quads == directory &&
    local.faces == strands && external.faces == strands && external.quads == directory &&
    external.n_triangles == 1 && external.n_quads == 2 && external.uv == 0
}

fn image_transform_layout() -> bool {
    let p = mem.stack(layout.IMG_META_SIZE, 16)
    mem.fill(p, 0, layout.IMG_META_SIZE)
    mem.store_i32(p + layout.IMG_META_FULL_W, 8123)
    mem.store_i32(p + layout.IMG_META_TRANSFORMS, 3)
    mem.store_f32(p + layout.IMG_META_WORLD_TO_NDC - 4, -1.0)
    mem.store_f32(p + layout.IMG_META_WORLD_TO_NDC, 2.5)
    mem.store_f32(p + layout.IMG_META_SIZE - 4, 0.75)
    let image = codec.read_img_meta(p)
    return image.full_w == 8123 && image.transforms == 3 &&
    image.world_to_camera.rows.item3.w == -1.0 && image.world_to_ndc.rows.item0.x == 2.5 &&
    image.world_to_ndc.rows.item3.w == 0.75
}

pub fn run() {
    ffi.lml_test_record(mem.literal("abi/numeric_arrays"), numeric_arrays() as i32)
    ffi.lml_test_record(mem.literal("abi/import_records"), import_records() as i32)
    ffi.lml_test_record(mem.literal("abi/image_transform_layout"), image_transform_layout() as i32)
}
