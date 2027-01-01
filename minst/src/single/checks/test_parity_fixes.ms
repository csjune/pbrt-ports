use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use common.check_quadrics
use formats.image
use formats.image_io
use formats.nanovdb
use integrators.bdpt
use integrators.volpath
use integrators.wavefront
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.bssrdf
use render.bvh
use render.bxdf
use render.curves
use render.env_map
use render.film_camera
use render.gbuffer
use render.light_setup
use render.lights
use render.materials
use render.media
use render.shapes
use render.shapes_ext
use runtime.args_log
use scene.lexer
use scene.parser
use scene.scene
use std.native as mem
use tables.fixtures
use tables.rgb2spec_init

fn approx_f(a: f32, b: f32, tol: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(a - b)
    return ad <= tol
}

fn test_fix1_and_fix4() {
    let ul: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let il: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let img_u: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let il_u: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    codec.write_pbrt_light(ul, rec.zero_pbrt_light())
    codec.write_pbrt_light(il, rec.zero_pbrt_light())
    codec.write_pbrt_light(il_u, rec.zero_pbrt_light())
    mem.store_i32(ul + layout.PBRT_LIGHT_KIND, 4)
    linalg_shims.xform_identity(ul + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    let w1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    codec.write_vec3f(ul + layout.PBRT_LIGHT_RGB, w1)
    mem.store_f32(ul + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    let bmn: rec.Vec3f = linalg_shims.vec3_make(-2.0 as f32, -2.0 as f32, -2.0 as f32)
    let bmx: rec.Vec3f = linalg_shims.vec3_make(2.0 as f32, 2.0 as f32, 2.0 as f32)
    let wb0: rec.Bounds3f = rec.Bounds3f { lo: bmn, hi: rec.zero_vec3f() }
    let wb: rec.Bounds3f = vec.with_bounds3f_1(wb0, bmx)
    light_setup.light_preprocess(ul, 0, wb)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = swl.lambda
    let u2: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.25 as f32 }, 0.25 as f32)
    let dir_up: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let s_u0: rec.LightLiSample = lights.light_sample_li(ul, 0, rec.zero_vec3f(), dir_up, u2, 0.5 as f32, lams, 0)
    let s_u1: rec.LightLiSample = lights.light_sample_li(ul, 0, rec.zero_vec3f(), dir_up, u2, 0.5 as f32, lams, 1)
    let updf0: f32 = lights.light_pdf_li(ul, rec.zero_vec3f(), rec.zero_vec3f(), dir_up, dir_up, 0, rec.zero_vec2f())
    let updf1: f32 = lights.light_pdf_li(ul, rec.zero_vec3f(), rec.zero_vec3f(), dir_up, dir_up, 1, rec.zero_vec2f())
    let f1_a: bool = s_u0.valid == 1
    let f1_b: bool = s_u1.valid == 0
    let f1_c: bool = updf0 > 0.0 as f32
    let f1_d: bool = updf1 == 0.0 as f32
    ffi.lml_img_init(img, 2, 2, 3, 2, 0)
    ffi.lml_img_set_channel(img, 0, 0, 0, 10.0 as f32)
    ffi.lml_img_set_channel(img, 0, 0, 1, 10.0 as f32)
    ffi.lml_img_set_channel(img, 0, 0, 2, 10.0 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 2, 1.0 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 2, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 2, 1.0 as f32)
    mem.store_i32(il + layout.PBRT_LIGHT_KIND, 5)
    linalg_shims.xform_identity(il + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    codec.write_vec3f(il + layout.PBRT_LIGHT_RGB, w1)
    mem.store_f32(il + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_usize(il + layout.PBRT_LIGHT_AUX, img)
    light_setup.light_preprocess(il, 0, wb)
    let s_i1: rec.LightLiSample = lights.light_sample_li(il, 0, rec.zero_vec3f(), dir_up, u2, 0.5 as f32, lams, 1)
    let wi_br: rec.Vec3f = s_i1.wi
    let pdf_br0: f32 = lights.light_pdf_li(il, rec.zero_vec3f(), rec.zero_vec3f(), dir_up, wi_br, 0, rec.zero_vec2f())
    let pdf_br1: f32 = lights.light_pdf_li(il, rec.zero_vec3f(), rec.zero_vec3f(), dir_up, wi_br, 1, rec.zero_vec2f())
    let uv_dim0: rec.Vec2f = rec.Vec2f { x: 0.75 as f32, y: 0.0 }
    let uv_dim: rec.Vec2f = vec.with_vec2f_1(uv_dim0, 0.75 as f32)
    let wi_dim: rec.Vec3f = env_map.equal_area_square_to_sphere(uv_dim)
    let pdf_dm0: f32 = lights.light_pdf_li(il, rec.zero_vec3f(), rec.zero_vec3f(), dir_up, wi_dim, 0, rec.zero_vec2f())
    let pdf_dm1: f32 = lights.light_pdf_li(il, rec.zero_vec3f(), rec.zero_vec3f(), dir_up, wi_dim, 1, rec.zero_vec2f())
    let f1_e: bool = s_i1.valid == 1
    let f1_f: bool = s_i1.pdf > 0.0 as f32
    let f1_g: bool = pdf_br1 > pdf_br0
    let f1_h: bool = pdf_dm0 > 0.0 as f32
    let f1_i: bool = pdf_dm1 == 0.0 as f32
    let f1_0: bool = f1_a && f1_b
    let f1_1: bool = f1_c && f1_d
    let f1_2: bool = f1_e && f1_f
    let f1_3: bool = f1_g && f1_h
    let f1_01: bool = f1_0 && f1_1
    ffi.lml_test_record(mem.literal("parity/fix1_comp_inf_allowinc"), ((f1_01 && (f1_2 && f1_3)) && f1_i) as i32)
    let upow: f32 = mem.load_f32(ul + layout.PBRT_LIGHT_PHOTOMETRIC_PROXY)
    let exp_pow: f32 = 50622.492 as f32 + 0.0 as f32
    let u_rel_a: f32 = ffi.fabs_f32(upow - exp_pow)
    let f4_u: bool = (u_rel_a / exp_pow) < 0.01 as f32
    ffi.lml_img_init(img_u, 2, 2, 3, 2, 0)
    ffi.lml_img_set_channel(img_u, 0, 0, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 0, 0, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 0, 0, 2, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 1, 0, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 1, 0, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 1, 0, 2, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 0, 1, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 0, 1, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 0, 1, 2, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 1, 1, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 1, 1, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img_u, 1, 1, 2, 1.0 as f32)
    mem.store_i32(il_u + layout.PBRT_LIGHT_KIND, 5)
    linalg_shims.xform_identity(il_u + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    codec.write_vec3f(il_u + layout.PBRT_LIGHT_RGB, w1)
    mem.store_f32(il_u + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_usize(il_u + layout.PBRT_LIGHT_AUX, img_u)
    light_setup.light_preprocess(il_u, 0, wb)
    let ipow: f32 = mem.load_f32(il_u + layout.PBRT_LIGHT_PHOTOMETRIC_PROXY)
    let i_rel_a: f32 = ffi.fabs_f32(ipow - exp_pow)
    ffi.lml_test_record(mem.literal("parity/fix4_inf_power_4pi2r"), (f4_u && ((i_rel_a / exp_pow) < 0.01 as f32)) as i32)
    lights.light_free(ul)
    lights.light_free(il)
    lights.light_free(il_u)
    ffi.lml_img_free(img)
    ffi.lml_img_free(img_u)
}

fn test_fix2_and_fix5() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let si_a: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let si_b: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let si_z: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    scene.scene_init(sc)
    let ik_def: i32 = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    ffi.lml_test_record(mem.literal("parity/fix5_default_volpath"), (ik_def == 1) as i32)
    scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"), mem.literal("WorldBegin\nMaterial \"diffusetransmission\"\nTexture \"r_tex\" \"float\" \"checkerboard\" \"float tex1\" [ 0.05 ] \"float tex2\" [ 0.25 ]\nMaterial \"coateddiffuse\" \"texture roughness\" \"r_tex\"\nTexture \"d_tex\" \"float\" \"fbm\" \"integer octaves\" [ 4 ]\nMaterial \"diffuse\" \"texture displacement\" \"d_tex\"\nWorldEnd\n"))
    parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"))
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    if !(nm >= 4) {
        ffi.lml_test_record(mem.literal("parity/fix2_dt_cdiff_bump_du"), 0)
        scene.scene_free(sc)
        return
    }
    let m1: usize = mats + layout.PBRT_MATERIAL_SIZE
    let m1k: i32 = mem.load_i32(m1)
    let m1r: rec.Vec3f = codec.read_vec3f(m1 + layout.PBRT_MATERIAL_RGB0)
    let m1t: rec.Vec3f = codec.read_vec3f(m1 + layout.PBRT_MATERIAL_RGB1)
    let dt_k: bool = m1k == 3
    let dt_rx: bool = m1r.x == 0.25 as f32
    let dt_ry: bool = m1r.y == 0.25 as f32
    let dt_rz: bool = m1r.z == 0.25 as f32
    let dt_tx: bool = m1t.x == 0.25 as f32
    let dt_ty: bool = m1t.y == 0.25 as f32
    let dt_tz: bool = m1t.z == 0.25 as f32
    let dt0: bool = dt_k && dt_rx
    let dt1: bool = dt_ry && dt_rz
    let dt2: bool = dt_tx && dt_ty
    let dt01: bool = dt0 && dt1
    let dt_ok: bool = dt01 && (dt2 && dt_tz)
    let m2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE
    let m2k: i32 = mem.load_i32(m2)
    let m2_u: i32 = mem.load_i32(m2 + layout.PBRT_MATERIAL_TEXTURE1)
    let m2_v: i32 = mem.load_i32(m2 + layout.PBRT_MATERIAL_TEXTURE2)
    let cd_k: bool = m2k == 4
    let cd_u: bool = m2_u >= 0
    let cd_v: bool = m2_v >= 0
    let cd_ok: bool = (cd_k && cd_u) && cd_v
    mem.fill(si_a, 0, layout.SURFACE_INTERACTION_SIZE as i64 as usize)
    let p0: rec.Vec3f = linalg_shims.vec3_make(0.37 as f32, 0.25 as f32, 0.125 as f32)
    let nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let dx: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let dy: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let uv0: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.25 as f32 }, 0.25 as f32)
    let sa_ns: usize = si_a + layout.SURFACE_INTERACTION_SHADING_NORMAL
    codec.write_vec3f(si_a + layout.SURFACE_INTERACTION_P, p0)
    codec.write_vec3f(si_a + layout.SURFACE_INTERACTION_NORMAL, nz)
    codec.write_vec3f(sa_ns, nz)
    codec.write_vec3f(si_a + layout.SURFACE_INTERACTION_SHADING_DPDU, dx)
    codec.write_vec3f(si_a + layout.SURFACE_INTERACTION_SHADING_DPDV, dy)
    codec.write_vec2f(si_a + layout.SURFACE_INTERACTION_UV, uv0)
    mem.store_i32(si_a + layout.SURFACE_INTERACTION_MATERIAL, 3)
    let si_val: rec.SurfaceInteraction = codec.read_surface_interaction(si_a)
    codec.write_surface_interaction(si_b, si_val)
    codec.write_surface_interaction(si_z, si_val)
    let uvd_sm_uv: rec.F32x4 = vec.with_f32x4_1(rec.F32x4 { x: 0.001 as f32, y: 0.0 as f32, z: 0.001 as f32, w: 0.0 as f32 }, 0.001 as f32)
    let uvd_sm: rec.TextureDiffs = rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: uvd_sm_uv, dpdx: rec.zero_vec3f(), dpdy: rec.zero_vec3f() }
    let uvd_lg_uv: rec.F32x4 = vec.with_f32x4_3(rec.F32x4 { x: 0.25 as f32, y: 0.25 as f32, z: 0.25 as f32, w: 0.25 as f32 }, 0.25 as f32)
    let uvd_lg: rec.TextureDiffs = rec.TextureDiffs { geometric_normal: rec.zero_vec3f(), uv: uvd_lg_uv, dpdx: rec.zero_vec3f(), dpdy: rec.zero_vec3f() }
    materials.apply_bump_map_diff(mats, nm, texs, si_a, uvd_sm)
    materials.apply_bump_map_diff(mats, nm, texs, si_b, uvd_lg)
    materials.apply_bump_map_diff(mats, nm, texs, si_z, rec.zero_texture_diffs())
    let ns_a: rec.Vec3f = codec.read_vec3f(sa_ns)
    let ns_b: rec.Vec3f = codec.read_vec3f(si_b + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let ns_z: rec.Vec3f = codec.read_vec3f(si_z + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let nax: f32 = ns_a.x
    let nay: f32 = ns_a.y
    let anax: f32 = ffi.fabs_f32(nax)
    let anay: f32 = ffi.fabs_f32(nay)
    let tilt_a: f32 = anax + anay
    let anzx: f32 = ffi.fabs_f32(ns_z.x)
    let anzy: f32 = ffi.fabs_f32(ns_z.y)
    let tilt_z: f32 = anzx + anzy
    let dabx: f32 = nax - ns_b.x
    let daby: f32 = nay - ns_b.y
    let adabx: f32 = ffi.fabs_f32(dabx)
    let adaby: f32 = ffi.fabs_f32(daby)
    let diff_ab: f32 = adabx + adaby
    let bm_0: bool = tilt_a > 0.0001 as f32
    let bm_1: bool = tilt_z > 0.0001 as f32
    let bm_2: bool = diff_ab > 0.001 as f32
    let bm_3: bool = ns_a.z > 0.0 as f32
    let bm01: bool = bm_0 && bm_1
    let bm_ok: bool = bm01 && (bm_2 && bm_3)
    ffi.lml_test_record(mem.literal("parity/fix2_dt_cdiff_bump_du"), ((dt_ok && cd_ok) && bm_ok) as i32)
    scene.scene_free(sc)
}

fn test_fix3() {
    let mat: usize = mem.stack(36, 4)
    let flt: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 16)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let film_b: usize = mem.stack(layout.PBRT_FILM_SIZE, 16)
    let img_b: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ok_m: i32 = film_camera.film_sensor_xyz_from_rgb(13, 6000.0 as f32, mat)
    let m0: f32 = mem.load_f32(mat)
    let m1: f32 = mem.load_f32(mat + 4)
    let m2: f32 = mem.load_f32(mat + 8)
    let nm_r: bool = ok_m == 1
    let nm_0: bool = approx_f(m0, 1.557633 as f32, 0.0001 as f32)
    let nm_1: bool = approx_f(m1, 0.272587 as f32, 0.0001 as f32)
    let nm_2: bool = approx_f(m2, 0.17634 as f32, 0.0001 as f32)
    let nm01: bool = nm_r && nm_0
    let nm_ok: bool = nm01 && (nm_1 && nm_2)
    let fk: usize = flt + layout.PBRT_FILTER_KIND
    let frx: usize = flt + layout.PBRT_FILTER_RADIUS_X
    let fry: usize = flt + layout.PBRT_FILTER_RADIUS_Y
    let fpa: usize = flt + layout.PBRT_FILTER_PARAM_A
    mem.store_i32(fk, 0)
    mem.store_f32(frx, 0.5 as f32)
    mem.store_f32(fry, 0.5 as f32)
    let ib: f32 = film_camera.filter_integral(flt)
    let ib_ok: bool = approx_f(ib, 1.0 as f32, 0.0001 as f32)
    mem.store_i32(fk, 1)
    mem.store_f32(frx, 2.0 as f32)
    mem.store_f32(fry, 2.0 as f32)
    let it: f32 = film_camera.filter_integral(flt)
    let it_ok: bool = approx_f(it, 16.0 as f32, 0.0001 as f32)
    mem.store_i32(fk, 3)
    mem.store_f32(frx, 2.0 as f32)
    mem.store_f32(fry, 2.0 as f32)
    let im: f32 = film_camera.filter_integral(flt)
    let im_ok: bool = approx_f(im, 1.0 as f32, 0.0001 as f32)
    mem.store_i32(fk, 4)
    mem.store_f32(frx, 3.0 as f32)
    mem.store_f32(fry, 3.0 as f32)
    mem.store_f32(fpa, 3.0 as f32)
    let is: f32 = film_camera.filter_integral(flt)
    let is_ok: bool = approx_f(is, 0.9889648 as f32, 1e-5 as f32)
    mem.store_i32(fk, 2)
    mem.store_f32(frx, 2.5 as f32)
    mem.store_f32(fry, 2.5 as f32)
    mem.store_f32(fpa, 0.75 as f32)
    mem.store_f32(flt + layout.PBRT_FILTER_PARAM_B, 0.0 as f32)
    let ig: f32 = film_camera.filter_integral(flt)
    let ig_ok: bool = approx_f(ig, 0.97784411907196045 as f32, 1e-7 as f32)
    let fi0: bool = ib_ok && it_ok
    let fi_ok: bool = (fi0 && (im_ok && is_ok)) && ig_ok
    film_camera.film_init(film, 8, 8, 1, 1, 7, 7, 1000.0 as f32, flt)
    film_camera.film_alloc_splats(film)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let L1: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, 1.0 as f32)
    let p_ctr0: rec.Vec2f = rec.Vec2f { x: 4.5 as f32, y: 0.0 }
    let p_ctr: rec.Vec2f = vec.with_vec2f_1(p_ctr0, 4.5 as f32)
    film_camera.film_add_splat_f(film, p_ctr, L1, swl)
    let p_oob0: rec.Vec2f = rec.Vec2f { x: -10.0 as f32, y: 0.0 }
    let p_oob: rec.Vec2f = vec.with_vec2f_1(p_oob0, -10.0 as f32)
    film_camera.film_add_splat_f(film, p_oob, L1, swl)
    film_camera.film_to_image(film, 1.0 as f32, img)
    let vc: f32 = ffi.lml_img_get_channel(img, 3, 3, 0, 3)
    let vr: f32 = ffi.lml_img_get_channel(img, 4, 3, 0, 3)
    let vd: f32 = ffi.lml_img_get_channel(img, 3, 4, 0, 3)
    let vf: f32 = ffi.lml_img_get_channel(img, 0, 0, 0, 3)
    let sp_0: bool = vc > 0.0 as f32
    let sp_1: bool = vr > 0.0 as f32
    let sp_2: bool = vd > 0.0 as f32
    let sp_3: bool = vc > vr
    let sp_4: bool = vf == 0.0 as f32
    let sp_sym: bool = approx_f(vr, vd, 0.0001 as f32)
    var sy: i32 = 0
    var acc_y: f32 = 0.0 as f32
    while !(sy >= 6) {
        var sx: i32 = 0
        var acc_x: f32 = acc_y
        var acc_n: f32 = 0.0
        loop {
            let pv: f32 = ffi.lml_img_get_channel(img, sx, sy, 0, 3)
            acc_n = acc_x + pv
            let sx1: i32 = sx + 1
            if !(sx1 < 6) {
                break
            }
            sx = sx1
            acc_x = acc_n
        }
        let sy1: i32 = sy + 1
        sy = sy1
        acc_y = acc_n
    }
    mem.store_i32(fk, 0)
    mem.store_f32(frx, 0.5 as f32)
    mem.store_f32(fry, 0.5 as f32)
    film_camera.film_init(film_b, 8, 8, 0, 0, 8, 8, 1000.0 as f32, flt)
    film_camera.film_alloc_splats(film_b)
    film_camera.film_add_splat_f(film_b, p_ctr, L1, swl)
    film_camera.film_to_image(film_b, 1.0 as f32, img_b)
    let ref_r: f32 = ffi.lml_img_get_channel(img_b, 4, 4, 0, 3)
    let eadiff: f32 = ffi.fabs_f32(acc_y - ref_r)
    let sp_energy: bool = (eadiff / ref_r) < 0.02 as f32
    let sp01: bool = sp_0 && sp_1
    let sp23: bool = sp_2 && sp_3
    let sp45: bool = sp_4 && sp_sym
    let sp_ok: bool = ((sp01 && sp23) && sp45) && sp_energy
    ffi.lml_test_record(mem.literal("parity/fix3a_nikon_d850_mat0"), nm_ok as i32)
    ffi.lml_test_record(mem.literal("parity/fix3b_filter_integral"), fi_ok as i32)
    ffi.lml_test_record(mem.literal("parity/fix3c_add_splat_filtr"), sp_ok as i32)
    ffi.lml_img_free(img)
    ffi.lml_img_free(img_b)
    film_camera.film_free(film)
    film_camera.film_free(film_b)
}

fn test_fix6() {
    let mats: usize = ffi.lml_alloc_zero((layout.PBRT_MATERIAL_SIZE * 2) as i64)
    let pdf_a: usize = mem.stack(4, 4)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let tr0: rec.TrowbridgeReitz = scattering.tr_regularize(rec.zero_trowbridge_reitz())
    let r0x: bool = approx_f(tr0.alpha_x, 0.1 as f32, 0.0001 as f32)
    let r0y: bool = approx_f(tr0.alpha_y, 0.1 as f32, 0.0001 as f32)
    let t1_in0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: 0.08 as f32, alpha_y: 0.0 }
    let t1_in: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t1_in0, 0.2 as f32)
    let tr1: rec.TrowbridgeReitz = scattering.tr_regularize(t1_in)
    let r1x: bool = approx_f(tr1.alpha_x, 0.16 as f32, 0.0001 as f32)
    let r1y: bool = approx_f(tr1.alpha_y, 0.3 as f32, 0.0001 as f32)
    let t2_in0: rec.TrowbridgeReitz = rec.TrowbridgeReitz { alpha_x: 0.5 as f32, alpha_y: 0.0 }
    let t2_in: rec.TrowbridgeReitz = vec.with_trowbridge_reitz_1(t2_in0, 0.05 as f32)
    let tr2: rec.TrowbridgeReitz = scattering.tr_regularize(t2_in)
    let r2x: bool = approx_f(tr2.alpha_x, 0.5 as f32, 0.0001 as f32)
    let r2y: bool = approx_f(tr2.alpha_y, 0.1 as f32, 0.0001 as f32)
    mem.store_i32(mats + layout.PBRT_MATERIAL_KIND, 2)
    mem.store_f32(mats + layout.PBRT_MATERIAL_ETA, 1.5 as f32)
    bxdf.material_bake(mats, 0, 0)
    let m1: usize = mats + layout.PBRT_MATERIAL_SIZE
    mem.store_i32(m1 + layout.PBRT_MATERIAL_KIND, 1)
    let c_eta: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let c_k: rec.Vec3f = linalg_shims.vec3_make(4.0 as f32, 4.0 as f32, 4.0 as f32)
    codec.write_vec3f(m1 + layout.PBRT_MATERIAL_RGB0, c_eta)
    codec.write_vec3f(m1 + layout.PBRT_MATERIAL_RGB1, c_k)
    bxdf.material_bake(m1, 0, 0)
    let d0_0: i32 = bxdf.mat_is_pure_delta_reg(mats, 2, 0, 0)
    let d0_1: i32 = bxdf.mat_is_pure_delta_reg(mats, 2, 0, 1)
    let d1_0: i32 = bxdf.mat_is_pure_delta_reg(mats, 2, 1, 0)
    let d1_1: i32 = bxdf.mat_is_pure_delta_reg(mats, 2, 1, 1)
    let dp_ok0: bool = d0_0 == 1
    let dp_ok1: bool = d0_1 == 0
    let dp_ok2: bool = d1_0 == 1
    let dp_ok3: bool = d1_1 == 0
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let dpdu: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let wo0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let wi0: rec.Vec3f = linalg_shims.vec3_make(0.1 as f32, 0.0 as f32, 1.0 as f32)
    let wi: rec.Vec3f = linalg_shims.vec3_normalize(wi0)
    let lams: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 500.0 as f32, y: 550.0 as f32, z: 600.0 as f32, w: 650.0 as f32 }, 500.0 as f32)
    let f_nr: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, 0, 0, rec.zero_vec3f(), -1, ns, dpdu, rec.zero_vec2f(), rec.zero_texture_diffs(), wo0, wi, lams, 0, 0, pdf_a)
    let p_nr: f32 = mem.load_f32(pdf_a)
    let f_rg: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, 0, 0, rec.zero_vec3f(), -1, ns, dpdu, rec.zero_vec2f(), rec.zero_texture_diffs(), wo0, wi, lams, 0, 1, pdf_a)
    let p_rg: f32 = mem.load_f32(pdf_a)
    let ev_ok0: bool = f_nr.x == 0.0 as f32
    let ev_ok1: bool = p_nr == 0.0 as f32
    let ev_ok2: bool = f_rg.x > 0.0 as f32
    let ev_ok3: bool = p_rg > 0.0 as f32
    scene.scene_init(sc)
    let ei_p: usize = sc + layout.PBRT_SCENE_EXTRA_INT
    let ei_def: i32 = mem.load_i32(ei_p)
    scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_parity_fix6.pbrt"), mem.literal("Integrator \"volpath\" \"integer maxdepth\" [ 6 ] \"bool regularize\" true\nWorldBegin\n"))
    parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_parity_fix6.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_parity_fix6.pbrt"))
    let ei_set: i32 = mem.load_i32(ei_p)
    let ps_ok0: bool = ei_def == 0
    let ps_ok1: bool = ei_set == 1
    scene.scene_free(sc)
    let a: bool = r0x && r0y
    let b: bool = r1x && r1y
    let c: bool = r2x && r2y
    let d: bool = dp_ok0 && dp_ok1
    let e: bool = dp_ok2 && dp_ok3
    let f: bool = ev_ok0 && ev_ok1
    let g: bool = ev_ok2 && ev_ok3
    let h: bool = ps_ok0 && ps_ok1
    let ab: bool = a && b
    let cd: bool = c && d
    let ef: bool = e && f
    let gh: bool = g && h
    let abcd: bool = ab && cd
    ffi.lml_test_record(mem.literal("parity/fix6_bsdf_regularize"), (abcd && (ef && gh)) as i32)
    ffi.lml_free(mats)
}

fn test_fix7() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let swl_p: usize = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
    scene.scene_init(sc)
    scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_parity_fix7.pbrt"), mem.literal("WorldBegin\nMaterial \"dielectric\" \"spectrum eta\" \"glass-BK7\"\nMaterial \"dielectric\" \"spectrum eta\" [ 400 1.6 700 1.4 ]\nWorldEnd\n"))
    parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_parity_fix7.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_parity_fix7.pbrt"))
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    if !(nm >= 3) {
        ffi.lml_test_record(mem.literal("parity/fix7_disp_eta_term_sec"), 0)
        scene.scene_free(sc)
        return
    }
    let m1: usize = mats + layout.PBRT_MATERIAL_SIZE
    let m1_f12: i32 = mem.load_i32(m1 + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let bk7_named: bool = (m1_f12 & 65280) != 0
    let glass0: f32 = bxdf.mat_eval_eta(m1, 399.88922 as f32)
    let eta_ok0: bool = glass0 == 1.5309286 as f32
    let glass1: f32 = bxdf.mat_eval_eta(m1, 559.97235 as f32)
    let eta_ok1: bool = glass1 == 1.5180423 as f32
    let glass2: f32 = bxdf.mat_eval_eta(m1, 504.6134 as f32)
    let eta_ok2: bool = glass2 == 1.5211308 as f32
    let glass3: f32 = bxdf.mat_eval_eta(m1, 735.3496 as f32)
    let eta_ok3: bool = glass3 == 1.5121794 as f32
    let eta01: bool = eta_ok0 && eta_ok1
    let bk7_fl: bool = bk7_named && (eta01 && (eta_ok2 && eta_ok3))
    let e_400: f32 = bxdf.mat_eval_eta(m1, 400.0 as f32)
    let e_700: f32 = bxdf.mat_eval_eta(m1, 700.0 as f32)
    let bk7_0: bool = approx_f(e_400, 1.5308 as f32, 0.01 as f32)
    let bk7_1: bool = approx_f(e_700, 1.5131 as f32, 0.01 as f32)
    let bk7_2: bool = (e_400 - e_700) > 0.01 as f32
    let m2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE
    let m2_f12: i32 = mem.load_i32(m2 + layout.PBRT_MATERIAL_REMAP_ROUGHNESS)
    let inl_fl: bool = (m2_f12 & 65280) != 0
    let ie_360: f32 = bxdf.mat_eval_eta(m2, 360.0 as f32)
    let ie_550: f32 = bxdf.mat_eval_eta(m2, 550.0 as f32)
    let ie_800: f32 = bxdf.mat_eval_eta(m2, 800.0 as f32)
    let inl_0: bool = ie_360 == 1.0
    let inl_1: bool = approx_f(ie_550, 1.5 as f32, 0.0001 as f32)
    let inl_2: bool = ie_800 == 1.0
    let swl0: rec.SampledWavelengths = spectrum.swl_sample_visible(0.37 as f32)
    let swl1: rec.SampledWavelengths = spectrum.swl_terminate_secondary(swl0)
    codec.write_sampled_wavelengths(swl_p, swl1)
    spectrum.swl_terminate_secondary_ptr(swl_p)
    let swl2: rec.SampledWavelengths = codec.read_sampled_wavelengths(swl_p)
    let pdf2_v: rec.F32x4 = swl2.density
    let ts_0: bool = approx_f(pdf2_v.x, swl0.density.x * 0.25 as f32, 0.0001 as f32)
    let ts_1: bool = pdf2_v.y == 0.0 as f32
    let ts_2: bool = pdf2_v.z == 0.0 as f32
    let ts_3: bool = pdf2_v.w == 0.0 as f32
    let one4: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, 1.0 as f32)
    let xyz_t: rec.Vec3f = spectrum.swl_to_xyz(one4, swl2)
    let yt: f32 = xyz_t.y
    let ts_y0: bool = yt > 0.0 as f32
    let ts_y: bool = ts_y0 && (yt < 100.0 as f32)
    let a0: bool = bk7_fl && bk7_0
    let a1: bool = bk7_1 && bk7_2
    let b0: bool = inl_fl && inl_0
    let b1: bool = inl_1 && inl_2
    let c0: bool = ts_0 && ts_1
    let c1: bool = ts_2 && ts_3
    let aa: bool = a0 && a1
    let bb: bool = b0 && b1
    let cc: bool = c0 && c1
    let ab: bool = aa && bb
    ffi.lml_test_record(mem.literal("parity/fix7_disp_eta_term_sec"), (ab && (cc && ts_y)) as i32)
    scene.scene_free(sc)
}

