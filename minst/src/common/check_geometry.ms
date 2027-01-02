// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use integrators.bdpt
use numeric.spectrum
use render.bssrdf
use render.lights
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

// Each included mesh starts with a valid face. Reject the entire directive
// on a bad complete face, but ignore a trailing partial face as v4 does.
fn check_mesh_indices(source: usize, triangles: bool, expected: bool) -> bool {
    let path = mem.literal("build/test_tmp/index-parent.pbrt")
    let child = mem.literal("build/test_tmp/index-child.pbrt")
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let written = scene_files.write_text(path, mem.literal("WorldBegin\nInclude \"index-child.pbrt\"\n")) != 0 && scene_files.write_text(child, source) != 0
    let parsed = written && parser.parse_scene_file(path, sc) != 0
    let slot = if triangles { layout.PBRT_SCENE_N_MESHES } else { layout.PBRT_SCENE_N_SHAPES }
    let count = mem.load_i32(sc + slot)
    scene.scene_free(sc)
    ffi.lml_fs_remove(path)
    ffi.lml_fs_remove(child)
    return written && parsed == expected && count == expected as i32
}

fn trianglemesh_indices() -> bool {
    let tail = check_mesh_indices(mem.literal("# Included geometry\n  Shape \"trianglemesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2]\n    \"integer indices\" [0 1 2 -1]\n"), true, true)
    let negative = check_mesh_indices(mem.literal("# Included geometry\n  Shape \"trianglemesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2]\n    \"integer indices\" [0 1 2 0 1 -1]\n"), true, false)
    let past = check_mesh_indices(mem.literal("# Included geometry\n  Shape \"trianglemesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2]\n    \"integer indices\" [0 1 2 0 1 3]\n"), true, false)
    return tail && negative && past
}

fn bilinearmesh_indices() -> bool {
    let tail = check_mesh_indices(mem.literal("# Included geometry\n  Shape \"bilinearmesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2 2 2 2]\n    \"integer indices\" [0 1 2 3 -1]\n"), false, true)
    let negative = check_mesh_indices(mem.literal("# Included geometry\n  Shape \"bilinearmesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2 2 2 2]\n    \"integer indices\" [0 1 2 3 0 1 2 -1]\n"), false, false)
    let past = check_mesh_indices(mem.literal("# Included geometry\n  Shape \"bilinearmesh\" \"point3 P\" [0 0 2 2 0 2 0 2 2 2 2 2]\n    \"integer indices\" [0 1 2 3 0 1 2 4]\n"), false, false)
    return tail && negative && past
}

// With area two and the receiver one unit along +Z, the position and
// incident PDFs are both 1/2. Masking does not renormalize either PDF.
fn emitter_sample(light: usize, meshes: usize, u: rec.Vec2f, point: rec.Vec3f, accept: bool) -> bool {
    let le = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let pp = mem.stack(layout.VEC2F_SIZE, 8)
    let pd = mem.stack(layout.VEC2F_SIZE, 8)
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let wi = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
    let ref = rec.Vec3f { x: point.x, y: point.y, z: point.z + 1.0 }
    let center = rec.Vec2f { x: 0.5, y: 0.5 }
    let lams = spectrum.swl_sample_visible(0.25).lambda
    let li = lights.light_sample_li(light, meshes, ref, rec.zero_vec3f(), u, 0.5, lams, 0)
    let emitted = bdpt.light_sample_le(light, meshes, u, center, 0.5, lams, le) != 0
    if (li.valid != 0) != accept || emitted != accept { return false }
    if accept {
        let s = codec.read_light_le_sample(le)
        if !(s.radiance.x > 0.0) || s.point.x != point.x || s.point.y != point.y || s.point.z != point.z ||
        s.position_pdf != 0.5 || !close(s.direction_pdf as f64, 0.3183098861837907) || li.pdf != 0.5 {
            return false
        }
    }
    codec.write_vec2f(pp, rec.zero_vec2f())
    codec.write_vec2f(pd, rec.zero_vec2f())
    bdpt.light_pdf_le(light, point, n, n, 1, pp, pd, u)
    if codec.read_vec2f(pp).x != 0.5 || !close(codec.read_vec2f(pd).x as f64, 0.3183098861837907) ||
    lights.light_pdf_li(light, ref, point, n, wi, 0, u) != 0.5 { return false }
    // The back hemisphere still has zero density on a one-sided light.
    bdpt.light_pdf_le(light, point, n, wi, 1, pp, pd, u)
    return codec.read_vec2f(pp).x == 0.5 && codec.read_vec2f(pd).x == 0.0
}

