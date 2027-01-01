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

fn near_f32(a: f64, b: f64, tol: f64) -> i32 {
    let ad: f64 = ffi.fabs_f64(a - b)
    return (ad <= tol) as i32
}

// 1. Half, NextFloat, DiffOfProducts, Quadratic, Interval
fn t_float_bits() {
    let t0: usize = mem.stack(8, 8)
    let t1: usize = mem.stack(8, 8)
    lml_test_begin(mem.literal("math/half_and_float_bits"))
    let h1: i16 = ffi.lml_f32_to_half(-2.5 as f32)
    let f1_hf_: f32 = ffi.lml_half_to_f32(h1)
    let ok1: i32 = near_f32(f1_hf_ as f64, -2.5, 0.0)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let h2: i16 = ffi.lml_f32_to_half(1.52587890625e-5 as f32)
    let f2_hf_: f32 = ffi.lml_half_to_f32(h2)
    let ok2: i32 = near_f32(f2_hf_ as f64, 1.52587890625e-5, 0.0)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let u1: f64 = ffi.lml_next_double_up(1.0)
    let d1: f64 = ffi.lml_next_double_down(u1)
    let ok3: i32 = near_f32(d1, 1.0, 0.0)
    lml_test_assert_true(ok3, mem.literal("math check"))
    lml_test_assert_true((u1 > 1.0) as i32, mem.literal("math check"))
    let third: f64 = 1.0 / 3.0
    let twothirds: f64 = 2.0 / 3.0
    let prod: f64 = float_bits.diff_of_products(third, third, third, twothirds)
    ffi.lml_test_record(mem.literal("fp64/difference_of_products"), (prod == -0.11111111111111109) as i32)
    let sumprod: f64 = float_bits.sum_of_products(third, third, -third, twothirds)
    ffi.lml_test_record(mem.literal("fp64/sum_of_products"), (sumprod == -0.11111111111111109) as i32)
    let left: rec.Vec3f = linalg_shims.vec3_make(third, third, 0.0)
    let right: rec.Vec3f = linalg_shims.vec3_make(twothirds, third, 0.0)
    let cross: rec.Vec3f = linalg_shims.vec3_cross(left, right)
    ffi.lml_test_record(mem.literal("fp64/cross_product_rounding"), (cross.z == -0.11111111111111109) as i32)
    let rim0d: rec.Vec3f = sampling.sample_cosine_hemisphere(rec.Vec2f { x: 0.845703125, y: 0.0 })
    let rim0ok: bool = rim0d.z == mem.f64_from_bits(0x3e46a09e667f3bcd)
    let rim1d: rec.Vec3f = sampling.sample_cosine_hemisphere(rec.Vec2f { x: 0.154296875, y: 1.0 })
    let rim_edges: bool = rim0ok && (rim1d.z == mem.f64_from_bits(0x3e46a09e667f3bcd))
    let rim_phase: rec.F64F64Result = scattering.fast_sincosf(2.9270603368594315)
    ffi.lml_test_record(mem.literal("fp64/disk_rim"), (rim_edges && (rim_phase.b == mem.f64_from_bits(0xbfef443506d9d503))) as i32)
    let dop: f64 = float_bits.diff_of_products(3.0, 7.0, 4.0, 5.0)
    let ok4: i32 = near_f32(dop, 1.0, 0.0)
    lml_test_assert_true(ok4, mem.literal("math check"))
    let qok: i32 = float_bits.quadratic(1.0, -5.0, 6.0, t0, t1)
    lml_test_assert_true(qok, mem.literal("math check"))
    let r0: f64 = mem.load_f64(t0)
    let r1: f64 = mem.load_f64(t1)
    let ok5: i32 = near_f32(r0, 2.0, 9.999999974752427e-7)
    let ok6: i32 = near_f32(r1, 3.0, 9.999999974752427e-7)
    lml_test_assert_true(ok5, mem.literal("math check"))
    lml_test_assert_true(ok6, mem.literal("math check"))
    let ia: rec.Interval = float_bits.interval_from_err(2.0, 0.5)
    let ib: rec.Interval = float_bits.interval_from_err(3.0, 1.0)
    let im: rec.Interval = float_bits.interval_mul(ia, ib)
    let ok7: bool = im.lo <= 3.0
    lml_test_assert_true((ok7 && (im.hi >= 10.0)) as i32, mem.literal("math check"))
    lml_test_end()
}

// 2. Vec3f, Frame, OctahedralVector
fn t_vec_frame_oct() {
    lml_test_begin(mem.literal("math/vec3_frame_octahedr"))
    let t: f64 = 0.0 + 0.10000000149011612
    let left: f64 = (1.0 - t) * t
    let expected: f64 = left + (t * 0.8999999761581421)
    let interp: f64 = float_bits.lerp(t, t, 0.8999999761581421)
    lml_test_assert_true((interp == expected) as i32, mem.literal("math check"))
    let da: rec.Vec3f = linalg_shims.vec3_make(- (t * t), t, 0.0)
    let db: rec.Vec3f = linalg_shims.vec3_make(1.0, t, 0.0)
    let cancel: f64 = linalg_shims.vec3_dot(da, db)
    lml_test_assert_true((cancel == 0.0) as i32, mem.literal("math check"))
    // Rounded vector products cancel. The compensated normal dot is -ulp(1)^2.
    let hi: f64 = ffi.lml_next_double_up(1.0)
    let gn = linalg_shims.vec3_make(hi, 1.0, 0.0)
    let ref = linalg_shims.vec3_make(2.0 - hi, -1.0, 0.0)
    let plain = linalg_shims.vec3_dot(gn, ref)
    let ff = linalg_shims.vec3_face_forward(gn, ref)
    lml_test_assert_true((plain == 0.0 && ff.y == -1.0) as i32, mem.literal("normal face forward"))
    let z0: rec.Vec3f = linalg_shims.vec3_make(1.0, 2.0, 3.0)
    let z: rec.Vec3f = linalg_shims.vec3_normalize(z0)
    let fr: rec.Frame = linalg_shims.frame_from_unit_z(z)
    let v0: rec.Vec3f = linalg_shims.vec3_make(-0.5, 0.25, 0.75)
    let v: rec.Vec3f = linalg_shims.vec3_normalize(v0)
    let vl: rec.Vec3f = linalg_shims.frame_to_local(fr, v)
    let vw: rec.Vec3f = linalg_shims.frame_from_local(fr, vl)
    let d: f64 = linalg_shims.vec3_dot(v, vw)
    let ok1: i32 = near_f32(d, 1.0, 9.999999974752427e-7)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let n: rec.Vec3f = linalg_shims.vec3_make(0.7431169152259827, -0.3946540355682373, -0.5403938293457031)
    let du: rec.Vec3f = linalg_shims.vec3_make(1.9837474822998047, 3.7353129386901855, 0.0)
    let sf: rec.Frame = linalg_shims.shading_frame(du, n)
    let wo: rec.Vec3f = linalg_shims.vec3_make(-0.21408408880233765, 0.21823664009571075, -0.9521243572235107)
    let local: rec.Vec3f = linalg_shims.bsdf_to_local(sf, wo)
    let xok_i: i32 = near_f32(local.x, 0.09232832491397858, 1e-6)
    let yok_i: i32 = near_f32(local.y, -0.9586190581321716, 1e-6)
    let zok_i: i32 = near_f32(local.z, 0.26930466294288635, 1e-6)
    let xok: bool = xok_i != 0
    let yok: bool = yok_i != 0
    let zok: bool = zok_i != 0
    lml_test_assert_true(((xok && yok) && zok) as i32, mem.literal("math check"))
    let glass_n: rec.Vec3f = linalg_shims.vec3_make(0.029956748709082603, -0.48795533180236816, 0.8723544478416443)
    let glass_du: rec.Vec3f = linalg_shims.vec3_make(2.452731132507324, 0.1505790501832962, 0.0)
    let glass_frame: rec.Frame = linalg_shims.shading_frame(glass_du, glass_n)
    let glass_local: rec.Vec3f = linalg_shims.vec3_make(0.23317395150661469, 0.9677099585533142, 0.0957479476928711)
    let glass_world: rec.Vec3f = linalg_shims.bsdf_from_local(glass_frame, glass_local)
    let ge0_i: i32 = near_f32(glass_world.x, 0.18387484550476074, 1e-6)
    lml_test_assert_true((ge0_i != 0) as i32, mem.literal("math check"))
    let ge1_i: i32 = near_f32(glass_world.y, 0.8101670742034912, 1e-6)
    lml_test_assert_true((ge1_i != 0) as i32, mem.literal("math check"))
    let ge2_i: i32 = near_f32(glass_world.z, 0.5566143989562988, 1e-6)
    lml_test_assert_true((ge2_i != 0) as i32, mem.literal("math check"))
    let gw_ref: rec.Vec3f = linalg_shims.vec3_make(0.18387484550476074, 0.810167133808136, 0.5566143989562988)
    let gc: f64 = linalg_shims.abs_dot_normal(gw_ref, glass_n)
    let gc_ok_i: i32 = near_f32(gc, 0.09574797004461288, 1e-6)
    lml_test_assert_true((gc_ok_i != 0) as i32, mem.literal("math check"))
    let neg_v0: rec.Vec3f = linalg_shims.vec3_make(0.25, -0.5, -0.75)
    let neg_v: rec.Vec3f = linalg_shims.vec3_normalize(neg_v0)
    let pk: i32 = linalg_shims.octahedral_encode(neg_v)
    let dec: rec.Vec3f = linalg_shims.octahedral_decode(pk)
    let od: f64 = linalg_shims.vec3_dot(neg_v, dec)
    let ok2: i32 = near_f32(od, 1.0, 9.999999747378752e-5)
    lml_test_assert_true(ok2, mem.literal("math check"))
    lml_test_end()
}

// 3. Bounds3f SIMD IntersectP
fn t_bounds3() {
    let box: usize = mem.stack(layout.BOUNDS3F_SIZE, 8)
    lml_test_begin(mem.literal("math/bounds3_intersects_ray"))
    let b0: rec.Bounds3f = linalg_shims.bounds3_empty()
    let p0: rec.Vec3f = linalg_shims.vec3_make(-1.0, -1.0, -1.0)
    let p1: rec.Vec3f = linalg_shims.vec3_make(1.0, 1.0, 1.0)
    let b1: rec.Bounds3f = linalg_shims.bounds3_union_pt(b0, p0)
    let b2: rec.Bounds3f = linalg_shims.bounds3_union_pt(b1, p1)
    codec.write_bounds3f(box, b2)
    let sa: f64 = linalg_shims.bounds3_surface_area(b2)
    let ok_sa: i32 = near_f32(sa, 24.0, 9.999999974752427e-7)
    lml_test_assert_true(ok_sa, mem.literal("math check"))
    let ro1: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, -5.0)
    let id1: rec.Vec3f = linalg_shims.vec3_make(mem.f64_from_bits(0x7ff0000000000000), mem.f64_from_bits(0x7ff0000000000000), 1.0)
    let h1: i32 = linalg_shims.bounds3_intersects_ray(box, ro1, id1, 100.0, 0)
    lml_test_assert_true(h1, mem.literal("math check"))
    let ro2: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 5.0)
    let id2: rec.Vec3f = linalg_shims.vec3_make(mem.f64_from_bits(0x7ff0000000000000), mem.f64_from_bits(0x7ff0000000000000), -1.0)
    let h2: i32 = linalg_shims.bounds3_intersects_ray(box, ro2, id2, 100.0, 4)
    lml_test_assert_true(h2, mem.literal("math check"))
    let ro3: rec.Vec3f = linalg_shims.vec3_make(2.0, 0.0, -5.0)
    let h3: i32 = linalg_shims.bounds3_intersects_ray(box, ro3, id1, 100.0, 0)
    lml_test_assert_true((h3 == 0) as i32, mem.literal("math check"))
    let ro4: rec.Vec3f = linalg_shims.vec3_make(-1.0, 0.0, -5.0)
    let h4: i32 = linalg_shims.bounds3_intersects_ray(box, ro4, id1, 100.0, 0)
    lml_test_assert_true(h4, mem.literal("math check"))
    let ro5: rec.Vec3f = linalg_shims.vec3_make(1.0, 0.0, -5.0)
    let h5: i32 = linalg_shims.bounds3_intersects_ray(box, ro5, id1, 100.0, 0)
    lml_test_assert_true(h5, mem.literal("math check"))
    let ro6: rec.Vec3f = linalg_shims.vec3_make(-1.0, 1.0, -5.0)
    let h6: i32 = linalg_shims.bounds3_intersects_ray(box, ro6, id1, mem.f64_from_bits(0x7ff0000000000000), 0)
    lml_test_assert_true(h6, mem.literal("math check"))
    let ro7: rec.Vec3f = linalg_shims.vec3_make(-2.0, 0.0, -5.0)
    let h7: i32 = linalg_shims.bounds3_intersects_ray(box, ro7, id1, mem.f64_from_bits(0x7ff0000000000000), 0)
    lml_test_assert_true((h7 == 0) as i32, mem.literal("math check"))
    lml_test_end()
}

