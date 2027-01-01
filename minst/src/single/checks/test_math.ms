use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use common.check_cpu_math
use common.check_number
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.env_map
use render.materials
use std.native as mem
use tables.fixtures
use tables.rgb2spec_init
use tables.spectrum_data
use tables.storage as data

fn lml_test_begin(name: usize) {
    mem.store_usize(fixtures.tm_name(), name)
    mem.store_i32(fixtures.tm_ok(), 1)
}

fn lml_test_assert_true(cond: i32, msg: usize) {
    if cond != 0 {
        return
    }
    mem.store_i32(fixtures.tm_ok(), 0)
}

fn lml_test_assert_eq_i64(a: i64, b: i64, msg: usize) {
    lml_test_assert_true((a == b) as i32, msg)
}

fn lml_test_end() {
    let nm: usize = mem.load_usize(fixtures.tm_name())
    let ok_value: i32 = mem.load_i32(fixtures.tm_ok())
    ffi.lml_test_record(nm, ok_value)
}

fn near_f32(a: f32, b: f32, tol: f32) -> i32 {
    let ad: f32 = ffi.fabs_f32(a - b)
    return (ad <= tol) as i32
}

// 1. Half, NextFloat, DiffOfProducts, Quadratic, Interval
fn t_float_bits() {
    let t0: usize = mem.stack(4, 4)
    let t1: usize = mem.stack(4, 4)
    lml_test_begin(mem.literal("math/half_and_float_bits"))
    let h1: i16 = ffi.lml_f32_to_half(-2.5 as f32)
    let f1: f32 = ffi.lml_half_to_f32(h1)
    let ok1: i32 = near_f32(f1, -2.5 as f32, 0.0 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let h2: i16 = ffi.lml_f32_to_half(1.5258789e-5 as f32)
    let f2: f32 = ffi.lml_half_to_f32(h2)
    let ok2: i32 = near_f32(f2, 1.5258789e-5 as f32, 0.0 as f32)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let u1: f32 = ffi.lml_next_float_up(1.0 as f32)
    let d1: f32 = ffi.lml_next_float_down(u1)
    let ok3: i32 = near_f32(d1, 1.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok3, mem.literal("math check"))
    lml_test_assert_true((u1 > 1.0 as f32) as i32, mem.literal("math check"))
    let dop: f32 = float_bits.diff_of_products(3.0 as f32, 7.0 as f32, 4.0 as f32, 5.0 as f32)
    let ok4: i32 = near_f32(dop, 1.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok4, mem.literal("math check"))
    let qok: i32 = float_bits.quadratic(1.0 as f32, -5.0 as f32, 6.0 as f32, t0, t1)
    lml_test_assert_true(qok, mem.literal("math check"))
    let r0: f32 = mem.load_f32(t0)
    let r1: f32 = mem.load_f32(t1)
    let ok5: i32 = near_f32(r0, 2.0 as f32, 1e-6 as f32)
    let ok6: i32 = near_f32(r1, 3.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok5, mem.literal("math check"))
    lml_test_assert_true(ok6, mem.literal("math check"))
    let ia: rec.Interval = float_bits.interval_from_err(2.0 as f32, 0.5 as f32)
    let ib: rec.Interval = float_bits.interval_from_err(3.0 as f32, 1.0 as f32)
    let im: rec.Interval = float_bits.interval_mul(ia, ib)
    let ok7: bool = im.lo <= 3.0 as f32
    lml_test_assert_true((ok7 && (im.hi >= 10.0 as f32)) as i32, mem.literal("math check"))
    lml_test_end()
}

// 2. Vec3f, Frame, OctahedralVector
fn t_vec_frame_oct() {
    lml_test_begin(mem.literal("math/vec3_frame_octahedr"))
    let t: f32 = 0.0 as f32 + 0.1 as f32
    let left: f32 = (1.0 as f32 - t) * t
    let expected: f32 = left + (t * 0.9 as f32)
    let interp: f32 = float_bits.lerp(t, t, 0.9 as f32)
    lml_test_assert_true((interp == expected) as i32, mem.literal("math check"))
    let da: rec.Vec3f = linalg_shims.vec3_make(- (t * t), t, 0.0 as f32)
    let db: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, t, 0.0 as f32)
    let cancel: f32 = linalg_shims.vec3_dot(da, db)
    lml_test_assert_true((cancel == 0.0 as f32) as i32, mem.literal("math check"))
    // Rounded vector products cancel. The compensated normal dot is -ulp(1)^2.
    let hi: f32 = ffi.lml_next_float_up(1.0 as f32)
    let gn = linalg_shims.vec3_make(hi, 1.0 as f32, 0.0 as f32)
    let ref = linalg_shims.vec3_make(2.0 as f32 - hi, -1.0 as f32, 0.0 as f32)
    let plain = linalg_shims.vec3_dot(gn, ref)
    let ff = linalg_shims.vec3_face_forward(gn, ref)
    lml_test_assert_true((plain == 0.0 as f32 && ff.y == -1.0 as f32) as i32, mem.literal("normal face forward"))
    let z0: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 2.0 as f32, 3.0 as f32)
    let z: rec.Vec3f = linalg_shims.vec3_normalize(z0)
    let fr: rec.Frame = linalg_shims.frame_from_unit_z(z)
    let v0: rec.Vec3f = linalg_shims.vec3_make(-0.5 as f32, 0.25 as f32, 0.75 as f32)
    let v: rec.Vec3f = linalg_shims.vec3_normalize(v0)
    let vl: rec.Vec3f = linalg_shims.frame_to_local(fr, v)
    let vw: rec.Vec3f = linalg_shims.frame_from_local(fr, vl)
    let d: f32 = linalg_shims.vec3_dot(v, vw)
    let ok1: i32 = near_f32(d, 1.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let n: rec.Vec3f = linalg_shims.vec3_make(0.7431169 as f32, -0.39465404 as f32, -0.5403938 as f32)
    let du: rec.Vec3f = linalg_shims.vec3_make(1.9837475 as f32, 3.735313 as f32, 0.0 as f32)
    let sf: rec.Frame = linalg_shims.shading_frame(du, n)
    let wo: rec.Vec3f = linalg_shims.vec3_make(-0.21408409 as f32, 0.21823664 as f32, -0.95212436 as f32)
    let local: rec.Vec3f = linalg_shims.bsdf_to_local(sf, wo)
    let xok: bool = local.x == 0.092328325 as f32
    let yok: bool = local.y == -0.95861906 as f32
    let zok: bool = local.z == 0.26930466 as f32
    lml_test_assert_true(((xok && yok) && zok) as i32, mem.literal("math check"))
    let glass_n: rec.Vec3f = linalg_shims.vec3_make(0.029956749 as f32, -0.48795533 as f32, 0.87235445 as f32)
    let glass_du: rec.Vec3f = linalg_shims.vec3_make(2.4527311 as f32, 0.15057905 as f32, 0.0 as f32)
    let glass_frame: rec.Frame = linalg_shims.shading_frame(glass_du, glass_n)
    let glass_local: rec.Vec3f = linalg_shims.vec3_make(0.23317395 as f32, 0.96770996 as f32, 0.09574795 as f32)
    let glass_world: rec.Vec3f = linalg_shims.bsdf_from_local(glass_frame, glass_local)
    lml_test_assert_true((glass_world.x == 0.18387485 as f32) as i32, mem.literal("math check"))
    lml_test_assert_true((glass_world.y == 0.8101671 as f32) as i32, mem.literal("math check"))
    lml_test_assert_true((glass_world.z == 0.5566144 as f32) as i32, mem.literal("math check"))
    let gw_ref: rec.Vec3f = linalg_shims.vec3_make(0.18387485 as f32, 0.81016713 as f32, 0.5566144 as f32)
    let gc: f32 = linalg_shims.abs_dot_normal(gw_ref, glass_n)
    lml_test_assert_true((gc == 0.09574797 as f32) as i32, mem.literal("math check"))
    let neg_v0: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, -0.5 as f32, -0.75 as f32)
    let neg_v: rec.Vec3f = linalg_shims.vec3_normalize(neg_v0)
    let pk: i32 = linalg_shims.octahedral_encode(neg_v)
    let dec: rec.Vec3f = linalg_shims.octahedral_decode(pk)
    let od: f32 = linalg_shims.vec3_dot(neg_v, dec)
    let ok2: i32 = near_f32(od, 1.0 as f32, 0.0001 as f32)
    lml_test_assert_true(ok2, mem.literal("math check"))
    lml_test_end()
}

// 3. Bounds3f SIMD IntersectP
fn t_bounds3() {
    let box: usize = mem.stack(layout.BOUNDS3F_SIZE, 4)
    lml_test_begin(mem.literal("math/bounds3_intersects_ray"))
    let b0: rec.Bounds3f = linalg_shims.bounds3_empty()
    let p0: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, -1.0 as f32)
    let p1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let b1: rec.Bounds3f = linalg_shims.bounds3_union_pt(b0, p0)
    let b2: rec.Bounds3f = linalg_shims.bounds3_union_pt(b1, p1)
    codec.write_bounds3f(box, b2)
    let sa: f32 = linalg_shims.bounds3_surface_area(b2)
    let ok_sa: i32 = near_f32(sa, 24.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_sa, mem.literal("math check"))
    let ro1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -5.0 as f32)
    let id1: rec.Vec3f = linalg_shims.vec3_make(mem.f32_from_bits(0x7f800000), mem.f32_from_bits(0x7f800000), 1.0 as f32)
    let h1: i32 = linalg_shims.bounds3_intersects_ray(box, ro1, id1, 100.0 as f32, 0)
    lml_test_assert_true(h1, mem.literal("math check"))
    let ro2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let id2: rec.Vec3f = linalg_shims.vec3_make(mem.f32_from_bits(0x7f800000), mem.f32_from_bits(0x7f800000), -1.0 as f32)
    let h2: i32 = linalg_shims.bounds3_intersects_ray(box, ro2, id2, 100.0 as f32, 4)
    lml_test_assert_true(h2, mem.literal("math check"))
    let ro3: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, 0.0 as f32, -5.0 as f32)
    let h3: i32 = linalg_shims.bounds3_intersects_ray(box, ro3, id1, 100.0 as f32, 0)
    lml_test_assert_true((h3 == 0) as i32, mem.literal("math check"))
    let ro4: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 0.0 as f32, -5.0 as f32)
    let h4: i32 = linalg_shims.bounds3_intersects_ray(box, ro4, id1, 100.0 as f32, 0)
    lml_test_assert_true(h4, mem.literal("math check"))
    let ro5: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, -5.0 as f32)
    let h5: i32 = linalg_shims.bounds3_intersects_ray(box, ro5, id1, 100.0 as f32, 0)
    lml_test_assert_true(h5, mem.literal("math check"))
    let ro6: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 1.0 as f32, -5.0 as f32)
    let h6: i32 = linalg_shims.bounds3_intersects_ray(box, ro6, id1, mem.f32_from_bits(0x7f800000), 0)
    lml_test_assert_true(h6, mem.literal("math check"))
    let ro7: rec.Vec3f = linalg_shims.vec3_make(-2.0 as f32, 0.0 as f32, -5.0 as f32)
    let h7: i32 = linalg_shims.bounds3_intersects_ray(box, ro7, id1, mem.f32_from_bits(0x7f800000), 0)
    lml_test_assert_true((h7 == 0) as i32, mem.literal("math check"))
    lml_test_end()
}

