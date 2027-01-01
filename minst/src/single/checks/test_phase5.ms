use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use formats.nanovdb
use integrators.volpath
use integrators.wavefront
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use render.bxdf
use render.curves
use render.env_map
use render.film_camera
use render.light_setup
use render.lights
use render.media
use render.ray_interaction
use render.shapes
use scene.parser
use scene.scene
use std.native as mem
use tables.fixtures
use tables.rgb2spec_init

fn p5_begin(name: usize) {
    mem.store_usize(fixtures.p5_name(), name)
    mem.store_i32(fixtures.p5_ok(), 1)
}

fn p5_chk(cond: bool) {
    if cond {
        return
    }
    mem.store_i32(fixtures.p5_ok(), 0)
}

fn p5_end() {
    let n: usize = mem.load_usize(fixtures.p5_name())
    let ok_value: i32 = mem.load_i32(fixtures.p5_ok())
    ffi.lml_test_record(n, ok_value)
}

fn test_p5_shapes() {
    let sh: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    p5_begin(mem.literal("phase5/shapes_sphere_disk_cylin"))
    mem.fill(sh, 0, layout.PBRT_SHAPE_SIZE as i64 as usize)
    let f0: usize = sh + layout.PBRT_SHAPE_KIND
    let f2: usize = sh + layout.PBRT_SHAPE_P0
    let f3: usize = sh + layout.PBRT_SHAPE_P1
    let f4: usize = sh + layout.PBRT_SHAPE_P2
    let f5: usize = sh + layout.PBRT_SHAPE_P3
    mem.store_i32(f0, 0)
    linalg_shims.xform_identity(sh + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(f2, 2.0 as f32)
    mem.store_f32(f3, -2.0 as f32)
    mem.store_f32(f4, 2.0 as f32)
    mem.store_f32(f5, 6.2831855 as f32)
    mem.store_f32(sh + layout.PBRT_SHAPE_P4, 3.1415927 as f32)
    let ro_s: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let rd_s: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let hs: i32 = shapes.shape_intersect(sh, 0, ro_s, rd_s, 100.0 as f32, si)
    p5_chk(hs == 1)
    let tp: usize = si + layout.SURFACE_INTERACTION_T
    let ts: f32 = mem.load_f32(tp)
    let adts: f32 = ffi.fabs_f32(ts - 3.0 as f32)
    p5_chk(adts < 0.001 as f32)
    mem.store_i32(sh + layout.PBRT_SHAPE_MAT_ID, -1)
    mem.store_i32(sh + layout.PBRT_SHAPE_AREA_LIGHT_ID, -1)
    let short: i32 = shapes.shape_intersect(sh, 0, ro_s, rd_s, 3.0 as f32, si)
    p5_chk(short == 0)
    let boundary: i32 = shapes.shape_intersect(sh, 0, ro_s, rd_s, 100.0 as f32, si)
    p5_chk(boundary == 1)
    let err_value: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_ERROR + layout.VEC3F_Z)
    p5_chk(err_value == 1.3709068e-6 as f32)
    let spawned: rec.Ray = ray_interaction.spawn_ray(si, rd_s)
    p5_chk(spawned.origin.z == 1.9999985 as f32)
    let ro_m: rec.Vec3f = linalg_shims.vec3_make(5.0 as f32, 0.0 as f32, 5.0 as f32)
    let hm: i32 = shapes.shape_intersect_p(sh, ro_m, rd_s, 100.0 as f32)
    p5_chk(hm == 0)
    let as_value: f32 = shapes.shape_area(sh)
    let adas: f32 = ffi.fabs_f32(as_value - 50.265484 as f32)
    p5_chk(adas < 0.125 as f32)
    // This oblique bunny-cloud ray puts the y offset within a fraction
    // of an ULP of a rounding boundary.
    let center = linalg_shims.vec3_make(0.0, -120.0, -50.0)
    linalg_shims.xform_translate(center, sh + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(f2, 45.0)
    mem.store_f32(f3, -45.0)
    mem.store_f32(f4, 45.0)
    let oblique = linalg_shims.vec3_make(-0.062384966760873795, -0.9958035349845886, -0.06695841252803802)
    p5_chk(shapes.shape_intersect(sh, 0, rec.zero_vec3f(), oblique, 200.0, si) == 1)
    let ny = mem.load_f32(si + layout.SURFACE_INTERACTION_NORMAL + layout.VEC3F_Y)
    p5_chk(ny == 0.27327513694763184)
    let iface = ray_interaction.spawn_ray(si, oblique)
    p5_chk(iface.origin.y == -107.70264434814453)
    linalg_shims.xform_identity(sh + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_i32(f0, 1)
    mem.store_f32(f2, 3.0 as f32)
    mem.store_f32(f3, 1.0 as f32)
    mem.store_f32(f4, 0.5 as f32)
    mem.store_f32(f5, 6.2831855 as f32)
    let ro_d: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 4.0 as f32)
    let hd: i32 = shapes.shape_intersect(sh, 1, ro_d, rd_s, 100.0 as f32, si)
    p5_chk(hd == 1)
    let td: f32 = mem.load_f32(tp)
    let adtd: f32 = ffi.fabs_f32(td - 3.0 as f32)
    p5_chk(adtd < 0.001 as f32)
    let hd_hole: i32 = shapes.shape_intersect_p(sh, ro_s, rd_s, 100.0 as f32)
    p5_chk(hd_hole == 0)
    // A sector includes the center. The phi=0 tangent frame must be nonsingular.
    mem.store_f32(f2, 2.0 as f32)
    mem.store_f32(f4, 0.0 as f32)
    mem.store_f32(f5, 1.0 as f32)
    p5_chk(shapes.shape_intersect_p(sh, ro_s, rd_s, 100.0 as f32) == 1)
    p5_chk(shapes.shape_intersect(sh, 1, ro_s, rd_s, 100.0 as f32, si) == 1)
    let axis_uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
    p5_chk(axis_uv.x == 0.0 as f32 && axis_uv.y == 1.0 as f32)
    p5_chk(codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL).z == 1.0 as f32)
    p5_chk(codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDU).y == 2.0 as f32)
    p5_chk(codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDV).x == -2.0 as f32)
    mem.store_i32(f0, 2)
    mem.store_f32(f2, 1.0 as f32)
    mem.store_f32(f3, -1.0 as f32)
    mem.store_f32(f4, 1.0 as f32)
    mem.store_f32(f5, 6.2831855 as f32)
    let ro_c: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 0.0 as f32, 0.0 as f32)
    let rd_c: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 0.0 as f32, 0.0 as f32)
    let hc: i32 = shapes.shape_intersect(sh, 2, ro_c, rd_c, 100.0 as f32, si)
    p5_chk(hc == 1)
    let tc: f32 = mem.load_f32(tp)
    let adtc: f32 = ffi.fabs_f32(tc - 2.0 as f32)
    p5_chk(adtc < 0.001 as f32)
    p5_end()
}

