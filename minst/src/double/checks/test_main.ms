use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use checks.test_core
use checks.test_intersection
use checks.test_integrators
use checks.test_io
use checks.test_io_ext
use checks.test_math
use checks.test_motion
use checks.test_parity_fixes
use checks.test_phase5
use checks.test_phase6
use checks.test_phase7
use checks.test_runtime
use formats.image
use formats.nanovdb
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.bssrdf
use render.bvh
use render.film_camera
use render.lights
use render.media
use render.shapes
use render.shapes_ext
use scene.parser
use scene.scene
use common.check_conformance
use common.check_render
use std.native as mem
use tables.fixtures

pub fn entry() -> i32 {
    ffi.lml_fs_mkdir_p(mem.literal("build/test_tmp"), 493)
    ffi.lml_test_reset()
    test_runtime.test_runtime_all()
    test_math.test_math_all()
    test_io.test_io_all()
    test_io_ext.test_io_ext_all()
    test_core.test_core_all()
    check_render.run()
    check_conformance.run()
    test_intersection.test_intersection()
    test_motion.test_motion_all()
    test_integrators.test_integrators_all()
    test_phase5.test_phase5_all()
    test_phase6.test_phase6_all()
    test_phase7.test_phase7_all()
    test_parity_fixes.test_parity_fixes_all()
    test_fp64_all()
    let rc: i32 = ffi.lml_test_finish()
    return rc
}

// Generic reference ratio-tracking loop using medium_iter_init/next + rng_uniform_f32
fn fp64_generic_nvdb_tr(med: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f64, rng: usize) -> f64 {
    let it: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 32)
    let lams: rec.F64x4 = vec.with_f64x4_0(rec.F64x4 { x: 550.0, y: 550.0, z: 550.0, w: 550.0 }, 550.0)
    media.medium_iter_init(med, ro, rd, tmax, lams, it)
    let u0: f64 = film_camera.rng_uniform_f32(rng)
    var tr_s: f64 = 1.0
    var u_s: f64 = u0
    var exit_seg_loop: i32 = 0
    loop {
        let seg: rec.MajorantSeg = media.medium_iter_next(it)
        if seg.valid == 0 {
            exit_seg_loop = 0
            break
        }
        let t0: f64 = seg.t_min
        let t1: f64 = seg.t_max
        let sm: f64 = seg.sigma_maj.x
        let sm_pos: bool = sm > 0.0
        var tr_seg_end: f64 = 0.0
        var u_seg_end: f64 = 0.0
        if sm_pos && (t0 < t1) {
            var tc: f64 = t0
            var tr_e: f64 = tr_s
            var u_e: f64 = u_s
            var exit_ev_loop: i32 = 0
            loop {
                let dt: f64 = sampling.sample_exponential(u_e, sm)
                let tn: f64 = tc + dt
                let u_next: f64 = film_camera.rng_uniform_f32(rng)
                if !(tn < t1) {
                    tr_seg_end = tr_e
                    u_seg_end = u_next
                    exit_ev_loop = 0
                    break
                }
                let px: f64 = ro.x + (tn * rd.x)
                let py: f64 = ro.y + (tn * rd.y)
                let pz: f64 = ro.z + (tn * rd.z)
                let p0: rec.Vec3f = rec.Vec3f { x: px, y: 0.0, z: 0.0 }
                let p1: rec.Vec3f = vec.with_vec3f_1(p0, py)
                let p2: rec.Vec3f = vec.with_vec3f_2(p1, pz)
                let mp: rec.MediumProps = media.medium_sample_point(med, p2, lams)
                let sn: f64 = sm - (mp.sigma_a.x + mp.sigma_s.x)
                if !(sn > 0.0) {
                    exit_ev_loop = 1
                    break
                }
                let tr_next: f64 = tr_e * (sn / sm)
                tc = tn
                tr_e = tr_next
                u_e = u_next
            }
            if exit_ev_loop != 0 {
                exit_seg_loop = 1
                break
            }
        } else {
            tr_seg_end = tr_s
            u_seg_end = u_s
        }
        tr_s = tr_seg_end
        u_s = u_seg_end
    }
    return if exit_seg_loop == 0 { tr_s } else { 0.0 }
}

