// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.precision
use numeric.lanes as vec
use numeric.linalg_shims as lin
use numeric.spectrum
use std.native as mem
use tables.storage

// The byte-array codecs also back unaligned headers. A round trip between
// different widths checks the offsets independently of any one reader.
fn byte_windows() -> bool {
    let bytes = mem.stack(80, 16)
    let p = bytes + 3
    mem.fill(bytes, 165, 80)
    for i in 0..64 {
        mem.store_u8(p + i as usize, (11 + 3 * i) as u8)
    }
    let full = codec.read_byte_array64(p)
    codec.write_byte_array64(p + 1, full)
    if full.item0 != 11 || full.item31 != 104 || full.item63 != 200 || mem.load_u8(p + 65) != 165 {
        return false
    }
    for i in 0..64 {
        if mem.load_u8(p + 1 + i as usize) != (11 + 3 * i) as u8 { return false }
    }
    let tail = codec.read_byte_array16(p + 49)
    let word = codec.read_byte_array4(p + 61)
    if tail.item0 != 155 || tail.item14 != 197 || tail.item15 != 200 || word.item0 != 191 || word.item3 != 200 {
        return false
    }
    var tag = rec.zero_byte_array13()
    tag.item0 = 255
    tag.item6 = word.item1
    tag.item12 = tail.item0
    codec.write_byte_array13(p + 1, tag)
    let read = codec.read_byte_array13(p + 1)
    return mem.load_u8(p) == 11 && mem.load_u8(p + 14) == 50 &&
    read.item0 == 255 && read.item5 == 0 && read.item6 == 194 && read.item7 == 0 && read.item12 == 155
}

fn integer_windows() -> bool {
    let bytes = mem.stack(48, 16)
    mem.fill(bytes, 165, 48)
    let p = bytes + 4
    var ids = rec.zero_i32_array6()
    ids.item0 = -2147483648
    ids.item2 = -1
    ids.item3 = 17
    ids.item5 = 2147483647
    codec.write_i32_array6(p, ids)
    let a = codec.read_i32_array3(p)
    let b = codec.read_i32_array3(p + 12)
    let blank = rec.zero_i32_array3()
    let mid = codec.read_i32x4(p + 4)
    if a.item0 != -2147483648 || a.item1 != blank.item0 || a.item2 != -1 ||
    b.item0 != 17 || b.item1 != blank.item1 || b.item2 != 2147483647 ||
    mid.x != 0 || mid.y != -1 || mid.z != 17 || mid.w != 0 { return false }
    codec.write_i32_array3(p + 8, blank)
    let cleared = codec.read_i32_array6(p)
    return cleared.item0 == -2147483648 && cleared.item1 == 0 && cleared.item2 == 0 &&
    cleared.item3 == 0 && cleared.item4 == 0 && cleared.item5 == 2147483647 &&
    mem.load_u8(p - 1) == 165 && mem.load_u8(p + 24) == 165
}

fn checked_products() -> bool {
    let small = rec.zero_i32_flag_result()
    let wide = rec.zero_i64_flag_result()
    let near = vec.smul_with_overflow_i32(-32768, 65536)
    let past = vec.smul_with_overflow_i32(-32768, -65536)
    let exact = vec.smul_with_overflow_i64(-2147483648, -2147483648)
    let neg = vec.smul_with_overflow_i64(-1, -9223372036854775808)
    let wrap = vec.umul_with_overflow_i64(-1, 2)
    return small.value == 0 && !small.flag && !wide.flag && wide.value == 0 &&
    near.value == -2147483648 && !near.flag && past.value == near.value && past.flag &&
    exact.value == 4611686018427387904 && !exact.flag &&
    neg.value == -9223372036854775808 && neg.flag && wrap.value == -2 && wrap.flag
}

