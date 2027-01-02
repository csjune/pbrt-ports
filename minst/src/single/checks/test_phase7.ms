use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use checks.scene_files
use formats.image_io
use integrators.ao_simple
use integrators.bdpt
use integrators.mlt
use integrators.path
use integrators.simplevol
use integrators.sppm
use integrators.volpath
use integrators.wavefront
use numeric.animated
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.sampling
use numeric.spectrum
use render.bvh
use render.bxdf
use render.light_setup
use render.lights
use render.gbuffer
use render.film_aux
use render.realistic_cam
use render.film_camera
use render.shapes_ext
use scene.parser
use scene.scene
use std.native as mem
use tables.fixtures
use tables.rgb2spec_init

fn p7_begin(name: usize) {
    mem.store_usize(fixtures.p7_name(), name)
    mem.store_i32(fixtures.p7_ok(), 1)
}

fn p7_chk(cond: bool) {
    if cond {
        return
    }
    mem.store_i32(fixtures.p7_ok(), 0)
}

fn p7_end() {
    let n: usize = mem.load_usize(fixtures.p7_name())
    let ok_value: i32 = mem.load_i32(fixtures.p7_ok())
    ffi.lml_test_record(n, ok_value)
}

// Helper: compute mean RGB over rectangular region [x0, x1) x [y0, y1) and verify all finite
fn img_region_mean(img: usize, x0: i32, y0: i32, x1: i32, y1: i32, out_all_finite: usize) -> rec.Vec3f {
    var y: i32 = y0
    var sr_y: f32 = 0.0 as f32
    var sg_y: f32 = 0.0 as f32
    var sb_y: f32 = 0.0 as f32
    var ok_y: i32 = 1
    while !(y >= y1) {
        var x: i32 = x0
        var sr_x: f32 = sr_y
        var sg_x: f32 = sg_y
        var sb_x: f32 = sb_y
        var ok_x: i32 = ok_y
        while !(x >= x1) {
            let r: f32 = ffi.lml_img_get_channel(img, x, y, 0, 1)
            let g: f32 = ffi.lml_img_get_channel(img, x, y, 1, 1)
            let b: f32 = ffi.lml_img_get_channel(img, x, y, 2, 1)
            let fr: f32 = r - r
            let fg: f32 = g - g
            let fb: f32 = b - b
            let o0: bool = fr == 0.0 as f32
            let o1: bool = fg == 0.0 as f32
            let o2: bool = fb == 0.0 as f32
            let o3: bool = r >= -0.05 as f32
            let o4: bool = g >= -0.05 as f32
            let o5: bool = b >= -0.05 as f32
            let oa: bool = o0 && o1
            let ob: bool = o2 && o3
            let oc: bool = o4 && o5
            let ok1: i32 = ok_x & ((oa && ob) && oc) as i32
            let sr1: f32 = sr_x + r
            let sg1: f32 = sg_x + g
            let sb1: f32 = sb_x + b
            let x1_n: i32 = x + 1
            x = x1_n
            sr_x = sr1
            sg_x = sg1
            sb_x = sb1
            ok_x = ok1
        }
        let y1_n: i32 = y + 1
        y = y1_n
        sr_y = sr_x
        sg_y = sg_x
        sb_y = sb_x
        ok_y = ok_x
    }
    mem.store_i32(out_all_finite, ok_y)
    let dx: i32 = x1 - x0
    let cntf: f32 = (dx * (y1 - y0)) as f32
    let mr: f32 = sr_y / cntf
    let mg: f32 = sg_y / cntf
    let res: rec.Vec3f = linalg_shims.vec3_make(mr, mg, sb_y / cntf)
    return res
}

fn rel_close(val: f32, ref: f32, tol: f32) -> bool {
    let ad: f32 = ffi.fabs_f32(val - ref)
    return ad < (ref * tol)
}

// These fixtures dispatch directly after parsing a different integrator.
// Camera splats for MLT use the continuous sample bounds, selected by
// scene kind 8. Test switch indices are not scene kind values.
fn p7_render_mlt(sc: usize, output: usize) -> i32 {
    let kind = sc + layout.PBRT_SCENE_INTEGRATOR_KIND
    let saved = mem.load_i32(kind)
    mem.store_i32(kind, 8)
    var status: i32 = 1
    if output != 0 {
        status = mlt.render_mlt(sc, output)
    } else {
        mlt.render_mlt_film(sc)
    }
    mem.store_i32(kind, saved)
    return status
}

// Render a scene file with integrator id (0=path,1=ao,2=simplepath,3=randomwalk,4=lightpath,5=bdpt,6=mlt,7=sppm)
// Overrides spp, extra_int, extra_float, and returns region mean RGB + left/right wall color check.
fn run_scene_int(path_2: usize, int_id: i32, spp_ov: i32, ei_ov: i32, ef_ov: f32, w: i32, h: i32, out_fin: usize, out_left: usize, out_right: usize) -> rec.Vec3f {
    let rgb: rec.Vec3f = run_scene_seeded(path_2, int_id, spp_ov, ei_ov, ef_ov, w, h, out_fin, out_left, out_right, -1)
    return rgb
}

fn run_scene_seeded(path_2: usize, int_id: i32, spp_ov: i32, ei_ov: i32, ef_ov: f32, w: i32, h: i32, out_fin: usize, out_left: usize, out_right: usize, seed_ov: i32) -> rec.Vec3f {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let fin_l: usize = mem.stack(4, 4)
    let fin_r: usize = mem.stack(4, 4)
    scene.scene_init(sc)
    parser.parse_scene_file(path_2, sc)
    let sp: usize = sc + layout.PBRT_SCENE_SEED
    let scene_seed: i32 = mem.load_i32(sp)
    if seed_ov >= 0 {
        mem.store_i32(sc + layout.PBRT_SCENE_OPTIONS_SEED, seed_ov)
    }
    mem.store_i32(sp, if seed_ov >= 0 { seed_ov } else { scene_seed })
    if spp_ov > 0 {
        mem.store_i32(sc + layout.PBRT_SCENE_SPP, spp_ov)
    }
    mem.store_i32(sc + layout.PBRT_SCENE_EXTRA_INT, ei_ov)
    mem.store_f32(sc + layout.PBRT_SCENE_EXTRA_FLOAT, ef_ov)
    scene.scene_finalize(sc)
    match int_id {
        1 => {
            ao_simple.render_ao_film(sc)
        }
        2 => {
            ao_simple.render_simplepath_film(sc)
        }
        3 => {
            ao_simple.render_randomwalk_film(sc)
        }
        4 => {
            ao_simple.render_lightpath_film(sc)
        }
        5 => {
            bdpt.render_bdpt_film(sc)
        }
        6 => {
            p7_render_mlt(sc, 0)
        }
        7 => {
            sppm.render_sppm_film(sc)
        }
        8 => {
            wavefront.render_wavefront_film(sc)
        }
        _ => {
            path.render_path_film(sc)
        }
    }
    film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0 as f32, img)
    let mean: rec.Vec3f = img_region_mean(img, 0, 0, w, h, out_fin)
    if out_left != 0 {
        let ml: rec.Vec3f = img_region_mean(img, 1, 5, 4, 11, fin_l)
        let mr: rec.Vec3f = img_region_mean(img, 12, 5, 15, 11, fin_r)
        codec.write_vec3f(out_left, ml)
        codec.write_vec3f(out_right, mr)
    }
    ffi.lml_img_free(img)
    scene.scene_free(sc)
    return mean
}

fn test_p7_bootstrap_sum() {
    p7_begin(mem.literal("phase7/mlt_bootstrap_sum"))
    let weights = mem.stack(3 * 4, 8)
    mem.store_f32(weights, 0.0)
    mem.store_f32(weights + 4, -0.0)
    mem.store_f32(weights + 8, 0.0)
    p7_chk(mlt.bootstrap_sum(weights, 3) == 0.0)
    let tiny = mem.f64_from_bits(0x39b0000000000000)
    mem.store_f32(weights + 4, tiny as f32)
    p7_chk(mlt.bootstrap_sum(weights, 3) == tiny)
    mem.store_f32(weights, 16777216.0)
    mem.store_f32(weights + 4, 0.0)
    mem.store_f32(weights + 8, 1.0)
    p7_chk(mlt.bootstrap_sum(weights, 3) == 16777217.0)
    p7_end()
}

fn test_p7_path_capacity() {
    p7_begin(mem.literal("phase7/bdpt_path_capacity"))
    let local = mem.stack(layout.BDPT_LOCAL_PATH_BYTES, 32)
    let stride = layout.BDPT_VERTEX_SIZE
    let minimum = bdpt.bdpt_paths(local, -1)
    p7_chk(minimum.a == local && minimum.b == local + 2 * stride && minimum.c == 0)
    ffi.lml_free(minimum.c)
    let full = bdpt.bdpt_paths(local, 62)
    p7_chk(full.a == local && full.b == local + 64 * stride && full.c == 0)
    p7_chk(full.b + 64 * stride == local + layout.BDPT_LOCAL_PATH_BYTES)
    ffi.lml_free(full.c)
    let larger = bdpt.bdpt_paths(local, 63)
    p7_chk(larger.c != 0 && larger.a == larger.c && larger.b == larger.a + 65 * stride)
    ffi.lml_free(larger.c)
    p7_end()
}

fn test_p7_budget() {
    p7_begin(mem.literal("phase7/mlt_continuous_budget"))
    let density = mem.stack(4, 4)
    p7_chk(mlt.mutation_budget(0.375, 1, density) == 1)
    p7_chk(mem.load_f32(density) == 1.0 as f32 / 0.375 as f32)
    p7_chk(mlt.mutation_budget(1.875, 1, density) == 2)
    p7_chk(mem.load_f32(density) == 2.0 as f32 / 1.875 as f32)
    p7_chk(mlt.mutation_budget(1.875, 8, density) == 15)
    p7_chk(mem.load_f32(density) == 8.0)
    p7_chk(mlt.mutation_budget(0.0, 1, density) == 0)
    p7_chk(mlt.mutation_budget(mem.f32_from_bits(0x7f800000), 1, density) == 0)
    p7_chk(mlt.mutation_budget(9223372036854775808.0, 1, density) == 0)
    // The product of the chain index and total would overflow i64.
    let total: i64 = 9223372036854771712
    let chains: i64 = 2147483647
    p7_chk(mlt.chain_mutations(total, chains, 0) == 4294967297)
    p7_chk(mlt.chain_mutations(total, chains, chains / 2) == 4294967297)
    p7_chk(mlt.chain_mutations(total, chains, chains - 1) == 4294967298)
    p7_chk(mlt.chain_mutations(2, 7, 3) == 1)
    p7_chk(mlt.chain_mutations(2, 7, 4) == 0)
    p7_end()
}

fn test_p7_final_surface() {
    p7_begin(mem.literal("phase7/final_surface_dispersion"))
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 8)
    let swl = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 32)
    mem.fill(mat, 0, layout.PBRT_MATERIAL_SIZE)
    mem.store_i32(mat, 2)
    let flags = mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS
    let pdf = swl + layout.SAMPLED_WAVELENGTHS_DENSITY
    let all = rec.F32x4 { x: 0.5, y: 0.25, z: 0.125, w: 0.0625 }
    let hero = rec.F32x4 { x: 0.125, y: 0.0, z: 0.0, w: 0.0 }
    // The last hit selects one wavelength. Repeated selection is idempotent.
    mem.store_i32(flags, 257)
    codec.write_f32x4(pdf, all)
    p7_chk(!path.prepare_surface(mat, swl, true, false))
    check_wavelength_lanes(pdf, hero)
    p7_chk(path.prepare_surface(mat, swl, true, true))
    check_wavelength_lanes(pdf, hero)
    codec.write_f32x4(pdf, all)
    p7_chk(path.prepare_surface(mat, swl, false, false))
    check_wavelength_lanes(pdf, hero)
    // Roughness remapping alone does not indicate dispersion.
    mem.store_i32(flags, 1)
    codec.write_f32x4(pdf, all)
    p7_chk(!path.prepare_surface(mat, swl, true, false))
    check_wavelength_lanes(pdf, all)
    p7_end()
}

fn check_wavelength_lanes(lanes: usize, expected: rec.F32x4) {
    let v = codec.read_f32x4(lanes)
    p7_chk(v.x == expected.x && v.y == expected.y && v.z == expected.z && v.w == expected.w)
}

fn test_p7_hero() {
    p7_begin(mem.literal("phase7/terminated_spectral_splats"))
    let film = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let bucket = mem.stack(layout.BUCKET_SIZE, 8)
    mem.fill(film, 0, layout.PBRT_FILM_SIZE)
    mem.fill(bucket, 0, layout.BUCKET_SIZE)
    mem.store_i32(film + layout.PBRT_FILM_WIDTH, 1)
    mem.store_i32(film + layout.PBRT_FILM_HEIGHT, 1)
    mem.store_i32(film + layout.PBRT_FILM_FLAGS, 2)
    mem.store_f32(film + layout.PBRT_FILM_MAX_COMPONENT, 4.0)
    let options = film + layout.PBRT_FILM_OPTIONS
    mem.store_i32(options + layout.FILM_OPTIONS_N_BUCKETS, 1)
    mem.store_f32(options + layout.FILM_OPTIONS_WAVELENGTH_MIN, 400.0)
    mem.store_f32(options + layout.FILM_OPTIONS_WAVELENGTH_MAX, 700.0)
    mem.store_usize(film + layout.PBRT_FILM_AUX, bucket)
    let sw = rec.SampledWavelengths {
        lambda: rec.F32x4 { x: 500.0, y: 525.0, z: 550.0, w: 575.0 },
        density: rec.F32x4 { x: 0.25, y: 0.0, z: 0.0, w: 0.0 }
    }
    let L = rec.F32x4 { x: 2.0, y: 1024.0, z: 1024.0, w: 1024.0 }
    film_aux.spectral_sample(film, 0, 0, L, sw, 1.0)
    film_aux.spectral_splat(film, 0, L, sw, 1.0)
    p7_chk(mem.load_f64(bucket) > 854.0)
    p7_chk(mem.load_f64(bucket + layout.BUCKET_SPLAT) == 2.0)
    film_aux.spectral_splat(film, 0, vec.with_f32x4_0(L, 8.0), sw, 1.0)
    p7_chk(mem.load_f64(bucket + layout.BUCKET_SPLAT) == 6.0)
    // With all four wavelengths active, 1024 still sets the clamp scale.
    mem.fill(bucket, 0, layout.BUCKET_SIZE)
    let full = rec.SampledWavelengths {
        lambda: sw.lambda,
        density: rec.F32x4 { x: 0.25, y: 0.25, z: 0.25, w: 0.25 }
    }
    film_aux.spectral_sample(film, 0, 0, L, full, 1.0)
    film_aux.spectral_splat(film, 0, L, full, 1.0)
    p7_chk(mem.load_f64(bucket + layout.BUCKET_SPLAT) == 12.0078125)
    p7_chk(mem.load_f64(bucket) > 1283.0 && mem.load_f64(bucket) < 1284.0)
    p7_end()
}

// BDPT can query directions on either side of the emitter, including grazing rays.
fn check_area_emission_pdf(lt: usize, flags: i32, w: rec.Vec3f, expected: f32) {
    let pp = mem.stack(4, 4)
    let pd = mem.stack(4, 4)
    mem.store_i32(lt + layout.PBRT_LIGHT_FLAGS, flags)
    let n = rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 }
    bdpt.light_pdf_le(lt, rec.zero_vec3f(), n, w, 1, pp, pd, rec.zero_vec2f())
    p7_chk(mem.load_f32(pp) == 0.25)
    p7_chk(mem.load_f32(pd) == expected)
}

fn check_light_radius(lt: usize, exponent: i32) {
    let d = ffi.lml_ldexpf(1.0, exponent)
    let lo = rec.Vec3f { x: -3.0 as f32 * d, y: -4.0 as f32 * d, z: 0.0 }
    let hi = rec.Vec3f { x: 3.0 as f32 * d, y: 4.0 as f32 * d, z: 0.0 }
    light_setup.light_preprocess(lt, 0, rec.Bounds3f { lo, hi })
    p7_chk(mem.load_f32(lt + layout.PBRT_LIGHT_P0) == 5.0 as f32 * d)
}

// Trace single segments, without connecting a path to the film. Both
// absorbing intervals have length five, one starting behind an interface.
fn portal_center_1d(ctx: usize) -> f32 {
    mem.store_i32(ctx, mem.load_i32(ctx) + 1)
    return 0.5
}

fn portal_center_2d(ctx: usize) -> rec.Vec2f {
    mem.store_i32(ctx, mem.load_i32(ctx) + 2)
    return rec.Vec2f { x: 0.5, y: 0.5 }
}

// Trace just one axial light subpath, stopping after the first scatter.
fn check_portal_scatter(text: usize, plane: f32, expected: i32, kind: i32, surface: bool) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let file = mem.literal("build/p7_portal_ray.pbrt")
    scene.scene_init(sc)
    let loaded = scene_files.write_text(file, text) != 0 && parser.parse_scene_file(file, sc) != 0
    ffi.lml_fs_remove(file)
    let ready = loaded && scene.scene_finalize(sc) != 0
    p7_chk(ready)
    if ready {
        let ls = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
        let path = mem.stack(416, 32) // 2 * BDPT_VERTEX_SIZE
        mem.fill(path, 0, 2 * layout.BDPT_VERTEX_SIZE)
        let packet = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
        codec.write_sampled_wavelengths(packet, spectrum.swl_sample_visible(0.5))
        let dims = mem.stack(4, 4)
        mem.store_i32(dims, 0)
        let n = bdpt.bdpt_gen_light_subpath(sc, ls, 0.0, packet, dims, mem.function(portal_center_1d), mem.function(portal_center_2d), 2, path, 0, 1.0)
        p7_chk(n == expected)
        let last = path + (expected - 1) as usize * layout.BDPT_VERTEX_SIZE
        p7_chk(mem.load_i32(last + layout.BDPT_VERTEX_KIND) == kind)
        if expected == 2 {
            let p = codec.read_vec3f(last + layout.BDPT_VERTEX_POSITION)
            p7_chk(p.z < plane)
        }
        if surface {
            // The override consumes three dimensions before any portal
            // rejection so the independent s=1 draw does not shift.
            p7_chk(mem.load_i32(dims) == 5)
            let mask = sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK
            mem.store_i32(mask, mem.load_i32(mask) | 8)
            mem.store_i32(dims, 0)
            let forced = bdpt.bdpt_gen_light_subpath(sc, ls, 0.0, packet, dims, mem.function(portal_center_1d), mem.function(portal_center_2d), 2, path, 0, 1.0)
            p7_chk(forced == expected && mem.load_i32(dims) == 8)
        }
    }
    scene.scene_free(sc)
}

fn test_p7_portal_scatter() {
    p7_begin(mem.literal("phase7/portal_first_scatter"))
    rgb2spec_init.colorspace_init_builtins()
    // The top disk is at z=2. A null boundary passes through, but a
    // diffuse surface or an actual fog scatter must be behind the portal.
    check_portal_scatter(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [1 1 1] \"point3 portal\" [-1 -1 1 -1 1 1 1 1 1 1 -1 1]\nAttributeBegin\nMaterial \"diffuse\"\nShape \"disk\" \"float height\" 2 \"float radius\" 4\nAttributeEnd\nMaterial \"diffuse\"\nShape \"disk\" \"float radius\" 4\n"), 1.0, 1, 1, true)
    check_portal_scatter(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [1 1 1] \"point3 portal\" [-1 -1 1 -1 1 1 1 1 1 1 -1 1]\nAttributeBegin\nMaterial \"interface\"\nShape \"disk\" \"float height\" 2 \"float radius\" 4\nAttributeEnd\nMaterial \"diffuse\"\nShape \"disk\" \"float radius\" 4\n"), 1.0, 2, 2, true)
    check_portal_scatter(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [360 0 830 0] \"spectrum sigma_s\" [360 4 830 4]\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [1 1 1] \"point3 portal\" [-1 -1 1 -1 1 1 1 1 1 1 -1 1]\nAttributeBegin\nMaterial \"interface\"\nMediumInterface \"fog\" \"\"\nShape \"disk\" \"float height\" 2 \"float radius\" 4\nAttributeEnd\nMaterial \"diffuse\"\nShape \"disk\" \"float radius\" 4\n"), 1.0, 1, 1, false)
    check_portal_scatter(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nMakeNamedMedium \"fog\" \"string type\" \"homogeneous\" \"spectrum sigma_a\" [360 0 830 0] \"spectrum sigma_s\" [360 4 830 4]\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [1 1 1] \"point3 portal\" [-1 -1 3 -1 1 3 1 1 3 1 -1 3]\nAttributeBegin\nMaterial \"interface\"\nMediumInterface \"fog\" \"\"\nShape \"disk\" \"float height\" 2 \"float radius\" 4\nAttributeEnd\nMaterial \"diffuse\"\nShape \"disk\" \"float radius\" 4\n"), 3.0, 2, 3, false)
    p7_end()
}