// 4. SquareMatrix3, SquareMatrix4, Transform
fn t_matrix_xform() {
    let m3: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let m3i: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let m3p: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let xf_t: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let xf_r: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let xf_c: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let m4p: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    lml_test_begin(mem.literal("math/matrix_and_transform"))
    mem.store_f32(m3, 2.0 as f32)
    mem.store_f32(m3 + 4, 1.0 as f32)
    mem.store_f32(m3 + 8, 0.0 as f32)
    mem.store_f32(m3 + 12, 0.0 as f32)
    mem.store_f32(m3 + 16, 3.0 as f32)
    mem.store_f32(m3 + 20, 1.0 as f32)
    mem.store_f32(m3 + 24, 1.0 as f32)
    mem.store_f32(m3 + 28, 0.0 as f32)
    mem.store_f32(m3 + 32, 4.0 as f32)
    let inv3_ok: i32 = linalg_shims.mat3_invert(m3, m3i)
    lml_test_assert_true(inv3_ok, mem.literal("math check"))
    linalg_shims.mat3_mul(m3, m3i, m3p)
    let p00: f32 = mem.load_f32(m3p)
    let p01: f32 = mem.load_f32(m3p + 4)
    let ok1: i32 = near_f32(p00, 1.0 as f32, 1e-6 as f32)
    let ok2: i32 = near_f32(p01, 0.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    lml_test_assert_true(ok2, mem.literal("math check"))
    let dt: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 2.0 as f32, 3.0 as f32)
    let ax: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    linalg_shims.xform_translate(dt, xf_t)
    linalg_shims.xform_rotate_deg(90.0 as f32, ax, xf_r)
    linalg_shims.xform_mul(xf_t, xf_r, xf_c)
    let pt: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let xf_m: usize = xf_c + layout.TRANSFORM_MATRIX
    let pt_out: rec.Vec3f = linalg_shims.mat4_apply_point(xf_m, pt)
    let okx: i32 = near_f32(pt_out.x, 1.0 as f32, 1e-6 as f32)
    let oky: i32 = near_f32(pt_out.y, 3.0 as f32, 1e-6 as f32)
    let okz: i32 = near_f32(pt_out.z, 3.0 as f32, 1e-6 as f32)
    lml_test_assert_true(okx, mem.literal("math check"))
    lml_test_assert_true(oky, mem.literal("math check"))
    lml_test_assert_true(okz, mem.literal("math check"))
    linalg_shims.mat4_mul(xf_m, xf_c + layout.TRANSFORM_INVERSE, m4p)
    let pt_id: rec.Vec3f = linalg_shims.mat4_apply_point(m4p, dt)
    let okix: i32 = near_f32(pt_id.x, 1.0 as f32, 1e-6 as f32)
    let okiy: i32 = near_f32(pt_id.y, 2.0 as f32, 1e-6 as f32)
    let okiz: i32 = near_f32(pt_id.z, 3.0 as f32, 1e-6 as f32)
    lml_test_assert_true(okix, mem.literal("math check"))
    lml_test_assert_true(okiy, mem.literal("math check"))
    lml_test_assert_true(okiz, mem.literal("math check"))
    // The last row gives w = 3. Multiplying by a rounded reciprocal
    // changes all three coordinates by one ULP in both precisions.
    linalg_shims.mat4_identity(m4p)
    codec.write_f32x4(m4p + layout.SQUARE_MATRIX4_ROWS + 48, rec.F32x4 { x: 0.5, y: 0.0, z: 0.0, w: 0.5 })
    let proj = linalg_shims.mat4_apply_point(m4p, rec.Vec3f { x: 5.0, y: -7.0, z: 10.0 })
    let w: f32 = 3.0
    let exact = proj.x == 5.0 as f32 / w && proj.y == -7.0 as f32 / w && proj.z == 10.0 as f32 / w
    lml_test_assert_true(exact as i32, mem.literal("homogeneous point division"))
    // Only ApplyInverse groups z and translation before adding x.
    let p = rec.Vec3f { x: 1.0, y: 0.0, z: 1.0 }
    let forward = linalg_shims.mat4_apply_point(fixtures.inverse_cancellation(), p)
    let grouped = linalg_shims.mat4_apply_inverse_point(fixtures.inverse_cancellation(), p)
    lml_test_assert_true((forward.x == 0.0 && grouped.x == 1.0) as i32, mem.literal("point addition order"))
    codec.write_transform(xf_t, rec.zero_transform())
    let ny: f32 = 1.0 as f32 / 10.0 as f32
    mem.store_f32(xf_t + layout.TRANSFORM_INVERSE + layout.SQUARE_MATRIX4_ROWS, ny * -3.0 as f32)
    mem.store_f32(xf_t + layout.TRANSFORM_INVERSE + layout.SQUARE_MATRIX4_ROWS + 16, 3.0 as f32)
    mem.store_f32(xf_t + layout.TRANSFORM_INVERSE + layout.SQUARE_MATRIX4_ROWS + 4, 2.0 as f32)
    let normal: rec.Vec3f = vec.with_vec3f_1(rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, ny)
    let rotated: rec.Vec3f = linalg_shims.xform_apply_normal(xf_t, normal)
    let zero_x: bool = rotated.x == 0.0 as f32
    lml_test_assert_true((zero_x && (rotated.y == 2.0 as f32)) as i32, mem.literal("math check"))
    linalg_shims.xform_look_at(rec.Vec3f { x: 0.0 as f32, y: 16.0 as f32, z: -25.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 17.0 as f32, z: -24.0 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, xf_r)
    linalg_shims.xform_look_at(rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: -1.5625 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 2.0 as f32, z: -0.5625 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, xf_c)
    let far_x: f32 = mem.load_f32(xf_r)
    let near_x: f32 = mem.load_f32(xf_c)
    lml_test_assert_true((far_x == near_x) as i32, mem.literal("math check"))
    lml_test_end()
}

// Compare the disk coordinates and the reconstructed height separately. A
// unit length test alone misses a switch between a positive and a zero PDF.
fn check_cosine_sample(u: f32, v: f32, x: f32, y: f32, z: f32) {
    let a: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let b: rec.Vec2f = vec.with_vec2f_1(a, v)
    let w: rec.Vec3f = sampling.sample_cosine_hemisphere(b)
    let wz: f32 = w.z
    let ex: bool = w.x == x
    let ey: bool = w.y == y
    let ez: bool = wz == z
    lml_test_assert_true((ex && ey) as i32, mem.literal("math check"))
    lml_test_assert_true(ez as i32, mem.literal("math check"))
    let pdf: f32 = sampling.cosine_hemisphere_pdf(wz)
    let positive: bool = pdf > 0.0 as f32
    let zero: bool = pdf == 0.0 as f32
    lml_test_assert_true((if z > 0.0 as f32 { positive } else { zero }) as i32, mem.literal("math check"))
}

fn t_cosine_reference() {
    lml_test_begin(mem.literal("math/cosine_rim"))
    check_cosine_sample(0.0068359375 as f32, 0.0 as f32, -0.6994733214378357 as f32, -0.7146586775779724 as f32, 0.000244140625 as f32)
    check_cosine_sample(0.055664062 as f32, 0.0 as f32, -0.6426569819450378 as f32, -0.7661539912223816 as f32, 0.000244140625 as f32)
    check_cosine_sample(0.16503906 as f32, 0.0 as f32, -0.502212405204773 as f32, -0.8647443056106567 as f32, 0.0 as f32)
    lml_test_end()
    lml_test_begin(mem.literal("math/cosine_floor"))
    check_cosine_sample(0.9025323 as f32, 0.39111686 as f32, 0.7869650721549988 as f32, -0.16974958777427673 as f32, 0.5931872129440308 as f32)
    check_cosine_sample(0.14725356 as f32, 0.37588108 as f32, -0.6787241697311401 as f32, -0.19249337911605835 as f32, 0.7087169885635376 as f32)
    check_cosine_sample(0.30881298 as f32, 0.875281 as f32, -0.29236647486686707 as f32, 0.6912778615951538 as f32, 0.6608000993728638 as f32)
    check_cosine_sample(0.6238486 as f32, 0.25720757 as f32, 0.18937842547893524 as f32, -0.4471336007118225 as f32, 0.874189555644989 as f32)
    lml_test_end()
}

fn t_sampling() {
    let vals: usize = mem.stack(16, 4)
    let pc: usize = mem.stack(layout.PIECEWISE_CONSTANT1D_SIZE, 8)
    let pdf: usize = mem.stack(4, 4)
    let off: usize = mem.stack(4, 4)
    lml_test_begin(mem.literal("math/sampling_and_pc1d"))
    let ph: f32 = sampling.power_heuristic(1, 0.5 as f32, 1, 0.5 as f32)
    let ok1: i32 = near_f32(ph, 0.5 as f32, 1e-6 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let u: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.75 as f32)
    let w: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
    let wl: f32 = linalg_shims.vec3_len(w)
    let ok2: i32 = near_f32(wl, 1.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let b: rec.Vec3f = sampling.sample_uniform_triangle_barycentric(u)
    let ok3: i32 = near_f32((b.x + b.y) + b.z, 1.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok3, mem.literal("math check"))
    let br: rec.Vec3f = sampling.sample_uniform_triangle_barycentric(rec.Vec2f { x: 0.2 as f32, y: 0.3 as f32 })
    lml_test_assert_true((br.z == 0.6999999 as f32) as i32, mem.literal("math check"))
    mem.store_f32(vals, 1.0 as f32)
    mem.store_f32(vals + 4, 3.0 as f32)
    mem.store_f32(vals + 8, 0.0 as f32)
    mem.store_f32(vals + 12, 0.0 as f32)
    let iok: i32 = sampling.pc1d_init(pc, vals, 4, 0.0 as f32, 4.0 as f32)
    lml_test_assert_true(iok, mem.literal("math check"))
    let sx: f32 = sampling.pc1d_sample(pc, 0.5 as f32, pdf, off)
    let ov: i32 = mem.load_i32(off)
    lml_test_assert_eq_i64(ov as i64, 1, mem.literal("math check"))
    let ok4: i32 = near_f32(sx, 1.3333334 as f32, 1e-6 as f32)
    lml_test_assert_true(ok4, mem.literal("math check"))
    sampling.pc1d_free(pc)
    lml_test_end()
}

// 6. Low-Discrepancy & Embedded LUTs (Primes, Sobol, PMJ02BN, BlueNoise, Morton)
fn t_lowdiscrepancy() {
    lml_test_begin(mem.literal("math/lowdiscrepancy_and_lut"))
    let ri1: f32 = sampling.radical_inverse_indexed(0, 1)
    let ri2: f32 = sampling.radical_inverse_indexed(0, 2)
    let ri3: f32 = sampling.radical_inverse_indexed(0, 3)
    let ok1: i32 = near_f32(ri1, 0.5 as f32, 0.0 as f32)
    let ok2: i32 = near_f32(ri2, 0.25 as f32, 0.0 as f32)
    let ok3: i32 = near_f32(ri3, 0.75 as f32, 0.0 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    lml_test_assert_true(ok2, mem.literal("math check"))
    lml_test_assert_true(ok3, mem.literal("math check"))
    let sb1: f32 = sampling.sobol_sample(1, 0, 0, 0)
    let ok4: i32 = near_f32(sb1, 0.5 as f32, 0.0 as f32)
    lml_test_assert_true(ok4, mem.literal("math check"))
    let pmj: rec.Vec2f = sampling.get_pmj02bn_sample(0, 7)
    let px: f32 = pmj.x
    let py: f32 = pmj.y
    let pmj_ok0: bool = px >= 0.0 as f32
    let pmj_ok1: bool = px < 1.0 as f32
    let pmj_ok2: bool = py >= 0.0 as f32
    let pmj_ok3: bool = py < 1.0 as f32
    let pmj_a: bool = pmj_ok0 && pmj_ok1
    lml_test_assert_true((pmj_a && (pmj_ok2 && pmj_ok3)) as i32, mem.literal("math check"))
    let exact = sampling.bluenoise_unorm_f32(0, 0, 74)
    lml_test_assert_true((exact == mem.f32_from_bits(0x3ed880d9) as f32) as i32, mem.literal("PMJ02BN blue noise"))
    let bn: f32 = sampling.bluenoise_unorm_f32(0, 13, 29)
    let bn0: bool = bn >= 0.0 as f32
    lml_test_assert_true((bn0 && (bn <= 1.0 as f32)) as i32, mem.literal("math check"))
    let m: i64 = sampling.encode_morton2(3, 5)
    lml_test_assert_eq_i64(m, 39, mem.literal("math check"))
    lml_test_end()
}

// 7. Perlin Noise & Cubic Bezier
fn t_noise_bezier() {
    let cp: usize = mem.stack(48, 4)
    let deriv: usize = mem.stack(layout.VEC3F_SIZE, 4)
    lml_test_begin(mem.literal("math/noise_and_bezier"))
    let nv: f32 = linalg_shims.perlin_noise3(1.25 as f32, -2.5 as f32, 0.75 as f32)
    let anv: f32 = ffi.fabs_f32(nv)
    lml_test_assert_true((anv <= 1.0 as f32) as i32, mem.literal("math check"))
    let edge_noise: f32 = linalg_shims.perlin_noise3(0.28125 as f32, -0.0029296875 as f32, 1.28125 as f32)
    lml_test_assert_true((edge_noise == -0.4113224 as f32) as i32, mem.literal("math check"))
    let c0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let c1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let c2: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, 0.0 as f32, 0.0 as f32)
    let c3: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 0.0 as f32, 0.0 as f32)
    codec.write_vec3f(cp, c0)
    codec.write_vec3f(cp + layout.VEC3F_SIZE, c1)
    codec.write_vec3f(cp + 2 as usize * layout.VEC3F_SIZE, c2)
    codec.write_vec3f(cp + 3 as usize * layout.VEC3F_SIZE, c3)
    let bv: rec.Vec3f = linalg_shims.eval_cubic_bezier(cp, 0.5 as f32, deriv)
    let dv: rec.Vec3f = codec.read_vec3f(deriv)
    let ok1: i32 = near_f32(bv.x, 1.5 as f32, 1e-6 as f32)
    let ok2: i32 = near_f32(dv.x, 3.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    lml_test_assert_true(ok2, mem.literal("math check"))
    lml_test_end()
}

// 8. Blackbody, Named Spectra, SampledWavelengths, sRGB transfer
fn t_spectrum_basic() {
    let cnt: usize = mem.stack(4, 4)
    let is_d: usize = mem.stack(4, 4)
    lml_test_begin(mem.literal("math/spectrum_blackbody_srgb"))
    let bb: f32 = spectrum.blackbody_normalized(501.0 as f32, 5778.0 as f32)
    let ok1: i32 = near_f32(bb, 1.0 as f32, 0.01 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let sp: usize = spectrum_data.find_named_spectrum(mem.literal("stdillum-D65"), cnt, is_d)
    lml_test_assert_true((sp != 0) as i32, mem.literal("math check"))
    let lin: f32 = ffi.lml_srgb_to_linear(0.5 as f32)
    let enc: f32 = ffi.lml_linear_to_srgb(lin)
    let ok2: i32 = near_f32(enc, 0.5 as f32, 1e-6 as f32)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.375 as f32)
    let xyz: rec.Vec3f = spectrum.swl_to_xyz(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, swl)
    let yy: f32 = xyz.y
    let y_pos: bool = yy > 0.5 as f32
    lml_test_assert_true((y_pos && (yy < 1.5 as f32)) as i32, mem.literal("math check"))
    lml_test_end()
}

// 9. RGBToSpectrumTable Full Spectral Integration Roundtrip (R, G, B, Gray)
fn check_rgb2spec_color(cs: usize, r: f32, g: f32, b: f32) -> i32 {
    let f5: usize = cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ
    let illum: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let tbl: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let rgb_in: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
    let poly: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, rgb_in)
    var i: i64 = 0
    var sx: f32 = 0.0 as f32
    var sy: f32 = 0.0 as f32
    var sz: f32 = 0.0 as f32
    var sx_n: f32 = 0.0
    var sy_n: f32 = 0.0
    var sz_n: f32 = 0.0
    loop {
        let l0: f32 = (i + 360) as f32
        let l1: f32 = l0 + 1.0 as f32
        let l2: f32 = l0 + 2.0 as f32
        let l3: f32 = l0 + 3.0 as f32
        let v0: rec.F32x4 = rec.F32x4 { x: l0, y: 0.0, z: 0.0, w: 0.0 }
        let v1: rec.F32x4 = vec.with_f32x4_1(v0, l1)
        let v2: rec.F32x4 = vec.with_f32x4_2(v1, l2)
        let lams: rec.F32x4 = vec.with_f32x4_3(v2, l3)
        let refl: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(poly, lams)
        let il: rec.F32x4 = codec.read_f32x4(illum + i as usize * 4)
        let cx: rec.F32x4 = codec.read_f32x4(data.spec_cie_x() + i as usize * 4)
        let cy: rec.F32x4 = codec.read_f32x4(data.spec_cie_y() + i as usize * 4)
        let cz: rec.F32x4 = codec.read_f32x4(data.spec_cie_z() + i as usize * 4)
        let ri: rec.F32x4 = vec.fmul_f32x4(refl, il)
        let px: rec.F32x4 = vec.fmul_f32x4(ri, cx)
        let py: rec.F32x4 = vec.fmul_f32x4(ri, cy)
        let pz: rec.F32x4 = vec.fmul_f32x4(ri, cz)
        let px01: f32 = px.x + px.y
        sx_n = sx + (px01 + (px.z + px.w))
        let py01: f32 = py.x + py.y
        sy_n = sy + (py01 + (py.z + py.w))
        let pz01: f32 = pz.x + pz.y
        sz_n = sz + (pz01 + (pz.z + pz.w))
        let i4: i64 = i + 4
        if !(i4 < 468) {
            break
        }
        i = i4
        sx = sx_n
        sy = sy_n
        sz = sz_n
    }
    let X: f32 = sx_n / 106.856895 as f32
    let Y: f32 = sy_n / 106.856895 as f32
    let xyz: rec.Vec3f = linalg_shims.vec3_make(X, Y, sz_n / 106.856895 as f32)
    let rgb_out: rec.Vec3f = linalg_shims.mat3_mul_vec3(f5, xyz)
    let okr: i32 = near_f32(rgb_out.x, r, 0.01 as f32)
    let okg: i32 = near_f32(rgb_out.y, g, 0.01 as f32)
    let okb: i32 = near_f32(rgb_out.z, b, 0.01 as f32)
    return (okr & okg) & okb
}

fn check_fog_spec(cs: usize, rgb: rec.Vec3f, ref: rec.F32x4) {
    let baked: rec.F32x4 = spectrum.rgb_unbounded_bake_in_space(cs, rgb)
    let a: rec.F32x4 = spectrum.rgb_poly4_eval(baked, rec.F32x4 { x: 365.0 as f32, y: 410.0 as f32, z: 608.0 as f32, w: 710.0 as f32 })
    let b: rec.F32x4 = materials.unbounded_in_space(cs, rgb, rec.F32x4 { x: 365.0 as f32, y: 410.0 as f32, z: 608.0 as f32, w: 710.0 as f32 })
    let aok: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(a, ref)
    let bok: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(b, ref)
    let a4: u8 = vec.pack_flagx4(aok)
    let b4: u8 = vec.pack_flagx4(bok)
    let af: bool = a4 == 15
    let bf: bool = b4 == 15
    lml_test_assert_true(af as i32, mem.literal("math check"))
    lml_test_assert_true(bf as i32, mem.literal("math check"))
}

fn t_fog_spec() {
    lml_test_begin(mem.literal("math/fog_spectra"))
    rgb2spec_init.colorspace_init_builtins()
    let cs: usize = spectrum.colorspace_srgb()
    check_fog_spec(cs, rec.Vec3f { x: 0.15 as f32, y: 0.1 as f32, z: 0.05 as f32 }, rec.F32x4 { x: 0.027872149 as f32, y: 0.039833605 as f32, z: 0.1331357 as f32, w: 0.16588707 as f32 })
    check_fog_spec(cs, rec.Vec3f { x: 0.1 as f32, y: 0.15 as f32, z: 0.2 as f32 }, rec.F32x4 { x: 0.22940831 as f32, y: 0.21272604 as f32, z: 0.11703115 as f32, w: 0.073500745 as f32 })
    lml_test_end()
}

fn check_rgb_coeffs(table: usize, rgb: rec.Vec3f, a: f32, b: f32, c: f32) {
    let p: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(table, rgb)
    let aok: bool = p.a == a
    let bok: bool = p.b == b
    let cok: bool = p.c == c
    lml_test_assert_true(((aok && bok) && cok) as i32, mem.literal("math check"))
}

fn t_rgb_coeffs() {
    lml_test_begin(mem.literal("math/rgb_table_interpolation"))
    rgb2spec_init.colorspace_init_builtins()
    let srgb: usize = spectrum.colorspace_srgb()
    let table: usize = mem.load_usize(srgb + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    check_rgb_coeffs(table, rec.Vec3f { x: 0.6 as f32, y: 0.65 as f32, z: 0.7 as f32 }, 4.0674195e-7 as f32, -0.001596301 as f32, 1.0617733 as f32)
    check_rgb_coeffs(table, rec.Vec3f { x: 0.8 as f32, y: 0.2 as f32, z: 0.1 as f32 }, 6.9999165e-5 as f32, -0.064915836 as f32, 13.8580065 as f32)
    check_rgb_coeffs(table, rec.Vec3f { x: 0.2 as f32, y: 0.65 as f32, z: 0.65 as f32 }, -6.198007e-5 as f32, 0.06150522 as f32, -14.821169 as f32)
    check_rgb_coeffs(table, rec.Vec3f { x: 0.93 as f32, y: 0.51 as f32, z: 0.47 as f32 }, 6.5487126e-5 as f32, -0.06423288 as f32, 15.600639 as f32)
    lml_test_end()
}

fn t_rgb2spec() {
    lml_test_begin(mem.literal("math/rgb2spec_roundtrip"))
    rgb2spec_init.colorspace_init_builtins()
    let srgb: usize = spectrum.colorspace_srgb()
    let p3: usize = spectrum.colorspace_get_named(mem.literal("dci-p3"))
    lml_test_assert_true((p3 != 0) as i32, mem.literal("math check"))
    let ok_r: i32 = check_rgb2spec_color(srgb, 0.8 as f32, 0.2 as f32, 0.1 as f32)
    let ok_g: i32 = check_rgb2spec_color(srgb, 0.125 as f32, 0.75 as f32, 0.25 as f32)
    let ok_b: i32 = check_rgb2spec_color(srgb, 0.125 as f32, 0.25 as f32, 0.875 as f32)
    let ok_w: i32 = check_rgb2spec_color(srgb, 0.5 as f32, 0.5 as f32, 0.5 as f32)
    lml_test_assert_true(ok_r, mem.literal("math check"))
    lml_test_assert_true(ok_g, mem.literal("math check"))
    lml_test_assert_true(ok_b, mem.literal("math check"))
    lml_test_assert_true(ok_w, mem.literal("math check"))
    lml_test_end()
}

// 10. Scattering: Fresnel (Dielectric & Complex), Trowbridge-Reitz, HG
fn t_scattering() {
    let etap: usize = mem.stack(4, 4)
    let wt: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let wi_hg: usize = mem.stack(layout.VEC3F_SIZE, 4)
    lml_test_begin(mem.literal("math/scattering_tr_hg_ok"))
    let fr0: f32 = scattering.fresnel_dielectric(1.0 as f32, 1.5 as f32)
    let ok1: i32 = near_f32(fr0, 0.04 as f32, 1e-6 as f32)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let glass_r0: f32 = scattering.fresnel_dielectric(0.546302 as f32, 1.33 as f32)
    lml_test_assert_true(((1.0 as f32 - glass_r0) == 0.95194036 as f32) as i32, mem.literal("math check"))
    let glass_r1: f32 = scattering.fresnel_dielectric(-0.71571434 as f32, 1.33 as f32)
    lml_test_assert_true(((1.0 as f32 - glass_r1) == 0.8862789 as f32) as i32, mem.literal("math check"))
    let glass_r2: f32 = scattering.fresnel_dielectric(0.40126088 as f32, 1.33 as f32)
    lml_test_assert_true(((1.0 as f32 - glass_r2) == 0.90343773 as f32) as i32, mem.literal("math check"))
    let glass_r3: f32 = scattering.fresnel_dielectric(-0.6938081 as f32, 1.33 as f32)
    lml_test_assert_true(((1.0 as f32 - glass_r3) == 0.82024884 as f32) as i32, mem.literal("math check"))
    let frc: f32 = scattering.fresnel_complex(1.0 as f32, 0.2 as f32, 3.0 as f32)
    let c_hi: bool = frc > 0.8 as f32
    lml_test_assert_true((c_hi && (frc <= 1.0 as f32)) as i32, mem.literal("math check"))
    let metal: rec.F32x4 = scattering.fresnel_complex4(0.92144775 as f32, rec.F32x4 { x: 1.0 as f32, y: 0.125 as f32, z: 0.25 as f32, w: 1.5 as f32 }, rec.F32x4 { x: 0.00024414062 as f32, y: 4.0 as f32, z: 6.1035156e-5 as f32, w: 0.0 as f32 })
    let weak: f32 = metal.z
    let frs: f32 = scattering.fresnel_complex(0.92144775 as f32, 0.25 as f32, 6.1035156e-5 as f32)
    let weak_ok: i32 = near_f32(weak, 0.9996524 as f32, 2e-6 as f32)
    let same: i32 = near_f32(frs, 0.9996524 as f32, 2e-6 as f32)
    let matched_ok: i32 = near_f32(metal.x, 1.5372041e-8 as f32, 2.842171e-14 as f32)
    lml_test_assert_true(weak_ok, mem.literal("math check"))
    lml_test_assert_true(same, mem.literal("math check"))
    lml_test_assert_true(matched_ok, mem.literal("math check"))
    let s0: f32 = scattering.fresnel_complex(0.92144775 as f32, 1.0 as f32, 0.00024414062 as f32)
    let s1: f32 = scattering.fresnel_complex(0.92144775 as f32, 0.125 as f32, 4.0 as f32)
    let s3: f32 = scattering.fresnel_complex(0.92144775 as f32, 1.5 as f32, 0.0 as f32)
    let fc_eq0: bool = metal.x == s0
    let fc_eq1: bool = metal.y == s1
    let fc_eq2: bool = weak == frs
    let fc_eq3: bool = metal.w == s3
    let fc_a: bool = fc_eq0 && fc_eq1
    lml_test_assert_true((fc_a && (fc_eq2 && fc_eq3)) as i32, mem.literal("math check"))
    let ev4: rec.F32x4 = spectrum.fast_exp4(rec.F32x4 { x: -100.0 as f32, y: -1.5 as f32, z: 0.0 as f32, w: 4.25 as f32 })
    let es0: f32 = spectrum.fast_exp(-100.0 as f32)
    let es1: f32 = spectrum.fast_exp(-1.5 as f32)
    let es2: f32 = spectrum.fast_exp(0.0 as f32)
    let es3: f32 = spectrum.fast_exp(4.25 as f32)
    lml_test_assert_true((ev4.x == es0 && mem.f32_bits(es0) == 0x0000001b) as i32, mem.literal("FastExp"))
    lml_test_assert_true((ev4.y == es1 && mem.f32_bits(es1) == 0x3e647c3c) as i32, mem.literal("FastExp"))
    lml_test_assert_true((ev4.z == es2 && mem.f32_bits(es2) == 0x3f800000) as i32, mem.literal("FastExp"))
    lml_test_assert_true((ev4.w == es3 && mem.f32_bits(es3) == 0x428c35f9) as i32, mem.literal("FastExp"))
    let bb4: rec.F32x4 = spectrum.blackbody_normalized4(rec.F32x4 { x: 400.0 as f32, y: 550.0 as f32, z: 650.0 as f32, w: 760.0 as f32 }, 2800.0 as f32)
    let bbs0: f32 = spectrum.blackbody_normalized(400.0 as f32, 2800.0 as f32)
    let bbs1: f32 = spectrum.blackbody_normalized(550.0 as f32, 2800.0 as f32)
    let bbs2: f32 = spectrum.blackbody_normalized(650.0 as f32, 2800.0 as f32)
    let bbs3: f32 = spectrum.blackbody_normalized(760.0 as f32, 2800.0 as f32)
    let bok0: i32 = near_f32(bb4.x, bbs0, 1e-6 as f32)
    let bok1: i32 = near_f32(bb4.y, bbs1, 1e-6 as f32)
    let bok2: i32 = near_f32(bb4.z, bbs2, 1e-6 as f32)
    let bok3: i32 = near_f32(bb4.w, bbs3, 1e-6 as f32)
    lml_test_assert_true(bok0, mem.literal("math check"))
    lml_test_assert_true(bok1, mem.literal("math check"))
    lml_test_assert_true(bok2, mem.literal("math check"))
    lml_test_assert_true(bok3, mem.literal("math check"))
    let wi: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let n: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let rok: i32 = scattering.refract(wi, n, 1.5 as f32, etap, wt)
    lml_test_assert_true(rok, mem.literal("math check"))
    let wtv: rec.Vec3f = codec.read_vec3f(wt)
    let ok2: i32 = near_f32(wtv.z, -1.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let rwi: rec.Vec3f = linalg_shims.vec3_make(-0.4584634 as f32, 0.8257392 as f32, -0.328582 as f32)
    let rn: rec.Vec3f = linalg_shims.vec3_make(0.5806962 as f32, 0.5744718 as f32, 0.5768658 as f32)
    let rok2: i32 = scattering.refract(rwi, rn, 1.5 as f32, etap, wt)
    lml_test_assert_true(rok2, mem.literal("math check"))
    let wtv2: rec.Vec3f = codec.read_vec3f(wt)
    let etap2: f32 = mem.load_f32(etap)
    let e2_eq: bool = etap2 == 1.5 as f32
    let wt2x_b: i32 = mem.f32_bits(wtv2.x) as i32
    let wt2y_b: i32 = mem.f32_bits(wtv2.y) as i32
    let wt2z_b: i32 = mem.f32_bits(wtv2.z) as i32
    let x2_eq: bool = wt2x_b == -1107961052
    let y2_eq: bool = wt2y_b == -1082606586
    let z2_eq: bool = wt2z_b == -1102006297
    lml_test_assert_true(e2_eq as i32, mem.literal("math check"))
    lml_test_assert_true(x2_eq as i32, mem.literal("math check"))
    lml_test_assert_true(y2_eq as i32, mem.literal("math check"))
    lml_test_assert_true(z2_eq as i32, mem.literal("math check"))
    let wide: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(rec.TrowbridgeReitz { alpha_x: 2.0 as f32, alpha_y: 0.0 }, 0.5 as f32)
    let wide_wo: rec.Vec3f = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 as f32 }
    let wide_wm: rec.Vec3f = scattering.tr_sample_wm(wide, wide_wo, rec.Vec2f { x: 0.25 as f32, y: 0.0 as f32 })
    let wide_d: f32 = scattering.tr_d(wide, wide_wm)
    let wide_pdf: f32 = scattering.tr_d_wm(wide, wide_wo, wide_wm)
    let wide_x_ok: i32 = near_f32(wide_wm.x, 0.755929 as f32, 1e-6 as f32)
    lml_test_assert_true(wide_x_ok, mem.literal("math check"))
    let wide_z_ok: i32 = near_f32(wide_wm.z, 0.65465367 as f32, 1e-6 as f32)
    lml_test_assert_true(wide_z_ok, mem.literal("math check"))
    let wide_d_ok: i32 = near_f32(wide_d, 0.9748241 as f32, 1e-6 as f32)
    lml_test_assert_true(wide_d_ok, mem.literal("math check"))
    let wide_pdf_ok: i32 = near_f32(wide_pdf, 0.63817215 as f32, 1e-6 as f32)
    lml_test_assert_true(wide_pdf_ok, mem.literal("math check"))
    let tr0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: 0.25 as f32, alpha_y: 0.0 }
    let tr: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(tr0, 0.5 as f32)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.0 as f32, 0.5 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let u: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.375 as f32, y: 0.0 }, 0.625 as f32)
    let wm: rec.Vec3f = scattering.tr_sample_wm(tr, wo, u)
    let wml: f32 = linalg_shims.vec3_len(wm)
    let ok3: i32 = near_f32(wml, 1.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok3, mem.literal("math check"))
    lml_test_assert_true((wm.z > 0.0 as f32) as i32, mem.literal("math check"))
    let ok_0_0: i32 = near_f32(wm.x, 0.20484987 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_0_0, mem.literal("math check"))
    let ok_0_1: i32 = near_f32(wm.y, -0.29812607 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_0_1, mem.literal("math check"))
    let ok_0_2: i32 = near_f32(wm.z, 0.932286 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_0_2, mem.literal("math check"))
    let narrow: f32 = scattering.tr_d(rec.TrowbridgeReitz { alpha_x: 0.0001 as f32, alpha_y: 0.45 as f32 }, rec.Vec3f { x: 0.0002 as f32, y: 0.0 as f32, z: 1.0 as f32 })
    let pole: i32 = near_f32(narrow, 7073.553 as f32, 0.001 as f32)
    lml_test_assert_true(pole, mem.literal("math check"))
    let view1: rec.Vec3f = linalg_shims.vec3_normalize(rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 })
    let ggx1: rec.Vec3f = scattering.tr_sample_wm(tr, view1, u)
    let ok_1_0: i32 = near_f32(ggx1.x, -0.1309307 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_1_0, mem.literal("math check"))
    let ok_1_1: i32 = near_f32(ggx1.y, -0.2618615 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_1_1, mem.literal("math check"))
    let ok_1_2: i32 = near_f32(ggx1.z, 0.9561829 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_1_2, mem.literal("math check"))
    let view2: rec.Vec3f = linalg_shims.vec3_normalize(rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: -0.25 as f32 })
    let ggx2: rec.Vec3f = scattering.tr_sample_wm(tr, view2, u)
    let ok_2_0: i32 = near_f32(ggx2.x, -0.36670423 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_2_0, mem.literal("math check"))
    let ok_2_1: i32 = near_f32(ggx2.y, 0.40566972 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_2_1, mem.literal("math check"))
    let ok_2_2: i32 = near_f32(ggx2.z, 0.8372336 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_2_2, mem.literal("math check"))
    let view3: rec.Vec3f = linalg_shims.vec3_normalize(rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 })
    let ggx3: rec.Vec3f = scattering.tr_sample_wm(tr, view3, u)
    let ok_3_0: i32 = near_f32(ggx3.x, 0.56360865 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_3_0, mem.literal("math check"))
    let ok_3_1: i32 = near_f32(ggx3.y, -0.56075364 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_3_1, mem.literal("math check"))
    let ok_3_2: i32 = near_f32(ggx3.z, 0.6065482 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_3_2, mem.literal("math check"))
    let hgp: f32 = scattering.hg_p(0.5 as f32, 0.0 as f32)
    let ok4: i32 = near_f32(hgp, 0.07957747 as f32, 1e-6 as f32)
    lml_test_assert_true(ok4, mem.literal("math check"))
    scattering.hg_sample(wo, 0.5 as f32, u, wi_hg)
    let hgl: rec.Vec3f = codec.read_vec3f(wi_hg)
    let hglen: f32 = linalg_shims.vec3_len(hgl)
    let ok5: i32 = near_f32(hglen, 1.0 as f32, 1e-6 as f32)
    lml_test_assert_true(ok5, mem.literal("math check"))
    lml_test_end()
}

