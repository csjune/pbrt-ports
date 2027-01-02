// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.linalg_shims as lin
use render.shapes
use render.shapes_ext
use std.native as mem
use tables.fixtures

fn close(value: f64, expected: f64) -> bool {
    return ffi.fabs_f64(value - expected) < 1e-6
}

fn normal_words_match(seq: usize, par: usize) -> bool {
    // Four xyz normals span one 12-word block in FP32 and two in FP64.
    var offset: usize = 0
    while offset < 4 * layout.VEC3F_SIZE {
        let a = codec.read_i32x12(seq + offset)
        let b = codec.read_i32x12(par + offset)
        if vec.pack_flagx12(vec.eq_i32x12_to_flagx12(a, b)) != 4095 { return false }
        offset = offset + 48
    }
    return true
}

fn normal_reduction() -> bool {
    let seq = mem.stack(96, 16)
    let par = mem.stack(96, 16)
    let indices = fixtures.normal_indices()
    for i in 0..32768 {
        let a = indices + i as usize * 12
        mem.store_i32(a, if i == 32767 { -1 } else { 0 })
        mem.store_i32(a + 4, 1)
        mem.store_i32(a + 8, if (i & 1) != 0 { 2 } else { 3 })
    }
    shapes_ext.displacement_accum_normals(fixtures.normal_vertices(), seq, 4, indices, 32767)
    shapes_ext.displacement_accum_normals(fixtures.normal_vertices(), par, 4, indices, 32768)
    if !normal_words_match(seq, par) || codec.read_vec3f(seq).z == 0.0 { return false }
    // Make sure the comparison reaches the final lane of the last block.
    let last = par + 4 * layout.VEC3F_SIZE - 4
    mem.store_u32(last, mem.load_u32(last) ^ 0x80000000)
    return !normal_words_match(seq, par)
}

fn axis_sums(sums: usize, z: f64) -> bool {
    let o = codec.read_vec3f(sums)
    let a = codec.read_vec3f(sums + layout.VEC3F_SIZE)
    let b = codec.read_vec3f(sums + 2 * layout.VEC3F_SIZE)
    let c = codec.read_vec3f(sums + 3 * layout.VEC3F_SIZE)
    return o.x == 8192.0 && o.y == 8192.0 && o.z as f64 == z &&
    a.x == 0.0 && a.y == 8192.0 && a.z as f64 == z &&
    b.x == 8192.0 && b.y == 0.0 && b.z as f64 == z &&
    c.x == 8192.0 && c.y == 8192.0 && c.z == 0.0
}

// Repeat one triangle normal to each axis and a degenerate face. Replace
// the last degenerate triangle with an extra +Z face at the scratch cutoff.
fn normal_axes() -> bool {
    let v = mem.stack(96, 16)
    let sums = mem.stack(96, 16)
    codec.write_vec3f(v, rec.zero_vec3f())
    codec.write_vec3f(v + layout.VEC3F_SIZE, rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 })
    codec.write_vec3f(v + 2 * layout.VEC3F_SIZE, rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 })
    codec.write_vec3f(v + 3 * layout.VEC3F_SIZE, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 })
    let indices = fixtures.normal_indices()
    mem.fill(indices, 0, 32768 * 12)
    for i in 0..8192 {
        let group = indices + i as usize * 48
        mem.store_i32(group + 4, 2)
        mem.store_i32(group + 8, 3)
        mem.store_i32(group + 16, 3)
        mem.store_i32(group + 20, 1)
        mem.store_i32(group + 28, 1)
        mem.store_i32(group + 32, 2)
    }
    mem.store_i32(indices + 32767 * 12 + 4, 1)
    mem.store_i32(indices + 32767 * 12 + 8, 2)
    ffi.lml_parallel_init(2)
    shapes_ext.displacement_accum_normals(v, sums, 4, indices, 32767)
    let before = axis_sums(sums, 8192.0)
    shapes_ext.displacement_accum_normals(v, sums, 4, indices, 32768)
    ffi.lml_parallel_cleanup()
    return before && axis_sums(sums, 8193.0)
}