// Change the ray scale independently of the transverse plane. A distant
// origin also tests a unit step which rounds to zero on addition.
fn curve_check_scale(d: f32, s: f32, distant: bool, height: f32) {
    let cv = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    mem.fill(cv, 0, layout.PBRT_CURVE_SIZE)
    let local_y: f32 = if height > 0.0 { height } else { 2.0 * d }
    let y: f32 = if distant { 0.0 } else { local_y }
    let oy: f32 = if distant { d } else { 0.0 }
    let dy: f32 = if distant { -1.0 } else { d }
    let width = s * 0.25
    let expected: f32 = if distant { d } else { y / d }
    let early = expected * 0.5
    let late = expected * 1.5
    let ro = rec.Vec3f { x: 0.0, y: oy, z: 0.0 }
    let rd = rec.Vec3f { x: 0.0, y: dy, z: 0.0 }
    let miss = rec.Vec3f { x: 0.0, y: oy, z: width }
    let normal = rec.Vec3f { x: 0.0, y: -1.0, z: 0.0 }
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP0, rec.Vec3f { x: -3.0 * s, y, z: 0.0 })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP1, rec.Vec3f { x: -s, y, z: 0.0 })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP2, rec.Vec3f { x: s, y, z: 0.0 })
    codec.write_vec3f(cv + layout.PBRT_CURVE_CP3, rec.Vec3f { x: 3.0 * s, y, z: 0.0 })
    mem.store_f32(cv + layout.PBRT_CURVE_W0, width)
    mem.store_f32(cv + layout.PBRT_CURVE_W1, width)
    mem.store_f32(cv + layout.PBRT_CURVE_U_MAX, 1.0)
    codec.write_vec3f(cv + layout.PBRT_CURVE_N0, normal)
    codec.write_vec3f(cv + layout.PBRT_CURVE_N1, normal)
    var kind: i32 = 0
    while kind < 3 {
        mem.store_i32(cv + layout.PBRT_CURVE_CURVE_TYPE, kind)
        p5_chk(curves.curve_intersect_p(cv, ro, rd, early) == 0)
        p5_chk(curves.curve_intersect_p(cv, miss, rd, late) == 0)
        p5_chk(curves.curve_intersect_p(cv, ro, rd, late) == 1)
        let hit = curves.curve_intersect(cv, 0, ro, rd, late, si) == 1
        p5_chk(hit)
        if hit {
            let t = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
            let uv = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
            let wo = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
            let n = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
            let dv = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDV)
            p5_chk(curves.curve_intersect_p(cv, ro, rd, t) == 1)
            p5_chk(curves.curve_intersect_p(cv, ro, rd, ffi.lml_next_float_down(t)) == 0)
            p5_chk(ffi.fabs_f32(t / expected - 1.0) < 1e-5)
            p5_chk(uv.x == 0.5 && uv.y == 0.5)
            p5_chk(wo.y == (if distant { 1.0 as f32 } else { -1.0 as f32 }))
            p5_chk(ffi.fabs_f32(linalg_shims.vec3_len_sq(n) - 1.0) < 1e-5)
            p5_chk(ffi.fabs_f32(ffi.fabs_f32(dv.z) / width - 1.0) < 1e-5)
        }
        kind = kind + 1
    }
}

fn test_p5_curve_extreme() {
    p5_begin(mem.literal("phase5/curve_extreme_scales"))
    let large = ffi.lml_ldexpf(1.0, 80)
    let small = 1.0 / large
    curve_check_scale(1.0, 1.0, false, 0.0)
    curve_check_scale(large, 1.0, false, 0.0)
    curve_check_scale(small, 1.0, false, 0.0)
    curve_check_scale(large, large, false, 0.0)
    curve_check_scale(small, small, false, 0.0)
    curve_check_scale(large, 1.0, true, 0.0)
    curve_check_scale(large * 1.0625, 1.0, false, 1.015625)
    curve_check_scale(large * 2.3125, 1.0, false, 1.21875)
    curve_check_scale(small / 1.625, 1.0, false, 1.0)
    p5_end()
}

fn test_p5_curve() {
    let cv: usize = mem.stack(layout.PBRT_CURVE_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    p5_begin(mem.literal("phase5/curve_bezier_cylinder"))
    mem.fill(cv, 0, layout.PBRT_CURVE_SIZE as i64 as usize)
    let p0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -1.0 as f32, 0.0 as f32)
    let p1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -0.25 as f32, 0.0 as f32)
    let p2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.25 as f32, 0.0 as f32)
    let p3: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let c0: usize = cv + layout.PBRT_CURVE_CP0
    let c1: usize = cv + layout.PBRT_CURVE_CP1
    let c2: usize = cv + layout.PBRT_CURVE_CP2
    let c3: usize = cv + layout.PBRT_CURVE_CP3
    let c4: usize = cv + layout.PBRT_CURVE_W0
    let c5: usize = cv + layout.PBRT_CURVE_W1
    let c6: usize = cv + layout.PBRT_CURVE_U_MIN
    let c7: usize = cv + layout.PBRT_CURVE_U_MAX
    let c12: usize = cv + layout.PBRT_CURVE_CURVE_TYPE
    codec.write_vec3f(c0, p0)
    codec.write_vec3f(c1, p1)
    codec.write_vec3f(c2, p2)
    codec.write_vec3f(c3, p3)
    mem.store_f32(c4, 0.25 as f32)
    mem.store_f32(c5, 0.25 as f32)
    mem.store_f32(c6, 0.0 as f32)
    mem.store_f32(c7, 1.0 as f32)
    mem.store_i32(c12, 1)
    let bnd: rec.Bounds3f = curves.curve_bounds(cv)
    p5_chk(bnd.hi.x >= 0.125 as f32)
    let ro: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 3.0 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let hit: i32 = curves.curve_intersect(cv, 0, ro, rd, 100.0 as f32, si)
    p5_chk(hit == 1)
    let tp: usize = si + layout.SURFACE_INTERACTION_T
    let t: f32 = mem.load_f32(tp)
    let t_ok0: bool = t > 2.75 as f32
    p5_chk(t_ok0 && (t < 3.125 as f32))
    let dup: usize = si + layout.SURFACE_INTERACTION_DPDU
    let du: rec.Vec3f = codec.read_vec3f(dup)
    p5_chk(du.y > 0.5 as f32)
    let rom: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 3.0 as f32)
    let hm: i32 = curves.curve_intersect_p(cv, rom, rd, 100.0 as f32)
    p5_chk(hm == 0)
    mem.store_f32(c4, 0.0 as f32)
    mem.store_f32(c5, 0.0 as f32)
    let hzw: i32 = curves.curve_intersect(cv, 0, ro, rd, 100.0 as f32, si)
    p5_chk(hzw == 0)
    mem.store_f32(c4, 0.25 as f32)
    mem.store_f32(c5, 0.25 as f32)
    mem.store_i32(c12, 258)
    let nx_v: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    codec.write_vec3f(cv + layout.PBRT_CURVE_N0, nx_v)
    codec.write_vec3f(cv + layout.PBRT_CURVE_N1, nx_v)
    let heo: i32 = curves.curve_intersect(cv, 0, ro, rd, 100.0 as f32, si)
    p5_chk(heo == 0)
    let hp0: rec.Vec3f = linalg_shims.vec3_make(-10.0 as f32, 0.0 as f32, 0.0 as f32)
    let hp1: rec.Vec3f = linalg_shims.vec3_make(-3.0 as f32, 0.0 as f32, 0.0 as f32)
    let hp2: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 0.0 as f32, 0.0 as f32)
    let hp3: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, 0.0 as f32, 0.0 as f32)
    codec.write_vec3f(c0, hp0)
    codec.write_vec3f(c1, hp1)
    codec.write_vec3f(c2, hp2)
    codec.write_vec3f(c3, hp3)
    mem.store_f32(c4, 2.0 as f32)
    mem.store_f32(c5, 2.0 as f32)
    mem.store_f32(c6, 0.0 as f32)
    mem.store_f32(c7, 1.0 as f32)
    mem.store_i32(c12, 1)
    let nsp: usize = si + layout.SURFACE_INTERACTION_SHADING_NORMAL
    let ro_top: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.5 as f32, 10.0 as f32)
    let htop: i32 = curves.curve_intersect(cv, 0, ro_top, rd, 100.0 as f32, si)
    p5_chk(htop == 1)
    let ntop: rec.Vec3f = codec.read_vec3f(nsp)
    let nty: f32 = ntop.y
    let ntz: f32 = ntop.z
    let nt_flip: bool = ntz < 0.0 as f32
    let nty_neg: f32 = -nty
    let ntz_neg: f32 = -ntz
    let nty_ff: f32 = if nt_flip { nty_neg } else { nty }
    let ntz_ff: f32 = if nt_flip { ntz_neg } else { ntz }
    let nt_yok: bool = nty_ff > 0.25 as f32
    let nt_zok: bool = ntz_ff > 0.0 as f32
    p5_chk(nt_yok)
    p5_chk(nt_zok)
    let ro_bot: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -0.5 as f32, 10.0 as f32)
    let hbot: i32 = curves.curve_intersect(cv, 0, ro_bot, rd, 100.0 as f32, si)
    p5_chk(hbot == 1)
    let nbot: rec.Vec3f = codec.read_vec3f(nsp)
    let nby: f32 = nbot.y
    let nbz: f32 = nbot.z
    let nb_flip: bool = nbz < 0.0 as f32
    let nby_neg: f32 = -nby
    let nbz_neg: f32 = -nbz
    let nby_ff: f32 = if nb_flip { nby_neg } else { nby }
    let nbz_ff: f32 = if nb_flip { nbz_neg } else { nbz }
    let nb_yok: bool = nby_ff < -0.25 as f32
    let nb_zok: bool = nbz_ff > 0.0 as f32
    p5_chk(nb_yok)
    p5_chk(nb_zok)
    codec.write_vec3f(c0, rec.Vec3f { x: -1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 })
    codec.write_vec3f(c1, rec.Vec3f { x: -0.4 as f32, y: 0.35 as f32, z: 0.3 as f32 })
    codec.write_vec3f(c2, rec.Vec3f { x: 0.4 as f32, y: -0.2 as f32, z: -0.1 as f32 })
    codec.write_vec3f(c3, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.2 as f32 })
    mem.store_f32(c4, 0.25 as f32)
    mem.store_f32(c5, 0.08 as f32)
    mem.store_f32(c6, 0.25 as f32)
    mem.store_f32(c7, 0.5 as f32)
    mem.store_i32(c12, 1)
    let split_ro = rec.Vec3f { x: -0.37 as f32, y: 0.14 as f32, z: -1.5 as f32 }
    let split_rd = rec.Vec3f { x: 0.17 as f32, y: -0.08 as f32, z: 1.2 as f32 }
    let split_hit: i32 = curves.curve_intersect(cv, 0, split_ro, split_rd, 10.0, si)
    p5_chk(split_hit == 1)
    let split_t: f32 = mem.load_f32(tp)
    let split_du: f32 = mem.load_f32(dup)
    p5_chk(split_t == 1.3388921022415161 as f32)
    p5_chk(curves.curve_intersect_p(cv, split_ro, split_rd, split_t) == 1)
    p5_chk(curves.curve_intersect_p(cv, split_ro, split_rd, ffi.lml_next_float_down(split_t)) == 0)
    p5_chk(split_du == 2.094685 as f32)
    let split_err: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_ERROR)
    p5_chk(split_err == 0.17631388 as f32)
    p5_chk(mem.load_f32(si + layout.SURFACE_INTERACTION_ERROR + 4) == 0.17631383 as f32)
    let rot_hit: i32 = curves.curve_intersect(cv, 0, rec.Vec3f { x: -0.37 as f32, y: 0.14390625 as f32, z: -1.5 as f32 }, rec.Vec3f { x: 0.17 as f32, y: -0.08 as f32, z: 1.2 as f32 }, 10.0 as f32, si)
    p5_chk(rot_hit == 1)
    let rot_n: rec.Vec3f = codec.read_vec3f(nsp)
    p5_chk(rot_n.z == 0.7151923179626465 as f32)
    p5_end()
}

