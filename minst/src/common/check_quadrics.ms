// SPDX-License-Identifier: Apache-2.0
use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use integrators.bdpt
use numeric.linalg_shims as lin
use numeric.spectrum
use render.lights
use render.shapes
use std.native as mem

fn close3(a: rec.Vec3f, b: rec.Vec3f) -> bool {
    return lin.vec3_len_sq(lin.vec3_sub(a, b)) < 1e-10
}

fn close2(a: rec.Vec2f, b: rec.Vec2f) -> bool {
    return ffi.fabs_f64((a.x - b.x) as f64) < 5e-6 && ffi.fabs_f64((a.y - b.y) as f64) < 5e-6
}

fn prepare(shape: usize, light: usize, geometry: rec.PbrtShape) {
    codec.write_pbrt_shape(shape, geometry)
    lin.xform_identity(shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    var area = rec.zero_pbrt_light()
    area.kind = 3
    area.flags = 1
    area.scale = 1.0
    area.rgb = rec.Vec3f { x: 1.0, y: 1.0, z: 1.0 }
    area.p0 = shapes.shape_area(shape)
    area.compensated_distribution = shape
    codec.write_pbrt_light(light, area)
}

// At the center of each remapped hemisphere, the ray must be +/-n
// and the two-sided directional density must be 1 / (2 pi).
fn emitted(light: usize, u: rec.Vec2f, point: rec.Vec3f, normal: rec.Vec3f, uv: rec.Vec2f, density: f64) -> bool {
    let le = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let pp = mem.stack(layout.VEC2F_SIZE, 8)
    let pd = mem.stack(layout.VEC2F_SIZE, 8)
    let wavelengths = spectrum.swl_sample_visible(0.25)
    for side in 0..2 {
        let v = rec.Vec2f { x: if side == 0 { 0.25 } else { 0.75 }, y: 0.5 }
        if bdpt.light_sample_le(light, 0, u, v, 0.5, wavelengths.lambda, le) == 0 {
            return false
        }
        let s = codec.read_light_le_sample(le)
        let d = if side == 0 { normal } else { lin.vec3_neg(normal) }
        codec.write_vec2f(pp, rec.zero_vec2f())
        codec.write_vec2f(pd, rec.zero_vec2f())
        bdpt.light_pdf_le(light, s.point, s.normal, s.direction, 1, pp, pd, s.uv)
        if !close3(s.point, point) || !close3(s.normal, normal) || !close3(s.direction, d) || !close2(s.uv, uv) ||
        !(ffi.fabs_f64(s.position_pdf as f64 - density) < 1e-6) ||
        !(ffi.fabs_f64(s.direction_pdf as f64 - 0.15915494309189535) < 1e-6) ||
        s.position_pdf != codec.read_vec2f(pp).x || !(ffi.fabs_f64((s.direction_pdf - codec.read_vec2f(pd).x) as f64) < 1e-6) {
            return false
        }
    }
    return true
}

fn incident(light: usize, ref: rec.Vec3f, u: rec.Vec2f, point: rec.Vec3f, normal: rec.Vec3f, uv: rec.Vec2f, density: f64) -> bool {
    let n = mem.stack(layout.VEC3F_SIZE, 8)
    let error = mem.stack(layout.VEC3F_SIZE, 8)
    let st = mem.stack(layout.VEC2F_SIZE, 8)
    let wavelengths = spectrum.swl_sample_visible(0.25)
    let s = lights.bdpt_sample_li_uv(light, 0, ref, rec.zero_vec3f(), u, 0.5, wavelengths.lambda, n, error, st)
    if s.valid == 0 {
        return false
    }
    let actual_n = codec.read_vec3f(n)
    let actual_uv = codec.read_vec2f(st)
    let reverse = lights.path_area_pdf(light, 0, 0, ref, rec.zero_vec3f(), s.point, actual_n, s.wi, actual_uv)
    return close3(s.point, point) && close3(actual_n, normal) && close2(actual_uv, uv) &&
    close3(s.wi, lin.vec3_normalize(lin.vec3_sub(point, ref))) &&
    ffi.fabs_f64(s.pdf as f64 - density) < 5e-6 && ffi.fabs_f64((s.pdf - reverse) as f64) < 3e-6
}

fn rejected(light: usize, ref: rec.Vec3f, u: rec.Vec2f) -> bool {
    let wavelengths = spectrum.swl_sample_visible(0.25)
    let s = lights.light_sample_li(light, 0, ref, rec.zero_vec3f(), u, 0.5, wavelengths.lambda, 0)
    return s.valid == 0 && s.pdf == 0.0
}

fn disk() -> bool {
    let shape = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    var g = rec.zero_pbrt_shape()
    g.kind = 1
    g.p0 = 2.0
    g.p2 = 1.0
    g.p3 = 3.141592653589793
    prepare(shape, light, g)
    let eye = rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 }
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let u = rec.Vec2f { x: 0.5, y: 0.25 }
    // With r² = 5/2 and phi = pi/4 the distance squared is 13/2.
    let p = rec.Vec3f { x: 1.11803398875, y: 1.11803398875, z: 0.0 }
    let uv = rec.Vec2f { x: 0.25, y: 0.418861169916 }
    let sector = emitted(light, u, p, n, uv, 0.212206590789) && incident(light, eye, u, p, n, uv, 1.758324014439)
    let hole = lights.light_pdf_li(light, eye, rec.zero_vec3f(), n, lin.vec3_neg(n), 0, uv)
    let cut = lights.light_pdf_li(light, eye, rec.Vec3f { x: 0.0, y: -1.5, z: 0.0 }, n, rec.Vec3f { x: 0.0, y: -0.6, z: -0.8 }, 0, uv)
    g.p3 = 6.283185307179586
    prepare(shape, light, g)
    let ring = emitted(light, u, rec.Vec3f { x: 0.0, y: 1.581138830084, z: 0.0 }, n, uv, 0.106103295395)
    g.p2 = 0.0
    prepare(shape, light, g)
    let full = emitted(light, rec.Vec2f { x: 0.625, y: 0.5 }, rec.Vec3f { x: 0.5, y: 0.0, z: 0.0 }, n, rec.Vec2f { x: 0.0, y: 0.75 }, 0.079577471546)
    g.p3 = 3.141592653589793
    prepare(shape, light, g)
    let center = emitted(light, rec.Vec2f { x: 0.0, y: 0.875 }, rec.zero_vec3f(), n, rec.Vec2f { x: 0.0, y: 1.0 }, 0.159154943092)
    return sector && hole == 0.0 && cut == 0.0 && ring && full && center
}

