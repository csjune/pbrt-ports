use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use formats.image_io
use formats.nanovdb
use formats.ptex
use numeric.linalg_shims
use numeric.sampling
use render.film_camera
use render.media
use std.native as mem
use tables.fixtures

fn ie_begin(n: usize) {
    mem.store_usize(fixtures.ie_name(), n)
    mem.store_i32(fixtures.ie_ok(), 1)
}

fn ie_check(cond: bool) {
    if cond {
        return
    }
    mem.store_i32(fixtures.ie_ok(), 0)
}

fn ie_end() {
    let nm: usize = mem.load_usize(fixtures.ie_name())
    let ok_value: i32 = mem.load_i32(fixtures.ie_ok())
    ffi.lml_test_record(nm, ok_value)
}

fn ie_near(a: f64, b: f64, tol: f64) -> bool {
    let ad: f64 = ffi.fabs_f64(a - b)
    return ad <= tol
}

fn ie_f32_bits_eq(v: f64, exp_bits: i32) -> bool {
    return mem.f32_bits(v as f32) as i32 == exp_bits
}

fn t_ptex_real() {
    let pt: usize = mem.stack(layout.PBRT_PTEX_SIZE, 8)
    let ru: usize = mem.stack(4, 4)
    let rv: usize = mem.stack(4, 4)
    let px: usize = mem.stack(24, 8)
    ie_begin(mem.literal("io_ext/ptex_real_test_ptx"))
    let ok_value: i32 = ptex.ptex_open(mem.literal("tests/data/test.ptx"), pt)
    let ob: bool = ok_value != 0
    ie_check(ob)
    if ob {
        let nf: i32 = ptex.ptex_num_faces(pt)
        let nc: i32 = ptex.ptex_num_channels(pt)
        let mt: i32 = ptex.ptex_mesh_type(pt)
        let dt: i32 = ptex.ptex_data_type(pt)
        let k0: bool = nf == 4
        let k1: bool = nc == 3
        let k2: bool = mt == 1
        let k3: bool = dt == 3
        ie_check(k0)
        ie_check(k1)
        ie_check(k2)
        ie_check(k3)
        let rok: i32 = ptex.ptex_face_resolution(pt, 0, ru, rv)
        let ruv: i32 = mem.load_i32(ru)
        let rvv: i32 = mem.load_i32(rv)
        let kr0: bool = rok != 0
        let kr1: bool = ruv == 16
        let kr2: bool = rvv == 16
        ie_check(kr0)
        ie_check(kr1)
        ie_check(kr2)
        let p1: usize = px + 8
        let p2: usize = px + 16
        ptex.ptex_get_face_constant(pt, 0, 0, 3, px)
        let c0: f64 = mem.load_f64(px)
        let c1: f64 = mem.load_f64(p1)
        let c2: f64 = mem.load_f64(p2)
        let kc0: bool = ie_near(c0, 0.234375, 9.999999747378752e-6)
        let kc1: bool = ie_near(c1, 0.5124997496604919, 9.999999747378752e-6)
        let kc2: bool = ie_near(c2, 0.513714611530304, 9.999999747378752e-6)
        ie_check(kc0)
        ie_check(kc1)
        ie_check(kc2)
        ptex.ptex_get_pixel(pt, 0, 0, 0, 0, 3, px)
        let v00_r: f64 = mem.load_f64(px)
        let v00_g: f64 = mem.load_f64(p1)
        let v00_b: f64 = mem.load_f64(p2)
        let kp0: bool = ie_near(v00_r, 0.0, 9.999999974752427e-7)
        let kp1: bool = ie_near(v00_g, 0.20000000298023224, 9.999999747378752e-6)
        let kp2: bool = ie_near(v00_b, 0.5, 9.999999974752427e-7)
        ie_check(kp0)
        ie_check(kp1)
        ie_check(kp2)
        ptex.ptex_get_pixel(pt, 0, 8, 8, 0, 3, px)
        let v88_r: f64 = mem.load_f64(px)
        let v88_g: f64 = mem.load_f64(p1)
        let v88_b: f64 = mem.load_f64(p2)
        let kp3: bool = ie_near(v88_r, 0.25, 9.999999974752427e-7)
        let kp4: bool = ie_near(v88_g, 0.5333333611488342, 9.999999747378752e-5)
        let kp5: bool = ie_near(v88_b, 0.8957399725914001, 9.999999747378752e-5)
        ie_check(kp3)
        ie_check(kp4)
        ie_check(kp5)
        ptex.ptex_get_pixel(pt, 3, 15, 15, 0, 3, px)
        let v3_r: f64 = mem.load_f64(px)
        let v3_g: f64 = mem.load_f64(p1)
        let kp6: bool = ie_near(v3_r, 1.068750023841858, 9.999999747378752e-5)
        let kp7: bool = ie_near(v3_g, 0.824999988079071, 9.999999747378752e-5)
        ie_check(kp6)
        ie_check(kp7)
        ptex.ptex_eval_point(pt, 0, 0.53125, 0.53125, 0, 3, px)
        let pr0: f64 = mem.load_f64(px)
        let k_pt: bool = ie_near(pr0, 0.25, 9.999999974752427e-7)
        ie_check(k_pt)
        ptex.ptex_eval_bilinear(pt, 0, 0.53125, 0.53125, 0, 3, px)
        let br0: f64 = mem.load_f64(px)
        let k_bl: bool = ie_near(br0, 0.25, 9.999999974752427e-7)
        ie_check(k_bl)
        let eb_edge: i32 = ptex.ptex_eval_bilinear(pt, 0, 0.53125, 0.0, 0, 3, px)
        let be_ok: bool = eb_edge != 0
        let be_r: f64 = mem.load_f64(px)
        let be_gt: bool = be_r > 0.0
        ie_check(be_ok)
        ie_check(be_gt)
        ptex.ptex_eval_filtered(pt, 0, 0.5, 0.5, 1.0, 0.0, 0.0, 1.0, 0, 3, px)
        let fr0: f64 = mem.load_f64(px)
        let k_fl: bool = ie_near(fr0, 0.234375, 9.999999747378752e-6)
        ie_check(k_fl)
        let rgb: rec.Vec3f = ptex.ptex_eval_rgb(pt, 1, 0.5, 0.5, 0.25, 0.0, 0.0, 0.25)
        let rgbr: f64 = rgb.x
        let k_rgb0: bool = rgbr > 0.25
        let k_rgb1: bool = rgbr < 0.75
        ie_check(k_rgb0)
        ie_check(k_rgb1)
        ptex.ptex_free(pt)
    }
    ie_end()
}

fn t_ptex_synth() {
    let pt: usize = mem.stack(layout.PBRT_PTEX_SIZE, 8)
    let px: usize = mem.stack(16, 8)
    let bad_buf: usize = mem.stack(64, 4)
    ie_begin(mem.literal("io_ext/ptex_synth_tiled_tri_err"))
    let p1: usize = px + 8
    let ok1: i32 = ptex.ptex_open_mem(fixtures.c_ptex_synth(), 301, pt)
    let b1: bool = ok1 != 0
    ie_check(b1)
    if b1 {
        ptex.ptex_get_face_constant(pt, 0, 0, 2, px)
        let ec0: f64 = mem.load_f64(px)
        let k_ec: bool = ie_near(ec0, 0.5, 0.009999999776482582)
        ie_check(k_ec)
        ptex.ptex_get_pixel(pt, 0, 3, 3, 0, 2, px)
        let f0r: f64 = mem.load_f64(px)
        let f0g: f64 = mem.load_f64(p1)
        let kf0: bool = ie_near(f0r, 1.0, 9.999999974752427e-7)
        let kf1: bool = ie_near(f0g, 0.0, 9.999999974752427e-7)
        ie_check(kf0)
        ie_check(kf1)
        ptex.ptex_get_pixel(pt, 1, 0, 0, 0, 2, px)
        let t0r: f64 = mem.load_f64(px)
        let t0g: f64 = mem.load_f64(p1)
        let e20: f64 = 20.0 * 0.003921568859368563
        let e40: f64 = 40.0 * 0.003921568859368563
        let kt0: bool = ie_near(t0r, e20, 9.999999747378752e-6)
        let kt1: bool = ie_near(t0g, e40, 9.999999747378752e-6)
        ie_check(kt0)
        ie_check(kt1)
        ptex.ptex_get_pixel(pt, 1, 3, 1, 0, 2, px)
        let t1r: f64 = mem.load_f64(px)
        let kt2: bool = ie_near(t1r, 80.0 * 0.003921568859368563, 9.999999747378752e-6)
        ie_check(kt2)
        ptex.ptex_get_pixel(pt, 1, 1, 3, 0, 2, px)
        let t2r: f64 = mem.load_f64(px)
        let kt3: bool = ie_near(t2r, 70.0 * 0.003921568859368563, 9.999999747378752e-6)
        ie_check(kt3)
        ptex.ptex_get_pixel(pt, 1, 3, 3, 0, 2, px)
        let t3r: f64 = mem.load_f64(px)
        let kt4: bool = ie_near(t3r, 200.0 * 0.003921568859368563, 9.999999747378752e-6)
        ie_check(kt4)
        ptex.ptex_eval_bilinear(pt, 1, 0.5, 2.5, 0, 2, px)
        let blv: f64 = mem.load_f64(px)
        let k_blk: bool = ie_near(blv, 0.0, 0.0)
        ie_check(k_blk)
        ptex.ptex_eval_bilinear(pt, 1, 1.125, 0.125, 0, 2, px)
        let prv: f64 = mem.load_f64(px)
        let k_per: bool = ie_near(prv, e20, 9.999999747378752e-6)
        ie_check(k_per)
        let oob: i32 = ptex.ptex_get_pixel(pt, 99, 0, 0, 0, 1, px)
        ie_check(oob == 0)
        ptex.ptex_free(pt)
    }
    let ok2: i32 = ptex.ptex_open_mem(fixtures.c_ptex_tri(), 169, pt)
    let b2: bool = ok2 != 0
    ie_check(b2)
    if b2 {
        let tmt: i32 = ptex.ptex_mesh_type(pt)
        let tdt: i32 = ptex.ptex_data_type(pt)
        let ktm: bool = tmt == 0
        let ktd: bool = tdt == 2
        ie_check(ktm)
        ie_check(ktd)
        ptex.ptex_eval_point(pt, 0, 0.10000000149011612, 0.10000000149011612, 0, 1, px)
        let tv1: f64 = mem.load_f64(px)
        let k_ev: bool = ie_near(tv1, 0.5, 0.0)
        ie_check(k_ev)
        ptex.ptex_eval_point(pt, 0, 0.20000000298023224, 0.20000000298023224, 0, 1, px)
        let tv2: f64 = mem.load_f64(px)
        let k_od: bool = ie_near(tv2, 0.75, 0.0)
        ie_check(k_od)
        ptex.ptex_free(pt)
    }
    let em1: i32 = ptex.ptex_open(mem.literal("build/test_tmp/no_such_1.ptx"), pt)
    ie_check(em1 == 0)
    codec.write_byte_array64(bad_buf, rec.zero_byte_array64())
    let em2: i32 = ptex.ptex_open_mem(bad_buf, 64, pt)
    ie_check(em2 == 0)
    ie_end()
}