// 4. SquareMatrix3, SquareMatrix4, Transform
fn t_matrix_xform() {
    let m3: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 8)
    let m3i: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 8)
    let m3p: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 8)
    let xf_t: usize = mem.stack(layout.TRANSFORM_SIZE, 32)
    let xf_r: usize = mem.stack(layout.TRANSFORM_SIZE, 32)
    let xf_c: usize = mem.stack(layout.TRANSFORM_SIZE, 32)
    let m4p: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    lml_test_begin(mem.literal("math/matrix_and_transform"))
    mem.store_f64(m3, 2.0)
    mem.store_f64(m3 + 8, 1.0)
    mem.store_f64(m3 + 16, 0.0)
    mem.store_f64(m3 + 24, 0.0)
    mem.store_f64(m3 + 32, 3.0)
    mem.store_f64(m3 + 40, 1.0)
    mem.store_f64(m3 + 48, 1.0)
    mem.store_f64(m3 + 56, 0.0)
    mem.store_f64(m3 + 64, 4.0)
    let inv3_ok: i32 = linalg_shims.mat3_invert(m3, m3i)
    lml_test_assert_true(inv3_ok, mem.literal("math check"))
    linalg_shims.mat3_mul(m3, m3i, m3p)
    let p00: f64 = mem.load_f64(m3p)
    let p01: f64 = mem.load_f64(m3p + 8)
    let ok1: i32 = near_f32(p00, 1.0, 9.999999974752427e-7)
    let ok2: i32 = near_f32(p01, 0.0, 9.999999974752427e-7)
    lml_test_assert_true(ok1, mem.literal("math check"))
    lml_test_assert_true(ok2, mem.literal("math check"))
    let dt: rec.Vec3f = linalg_shims.vec3_make(1.0, 2.0, 3.0)
    let ax: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    linalg_shims.xform_translate(dt, xf_t)
    linalg_shims.xform_rotate_deg(90.0, ax, xf_r)
    linalg_shims.xform_mul(xf_t, xf_r, xf_c)
    let pt: rec.Vec3f = linalg_shims.vec3_make(1.0, 0.0, 0.0)
    let xf_m: usize = xf_c + layout.TRANSFORM_MATRIX
    let pt_out: rec.Vec3f = linalg_shims.mat4_apply_point(xf_m, pt)
    let okx: i32 = near_f32(pt_out.x, 1.0, 9.999999974752427e-7)
    let oky: i32 = near_f32(pt_out.y, 3.0, 9.999999974752427e-7)
    let okz: i32 = near_f32(pt_out.z, 3.0, 9.999999974752427e-7)
    lml_test_assert_true(okx, mem.literal("math check"))
    lml_test_assert_true(oky, mem.literal("math check"))
    lml_test_assert_true(okz, mem.literal("math check"))
    linalg_shims.mat4_mul(xf_m, xf_c + layout.TRANSFORM_INVERSE, m4p)
    let pt_id: rec.Vec3f = linalg_shims.mat4_apply_point(m4p, dt)
    let okix: i32 = near_f32(pt_id.x, 1.0, 9.999999974752427e-7)
    let okiy: i32 = near_f32(pt_id.y, 2.0, 9.999999974752427e-7)
    let okiz: i32 = near_f32(pt_id.z, 3.0, 9.999999974752427e-7)
    lml_test_assert_true(okix, mem.literal("math check"))
    lml_test_assert_true(okiy, mem.literal("math check"))
    lml_test_assert_true(okiz, mem.literal("math check"))
    // The last row gives w = 3. Multiplying by a rounded reciprocal
    // changes all three coordinates by one ULP in both precisions.
    linalg_shims.mat4_identity(m4p)
    codec.write_f64x4(m4p + layout.SQUARE_MATRIX4_ROWS + 96, rec.F64x4 { x: 0.5, y: 0.0, z: 0.0, w: 0.5 })
    let proj = linalg_shims.mat4_apply_point(m4p, rec.Vec3f { x: 5.0, y: -7.0, z: 10.0 })
    let w: f64 = 3.0
    let exact = proj.x == 5.0 as f64 / w && proj.y == -7.0 as f64 / w && proj.z == 10.0 as f64 / w
    lml_test_assert_true(exact as i32, mem.literal("homogeneous point division"))
    // Only ApplyInverse groups z and translation before adding x.
    let p = rec.Vec3f { x: 1.0, y: 0.0, z: 1.0 }
    let forward = linalg_shims.mat4_apply_point(fixtures.inverse_cancellation(), p)
    let grouped = linalg_shims.mat4_apply_inverse_point(fixtures.inverse_cancellation(), p)
    lml_test_assert_true((forward.x == 0.0 && grouped.x == 1.0) as i32, mem.literal("point addition order"))
    codec.write_transform(xf_t, rec.zero_transform())
    let ny: f64 = 1.0 / 10.0
    mem.store_f64(xf_t + layout.TRANSFORM_INVERSE + layout.SQUARE_MATRIX4_ROWS, ny * -3.0)
    mem.store_f64(xf_t + layout.TRANSFORM_INVERSE + layout.SQUARE_MATRIX4_ROWS + 32, 3.0)
    mem.store_f64(xf_t + layout.TRANSFORM_INVERSE + layout.SQUARE_MATRIX4_ROWS + 8, 2.0)
    let normal: rec.Vec3f = vec.with_vec3f_1(rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }, ny)
    let rotated: rec.Vec3f = linalg_shims.xform_apply_normal(xf_t, normal)
    let zero_x: bool = rotated.x == 0.0
    lml_test_assert_true((zero_x && (rotated.y == 2.0)) as i32, mem.literal("math check"))
    linalg_shims.xform_look_at(rec.Vec3f { x: 0.0, y: 16.0, z: -25.0 }, rec.Vec3f { x: 1.0, y: 17.0, z: -24.0 }, rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 }, xf_r)
    linalg_shims.xform_look_at(rec.Vec3f { x: 0.0, y: 1.0, z: -1.5625 }, rec.Vec3f { x: 1.0, y: 2.0, z: -0.5625 }, rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 }, xf_c)
    let far_x: f64 = mem.load_f64(xf_r)
    let near_x: f64 = mem.load_f64(xf_c)
    lml_test_assert_true((far_x == near_x) as i32, mem.literal("math check"))
    lml_test_end()
}

// Compare the disk coordinates and the reconstructed height separately. A
// unit length test alone misses a switch between a positive and a zero PDF.
fn check_cosine_sample(u: f64, v: f64, x: f64, y: f64, z: f64) {
    let a: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let b: rec.Vec2f = vec.with_vec2f_1(a, v)
    let w: rec.Vec3f = sampling.sample_cosine_hemisphere(b)
    let wz: f64 = w.z
    lml_test_assert_true((w.x == x && w.y == y && wz == z) as i32, mem.literal("math check"))
    let pdf = sampling.cosine_hemisphere_pdf(wz)
    lml_test_assert_true((if z > 0.0 { pdf > 0.0 } else { pdf == 0.0 }) as i32, mem.literal("math check"))
}

fn t_cosine_reference() {
    lml_test_begin(mem.literal("math/cosine_rim"))
    check_cosine_sample(0.0068359375, 0.0, -0.6994733446402838, -0.714658687862769, 1.0536712127723509e-08)
    check_cosine_sample(0.0556640625, 0.0, -0.6426570339662269, -0.7661539901963128, 1.4901161193847656e-08)
    check_cosine_sample(0.1650390625, 0.0, -0.5022124740457109, -0.8647442575194624, 0.0)
    lml_test_end()
    lml_test_begin(mem.literal("math/cosine_floor"))
    check_cosine_sample(0.9025322794914246, 0.3911168575286865, 0.7869650709611248, -0.16974958385045055, 0.593187201370487)
    check_cosine_sample(0.14725355803966522, 0.3758810758590698, -0.6787241769771339, -0.19249337871577663, 0.7087170032793744)
    check_cosine_sample(0.3088129758834839, 0.8752809762954712, -0.2923664925179482, 0.6912778592793788, 0.6608000872600366)
    check_cosine_sample(0.6238486170768738, 0.25720757246017456, 0.18937838712957655, -0.44713362429024034, 0.8741895380964442)
    lml_test_end()
}

fn t_sampling() {
    let vals: usize = mem.stack(32, 8)
    let pc: usize = mem.stack(layout.PIECEWISE_CONSTANT1D_SIZE, 8)
    let pdf: usize = mem.stack(8, 8)
    let off: usize = mem.stack(4, 4)
    lml_test_begin(mem.literal("math/sampling_and_pc1d"))
    let ph: f64 = sampling.power_heuristic(1, 0.5, 1, 0.5)
    let ok1: i32 = near_f32(ph, 0.5, 9.999999974752427e-7)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let u: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25, y: 0.0 }, 0.75)
    let w: rec.Vec3f = sampling.sample_cosine_hemisphere(u)
    let wl: f64 = linalg_shims.vec3_len(w)
    let ok2: i32 = near_f32(wl, 1.0, 9.999999974752427e-7)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let b: rec.Vec3f = sampling.sample_uniform_triangle_barycentric(u)
    let ok3: i32 = near_f32((b.x + b.y) + b.z, 1.0, 9.999999974752427e-7)
    lml_test_assert_true(ok3, mem.literal("math check"))
    let br: rec.Vec3f = sampling.sample_uniform_triangle_barycentric(rec.Vec2f { x: 0.20000000298023224, y: 0.30000001192092896 })
    let seq_ni: i32 = near_f32(br.z, 0.6999999284744263, 1e-6)
    lml_test_assert_true((seq_ni != 0) as i32, mem.literal("math check"))
    mem.store_f64(vals, 1.0)
    mem.store_f64(vals + 8, 3.0)
    mem.store_f64(vals + 16, 0.0)
    mem.store_f64(vals + 24, 0.0)
    let iok: i32 = sampling.pc1d_init(pc, vals, 4, 0.0, 4.0)
    lml_test_assert_true(iok, mem.literal("math check"))
    let sx: f64 = sampling.pc1d_sample(pc, 0.5, pdf, off)
    let ov: i32 = mem.load_i32(off)
    lml_test_assert_eq_i64(ov as i64, 1, mem.literal("math check"))
    let ok4: i32 = near_f32(sx, 1.3333333730697632, 9.999999974752427e-7)
    lml_test_assert_true(ok4, mem.literal("math check"))
    sampling.pc1d_free(pc)
    lml_test_end()
}

// 6. Low-Discrepancy & Embedded LUTs (Primes, Sobol, PMJ02BN, BlueNoise, Morton)
fn t_lowdiscrepancy() {
    lml_test_begin(mem.literal("math/lowdiscrepancy_and_lut"))
    let ri1: f64 = sampling.radical_inverse_indexed(0, 1)
    let ri2: f64 = sampling.radical_inverse_indexed(0, 2)
    let ri3: f64 = sampling.radical_inverse_indexed(0, 3)
    let ok1: i32 = near_f32(ri1, 0.5, 0.0)
    let ok2: i32 = near_f32(ri2, 0.25, 0.0)
    let ok3: i32 = near_f32(ri3, 0.75, 0.0)
    lml_test_assert_true(ok1, mem.literal("math check"))
    lml_test_assert_true(ok2, mem.literal("math check"))
    lml_test_assert_true(ok3, mem.literal("math check"))
    let sb1: f64 = sampling.sobol_sample(1, 0, 0, 0)
    let ok4: i32 = near_f32(sb1, 0.5, 0.0)
    lml_test_assert_true(ok4, mem.literal("math check"))
    let pmj: rec.Vec2f = sampling.get_pmj02bn_sample(0, 7)
    let px: f64 = pmj.x
    let py: f64 = pmj.y
    let pmj_ok0: bool = px >= 0.0
    let pmj_ok1: bool = px < 1.0
    let pmj_ok2: bool = py >= 0.0
    let pmj_ok3: bool = py < 1.0
    let pmj_a: bool = pmj_ok0 && pmj_ok1
    lml_test_assert_true((pmj_a && (pmj_ok2 && pmj_ok3)) as i32, mem.literal("math check"))
    let exact = sampling.bluenoise_unorm_f32(0, 0, 74)
    lml_test_assert_true((exact == mem.f32_from_bits(0x3ed880d9) as f64) as i32, mem.literal("PMJ02BN blue noise"))
    let bn: f64 = sampling.bluenoise_unorm_f32(0, 13, 29)
    let bn0: bool = bn >= 0.0
    lml_test_assert_true((bn0 && (bn <= 1.0)) as i32, mem.literal("math check"))
    let m: i64 = sampling.encode_morton2(3, 5)
    lml_test_assert_eq_i64(m, 39, mem.literal("math check"))
    lml_test_end()
}

