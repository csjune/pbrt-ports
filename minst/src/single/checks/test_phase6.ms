use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use formats.display
use formats.image
use formats.image_io
use formats.nanovdb
use formats.pyramid
use formats.ptex
use integrators.path
use integrators.wavefront
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.bssrdf
use render.bvh
use render.bxdf
use render.film_camera
use render.light_setup
use render.lights
use render.materials
use render.media
use render.portal
use render.procedural
use integrators.bdpt
use render.realistic_cam
use render.shapes
use render.shapes_ext
use render.texture_albedo
use scene.format_upgrade
use scene.parser
use scene.scene
use std.native as mem
use tables.fixtures
use tables.rgb2spec_init
use tables.spectrum_data

fn p6_begin(name: usize) {
    mem.store_usize(fixtures.p6_name(), name)
    mem.store_i32(fixtures.p6_ok(), 1)
}

fn p6_check(cond: bool) {
    if cond {
        return
    }
    mem.store_i32(fixtures.p6_ok(), 0)
}

fn p6_end() {
    let nm: usize = mem.load_usize(fixtures.p6_name())
    let ok_value: i32 = mem.load_i32(fixtures.p6_ok())
    ffi.lml_test_record(nm, ok_value)
}

fn p6_near(a: f32, b: f32, eps: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(a - b)
    return ad <= eps
}

fn p6_is_finite(v: f32) -> bool {
    return (v - v) == 0.0 as f32
}

fn p6_buf_contains(hay: usize, hlen: i32, needle: usize) -> bool {
    let nlen: i32 = ffi.lml_str_len(needle)
    let bad: bool = nlen <= 0
    if bad || (nlen > hlen) {
        return false
    }
    let lim: i32 = hlen - nlen
    var i: i32 = 0
    var exit_oloop: i32 = 0
    loop {
        if i > lim {
            exit_oloop = 0
            break
        }
        var j: i32 = 0
        var exit_iloop: i32 = 0
        loop {
            if j >= nlen {
                exit_iloop = 0
                break
            }
            let hc: u8 = mem.load_u8(hay + (i + j) as i64 as usize)
            let nc: u8 = mem.load_u8(needle + j as i64 as usize)
            if hc != nc {
                exit_iloop = 1
                break
            }
            let j1: i32 = j + 1
            j = j1
        }
        if exit_iloop == 0 {
            exit_oloop = 1
            break
        }
        let i1: i32 = i + 1
        i = i1
    }
    return exit_oloop != 0
}

fn t_p6_half() {
    p6_begin(mem.literal("phase6/half_float_overflow_fix"))
    let h_max: i16 = ffi.lml_f32_to_half(65504.0 as f32)
    p6_check(h_max == 31743)
    let rt_max: f32 = ffi.lml_half_to_f32(h_max)
    p6_check(rt_max == 65504.0 as f32)
    let h_hi: i16 = ffi.lml_f32_to_half(mem.f32_from_bits(1199566847 as u32))
    p6_check(h_hi == 31743)
    let h_ov: i16 = ffi.lml_f32_to_half(mem.f32_from_bits(1199566848 as u32))
    p6_check(h_ov == 31744)
    let h_nmax: i16 = ffi.lml_f32_to_half(-65504.0 as f32)
    p6_check(h_nmax == -1025)
    let h_one: i16 = ffi.lml_f32_to_half(1.0 as f32)
    p6_check(h_one == 15360)
    p6_end()
}

fn t_p6_io() {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let pfm_buf: usize = mem.stack(64, 4)
    let bad_buf: usize = mem.stack(32, 4)
    p6_begin(mem.literal("phase6/io_exr_ext_png_pfm_oob"))
    let r_piz: i32 = image_io.image_read(mem.literal("tests/data/comp_piz.exr"), img)
    p6_check(r_piz != 0)
    let w_piz: i32 = mem.load_i32(img)
    p6_check(w_piz > 0)
    ffi.lml_img_free(img)
    let r_dwa: i32 = image_io.image_read(mem.literal("tests/data/dwaa-rgba.exr"), img)
    p6_check(r_dwa != 0)
    let c_dwa: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
    p6_check(c_dwa == 5)
    ffi.lml_img_free(img)
    let r_til: i32 = image_io.image_read(mem.literal("tests/data/dwaa-tiled-layers.exr"), img)
    p6_check(r_til != 0)
    let w_til: i32 = mem.load_i32(img)
    let c_til: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
    let kt1: bool = w_til > 0
    let kt2: bool = c_til == 6
    p6_check(kt1)
    p6_check(kt2)
    ffi.lml_img_free(img)
    let r_mp: i32 = image_io.image_read(mem.literal("tests/data/multipart.exr"), img)
    p6_check(r_mp != 0)
    let w_mp: i32 = mem.load_i32(img)
    let c_mp: i32 = mem.load_i32(img + layout.PBRT_IMAGE_CHANNELS)
    let km1: bool = w_mp > 0
    let km2: bool = c_mp == 3
    p6_check(km1)
    p6_check(km2)
    ffi.lml_img_free(img)
    let r_bp: i32 = image_io.image_read(mem.literal("tests/data/comp_bad_bounds_piz.exr"), img)
    p6_check(r_bp == 0)
    let r_bi: i32 = image_io.image_read(mem.literal("tests/data/invalid.exr"), img)
    p6_check(r_bi == 0)
    mem.copy(pfm_buf, mem.literal("PF\n2 1\n-2.0\n"), 12 as usize)
    mem.store_f32(pfm_buf + 12, 0.25 as f32)
    mem.store_f32(pfm_buf + 16, 0.5 as f32)
    mem.store_f32(pfm_buf + 20, 0.75 as f32)
    mem.store_f32(pfm_buf + 24, 1.0 as f32)
    mem.store_f32(pfm_buf + 28, 0.0 as f32)
    mem.store_f32(pfm_buf + 32, 0.5 as f32)
    let r_pfm: i32 = ffi.lml_pfm_decode(pfm_buf, 36, img)
    p6_check(r_pfm != 0)
    let v_pfm0: f32 = ffi.lml_img_get_channel(img, 0, 0, 0, 1)
    let v_pfm1: f32 = ffi.lml_img_get_channel(img, 1, 0, 0, 1)
    let kpf1: bool = p6_near(v_pfm0, 0.5 as f32, 0.001 as f32)
    let kpf2: bool = p6_near(v_pfm1, 2.0 as f32, 0.001 as f32)
    p6_check(kpf1)
    p6_check(kpf2)
    ffi.lml_img_free(img)
    mem.fill(bad_buf, 0, 32 as usize)
    mem.store_u8(bad_buf, 113)
    mem.store_u8(bad_buf + 1, 111)
    mem.store_u8(bad_buf + 2, 105)
    mem.store_u8(bad_buf + 3, 102)
    let rq: i32 = ffi.lml_qoi_decode(bad_buf, 16, img)
    p6_check(rq == 0)
    let rh: i32 = ffi.lml_hdr_decode(bad_buf, 8, img)
    p6_check(rh == 0)
    let rp: i32 = ffi.lml_png_decode(bad_buf, 16, img)
    p6_check(rp == 0)
    p6_end()
}

fn t_p6_accel() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let verts: usize = mem.stack(96, 4)
    let idxs: usize = mem.stack(48, 4)
    let bvh_sah: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let bvh_hl: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let bvh_kd: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let si0: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    let si1: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    let si2: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    p6_begin(mem.literal("phase6/accel_hlbvh_kdtree_parity"))
    let v0: rec.Vec3f = linalg_shims.vec3_make(-2.0 as f32, -1.0 as f32, 0.0 as f32)
    let v1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -1.0 as f32, 0.0 as f32)
    let v2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let v3: rec.Vec3f = linalg_shims.vec3_make(-2.0 as f32, 1.0 as f32, 0.0 as f32)
    let v4: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -1.0 as f32, -1.0 as f32)
    let v5: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, -1.0 as f32, -1.0 as f32)
    let v6: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, 1.0 as f32, -1.0 as f32)
    let v7: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, -1.0 as f32)
    codec.write_vec3f(verts, v0)
    codec.write_vec3f(verts + layout.VEC3F_SIZE, v1)
    codec.write_vec3f(verts + 2 as usize * layout.VEC3F_SIZE, v2)
    codec.write_vec3f(verts + 3 as usize * layout.VEC3F_SIZE, v3)
    codec.write_vec3f(verts + 4 as usize * layout.VEC3F_SIZE, v4)
    codec.write_vec3f(verts + 5 as usize * layout.VEC3F_SIZE, v5)
    codec.write_vec3f(verts + 6 as usize * layout.VEC3F_SIZE, v6)
    codec.write_vec3f(verts + 7 as usize * layout.VEC3F_SIZE, v7)
    mem.store_i32(idxs, 0)
    mem.store_i32(idxs + 4, 1)
    mem.store_i32(idxs + 8, 2)
    mem.store_i32(idxs + 12, 0)
    mem.store_i32(idxs + 16, 2)
    mem.store_i32(idxs + 20, 3)
    mem.store_i32(idxs + 24, 4)
    mem.store_i32(idxs + 28, 5)
    mem.store_i32(idxs + 32, 6)
    mem.store_i32(idxs + 36, 4)
    mem.store_i32(idxs + 40, 6)
    mem.store_i32(idxs + 44, 7)
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE as i64 as usize)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, 8)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, 4)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, verts)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, idxs)
    let bsz: i64 = layout.PBRT_BVH_SIZE as i64
    mem.fill(bvh_sah, 0, bsz as usize)
    mem.fill(bvh_hl, 0, bsz as usize)
    mem.fill(bvh_kd, 0, bsz as usize)
    bvh.bvh_build(bvh_sah, mesh, 1)
    bvh.hlbvh_build(bvh_hl, mesh, 1, 0, 0, 0, 0)
    bvh.kdtree_build(bvh_kd, mesh, 1, 0, 0, 0, 0)
    let ro1: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 0.0 as f32, 5.0 as f32)
    let rd1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let h0_1: i32 = bvh.bvh_intersect(bvh_sah, ro1, rd1, 100.0 as f32, si0)
    let h1_1: i32 = bvh.bvh_intersect(bvh_hl, ro1, rd1, 100.0 as f32, si1)
    let h2_1: i32 = bvh.bvh_intersect(bvh_kd, ro1, rd1, 100.0 as f32, si2)
    let ka0: bool = h0_1 == 1
    let ka1: bool = h1_1 == 1
    let ka2: bool = h2_1 == 1
    p6_check(ka0)
    p6_check(ka1)
    p6_check(ka2)
    let t2_p: usize = si2 + layout.SURFACE_INTERACTION_T
    let t0_1: f32 = mem.load_f32(si0 + layout.SURFACE_INTERACTION_T)
    let t1_1: f32 = mem.load_f32(si1 + layout.SURFACE_INTERACTION_T)
    let t2_1: f32 = mem.load_f32(t2_p)
    let kt1a: bool = p6_near(t1_1, t0_1, 0.001 as f32)
    let kt1b: bool = p6_near(t2_1, t0_1, 0.001 as f32)
    p6_check(kt1a)
    p6_check(kt1b)
    let ro2: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 5.0 as f32)
    let h0_2: i32 = bvh.bvh_intersect(bvh_sah, ro2, rd1, 100.0 as f32, si0)
    let h1_2: i32 = bvh.bvh_intersect(bvh_hl, ro2, rd1, 100.0 as f32, si1)
    let h2_2: i32 = bvh.bvh_intersect(bvh_kd, ro2, rd1, 100.0 as f32, si2)
    let kb0: bool = h0_2 == 1
    let kb1: bool = h1_2 == 1
    let kb2: bool = h2_2 == 1
    p6_check(kb0)
    p6_check(kb1)
    p6_check(kb2)
    let t2_2: f32 = mem.load_f32(t2_p)
    let kt2: bool = p6_near(t2_2, 6.0 as f32, 0.001 as f32)
    p6_check(kt2)
    let ro3: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let p0_3: i32 = bvh.bvh_intersect_p(bvh_sah, ro3, rd1, 100.0 as f32)
    let p1_3: i32 = bvh.bvh_intersect_p(bvh_hl, ro3, rd1, 100.0 as f32)
    let p2_3: i32 = bvh.bvh_intersect_p(bvh_kd, ro3, rd1, 100.0 as f32)
    let kc0: bool = p1_3 == p0_3
    let kc1: bool = p2_3 == p0_3
    p6_check(kc0)
    p6_check(kc1)
    let ro4: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, 10.0 as f32, 5.0 as f32)
    let m1: i32 = bvh.bvh_intersect_p(bvh_hl, ro4, rd1, 100.0 as f32)
    let m2: i32 = bvh.bvh_intersect_p(bvh_kd, ro4, rd1, 100.0 as f32)
    let km_1: bool = m1 == 0
    let km_2: bool = m2 == 0
    p6_check(km_1)
    p6_check(km_2)
    let ro5: rec.Vec3f = linalg_shims.vec3_make(-2.0 as f32, 0.0 as f32, 5.0 as f32)
    let g1: i32 = bvh.bvh_intersect_p(bvh_kd, ro5, rd1, 100.0 as f32)
    p6_check(g1 == 1)
    let rd0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let z0: i32 = bvh.bvh_intersect_p(bvh_sah, ro1, rd0, 100.0 as f32)
    let z1: i32 = bvh.bvh_intersect_p(bvh_hl, ro1, rd0, 100.0 as f32)
    let z2: i32 = bvh.bvh_intersect_p(bvh_kd, ro1, rd0, 100.0 as f32)
    let kz0: bool = z0 == 0
    let kz1: bool = z1 == 0
    let kz2: bool = z2 == 0
    p6_check(kz0)
    p6_check(kz1)
    p6_check(kz2)
    bvh.bvh_free(bvh_sah)
    bvh.bvh_free(bvh_hl)
    bvh.bvh_free(bvh_kd)
    p6_end()
}

fn t_p6_shapes() {
    let sh: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let bpd: usize = mem.stack(layout.BILINEAR_PATCH_DATA_SIZE, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    let tet_v: usize = mem.stack(48, 4)
    let tet_i: usize = mem.stack(48, 4)
    let ov: usize = mem.stack(8, 8)
    let onv: usize = mem.stack(4, 4)
    let oi: usize = mem.stack(8, 8)
    let oni: usize = mem.stack(4, 4)
    p6_begin(mem.literal("phase6/bilinear_and_loopsubdiv"))
    mem.fill(bpd, 0, layout.BILINEAR_PATCH_DATA_SIZE as i64 as usize)
    let p00: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, 0.0 as f32)
    let p01: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 1.0 as f32, 0.0 as f32)
    let p10: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, 0.0 as f32)
    let p11: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 0.5 as f32)
    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P00, p00)
    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P01, p01)
    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P10, p10)
    codec.write_vec3f(bpd + layout.BILINEAR_PATCH_DATA_P11, p11)
    mem.fill(sh, 0, layout.PBRT_SHAPE_SIZE as i64 as usize)
    mem.store_i32(sh + layout.PBRT_SHAPE_KIND, 3)
    mem.store_usize(sh + layout.PBRT_SHAPE_EXTRA, bpd)
    let bnd: rec.Bounds3f = shapes.shape_bounds(sh)
    let kb0: bool = p6_near(bnd.hi.z, 0.5 as f32, 0.001 as f32)
    p6_check(kb0)
    let area: f32 = shapes.shape_area(sh)
    p6_check(area > 3.5 as f32)
    let ro: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let hit: i32 = shapes.shape_intersect(sh, 0, ro, rd, 100.0 as f32, si)
    p6_check(hit == 1)
    let th: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
    let kb3: bool = p6_near(th, 4.875 as f32, 0.001 as f32)
    p6_check(kb3)
    let uv: rec.Vec2f = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
    let kb4: bool = p6_near(uv.x, 0.5 as f32, 0.001 as f32)
    let kb5: bool = p6_near(uv.y, 0.5 as f32, 0.001 as f32)
    p6_check(kb4)
    p6_check(kb5)
    let rom: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 0.0 as f32, 5.0 as f32)
    let miss: i32 = shapes.shape_intersect_p(sh, rom, rd, 100.0 as f32)
    p6_check(miss == 0)
    let tv0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let tv1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let tv2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let tv3: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    codec.write_vec3f(tet_v, tv0)
    codec.write_vec3f(tet_v + layout.VEC3F_SIZE, tv1)
    codec.write_vec3f(tet_v + 2 as usize * layout.VEC3F_SIZE, tv2)
    codec.write_vec3f(tet_v + 3 as usize * layout.VEC3F_SIZE, tv3)
    let tip2: usize = tet_i + 8
    mem.store_i32(tet_i, 0)
    mem.store_i32(tet_i + 4, 2)
    mem.store_i32(tip2, 1)
    mem.store_i32(tet_i + 12, 0)
    mem.store_i32(tet_i + 16, 1)
    mem.store_i32(tet_i + 20, 3)
    mem.store_i32(tet_i + 24, 1)
    mem.store_i32(tet_i + 28, 2)
    mem.store_i32(tet_i + 32, 3)
    mem.store_i32(tet_i + 36, 2)
    mem.store_i32(tet_i + 40, 0)
    mem.store_i32(tet_i + 44, 3)
    shapes_ext.loopsubdiv_build(tet_v, 4, tet_i, 12, 2, ov, onv, oi, oni)
    let lv_nv: i32 = mem.load_i32(onv)
    let lv_ni: i32 = mem.load_i32(oni)
    let ov_p: usize = mem.load_usize(ov)
    let oi_p: usize = mem.load_usize(oi)
    let kl0: bool = lv_ni == 192
    let kl1: bool = lv_nv > 10
    p6_check(kl0)
    p6_check(kl1)
    let on_p: usize = shapes_ext.compute_smooth_normals(ov_p, lv_nv, oi_p, lv_ni)
    p6_check(on_p != 0)
    let n0_v: rec.Vec3f = codec.read_vec3f(on_p)
    let n0_len: f32 = linalg_shims.vec3_len(n0_v)
    let kn_u: bool = p6_near(n0_len, 1.0 as f32, 0.001 as f32)
    p6_check(kn_u)
    ffi.lml_free(on_p)
    ffi.lml_free(ov_p)
    ffi.lml_free(oi_p)
    shapes_ext.loopsubdiv_build(tet_v, 4, tet_i, 0, 2, ov, onv, oi, oni)
    let e_ni: i32 = mem.load_i32(oni)
    let e_ov: usize = mem.load_usize(ov)
    let e_oi: usize = mem.load_usize(oi)
    p6_check(e_ni == 0)
    ffi.lml_free(e_ov)
    ffi.lml_free(e_oi)
    mem.store_i32(tip2, 99)
    shapes_ext.loopsubdiv_build(tet_v, 4, tet_i, 12, 1, ov, onv, oi, oni)
    let oob_ni: i32 = mem.load_i32(oni)
    p6_check(oob_ni == 0)
    p6_end()
}

fn t_p6_mats() {
    let sa: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let ss: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let mats: usize = ffi.lml_alloc_zero((layout.PBRT_MATERIAL_SIZE * 5) as i64)
    let mtex: usize = mem.stack(layout.PBRT_TEXTURE_SIZE, 8)
    p6_begin(mem.literal("phase6/materials_mix_sss_measured"))
    let ok_sk: i32 = bssrdf.measured_sss_preset(mem.literal("Skin1"), sa, ss)
    let no_uk: i32 = bssrdf.measured_sss_preset(mem.literal("NoSuchPreset"), sa, ss)
    let km0: bool = ok_sk == 1
    let km1: bool = no_uk == 0
    p6_check(km0)
    p6_check(km1)
    let sa_v: rec.Vec3f = codec.read_vec3f(sa)
    let ss_v = codec.read_vec3f(ss)
    p6_check(sa_v.x == 0.032 && sa_v.y == 0.17 && sa_v.z == 0.48)
    p6_check(ss_v.x == 0.74 && ss_v.y == 0.88 && ss_v.z == 1.01)
    let bs08: f32 = bssrdf.burley_s(0.8 as f32)
    let kb0: bool = p6_near(bs08, 1.05 as f32, 0.001 as f32)
    p6_check(kb0)
    let br: f32 = bssrdf.burley_eval_sr(0.8 as f32, 0.01 as f32, 0.005 as f32)
    let bsr: f32 = bssrdf.burley_sample_sr(0.01 as f32, 0.5 as f32)
    let kb1: bool = br > 0.0 as f32
    let kb2: bool = bsr > 0.0 as f32
    p6_check(kb1)
    p6_check(kb2)
    let m1: usize = mats + layout.PBRT_MATERIAL_SIZE
    let m2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE
    let m3: usize = mats + 3 as usize * layout.PBRT_MATERIAL_SIZE
    let m4: usize = mats + 4 as usize * layout.PBRT_MATERIAL_SIZE
    mem.store_i32(mats + layout.PBRT_MATERIAL_TEXTURE0, -1)
    let red: rec.Vec3f = linalg_shims.vec3_make(0.8 as f32, 0.1 as f32, 0.1 as f32)
    codec.write_vec3f(mats + layout.PBRT_MATERIAL_RGB0, red)
    mem.store_i32(m1 + layout.PBRT_MATERIAL_TEXTURE0, -1)
    let blu: rec.Vec3f = linalg_shims.vec3_make(0.1 as f32, 0.1 as f32, 0.8 as f32)
    codec.write_vec3f(m1 + layout.PBRT_MATERIAL_RGB0, blu)
    let m2_a: usize = m2 + layout.PBRT_MATERIAL_TEXTURE0
    let m2_b: usize = m2 + layout.PBRT_MATERIAL_TEXTURE1
    let m2_t: usize = m2 + layout.PBRT_MATERIAL_TEXTURE2
    let m2_amt: usize = m2 + layout.PBRT_MATERIAL_ROUGHNESS_U
    mem.store_i32(m2 + layout.PBRT_MATERIAL_KIND, 9)
    mem.store_i32(m2_a, 0)
    mem.store_i32(m2_b, 1)
    mem.store_i32(m2_t, -1)
    mem.store_f32(m2_amt, 0.5 as f32)
    let m3_r0: usize = m3 + layout.PBRT_MATERIAL_ROUGHNESS_U
    let m3_r1: usize = m3 + layout.PBRT_MATERIAL_ROUGHNESS_V
    mem.store_i32(m3 + layout.PBRT_MATERIAL_KIND, 10)
    let ss_v: rec.Vec3f = codec.read_vec3f(ss)
    codec.write_vec3f(m3 + layout.PBRT_MATERIAL_RGB0, sa_v)
    codec.write_vec3f(m3 + layout.PBRT_MATERIAL_RGB1, ss_v)
    mem.store_f32(m3_r0, 0.1 as f32)
    mem.store_f32(m3_r1, 0.1 as f32)
    mem.store_f32(m3 + layout.PBRT_MATERIAL_ETA, 1.33 as f32)
    let mid_meas: i32 = bssrdf.measured_bsdf_load(0)
    p6_check(mid_meas >= 0)
    mem.store_i32(m4 + layout.PBRT_MATERIAL_KIND, 11)
    mem.store_i32(m4 + layout.PBRT_MATERIAL_TEXTURE0, mid_meas)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let dpdu: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let uv0: rec.Vec2f = rec.Vec2f { x: 0.5 as f32, y: 0.0 }
    let uv: rec.Vec2f = vec.with_vec2f_1(uv0, 0.5 as f32)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.5 as f32, 1.0 as f32)
    let wo: rec.Vec3f = linalg_shims.vec3_normalize(wo0)
    let wi0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, -0.5 as f32, 1.0 as f32)
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(wi0)
    let fm_half: rec.F32x4 = bxdf.bsdf_f_ex(mats, 2, 0, ns, dpdu, uv, wo, wi, lams)
    let avg_mh: f32 = spectrum.spec_avg(fm_half)
    p6_check(avg_mh > 0.0 as f32)
    let smh: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 2, 0, ns, dpdu, uv, wo, 0.25 as f32, uv, lams)
    let smh_wi: rec.Vec3f = smh.wi
    let chk_f: rec.F32x4 = bxdf.bsdf_f_ex(mats, 2, 0, ns, dpdu, uv, wo, smh_wi, lams)
    let chk_p: f32 = bxdf.bsdf_pdf_ex(mats, 2, 0, ns, dpdu, uv, wo, smh_wi, lams)
    let smh_fa: f32 = spectrum.spec_avg(smh.f)
    let chk_fa: f32 = spectrum.spec_avg(chk_f)
    let km_mis0: bool = p6_near(smh_fa, chk_fa, 0.001 as f32)
    let km_mis1: bool = p6_near(smh.pdf, chk_p, 0.001 as f32)
    p6_check(km_mis0)
    p6_check(km_mis1)
    mem.store_f32(m2_amt, 0.0 as f32)
    let sm0: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 2, 0, ns, dpdu, uv, wo, 0.0 as f32, uv, lams)
    let sm0_p: f32 = sm0.pdf
    let km4a: bool = p6_is_finite(sm0_p)
    let km4b: bool = sm0_p > 0.0 as f32
    p6_check(km4a)
    p6_check(km4b)
    mem.store_f32(m2_amt, 1.0 as f32)
    let sm1: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 2, 0, ns, dpdu, uv, wo, 0.99999994 as f32, uv, lams)
    let sm1_p: f32 = sm1.pdf
    let km5a: bool = p6_is_finite(sm1_p)
    let km5b: bool = sm1_p > 0.0 as f32
    p6_check(km5a)
    p6_check(km5b)
    let fs_v: rec.F32x4 = bxdf.bsdf_f_ex(mats, 3, 0, ns, dpdu, uv, wo, wi, lams)
    let ps_v: f32 = bxdf.bsdf_pdf_ex(mats, 3, 0, ns, dpdu, uv, wo, wi, lams)
    let ss_s: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 3, 0, ns, dpdu, uv, wo, 0.5 as f32, uv, lams)
    let avg_fs: f32 = spectrum.spec_avg(fs_v)
    let ks0: bool = avg_fs > 0.0 as f32
    let ks1: bool = ps_v > 0.0 as f32
    let ks2: bool = ss_s.pdf > 0.0 as f32
    p6_check(ks0)
    p6_check(ks1)
    p6_check(ks2)
    // A transmissive surface sample must reach the separate BSSRDF probe.
    p6_check(ss_s.wi.z < 0.0)
    let sss_prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    let ss_prepared = bxdf.bsdf_prepare(mats, 3, 0, rec.zero_vec3f(), 0, ns, dpdu, uv, rec.zero_texture_diffs(), wo, lams, 0, sss_prep)
    p6_check(ss_prepared == 1)
    let ss_cached = bxdf.bsdf_prepared_sample(sss_prep, ns, dpdu, 0.5, uv, lams, 0)
    p6_check(ss_cached.pdf == ss_s.pdf)
    mem.store_f32(m3_r0, 0.0 as f32)
    mem.store_f32(m3_r1, 0.0 as f32)
    let ss_f_smooth = bxdf.bsdf_f_ex(mats, 3, 0, ns, dpdu, uv, wo, wi, lams)
    let ss_pdf_smooth = bxdf.bsdf_pdf_ex(mats, 3, 0, ns, dpdu, uv, wo, wi, lams)
    p6_check(spectrum.spec_avg(ss_f_smooth) == 0.0)
    p6_check(ss_pdf_smooth == 0.0)
    let wo_gz: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let ss_gz: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 3, 0, ns, dpdu, uv, wo_gz, 0.0 as f32, uv, lams)
    let ss_gz_a: f32 = spectrum.spec_avg(ss_gz.f)
    let ks_gz: bool = p6_is_finite(ss_gz_a)
    p6_check(ks_gz)
    let fms_v: rec.F32x4 = bxdf.bsdf_f_ex(mats, 4, 0, ns, dpdu, uv, wo, wi, lams)
    let pms_v: f32 = bxdf.bsdf_pdf_ex(mats, 4, 0, ns, dpdu, uv, wo, wi, lams)
    let sms_s: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 4, 0, ns, dpdu, uv, wo, 0.5 as f32, uv, lams)
    let avg_fms: f32 = spectrum.spec_avg(fms_v)
    let kms0: bool = avg_fms > 0.0 as f32
    let kms1: bool = pms_v > 0.0 as f32
    let kms2: bool = sms_s.pdf > 0.0 as f32
    p6_check(kms0)
    p6_check(kms1)
    p6_check(kms2)
    mem.fill(mtex, 0, layout.PBRT_TEXTURE_SIZE as i64 as usize)
    let v_amt: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.25 as f32, 0.25 as f32)
    codec.write_vec3f(mtex + layout.PBRT_TEXTURE_VALUE, v_amt)
    mem.store_f32(m3_r0, 0.1 as f32)
    mem.store_f32(m3_r1, 0.1 as f32)
    mem.store_i32(m2_a, 0)
    mem.store_i32(m2_b, 3)
    mem.store_i32(m2_t, 0)
    mem.store_f32(m2_amt, 0.875 as f32)
    let smt: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 2, mtex, ns, dpdu, uv, wo, 0.5 as f32, uv, lams)
    let chk_tp: f32 = bxdf.bsdf_pdf_ex(mats, 2, mtex, ns, dpdu, uv, wo, smt.wi, lams)
    let ktm_ok: bool = p6_near(smt.pdf, chk_tp, 0.001 as f32)
    p6_check(ktm_ok)
    mem.store_i32(m2_a, 2)
    mem.store_i32(m2_b, 2)
    mem.store_i32(m2_t, -1)
    mem.store_f32(m2_amt, 0.5 as f32)
    let fcyc: rec.F32x4 = bxdf.bsdf_f_ex(mats, 2, 0, ns, dpdu, uv, wo, wi, lams)
    let pcyc: f32 = bxdf.bsdf_pdf_ex(mats, 2, 0, ns, dpdu, uv, wo, wi, lams)
    let scyc: rec.BSDFSample = bxdf.bsdf_sample_ex(mats, 2, 0, ns, dpdu, uv, wo, 0.5 as f32, uv, lams)
    let fcyc_a: f32 = spectrum.spec_avg(fcyc)
    let kcy0: bool = fcyc_a == 0.0 as f32
    let kcy1: bool = pcyc == 0.0 as f32
    let kcy2: bool = scyc.pdf == 0.0 as f32
    p6_check(kcy0)
    p6_check(kcy1)
    p6_check(kcy2)
    p6_end()
    ffi.lml_free(mats)
}