fn nvdb_test_leaf_val(i: i32, j: i32, k: i32) -> f64 {
    let j8: i32 = j << 3
    let k64: i32 = k << 6
    let rd: f64 = ((((i + j8) + k64) as f32 * 0.01 as f32) + 0.5 as f32) as f64
    return rd
}

fn nvdb_make_test_grid(gclass: i32, gtype: i32) -> usize {
    let b: usize = ffi.lml_alloc_zero(307296)
    mem.store_i64(b, 3477417000310825294)
    mem.store_i32(b + 28, 1)
    mem.store_i64(b + 32, 307296)
    mem.store_f32(b + 332, 2.0 as f32)
    mem.store_f32(b + 348, 2.0 as f32)
    mem.store_f32(b + 364, 2.0 as f32)
    mem.store_f32(b + 368, 1.0 as f32)
    mem.store_f64(b + 560, 1.0)
    mem.store_f64(b + 584, 5.0)
    mem.store_f64(b + 592, 4.0)
    mem.store_f64(b + 600, 4.0)
    mem.store_i32(b + 632, gclass)
    mem.store_i32(b + 636, gtype)
    mem.store_i64(b + 696, 64)
    mem.store_i64(b + 728, 512)
    mem.store_i32(b + 748, 7)
    mem.store_i32(b + 752, 7)
    mem.store_i32(b + 756, 7)
    mem.store_i32(b + 760, 3)
    mem.store_f32(b + 764, 0.25 as f32)
    mem.store_f32(b + 768, 0.0 as f32)
    mem.store_f32(b + 772, 10.0 as f32)
    mem.store_i64(b + 808, 160)
    mem.store_i64(b + 832, 4398046511104)
    mem.store_i32(b + 848, 1)
    mem.store_f32(b + 852, 3.0 as f32)
    mem.store_f32(b + 884, 99.0 as f32)
    mem.store_i64(b + 5024, 1)
    mem.store_i64(b + 9152, 270400)
    mem.store_f32(b + 17344, 5.0 as f32)
    mem.store_i64(b + 271840, 1)
    mem.store_i64(b + 272384, 33856)
    mem.store_f32(b + 274432, 7.0 as f32)
    var i: i32 = 0
    while !(i >= 8) {
        var j: i32 = 0
        while !(j >= 8) {
            var k: i32 = 0
            loop {
                let val: f64 = nvdb_test_leaf_val(i, j, k)
                let is: i32 = i << 6
                let vp: usize = b + (305248 + (((is | (j << 3)) | k) as u32 as i64 << 2)) as usize
                mem.store_f32(vp, val as f32)
                let k1: i32 = k + 1
                if !(k1 < 8) {
                    break
                }
                k = k1
            }
            let j1: i32 = j + 1
            j = j1
        }
        let i1: i32 = i + 1
        i = i1
    }
    return b
}

// Wrap two grids ("temperature" and "density") into a NanoVDB file buffer with codec (0=raw, 1=ZIP, 2=BLOSC).
fn nvdb_make_test_file(codec_value: i16, g1: usize, g2: usize, out_len: usize) -> usize {
    let zlen1: usize = mem.stack(8, 8)
    let zlen2: usize = mem.stack(8, 8)
    let is_zip: bool = codec_value == 1
    var pay1: usize = 0
    var pay2: usize = 0
    var fsz1: i64 = 0
    var fsz2: i64 = 0
    var zl1_u: i64 = 0
    var zl2_u: i64 = 0
    if is_zip {
        let zbuf1: usize = ffi.lml_alloc_zero(320000)
        let zbuf2: usize = ffi.lml_alloc_zero(320000)
        ffi.lml_zlib_compress(g1, 307296, zbuf1, 320000, zlen1)
        ffi.lml_zlib_compress(g2, 307296, zbuf2, 320000, zlen2)
        let zl1: i64 = mem.load_i64(zlen1)
        let zl2: i64 = mem.load_i64(zlen2)
        let f1z: i64 = zl1 + 8
        let f2z: i64 = zl2 + 8
        pay1 = zbuf1
        pay2 = zbuf2
        fsz1 = f1z
        fsz2 = f2z
        zl1_u = zl1
        zl2_u = zl2
    } else {
        pay1 = g1
        pay2 = g2
        fsz1 = 307296
        fsz2 = 307296
        zl1_u = 0
        zl2_u = 0
    }
    let tot: i64 = (388 + fsz1) + fsz2
    let fbuf: usize = ffi.lml_alloc_zero(tot)
    mem.store_i64(fbuf, 3477417000310825294)
    mem.store_i32(fbuf + 8, 67111939)
    mem.store_i16(fbuf + 12, 2)
    mem.store_i16(fbuf + 14, codec_value)
    let k_temp: i64 = nanovdb.nanovdb_string_hash(mem.literal("temperature"))
    mem.store_i64(fbuf + 16, 307296)
    mem.store_i64(fbuf + 24, fsz1)
    mem.store_i64(fbuf + 32, k_temp)
    mem.store_i32(fbuf + 152, 12)
    mem.copy(fbuf + 192, mem.literal("temperature"), 12 as usize)
    let k_dens: i64 = nanovdb.nanovdb_string_hash(mem.literal("density"))
    mem.store_i64(fbuf + 204, 307296)
    mem.store_i64(fbuf + 212, fsz2)
    mem.store_i64(fbuf + 220, k_dens)
    mem.store_i32(fbuf + 340, 8)
    mem.copy(fbuf + 380, mem.literal("density"), 8 as usize)
    let d1: usize = fbuf + 388
    let d2: usize = fbuf + (388 + fsz1) as usize
    if is_zip {
        mem.store_i64(d1, zl1_u)
        mem.copy(d1 + 8, pay1, zl1_u as usize)
        mem.store_i64(d2, zl2_u)
        mem.copy(d2 + 8, pay2, zl2_u as usize)
        ffi.lml_free(pay1)
        ffi.lml_free(pay2)
    } else {
        mem.copy(d1, pay1, 307296 as usize)
        mem.copy(d2, pay2, 307296 as usize)
    }
    mem.store_i64(out_len, tot)
    return fbuf
}

fn check_majorant_range(length: f64) {
    let d = rec.Vec3f { x: 0.0, y: length, z: 0.0 }
    let hit = rec.Vec3f { x: 0.0, y: 0.5 * length, z: 0.0 }
    ie_check(media.shadow_boundary_parameter(rec.zero_vec3f(), d, hit) == 0.5)
    ie_check(media.shadow_boundary_parameter(hit, d, hit) == 0.0)
    let mr = media.normalize_majorant_ray(d, 1.0 / length)
    ie_check(mr.d.y == 1.0)
    ie_check(mr.t_max == 1.0)
}

// The origin maps to voxel (1,1,1). Its y and z faces coincide.
fn nvdb_tracking_checks(grid: usize, acc: usize) {
    let med = mem.stack(layout.PBRT_MEDIUM_SIZE, 32)
    let rng = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let rng_ref = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let L = mem.stack(32, 32)
    let rl = mem.stack(32, 32)
    let t = mem.stack(8, 8)
    let g = mem.stack(8, 8)
    let tr = mem.stack(8, 8)
    let out_rl = mem.stack(8, 8)
    let out_ru = mem.stack(8, 8)
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE)
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 4)
    ffi.lml_xform_identity_f64(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, nanovdb.nanovdb_world_bounds_f32(grid))
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB, rec.Vec3f { x: 0.25, y: 0.25, z: 0.25 })
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB, rec.Vec3f { x: 0.75, y: 0.75, z: 0.75 })
    mem.store_f64(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0)
    mem.store_f64(med + layout.PBRT_MEDIUM_G, 0.125)
    mem.store_usize(med + layout.PBRT_MEDIUM_DENSITY, grid)
    media.medium_build_majorant(med)
    media.medium_bake(med)
    let ro = rec.Vec3f { x: 1.5, y: 0.5, z: 0.5 }
    let rd = rec.Vec3f { x: 0.0, y: 0.7071067811865476, z: 0.7071067811865476 }
    let lam = rec.F64x4 { x: 550.0, y: 550.0, z: 550.0, w: 550.0 }
    let one = rec.F64x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }
    codec.write_f64x4(L, rec.zero_f64x4())
    codec.write_f64x4(rl, one)
    mem.store_f64(t, -1.0)
    mem.store_f64(g, -1.0)
    let tiny = 4.0 * mem.f64_from_bits(0x0010000000000000)
    check_majorant_range(tiny)
    check_majorant_range(1.0 / tiny)
    check_majorant_range(8.0)
    // An exact endpoint cannot select a zero-probability null event.
    ie_check(media.medium_event_mode(0.25, 0.75, 1.0, 1.0) == 1)
    // Wavefront uses its prefetched variate at the immediate event.
    sampling.seed_medium_rng(rng, 0.25, 0.75)
    sampling.seed_medium_rng(rng_ref, 0.25, 0.75)
    let sc = media.medium_nvdb_delta_track_achrom_emit(med, ro, rd, 0.03125, 0.0, 0.3125, acc, 0, rng, lam, 0, one, one, L, t, rl, g)
    film_camera.rng_uniform_f32(rng_ref)
    ie_check(sc == 1)
    ie_check(mem.load_f64(t) == 0.0)
    ie_check(mem.load_f64(g) == 0.125)
    ie_check(mem.load_i64(rng_ref) == mem.load_i64(rng))
    // A null event prefetches the next mode and updates the MIS weight.
    sampling.seed_medium_rng(rng, 0.25, 0.75)
    let nc = media.medium_nvdb_delta_track_achrom_emit(med, ro, rd, 0.03125, 0.0, 0.96875, acc, 0, rng, lam, 0, one, one, L, t, rl, g)
    film_camera.rng_uniform_f32(rng_ref)
    film_camera.rng_uniform_f32(rng_ref)
    ie_check(nc == 0)
    ie_check(mem.load_i64(rng_ref) == mem.load_i64(rng))
    ie_check(mem.load_f64(rl) > 1.0)
    // Two simultaneous crossings yield three positive-majorant segments
    // including one zero-length segment, plus the initial draw.
    sampling.seed_medium_rng(rng, 0.25, 0.75)
    let hit = media.medium_nvdb_ratio_track_achrom(med, ro, rd, 0.09375, acc, rng, 1.0, 1.0, 1.0, tr, out_rl, out_ru)
    film_camera.rng_uniform_f32(rng_ref)
    ie_check(hit == 1)
    ie_check(mem.load_i64(rng_ref) == mem.load_i64(rng))
    ie_check(mem.load_f64(tr) == 1.0)

    // PCG (2,3) forces a null event, a long next flight and roulette survival.
    // Two ULPs above 1/20 is above 0.05f in FP32 but below it in FP64.
    let initial = ffi.lml_next_double_up(ffi.lml_next_double_up(1.0 / 20.0))
    ie_check(initial < media.shadow_roulette_cutoff())
    mem.store_i64(rng, 2)
    mem.store_i64(rng + 8, 3)
    mem.store_i64(rng_ref, 2)
    mem.store_i64(rng_ref + 8, 3)
    let rr_hit = media.medium_nvdb_ratio_track_achrom(med, ro, rd, 0.03125, acc, rng, initial, 0.0, 1.0, tr, out_rl, out_ru)
    film_camera.rng_uniform_f32(rng_ref)
    film_camera.rng_uniform_f32(rng_ref)
    film_camera.rng_uniform_f32(rng_ref)
    film_camera.rng_uniform_f32(rng_ref)
    ie_check(rr_hit == 1)
    ie_check(mem.load_i64(rng_ref) == mem.load_i64(rng))
    ie_check(mem.load_f64(tr) == 4.0 * (initial * mem.load_f64(out_ru)))
    mem.store_usize(med + layout.PBRT_MEDIUM_DENSITY, 0)
    media.medium_free(med)
}