fn test_p7_bdpt_dispersion() {
    p7_begin(mem.literal("phase7/bdpt_dispersion"))
    rgb2spec_init.colorspace_init_builtins()
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let parsed = parser.parse_scene_file(mem.literal("tests/data/bdpt-dispersion.pbrt"), sc) != 0
    let ready = parsed && scene.scene_finalize(sc) != 0
    p7_chk(ready)
    if ready {
        let ls = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
        let path = mem.stack(416, 32) // 2 * BDPT_VERTEX_SIZE
        mem.fill(path, 0, 2 * layout.BDPT_VERTEX_SIZE)
        let packet = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 32)
        let pdf = packet + layout.SAMPLED_WAVELENGTHS_DENSITY
        let swl = spectrum.swl_sample_visible(0.5)
        let hero = rec.F32x4 { x: swl.density.x * 0.25 as f32, y: 0.0, z: 0.0, w: 0.0 }
        let dir = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
        let ray = rec.Ray { origin: rec.zero_vec3f(), direction: dir, time: 0.0, medium: -1 }
        let dims = mem.stack(4, 4)
        mem.store_i32(dims, 0)
        let get1 = mem.function(portal_center_1d)
        let get2 = mem.function(portal_center_2d)
        // Generic callbacks follow the same walk as MLT. Sampling only the
        // endpoint leaves the PDF alone. A terminal glass vertex selects it.
        codec.write_sampled_wavelengths(packet, swl)
        p7_chk(bdpt.bdpt_gen_light_subpath(sc, ls, 0.0, packet, dims, get1, get2, 1, path, 0, 1.0) == 1)
        check_wavelength_lanes(pdf, swl.density)
        p7_chk(bdpt.bdpt_gen_light_subpath(sc, ls, 0.0, packet, dims, get1, get2, 2, path, 0, 1.0) == 2)
        check_wavelength_lanes(pdf, hero)
        // A fresh sample starts with all wavelengths. Hitting the glass from
        // both sides may divide the first density by four only once.
        codec.write_sampled_wavelengths(packet, swl)
        p7_chk(bdpt.bdpt_gen_camera_subpath_cached(sc, ray, packet, dims, get1, get2, 2, path, 0, 1.0, 0, 1.0) == 2)
        check_wavelength_lanes(pdf, hero)
        p7_chk(bdpt.bdpt_gen_light_subpath(sc, ls, 0.0, packet, dims, get1, get2, 2, path, 0, 1.0) == 2)
        check_wavelength_lanes(pdf, hero)
        // Exercise the direct BDPT sampler at maxdepth zero.
        let samp = mem.stack(layout.PBRT_SAMPLER_SIZE, 32)
        film_camera.sampler_init(samp, 1, 1, 11)
        film_camera.sampler_start_pixel(samp, 0, 0, 0, 0)
        codec.write_sampled_wavelengths(packet, swl)
        bdpt.bdpt_li(sc, ls, ray, packet, samp)
        check_wavelength_lanes(pdf, hero)
        check_wavelength_lanes(packet + layout.SAMPLED_WAVELENGTHS_LAMBDA, swl.lambda)
    }
    scene.scene_free(sc)
    p7_end()
}

fn test_p7_medium() {
    p7_begin(mem.literal("phase7/bdpt_medium_tracking"))
    rgb2spec_init.colorspace_init_builtins()
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let parsed = parser.parse_scene_file(mem.literal("tests/data/bdpt-medium.pbrt"), sc) != 0
    let ready = parsed && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA) == 2
    p7_chk(ready)
    if ready {
        let samp = mem.stack(layout.PBRT_SAMPLER_SIZE, 32)
        let ms = mem.stack(layout.MLT_SAMPLER_SIZE, 8)
        let path = mem.stack(416, 32) // 2 * BDPT_VERTEX_SIZE
        let next = path + layout.BDPT_VERTEX_SIZE
        mem.fill(path, 0, 2 * layout.BDPT_VERTEX_SIZE)
        let packet = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 16)
        codec.write_sampled_wavelengths(packet, spectrum.swl_sample_visible(0.5))
        let lams = codec.read_f32x4(packet + layout.SAMPLED_WAVELENGTHS_LAMBDA)
        let get1 = mem.function(film_camera.sampler_get_1d)
        film_camera.sampler_init(samp, 1, 4096, 11)
        let above = rec.Vec3f { x: 0.0, y: 0.0, z: 7.0 }
        let below = rec.Vec3f { x: 3.0, y: 0.0, z: -4.0 }
        mem.store_i32(path + layout.BDPT_VERTEX_MEDIUM_INSIDE, -1)
        mem.store_i32(path + layout.BDPT_VERTEX_MEDIUM_OUTSIDE, -1)
        codec.write_vec3f(next + layout.BDPT_VERTEX_POSITION, below)
        mlt.mlt_sampler_init(ms, 42, 11, 0.01, 0.3, 3)
        mlt.mlt_sampler_start_stream(ms, 2)
        let mlt1 = mem.function(mlt.mlt_sampler_get_1d)
        let clear = bdpt.bdpt_transmittance(sc, path, next, lams, ms, mlt1, 0)
        p7_chk(clear.x == 1.0 as f32 && mem.load_i32(ms + layout.MLT_SAMPLER_SAMPLE_IDX) == 0)
        codec.write_vec3f(next + layout.BDPT_VERTEX_POSITION, above)
        bdpt.bdpt_transmittance(sc, path, next, lams, ms, mlt1, 1)
        p7_chk(mem.load_i32(ms + layout.MLT_SAMPLER_SAMPLE_IDX) == 2)
        mlt.mlt_sampler_free(ms)
        var whole: i32 = 0
        var split: i32 = 0
        var i: i32 = 0
        while i < 4096 {
            film_camera.sampler_start_pixel(samp, 0, 0, i, 0)
            mem.store_i32(path + layout.BDPT_VERTEX_MEDIUM_INSIDE, 0)
            codec.write_vec3f(next + layout.BDPT_VERTEX_POSITION, below)
            let direct = bdpt.bdpt_transmittance(sc, path, next, lams, samp, get1, 0)
            whole = whole + (direct.x == 1.0 as f32) as i32
            mem.store_i32(path + layout.BDPT_VERTEX_MEDIUM_INSIDE, -1)
            codec.write_vec3f(next + layout.BDPT_VERTEX_POSITION, above)
            let boundary = bdpt.bdpt_transmittance(sc, path, next, lams, samp, get1, 1)
            split = split + (boundary.x == 1.0 as f32) as i32
            i = i + 1
        }
        // v4 independent sampler with seed 11. The second connection
        // takes dimensions 2 and 3. Both estimates approach exp(-1).
        p7_chk(whole == 1528 && split == 1499)

        // An infinite, purely scattering segment always creates a phase
        // vertex. Stopping at that vertex must not consume a phase sample.
        film_camera.sampler_start_pixel(samp, 0, 0, 0, 0)
        let dir = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
        let ray = rec.Ray { origin: rec.zero_vec3f(), direction: dir, time: 0.375, medium: 1 }
        let n = bdpt.bdpt_gen_camera_subpath_cached(sc, ray, packet, samp, get1, mem.function(film_camera.sampler_get_2d), 2, path, 0, 1.0, 0, 1.0)
        p7_chk(n == 2 && mem.load_i32(samp + layout.PBRT_SAMPLER_DIMENSION) == 4)
        p7_chk(mem.load_i32(next + layout.BDPT_VERTEX_KIND) == 3 && bdpt.vertex_is_connectible(sc, next, lams))
        p7_chk(mem.load_f32(next + layout.BDPT_VERTEX_PHASE_G) == 0.25 as f32 && mem.load_f32(next + layout.BDPT_VERTEX_TIME) == 0.375 as f32)
        p7_chk(mem.load_i32(next + layout.BDPT_VERTEX_MEDIUM_OUTSIDE) == 1 && codec.read_vec3f(next + layout.BDPT_VERTEX_POSITION).z == -mem.f32_from_bits(0x3ed2aa58))
        p7_chk(mem.load_f32(next + layout.BDPT_VERTEX_PDF_FORWARD) > 0.0 as f32 && codec.read_f32x4(next + layout.BDPT_VERTEX_BETA).x == 1.0 as f32)
    }
    scene.scene_free(sc)
    p7_end()
}

fn test_p7_unit() {
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let cam: usize = mem.stack(layout.PBRT_CAMERA_SIZE, 16)
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let pr_out: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let pdf_pos: usize = mem.stack(4, 4)
    let pdf_dir: usize = mem.stack(4, 4)
    let cws: usize = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let lt: usize = mem.stack(layout.PBRT_LIGHT_SIZE, 16)
    let les: usize = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 16)
    let ms: usize = mem.stack(layout.MLT_SAMPLER_SIZE, 8)
    let scene_2: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let vertex: usize = mem.stack(layout.BDPT_VERTEX_SIZE, 32)
    let mats: usize = ffi.lml_alloc_zero((layout.PBRT_MATERIAL_SIZE * 5) as i64)
    p7_begin(mem.literal("phase7/cam_we_light_le_mlt_unit"))
    rgb2spec_init.colorspace_init_builtins()
    let pos: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 3.0 as f32)
    let look: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let up: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    linalg_shims.xform_look_at(pos, look, up, xf)
    let xf_w: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let m_val: rec.SquareMatrix4 = codec.read_square_matrix4(xf + layout.TRANSFORM_MATRIX)
    let mi_val: rec.SquareMatrix4 = codec.read_square_matrix4(xf + layout.TRANSFORM_INVERSE)
    codec.write_square_matrix4(xf_w + layout.TRANSFORM_MATRIX, mi_val)
    codec.write_square_matrix4(xf_w + layout.TRANSFORM_INVERSE, m_val)
    let film_init: i32 = film_camera.film_init(film, 100, 100, 0, 0, 100, 100, mem.f32_from_bits(0x7f800000), 0)
    p7_chk(film_init != 0)
    film_camera.camera_init(cam, 0, xf_w, 60.0 as f32, 100, 100, 0.0 as f32, 1000.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    let pf0: rec.Vec2f = rec.Vec2f { x: 32.5 as f32, y: 0.0 }
    let pf: rec.Vec2f = vec.with_vec2f_1(pf0, 67.25 as f32)
    let ray: rec.Ray = film_camera.camera_generate_ray(cam, pf, rec.zero_vec2f(), 0.0 as f32)
    let ro: rec.Vec3f = ray.origin
    let rd: rec.Vec3f = ray.direction
    let we: f32 = bdpt.bdpt_camera_we(cam, film, 0.0, ro, rd, pr_out)
    let pr: rec.Vec2f = codec.read_vec2f(pr_out)
    let dx: f32 = pr.x - 32.5 as f32
    let dy: f32 = pr.y - 67.25 as f32
    let adx: f32 = ffi.fabs_f32(dx)
    let ady: f32 = ffi.fabs_f32(dy)
    let c1: bool = we > 0.0 as f32
    let c2: bool = adx < 0.001 as f32
    let c3: bool = ady < 0.001 as f32
    p7_chk(c1)
    p7_chk(c2)
    p7_chk(c3)
    bdpt.bdpt_camera_pdf_we(cam, film, 0.0, ro, rd, pdf_pos, pdf_dir)
    let pp_c: f32 = mem.load_f32(pdf_pos)
    let pd_c: f32 = mem.load_f32(pdf_dir)
    let c4: bool = pp_c == 1.0 as f32
    let c5: bool = pd_c > 0.0 as f32
    p7_chk(c4)
    p7_chk(c5)
    let step: rec.Vec3f = linalg_shims.vec3_scale(rd, 2.5 as f32)
    let pt_in: rec.Vec3f = linalg_shims.vec3_add(ro, step)
    let ok_sw: i32 = bdpt.bdpt_camera_sample_wi(cam, film, 0.0, pt_in, rec.zero_vec2f(), cws)
    p7_chk(ok_sw == 1)
    let sw_pr: rec.Vec2f = codec.read_vec2f(cws + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
    let dsx: f32 = sw_pr.x - 32.5 as f32
    let dsy: f32 = sw_pr.y - 67.25 as f32
    let adsx: f32 = ffi.fabs_f32(dsx)
    let adsy: f32 = ffi.fabs_f32(dsy)
    let c7: bool = adsx < 0.001 as f32
    let c8: bool = adsy < 0.001 as f32
    p7_chk(c7)
    p7_chk(c8)
    let pt_beh: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 6.0 as f32)
    let ok_beh: i32 = bdpt.bdpt_camera_sample_wi(cam, film, 0.0, pt_beh, rec.zero_vec2f(), cws)
    film_camera.film_free(film)
    p7_chk(ok_beh == 0)
    mem.fill(lt, 0, layout.PBRT_LIGHT_SIZE as i64 as usize)
    mem.store_i32(lt + layout.PBRT_LIGHT_KIND, 0)
    let w1: rec.Vec3f = linalg_shims.vec3_make(1.0 as f32, 1.0 as f32, 1.0 as f32)
    codec.write_vec3f(lt + layout.PBRT_LIGHT_RGB, w1)
    mem.store_f32(lt + layout.PBRT_LIGHT_SCALE, 1.0 as f32)
    codec.write_vec3f(lt + layout.PBRT_LIGHT_POSITION_OR_DIRECTION, up)
    let swl: rec.SampledWavelengths = spectrum.swl_sample_visible(0.5 as f32)
    let u0: rec.Vec2f = rec.Vec2f { x: 0.25 as f32, y: 0.0 }
    let u: rec.Vec2f = vec.with_vec2f_1(u0, 0.75 as f32)
    let ok_le: i32 = bdpt.light_sample_le(lt, 0, u, u, 0.5 as f32, swl.lambda, les)
    p7_chk(ok_le == 1)
    let le_L: rec.F32x4 = codec.read_f32x4(les)
    let avg_le: f32 = spectrum.spec_avg(le_L)
    p7_chk(avg_le > 0.0 as f32)
    let le_pd: f32 = mem.load_f32(les + layout.LIGHT_LE_SAMPLE_DIRECTION_PDF)
    bdpt.light_pdf_le(lt, up, rec.zero_vec3f(), up, 0, pdf_pos, pdf_dir, rec.zero_vec2f())
    let pd_l: f32 = mem.load_f32(pdf_dir)
    let adpl: f32 = ffi.fabs_f32(le_pd - pd_l)
    p7_chk(adpl < 1e-5 as f32)
    // Radius 65 * 2^-21 separates Pi * (r * r) from (Pi * r) * r.
    let r_small = 65.0 as f32 / 2097152.0 as f32
    let pi = 3.141592653589793 as f32
    let disk_density = 1.0 as f32 / (pi * (r_small * r_small))
    mem.store_f32(lt + layout.PBRT_LIGHT_P0, r_small)
    mem.store_i32(lt + layout.PBRT_LIGHT_KIND, 4)
    p7_chk(bdpt.light_sample_le(lt, 0, u, u, 0.5, swl.lambda, les) != 0)
    p7_chk(mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF) == disk_density)
    bdpt.light_pdf_le(lt, up, rec.zero_vec3f(), up, 0, pdf_pos, pdf_dir, rec.zero_vec2f())
    p7_chk(mem.load_f32(pdf_pos) == disk_density)
    mem.store_i32(lt + layout.PBRT_LIGHT_KIND, 2)
    p7_chk(bdpt.light_sample_le(lt, 0, u, u, 0.5, swl.lambda, les) != 0)
    p7_chk(mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF) == disk_density)
    bdpt.light_pdf_le(lt, up, rec.zero_vec3f(), up, 0, pdf_pos, pdf_dir, rec.zero_vec2f())
    p7_chk(mem.load_f32(pdf_pos) == 1.0 as f32 / (pi * r_small * r_small))
    check_light_radius(lt, -80)
    check_light_radius(lt, 80)
    // A triangle of area four has the same position PDF on both sides.
    mem.store_i32(lt + layout.PBRT_LIGHT_KIND, 3)
    mem.store_f32(lt + layout.PBRT_LIGHT_P0, 4.0)
    let back = rec.Vec3f { x: 0.0, y: -1.0, z: 0.0 }
    let tangent = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let near_back = linalg_shims.vec3_normalize(rec.Vec3f { x: 1.0, y: -0.0009765625, z: 0.0 })
    let inv_pi = 1.0 as f32 / pi
    let half_pdf = inv_pi * 0.5 as f32
    check_area_emission_pdf(lt, 0, up, inv_pi)
    check_area_emission_pdf(lt, 0, tangent, 0.0)
    check_area_emission_pdf(lt, 0, near_back, 0.0)
    check_area_emission_pdf(lt, 0, back, 0.0)
    check_area_emission_pdf(lt, 1, up, half_pdf)
    check_area_emission_pdf(lt, 1, tangent, 0.0)
    check_area_emission_pdf(lt, 1, near_back, -near_back.y * half_pdf)
    check_area_emission_pdf(lt, 1, back, half_pdf)
    let inv: f32 = mlt.mlt_erf_inv(-0.7553954 as f32)
    p7_chk(inv == -0.82275724 as f32)
    mlt.mlt_sampler_init(ms, 42, 1, 0.01 as f32, 0.0 as f32, 3)
    mlt.mlt_sampler_start_stream(ms, 0)
    let v0_a: f32 = mlt.mlt_sampler_get_1d(ms)
    mlt.mlt_sampler_get_1d(ms)
    let b0: bool = v0_a >= 0.0 as f32
    let b1: bool = v0_a < 1.0 as f32
    p7_chk(b0)
    p7_chk(b1)
    mlt.mlt_sampler_start_iteration(ms)
    mlt.mlt_sampler_start_stream(ms, 0)
    let v1_a: f32 = mlt.mlt_sampler_get_1d(ms)
    let b2: bool = v1_a >= 0.0 as f32
    let b3: bool = v1_a < 1.0 as f32
    p7_chk(b2)
    p7_chk(b3)
    mlt.mlt_sampler_reject(ms)
    let xarr: usize = mem.load_usize(ms + layout.MLT_SAMPLER_X_PTR)
    let x0_rest: f32 = mem.load_f32(xarr)
    p7_chk(x0_rest == v0_a)
    mlt.mlt_sampler_free(ms)
    codec.write_pbrt_scene(scene_2, rec.zero_pbrt_scene())
    mem.store_usize(scene_2 + layout.PBRT_SCENE_MATERIALS, mats)
    mem.store_i32(scene_2 + layout.PBRT_SCENE_N_MATERIALS, 5)
    codec.write_bdptvertex(vertex, rec.zero_bdptvertex())
    codec.write_vec3f(vertex + layout.BDPT_VERTEX_POSITION_ERROR, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 0.125 as f32 })
    codec.write_vec3f(vertex + layout.BDPT_VERTEX_WO, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 })
    codec.write_vec3f(vertex + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 })
    mem.store_i32(vertex, 2)
    // A terminal force-diffuse vertex uses cached rho for connectibility.
    let vflags = scene_2 + layout.PBRT_SCENE_DISABLED_JITTER_MASK
    let vrho = vertex + layout.BDPT_VERTEX_TEXTURE_DIFFERENTIALS
    mem.store_i32(vflags, 8)
    p7_chk(!bdpt.vertex_is_connectible(scene_2, vertex, rec.zero_f32x4()))
    codec.write_f32x4(vrho, rec.F32x4 { x: 0.0, y: 0.5, z: 0.0, w: 0.0 })
    p7_chk(bdpt.vertex_is_connectible(scene_2, vertex, rec.zero_f32x4()))
    mem.store_i32(vflags, 0)
    codec.write_f32x4(vrho, rec.zero_f32x4())
    let vctx: rec.Vec3f = bdpt.bdpt_light_origin(scene_2, vertex, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let vshift: bool = vctx.z > 0.125 as f32
    mem.store_i32(vertex, 0)
    let vcam: rec.Vec3f = bdpt.bdpt_light_origin(scene_2, vertex, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    p7_chk(vshift && (vcam.z == 0.0 as f32))
    // The offset above lies above z=1/16 but the connection ends at z=0.
    // A valid sample toward -Z therefore sees the emitter's back face.
    mem.store_i32(vertex, 2)
    mem.store_i32(lt + layout.PBRT_LIGHT_KIND, 3)
    mem.store_i32(lt + layout.PBRT_LIGHT_FLAGS, 0)
    let fwd_n = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    let rev_n = rec.Vec3f { x: 0.0, y: 0.0, z: -1.0 }
    let li = rec.LightLiSample {
        radiance: rec.F32x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 },
        wi: rev_n,
        pdf: 0.5,
        point: rec.Vec3f { x: 0.0, y: 0.0, z: 0.0625 },
        is_delta: 0,
        valid: 1,
    }
    p7_chk(!bdpt.direct_sample_valid(lt, vertex, li, fwd_n))
    p7_chk(bdpt.direct_sample_valid(lt, vertex, li, rev_n))
    p7_chk(bdpt.direct_sample_valid(lt, vertex, li, up))
    mem.store_i32(lt + layout.PBRT_LIGHT_FLAGS, 1)
    p7_chk(bdpt.direct_sample_valid(lt, vertex, li, fwd_n))
    mem.store_i32(lt + layout.PBRT_LIGHT_FLAGS, 0)
    mem.store_i32(lt + layout.PBRT_LIGHT_KIND, 0)
    p7_chk(bdpt.direct_sample_valid(lt, vertex, li, fwd_n))
    p7_chk(!bdpt.direct_sample_valid(lt, vertex, rec.zero_light_li_sample(), fwd_n))
    let m1: usize = mats + layout.PBRT_MATERIAL_SIZE
    mem.store_i32(m1 + layout.PBRT_MATERIAL_KIND, 1)
    mem.store_f32(m1 + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.0005 as f32)
    let m2: usize = mats + 2 as usize * layout.PBRT_MATERIAL_SIZE
    mem.store_i32(m2 + layout.PBRT_MATERIAL_KIND, 2)
    mem.store_f32(m2 + layout.PBRT_MATERIAL_ROUGHNESS_U, 0.3 as f32)
    mem.store_f32(m2 + layout.PBRT_MATERIAL_ETA, 1.0 as f32)
    let m3: usize = mats + 3 as usize * layout.PBRT_MATERIAL_SIZE
    mem.store_i32(m3 + layout.PBRT_MATERIAL_KIND, 9)
    mem.store_i32(m3 + layout.PBRT_MATERIAL_TEXTURE0, 1)
    mem.store_i32(m3 + layout.PBRT_MATERIAL_TEXTURE1, 0)
    let m4: usize = mats + 4 as usize * layout.PBRT_MATERIAL_SIZE
    mem.store_i32(m4 + layout.PBRT_MATERIAL_KIND, 9)
    mem.store_i32(m4 + layout.PBRT_MATERIAL_TEXTURE0, 1)
    mem.store_i32(m4 + layout.PBRT_MATERIAL_TEXTURE1, 2)
    let dm1: i32 = bdpt.mat_is_delta(mats, 1)
    let dm2: i32 = bdpt.mat_is_delta(mats, 2)
    let dm3: i32 = bdpt.mat_is_delta(mats, 3)
    let dm4: i32 = bdpt.mat_is_delta(mats, 4)
    let cm1: bool = dm1 == 1
    let cm2: bool = dm2 == 1
    let cm3: bool = dm3 == 0
    let cm4: bool = dm4 == 1
    p7_chk(cm1)
    p7_chk(cm2)
    p7_chk(cm3)
    p7_chk(cm4)
    p7_end()
    ffi.lml_free(mats)
}

