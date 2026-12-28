// CPU sampler accuracy experiments. Each pixel is an independent estimate
// of a function with integral one. All error reductions use binary64.
use abi.calls as ffi
use abi.layout
use abi.records as rec
use formats.image as image_io
use integrators.report
use numeric.sampling
use render.film_camera
use runtime.args_log
use scene.scene
use std.native as mem

const SCENE: usize = 0
const SUMS: usize = 8
const KEYS: usize = 16
const INDEX: usize = 24
const TAKEN: usize = 28
const FACTOR: usize = 32
const FUNCTION: usize = 36
const SINE: usize = 40
const COSINE: usize = 48
const GAUSS_GAIN: usize = 56
const GAUSS_NORM: usize = 64
const CONTEXT_SIZE: usize = 72

fn function_id(name: usize) -> i32 {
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

fn setup(ctx: usize, kind: i32) {
    mem.store_i32(ctx + FUNCTION, kind)
    let pi: f64 = 3.14159265358979323846 as f64
    if kind == 4 {
        let angle = ((pi / 180.0 as f64) * 45.0 as f64) as f64
        mem.store_f64(ctx + SINE, ffi.lml_sin(angle))
        mem.store_f64(ctx + COSINE, ffi.lml_cos(angle))
    }
    if kind == 5 {
        let scale = 0.25 * 1.414213562373095
        let integral = ffi.lml_erf(0.5 / scale)
        let gain = 1.0 / ffi.sqrt_f64(((2.0 as f64 * pi) as f64 * 0.25) * 0.25)
        mem.store_f64(ctx + GAUSS_GAIN, gain)
        mem.store_f64(ctx + GAUSS_NORM, integral * integral)
    }
}

fn checker(x: f64, y: f64) -> f64 {
    let ix = (x * 10.0 as f64) as i32
    let iy = (y * 10.0 as f64) as i32
    return if ((ix ^ iy) & 1) != 0 { 2.0 as f64 } else { 0.0 as f64 }
}

fn evaluate(ctx: usize, x: f64, y: f64) -> f64 {
    let kind = mem.load_i32(ctx + FUNCTION)
    match kind {
        0 => {
            return if x < 0.5 as f64 { 2.0 as f64 } else { 0.0 as f64 }
        }
        1 => {
            return if x + y < 1.0 as f64 { 2.0 as f64 } else { 0.0 as f64 }
        }
        2 => {
            let dx = x - 0.5 as f64
            let dy = y - 0.5 as f64
            if ffi.sqrt_f64(dx * dx + dy * dy) < 0.5 as f64 {
                let pi: f64 = 3.14159265358979323846 as f64
                return (1.0 / (pi as f64 * 0.25)) as f64
            }
            return 0.0 as f64
        }
        3 => {
            return checker(x, y)
        }
        4 => {
            let sa = mem.load_f64(ctx + SINE)
            let ca = mem.load_f64(ctx + COSINE)
            let rx = ((10.0 + x as f64 * ca) - y as f64 * sa) as f64
            let ry = ((10.0 + x as f64 * sa) + y as f64 * ca) as f64
            return (checker(rx, ry) as f64 / 1.00006866455078125) as f64
        }
        _ => {
            let dx = x as f64 - 0.5
            let dy = y as f64 - 0.5
            let gain = mem.load_f64(ctx + GAUSS_GAIN)
            let gx = gain * ffi.lml_exp(- (dx * dx) / 0.125)
            let gy = gain * ffi.lml_exp(- (dy * dy) / 0.125)
            return (gx * gy / mem.load_f64(ctx + GAUSS_NORM)) as f64
        }
    }
}

// Halton draws two arrays of permutation seeds before the two arrays of
// 64-bit Owen seeds. The randomizers consume the low 32 bits of each hash.
fn initialize_keys(keys: usize, count: i32, sampler: i32, mode: i32) {
    let rng = mem.stack(layout.PBRT_RNG_SIZE, 8)
    ffi.lml_rng_init_default(rng)
    let permute: bool = sampler == 2 && mode == 1
    if sampler == 2 && !permute {
        ffi.lml_rng_advance(rng, count as i64 * 2)
    }
    var d: i32 = 0
    while d < 2 {
        var i: i32 = 0
        while i < count {
            if !permute {
                ffi.lml_rng_uniform_u32(rng)
            }
            let seed = ffi.lml_rng_uniform_u32(rng)
            mem.store_i32(keys + i as usize * 8 + d as usize * 4, seed)
            i = i + 1
        }
        d = d + 1
    }
}

fn qmc(sampler: i32, mode: i32, index: i32, d: i32, seed: i32) -> f64 {
    if sampler == 4 {
        return sampling.sobol_sample_mode(index as i64, d, seed, mode)
    }
    if mode == 0 {
        return sampling.radical_inverse_indexed(d, index as i64)
    }
    if mode == 1 {
        return sampling.halton_scrambled_radical_inverse(d, index as i64, seed)
    }
    return sampling.owen_scrambled_radical_inverse_indexed(d, index as i64, seed)
}

// Each stratified result uses a fresh, exactly factored grid. The multiplier
// compensates for the common division by the number of accepted iterations.
fn stratified(ctx: usize, pixel: i32, spp: i32) -> f64 {
    let rng = mem.stack(layout.PBRT_RNG_SIZE, 8)
    ffi.lml_rng_set_sequence(rng, pixel as i64, ffi.lml_mix_bits(spp as i64))
    let nx = mem.load_i32(ctx + FACTOR)
    let ny = spp / nx
    var total: f64 = 0.0
    var x: i32 = 0
    while x < nx {
        var y: i32 = 0
        while y < ny {
            let ux = (x as f64 + film_camera.rng_uniform_f32(rng)) / nx as f64
            let uy = (y as f64 + film_camera.rng_uniform_f32(rng)) / ny as f64
            total = total + evaluate(ctx, ux, uy)
            y = y + 1
        }
        x = x + 1
    }
    let taken = mem.load_i32(ctx + TAKEN)
    return (total * taken as f64 / spp as f64) as f64
}

fn evaluate_tile(x0: i32, y0: i32, x1: i32, y1: i32, tid: i32, ctx: usize) {
    let sc = mem.load_usize(ctx + SCENE)
    let film = sc + layout.PBRT_SCENE_FILM
    let left = mem.load_i32(film + layout.PBRT_FILM_X0)
    let top = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let width = mem.load_i32(film + layout.PBRT_FILM_X1) - left
    let sampler = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let mode = mem.load_i32(sc + layout.PBRT_SCENE_RANDOMIZATION)
    let sequence: bool = sampler == 2 || sampler == 4
    let index = mem.load_i32(ctx + INDEX)
    let sums = mem.load_usize(ctx + SUMS)
    let keys = mem.load_usize(ctx + KEYS)
    let state = mem.stack(layout.PBRT_SAMPLER_SIZE, 8)
    if !sequence && sampler != 6 {
        let spp = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
        let seed = mem.load_i32(sc + layout.PBRT_SCENE_SEED)
        scene.scene_init_sampler(sc, state, sampler, spp, seed)
        let fw = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
        let fh = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
        film_camera.sampler_set_resolution(state, fw, fh)
    }
    var y: i32 = y0
    while y < y1 {
        var x: i32 = x0
        while x < x1 {
            let pixel = (y - top) * width + (x - left)
            let dest = sums + pixel as usize * 8
            if sampler == 6 {
                mem.store_f64(dest, stratified(ctx, pixel, index + 1))
            } else {
                var value: f64 = 0.0
                if sequence {
                    let key = keys + pixel as usize * 8
                    let sx = if keys == 0 { 0 } else { mem.load_i32(key) }
                    let sy = if keys == 0 { 0 } else { mem.load_i32(key + 4) }
                    let ux = qmc(sampler, mode, index, 0, sx)
                    let uy = qmc(sampler, mode, index, 1, sy)
                    value = evaluate(ctx, ux, uy)
                } else {
                    film_camera.sampler_start_pixel(state, x, y, index, 0)
                    let u: rec.Vec2f = film_camera.sampler_get_pixel_2d(state)
                    value = evaluate(ctx, u.x, u.y)
                }
                mem.store_f64(dest, mem.load_f64(dest) + value as f64)
            }
            x = x + 1
        }
        y = y + 1
    }
}

// Return -1 to skip sampling, 0 to accumulate only, or 1 to report the MSE.
pub fn sample_action(sampler: i32, spp: i32, skip: bool) -> i32 {
    if !skip {
        return 1
    }
    if sampler == 6 {
        let n = ffi.sqrt_f64(spp as f64) as i32
        return if n * n == spp { 1 } else { -1 }
    }
    if sampler == 4 {
        return ((spp & (spp - 1)) == 0) as i32
    }
    if sampler == 2 {
        var remaining = spp
        while remaining > 1 && remaining % 6 == 0 {
            remaining = remaining / 6
        }
        return (remaining == 1) as i32
    }
    return 1
}

fn append_error(buf: usize, sums: usize, count: i32, taken: i32, spp: i32) -> bool {
    var total: f64 = 0.0
    var i: i32 = 0
    while i < count {
        let error = mem.load_f64(sums + i as usize * 8) / taken as f64 - 1.0
        total = total + error * error
        i = i + 1
    }
    let mse = (total / count as f64) as f64
    let old = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    ffi.lml_fmt_i64(buf, spp as i64)
    if mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH) <= old {
        return false
    }
    if ffi.lml_buf_push_u8(buf, 32) == 0 {
        return false
    }
    if !report.append(buf, mse) {
        return false
    }
    return ffi.lml_buf_push_u8(buf, 10) != 0
}