fn check_hair_lobe(mat: usize, ns: rec.Vec3f, dpdu: rec.Vec3f, uv: rec.Vec2f, wo: rec.Vec3f, wi: rec.Vec3f, lams: rec.F32x4, eval: f32, density: f32) {
    let pdf: f32 = bxdf.bsdf_pdf_ex(mat, 0, 0, ns, dpdu, uv, wo, wi, lams)
    let f: rec.F32x4 = bxdf.bsdf_f_ex(mat, 0, 0, ns, dpdu, uv, wo, wi, lams)
    let fr: f32 = f.x / eval
    let pr: f32 = pdf / density
    let df: f32 = fr - 1.0 as f32
    let dp: f32 = pr - 1.0 as f32
    let af: f32 = ffi.fabs_f32(df)
    let ap: f32 = ffi.fabs_f32(dp)
    let fok: bool = af < 2e-6 as f32
    let pok: bool = ap < 2e-6 as f32
    p5_chk(fok)
    p5_chk(pok)
}

fn test_p5_hair() {
    let mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 8)
    p5_begin(mem.literal("phase5/hair_bxdf_eval_samp"))
    rgb2spec_init.colorspace_init_builtins()
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE as i64 as usize)
    let m4: usize = mat + layout.PBRT_MATERIAL_RGB0
    let m7: usize = mat + layout.PBRT_MATERIAL_ROUGHNESS_U
    let m8: usize = mat + layout.PBRT_MATERIAL_ROUGHNESS_V
    let m9: usize = mat + layout.PBRT_MATERIAL_ETA
    let m10: usize = mat + layout.PBRT_MATERIAL_PARAM0
    mem.store_i32(mat + layout.PBRT_MATERIAL_KIND, 7)
    let sig_a: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.5 as f32, 0.75 as f32)
    codec.write_vec3f(m4, sig_a)
    mem.store_f32(m7, 0.25 as f32)
    mem.store_f32(m8, 0.25 as f32)
    mem.store_f32(m9, 1.5 as f32)
    mem.store_f32(m10, 2.0 as f32)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let dpdu: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let uv0: rec.Vec2f = rec.Vec2f { x: 0.5 as f32, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(uv0, 0.5 as f32)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.25 as f32, 1.0 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let u0: rec.Vec2f = rec.Vec2f { x: 0.375 as f32, y: 0.0 }
    let u: rec.Vec2f = vec.with_vec2f_1(u0, 0.625 as f32)
    let bs: rec.BSDFSample = bxdf.bsdf_sample_ex(mat, 0, 0, ns, dpdu, uv, wo, 0.5 as f32, u, lams)
    let bwi: rec.Vec3f = bs.wi
    let bpdf: f32 = bs.pdf
    let ok1: bool = bs.flags != 0
    let ok2: bool = bpdf > 0.0 as f32
    let favg: f32 = spectrum.spec_avg(bs.f)
    let ok3: bool = favg > 0.0 as f32
    p5_chk(ok1)
    p5_chk(ok2)
    p5_chk(ok3)
    let pdf_chk: f32 = bxdf.bsdf_pdf_ex(mat, 0, 0, ns, dpdu, uv, wo, bwi, lams)
    let adp: f32 = ffi.fabs_f32(pdf_chk - bpdf)
    p5_chk(adp < 0.001 as f32)
    let f_chk: rec.F32x4 = bxdf.bsdf_f_ex(mat, 0, 0, ns, dpdu, uv, wo, bwi, lams)
    let fc_avg: f32 = spectrum.spec_avg(f_chk)
    let adf: f32 = ffi.fabs_f32(fc_avg - favg)
    p5_chk(adf < 0.001 as f32)
    codec.write_vec3f(m4, rec.zero_vec3f())
    mem.store_f32(m8, 0.3 as f32)
    mem.store_f32(m9, 1.55 as f32)
    mem.store_f32(m10, 0.0 as f32)
    let out: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.6 as f32, 0.8 as f32)
    let in_value: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -0.6 as f32, -0.8 as f32)
    mem.store_f32(m7, 0.01 as f32)
    check_hair_lobe(mat, ns, dpdu, uv, out, in_value, lams, 264.316833 as f32, 211.453476 as f32)
    mem.store_f32(m7, 0.2 as f32)
    check_hair_lobe(mat, ns, dpdu, uv, out, in_value, lams, 10.8945189 as f32, 8.71561527 as f32)
    mem.store_f32(m7, 0.3 as f32)
    check_hair_lobe(mat, ns, dpdu, uv, out, in_value, lams, 6.66029453 as f32, 5.32823563 as f32)
    mem.store_f32(m7, 0.6 as f32)
    check_hair_lobe(mat, ns, dpdu, uv, out, in_value, lams, 2.70529032 as f32, 2.16423225 as f32)
    mem.store_f32(m7, 1.0 as f32)
    check_hair_lobe(mat, ns, dpdu, uv, out, in_value, lams, 1.21479952 as f32, 0.971839666 as f32)
    mem.store_i32(mat + layout.PBRT_MATERIAL_TEXTURE0, 1)
    let grey: rec.Vec3f = linalg_shims.vec3_make(0.2 as f32, 0.2 as f32, 0.2 as f32)
    codec.write_vec3f(mat + layout.PBRT_MATERIAL_RGB1, grey)
    let params: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 2.0 as f32)
    codec.write_vec3f(m4, params)
    mem.store_f32(m7, 0.25 as f32)
    let incident: rec.Vec3f = linalg_shims.vec3_make(0.6 as f32, 0.0 as f32, 0.8 as f32)
    let tail: rec.BSDFSample = bxdf.bsdf_sample_ex(mat, 0, 0, ns, dpdu, uv, incident, 0.999 as f32, u, lams)
    let tail_wz_abs: f32 = ffi.fabs_f32(tail.wi.z - 0.27528787 as f32)
    p5_chk(tail_wz_abs < 3e-6 as f32)
    let tail_f_abs: f32 = ffi.fabs_f32(tail.f.x - 0.000680769619 as f32)
    p5_chk(tail_f_abs < 1e-9 as f32)
    let tail_pdf_abs: f32 = ffi.fabs_f32(tail.pdf - 0.000286330906 as f32)
    p5_chk(tail_pdf_abs < 5e-10 as f32)
    let off: rec.Vec2f = vec.with_vec2f_1(uv, 0.921875 as f32)
    let angled: rec.BSDFSample = bxdf.bsdf_sample_ex(mat, 0, 0, ns, dpdu, off, incident, 0.75 as f32, u, lams)
    let angled_abs: f32 = ffi.fabs_f32(angled.wi.z - -0.44443116 as f32)
    p5_chk(angled_abs < 2.9802322e-8 as f32)
    mem.store_f32(m7, 0.5 as f32)
    mem.store_f32(m8, 0.5 as f32)
    let lu: rec.Vec2f = vec.with_vec2f_0(u, 0.037475586 as f32)
    let along: rec.BSDFSample = bxdf.bsdf_sample_ex(mat, 0, 0, ns, dpdu, uv, incident, 0.5 as f32, lu, lams)
    let along_abs: f32 = ffi.fabs_f32(along.wi.x - -0.8346089 as f32)
    p5_chk(along_abs < 5.9604645e-8 as f32)
    p5_end()
}