// 11. Domain 2 Regression Tests: NaN Clamp, Quadratic, Interval, PC1D, Matrix, Bounds3, Noise
fn t_edge_nan_mat_bounds() {
    let t0: usize = mem.stack(4, 4)
    let t1: usize = mem.stack(4, 4)
    let arr: usize = mem.stack(8, 4)
    let pc: usize = mem.stack(layout.PIECEWISE_CONSTANT1D_SIZE, 8)
    let m3: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let m3i: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let m4: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    let m4i: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 16)
    let box: usize = mem.stack(layout.BOUNDS3F_SIZE, 4)
    lml_test_begin(mem.literal("math/edge_nan_clamp_mat_quad"))
    let cl_nan1: f32 = float_bits.clampf(mem.f32_from_bits(0x7fc00000), 0.0 as f32, 1.0 as f32)
    let ok_cl1: i32 = near_f32(cl_nan1, 0.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok_cl1, mem.literal("math check"))
    let cl_nan2: f32 = float_bits.clampf(mem.f32_from_bits(0x7fc00000), -2.0 as f32, 5.0 as f32)
    let ok_cl2: i32 = near_f32(cl_nan2, -2.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok_cl2, mem.literal("math check"))
    let qn1: i32 = float_bits.quadratic(mem.f32_from_bits(0x7fc00000), 1.0 as f32, 1.0 as f32, t0, t1)
    let qn2: i32 = float_bits.quadratic(1.0 as f32, mem.f32_from_bits(0x7fc00000), 1.0 as f32, t0, t1)
    let qn_ok0: bool = qn1 == 0
    lml_test_assert_true((qn_ok0 && (qn2 == 0)) as i32, mem.literal("math check"))
    mem.store_f32(arr, 1.0 as f32)
    let fi0: i32 = float_bits.find_interval_f32(arr, 0, 0.5 as f32)
    let fi1: i32 = float_bits.find_interval_f32(arr, 1, 0.5 as f32)
    let fi2: i32 = float_bits.find_interval_f32(0, 4, 0.5 as f32)
    let fio0: bool = fi0 == 0
    let fio1: bool = fi1 == 0
    let fio2: bool = fi2 == 0
    lml_test_assert_true(((fio0 && fio1) && fio2) as i32, mem.literal("math check"))
    let pc0: i32 = sampling.pc1d_init(pc, arr, 0, 0.0 as f32, 1.0 as f32)
    let pcn: i32 = sampling.pc1d_init(pc, arr, -3, 0.0 as f32, 1.0 as f32)
    let pco0: bool = pc0 == 0
    lml_test_assert_true((pco0 && (pcn == 0)) as i32, mem.literal("math check"))
    mem.fill(m3, 0, 36 as usize)
    let m3s: i32 = linalg_shims.mat3_invert(m3, m3i)
    mem.store_f32(m3, mem.f32_from_bits(0x7fc00000))
    mem.store_f32(m3 + 16, 1.0 as f32)
    mem.store_f32(m3 + 32, 1.0 as f32)
    let m3n: i32 = linalg_shims.mat3_invert(m3, m3i)
    mem.fill(m4, 0, 64 as usize)
    let m4s: i32 = linalg_shims.mat4_invert(m4, m4i)
    let m4_r0: usize = m4 + layout.SQUARE_MATRIX4_ROWS
    let m4_r1: usize = m4 + layout.SQUARE_MATRIX4_ROWS + 16
    let m4_r2: usize = m4 + layout.SQUARE_MATRIX4_ROWS + 32
    let m4_r3: usize = m4 + layout.SQUARE_MATRIX4_ROWS + 48
    codec.write_f32x4(m4_r0, rec.F32x4 { x: mem.f32_from_bits(0x7fc00000), y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r1, rec.F32x4 { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r3, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 })
    let m4n: i32 = linalg_shims.mat4_invert(m4, m4i)
    codec.write_f32x4(m4_r0, rec.F32x4 { x: 0.03 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r1, rec.F32x4 { x: 0.0 as f32, y: 0.03 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r2, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.03 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r3, rec.F32x4 { x: 1234.0 as f32, y: -123.0 as f32, z: 81.0 as f32, w: 1.0 as f32 })
    codec.write_square_matrix4(m4i, rec.zero_square_matrix4())
    let affine_ok: i32 = linalg_shims.mat4_invert(m4, m4i)
    lml_test_assert_true(affine_ok, mem.literal("math check"))
    let tx: f32 = mem.load_f32(m4i + 48)
    let error_x: f32 = ffi.fabs_f32((tx * 0.03 as f32) + 1234.0 as f32)
    lml_test_assert_true((error_x < 0.00024414062 as f32) as i32, mem.literal("math check"))
    codec.write_f32x4(m4_r0, rec.F32x4 { x: 0.75 as f32, y: 0.0 as f32, z: 0.5 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r1, rec.F32x4 { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r2, rec.F32x4 { x: -0.5 as f32, y: 0.0 as f32, z: 0.75 as f32, w: 0.0 as f32 })
    codec.write_f32x4(m4_r3, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 1.0 as f32 })
    let near_valid: i32 = linalg_shims.mat4_invert(m4, m4i)
    lml_test_assert_true(near_valid, mem.literal("math check"))
    let near_basis: f32 = mem.load_f32(m4i)
    codec.write_f32x4(m4_r1, rec.F32x4 { x: 0.0 as f32, y: 1.0 as f32, z: 0.0 as f32, w: 1.0 as f32 })
    codec.write_f32x4(m4_r2, rec.F32x4 { x: -0.5 as f32, y: 0.0 as f32, z: 0.75 as f32, w: 128.0 as f32 })
    let far_valid: i32 = linalg_shims.mat4_invert(m4, m4i)
    lml_test_assert_true(far_valid, mem.literal("math check"))
    let far_basis: f32 = mem.load_f32(m4i)
    lml_test_assert_true((near_basis == far_basis) as i32, mem.literal("math check"))
    let mo0: bool = m3s == 0
    let mo1: bool = m3n == 0
    let mo2: bool = m4s == 0
    let mo3: bool = m4n == 0
    let mo01: bool = mo0 && mo1
    lml_test_assert_true((mo01 && (mo2 && mo3)) as i32, mem.literal("math check"))
    let b_lo: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, -1.0 as f32)
    let b_hi: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let bx0: rec.Bounds3f = rec.Bounds3f { lo: b_lo, hi: rec.zero_vec3f() }
    let bx1: rec.Bounds3f = vec.with_bounds3f_1(bx0, b_hi)
    codec.write_bounds3f(box, bx1)
    let ro_ok: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -5.0 as f32)
    let ro_nan: rec.Vec3f = linalg_shims.vec3_make(mem.f32_from_bits(0x7fc00000), 0.0 as f32, -5.0 as f32)
    let id_ok: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let id_nan: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, mem.f32_from_bits(0x7fc00000), 1.0 as f32)
    let bn_h1: i32 = linalg_shims.bounds3_intersects_ray(box, ro_nan, id_ok, 100.0 as f32, 0)
    let bn_h2: i32 = linalg_shims.bounds3_intersects_ray(box, ro_ok, id_nan, 100.0 as f32, 0)
    let bn_h3: i32 = linalg_shims.bounds3_intersects_ray(box, ro_ok, id_ok, mem.f32_from_bits(0x7fc00000), 0)
    let bh1: bool = bn_h1 == 0
    let bh2: bool = bn_h2 == 0
    let bh3: bool = bn_h3 == 0
    lml_test_assert_true(((bh1 && bh2) && bh3) as i32, mem.literal("math check"))
    let nn1: f32 = linalg_shims.perlin_noise3(mem.f32_from_bits(0x7fc00000), 0.0 as f32, 0.0 as f32)
    let nn2: f32 = linalg_shims.perlin_noise3(mem.f32_from_bits(0x7f800000), 0.0 as f32, 0.0 as f32)
    let nn3: f32 = linalg_shims.perlin_noise3(7.378698e19 as f32, 0.0 as f32, 0.0 as f32)
    let n_ok1: i32 = near_f32(nn1, 0.0 as f32, 0.0 as f32)
    let n_ok2: i32 = near_f32(nn2, 0.0 as f32, 0.0 as f32)
    let n_ok3: i32 = near_f32(nn3, 0.0 as f32, 0.0 as f32)
    lml_test_assert_true(n_ok1, mem.literal("math check"))
    lml_test_assert_true(n_ok2, mem.literal("math check"))
    lml_test_assert_true(n_ok3, mem.literal("math check"))
    lml_test_end()
}