fn check_mean(sums: usize, count: i32, taken: i32) {
    var sum: f64 = 0.0
    var i: i32 = 0
    while i < count {
        sum = sum + mem.load_f64(sums + i as usize * 8)
        i = i + 1
    }
    let average = sum / (count as f64 * taken as f64)
    if average < 0.999 || average > 1.001 {
        let msg = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
        ffi.lml_buf_init(msg)
        if ffi.lml_buf_push_cstr(msg, mem.literal("Average estimate is ")) != 0 {
            if report.append(msg, average) {
                if ffi.lml_buf_push_cstr(msg, mem.literal(", which is suspiciously far from 1.")) != 0 {
                    args_log.warn(mem.load_usize(msg + layout.LML_BYTE_BUF_DATA))
                }
            }
        }
        ffi.lml_buf_free(msg)
    }
}

fn integrate(sc: usize, ctx: usize, count: i32, buf: usize) -> bool {
    let film = sc + layout.PBRT_SCENE_FILM
    let x0 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let sampler = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    let spp = mem.load_i32(sc + layout.PBRT_SCENE_SPP)
    let skip = mem.load_i32(sc + layout.PBRT_SCENE_EXTRA_INT) != 0
    let sums = mem.load_usize(ctx + SUMS)
    var index: i32 = 0
    var taken: i32 = 0
    while index < spp {
        let n = index + 1
        let action = sample_action(sampler, n, skip)
        if action >= 0 {
            if sampler == 6 {
                var factor = ffi.sqrt_f64(n as f64) as i32
                while n % factor != 0 {
                    factor = factor - 1
                }
                mem.store_i32(ctx + FACTOR, factor)
            }
            taken = taken + 1
            mem.store_i32(ctx + INDEX, index)
            mem.store_i32(ctx + TAKEN, taken)
            ffi.lml_parallel_for_2d(x0, y0, x1, y1, mem.function(evaluate_tile), ctx)
            if action == 1 {
                if !append_error(buf, sums, count, taken, n) {
                    return false
                }
            }
        }
        index = n
    }
    if taken < 1 {
        return false
    }
    check_mean(sums, count, taken)
    return true
}

