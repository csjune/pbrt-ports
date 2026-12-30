use abi.calls as ffi
use abi.codec
use abi.layout
use abi.records as rec
use numeric.animated
use numeric.float_bits
use numeric.lanes as vec
use numeric.linalg_shims
use numeric.pmj
use numeric.sampling
use numeric.scattering
use numeric.spectrum
use render.env_map
use render.film_aux
use render.realistic_cam
use std.native as mem
use tables.spectrum_data
use tables.storage as data

// Precompute cached -erf(rx / (sqrt(2)*sigma)) in param_b for isotropic Gaussian filters (kind == 2, rx == ry)
// and warm the 2D PiecewiseConstant FilterSampler cache for Gaussian/Mitchell/Lanczos.
fn filter_prepare_cache(flt: usize) {
    let f4: usize = flt + layout.PBRT_FILTER_PARAM_B
    let kind: i32 = mem.load_i32(flt + layout.PBRT_FILTER_KIND)
    let rx: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_X)
    let ry: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_Y)
    let pa: f32 = mem.load_f32(flt + layout.PBRT_FILTER_PARAM_A)
    let pb: f32 = mem.load_f32(f4)
    let is_g: bool = kind == 2
    if is_g {
        let same_r: bool = rx == ry
        let rx_pos: bool = rx > 0.0 as f32
        let s_pos: bool = pa > 0.0 as f32
        if (same_r && rx_pos) && s_pos {
            let erx: f32 = ffi.lml_erff(rx / (1.4142135 as f32 * pa))
            let er_gt0: bool = erx > 0.0 as f32
            let er_ok: bool = er_gt0 && (erx <= 1.0 as f32)
            let cached: f32 = if er_ok { -erx } else { 0.0 as f32 }
            mem.store_f32(f4, cached)
        } else {
            mem.store_f32(f4, 0.0 as f32)
        }
    }
    let is_tab0: bool = kind >= 2
    let is_tab: bool = is_tab0 && (kind <= 4)
    let rx_ok: bool = rx > 0.0 as f32
    let r_ok: bool = rx_ok && (ry > 0.0 as f32)
    let g_ok: bool = if is_g { pa > 0.0 as f32 } else { true }
    if !((is_tab && r_ok) && g_ok) {
        return
    }
    filter_sampler_get(kind, rx, ry, pa, pb)
}

pub fn filter_init_default(flt: usize) {
    mem.store_i32(flt + layout.PBRT_FILTER_KIND, 2)
    mem.store_f32(flt + layout.PBRT_FILTER_RADIUS_X, 1.5 as f32)
    mem.store_f32(flt + layout.PBRT_FILTER_RADIUS_Y, 1.5 as f32)
    mem.store_f32(flt + layout.PBRT_FILTER_PARAM_A, 0.5 as f32)
    mem.store_f32(flt + layout.PBRT_FILTER_PARAM_B, 0.0 as f32)
    filter_prepare_cache(flt)
}

fn mitchell_1d(x_in: f32, B: f32, C: f32) -> f32 {
    let ax: f32 = ffi.fabs_f32(x_in)
    let x: f32 = ax * 2.0 as f32
    var c3: f32 = 0.0
    var c2: f32 = 0.0
    var c1: f32 = 0.0
    var c0: f32 = 0.0
    if x <= 1.0 as f32 {
        let k3a: f32 = (-9.0 as f32 * B) + 12.0 as f32
        let k3: f32 = (-6.0 as f32 * C) + k3a
        let k2a: f32 = (12.0 as f32 * B) + -18.0 as f32
        let k2: f32 = (6.0 as f32 * C) + k2a
        let k0: f32 = (-2.0 as f32 * B) + 6.0 as f32
        c3 = k3
        c2 = k2
        c1 = 0.0 as f32
        c0 = k0
    } else {
        if !(x <= 2.0 as f32) {
            return 0.0 as f32
        }
        let nb: f32 = -B
        let j3: f32 = (-6.0 as f32 * C) + nb
        let c30: f32 = 30.0 as f32 * C
        let j2: f32 = (6.0 as f32 * B) + c30
        let nc48: f32 = -48.0 as f32 * C
        let j1: f32 = (-12.0 as f32 * B) + nc48
        let c24: f32 = 24.0 as f32 * C
        let j0: f32 = (8.0 as f32 * B) + c24
        c3 = j3
        c2 = j2
        c1 = j1
        c0 = j0
    }
    let b: f32 = (c3 * x) * x
    let d: f32 = (c2 * x) * x
    let e: f32 = (b * x) + d
    return (((c1 * x) + e) + c0) * 0.16666667 as f32
}

fn sinc_1d(x_in: f32) -> f32 {
    let ax: f32 = ffi.fabs_f32(x_in)
    let px: f32 = ax * 3.1415927 as f32
    if (1.0 as f32 - (px * px)) == 1.0 as f32 {
        return 1.0 as f32
    }
    let s: f32 = ffi.lml_sinf(px)
    return s / px
}

fn lanczos_1d(x: f32, r: f32, tau: f32) -> f32 {
    let ax: f32 = ffi.fabs_f32(x)
    let out0: bool = !(ax <= r)
    if out0 || !(r > 0.0 as f32) {
        return 0.0 as f32
    }
    let s1: f32 = sinc_1d(ax)
    let s2: f32 = sinc_1d(ax / tau)
    return s1 * s2
}

// Gaussian() in v4/util/math.h. The density normalization cancels in a
// self-normalized pixel, but not in FP32 CDF rounding or a signed f / PDF.
fn filter_gaussian(x: f32, sigma: f32, offset: f32) -> f32 {
    let den: f32 = (2.0 as f32 * sigma) * sigma
    let root: f32 = ffi.sqrt_f32((6.2831855 as f32 * sigma) * sigma)
    let scale: f32 = 1.0 as f32 / root
    let e: f32 = spectrum.fast_exp(- (x * x) / den)
    return (scale * e) + offset
}

pub fn filter_eval(flt: usize, p: rec.Vec2f) -> f32 {
    let kind: i32 = mem.load_i32(flt + layout.PBRT_FILTER_KIND)
    let rx: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_X)
    let ry: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_Y)
    let pa: f32 = mem.load_f32(flt + layout.PBRT_FILTER_PARAM_A)
    let pb: f32 = mem.load_f32(flt + layout.PBRT_FILTER_PARAM_B)
    let px: f32 = p.x
    let py: f32 = p.y
    let ax: f32 = ffi.fabs_f32(px)
    let ay: f32 = ffi.fabs_f32(py)
    let ox: bool = ax > rx
    if ox || (ay > ry) {
        return 0.0 as f32
    }
    match kind {
        0 => {
            return 1.0 as f32
        }
        1 => {
            let tx: f32 = rx - ax
            let ty: f32 = ry - ay
            let txp: f32 = ffi.maxnum_f32(tx, 0.0 as f32)
            let typ: f32 = ffi.maxnum_f32(ty, 0.0 as f32)
            return txp * typ
        }
        3 => {
            let rx_b: bool = !(rx > 0.0 as f32)
            if rx_b || !(ry > 0.0 as f32) {
                return 0.0 as f32
            }
            let nx: f32 = px / rx
            let ny: f32 = py / ry
            let mx: f32 = mitchell_1d(nx, pa, pb)
            let my: f32 = mitchell_1d(ny, pa, pb)
            return mx * my
        }
        4 => {
            let lx: f32 = lanczos_1d(px, rx, pa)
            let ly: f32 = lanczos_1d(py, ry, pa)
            return lx * ly
        }
        _ => {
            let gx: f32 = filter_eval_1d(2, px, rx, pa, pb)
            let gy: f32 = filter_eval_1d(2, py, ry, pa, pb)
            return gx * gy
        }
    }
}

// As in v4 RNG::Uniform<Float>, round all 32 bits, then cap at OneMinusEpsilon.
pub fn rng_uniform_f32(rng: usize) -> f32 {
    let bits: i32 = ffi.lml_rng_uniform_u32(rng)
    let u: f32 = ffi.minnum_f32(bits as u32 as f32 * 2.3283064e-10 as f32, 0.99999994 as f32)
    return u
}

fn lanczos_coord(rng: usize, i: i32, r: f32) -> f32 {
    let u: f32 = rng_uniform_f32(rng)
    let t: f32 = (i as u32 as f32 + u) / 64.0 as f32
    let a: f32 = (1.0 as f32 - t) * r
    return (t * r) - a
}

// Match the 64x64 stratification in LanczosSincFilter::Integral. Sequence
// draws explicitly left-to-right (x then y). Never consume the path sampler here.
fn lanczos_integral(rx: f32, ry: f32, tau: f32) -> f32 {
    let rng: usize = mem.stack(layout.PBRT_RNG_SIZE, 8)
    ffi.lml_rng_init_default(rng)
    var i: i32 = 0
    var sum: f32 = 0.0 as f32
    var acc: f32 = 0.0
    loop {
        let y: i32 = (i as u32 >> 6 as u32) as i32
        let px: f32 = lanczos_coord(rng, i & 63, rx)
        let py: f32 = lanczos_coord(rng, y, ry)
        let fx: f32 = lanczos_1d(px, rx, tau)
        let fy: f32 = lanczos_1d(py, ry, tau)
        acc = sum + (fx * fy)
        let next: i32 = i + 1
        if !(next as u32 < 4096 as u32) {
            break
        }
        i = next
        sum = acc
    }
    let mean: f32 = acc / 4096.0 as f32
    return mean * ((rx * 4.0 as f32) * ry)
}

pub fn filter_integral(flt: usize) -> f32 {
    let kind: i32 = mem.load_i32(flt + layout.PBRT_FILTER_KIND)
    let rx: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_X)
    let ry: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_Y)
    let pa: f32 = mem.load_f32(flt + layout.PBRT_FILTER_PARAM_A)
    match kind {
        0 => {
            return (4.0 as f32 * rx) * ry
        }
        1 => {
            let tx2: f32 = rx * rx
            return tx2 * (ry * ry)
        }
        3 => {
            return (rx * ry) * 0.25 as f32
        }
        4 => {
            let li: f32 = lanczos_integral(rx, ry, pa)
            return li
        }
        _ => {
            let s2: f32 = 1.4142135 as f32 * pa
            if !(s2 > 0.0 as f32) {
                return 0.0 as f32
            }
            let arx: f32 = rx / s2
            let pb: f32 = mem.load_f32(flt + layout.PBRT_FILTER_PARAM_B)
            let same_r: bool = rx == ry
            let pb_neg: bool = pb < 0.0 as f32
            var erx: f32 = 0.0
            if same_r && (pb_neg && (pb >= -1.0 as f32)) {
                let erx_c: f32 = -pb
                erx = erx_c
            } else {
                let erx_n: f32 = ffi.lml_erff(arx)
                erx = erx_n
            }
            let ex: f32 = filter_gaussian(rx, pa, 0.0 as f32)
            let gix: f32 = erx - ((2.0 as f32 * rx) * ex)
            if same_r {
                return gix * gix
            }
            let ery: f32 = ffi.lml_erff(ry / s2)
            let ey: f32 = filter_gaussian(ry, pa, 0.0 as f32)
            return gix * (ery - ((2.0 as f32 * ry) * ey))
        }
    }
}

// 1D separable filter evaluation matching filter_eval (kind: 2=Gaussian, 3=Mitchell, 4=LanczosSinc)
fn filter_eval_1d(kind: i32, x: f32, r: f32, pa: f32, pb: f32) -> f32 {
    match kind {
        3 => {
            if !(r > 0.0 as f32) {
                return 0.0 as f32
            }
            let m: f32 = mitchell_1d(x / r, pa, pb)
            return m
        }
        4 => {
            let l: f32 = lanczos_1d(x, r, pa)
            return l
        }
        _ => {
            if !((2.0 as f32 * (pa * pa)) > 0.0 as f32) {
                return 0.0 as f32
            }
            let er: f32 = filter_gaussian(r, pa, 0.0 as f32)
            let d: f32 = filter_gaussian(x, pa, -er)
            let g: f32 = ffi.maxnum_f32(d, 0.0 as f32)
            return g
        }
    }
}

// v4 accumulates abs(value) * span / n, not abs(value) * (span / n).
fn filter_build_cdf(cdf: usize, values: usize, n: i32, r: f32) -> f32 {
    mem.store_f32(cdf, 0.0 as f32)
    let nf: f32 = n as f32
    let two_r: f32 = 2.0 as f32 * r
    var i: i32 = 0
    var acc: f32 = 0.0 as f32
    var acc1: f32 = 0.0
    loop {
        let v: f32 = mem.load_f32(values + i as u32 as i64 as usize * 4)
        let av: f32 = ffi.fabs_f32(v)
        acc1 = acc + ((av * two_r) / nf)
        let i1: i32 = i + 1
        mem.store_f32(cdf + i1 as u32 as i64 as usize * 4, acc1)
        if !(i1 < n) {
            break
        }
        i = i1
        acc = acc1
    }
    if !(acc1 == 0.0 as f32) {
        var jd: i32 = 1
        while jd < n {
            let cpd: usize = cdf + jd as u32 as i64 as usize * 4
            let cv0: f32 = mem.load_f32(cpd)
            mem.store_f32(cpd, cv0 / acc1)
            let jd1: i32 = jd + 1
            jd = jd1
        }
        mem.store_f32(cdf + n as u32 as i64 as usize * 4, 1.0 as f32)
        return acc1
    }
    var jz: i32 = 1
    loop {
        let cvz: f32 = jz as f32 / nf
        mem.store_f32(cdf + jz as u32 as i64 as usize * 4, cvz)
        let jz1: i32 = jz + 1
        if !(jz1 <= n) {
            break
        }
        jz = jz1
    }
    return acc1
}

// A single bounded allocation per published slot. Preserve each y row's
// actual FP32 normalization; even a separable kernel does not round like
// the product of independently normalized one-dimensional distributions.
fn filter_build_table(kind: i32, rx: f32, ry: f32, pa: f32, pb: f32, nx: i32, ny: i32) -> usize {
    let w: i64 = nx as u32 as i64
    let h: i64 = ny as u32 as i64
    let w1: i64 = w + 1
    let h1: i64 = h + 1
    let stride: i64 = w1 + w
    let head: i64 = h1 + h
    let tab: usize = ffi.lml_alloc_zero((head + (stride * h)) * 4 as i64)
    if tab == 0 {
        return tab
    }
    let marg: usize = tab + h1 as usize * 4
    let rows: usize = marg + h as usize * 4
    let wf: f32 = nx as u32 as f32
    let hf: f32 = ny as u32 as f32
    let nrx: f32 = -rx
    let nry: f32 = -ry
    var y: i64 = 0
    loop {
        let cdf: usize = rows + (stride * y) as usize * 4
        let values: usize = cdf + w1 as usize * 4
        let py: f32 = filter_lerp((y as u64 as f32 + 0.5 as f32) / hf, nry, ry)
        let vy: f32 = filter_eval_1d(kind, py, ry, pa, pb)
        var x: i64 = 0
        loop {
            let px: f32 = filter_lerp((x as u64 as f32 + 0.5 as f32) / wf, nrx, rx)
            let vx: f32 = filter_eval_1d(kind, px, rx, pa, pb)
            let v: f32 = vx * vy
            mem.store_f32(values + x as usize * 4, v)
            let xn: i64 = x + 1
            if !(xn as u64 < w as u64) {
                break
            }
            x = xn
        }
        let area: f32 = filter_build_cdf(cdf, values, nx, rx)
        mem.store_f32(marg + y as usize * 4, area)
        let yn: i64 = y + 1
        if !(yn as u64 < h as u64) {
            break
        }
        y = yn
    }
    let integral: f32 = filter_build_cdf(tab, marg, ny, ry)
    var j: i64 = 0
    loop {
        let vs: usize = (rows + (stride * j) as usize * 4) + w1 as usize * 4
        let rowint: f32 = mem.load_f32(marg + j as usize * 4)
        if rowint > 0.0 as f32 {
            let py0: f32 = rowint / integral
            var i: i64 = 0
            loop {
                let p: usize = vs + i as usize * 4
                let f: f32 = mem.load_f32(p)
                let abs: f32 = ffi.fabs_f32(f)
                let pdf: f32 = (abs / rowint) * py0
                let nz: bool = pdf > 0.0 as f32
                let safe: f32 = if nz { pdf } else { 1.0 as f32 }
                let wt: f32 = if nz { f / safe } else { 0.0 as f32 }
                mem.store_f32(p, wt)
                let in_value: i64 = i + 1
                if !(in_value as u64 < w as u64) {
                    break
                }
                i = in_value
            }
        }
        let jn: i64 = j + 1
        if !(jn as u64 < h as u64) {
            break
        }
        j = jn
    }
    return tab
}

fn filter_lerp(t: f32, a: f32, b: f32) -> f32 {
    let omt: f32 = 1.0 as f32 - t
    let p: f32 = t * b
    return (omt * a) + p
}

// Cold slow-path cache scan/populate for FilterSampler (16 thread-safe slots)
fn filter_sampler_get_slow(kind: i32, k1: i32, k2: i32, k3: i32, k4: i32, rx: f32, ry: f32, pa: f32, pb_eff: f32) -> usize {
    var idx: i64 = 0
    var exit_scan: i32 = 0
    var slot: usize = 0
    var st_p: usize = 0
    loop {
        if idx as u64 >= 16 as u64 {
            exit_scan = 0
            break
        }
        slot = data.flt_cache() + idx as usize * layout.FILTER_SAMPLER_SLOT_SIZE
        st_p = slot + layout.FILTER_SAMPLER_SLOT_STATE
        let st: i32 = mem.atomic_load_i32(st_p)
        if st != 2 {
            if st == 1 {
                ffi.lml_thread_yield()
            } else {
                let cx: rec.I32FlagResult = vec.exchange_i32(st_p, 0, 1)
                if cx.flag {
                    exit_scan = 1
                    break
                }
            }
            continue
        }
        let v_k0: i32 = mem.load_i32(slot + layout.FILTER_SAMPLER_SLOT_KIND)
        let v_k1: i32 = mem.load_i32(slot + layout.FILTER_SAMPLER_SLOT_RADIUS_X)
        let v_k2: i32 = mem.load_i32(slot + layout.FILTER_SAMPLER_SLOT_RADIUS_Y)
        let v_k3: i32 = mem.load_i32(slot + layout.FILTER_SAMPLER_SLOT_PARAM_A)
        let v_k4: i32 = mem.load_i32(slot + layout.FILTER_SAMPLER_SLOT_PARAM_B)
        let m0: bool = v_k0 == kind
        let m1: bool = v_k1 == k1
        let m2: bool = v_k2 == k2
        let m3: bool = v_k3 == k3
        let m4: bool = v_k4 == k4
        let m01: bool = m0 && m1
        if (m01 && (m2 && m3)) && m4 {
            exit_scan = 2
            break
        }
        let idx_next: i64 = idx + 1
        idx = idx_next
    }
    match exit_scan {
        0 => {
            return 0
        }
        1 => {
            let b_nx: usize = slot + layout.FILTER_SAMPLER_SLOT_NX
            let b_ny: usize = slot + layout.FILTER_SAMPLER_SLOT_NY
            let b_tab: usize = slot + layout.FILTER_SAMPLER_SLOT_TABLE
            mem.store_i32(slot + layout.FILTER_SAMPLER_SLOT_KIND, kind)
            mem.store_i32(slot + layout.FILTER_SAMPLER_SLOT_RADIUS_X, k1)
            mem.store_i32(slot + layout.FILTER_SAMPLER_SLOT_RADIUS_Y, k2)
            mem.store_i32(slot + layout.FILTER_SAMPLER_SLOT_PARAM_A, k3)
            mem.store_i32(slot + layout.FILTER_SAMPLER_SLOT_PARAM_B, k4)
            let nxf: f32 = 32.0 as f32 * rx
            let nyf: f32 = 32.0 as f32 * ry
            let x_fits: bool = nxf < 2.1474836e9 as f32
            if x_fits && (nyf < 2.1474836e9 as f32) {
                let gx: f32 = ffi.maxnum_f32(nxf, 1.0 as f32)
                let gy: f32 = ffi.maxnum_f32(nyf, 1.0 as f32)
                let nx: i32 = gx as i32
                let ny: i32 = gy as i32
                let fits: bool = (((nx as u32 as i64 << 1) + 3) * ny as u32 as i64) as u64 < 2305843009213693951 as u64
                if fits {
                    mem.store_i32(b_nx, nx)
                    mem.store_i32(b_ny, ny)
                    let tab: usize = filter_build_table(kind, rx, ry, pa, pb_eff, nx, ny)
                    if tab != 0 {
                        mem.store_usize(b_tab, tab)
                        mem.atomic_store_i32(st_p, 2)
                        return slot
                    }
                }
            }
            mem.atomic_store_i32(st_p, 0)
            return 0
        }
        _ => {
            return slot
        }
    }
}