fn test_fp64_all() {
    let pval: usize = mem.stack(8, 8)
    let pend: usize = mem.stack(8, 8)
    let pos: usize = mem.stack(144, 8)
    let idx: usize = mem.stack(24, 4)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let si0: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 8)
    let si1: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 8)
    let rng_a: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let rng_b: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let cam_xf: usize = mem.stack(layout.TRANSFORM_SIZE, 32)
    let cam: usize = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 32)
    let acc_d: usize = mem.stack(layout.PBRT_NANO_VDB_ACCESSOR_SIZE, 8)
    let rng_f: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let rng_g: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let out_tr: usize = mem.stack(8, 8)
    let out_rl: usize = mem.stack(8, 8)
    let out_ru: usize = mem.stack(8, 8)
    let ply_pos: usize = mem.stack(72, 8)
    let ply_idx: usize = mem.stack(12, 4)
    let ply_m: usize = mem.stack(40, 8)
    let ply_rd: usize = mem.stack(40, 8)
    let ls_vp: usize = mem.stack(8, 8)
    let ls_nvp: usize = mem.stack(4, 4)
    let ls_ip: usize = mem.stack(8, 8)
    let ls_nip: usize = mem.stack(4, 4)
    let mip_img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let mip_mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let bvh_hi: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let bvh_si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 8)
    let rgl_mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 8)
    let rgl_pdf: usize = mem.stack(8, 8)
    let grid_sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let g3: f64 = float_bits.gamma(3)
    let g3_e: f64 = 3.0 * 1.1102230246251565e-16
    let g3_abs: f64 = ffi.fabs_f64(g3 - (g3_e / (1.0 - g3_e)))
    let g3_ok: bool = g3_abs < 1e-15
    let ome: f64 = 1.0 - 1.1102230246251565e-16
    let ome_gt: bool = ome > 0.9999999403953552
    ffi.lml_test_record(mem.literal("fp64/constants"), (g3_ok && (ome_gt && (ome < 1.0))) as i32)
    let prc: i32 = ffi.lml_parse_f64(mem.literal("1000000.0001234567"), pend, pval)
    let pv: f64 = mem.load_f64(pval)
    let pabs: f64 = ffi.fabs_f64(pv - 1000000.0001234567)
    let p_rc_ok: bool = prc != 0
    ffi.lml_test_record(mem.literal("fp64/parse_f64"), (p_rc_ok && (pabs < 1e-9)) as i32)
    codec.write_vec3f(pos, rec.Vec3f { x: -1.0, y: -1.0, z: 1000000.0001 })
    codec.write_vec3f(pos + layout.VEC3F_SIZE, rec.Vec3f { x: 1.0, y: -1.0, z: 1000000.0001 })
    codec.write_vec3f(pos + 2 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: 0.0, y: 1.0, z: 1000000.0001 })
    codec.write_vec3f(pos + 3 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: -1.0, y: -1.0, z: 1000000.0002 })
    codec.write_vec3f(pos + 4 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: 1.0, y: -1.0, z: 1000000.0002 })
    codec.write_vec3f(pos + 5 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: 0.0, y: 1.0, z: 1000000.0002 })
    codec.write_i32_array6(idx, rec.I32Array6 { item0: 0, item1: 1, item2: 2, item3: 3, item4: 4, item5: 5 })
    let m0: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_2(rec.PbrtTriMesh { n_verts: 6, n_tris: 2, positions: 0, normals: 0, uv: 0, indices: 0, mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 }, pos)
    let m1: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_5(m0, idx)
    codec.write_pbrt_tri_mesh(mesh, m1)
    let h0: i32 = shapes.tri_intersect(mesh, 0, 0, rec.Vec3f { x: 0.0, y: 0.0, z: 999999.0 }, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, 10.0, si0)
    let h1: i32 = shapes.tri_intersect(mesh, 0, 1, rec.Vec3f { x: 0.0, y: 0.0, z: 999999.0 }, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, 10.0, si1)
    let t0: f64 = mem.load_f64(si0 + layout.SURFACE_INTERACTION_T)
    let t1: f64 = mem.load_f64(si1 + layout.SURFACE_INTERACTION_T)
    let ta0: f64 = ffi.fabs_f64(t0 - 1.0001)
    let ta1: f64 = ffi.fabs_f64(t1 - 1.0002)
    let e0: f64 = mem.load_f64(si0 + layout.SURFACE_INTERACTION_ERROR + layout.VEC3F_Z)
    let ok_h0: bool = h0 == 1
    let ok_h1: bool = h1 == 1
    let ok_t0: bool = ta0 < 1e-06
    let ok_t1: bool = ta1 < 1e-06
    let ok_e0: bool = e0 < 1e-08
    let ok_sep: bool = t1 > t0
    let ta_0: bool = ok_h0 && ok_h1
    let ta_1: bool = ok_t0 && ok_t1
    let ta_2: bool = ok_e0 && ok_sep
    ffi.lml_test_record(mem.literal("fp64/high_offset_triangle"), ((ta_0 && ta_1) && ta_2) as i32)
    ffi.lml_rng_set_sequence(rng_a, 1311768467463790320, 1147797409030816545)
    ffi.lml_rng_set_sequence(rng_b, 1311768467463790320, 1147797409030816545)
    var ri: i32 = 0
    var rok: bool = true
    var rok1: bool = false
    loop {
        let got_u: f64 = film_camera.rng_uniform_f32(rng_a)
        let v0: i32 = ffi.lml_rng_uniform_u32(rng_b)
        let v1: i32 = ffi.lml_rng_uniform_u32(rng_b)
        let vf: f64 = ((v0 as u32 as i64 << 32) | v1 as u32 as i64) as u64 as f64
        let ref_u: f64 = ffi.minnum_f64(vf * 5.421010862427522e-20, 0.9999999999999999)
        let gb: i64 = mem.f64_bits(got_u) as i64
        rok1 = rok && (gb == mem.f64_bits(ref_u) as i64)
        let ri1: i32 = ri + 1
        if !(ri1 < 16) {
            break
        }
        ri = ri1
        rok = rok1
    }
    let sa_end: i64 = mem.load_i64(rng_a)
    let sb_end: i64 = mem.load_i64(rng_b)
    ffi.lml_test_record(mem.literal("fp64/rng_uniform_v4_parity"), (rok1 && (sa_end == sb_end)) as i32)
    let cie_lut: usize = spectrum.spectrum_cie_xyz_lut()
    let cie0: rec.F64x4 = codec.read_f64x4(cie_lut)
    let cie_abs: f64 = ffi.fabs_f64(cie0.x - 0.0001299)
    let ok_cie: bool = cie_abs < 1e-15
    let pdf550: f64 = spectrum.visible_wavelength_pdf(550.0)
    let pdf550_a: f64 = ffi.fabs_f64(pdf550 - 0.003910539424578098)
    let ok_pdf1: bool = pdf550_a < 1e-14
    let pdf820: f64 = spectrum.visible_wavelength_pdf(820.0)
    let pdf820_a: f64 = ffi.fabs_f64(pdf820 - 0.000262487629526312)
    let ok_pdf2: bool = pdf820_a < 1e-14
    spectrum.colorspace_init_std(0, 0, 0, 0)
    let cs_srgb: usize = spectrum.colorspace_srgb()
    let srgb_rx: f64 = mem.load_f64(cs_srgb)
    let rx_abs: f64 = ffi.fabs_f64(srgb_rx - 0.64)
    let ok_cs: bool = rx_abs < 1e-15
    let gray_p: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(0, rec.Vec3f { x: 0.3, y: 0.3, z: 0.3 })
    let c2_abs: f64 = ffi.fabs_f64(gray_p.c - -0.4364357804719848)
    let ok_rgb2s: bool = c2_abs < 1e-14
    let sp_a: bool = ok_cie && ok_pdf1
    ffi.lml_test_record(mem.literal("fp64/spectrum_and_rgb2spec"), ((sp_a && (ok_pdf2 && ok_cs)) && ok_rgb2s) as i32)
    let rad_b53: f64 = ffi.lml_radical_inverse_indexed_f64(0, 9007199254740992)
    let rad_m3: f64 = ffi.lml_radical_inverse_indexed_f64(1, -1)
    let ok_rb53: bool = rad_b53 == 5.551115123125783e-17
    let rm3_a: f64 = ffi.fabs_f64(rad_m3 - 0.31576462527421995)
    ffi.lml_test_record(mem.literal("fp64/radical_inverse_64bit"), (ok_rb53 && (rm3_a < 1e-14)) as i32)
    // Even a near-unit scale survives the camera-to-render transform.
    // v4 PerspectiveCamera::GenerateRay gives z = 1.0000002 at the center.
    let camera_scale: f64 = 1.0000002
    ffi.lml_xform_scale_f64(camera_scale, camera_scale, camera_scale, cam_xf)
    film_camera.camera_init(cam, 0, cam_xf, 45.0, 64, 64, 0.0, 1.0, 0.0, 1.0, -1, 0, 0.0, 0.0, 0.0, 0.0)
    let cray: rec.Ray = film_camera.camera_generate_ray(cam, rec.Vec2f { x: 32.0, y: 32.0 }, rec.Vec2f { x: 0.5, y: 0.5 }, 0.0)
    let cray_l2: f64 = linalg_shims.vec3_len_sq(cray.direction)
    let scaled = cray.direction.z == camera_scale && cray_l2 == camera_scale * camera_scale
    ffi.lml_test_record(mem.literal("fp64/camera_near_unit_scale"), scaled as i32)
    let dg: usize = ffi.lml_alloc_zero(112)
    let dg_rc: i32 = nanovdb.nanovdb_read_mem(fixtures.fp64_nvdb_fix(), 695, mem.literal("density"), dg)
    var nv_final: bool = false
    if dg_rc != 0 {
        codec.write_pbrt_medium(med, rec.zero_pbrt_medium())
        mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 4)
        ffi.lml_xform_identity_f64(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
        let nbnd: rec.Bounds3f = nanovdb.nanovdb_world_bounds_f32(dg)
        codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, nbnd)
        codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB, rec.Vec3f { x: 0.2, y: 0.2, z: 0.2 })
        codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB, rec.Vec3f { x: 0.8, y: 0.8, z: 0.8 })
        mem.store_f64(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0)
        mem.store_usize(med + layout.PBRT_MEDIUM_DENSITY, dg)
        media.medium_build_majorant(med)
        media.medium_bake(med)
        media.medium_nvdb_accs_init(med, acc_d, 0)
        ffi.lml_rng_set_sequence(rng_f, 77777, 11)
        ffi.lml_rng_set_sequence(rng_g, 77777, 11)
        let hp: i32 = media.medium_nvdb_ratio_track_achrom(med, rec.Vec3f { x: -2.675, y: -1.465, z: -2.495 }, rec.Vec3f { x: 0.6, y: 0.48, z: 0.64 }, 16.0, acc_d, rng_f, 1.0, 1.0, 0.0, out_tr, out_rl, out_ru)
        let tr_fp: f64 = mem.load_f64(out_tr)
        let tr_gp: f64 = fp64_generic_nvdb_tr(med, rec.Vec3f { x: -2.675, y: -1.465, z: -2.495 }, rec.Vec3f { x: 0.6, y: 0.48, z: 0.64 }, 16.0, rng_g)
        let sfp: i64 = mem.load_i64(rng_f)
        let sgp: i64 = mem.load_i64(rng_g)
        let ap_tr: f64 = ffi.fabs_f64(tr_fp - tr_gp)
        let ok_p0: bool = hp == 1
        let ok_p1: bool = sfp == sgp
        let ok_p2: bool = ap_tr < 1e-05
        let ok_p3: bool = tr_fp < 0.999
        ffi.lml_rng_set_sequence(rng_f, 88888, 17)
        ffi.lml_rng_set_sequence(rng_g, 88888, 17)
        let hn: i32 = media.medium_nvdb_ratio_track_achrom(med, rec.Vec3f { x: 6.925, y: 6.215, z: 7.745 }, rec.Vec3f { x: -0.6, y: -0.48, z: -0.64 }, 16.0, acc_d, rng_f, 1.0, 1.0, 0.0, out_tr, out_rl, out_ru)
        let tr_fn: f64 = mem.load_f64(out_tr)
        let tr_gn: f64 = fp64_generic_nvdb_tr(med, rec.Vec3f { x: 6.925, y: 6.215, z: 7.745 }, rec.Vec3f { x: -0.6, y: -0.48, z: -0.64 }, 16.0, rng_g)
        let sfn: i64 = mem.load_i64(rng_f)
        let sgn: i64 = mem.load_i64(rng_g)
        let an_tr: f64 = ffi.fabs_f64(tr_fn - tr_gn)
        let ok_n0: bool = hn == 1
        let ok_n1: bool = sfn == sgn
        let ok_n2: bool = an_tr < 1e-05
        let ok_n3: bool = tr_fn < 0.999
        media.medium_free(med)
        let np_a: bool = ok_p0 && ok_p1
        let np_b: bool = ok_p2 && ok_p3
        let nn_a: bool = ok_n0 && ok_n1
        let nn_b: bool = ok_n2 && ok_n3
        let np_ab: bool = np_a && np_b
        let nv_ok: bool = np_ab && (nn_a && nn_b)
        nv_final = nv_ok
    } else {
        ffi.lml_free(dg)
        nv_final = false
    }
    ffi.lml_test_record(mem.literal("fp64/nvdb_fused_rng_parity"), nv_final as i32)
    codec.write_f64_array9(ply_pos, rec.F64Array9 { item0: 1.25, item1: 2.5, item2: 3.75, item3: 4.0, item4: 5.0, item5: 6.0, item6: 7.0, item7: 8.0, item8: 9.0 })
    codec.write_i32_array3(ply_idx, rec.I32Array3 { item0: 0, item1: 1, item2: 2 })
    let pm0: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_2(rec.I32I32AddrAddrAddrAddrResult { part0: 3, part1: 1, part2: 0, part3: 0, part4: 0, part5: 0 }, ply_pos)
    let pm1: rec.I32I32AddrAddrAddrAddrResult = vec.with_i32_i32_addr_addr_addr_addr_result_5(pm0, ply_idx)
    codec.write_i32_i32_addr_addr_addr_addr_result(ply_m, pm1)
    let pw_rc: i32 = image.ply_write_file(mem.literal("build/test_tmp/ll_fp64_ply_test.ply"), ply_m)
    let pp_after: usize = mem.load_usize(ply_m + 8)
    let ok_nomut: bool = pp_after == ply_pos
    let pr_rc: i32 = image.ply_read_file(mem.literal("build/test_tmp/ll_fp64_ply_test.ply"), ply_rd)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/ll_fp64_ply_test.ply"))
    let pr_ok0: bool = pw_rc != 0
    var ply_res: bool = false
    if pr_ok0 && (pr_rc != 0) {
        let rd_p: usize = mem.load_usize(ply_rd + 8)
        let rd_v0: f64 = mem.load_f64(rd_p)
        let rd_okv: bool = rd_v0 == 1.25
        image.ply_free(ply_rd)
        let ply_ok_all: bool = ok_nomut && rd_okv
        ply_res = ply_ok_all
    } else {
        ply_res = false
    }
    ffi.lml_test_record(mem.literal("fp64/ply_write_no_mutate"), ply_res as i32)
    shapes_ext.loopsubdiv_build(fixtures.fp64_cube_v(), 8, fixtures.fp64_cube_i(), 36, 2, ls_vp, ls_nvp, ls_ip, ls_nip)
    let ls_v: usize = mem.load_usize(ls_vp)
    let ls_nv: i32 = mem.load_i32(ls_nvp)
    let ls_i: usize = mem.load_usize(ls_ip)
    let ls_ni: i32 = mem.load_i32(ls_nip)
    let ls_ok0: bool = ls_v != 0
    let ls_ok1: bool = ls_i != 0
    let ls_ok2: bool = ls_ni == 576
    var ls_res: bool = false
    if (ls_ok0 && ls_ok1) && ls_ok2 {
        let ls_n: usize = shapes_ext.loopsubdiv_limit_normals(ls_v, ls_nv, ls_i, ls_ni)
        if ls_n != 0 {
            var ls_k: i32 = 0
            var ls_xmin: f64 = 1e+30
            var ls_xmax: f64 = -1e+30
            var ls_nxmin: f64 = 1e+30
            var ls_nxmax: f64 = -1e+30
            var ls_xmin1: f64 = 0.0
            var ls_xmax1: f64 = 0.0
            var ls_nxmin1: f64 = 0.0
            var ls_nxmax1: f64 = 0.0
            loop {
                let ls_k64: i64 = ls_k as i64
                let ls_vk: rec.Vec3f = codec.read_vec3f(ls_v + ls_k64 as usize * layout.VEC3F_SIZE)
                let ls_vx: f64 = ls_vk.x
                let ls_lt: bool = ls_vx < ls_xmin
                let ls_gt: bool = ls_vx > ls_xmax
                ls_xmin1 = if ls_lt { ls_vx } else { ls_xmin }
                ls_xmax1 = if ls_gt { ls_vx } else { ls_xmax }
                let ls_nk: rec.Vec3f = codec.read_vec3f(ls_n + ls_k64 as usize * layout.VEC3F_SIZE)
                let ls_nx: f64 = ls_nk.x
                let ls_nlt: bool = ls_nx < ls_nxmin
                let ls_ngt: bool = ls_nx > ls_nxmax
                ls_nxmin1 = if ls_nlt { ls_nx } else { ls_nxmin }
                ls_nxmax1 = if ls_ngt { ls_nx } else { ls_nxmax }
                let ls_k1: i32 = ls_k + 1
                if !(ls_k1 < ls_nv) {
                    break
                }
                ls_k = ls_k1
                ls_xmin = ls_xmin1
                ls_xmax = ls_xmax1
                ls_nxmin = ls_nxmin1
                ls_nxmax = ls_nxmax1
            }
            let ls_dx_ok: bool = (ls_xmax1 - ls_xmin1) > 0.05
            let ls_nx_lo: bool = ls_nxmin1 < -0.9
            let ls_all: bool = ls_dx_ok && (ls_nx_lo && (ls_nxmax1 > 0.9))
            ffi.lml_free(ls_n)
            ffi.lml_free(ls_v)
            ffi.lml_free(ls_i)
            ls_res = ls_all
        } else {
            ffi.lml_free(ls_v)
            ffi.lml_free(ls_i)
            ls_res = false
        }
    } else {
        ffi.lml_free(ls_v)
        ffi.lml_free(ls_i)
        ls_res = false
    }
    ffi.lml_test_record(mem.literal("fp64/loopsubdiv_high_offset"), ls_res as i32)
    let mi_rc: i32 = ffi.lml_img_init(mip_img, 4, 4, 3, 2, 0)
    var mip_res: bool = false
    if mi_rc == 1 {
        var my: i32 = 0
        while !(my >= 4) {
            var mx: i32 = 0
            loop {
                let mrv: f32 = mx as f32 * 0.25 as f32
                let mgv: f32 = my as f32 * 0.25 as f32
                let mbv: f32 = (mx + (my << 2)) as f32 * 0.0625 as f32
                ffi.lml_img_set_channel(mip_img, mx, my, 0, mrv)
                ffi.lml_img_set_channel(mip_img, mx, my, 1, mgv)
                ffi.lml_img_set_channel(mip_img, mx, my, 2, mbv)
                let mx1: i32 = mx + 1
                if !(mx1 < 4) {
                    break
                }
                mx = mx1
            }
            let my1: i32 = my + 1
            my = my1
        }
        let mm_rc: i32 = ffi.lml_mipmap_init(mip_mm, mip_img, 2, 3, 8.0 as f32)
        if mm_rc == 1 {
            let mrgb0: rec.F64F64F64Result = ffi.lml_mipmap_lookup_rgb_f64(mip_mm, 0.3125, 0.8125, 0.05, 0.0, 0.0, 0.05)
            let mrgb1: rec.F64F64F64Result = ffi.lml_mipmap_lookup_rgb_f64(mip_mm, 1000000.3125, -1000000.1875, 0.05, 0.0, 0.0, 0.05)
            let mba: f64 = ffi.fabs_f64(mrgb0.c - mrgb1.c)
            let ok_mrgb: bool = mba < 1e-06
            let mewa0: rec.F64F64F64Result = ffi.lml_mipmap_lookup_ewa_f64(mip_mm, 0.3125, 0.8125, 0.05, 0.02, 0.0, 0.03)
            let mewa1: rec.F64F64F64Result = ffi.lml_mipmap_lookup_ewa_f64(mip_mm, 1000000.3125, -1000000.1875, 0.05, 0.02, 0.0, 0.03)
            let meba: f64 = ffi.fabs_f64(mewa0.c - mewa1.c)
            let mip_all: bool = ok_mrgb && (meba < 1e-6)
            ffi.lml_mipmap_free(mip_mm)
            ffi.lml_img_free(mip_img)
            mip_res = mip_all
        } else {
            ffi.lml_img_free(mip_img)
            mip_res = false
        }
    } else {
        mip_res = false
    }
    ffi.lml_test_record(mem.literal("fp64/mipmap_high_uv"), mip_res as i32)
    let ea_uv: rec.Vec2f = lights.equal_area_sphere_to_square(rec.Vec3f { x: 0.4, y: 0.3, z: 0.8660254037844386 })
    let ea_du: f64 = ea_uv.x - 0.6080391644324659
    let ea_dv: f64 = ea_uv.y - 0.5749735374597535
    let ea_au: f64 = ffi.fabs_f64(ea_du)
    let ea_av: f64 = ffi.fabs_f64(ea_dv)
    let ok_eau: bool = ea_au < 1e-14
    let ok_ea: bool = ok_eau && (ea_av < 1e-14)
    let bm0: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_2(rec.PbrtTriMesh { n_verts: 8, n_tris: 12, positions: 0, normals: 0, uv: 0, indices: 0, mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 }, fixtures.fp64_cube_v())
    let bm1: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_5(bm0, fixtures.fp64_cube_i())
    codec.write_pbrt_tri_mesh(mesh, bm1)
    let bvh_rc: i32 = bvh.bvh_build(bvh_hi, mesh, 1)
    var ea_bvh_res: bool = false
    if bvh_rc != 0 {
        let bhit: i32 = bvh.bvh_intersect(bvh_hi, rec.Vec3f { x: 9999999.0, y: 0.0, z: 0.0 }, rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }, 10.0, bvh_si)
        let bt: f64 = mem.load_f64(bvh_si + layout.SURFACE_INTERACTION_T)
        let bta: f64 = ffi.fabs_f64(bt - 0.95)
        let ok_bh: bool = bhit == 1
        let ok_bvh: bool = ok_bh && (bta < 1e-9)
        bvh.bvh_free(bvh_hi)
        let ea_bvh_ok: bool = ok_ea && ok_bvh
        ea_bvh_res = ea_bvh_ok
    } else {
        ea_bvh_res = false
    }
    ffi.lml_test_record(mem.literal("fp64/equal_area_and_bvh_mbvh"), ea_bvh_res as i32)
    let rw_rc: i32 = image.write_entire_file(mem.literal("build/test_tmp/ll_fp64_rgl_test.bsdf"), fixtures.fp64_rgl_fix(), 699)
    var rgl_res: bool = false
    if rw_rc != 0 {
        let rgl_id: i32 = bssrdf.measured_bsdf_load(mem.literal("build/test_tmp/ll_fp64_rgl_test.bsdf"))
        ffi.lml_fs_remove(mem.literal("build/test_tmp/ll_fp64_rgl_test.bsdf"))
        if rgl_id >= 0 {
            codec.write_pbrt_material(rgl_mat, rec.zero_pbrt_material())
            mem.store_i32(rgl_mat + layout.PBRT_MATERIAL_TEXTURE0, rgl_id)
            let rgl_wo: rec.Vec3f = vec.with_vec3f_1(rec.Vec3f { x: 0.0, y: 0.25, z: 0.9682355452271357 }, 0.25)
            let rgl_wi: rec.Vec3f = vec.with_vec3f_2(rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }, 1.0)
            let rgl_f: rec.F64x4 = bssrdf.measured_bsdf_f_and_pdf(rgl_mat, rgl_wo, rgl_wi, rec.F64x4 { x: 400.0, y: 550.0, z: 700.0, w: 550.0 }, rgl_pdf)
            let rp_v: f64 = mem.load_f64(rgl_pdf)
            let rd0: f64 = rgl_f.x - 0.05
            let rd1: f64 = rgl_f.y - 0.125
            let rd2: f64 = rgl_f.z - 0.2
            let ra0: f64 = ffi.fabs_f64(rd0)
            let ra1: f64 = ffi.fabs_f64(rd1)
            let ra2: f64 = ffi.fabs_f64(rd2)
            let ok_rf0: bool = ra0 < 1e-05
            let ok_rf1: bool = ra1 < 1e-05
            let ok_rf2: bool = ra2 < 1e-05
            let ok_rp0: bool = rp_v > 0.0
            let ok_rp1: bool = rp_v < 1000000.0
            let rgl_s: rec.BSDFSample = bssrdf.measured_bsdf_sample(rgl_mat, rgl_wo, rec.Vec2f { x: 0.5, y: 0.5 }, rec.F64x4 { x: 400.0, y: 550.0, z: 700.0, w: 550.0 })
            let ok_rsf: bool = rgl_s.f.y > 0.0
            let ok_rsp: bool = rgl_s.pdf > 0.0
            let rgl_a0: bool = ok_rf0 && ok_rf1
            let rgl_a1: bool = ok_rf2 && ok_rp0
            let rgl_a2: bool = ok_rp1 && ok_rsf
            let rgl_a01: bool = rgl_a0 && rgl_a1
            let rgl_ok: bool = rgl_a01 && (rgl_a2 && ok_rsp)
            rgl_res = rgl_ok
        } else {
            rgl_res = false
        }
    } else {
        rgl_res = false
    }
    ffi.lml_test_record(mem.literal("fp64/rgl_measured_brdf"), rgl_res as i32)
    let gw_rc: i32 = scene_files.write_text(mem.literal("build/test_tmp/ll_fp64_grid_test.pbrt"), fixtures.fp64_grid_pbrt())
    var grid_res: bool = false
    if gw_rc != 0 {
        scene.scene_init(grid_sc)
        let gp_rc: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/ll_fp64_grid_test.pbrt"), grid_sc)
        ffi.lml_fs_remove(mem.literal("build/test_tmp/ll_fp64_grid_test.pbrt"))
        let gp_nm: i32 = mem.load_i32(grid_sc + layout.PBRT_SCENE_N_MEDIA)
        let gp_ok0: bool = gp_rc != 0
        if gp_ok0 && (gp_nm == 2) {
            let gp_mp: usize = mem.load_usize(grid_sc + layout.PBRT_SCENE_MEDIA)
            let g_pt: rec.Vec3f = vec.with_vec3f_0(rec.Vec3f { x: 0.75, y: 0.75, z: 0.75 }, 0.75)
            let ug_mp: rec.MediumProps = media.medium_sample_point(gp_mp, g_pt, rec.F64x4 { x: 550.0, y: 550.0, z: 550.0, w: 550.0 })
            let ug_a: f64 = ffi.fabs_f64(ug_mp.sigma_s.x - 7.0)
            let ok_ug_ss: bool = ug_a < 0.01
            let ok_ug_le: bool = ug_mp.le.x > 0.0
            let rg_mp: rec.MediumProps = media.medium_sample_point(gp_mp + layout.PBRT_MEDIUM_SIZE, g_pt, rec.F64x4 { x: 550.0, y: 550.0, z: 550.0, w: 550.0 })
            let rg_a: f64 = ffi.fabs_f64(rg_mp.sigma_s.x - 0.9)
            let ok_rg_ss: bool = rg_a < 0.01
            scene.scene_free(grid_sc)
            let grid_ok: bool = (ok_ug_ss && ok_ug_le) && ok_rg_ss
            grid_res = grid_ok
        } else {
            scene.scene_free(grid_sc)
            grid_res = false
        }
    } else {
        grid_res = false
    }
    ffi.lml_test_record(mem.literal("fp64/grid_media_parse"), grid_res as i32)
}