// v4 writes one Y channel. For PNG it dithers in sRGB space before encoding.
fn quantize(value: f32, x: i32, y: i32) -> u8 {
    if value <= 0.0 as f32 {
        return 0
    }
    if value >= 1.0 as f32 {
        return 255
    }
    let dither = (sampling.bluenoise_unorm_f32(0, x, y) as f32 - 0.5 as f32) as f64
    let srgb = ffi.lml_linear_to_srgb(value) as f64
    let quantized = (255.0 as f64 * srgb + dither) + 0.5 as f64
    return if quantized >= 255.0 as f64 { 255 as u8 } else { quantized as u8 }
}

fn preview(ctx: usize, path: usize, width: i32, height: i32) -> bool {
    let img = mem.stack(layout.PBRT_IMAGE_SIZE, 8)
    let rng = mem.stack(layout.PBRT_RNG_SIZE, 8)
    let length = ffi.lml_str_len(path)
    let png = length >= 4 && ffi.lml_str_eq_ascii_icase(path + (length - 4) as usize, mem.literal(".png")) != 0
    let format = if png { 0 } else { 2 }
    if ffi.lml_img_init(img, width, height, 1, format, png as i32) == 0 {
        return false
    }
    let data = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    ffi.lml_rng_init_default(rng)
    var y: i32 = 0
    while y < height {
        var x: i32 = 0
        while x < width {
            var sum: f64 = 0.0
            var i: i32 = 0
            while i < 256 {
                let px = (x as f64 + film_camera.rng_uniform_f32(rng)) / width as f64
                let py = (y as f64 + film_camera.rng_uniform_f32(rng)) / height as f64
                sum = sum + evaluate(ctx, px, py)
                i = i + 1
            }
            let value = (sum / 256.0 as f64) as f32
            if png {
                mem.store_u8(data + (y * width + x) as usize, quantize(value, x, y))
            } else {
                ffi.lml_img_set_channel(img, x, y, 0, value)
            }
            x = x + 1
        }
        y = y + 1
    }
    let written = image_io.image_write(path, img) != 0
    ffi.lml_img_free(img)
    return written
}