fn test_fix8_tabulated_bssrdf() {
    let sa_a: usize = mem.stack(16, 16)
    let ss_a: usize = mem.stack(16, 16)
    let tbl0: usize = bssrdf.bssrdf_table_get_or_create(0.0 as f32, 1.5 as f32)
    let tbl1: usize = bssrdf.bssrdf_table_get_or_create(0.0 as f32, 1.5 as f32)
    let t_ok0: bool = tbl0 != 0
    let t_ok: bool = t_ok0 && (tbl0 == tbl1)
    let rd_r: f32 = bssrdf.tabulated_bssrdf_eval_rho_eff(tbl0, 0.9585492 as f32)
    let rd_g: f32 = bssrdf.tabulated_bssrdf_eval_rho_eff(tbl0, 0.83809525 as f32)
    let rd_b: f32 = bssrdf.tabulated_bssrdf_eval_rho_eff(tbl0, 0.67785233 as f32)
    let ok_r: bool = approx_f(rd_r, 0.36927 as f32, 0.0005 as f32)
    let ok_g: bool = approx_f(rd_g, 0.16908 as f32, 0.0003 as f32)
    let ok_b: bool = approx_f(rd_b, 0.09171 as f32, 0.0002 as f32)
    let re0: rec.F32x4 = rec.F32x4 { x: rd_r, y: 0.0, z: 0.0, w: 0.0 }
    let re1: rec.F32x4 = vec.with_f32x4_1(re0, rd_g)
    let re2: rec.F32x4 = vec.with_f32x4_2(re1, rd_b)
    let re_v: rec.F32x4 = vec.with_f32x4_3(re2, 0.5 as f32)
    let mfp_v: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.1 as f32, y: 0.1 as f32, z: 0.1 as f32, w: 0.2 as f32 }, 0.1 as f32)
    bssrdf.subsurface_from_diffuse(tbl0, re_v, mfp_v, sa_a, ss_a)
    let sa_v: rec.F32x4 = codec.read_f32x4(sa_a)
    let ss_v: rec.F32x4 = codec.read_f32x4(ss_a)
    let st_rec: rec.F32x4 = vec.fadd_f32x4(sa_v, ss_v)
    let st0_r: f32 = st_rec.x
    let st3_r: f32 = st_rec.w
    let rho0_rec: f32 = ss_v.x / st0_r
    let rho1_rec: f32 = ss_v.y / st_rec.y
    let rho2_rec: f32 = ss_v.z / st_rec.z
    let rd3_rt: f32 = bssrdf.tabulated_bssrdf_eval_rho_eff(tbl0, ss_v.w / st3_r)
    let ok_st0: bool = approx_f(st0_r, 10.0 as f32, 0.001 as f32)
    let ok_st3: bool = approx_f(st3_r, 5.0 as f32, 0.001 as f32)
    let ok_rt0: bool = approx_f(rho0_rec, 0.9585492 as f32, 0.0001 as f32)
    let ok_rt1: bool = approx_f(rho1_rec, 0.83809525 as f32, 0.0001 as f32)
    let ok_rt2: bool = approx_f(rho2_rec, 0.67785233 as f32, 0.0001 as f32)
    let ok_rt3: bool = approx_f(rd3_rt, 0.5 as f32, 0.0001 as f32)
    let r25: f32 = bssrdf.tabulated_bssrdf_sample_sr(tbl0, 7.72 as f32, 0.9585492 as f32, 0.25 as f32)
    let r50: f32 = bssrdf.tabulated_bssrdf_sample_sr(tbl0, 7.72 as f32, 0.9585492 as f32, 0.5 as f32)
    let r99: f32 = bssrdf.tabulated_bssrdf_sample_sr(tbl0, 7.72 as f32, 0.9585492 as f32, 0.999 as f32)
    let m0: bool = r25 > 0.0 as f32
    let m1: bool = r50 > r25
    let m2: bool = r99 > r50
    let ok_mono: bool = (m0 && m1) && m2
    let st_sk: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 7.72 as f32, y: 10.5 as f32, z: 14.9 as f32, w: 7.72 as f32 }, 7.72 as f32)
    let rho_sk: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.9585492 as f32, y: 0.83809525 as f32, z: 0.67785233 as f32, w: 0.9585492 as f32 }, 0.9585492 as f32)
    let sr_v: rec.F32x4 = bssrdf.tabulated_bssrdf_sr(tbl0, st_sk, rho_sk, r50)
    let pdf_v: rec.F32x4 = bssrdf.tabulated_bssrdf_pdf_sr(tbl0, st_sk, rho_sk, r50)
    let pf0: f32 = pdf_v.x
    let rat0: f32 = sr_v.x / pf0
    let rat1: f32 = sr_v.y / pdf_v.y
    let rat2: f32 = sr_v.z / pdf_v.z
    let ok_p0: bool = pf0 > 0.0 as f32
    let ok_rat0: bool = approx_f(rat0, rd_r, 0.0001 as f32)
    let ok_rat1: bool = approx_f(rat1, rd_g, 0.0001 as f32)
    let ok_rat2: bool = approx_f(rat2, rd_b, 0.0001 as f32)
    let c0: bool = t_ok && ok_r
    let c1: bool = ok_g && ok_b
    let c2: bool = ok_st0 && ok_st3
    let c3: bool = ok_rt0 && ok_rt1
    let c4: bool = ok_rt2 && ok_rt3
    let c5: bool = ok_mono && ok_p0
    let c6: bool = ok_rat0 && ok_rat1
    let c01: bool = c0 && c1
    let c23: bool = c2 && c3
    let c45: bool = c4 && c5
    let c67: bool = c6 && ok_rat2
    let ca: bool = c01 && c23
    ffi.lml_test_record(fixtures.t_fix8(), (ca && (c45 && c67)) as i32)
}

fn test_hair_defaults() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let path = mem.literal("build/test_tmp/test_pbrt_hair.pbrt")
    scene.scene_init(sc)
    scene_files.write_text(path, mem.literal("WorldBegin\nMaterial \"hair\" \"float eumelanin\" [0.78]\nMaterial \"hair\" \"rgb sigma_a\" [0 0 0] \"float eta\" [1.5] \"float beta_m\" [0.4375] \"float beta_n\" [0.25] \"float alpha\" [0]\n"))
    parser.parse_scene_file(path, sc)
    ffi.lml_fs_remove(path)
    var passed = false
    if mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS) == 3 {
        let mats = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let first = mats + layout.PBRT_MATERIAL_SIZE
        let bm = mem.load_f32(first + layout.PBRT_MATERIAL_ROUGHNESS_U)
        let bn = mem.load_f32(first + layout.PBRT_MATERIAL_ROUGHNESS_V)
        let eta = mem.load_f32(first + layout.PBRT_MATERIAL_ETA)
        let defaults = bm == (0.3 as f32) && bn == (0.3 as f32) && eta == (1.55 as f32)
        // The transmission lobe crosses the LogI0 rounding boundary at beta_m = 7/16.
        let n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let x = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
        let wi = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
        let uv = rec.Vec2f { x: 0.0, y: 0.5 }
        let wl = rec.F32x4 { x: 420.0, y: 510.0, z: 610.0, w: 700.0 }
        let pdf = bxdf.bsdf_pdf_ex(mats, 2, 0, n, x, uv, n, wi, wl)
        bxdf.material_bake(first + layout.PBRT_MATERIAL_SIZE, 0, 0)
        let baked = bxdf.bsdf_pdf_ex(mats, 2, 0, n, x, uv, n, wi, wl)
        passed = defaults && pdf == 4.417387962341309 as f32 && baked == pdf
    }
    ffi.lml_test_record(mem.literal("parity/hair_defaults_and_log_i0"), passed as i32)
    scene.scene_free(sc)
}

fn test_fix9_cond_tex_reflectance() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let pdf_a: usize = mem.stack(4, 4)
    scene.scene_init(sc)
    scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_parity_fix9.pbrt"), mem.literal("WorldBegin\nTexture \"dark\" \"spectrum\" \"constant\" \"rgb value\" [ 0.04 0.04 0.04 ]\nMaterial \"conductor\" \"texture reflectance\" \"dark\" \"float roughness\" [ 0.2 ]\nMaterial \"coatedconductor\" \"texture reflectance\" \"dark\" \"float conductor.roughness\" [ 0.2 ] \"float interface.roughness\" [ 0.2 ]\nWorldEnd\n"))
    parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_parity_fix9.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_parity_fix9.pbrt"))
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    if !(nm >= 3) {
        ffi.lml_test_record(mem.literal("parity/fix9_cond_tex_refl_eval"), 0)
        scene.scene_free(sc)
        return
    }
    let nt = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    // Constant roughness is cached (bit 3), textured reflectance stays dynamic (bit 0).
    let m1: usize = mats + layout.PBRT_MATERIAL_SIZE
    bxdf.material_bake(m1, texs, nt)
    let m1_k: i32 = mem.load_i32(m1)
    let m1_f1: i32 = mem.load_i32(m1 + layout.PBRT_MATERIAL_TEXTURE0)
    let m1_bf: i32 = mem.load_i32(m1 + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let m1_mask: i32 = m1_bf & 9
    let ok_m1k: bool = m1_k == 1
    let ok_m1t: bool = m1_f1 >= 0
    let ok_m1d: bool = m1_mask == 8
    let m2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE
    bxdf.material_bake(m2, texs, nt)
    let m2_k: i32 = mem.load_i32(m2)
    let m2_f1: i32 = mem.load_i32(m2 + layout.PBRT_MATERIAL_TEXTURE0)
    let m2_bf: i32 = mem.load_i32(m2 + layout.PBRT_MATERIAL_BAKED_FLAGS)
    let m2_mask: i32 = m2_bf & 9
    let ok_m2k: bool = m2_k == 5
    let ok_m2t: bool = m2_f1 >= 0
    let ok_m2d: bool = m2_mask == 8
    let p0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let ns: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let du: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let uv: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32)
    let lams: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 550.0 as f32, y: 550.0 as f32, z: 550.0 as f32, w: 550.0 as f32 }, 550.0 as f32)
    let fc: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, 1, texs, p0, 0, ns, du, uv, rec.zero_texture_diffs(), ns, ns, lams, 0, 0, pdf_a)
    let fc0: f32 = fc.x
    let ok_fc0: bool = fc0 > 0.005 as f32
    let ok_fc1: bool = fc0 < 0.05 as f32
    let fcc: rec.F32x4 = bxdf.bsdf_f_and_pdf_diff_reg(mats, 2, texs, p0, 0, ns, du, uv, rec.zero_texture_diffs(), ns, ns, lams, 0, 0, pdf_a)
    let fcc0: f32 = fcc.x
    let ok_fcc0: bool = fcc0 > 0.005 as f32
    let ok_fcc1: bool = fcc0 < 0.08 as f32
    let a0: bool = ok_m1k && ok_m1t
    let a1: bool = ok_m1d && ok_m2k
    let a2: bool = ok_m2t && ok_m2d
    let a3: bool = ok_fc0 && ok_fc1
    let a4: bool = ok_fcc0 && ok_fcc1
    let b0: bool = a0 && a1
    ffi.lml_test_record(mem.literal("parity/fix9_cond_tex_refl_eval"), ((b0 && (a2 && a3)) && a4) as i32)
    scene.scene_free(sc)
}

// Exercise the same post-intersection path as a compact triangle hit. No
// vertex normals: the geometric normal also defines the shading frame.
fn test_triangle_geometric_normal() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let points: usize = mem.stack(36, 8)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 8)
    let m: rec.PbrtTriMesh = vec.with_pbrt_tri_mesh_2(rec.PbrtTriMesh { n_verts: 3, n_tris: 1, positions: 0, normals: 0, uv: 0, indices: fixtures.gn_indices(), mat_id: 0, area_light_base: -1, reverse_orient: 0, inside_med_id: -1, outside_med_id: -1, order: 0 }, points)
    codec.write_pbrt_tri_mesh(mesh, m)
    codec.write_vec3f_array3(points, rec.Vec3fArray3 { item0: rec.Vec3f { x: -108.0 as f32, y: 21.0853 as f32, z: -588.6283 as f32 }, item1: rec.Vec3f { x: 72.0 as f32, y: 21.0853 as f32, z: -588.6283 as f32 }, item2: rec.Vec3f { x: 72.0 as f32, y: 198.3507 as f32, z: -557.3717 as f32 } })
    shapes.tri_fill_si(mesh, 0, 0, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: -1.0 as f32 }, 1.0 as f32, 0.25 as f32, 0.25 as f32, 0.5 as f32, si)
    let z: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_SHADING_NORMAL + layout.VEC3F_Z)
    let dy: f32 = 198.3507 as f32 - 21.0853 as f32
    let ny: f32 = -180.0 as f32 * (-557.3717 as f32 - -588.6283 as f32)
    let nz: f32 = 180.0 as f32 * dy
    let yy: f32 = ny * ny
    let l: f32 = ffi.sqrt_f32(yy + (nz * nz))
    ffi.lml_test_record(mem.literal("parity/tri_emitter_normal"), (z == (nz / l)) as i32)
    codec.write_vec3f_array3(points, rec.Vec3fArray3 { item0: rec.Vec3f { x: 1.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, item1: rec.Vec3f { x: 8.6736174e-19 as f32, y: 0.0 as f32, z: 1.0 as f32 }, item2: rec.zero_vec3f() })
    shapes.tri_fill_si(mesh, 0, 0, rec.Vec3f { x: -1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 1.0 as f32, 0.25 as f32, 0.25 as f32, 0.5 as f32, si)
    let edge_z: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_NORMAL + layout.VEC3F_Z)
    let sqrt2: f32 = ffi.sqrt_f32(2.0 as f32)
    ffi.lml_test_record(mem.literal("parity/tri_normal_edges"), (edge_z == (-8.6736174e-19 as f32 / sqrt2)) as i32)
}

fn test_fix10_tri_n_bump_tan() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let si_no_n: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let si_has_n: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let si_hit1: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let si_hit2: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let pts: usize = mem.stack(36, 4)
    let nrms: usize = mem.stack(36, 4)
    let zero_uvs: usize = mem.stack(24, 4)
    let idxs: usize = mem.stack(12, 4)
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE as i64 as usize)
    let v0: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, 0.0 as f32)
    let v1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, 0.0 as f32)
    let v2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    let nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    codec.write_vec3f(pts, v0)
    codec.write_vec3f(pts + layout.VEC3F_SIZE, v1)
    codec.write_vec3f(pts + 2 as usize * layout.VEC3F_SIZE, v2)
    let n1p: usize = nrms + layout.VEC3F_SIZE
    let n2p: usize = nrms + 2 as usize * layout.VEC3F_SIZE
    codec.write_vec3f(nrms, nz)
    codec.write_vec3f(n1p, nz)
    codec.write_vec3f(n2p, nz)
    mem.store_i32(idxs, 0)
    mem.store_i32(idxs + 4, 1)
    mem.store_i32(idxs + 8, 2)
    let mf3: usize = mesh + layout.PBRT_TRI_MESH_NORMALS
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS, 3)
    mem.store_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS, 1)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, pts)
    mem.store_usize(mf3, 0)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_INDICES, idxs)
    let ro: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let h1: i32 = shapes.tri_intersect(mesh, 7, 0, ro, rd, 10.0 as f32, si_hit1)
    let f11_1: i32 = mem.load_i32(si_hit1 + layout.SURFACE_INTERACTION_MESH)
    mem.store_usize(mf3, nrms)
    let h2: i32 = shapes.tri_intersect(mesh, 7, 0, ro, rd, 10.0 as f32, si_hit2)
    let f11_2: i32 = mem.load_i32(si_hit2 + layout.SURFACE_INTERACTION_MESH)
    let ok_h1: bool = h1 != 0
    let ok_h2: bool = h2 != 0
    let ok_flag0: bool = f11_1 == 7
    let ok_flag1: bool = f11_2 == 1073741831
    let tilt: rec.Vec3f = linalg_shims.vec3_make(-0.22165325 as f32, 0.01975128 as f32, 0.8812256 as f32)
    codec.write_vec3f(nrms, tilt)
    codec.write_vec3f(n1p, tilt)
    codec.write_vec3f(n2p, tilt)
    let tilt_hit: i32 = shapes.tri_intersect(mesh, 7, 0, ro, rd, 10.0 as f32, si_hit2)
    let tilt_z: f32 = mem.load_f32(si_hit2 + layout.SURFACE_INTERACTION_SHADING_NORMAL + layout.VEC3F_Z)
    let xx: f32 = -0.22165325 as f32 * -0.22165325 as f32
    let yy: f32 = 0.01975128 as f32 * 0.01975128 as f32
    let zz: f32 = 0.8812256 as f32 * 0.8812256 as f32
    let length: f32 = ffi.sqrt_f32((xx + yy) + zz)
    ffi.lml_test_record(mem.literal("parity/triangle_shading_normal"), (tilt_z == (0.8812256 as f32 / length)) as i32 & tilt_hit)
    codec.write_vec3f(nrms, nz)
    codec.write_vec2f_array3(zero_uvs, rec.zero_vec2f_array3())
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_UV, zero_uvs)
    codec.write_vec3f(n1p, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 1.0 as f32 })
    codec.write_vec3f(n2p, rec.Vec3f { x: 0.0 as f32, y: 1.0 as f32, z: 1.0 as f32 })
    let h3: i32 = shapes.tri_intersect(mesh, 7, 0, ro, rd, 10.0 as f32, si_hit2)
    let du3: rec.Vec3f = codec.read_vec3f(si_hit2 + layout.SURFACE_INTERACTION_DNDU)
    let dv3: rec.Vec3f = codec.read_vec3f(si_hit2 + layout.SURFACE_INTERACTION_DNDV)
    let len_u: f32 = linalg_shims.vec3_len_sq(du3)
    let len_v: f32 = linalg_shims.vec3_len_sq(dv3)
    let unit_u: bool = len_u == 1.0 as f32
    let unit: bool = unit_u && (len_v == 1.0 as f32)
    let frame_ok: bool = (h3 != 0) && unit
    scene.scene_init(sc)
    scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_parity_fix10.pbrt"), mem.literal("WorldBegin\nTexture \"h_tex\" \"float\" \"bilerp\" \"float v00\" [ 0 ] \"float v10\" [ 0 ] \"float v01\" [ 1 ] \"float v11\" [ 1 ]\nMaterial \"diffuse\" \"texture displacement\" \"h_tex\"\nWorldEnd\n"))
    parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_parity_fix10.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_parity_fix10.pbrt"))
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    if !(nm >= 2) {
        ffi.lml_test_record(mem.literal("parity/fix10_tri_n_bump_sh_tan"), 0)
        scene.scene_free(sc)
        return
    }
    mem.fill(si_no_n, 0, layout.SURFACE_INTERACTION_SIZE as i64 as usize)
    let p0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let du4: rec.Vec3f = linalg_shims.vec3_make(4.0 as f32, 0.0 as f32, 0.0 as f32)
    let dv5: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 5.0 as f32, 0.0 as f32)
    let uv5: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32)
    let sa_ns: usize = si_no_n + layout.SURFACE_INTERACTION_SHADING_NORMAL
    codec.write_vec3f(si_no_n + layout.SURFACE_INTERACTION_P, p0)
    codec.write_vec3f(si_no_n + layout.SURFACE_INTERACTION_NORMAL, nz)
    codec.write_vec3f(sa_ns, nz)
    codec.write_vec3f(si_no_n + layout.SURFACE_INTERACTION_SHADING_DPDU, du4)
    codec.write_vec3f(si_no_n + layout.SURFACE_INTERACTION_SHADING_DPDV, dv5)
    codec.write_vec2f(si_no_n + layout.SURFACE_INTERACTION_UV, uv5)
    mem.store_i32(si_no_n + layout.SURFACE_INTERACTION_MATERIAL, 1)
    mem.store_i32(si_no_n + layout.SURFACE_INTERACTION_MESH, 0)
    let si_v: rec.SurfaceInteraction = codec.read_surface_interaction(si_no_n)
    codec.write_surface_interaction(si_has_n, si_v)
    let sb_dv: usize = si_has_n + layout.SURFACE_INTERACTION_SHADING_DPDV
    let sb_f11: usize = si_has_n + layout.SURFACE_INTERACTION_MESH
    mem.store_i32(sb_f11, 1073741824)
    codec.write_vec3f(sb_dv, rec.Vec3f { x: 0.0 as f32, y: 4.0 as f32, z: 0.0 as f32 })
    materials.apply_bump_map_diff(mats, nm, texs, si_no_n, rec.zero_texture_diffs())
    materials.apply_bump_map_diff(mats, nm, texs, si_has_n, rec.zero_texture_diffs())
    let sb_ns: usize = si_has_n + layout.SURFACE_INTERACTION_SHADING_NORMAL
    let nsa: rec.Vec3f = codec.read_vec3f(sa_ns)
    let nsb: rec.Vec3f = codec.read_vec3f(sb_ns)
    let slope_a: f32 = nsa.y / nsa.z
    let slope_b: f32 = nsb.y / nsb.z
    let ok_sa: bool = approx_f(slope_a, -0.2 as f32, 0.001 as f32)
    let ok_sb: bool = approx_f(slope_b, -0.25 as f32, 0.001 as f32)
    codec.write_surface_interaction(si_has_n, si_v)
    mem.store_i32(sb_f11, 1073741824)
    codec.write_vec3f(sb_dv, rec.Vec3f { x: 0.0 as f32, y: 4.0 as f32, z: 0.0 as f32 })
    codec.write_vec3f(si_has_n + layout.SURFACE_INTERACTION_DNDV, rec.Vec3f { x: 0.0 as f32, y: 2.0 as f32, z: 0.0 as f32 })
    materials.apply_bump_map_diff(mats, nm, texs, si_has_n, rec.zero_texture_diffs())
    let nsc: rec.Vec3f = codec.read_vec3f(sb_ns)
    let ok_sc: bool = approx_f(nsc.y / nsc.z, -0.2 as f32, 0.001 as f32)
    let c0: bool = ok_h1 && ok_h2
    let c1: bool = ok_flag0 && ok_flag1
    let c2: bool = ok_sa && ok_sb
    ffi.lml_test_record(mem.literal("parity/fix10_tri_n_bump_sh_tan"), ((((c0 && c1) && c2) && ok_sc) && frame_ok) as i32)
    scene.scene_free(sc)
}

fn test_fix11_halton_dp_and_filtersamp() {
    let samp: usize = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    let flt: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    let w_a: usize = mem.stack(4, 4)
    let w_b: usize = mem.stack(4, 4)
    let v0: f32 = sampling.halton_scrambled_radical_inverse(0, 17, 0)
    let v2: f32 = sampling.halton_scrambled_radical_inverse(2, 1990655, 0)
    let v10: f32 = sampling.halton_scrambled_radical_inverse(10, 123456, 0)
    let v11: f32 = sampling.halton_scrambled_radical_inverse(11, 123456, 0)
    let v128: f32 = sampling.halton_scrambled_radical_inverse(128, 123456, 0)
    let v2s7: f32 = sampling.halton_scrambled_radical_inverse(2, 123456, 7)
    let ok_v0: bool = v0 == 0.05531904 as f32
    let ok_v2: bool = v2 == 0.06485418 as f32
    let ok_v10: bool = v10 == 0.65512127 as f32
    let ok_v11: bool = v11 == 0.71128947 as f32
    let ok_v128: bool = v128 == 0.11518789 as f32
    let ok_v2s7: bool = v2s7 == 0.7896477 as f32
    film_camera.sampler_init(samp, 2, 64, 0)
    film_camera.sampler_set_resolution(samp, 1400, 1000)
    film_camera.sampler_start_pixel(samp, 5, 7, 3, 0)
    let d_p: usize = samp + layout.PBRT_SAMPLER_DIMENSION
    let d0: i32 = mem.load_i32(d_p)
    let ok_d0: bool = d0 == 2
    let p2d_a: rec.Vec2f = film_camera.sampler_get_pixel_2d(samp)
    let d1: i32 = mem.load_i32(d_p)
    let ok_d1: bool = d1 == 2
    let u_dim2: f32 = film_camera.sampler_get_1d(samp)
    let d2: i32 = mem.load_i32(d_p)
    let ok_d2: bool = d2 == 3
    let p2d_b: rec.Vec2f = film_camera.sampler_get_pixel_2d(samp)
    let ok_p2x: bool = p2d_a.x == p2d_b.x
    let ok_p2y: bool = p2d_a.y == p2d_b.y
    let hidx: i64 = mem.load_i64(samp + layout.PBRT_SAMPLER_INDEX)
    let exp_d2: f32 = sampling.halton_scrambled_radical_inverse(2, hidx, 0)
    let ok_ud2: bool = u_dim2 == exp_d2
    film_camera.filter_init_default(flt)
    let u_mid: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32)
    let gp: rec.Vec2f = film_camera.filter_sample(flt, u_mid, w_a)
    let gw: f32 = mem.load_f32(w_a)
    let ok_gx: bool = approx_f(gp.x, 0.0 as f32, 1e-6 as f32)
    let ok_gy: bool = approx_f(gp.y, 0.0 as f32, 1e-6 as f32)
    let ok_gw: bool = gw > 0.0 as f32
    mem.store_i32(flt + layout.PBRT_FILTER_KIND, 3)
    mem.store_f32(flt + layout.PBRT_FILTER_RADIUS_X, 2.0 as f32)
    mem.store_f32(flt + layout.PBRT_FILTER_RADIUS_Y, 2.0 as f32)
    mem.store_f32(flt + layout.PBRT_FILTER_PARAM_A, 0.33333334 as f32)
    mem.store_f32(flt + layout.PBRT_FILTER_PARAM_B, 0.33333334 as f32)
    film_camera.filter_sample(flt, u_mid, w_a)
    let u_lobe: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.01 as f32, y: 0.5 as f32 }, 0.5 as f32)
    film_camera.filter_sample(flt, u_lobe, w_b)
    let mw_c: f32 = mem.load_f32(w_a)
    let mw_l: f32 = mem.load_f32(w_b)
    let ok_mwc: bool = mw_c > 1.0 as f32
    let ok_mwl: bool = approx_f(mw_l, -mw_c, 1e-6 as f32)
    let r0: bool = ok_v0 && ok_v2
    let r1: bool = ok_v10 && ok_v11
    let r2: bool = ok_v128 && ok_v2s7
    let r3: bool = ok_d0 && ok_d1
    let r4: bool = ok_d2 && ok_p2x
    let r5: bool = ok_p2y && ok_ud2
    let r6: bool = ok_gx && ok_gy
    let r7: bool = ok_gw && ok_mwc
    let q0: bool = r0 && r1
    let q1: bool = r2 && r3
    let q2: bool = r4 && r5
    let q3: bool = r6 && r7
    let qa: bool = q0 && q1
    ffi.lml_test_record(mem.literal("parity/fix11_halton_dp_filtersamp"), ((qa && (q2 && q3)) && ok_mwl) as i32)
}

// Exact CPU v4 values, including the 100-stratum diffusion integrals.
fn test_v4_beam() {
    let exp: f32 = spectrum.fast_exp(1.0 as f32)
    let bb0: f32 = spectrum.blackbody(550.0 as f32, 2700.0 as f32)
    let bb1: f32 = spectrum.blackbody(550.0 as f32, 6500.0 as f32)
    let x: bool = exp == 2.7182817459106445 as f32
    let y: bool = bb0 == 146682134528.0 as f32
    let z: bool = bb1 == 43063091134464.0 as f32
    let xyz: bool = (x && y) && z
    let ms: f32 = bssrdf.beam_diffusion_ms(0.75 as f32, 0.25 as f32, 0.0 as f32, 1.5 as f32, 0.5 as f32)
    let ss: f32 = bssrdf.beam_diffusion_ss(0.75 as f32, 0.25 as f32, 0.0 as f32, 1.5 as f32, 0.5 as f32)
    let m: bool = ms == 0.013263914734125137 as f32
    let s: bool = ss == 0.005918567068874836 as f32
    let both: bool = m && s
    let fm1: f32 = bssrdf.fresnel_moment1(0.8 as f32)
    let fm2: f32 = bssrdf.fresnel_moment2(1.5 as f32)
    let fm1_hi: f32 = bssrdf.fresnel_moment1(1.5 as f32)
    let fm2_lo: f32 = bssrdf.fresnel_moment2(0.8 as f32)
    let fm1_ok: bool = fm1 == 0.026454585 as f32
    let fm2_ok: bool = fm2 == 0.15418339 as f32
    let fm1_hi_ok: bool = fm1_hi == 0.298297 as f32
    let fm_lo: bool = fm1_ok && (fm2_lo == 0.009560404 as f32)
    ffi.lml_test_record(mem.literal("parity/v4_planck_and_diffusion"), (xyz && ((fm_lo && (fm1_hi_ok && fm2_ok)) && both)) as i32)
}

// #322. The byte image and the preprocessed map must both produce
// v4's RGBIlluminantSpectrum at SampleUniform(.25).
fn sky_u8_case(encoding: i32, expected: rec.F32x4) -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    if ffi.lml_img_init(img, 1, 1, 3, 0, encoding) == 0 {
        return false
    }
    let rgb = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    mem.store_u8(rgb, 17)
    mem.store_u8(rgb + 1, 98)
    mem.store_u8(rgb + 2, 143)
    codec.write_pbrt_light(light, rec.zero_pbrt_light())
    mem.store_i32(light + layout.PBRT_LIGHT_KIND, 5)
    linalg_shims.xform_identity(light + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    mem.store_f32(light + layout.PBRT_LIGHT_SCALE, 1.0)
    mem.store_usize(light + layout.PBRT_LIGHT_AUX, img)
    let uv = rec.Vec2f { x: 0.5, y: 0.5 }
    let wavelengths = rec.F32x4 { x: 477.5, y: 595.0, z: 712.5, w: 830.0 }
    let raw = lights.image_infinite_le_uv(light, 0, uv, wavelengths)
    let wb = rec.Bounds3f {
        lo: rec.Vec3f { x: -1.0, y: -1.0, z: -1.0 },
        hi: rec.Vec3f { x: 1.0, y: 1.0, z: 1.0 }
    }
    light_setup.light_preprocess(light, 0, wb)
    let full = mem.load_usize(light + layout.PBRT_LIGHT_FULL_DISTRIBUTION)
    let packed = lights.image_infinite_le_uv(light, full, uv, wavelengths)
    let a = vec.pack_flagx4(vec.oeq_f32x4_to_flagx4(raw, expected))
    let b = vec.pack_flagx4(vec.oeq_f32x4_to_flagx4(packed, expected))
    lights.light_free(light)
    ffi.lml_img_free(img)
    return full != 0 && a == 15 && b == 15
}

fn test_sky_u8() {
    let linear = rec.F32x4 { x: 0.6231585741043091, y: 0.18555063009262085, z: 0.02510618232190609, w: 0.005225307308137417 }
    ffi.lml_test_record(mem.literal("parity/v4_sky_linear8"), sky_u8_case(0, linear) as i32)
    let srgb = rec.F32x4 { x: 0.2696145176887512, y: 0.05012635514140129, z: 0.007487831171602011, w: 0.0018207365646958351 }
    ffi.lml_test_record(mem.literal("parity/v4_sky_srgb8"), sky_u8_case(1, srgb) as i32)
}

// Scale the scene and direction independently, preserving the open endpoint
// and the self-intersection bound at one ulp above the quad.
fn blp_shadow_case(size: f32, speed: f32) -> bool {
    let p: usize = mem.stack(layout.HOT_BLP_SIZE, 8)
    let t: usize = mem.stack(8, 4)
    let u: usize = mem.stack(8, 4)
    let v: usize = mem.stack(8, 4)
    let h: f32 = 0.5 as f32 * size
    let x: f32 = 1.5 as f32 * size
    let z: f32 = 3.0 as f32 * size
    codec.write_vec3f(p + layout.HOT_BLP_P00, linalg_shims.vec3_make(h, -h, z))
    codec.write_vec3f(p + layout.HOT_BLP_P10, linalg_shims.vec3_make(x, -h, z))
    codec.write_vec3f(p + layout.HOT_BLP_P01, linalg_shims.vec3_make(h, h, z))
    codec.write_vec3f(p + layout.HOT_BLP_P11, linalg_shims.vec3_make(x, h, z))
    let ro = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 4.0 as f32 * size)
    let rd = linalg_shims.vec3_make(speed, 0.0 as f32, -speed)
    let distance: f32 = size / speed
    let next: f32 = ffi.lml_add_then_next_up(distance, 0.0 as f32)
    if shapes_ext.blp_intersect_hot(p, ro, rd, distance, t, u, v) != 0 {
        return false
    }
    if shapes_ext.blp_intersect_hot(p, ro, rd, next, t, u, v) != 1 {
        return false
    }
    if mem.load_f32(t) != distance || mem.load_f32(u) != 0.5 as f32 || mem.load_f32(v) != 0.5 as f32 {
        return false
    }
    let start = linalg_shims.vec3_make(size, 0.0 as f32, ffi.lml_add_then_next_up(z, 0.0 as f32))
    let normal = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -speed)
    return shapes_ext.blp_intersect_hot(p, start, normal, next, t, u, v) == 0
}

// A nearly folded patch. The ray starts below the plane and travels away.
fn blp_leaving_plane() -> bool {
    let p: usize = mem.stack(layout.HOT_BLP_SIZE, 8)
    let t: usize = mem.stack(8, 4)
    let u: usize = mem.stack(8, 4)
    let v: usize = mem.stack(8, 4)
    codec.write_vec3f(p + layout.HOT_BLP_P00, linalg_shims.vec3_make(-378.592316 as f32, -22.5966492 as f32, -157.57663 as f32))
    codec.write_vec3f(p + layout.HOT_BLP_P10, linalg_shims.vec3_make(-93.4702454 as f32, -22.5966492 as f32, -157.57663 as f32))
    codec.write_vec3f(p + layout.HOT_BLP_P01, linalg_shims.vec3_make(-378.592316 as f32, -22.5966492 as f32, -93.4702454 as f32))
    codec.write_vec3f(p + layout.HOT_BLP_P11, linalg_shims.vec3_make(-93.4702454 as f32, -22.5966492 as f32, -229.491196 as f32))
    let ro = linalg_shims.vec3_make(-244.832916 as f32, -22.5966835 as f32, -157.500732 as f32)
    let rd = linalg_shims.vec3_make(-248.19342 as f32, -42.0647964 as f32, -138.130966 as f32)
    return shapes_ext.blp_intersect_hot(p, ro, rd, mem.f32_from_bits(0x7f800000), t, u, v) == 0
}

fn test_blp_shadow() {
    let step: f32 = ffi.lml_ldexpf(1.0 as f32, -80)
    var i: i32 = 0
    var passed: bool = blp_leaving_plane()
    while i < 4 {
        let d: f32 = if i == 0 { 1.0 as f32 } else if i == 1 { 1024.0 as f32 } else if i == 2 { step } else { 1.0 as f32 / step }
        let a = blp_shadow_case(1.0 as f32, d)
        let b = blp_shadow_case(d, 1.0 as f32)
        let c = blp_shadow_case(d, d)
        passed = passed && a && b && c
        i = i + 1
    }
    ffi.lml_test_record(mem.literal("parity/v4_patch_shadow_scale"), passed as i32)
}