// Put the triangle on z = +/-0. Ask for the unrounded position so that
// interval midpoint arithmetic cannot erase the sign of zero.
fn signed_zero_mask(sc: rec.PbrtScene, negative: bool) -> bool {
    let mesh = codec.read_pbrt_tri_mesh(sc.meshes)
    let index = (mesh.reverse_orient >> 1) - 1
    if index < 0 || index >= sc.n_textures || mesh.n_verts != 3 { return false }
    let value = sc.textures + index as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_VALUE
    let width = layout.VEC3F_SIZE / 3
    // v4 HashFloat at (3/8, 5/4, +/-0), before rounding to Float.
    let low32: u32 = if negative { 0x90d33a62 } else { 0x9071ffca }
    let low64: u32 = if negative { 0x079498b0 } else { 0x0f67237d }
    let threshold32 = low32 as f32 * 2.3283064365386963e-10 as f32
    let threshold64 = low64 as f64 * 2.3283064365386963e-10
    let p = mem.stack(layout.VEC3F_SIZE, 8)
    let n = mem.stack(layout.VEC3F_SIZE, 8)
    for step in 0..2 {
        for i in 0..3 {
            let z = mesh.positions + i as usize * layout.VEC3F_SIZE + 2 * width
            let channel = value + i as usize * width
            if width == 4 {
                mem.store_f32(z, if negative { -0.0 } else { 0.0 })
                mem.store_i32(channel, mem.f32_bits(threshold32) as i32 - step)
            } else {
                mem.store_f64(z, if negative { -0.0 } else { 0.0 })
                mem.store_i64(channel, mem.f64_bits(threshold64) as i64 - step as i64)
            }
        }
        let pdf = lights.sample_area_pdf(sc.lights, sc.meshes, rec.Vec2f { x: 0.375, y: 0.375 }, 0.5, p, n, 0, 0)
        // Equality is accepted. One ULP below is rejected.
        if pdf != (if step == 0 { 0.5 } else { 0.0 }) { return false }
    }
    return true
}

fn fractional_emitter() -> bool {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    var valid = parser.parse_scene_file(mem.literal("tests/data/fractional-emitter.pbrt"), sc) != 0 && scene.scene_finalize(sc) != 0
    let s = codec.read_pbrt_scene(sc)
    valid = valid && s.n_meshes == 3 && s.n_lights == 3
    if valid {
        for i in 0..3 {
            let light = s.lights + i as usize * layout.PBRT_LIGHT_SIZE
            var point = rec.Vec3f { x: 0.375, y: 1.25, z: 2.0 }
            if i == 1 { point.z = 3.0 }
            if i == 2 { point.z = 4.0 }
            // v4 accepts only the first point at alpha 1/2. Literal zero
            // emits as a delta light, while a zero bilerp masks both points.
            valid = valid && lights.light_is_delta(light) == (i == 1) as i32 &&
            emitter_sample(light, s.meshes, rec.Vec2f { x: 0.375, y: 0.375 }, point, i != 2) &&
            emitter_sample(light, s.meshes, rec.Vec2f { x: 0.5, y: 0.875 }, rec.Vec3f { x: 1.25, y: 0.25, z: point.z }, i == 1)
        }
        valid = valid && signed_zero_mask(s, false) && signed_zero_mask(s, true)
    }
    scene.scene_free(sc)
    return valid
}

pub fn run() {
    ffi.lml_test_record(mem.literal("lights/fractional_emitter"), fractional_emitter() as i32)
    ffi.lml_test_record(mem.literal("parser/trianglemesh_indices"), trianglemesh_indices() as i32)
    ffi.lml_test_record(mem.literal("parser/bilinearmesh_indices"), bilinearmesh_indices() as i32)
    ffi.lml_test_record(mem.literal("bvh/parallel_prototypes"), parallel_prototypes() as i32)
    ffi.lml_test_record(mem.literal("bvh/parallel_curves"), scene.check_parallel_curves() as i32)
    ffi.lml_test_record(mem.literal("lights/emissive_curve"), emissive_curve() as i32)
    ffi.lml_test_record(mem.literal("material/measured_azimuth"), measured_azimuth() as i32)
    ffi.lml_test_record(mem.literal("bvh/ordered_edges"), ordered_edges(false) as i32)
    ffi.lml_test_record(mem.literal("bvh/coincident_edges"), ordered_edges(true) as i32)
}