fn write_report(sc: usize, out_override: usize, buf: usize) -> bool {
    let data = mem.load_usize(buf + layout.LML_BYTE_BUF_DATA)
    let length = mem.load_i32(buf + layout.LML_BYTE_BUF_LENGTH)
    let explicit_name = mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_OUTPUT)
    let path = if explicit_name != 0 { explicit_name } else { out_override }
    if path != 0 {
        return image_io.write_entire_file(path, data, length as i64) != 0
    }
    let fallback = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(fallback)
    let name = mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_NAME)
    var written: bool = false
    if ffi.lml_buf_push_cstr(fallback, name) != 0 {
        if ffi.lml_buf_push_cstr(fallback, mem.literal("-mse.txt")) != 0 {
            let file = mem.load_usize(fallback + layout.LML_BYTE_BUF_DATA)
            written = image_io.write_entire_file(file, data, length as i64) != 0
        }
    }
    ffi.lml_buf_free(fallback)
    return written
}

pub fn render(sc: usize, out_override: usize) -> i32 {
    let name = mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_NAME)
    let func = function_id(name)
    if func < 0 {
        args_log.err_value(name)
        args_log.err_value(mem.literal(": function for FunctionIntegrator unknown\n"))
        return -1
    }
    let sampler = mem.load_i32(sc + layout.PBRT_SCENE_SAMPLER_KIND)
    if sampler == 3 {
        args_log.err_value(mem.literal("pbrt: \"sobol\" sampler should be replaced with \"paddedsobol\" for the \"function\" integrator.\n"))
        return -1
    }
    let film = sc + layout.PBRT_SCENE_FILM
    let width = mem.load_i32(film + layout.PBRT_FILM_X1) - mem.load_i32(film + layout.PBRT_FILM_X0)
    let height = mem.load_i32(film + layout.PBRT_FILM_Y1) - mem.load_i32(film + layout.PBRT_FILM_Y0)
    let area = width as i64 * height as i64
    if width <= 0 || height <= 0 || area > 2147483647 || mem.load_i32(sc + layout.PBRT_SCENE_SPP) <= 0 {
        args_log.err_value(mem.literal("pbrt: invalid function sampling dimensions\n"))
        return -1
    }
    let count = area as i32
    let ctx = mem.stack(CONTEXT_SIZE, 8)
    setup(ctx, func)
    mem.store_usize(ctx + SCENE, sc)
    let path = mem.load_usize(sc + layout.PBRT_SCENE_FUNCTION_IMAGE)
    if path != 0 {
        if mem.load_u8(path) != 0 {
            if !preview(ctx, path, width, height) {
                args_log.err_value(mem.literal("pbrt: failed to write function image\n"))
                return -1
            }
        }
    }
    let sums = ffi.lml_alloc_zero(area * 8)
    if sums == 0 {
        args_log.err_value(mem.literal("pbrt: failed to allocate function data\n"))
        return -1
    }
    mem.store_usize(ctx + SUMS, sums)
    let mode = mem.load_i32(sc + layout.PBRT_SCENE_RANDOMIZATION)
    var keys: usize = 0
    if (sampler == 2 || sampler == 4) && mode != 0 {
        keys = ffi.lml_alloc(area * 8)
        if keys == 0 {
            ffi.lml_free(sums)
            args_log.err_value(mem.literal("pbrt: failed to allocate function randomization\n"))
            return -1
        }
        initialize_keys(keys, count, sampler, mode)
    }
    mem.store_usize(ctx + KEYS, keys)
    let buf = mem.stack(layout.LML_BYTE_BUF_SIZE, 8)
    ffi.lml_buf_init(buf)
    let valid = integrate(sc, ctx, count, buf)
    ffi.lml_free(keys)
    ffi.lml_free(sums)
    var saved: bool = false
    if valid {
        saved = write_report(sc, out_override, buf)
    }
    ffi.lml_buf_free(buf)
    if !saved {
        args_log.err_value(mem.literal("pbrt: failed to produce function error report\n"))
        return -1
    }
    return 1
}
