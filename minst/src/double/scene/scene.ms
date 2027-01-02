use abi.calls as ffi
use common.image_output
use abi.codec
use abi.layout
use abi.records as rec
use formats.film_exr
use formats.image
use formats.ptex
use numeric.animated
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.spectrum
use render.bvh
use render.bxdf
use render.curves
use render.film_aux
use render.film_camera
use render.light_setup
use render.lights
use render.media
use runtime.args_log
use render.realistic_cam
use std.native as mem
use tables.storage as data

pub fn strdup(s: usize) -> usize {
    let r: usize = ffi.lml_strdup(s)
    return r
}

pub fn path_dirname_alloc(path: usize) -> usize {
    let r: usize = ffi.lml_path_dirname_alloc(path)
    return r
}

pub fn path_join_alloc(dir: usize, rel: usize) -> usize {
    let r: usize = ffi.lml_path_join_alloc(dir, rel)
    return r
}

fn grow_array(arr_p: usize, cnt_p: usize, cap_p: usize, elem_sz: i64) -> usize {
    let arr: usize = mem.load_usize(arr_p)
    let cnt: i32 = mem.load_i32(cnt_p)
    let cap: i32 = mem.load_i32(cap_p)
    if cnt < 0 {
        return 0
    }
    let need0: bool = cnt >= cap
    var cur_arr: usize = 0
    if need0 || (arr == 0) {
        if cap >= 1073741823 {
            return 0
        }
        let is_z: bool = cap <= 0
        let ncap: i32 = if is_z { 16 } else { cap << 1 }
        let mul_r: rec.I64FlagResult = vec.umul_with_overflow_i64(ncap as u32 as i64, elem_sz)
        let nbytes: i64 = mul_r.value
        if mul_r.flag {
            return 0
        }
        let narr: usize = ffi.lml_alloc_zero_with_hugepage_hint(nbytes)
        if narr == 0 {
            return 0
        }
        let has_old: bool = arr != 0
        if has_old && (cnt > 0) {
            mem.copy(narr, arr, (cnt as u32 as i64 * elem_sz) as usize)
        }
        ffi.lml_free(arr)
        mem.store_usize(arr_p, narr)
        mem.store_i32(cap_p, ncap)
        cur_arr = narr
    } else {
        cur_arr = arr
    }
    if cur_arr == 0 {
        return 0
    }
    mem.store_i32(cnt_p, cnt + 1)
    return cur_arr + (cnt as u32 as i64 * elem_sz) as usize
}

pub fn scene_jitter_disabled(sc: usize, mask: i32) -> bool {
    let flags: i32 = mem.load_i32(sc + layout.PBRT_SCENE_DISABLED_JITTER_MASK)
    return (flags & mask) != 0
}

// Return offset relative to the pixel center, filter weight, time and lens.
// v4 GetCameraSample consumes all dimensions even with pixel jitter disabled.
pub fn scene_camera_sample(sc: usize, samp: usize, filter_value: usize) -> rec.CameraSample {
    let weight: usize = mem.stack(8, 8)
    let u: rec.Vec2f = film_camera.sampler_get_pixel_2d(samp)
    let offset: rec.Vec2f = film_camera.filter_sample(filter_value, u, weight)
    let w: f64 = mem.load_f64(weight)
    let time: f64 = film_camera.sampler_get_1d(samp)
    let lens: rec.Vec2f = film_camera.sampler_get_2d(samp)
    let fixed: bool = scene_jitter_disabled(sc, 1)
    if fixed {
        return rec.CameraSample { offset: rec.zero_vec2f(), weight: 1.0, time: 0.5, lens: rec.Vec2f { x: 0.5, y: 0.5 } }
    }
    let a: rec.CameraSample = rec.CameraSample { offset, weight: 0.0, time: 0.0, lens: rec.zero_vec2f() }
    let b: rec.CameraSample = vec.with_camera_sample_1(a, w)
    let c: rec.CameraSample = vec.with_camera_sample_2(b, time)
    let d: rec.CameraSample = vec.with_camera_sample_3(c, lens)
    return d
}

// Scene fields 45..47: randomization, requested grid width (0 = factor spp), no jitter.
pub fn scene_init_sampler(sc: usize, samp: usize, kind: i32, spp: i32, seed: i32) {
    let mode: i32 = mem.load_i32(sc + layout.PBRT_SCENE_RANDOMIZATION)
    let nx: i32 = mem.load_i32(sc + layout.PBRT_SCENE_GRID_WIDTH)
    let nj: i32 = mem.load_i32(sc + layout.PBRT_SCENE_DISABLE_STRATIFIED_JITTER)
    film_camera.sampler_init_config(samp, kind, spp, seed, mode, nx, nj)
}

// Report the effective count once per render, not once per sampler clone.
fn warn_zsobol_count(requested: i32, actual: i32) {
    let buf = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(buf)
    let prefix = ffi.lml_buf_push_cstr(buf, mem.literal("ZSobolSampler requires a power-of-two sample count. Requested "))
    ffi.lml_fmt_i64(buf, requested as i64)
    let separator = ffi.lml_buf_push_cstr(buf, mem.literal(" samples per pixel, using "))
    ffi.lml_fmt_i64(buf, actual as i64)
    let dot = ffi.lml_buf_push_u8(buf, 46)
    let end = ffi.lml_buf_push_u8(buf, 0)
    if (prefix & separator & dot & end) != 0 {
        args_log.warn(mem.load_usize(buf + layout.LML_BYTE_BUF_DATA))
    }
    ffi.lml_buf_free(buf)
}

// Apply command-line overrides after selecting the last sampler and
// integrator. IndependentSampler keeps its count even in quick renders.
// MLT uses mutations per pixel in this slot instead of sampler dimensions.
pub fn apply_sampling_options(sc: usize, requested: i32, quick: bool) {
    let slot = sc + layout.PBRT_SCENE_SPP
    let sampler = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let integrator = mem.load_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND)
    let wavefront = mem.load_i32(sc + layout.PBRT_SCENE_USE_WAVEFRONT) != 0
    var count = mem.load_i32(slot)
    if requested > 0 {
        count = requested
        mem.store_i32(sc + layout.PBRT_SCENE_GRID_WIDTH, 0)
    }
    if integrator == 8 && !wavefront {
        if quick {
            let bootstrap = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT)
            mem.store_i32(sc + layout.PBRT_SCENE_EXTRA_INT, if bootstrap < 16 { 1 } else { bootstrap / 16 })
            count = if count < 16 { 1 } else { count / 16 }
        }
    } else {
        if quick && sampler != 1 {
            count = 1
            mem.store_i32(sc + layout.PBRT_SCENE_GRID_WIDTH, 0)
        }
        let actual = film_camera.effective_spp(sampler, count)
        if actual != count {
            warn_zsobol_count(count, actual)
        }
        count = actual
    }
    mem.store_i32(slot, count)
}

pub fn scene_init(sc: usize) {
    let def_mat: usize = mem.stack(layout.PBRT_MATERIAL_SIZE, 8)
    let id_xf: usize = mem.stack(layout.TRANSFORM_SIZE, 32)
    mem.fill(sc, 0, layout.PBRT_SCENE_SIZE as i64 as usize)
    let f1: usize = sc + layout.PBRT_SCENE_FILM
    mem.store_i32(sc + layout.PBRT_SCENE_CHAINS_OR_PERMUTATION_SEED, 1000)
    mem.store_f64(sc + layout.PBRT_SCENE_LARGE_STEP_PROBABILITY, (0.3 as f32) as f64)
    mem.store_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND, 0)
    mem.store_i32(sc + layout.PBRT_SCENE_SPP, 16)
    mem.store_i32(sc + layout.PBRT_SCENE_RANDOMIZATION, 2)
    mem.store_i32(sc + layout.PBRT_SCENE_INTEGRATOR_KIND, 1)
    mem.store_i32(sc + layout.PBRT_SCENE_MAX_DEPTH, 5)
    mem.store_i32(sc + layout.PBRT_SCENE_LIGHT_SAMPLER_KIND, 2)
    let out_s: usize = strdup(mem.literal("pbrt.exr"))
    let dir_s: usize = strdup(mem.literal("."))
    mem.store_usize(sc + layout.PBRT_SCENE_OUTPUT_FILENAME, out_s)
    mem.store_usize(sc + layout.PBRT_SCENE_BASE_DIR, dir_s)
    mem.store_i32(f1 + layout.PBRT_FILM_WIDTH, 1280)
    mem.store_i32(f1 + layout.PBRT_FILM_HEIGHT, 720)
    mem.store_i32(f1 + layout.PBRT_FILM_X1, 1280)
    mem.store_i32(f1 + layout.PBRT_FILM_Y1, 720)
    mem.store_f64(f1 + layout.PBRT_FILM_MAX_COMPONENT, mem.f64_from_bits(0x7ff0000000000000))
    film_camera.filter_init_default(f1 + layout.PBRT_FILM_PIXEL_FILTER)
    linalg_shims.xform_identity(id_xf)
    film_camera.camera_init(sc + layout.PBRT_SCENE_CAMERA, 0, id_xf, 90.0, 1280, 720, 0.0, 1000000.0, 0.0, 1.0, -1, 0, -1.0, 1.0, -1.0, 1.0)
    mem.fill(def_mat, 0, layout.PBRT_MATERIAL_SIZE as i64 as usize)
    mem.store_i32(def_mat + layout.PBRT_MATERIAL_TEXTURE0, -1)
    mem.store_i32(def_mat + layout.PBRT_MATERIAL_TEXTURE1, -1)
    mem.store_i32(def_mat + layout.PBRT_MATERIAL_TEXTURE2, -1)
    let grey: rec.Vec3f = linalg_shims.vec3_make(0.5, 0.5, 0.5)
    codec.write_vec3f(def_mat + layout.PBRT_MATERIAL_RGB0, grey)
    mem.store_f64(def_mat + layout.PBRT_MATERIAL_ETA, 1.5)
    mem.store_i32(def_mat + layout.PBRT_MATERIAL_REMAP_ROUGHNESS, 1)
    scene_add_material(sc, def_mat)
}

