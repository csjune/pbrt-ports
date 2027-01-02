use abi.calls as ffi
use common.image_output
use abi.codec
use abi.layout
use abi.records as rec
use formats.image
use numeric.lanes as vec
use numeric.spectrum
use render.film_camera
use std.native as mem
use tables.storage as data

// Append an EXR attribute prefix or a complete constant attribute.
fn append(dst: usize, src: usize, len_value: i64) -> usize {
    mem.copy(dst, src, len_value as usize)
    return dst + len_value as usize
}

fn window(dst: usize, x: i32, y: i32, w: i32, h: i32) -> usize {
    let right: i32 = x + w
    let bottom: i32 = y + h
    let x1: i32 = right - 1
    let y1: i32 = bottom - 1
    let v0: rec.I32x4 = rec.I32x4 { x, y: 0, z: 0, w: 0 }
    let v1: rec.I32x4 = vec.with_i32x4_1(v0, y)
    let v2: rec.I32x4 = vec.with_i32x4_2(v1, x1)
    let v3: rec.I32x4 = vec.with_i32x4_3(v2, y1)
    codec.write_i32x4(dst, v3)
    return dst + 16
}

// 360..830 nm: fixed-width S0.xxx,yyynm sorts in wavelength order.
fn wavelength(dst: usize, i: i32, n: i32, lo: f64, hi: f64) -> i32 {
    let idx: f64 = i as u32 as f64
    let nf: f64 = n as u32 as f64
    let t: f64 = (idx + 0.5) / nf
    let l0: f64 = (1.0 - t) * lo
    let rounded: f64 = ffi.roundeven_f64((l0 + (t * hi)) * 1000.0)
    let value: i32 = rounded as u32 as i32
    codec.write_byte_array13(dst, rec.ByteArray13 { item0: 83, item1: 48, item2: 46, item3: 48, item4: 48, item5: 48, item6: 44, item7: 48, item8: 48, item9: 48, item10: 110, item11: 109, item12: 0 })
    var x: i32 = value
    var place: i64 = 9
    loop {
        mem.store_u8(dst + place as usize, ((x as u32 % 10 as u32) as i32 + 48) as u8)
        let next: i32 = (x as u32 / 10 as u32) as i32
        let advance: i64 = if place == 7 { 2 } else { 1 }
        let prev: i64 = place - advance
        if place == 3 {
            break
        }
        x = next
        place = prev
    }
    return value
}

fn logical(gb: bool, index: i32) -> i32 {
    if gb {
        let v: u8 = mem.load_u8(data.gb_order() + index as usize)
        return v as i32
    }
    let rgb: bool = index as u32 < 3 as u32
    return if rgb { 2 - index } else { index }
}

fn channel_list(start: usize, gb: bool, channels: i32, format: i32, lo: f64, hi: f64) -> usize {
    let n: i32 = channels - 3
    let names: usize = start + 4
    let fields: rec.I32x4 = vec.with_i32x4_0(rec.I32x4 { x: 0, y: 0, z: 1, w: 1 }, format)
    var i: i32 = 0
    var ptr_value: usize = names
    var prev: i32 = 0
    var exit_loop: i32 = 0
    var next: usize = 0
    loop {
        let ch: i32 = logical(gb, i)
        var current: i32 = 0
        var d: usize = 0
        if gb || (ch as u32 < 3 as u32) {
            let name: usize = mem.load_usize(data.names() + ch as usize * 8)
            let len8: u8 = mem.load_u8(data.lengths() + ch as usize)
            let after: usize = append(ptr_value, name, len8 as i64)
            current = 0
            d = after
        } else {
            let lambda: i32 = wavelength(ptr_value, ch - 3, n, lo, hi)
            let unique: bool = lambda as u32 > prev as u32
            let after_nm: usize = ptr_value + 13
            if !unique {
                exit_loop = 0
                break
            }
            current = lambda
            d = after_nm
        }
        codec.write_i32x4(d, fields)
        next = d + 16
        let j: i32 = i + 1
        if j == channels {
            exit_loop = 1
            break
        }
        i = j
        ptr_value = next
        prev = current
    }
    if exit_loop == 0 {
        return 0
    }
    mem.store_u8(next, 0)
    let end: usize = next + 1
    mem.store_i32(start, (end as i64 - names as i64) as i32)
    return end
}