fn t_nanovdb() {
    let grid: usize = mem.stack(layout.PBRT_NANO_VDB_GRID_SIZE, 8)
    let acc: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let flen: usize = mem.stack(8, 8)
    let wmin: usize = mem.stack(24, 8)
    let wmax: usize = mem.stack(24, 8)
    let imin: usize = mem.stack(12, 4)
    let imax: usize = mem.stack(12, 4)
    let emin: usize = mem.stack(8, 8)
    let emax: usize = mem.stack(8, 8)
    ie_begin(mem.literal("io_ext/nanovdb_uncomp_zip_triln"))
    let hd: i64 = nanovdb.nanovdb_string_hash(mem.literal("density"))
    let he: i64 = nanovdb.nanovdb_string_hash(fixtures.s_empty())
    let kh0: bool = hd == 9184452543000
    let kh1: bool = he == 0
    ie_check(kh0)
    ie_check(kh1)
    let g1: usize = nvdb_make_test_grid(2, 1)
    let g2: usize = nvdb_make_test_grid(2, 1)
    var cod: i16 = 0
    loop {
        let fbuf: usize = nvdb_make_test_file(cod, g1, g2, flen)
        let fl: i64 = mem.load_i64(flen)
        let miss: i32 = nanovdb.nanovdb_read_mem(fbuf, fl, mem.literal("velocity"), grid)
        ie_check(miss == 0)
        let ok_value: i32 = nanovdb.nanovdb_read_mem(fbuf, fl, mem.literal("density"), grid)
        ffi.lml_free(fbuf)
        let ob: bool = ok_value != 0
        ie_check(ob)
        if ob {
            let gt: i32 = nanovdb.nanovdb_grid_type(grid)
            let gc: i32 = nanovdb.nanovdb_grid_class(grid)
            let av: i64 = nanovdb.nanovdb_active_voxel_count(grid)
            let kgt: bool = gt == 1
            let kgc: bool = gc == 2
            let kav: bool = av == 512
            ie_check(kgt)
            ie_check(kgc)
            ie_check(kav)
            let v_123: f64 = nanovdb.nanovdb_get_value(grid, 1, 2, 3)
            let e_123: f64 = nvdb_test_leaf_val(1, 2, 3)
            ie_check(v_123 == e_123)
            let v_777: f64 = nanovdb.nanovdb_get_value(grid, 7, 7, 7)
            let e_777: f64 = nvdb_test_leaf_val(7, 7, 7)
            ie_check(v_777 == e_777)
            let v_lo: f64 = nanovdb.nanovdb_get_value(grid, 8, 0, 0)
            let v_lo0: f64 = nanovdb.nanovdb_get_value(grid, 16, 0, 0)
            let v_up: f64 = nanovdb.nanovdb_get_value(grid, 130, 3, 4)
            let v_rt: f64 = nanovdb.nanovdb_get_value(grid, 4113, 5, 9)
            let v_bg1: f64 = nanovdb.nanovdb_get_value(grid, -1, 0, 0)
            let v_bg2: f64 = nanovdb.nanovdb_get_value(grid, 0, 4096, 0)
            let kv2: bool = v_lo == 7.0
            let kv3: bool = v_lo0 == 0.0
            let kv4: bool = v_up == 5.0
            let kv5: bool = v_rt == 3.0
            let kv6: bool = v_bg1 == 0.25
            let kv7: bool = v_bg2 == 0.25
            ie_check(kv2)
            ie_check(kv3)
            ie_check(kv4)
            ie_check(kv5)
            ie_check(kv6)
            ie_check(kv7)
            nanovdb.nanovdb_accessor_init(acc, grid)
            var an: i32 = 0
            var rng: i32 = 123456789
            loop {
                let rng1: i32 = (rng * 1664525) + 1013904223
                let rng2: i32 = (rng1 * 1664525) + 1013904223
                let rng3: i32 = (rng2 * 1664525) + 1013904223
                let qx: i32 = (rng1 as u32 % 300 as u32) as i32 - 20
                let qy: i32 = (rng2 as u32 % 20 as u32) as i32 - 4
                let qz: i32 = (rng3 as u32 % 20 as u32) as i32 - 4
                let va: f64 = nanovdb.nanovdb_accessor_get(acc, qx, qy, qz)
                let vg: f64 = nanovdb.nanovdb_get_value(grid, qx, qy, qz)
                ie_check(va == vg)
                let an1: i32 = an + 1
                if !(an1 < 200) {
                    break
                }
                an = an1
                rng = rng3
            }
            nanovdb.nanovdb_world_bounds_f64(grid, wmin, wmax)
            let wmin_x: f64 = mem.load_f64(wmin)
            let wmax_x: f64 = mem.load_f64(wmax)
            let kw0: bool = wmin_x == 1.0
            let kw1: bool = wmax_x == 5.0
            ie_check(kw0)
            ie_check(kw1)
            let bf: rec.Bounds3f = nanovdb.nanovdb_world_bounds_f32(grid)
            ie_check(bf.hi.x == 5.0)
            nanovdb.nanovdb_index_bounds(grid, imin, imax)
            let ib_min0: i32 = mem.load_i32(imin)
            let ib_max0: i32 = mem.load_i32(imax)
            let kib0: bool = ib_min0 == 0
            let kib1: bool = ib_max0 == 7
            ie_check(kib0)
            ie_check(kib1)
            nanovdb.nanovdb_extrema(grid, emin, emax)
            let ev0: f64 = mem.load_f64(emin)
            let ev1: f64 = mem.load_f64(emax)
            let ke0: bool = ev0 == 0.0
            let ke1: bool = ev1 == 10.0
            ie_check(ke0)
            ie_check(ke1)
            let wp: rec.Vec3f = linalg_shims.vec3_make(1.5, 0.5, 1.5)
            let ip: rec.Vec3f = nanovdb.nanovdb_world_to_index_point(grid, wp)
            let kwti0: bool = ip.x == 1.0
            let kwti1: bool = ip.y == 1.0
            let kwti2: bool = ip.z == 3.0
            ie_check(kwti0)
            ie_check(kwti1)
            ie_check(kwti2)
            // A vector uses the inverse scale without the translation.
            let iv = nanovdb.nanovdb_world_to_index_vector(grid, wp)
            ie_check(iv.x == 3.0 && iv.y == 1.0 && iv.z == 3.0)
            nvdb_tracking_checks(grid, acc)
            // Non-fused Z-Y-X interpolation in the leaf and across a tile edge.
            let pt_leaf: rec.Vec3f = linalg_shims.vec3_make(1.6256052255630493, 2.746554136276245, 3.8999485969543457)
            let val_leaf: f64 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc, pt_leaf)
            ie_check(val_leaf == 3.2319474420034107)
            let pt_edge: rec.Vec3f = linalg_shims.vec3_make(7.377037048339844, 2.0049121379852295, 3.1351006031036377)
            let val_edge: f64 = nanovdb.nanovdb_sample_trilinear_index_with_accessor(acc, pt_edge)
            ie_check(val_edge == 4.344219995895104)
            // Packed coordinates use xyz only. Revisit both stencils after
            // the accessor has crossed the tile boundary.
            let stencil_buf = mem.load_usize(grid + layout.PBRT_NANO_VDB_GRID_BUFFER)
            let stencil_size = mem.load_i64(grid + layout.PBRT_NANO_VDB_GRID_DATA_SIZE)
            let packed_leaf = rec.F64x4 { x: pt_leaf.x, y: pt_leaf.y, z: pt_leaf.z, w: -37.0 }
            let packed_edge = rec.F64x4 { x: pt_edge.x, y: pt_edge.y, z: pt_edge.z, w: 19.0 }
            ie_check(nanovdb.nanovdb_sample_trilinear_prevalidated_f32x4(acc, grid, stencil_buf, stencil_size, packed_leaf) == val_leaf)
            ie_check(nanovdb.nanovdb_sample_trilinear_prevalidated_f32x4(acc, grid, stencil_buf, stencil_size, packed_edge) == val_edge)
            // Stored values count even when the leaf has no active voxels.
            ie_check(nanovdb.nanovdb_max_nonnegative_in_index_box(grid, acc, 0, 0, 0, 7, 7, 7) == nvdb_test_leaf_val(7, 7, 7))
            let vc: rec.Vec3f = linalg_shims.vec3_make(5.0, 6.0, 1.0)
            let tr_c: f64 = nanovdb.nanovdb_sample_trilinear_index(grid, vc)
            let ec: f64 = nvdb_test_leaf_val(5, 6, 1)
            ie_check(tr_c == ec)
            let ve: rec.Vec3f = linalg_shims.vec3_make(7.5, 0.0, 0.0)
            let tr_e: f64 = nanovdb.nanovdb_sample_trilinear_index(grid, ve)
            let lv7: f64 = nvdb_test_leaf_val(7, 0, 0)
            let ktr1_a: f64 = ffi.fabs_f64(tr_e - (lv7 + (0.5 * (7.0 - lv7))))
            ie_check(ktr1_a <= 1e-6)
            let sw: f64 = nanovdb.nanovdb_sample_trilinear_world(grid, wp)
            let e113: f64 = nvdb_test_leaf_val(1, 1, 3)
            ie_check(sw == e113)
            nanovdb.nanovdb_free(grid)
        }
        if cod != 0 {
            break
        }
        cod = 1
    }
    // Above 2^24, only the double map distinguishes the translated points.
    // Half-unit voxels and a 1+x ramp on the sampled axis (#326).
    mem.store_f32(g1 + 305248, 1.0 as f32)
    mem.store_f32(g1 + 305760, 3.0 as f32)
    mem.store_f32(g1 + 306016, 4.0 as f32)
    mem.store_f32(g1 + 368, 100000000.0 as f32)
    mem.store_f64(g1 + 456, 2.0)
    mem.store_f64(g1 + 488, 2.0)
    mem.store_f64(g1 + 520, 2.0)
    mem.store_f64(g1 + 528, 100000004.0)
    let shifted: usize = nvdb_make_test_file(0, g1, g2, flen)
    let ok_shift: i32 = nanovdb.nanovdb_read_mem(shifted, mem.load_i64(flen), mem.literal("temperature"), grid)
    ffi.lml_free(shifted)
    ie_check(ok_shift != 0)
    if ok_shift != 0 {
        let world0: rec.Vec3f = linalg_shims.vec3_make(100000005.125, 0.0, 0.0)
        let index0: rec.Vec3f = linalg_shims.vec3_make(2.25, 0.0, 0.0)
        let sample0 = nanovdb.nanovdb_sample_trilinear_world(grid, world0)
        ie_check(sample0 == nanovdb.nanovdb_sample_trilinear_index(grid, index0))
        ie_check(sample0 == 3.25)
        let world1: rec.Vec3f = linalg_shims.vec3_make(100000005.375, 0.0, 0.0)
        let index1: rec.Vec3f = linalg_shims.vec3_make(2.75, 0.0, 0.0)
        let sample1 = nanovdb.nanovdb_sample_trilinear_world(grid, world1)
        ie_check(sample1 == nanovdb.nanovdb_sample_trilinear_index(grid, index1))
        ie_check(sample1 == 3.75)
        nanovdb.nanovdb_free(grid)
    }
    let f_blosc: usize = nvdb_make_test_file(2, g1, g2, flen)
    let fl_b: i64 = mem.load_i64(flen)
    let e_blosc: i32 = nanovdb.nanovdb_read_mem(f_blosc, fl_b, mem.literal("density"), grid)
    ffi.lml_free(f_blosc)
    ie_check(e_blosc == 0)
    let e_nf: i32 = nanovdb.nanovdb_read_file(mem.literal("build/test_tmp/no_such_1.nvdb"), mem.literal("density"), grid)
    ie_check(e_nf == 0)
    let e_emp: i32 = nanovdb.nanovdb_read_mem(g1, 0, mem.literal("density"), grid)
    ie_check(e_emp == 0)
    let e_null: i32 = nanovdb.nanovdb_read_mem(0, 64, mem.literal("density"), grid)
    ie_check(e_null == 0)
    let gbad: usize = nvdb_make_test_grid(2, 1)
    mem.store_i64(gbad, 12345)
    let f_badm: usize = nvdb_make_test_file(0, gbad, g2, flen)
    let fl_bm: i64 = mem.load_i64(flen)
    let e_badm: i32 = nanovdb.nanovdb_read_mem(f_badm, fl_bm, mem.literal("temperature"), grid)
    ffi.lml_free(f_badm)
    ffi.lml_free(gbad)
    ie_check(e_badm == 0)
    let gd: usize = nvdb_make_test_grid(2, 2)
    let f_dbl: usize = nvdb_make_test_file(0, gd, g2, flen)
    let fl_d: i64 = mem.load_i64(flen)
    let ok_d: i32 = nanovdb.nanovdb_read_mem(f_dbl, fl_d, mem.literal("temperature"), grid)
    ffi.lml_free(f_dbl)
    ffi.lml_free(gd)
    let kd0: bool = ok_d != 0
    ie_check(kd0)
    if kd0 {
        let dt_v: i32 = nanovdb.nanovdb_grid_type(grid)
        let dv_v: f64 = nanovdb.nanovdb_get_value(grid, 0, 0, 0)
        let kd1: bool = dt_v == 2
        let kd2: bool = dv_v == 0.0
        ie_check(kd1)
        ie_check(kd2)
        nanovdb.nanovdb_free(grid)
    }
    ffi.lml_free(g1)
    ffi.lml_free(g2)
    ie_end()
}