// A result tuple must keep the native pointer, the requested count and
// the error indicator distinct, even for a negative sentinel.
fn result_fields() -> bool {
    let base = mem.stack(64, 16)
    let empty = rec.zero_addr_flag_result()
    let init = rec.zero_addr_addr_addr_result()
    mem.store_usize(base, empty.value)
    let reserved = vec.exchange_addr(base, 0, base + 8)
    let retry = vec.exchange_addr(base, 0, base + 32)
    if !reserved.flag || reserved.value != 0 || retry.flag || retry.value != base + 8 ||
    mem.load_usize(base) != base + 8 { return false }
    let first = vec.with_addr_addr_addr_result_1(init, retry.value)
    let group = vec.with_addr_addr_addr_result_2(first, base + 32)
    let sizes = vec.with_i32_i32_result_1(rec.zero_i32_i32_result(), -1)
    let encoded = vec.with_i64_i32_i32_result_1(rec.zero_i64_i32_i32_result(), 2147483647)
    let result = vec.with_i64_i32_i32_result_2(encoded, sizes.b)
    let offset = vec.add_i32x2(rec.zero_i32x2(), rec.I32x2 { x: result.b, y: result.c })
    return !empty.flag && empty.value == 0 && group.a == 0 && init.b == 0 && first.c == 0 &&
    group.b == base + 8 && group.c == base + 32 && sizes.a == 0 && encoded.c == 0 &&
    result.a == 0 && offset.x == 2147483647 && offset.y == -1
}

fn packed_bounds() -> bool {
    let bytes = mem.stack(160, 32)
    mem.fill(bytes, 165, 160)
    let p = bytes + 16
    var box = rec.zero_bounds2f()
    box.y_min = -4.0
    box.x_max = 12.0
    box.y_max = 0.25
    codec.write_bounds2f(p, box)
    let low = codec.read_vec2f(p)
    let high = codec.read_vec2f(p + layout.VEC2F_SIZE)
    if low.x != 0.0 || low.y != -4.0 || high.x != 12.0 || high.y != 0.25 { return false }

    // A packed leaf ends in a 16-bit count and two independent bytes.
    var leaf = rec.zero_linear_bvhnode()
    leaf.bounds.lo = rec.Vec3f { x: -8.0, y: -2.0, z: -0.25 }
    leaf.bounds.hi = rec.Vec3f { x: 1.0, y: 2.0, z: 3.0 }
    leaf.offset = 65539
    leaf.count = 32767
    leaf.axis = 2
    leaf.flags = 129
    codec.write_linear_bvhnode(p, leaf)
    if mem.load_i32(p + layout.LINEAR_BVH_NODE_OFFSET) != 65539 ||
    mem.load_i16(p + layout.LINEAR_BVH_NODE_COUNT) != 32767 ||
    mem.load_u8(p + layout.LINEAR_BVH_NODE_AXIS) != 2 || mem.load_u8(p + layout.LINEAR_BVH_NODE_AXIS + 1) != 129 ||
    mem.load_u8(p - 1) != 165 || mem.load_u8(p + layout.LINEAR_BVH_NODE_SIZE) != 165 { return false }
    let decoded = codec.read_linear_bvhnode(p)
    var prim = rec.zero_morton_prim()
    prim.bounds = decoded.bounds
    prim.centroid = rec.Vec3f { x: -3.5, y: 0.0, z: 1.375 }
    prim.morton = 0x3fffffff
    prim.primitive = 17
    codec.write_morton_prim(p, prim)
    let read = codec.read_morton_prim(p)
    return read.bounds.lo.x == -8.0 && read.bounds.hi.z == 3.0 && read.centroid.x == -3.5 &&
    read.centroid.z == 1.375 && read.morton == 0x3fffffff && read.offset == 0 &&
    mem.load_i32(p + layout.MORTON_PRIM_PRIMITIVE) == 17
}