fn test_p5_media() {
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    p5_begin(mem.literal("phase5/media_homo_grid_dda_maj"))
    rgb2spec_init.colorspace_init_builtins()
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
    let f14: usize = med + layout.PBRT_MEDIUM_DENSITY
    let f15: usize = med + layout.PBRT_MEDIUM_TEMPERATURE
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 1)
    linalg_shims.xform_identity(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    let bp0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let bp1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let b0: rec.Bounds3f = rec.Bounds3f { lo: bp0, hi: rec.zero_vec3f() }
    let bnd: rec.Bounds3f = vec.with_bounds3f_1(b0, bp1)
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, bnd)
    let sa: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let ss: rec.Vec3f = linalg_shims.vec3_make(1.5 as f32, 1.5 as f32, 1.5 as f32)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB, sa)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB, ss)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 2.0 as f32)
    mem.store_f32(med + layout.PBRT_MEDIUM_LE_SCALE, 1.0 as f32)
    mem.store_f32(med + layout.PBRT_MEDIUM_G, 0.25 as f32)
    mem.store_f32(med + layout.PBRT_MEDIUM_TEMPERATURE_SCALE, 2000.0 as f32)
    mem.store_i32(med + layout.PBRT_MEDIUM_NX, 2)
    mem.store_i32(med + layout.PBRT_MEDIUM_NY, 2)
    mem.store_i32(med + layout.PBRT_MEDIUM_NZ, 2)
    mem.store_i32(med + layout.PBRT_MEDIUM_IS_EMISSIVE, 1)
    let dg: usize = ffi.lml_alloc_zero(32 as i64)
    let tg: usize = ffi.lml_alloc_zero(32 as i64)
    var gi: i64 = 0
    loop {
        mem.store_f32(dg + gi as usize * 4, 1.0 as f32)
        mem.store_f32(tg + gi as usize * 4, 1.0 as f32)
        let gi1: i64 = gi + 1
        if !(gi1 < 8) {
            break
        }
        gi = gi1
    }
    mem.store_usize(f14, dg)
    mem.store_usize(f15, tg)
    media.medium_build_majorant(med)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let pc: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let mp: rec.MediumProps = media.medium_sample_point(med, pc, lams)
    let sa_a: f32 = spectrum.spec_avg(mp.sigma_a)
    let ss_a: f32 = spectrum.spec_avg(mp.sigma_s)
    let le_a: f32 = spectrum.spec_avg(mp.le)
    let ok1: bool = sa_a > 0.75 as f32
    let ok2: bool = ss_a > 2.5 as f32
    let ok3: bool = le_a > 0.0 as f32
    p5_chk(ok1)
    p5_chk(ok2)
    p5_chk(ok3)
    let ro: rec.Vec3f = linalg_shims.vec3_make(-0.5 as f32, 0.5 as f32, 0.5 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    media.medium_iter_init(med, ro, rd, 10.0 as f32, lams, iter)
    var tot_dt: f32 = 0.0 as f32
    var nseg: i32 = 0
    loop {
        let seg: rec.MajorantSeg = media.medium_iter_next(iter)
        let st0: f32 = seg.t_min
        let st1: f32 = seg.t_max
        if seg.valid == 0 {
            break
        }
        let tot_dt1: f32 = tot_dt + (st1 - st0)
        let nseg1: i32 = nseg + 1
        tot_dt = tot_dt1
        nseg = nseg1
    }
    let ok4: bool = nseg == 16
    let addt: f32 = ffi.fabs_f32(tot_dt - 1.0 as f32)
    let ok5: bool = addt < 0.001 as f32
    p5_chk(ok4)
    p5_chk(ok5)
    media.medium_free(med)
    p5_end()
}

// Second fog_neutral event, with a nonzero origin. Hash the same point
// as the CPU's o + d * t, rounding the displacement before the sum.
fn test_p5_point() {
    p5_begin(mem.literal("phase5/second_scatter_point"))
    let p: rec.Vec3f = ray_interaction.ray_at(rec.Vec3f { x: -0.4865855 as f32, y: -0.6153763 as f32, z: 1.5193783 as f32 }, rec.Vec3f { x: -0.8909258 as f32, y: -0.24332856 as f32, z: -0.38346118 as f32 }, 3.8063572 as f32)
    p5_chk(p.x == (-0.4865855 as f32 + (-0.8909258 as f32 * 3.8063572 as f32)))
    let oky: bool = p.y == (-0.6153763 as f32 + (-0.24332856 as f32 * 3.8063572 as f32))
    p5_chk(oky)
    p5_chk(p.z == (1.5193783 as f32 + (-0.38346118 as f32 * 3.8063572 as f32)))
    p5_end()
}