fn t_dwa_lut() {
    ie_begin(mem.literal("io_ext/exr_dwa_to_linear_lut"))
    let buf: usize = ffi.lml_alloc_zero(131072)
    var i: i64 = 0
    loop {
        let v: i16 = image.exr_dwa_to_linear(i as i16)
        mem.store_i16(buf + i as usize * 2, v)
        let i1: i64 = i + 1
        if !(i1 as u64 < 65536 as u64) {
            break
        }
        i = i1
    }
    let crc: i32 = ffi.lml_crc32(buf, 131072, 0)
    ie_check(crc == -17563754)
    ffi.lml_free(buf)
    ie_end()
}

fn t_exr_piz_pxr24() {
    let huf_out: usize = mem.stack(44, 4)
    let w16_buf: usize = mem.stack(70, 4)
    let piz_out: usize = mem.stack(210, 4)
    let pxr_out: usize = mem.stack(150, 4)
    let piz_types: usize = mem.stack(8, 4)
    let pxr_types: usize = mem.stack(12, 4)
    let piz_ch: usize = mem.stack(32, 8)
    let pxr_ch: usize = mem.stack(48, 8)
    ie_begin(mem.literal("io_ext/exr_huf_piz_w16_pxr24"))
    let l0: i32 = image.exr_lines_per_block(0)
    let l3: i32 = image.exr_lines_per_block(3)
    let l4: i32 = image.exr_lines_per_block(4)
    let l5: i32 = image.exr_lines_per_block(5)
    let l8: i32 = image.exr_lines_per_block(8)
    let l9: i32 = image.exr_lines_per_block(9)
    let kl0: bool = l0 == 1
    let kl3: bool = l3 == 16
    let kl4: bool = l4 == 32
    let kl5: bool = l5 == 16
    let kl8: bool = l8 == 32
    let kl9: bool = l9 == 256
    ie_check(kl0)
    ie_check(kl3)
    ie_check(kl4)
    ie_check(kl5)
    ie_check(kl8)
    ie_check(kl9)
    let hok: i32 = image.exr_huffman_decompress_u16(fixtures.c_huf_long(), 59, huf_out, 22)
    ie_check(hok != 0)
    let hcrc: i32 = ffi.lml_crc32(huf_out, 44, 0)
    ie_check(hcrc == -6326581)
    mem.copy(w16_buf, fixtures.c_w16_enc(), 70 as usize)
    image.exr_wav2d_decode_inplace(w16_buf, 0, 7, 1, 5, 7, -1)
    let wcrc: i32 = ffi.lml_crc32(w16_buf, 70, 0)
    ie_check(wcrc == -420694961)
    mem.store_i32(piz_types, 1)
    mem.store_i32(piz_types + 4, 2)
    let pok: i32 = image.exr_piz_decompress(fixtures.c_piz_chunk(), 655, piz_out, 210, piz_types, 2, 7, 5)
    ie_check(pok != 0)
    let pcrc: i32 = ffi.lml_crc32(piz_out, 210, 0)
    ie_check(pcrc == -1185732735)
    let pc1_0: usize = piz_ch + layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_NAME
    let pc1_1: usize = piz_ch + layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE
    let pc1_2: usize = piz_ch + layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_P_LINEAR
    mem.store_usize(piz_ch + layout.PBRT_EXR_CHANNEL_DESC_NAME, mem.literal("H"))
    mem.store_i32(piz_ch + layout.PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE, 1)
    mem.store_i32(piz_ch + layout.PBRT_EXR_CHANNEL_DESC_P_LINEAR, 0)
    mem.store_usize(pc1_0, mem.literal("F"))
    mem.store_i32(pc1_1, 2)
    mem.store_i32(pc1_2, 0)
    let pok2: i32 = image.exr_decompress_block(4, fixtures.c_piz_chunk(), 655, piz_out, 210, piz_ch, 2, 7, 5)
    let pcrc2: i32 = ffi.lml_crc32(piz_out, 210, 0)
    let kpb2: bool = pok2 != 0
    let kpc2: bool = pcrc2 == -1185732735
    ie_check(kpb2)
    ie_check(kpc2)
    mem.store_i32(pxr_types, 0)
    mem.store_i32(pxr_types + 4, 1)
    mem.store_i32(pxr_types + 8, 2)
    let xok: i32 = image.exr_pxr24_decompress(fixtures.c_pxr24_chunk(), 82, pxr_out, 150, pxr_types, 3, 5, 3)
    ie_check(xok != 0)
    let xcrc: i32 = ffi.lml_crc32(pxr_out, 150, 0)
    ie_check(xcrc == 1896588593)
    let xc1_0: usize = pxr_ch + layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_NAME
    let xc1_1: usize = pxr_ch + layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE
    let xc1_2: usize = pxr_ch + layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_P_LINEAR
    let xc2_0: usize = pxr_ch + 2 as usize * layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_NAME
    let xc2_1: usize = pxr_ch + 2 as usize * layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE
    let xc2_2: usize = pxr_ch + 2 as usize * layout.PBRT_EXR_CHANNEL_DESC_SIZE + layout.PBRT_EXR_CHANNEL_DESC_P_LINEAR
    mem.store_usize(pxr_ch + layout.PBRT_EXR_CHANNEL_DESC_NAME, mem.literal("U"))
    mem.store_i32(pxr_ch + layout.PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE, 0)
    mem.store_i32(pxr_ch + layout.PBRT_EXR_CHANNEL_DESC_P_LINEAR, 0)
    mem.store_usize(xc1_0, mem.literal("H"))
    mem.store_i32(xc1_1, 1)
    mem.store_i32(xc1_2, 0)
    mem.store_usize(xc2_0, mem.literal("F"))
    mem.store_i32(xc2_1, 2)
    mem.store_i32(xc2_2, 0)
    let xok2: i32 = image.exr_decompress_block(5, fixtures.c_pxr24_chunk(), 82, pxr_out, 150, pxr_ch, 3, 5, 3)
    let xcrc2: i32 = ffi.lml_crc32(pxr_out, 150, 0)
    let kxb2: bool = xok2 != 0
    let kxc2: bool = xcrc2 == 1896588593
    ie_check(kxb2)
    ie_check(kxc2)
    let e_h1: i32 = image.exr_huffman_decompress_u16(fixtures.c_huf_long(), 10, huf_out, 22)
    let e_h2: i32 = image.exr_huffman_decompress_u16(fixtures.c_huf_long(), 59, huf_out, 21)
    let e_p1: i32 = image.exr_piz_decompress(fixtures.c_piz_chunk(), 20, piz_out, 210, piz_types, 2, 7, 5)
    let e_x1: i32 = image.exr_pxr24_decompress(fixtures.c_pxr24_chunk(), 10, pxr_out, 150, pxr_types, 3, 5, 3)
    let e_d1: i32 = image.exr_decompress_block(8, fixtures.c_pxr24_chunk(), 40, pxr_out, 150, pxr_ch, 3, 5, 3)
    let ke_h1: bool = e_h1 == 0
    let ke_h2: bool = e_h2 == 0
    let ke_p1: bool = e_p1 == 0
    let ke_x1: bool = e_x1 == 0
    let ke_d1: bool = e_d1 == 0
    ie_check(ke_h1)
    ie_check(ke_h2)
    ie_check(ke_p1)
    ie_check(ke_x1)
    ie_check(ke_d1)
    ie_end()
}