fn hierarchy() -> bool {
    let refs = mem.stack(16, 8)
    var tri = rec.zero_bvhprim_ref()
    tri.triangle_id = 35
    codec.write_bvhprim_ref(refs, tri)
    tri.mesh_id = -4
    tri.triangle_id = 7
    codec.write_bvhprim_ref(refs + layout.BVH_PRIM_REF_SIZE, tri)
    let pack = mem.stack(layout.MBVH8_PACK_SIZE, 16)
    var wide = rec.zero_mbvh8_pack()
    wide.tri8_prims = refs
    wide.n_tri8 = 1
    wide.n_hot_curves = 7
    wide.n_alpha_blks = 5
    wide.cap_flags = 0x40000002
    codec.write_mbvh8_pack(pack, wide)
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    mem.fill(sc, 0, layout.PBRT_SCENE_SIZE)
    mem.store_i32(sc + layout.PBRT_SCENE_SPP, 13)
    mem.store_i32(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_WIDTH, 31)
    mem.store_i32(sc + layout.PBRT_SCENE_REGULARIZE, 1)
    let bvh = sc + layout.PBRT_SCENE_BVH
    mem.store_usize(bvh + layout.PBRT_BVH_PRIMS, refs)
    mem.store_i32(bvh + layout.PBRT_BVH_N_PRIMS, 2)
    mem.store_usize(bvh + layout.PBRT_BVH_NODES, pack)
    let scene_value = codec.read_pbrt_scene(sc)
    let tree = scene_value.bvh
    if scene_value.film.width != 31 || scene_value.spp != 13 || scene_value.regularize != 1 ||
    tree.prims != refs || tree.n_prims != 2 || tree.nodes != pack || tree.kdtree != 0 { return false }
    let blocks = codec.read_mbvh8_pack(tree.nodes)
    if blocks.tri8_prims != refs || blocks.n_tri8 != 1 || blocks.n_hot_curves != 7 ||
    blocks.n_alpha_blks != 5 || blocks.cap_flags != 0x40000002 || blocks.n_hot_blps != 0 { return false }
    let a = codec.read_bvhprim_ref(tree.prims)
    let b = codec.read_bvhprim_ref(blocks.tri8_prims + layout.BVH_PRIM_REF_SIZE)
    return a.mesh_id == 0 && a.triangle_id == 35 && b.mesh_id == -4 && b.triangle_id == 7 &&
    mem.load_i32(refs + 8) == -4 && mem.load_i32(refs + 12) == 7
}

