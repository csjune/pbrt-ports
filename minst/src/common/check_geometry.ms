// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use render.bssrdf
use render.order
use render.shapes
use scene.parser
use scene.scene
use std.native as mem

fn close(value: f64, expected: f64) -> bool {
    return ffi.fabs_f64(value - expected) < 1e-6
}

// Uniform VNDF, luminance, NDF and sigma. The spectral knots vary with
// azimuth (-pi, 0, pi), elevation (0, pi/2) and wavelength (400, 700).
fn measured_azimuth() -> bool {
    let id = bssrdf.measured_bsdf_load(mem.literal("tests/data/measured-azimuth.bsdf"))
    if id < 0 { return false }
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE0, id)
    let pdf = mem.stack(layout.VEC2F_SIZE, 8)
    mem.fill(pdf, 0, layout.VEC2F_SIZE)
    var wl = rec.zero_sampled_wavelengths().lambda
    wl.x = 400.0
    wl.y = 550.0
    wl.z = 700.0
    wl.w = 800.0
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let x = rec.Vec3f { x: 0.7071067811865476, y: 0.0, z: 0.7071067811865476 }
    let y = rec.Vec3f { x: 0.0, y: 0.7071067811865476, z: 0.7071067811865476 }
    let a = bssrdf.measured_bsdf_f_and_pdf(mat, x, n, wl, pdf)
    let px = codec.read_vec2f(pdf).x
    mem.fill(pdf, 0, layout.VEC2F_SIZE)
    let b = bssrdf.measured_bsdf_f_and_pdf(mat, y, n, wl, pdf)
    let py = codec.read_vec2f(pdf).x
    // theta_m = pi/8 gives 1 / (sqrt(2) * pi^2) for either direction.
    return close(a.x as f64, 0.203125) && close(a.y as f64, 0.234375) &&
    close(a.z as f64, 0.265625) && close(a.w as f64, 0.265625) &&
    close(b.x as f64, 0.140625) && close(b.y as f64, 0.171875) &&
    close(b.z as f64, 0.203125) && close(b.w as f64, 0.203125) &&
    close(px as f64, 0.071644896) && close(py as f64, 0.071644896) &&
    close(bssrdf.measured_bsdf_pdf(mat, x, n) as f64, 0.071644896) &&
    close(bssrdf.measured_bsdf_pdf(mat, y, n) as f64, 0.071644896)
}

// Ascending even positions followed by descending odd positions defeat
// median-of-three pivots. Also pair endpoints at equal coordinates so that
// starts must precede ends regardless of the primitive ID.
fn ordered_edges(paired: bool) -> bool {
    // The binary64 layout needs 16 bytes per edge.
    let edges = mem.stack(16384, 16)
    if order.EDGE_SIZE > 16 { return false }
    var point = rec.zero_vec2f()
    var i: i32 = 0
    while i < 1024 {
        let rank = if (i & 1) == 0 { i / 2 } else { 1023 - i / 2 }
        let slot = edges + rank as usize * order.EDGE_SIZE
        codec.write_vec2f(slot, point)
        let kind = if paired { 1 - (i & 1) } else { i & 1 }
        mem.store_i32(slot + order.EDGE_TAG, 2 * i + kind)
        if !paired || (i & 1) == 1 { point.x = point.x + 1.0 }
        i = i + 1
    }
    order.sort_edges(edges, 1024)
    i = 0
    while i < 1024 {
        let slot = edges + i as usize * order.EDGE_SIZE
        let coord = if paired { i / 2 } else { i }
        let id = if paired { i ^ 1 } else { i }
        if codec.read_vec2f(slot).x as f64 != coord as f64 ||
        mem.load_i32(slot + order.EDGE_TAG) != 2 * id + (i & 1) {
            return false
        }
        i = i + 1
    }
    return true
}