// Metadata-free RGB formats store sRGB primaries. The film image uses
// float channels even when the color transform runs in double precision.
fn film_image_to_srgb(img: usize, cs: usize, srgb: usize) {
    let transform = mem.stack(layout.SQUARE_MATRIX3_SIZE, 16)
    linalg_shims.mat3_mul(srgb + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, cs + layout.RGB_COLOR_SPACE_XYZ_FROM_RGB, transform)
    let pixels = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    let bytes = mem.load_i64(img + layout.PBRT_IMAGE_BYTES) as usize
    var off: usize = 0
    while off < bytes {
        let p = pixels + off
        let r = mem.load_f32(p) as f64
        let g = mem.load_f32(p + 4) as f64
        let b = mem.load_f32(p + 8) as f64
        let v = linalg_shims.vec3_make(r, g, b)
        let rgb = linalg_shims.mat3_mul_vec3(transform, v)
        mem.store_f32(p, rgb.x as f32)
        mem.store_f32(p + 4, rgb.y as f32)
        mem.store_f32(p + 8, rgb.z as f32)
        off = off + 12
    }
}

// Only the writer owns this temporary linear Float RGB image. Pack it forward
// in place: a HALF store never overlaps a future Float load. Leave the film,
// display and general-purpose image I/O at their original precision.
fn pack_film_half(img: usize) {
    let fmt: usize = img + layout.PBRT_IMAGE_FORMAT
    let size: usize = img + layout.PBRT_IMAGE_BYTES
    let pixels: usize = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    let bytes: i64 = mem.load_i64(size)
    let count: i64 = (bytes as u64 >> 2 as u64) as i64
    var i: i64 = 0
    var clamped: bool = false
    while i != count {
        let x: f32 = mem.load_f32(pixels + i as usize * 4)
        let over: bool = x > 65504.0 as f32
        let bounded: f32 = if over { 65504.0 as f32 } else { x }
        mem.store_i16(pixels + i as usize * 2, ffi.lml_f32_to_half(bounded))
        let any_value: bool = clamped || over
        let next: i64 = i + 1
        i = next
        clamped = any_value
    }
    let half_bytes: i64 = (bytes as u64 >> 1 as u64) as i64
    mem.store_i32(fmt, 1)
    mem.store_i64(size, half_bytes)
    if !clamped {
        return
    }
    args_log.warn(mem.literal("Pixel values clamped to maximum fp16 value."))
}

// Resolve --outfile before selecting EXR precision, for every integrator.
pub fn scene_write_film(sc: usize, override: usize, splat_scale: f64) -> i32 {
    return scene_write_image(sc, override, splat_scale, false)
}

// SPPM reconstructs RGB directly instead of sampling a film. As in v4's
// SPPMIntegrator::Render, it writes a FLOAT RGB image, not empty aux planes.
pub fn scene_write_sppm(sc: usize, override: usize) -> i32 {
    return scene_write_image(sc, override, 1.0, true)
}

fn scene_write_image(sc: usize, override: usize, splat_scale: f64, sppm: bool) -> i32 {
    let path = if override != 0 { override } else { mem.load_usize(sc + layout.PBRT_SCENE_OUTPUT_FILENAME) }
    let reason = film_write_error(sc, path, splat_scale, sppm)
    if reason != 0 {
        image_output.report(path, reason)
    }
    return (reason == 0) as i32
}

fn film_write_error(sc: usize, path: usize, splat_scale: f64, sppm: bool) -> usize {
    let img: usize = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let md: usize = mem.stack(layout.LML_EXR_METADATA_SIZE, 8)
    if path == 0 {
        return mem.literal("missing output filename")
    }
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let rc: i32 = film_camera.film_to_image(film, splat_scale, img)
    if rc == 0 {
        return mem.literal("film conversion failed")
    }
    let spp: i32 = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let exr = image.image_is_exr(path)
    let view = mem.stack(64, 16)
    let projection = mem.stack(64, 16)
    let has_ndc = exr && animated.camera_metadata(sc + layout.PBRT_SCENE_CAMERA, view, projection)
    let camera: usize = if exr { view } else { 0 }
    let ndc: usize = if has_ndc { projection } else { 0 }
    if !sppm {
        let flags: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
        let savefp16: bool = (flags & 8) == 0
        if !((flags & 7) == 0) {
            if !exr {
                ffi.lml_img_free(img)
                return mem.literal("G-buffer and spectral films require EXR output")
            }
            let written = film_exr.film_write_aux_error(path, film, img, splat_scale, savefp16, spp, camera, ndc)
            ffi.lml_img_free(img)
            return written
        }
        if savefp16 && exr {
            pack_film_half(img)
        }
    }
    codec.write_lml_exr_metadata(md, rec.zero_lml_exr_metadata())
    let origin: rec.I32x2 = codec.read_i32x2(film + layout.PBRT_FILM_X0)
    let full: rec.I32x2 = codec.read_i32x2(film)
    let extent: rec.I32x2 = codec.read_i32x2(img)
    let ones: rec.I32x2 = vec.sub_i32x2(vec.add_i32x2(origin, extent), rec.I32x2 { x: 1, y: 1 })
    let last: rec.I32x2 = vec.sub_i32x2(full, rec.I32x2 { x: 1, y: 1 })
    let dw: usize = md + layout.LML_EXR_METADATA_DATA_WINDOW
    codec.write_i32x2(dw, origin)
    codec.write_i32x2(dw + 8, ones)
    codec.write_i32x2(md + layout.LML_EXR_METADATA_DISPLAY_WINDOW + 8, last)
    let time: f64 = image.film_render_time()
    mem.store_f32(md + layout.LML_EXR_METADATA_RENDER_TIME, time as f32)
    mem.store_i32(md + layout.LML_EXR_METADATA_SAMPLES_PER_PIXEL, spp)
    let cs: usize = mem.load_usize(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE)
    let srgb: usize = spectrum.colorspace_srgb()
    let known: bool = cs != 0
    var bits: i32 = 0
    let wide = known && (cs != srgb)
    if wide && !exr {
        film_image_to_srgb(img, cs, srgb)
    }
    if wide && exr {
        let dst: usize = md + layout.LML_EXR_METADATA_CHROMATICITIES
        let cd0: f64 = mem.load_f64(cs)
        let cd1: f64 = mem.load_f64(cs + 8)
        let cd2: f64 = mem.load_f64(cs + 16)
        let cd3: f64 = mem.load_f64(cs + 24)
        let cd4: f64 = mem.load_f64(cs + 32)
        let cd5: f64 = mem.load_f64(cs + 40)
        let cd6: f64 = mem.load_f64(cs + 48)
        let cd7: f64 = mem.load_f64(cs + 56)
        mem.store_f32(dst, cd0 as f32)
        mem.store_f32(dst + 4, cd1 as f32)
        mem.store_f32(dst + 8, cd2 as f32)
        mem.store_f32(dst + 12, cd3 as f32)
        mem.store_f32(dst + 16, cd4 as f32)
        mem.store_f32(dst + 20, cd5 as f32)
        mem.store_f32(dst + 24, cd6 as f32)
        mem.store_f32(dst + 28, cd7 as f32)
        bits = 31
    } else {
        bits = 27
    }
    mem.store_i32(md, bits)
    let result = image.image_write_error(path, img, md, camera, ndc)
    ffi.lml_img_free(img)
    return result
}

