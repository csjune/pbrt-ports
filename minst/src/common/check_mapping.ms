// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.layout
use abi.records as rec
use numeric.linalg_shims as lin
use render.procedural
use std.native as mem

fn close(value: f64, expected: f64) -> bool {
    return ffi.fabs_f64(value - expected) < 2e-7
}

fn axis(tex: usize, kind: usize, d: rec.TextureDiffs, p: rec.Vec3f, u: f64) -> bool {
    mem.store_i32(kind, 1)
    let sphere = procedural.image_coordinates(tex, p, rec.zero_vec2f(), d)
    mem.store_i32(kind, 2)
    let cylinder = procedural.image_coordinates(tex, p, rec.zero_vec2f(), d)
    return close(sphere.u as f64, u) && sphere.v == 1.0 &&
    sphere.dudx == 0.0 && sphere.dvdx == 0.0 && sphere.dudy == 0.0 && sphere.dvdy == 0.0 &&
    close(cylinder.u as f64, 0.5) && cylinder.v == 1.0 - p.z &&
    cylinder.dudx == 0.0 && cylinder.dvdx == 3.0 && cylinder.dudy == 0.0 && cylinder.dvdy == -2.0
}

fn polar_mapping() -> bool {
    let tex = mem.stack(layout.PBRT_TEXTURE_SIZE, 32)
    let mapping = mem.stack(layout.IMAGE_MAPPING_SIZE, 32)
    let kind = mapping + layout.IMAGE_MAPPING_KIND
    mem.fill(tex, 0, layout.PBRT_TEXTURE_SIZE)
    mem.store_usize(tex + layout.PBRT_TEXTURE_EXTRA, mapping)
    lin.mat4_identity(mapping)
    var d = rec.zero_texture_diffs()
    d.dpdx = lin.vec3_make(0.0, 2.0, 3.0)
    d.dpdy = lin.vec3_make(1.0, -1.0, -2.0)
    // At (0,-1,1), grad(s) = (0,-1,-1)/(2pi) and grad(t) = (1,0,0)/(2pi).
    // The image lookup reflects the t coordinate after the mapping.
    mem.store_i32(kind, 1)
    let c = procedural.image_coordinates(tex, lin.vec3_make(0.0, -1.0, 1.0), rec.zero_vec2f(), d)
    let scale: f64 = 1.0 / 6.283185307179586
    return close(c.u as f64, 0.25) && close(c.v as f64, 0.25) &&
    close(c.dudx as f64, -5.0 * scale) && c.dvdx == 0.0 &&
    close(c.dudy as f64, 3.0 * scale) && close(c.dvdy as f64, scale) &&
    axis(tex, kind, d, lin.vec3_make(0.0, 0.0, 2.0), 0.0) &&
    axis(tex, kind, d, lin.vec3_make(0.0, 0.0, -2.0), 1.0) &&
    axis(tex, kind, d, rec.zero_vec3f(), 0.5)
}

pub fn run() {
    ffi.lml_test_record(mem.literal("core/polar_mapping"), polar_mapping() as i32)
}
