use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.lanes as vec
use numeric.spectrum
use std.native as mem

fn kind(film: usize) -> i32 {
    let f: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
    return f & 7
}

pub fn film_init_aux(film: usize) -> bool {
    let k: i32 = kind(film)
    let slot: usize = film + layout.PBRT_FILM_AUX
    let flags: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
    if (flags & 1024) != 0 {
        return false
    }
    let old: usize = mem.load_usize(slot)
    let exists: bool = old != 0
    if exists || (k == 0) {
        return true
    }
    let w: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let h: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let pixels: i64 = w as u32 as i64 * h as u32 as i64
    var end: usize = 0
    if k == 1 {
        let ge: usize = pixels as usize * layout.G_PIXEL_SIZE
        end = ge
    } else {
        let opts: rec.FilmOptions = codec.read_film_options(film + layout.PBRT_FILM_OPTIONS)
        let n: i32 = opts.n_buckets
        let min: f32 = opts.wavelength_min
        let max: f32 = opts.wavelength_max
        let width: f32 = max - min
        let lo: bool = min >= 360.0 as f32
        let bounds: bool = lo && (max <= 830.0 as f32)
        let nb: bool = n > 0
        if !(bounds && (nb && ((width * 1000.0 as f32) >= n as f32))) {
            return false
        }
        let se: usize = (pixels * n as u32 as i64) as usize * layout.BUCKET_SIZE
        end = se
    }
    let mem_value: usize = ffi.lml_alloc_zero(end as i64)
    mem.store_usize(slot, mem_value)
    return mem_value != 0
}

pub fn film_wavelengths(film: usize, u: f32) -> rec.SampledWavelengths {
    let k: i32 = kind(film)
    if k != 2 {
        let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(u)
        return sw
    }
    let lo: f32 = mem.load_f32(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WAVELENGTH_MIN)
    let hi: f32 = mem.load_f32(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WAVELENGTH_MAX)
    let width: f32 = hi - lo
    let p: f32 = 1.0 as f32 / width
    let du: f32 = width * 0.25 as f32
    let a: f32 = (1.0 as f32 - u) * lo
    let first: f32 = a + (u * hi)
    var i: i32 = 0
    var l: f32 = first
    var vals: rec.F32x4 = rec.zero_f32x4()
    var w: rec.F32x4 = rec.zero_f32x4()
    loop {
        w = vec.replace_f32x4(vals, l, i as i32)
        let nl: f32 = l + du
        let overflow: bool = nl > hi
        let lam: f32 = if overflow { lo + (nl - hi) } else { nl }
        let next: i32 = i + 1
        if next == 4 {
            break
        }
        i = next
        l = lam
        vals = w
    }
    let pt: rec.F32x4 = rec.F32x4 { x: p, y: 0.0, z: 0.0, w: 0.0 }
    let pdfs: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(pt, rec.zero_f32x4())
    let s0: rec.SampledWavelengths = rec.SampledWavelengths { lambda: w, density: rec.zero_f32x4() }
    let s1: rec.SampledWavelengths = vec.with_sampled_wavelengths_1(s0, pdfs)
    return s1
}

fn accumulate(film: usize, aux: usize, index: i64, L: rec.F32x4, sw: rec.SampledWavelengths, wt: f32, splat: bool) {
    let mc: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let opts: rec.FilmOptions = codec.read_film_options(film + layout.PBRT_FILM_OPTIONS)
    let n: i32 = opts.n_buckets
    let lo: f32 = opts.wavelength_min
    let width: f32 = opts.wavelength_max - lo
    let nf: f32 = n as u32 as f32
    let top: i32 = n - 1
    let base: i64 = index * n as u32 as i64
    let w: rec.F32x4 = sw.lambda
    let pdf: rec.F32x4 = sw.density
    let live: rec.Flagx4 = vec.ogt_f32x4_to_flagx4(pdf, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    let term: bool = vec.pack_flagx4(live) == 1
    let l0: f32 = L.x
    let m1: f32 = ffi.maxnum_f32(l0, L.y)
    let m2: f32 = ffi.maxnum_f32(L.z, L.w)
    let mp: f32 = ffi.maxnum_f32(m1, m2)
    // #315 Terminated wavelengths do not take part in either clamp.
    let m: f32 = if term { l0 } else { mp }
    let large: bool = m > mc
    let den: f32 = if large { m } else { 1.0 as f32 }
    let scale: f32 = if large { mc / den } else { 1.0 as f32 }
    let wc: f32 = wt * 106.856895 as f32
    let mult: f32 = if term { 4.0 as f32 } else { 1.0 as f32 }
    let wd: f64 = (mult * wt) as f64
    var i: i32 = 0
    loop {
        if vec.at_flagx4(live, i as i32) {
            let bi: i32 = ((nf * (vec.at_f32x4(w, i as i32) - lo)) / width) as i32
            let bt: i32 = ffi.smax_i32(bi, 0)
            let b: i32 = ffi.smin_i32(bt, top)
            let t: usize = aux + (base + b as u32 as i64) as usize * layout.BUCKET_SIZE
            let l: f32 = vec.at_f32x4(L, i as i32) * scale
            if splat {
                let delta: f64 = (wt * ((l / vec.at_f32x4(pdf, i as i32)) * 0.25 as f32)) as f64
                mem.atomic_fetch_add_f64(t + layout.BUCKET_SPLAT, delta)
            } else {
                let sum: f64 = mem.load_f64(t)
                mem.store_f64(t, sum + ((l * wc) * mult) as f64)
                let wp: usize = t + layout.BUCKET_WEIGHT
                let weight: f64 = mem.load_f64(wp)
                mem.store_f64(wp, weight + wd)
            }
        }
        let j: i32 = i + 1
        if j == 4 {
            break
        }
        i = j
    }
}

pub fn spectral_sample(film: usize, x: i32, y: i32, L: rec.F32x4, sw: rec.SampledWavelengths, wt: f32) {
    let k: i32 = kind(film)
    if k != 2 {
        return
    }
    let aux: usize = mem.load_usize(film + layout.PBRT_FILM_AUX)
    let active: bool = aux != 0
    let w: i32 = mem.load_i32(film)
    let h: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let in_x: bool = x as u32 < w as u32
    if !((in_x && (y as u32 < h as u32)) && active) {
        return
    }
    accumulate(film, aux, ((y * w) + x) as u32 as i64, L, sw, wt, false)
}

pub fn spectral_splat(film: usize, idx: i64, L: rec.F32x4, sw: rec.SampledWavelengths, wt: f32) {
    let k: i32 = kind(film)
    if k != 2 {
        return
    }
    let aux: usize = mem.load_usize(film + layout.PBRT_FILM_AUX)
    if aux == 0 {
        return
    }
    accumulate(film, aux, idx, L, sw, wt, true)
}

pub fn spectral_scale(film: usize, pixels: i64, scale: f64) {
    let k: i32 = kind(film)
    let spec: bool = k == 2
    let aux: usize = mem.load_usize(film + layout.PBRT_FILM_AUX)
    if !(spec && (aux != 0)) {
        return
    }
    let n: i32 = mem.load_i32(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_N_BUCKETS)
    let total: i64 = n as u32 as i64 * pixels
    var i: i64 = 0
    while !(i as u64 >= total as u64) {
        let sp: usize = aux + i as usize * layout.BUCKET_SIZE + layout.BUCKET_SPLAT
        let v: f64 = mem.load_f64(sp)
        mem.store_f64(sp, v * scale)
        let j: i64 = i + 1
        i = j
    }
}