fn v4_root_case(speed: f32) -> bool {
    let t: usize = mem.stack(8, 4)
    let u: usize = mem.stack(8, 4)
    let v: usize = mem.stack(8, 4)
    let ro: rec.Vec3f = vec.with_vec3f_2(rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 0.1875 as f32)
    let rd = linalg_shims.vec3_make(-speed, speed, 0.0 as f32)
    let n: i32 = shapes_ext.blp_intersect_hot(fixtures.fp_saddle(), ro, rd, 1.0 as f32 / speed, t, u, v)
    var ok_value: bool = false
    if n == 2 {
        let raw = codec.read_f32x2(t)
        let ts = rec.F32x2 { x: raw.x * speed, y: raw.y * speed }
        let us: rec.F32x2 = codec.read_f32x2(u)
        let vs: rec.F32x2 = codec.read_f32x2(v)
        let ordered: rec.Flagx2 = vec.oeq_f32x2_to_flagx2(ts, rec.F32x2 { x: 0.25 as f32, y: 0.75 as f32 })
        let reverse: rec.Flagx2 = vec.oeq_f32x2_to_flagx2(us, rec.F32x2 { x: 0.75 as f32, y: 0.25 as f32 })
        let same: rec.Flagx2 = vec.oeq_f32x2_to_flagx2(vs, ts)
        let b: rec.Flagx2 = vec.and_flagx2(vec.and_flagx2(ordered, reverse), same)
        let sorted: bool = b.x && b.y
        let m: i32 = shapes_ext.blp_intersect_hot(fixtures.fp_saddle(), ro, rd, 0.75 as f32 / speed, t, u, v)
        let one: bool = m == 1
        let k: i32 = shapes_ext.blp_intersect_hot(fixtures.fp_saddle(), ro, rd, 0.25 as f32 / speed, t, u, v)
        let pass: bool = (one && (k == 0)) && sorted
        ok_value = pass
    } else {
        ok_value = false
    }
    return ok_value
}

// The ray hits z = u*v at t = u = 1/2. Rounding the entire
// discriminant once moves both FP64 values one ULP up.
fn v4_rounded_root() -> bool {
    let t = mem.stack(8, 4)
    let u = mem.stack(8, 4)
    let v = mem.stack(8, 4)
    let y = 1.0 as f32 / 5.0 as f32
    let z = 5.0 as f32 / 7.0 as f32
    let ro = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, z)
    let rd = linalg_shims.vec3_make(1.0 as f32, y, 0.5 as f32 * y - 2.0 as f32 * z)
    // The next representable value is an open bound. A one-ULP error loses the hit.
    let limit = ffi.lml_next_float_up(0.5 as f32)
    if shapes_ext.blp_intersect_hot(fixtures.fp_saddle(), ro, rd, limit, t, u, v) != 1 {
        return false
    }
    return mem.load_f32(t) == 0.5 as f32 && mem.load_f32(u) == 0.5 as f32
}

fn test_v4_roots() {
    let step = ffi.lml_ldexpf(1.0 as f32, -80)
    let unit = v4_root_case(1.0 as f32)
    let slow = v4_root_case(step)
    let fast = v4_root_case(1.0 as f32 / step)
    ffi.lml_test_record(mem.literal("parity/v4_sorted_patch_roots"), (unit && slow && fast && v4_rounded_root()) as i32)
}

fn test_v4_cdf() {
    let pc: usize = mem.stack(layout.PIECEWISE_CONSTANT2D_SIZE, 8)
    let pdf: usize = mem.stack(4, 4)
    let init: i32 = light_setup.pc2d_init(pc, fixtures.fp_weights(), 2, 2)
    var pass: bool = false
    if init != 0 {
        var i: i32 = 0
        var ok_value: bool = true
        var still: bool = false
        loop {
            let ix: i32 = i & 31
            let iy: i32 = (i as u32 >> 5 as u32) as i32
            let fx: f32 = ix as u32 as f32
            let fy: f32 = iy as u32 as f32
            let xx: f32 = fx + 0.5 as f32
            let yy: f32 = fy + 0.5 as f32
            let x: f32 = xx * 0.03125 as f32
            let y: f32 = yy * 0.03125 as f32
            let q: rec.Vec2f = rec.Vec2f { x, y: 0.0 }
            let uv: rec.Vec2f = vec.with_vec2f_1(q, y)
            let p: rec.Vec2f = lights.pc2d_sample(pc, uv, pdf)
            let s: f32 = mem.load_f32(pdf)
            let e: f32 = lights.pc2d_pdf(pc, p)
            let row0: bool = iy as u32 < 16 as u32
            let w0: f32 = if ix as u32 < 8 as u32 { 0.5 as f32 } else { 1.5 as f32 }
            let want: f32 = if row0 { w0 } else { 2.0 as f32 }
            let same: bool = s == e
            still = ok_value && (same && (s == want))
            let inc: i32 = i + 1
            if !(inc as u32 < 1024 as u32) {
                break
            }
            i = inc
            ok_value = still
        }
        lights.pc2d_free(pc)
        pass = still
    } else {
        pass = false
    }
    ffi.lml_test_record(mem.literal("parity/v4_conditional_cdf"), pass as i32)
}

fn check_hdr_edge(w: i32, h: i32) -> bool {
    let map_value: usize = mem.stack(layout.PIECEWISE_CONSTANT2D_SIZE, 8)
    let pdf: usize = mem.stack(4, 4)
    let r: i32 = light_setup.pc2d_init(map_value, fixtures.hdr_row(), w, h)
    var pass: bool = false
    if r == 0 {
        pass = false
        return pass
    }
    let u0: rec.Vec2f = lights.pc2d_sample(map_value, rec.Vec2f { x: 7.450581e-9 as f32, y: 7.450581e-9 as f32 }, pdf)
    let p0: f32 = mem.load_f32(pdf)
    let q0: f32 = lights.pc2d_pdf(map_value, u0)
    let e0: bool = p0 == q0
    let pos: bool = p0 > 0.0 as f32
    let u1: rec.Vec2f = lights.pc2d_sample(map_value, rec.Vec2f { x: 0.99999994 as f32, y: 0.99999994 as f32 }, pdf)
    let p1: f32 = mem.load_f32(pdf)
    let q1: f32 = lights.pc2d_pdf(map_value, u1)
    let horizontal: bool = h == 1
    let coord: f32 = if horizontal { u1.x } else { u1.y }
    let rounded: bool = coord == (2.0 as f32 / (if horizontal { w } else { h }) as f32)
    let e1: bool = rounded && (q1 == 0.0 as f32)
    let valid: bool = pos && ((p0 * 67108864.0 as f32) == p1)
    let ok_value: bool = valid && (e0 && e1)
    lights.pc2d_free(map_value)
    pass = ok_value
    return pass
}

fn test_hdr_edges() {
    let a: bool = check_hdr_edge(4, 1)
    let b: bool = check_hdr_edge(1, 4)
    let c: bool = check_hdr_edge(65, 1)
    let d: bool = check_hdr_edge(1, 65)
    let plain: bool = a && b
    ffi.lml_test_record(mem.literal("parity/hdr_cdf_edges"), (plain && (c && d)) as i32)
}

// v4 Sample multiplies 1D PDFs. PDF(uv) uses one division, even in the same cell.
fn test_env_density() {
    let map_value: usize = mem.stack(layout.PIECEWISE_CONSTANT2D_SIZE, 8)
    let pdf: usize = mem.stack(4, 4)
    let rc: i32 = light_setup.pc2d_init(map_value, fixtures.edge_grid(), 2, 2)
    var pass: bool = false
    if rc != 0 {
        let uv: rec.Vec2f = lights.pc2d_sample(map_value, rec.Vec2f { x: 0.125 as f32, y: 0.125 as f32 }, pdf)
        let sample: f32 = mem.load_f32(pdf)
        let lookup: f32 = lights.pc2d_pdf(map_value, uv)
        let a: bool = sample == 0.923077 as f32
        let ok_value: bool = a && (lookup == 0.9230769 as f32)
        lights.pc2d_free(map_value)
        pass = ok_value
    } else {
        pass = false
    }
    ffi.lml_test_record(mem.literal("parity/v4_sample_pdf"), pass as i32)
}

// A single bright texel at (1,0) or (3,0). SampleLi and SampleLe must
// read the black neighbor at x=0.5 or the octahedral seam at x=1.
fn check_env_boundary(x: i32) -> bool {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let lt: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let le: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    let rc: i32 = ffi.lml_img_init(img, 4, 4, 3, 2, 0)
    if rc == 0 {
        return false
    }
    ffi.lml_img_set_channel(img, x, 0, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img, x, 0, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img, x, 0, 2, 1.0 as f32)
    codec.write_pbrt_light(lt, rec.zero_pbrt_light())
    mem.store_i32(lt, 5)
    linalg_shims.xform_identity(lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_usize(lt + layout.PBRT_LIGHT_AUX, img)
    light_setup.light_preprocess(lt, 0, rec.zero_bounds3f())
    let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(0.25 as f32)
    let lam: rec.F32x4 = sw.lambda
    let center: rec.LightLiSample = lights.light_sample_li(lt, 0, rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32, lam, 0)
    let bright: bool = center.radiance.x > 0.0 as f32
    var mode: i32 = 0
    var sofar: bool = bright
    var pass: bool = false
    loop {
        let s: rec.LightLiSample = lights.light_sample_li(lt, 0, rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.99999994 as f32, y: 0.5 as f32 }, 0.5 as f32, lam, mode)
        let pdf_ok: bool = s.pdf == 1.2732395 as f32
        let positive: bool = pdf_ok && (s.valid == 1)
        let zero: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(s.radiance, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
        let black: bool = vec.and_all(zero)
        pass = (black && positive) && sofar
        if mode != 0 {
            break
        }
        mode = 1
        sofar = pass
    }
    codec.write_light_le_sample(le, rec.zero_light_le_sample())
    let ok_value: i32 = bdpt.light_sample_le(lt, 0, rec.Vec2f { x: 0.99999994 as f32, y: 0.5 as f32 }, rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, 0.5 as f32, lam, le)
    let out: rec.LightLeSample = codec.read_light_le_sample(le)
    let dir_ok: bool = out.direction_pdf == 1.2732395 as f32
    let dark: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(out.radiance, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let all_value: bool = vec.and_all(dark)
    let result: bool = pass && ((dir_ok && (ok_value == 1)) && all_value)
    lights.light_free(lt)
    ffi.lml_img_free(img)
    return result
}

// Reproduce the same sensor values independently of path sampling. The
// statistics see only hits, before multiplication by signed filter weights.
fn test_gbuffer_samples() {
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let pixel: usize = mem.stack(layout.G_PIXEL_SIZE, 8)
    let v: usize = mem.stack(layout.VISIBLE_SIZE, 16)
    codec.write_pbrt_film(film, rec.zero_pbrt_film())
    codec.write_gpixel(pixel, rec.zero_gpixel())
    codec.write_visible(v, rec.zero_visible())
    mem.store_i32(film, 1)
    mem.store_usize(film + layout.PBRT_FILM_AUX, pixel)
    let swl: rec.SampledWavelengths = vec.with_sampled_wavelengths_0(rec.SampledWavelengths { lambda: rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, density: rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 } }, rec.F32x4 { x: 360.0 as f32, y: 361.0 as f32, z: 362.0 as f32, w: 363.0 as f32 })
    gbuffer.gbuffer_add(film, v, 0, 0, fixtures.gb_lut(), rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, swl, 1.0 as f32, 1.0 as f32, 128.0 as f32)
    mem.store_i32(v, 1)
    gbuffer.gbuffer_add(film, v, 0, 0, fixtures.gb_lut(), rec.F32x4 { x: 0.0 as f32, y: 2.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, swl, 1.0 as f32, 1.0 as f32, 128.0 as f32)
    gbuffer.gbuffer_add(film, v, 0, 0, fixtures.gb_lut(), rec.F32x4 { x: 0.0 as f32, y: 4.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, swl, -0.5 as f32, 1.0 as f32, 128.0 as f32)
    gbuffer.gbuffer_add(film, v, 0, 0, fixtures.gb_lut(), rec.F32x4 { x: 0.0 as f32, y: 6.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, swl, 0.25 as f32, 1.0 as f32, 128.0 as f32)
    let state: rec.GPixel = codec.read_gpixel(pixel)
    let w_ok: bool = state.weight == 0.75
    let n_ok: bool = state.samples == 3
    let m_ok: bool = state.mean.item1 == 4.0 as f32
    let s_ok: bool = state.s.item1 == 8.0 as f32
    let a: bool = w_ok && n_ok
    ffi.lml_test_record(mem.literal("parity/gbuffer_samples"), (a && (m_ok && s_ok)) as i32)
}

// The x row scales by two, the z row only translates. Only a lossless
// translation may drop its point error, even in a mixed transform.
fn geometry_ray_axis(z: f32, shift: f32, exact: bool, along_x: bool) -> bool {
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let ro = mem.stack(layout.VEC3F_SIZE, 16)
    let rd = mem.stack(layout.VEC3F_SIZE, 16)
    let limit = mem.stack(8, 8)
    linalg_shims.xform_translate(linalg_shims.vec3_make(0.0, 0.0, shift), xf)
    mem.store_f32(xf, 2.0)
    let o = linalg_shims.vec3_make(1.0, 0.0, z)
    let d = if along_x { linalg_shims.vec3_make(1.0, 0.0, 0.0) } else { linalg_shims.vec3_make(0.0, 0.0, 1.0) }
    let dt = linalg_shims.mat4_apply_geometry_ray(xf, o, d, 8.0, ro, rd, limit)
    let p = codec.read_vec3f(ro)
    let t = mem.load_f32(limit)
    if exact {
        return p.z == z + shift && dt == 0.0 && t == 8.0
    }
    linalg_shims.mat4_apply_ray_tmax(xf, o, d, 8.0, ro, rd, limit)
    let ref_p = codec.read_vec3f(ro)
    let expected = if along_x { z + shift } else { ref_p.z }
    return dt > 0.0 && mem.load_f32(limit) == t && expected == p.z
}

fn test_geometry_ray_axes() {
    let eps: f32 = ffi.lml_next_float_up(1.0) - 1.0
    let large: f32 = 1.0 as f32 / eps
    let prev = ffi.lml_next_float_down(1.0)
    let high: f32 = ffi.lml_next_float_down(mem.f32_from_bits(0x7f800000)) * 0.75
    let a = geometry_ray_axis(0.5, large, false, false)
    let b = geometry_ray_axis(large, 0.75, false, false)
    let c = geometry_ray_axis(prev, large, false, false)
    let d = geometry_ray_axis(1.0, large, true, false)
    let e = geometry_ray_axis(1.0, large, false, true)
    let f = geometry_ray_axis(high, 0.0, true, false)
    let g = geometry_ray_axis(high, -high, true, false)
    ffi.lml_test_record(mem.literal("parity/geometry_ray_axes"), (a && b && c && d && e && f && g) as i32)
}

fn instance_limit(s: f32) -> f32 {
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let ro = mem.stack(layout.VEC3F_SIZE, 16)
    let rd = mem.stack(layout.VEC3F_SIZE, 16)
    let limit = mem.stack(8, 8)
    linalg_shims.xform_scale(s, s, s, xf)
    let o = linalg_shims.vec3_make(0.0, 0.0, 4.0)
    let d = linalg_shims.vec3_make(0.0, 2.0, -4.0)
    linalg_shims.mat4_apply_ray_tmax(xf, o, d, 1.0, ro, rd, limit)
    return mem.load_f32(limit)
}

fn test_instance_scale() {
    let small = mem.f32_from_bits(0x17800000)
    let reference = instance_limit(1.0)
    let valid = reference > 0.0 && reference < 1.0
    let same = instance_limit(small) == reference && instance_limit(1.0 as f32 / small) == reference
    ffi.lml_test_record(mem.literal("parity/instance_ray_scale"), (valid && same) as i32)
}

fn test_exp_rounding() {
    let d0: f32 = sampling.sample_exponential(1.1920929e-7 as f32, 1.0 as f32)
    let p0: bool = mem.f32_bits(d0) == 0x34000001
    let d1: f32 = sampling.sample_exponential(0.22053862 as f32, 1.0 as f32)
    let p1: bool = mem.f32_bits(d1) == 0x3e7f21bd
    let d2: f32 = sampling.sample_exponential(0.4445424 as f32, 1.0 as f32)
    let p2: bool = mem.f32_bits(d2) == 0x3f1684be
    let d3: f32 = sampling.sample_exponential(0.6650848 as f32, 1.0 as f32)
    let p3: bool = mem.f32_bits(d3) == 0x3f8c0430
    let a: bool = p0 && p1
    let b: bool = p2 && p3
    // 2^-65 gives a nonzero distance even though 1-u rounds to one.
    let u: f32 = mem.f32_from_bits(0x1f000000)
    let direct: f32 = sampling.sample_exponential(u, 2.0 as f32)
    let inverse: f32 = sampling.sample_exponential_with_inv_rate(u, 0.5 as f32)
    let ref: f32 = u * 0.5 as f32
    let rate_ok: bool = direct == ref
    let both: bool = rate_ok && (inverse == ref)
    ffi.lml_test_record(mem.literal("parity/exponential_rounding"), ((a && b) && both) as i32)
}

fn test_fp_math() {
    let t: f32 = sampling.sample_exponential_with_inv_rate(0.99999994 as f32, 1.0 as f32)
    let a = mem.f32_bits(t) == 0x41851592
    // Exactly one corresponds to an infinite flight in the CPU integrator.
    let edge = sampling.sample_exponential_with_inv_rate(1.0 as f32, 0.5 as f32)
    let direct_edge = sampling.sample_exponential(1.0 as f32, 2.0 as f32)
    let both = a && mem.f32_bits(edge) == 0x7f800000 && mem.f32_bits(direct_edge) == 0x7f800000
    let dt: f32 = sampling.sample_exponential(0.5 as f32, 2.938736e-39 as f32)
    let direct: bool = approx_f(dt * 2.938736e-39 as f32, 0.6931472 as f32, 1.1920929e-7 as f32)
    ffi.lml_test_record(mem.literal("parity/full_exponential_tail"), (both && direct) as i32)
    let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lams: rec.F32x4 = sw.lambda
    let bb: rec.F32x4 = media.blackbody_spec4(lams, 1600.0 as f32)
    let ref: f32 = spectrum.blackbody_normalized(lams.x, 1600.0 as f32)
    let bbok: bool = bb.x == ref
    let raw: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(rec.RGBSigmoidPoly { a: 0.0 as f32, b: 0.0 as f32, c: -0.57735026 as f32 }, lams)
    let bake: rec.F32x4 = spectrum.rgb_poly4_eval(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: -0.57735026 as f32, w: 1.0 as f32 }, lams)
    let same: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(raw, bake)
    let exact: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(raw, rec.F32x4 { x: 0.25 as f32, y: 0.25 as f32, z: 0.25 as f32, w: 0.25 as f32 })
    let all_value: bool = vec.and_all(vec.and_flagx4(same, exact))
    ffi.lml_test_record(mem.literal("parity/spectral_sqrt_and_blackbody"), (all_value && bbok) as i32)
}

// Non-neutral ACES2065-1 radiance needs both its own reconstruction
// table and D60. A maximum of 0.5 fixes the spectrum scale at 1.
fn check_aces_env(size: i32) -> bool {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let lt: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    codec.write_pbrt_light(lt, rec.zero_pbrt_light())
    let rc: i32 = ffi.lml_img_init(img, size, size, 3, 2, 0)
    if rc == 0 {
        return false
    }
    mem.store_i32(img + layout.PBRT_IMAGE_COLOR_SPACE, 4)
    let rgb: rec.Vec3f = linalg_shims.vec3_make(0.5 as f32, 0.25 as f32, 0.125 as f32)
    let data_value: usize = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    let n: i32 = size * size
    var i: i32 = 0
    loop {
        codec.write_vec3f(data_value + i as usize * layout.VEC3F_SIZE, rgb)
        let next: i32 = i + 1
        if !(next as u32 < n as u32) {
            break
        }
        i = next
    }
    mem.store_i32(lt, 5)
    linalg_shims.xform_identity(lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
    mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    mem.store_usize(lt + layout.PBRT_LIGHT_AUX, img)
    light_setup.light_preprocess(lt, 0, rec.zero_bounds3f())
    let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(0.25 as f32)
    let lam: rec.F32x4 = sw.lambda
    let cs: usize = spectrum.colorspace_get_named(mem.literal("aces2065-1"))
    let table: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_SPECTRUM_TABLE)
    let white: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    let poly: rec.RGBSigmoidPoly = spectrum.rgb2spec_eval(table, rgb)
    let raw: rec.F32x4 = spectrum.rgb_sigmoid_poly_sample4(poly, lam)
    let d60: rec.F32x4 = spectrum.densely_sampled_eval4(white, lam)
    let expected: rec.F32x4 = vec.fmul_f32x4(raw, d60)
    let s: rec.LightLiSample = lights.light_sample_li(lt, 0, rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.125 as f32, y: 0.25 as f32 }, 0.5 as f32, lam, 0)
    let le: rec.F32x4 = lights.light_le(lt, s.wi, lam)
    let eq_i: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(s.radiance, expected)
    let ok_value: bool = vec.and_all(vec.and_flagx4(eq_i, vec.oeq_f32x4_to_flagx4(le, expected)))
    lights.light_free(lt)
    ffi.lml_img_free(img)
    return ok_value
}

// 4096 texels triggered the old Half packing. Left and right luminances
// are in a 1:2 ratio, with values that cannot be represented in Half.
fn test_fp_env() {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let lt: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    codec.write_pbrt_light(lt, rec.zero_pbrt_light())
    let rc: i32 = ffi.lml_img_init(img, 64, 64, 3, 2, 0)
    var ok_value: bool = false
    if rc != 0 {
        var i: i32 = 0
        loop {
            let x: i32 = i & 63
            let y: i32 = (i as u32 >> 6 as u32) as i32
            let v: f32 = if x as u32 < 32 as u32 { 1.0002441 as f32 } else { 2.0004883 as f32 }
            ffi.lml_img_set_channel(img, x, y, 0, v)
            ffi.lml_img_set_channel(img, x, y, 1, v)
            ffi.lml_img_set_channel(img, x, y, 2, v)
            let next: i32 = i + 1
            if !(next as u32 < 4096 as u32) {
                break
            }
            i = next
        }
        mem.store_i32(lt, 5)
        linalg_shims.xform_identity(lt + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
        mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
        mem.store_usize(lt + layout.PBRT_LIGHT_AUX, img)
        light_setup.light_preprocess(lt, 0, rec.zero_bounds3f())
        let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(0.25 as f32)
        let lam: rec.F32x4 = sw.lambda
        let s: rec.LightLiSample = lights.light_sample_li(lt, 0, rec.zero_vec3f(), rec.zero_vec3f(), rec.Vec2f { x: 0.125 as f32, y: 0.25 as f32 }, 0.5 as f32, lam, 0)
        let pdf: f32 = s.pdf
        let query: f32 = lights.light_pdf_li(lt, rec.zero_vec3f(), rec.zero_vec3f(), rec.zero_vec3f(), s.wi, 0, rec.zero_vec2f())
        let match_value: bool = pdf == query
        let density: bool = approx_f(pdf, 0.053051647 as f32, 1e-7 as f32)
        let rgb: rec.Vec3f = linalg_shims.vec3_make(1.0002441 as f32, 1.0002441 as f32, 1.0002441 as f32)
        let ref: rec.F32x4 = materials.rgb_to_illuminant_spec4(rgb, lam)
        let color: bool = vec.and_all(vec.oeq_f32x4_to_flagx4(s.radiance, ref))
        let m: bool = match_value && density
        let right: rec.Vec3f = env_map.equal_area_square_to_sphere(rec.Vec2f { x: 0.75 as f32, y: 0.25 as f32 })
        let le: rec.F32x4 = lights.light_le(lt, right, lam)
        let rgb2: rec.Vec3f = linalg_shims.vec3_make(2.0004883 as f32, 2.0004883 as f32, 2.0004883 as f32)
        let bright: rec.F32x4 = materials.rgb_to_illuminant_spec4(rgb2, lam)
        let direct: bool = vec.and_all(vec.oeq_f32x4_to_flagx4(le, bright))
        let pass: bool = m && (direct && color)
        lights.light_free(lt)
        ffi.lml_img_free(img)
        ok_value = pass
    } else {
        ok_value = false
    }
    ffi.lml_test_record(mem.literal("parity/fp32_environment_rgb_and_density"), ok_value as i32)
}

fn check_fp_hit(bvh_2: usize, x: f32, y: f32, z: f32, lid: i32, expected_face: i32) -> bool {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let o: rec.Vec3f = linalg_shims.vec3_make(x, y, 2.0 as f32)
    let d: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let hit: i32 = bvh.bvh_intersect(bvh_2, o, d, 8.0 as f32, si)
    if hit == 0 {
        return false
    }
    let actual: f32 = mem.load_f32(si + layout.SURFACE_INTERACTION_P + layout.VEC3F_Z)
    let id: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT)
    let a: bool = approx_f(actual, z, 2e-6 as f32)
    let face: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_FACE)
    return a && (id == lid) && (expected_face < 0 || face == expected_face)
}

// At the same (u,v), SampleLe, PDF_Le, SampleLi and PDF_Li must use
// the local area measure. Place the reference one unit along the normal.
fn check_fp_area(lights_2: usize, idx: i64, area_pdf: f32, uv: rec.Vec2f) -> bool {
    let le: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    let pp: usize = mem.stack(4, 4)
    let pd: usize = mem.stack(4, 4)
    let lt: usize = lights_2 + idx as usize * layout.PBRT_LIGHT_SIZE
    let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(0.25 as f32)
    let lam: rec.F32x4 = sw.lambda
    let rc: i32 = bdpt.light_sample_le(lt, 0, uv, uv, 0.5 as f32, lam, le)
    if rc == 0 {
        return false
    }
    let s: rec.LightLeSample = codec.read_light_le_sample(le)
    let p: rec.Vec3f = s.point
    let n: rec.Vec3f = s.normal
    let pos: f32 = s.position_pdf
    bdpt.light_pdf_le(lt, p, n, s.direction, 1, pp, pd, s.uv)
    let qp: f32 = mem.load_f32(pp)
    let qd: f32 = mem.load_f32(pd)
    let ref: rec.Vec3f = linalg_shims.vec3_add(p, n)
    let li: rec.LightLiSample = lights.light_sample_li(lt, 0, ref, n, uv, 0.5 as f32, lam, 0)
    let pdf: f32 = li.pdf
    let pdf2: f32 = lights.light_pdf_li(lt, ref, p, n, li.wi, 0, s.uv)
    let a: bool = approx_f(pos, area_pdf, 2e-6 as f32)
    let b: bool = approx_f(s.direction_pdf, qd, 2e-6 as f32)
    let expected: f32 = if idx == 2 { 1.1879487 as f32 } else { area_pdf }
    let c: bool = approx_f(pdf, expected, 8e-6 as f32)
    let e: bool = approx_f(pdf, pdf2, 2e-6 as f32)
    let f: bool = pos == qp
    let ab: bool = a && b
    return (ab && (c && e)) && f
}

// After Scale(2,1,1), half of the weight is on (0,0,2) and half
// on (0.5,0,0). Normalize only their sum: ns = (1,0,4)/sqrt(17).
// Without the scale, the expected z:x ratio is 2:1 instead.
fn check_normal_weights(bvh_2: usize, x: f32, ratio: f32) -> bool {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let ro: rec.Vec3f = linalg_shims.vec3_make(x, 0.25 as f32, 1.0 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    let hit: i32 = bvh.bvh_intersect(bvh_2, ro, rd, 2.0 as f32, si)
    if hit == 0 {
        return false
    }
    let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
    let nx: f32 = n.x
    let nz: f32 = n.z
    let root: f32 = ffi.sqrt_f32((ratio * ratio) + 1.0 as f32)
    let rx: f32 = 1.0 as f32 / root
    let rz: f32 = ratio / root
    let xok: bool = approx_f(nx, rx, 1e-6 as f32)
    let zok: bool = approx_f(nz, rz, 1e-6 as f32)
    let normal: bool = xok && zok
    let mesh: i32 = mem.load_i32(si + layout.SURFACE_INTERACTION_MESH)
    let tri: bool = mesh >= 0
    let u: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDU)
    let v: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDV)
    let target: f32 = 2.0 as f32 / ratio
    let ex: f32 = if tri { target } else { target * 0.5 as f32 }
    let ez: f32 = if tri { -2.0 as f32 } else { -1.0 as f32 }
    let ux_ok: bool = u.x == ex
    let u_ok: bool = ux_ok && (u.z == ez)
    let v2: f32 = linalg_shims.vec3_len_sq(v)
    let partials: bool = u_ok && (v2 == 0.0 as f32)
    let g: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDU)
    let ss: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU)
    let gx: f32 = g.x
    let sx: f32 = ss.x
    let flat: bool = g.z == 0.0 as f32
    let expected_geom: f32 = if tri { ratio * 0.5 as f32 } else { 1.0 as f32 }
    let geometry: bool = flat && (gx == expected_geom)
    let sx_n: f32 = sx * nx
    let orthogonal: bool = approx_f(sx_n + (ss.z * nz), 0.0 as f32, 1e-6 as f32)
    let proj: f32 = gx * nz
    let expected_x: f32 = if tri { proj * nz } else { proj }
    let rotated: bool = approx_f(sx, expected_x, 2e-6 as f32)
    return normal && (partials && (geometry && (orthogonal && rotated)))
}

// The X component cancels exactly when each product rounds separately.
// Rotating the second patch's parameterization checks the other tangent.
fn check_patch_tangent(bvh_2: usize, x: f32, y: f32, use_v: bool) -> bool {
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let ro: rec.Vec3f = linalg_shims.vec3_make(x, y, 1.0 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
    if bvh.bvh_intersect(bvh_2, ro, rd, 2.0 as f32, si) == 0 {
        return false
    }
    let offset: usize = if use_v { layout.SURFACE_INTERACTION_SHADING_DPDV } else { layout.SURFACE_INTERACTION_SHADING_DPDU }
    let t: rec.Vec3f = codec.read_vec3f(si + offset)
    let valid: bool = approx_f(linalg_shims.vec3_len_sq(t), 25.0 as f32, 0.000030517578125 as f32)
    return (t.x == 0.0 as f32) && valid
}

fn test_normal_weights() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let w0: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/pbrt-normals.ply"), mem.literal("ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 0 0 0 2\n1 0 0 1 0 0\n0 1 0 1 0 0\n3 0 1 2\n"), 252)
    let w1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt-normals.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nShape \"bilinearmesh\" \"point3 P\" [24 0 0 28 -3 0 27 4 0 31 1 0] \"normal N\" [3 4 3 3 4 3 3 4 3 3 4 3] \"integer indices\" [0 1 2 3]\nShape \"bilinearmesh\" \"point3 P\" [40 0 0 43 4 0 36 3 0 39 7 0] \"normal N\" [3 4 3 3 4 3 3 4 3 3 4 3] \"integer indices\" [0 1 2 3]\nShape \"plymesh\" \"string filename\" \"pbrt-normals.ply\"\nTranslate 2 0 0\nScale 2 1 1\nShape \"plymesh\" \"string filename\" \"pbrt-normals.ply\"\nTranslate 2 0 0\nShape \"trianglemesh\" \"point3 P\" [0 0 0 1 0 0 0 1 0] \"normal N\" [0 0 2 1 0 0 1 0 0] \"integer indices\" [0 1 2]\nTranslate 2 0 0\nShape \"bilinearmesh\" \"point3 P\" [0 0 0 1 0 0 0 1 0 1 1 0] \"normal N\" [0 0 2 1 0 0 0 0 2 1 0 0] \"point2 uv\" [0 0 2 0 0 1 2 1] \"integer indices\" [0 1 2 3]\nTranslate 2 0 0\nAreaLightSource \"diffuse\"\nShape \"plymesh\" \"string filename\" \"pbrt-normals.ply\"\n"))
    let rc: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/pbrt-normals.pbrt"), sc)
    var ok_value: bool = false
    if ((w0 & w1) & rc) != 0 {
        let fin: i32 = scene.scene_finalize(sc)
        if fin != 0 {
            let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
            let identity: bool = check_normal_weights(bvh_2, 0.25 as f32, 2.0 as f32)
            let deferred: bool = check_normal_weights(bvh_2, 2.5 as f32, 4.0 as f32)
            let tri: bool = check_normal_weights(bvh_2, 6.5 as f32, 4.0 as f32)
            let blp: bool = check_normal_weights(bvh_2, 11.0 as f32, 4.0 as f32)
            let emitter: bool = check_normal_weights(bvh_2, 14.5 as f32, 4.0 as f32)
            let ply: bool = (identity && deferred) && emitter
            let u: bool = check_patch_tangent(bvh_2, 27.5 as f32, 0.5 as f32, false)
            let v: bool = check_patch_tangent(bvh_2, 39.5 as f32, 3.5 as f32, true)
            let all_value: bool = (ply && (tri && blp)) && (u && v)
            ok_value = all_value
        } else {
            ok_value = false
        }
    } else {
        ok_value = false
    }
    ffi.lml_test_record(mem.literal("parity/vertex_normal_weights"), ok_value as i32)
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt-normals.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt-normals.ply"))
}