fn t_exr_dwaa_rgba() {
    let flen: usize = mem.stack(8, 8)
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    ie_begin(mem.literal("io_ext/exr_real_dwaa_rgba"))
    let buf: usize = image.read_entire_file(mem.literal("tests/data/dwaa-rgba.exr"), flen)
    let nz: bool = buf != 0
    ie_check(nz)
    if nz {
        let len_value: i64 = mem.load_i64(flen)
        let ok_value: i32 = image.exr_decode_interleaved_f32_alloc(buf, len_value, w, h, nch, fmt, pix)
        ffi.lml_free(buf)
        let ob: bool = ok_value != 0
        ie_check(ob)
        if ob {
            let wv: i32 = mem.load_i32(w)
            let hv: i32 = mem.load_i32(h)
            let cv: i32 = mem.load_i32(nch)
            let fv: i32 = mem.load_i32(fmt)
            let p: usize = mem.load_usize(pix)
            let kw: bool = wv == 37
            let kh: bool = hv == 29
            let kc: bool = cv == 5
            let kf: bool = fv == 1
            ie_check(kw)
            ie_check(kh)
            ie_check(kc)
            ie_check(kf)
            let v0_ef32_: f32 = mem.load_f32(p)
            let v1_ef32_: f32 = mem.load_f32(p + 4)
            let v2_ef32_: f32 = mem.load_f32(p + 8)
            let v3_ef32_: f32 = mem.load_f32(p + 12)
            let v4_ef32_: f32 = mem.load_f32(p + 16)
            let k0: bool = ie_f32_bits_eq(v0_ef32_ as f64, 1048576000)
            let k1: bool = ie_f32_bits_eq(v1_ef32_ as f64, 1060003840)
            let k2: bool = ie_f32_bits_eq(v2_ef32_ as f64, 1060388864)
            let k3: bool = ie_f32_bits_eq(v3_ef32_ as f64, 1072005120)
            let k4: bool = ie_f32_bits_eq(v4_ef32_ as f64, 1056923648)
            ie_check(k0)
            ie_check(k1)
            ie_check(k2)
            ie_check(k3)
            ie_check(k4)
            let u0_ef32_: f32 = mem.load_f32(p + 1980)
            let u1_ef32_: f32 = mem.load_f32(p + 1984)
            let u2_ef32_: f32 = mem.load_f32(p + 1988)
            let u3_ef32_: f32 = mem.load_f32(p + 1992)
            let u4_ef32_: f32 = mem.load_f32(p + 1996)
            let m0: bool = ie_f32_bits_eq(u0_ef32_ as f64, 1048576000)
            let m1: bool = ie_f32_bits_eq(u1_ef32_ as f64, 1067229184)
            let m2: bool = ie_f32_bits_eq(u2_ef32_ as f64, 1056587776)
            let m3: bool = ie_f32_bits_eq(u3_ef32_ as f64, 1060904960)
            let m4: bool = ie_f32_bits_eq(u4_ef32_ as f64, 1039941632)
            ie_check(m0)
            ie_check(m1)
            ie_check(m2)
            ie_check(m3)
            ie_check(m4)
            let crc_da: i32 = ffi.lml_crc32(p, 21460, 0)
            ie_check(crc_da == 460560142)
            ffi.lml_free(p)
        }
    }
    ie_end()
}

// More than 2^14 distinct half words force the 16-bit PIZ inverse
// wavelet. Verify every word, including the wrap at pixel 18000.
fn check_piz16() -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if image.image_read(mem.literal("tests/data/piz16.exr"), img) == 0 {
        return false
    }
    let header = codec.read_pbrt_image(img)
    var valid = header.width == 1024 && header.height == 32 && header.channels == 1 && header.format == 1 && header.bytes == 65536 && header.pixels != 0
    if valid {
        for i in 0..32768 {
            if mem.load_i16(header.pixels + i as usize * 2) != (i % 18000) as i16 {
                valid = false
                break
            }
        }
    }
    ffi.lml_img_free(img)
    return valid
}

// The two inverse DCT passes can round differently before the nonlinear
// conversion. Check the affected texel and an interpolation with its neighbor.
fn check_dwaa_rounding() -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    if image.image_read(mem.literal("tests/data/dwaa-idct.exr"), img) == 0 {
        return false
    }
    var valid = mem.load_i32(img) == 8 && mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT) == 8 && mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS) == 1
    if valid {
        let y = ffi.lml_img_get_channel(img, 5, 6, 0, 3)
        let mid = image_io.image_bilerp_rgb(img, 0.75, 0.8125, 3)
        valid = y == 0.845703125 && mid.x == 0.8896484375 && mid.y == mid.x && mid.z == mid.x
    }
    ffi.lml_img_free(img)
    return valid
}

fn t_exr_dwab_y() {
    let flen: usize = mem.stack(8, 8)
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    ie_begin(mem.literal("io_ext/exr_real_dwab_y"))
    let buf: usize = image.read_entire_file(mem.literal("tests/data/dwab-y.exr"), flen)
    let nz: bool = buf != 0
    ie_check(nz)
    if nz {
        let len_value: i64 = mem.load_i64(flen)
        let ok_value: i32 = image.exr_decode_interleaved_f32_alloc(buf, len_value, w, h, nch, fmt, pix)
        ffi.lml_free(buf)
        let ob: bool = ok_value != 0
        ie_check(ob)
        if ob {
            let wv: i32 = mem.load_i32(w)
            let hv: i32 = mem.load_i32(h)
            let cv: i32 = mem.load_i32(nch)
            let fv: i32 = mem.load_i32(fmt)
            let p: usize = mem.load_usize(pix)
            let kw: bool = wv == 70
            let kh: bool = hv == 40
            let kc: bool = cv == 1
            let kf: bool = fv == 2
            ie_check(kw)
            ie_check(kh)
            ie_check(kc)
            ie_check(kf)
            let v00_ef32_: f32 = mem.load_f32(p)
            let k0: bool = ie_f32_bits_eq(v00_ef32_ as f64, 1061158912)
            ie_check(k0)
            let v29_ef32_: f32 = mem.load_f32(p + 396)
            let k1: bool = ie_f32_bits_eq(v29_ef32_ as f64, 1110507520)
            ie_check(k1)
            let vz_ef32_: f32 = mem.load_f32(p + 4640)
            ie_check(vz_ef32_ as f64 == 0.0)
            let crc_db: i32 = ffi.lml_crc32(p, 11200, 0)
            ie_check(crc_db == 1498764503)
            ffi.lml_free(p)
        }
    }
    ie_end()
}