// The camera and splat terms have different units. Preserve pure splats.
fn spectral_value(aux: usize, pixel: i64, buckets: i64, ch: i32, scale: f64, denom: f64) -> f64 {
    let base: i64 = pixel * buckets
    let p: usize = aux + (base + (ch - 3) as u32 as i64) as usize * layout.BUCKET_SIZE
    let v: rec.Bucket = codec.read_bucket(p)
    let sum: f64 = v.sum
    let w: f64 = v.weight
    let s1: f64 = (v.splat * scale) * 106.856895
    let c: f64 = (s1 * buckets as u64 as f64) / denom
    if !(w > 0.0) {
        return c
    }
    let mean: f64 = sum / w
    return mean + c
}

fn gbuffer_value(aux: usize, rgbw: usize, pixel: i64, ch: i32) -> f64 {
    let p: usize = aux + pixel as usize * layout.G_PIXEL_SIZE
    var value: f64 = 0.0
    var weights: usize = 0
    if ch as u32 < 6 as u32 {
        let col: f64 = mem.load_f64(p + layout.G_PIXEL_ALBEDO + (ch - 3) as usize * 8)
        let af: f64 = col
        let wp: usize = rgbw + pixel as usize * 32 + 24
        value = af
        weights = wp
    } else {
        if !(ch as u32 < 19 as u32) {
            let component: i32 = ((ch - 19) as u32 % 3 as u32) as i32
            let sp: usize = p + layout.G_PIXEL_S + component as usize * 8
            let count: i64 = mem.load_i64(p + layout.G_PIXEL_SAMPLES)
            if !(count as u64 > 1 as u64) {
                return 0.0
            }
            let s: f64 = mem.load_f64(sp)
            let var_value: f64 = s / (count - 1) as u64 as f64
            if !(ch as u32 >= 22 as u32) {
                return var_value
            }
            let mu: f64 = mem.load_f64(p + layout.G_PIXEL_MEAN + component as usize * 8)
            return if (mu < 0.0 || mu > 0.0) { var_value / mu } else { 0.0 }
        }
        let v: f64 = mem.load_f64(p + layout.G_PIXEL_GEOMETRY + (ch - 6) as usize * 8)
        if (ch - 11) as u32 < 6 as u32 {
            let np: usize = p + layout.G_PIXEL_GEOMETRY + (if ch as u32 >= 14 as u32 { 8 } else { 5 }) as usize * 8
            let n: rec.F64x3 = codec.read_f64x3(np)
            let sq: rec.F64x3 = vec.fmul_f64x3(n, n)
            let len_value: f64 = ffi.sqrt_f64((sq.x + sq.y) + sq.z)
            return v / (if len_value > 0.0 { len_value } else { 1.0 })
        }
        value = v
        weights = p
    }
    let wd: f64 = mem.load_f64(weights)
    let wf: f64 = wd
    let avg: f64 = value / (if (wf < 0.0 || wf > 0.0) { wf } else { 1.0 })
    let is_dz: bool = (ch - 9) as u32 < 2 as u32
    let magnitude: f64 = ffi.fabs_f64(avg)
    return if is_dz { magnitude } else { avg }
}