fn test_fp_geometry() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let pmf: usize = mem.stack(4, 4)
    scene.scene_init(sc)
    let w0: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/pbrt-fp-mixed.ply"), mem.literal("ply\nformat ascii 1.0\nelement vertex 7\nproperty float x\nproperty float y\nproperty float z\nelement face 2\nproperty list uchar int vertex_indices\nproperty int face_indices\nend_header\n0 0 0\n1 0 0\n1 1 1\n0 1 0\n2 0 0\n3 0 0\n2 1 0\n4 0 1 2 3 42\n3 4 5 6 9\n"), 245)
    let w1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt-fp-mixed.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nShape \"plymesh\" \"string filename\" \"pbrt-fp-mixed.ply\"\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nAttributeBegin\nTranslate 4 0 0\nShape \"plymesh\" \"string filename\" \"pbrt-fp-mixed.ply\"\nAttributeEnd\nAttributeBegin\nTranslate 10 0 0\nShape \"sphere\" \"float radius\" 1\nAttributeEnd\nAttributeBegin\nTranslate 14 0 0\nScale 2 3 1\nShape \"disk\" \"float radius\" 1\nAttributeEnd\nAttributeBegin\nTranslate 20 0 0\nShape \"cylinder\" \"float radius\" 1 \"float zmin\" -1 \"float zmax\" 1\nAttributeEnd\nTranslate 24 0 0\nShape \"bilinearmesh\" \"point3 P\" [0 0 0  1 0 0  0 1 0  1 1 1] \"integer faceIndices\" [87 33]\n"))
    let rc: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/pbrt-fp-mixed.pbrt"), sc)
    let rc1: i32 = scene.scene_finalize(sc)
    let nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let ns: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
    let l_ok: bool = nl == 6
    let sizes: bool = l_ok && (ns == 6)
    let written: i32 = w0 & w1
    var r0: bool = false
    var r1: bool = false
    var r2: bool = false
    var r3: bool = false
    if sizes && ((written & (rc & rc1)) != 0) {
        let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
        // Check PLY face IDs and discard the oversized inline face map.
        // A sphere has no mesh face map.
        let p0: bool = check_fp_hit(bvh_2, 0.5 as f32, 0.5 as f32, 0.25 as f32, -1, 42)
        let p1: bool = check_fp_hit(bvh_2, 4.5 as f32, 0.5 as f32, 0.25 as f32, 0, 42)
        let p2: bool = check_fp_hit(bvh_2, 6.25 as f32, 0.25 as f32, 0.0 as f32, 1, 9)
        let p3: bool = check_fp_hit(bvh_2, 24.5 as f32, 0.5 as f32, 0.25 as f32, 5, 0)
        let p4: bool = check_fp_hit(bvh_2, 10.5 as f32, 0.0 as f32, 0.8660254 as f32, 2, -1)
        let p5: bool = check_fp_hit(bvh_2, 2.25 as f32, 0.25 as f32, 0.0 as f32, -1, 9)
        let sh: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
        let fid: i32 = mem.load_i32(sh + layout.PBRT_SHAPE_P0)
        let face: bool = fid == 42
        let h0: bool = p0 && p1
        let h1: bool = p2 && p3
        let h2: bool = p4 && p5
        let h3: bool = h0 && h1
        let hit: bool = h3 && (h2 && face)
        let ls: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let midpoint: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.0 as f32 }, 0.5 as f32)
        let a: bool = check_fp_area(ls, 2, 0.07957747 as f32, midpoint)
        let b: bool = check_fp_area(ls, 3, 0.31830987 as f32, midpoint)
        let c: bool = check_fp_area(ls, 4, 0.07957747 as f32, midpoint)
        let quads: bool = (a && b) && c
        let e: bool = check_fp_area(ls, 0, 0.81243575 as f32, midpoint)
        let f: bool = check_fp_area(ls, 5, 0.81243575 as f32, midpoint)
        let center_ok: bool = e && f
        let off: bool = check_fp_area(ls, 5, 0.78599816 as f32, rec.Vec2f { x: 0.25 as f32, y: 0.75 as f32 })
        let pdf_ok: bool = center_ok && off
        let estimate: f32 = mem.load_f32(ls + layout.PBRT_LIGHT_P0)
        let est_ok: bool = approx_f(estimate, 1.2746737 as f32, 1e-6 as f32)
        let patches: bool = pdf_ok && est_ok
        let sampler: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
        let q: rec.Vec3f = linalg_shims.vec3_make(9.0 as f32, 2.0 as f32, 3.0 as f32)
        var i: i32 = 0
        var all_value: bool = true
        loop {
            let id: i32 = lights.light_sampler_sample(sampler, q, rec.zero_vec3f(), (i as u32 as f32 + 0.5 as f32) * 0.015625 as f32, pmf)
            let prob: f32 = mem.load_f32(pmf)
            let prob2: f32 = lights.light_sampler_pmf(sampler, q, rec.zero_vec3f(), id)
            let positive: bool = prob > 0.0 as f32
            let eq: bool = approx_f(prob, prob2, 1e-7 as f32)
            let acc: bool = all_value && (positive && eq)
            let next: i32 = i + 1
            if next as u32 < 64 as u32 {
                i = next
                all_value = acc
                continue
            }
            r0 = hit
            r1 = quads
            r2 = patches
            r3 = acc
            break
        }
    } else {
        r0 = false
        r1 = false
        r2 = false
        r3 = false
    }
    ffi.lml_test_record(mem.literal("parity/mixed_ply_and_bilinear_hits"), r0 as i32)
    ffi.lml_test_record(mem.literal("parity/analytic_emitter_area_pdfs"), r1 as i32)
    ffi.lml_test_record(mem.literal("parity/warped_emitter_area_pdfs"), r2 as i32)
    ffi.lml_test_record(mem.literal("parity/area_light_bvh_sample_pmf"), r3 as i32)
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt-fp-mixed.ply"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt-fp-mixed.pbrt"))
}

// Both the camera and atomic splat sums must retain a contribution 2^-28
// as large as the first. A box of radius 1 has weight 1 and integral 4.
fn test_film_double() {
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 16)
    let filter_value: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    codec.write_pbrt_filter(filter_value, rec.PbrtFilter { kind: 0, radius_x: 1.0 as f32, radius_y: 1.0 as f32, param_a: 0.0 as f32, param_b: 0.0 as f32 })
    let rc: i32 = film_camera.film_init(film, 1, 1, 0, 0, 1, 1, 1000.0 as f32, filter_value)
    var result: bool = false
    if rc != 0 {
        film_camera.film_alloc_splats(film)
        let pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
        let spl: usize = mem.load_usize(film + layout.PBRT_FILM_SPLATS)
        if spl != 0 {
            let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
            film_camera.film_add_sample(film, 0, 0, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, swl, 1.0 as f32)
            let y: usize = pix + 8
            let first: f64 = mem.load_f64(y)
            film_camera.film_add_sample(film, 0, 0, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, swl, 3.7252903e-9 as f32)
            film_camera.film_add_splat_f(film, rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, rec.F32x4 { x: 1.0 as f32, y: 1.0 as f32, z: 1.0 as f32, w: 1.0 as f32 }, swl)
            film_camera.film_add_splat_f(film, rec.Vec2f { x: 0.5 as f32, y: 0.5 as f32 }, rec.F32x4 { x: 3.7252903e-9 as f32, y: 3.7252903e-9 as f32, z: 3.7252903e-9 as f32, w: 3.7252903e-9 as f32 }, swl)
            let sy: usize = spl + 8
            let sum: f64 = mem.load_f64(y)
            let weight: f64 = mem.load_f64(pix + 24)
            let splat: f64 = mem.load_f64(sy)
            let factor: f64 = 1.0 + 3.725290298461914e-09
            let expected: f64 = first * factor
            let nonzero: bool = first > 0.0
            let c: bool = sum == expected
            let d: bool = weight == factor
            let e: bool = splat == expected
            let cd: bool = c && d
            let sums: bool = cd && (e && nonzero)
            codec.write_f64x4(pix, rec.F64x4 { x: -1.0, y: 0.0, z: 0.0, w: 1.0 })
            let bright: f64 = 8.0 * factor
            mem.store_f64(spl, bright)
            mem.store_f64(sy, 0.0)
            mem.store_f64(spl + 16, 0.0)
            bdpt.film_scale_splats(film, 0.5 as f32)
            let converted: i32 = film_camera.film_to_image(film, 1.0 as f32, img)
            if converted != 0 {
                let red: f32 = ffi.lml_img_get_channel(img, 0, 0, 0, 1)
                let positive: bool = red > 0.0 as f32
                let pass: bool = sums && (positive && (red < 1.4901161e-8 as f32))
                ffi.lml_img_free(img)
                result = pass
            } else {
                result = false
            }
        } else {
            result = false
        }
    } else {
        result = false
    }
    film_camera.film_free(film)
    ffi.lml_test_record(mem.literal("parity/film_double_accumulators"), result as i32)
}

// A CIE sample with a highlight beyond HALF, a negative channel and a
// fractional channel. Compare the decoded file with the unrounded image.
fn check_film_storage(src: usize, path: usize, want_fmt: i32) -> bool {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let ref: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let file: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    scene.scene_init(sc)
    let written: i32 = scene_files.write_text(mem.literal("build/film-precision.pbrt"), src)
    let parsed: i32 = parser.parse_scene_file(mem.literal("build/film-precision.pbrt"), sc)
    var pass: bool = false
    if (written & parsed) != 0 {
        let fin: i32 = scene.scene_finalize(sc)
        if fin != 0 {
            let film: usize = sc + layout.PBRT_SCENE_FILM
            let pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
            codec.write_f64x4(pix, rec.F64x4 { x: 32768.0, y: 2.5, z: 3.5, w: 1.0 })
            let saved: i32 = scene.scene_write_film(sc, path, 1.0 as f32)
            if saved != 0 {
                let read: i32 = image_io.image_read(path, file)
                if read != 0 {
                    let converted: i32 = film_camera.film_to_image(film, 1.0 as f32, ref)
                    var result: bool = false
                    if converted != 0 {
                        let fmt: i32 = mem.load_i32(file + layout.PBRT_IMAGE_FORMAT)
                        let format_ok: bool = fmt == want_fmt
                        let half: bool = want_fmt == 1
                        let red: f32 = ffi.lml_img_get_channel(ref, 0, 0, 0, 1)
                        let base: bool = format_ok && (red > 65504.0 as f32)
                        var c: i32 = 0
                        var passed: bool = base
                        var all_value: bool = false
                        loop {
                            let v: f32 = ffi.lml_img_get_channel(ref, 0, 0, c, 1)
                            let bounded: f32 = if c == 0 { 65504.0 as f32 } else { ffi.lml_half_to_f32(ffi.lml_f32_to_half(v)) as f32 }
                            let expected: f32 = if half { bounded } else { v }
                            let actual: f32 = ffi.lml_img_get_channel(file, 0, 0, c, 1)
                            all_value = passed && (expected == actual)
                            let next: i32 = c + 1
                            if !(next as u32 < 3 as u32) {
                                break
                            }
                            c = next
                            passed = all_value
                        }
                        ffi.lml_img_free(ref)
                        result = all_value
                    } else {
                        result = false
                    }
                    ffi.lml_img_free(file)
                    pass = result
                } else {
                    pass = false
                }
            } else {
                pass = false
            }
        } else {
            pass = false
        }
    } else {
        pass = false
    }
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/film-precision.pbrt"))
    ffi.lml_fs_remove(path)
    return pass
}

fn test_film_storage() {
    let default: bool = check_film_storage(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\n"), mem.literal("build/film-precision.EXR"), 1)
    let half: bool = check_film_storage(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1 \"bool savefp16\" [true]\nWorldBegin\n"), mem.literal("build/film-precision.EXR"), 1)
    let float_value: bool = check_film_storage(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1 \"bool savefp16\" false\nWorldBegin\n"), mem.literal("build/film-precision.EXR"), 2)
    let pfm: bool = check_film_storage(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\n"), mem.literal("build/film-precision.pfm"), 2)
    let a: bool = default && half
    ffi.lml_test_record(mem.literal("parity/film_exr_precision"), (a && (float_value && pfm)) as i32)
}

// Normalize accumulated faces in object space before the inverse transpose.
// A mesh that skips displacement already has authored vertex normals.
fn test_displaced_xform() {
    let mesh: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    mem.fill(mesh, 0, layout.PBRT_TRI_MESH_SIZE)
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 32)
    let p: usize = mem.stack(layout.VEC3F_SIZE, 16)
    let n: usize = mem.stack(layout.VEC3F_SIZE, 16)
    mem.store_i32(mesh, 1)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_POSITIONS, p)
    mem.store_usize(mesh + layout.PBRT_TRI_MESH_NORMALS, n)
    codec.write_vec3f(p, rec.zero_vec3f())
    codec.write_vec3f(n, rec.Vec3f { x: 0.0 as f32, y: -1.0 as f32, z: 7.0 as f32 })
    linalg_shims.xform_scale(1.0 as f32, 2.0 as f32, 0.5 as f32, xf)
    shapes_ext.displace_mesh_norm_xform(mesh, xf)
    let after: rec.Vec3f = codec.read_vec3f(n)
    let len_value: f32 = ffi.sqrt_f32(50.0 as f32)
    let ey: f32 = -0.5 as f32 / len_value
    let ez: f32 = 14.0 as f32 / len_value
    let yok: bool = after.y == ey
    let ok_value: bool = yok && (after.z == ez)
    codec.write_vec3f(n, rec.Vec3f { x: 0.0 as f32, y: -1.0 as f32, z: 7.0 as f32 })
    shapes_ext.displace_mesh_apply_ctm(mesh, xf)
    let raw: rec.Vec3f = codec.read_vec3f(n)
    let ryok: bool = raw.y == -0.5 as f32
    ffi.lml_test_record(mem.literal("parity/displaced_mesh_xform"), (ok_value && (ryok && (raw.z == 14.0 as f32))) as i32)
}

fn test_normal_reduction() {
    let seq: usize = mem.stack(48, 16)
    let par: usize = mem.stack(48, 16)
    var i: i64 = 0
    loop {
        let a: usize = fixtures.normal_indices() + i as usize * 12
        let last: bool = i == 32767
        let first: i32 = if last { -1 } else { 0 }
        let idx: i32 = if ((i & 1) != 0) { 2 } else { 3 }
        mem.store_i32(a, first)
        mem.store_i32(a + 4, 1)
        mem.store_i32(a + 8, idx)
        let next: i64 = i + 1
        if last {
            break
        }
        i = next
    }
    shapes_ext.displacement_accum_normals(fixtures.normal_vertices(), seq, 4, fixtures.normal_indices(), 32767)
    shapes_ext.displacement_accum_normals(fixtures.normal_vertices(), par, 4, fixtures.normal_indices(), 32768)
    let x: rec.I32x12 = codec.read_i32x12(seq)
    let y: rec.I32x12 = codec.read_i32x12(par)
    let all_value: bool = vec.pack_flagx12(vec.eq_i32x12_to_flagx12(x, y)) == 4095
    ffi.lml_test_record(mem.literal("parity/normal_reduction"), (all_value && (x.lane2 != 0)) as i32)
}

// Reference both Sample and PDF: the two FP32 formulas can differ by
// one ULP for a small sphere. Preserve its nonzero solid angle.
fn check_sphere_cone(shape: usize, distance: f32, px: f32, forward: f32, reverse: f32) -> bool {
    let p: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let n: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let uv: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let err_value: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let t: rec.Vec3f = rec.Vec3f { x: 0.0, y: 0.0, z: distance }
    linalg_shims.xform_translate(t, shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    let sample: f32 = shapes.sphere_cone(shape, rec.zero_vec3f(), rec.Vec2f { x: 0.625 as f32, y: 0.5 as f32 }, p, n, uv, err_value)
    let query: f32 = shapes.sphere_cone(shape, rec.zero_vec3f(), rec.zero_vec2f(), 0, 0, 0, 0)
    let inside: f32 = shapes.sphere_cone(shape, t, rec.zero_vec2f(), 0, 0, 0, 0)
    let x: f32 = mem.load_f32(p)
    let p_ok: bool = approx_f(x, px, 2e-6 as f32)
    let f_ok: bool = sample == forward
    let r_ok: bool = query == reverse
    let a: bool = p_ok && (inside == 0.0 as f32)
    return a && (f_ok && r_ok)
}

// Sphere::Sample computes UV from the unrounded point. Rotating the
// sphere exposes a different sum if translation is added too early.
fn test_sphere_cone_uv() {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let translation: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let rotation: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let p: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let n: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let uv: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let err_value: usize = mem.stack(layout.VEC3F_SIZE, 4)
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    let xf: usize = shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT
    let center: rec.Vec3f = rec.Vec3f { x: 0.0, y: 0.0, z: 4.0 }
    linalg_shims.xform_translate(center, translation)
    linalg_shims.xform_rotate_deg(60.0, rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }, rotation)
    linalg_shims.xform_mul(translation, rotation, xf)
    let theta0: f32 = 3.1415927
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, 1.0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P1, -1.0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P2, 1.0)
    mem.store_f32(shape + layout.PBRT_SHAPE_P3, 6.2831855)
    mem.store_f32(shape + layout.PBRT_SHAPE_P4, theta0)
    let pdf: f32 = shapes.sphere_cone(shape, rec.zero_vec3f(), rec.Vec2f { x: 0.625, y: 0.15625 }, p, n, uv, err_value)
    let point: rec.Vec3f = linalg_shims.vec3_add(center, codec.read_vec3f(n))
    let obj: rec.Vec3f = linalg_shims.mat4_apply_point(xf + layout.TRANSFORM_INVERSE, point)
    let expected: f32 = (float_bits.safe_acosf(obj.z) - theta0) / -theta0
    let uv_ok: bool = pdf > 0.0 && codec.read_vec2f(uv).y == expected
    ffi.lml_test_record(mem.literal("parity/sphere_cone_uv"), uv_ok as i32)
}

// v4 Shape::Sample({.625,.5}), translated by (0,0,4), phiMax 90 degrees.
// The sphere samples z = 3/8 and the annular sector samples r² = 23/32.
fn test_quadric_emission() {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let p: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let n: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let err_value: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let uv: usize = mem.stack(layout.VEC2F_SIZE, 4)
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    linalg_shims.xform_translate(rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 4.0 as f32 }, shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    let a: usize = shape + layout.PBRT_SHAPE_P1
    let b: usize = shape + layout.PBRT_SHAPE_P2
    let pm: usize = shape + layout.PBRT_SHAPE_P3
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, 1.0 as f32)
    mem.store_f32(pm, 1.5707964 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P4, 1.5707964 as f32)
    mem.store_i32(shape, 0)
    mem.store_f32(a, 0.0 as f32)
    mem.store_f32(b, 1.0 as f32)
    shapes.shape_sample_emitter(shape, rec.Vec2f { x: 0.625 as f32, y: 0.5 as f32 }, p, n, uv, err_value)
    let e0: rec.Vec3f = codec.read_vec3f(err_value)
    let ez0ok: bool = e0.z == 1.4305115e-6 as f32
    let pt0: rec.Vec3f = codec.read_vec3f(p)
    let st0: rec.Vec2f = codec.read_vec2f(uv)
    let x0ok: bool = approx_f(pt0.x, 0.6555055301063447 as f32, 2e-6 as f32)
    let x0all: bool = true && x0ok
    let z0ok: bool = approx_f(pt0.z, 4.375 as f32, 2e-6 as f32)
    let z0all: bool = x0all && z0ok
    let u0ok: bool = approx_f(st0.x, 0.5 as f32, 2e-6 as f32)
    let u0all: bool = z0all && u0ok
    let v0ok: bool = approx_f(st0.y, 0.24471458707824625 as f32, 2e-6 as f32)
    let v0all: bool = u0all && v0ok
    mem.store_i32(shape, 1)
    mem.store_f32(a, 0.0 as f32)
    mem.store_f32(b, 0.5 as f32)
    shapes.shape_sample_emitter(shape, rec.Vec2f { x: 0.625 as f32, y: 0.5 as f32 }, p, n, uv, err_value)
    let e1: rec.Vec3f = codec.read_vec3f(err_value)
    let ez1ok: bool = e1.z == 1.1920929e-6 as f32
    let pt1: rec.Vec3f = codec.read_vec3f(p)
    let st1: rec.Vec2f = codec.read_vec2f(uv)
    let x1ok: bool = approx_f(pt1.x, 0.5994789404140899 as f32, 2e-6 as f32)
    let x1all: bool = v0all && x1ok
    let z1ok: bool = approx_f(pt1.z, 4.0 as f32, 2e-6 as f32)
    let z1all: bool = x1all && z1ok
    let u1ok: bool = approx_f(st1.x, 0.5 as f32, 2e-6 as f32)
    let u1all: bool = z1all && u1ok
    let v1ok: bool = approx_f(st1.y, 0.30441750421868297 as f32, 2e-6 as f32)
    let v1all: bool = u1all && v1ok
    mem.store_i32(shape, 2)
    mem.store_f32(a, -1.0 as f32)
    mem.store_f32(b, 1.0 as f32)
    shapes.shape_sample_emitter(shape, rec.Vec2f { x: 0.625 as f32, y: 0.5 as f32 }, p, n, uv, err_value)
    let e2: rec.Vec3f = codec.read_vec3f(err_value)
    let ez2ok: bool = e2.z == 1.4305115e-6 as f32
    let pt2: rec.Vec3f = codec.read_vec3f(p)
    let st2: rec.Vec2f = codec.read_vec2f(uv)
    let x2ok: bool = approx_f(pt2.x, 0.70710677 as f32, 2e-6 as f32)
    let x2all: bool = v1all && x2ok
    let z2ok: bool = approx_f(pt2.z, 4.25 as f32, 2e-6 as f32)
    let z2all: bool = x2all && z2ok
    let u2ok: bool = approx_f(st2.x, 0.5 as f32, 2e-6 as f32)
    let u2all: bool = z2all && u2ok
    let v2ok: bool = approx_f(st2.y, 0.625 as f32, 2e-6 as f32)
    let v2all: bool = u2all && v2ok
    mem.store_i32(shape, 1)
    mem.store_f32(a, 0.0 as f32)
    mem.store_f32(b, 0.0 as f32)
    mem.store_f32(pm, 6.283181 as f32)
    let hit: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: 0.5 as f32, y: -1e-6 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, 8.0 as f32)
    let miss: bool = hit == 0
    let ok_cut: bool = (v2all && ((ez0ok && ez1ok) && ez2ok)) && miss
    // The uncut sphere retains the exact near and distant cone proposals.
    mem.store_i32(shape, 0)
    mem.store_f32(a, -1.0)
    mem.store_f32(b, 1.0)
    mem.store_f32(pm, 6.2831855)
    mem.store_f32(shape + layout.PBRT_SHAPE_P4, 3.1415927)
    let near: bool = check_sphere_cone(shape, 4.0 as f32, 0.65643656 as f32, 5.012101 as f32, 5.012101 as f32)
    let far: bool = check_sphere_cone(shape, 100000.0 as f32, 0.79056454 as f32, 3.183099e9 as f32, 3.1830986e9 as f32)
    ffi.lml_test_record(mem.literal("parity/quadric_emission"), (ok_cut && (near && far)) as i32)
}

// Same off-axis ray as the C, C# and v4o tests. Check the actual position
// handed to shading, not just the identical interval root.
fn test_sphere_refine() {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    linalg_shims.xform_translate(rec.Vec3f { x: 0.5 as f32, y: -0.8 as f32, z: 5.3 as f32 }, shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, 0.8 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P1, -0.8 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P2, 0.8 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P3, 6.2831855 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P4, 3.1415927 as f32)
    let hit: i32 = shapes.shape_intersect(shape, 0, rec.zero_vec3f(), rec.Vec3f { x: 0.023327226 as f32, y: -0.019546723 as f32, z: 0.99953675 as f32 }, 100.0 as f32, si)
    var result: i32 = 0
    if hit != 0 {
        let p: rec.Vec3f = codec.read_vec3f(si)
        let a: bool = p.x == 0.12145531 as f32
        let b: bool = p.y == -0.10177177 as f32
        let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL)
        let c: bool = n.z == -0.11977377 as f32
        let pass: i32 = ((a && b) && c) as i32
        result = pass
    } else {
        result = 0
    }
    ffi.lml_test_record(mem.literal("parity/sphere_refine"), result)
}

// Hit the positive X axis of a radius-two sphere and cylinder. The normal
// derivatives are covectors, not unit normals or transformed tangent vectors.
fn check_curvature(kind: i32) -> bool {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    mem.store_i32(shape, kind)
    linalg_shims.xform_scale(1.0 as f32, 2.0 as f32, 0.5 as f32, shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, 2.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P1, -2.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P2, 2.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P3, 6.2831855 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P4, 3.1415927 as f32)
    let hit: i32 = shapes.shape_intersect(shape, 0, rec.Vec3f { x: 4.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: -1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 10.0 as f32, si)
    if hit == 0 {
        return false
    }
    let du: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDU)
    let dv: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DNDV)
    let expected_vz: f32 = if kind == 0 { 6.2831855 as f32 } else { 0.0 as f32 }
    let a: bool = approx_f(du.y, 3.1415927 as f32, 2e-6 as f32)
    let b: bool = approx_f(dv.z, expected_vz, 2e-6 as f32)
    let u0: rec.Vec3f = vec.with_vec3f_1(du, 0.0 as f32)
    let v0: rec.Vec3f = vec.with_vec3f_2(dv, 0.0 as f32)
    let u2: f32 = linalg_shims.vec3_len_sq(u0)
    let v2: f32 = linalg_shims.vec3_len_sq(v0)
    let zero: bool = (u2 + v2) == 0.0 as f32
    return (a && b) && zero
}

fn test_quadric_curvature() {
    let sph: bool = check_curvature(0)
    let cyl: bool = check_curvature(2)
    ffi.lml_test_record(mem.literal("parity/quadric_curvature"), (sph && cyl) as i32)
}

fn check_quadric(kind: i32) -> bool {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    mem.store_i32(shape, kind)
    let xf: usize = shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT
    linalg_shims.xform_identity(xf)
    let phi: usize = shape + layout.PBRT_SHAPE_P3
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, 1.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P1, -1.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P2, 1.0 as f32)
    mem.store_f32(phi, 6.2831855 as f32)
    let got0: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 2.0 as f32)
    let all0: bool = true && (got0 == 0)
    let got1: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 2.125 as f32)
    let all1: bool = all0 && (got1 == 1)
    let got2: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 1.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 5.0 as f32)
    let all2: bool = all1 && (got2 == 0)
    let got3: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 0.99902344 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 5.0 as f32)
    let all3: bool = all2 && (got3 == 1)
    let got4: i32 = shapes.shape_intersect_p(shape, rec.zero_vec3f(), rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 2.0 as f32)
    let all4: bool = all3 && (got4 == 1)
    let got5: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -8192.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 8500.0 as f32)
    let all5: bool = all4 && (got5 == 1)
    mem.store_f32(phi, 1.0 as f32)
    let got6: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 4.0 as f32)
    let all6: bool = all5 && (got6 == 0)
    let got7: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 5.0 as f32)
    let all7: bool = all6 && (got7 == 1)
    mem.store_f32(xf + layout.TRANSFORM_INVERSE, 0.5 as f32)
    mem.store_f32(xf, 2.0 as f32)
    let got8: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 4.5 as f32)
    let all8: bool = all7 && (got8 == 0)
    let got9: i32 = shapes.shape_intersect_p(shape, rec.Vec3f { x: -3.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: 1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 5.5 as f32)
    return all8 && (got9 == 1)
}

fn test_quadric_intervals() {
    let a: bool = check_quadric(0)
    let b: bool = check_quadric(2)
    ffi.lml_test_record(mem.literal("parity/quadric_intervals"), (a && b) as i32)
}

fn check_sphere_wo(rd: rec.Vec3f, expected_wo: rec.Vec3f) -> bool {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let si: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    linalg_shims.xform_translate(rec.Vec3f { x: 0.5 as f32, y: 0.8 as f32, z: 0.3 as f32 }, shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(shape + layout.PBRT_SHAPE_P0, 1.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P1, -1.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P2, 1.0 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P3, 6.2831855 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P4, 3.1415927 as f32)
    let dx: f32 = rd.x * 2.0 as f32
    let dy: f32 = rd.y * 2.0 as f32
    let dz: f32 = rd.z * 2.0 as f32
    let ox: f32 = 0.5 as f32 - dx
    let oy: f32 = 0.8 as f32 - dy
    let oz: f32 = 0.3 as f32 - dz
    let ro0: rec.Vec3f = rec.Vec3f { x: ox, y: 0.0, z: 0.0 }
    let ro1: rec.Vec3f = vec.with_vec3f_1(ro0, oy)
    let ro: rec.Vec3f = vec.with_vec3f_2(ro1, oz)
    let hit: i32 = shapes.shape_intersect(shape, 0, ro, rd, 100.0 as f32, si)
    if hit == 0 {
        return false
    }
    let wo: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
    let ax: bool = wo.x == expected_wo.x
    let ay: bool = wo.y == expected_wo.y
    let az: bool = wo.z == expected_wo.z
    return (ax && ay) && az
}

fn test_sphere_wo_norm() {
    let a: bool = check_sphere_wo(rec.Vec3f { x: 0.15575405 as f32, y: -0.18978576 as f32, z: 0.96939254 as f32 }, rec.Vec3f { x: -0.15575406 as f32, y: 0.1897858 as f32, z: -0.96939266 as f32 })
    let b: bool = check_sphere_wo(rec.Vec3f { x: 0.92876685 as f32, y: -0.23593765 as f32, z: -0.2858766 as f32 }, rec.Vec3f { x: -0.92876697 as f32, y: 0.23593769 as f32, z: 0.28587663 as f32 })
    let c: bool = check_sphere_wo(rec.Vec3f { x: -0.51461685 as f32, y: 0.85224086 as f32, z: 0.09410103 as f32 }, rec.Vec3f { x: 0.51461685 as f32, y: -0.85224086 as f32, z: -0.09410103 as f32 })
    let d: bool = check_sphere_wo(rec.Vec3f { x: -0.07692308 as f32, y: -0.05882353 as f32, z: -0.42105264 as f32 }, rec.Vec3f { x: 0.17804423 as f32, y: 0.13615148 as f32, z: 0.9745579 as f32 })
    let ab: bool = a && b
    ffi.lml_test_record(mem.literal("parity/sphere_wo_norm"), (ab && (c && d)) as i32)
}

// The edge is shorter than the limit in object space, but adding the
// translation rounds the render-space endpoint up past that limit.
// The first face yields 16384 leaves in v4. The second has mixed depths
// and must follow all of them even when its shallower leaves finish first.
fn check_disp_order(threads: i32, mapped: bool) -> bool {
    let m = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tex = mem.stack(16, 8)
    let indices = ffi.lml_alloc(32)
    let points = ffi.lml_alloc(96)
    let uv = ffi.lml_alloc_zero(64)
    codec.write_pbrt_tri_mesh(m, rec.zero_pbrt_tri_mesh())
    codec.write_byte_array16(tex, rec.zero_byte_array16())
    codec.write_i32_array3(indices, rec.I32Array3 { item0: 0, item1: 1, item2: 2 })
    codec.write_i32_array3(indices + 12, rec.I32Array3 { item0: 0, item1: 2, item2: 3 })
    mem.store_i32(indices + 24, 7)
    mem.store_i32(indices + 28, 42)
    codec.write_vec3f(points, rec.zero_vec3f())
    codec.write_vec3f(points + layout.VEC3F_SIZE, rec.Vec3f { x: 10.0, y: 0.0, z: 0.0 })
    codec.write_vec3f(points + 2 * layout.VEC3F_SIZE, rec.Vec3f { x: 10.0, y: 10.0, z: 0.0 })
    codec.write_vec3f(points + 3 * layout.VEC3F_SIZE, rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 })
    mem.store_i32(m + layout.PBRT_TRI_MESH_N_VERTS, 4)
    mem.store_i32(m + layout.PBRT_TRI_MESH_N_TRIS, 2)
    mem.store_usize(m + layout.PBRT_TRI_MESH_POSITIONS, points)
    mem.store_usize(m + layout.PBRT_TRI_MESH_UV, uv)
    mem.store_usize(m + layout.PBRT_TRI_MESH_INDICES, indices)
    mem.store_i32(m + layout.PBRT_TRI_MESH_ORDER, if mapped { -2147483647 } else { 1 })
    ffi.lml_parallel_init(threads)
    let rc = shapes_ext.displace_mesh_refine(m, 0, tex, 1, 0, 0.125)
    ffi.lml_parallel_cleanup()
    let nt = mem.load_i32(m + layout.PBRT_TRI_MESH_N_TRIS)
    let nv = mem.load_i32(m + layout.PBRT_TRI_MESH_N_VERTS)
    let po = mem.load_usize(m + layout.PBRT_TRI_MESH_POSITIONS)
    let io = mem.load_usize(m + layout.PBRT_TRI_MESH_INDICES)
    var valid = rc == 1 && nt == 19216 && nv == 9809
    if valid {
        let a = mem.load_i32(io) as usize
        let b = mem.load_i32(io + 16384 * 12) as usize
        let xa = codec.read_vec3f(po + a * layout.VEC3F_SIZE).x
        let xb = codec.read_vec3f(po + b * layout.VEC3F_SIZE).x
        valid = xa == 7.96875 && xb == 0.3125
        var i: i32 = 0
        while valid && i < nt {
            let original: i32 = if i < 16384 { 7 } else { 42 }
            let expected: i32 = if mapped { original } else { 0 }
            valid = shapes_ext.tri_face_index(m, i) == expected
            i += 1
        }
    }
    ffi.lml_free(po)
    ffi.lml_free(mem.load_usize(m + layout.PBRT_TRI_MESH_NORMALS))
    ffi.lml_free(mem.load_usize(m + layout.PBRT_TRI_MESH_UV))
    ffi.lml_free(io)
    return valid
}