pub fn scene_add_mesh(sc: usize, mesh: usize) -> i32 {
    let np: usize = sc + layout.PBRT_SCENE_N_MESHES
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_TRI_MESH_SIZE as i64
    let slot: usize = grow_array(sc + layout.PBRT_SCENE_MESHES, np, sc + layout.PBRT_SCENE_CAP_MESHES, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, mesh, sz as usize)
    let others = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
    let segments = mem.load_i32(sc + layout.PBRT_SCENE_N_CURVES)
    mem.store_i32(slot + layout.PBRT_TRI_MESH_ORDER, idx + others + segments + 1)
    return idx
}

pub fn scene_add_texture(sc: usize, tex: usize) -> i32 {
    let np: usize = sc + layout.PBRT_SCENE_N_TEXTURES
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_TEXTURE_SIZE as i64
    let slot: usize = grow_array(sc + layout.PBRT_SCENE_TEXTURES, np, sc + layout.PBRT_SCENE_CAP_TEXTURES, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, tex, sz as usize)
    return idx
}

pub fn scene_add_material(sc: usize, mat: usize) -> i32 {
    let np: usize = sc + layout.PBRT_SCENE_N_MATERIALS
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_MATERIAL_SIZE as i64
    let slot: usize = grow_array(sc + layout.PBRT_SCENE_MATERIALS, np, sc + layout.PBRT_SCENE_CAP_MATERIALS, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, mat, sz as usize)
    return idx
}

pub fn scene_add_light(sc: usize, light: usize) -> i32 {
    let np: usize = sc + layout.PBRT_SCENE_N_LIGHTS
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_LIGHT_SIZE as i64
    let slot: usize = grow_array(sc + layout.PBRT_SCENE_LIGHTS, np, sc + layout.PBRT_SCENE_CAP_LIGHTS, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, light, sz as usize)
    return idx
}

pub fn scene_add_image(sc: usize, img_ptr: usize) -> i32 {
    let np: usize = sc + layout.PBRT_SCENE_N_IMAGES
    let idx: i32 = mem.load_i32(np)
    let slot: usize = grow_array(sc + layout.PBRT_SCENE_IMAGES, np, sc + layout.PBRT_SCENE_CAP_IMAGES, 8)
    if slot == 0 {
        return -1
    }
    mem.store_usize(slot, img_ptr)
    return idx
}

pub fn scene_add_medium(sc: usize, med: usize) -> i32 {
    let np: usize = sc + layout.PBRT_SCENE_N_MEDIA
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_MEDIUM_SIZE as i64
    let slot: usize = grow_array(sc + layout.PBRT_SCENE_MEDIA, np, sc + layout.PBRT_SCENE_CAP_MEDIA, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, med, sz as usize)
    return idx
}

fn scene_add_curve(sc: usize, curve: usize) -> i32 {
    let id: i32 = scene_add_curve_parent(sc, curve, 0)
    return id
}

pub fn scene_add_curve_parent(sc: usize, curve: usize, depth: i32) -> i32 {
    let idx: i32 = curves.curve_append(sc + layout.PBRT_SCENE_CURVES, sc + layout.PBRT_SCENE_N_CURVES, sc + layout.PBRT_SCENE_N_CURVE_PARENTS, curve, depth)
    return idx
}

pub fn scene_add_shape(sc: usize, shape: usize) -> i32 {
    let np: usize = sc + layout.PBRT_SCENE_N_SHAPES
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_SHAPE_SIZE as i64
    let slot: usize = grow_array(sc + layout.PBRT_SCENE_SHAPES, np, sc + layout.PBRT_SCENE_CAP_SHAPES, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, shape, sz as usize)
    let others = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
    let segments = mem.load_i32(sc + layout.PBRT_SCENE_N_CURVES)
    mem.store_i32(slot + layout.PBRT_SHAPE_ORDER, idx + others + segments + 1)
    return idx
}

// The list head follows the 24 bytes reserved for accelerator settings.
const ACCEL_SETTINGS_SIZE: usize = 24

fn ensure_scene_aux(sc: usize) -> usize {
    let ap: usize = sc + layout.PBRT_SCENE_ACCEL_AUX
    let cur: usize = mem.load_usize(ap)
    if cur != 0 {
        return cur
    }
    let aux: usize = ffi.lml_alloc_zero_with_hugepage_hint((layout.PBRT_SCENE_AUX_SIZE + ACCEL_SETTINGS_SIZE) as i64 + 8)
    if aux == 0 {
        return 0
    }
    mem.store_usize(ap, aux)
    return aux
}

// All patches from one Shape borrow the same scene-owned distribution.
pub fn patch_distribution(sc: usize, weights: usize, w: i32, h: i32) -> usize {
    let aux = ensure_scene_aux(sc)
    if aux == 0 { return 0 }
    let node = ffi.lml_alloc_zero_with_hugepage_hint(layout.PIECEWISE_CONSTANT2D_SIZE as i64 + 8)
    if node == 0 { return 0 }
    let dist = node + 8
    if light_setup.pc2d_init(dist, weights, w, h) == 0 {
        ffi.lml_free(node)
        return 0
    }
    mem.store_usize(node, mem.load_usize(aux + layout.PBRT_SCENE_AUX_SIZE + ACCEL_SETTINGS_SIZE))
    mem.store_usize(aux + layout.PBRT_SCENE_AUX_SIZE + ACCEL_SETTINGS_SIZE, node)
    return dist
}

// The private tail of the scene-owned allocation stores the accelerator
// settings independently of the parser's temporary parameter arena.
pub fn set_accelerator(sc: usize, kind: i32, limit: i32, depth: i32, isect: i32, traversal: i32, bonus: f64) -> bool {
    let aux: usize = ensure_scene_aux(sc)
    if aux == 0 { return false }
    mem.store_i32(sc + layout.PBRT_SCENE_ACCEL_KIND, kind)
    let settings: usize = aux + layout.PBRT_SCENE_AUX_SIZE
    mem.store_i32(settings, limit)
    mem.store_i32(settings + 4, depth)
    mem.store_i32(settings + 8, isect)
    mem.store_i32(settings + 12, traversal)
    mem.store_f64(settings + 16, bonus)
    return true
}

pub fn scene_blackbody(sc: usize, temperature: f64) -> usize {
    let aux: usize = ensure_scene_aux(sc)
    if aux == 0 {
        return 0
    }
    let headp: usize = aux + layout.PBRT_SCENE_AUX_CURVE_STORE
    let head: usize = mem.load_usize(headp)
    var node: usize = head
    var exit_search: i32 = 0
    loop {
        if node == 0 {
            exit_search = 0
            break
        }
        let t: f64 = mem.load_f64(node + layout.PBRT_EMISSION_TABLE)
        let pos: bool = t >= 0.0
        if pos && (t == temperature) {
            exit_search = 1
            break
        }
        let next: usize = mem.load_usize(node)
        node = next
    }
    if exit_search != 0 {
        return node
    }
    let table: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.PBRT_EMISSION_SIZE as i64)
    if table == 0 {
        return 0
    }
    var i: i64 = 0
    var sum: f64 = 0.0
    var max: f64 = 0.0
    var y: f64 = 0.0
    var peak: f64 = 0.0
    loop {
        let v: f64 = spectrum.blackbody_normalized((i + 360) as u64 as f64, temperature)
        mem.store_f64(table + layout.PBRT_EMISSION_VALUES + i as usize * 8, v)
        let w: f64 = mem.load_f64(data.spec_cie_y() + i as usize * 8)
        y = sum + (w * v)
        peak = if v > max { v } else { max }
        let inc: i64 = i + 1
        if !(inc as u64 < 471 as u64) {
            break
        }
        i = inc
        sum = y
        max = peak
    }
    mem.store_usize(table, head)
    mem.store_f64(table + layout.PBRT_EMISSION_TABLE, temperature)
    mem.store_f64(table + layout.PBRT_EMISSION_LUMINANCE, y)
    mem.store_f64(table + layout.PBRT_EMISSION_PEAK, peak)
    mem.store_usize(headp, table)
    return table
}

