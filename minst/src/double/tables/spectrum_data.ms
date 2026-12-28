use abi.calls as ffi
use abi.layout
use std.native as mem
use tables.storage as data

pub fn find_named_spectrum(name: usize, out_nfloats: usize, out_norm: usize) -> usize {
    var i: i64 = 0
    var ep: usize = 0
    var exit_loop: i32 = 0
    loop {
        ep = data.named_spectra() + i as usize * layout.PBRT_NAMED_SPEC_ENTRY_SIZE
        let nm: usize = mem.load_usize(ep + layout.PBRT_NAMED_SPEC_ENTRY_NAME)
        let eq: i32 = ffi.lml_str_eq(name, nm)
        if eq != 0 {
            exit_loop = 0
            break
        }
        let i1: i64 = i + 1
        if i1 as u64 < 88 as u64 {
            i = i1
            continue
        }
        exit_loop = 1
        break
    }
    if exit_loop != 0 {
        return 0
    }
    let data_value: usize = mem.load_usize(ep + layout.PBRT_NAMED_SPEC_ENTRY_VALUES)
    let cnt: i32 = mem.load_i32(ep + layout.PBRT_NAMED_SPEC_ENTRY_COUNT)
    let norm: i32 = mem.load_i32(ep + layout.PBRT_NAMED_SPEC_ENTRY_NORMALIZATION)
    mem.store_i32(out_nfloats, cnt)
    mem.store_i32(out_norm, norm)
    return data_value
}

pub fn find_named_spectrum_id(name: usize) -> i32 {
    if name == 0 {
        return -1
    }
    var i: i64 = 0
    var exit_loop: i32 = 0
    loop {
        let np: usize = (data.named_spectra() + i as usize * layout.PBRT_NAMED_SPEC_ENTRY_SIZE) + layout.PBRT_NAMED_SPEC_ENTRY_NAME
        let nm: usize = mem.load_usize(np)
        let eq: i32 = ffi.lml_str_eq(name, nm)
        if eq != 0 {
            exit_loop = 0
            break
        }
        let i1: i64 = i + 1
        if i1 as u64 < 88 as u64 {
            i = i1
            continue
        }
        exit_loop = 1
        break
    }
    return if exit_loop == 0 { i as i32 } else { -1 }
}

// Piecewise-linear spectrum evaluation with clamped endpoints (matches v4 PiecewiseLinearSpectrum::FromInterleaved)
pub fn eval_spectrum_pairs_clamped(pairs: usize, nfloats: i32, lam: f64) -> f64 {
    let bad0: bool = pairs == 0
    let n: i32 = nfloats / 2
    if bad0 || (n <= 0) {
        return 0.0
    }
    let l0: f64 = mem.load_f64(pairs)
    if lam <= l0 {
        let v0: f64 = mem.load_f64(pairs + 8)
        return v0
    }
    let nm1: i32 = n - 1
    let lnp: usize = pairs + (nm1 << 1) as i64 as usize * 8
    let ln: f64 = mem.load_f64(lnp)
    if !(lam >= ln) {
        var i: i32 = 0
        var exit_loop: i32 = 0
        var a0p: usize = 0
        var la: f64 = 0.0
        var lb: f64 = 0.0
        loop {
            if i >= nm1 {
                exit_loop = 0
                break
            }
            a0p = pairs + (i << 1) as i64 as usize * 8
            la = mem.load_f64(a0p)
            lb = mem.load_f64(a0p + 16)
            if lam <= lb {
                exit_loop = 1
                break
            }
            let i1: i32 = i + 1
            i = i1
        }
        if exit_loop != 0 {
            let va: f64 = mem.load_f64(a0p + 8)
            let vb: f64 = mem.load_f64(a0p + 24)
            let den: f64 = lb - la
            let zden: bool = den <= 0.0
            let t: f64 = if zden { 0.0 } else { (lam - la) / den }
            let left: f64 = (1.0 - t) * va
            return left + (t * vb)
        }
    }
    let vl: f64 = mem.load_f64(lnp + 8)
    return vl
}

pub fn named_spectrum_eval(id: i32, lam: f64) -> f64 {
    let lo: bool = id < 0
    if lo || (id >= 88) {
        return 0.0
    }
    let ep: usize = data.named_spectra() + id as u32 as i64 as usize * layout.PBRT_NAMED_SPEC_ENTRY_SIZE
    let data_value: usize = mem.load_usize(ep + layout.PBRT_NAMED_SPEC_ENTRY_VALUES)
    let cnt: i32 = mem.load_i32(ep + layout.PBRT_NAMED_SPEC_ENTRY_COUNT)
    let r: f64 = eval_spectrum_pairs_clamped(data_value, cnt, lam)
    return r
}