fn mesh_views() -> bool {
    let p = mem.stack(layout.BILINEAR_PATCH_DATA_SIZE, 16)
    var xyz = rec.zero_vec3f_array4()
    xyz.item0 = rec.Vec3f { x: -1.0, y: 0.0, z: 1.0 }
    xyz.item1 = rec.Vec3f { x: -1.0, y: 4.0, z: 2.0 }
    xyz.item2 = rec.Vec3f { x: 3.0, y: 0.0, z: 4.0 }
    xyz.item3 = rec.Vec3f { x: 3.0, y: 4.0, z: 8.0 }
    var normals = rec.zero_vec3f_array3()
    normals.item0.z = 1.0
    normals.item1.x = -1.0
    normals.item2.y = 1.0
    var uv = rec.zero_vec2f_array3()
    uv.item1.y = 1.0
    uv.item2.x = 1.0
    mem.fill(p, 0, layout.BILINEAR_PATCH_DATA_SIZE)
    codec.write_vec3f_array4(p, xyz)
    codec.write_vec3f_array3(p + layout.BILINEAR_PATCH_DATA_N00, normals)
    codec.write_vec2f_array3(p + layout.BILINEAR_PATCH_DATA_UV00, uv)
    mem.store_i32(p + layout.BILINEAR_PATCH_DATA_HAS_UV, 1)
    let patch = codec.read_bilinear_patch_data(p)
    if patch.p00.z != 1.0 || patch.p01.z != 2.0 || patch.p10.z != 4.0 || patch.p11.z != 8.0 ||
    patch.n01.x != -1.0 || patch.n10.y != 1.0 || patch.uv01.y != 1.0 || patch.uv10.x != 1.0 ||
    patch.has_uv != 1 || patch.has_normals != 0 || patch.distribution != 0 { return false }
    let mesh = mem.stack(layout.LML_PLY_TRI_QUAD_MESH_SIZE, 16)
    var ply = rec.zero_lml_ply_tri_quad_mesh()
    ply.positions = p
    ply.n_vertices = 4
    ply.n_triangles = 2
    ply.normals = p + layout.BILINEAR_PATCH_DATA_N00
    ply.uv = p + layout.BILINEAR_PATCH_DATA_UV00
    codec.write_lml_ply_tri_quad_mesh(mesh, ply)
    let header = codec.read_lml_ply_tri_quad_mesh(mesh)
    if header.positions != p || header.normals != ply.normals || header.uv != ply.uv ||
    header.n_vertices != 4 || header.n_triangles != 2 || header.n_quads != 0 { return false }
    var tri = rec.zero_pbrt_tri_mesh()
    tri.n_verts = header.n_vertices
    tri.n_tris = header.n_triangles
    tri.positions = header.positions
    tri.normals = header.normals
    tri.uv = header.uv
    tri.area_light_base = -1
    codec.write_pbrt_tri_mesh(mesh, tri)
    let view = codec.read_pbrt_tri_mesh(mesh)
    if view.positions != p || view.normals != ply.normals || view.uv != ply.uv ||
    view.n_verts != 4 || view.n_tris != 2 || view.area_light_base != -1 { return false }
    let verts = codec.read_vec3f_array4(view.positions)
    let n = codec.read_vec3f_array3(view.normals)
    let st = codec.read_vec2f_array3(view.uv)
    return verts.item1.y == 4.0 && verts.item2.x == 3.0 && verts.item3.z == 8.0 &&
    n.item0.z == 1.0 && n.item1.x == -1.0 && n.item2.y == 1.0 && st.item0.x == 0.0 &&
    st.item1.y == 1.0 && st.item2.x == 1.0
}

fn exr_layout() -> bool {
    // EXR metadata uses binary32, including when render samples are binary64.
    let p = mem.stack(layout.LML_EXR_METADATA_SIZE, 8)
    var meta = rec.zero_lml_exr_metadata()
    meta.flags = 0x5a
    meta.data_window.item0 = -9
    meta.display_window.item3 = 8191
    meta.chromaticities.item0 = 0.625
    meta.chromaticities.item7 = 0.3125
    meta.render_time = 2.5
    meta.samples_per_pixel = 65537
    meta.mse = 0.015625
    codec.write_lml_exr_metadata(p, meta)
    let bits = codec.read_lml_exr_meta56(p)
    return bits.flags == 0x5a && bits.data_window.item0 == -9 && bits.display_window.item3 == 8191 &&
    bits.chromaticities.item0 == 0x3f200000 && bits.chromaticities.item7 == 0x3ea00000 &&
    bits.render_time == 0x40200000 && bits.samples_per_pixel == 65537 && bits.mse == 0x3c800000
}

