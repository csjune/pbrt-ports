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
        let min: f64 = opts.wavelength_min
        let max: f64 = opts.wavelength_max
        let width: f64 = max - min
        let lo: bool = min >= 360.0
        let bounds: bool = lo && (max <= 830.0)
        let nb: bool = n > 0
        if !(bounds && (nb && ((width * 1000.0) >= n as f64))) {
            return false
        }
        let se: usize = (pixels * n as u32 as i64) as usize * layout.BUCKET_SIZE
        end = se
    }
    let mem_value: usize = ffi.lml_alloc_zero(end as i64)
    mem.store_usize(slot, mem_value)
    return mem_value != 0
}

pub fn film_wavelengths(film: usize, u: f64) -> rec.SampledWavelengths {
    let k: i32 = kind(film)
    if k != 2 {
        let sw: rec.SampledWavelengths = spectrum.swl_sample_visible(u)
        return sw
    }
    let lo: f64 = mem.load_f64(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WAVELENGTH_MIN)
    let hi: f64 = mem.load_f64(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WAVELENGTH_MAX)
    let width: f64 = hi - lo
    let p: f64 = 1.0 / width
    let du: f64 = width * 0.25
    let a: f64 = (1.0 - u) * lo
    let first: f64 = a + (u * hi)
    var i: i32 = 0
    var l: f64 = first
    var vals: rec.F64x4 = rec.zero_f64x4()
    var w: rec.F64x4 = rec.zero_f64x4()
    loop {
        w = vec.replace_f64x4(vals, l, i as i32)
        let nl: f64 = l + du
        let overflow: bool = nl > hi
        let lam: f64 = if overflow { lo + (nl - hi) } else { nl }
        let next: i32 = i + 1
        if next == 4 {
            break
        }
        i = next
        l = lam
        vals = w
    }
    let pt: rec.F64x4 = rec.F64x4 { x: p, y: 0.0, z: 0.0, w: 0.0 }
    let pdfs: rec.F64x4 = vec.swizzle_f64x4_0_0_0_0(pt, rec.zero_f64x4())
    let s0: rec.SampledWavelengths = rec.SampledWavelengths { lambda: w, density: rec.zero_f64x4() }
    let s1: rec.SampledWavelengths = vec.with_sampled_wavelengths_1(s0, pdfs)
    return s1
}

fn accumulate(film: usize, aux: usize, index: i64, L: rec.F64x4, sw: rec.SampledWavelengths, wt: f64, splat: bool) {
    let mc: f64 = mem.load_f64(film + layout.PBRT_FILM_MAX_COMPONENT)
    let opts: rec.FilmOptions = codec.read_film_options(film + layout.PBRT_FILM_OPTIONS)
    let n: i32 = opts.n_buckets
    let lo: f64 = opts.wavelength_min
    let width: f64 = opts.wavelength_max - lo
    let nf: f64 = n as u32 as f64
    let top: i32 = n - 1
    let base: i64 = index * n as u32 as i64
    let w: rec.F64x4 = sw.lambda
    let pdf: rec.F64x4 = sw.density
    let live: rec.Flagx4 = vec.ogt_f64x4_to_flagx4(pdf, rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 })
    let term: bool = vec.pack_flagx4(live) == 1
    let l0: f64 = L.x
    let m1: f64 = ffi.maxnum_f64(l0, L.y)
    let m2: f64 = ffi.maxnum_f64(L.z, L.w)
    let mp: f64 = ffi.maxnum_f64(m1, m2)
    // #315 Terminated wavelengths do not take part in either clamp.
    let m: f64 = if term { l0 } else { mp }
    let large: bool = m > mc
    let scale: f64 = if large { mc / (if large { m } else { 1.0 }) } else { 1.0 }
    let wc: f64 = wt * 106.856895
    let mult: f64 = if term { 4.0 } else { 1.0 }
    let wd: f64 = mult * wt
    var i: i32 = 0
    loop {
        if vec.at_flagx4(live, i as i32) {
            let bi: i32 = ((nf * (vec.at_f64x4(w, i as i32) - lo)) / width) as i32
            let bt: i32 = ffi.smax_i32(bi, 0)
            let b: i32 = ffi.smin_i32(bt, top)
            let t: usize = aux + (base + b as u32 as i64) as usize * layout.BUCKET_SIZE
            let l: f64 = vec.at_f64x4(L, i as i32) * scale
            if splat {
                let delta: f64 = wt * ((l / vec.at_f64x4(pdf, i as i32)) * 0.25)
                mem.atomic_fetch_add_f64(t + layout.BUCKET_SPLAT, delta)
            } else {
                let cd: f64 = (l * wc) * mult
                let sum: f64 = mem.load_f64(t)
                mem.store_f64(t, sum + cd)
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

pub fn spectral_sample(film: usize, x: i32, y: i32, L: rec.F64x4, sw: rec.SampledWavelengths, wt: f64) {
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

pub fn spectral_splat(film: usize, idx: i64, L: rec.F64x4, sw: rec.SampledWavelengths, wt: f64) {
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