// Exercise both directions of camera sampling at the same raster location.
fn check_camera_support(cam: usize, film: usize, x: f32, y: f32, expected: bool) {
    let pos: usize = mem.stack(4, 4)
    let dir: usize = mem.stack(4, 4)
    let sample: usize = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let p0: rec.Vec2f = rec.Vec2f { x, y: 0.0 }
    let p: rec.Vec2f = vec.with_vec2f_1(p0, y)
    let r: rec.Ray = film_camera.camera_generate_ray(cam, p, rec.zero_vec2f(), 0.0 as f32)
    let o: rec.Vec3f = r.origin
    let d: rec.Vec3f = r.direction
    let w: f32 = bdpt.bdpt_camera_we(cam, film, 0.0, o, d, 0)
    bdpt.bdpt_camera_pdf_we(cam, film, 0.0, o, d, pos, dir)
    let pp: f32 = mem.load_f32(pos)
    let pd: f32 = mem.load_f32(dir)
    let ref: rec.Vec3f = linalg_shims.vec3_add(o, d)
    let valid: i32 = bdpt.bdpt_camera_sample_wi(cam, film, 0.0, ref, rec.zero_vec2f(), sample)
    let sw_ok: bool = valid == expected as i32
    let pp_ok: bool = pp == (if expected { 1.0 } else { 0.0 })
    let w_pos: bool = w > 0.0 as f32
    let w_ok: bool = if expected { w_pos } else { w == 0.0 as f32 }
    let pd_pos: bool = pd > 0.0 as f32
    let pd_ok: bool = if expected { pd_pos } else { pd == 0.0 as f32 }
    p7_chk(sw_ok)
    p7_chk(pp_ok)
    p7_chk(w_ok)
    p7_chk(pd_ok)
}

// MLTSampler in v4: seed=1, sequence=42, sigma=.01, three streams.
// The two columns are consecutive values from one stream. Small steps
// involve a logarithm; allow two ULPs, but require exact uniform samples.
fn p7_mlt_pair(ms: usize, stream: i32, a: i32, b: i32, tol: i32) {
    mlt.mlt_sampler_start_stream(ms, stream)
    let x: f32 = mlt.mlt_sampler_get_1d(ms)
    let y: f32 = mlt.mlt_sampler_get_1d(ms)
    let i: i32 = mem.f32_bits(x) as i32
    let j: i32 = mem.f32_bits(y) as i32
    let ia: i32 = i - a
    let jb: i32 = j - b
    let dx: i32 = ia + tol
    let dy: i32 = jb + tol
    let range: i32 = tol << 1
    let okx: bool = dx as u32 <= range as u32
    let oky: bool = dy as u32 <= range as u32
    p7_chk(okx)
    p7_chk(oky)
}

fn test_p7_mlt_streams() {
    let ms: usize = mem.stack(layout.MLT_SAMPLER_SIZE, 8)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let weights: usize = mem.stack(24, 4)
    let hdr_pmf: usize = mem.stack(12, 4)
    let aliases: usize = mem.stack(24, 4)
    p7_begin(mem.literal("phase7/mlt_streams_alias_and_parameters"))
    mlt.mlt_sampler_init(ms, 42, 1, 0.01 as f32, 0.0 as f32, 3)
    p7_mlt_pair(ms, 0, 1058559456, 1054483288, 0)
    p7_mlt_pair(ms, 1, 1060408320, 1021087749, 0)
    mlt.mlt_sampler_start_iteration(ms)
    p7_mlt_pair(ms, 0, 1058580654, 1054544909, 2)
    mlt.mlt_sampler_accept(ms)
    mlt.mlt_sampler_start_iteration(ms)
    p7_mlt_pair(ms, 1, 1060660766, 1021580083, 2)
    mlt.mlt_sampler_reject(ms)
    mlt.mlt_sampler_start_iteration(ms)
    p7_mlt_pair(ms, 1, 1060235070, 1024388825, 2)
    mlt.mlt_sampler_free(ms)
    mlt.mlt_sampler_init(ms, 42, 1, 0.01 as f32, 1.0 as f32, 3)
    p7_mlt_pair(ms, 0, 1058559456, 1054483288, 0)
    p7_mlt_pair(ms, 1, 1060408320, 1021087749, 0)
    mlt.mlt_sampler_start_iteration(ms)
    p7_mlt_pair(ms, 0, 1057808025, 1058186889, 0)
    mlt.mlt_sampler_accept(ms)
    mlt.mlt_sampler_start_iteration(ms)
    p7_mlt_pair(ms, 1, 1057398319, 1047410688, 0)
    mlt.mlt_sampler_reject(ms)
    mlt.mlt_sampler_start_iteration(ms)
    p7_mlt_pair(ms, 1, 1060896784, 1063199902, 0)
    mlt.mlt_sampler_free(ms)
    mlt.mlt_sampler_init(ms, 42, 1, 0.01 as f32, 1.0 as f32, 3)
    mem.store_i32(ms + layout.MLT_SAMPLER_SAMPLE_IDX, 349526)
    let deep: f32 = mlt.mlt_sampler_get_1d(ms)
    p7_chk(mem.f32_bits(deep) as i32 == 1058559456)
    mlt.mlt_sampler_free(ms)
    codec.write_f32_array3(weights, rec.F32Array3 { item0: 1.7014118e38 as f32, item1: 8.507059e37 as f32, item2: 8.507059e37 as f32 })
    let hdr_ok: bool = sampling.alias_build(weights, aliases, 3, 3.402823669209385e38, hdr_pmf)
    p7_chk(hdr_ok)
    if hdr_ok {
        var hdr_i: i32 = 0
        loop {
            let hdr_p: f32 = mem.load_f32(hdr_pmf + hdr_i as usize * 4)
            p7_chk(hdr_p == 0.0 as f32)
            let hdr_sel: i32 = sampling.alias_sample(weights, aliases, 3, (hdr_i as u32 as f32 + 0.5 as f32) / 3.0 as f32, 0)
            p7_chk(hdr_sel == hdr_i)
            let hdr_next: i32 = hdr_i + 1
            if !(hdr_next as u32 < 3 as u32) {
                break
            }
            hdr_i = hdr_next
        }
    }
    codec.write_f32_array6(weights, rec.F32Array6 { item0: 0.0 as f32, item1: 1.0 as f32, item2: 5.0 as f32, item3: 2.0 as f32, item4: 0.0 as f32, item5: 8.0 as f32 })
    let init: bool = sampling.alias_build(weights, aliases, 6, 16.0, 0)
    p7_chk(init)
    if init {
        var i: i32 = 0
        loop {
            let sel: i32 = sampling.alias_sample(weights, aliases, 6, (i as u32 as f32 + 0.5 as f32) / 24.0 as f32, 0)
            let b: u8 = mem.load_u8(fixtures.p7_alias_expected() + i as usize)
            p7_chk(sel == b as i32)
            let next: i32 = i + 1
            if !(next as u32 < 24 as u32) {
                break
            }
            i = next
        }
    }
    scene.scene_init(sc)
    let np: usize = sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED
    let lp: usize = sc + layout.PBRT_SCENE_LARGE_STEP_PROBABILITY
    let n0: i32 = mem.load_i32(np)
    let l0: f32 = mem.load_f32(lp)
    let default_n: bool = n0 == 1000
    let default_l: bool = l0 == 0.3 as f32
    p7_chk(default_n)
    p7_chk(default_l)
    // v4 promotes .01f and .3f. Explicit parameters keep full precision.
    let defaults = mem.literal("pbrt_minst_test_mlt_options.pbrt")
    scene_files.write_text(defaults, mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nIntegrator \"mlt\"\nWorldBegin\n"))
    p7_chk(parser.parse_scene_file(defaults, sc) != 0)
    let sp = sc + layout.PBRT_SCENE_EXTRA_FLOAT
    p7_chk(mem.load_f32(sp) == 0.01 as f32)
    p7_chk(mem.load_f32(lp) == 0.3 as f32)
    scene.scene_free(sc)
    scene.scene_init(sc)
    scene_files.write_text(mem.literal("pbrt_minst_test_mlt_options.pbrt"), mem.literal("Integrator \"mlt\" \"float sigma\" 0.01 \"integer chains\" 7 \"integer bootstrapsamples\" 91 \"float largestepprobability\" 0.125 \"integer mutationsperpixel\" 17\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"perspective\"\nWorldBegin\nLightSource \"infinite\"\n"))
    let parsed: i32 = parser.parse_scene_file(mem.literal("pbrt_minst_test_mlt_options.pbrt"), sc)
    ffi.lml_fs_remove(mem.literal("pbrt_minst_test_mlt_options.pbrt"))
    p7_chk(parsed != 0)
    let n: i32 = mem.load_i32(np)
    let l: f32 = mem.load_f32(lp)
    p7_chk(mem.load_f32(sp) == 0.01)
    let n_ok: bool = n == 7
    let l_ok: bool = l == 0.125 as f32
    p7_chk(n_ok)
    p7_chk(l_ok)
    scene.scene_free(sc)
    p7_end()
}

fn check_reverse(cam: usize, film: usize, ref: rec.Vec3f, position: f32, direction: f32, weight: f32, pdf: f32, x: f32, y: f32) {
    let sample = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let pos = mem.stack(4, 4)
    let dir = mem.stack(4, 4)
    let is_valid = bdpt.bdpt_camera_sample_wi(cam, film, 0.0, ref, rec.Vec2f { x: 0.75, y: 0.5 }, sample)
    p7_chk((is_valid != 0) == (weight > 0.0))
    if is_valid == 0 {
        return
    }
    let lens = codec.read_vec3f(sample + layout.BDPT_CAMERA_WI_SAMPLE_LENS)
    let d = linalg_shims.vec3_neg(codec.read_vec3f(sample + layout.BDPT_CAMERA_WI_SAMPLE_WI))
    let raster = codec.read_vec2f(sample + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
    let we = bdpt.bdpt_camera_we(cam, film, 0.0, lens, d, 0)
    bdpt.bdpt_camera_pdf_we(cam, film, 0.0, lens, d, pos, dir)
    let eps: f32 = 0.00001
    p7_chk(rel_close(we, weight, eps))
    p7_chk(rel_close(mem.load_f32(pos), position, eps))
    p7_chk(rel_close(mem.load_f32(dir), direction, eps))
    p7_chk(rel_close(mem.load_f32(sample + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT), weight, eps))
    p7_chk(rel_close(mem.load_f32(sample + layout.BDPT_CAMERA_WI_SAMPLE_PDF), pdf, eps))
    p7_chk(rel_close(mem.load_f32(sample + layout.BDPT_CAMERA_WI_SAMPLE_DIRECTION_PDF), direction, eps))
    if x >= 0.0 {
        p7_chk(rel_close(raster.x, x, eps))
        p7_chk(rel_close(raster.y, y, eps))
    }
}

// Direct CPU v4 samples of the moving LookAt pair in the camera parity scenes.
fn check_trajectory(mode: i32, time: f32, direction: f32, translation: f32) {
    let path = mem.literal("build/p7_trajectory.pbrt")
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let scratch = mem.stack(layout.TRANSFORM_SIZE, 32)
    scene.scene_init(sc)
    scene_files.write_text(path, mem.literal("Film \"rgb\" \"integer xresolution\" 32 \"integer yresolution\" 24\nTransformTimes 1 3\nActiveTransform StartTime\nLookAt 0 1.6 -5 0 0.95 0.5 0 1 0\nActiveTransform EndTime\nLookAt -1 2.1 -4.3 0.1 0.95 0.6 0 1 0\nActiveTransform All\nCamera \"perspective\" \"float fov\" 36 \"float shutteropen\" 1.2 \"float shutterclose\" 2.75\nWorldBegin\n"))
    let parsed = parser.parse_scene_in_space(path, sc, mode) != 0
    ffi.lml_fs_remove(path)
    p7_chk(parsed)
    if parsed {
        let frame = animated.transform_at(sc + layout.PBRT_SCENE_CAMERA, time, scratch)
        p7_chk(mem.load_f32(frame + 8) == direction)
        p7_chk(mem.load_f32(frame + layout.TRANSFORM_INVERSE + 12) == translation)
    }
    scene.scene_free(sc)
}

fn test_p7_trajectory() {
    p7_begin(mem.literal("phase7/camera_trajectory"))
    check_trajectory(0, 2.0, 0.10807252675294876, 1.770547042312387e-10)
    check_trajectory(1, 2.0, 0.10807252675294876, -0.009933593682944775)
    check_trajectory(2, 2.75, 0.08123824000358582, 0.41867417097091675)
    p7_end()
}

fn test_p7_mis_order() {
    p7_begin(mem.literal("phase7/path_mis_order"))
    let third = 1.0 as f32 / 3.0 as f32
    let seven = vec.with_f32x4_0(rec.zero_f32x4(), 7.0)
    let nine = vec.with_f32x4_0(rec.zero_f32x4(), 9.0)
    let f = vec.with_f32x4_0(rec.zero_f32x4(), 0.375)
    let one = vec.with_f32x4_0(rec.zero_f32x4(), 1.0)
    let beta = vec.with_f32x4_0(rec.zero_f32x4(), third)
    let beta2 = vec.with_f32x4_0(rec.zero_f32x4(), 0.75)
    p7_chk(path.mis_direct(0.875, nine, f, 3.0).x == 0.984375)
    p7_chk(path.mis_direct(1.0, seven, one, 3.0).x == 7.0 as f32 / 3.0 as f32)
    p7_chk(path.mis_emission(beta, 0.75, seven).x == 1.75)
    p7_chk(path.mis_emission(beta2, third, seven).x == 1.75)
    // Forward throughput gives the float below 11.5 in both precisions.
    let steps = mem.stack(64, 32)
    let pdf = 0.07957747 as f32
    codec.write_f32x4(steps, vec.with_f32x4_0(rec.zero_f32x4(), 0.125))
    codec.write_f32x4(steps + 16, vec.with_f32x4_0(rec.zero_f32x4(), 13.0 * pdf))
    codec.write_f32x4(steps + 32, f)
    codec.write_f32x4(steps + 48, vec.with_f32x4_0(rec.zero_f32x4(), 0.5 * pdf))
    p7_chk(ao_simple.random_walk_unwind(steps, 0, one).x == 1.0)
    p7_chk(ao_simple.random_walk_unwind(steps, 2, one).x == 11.5)
    // Only lane zero is nonzero. Its weighted contribution is 7 * ((1/3) * 0.75).
    p7_chk(volpath.volpath_mis_density(seven, seven, beta, 0.75, 1.0, true) == 0.4375)
    p7_chk(volpath.volpath_mis_density(rec.zero_f32x4(), seven, beta, 1.0, 0.75, false) == 0.4375)
    p7_chk(volpath.volpath_mis_density(seven, seven, beta, 0.75, 0.75, false) == 0.875)
    p7_end()
}

// Dividing each column separately would erase the second row.
fn test_p7_balance() {
    p7_begin(mem.literal("phase7/extreme_affine_inverse"))
    let matrix = mem.stack(layout.SQUARE_MATRIX4_SIZE, 32)
    let large = ffi.lml_ldexpf(1.0, 100)
    let small = 1.0 as f32 / large
    linalg_shims.mat4_identity(matrix)
    mem.store_f32(matrix + 0, large)
    mem.store_f32(matrix + 4, large)
    mem.store_f32(matrix + 12, large)
    mem.store_f32(matrix + 16, small)
    mem.store_f32(matrix + 20, -small)
    mem.store_f32(matrix + 28, small)
    mem.store_f32(matrix + 40, large)
    mem.store_f32(matrix + 44, 2.0)
    p7_chk(linalg_shims.mat4_invert(matrix, matrix) != 0)
    p7_chk(mem.load_f32(matrix + 0) == small / 2.0)
    p7_chk(mem.load_f32(matrix + 4) == large / 2.0)
    p7_chk(mem.load_f32(matrix + 12) == -1.0)
    p7_chk(mem.load_f32(matrix + 16) == small / 2.0)
    p7_chk(mem.load_f32(matrix + 20) == -large / 2.0)
    p7_chk(mem.load_f32(matrix + 28) == 0.0)
    p7_chk(mem.load_f32(matrix + 40) == small)
    p7_chk(mem.load_f32(matrix + 44) == -2.0 * small)
    mem.fill(matrix + 32, 0, 16)
    p7_chk(linalg_shims.mat4_invert(matrix, matrix) == 0)
    p7_end()
}

fn edge_counts(text: usize, triangles: i32, vertices: i32) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let path = mem.literal("build/p7_edge.pbrt")
    scene.scene_init(sc)
    let loaded = scene_files.write_text(path, text) != 0 && parser.parse_scene_file(path, sc) != 0
    ffi.lml_fs_remove(path)
    let ready = loaded && mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES) == 1
    p7_chk(ready)
    if ready {
        let mesh = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let count = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
        p7_chk(count == triangles)
        p7_chk(mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_VERTS) == vertices)
        // Every descendant of the displaced PLY triangle inherits face 17.
        var i: i32 = 0
        while i < count {
            p7_chk(shapes_ext.tri_face_index(mesh, i) == 17)
            i = i + 1
        }
    }
    scene.scene_free(sc)
}

fn check_ply_input(text: usize, expected: bool) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let path = mem.literal("build/p7_source.pbrt")
    scene.scene_init(sc)
    p7_chk(scene_files.write_text(path, text) != 0)
    p7_chk((parser.parse_scene_file(path, sc) != 0) == expected)
    scene.scene_free(sc)
    ffi.lml_fs_remove(path)
}

