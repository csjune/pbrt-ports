use abi.calls as ffi
use abi.records as rec

pub fn gamma(n: i32) -> f32 {
    let ne: f32 = n as f32 * 5.9604645e-8 as f32
    return ne / (1.0 as f32 - ne)
}

fn add_then_next_up(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_add_then_next_up(a, b)
    return res
}

fn add_then_next_down(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_add_then_next_down(a, b)
    return res
}

fn sub_then_next_up(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_sub_then_next_up(a, b)
    return res
}

fn sub_then_next_down(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_sub_then_next_down(a, b)
    return res
}

fn mul_then_next_up(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_mul_then_next_up(a, b)
    return res
}

fn mul_then_next_down(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_mul_then_next_down(a, b)
    return res
}

fn div_then_next_up(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_div_then_next_up(a, b)
    return res
}

fn div_then_next_down(a: f32, b: f32) -> f32 {
    let res: f32 = ffi.lml_div_then_next_down(a, b)
    return res
}

pub fn diff_of_products(a: f32, b: f32, c: f32, d: f32) -> f32 {
    let cd: f32 = c * d
    let value: f32 = ffi.fma_f32(a, b, -cd)
    let error: f32 = ffi.fma_f32(-c, d, cd)
    return value + error
}

pub fn sum_of_products(a: f32, b: f32, c: f32, d: f32) -> f32 {
    let cd: f32 = c * d
    let neg_cd: f32 = -cd
    let value: f32 = ffi.fma_f32(a, b, cd)
    let error: f32 = ffi.fma_f32(c, d, neg_cd)
    return value + error
}

pub fn clampf(v: f32, lo: f32, hi: f32) -> f32 {
    let r: f32 = ffi.lml_fclamp(v, lo, hi)
    return r
}

fn safe_asinf(x: f32) -> f32 {
    let r: f32 = ffi.lml_safe_asinf(x)
    return r
}

pub fn safe_acosf(x: f32) -> f32 {
    let r: f32 = ffi.lml_safe_acosf(x)
    return r
}

pub fn quadratic(af: f32, bf: f32, cf: f32, out_t0: usize, out_t1: usize) -> i32 {
    let r: i32 = ffi.lml_quadratic_compensated(af, bf, cf, out_t0, out_t1)
    return r
}

// Note: pbrt_find_interval_f32 takes (arr, sz, val) while lml_find_interval_f32 takes (n, arr, val).
pub fn find_interval_f32(arr: usize, sz: i32, val: f32) -> i32 {
    let r: i32 = ffi.lml_find_interval_f32(sz, arr, val)
    return r
}

pub fn interval_from_err(v: f32, err_value: f32) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_from_error(v, err_value)
    return res
}

pub fn interval_add(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_add(a, b)
    return res
}

pub fn interval_sub(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_sub(a, b)
    return res
}

pub fn interval_mul(a: rec.Interval, b: rec.Interval) -> rec.Interval {
    let res: rec.Interval = ffi.lml_interval_mul(a, b)
    return res
}

// CPU util/math.h Lerp: the products and the complement round in Float.
// Generic monotone interpolation has a different rounding contract.
pub fn lerp(t: f32, a: f32, b: f32) -> f32 {
    let left: f32 = (1.0 as f32 - t) * a
    return left + (t * b)
}