fn quarter_cap() -> rec.PbrtShape {
    var g = rec.zero_pbrt_shape()
    g.p0 = 1.0
    g.p2 = 1.0
    g.p3 = 1.5707963267948966
    g.p4 = 1.5707963267948966
    return g
}

fn inside() -> bool {
    let shape = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    var g = quarter_cap()
    prepare(shape, light, g)
    let u = rec.Vec2f { x: 0.5, y: 0.5 }
    let p = rec.Vec3f { x: 0.612372435696, y: 0.612372435696, z: 0.5 }
    let uv = rec.Vec2f { x: 0.5, y: 0.333333333333 }
    let emission = emitted(light, u, p, p, uv, 0.636619772368)
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let pole = emitted(light, rec.Vec2f { x: 0.0, y: 0.875 }, n, n, rec.Vec2f { x: 0.0, y: 1.0 }, 0.636619772368)
    let center = incident(light, rec.zero_vec3f(), u, p, p, uv, 0.636619772368)
    let boundary = incident(light, lin.vec3_neg(n), u, p, p, uv, 2.205315581687)
    let missing = lights.light_pdf_li(light, rec.zero_vec3f(), lin.vec3_neg(p), lin.vec3_neg(p), lin.vec3_neg(p), 0, uv)
    mem.store_i32(light + layout.PBRT_LIGHT_FLAGS, 0)
    let back = rejected(light, rec.zero_vec3f(), u)
    g.p1 = -1.0
    g.p3 = 6.283185307179586
    g.p4 = 3.141592653589793
    prepare(shape, light, g)
    let q = rec.Vec3f { x: -0.968245836552, y: 0.0, z: -0.25 }
    let full = emitted(light, rec.Vec2f { x: 0.625, y: 0.5 }, q, q, rec.Vec2f { x: 0.5, y: 0.419569376745 }, 0.079577471546)
    return emission && pole && center && boundary && missing == 0.0 && back && full
}