// Tabulate interleaved (lambda, value) pairs at 360..830 nm into an immutable
// scene-owned PbrtEmission table (key = -1.0 so blackbody cache ignores it).
// Mode 0 uses the supplied knots, 1 extends named spectra, 2 also normalizes named illuminants.
pub fn scene_emission_pairs(sc: usize, pairs: usize, nfloats: i32, mode: i32) -> usize {
    let bad_p: bool = pairs == 0
    let bad_n: bool = nfloats < 2
    let bad_odd: bool = (nfloats & 1) != 0
    if (bad_p || bad_n) || bad_odd {
        return 0
    }
    let aux: usize = ensure_scene_aux(sc)
    if aux == 0 {
        return 0
    }
    let headp: usize = aux + layout.PBRT_SCENE_AUX_CURVE_STORE
    let head: usize = mem.load_usize(headp)
    let table: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.PBRT_EMISSION_SIZE as i64)
    let oom: bool = table == 0
    let use_clamped: bool = mode != 0
    let do_norm: i32 = if mode == 2 { 1 } else { 0 }
    let scale = spectrum.interleaved_scale(pairs, nfloats, do_norm)
    if oom {
        return 0
    }
    var i: i64 = 0
    var sum: f64 = 0.0
    var max: f64 = 0.0
    var y: f64 = 0.0
    var peak: f64 = 0.0
    loop {
        let lambda: f64 = (i + 360) as u64 as f64
        var v: f64 = 0.0
        if use_clamped {
            let vc: f64 = spectrum.scaled_interleaved_eval(pairs, nfloats, lambda, scale)
            v = vc
        } else {
            let vz: f64 = spectrum.piecewise_linear_eval(pairs, nfloats, lambda)
            v = vz
        }
        mem.store_f64(table + layout.PBRT_EMISSION_VALUES + i as usize * 8, v)
        let w: f64 = mem.load_f64(data.spec_cie_y() + i as usize * 8)
        y = sum + (w * v)
        peak = if v > max { v } else { max }
        let inc: i64 = i + 1
        if !(inc as u64 < 471 as u64) {
            break
        }
        i = inc
        sum = y
        max = peak
    }
    mem.store_usize(table, head)
    mem.store_f64(table + layout.PBRT_EMISSION_TABLE, -1.0)
    mem.store_f64(table + layout.PBRT_EMISSION_LUMINANCE, y)
    mem.store_f64(table + layout.PBRT_EMISSION_PEAK, peak)
    mem.store_usize(headp, table)
    return table
}

fn scene_fnv1a_32(s: usize) -> i32 {
    var i: i64 = 0
    var h: i32 = -2128831035
    loop {
        let c: u8 = mem.load_u8(s + i as usize)
        if c == 0 {
            break
        }
        let h2: i32 = (h ^ c as i32) * 16777619
        let i1: i64 = i + 1
        i = i1
        h = h2
    }
    return h
}

// Insert or overwrite (so latest duplicate ObjectBegin name wins) proto index+1 into open-addressing hash table
fn proto_ht_upsert(ht: usize, mask: i32, prs: usize, name: usize, idx_p1: i32) {
    let h: i32 = scene_fnv1a_32(name)
    let pos0: i32 = h & mask
    var pos: i32 = pos0
    var slp: usize = 0
    loop {
        slp = ht + pos as u32 as i64 as usize * 4
        let slv: i32 = mem.load_i32(slp)
        if slv == 0 {
            break
        }
        let pr: usize = mem.load_usize(prs + (slv - 1) as u32 as i64 as usize * 8)
        if pr != 0 {
            let pn: usize = mem.load_usize(pr + layout.PBRT_PROTO_NAME)
            if pn != 0 {
                let eq: i32 = ffi.lml_str_eq(pn, name)
                if eq != 0 {
                    break
                }
            }
        }
        let pos_n: i32 = (pos + 1) & mask
        pos = pos_n
    }
    mem.store_i32(slp, idx_p1)
}

pub fn scene_begin_proto(sc: usize, name: usize) -> usize {
    if sc == 0 {
        return 0
    }
    let aux: usize = ensure_scene_aux(sc)
    if aux == 0 {
        return 0
    }
    let pr: usize = ffi.lml_alloc_zero_with_hugepage_hint(layout.PBRT_PROTO_SIZE as i64)
    if pr == 0 {
        return 0
    }
    var visit_grow_pr: bool = false
    var nm_saved: usize = 0
    if name != 0 {
        let dup: usize = strdup(name)
        if dup != 0 {
            mem.store_usize(pr + layout.PBRT_PROTO_NAME, dup)
            nm_saved = dup
            visit_grow_pr = true
        }
    } else {
        nm_saved = 0
        visit_grow_pr = true
    }
    if visit_grow_pr {
        let pap: usize = aux + layout.PBRT_SCENE_AUX_PROTOTYPES
        let pnp: usize = aux + layout.PBRT_SCENE_AUX_N_PROTOTYPES
        let slot: usize = grow_array(pap, pnp, aux + layout.PBRT_SCENE_AUX_CAP_PROTOTYPES, 8)
        if slot != 0 {
            mem.store_usize(slot, pr)
            if nm_saved == 0 {
                return pr
            }
            let prs_cur: usize = mem.load_usize(pap)
            let n_prs: i32 = mem.load_i32(pnp)
            let htp: usize = aux + layout.PBRT_SCENE_AUX_PROTOTYPE_HASH
            let hcp: usize = aux + layout.PBRT_SCENE_AUX_HASH_CAPACITY
            let ht: usize = mem.load_usize(htp)
            let hcap: i32 = mem.load_i32(hcp)
            let load2: i32 = n_prs << 1
            let ht_n: bool = ht == 0
            if !(ht_n || (load2 > hcap)) {
                proto_ht_upsert(ht, hcap - 1, prs_cur, nm_saved, n_prs)
                return pr
            }
            if hcap >= 268435456 {
                return pr
            }
            let hc_z: bool = hcap <= 0
            let nhc0: i32 = if hc_z { 32 } else { hcap << 1 }
            var nhc: i32 = nhc0
            while !(nhc >= load2) {
                let nhc_n: i32 = nhc << 1
                nhc = nhc_n
            }
            let nht: usize = ffi.lml_alloc_zero_with_hugepage_hint(nhc as u32 as i64 << 2)
            if nht == 0 {
                return pr
            }
            let nmask: i32 = nhc - 1
            var ri: i32 = 0
            while !(ri >= n_prs) {
                let rpr: usize = mem.load_usize(prs_cur + ri as u32 as i64 as usize * 8)
                if rpr != 0 {
                    let rnm: usize = mem.load_usize(rpr + layout.PBRT_PROTO_NAME)
                    if rnm != 0 {
                        proto_ht_upsert(nht, nmask, prs_cur, rnm, ri + 1)
                    }
                }
                let ri1: i32 = ri + 1
                ri = ri1
            }
            ffi.lml_free(ht)
            mem.store_usize(htp, nht)
            mem.store_i32(hcp, nhc)
            return pr
        }
        ffi.lml_free(nm_saved)
    }
    ffi.lml_free(pr)
    return 0
}

pub fn proto_add_mesh(proto: usize, mesh: usize) -> i32 {
    let b0: bool = proto == 0
    if b0 || (mesh == 0) {
        return -1
    }
    let np: usize = proto + layout.PBRT_PROTO_N_MESHES
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_TRI_MESH_SIZE as i64
    let slot: usize = grow_array(proto + layout.PBRT_PROTO_MESHES, np, proto + layout.PBRT_PROTO_CAP_MESHES, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, mesh, sz as usize)
    let others = mem.load_i32(proto + layout.PBRT_PROTO_N_SHAPES)
    let segments = mem.load_i32(proto + layout.PBRT_PROTO_N_CURVES)
    mem.store_i32(slot + layout.PBRT_TRI_MESH_ORDER, idx + others + segments + 1)
    return idx
}

pub fn proto_add_shape(proto: usize, shape: usize) -> i32 {
    let b0: bool = proto == 0
    if b0 || (shape == 0) {
        return -1
    }
    let np: usize = proto + layout.PBRT_PROTO_N_SHAPES
    let idx: i32 = mem.load_i32(np)
    let sz: i64 = layout.PBRT_SHAPE_SIZE as i64
    let slot: usize = grow_array(proto + layout.PBRT_PROTO_SHAPES, np, proto + layout.PBRT_PROTO_CAP_SHAPES, sz)
    if slot == 0 {
        return -1
    }
    mem.copy(slot, shape, sz as usize)
    let others = mem.load_i32(proto + layout.PBRT_PROTO_N_MESHES)
    let segments = mem.load_i32(proto + layout.PBRT_PROTO_N_CURVES)
    mem.store_i32(slot + layout.PBRT_SHAPE_ORDER, idx + others + segments + 1)
    return idx
}