fn texture_records() -> bool {
    let mip = mem.stack(24, 8)
    let params = mem.stack(layout.PBRT_PROC_TEX_DATA_SIZE, 32)
    let tex = mem.stack(layout.PBRT_TEXTURE_SIZE, 16)
    var m = rec.zero_lml_mipmap()
    m.n_levels = 7
    m.max_anisotropy = 8.5
    m.wrap_mode = 2
    codec.write_lml_mipmap(mip, m)
    var procedural = rec.zero_pbrt_proc_tex_data()
    procedural.tex_a = -1
    procedural.tex_b = 23
    procedural.c1 = rec.Vec3f { x: 0.25, y: 0.5, z: 0.75 }
    procedural.mapping_u.z = 2.0
    procedural.mapping_v.x = -3.0
    procedural.mapping_kind = 3
    codec.write_pbrt_proc_tex_data(params, procedural)
    var t = rec.zero_pbrt_texture()
    t.mip_map = mip
    t.extra = params
    t.v_scale = -2.0
    t.u_offset = 0.75
    t.flags = 13
    codec.write_pbrt_texture(tex, t)
    let link = codec.read_pbrt_texture(tex)
    if link.mip_map != mip || link.extra != params || link.v_scale != -2.0 ||
    link.u_offset != 0.75 || link.flags != 13 || link.rgb_space != 0 { return false }
    let level = codec.read_lml_mipmap(link.mip_map)
    let values = codec.read_pbrt_proc_tex_data(link.extra)
    return level.n_levels == 7 && level.max_anisotropy == 8.5 && level.wrap_mode == 2 &&
    mem.load_f32(mip + layout.LML_MIP_MAP_MAX_ANISOTROPY) == 8.5 &&
    values.tex_a == -1 && values.tex_b == 23 && values.tex_c == 0 && values.c1.y == 0.5 &&
    values.mapping_u.z == 2.0 && values.mapping_v.x == -3.0 && values.mapping_kind == 3 &&
    codec.read_vec3f(params + layout.PBRT_PROC_TEX_DATA_C1).z == 0.75
}

fn light_ranges() -> bool {
    // Six contiguous records, viewed as a pair followed by four records.
    let p = mem.stack(3072, 32)
    mem.fill(p, 0, 3072)
    for i in 0..6 {
        let at = p + i as usize * layout.PBRT_LIGHT_SIZE
        mem.store_i32(at + layout.PBRT_LIGHT_KIND, i as i32 + 1)
        mem.store_i32(at + layout.PBRT_LIGHT_MEDIUM_ID, 7 - i as i32)
        mem.store_i32(at + layout.PBRT_LIGHT_SPECTRUM_KIND, i as i32 % 3)
    }
    let first = codec.read_pbrt_light_array2(p)
    let tail = codec.read_pbrt_light_array4(p + 2 * layout.PBRT_LIGHT_SIZE)
    let all = codec.read_pbrt_light_array6(p)
    return first.item0.kind == 1 && first.item1.medium_id == 6 &&
    tail.item0.kind == 3 && tail.item1.kind == 4 && tail.item2.kind == 5 && tail.item3.kind == 6 &&
    all.item0.medium_id == 7 && all.item1.kind == 2 && all.item2.spectrum_kind == 2 &&
    all.item3.medium_id == 4 && all.item4.kind == 5 && all.item5.spectrum_kind == 2 && all.item5.medium_id == 2
}

fn transport_records() -> bool {
    let table = mem.stack(layout.MLT_BOOTSTRAP_SIZE, 8)
    let sample = mem.stack(layout.TREE_PROBE_SIZE, 8)
    let pixel = mem.stack(layout.SPPM_DEPOSIT_SIZE, 8)
    let visible = mem.stack(layout.VISIBLE_SIZE, 32)
    let bucket = mem.stack(layout.BUCKET_SIZE, 8)
    var point = rec.zero_visible()
    point.valid = 1
    point.geometry.item0 = -3.0
    point.geometry.item12 = 0.125
    point.rho.w = 0.75
    codec.write_visible(visible, point)
    let value = codec.read_visible(visible)
    var deposit = rec.zero_sppmdeposit()
    deposit.pixel = 65539
    let rgb = vec.with_sppmdeposit_1(deposit, rec.Vec3f { x: value.rho.w, y: 0.5, z: value.geometry.item12 })
    codec.write_sppmdeposit(pixel, rgb)
    let recorded = codec.read_sppmdeposit(pixel)
    let packed = codec.read_vec3f(pixel + layout.SPPM_DEPOSIT_SIZE - layout.VEC3F_SIZE)
    if value.valid != 1 || value.geometry.item0 != -3.0 || value.rho.x != 0.0 ||
    deposit.value.x != 0.0 || recorded.pixel != 65539 || recorded.value.x != 0.75 ||
    recorded.value.y != 0.5 || recorded.value.z != 0.125 || packed.x != 0.75 || packed.z != 0.125 { return false }

    var acc = rec.zero_bucket()
    acc.sum = 1.0000000000000002
    acc.splat = -1.0
    codec.write_bucket(bucket, acc)
    let saved = codec.read_bucket(bucket)
    var probe = rec.zero_tree_probe()
    probe.x = -0.5
    probe.y = 3.0
    probe.scale = 16.0
    probe.sample = 0.875
    probe.expected_pmf = 0.25
    codec.write_tree_probe(sample, probe)
    let xy = codec.read_vec2f(sample)
    let parameters = codec.read_vec3f(sample + layout.VEC2F_SIZE)
    let blank = rec.zero_mltbootstrap()
    let linked = vec.with_mltbootstrap_1(blank, sample)
    codec.write_mltbootstrap(table, vec.with_mltbootstrap_2(linked, 23))
    let boot = codec.read_mltbootstrap(table)
    return blank.aliases == 0 && linked.count == 0 && boot.weights == 0 && boot.aliases == sample &&
    boot.count == 23 && xy.x == -0.5 && xy.y == 3.0 && parameters.x == 16.0 && parameters.y == 0.875 &&
    parameters.z == 0.25 && saved.sum + saved.splat == 2.220446049250313e-16 && saved.weight == 0.0
}