fn check_hg(g: f32, u: f32, v: f32, x: f32, y: f32, z: f32, pdf: f32) {
    let out: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let s0: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let s: rec.Vec2f = vec.with_vec2f_1(s0, v)
    let p: f32 = scattering.hg_sample(rec.Vec3f { x: 0.36 as f32, y: 0.48 as f32, z: 0.8 as f32 }, g, s, out)
    let wi: rec.Vec3f = codec.read_vec3f(out)
    let cx: bool = wi.x == x
    let cy: bool = wi.y == y
    let cz: bool = wi.z == z
    let cp: bool = p == pdf
    lml_test_assert_true(((cx && cy) && cz) as i32, mem.literal("math check"))
    lml_test_assert_true(cp as i32, mem.literal("math check"))
}

fn t_hg_samples() {
    lml_test_begin(mem.literal("math/phase_samples"))
    check_hg(0.0 as f32, 0.9345 as f32, 0.32 as f32, -0.55133283 as f32, -0.0064833164 as f32, -0.83426016 as f32, 0.07957747 as f32)
    check_hg(0.0 as f32, 0.125 as f32, 0.5625 as f32, -0.27279076 as f32, 0.19794276 as f32, 0.94149023 as f32, 0.07957747 as f32)
    check_hg(0.001 as f32, 0.0 as f32, 0.1 as f32, -0.36 as f32, -0.48 as f32, -0.8 as f32, 0.0798166 as f32)
    check_hg(0.65 as f32, 0.9345 as f32, 0.32 as f32, -0.3715201 as f32, 0.92629504 as f32, -0.062852085 as f32, 0.019660886 as f32)
    check_hg(-0.7 as f32, 0.125 as f32, 0.5625 as f32, -0.70975435 as f32, -0.12218227 as f32, 0.6937724 as f32, 0.032789193 as f32)
    check_hg(0.99 as f32, 1.0 as f32, 0.1 as f32, 0.36179283 as f32, 0.48112202 as f32, 0.79851586 as f32, 0.00020094827 as f32)
    check_hg(-0.99 as f32, 0.0 as f32, 0.1 as f32, -0.3582048 as f32, -0.47887474 as f32, -0.8014788 as f32, 0.00020094827 as f32)
    lml_test_end()
}