fn t_p6_image_scale() {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 16)
    let tex: usize = mem.stack(192, 16)
    let data_value: usize = mem.stack(layout.PBRT_PROC_TEX_DATA_SIZE, 32)
    p6_begin(mem.literal("phase6/image_albedo_scale"))
    let built: i32 = image_io.mipmap_init(mm, fixtures.red_image(), 2, 1, 8.0 as f32)
    let ok_value: bool = built != 0
    p6_check(ok_value)
    if ok_value {
        let scale: usize = tex + 2 as usize * layout.PBRT_TEXTURE_SIZE
        codec.write_pbrt_texture(tex, rec.PbrtTexture { kind: 1, flags: 0, value: rec.zero_vec3f(), u_scale: 1.0 as f32, v_scale: 1.0 as f32, u_offset: 0.0 as f32, v_offset: 0.0 as f32, mip_map: 0, extra: 0, rgb_space: 0 })
        codec.write_pbrt_texture(tex + layout.PBRT_TEXTURE_SIZE, rec.PbrtTexture { kind: 0, flags: 0, value: rec.Vec3f { x: 2.0 as f32, y: 2.0 as f32, z: 2.0 as f32 }, u_scale: 1.0 as f32, v_scale: 1.0 as f32, u_offset: 0.0 as f32, v_offset: 0.0 as f32, mip_map: 0, extra: 0, rgb_space: 0 })
        codec.write_pbrt_texture(scale, rec.PbrtTexture { kind: 4, flags: 0, value: rec.zero_vec3f(), u_scale: 1.0 as f32, v_scale: 1.0 as f32, u_offset: 0.0 as f32, v_offset: 0.0 as f32, mip_map: 0, extra: 0, rgb_space: 0 })
        mem.store_usize(tex + layout.PBRT_TEXTURE_MIP_MAP, mm)
        mem.store_usize(scale + layout.PBRT_TEXTURE_EXTRA, data_value)
        codec.write_pbrt_proc_tex_data(data_value, rec.zero_pbrt_proc_tex_data())
        let b: usize = data_value + layout.PBRT_PROC_TEX_DATA_TEX_B
        mem.store_i32(b, -1)
        codec.write_vec3f(data_value + layout.PBRT_PROC_TEX_DATA_C1, rec.Vec3f { x: 2.0 as f32, y: 2.0 as f32, z: 2.0 as f32 })
        let cs: usize = spectrum.colorspace_for_image(1)
        let wl: rec.F32x4 = vec.fadd_f32x4(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rec.F32x4 { x: 420.0 as f32, y: 510.0 as f32, z: 610.0 as f32, w: 700.0 as f32 })
        let red: rec.F32x4 = materials.albedo_in_space(cs, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, wl)
        let img: rec.F32x4 = texture_albedo.texture_albedo(tex, 2, cs, rec.zero_vec3f(), rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, rec.zero_texture_diffs(), 0, wl)
        p6_check(vec.pack_flagx4(vec.oeq_f32x4_to_flagx4(img, vec.fadd_f32x4(red, red))) == 15)
        codec.write_pbrt_texture(tex, rec.PbrtTexture { kind: 0, flags: 0, value: rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, u_scale: 1.0 as f32, v_scale: 1.0 as f32, u_offset: 0.0 as f32, v_offset: 0.0 as f32, mip_map: 0, extra: 0, rgb_space: 0 })
        mem.store_i32(b, 1)
        let dyn: rec.F32x4 = texture_albedo.texture_albedo(tex, 2, cs, rec.zero_vec3f(), rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, rec.zero_texture_diffs(), 0, wl)
        let dyn_ok: bool = vec.pack_flagx4(vec.oeq_f32x4_to_flagx4(dyn, vec.fadd_f32x4(red, red))) == 15
        p6_check(dyn_ok)
        image.mipmap_free(mm)
    }
    p6_end()
}

fn check_image_product(texs: usize, id: i32, cs: usize, wl: rec.F32x4, expected: rec.F32x4) {
    let p = rec.zero_vec3f()
    let uv = rec.Vec2f { x: 0.5, y: 0.5 }
    let s = texture_albedo.texture_albedo(texs, id, cs, p, p, p, uv, rec.zero_texture_diffs(), 0, wl)
    p6_check(vec.pack_flagx4(vec.oeq_f32x4_to_flagx4(s, expected)) == 15)
}

// Independent v4 references for a bilinear sample of the four center texels.
fn t_p6_image_invert() {
    p6_begin(mem.literal("phase6/image_invert"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/image-invert.pbrt"), sc)
    let count = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let parsed = status != 0 && count == 32
    p6_check(parsed)
    if parsed {
        let texs = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let first = mem.load_usize(texs + layout.PBRT_TEXTURE_MIP_MAP)
        let second = mem.load_usize(texs + layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_MIP_MAP)
        p6_check(first != 0 && first == second)
        let uv = rec.Vec2f { x: 0.5, y: 0.5 }
        let p = rec.zero_vec3f()
        let d = rec.zero_texture_diffs()
        p6_check(procedural.proc_tex_eval_float_diff(texs, 0, p, p, uv, d, 0) == mem.f32_from_bits(0x3F345F09)) // plain
        p6_check(procedural.proc_tex_eval_float_diff(texs, 2, p, p, uv, d, 0) == mem.f32_from_bits(0x3E9741EE)) // opposite
        p6_check(procedural.proc_tex_eval_float_diff(texs, 4, p, p, uv, d, 0) == mem.f32_from_bits(0x3F25D07C)) // half
        p6_check(procedural.proc_tex_eval_float_diff(texs, 6, p, p, uv, d, 0) == 0.0) // clipped
        p6_check(procedural.proc_tex_eval_float_diff(texs, 8, p, p, uv, d, 0) == mem.f32_from_bits(0x3FDA2F84)) // negative
        p6_check(procedural.proc_tex_eval_float_diff(texs, 13, p, p, uv, d, 0) == mem.f32_from_bits(0x3EF17173)) // blend
        let rgb = procedural.proc_tex_eval_rgb_diff(texs, 10, p, p, uv, d, 0)
        p6_check(rgb.x == mem.f32_from_bits(0x3DC3C3C0) && rgb.y == 0.0 && rgb.z == 0.0)
        let cs = spectrum.colorspace_srgb()
        let wl = rec.F32x4 { x: 420.0, y: 510.0, z: 610.0, w: 700.0 }
        let color = texture_albedo.texture_albedo(texs, 10, cs, p, p, p, uv, d, 0, wl)
        p6_check(color.x == mem.f32_from_bits(0x3A8A0500))
        p6_check(color.y == mem.f32_from_bits(0x3B5AC200))
        p6_check(color.z == mem.f32_from_bits(0x3D04CB50))
        p6_check(color.w == mem.f32_from_bits(0x3F666CEC))
        let white = texture_albedo.texture_albedo(texs, 12, cs, p, p, p, uv, d, 0, wl)
        p6_check(white.x == 1.0 && white.y == 1.0 && white.z == 1.0 && white.w == 1.0)
        // The image's own multiplier produces white. Every separate product
        // multiplies the original spectrum after conversion.
        let base = texture_albedo.texture_albedo(texs, 14, cs, p, p, p, uv, d, 0, wl)
        let double_base = vec.fadd_f32x4(base, base)
        let double_color = vec.fadd_f32x4(color, color)
        check_image_product(texs, 16, cs, wl, white)
        check_image_product(texs, 19, cs, wl, double_base)
        check_image_product(texs, 20, cs, wl, double_base)
        check_image_product(texs, 21, cs, wl, double_base)
        check_image_product(texs, 22, cs, wl, rec.zero_f32x4())
        check_image_product(texs, 23, cs, wl, double_color)
        check_image_product(texs, 30, cs, wl, rec.zero_f32x4())
        let half = procedural.proc_tex_eval_float_diff(texs, 4, p, p, uv, d, 0)
        // Scalar products 24 through 27 use both operand orders.
        var i: i32 = 24
        while i < 28 {
            p6_check(procedural.proc_tex_eval_float_diff(texs, i, p, p, uv, d, 0) == half + half)
            i = i + 1
        }
        p6_check(procedural.proc_tex_eval_float_diff(texs, 28, p, p, uv, d, 0) == 0.0)
        p6_check(procedural.proc_tex_eval_float_diff(texs, 31, p, p, uv, d, 0) == 0.0)
    }
    scene.scene_free(sc)
    p6_end()
}

// v4 CPU Evaluate at a fixed point. The first 14 declarations are
// scalar textures and the final three are sampled at 420 nm.
fn pattern_value(texs: usize, i: i32) -> f32 {
    let p = rec.Vec3f { x: -1.5, y: -0.875, z: -1.75 }
    let n = rec.Vec3f { x: 0.6, y: 0.0, z: 0.8 }
    let uv = rec.Vec2f { x: 0.4375, y: -0.4375 }
    let d = rec.TextureDiffs {
        geometric_normal: rec.zero_vec3f(),
        uv: rec.F32x4 { x: 0.015625, y: -0.0078125, z: 0.03125, w: 0.015625 },
        dpdx: rec.Vec3f { x: 0.015625, y: 0.015625, z: -0.0078125 },
        dpdy: rec.Vec3f { x: 0.015625, y: -0.03125, z: 0.015625 }
    }
    if i < 14 {
        return procedural.proc_tex_eval_float_diff(texs, i, p, n, uv, d, 0)
    }
    let wl = rec.F32x4 { x: 420.0, y: 510.0, z: 610.0, w: 700.0 }
    let cs = spectrum.colorspace_srgb()
    let f = texture_albedo.texture_albedo(texs, i, cs, rec.zero_vec3f(), p, n, uv, d, 0, wl)
    return f.x
}

fn t_p6_patterns() {
    p6_begin(mem.literal("phase6/transformed_patterns"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/pattern-grid.pbrt"), sc)
    let count = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let parsed = status != 0 && count == 17
    p6_check(parsed)
    if parsed {
        let texs = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        p6_check(pattern_value(texs, 0) == mem.f32_from_bits(0x3EDCE427)) // direction-float
        p6_check(pattern_value(texs, 1) == mem.f32_from_bits(0xC136F230)) // bilerp-uv-float
        p6_check(pattern_value(texs, 2) == mem.f32_from_bits(0xC0DA6B33)) // bilerp-planar-float
        p6_check(pattern_value(texs, 3) == mem.f32_from_bits(0x3F5A70C1)) // bilerp-spherical-float
        p6_check(pattern_value(texs, 4) == mem.f32_from_bits(0xBFC2554B)) // bilerp-cylindrical-float
        p6_check(pattern_value(texs, 5) == mem.f32_from_bits(0x3D8F5C29)) // dots-planar-float
        p6_check(pattern_value(texs, 6) == mem.f32_from_bits(0x3D8F5C29)) // dots-uv-float
        p6_check(pattern_value(texs, 7) == mem.f32_from_bits(0x3ED63B16)) // checkerboard-planar-float
        p6_check(pattern_value(texs, 8) == mem.f32_from_bits(0x3E11A260)) // checkerboard-cylindrical-float
        p6_check(pattern_value(texs, 9) == mem.f32_from_bits(0x3D8F5C29)) // checkerboard-spherical-float
        p6_check(pattern_value(texs, 10) == mem.f32_from_bits(0x3E11A260)) // checker3-float
        p6_check(pattern_value(texs, 11) == mem.f32_from_bits(0x3EFAFA07)) // wrinkled
        p6_check(pattern_value(texs, 12) == mem.f32_from_bits(0xBE90BAB8)) // fbm
        p6_check(pattern_value(texs, 13) == mem.f32_from_bits(0x3FC00000)) // mix
        p6_check(pattern_value(texs, 14) == mem.f32_from_bits(0x3F56BFCA)) // marble
        p6_check(pattern_value(texs, 15) == mem.f32_from_bits(0x3EF69C27)) // direction-spectrum
        p6_check(pattern_value(texs, 16) == mem.f32_from_bits(0x4096D050)) // bilerp-planar-spectrum
    }
    scene.scene_free(sc)
    p6_end()
}

// The same UV drives direct BSDF calls, prepared samples and the delta
// classification used by direct-light sampling.
// Spectrum maxima are 0.75 and 1 after scaling. With uc=1/2 RGB sums
// would choose reflection even though the blue lane favors transmission.
fn check_spectral_transmission(m: usize) {
    let prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    let pdf = mem.stack(8, 8)
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let x = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let wi = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
    let wl = rec.F32x4 { x: 610.0, y: 420.0, z: 510.0, w: 700.0 }
    let p = rec.zero_vec3f()
    let uv = rec.zero_vec2f()
    let d = rec.zero_texture_diffs()
    let u = rec.Vec2f { x: 0.5, y: 0.5 }
    let cp = sampling.cosine_hemisphere_pdf(1.0 as f32)
    let expected = (1.0 as f32 / 1.75 as f32) * cp
    let sample_pdf = cp / 1.75 as f32
    let f = bxdf.bsdf_f_and_pdf_diff_reg(m, 0, 0, p, 0, n, x, uv, d, n, wi, wl, 0, 0, pdf)
    p6_check(mem.load_f32(pdf) == expected && f.y == cp)
    p6_check(bxdf.bsdf_pdf_diff_reg(m, 0, 0, p, 0, n, x, uv, d, n, wi, wl, 0) == expected)
    let a = bxdf.bsdf_sample_diff_reg(m, 0, 0, p, 0, n, x, uv, d, n, 0.5 as f32, u, wl, 0, 0)
    p6_check(a.flags == 2 && a.pdf == sample_pdf)
    let status = bxdf.bsdf_prepare(m, 0, 0, p, 0, n, x, uv, d, n, wl, 0, prep)
    p6_check(status != 0)
    if status != 0 {
        let fp = bxdf.bsdf_prepared_f_and_pdf(prep, n, wi, wl, 0, pdf)
        p6_check(mem.load_f32(pdf) == expected && fp.y == cp)
        p6_check(bxdf.bsdf_prepared_pdf(prep, n, wi, wl) == expected)
        let b = bxdf.bsdf_prepared_sample(prep, n, x, 0.5 as f32, u, wl, 0)
        p6_check(b.flags == 2 && b.pdf == sample_pdf)
    }
}

fn t_p6_transmission() {
    p6_begin(mem.literal("phase6/spectral_diffuse_transmission"))
    let m = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
    mem.fill(m, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(m, 3)
    mem.store_i32(m + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(m + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(m + layout.PBRT_MATERIAL_TEXTURE2, 1)
    codec.write_vec3f(m + layout.PBRT_MATERIAL_RGB0, rec.Vec3f { x: 0.5, y: 0.5, z: 0.5 })
    codec.write_vec3f(m + layout.PBRT_MATERIAL_RGB1, rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 })
    mem.store_f32(m + layout.PBRT_MATERIAL_PARAM0, 1.5 as f32)
    check_spectral_transmission(m)
    bxdf.material_bake(m, 0, 0)
    check_spectral_transmission(m)
    p6_end()
}

// v4 extended endpoints, including a Kroken hero wavelength through a parsed dielectric.
fn t_p6_named_padding() {
    p6_begin(mem.literal("phase6/named_spectrum_padding"))
    let id = spectrum_data.find_named_spectrum_id(mem.literal("glass-F11"))
    p6_check(spectrum.named_spectrum_eval(id, 360.0625) == 1.8700217008590698 as f32)
    p6_check(spectrum.named_spectrum_eval(id, 358.0) == 0.0)
    let ill = spectrum_data.find_named_spectrum_id(mem.literal("stdillum-F2"))
    p6_check(spectrum.named_spectrum_eval(ill, 782.6875) == 0.019711371511220932 as f32)
    p6_check(spectrum.named_spectrum_eval(ill, 832.0) == 0.0)
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/named-spectrum.pbrt"), sc)
    let nm = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let nl = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let parsed = status != 0 && nm == 2 && nl == 1
    p6_check(parsed)
    if parsed {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        bxdf.material_bake(mats + layout.PBRT_MATERIAL_SIZE, 0, 0)
        let z = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let x = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
        let wl = rec.F32x4 { x: 362.7199222754738, y: 480.0, z: 530.0, w: 680.0 }
        let bs = bxdf.bsdf_sample_ex(mats, 1, 0, z, x, rec.zero_vec2f(), z, 0.75, rec.zero_vec2f(), wl)
        p6_check(bs.eta == 1.8700215816497803 as f32)
        let light = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let illum = lights.light_eval_illum4(light, rec.zero_vec3f(), rec.F32x4 { x: 360.0, y: 475.0, z: 550.0, w: 782.0 })
        p6_check(illum.w == 0.01971137337386608 as f32)
    }
    scene.scene_free(sc)
    p6_end()
}

// Both endpoints of sigma_a are selected by rounding to the 1 nm grid.
// Check point, shadow, majorant and cached lookups on both sides of baking.
fn p6_check_medium_curve(med: usize) {
    let iter = mem.stack(layout.MAJORANT_ITER_SIZE, 32)
    let cache = mem.stack(layout.MED_RAY_CACHE_SIZE, 32)
    let p = rec.Vec3f { x: 0.5, y: 0.5, z: 0.5 }
    let d = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let wl = rec.F32x4 { x: 449.25, y: 482.125, z: 635.125, w: 651.0 }
    let expected_a = rec.F32x4 { x: 0.0, y: 0.25, z: 0.75, w: 0.0 }
    let expected_s = rec.F32x4 { x: 0.0, y: 1.0, z: 1.25, w: 0.0 }
    var baked = false
    loop {
        let props = media.medium_sample_point(med, p, wl)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(props.sigma_a, expected_a)))
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(props.sigma_s, expected_s)))
        let sum = vec.fadd_f32x4(props.sigma_a, props.sigma_s)
        let shadow = media.medium_sample_sigma_t_ray(med, p, d, 0.0, wl, 0, 0)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(shadow, sum)))
        media.medium_iter_init_cached(med, p, d, 0.25, wl, iter, cache, 0)
        let seg = media.medium_iter_next(iter)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(seg.sigma_maj, sum)))
        let ray = media.medium_sample_point_ray(med, p, d, 0.0, wl, 0, 0, cache)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(ray.sigma_a, props.sigma_a)))
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(ray.sigma_s, props.sigma_s)))

        // At 635 nm, adding the separately scaled 3/8 and 5/8 exceeds
        // the scale by one ULP in both precisions.
        let old_scale = mem.load_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE)
        let scale: f32 = 1.0 as f32 / 517.0 as f32
        mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, scale)
        let scaled = media.medium_sample_point(med, p, wl)
        let scaled_t = vec.fadd_f32x4(scaled.sigma_a, scaled.sigma_s)
        p6_check(scaled_t.z > scale)
        media.medium_iter_init(med, p, d, 0.25, wl, iter)
        let seg2 = media.medium_iter_next(iter)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(seg2.sigma_maj, scaled_t)))
        mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, old_scale)
        if baked {
            break
        }
        media.medium_bake(med)
        baked = true
    }
}

// Check actual prepared samples on both sides of the interval and
// beyond the original six-pair limit. Include and file storage are gone.
fn t_p6_custom_spectra() {
    p6_begin(mem.literal("phase6/custom_spectra"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/spectrum/scene.pbrt"), sc)
    let nm = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let nl = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let parsed = status != 0 && nm == 8 && nl == 1
    p6_check(parsed)
    if parsed {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let texs = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let nt = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
        let z = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let x = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
        let wl = rec.F32x4 { x: 449.5, y: 465.5, z: 635.0, w: 650.5 }
        var i: i32 = 1
        while i < nm {
            let mat = mats + i as usize * layout.PBRT_MATERIAL_SIZE
            bxdf.material_bake(mat, texs, nt)
            if i <= 2 {
                p6_check(bxdf.mat_eval_eta(mat, 449.5) == 1.0)
                p6_check(bxdf.mat_eval_eta(mat, 465.5) == 1.375)
                p6_check(bxdf.mat_eval_eta(mat, 635.0) == 1.625)
                p6_check(bxdf.mat_eval_eta(mat, 650.5) == 1.0)
            } else {
                let ready = bxdf.bsdf_prepare(mats, i, texs, rec.zero_vec3f(), 0, z, x, rec.zero_vec2f(), rec.zero_texture_diffs(), z, wl, 0, prep)
                p6_check(ready != 0)
                if ready != 0 {
                    let slot = if i == 4 { layout.PBRT_PREPARED_BSDF_SPEC1 } else { layout.PBRT_PREPARED_BSDF_SPEC0 }
                    let v = codec.read_f32x4(prep + slot)
                    p6_check(v.x == 0.0 && v.y == 0.375 && v.z == 0.625 && v.w == 0.0)
                    if i == 7 {
                        // The coating and conductor own three independent curves.
                        p6_check(bxdf.mat_eval_eta(mat, 635.0) == 1.625)
                        let k = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                        p6_check(k.x == 2.0 && k.y == 2.0 && k.z == 2.0 && k.w == 2.0)
                    }
                }
            }
            i = i + 1
        }
        let light = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let dense_wl = rec.F32x4 { x: 449.0, y: 482.0, z: 635.0, w: 651.0 }
        let s = lights.light_eval_illum4(light, rec.zero_vec3f(), dense_wl)
        p6_check(s.x == 0.0 && s.y == 0.5 && s.z == 0.625 && s.w == 0.0)
        let nmed = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
        p6_check(nmed == 2)
        if nmed == 2 {
            let mist = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
            p6_check_medium_curve(mist)
            p6_check_medium_curve(mist + layout.PBRT_MEDIUM_SIZE)
        }
    }
    scene.scene_free(sc)
    p6_end()
}

// The transformed point is (.375, .625, .125) in medium space.
// Compare point, shadow and majorant lookups before and after baking.
fn p6_check_cloud(med: usize, expected: f32) {
    let iter = mem.stack(layout.MAJORANT_ITER_SIZE, 32)
    let p = rec.Vec3f { x: -2.25, y: 4.3125, z: 2.5 }
    let d = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let wl = rec.F32x4 { x: 449.25, y: 482.125, z: 635.125, w: 651.0 }
    let density = rec.F32x4 { x: expected, y: expected, z: expected, w: expected }
    let majorant = rec.F32x4 { x: 2.0, y: 2.0, z: 2.0, w: 2.0 }
    var baked = false
    loop {
        let props = media.medium_sample_point(med, p, wl)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(props.sigma_a, density)))
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(props.sigma_s, density)))
        let sum = vec.fadd_f32x4(density, density)
        let shadow = media.medium_sample_sigma_t_ray(med, p, d, 0.0, wl, 0, 0)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(shadow, sum)))
        media.medium_iter_init(med, p, d, 0.25, wl, iter)
        let seg = media.medium_iter_next(iter)
        p6_check(seg.valid == 1)
        p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(seg.sigma_maj, majorant)))
        if baked {
            break
        }
        media.medium_bake(med)
        baked = true
    }
}