fn differential_layout() -> bool {
    // Ray and camera differentials share four consecutive vectors.
    let p = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
    let blank = rec.zero_pbrt_ray_diff()
    let origins = vec.with_pbrt_ray_diff_1_1(blank, 0.125)
    let dirs = vec.with_pbrt_ray_diff_2_2(origins, -0.25)
    let last = rec.Vec3f { x: 2.0, y: 1.0, z: -4.0 }
    codec.write_pbrt_ray_diff(p, vec.with_pbrt_ray_diff_3(dirs, last))
    let d = codec.read_pbrt_cam_min_diff(p)
    let dx = vec.with_texture_diffs_1(rec.zero_texture_diffs(), d.dx_direction)
    let dy = vec.with_texture_diffs_2(dx, d.dy_direction)
    return blank.ry_origin.y == 0.0 && origins.rx_direction.z == 0.0 && d.dx_position.x == 0.0 &&
    d.dy_position.y == 0.125 && dx.dpdy.x == 0.0 && dy.dpdx.z == -0.25 && dy.dpdy.x == 2.0 &&
    dy.dpdy.y == 1.0 && dy.dpdy.z == -4.0 && dy.geometric_normal.z == 0.0
}

fn surface_records() -> bool {
    let shape = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    let bsdf = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    var s = rec.zero_pbrt_shape()
    s.p0 = 2.0
    s.p5 = 0.125
    s.mat_id = 13
    s.area_light_id = -1
    s.inside_med_id = 7
    s.outside_med_id = 3
    codec.write_pbrt_shape(shape, s)
    let obj = codec.read_pbrt_shape(shape)
    var base = rec.zero_pbrt_prepared_bsdf()
    base.flags = 21
    base.distribution0.alpha_x = 0.125
    base.distribution1.alpha_y = 0.75
    base.wo_local.z = -1.0
    var pair = rec.zero_v4_pair()
    pair.lo.x = 0.25
    pair.hi.w = 0.875
    var medium = rec.zero_medium_props()
    medium.sigma_a = pair.lo
    medium.sigma_s = pair.hi
    base.spec0 = medium.sigma_a
    base.spec1 = medium.sigma_s
    base.spec2 = medium.le
    base.wo_pdf = rec.Vec3f { x: 0.5, y: 0.0, z: -2.0 }
    codec.write_pbrt_prepared_bsdf(bsdf, base)
    let read = codec.read_pbrt_prepared_bsdf(bsdf)
    return obj.p0 == 2.0 && obj.p5 == 0.125 && obj.mat_id == 13 && obj.area_light_id == -1 &&
    obj.inside_med_id == 7 && obj.outside_med_id == 3 && mem.load_i32(shape + layout.PBRT_SHAPE_MAT_ID) == 13 &&
    read.flags == 21 && read.distribution0.alpha_x == 0.125 && read.distribution1.alpha_y == 0.75 &&
    read.wo_local.z == -1.0 && read.spec0.x == 0.25 && read.spec1.w == 0.875 && read.spec2.z == 0.0 &&
    read.wo_pdf.x == 0.5 && read.wo_pdf.z == -2.0 &&
    codec.read_vec3f(bsdf + layout.PBRT_PREPARED_BSDF_SPEC0).x == 0.25
}