fn t_edge_ld_hg_spec() {
    let wi_hg: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let pw1: usize = mem.stack(8, 4)
    let pw_dup: usize = mem.stack(16, 4)
    lml_test_begin(mem.literal("math/edge_ld_hg_spec_heurist"))
    let ri_w: f32 = sampling.radical_inverse_indexed(1000, 1)
    let ok_riw: i32 = near_f32(ri_w, 0.5 as f32, 0.0 as f32)
    lml_test_assert_true(ok_riw, mem.literal("math check"))
    let ri_neg: f32 = sampling.radical_inverse_indexed(-1, 7)
    let ri_big: f32 = sampling.radical_inverse_indexed(999, -1)
    let rnb0: bool = ri_neg >= 0.0 as f32
    let rnb1: bool = ri_neg < 1.0 as f32
    let rbb0: bool = ri_big >= 0.0 as f32
    let rbb1: bool = ri_big < 1.0 as f32
    let rn_ok: bool = rnb0 && rnb1
    lml_test_assert_true((rn_ok && (rbb0 && rbb1)) as i32, mem.literal("math check"))
    let sb_w: f32 = sampling.sobol_sample(1, 1024, 0, 0)
    let sb_m0: f32 = sampling.sobol_sample(4503599627370496, 0, 0, 0)
    let sb_m1: f32 = sampling.sobol_sample(4503599627370497, 0, 0, 0)
    let ok_sbw: i32 = near_f32(sb_w, 0.5 as f32, 0.0 as f32)
    let ok_sbm0: i32 = near_f32(sb_m0, 0.0 as f32, 0.0 as f32)
    let ok_sbm1: i32 = near_f32(sb_m1, 0.5 as f32, 0.0 as f32)
    lml_test_assert_true(ok_sbw, mem.literal("math check"))
    lml_test_assert_true(ok_sbm0, mem.literal("math check"))
    lml_test_assert_true(ok_sbm1, mem.literal("math check"))
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, -0.5 as f32, 0.75 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let u: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.75 as f32, y: 0.0 }, 0.25 as f32)
    let pdf_p: f32 = scattering.hg_sample(wo, 0.8 as f32, u, wi_hg)
    let wi_p: rec.Vec3f = codec.read_vec3f(wi_hg)
    let ct_p: f32 = linalg_shims.vec3_dot(wo, wi_p)
    let ref_p: f32 = scattering.hg_p(ct_p, 0.8 as f32)
    let ok_hgp: i32 = near_f32(pdf_p, ref_p, 7.6293945e-6 as f32)
    lml_test_assert_true(ok_hgp, mem.literal("math check"))
    let pdf_n: f32 = scattering.hg_sample(wo, -0.8 as f32, u, wi_hg)
    let wi_n: rec.Vec3f = codec.read_vec3f(wi_hg)
    let ct_n: f32 = linalg_shims.vec3_dot(wo, wi_n)
    let ref_n: f32 = scattering.hg_p(ct_n, -0.8 as f32)
    let ok_hgn: i32 = near_f32(pdf_n, ref_n, 7.6293945e-6 as f32)
    lml_test_assert_true(ok_hgn, mem.literal("math check"))
    let pdf_p1: f32 = scattering.hg_sample(wo, 1.0 as f32, u, wi_hg)
    let pdf_m1: f32 = scattering.hg_sample(wo, -1.0 as f32, u, wi_hg)
    let hp1_ok0: bool = pdf_p1 > 0.0 as f32
    let hp1_ok1: bool = pdf_p1 < mem.f32_from_bits(0x7f800000)
    let hm1_ok0: bool = pdf_m1 > 0.0 as f32
    let hm1_ok1: bool = pdf_m1 < mem.f32_from_bits(0x7f800000)
    let h1a: bool = hp1_ok0 && hp1_ok1
    lml_test_assert_true((h1a && (hm1_ok0 && hm1_ok1)) as i32, mem.literal("math check"))
    mem.store_f32(pw1, 550.0 as f32)
    mem.store_f32(pw1 + 4, 2.5 as f32)
    let pl_hit: f32 = spectrum.piecewise_linear_eval(pw1, 2, 550.0 as f32)
    let pl_miss: f32 = spectrum.piecewise_linear_eval(pw1, 2, 500.0 as f32)
    let pl_zero: f32 = spectrum.piecewise_linear_eval(pw1, 0, 550.0 as f32)
    let pl_nan: f32 = spectrum.piecewise_linear_eval(pw1, 2, mem.f32_from_bits(0x7fc00000))
    let ok_plh: i32 = near_f32(pl_hit, 2.5 as f32, 0.0 as f32)
    let ok_plm: i32 = near_f32(pl_miss, 0.0 as f32, 0.0 as f32)
    let ok_plz: i32 = near_f32(pl_zero, 0.0 as f32, 0.0 as f32)
    let ok_pln: i32 = near_f32(pl_nan, 0.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok_plh, mem.literal("math check"))
    lml_test_assert_true(ok_plm, mem.literal("math check"))
    lml_test_assert_true(ok_plz, mem.literal("math check"))
    lml_test_assert_true(ok_pln, mem.literal("math check"))
    mem.store_f32(pw_dup, 500.0 as f32)
    mem.store_f32(pw_dup + 4, 2.0 as f32)
    mem.store_f32(pw_dup + 8, 500.0 as f32)
    mem.store_f32(pw_dup + 12, 4.0 as f32)
    let pl_dup: f32 = spectrum.piecewise_linear_eval(pw_dup, 4, 500.0 as f32)
    let ok_pld: i32 = near_f32(pl_dup, 2.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok_pld, mem.literal("math check"))
    let srgb: usize = spectrum.colorspace_srgb()
    let tbl: usize = mem.load_usize(srgb + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let c_neg: rec.Vec3f = linalg_shims.vec3_make(-0.5 as f32, -1.0 as f32, 0.25 as f32)
    let c_hi: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, 1.5 as f32, 0.5 as f32)
    let c_z: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let c_o: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let p_neg: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_neg)
    let p_hi: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_hi)
    let p_z: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_z)
    let p_o: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_o)
    let lams: rec.F32x4 = vec.with_f32x4_3(rec.F32x4 { x: 450.0 as f32, y: 520.0 as f32, z: 600.0 as f32, w: 680.0 as f32 }, 680.0 as f32)
    let s_neg: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(p_neg, lams)
    let s_hi: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(p_hi, lams)
    let s_z: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(p_z, lams)
    let s_o: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(p_o, lams)
    let sn0: f32 = s_neg.x
    let sh0: f32 = s_hi.x
    let ok_sn: bool = sn0 >= 0.0 as f32
    let ok_sn2: bool = sn0 <= 1.0 as f32
    let ok_sh: bool = sh0 >= 0.0 as f32
    let ok_sh2: bool = sh0 <= 1.0 as f32
    let ok_sz: i32 = near_f32(s_z.x, 0.0 as f32, 1e-6 as f32)
    let ok_so: i32 = near_f32(s_o.x, 1.0 as f32, 1e-6 as f32)
    let rg_a: bool = ok_sn && ok_sn2
    lml_test_assert_true((rg_a && (ok_sh && ok_sh2)) as i32, mem.literal("math check"))
    lml_test_assert_true(ok_sz, mem.literal("math check"))
    lml_test_assert_true(ok_so, mem.literal("math check"))
    let bh0: f32 = sampling.balance_heuristic(1, 0.0 as f32, 1, 0.0 as f32)
    let bh_inf: f32 = sampling.balance_heuristic(1, mem.f32_from_bits(0x7f800000), 1, 1.0 as f32)
    let ph0: f32 = sampling.power_heuristic(1, 0.0 as f32, 1, 0.0 as f32)
    let ph_num: f32 = sampling.power_heuristic(1, 1.8446744e19 as f32, 1, 1.0 as f32)
    let ph_den: f32 = sampling.power_heuristic(1, 1.0 as f32, 1, 1.8446744e19 as f32)
    let ph_big: f32 = sampling.power_heuristic(1, 7.378698e19 as f32, 1, 7.378698e19 as f32)
    let ph_inf: f32 = sampling.power_heuristic(1, mem.f32_from_bits(0x7f800000), 1, 1.0 as f32)
    let uc1: f32 = sampling.uniform_cone_pdf(1.0 as f32)
    let bb0: f32 = spectrum.blackbody(0.0 as f32, 5000.0 as f32)
    let ok_bh0: i32 = near_f32(bh0, 0.0 as f32, 0.0 as f32)
    let ok_bhi: i32 = near_f32(bh_inf, 1.0 as f32, 0.0 as f32)
    let ok_ph0: i32 = near_f32(ph0, 0.0 as f32, 0.0 as f32)
    let num_ok: i32 = near_f32(ph_num, 1.0 as f32, 0.0 as f32)
    let den_ok: i32 = near_f32(ph_den, 0.0 as f32, 0.0 as f32)
    lml_test_assert_true(num_ok, mem.literal("math check"))
    lml_test_assert_true(den_ok, mem.literal("math check"))
    let ok_phb: i32 = near_f32(ph_big, 1.0 as f32, 0.0 as f32)
    let ok_phi: i32 = near_f32(ph_inf, 1.0 as f32, 0.0 as f32)
    let ok_uc1: i32 = near_f32(uc1, 0.0 as f32, 0.0 as f32)
    let ok_bb0: i32 = near_f32(bb0, 0.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok_bh0, mem.literal("math check"))
    lml_test_assert_true(ok_bhi, mem.literal("math check"))
    lml_test_assert_true(ok_ph0, mem.literal("math check"))
    lml_test_assert_true(ok_phb, mem.literal("math check"))
    lml_test_assert_true(ok_phi, mem.literal("math check"))
    lml_test_assert_true(ok_uc1, mem.literal("math check"))
    lml_test_assert_true(ok_bb0, mem.literal("math check"))
    lml_test_end()
}