// Fast slot-0 check for the common case of one filter per renderer.
fn filter_sampler_get(kind: i32, rx: f32, ry: f32, pa: f32, pb: f32) -> usize {
    let pb_eff: f32 = if kind == 3 { pb } else { 0.0 as f32 }
    let k1: i32 = mem.f32_bits(rx) as i32
    let k2: i32 = mem.f32_bits(ry) as i32
    let k3: i32 = mem.f32_bits(pa) as i32
    let k4: i32 = mem.f32_bits(pb_eff) as i32
    let s0_st: i32 = mem.atomic_load_i32(data.flt_cache() + layout.FILTER_SAMPLER_SLOT_STATE)
    if s0_st == 2 {
        let v0: i32 = mem.load_i32(data.flt_cache() + layout.FILTER_SAMPLER_SLOT_KIND)
        let v1: i32 = mem.load_i32(data.flt_cache() + layout.FILTER_SAMPLER_SLOT_RADIUS_X)
        let v2: i32 = mem.load_i32(data.flt_cache() + layout.FILTER_SAMPLER_SLOT_RADIUS_Y)
        let v3: i32 = mem.load_i32(data.flt_cache() + layout.FILTER_SAMPLER_SLOT_PARAM_A)
        let v4: i32 = mem.load_i32(data.flt_cache() + layout.FILTER_SAMPLER_SLOT_PARAM_B)
        let m0: bool = v0 == kind
        let m1: bool = v1 == k1
        let m2: bool = v2 == k2
        let m3: bool = v3 == k3
        let m4: bool = v4 == k4
        let m01: bool = m0 && m1
        if (m01 && (m2 && m3)) && m4 {
            return data.flt_cache()
        }
    }
    let sl: usize = filter_sampler_get_slow(kind, k1, k2, k3, k4, rx, ry, pa, pb_eff)
    return sl
}

// v4 FindInterval: choose the last lower edge <= u and also return its bin.
fn filter_pc1d_sample(cdf: usize, n: i32, r: f32, u: f32) -> rec.F32I64Result {
    let sz0: i32 = n - 1
    var first: i32 = 1
    var sz: i32 = sz0
    while sz > 0 {
        let half: i32 = (sz as u32 >> 1 as u32) as i32
        let mid: i32 = first + half
        let cm: f32 = mem.load_f32(cdf + mid as u32 as i64 as usize * 4)
        let le: bool = cm <= u
        let mid1: i32 = mid + 1
        let sz_hi: i32 = sz - (half + 1)
        let first_n: i32 = if le { mid1 } else { first }
        let sz_n: i32 = if le { sz_hi } else { half }
        first = first_n
        sz = sz_n
    }
    let o0: i32 = first - 1
    let o1: i32 = if o0 < 0 { 0 } else { o0 }
    let nm1: i32 = n - 1
    let o: i32 = if o1 > nm1 { nm1 } else { o1 }
    let o64: i64 = o as u32 as i64
    let o1_64: i64 = o64 + 1
    let c0: f32 = mem.load_f32(cdf + o64 as usize * 4)
    let c1: f32 = mem.load_f32(cdf + o1_64 as usize * 4)
    let du0: f32 = u - c0
    let dc: f32 = c1 - c0
    let dc_pos: bool = dc > 0.0 as f32
    let du: f32 = if dc_pos { du0 / dc } else { du0 }
    let num: f32 = o as f32 + du
    let t: f32 = num / n as f32
    let pos: f32 = filter_lerp(t, -r, r)
    let a: rec.F32I64Result = rec.F32I64Result { a: pos, b: 0 }
    let b: rec.F32I64Result = vec.with_f32_i64_result_1(a, o64)
    return b
}

// Importance sample pixel filter offset p in [-rx,rx]x[-ry,ry]; stores weight into *out_w
pub fn filter_sample(flt: usize, u: rec.Vec2f, out_w: usize) -> rec.Vec2f {
    let f4: usize = flt + layout.PBRT_FILTER_PARAM_B
    let kind: i32 = mem.load_i32(flt + layout.PBRT_FILTER_KIND)
    let rx: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_X)
    let ry: f32 = mem.load_f32(flt + layout.PBRT_FILTER_RADIUS_Y)
    let pa: f32 = mem.load_f32(flt + layout.PBRT_FILTER_PARAM_A)
    let ux: f32 = u.x
    let uy: f32 = u.y
    match kind {
        0 => {
            let bx0: f32 = -1.0 as f32 + (2.0 as f32 * ux)
            let by0: f32 = -1.0 as f32 + (2.0 as f32 * uy)
            let bx: f32 = bx0 * rx
            let by: f32 = by0 * ry
            mem.store_f32(out_w, 1.0 as f32)
            let bp0: rec.Vec2f = rec.Vec2f { x: bx, y: 0.0 }
            let bp1: rec.Vec2f = vec.with_vec2f_1(bp0, by)
            return bp1
        }
        1 => {
            let lx: bool = ux < 0.5 as f32
            let tx_a1: f32 = ffi.lml_safe_sqrtf(2.0 as f32 * ux)
            let tx_a: f32 = tx_a1 - 1.0 as f32
            let tx_b2: f32 = ffi.lml_safe_sqrtf(2.0 as f32 * (1.0 as f32 - ux))
            let tx_u: f32 = if lx { tx_a } else { 1.0 as f32 - tx_b2 }
            let tx: f32 = tx_u * rx
            let ly: bool = uy < 0.5 as f32
            let ty_a1: f32 = ffi.lml_safe_sqrtf(2.0 as f32 * uy)
            let ty_a: f32 = ty_a1 - 1.0 as f32
            let ty_b2: f32 = ffi.lml_safe_sqrtf(2.0 as f32 * (1.0 as f32 - uy))
            let ty_u: f32 = if ly { ty_a } else { 1.0 as f32 - ty_b2 }
            let ty: f32 = ty_u * ry
            mem.store_f32(out_w, 1.0 as f32)
            let tp0: rec.Vec2f = rec.Vec2f { x: tx, y: 0.0 }
            let tp1: rec.Vec2f = vec.with_vec2f_1(tp0, ty)
            return tp1
        }
        _ => {
            let is_k3: bool = kind == 3
            let is_k4: bool = kind == 4
            let k_eff2: i32 = if is_k4 { 4 } else { if is_k3 { 3 } else { 2 } }
            let rx_bad: bool = !(rx > 0.0 as f32)
            let r_bad: bool = rx_bad || !(ry > 0.0 as f32)
            let is_k2: bool = k_eff2 == 2
            if r_bad || (is_k2 && !(pa > 0.0 as f32)) {
                mem.store_f32(out_w, 1.0 as f32)
                return rec.zero_vec2f()
            }
            let pb_t: f32 = mem.load_f32(f4)
            let slot: usize = filter_sampler_get(k_eff2, rx, ry, pa, pb_t)
            if slot == 0 {
                let ux0: f32 = -1.0 as f32 + (2.0 as f32 * ux)
                let uy0: f32 = -1.0 as f32 + (2.0 as f32 * uy)
                let px: f32 = ux0 * rx
                let py: f32 = uy0 * ry
                let p0: rec.Vec2f = rec.Vec2f { x: px, y: 0.0 }
                let p1: rec.Vec2f = vec.with_vec2f_1(p0, py)
                let w: f32 = filter_eval(flt, p1)
                mem.store_f32(out_w, w)
                return p1
            }
            let nx_v: i32 = mem.load_i32(slot + layout.FILTER_SAMPLER_SLOT_NX)
            let ny_v: i32 = mem.load_i32(slot + layout.FILTER_SAMPLER_SLOT_NY)
            let tab: usize = mem.load_usize(slot + layout.FILTER_SAMPLER_SLOT_TABLE)
            let ys: rec.F32I64Result = filter_pc1d_sample(tab, ny_v, ry, uy)
            let w64: i64 = nx_v as u32 as i64
            let h64: i64 = ny_v as u32 as i64
            let w1: i64 = w64 + 1
            let head: i64 = (h64 + h64) + 1
            let cdf: usize = tab + (head + ((w1 + w64) * ys.b)) as usize * 4
            let xs: rec.F32I64Result = filter_pc1d_sample(cdf, nx_v, rx, ux)
            let wt: f32 = mem.load_f32((cdf + w1 as usize * 4) + xs.b as usize * 4)
            mem.store_f32(out_w, wt)
            let fp0: rec.Vec2f = rec.Vec2f { x: xs.a, y: 0.0 }
            let fp1: rec.Vec2f = vec.with_vec2f_1(fp0, ys.a)
            return fp1
        }
    }
}

// FilmBase::SampleBounds extends the pixel crop by the reconstruction filter.
// Return xmin, ymin, xmax, ymax for both camera importance and MLT sampling.
pub fn film_sample_bounds(film: usize) -> rec.F32x4 {
    let imin: rec.I32x2 = codec.read_i32x2(film + layout.PBRT_FILM_X0)
    let imax: rec.I32x2 = codec.read_i32x2(film + layout.PBRT_FILM_X1)
    let radius: rec.F32x2 = codec.read_f32x2(film + layout.PBRT_FILM_PIXEL_FILTER + layout.PBRT_FILTER_RADIUS_X)
    let lo0: rec.F32x2 = vec.fsub_f32x2(vec.sitofp_i32x2_to_f32x2(imin), radius)
    let hi0: rec.F32x2 = vec.fadd_f32x2(vec.sitofp_i32x2_to_f32x2(imax), radius)
    let lo: rec.F32x2 = vec.fadd_f32x2(lo0, rec.F32x2 { x: 0.5 as f32, y: 0.5 as f32 })
    let bounds: rec.F32x4 = vec.swizzle_f32x2_0_1_2_3(lo, vec.fsub_f32x2(hi0, rec.F32x2 { x: 0.5 as f32, y: 0.5 as f32 }))
    return bounds
}

pub fn film_init(film: usize, w: i32, h: i32, x0: i32, y0: i32, x1: i32, y1: i32, max_comp: f32, flt: usize) -> i32 {
    if film == 0 {
        return 0
    }
    let f0: usize = film + layout.PBRT_FILM_WIDTH
    let f1: usize = film + layout.PBRT_FILM_HEIGHT
    let f2: usize = film + layout.PBRT_FILM_X0
    let f3: usize = film + layout.PBRT_FILM_Y0
    let f4: usize = film + layout.PBRT_FILM_X1
    let f5: usize = film + layout.PBRT_FILM_Y1
    let f9: usize = film + layout.PBRT_FILM_PIXELS
    let f11: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    codec.write_film_options(film + layout.PBRT_FILM_OPTIONS, rec.zero_film_options())
    mem.store_usize(film + layout.PBRT_FILM_AUX, 0)
    mem.store_i32(f0, 0)
    mem.store_i32(f1, 0)
    mem.store_i32(f2, 0)
    mem.store_i32(f3, 0)
    mem.store_i32(f4, 0)
    mem.store_i32(f5, 0)
    mem.store_f32(film + layout.PBRT_FILM_IMAGING_RATIO, 1.0 as f32)
    mem.store_f32(film + layout.PBRT_FILM_MAX_COMPONENT, max_comp)
    mem.store_i32(film + layout.PBRT_FILM_FLAGS, 0)
    mem.store_usize(f9, 0)
    mem.store_usize(film + layout.PBRT_FILM_SPLATS, 0)
    if flt != 0 {
        let fv: rec.PbrtFilter = codec.read_pbrt_filter(flt)
        codec.write_pbrt_filter(f11, fv)
        filter_prepare_cache(f11)
    } else {
        filter_init_default(f11)
    }
    let wb: bool = w <= 0
    if wb || (h <= 0) {
        return 0
    }
    let npix: i64 = w as i64 * h as i64
    let np_lo: bool = npix <= 0
    if np_lo || (npix > 268435456) {
        return 0
    }
    let x0_a: i32 = if x0 < 0 { 0 } else { x0 }
    let cx0: i32 = if x0_a > w { w } else { x0_a }
    let x1_a: i32 = if x1 < 0 { 0 } else { x1 }
    let cx1: i32 = if x1_a > w { w } else { x1_a }
    let y0_a: i32 = if y0 < 0 { 0 } else { y0 }
    let cy0: i32 = if y0_a > h { h } else { y0_a }
    let y1_a: i32 = if y1 < 0 { 0 } else { y1 }
    let cy1: i32 = if y1_a > h { h } else { y1_a }
    let ex: bool = cx0 >= cx1
    if ex || (cy0 >= cy1) {
        return 0
    }
    let pix: usize = ffi.lml_alloc_zero_with_hugepage_hint(npix << 5)
    if pix == 0 {
        return 0
    }
    mem.store_i32(f0, w)
    mem.store_i32(f1, h)
    mem.store_i32(f2, cx0)
    mem.store_i32(f3, cy0)
    mem.store_i32(f4, cx1)
    mem.store_i32(f5, cy1)
    mem.store_usize(f9, pix)
    return 1
}

pub fn film_set_imaging_ratio(film: usize, ratio: f32) {
    if film == 0 {
        return
    }
    let pos: bool = ratio > 0.0 as f32
    if !(pos && ((ratio - ratio) == 0.0 as f32)) {
        return
    }
    mem.store_f32(film + layout.PBRT_FILM_IMAGING_RATIO, ratio)
}

fn film_eval_pairs(pairs: usize, nfloats: i32, lam: f32) -> f32 {
    let bad0: bool = pairs == 0
    let n: i32 = nfloats / 2
    if bad0 || (n <= 0) {
        return 0.0 as f32
    }
    let l0: f32 = mem.load_f32(pairs)
    if lam <= l0 {
        let v0_f: f32 = mem.load_f32(pairs + 4)
        return v0_f
    }
    let nm1: i32 = n - 1
    let lnp: usize = pairs + (nm1 << 1) as i64 as usize * 4
    let ln: f32 = mem.load_f32(lnp)
    if !(lam >= ln) {
        if n != 1 {
            var i: i32 = 0
            var exit_loop: i32 = 0
            var a0p: usize = 0
            var la: f32 = 0.0
            var lb: f32 = 0.0
            loop {
                if i >= nm1 {
                    exit_loop = 0
                    break
                }
                a0p = pairs + (i << 1) as i64 as usize * 4
                la = mem.load_f32(a0p)
                lb = mem.load_f32(a0p + 8)
                if lam <= lb {
                    exit_loop = 1
                    break
                }
                let i1: i32 = i + 1
                i = i1
            }
            if exit_loop != 0 {
                let va: f32 = mem.load_f32(a0p + 4)
                let vb: f32 = mem.load_f32(a0p + 12)
                let den: f32 = lb - la
                let zden: bool = den <= 0.0 as f32
                let t: f32 = if zden { 0.0 as f32 } else { (lam - la) / den }
                let res: f32 = float_bits.lerp(t, va, vb)
                return res
            }
        }
    }
    let vl: f32 = mem.load_f32(lnp + 4)
    return vl
}

fn film_eval_xy(xs: usize, ys: usize, n: i32, lam: f32) -> f32 {
    if n <= 0 {
        return 0.0 as f32
    }
    let l0: f32 = mem.load_f32(xs)
    let nm1: i32 = n - 1
    let nm1_64: i64 = nm1 as i64
    let ln: f32 = mem.load_f32(xs + nm1_64 as usize * 4)
    let lt0: bool = lam < l0
    if lt0 || (lam > ln) {
        return 0.0 as f32
    }
    var i: i32 = 0
    var exit_loop: i32 = 0
    var i64_value: i64 = 0
    var la: f32 = 0.0
    var lb: f32 = 0.0
    loop {
        if i >= nm1 {
            exit_loop = 0
            break
        }
        i64_value = i as i64
        let x0p: usize = xs + i64_value as usize * 4
        la = mem.load_f32(x0p)
        lb = mem.load_f32(x0p + 4)
        if lam <= lb {
            exit_loop = 1
            break
        }
        let i1: i32 = i + 1
        i = i1
    }
    if exit_loop == 0 {
        let yl: f32 = mem.load_f32(ys + nm1_64 as usize * 4)
        return yl
    }
    let y0p: usize = ys + i64_value as usize * 4
    let va: f32 = mem.load_f32(y0p)
    let vb: f32 = mem.load_f32(y0p + 4)
    let den: f32 = lb - la
    let zden: bool = den <= 0.0 as f32
    let t: f32 = if zden { 0.0 as f32 } else { (lam - la) / den }
    let res: f32 = float_bits.lerp(t, va, vb)
    return res
}

fn film_ensure_sensor_lut(sid: i32) -> usize {
    let nf_r: usize = mem.stack(4, 4)
    let nf_g: usize = mem.stack(4, 4)
    let nf_b: usize = mem.stack(4, 4)
    let dummy_n: usize = mem.stack(4, 4)
    let lo_ok: bool = sid >= 1
    if lo_ok && (sid <= 17) {
        let idx64: i64 = (sid - 1) as u32 as i64
        let rdp: usize = data.sensor_lut_ready() + idx64 as usize * 4
        let buf: usize = data.sensor_lut_buf() + idx64 as usize * 7552
        let rdy: i32 = mem.atomic_load_i32(rdp)
        if rdy != 0 {
            return buf
        }
        let dp: usize = data.sensor_descs() + idx64 as usize * layout.PBRT_SENSOR_DESC_SIZE
        let rn: usize = mem.load_usize(dp + layout.PBRT_SENSOR_DESC_RED)
        let gn: usize = mem.load_usize(dp + layout.PBRT_SENSOR_DESC_GREEN)
        let bn: usize = mem.load_usize(dp + layout.PBRT_SENSOR_DESC_BLUE)
        let rp: usize = spectrum_data.find_named_spectrum(rn, nf_r, dummy_n)
        let gp: usize = spectrum_data.find_named_spectrum(gn, nf_g, dummy_n)
        let bp: usize = spectrum_data.find_named_spectrum(bn, nf_b, dummy_n)
        let nfr: i32 = mem.load_i32(nf_r)
        let nfg: i32 = mem.load_i32(nf_g)
        let nfb: i32 = mem.load_i32(nf_b)
        let ok_r: bool = rp != 0
        let ok_g: bool = gp != 0
        let ok_b: bool = bp != 0
        if (ok_r && ok_g) && ok_b {
            var k: i32 = 0
            loop {
                let lam_f: f32 = (k + 360) as f32
                let vr: f32 = film_eval_pairs(rp, nfr, lam_f)
                let vg: f32 = film_eval_pairs(gp, nfg, lam_f)
                let vb: f32 = film_eval_pairs(bp, nfb, lam_f)
                let v0: rec.F32x4 = vec.with_f32x4_0(rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }, vr)
                let v1: rec.F32x4 = vec.with_f32x4_1(v0, vg)
                let v2: rec.F32x4 = vec.with_f32x4_2(v1, vb)
                codec.write_f32x4(buf + k as u32 as i64 as usize * 16, v2)
                let k1: i32 = k + 1
                if !(k1 < 471) {
                    break
                }
                k = k1
            }
            codec.write_f32x4(buf + 7536, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
            mem.atomic_store_i32(rdp, 1)
            return buf
        }
    }
    let cie: usize = spectrum.spectrum_cie_xyz_lut()
    return cie
}

pub fn film_lookup_sensor_id(name: usize) -> i32 {
    if name == 0 {
        return 0
    }
    var i: i64 = 0
    var exit_loop: i32 = 0
    loop {
        let dp: usize = data.sensor_descs() + i as usize * layout.PBRT_SENSOR_DESC_SIZE + layout.PBRT_SENSOR_DESC_NAME
        let sn: usize = mem.load_usize(dp)
        let eq: i32 = ffi.lml_str_eq(name, sn)
        if eq != 0 {
            exit_loop = 0
            break
        }
        let i1: i64 = i + 1
        if i1 as u64 < 17 as u64 {
            i = i1
            continue
        }
        exit_loop = 1
        break
    }
    return if exit_loop == 0 { i as i32 + 1 } else { 0 }
}

pub fn film_set_sensor_id(film: usize, sid: i32) {
    if film == 0 {
        return
    }
    let lo_ok: bool = sid >= 0
    let s_cl: i32 = if lo_ok && (sid <= 17) { sid } else { 0 }
    let f8: usize = film + layout.PBRT_FILM_FLAGS
    let old8: i32 = mem.load_i32(f8)
    let keep: i32 = old8 & - 497
    mem.store_i32(f8, keep | (s_cl << 4))
    if !(s_cl > 0) {
        return
    }
    film_ensure_sensor_lut(s_cl)
}