// OpenEXR ZIP stores even bytes then odd bytes, with a single biased delta
// predictor across both halves. HALF and FLOAT always give us complete pairs.
fn zip_predict(raw: usize, dst: usize, size: i64) {
    let half: i64 = (size as u64 >> 1 as u64) as i64
    let odds: usize = dst + half as usize
    let last_even: u8 = mem.load_u8(raw + (size - 2) as usize)
    var i: i64 = 0
    var local_prev_e: u8 = 128
    var local_prev_o: u8 = last_even
    loop {
        let src: usize = raw + i as usize * 2
        let even: u8 = mem.load_u8(src)
        let odd: u8 = mem.load_u8(src + 1)
        let de: u8 = even - local_prev_e
        let do: u8 = odd - local_prev_o
        let e: u8 = de + 128
        let o: u8 = do + 128
        mem.store_u8(dst + i as usize, e)
        mem.store_u8(odds + i as usize, o)
        let next: i64 = i + 1
        if next == half {
            break
        }
        i = next
        local_prev_e = even
        local_prev_o = odd
    }
}

// Pack, predict, and zlib-compress a single 16-scanline EXR block into out_chunk.
// Writes [file_y:i32][payload_len:i32][payload] into out_chunk and total byte count into *out_total.
fn exr_aux_compress_block(ctx: usize, blk_idx: i64, src: usize, tmp: usize, out_chunk: usize, out_total: usize) {
    let zlen: usize = mem.stack(8, 8)
    let aux: usize = mem.load_usize(ctx + layout.EXR_AUX_CTX_AUX)
    let rgbw: usize = mem.load_usize(ctx + layout.EXR_AUX_CTX_RGBW)
    let buf: usize = mem.load_usize(ctx + layout.EXR_AUX_CTX_BUF)
    let gb_i: i32 = mem.load_i32(ctx + layout.EXR_AUX_CTX_GB)
    let fp16_i: i32 = mem.load_i32(ctx + layout.EXR_AUX_CTX_FP16)
    let channels: i32 = mem.load_i32(ctx + layout.EXR_AUX_CTX_CHANNELS)
    let y0: i32 = mem.load_i32(ctx + layout.EXR_AUX_CTX_Y0)
    let nb: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_NB)
    let w64: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_W64)
    let h64: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_H64)
    let full: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_FULL)
    let left: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_LEFT)
    let row_bytes: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_ROW_BYTES)
    let scale: f64 = mem.load_f64(ctx + layout.EXR_AUX_CTX_SCALE)
    let denom: f64 = mem.load_f64(ctx + layout.EXR_AUX_CTX_DENOM)
    let gb: bool = gb_i != 0
    let fp16: bool = fp16_i != 0
    let begin: i64 = blk_idx << 4
    let lines: i64 = ffi.umin_i64(h64 - begin, 16)
    let limit: i64 = begin + lines
    let bytes: i64 = lines * row_bytes
    var y64: i64 = begin
    loop {
        let values: usize = src + ((y64 - begin) * row_bytes) as usize
        let base: i64 = ((y0 + y64 as i32) as u32 as i64 * full) + left
        let rgb_base: i64 = y64 * w64
        var k: i32 = 0
        loop {
            let logical_2: i32 = logical(gb, k)
            let is_rgb: bool = logical_2 as u32 < 3 as u32
            let out_base: i64 = k as u32 as i64 * w64
            let component: i64 = logical_2 as u32 as i64
            var x: i64 = 0
            loop {
                let idx: i64 = base + x
                let out_id: i64 = out_base + x
                var v: f64 = 0.0
                if is_rgb {
                    let color_f: f32 = mem.load_f32(buf + (rgb_base + x) as usize * 12 + component as usize * 4)
                    let color: f64 = color_f as f64
                    v = color
                } else {
                    if gb {
                        let gv: f64 = gbuffer_value(aux, rgbw, idx, logical_2)
                        v = gv
                    } else {
                        let sv: f64 = spectral_value(aux, idx, nb, logical_2, scale, denom)
                        v = sv
                    }
                }
                if fp16 {
                    let hv: i16 = ffi.lml_f32_to_half((if v > 65504.0 { 65504.0 } else { v }) as f32)
                    mem.store_i16(values + out_id as usize * 2, hv)
                } else {
                    mem.store_f32(values + out_id as usize * 4, v as f32)
                }
                let xn: i64 = x + 1
                if xn == w64 {
                    break
                }
                x = xn
            }
            let kn: i32 = k + 1
            if kn == channels {
                break
            }
            k = kn
        }
        let yn: i64 = y64 + 1
        if yn == limit {
            break
        }
        y64 = yn
    }
    zip_predict(src, tmp, bytes)
    let out_payload: usize = out_chunk + 8
    mem.store_i64(zlen, 0)
    let zr: i32 = ffi.lml_zlib_compress(tmp, bytes, out_payload, bytes, zlen)
    let zsize: i64 = mem.load_i64(zlen)
    let compressed: bool = zr != 0
    var length: i64 = 0
    if compressed && (zsize as u64 < bytes as u64) {
        length = zsize
    } else {
        mem.copy(out_payload, src, bytes as usize)
        length = bytes
    }
    mem.store_i32(out_chunk, y0 + begin as i32)
    mem.store_i32(out_chunk + 4, length as i32)
    mem.store_i64(out_total, length + 8)
}