// 13. Linear & Bilinear zero-weight and degenerate-edge sampling / inversion
fn t_linear_bilinear_zero_weights() {
    let zeros: usize = mem.stack(16, 4)
    let edge: usize = mem.stack(16, 4)
    let nonz: usize = mem.stack(16, 4)
    lml_test_begin(mem.literal("math/linear_bilinear_zero_wt"))
    let lp0: f32 = sampling.linear_pdf(0.25 as f32, 0.0 as f32, 0.0 as f32)
    let sl0: f32 = sampling.sample_linear(0.25 as f32, 0.0 as f32, 0.0 as f32)
    let il0: f32 = sampling.invert_linear_sample(0.25 as f32, 0.0 as f32, 0.0 as f32)
    let sl_z: f32 = sampling.sample_linear(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let sl_1: f32 = sampling.sample_linear(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let ok_lp0: i32 = near_f32(lp0, 1.0 as f32, 0.0 as f32)
    let ok_sl0: i32 = near_f32(sl0, 0.25 as f32, 1e-6 as f32)
    let ok_il0: i32 = near_f32(il0, 0.25 as f32, 1e-6 as f32)
    let ok_slz: i32 = near_f32(sl_z, 0.0 as f32, 0.0 as f32)
    let ok_sl1: i32 = near_f32(sl_1, 0.99999994 as f32, 0.0 as f32)
    lml_test_assert_true(ok_lp0, mem.literal("math check"))
    lml_test_assert_true(ok_sl0, mem.literal("math check"))
    lml_test_assert_true(ok_il0, mem.literal("math check"))
    lml_test_assert_true(ok_slz, mem.literal("math check"))
    lml_test_assert_true(ok_sl1, mem.literal("math check"))
    mem.store_f32(zeros, 0.0 as f32)
    mem.store_f32(zeros + 4, 0.0 as f32)
    mem.store_f32(zeros + 8, 0.0 as f32)
    mem.store_f32(zeros + 12, 0.0 as f32)
    let pz0: rec.Vec2f = sampling.sample_bilinear(rec.zero_vec2f(), zeros)
    let bpz0: f32 = sampling.bilinear_pdf(pz0, zeros)
    let upz0: rec.Vec2f = sampling.invert_bilinear_sample(pz0, zeros)
    let ok_z0a: i32 = near_f32(pz0.x, 0.0 as f32, 0.0 as f32)
    let ok_z0b: i32 = near_f32(pz0.y, 0.0 as f32, 0.0 as f32)
    let ok_z0c: i32 = near_f32(bpz0, 1.0 as f32, 0.0 as f32)
    let ok_z0d: i32 = near_f32(upz0.x, 0.0 as f32, 0.0 as f32)
    let ok_z0e: i32 = near_f32(upz0.y, 0.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok_z0a, mem.literal("math check"))
    lml_test_assert_true(ok_z0b, mem.literal("math check"))
    lml_test_assert_true(ok_z0c, mem.literal("math check"))
    lml_test_assert_true(ok_z0d, mem.literal("math check"))
    lml_test_assert_true(ok_z0e, mem.literal("math check"))
    let u37_0: rec.Vec2f = rec.Vec2f { x: 0.3 as f32, y: 0.0 }
    let u37: rec.Vec2f = vec.with_vec2f_1(u37_0, 0.7 as f32)
    let pz1: rec.Vec2f = sampling.sample_bilinear(u37, zeros)
    let bpz1: f32 = sampling.bilinear_pdf(pz1, zeros)
    let upz1: rec.Vec2f = sampling.invert_bilinear_sample(pz1, zeros)
    let ok_z1a: i32 = near_f32(pz1.x, 0.3 as f32, 1e-6 as f32)
    let ok_z1b: i32 = near_f32(pz1.y, 0.7 as f32, 1e-6 as f32)
    let ok_z1c: i32 = near_f32(bpz1, 1.0 as f32, 0.0 as f32)
    let ok_z1d: i32 = near_f32(upz1.x, 0.3 as f32, 1e-6 as f32)
    let ok_z1e: i32 = near_f32(upz1.y, 0.7 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_z1a, mem.literal("math check"))
    lml_test_assert_true(ok_z1b, mem.literal("math check"))
    lml_test_assert_true(ok_z1c, mem.literal("math check"))
    lml_test_assert_true(ok_z1d, mem.literal("math check"))
    lml_test_assert_true(ok_z1e, mem.literal("math check"))
    let u99_0: rec.Vec2f = rec.Vec2f { x: 0.99 as f32, y: 0.0 }
    let u99: rec.Vec2f = vec.with_vec2f_1(u99_0, 0.01 as f32)
    let pz2: rec.Vec2f = sampling.sample_bilinear(u99, zeros)
    let bpz2: f32 = sampling.bilinear_pdf(pz2, zeros)
    let upz2: rec.Vec2f = sampling.invert_bilinear_sample(pz2, zeros)
    let ok_z2a: i32 = near_f32(pz2.x, 0.99 as f32, 1e-6 as f32)
    let ok_z2b: i32 = near_f32(pz2.y, 0.01 as f32, 1e-6 as f32)
    let ok_z2c: i32 = near_f32(bpz2, 1.0 as f32, 0.0 as f32)
    let ok_z2d: i32 = near_f32(upz2.x, 0.99 as f32, 1e-6 as f32)
    let ok_z2e: i32 = near_f32(upz2.y, 0.01 as f32, 1e-6 as f32)
    lml_test_assert_true(ok_z2a, mem.literal("math check"))
    lml_test_assert_true(ok_z2b, mem.literal("math check"))
    lml_test_assert_true(ok_z2c, mem.literal("math check"))
    lml_test_assert_true(ok_z2d, mem.literal("math check"))
    lml_test_assert_true(ok_z2e, mem.literal("math check"))
    let e1: usize = edge + 4
    let e2: usize = edge + 8
    mem.store_f32(edge, 0.0 as f32)
    mem.store_f32(e1, 0.0 as f32)
    mem.store_f32(e2, 1.0 as f32)
    mem.store_f32(edge + 12, 1.0 as f32)
    let u40_0: rec.Vec2f = rec.Vec2f { x: 0.4 as f32, y: 0.0 }
    let u40: rec.Vec2f = vec.with_vec2f_1(u40_0, 0.0 as f32)
    let pe: rec.Vec2f = sampling.sample_bilinear(u40, edge)
    let upe: rec.Vec2f = sampling.invert_bilinear_sample(pe, edge)
    let ok_ea: i32 = near_f32(pe.x, 0.4 as f32, 1e-6 as f32)
    let ok_eb: i32 = near_f32(pe.y, 0.0 as f32, 0.0 as f32)
    let ok_ec: i32 = near_f32(upe.x, 0.4 as f32, 1e-6 as f32)
    let ok_ed: i32 = near_f32(upe.y, 0.0 as f32, 0.0 as f32)
    lml_test_assert_true(ok_ea, mem.literal("math check"))
    lml_test_assert_true(ok_eb, mem.literal("math check"))
    lml_test_assert_true(ok_ec, mem.literal("math check"))
    lml_test_assert_true(ok_ed, mem.literal("math check"))
    let tiny_row: f32 = ffi.lml_next_float_up(0.0 as f32)
    mem.store_f32(e1, tiny_row)
    mem.store_f32(e2, 1.1529215e18 as f32)
    let pt: rec.Vec2f = sampling.sample_bilinear(rec.Vec2f { x: 0.25 as f32, y: 0.0 as f32 }, edge)
    let it: rec.Vec2f = sampling.invert_bilinear_sample(rec.Vec2f { x: 0.5 as f32, y: 0.0 as f32 }, edge)
    let ok_tx: i32 = near_f32(pt.x, 0.5 as f32, 0.0 as f32)
    let ok_ty: i32 = near_f32(pt.y, 0.0 as f32, 0.0 as f32)
    let ok_ix: i32 = near_f32(it.x, 0.25 as f32, 0.0 as f32)
    lml_test_assert_true(ok_tx, mem.literal("math check"))
    lml_test_assert_true(ok_ty, mem.literal("math check"))
    lml_test_assert_true(ok_ix, mem.literal("math check"))
    mem.store_f32(nonz, 1.0 as f32)
    mem.store_f32(nonz + 4, 2.0 as f32)
    mem.store_f32(nonz + 8, 3.0 as f32)
    mem.store_f32(nonz + 12, 4.0 as f32)
    let pnz: rec.Vec2f = sampling.sample_bilinear(u37, nonz)
    let upnz: rec.Vec2f = sampling.invert_bilinear_sample(pnz, nonz)
    let ok_nza: i32 = near_f32(upnz.x, 0.3 as f32, 1e-5 as f32)
    let ok_nzb: i32 = near_f32(upnz.y, 0.7 as f32, 1e-5 as f32)
    lml_test_assert_true(ok_nza, mem.literal("math check"))
    lml_test_assert_true(ok_nzb, mem.literal("math check"))
    lml_test_end()
}

fn t_sobol_simd8() {
    let vbuf: usize = mem.stack(32, 32)
    let sbuf: usize = mem.stack(32, 32)
    lml_test_begin(mem.literal("math/sobol_simd8_bit_exact"))
    var ii: i64 = 0
    while !(ii as u64 >= 9 as u64) {
        let a: i64 = mem.load_i64(fixtures.sobol_test_idx() + ii as usize * 8)
        var blk: i32 = 0
        while !(blk >= 132) {
            var sl: i32 = 0
            var svec: rec.I32x8 = rec.I32x8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }
            var b_base: i32 = 0
            var svec_n: rec.I32x8 = rec.zero_i32x8()
            loop {
                b_base = blk << 3
                let dim_s: i32 = b_base + sl
                let s_mix0: i32 = dim_s * -1640531527
                let sd_v: i32 = s_mix0 ^ (ii as i32 * -2048144777)
                mem.store_i32(sbuf + sl as u32 as i64 as usize * 4, sd_v)
                svec_n = vec.replace_i32x8(svec, sd_v, sl as i32)
                let sl_n: i32 = sl + 1
                if !(sl_n < 8) {
                    break
                }
                sl = sl_n
                svec = svec_n
            }
            let v_scr: rec.F32x8 = sampling.sobol_sample_block8(a, blk, svec_n, 1)
            codec.write_f32x8(vbuf, v_scr)
            var cl: i32 = 0
            loop {
                let cl64: i64 = cl as u32 as i64
                let got_f: f32 = mem.load_f32(vbuf + cl64 as usize * 4)
                let sd_c: i32 = mem.load_i32(sbuf + cl64 as usize * 4)
                let ref_f: f32 = sampling.sobol_sample(a, b_base + cl, sd_c, 1)
                let got_u: i32 = mem.f32_bits(got_f) as i32
                lml_test_assert_true((got_u == mem.f32_bits(ref_f) as i32) as i32, mem.literal("math check"))
                let cl_n: i32 = cl + 1
                if !(cl_n < 8) {
                    break
                }
                cl = cl_n
            }
            let v_raw: rec.F32x8 = sampling.sobol_sample_block8(a, blk, rec.I32x8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }, 0)
            codec.write_f32x8(vbuf, v_raw)
            var rl: i32 = 0
            loop {
                let rgot_f: f32 = mem.load_f32(vbuf + rl as u32 as i64 as usize * 4)
                let rref_f: f32 = sampling.sobol_sample(a, b_base + rl, 0, 0)
                let rgot_u: i32 = mem.f32_bits(rgot_f) as i32
                lml_test_assert_true((rgot_u == mem.f32_bits(rref_f) as i32) as i32, mem.literal("math check"))
                let rl_n: i32 = rl + 1
                if !(rl_n < 8) {
                    break
                }
                rl = rl_n
            }
            let blk_next: i32 = blk + 1
            blk = blk_next
        }
        let ii_next: i64 = ii + 1
        ii = ii_next
    }
    var sb: i32 = 0
    while !(sb >= 128) {
        let v_s0: rec.F32x8 = sampling.sobol_sample_block8_seed0(123456789, sb)
        codec.write_f32x8(vbuf, v_s0)
        let s0_base: i32 = sb << 3
        var kl: i32 = 0
        loop {
            let kgot: f32 = mem.load_f32(vbuf + kl as u32 as i64 as usize * 4)
            let kdim: i32 = s0_base + kl
            let kh64: i64 = ffi.lml_hash_u64(kdim as u32 as i64, 0)
            let kref: f32 = sampling.sobol_sample(123456789, kdim, kh64 as i32, 1)
            let kgot_u: i32 = mem.f32_bits(kgot) as i32
            lml_test_assert_true((kgot_u == mem.f32_bits(kref) as i32) as i32, mem.literal("math check"))
            let kl_n: i32 = kl + 1
            if !(kl_n < 8) {
                break
            }
            kl = kl_n
        }
        let sb_next: i32 = sb + 1
        sb = sb_next
    }
    lml_test_end()
}