// 7. Perlin Noise & Cubic Bezier
fn t_noise_bezier() {
    let cp: usize = mem.stack(96, 8)
    let deriv: usize = mem.stack(layout.VEC3F_SIZE, 8)
    lml_test_begin(mem.literal("math/noise_and_bezier"))
    let nv: f64 = linalg_shims.perlin_noise3(1.25, -2.5, 0.75)
    let anv: f64 = ffi.fabs_f64(nv)
    lml_test_assert_true((anv <= 1.0) as i32, mem.literal("math check"))
    let edge_noise: f64 = linalg_shims.perlin_noise3(0.28125, -0.0029296875, 1.28125)
    lml_test_assert_true((edge_noise == -0.411322116717949) as i32, mem.literal("math check"))
    let c0: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 0.0)
    let c1: rec.Vec3f = linalg_shims.vec3_make(1.0, 0.0, 0.0)
    let c2: rec.Vec3f = linalg_shims.vec3_make(2.0, 0.0, 0.0)
    let c3: rec.Vec3f = linalg_shims.vec3_make(3.0, 0.0, 0.0)
    codec.write_vec3f(cp, c0)
    codec.write_vec3f(cp + layout.VEC3F_SIZE, c1)
    codec.write_vec3f(cp + 2 as usize * layout.VEC3F_SIZE, c2)
    codec.write_vec3f(cp + 3 as usize * layout.VEC3F_SIZE, c3)
    let bv: rec.Vec3f = linalg_shims.eval_cubic_bezier(cp, 0.5, deriv)
    let dv: rec.Vec3f = codec.read_vec3f(deriv)
    let ok1: i32 = near_f32(bv.x, 1.5, 9.999999974752427e-7)
    let ok2: i32 = near_f32(dv.x, 3.0, 9.999999974752427e-7)
    lml_test_assert_true(ok1, mem.literal("math check"))
    lml_test_assert_true(ok2, mem.literal("math check"))
    lml_test_end()
}

// 8. Blackbody, Named Spectra, SampledWavelengths, sRGB transfer
fn t_spectrum_basic() {
    let cnt: usize = mem.stack(4, 4)
    let is_d: usize = mem.stack(4, 4)
    lml_test_begin(mem.literal("math/spectrum_blackbody_srgb"))
    let bb: f64 = spectrum.blackbody_normalized(501.0, 5778.0)
    let ok1: i32 = near_f32(bb, 1.0, 0.009999999776482582)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let sp: usize = spectrum_data.find_named_spectrum(mem.literal("stdillum-D65"), cnt, is_d)
    lml_test_assert_true((sp != 0) as i32, mem.literal("math check"))
    let srgo_4: f32 = ffi.lml_srgb_to_linear(0.5 as f32)
    let srgo_3: f32 = ffi.lml_linear_to_srgb(srgo_4 as f64 as f32)
    let ok2: i32 = near_f32(srgo_3 as f64, 0.5, 9.999999974752427e-7)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.375)
    let xyz: rec.Vec3f = spectrum.swl_to_xyz(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, swl)
    let yy: f64 = xyz.y
    let y_pos: bool = yy > 0.5
    lml_test_assert_true((y_pos && (yy < 1.5)) as i32, mem.literal("math check"))
    lml_test_end()
}

// 9. RGBToSpectrumTable Full Spectral Integration Roundtrip (R, G, B, Gray)
fn check_rgb2spec_color(cs: usize, r: f64, g: f64, b: f64) -> i32 {
    let f5: usize = cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ
    let illum: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let tbl: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let rgb_in: rec.Vec3f = linalg_shims.vec3_make(r, g, b)
    let poly: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, rgb_in)
    var i: i64 = 0
    var sx: f64 = 0.0
    var sy: f64 = 0.0
    var sz: f64 = 0.0
    var sx_n: f64 = 0.0
    var sy_n: f64 = 0.0
    var sz_n: f64 = 0.0
    loop {
        let l0: f64 = (i + 360) as f64
        let l1: f64 = l0 + 1.0
        let l2: f64 = l0 + 2.0
        let l3: f64 = l0 + 3.0
        let v0: rec.F64x4 = rec.F64x4 { x: l0, y: 0.0, z: 0.0, w: 0.0 }
        let v1: rec.F64x4 = vec.with_f64x4_1(v0, l1)
        let v2: rec.F64x4 = vec.with_f64x4_2(v1, l2)
        let lams: rec.F64x4 = vec.with_f64x4_3(v2, l3)
        let refl: rec.F64x4 = spectrum.rgb_sigmoid_poly_sample4(poly, lams)
        let il: rec.F64x4 = codec.read_f64x4(illum + i as usize * 8)
        let cx: rec.F64x4 = codec.read_f64x4(data.spec_cie_x() + i as usize * 8)
        let cy: rec.F64x4 = codec.read_f64x4(data.spec_cie_y() + i as usize * 8)
        let cz: rec.F64x4 = codec.read_f64x4(data.spec_cie_z() + i as usize * 8)
        let ri: rec.F64x4 = vec.fmul_f64x4(refl, il)
        let px: rec.F64x4 = vec.fmul_f64x4(ri, cx)
        let py: rec.F64x4 = vec.fmul_f64x4(ri, cy)
        let pz: rec.F64x4 = vec.fmul_f64x4(ri, cz)
        let px01: f64 = px.x + px.y
        sx_n = sx + (px01 + (px.z + px.w))
        let py01: f64 = py.x + py.y
        sy_n = sy + (py01 + (py.z + py.w))
        let pz01: f64 = pz.x + pz.y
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
    let X: f64 = sx_n / 106.856895
    let Y: f64 = sy_n / 106.856895
    let xyz: rec.Vec3f = linalg_shims.vec3_make(X, Y, sz_n / 106.856895)
    let rgb_out: rec.Vec3f = linalg_shims.mat3_mul_vec3(f5, xyz)
    let okr: i32 = near_f32(rgb_out.x, r, 0.009999999776482582)
    let okg: i32 = near_f32(rgb_out.y, g, 0.009999999776482582)
    let okb: i32 = near_f32(rgb_out.z, b, 0.009999999776482582)
    return (okr & okg) & okb
}

fn check_fog_spec(cs: usize, rgb: rec.Vec3f, ref: rec.F64x4) {
    let baked: rec.F64x4 = spectrum.rgb_unbounded_bake_in_space(cs, rgb)
    let a: rec.F64x4 = spectrum.rgb_poly4_eval(baked, rec.F64x4 { x: 365.0, y: 410.0, z: 608.0, w: 710.0 })
    let b: rec.F64x4 = materials.unbounded_in_space(cs, rgb, rec.F64x4 { x: 365.0, y: 410.0, z: 608.0, w: 710.0 })
    let aa: rec.F64x4 = ffi.fabs_v4f64(vec.fsub_f64x4(a, ref))
    let aok: rec.Flagx4 = vec.ole_f64x4_to_flagx4(aa, rec.F64x4 { x: 1e-5, y: 1e-5, z: 1e-5, w: 1e-5 })
    let ba: rec.F64x4 = ffi.fabs_v4f64(vec.fsub_f64x4(b, ref))
    let bok: rec.Flagx4 = vec.ole_f64x4_to_flagx4(ba, rec.F64x4 { x: 1e-5, y: 1e-5, z: 1e-5, w: 1e-5 })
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
    check_fog_spec(cs, rec.Vec3f { x: 0.15000000596046448, y: 0.10000000149011612, z: 0.05000000074505806 }, rec.F64x4 { x: 0.027872148901224136, y: 0.03983360528945923, z: 0.13313570618629456, w: 0.16588707268238068 })
    check_fog_spec(cs, rec.Vec3f { x: 0.10000000149011612, y: 0.15000000596046448, z: 0.20000000298023224 }, rec.F64x4 { x: 0.22940830886363983, y: 0.21272604167461395, z: 0.11703114956617355, w: 0.07350074499845505 })
    lml_test_end()
}

fn check_rgb_coeffs(table: usize, rgb: rec.Vec3f, a: f64, b: f64, c: f64) {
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
    check_rgb_coeffs(table, rec.Vec3f { x: 0.6000000238418579, y: 0.6499999761581421, z: 0.699999988079071 }, 4.067304803003382e-7, -0.0015962886834243685, 1.061770000109487)
    check_rgb_coeffs(table, rec.Vec3f { x: 0.800000011920929, y: 0.20000000298023224, z: 0.10000000149011612 }, 6.999916908237647e-5, -0.06491583367697223, 13.858006565459679)
    check_rgb_coeffs(table, rec.Vec3f { x: 0.20000000298023224, y: 0.6499999761581421, z: 0.6499999761581421 }, -6.19800801178951e-5, 0.06150523377512927, -14.821171103240086)
    check_rgb_coeffs(table, rec.Vec3f { x: 0.9300000071525574, y: 0.5099999904632568, z: 0.4699999988079071 }, 6.548712855734274e-5, -0.06423288572614148, 15.600641522591417)
    lml_test_end()
}

fn t_rgb2spec() {
    lml_test_begin(mem.literal("math/rgb2spec_roundtrip"))
    rgb2spec_init.colorspace_init_builtins()
    let srgb: usize = spectrum.colorspace_srgb()
    let p3: usize = spectrum.colorspace_get_named(mem.literal("dci-p3"))
    lml_test_assert_true((p3 != 0) as i32, mem.literal("math check"))
    let ok_r: i32 = check_rgb2spec_color(srgb, 0.800000011920929, 0.20000000298023224, 0.10000000149011612)
    let ok_g: i32 = check_rgb2spec_color(srgb, 0.125, 0.75, 0.25)
    let ok_b: i32 = check_rgb2spec_color(srgb, 0.125, 0.25, 0.875)
    let ok_w: i32 = check_rgb2spec_color(srgb, 0.5, 0.5, 0.5)
    lml_test_assert_true(ok_r, mem.literal("math check"))
    lml_test_assert_true(ok_g, mem.literal("math check"))
    lml_test_assert_true(ok_b, mem.literal("math check"))
    lml_test_assert_true(ok_w, mem.literal("math check"))
    lml_test_end()
}