fn test_disp_order() {
    let serial = check_disp_order(1, true)
    let parallel = check_disp_order(4, true)
    let plain = check_disp_order(4, false)
    ffi.lml_test_record(mem.literal("parity/disp_leaf_order"), (serial && parallel && plain) as i32)
}

fn test_disp_offset_edge() {
    let m: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 32)
    let tex: usize = mem.stack(16, 8)
    let idx: usize = ffi.lml_alloc(12)
    let p: usize = ffi.lml_alloc(72)
    let uv: usize = ffi.lml_alloc(48)
    codec.write_pbrt_tri_mesh(m, rec.zero_pbrt_tri_mesh())
    codec.write_byte_array16(tex, rec.zero_byte_array16())
    codec.write_i32_array3(idx, rec.I32Array3 { item0: 0, item1: 1, item2: 2 })
    codec.write_vec2f_array3(uv, rec.zero_vec2f_array3())
    let edge: f32 = 1.0 as f32 / 10.0 as f32
    let short: f32 = ffi.lml_next_float_down(edge)
    let hx: f32 = edge * 0.5 as f32
    let hy: f32 = edge * 0.25 as f32
    let v1: rec.Vec3f = rec.Vec3f { x: short, y: 0.0, z: 0.0 }
    let v2x: rec.Vec3f = rec.Vec3f { x: hx, y: 0.0, z: 0.0 }
    let v2: rec.Vec3f = vec.with_vec3f_1(v2x, hy)
    codec.write_vec3f(p, rec.zero_vec3f())
    codec.write_vec3f(p + layout.VEC3F_SIZE, v1)
    codec.write_vec3f(p + 2 as usize * layout.VEC3F_SIZE, v2)
    let ntp: usize = m + layout.PBRT_TRI_MESH_N_TRIS
    let pp: usize = m + layout.PBRT_TRI_MESH_POSITIONS
    let up: usize = m + layout.PBRT_TRI_MESH_UV
    let ip: usize = m + layout.PBRT_TRI_MESH_INDICES
    mem.store_i32(m, 3)
    mem.store_i32(ntp, 1)
    mem.store_usize(pp, p)
    mem.store_usize(up, uv)
    mem.store_usize(ip, idx)
    linalg_shims.xform_translate(rec.Vec3f { x: 256.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, xf)
    let rc: i32 = shapes_ext.displace_mesh_refine(m, xf, tex, 1, 0, edge)
    let nt: i32 = mem.load_i32(ntp)
    let nv: i32 = mem.load_i32(m)
    let po: usize = mem.load_usize(pp)
    let no: usize = mem.load_usize(m + layout.PBRT_TRI_MESH_NORMALS)
    let uo: usize = mem.load_usize(up)
    let io: usize = mem.load_usize(ip)
    ffi.lml_free(po)
    ffi.lml_free(no)
    ffi.lml_free(uo)
    ffi.lml_free(io)
    let ok_value: bool = rc == 1
    let faces: bool = nt == 2
    ffi.lml_test_record(mem.literal("parity/disp_offset_edge"), ((faces && (nv == 4)) && ok_value) as i32)
}

fn test_disp_extreme_edges() {
    let m: usize = mem.stack(layout.PBRT_TRI_MESH_SIZE, 8)
    let tex_dum: usize = mem.stack(16, 8)
    let idx_tiny: usize = ffi.lml_alloc(12)
    let p_tiny: usize = ffi.lml_alloc(72)
    let uv_tiny: usize = ffi.lml_alloc(48)
    let idx_huge: usize = ffi.lml_alloc(12)
    let p_huge: usize = ffi.lml_alloc(72)
    let uv_huge: usize = ffi.lml_alloc(48)
    mem.fill(m, 0, 64 as usize)
    mem.fill(tex_dum, 0, 16 as usize)
    mem.fill(p_tiny, 0, 72 as usize)
    mem.fill(uv_tiny, 0, 48 as usize)
    mem.fill(p_huge, 0, 72 as usize)
    mem.fill(uv_huge, 0, 48 as usize)
    mem.store_i32(idx_tiny, 0)
    mem.store_i32(idx_tiny + 4, 1)
    mem.store_i32(idx_tiny + 8, 2)
    mem.store_f32(p_tiny + layout.VEC3F_SIZE + layout.VEC3F_X, 8.0660535e-27 as f32)
    mem.store_f32(p_tiny + 2 as usize * layout.VEC3F_SIZE + layout.VEC3F_Y, 8.0660535e-27 as f32)
    let mf0: usize = m + layout.PBRT_TRI_MESH_N_VERTS
    let mf1: usize = m + layout.PBRT_TRI_MESH_N_TRIS
    let mf2: usize = m + layout.PBRT_TRI_MESH_POSITIONS
    let mf3: usize = m + layout.PBRT_TRI_MESH_NORMALS
    let mf4: usize = m + layout.PBRT_TRI_MESH_UV
    let mf5: usize = m + layout.PBRT_TRI_MESH_INDICES
    mem.store_i32(mf0, 3)
    mem.store_i32(mf1, 1)
    mem.store_usize(mf2, p_tiny)
    mem.store_usize(mf3, 0)
    mem.store_usize(mf4, uv_tiny)
    mem.store_usize(mf5, idx_tiny)
    let est_t: f64 = shapes_ext.displace_estimate_tris(m, 0, 7.877073e-26 as f32)
    let rc_t: i32 = shapes_ext.displace_mesh_refine(m, 0, tex_dum, 1, 0, 7.877073e-26 as f32)
    let nt_t: i32 = mem.load_i32(mf1)
    let p_tf: usize = mem.load_usize(mf2)
    let n_tf: usize = mem.load_usize(mf3)
    let u_tf: usize = mem.load_usize(mf4)
    let i_tf: usize = mem.load_usize(mf5)
    ffi.lml_free(p_tf)
    ffi.lml_free(n_tf)
    ffi.lml_free(u_tf)
    ffi.lml_free(i_tf)
    let ok_et: bool = est_t == 1.0
    let ok_nt: bool = nt_t == 1
    let ok_rt: bool = rc_t == 1
    let ok_tiny: bool = (ok_et && ok_nt) && ok_rt
    mem.store_i32(idx_huge, 0)
    mem.store_i32(idx_huge + 4, 1)
    mem.store_i32(idx_huge + 8, 2)
    mem.store_f32(p_huge + layout.VEC3F_SIZE + layout.VEC3F_X, 2.9855262e25 as f32)
    mem.store_f32(p_huge + 2 as usize * layout.VEC3F_SIZE + layout.VEC3F_Y, 2.9855262e25 as f32)
    mem.store_i32(mf0, 3)
    mem.store_i32(mf1, 1)
    mem.store_usize(mf2, p_huge)
    mem.store_usize(mf3, 0)
    mem.store_usize(mf4, uv_huge)
    mem.store_usize(mf5, idx_huge)
    let est_h: f64 = shapes_ext.displace_estimate_tris(m, 0, 1.0000002e25 as f32)
    let rc_h: i32 = shapes_ext.displace_mesh_refine(m, 0, tex_dum, 1, 0, 1.0000002e25 as f32)
    let nt_h: i32 = mem.load_i32(mf1)
    let p_hf: usize = mem.load_usize(mf2)
    let n_hf: usize = mem.load_usize(mf3)
    let u_hf: usize = mem.load_usize(mf4)
    let i_hf: usize = mem.load_usize(mf5)
    let ok_eh: bool = est_h > 1.0
    let ok_nh: bool = nt_h > 1
    let ok_rh: bool = rc_h == 1
    let nv_h: i32 = mem.load_i32(mf0)
    let fin_ok: bool = check_verts_finite(p_hf, nv_h)
    ffi.lml_free(p_hf)
    ffi.lml_free(n_hf)
    ffi.lml_free(u_hf)
    ffi.lml_free(i_hf)
    let ok_h0: bool = ok_eh && ok_nh
    ffi.lml_test_record(mem.literal("parity/disp_extreme_edge"), (ok_tiny && (ok_h0 && (ok_rh && fin_ok))) as i32)
}

fn check_verts_finite(P: usize, nv: i32) -> bool {
    var i: i32 = 0
    var exit_loop: i32 = 0
    loop {
        if i >= nv {
            exit_loop = 0
            break
        }
        let i64_value: i64 = i as u32 as i64
        let x: f32 = mem.load_f32(P + i64_value as usize * layout.VEC3F_SIZE + layout.VEC3F_X)
        let y: f32 = mem.load_f32(P + i64_value as usize * layout.VEC3F_SIZE + layout.VEC3F_Y)
        let z: f32 = mem.load_f32(P + i64_value as usize * layout.VEC3F_SIZE + layout.VEC3F_Z)
        let ax: f32 = ffi.fabs_f32(x)
        let ay: f32 = ffi.fabs_f32(y)
        let az: f32 = ffi.fabs_f32(z)
        let fx: bool = ax < mem.f32_from_bits(0x7f800000)
        let fy: bool = ay < mem.f32_from_bits(0x7f800000)
        let fz: bool = az < mem.f32_from_bits(0x7f800000)
        let fxyz: bool = (fx && fy) && fz
        let i1: i32 = i + 1
        if fxyz {
            i = i1
            continue
        }
        exit_loop = 1
        break
    }
    return exit_loop == 0
}

pub fn test_parity_fixes_all() {
    rgb2spec_init.colorspace_init_builtins()
    test_fix1_and_fix4()
    test_fix2_and_fix5()
    test_fix3()
    test_fix6()
    test_fix7()
    test_fix8_tabulated_bssrdf()
    test_fix9_cond_tex_reflectance()
    test_hair_defaults()
    test_triangle_geometric_normal()
    test_fix10_tri_n_bump_tan()
    test_fix11_halton_dp_and_filtersamp()
    test_geometry_ray_axes()
    test_instance_scale()
    test_exp_rounding()
    test_fp_math()
    test_v4_beam()
    test_sky_u8()
    test_blp_shadow()
    test_v4_roots()
    test_v4_cdf()
    test_hdr_edges()
    test_env_density()
    let interior: bool = check_env_boundary(1)
    let seam: bool = check_env_boundary(3)
    ffi.lml_test_record(mem.literal("parity/v4_env_boundary"), (interior && seam) as i32)
    test_gbuffer_samples()
    test_fp_env()
    let raw_env: bool = check_aces_env(2)
    let packed_env: bool = check_aces_env(64)
    ffi.lml_test_record(mem.literal("parity/aces_environment"), (raw_env && packed_env) as i32)
    test_sphere_refine()
    test_quadric_curvature()
    test_normal_weights()
    test_displaced_xform()
    test_normal_reduction()
    test_quadric_emission()
    check_quadrics.run()
    test_sphere_cone_uv()
    test_quadric_intervals()
    test_sphere_wo_norm()
    test_fp_geometry()
    test_film_double()
    test_film_storage()
    test_disp_order()
    test_disp_offset_edge()
    test_disp_extreme_edges()
    test_iss51_iss52_parity()
    test_nanovdb_majorant_8corner_iss36()
    test_iss37_infinite_illuminance()
    test_textured_area_light_iss56()
    test_loopsubdiv_limit_normals_iss38()
    test_iss56_channels_and_render()
    test_iss39_wavefront_null_dt()
    test_iss40_volpath_trans_mis()
    test_iss57_spectrum_emission()
    test_iss58_interface_area_light()
    test_iss49_parity()
    test_iss64_sphere_iface_and_atan2()
    test_iss70_bssrdf_and_meas_unbounded()
    test_camera_matrix_order()
    test_concat_transform_rounding()
    test_parser_lexer_iss47()
}

fn parity_near(a: f32, b: f32, tol: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(a - b)
    return ad <= tol
}

fn test_parser_lexer_iss47() {
    let lex: usize = mem.stack(layout.PBRT_LEX47_SIZE, 8)
    let pl: usize = mem.stack(layout.PBRT_PARAM_LIST47_SIZE, 8)
    let ar: usize = mem.stack(layout.PBRT_PL_ARENA47_SIZE, 8)
    let cnt: usize = mem.stack(4, 4)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let sc2: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let cv_tmp: usize = mem.stack(layout.PBRT_CURVE47_SIZE, 8)
    let pre_sa: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let pre_ss: usize = mem.stack(layout.VEC3F_SIZE, 4)
    rgb2spec_init.colorspace_init_builtins()
    lexer.lex_init(lex, mem.literal("\"a\\n\\t\\r\\\"\\\\b\" \"vector2 v2\" [ 1.5 -2.5 ]"), 40)
    let lk0: i32 = lexer.lex_peek(lex)
    let ls0: usize = lexer.lex_str(lex)
    let b0: u8 = mem.load_u8(ls0)
    let b1: u8 = mem.load_u8(ls0 + 1)
    let b2: u8 = mem.load_u8(ls0 + 2)
    let b3: u8 = mem.load_u8(ls0 + 3)
    let b4: u8 = mem.load_u8(ls0 + 4)
    let b5: u8 = mem.load_u8(ls0 + 5)
    let b6: u8 = mem.load_u8(ls0 + 6)
    let e_k0: bool = lk0 == 2
    let e_b0: bool = b0 == 97
    let e_b1: bool = b1 == 10
    let e_b2: bool = b2 == 9
    let e_b3: bool = b3 == 13
    let e_b4: bool = b4 == 34
    let e_b5: bool = b5 == 92
    let e_b6: bool = b6 == 98
    let ok_e0: bool = e_k0 && e_b0
    let ok_e1: bool = e_b1 && e_b2
    let ok_e2: bool = e_b3 && e_b4
    let ok_e3: bool = e_b5 && e_b6
    let ok_e01: bool = ok_e0 && ok_e1
    let ok_esc: bool = ok_e01 && (ok_e2 && ok_e3)
    lexer.lex_consume(lex)
    lexer.pl_arena_init(ar)
    lexer.pl_parse_arena(lex, pl, ar)
    mem.store_i32(cnt, 0)
    let v2p: usize = lexer.pl_get_floats(pl, mem.literal("v2"), cnt)
    let v2c: i32 = mem.load_i32(cnt)
    let v2_ok0: bool = v2p != 0
    var ok_v2: bool = false
    if v2_ok0 && (v2c == 2) {
        let v2x: f32 = mem.load_f32(v2p)
        let v2y: f32 = mem.load_f32(v2p + 4)
        let v2x_ok: bool = parity_near(v2x, 1.5 as f32, 1e-7 as f32)
        let v2y_ok: bool = parity_near(v2y, -2.5 as f32, 1e-7 as f32)
        let v2_vok: bool = v2x_ok && v2y_ok
        ok_v2 = v2_vok
    } else {
        ok_v2 = false
    }
    lexer.pl_arena_free(ar)
    lexer.lex_free(lex)
    let pwm: i32 = bssrdf.measured_sss_preset(mem.literal("Wholemilk"), pre_sa, pre_ss)
    let wm_sar: f32 = mem.load_f32(pre_sa)
    let wm_ssr: f32 = mem.load_f32(pre_ss)
    let ok_wm0: bool = pwm == 1
    let ok_wm1: bool = parity_near(wm_sar, 0.0011 as f32, 1e-6 as f32)
    let ok_wm2: bool = parity_near(wm_ssr, 2.55 as f32, 1e-6 as f32)
    let pesp: i32 = bssrdf.measured_sss_preset(mem.literal("Espresso"), pre_sa, pre_ss)
    let esp_sar: f32 = mem.load_f32(pre_sa)
    let esp_ssr: f32 = mem.load_f32(pre_ss)
    let ok_ep0: bool = pesp == 1
    let ok_ep1: bool = parity_near(esp_sar, 4.7984 as f32, 1e-6 as f32)
    let ok_ep2: bool = parity_near(esp_ssr, 0.72378 as f32, 1e-6 as f32)
    let ok_pre: bool = ((((ok_wm0 && ok_wm1) && ok_wm2) && ok_ep0) && ok_ep1) && ok_ep2
    image_io.write_entire_file(mem.literal("build/test_tmp/iss47_proj.pfm"), fixtures.d_iss47_pfm(), 24)
    scene_files.write_text(mem.literal("build/test_tmp/iss47_imp.pbrt"), mem.literal("Translate 50 0 0\nMaterial \"diffuse\" \"rgb reflectance\" [ 0.9 0.1 0.1 ]\n"))
    scene_files.write_text(mem.literal("build/test_tmp/iss47_main.pbrt"), fixtures.s_iss47_main())
    scene.scene_init(sc)
    let p_ok: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss47_main.pbrt"), sc)
    if p_ok != 0 {
        let cam_oz_p: usize = (sc + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_RENDER_ORIGIN) + layout.VEC3F_Z
        let cam_oz: f32 = mem.load_f32(cam_oz_p)
        let ok_rcs: bool = parity_near(cam_oz, 0.0 as f32, 1e-6 as f32)
        let meds: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
        let m0_em: i32 = mem.load_i32(meds + layout.PBRT_MEDIUM_IS_EMISSIVE)
        let m0_ls: f32 = mem.load_f32(meds + layout.PBRT_MEDIUM_LE_SCALE)
        let ok_m0a: bool = m0_em == 0
        let ok_m0b: bool = parity_near(m0_ls, 10.0 as f32, 1e-6 as f32)
        // Scalar Le is a flat spectrum. Check the sampled emission over
        // the visible range after photometric normalization.
        let m1 = meds + layout.PBRT_MEDIUM_SIZE
        let m1_em = mem.load_i32(m1 + layout.PBRT_MEDIUM_IS_EMISSIVE)
        let wavelengths = rec.F32x4 { x: 360.0, y: 470.0, z: 625.0, w: 830.0 }
        let m1_props = media.medium_sample_point(m1, rec.zero_vec3f(), wavelengths)
        let m1_le = m1_props.le
        let ok_m1a: bool = m1_em == 1
        let ok_m1b: bool = parity_near(m1_le.x, 0.09358311 as f32, 1e-6 as f32)
        let ok_m1c: bool = m1_le.x == m1_le.y && m1_le.x == m1_le.z && m1_le.x == m1_le.w
        let ok_med0: bool = ok_m0a && ok_m0b
        let ok_med: bool = (ok_med0 && (ok_m1a && ok_m1b)) && ok_m1c
        let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
        let t0_pd: usize = mem.load_usize(texs + layout.PBRT_TEXTURE47_EXTRA)
        let bv00: f32 = mem.load_f32(t0_pd + layout.PBRT_PROC_TEX_DATA_C0 + layout.VEC3F_X)
        let bv01: f32 = mem.load_f32(t0_pd + layout.PBRT_PROC_TEX_DATA_C1 + layout.VEC3F_X)
        let bv10: f32 = mem.load_f32(t0_pd + layout.PBRT_PROC_TEX_DATA_V10 + layout.VEC3F_X)
        let bv11: f32 = mem.load_f32(t0_pd + layout.PBRT_PROC_TEX_DATA_V11 + layout.VEC3F_X)
        let ok_b0: bool = parity_near(bv00, 0.0 as f32, 1e-6 as f32)
        let ok_b1: bool = parity_near(bv01, 1.0 as f32, 1e-6 as f32)
        let ok_b2: bool = parity_near(bv10, 0.0 as f32, 1e-6 as f32)
        let ok_b3: bool = parity_near(bv11, 1.0 as f32, 1e-6 as f32)
        let ok_b01: bool = ok_b0 && ok_b1
        let ok_bil: bool = ok_b01 && (ok_b2 && ok_b3)
        let lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let l_area_sc: f32 = mem.load_f32(lts + layout.PBRT_LIGHT_SCALE)
        let l_pt_sc: f32 = mem.load_f32(lts + 2 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE)
        let l_sp_sc: f32 = mem.load_f32(lts + 3 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE)
        let l_di_sc: f32 = mem.load_f32(lts + 4 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE)
        let l_ui_sc: f32 = mem.load_f32(lts + 5 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_SCALE)
        let l_pr_thf: f32 = mem.load_f32(lts + 6 as usize * layout.PBRT_LIGHT_SIZE + layout.PBRT_LIGHT_P0)
        let ok_la: bool = parity_near(l_area_sc, 0.01871662 as f32, 0.0001 as f32)
        let ok_lpt: bool = parity_near(l_pt_sc, 0.00935831 as f32, 0.0001 as f32)
        let ok_lsp: bool = parity_near(l_sp_sc, 0.00935831 as f32, 0.0001 as f32)
        let ok_ldi: bool = parity_near(l_di_sc, 0.046791553 as f32, 0.0001 as f32)
        let ok_lui: bool = parity_near(l_ui_sc, 0.00935831 as f32, 0.0001 as f32)
        let ok_lpr: bool = parity_near(l_pr_thf, 1.0 as f32, 1e-6 as f32)
        let ok_lt0: bool = ok_la && ok_lpt
        let ok_lt1: bool = ok_lsp && ok_ldi
        let ok_lt2: bool = ok_lui && ok_lpr
        let ok_lts: bool = (ok_lt0 && ok_lt1) && ok_lt2
        // The moving triangle has its own prototype. The first world
        // mesh retains the green material and x=0 after the import.
        let ms = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let m1_x0 = mem.load_f32(mem.load_usize(ms + layout.PBRT_TRI_MESH_POSITIONS))
        let m1_mid = mem.load_i32(ms + layout.PBRT_TRI_MESH_MAT_ID)
        let tree_ax = sc + layout.PBRT_SCENE_BVH
        let ro_ax = linalg_shims.vec3_make(10.0625, 0.75, -1.0)
        let rd_ax = linalg_shims.vec3_make(0.0, 0.0, 1.0)
        let ok_ax = scene.scene_finalize(sc) != 0 && bvh.bvh_intersect_p_at(tree_ax, ro_ax, rd_ax, 2.0, 0.0) == 0 && bvh.bvh_intersect_p_at(tree_ax, ro_ax, rd_ax, 2.0, 1.0) != 0
        let ok_imp_x: bool = parity_near(m1_x0, 0.0 as f32, 1e-6 as f32)
        let ok_imp: bool = ok_imp_x && (m1_mid == 1)
        let cvs: usize = mem.load_usize(sc + layout.PBRT_SCENE_CURVES)
        let ncv: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_CURVES)
        let ok_ncv: bool = ncv == 7
        let cv6: usize = curves.curve_resolve(cvs, 6, cv_tmp)
        let cv6_w0: f32 = mem.load_f32(cv6 + layout.PBRT_CURVE47_W0)
        let ok_cvw: bool = parity_near(cv6_w0, 1.0 as f32, 1e-6 as f32)
        let ok_cv: bool = ok_ncv && ok_cvw
        scene_files.write_text(mem.literal("build/test_tmp/iss47_nowb.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 4\nTranslate 0 0 -5\nCamera \"perspective\" \"float fov\" 45 \"float screenwindow\" [ -0.25 0.75 -0.5 0.5 ]\n"))
        scene.scene_init(sc2)
        parser.parse_scene_file(mem.literal("build/test_tmp/iss47_nowb.pbrt"), sc2)
        let f2_pix_p: usize = sc2 + layout.PBRT_SCENE_FILM + layout.PBRT_FILM_PIXELS
        let f2_pix: usize = mem.load_usize(f2_pix_p)
        ffi.lml_free(f2_pix)
        mem.store_usize(f2_pix_p, 0)
        scene.scene_finalize(sc2)
        let c2_oz_p: usize = sc2 + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_RENDER_ORIGIN + layout.VEC3F_Z
        let c2_sw0: f32 = mem.load_f32(sc2 + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_SCREEN_X0)
        let c2_sw1: f32 = mem.load_f32(sc2 + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_SCREEN_X1)
        let c2_oz: f32 = mem.load_f32(c2_oz_p)
        let ok_sw0: bool = parity_near(c2_sw0, -0.25 as f32, 1e-6 as f32)
        let ok_sw1: bool = parity_near(c2_sw1, 0.75 as f32, 1e-6 as f32)
        let ok_oz: bool = parity_near(c2_oz, 5.0 as f32, 1e-6 as f32)
        let ok_sw: bool = (ok_sw0 && ok_sw1) && ok_oz
        scene.scene_free(sc2)
        scene.scene_free(sc)
        let a0: bool = ok_esc && ok_v2
        let a1: bool = ok_pre && ok_rcs
        let a2: bool = ok_med && ok_bil
        let a3: bool = ok_lts && ok_ax
        let a4: bool = ok_imp && ok_cv
        let b01: bool = a0 && a1
        let b23: bool = a2 && a3
        let b45: bool = a4 && ok_sw
        ffi.lml_test_record(mem.literal("parity/parser_lexer_iss47"), ((b01 && b23) && b45) as i32)
    } else {
        scene.scene_free(sc)
        ffi.lml_test_record(mem.literal("parity/parser_lexer_iss47"), 0)
    }
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss47_main.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss47_imp.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss47_proj.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss47_nowb.pbrt"))
}

fn test_iss51_iss52_parity() {
    let bvh_2: usize = mem.stack(1024, 16)
    let si: usize = mem.stack(512, 16)
    let sh: usize = mem.stack(256, 16)
    mem.fill(bvh_2, 0, 1024 as usize)
    mem.fill(si, 0, 512 as usize)
    mem.fill(sh, 0, 256 as usize)
    let nan_f: f32 = 0.0 as f32 / 0.0 as f32
    let ro_ok: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -5.0 as f32)
    let rd_ok: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let rd_nan: rec.Vec3f = linalg_shims.vec3_make(nan_f, 0.0 as f32, 1.0 as f32)
    let ro_nan: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, nan_f, -5.0 as f32)
    let pts: usize = mem.stack(36, 16)
    let idx: usize = mem.stack(12, 4)
    let mesh: usize = mem.stack(256, 16)
    mem.fill(mesh, 0, 256 as usize)
    let p0: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, 0.0 as f32)
    let p1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, -1.0 as f32, 0.0 as f32)
    let p2: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    codec.write_vec3f(pts, p0)
    codec.write_vec3f(pts + layout.VEC3F_SIZE, p1)
    codec.write_vec3f(pts + 2 as usize * layout.VEC3F_SIZE, p2)
    mem.store_i32(idx, 0)
    mem.store_i32(idx + 4, 1)
    mem.store_i32(idx + 8, 2)
    mem.store_i32(mesh, 3)
    mem.store_i32(mesh + 4, 1)
    mem.store_usize(mesh + 8, pts)
    mem.store_usize(mesh + 32, idx)
    mem.store_i32(mesh + 44, -1)
    mem.store_i32(mesh + 52, -1)
    mem.store_i32(mesh + 56, -1)
    let bok: i32 = bvh.bvh_build_all(bvh_2, mesh, 1, 0, 0, 0, 0)
    let hit_ok: i32 = bvh.bvh_intersect_p(bvh_2, ro_ok, rd_ok, 100.0 as f32)
    let hit_nan_d: i32 = bvh.bvh_intersect_p(bvh_2, ro_ok, rd_nan, 100.0 as f32)
    let hit_nan_o: i32 = bvh.bvh_intersect_p(bvh_2, ro_nan, rd_ok, 100.0 as f32)
    let hit_nan_t: i32 = bvh.bvh_intersect_p(bvh_2, ro_ok, rd_ok, nan_f)
    let hit_ci_ok: i32 = bvh.bvh_intersect(bvh_2, ro_ok, rd_ok, 100.0 as f32, si)
    let hit_ci_nd: i32 = bvh.bvh_intersect(bvh_2, ro_ok, rd_nan, 100.0 as f32, si)
    bvh.bvh_free(bvh_2)
    let b0: bool = bok != 0
    let b1: bool = hit_ok != 0
    let b2: bool = hit_nan_d == 0
    let b3: bool = hit_nan_o == 0
    let b4: bool = hit_nan_t == 0
    let b5: bool = hit_ci_ok != 0
    let b6: bool = hit_ci_nd == 0
    let a0: bool = b0 && b1
    let a1: bool = b2 && b3
    let a2: bool = b4 && b5
    let a3: bool = a0 && a1
    ffi.lml_test_record(mem.literal("parity/iss51_52_misc"), (a3 && (a2 && b6)) as i32)
}

fn iss36_wr_i32(base: usize, off: i64, val: i32) {
    mem.store_i32(base + off as usize, val)
}

fn iss36_wr_i64(base: usize, off: i64, val: i64) {
    mem.store_i64(base + off as usize, val)
}