fn portal_frame() -> bool {
    let p = mem.stack(layout.PORTAL_SIZE, 16)
    let area = mem.stack(32, 8)
    var portal = rec.zero_portal()
    portal.resolution = 64
    portal.frame.x.y = 1.0
    portal.frame.y.z = 1.0
    portal.frame.z.x = 1.0
    codec.write_portal(p, vec.with_portal_3(portal, area))
    let read = codec.read_portal(p)
    var dir = rec.zero_portal_dir()
    dir.wi = read.frame.z
    var cone = rec.zero_direction_cone()
    cone.axis = dir.wi
    let hemisphere = vec.with_direction_cone_1(cone, 0.5)
    let jac = vec.with_portal_dir_1(dir, 2.0)
    return read.resolution == 64 && read.frame.x.y == 1.0 && read.frame.y.z == 1.0 &&
    read.rgb == 0 && read.summed_area_table == area && portal.summed_area_table == 0 &&
    cone.cos_theta == 0.0 && hemisphere.axis.x == 1.0 && hemisphere.axis.y == 0.0 &&
    hemisphere.cos_theta == 0.5 && dir.jacobian == 0.0 && jac.jacobian == 2.0 && jac.wi.x == 1.0
}

fn srgb_tables() -> bool {
    // The inverse sRGB matrices must map D65 to a neutral unit triplet.
    let d65 = rec.Vec3f { x: 0.95047, y: 1.0, z: 1.08883 }
    let fb = lin.mat3_mul_vec3(storage.srgb_rgb_from_xyz_fb(), d65)
    let wb = lin.mat3_mul_vec3(storage.wb_srgb_rfx_fb(), d65)
    let cs = codec.read_rgbcolor_space(spectrum.colorspace_srgb())
    let neutral = spectrum.rgb_sigmoid_poly_sample4(rec.zero_rgbsigmoid_poly(), rec.zero_v4_pair().lo)
    return ffi.fabs_f64(fb.x as f64 - 1.0) < 5e-6 && ffi.fabs_f64(fb.y as f64 - 1.0) < 5e-6 &&
    ffi.fabs_f64(fb.z as f64 - 1.0) < 5e-6 && ffi.fabs_f64(wb.x as f64 - 1.0) < 5e-6 &&
    ffi.fabs_f64(wb.y as f64 - 1.0) < 5e-6 && ffi.fabs_f64(wb.z as f64 - 1.0) < 5e-6 &&
    ffi.fabs_f64(cs.red.x as f64 - 0.64) < 1e-6 && ffi.fabs_f64(cs.green.y as f64 - 0.6) < 1e-6 &&
    ffi.fabs_f64(cs.blue.y as f64 - 0.06) < 1e-6 && cs.illuminant != 0 && cs.spectrum_table != 0 &&
    neutral.x == 0.5 && neutral.y == 0.5 && neutral.z == 0.5 && neutral.w == 0.5
}

fn embedded_materials() -> bool {
    // Check the common control points and stride in the packed palette.
    let p = storage.marble_c()
    let start = codec.read_vec3f(p)
    let mid = codec.read_vec3f(p + 3 * layout.VEC3F_SIZE)
    let dark = codec.read_vec3f(p + 7 * layout.VEC3F_SIZE)
    return start.x == start.y && start.z > start.x && ffi.fabs_f64(start.x as f64 - 0.58) < 1e-6 &&
    mid.x == 0.5 && mid.y == 0.5 && mid.z == 0.5 && dark.x == dark.y &&
    ffi.fabs_f64(dark.x as f64 - 0.2) < 1e-6 &&
    ffi.lml_str_eq(storage.s_mf_alpha(), mem.literal("alpha")) != 0
}