// 10. Scattering: Fresnel (Dielectric & Complex), Trowbridge-Reitz, HG
fn t_scattering() {
    let etap: usize = mem.stack(8, 8)
    let wt: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let wi_hg: usize = mem.stack(layout.VEC3F_SIZE, 8)
    lml_test_begin(mem.literal("math/scattering_tr_hg_ok"))
    let fr0: f64 = scattering.fresnel_dielectric(1.0, 1.5)
    let ok1: i32 = near_f32(fr0, 0.03999999910593033, 9.999999974752427e-7)
    lml_test_assert_true(ok1, mem.literal("math check"))
    let glass_r0: f64 = scattering.fresnel_dielectric(0.5463020205497742, 1.3300000429153442)
    let glass_ok0_i: i32 = near_f32(1.0 - glass_r0, 0.9519403576850891, 1e-6)
    lml_test_assert_true((glass_ok0_i != 0) as i32, mem.literal("math check"))
    let glass_r1: f64 = scattering.fresnel_dielectric(-0.7157143354415894, 1.3300000429153442)
    let glass_ok1_i: i32 = near_f32(1.0 - glass_r1, 0.8862789273262024, 1e-6)
    lml_test_assert_true((glass_ok1_i != 0) as i32, mem.literal("math check"))
    let glass_r2: f64 = scattering.fresnel_dielectric(0.4012608826160431, 1.3300000429153442)
    let glass_ok2_i: i32 = near_f32(1.0 - glass_r2, 0.9034377336502075, 1e-6)
    lml_test_assert_true((glass_ok2_i != 0) as i32, mem.literal("math check"))
    let glass_r3: f64 = scattering.fresnel_dielectric(-0.6938080787658691, 1.3300000429153442)
    let glass_ok3_i: i32 = near_f32(1.0 - glass_r3, 0.8202488422393799, 1e-6)
    lml_test_assert_true((glass_ok3_i != 0) as i32, mem.literal("math check"))
    let frc: f64 = scattering.fresnel_complex(1.0, 0.20000000298023224, 3.0)
    let c_hi: bool = frc > 0.800000011920929
    lml_test_assert_true((c_hi && (frc <= 1.0)) as i32, mem.literal("math check"))
    let metal: rec.F64x4 = scattering.fresnel_complex4(0.92144775390625, rec.F64x4 { x: 1.0, y: 0.125, z: 0.25, w: 1.5 }, rec.F64x4 { x: 0.000244140625, y: 4.0, z: 6.103515625e-5, w: 0.0 })
    let weak: f64 = metal.z
    let frs: f64 = scattering.fresnel_complex(0.92144775390625, 0.25, 6.103515625e-5)
    let weak_ok: i32 = near_f32(weak, 0.9996523857116699, 1.9999999949504854e-6)
    let same: i32 = near_f32(frs, 0.9996523857116699, 1.9999999949504854e-6)
    let matched_ok: i32 = near_f32(metal.x, 1.5372041417549553e-8, 2.842170943040401e-14)
    lml_test_assert_true(weak_ok, mem.literal("math check"))
    lml_test_assert_true(same, mem.literal("math check"))
    lml_test_assert_true(matched_ok, mem.literal("math check"))
    let s0: f64 = scattering.fresnel_complex(0.92144775390625, 1.0, 0.000244140625)
    let s1: f64 = scattering.fresnel_complex(0.92144775390625, 0.125, 4.0)
    let s3: f64 = scattering.fresnel_complex(0.92144775390625, 1.5, 0.0)
    let fc_eq0: bool = metal.x == s0
    let fc_eq1: bool = metal.y == s1
    let fc_eq2: bool = weak == frs
    let fc_eq3: bool = metal.w == s3
    let fc_a: bool = fc_eq0 && fc_eq1
    lml_test_assert_true((fc_a && (fc_eq2 && fc_eq3)) as i32, mem.literal("math check"))
    let ev4: rec.F64x4 = spectrum.fast_exp4(rec.F64x4 { x: -100.0, y: -1.5, z: 0.0, w: 4.25 })
    let es0: f64 = spectrum.fast_exp(-100.0)
    let es1: f64 = spectrum.fast_exp(-1.5)
    let es2: f64 = spectrum.fast_exp(0.0)
    let es3: f64 = spectrum.fast_exp(4.25)
    lml_test_assert_true((ev4.x == es0 && mem.f64_bits(es0) == 0x36ea8c1f14e2af5d) as i32, mem.literal("FastExp"))
    lml_test_assert_true((ev4.y == es1 && mem.f64_bits(es1) == 0x3fcc8f87724b5c1d) as i32, mem.literal("FastExp"))
    lml_test_assert_true((ev4.z == es2 && mem.f64_bits(es2) == 0x3ff0000000000000) as i32, mem.literal("FastExp"))
    lml_test_assert_true((ev4.w == es3 && mem.f64_bits(es3) == 0x405186bf136d679d) as i32, mem.literal("FastExp"))
    let bb4: rec.F64x4 = spectrum.blackbody_normalized4(rec.F64x4 { x: 400.0, y: 550.0, z: 650.0, w: 760.0 }, 2800.0)
    let bbs0: f64 = spectrum.blackbody_normalized(400.0, 2800.0)
    let bbs1: f64 = spectrum.blackbody_normalized(550.0, 2800.0)
    let bbs2: f64 = spectrum.blackbody_normalized(650.0, 2800.0)
    let bbs3: f64 = spectrum.blackbody_normalized(760.0, 2800.0)
    let bok0: i32 = near_f32(bb4.x, bbs0, 9.999999974752427e-7)
    let bok1: i32 = near_f32(bb4.y, bbs1, 9.999999974752427e-7)
    let bok2: i32 = near_f32(bb4.z, bbs2, 9.999999974752427e-7)
    let bok3: i32 = near_f32(bb4.w, bbs3, 9.999999974752427e-7)
    lml_test_assert_true(bok0, mem.literal("math check"))
    lml_test_assert_true(bok1, mem.literal("math check"))
    lml_test_assert_true(bok2, mem.literal("math check"))
    lml_test_assert_true(bok3, mem.literal("math check"))
    let wi: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let n: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let rok: i32 = scattering.refract(wi, n, 1.5, etap, wt)
    lml_test_assert_true(rok, mem.literal("math check"))
    let wtv: rec.Vec3f = codec.read_vec3f(wt)
    let ok2: i32 = near_f32(wtv.z, -1.0, 9.999999974752427e-7)
    lml_test_assert_true(ok2, mem.literal("math check"))
    let rwi: rec.Vec3f = linalg_shims.vec3_make(-0.4584634006023407, 0.8257392048835754, -0.3285819888114929)
    let rn: rec.Vec3f = linalg_shims.vec3_make(0.5806962251663208, 0.5744717717170715, 0.5768657922744751)
    let rok2: i32 = scattering.refract(rwi, rn, 1.5, etap, wt)
    lml_test_assert_true(rok2, mem.literal("math check"))
    let wtv2: rec.Vec3f = codec.read_vec3f(wt)
    let wt2x: f64 = wtv2.x
    let wt2y: f64 = wtv2.y
    let wt2z: f64 = wtv2.z
    let etap2: f64 = mem.load_f64(etap)
    let e2_eq: bool = etap2 == 1.5
    let x2_rf: f32 = mem.f32_from_bits(-1107961050 as u32)
    let y2_rf: f32 = mem.f32_from_bits(-1082606586 as u32)
    let z2_rf: f32 = mem.f32_from_bits(-1102006296 as u32)
    let x2_ni: i32 = near_f32(wt2x, x2_rf as f64, 1e-6)
    let y2_ni: i32 = near_f32(wt2y, y2_rf as f64, 1e-6)
    let z2_ni: i32 = near_f32(wt2z, z2_rf as f64, 1e-6)
    let x2_eq: bool = x2_ni != 0
    let y2_eq: bool = y2_ni != 0
    let z2_eq: bool = z2_ni != 0
    lml_test_assert_true(e2_eq as i32, mem.literal("math check"))
    lml_test_assert_true(x2_eq as i32, mem.literal("math check"))
    lml_test_assert_true(y2_eq as i32, mem.literal("math check"))
    lml_test_assert_true(z2_eq as i32, mem.literal("math check"))
    let wide: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(rec.TrowbridgeReitz { alpha_x: 2.0, alpha_y: 0.0 }, 0.5)
    let wide_wo: rec.Vec3f = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let wide_wm: rec.Vec3f = scattering.tr_sample_wm(wide, wide_wo, rec.Vec2f { x: 0.25, y: 0.0 })
    let wide_d: f64 = scattering.tr_d(wide, wide_wm)
    let wide_pdf: f64 = scattering.tr_d_wm(wide, wide_wo, wide_wm)
    let wide_x_ok: i32 = near_f32(wide_wm.x, 0.7559289932250977, 9.999999974752427e-7)
    lml_test_assert_true(wide_x_ok, mem.literal("math check"))
    let wide_z_ok: i32 = near_f32(wide_wm.z, 0.6546536684036255, 9.999999974752427e-7)
    lml_test_assert_true(wide_z_ok, mem.literal("math check"))
    let wide_d_ok: i32 = near_f32(wide_d, 0.974824070930481, 9.999999974752427e-7)
    lml_test_assert_true(wide_d_ok, mem.literal("math check"))
    let wide_pdf_ok: i32 = near_f32(wide_pdf, 0.6381721496582031, 9.999999974752427e-7)
    lml_test_assert_true(wide_pdf_ok, mem.literal("math check"))
    let tr0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: 0.25, alpha_y: 0.0 }
    let tr: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(tr0, 0.5)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.5, 0.0, 0.5)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let u: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.375, y: 0.0 }, 0.625)
    let wm: rec.Vec3f = scattering.tr_sample_wm(tr, wo, u)
    let wml: f64 = linalg_shims.vec3_len(wm)
    let ok3: i32 = near_f32(wml, 1.0, 9.999999974752427e-7)
    lml_test_assert_true(ok3, mem.literal("math check"))
    lml_test_assert_true((wm.z > 0.0) as i32, mem.literal("math check"))
    let ok_0_0: i32 = near_f32(wm.x, 0.20484986901283264, 9.999999974752427e-7)
    lml_test_assert_true(ok_0_0, mem.literal("math check"))
    let ok_0_1: i32 = near_f32(wm.y, -0.29812607169151306, 9.999999974752427e-7)
    lml_test_assert_true(ok_0_1, mem.literal("math check"))
    let ok_0_2: i32 = near_f32(wm.z, 0.9322860240936279, 9.999999974752427e-7)
    lml_test_assert_true(ok_0_2, mem.literal("math check"))
    let narrow: f64 = scattering.tr_d(rec.TrowbridgeReitz { alpha_x: 9.999999747378752e-5, alpha_y: 0.44999998807907104 }, rec.Vec3f { x: 0.00019999999494757503, y: 0.0, z: 1.0 })
    let pole: i32 = near_f32(narrow, 7073.55322265625, 0.0010000000474974513)
    lml_test_assert_true(pole, mem.literal("math check"))
    let view1: rec.Vec3f = linalg_shims.vec3_normalize(rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 })
    let ggx1: rec.Vec3f = scattering.tr_sample_wm(tr, view1, u)
    let ok_1_0: i32 = near_f32(ggx1.x, -0.13093070685863495, 9.999999974752427e-7)
    lml_test_assert_true(ok_1_0, mem.literal("math check"))
    let ok_1_1: i32 = near_f32(ggx1.y, -0.26186150312423706, 9.999999974752427e-7)
    lml_test_assert_true(ok_1_1, mem.literal("math check"))
    let ok_1_2: i32 = near_f32(ggx1.z, 0.9561828970909119, 9.999999974752427e-7)
    lml_test_assert_true(ok_1_2, mem.literal("math check"))
    let view2: rec.Vec3f = linalg_shims.vec3_normalize(rec.Vec3f { x: 1.0, y: 0.0, z: -0.25 })
    let ggx2: rec.Vec3f = scattering.tr_sample_wm(tr, view2, u)
    let ok_2_0: i32 = near_f32(ggx2.x, -0.36670422554016113, 9.999999974752427e-7)
    lml_test_assert_true(ok_2_0, mem.literal("math check"))
    let ok_2_1: i32 = near_f32(ggx2.y, 0.4056697189807892, 9.999999974752427e-7)
    lml_test_assert_true(ok_2_1, mem.literal("math check"))
    let ok_2_2: i32 = near_f32(ggx2.z, 0.8372336030006409, 9.999999974752427e-7)
    lml_test_assert_true(ok_2_2, mem.literal("math check"))
    let view3: rec.Vec3f = linalg_shims.vec3_normalize(rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 })
    let ggx3: rec.Vec3f = scattering.tr_sample_wm(tr, view3, u)
    let ok_3_0: i32 = near_f32(ggx3.x, 0.5636086463928223, 9.999999974752427e-7)
    lml_test_assert_true(ok_3_0, mem.literal("math check"))
    let ok_3_1: i32 = near_f32(ggx3.y, -0.5607536435127258, 9.999999974752427e-7)
    lml_test_assert_true(ok_3_1, mem.literal("math check"))
    let ok_3_2: i32 = near_f32(ggx3.z, 0.6065481901168823, 9.999999974752427e-7)
    lml_test_assert_true(ok_3_2, mem.literal("math check"))
    let hgp: f64 = scattering.hg_p(0.5, 0.0)
    let ok4: i32 = near_f32(hgp, 0.07957747154594767, 9.999999974752427e-7)
    lml_test_assert_true(ok4, mem.literal("math check"))
    scattering.hg_sample(wo, 0.5, u, wi_hg)
    let hgl: rec.Vec3f = codec.read_vec3f(wi_hg)
    let hglen: f64 = linalg_shims.vec3_len(hgl)
    let ok5: i32 = near_f32(hglen, 1.0, 9.999999974752427e-7)
    lml_test_assert_true(ok5, mem.literal("math check"))
    lml_test_end()
}