fn film_set_sensor(film: usize, name: usize) {
    let sid: i32 = film_lookup_sensor_id(name)
    film_set_sensor_id(film, sid)
}

pub fn film_sensor_lut(film: usize) -> usize {
    if film != 0 {
        let v8: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
        let sid: i32 = (v8 as u32 >> 4 as u32) as i32 & 31
        if sid != 0 {
            let lut: usize = film_ensure_sensor_lut(sid)
            return lut
        }
    }
    let cie: usize = spectrum.spectrum_cie_xyz_lut()
    return cie
}

pub fn film_set_whitebalance(film: usize, wb_temp: f32) {
    if film == 0 {
        return
    }
    let positive: bool = wb_temp > 0.0 as f32
    let wb: f32 = if positive && (wb_temp < mem.f32_from_bits(0x7f800000)) { wb_temp } else { 0.0 as f32 }
    mem.store_f32(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WHITE_BALANCE, wb)
}

fn film_xy_to_xyz(x: f32, y: f32) -> rec.Vec3f {
    if y == 0.0 as f32 {
        let rz: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
        return rz
    }
    let X: f32 = x / y
    let r: rec.Vec3f = linalg_shims.vec3_make(X, 1.0 as f32, (1.0 as f32 - (x + y)) / y)
    return r
}

// Populate [471 x float] with Spectra::D(temp_k) over 360..830nm matching v4/src/pbrt/util/spectrum.cpp
fn film_build_d_illum(temp_k: f32, out471: usize) {
    let svals: usize = mem.stack(428, 4)
    let cct: f32 = (temp_k * 1.4388 as f32) / 1.438 as f32
    if cct < 4000.0 as f32 {
        var bi: i32 = 0
        loop {
            let bv: f32 = spectrum.blackbody_normalized((bi + 360) as f32, cct)
            mem.store_f32(out471 + bi as u32 as i64 as usize * 4, bv)
            let bi1: i32 = bi + 1
            if !(bi1 < 471) {
                break
            }
            bi = bi1
        }
        return
    }
    let t_sq: f32 = cct * cct
    let t_cube: f32 = t_sq * cct
    let le7k: bool = cct <= 7000.0 as f32
    let c3: f32 = if le7k { -4.607e9 as f32 } else { -2.0064001e9 as f32 }
    let c2: f32 = if le7k { 2.9678e6 as f32 } else { 1.9018e6 as f32 }
    let c1: f32 = if le7k { 99.11 as f32 } else { 247.48001 as f32 }
    let c0: f32 = if le7k { 0.244063 as f32 } else { 0.23704 as f32 }
    let x3: f32 = c3 / t_cube
    let x2: f32 = c2 / t_sq
    let x1: f32 = c1 / cct
    let x: f32 = ((x3 + x2) + x1) + c0
    let mx2: f32 = (-3.0 as f32 * x) * x
    let y: f32 = (mx2 + (2.87 as f32 * x)) - 0.275 as f32
    let ma: f32 = 0.0241 as f32 + (0.2562 as f32 * x)
    let M: f32 = ma + (-0.7341 as f32 * y)
    let m1a: f32 = -1.3515 as f32 + (-1.7703 as f32 * x)
    let M1: f32 = (m1a + (5.9114 as f32 * y)) / M
    let m2a: f32 = 0.03 as f32 + (-31.4424 as f32 * x)
    let M2: f32 = (m2a + (30.0717 as f32 * y)) / M
    var si: i32 = 0
    var di: i32 = 0
    loop {
        let si64: i64 = si as u32 as i64
        let v0s: f32 = mem.load_f32(data.spec_cie_s0() + si64 as usize * 4)
        let v1s: f32 = mem.load_f32(data.spec_cie_s1() + si64 as usize * 4)
        let v2s: f32 = mem.load_f32(data.spec_cie_s2() + si64 as usize * 4)
        let t1: f32 = v0s + (v1s * M1)
        mem.store_f32(svals + si64 as usize * 4, ((t1 + (v2s * M2)) as f64 * 0.01) as f32)
        let si1: i32 = si + 1
        if si1 < 107 {
            si = si1
            continue
        }
        di = 0
        break
    }
    loop {
        let dv: f32 = film_eval_xy(data.spec_cie_s_lambda(), svals, 107, (di + 360) as f32)
        mem.store_f32(out471 + di as u32 as i64 as usize * 4, dv)
        let di1: i32 = di + 1
        if !(di1 < 471) {
            break
        }
        di = di1
    }
}

// Compute CIE xy chromaticity of Spectra::D(temp_k)
fn film_d_illum_xy(temp_k: f32) -> rec.Vec2f {
    let d_ill: usize = mem.stack(1884, 4)
    film_build_d_illum(temp_k, d_ill)
    var i: i32 = 0
    var sx: f32 = 0.0 as f32
    var sy: f32 = 0.0 as f32
    var sz: f32 = 0.0 as f32
    var sx1: f32 = 0.0
    var sy1: f32 = 0.0
    var sz1: f32 = 0.0
    loop {
        let i64_value: i64 = i as u32 as i64
        let v: f32 = mem.load_f32(d_ill + i64_value as usize * 4)
        let cx: f32 = mem.load_f32(data.spec_cie_x() + i64_value as usize * 4)
        let cy: f32 = mem.load_f32(data.spec_cie_y() + i64_value as usize * 4)
        let cz: f32 = mem.load_f32(data.spec_cie_z() + i64_value as usize * 4)
        sx1 = sx + (v * cx)
        sy1 = sy + (v * cy)
        sz1 = sz + (v * cz)
        let i1: i32 = i + 1
        if !(i1 < 471) {
            break
        }
        i = i1
        sx = sx1
        sy = sy1
        sz = sz1
    }
    let sum: f32 = (sx1 + sy1) + sz1
    let pos: bool = sum > 0.0 as f32
    let rx: f32 = sx1 / sum
    let ry: f32 = sy1 / sum
    let fx: f32 = if pos { rx } else { 0.31272694 as f32 }
    let fy: f32 = if pos { ry } else { 0.3290232 as f32 }
    let r0: rec.Vec2f = rec.Vec2f { x: fx, y: 0.0 }
    let r1: rec.Vec2f = vec.with_vec2f_1(r0, fy)
    return r1
}

// Compute 3x3 XYZFromSensorRGB for named camera sensor (sid in 1..17) via 24 ColorChecker swatches least squares
fn film_compute_named_sensor_xyz_mat(sid: i32, wb_temp: f32, out_xyz_from_sensor: usize) -> i32 {
    let d_ill: usize = mem.stack(1884, 4)
    let d65_ill: usize = mem.stack(1884, 4)
    let nf_d65: usize = mem.stack(4, 4)
    let dn_d65: usize = mem.stack(4, 4)
    let ata: usize = mem.stack(36, 4)
    let atb: usize = mem.stack(36, 4)
    let atai: usize = mem.stack(36, 4)
    let mt: usize = mem.stack(36, 4)
    let slut: usize = film_ensure_sensor_lut(sid)
    let wb_eff: f32 = if wb_temp > 0.0 as f32 { wb_temp } else { 6500.0 as f32 }
    film_build_d_illum(wb_eff, d_ill)
    let d65_p: usize = spectrum_data.find_named_spectrum(mem.literal("stdillum-D65"), nf_d65, dn_d65)
    let nfd65: i32 = mem.load_i32(nf_d65)
    if d65_p == 0 {
        return 0
    }
    var k: i32 = 0
    var wg: f32 = 0.0 as f32
    var wy: f32 = 0.0 as f32
    var d65y: f32 = 0.0 as f32
    var wg1: f32 = 0.0
    var wy1: f32 = 0.0
    var d65y1: f32 = 0.0
    loop {
        let v65: f32 = film_eval_pairs(d65_p, nfd65, (k + 360) as f32)
        let k64: i64 = k as u32 as i64
        mem.store_f32(d65_ill + k64 as usize * 4, v65)
        let vdi: f32 = mem.load_f32(d_ill + k64 as usize * 4)
        let sl_v: rec.F32x4 = codec.read_f32x4(slut + k64 as usize * 16)
        let cy: f32 = mem.load_f32(data.spec_cie_y() + k64 as usize * 4)
        let p_wg: f32 = vdi * sl_v.y
        let p_wy: f32 = vdi * cy
        let p_65: f32 = v65 * cy
        wg1 = wg + p_wg
        wy1 = wy + p_wy
        d65y1 = d65y + p_65
        let k1: i32 = k + 1
        if !(k1 < 471) {
            break
        }
        k = k1
        wg = wg1
        wy = wy1
        d65y = d65y1
    }
    let wg_ok: bool = wg1 > 0.0 as f32
    if !(wg_ok && (d65y1 > 0.0 as f32)) {
        return 0
    }
    let ratio: f32 = wy1 / wg1
    codec.write_f32_array9(ata, rec.zero_f32_array9())
    codec.write_f32_array9(atb, rec.zero_f32_array9())
    var s: i32 = 0
    while !(s >= 24) {
        let sw_row: usize = data.cc_swatches() + s as u32 as i64 as usize * 144
        var lk: i32 = 0
        var cr: f32 = 0.0 as f32
        var cg: f32 = 0.0 as f32
        var cb: f32 = 0.0 as f32
        var ox: f32 = 0.0 as f32
        var oy: f32 = 0.0 as f32
        var oz: f32 = 0.0 as f32
        var cr1: f32 = 0.0
        var cg1: f32 = 0.0
        var cb1: f32 = 0.0
        var ox1: f32 = 0.0
        var oy1: f32 = 0.0
        var oz1: f32 = 0.0
        loop {
            let lk_lo: i32 = if lk < 20 { 20 } else { lk }
            let lk_off: i32 = (if lk_lo > 370 { 370 } else { lk_lo }) - 20
            let seg: i32 = lk_off / 10
            let rem: i32 = lk_off % 10
            let seg_is35: bool = seg >= 35
            let si_a: i32 = if seg_is35 { 34 } else { seg }
            let si_b: i32 = si_a + 1
            let tf: f32 = if seg_is35 { 1.0 as f32 } else { rem as f32 / 10.0 as f32 }
            let swv0: f32 = mem.load_f32(sw_row + si_a as u32 as i64 as usize * 4)
            let swv1: f32 = mem.load_f32(sw_row + si_b as u32 as i64 as usize * 4)
            let sw_f: f32 = float_bits.lerp(tf, swv0, swv1)
            let lk64: i64 = lk as u32 as i64
            let ldi_f: f32 = mem.load_f32(d_ill + lk64 as usize * 4)
            let ld65_f: f32 = mem.load_f32(d65_ill + lk64 as usize * 4)
            let lsl_v: rec.F32x4 = codec.read_f32x4(slut + lk64 as usize * 16)
            let lcx_f: f32 = mem.load_f32(data.spec_cie_x() + lk64 as usize * 4)
            let lcy_f: f32 = mem.load_f32(data.spec_cie_y() + lk64 as usize * 4)
            let lcz_f: f32 = mem.load_f32(data.spec_cie_z() + lk64 as usize * 4)
            let dcr: f32 = (lsl_v.x * sw_f) * ldi_f
            let dcg: f32 = (lsl_v.y * sw_f) * ldi_f
            let dcb: f32 = (lsl_v.z * sw_f) * ldi_f
            let dox: f32 = (lcx_f * sw_f) * ld65_f
            let doy: f32 = (lcy_f * sw_f) * ld65_f
            let doz: f32 = (lcz_f * sw_f) * ld65_f
            cr1 = cr + dcr
            cg1 = cg + dcg
            cb1 = cb + dcb
            ox1 = ox + dox
            oy1 = oy + doy
            oz1 = oz + doz
            let lk1: i32 = lk + 1
            if !(lk1 <= 470) {
                break
            }
            lk = lk1
            cr = cr1
            cg = cg1
            cb = cb1
            ox = ox1
            oy = oy1
            oz = oz1
        }
        let a0: f32 = cr1 / wg1
        let a1: f32 = cg1 / wg1
        let a2: f32 = cb1 / wg1
        let b0: f32 = (ox1 / d65y1) * ratio
        let b1: f32 = (oy1 / d65y1) * ratio
        let b2: f32 = (oz1 / d65y1) * ratio
        let aa1: usize = ata + 4
        let aa2: usize = ata + 8
        let aa3: usize = ata + 12
        let aa4: usize = ata + 16
        let aa5: usize = ata + 20
        let aa6: usize = ata + 24
        let aa7: usize = ata + 28
        let aa8: usize = ata + 32
        let ab1: usize = atb + 4
        let ab2: usize = atb + 8
        let ab3: usize = atb + 12
        let ab4: usize = atb + 16
        let ab5: usize = atb + 20
        let ab6: usize = atb + 24
        let ab7: usize = atb + 28
        let ab8: usize = atb + 32
        let va0: f32 = mem.load_f32(ata)
        let va1: f32 = mem.load_f32(aa1)
        let va2: f32 = mem.load_f32(aa2)
        let va3: f32 = mem.load_f32(aa3)
        let va4: f32 = mem.load_f32(aa4)
        let va5: f32 = mem.load_f32(aa5)
        let va6: f32 = mem.load_f32(aa6)
        let va7: f32 = mem.load_f32(aa7)
        let va8: f32 = mem.load_f32(aa8)
        let pa00: f32 = a0 * a0
        let pa01: f32 = a0 * a1
        let pa02: f32 = a0 * a2
        let pa11: f32 = a1 * a1
        let pa12: f32 = a1 * a2
        let pa22: f32 = a2 * a2
        let na0: f32 = va0 + pa00
        let na1: f32 = va1 + pa01
        let na2: f32 = va2 + pa02
        let na3: f32 = va3 + pa01
        let na4: f32 = va4 + pa11
        let na5: f32 = va5 + pa12
        let na6: f32 = va6 + pa02
        let na7: f32 = va7 + pa12
        let na8: f32 = va8 + pa22
        mem.store_f32(ata, na0)
        mem.store_f32(aa1, na1)
        mem.store_f32(aa2, na2)
        mem.store_f32(aa3, na3)
        mem.store_f32(aa4, na4)
        mem.store_f32(aa5, na5)
        mem.store_f32(aa6, na6)
        mem.store_f32(aa7, na7)
        mem.store_f32(aa8, na8)
        let vb0: f32 = mem.load_f32(atb)
        let vb1: f32 = mem.load_f32(ab1)
        let vb2: f32 = mem.load_f32(ab2)
        let vb3: f32 = mem.load_f32(ab3)
        let vb4: f32 = mem.load_f32(ab4)
        let vb5: f32 = mem.load_f32(ab5)
        let vb6: f32 = mem.load_f32(ab6)
        let vb7: f32 = mem.load_f32(ab7)
        let vb8: f32 = mem.load_f32(ab8)
        let pb00: f32 = a0 * b0
        let pb01: f32 = a0 * b1
        let pb02: f32 = a0 * b2
        let pb10: f32 = a1 * b0
        let pb11: f32 = a1 * b1
        let pb12: f32 = a1 * b2
        let pb20: f32 = a2 * b0
        let pb21: f32 = a2 * b1
        let pb22: f32 = a2 * b2
        let nb0: f32 = vb0 + pb00
        let nb1: f32 = vb1 + pb01
        let nb2: f32 = vb2 + pb02
        let nb3: f32 = vb3 + pb10
        let nb4: f32 = vb4 + pb11
        let nb5: f32 = vb5 + pb12
        let nb6: f32 = vb6 + pb20
        let nb7: f32 = vb7 + pb21
        let nb8: f32 = vb8 + pb22
        mem.store_f32(atb, nb0)
        mem.store_f32(ab1, nb1)
        mem.store_f32(ab2, nb2)
        mem.store_f32(ab3, nb3)
        mem.store_f32(ab4, nb4)
        mem.store_f32(ab5, nb5)
        mem.store_f32(ab6, nb6)
        mem.store_f32(ab7, nb7)
        mem.store_f32(ab8, nb8)
        let s1: i32 = s + 1
        s = s1
    }
    let inv: i32 = linalg_shims.mat3_invert(ata, atai)
    if inv == 0 {
        return 0
    }
    linalg_shims.mat3_mul(atai, atb, mt)
    var n: i64 = 0
    loop {
        let row: i64 = (n as u64 / 3 as u64) as i64
        let ip: usize = mt + (((n as u64 % 3 as u64) as i64 * 3) + row) as usize * 4
        let v: f32 = mem.load_f32(ip)
        mem.store_f32(out_xyz_from_sensor + n as usize * 4, v)
        let next: i64 = n + 1
        if !(next as u64 < 9 as u64) {
            break
        }
        n = next
    }
    return 1
}

// Compute final 3x3 outputRGBFromSensorRGB = outputColorSpace.RGBFromXYZ * XYZFromSensorRGB
fn film_compute_out_rgb_from_sensor(sid: i32, wb_temp: f32, output_cs: usize, out_mat: usize) {
    let diag: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let tmp1: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let xyz_from_sens: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let srgb: usize = spectrum.colorspace_srgb()
    let cs: usize = if output_cs != 0 { output_cs } else { srgb }
    let il: usize = mem.load_usize(cs + layout.RGB_COLOR_SPACE_ILLUMINANT)
    var tx: f32 = 0.0
    var ty: f32 = 0.0
    var rfx: usize = 0
    if il != 0 {
        let w_cs: rec.Vec2f = codec.read_vec2f(cs + layout.RGB_COLOR_SPACE_WHITE)
        let tx_cs: f32 = w_cs.x
        let ty_cs: f32 = w_cs.y
        let rfx_cs: usize = cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ
        tx = tx_cs
        ty = ty_cs
        rfx = rfx_cs
    } else {
        tx = 0.31272694 as f32
        ty = 0.3290232 as f32
        rfx = data.wb_srgb_rfx_fb()
    }
    var visit_do_cie: bool = false
    if sid > 0 {
        let nok: i32 = film_compute_named_sensor_xyz_mat(sid, wb_temp, xyz_from_sens)
        if nok == 0 {
            visit_do_cie = true
        }
    } else {
        visit_do_cie = true
    }
    if visit_do_cie {
        if !(wb_temp > 0.0 as f32) {
            let rfx_v: rec.SquareMatrix3 = codec.read_square_matrix3(rfx)
            codec.write_square_matrix3(out_mat, rfx_v)
            return
        }
        let src_xy: rec.Vec2f = film_d_illum_xy(wb_temp)
        let sxyz: rec.Vec3f = film_xy_to_xyz(src_xy.x, src_xy.y)
        let txyz: rec.Vec3f = film_xy_to_xyz(tx, ty)
        let slms: rec.Vec3f = linalg_shims.mat3_mul_vec3(data.wb_lms_from_xyz(), sxyz)
        let tlms: rec.Vec3f = linalg_shims.mat3_mul_vec3(data.wb_lms_from_xyz(), txyz)
        let s0: f32 = slms.x
        let s1: f32 = slms.y
        let s2: f32 = slms.z
        let z0: bool = s0 == 0.0 as f32
        let z1: bool = s1 == 0.0 as f32
        let z2: bool = s2 == 0.0 as f32
        let q0: f32 = tlms.x / s0
        let q1: f32 = tlms.y / s1
        let q2: f32 = tlms.z / s2
        let d0: f32 = if z0 { 1.0 as f32 } else { q0 }
        let d1: f32 = if z1 { 1.0 as f32 } else { q1 }
        let d2: f32 = if z2 { 1.0 as f32 } else { q2 }
        codec.write_f32_array9(diag, rec.zero_f32_array9())
        mem.store_f32(diag, d0)
        mem.store_f32(diag + 16, d1)
        mem.store_f32(diag + 32, d2)
        linalg_shims.mat3_mul(data.wb_xyz_from_lms(), diag, tmp1)
        linalg_shims.mat3_mul(tmp1, data.wb_lms_from_xyz(), xyz_from_sens)
    }
    linalg_shims.mat3_mul(rfx, xyz_from_sens, out_mat)
}

pub fn film_free(film: usize) {
    let aux_p: usize = film + layout.PBRT_FILM_AUX
    let aux: usize = mem.load_usize(aux_p)
    ffi.lml_free(aux)
    mem.store_usize(aux_p, 0)
    let f9: usize = film + layout.PBRT_FILM_PIXELS
    let f10: usize = film + layout.PBRT_FILM_SPLATS
    let pix: usize = mem.load_usize(f9)
    let spl: usize = mem.load_usize(f10)
    ffi.lml_free(pix)
    ffi.lml_free(spl)
    mem.store_usize(f9, 0)
    mem.store_usize(f10, 0)
}