fn sample_tuples() -> bool {
    let blank = rec.zero_camera_sample()
    let weighted = vec.with_camera_sample_1(blank, 0.25)
    let timed = vec.with_camera_sample_2(weighted, 0.75)
    let sample = vec.with_camera_sample_3(timed, rec.Vec2f { x: 0.875, y: 0.125 })
    let w = vec.with_param_weight_2(vec.with_param_weight_1(rec.zero_param_weight(), sample.weight), sample.time)
    let narrow = rec.zero_f32_f32_f32_result()
    let wide = vec.with_f64_f64_f64_result_2(rec.zero_f64_f64_f64_result(), 1.0000000000000002)
    if blank.weight != 0.0 || weighted.time != 0.0 || timed.lens.x != 0.0 || sample.offset.y != 0.0 ||
    w.index != 0 || w.weight0 != 0.25 || w.weight1 != 0.75 || narrow.c != 0.0 || wide.a != 0.0 ||
    wide.b != 0.0 || wide.c <= 1.0 || wide.c as f32 != 1.0 { return false }
    return precision.sample_tuple(sample)
}

fn packed_masks() -> bool {
    var small = rec.zero_flagx2()
    small.y = true
    var middle = rec.zero_flagx8()
    middle.lane0 = true
    middle.lane5 = true
    middle.lane7 = true
    var full = rec.zero_flagx12()
    full.lane0 = middle.lane0
    full.lane7 = middle.lane7
    full.lane8 = small.x
    full.lane11 = small.y
    let slab = rec.zero_slab_res()
    return vec.pack_flagx8(middle) == 0xa1 && vec.pack_flagx12(full) == 0x881 &&
    slab.mask == 0 && slab.t_near.lane0 == 0.0 && slab.t_near.lane7 == 0.0 &&
    precision.ordered_masks()
}

pub fn run() {
    precision.run()
    ffi.lml_test_record(mem.literal("abi/sample_tuples"), sample_tuples() as i32)
    ffi.lml_test_record(mem.literal("abi/packed_masks"), packed_masks() as i32)
    ffi.lml_test_record(mem.literal("abi/byte_windows"), byte_windows() as i32)
    ffi.lml_test_record(mem.literal("abi/integer_windows"), integer_windows() as i32)
    ffi.lml_test_record(mem.literal("abi/checked_products"), checked_products() as i32)
    ffi.lml_test_record(mem.literal("abi/result_fields"), result_fields() as i32)
    ffi.lml_test_record(mem.literal("abi/packed_bounds"), packed_bounds() as i32)
    ffi.lml_test_record(mem.literal("abi/hierarchy"), hierarchy() as i32)
    ffi.lml_test_record(mem.literal("abi/mesh_views"), mesh_views() as i32)
    ffi.lml_test_record(mem.literal("abi/exr_layout"), exr_layout() as i32)
    ffi.lml_test_record(mem.literal("abi/texture_records"), texture_records() as i32)
    ffi.lml_test_record(mem.literal("abi/light_ranges"), light_ranges() as i32)
    ffi.lml_test_record(mem.literal("abi/transport_records"), transport_records() as i32)
    ffi.lml_test_record(mem.literal("abi/differential_layout"), differential_layout() as i32)
    ffi.lml_test_record(mem.literal("abi/surface_records"), surface_records() as i32)
    ffi.lml_test_record(mem.literal("abi/portal_frame"), portal_frame() as i32)
    ffi.lml_test_record(mem.literal("abi/srgb_tables"), srgb_tables() as i32)
    ffi.lml_test_record(mem.literal("abi/embedded_materials"), embedded_materials() as i32)
}
