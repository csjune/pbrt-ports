// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use render.bssrdf
use render.order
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

pub fn run() {
    ffi.lml_test_record(mem.literal("material/measured_azimuth"), measured_azimuth() as i32)
    ffi.lml_test_record(mem.literal("bvh/ordered_edges"), ordered_edges(false) as i32)
    ffi.lml_test_record(mem.literal("bvh/coincident_edges"), ordered_edges(true) as i32)
}