fn t_p6_cloud_density() {
    p6_begin(mem.literal("phase6/cloud_density"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/cloud.pbrt"), sc)
    let count = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let parsed = status != 0 && count == 4
    p6_check(parsed)
    if parsed {
        let m = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
        p6_check_cloud(m, mem.f32_from_bits(0x3EC18DB3))
        p6_check_cloud(m + layout.PBRT_MEDIUM_SIZE, mem.f32_from_bits(0x3EB3321D))
        p6_check_cloud(m + 2 * layout.PBRT_MEDIUM_SIZE, mem.f32_from_bits(0x3E9E5928))
        p6_check_cloud(m + 3 * layout.PBRT_MEDIUM_SIZE, 0.0)
    }
    scene.scene_free(sc)
    p6_end()
}

fn t_p6_material_spectra() {
    p6_begin(mem.literal("phase6/material_spectra"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    let sigma = mem.stack(16, 32)
    let rho = mem.stack(16, 32)
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/spectrum/materials.pbrt"), sc)
    let nm = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let parsed = status != 0 && nm == 17
    p6_check(parsed)
    if parsed {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let texs = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let nt = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
        let z = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let x = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
        let uv = rec.Vec2f { x: 0.5, y: 0.5 }
        let wl = rec.F32x4 { x: 449.5, y: 465.5, z: 635.0, w: 650.5 }
        // The second group uses named constant textures. The fifth entry
        // tests a conductor in that group and bilinear interpolation in the first.
        var index: i32 = 1
        while index < nm {
            let i = if index > 8 { index - 8 } else { index }
            let mat = mats + index as usize * layout.PBRT_MATERIAL_SIZE
            bxdf.material_bake(mat, texs, nt)
            if i < 6 || i == 8 {
                let ready = bxdf.bsdf_prepare(mats, index, texs, rec.zero_vec3f(), 0, z, x, uv, rec.zero_texture_diffs(), z, wl, 0, prep)
                p6_check(ready != 0)
                if ready != 0 {
                    var slot = layout.PBRT_PREPARED_BSDF_SPEC0
                    if i == 1 {
                        slot = layout.PBRT_PREPARED_BSDF_SPEC1
                    } else if i == 2 {
                        slot = layout.PBRT_PREPARED_BSDF_SPEC2
                    }
                    let v = codec.read_f32x4(prep + slot)
                    if i == 4 || i == 8 {
                        // Zero reflectance outside the support gives infinite absorption.
                        let inf = mem.f32_from_bits(0x7f800000)
                        let expected_z = if i == 8 { inf } else { 0.006370970513671637 as f32 }
                        p6_check(v.x == inf && v.y == 0.027745340019464493 as f32 && v.z == expected_z && v.w == inf)
                    } else if index == 5 {
                        p6_check(v.x == 0.125 && v.y == 0.3125 && v.z == 0.4375 && v.w == 0.125)
                    } else {
                        p6_check(v.x == 0.0 && v.y == 0.375 && v.z == 0.625 && v.w == 0.0)
                    }
                    if index == 10 || index == 13 {
                        let eta = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
                        let k = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
                        p6_check(eta.x == v.x && eta.y == v.y && eta.z == v.z && eta.w == v.w)
                        p6_check(k.x == v.x && k.y == v.y && k.z == v.z && k.w == v.w)
                    }
                }
            } else {
                let table = bssrdf.bss_eval_tabulated_params(mat, texs, rec.zero_vec3f(), 0, rec.zero_vec2f(), rec.zero_texture_diffs(), z, wl, sigma, rho, 0)
                p6_check(table != 0)
                let st = codec.read_f32x4(sigma)
                let r = codec.read_f32x4(rho)
                if i == 6 {
                    p6_check(st.x == 1.0 && st.y == 1.375 && st.z == 1.625 && st.w == 1.0)
                    p6_check(r.x == 1.0 && r.y == 0.7272727489471436 as f32 && r.z == 0.6153846383094788 as f32 && r.w == 1.0)
                } else {
                    p6_check(st.x == 1.0 && st.y == 1.0 && st.z == 0.5 && st.w == 0.5)
                    p6_check(r.x == 0.0 && r.y == 0.9371296763420105 as f32 && r.z == 0.9860551357269287 as f32 && r.w == 0.0)
                }
            }
            index = index + 1
        }
    }
    scene.scene_free(sc)
    p6_end()
}

fn t_p6_rough_glass() {
    p6_begin(mem.literal("phase6/rough_glass"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    let pdf = mem.stack(4, 4)
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/rough-glass.pbrt"), sc)
    let nm = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let nt = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let parsed = status != 0 && nm == 4 && nt == 1
    p6_check(parsed)
    if parsed {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let texs = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let z = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let x = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
        let p = rec.zero_vec3f()
        let uv = rec.Vec2f { x: 1.0, y: 0.0 }
        let d = rec.zero_texture_diffs()
        let wl = rec.F32x4 { x: 420.0, y: 510.0, z: 610.0, w: 700.0 }
        var i: usize = 1
        while i < 4 {
            bxdf.material_bake(mats + i * layout.PBRT_MATERIAL_SIZE, texs, nt)
            i = i + 1
        }
        p6_check(bxdf.mat_is_pure_delta_at(mats, nm, 1, 0, texs, p, 0, z, rec.zero_vec2f(), d, wl) == 1)
        p6_check(bxdf.mat_is_pure_delta_at(mats, nm, 1, 0, texs, p, 0, z, uv, d, wl) == 0)
        p6_check(bxdf.mat_is_pure_delta_at(mats, nm, 3, 0, texs, p, 0, z, uv, d, wl) == 1)
        let valid = bxdf.bsdf_prepare(mats, 1, texs, p, 0, z, x, uv, d, z, wl, 0, prep)
        p6_check(valid != 0)
        let slopes = prep + layout.PBRT_PREPARED_BSDF_DISTRIBUTION0
        if valid != 0 {
            let tr = codec.read_trowbridge_reitz(slopes)
            p6_check(tr.alpha_x == 0.5 as f32 && tr.alpha_y == 0.5 as f32)
            let f = bxdf.bsdf_f_and_pdf_diff_reg(mats, 1, texs, p, 0, z, x, uv, d, z, z, wl, 0, 0, pdf)
            let direct = mem.load_f32(pdf)
            let pre = bxdf.bsdf_prepared_f_and_pdf(prep, z, z, wl, 0, pdf)
            p6_check(f.x > 0.0 as f32 && f.x == pre.x)
            p6_check(direct > 0.0 as f32 && direct == mem.load_f32(pdf))
            let other = bxdf.bsdf_pdf_diff_reg(mats, 1, texs, p, 0, z, x, uv, d, z, z, wl, 0)
            p6_check(other == direct)
            let sample = rec.Vec2f { x: 0.25, y: 0.5 }
            let a = bxdf.bsdf_sample_diff_reg(mats, 1, texs, p, 0, z, x, uv, d, z, 0.5 as f32, sample, wl, 0, 0)
            let b = bxdf.bsdf_prepared_sample(prep, z, x, 0.5 as f32, sample, wl, 0)
            p6_check(a.pdf > 0.0 as f32 && a.pdf == b.pdf && a.flags == b.flags)
        }
        let anisotropic = bxdf.bsdf_prepare(mats, 2, texs, p, 0, z, x, uv, d, z, wl, 0, prep)
        p6_check(anisotropic != 0)
        if anisotropic != 0 {
            let tr = codec.read_trowbridge_reitz(slopes)
            p6_check(tr.alpha_x == 0.25 as f32 && tr.alpha_y == 0.375 as f32)
            p6_check(mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_F0) > 1.5 as f32)
        }
    }
    scene.scene_free(sc)
    p6_end()
}

// Raw bilerp values may extrapolate. Only the resulting diffuse reflectance is bounded.
fn check_bilerp_reflectance(texs: usize, u: f32, expected: f32) {
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 16)
    let prep = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 32)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let x = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let uv = rec.Vec2f { x: u, y: 0.0 }
    let wl = rec.F32x4 { x: 420.0, y: 510.0, z: 610.0, w: 700.0 }
    let p = rec.zero_vec3f()
    let d = rec.zero_texture_diffs()
    let raw = texture_albedo.texture_albedo(texs, 0, spectrum.colorspace_for_image(1), p, p, n, uv, d, 0, wl)
    p6_check(raw.x == u)
    let status = bxdf.bsdf_prepare(mat, 0, texs, p, 0, n, x, uv, d, n, wl, 0, prep)
    p6_check(status != 0)
    if status != 0 {
        p6_check(mem.load_f32(prep + layout.PBRT_PREPARED_BSDF_SPEC0) == expected)
    }
}

fn t_p6_tex() {
    let texs: usize = mem.stack(768, 8)
    let pdata: usize = mem.stack(1760, 16)
    let ptex_2: usize = mem.stack(layout.PBRT_PTEX_SIZE, 8)
    let dm_mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 8)
    p6_begin(mem.literal("phase6/textures_proc_and_ptex"))
    mem.fill(texs, 0, 768 as i64 as usize)
    mem.fill(pdata, 0, 10 as usize * layout.PBRT_PROC_TEX_DATA_SIZE)
    let c00: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let c11: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let cred: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let cblu: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let up: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    var ti: i32 = 0
    loop {
        let ti64: i64 = ti as i64
        let tp: usize = texs + ti64 as usize * layout.PBRT_TEXTURE_SIZE
        let dp: usize = pdata + ti64 as usize * layout.PBRT_PROC_TEX_DATA_SIZE
        let tk: i32 = ti + 2
        mem.store_i32(tp + layout.PBRT_TEXTURE_KIND, tk)
        mem.store_f32(tp + layout.PBRT_TEXTURE_U_SCALE, 1.0 as f32)
        mem.store_f32(tp + layout.PBRT_TEXTURE_V_SCALE, 1.0 as f32)
        mem.store_usize(tp + layout.PBRT_TEXTURE_EXTRA, dp)
        linalg_shims.mat4_identity(dp + layout.PBRT_PROC_TEX_DATA_TEXTURE_FROM_RENDER)
        mem.store_i32(dp + layout.PBRT_PROC_TEX_DATA_TEX_A, -1)
        mem.store_i32(dp + layout.PBRT_PROC_TEX_DATA_TEX_B, -1)
        mem.store_i32(dp + layout.PBRT_PROC_TEX_DATA_TEX_C, -1)
        mem.store_i32(dp + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM, 4)
        codec.write_vec3f(dp + layout.PBRT_PROC_TEX_DATA_C0, cred)
        codec.write_vec3f(dp + layout.PBRT_PROC_TEX_DATA_C1, cblu)
        codec.write_vec3f(dp + layout.PBRT_PROC_TEX_DATA_V10, up)
        codec.write_vec3f(dp + layout.PBRT_PROC_TEX_DATA_V11, c11)
        mem.store_f32(dp + layout.PBRT_PROC_TEX_DATA_P0, 0.5 as f32)
        mem.store_f32(dp + layout.PBRT_PROC_TEX_DATA_P1, 1.0 as f32)
        mem.store_f32(dp + layout.PBRT_PROC_TEX_DATA_P2, 0.2 as f32)
        let ti1: i32 = ti + 1
        if !(ti1 < 10) {
            break
        }
        ti = ti1
    }
    codec.write_vec3f(pdata + layout.PBRT_PROC_TEX_DATA_C0, c00)
    codec.write_vec3f(pdata + layout.PBRT_PROC_TEX_DATA_C1, c00)
    codec.write_vec3f(pdata + layout.PBRT_PROC_TEX_DATA_V10, c11)
    codec.write_vec3f(pdata + layout.PBRT_PROC_TEX_DATA_V11, c11)
    let c_d3: usize = pdata + layout.PBRT_PROC_TEX_DATA_SIZE + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM
    mem.store_i32(c_d3, 2)
    let s_c0: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let s_c1: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 1.0 as f32, 0.5 as f32)
    let s_4: usize = pdata + 2 as usize * layout.PBRT_PROC_TEX_DATA_SIZE + layout.PBRT_PROC_TEX_DATA_C0
    let s_5: usize = pdata + 2 as usize * layout.PBRT_PROC_TEX_DATA_SIZE + layout.PBRT_PROC_TEX_DATA_C1
    codec.write_vec3f(s_4, s_c0)
    codec.write_vec3f(s_5, s_c1)
    let p3: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.5 as f32, 0.75 as f32)
    let uv_a0: rec.Vec2f = rec.Vec2f { x: 0.5 as f32, y: 0.0 }
    let uv_a: rec.Vec2f = vec.with_vec2f_1(uv_a0, 0.5 as f32)
    let uv_b0: rec.Vec2f = rec.Vec2f { x: 1.25 as f32, y: 0.0 }
    let uv_b: rec.Vec2f = vec.with_vec2f_1(uv_b0, 0.25 as f32)
    check_bilerp_reflectance(texs, -1.0 as f32, 0.0 as f32)
    check_bilerp_reflectance(texs, 0.25 as f32, 0.25 as f32)
    check_bilerp_reflectance(texs, 2.0 as f32, 1.0 as f32)
    let rbil: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 0, p3, up, uv_a)
    let kt0: bool = p6_near(rbil.x, 0.5 as f32, 0.001 as f32)
    p6_check(kt0)
    let rck0: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 1, p3, up, uv_a)
    let rck1: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 1, p3, up, uv_b)
    let kt1: bool = p6_near(rck0.x, 1.0 as f32, 0.001 as f32)
    let kt2: bool = p6_near(rck1.z, 1.0 as f32, 0.001 as f32)
    p6_check(kt1)
    p6_check(kt2)
    let edge2: rec.Vec3f = procedural.proc_tex_eval_rgb_diff(texs, 1, p3, up, rec.Vec2f { x: 1.0 as f32, y: 0.25 as f32 }, rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: rec.F32x4 { x: 0.25 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, dpdx: rec.zero_vec3f(), dpdy: rec.zero_vec3f() }, -1)
    p6_check(edge2.x == 0.5 as f32)
    mem.store_i32(c_d3, 3)
    let edge3: rec.Vec3f = procedural.proc_tex_eval_rgb_diff(texs, 1, rec.Vec3f { x: 0.25 as f32, y: 0.25 as f32, z: -1.0 as f32 }, up, uv_b, rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, dpdx: rec.zero_vec3f(), dpdy: rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: -0.25 as f32 } }, -1)
    p6_check(edge3.z == 0.5 as f32)
    mem.store_i32(c_d3, 2)
    let rscl: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 2, p3, up, uv_a)
    let kt3a: bool = p6_near(rscl.x, 0.25 as f32, 0.001 as f32)
    let kt3b: bool = p6_near(rscl.y, 0.5 as f32, 0.001 as f32)
    p6_check(kt3a)
    p6_check(kt3b)
    let rmix: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 3, p3, up, uv_a)
    let kt4a: bool = p6_near(rmix.x, 0.5 as f32, 0.001 as f32)
    let kt4b: bool = p6_near(rmix.z, 0.5 as f32, 0.001 as f32)
    p6_check(kt4a)
    p6_check(kt4b)
    let wide: rec.TextureDiffs = rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: rec.zero_f32x4(), dpdx: rec.Vec3f { x: 16.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, dpdy: rec.zero_vec3f() }
    let filtered4: rec.Vec3f = procedural.proc_tex_eval_rgb_diff(texs, 4, p3, up, rec.zero_vec2f(), wide, -1)
    let filtered_ok4: bool = p6_near(filtered4.x, 0.0 as f32, 1e-6 as f32)
    p6_check(filtered_ok4)
    let filtered5: rec.Vec3f = procedural.proc_tex_eval_rgb_diff(texs, 5, p3, up, rec.zero_vec2f(), wide, -1)
    let filtered_ok5: bool = p6_near(filtered5.x, 0.575 as f32, 1e-6 as f32)
    p6_check(filtered_ok5)
    let filtered6: rec.Vec3f = procedural.proc_tex_eval_rgb_diff(texs, 6, p3, up, rec.zero_vec2f(), wide, -1)
    let filtered_ok6: bool = p6_near(filtered6.x, 0.0 as f32, 1e-6 as f32)
    p6_check(filtered_ok6)
    var ri: i32 = 4
    loop {
        let rv: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, ri, p3, up, uv_a)
        let kf0: bool = p6_is_finite(rv.x)
        let kf1: bool = p6_is_finite(rv.y)
        let kf2: bool = p6_is_finite(rv.z)
        p6_check(kf0)
        p6_check(kf1)
        p6_check(kf2)
        let ri1: i32 = ri + 1
        if !(ri1 < 10) {
            break
        }
        ri = ri1
    }
    let side: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let rdm0: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 9, p3, up, uv_a)
    let rdm1: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 9, p3, side, uv_a)
    let kdm0: bool = p6_near(rdm0.x, 1.0 as f32, 0.001 as f32)
    let kdm1: bool = p6_near(rdm1.z, 1.0 as f32, 0.001 as f32)
    p6_check(kdm0)
    p6_check(kdm1)
    mem.fill(dm_mat, 0, layout.PBRT_MATERIAL_SIZE as i64 as usize)
    mem.store_i32(dm_mat + layout.PBRT_MATERIAL_TEXTURE0, 9)
    let dp_z: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let lams_r: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 650.0 as f32, y: 650.0 as f32, z: 650.0 as f32, w: 650.0 as f32 }, 650.0 as f32)
    let f_dm_up: rec.F32x4 = bxdf.bsdf_f_ex(dm_mat, 0, texs, up, dp_z, uv_a, up, up, lams_r)
    let f_dm_sd: rec.F32x4 = bxdf.bsdf_f_ex(dm_mat, 0, texs, side, dp_z, uv_a, side, side, lams_r)
    let a_dm_up: f32 = spectrum.spec_avg(f_dm_up)
    let a_dm_sd: f32 = spectrum.spec_avg(f_dm_sd)
    p6_check(a_dm_up > a_dm_sd)
    // Project two parallel rays onto the same facet. Even at zero width
    // the facet selects blue, while the BSDF frame still faces up.
    let dm_si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let dm_ray = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
    mem.fill(dm_si, 0, layout.SURFACE_INTERACTION_SIZE)
    mem.fill(dm_ray, 0, layout.PBRT_RAY_DIFF_SIZE)
    codec.write_vec3f(dm_si + layout.SURFACE_INTERACTION_NORMAL, side)
    codec.write_vec3f(dm_si + layout.SURFACE_INTERACTION_SHADING_NORMAL, up)
    codec.write_vec3f(dm_si + layout.SURFACE_INTERACTION_DPDU, up)
    codec.write_vec3f(dm_si + layout.SURFACE_INTERACTION_DPDV, dp_z)
    codec.write_vec3f(dm_ray + layout.PBRT_RAY_DIFF_RX_DIRECTION, side)
    codec.write_vec3f(dm_ray + layout.PBRT_RAY_DIFF_RY_DIRECTION, side)
    let pair_dm = film_camera.project_ray_diffs(dm_si, dm_ray)
    p6_check(pair_dm.flag)
    let facet = pair_dm.value
    let f_smooth = bxdf.bsdf_f_diff(dm_mat, 0, texs, p3, -1, up, dp_z, uv_a, facet, up, up, lams_r, 0)
    p6_check(spectrum.spec_avg(f_smooth) == a_dm_sd)
    let r_smooth = procedural.proc_tex_eval_rgb_diff(texs, 9, p3, up, uv_a, facet, -1)
    p6_check(r_smooth.z == rdm1.z && r_smooth.x == rdm1.x)
    let pt_ok: i32 = ptex.ptex_open(mem.literal("tests/data/test.ptx"), ptex_2)
    p6_check(pt_ok != 0)
    let t10: usize = texs + 10 as usize * layout.PBRT_TEXTURE_SIZE
    mem.store_i32(t10 + layout.PBRT_TEXTURE_KIND, 12)
    mem.store_f32(t10 + layout.PBRT_TEXTURE_U_SCALE, 1.0 as f32)
    mem.store_f32(t10 + layout.PBRT_TEXTURE_V_SCALE, 1.0 as f32)
    mem.store_usize(t10 + layout.PBRT_TEXTURE_EXTRA, ptex_2)
    let p_f0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let rpt: rec.Vec3f = procedural.proc_tex_eval_rgb(texs, 10, p_f0, up, uv_a)
    p6_check(((rpt.x + rpt.y) + rpt.z) > 0.0 as f32)
    ptex.ptex_free(ptex_2)
    p6_end()
}