// 11. Domain 2 Regression Tests: NaN Clamp, Quadratic, Interval, PC1D, Matrix, Bounds3, Noise
fn t_edge_nan_mat_bounds() {
    let t0: usize = mem.stack(8, 8)
    let t1: usize = mem.stack(8, 8)
    let arr: usize = mem.stack(16, 8)
    let pc: usize = mem.stack(layout.PIECEWISE_CONSTANT1D_SIZE, 8)
    let m3: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 8)
    let m3i: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 8)
    let m4: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    let m4i: usize = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    let box: usize = mem.stack(layout.BOUNDS3F_SIZE, 8)
    lml_test_begin(mem.literal("math/edge_nan_clamp_mat_quad"))
    let cl_nan1: f64 = float_bits.clampf(mem.f64_from_bits(0x7ff8000000000000), 0.0, 1.0)
    let ok_cl1: i32 = near_f32(cl_nan1, 0.0, 0.0)
    lml_test_assert_true(ok_cl1, mem.literal("math check"))
    let cl_nan2: f64 = float_bits.clampf(mem.f64_from_bits(0x7ff8000000000000), -2.0, 5.0)
    let ok_cl2: i32 = near_f32(cl_nan2, -2.0, 0.0)
    lml_test_assert_true(ok_cl2, mem.literal("math check"))
    let qn1: i32 = float_bits.quadratic(mem.f64_from_bits(0x7ff8000000000000), 1.0, 1.0, t0, t1)
    let qn2: i32 = float_bits.quadratic(1.0, mem.f64_from_bits(0x7ff8000000000000), 1.0, t0, t1)
    let qn_ok0: bool = qn1 == 0
    lml_test_assert_true((qn_ok0 && (qn2 == 0)) as i32, mem.literal("math check"))
    mem.store_f64(arr, 1.0)
    let fi0: i32 = float_bits.find_interval_f32(arr, 0, 0.5)
    let fi1: i32 = float_bits.find_interval_f32(arr, 1, 0.5)
    let fi2: i32 = float_bits.find_interval_f32(0, 4, 0.5)
    let fio0: bool = fi0 == 0
    let fio1: bool = fi1 == 0
    let fio2: bool = fi2 == 0
    lml_test_assert_true(((fio0 && fio1) && fio2) as i32, mem.literal("math check"))
    let pc0: i32 = sampling.pc1d_init(pc, arr, 0, 0.0, 1.0)
    let pcn: i32 = sampling.pc1d_init(pc, arr, -3, 0.0, 1.0)
    let pco0: bool = pc0 == 0
    lml_test_assert_true((pco0 && (pcn == 0)) as i32, mem.literal("math check"))
    mem.fill(m3, 0, 36 as usize)
    let m3s: i32 = linalg_shims.mat3_invert(m3, m3i)
    mem.store_f64(m3, mem.f64_from_bits(0x7ff8000000000000))
    mem.store_f64(m3 + 32, 1.0)
    mem.store_f64(m3 + 64, 1.0)
    let m3n: i32 = linalg_shims.mat3_invert(m3, m3i)
    mem.fill(m4, 0, 64 as usize)
    let m4s: i32 = linalg_shims.mat4_invert(m4, m4i)
    let m4_r0: usize = m4 + layout.SQUARE_MATRIX4_ROWS
    let m4_r1: usize = m4 + layout.SQUARE_MATRIX4_ROWS + 32
    let m4_r2: usize = m4 + layout.SQUARE_MATRIX4_ROWS + 64
    let m4_r3: usize = m4 + layout.SQUARE_MATRIX4_ROWS + 96
    codec.write_f64x4(m4_r0, rec.F64x4 { x: mem.f64_from_bits(0x7ff8000000000000), y: 0.0, z: 0.0, w: 0.0 })
    codec.write_f64x4(m4_r1, rec.F64x4 { x: 0.0, y: 1.0, z: 0.0, w: 0.0 })
    codec.write_f64x4(m4_r2, rec.F64x4 { x: 0.0, y: 0.0, z: 1.0, w: 0.0 })
    codec.write_f64x4(m4_r3, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 1.0 })
    let m4n: i32 = linalg_shims.mat4_invert(m4, m4i)
    codec.write_f64x4(m4_r0, rec.F64x4 { x: 0.029999999329447746, y: 0.0, z: 0.0, w: 0.0 })
    codec.write_f64x4(m4_r1, rec.F64x4 { x: 0.0, y: 0.029999999329447746, z: 0.0, w: 0.0 })
    codec.write_f64x4(m4_r2, rec.F64x4 { x: 0.0, y: 0.0, z: 0.029999999329447746, w: 0.0 })
    codec.write_f64x4(m4_r3, rec.F64x4 { x: 1234.0, y: -123.0, z: 81.0, w: 1.0 })
    codec.write_square_matrix4(m4i, rec.zero_square_matrix4())
    let affine_ok: i32 = linalg_shims.mat4_invert(m4, m4i)
    lml_test_assert_true(affine_ok, mem.literal("math check"))
    let tx: f64 = mem.load_f64(m4i + 96)
    let error_x: f64 = ffi.fabs_f64((tx * 0.029999999329447746) + 1234.0)
    lml_test_assert_true((error_x < 0.000244140625) as i32, mem.literal("math check"))
    codec.write_f64x4(m4_r0, rec.F64x4 { x: 0.75, y: 0.0, z: 0.5, w: 0.0 })
    codec.write_f64x4(m4_r1, rec.F64x4 { x: 0.0, y: 1.0, z: 0.0, w: 0.0 })
    codec.write_f64x4(m4_r2, rec.F64x4 { x: -0.5, y: 0.0, z: 0.75, w: 0.0 })
    codec.write_f64x4(m4_r3, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 1.0 })
    let near_valid: i32 = linalg_shims.mat4_invert(m4, m4i)
    lml_test_assert_true(near_valid, mem.literal("math check"))
    let near_basis: f64 = mem.load_f64(m4i)
    codec.write_f64x4(m4_r1, rec.F64x4 { x: 0.0, y: 1.0, z: 0.0, w: 1.0 })
    codec.write_f64x4(m4_r2, rec.F64x4 { x: -0.5, y: 0.0, z: 0.75, w: 128.0 })
    let far_valid: i32 = linalg_shims.mat4_invert(m4, m4i)
    lml_test_assert_true(far_valid, mem.literal("math check"))
    let far_basis: f64 = mem.load_f64(m4i)
    lml_test_assert_true((near_basis == far_basis) as i32, mem.literal("math check"))
    let mo0: bool = m3s == 0
    let mo1: bool = m3n == 0
    let mo2: bool = m4s == 0
    let mo3: bool = m4n == 0
    let mo01: bool = mo0 && mo1
    lml_test_assert_true((mo01 && (mo2 && mo3)) as i32, mem.literal("math check"))
    let b_lo: rec.Vec3f = linalg_shims.vec3_make(-1.0, -1.0, -1.0)
    let b_hi: rec.Vec3f = linalg_shims.vec3_make(1.0, 1.0, 1.0)
    let bx0: rec.Bounds3f = rec.Bounds3f { lo: b_lo, hi: rec.zero_vec3f() }
    let bx1: rec.Bounds3f = vec.with_bounds3f_1(bx0, b_hi)
    codec.write_bounds3f(box, bx1)
    let ro_ok: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, -5.0)
    let ro_nan: rec.Vec3f = linalg_shims.vec3_make(mem.f64_from_bits(0x7ff8000000000000), 0.0, -5.0)
    let id_ok: rec.Vec3f = linalg_shims.vec3_make(1.0, 1.0, 1.0)
    let id_nan: rec.Vec3f = linalg_shims.vec3_make(1.0, mem.f64_from_bits(0x7ff8000000000000), 1.0)
    let bn_h1: i32 = linalg_shims.bounds3_intersects_ray(box, ro_nan, id_ok, 100.0, 0)
    let bn_h2: i32 = linalg_shims.bounds3_intersects_ray(box, ro_ok, id_nan, 100.0, 0)
    let bn_h3: i32 = linalg_shims.bounds3_intersects_ray(box, ro_ok, id_ok, mem.f64_from_bits(0x7ff8000000000000), 0)
    let bh1: bool = bn_h1 == 0
    let bh2: bool = bn_h2 == 0
    let bh3: bool = bn_h3 == 0
    lml_test_assert_true(((bh1 && bh2) && bh3) as i32, mem.literal("math check"))
    let nn1: f64 = linalg_shims.perlin_noise3(mem.f64_from_bits(0x7ff8000000000000), 0.0, 0.0)
    let nn2: f64 = linalg_shims.perlin_noise3(mem.f64_from_bits(0x7ff0000000000000), 0.0, 0.0)
    let nn3: f64 = linalg_shims.perlin_noise3(7.378697629483821e19, 0.0, 0.0)
    let n_ok1: i32 = near_f32(nn1, 0.0, 0.0)
    let n_ok2: i32 = near_f32(nn2, 0.0, 0.0)
    let n_ok3: i32 = near_f32(nn3, 0.0, 0.0)
    lml_test_assert_true(n_ok1, mem.literal("math check"))
    lml_test_assert_true(n_ok2, mem.literal("math check"))
    lml_test_assert_true(n_ok3, mem.literal("math check"))
    lml_test_end()
}

fn check_hg(g: f64, u: f64, v: f64, x: f64, y: f64, z: f64, pdf: f64) {
    let out: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let s0: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let s: rec.Vec2f = vec.with_vec2f_1(s0, v)
    let p: f64 = scattering.hg_sample(rec.Vec3f { x: 0.36000001430511475, y: 0.47999998927116394, z: 0.800000011920929 }, g, s, out)
    let wi: rec.Vec3f = codec.read_vec3f(out)
    let cxi: i32 = near_f32(wi.x, x, 1e-5)
    let cyi: i32 = near_f32(wi.y, y, 1e-5)
    let czi: i32 = near_f32(wi.z, z, 1e-5)
    let cpi: i32 = near_f32(p, pdf, 1e-5)
    let cx: bool = cxi != 0
    let cy: bool = cyi != 0
    let cz: bool = czi != 0
    let cp: bool = cpi != 0
    lml_test_assert_true(((cx && cy) && cz) as i32, mem.literal("math check"))
    lml_test_assert_true(cp as i32, mem.literal("math check"))
}

fn t_hg_samples() {
    lml_test_begin(mem.literal("math/phase_samples"))
    check_hg(0.0, 0.934499979019165, 0.3199999928474426, -0.5513328313827515, -0.006483316421508789, -0.8342601656913757, 0.07957747154594767)
    check_hg(0.0, 0.125, 0.5625, -0.2727907598018646, 0.19794276356697083, 0.9414902329444885, 0.07957747154594767)
    check_hg(0.001, 0.0, 0.10000000149011612, 0.36, 0.48, 0.8, 0.0793391364623406)
    check_hg(0.0010000000474974513, 0.0, 0.10000000149011612, -0.36000001430511475, -0.47999998927116394, -0.800000011920929, 0.07981660217046738)
    check_hg(0.6499999761581421, 0.934499979019165, 0.3199999928474426, -0.37152010202407837, 0.9262950420379639, -0.06285208463668823, 0.019660886377096176)
    check_hg(-0.699999988079071, 0.125, 0.5625, -0.7097543478012085, -0.12218227237462997, 0.6937723755836487, 0.0327891930937767)
    check_hg(0.9900000095367432, 1.0, 0.10000000149011612, 0.36, 0.48, 0.8, 0.00020094827050343156)
    check_hg(-0.9900000095367432, 0.0, 0.10000000149011612, -0.36, -0.48, -0.8, 0.00020094827050343156)
    lml_test_end()
}