fn proto_add_curve(proto: usize, curve: usize) -> i32 {
    let id: i32 = proto_add_curve_parent(proto, curve, 0)
    return id
}

pub fn proto_add_curve_parent(proto: usize, curve: usize, depth: i32) -> i32 {
    let b0: bool = proto == 0
    if b0 || (curve == 0) {
        return -1
    }
    let idx: i32 = curves.curve_append(proto + layout.PBRT_PROTO_CURVES, proto + layout.PBRT_PROTO_N_CURVES, proto + layout.PBRT_PROTO_N_CURVE_PARENTS, curve, depth)
    return idx
}

pub fn proto_finalize(proto: usize, textures: usize) -> i32 {
    if proto == 0 {
        return 0
    }
    let bvh_2: usize = proto + layout.PBRT_PROTO_BVH
    let ltp: usize = proto + layout.PBRT_PROTO_LAST_TEXTURES
    let ibp: usize = proto + layout.PBRT_PROTO_IS_BUILT
    bvh.bvh_free(bvh_2)
    let meshes: usize = mem.load_usize(proto + layout.PBRT_PROTO_MESHES)
    let n_meshes: i32 = mem.load_i32(proto + layout.PBRT_PROTO_N_MESHES)
    let shapes: usize = mem.load_usize(proto + layout.PBRT_PROTO_SHAPES)
    let n_shapes: i32 = mem.load_i32(proto + layout.PBRT_PROTO_N_SHAPES)
    let curves_2: usize = mem.load_usize(proto + layout.PBRT_PROTO_CURVES)
    let n_curves: i32 = mem.load_i32(proto + layout.PBRT_PROTO_N_CURVES)
    let children = mem.load_usize(proto + layout.PBRT_PROTO_CHILDREN)
    let count = mem.load_i32(proto + layout.PBRT_PROTO_N_CHILDREN)
    // BVHAggregate defaults to one primitive per SAH leaf inside prototypes.
    // The world accelerator's separate leaf limit would change tie ordering.
    let ok_value: i32 = bvh.bvh_build_config(bvh_2, meshes, n_meshes, shapes, n_shapes, curves_2, n_curves, children, count, textures, 1, 0)
    if ok_value == 0 {
        mem.store_i32(ibp, 0)
        return 0
    }
    mem.store_usize(ltp, textures)
    mem.store_i32(ibp, 1)
    return ok_value
}

pub fn scene_find_proto(sc: usize, name: usize) -> usize {
    let b0: bool = sc == 0
    if b0 || (name == 0) {
        return 0
    }
    let aux: usize = mem.load_usize(sc + layout.PBRT_SCENE_ACCEL_AUX)
    if aux == 0 {
        return 0
    }
    let prs: usize = mem.load_usize(aux + layout.PBRT_SCENE_AUX_PROTOTYPES)
    let n_prs: i32 = mem.load_i32(aux + layout.PBRT_SCENE_AUX_N_PROTOTYPES)
    let ht: usize = mem.load_usize(aux + layout.PBRT_SCENE_AUX_PROTOTYPE_HASH)
    let hcap: i32 = mem.load_i32(aux + layout.PBRT_SCENE_AUX_HASH_CAPACITY)
    let no_prs: bool = prs == 0
    if no_prs || (n_prs <= 0) {
        return 0
    }
    let has_ht: bool = ht != 0
    if !(has_ht && (hcap > 0)) {
        let start: i32 = n_prs - 1
        var i: i32 = start
        var exit_loop: i32 = 0
        var pr: usize = 0
        loop {
            if i < 0 {
                exit_loop = 0
                break
            }
            pr = mem.load_usize(prs + i as i64 as usize * 8)
            if pr != 0 {
                let pn: usize = mem.load_usize(pr + layout.PBRT_PROTO_NAME)
                if pn != 0 {
                    let eq: i32 = ffi.lml_str_eq(pn, name)
                    if eq != 0 {
                        exit_loop = 1
                        break
                    }
                }
            }
            let im1: i32 = i - 1
            i = im1
        }
        return if exit_loop == 0 { 0 } else { pr }
    }
    let mask: i32 = hcap - 1
    let h: i32 = scene_fnv1a_32(name)
    let pos0: i32 = h & mask
    var pos: i32 = pos0
    var exit_ht_loop: i32 = 0
    var hpr: usize = 0
    loop {
        let slv: i32 = mem.load_i32(ht + pos as u32 as i64 as usize * 4)
        if slv == 0 {
            exit_ht_loop = 0
            break
        }
        hpr = mem.load_usize(prs + (slv - 1) as u32 as i64 as usize * 8)
        if hpr != 0 {
            let hpn: usize = mem.load_usize(hpr + layout.PBRT_PROTO_NAME)
            if hpn != 0 {
                let heq: i32 = ffi.lml_str_eq(hpn, name)
                if heq != 0 {
                    exit_ht_loop = 1
                    break
                }
            }
        }
        let pos_n: i32 = (pos + 1) & mask
        pos = pos_n
    }
    return if exit_ht_loop == 0 { 0 } else { hpr }
}

pub fn scene_add_instance(sc: usize, proto: usize, worldFromObj: usize, swaps_handedness: i32) -> i32 {
    return scene_add_instance_at(sc, 0, proto, worldFromObj, swaps_handedness, 0)
}

// A null parent selects the world. The caller transfers ownership of
// motion on success. The shared prototype remains owned by the scene.
pub fn scene_add_instance_at(sc: usize, parent: usize, proto: usize, worldFromObj: usize, swaps_handedness: i32, motion: usize) -> i32 {
    if sc == 0 || proto == 0 || worldFromObj == 0 {
        return -1
    }
    let aux = ensure_scene_aux(sc)
    if aux == 0 {
        return -1
    }
    let array = if parent == 0 { aux + layout.PBRT_SCENE_AUX_INSTANCES } else { parent + layout.PBRT_PROTO_CHILDREN }
    let np = if parent == 0 { aux + layout.PBRT_SCENE_AUX_N_INSTANCES } else { parent + layout.PBRT_PROTO_N_CHILDREN }
    let cap = if parent == 0 { aux + layout.PBRT_SCENE_AUX_CAP_INSTANCES } else { parent + layout.PBRT_PROTO_CAP_CHILDREN }
    let idx = mem.load_i32(np)
    let slot = grow_array(array, np, cap, layout.PBRT_INSTANCE_SIZE as i64)
    if slot == 0 {
        return -1
    }
    mem.store_usize(slot + layout.PBRT_INSTANCE_PROTOTYPE_BVH, proto + layout.PBRT_PROTO_BVH)
    mem.copy(slot + layout.PBRT_INSTANCE_WORLD_FROM_OBJECT, worldFromObj, layout.TRANSFORM_SIZE as i64 as usize)
    mem.store_usize(slot + layout.PBRT_INSTANCE_MOTION, motion)
    mem.store_i32(slot + layout.PBRT_INSTANCE_SWAPS_HANDEDNESS, swaps_handedness)
    return idx
}

fn free_instances(instances: usize, count: i32) {
    var i: i32 = 0
    while i < count {
        let slot = instances + i as usize * layout.PBRT_INSTANCE_SIZE
        ffi.lml_free(mem.load_usize(slot + layout.PBRT_INSTANCE_MOTION))
        i = i + 1
    }
    ffi.lml_free(instances)
}

fn clamp_i32(v: i32, lo: i32, hi: i32) -> i32 {
    let v0: i32 = if v < lo { lo } else { v }
    return if v0 > hi { hi } else { v0 }
}