pub fn film_alloc_splats(film: usize) {
    let f10: usize = film + layout.PBRT_FILM_SPLATS
    let cur: usize = mem.load_usize(f10)
    if cur != 0 {
        return
    }
    let w: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let h: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let wb: bool = w <= 0
    if wb || (h <= 0) {
        return
    }
    let npix: i64 = w as i64 * h as i64
    if npix > 268435456 {
        return
    }
    let buf: usize = ffi.lml_alloc_zero_with_hugepage_hint(npix * 24)
    mem.store_usize(f10, buf)
}

// Convert SampledSpectrum L -> linear sRGB using pbrt-v4 PixelSensor convention
// Convert SampledSpectrum L -> raw Sensor RGB using Film's PixelSensor (CIE XYZ for default cie1931)
pub fn film_spectrum_to_sensor_rgb(film: usize, L: rec.F32x4, swl: rec.SampledWavelengths) -> rec.Vec3f {
    let lut: usize = film_sensor_lut(film)
    let rgb: rec.Vec3f = spectrum.swl_to_lut4(lut, L, swl)
    return rgb
}

// Legacy helper: convert SampledSpectrum L -> linear sRGB (for standalone callers)
fn spectrum_to_sensor_rgb(L: rec.F32x4, swl: rec.SampledWavelengths) -> rec.Vec3f {
    let xyz: rec.Vec3f = spectrum.swl_to_xyz_unscaled(L, swl)
    let cs: usize = spectrum.colorspace_srgb()
    let rgb: rec.Vec3f = linalg_shims.mat3_mul_vec3(cs + layout.RGB_COLOR_SPACE_RGB_FROM_XYZ, xyz)
    return rgb
}

pub fn film_accum_sample(acc: rec.F64x4, sensor_lut: usize, L: rec.F32x4, swl: rec.SampledWavelengths, weight: f32, ir: f32, mc: f32) -> rec.F64x4 {
    let w_ok_e: bool = (weight - weight) == 0.0 as f32
    if !w_ok_e {
        return acc
    }
    let lz: rec.Flagx4 = vec.oeq_f32x4_to_flagx4(L, rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 })
    if vec.pack_flagx4(lz) == 15 {
        let wa: rec.F64x4 = vec.with_f64x4_3(rec.F64x4 { x: 0.0, y: 0.0, z: 0.0, w: 0.0 }, weight as f64)
        return vec.fadd_f64x4(acc, wa)
    }
    let rgb: rec.Vec3f = spectrum.swl_to_lut4(sensor_lut, L, swl)
    let r0: f32 = rgb.x * ir
    let g0: f32 = rgb.y * ir
    let b0: f32 = rgb.z * ir
    let sr: f32 = r0 - r0
    let sg: f32 = g0 - g0
    let sb: f32 = b0 - b0
    let ok_r: bool = sr == 0.0 as f32
    let ok_g: bool = sg == 0.0 as f32
    let ok_b: bool = sb == 0.0 as f32
    let ok_e: bool = (ok_r && ok_g) && ok_b
    if !ok_e {
        return acc
    }
    let gb_max: f32 = if g0 > b0 { g0 } else { b0 }
    let m: f32 = if r0 > gb_max { r0 } else { gb_max }
    let gt_mc: bool = m > mc
    let need_sc_e: bool = gt_mc && (m > 0.0 as f32)
    var r: f32 = 0.0
    var g: f32 = 0.0
    var b: f32 = 0.0
    if need_sc_e {
        let sc: f32 = mc / m
        let r_sc: f32 = r0 * sc
        let g_sc: f32 = g0 * sc
        let b_sc: f32 = b0 * sc
        r = r_sc
        g = g_sc
        b = b_sc
    } else {
        r = r0
        g = g0
        b = b0
    }
    let v0: rec.F32x4 = rec.F32x4 { x: r, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F32x4 = vec.with_f32x4_1(v0, g)
    let v2: rec.F32x4 = vec.with_f32x4_2(v1, b)
    let v3: rec.F32x4 = vec.with_f32x4_3(v2, 1.0 as f32)
    let wv0: rec.F32x4 = rec.F32x4 { x: weight, y: 0.0, z: 0.0, w: 0.0 }
    let wvec: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(wv0, rec.zero_f32x4())
    return vec.fadd_f64x4(acc, vec.fpext_f32x4_to_f64x4(vec.fmul_f32x4(wvec, v3)))
}

// Add one radiance sample to pixel (px, py); thread-safe when tiles do not overlap.
pub fn film_add_sample(film: usize, px: i32, py: i32, L: rec.F32x4, swl: rec.SampledWavelengths, weight: f32) {
    let f7: usize = film + layout.PBRT_FILM_MAX_COMPONENT
    let w: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let h: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let pix_n: bool = pix == 0
    let lt0x: bool = px < 0
    let gewx: bool = px >= w
    let lt0y: bool = py < 0
    let gehy: bool = py >= h
    let ox: bool = lt0x || gewx
    if (ox || (lt0y || gehy)) || pix_n {
        return
    }
    let lut: usize = film_sensor_lut(film)
    let ir_raw: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir: f32 = if ir_raw > 0.0 as f32 { ir_raw } else { 1.0 as f32 }
    let mc: f32 = mem.load_f32(f7)
    let idx: i64 = (py as u32 as i64 * w as u32 as i64) + px as u32 as i64
    let p0: usize = pix + idx as usize * 32
    film_aux.spectral_sample(film, px, py, L, swl, weight)
    let cur: rec.F64x4 = codec.read_f64x4(p0)
    let next: rec.F64x4 = film_accum_sample(cur, lut, L, swl, weight, ir, mc)
    codec.write_f64x4(p0, next)
}

// AtomicDouble::Add: widen each Float contribution, never the rounded sum.
fn film_add_splat_channel(addr: usize, delta: f32) {
    mem.atomic_fetch_add_f64(addr, delta as f64)
}

pub fn film_sensor_xyz_from_rgb(sid: i32, wb_temp: f32, out_mat: usize) -> i32 {
    let r: i32 = film_compute_named_sensor_xyz_mat(sid, wb_temp, out_mat)
    return r
}

// Accumulate filter.Evaluate * sensor RGB. Divide by filter.Integral once at readout.
pub fn film_add_splat_f(film: usize, p: rec.Vec2f, L: rec.F32x4, swl: rec.SampledWavelengths) {
    let f0: usize = film + layout.PBRT_FILM_WIDTH
    let f1: usize = film + layout.PBRT_FILM_HEIGHT
    let f2: usize = film + layout.PBRT_FILM_X0
    let f3: usize = film + layout.PBRT_FILM_Y0
    let f4: usize = film + layout.PBRT_FILM_X1
    let f5: usize = film + layout.PBRT_FILM_Y1
    let f11: usize = film + layout.PBRT_FILM_PIXEL_FILTER
    let spl: usize = mem.load_usize(film + layout.PBRT_FILM_SPLATS)
    let no_s: bool = spl == 0
    if no_s {
        return
    }
    let px: f32 = p.x
    let py: f32 = p.y
    let px_ok0: bool = px >= -1e9 as f32
    let px_ok1: bool = px <= 1e9 as f32
    let py_ok0: bool = py >= -1e9 as f32
    let py_ok1: bool = py <= 1e9 as f32
    let px_ok: bool = px_ok0 && px_ok1
    if !(px_ok && (py_ok0 && py_ok1)) {
        return
    }
    let w: i32 = mem.load_i32(f0)
    let h: i32 = mem.load_i32(f1)
    let x0_r: i32 = mem.load_i32(f2)
    let y0_r: i32 = mem.load_i32(f3)
    let x1_r: i32 = mem.load_i32(f4)
    let y1_r: i32 = mem.load_i32(f5)
    let x0_a: i32 = if no_s { 0 } else { x0_r }
    let x0_c0: i32 = if x0_a < 0 { 0 } else { x0_a }
    let cx0: i32 = if x0_c0 > w { w } else { x0_c0 }
    let x1_c0: i32 = if x1_r < 0 { 0 } else { x1_r }
    let cx1: i32 = if x1_c0 > w { w } else { x1_c0 }
    let y0_c0: i32 = if y0_r < 0 { 0 } else { y0_r }
    let cy0: i32 = if y0_c0 > h { h } else { y0_c0 }
    let y1_c0: i32 = if y1_r < 0 { 0 } else { y1_r }
    let cy1: i32 = if y1_c0 > h { h } else { y1_c0 }
    let rx_r: f32 = mem.load_f32(f11 + layout.PBRT_FILTER_RADIUS_X)
    let ry_r: f32 = mem.load_f32(f11 + layout.PBRT_FILTER_RADIUS_Y)
    let rx_ok: bool = rx_r >= 0.0 as f32
    let ry_ok: bool = ry_r >= 0.0 as f32
    let rx: f32 = if rx_ok { rx_r } else { 0.0 as f32 }
    let ry: f32 = if ry_ok { ry_r } else { 0.0 as f32 }
    let pdx: f32 = px + 0.5 as f32
    let pdy: f32 = py + 0.5 as f32
    let fx0_r: f32 = pdx - rx
    let fx1_r: f32 = pdx + rx
    let fy0_r: f32 = pdy - ry
    let fy1_r: f32 = pdy + ry
    let fx0_f: f32 = ffi.floor_f32(fx0_r)
    let fx1_f: f32 = ffi.floor_f32(fx1_r)
    let fy0_f: f32 = ffi.floor_f32(fy0_r)
    let fy1_f: f32 = ffi.floor_f32(fy1_r)
    let fx0_c: f32 = float_bits.clampf(fx0_f, -1e9 as f32, 1e9 as f32)
    let fx1_c: f32 = float_bits.clampf(fx1_f, -1e9 as f32, 1e9 as f32)
    let fy0_c: f32 = float_bits.clampf(fy0_f, -1e9 as f32, 1e9 as f32)
    let fy1_c: f32 = float_bits.clampf(fy1_f, -1e9 as f32, 1e9 as f32)
    let bx0_i: i32 = fx0_c as i32
    let bx1_i: i32 = fx1_c as i32 + 1
    let by0_i: i32 = fy0_c as i32
    let by1_i: i32 = fy1_c as i32 + 1
    let sx0: i32 = if bx0_i < cx0 { cx0 } else { bx0_i }
    let sx1: i32 = if bx1_i > cx1 { cx1 } else { bx1_i }
    let sy0: i32 = if by0_i < cy0 { cy0 } else { by0_i }
    let sy1: i32 = if by1_i > cy1 { cy1 } else { by1_i }
    let ex: bool = sx0 >= sx1
    if ex || (sy0 >= sy1) {
        return
    }
    let rgb: rec.Vec3f = film_spectrum_to_sensor_rgb(film, L, swl)
    let ir_raw: f32 = mem.load_f32(film + layout.PBRT_FILM_IMAGING_RATIO)
    let ir: f32 = if ir_raw > 0.0 as f32 { ir_raw } else { 1.0 as f32 }
    let r0: f32 = rgb.x * ir
    let g0: f32 = rgb.y * ir
    let b0: f32 = rgb.z * ir
    let sr: f32 = r0 - r0
    let sg: f32 = g0 - g0
    let sb: f32 = b0 - b0
    let ok0: bool = sr == 0.0 as f32
    let ok1: bool = sg == 0.0 as f32
    let ok2: bool = sb == 0.0 as f32
    if !((ok0 && ok1) && ok2) {
        return
    }
    let mc: f32 = mem.load_f32(film + layout.PBRT_FILM_MAX_COMPONENT)
    let gb_max: f32 = ffi.maxnum_f32(g0, b0)
    let m: f32 = ffi.maxnum_f32(r0, gb_max)
    let gt_mc: bool = m > mc
    var r_c: f32 = 0.0
    var g_c: f32 = 0.0
    var b_c: f32 = 0.0
    if gt_mc && (m > 0.0 as f32) {
        let sc: f32 = mc / m
        let r_sc: f32 = r0 * sc
        let g_sc: f32 = g0 * sc
        let b_sc: f32 = b0 * sc
        r_c = r_sc
        g_c = g_sc
        b_c = b_sc
    } else {
        r_c = r0
        g_c = g0
        b_c = b0
    }
    let w64: i64 = w as u32 as i64
    var iy: i32 = sy0
    while !(iy >= sy1) {
        let dy: f32 = (py - iy as f32) - 0.5 as f32
        let row: i64 = iy as u32 as i64 * w64
        var ix: i32 = sx0
        while !(ix >= sx1) {
            let fp0: rec.Vec2f = rec.Vec2f { x: (px - ix as f32) - 0.5 as f32, y: 0.0 }
            let fp: rec.Vec2f = vec.with_vec2f_1(fp0, dy)
            let wt: f32 = filter_eval(f11, fp)
            if wt < 0.0 as f32 || wt > 0.0 as f32 {
                let dr: f32 = wt * r_c
                let dg: f32 = wt * g_c
                let db: f32 = wt * b_c
                let idx: i64 = row + ix as u32 as i64
                film_aux.spectral_splat(film, idx, L, swl, wt)
                let p0: usize = spl + (idx * 3) as usize * 8
                let p1: usize = p0 + 8
                let p2: usize = p0 + 16
                if dr < 0.0 as f32 || dr > 0.0 as f32 {
                    film_add_splat_channel(p0, dr)
                }
                if dg < 0.0 as f32 || dg > 0.0 as f32 {
                    film_add_splat_channel(p1, dg)
                }
                if db < 0.0 as f32 || db > 0.0 as f32 {
                    film_add_splat_channel(p2, db)
                }
            }
            let ix1: i32 = ix + 1
            ix = ix1
        }
        let iy1: i32 = iy + 1
        iy = iy1
    }
}

fn film_add_splat(film: usize, px: i32, py: i32, L: rec.F32x4, swl: rec.SampledWavelengths) {
    let cx: f32 = px as f32 + 0.5 as f32
    let cy: f32 = py as f32 + 0.5 as f32
    let p0: rec.Vec2f = rec.Vec2f { x: cx, y: 0.0 }
    let p: rec.Vec2f = vec.with_vec2f_1(p0, cy)
    film_add_splat_f(film, p, L, swl)
}

// Direct contiguous row conversion kernel for pbrt_film_to_image (serial or lml_parallel_for)
pub fn film_output_matrix(film: usize, wb_mat: usize) {
    let flags = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
    let sid = (flags as u32 >> 4 as u32) as i32 & 31
    let wb_t: f32 = mem.load_f32(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_WHITE_BALANCE)
    let output_cs: usize = mem.load_usize(film + layout.PBRT_FILM_OPTIONS + layout.FILM_OPTIONS_COLOR_SPACE)
    film_compute_out_rgb_from_sensor(sid, wb_t, output_cs, wb_mat)
}

fn film_to_img_rows(pix: usize, spl: usize, out_pix: usize, wb_mat: usize, fw64: i64, cw64: i64, x0: i32, y0: i32, x1: i32, integral: f32, splat_scale: f32, oy_lo: i64, oy_hi: i64) {
    if oy_lo >= oy_hi {
        return
    }
    let y0_64: i64 = y0 as u32 as i64
    let x0_64: i64 = x0 as u32 as i64
    let has_spl: bool = spl != 0
    let scale: f64 = splat_scale as f64
    let denom: f64 = integral as f64
    var oy: i64 = oy_lo
    while !(oy >= oy_hi) {
        let in_row: i64 = (y0_64 + oy) * fw64
        let out_row_f: i64 = (oy * cw64) * 3
        var ox: i64 = 0
        while !(ox >= cw64) {
            let idx: i64 = in_row + (x0_64 + ox)
            let sums: rec.F64x4 = codec.read_f64x4(pix + idx as usize * 32)
            let v4: rec.F32x4 = vec.fptrunc_f64x4_to_f32x4(sums)
            let sw: f32 = v4.w
            let weight: f32 = if (sw < 0.0 as f32 || sw > 0.0 as f32) { sw } else { 1.0 as f32 }
            let r1: f32 = v4.x / weight
            let g1: f32 = v4.y / weight
            let b1: f32 = v4.z / weight
            var rf0: f32 = 0.0
            var gf0: f32 = 0.0
            var bf0: f32 = 0.0
            if has_spl {
                let sp0: usize = spl + (idx * 3) as usize * 8
                let vr: f64 = mem.load_f64(sp0)
                let r_norm: f64 = (scale * vr) / denom
                let r2: f32 = (r1 as f64 + r_norm) as f32
                let vg: f64 = mem.load_f64(sp0 + 8)
                let g_norm: f64 = (scale * vg) / denom
                let g2: f32 = (g1 as f64 + g_norm) as f32
                let vb: f64 = mem.load_f64(sp0 + 16)
                let b_norm: f64 = (scale * vb) / denom
                let b2: f32 = (b1 as f64 + b_norm) as f32
                rf0 = r2
                gf0 = g2
                bf0 = b2
            } else {
                rf0 = r1
                gf0 = g1
                bf0 = b1
            }
            let v_in: rec.Vec3f = linalg_shims.vec3_make(rf0, gf0, bf0)
            let v_wb = if wb_mat == 0 { v_in } else { linalg_shims.mat3_mul_vec3(wb_mat, v_in) }
            let dp0: usize = out_pix + (out_row_f + (ox * 3)) as usize * 4
            mem.store_f32(dp0, v_wb.x)
            mem.store_f32(dp0 + 4, v_wb.y)
            mem.store_f32(dp0 + 8, v_wb.z)
            let ox_n: i64 = ox + 1
            ox = ox_n
        }
        let oy_n: i64 = oy + 1
        oy = oy_n
    }
}

fn film_to_img_worker(oy0: i64, oy1: i64, tid: i32, ctx: usize) {
    let pix: usize = mem.load_usize(ctx + layout.FILM_TO_IMG_CTX_PIXELS)
    let spl: usize = mem.load_usize(ctx + layout.FILM_TO_IMG_CTX_SPLATS)
    let out_pix: usize = mem.load_usize(ctx + layout.FILM_TO_IMG_CTX_OUTPUT)
    let wb_mat: usize = mem.load_usize(ctx + layout.FILM_TO_IMG_CTX_WHITE_BALANCE)
    let fw64: i64 = mem.load_i64(ctx + layout.FILM_TO_IMG_CTX_FULL_WIDTH)
    let cw64: i64 = mem.load_i64(ctx + layout.FILM_TO_IMG_CTX_CROP_WIDTH)
    let x0: i32 = mem.load_i32(ctx + layout.FILM_TO_IMG_CTX_X0)
    let y0: i32 = mem.load_i32(ctx + layout.FILM_TO_IMG_CTX_Y0)
    let x1: i32 = mem.load_i32(ctx + layout.FILM_TO_IMG_CTX_X1)
    let integral: f32 = mem.load_f32(ctx + layout.FILM_TO_IMG_CTX_INTEGRAL)
    let splat_scale: f32 = mem.load_f32(ctx + layout.FILM_TO_IMG_CTX_SPLAT_SCALE)
    film_to_img_rows(pix, spl, out_pix, wb_mat, fw64, cw64, x0, y0, x1, integral, splat_scale, oy0, oy1)
}