fn t_p6_cam_lights() {
    let cam: usize = mem.stack(layout.PBRT_CAMERA_SIZE, 16)
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let pdf_p: usize = mem.stack(4, 4)
    let pdf_d: usize = mem.stack(4, 4)
    let w_a: usize = mem.stack(4, 4)
    let sc_p: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let sc_w: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let lt: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    p6_begin(mem.literal("phase6/realistic_cam_and_lights"))
    let wl_ok: i32 = image_io.write_entire_file(mem.literal("build/test_p6_lens.dat"), mem.literal("# test doublet with stop\n50 5 1.5 30\n0 2 1.0 20\n-50 50 1.0 30\n"), 62)
    p6_check(wl_ok != 0)
    let lid: i32 = realistic_cam.realistic_lens_load(mem.literal("build/test_p6_lens.dat"), 10.0 as f32, 10.0 as f32)
    p6_check(lid >= 0)
    let lid_near: i32 = realistic_cam.realistic_lens_load(mem.literal("build/test_p6_lens.dat"), 10.0 as f32, 1.0 as f32)
    let rz_far: f32 = realistic_cam.realistic_lens_rear_z(lid)
    let rz_near: f32 = realistic_cam.realistic_lens_rear_z(lid_near)
    p6_check(rz_near > rz_far)
    linalg_shims.xform_identity(xf)
    film_camera.camera_init(cam, lid + 3, xf, 45.0 as f32, 64, 64, 0.0 as f32, 10.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    let pf0: rec.Vec2f = rec.Vec2f { x: 32.0 as f32, y: 0.0 }
    let pf: rec.Vec2f = vec.with_vec2f_1(pf0, 32.0 as f32)
    let ul0: rec.Vec2f = rec.Vec2f { x: 0.5 as f32, y: 0.0 }
    let ul: rec.Vec2f = vec.with_vec2f_1(ul0, 0.5 as f32)
    let ray: rec.Ray = film_camera.camera_generate_ray(cam, pf, ul, 0.0 as f32)
    p6_check(ray.direction.z > 0.5 as f32)
    // The y offset at this off-axis point exposes reciprocal rounding
    // in both the lens exit position and the outgoing direction.
    let diff = mem.stack(layout.PBRT_RAY_DIFF_SIZE, 16)
    let eps = 0.05 as f32
    let off_axis = rec.Vec2f { x: 34.5, y: 32.0 }
    let base = film_camera.camera_generate_ray(cam, off_axis, ul, 0.0)
    let shifted = film_camera.camera_generate_ray(cam, rec.Vec2f { x: off_axis.x, y: off_axis.y + eps }, ul, 0.0)
    let oy = base.origin.y
    let dy = base.direction.y
    let ry = oy + (shifted.origin.y - oy) / eps
    let rd = dy + (shifted.direction.y - dy) / eps
    film_camera.camera_ray_diffs(cam, off_axis, ul, 0.0, 1.0, base.origin, base.direction, diff)
    let aux = codec.read_pbrt_ray_diff(diff)
    p6_check(base.direction.z > 0.5 && shifted.direction.z > 0.5)
    p6_check(aux.ry_origin.y == oy + (ry - oy))
    p6_check(aux.ry_direction.y == dy + (rd - dy))
    film_camera.camera_generate_ray_weighted(cam, pf, ul, 0.0 as f32, w_a)
    let w_ctr: f32 = mem.load_f32(w_a)
    let pf_cor0: rec.Vec2f = rec.Vec2f { x: 4.0 as f32, y: 0.0 }
    let pf_cor: rec.Vec2f = vec.with_vec2f_1(pf_cor0, 4.0 as f32)
    film_camera.camera_generate_ray_weighted(cam, pf_cor, ul, 0.0 as f32, w_a)
    let w_cor: f32 = mem.load_f32(w_a)
    let kw0: bool = w_ctr > 0.0 as f32
    let kw1: bool = w_cor > 0.0 as f32
    let kw2: bool = w_cor < w_ctr
    p6_check(kw0)
    p6_check(kw1)
    p6_check(kw2)
    let pf_off0: rec.Vec2f = rec.Vec2f { x: 24.0 as f32, y: 0.0 }
    let pf_off: rec.Vec2f = vec.with_vec2f_1(pf_off0, 32.0 as f32)
    let ray_off35: rec.Ray = film_camera.camera_generate_ray_weighted(cam, pf_off, ul, 0.0 as f32, w_a)
    let w_off35: f32 = mem.load_f32(w_a)
    p6_check(w_off35 > 0.0 as f32)
    let rdx_35: f32 = ffi.fabs_f32(ray_off35.direction.x)
    realistic_cam.realistic_lens_set_diagonal(lid, 70.0 as f32)
    let ray_off70: rec.Ray = film_camera.camera_generate_ray_weighted(cam, pf_off, ul, 0.0 as f32, w_a)
    let w_off70: f32 = mem.load_f32(w_a)
    p6_check(w_off70 > 0.0 as f32)
    let rdx_70: f32 = ffi.fabs_f32(ray_off70.direction.x)
    p6_check(rdx_70 > rdx_35)
    realistic_cam.realistic_lens_set_diagonal(lid, 35.0 as f32)
    let rz_rest: f32 = realistic_cam.realistic_lens_rear_z(lid)
    let kd_rest: bool = p6_near(rz_rest, rz_far, 0.0001 as f32)
    p6_check(kd_rest)
    rgb2spec_init.colorspace_init_builtins()
    let rwf_ok: i32 = scene_files.write_text(mem.literal("build/test_p6_rc_wf.pbrt"), mem.literal("Camera \"realistic\" \"string lensfile\" \"test_p6_lens.dat\" \"float aperturediameter\" 10 \"float focusdistance\" 10\nSampler \"independent\" \"integer pixelsamples\" 16\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [ 1.0 1.0 1.0 ]\nMaterial \"diffuse\" \"rgb reflectance\" [ 0.7 0.5 0.3 ]\nTranslate 0 0 4\nShape \"sphere\" \"float radius\" 1.0\n"))
    p6_check(rwf_ok != 0)
    scene.scene_init(sc_p)
    let pp_ok: i32 = parser.parse_scene_file(mem.literal("build/test_p6_rc_wf.pbrt"), sc_p)
    let pf_ok: i32 = scene.scene_finalize(sc_p)
    scene.scene_init(sc_w)
    let pw_ok: i32 = parser.parse_scene_file(mem.literal("build/test_p6_rc_wf.pbrt"), sc_w)
    let wf_ok: i32 = scene.scene_finalize(sc_w)
    let kpwf0: bool = pp_ok != 0
    let kpwf1: bool = pf_ok != 0
    let kpwf2: bool = pw_ok != 0
    let kpwf3: bool = wf_ok != 0
    p6_check(kpwf0)
    p6_check(kpwf1)
    p6_check(kpwf2)
    p6_check(kpwf3)
    path.render_path_film(sc_p)
    wavefront.render_wavefront_film(sc_w)
    let pix_p: usize = mem.load_usize(sc_p + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_PIXELS)
    let pix_w: usize = mem.load_usize(sc_w + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_PIXELS)
    var rc_i: i64 = 0
    var rc_sp: f64 = 0.0
    var rc_sw: f64 = 0.0
    var rc_wp_acc: f64 = 0.0
    while !(rc_i >= 256) {
        let vp_i: rec.F64x4 = codec.read_f64x4(pix_p + rc_i as usize * 32)
        let vw_i: rec.F64x4 = codec.read_f64x4(pix_w + rc_i as usize * 32)
        let pw_i: f64 = vp_i.w
        let ww_i: f64 = vw_i.w
        let pw_pos: bool = pw_i > 0.0
        let ww_pos: bool = ww_i > 0.0
        let p_add: f64 = if pw_pos { ((vp_i.x + vp_i.y) + vp_i.z) / pw_i } else { 0.0 }
        let w_add: f64 = if ww_pos { ((vw_i.x + vw_i.y) + vw_i.z) / ww_i } else { 0.0 }
        let rc_sp1: f64 = rc_sp + p_add
        let rc_sw1: f64 = rc_sw + w_add
        let rc_wp_acc1: f64 = rc_wp_acc + pw_i
        let rc_i1: i64 = rc_i + 1
        rc_i = rc_i1
        rc_sp = rc_sp1
        rc_sw = rc_sw1
        rc_wp_acc = rc_wp_acc1
    }
    let rc_mp: f64 = rc_sp / 256.0
    let rc_mw: f64 = rc_sw / 256.0
    let rc_mp_ok: bool = rc_mp > 0.0
    let rc_mw_ok: bool = rc_mw > 0.0
    let rc_diff: f64 = rc_mw - rc_mp
    let rc_neg: bool = rc_diff < 0.0
    let rc_adiff: f64 = if rc_neg { -rc_diff } else { rc_diff }
    let rc_rel_ok: bool = rc_adiff < (rc_mp * 0.05)
    let rc_wsum_ok: bool = rc_wp_acc > 0.0
    p6_check(rc_mp_ok)
    p6_check(rc_mw_ok)
    p6_check(rc_rel_ok)
    p6_check(rc_wsum_ok)
    scene.scene_free(sc_p)
    scene.scene_free(sc_w)
    film_camera.camera_init(cam, 2, xf, 0.0 as f32, 64, 64, 0.0 as f32, 10.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    let ray_eqa: rec.Ray = film_camera.camera_generate_ray(cam, pf, ul, 0.0 as f32)
    let eqa_l: f32 = linalg_shims.vec3_len(ray_eqa.direction)
    let ksph0: bool = p6_near(eqa_l, 1.0 as f32, 0.001 as f32)
    p6_check(ksph0)
    film_camera.camera_init(cam, 2, xf, -1.0 as f32, 64, 64, 0.0 as f32, 10.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    let pf_top0: rec.Vec2f = rec.Vec2f { x: 16.0 as f32, y: 0.0 }
    let pf_top: rec.Vec2f = vec.with_vec2f_1(pf_top0, 0.0 as f32)
    let ray_eqr: rec.Ray = film_camera.camera_generate_ray(cam, pf_top, ul, 0.0 as f32)
    let ksph1: bool = p6_near(ray_eqr.direction.y, 1.0 as f32, 0.001 as f32)
    p6_check(ksph1)
    film_camera.camera_init(cam, 0, xf, 45.0 as f32, 64, 64, 0.0 as f32, 10.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    film_camera.camera_generate_ray_weighted(cam, pf, ul, 0.0 as f32, w_a)
    let w_persp: f32 = mem.load_f32(w_a)
    p6_check(w_persp == 1.0 as f32)
    let pt_in: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 3.0 as f32)
    let fwd = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    // Check the actual front surface and its PDF, distinct from the pinhole above.
    let lens_film = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let sample = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    p6_check(film_camera.film_init(lens_film, 64, 64, 0, 0, 64, 64, mem.f32_from_bits(0x7f800000), 0) != 0)
    film_camera.camera_init(cam, lid + 3, xf, 45.0, 64, 64, 0.0, 10.0, 0.0, 1.0, -1, 0, -1.0, 1.0, -1.0, 1.0)
    let valid = bdpt.bdpt_camera_sample_wi(cam, lens_film, 0.0, pt_in, ul, sample)
    p6_check(valid == 1)
    if valid == 1 {
        p6_check(mem.load_f32(sample + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT) > 0.0)
        p6_check(mem.load_f32(sample + layout.BDPT_CAMERA_WI_SAMPLE_PDF) > 0.0)
        let lens = codec.read_vec3f(sample + layout.BDPT_CAMERA_WI_SAMPLE_LENS)
        let d = linalg_shims.vec3_neg(codec.read_vec3f(sample + layout.BDPT_CAMERA_WI_SAMPLE_WI))
        bdpt.bdpt_camera_pdf_we(cam, lens_film, 0.0, lens, d, pdf_p, pdf_d)
        p6_check(mem.load_f32(pdf_d) > 0.0 && mem.load_f32(pdf_p) > 0.0)
    }
    film_camera.film_free(lens_film)
    realistic_cam.realistic_lens_release(lid)
    realistic_cam.realistic_lens_release(lid_near)
    ffi.lml_img_init(img, 4, 4, 3, 2, 0)
    var iy: i32 = 0
    while !(iy >= 4) {
        var ix: i32 = 0
        loop {
            ffi.lml_img_set_channel(img, ix, iy, 0, 2.0 as f32)
            ffi.lml_img_set_channel(img, ix, iy, 1, 1.5 as f32)
            ffi.lml_img_set_channel(img, ix, iy, 2, 1.0 as f32)
            let ix1: i32 = ix + 1
            if !(ix1 < 4) {
                break
            }
            ix = ix1
        }
        let iy1: i32 = iy + 1
        iy = iy1
    }
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let bmin: rec.Vec3f = linalg_shims.vec3_make(-10.0 as f32, -10.0 as f32, -10.0 as f32)
    let bmax: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, 10.0 as f32, 10.0 as f32)
    let wb0: rec.Bounds3f = rec.Bounds3f { lo: bmin, hi: rec.zero_vec3f() }
    let wb: rec.Bounds3f = vec.with_bounds3f_1(wb0, bmax)
    let zero: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let one: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let n_z: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    mem.fill(lt, 0, layout.PBRT_LIGHT_SIZE as i64 as usize)
    let lf0: usize = lt + layout.PBRT_LIGHT_KIND
    let lf11: usize = lt + layout.PBRT_LIGHT_AUX
    mem.store_i32(lf0, 6)
    linalg_shims.xform_identity(lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    codec.write_vec3f(lt + layout.PBRT_LIGHT_RGB, one)
    mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    codec.write_vec3f(lt + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, zero)
    mem.store_f32(lt + layout.PBRT_LIGHT_P0, 1.0 as f32)
    mem.store_f32(lt + layout.PBRT_LIGHT_P1, 1.0 as f32)
    mem.store_usize(lf11, img)
    light_setup.light_preprocess(lt, 0, wb)
    let ref_in: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.25 as f32, 2.0 as f32)
    let sp_in: rec.LightLiSample = lights.light_sample_li(lt, 0, ref_in, n_z, ul, 0.5 as f32, lams, 0)
    let avg_pin: f32 = spectrum.spec_avg(sp_in.radiance)
    let kpr0: bool = sp_in.valid == 1
    let kpr1: bool = avg_pin > 0.0 as f32
    p6_check(kpr0)
    p6_check(kpr1)
    let ref_bk: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -2.0 as f32)
    let sp_bk: rec.LightLiSample = lights.light_sample_li(lt, 0, ref_bk, fwd, ul, 0.5 as f32, lams, 0)
    p6_check(sp_bk.valid == 0)
    // Apply the scene loader's RGB-to-scalar conversion before sampling.
    let gonio_img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    mem.fill(gonio_img, 0, layout.PBRT_IMAGE_SIZE)
    p6_check(ffi.lml_img_clone(img, gonio_img) != 0)
    pyramid.goniometric_map(gonio_img)
    mem.store_usize(lf11, gonio_img)
    mem.store_i32(lf0, 7)
    light_setup.light_preprocess(lt, 0, wb)
    let ref_g: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 2.0 as f32)
    let sg: rec.LightLiSample = lights.light_sample_li(lt, 0, ref_g, n_z, ul, 0.5 as f32, lams, 0)
    let avg_gn: f32 = spectrum.spec_avg(sg.radiance)
    mem.store_usize(lf11, 0)
    let sg0: rec.LightLiSample = lights.light_sample_li(lt, 0, ref_g, n_z, ul, 0.5 as f32, lams, 0)
    mem.store_usize(lf11, img)
    let avg_gn0: f32 = spectrum.spec_avg(sg0.radiance)
    let gn_rat: f32 = avg_gn / avg_gn0
    let kgn0: bool = sg.valid == 1
    let kgn1: bool = p6_near(gn_rat, 1.5 as f32, 0.001 as f32)
    p6_check(kgn0)
    p6_check(kgn1)
    lights.light_free(lt)
    ffi.lml_img_free(gonio_img)
    let ptl: usize = ffi.lml_alloc_zero(48 as i64)
    let pq0: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, 4.0 as f32)
    let pq1: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 1.0 as f32, 4.0 as f32)
    let pq2: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 4.0 as f32)
    let pq3: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, 4.0 as f32)
    codec.write_vec3f(ptl, pq0)
    codec.write_vec3f(ptl + layout.VEC3F_SIZE, pq1)
    codec.write_vec3f(ptl + 2 as usize * layout.VEC3F_SIZE, pq2)
    codec.write_vec3f(ptl + 3 as usize * layout.VEC3F_SIZE, pq3)
    mem.store_i32(lf0, 8)
    mem.store_usize(lt + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, ptl)
    light_setup.light_preprocess(lt, 0, wb)
    let spt: rec.LightLiSample = lights.light_sample_li(lt, 0, zero, fwd, ul, 0.5 as f32, lams, 0)
    let wi_pt: rec.Vec3f = spt.wi
    let pdf_pt: f32 = spt.pdf
    let pdf_chk: f32 = lights.light_pdf_li(lt, zero, zero, fwd, wi_pt, 0, rec.zero_vec2f())
    let le_pt: rec.F32x4 = lights.light_le_ray(lt, zero, wi_pt, lams)
    let avg_le: f32 = spectrum.spec_avg(le_pt)
    // PDF_Li uses the supplied unit direction without renormalizing.
    let miss_ray = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.125 as f32)
    let miss_d = linalg_shims.vec3_normalize(miss_ray)
    let le_miss: rec.F32x4 = lights.light_le_ray(lt, zero, miss_d, lams)
    let avg_lem: f32 = spectrum.spec_avg(le_miss)
    let bk_o: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 8.0 as f32)
    let bk_d: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let le_bk: rec.F32x4 = lights.light_le_ray(lt, bk_o, bk_d, lams)
    let avg_lebk: f32 = spectrum.spec_avg(le_bk)
    let le_z: rec.F32x4 = lights.light_le(lt, zero, lams)
    let avg_lez: f32 = spectrum.spec_avg(le_z)
    let kpt0: bool = spt.valid == 1
    let kpt1: bool = pdf_pt > 0.0 as f32
    let kpt2: bool = p6_near(pdf_chk, pdf_pt, 0.001 as f32)
    let kpt3: bool = avg_le > 0.0 as f32
    let kpt4: bool = avg_lez == 0.0 as f32
    let kpt5: bool = avg_lem == 0.0 as f32
    let kpt6: bool = avg_lebk == 0.0 as f32
    p6_check(kpt0)
    p6_check(kpt1)
    p6_check(kpt2)
    p6_check(kpt3)
    p6_check(kpt4)
    p6_check(kpt5)
    p6_check(kpt6)
    check_grazing_portal()
    check_portal_edges()
    check_portal_neighbors()
    check_portal_grid_edges()
    check_portal_cell_support()
    check_portal_strips()
    check_dim_portal()
    check_clipped_portal()
    check_portal_emission()
    let outpdf: f32 = lights.light_pdf_li(lt, zero, zero, fwd, miss_d, 0, rec.zero_vec2f())
    p6_check(outpdf == 0.0 as f32)
    let origin_in: f32 = lights.light_infinite_origin_pdf(lt, zero, wi_pt)
    let origin_out: f32 = lights.light_infinite_origin_pdf(lt, zero, miss_d)
    let origin_back: f32 = lights.light_infinite_origin_pdf(lt, zero, n_z)
    let full_in: f32 = lights.portal_emission_pdf(lt, wi_pt)
    let full_out: f32 = lights.portal_emission_pdf(lt, miss_d)
    p6_check(origin_in == full_in)
    p6_check(origin_out == full_out)
    p6_check(origin_back == 0.0)
    p6_check(full_out > 0.0)
    let backpdf: f32 = lights.light_pdf_li(lt, bk_o, zero, fwd, fwd, 0, rec.zero_vec2f())
    p6_check(backpdf == 0.0 as f32)
    var pt_i: i32 = 0
    loop {
        let pt_x: i32 = pt_i & 7
        let pt_y: i32 = (pt_i as u32 >> 3 as u32) as i32
        let pt_f: f32 = pt_x as u32 as f32
        let pt_g: f32 = pt_y as u32 as f32
        let pt_u0: f32 = pt_f * 0.125 as f32
        let pt_v0: f32 = pt_g * 0.125 as f32
        let pt_u: f32 = pt_u0 + 0.0625 as f32
        let pt_v: f32 = pt_v0 + 0.0625 as f32
        let pt_uv0: rec.Vec2f = rec.Vec2f { x: pt_u, y: 0.0 }
        let pt_uv: rec.Vec2f = vec.with_vec2f_1(pt_uv0, pt_v)
        let pt_li: rec.LightLiSample = lights.light_sample_li(lt, 0, zero, fwd, pt_uv, 0.5 as f32, lams, 1)
        let pt_sampled: f32 = pt_li.pdf
        let pt_pdf: f32 = lights.light_pdf_li(lt, zero, zero, fwd, pt_li.wi, 1, rec.zero_vec2f())
        let pt_nonzero: bool = pt_sampled > 0.0 as f32
        let pt_match: bool = p6_near(pt_pdf, pt_sampled, 6.1035156e-5 as f32)
        p6_check(pt_nonzero && pt_match)
        let pt_next: i32 = pt_i + 1
        if !(pt_next as u32 < 64 as u32) {
            break
        }
        pt_i = pt_next
    }
    lights.light_free(lt)
    ffi.lml_img_free(img)
    p6_end()
}

fn p6_write_test_nvdb(path_2: usize) {
    let fbuf: usize = ffi.lml_alloc_zero(307496)
    mem.store_i64(fbuf, 3477417000310825294)
    mem.store_i32(fbuf + 8, 67111939)
    mem.store_i16(fbuf + 12, 1)
    mem.store_i16(fbuf + 14, 0)
    let kh: i64 = nanovdb.nanovdb_string_hash(mem.literal("density"))
    mem.store_i64(fbuf + 16, 307296)
    mem.store_i64(fbuf + 24, 307296)
    mem.store_i64(fbuf + 32, kh)
    mem.store_i32(fbuf + 152, 8)
    mem.copy(fbuf + 192, mem.literal("density"), 8 as usize)
    let b: usize = fbuf + 200
    mem.store_i64(b, 3477417000310825294)
    mem.store_i32(b + 28, 1)
    mem.store_i64(b + 32, 307296)
    mem.store_f32(b + 332, 8.0 as f32)
    mem.store_f32(b + 348, 8.0 as f32)
    mem.store_f32(b + 364, 8.0 as f32)
    mem.store_f64(b + 584, 1.0)
    mem.store_f64(b + 592, 1.0)
    mem.store_f64(b + 600, 1.0)
    mem.store_i32(b + 632, 2)
    mem.store_i32(b + 636, 1)
    mem.store_i64(b + 696, 64)
    mem.store_i64(b + 728, 512)
    mem.store_i32(b + 748, 7)
    mem.store_i32(b + 752, 7)
    mem.store_i32(b + 756, 7)
    mem.store_i32(b + 760, 1)
    mem.store_f32(b + 772, 2.0 as f32)
    mem.store_i64(b + 808, 160)
    mem.store_i64(b + 5024, 1)
    mem.store_i64(b + 9152, 270400)
    mem.store_i64(b + 271840, 1)
    mem.store_i64(b + 272384, 33856)
    var vi: i64 = 0
    loop {
        mem.store_f32(b + (305248 + (vi << 2)) as usize, 2.0 as f32)
        let vi1: i64 = vi + 1
        if !(vi1 < 512) {
            break
        }
        vi = vi1
    }
    image_io.write_entire_file(path_2, fbuf, 307496)
    ffi.lml_free(fbuf)
}

fn t_p6_nvdb_med() {
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    p6_begin(mem.literal("phase6/nanovdb_medium_dda"))
    p6_write_test_nvdb(mem.literal("build/test_p6.nvdb"))
    let dg: usize = ffi.lml_alloc_zero(112)
    let rok: i32 = nanovdb.nanovdb_read_file(mem.literal("build/test_p6.nvdb"), mem.literal("density"), dg)
    p6_check(rok != 0)
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 4)
    linalg_shims.xform_identity(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    let wb: rec.Bounds3f = nanovdb.nanovdb_world_bounds_f32(dg)
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, wb)
    let sa: rec.Vec3f = linalg_shims.vec3_make(0.25 as f32, 0.25 as f32, 0.25 as f32)
    let ss: rec.Vec3f = linalg_shims.vec3_make(0.75 as f32, 0.75 as f32, 0.75 as f32)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_A_RGB, sa)
    codec.write_vec3f(med + layout.PBRT_MEDIUM_SIGMA_S_RGB, ss)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0 as f32)
    mem.store_usize(med + layout.PBRT_MEDIUM_DENSITY, dg)
    media.medium_build_majorant(med)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let p_in: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 0.5 as f32)
    let mp_in: rec.MediumProps = media.medium_sample_point(med, p_in, lams)
    let avg_in: f32 = spectrum.spec_avg(vec.fadd_f32x4(mp_in.sigma_a, mp_in.sigma_s))
    p6_check(avg_in > 1.0 as f32)
    let p_out: rec.Vec3f = linalg_shims.vec3_make(5.0 as f32, 5.0 as f32, 5.0 as f32)
    let mp_out: rec.MediumProps = media.medium_sample_point(med, p_out, lams)
    let avg_out: f32 = spectrum.spec_avg(mp_out.sigma_s)
    p6_check(avg_out == 0.0 as f32)
    let ro: rec.Vec3f = linalg_shims.vec3_make(-0.5 as f32, 0.5 as f32, 0.5 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    media.medium_iter_init(med, ro, rd, 5.0 as f32, lams, iter)
    let seg: rec.MajorantSeg = media.medium_iter_next(iter)
    let avg_m: f32 = spectrum.spec_avg(seg.sigma_maj)
    let k3: bool = seg.valid == 1
    let k4: bool = avg_m >= avg_in
    p6_check(k3)
    p6_check(k4)
    media.medium_free(med)
    p6_end()
}

fn t_p6_disp_fmt() {
    let ip: usize = mem.stack(4, 4)
    let port: usize = mem.stack(4, 4)
    let buf: usize = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    let ply_m: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    p6_begin(mem.literal("phase6/display_and_format_upgrade"))
    let ok1: i32 = display.display_parse_hostport(mem.literal("localhost:14158"), ip, port)
    let ip1: i32 = mem.load_i32(ip)
    let pt1: i32 = mem.load_i32(port)
    let kd0: bool = ok1 == 1
    let kd1: bool = ip1 == 16777343
    let kd2: bool = pt1 == 14158
    p6_check(kd0)
    p6_check(kd1)
    p6_check(kd2)
    let ok2: i32 = display.display_parse_hostport(mem.literal("127.0.0.1:8080"), ip, port)
    let pt2: i32 = mem.load_i32(port)
    let kd3: bool = ok2 == 1
    let kd4: bool = pt2 == 8080
    p6_check(kd3)
    p6_check(kd4)
    let b0: i32 = display.display_parse_hostport(mem.literal("l23456789:80"), ip, port)
    let b1: i32 = display.display_parse_hostport(mem.literal("999.0.0.1:80"), ip, port)
    let b2: i32 = display.display_parse_hostport(mem.literal("127.0.0.1:70000"), ip, port)
    let b3: i32 = display.display_parse_hostport(mem.literal("127.0.0.1:0"), ip, port)
    let b4: i32 = display.display_parse_hostport(mem.literal("127.0.0.1"), ip, port)
    let b5: i32 = display.display_parse_hostport(mem.literal("127.0.0.1:80x"), ip, port)
    let kb0: bool = b0 == 0
    let kb1: bool = b1 == 0
    let kb2: bool = b2 == 0
    let kb3: bool = b3 == 0
    let kb4: bool = b4 == 0
    let kb5: bool = b5 == 0
    p6_check(kb0)
    p6_check(kb1)
    p6_check(kb2)
    p6_check(kb3)
    p6_check(kb4)
    p6_check(kb5)
    let wf: i32 = scene_files.write_text(mem.literal("build/test_p6_fmt.pbrt"), mem.literal("Film \"image\" \"integer xresolution\" [ 320 ] \"string filename\" \"area\"\nWorldBegin\nAttributeBegin\nMaterial \"matte\" \"rgb reflectance\" [ 0.5 0.5 0.5 ]\nMaterial \"glass\"\nAreaLightSource \"area\" \"rgb L\" [ 1 1 1 ]\nShape \"trianglemesh\" \"point3 P\" [ 0 0 0 1 0 0 0 1 0 ] \"integer indices\" [ 0 1 2 ] \"integer faceIndices\" [ 17 ]\nAttributeEnd\nWorldEnd\n"))
    p6_check(wf != 0)
    let r1: i32 = format_upgrade.scene_format_to_buf(mem.literal("build/test_p6_fmt.pbrt"), 1, buf)
    p6_check(r1 != 0)
    let b1_d = mem.load_usize(buf)
    let b1_l = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    p6_check(p6_buf_contains(b1_d, b1_l, mem.literal("Film \"image\"")))
    p6_check(p6_buf_contains(b1_d, b1_l, mem.literal("AreaLightSource \"area\"")))
    ffi.lml_buf_free(buf)
    let r2: i32 = format_upgrade.scene_format_to_buf(mem.literal("build/test_p6_fmt.pbrt"), 2, buf)
    p6_check(r2 != 0)
    let b2_d: usize = mem.load_usize(buf)
    let b2_l: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    let has_dif: bool = p6_buf_contains(b2_d, b2_l, mem.literal("Material \"diffuse\""))
    let has_die: bool = p6_buf_contains(b2_d, b2_l, mem.literal("Material \"dielectric\""))
    let has_we: bool = p6_buf_contains(b2_d, b2_l, mem.literal("WorldEnd"))
    let no_we: bool = !has_we
    p6_check(has_dif)
    p6_check(has_die)
    p6_check(no_we)
    p6_check(p6_buf_contains(b2_d, b2_l, mem.literal("Film \"rgb\"")))
    p6_check(p6_buf_contains(b2_d, b2_l, mem.literal("AreaLightSource \"diffuse\"")))
    p6_check(p6_buf_contains(b2_d, b2_l, mem.literal("\"string filename\" \"area\"")))
    p6_check(!p6_buf_contains(b2_d, b2_l, mem.literal("Film \"image\"")))
    p6_check(!p6_buf_contains(b2_d, b2_l, mem.literal("AreaLightSource \"area\"")))
    ffi.lml_buf_free(buf)
    let r3: i32 = format_upgrade.scene_format_to_buf(mem.literal("build/test_p6_fmt.pbrt"), 3, buf)
    p6_check(r3 != 0)
    let b3_d: usize = mem.load_usize(buf)
    let b3_l: i32 = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    let has_ply: bool = p6_buf_contains(b3_d, b3_l, mem.literal("plymesh"))
    p6_check(has_ply)
    p6_check(p6_buf_contains(b3_d, b3_l, mem.literal("\"integer faceIndices\" [ 17 ]")))
    ffi.lml_buf_free(buf)
    mem.fill(ply_m, 0, layout.PBRT_TRI_MESH_SIZE as i64 as usize)
    let pr: i32 = image.ply_read(mem.literal("build/mesh_1.ply"), ply_m)
    p6_check(pr != 0)
    let nt: i32 = mem.load_i32(ply_m + layout.PBRT_TRI_MESH_N_TRIS)
    p6_check(nt == 1)
    let fP: usize = mem.load_usize(ply_m + layout.PBRT_TRI_MESH_POSITIONS)
    let fN: usize = mem.load_usize(ply_m + layout.PBRT_TRI_MESH_NORMALS)
    let fUV: usize = mem.load_usize(ply_m + layout.PBRT_TRI_MESH_UV)
    let fI: usize = mem.load_usize(ply_m + layout.PBRT_TRI_MESH_INDICES)
    ffi.lml_free(fP)
    ffi.lml_free(fN)
    ffi.lml_free(fUV)
    ffi.lml_free(fI)

    // Upgrade exact v3 names, preserving unrelated types with the same prefix.
    let other = scene_files.write_text(mem.literal("build/test_p6_fmt.pbrt"), mem.literal("Film \"image-preview\"\nWorldBegin\nAreaLightSource \"area-preview\"\n"))
    p6_check(other != 0)
    let r4 = format_upgrade.scene_format_to_buf(mem.literal("build/test_p6_fmt.pbrt"), 2, buf)
    p6_check(r4 != 0)
    let b4_d = mem.load_usize(buf)
    let b4_l = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    p6_check(p6_buf_contains(b4_d, b4_l, mem.literal("Film \"image-preview\"")))
    p6_check(p6_buf_contains(b4_d, b4_l, mem.literal("AreaLightSource \"area-preview\"")))
    ffi.lml_buf_free(buf)
    p6_end()
}