fn t_edge_ld_hg_spec() {
    let wi_hg: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let pw1: usize = mem.stack(16, 8)
    let pw_dup: usize = mem.stack(32, 8)
    lml_test_begin(mem.literal("math/edge_ld_hg_spec_heurist"))
    let ri_w: f64 = sampling.radical_inverse_indexed(1000, 1)
    let ok_riw: i32 = near_f32(ri_w, 0.5, 0.0)
    lml_test_assert_true(ok_riw, mem.literal("math check"))
    let ri_neg: f64 = sampling.radical_inverse_indexed(-1, 7)
    let ri_big: f64 = sampling.radical_inverse_indexed(999, -1)
    let rnb0: bool = ri_neg >= 0.0
    let rnb1: bool = ri_neg < 1.0
    let rbb0: bool = ri_big >= 0.0
    let rbb1: bool = ri_big < 1.0
    let rn_ok: bool = rnb0 && rnb1
    lml_test_assert_true((rn_ok && (rbb0 && rbb1)) as i32, mem.literal("math check"))
    let sb_w: f64 = sampling.sobol_sample(1, 1024, 0, 0)
    let sb_m0: f64 = sampling.sobol_sample(4503599627370496, 0, 0, 0)
    let sb_m1: f64 = sampling.sobol_sample(4503599627370497, 0, 0, 0)
    let ok_sbw: i32 = near_f32(sb_w, 0.5, 0.0)
    let ok_sbm0: i32 = near_f32(sb_m0, 0.0, 0.0)
    let ok_sbm1: i32 = near_f32(sb_m1, 0.5, 0.0)
    lml_test_assert_true(ok_sbw, mem.literal("math check"))
    lml_test_assert_true(ok_sbm0, mem.literal("math check"))
    lml_test_assert_true(ok_sbm1, mem.literal("math check"))
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.25, -0.5, 0.75)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let u: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.75, y: 0.0 }, 0.25)
    let pdf_p: f64 = scattering.hg_sample(wo, 0.800000011920929, u, wi_hg)
    let wi_p: rec.Vec3f = codec.read_vec3f(wi_hg)
    let ct_p: f64 = linalg_shims.vec3_dot(wo, wi_p)
    let ref_p: f64 = scattering.hg_p(ct_p, 0.800000011920929)
    let ok_hgp: i32 = near_f32(pdf_p, ref_p, 7.62939453125e-6)
    lml_test_assert_true(ok_hgp, mem.literal("math check"))
    let pdf_n: f64 = scattering.hg_sample(wo, -0.800000011920929, u, wi_hg)
    let wi_n: rec.Vec3f = codec.read_vec3f(wi_hg)
    let ct_n: f64 = linalg_shims.vec3_dot(wo, wi_n)
    let ref_n: f64 = scattering.hg_p(ct_n, -0.800000011920929)
    let ok_hgn: i32 = near_f32(pdf_n, ref_n, 7.62939453125e-6)
    lml_test_assert_true(ok_hgn, mem.literal("math check"))
    let pdf_p1: f64 = scattering.hg_sample(wo, 1.0, u, wi_hg)
    let pdf_m1: f64 = scattering.hg_sample(wo, -1.0, u, wi_hg)
    let hp1_ok0: bool = pdf_p1 > 0.0
    let hp1_ok1: bool = pdf_p1 < mem.f64_from_bits(0x7ff0000000000000)
    let hm1_ok0: bool = pdf_m1 > 0.0
    let hm1_ok1: bool = pdf_m1 < mem.f64_from_bits(0x7ff0000000000000)
    let h1a: bool = hp1_ok0 && hp1_ok1
    lml_test_assert_true((h1a && (hm1_ok0 && hm1_ok1)) as i32, mem.literal("math check"))
    mem.store_f64(pw1, 550.0)
    mem.store_f64(pw1 + 8, 2.5)
    let pl_hit: f64 = spectrum.piecewise_linear_eval(pw1, 2, 550.0)
    let pl_miss: f64 = spectrum.piecewise_linear_eval(pw1, 2, 500.0)
    let pl_zero: f64 = spectrum.piecewise_linear_eval(pw1, 0, 550.0)
    let pl_nan: f64 = spectrum.piecewise_linear_eval(pw1, 2, mem.f64_from_bits(0x7ff8000000000000))
    let ok_plh: i32 = near_f32(pl_hit, 2.5, 0.0)
    let ok_plm: i32 = near_f32(pl_miss, 0.0, 0.0)
    let ok_plz: i32 = near_f32(pl_zero, 0.0, 0.0)
    let ok_pln: i32 = near_f32(pl_nan, 0.0, 0.0)
    lml_test_assert_true(ok_plh, mem.literal("math check"))
    lml_test_assert_true(ok_plm, mem.literal("math check"))
    lml_test_assert_true(ok_plz, mem.literal("math check"))
    lml_test_assert_true(ok_pln, mem.literal("math check"))
    mem.store_f64(pw_dup, 500.0)
    mem.store_f64(pw_dup + 8, 2.0)
    mem.store_f64(pw_dup + 16, 500.0)
    mem.store_f64(pw_dup + 24, 4.0)
    let pl_dup: f64 = spectrum.piecewise_linear_eval(pw_dup, 4, 500.0)
    let ok_pld: i32 = near_f32(pl_dup, 2.0, 0.0)
    lml_test_assert_true(ok_pld, mem.literal("math check"))
    let srgb: usize = spectrum.colorspace_srgb()
    let tbl: usize = mem.load_usize(srgb + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let c_neg: rec.Vec3f = linalg_shims.vec3_make(-0.5, -1.0, 0.25)
    let c_hi: rec.Vec3f = linalg_shims.vec3_make(2.0, 1.5, 0.5)
    let c_z: rec.Vec3f = linalg_shims.vec3_make(0.0, 0.0, 0.0)
    let c_o: rec.Vec3f = linalg_shims.vec3_make(1.0, 1.0, 1.0)
    let p_neg: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_neg)
    let p_hi: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_hi)
    let p_z: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_z)
    let p_o: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(tbl, c_o)
    let lams: rec.F64x4 = vec.with_f64x4_3(rec.F64x4 { x: 450.0, y: 520.0, z: 600.0, w: 680.0 }, 680.0)
    let s_neg: rec.F64x4 = spectrum.rgb_sigmoid_poly_sample4(p_neg, lams)
    let s_hi: rec.F64x4 = spectrum.rgb_sigmoid_poly_sample4(p_hi, lams)
    let s_z: rec.F64x4 = spectrum.rgb_sigmoid_poly_sample4(p_z, lams)
    let s_o: rec.F64x4 = spectrum.rgb_sigmoid_poly_sample4(p_o, lams)
    let sn0: f64 = s_neg.x
    let sh0: f64 = s_hi.x
    let ok_sn: bool = sn0 >= 0.0
    let ok_sn2: bool = sn0 <= 1.0
    let ok_sh: bool = sh0 >= 0.0
    let ok_sh2: bool = sh0 <= 1.0
    let ok_sz: i32 = near_f32(s_z.x, 0.0, 9.999999974752427e-7)
    let ok_so: i32 = near_f32(s_o.x, 1.0, 9.999999974752427e-7)
    let rg_a: bool = ok_sn && ok_sn2
    lml_test_assert_true((rg_a && (ok_sh && ok_sh2)) as i32, mem.literal("math check"))
    lml_test_assert_true(ok_sz, mem.literal("math check"))
    lml_test_assert_true(ok_so, mem.literal("math check"))
    let bh0: f64 = sampling.balance_heuristic(1, 0.0, 1, 0.0)
    let bh_inf: f64 = sampling.balance_heuristic(1, mem.f64_from_bits(0x7ff0000000000000), 1, 1.0)
    let ph0: f64 = sampling.power_heuristic(1, 0.0, 1, 0.0)
    let ph_num: f64 = sampling.power_heuristic(1, 1.8446744073709552e19, 1, 1.0)
    let ph_den: f64 = sampling.power_heuristic(1, 1.0, 1, 1.8446744073709552e19)
    let ph_big: f64 = sampling.power_heuristic(1, 7.378697629483821e19, 1, 7.378697629483821e19)
    let ph_inf: f64 = sampling.power_heuristic(1, mem.f64_from_bits(0x7ff0000000000000), 1, 1.0)
    let uc1: f64 = sampling.uniform_cone_pdf(1.0)
    let bb0: f64 = spectrum.blackbody(0.0, 5000.0)
    let ok_bh0: i32 = near_f32(bh0, 0.0, 0.0)
    let ok_bhi: i32 = near_f32(bh_inf, 1.0, 0.0)
    let ok_ph0: i32 = near_f32(ph0, 0.0, 0.0)
    let num_ok: i32 = near_f32(ph_num, 1.0, 0.0)
    let den_ok: i32 = near_f32(ph_den, 0.0, 1e-30)
    lml_test_assert_true(num_ok, mem.literal("math check"))
    lml_test_assert_true(den_ok, mem.literal("math check"))
    let ok_phb: i32 = near_f32(ph_big, 0.5, 1e-12)
    let ok_phi: i32 = near_f32(ph_inf, 1.0, 0.0)
    let ok_uc1: i32 = near_f32(uc1, 0.0, 0.0)
    let ok_bb0: i32 = near_f32(bb0, 0.0, 0.0)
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
    let zeros: usize = mem.stack(32, 8)
    let edge: usize = mem.stack(32, 8)
    let nonz: usize = mem.stack(32, 8)
    lml_test_begin(mem.literal("math/linear_bilinear_zero_wt"))
    let lp0: f64 = sampling.linear_pdf(0.25, 0.0, 0.0)
    let sl0: f64 = sampling.sample_linear(0.25, 0.0, 0.0)
    let il0: f64 = sampling.invert_linear_sample(0.25, 0.0, 0.0)
    let sl_z: f64 = sampling.sample_linear(0.0, 0.0, 0.0)
    let sl_1: f64 = sampling.sample_linear(1.0, 0.0, 0.0)
    let ok_lp0: i32 = near_f32(lp0, 1.0, 0.0)
    let ok_sl0: i32 = near_f32(sl0, 0.25, 9.999999974752427e-7)
    let ok_il0: i32 = near_f32(il0, 0.25, 9.999999974752427e-7)
    let ok_slz: i32 = near_f32(sl_z, 0.0, 0.0)
    let ok_sl1: i32 = near_f32(sl_1, 0.9999999999999999, 0.0)
    lml_test_assert_true(ok_lp0, mem.literal("math check"))
    lml_test_assert_true(ok_sl0, mem.literal("math check"))
    lml_test_assert_true(ok_il0, mem.literal("math check"))
    lml_test_assert_true(ok_slz, mem.literal("math check"))
    lml_test_assert_true(ok_sl1, mem.literal("math check"))
    mem.store_f64(zeros, 0.0)
    mem.store_f64(zeros + 8, 0.0)
    mem.store_f64(zeros + 16, 0.0)
    mem.store_f64(zeros + 24, 0.0)
    let pz0: rec.Vec2f = sampling.sample_bilinear(rec.zero_vec2f(), zeros)
    let bpz0: f64 = sampling.bilinear_pdf(pz0, zeros)
    let upz0: rec.Vec2f = sampling.invert_bilinear_sample(pz0, zeros)
    let ok_z0a: i32 = near_f32(pz0.x, 0.0, 0.0)
    let ok_z0b: i32 = near_f32(pz0.y, 0.0, 0.0)
    let ok_z0c: i32 = near_f32(bpz0, 1.0, 0.0)
    let ok_z0d: i32 = near_f32(upz0.x, 0.0, 0.0)
    let ok_z0e: i32 = near_f32(upz0.y, 0.0, 0.0)
    lml_test_assert_true(ok_z0a, mem.literal("math check"))
    lml_test_assert_true(ok_z0b, mem.literal("math check"))
    lml_test_assert_true(ok_z0c, mem.literal("math check"))
    lml_test_assert_true(ok_z0d, mem.literal("math check"))
    lml_test_assert_true(ok_z0e, mem.literal("math check"))
    let u37_0: rec.Vec2f = rec.Vec2f { x: 0.30000001192092896, y: 0.0 }
    let u37: rec.Vec2f = vec.with_vec2f_1(u37_0, 0.699999988079071)
    let pz1: rec.Vec2f = sampling.sample_bilinear(u37, zeros)
    let bpz1: f64 = sampling.bilinear_pdf(pz1, zeros)
    let upz1: rec.Vec2f = sampling.invert_bilinear_sample(pz1, zeros)
    let ok_z1a: i32 = near_f32(pz1.x, 0.30000001192092896, 9.999999974752427e-7)
    let ok_z1b: i32 = near_f32(pz1.y, 0.699999988079071, 9.999999974752427e-7)
    let ok_z1c: i32 = near_f32(bpz1, 1.0, 0.0)
    let ok_z1d: i32 = near_f32(upz1.x, 0.30000001192092896, 9.999999974752427e-7)
    let ok_z1e: i32 = near_f32(upz1.y, 0.699999988079071, 9.999999974752427e-7)
    lml_test_assert_true(ok_z1a, mem.literal("math check"))
    lml_test_assert_true(ok_z1b, mem.literal("math check"))
    lml_test_assert_true(ok_z1c, mem.literal("math check"))
    lml_test_assert_true(ok_z1d, mem.literal("math check"))
    lml_test_assert_true(ok_z1e, mem.literal("math check"))
    let u99_0: rec.Vec2f = rec.Vec2f { x: 0.9900000095367432, y: 0.0 }
    let u99: rec.Vec2f = vec.with_vec2f_1(u99_0, 0.009999999776482582)
    let pz2: rec.Vec2f = sampling.sample_bilinear(u99, zeros)
    let bpz2: f64 = sampling.bilinear_pdf(pz2, zeros)
    let upz2: rec.Vec2f = sampling.invert_bilinear_sample(pz2, zeros)
    let ok_z2a: i32 = near_f32(pz2.x, 0.9900000095367432, 9.999999974752427e-7)
    let ok_z2b: i32 = near_f32(pz2.y, 0.009999999776482582, 9.999999974752427e-7)
    let ok_z2c: i32 = near_f32(bpz2, 1.0, 0.0)
    let ok_z2d: i32 = near_f32(upz2.x, 0.9900000095367432, 9.999999974752427e-7)
    let ok_z2e: i32 = near_f32(upz2.y, 0.009999999776482582, 9.999999974752427e-7)
    lml_test_assert_true(ok_z2a, mem.literal("math check"))
    lml_test_assert_true(ok_z2b, mem.literal("math check"))
    lml_test_assert_true(ok_z2c, mem.literal("math check"))
    lml_test_assert_true(ok_z2d, mem.literal("math check"))
    lml_test_assert_true(ok_z2e, mem.literal("math check"))
    let e1: usize = edge + 8
    let e2: usize = edge + 16
    mem.store_f64(edge, 0.0)
    mem.store_f64(e1, 0.0)
    mem.store_f64(e2, 1.0)
    mem.store_f64(edge + 24, 1.0)
    let u40_0: rec.Vec2f = rec.Vec2f { x: 0.4000000059604645, y: 0.0 }
    let u40: rec.Vec2f = vec.with_vec2f_1(u40_0, 0.0)
    let pe: rec.Vec2f = sampling.sample_bilinear(u40, edge)
    let upe: rec.Vec2f = sampling.invert_bilinear_sample(pe, edge)
    let ok_ea: i32 = near_f32(pe.x, 0.4000000059604645, 9.999999974752427e-7)
    let ok_eb: i32 = near_f32(pe.y, 0.0, 0.0)
    let ok_ec: i32 = near_f32(upe.x, 0.4000000059604645, 9.999999974752427e-7)
    let ok_ed: i32 = near_f32(upe.y, 0.0, 0.0)
    lml_test_assert_true(ok_ea, mem.literal("math check"))
    lml_test_assert_true(ok_eb, mem.literal("math check"))
    lml_test_assert_true(ok_ec, mem.literal("math check"))
    lml_test_assert_true(ok_ed, mem.literal("math check"))
    let tiny_row: f64 = ffi.lml_next_double_up(0.0)
    mem.store_f64(e1, tiny_row)
    mem.store_f64(e2, 1.152921504606847e18)
    let pt: rec.Vec2f = sampling.sample_bilinear(rec.Vec2f { x: 0.25, y: 0.0 }, edge)
    let it: rec.Vec2f = sampling.invert_bilinear_sample(rec.Vec2f { x: 0.5, y: 0.0 }, edge)
    let ok_tx: i32 = near_f32(pt.x, 0.5, 0.0)
    let ok_ty: i32 = near_f32(pt.y, 0.0, 0.0)
    let ok_ix: i32 = near_f32(it.x, 0.25, 0.0)
    lml_test_assert_true(ok_tx, mem.literal("math check"))
    lml_test_assert_true(ok_ty, mem.literal("math check"))
    lml_test_assert_true(ok_ix, mem.literal("math check"))
    mem.store_f64(nonz, 1.0)
    mem.store_f64(nonz + 8, 2.0)
    mem.store_f64(nonz + 16, 3.0)
    mem.store_f64(nonz + 24, 4.0)
    let pnz: rec.Vec2f = sampling.sample_bilinear(u37, nonz)
    let upnz: rec.Vec2f = sampling.invert_bilinear_sample(pnz, nonz)
    let ok_nza: i32 = near_f32(upnz.x, 0.30000001192092896, 9.999999747378752e-6)
    let ok_nzb: i32 = near_f32(upnz.y, 0.699999988079071, 9.999999747378752e-6)
    lml_test_assert_true(ok_nza, mem.literal("math check"))
    lml_test_assert_true(ok_nzb, mem.literal("math check"))
    lml_test_end()
}