// Convert Film into 3-channel Float linear PbrtImage (cropped to pixelBounds [x0,x1)x[y0,y1))
pub fn film_to_image(film: usize, splat_scale: f32, out_img: usize) -> i32 {
    let wb_mat: usize = mem.stack(layout.SQUARE_MATRIX3_SIZE, 4)
    let ctx: usize = mem.stack(layout.FILM_TO_IMG_CTX_SIZE, 8)
    let full_w: i32 = mem.load_i32(film + layout.PBRT_FILM_WIDTH)
    let full_h: i32 = mem.load_i32(film + layout.PBRT_FILM_HEIGHT)
    let x0_r: i32 = mem.load_i32(film + layout.PBRT_FILM_X0)
    let y0_r: i32 = mem.load_i32(film + layout.PBRT_FILM_Y0)
    let x1_r: i32 = mem.load_i32(film + layout.PBRT_FILM_X1)
    let y1_r: i32 = mem.load_i32(film + layout.PBRT_FILM_Y1)
    let f8_v: i32 = mem.load_i32(film + layout.PBRT_FILM_FLAGS)
    let pix: usize = mem.load_usize(film + layout.PBRT_FILM_PIXELS)
    let raw_splats: usize = mem.load_usize(film + layout.PBRT_FILM_SPLATS)
    let fw_b: bool = full_w <= 0
    let fh_b: bool = full_h <= 0
    let pix_n: bool = pix == 0
    if (fw_b || fh_b) || pix_n {
        return 0
    }
    let x0_a: i32 = if x0_r < 0 { 0 } else { x0_r }
    let x0: i32 = if x0_a > full_w { full_w } else { x0_a }
    let x1_a: i32 = if x1_r < 0 { 0 } else { x1_r }
    let x1: i32 = if x1_a > full_w { full_w } else { x1_a }
    let y0_a: i32 = if y0_r < 0 { 0 } else { y0_r }
    let y0: i32 = if y0_a > full_h { full_h } else { y0_a }
    let y1_a: i32 = if y1_r < 0 { 0 } else { y1_r }
    let y1: i32 = if y1_a > full_h { full_h } else { y1_a }
    let cw: i32 = x1 - x0
    let ch: i32 = y1 - y0
    let cw_b: bool = cw <= 0
    if cw_b || (ch <= 0) {
        return 0
    }
    let ok_value: i32 = ffi.lml_img_init(out_img, cw, ch, 3, 2, 0)
    if ok_value == 0 {
        return 0
    }
    let out_pix: usize = mem.load_usize(out_img + layout.PBRT_IMAGE_PIXELS)
    if out_pix == 0 {
        return 0
    }
    // SPPM converts every contribution before adding it to the film.
    let output_transform: usize = if (f8_v & 2048) == 0 { wb_mat } else { 0 }
    if output_transform != 0 {
        film_output_matrix(film, wb_mat)
    }
    var integral: f32 = 0.0
    var spl: usize = 0
    if raw_splats != 0 {
        let fint: f32 = filter_integral(film + layout.PBRT_FILM_PIXEL_FILTER)
        let filtered: usize = if fint > 0.0 as f32 { raw_splats } else { 0 }
        integral = fint
        spl = filtered
    } else {
        integral = 1.0 as f32
        spl = 0
    }
    let fw64: i64 = full_w as u32 as i64
    let cw64: i64 = cw as u32 as i64
    let ch64: i64 = ch as u32 as i64
    let big: bool = (cw64 * ch64) >= 16384
    let ch_gt1: bool = ch > 1
    let nt: i32 = ffi.lml_parallel_num_threads()
    let has_mt: bool = nt > 1
    if !((big && ch_gt1) && has_mt) {
        film_to_img_rows(pix, spl, out_pix, output_transform, fw64, cw64, x0, y0, x1, integral, splat_scale, 0, ch64)
        return 1
    }
    mem.store_usize(ctx + layout.FILM_TO_IMG_CTX_PIXELS, pix)
    mem.store_usize(ctx + layout.FILM_TO_IMG_CTX_SPLATS, spl)
    mem.store_usize(ctx + layout.FILM_TO_IMG_CTX_OUTPUT, out_pix)
    mem.store_usize(ctx + layout.FILM_TO_IMG_CTX_WHITE_BALANCE, output_transform)
    mem.store_i64(ctx + layout.FILM_TO_IMG_CTX_FULL_WIDTH, fw64)
    mem.store_i64(ctx + layout.FILM_TO_IMG_CTX_CROP_WIDTH, cw64)
    mem.store_i32(ctx + layout.FILM_TO_IMG_CTX_X0, x0)
    mem.store_i32(ctx + layout.FILM_TO_IMG_CTX_Y0, y0)
    mem.store_i32(ctx + layout.FILM_TO_IMG_CTX_X1, x1)
    mem.store_f32(ctx + layout.FILM_TO_IMG_CTX_INTEGRAL, integral)
    mem.store_f32(ctx + layout.FILM_TO_IMG_CTX_SPLAT_SCALE, splat_scale)
    let chunk0: i64 = (4096 as u64 / cw64 as u64) as i64
    let chunk: i64 = if chunk0 == 0 { 1 } else { chunk0 }
    ffi.lml_parallel_for(0, ch64, chunk, mem.function(film_to_img_worker), ctx)
    return 1
}

pub fn camera_init(cam: usize, kind: i32, render_from_cam: usize, fov_deg: f32, res_x: i32, res_y: i32, lens_r: f32, focal_d: f32, shutter0: f32, shutter1: f32, med_id: i32, has_sw: i32, sw0: f32, sw1: f32, sw2: f32, sw3: f32) {
    let f4: usize = cam + layout.PBRT_CAMERA_SCREEN_X0
    let f5: usize = cam + layout.PBRT_CAMERA_SCREEN_X1
    let f6: usize = cam + layout.PBRT_CAMERA_SCREEN_Y0
    let f7: usize = cam + layout.PBRT_CAMERA_SCREEN_Y1
    let f8: usize = cam + layout.PBRT_CAMERA_LENS_RADIUS
    let f9: usize = cam + layout.PBRT_CAMERA_FOCAL_DISTANCE
    let f10: usize = cam + layout.PBRT_CAMERA_SHUTTER_OPEN
    let f11: usize = cam + layout.PBRT_CAMERA_SHUTTER_CLOSE
    let f12: usize = cam + layout.PBRT_CAMERA_RES_X
    let f13: usize = cam + layout.PBRT_CAMERA_RES_Y
    let f14: usize = cam + layout.PBRT_CAMERA_MEDIUM_ID
    mem.store_i32(cam + layout.PBRT_CAMERA_KIND, kind)
    mem.store_i32(cam + layout.PBRT_CAMERA_HAS_SCREEN_WINDOW, has_sw)
    mem.store_usize(cam + layout.PBRT_CAMERA_MOTION, 0)
    codec.write_vec3f(cam + layout.PBRT_CAMERA_RENDER_ORIGIN, rec.zero_vec3f())
    let xf: rec.Transform = codec.read_transform(render_from_cam)
    codec.write_transform(cam + layout.PBRT_CAMERA_RENDER_FROM_CAMERA, xf)
    mem.store_f32(cam + layout.PBRT_CAMERA_FOV, fov_deg)
    let th: f32 = ffi.lml_tanf(fov_deg * 0.008726646 as f32)
    mem.store_f32(cam + layout.PBRT_CAMERA_TAN_HALF_FOV, th)
    var sx0: f32 = 0.0
    var sx1: f32 = 0.0
    var sy0: f32 = 0.0
    var sy1: f32 = 0.0
    if has_sw != 0 {
        sx0 = sw0
        sx1 = sw1
        sy0 = sw2
        sy1 = sw3
    } else {
        let rx_p: bool = res_x > 0
        let ry_p: bool = res_y > 0
        let rxc: i32 = if rx_p { res_x } else { 1 }
        let ryc: i32 = if ry_p { res_y } else { 1 }
        let asp: f32 = rxc as f32 / ryc as f32
        let gt1: bool = asp > 1.0 as f32
        let n_asp: f32 = -asp
        let inv_a: f32 = 1.0 as f32 / asp
        let n_ia: f32 = -inv_a
        let ax0: f32 = if gt1 { n_asp } else { -1.0 as f32 }
        let ax1: f32 = if gt1 { asp } else { 1.0 as f32 }
        let ay0: f32 = if gt1 { -1.0 as f32 } else { n_ia }
        let ay1: f32 = if gt1 { 1.0 as f32 } else { inv_a }
        sx0 = ax0
        sx1 = ax1
        sy0 = ay0
        sy1 = ay1
    }
    mem.store_f32(f4, sx0)
    mem.store_f32(f5, sx1)
    mem.store_f32(f6, sy0)
    mem.store_f32(f7, sy1)
    mem.store_f32(f8, lens_r)
    mem.store_f32(f9, focal_d)
    mem.store_f32(f10, shutter0)
    mem.store_f32(f11, shutter1)
    mem.store_i32(f12, res_x)
    mem.store_i32(f13, res_y)
    mem.store_i32(f14, med_id)
}

// axis: 0 = primary, 1 = dxCamera, 2 = dyCamera. Only the nonzero
// coordinate of each camera-space offset needs to be evaluated.
pub fn perspective_raster_point(th: f32, sx0: f32, sx1: f32, sy0: f32, sy1: f32, rxf: f32, ryf: f32, px: f32, py: f32, axis: i32) -> rec.Vec3f {
    let far_near: f32 = 1000.0 as f32 - 0.01 as f32
    let det: f32 = (1000.0 as f32 * 0.01 as f32) / far_near
    let invdet: f32 = 1.0 as f32 / det
    let diag: f32 = invdet * det
    let w: f32 = invdet * (1000.0 as f32 / far_near)
    let scale: f32 = diag * (1.0 as f32 / (1.0 as f32 / th))
    let rxs: f32 = 1.0 as f32 / rxf
    let rys: f32 = -1.0 as f32 / ryf
    let dx_s: f32 = sx1 - sx0
    let dy_s: f32 = sy1 - sy0
    let invx: f32 = 1.0 as f32 / dx_s
    let invy: f32 = 1.0 as f32 / dy_s
    let dx: f32 = 1.0 as f32 / invx
    let dy: f32 = 1.0 as f32 / invy
    let sx: f32 = dx * rxs
    let sy: f32 = dy * rys
    let mx: f32 = scale * sx
    let my: f32 = scale * sy
    let tx: f32 = scale * sx0
    let ty: f32 = scale * sy1
    let xp: f32 = mx * px
    let yp: f32 = my * py
    let cx: f32 = xp + tx
    let cy: f32 = yp + ty
    let x0: f32 = cx / w
    let y0: f32 = cy / w
    let zz: f32 = diag / w
    var xx: f32 = 0.0
    var yy: f32 = 0.0
    match axis {
        1 => {
            let x1: f32 = (mx + tx) / w
            let xshift: f32 = x0 + (x1 - (tx / w))
            xx = xshift
            yy = y0
        }
        2 => {
            let y1: f32 = (my + ty) / w
            let yshift: f32 = y0 + (y1 - (ty / w))
            xx = x0
            yy = yshift
        }
        _ => {
            xx = x0
            yy = y0
        }
    }
    return linalg_shims.vec3_make(xx, yy, zz)
}

fn perspective_raster_direction(th: f32, sx0: f32, sx1: f32, sy0: f32, sy1: f32, rxf: f32, ryf: f32, px: f32, py: f32, axis: i32) -> rec.Vec3f {
    let p = perspective_raster_point(th, sx0, sx1, sy0, sy1, rxf, ryf, px, py, axis)
    let xx = p.x
    let yy = p.y
    let zz = p.z
    let yy2: f32 = yy * yy
    let xy2: f32 = (xx * xx) + yy2
    let len0: f32 = ffi.sqrt_f32((zz * zz) + xy2)
    let finite: bool = len0 < mem.f32_from_bits(0x7f800000)
    let len_value: f32 = if finite { len0 } else { 1.0 as f32 }
    let vx: f32 = xx / len_value
    let vy: f32 = yy / len_value
    let dir: rec.Vec3f = linalg_shims.vec3_make(vx, vy, zz / len_value)
    let d0: rec.Vec3f = if finite { dir } else { rec.zero_vec3f() }
    return d0
}

// Sampler time is in [0, 1]. Every transform lookup below receives an
// absolute shutter time, never a normalized sampler dimension.
pub fn camera_sample_time(cam: usize, u: f32) -> f32 {
    let open = mem.load_f32(cam + layout.PBRT_CAMERA_SHUTTER_OPEN)
    let close = mem.load_f32(cam + layout.PBRT_CAMERA_SHUTTER_CLOSE)
    return float_bits.lerp(u, open, close)
}

pub fn camera_generate_ray(cam: usize, p_film: rec.Vec2f, u_lens: rec.Vec2f, u_time: f32) -> rec.Ray {
    let r: rec.Ray = camera_ray_at_offset(cam, p_film, u_lens, u_time, 0)
    return r
}

pub fn camera_generate_ray_weighted(cam: usize, p_film: rec.Vec2f, u_lens: rec.Vec2f, u_time: f32, out_weight: usize) -> rec.Ray {
    let r: rec.Ray = camera_ray_at_offset_w(cam, p_film, u_lens, u_time, 0, out_weight, 0)
    return r
}

pub fn camera_generate_ray_pdf(cam: usize, p_film: rec.Vec2f, u_lens: rec.Vec2f, u_time: f32, out_weight: usize, out_pdf_dir: usize) -> rec.Ray {
    mem.store_f32(out_pdf_dir, 0.0)
    return camera_ray_at_offset_w(cam, p_film, u_lens, u_time, 0, out_weight, out_pdf_dir)
}

fn camera_ray_at_offset(cam: usize, p_film: rec.Vec2f, u_lens: rec.Vec2f, u_time: f32, axis: i32) -> rec.Ray {
    let r: rec.Ray = camera_ray_at_offset_w(cam, p_film, u_lens, u_time, axis, 0, 0)
    return r
}

fn camera_ray_at_offset_w(cam: usize, p_film: rec.Vec2f, u_lens: rec.Vec2f, u_time: f32, axis: i32, out_weight: usize, out_pdf_dir: usize) -> rec.Ray {
    let ro_out: usize = mem.stack(layout.VEC3F_SIZE, 16)
    let rd_out: usize = mem.stack(layout.VEC3F_SIZE, 16)
    let unused_limit: usize = mem.stack(4, 8)
    let kind: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_KIND)
    let th: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_TAN_HALF_FOV)
    let sx0: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X0)
    let sx1: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_X1)
    let sy0: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y0)
    let sy1: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_SCREEN_Y1)
    let lens_r: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_LENS_RADIUS)
    let focal_d: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_FOCAL_DISTANCE)
    let rx: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let med_id: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_MEDIUM_ID)
    let px: f32 = p_film.x
    let py: f32 = p_film.y
    let rx_p: bool = rx > 0
    let ry_p: bool = ry > 0
    let rxc: i32 = if rx_p { rx } else { 1 }
    let ryc: i32 = if ry_p { ry } else { 1 }
    let rxf: f32 = rxc as f32
    let ryf: f32 = ryc as f32
    let nx: f32 = px / rxf
    let ny: f32 = py / ryf
    let time: f32 = camera_sample_time(cam, u_time)
    if kind >= 3 {
        let r_real: rec.Ray = realistic_cam.realistic_generate_ray_weighted(cam, kind - 3, p_film, u_lens, time, med_id, out_weight, out_pdf_dir)
        return r_real
    }
    if out_weight != 0 {
        mem.store_f32(out_weight, 1.0 as f32)
    }
    var visit_chk_dof: bool = false
    var ro_c: rec.Vec3f = rec.zero_vec3f()
    var rd_c: rec.Vec3f = rec.zero_vec3f()
    var oc: rec.Vec3f = rec.zero_vec3f()
    var dc: rec.Vec3f = rec.zero_vec3f()
    match kind {
        1 => {
            // Reproduce screenFromRaster's matrix composition and rounding.
            let dx = 1.0 as f32 / (1.0 as f32 / (sx1 - sx0))
            let dy = 1.0 as f32 / (1.0 as f32 / (sy1 - sy0))
            let osx = (dx * (1.0 as f32 / rxf)) * px + sx0
            let osy = (dy * (-1.0 as f32 / ryf)) * py + sy1
            let oo = linalg_shims.vec3_make(osx, osy, 0.0)
            let od: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
            ro_c = oo
            rd_c = od
            visit_chk_dof = true
        }
        2 => {
            let fov_sph: f32 = mem.load_f32(cam + layout.PBRT_CAMERA_FOV)
            var sd: rec.Vec3f = rec.zero_vec3f()
            if fov_sph < 0.0 as f32 {
                let theta: f32 = 3.1415927 as f32 * ny
                let phi: f32 = 6.2831855 as f32 * nx
                let theta_sc_pair: rec.F32F32Result = scattering.sincos(theta)
                let st: f32 = theta_sc_pair.a
                let phi_sc_pair: rec.F32F32Result = scattering.sincos(phi)
                let sdx_r: f32 = st * phi_sc_pair.b
                let sd_r: rec.Vec3f = linalg_shims.vec3_make(sdx_r, theta_sc_pair.b, st * phi_sc_pair.a)
                sd = sd_r
            } else {
                // Reduce whole periods before reflecting across the remaining seam.
                let ux = if nx < -1.0 || nx > 2.0 { nx - 2.0 * ffi.floor_f32(nx / 2.0) } else { nx }
                let uy = if ny < -1.0 || ny > 2.0 { ny - 2.0 * ffi.floor_f32(ny / 2.0) } else { ny }
                let u_lt0: bool = ux < 0.0 as f32
                let nu_a: f32 = -ux
                let ov_a: f32 = 1.0 as f32 - uy
                let u1: f32 = if u_lt0 { nu_a } else { ux }
                let v1: f32 = if u_lt0 { ov_a } else { uy }
                let u_gt1: bool = u1 > 1.0 as f32
                let nu_b: f32 = 2.0 as f32 - u1
                let ov_b: f32 = 1.0 as f32 - v1
                let u2: f32 = if u_gt1 { nu_b } else { u1 }
                let v2: f32 = if u_gt1 { ov_b } else { v1 }
                let v_lt0: bool = v2 < 0.0 as f32
                let nv_c: f32 = -v2
                let u3: f32 = if v_lt0 { 1.0 as f32 - u2 } else { u2 }
                let v3: f32 = if v_lt0 { nv_c } else { v2 }
                let v_gt1: bool = v3 > 1.0 as f32
                let nv_d: f32 = 2.0 as f32 - v3
                let uf: f32 = if v_gt1 { 1.0 as f32 - u3 } else { u3 }
                let vf: f32 = if v_gt1 { nv_d } else { v3 }
                let uv_ea0: rec.Vec2f = rec.Vec2f { x: uf, y: 0.0 }
                let uv_ea: rec.Vec2f = vec.with_vec2f_1(uv_ea0, vf)
                let ea_d: rec.Vec3f = env_map.equal_area_square_to_sphere(uv_ea)
                let sd_a: rec.Vec3f = linalg_shims.vec3_make(ea_d.x, ea_d.z, ea_d.y)
                sd = sd_a
            }
            let so: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
            oc = so
            dc = sd
        }
        _ => {
            let d0: rec.Vec3f = perspective_raster_direction(th, sx0, sx1, sy0, sy1, rxf, ryf, px, py, axis)
            let o0: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 0.0 as f32)
            ro_c = o0
            rd_c = d0
            visit_chk_dof = true
        }
    }
    if visit_chk_dof {
        if lens_r > 0.0 as f32 {
            let dsk: rec.Vec2f = sampling.sample_uniform_disk_concentric(u_lens)
            let lx: f32 = dsk.x * lens_r
            let ly: f32 = dsk.y * lens_r
            let step: rec.Vec3f = linalg_shims.vec3_scale(rd_c, focal_d / rd_c.z)
            let p_foc: rec.Vec3f = linalg_shims.vec3_add(ro_c, step)
            let ro_d: rec.Vec3f = linalg_shims.vec3_make(lx, ly, 0.0 as f32)
            let diff: rec.Vec3f = linalg_shims.vec3_sub(p_foc, ro_d)
            let rd_d: rec.Vec3f = linalg_shims.vec3_normalize(diff)
            oc = ro_d
            dc = rd_d
        } else {
            oc = ro_c
            dc = rd_c
        }
    }
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let f1 = animated.transform_at(cam, time, frame)
    if axis != 0 {
        // Transform::operator()(RayDifferential) offsets only the main
        // ray for roundoff. Auxiliary origins transform as ordinary points.
        let origin = linalg_shims.mat4_apply_point(f1, oc)
        let direction = linalg_shims.mat4_apply_vec(f1, dc)
        return rec.Ray { origin, direction, time, medium: med_id }
    }
    linalg_shims.mat4_apply_ray_tmax(f1 + layout.TRANSFORM_MATRIX, oc, dc, 0.0 as f32, ro_out, rd_out, unused_limit)
    let ow: rec.Vec3f = codec.read_vec3f(ro_out)
    // Keep the transformed ray parameterization, including when scale
    // or shear changes its length. The shutter time does not affect this rule.
    let dw = codec.read_vec3f(rd_out)
    let r0: rec.Ray = rec.Ray { origin: ow, direction: rec.zero_vec3f(), time: 0.0, medium: 0 }
    let r1: rec.Ray = vec.with_ray_1(r0, dw)
    let r2: rec.Ray = vec.with_ray_2(r1, time)
    let r3: rec.Ray = vec.with_ray_3(r2, med_id)
    return r3
}

// Reset ZSobol 64-dim Morton prefix cache (f13 = cachedPrefixKey, f14 = prefixValid).
fn zsobol_reset_prefix_cache(samp: usize) {
    mem.store_i64(samp + layout.PBRT_SAMPLER_ZSOBOL_KEY, -1)
    mem.store_i64(samp + layout.PBRT_SAMPLER_ZSOBOL_VALID, 0)
}

pub fn sampler_init(samp: usize, kind: i32, spp: i32, seed: i32) {
    sampler_init_config(samp, kind, spp, seed, if kind == 2 { 1 } else { 2 }, 0, 0)
}

// ZSobol encodes the sample index in floor(log2(spp)) Morton bits.
// The render loop and the sampler must use the same effective count.
pub fn effective_spp(kind: i32, requested: i32) -> i32 {
    if kind != 0 || requested <= 1 {
        return requested
    }
    return 1 << (31 - ffi.ctlz_i32(requested, true))
}