// Check mixed RGB/named, default Cu and a coating with explicit Ag eta.
// Split a graphics-state scope and geometry across top-level files.
// Conversion must keep both meshes and skip an existing destination.
fn t_p6_multiple_inputs() {
    p6_begin(mem.literal("phase6/multiple_scene_inputs"))
    let first = mem.literal("build/test_tmp/first.pbrt")
    let second = mem.literal("build/test_tmp/second.pbrt")
    let missing = mem.literal("build/test_tmp/absent.pbrt")
    let existing = mem.literal("build/test_tmp/mesh_1.ply")
    let mesh2 = mem.literal("build/test_tmp/mesh_2.ply")
    let mesh3 = mem.literal("build/test_tmp/mesh_3.ply")
    let begin = mem.literal("Film \"rgb\" \"integer xresolution\" 7 \"integer yresolution\" 5\nWorldBegin\nAttributeBegin\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [0 0 2 1 0 2 0 1 2]\n# end of first input")
    let finish = mem.literal("Shape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [0 0 3 1 0 3 0 1 3]\nAttributeEnd\n")
    p6_check(scene_files.write_text(first, begin) != 0 && scene_files.write_text(second, finish) != 0)
    let inputs = [first, second]
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    p6_check(parser.parse_scene_files(inputs, sc, parser.RENDER_CAMERA_WORLD) != 0)
    p6_check(mem.load_i32(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_WIDTH) == 7)
    p6_check(mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES) == 2)
    scene.scene_free(sc)
    scene.scene_init(sc)
    p6_check(parser.parse_scene_files([first, missing, second], sc, parser.RENDER_CAMERA_WORLD) == 0)
    scene.scene_free(sc)

    let buf = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    p6_check(scene_files.write_text(existing, mem.literal("reserved")) != 0)
    p6_check(format_upgrade.format_files_to_buf([first, missing], 3, buf) == 0)
    p6_check(ffi.lml_fs_exists(mesh2) == 0)
    let formatted = format_upgrade.format_files_to_buf(inputs, 3, buf)
    p6_check(formatted != 0)
    if formatted != 0 {
        let data = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
        let size = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
        p6_check(p6_buf_contains(data, size, mem.literal("mesh_2.ply")))
        p6_check(p6_buf_contains(data, size, mem.literal("mesh_3.ply")))
        p6_check(ffi.lml_fs_exists(mesh2) != 0 && ffi.lml_fs_exists(mesh3) != 0)
        ffi.lml_buf_free(buf)
    }
    let length = mem.stack(8, 8)
    let saved = image_io.read_entire_file(existing, length)
    p6_check(saved != 0 && mem.load_i64(length) == 8 && p6_buf_contains(saved, 8, mem.literal("reserved")))
    ffi.lml_free(saved)
    ffi.lml_fs_remove(mesh3)
    ffi.lml_fs_remove(mesh2)
    ffi.lml_fs_remove(existing)
    ffi.lml_fs_remove(first)
    ffi.lml_fs_remove(second)
    p6_end()
}

fn p6_check_conductor(mats: usize, index: i32, eta_name: usize, interface: f32) {
    let prep: usize = mem.stack(layout.PBRT_PREPARED_BSDF_SIZE, 16)
    bxdf.material_bake(mats + index as usize * layout.PBRT_MATERIAL_SIZE, 0, 0)
    let z: rec.Vec3f = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 as f32 }
    let x: rec.Vec3f = rec.Vec3f { x: 1.0 as f32, y: 0.0, z: 0.0 }
    let status: i32 = bxdf.bsdf_prepare(mats, index, 0, rec.zero_vec3f(), 0, z, x, rec.zero_vec2f(), rec.zero_texture_diffs(), z, rec.F32x4 { x: 410.25 as f32, y: 480.0 as f32, z: 550.5 as f32, w: 700.0 as f32 }, 0, prep)
    let ok_value: bool = status != 0
    p6_check(ok_value)
    if !ok_value {
        return
    }
    let k: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC1)
    let kid: i32 = spectrum_data.find_named_spectrum_id(mem.literal("metal-Cu-k"))
    let raw: f32 = spectrum.named_spectrum_eval(kid, 550.5 as f32)
    p6_check(k.z == (raw / interface))
    if eta_name == 0 {
        return
    }
    let e: rec.F32x4 = codec.read_f32x4(prep + layout.PBRT_PREPARED_BSDF_SPEC0)
    let eid: i32 = spectrum_data.find_named_spectrum_id(eta_name)
    let base: f32 = spectrum.named_spectrum_eval(eid, 410.25 as f32)
    p6_check(e.x == (base / interface))
}

// Normalize with the color space's illuminant before applying power or
// illuminance. Covers default white, explicit RGB and an area light.
fn t_p6_camera_motion() {
    p6_begin(mem.literal("phase6/identity_camera_motion"))
    let motion = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    linalg_shims.mat4_identity(motion)
    let ray = wavefront.transform_camera_ray(motion, rec.Ray {
            origin: rec.Vec3f { x: 0.125, y: -0.25, z: 0.0 },
            direction: rec.Vec3f { x: 0.5, y: -0.5, z: 1.0 },
            time: 0.375,
            medium: 7,
        })
    p6_check(ray.origin.z == 3.725290298461914e-08 as f32)
    p6_check(ray.time == 0.375)
    p6_check(ray.medium == 7)
    p6_end()
}

// Compare SamplePoint emission at 477.5 nm and the shadow path in all lanes.
fn check_medium_point(mediums: usize, i: usize, x: f32, expected: f32) -> f32 {
    let med = mediums + i * layout.PBRT_MEDIUM_SIZE
    let p = rec.Vec3f { x, y: 0.5, z: 0.5 }
    let wavelengths = rec.F32x4 { x: 477.5, y: 595.0, z: 712.5, w: 830.0 }
    let props = media.medium_sample_point(med, p, wavelengths)
    p6_check(props.le.x == expected)
    let shadow = media.medium_sample_sigma_t_ray(med, p, rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }, 0.0, wavelengths, 0, 0)
    let sigma = vec.fadd_f32x4(props.sigma_a, props.sigma_s)
    p6_check(vec.and_all(vec.oeq_f32x4_to_flagx4(shadow, sigma)))
    return props.sigma_a.x
}

fn t_p6_medium_emission() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    p6_begin(mem.literal("phase6/medium_emission"))
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/medium-emission.pbrt"), sc)
    let parsed = status != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA) == 7
    p6_check(parsed)
    if parsed {
        let mediums = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
        check_medium_point(mediums, 0, 0.25, 0.027901407331228256 as f32)
        check_medium_point(mediums, 1, 0.5, 0.7021514177322388 as f32)
        check_medium_point(mediums, 2, 0.40625, 1.4063811302185059 as f32)
        check_medium_point(mediums, 3, 0.5, 0.14782649278640747 as f32)
        check_medium_point(mediums, 4, 0.5, 0.04619807377457619 as f32)
        check_medium_point(mediums, 5, 0.5, 0.12633726000785828 as f32)
        let sa = check_medium_point(mediums, 6, 0.40625, 0.010232944041490555 as f32)
        p6_check(sa == 0.26720526814460754 as f32)
    }
    scene.scene_free(sc)
    p6_end()
}

fn check_portal_rgb(first: usize, index: usize, r: f32, g: f32, b: f32) {
    let light = first + index * layout.PBRT_LIGHT_SIZE
    let rgb = codec.read_vec3f(light + layout.PBRT_LIGHT_RGB)
    p6_check(rgb.x == r && rgb.y == g && rgb.z == b)
    p6_check(mem.load_f32(light + layout.PBRT_LIGHT_SCALE) == mem.load_f32(first + layout.PBRT_LIGHT_SCALE))
}

// CPU v4 scales for a one-pixel portal, zero map, uniform source and env.exr with/without a portal.
// Preserve the original RGB values while fitting the spectra. Multiplying
// before the fit gives different results for the Apple preset.
fn t_p6_subsurface_scale() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let sigma = mem.stack(32, 32)
    let rho = mem.stack(32, 32)
    p6_begin(mem.literal("phase6/subsurface_spectral_scale"))
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/subsurface-scale.pbrt"), sc)
    let parsed = status != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS) == 4
    p6_check(parsed)
    if parsed {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        for i in 1..4 {
            let material = codec.read_pbrt_material(mats + i as usize * layout.PBRT_MATERIAL_SIZE)
            let red: f32 = if i == 3 { 0.25 } else { 2.29 }
            p6_check(material.rgb1.x == red && material.param0 == 3.0)
        }
        let preset = mats + layout.PBRT_MATERIAL_SIZE
        let direct = preset + layout.PBRT_MATERIAL_SIZE
        bxdf.material_bake(preset, 0, 0)
        let z = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let wl = rec.F32x4 { x: 510.0, y: 560.0, z: 610.0, w: 660.0 }
        let p = rec.zero_vec3f()
        let uv = rec.zero_vec2f()
        let footprint = rec.zero_texture_diffs()
        p6_check(bssrdf.bss_eval_tabulated_params(preset, 0, p, 0, uv, footprint, z, wl, sigma, rho, 0) != 0)
        let baked = codec.read_f32x4(sigma)
        p6_check(bssrdf.bss_eval_tabulated_params(direct, 0, p, 0, uv, footprint, z, wl, sigma, rho, 0) != 0)
        let dynamic = codec.read_f32x4(sigma)
        mem.store_f32(preset + layout.PBRT_MATERIAL_PARAM0, 0.0)
        p6_check(bssrdf.bss_eval_tabulated_params(preset, 0, p, 0, uv, footprint, z, wl, sigma, rho, 0) != 0)
        let disabled = codec.read_f32x4(sigma)
        for i in 0..4 {
            let value = vec.at_f32x4(baked, i as i32)
            p6_check(value > 0.0 && value == vec.at_f32x4(dynamic, i as i32))
            p6_check(vec.at_f32x4(disabled, i as i32) == 0.0)
        }
    }
    scene.scene_free(sc)
    p6_end()
}

fn t_p6_portal_illuminance() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p6_begin(mem.literal("phase6/portal_illuminance"))
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/portal-illuminance.pbrt"), sc)
    let parsed = status != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 5
    p6_check(parsed)
    if parsed {
        let first = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let scale = first + layout.PBRT_LIGHT_SCALE
        let stride = layout.PBRT_LIGHT_SIZE
        p6_check(mem.load_f32(scale) == 0.02507920004427433)
        p6_check(mem.load_f32(scale + stride) == 0.011697894893586636)
        p6_check(mem.load_f32(scale + 2 * stride) == 0.10031674057245255)
        p6_check(mem.load_f32(scale + 3 * stride) == 0.11047591269016266)
        p6_check(mem.load_f32(scale + 4 * stride) == 0.11047591269016266)
    }
    scene.scene_free(sc)
    p6_end()
}

// CPU v4 SpectrumToXYZ and sRGB conversion before storing the image.
// The light has full precision while the image stores binary32 texels.
fn check_default_portal(first: usize, index: usize, named: usize) {
    let reference = first + named * layout.PBRT_LIGHT_SIZE
    let rgb = codec.read_vec3f(reference + layout.PBRT_LIGHT_RGB)
    check_portal_rgb(first, index, rgb.x, rgb.y, rgb.z)
    let a = mem.load_usize(first + index * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_AUX)
    let b = mem.load_usize(reference + layout.PBRT_LIGHT_AUX)
    p6_check(a != 0 && b != 0)
    if a != 0 && b != 0 {
        for c in 0..3 {
            p6_check(image_io.image_get_channel(a, 0, 0, c as i32, 0) == image_io.image_get_channel(b, 0, 0, c as i32, 0))
        }
    }
}

fn t_p6_portal_spectra() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p6_begin(mem.literal("phase6/portal_spectra"))
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/portal-spectra.pbrt"), sc)
    let parsed = status != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 11
    p6_check(parsed)
    if parsed {
        let first = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        check_portal_rgb(first, 0, 0.92416989803314209, 0.87135612964630127, 0.91709244251251221)
        check_portal_rgb(first, 1, 1.1250433921813965, 0.60057014226913452, 0.47105294466018677)
        check_portal_rgb(first, 2, 0.71667921543121338, 0.41564896702766418, 0.13455435633659363)
        check_portal_rgb(first, 3, 0.99999994039535522, 1.0000001192092896, 1.0)
        check_portal_rgb(first, 4, 0.011130220256745815, 0.0014803555095568299, -0.00021896936232224107)
        check_portal_rgb(first, 5, 0.0089223235845565796, -0.014815673232078552, 0.1895536333322525)
        check_portal_rgb(first, 6, 1.0086609125137329, 0.19470661878585815, 0.073945097625255585)
        check_portal_rgb(first, 7, 0.69982647895812988, 0.24968306720256805, 0.099893830716609955)
        // The D60 white point appears warmer than sRGB D65.
        let d60 = codec.read_vec3f(first + 8 * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_RGB)
        p6_check(d60.x > 1.03125 && d60.z < 0.9375)
        check_default_portal(first, 9, 8)
        check_default_portal(first, 10, 3)
    }
    scene.scene_free(sc)
    p6_end()
}

fn t_p6_light_scale() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p6_begin(mem.literal("phase6/photometric_light_scale"))
    scene.scene_init(sc)
    let status = parser.parse_scene_file(mem.literal("tests/data/light-scale.pbrt"), sc)
    let parsed = status != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 6
    p6_check(parsed)
    if parsed {
        let scales = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS) + layout.PBRT_LIGHT_SCALE
        p6_check(mem.load_f32(scales + 0 as usize * layout.PBRT_LIGHT_SIZE) == 0.06550820916891098 as f32)
        p6_check(mem.load_f32(scales + 1 as usize * layout.PBRT_LIGHT_SIZE) == 0.009358315728604794 as f32)
        p6_check(mem.load_f32(scales + 2 as usize * layout.PBRT_LIGHT_SIZE) == 0.4795939326286316 as f32)
        p6_check(mem.load_f32(scales + 3 as usize * layout.PBRT_LIGHT_SIZE) == 0.1198984831571579 as f32)
        p6_check(mem.load_f32(scales + 4 as usize * layout.PBRT_LIGHT_SIZE) == 1.5066888332366943 as f32)
        p6_check(mem.load_f32(scales + 5 as usize * layout.PBRT_LIGHT_SIZE) == 2.106559991836548 as f32)
    }
    scene.scene_free(sc)
    p6_end()
}

// Integer-nm BlackbodySpectrum and SpectrumToPhotometric from the reference.
fn t_p6_blackbody_emission() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p6_begin(mem.literal("phase6/blackbody_light_spectra"))
    scene.scene_init(sc)
    let status: i32 = parser.parse_scene_file(mem.literal("tests/data/blackbody-lights.pbrt"), sc)
    let ok_value: bool = status != 0
    let n: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let parsed: bool = ok_value && (n == 5)
    p6_check(parsed)
    if parsed {
        let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let mode: i32 = mem.load_i32(lights_2 + layout.PBRT_LIGHT_SPECTRUM_KIND)
        p6_check(mode != 2)
        let bp: usize = lights_2 + 2 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SPECTRUM_TABLE
        let pp: usize = lights_2 + 3 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SPECTRUM_TABLE
        let a: usize = mem.load_usize(lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SPECTRUM_TABLE)
        let b: usize = mem.load_usize(bp)
        let p: usize = mem.load_usize(pp)
        let shared: bool = a == b
        let point_shared: bool = a == p
        p6_check(shared)
        p6_check(point_shared)
        let scale: f32 = mem.load_f32(lights_2 + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE)
        p6_check(scale == (100.0 as f32 / 20.586416244506836 as f32))
        let point_sp: usize = lights_2 + 3 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE
        let point_s: f32 = mem.load_f32(point_sp)
        p6_check(point_s == (scale * 0.5 as f32))
        let v2500: rec.F32x4 = lights.light_eval_illum4(lights_2 + layout.PBRT_LIGHT_SIZE, rec.zero_vec3f(), rec.F32x4 { x: 359.5 as f32, y: 449.25 as f32, z: 600.5 as f32, w: 830.0 as f32 })
        let cmp2500: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(v2500, rec.F32x4 { x: 0.005617971997708082 as f32, y: 0.04426426440477371 as f32, z: 0.263514906167984 as f32, w: 0.737217366695404 as f32 })
        let ok2500: bool = vec.and_all(cmp2500)
        p6_check(ok2500)
        let v6500: rec.F32x4 = lights.light_eval_illum4(lights_2 + 4 as usize * layout.PBRT_LIGHT_SIZE, rec.zero_vec3f(), rec.F32x4 { x: 359.5 as f32, y: 449.25 as f32, z: 600.5 as f32, w: 830.0 as f32 })
        let cmp6500: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(v6500, rec.F32x4 { x: 0.887441873550415 as f32, y: 0.9998782277107239 as f32, z: 0.8245226740837097 as f32, w: 0.4750143885612488 as f32 })
        let ok6500: bool = vec.and_all(cmp6500)
        p6_check(ok6500)
    }
    scene.scene_free(sc)
    p6_end()
}

fn check_malformed_space(sc: usize, text: usize) {
    let path = mem.literal("build/test_tmp/unterminated.pbrt")
    p6_check(scene_files.write_text(path, text) != 0)
    scene.scene_init(sc)
    p6_check(parser.parse_scene_file(path, sc) == 0)
    scene.scene_free(sc)
}

fn t_p6_color_space_recovery() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p6_begin(mem.literal("phase6/unknown_color_space"))
    scene.scene_init(sc)
    let parsed = parser.parse_scene_file(mem.literal("tests/data/color-space-recovery.pbrt"), sc) != 0
    let ready = parsed && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 2
    p6_check(ready)
    if ready {
        let film = sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE
        let first = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS) + layout.PBRT_LIGHT_SPECTRUM_TABLE
        p6_check(spectrum.rgb_source_space(film) == spectrum.colorspace_for_image(1))
        p6_check(spectrum.rgb_source_space(first) == spectrum.colorspace_for_image(3))
        p6_check(spectrum.rgb_source_space(first + layout.PBRT_LIGHT_SIZE) == spectrum.colorspace_for_image(2))
    }
    scene.scene_free(sc)
    check_malformed_space(sc, mem.literal("WorldBegin ColorSpace \"bad\\x\""))
    check_malformed_space(sc, mem.literal("WorldBegin ColorSpace \"bad\nname\""))
    check_malformed_space(sc, mem.literal("WorldBegin ColorSpace \"unfinished"))
    check_malformed_space(sc, mem.literal("WorldBegin ColorSpace \"unfinished\\\""))
    p6_end()
}

fn t_p6_rgb_spaces() {
    var visit_fail: bool = false
    let maj_iter: usize = mem.stack(layout.MAJORANT_ITER_SIZE, 16)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p6_begin(mem.literal("phase6/rgb_source_spaces"))
    scene.scene_init(sc)
    let status: i32 = parser.parse_scene_file(mem.literal("tests/data/rgb-spaces.pbrt"), sc)
    let ok_value: bool = status != 0
    if ok_value {
        let texn: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
        let texok: bool = ok_value && (texn == 1)
        let matn: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
        let matok: bool = texok && (matn == 5)
        let ltn: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
        let ltok: bool = matok && (ltn == 3)
        let medn: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
        if ltok && (medn == 1) {
            let srgb: usize = spectrum.colorspace_for_image(1)
            let rec_value: usize = spectrum.colorspace_for_image(3)
            let tex: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
            let mat: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
            let lt: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
            let med: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
            let film_slot: usize = sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE
            let film_cs: usize = spectrum.rgb_source_space(film_slot)
            p6_check(film_cs == rec_value)
            let constant_cs: usize = spectrum.rgb_source_space(tex + layout.PBRT_TEXTURE_RGB_SPACE)
            p6_check(constant_cs == rec_value)
            let area_cs: usize = spectrum.rgb_source_space(lt + layout.PBRT_LIGHT_SPECTRUM_TABLE)
            p6_check(area_cs == rec_value)
            let point_cs: usize = spectrum.rgb_source_space(lt + layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SPECTRUM_TABLE)
            p6_check(point_cs == srgb)
            let point: usize = lt + layout.PBRT_LIGHT_SIZE
            let red: rec.Vec3f = rec.Vec3f { x: 1.0 as f32, y: 0.0, z: 0.0 }
            let fractional: rec.F32x4 = lights.light_eval_illum4(point, red, rec.F32x4 { x: 449.25 as f32, y: 600.5 as f32, z: 359.5 as f32, w: 830.5 as f32 })
            let knots: rec.F32x4 = lights.light_eval_illum4(point, red, rec.F32x4 { x: 449.0 as f32, y: 601.0 as f32, z: 360.0 as f32, w: 831.0 as f32 })
            let same_all: bool = vec.and_all(vec.oeq_f32x4_to_flagx4(fractional, knots))
            p6_check(same_all)
            p6_check(fractional.w == 0.0 as f32)
            let texel: rec.F32x4 = materials.illuminant_in_space(point_cs, red, rec.F32x4 { x: 449.25 as f32, y: 600.5 as f32, z: 359.5 as f32, w: 830.5 as f32 })
            p6_check(texel.y < fractional.y || texel.y > fractional.y)
            let sky_slot: usize = lt + 2 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SPECTRUM_TABLE
            let sky_cs: usize = spectrum.rgb_source_space(sky_slot)
            p6_check(sky_cs == rec_value)
            p6_check_conductor(mat, 1, 0, 1.0 as f32)
            p6_check_conductor(mat, 3, mem.literal("metal-Cu-eta"), 1.0 as f32)
            p6_check_conductor(mat, 4, mem.literal("metal-Ag-eta"), 2.0 as f32)
            let eta_cs: usize = spectrum.rgb_source_space(mat + layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_RGB_SPACES)
            p6_check(eta_cs == rec_value)
            let copper_cs: usize = spectrum.rgb_source_space(mat + layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_RGB_SPACES + 8)
            p6_check(copper_cs == srgb)
            let absorption_cs: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES)
            p6_check(absorption_cs == rec_value)
            let scatter_cs: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 8)
            p6_check(scatter_cs == srgb)
            let emission_cs: usize = spectrum.rgb_source_space(med + layout.PBRT_MEDIUM_RGB_SPACES + 16)
            p6_check(emission_cs == rec_value)
            let wl: rec.F32x4 = vec.fadd_f32x4(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, rec.F32x4 { x: 600.25 as f32, y: 600.5 as f32, z: 600.0 as f32, w: 601.0 as f32 })
            let props: rec.MediumProps = media.medium_sample_point(med, rec.zero_vec3f(), wl)
            let a: rec.F32x4 = props.sigma_a
            let refpair: rec.F32x4 = vec.swizzle_f32x4_2_3_2_3(a, rec.zero_f32x4())
            let bins_ok: bool = vec.and_all(vec.oeq_f32x4_to_flagx4(a, refpair))
            p6_check(bins_ok)
            p6_check(a.x < a.y || a.x > a.y)
            media.medium_iter_init(med, rec.zero_vec3f(), rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 1.0 as f32, wl, maj_iter)
            let seg: rec.MajorantSeg = media.medium_iter_next(maj_iter)
            let consistent: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(seg.sigma_maj, vec.fadd_f32x4(a, props.sigma_s))
            let maj_ok: bool = vec.and_all(consistent)
            p6_check(maj_ok)
        } else {
            visit_fail = true
        }
    } else {
        visit_fail = true
    }
    if visit_fail {
        p6_check(false)
    }
    scene.scene_free(sc)
    p6_end()
}