// A separate emitter occupies mesh and light zero. Four equal-length
// segments of the tapered curve must become eight individually lit faces.
fn curve_faces(sc: rec.PbrtScene) -> bool {
    if sc.n_meshes != 2 || sc.n_lights != 9 || sc.n_curves != 0 || sc.meshes == 0 || sc.lights == 0 {
        return false
    }
    let mesh = sc.meshes + layout.PBRT_TRI_MESH_SIZE
    let strip = codec.read_pbrt_tri_mesh(mesh)
    if strip.n_verts != 10 || strip.n_tris != 8 || strip.area_light_base != 1 || strip.positions == 0 || strip.indices == 0 {
        return false
    }
    var i: i32 = 0
    while i < 10 {
        let p = codec.read_vec3f(strip.positions + i as usize * layout.VEC3F_SIZE)
        let k = (i / 2) as f64
        let radius = 0.25 + k * 0.0625
        let z = if (i & 1) == 0 { -radius } else { radius }
        if !close(p.x as f64, k * 0.75) || p.y != 0.0 || !close(p.z as f64, z) { return false }
        i = i + 1
    }
    i = 0
    while i < 24 {
        let vertex = mem.load_i32(strip.indices + i as usize * 4)
        if vertex < 0 || vertex >= strip.n_verts { return false }
        i = i + 1
    }
    i = 0
    while i < 8 {
        let light = sc.lights + (strip.area_light_base + i) as usize * layout.PBRT_LIGHT_SIZE
        // Triangle lights use the integer face index in the p1 slot.
        if mem.load_i32(light) != 3 || mem.load_i32(light + layout.PBRT_LIGHT_MESH_ID) != 1 ||
        mem.load_i32(light + layout.PBRT_LIGHT_P1) != i { return false }
        let width = 0.5 + ((i + 1) / 2) as f64 * 0.125
        if !close(shapes.tri_area(mesh, i) as f64, width * 0.375) { return false }
        i = i + 1
    }
    return true
}

fn emissive_curve() -> bool {
    let path = mem.literal("build/test_tmp/emissive-curve.pbrt")
    let input = mem.literal("WorldBegin\nAreaLightSource \"diffuse\" \"rgb L\" [1 2 3]\nShape \"trianglemesh\" \"point3 P\" [0 2 0 1 2 0 0 3 0] \"integer indices\" [0 1 2]\nShape \"curve\" \"string type\" \"flat\" \"point3 P\" [0 0 0 1 0 0 2 0 0 3 0 0] \"float width0\" 0.5 \"float width1\" 1 \"integer splitdepth\" 2\n")
    if scene_files.write_text(path, input) == 0 { return false }
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let valid = parser.parse_scene_file(path, sc) != 0 && curve_faces(codec.read_pbrt_scene(sc))
    scene.scene_free(sc)
    return valid
}

fn parallel_prototypes() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    ffi.lml_parallel_init(2)
    let parsed = parser.parse_scene_file(mem.literal("tests/data/parallel-prototypes.pbrt"), sc)
    ffi.lml_parallel_cleanup()
    let tree = sc + layout.PBRT_SCENE_BVH
    let valid = parsed != 0 && scene.scene_finalize(sc) != 0 &&
    scene.check_target_at(tree, rec.Vec3f { x: 0.0, y: 0.0, z: 5.0 }, 13) &&
    scene.check_target_at(tree, rec.Vec3f { x: 3.0, y: 0.0, z: 3.0 }, 11) &&
    scene.check_target_at(tree, rec.Vec3f { x: 6.0, y: 0.0, z: 2.0 }, 10) &&
    scene.check_target_at(tree, rec.Vec3f { x: 9.0, y: 0.0, z: 4.0 }, 12)
    scene.scene_free(sc)
    return valid
}

pub fn run() {
    ffi.lml_test_record(mem.literal("bvh/parallel_prototypes"), parallel_prototypes() as i32)
    ffi.lml_test_record(mem.literal("bvh/parallel_curves"), scene.check_parallel_curves() as i32)
    ffi.lml_test_record(mem.literal("lights/emissive_curve"), emissive_curve() as i32)
    ffi.lml_test_record(mem.literal("material/measured_azimuth"), measured_azimuth() as i32)
    ffi.lml_test_record(mem.literal("bvh/ordered_edges"), ordered_edges(false) as i32)
    ffi.lml_test_record(mem.literal("bvh/coincident_edges"), ordered_edges(true) as i32)
}