pub fn sampler_init_config(samp: usize, kind: i32, spp: i32, seed: i32, mode: i32, nx: i32, no_jitter: i32) {
    let spp0: i32 = if spp < 1 { 1 } else { effective_spp(kind, spp) }
    let spp_c: i32 = if spp0 > 1073741824 { 1073741824 } else { spp0 }
    mem.store_i32(samp + layout.PBRT_SAMPLER_KIND, kind)
    mem.store_i32(samp + layout.PBRT_SAMPLER_SPP, spp_c)
    mem.store_i32(samp + layout.PBRT_SAMPLER_SEED, seed)
    let is_one: bool = spp_c <= 1
    let lz: i32 = ffi.ctlz_i32(if is_one { 1 } else { spp_c - 1 }, true)
    let l2: i32 = if is_one { 0 } else { 32 - lz }
    mem.store_i32(samp + layout.PBRT_SAMPLER_PACKED, (l2 | (mode << 6)) | 3072)
    let f10_i: usize = samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG
    let f11_i: usize = samp + layout.PBRT_SAMPLER_SCALE_Y_OR_NO_JITTER
    mem.store_i32(samp + layout.PBRT_SAMPLER_PIXEL_X, -1)
    mem.store_i32(samp + layout.PBRT_SAMPLER_PIXEL_Y, -1)
    mem.store_i32(samp + layout.PBRT_SAMPLER_SAMPLE_INDEX, 0)
    mem.store_i32(f10_i, -1)
    mem.store_i32(f11_i, 0)
    if kind != 6 {
        if kind == 2 {
            mem.store_i32(f10_i, 128)
            mem.store_i32(f11_i, 243)
            sampling.halton_lut_init()
            return
        }
        if kind == 3 {
            sampling.sobol_simd_init()
            return
        }
        if kind != 0 {
            return
        }
        mem.store_i64(samp + layout.PBRT_SAMPLER_INDEX, 0)
        zsobol_reset_prefix_cache(samp)
        return
    }
    var width: i32 = 0
    if nx > 0 {
        width = nx
    } else {
        let root: f32 = ffi.sqrt_f32(spp_c as f32)
        let initial: i32 = root as i32
        var divisor: i32 = initial
        loop {
            let rem: i32 = (spp_c as u32 % divisor as u32) as i32
            let prev: i32 = divisor - 1
            if rem == 0 {
                break
            }
            divisor = prev
        }
        let x: i32 = (spp_c as u32 / divisor as u32) as i32
        width = x
    }
    mem.store_i32(f10_i, width)
    mem.store_i32(f11_i, no_jitter)
}

// Smallest power of base covering min(resolution, MaxHaltonResolution).
fn halton_scale(size: i32, base: i32) -> i32 {
    var scale: i32 = 1
    loop {
        let small: bool = scale < size
        let grow: bool = small && (scale as u32 < 128 as u32)
        let next: i32 = scale * base
        if !grow {
            break
        }
        scale = next
    }
    return scale
}

// Reverse exactly log_base(scale) digits, including leading zeros.
fn halton_pixel_digits(p: i32, base: i32, scale: i32) -> i32 {
    let pm: i32 = p & 127
    var pixel: i32 = pm
    var rev: i32 = 0
    var factor: i32 = 1
    while !(factor as u32 >= scale as u32) {
        let q: i32 = (pixel as u32 / base as u32) as i32
        let r: i32 = (pixel as u32 % base as u32) as i32
        let mul: i32 = factor * base
        let next: i32 = (rev * base) + r
        pixel = q
        rev = next
        factor = mul
    }
    return rev
}

// Always use the full film resolution, not tile bounds or a crop.
pub fn sampler_set_resolution(samp: usize, w: i32, h: i32) {
    if samp == 0 {
        return
    }
    let m0: i32 = if w > h { w } else { h }
    let le1: bool = m0 <= 1
    let lz: i32 = ffi.ctlz_i32(if le1 { 1 } else { m0 - 1 }, true)
    let d1: i32 = if le1 { 0 } else { 32 - lz }
    let rd: i32 = if d1 > 26 { 26 } else { d1 }
    let f3: usize = samp + layout.PBRT_SAMPLER_PACKED
    let old: i32 = mem.load_i32(f3)
    let l2: i32 = old & 255
    mem.store_i32(f3, l2 | (rd << 8))
    let kind: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_KIND)
    if kind == 0 {
        zsobol_reset_prefix_cache(samp)
        return
    }
    if kind != 2 {
        return
    }
    let sx: i32 = halton_scale(w, 2)
    let sy: i32 = halton_scale(h, 3)
    mem.store_i32(samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG, sx)
    mem.store_i32(samp + layout.PBRT_SAMPLER_SCALE_Y_OR_NO_JITTER, sy)
    mem.store_i32(samp + layout.PBRT_SAMPLER_PIXEL_X, -1)
}

pub fn sampler_start_pixel(samp: usize, px: i32, py: i32, sample_idx: i32, dim: i32) {
    let pixel_seed: usize = mem.stack(12, 8)
    let f2: usize = samp + layout.PBRT_SAMPLER_SEED
    let f3: usize = samp + layout.PBRT_SAMPLER_PACKED
    let f4: usize = samp + layout.PBRT_SAMPLER_INDEX
    let f5: usize = samp + layout.PBRT_SAMPLER_DIMENSION
    let f6: usize = samp + layout.PBRT_SAMPLER_PIXEL_X
    let f7: usize = samp + layout.PBRT_SAMPLER_PIXEL_Y
    let f8: usize = samp + layout.PBRT_SAMPLER_SAMPLE_INDEX
    let f9: usize = samp + layout.PBRT_SAMPLER_RNG
    let kind: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_KIND)
    let old_px: i32 = mem.load_i32(f6)
    let old_py: i32 = mem.load_i32(f7)
    let old_s: i32 = mem.load_i32(f8)
    let eq_px: bool = px == old_px
    let same_px: bool = eq_px && (py == old_py)
    let s64: i64 = sample_idx as u32 as i64
    mem.store_i32(f5, dim)
    mem.store_i32(f6, px)
    mem.store_i32(f7, py)
    mem.store_i32(f8, sample_idx)
    if kind == 0 {
        let l2_raw_z: i32 = mem.load_i32(f3)
        let l2_64_z: i64 = (l2_raw_z & 63) as u32 as i64
        if same_px {
            if sample_idx == old_s {
                return
            }
            let s_mask: i64 = (1 << l2_64_z) - 1
            let old_fits: bool = old_s as u32 as i64 as u64 <= s_mask as u64
            if old_fits && (s64 as u64 <= s_mask as u64) {
                let old_m: i64 = mem.load_i64(f4)
                mem.store_i64(f4, (old_m & (s_mask ^ - 1)) | s64)
                return
            }
        }
        let m0_z: i64 = sampling.encode_morton2(px, py)
        mem.store_i64(f4, (m0_z << l2_64_z) | s64)
        return
    }
    if kind == 2 {
        mem.store_i32(f5, if dim < 2 { 2 } else { dim })
        let sx: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG)
        let sy: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_Y_OR_NO_JITTER)
        let stride: i32 = sx * sy
        let stride64: i64 = stride as u32 as i64
        if same_px && (old_px >= 0) {
            let old_h: i64 = mem.load_i64(f4)
            mem.store_i64(f4, old_h + ((s64 - old_s as u32 as i64) * stride64))
            return
        }
        let d0: i32 = halton_pixel_digits(px, 2, sx)
        let d1: i32 = halton_pixel_digits(py, 3, sy)
        let t0: i32 = d0 * 14337
        let h0_64: i64 = ((t0 + (d1 * 16768)) as u32 % stride as u32) as i32 as u32 as i64
        mem.store_i64(f4, h0_64 + (s64 * stride64))
        return
    }
    if kind == 5 {
        mem.store_i32(f5, if dim < 2 { 2 } else { dim })
        return
    }
    if kind == 3 {
        mem.store_i32(samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG, -1)
        let cfg_sb: i32 = mem.load_i32(f3)
        let index_sb: i64 = sampling.sobol_interval_to_index((cfg_sb as u32 >> 8 as u32) as i32, s64, px, py)
        mem.store_i64(f4, index_sb)
        mem.store_i32(f5, if dim < 2 { 2 } else { dim })
        return
    }
    let indep: bool = kind == 1
    if indep || (kind == 6) {
        let seed_in: i32 = mem.load_i32(f2)
        mem.store_i32(pixel_seed, px)
        mem.store_i32(pixel_seed + 4, py)
        mem.store_i32(pixel_seed + 8, seed_in)
        let seq: i64 = ffi.lml_murmur_hash64a(pixel_seed, 12, 0)
        let offset: i64 = mix_bits_inline(seq)
        ffi.lml_rng_set_sequence(f9, seq, offset)
        let sample_offset: i64 = s64 << 16
        ffi.lml_rng_advance(f9, sample_offset + dim as i64)
        return
    }
    let l2_raw: i32 = mem.load_i32(f3)
    let l2: i32 = l2_raw & 63
    let m0: i64 = sampling.encode_morton2(px, py)
    let morton: i64 = (m0 << l2 as u32 as i64) | s64
    mem.store_i64(f4, morton)
    let seed: i32 = mem.load_i32(f2)
    let h0: i64 = ffi.lml_hash_u64(morton, seed as u32 as i64)
    let h1: i64 = ffi.lml_hash_u64(dim as u32 as i64, h0)
    ffi.lml_rng_set_sequence(f9, h0, h1)
}

// Inline pbrt-v4 MixBits (eliminates cross-TU calls in ZSobol hot path)
fn mix_bits_inline(v0: i64) -> i64 {
    let v2: i64 = (v0 ^ (v0 as u64 >> 31 as u64) as i64) * 9202493588570546565
    let v4: i64 = (v2 ^ (v2 as u64 >> 27 as u64) as i64) * -9089707755183418291
    return v4 ^ (v4 as u64 >> 33 as u64) as i64
}

// Single scalar base-4 digit permutation using native 64-bit imulq (zero AVX2 <4 x i64> mul emulation.)
fn zsobol_perm_digit(higher: i64, dig_shift: i32, dmul: i64) -> i32 {
    let mx: i64 = mix_bits_inline(higher ^ dmul)
    let p: i64 = ((mx as u64 >> 24 as u64) as i64 as u64 % 24 as u64) as i64
    let pb: u8 = mem.load_u8(data.zsobol_perms_packed() + p as usize)
    return (pb as i32 as u32 >> dig_shift as u32) as i32 & 3
}

// 4x unrolled scalar ZSobol base-4 permutation chunk using native imulq (4 independent chains for OoO ILP)
fn zsobol_chunk4(morton: i64, base_sh: i32, dmul: i64) -> i64 {
    let sh64: i64 = base_sh as u32 as i64
    let digs: i64 = (morton as u64 >> sh64 as u64) as i64
    let h3: i64 = (digs as u64 >> 2 as u64) as i64
    let h2: i64 = (digs as u64 >> 4 as u64) as i64
    let h1: i64 = (digs as u64 >> 6 as u64) as i64
    let h0: i64 = (digs as u64 >> 8 as u64) as i64
    let digs32: i32 = digs as i32
    let d0_s: i32 = (digs32 as u32 >> 5 as u32) as i32 & 6
    let d1_s: i32 = (digs32 as u32 >> 3 as u32) as i32 & 6
    let d2_s: i32 = (digs32 as u32 >> 1 as u32) as i32 & 6
    let d3_s: i32 = (digs32 << 1) & 6
    let n0: i32 = zsobol_perm_digit(h0, d0_s, dmul)
    let n1: i32 = zsobol_perm_digit(h1, d1_s, dmul)
    let n2: i32 = zsobol_perm_digit(h2, d2_s, dmul)
    let n3: i32 = zsobol_perm_digit(h3, d3_s, dmul)
    let k0: i32 = n0 << 6
    let k1: i32 = n1 << 4
    let k2: i32 = n2 << 2
    let k01: i32 = k0 | k1
    return (k01 | (k2 | n3)) as u32 as i64 << sh64
}

// Permute `count` base-4 digits of `value` starting at bit 0 (4x unrolled scalar imulq).
fn zsobol_permute_base4(value: i64, count: i32, dmul: i64) -> i64 {
    var done: i32 = 0
    var sh: i32 = 0
    var res: i64 = 0
    var r_done: i32 = 0
    var r_sh: i32 = 0
    var r_res: i64 = 0
    loop {
        if !((done + 4) <= count) {
            r_done = done
            r_sh = sh
            r_res = res
            break
        }
        let c4: i64 = zsobol_chunk4(value, sh, dmul)
        let res_next: i64 = res | c4
        let sh_next: i32 = sh + 8
        let done_next: i32 = done + 4
        done = done_next
        sh = sh_next
        res = res_next
    }
    while r_done < count {
        let r_sh64: i64 = r_sh as u32 as i64
        let r_digs: i64 = (value as u64 >> r_sh64 as u64) as i64
        let r_higher: i64 = (r_digs as u64 >> 2 as u64) as i64
        let r_n: i32 = zsobol_perm_digit(r_higher, (r_digs as i32 << 1) & 6, dmul)
        let r_res1: i64 = r_res | (r_n as u32 as i64 << r_sh64)
        let r_sh1: i32 = r_sh + 2
        let r_done1: i32 = r_done + 1
        r_done = r_done1
        r_sh = r_sh1
        r_res = r_res1
    }
    return r_res
}

// Fast ZSobolSampler::GetSampleIndex() with 64-dim per-pixel Morton prefix cache.
fn zsobol_get_sample_index(samp: usize, dim: i32) -> i64 {
    let f3_val: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_PACKED)
    let morton: i64 = mem.load_i64(samp + layout.PBRT_SAMPLER_INDEX)
    let bits: i32 = f3_val & 63
    let res_d0: i32 = (f3_val as u32 >> 8 as u32) as i32 & 255
    let pix_digits: i32 = if res_d0 as u32 > 16 as u32 { 16 } else { res_d0 }
    let dmul: i64 = (dim * 1431655765) as u32 as i64
    let bits64: i64 = bits as u32 as i64
    let key: i64 = (morton as u64 >> bits64 as u64) as i64
    let dim_ok: bool = dim as u32 < 64 as u32
    var prefix: i64 = 0
    if dim_ok && (bits as u32 > 0 as u32) {
        let f13: usize = samp + layout.PBRT_SAMPLER_ZSOBOL_KEY
        let f14: usize = samp + layout.PBRT_SAMPLER_ZSOBOL_VALID
        let ckey: i64 = mem.load_i64(f13)
        var vmask: i64 = 0
        if key == ckey {
            let vmask_ld: i64 = mem.load_i64(f14)
            vmask = vmask_ld
        } else {
            mem.store_i64(f13, key)
            mem.store_i64(f14, 0)
            vmask = 0
        }
        let dim64: i64 = dim as u32 as i64
        let bit: i64 = 1 << dim64
        let is_hit: bool = (vmask & bit) != 0
        let slot: usize = samp + layout.PBRT_SAMPLER_ZSOBOL_PREFIX + dim64 as usize * 8
        if is_hit {
            let pfx_hit: i64 = mem.load_i64(slot)
            prefix = pfx_hit
        } else {
            let pfx_new: i64 = zsobol_permute_base4(key, pix_digits, dmul)
            mem.store_i64(slot, pfx_new)
            mem.store_i64(f14, vmask | bit)
            prefix = pfx_new
        }
    } else {
        let pfx_raw: i64 = zsobol_permute_base4(key, pix_digits, dmul)
        prefix = pfx_raw
    }
    let odd: i32 = bits & 1
    let odd64: i64 = odd as u32 as i64
    let half_bits: i32 = (bits as u32 >> 1 as u32) as i32
    let lo_p0: i64 = zsobol_permute_base4((morton as u64 >> odd64 as u64) as i64, half_bits, dmul)
    let lo_p: i64 = lo_p0 << odd64
    let idx0: i64 = (prefix << bits64) | lo_p
    if odd == 0 {
        return idx0
    }
    let mx_o: i64 = mix_bits_inline((morton as u64 >> 1 as u64) as i64 ^ dmul)
    return idx0 | ((morton ^ mx_o) & 1)
}

// Hash(dimension, seed) packs two int32 arguments in order. The seed is
// the second word of the key, not the hash function's initial value.
fn sobol_dim_hash(dim: i32, seed: i32) -> i64 {
    let hash: i64 = ffi.lml_hash_u64((seed as u32 as i64 << 32) | dim as u32 as i64, 0)
    return hash
}

fn sampler_randomization(samp: usize) -> i32 {
    let packed: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_PACKED)
    return (packed as u32 >> 6 as u32) as i32 & 3
}

// Stratified and PaddedSobol share Hash(pixel, dimension, seed).
fn pixel_dim_hash(x: i32, y: i32, dimension: i32, seed: i32) -> i64 {
    let key: usize = mem.stack(16, 8)
    mem.store_i32(key, x)
    mem.store_i32(key + 4, y)
    mem.store_i32(key + 8, dimension)
    mem.store_i32(key + 12, seed)
    let hash: i64 = ffi.lml_murmur_hash64a(key, 16, 0)
    return hash
}

fn stratified_delta(samp: usize, rng: usize) -> f32 {
    let v: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_Y_OR_NO_JITTER)
    if v != 0 {
        return 0.5 as f32
    }
    let d: f32 = rng_uniform_f32(rng)
    return d
}

// fills samp->sobol_vals[0..7] for dims [blk_idx*8 .. blk_idx*8+7] in one AVX2 pass.
fn sobol_fill_block(samp: usize, blk_idx: i32) {
    let f10: usize = samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG
    let f12: usize = samp + layout.PBRT_SAMPLER_SOBOL_BLOCK
    let seed: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SEED)
    let s64: i64 = mem.load_i64(samp + layout.PBRT_SAMPLER_INDEX)
    let d0: i32 = blk_idx << 3
    let d1: i32 = d0 | 1
    let d2: i32 = d0 | 2
    let d3: i32 = d0 | 3
    let d4: i32 = d0 | 4
    let d5: i32 = d0 | 5
    let d6: i32 = d0 | 6
    let d7: i32 = d0 | 7
    let hash0: i64 = sobol_dim_hash(d0, seed)
    let hash1: i64 = sobol_dim_hash(d1, seed)
    let hash2: i64 = sobol_dim_hash(d2, seed)
    let hash3: i64 = sobol_dim_hash(d3, seed)
    let hash4: i64 = sobol_dim_hash(d4, seed)
    let hash5: i64 = sobol_dim_hash(d5, seed)
    let hash6: i64 = sobol_dim_hash(d6, seed)
    let hash7: i64 = sobol_dim_hash(d7, seed)
    let sv0: rec.I32x8 = vec.with_i32x8_0(rec.zero_i32x8(), hash0 as i32)
    let sv1: rec.I32x8 = vec.with_i32x8_1(sv0, hash1 as i32)
    let sv2: rec.I32x8 = vec.with_i32x8_2(sv1, hash2 as i32)
    let sv3: rec.I32x8 = vec.with_i32x8_3(sv2, hash3 as i32)
    let sv4: rec.I32x8 = vec.with_i32x8_4(sv3, hash4 as i32)
    let sv5: rec.I32x8 = vec.with_i32x8_5(sv4, hash5 as i32)
    let sv6: rec.I32x8 = vec.with_i32x8_6(sv5, hash6 as i32)
    let sv7: rec.I32x8 = vec.with_i32x8_7(sv6, hash7 as i32)
    let mode: i32 = sampler_randomization(samp)
    let raw: bool = mode == 0
    let fast: bool = mode == 2
    if raw || fast {
        let vals: rec.F32x8 = sampling.sobol_sample_prepared_block8(s64, blk_idx, sv7, fast as i32)
        codec.write_f32x8(f12, vals)
    } else {
        var lane: i32 = 0
        loop {
            let dim: i32 = d0 + lane
            let v: f32 = sampling.sobol_sample_mode(s64, dim, vec.at_i32x8(sv7, lane as i32), mode)
            mem.store_f32(f12 + lane as usize * 4, v)
            let next: i32 = lane + 1
            if next == 8 {
                break
            }
            lane = next
        }
    }
    mem.store_i32(f10, blk_idx)
}