fn outside() -> bool {
    let shape = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    var g = quarter_cap()
    prepare(shape, light, g)
    let eye = rec.Vec3f { x: 0.0, y: 0.0, z: -2.0 }
    let u = rec.Vec2f { x: 0.25, y: 0.625 }
    // Both roots have phi = pi/4. Removing the lower hemisphere exposes
    // the farther one without changing the full-cone proposal density.
    let far = rec.Vec3f { x: 0.506535213645, y: 0.506535213645, z: 0.697742183528 }
    let uv = rec.Vec2f { x: 0.5, y: 0.491623762068 }
    let second = incident(light, eye, u, far, far, uv, 1.187948667789)
    let miss = rejected(light, eye, rec.Vec2f { x: 0.25, y: 0.125 })
    let cut = lights.light_pdf_li(light, eye, far, far, rec.Vec3f { x: -0.2, y: 0.0, z: 0.97979589711 }, 0, uv)
    let beyond = lights.light_pdf_li(light, eye, far, far, rec.Vec3f { x: 0.0, y: 0.6, z: 0.8 }, 0, uv)
    mem.store_i32(light + layout.PBRT_LIGHT_FLAGS, 0)
    let back = rejected(light, eye, u)
    g.p1 = -1.0
    g.p4 = 3.141592653589793
    prepare(shape, light, g)
    let near = rec.Vec3f { x: 0.195047072167, y: 0.195047072167, z: -0.961204077851 }
    let first = incident(light, eye, u, near, near, rec.Vec2f { x: 0.5, y: 0.088955402830 }, 1.187948667789)
    // A translated cap clipped only in z must still find the farther
    // intersection. Reversing orientation makes that side visible.
    g = quarter_cap()
    g.p3 = 6.283185307179586
    g.reverse_orient = 1
    prepare(shape, light, g)
    let shift = rec.Vec3f { x: 1.0, y: -2.0, z: 4.0 }
    lin.xform_translate(shift, shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_i32(light + layout.PBRT_LIGHT_FLAGS, 0)
    let moved = incident(light, lin.vec3_add(eye, shift), u, lin.vec3_add(far, shift), lin.vec3_neg(far), rec.Vec2f { x: 0.125, y: 0.491623762068 }, 1.187948667789)
    return second && miss && cut == 0.0 && beyond == 0.0 && back && first && moved
}

fn empty(g: rec.PbrtShape) -> bool {
    let shape = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    let le = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let pp = mem.stack(layout.VEC2F_SIZE, 8)
    let pd = mem.stack(layout.VEC2F_SIZE, 8)
    prepare(shape, light, g)
    let wavelengths = spectrum.swl_sample_visible(0.25)
    let eye = rec.Vec3f { x: 0.0, y: 0.0, z: -2.0 }
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let u = rec.Vec2f { x: 0.25, y: 0.625 }
    let p = mem.stack(layout.VEC3F_SIZE, 8)
    let normal = mem.stack(layout.VEC3F_SIZE, 8)
    let error = mem.stack(layout.VEC3F_SIZE, 8)
    let uv = mem.stack(layout.VEC2F_SIZE, 8)
    codec.write_vec2f(pp, u)
    let face = shapes.shape_sample_emitter_pdf(shape, u, p, normal, uv, error, pp)
    let invalid = face < 0 && codec.read_vec2f(pp).x == 0.0
    let emitted_ray = bdpt.light_sample_le(light, 0, u, u, 0.5, wavelengths.lambda, le)
    codec.write_vec2f(pp, u)
    codec.write_vec2f(pd, u)
    bdpt.light_pdf_le(light, n, n, n, 1, pp, pd, u)
    return invalid && shapes.shape_area(shape) == 0.0 && shapes.shape_emitter_pdf(shape, u, 0.0) == 0.0 &&
    emitted_ray == 0 && codec.read_vec2f(pp).x == 0.0 && codec.read_vec2f(pd).x == 0.0 &&
    rejected(light, eye, u) && lights.light_pdf_li(light, eye, n, n, n, 0, u) == 0.0
}

fn zero_area() -> bool {
    var g = quarter_cap()
    g.p1 = 1.0
    let flat = empty(g)
    g.p1 = 0.0
    g.p3 = 0.0
    let meridian = empty(g)
    g.kind = 1
    g.p3 = 3.141592653589793
    return flat && meridian && empty(g)
}

pub fn run() {
    ffi.lml_test_record(mem.literal("parity/annular_sector"), disk() as i32)
    ffi.lml_test_record(mem.literal("parity/clipped_sphere_inside"), inside() as i32)
    ffi.lml_test_record(mem.literal("parity/clipped_sphere_outside"), outside() as i32)
    ffi.lml_test_record(mem.literal("parity/empty_quadric"), zero_area() as i32)
}