fn t_exr_tiled_multipart() {
    let flen: usize = mem.stack(8, 8)
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    ie_begin(mem.literal("io_ext/exr_real_tiled_multipart"))
    let b1: usize = image.read_entire_file(mem.literal("tests/data/dwaa-tiled-layers.exr"), flen)
    let nz1: bool = b1 != 0
    ie_check(nz1)
    if nz1 {
        let l1: i64 = mem.load_i64(flen)
        let ok1: i32 = image.exr_decode_interleaved_f32_alloc(b1, l1, w, h, nch, fmt, pix)
        ffi.lml_free(b1)
        let ob1: bool = ok1 != 0
        ie_check(ob1)
        if ob1 {
            let w1: i32 = mem.load_i32(w)
            let h1: i32 = mem.load_i32(h)
            let c1: i32 = mem.load_i32(nch)
            let p1: usize = mem.load_usize(pix)
            let kw1: bool = w1 == 45
            let kh1: bool = h1 == 33
            let kc1: bool = c1 == 6
            ie_check(kw1)
            ie_check(kh1)
            ie_check(kc1)
            let tv0_ef32_: f32 = mem.load_f32(p1)
            let tv1_ef32_: f32 = mem.load_f32(p1 + 4)
            let tv2_ef32_: f32 = mem.load_f32(p1 + 8)
            let tv3_ef32_: f32 = mem.load_f32(p1 + 12)
            let tv4_ef32_: f32 = mem.load_f32(p1 + 16)
            let tv5_ef32_: f32 = mem.load_f32(p1 + 20)
            let kt0: bool = ie_f32_bits_eq(tv0_ef32_ as f64, 1051336704)
            let kt1: bool = ie_f32_bits_eq(tv1_ef32_ as f64, 1060331520)
            let kt2: bool = ie_f32_bits_eq(tv2_ef32_ as f64, 1057021952)
            let kt3: bool = ie_f32_bits_eq(tv3_ef32_ as f64, 1072914432)
            let kt4: bool = ie_f32_bits_eq(tv4_ef32_ as f64, 1080475648)
            let kt5: bool = ie_f32_bits_eq(tv5_ef32_ as f64, 1074561024)
            ie_check(kt0)
            ie_check(kt1)
            ie_check(kt2)
            ie_check(kt3)
            ie_check(kt4)
            ie_check(kt5)
            let sv0_ef32_: f32 = mem.load_f32(p1 + 2376)
            let sv1_ef32_: f32 = mem.load_f32(p1 + 2380)
            let sv2_ef32_: f32 = mem.load_f32(p1 + 2384)
            let sv3_ef32_: f32 = mem.load_f32(p1 + 2388)
            let sv4_ef32_: f32 = mem.load_f32(p1 + 2392)
            let sv5_ef32_: f32 = mem.load_f32(p1 + 2396)
            let ks0: bool = ie_f32_bits_eq(sv0_ef32_ as f64, 1057783808)
            let ks1: bool = ie_f32_bits_eq(sv1_ef32_ as f64, 1058447360)
            let ks2: bool = ie_f32_bits_eq(sv2_ef32_ as f64, 1063821312)
            let ks3: bool = ie_f32_bits_eq(sv3_ef32_ as f64, 1075937280)
            let ks4: bool = ie_f32_bits_eq(sv4_ef32_ as f64, 1078878208)
            let ks5: bool = ie_f32_bits_eq(sv5_ef32_ as f64, 1083260928)
            ie_check(ks0)
            ie_check(ks1)
            ie_check(ks2)
            ie_check(ks3)
            ie_check(ks4)
            ie_check(ks5)
            let crc_tl: i32 = ffi.lml_crc32(p1, 35640, 0)
            ie_check(crc_tl == 93991408)
            ffi.lml_free(p1)
        }
    }
    let b2: usize = image.read_entire_file(mem.literal("tests/data/multipart.exr"), flen)
    let nz2: bool = b2 != 0
    ie_check(nz2)
    if nz2 {
        let l2: i64 = mem.load_i64(flen)
        let ok2: i32 = image.exr_decode_interleaved_f32_alloc(b2, l2, w, h, nch, fmt, pix)
        ffi.lml_free(b2)
        let ob2: bool = ok2 != 0
        ie_check(ob2)
        if ob2 {
            let w2: i32 = mem.load_i32(w)
            let h2: i32 = mem.load_i32(h)
            let c2: i32 = mem.load_i32(nch)
            let p2: usize = mem.load_usize(pix)
            let kw2: bool = w2 == 300
            let kh2: bool = h2 == 20
            let kc2: bool = c2 == 3
            ie_check(kw2)
            ie_check(kh2)
            ie_check(kc2)
            let mv0_ef32_: f32 = mem.load_f32(p2)
            let mv1_ef32_: f32 = mem.load_f32(p2 + 4)
            let mv2_ef32_: f32 = mem.load_f32(p2 + 8)
            let km0: bool = ie_f32_bits_eq(mv0_ef32_ as f64, 1060626432)
            let km1: bool = ie_f32_bits_eq(mv1_ef32_ as f64, 1052934144)
            let km2: bool = ie_f32_bits_eq(mv2_ef32_ as f64, 1052950528)
            ie_check(km0)
            ie_check(km1)
            ie_check(km2)
            let nv0_ef32_: f32 = mem.load_f32(p2 + 1188)
            let nv1_ef32_: f32 = mem.load_f32(p2 + 1192)
            let nv2_ef32_: f32 = mem.load_f32(p2 + 1196)
            let kn0: bool = ie_f32_bits_eq(nv0_ef32_ as f64, 1059643392)
            let kn1: bool = ie_f32_bits_eq(nv1_ef32_ as f64, 1064189952)
            let kn2: bool = ie_f32_bits_eq(nv2_ef32_ as f64, 1058267136)
            ie_check(kn0)
            ie_check(kn1)
            ie_check(kn2)
            let crc_mp: i32 = ffi.lml_crc32(p2, 72000, 0)
            ie_check(crc_mp == -928452419)
            ffi.lml_free(p2)
        }
    }
    ie_end()
}

fn t_exr_check_bad_file(path: usize) {
    let flen: usize = mem.stack(8, 8)
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    let buf: usize = image.read_entire_file(path, flen)
    let nz: bool = buf != 0
    ie_check(nz)
    if !nz {
        return
    }
    let len_value: i64 = mem.load_i64(flen)
    let ok_value: i32 = image.exr_decode_interleaved_f32_alloc(buf, len_value, w, h, nch, fmt, pix)
    ffi.lml_free(buf)
    ie_check(ok_value == 0)
}

fn t_exr_check_good_crc(path: usize, exp_w: i32, exp_h: i32, exp_c: i32, exp_crc: i32) {
    let flen: usize = mem.stack(8, 8)
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    let buf: usize = image.read_entire_file(path, flen)
    let nz: bool = buf != 0
    ie_check(nz)
    if !nz {
        return
    }
    let len_value: i64 = mem.load_i64(flen)
    let ok_value: i32 = image.exr_decode_interleaved_f32_alloc(buf, len_value, w, h, nch, fmt, pix)
    ffi.lml_free(buf)
    let ob: bool = ok_value != 0
    ie_check(ob)
    if !ob {
        return
    }
    let wv: i32 = mem.load_i32(w)
    let hv: i32 = mem.load_i32(h)
    let cv: i32 = mem.load_i32(nch)
    let p: usize = mem.load_usize(pix)
    let kw: bool = wv == exp_w
    let kh: bool = hv == exp_h
    let kc: bool = cv == exp_c
    ie_check(kw)
    ie_check(kh)
    ie_check(kc)
    let crc: i32 = ffi.lml_crc32(p, ((wv as i64 * hv as i64) * cv as i64) << 2, 0)
    ie_check(crc == exp_crc)
    ffi.lml_free(p)
}

fn t_exr_official_piz_dwa_fuzz() {
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    ie_begin(mem.literal("io_ext/exr_official_piz_dwa_fuzz"))
    t_exr_check_good_crc(mem.literal("tests/data/comp_piz.exr"), 587, 675, 4, -1673981924)
    t_exr_check_good_crc(mem.literal("tests/data/comp_dwaa_v1.exr"), 587, 675, 4, -1301543937)
    t_exr_check_good_crc(mem.literal("tests/data/comp_dwaa_v2.exr"), 587, 675, 4, -1301543937)
    t_exr_check_bad_file(mem.literal("tests/data/comp_bad_bounds_piz.exr"))
    t_exr_check_bad_file(mem.literal("tests/data/comp_early_eof_piz.exr"))
    t_exr_check_bad_file(mem.literal("tests/data/comp_bad_pos_bounds_pxr24.exr"))
    t_exr_check_bad_file(mem.literal("tests/data/invalid.exr"))
    let enul: i32 = image.exr_decode_interleaved_f32_alloc(0, 64, w, h, nch, fmt, pix)
    ie_check(enul == 0)
    ie_end()
}