// At one sample the current CPU reference returns 0.22217296 at (9,6).
// Dropping the light normal/error before the medium shadow ray gives zero.
// The 32-spp (16,4) fixture separately checks the shared port stream (C,
// cpp, v4o); its hashed transmittance stream is not v4's uncontracted one.
fn check_p5_scatter(name: usize, source: usize, spp: i32, x: i32, y: i32, expected: f32) {
    check_p5_scatter_mode(name, source, spp, x, y, expected, false)
}

fn check_p5_scatter_mode(name: usize, source: usize, spp: i32, x: i32, y: i32, expected: f32, fixed_wavefront: bool) {
    var visit_fail: bool = false
    let scene_2: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let image: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    p5_begin(name)
    rgb2spec_init.colorspace_init_builtins()
    scene.scene_init(scene_2)
    let saved: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p5_vol.pbrt"), source)
    if saved != 0 {
        let parsed: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/pbrt_minst_p5_vol.pbrt"), scene_2)
        if parsed != 0 {
            let ready: i32 = scene.scene_finalize(scene_2)
            if ready != 0 {
                mem.store_i32(scene_2 + layout.PBRT_SCENE_SPP, spp)
                if fixed_wavefront {
                    mem.store_i32(scene_2 + layout.PBRT_SCENE_SEED, 11)
                    mem.store_i32(scene_2 + layout.PBRT_SCENE_OPTIONS_SEED, 11)
                    mem.store_i32(scene_2 + layout.PBRT_SCENE_DISABLED_JITTER_MASK, 3)
                    wavefront.render_wavefront_film(scene_2)
                } else {
                    volpath.render_volpath_film(scene_2)
                }
                let got: i32 = film_camera.film_to_image(scene_2 + layout.PBRT_SCENE_FILM, 1.0 as f32, image)
                if got != 0 {
                    let red: f32 = ffi.lml_img_get_channel(image, x, y, 0, 3)
                    let abs: f32 = ffi.fabs_f32(red - expected)
                    p5_chk(abs < 1e-5 as f32)
                    ffi.lml_img_free(image)
                } else {
                    visit_fail = true
                }
            } else {
                visit_fail = true
            }
        } else {
            visit_fail = true
        }
    } else {
        visit_fail = true
    }
    if visit_fail {
        p5_chk(false)
    }
    scene.scene_free(scene_2)
    p5_end()
}

fn img_avg_luma(img: usize) -> f32 {
    var y: i32 = 0
    var sy: f32 = 0.0 as f32
    while !(y >= 8) {
        var x: i32 = 0
        var sx: f32 = sy
        while !(x >= 8) {
            let r: f32 = ffi.lml_img_get_channel(img, x, y, 0, 3)
            let g: f32 = ffi.lml_img_get_channel(img, x, y, 1, 3)
            let b: f32 = ffi.lml_img_get_channel(img, x, y, 2, 3)
            let sx1: f32 = sx + ((r + g) + b)
            let x1: i32 = x + 1
            x = x1
            sx = sx1
        }
        let y1: i32 = y + 1
        y = y1
        sy = sx
    }
    return sy / 192.0 as f32
}

fn test_p5_volpath_wf() {
    let sc1: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let sc2: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let im1: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im2: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    p5_begin(mem.literal("phase5/volpath_wavefront_e2e_8"))
    rgb2spec_init.colorspace_init_builtins()
    let w_ok: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p5_vol.pbrt"), fixtures.s_vol_scene())
    p5_chk(w_ok != 0)
    scene.scene_init(sc1)
    parser.parse_scene_file(mem.literal("build/test_tmp/pbrt_minst_p5_vol.pbrt"), sc1)
    scene.scene_finalize(sc1)
    volpath.render_volpath_film(sc1)
    film_camera.film_to_image(sc1 + layout.PBRT_SCENE_FILM, 1.0 as f32, im1)
    let a1: f32 = img_avg_luma(im1)
    ffi.lml_img_free(im1)
    scene.scene_free(sc1)
    scene.scene_init(sc2)
    parser.parse_scene_file(mem.literal("build/test_tmp/pbrt_minst_p5_vol.pbrt"), sc2)
    scene.scene_finalize(sc2)
    wavefront.render_wavefront_film(sc2)
    film_camera.film_to_image(sc2 + layout.PBRT_SCENE_FILM, 1.0 as f32, im2)
    let a2: f32 = img_avg_luma(im2)
    ffi.lml_img_free(im2)
    scene.scene_free(sc2)
    let ok1: bool = a1 > 0.03125 as f32
    let ok2: bool = a2 > 0.03125 as f32
    let adiff: f32 = ffi.fabs_f32(a1 - a2)
    let ok3: bool = (adiff / a1) < 0.0625 as f32
    p5_chk(ok1)
    p5_chk(ok2)
    p5_chk(ok3)
    p5_end()
}

// A cloud emits one homogeneous segment even for point contact.
fn test_p5_cloud_intervals() {
    let med = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let iter = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    p5_begin(mem.literal("phase5/cloud_closed_intervals"))
    rgb2spec_init.colorspace_init_builtins()
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE)
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 3)
    linalg_shims.xform_identity(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    let one = rec.Vec3f { x: 1.0, y: 1.0, z: 1.0 }
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, rec.Bounds3f { lo: rec.zero_vec3f(), hi: one })
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB, one)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0)
    let lams = spectrum.swl_sample_visible(0.5).lambda
    let face = rec.Vec3f { x: 0.0, y: 0.5, z: 0.5 }
    let outward = rec.Vec3f { x: -1.0, y: 0.0, z: 0.0 }
    let inward = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    media.medium_iter_init(med, face, outward, 1.0, lams, iter)
    let at0 = media.medium_iter_next(iter)
    p5_chk(at0.valid == 1 && at0.t_min == 0.0 && at0.t_max == 0.0)
    p5_chk(mem.f32_bits(at0.t_max) == 0x80000000)
    p5_chk(at0.sigma_maj.x > 0.0)
    p5_chk(media.medium_iter_next(iter).valid == 0)

    // At x = -1 the robust ray offset advances by four steps below one.
    media.medium_iter_init(med, outward, inward, 1.0, lams, iter)
    let at_limit = media.medium_iter_next(iter)
    let prev = mem.f32_from_bits(0x3f7ffffc)
    p5_chk(at_limit.valid == 1 && at_limit.t_min == prev && at_limit.t_max == prev)
    media.medium_iter_init(med, face, inward, 0.0, lams, iter)
    p5_chk(media.medium_iter_next(iter).valid == 1)
    media.medium_iter_init(med, outward, inward, 0.5, lams, iter)
    p5_chk(media.medium_iter_next(iter).valid == 0)
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 0)
    media.medium_iter_init(med, face, inward, 0.0, lams, iter)
    p5_chk(media.medium_iter_next(iter).valid == 0)
    p5_end()

    p5_begin(mem.literal("phase5/cloud_stationary_ray"))
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 3)
    let center = rec.Vec3f { x: 0.5, y: 0.5, z: 0.5 }
    media.medium_iter_init(med, center, rec.zero_vec3f(), 3.0, lams, iter)
    let still = media.medium_iter_next(iter)
    p5_chk(still.valid == 1 && still.t_min == 0.0 && still.t_max == 3.0)

    // The sampler normalizes the same ray to a single point on the face.
    let mr = media.normalize_majorant_ray(rec.zero_vec3f(), 3.0)
    media.medium_iter_init(med, face, mr.d, mr.t_max, lams, iter)
    let normalized = media.medium_iter_next(iter)
    p5_chk(normalized.valid == 1 && normalized.t_min == 0.0 && normalized.t_max == 0.0)
    media.medium_iter_init(med, outward, mr.d, 3.0, lams, iter)
    p5_chk(media.medium_iter_next(iter).valid == 0)
    p5_end()

    p5_begin(mem.literal("phase5/medium_slab_overflow"))
    // A nonzero subnormal direction gives 0/d = 0 and d/d = 1.
    let tiny = ffi.lml_next_float_up(0.0)
    let grazing = rec.Vec3f { x: tiny, y: 0.0, z: 1.0 }
    media.medium_iter_init(med, face, grazing, 1.0, lams, iter)
    let along = media.medium_iter_next(iter)
    p5_chk(along.valid == 1 && along.t_min == 0.0 && along.t_max > 0.0)
    let small = rec.Vec3f { x: tiny, y: 0.0, z: 0.0 }
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, rec.Bounds3f { lo: small, hi: one })
    media.medium_iter_init(med, rec.zero_vec3f(), grazing, 1.0, lams, iter)
    let touch = media.medium_iter_next(iter)
    p5_chk(touch.valid == 1 && touch.t_min == 1.0 && touch.t_max == 1.0)
    p5_end()
}