fn t_sobol_simd8() {
    let vbuf: usize = mem.stack(64, 32)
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
            let v_scr: rec.F64x8 = sampling.sobol_sample_block8(a, blk, svec_n, 1)
            codec.write_f64x8(vbuf, v_scr)
            var cl: i32 = 0
            loop {
                let cl64: i64 = cl as u32 as i64
                let got_f: f64 = mem.load_f64(vbuf + cl64 as usize * 8)
                let sd_c: i32 = mem.load_i32(sbuf + cl64 as usize * 4)
                let ref_f: f64 = sampling.sobol_sample(a, b_base + cl, sd_c, 1)
                let got_u: i32 = mem.f32_bits(got_f as f32) as i32
                lml_test_assert_true((got_u == mem.f32_bits(ref_f as f32) as i32) as i32, mem.literal("math check"))
                let cl_n: i32 = cl + 1
                if !(cl_n < 8) {
                    break
                }
                cl = cl_n
            }
            let v_raw: rec.F64x8 = sampling.sobol_sample_block8(a, blk, rec.I32x8 { lane0: 0, lane1: 0, lane2: 0, lane3: 0, lane4: 0, lane5: 0, lane6: 0, lane7: 0 }, 0)
            codec.write_f64x8(vbuf, v_raw)
            var rl: i32 = 0
            loop {
                let rgot_f: f64 = mem.load_f64(vbuf + rl as u32 as i64 as usize * 8)
                let rref_f: f64 = sampling.sobol_sample(a, b_base + rl, 0, 0)
                let rgot_u: i32 = mem.f32_bits(rgot_f as f32) as i32
                lml_test_assert_true((rgot_u == mem.f32_bits(rref_f as f32) as i32) as i32, mem.literal("math check"))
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
        let v_s0: rec.F64x8 = sampling.sobol_sample_block8_seed0(123456789, sb)
        codec.write_f64x8(vbuf, v_s0)
        let s0_base: i32 = sb << 3
        var kl: i32 = 0
        loop {
            let kgot: f64 = mem.load_f64(vbuf + kl as u32 as i64 as usize * 8)
            let kdim: i32 = s0_base + kl
            let kh64: i64 = ffi.lml_hash_u64(kdim as u32 as i64, 0)
            let kref: f64 = sampling.sobol_sample(123456789, kdim, kh64 as i32, 1)
            let kgot_u: i32 = mem.f32_bits(kgot as f32) as i32
            lml_test_assert_true((kgot_u == mem.f32_bits(kref as f32) as i32) as i32, mem.literal("math check"))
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

fn check_hg_quantile(g: f64, u: f64, xy: f64, z: f64, density: f64) {
    let out: usize = mem.stack(layout.VEC3F_SIZE, 8)
    let uv: rec.Vec2f = vec.with_vec2f_0(rec.Vec2f { x: 0.0, y: 0.125 }, u)
    let pdf: f64 = scattering.hg_sample(rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, g, uv, out)
    let v: rec.Vec3f = codec.read_vec3f(out)
    let x_ok: i32 = near_f32(v.x, xy, 4.76837158203125e-7)
    let y_ok: i32 = near_f32(v.y, xy, 4.76837158203125e-7)
    let z_ok: i32 = near_f32(v.z, z, 4.76837158203125e-7)
    let p_ok: i32 = near_f32(pdf, density, 4.76837158203125e-7)
    lml_test_assert_true(x_ok, mem.literal("math check"))
    lml_test_assert_true(y_ok, mem.literal("math check"))
    lml_test_assert_true(z_ok, mem.literal("math check"))
    lml_test_assert_true(p_ok, mem.literal("math check"))
}

fn t_hg_ref() {
    let out: usize = mem.stack(layout.VEC3F_SIZE, 8)
    lml_test_begin(mem.literal("math/hg_quantiles_and_means"))
    check_hg_quantile(0.5, 0.25, 0.3224128186702728, -0.8899999856948853, 0.27631062269210815)
    check_hg_quantile(0.5, 0.75, 0.6846532225608826, -0.25, 0.05968309938907623)
    check_hg_quantile(-0.5, 0.25, 0.6846532225608826, 0.25, 0.05968309938907623)
    check_hg_quantile(-0.5, 0.75, 0.3224128186702728, 0.8899999856948853, 0.27631062269210815)
    check_hg_quantile(0.0005000000237487257, 0.25, 0.6123723983764648, 0.5, 0.07951777428388596)
    var i: i32 = 0
    var sum: f64 = 0.0
    var acc: f64 = 0.0
    loop {
        let uv: rec.Vec2f = vec.with_vec2f_0(rec.Vec2f { x: 0.0, y: 0.125 }, (i as u32 as f64 + 0.5) / 1024.0)
        scattering.hg_sample(rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, 0.5, uv, out)
        let v: rec.Vec3f = codec.read_vec3f(out)
        acc = sum + v.z
        let next: i32 = i + 1
        if !(next as u32 < 1024 as u32) {
            break
        }
        i = next
        sum = acc
    }
    let ok_value: i32 = near_f32(acc / 1024.0, -0.5, 7.62939453125e-6)
    lml_test_assert_true(ok_value, mem.literal("math check"))
    lml_test_end()
}

// Independent wavelength and PDF bit patterns include both endpoints.
fn check_visible_pair(index: i32, lambda: u64, pdf: u64) {
    let sw = spectrum.swl_sample_visible(index as f64 / 262144.0)
    let same = mem.f64_bits(sw.lambda.x) == lambda && mem.f64_bits(sw.density.x) == pdf
    lml_test_assert_true(same as i32, mem.literal("visible pair"))
}

fn t_visible_pairs() {
    lml_test_begin(mem.literal("math/visible_reference_pairs"))
    check_visible_pair(0, 0x40767ffff9532ec1, 0x0000000000000000)
    check_visible_pair(8, 0x407680775c87db45, 0x3f5128454f5c481f)
    check_visible_pair(143, 0x4076884f9448f432, 0x3f5142e86061a171)
    check_visible_pair(508, 0x40769d49413334e6, 0x3f518ac79744b8d2)
    check_visible_pair(75119, 0x407e9e193594d12f, 0x3f6cb0e78d440505)
    check_visible_pair(145733, 0x4081823b8f829052, 0x3f6f755cbc067d8e)
    check_visible_pair(196608, 0x408346d98bbbaaeb, 0x3f67c1e57a9524ca)
    check_visible_pair(262144, 0x4089f0001493abaa, 0x0000000000000000)
    lml_test_end()
}

// At u=1/4, 1/2 and 3/4 the endpoint occurs in three different lanes.
fn t_visible_spectrum() {
    lml_test_begin(mem.literal("Visible spectrum: endpoint, scalar PDF and safe XYZ"))
    let mean: f64 = spectrum.spec_avg(rec.F64x4 { x: 16777216.0, y: 1.0, z: 1.0, w: 1.0 })
    lml_test_assert_true((mean == 4194304.75) as i32, mem.literal("math check"))
    let start: f64 = spectrum.sample_visible_wavelength(0.0)
    let end: f64 = spectrum.sample_visible_wavelength(1.0)
    let first = mem.f64_bits(start) == 0x40767ffff9532ec1
    let last = mem.f64_bits(end) == 0x4089f0001493abaa
    lml_test_assert_true((first && last) as i32, mem.literal("visible endpoints"))
    let pre: f64 = spectrum.sample_visible_wavelength(0.9999)
    let prepdf: f64 = spectrum.visible_wavelength_pdf(pre)
    lml_test_assert_true((prepdf > 0.0) as i32, mem.literal("math check"))
    var i: i32 = 0
    loop {
        let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(i as u32 as f64 * 0.25)
        let lams: rec.F64x4 = sw.lambda
        let pdfs: rec.F64x4 = sw.density
        var j: i32 = 0
        loop {
            let k: i32 = i + j
            let kk: i32 = k - 4
            let x: f64 = (if k as u32 > 4 as u32 { kk } else { k }) as u32 as f64 * 0.25
            let ref: f64 = spectrum.sample_visible_wavelength(x)
            let lam: f64 = vec.at_f64x4(lams, j as i32)
            let pdf: f64 = vec.at_f64x4(pdfs, j as i32)
            let density: f64 = spectrum.visible_wavelength_pdf(lam)
            let eq = lam == ref
            let eqp = pdf == density
            let endpoint: bool = k == 4
            let outside: bool = (k == 0) || endpoint
            let support: bool = outside == (pdf == 0.0)
            lml_test_assert_true(((eq && eqp) && support) as i32, mem.literal("math check"))
            let jn: i32 = j + 1
            if !(jn as u32 < 4 as u32) {
                break
            }
            j = jn
        }
        let v: rec.Vec3f = spectrum.swl_to_xyz(rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }, sw)
        let y: f64 = v.y
        let lo: bool = y > 0.0
        lml_test_assert_true((lo && (y < 2.0)) as i32, mem.literal("math check"))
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
    let ok_mxi: i32 = near_f32(wm.x, want_wm.x, 1e-6)
    let ok_myi: i32 = near_f32(wm.y, want_wm.y, 1e-6)
    let ok_mzi: i32 = near_f32(wm.z, want_wm.z, 1e-6)
    let ok_mx: bool = ok_mxi != 0
    let ok_my: bool = ok_myi != 0
    let ok_mz: bool = ok_mzi != 0
    let ok_m: bool = (ok_mx && ok_my) && ok_mz
    let wi: rec.Vec3f = scattering.reflect(wo, wm)
    let ok_ixi: i32 = near_f32(wi.x, want_wi.x, 1e-6)
    let ok_iyi: i32 = near_f32(wi.y, want_wi.y, 1e-6)
    let ok_izi: i32 = near_f32(wi.z, want_wi.z, 1e-6)
    let ok_ix: bool = ok_ixi != 0
    let ok_iy: bool = ok_iyi != 0
    let ok_iz: bool = ok_izi != 0
    lml_test_assert_true((ok_m && ((ok_ix && ok_iy) && ok_iz)) as i32, mem.literal("math check"))
}

fn t_rough_conductor_bounce() {
    lml_test_begin(mem.literal("math/rough_conductor_bounce"))
    let tr0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: 0.06324555724859238, alpha_y: 0.0 }
    let tr: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(tr0, 0.06324555724859238)
    check_tr_bounce(tr, rec.Vec3f { x: 0.07482593506574631, y: -0.5397462248802185, z: 0.8384957909584045 }, rec.Vec2f { x: 0.5369296669960022, y: 0.7683218121528625 }, rec.Vec3f { x: 0.018121102824807167, y: -0.07131203263998032, z: 0.9972894787788391 }, rec.Vec3f { x: -0.04307525232434273, y: 0.41479766368865967, z: 0.9088936448097229 })
    check_tr_bounce(tr, rec.Vec3f { x: 0.1549425572156906, y: -0.3859541714191437, z: 0.9094131588935852 }, rec.Vec2f { x: 0.7033843994140625, y: 0.43509483337402344 }, rec.Vec3f { x: -0.09461748600006104, y: 0.0008144681924022734, z: 0.9955133199691772 }, rec.Vec3f { x: -0.32342949509620667, y: 0.38740450143814087, z: 0.8633139729499817 })
    check_tr_bounce(tr, rec.Vec3f { x: -0.1692272424697876, y: -0.9798609018325806, z: 0.1059943437576294 }, rec.Vec2f { x: 0.22056087851524353, y: 0.3491228520870209 }, rec.Vec3f { x: -0.018683262169361115, y: -0.0019929539412260056, z: 0.9998235106468201 }, rec.Vec3f { x: 0.16507619619369507, y: 0.9794180989265442, z: 0.11614677309989929 })
    check_tr_bounce(tr, rec.Vec3f { x: -0.023660486564040184, y: -0.710722804069519, z: 0.7030742168426514 }, rec.Vec2f { x: 0.30612942576408386, y: 0.7002156972885132 }, rec.Vec3f { x: -0.01497731264680624, y: -0.04516741633415222, z: 0.9988670945167542 }, rec.Vec3f { x: 0.0016518179327249527, y: 0.6443507671356201, z: 0.7647281885147095 })
    lml_test_end()
}

fn t_frame_from_local_parity() {
    lml_test_begin(fixtures.n_flp())
    let x: rec.Vec3f = linalg_shims.vec3_make(0.46903765201568604, 0.8831781148910522, 0.0)
    let y: rec.Vec3f = linalg_shims.vec3_make(0.47726401686668396, -0.25346505641937256, 0.8414121866226196)
    let z: rec.Vec3f = linalg_shims.vec3_make(0.7431169152259827, -0.3946540355682373, -0.5403938293457031)
    let f0: rec.Frame = rec.Frame { x, y: rec.zero_vec3f(), z: rec.zero_vec3f() }
    let f1: rec.Frame = vec.with_frame_1(f0, y)
    let fr: rec.Frame = vec.with_frame_2(f1, z)
    let v: rec.Vec3f = linalg_shims.vec3_make(0.9359145164489746, -0.31044280529022217, -0.6427767276763916)
    let w: rec.Vec3f = linalg_shims.frame_from_local(fr, v)
    let wx: f64 = w.x
    let wy: f64 = w.y
    let wz: f64 = w.z
    let ox_i: i32 = near_f32(wx, -0.18684232234954834, 1e-6)
    let oy_i: i32 = near_f32(wy, 1.158940076828003, 1e-6)
    let oz_i: i32 = near_f32(wz, 0.08614221215248108, 1e-6)
    let ox: bool = ox_i != 0
    let oy: bool = oy_i != 0
    let oz: bool = oz_i != 0
    lml_test_assert_true(((ox && oy) && oz) as i32, mem.literal("math check"))
    lml_test_end()
}

// Exact equality, including zero signs. Compare in Float, also in the FP64 build.
fn check_trig_pair(x: f64) {
    let pair: rec.F64F64Result = scattering.sincos(x)
    let s: f64 = pair.a
    let c: f64 = pair.b
    let ss: f64 = ffi.lml_sin(x)
    let cc: f64 = ffi.lml_cos(x)
    let se: bool = s == ss
    let ce: bool = c == cc
    let sn: bool = s != s || s != s
    let cn: bool = c != c || c != c
    let ssn: bool = ss != ss || ss != ss
    let ccn: bool = cc != cc || cc != cc
    let boths: bool = sn && ssn
    let bothc: bool = cn && ccn
    let signs: f64 = ffi.copysign_f64(1.0, s)
    let signss: f64 = ffi.copysign_f64(1.0, ss)
    let signc: f64 = ffi.copysign_f64(1.0, c)
    let signcc: f64 = ffi.copysign_f64(1.0, cc)
    let es: bool = signs == signss
    let ec: bool = signc == signcc
    let seq: bool = se && es
    let ceq: bool = ce && ec
    let sok: bool = seq || boths
    lml_test_assert_true((sok && (ceq || bothc)) as i32, 0)
}

fn t_trig_pair() {
    lml_test_begin(mem.literal("math/trig_pair"))
    check_trig_pair(0.0)
    check_trig_pair(-0.0)
    check_trig_pair(0.000244140625)
    check_trig_pair(1.5707963267948966)
    check_trig_pair(-3.141592653589793)
    check_trig_pair(6.283185307179586)
    check_trig_pair(8192.0)
    check_trig_pair(1.7976931348623157e308)
    check_trig_pair(mem.f64_from_bits(0x7ff0000000000000))
    check_trig_pair(mem.f64_from_bits(0x7ff8000000000000))
    var i: i32 = -4096
    loop {
        check_trig_pair(i as f64 * 0.001953125)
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
        let l0: rec.F64x4 = rec.F64x4 { x: (i + 360) as f64, y: 0.0, z: 0.0, w: 0.0 }
        let lams: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(l0, rec.zero_f64x4())
        let sw0: rec.SampledWavelengths = rec.SampledWavelengths { lambda: lams, density: rec.zero_f64x4() }
        let sw: rec.SampledWavelengths = vec.with_sampled_wavelengths_1(sw0, rec.F64x4 { x: 3.0, y: 7.0, z: 0.0, w: 11.0 })
        let x: f64 = mem.load_f64(data.spec_cie_x() + i as usize * 8)
        var actual: rec.Vec3f = rec.zero_vec3f()
        var expected: f64 = 0.0
        if sensor {
            let v: rec.Vec3f = spectrum.swl_to_lut4(lut, rec.F64x4 { x: 2.0, y: 5.0, z: 99.0, w: 13.0 }, sw)
            let w0: f64 = 2.0 / 3.0
            let w1: f64 = 5.0 / 7.0
            let w3: f64 = 13.0 / 11.0
            let r0: f64 = x * w0
            let r1: f64 = x * w1
            let r3: f64 = x * w3
            let r: f64 = ((r0 + r1) + r3) / 4.0
            actual = v
            expected = r
        } else {
            let z: rec.Vec3f = spectrum.swl_to_xyz(rec.F64x4 { x: 2.0, y: 5.0, z: 99.0, w: 13.0 }, sw)
            let p0: f64 = x * 2.0
            let p1: f64 = x * 5.0
            let p3: f64 = x * 13.0
            let q0: f64 = p0 / 3.0
            let q1: f64 = p1 / 7.0
            let q3: f64 = p3 / 11.0
            let norm: f64 = (((q0 + q1) + q3) / 4.0) / 106.856895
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
fn check_swl_xyz(lambda: rec.F64x4, weights: rec.F64x4, radiance: rec.F64x4, split: bool, expected: rec.Vec3f) {
    let pdf = vec.fdiv_f64x4(weights, materials.spec_splat(1024.0))
    var swl = rec.SampledWavelengths { lambda, density: pdf }
    if split {
        swl = spectrum.swl_terminate_secondary(swl)
    }
    let actual = spectrum.swl_to_xyz(radiance, swl)
    let match_xyz = actual.x == expected.x && actual.y == expected.y && actual.z == expected.z
    lml_test_assert_true(match_xyz as i32, 0)
}

fn t_spectrum_order() {
    let pairs: usize = mem.stack(32, 16)
    lml_test_begin(mem.literal("math/lut_order"))
    check_swl_order(true)
    lml_test_end()
    lml_test_begin(mem.literal("math/xyz_order"))
    check_swl_order(false)
    check_swl_xyz(
        rec.F64x4 { x: 361.0, y: 465.5, z: 521.125, w: 829.5 },
        rec.F64x4 { x: 3.0, y: 3.0, z: 3.0, w: 3.0 },
        rec.F64x4 { x: 0.3125, y: 0.125, z: 0.875, w: 0.75 },
        false,
        rec.Vec3f { x: mem.f64_from_bits(0x3fb2fa767a5026b4), y: mem.f64_from_bits(0x3fe087430ec2dc02), z: mem.f64_from_bits(0x3fc98ed672f41512) }
    )
    check_swl_xyz(
        rec.F64x4 { x: 401.375, y: 503.75, z: 612.75, w: 719.0 },
        rec.F64x4 { x: 1.0, y: 3.0, z: 5.0, w: 7.0 },
        rec.F64x4 { x: 0.375, y: 0.25, z: 0.8125, w: 0.5625 },
        false,
        rec.Vec3f { x: mem.f64_from_bits(0x3fd90cef89702f40), y: mem.f64_from_bits(0x3fd09d8aeb3017ac), z: mem.f64_from_bits(0x3fbc93f7579cba0b) }
    )
    check_swl_xyz(
        rec.F64x4 { x: 449.5, y: 465.5, z: 635.0, w: 650.5 },
        rec.F64x4 { x: 0.0, y: 3.0, z: 0.0, w: 7.0 },
        rec.F64x4 { x: 99.0, y: 0.125, z: 137.0, w: 0.5625 },
        false,
        rec.Vec3f { x: mem.f64_from_bits(0x3fb37057dec88656), y: mem.f64_from_bits(0x3f9be077787315cb), z: mem.f64_from_bits(0x3fc2fd054f00443a) }
    )
    check_swl_xyz(
        rec.F64x4 { x: 510.25, y: 555.5, z: 619.75, w: 770.0 },
        rec.F64x4 { x: 7.0, y: 3.0, z: 1.0, w: 9.0 },
        rec.F64x4 { x: 0.875, y: 42.0, z: 295.0, w: 165.0 },
        true,
        rec.Vec3f { x: mem.f64_from_bits(0x3f86d0a3501ad2b9), y: mem.f64_from_bits(0x3fe347e37a25ced0), z: mem.f64_from_bits(0x3fc8419a5c641669) }
    )
    check_swl_xyz(
        rec.F64x4 { x: 359.0, y: 360.0, z: 830.0, w: 831.0 },
        rec.F64x4 { x: 11.0, y: 3.0, z: 7.0, w: 9.0 },
        rec.F64x4 { x: 0.125, y: 0.875, z: 0.625, w: 0.375 },
        false,
        rec.Vec3f { x: mem.f64_from_bits(0x3f17dd4e43c650d8), y: mem.f64_from_bits(0x3ec7c53ea77e347c), z: mem.f64_from_bits(0x3f3bc165d1ce0584) }
    )
    check_swl_xyz(
        rec.F64x4 { x: 410.0, y: 490.0, z: 525.0, w: 660.0 },
        rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 },
        rec.F64x4 { x: 0.625, y: 0.75, z: 0.875, w: 1.0 },
        false,
        rec.Vec3f { x: 0.0, y: 0.0, z: 0.0 }
    )
    lml_test_end()
    lml_test_begin(mem.literal("math/y_order"))
    var n: i32 = 1
    loop {
        let line: rec.F64x4 = vec.with_f64x4_3(rec.F64x4 { x: 360.0, y: 0.125, z: 830.0, w: 0.0 }, n as f64)
        codec.write_f64x4(pairs, line)
        let actual: f64 = spectrum.spectrum_pairs_to_y(pairs, 4)
        var i: i32 = 0
        var sum: f64 = 0.0
        var add: f64 = 0.0
        loop {
            let v: f64 = spectrum.piecewise_linear_eval(pairs, 4, (i + 360) as f64)
            let y: f64 = mem.load_f64(data.spec_cie_y() + i as usize * 8)
            add = sum + (v * y)
            let next: i32 = i + 1
            if !(next as u32 < 471 as u32) {
                break
            }
            i = next
            sum = add
        }
        lml_test_assert_true((actual == (add / 106.856895)) as i32, 0)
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
fn sample_round_reference(u: f64, limit: f64) -> rec.Vec3f {
    let hr: f64 = ffi.sqrt_f64(1.0 - (u * u))
    let z: f64 = 1.0 - (u * 2.0)
    let sr: f64 = ffi.sqrt_f64(1.0 - (z * z))
    let left: f64 = 1.0 - u
    let ct: f64 = left + (u * limit)
    let v0: rec.Vec3f = rec.Vec3f { x: hr, y: 0.0, z: 0.0 }
    let v1: rec.Vec3f = vec.with_vec3f_1(v0, sr)
    let v2: rec.Vec3f = vec.with_vec3f_2(v1, ct)
    return v2
}

// On the horizontal midline, r = abs(2*x-1). CPU v4 rounds Sqr(r)
// before subtraction, unlike the fused Horner steps of the inverse map.
fn equal_area_z_reference(x: f64) -> f64 {
    let au: f64 = ffi.fabs_f64((x * 2.0) - 1.0)
    let r: f64 = 1.0 - (1.0 - au)
    return 1.0 - (r * r)
}

fn check_sample_round(numerator: f64) {
    let u: f64 = numerator / 10000.0
    let point: rec.Vec2f = rec.Vec2f { x: u, y: 0.0 }
    let limit: f64 = 7.0 / 10.0
    let h: rec.Vec3f = sampling.sample_uniform_hemisphere(point)
    let s: rec.Vec3f = sampling.sample_uniform_sphere(point)
    let c: rec.Vec3f = sampling.sample_uniform_cone(point, limit)
    let ref: rec.Vec3f = sample_round_reference(u, limit)
    let he: bool = h.x == ref.x
    let se: bool = s.x == ref.y
    let ce: bool = c.z == ref.z
    let hs: bool = he && se
    let mid: rec.Vec2f = vec.with_vec2f_1(point, 0.5)
    let mapped: rec.Vec3f = env_map.equal_area_square_to_sphere(mid)
    let zref: f64 = equal_area_z_reference(u)
    let me: bool = mapped.z == zref
    lml_test_assert_true(((hs && ce) && me) as i32, 0)
}

fn t_sample_round() {
    lml_test_begin(mem.literal("math/sample_round"))
    var i: i32 = 1
    loop {
        check_sample_round(i as f64)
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