fn test_p7_ply_input_errors() {
    p7_begin(mem.literal("phase7/ply_input_errors"))
    let child = mem.literal("build/p7_child.pbrt")
    let input = mem.literal("build/p7_input.ply")
    let pair = mem.literal("WorldBegin\nInclude \"p7_child.pbrt\"\nShape \"plymesh\" \"string filename\" \"p7_input.ply\"\n")
    let area = mem.literal("WorldBegin\nAreaLightSource \"diffuse\"\nInclude \"p7_child.pbrt\"\n")
    p7_chk(scene_files.write_text(child, mem.literal("# Included geometry\n  Shape \"plymesh\" \"string filename\" \"p7_input.ply\"\n")) != 0)
    check_ply_input(mem.literal("WorldBegin\nShape \"plymesh\"\n"), false)
    check_ply_input(mem.literal("WorldBegin\nShape \"plymesh\" \"string filename\" \"p7_absent.ply\"\n"), false)
    // No input faces and no supported faces must both fail, including on retry.
    let empty = mem.literal("ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nelement face 0\nproperty list uchar int vertex_indices\nend_header\n0 0 2\n1 0 2\n0 1 2\n")
    p7_chk(scene_files.write_text(input, empty) != 0)
    check_ply_input(pair, false)
    check_ply_input(area, false)
    let pentagon = mem.literal("ply\nformat ascii 1.0\nelement vertex 5\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty float u\nproperty float v\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 2 0 0 1 0 0\n1 0 2 0 0 1 1 0\n1 1 2 0 0 1 1 1\n0 1 2 0 0 1 0 1\n0.5 1.5 2 0 0 1 0.5 1.5\n5 0 1 2 4 3\n")
    p7_chk(scene_files.write_text(input, pentagon) != 0)
    let disp = mem.literal("WorldBegin\nTexture \"flat\" \"float\" \"constant\"\nShape \"plymesh\" \"string filename\" \"p7_input.ply\" \"texture displacement\" \"flat\"\n")
    let area_disp = mem.literal("WorldBegin\nTexture \"flat\" \"float\" \"constant\"\nAreaLightSource \"diffuse\"\nShape \"plymesh\" \"string filename\" \"p7_input.ply\" \"texture displacement\" \"flat\"\n")
    check_ply_input(pair, false)
    check_ply_input(area, false)
    check_ply_input(disp, false)
    check_ply_input(area_disp, false)
    // A quad-only mesh succeeds without producing any triangle buffers.
    let quad = mem.literal("ply\nformat ascii 1.0\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 2\n1 0 2\n0 1 2\n1 1 2\n4 0 1 3 2\n")
    p7_chk(scene_files.write_text(input, quad) != 0)
    check_ply_input(pair, true)
    check_ply_input(area, true)
    // Truncate just the face. Both deferred and immediate reads must fail.
    let short = mem.literal("ply\nformat ascii 1.0\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\nelement face 1\nproperty list uchar int vertex_indices\nend_header\n0 0 2\n1 0 2\n0 1 2\n1 1 2\n4 0 1\n")
    p7_chk(scene_files.write_text(input, short) != 0)
    check_ply_input(pair, false)
    check_ply_input(area, false)
    check_ply_input(disp, false)
    check_ply_input(area_disp, false)
    ffi.lml_fs_remove(input)
    ffi.lml_fs_remove(child)
    p7_end()
}

// The pentagon (77) must never displace either retained face ID. Untagged
// mixed meshes use the triangle-only fallback during displacement.
fn test_p7_ply_supported_faces() {
    p7_begin(mem.literal("phase7/ply_supported_faces"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    scene.scene_init(sc)
    let parsed = parser.parse_scene_file(mem.literal("tests/data/ply-face-filter.pbrt"), sc)
    let nm = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
    let ns = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
    let nl = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    let ready = parsed != 0 && nm == 4 && ns == 2 && nl == 5
    p7_chk(ready)
    if ready {
        let patches = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
        p7_chk(mem.load_i32(patches + layout.PBRT_SHAPE_P0) == 42)
        p7_chk(mem.load_i32(patches + layout.PBRT_SHAPE_SIZE + layout.PBRT_SHAPE_P0) == 42)
        let meshes = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        var i: i32 = 0
        while i < 4 {
            let mesh = meshes + i as usize * layout.PBRT_TRI_MESH_SIZE
            let nt = mem.load_i32(mesh + layout.PBRT_TRI_MESH_N_TRIS)
            let displaced = (i & 1) != 0
            let expected: i32 = if displaced { 3 } else { 1 }
            p7_chk(nt == expected)
            if nt == expected {
                let tri: i32 = if i == 1 { 0 } else { 9 }
                p7_chk(shapes_ext.tri_face_index(mesh, 0) == tri)
                if displaced {
                    let quad: i32 = if i == 1 { 0 } else { 42 }
                    p7_chk(shapes_ext.tri_face_index(mesh, 1) == quad)
                    p7_chk(shapes_ext.tri_face_index(mesh, 2) == quad)
                }
            }
            i = i + 1
        }
    }
    scene.scene_free(sc)
    p7_end()
}

fn test_p7_ply_edges() {
    p7_begin(mem.literal("phase7/ply_extreme_edges"))
    let path = mem.literal("build/p7_edge.ply")
    let ply = mem.literal("ply\nformat ascii 1.0\nelement vertex 3\nproperty float x\nproperty float y\nproperty float z\nproperty float nx\nproperty float ny\nproperty float nz\nproperty float u\nproperty float v\nelement face 1\nproperty list uchar int vertex_indices\nproperty int face_indices\nend_header\n0 0 0 0 0 1 0 0\n1 0 0 0 0 1 1 0\n0 1 0 0 0 1 0 1\n3 0 1 2 17\n")
    p7_chk(scene_files.write_text(path, ply) != 0)
    edge_counts(mem.literal("Option \"displacementedgescale\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nTexture \"flat\" \"float\" \"constant\" \"float value\" 0\nScale 1 1 1\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" 1\n"), 4, 6)
    edge_counts(mem.literal("Option \"displacementedgescale\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nTexture \"flat\" \"float\" \"constant\" \"float value\" 0\nScale 1e+024 1e+024 1e+024\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" 1e+024\n"), 4, 6)
    edge_counts(mem.literal("Option \"displacementedgescale\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nTexture \"flat\" \"float\" \"constant\" \"float value\" 0\nScale 1e-024 1e-024 1e-024\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" 1e-024\n"), 4, 6)
    edge_counts(mem.literal("Option \"displacementedgescale\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nTexture \"flat\" \"float\" \"constant\" \"float value\" 0\nScale 1e+024 1e+024 1e+024\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" 2e+024\n"), 1, 3)
    edge_counts(mem.literal("Option \"displacementedgescale\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nTexture \"flat\" \"float\" \"constant\" \"float value\" 0\nTranslate 8388608.00000000 0 0\nScale 1 1e-9 1\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" 1\n"), 1, 3)
    edge_counts(mem.literal("Option \"displacementedgescale\" 1\nFilm \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nWorldBegin\nTexture \"flat\" \"float\" \"constant\" \"float value\" 0\nScale 1.01e18 2e16 1\nShape \"plymesh\" \"string filename\" \"p7_edge.ply\" \"texture displacement\" \"flat\" \"float edgelength\" 1.0101979546543718e18\n"), 1, 3)
    ffi.lml_fs_remove(path)
    p7_end()
}

// Both the area and its inverse fit even when squaring the cross
// product would underflow or overflow in the native precision.
fn check_emitter(text: usize, exponent: i32) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let les = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let file = mem.literal("build/p7_emitter.pbrt")
    scene.scene_init(sc)
    scene_files.write_text(file, text)
    let parsed = parser.parse_scene_file(file, sc) != 0
    ffi.lml_fs_remove(file)
    let ready = parsed && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 1
    p7_chk(ready)
    if ready {
        let lt = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let meshes = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let expected = ffi.lml_ldexpf(2.0, exponent)
        p7_chk(mem.load_f32(lt + layout.PBRT_LIGHT_P0) == expected)
        let u = rec.Vec2f { x: 0.25, y: 0.75 }
        let v = rec.Vec2f { x: 0.125, y: 0.75 }
        let swl = spectrum.swl_sample_visible(0.5)
        let sampled = bdpt.light_sample_le(lt, meshes, u, v, 0.5, swl.lambda, les) != 0
        p7_chk(sampled)
        if sampled {
            p7_chk(mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF) == 1.0 as f32 / expected)
        }
        if exponent < 0 {
            // The Jacobian rounds differently from distance squared / area.
            let receiver = rec.Vec3f { x: 0.0, y: 0.0, z: -221.0 }
            let position = rec.Vec3f { x: 0.0, y: 0.0, z: 2.0 }
            let normal = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
            let jacobian = 1.0 as f32 / 49729.0
            let reference = (1.0 as f32 / expected) / jacobian
            let center = rec.Vec2f { x: 0.5, y: 0.5 }
            let li = lights.path_sample_li(lt, meshes, receiver, rec.zero_vec3f(), center, 0.5, swl.lambda)
            p7_chk(li.pdf == reference)
            let area_pdf = lights.path_area_pdf(lt, meshes, 0, receiver, rec.zero_vec3f(), position, normal, normal, rec.zero_vec2f())
            p7_chk(area_pdf == reference)
        }
        let p = rec.Vec2f { x: 1.5, y: 0.5 }
        let ray = film_camera.camera_generate_ray(sc + layout.PBRT_SCENE_CAMERA, p, rec.zero_vec2f(), 0.5)
        let found = bvh.bvh_intersect(sc + layout.PBRT_SCENE_BVH, ray.origin, ray.direction, 8.0, si) != 0
        p7_chk(found)
        if found {
            p7_chk(mem.load_i32(si + layout.SURFACE_INTERACTION_LIGHT) == 0)
            let n = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
            let wo = codec.read_vec3f(si + layout.SURFACE_INTERACTION_WO)
            let uv = codec.read_vec2f(si + layout.SURFACE_INTERACTION_UV)
            let avg = spectrum.spec_avg(lights.light_area_l(lt, n, uv, wo, swl.lambda))
            p7_chk(avg > 0.0 && avg < 10.0)
        }
    }
    scene.scene_free(sc)
}

// In each pair v4 rejects the near hit. Only the first ray accepts the back.
fn check_alpha_ray(tree: usize, y: f32, expected: f32) {
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let ro = rec.Vec3f { x: -3.0, y, z: 0.0 }
    let rd = rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 }
    let hit = bvh.bvh_intersect(tree, ro, rd, 6.0, si) != 0
    let any = bvh.bvh_intersect_p(tree, ro, rd, 6.0) != 0
    p7_chk(bvh.bvh_intersect_p(tree, ro, rd, 3.0) == 0)
    p7_chk(hit == (expected > 0.0))
    p7_chk(any == (expected > 0.0))
    if hit {
        p7_chk(mem.load_f32(si + layout.SURFACE_INTERACTION_T) == expected)
    }
}

fn check_alpha_shape(source: usize, ok_y: f32, no_y: f32, rear: f32) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let path = mem.literal("build/p7_alpha.pbrt")
    scene.scene_init(sc)
    scene_files.write_text(path, source)
    let parsed = parser.parse_scene_file(path, sc) != 0
    ffi.lml_fs_remove(path)
    let ready = parsed && scene.scene_finalize(sc) != 0
    p7_chk(ready)
    if ready {
        check_alpha_ray(sc + layout.PBRT_SCENE_BVH, ok_y, rear)
        check_alpha_ray(sc + layout.PBRT_SCENE_BVH, no_y, 0.0)
    }
    scene.scene_free(sc)
}

fn test_p7_alpha_quadric() {
    p7_begin(mem.literal("phase7/quadric_alpha"))
    check_alpha_shape(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nShape \"sphere\" \"float radius\" 1 \"float zmin\" -1 \"float zmax\" 1 \"float alpha\" 0.5\n"), 0.10546875, -0.1328125, 3.99442195892334)
    check_alpha_shape(mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nWorldBegin\nShape \"cylinder\" \"float radius\" 1 \"float zmin\" -1 \"float zmax\" 1 \"float alpha\" 0.5\n"), -0.40625, -0.05859375, 3.9137611389160156)
    p7_end()
}

fn test_p7_emitter() {
    p7_begin(mem.literal("phase7/emitter_extreme_area"))
    check_emitter(mem.literal("Film \"rgb\" \"integer xresolution\" 3 \"integer yresolution\" 1\nPixelFilter \"box\"\nCamera \"orthographic\" \"float screenwindow\" [-3 3 -1 1]\nIntegrator \"path\" \"integer maxdepth\" 0\nWorldBegin\nAreaLightSource \"diffuse\" \"bool twosided\" true \"rgb L\" [1 1 1]\nShape \"trianglemesh\" \"integer indices\" [0 1 2] \"point3 P\" [-9.09494701772928238e-13 -9.09494701772928238e-13 2 9.09494701772928238e-13 -9.09494701772928238e-13 2 0 9.09494701772928238e-13 2]\n"), -80)
    check_emitter(mem.literal("Film \"rgb\" \"integer xresolution\" 3 \"integer yresolution\" 1\nPixelFilter \"box\"\nCamera \"orthographic\" \"float screenwindow\" [-3 3 -1 1]\nIntegrator \"path\" \"integer maxdepth\" 0\nWorldBegin\nAreaLightSource \"diffuse\" \"bool twosided\" true \"rgb L\" [1 1 1]\nShape \"trianglemesh\" \"integer indices\" [2 1 0] \"point3 P\" [-1.09951162777600000e+12 -1.09951162777600000e+12 2 1.09951162777600000e+12 -1.09951162777600000e+12 2 0 1.09951162777600000e+12 2]\n"), 80)
    p7_end()
}

// Test the camera-only (s=0,t=2) strategy. The ray hash admits each
// intersection, but v4's position hash rejects half of these emitters.
fn check_masked_hit(text: usize, origin: rec.Vec3f, dz: f32, z: f32, emits: bool) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let file = mem.literal("build/p7_masked_hit.pbrt")
    scene.scene_init(sc)
    let loaded = scene_files.write_text(file, text) != 0 && parser.parse_scene_file(file, sc) != 0
    ffi.lml_fs_remove(file)
    let ready = loaded && scene.scene_finalize(sc) != 0
    p7_chk(ready)
    if ready {
        let path = mem.stack(416, 32) // 2 * BDPT_VERTEX_SIZE
        mem.fill(path, 0, 2 * layout.BDPT_VERTEX_SIZE)
        let packet = mem.stack(layout.SAMPLED_WAVELENGTHS_SIZE, 32)
        let swl = spectrum.swl_sample_visible(0.5)
        codec.write_sampled_wavelengths(packet, swl)
        let dims = mem.stack(4, 4)
        let splat = mem.stack(4, 4)
        mem.store_i32(dims, 0)
        let get1 = mem.function(portal_center_1d)
        let get2 = mem.function(portal_center_2d)
        let ray = rec.Ray { origin, direction: rec.Vec3f { x: 0.0, y: 0.0, z: dz }, time: 0.0, medium: -1 }
        let md = mem.stack(layout.PBRT_CAM_MIN_DIFF_SIZE, 8)
        film_camera.camera_find_min_diffs(sc + layout.PBRT_SCENE_CAMERA, md)
        let count = bdpt.bdpt_gen_camera_subpath_cached(sc, ray, packet, dims, get1, get2, 2, path, md, 1.0, 0, 1.0)
        p7_chk(count == 2)
        if count == 2 {
            let surface = path + layout.BDPT_VERTEX_SIZE
            p7_chk(mem.load_i32(surface + layout.BDPT_VERTEX_KIND) == 2)
            p7_chk(mem.load_i32(surface + layout.BDPT_VERTEX_LIGHT_ID) == 0)
            p7_chk(codec.read_vec3f(surface + layout.BDPT_VERTEX_POSITION).z == z)
            let ls = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
            let L = bdpt.bdpt_connect_ex(sc, ls, swl.lambda, 0, path, 0, 2, dims, get1, get2, 0, splat, 0)
            let avg = spectrum.spec_avg(L)
            p7_chk(if emits { avg > 0.0 } else { avg == 0.0 })
        }
    }
    scene.scene_free(sc)
}

fn test_p7_masked_hit() {
    p7_begin(mem.literal("phase7/bdpt_masked_hit"))
    let near = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nCamera \"orthographic\"\nWorldBegin\nTranslate 0.25 0.125 0\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1] \"bool twosided\" true\nShape \"disk\" \"float radius\" 0.5 \"float height\" 0.875 \"float alpha\" 0.5\n")
    let far = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nCamera \"orthographic\"\nWorldBegin\nTranslate 0.25 0.125 0\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1] \"bool twosided\" true\nShape \"disk\" \"float radius\" 0.5 \"float height\" 2.25 \"float alpha\" 0.5\n")
    let tri = mem.literal("Film \"rgb\" \"integer xresolution\" 1 \"integer yresolution\" 1\nCamera \"orthographic\"\nWorldBegin\nAreaLightSource \"diffuse\" \"rgb L\" [1 1 1]\nShape \"trianglemesh\" \"point3 P\" [0 0 2  2 0 2  0 2 2] \"float alpha\" 0.5\n")
    check_masked_hit(near, rec.zero_vec3f(), 1.0, 0.875, true)
    check_masked_hit(far, rec.zero_vec3f(), 1.0, 2.25, false)
    check_masked_hit(tri, rec.Vec3f { x: 0.375, y: 1.25, z: 2.34375 }, -1.0, 2.0, true)
    check_masked_hit(tri, rec.Vec3f { x: 1.25, y: 0.25, z: 2.34375 }, -1.0, 2.0, false)
    p7_end()
}

fn test_p7_alpha_emitters() {
    p7_begin(mem.literal("phase7/alpha_emitter_class"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let one = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let les = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    scene.scene_init(sc)
    let parsed = parser.parse_scene_file(mem.literal("tests/data/alpha-emitter.pbrt"), sc) != 0
    let ready = parsed && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) == 10
    p7_chk(ready)
    if ready {
        mem.fill(one, 0, layout.PBRT_SCENE_SIZE)
        mem.store_i32(one + layout.PBRT_SCENE_N_LIGHTS, 1)
        let base = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let meshes = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let u = rec.Vec2f { x: 0.25, y: 0.75 }
        let swl = spectrum.swl_sample_visible(0.5)
        var i: i32 = 0
        while i < 10 {
            let light = base + i as usize * layout.PBRT_LIGHT_SIZE
            let receiver = linalg_shims.vec3_make(i as f32 * 3.0 + 0.25, 0.0, 0.0)
            let ray = linalg_shims.vec3_make(0.0, 0.0, 1.0)
            // Exact zero constants emit without a visible surface. Negative
            // and nonconstant zero masks hide both the light and the disk.
            let invisible = i < 4
            let visible = i == 9
            let emits = invisible || visible
            mem.store_usize(one + layout.PBRT_SCENE_LIGHTS, light)
            p7_chk((lights.light_is_delta(light) != 0) == invisible)
            p7_chk(simplevol.supported_lights(one) == !invisible)
            p7_chk((bvh.bvh_intersect_p(sc + layout.PBRT_SCENE_BVH, receiver, ray, 4.0) != 0) == visible)
            let li = lights.path_sample_li(light, meshes, receiver, rec.zero_vec3f(), u, 0.5, swl.lambda)
            p7_chk((li.valid != 0) == emits)
            p7_chk((li.is_delta != 0) == invisible)
            p7_chk((li.pdf > 0.0 && li.radiance.x > 0.0) == emits)
            p7_chk((bdpt.light_sample_le(light, meshes, u, u, 0.5, swl.lambda, les) != 0) == emits)
            i = i + 1
        }
    }
    scene.scene_free(sc)
    p7_end()
}

fn test_p7_hidden() {
    p7_begin(mem.literal("phase7/invisible_area_light"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let les = mem.stack(layout.LIGHT_LE_SAMPLE_SIZE, 32)
    let path = mem.literal("build/p7_hidden.pbrt")
    scene.scene_init(sc)
    scene_files.write_text(path, mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nCamera \"orthographic\"\nIntegrator \"lightpath\" \"integer maxdepth\" 0\nWorldBegin\nAreaLightSource \"diffuse\" \"bool twosided\" true \"rgb L\" [1 1 1]\nShape \"trianglemesh\" \"point3 P\" [-1 -1 1.75 1 -1 1.75 1 1 1.75 -1 1 1.75] \"integer indices\" [0 2 1 0 3 2] \"float alpha\" 0\n"))
    let parsed = parser.parse_scene_file(path, sc) != 0
    ffi.lml_fs_remove(path)
    let ready = parsed && scene.scene_finalize(sc) != 0 && mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS) > 0
    p7_chk(ready)
    if ready {
        let lt = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
        let meshes = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
        let u = rec.Vec2f { x: 0.25, y: 0.75 }
        let swl = spectrum.swl_sample_visible(0.5)
        // Invisible at t=1 but still able to illuminate the next vertex.
        p7_chk(lights.light_is_delta(lt) != 0)
        p7_chk(bdpt.light_sample_le(lt, meshes, u, u, 0.5, swl.lambda, les) != 0)
        p7_chk(mem.load_f32(les + layout.LIGHT_LE_SAMPLE_POSITION_PDF) > 0.0)
        mem.store_i32(lt + layout.PBRT_LIGHT_FLAGS, 1)
        p7_chk(lights.light_is_delta(lt) == 0)
    }
    scene.scene_free(sc)
    p7_end()
}

fn test_p7_gbuffer() {
    p7_begin(mem.literal("phase7/gbuffer_inverse_cancellation"))
    let camera = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let film = mem.stack(layout.PBRT_FILM_SIZE, 32)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let visible = mem.stack(layout.VISIBLE_SIZE, 32)
    mem.fill(camera, 0, layout.PBRT_CAMERA_SIZE)
    mem.fill(film, 0, layout.PBRT_FILM_SIZE)
    mem.fill(si, 0, layout.SURFACE_INTERACTION_SIZE)
    let xf = camera + layout.PBRT_CAMERA_RENDER_FROM_CAMERA
    linalg_shims.xform_identity(xf)
    // #324 Inverse application groups z with translation, losing the
    // unit offset before cancellation. Forward application would yield 1.
    let row = layout.SQUARE_MATRIX4_SIZE / 4
    codec.write_f32x4(xf + row, rec.F32x4 { x: 0.0, y: 1.0, z: -1.0, w: -1.0 })
    codec.write_f32x4(xf + layout.TRANSFORM_INVERSE + row, rec.F32x4 { x: 0.0, y: 1.0, z: 1.0, w: 1.0 })
    let far: f32 = 9007199254740992.0
    codec.write_vec3f(si, rec.Vec3f { x: 0.0, y: -far, z: far })
    gbuffer.visible_capture(visible, film, camera, 0.0, si, 0, false, 0, -1, 0, rec.zero_texture_diffs(), rec.zero_f32x4())
    p7_chk(codec.read_vec3f(visible + layout.VISIBLE_GEOMETRY).y == 0.0)
    mem.store_i32(film + layout.PBRT_FILM_FLAGS, 512)
    codec.write_vec3f(camera + layout.PBRT_CAMERA_RENDER_ORIGIN, rec.Vec3f { x: 0.0, y: 1.0, z: 0.0 })
    codec.write_vec3f(si, rec.Vec3f { x: 0.0, y: 2.0, z: 3.0 })
    gbuffer.visible_capture(visible, film, camera, 0.0, si, 0, false, 0, -1, 0, rec.zero_texture_diffs(), rec.zero_f32x4())
    p7_chk(codec.read_vec3f(visible + layout.VISIBLE_GEOMETRY).y == 3.0)
    p7_end()
}

fn test_p7_albedo() {
    p7_begin(mem.literal("phase7/gbuffer_local_albedo"))
    let camera = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let film = mem.stack(layout.PBRT_FILM_SIZE, 32)
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let visible = mem.stack(layout.VISIBLE_SIZE, 32)
    let mat = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
    mem.fill(camera, 0, layout.PBRT_CAMERA_SIZE)
    mem.fill(film, 0, layout.PBRT_FILM_SIZE)
    mem.fill(si, 0, layout.SURFACE_INTERACTION_SIZE)
    linalg_shims.xform_identity(camera + layout.PBRT_CAMERA_RENDER_FROM_CAMERA)
    bxdf.diffuse_spectrum(mat, rec.F32x4 { x: 0.125, y: 0.375, z: 0.625, w: 0.875 })
    let axis = rec.Vec3f { x: 0.0, y: 0.0, z: 1.0 }
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_WO, axis)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, axis)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_DPDU, rec.Vec3f { x: 1.0, y: 0.0, z: 0.0 })
    gbuffer.visible_capture(visible, film, camera, 0.0, si, 0, false, mat, 0, 0, rec.zero_texture_diffs(), rec.zero_f32x4())
    let flat = codec.read_f32x4(visible + layout.VISIBLE_RHO)
    p7_chk(flat.x > 0.0)
    // Tilting a diffuse frame must not change any local cosine.
    let normal = linalg_shims.vec3_normalize(rec.Vec3f { x: 0.0, y: 1.0, z: 1.0 })
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_SHADING_NORMAL, normal)
    gbuffer.visible_capture(visible, film, camera, 0.0, si, 0, false, mat, 0, 0, rec.zero_texture_diffs(), rec.zero_f32x4())
    let tilted = codec.read_f32x4(visible + layout.VISIBLE_RHO)
    p7_chk(flat.x == tilted.x && flat.y == tilted.y && flat.z == tilted.z && flat.w == tilted.w)
    p7_end()
}