fn test_p5_reg_media() {
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    p5_begin(mem.literal("phase5/reg_media_zerodir_nulldens"))
    rgb2spec_init.colorspace_init_builtins()
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
    let f14: usize = med + layout.PBRT_MEDIUM_DENSITY
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 1)
    linalg_shims.xform_identity(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    let bp0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let bp1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let b0: rec.Bounds3f = rec.Bounds3f { lo: bp0, hi: rec.zero_vec3f() }
    let bnd: rec.Bounds3f = vec.with_bounds3f_1(b0, bp1)
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, bnd)
    let sa: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let ss: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB, sa)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB, ss)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0 as f32)
    mem.store_i32(med + layout.PBRT_MEDIUM_NX, 2)
    mem.store_i32(med + layout.PBRT_MEDIUM_NY, 2)
    mem.store_i32(med + layout.PBRT_MEDIUM_NZ, 2)
    mem.store_usize(f14, 0)
    media.medium_build_majorant(med)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let pc: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let mp: rec.MediumProps = media.medium_sample_point(med, pc, lams)
    let sa_a: f32 = spectrum.spec_avg(mp.sigma_a)
    let ss_a: f32 = spectrum.spec_avg(mp.sigma_s)
    let ok_n0: bool = sa_a == 0.0 as f32
    let ok_n1: bool = ss_a == 0.0 as f32
    p5_chk(ok_n0)
    p5_chk(ok_n1)
    let rd_x: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    media.medium_iter_init(med, pc, rd_x, 5.0 as f32, lams, iter)
    let sn: rec.MajorantSeg = media.medium_iter_next(iter)
    p5_chk(sn.valid == 0)
    media.medium_free(med)
    let dg: usize = ffi.lml_alloc_zero(32 as i64)
    let dg_ok: bool = dg != 0
    p5_chk(dg_ok)
    if dg_ok {
        var gi: i64 = 0
        loop {
            mem.store_f32(dg + gi as usize * 4, 1.0 as f32)
            let gi1: i64 = gi + 1
            if !(gi1 < 8) {
                break
            }
            gi = gi1
        }
        mem.store_usize(f14, dg)
        media.medium_build_majorant(med)
        // The same collapsed interval never visits a grid cell.
        let outward = rec.Vec3f { x: -1.0, y: 0.0, z: 0.0 }
        media.medium_iter_init(med, bp0, outward, 1.0, lams, iter)
        p5_chk(media.medium_iter_next(iter).valid == 0)
        let rd_zero: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
        media.medium_iter_init(med, pc, rd_zero, 5.0 as f32, lams, iter)
        let sz: rec.MajorantSeg = media.medium_iter_next(iter)
        p5_chk(sz.valid == 0)
        let rd_nan: rec.Vec3f = linalg_shims.vec3_make(mem.f32_from_bits(0x7fc00000), 0.0 as f32, 0.0 as f32)
        media.medium_iter_init(med, pc, rd_nan, 5.0 as f32, lams, iter)
        let snan: rec.MajorantSeg = media.medium_iter_next(iter)
        p5_chk(snan.valid == 0)
        media.medium_free(med)
    }
    p5_end()
}

fn test_p5_reg_hair_inf() {
    p5_begin(mem.literal("phase5/reg_hair_np_inf"))
    let tail: f32 = bxdf.hair_np_eval(2.8125 as f32, 0, 0.03125 as f32, 1.0 as f32, 0.0 as f32, 0.0 as f32)
    let above: bool = tail > 2.6220578e-38 as f32
    p5_chk(above && (tail < 2.6221102e-38 as f32))
    let r_pinf: f32 = bxdf.hair_np_eval(mem.f32_from_bits(0x7f800000), 0, 0.25 as f32, 1.0 as f32, 0.5 as f32, 0.25 as f32)
    let r_ninf: f32 = bxdf.hair_np_eval(mem.f32_from_bits(0xff800000), 1, 0.25 as f32, 1.0 as f32, 0.5 as f32, 0.25 as f32)
    let r_nan: f32 = bxdf.hair_np_eval(mem.f32_from_bits(0x7fc00000), 2, 0.25 as f32, 1.0 as f32, 0.5 as f32, 0.25 as f32)
    let r_big: f32 = bxdf.hair_np_eval(1e8 as f32, 0, 0.25 as f32, 1.0 as f32, 0.5 as f32, 0.25 as f32)
    let ok0: bool = r_pinf == 0.0 as f32
    let ok1: bool = r_ninf == 0.0 as f32
    let ok2: bool = r_nan == 0.0 as f32
    let ok3a: bool = (r_big - r_big) == 0.0 as f32
    let ok3: bool = ok3a && (r_big >= 0.0 as f32)
    p5_chk(ok0)
    p5_chk(ok1)
    p5_chk(ok2)
    p5_chk(ok3)
    p5_end()
}