fn check_hg_quantile(g: f32, u: f32, xy: f32, z: f32, density: f32) {
    let out: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let uv: rec.Vec2f = vec.with_vec2f_0(rec.Vec2f { x: 0.0, y: 0.125 as f32 }, u)
    let pdf: f32 = scattering.hg_sample(rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, g, uv, out)
    let v: rec.Vec3f = codec.read_vec3f(out)
    let x_ok: i32 = near_f32(v.x, xy, 4.7683716e-7 as f32)
    let y_ok: i32 = near_f32(v.y, xy, 4.7683716e-7 as f32)
    let z_ok: i32 = near_f32(v.z, z, 4.7683716e-7 as f32)
    let p_ok: i32 = near_f32(pdf, density, 4.7683716e-7 as f32)
    lml_test_assert_true(x_ok, mem.literal("math check"))
    lml_test_assert_true(y_ok, mem.literal("math check"))
    lml_test_assert_true(z_ok, mem.literal("math check"))
    lml_test_assert_true(p_ok, mem.literal("math check"))
}

fn t_hg_ref() {
    let out: usize = mem.stack(layout.VEC3F_SIZE, 4)
    lml_test_begin(mem.literal("math/hg_quantiles_and_means"))
    check_hg_quantile(0.5 as f32, 0.25 as f32, 0.32241282 as f32, -0.89 as f32, 0.27631062 as f32)
    check_hg_quantile(0.5 as f32, 0.75 as f32, 0.6846532 as f32, -0.25 as f32, 0.0596831 as f32)
    check_hg_quantile(-0.5 as f32, 0.25 as f32, 0.6846532 as f32, 0.25 as f32, 0.0596831 as f32)
    check_hg_quantile(-0.5 as f32, 0.75 as f32, 0.32241282 as f32, 0.89 as f32, 0.27631062 as f32)
    check_hg_quantile(0.0005 as f32, 0.25 as f32, 0.6123724 as f32, 0.5 as f32, 0.079517774 as f32)
    var i: i32 = 0
    var sum: f32 = 0.0 as f32
    var acc: f32 = 0.0
    loop {
        let uv: rec.Vec2f = vec.with_vec2f_0(rec.Vec2f { x: 0.0, y: 0.125 as f32 }, (i as u32 as f32 + 0.5 as f32) / 1024.0 as f32)
        scattering.hg_sample(rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, 0.5 as f32, uv, out)
        let v: rec.Vec3f = codec.read_vec3f(out)
        acc = sum + v.z
        let next: i32 = i + 1
        if !(next as u32 < 1024 as u32) {
            break
        }
        i = next
        sum = acc
    }
    let ok_value: i32 = near_f32(acc / 1024.0 as f32, -0.5 as f32, 7.6293945e-6 as f32)
    lml_test_assert_true(ok_value, mem.literal("math check"))
    lml_test_end()
}

// Independent wavelength and PDF bit patterns include both endpoints.
fn check_visible_pair(index: i32, lambda: u32, pdf: u32) {
    let sw = spectrum.swl_sample_visible(index as f32 / 262144.0 as f32)
    let same = mem.f32_bits(sw.lambda.x) == lambda && mem.f32_bits(sw.density.x) == pdf
    lml_test_assert_true(same as i32, mem.literal("visible pair"))
}

fn t_visible_pairs() {
    lml_test_begin(mem.literal("math/visible_reference_pairs"))
    check_visible_pair(0, 0x43b40000, 0x3a893588)
    check_visible_pair(8, 0x43b403bb, 0x3a89422a)
    check_visible_pair(143, 0x43b4427c, 0x3a8a1741)
    check_visible_pair(508, 0x43b4ea4a, 0x3a8c563d)
    check_visible_pair(75119, 0x43f4f0ca, 0x3b65873b)
    check_visible_pair(145733, 0x440c11dc, 0x3b7baae7)
    check_visible_pair(196608, 0x441a36cc, 0x3b3e0f2e)
    check_visible_pair(262144, 0x444f8000, 0x396f6984)
    lml_test_end()
}

// At u=1/4, 1/2 and 3/4 the endpoint occurs in three different lanes.
fn t_visible_spectrum() {
    lml_test_begin(mem.literal("Visible spectrum: endpoint, scalar PDF and safe XYZ"))
    let mean: f32 = spectrum.spec_avg(rec.F32x4 { x: 16777216.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 })
    lml_test_assert_true((mean == 4194304.0 as f32) as i32, mem.literal("math check"))
    let start: f32 = spectrum.sample_visible_wavelength(0.0 as f32)
    let end: f32 = spectrum.sample_visible_wavelength(1.0 as f32)
    let first: bool = start == 360.0 as f32
    lml_test_assert_true((first && (end == 830.0 as f32)) as i32, mem.literal("math check"))
    let pre: f32 = spectrum.sample_visible_wavelength(0.99999994 as f32)
    let prepdf: f32 = spectrum.visible_wavelength_pdf(pre)
    lml_test_assert_true((prepdf > 0.0 as f32) as i32, mem.literal("math check"))
    var i: i32 = 0
    loop {
        let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(i as u32 as f32 * 0.25 as f32)
        let lams: rec.F32x4 = sw.lambda
        let pdfs: rec.F32x4 = sw.density
        var j: i32 = 0
        loop {
            let k: i32 = i + j
            let kk: i32 = k - 4
            let x: f32 = (if k as u32 > 4 as u32 { kk } else { k }) as u32 as f32 * 0.25 as f32
            let ref: f32 = spectrum.sample_visible_wavelength(x)
            let lam: f32 = vec.at_f32x4(lams, j as i32)
            let pdf: f32 = vec.at_f32x4(pdfs, j as i32)
            let density: f32 = spectrum.visible_wavelength_pdf(lam)
            let eq: bool = lam == ref
            let eqp: bool = pdf == density
            let support: bool = pdf > 0.0 as f32
            lml_test_assert_true(((eq && eqp) && support) as i32, mem.literal("math check"))
            let jn: i32 = j + 1
            if !(jn as u32 < 4 as u32) {
                break
            }
            j = jn
        }
        let v: rec.Vec3f = spectrum.swl_to_xyz(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, sw)
        let y: f32 = v.y
        let lo: bool = y > 0.0 as f32
        lml_test_assert_true((lo && (y < 2.0 as f32)) as i32, mem.literal("math check"))
        let next: i32 = i + 1
        if !(next as u32 < 4 as u32) {
            break
        }
        i = next
    }
    lml_test_end()
}

// First rough-conductor sphere hits from fog_surface: one ULP in the
// reflected ray direction reseeds downstream medium transmittance.
fn check_tr_bounce(tr: rec.TrowbridgeReitz, wo: rec.Vec3f, u: rec.Vec2f, want_wm: rec.Vec3f, want_wi: rec.Vec3f) {
    let wm: rec.Vec3f = scattering.tr_sample_wm(tr, wo, u)
    let ok_mx: bool = wm.x == want_wm.x
    let ok_my: bool = wm.y == want_wm.y
    let ok_mz: bool = wm.z == want_wm.z
    let ok_m: bool = (ok_mx && ok_my) && ok_mz
    let wi: rec.Vec3f = scattering.reflect(wo, wm)
    let ok_ix: bool = wi.x == want_wi.x
    let ok_iy: bool = wi.y == want_wi.y
    let ok_iz: bool = wi.z == want_wi.z
    lml_test_assert_true((ok_m && ((ok_ix && ok_iy) && ok_iz)) as i32, mem.literal("math check"))
}

fn t_rough_conductor_bounce() {
    lml_test_begin(mem.literal("math/rough_conductor_bounce"))
    let tr0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: 0.06324556 as f32, alpha_y: 0.0 }
    let tr: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(tr0, 0.06324556 as f32)
    check_tr_bounce(tr, rec.Vec3f { x: 0.074825935 as f32, y: -0.5397462 as f32, z: 0.8384958 as f32 }, rec.Vec2f { x: 0.53692967 as f32, y: 0.7683218 as f32 }, rec.Vec3f { x: 0.018121103 as f32, y: -0.07131203 as f32, z: 0.9972895 as f32 }, rec.Vec3f { x: -0.043075252 as f32, y: 0.41479766 as f32, z: 0.90889364 as f32 })
    check_tr_bounce(tr, rec.Vec3f { x: 0.15494256 as f32, y: -0.38595417 as f32, z: 0.90941316 as f32 }, rec.Vec2f { x: 0.7033844 as f32, y: 0.43509483 as f32 }, rec.Vec3f { x: -0.094617486 as f32, y: 0.0008144682 as f32, z: 0.9955133 as f32 }, rec.Vec3f { x: -0.3234295 as f32, y: 0.3874045 as f32, z: 0.863314 as f32 })
    check_tr_bounce(tr, rec.Vec3f { x: -0.16922724 as f32, y: -0.9798609 as f32, z: 0.105994344 as f32 }, rec.Vec2f { x: 0.22056088 as f32, y: 0.34912285 as f32 }, rec.Vec3f { x: -0.018683262 as f32, y: -0.001992954 as f32, z: 0.9998235 as f32 }, rec.Vec3f { x: 0.1650762 as f32, y: 0.9794181 as f32, z: 0.11614677 as f32 })
    check_tr_bounce(tr, rec.Vec3f { x: -0.023660487 as f32, y: -0.7107228 as f32, z: 0.7030742 as f32 }, rec.Vec2f { x: 0.30612943 as f32, y: 0.7002157 as f32 }, rec.Vec3f { x: -0.014977313 as f32, y: -0.045167416 as f32, z: 0.9988671 as f32 }, rec.Vec3f { x: 0.0016518179 as f32, y: 0.64435077 as f32, z: 0.7647282 as f32 })
    lml_test_end()
}

fn t_frame_from_local_parity() {
    lml_test_begin(fixtures.n_flp())
    let x: rec.Vec3f = linalg_shims.vec3_make(0.46903765 as f32, 0.8831781 as f32, 0.0 as f32)
    let y: rec.Vec3f = linalg_shims.vec3_make(0.47726402 as f32, -0.25346506 as f32, 0.8414122 as f32)
    let z: rec.Vec3f = linalg_shims.vec3_make(0.7431169 as f32, -0.39465404 as f32, -0.5403938 as f32)
    let f0: rec.Frame = rec.Frame { x, y: rec.zero_vec3f(), z: rec.zero_vec3f() }
    let f1: rec.Frame = vec.with_frame_1(f0, y)
    let fr: rec.Frame = vec.with_frame_2(f1, z)
    let v: rec.Vec3f = linalg_shims.vec3_make(0.9359145 as f32, -0.3104428 as f32, -0.6427767 as f32)
    let w: rec.Vec3f = linalg_shims.frame_from_local(fr, v)
    let bx: i32 = mem.f32_bits(w.x) as i32
    let by: i32 = mem.f32_bits(w.y) as i32
    let bz: i32 = mem.f32_bits(w.z) as i32
    let ex: i32 = mem.f32_bits(-0.18684232 as f32) as i32
    let ey: i32 = mem.f32_bits(1.1589401 as f32) as i32
    let ez: i32 = mem.f32_bits(0.08614221 as f32) as i32
    let ox: bool = bx == ex
    let oy: bool = by == ey
    let oz: bool = bz == ez
    lml_test_assert_true(((ox && oy) && oz) as i32, mem.literal("math check"))
    lml_test_end()
}