fn exr_aux_block_worker(s: i64, e: i64, tid: i32, ctx: usize) {
    if s >= e {
        return
    }
    let nt: i32 = mem.load_i32(ctx + layout.EXR_AUX_CTX_NT)
    let cap: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_CAPACITY)
    let scratch: usize = mem.load_usize(ctx + layout.EXR_AUX_CTX_SCRATCH)
    let out_chunks: usize = mem.load_usize(ctx + layout.EXR_AUX_CTX_OUT_CHUNKS)
    let out_lens: usize = mem.load_usize(ctx + layout.EXR_AUX_CTX_OUT_LENS)
    let wave_start: i64 = mem.load_i64(ctx + layout.EXR_AUX_CTX_WAVE_START)
    let tid_ge0: bool = tid >= 0
    let scr_off: i64 = (if tid_ge0 && (tid < nt) { tid } else { 0 }) as u32 as i64 * (cap << 1)
    let src: usize = scratch + scr_off as usize
    let tmp: usize = src + cap as usize
    let stride: i64 = cap + 8
    var bi: i64 = s
    loop {
        let blk_idx: i64 = wave_start + bi
        exr_aux_compress_block(ctx, blk_idx, src, tmp, out_chunks + (bi * stride) as usize, out_lens + bi as usize * 8)
        let bi_n: i64 = bi + 1
        if !(bi_n < e) {
            break
        }
        bi = bi_n
    }
}

// Each attribute contains its NUL-terminated name and type, a byte count
// and 16 floats. A non-projective camera has no NDC matrix.
fn append_matrix(dst: usize, name: usize, name_size: i64, matrix: usize) -> usize {
    if matrix == 0 {
        return dst
    }
    let ty = append(dst, name, name_size)
    let size = append(ty, mem.literal("m44f"), 5)
    mem.store_i32(size, 64)
    return append(size + 4, matrix, 64)
}