fn t_p6_e2e() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    p6_begin(mem.literal("phase6/e2e_scene_parse_and_render"))
    rgb2spec_init.colorspace_init_builtins()
    let wok: i32 = scene_files.write_text(mem.literal("build/test_p6_scene.pbrt"), fixtures.s_e2e_src())
    p6_check(wok != 0)
    scene.scene_init(sc)
    let pok: i32 = parser.parse_scene_file(mem.literal("build/test_p6_scene.pbrt"), sc)
    p6_check(pok != 0)
    let rayBase: rec.Vec3f = linalg_shims.mat4_apply_point(sc + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_RENDER_FROM_CAMERA, rec.zero_vec3f())
    p6_check(rayBase.z == 0.0 as f32)
    let originZ: usize = sc + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_RENDER_ORIGIN + layout.VEC3F_Z
    let worldZ: f32 = mem.load_f32(originZ)
    p6_check(worldZ == 5.0 as f32)
    let fk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_FLAGS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
    let nt: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let nmt: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    let nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let nmd: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    let nsh: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
    let ak: i32 = mem.load_i32(sc + layout.PBRT_SCENE_ACCEL_KIND)
    let c0: bool = fk == 1
    let c1: bool = ak == 1
    let c2: bool = nm >= 1
    let c3: bool = nsh >= 1
    let c4: bool = nt >= 11
    let c5: bool = nmt >= 5
    let c6: bool = nmd >= 1
    let c7: bool = nl >= 2
    p6_check(c0)
    p6_check(c1)
    p6_check(c2)
    p6_check(c3)
    p6_check(c4)
    p6_check(c5)
    p6_check(c6)
    p6_check(c7)
    let fok: i32 = scene.scene_finalize(sc)
    p6_check(fok != 0)
    path.render_path_film(sc)
    let pix: usize = mem.load_usize(sc + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_PIXELS)
    let rgbw: rec.F64x4 = codec.read_f64x4(pix + 1152)
    let values: rec.F32x4 = vec.fptrunc_f64x4_to_f32x4(rgbw)
    let sum: f32 = (values.x + values.y) + values.z
    let kr0: bool = values.w > 0.0 as f32
    let kr1: bool = sum > 0.0 as f32
    let kr2: bool = p6_is_finite(sum)
    p6_check(kr0)
    p6_check(kr1)
    p6_check(kr2)
    scene.scene_free(sc)
    p6_end()
}

// Use the warped patch and saddle from the hot-leaf fixture below.
fn check_blp_error_bounds(bvh_2: usize, warped: usize, saddle: usize) {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -2.0 as f32)
    let near: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.12500572204589844 as f32)
    let far: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.12500953674316406 as f32)
    let self_value: i32 = shapes.shape_intersect_p(warped, near, rd, 1.0 as f32)
    let shadow: i32 = bvh.bvh_intersect_p(bvh_2, near, rd, 1.0 as f32)
    let closest: i32 = bvh.bvh_intersect(bvh_2, near, rd, 1.0 as f32, si)
    let miss: bool = ((shadow | closest) | self_value) == 0
    let blocker: i32 = bvh.bvh_intersect_p(bvh_2, far, rd, 1.0 as f32)
    let bounds: bool = miss && (blocker == 1)
    codec.write_surface_interaction(si, rec.zero_surface_interaction())
    let hit: i32 = shapes.shape_intersect(warped, 0, far, rd, 1.0 as f32, si)
    let found: bool = hit == 1
    let pe: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_ERROR)
    let g6: f32 = float_bits.gamma(6)
    // The half-width is measured after outward rounding about (0, 0, 1/8).
    let ex = ffi.lml_next_float_up(g6 * 4.0 as f32)
    let rz = g6 * 0.5 as f32
    let lo = ffi.lml_next_float_down(0.125 as f32 - rz)
    let hi = ffi.lml_next_float_up(0.125 as f32 + rz)
    let ez = (hi - lo) * 0.5 as f32
    let xok: bool = pe.x == ex
    let offset: bool = found && (xok && (pe.z == ez))
    let ro: rec.Vec3f = linalg_shims.vec3_make(10.249939 as f32, 0.24993897 as f32, 0.375 as f32)
    let diag: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 0.0 as f32)
    let root: i32 = shapes.shape_intersect(saddle, 4, ro, diag, 1.0 as f32, si)
    let kept: bool = root == 1
    let t: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_T)
    let second: bool = p6_near(t, 0.50006103 as f32, 1.9073486e-6 as f32)
    let roots: bool = kept && second
    ffi.lml_test_record(mem.literal("phase6/blp_error_bounds"), ((bounds && offset) && roots) as i32)
}

fn t_p6_hot_blp() {
    let bvh1: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let bvh2: usize = mem.stack(layout.PBRT_BVH_SIZE, 8)
    let sh1: usize = mem.stack(1040, 16)
    let bp1: usize = mem.stack(720, 8)
    let sh2: usize = mem.stack(624, 16)
    let bp2: usize = mem.stack(288, 8)
    let texs: usize = mem.stack(192, 8)
    let pd1: usize = mem.stack(layout.PBRT_PROC_TEX_DATA_SIZE, 16)
    let pd2: usize = mem.stack(layout.PBRT_PROC_TEX_DATA_SIZE, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 4)
    p6_begin(mem.literal("phase6/hot_blp_cwbvh8_alpha_mix"))
    p6_check(layout.HOT_BLP_SIZE as i64 == 64)
    mem.fill(sh1, 0, 1040 as i64 as usize)
    mem.fill(bp1, 0, 5 as usize * layout.BILINEAR_PATCH_DATA_SIZE)
    mem.fill(sh2, 0, 624 as i64 as usize)
    mem.fill(bp2, 0, 2 as usize * layout.BILINEAR_PATCH_DATA_SIZE)
    mem.fill(texs, 0, 192 as i64 as usize)
    let pd_sz: i64 = layout.PBRT_PROC_TEX_DATA_SIZE as i64
    mem.fill(pd1, 0, pd_sz as usize)
    mem.fill(pd2, 0, pd_sz as usize)
    let v000: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let v111: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    mem.store_f32(texs + layout.PBRT_TEXTURE_U_SCALE, 1.0 as f32)
    mem.store_f32(texs + layout.PBRT_TEXTURE_V_SCALE, 1.0 as f32)
    mem.store_i32(texs + layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_KIND, 3)
    mem.store_f32(texs + layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_U_SCALE, 2.0 as f32)
    mem.store_f32(texs + layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_V_SCALE, 2.0 as f32)
    mem.store_usize(texs + layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_EXTRA, pd1)
    mem.store_i32(pd1 + layout.PBRT_PROC_TEX_DATA_TEX_A, -1)
    mem.store_i32(pd1 + layout.PBRT_PROC_TEX_DATA_TEX_B, -1)
    mem.store_i32(pd1 + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM, 2)
    codec.write_vec3f(pd1 + layout.PBRT_PROC_TEX_DATA_C0, v000)
    codec.write_vec3f(pd1 + layout.PBRT_PROC_TEX_DATA_C1, v111)
    let t2_us: usize = texs + 2 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_U_SCALE
    let t2_vs: usize = texs + 2 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_V_SCALE
    let t2_ex: usize = texs + 2 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_EXTRA
    mem.store_i32(texs + 2 as usize * layout.PBRT_TEXTURE_SIZE + layout.PBRT_TEXTURE_KIND, 3)
    mem.store_f32(t2_us, 2.0 as f32)
    mem.store_f32(t2_vs, 1.0 as f32)
    mem.store_usize(t2_ex, pd2)
    mem.store_i32(pd2 + layout.PBRT_PROC_TEX_DATA_TEX_A, -1)
    mem.store_i32(pd2 + layout.PBRT_PROC_TEX_DATA_TEX_B, -1)
    mem.store_i32(pd2 + layout.PBRT_PROC_TEX_DATA_OCTAVES_OR_DIM, 2)
    codec.write_vec3f(pd2 + layout.PBRT_PROC_TEX_DATA_C0, v000)
    codec.write_vec3f(pd2 + layout.PBRT_PROC_TEX_DATA_C1, v111)
    let q0_00: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, 0.0 as f32)
    let q0_01: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 1.0 as f32, 0.0 as f32)
    let q0_10: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, 0.0 as f32)
    let q0_11: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 0.5 as f32)
    codec.write_vec3f(bp1, q0_00)
    codec.write_vec3f(bp1 + layout.BILINEAR_PATCH_DATA_P01, q0_01)
    codec.write_vec3f(bp1 + layout.BILINEAR_PATCH_DATA_P10, q0_10)
    codec.write_vec3f(bp1 + layout.BILINEAR_PATCH_DATA_P11, q0_11)
    codec.write_vec2f(bp1 + layout.BILINEAR_PATCH_DATA_UV00, rec.zero_vec2f())
    codec.write_vec2f(bp1 + layout.BILINEAR_PATCH_DATA_UV01, rec.Vec2f { x: 0.0 as f32, y: 2.0 as f32 })
    codec.write_vec2f(bp1 + layout.BILINEAR_PATCH_DATA_UV10, rec.Vec2f { x: 2.0 as f32, y: 0.0 as f32 })
    codec.write_vec2f(bp1 + layout.BILINEAR_PATCH_DATA_UV11, rec.Vec2f { x: 2.0 as f32, y: 2.0 as f32 })
    mem.store_i32(bp1 + layout.BILINEAR_PATCH_DATA_HAS_UV, 1)
    mem.store_i32(sh1 + layout.PBRT_SHAPE_KIND, 3)
    mem.store_usize(sh1 + layout.PBRT_SHAPE_EXTRA, bp1)
    mem.store_i32(sh1 + layout.PBRT_SHAPE_MAT_ID, 11)
    mem.store_i32(sh1 + layout.PBRT_SHAPE_AREA_LIGHT_ID, -1)
    let b1: usize = bp1 + layout.BILINEAR_PATCH_DATA_SIZE
    let q1_00: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, 2.0 as f32)
    let q1_01: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 1.0 as f32, 2.0 as f32)
    let q1_10: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, 2.0 as f32)
    let q1_11: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 2.0 as f32)
    codec.write_vec3f(b1, q1_00)
    codec.write_vec3f(b1 + layout.BILINEAR_PATCH_DATA_P01, q1_01)
    codec.write_vec3f(b1 + layout.BILINEAR_PATCH_DATA_P10, q1_10)
    codec.write_vec3f(b1 + layout.BILINEAR_PATCH_DATA_P11, q1_11)
    mem.store_i32(sh1 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND, 3)
    mem.store_usize(sh1 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA, b1)
    mem.store_i32(sh1 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_MAT_ID, 22)
    mem.store_i32(sh1 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID, -1)
    mem.store_i32(sh1 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_REVERSE_ORIENT, 2)
    let b2: usize = bp1 + 2 as usize * layout.BILINEAR_PATCH_DATA_SIZE
    let q2_00: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, -1.0 as f32, 1.0 as f32)
    let q2_01: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 1.0 as f32, 1.0 as f32)
    let q2_10: rec.Vec3f = linalg_shims.vec3_make(5.0 as f32, -1.0 as f32, 1.0 as f32)
    let q2_11: rec.Vec3f = linalg_shims.vec3_make(5.0 as f32, 1.0 as f32, 1.0 as f32)
    codec.write_vec3f(b2, q2_00)
    codec.write_vec3f(b2 + layout.BILINEAR_PATCH_DATA_P01, q2_01)
    codec.write_vec3f(b2 + layout.BILINEAR_PATCH_DATA_P10, q2_10)
    codec.write_vec3f(b2 + layout.BILINEAR_PATCH_DATA_P11, q2_11)
    let s2_al: usize = sh1 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID
    let s2_rv: usize = sh1 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_REVERSE_ORIENT
    mem.store_i32(sh1 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND, 3)
    mem.store_usize(sh1 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA, b2)
    mem.store_i32(sh1 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_MAT_ID, 33)
    mem.store_i32(s2_al, -1)
    mem.store_i32(s2_rv, 4)
    let b3: usize = bp1 + 3 as usize * layout.BILINEAR_PATCH_DATA_SIZE
    let q3_00: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, -1.0 as f32, -1.0 as f32)
    let q3_01: rec.Vec3f = linalg_shims.vec3_make(3.0 as f32, 1.0 as f32, -1.0 as f32)
    let q3_10: rec.Vec3f = linalg_shims.vec3_make(5.0 as f32, -1.0 as f32, -1.0 as f32)
    let q3_11: rec.Vec3f = linalg_shims.vec3_make(5.0 as f32, 1.0 as f32, -1.0 as f32)
    codec.write_vec3f(b3, q3_00)
    codec.write_vec3f(b3 + layout.BILINEAR_PATCH_DATA_P01, q3_01)
    codec.write_vec3f(b3 + layout.BILINEAR_PATCH_DATA_P10, q3_10)
    codec.write_vec3f(b3 + layout.BILINEAR_PATCH_DATA_P11, q3_11)
    let s3_al: usize = sh1 + 3 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID
    mem.store_i32(sh1 + 3 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND, 3)
    mem.store_usize(sh1 + 3 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA, b3)
    mem.store_i32(sh1 + 3 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_MAT_ID, 44)
    mem.store_i32(s3_al, -1)
    let b4: usize = bp1 + 4 as usize * layout.BILINEAR_PATCH_DATA_SIZE
    let q4_00: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, 0.0 as f32, 0.0 as f32)
    let q4_01: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, 1.0 as f32, 1.0 as f32)
    let q4_10: rec.Vec3f = linalg_shims.vec3_make(11.0 as f32, 0.0 as f32, 1.0 as f32)
    let q4_11: rec.Vec3f = linalg_shims.vec3_make(11.0 as f32, 1.0 as f32, 0.0 as f32)
    codec.write_vec3f(b4, q4_00)
    codec.write_vec3f(b4 + layout.BILINEAR_PATCH_DATA_P01, q4_01)
    codec.write_vec3f(b4 + layout.BILINEAR_PATCH_DATA_P10, q4_10)
    codec.write_vec3f(b4 + layout.BILINEAR_PATCH_DATA_P11, q4_11)
    let s4_k: usize = sh1 + 4 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND
    let s4_al: usize = sh1 + 4 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID
    let s4_rv: usize = sh1 + 4 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_REVERSE_ORIENT
    mem.store_i32(s4_k, 3)
    mem.store_usize(sh1 + 4 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA, b4)
    mem.store_i32(sh1 + 4 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_MAT_ID, 55)
    mem.store_i32(s4_al, -1)
    mem.store_i32(s4_rv, 6)
    let ok1: i32 = bvh.bvh_build_ex(bvh1, 0, 0, sh1, 5, 0, 0, 0, 0, texs)
    p6_check(ok1 == 1)
    let pack1: usize = mem.load_usize(bvh1 + layout.PBRT_BVH_NODES)
    let nn1: i32 = mem.load_i32(bvh1 + layout.PBRT_BVH_N_NODES)
    let pr1: usize = mem.load_usize(bvh1 + layout.PBRT_BVH_PRIMS)
    let k_m8: bool = nn1 < 0
    let k_pr0: bool = pr1 == 0
    p6_check(k_m8)
    p6_check(k_pr0)
    let hblp_ptr: usize = mem.load_usize(pack1 + layout.MBVH8_PACK_HOT_BLPS)
    let n_hblp: i32 = mem.load_i32(pack1 + layout.MBVH8_PACK_N_HOT_BLPS)
    let hblp_a64: i64 = hblp_ptr as i64 & 63
    let k_hb0: bool = hblp_ptr != 0
    let k_hb1: bool = n_hblp == 5
    let k_hb2: bool = hblp_a64 == 0
    p6_check(k_hb0)
    p6_check(k_hb1)
    p6_check(k_hb2)
    let rd_z: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let ro1: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let h1: i32 = bvh.bvh_intersect(bvh1, ro1, rd_z, 100.0 as f32, si)
    let k_r1_h: bool = h1 == 1
    let si_tp: usize = si + layout.SURFACE_INTERACTION_T
    let si_mp: usize = si + layout.SURFACE_INTERACTION_MATERIAL
    let si_uvp: usize = si + layout.SURFACE_INTERACTION_UV
    let r1_t: f32 = mem.load_f32(si_tp)
    let r1_m: i32 = mem.load_i32(si_mp)
    let r1_uv: rec.Vec2f = codec.read_vec2f(si_uvp)
    let k_r1_t: bool = p6_near(r1_t, 4.875 as f32, 0.001 as f32)
    let k_r1_m: bool = r1_m == 11
    let k_r1_u: bool = p6_near(r1_uv.x, 1.0 as f32, 0.001 as f32)
    let k_r1_v: bool = p6_near(r1_uv.y, 1.0 as f32, 0.001 as f32)
    p6_check(k_r1_h)
    p6_check(k_r1_t)
    p6_check(k_r1_m)
    p6_check(k_r1_u)
    p6_check(k_r1_v)
    let sp1a: i32 = bvh.bvh_intersect_p(bvh1, ro1, rd_z, 4.0 as f32)
    let sp1b: i32 = bvh.bvh_intersect_p(bvh1, ro1, rd_z, 10.0 as f32)
    let k_sp1a: bool = sp1a == 0
    let k_sp1b: bool = sp1b == 1
    p6_check(k_sp1a)
    p6_check(k_sp1b)
    let ro2a: rec.Vec3f = linalg_shims.vec3_make(4.5 as f32, -0.5 as f32, 5.0 as f32)
    let h2a: i32 = bvh.bvh_intersect(bvh1, ro2a, rd_z, 100.0 as f32, si)
    let r2a_t: f32 = mem.load_f32(si_tp)
    let r2a_m: i32 = mem.load_i32(si_mp)
    let k_2ah: bool = h2a == 1
    let k_2at: bool = p6_near(r2a_t, 4.0 as f32, 0.001 as f32)
    let k_2am: bool = r2a_m == 33
    let sp2a: i32 = bvh.bvh_intersect_p(bvh1, ro2a, rd_z, 5.0 as f32)
    let k_sp2a: bool = sp2a == 1
    p6_check(k_2ah)
    p6_check(k_2at)
    p6_check(k_2am)
    p6_check(k_sp2a)
    let ro2b: rec.Vec3f = linalg_shims.vec3_make(3.5 as f32, -0.5 as f32, 5.0 as f32)
    let h2b: i32 = bvh.bvh_intersect(bvh1, ro2b, rd_z, 100.0 as f32, si)
    let r2b_t: f32 = mem.load_f32(si_tp)
    let r2b_m: i32 = mem.load_i32(si_mp)
    let k_2bh: bool = h2b == 1
    let k_2bt: bool = p6_near(r2b_t, 6.0 as f32, 0.001 as f32)
    let k_2bm: bool = r2b_m == 44
    let sp2b: i32 = bvh.bvh_intersect_p(bvh1, ro2b, rd_z, 5.0 as f32)
    let k_sp2b: bool = sp2b == 0
    p6_check(k_2bh)
    p6_check(k_2bt)
    p6_check(k_2bm)
    p6_check(k_sp2b)
    let ro3: rec.Vec3f = linalg_shims.vec3_make(10.0 as f32, 0.0 as f32, 0.375 as f32)
    let rd3: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 0.0 as f32)
    let h3: i32 = bvh.bvh_intersect(bvh1, ro3, rd3, 10.0 as f32, si)
    let r3_t: f32 = mem.load_f32(si_tp)
    let r3_m: i32 = mem.load_i32(si_mp)
    let r3_uv: rec.Vec2f = codec.read_vec2f(si_uvp)
    let k_3h: bool = h3 == 1
    let k_3t: bool = p6_near(r3_t, 0.75 as f32, 0.001 as f32)
    let k_3m: bool = r3_m == 55
    let k_3u: bool = p6_near(r3_uv.x, 0.75 as f32, 0.001 as f32)
    let sp3a: i32 = bvh.bvh_intersect_p(bvh1, ro3, rd3, 0.5 as f32)
    let sp3b: i32 = bvh.bvh_intersect_p(bvh1, ro3, rd3, 1.0 as f32)
    let k_sp3a: bool = sp3a == 0
    let k_sp3b: bool = sp3b == 1
    p6_check(k_3h)
    p6_check(k_3t)
    p6_check(k_3m)
    p6_check(k_3u)
    p6_check(k_sp3a)
    p6_check(k_sp3b)
    let ro_miss: rec.Vec3f = linalg_shims.vec3_make(-10.0 as f32, 0.0 as f32, 5.0 as f32)
    let hm1: i32 = bvh.bvh_intersect(bvh1, ro_miss, rd_z, 100.0 as f32, si)
    let hm2: i32 = bvh.bvh_intersect_p(bvh1, ro_miss, rd_z, 100.0 as f32)
    let k_m1: bool = hm1 == 0
    let k_m2: bool = hm2 == 0
    p6_check(k_m1)
    p6_check(k_m2)
    check_blp_error_bounds(bvh1, sh1, s4_k)
    bvh.bvh_free(bvh1)
    mem.store_i32(sh2 + layout.PBRT_SHAPE_KIND, 0)
    linalg_shims.xform_identity(sh2 + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(sh2 + layout.PBRT_SHAPE_P0, 0.25 as f32)
    mem.store_f32(sh2 + layout.PBRT_SHAPE_P1, -0.25 as f32)
    mem.store_f32(sh2 + layout.PBRT_SHAPE_P2, 0.25 as f32)
    mem.store_f32(sh2 + layout.PBRT_SHAPE_P3, 6.2831855 as f32)
    mem.store_i32(sh2 + layout.PBRT_SHAPE_MAT_ID, 77)
    mem.store_i32(sh2 + layout.PBRT_SHAPE_AREA_LIGHT_ID, -1)
    let mq0_11: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 0.0 as f32)
    codec.write_vec3f(bp2, q0_00)
    codec.write_vec3f(bp2 + layout.BILINEAR_PATCH_DATA_P01, q0_01)
    codec.write_vec3f(bp2 + layout.BILINEAR_PATCH_DATA_P10, q0_10)
    codec.write_vec3f(bp2 + layout.BILINEAR_PATCH_DATA_P11, mq0_11)
    mem.store_i32(sh2 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND, 3)
    mem.store_usize(sh2 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA, bp2)
    mem.store_i32(sh2 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_MAT_ID, 88)
    mem.store_i32(sh2 + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID, -1)
    let mb1: usize = bp2 + layout.BILINEAR_PATCH_DATA_SIZE
    let mq1_00: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, -0.5 as f32)
    let mq1_01: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, 1.0 as f32, 0.5 as f32)
    let mq1_10: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, -0.5 as f32)
    let mq1_11: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 0.5 as f32)
    codec.write_vec3f(mb1, mq1_00)
    codec.write_vec3f(mb1 + layout.BILINEAR_PATCH_DATA_P01, mq1_01)
    codec.write_vec3f(mb1 + layout.BILINEAR_PATCH_DATA_P10, mq1_10)
    codec.write_vec3f(mb1 + layout.BILINEAR_PATCH_DATA_P11, mq1_11)
    let m2_al: usize = sh2 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_AREA_LIGHT_ID
    let m2_rv: usize = sh2 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_REVERSE_ORIENT
    mem.store_i32(sh2 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_KIND, 3)
    mem.store_usize(sh2 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA, mb1)
    mem.store_i32(sh2 + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_MAT_ID, 99)
    mem.store_i32(m2_al, -1)
    mem.store_i32(m2_rv, 2)
    let ok2: i32 = bvh.bvh_build_ex(bvh2, 0, 0, sh2, 3, 0, 0, 0, 0, texs)
    p6_check(ok2 == 1)
    let pr2: usize = mem.load_usize(bvh2 + layout.PBRT_BVH_PRIMS)
    p6_check(pr2 != 0)
    let romx1: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.5 as f32, 5.0 as f32)
    let hmx1: i32 = bvh.bvh_intersect(bvh2, romx1, rd_z, 100.0 as f32, si)
    let mx1_t: f32 = mem.load_f32(si_tp)
    let mx1_m: i32 = mem.load_i32(si_mp)
    let k_mx1h: bool = hmx1 == 1
    let k_mx1t: bool = p6_near(mx1_t, 5.0 as f32, 0.001 as f32)
    let k_mx1m: bool = mx1_m == 88
    let spmx1a: i32 = bvh.bvh_intersect_p(bvh2, romx1, rd_z, 4.875 as f32)
    let spmx1b: i32 = bvh.bvh_intersect_p(bvh2, romx1, rd_z, 5.5 as f32)
    let k_spmx1a: bool = spmx1a == 0
    let k_spmx1b: bool = spmx1b == 1
    p6_check(k_mx1h)
    p6_check(k_mx1t)
    p6_check(k_mx1m)
    p6_check(k_spmx1a)
    p6_check(k_spmx1b)
    let hmx2: i32 = bvh.bvh_intersect(bvh2, ro1, rd_z, 100.0 as f32, si)
    let mx2_t: f32 = mem.load_f32(si_tp)
    let mx2_m: i32 = mem.load_i32(si_mp)
    let k_mx2h: bool = hmx2 == 1
    let k_mx2t: bool = p6_near(mx2_t, 4.75 as f32, 0.001 as f32)
    let k_mx2m: bool = mx2_m == 77
    p6_check(k_mx2h)
    p6_check(k_mx2t)
    p6_check(k_mx2m)
    bvh.bvh_free(bvh2)
    p6_end()
}