// Exact equality, including zero signs. Compare in Float, also in the FP64 build.
fn check_trig_pair(x: f32) {
    let pair: rec.F32F32Result = scattering.sincos(x)
    let s: f32 = pair.a
    let c: f32 = pair.b
    let ss: f32 = ffi.lml_sinf(x)
    let cc: f32 = ffi.lml_cosf(x)
    let se: bool = s == ss
    let ce: bool = c == cc
    let sn: bool = s != s || s != s
    let cn: bool = c != c || c != c
    let ssn: bool = ss != ss || ss != ss
    let ccn: bool = cc != cc || cc != cc
    let boths: bool = sn && ssn
    let bothc: bool = cn && ccn
    let signs: f32 = ffi.copysign_f32(1.0 as f32, s)
    let signss: f32 = ffi.copysign_f32(1.0 as f32, ss)
    let signc: f32 = ffi.copysign_f32(1.0 as f32, c)
    let signcc: f32 = ffi.copysign_f32(1.0 as f32, cc)
    let es: bool = signs == signss
    let ec: bool = signc == signcc
    let seq: bool = se && es
    let ceq: bool = ce && ec
    let sok: bool = seq || boths
    lml_test_assert_true((sok && (ceq || bothc)) as i32, 0)
}

fn t_trig_pair() {
    lml_test_begin(mem.literal("math/trig_pair"))
    check_trig_pair(0.0 as f32)
    check_trig_pair(-0.0 as f32)
    check_trig_pair(0.00024414062 as f32)
    check_trig_pair(1.5707964 as f32)
    check_trig_pair(-3.1415927 as f32)
    check_trig_pair(6.2831855 as f32)
    check_trig_pair(8192.0 as f32)
    check_trig_pair(3.4028235e38 as f32)
    check_trig_pair(mem.f32_from_bits(0x7f800000))
    check_trig_pair(mem.f32_from_bits(0x7fc00000))
    var i: i32 = -4096
    loop {
        check_trig_pair(i as f32 * 0.001953125 as f32)
        let next: i32 = i + 1
        if !(next <= 4096) {
            break
        }
        i = next
    }
    lml_test_end()
}

// The sensor divides radiance first. SampledSpectrum::ToXYZ divides the
// product. Use the scalar X curve as an independent reference for both.
fn check_swl_order(sensor: bool) {
    let lut: usize = spectrum.spectrum_cie_xyz_lut()
    var i: i32 = 0
    loop {
        let l0: rec.F32x4 = rec.F32x4 { x: (i + 360) as f32, y: 0.0, z: 0.0, w: 0.0 }
        let lams: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(l0, rec.zero_f32x4())
        let sw0: rec.SampledWavelengths = rec.SampledWavelengths { lambda: lams, density: rec.zero_f32x4() }
        let sw: rec.SampledWavelengths = vec.with_sampled_wavelengths_1(sw0, rec.F32x4 { x: 3.0 as f32, y: 7.0 as f32, z: 0.0 as f32, w: 11.0 as f32 })
        let x: f32 = mem.load_f32(data.spec_cie_x() + i as usize * 4)
        var actual: rec.Vec3f = rec.zero_vec3f()
        var expected: f32 = 0.0
        if sensor {
            let v: rec.Vec3f = spectrum.swl_to_lut4(lut, rec.F32x4 { x: 2.0 as f32, y: 5.0 as f32, z: 99.0 as f32, w: 13.0 as f32 }, sw)
            let w0: f32 = 2.0 as f32 / 3.0 as f32
            let w1: f32 = 5.0 as f32 / 7.0 as f32
            let w3: f32 = 13.0 as f32 / 11.0 as f32
            let r0: f32 = x * w0
            let r1: f32 = x * w1
            let r3: f32 = x * w3
            let r: f32 = ((r0 + r1) + r3) / 4.0 as f32
            actual = v
            expected = r
        } else {
            let z: rec.Vec3f = spectrum.swl_to_xyz(rec.F32x4 { x: 2.0 as f32, y: 5.0 as f32, z: 99.0 as f32, w: 13.0 as f32 }, sw)
            let p0: f32 = x * 2.0 as f32
            let p1: f32 = x * 5.0 as f32
            let p3: f32 = x * 13.0 as f32
            let q0: f32 = p0 / 3.0 as f32
            let q1: f32 = p1 / 7.0 as f32
            let q3: f32 = p3 / 11.0 as f32
            let norm: f32 = (((q0 + q1) + q3) / 4.0 as f32) / 106.856895 as f32
            actual = z
            expected = norm
        }
        lml_test_assert_true((actual.x == expected) as i32, 0)
        let next: i32 = i + 1
        if !(next as u32 < 471 as u32) {
            break
        }
        i = next
    }
}

// CPU v4 SampledSpectrum::ToXYZ references with exact binary inputs.
// PDF weights are in units of 1/1024. A split keeps only the first wavelength.
fn check_swl_xyz(lambda: rec.F32x4, weights: rec.F32x4, radiance: rec.F32x4, split: bool, expected: rec.Vec3f) {
    let pdf = vec.fdiv_f32x4(weights, materials.spec_splat(1024.0))
    var swl = rec.SampledWavelengths { lambda, density: pdf }
    if split {
        swl = spectrum.swl_terminate_secondary(swl)
    }
    let actual = spectrum.swl_to_xyz(radiance, swl)
    let match_xyz = actual.x == expected.x && actual.y == expected.y && actual.z == expected.z
    lml_test_assert_true(match_xyz as i32, 0)
}

fn t_spectrum_order() {
    let pairs: usize = mem.stack(16, 16)
    lml_test_begin(mem.literal("math/lut_order"))
    check_swl_order(true)
    lml_test_end()
    lml_test_begin(mem.literal("math/xyz_order"))
    check_swl_order(false)
    check_swl_xyz(
        rec.F32x4 { x: 361.0, y: 465.5, z: 521.125, w: 829.5 },
        rec.F32x4 { x: 3.0, y: 3.0, z: 3.0, w: 3.0 },
        rec.F32x4 { x: 0.3125, y: 0.125, z: 0.875, w: 0.75 },
        false,
        rec.Vec3f { x: mem.f32_from_bits(0x3d97d3b4), y: mem.f32_from_bits(0x3f043a18), z: mem.f32_from_bits(0x3e4c76b3) }
    )
    check_swl_xyz(
        rec.F32x4 { x: 401.375, y: 503.75, z: 612.75, w: 719.0 },
        rec.F32x4 { x: 1.0, y: 3.0, z: 5.0, w: 7.0 },
        rec.F32x4 { x: 0.375, y: 0.25, z: 0.8125, w: 0.5625 },
        false,
        rec.Vec3f { x: mem.f32_from_bits(0x3ec8677b), y: mem.f32_from_bits(0x3e84ec57), z: mem.f32_from_bits(0x3de49fbb) }
    )
    check_swl_xyz(
        rec.F32x4 { x: 449.5, y: 465.5, z: 635.0, w: 650.5 },
        rec.F32x4 { x: 0.0, y: 3.0, z: 0.0, w: 7.0 },
        rec.F32x4 { x: 99.0, y: 0.125, z: 137.0, w: 0.5625 },
        false,
        rec.Vec3f { x: mem.f32_from_bits(0x3d9b82c0), y: mem.f32_from_bits(0x3cdf03bc), z: mem.f32_from_bits(0x3e17e82b) }
    )
    check_swl_xyz(
        rec.F32x4 { x: 510.25, y: 555.5, z: 619.75, w: 770.0 },
        rec.F32x4 { x: 7.0, y: 3.0, z: 1.0, w: 9.0 },
        rec.F32x4 { x: 0.875, y: 42.0, z: 295.0, w: 165.0 },
        true,
        rec.Vec3f { x: mem.f32_from_bits(0x3c36851a), y: mem.f32_from_bits(0x3f1a3f1c), z: mem.f32_from_bits(0x3e420cd2) }
    )
    check_swl_xyz(
        rec.F32x4 { x: 359.0, y: 360.0, z: 830.0, w: 831.0 },
        rec.F32x4 { x: 11.0, y: 3.0, z: 7.0, w: 9.0 },
        rec.F32x4 { x: 0.125, y: 0.875, z: 0.625, w: 0.375 },
        false,
        rec.Vec3f { x: mem.f32_from_bits(0x38beea72), y: mem.f32_from_bits(0x363e29f4), z: mem.f32_from_bits(0x39de0b2f) }
    )
    check_swl_xyz(
        rec.F32x4 { x: 410.0, y: 490.0, z: 525.0, w: 660.0 },
        rec.F32x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 },
        rec.F32x4 { x: 0.625, y: 0.75, z: 0.875, w: 1.0 },
        false,
        rec.Vec3f { x: 0.0, y: 0.0, z: 0.0 }
    )
    lml_test_end()
    lml_test_begin(mem.literal("math/y_order"))
    var n: i32 = 1
    loop {
        let line: rec.F32x4 = vec.with_f32x4_3(rec.F32x4 { x: 360.0 as f32, y: 0.125 as f32, z: 830.0 as f32, w: 0.0 as f32 }, n as f32)
        codec.write_f32x4(pairs, line)
        let actual: f32 = spectrum.spectrum_pairs_to_y(pairs, 4)
        var i: i32 = 0
        var sum: f32 = 0.0 as f32
        var add: f32 = 0.0
        loop {
            let v: f32 = spectrum.piecewise_linear_eval(pairs, 4, (i + 360) as f32)
            let y: f32 = mem.load_f32(data.spec_cie_y() + i as usize * 4)
            add = sum + (v * y)
            let next: i32 = i + 1
            if !(next as u32 < 471 as u32) {
                break
            }
            i = next
            sum = add
        }
        lml_test_assert_true((actual == (add / 106.856895 as f32)) as i32, 0)
        let inc: i32 = n + 1
        if !(inc as u32 <= 32 as u32) {
            break
        }
        n = inc
    }
    lml_test_end()
}

// Keep the reference outside the inlined sampler so GVN cannot reuse its
// products before the backend chooses whether to contract them.
fn sample_round_reference(u: f32, limit: f32) -> rec.Vec3f {
    let hr: f32 = ffi.sqrt_f32(1.0 as f32 - (u * u))
    let z: f32 = 1.0 as f32 - (u * 2.0 as f32)
    let sr: f32 = ffi.sqrt_f32(1.0 as f32 - (z * z))
    let left: f32 = 1.0 as f32 - u
    let ct: f32 = left + (u * limit)
    let v0: rec.Vec3f = rec.Vec3f { x: hr, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, sr)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, ct)
    return v2
}

// On the horizontal midline, r = abs(2*x-1). CPU v4 rounds Sqr(r)
// before subtraction, unlike the fused Horner steps of the inverse map.
fn equal_area_z_reference(x: f32) -> f32 {
    let au: f32 = ffi.fabs_f32((x * 2.0 as f32) - 1.0 as f32)
    let r: f32 = 1.0 as f32 - (1.0 as f32 - au)
    return 1.0 as f32 - (r * r)
}

fn check_sample_round(numerator: f32) {
    let u: f32 = numerator / 10000.0 as f32
    let point: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let limit: f32 = 7.0 as f32 / 10.0 as f32
    let h: rec.Vec3f = sampling.sample_uniform_hemisphere(point)
    let s: rec.Vec3f = sampling.sample_uniform_sphere(point)
    let c: rec.Vec3f = sampling.sample_uniform_cone(point, limit)
    let ref: rec.Vec3f = sample_round_reference(u, limit)
    let he: bool = h.x == ref.x
    let se: bool = s.x == ref.y
    let ce: bool = c.z == ref.z
    let hs: bool = he && se
    let mid: rec.Vec2f = vec.with_vec2f_1(point, 0.5 as f32)
    let mapped: rec.Vec3f = env_map.equal_area_square_to_sphere(mid)
    let zref: f32 = equal_area_z_reference(u)
    let me: bool = mapped.z == zref
    lml_test_assert_true(((hs && ce) && me) as i32, 0)
}

fn t_sample_round() {
    lml_test_begin(mem.literal("math/sample_round"))
    var i: i32 = 1
    loop {
        check_sample_round(i as f32)
        let next: i32 = i + 1
        if !(next < 10000) {
            break
        }
        i = next
    }
    lml_test_end()
}

pub fn test_math_all() {
    check_cpu_math.run()
    check_number.run()
    t_float_bits()
    t_vec_frame_oct()
    t_bounds3()
    t_matrix_xform()
    t_trig_pair()
    t_spectrum_order()
    t_sample_round()
    t_cosine_reference()
    t_sampling()
    t_lowdiscrepancy()
    t_noise_bezier()
    t_spectrum_basic()
    t_visible_spectrum()
    t_visible_pairs()
    t_rgb2spec()
    t_fog_spec()
    t_rgb_coeffs()
    t_scattering()
    t_rough_conductor_bounce()
    t_frame_from_local_parity()
    t_hg_ref()
    t_edge_nan_mat_bounds()
    t_hg_samples()
    t_edge_ld_hg_spec()
    t_linear_bilinear_zero_weights()
    t_sobol_simd8()
}