fn test_p7_strategies() {
    p7_begin(mem.literal("phase7/strategy_film_and_density"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let camera = mem.stack(layout.BDPT_VERTEX_SIZE, 32)
    let hit = mem.stack(layout.BDPT_VERTEX_SIZE, 32)
    mem.fill(sc, 0, layout.PBRT_SCENE_SIZE)
    mem.fill(camera, 0, layout.BDPT_VERTEX_SIZE)
    mem.fill(hit, 0, layout.BDPT_VERTEX_SIZE)
    mem.store_f32(camera + layout.BDPT_VERTEX_ORTHO_AREA, 12.0)
    p7_chk(codec.read_bdptvertex(camera).ortho_area == 12.0)
    mem.store_i32(hit + layout.BDPT_VERTEX_ON_SURFACE, 1)
    codec.write_vec3f(hit + layout.BDPT_VERTEX_GEOMETRIC_NORMAL, linalg_shims.vec3_make(0.0, 0.0, -1.0))
    codec.write_vec3f(hit + layout.BDPT_VERTEX_POSITION, linalg_shims.vec3_make(0.0, 0.0, 2.0))
    p7_chk(bdpt.vertex_convert_density(camera, 6.0, hit) == 0.5)
    codec.write_vec3f(hit + layout.BDPT_VERTEX_POSITION, linalg_shims.vec3_make(0.0, 0.0, 8.0))
    p7_chk(bdpt.vertex_convert_density(camera, 6.0, hit) == 0.5)
    mem.store_f32(camera + layout.BDPT_VERTEX_ORTHO_AREA, 0.0)
    p7_chk(bdpt.vertex_convert_density(camera, 6.0, hit) == 0.09375)
    mem.store_i32(hit + layout.BDPT_VERTEX_IS_INFINITE, 1)
    p7_chk(bdpt.vertex_convert_density(camera, 6.0, hit) == 6.0)

    let film = sc + layout.PBRT_SCENE_FILM
    p7_chk(film_camera.film_init(film, 8, 4, 2, 1, 6, 3, 3.0, 0) != 0)
    mem.store_f32(film + layout.PBRT_FILM_IMAGING_RATIO, 0.25)
    mem.store_i32(film + layout.PBRT_FILM_FLAGS, 27)
    mem.store_f32(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WHITE_BALANCE, 4200.0)
    mem.store_i32(sc + layout.PBRT_SCENE_MAX_DEPTH, 2)
    let slot = mem.stack(8, 8)
    mem.store_usize(slot, film)
    p7_chk(bdpt.strategy_films(sc, slot) && mem.load_usize(slot) == 0)
    // Try an empty film before retrying with the original size. A failed
    // setup must not publish a partial array or invalidate the original film.
    mem.store_i32(sc + layout.PBRT_SCENE_EXTRA_INT, 1)
    mem.store_usize(slot, film)
    let before = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    mem.store_i32(film + layout.PBRT_FILM_WIDTH, 0)
    p7_chk(!bdpt.strategy_films(sc, slot) && mem.load_usize(slot) == 0)
    p7_chk(mem.load_usize(film + layout.PBRT_FILM_PIXELS) == before)
    mem.store_i32(film + layout.PBRT_FILM_WIDTH, 8)
    mem.store_i32(sc + layout.PBRT_SCENE_EXTRA_INT, 2)
    p7_chk(bdpt.strategy_films(sc, slot))
    let strategies = mem.load_usize(slot)
    p7_chk(strategies != 0)
    if strategies != 0 {
        let a = strategies + bdpt.strategy_index(1, 2) * layout.PBRT_FILM_SIZE
        let b = strategies + bdpt.strategy_index(2, 1) * layout.PBRT_FILM_SIZE
        p7_chk(mem.load_i32(a + layout.PBRT_FILM_X0) == 2 && mem.load_i32(a + layout.PBRT_FILM_Y1) == 3)
        p7_chk(mem.load_i32(a + layout.PBRT_FILM_FLAGS) == 24)
        p7_chk(mem.load_f32(a + layout.PBRT_FILM_IMAGING_RATIO) == 0.25)
        p7_chk(mem.load_f32(a + layout.PBRT_FILM_MAX_COMPONENT) == 3.0)
        p7_chk(mem.load_f32(a + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WHITE_BALANCE) == 4200.0)
        p7_chk(mem.load_usize(a + layout.PBRT_FILM_PIXELS) != mem.load_usize(film + layout.PBRT_FILM_PIXELS))
        p7_chk(mem.load_usize(a + layout.PBRT_FILM_SPLATS) == 0 && mem.load_usize(b + layout.PBRT_FILM_SPLATS) != 0)
        p7_chk(bdpt.finish_strategies(sc, strategies, 1.0, false))
    }
    film_camera.film_free(film)
    p7_end()
}

fn test_p7_masked() {
    p7_begin(mem.literal("phase7/realistic_masked_transport"))
    let file = mem.literal("build/p7_masked.dat")
    let saved = scene_files.write_text(file, mem.literal("50 5 1.5 20\n-50 2 1 20\n0 45 0 16\n"))
    p7_chk(saved != 0)
    let id = realistic_cam.realistic_lens_load_mask(file, 16.0, 2.0, 35.0, mem.literal("square"))
    p7_chk(id >= 0)
    if id < 0 {
        p7_end()
        return
    }
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let cam = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let film = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let filter_value = mem.stack(layout.PBRT_FILTER_SIZE, 8)
    let sample = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let raster = mem.stack(layout.VEC2F_SIZE, 8)
    let position = mem.stack(4, 4)
    let direction = mem.stack(4, 4)
    let weight = mem.stack(4, 4)
    let cached = mem.stack(4, 4)
    codec.write_pbrt_filter(filter_value, rec.PbrtFilter { kind: 0, radius_x: 0.5, radius_y: 0.5, param_a: 0.0, param_b: 0.0 })
    p7_chk(film_camera.film_init(film, 80, 40, 16, 8, 64, 32, mem.f32_from_bits(0x7f800000), filter_value) != 0)
    linalg_shims.xform_identity(xf)
    film_camera.camera_init(cam, id + 3, xf, 45.0, 80, 40, 0.0, 2.0, 0.125, 0.625, 7, 0, -1.0, 1.0, -1.0, 1.0)
    let p = rec.Vec2f { x: 53.0, y: 13.0 }
    let u = rec.Vec2f { x: 0.52, y: 0.68 }
    // v4 retains .001f for the film diagonal and the paraxial ray height.
    let off_axis = rec.Vec2f { x: 0.5625, y: 0.625 }
    let probe = film_camera.camera_generate_ray_pdf(cam, p, off_axis, 0.75, weight, cached)
    p7_chk(probe.direction.x == mem.f32_from_bits(0x3dc5b872))
    p7_chk(mem.load_f32(weight) == mem.f32_from_bits(0x3e317dbc))
    p7_chk(mem.load_f32(cached) == mem.f32_from_bits(0x413a85df))
    let ray = film_camera.camera_generate_ray_pdf(cam, p, u, 0.75, weight, cached)
    p7_chk(mem.load_f32(weight) > 0.0 && mem.load_f32(cached) > 0.0)
    let we = bdpt.bdpt_camera_we(cam, film, ray.time, ray.origin, ray.direction, raster)
    let got = codec.read_vec2f(raster)
    bdpt.bdpt_camera_pdf_we(cam, film, ray.time, ray.origin, ray.direction, position, direction)
    // A normalized square stop transmits pi over one quarter of the image.
    let expected: f32 = 6411.413757168516
    let eps: f32 = 0.0001
    p7_chk(rel_close(we, expected, eps))
    p7_chk(rel_close(got.x, p.x, eps) && rel_close(got.y, p.y, eps))
    p7_chk(rel_close(mem.load_f32(position), 3150.943033386325, eps))
    p7_chk(rel_close(mem.load_f32(direction), mem.load_f32(cached), eps))
    let reverse = linalg_shims.vec3_neg(ray.direction)
    p7_chk(bdpt.bdpt_camera_we(cam, film, ray.time, ray.origin, reverse, 0) == 0.0)
    let outside = linalg_shims.vec3_add(ray.origin, ray.direction)
    p7_chk(bdpt.bdpt_camera_we(cam, film, ray.time, outside, ray.direction, 0) == 0.0)
    let target = linalg_shims.vec3_make(-0.12, -0.12, 2.0)
    let valid = bdpt.bdpt_camera_sample_wi(cam, film, 0.25, target, rec.Vec2f { x: 0.75, y: 0.75 }, sample)
    p7_chk(valid == 1)
    if valid != 0 {
        p7_chk(rel_close(mem.load_f32(sample + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT), expected, eps))
        p7_chk(mem.load_f32(sample + layout.BDPT_CAMERA_WI_SAMPLE_DIRECTION_PDF) > 0.0)
    }
    p7_chk(bdpt.bdpt_camera_sample_wi(cam, film, 0.25, target, rec.Vec2f { x: 0.85, y: 0.85 }, sample) == 0)
    realistic_cam.realistic_lens_release(id)
    film_camera.film_free(film)
    p7_end()
}

fn test_p7_origin() {
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let cam = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let film = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let filter_value = mem.stack(layout.PBRT_FILTER_SIZE, 8)
    let raster = mem.stack(layout.VEC2F_SIZE, 8)
    p7_begin(mem.literal("phase7/orthographic_origin"))
    linalg_shims.xform_identity(xf)
    // Camera y = (world y + world z) + 0.6.
    let inverse = xf + layout.TRANSFORM_INVERSE
    mem.store_f32(xf + 24, -1.0)
    mem.store_f32(xf + 28, -4.6)
    mem.store_f32(xf + 44, 4.0)
    mem.store_f32(inverse + 24, 1.0)
    mem.store_f32(inverse + 28, 0.6)
    mem.store_f32(inverse + 44, -4.0)
    codec.write_pbrt_filter(filter_value, rec.PbrtFilter { kind: 0, radius_x: 0.5, radius_y: 0.5, param_a: 0.0, param_b: 0.0 })
    p7_chk(film_camera.film_init(film, 80, 40, 0, 0, 80, 40, mem.f32_from_bits(0x7f800000), filter_value) != 0)
    film_camera.camera_init(cam, 1, xf, 90.0, 80, 40, 0.0, 4.0, 0.0, 1.0, -1, 1, -1.0, 1.0, -1.0, 1.0)
    let o = linalg_shims.vec3_make(0.0, -4.0, 4.0)
    let d = linalg_shims.vec3_make(0.0, -1.0, 1.0)
    p7_chk(bdpt.bdpt_camera_we(cam, film, 0.0, o, d, raster) == 0.25)
    let p = codec.read_vec2f(raster)
    p7_chk(p.x == 40.0 && p.y == 8.0)
    film_camera.film_free(film)
    p7_end()
}

fn test_p7_reverse() {
    let xf = mem.stack(layout.TRANSFORM_SIZE, 32)
    let cam = mem.stack(layout.PBRT_CAMERA_SIZE, 32)
    let film = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let filter_value = mem.stack(layout.PBRT_FILTER_SIZE, 8)
    p7_begin(mem.literal("phase7/reverse_camera_densities"))
    linalg_shims.xform_identity(xf)
    codec.write_pbrt_filter(filter_value, rec.PbrtFilter { kind: 0, radius_x: 0.5, radius_y: 0.5, param_a: 0.0, param_b: 0.0 })
    p7_chk(film_camera.film_init(film, 80, 40, 0, 0, 80, 40, mem.f32_from_bits(0x7f800000), filter_value) != 0)
    film_camera.camera_init(cam, 1, xf, 90.0, 80, 40, 0.0, 4.0, 0.0, 1.0, -1, 1, -1.0, 3.0, -2.0, 1.0)
    // parallel near
    check_reverse(cam, film, linalg_shims.vec3_make(2.0, -0.5, 2.0), 0.08333333333333333, 1.0, 0.08333333333333333, 1.0, 60.0, 20.0)
    // parallel far
    check_reverse(cam, film, linalg_shims.vec3_make(2.0, -0.5, 11.0), 0.08333333333333333, 1.0, 0.08333333333333333, 1.0, 60.0, 20.0)
    // parallel behind
    check_reverse(cam, film, linalg_shims.vec3_make(2.0, -0.5, -1.0), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
    film_camera.camera_init(cam, 1, xf, 90.0, 80, 40, 0.25, 4.0, 0.0, 1.0, -1, 1, -1.0, 3.0, -2.0, 1.0)
    // ortho aperture
    check_reverse(cam, film, linalg_shims.vec3_make(2.0, -0.5, 4.0), 5.092958178940651, 1.8307312291162192, 10.363107047901536, 111.88605104123425, 60.0, 20.0)
    film_camera.camera_init(cam, 0, xf, 90.0, 80, 40, 0.25, 4.0, 0.0, 1.0, -1, 1, -1.0, 3.0, -2.0, 1.0)
    // perspective aperture
    check_reverse(cam, film, linalg_shims.vec3_make(8.0, -2.0, 4.0), 5.092958178940651, 0.9671273789406647, 11.15172615362255, 945.703544573432, 60.0, 20.0)
    film_camera.camera_init(cam, 2, xf, 90.0, 80, 40, 0.0, 4.0, 0.0, 1.0, -1, 1, -1.0, 3.0, -2.0, 1.0)
    // equal area
    check_reverse(cam, film, linalg_shims.vec3_make(1.0, 0.0, 1.0), 1.0, 0.07957747154594767, 0.07957747154594767, 2.0, 60.0, 30.0)
    film_camera.camera_init(cam, 2, xf, -90.0, 80, 40, 0.0, 4.0, 0.0, 1.0, -1, 1, -1.0, 3.0, -2.0, 1.0)
    // latlong
    check_reverse(cam, film, linalg_shims.vec3_make(0.0, 0.0, 1.0), 1.0, 0.05066059182116889, 0.05066059182116889, 1.0, 20.0, 20.0)
    // pole
    check_reverse(cam, film, linalg_shims.vec3_make(0.0, 1.0, 0.0), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
    film_camera.film_free(film)
    codec.write_pbrt_filter(filter_value, rec.PbrtFilter { kind: 0, radius_x: 2.0, radius_y: 2.0, param_a: 0.0, param_b: 0.0 })
    p7_chk(film_camera.film_init(film, 1, 1, 0, 0, 1, 1, mem.f32_from_bits(0x7f800000), filter_value) != 0)
    film_camera.camera_init(cam, 2, xf, 90.0, 1, 1, 0.0, 4.0, 0.0, 1.0, -1, 1, -1.0, 3.0, -2.0, 1.0)
    // wide seam
    check_reverse(cam, film, linalg_shims.vec3_make(1.0, 0.0, 1.0), 1.0, 1.2732395447351628, 1.2732395447351628, 2.0, -1.0, -1.0)
    film_camera.film_free(film)
    p7_end()
}

fn check_nested_ray(tree: usize, x: f32, y: f32, time: f32, expected: i32) {
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    let ro = linalg_shims.vec3_make(x, y, -5.0)
    let rd = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    p7_chk(bvh.bvh_intersect_at(tree, ro, rd, 10.0, si, time) == expected)
    p7_chk(bvh.bvh_intersect_p_at(tree, ro, rd, 10.0, time) == expected)
    p7_chk(bvh.bvh_intersect_p_at(tree, ro, rd, 4.0, time) == 0)
}

fn check_scene_seeds(text: usize, global_seed: i32, sampler: i32, photon: i32) {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let path = mem.literal("build/p7_seeds.pbrt")
    scene.scene_init(sc)
    scene_files.write_text(path, text)
    let ready = parser.parse_scene_file(path, sc) != 0
    ffi.lml_fs_remove(path)
    p7_chk(ready)
    p7_chk(mem.load_i32(sc + layout.PBRT_SCENE_OPTIONS_SEED) == global_seed)
    p7_chk(mem.load_i32(sc + layout.PBRT_SCENE_SEED) == sampler)
    p7_chk(mem.load_i32(sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED) == photon)
    scene.scene_free(sc)
}

fn test_p7_seeds() {
    p7_begin(mem.literal("phase7/scene_seeds"))
    check_scene_seeds(mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"independent\" \"integer seed\" 0\nIntegrator \"sppm\"\nOption \"seed\" 311\nWorldBegin\n"), 311, 0, 311)
    check_scene_seeds(mem.literal("Film \"rgb\" \"integer xresolution\" 4 \"integer yresolution\" 4\nSampler \"independent\"\nIntegrator \"sppm\" \"integer seed\" 719\nOption \"seed\" 0\nWorldBegin\n"), 0, 0, 719)
    p7_end()
}

fn test_p7_nested() {
    p7_begin(mem.literal("phase7/nested_animated_shape"))
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let path = mem.literal("build/p7_nested.pbrt")
    scene.scene_init(sc)
    scene_files.write_text(path, mem.literal("Option \"rendercoordsys\" \"world\"\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nTransformTimes 2 4\nCamera \"perspective\"\nWorldBegin\nObjectBegin \"carrier\"\nAttributeBegin\nTranslate -2 0 0\nShape \"sphere\" \"float radius\" 0.125\nAttributeEnd\nActiveTransform EndTime\nTranslate 2 0 0\nActiveTransform All\nShape \"sphere\" \"float radius\" 0.125\nObjectEnd\nAttributeBegin\nActiveTransform EndTime\nTranslate 0 2 0\nScale 3 1 1\nActiveTransform All\nObjectInstance \"carrier\"\nAttributeEnd\nTranslate 0 -5 0\nObjectInstance \"carrier\"\nIdentity\nObjectBegin \"swing\"\nTranslate 2 0 0\nShape \"sphere\" \"float radius\" 0.125\nObjectEnd\nTranslate 0 8 0\nActiveTransform StartTime\nRotate -80 0 0 1\nActiveTransform EndTime\nRotate 80 0 0 1\nActiveTransform All\nObjectInstance \"swing\"\n"))
    let ready = parser.parse_scene_file(path, sc) != 0 && scene.scene_finalize(sc) != 0
    ffi.lml_fs_remove(path)
    p7_chk(ready)
    if ready {
        // At mid-shutter the sphere is at x=2*1=2. Combining the two
        // transforms before interpolation would put the sphere at x=3.
        let tree = sc + layout.PBRT_SCENE_BVH
        check_nested_ray(tree, 0.0, 0.0, 0.0, 1)
        check_nested_ray(tree, 2.0, 1.0, 3.0, 1)
        check_nested_ray(tree, 3.0, 1.0, 3.0, 0)
        check_nested_ray(tree, 0.0, 1.0, 3.0, 0)
        check_nested_ray(tree, 6.0, 2.0, 5.0, 1)
        check_nested_ray(tree, -4.0, 1.0, 3.0, 1)
        check_nested_ray(tree, 1.0, -5.0, 3.0, 1)
        check_nested_ray(tree, 0.0, -5.0, 3.0, 0)
        // The swinging instance reaches x=2 only between its endpoints.
        check_nested_ray(tree, 2.0, 8.0, 2.0, 0)
        check_nested_ray(tree, 2.0, 8.0, 3.0, 1)
        check_nested_ray(tree, 2.0, 8.0, 4.0, 0)
    }
    scene.scene_free(sc)
    p7_end()
}

fn test_p7_wavefront() {
    let sc = mem.stack(layout.PBRT_SCENE_SIZE, 32)
    let mats = mem.stack(layout.PBRT_MATERIAL_SIZE, 32)
    p7_begin(mem.literal("phase7/wavefront_path_weights"))
    mem.store_usize(sc + layout.PBRT_SCENE_MATERIALS, mats)
    mem.store_i32(sc + layout.PBRT_SCENE_N_MATERIALS, 1)
    mem.store_i32(mats + layout.PBRT_MATERIAL_KIND, 1)
    p7_chk(wavefront.dimensions_per_bounce(sc) == 7)
    mem.store_i32(mats + layout.PBRT_MATERIAL_KIND, 10)
    p7_chk(wavefront.dimensions_per_bounce(sc) == 10)

    // Direction precedes the ray offset, and equal IDs preserve the active medium.
    let si = mem.stack(layout.SURFACE_INTERACTION_SIZE, 32)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_P, linalg_shims.vec3_make(1.0, 2.0, 3.0))
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_ERROR, linalg_shims.vec3_make(0.0, 0.0, 0.125))
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, linalg_shims.vec3_make(0.0, 0.0, 1.0))
    mem.store_i32(si + layout.SURFACE_INTERACTION_INSIDE, 4)
    mem.store_i32(si + layout.SURFACE_INTERACTION_OUTSIDE, 4)
    let target = linalg_shims.vec3_make(2.0, 2.0, 3.0625)
    let wo_p = si + layout.SURFACE_INTERACTION_WO
    let rd = linalg_shims.vec3_make(0.0, 0.0, -0.875)
    codec.write_vec3f(wo_p, linalg_shims.vec3_make(0.0, 0.0, 1.0))
    wavefront.prepare_surface(si, rd, -1)
    p7_chk(codec.read_vec3f(wo_p).z == 1.0)
    wavefront.prepare_surface(si, rd, 7)
    p7_chk(codec.read_vec3f(wo_p).z == 0.875)
    let ray = wavefront.shadow_continue(si, target, 7)
    p7_chk(ray.origin.z > target.z && ray.direction.z == 0.0625)
    p7_chk(ray.medium == 7)
    mem.store_i32(si + layout.SURFACE_INTERACTION_INSIDE, 3)
    p7_chk(wavefront.shadow_continue(si, rec.zero_vec3f(), 7).medium == 3)

    // An intervening boundary displaced the recorded hit. The inverse PDF
    // uses the ray launched by the previous scattering event. A disk of
    // radius 2 and azimuth span 2 has area 4, at squared distance 4.
    let disk = mem.stack(layout.PBRT_SHAPE_SIZE, 32)
    let light = mem.stack(layout.PBRT_LIGHT_SIZE, 32)
    mem.fill(disk, 0, layout.PBRT_SHAPE_SIZE)
    mem.fill(light, 0, layout.PBRT_LIGHT_SIZE)
    mem.store_i32(disk + layout.PBRT_SHAPE_KIND, 1)
    linalg_shims.xform_identity(disk + layout.PBRT_SHAPE_RENDER_FROM_OBJECT)
    mem.store_f32(disk + layout.PBRT_SHAPE_P0, 2.0)
    mem.store_f32(disk + layout.PBRT_SHAPE_P1, 2.0)
    mem.store_f32(disk + layout.PBRT_SHAPE_P3, 2.0)
    mem.store_i32(light + layout.PBRT_LIGHT_KIND, 3)
    mem.store_f32(light + layout.PBRT_LIGHT_P0, 4.0)
    mem.store_usize(light + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, disk)
    mem.fill(si, 0, layout.SURFACE_INTERACTION_SIZE)
    let wi = linalg_shims.vec3_make(0.0, 0.0, 1.0)
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_P, linalg_shims.vec3_make(1.5, 0.0, 2.0))
    codec.write_vec3f(si + layout.SURFACE_INTERACTION_NORMAL, wi)
    let p = linalg_shims.vec3_make(1.0, 0.0, 0.0)
    let origin = linalg_shims.vec3_make(1.0, 0.0, 0.125)
    let outside_p = linalg_shims.vec3_make(3.0, 0.0, 0.0)
    let outside_o = linalg_shims.vec3_make(3.0, 0.0, 0.125)
    p7_chk(wavefront.area_pdf(light, 0, si, p, rec.zero_vec3f(), origin, wi) == 1.0)
    p7_chk(wavefront.area_pdf(light, 0, si, outside_p, rec.zero_vec3f(), outside_o, wi) == 0.0)

    // Division and multiplication by the reciprocal differ by one ULP.
    let one = rec.F32x4 { x: 1.0, y: 1.0, z: 1.0, w: 1.0 }
    let num = rec.F32x4 { x: 7.0, y: 7.0, z: 7.0, w: 7.0 }
    let quarter = rec.F32x4 { x: 0.25, y: 0.25, z: 0.25, w: 0.25 }
    // Two infinite lights and one bounded branch give a choice PMF of 1/3.
    let third = 1.0 as f32 / 3.0 as f32
    let density = wavefront.escaped_density(rec.zero_f32x4(), num, third, 0.75)
    p7_chk(density == (7.0 * third) * 0.75)
    p7_chk(density != 1.75)
    let vacuum = wavefront.shadow_weight(num, one, 3.0, true)
    let tracked = wavefront.shadow_weight(num, one, 3.0, false)
    p7_chk(vacuum.x == num.x / 3.0)
    p7_chk(tracked.x == num.x * (one.x / 3.0))
    p7_chk(vacuum.x != tracked.x)
    p7_chk(volpath.survive_roulette(quarter, one, 1.0, false, 0.5).x == 0.25)
    p7_chk(volpath.survive_roulette(quarter, one, 1.0, true, 0.5).x == 0.0)
    p7_chk(volpath.survive_roulette(quarter, one, 1.0, true, 0.75).x == 1.0)
    // 5 / 6 differs from 5 * (1 / 6) in both precisions.
    let five = rec.F32x4 { x: 5.0, y: 5.0, z: 5.0, w: 5.0 }
    let six = rec.F32x4 { x: 6.0, y: 6.0, z: 6.0, w: 6.0 }
    p7_chk(volpath.survive_roulette(five, six, 1.0, true, 0.5).x == 6.0)
    p7_end()
}