pub fn scene_finalize(sc: usize) -> i32 {
    // The renderer uses one immutable set of options for all worker threads.
    image.set_disable_texture_filtering(scene_jitter_disabled(sc, 4) as i32)
    let film: usize = sc + layout.PBRT_SCENE_FILM
    let pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    if pix == 0 {
        let fx0: usize = film + layout.PBRT_FILM_X0
        let fy0: usize = film + layout.PBRT_FILM_Y0
        let fx1: usize = film + layout.PBRT_FILM_X1
        let fy1: usize = film + layout.PBRT_FILM_Y1
        let fmc: usize = film + layout.PBRT_FILM_MAX_COMPONENT
        let fflt: usize = film + layout.PBRT_FILM_PIXEL_FILTER
        let w: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
        let h: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
        let w_ok: bool = w > 0
        if !(w_ok && (h > 0)) {
            return 0
        }
        let npix_m: rec.I64FlagResult = vec.umul_with_overflow_i64(w as u32 as i64, h as u32 as i64)
        if npix_m.flag || (npix_m.value as u64 > 268435456 as u64) {
            return 0
        }
        let x0_r: i32 = mem.load_i32(fx0)
        let y0_r: i32 = mem.load_i32(fy0)
        let x1_r: i32 = mem.load_i32(fx1)
        let y1_r: i32 = mem.load_i32(fy1)
        let x0: i32 = clamp_i32(x0_r, 0, w)
        let y0: i32 = clamp_i32(y0_r, 0, h)
        let x1: i32 = clamp_i32(x1_r, 0, w)
        let y1: i32 = clamp_i32(y1_r, 0, h)
        let ex_bad: bool = x0 >= x1
        if ex_bad || (y0 >= y1) {
            return 0
        }
        let ff8: usize = film + layout.PBRT_FILM_FLAGS
        let saved_ir: f64 = mem.load_f64(film + layout.PBRT_FILM_IMAGING_RATIO)
        let opt_p: usize = film + layout.PBRT_FILM_OPTIONS
        let saved_opts: rec.FilmOptions = codec.read_film_options(opt_p)
        let saved_f8: i32 = mem.load_i32(ff8)
        let mc: f64 = mem.load_f64(fmc)
        let ok_f: i32 = film_camera.film_init(film, w, h, x0, y0, x1, y1, mc, fflt)
        if ok_f == 0 {
            return 0
        }
        codec.write_film_options(opt_p, saved_opts)
        mem.store_i32(ff8, saved_f8)
        if saved_ir > 0.0 {
            film_camera.film_set_imaging_ratio(film, saved_ir)
        }
        let cam: usize = sc + layout.PBRT_SCENE_CAMERA
        // Resizing the film rebuilds the projection but preserves the
        // immutable camera animation and reference frame owned by the scene.
        let motion = mem.load_usize(cam + layout.PBRT_CAMERA_MOTION)
        let corig_p: usize = cam + layout.PBRT_CAMERA_RENDER_ORIGIN
        let ck: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
        let cfov: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_FOV)
        let osw0: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_X0)
        let osw1: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_X1)
        let osw2: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_Y0)
        let osw3: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SCREEN_Y1)
        let clr: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_LENS_RADIUS)
        let cfd: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_FOCAL_DISTANCE)
        let cs0: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SHUTTER_OPEN)
        let cs1: f64 = mem.load_f64(cam + layout.PBRT_CAMERA_SHUTTER_CLOSE)
        let cm: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_MEDIUM_ID)
        let oorig: rec.Vec3f = codec.read_vec3f(corig_p)
        // A declared window may equal the old film's default by coincidence.
        // Only an implicit projection follows a change in aspect ratio.
        let has_sw = mem.load_i32(cam + layout.PBRT_CAMERA_HAS_SCREEN_WINDOW)
        film_camera.camera_init(cam, ck, cam + layout.PBRT_CAMERA_RENDER_FROM_CAMERA, cfov, w, h, clr, cfd, cs0, cs1, cm, has_sw, osw0, osw1, osw2, osw3)
        codec.write_vec3f(corig_p, oorig)
        mem.store_usize(cam + layout.PBRT_CAMERA_MOTION, motion)
    }
    let aux_ok: bool = film_aux.film_init_aux(film)
    if !aux_ok {
        return 0
    }
    let bvh_2: usize = sc + layout.PBRT_SCENE_BVH
    bvh.bvh_free(bvh_2)
    let ls_clr: usize = sc + layout.PBRT_SCENE_LIGHT_SAMPLER
    light_setup.light_sampler_free(ls_clr)
    let f39_clr: usize = sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS
    let f40_clr: usize = sc + layout.PBRT_SCENE_N_INFINITE_LIGHTS
    let old_inf: usize = mem.load_usize(f39_clr)
    ffi.lml_free(old_inf)
    mem.store_usize(f39_clr, 0)
    mem.store_i32(f40_clr, 0)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let n_meshes: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
    let curves_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_CURVES)
    let n_curves: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_CURVES)
    let shapes: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
    let n_shapes: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
    let ak: i32 = mem.load_i32(sc + layout.PBRT_SCENE_ACCEL_KIND)
    let aux_b: usize = mem.load_usize(sc + layout.PBRT_SCENE_ACCEL_AUX)
    let settings: usize = if aux_b == 0 { 0 } else { aux_b + layout.PBRT_SCENE_AUX_SIZE }
    let tex_bvh: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    var insts: usize = 0
    var n_insts: i32 = 0
    if aux_b != 0 {
        let pr_b_arr: usize = mem.load_usize(aux_b + layout.PBRT_SCENE_AUX_PROTOTYPES)
        let npr_b: i32 = mem.load_i32(aux_b + layout.PBRT_SCENE_AUX_N_PROTOTYPES)
        var psi: i32 = 0
        var exit_pr_sync_loop: i32 = 0
        loop {
            if psi >= npr_b {
                exit_pr_sync_loop = 0
                break
            }
            let pr_b: usize = mem.load_usize(pr_b_arr + psi as i64 as usize * 8)
            if pr_b != 0 {
                var visit_pr_sync_re: bool = false
                let pr_lt_p: usize = pr_b + layout.PBRT_PROTO_LAST_TEXTURES
                let pr_lt: usize = mem.load_usize(pr_lt_p)
                let pr_ib: i32 = mem.load_i32(pr_b + layout.PBRT_PROTO_IS_BUILT)
                if pr_ib == 0 {
                    visit_pr_sync_re = true
                } else {
                    if pr_lt != tex_bvh {
                        var visit_pr_patch_lt: bool = false
                        let pr_bvh_p: usize = pr_b + layout.PBRT_PROTO_BVH
                        let pb_nd: usize = mem.load_usize(pr_bvh_p + layout.PBRT_BVH_NODES)
                        let pb_nn: i32 = mem.load_i32(pr_bvh_p + layout.PBRT_BVH_N_NODES)
                        let is_empty_bvh0: bool = pb_nn == 0
                        if is_empty_bvh0 && (pb_nd == 0) {
                            visit_pr_patch_lt = true
                        } else {
                            let is_mbvh0: bool = pb_nn < 0
                            let is_mbvh1: bool = pb_nd != 0
                            let had_tex: bool = pr_lt != 0
                            let has_tex_now: bool = tex_bvh != 0
                            let pm0: bool = is_mbvh0 && is_mbvh1
                            if pm0 && (had_tex && has_tex_now) {
                                mem.store_usize(pb_nd + layout.MBVH8_PACK_TEXTURES, tex_bvh)
                                visit_pr_patch_lt = true
                            } else {
                                visit_pr_sync_re = true
                            }
                        }
                        if visit_pr_patch_lt {
                            mem.store_usize(pr_lt_p, tex_bvh)
                        }
                    }
                }
                if visit_pr_sync_re {
                    let re_ok: i32 = proto_finalize(pr_b, tex_bvh)
                    if re_ok == 0 {
                        exit_pr_sync_loop = 1
                        break
                    }
                }
            }
            let psi1: i32 = psi + 1
            psi = psi1
        }
        if exit_pr_sync_loop != 0 {
            return 0
        }
        let inst_l: usize = mem.load_usize(aux_b + layout.PBRT_SCENE_AUX_INSTANCES)
        let ninst_l: i32 = mem.load_i32(aux_b + layout.PBRT_SCENE_AUX_N_INSTANCES)
        insts = inst_l
        n_insts = ninst_l
    } else {
        insts = 0
        n_insts = 0
    }
    let limit: i32 = if settings == 0 { 4 } else { mem.load_i32(settings) }
    let max_prims: i32 = if limit <= 0 { 4 } else { if limit > 255 { 255 } else { limit } }
    let split: i32 = if ak == 3 { -1 } else { if ak == 4 { -2 } else { max_prims } }
    let policy: i32 = if ak == 1 { -4 } else { if ak == 2 { -3 } else { split } }
    let ok_b: i32 = bvh.bvh_build_config(bvh_2, meshes, n_meshes, shapes, n_shapes, curves_2, n_curves, insts, n_insts, tex_bvh, policy, settings)
    if ok_b == 0 {
        return 0
    }
    let wb: rec.Bounds3f = codec.read_bounds3f(bvh_2 + layout.PBRT_BVH_WORLD_BOUNDS)
    let bm_texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let bm_ntex: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    let bm_mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let bm_nmat: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
    if bm_mats != 0 {
        var bmi: i32 = 0
        while !(bmi >= bm_nmat) {
            bxdf.material_bake(bm_mats + bmi as i64 as usize * layout.PBRT_MATERIAL_SIZE, bm_texs, bm_ntex)
            let bmi1: i32 = bmi + 1
            bmi = bmi1
        }
    }
    let bmd_arr: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let bmd_n: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    if bmd_arr != 0 {
        var bmdi: i32 = 0
        while !(bmdi >= bmd_n) {
            media.medium_bake(bmd_arr + bmdi as i64 as usize * layout.PBRT_MEDIUM_SIZE)
            let bmdi1: i32 = bmdi + 1
            bmdi = bmdi1
        }
    }
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    if !(n_lights > 0) {
        return 1
    }
    let inf_ids: usize = ffi.lml_alloc_zero_with_hugepage_hint(n_lights as i64 << 2)
    if inf_ids == 0 {
        return 0
    }
    var li: i32 = 0
    var ni: i32 = 0
    var exit_l_loop: i32 = 0
    loop {
        if li >= n_lights {
            exit_l_loop = 0
            break
        }
        let lp: usize = lights_2 + li as i64 as usize * layout.PBRT_LIGHT_SIZE
        let k: i32 = mem.load_i32(lp + layout.PBRT_LIGHT_KIND)
        let is_area_r: bool = k == 3
        if k == 5 {
            lights.light_free(lp)
        }
        if is_area_r {
            let enc: i32 = mem.load_i32(lp + layout.PBRT_LIGHT_MESH_ID)
            let sid: i32 = enc ^ - 1
            let is_sid: bool = sid as u32 < n_shapes as u32
            let borrow: usize = if is_sid { shapes + sid as u32 as i64 as usize * layout.PBRT_SHAPE_SIZE } else { 0 }
            mem.store_usize(lp + layout.PBRT_LIGHT_COMPENSATED_DISTRIBUTION, borrow)
        }
        light_setup.light_preprocess(lp, meshes, wb)
        if k == 8 {
            let map_value: usize = mem.load_usize(lp + layout.PBRT_LIGHT_FULL_DISTRIBUTION)
            if map_value == 0 {
                exit_l_loop = 1
                break
            }
        }
        if is_area_r {
            mem.store_usize(lp + layout.PBRT_LIGHT_FULL_DISTRIBUTION, bm_texs)
        }
        let is_u: bool = k == 4
        let is_im: bool = k == 5
        let is_p: bool = k == 8
        var ni_n: i32 = 0
        if (is_u || is_im) || is_p {
            mem.store_i32(inf_ids + ni as i64 as usize * 4, li)
            let ni1: i32 = ni + 1
            ni_n = ni1
        } else {
            ni_n = ni
        }
        let li1: i32 = li + 1
        li = li1
        ni = ni_n
    }
    if exit_l_loop != 0 {
        return 0
    }
    mem.store_usize(f39_clr, inf_ids)
    mem.store_i32(f40_clr, ni)
    let lsk: i32 = mem.load_i32(sc + layout.PBRT_SCENE_LIGHT_SAMPLER_KIND)
    light_setup.light_sampler_init(ls_clr, lsk, lights_2, n_lights, meshes)
    return 1
}