fn test_p5_grid_boundary_dda() {
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let sc_m: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p5_begin(mem.literal("phase5/grid_boundary_dda"))
    rgb2spec_init.colorspace_init_builtins()
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
    let f14: usize = med + layout.PBRT_MEDIUM_DENSITY
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 1)
    let tr: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -1.6 as f32, 5.0 as f32)
    linalg_shims.xform_translate(tr, med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    let bp0: rec.Vec3f = linalg_shims.vec3_make(-5.0 as f32, -1.0 as f32, -6.0 as f32)
    let bp1: rec.Vec3f = linalg_shims.vec3_make(5.0 as f32, 5.0 as f32, 3.0 as f32)
    let b0: rec.Bounds3f = rec.Bounds3f { lo: bp0, hi: rec.zero_vec3f() }
    let bnd: rec.Bounds3f = vec.with_bounds3f_1(b0, bp1)
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, bnd)
    let sa: rec.Vec3f = linalg_shims.vec3_make(0.1 as f32, 0.1 as f32, 0.1 as f32)
    let ss: rec.Vec3f = linalg_shims.vec3_make(0.15 as f32, 0.15 as f32, 0.15 as f32)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB, sa)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB, ss)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0 as f32)
    mem.store_i32(med + layout.PBRT_MEDIUM_NX, 2)
    mem.store_i32(med + layout.PBRT_MEDIUM_NY, 2)
    mem.store_i32(med + layout.PBRT_MEDIUM_NZ, 2)
    let dg: usize = ffi.lml_alloc_zero(32 as i64)
    let dg_ok: bool = dg != 0
    p5_chk(dg_ok)
    if dg_ok {
        var gi: i64 = 0
        loop {
            mem.store_f32(dg + gi as usize * 4, 1.0 as f32)
            let gi1: i64 = gi + 1
            if !(gi1 < 8) {
                break
            }
            gi = gi1
        }
        mem.store_usize(f14, dg)
        media.medium_build_majorant(med)
        let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
        let ro: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
        let rd: rec.Vec3f = linalg_shims.vec3_make(-0.42139026 as f32, 0.3436495 as f32, 0.83924687 as f32)
        media.medium_iter_init(med, ro, rd, 100.0 as f32, swl.lambda, iter)
        let s0: rec.MajorantSeg = media.medium_iter_next(iter)
        let s1: rec.MajorantSeg = media.medium_iter_next(iter)
        let s2: rec.MajorantSeg = media.medium_iter_next(iter)
        let ok_v0: bool = s0.valid != 0
        let ok_v1: bool = s1.valid != 0
        let ok_v2: bool = s2.valid != 0
        let ok_s0_0: bool = s0.t_min == 0.0 as f32
        let ok_s0_1: bool = s0.t_max == 0.07274743 as f32
        let ok_s1_0: bool = s1.t_min == 0.07274743 as f32
        let ok_s1_1: bool = s1.t_max == 0.14894195 as f32
        let ok_s2_0: bool = s2.t_min == 0.14894195 as f32
        let ok_s2_1: bool = s2.t_max == 0.81918573 as f32
        p5_chk(ok_v0)
        p5_chk(ok_v1)
        p5_chk(ok_v2)
        p5_chk(ok_s0_0)
        p5_chk(ok_s0_1)
        p5_chk(ok_s1_0)
        p5_chk(ok_s1_1)
        p5_chk(ok_s2_0)
        p5_chk(ok_s2_1)
        media.medium_free(med)
        scene.scene_init(sc_m)
        let w_ok: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p5_vol.pbrt"), mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 24 \"integer yresolution\" 16\nLookAt 0 1.6 -5  0 0.95 0.5  0 1 0\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [0.15 0.15 0.15] \"rgb sigma_a\" [0.10 0.10 0.10]\nMediumInterface \"fog\" \"fog\"\nCamera \"perspective\" \"float fov\" 36\nSampler \"sobol\" \"integer pixelsamples\" 32\nIntegrator \"volpath\" \"integer maxdepth\" 1\nWorldBegin\nMediumInterface \"fog\" \"fog\"\nLightSource \"point\" \"point3 from\" [-0.5 4 0] \"rgb I\" [22 21 20]\n"))
        let p_ok: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/pbrt_minst_p5_vol.pbrt"), sc_m)
        let wp_ok0: bool = w_ok != 0
        let wp_ok: bool = wp_ok0 && (p_ok != 0)
        p5_chk(wp_ok)
        if wp_ok {
            let meds: usize = mem.load_usize(sc_m + layout.PBRT_SCENE_MEDIA)
            let nmed: i32 = mem.load_i32(sc_m + layout.PBRT_SCENE_N_MEDIA)
            let has_m0: bool = nmed > 0
            let has_m: bool = has_m0 && (meds != 0)
            p5_chk(has_m)
            if has_m {
                let mi_r1p: usize = meds + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM + layout.TRANSFORM_INVERSE + layout.SQUARE_MATRIX4_ROWS + 16
                let mi_r1: rec.F32x4 = codec.read_f32x4(mi_r1p)
                p5_chk(mem.f32_bits(mi_r1.w) as i32 == 1070386380)
            }
        }
        scene.scene_free(sc_m)
    }
    p5_end()
}

fn test_p5_nanovdb_equal_area_light() {
    let rot: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let l2: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let img2: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let l16: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let img16: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let grid: usize = mem.stack(layout.PBRT_NANO_VDB_GRID_SIZE, 8)
    let acc: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    p5_begin(mem.literal("phase5/nanovdb_equal_area_light"))
    rgb2spec_init.colorspace_init_builtins()
    let uv0: rec.Vec2f = vec.with_vec2f_0(rec.Vec2f { x: 0.003921509 as f32, y: 0.56274414 as f32 }, 0.003921509 as f32)
    let ea0: rec.Vec3f = env_map.equal_area_square_to_sphere(uv0)
    let ok_ea0x: bool = ea0.x == -0.9750766 as f32
    let ok_ea0y: bool = ea0.y == 0.013615267 as f32
    let ok_ea0z: bool = ea0.z == -0.22145009 as f32
    p5_chk(ok_ea0x)
    p5_chk(ok_ea0y)
    p5_chk(ok_ea0z)
    let uv1: rec.Vec2f = vec.with_vec2f_0(rec.Vec2f { x: 0.49942938 as f32, y: 0.5612692 as f32 }, 0.49942938 as f32)
    let ea1: rec.Vec3f = env_map.equal_area_square_to_sphere(uv1)
    p5_chk(ea1.z == 0.9847033 as f32)
    linalg_shims.xform_rotate_deg(10.0 as f32, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rot)
    let rv: rec.Vec3f = linalg_shims.mat4_apply_vec(rot, rec.Vec3f { x: 0.125 as f32, y: 0.25 as f32, z: 0.875 as f32 })
    let ok_rvy: bool = rv.y == 0.09425977 as f32
    let ok_rvz: bool = rv.z == 0.90511876 as f32
    p5_chk(ok_rvy)
    p5_chk(ok_rvz)
    let lsz: i64 = layout.PBRT_LIGHT_SIZE as i64
    let isz: i64 = layout.PBRT_IMAGE_SIZE as i64
    mem.fill(l2, 0, lsz as usize)
    mem.fill(img2, 0, isz as usize)
    let im2_rc: i32 = ffi.lml_img_init(img2, 2, 1, 3, 2, 0)
    p5_chk(im2_rc != 0)
    ffi.lml_img_set_channel(img2, 0, 0, 0, 2.0 as f32)
    ffi.lml_img_set_channel(img2, 0, 0, 1, 2.0 as f32)
    ffi.lml_img_set_channel(img2, 0, 0, 2, 1.0 as f32)
    ffi.lml_img_set_channel(img2, 1, 0, 0, 0.25 as f32)
    ffi.lml_img_set_channel(img2, 1, 0, 1, 0.25 as f32)
    ffi.lml_img_set_channel(img2, 1, 0, 2, 0.25 as f32)
    let l2_im: usize = l2 + layout.PBRT_LIGHT_AUX
    mem.store_i32(l2 + layout.PBRT_LIGHT_KIND, 5)
    linalg_shims.xform_identity(l2 + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    mem.store_f32(l2 + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_usize(l2_im, img2)
    let wb_l: rec.Bounds3f = vec.with_bounds3f_1(rec.Bounds3f { lo: rec.Vec3f { x: -1.0 as f32, y: -1.0 as f32, z: -1.0 as f32 }, hi: rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32 } }, rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32 })
    light_setup.light_preprocess(l2, 0, wb_l)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let ls2: rec.LightLiSample = lights.light_sample_li(l2, 0, rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.25 as f32, y: 0.5 as f32 }, 0.0 as f32, lams, 0)
    let ok_l2v: bool = ls2.valid != 0
    let ok_l2p: bool = ls2.pdf == 0.1383956 as f32
    p5_chk(ok_l2v)
    p5_chk(ok_l2p)
    mem.store_usize(l2_im, 0)
    lights.light_free(l2)
    ffi.lml_img_free(img2)
    mem.fill(l16, 0, lsz as usize)
    mem.fill(img16, 0, isz as usize)
    let im16_rc: i32 = ffi.lml_img_init(img16, 16, 16, 3, 2, 0)
    p5_chk(im16_rc != 0)
    ffi.lml_img_set_channel(img16, 1, 7, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img16, 1, 7, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img16, 1, 7, 2, 1.0 as f32)
    let l16_im: usize = l16 + layout.PBRT_LIGHT_AUX
    mem.store_i32(l16 + layout.PBRT_LIGHT_KIND, 5)
    linalg_shims.xform_identity(l16 + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    mem.store_f32(l16 + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_usize(l16_im, img16)
    let wb_big: rec.Bounds3f = vec.with_bounds3f_1(rec.Bounds3f { lo: rec.Vec3f { x: -1000.5 as f32, y: 0.0 as f32, z: 0.0 as f32 }, hi: rec.Vec3f { x: 1000.5 as f32, y: 0.0 as f32, z: 0.0 as f32 } }, rec.Vec3f { x: 1000.5 as f32, y: 0.0 as f32, z: 0.0 as f32 })
    light_setup.light_preprocess(l16, 0, wb_big)
    let ls16: rec.LightLiSample = lights.light_sample_li(l16, 0, rec.Vec3f { x: 0.00018310547 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.zero_vec3f(), rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.0 as f32, lams, 0)
    let ls16_wi: rec.Vec3f = ls16.wi
    let ok_l16v: bool = ls16.valid != 0
    let ok_l16w: bool = ls16_wi.z == 0.234375 as f32
    let ok_l16p: bool = ls16.point.x == ((ls16_wi.x * 2001.0 as f32) + 0.00018310547 as f32)
    p5_chk(ok_l16v)
    p5_chk(ok_l16w)
    p5_chk(ok_l16p)
    mem.store_usize(l16_im, 0)
    lights.light_free(l16)
    ffi.lml_img_free(img16)
    let rc_nv: i32 = nanovdb.nanovdb_read_mem(fixtures.nvdb_fix(), 695, mem.literal("density"), grid)
    let nv_ok: bool = rc_nv == 1
    p5_chk(nv_ok)
    if nv_ok {
        nanovdb.nanovdb_accessor_init(acc, grid)
        let s_zyx: f32 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc, rec.Vec3f { x: 2.125 as f32, y: 2.375 as f32, z: 2.625 as f32 })
        p5_chk(s_zyx == 0.54218745 as f32)
        mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
        mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 4)
        linalg_shims.xform_identity(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
        let nv_wb: rec.Bounds3f = nanovdb.nanovdb_world_bounds_f32(grid)
        codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, nv_wb)
        mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0 as f32)
        mem.store_usize(med + layout.PBRT_MEDIUM_DENSITY, grid)
        media.medium_build_majorant(med)
        let mg_ptr: usize = mem.load_usize(med + layout.PBRT_MEDIUM_MAJORANT_GRID)
        let mg_ok: bool = mg_ptr != 0
        p5_chk(mg_ok)
        if mg_ok {
            let c1_v: f32 = mem.load_f32(mg_ptr + 4)
            p5_chk(c1_v == 5.0 as f32)
            ffi.lml_free(mg_ptr)
        }
        nanovdb.nanovdb_free(grid)
    }
    p5_end()
}