fn t_io_ext_security_hardening() {
    let grid: usize = mem.stack(layout.PBRT_NANO_VDB_GRID_SIZE, 8)
    let flen: usize = mem.stack(8, 8)
    let emin: usize = mem.stack(8, 8)
    let emax: usize = mem.stack(8, 8)
    let pt: usize = mem.stack(layout.PBRT_PTEX_SIZE, 8)
    let ru: usize = mem.stack(4, 4)
    let rv: usize = mem.stack(4, 4)
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    let dwa_bad: usize = mem.stack(128, 8)
    let dwa_dst: usize = mem.stack(128, 8)
    let dwa_ch: usize = mem.stack(16, 8)
    let piz_ct: usize = mem.stack(4, 4)
    let piz_dst: usize = mem.stack(32, 4)
    ie_begin(mem.literal("io_ext/security_overflow_hardening"))
    let g1: usize = nvdb_make_test_grid(2, 1)
    let g2: usize = nvdb_make_test_grid(2, 1)
    mem.store_i64(g1 + 808, 9223372036854775071)
    let fb1: usize = nvdb_make_test_file(0, g1, g2, flen)
    let fl1: i64 = mem.load_i64(flen)
    let ok_n1: i32 = nanovdb.nanovdb_read_mem(fb1, fl1, mem.literal("temperature"), grid)
    ffi.lml_free(fb1)
    let kn1: bool = ok_n1 != 0
    ie_check(kn1)
    if kn1 {
        let v_wrap: f64 = nanovdb.nanovdb_get_value(grid, 0, 0, 0)
        ie_check(v_wrap == 0.25)
        nanovdb.nanovdb_free(grid)
    }
    let fb2: usize = nvdb_make_test_file(1, g1, g2, flen)
    let fl2: i64 = mem.load_i64(flen)
    mem.store_i64(fb2 + 388, 9223372036854775807)
    let ok_n2: i32 = nanovdb.nanovdb_read_mem(fb2, fl2, mem.literal("temperature"), grid)
    ffi.lml_free(fb2)
    ie_check(ok_n2 == 0)
    let gd: usize = nvdb_make_test_grid(2, 2)
    let fb3: usize = nvdb_make_test_file(0, gd, g2, flen)
    let fl3: i64 = mem.load_i64(flen)
    let ok_n3: i32 = nanovdb.nanovdb_read_mem(fb3, fl3, mem.literal("temperature"), grid)
    ffi.lml_free(fb3)
    ffi.lml_free(gd)
    ffi.lml_free(g1)
    ffi.lml_free(g2)
    let kn3: bool = ok_n3 != 0
    ie_check(kn3)
    if kn3 {
        mem.store_f64(emin, 99.0)
        mem.store_f64(emax, 99.0)
        nanovdb.nanovdb_extrema(grid, emin, emax)
        let e3_0: f64 = mem.load_f64(emin)
        let e3_1: f64 = mem.load_f64(emax)
        let ke3_0: bool = e3_0 == 0.0
        let ke3_1: bool = e3_1 == 0.0
        ie_check(ke3_0)
        ie_check(ke3_1)
        nanovdb.nanovdb_free(grid)
    }
    let ok_p1: i32 = ptex.ptex_open_mem(fixtures.c_ptex_bad_ext(), 158, pt)
    let kp1: bool = ok_p1 != 0
    ie_check(kp1)
    if kp1 {
        let rok_bad: i32 = ptex.ptex_face_resolution(pt, 0, ru, rv)
        ie_check(rok_bad == 0)
        ptex.ptex_free(pt)
    }
    let e1: i32 = image.exr_decode_interleaved_f32_alloc(fixtures.c_exr_no_nul(), 32, w, h, nch, fmt, pix)
    let e2: i32 = image.exr_decode_interleaved_f32_alloc(fixtures.c_exr_trunc_ch(), 30, w, h, nch, fmt, pix)
    let e3: i32 = image.exr_decode_interleaved_f32_alloc(fixtures.c_exr_boff_wrap(), 93, w, h, nch, fmt, pix)
    let e4: i32 = image.exr_decode_interleaved_f32_alloc(fixtures.c_exr_nchunks_ovf(), 113, w, h, nch, fmt, pix)
    let p4: usize = mem.load_usize(pix)
    let e5: i32 = image.exr_decode_interleaved_f32_alloc(fixtures.c_exr_xsamp2(), 48, w, h, nch, fmt, pix)
    let ke1: bool = e1 == 0
    let ke2: bool = e2 == 0
    let ke3: bool = e3 == 0
    let ke4: bool = e4 == 0
    let kp4: bool = p4 == 0
    let ke5: bool = e5 == 0
    ie_check(ke1)
    ie_check(ke2)
    ie_check(ke3)
    ie_check(ke4)
    ie_check(kp4)
    ie_check(ke5)
    mem.fill(dwa_bad, 0, 128 as usize)
    let dh3: usize = dwa_bad + 24
    let dh8: usize = dwa_bad + 64
    mem.store_i64(dwa_bad, 1)
    mem.store_i64(dh3, 32)
    mem.store_i64(dh8, 4611686018427387905)
    mem.store_usize(dwa_ch + layout.PBRT_EXR_CHANNEL_DESC_NAME, mem.literal("R"))
    mem.store_i32(dwa_ch + layout.PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE, 1)
    mem.store_i32(dwa_ch + layout.PBRT_EXR_CHANNEL_DESC_P_LINEAR, 0)
    let ed_ac: i32 = image.exr_dwa_decompress(dwa_bad, 120, dwa_dst, 128, dwa_ch, 1, 8, 8)
    ie_check(ed_ac == 0)
    mem.store_i64(dh3, 0)
    mem.store_i64(dh8, 0)
    mem.store_i64(dwa_bad + 32, 32)
    mem.store_i64(dwa_bad + 72, 4611686018427387905)
    let ed_dc: i32 = image.exr_dwa_decompress(dwa_bad, 120, dwa_dst, 128, dwa_ch, 1, 8, 8)
    ie_check(ed_dc == 0)
    let ok_66: i32 = image.exr_dwa_decompress(fixtures.c_dwa_v2_66r(), 496, dwa_dst, 4, dwa_ch, 1, 2, 1)
    let k66_ok: bool = ok_66 == 1
    let px0: i16 = mem.load_i16(dwa_dst)
    let px1: i16 = mem.load_i16(dwa_dst + 2)
    let k66_0: bool = px0 == 15360
    let k66_1: bool = px1 == 15360
    ie_check(k66_ok)
    ie_check(k66_0)
    ie_check(k66_1)
    mem.store_i32(piz_ct, 1)
    let epz0: i32 = image.exr_piz_decompress(fixtures.c_piz_zero_bad(), 8, piz_dst, 32, piz_ct, 1, 4, 4)
    ie_check(epz0 == 0)
    mem.fill(piz_dst, 170, 32 as usize)
    let epz1: i32 = image.exr_piz_decompress(fixtures.c_piz_zero_ok(), 32, piz_dst, 32, piz_ct, 1, 4, 4)
    let kpz1: bool = epz1 == 1
    let pzcrc: i32 = ffi.lml_crc32(piz_dst, 32, 0)
    let kpz2: bool = pzcrc == 420107693
    ie_check(kpz1)
    ie_check(kpz2)
    ie_end()
}

fn t_ptex_corner_valence() {
    let pt: usize = mem.stack(layout.PBRT_PTEX_SIZE, 8)
    let px: usize = mem.stack(24, 8)
    ie_begin(mem.literal("io_ext/ptex_corner_valence_parity"))
    let p1: usize = px + 8
    let p2: usize = px + 16
    let ok_value: i32 = ptex.ptex_open(mem.literal("tests/data/test.ptx"), pt)
    let ob: bool = ok_value != 0
    ie_check(ob)
    if ob {
        ptex.ptex_eval_bilinear(pt, 0, 0.009999999776482582, 0.009999999776482582, 0, 3, px)
        let r0: f64 = mem.load_f64(px)
        let g0: f64 = mem.load_f64(p1)
        let b0: f64 = mem.load_f64(p2)
        let k00: bool = ie_near(r0, 0.22737500071525574, 9.999999747378752e-5)
        let k01: bool = ie_near(g0, 0.4124999940395355, 9.999999747378752e-5)
        let k02: bool = ie_near(b0, 0.5280799865722656, 9.999999747378752e-5)
        ie_check(k00)
        ie_check(k01)
        ie_check(k02)
        ptex.ptex_eval_bilinear(pt, 1, 0.009999999776482582, 0.009999999776482582, 0, 3, px)
        let r1: f64 = mem.load_f64(px)
        let b1: f64 = mem.load_f64(p2)
        let k10: bool = ie_near(r1, 0.4273749887943268, 9.999999747378752e-5)
        let k12: bool = ie_near(b1, 0.5874130129814148, 9.999999747378752e-5)
        ie_check(k10)
        ie_check(k12)
        ptex.ptex_eval_bilinear(pt, 2, 0.009999999776482582, 0.009999999776482582, 0, 3, px)
        let r2: f64 = mem.load_f64(px)
        let b2: f64 = mem.load_f64(p2)
        let k20: bool = ie_near(r2, 0.6273750066757202, 9.999999747378752e-5)
        let k22: bool = ie_near(b2, 0.62534499168396, 9.999999747378752e-5)
        ie_check(k20)
        ie_check(k22)
        ptex.ptex_eval_bilinear(pt, 3, 0.009999999776482582, 0.009999999776482582, 0, 3, px)
        let r3: f64 = mem.load_f64(px)
        let b3: f64 = mem.load_f64(p2)
        let k30: bool = ie_near(r3, 0.5553749799728394, 9.999999747378752e-5)
        let k32: bool = ie_near(b3, 0.851777970790863, 9.999999747378752e-5)
        ie_check(k30)
        ie_check(k32)
        ptex.ptex_free(pt)
    }
    let ok2: i32 = ptex.ptex_open_mem(fixtures.c_ptex_synth(), 301, pt)
    let ob2: bool = ok2 != 0
    ie_check(ob2)
    if ob2 {
        ptex.ptex_eval_bilinear(pt, 1, 0.009999999776482582, 0.25, 0, 2, px)
        let pv0: f64 = mem.load_f64(px)
        let kp0: bool = ie_near(pv0, 20.0 * 0.003921568859368563, 9.999999747378752e-5)
        ie_check(kp0)
        ptex.ptex_free(pt)
    }
    ie_end()
}

fn ie_mt_worker(arg: usize) {
    let px: usize = mem.stack(24, 8)
    let tid: i32 = arg as i64 as i32
    loop {
        let go: i32 = mem.atomic_load_i32(fixtures.mt_go())
        if go != 0 {
            break
        }
        ffi.lml_thread_yield()
    }
    let lh: i16 = image.exr_dwa_to_linear(15360)
    if lh != 15360 {
        mem.atomic_fetch_add_i32(fixtures.mt_errs(), 1)
    }
    var it: i32 = 0
    while !(it >= 20) {
        var fi: i32 = 0
        while !(fi >= 4) {
            let fid: i32 = (fi + tid) & 3
            let eok: i32 = ptex.ptex_eval_bilinear(fixtures.mt_ptex(), fid, 0.009999999776482582, 0.009999999776482582, 0, 3, px)
            let g_v: f64 = mem.load_f64(px)
            let is_f0: bool = fid == 0
            let is_f1: bool = fid == 1
            let ex0: f64 = if fid == 2 { 0.6273750066757202 } else { 0.5553749799728394 }
            let exp_r: f64 = if is_f0 { 0.22737500071525574 } else { if is_f1 { 0.4273749887943268 } else { ex0 } }
            let nr: bool = ie_near(g_v, exp_r, 9.999999747378752e-5)
            if !((eok != 0) && nr) {
                mem.atomic_fetch_add_i32(fixtures.mt_errs(), 1)
            }
            let fi1: i32 = fi + 1
            fi = fi1
        }
        let it1: i32 = it + 1
        it = it1
    }
}

fn t_io_ext_multithread() {
    let ths: usize = mem.stack(96, 8)
    ie_begin(mem.literal("io_ext/multithread_lazy_init"))
    mem.atomic_store_i32(fixtures.mt_errs(), 0)
    var rd: i32 = 0
    while !(rd >= 4) {
        let ok_value: i32 = ptex.ptex_open(mem.literal("tests/data/test.ptx"), fixtures.mt_ptex())
        let ob: bool = ok_value != 0
        ie_check(ob)
        if ob {
            mem.atomic_store_i32(fixtures.mt_go(), 0)
            var si: i32 = 0
            loop {
                let si64: i64 = si as i64
                let sp_ok: i32 = ffi.lml_thread_spawn(ths + si64 as usize * layout.PBRT_THREAD_SIZE, mem.function(ie_mt_worker), si64 as usize, 262144)
                ie_check(sp_ok != 0)
                let si1: i32 = si + 1
                if !(si1 < 4) {
                    break
                }
                si = si1
            }
            mem.atomic_store_i32(fixtures.mt_go(), 1)
            var ji: i32 = 0
            loop {
                ffi.lml_thread_join(ths + ji as i64 as usize * layout.PBRT_THREAD_SIZE)
                let ji1: i32 = ji + 1
                if !(ji1 < 4) {
                    break
                }
                ji = ji1
            }
            ptex.ptex_free(fixtures.mt_ptex())
        }
        let rd1: i32 = rd + 1
        rd = rd1
    }
    let errs: i32 = mem.atomic_load_i32(fixtures.mt_errs())
    ie_check(errs == 0)
    ie_end()
}