// An asymmetric five-spoke fan with a noncyclic face order. Compare v4
// bits for the center, boundary and edge vertices from both refinements.
fn t_p6_loop_order() {
    p6_begin(mem.literal("phase6/loopsubdiv_order"))
    let file = mem.literal("build/test_p6_loop_order.pbrt")
    p6_check(scene_files.write_text(file, mem.literal("WorldBegin\nShape \"loopsubdiv\" \"integer levels\" 2\n    \"point3 P\" [0.125 0 0.25  1.25 0 -0.375  0.5 1 0.625  -0.875 0.75 0.125  -0.5 -0.625 0.25  0.375 -0.875 0.375]\n    \"integer indices\" [3 4 0  0 2 3  1 2 0  4 5 0  0 5 1]\n")) != 0)
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let ready = parser.parse_scene_file(file, sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES) == 1
    p6_check(ready)
    if ready {
        let mesh = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let p = mem.load_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS)
        let n = mem.load_usize(mesh + layout.PBRT_TRI_MESH_NORMALS)
        let valid = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS) == 51 && mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS) == 80 && p != 0 && n != 0
        p6_check(valid)
        if valid {
            p6_check(codec.read_vec3f(p).y == mem.f32_from_bits(0x3CCCCCCC))
            p6_check(codec.read_vec3f(p + 1 as usize * layout.VEC3F_SIZE).y == mem.f32_from_bits(0x3CACCCCE))
            p6_check(codec.read_vec3f(p + 7 as usize * layout.VEC3F_SIZE).y == mem.f32_from_bits(0xBE691111))
            p6_check(codec.read_vec3f(p + 17 as usize * layout.VEC3F_SIZE).z == mem.f32_from_bits(0x3E645DDD))
            p6_check(codec.read_vec3f(n).x == mem.f32_from_bits(0x3E0CAAE7))
            p6_check(codec.read_vec3f(n + 6 as usize * layout.VEC3F_SIZE).y == mem.f32_from_bits(0x3C86A09D))
            p6_check(codec.read_vec3f(n + 7 as usize * layout.VEC3F_SIZE).x == mem.f32_from_bits(0xBB7EB579))
            p6_check(codec.read_vec3f(n + 17 as usize * layout.VEC3F_SIZE).y == mem.f32_from_bits(0xBD09C82C))
        }
    }
    scene.scene_free(sc)
    p6_end()
}

fn patch_map_sample(ctx: usize) -> rec.Vec2f {
    return rec.Vec2f { x: 0.5, y: 0.75 }
}

// Connect an isotropic medium vertex to the first square at (0.75, 0.75).
// With a delta camera and one candidate, the only competing density is the
// phase function. The sampled cell gives 2 per steradian, not 1 at (0, 0).
fn check_patch_connection(sc: usize, light: usize) {
    let cam = mem.stack(416, 32) // 2 * BDPT_VERTEX_SIZE
    let le = mem.stack(layout.BDPT_VERTEX_SIZE, 32)
    let ls = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 16)
    let raster = mem.stack(layout.VEC2F_SIZE, 8)
    let has_raster = mem.stack(4, 4)
    mem.fill(cam, 0, 2 * layout.BDPT_VERTEX_SIZE)
    mem.fill(le, 0, layout.BDPT_VERTEX_SIZE)
    mem.fill(ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE)
    mem.store_i32(ls + layout.PBRT_LIGHT_SAMPLER_N_LIGHTS, 1)
    mem.store_i32(cam + layout.BDPT_VERTEX_DELTA, 1)
    codec.write_vec3f(cam + layout.BDPT_VERTEX_POSITION, linalg_shims.vec3_make(1.5, 1.5, 3.0))
    let vertex = cam + layout.BDPT_VERTEX_SIZE
    mem.store_i32(vertex, 3)
    codec.write_f32x4(vertex + layout.BDPT_VERTEX_BETA, rec.F32x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    mem.store_f32(vertex + layout.BDPT_VERTEX_PDF_FORWARD, 1.0)
    codec.write_vec3f(vertex + layout.BDPT_VERTEX_WO, linalg_shims.vec3_make(0.0, 0.0, 1.0))
    let ref = linalg_shims.vec3_make(1.5, 1.5, 2.0)
    codec.write_vec3f(vertex + layout.BDPT_VERTEX_POSITION, ref)

    // The cached hit lies in an empty cell. Wavefront must intersect the
    // query ray again and use its UV, or return zero if it missed the patch.
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let shape = mem.load_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION)
    let wi = linalg_shims.vec3_make(0.0, 0.0, -1.0)
    let cached = linalg_shims.vec3_make(0.5, 1.5, 2.0)
    let outside = linalg_shims.vec3_make(2.5, 1.5, 2.0)
    p6_check(shapes.shape_intersect(shape, -1, cached, wi, 4.0, si) != 0)
    p6_check(wavefront.area_pdf(light, 0, si, ref, rec.zero_vec3f(), ref, wi) == 2.0)
    p6_check(wavefront.area_pdf(light, 0, si, outside, rec.zero_vec3f(), outside, wi) == 0.0)

    let lams = rec.F32x4 { x: 500.0, y: 500.0, z: 500.0, w: 500.0 }
    let draw = lights.path_sample_li(light, 0, ref, rec.zero_vec3f(), patch_map_sample(0), 0.5, lams)
    let actual = bdpt.bdpt_connect_ex(sc, ls, lams, le, cam, 1, 2, 0, mem.function(mis_unit_sample), mem.function(patch_map_sample), raster, has_raster, 0)
    let b: f32 = 0.25 as f32 / 3.14159265358979323846 as f32
    let expected = draw.radiance.x * b / (2.0 as f32 + b)
    p6_check(expected > 0.0 && p6_near(actual.x, expected, expected * 3.814697265625e-6))
}

// A square and a trapezoid share a map. The upper left texel has no
// weight, the upper right twice the mean. PFM stores the bottom row first.
fn t_p6_patch_map() {
    p6_begin(mem.literal("phase6/patch_emission_map"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let les = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let pp = mem.stack(8, 8)
    let pd = mem.stack(8, 8)
    let file = mem.literal("build/test_p6_patch.pbrt")
    let map_path = mem.literal("build/test_p6_patch.pfm")
    let buf = mem.stack(60, 4)
    mem.fill(buf, 0, 60)
    mem.copy(buf, mem.literal("PF\n2 2\n-1.0\n"), 12)
    // Average signed values before taking the absolute weight.
    mem.store_f32(buf + 12, -3.0)
    mem.store_f32(buf + 16, 3.0)
    mem.store_f32(buf + 20, 3.0)
    mem.store_f32(buf + 32, 3.0)
    mem.store_f32(buf + 52, 6.0)
    p6_check(image_io.write_entire_file(map_path, buf, 60) != 0)
    // The independent light image is a single white texel.
    mem.copy(buf, mem.literal("PF\n1 1\n-1.0\n"), 12)
    mem.store_f32(buf + 12, 1.0)
    mem.store_f32(buf + 16, 1.0)
    mem.store_f32(buf + 20, 1.0)
    p6_check(image_io.write_entire_file(mem.literal("build/test_p6_patch_lamp.pfm"), buf, 24) != 0)
    p6_check(scene_files.write_text(file, mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"test_p6_patch_lamp.pfm\"\nShape \"bilinearmesh\" \"point3 P\" [0 0 0 2 0 0 0 2 0 2 2 0 4 0 0 6 2 0] \"integer indices\" [0 1 2 3 1 4 3 5] \"string emissionfilename\" \"test_p6_patch.pfm\"\nTranslate 10 0 0\nShape \"bilinearmesh\" \"point3 P\" [0 0 0 2 0 0 0 2 0 2 2 0] \"point2 uv\" [0 0 2 0 0 2 2 2] \"string emissionfilename\" \"never_open.pfm\"\nTranslate 10 0 0\nShape \"bilinearmesh\" \"point3 P\" [0 0 0 2 0 0 0 2 0 2 2 0] \"string emissionfilename\" \"\"\nAttributeEnd\n")) != 0)
    scene.scene_init(sc)
    let parsed = parser.parse_scene_file(file, sc)
    let ready = parsed != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES) == 4 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 4 && scene.scene_finalize(sc) != 0
    p6_check(ready)
    if ready {
        let first = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
        let b0 = mem.load_usize(first + layout.PBRT_SHAPE_EXTRA)
        let b1 = mem.load_usize(first + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA)
        let b2 = mem.load_usize(first + 2 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA)
        let b3 = mem.load_usize(first + 3 as usize * layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_EXTRA)
        let dist = mem.load_usize(b0 + layout.BILINEAR_PATCH_DATA_DISTRIBUTION)
        p6_check(dist != 0 && dist == mem.load_usize(b1 + layout.BILINEAR_PATCH_DATA_DISTRIBUTION))
        p6_check(mem.load_i32(first + layout.PBRT_SHAPE_P0) == 0)
        p6_check(mem.load_i32(b2 + layout.BILINEAR_PATCH_DATA_HAS_UV) == 1 && mem.load_usize(b2 + layout.BILINEAR_PATCH_DATA_DISTRIBUTION) == 0)
        p6_check(mem.load_usize(b3 + layout.BILINEAR_PATCH_DATA_DISTRIBUTION) == 0)
        let emitters = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        check_patch_connection(sc, emitters)
        let lamp = mem.load_usize(emitters + layout.PBRT_LIGHT_AUX)
        p6_check(lamp != 0 && mem.load_i32(lamp + layout.PBRT_IMAGE_WIDTH) == 1)
        let plain = emitters + 3 as usize * layout.PBRT_LIGHT_SIZE
        p6_check(lights.area_pdf(plain, rec.Vec2f { x: 0.25, y: 0.75 }) == 0.25)
        p6_check(lights.area_pdf(emitters, rec.Vec2f { x: 0.25, y: 0.75 }) == 0.0)
        p6_check(lights.area_pdf(emitters, rec.Vec2f { x: 0.25, y: 0.25 }) == 0.25)
        let swl = spectrum.swl_sample_visible(0.5)
        let u = rec.Vec2f { x: 0.5, y: 0.75 }
        let mid = rec.Vec2f { x: 0.5, y: 0.5 }
        var i: i32 = 0
        while i < 2 {
            let light = emitters + i as usize * layout.PBRT_LIGHT_SIZE
            let x: f32 = if i == 0 { 1.5 } else { 4.625 }
            let jac: f32 = if i == 0 { 4.0 } else { 7.0 }
            let expected: f32 = 2.0 as f32 / jac
            let drawn = bdpt.light_sample_le(light, 0, u, mid, 0.0, swl.lambda, les)
            p6_check(drawn != 0)
            if drawn != 0 {
                let uv = codec.read_vec2f(les + layout.LIGHT_LE_SAMPLE_UV)
                let point = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POINT)
                let normal = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_NORMAL)
                let direction = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_DIRECTION)
                p6_check(uv.x == 0.75 && uv.y == 0.75 && point.x == x && point.y == 1.5)
                p6_check(mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF) == expected)
                bdpt.light_pdf_le(light, point, normal, direction, 1, pp, pd, uv)
                p6_check(mem.load_f32(pp) == expected)
                p6_check(mem.load_f32(pd) > 0.0 && mem.load_f32(pd) == mem.load_f32(les + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF))
                let eye = rec.Vec3f { x, y: 1.5, z: 2.0 }
                let ns = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
                let incident = lights.path_sample_li(light, 0, eye, ns, u, 0.0, swl.lambda)
                p6_check(incident.valid != 0 && incident.point.x == x && incident.point.y == 1.5)
                p6_check(incident.pdf == expected * 4.0)
                let reverse = lights.path_area_pdf(light, 0, 0, eye, ns, point, normal, ns, uv)
                p6_check(reverse == incident.pdf)
            }
            i = i + 1
        }
    }
    scene.scene_free(sc)
    // Missing files and corrupt maps with discarded short UV arrays must fail.
    p6_check(scene_files.write_text(file, mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\nShape \"bilinearmesh\" \"point3 P\" [0 0 0 2 0 0 0 2 0 2 2 0] \"string emissionfilename\" \"test_p6_missing_map.pfm\"\n")) != 0)
    scene.scene_init(sc)
    p6_check(parser.parse_scene_file(file, sc) == 0)
    scene.scene_free(sc)
    p6_check(scene_files.write_text(map_path, mem.literal("not a PFM")) != 0)
    p6_check(scene_files.write_text(file, mem.literal("Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\nWorldBegin\n  Shape \"bilinearmesh\" \"point3 P\" [0 0 0 2 0 0 0 2 0 2 2 0] \"point2 uv\" [0 0 1 0] \"string emissionfilename\" \"test_p6_patch.pfm\"\n")) != 0)
    scene.scene_init(sc)
    p6_check(parser.parse_scene_file(file, sc) == 0)
    scene.scene_free(sc)
    p6_end()
}

pub fn test_phase6_all() {
    rgb2spec_init.colorspace_init_builtins()
    t_p6_half()
    t_p6_io()
    t_p6_accel()
    t_p6_shapes()
    t_p6_loop_order()
    t_p6_patch_map()
    t_p6_mats()
    t_p6_image_scale()
    t_p6_image_invert()
    t_p6_tex()
    t_p6_patterns()
    t_p6_named_padding()
    t_p6_custom_spectra()
    t_p6_cloud_density()
    t_p6_material_spectra()
    t_p6_rough_glass()
    t_p6_transmission()
    t_p6_cam_lights()
    t_p6_nvdb_med()
    t_p6_disp_fmt()
    t_p6_multiple_inputs()
    t_p6_color_space_recovery()
    t_p6_rgb_spaces()
    t_p6_camera_motion()
    t_p6_medium_emission()
    t_p6_light_scale()
    t_p6_portal_spectra()
    t_p6_subsurface_scale()
    t_p6_portal_illuminance()
    t_p6_portal_lines()
    t_p6_blackbody_emission()
    t_p6_e2e()
    t_p6_hot_blp()
}

// The visible [1/2,3/4] x [1/4,3/4] window contains only the dim column.
// Its density is 8 even when the hidden column is 2^26 times brighter.
fn check_dim_portal() {
    let data_value = mem.stack(layout.PORTAL_SIZE, 8)
    let quad = mem.stack(48, 8)
    let rgb = mem.stack(64, 16)
    let sat = mem.stack(72, 8)
    mem.fill(sat, 0, 72 as usize)
    mem.store_f64(sat + 32, 67108864.0)
    mem.store_f64(sat + 40, 67108865.0)
    mem.store_f64(sat + 56, 134217728.0)
    mem.store_f64(sat + 64, 134217730.0)
    let bright = rec.F32x4 { x: 1.0, y: 1.0, z: 1.0, w: 67108864.0 }
    let dim = rec.F32x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }
    codec.write_f32x4(rgb, bright)
    codec.write_f32x4(rgb + 16, dim)
    codec.write_f32x4(rgb + 32, bright)
    codec.write_f32x4(rgb + 48, dim)
    let frame = codec.read_portal(fixtures.unit_portal()).frame
    codec.write_portal(data_value, rec.Portal { resolution: 2, frame, rgb, summed_area_table: sat })
    codec.write_vec3f(quad, rec.Vec3f { x: 0.0, y: -1.0, z: 1.0 })
    codec.write_vec3f(quad + layout.VEC3F_SIZE, rec.Vec3f { x: 1.0, y: -1.0, z: 1.0 })
    codec.write_vec3f(quad + 2 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: 1.0, y: 1.0, z: 1.0 })
    codec.write_vec3f(quad + 3 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: 0.0, y: 1.0, z: 1.0 })
    let s = portal.portal_query(data_value, quad, rec.zero_vec3f(), rec.Vec2f { x: 0.5, y: 0.5 }, rec.zero_vec3f(), true, false)
    p6_check(p6_near(s.direction.x, 0.38268343 as f32, 2.0e-6 as f32))
    p6_check(p6_near(s.pdf, 0.87735407 as f32, 2.0e-6 as f32))
    // Preserve the supplied incident direction, including its rounding.
    let w = rec.Vec3f { x: 0.0, y: 0.0, z: 0.9999997615814208984375 }
    let q = portal.portal_query(data_value, quad, rec.zero_vec3f(), rec.zero_vec2f(), w, false, false)
    let pi: f32 = 3.1415927 as f32
    let jac = (pi * pi) * w.z
    p6_check(q.pdf == 8.0 as f32 / jac)
}

fn mis_unit_sample(ctx: usize) -> f32 {
    return 0.5
}

fn mis_edge_sample(ctx: usize) -> rec.Vec2f {
    return rec.Vec2f { x: 0.0, y: 0.3125 }
}

// This endpoint used to lose all its direct sampling probability on a
// direction-to-UV round trip. The selected proposal must survive unchanged.
fn check_sampled_portal(sc: usize, ls: usize, light: usize, cam: usize, le: usize, h: f32, b: f32, eps: f32) {
    let image_data = mem.stack(layout.PBRT_IMAGE_SIZE, 16)
    let raster = mem.stack(layout.VEC2F_SIZE, 8)
    let has_raster = mem.stack(4, 4)
    mem.fill(image_data, 0, layout.PBRT_IMAGE_SIZE)
    mem.store_usize(light + layout.PBRT_LIGHT_AUX, image_data)
    mem.store_f32(light + layout.PBRT_LIGHT_SCALE, 1.0)
    mem.store_f32(light + layout.PBRT_LIGHT_P0, 1.0)
    let ref = linalg_shims.vec3_make(0.0, -1.0, -0.5)
    let x = cam + layout.BDPT_VERTEX_SIZE
    codec.write_vec3f(x + layout.BDPT_VERTEX_POSITION, ref)
    codec.write_f32x4(x + layout.BDPT_VERTEX_BETA, rec.F32x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 })
    let lams = rec.F32x4 { x: 500.0, y: 500.0, z: 500.0, w: 500.0 }
    let draw = lights.portal_sample(light, ref, mis_edge_sample(0), lams, false)
    let d = draw.pdf
    let wi = linalg_shims.vec3_normalize(linalg_shims.vec3_sub(draw.point, ref))
    let e = lights.light_infinite_origin_pdf(light, rec.zero_vec3f(), wi)
    let actual = bdpt.bdpt_connect_ex(sc, ls, lams, le, cam, 1, 2, 0, mem.function(mis_unit_sample), mem.function(mis_edge_sample), raster, has_raster, 0)
    let expected = draw.radiance.x * b / (d + b + e * h)
    p6_check(d > 0.0 && e > 0.0 && expected > 0.0)
    p6_check(p6_near(actual.x, expected, eps))
}

// Camera, two isotropic medium vertices Y and X, then an escaped ray.
// All squared distances are one except |camera - Y|^2 = 1/4. Compare all
// four MIS strategies to their independent path densities, including the
// endpoint outside the window (D=0) and a second, uniform environment light.
fn check_portal_mis(portal_light: usize, centered: bool, mixed: bool) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let ls = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 16)
    let lights_data = mem.stack(576, 32) // 2 * PBRT_LIGHT_SIZE
    let ids = mem.stack(8, 4)
    let cam = mem.stack(1456, 32) // 7 * BDPT_VERTEX_SIZE
    let sz = layout.BDPT_VERTEX_SIZE
    mem.fill(sc, 0, layout.PBRT_SCENE_SIZE)
    mem.fill(ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE)
    mem.copy(lights_data, portal_light, layout.PBRT_LIGHT_SIZE)
    mem.fill(lights_data + layout.PBRT_LIGHT_SIZE, 0, layout.PBRT_LIGHT_SIZE)
    mem.store_i32(lights_data + layout.PBRT_LIGHT_SIZE, 4)
    mem.store_i32(ids, 0)
    mem.store_i32(ids + 4, 1)
    let count: i32 = if mixed { 2 } else { 1 }
    mem.store_usize(sc + layout.PBRT_SCENE_LIGHTS, lights_data)
    mem.store_i32(sc + layout.PBRT_SCENE_N_LIGHTS, count)
    mem.store_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS, ids)
    mem.store_i32(sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS, count)
    mem.store_i32(ls + layout.PBRT_LIGHT_SAMPLER_N_LIGHTS, count)
    let pi: f32 = 3.14159265358979323846
    let h: f32 = 1.0 as f32 / pi
    let b: f32 = 0.25 as f32 / pi
    let emission: f32 = 1.0 as f32 / (pi * pi)
    let direct: f32 = if centered { 4.0 as f32 * emission } else { 0.0 as f32 }
    let e: f32 = if mixed { 0.5 as f32 * (emission + b) } else { emission }
    let d: f32 = if mixed { 0.5 as f32 * (direct + b) } else { direct }
    let k: f32 = 2.0
    let z = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let cy = cam + sz
    let cx = cy + sz
    let ce = cx + sz
    let le = ce + sz
    let lx = le + sz
    let ly = lx + sz
    mem.fill(cam, 0, 7 * sz)
    codec.write_vec3f(cam + layout.BDPT_VERTEX_POSITION, linalg_shims.vec3_make(0.0, 0.0, 0.5))
    mem.store_i32(cy, 3)
    codec.write_vec3f(cy + layout.BDPT_VERTEX_POSITION, z)
    mem.store_f32(cy + layout.BDPT_VERTEX_PDF_FORWARD, 1.0)
    mem.store_f32(cy + layout.BDPT_VERTEX_PDF_REVERSE, b)
    mem.store_i32(cx, 3)
    codec.write_vec3f(cx + layout.BDPT_VERTEX_WO, z)
    mem.store_f32(cx + layout.BDPT_VERTEX_PDF_FORWARD, b)
    mem.store_i32(ce, 1)
    codec.write_vec3f(ce + layout.BDPT_VERTEX_POSITION, z)
    codec.write_vec3f(ce + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, linalg_shims.vec3_neg(z))
    mem.store_i32(ce + layout.BDPT_VERTEX_LIGHT_ID, -2)
    mem.store_i32(ce + layout.BDPT_VERTEX_IS_INFINITE, 1)
    mem.store_f32(ce + layout.BDPT_VERTEX_PDF_FORWARD, b)
    mem.copy(le, ce, sz)
    mem.store_i32(le + layout.BDPT_VERTEX_LIGHT_ID, count - 1)
    mem.store_f32(le + layout.BDPT_VERTEX_PDF_FORWARD, e)
    mem.store_f32(le + layout.BDPT_VERTEX_PDF_REVERSE, b)
    mem.copy(lx, cx, sz)
    mem.store_f32(lx + layout.BDPT_VERTEX_PDF_FORWARD, h)
    mem.copy(ly, cy, sz)
    mem.store_f32(ly + layout.BDPT_VERTEX_PDF_FORWARD, b)
    let lams = rec.zero_f32x4()
    let w0 = bdpt.bdpt_mis_weight(sc, ls, le, cam, 0, 0, 4, lams, k, 0.0, -1.0)
    let w1 = bdpt.bdpt_mis_weight(sc, ls, le, cam, le, 1, 3, lams, k, 0.0, d)
    let w2 = bdpt.bdpt_mis_weight(sc, ls, le, cam, 0, 2, 2, lams, k, 0.0, -1.0)
    let w3 = bdpt.bdpt_mis_weight(sc, ls, le, cam, cam, 3, 1, lams, k, 0.25, -1.0)
    let p0 = b * b
    let p1 = d * b
    let p2 = e * h
    let p3 = p2 * b / k
    let total = p0 + p1 + p2 + p3
    let eps: f32 = 9.5367431640625e-7
    p6_check(p6_near(w0, p0 / total, eps))
    p6_check(p6_near(w1, p1 / total, eps))
    p6_check(p6_near(w2, p2 / total, eps))
    p6_check(p6_near(w3, p3 / total, eps))
    p6_check(p6_near(w0 + w1 + w2 + w3, 1.0 as f32, eps))
    p6_check(mem.load_f32(le + layout.BDPT_VERTEX_PDF_REVERSE) == b)
    p6_check(mem.load_f32(ce + layout.BDPT_VERTEX_PDF_REVERSE) == 0.0)
    // D > 0 remains possible even when E/D underflows. With E = 1/max
    // the ratio b/E is finite, isolating the vanishing correction.
    let large = mem.f32_from_bits(0x7f7fffff)
    mem.store_f32(le + layout.BDPT_VERTEX_PDF_FORWARD, 1.0 as f32 / large)
    let bright = bdpt.bdpt_mis_weight(sc, ls, le, cam, le, 1, 3, lams, k, 0.0, large)
    p6_check(bright == 1.0)
    mem.store_f32(le + layout.BDPT_VERTEX_PDF_FORWARD, e)
    if !centered && !mixed {
        // Here D=0. A delta neighbor excludes both other alternatives.
        // The first ri overflows, so adding ri * 0 would produce NaN.
        mem.store_f32(ce + layout.BDPT_VERTEX_PDF_FORWARD, mem.f32_from_bits(1))
        mem.store_i32(cy + layout.BDPT_VERTEX_DELTA, 1)
        let only = bdpt.bdpt_mis_weight(sc, ls, le, cam, 0, 0, 4, lams, k, 0.0, -1.0)
        p6_check(only == 1.0)
    }
    if centered && !mixed {
        check_sampled_portal(sc, ls, lights_data, cam, le, h, b, eps)
    }
}

// A centered disk sample with a power-of-two radius crosses the origin
// exactly. Test both edges and misses by one width, with and without rotation.
fn check_distant_portal(light: usize, les: usize, lams: rec.F32x4) {
    let data_value = mem.stack(layout.PORTAL_SIZE, 8)
    let quad = mem.stack(48, 8) // 4 * VEC3F_SIZE
    let unit = codec.read_portal(fixtures.unit_portal())
    let axis_x = linalg_shims.vec3_normalize(linalg_shims.vec3_make(3.0, 4.0, 0.0))
    let axis_y = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let tilted = rec.Frame { x: axis_x, y: axis_y, z: linalg_shims.vec3_cross(axis_x, axis_y) }
    let large = 128.0 as f32 / (ffi.lml_next_float_up(1.0) - 1.0 as f32)
    let mid = rec.Vec2f { x: 0.5, y: 0.5 }
    let u = rec.Vec2f { x: 0.625, y: 0.5 }
    codec.write_vec3f(light + layout.PBRT_LIGHT_SCENE_CENTER, rec.zero_vec3f())
    mem.store_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION, data_value)
    mem.store_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, quad)
    var i: i32 = 0
    while i < 16 {
        let radius = if i < 8 { 1.0 as f32 } else { large }
        let rotated = (i & 4) != 0
        let frame = if rotated { tilted } else { unit.frame }
        codec.write_portal(data_value, rec.Portal { resolution: 1, frame, rgb: unit.rgb, summed_area_table: unit.summed_area_table })
        mem.store_f32(light + layout.PBRT_LIGHT_P0, radius)
        let h = radius / large
        let side = (i & 3) - 2
        let lo = side as f32 * h
        let hi = lo + h
        var j: usize = 0
        while j < 4 {
            let x = if j < 2 { lo } else { hi }
            let y = if j == 1 || j == 2 { h } else { -h }
            let p = if rotated { linalg_shims.vec3_make(3.0 * x, 4.0 * x, y) } else { linalg_shims.vec3_make(x, y, 0.0) }
            codec.write_vec3f(quad + j * layout.VEC3F_SIZE, p)
            j = j + 1
        }
        let drawn = bdpt.light_sample_le(light, 0, u, mid, 0.0, lams, les)
        p6_check(drawn != 0)
        let origin = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POINT)
        let d = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_DIRECTION)
        let hit = linalg_shims.vec3_add(origin, linalg_shims.vec3_scale(d, radius))
        p6_check(hit.x == 0.0 && hit.y == 0.0 && hit.z == 0.0)
        p6_check(mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF) > 0.0)
        p6_check(mem.load_f32(les + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF) > 0.0)
        let black = spectrum.spec_is_black(codec.read_f32x4(les))
        p6_check((black == 0) == (lo <= 0.0 && hi >= 0.0))
        i = i + 1
    }
}