// Checks a single NanoVDB affine Map case (mode 0 = neg scale, mode 1 = 45deg Z rot + neg Z scale).
// Builds an uncompressed single-grid NanoVDB buffer using raw i32/i64 bit patterns so it is
// layout-identical in both FP32 and FP64 builds.
fn check_iss36_case(mode: i32) -> bool {
    let grid: usize = mem.stack(layout.PBRT_NANO_VDB_GRID_SIZE, 8)
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let buf: usize = ffi.lml_alloc_zero(307432)
    if buf == 0 {
        return false
    }
    iss36_wr_i64(buf, 0, 3477417000310825294)
    iss36_wr_i32(buf, 8, 67108864)
    iss36_wr_i32(buf, 12, 1)
    iss36_wr_i64(buf, 16, 307232)
    iss36_wr_i64(buf, 24, 307232)
    let hash: i64 = nanovdb.nanovdb_string_hash(mem.literal("density"))
    iss36_wr_i64(buf, 32, hash)
    iss36_wr_i32(buf, 152, 8)
    mem.copy(buf + 192, mem.literal("density"), 8 as usize)
    let g: usize = buf + 200
    iss36_wr_i64(g, 0, 3477417000310825294)
    iss36_wr_i32(g, 16, 67108864)
    iss36_wr_i32(g, 20, 6)
    iss36_wr_i32(g, 28, 1)
    iss36_wr_i64(g, 32, 307232)
    mem.copy(g + 40, mem.literal("density"), 8 as usize)
    iss36_wr_i32(g, 632, 2)
    iss36_wr_i32(g, 636, 1)
    if mode != 0 {
        iss36_wr_i32(g, 296, 1052050675)
        iss36_wr_i32(g, 300, -1095432973)
        iss36_wr_i32(g, 308, 1052050675)
        iss36_wr_i32(g, 312, 1052050675)
        iss36_wr_i32(g, 328, -1090519040)
        iss36_wr_i32(g, 332, 1068827891)
        iss36_wr_i32(g, 336, 1068827891)
        iss36_wr_i32(g, 344, -1078655757)
        iss36_wr_i32(g, 348, 1068827891)
        iss36_wr_i32(g, 364, -1073741824)
        iss36_wr_i32(g, 368, 1065353216)
        iss36_wr_i32(g, 372, -1073741824)
        iss36_wr_i32(g, 376, 1084227584)
        iss36_wr_i32(g, 380, 1065353216)
        iss36_wr_i64(g, 384, 4600040671590431693)
        iss36_wr_i64(g, 392, -4623331365264344115)
        iss36_wr_i64(g, 408, 4600040671590431693)
        iss36_wr_i64(g, 416, 4600040671590431693)
        iss36_wr_i64(g, 448, -4620693217682128896)
        iss36_wr_i64(g, 456, 4609047870845172685)
        iss36_wr_i64(g, 464, 4609047870845172685)
        iss36_wr_i64(g, 480, -4614324166009603123)
        iss36_wr_i64(g, 488, 4609047870845172685)
        iss36_wr_i64(g, 520, -4611686018427387904)
        iss36_wr_i64(g, 528, 4607182418800017408)
        iss36_wr_i64(g, 536, -4611686018427387904)
        iss36_wr_i64(g, 544, 4617315517961601024)
        iss36_wr_i64(g, 552, 4607182418800017408)
        iss36_wr_i64(g, 560, -4614050976882579290)
        iss36_wr_i64(g, 568, -4611686018427387904)
        iss36_wr_i64(g, 576, 4609434218613702656)
        iss36_wr_i64(g, 584, 4615007138827162707)
        iss36_wr_i64(g, 592, 4613824659599567014)
        iss36_wr_i64(g, 600, 4617315517961601024)
    } else {
        iss36_wr_i32(g, 296, -1090519040)
        iss36_wr_i32(g, 312, -1090519040)
        iss36_wr_i32(g, 328, -1090519040)
        iss36_wr_i32(g, 332, -1073741824)
        iss36_wr_i32(g, 348, -1073741824)
        iss36_wr_i32(g, 364, -1073741824)
        iss36_wr_i32(g, 368, 1082130432)
        iss36_wr_i32(g, 372, 1082130432)
        iss36_wr_i32(g, 376, 1082130432)
        iss36_wr_i32(g, 380, 1065353216)
        iss36_wr_i64(g, 384, -4620693217682128896)
        iss36_wr_i64(g, 416, -4620693217682128896)
        iss36_wr_i64(g, 448, -4620693217682128896)
        iss36_wr_i64(g, 456, -4611686018427387904)
        iss36_wr_i64(g, 488, -4611686018427387904)
        iss36_wr_i64(g, 520, -4611686018427387904)
        iss36_wr_i64(g, 528, 4616189618054758400)
        iss36_wr_i64(g, 536, 4616189618054758400)
        iss36_wr_i64(g, 544, 4616189618054758400)
        iss36_wr_i64(g, 552, 4607182418800017408)
        iss36_wr_i64(g, 560, 4602678819172646912)
        iss36_wr_i64(g, 568, 4602678819172646912)
        iss36_wr_i64(g, 576, 4602678819172646912)
        iss36_wr_i64(g, 584, 4616189618054758400)
        iss36_wr_i64(g, 592, 4616189618054758400)
        iss36_wr_i64(g, 600, 4616189618054758400)
    }
    iss36_wr_i64(g, 696, 64)
    iss36_wr_i64(g, 728, 5)
    iss36_wr_i32(g, 748, 7)
    iss36_wr_i32(g, 752, 7)
    iss36_wr_i32(g, 756, 7)
    iss36_wr_i32(g, 760, 1)
    iss36_wr_i32(g, 772, 1090519040)
    iss36_wr_i64(g, 808, 96)
    iss36_wr_i64(g, 4960, 1)
    iss36_wr_i32(g, 9060, 1090519040)
    iss36_wr_i64(g, 9088, 270400)
    iss36_wr_i64(g, 271776, 1)
    iss36_wr_i32(g, 272292, 1090519040)
    iss36_wr_i64(g, 272320, 33856)
    iss36_wr_i32(g, 305172, 1090519040)
    iss36_wr_i32(g, 305184, 1056964608)
    iss36_wr_i32(g, 305408, 1077936128)
    iss36_wr_i32(g, 305516, 1084227584)
    iss36_wr_i32(g, 306772, 1088421888)
    iss36_wr_i32(g, 307228, 1090519040)
    let rc: i32 = nanovdb.nanovdb_read_mem(buf, 307432, mem.literal("density"), grid)
    ffi.lml_free(buf)
    if rc != 1 {
        return false
    }
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 4)
    linalg_shims.xform_identity(med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    let wb: rec.Bounds3f = nanovdb.nanovdb_world_bounds_f32(grid)
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, wb)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0 as f32)
    mem.store_usize(med + layout.PBRT_MEDIUM_DENSITY, grid)
    media.medium_build_majorant(med)
    let mg: usize = mem.load_usize(med + layout.PBRT_MEDIUM_MAJORANT_GRID)
    if mg == 0 {
        nanovdb.nanovdb_free(grid)
        return false
    }
    var idx: i64 = 0
    var mx: f32 = 0.0 as f32
    var mx1: f32 = 0.0
    loop {
        let cv: f32 = mem.load_f32(mg + idx as usize * 4)
        mx1 = if cv > mx { cv } else { mx }
        let idx1: i64 = idx + 1
        if !(idx1 < 262144) {
            break
        }
        idx = idx1
        mx = mx1
    }
    let ok_peak: bool = mx1 >= 7.999 as f32
    let bp0: rec.Vec3f = wb.lo
    let bp1: rec.Vec3f = wb.hi
    let bx0: f32 = bp0.x
    let by0: f32 = bp0.y
    let bz0: f32 = bp0.z
    let dx: f32 = bp1.x - bx0
    let dy: f32 = bp1.y - by0
    let dz: f32 = bp1.z - bz0
    var pi: i32 = 0
    var all_le: bool = ok_peak
    var all_le1: bool = false
    loop {
        let ix_i: i32 = pi & 7
        let iy_i: i32 = (pi as u32 >> 3 as u32) as i32 & 7
        let iz_i: i32 = (pi as u32 >> 6 as u32) as i32
        let fx_p: f32 = ix_i as f32 + 0.5 as f32
        let fy_p: f32 = iy_i as f32 + 0.5 as f32
        let fz_p: f32 = iz_i as f32 + 0.5 as f32
        let u: f32 = fx_p / 8.0 as f32
        let v: f32 = fy_p / 8.0 as f32
        let w: f32 = fz_p / 8.0 as f32
        let ux: f32 = u * dx
        let vy: f32 = v * dy
        let wz: f32 = w * dz
        let px: f32 = bx0 + ux
        let py: f32 = by0 + vy
        let pt: rec.Vec3f = linalg_shims.vec3_make(px, py, bz0 + wz)
        let sv: f32 = nanovdb.nanovdb_sample_trilinear_world(grid, pt)
        let cx_f: f32 = u * 64.0 as f32
        let cy_f: f32 = v * 64.0 as f32
        let cz_f: f32 = w * 64.0 as f32
        let cz_sh: i32 = cz_f as i32 << 12
        let cidx64: i64 = ((cz_sh | (cy_f as i32 << 6)) | cx_f as i32) as u32 as i64
        let mcv: f32 = mem.load_f32(mg + cidx64 as usize * 4)
        all_le1 = all_le && (sv <= (mcv + 0.001 as f32))
        let pi1: i32 = pi + 1
        if !(pi1 < 512) {
            break
        }
        pi = pi1
        all_le = all_le1
    }
    ffi.lml_free(mg)
    nanovdb.nanovdb_free(grid)
    return all_le1
}

fn test_nanovdb_majorant_8corner_iss36() {
    let ok0: bool = check_iss36_case(0)
    let ok1: bool = check_iss36_case(1)
    ffi.lml_test_record(mem.literal("parity/nanovdb_majorant_8corner"), (ok0 && ok1) as i32)
}

fn test_iss37_infinite_illuminance() {
    let iu: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let iz: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let rc0: i32 = ffi.lml_img_init(iu, 64, 64, 3, 2, 0)
    let rc1: i32 = ffi.lml_img_init(iz, 16, 16, 3, 2, 0)
    let ok_i0: bool = rc0 != 0
    if !(ok_i0 && (rc1 != 0)) {
        ffi.lml_test_record(mem.literal("parity/iss37_inf_illuminance"), 0)
        return
    }
    var y: i32 = 0
    while !(y >= 64) {
        var x: i32 = 0
        loop {
            image.image_set_channel(iu, x, y, 0, 1.0 as f32)
            image.image_set_channel(iu, x, y, 1, 1.0 as f32)
            image.image_set_channel(iu, x, y, 2, 1.0 as f32)
            let x1: i32 = x + 1
            if !(x1 < 64) {
                break
            }
            x = x1
        }
        let y1: i32 = y + 1
        y = y1
    }
    let w0: i32 = image_io.image_write(mem.literal("build/test_tmp/iss37_unif.pfm"), iu)
    let w1: i32 = image_io.image_write(mem.literal("build/test_tmp/iss37_zero.pfm"), iz)
    ffi.lml_img_free(iu)
    ffi.lml_img_free(iz)
    let ws: i32 = image_io.write_entire_file(fixtures.p_iss37_sc(), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nLightSource \"infinite\" \"float illuminance\" 10\nLightSource \"infinite\" \"string filename\" \"iss37_unif.pfm\" \"float illuminance\" 10\nLightSource \"infinite\" \"string filename\" \"iss37_zero.pfm\" \"float illuminance\" 10\n"), 299)
    let w_ok0: bool = w0 != 0
    let w_ok1: bool = w1 != 0
    let w_oks: bool = ws != 0
    if !((w_ok0 && w_ok1) && w_oks) {
        ffi.lml_fs_remove(mem.literal("build/test_tmp/iss37_unif.pfm"))
        ffi.lml_fs_remove(mem.literal("build/test_tmp/iss37_zero.pfm"))
        ffi.lml_fs_remove(fixtures.p_iss37_sc())
        ffi.lml_test_record(mem.literal("parity/iss37_inf_illuminance"), 0)
        return
    }
    scene.scene_init(sc)
    let prc: i32 = parser.parse_scene_file(fixtures.p_iss37_sc(), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss37_unif.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss37_zero.pfm"))
    ffi.lml_fs_remove(fixtures.p_iss37_sc())
    let p_ok: bool = prc != 0
    let nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    if !(p_ok && (nl >= 3)) {
        scene.scene_free(sc)
        ffi.lml_test_record(mem.literal("parity/iss37_inf_illuminance"), 0)
        return
    }
    let lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lam: rec.F32x4 = swl.lambda
    let up: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let le0: rec.F32x4 = lights.light_le(lts, up, lam)
    let le1: rec.F32x4 = lights.light_le(lts + layout.PBRT_LIGHT_SIZE, up, lam)
    let le2: rec.F32x4 = lights.light_le(lts + 2 as usize * layout.PBRT_LIGHT_SIZE, up, lam)
    let r0: f32 = le0.x
    let pos0: bool = r0 > 0.0 as f32
    let ok_rat: bool = approx_f(le1.x / r0, 1.0 as f32, 0.01 as f32)
    let ok_z: bool = le2.x == 0.0 as f32
    let all_ok: bool = (pos0 && ok_rat) && ok_z
    scene.scene_free(sc)
    ffi.lml_test_record(mem.literal("parity/iss37_inf_illuminance"), all_ok as i32)
}

fn iss56_approx_rel(got: f32, exp: f32, rel_tol: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(got - exp)
    let ae: f32 = ffi.fabs_f32(exp)
    return ad <= ((ae * rel_tol) + 1e-6 as f32)
}

fn iss56_vec4_rel_ok(a: rec.F32x4, b: rec.F32x4, rel_tol: f32) -> bool {
    let k0: bool = iss56_approx_rel(a.x, b.x, rel_tol)
    let k1: bool = iss56_approx_rel(a.y, b.y, rel_tol)
    let k2: bool = iss56_approx_rel(a.z, b.z, rel_tol)
    let k3: bool = iss56_approx_rel(a.w, b.w, rel_tol)
    let k01: bool = k0 && k1
    return k01 && (k2 && k3)
}

fn iss56_vec4_differs(a: rec.F32x4, b: rec.F32x4, tol: f32) -> bool {
    let ok_value: bool = iss56_vec4_rel_ok(a, b, tol)
    return !ok_value
}

fn iss56_check_reject(scene_txt: usize) -> bool {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let ws: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss56_sc.pbrt"), scene_txt)
    if ws == 0 {
        ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_sc.pbrt"))
        return false
    }
    scene.scene_init(sc)
    let prc: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc.pbrt"), sc)
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_sc.pbrt"))
    return prc == 0
}

fn iss56_rm_all() {
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_quad.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_unif.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_black.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_aces.exr"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_nan.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_inf.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_gray.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_sc.pbrt"))
}

fn test_textured_area_light_iss56() {
    let iq: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let iu: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ib: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let ia: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let im_nf: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let md: usize = mem.stack(layout.LML_EXR_META56_SIZE, 4)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let ls_pow: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let ls_bvh: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let le: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    let cust_cs: usize = mem.stack(layout.RGB_COLOR_SPACE_SIZE, 8)
    let cust_illum: usize = mem.stack(1884, 4)
    rgb2spec_init.colorspace_init_builtins()
    let srgb: usize = spectrum.colorspace_srgb()
    let aces: usize = spectrum.colorspace_for_image(4)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let lam: rec.F32x4 = swl.lambda
    let nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let c0: i32 = ffi.lml_img_init(iq, 2, 2, 3, 2, 0)
    let c1: i32 = ffi.lml_img_init(iu, 2, 2, 3, 2, 0)
    let c2: i32 = ffi.lml_img_init(ib, 2, 2, 3, 2, 0)
    let c3: i32 = ffi.lml_img_init(ia, 2, 2, 3, 2, 0)
    let ci0: bool = c0 != 0
    let ci1: bool = c1 != 0
    let ci2: bool = c2 != 0
    let ci3: bool = c3 != 0
    let ci01: bool = ci0 && ci1
    if ci01 && (ci2 && ci3) {
        image.image_set_channel(iq, 0, 0, 0, 1.0 as f32)
        image.image_set_channel(iq, 1, 0, 1, 1.0 as f32)
        image.image_set_channel(iq, 0, 1, 2, 1.0 as f32)
        image.image_set_channel(iq, 1, 1, 0, 1.0 as f32)
        image.image_set_channel(iq, 1, 1, 1, 1.0 as f32)
        var fy: i32 = 0
        while !(fy >= 2) {
            var fx: i32 = 0
            loop {
                image.image_set_channel(iu, fx, fy, 0, 0.5 as f32)
                image.image_set_channel(iu, fx, fy, 1, 0.25 as f32)
                image.image_set_channel(iu, fx, fy, 2, 0.125 as f32)
                image.image_set_channel(ia, fx, fy, 0, 1.0 as f32)
                image.image_set_channel(ia, fx, fy, 1, 1.0 as f32)
                image.image_set_channel(ia, fx, fy, 2, 1.0 as f32)
                let fx1: i32 = fx + 1
                if !(fx1 < 2) {
                    break
                }
                fx = fx1
            }
            let fy1: i32 = fy + 1
            fy = fy1
        }
        codec.write_lml_exr_meta56(md, rec.zero_lml_exr_meta56())
        mem.store_i32(md + layout.LML_EXR_META56_FLAGS, 31)
        mem.store_i32(md + layout.LML_EXR_META56_DATA_WINDOW + 8, 1)
        mem.store_i32(md + layout.LML_EXR_META56_DATA_WINDOW + 12, 1)
        mem.store_i32(md + layout.LML_EXR_META56_DISPLAY_WINDOW + 8, 1)
        mem.store_i32(md + layout.LML_EXR_META56_DISPLAY_WINDOW + 12, 1)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES, 1060902221)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES + 4, 1049089383)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES + 8, 0)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES + 12, 1065353216)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES + 16, 953267991)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES + 20, -1113738707)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES + 24, 1050981182)
        mem.store_i32(md + layout.LML_EXR_META56_CHROMATICITIES + 28, 1051517717)
        let wq: i32 = image_io.image_write(mem.literal("build/test_tmp/iss56_quad.pfm"), iq)
        let wu: i32 = image_io.image_write(mem.literal("build/test_tmp/iss56_unif.pfm"), iu)
        let wb: i32 = image_io.image_write(mem.literal("build/test_tmp/iss56_black.pfm"), ib)
        let wa: i32 = image_io.image_write_meta(mem.literal("build/test_tmp/iss56_aces.exr"), ia, md)
        ffi.lml_img_free(iq)
        ffi.lml_img_free(iu)
        ffi.lml_img_free(ib)
        ffi.lml_img_free(ia)
        let wn: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/iss56_nan.pfm"), fixtures.b_iss56_nan(), 24)
        let wi: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/iss56_inf.pfm"), fixtures.b_iss56_inf(), 24)
        let wg: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/iss56_gray.pfm"), fixtures.b_iss56_gray(), 16)
        let w01: i32 = wq & wu
        let w23: i32 = wb & wa
        let w45: i32 = wn & wi
        let w03: i32 = w01 & w23
        if (w03 & (w45 & wg)) != 0 {
            var visit_t1_fail: bool = false
            let t1_w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss56_sc.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_quad.pfm\" \"bool twosided\" true\nShape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ 0 0 0 2 0 0 2 2 0 0 2 0 ] \"point2 uv\" [ 0 0 1 0 1 1 0 1 ]\nAttributeEnd\n"))
            scene.scene_init(sc)
            let t1_p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc.pbrt"), sc)
            let t1_f: i32 = scene.scene_finalize(sc)
            let t1_nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
            let t1_o0: bool = t1_w != 0
            let t1_o1: bool = t1_p != 0
            let t1_o2: bool = t1_f != 0
            let t1_o3: bool = t1_nl == 2
            let t1_01: bool = t1_o0 && t1_o1
            if t1_01 && (t1_o2 && t1_o3) {
                let t1_lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                let t1_meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                let t1_img: usize = mem.load_usize(t1_lts + layout.PBRT_LIGHT_AUX)
                let t1_scale: f32 = mem.load_f32(t1_lts + layout.PBRT_LIGHT_SCALE)
                let t1_area: f32 = mem.load_f32(t1_lts + layout.PBRT_LIGHT_P0)
                if t1_img != 0 {
                    let uv00: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.75 as f32)
                    let uv01: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.25 as f32)
                    let uv10: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.75 as f32, y: 0.0 }, 0.75 as f32)
                    let uv11: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.75 as f32, y: 0.0 }, 0.25 as f32)
                    let L_00: rec.F32x4 = lights.light_area_l(t1_lts, nz, uv00, nz, lam)
                    let L_01: rec.F32x4 = lights.light_area_l(t1_lts, nz, uv01, nz, lam)
                    let L_10: rec.F32x4 = lights.light_area_l(t1_lts, nz, uv10, nz, lam)
                    let L_11: rec.F32x4 = lights.light_area_l(t1_lts, nz, uv11, nz, lam)
                    let pr00: f32 = image_io.image_get_channel(t1_img, 0, 0, 0, 1)
                    let pg00: f32 = image_io.image_get_channel(t1_img, 0, 0, 1, 1)
                    let pb00: f32 = image_io.image_get_channel(t1_img, 0, 0, 2, 1)
                    let rgb00: rec.Vec3f = linalg_shims.vec3_make(pr00, pg00, pb00)
                    let sp00: rec.F32x4 = materials.illuminant_in_space(srgb, rgb00, lam)
                    let vsc1: rec.F32x4 = rec.F32x4 { x: t1_scale, y: 0.0, z: 0.0, w: 0.0 }
                    let vsc1b: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vsc1, rec.zero_f32x4())
                    let ok_vflip: bool = iss56_vec4_rel_ok(L_00, vec.fmul_f32x4(sp00, vsc1b), 0.0001 as f32)
                    let ok_d01: bool = iss56_vec4_differs(L_00, L_01, 0.01 as f32)
                    let ok_d10: bool = iss56_vec4_differs(L_00, L_10, 0.01 as f32)
                    let ok_d11: bool = iss56_vec4_differs(L_00, L_11, 0.01 as f32)
                    let ref1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.5 as f32, 2.0 as f32)
                    let u_s: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.25 as f32)
                    let sli: rec.LightLiSample = lights.light_sample_li(t1_lts, t1_meshes, ref1, nz, u_s, 0.0 as f32, lam, 0)
                    let ok_sli0: bool = sli.valid == 1
                    let ok_sli: bool = ok_sli0 && (sli.radiance.x > 0.0 as f32)
                    let u_dir: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.5 as f32)
                    let le_ok_rc: i32 = bdpt.light_sample_le(t1_lts, t1_meshes, u_s, u_dir, 0.0 as f32, lam, le)
                    let le_L: rec.F32x4 = codec.read_f32x4(le + layout.LIGHT_LE_SAMPLE_RADIANCE)
                    let le_d: rec.Vec3f = codec.read_vec3f(le + layout.LIGHT_LE_SAMPLE_DIRECTION)
                    let le_n: rec.Vec3f = codec.read_vec3f(le + layout.LIGHT_LE_SAMPLE_NORMAL)
                    let le_uv: rec.Vec2f = codec.read_vec2f(le + layout.LIGHT_LE_SAMPLE_UV)
                    let le_ref: rec.F32x4 = lights.light_area_l(t1_lts, le_n, le_uv, le_d, lam)
                    let ok_le0: bool = le_ok_rc == 1
                    let ok_le1: bool = iss56_vec4_rel_ok(le_L, le_ref, 0.0001 as f32)
                    let ok_le: bool = ok_le0 && ok_le1
                    let pr10: f32 = image_io.image_get_channel(t1_img, 1, 0, 0, 1)
                    let pg10: f32 = image_io.image_get_channel(t1_img, 1, 0, 1, 1)
                    let pb10: f32 = image_io.image_get_channel(t1_img, 1, 0, 2, 1)
                    let pr01: f32 = image_io.image_get_channel(t1_img, 0, 1, 0, 1)
                    let pg01: f32 = image_io.image_get_channel(t1_img, 0, 1, 1, 1)
                    let pb01: f32 = image_io.image_get_channel(t1_img, 0, 1, 2, 1)
                    let pr11: f32 = image_io.image_get_channel(t1_img, 1, 1, 0, 1)
                    let pg11: f32 = image_io.image_get_channel(t1_img, 1, 1, 1, 1)
                    let pb11: f32 = image_io.image_get_channel(t1_img, 1, 1, 2, 1)
                    let rgb10: rec.Vec3f = linalg_shims.vec3_make(pr10, pg10, pb10)
                    let rgb01: rec.Vec3f = linalg_shims.vec3_make(pr01, pg01, pb01)
                    let rgb11: rec.Vec3f = linalg_shims.vec3_make(pr11, pg11, pb11)
                    let sp10: rec.F32x4 = materials.illuminant_in_space(srgb, rgb10, lam)
                    let sp01: rec.F32x4 = materials.illuminant_in_space(srgb, rgb01, lam)
                    let sp11: rec.F32x4 = materials.illuminant_in_space(srgb, rgb11, lam)
                    let ps2: rec.F32x4 = vec.fadd_f32x4(vec.fadd_f32x4(vec.fadd_f32x4(sp00, sp10), sp01), sp11)
                    let vscq0: rec.F32x4 = rec.F32x4 { x: (t1_scale / 4.0 as f32), y: 0.0, z: 0.0, w: 0.0 }
                    let vscq: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vscq0, rec.zero_f32x4())
                    let lavg: rec.F32x4 = vec.fmul_f32x4(ps2, vscq)
                    let vm0: rec.F32x4 = rec.F32x4 { x: (6.2831855 as f32 * t1_area), y: 0.0, z: 0.0, w: 0.0 }
                    let vm: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vm0, rec.zero_f32x4())
                    let phi_exp: rec.F32x4 = vec.fmul_f32x4(lavg, vm)
                    let phi_got: rec.F32x4 = light_setup.light_phi(t1_lts, lam)
                    let ok_phi: bool = iss56_vec4_rel_ok(phi_got, phi_exp, 0.0001 as f32)
                    light_setup.light_sampler_init(ls_pow, 1, t1_lts, t1_nl, t1_meshes)
                    light_setup.light_sampler_init(ls_bvh, 2, t1_lts, t1_nl, t1_meshes)
                    let pk: i32 = mem.load_i32(ls_pow + layout.PBRT_LIGHT_SAMPLER_KIND)
                    let psum: f64 = mem.load_f64(ls_pow + layout.PBRT_LIGHT_SAMPLER_POWER + layout.POWER_ALIAS_SUM)
                    let bif: usize = mem.load_usize(ls_bvh + layout.PBRT_LIGHT_SAMPLER_INFINITE_FLAGS)
                    let bif0: i32 = mem.load_i32(bif)
                    let ok_sp0: bool = pk == 1
                    let ok_sp1: bool = psum > 0.0
                    let ok_sb: bool = bif0 == 0
                    let ok_samp: bool = (ok_sp0 && ok_sp1) && ok_sb
                    light_setup.light_sampler_free(ls_pow)
                    light_setup.light_sampler_free(ls_bvh)
                    scene.scene_free(sc)
                    let t1a: bool = ok_vflip && ok_d01
                    let t1b: bool = ok_d10 && ok_d11
                    let t1c: bool = ok_sli && ok_le
                    let t1d: bool = ok_phi && ok_samp
                    let t1ab: bool = t1a && t1b
                    ffi.lml_test_record(mem.literal("parity/iss56_area_tri_uv"), (t1ab && (t1c && t1d)) as i32)
                } else {
                    visit_t1_fail = true
                }
            } else {
                visit_t1_fail = true
            }
            if visit_t1_fail {
                scene.scene_free(sc)
                ffi.lml_test_record(mem.literal("parity/iss56_area_tri_uv"), 0)
            }
            let t2_w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss56_sc.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_quad.pfm\"\nShape \"disk\" \"float radius\" 1 \"float z\" 2\nAttributeEnd\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_quad.pfm\"\nShape \"bilinearmesh\" \"integer indices\" [ 0 1 2 3 ] \"point3 P\" [ 0 0 0 2 0 0 0 2 0 2 2 0 ] \"point2 uv\" [ 0 0 1 0 0 1 1 1 ]\nAttributeEnd\n"))
            scene.scene_init(sc)
            let t2_p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc.pbrt"), sc)
            let t2_f: i32 = scene.scene_finalize(sc)
            let t2_nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
            let t2_o0: bool = t2_w != 0
            let t2_o1: bool = t2_p != 0
            let t2_o2: bool = t2_f != 0
            let t2_o3: bool = t2_nl == 2
            let t2_01: bool = t2_o0 && t2_o1
            if t2_01 && (t2_o2 && t2_o3) {
                let t2_lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                let t2_meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                let t2_l1: usize = t2_lts + layout.PBRT_LIGHT_SIZE
                let t2_i0: usize = mem.load_usize(t2_lts + layout.PBRT_LIGHT_AUX)
                let t2_i1: usize = mem.load_usize(t2_l1 + layout.PBRT_LIGHT_AUX)
                let t2_hi0: bool = t2_i0 != 0
                let t2_hi1: bool = t2_i1 != 0
                let uv_a: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.25 as f32)
                let uv_b: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.75 as f32, y: 0.0 }, 0.75 as f32)
                let d_la: rec.F32x4 = lights.light_area_l(t2_lts, nz, uv_a, nz, lam)
                let d_lb: rec.F32x4 = lights.light_area_l(t2_lts, nz, uv_b, nz, lam)
                let b_la: rec.F32x4 = lights.light_area_l(t2_l1, nz, uv_a, nz, lam)
                let b_lb: rec.F32x4 = lights.light_area_l(t2_l1, nz, uv_b, nz, lam)
                let t2_dd: bool = iss56_vec4_differs(d_la, d_lb, 0.01 as f32)
                let t2_bd: bool = iss56_vec4_differs(b_la, b_lb, 0.01 as f32)
                let ref_d: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
                let ref_b: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 3.0 as f32)
                let u2: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.25 as f32)
                let sli_d: rec.LightLiSample = lights.light_sample_li(t2_lts, t2_meshes, ref_d, nz, u2, 0.0 as f32, lam, 0)
                let sli_b: rec.LightLiSample = lights.light_sample_li(t2_l1, t2_meshes, ref_b, nz, u2, 0.0 as f32, lam, 0)
                let t2_sd: bool = sli_d.valid == 1
                let t2_sb: bool = sli_b.valid == 1
                let phi_d: rec.F32x4 = light_setup.light_phi(t2_lts, lam)
                let phi_b: rec.F32x4 = light_setup.light_phi(t2_l1, lam)
                let t2_pd: bool = phi_d.x > 0.0 as f32
                let t2_pb: bool = phi_b.x > 0.0 as f32
                scene.scene_free(sc)
                let t2a: bool = t2_hi0 && t2_hi1
                let t2b: bool = t2_dd && t2_bd
                let t2c: bool = t2_sd && t2_sb
                let t2d: bool = t2_pd && t2_pb
                let t2cd: bool = t2c && t2d
                ffi.lml_test_record(mem.literal("parity/iss56_area_shapes"), ((t2a && t2b) && t2cd) as i32)
            } else {
                scene.scene_free(sc)
                ffi.lml_test_record(mem.literal("parity/iss56_area_shapes"), 0)
            }
            var visit_t3_fail: bool = false
            let t3_w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss56_sc.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nColorSpace \"srgb\"\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_aces.exr\"\nShape \"trianglemesh\" \"integer indices\" [ 0 1 2 ] \"point3 P\" [ 0 0 0 2 0 0 0 2 0 ] \"point2 uv\" [ 0 0 1 0 0 1 ]\nAttributeEnd\n"))
            scene.scene_init(sc)
            let t3_p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc.pbrt"), sc)
            let t3_f: i32 = scene.scene_finalize(sc)
            let t3_nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
            let t3_o0: bool = t3_w != 0
            let t3_o1: bool = t3_p != 0
            let t3_o2: bool = t3_f != 0
            let t3_o3: bool = t3_nl == 1
            let t3_01: bool = t3_o0 && t3_o1
            if t3_01 && (t3_o2 && t3_o3) {
                let t3_lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                let t3_img: usize = mem.load_usize(t3_lts + layout.PBRT_LIGHT_AUX)
                let t3_cs: usize = mem.load_usize(t3_lts + layout.PBRT_LIGHT_SPECTRUM_TABLE)
                let t3_scale: f32 = mem.load_f32(t3_lts + layout.PBRT_LIGHT_SCALE)
                if t3_img != 0 {
                    let t3_cid: i32 = mem.load_i32(t3_img + layout.PBRT_IMAGE_COLOR_SPACE)
                    let ok_cid: bool = t3_cid == 4
                    let ok_csptr: bool = t3_cs == aces
                    let phot_aces: f32 = spectrum.colorspace_illuminant_photometric(aces)
                    let exp_sc_aces: f32 = 1.0 as f32 / phot_aces
                    let ok_sc_aces: bool = iss56_approx_rel(t3_scale, exp_sc_aces, 0.0001 as f32)
                    let uv_mid: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.0 }, 0.5 as f32)
                    let one3: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
                    let L_aces: rec.F32x4 = lights.light_area_l(t3_lts, nz, uv_mid, nz, lam)
                    let sp_aces: rec.F32x4 = materials.illuminant_in_space(aces, one3, lam)
                    let sp_srgb: rec.F32x4 = materials.illuminant_in_space(srgb, one3, lam)
                    let vsa0: rec.F32x4 = rec.F32x4 { x: exp_sc_aces, y: 0.0, z: 0.0, w: 0.0 }
                    let vsa: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vsa0, rec.zero_f32x4())
                    let exp_L_aces: rec.F32x4 = vec.fmul_f32x4(sp_aces, vsa)
                    let exp_L_srgb: rec.F32x4 = vec.fmul_f32x4(sp_srgb, vsa)
                    let ok_L_aces: bool = iss56_vec4_rel_ok(L_aces, exp_L_aces, 0.0001 as f32)
                    let ok_not_srgb: bool = iss56_vec4_differs(L_aces, exp_L_srgb, 0.001 as f32)
                    codec.write_rgbcolor_space(cust_cs, rec.zero_rgbcolor_space())
                    var cci: i64 = 0
                    loop {
                        mem.store_f32(cust_illum + cci as usize * 4, 5.0 as f32)
                        let cci1: i64 = cci + 1
                        if !(cci1 as u64 < 471 as u64) {
                            break
                        }
                        cci = cci1
                    }
                    mem.store_usize(cust_cs + layout.RGB_COLOR_SPACE_ILLUMINANT, cust_illum)
                    let phot_cust: f32 = spectrum.colorspace_illuminant_photometric(cust_cs)
                    let ok_cust: bool = iss56_approx_rel(phot_cust, 5.0 as f32 * 106.856895 as f32, 0.001 as f32)
                    scene.scene_free(sc)
                    let t3a: bool = ok_cid && ok_csptr
                    let t3b: bool = ok_sc_aces && ok_L_aces
                    let t3c: bool = ok_not_srgb && ok_cust
                    ffi.lml_test_record(mem.literal("parity/iss56_area_aces_iss37"), ((t3a && t3b) && t3c) as i32)
                } else {
                    visit_t3_fail = true
                }
            } else {
                visit_t3_fail = true
            }
            if visit_t3_fail {
                scene.scene_free(sc)
                ffi.lml_test_record(mem.literal("parity/iss56_area_aces_iss37"), 0)
            }
            let t4_w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss56_sc.pbrt"), fixtures.s_iss56_power())
            scene.scene_init(sc)
            let t4_p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc.pbrt"), sc)
            let t4_f: i32 = scene.scene_finalize(sc)
            let t4_nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
            let t4_o0: bool = t4_w != 0
            let t4_o1: bool = t4_p != 0
            let t4_o2: bool = t4_f != 0
            let t4_o3: bool = t4_nl == 3
            let t4_01: bool = t4_o0 && t4_o1
            if t4_01 && (t4_o2 && t4_o3) {
                let t4_lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
                let t4_meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
                let t4_l1: usize = t4_lts + layout.PBRT_LIGHT_SIZE
                let t4_sc0: f32 = mem.load_f32(t4_lts + layout.PBRT_LIGHT_SCALE)
                let t4_sc1: f32 = mem.load_f32(t4_l1 + layout.PBRT_LIGHT_SCALE)
                let t4_i2: usize = mem.load_usize((t4_lts + 2 as usize * layout.PBRT_LIGHT_SIZE) + layout.PBRT_LIGHT_AUX)
                let ly0_p: usize = srgb + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 12
                let ly1_p: usize = srgb + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 16
                let ly2_p: usize = srgb + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB + layout.SQUARE_MATRIX3_ELEMENTS + 20
                let ly0: f32 = mem.load_f32(ly0_p)
                let ly1: f32 = mem.load_f32(ly1_p)
                let ly2: f32 = mem.load_f32(ly2_p)
                let k0: f32 = 0.5 as f32 * ly0
                let k1: f32 = 0.25 as f32 * ly1
                let k2: f32 = 0.125 as f32 * ly2
                let ke: f32 = (((k0 + k1) + k2) * 2.0 as f32) * 3.1415927 as f32
                let phot_sr: f32 = spectrum.colorspace_illuminant_photometric(srgb)
                let base_sc: f32 = 1.0 as f32 / phot_sr
                let ok_sc0: bool = iss56_approx_rel(t4_sc0, base_sc * (100.0 as f32 / ke), 0.0001 as f32)
                let ok_sc1: bool = (t4_sc1 - t4_sc1) == 0.0 as f32
                let uv_m4: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.0 }, 0.5 as f32)
                let L_blk: rec.F32x4 = lights.light_area_l(t4_l1, nz, uv_m4, nz, lam)
                let z0: bool = L_blk.x == 0.0 as f32
                let z1: bool = L_blk.y == 0.0 as f32
                let z2: bool = L_blk.z == 0.0 as f32
                let z3: bool = L_blk.w == 0.0 as f32
                let z01: bool = z0 && z1
                let ok_blk_l: bool = z01 && (z2 && z3)
                let ref_blk: rec.Vec3f = linalg_shims.vec3_make(4.5 as f32, 0.5 as f32, 2.0 as f32)
                let u_blk: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.25 as f32, y: 0.0 }, 0.25 as f32)
                let sli_blk: rec.LightLiSample = lights.light_sample_li(t4_l1, t4_meshes, ref_blk, nz, u_blk, 0.0 as f32, lam, 0)
                let ok_blk_sli: bool = sli_blk.valid == 0
                light_setup.light_sampler_init(ls_bvh, 2, t4_lts, t4_nl, t4_meshes)
                let b4_if: usize = mem.load_usize(ls_bvh + layout.PBRT_LIGHT_SAMPLER_INFINITE_FLAGS)
                let b4_0: i32 = mem.load_i32(b4_if)
                let b4_1: i32 = mem.load_i32(b4_if + 4)
                let ok_b4_0: bool = b4_0 == 0
                let ok_b4: bool = ok_b4_0 && (b4_1 == 2)
                light_setup.light_sampler_free(ls_bvh)
                let ok_ovr: bool = t4_i2 == 0
                scene.scene_free(sc)
                let t4a: bool = ok_sc0 && ok_sc1
                let t4b: bool = ok_blk_l && ok_blk_sli
                let t4c: bool = ok_b4 && ok_ovr
                ffi.lml_test_record(mem.literal("parity/iss56_area_power_and_black"), ((t4a && t4b) && t4c) as i32)
            } else {
                scene.scene_free(sc)
                ffi.lml_test_record(mem.literal("parity/iss56_area_power_and_black"), 0)
            }
            codec.write_pbrt_image(im_nf, rec.zero_pbrt_image())
            let c_nf: i32 = image_io.image_read(mem.literal("build/test_tmp/iss56_nan.pfm"), im_nf)
            let nf_rc: i32 = image.image_has_nonfinite(im_nf)
            ffi.lml_img_free(im_nf)
            let ok_nf_fn: bool = nf_rc == 1
            let ok_nf_helper: bool = (c_nf != 0) && ok_nf_fn
            let r_nan: bool = iss56_check_reject(mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_nan.pfm\"\nShape \"disk\" \"float radius\" 1\n"))
            let r_inf: bool = iss56_check_reject(mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_inf.pfm\"\nShape \"disk\" \"float radius\" 1\n"))
            let r_both: bool = iss56_check_reject(mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAreaLightSource \"diffuse\" \"rgb L\" [ 1 1 1 ] \"string filename\" \"iss56_unif.pfm\"\nShape \"disk\" \"float radius\" 1\n"))
            let r_gray: bool = iss56_check_reject(mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_gray.pfm\"\nShape \"disk\" \"float radius\" 1\n"))
            let r_miss: bool = iss56_check_reject(mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_does_not_exist_xyz.pfm\"\nShape \"disk\" \"float radius\" 1\n"))
            let t5a: bool = ok_nf_helper && r_nan
            let t5b: bool = r_inf && r_both
            let t5c: bool = r_gray && r_miss
            ffi.lml_test_record(mem.literal("parity/iss56_area_reject_invalid"), ((t5a && t5b) && t5c) as i32)
            iss56_rm_all()
            return
        }
    }
    iss56_rm_all()
    ffi.lml_test_record(mem.literal("parity/iss56_area_tri_uv"), 0)
    ffi.lml_test_record(mem.literal("parity/iss56_area_shapes"), 0)
    ffi.lml_test_record(mem.literal("parity/iss56_area_aces_iss37"), 0)
    ffi.lml_test_record(mem.literal("parity/iss56_area_power_and_black"), 0)
    ffi.lml_test_record(mem.literal("parity/iss56_area_reject_invalid"), 0)
}