fn t_io_ext_d1_regressions() {
    let flen: usize = mem.stack(8, 8)
    let im: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let w: usize = mem.stack(4, 4)
    let h: usize = mem.stack(4, 4)
    let nch: usize = mem.stack(4, 4)
    let fmt: usize = mem.stack(4, 4)
    let pix: usize = mem.stack(8, 8)
    let ch_d: usize = mem.stack(16, 8)
    let blk_src: usize = mem.stack(4, 4)
    let blk_dst: usize = mem.stack(4, 4)
    let grid: usize = mem.stack(layout.PBRT_NANO_VDB_GRID_SIZE, 8)
    let pt: usize = mem.stack(layout.PBRT_PTEX_SIZE, 8)
    let px: usize = mem.stack(24, 8)
    ie_begin(mem.literal("io_ext/d1_exr_nanovdb_ptex_regressions"))
    let dbuf: usize = image.read_entire_file(mem.literal("tests/data/dwab-y.exr"), flen)
    let dnz: bool = dbuf != 0
    ie_check(dnz)
    if dnz {
        let dlen: i64 = mem.load_i64(flen)
        let dok: i32 = image.exr_decode(dbuf, dlen, im)
        ffi.lml_free(dbuf)
        let dob: bool = dok != 0
        ie_check(dob)
        if dob {
            let iw: i32 = mem.load_i32(im + layout.PBRT_IMAGE_WIDTH)
            let ih: i32 = mem.load_i32(im + layout.PBRT_IMAGE_HEIGHT)
            let ic: i32 = mem.load_i32(im + layout.PBRT_IMAGE_CHANNELS)
            let kiw: bool = iw == 70
            let kih: bool = ih == 40
            let kic: bool = ic == 1
            ie_check(kiw)
            ie_check(kih)
            ie_check(kic)
            let p00_f32_: f32 = ffi.lml_img_get_channel(im, 0, 0, 0, 1)
            let p29_f32_: f32 = ffi.lml_img_get_channel(im, 29, 1, 0, 1)
            let k00: bool = ie_f32_bits_eq(p00_f32_ as f64, 1061158912)
            let k29: bool = ie_f32_bits_eq(p29_f32_ as f64, 1110507520)
            ie_check(k00)
            ie_check(k29)
            ffi.lml_img_free(im)
        }
    }
    let r_bw: i32 = image.exr_decode(fixtures.c_exr_boff_wrap(), 93, im)
    let r_xs: i32 = image.exr_decode(fixtures.c_exr_xsamp2(), 48, im)
    let k_bw: bool = r_bw == 0
    let k_xs: bool = r_xs == 0
    ie_check(k_bw)
    ie_check(k_xs)
    let lpb6: i32 = image.exr_lines_per_block(6)
    let lpb99: i32 = image.exr_lines_per_block(99)
    let lpb9: i32 = image.exr_lines_per_block(9)
    let kl6: bool = lpb6 == 0
    let kl99: bool = lpb99 == 0
    let kl9: bool = lpb9 == 256
    ie_check(kl6)
    ie_check(kl99)
    ie_check(kl9)
    mem.store_usize(ch_d + layout.PBRT_EXR_CHANNEL_DESC_NAME, mem.literal("R"))
    mem.store_i32(ch_d + layout.PBRT_EXR_CHANNEL_DESC_PIXEL_TYPE, 1)
    mem.store_i32(ch_d + layout.PBRT_EXR_CHANNEL_DESC_P_LINEAR, 0)
    codec.write_byte_array4(blk_src, rec.zero_byte_array4())
    let r_b44: i32 = image.exr_decompress_block(6, blk_src, 4, blk_dst, 4, ch_d, 1, 2, 1)
    ie_check(r_b44 == 0)
    let r_dsp1: i32 = image.exr_decode_interleaved_f32_alloc(fixtures.c_exr_deep_sp(), 132, w, h, nch, fmt, pix)
    let r_dsp2: i32 = image.exr_decode(fixtures.c_exr_deep_sp(), 132, im)
    let r_dmp: i32 = image.exr_decode_interleaved_f32_alloc(fixtures.c_exr_mp_deep(), 165, w, h, nch, fmt, pix)
    let k_dsp1: bool = r_dsp1 == 0
    let k_dsp2: bool = r_dsp2 == 0
    let k_dmp: bool = r_dmp == 0
    ie_check(k_dsp1)
    ie_check(k_dsp2)
    ie_check(k_dmp)
    let g1: usize = nvdb_make_test_grid(2, 1)
    let g2: usize = nvdb_make_test_grid(2, 1)
    let fb_bomb: usize = nvdb_make_test_file(0, g1, g2, flen)
    mem.store_i64(fb_bomb + 16, 1073741824)
    mem.store_i64(fb_bomb + 24, 16)
    let r_bomb: i32 = nanovdb.nanovdb_read_mem(fb_bomb, 420, mem.literal("temperature"), grid)
    ffi.lml_free(fb_bomb)
    ie_check(r_bomb == 0)
    mem.store_i64(g1 + 808, -600)
    let fb_low: usize = nvdb_make_test_file(0, g1, g2, flen)
    let fl_low: i64 = mem.load_i64(flen)
    let r_low: i32 = nanovdb.nanovdb_read_mem(fb_low, fl_low, mem.literal("temperature"), grid)
    ffi.lml_free(fb_low)
    ffi.lml_free(g1)
    ffi.lml_free(g2)
    let k_low: bool = r_low != 0
    ie_check(k_low)
    if k_low {
        let v_low: f64 = nanovdb.nanovdb_get_value(grid, 0, 0, 0)
        ie_check(v_low == 0.25)
        let p_nan: rec.Vec3f = linalg_shims.vec3_make(mem.f32_from_bits(2143289344 as u32) as f64, 0.0, 0.0)
        let v_nan: f64 = nanovdb.nanovdb_sample_trilinear_index(grid, p_nan)
        ie_check(v_nan == 0.25)
        let p_big: rec.Vec3f = linalg_shims.vec3_make(1.0000000200408773e20, 0.0, 0.0)
        let v_big: f64 = nanovdb.nanovdb_sample_trilinear_index(grid, p_big)
        ie_check(v_big == 0.25)
        nanovdb.nanovdb_free(grid)
    }
    let rp_ch: i32 = ptex.ptex_open_mem(fixtures.c_ptex_cap_ch(), 104, pt)
    let rp_nf: i32 = ptex.ptex_open_mem(fixtures.c_ptex_cap_nf(), 104, pt)
    let kp_ch: bool = rp_ch == 0
    let kp_nf: bool = rp_nf == 0
    ie_check(kp_ch)
    ie_check(kp_nf)
    let rp_bn: i32 = ptex.ptex_open_mem(fixtures.c_ptex_black_nbconst(), 162, pt)
    let kp_bn: bool = rp_bn != 0
    ie_check(kp_bn)
    if kp_bn {
        let e_in: i32 = ptex.ptex_eval_bilinear(pt, 0, 0.5, 0.5, 0, 1, px)
        let v_in: f64 = mem.load_f64(px)
        let ke_in: bool = e_in != 0
        let kv_in: bool = ie_near(v_in, 0.5, 9.999999747378752e-5)
        ie_check(ke_in)
        ie_check(kv_in)
        mem.store_f64(px, 99.0)
        let e_out1: i32 = ptex.ptex_eval_bilinear(pt, 0, 0.5, -0.5, 0, 1, px)
        let v_out1: f64 = mem.load_f64(px)
        let ke_o1: bool = e_out1 != 0
        let kv_o1: bool = v_out1 == 0.0
        ie_check(ke_o1)
        ie_check(kv_o1)
        mem.store_f64(px, 99.0)
        let e_out2: i32 = ptex.ptex_eval_bilinear(pt, 0, 0.5, -1.5, 0, 1, px)
        let v_out2: f64 = mem.load_f64(px)
        let ke_o2: bool = e_out2 != 0
        let kv_o2: bool = v_out2 == 0.0
        ie_check(ke_o2)
        ie_check(kv_o2)
        let qnan2: f64 = mem.f32_from_bits(2143289344 as u32) as f64
        mem.store_f64(px, 77.0)
        let e_nb: i32 = ptex.ptex_eval_bilinear(pt, 0, qnan2, 0.5, 0, 1, px)
        let v_nb: f64 = mem.load_f64(px)
        let ke_nb: bool = e_nb == 0
        let kv_nb: bool = v_nb == 0.0
        ie_check(ke_nb)
        ie_check(kv_nb)
        mem.store_f64(px, 77.0)
        let e_np: i32 = ptex.ptex_eval_point(pt, 0, qnan2, 0.5, 0, 1, px)
        let v_np: f64 = mem.load_f64(px)
        let ke_np: bool = e_np == 0
        let kv_np: bool = v_np == 0.0
        ie_check(ke_np)
        ie_check(kv_np)
        ptex.ptex_free(pt)
    }
    ie_end()
}

pub fn test_io_ext_all() {
    t_ptex_real()
    t_ptex_synth()
    t_nanovdb()
    t_dwa_lut()
    t_exr_piz_pxr24()
    t_exr_dwaa_rgba()
    ffi.lml_test_record(mem.literal("io_ext/piz16"), check_piz16() as i32)
    ffi.lml_test_record(mem.literal("io_ext/dwaa_rounding"), check_dwaa_rounding() as i32)
    t_exr_dwab_y()
    t_exr_tiled_multipart()
    t_exr_official_piz_dwa_fuzz()
    t_io_ext_security_hardening()
    t_ptex_corner_valence()
    t_io_ext_multithread()
    t_io_ext_d1_regressions()
}