pub fn film_write_aux_error(path: usize, film: usize, img: usize, splat_scale: f64, fp16: bool, spp: i32, camera: usize, ndc: usize) -> usize {
    let zlen: usize = mem.stack(8, 8)
    let cs_f32: usize = mem.stack(32, 4)
    let ctx: usize = mem.stack(layout.EXR_AUX_CTX_SIZE, 8)
    let fw: i32 = mem.load_i32(film)
    let fh: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let xraw: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let yraw: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x0: i32 = ffi.smax_i32(xraw, 0)
    let y0: i32 = ffi.smax_i32(yraw, 0)
    let flags: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
    let gb: bool = (flags & 7) == 1
    let rgbw: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let filter_value: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let aux: usize = mem.load_usize(film + layout.PBRT_FILM_AUX)
    let opts: rec.FilmOptions = codec.read_film_options(film + layout.PBRT_FILM_OPTIONS)
    let cs0: usize = opts.color_space
    let n: i32 = opts.n_buckets
    let lo: f64 = opts.wavelength_min
    let hi: f64 = opts.wavelength_max
    let buf: usize = mem.load_usize(img + layout.PBRT_IMAGE_PIXELS)
    let w: i32 = mem.load_i32(img)
    let h: i32 = mem.load_i32(img + layout.PBRT_IMAGE_HEIGHT)
    let channels: i32 = if gb { 25 } else { n + 3 }
    let ch64: i64 = channels as u32 as i64
    let nb: i64 = n as u32 as i64
    let w64: i64 = w as u32 as i64
    let h64: i64 = h as u32 as i64
    let full: i64 = fw as u32 as i64
    let left: i64 = x0 as u32 as i64
    let format: i32 = if fp16 { 1 } else { 2 }
    let bpc: i64 = if fp16 { 2 } else { 4 }
    let row_bytes: i64 = (ch64 * w64) * bpc
    let max_lines: i64 = ffi.umin_i64(h64, 16)
    let capacity: i64 = row_bytes * max_lines
    let nonzero: bool = capacity != 0
    let fits: bool = nonzero && (capacity as u64 <= 2147483647 as u64)
    if !((aux != 0) && fits) {
        return mem.literal("invalid auxiliary EXR layout")
    }
    let list_cap: i64 = ch64 * 40
    let count: i64 = ((h64 + 15) as u64 >> 4 as u64) as i64
    let table_bytes: i64 = count * 8
    // Reserve 87 bytes for worldToCamera and 84 for worldToNDC.
    let head_cap: i64 = (list_cap + 1024 + 171) + table_bytes
    let data_value: usize = ffi.lml_alloc(head_cap + ((capacity * 3) + 16))
    if data_value == 0 {
        return mem.literal("cannot allocate EXR buffers")
    }
    let start: usize = append(data_value, data.magic(), 24)
    let after: usize = channel_list(start, gb, channels, format, lo, hi)
    var result: usize = 0
    if after == 0 {
        result = mem.literal("invalid EXR channel list")
    } else {
        let std_value: usize = append(after, data.standard(), 152)
        let dw: usize = append(std_value, data.data_window(), 21)
        let display: usize = window(dw, x0, y0, w, h)
        let display0: usize = append(display, data.display_window(), 24)
        let primaries: usize = window(display0, 0, 0, fw, fh)
        let chroma: usize = append(primaries, data.chromaticities(), 34)
        let srgb: usize = spectrum.colorspace_srgb()
        let cs: usize = if cs0 == 0 { srgb } else { cs0 }
        let cd0: f64 = mem.load_f64(cs)
        let cd1: f64 = mem.load_f64(cs + 8)
        let cd2: f64 = mem.load_f64(cs + 16)
        let cd3: f64 = mem.load_f64(cs + 24)
        let cd4: f64 = mem.load_f64(cs + 32)
        let cd5: f64 = mem.load_f64(cs + 40)
        let cd6: f64 = mem.load_f64(cs + 48)
        let cd7: f64 = mem.load_f64(cs + 56)
        mem.store_f32(cs_f32, cd0 as f32)
        mem.store_f32(cs_f32 + 4, cd1 as f32)
        mem.store_f32(cs_f32 + 8, cd2 as f32)
        mem.store_f32(cs_f32 + 12, cd3 as f32)
        mem.store_f32(cs_f32 + 16, cd4 as f32)
        mem.store_f32(cs_f32 + 20, cd5 as f32)
        mem.store_f32(cs_f32 + 24, cd6 as f32)
        mem.store_f32(cs_f32 + 28, cd7 as f32)
        let render: usize = append(chroma, cs_f32, 32)
        let tp: usize = append(render, data.render_time_seconds(), 28)
        let time: f64 = image.film_render_time()
        mem.store_f32(tp, time as f32)
        let sp: usize = append(tp + 4, data.samples_per_pixel(), 24)
        mem.store_i32(sp, spp)
        let after_camera = append_matrix(sp + 4, mem.literal("worldToCamera"), 14, camera)
        let end = append_matrix(after_camera, mem.literal("worldToNDC"), 11, ndc)
        var last: usize = 0
        if gb {
            last = end
        } else {
            let spec_end: usize = append(end, data.spec_info(), 73)
            last = spec_end
        }
        mem.store_u8(last, 0)
        let offsets: usize = last + 1
        let header_len: i64 = offsets as i64 - data_value as i64
        let first: i64 = header_len + table_bytes
        mem.fill(offsets, 0, table_bytes as usize)
        let fd: i64 = ffi.lml_fs_open(path, 1, 420)
        if fd < 0 {
            result = image_output.file_error(path, fd)
        } else {
            let nw: i64 = ffi.lml_fs_write(fd, data_value, first)
            var success: bool = false
            if nw == first {
                var visit_serial_block: bool = false
                var visit_seek: bool = false
                let integral: f64 = film_camera.filter_integral(filter_value)
                let denom: f64 = (hi - lo) * integral
                let scale: f64 = splat_scale
                let src: usize = (data_value + head_cap as usize) + 8
                let packed: usize = src + capacity as usize
                let tmp: usize = (packed + 8) + capacity as usize
                let c17: usize = ctx + layout.EXR_AUX_CTX_SCRATCH
                let c18: usize = ctx + layout.EXR_AUX_CTX_OUT_CHUNKS
                let c19: usize = ctx + layout.EXR_AUX_CTX_OUT_LENS
                let c20: usize = ctx + layout.EXR_AUX_CTX_WAVE_START
                let nt_raw: i32 = ffi.lml_parallel_num_threads()
                let nt_cap: i32 = if nt_raw > 64 { 64 } else { nt_raw }
                let nt: i32 = if nt_cap < 1 { 1 } else { nt_cap }
                mem.store_usize(ctx + layout.EXR_AUX_CTX_AUX, aux)
                mem.store_usize(ctx + layout.EXR_AUX_CTX_RGBW, rgbw)
                mem.store_usize(ctx + layout.EXR_AUX_CTX_BUF, buf)
                mem.store_i32(ctx + layout.EXR_AUX_CTX_GB, gb as i32)
                mem.store_i32(ctx + layout.EXR_AUX_CTX_FP16, fp16 as i32)
                mem.store_i32(ctx + layout.EXR_AUX_CTX_CHANNELS, channels)
                mem.store_i32(ctx + layout.EXR_AUX_CTX_Y0, y0)
                mem.store_i32(ctx + layout.EXR_AUX_CTX_NT, nt)
                mem.store_i64(ctx + layout.EXR_AUX_CTX_NB, nb)
                mem.store_i64(ctx + layout.EXR_AUX_CTX_W64, w64)
                mem.store_i64(ctx + layout.EXR_AUX_CTX_H64, h64)
                mem.store_i64(ctx + layout.EXR_AUX_CTX_FULL, full)
                mem.store_i64(ctx + layout.EXR_AUX_CTX_LEFT, left)
                mem.store_i64(ctx + layout.EXR_AUX_CTX_ROW_BYTES, row_bytes)
                mem.store_i64(ctx + layout.EXR_AUX_CTX_CAPACITY, capacity)
                mem.store_f64(ctx + layout.EXR_AUX_CTX_SCALE, scale)
                mem.store_f64(ctx + layout.EXR_AUX_CTX_DENOM, denom)
                let has_mt: bool = nt > 1
                var blk: i64 = 0
                var offset: i64 = 0
                if has_mt && (count as u64 > 1 as u64) {
                    let nt64: i64 = nt as u32 as i64
                    let batch_cap: i64 = ffi.umin_i64(count, nt64 << 1)
                    let scr_bytes: i64 = nt64 * (capacity << 1)
                    let stride: i64 = capacity + 8
                    let out_bytes: i64 = batch_cap * stride
                    let len_bytes: i64 = batch_cap << 3
                    let p_scr: usize = ffi.lml_alloc(scr_bytes)
                    let p_out: usize = ffi.lml_alloc(out_bytes)
                    let p_len: usize = ffi.lml_alloc(len_bytes)
                    let ok_scr: bool = p_scr != 0
                    let ok_out: bool = p_out != 0
                    let ok_len: bool = p_len != 0
                    if (ok_scr && ok_out) && ok_len {
                        mem.store_usize(c17, p_scr)
                        mem.store_usize(c18, p_out)
                        mem.store_usize(c19, p_len)
                        var w0: i64 = 0
                        var p_off: i64 = first
                        var exit_par_wave: i32 = 0
                        loop {
                            let wn: i64 = ffi.umin_i64(count - w0, batch_cap)
                            mem.store_i64(c20, w0)
                            ffi.lml_parallel_for(0, wn, 1, mem.function(exr_aux_block_worker), ctx)
                            var wi: i64 = 0
                            var cur_off: i64 = p_off
                            var exit_par_write: i32 = 0
                            var w_off_end: i64 = 0
                            loop {
                                mem.store_i64(offsets + (w0 + wi) as usize * 8, cur_off)
                                let w_tot: i64 = mem.load_i64(p_len + wi as usize * 8)
                                let w_nr: i64 = ffi.lml_fs_write(fd, p_out + (wi * stride) as usize, w_tot)
                                if w_nr != w_tot {
                                    result = image_output.short_write(path, w_nr)
                                    exit_par_write = 0
                                    break
                                }
                                let cur_off_n: i64 = cur_off + w_tot
                                let wi_n: i64 = wi + 1
                                if wi_n == wn {
                                    w_off_end = cur_off_n
                                    exit_par_write = 1
                                    break
                                }
                                wi = wi_n
                                cur_off = cur_off_n
                            }
                            if exit_par_write == 0 {
                                exit_par_wave = 0
                                break
                            }
                            let w_next: i64 = w0 + wn
                            if w_next == count {
                                exit_par_wave = 1
                                break
                            }
                            w0 = w_next
                            p_off = w_off_end
                        }
                        if exit_par_wave == 0 {
                            ffi.lml_free(p_scr)
                            ffi.lml_free(p_out)
                            ffi.lml_free(p_len)
                            success = false
                        } else {
                            ffi.lml_free(p_scr)
                            ffi.lml_free(p_out)
                            ffi.lml_free(p_len)
                            visit_seek = true
                        }
                    } else {
                        ffi.lml_free(p_scr)
                        ffi.lml_free(p_out)
                        ffi.lml_free(p_len)
                        blk = 0
                        offset = first
                        visit_serial_block = true
                    }
                } else {
                    blk = 0
                    offset = first
                    visit_serial_block = true
                }
                if visit_serial_block {
                    var exit_serial_block: i32 = 0
                    loop {
                        exr_aux_compress_block(ctx, blk, src, tmp, packed, zlen)
                        let total: i64 = mem.load_i64(zlen)
                        mem.store_i64(offsets + blk as usize * 8, offset)
                        let nr: i64 = ffi.lml_fs_write(fd, packed, total)
                        if nr != total {
                            result = image_output.short_write(path, nr)
                            success = false
                            exit_serial_block = 0
                            break
                        }
                        let advanced: i64 = offset + total
                        let blk_n: i64 = blk + 1
                        if blk_n == count {
                            exit_serial_block = 1
                            break
                        }
                        blk = blk_n
                        offset = advanced
                    }
                    if exit_serial_block != 0 {
                        visit_seek = true
                    }
                }
                if visit_seek {
                    let at: i64 = ffi.lml_fs_seek(fd, header_len, 0)
                    if at == header_len {
                        let updated: i64 = ffi.lml_fs_write(fd, offsets, table_bytes)
                        success = updated == table_bytes
                        if !success { result = image_output.short_write(path, updated) }
                    } else {
                        result = mem.literal("cannot seek to the EXR offset table")
                    }
                }
            } else {
                result = image_output.short_write(path, nw)
            }
            let rc = ffi.lml_fs_close(fd)
            if success {
                result = image_output.file_error(path, rc as i64)
            } else if result == 0 {
                result = mem.literal("incomplete EXR data")
            }
        }
    }
    ffi.lml_free(data_value)
    return result
}