fn test_loopsubdiv_limit_normals_iss38() {
    let ovp: usize = mem.stack(8, 8)
    let onvp: usize = mem.stack(4, 4)
    let oip: usize = mem.stack(8, 8)
    let onip: usize = mem.stack(4, 4)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    mem.store_usize(ovp, 0)
    mem.store_i32(onvp, 0)
    mem.store_usize(oip, 0)
    mem.store_i32(onip, 0)
    shapes_ext.loopsubdiv_build(fixtures.iss38_tet_v(), 4, fixtures.iss38_tet_i(), 12, 2, ovp, onvp, oip, onip)
    let tv: usize = mem.load_usize(ovp)
    let tnv: i32 = mem.load_i32(onvp)
    let ti: usize = mem.load_usize(oip)
    let tni: i32 = mem.load_i32(onip)
    let tn: usize = shapes_ext.loopsubdiv_limit_normals(tv, tnv, ti, tni)
    let t1_ok0: bool = tn != 0
    var t1_res: bool = false
    if t1_ok0 && (tnv > 0) {
        var i1: i32 = 0
        var ok1: bool = true
        loop {
            if i1 >= tnv {
                t1_res = ok1
                break
            }
            let i1_64: i64 = i1 as i64
            let pv1: rec.Vec3f = codec.read_vec3f(tv + i1_64 as usize * layout.VEC3F_SIZE)
            let nv1: rec.Vec3f = codec.read_vec3f(tn + i1_64 as usize * layout.VEC3F_SIZE)
            let l2_1: f32 = linalg_shims.vec3_len_sq(nv1)
            let al2_1: f32 = ffi.fabs_f32(l2_1 - 1.0 as f32)
            let unit_1: bool = al2_1 < 0.0001 as f32
            let dx1: f32 = pv1.x - 0.25 as f32
            let dy1: f32 = pv1.y - 0.25 as f32
            let dz1: f32 = pv1.z - 0.25 as f32
            let mx1: f32 = nv1.x * dx1
            let my1: f32 = nv1.y * dy1
            let mz1: f32 = nv1.z * dz1
            let ok1n: bool = ok1 && (unit_1 && (((mx1 + my1) + mz1) > 0.0 as f32))
            let i1n: i32 = i1 + 1
            i1 = i1n
            ok1 = ok1n
        }
    } else {
        t1_res = false
    }
    ffi.lml_free(tn)
    ffi.lml_free(tv)
    ffi.lml_free(ti)
    ffi.lml_test_record(fixtures.n_iss38_tet(), t1_res as i32)
    let fn2: usize = shapes_ext.loopsubdiv_limit_normals(fixtures.iss38_fan_v(), 6, fixtures.iss38_fan_i(), 12)
    var t2_res: bool = false
    if fn2 != 0 {
        var i2: i32 = 0
        var ok2: bool = true
        loop {
            if i2 >= 6 {
                t2_res = ok2
                break
            }
            let nv2: rec.Vec3f = codec.read_vec3f(fn2 + i2 as i64 as usize * layout.VEC3F_SIZE)
            let ax2: f32 = ffi.fabs_f32(nv2.x)
            let ay2: f32 = ffi.fabs_f32(nv2.y)
            let az2: f32 = ffi.fabs_f32(nv2.z - 1.0 as f32)
            let cx2: bool = ax2 < 1e-5 as f32
            let cy2: bool = ay2 < 1e-5 as f32
            let cz2: bool = az2 < 1e-5 as f32
            let ok2n: bool = ok2 && ((cx2 && cy2) && cz2)
            let i2n: i32 = i2 + 1
            i2 = i2n
            ok2 = ok2n
        }
    } else {
        t2_res = false
    }
    ffi.lml_free(fn2)
    ffi.lml_test_record(fixtures.n_iss38_v5(), t2_res as i32)
    let cn_lim: usize = shapes_ext.loopsubdiv_limit_normals(fixtures.iss38_crv_v(), 5, fixtures.iss38_crv_i(), 9)
    let cn_sm: usize = shapes_ext.compute_smooth_normals(fixtures.iss38_crv_v(), 5, fixtures.iss38_crv_i(), 9)
    let c3_0: bool = cn_lim != 0
    var t3_res: bool = false
    if c3_0 && (cn_sm != 0) {
        let nl0: rec.Vec3f = codec.read_vec3f(cn_lim)
        let ns0: rec.Vec3f = codec.read_vec3f(cn_sm)
        let anl0x: f32 = ffi.fabs_f32(nl0.x)
        let ans0x: f32 = ffi.fabs_f32(ns0.x)
        let ok_limx: bool = anl0x < 1e-5 as f32
        let ok_limz: bool = nl0.z > 0.8 as f32
        let ok_smx: bool = ans0x > 0.1 as f32
        let ok_3: bool = (ok_limx && ok_limz) && ok_smx
        t3_res = ok_3
    } else {
        t3_res = false
    }
    ffi.lml_free(cn_lim)
    ffi.lml_free(cn_sm)
    ffi.lml_test_record(mem.literal("iss38/loop_exact_tangent"), t3_res as i32)
    let w4: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss38_sc.pbrt"), mem.literal("LookAt 0 0 4  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 35\nWorldBegin\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  AreaLightSource \"diffuse\" \"rgb L\" [5 5 5] \"bool twosided\" false\n  Shape \"loopsubdiv\" \"integer levels\" 2\n    \"integer indices\" [0 1 2  0 2 3]\n    \"point3 P\" [-2 -2 0  2 -2 0  2 2 0  -2 2 0]\nAttributeEnd\n"))
    scene.scene_init(sc)
    let p4: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss38_sc.pbrt"), sc)
    let f4: i32 = scene.scene_finalize(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss38_sc.pbrt"))
    let nm4: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
    let nl4: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let o4a: bool = w4 != 0
    let o4b: bool = p4 != 0
    let o4c: bool = f4 != 0
    let o4d: bool = nm4 > 0
    let o4e: bool = nl4 > 0
    let o4ab: bool = o4a && o4b
    if (o4ab && (o4c && o4d)) && o4e {
        let ms4: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let m0_nv: i32 = mem.load_i32(ms4 + layout.PBRT_TRI_MESH_N_VERTS)
        let m0_n: usize = mem.load_usize(ms4 + layout.PBRT_TRI_MESH_NORMALS)
        let m0_ok0: bool = m0_nv > 0
        if m0_ok0 && (m0_n != 0) {
            var i4: i32 = 0
            var ok4n: bool = true
            while !(i4 >= m0_nv) {
                let nv4: rec.Vec3f = codec.read_vec3f(m0_n + i4 as i64 as usize * layout.VEC3F_SIZE)
                let ok4nn: bool = ok4n && (nv4.z > 0.99 as f32)
                let i4n: i32 = i4 + 1
                i4 = i4n
                ok4n = ok4nn
            }
            let lt4: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
            let lam4: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
            let lam4v: rec.F32x4 = lam4.lambda
            let pz4: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
            let mz4: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, -1.0 as f32)
            let uv4: rec.Vec2f = vec.with_vec2f_1(rec.Vec2f { x: 0.5 as f32, y: 0.0 }, 0.5 as f32)
            let Lf: rec.F32x4 = lights.light_area_l(lt4, pz4, uv4, pz4, lam4v)
            let Lb: rec.F32x4 = lights.light_area_l(lt4, pz4, uv4, mz4, lam4v)
            let ok_lf: bool = Lf.x > 0.015625 as f32
            let ok4_all: bool = ok4n && (ok_lf && (Lb.x == 0.0 as f32))
            scene.scene_free(sc)
            ffi.lml_test_record(fixtures.n_iss38_emit(), ok4_all as i32)
            return
        }
    }
    scene.scene_free(sc)
    ffi.lml_test_record(fixtures.n_iss38_emit(), 0)
}

fn avg_film_rgb(film: usize, out_rgb: usize) -> bool {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    codec.write_pbrt_image(img, rec.zero_pbrt_image())
    let ok_i: i32 = film_camera.film_to_image(film, 1.0 as f32, img)
    if ok_i == 0 {
        return false
    }
    let w: i32 = mem.load_i32(img + layout.PBRT_IMAGE_WIDTH)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let n_i: i32 = w * h
    if !(n_i > 0) {
        ffi.lml_img_free(img)
        return false
    }
    var y: i32 = 0
    var sr: f32 = 0.0 as f32
    var sg: f32 = 0.0 as f32
    var sb: f32 = 0.0 as f32
    var ok_value: bool = true
    while !(y >= h) {
        var x: i32 = 0
        var sr_x: f32 = sr
        var sg_x: f32 = sg
        var sb_x: f32 = sb
        var ok_x: bool = ok_value
        var sr_y: f32 = 0.0
        var sg_y: f32 = 0.0
        var sb_y: f32 = 0.0
        var ok_y: bool = false
        loop {
            if x >= w {
                sr_y = sr_x
                sg_y = sg_x
                sb_y = sb_x
                ok_y = ok_x
                break
            }
            let r: f32 = image_io.image_get_channel(img, x, y, 0, 0)
            let g: f32 = image_io.image_get_channel(img, x, y, 1, 0)
            let b: f32 = image_io.image_get_channel(img, x, y, 2, 0)
            let rf: bool = r == r
            let gf: bool = g == g
            let bf: bool = b == b
            let ar: f32 = ffi.fabs_f32(r)
            let ag: f32 = ffi.fabs_f32(g)
            let ab: f32 = ffi.fabs_f32(b)
            let rinf: bool = ar < 3.4028235e38 as f32
            let ginf: bool = ag < 3.4028235e38 as f32
            let binf: bool = ab < 3.4028235e38 as f32
            let k0: bool = rf && gf
            let k1: bool = bf && rinf
            let k2: bool = ginf && binf
            let ok_xn: bool = ok_x && ((k0 && k1) && k2)
            let sr_xn: f32 = sr_x + r
            let sg_xn: f32 = sg_x + g
            let sb_xn: f32 = sb_x + b
            let x1: i32 = x + 1
            x = x1
            sr_x = sr_xn
            sg_x = sg_xn
            sb_x = sb_xn
            ok_x = ok_xn
        }
        let y1: i32 = y + 1
        y = y1
        sr = sr_y
        sg = sg_y
        sb = sb_y
        ok_value = ok_y
    }
    ffi.lml_img_free(img)
    let nf: f32 = n_i as f32
    let mr: f32 = sr / nf
    let mg: f32 = sg / nf
    let mb: f32 = sb / nf
    mem.store_f32(out_rgb, mr)
    mem.store_f32(out_rgb + 4, mg)
    mem.store_f32(out_rgb + 8, mb)
    return ok_value
}

fn test_iss56_channels_and_render() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let rgb: usize = mem.stack(12, 4)
    let w0: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/iss56_bgrz.exr"), fixtures.b_iss56_bgrz(), 427)
    let w1: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/iss56_xyz.exr"), fixtures.b_iss56_xyz(), 393)
    let w2: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/iss56_ga.png"), fixtures.b_iss56_ga(), 68)
    let w3: i32 = image_io.write_entire_file(mem.literal("build/test_tmp/iss56_srgb.png"), fixtures.b_iss56_srgb(), 69)
    let w01: i32 = w0 & w1
    if !((w01 & (w2 & w3)) != 0) {
        ffi.lml_test_record(mem.literal("parity/iss56_exr_png_channels"), 0)
        return
    }
    let wb: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss56_sc2.pbrt"), mem.literal("LookAt 0 0 -2 0 0 0 0 1 0\nCamera \"perspective\" \"float fov\" 40\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_bgrz.exr\" \"bool twosided\" true\nMaterial \"diffuse\" \"rgb reflectance\" [0 0 0]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-2 -2 0 2 -2 0 2 2 0 -2 2 0] \"point2 uv\" [0 0 1 0 1 1 0 1]\nAttributeEnd\n"))
    scene.scene_init(sc)
    let pb: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc2.pbrt"), sc)
    let fb: i32 = scene.scene_finalize(sc)
    let b0: bool = wb != 0
    let b1: bool = pb != 0
    let b2: bool = fb != 0
    var ok1: bool = false
    if (b0 && b1) && b2 {
        volpath.render_volpath_film(sc)
        let ab_ok: bool = avg_film_rgb(sc + layout.PBRT_SCENE_FILM, rgb)
        scene.scene_free(sc)
        let rv_b: f32 = mem.load_f32(rgb)
        let gv_b: f32 = mem.load_f32(rgb + 4)
        let bv_b: f32 = mem.load_f32(rgb + 8)
        let ag_b: f32 = ffi.fabs_f32(gv_b)
        let ab_b: f32 = ffi.fabs_f32(bv_b)
        let r_hi: bool = rv_b > 0.25 as f32
        let g_lo: bool = ag_b < 0.05 as f32
        let bgrz_ok: bool = ab_ok && (r_hi && (g_lo && (ab_b < 0.05 as f32)))
        ok1 = bgrz_ok
    } else {
        scene.scene_free(sc)
        ok1 = false
    }
    scene_files.write_text(mem.literal("build/test_tmp/iss56_sc2.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_xyz.exr\"\nShape \"disk\" \"float radius\" 1\n"))
    scene.scene_init(sc)
    let px: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc2.pbrt"), sc)
    scene.scene_free(sc)
    let ok2: bool = px == 0
    scene_files.write_text(mem.literal("build/test_tmp/iss56_sc2.pbrt"), mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_ga.png\"\nShape \"disk\" \"float radius\" 1\n"))
    scene.scene_init(sc)
    let pg: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc2.pbrt"), sc)
    scene.scene_free(sc)
    let ok3: bool = pg == 0
    scene_files.write_text(mem.literal("build/test_tmp/iss56_sc2.pbrt"), mem.literal("LookAt 0 0 -2 0 0 0 0 1 0\nCamera \"perspective\" \"float fov\" 40\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nAttributeBegin\nAreaLightSource \"diffuse\" \"string filename\" \"iss56_srgb.png\" \"bool twosided\" true\nMaterial \"diffuse\" \"rgb reflectance\" [0 0 0]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-2 -2 0 2 -2 0 2 2 0 -2 2 0] \"point2 uv\" [0 0 1 0 1 1 0 1]\nAttributeEnd\n"))
    scene.scene_init(sc)
    let ps: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss56_sc2.pbrt"), sc)
    let fs: i32 = scene.scene_finalize(sc)
    let s0: bool = ps != 0
    var ok4_f: bool = false
    if s0 && (fs != 0) {
        wavefront.render_wavefront_film(sc)
        let as_ok: bool = avg_film_rgb(sc + layout.PBRT_SCENE_FILM, rgb)
        scene.scene_free(sc)
        let rv_s: f32 = mem.load_f32(rgb)
        let gv_s: f32 = mem.load_f32(rgb + 4)
        let bv_s: f32 = mem.load_f32(rgb + 8)
        let s_rg: bool = rv_s > gv_s
        let s_gb: bool = gv_s > bv_s
        let s_bp: bool = bv_s > 0.0 as f32
        let ok4: bool = as_ok && ((s_rg && s_gb) && s_bp)
        ok4_f = ok4
    } else {
        scene.scene_free(sc)
        ok4_f = false
    }
    let a12: bool = ok1 && ok2
    let all_ok: bool = a12 && (ok3 && ok4_f)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_bgrz.exr"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_xyz.exr"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_ga.png"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_srgb.png"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss56_sc2.pbrt"))
    ffi.lml_test_record(mem.literal("parity/iss56_exr_png_channels"), all_ok as i32)
}

fn iss39_patch_dt_scene(sc: usize, z_light: f32, emit_i: f32) {
    let lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    mem.store_f32(lts + layout.PBRT_LIGHT_POSITION_OR_DIRECTION + layout.VEC3F_Z, z_light)
    mem.store_f32(lts + layout.PBRT_LIGHT_SCALE, emit_i / 106.856895 as f32)
}

fn iss39_render_mean(txt: usize, use_wf: bool, patch_dt: bool, z_light: f32, emit_l: f32, out_ok: usize) -> f32 {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let rgb: usize = mem.stack(12, 4)
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss39_sc.pbrt"), txt)
    scene.scene_init(sc)
    let p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss39_sc.pbrt"), sc)
    let wp0: bool = w != 0
    if wp0 && (p != 0) {
        if patch_dt {
            iss39_patch_dt_scene(sc, z_light, emit_l)
        }
        let f: i32 = scene.scene_finalize(sc)
        if f != 0 {
            if use_wf {
                wavefront.render_wavefront_film(sc)
            } else {
                volpath.render_volpath_film(sc)
            }
            let aok: bool = avg_film_rgb(sc + layout.PBRT_SCENE_FILM, rgb)
            scene.scene_free(sc)
            ffi.lml_fs_remove(mem.literal("build/test_tmp/iss39_sc.pbrt"))
            let rv: f32 = mem.load_f32(rgb)
            let gv: f32 = mem.load_f32(rgb + 4)
            let bv: f32 = mem.load_f32(rgb + 8)
            let mean: f32 = ((rv + gv) + bv) / 3.0 as f32
            mem.store_u8(out_ok, aok as u8)
            return mean
        }
    }
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss39_sc.pbrt"))
    mem.store_u8(out_ok, false as u8)
    return 0.0 as f32
}

fn test_iss39_wavefront_null_dt() {
    let ok_p: usize = mem.stack(1, 1)
    let u1: f32 = ffi.lml_next_float_up(1.0 as f32)
    let ne: f32 = ((u1 - 1.0 as f32) * 0.5 as f32) * 7.0 as f32
    let d: f32 = (ne / (1.0 as f32 - ne)) * 100.0 as f32
    let z_light: f32 = 100.0 as f32 + (d * 0.5 as f32)
    let emit_l: f32 = 500000.0 as f32 / d
    let r70_vp: f32 = iss39_render_mean(fixtures.s_iss39_p70(), false, false, 0.0 as f32, 0.0 as f32, ok_p)
    let k70_a: bool = mem.load_u8(ok_p) != 0
    let r70_wf: f32 = iss39_render_mean(fixtures.s_iss39_p70(), true, false, 0.0 as f32, 0.0 as f32, ok_p)
    let k70_b: bool = mem.load_u8(ok_p) != 0
    let r70_pos: bool = r70_vp > 0.1 as f32
    let r70_ae: f32 = ffi.fabs_f32((r70_wf / r70_vp) - 1.0 as f32)
    let r70_close: bool = r70_ae < 0.05 as f32
    let k70_0: bool = k70_a && k70_b
    let ok_70: bool = k70_0 && (r70_pos && r70_close)
    let op_vp: f32 = iss39_render_mean(mem.literal("LookAt 0 0 0 0 0 100 0 1 0\nCamera \"perspective\" \"float fov\" 0.2\nSampler \"independent\" \"integer pixelsamples\" 16\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"point\" \"point3 from\" [0.5 0 100] \"spectrum I\" [300 1 800 1]\nMaterial \"diffusetransmission\" \"spectrum reflectance\" [300 0 800 0] \"spectrum transmittance\" [300 0.8 800 0.8]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-0.2 -0.2 100 0.2 -0.2 100 0.2 0.2 100 -0.2 0.2 100]\n"), false, true, z_light, emit_l, ok_p)
    let kop_a: bool = mem.load_u8(ok_p) != 0
    let op_wf: f32 = iss39_render_mean(mem.literal("LookAt 0 0 0 0 0 100 0 1 0\nCamera \"perspective\" \"float fov\" 0.2\nSampler \"independent\" \"integer pixelsamples\" 16\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"point\" \"point3 from\" [0.5 0 100] \"spectrum I\" [300 1 800 1]\nMaterial \"diffusetransmission\" \"spectrum reflectance\" [300 0 800 0] \"spectrum transmittance\" [300 0.8 800 0.8]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-0.2 -0.2 100 0.2 -0.2 100 0.2 0.2 100 -0.2 0.2 100]\n"), true, true, z_light, emit_l, ok_p)
    let kop_b: bool = mem.load_u8(ok_p) != 0
    let op_vz: bool = op_vp < 1e-6 as f32
    let op_wz: bool = op_wf < 1e-6 as f32
    let kop_0: bool = kop_a && kop_b
    let ok_op: bool = kop_0 && (op_vz && op_wz)
    let ob_vp: f32 = iss39_render_mean(mem.literal("LookAt 0 0 0 0 0 100 0 1 0\nCamera \"perspective\" \"float fov\" 0.2\nSampler \"independent\" \"integer pixelsamples\" 16\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"point\" \"point3 from\" [0.5 0 100] \"spectrum I\" [300 1 800 1]\nMaterial \"diffusetransmission\" \"spectrum reflectance\" [300 0.05 800 0.05] \"spectrum transmittance\" [300 0.8 800 0.8]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-0.2 -0.2 100 0.2 -0.2 100 0.2 0.2 100 -0.2 0.2 100]\n"), false, true, z_light, emit_l, ok_p)
    let kob_a: bool = mem.load_u8(ok_p) != 0
    let ob_wf: f32 = iss39_render_mean(mem.literal("LookAt 0 0 0 0 0 100 0 1 0\nCamera \"perspective\" \"float fov\" 0.2\nSampler \"independent\" \"integer pixelsamples\" 16\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"point\" \"point3 from\" [0.5 0 100] \"spectrum I\" [300 1 800 1]\nMaterial \"diffusetransmission\" \"spectrum reflectance\" [300 0.05 800 0.05] \"spectrum transmittance\" [300 0.8 800 0.8]\nShape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] \"point3 P\" [-0.2 -0.2 100 0.2 -0.2 100 0.2 0.2 100 -0.2 0.2 100]\n"), true, true, z_light, emit_l, ok_p)
    let kob_b: bool = mem.load_u8(ok_p) != 0
    let ob_pos: bool = ob_vp > 0.25 as f32
    let ob_ae: f32 = ffi.fabs_f32((ob_wf / ob_vp) - 1.0 as f32)
    let ob_close: bool = ob_ae < 0.05 as f32
    let kob_0: bool = kob_a && kob_b
    let ok_ob: bool = kob_0 && (ob_pos && ob_close)
    ffi.lml_test_record(mem.literal("parity/iss39_wavefront_null_dt"), ((ok_70 && ok_op) && ok_ob) as i32)
}

fn iss40_render_mean(txt: usize, patch_outer: bool, out_ok: usize) -> f32 {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let rgb: usize = mem.stack(12, 4)
    let if_mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 8)
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss40_sc.pbrt"), txt)
    scene.scene_init(sc)
    let p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss40_sc.pbrt"), sc)
    let o0: bool = w != 0
    if o0 && (p != 0) {
        var visit_finalize: bool = false
        if patch_outer {
            codec.write_pbrt_material(if_mat, rec.zero_pbrt_material())
            mem.store_i32(if_mat + layout.PBRT_MATERIAL_KIND, 6)
            let if_mid: i32 = scene.scene_add_material(sc, if_mat)
            let shps: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
            let nsh: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
            if if_mid >= 0 {
                var si: i32 = 0
                var patched: i32 = 0
                while !(si >= nsh) {
                    let sp: usize = shps + si as u32 as i64 as usize * layout.PBRT_SHAPE_SIZE
                    let sm_p: usize = sp + layout.PBRT_SHAPE_MAT_ID
                    let sk: i32 = mem.load_i32(sp + layout.PBRT_SHAPE_KIND)
                    let sr: f32 = mem.load_f32(sp + layout.PBRT_SHAPE_P0)
                    let sa: i32 = mem.load_i32(sp + layout.PBRT_SHAPE_AREA_LIGHT_ID)
                    let is_sph: bool = sk == 0
                    let has_al: bool = sa >= 0
                    let big_r: bool = sr > 1.0 as f32
                    var patched_n: i32 = 0
                    if (is_sph && has_al) && big_r {
                        mem.store_i32(sm_p, if_mid)
                        let patched_inc: i32 = patched + 1
                        patched_n = patched_inc
                    } else {
                        patched_n = patched
                    }
                    let si1: i32 = si + 1
                    si = si1
                    patched = patched_n
                }
                if patched == 1 {
                    visit_finalize = true
                }
            }
        } else {
            visit_finalize = true
        }
        if visit_finalize {
            let f: i32 = scene.scene_finalize(sc)
            if f != 0 {
                volpath.render_volpath_film(sc)
                let aok: bool = avg_film_rgb(sc + layout.PBRT_SCENE_FILM, rgb)
                scene.scene_free(sc)
                ffi.lml_fs_remove(mem.literal("build/test_tmp/iss40_sc.pbrt"))
                let rv: f32 = mem.load_f32(rgb)
                let gv: f32 = mem.load_f32(rgb + 4)
                let bv: f32 = mem.load_f32(rgb + 8)
                let mean: f32 = ((rv + gv) + bv) / 3.0 as f32
                let ma: f32 = ffi.fabs_f32(mean)
                mem.store_u8(out_ok, (aok && (ma < mem.f32_from_bits(0x7f800000))) as u8)
                return mean
            }
        }
    }
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss40_sc.pbrt"))
    mem.store_u8(out_ok, false as u8)
    return 0.0 as f32
}

fn iss40_check_pair(ref_txt: usize, trn_txt: usize) -> bool {
    let ok_p: usize = mem.stack(1, 1)
    let m_ref: f32 = iss40_render_mean(ref_txt, false, ok_p)
    let k_ref: bool = mem.load_u8(ok_p) != 0
    let m_trn: f32 = iss40_render_mean(trn_txt, true, ok_p)
    let k_trn: bool = mem.load_u8(ok_p) != 0
    let r_ok: bool = m_ref > 0.5 as f32
    let ae: f32 = ffi.fabs_f32((m_trn / m_ref) - 1.0 as f32)
    let rat_ok: bool = ae < 0.08 as f32
    let k0: bool = k_ref && k_trn
    return k0 && (r_ok && rat_ok)
}

fn test_iss40_volpath_trans_mis() {
    let k0: bool = iss40_check_pair(fixtures.s_iss40_nmed_ref(), fixtures.s_iss40_nmed_trn())
    let k1: bool = iss40_check_pair(fixtures.s_iss40_med_ref(), fixtures.s_iss40_med_trn())
    ffi.lml_test_record(mem.literal("parity/iss40_volpath_trans_mis"), (k0 && k1) as i32)
}

fn iss57_render_avg(txt: usize, out_rgb: usize, out_tag: usize, out_y: usize, out_sc: usize) -> bool {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss57_sc.pbrt"), txt)
    scene.scene_init(sc)
    let p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss57_sc.pbrt"), sc)
    let nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let o0: bool = w != 0
    let o1: bool = p != 0
    let o2: bool = nl >= 1
    if (o0 && o1) && o2 {
        let lts: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let tag_v: i32 = mem.load_i32(lts + layout.PBRT_LIGHT_SPECTRUM_KIND)
        let src_v: usize = mem.load_usize(lts + layout.PBRT_LIGHT_SPECTRUM_TABLE)
        let sc_v: f32 = mem.load_f32(lts + layout.PBRT_LIGHT_SCALE)
        mem.store_i32(out_tag, tag_v)
        mem.store_f32(out_sc, sc_v)
        let is_t2: bool = tag_v == 2
        if is_t2 && (src_v != 0) {
            let yv: f32 = mem.load_f32(src_v + layout.PBRT_EMISSION_LUMINANCE)
            mem.store_f32(out_y, yv)
        } else {
            mem.store_f32(out_y, 0.0 as f32)
        }
        let f: i32 = scene.scene_finalize(sc)
        if f != 0 {
            volpath.render_volpath_film(sc)
            let aok: bool = avg_film_rgb(sc + layout.PBRT_SCENE_FILM, out_rgb)
            scene.scene_free(sc)
            ffi.lml_fs_remove(mem.literal("build/test_tmp/iss57_sc.pbrt"))
            return aok
        }
    }
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss57_sc.pbrt"))
    return false
}