pub fn test_phase5_all() {
    test_p5_shapes()
    test_p5_curve_extreme()
    test_p5_curve()
    test_p5_hair()
    test_p5_media()
    test_p5_point()
    check_p5_scatter(mem.literal("phase5/medium_first_scatter"), mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 24 \"integer yresolution\" 16\nLookAt 0 1.6 -5  0 0.95 0.5  0 1 0\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [0.15 0.15 0.15] \"rgb sigma_a\" [0.10 0.10 0.10]\nMediumInterface \"fog\" \"fog\"\nCamera \"perspective\" \"float fov\" 36\nSampler \"sobol\" \"integer pixelsamples\" 32\nIntegrator \"volpath\" \"integer maxdepth\" 1\nWorldBegin\nMediumInterface \"fog\" \"fog\"\nLightSource \"point\" \"point3 from\" [-0.5 4 0] \"rgb I\" [22 21 20]\n"), 32, 16, 4, 0.030395608 as f32)
    check_p5_scatter(mem.literal("phase5/medium_triangle_shadow"), mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 24 \"integer yresolution\" 16\nLookAt 0 1.6 -5  0 0.95 0.5  0 1 0\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [0.10 0.15 0.2] \"rgb sigma_a\" [0.15 0.10 0.05]\nMediumInterface \"fog\" \"fog\"\nCamera \"perspective\" \"float fov\" 36\nSampler \"sobol\" \"integer pixelsamples\" 32\nIntegrator \"volpath\" \"integer maxdepth\" 1\nWorldBegin\nMediumInterface \"fog\" \"fog\"\nAttributeBegin\n    AreaLightSource \"diffuse\" \"rgb L\" [12 10 8] \"bool twosided\" true\n    Shape \"trianglemesh\" \"point3 P\" [-2 4 -1  1 4 -1  1 4 1] \"integer indices\" [0 1 2]\nAttributeEnd\n"), 32, 16, 4, 0.022152206 as f32)
    check_p5_scatter(mem.literal("phase5/subsurface_filter"), mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 16 \"integer yresolution\" 16\nLookAt 0 0 -4 0 0 0 0 1 0\nCamera \"perspective\" \"float fov\" 35\nIntegrator \"volpath\" \"integer maxdepth\" 1\nSampler \"halton\" \"integer pixelsamples\" 1\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [1 1 1]\nTexture \"skin\" \"spectrum\" \"checkerboard\" \"float uscale\" 128 \"float vscale\" 128 \"rgb tex1\" [.125 .125 .125] \"rgb tex2\" [.875 .875 .875]\nMaterial \"subsurface\" \"texture reflectance\" \"skin\" \"rgb mfp\" [.04 .04 .04] \"float eta\" 1.33\nShape \"sphere\"\n"), 1, 5, 6, 0.8506495 as f32)
    check_p5_scatter(mem.literal("phase5/triangle_shadow_cpu"), mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 24 \"integer yresolution\" 16\nLookAt 0 1.6 -5  0 0.95 0.5  0 1 0\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [0.10 0.15 0.2] \"rgb sigma_a\" [0.15 0.10 0.05]\nMediumInterface \"fog\" \"fog\"\nCamera \"perspective\" \"float fov\" 36\nSampler \"sobol\" \"integer pixelsamples\" 32\nIntegrator \"volpath\" \"integer maxdepth\" 1\nWorldBegin\nMediumInterface \"fog\" \"fog\"\nAttributeBegin\n    AreaLightSource \"diffuse\" \"rgb L\" [12 10 8] \"bool twosided\" true\n    Shape \"trianglemesh\" \"point3 P\" [-2 4 -1  1 4 -1  1 4 1] \"integer indices\" [0 1 2]\nAttributeEnd\n"), 1, 9, 6, 0.22217296 as f32)
    // Fixed pixel and wavelength samples keep the shadow ray constant
    // across the empty interface before the first diffuse surface.
    check_p5_scatter_mode(mem.literal("phase5/wavefront_shadow_stream"), mem.literal("Film \"rgb\" \"bool savefp16\" false \"integer xresolution\" 19 \"integer yresolution\" 13\nPixelFilter \"box\"\nLookAt 0 0 0  0 0 1  0 1 0\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"rgb sigma_s\" [0 0 0] \"rgb sigma_a\" [0.25 0.25 0.25]\nCamera \"perspective\" \"float fov\" 24\nSampler \"independent\" \"integer pixelsamples\" 32\nIntegrator \"volpath\" \"integer maxdepth\" 1\nWorldBegin\nAttributeBegin\nMaterial \"interface\"\nShape \"disk\" \"float height\" 0.5 \"float radius\" 8\nAttributeEnd\nLightSource \"point\" \"point3 from\" [0 0 1] \"rgb I\" [30 30 30]\nMediumInterface \"fog\" \"\"\nMaterial \"diffuse\" \"rgb reflectance\" [0.5 0.5 0.5]\nShape \"disk\" \"float height\" 3 \"float radius\" 8\n"), 32, 9, 6, 0.9550768733024597, true)
    test_p5_volpath_wf()
    test_p5_cloud_intervals()
    test_p5_reg_media()
    test_p5_reg_hair_inf()
    test_p5_grid_boundary_dda()
    test_p5_nanovdb_equal_area_light()
}