// Only finalized scene meshes own their point buffers. Do not compact a
// stand-alone BVH: its positions may be borrowed (or even stack-allocated).
fn compact_owned_meshes(bvh_2: usize) {
    let nodes: usize = mem.load_usize(bvh_2 + layout.PBRT_BVH_NODES)
    let nn: i32 = mem.load_i32(bvh_2 + layout.PBRT_BVH_N_NODES)
    let mbvh: bool = nn < 0
    if !(mbvh && (nodes != 0)) {
        return
    }
    let flags: i32 = mem.load_i32(nodes + layout.MBVH8_PACK_CAP_FLAGS)
    if !((flags & 8) != 0) {
        return
    }
    let meshes: usize = mem.load_usize(bvh_2 + layout.PBRT_BVH_MESHES)
    let nm: i32 = mem.load_i32(bvh_2 + layout.PBRT_BVH_N_MESHES)
    var i: i32 = 0
    while i < nm {
        let positions_p: usize = meshes + i as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_POSITIONS
        let light_p: usize = meshes + i as usize * layout.PBRT_TRI_MESH_SIZE + layout.PBRT_TRI_MESH_AREA_LIGHT_BASE
        let positions: usize = mem.load_usize(positions_p)
        let light: i32 = mem.load_i32(light_p)
        let present: bool = positions != 0
        if present && (light < 0) {
            mem.store_usize(positions_p, 0)
            ffi.lml_free(positions)
        }
        let next: i32 = i + 1
        i = next
    }
}

// Render-only transition: after finalization, before launching workers. Visit
// prototype owners once, not each instance that borrows their BVH.
pub fn scene_compact_meshes(sc: usize) {
    compact_owned_meshes(sc + layout.PBRT_SCENE_BVH)
    let aux: usize = mem.load_usize(sc + layout.PBRT_SCENE_ACCEL_AUX)
    if aux == 0 {
        return
    }
    let protos: usize = mem.load_usize(aux + layout.PBRT_SCENE_AUX_PROTOTYPES)
    let count: i32 = mem.load_i32(aux + layout.PBRT_SCENE_AUX_N_PROTOTYPES)
    var i: i32 = 0
    while i < count {
        let proto: usize = mem.load_usize(protos + i as usize * 8)
        if proto != 0 {
            compact_owned_meshes(proto + layout.PBRT_PROTO_BVH)
        }
        let next: i32 = i + 1
        i = next
    }
}

pub fn function_id(name: usize) -> i32 {
    if ffi.lml_str_eq(name, mem.literal("step")) != 0 {
        return 0
    }
    if ffi.lml_str_eq(name, mem.literal("diagonal")) != 0 {
        return 1
    }
    if ffi.lml_str_eq(name, mem.literal("disk")) != 0 {
        return 2
    }
    if ffi.lml_str_eq(name, mem.literal("checkerboard")) != 0 {
        return 3
    }
    if ffi.lml_str_eq(name, mem.literal("rotatedcheckerboard")) != 0 {
        return 4
    }
    if ffi.lml_str_eq(name, mem.literal("gaussian")) != 0 {
        return 5
    }
    return -1
}

pub fn clear_integrator_strings(sc: usize) {
    ffi.lml_free(mem.load_usize(sc + layout.PBRT_SCENE_INTEGRATOR_LOCATION))
    mem.store_usize(sc + layout.PBRT_SCENE_INTEGRATOR_LOCATION, 0)
    ffi.lml_free(mem.load_usize(sc + layout.PBRT_SCENE_INTEGRATOR_NAME))
    mem.store_usize(sc + layout.PBRT_SCENE_INTEGRATOR_NAME, 0)
    ffi.lml_free(mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_NAME))
    mem.store_usize(sc + layout.PBRT_SCENE_FUNCTION_NAME, 0)
    ffi.lml_free(mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_OUTPUT))
    mem.store_usize(sc + layout.PBRT_SCENE_FUNCTION_OUTPUT, 0)
    ffi.lml_free(mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_IMAGE))
    mem.store_usize(sc + layout.PBRT_SCENE_FUNCTION_IMAGE, 0)
}

pub fn material_free_spectra(mp: usize) {
    let head = mp + layout.PBRT_MATERIAL_SPECTRA
    var cur = mem.load_usize(head)
    mem.store_usize(head, 0)
    while cur != 0 {
        let next = mem.load_usize(cur)
        ffi.lml_free(cur)
        cur = next
    }
}