fn iss57_check_scale_pair(t1: usize, t10: usize) -> bool {
    let rgb1: usize = mem.stack(12, 4)
    let rgb10: usize = mem.stack(12, 4)
    let tag1: usize = mem.stack(4, 4)
    let tag10: usize = mem.stack(4, 4)
    let y1: usize = mem.stack(4, 4)
    let y10: usize = mem.stack(4, 4)
    let sc1: usize = mem.stack(4, 4)
    let sc10: usize = mem.stack(4, 4)
    let ok1: bool = iss57_render_avg(t1, rgb1, tag1, y1, sc1)
    let ok10: bool = iss57_render_avg(t10, rgb10, tag10, y10, sc10)
    let tv1: i32 = mem.load_i32(tag1)
    let tv10: i32 = mem.load_i32(tag10)
    let yv1: f32 = mem.load_f32(y1)
    let yv10: f32 = mem.load_f32(y10)
    let r1: f32 = mem.load_f32(rgb1)
    let g1: f32 = mem.load_f32(rgb1 + 4)
    let b1: f32 = mem.load_f32(rgb1 + 8)
    let r10: f32 = mem.load_f32(rgb10)
    let g10: f32 = mem.load_f32(rgb10 + 4)
    let b10: f32 = mem.load_f32(rgb10 + 8)
    let tv1_ok: bool = tv1 == 2
    let t_ok: bool = tv1_ok && (tv10 == 2)
    let y_ae: f32 = ffi.fabs_f32((yv10 / yv1) - 10.0 as f32)
    let y_pos: bool = yv1 > 0.0 as f32
    let y_ok: bool = y_pos && (y_ae < 0.01 as f32)
    let g_pos: bool = g1 > 0.001 as f32
    let dr: f32 = r10 / r1
    let dg: f32 = g10 / g1
    let db: f32 = b10 / b1
    let dr1: f32 = dr - 1.0 as f32
    let dg1: f32 = dg - 1.0 as f32
    let db1: f32 = db - 1.0 as f32
    let er: f32 = ffi.fabs_f32(dr1)
    let eg: f32 = ffi.fabs_f32(dg1)
    let eb: f32 = ffi.fabs_f32(db1)
    let er_ok: bool = er < 0.01 as f32
    let eg_ok: bool = eg < 0.01 as f32
    let eb_ok: bool = eb < 0.01 as f32
    let c_ok: bool = (er_ok && eg_ok) && eb_ok
    let k0: bool = ok1 && ok10
    let k1: bool = t_ok && y_ok
    let k2: bool = g_pos && c_ok
    return (k0 && k1) && k2
}

fn iss57_expect_parse_fail(txt: usize) -> bool {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss57_sc.pbrt"), txt)
    scene.scene_init(sc)
    let p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss57_sc.pbrt"), sc)
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss57_sc.pbrt"))
    let w_ok: bool = w != 0
    return w_ok && (p == 0)
}

fn test_iss57_spectrum_emission() {
    let rgb: usize = mem.stack(12, 4)
    let tag: usize = mem.stack(4, 4)
    let yv: usize = mem.stack(4, 4)
    let scv: usize = mem.stack(4, 4)
    let k_inf: bool = iss57_check_scale_pair(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" [300 1 800 1]\n"), mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" [300 10 800 10]\n"))
    let k_dist: bool = iss57_check_scale_pair(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"distant\" \"point3 from\" [0 0 -5] \"point3 to\" [0 0 0] \"spectrum L\" [300 1 800 1]\nMaterial \"diffuse\" \"rgb reflectance\" [0.8 0.8 0.8]\nShape \"disk\" \"float radius\" 3\n"), mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"distant\" \"point3 from\" [0 0 -5] \"point3 to\" [0 0 0] \"spectrum L\" [300 10 800 10]\nMaterial \"diffuse\" \"rgb reflectance\" [0.8 0.8 0.8]\nShape \"disk\" \"float radius\" 3\n"))
    let k_pt: bool = iss57_check_scale_pair(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"point\" \"point3 from\" [0 0 -2] \"spectrum I\" [300 1 800 1]\nMaterial \"diffuse\" \"rgb reflectance\" [0.8 0.8 0.8]\nShape \"disk\" \"float radius\" 3\n"), mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"point\" \"point3 from\" [0 0 -2] \"spectrum I\" [300 10 800 10]\nMaterial \"diffuse\" \"rgb reflectance\" [0.8 0.8 0.8]\nShape \"disk\" \"float radius\" 3\n"))
    let k_sp: bool = iss57_check_scale_pair(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"spot\" \"point3 from\" [0 0 -2] \"point3 to\" [0 0 0] \"spectrum I\" [300 1 800 1]\nMaterial \"diffuse\" \"rgb reflectance\" [0.8 0.8 0.8]\nShape \"disk\" \"float radius\" 3\n"), mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"spot\" \"point3 from\" [0 0 -2] \"point3 to\" [0 0 0] \"spectrum I\" [300 10 800 10]\nMaterial \"diffuse\" \"rgb reflectance\" [0.8 0.8 0.8]\nShape \"disk\" \"float radius\" 3\n"))
    let k_al: bool = iss57_check_scale_pair(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nAttributeBegin\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 1 800 1] \"bool twosided\" true\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  Shape \"disk\" \"float radius\" 3\nAttributeEnd\n"), mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nAttributeBegin\n  AreaLightSource \"diffuse\" \"spectrum L\" [300 10 800 10] \"bool twosided\" true\n  Material \"diffuse\" \"rgb reflectance\" [0 0 0]\n  Shape \"disk\" \"float radius\" 3\nAttributeEnd\n"))
    let e_ok: bool = iss57_render_avg(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" [300 1 800 1]\n"), rgb, tag, yv, scv)
    let er_v: f32 = mem.load_f32(rgb)
    let eg_p: usize = rgb + 4
    let eb_p: usize = rgb + 8
    let eg_v: f32 = mem.load_f32(eg_p)
    let eb_v: f32 = mem.load_f32(eb_p)
    let e_rg: f32 = er_v / eg_v
    let e_bg: f32 = eb_v / eg_v
    let e_rg_lo: bool = e_rg > 1.15 as f32
    let e_rg_ok: bool = e_rg_lo && (e_rg < 1.4 as f32)
    let e_bg_lo: bool = e_bg > 0.85 as f32
    let e_bg_ok: bool = e_bg_lo && (e_bg < 1.07 as f32)
    let e_chr: bool = (e_ok && e_rg_ok) && e_bg_ok
    let d_ok: bool = iss57_render_avg(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" \"stdillum-D65\"\n"), rgb, tag, yv, scv)
    let d_t: i32 = mem.load_i32(tag)
    let d_y: f32 = mem.load_f32(yv)
    let dr_v: f32 = mem.load_f32(rgb)
    let dg_v: f32 = mem.load_f32(eg_p)
    let db_v: f32 = mem.load_f32(eb_p)
    let d_rg: f32 = dr_v / dg_v
    let d_bg: f32 = db_v / dg_v
    let d_rg_lo: bool = d_rg > 0.95 as f32
    let d_rg_ok: bool = d_rg_lo && (d_rg < 1.05 as f32)
    let d_bg_lo: bool = d_bg > 0.95 as f32
    let d_bg_ok: bool = d_bg_lo && (d_bg < 1.05 as f32)
    let d_t_ok: bool = d_t == 2
    let d_all0: bool = d_ok && (d_t_ok && (d_y > 0.0 as f32))
    let d_all: bool = d_all0 && (d_rg_ok && d_bg_ok)
    let a_ok: bool = iss57_render_avg(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" \"stdillum-A\"\n"), rgb, tag, yv, scv)
    let a_t: i32 = mem.load_i32(tag)
    let a_y: f32 = mem.load_f32(yv)
    let ar_v: f32 = mem.load_f32(rgb)
    let ag_v: f32 = mem.load_f32(eg_p)
    let ab_v: f32 = mem.load_f32(eb_p)
    let a_t_ok: bool = a_t == 2
    let a_meta: bool = a_t_ok && (a_y > 0.0 as f32)
    let a_w0: bool = ar_v > ag_v
    let a_warm: bool = a_w0 && (ag_v > ab_v)
    let a_all: bool = (a_ok && a_meta) && a_warm
    let g_ok: bool = iss57_render_avg(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" [500 1 600 1]\n"), rgb, tag, yv, scv)
    let g_t: i32 = mem.load_i32(tag)
    let gr_v: f32 = mem.load_f32(rgb)
    let gg_v: f32 = mem.load_f32(eg_p)
    let gb_v: f32 = mem.load_f32(eb_p)
    let g_d0: bool = gg_v > gr_v
    let g_dom: bool = g_d0 && (gg_v > gb_v)
    let g_all: bool = (g_ok && (g_t == 2)) && g_dom
    let z_ok: bool = iss57_render_avg(mem.literal("LookAt 0 0 -3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 30\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"volpath\" \"string lightsampler\" \"uniform\" \"integer maxdepth\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nPixelFilter \"box\"\nWorldBegin\nLightSource \"infinite\" \"spectrum L\" [300 0 800 0]\n"), rgb, tag, yv, scv)
    let z_t: i32 = mem.load_i32(tag)
    let z_y: f32 = mem.load_f32(yv)
    let z_sc: f32 = mem.load_f32(scv)
    let z_t_ok: bool = z_t == 2
    let z_y_ok: bool = z_y == 0.0 as f32
    let z_sc_ok: bool = z_sc == 0.0 as f32
    let z_all: bool = ((z_ok && z_t_ok) && z_y_ok) && z_sc_ok
    let bf_odd: bool = iss57_expect_parse_fail(mem.literal("WorldBegin\nLightSource \"infinite\" \"spectrum L\" [300 1 800]\n"))
    let bf_ord: bool = iss57_expect_parse_fail(mem.literal("WorldBegin\nLightSource \"infinite\" \"spectrum L\" [600 1 500 1]\n"))
    let bf_nm: bool = iss57_expect_parse_fail(mem.literal("WorldBegin\nLightSource \"infinite\" \"spectrum L\" \"no-such-spectrum\"\n"))
    let bf_all: bool = (bf_odd && bf_ord) && bf_nm
    let p0a: bool = k_inf && k_dist
    let p0: bool = p0a && (k_pt && k_sp)
    let p1a: bool = k_al && e_chr
    let p1: bool = p1a && (d_all && a_all)
    let p2: bool = (g_all && z_all) && bf_all
    ffi.lml_test_record(mem.literal("parity/iss57_spectrum_emission"), ((p0 && p1) && p2) as i32)
}

fn iss58_check(txt: usize, exp_lights: i32, exp_meshes: i32, chk_if_mat: bool) -> bool {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/iss58_sc.pbrt"), txt)
    scene.scene_init(sc)
    let p: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/iss58_sc.pbrt"), sc)
    let nl: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let nm: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
    let w_ok: bool = w != 0
    let p_ok: bool = p != 0
    let l_ok: bool = nl == exp_lights
    let chk_m: bool = exp_meshes >= 0
    let m_ok: bool = if chk_m { nm == exp_meshes } else { true }
    var mat_ok: bool = false
    if chk_if_mat {
        let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
        let nmat: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
        let has_mp: bool = mats != 0
        if has_mp && (nmat >= 2) {
            let mkp: usize = mats + (nmat - 1) as i64 as usize * layout.PBRT_MATERIAL_SIZE + layout.PBRT_MATERIAL_KIND
            let mk: i32 = mem.load_i32(mkp)
            let mk_ok: bool = mk == 6
            mat_ok = mk_ok
        } else {
            mat_ok = false
        }
    } else {
        mat_ok = true
    }
    scene.scene_free(sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/iss58_sc.pbrt"))
    let k0: bool = w_ok && p_ok
    return (k0 && (l_ok && m_ok)) && mat_ok
}

fn test_iss58_interface_area_light() {
    args_log.set_quiet(1)
    let k0: bool = iss58_check(mem.literal("WorldBegin\nMaterial \"interface\"\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nShape \"sphere\" \"float radius\" 1\n"), 0, -1, true)
    let k1: bool = iss58_check(mem.literal("WorldBegin\nMaterial \"none\"\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nShape \"sphere\" \"float radius\" 1\n"), 0, -1, true)
    let k2: bool = iss58_check(mem.literal("WorldBegin\nMaterial \"\"\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [0 0 0 1 0 0 0 1 0]\n"), 0, -1, true)
    let k3: bool = iss58_check(mem.literal("WorldBegin\nMakeNamedMaterial \"m\" \"string type\" \"interface\"\nNamedMaterial \"m\"\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nShape \"curve\" \"point3 P\" [0 0 0 0 1 0 1 1 0 1 0 0] \"float width\" 0.1\n"), 0, 0, true)
    let k4: bool = iss58_check(mem.literal("WorldBegin\nMaterial \"interface\"\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nShape \"bilinearmesh\" \"integer indices\" [0 1 2 3] \"point3 P\" [0 0 0 1 0 0 0 1 0 1 1 0]\n"), 0, -1, true)
    let k5: bool = iss58_check(mem.literal("WorldBegin\nMaterial \"diffuse\"\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nShape \"sphere\" \"float radius\" 1\n"), 1, -1, false)
    args_log.set_quiet(0)
    let a0: bool = k0 && k1
    let a1: bool = k2 && k3
    let a2: bool = k4 && k5
    ffi.lml_test_record(mem.literal("parity/iss58_interface_area_light"), ((a0 && a1) && a2) as i32)
}

fn iss49_check_lights() -> bool {
    let lts: usize = mem.stack(864, 16)
    let ls: usize = mem.stack(layout.PBRT_LIGHT_SAMPLER_SIZE, 8)
    let pmf_a: usize = mem.stack(4, 4)
    mem.fill(lts, 0, (3 as usize * layout.PBRT_LIGHT_SIZE) as i64 as usize)
    mem.fill(ls, 0, layout.PBRT_LIGHT_SAMPLER_SIZE)
    let huge: f32 = 3.4028235e38 as f32 / 65536.0 as f32
    let wb_min: rec.Vec3f = linalg_shims.vec3_make(-1.0 as f32, -1.0 as f32, -1.0 as f32)
    let wb_max: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    let wb0: rec.Bounds3f = rec.Bounds3f { lo: wb_min, hi: rec.zero_vec3f() }
    let wb: rec.Bounds3f = vec.with_bounds3f_1(wb0, wb_max)
    let white: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    var idx: i64 = 0
    loop {
        let lp: usize = lts + idx as usize * layout.PBRT_LIGHT_SIZE
        let pz: f32 = if idx == 2 { 0.001 as f32 } else { 0.0 as f32 }
        let tvec: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, pz)
        linalg_shims.xform_translate(tvec, lp + layout.PBRT_LIGHT_RENDER_FROM_LIGHT)
        codec.write_vec3f(lp + layout.PBRT_LIGHT_RGB, white)
        mem.store_f32(lp + layout.PBRT_LIGHT_SCALE, huge)
        codec.write_vec3f(lp + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, tvec)
        mem.store_i32(lp + layout.PBRT_LIGHT_MEDIUM_ID, -1)
        light_setup.light_preprocess(lp, 0, wb)
        let idx1: i64 = idx + 1
        if !(idx1 as u64 < 3 as u64) {
            break
        }
        idx = idx1
    }
    light_setup.light_sampler_init(ls, 2, lts, 3, 0)
    let q: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let nz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    var si: i32 = 0
    var ok_acc: bool = true
    var ok_next: bool = false
    loop {
        let n_use: rec.Vec3f = if si >= 16 { nz } else { q }
        let u: f32 = ((si & 15) as u32 as f32 + 0.5 as f32) * 0.0625 as f32
        mem.store_f32(pmf_a, 0.0 as f32)
        let lid: i32 = lights.light_sampler_sample(ls, q, n_use, u, pmf_a)
        let p1: f32 = mem.load_f32(pmf_a)
        let p2: f32 = lights.light_sampler_pmf(ls, q, n_use, lid)
        let lid_ok: bool = lid as u32 < 3 as u32
        let p1_pos: bool = p1 > 0.0 as f32
        let p1_fin: bool = (p1 - p1) == 0.0 as f32
        let p2_fin: bool = (p2 - p2) == 0.0 as f32
        let adiff: f32 = ffi.fabs_f32(p1 - p2)
        let eq: bool = adiff <= (p1 * 1e-5 as f32)
        let c0: bool = lid_ok && p1_pos
        ok_next = ok_acc && ((c0 && (p1_fin && p2_fin)) && eq)
        let si1: i32 = si + 1
        if !(si1 as u32 < 32 as u32) {
            break
        }
        si = si1
        ok_acc = ok_next
    }
    light_setup.light_sampler_free(ls)
    return ok_next
}

fn iss49_check_mipmap() -> bool {
    let mm: usize = mem.stack(layout.PBRT_MIP_MAP_SIZE, 8)
    let ok_init: i32 = image_io.mipmap_init(mm, fixtures.iss49_rgb_img(), 1, 2, 8.0 as f32)
    if ok_init == 0 {
        return false
    }
    let c_half: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.3 as f32, 0.5 as f32, 0.17677669 as f32, 0.0 as f32, 0.17677669 as f32, 0.0 as f32)
    let s_half: f32 = image.mipmap_lookup_scalar(mm, 0.3 as f32, 0.5 as f32, 0.17677669 as f32, 0.0 as f32, 0.17677669 as f32, 0.0 as f32)
    let c_zero: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.3 as f32, 0.5 as f32, 0.125 as f32, 0.0 as f32, 0.125 as f32, 0.0 as f32)
    let s_zero: f32 = image.mipmap_lookup_scalar(mm, 0.3 as f32, 0.5 as f32, 0.125 as f32, 0.0 as f32, 0.125 as f32, 0.0 as f32)
    let c_neg: rec.Vec3f = image.mipmap_lookup_rgb(mm, 0.3 as f32, 0.5 as f32, 0.088388346 as f32, 0.0 as f32, 0.088388346 as f32, 0.0 as f32)
    let s_neg: f32 = image.mipmap_lookup_scalar(mm, 0.3 as f32, 0.5 as f32, 0.088388346 as f32, 0.0 as f32, 0.088388346 as f32, 0.0 as f32)
    image.mipmap_free(mm)
    let k0: bool = approx_f(c_half.x, 0.9 as f32, 0.0001 as f32)
    let k1: bool = approx_f(s_half, 0.9 as f32, 0.0001 as f32)
    let k2: bool = approx_f(c_zero.x, 0.7 as f32, 0.0001 as f32)
    let k3: bool = approx_f(s_zero, 0.7 as f32, 0.0001 as f32)
    let k4: bool = approx_f(c_neg.x, 0.7 as f32, 0.0001 as f32)
    let k5: bool = approx_f(s_neg, 0.7 as f32, 0.0001 as f32)
    let a0: bool = k0 && k1
    let a1: bool = k2 && k3
    let a2: bool = k4 && k5
    return (a0 && a1) && a2
}

fn iss49_check_xform_err() -> bool {
    let med: usize = mem.stack(layout.PBRT_MEDIUM_SIZE, 16)
    let iter: usize = mem.stack(256, 16)
    mem.fill(med, 0, layout.PBRT_MEDIUM_SIZE as i64 as usize)
    mem.fill(iter, 0, 256 as usize)
    mem.store_i32(med + layout.PBRT_MEDIUM_KIND, 3)
    let tv: rec.Vec3f = linalg_shims.vec3_make(1e6 as f32, -2e6 as f32, 3e6 as f32)
    linalg_shims.xform_translate(tv, med + layout.PBRT_MEDIUM_RENDER_FROM_MEDIUM)
    let bmn: rec.Vec3f = linalg_shims.vec3_make(-1.00001e6 as f32, 1.99999e6 as f32, -3.00001e6 as f32)
    let bmx: rec.Vec3f = linalg_shims.vec3_make(-999990.0 as f32, 2.00001e6 as f32, -2.99999e6 as f32)
    let b0: rec.Bounds3f = rec.Bounds3f { lo: bmn, hi: rec.zero_vec3f() }
    let b1: rec.Bounds3f = vec.with_bounds3f_1(b0, bmx)
    codec.write_bounds3f(med + layout.PBRT_MEDIUM_BOUNDS, b1)
    mem.store_f32(med + layout.PBRT_MEDIUM_SIGMA_SCALE, 1.0 as f32)
    let ro: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 2.0 as f32, 3.0 as f32)
    let rd: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 0.0 as f32, 0.0 as f32)
    let lams: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 500.0 as f32, y: 550.0 as f32, z: 600.0 as f32, w: 650.0 as f32 }, 500.0 as f32)
    media.medium_iter_init(med, ro, rd, 2.0 as f32, lams, iter)
    let seg: rec.MajorantSeg = media.medium_iter_next(iter)
    let dt: f32 = 2.0 as f32 - seg.t_max
    let thresh: f32 = (1.0 as f32 - (0.99999994 as f32 + 0.0 as f32)) * 1000.0 as f32
    let v_ok: bool = seg.valid != 0
    return v_ok && (dt > thresh)
}

fn test_iss49_parity() {
    let ok_l: bool = iss49_check_lights()
    let ok_m: bool = iss49_check_mipmap()
    let ok_x: bool = iss49_check_xform_err()
    ffi.lml_test_record(mem.literal("parity/iss49_fixes"), ((ok_l && ok_m) && ok_x) as i32)
}

fn iss64_near(a: f32, b: f32, tol: f32) -> bool {
    let d: f32 = a - b
    let neg: bool = d < 0.0 as f32
    let ad: f32 = if neg { -d } else { d }
    return ad <= tol
}

fn iss64_v3_eq(a: rec.Vec3f, b: rec.Vec3f) -> bool {
    let cx: bool = a.x == b.x
    let cy: bool = a.y == b.y
    let cz: bool = a.z == b.z
    return (cx && cy) && cz
}

fn iss64_v3_near(a: rec.Vec3f, b: rec.Vec3f, tol: f32) -> bool {
    let cx: bool = iss64_near(a.x, b.x, tol)
    let cy: bool = iss64_near(a.y, b.y, tol)
    let cz: bool = iss64_near(a.z, b.z, tol)
    return (cx && cy) && cz
}

fn iss64_atan2_eq(y: f32, x: f32) -> bool {
    let got: f32 = ffi.lml_atan2f(y, x)
    let refd: f64 = ffi.lml_atan2(y as f64, x as f64)
    return got == refd as f32
}

fn iss64_check_atan2() -> bool {
    let c0: bool = iss64_atan2_eq(0.7 as f32, 1.3 as f32)
    let c1: bool = iss64_atan2_eq(0.7 as f32, -1.3 as f32)
    let c2: bool = iss64_atan2_eq(-0.7 as f32, -1.3 as f32)
    let c3: bool = iss64_atan2_eq(-0.7 as f32, 1.3 as f32)
    let c4: bool = iss64_atan2_eq(0.0001 as f32, 500.0 as f32)
    let c5: bool = iss64_atan2_eq(500.0 as f32, -0.0001 as f32)
    let c6: bool = iss64_atan2_eq(0.0 as f32, 1.0 as f32)
    let c7: bool = iss64_atan2_eq(0.0 as f32, -1.0 as f32)
    let c8: bool = iss64_atan2_eq(-0.0 as f32, -1.0 as f32)
    let c9: bool = iss64_atan2_eq(1.0 as f32, 0.0 as f32)
    let c10: bool = iss64_atan2_eq(-1.0 as f32, 0.0 as f32)
    let c11: bool = iss64_atan2_eq(mem.f32_from_bits(0x7f800000), mem.f32_from_bits(0x7f800000))
    let c12: bool = iss64_atan2_eq(mem.f32_from_bits(0xff800000), mem.f32_from_bits(0xff800000))
    let c13: bool = iss64_atan2_eq(1.0 as f32, mem.f32_from_bits(0x7f800000))
    let c14: bool = iss64_atan2_eq(1.0 as f32, mem.f32_from_bits(0xff800000))
    let c15: bool = iss64_atan2_eq(mem.f32_from_bits(0x7f800000), 1.0 as f32)
    let nanv: f32 = ffi.lml_atan2f(mem.f32_from_bits(0x7fc00000), 1.0 as f32)
    let c16: bool = nanv != nanv || nanv != nanv
    let a0: bool = c0 && c1
    let a1: bool = c2 && c3
    let a2: bool = c4 && c5
    let a3: bool = c6 && c7
    let a4: bool = c8 && c9
    let a5: bool = c10 && c11
    let a6: bool = c12 && c13
    let a7: bool = c14 && c15
    let b0: bool = a0 && a1
    let b1: bool = a2 && a3
    let b2: bool = a4 && a5
    let b3: bool = a6 && a7
    let d0: bool = b0 && b1
    return (d0 && (b2 && b3)) && c16
}

fn iss64_cmp_sphere(shape: usize, ro: rec.Vec3f, rd: rec.Vec3f, tmax: f32) -> bool {
    let si_full: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let si_iface: usize = mem.stack(layout.SURFACE_INTERACTION_SIZE, 16)
    let mp: usize = shape + layout.PBRT_SHAPE_MAT_ID
    let alp: usize = shape + layout.PBRT_SHAPE_AREA_LIGHT_ID
    let swp: usize = shape + layout.PBRT_SHAPE_SWAPS_HANDEDNESS
    mem.store_i32(mp, 0)
    mem.store_i32(alp, -1)
    mem.store_i32(swp, 0)
    let hf: i32 = shapes.shape_intersect(shape, 0, ro, rd, tmax, si_full)
    mem.store_i32(mp, -1)
    mem.store_i32(alp, -1)
    mem.store_i32(swp, 2)
    let hi: i32 = shapes.shape_intersect(shape, 0, ro, rd, tmax, si_iface)
    if hf != hi {
        return false
    }
    if hf == 0 {
        return true
    }
    let pf: rec.Vec3f = codec.read_vec3f(si_full)
    let pi: rec.Vec3f = codec.read_vec3f(si_iface)
    let ef: rec.Vec3f = codec.read_vec3f(si_full + layout.SURFACE_INTERACTION_ERROR)
    let ei: rec.Vec3f = codec.read_vec3f(si_iface + layout.SURFACE_INTERACTION_ERROR)
    let nf: rec.Vec3f = codec.read_vec3f(si_full + layout.SURFACE_INTERACTION_NORMAL)
    let ni: rec.Vec3f = codec.read_vec3f(si_iface + layout.SURFACE_INTERACTION_NORMAL)
    let tf: f32 = mem.load_f32(si_full + layout.SURFACE_INTERACTION_T)
    let ti: f32 = mem.load_f32(si_iface + layout.SURFACE_INTERACTION_T)
    let p_ok: bool = iss64_v3_eq(pf, pi)
    let e_ok: bool = iss64_v3_eq(ef, ei)
    let t_ok: bool = tf == ti
    let n_ok: bool = iss64_v3_near(nf, ni, 2e-5 as f32)
    let k0: bool = p_ok && e_ok
    return k0 && (t_ok && n_ok)
}

fn test_iss64_sphere_iface_and_atan2() {
    let shape: usize = mem.stack(layout.PBRT_SHAPE_SIZE, 16)
    let ok_a: bool = iss64_check_atan2()
    codec.write_pbrt_shape(shape, rec.zero_pbrt_shape())
    let xf0: usize = shape + layout.PBRT_SHAPE_RENDER_FROM_OBJECT
    linalg_shims.xform_scale(1.0 as f32, 1.0 as f32, 1.0 as f32, xf0)
    let r0: usize = shape + layout.PBRT_SHAPE_P0
    let z0_0: usize = shape + layout.PBRT_SHAPE_P1
    let z1_0: usize = shape + layout.PBRT_SHAPE_P2
    let ph0: usize = shape + layout.PBRT_SHAPE_P3
    mem.store_f32(r0, 1.0 as f32)
    mem.store_f32(z0_0, -1.0 as f32)
    mem.store_f32(z1_0, 1.0 as f32)
    mem.store_f32(ph0, 6.2831855 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P4, 3.1415927 as f32)
    mem.store_f32(shape + layout.PBRT_SHAPE_P5, 0.0 as f32)
    let s0: bool = iss64_cmp_sphere(shape, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: -3.0 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, 10.0 as f32)
    let s1: bool = iss64_cmp_sphere(shape, rec.Vec3f { x: 0.25 as f32, y: -0.375 as f32, z: -3.0 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, 10.0 as f32)
    linalg_shims.xform_scale(206.544 as f32, 140.4 as f32, 254.592 as f32, xf0)
    mem.store_f32(r0, 1.4422495 as f32)
    mem.store_f32(z0_0, -1.4422495 as f32)
    mem.store_f32(z1_0, 1.4422495 as f32)
    let s2: bool = iss64_cmp_sphere(shape, rec.Vec3f { x: 10.0 as f32, y: -25.0 as f32, z: -800.0 as f32 }, rec.Vec3f { x: -0.02 as f32, y: 0.05 as f32, z: 1.0 as f32 }, 2000.0 as f32)
    linalg_shims.xform_scale(1.0 as f32, 1.0 as f32, 1.0 as f32, xf0)
    mem.store_f32(r0, 1.0 as f32)
    mem.store_f32(z0_0, -0.5 as f32)
    mem.store_f32(z1_0, 0.5 as f32)
    let s3: bool = iss64_cmp_sphere(shape, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: -3.0 as f32 }, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 }, 10.0 as f32)
    let s4: bool = iss64_cmp_sphere(shape, rec.Vec3f { x: 2.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, rec.Vec3f { x: -1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 10.0 as f32)
    mem.store_f32(z0_0, -1.0 as f32)
    mem.store_f32(z1_0, 1.0 as f32)
    mem.store_f32(ph0, 6.28318 as f32)
    let s5: bool = iss64_cmp_sphere(shape, rec.Vec3f { x: 3.0 as f32, y: -2e-6 as f32, z: 0.0 as f32 }, rec.Vec3f { x: -1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 3.0 as f32)
    let s6: bool = iss64_cmp_sphere(shape, rec.Vec3f { x: 3.0 as f32, y: -2e-6 as f32, z: 0.0 as f32 }, rec.Vec3f { x: -1.0 as f32, y: 0.0 as f32, z: 0.0 as f32 }, 5.0 as f32)
    let m0: bool = ok_a && s0
    let m1: bool = s1 && s2
    let m2: bool = s3 && s4
    let m3: bool = s5 && s6
    let n0: bool = m0 && m1
    ffi.lml_test_record(mem.literal("parity/iss64_atan2_sph_iface"), (n0 && (m2 && m3)) as i32)
}

fn test_iss70_bssrdf_and_meas_unbounded() {
    var i: i32 = 0
    var ok_b: bool = true
    while !(i >= 66) {
        let eta: f32 = 1.25 as f32 + (i as f32 * 0.01 as f32)
        let tbl: usize = bssrdf.bssrdf_table_get_or_create(0.0 as f32, eta)
        var iter_ok: bool = false
        if tbl != 0 {
            let got_eta: f32 = mem.load_f32(tbl + 4)
            let adiff: f32 = ffi.fabs_f32(got_eta - eta)
            let e_ok: bool = adiff <= 1e-5 as f32
            iter_ok = e_ok
        } else {
            iter_ok = false
        }
        let ok_b1: bool = ok_b && iter_ok
        let i1: i32 = i + 1
        i = i1
        ok_b = ok_b1
    }
    let t64: usize = bssrdf.bssrdf_table_get_or_create(0.0 as f32, 1.89 as f32)
    let t65: usize = bssrdf.bssrdf_table_get_or_create(0.0 as f32, 1.9 as f32)
    let t65b: usize = bssrdf.bssrdf_table_get_or_create(0.0 as f32, 1.9 as f32)
    let t_diff: bool = t64 != t65
    let t_same: bool = t65 == t65b
    let t_ok: bool = (ok_b && t_diff) && t_same
    var mi: i32 = 0
    var ok_m: bool = true
    var ok_m1: bool = false
    loop {
        let id_m: i32 = bssrdf.measured_bsdf_load(0)
        ok_m1 = ok_m && (id_m >= 0)
        let mi1: i32 = mi + 1
        if !(mi1 < 70) {
            break
        }
        mi = mi1
        ok_m = ok_m1
    }
    let id_a: i32 = bssrdf.measured_bsdf_load(mem.literal("iss70_nonexistent_1.bsdf"))
    let id_b: i32 = bssrdf.measured_bsdf_load(mem.literal("iss70_nonexistent_1.bsdf"))
    let d_pos: bool = id_a >= 64
    let d_eq: bool = id_a == id_b
    ffi.lml_test_record(mem.literal("parity/iss70_bssrdf_meas_pool64"), (t_ok && ((ok_m1 && d_pos) && d_eq)) as i32)
}

fn test_camera_matrix_order() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let wr: i32 = scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"), mem.literal("Transform [ -0.999887 0.00390257 0.0145262 0 0 0.965755 -0.259457 0 0.0150413 0.259428 0.965645 0 0.146624 -9.36998 28.765 1 ]\nCamera \"perspective\"\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nShape \"sphere\"\n"))
    let pr: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"))
    let camera_x: f32 = mem.load_f32(sc + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_RENDER_ORIGIN)
    let abs: f32 = ffi.fabs_f32(camera_x - -0.23467198 as f32)
    ffi.lml_test_record(mem.literal("parity/camera_matrix_order"), (abs < 1e-14 as f32) as i32 & (wr & pr))
    scene.scene_free(sc)
}

fn test_concat_transform_rounding() {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    scene.scene_init(sc)
    let wr: i32 = scene_files.write_text(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"), mem.literal("Translate -0.2 -0.5 0.6\nConcatTransform [ 1 0 0 0 -1 1 0 0 -1 0 1 0 0 0 0 1 ]\nCamera \"perspective\"\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nShape \"sphere\"\n"))
    let pr: i32 = parser.parse_scene_file(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("build/test_tmp/test_pbrt_parity_fix2.pbrt"))
    let concat_x: f32 = mem.load_f32(sc + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_RENDER_ORIGIN)
    ffi.lml_test_record(mem.literal("parity/concat_transform_rounding"), (concat_x == 0.099999964 as f32) as i32 & (wr & pr))
    scene.scene_free(sc)
}