fn test_p7_camera_bounds() {
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let cam: usize = mem.stack(layout.PBRT_CAMERA_SIZE, 16)
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let filter_value: usize = mem.stack(layout.PBRT_FILTER_SIZE, 4)
    p7_begin(mem.literal("phase7/perspective_sample_bounds"))
    linalg_shims.xform_identity(xf)
    film_camera.camera_init(cam, 0, xf, 60.0 as f32, 100, 100, 0.0 as f32, 1000.0 as f32, 0.0 as f32, 1.0 as f32, -1, 0, -1.0 as f32, 1.0 as f32, -1.0 as f32, 1.0 as f32)
    codec.write_pbrt_filter(filter_value, rec.PbrtFilter { kind: 2, radius_x: 1.5 as f32, radius_y: 2.5 as f32, param_a: 0.5 as f32, param_b: 0.0 as f32 })
    let init: i32 = film_camera.film_init(film, 100, 100, 0, 10, 100, 80, mem.f32_from_bits(0x7f800000), filter_value)
    p7_chk(init != 0)
    check_camera_support(cam, film, -0.75 as f32, 50.0 as f32, true)
    check_camera_support(cam, film, -1.25 as f32, 50.0 as f32, false)
    check_camera_support(cam, film, 100.75 as f32, 50.0 as f32, true)
    check_camera_support(cam, film, 101.25 as f32, 50.0 as f32, false)
    check_camera_support(cam, film, 50.0 as f32, 8.25 as f32, true)
    check_camera_support(cam, film, 50.0 as f32, 7.75 as f32, false)
    check_camera_support(cam, film, 50.0 as f32, 81.75 as f32, true)
    check_camera_support(cam, film, 50.0 as f32, 82.25 as f32, false)
    film_camera.camera_init(cam, 0, xf, 60.0 as f32, 100, 100, 0.0 as f32, 1000.0 as f32, 0.0 as f32, 1.0 as f32, -1, 1, 0.0 as f32, 3.0 as f32, -1.0 as f32, 1.0 as f32)
    check_camera_support(cam, film, 34.0 as f32, 50.0 as f32, true)
    check_camera_support(cam, film, 36.0 as f32, 50.0 as f32, true)
    check_camera_support(cam, film, 76.0 as f32, 50.0 as f32, true)
    check_camera_support(cam, film, 102.0 as f32, 50.0 as f32, false)
    film_camera.camera_init(cam, 0, xf, 90.0 as f32, 100, 100, 0.0 as f32, 1000.0 as f32, 0.0 as f32, 1.0 as f32, -1, 1, -4194304.0 as f32, 4194304.0 as f32, -1.0 as f32, 1.0 as f32)
    check_camera_support(cam, film, 75.0 as f32, 50.0 as f32, true)
    film_camera.film_free(film)
    p7_end()
}

fn test_p7_ao() {
    let fin1: usize = mem.stack(4, 4)
    let fin2: usize = mem.stack(4, 4)
    let fin3: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/ao_unoccluded_and_box"))
    let w1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_aoplane.pbrt"), mem.literal("LookAt 0 0 3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"zsobol\" \"integer pixelsamples\" 16\nIntegrator \"ambientocclusion\"\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nWorldBegin\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -4 -4 0  4 -4 0  4 4 0  -4 4 0 ]\nAttributeEnd\n"))
    let w2: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), fixtures.s_cornell())
    p7_chk((w1 & w2) != 0)
    let m_cos: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_aoplane.pbrt"), 1, 16, 0, 0.0 as f32, 8, 8, fin1, 0, 0)
    let f1: i32 = mem.load_i32(fin1)
    p7_chk(f1 == 1)
    let dr: bool = rel_close(m_cos.x, 1.0 as f32, 0.05 as f32)
    let dg: bool = rel_close(m_cos.y, 1.0 as f32, 0.05 as f32)
    let db: bool = rel_close(m_cos.z, 1.0 as f32, 0.05 as f32)
    p7_chk(dr)
    p7_chk(dg)
    p7_chk(db)
    // Filtering the fine checker must select the same solid plane while
    // preserving the sampler dimensions used for the AO ray.
    let mix = run_scene_int(mem.literal("tests/data/ao-mix.pbrt"), 1, 16, 0, 0.0, 8, 8, fin1, 0, 0)
    p7_chk(mem.load_i32(fin1) == 1 && mix.x == m_cos.x && mix.y == m_cos.y && mix.z == m_cos.z)
    let m_unif: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_aoplane.pbrt"), 1, 64, 1, 0.0 as f32, 8, 8, fin2, 0, 0)
    let f2: i32 = mem.load_i32(fin2)
    p7_chk(f2 == 1)
    let dug: bool = rel_close(m_unif.y, 1.0 as f32, 0.1 as f32)
    p7_chk(dug)
    let m_box: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 1, 16, 0, 0.0 as f32, 16, 16, fin3, 0, 0)
    let f3: i32 = mem.load_i32(fin3)
    p7_chk(f3 == 1)
    let bg: f32 = m_box.y
    let b_lo: bool = bg > 0.05 as f32
    let b_hi: bool = bg < 0.7 as f32
    p7_chk(b_lo)
    p7_chk(b_hi)
    p7_end()
}

fn test_p7_cornell_basic() {
    let fin_p: usize = mem.stack(4, 4)
    let fin_s: usize = mem.stack(4, 4)
    let fin_r: usize = mem.stack(4, 4)
    let fin_l: usize = mem.stack(4, 4)
    let lp_p: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rp_p: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let lp_s: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rp_s: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let lp_r: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rp_r: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let lp_l: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rp_l: usize = mem.stack(layout.VEC3F_SIZE, 4)
    p7_begin(mem.literal("phase7/cornell_simple_rw_lp_par"))
    let m_path: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 0, 64, 0, 0.0 as f32, 16, 16, fin_p, lp_p, rp_p)
    let pr: f32 = m_path.x
    let pg: f32 = m_path.y
    let pb: f32 = m_path.z
    p7_chk(pg > 0.1 as f32)
    let m_sp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 2, 64, 0, 0.0 as f32, 16, 16, fin_s, lp_s, rp_s)
    let fs: i32 = mem.load_i32(fin_s)
    p7_chk(fs == 1)
    let sp_r: bool = rel_close(m_sp.x, pr, 0.15 as f32)
    let sp_g: bool = rel_close(m_sp.y, pg, 0.15 as f32)
    let sp_b: bool = rel_close(m_sp.z, pb, 0.15 as f32)
    p7_chk(sp_r)
    p7_chk(sp_g)
    p7_chk(sp_b)
    let m_rw: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 3, 128, 0, 0.0 as f32, 16, 16, fin_r, lp_r, rp_r)
    let fr: i32 = mem.load_i32(fin_r)
    p7_chk(fr == 1)
    let rw_r: bool = rel_close(m_rw.x, pr, 0.2 as f32)
    let rw_g: bool = rel_close(m_rw.y, pg, 0.2 as f32)
    let rw_b: bool = rel_close(m_rw.z, pb, 0.2 as f32)
    p7_chk(rw_r)
    p7_chk(rw_g)
    p7_chk(rw_b)
    let m_lp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 4, 64, 0, 0.0 as f32, 16, 16, fin_l, lp_l, rp_l)
    let fl: i32 = mem.load_i32(fin_l)
    p7_chk(fl == 1)
    let lp_ok_r: bool = rel_close(m_lp.x, pr, 0.15 as f32)
    let lp_ok_g: bool = rel_close(m_lp.y, pg, 0.15 as f32)
    let lp_ok_b: bool = rel_close(m_lp.z, pb, 0.15 as f32)
    p7_chk(lp_ok_r)
    p7_chk(lp_ok_g)
    p7_chk(lp_ok_b)
    let lwall: rec.Vec3f = codec.read_vec3f(lp_l)
    let rwall: rec.Vec3f = codec.read_vec3f(rp_l)
    let l_is_green: bool = lwall.y > lwall.x
    let r_is_red: bool = rwall.x > rwall.y
    p7_chk(l_is_green)
    p7_chk(r_is_red)
    p7_end()
}

fn test_p7_cornell_advanced() {
    let fin_p: usize = mem.stack(4, 4)
    let fin_b: usize = mem.stack(4, 4)
    let fin_m: usize = mem.stack(4, 4)
    let fin_s: usize = mem.stack(4, 4)
    let lp_b: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rp_b: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let lp_m: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rp_m: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let lp_s: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let rp_s: usize = mem.stack(layout.VEC3F_SIZE, 4)
    p7_begin(mem.literal("phase7/cornell_bdpt_mlt_sppm_par"))
    let m_path: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 0, 64, 0, 0.0 as f32, 16, 16, fin_p, 0, 0)
    let pr: f32 = m_path.x
    let pg: f32 = m_path.y
    let pb: f32 = m_path.z
    let m_bd: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 5, 32, 0, 0.0 as f32, 16, 16, fin_b, lp_b, rp_b)
    let fb: i32 = mem.load_i32(fin_b)
    p7_chk(fb == 1)
    let bd_r: bool = rel_close(m_bd.x, pr, 0.1 as f32)
    let bd_g: bool = rel_close(m_bd.y, pg, 0.1 as f32)
    let bd_b: bool = rel_close(m_bd.z, pb, 0.1 as f32)
    p7_chk(bd_r)
    p7_chk(bd_g)
    p7_chk(bd_b)
    let lbv: rec.Vec3f = codec.read_vec3f(lp_b)
    let rbv: rec.Vec3f = codec.read_vec3f(rp_b)
    let bd_grn: bool = lbv.y > lbv.x
    let bd_red: bool = rbv.x > rbv.y
    p7_chk(bd_grn)
    p7_chk(bd_red)
    let m_mlt: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 6, 128, 0, 0.0 as f32, 16, 16, fin_m, lp_m, rp_m)
    let fm: i32 = mem.load_i32(fin_m)
    p7_chk(fm == 1)
    let ml_r: bool = rel_close(m_mlt.x, pr, 0.15 as f32)
    let ml_g: bool = rel_close(m_mlt.y, pg, 0.15 as f32)
    let ml_b: bool = rel_close(m_mlt.z, pb, 0.15 as f32)
    p7_chk(ml_r)
    p7_chk(ml_g)
    p7_chk(ml_b)
    let lmv: rec.Vec3f = codec.read_vec3f(lp_m)
    let rmv: rec.Vec3f = codec.read_vec3f(rp_m)
    let ml_grn: bool = lmv.y > lmv.x
    let ml_red: bool = rmv.x > rmv.y
    p7_chk(ml_grn)
    p7_chk(ml_red)
    let m_sppm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), 7, 16, 8192, 0.0 as f32, 16, 16, fin_s, lp_s, rp_s)
    let fs: i32 = mem.load_i32(fin_s)
    p7_chk(fs == 1)
    let sp_r: bool = rel_close(m_sppm.x, pr, 0.12 as f32)
    let sp_g: bool = rel_close(m_sppm.y, pg, 0.12 as f32)
    let sp_b: bool = rel_close(m_sppm.z, pb, 0.12 as f32)
    p7_chk(sp_r)
    p7_chk(sp_g)
    p7_chk(sp_b)
    let lsv: rec.Vec3f = codec.read_vec3f(lp_s)
    let rsv: rec.Vec3f = codec.read_vec3f(rp_s)
    let sp_grn: bool = lsv.y > lsv.x
    let sp_red: bool = rsv.x > rsv.y
    p7_chk(sp_grn)
    p7_chk(sp_red)
    p7_end()

    // One full batch of 128 blocks of 64 photons and a one-photon tail.
    // Parallel logs must replay deposits in the original photon order.
    p7_begin(mem.literal("phase7/sppm_photon_batches"))
    let room = mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt")
    ffi.lml_parallel_init(1)
    let serial = run_scene_int(room, 7, 2, 8193, 0.0, 16, 16, fin_s, lp_s, rp_s)
    ffi.lml_parallel_cleanup()
    p7_chk(mem.load_i32(fin_s) == 1 && serial.y > 0.0)
    let left = codec.read_vec3f(lp_s)
    let right = codec.read_vec3f(rp_s)
    ffi.lml_parallel_init(2)
    let parallel = run_scene_int(room, 7, 2, 8193, 0.0, 16, 16, fin_s, lp_s, rp_s)
    ffi.lml_parallel_cleanup()
    let pl = codec.read_vec3f(lp_s)
    let pright = codec.read_vec3f(rp_s)
    p7_chk(mem.load_i32(fin_s) == 1)
    p7_chk(serial.x == parallel.x && serial.y == parallel.y && serial.z == parallel.z)
    p7_chk(left.x == pl.x && left.y == pl.y && left.z == pl.z)
    p7_chk(right.x == pright.x && right.y == pright.y && right.z == pright.z)
    p7_end()
}