// A zigzag strip of n triangles has n+2 vertices and 2n+1 distinct edges.
// Each edge has length 1 or sqrt(65)/8, and each median is shorter than 1.
// A limit of 1 therefore gives four equal children per face and one vertex
// per edge. The 60001 shared and boundary edges outgrow the midpoint table.
fn fill_strip(mesh: rec.PbrtTriMesh) {
    var p = rec.zero_vec3f()
    var i = 0
    while i < mesh.n_verts {
        p.y = if (i & 1) == 0 { 0.0 } else { 0.875 }
        codec.write_vec3f(mesh.positions + i as usize * layout.VEC3F_SIZE, p)
        codec.write_vec2f(mesh.uv + i as usize * layout.VEC2F_SIZE, rec.Vec2f { x: p.x, y: p.y })
        if i < mesh.n_tris {
            let dst = mesh.indices + i as usize * 12
            let odd = i & 1
            mem.store_i32(dst, i)
            mem.store_i32(dst + 4, i + 2 - odd)
            mem.store_i32(dst + 8, i + 1 + odd)
            mem.store_i32(mesh.indices + mesh.n_tris as usize * 12 + i as usize * 4, 100 + i)
        }
        p.x = p.x + 0.5
        i = i + 1
    }
}

fn refined_strip(ptr_mesh: usize) -> bool {
    let m = codec.read_pbrt_tri_mesh(ptr_mesh)
    if m.n_verts != 90003 || m.n_tris != 120000 || m.normals == 0 || m.order >= 0 { return false }
    var i = 0
    while i < m.n_verts {
        let p = codec.read_vec3f(m.positions + i as usize * layout.VEC3F_SIZE)
        let n = codec.read_vec3f(m.normals + i as usize * layout.VEC3F_SIZE)
        let uv = codec.read_vec2f(m.uv + i as usize * layout.VEC2F_SIZE)
        if p.x != uv.x || p.y != uv.y || !close(p.z as f64, 1.25) || !close(n.x as f64, 0.0) || !close(n.y as f64, 0.0) || !close(n.z as f64, 1.0) {
            return false
        }
        i = i + 1
    }
    i = 0
    while i < m.n_tris {
        let idx = m.indices + i as usize * 12
        if mem.load_u32(idx) >= m.n_verts as u32 || mem.load_u32(idx + 4) >= m.n_verts as u32 ||
        mem.load_u32(idx + 8) >= m.n_verts as u32 { return false }
        if shapes_ext.tri_face_index(ptr_mesh, i) != 100 + i / 4 || shapes.tri_area(ptr_mesh, i) != 0.109375 {
            return false
        }
        i = i + 1
    }
    return true
}

fn displace_strip(workers: i32) -> bool {
    let mesh = mem.stack(layout.PBRT_TRI_MESH_SIZE, 16)
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let tex = mem.stack(layout.PBRT_TEXTURE_SIZE, 16)
    lin.xform_translate(rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, xf)
    mem.fill(tex, 0, layout.PBRT_TEXTURE_SIZE)
    codec.write_vec3f(tex + layout.PBRT_TEXTURE_VALUE, rec.Vec3f { x: 0.25, y: 0.25, z: 0.25 })
    var m = rec.zero_pbrt_tri_mesh()
    m.n_tris = 30000
    m.n_verts = m.n_tris + 2
    m.order = -1
    m.positions = ffi.lml_alloc(m.n_verts as i64 * layout.VEC3F_SIZE as i64)
    m.uv = ffi.lml_alloc(m.n_verts as i64 * layout.VEC2F_SIZE as i64)
    m.indices = ffi.lml_alloc(m.n_tris as i64 * 16)
    codec.write_pbrt_tri_mesh(mesh, m)
    var valid = m.positions != 0 && m.uv != 0 && m.indices != 0
    if valid {
        fill_strip(m)
        ffi.lml_parallel_init(workers)
        // A zero edge length skips refinement but still applies the transform.
        valid = shapes_ext.displace_mesh(mesh, xf, tex, 1, 0, 0.0) != 0 &&
        codec.read_pbrt_tri_mesh(mesh).n_verts == m.n_verts &&
        codec.read_pbrt_tri_mesh(mesh).n_tris == m.n_tris &&
        shapes_ext.displace_mesh(mesh, 0, tex, 1, 0, 1.0) != 0
        ffi.lml_parallel_cleanup()
        valid = valid && refined_strip(mesh)
    }
    let out_mesh = codec.read_pbrt_tri_mesh(mesh)
    ffi.lml_free(out_mesh.positions)
    ffi.lml_free(out_mesh.normals)
    ffi.lml_free(out_mesh.uv)
    ffi.lml_free(out_mesh.indices)
    return valid
}

pub fn run() {
    ffi.lml_test_record(mem.literal("parity/normal_reduction"), normal_reduction() as i32)
    ffi.lml_test_record(mem.literal("parity/normal_reduction_axes"), normal_axes() as i32)
    ffi.lml_test_record(mem.literal("shape/displace_strip_serial"), displace_strip(1) as i32)
    ffi.lml_test_record(mem.literal("shape/displace_strip_parallel"), displace_strip(2) as i32)
}