pub fn sampler_get_1d(samp: usize) -> f32 {
    let f1: usize = samp + layout.PBRT_SAMPLER_SPP
    let f2: usize = samp + layout.PBRT_SAMPLER_SEED
    let f4: usize = samp + layout.PBRT_SAMPLER_INDEX
    let f5: usize = samp + layout.PBRT_SAMPLER_DIMENSION
    let f6: usize = samp + layout.PBRT_SAMPLER_PIXEL_X
    let f7: usize = samp + layout.PBRT_SAMPLER_PIXEL_Y
    let f8: usize = samp + layout.PBRT_SAMPLER_SAMPLE_INDEX
    let f9: usize = samp + layout.PBRT_SAMPLER_RNG
    let kind: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_KIND)
    let dim: i32 = mem.load_i32(f5)
    let dim1: i32 = dim + 1
    mem.store_i32(f5, dim1)
    match kind {
        1 => {
            let u_in: f32 = rng_uniform_f32(f9)
            return u_in
        }
        2 => {
            let hidx_h: i64 = mem.load_i64(f4)
            let seed_h: i32 = mem.load_i32(f2)
            let b_h: i32 = if dim as u32 >= 1000 as u32 { 2 } else { dim }
            mem.store_i32(f5, b_h + 1)
            let hm: i32 = sampler_randomization(samp)
            match hm {
                0 => {
                    let hraw: f32 = sampling.radical_inverse_indexed(b_h, hidx_h)
                    return hraw
                }
                3 => {
                    let hmix: i64 = mix_bits_inline((b_h as u32 as i64 << 4) + 1)
                    let howen: f32 = sampling.owen_scrambled_radical_inverse_indexed(b_h, hidx_h, hmix as i32)
                    return howen
                }
                _ => {
                    let u_h: f32 = sampling.halton_scrambled_radical_inverse_preinitialized(b_h, hidx_h, seed_h)
                    return u_h
                }
            }
        }
        3 => {
            let sb_dim: i32 = if dim as u32 >= 1024 as u32 { 2 } else { dim }
            mem.store_i32(f5, sb_dim + 1)
            let sb_blk: i32 = (sb_dim as u32 >> 3 as u32) as i32
            let sb_cur: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG)
            if sb_cur != sb_blk {
                sobol_fill_block(samp, sb_blk)
            }
            let sb_vp: usize = samp + layout.PBRT_SAMPLER_SOBOL_BLOCK + (sb_dim & 7) as u32 as i64 as usize * 4
            let u_s: f32 = mem.load_f32(sb_vp)
            return u_s
        }
        4 => {
            let sidx_p: i32 = mem.load_i32(f8)
            let seed_p: i32 = mem.load_i32(f2)
            let px_p: i32 = mem.load_i32(f6)
            let py_p: i32 = mem.load_i32(f7)
            let h_p: i64 = pixel_dim_hash(px_p, py_p, dim, seed_p)
            let spp_p: i32 = mem.load_i32(f1)
            let idx_p: i32 = ffi.lml_permutation_element(sidx_p, spp_p, h_p as i32)
            let pmode: i32 = sampler_randomization(samp)
            let u_p: f32 = sampling.sobol_sample_mode(idx_p as u32 as i64, 0, (h_p as u64 >> 32 as u64) as i64 as i32, pmode)
            return u_p
        }
        5 => {
            let sidx_m: i32 = mem.load_i32(f8)
            let seed_m: i32 = mem.load_i32(f2)
            let px_m: i32 = mem.load_i32(f6)
            let py_m: i32 = mem.load_i32(f7)
            let spp_m = mem.load_i32(f1)
            let hash = pixel_dim_hash(px_m, py_m, dim, seed_m)
            let stratum = ffi.lml_permutation_element(sidx_m, spp_m, hash as i32)
            return pmj.scalar(stratum, spp_m, px_m, py_m, dim)
        }
        6 => {
            let spp_st0: i32 = mem.load_i32(f1)
            let spp_st: i32 = if spp_st0 > 0 { spp_st0 } else { 1 }
            let sidx_st: i32 = mem.load_i32(f8)
            let seed_st: i32 = mem.load_i32(f2)
            let px_st: i32 = mem.load_i32(f6)
            let py_st: i32 = mem.load_i32(f7)
            let hash_st: i64 = pixel_dim_hash(px_st, py_st, dim, seed_st)
            let stratum: i32 = ffi.lml_permutation_element(sidx_st, spp_st, hash_st as i32)
            let jit: f32 = stratified_delta(samp, f9)
            return (stratum as f32 + jit) / spp_st as f32
        }
        _ => {
            let zmode: i32 = sampler_randomization(samp)
            let seed: i32 = mem.load_i32(f2)
            let sidx_zs: i64 = zsobol_get_sample_index(samp, dim)
            let hash_z: i64 = sobol_dim_hash(dim1, seed)
            let u_zs: f32 = sampling.sobol_sample_mode(sidx_zs, 0, hash_z as i32, zmode)
            return u_zs
        }
    }
}

pub fn sampler_get_2d(samp: usize) -> rec.Vec2f {
    let f1: usize = samp + layout.PBRT_SAMPLER_SPP
    let f2: usize = samp + layout.PBRT_SAMPLER_SEED
    let f5: usize = samp + layout.PBRT_SAMPLER_DIMENSION
    let f6: usize = samp + layout.PBRT_SAMPLER_PIXEL_X
    let f7: usize = samp + layout.PBRT_SAMPLER_PIXEL_Y
    let f8: usize = samp + layout.PBRT_SAMPLER_SAMPLE_INDEX
    let f9: usize = samp + layout.PBRT_SAMPLER_RNG
    let kind: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_KIND)
    if kind == 0 {
        let zmode: i32 = sampler_randomization(samp)
        let dim: i32 = mem.load_i32(f5)
        let dim2: i32 = dim + 2
        mem.store_i32(f5, dim2)
        let seed: i32 = mem.load_i32(f2)
        let sidx_z2: i64 = zsobol_get_sample_index(samp, dim)
        let hb: i64 = sobol_dim_hash(dim2, seed)
        let ux: f32 = sampling.sobol_sample_mode(sidx_z2, 0, hb as i32, zmode)
        let uy: f32 = sampling.sobol_sample_mode(sidx_z2, 1, (hb as u64 >> 32 as u64) as i64 as i32, zmode)
        let r0: rec.Vec2f = rec.Vec2f { x: ux, y: 0.0 }
        let r1: rec.Vec2f = vec.with_vec2f_1(r0, uy)
        return r1
    }
    if kind == 3 {
        let sb2_in: i32 = mem.load_i32(f5)
        let dim_sb2: i32 = if sb2_in as u32 >= 1023 as u32 { 2 } else { sb2_in }
        mem.store_i32(f5, dim_sb2 + 2)
        let sb2_blk0: i32 = (dim_sb2 as u32 >> 3 as u32) as i32
        let sb2_cur: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG)
        if sb2_cur != sb2_blk0 {
            sobol_fill_block(samp, sb2_blk0)
        }
        let sb2_ln0: i32 = dim_sb2 & 7
        let sb2_ln0_64: i64 = sb2_ln0 as u32 as i64
        let ux_sb2: f32 = mem.load_f32(samp + layout.PBRT_SAMPLER_SOBOL_BLOCK + sb2_ln0_64 as usize * 4)
        var uy_sb2: f32 = 0.0
        if sb2_ln0 == 7 {
            sobol_fill_block(samp, sb2_blk0 + 1)
            let uy_sb2_c: f32 = mem.load_f32(samp + layout.PBRT_SAMPLER_SOBOL_BLOCK)
            uy_sb2 = uy_sb2_c
        } else {
            let sb2_yp_s: usize = samp + layout.PBRT_SAMPLER_SOBOL_BLOCK + (sb2_ln0_64 + 1) as usize * 4
            let uy_sb2_s: f32 = mem.load_f32(sb2_yp_s)
            uy_sb2 = uy_sb2_s
        }
        let sb2_r0: rec.Vec2f = rec.Vec2f { x: ux_sb2, y: 0.0 }
        let sb2_r1: rec.Vec2f = vec.with_vec2f_1(sb2_r0, uy_sb2)
        return sb2_r1
    }
    if kind == 5 {
        let dim_m: i32 = mem.load_i32(f5)
        mem.store_i32(f5, dim_m + 2)
        let sidx_m: i32 = mem.load_i32(f8)
        let seed_m: i32 = mem.load_i32(f2)
        let px_m: i32 = mem.load_i32(f6)
        let py_m: i32 = mem.load_i32(f7)
        var index = sidx_m
        if dim_m / 2 >= 5 {
            let hash = pixel_dim_hash(px_m, py_m, dim_m, seed_m)
            index = ffi.lml_permutation_element(sidx_m, mem.load_i32(f1), hash as i32)
        }
        return pmj.pair(index, px_m, py_m, dim_m)
    }
    if kind == 6 {
        let dim_s2: i32 = mem.load_i32(f5)
        mem.store_i32(f5, dim_s2 + 2)
        let spp_s20: i32 = mem.load_i32(f1)
        let spp_s2: i32 = if spp_s20 > 0 { spp_s20 } else { 1 }
        let nx_2d: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG)
        let ny_2d: i32 = (spp_s2 as u32 / nx_2d as u32) as i32
        let sidx_s2: i32 = mem.load_i32(f8)
        let seed_s2: i32 = mem.load_i32(f2)
        let px_s2: i32 = mem.load_i32(f6)
        let py_s2: i32 = mem.load_i32(f7)
        let hash_s2: i64 = pixel_dim_hash(px_s2, py_s2, dim_s2, seed_s2)
        let cell: i32 = ffi.lml_permutation_element(sidx_s2, spp_s2, hash_s2 as i32)
        let sx_i: i32 = (cell as u32 % nx_2d as u32) as i32
        let sy_i: i32 = (cell as u32 / nx_2d as u32) as i32
        let jx: f32 = stratified_delta(samp, f9)
        let jy: f32 = stratified_delta(samp, f9)
        let x_num: f32 = sx_i as f32 + jx
        let y_num: f32 = sy_i as f32 + jy
        let x_st: f32 = x_num / nx_2d as f32
        let y_st: f32 = y_num / ny_2d as f32
        let s2_r0: rec.Vec2f = rec.Vec2f { x: x_st, y: 0.0 }
        let s2_r1: rec.Vec2f = vec.with_vec2f_1(s2_r0, y_st)
        return s2_r1
    }
    if kind != 4 {
        let halton: bool = kind == 2
        let pair_dim: i32 = mem.load_i32(f5)
        let start: i32 = if halton && (pair_dim as u32 >= 999 as u32) { 2 } else { pair_dim }
        mem.store_i32(f5, start)
        let x: f32 = sampler_get_1d(samp)
        let y: f32 = sampler_get_1d(samp)
        let f_r0: rec.Vec2f = rec.Vec2f { x, y: 0.0 }
        let f_r1: rec.Vec2f = vec.with_vec2f_1(f_r0, y)
        return f_r1
    }
    let pdim: i32 = mem.load_i32(f5)
    mem.store_i32(f5, pdim + 2)
    let pspp: i32 = mem.load_i32(f1)
    let pseed: i32 = mem.load_i32(f2)
    let px: i32 = mem.load_i32(f6)
    let py: i32 = mem.load_i32(f7)
    let ps: i32 = mem.load_i32(f8)
    let phash: i64 = pixel_dim_hash(px, py, pdim, pseed)
    let plo: i32 = phash as i32
    let pi: i32 = ffi.lml_permutation_element(ps, pspp, plo)
    let index: i64 = pi as u32 as i64
    let pmode: i32 = sampler_randomization(samp)
    let pu: f32 = sampling.sobol_sample_mode(index, 0, plo, pmode)
    let pv: f32 = sampling.sobol_sample_mode(index, 1, (phash as u64 >> 32 as u64) as i64 as i32, pmode)
    let pair0: rec.Vec2f = rec.Vec2f { x: pu, y: 0.0 }
    let pair1: rec.Vec2f = vec.with_vec2f_1(pair0, pv)
    return pair1
}

fn sobol_pixel_coord(index: i64, dim: i32, scale: f32, pixel: i32) -> f32 {
    let v: f32 = sampling.sobol_sample(index, dim, 0, 0)
    let lo: f32 = ffi.maxnum_f32((v * scale) - pixel as f32, 0.0 as f32)
    let hi: f32 = ffi.minnum_f32(lo, 0.99999994 as f32)
    return hi
}

// PMJ02BN, Halton and Sobol reserve dimensions 0/1 for the unscrambled pixel sample.
pub fn sampler_get_pixel_2d(samp: usize) -> rec.Vec2f {
    let kind: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_KIND)
    if kind == 5 {
        let spp = mem.load_i32(samp + layout.PBRT_SAMPLER_SPP)
        let x = mem.load_i32(samp + layout.PBRT_SAMPLER_PIXEL_X)
        let y = mem.load_i32(samp + layout.PBRT_SAMPLER_PIXEL_Y)
        let index = mem.load_i32(samp + layout.PBRT_SAMPLER_SAMPLE_INDEX)
        return pmj.pixel(spp, x, y, index)
    }
    if kind == 2 {
        let hidx: i64 = mem.load_i64(samp + layout.PBRT_SAMPLER_INDEX)
        let sx: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_X_OR_CACHE_TAG)
        let sy: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_SCALE_Y_OR_NO_JITTER)
        let hx: i64 = (hidx as u64 / sx as u32 as i64 as u64) as i64
        let hy: i64 = (hidx as u64 / sy as u32 as i64 as u64) as i64
        let ux: f32 = sampling.radical_inverse_indexed(0, hx)
        let uy: f32 = sampling.radical_inverse_indexed(1, hy)
        let r0: rec.Vec2f = rec.Vec2f { x: ux, y: 0.0 }
        let r1: rec.Vec2f = vec.with_vec2f_1(r0, uy)
        return r1
    }
    if kind != 3 {
        let r2: rec.Vec2f = sampler_get_2d(samp)
        return r2
    }
    let index: i64 = mem.load_i64(samp + layout.PBRT_SAMPLER_INDEX)
    let cfg: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_PACKED)
    let scale: f32 = (1 << (cfg as u32 >> 8 as u32) as i32) as u32 as f32
    let px: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_PIXEL_X)
    let py: i32 = mem.load_i32(samp + layout.PBRT_SAMPLER_PIXEL_Y)
    let rx: f32 = sobol_pixel_coord(index, 0, scale, px)
    let ry: f32 = sobol_pixel_coord(index, 1, scale, py)
    let s0: rec.Vec2f = rec.Vec2f { x: rx, y: 0.0 }
    let s1: rec.Vec2f = vec.with_vec2f_1(s0, ry)
    return s1
}

pub fn camera_diff_scale(spp: i32) -> f32 {
    let rt: f32 = ffi.sqrt_f32((if spp > 1 { spp } else { 1 }) as f32)
    let inv: f32 = 1.0 as f32 / rt
    let res: f32 = if inv > 0.125 as f32 { inv } else { 0.125 as f32 }
    return res
}

// Precompute camera minimum position/direction differentials matching pbrt-v4 CameraBase::FindMinimumDifferentials
pub fn camera_find_min_diffs(cam: usize, out_md: usize) {
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let mid = camera_sample_time(cam, 0.5)
    let f1_mi = animated.transform_at(cam, mid, frame) + layout.TRANSFORM_INVERSE
    let rx_i: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_X)
    let ry_i: i32 = mem.load_i32(cam + layout.PBRT_CAMERA_RES_Y)
    let rx_ok: bool = rx_i > 0
    let ry_ok: bool = ry_i > 0
    let rxc: i32 = if rx_ok { rx_i } else { 1 }
    let ryc: i32 = if ry_ok { ry_i } else { 1 }
    let rxf: f32 = rxc as f32
    let ryf: f32 = ryc as f32
    let ul0: rec.Vec2f = rec.Vec2f { x: 0.5 as f32, y: 0.0 }
    let ulens: rec.Vec2f = vec.with_vec2f_1(ul0, 0.5 as f32)
    var i: i32 = 0
    var bpx: rec.Vec3f = rec.zero_vec3f()
    var bpy: rec.Vec3f = rec.zero_vec3f()
    var bdx: rec.Vec3f = rec.zero_vec3f()
    var bdy: rec.Vec3f = rec.zero_vec3f()
    var lpx: f32 = mem.f32_from_bits(0x7f800000)
    var lpy: f32 = mem.f32_from_bits(0x7f800000)
    var ldx: f32 = mem.f32_from_bits(0x7f800000)
    var ldy: f32 = mem.f32_from_bits(0x7f800000)
    while !(i >= 512) {
        let t: f32 = i as f32 / 511.0 as f32
        let px: f32 = t * rxf
        let py: f32 = t * ryf
        let pf0: rec.Vec2f = rec.Vec2f { x: px, y: 0.0 }
        let pf: rec.Vec2f = vec.with_vec2f_1(pf0, py)
        let r: rec.Ray = camera_generate_ray(cam, pf, ulens, 0.5 as f32)
        let ro: rec.Vec3f = r.origin
        let rd: rec.Vec3f = r.direction
        let aux: rec.PbrtRayDiff = camera_auxiliary_rays(cam, pf, ulens, 0.5 as f32, ro, rd)
        let rxd: rec.Vec3f = aux.rx_direction
        let ryd: rec.Vec3f = aux.ry_direction
        let lr: f32 = linalg_shims.vec3_len_sq(rd)
        let lx: f32 = linalg_shims.vec3_len_sq(rxd)
        let ly: f32 = linalg_shims.vec3_len_sq(ryd)
        let has_r: bool = lr > 0.0 as f32
        let has_x: bool = lx > 0.0 as f32
        let valid: bool = has_r && (has_x && (ly > 0.0 as f32))
        let dox1: rec.Vec3f = linalg_shims.vec3_sub(aux.rx_origin, ro)
        let dox: rec.Vec3f = linalg_shims.mat4_apply_vec(f1_mi, dox1)
        let doy1: rec.Vec3f = linalg_shims.vec3_sub(aux.ry_origin, ro)
        let doy: rec.Vec3f = linalg_shims.mat4_apply_vec(f1_mi, doy1)
        let rd_n: rec.Vec3f = linalg_shims.vec3_normalize(rd)
        let rxd_n: rec.Vec3f = linalg_shims.vec3_normalize(rxd)
        let ryd_n: rec.Vec3f = linalg_shims.vec3_normalize(ryd)
        let frm: rec.Frame = linalg_shims.frame_from_unit_z(rd_n)
        let zvec: rec.Vec3f = linalg_shims.frame_to_local_unfused(frm, rd_n)
        let dxf_l0: rec.Vec3f = linalg_shims.frame_to_local_unfused(frm, rxd_n)
        let dxf_l: rec.Vec3f = linalg_shims.vec3_normalize(dxf_l0)
        let dxf: rec.Vec3f = linalg_shims.vec3_sub(dxf_l, zvec)
        let dyf_l0: rec.Vec3f = linalg_shims.frame_to_local_unfused(frm, ryd_n)
        let dyf_l: rec.Vec3f = linalg_shims.vec3_normalize(dyf_l0)
        let dyf: rec.Vec3f = linalg_shims.vec3_sub(dyf_l, zvec)
        let qlpx: f32 = linalg_shims.vec3_len(dox)
        let qlpy: f32 = linalg_shims.vec3_len(doy)
        let qldx: f32 = linalg_shims.vec3_len(dxf)
        let qldy: f32 = linalg_shims.vec3_len(dyf)
        let cpx: bool = valid && (qlpx < lpx)
        let cpy: bool = valid && (qlpy < lpy)
        let cdx: bool = valid && (qldx < ldx)
        let cdy: bool = valid && (qldy < ldy)
        let bpx_n: rec.Vec3f = if cpx { dox } else { bpx }
        let bpy_n: rec.Vec3f = if cpy { doy } else { bpy }
        let bdx_n: rec.Vec3f = if cdx { dxf } else { bdx }
        let bdy_n: rec.Vec3f = if cdy { dyf } else { bdy }
        let lpx_n: f32 = if cpx { qlpx } else { lpx }
        let lpy_n: f32 = if cpy { qlpy } else { lpy }
        let ldx_n: f32 = if cdx { qldx } else { ldx }
        let ldy_n: f32 = if cdy { qldy } else { ldy }
        let i1: i32 = i + 1
        i = i1
        bpx = bpx_n
        bpy = bpy_n
        bdx = bdx_n
        bdy = bdy_n
        lpx = lpx_n
        lpy = lpy_n
        ldx = ldx_n
        ldy = ldy_n
    }
    codec.write_vec3f(out_md + layout.PBRT_CAM_MIN_DIFF_DX_POSITION, bpx)
    codec.write_vec3f(out_md + layout.PBRT_CAM_MIN_DIFF_DY_POSITION, bpy)
    codec.write_vec3f(out_md + layout.PBRT_CAM_MIN_DIFF_DX_DIRECTION, bdx)
    codec.write_vec3f(out_md + layout.PBRT_CAM_MIN_DIFF_DY_DIRECTION, bdy)
}