fn caustic_center_luma(path_2: usize, int_id: i32, spp_ov: i32, ei_ov: i32, ef_ov: f32, out_fin: usize) -> f32 {
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let fin_c: usize = mem.stack(4, 4)
    scene.scene_init(sc)
    parser.parse_scene_file(path_2, sc)
    mem.store_i32(sc + layout.PBRT_SCENE_SPP, spp_ov)
    mem.store_i32(sc + layout.PBRT_SCENE_EXTRA_INT, ei_ov)
    mem.store_f32(sc + layout.PBRT_SCENE_EXTRA_FLOAT, ef_ov)
    scene.scene_finalize(sc)
    match int_id {
        4 => {
            ao_simple.render_lightpath_film(sc)
        }
        5 => {
            bdpt.render_bdpt_film(sc)
        }
        6 => {
            p7_render_mlt(sc, 0)
        }
        7 => {
            sppm.render_sppm_film(sc)
        }
        _ => {
            path.render_path_film(sc)
        }
    }
    film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0 as f32, img)
    img_region_mean(img, 0, 0, 16, 16, out_fin)
    let m_cen: rec.Vec3f = img_region_mean(img, 6, 7, 10, 10, fin_c)
    ffi.lml_img_free(img)
    scene.scene_free(sc)
    return m_cen.y
}

fn test_p7_caustic() {
    let f0: usize = mem.stack(4, 4)
    let f4: usize = mem.stack(4, 4)
    let f5: usize = mem.stack(4, 4)
    let f6: usize = mem.stack(4, 4)
    let f7: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/specular_caustic_all4_par"))
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_caustic.pbrt"), mem.literal("LookAt 0 1.4 2.4  0 -0.5 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 32\nIntegrator \"bdpt\" \"integer maxdepth\" 5\nFilm \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0 1.8 0 ] \"rgb I\" [ 25 25 25 ]\nAttributeBegin\n  Material \"dielectric\" \"float eta\" 1.5 \"float roughness\" 0\n  Translate 0 0.1 0\n  Shape \"sphere\" \"float radius\" 0.55\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -0.6 -2  2 -0.6 -2  2 -0.6 2  -2 -0.6 2 ]\nAttributeEnd\n"))
    p7_chk(w != 0)
    let c_path: f32 = caustic_center_luma(mem.literal("build/test_tmp/pbrt_minst_p7_caustic.pbrt"), 0, 64, 0, 0.0 as f32, f0)
    let c_lp: f32 = caustic_center_luma(mem.literal("build/test_tmp/pbrt_minst_p7_caustic.pbrt"), 4, 128, 0, 0.0 as f32, f4)
    let c_bd: f32 = caustic_center_luma(mem.literal("build/test_tmp/pbrt_minst_p7_caustic.pbrt"), 5, 128, 0, 0.0 as f32, f5)
    let c_mlt: f32 = caustic_center_luma(mem.literal("build/test_tmp/pbrt_minst_p7_caustic.pbrt"), 6, 128, 0, 0.0 as f32, f6)
    let c_sppm: f32 = caustic_center_luma(mem.literal("build/test_tmp/pbrt_minst_p7_caustic.pbrt"), 7, 32, 16384, 0.08 as f32, f7)
    let ok0: i32 = mem.load_i32(f0)
    let ok4: i32 = mem.load_i32(f4)
    let ok5: i32 = mem.load_i32(f5)
    let ok6: i32 = mem.load_i32(f6)
    let ok7: i32 = mem.load_i32(f7)
    let a0: bool = ok0 == 1
    let a4: bool = ok4 == 1
    let a5: bool = ok5 == 1
    let a6: bool = ok6 == 1
    let a7: bool = ok7 == 1
    p7_chk(a0)
    p7_chk(a4)
    p7_chk(a5)
    p7_chk(a6)
    p7_chk(a7)
    let p_dark: bool = c_path < 0.15 as f32
    let g4: bool = c_lp > 0.8 as f32
    let g5: bool = c_bd > 0.8 as f32
    let g6: bool = c_mlt > 0.8 as f32
    let g7: bool = c_sppm > 0.8 as f32
    p7_chk(p_dark)
    p7_chk(g4)
    p7_chk(g5)
    p7_chk(g6)
    p7_chk(g7)
    let eq_lp: bool = rel_close(c_lp, c_bd, 0.2 as f32)
    let eq_sp: bool = rel_close(c_sppm, c_bd, 0.25 as f32)
    let eq_ml: bool = rel_close(c_mlt, c_bd, 0.35 as f32)
    p7_chk(eq_lp)
    p7_chk(eq_sp)
    p7_chk(eq_ml)
    p7_end()
}

fn test_p7_edges() {
    let fin: usize = mem.stack(4, 4)
    let sc: usize = mem.stack(layout.PBRT_SCENE_SIZE, 16)
    let img0: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    p7_begin(mem.literal("phase7/infsky_and_empty_edges"))
    let w1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_empty.pbrt"), mem.literal("LookAt 0 0 3  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 45\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"path\" \"integer maxdepth\" 3\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8\nWorldBegin\n"))
    let w2: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"), mem.literal("LookAt 0 1.0 3.0  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 32\nIntegrator \"path\" \"integer maxdepth\" 3\nFilm \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 12\nWorldBegin\nLightSource \"infinite\" \"rgb L\" [ 1 1 1 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.6 0.6 0.6 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\nAttributeEnd\n"))
    p7_chk((w1 & w2) != 0)
    var iid: i32 = 1
    while !(iid > 7) {
        let me: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_empty.pbrt"), iid, 4, 0, 0.0 as f32, 8, 8, fin, 0, 0)
        let fe: i32 = mem.load_i32(fin)
        let fe_ok: bool = fe == 1
        let ez: bool = me.y == 0.0 as f32
        p7_chk(fe_ok)
        p7_chk(ez)
        // MLT (6) rejects an empty scene. The CLI test checks that exit.
        iid = if iid == 5 { 7 } else { iid + 1 }
    }
    let m_p: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"), 0, 32, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let pg: f32 = m_p.y
    p7_chk(pg > 0.5 as f32)
    let m_sp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"), 2, 32, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let m_rw: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"), 3, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let m_bd: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"), 5, 32, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let m_ml: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"), 6, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let m_pm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"), 7, 16, 4096, 0.0 as f32, 12, 12, fin, 0, 0)
    let ok_sp: bool = rel_close(m_sp.y, pg, 0.1 as f32)
    let ok_rw: bool = rel_close(m_rw.y, pg, 0.15 as f32)
    let ok_bd: bool = rel_close(m_bd.y, pg, 0.1 as f32)
    let ok_ml: bool = rel_close(m_ml.y, pg, 0.15 as f32)
    let ok_pm: bool = rel_close(m_pm.y, pg, 0.1 as f32)
    p7_chk(ok_sp)
    p7_chk(ok_rw)
    p7_chk(ok_bd)
    p7_chk(ok_ml)
    p7_chk(ok_pm)
    var d0i: i32 = 2
    var wi: i32 = 0
    loop {
        if d0i > 7 {
            wi = 0
            break
        }
        scene.scene_init(sc)
        parser.parse_scene_file(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"), sc)
        mem.store_i32(sc + layout.PBRT_SCENE_SPP, 4)
        mem.store_i32(sc + layout.PBRT_SCENE_MAX_DEPTH, 0)
        scene.scene_finalize(sc)
        match d0i {
            3 => {
                ao_simple.render_randomwalk_film(sc)
            }
            4 => {
                ao_simple.render_lightpath_film(sc)
            }
            5 => {
                bdpt.render_bdpt_film(sc)
            }
            6 => {
                p7_render_mlt(sc, 0)
            }
            7 => {
                sppm.render_sppm_film(sc)
            }
            _ => {
                ao_simple.render_simplepath_film(sc)
            }
        }
        film_camera.film_to_image(sc + layout.PBRT_SCENE_FILM, 1.0 as f32, img0)
        img_region_mean(img0, 0, 0, 16, 16, fin)
        let fin0: i32 = mem.load_i32(fin)
        p7_chk(fin0 == 1)
        ffi.lml_img_free(img0)
        scene.scene_free(sc)
        let d0i1: i32 = d0i + 1
        d0i = d0i1
    }
    while !(wi >= 7) {
        scene.scene_init(sc)
        // Exercise every writer with a valid scene. MLT needs a lit sky.
        let src = if wi == 5 { mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt") } else { mem.literal("build/test_tmp/pbrt_minst_p7_empty.pbrt") }
        parser.parse_scene_file(src, sc)
        scene.scene_finalize(sc)
        var rc: i32 = 0
        match wi {
            1 => {
                let r1: i32 = ao_simple.render_simplepath(sc, mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
                rc = r1
            }
            2 => {
                let r2: i32 = ao_simple.render_randomwalk(sc, mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
                rc = r2
            }
            3 => {
                let r3: i32 = ao_simple.render_lightpath(sc, mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
                rc = r3
            }
            4 => {
                let r4: i32 = bdpt.render_bdpt(sc, mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
                rc = r4
            }
            5 => {
                let r5: i32 = p7_render_mlt(sc, mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
                rc = r5
            }
            6 => {
                let r6: i32 = sppm.render_sppm(sc, mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
                rc = r6
            }
            _ => {
                let r0: i32 = ao_simple.render_ao(sc, mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
                rc = r0
            }
        }
        p7_chk(rc != 0)
        scene.scene_free(sc)
        let wi1: i32 = wi + 1
        wi = wi1
    }
    p7_end()
}

fn test_p7_crop_spot_dist() {
    let fin: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/crop_spot_distant_parity"))
    let w1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), mem.literal("LookAt 0 0 3.2  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16 \"float cropwindow\" [ 0.25 0.75 0.25 0.75 ]\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0 0.8 0.5 ] \"rgb I\" [ 4 4 4 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -2 -1  2 -2 -1  2 2 -1  -2 2 -1 ]\nAttributeEnd\n"))
    let w2: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_spot.pbrt"), mem.literal("LookAt 0 1.2 2.8  0 -0.2 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 12\nWorldBegin\nLightSource \"spot\" \"point3 from\" [ 0 2.0 0 ] \"point3 to\" [ 0 -0.5 0 ] \"float coneangle\" 45 \"float conedeltaangle\" 10 \"rgb I\" [ 8 8 8 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\nAttributeEnd\n"))
    let w3: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_dist.pbrt"), mem.literal("LookAt 0 1.2 2.8  0 -0.2 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 12 \"integer yresolution\" 12\nWorldBegin\nLightSource \"distant\" \"point3 from\" [ 0.5 2.0 0.5 ] \"point3 to\" [ 0 0 0 ] \"rgb L\" [ 3 3 3 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\nAttributeEnd\n"))
    p7_chk(((w1 & w2) & w3) != 0)
    let cp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 0, 64, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let cl: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 4, 64, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let cb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 5, 64, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let cm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 6, 128, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let cs: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 7, 16, 4096, 0.0 as f32, 8, 8, fin, 0, 0)
    let cpg: f32 = cp.y
    let oc_l: bool = rel_close(cl.y, cpg, 0.1 as f32)
    let oc_b: bool = rel_close(cb.y, cpg, 0.1 as f32)
    let oc_m: bool = rel_close(cm.y, cpg, 0.1 as f32)
    let oc_s: bool = rel_close(cs.y, cpg, 0.1 as f32)
    p7_chk(oc_l)
    p7_chk(oc_b)
    p7_chk(oc_m)
    p7_chk(oc_s)
    let sp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_spot.pbrt"), 0, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let sl: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_spot.pbrt"), 4, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let sb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_spot.pbrt"), 5, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let sm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_spot.pbrt"), 6, 128, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let ss: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_spot.pbrt"), 7, 16, 4096, 0.0 as f32, 12, 12, fin, 0, 0)
    let spg: f32 = sp.y
    let os_l: bool = rel_close(sl.y, spg, 0.1 as f32)
    let os_b: bool = rel_close(sb.y, spg, 0.1 as f32)
    // CPU v4 MLT spot, seed 0, 128 mutations/pixel, continuous sample bounds.
    let os_m: bool = rel_close(sm.y, 0.12789683 as f32, 0.00048828125 as f32)
    let os_s: bool = rel_close(ss.y, spg, 0.1 as f32)
    p7_chk(os_l)
    p7_chk(os_b)
    p7_chk(os_m)
    p7_chk(os_s)
    let dp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dist.pbrt"), 0, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let dl: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dist.pbrt"), 4, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let db: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dist.pbrt"), 5, 64, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let dm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dist.pbrt"), 6, 128, 0, 0.0 as f32, 12, 12, fin, 0, 0)
    let ds: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dist.pbrt"), 7, 16, 4096, 0.0 as f32, 12, 12, fin, 0, 0)
    let dpg: f32 = dp.y
    let od_l: bool = rel_close(dl.y, dpg, 0.1 as f32)
    let od_b: bool = rel_close(db.y, dpg, 0.1 as f32)
    // CPU v4 MLT distant, seed 0, 128 mutations/pixel, continuous sample bounds.
    let od_m: bool = rel_close(dm.y, 0.39569328 as f32, 0.00048828125 as f32)
    let od_s: bool = rel_close(ds.y, dpg, 0.1 as f32)
    p7_chk(od_l)
    p7_chk(od_b)
    p7_chk(od_m)
    p7_chk(od_s)
    p7_end()
}

fn test_p7_mix_iface_mitchell() {
    let fin: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/mix_iface_mitchell_sppm4"))
    let w1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_mixd.pbrt"), fixtures.s_mixd())
    let w2: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), fixtures.s_iface())
    let w3: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_mitch.pbrt"), fixtures.s_mitch())
    p7_chk(((w1 & w2) & w3) != 0)
    let mp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_mixd.pbrt"), 0, 128, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    var seed: i32 = 0
    var total: f32 = 0.0 as f32
    var sum: f32 = 0.0
    loop {
        let ml: rec.Vec3f = run_scene_seeded(mem.literal("build/test_tmp/pbrt_minst_p7_mixd.pbrt"), 4, 1024, 0, 0.0 as f32, 10, 10, fin, 0, 0, seed)
        let lp_fin: i32 = mem.load_i32(fin)
        p7_chk(lp_fin != 0)
        sum = total + ml.y
        let sn: i32 = seed + 1
        if !(sn as u32 < 4 as u32) {
            break
        }
        seed = sn
        total = sum
    }
    let mlg: f32 = sum * 0.25 as f32
    let mb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_mixd.pbrt"), 5, 64, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let mm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_mixd.pbrt"), 6, 128, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let ms: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_mixd.pbrt"), 7, 16, 4096, 0.0 as f32, 10, 10, fin, 0, 0)
    let mpg: f32 = mp.y
    let om_l: bool = rel_close(mlg, mpg, 0.12 as f32)
    let om_b: bool = rel_close(mb.y, mpg, 0.1 as f32)
    let om_m: bool = rel_close(mm.y, mpg, 0.15 as f32)
    let om_s: bool = rel_close(ms.y, mpg, 0.1 as f32)
    p7_chk(om_l)
    p7_chk(om_b)
    p7_chk(om_m)
    p7_chk(om_s)
    let ia: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 1, 32, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let ia_ok: bool = rel_close(ia.y, 0.1583657 as f32, 0.005 as f32)
    p7_chk(ia_ok)
    let isp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 2, 32, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let ilp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 4, 64, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let ibd: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 5, 32, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let iml: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 6, 64, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let ism: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 7, 16, 4096, 0.0 as f32, 8, 8, fin, 0, 0)
    let ibdg: f32 = ibd.y
    let oi_p: bool = isp.y == 0.0 as f32
    let oi_l: bool = ilp.y == 0.0 as f32
    let oi_b: bool = rel_close(ibdg, 0.2094829 as f32, 0.005 as f32)
    let oi_m: bool = rel_close(iml.y, ibdg, 0.15 as f32)
    let oi_s: bool = ism.y == 0.0 as f32
    p7_chk(oi_p)
    p7_chk(oi_l)
    p7_chk(oi_b)
    p7_chk(oi_m)
    p7_chk(oi_s)
    let fp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_mitch.pbrt"), 0, 256, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let fb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_mitch.pbrt"), 5, 128, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let fs: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_mitch.pbrt"), 7, 128, 4096, 0.0 as f32, 10, 10, fin, 0, 0)
    let fpg: f32 = fp.y
    let of_b: bool = rel_close(fb.y, fpg, 0.08 as f32)
    let of_s: bool = rel_close(fs.y, fpg, 0.08 as f32)
    p7_chk(of_b)
    p7_chk(of_s)
    let s4s: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 7, 4, 4096, 1.0 as f32, 8, 8, fin, 0, 0)
    let o4r: bool = rel_close(s4s.x, 0.215017 as f32, 0.001 as f32)
    let o4g: bool = rel_close(s4s.y, 0.229777 as f32, 0.001 as f32)
    let o4b: bool = rel_close(s4s.z, 0.238447 as f32, 0.001 as f32)
    p7_chk(o4r)
    p7_chk(o4g)
    p7_chk(o4b)
    let s4p: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 0, 32, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let s64: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"), 7, 64, 4096, 1.0 as f32, 8, 8, fin, 0, 0)
    let o64r: bool = rel_close(s64.x, s4p.x, 0.06 as f32)
    p7_chk(o64r)
    let o64g: bool = rel_close(s64.y, s4p.y, 0.06 as f32)
    p7_chk(o64g)
    let o64b: bool = rel_close(s64.z, s4p.z, 0.06 as f32)
    p7_chk(o64b)
    p7_end()
}

