use abi.calls as ffi
use abi.records as rec
use std.native as mem

pub fn gamma(n: i32) -> f64 {
    let ne: f64 = n as f64 * 1.1102230246251565e-16
    return ne / (1.0 - ne)
}

fn add_then_next_up(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_add_then_next_up_f64(a, b)
    return res
}

fn add_then_next_down(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_add_then_next_down_f64(a, b)
    return res
}

fn sub_then_next_up(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_sub_then_next_up_f64(a, b)
    return res
}

fn sub_then_next_down(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_sub_then_next_down_f64(a, b)
    return res
}

fn mul_then_next_up(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_mul_then_next_up_f64(a, b)
    return res
}

fn mul_then_next_down(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_mul_then_next_down_f64(a, b)
    return res
}

fn div_then_next_up(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_div_then_next_up_f64(a, b)
    return res
}

fn div_then_next_down(a: f64, b: f64) -> f64 {
    let res: f64 = ffi.lml_div_then_next_down_f64(a, b)
    return res
}

pub fn diff_of_products(a: f64, b: f64, c: f64, d: f64) -> f64 {
    let cd: f64 = c * d
    let value: f64 = ffi.fma_f64(a, b, -cd)
    let error: f64 = ffi.fma_f64(-c, d, cd)
    return value + error
}

pub fn sum_of_products(a: f64, b: f64, c: f64, d: f64) -> f64 {
    let cd: f64 = c * d
    let neg_cd: f64 = -cd
    let value: f64 = ffi.fma_f64(a, b, cd)
    let error: f64 = ffi.fma_f64(c, d, neg_cd)
    return value + error
}

pub fn clampf(v: f64, lo: f64, hi: f64) -> f64 {
    let r: f64 = ffi.lml_dclamp(v, lo, hi)
    return r
}

fn safe_asinf(x: f64) -> f64 {
    let r: f64 = ffi.lml_safe_asin_f64(x)
    return r
}

pub fn safe_acosf(x: f64) -> f64 {
    let r: f64 = ffi.lml_safe_acos_f64(x)
    return r
}

pub fn quadratic(af: f64, bf: f64, cf: f64, out_t0: usize, out_t1: usize) -> i32 {
    // Match v4's rounded discriminant for patch intersections. Keep the
    // library's scaling and cancellation guards outside the normal range.
    if af == 0.0 {
        return ffi.lml_quadratic_f64(af, bf, cf, out_t0, out_t1)
    }
    let disc = diff_of_products(bf, bf, 4.0 * af, cf)
    let mag = ffi.fabs_f64(disc)
    let inf = mem.f64_from_bits(0x7ff0000000000000)
    if !(mag >= mem.f64_from_bits(0x0010000000000000) && mag < inf) {
        return ffi.lml_quadratic_f64(af, bf, cf, out_t0, out_t1)
    }
    if disc < 0.0 {
        return 0
    }
    let q = -0.5 * (bf + ffi.copysign_f64(ffi.sqrt_f64(disc), bf))
    let t0 = q / af
    let t1 = cf / q
    if !(ffi.fabs_f64(t0) < inf && ffi.fabs_f64(t1) < inf) {
        return ffi.lml_quadratic_f64(af, bf, cf, out_t0, out_t1)
    }
    mem.store_f64(out_t0, if t0 > t1 { t1 } else { t0 })
    mem.store_f64(out_t1, if t0 > t1 { t0 } else { t1 })
    return 1
}

// Note: pbrt_find_interval_f32 takes (arr, sz, val) while lml_find_interval_f32 takes (n, arr, val).
pub fn find_interval_f32(arr: usize, sz: i32, val: f64) -> i32 {
    let r: i32 = ffi.lml_find_interval_f64(sz, arr, val)
    return r
}

pub fn interval_from_err(v: f64, err_value: f64) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_from_error_f64(v, err_value)
    return res
}

pub fn interval_add(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_add_f64(a, b)
    return res
}

pub fn interval_sub(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_sub_f64(a, b)
    return res
}

pub fn interval_mul(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_mul_f64(a, b)
    return res
}

// CPU util/math.h Lerp: the products and the complement round in Float.
// Generic monotone interpolation has a different rounding contract.
pub fn lerp(t: f64, a: f64, b: f64) -> f64 {
    let left: f64 = (1.0 - t) * a
    return left + (t * b)
}