fn clamp_diff_val(vf: f32) -> f32 {
    let abs: f32 = ffi.fabs_f32(vf)
    let fin: bool = abs < mem.f32_from_bits(0x7f800000)
    let v0: f32 = if vf > -1e8 as f32 { vf } else { -1e8 as f32 }
    let v1: f32 = if v0 < 1e8 as f32 { v0 } else { 1e8 as f32 }
    let res: f32 = if fin { v1 } else { 0.0 as f32 }
    return res
}

// Solve 2x2 least-squares normal equations for (dudx, dvdx, dudy, dvdy) matching v4 SurfaceInteraction::ComputeDifferentials
pub fn si_uv_diffs_from_dp(si: usize, dpdx: rec.Vec3f, dpdy: rec.Vec3f) -> rec.F32x4 {
    let dpdu: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDU)
    let dpdv: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_DPDV)
    let ata00: f32 = linalg_shims.vec3_dot(dpdu, dpdu)
    let ata01: f32 = linalg_shims.vec3_dot(dpdu, dpdv)
    let ata11: f32 = linalg_shims.vec3_dot(dpdv, dpdv)
    let det: f32 = float_bits.diff_of_products(ata00, ata11, ata01, ata01)
    let inv_det: f32 = 1.0 as f32 / det
    let abs_inv: f32 = ffi.fabs_f32(inv_det)
    if !(abs_inv < mem.f32_from_bits(0x7f800000)) {
        return rec.F32x4 { x: 0.0 as f32, y: 0.0 as f32, z: 0.0 as f32, w: 0.0 as f32 }
    }
    let atb0x: f32 = linalg_shims.vec3_dot(dpdu, dpdx)
    let atb1x: f32 = linalg_shims.vec3_dot(dpdv, dpdx)
    let dudx_num: f32 = float_bits.diff_of_products(ata11, atb0x, ata01, atb1x)
    let dudx: f32 = clamp_diff_val(dudx_num * inv_det)
    let dvdx_num: f32 = float_bits.diff_of_products(ata00, atb1x, ata01, atb0x)
    let dvdx: f32 = clamp_diff_val(dvdx_num * inv_det)
    let atb0y: f32 = linalg_shims.vec3_dot(dpdu, dpdy)
    let atb1y: f32 = linalg_shims.vec3_dot(dpdv, dpdy)
    let dudy_num: f32 = float_bits.diff_of_products(ata11, atb0y, ata01, atb1y)
    let dudy: f32 = clamp_diff_val(dudy_num * inv_det)
    let dvdy_num: f32 = float_bits.diff_of_products(ata00, atb1y, ata01, atb0y)
    let dvdy: f32 = clamp_diff_val(dvdy_num * inv_det)
    let v0: rec.F32x4 = rec.F32x4 { x: dudx, y: 0.0, z: 0.0, w: 0.0 }
    let v1: rec.F32x4 = vec.with_f32x4_1(v0, dvdx)
    let v2: rec.F32x4 = vec.with_f32x4_2(v1, dudy)
    let v3: rec.F32x4 = vec.with_f32x4_3(v2, dvdy)
    return v3
}

// CameraBase's finite-difference fallback for spherical and realistic
// cameras. Try the other side if the lens clips the first sample.
fn camera_finite_offset(cam: usize, pf: rec.Vec2f, ulens: rec.Vec2f, utime: f32, ro: rec.Vec3f, rd: rec.Vec3f, x_axis: bool) -> rec.Vec3fVec3fResult {
    let px: f32 = pf.x
    let py: f32 = pf.y
    var positive: bool = true
    var eps: f32 = 0.0
    var r: rec.Ray = rec.zero_ray()
    var d: rec.Vec3f = rec.zero_vec3f()
    var exit_attempt: i32 = 0
    loop {
        eps = if positive { 0.05 as f32 } else { -0.05 as f32 }
        let x: f32 = px + eps
        let y: f32 = py + eps
        let sx: rec.Vec2f = vec.with_vec2f_0(pf, x)
        let sy: rec.Vec2f = vec.with_vec2f_1(pf, y)
        let shift: rec.Vec2f = if x_axis { sx } else { sy }
        r = camera_generate_ray(cam, shift, ulens, utime)
        d = r.direction
        let l: f32 = linalg_shims.vec3_len_sq(d)
        if l > 0.0 as f32 {
            exit_attempt = 0
            break
        }
        if positive {
            positive = false
            continue
        }
        exit_attempt = 1
        break
    }
    if exit_attempt != 0 {
        return rec.zero_vec3f_vec3f_result()
    }
    let inv: f32 = 1.0 as f32 / eps
    let do: rec.Vec3f = linalg_shims.vec3_sub(r.origin, ro)
    let dd: rec.Vec3f = linalg_shims.vec3_sub(d, rd)
    let dos: rec.Vec3f = linalg_shims.vec3_scale(do, inv)
    let dds: rec.Vec3f = linalg_shims.vec3_scale(dd, inv)
    let oo: rec.Vec3f = linalg_shims.vec3_add(ro, dos)
    let od: rec.Vec3f = linalg_shims.vec3_add(rd, dds)
    let a: rec.Vec3fVec3fResult = rec.Vec3fVec3fResult { a: oo, b: rec.zero_vec3f() }
    let b: rec.Vec3fVec3fResult = vec.with_vec3f_vec3f_result_1(a, od)
    return b
}

// Unscaled differentials shared by the 512-point minimum search and
// primary camera rays. Projective cameras use full pixel offsets.
fn camera_auxiliary_rays(cam: usize, pf: rec.Vec2f, ulens: rec.Vec2f, utime: f32, ro: rec.Vec3f, rd: rec.Vec3f) -> rec.PbrtRayDiff {
    let kind: i32 = mem.load_i32(cam)
    var rxo: rec.Vec3f = rec.zero_vec3f()
    var ryo: rec.Vec3f = rec.zero_vec3f()
    var rxd: rec.Vec3f = rec.zero_vec3f()
    var ryd: rec.Vec3f = rec.zero_vec3f()
    if kind as u32 < 2 as u32 {
        let ortho: bool = kind == 1
        let pxs: f32 = pf.x + 1.0 as f32
        let pys: f32 = pf.y + 1.0 as f32
        let ox: rec.Vec2f = vec.with_vec2f_0(pf, pxs)
        let oy: rec.Vec2f = vec.with_vec2f_1(pf, pys)
        let pfx: rec.Vec2f = if ortho { ox } else { pf }
        let pfy: rec.Vec2f = if ortho { oy } else { pf }
        let rx: rec.Ray = camera_ray_at_offset(cam, pfx, ulens, utime, 1)
        let ry: rec.Ray = camera_ray_at_offset(cam, pfy, ulens, utime, 2)
        let xo: rec.Vec3f = rx.origin
        let yo: rec.Vec3f = ry.origin
        let xd: rec.Vec3f = rx.direction
        let yd: rec.Vec3f = ry.direction
        rxo = xo
        ryo = yo
        rxd = xd
        ryd = yd
    } else {
        let fx: rec.Vec3fVec3fResult = camera_finite_offset(cam, pf, ulens, utime, ro, rd, true)
        let fy: rec.Vec3fVec3fResult = camera_finite_offset(cam, pf, ulens, utime, ro, rd, false)
        let fxo: rec.Vec3f = fx.a
        let fyo: rec.Vec3f = fy.a
        let fxd: rec.Vec3f = fx.b
        let fyd: rec.Vec3f = fy.b
        rxo = fxo
        ryo = fyo
        rxd = fxd
        ryd = fyd
    }
    let v0: rec.PbrtRayDiff = rec.PbrtRayDiff { rx_origin: rxo, ry_origin: rec.zero_vec3f(), rx_direction: rec.zero_vec3f(), ry_direction: rec.zero_vec3f() }
    let v1: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_1(v0, ryo)
    let v2: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_2(v1, rxd)
    let v3: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_3(v2, ryd)
    return v3
}

// Scale after constructing the full one-pixel auxiliary rays.
pub fn camera_ray_diffs(cam: usize, pfilm: rec.Vec2f, ulens: rec.Vec2f, utime: f32, diff_scale: f32, ro: rec.Vec3f, rd: rec.Vec3f, diff: usize) {
    let aux: rec.PbrtRayDiff = camera_auxiliary_rays(cam, pfilm, ulens, utime, ro, rd)
    let rxo0: rec.Vec3f = aux.rx_origin
    let ryo0: rec.Vec3f = aux.ry_origin
    let rxd0: rec.Vec3f = aux.rx_direction
    let ryd0: rec.Vec3f = aux.ry_direction
    let lx: f32 = linalg_shims.vec3_len_sq(rxd0)
    let ly: f32 = linalg_shims.vec3_len_sq(ryd0)
    let has_x: bool = lx > 0.0 as f32
    if !(has_x && (ly > 0.0 as f32)) {
        codec.write_pbrt_ray_diff(diff, rec.zero_pbrt_ray_diff())
        return
    }
    let dox: rec.Vec3f = linalg_shims.vec3_sub(rxo0, ro)
    let doxs: rec.Vec3f = linalg_shims.vec3_scale(dox, diff_scale)
    let rxo: rec.Vec3f = linalg_shims.vec3_add(ro, doxs)
    let ddx: rec.Vec3f = linalg_shims.vec3_sub(rxd0, rd)
    let ddxs: rec.Vec3f = linalg_shims.vec3_scale(ddx, diff_scale)
    let rxd: rec.Vec3f = linalg_shims.vec3_add(rd, ddxs)
    let doy: rec.Vec3f = linalg_shims.vec3_sub(ryo0, ro)
    let doys: rec.Vec3f = linalg_shims.vec3_scale(doy, diff_scale)
    let ryo: rec.Vec3f = linalg_shims.vec3_add(ro, doys)
    let ddy: rec.Vec3f = linalg_shims.vec3_sub(ryd0, rd)
    let ddys: rec.Vec3f = linalg_shims.vec3_scale(ddy, diff_scale)
    let ryd: rec.Vec3f = linalg_shims.vec3_add(rd, ddys)
    let v0: rec.PbrtRayDiff = rec.PbrtRayDiff { rx_origin: rxo, ry_origin: rec.zero_vec3f(), rx_direction: rec.zero_vec3f(), ry_direction: rec.zero_vec3f() }
    let v1: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_1(v0, ryo)
    let v2: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_2(v1, rxd)
    let v3: rec.PbrtRayDiff = vec.with_pbrt_ray_diff_3(v2, ryd)
    codec.write_pbrt_ray_diff(diff, v3)
}

// Project the auxiliary rays onto the geometric tangent plane. The returned
// UVs drive texture filtering and normal derivatives; p + dp becomes the new
// origin at a specular bounce. A parallel ray needs the camera fallback.
fn texture_diffs(si: usize, dx: rec.Vec3f, dy: rec.Vec3f) -> rec.TextureDiffs {
    let uv: rec.F32x4 = si_uv_diffs_from_dp(si, dx, dy)
    let a: rec.TextureDiffs = rec.TextureDiffs { uv, dpdx: rec.zero_vec3f(), dpdy: rec.zero_vec3f() }
    let b: rec.TextureDiffs = vec.with_texture_diffs_1(a, dx)
    let c: rec.TextureDiffs = vec.with_texture_diffs_2(b, dy)
    return c
}

pub fn project_ray_diffs(si: usize, diff: usize) -> rec.TextureDiffsFlagResult {
    // v4 disables filtering by suppressing both texture and position
    // differentials. Preserve the declared image filter at zero footprint.
    if mem.load_i32(data.disable_tex_filter()) != 0 {
        let p = codec.read_vec3f(si)
        codec.write_vec3f(diff, p)
        codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RY_ORIGIN, p)
        return rec.TextureDiffsFlagResult { value: rec.zero_texture_diffs(), flag: true }
    }
    let r: rec.PbrtRayDiff = codec.read_pbrt_ray_diff(diff)
    let rxo: rec.Vec3f = r.rx_origin
    let ryo: rec.Vec3f = r.ry_origin
    let rxd: rec.Vec3f = r.rx_direction
    let ryd: rec.Vec3f = r.ry_direction
    let p: rec.Vec3f = codec.read_vec3f(si)
    let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let dnx: f32 = linalg_shims.dot_normal(rxd, n)
    let dny: f32 = linalg_shims.dot_normal(ryd, n)
    let okx: bool = dnx < 0.0 as f32 || dnx > 0.0 as f32
    if !(okx && (dny < 0.0 as f32 || dny > 0.0 as f32)) {
        return rec.zero_texture_diffs_flag_result()
    }
    let d: f32 = linalg_shims.dot_normal(p, n)
    let nrxo: f32 = linalg_shims.dot_normal(rxo, n)
    let nryo: f32 = linalg_shims.dot_normal(ryo, n)
    let numx: f32 = d - nrxo
    let numy: f32 = d - nryo
    let tx: f32 = numx / dnx
    let ty: f32 = numy / dny
    let sx: rec.Vec3f = linalg_shims.vec3_scale(rxd, tx)
    let px_h: rec.Vec3f = linalg_shims.vec3_add(rxo, sx)
    let dpdx: rec.Vec3f = linalg_shims.vec3_sub(px_h, p)
    let sy: rec.Vec3f = linalg_shims.vec3_scale(ryd, ty)
    let py_h: rec.Vec3f = linalg_shims.vec3_add(ryo, sy)
    let dpdy: rec.Vec3f = linalg_shims.vec3_sub(py_h, p)
    let foot: rec.TextureDiffs = texture_diffs(si, dpdx, dpdy)
    let ox: rec.Vec3f = linalg_shims.vec3_add(p, dpdx)
    let oy: rec.Vec3f = linalg_shims.vec3_add(p, dpdy)
    codec.write_vec3f(diff, ox)
    codec.write_vec3f(diff + layout.PBRT_RAY_DIFF_RY_ORIGIN, oy)
    let res0: rec.TextureDiffsFlagResult = rec.TextureDiffsFlagResult { value: foot, flag: false }
    let res: rec.TextureDiffsFlagResult = vec.with_texture_diffs_flag_result_1(res0, true)
    return res
}

// Approximate UV and render-space position differentials matching v4 CameraBase::Approximate_dp_dxy
fn si_approx(cam: usize, time: f32, md: usize, diff_scale: f32, si: usize, outputs: usize) -> rec.TextureDiffs {
    if mem.load_i32(data.disable_tex_filter()) != 0 {
        return rec.zero_texture_diffs()
    }
    let frame = mem.stack(layout.TRANSFORM_SIZE, 16)
    let m_wfc = animated.transform_at(cam, time, frame)
    let p: rec.Vec3f = codec.read_vec3f(si)
    let n: rec.Vec3f = codec.read_vec3f(si + layout.SURFACE_INTERACTION_NORMAL)
    let pcam: rec.Vec3f = linalg_shims.mat4_apply_inverse_point(m_wfc + layout.TRANSFORM_INVERSE, p)
    let pl2: f32 = linalg_shims.vec3_len_sq(pcam)
    if !(pl2 > 0.0 as f32) {
        return rec.zero_texture_diffs()
    }
    let pdir: rec.Vec3f = linalg_shims.vec3_normalize(pcam)
    let r0: rec.F32x4 = codec.read_f32x4(m_wfc + layout.SQUARE_MATRIX4_ROWS)
    let r1: rec.F32x4 = codec.read_f32x4(m_wfc + layout.SQUARE_MATRIX4_ROWS + 16)
    let r2: rec.F32x4 = codec.read_f32x4(m_wfc + layout.SQUARE_MATRIX4_ROWS + 32)
    let vx0: rec.F32x4 = rec.F32x4 { x: n.x, y: 0.0, z: 0.0, w: 0.0 }
    let vx: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vx0, rec.zero_f32x4())
    let vy0: rec.F32x4 = rec.F32x4 { x: n.y, y: 0.0, z: 0.0, w: 0.0 }
    let vy: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vy0, rec.zero_f32x4())
    let vz0: rec.F32x4 = rec.F32x4 { x: n.z, y: 0.0, z: 0.0, w: 0.0 }
    let vz: rec.F32x4 = vec.swizzle_f32x4_0_0_0_0(vz0, rec.zero_f32x4())
    let nc0: rec.F32x4 = vec.fmul_f32x4(r0, vx)
    let nc1: rec.F32x4 = vec.fadd_f32x4(nc0, vec.fmul_f32x4(r1, vy))
    let nc2: rec.F32x4 = vec.fadd_f32x4(nc1, vec.fmul_f32x4(r2, vz))
    let ncam: rec.Vec3f = linalg_shims.vec3_make(nc2.x, nc2.y, nc2.z)
    let frm: rec.Frame = linalg_shims.rotate_from_to_rows(pdir, rec.Vec3f { x: 0.0 as f32, y: 0.0 as f32, z: 1.0 as f32 })
    let pdz: rec.Vec3f = linalg_shims.frame_to_local_unfused(frm, pcam)
    let ndz: rec.Vec3f = linalg_shims.frame_to_local_unfused(frm, ncam)
    let d: f32 = ndz.z * pdz.z
    let mpx: rec.Vec3f = codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DX_POSITION)
    let mpy: rec.Vec3f = codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DY_POSITION)
    let mdx: rec.Vec3f = codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DX_DIRECTION)
    let mdy: rec.Vec3f = codec.read_vec3f(md + layout.PBRT_CAM_MIN_DIFF_DY_DIRECTION)
    let zv: rec.Vec3f = linalg_shims.vec3_make(0.0 as f32, 0.0 as f32, 1.0 as f32)
    let xdir: rec.Vec3f = linalg_shims.vec3_add(zv, mdx)
    let ydir: rec.Vec3f = linalg_shims.vec3_add(zv, mdy)
    let dnx: f32 = linalg_shims.dot_normal(xdir, ndz)
    let dny: f32 = linalg_shims.dot_normal(ydir, ndz)
    let adnx: f32 = ffi.fabs_f32(dnx)
    let adny: f32 = ffi.fabs_f32(dny)
    let okx: bool = adnx > 0.0 as f32
    if !(okx && (adny > 0.0 as f32)) {
        return rec.zero_texture_diffs()
    }
    let nmpx: f32 = linalg_shims.dot_normal(mpx, ndz)
    let nmpy: f32 = linalg_shims.dot_normal(mpy, ndz)
    let numx: f32 = d - nmpx
    let numy: f32 = d - nmpy
    let tx: f32 = numx / dnx
    let ty: f32 = numy / dny
    let xs: rec.Vec3f = linalg_shims.vec3_scale(xdir, tx)
    let px_dz: rec.Vec3f = linalg_shims.vec3_add(mpx, xs)
    let dpdx_dz: rec.Vec3f = linalg_shims.vec3_sub(px_dz, pdz)
    let ys: rec.Vec3f = linalg_shims.vec3_scale(ydir, ty)
    let py_dz: rec.Vec3f = linalg_shims.vec3_add(mpy, ys)
    let dpdy_dz: rec.Vec3f = linalg_shims.vec3_sub(py_dz, pdz)
    let dpdx_c: rec.Vec3f = linalg_shims.frame_from_local(frm, dpdx_dz)
    let dpdy_c: rec.Vec3f = linalg_shims.frame_from_local(frm, dpdy_dz)
    let dpdx_w: rec.Vec3f = linalg_shims.mat4_apply_vec(m_wfc, dpdx_c)
    let dpdy_w: rec.Vec3f = linalg_shims.mat4_apply_vec(m_wfc, dpdy_c)
    let dpdx: rec.Vec3f = linalg_shims.vec3_scale(dpdx_w, diff_scale)
    let dpdy: rec.Vec3f = linalg_shims.vec3_scale(dpdy_w, diff_scale)
    if outputs != 0 {
        let origin_x: rec.Vec3f = linalg_shims.vec3_add(p, dpdx)
        let origin_y: rec.Vec3f = linalg_shims.vec3_add(p, dpdy)
        codec.write_vec3f(outputs, origin_x)
        codec.write_vec3f(outputs + layout.VEC3F_SIZE, origin_y)
    }
    let foot: rec.TextureDiffs = texture_diffs(si, dpdx, dpdy)
    return foot
}

pub fn si_texture_diffs_approx(cam: usize, time: f32, md: usize, scale: f32, si: usize) -> rec.TextureDiffs {
    let r: rec.TextureDiffs = si_approx(cam, time, md, scale, si, 0)
    return r
}

pub fn si_position_diffs(cam: usize, time: f32, md: usize, scale: f32, si: usize, origins: usize) {
    let p: rec.Vec3f = codec.read_vec3f(si)
    codec.write_vec3f(origins, p)
    codec.write_vec3f(origins + layout.VEC3F_SIZE, p)
    si_approx(cam, time, md, scale, si, origins)
}