fn test_p7_phase6_lights_dof() {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let fin: usize = mem.stack(4, 4)
    let ml: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let mr: usize = mem.stack(layout.VEC3F_SIZE, 4)
    p7_begin(mem.literal("phase7/proj_gonio_portal_dof"))
    let ok_rg: i32 = ffi.lml_img_init(img, 2, 2, 3, 2, 0)
    ffi.lml_img_set_channel(img, 0, 0, 0, 10.0 as f32)
    ffi.lml_img_set_channel(img, 0, 0, 1, 0.5 as f32)
    ffi.lml_img_set_channel(img, 0, 0, 2, 0.5 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 0, 10.0 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 1, 0.5 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 2, 0.5 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 0, 0.5 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 1, 10.0 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 2, 0.5 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 0, 0.5 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 1, 10.0 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 2, 0.5 as f32)
    let w_rg: i32 = image_io.image_write(mem.literal("build/test_tmp/pbrt_minst_p7_rg.pfm"), img)
    ffi.lml_img_free(img)
    let ok_as: i32 = ffi.lml_img_init(img, 2, 2, 3, 2, 0)
    ffi.lml_img_set_channel(img, 0, 0, 0, 12.0 as f32)
    ffi.lml_img_set_channel(img, 0, 0, 1, 12.0 as f32)
    ffi.lml_img_set_channel(img, 0, 0, 2, 12.0 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 0, 12.0 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 1, 12.0 as f32)
    ffi.lml_img_set_channel(img, 0, 1, 2, 12.0 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 0, 2, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 0, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 1, 1.0 as f32)
    ffi.lml_img_set_channel(img, 1, 1, 2, 1.0 as f32)
    let w_as: i32 = image_io.image_write(mem.literal("build/test_tmp/pbrt_minst_p7_as.pfm"), img)
    ffi.lml_img_free(img)
    let ws1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_proj.pbrt"), mem.literal("LookAt 0 0 3.0  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 3\nFilm \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nWorldBegin\nAttributeBegin\n  Translate 0 0 1.5\n  Rotate 180 0 1 0\n  LightSource \"projection\" \"string filename\" \"pbrt_minst_p7_rg.pfm\" \"float fov\" 60 \"float scale\" 2.0\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\nAttributeEnd\n"))
    let ws2: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_gonio.pbrt"), mem.literal("LookAt 0 0 3.0  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 3\nFilm \"rgb\" \"integer xresolution\" 16 \"integer yresolution\" 16\nWorldBegin\nAttributeBegin\n  Translate 0 0 1.5\n  LightSource \"goniometric\" \"string filename\" \"pbrt_minst_p7_as.pfm\" \"rgb I\" [ 2 2 2 ]\nAttributeEnd\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\nAttributeEnd\n"))
    let ws3: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_portal.pbrt"), mem.literal("LookAt 0 0.5 3.0  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 10 \"integer yresolution\" 10\nWorldBegin\nLightSource \"infinite\" \"string filename\" \"pbrt_minst_p7_rg.pfm\" \"point3 portal\" [ -1.0 -0.5 -2.0  1.0 -0.5 -2.0  1.0 1.5 -2.0  -1.0 1.5 -2.0 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -0.5 -2  2 -0.5 -2  2 -0.5 2  -2 -0.5 2 ]\nAttributeEnd\n"))
    let ws4: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_dof.pbrt"), mem.literal("LookAt 0 0 3.0  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50 \"float lensradius\" 0.12 \"float focaldistance\" 2.5\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 10 \"integer yresolution\" 10\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0.5 1.0 1.5 ] \"rgb I\" [ 8 8 8 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.75 0.75 0.75 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\nAttributeEnd\n"))
    let wa0: i32 = ok_rg & w_rg
    let wa1: i32 = ok_as & w_as
    let wa2: i32 = ws1 & ws2
    let wa3: i32 = ws3 & ws4
    let wa01: i32 = wa0 & wa1
    p7_chk((wa01 & (wa2 & wa3)) != 0)
    let pp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_proj.pbrt"), 0, 64, 0, 0.0 as f32, 16, 16, fin, 0, 0)
    let pl: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_proj.pbrt"), 4, 128, 0, 0.0 as f32, 16, 16, fin, ml, mr)
    let pb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_proj.pbrt"), 5, 64, 0, 0.0 as f32, 16, 16, fin, 0, 0)
    let pm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_proj.pbrt"), 6, 128, 0, 0.0 as f32, 16, 16, fin, 0, 0)
    let ps: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_proj.pbrt"), 7, 16, 4096, 0.0 as f32, 16, 16, fin, 0, 0)
    let ppg: f32 = pp.y
    let op_l: bool = rel_close(pl.y, ppg, 0.1 as f32)
    let op_b: bool = rel_close(pb.y, ppg, 0.1 as f32)
    // CPU v4 MLT projection, seed 0, 128 mutations/pixel, continuous sample bounds.
    let op_m: bool = rel_close(pm.y, 0.25033047 as f32, 0.00048828125 as f32)
    let op_s: bool = rel_close(ps.y, ppg, 0.1 as f32)
    p7_chk(op_l)
    p7_chk(op_b)
    p7_chk(op_m)
    p7_chk(op_s)
    let pl_lv: rec.Vec3f = codec.read_vec3f(ml)
    let pl_rv: rec.Vec3f = codec.read_vec3f(mr)
    let pl_lg4: f32 = pl_lv.y * 4.0 as f32
    let pl_rr4: f32 = pl_rv.x * 4.0 as f32
    let ori_l: bool = pl_lv.x > pl_lg4
    let ori_r: bool = pl_rv.y > pl_rr4
    p7_chk(ori_l)
    p7_chk(ori_r)
    let gp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_gonio.pbrt"), 0, 64, 0, 0.0 as f32, 16, 16, fin, 0, 0)
    let gl: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_gonio.pbrt"), 4, 256, 0, 0.0 as f32, 16, 16, fin, ml, mr)
    let gb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_gonio.pbrt"), 5, 64, 0, 0.0 as f32, 16, 16, fin, 0, 0)
    let gm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_gonio.pbrt"), 6, 128, 0, 0.0 as f32, 16, 16, fin, 0, 0)
    let gs: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_gonio.pbrt"), 7, 16, 4096, 0.0 as f32, 16, 16, fin, 0, 0)
    let gpg: f32 = gp.y
    let og_l: bool = rel_close(gl.y, gpg, 0.12 as f32)
    let og_b: bool = rel_close(gb.y, gpg, 0.1 as f32)
    let og_m: bool = rel_close(gm.y, gpg, 0.15 as f32)
    let og_s: bool = rel_close(gs.y, gpg, 0.1 as f32)
    p7_chk(og_l)
    p7_chk(og_b)
    p7_chk(og_m)
    p7_chk(og_s)
    let gl_lv: rec.Vec3f = codec.read_vec3f(ml)
    let gl_rv: rec.Vec3f = codec.read_vec3f(mr)
    p7_chk(gl_rv.y > (gl_lv.y * 3.0 as f32))
    let tp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_portal.pbrt"), 0, 64, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let tb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_portal.pbrt"), 5, 64, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let tm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_portal.pbrt"), 6, 128, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let ts: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_portal.pbrt"), 7, 16, 4096, 0.0 as f32, 10, 10, fin, 0, 0)
    let tpg: f32 = tp.y
    p7_chk(tpg > tp.x)
    // CPU v4 portal G means, seed 0, 10x10, depth 4. The first three EXRs store half channels.
    let ot_p: bool = rel_close(tpg, 1.2204311 as f32, 0.00048828125 as f32)
    p7_chk(ot_p)
    let ot_b: bool = rel_close(tb.y, 1.21643683 as f32, 0.00048828125 as f32)
    let ot_m: bool = rel_close(tm.y, 1.2128268 as f32, 0.00048828125 as f32)
    let ot_s: bool = rel_close(ts.y, 1.2790813 as f32, 0.00048828125 as f32)
    p7_chk(ot_b)
    p7_chk(ot_m)
    p7_chk(ot_s)
    let dp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dof.pbrt"), 0, 64, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let dl: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dof.pbrt"), 4, 128, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let db: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dof.pbrt"), 5, 64, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let dm: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dof.pbrt"), 6, 128, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let ds: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_dof.pbrt"), 7, 16, 4096, 0.0 as f32, 10, 10, fin, 0, 0)
    let dpg: f32 = dp.y
    let od_l: bool = rel_close(dl.y, dpg, 0.1 as f32)
    let od_b: bool = rel_close(db.y, dpg, 0.1 as f32)
    let od_m: bool = rel_close(dm.y, dpg, 0.15 as f32)
    let od_s: bool = rel_close(ds.y, dpg, 0.1 as f32)
    p7_chk(od_l)
    p7_chk(od_b)
    p7_chk(od_m)
    p7_chk(od_s)
    p7_end()
}

fn test_p7_reg_path_wf_iface() {
    let fin: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/reg_path_wf_iface_shadow"))
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), fixtures.s_iface())
    p7_chk(w != 0)
    let vp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 0, 32, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let fp: i32 = mem.load_i32(fin)
    p7_chk(fp != 0)
    let vw: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 8, 32, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let fw: i32 = mem.load_i32(fin)
    p7_chk(fw != 0)
    let vs: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"), 2, 32, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let fs: i32 = mem.load_i32(fin)
    let fs_ok: bool = fs != 0
    let ok_p: bool = vp.y == 0.0 as f32
    let ok_s: bool = vs.y == 0.0 as f32
    let ok_w: bool = rel_close(vw.y, 0.2092075 as f32, 0.005 as f32)
    p7_chk(fs_ok)
    p7_chk(ok_p)
    p7_chk(ok_s)
    p7_chk(ok_w)
    p7_end()
}

fn test_p7_reg_simplepath_iface() {
    let fin: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/reg_simplepath_iface_nodbl"))
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_sp_iface.pbrt"), fixtures.s_sp_iface())
    p7_chk(w != 0)
    let vp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_sp_iface.pbrt"), 0, 64, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let fp: i32 = mem.load_i32(fin)
    p7_chk(fp != 0)
    let vs: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_sp_iface.pbrt"), 2, 64, 0, 0.0 as f32, 8, 8, fin, 0, 0)
    let fs: i32 = mem.load_i32(fin)
    p7_chk(fs != 0)
    let vpg: f32 = vp.y
    let ok_p: bool = vpg > 0.25 as f32
    let ok_m: bool = rel_close(vs.y, vpg, 0.12 as f32)
    p7_chk(ok_p)
    p7_chk(ok_m)
    p7_end()
}

fn test_p7_reg_ortho_bdpt() {
    let xf: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let xf_w: usize = mem.stack(layout.TRANSFORM_SIZE, 16)
    let cam: usize = mem.stack(layout.PBRT_CAMERA_SIZE, 16)
    let film: usize = mem.stack(layout.PBRT_FILM_SIZE, 8)
    let pr_out: usize = mem.stack(layout.VEC2F_SIZE, 4)
    let pdf_pos: usize = mem.stack(4, 4)
    let pdf_dir: usize = mem.stack(4, 4)
    let cws: usize = mem.stack(layout.BDPT_CAMERA_WI_SAMPLE_SIZE, 8)
    let fin: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/reg_ortho_bdpt"))
    let pos: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 3.0 as f32)
    let look: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
    let up: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 1.0 as f32, 0.0 as f32)
    linalg_shims.xform_look_at(pos, look, up, xf)
    let m_val: rec.SquareMatrix4 = codec.read_square_matrix4(xf + layout.TRANSFORM_MATRIX)
    let mi_val: rec.SquareMatrix4 = codec.read_square_matrix4(xf + layout.TRANSFORM_INVERSE)
    codec.write_square_matrix4(xf_w + layout.TRANSFORM_MATRIX, mi_val)
    codec.write_square_matrix4(xf_w + layout.TRANSFORM_INVERSE, m_val)
    let film_init: i32 = film_camera.film_init(film, 100, 100, 0, 0, 100, 100, mem.f32_from_bits(0x7f800000), 0)
    p7_chk(film_init != 0)
    film_camera.camera_init(cam, 1, xf_w, 0.0 as f32, 100, 100, 0.0 as f32, 1000.0 as f32, 0.0 as f32, 1.0 as f32, -1, 1, -2.0 as f32, 2.0 as f32, -2.0 as f32, 2.0 as f32)
    let pf0: rec.Vec2f = rec.Vec2f { x: 25.0 as f32, y: 0.0 }
    let pf: rec.Vec2f = vec.with_vec2f_1(pf0, 75.0 as f32)
    let ray: rec.Ray = film_camera.camera_generate_ray(cam, pf, rec.zero_vec2f(), 0.0 as f32)
    let ro: rec.Vec3f = ray.origin
    let rd: rec.Vec3f = ray.direction
    let we: f32 = bdpt.bdpt_camera_we(cam, film, 0.0, ro, rd, pr_out)
    let pr: rec.Vec2f = codec.read_vec2f(pr_out)
    let adwe: f32 = ffi.fabs_f32(we - 0.0625 as f32)
    let adrx: f32 = ffi.fabs_f32(pr.x - 25.0 as f32)
    let adry: f32 = ffi.fabs_f32(pr.y - 75.0 as f32)
    let ok_we: bool = adwe < 0.001 as f32
    let ok_rx: bool = adrx < 0.001 as f32
    let ok_ry: bool = adry < 0.001 as f32
    p7_chk(ok_we)
    p7_chk(ok_rx)
    p7_chk(ok_ry)
    bdpt.bdpt_camera_pdf_we(cam, film, 0.0, ro, rd, pdf_pos, pdf_dir)
    let pp: f32 = mem.load_f32(pdf_pos)
    let pd: f32 = mem.load_f32(pdf_dir)
    let adpp: f32 = ffi.fabs_f32(pp - 0.0625 as f32)
    let ok_pp: bool = adpp < 0.001 as f32
    let ok_pd: bool = pd == 1.0 as f32
    p7_chk(ok_pp)
    p7_chk(ok_pd)
    let step: rec.Vec3f = linalg_shims.vec3_scale(rd, 2.0 as f32)
    let pt_in: rec.Vec3f = linalg_shims.vec3_add(ro, step)
    let ok_sw: i32 = bdpt.bdpt_camera_sample_wi(cam, film, 0.0, pt_in, rec.zero_vec2f(), cws)
    p7_chk(ok_sw == 1)
    let sw_wi: f32 = mem.load_f32(cws + layout.BDPT_CAMERA_WI_SAMPLE_WEIGHT)
    let sw_pd: f32 = mem.load_f32(cws + layout.BDPT_CAMERA_WI_SAMPLE_PDF)
    let sw_pr: rec.Vec2f = codec.read_vec2f(cws + layout.BDPT_CAMERA_WI_SAMPLE_RASTER)
    let adswi: f32 = ffi.fabs_f32(sw_wi - 0.0625 as f32)
    let adspd: f32 = ffi.fabs_f32(sw_pd - 1.0 as f32)
    let adsx: f32 = ffi.fabs_f32(sw_pr.x - 25.0 as f32)
    let adsy: f32 = ffi.fabs_f32(sw_pr.y - 75.0 as f32)
    let ok_swi: bool = adswi < 0.001 as f32
    let ok_spd: bool = adspd < 0.001 as f32
    let ok_sx: bool = adsx < 0.001 as f32
    let ok_sy: bool = adsy < 0.001 as f32
    p7_chk(ok_swi)
    p7_chk(ok_spd)
    p7_chk(ok_sx)
    p7_chk(ok_sy)
    let pt_beh: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 5.0 as f32)
    let ok_beh: i32 = bdpt.bdpt_camera_sample_wi(cam, film, 0.0, pt_beh, rec.zero_vec2f(), cws)
    film_camera.film_free(film)
    p7_chk(ok_beh == 0)
    let w: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_ortho.pbrt"), mem.literal("LookAt 0 0 3.0  0 0 0  0 1 0\nCamera \"orthographic\" \"float screenwindow\" [ -1.5 1.5 -1.5 1.5 ]\nSampler \"independent\" \"integer pixelsamples\" 64\nIntegrator \"path\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 10 \"integer yresolution\" 10\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0 0.5 1.5 ] \"rgb I\" [ 10 10 10 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.8 0.8 0.8 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -3 -3 -0.5  3 -3 -0.5  3 3 -0.5  -3 3 -0.5 ]\nAttributeEnd\n"))
    p7_chk(w != 0)
    let vp: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_ortho.pbrt"), 0, 64, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let vb: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_ortho.pbrt"), 5, 64, 0, 0.0 as f32, 10, 10, fin, 0, 0)
    let fb: i32 = mem.load_i32(fin)
    p7_chk(fb != 0)
    let vpg: f32 = vp.y
    let ok_op: bool = vpg > 0.1 as f32
    let ok_ob: bool = rel_close(vb.y, vpg, 0.1 as f32)
    p7_chk(ok_op)
    p7_chk(ok_ob)
    p7_end()
}

// v4 CPU, Sobol 8 spp, seed 0. An extra face dimension changes which
// paths reach each strip, even if the overall mean eventually converges.
fn test_p7_lightpath_mesh() {
    let finite: usize = mem.stack(4, 4)
    let left: usize = mem.stack(layout.VEC3F_SIZE, 4)
    let right: usize = mem.stack(layout.VEC3F_SIZE, 4)
    p7_begin(mem.literal("phase7/lightpath_mesh_stream"))
    let img: rec.Vec3f = run_scene_seeded(mem.literal("tests/data/lightpath-mesh.pbrt"), 4, 8, 0, 0.0 as f32, 24, 16, finite, left, right, 0)
    let fin: i32 = mem.load_i32(finite)
    p7_chk(fin != 0)
    let l: rec.Vec3f = codec.read_vec3f(left)
    let r: rec.Vec3f = codec.read_vec3f(right)
    let overall: bool = rel_close(img.y, 0.32413483 as f32, 0.001 as f32)
    let lok: bool = rel_close(l.y, 0.2394455 as f32, 0.001 as f32)
    let rok: bool = rel_close(r.y, 0.28095117 as f32, 0.001 as f32)
    p7_chk(overall)
    p7_chk(lok)
    p7_chk(rok)
    p7_end()
}

fn test_p7_sppm_iso_scaling() {
    let fin1: usize = mem.stack(4, 4)
    let fin5: usize = mem.stack(4, 4)
    p7_begin(mem.literal("phase7/sppm_iso_scaling"))
    let w1: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_iso100.pbrt"), mem.literal("LookAt 0 0 3.2  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"sppm\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8 \"float iso\" 100\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0 0.8 0.5 ] \"rgb I\" [ 4 4 4 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -2 -1  2 -2 -1  2 2 -1  -2 2 -1 ]\nAttributeEnd\n"))
    let w5: i32 = scene_files.write_text(mem.literal("build/test_tmp/pbrt_minst_p7_iso500.pbrt"), mem.literal("LookAt 0 0 3.2  0 0 0  0 1 0\nCamera \"perspective\" \"float fov\" 50\nSampler \"independent\" \"integer pixelsamples\" 4\nIntegrator \"sppm\" \"integer maxdepth\" 4\nFilm \"rgb\" \"integer xresolution\" 8 \"integer yresolution\" 8 \"float iso\" 500\nWorldBegin\nLightSource \"point\" \"point3 from\" [ 0 0.8 0.5 ] \"rgb I\" [ 4 4 4 ]\nAttributeBegin\n  Material \"diffuse\" \"rgb reflectance\" [ 0.7 0.7 0.7 ]\n  Shape \"trianglemesh\" \"integer indices\" [ 0 1 2 0 2 3 ] \"point3 P\" [ -2 -2 -1  2 -2 -1  2 2 -1  -2 2 -1 ]\nAttributeEnd\n"))
    p7_chk((w1 & w5) != 0)
    let c1: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iso100.pbrt"), 7, 4, 2048, 1.0 as f32, 8, 8, fin1, 0, 0)
    let c5: rec.Vec3f = run_scene_int(mem.literal("build/test_tmp/pbrt_minst_p7_iso500.pbrt"), 7, 4, 2048, 1.0 as f32, 8, 8, fin5, 0, 0)
    let f1: i32 = mem.load_i32(fin1)
    let f5: i32 = mem.load_i32(fin5)
    let f1_ok: bool = f1 != 0
    let f5_ok: bool = f5 != 0
    p7_chk(f1_ok)
    p7_chk(f5_ok)
    let g1: f32 = c1.y
    p7_chk(g1 > 0.0625 as f32)
    let er: f32 = c1.x * 5.0 as f32
    let eg: f32 = g1 * 5.0 as f32
    let eb: f32 = c1.z * 5.0 as f32
    let ok_r: bool = rel_close(c5.x, er, 0.001 as f32)
    let ok_g: bool = rel_close(c5.y, eg, 0.001 as f32)
    let ok_b: bool = rel_close(c5.z, eb, 0.001 as f32)
    p7_chk(ok_r)
    p7_chk(ok_g)
    p7_chk(ok_b)
    p7_end()
}

pub fn test_phase7_all() {
    test_p7_bootstrap_sum()
    test_p7_budget()
    test_p7_path_capacity()
    test_p7_hero()
    test_p7_final_surface()
    test_p7_bdpt_dispersion()
    test_p7_medium()
    test_p7_portal_scatter()
    test_p7_unit()
    test_p7_trajectory()
    test_p7_mis_order()
    test_p7_balance()
    test_p7_ply_input_errors()
    test_p7_ply_supported_faces()
    test_p7_ply_edges()
    test_p7_alpha_quadric()
    test_p7_emitter()
    test_p7_hidden()
    test_p7_alpha_emitters()
    test_p7_masked_hit()
    test_p7_gbuffer()
    test_p7_albedo()
    test_p7_strategies()
    test_p7_masked()
    test_p7_origin()
    test_p7_reverse()
    test_p7_seeds()
    test_p7_nested()
    test_p7_wavefront()
    test_p7_camera_bounds()
    test_p7_mlt_streams()
    test_p7_ao()
    test_p7_cornell_basic()
    test_p7_cornell_advanced()
    test_p7_caustic()
    test_p7_edges()
    test_p7_crop_spot_dist()
    test_p7_lightpath_mesh()
    test_p7_mix_iface_mitchell()
    test_p7_phase6_lights_dof()
    test_p7_reg_path_wf_iface()
    test_p7_reg_simplepath_iface()
    test_p7_reg_ortho_bdpt()
    test_p7_sppm_iso_scaling()
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_aoplane.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_cornell.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_caustic.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_infsky.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_empty.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_crop.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_spot.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_dist.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_mixd.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_iface.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_mitch.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_proj.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_gonio.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_portal.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_dof.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_rg.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_as.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_out.pfm"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_sp_iface.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_ortho.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_iso100.pbrt"))
    ffi.lml_fs_remove(mem.literal("build/test_tmp/pbrt_minst_p7_iso500.pbrt"))
}