pub fn scene_free(sc: usize) {
    clear_integrator_strings(sc)
    let camera_kind = sc + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_KIND
    realistic_cam.realistic_lens_release(mem.load_i32(camera_kind) - 3)
    mem.store_i32(camera_kind, 0)
    let motion = sc + layout.PBRT_SCENE_CAMERA + layout.PBRT_CAMERA_MOTION
    ffi.lml_free(mem.load_usize(motion))
    mem.store_usize(motion, 0)
    bvh.bvh_free(sc + layout.PBRT_SCENE_BVH)
    light_setup.light_sampler_free(sc + layout.PBRT_SCENE_LIGHT_SAMPLER)
    film_camera.film_free(sc + layout.PBRT_SCENE_FILM)
    let lights_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_LIGHTS)
    let n_lights: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_LIGHTS)
    var li: i32 = 0
    while !(li >= n_lights) {
        lights.light_free(lights_2 + li as i64 as usize * layout.PBRT_LIGHT_SIZE)
        let li1: i32 = li + 1
        li = li1
    }
    ffi.lml_free(lights_2)
    let imgs: usize = mem.load_usize(sc + layout.PBRT_SCENE_IMAGES)
    let n_imgs: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_IMAGES)
    var ii: i32 = 0
    while !(ii >= n_imgs) {
        let img: usize = mem.load_usize(imgs + ii as i64 as usize * 8)
        if img != 0 {
            ffi.lml_img_free(img)
            ffi.lml_free(img)
        }
        let ii1: i32 = ii + 1
        ii = ii1
    }
    ffi.lml_free(imgs)
    let texs: usize = mem.load_usize(sc + layout.PBRT_SCENE_TEXTURES)
    let n_texs: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_TEXTURES)
    var ti: i32 = 0
    while !(ti >= n_texs) {
        let tp: usize = texs + ti as i64 as usize * layout.PBRT_TEXTURE_SIZE
        let tkind: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_KIND)
        let is_sh: i32 = mem.load_i32(tp + layout.PBRT_TEXTURE_FLAGS)
        let mm: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_MIP_MAP)
        let ex_t: usize = mem.load_usize(tp + layout.PBRT_TEXTURE_EXTRA)
        let is_ptex_f: bool = tkind == 12
        if is_ptex_f && (ex_t != 0) {
            ptex.ptex_free(ex_t)
        }
        ffi.lml_free(ex_t)
        let hm: bool = mm != 0
        if hm && (is_sh == 0) {
            image.mipmap_free(mm)
            ffi.lml_free(mm)
        }
        let ti1: i32 = ti + 1
        ti = ti1
    }
    ffi.lml_free(texs)
    let meshes: usize = mem.load_usize(sc + layout.PBRT_SCENE_MESHES)
    let n_meshes: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MESHES)
    var mi: i32 = 0
    while !(mi >= n_meshes) {
        let mp: usize = meshes + mi as i64 as usize * layout.PBRT_TRI_MESH_SIZE
        let vP: usize = mem.load_usize(mp + layout.PBRT_TRI_MESH_POSITIONS)
        let vN: usize = mem.load_usize(mp + layout.PBRT_TRI_MESH_NORMALS)
        let vU: usize = mem.load_usize(mp + layout.PBRT_TRI_MESH_UV)
        let vI: usize = mem.load_usize(mp + layout.PBRT_TRI_MESH_INDICES)
        ffi.lml_free(vP)
        ffi.lml_free(vN)
        ffi.lml_free(vU)
        ffi.lml_free(vI)
        let mi1: i32 = mi + 1
        mi = mi1
    }
    ffi.lml_free(meshes)
    let media_2: usize = mem.load_usize(sc + layout.PBRT_SCENE_MEDIA)
    let n_media: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_MEDIA)
    var mdi: i32 = 0
    while !(mdi >= n_media) {
        media.medium_free(media_2 + mdi as i64 as usize * layout.PBRT_MEDIUM_SIZE)
        let mdi1: i32 = mdi + 1
        mdi = mdi1
    }
    ffi.lml_free(media_2)
    let cv_ptr: usize = mem.load_usize(sc + layout.PBRT_SCENE_CURVES)
    let sh_ptr: usize = mem.load_usize(sc + layout.PBRT_SCENE_SHAPES)
    let n_sh_f: i32 = mem.load_i32(sc + layout.PBRT_SCENE_N_SHAPES)
    var shi: i32 = 0
    while !(shi >= n_sh_f) {
        let shep: usize = (sh_ptr + shi as i64 as usize * layout.PBRT_SHAPE_SIZE) + layout.PBRT_SHAPE_EXTRA
        let shex: usize = mem.load_usize(shep)
        ffi.lml_free(shex)
        let shi1: i32 = shi + 1
        shi = shi1
    }
    curves.curve_store_free(cv_ptr)
    ffi.lml_free(sh_ptr)
    let aux_fp: usize = sc + layout.PBRT_SCENE_ACCEL_AUX
    let aux_f: usize = mem.load_usize(aux_fp)
    if aux_f != 0 {
        let faux_pr: usize = mem.load_usize(aux_f + layout.PBRT_SCENE_AUX_PROTOTYPES)
        let faux_npr: i32 = mem.load_i32(aux_f + layout.PBRT_SCENE_AUX_N_PROTOTYPES)
        var pri: i32 = 0
        while !(pri >= faux_npr) {
            let pr: usize = mem.load_usize(faux_pr + pri as i64 as usize * 8)
            if pr != 0 {
                let pr_nm: usize = mem.load_usize(pr + layout.PBRT_PROTO_NAME)
                ffi.lml_free(pr_nm)
                free_instances(mem.load_usize(pr + layout.PBRT_PROTO_CHILDREN), mem.load_i32(pr + layout.PBRT_PROTO_N_CHILDREN))
                bvh.bvh_free(pr + layout.PBRT_PROTO_BVH)
                let pr_ms: usize = mem.load_usize(pr + layout.PBRT_PROTO_MESHES)
                let pr_nm_cnt: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_MESHES)
                var pmi: i32 = 0
                while !(pmi >= pr_nm_cnt) {
                    let pmp: usize = pr_ms + pmi as i64 as usize * layout.PBRT_TRI_MESH_SIZE
                    let pvP: usize = mem.load_usize(pmp + layout.PBRT_TRI_MESH_POSITIONS)
                    let pvN: usize = mem.load_usize(pmp + layout.PBRT_TRI_MESH_NORMALS)
                    let pvU: usize = mem.load_usize(pmp + layout.PBRT_TRI_MESH_UV)
                    let pvI: usize = mem.load_usize(pmp + layout.PBRT_TRI_MESH_INDICES)
                    ffi.lml_free(pvP)
                    ffi.lml_free(pvN)
                    ffi.lml_free(pvU)
                    ffi.lml_free(pvI)
                    let pmi1: i32 = pmi + 1
                    pmi = pmi1
                }
                ffi.lml_free(pr_ms)
                let pr_shs: usize = mem.load_usize(pr + layout.PBRT_PROTO_SHAPES)
                let pr_nsh_cnt: i32 = mem.load_i32(pr + layout.PBRT_PROTO_N_SHAPES)
                var pshi: i32 = 0
                while !(pshi >= pr_nsh_cnt) {
                    let pshep: usize = (pr_shs + pshi as i64 as usize * layout.PBRT_SHAPE_SIZE) + layout.PBRT_SHAPE_EXTRA
                    let pshex: usize = mem.load_usize(pshep)
                    ffi.lml_free(pshex)
                    let pshi1: i32 = pshi + 1
                    pshi = pshi1
                }
                ffi.lml_free(pr_shs)
                let pr_cvs: usize = mem.load_usize(pr + layout.PBRT_PROTO_CURVES)
                curves.curve_store_free(pr_cvs)
                ffi.lml_free(pr)
            }
            let pri1: i32 = pri + 1
            pri = pri1
        }
        ffi.lml_free(faux_pr)
        let faux_in: usize = mem.load_usize(aux_f + layout.PBRT_SCENE_AUX_INSTANCES)
        free_instances(faux_in, mem.load_i32(aux_f + layout.PBRT_SCENE_AUX_N_INSTANCES))
        let faux_ht: usize = mem.load_usize(aux_f + layout.PBRT_SCENE_AUX_PROTOTYPE_HASH)
        ffi.lml_free(faux_ht)
        let emit_head: usize = mem.load_usize(aux_f + layout.PBRT_SCENE_AUX_CURVE_STORE)
        var table: usize = emit_head
        while table != 0 {
            let emit_next: usize = mem.load_usize(table)
            ffi.lml_free(table)
            table = emit_next
        }
        var node = mem.load_usize(aux_f + layout.PBRT_SCENE_AUX_SIZE + ACCEL_SETTINGS_SIZE)
        while node != 0 {
            let patch_next = mem.load_usize(node)
            lights.pc2d_free(node + 8)
            ffi.lml_free(node)
            node = patch_next
        }
        ffi.lml_free(aux_f)
        mem.store_usize(aux_fp, 0)
    }
    let mats: usize = mem.load_usize(sc + layout.PBRT_SCENE_MATERIALS)
    let outs: usize = mem.load_usize(sc + layout.PBRT_SCENE_OUTPUT_FILENAME)
    let dirs: usize = mem.load_usize(sc + layout.PBRT_SCENE_BASE_DIR)
    let infs: usize = mem.load_usize(sc + layout.PBRT_SCENE_INFINITE_LIGHT_IDS)
    if mats != 0 {
        let material_count = mem.load_i32(sc + layout.PBRT_SCENE_N_MATERIALS)
        var mi_free: i32 = 0
        while mi_free < material_count {
            material_free_spectra(mats + mi_free as usize * layout.PBRT_MATERIAL_SIZE)
            mi_free = mi_free + 1
        }
    }
    ffi.lml_free(mats)
    ffi.lml_free(outs)
    ffi.lml_free(dirs)
    ffi.lml_free(infs)
}