fn t_p6_portal_lines() {
    p6_begin(mem.literal("phase6/portal_emission_lines"))
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let les = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let pp = mem.stack(8, 8)
    let pd = mem.stack(8, 8)
    mem.fill(light, 0, layout.PBRT_LIGHT_SIZE)
    mem.fill(img, 0, layout.PBRT_IMAGE_SIZE)
    mem.store_i32(light, 8)
    mem.store_f32(light + layout.PBRT_LIGHT_SCALE, 1.0)
    mem.store_f32(light + layout.PBRT_LIGHT_P0, 0.5)
    mem.store_usize(light + layout.PBRT_LIGHT_AUX, img)
    mem.store_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION, fixtures.unit_portal())
    mem.store_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, fixtures.clipped_quad())
    let swl = spectrum.swl_sample_visible(0.5)
    let mid = rec.Vec2f { x: 0.5, y: 0.5 }
    let outside = ffi.lml_next_float_up(1.0)
    let inside = ffi.lml_next_float_down(1.0)
    // A ray starting at z=0.5 crosses the z=1 aperture at negative t.
    // Test its corner, then move just one axis one ULP beyond the edge.
    var i: i32 = 0
    while i < 3 {
        let x = if i == 1 { outside } else { 1.0 as f32 }
        let y = if i == 2 { -outside } else { -1.0 as f32 }
        codec.write_vec3f(light + layout.PBRT_LIGHT_SCENE_CENTER, linalg_shims.vec3_make(x, y, 0.0))
        let drawn = bdpt.light_sample_le(light, 0, mid, mid, 0.0, swl.lambda, les)
        p6_check(drawn != 0)
        let p = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_POINT)
        let d = codec.read_vec3f(les + layout.LIGHT_LE_SAMPLE_DIRECTION)
        let black = spectrum.spec_is_black(codec.read_f32x4(les))
        p6_check((black == 0) == (i == 0))
        p6_check(p.x == x && p.y == y && p.z == 0.5 && d.z == -1.0)
        bdpt.light_pdf_le(light, p, rec.zero_vec3f(), d, 0, pp, pd, rec.zero_vec2f())
        p6_check(mem.load_f32(pp) > 0.0 && mem.load_f32(pp) == mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF))
        p6_check(mem.load_f32(pd) > 0.0 && mem.load_f32(pd) == mem.load_f32(les + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF))
        i = i + 1
    }
    p6_check(!portal.accepts_first_scatter(light, linalg_shims.vec3_make(0.0, 0.0, 1.0)))
    p6_check(portal.accepts_first_scatter(light, linalg_shims.vec3_make(0.0, 0.0, inside)))
    check_distant_portal(light, les, swl.lambda)
    p6_end()
}

fn check_portal_emission() {
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let quad = mem.stack(48, 16)
    mem.fill(light, 0, layout.PBRT_LIGHT_SIZE)
    mem.store_i32(light, 8)
    mem.store_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION, fixtures.unit_portal())
    mem.store_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, quad)
    let zero = rec.zero_vec3f()
    let center = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    let miss = linalg_shims.vec3_normalize(linalg_shims.vec3_make(2.0, 0.0, 1.0))
    let pi: f32 = 3.14159265358979323846
    let pi2 = pi * pi
    var x: f32 = 0.0
    loop {
        let pos = linalg_shims.vec3_make(x, 0.0, 0.0)
        var i: usize = 0
        while i < 4 {
            let offset = i * layout.VEC3F_SIZE
            let v = codec.read_vec3f(fixtures.clipped_quad() + offset)
            codec.write_vec3f(quad + offset, linalg_shims.vec3_add(v, pos))
            i = i + 1
        }
        // The frontal window covers 1/4 of the map. Translating the portal
        // away from the origin does not change the emission distribution.
        let direct = lights.light_pdf_li(light, pos, zero, zero, center, 0, rec.zero_vec2f())
        let outside = lights.light_pdf_li(light, pos, zero, zero, miss, 0, rec.zero_vec2f())
        let emitted = lights.portal_emission_pdf(light, miss)
        p6_check(direct == 4.0 as f32 / pi2)
        p6_check(outside == 0.0)
        p6_check(lights.light_infinite_origin_pdf(light, zero, center) == 1.0 as f32 / pi2)
        p6_check(emitted > 0.0)
        p6_check(lights.light_infinite_origin_pdf(light, zero, miss) == emitted)
        check_portal_mis(light, x == 0.0, false)
        check_portal_mis(light, x == 0.0, true)
        if x != 0.0 {
            break
        }
        x = 8.0
    }
}

fn check_clipped_portal() {
    let s: rec.PortalSample = portal.portal_query(fixtures.unit_portal(), fixtures.clipped_quad(), rec.zero_vec3f(), rec.Vec2f { x: 0.8100371 as f32, y: 0.79140586 as f32 }, rec.zero_vec3f(), true, false)
    let w: rec.Vec3f = s.direction
    let pdf: f32 = s.pdf
    let q: rec.PortalSample = portal.portal_query(fixtures.unit_portal(), fixtures.clipped_quad(), rec.zero_vec3f(), rec.zero_vec2f(), w, false, false)
    let x_ok: bool = p6_near(w.x, 0.42908075 as f32, 5.9604645e-8 as f32)
    let y_ok: bool = p6_near(w.y, 0.39917249 as f32, 5.9604645e-8 as f32)
    let z_ok: bool = p6_near(w.z, 0.8102784 as f32, 5.9604645e-8 as f32)
    let pdf_ok: bool = p6_near(pdf, 0.47878647 as f32, 9.536743e-7 as f32)
    let agree: bool = p6_near(q.pdf, pdf, 9.536743e-7 as f32)
    p6_check(x_ok)
    p6_check(y_ok)
    p6_check(z_ok)
    p6_check(pdf_ok)
    p6_check(agree)
}

// Check the pdf after projection, including the normalization used by Le.
fn portal_round_trip(data_value: usize, quad: usize, p: rec.Vec3f, u: rec.Vec2f, emitted: bool) -> rec.PortalSample {
    let s = portal.portal_query(data_value, quad, p, u, rec.zero_vec3f(), true, emitted)
    let q = portal.portal_query(data_value, quad, p, rec.zero_vec2f(), s.direction, false, emitted)
    p6_check(s.pdf > 0.0 && q.pdf > 0.0)
    p6_check(p6_near(s.pdf, q.pdf, float_bits.gamma(16) * s.pdf))
    p6_check(s.radiance.x == q.radiance.x)
    if !emitted {
        let wi = linalg_shims.vec3_normalize(s.direction)
        let le = portal.portal_query(data_value, quad, p, rec.zero_vec2f(), wi, false, false)
        p6_check(s.radiance.x == le.radiance.x)
    }
    return s
}

// The only nonzero texel in the selected column is in row zero. A bright
// neighbor in row one must never contribute to its conditional CDF.
fn check_portal_neighbor(n: i32, column: i32, bright: f32, ux: f32) {
    let data_value = mem.stack(layout.PORTAL_SIZE, 8)
    let rgb = mem.stack(10000, 16)
    let sat = mem.stack(5408, 8)
    mem.fill(rgb, 0, 10000 as usize)
    codec.write_f32x4(rgb + column as usize * 16, rec.F32x4 { x: 1.0, y: 0.0, z: 0.0, w: 1.0 })
    codec.write_f32x4(rgb + (column + 1 + n) as usize * 16, rec.F32x4 { x: 0.0, y: bright, z: 0.0, w: bright })
    let stride = n + 1
    var i: i32 = 0
    while i < stride * stride {
        let x = i % stride
        let y = i / stride
        let first = if x > column && y > 0 { 1.0 as f64 } else { 0.0 as f64 }
        let second = if x > column + 1 && y > 1 { bright as f64 } else { 0.0 as f64 }
        mem.store_f64(sat + i as usize * 8, first + second)
        i = i + 1
    }
    let frame = codec.read_portal(fixtures.unit_portal()).frame
    codec.write_portal(data_value, rec.Portal { resolution: n, frame, rgb, summed_area_table: sat })
    let s = portal_round_trip(data_value, 0, rec.zero_vec3f(), rec.Vec2f { x: ux, y: 0.5 }, true)
    let pi: f32 = 3.14159265358979323846
    let angle = ffi.lml_atan2f(s.direction.y, s.direction.z)
    let y = (angle + pi * 0.5 as f32) / pi
    p6_check(s.radiance.x == 1.0 && s.radiance.y == 0.0)
    p6_check(p6_near(y, 0.5 as f32 / n as f32, float_bits.gamma(16)))
}

fn check_portal_neighbors() {
    // In FP32 1/3 rounds up. In FP64 (7/25)*25 rounds above seven.
    check_portal_neighbor(3, 0, 67108864.0, 0.0)
    check_portal_neighbor(25, 6, 2251799813685248.0, 2.220446049250313e-16)
}

// The high edge of one axis is a rounded k/n. Its next representable
// coordinate, however, really does include part of the bright neighbor.
fn portal_grid_quad(quad: usize, high: f32, vertical: bool) {
    let pi: f32 = 3.14159265358979323846
    let slope = ffi.lml_tanf(high * pi - pi * 0.5 as f32)
    let x = if vertical { 1.0 as f32 } else { slope }
    let y = if vertical { slope } else { 1.0 as f32 }
    codec.write_vec3f(quad, rec.Vec3f { x: -1.0, y: -1.0, z: 1.0 })
    codec.write_vec3f(quad + layout.VEC3F_SIZE, rec.Vec3f { x: -1.0, y, z: 1.0 })
    codec.write_vec3f(quad + 2 as usize * layout.VEC3F_SIZE, rec.Vec3f { x, y, z: 1.0 })
    codec.write_vec3f(quad + 3 as usize * layout.VEC3F_SIZE, rec.Vec3f { x, y: -1.0, z: 1.0 })
}

fn init_portal_grid(data_value: usize, rgb: usize, sat: usize, n: i32, k: i32, bright: f64, vertical: bool) {
    let stride = n + 1
    var i: i32 = 0
    while i < stride * stride {
        let x = i % stride
        let y = i / stride
        let axis = if vertical { y } else { x }
        let other = if vertical { x } else { y }
        let extra = if axis > k { (bright - 1.0) * (other as f64) } else { 0.0 as f64 }
        mem.store_f64(sat + i as usize * 8, ((x * y) as f64) + extra)
        if x < n && y < n {
            let weight = if axis == k { bright as f32 } else { 1.0 as f32 }
            let dst = rgb + (y * n + x) as usize * 16
            codec.write_f32x4(dst, rec.F32x4 { x: weight, y: 0.0, z: 0.0, w: weight })
        }
        i = i + 1
    }
    let frame = codec.read_portal(fixtures.unit_portal()).frame
    codec.write_portal(data_value, rec.Portal { resolution: n, frame, rgb, summed_area_table: sat })
}

// Slivers adjacent to an intense neighbor and a narrow window straddling
// two cells of weights 2 and 1. Exercise both marginal and conditional CDFs.
fn check_portal_strip(n: i32, vertical: bool, square: bool) {
    let data_value = mem.stack(layout.PORTAL_SIZE, 8)
    let quad = mem.stack(48, 16)
    let rgb = mem.stack(1600, 16)
    let sat = mem.stack(968, 8)
    let split = n == 10
    let k: i32 = if split { 8 } else { 0 }
    let bright = if split { 2.0 as f64 } else { 1099511627776.0 as f64 }
    init_portal_grid(data_value, rgb, sat, n, k, bright, vertical)
    let pi: f32 = 3.14159265358979323846
    let half = pi * 0.5 as f32
    let edge = ((k + 1) as f32) / (n as f32)
    let low = if split { ffi.lml_next_float_down(edge) } else { edge }
    let next = ffi.lml_next_float_up(edge)
    // The first FP32 step above 1/3 projects back to 1/3. In FP64 use
    // exactly one step, so multiplying both ends by three gives 1.
    let second = split || (n == 3 && next * 3.0 as f32 > 1.0)
    let high = if second { ffi.lml_next_float_up(next) } else { next }
    let a = ffi.lml_tanf(low * pi - half)
    let b = ffi.lml_tanf(high * pi - half)
    let x0 = if vertical && !square { -1.0 as f32 } else { a }
    let x1 = if vertical && !square { 1.0 as f32 } else { b }
    let y0 = if !vertical && !square { -1.0 as f32 } else { a }
    let y1 = if !vertical && !square { 1.0 as f32 } else { b }
    codec.write_vec3f(quad, rec.Vec3f { x: x0, y: y0, z: 1.0 })
    codec.write_vec3f(quad + layout.VEC3F_SIZE, rec.Vec3f { x: x0, y: y1, z: 1.0 })
    codec.write_vec3f(quad + 2 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: x1, y: y1, z: 1.0 })
    codec.write_vec3f(quad + 3 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: x1, y: y0, z: 1.0 })
    let uv = if vertical { rec.Vec2f { x: 0.5, y: 0.875 } } else { rec.Vec2f { x: 0.875, y: 0.5 } }
    let s = portal_round_trip(data_value, quad, rec.zero_vec3f(), uv, false)
    p6_check(s.radiance.x == 1.0)
    let w = s.direction
    let corner = linalg_shims.vec3_normalize(rec.Vec3f { x: a, y: -1.0, z: 1.0 })
    let left = (ffi.lml_atan2f(corner.x, corner.z) + half) / pi
    let width = high - edge
    let overlap = if split { (edge - left) * 2.0 as f32 } else { 0.0 as f32 }
    let other = if square { width } else { 0.5 as f32 }
    let expected = (width + overlap) * other
    p6_check(p6_near(s.pdf * expected * (pi * pi) * w.z, 1.0, float_bits.gamma(32)))
    // Identical corners make an empty window even at a cell boundary.
    codec.write_vec3f(quad + 2 as usize * layout.VEC3F_SIZE, codec.read_vec3f(quad))
    let empty = portal.portal_query(data_value, quad, rec.zero_vec3f(), uv, rec.zero_vec3f(), true, false)
    p6_check(empty.pdf == 0.0)
}

fn check_portal_strips() {
    check_portal_strip(2, false, false)
    check_portal_strip(2, true, false)
    check_portal_strip(2, false, true)
    check_portal_strip(3, false, false)
    check_portal_strip(3, true, false)
    check_portal_strip(10, false, false)
    check_portal_strip(10, true, false)
}

fn check_portal_grid(n: i32, k: i32, bright: f64, vertical: bool) {
    let data_value = mem.stack(layout.PORTAL_SIZE, 8)
    let quad = mem.stack(48, 16)
    let rgb = mem.stack(10000, 16)
    let sat = mem.stack(5408, 8)
    init_portal_grid(data_value, rgb, sat, n, k, bright, vertical)
    let pi: f32 = 3.14159265358979323846
    let high = (k as f32) / (n as f32)
    portal_grid_quad(quad, high, vertical)
    // [1/4,k/n] by [1/4,3/4] contains only unit-valued texels.
    let area = ((4 * k - n) as f32) / ((8 * n) as f32)
    let eps = float_bits.gamma(32)
    var u: f32 = 0.125
    while u < 1.0 {
        let uv = if vertical { rec.Vec2f { x: 0.5, y: u } } else { rec.Vec2f { x: u, y: 0.5 } }
        let s = portal_round_trip(data_value, quad, rec.zero_vec3f(), uv, false)
        let w = s.direction
        let axis = if vertical { w.y } else { w.x }
        let t = (ffi.lml_atan2f(axis, w.z) + pi * 0.5 as f32) / pi
        let expected = 0.25 as f32 + u * (high - 0.25 as f32)
        p6_check(p6_near(t, expected, eps))
        p6_check(p6_near(s.pdf * area * (pi * pi) * w.z, 1.0, eps))
        u = u + 0.375 as f32
    }
    if n == 25 {
        portal_grid_quad(quad, ffi.lml_next_float_up(high), vertical)
        let center = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let q = portal.portal_query(data_value, quad, rec.zero_vec3f(), rec.zero_vec2f(), center, false, false)
        p6_check(q.pdf > 0.0 && q.pdf * area * (pi * pi) < 0.9 as f32)
    }
}

fn check_portal_grid_edges() {
    check_portal_grid(3, 2, 67108864.0, false)
    check_portal_grid(3, 2, 67108864.0, true)
    check_portal_grid(25, 14, 2251799813685248.0, false)
    check_portal_grid(25, 14, 2251799813685248.0, true)
}

// One occupied texel tests both the marginal and conditional plateau.
// A dense 4x4 map also catches a rounded sample crossing into another
// nonzero column, where checking only pdf > 0 would miss the error.
fn check_portal_cells(n: i32, k: i32, dense: bool) {
    let data_value = mem.stack(layout.PORTAL_SIZE, 8)
    let rgb = mem.stack(7744, 16)
    let sat = mem.stack(4232, 8)
    let stride = n + 1
    var i: i32 = 0
    while i < stride * stride {
        let x = i % stride
        let y = i / stride
        let occupied: i32 = if x > k && y > k { 1 } else { 0 }
        let sum = if dense { (x + (x + 1) / 2) * y } else { occupied }
        mem.store_f64(sat + i as usize * 8, sum as f64)
        if x < n && y < n {
            let only: i32 = if x == k && y == k { 1 } else { 0 }
            let value = if dense { 2 - (x % 2) } else { only }
            let w = value as f32
            let dst = rgb + (y * n + x) as usize * 16
            codec.write_f32x4(dst, rec.F32x4 { x: w, y: 0.0, z: 0.0, w })
        }
        i = i + 1
    }
    let frame = codec.read_portal(fixtures.unit_portal()).frame
    codec.write_portal(data_value, rec.Portal { resolution: n, frame, rgb, summed_area_table: sat })
    let zero = rec.zero_vec3f()
    if dense {
        // Transition from weight two to weight one at CDF = 5/6.
        let edge = 5.0 as f32 / 6.0 as f32
        let left = rec.Vec2f { x: ffi.lml_next_float_down(edge), y: 0.5 }
        let right = rec.Vec2f { x: edge, y: 0.5 }
        let a = portal_round_trip(data_value, 0, zero, left, true)
        let b = portal_round_trip(data_value, 0, zero, right, true)
        p6_check(a.radiance.x == 2.0 && b.radiance.x == 1.0)
        return
    }
    let almost = ffi.lml_next_float_down(1.0)
    let a = portal_round_trip(data_value, 0, zero, rec.zero_vec2f(), true)
    let b = portal_round_trip(data_value, 0, zero, rec.Vec2f { x: almost, y: almost }, true)
    let c = portal_round_trip(data_value, 0, zero, rec.Vec2f { x: 1.0, y: 1.0 }, true)
    p6_check(a.radiance.x == 1.0 && b.radiance.x == 1.0 && c.radiance.x == 1.0)
}

fn check_portal_cell_support() {
    check_portal_cells(3, 0, false)
    check_portal_cells(3, 1, false)
    check_portal_cells(6, 5, false)
    check_portal_cells(22, 15, false)
    check_portal_cells(4, 0, true)
}

fn check_portal_corner(u: rec.Vec2f) {
    let s = portal_round_trip(fixtures.unit_portal(), 0, rec.zero_vec3f(), u, true)
    let w = s.direction
    p6_check(w.z > 0.0 && (w.x < 0.0) == (u.x == 0.0))
    if u.y != 0.5 {
        p6_check((w.y < 0.0) == (u.y == 0.0))
        p6_check(ffi.fabs_f32(w.x) == ffi.fabs_f32(w.y))
    }
}

// Clip a quarter-texel sliver next to a dark column. In the unbounded
// emission case use uniform weights and encode the column in red.
fn check_portal_columns(n: i32, k: i32, left: bool, emitted: bool) {
    let data_value = mem.stack(layout.PORTAL_SIZE, 8)
    let quad = mem.stack(48, 8)
    let rgb = mem.stack(8464, 16)
    let sat = mem.stack(4608, 8)
    var y: i32 = 0
    while y <= n {
        var x: i32 = 0
        while x <= n {
            let before = if x < k { x } else { k }
            let count = if emitted { x } else { if left { before } else { x - before } }
            let prefix = (y * (n + 1) + x) as usize
            mem.store_f64(sat + prefix * 8, (count * y) as f64)
            if x < n && y < n {
                let offset = (y * n + x) as usize
                let weight = if emitted || ((x < k) == left) { 1.0 as f32 } else { 0.0 as f32 }
                let red = (x + 1) as f32 * weight
                codec.write_f32x4(rgb + offset * 16, rec.F32x4 { x: red, y: 0.0, z: 0.0, w: weight })
            }
            x = x + 1
        }
        y = y + 1
    }
    let frame = codec.read_portal(fixtures.unit_portal()).frame
    codec.write_portal(data_value, rec.Portal { resolution: n, frame, rgb, summed_area_table: sat })
    let nf = n as f32
    let end = k as f32
    let lo = if left { end - 0.25 as f32 } else { end }
    let hi = if left { end } else { end + 0.25 as f32 }
    let pi: f32 = 3.14159265358979323846
    let a = ffi.lml_tanf((lo / nf) * pi - pi * 0.5 as f32)
    let b = ffi.lml_tanf((hi / nf) * pi - pi * 0.5 as f32)
    codec.write_vec3f(quad, rec.Vec3f { x: a, y: -1.0, z: 1.0 })
    codec.write_vec3f(quad + layout.VEC3F_SIZE, rec.Vec3f { x: a, y: 1.0, z: 1.0 })
    codec.write_vec3f(quad + 2 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: b, y: 1.0, z: 1.0 })
    codec.write_vec3f(quad + 3 as usize * layout.VEC3F_SIZE, rec.Vec3f { x: b, y: -1.0, z: 1.0 })
    let edge = if left { ffi.lml_next_float_down(1.0) } else { 0.0 as f32 }
    let u = if emitted { rec.Vec2f { x: end / nf, y: 0.0078125 } } else { rec.Vec2f { x: edge, y: 0.5 } }
    let s = portal_round_trip(data_value, quad, rec.zero_vec3f(), u, emitted)
    let expected = if left { end } else { end + 1.0 as f32 }
    p6_check(s.radiance.x == expected)
}

fn check_portal_edges() {
    let unit = fixtures.unit_portal()
    let quad = fixtures.clipped_quad()
    let p = rec.Vec3f { x: 0.0, y: -1.0, z: -0.5 }
    let s = portal_round_trip(unit, quad, p, rec.Vec2f { x: 0.0, y: 0.3125 }, false)
    p6_check(s.radiance.x == 1.0)
    // Unit x may round to one. Neither its density nor the window vanishes.
    let delta = 0.000030517578125 as f32
    let w = rec.Vec3f { x: 1.0, y: 0.0, z: delta }
    let q = portal.portal_query(unit, 0, rec.zero_vec3f(), rec.zero_vec2f(), w, false, true)
    let pi: f32 = 3.14159265358979323846
    p6_check(p6_near(q.pdf * (pi * pi) * delta, 1.0, float_bits.gamma(8)))
    let close = rec.Vec3f { x: 0.0, y: -1.0, z: 1.0 as f32 - delta }
    let r = portal_round_trip(unit, quad, close, rec.Vec2f { x: 0.5, y: 0.5 }, false)
    p6_check(r.radiance.x == 1.0)
    check_portal_corner(rec.zero_vec2f())
    check_portal_corner(rec.Vec2f { x: 0.0, y: 1.0 })
    check_portal_corner(rec.Vec2f { x: 1.0, y: 0.0 })
    check_portal_corner(rec.Vec2f { x: 0.0, y: 0.5 })
    check_portal_corner(rec.Vec2f { x: ffi.lml_next_float_down(1.0), y: 0.5 })
    check_portal_columns(11, 5, true, false)
    check_portal_columns(11, 9, true, false)
    check_portal_columns(23, 15, true, false)
    check_portal_columns(22, 13, false, false)
    check_portal_columns(23, 13, false, false)
    check_portal_columns(16, 1, false, true)
    check_portal_columns(16, 11, false, true)
}

fn check_grazing_portal() {
    let s: rec.PortalSample = portal.portal_query(fixtures.unit_portal(), 0, rec.zero_vec3f(), rec.Vec2f { x: 0.9999008 as f32, y: 0.6942967 as f32 }, rec.zero_vec3f(), true, true)
    let w: rec.Vec3f = s.direction
    let pdf: f32 = s.pdf
    let q: rec.PortalSample = portal.portal_query(fixtures.unit_portal(), 0, rec.zero_vec3f(), rec.zero_vec2f(), w, false, true)
    // A component can round to one while the Jacobian is still positive.
    let dir_ok: bool = w.x == 1.0
    let ref_ok: bool = pdf == 218.3516845703125
    let consistent: bool = pdf == q.pdf
    p6_check(dir_ok)
    p6_check(ref_ok)
    p6_check(consistent)
}
