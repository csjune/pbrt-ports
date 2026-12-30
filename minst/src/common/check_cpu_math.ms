// SPDX-License-Identifier: Apache-2.0
// MPFR reference values from data/math/cpu/cpu_math_tests.inc, encoded as
// bits to preserve signed zero, midpoint cases and subnormal inputs.
use abi.calls as ffi
use std.native as mem

fn exponential_rounding() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_expf(mem.f32_from_bits(0xbb4a2c40))) == 0x3f7f3623) && good
    good = (mem.f32_bits(ffi.lml_exp2f(mem.f32_from_bits(0x3b429d37))) == 0x3f804385) && good
    good = (mem.f32_bits(ffi.lml_expm1f(mem.f32_from_bits(0x3f000001))) == 0x3f26129b) && good
    good = (mem.f64_bits(ffi.lml_exp(mem.f64_from_bits(0xbf5d53c7ea069a48))) == 0x3feff159779e61ef) && good
    good = (mem.f64_bits(ffi.lml_exp2(mem.f64_from_bits(0x3fe0000000000000))) == 0x3ff6a09e667f3bcd) && good
    good = (mem.f64_bits(ffi.lml_expm1(mem.f64_from_bits(0x3cb0000000000000))) == 0x3cb0000000000001) && good
    good = (mem.f64_bits(ffi.lml_exp2(mem.f64_from_bits(0xc090cc0000000000))) == 0x0000000000000000) && good
    good = (mem.f64_bits(ffi.lml_exp2(mem.f64_from_bits(0xc090c80000000000))) == 0x0000000000000001) && good
    return good
}

fn logarithm_rounding() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_logf(mem.f32_from_bits(0x3c413d3a))) == 0xc08e158f) && good
    good = (mem.f32_bits(ffi.lml_log2f(mem.f32_from_bits(0x3f80e3a7))) == 0x3c23a60d) && good
    good = (mem.f32_bits(ffi.lml_log10f(mem.f32_from_bits(0x3f80f1bb))) == 0x3b513199) && good
    good = (mem.f32_bits(ffi.lml_log1pf(mem.f32_from_bits(0x35400003))) == 0x353fffff) && good
    good = (mem.f64_bits(ffi.lml_log(mem.f64_from_bits(0x3ff1000000000001))) == 0x3faf0a30c01162c4) && good
    good = (mem.f64_bits(ffi.lml_log2(mem.f64_from_bits(0x0000000000000001))) == 0xc090c80000000000) && good
    good = (mem.f64_bits(ffi.lml_log10(mem.f64_from_bits(0x3fe8cdaadf755596))) == 0xbfbc52d5c11a8b91) && good
    good = (mem.f64_bits(ffi.lml_log1p(mem.f64_from_bits(0x4000000000000000))) == 0x3ff193ea7aad030b) && good
    return good
}

fn power_rounding() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_powf(mem.f32_from_bits(0x41300000), mem.f32_from_bits(0x40e00000))) == 0x4b94ace2) && good
    good = (mem.f64_bits(ffi.lml_pow(mem.f64_from_bits(0x4014000000000000), mem.f64_from_bits(0x4037000000000000))) == 0x43452d02c7e14af6) && good
    good = (mem.f64_bits(ffi.lml_pow(mem.f64_from_bits(0x3298000000000000), mem.f64_from_bits(0x4014000000000000))) == 0x000000000000007a) && good
    good = (mem.f64_bits(ffi.lml_pow(mem.f64_from_bits(0x3fefffffffffffff), mem.f64_from_bits(0x3ff8000000000000))) == 0x3fefffffffffffff) && good
    good = (mem.f64_bits(ffi.lml_pow(mem.f64_from_bits(0x6690000000000001), mem.f64_from_bits(0x3ff8000000000000))) == 0x79e0000000000002) && good
    good = (mem.f64_bits(ffi.lml_cbrt(mem.f64_from_bits(0x8000000000000001))) == 0xa990000000000000) && good
    return good
}

fn inverse_angles() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_asinf(mem.f32_from_bits(0x3f083a1a))) == 0x3f0fa5b2) && good
    good = (mem.f32_bits(ffi.lml_acosf(mem.f32_from_bits(0x328885a3))) == 0x3fc90fdb) && good
    good = (mem.f32_bits(ffi.lml_acosf(mem.f32_from_bits(0x39826222))) == 0x3fc907b5) && good
    good = (mem.f32_bits(ffi.lml_atanf(mem.f32_from_bits(0x3d8d6b23))) == 0x3d8d31c3) && good
    good = (mem.f32_bits(ffi.lml_atan2f(mem.f32_from_bits(0x4d04ac15), mem.f32_from_bits(0xcb4a4b2a))) == 0x3fd5392b) && good
    good = (mem.f32_bits(ffi.lml_atan2f(mem.f32_from_bits(0x00000003), mem.f32_from_bits(0x40000000))) == 0x00000001) && good
    good = (mem.f64_bits(ffi.lml_asin(mem.f64_from_bits(0x3f9e3f7e2ff5115f))) == 0x3f9e409e957e1366) && good
    good = (mem.f64_bits(ffi.lml_asin(mem.f64_from_bits(0x3fbf6dac57a0d493))) == 0x3fbf8205a0932912) && good
    good = (mem.f64_bits(ffi.lml_acos(mem.f64_from_bits(0x3fefffffffffffff))) == 0x3e50000000000000) && good
    good = (mem.f64_bits(ffi.lml_acos(mem.f64_from_bits(0xbfefffffffffffff))) == 0x400921fb52442d18) && good
    good = (mem.f64_bits(ffi.lml_atan(mem.f64_from_bits(0x3fefffffffffffff))) == 0x3fe921fb54442d18) && good
    good = (mem.f64_bits(ffi.lml_atan2(mem.f64_from_bits(0x4328f830d8fb5b0e), mem.f64_from_bits(0x4329e784f740b792))) == 0x3fe88b759d2fd1e3) && good
    good = (mem.f64_bits(ffi.lml_atan2(mem.f64_from_bits(0x429d3f11d261a742), mem.f64_from_bits(0x4338632bb130799c))) == 0x3f53301752ab8d17) && good
    good = (mem.f64_bits(ffi.lml_atan2(mem.f64_from_bits(0x0000000000000003), mem.f64_from_bits(0x4000000000000000))) == 0x0000000000000001) && good
    good = (mem.f64_bits(ffi.lml_atan2(mem.f64_from_bits(0x8000000000000003), mem.f64_from_bits(0x4000000000000000))) == 0x8000000000000001) && good
    return good
}

fn large_angles() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_cosf(mem.f32_from_bits(0x3fc90fdb))) == 0xb33bbd2e) && good
    good = (mem.f32_bits(ffi.lml_tanf(mem.f32_from_bits(0x3fc90fdb))) == 0xcbae8a4a) && good
    good = (mem.f64_bits(ffi.lml_cos(mem.f64_from_bits(0x3ff921fb54442d18))) == 0x3c91a62633145c07) && good
    good = (mem.f64_bits(ffi.lml_tan(mem.f64_from_bits(0x3ff921fb54442d18))) == 0x434d02967c31cdb5) && good
    good = (mem.f32_bits(ffi.lml_sinf(mem.f32_from_bits(0x7f7fffff))) == 0xbf0599b3) && good
    good = (mem.f32_bits(ffi.lml_cosf(mem.f32_from_bits(0x7f7fffff))) == 0x3f5a5f96) && good
    good = (mem.f32_bits(ffi.lml_tanf(mem.f32_from_bits(0x7f7fffff))) == 0xbf1c9eca) && good
    good = (mem.f64_bits(ffi.lml_sin(mem.f64_from_bits(0x7fefffffffffffff))) == 0x3f7452fc98b34e97) && good
    good = (mem.f64_bits(ffi.lml_cos(mem.f64_from_bits(0x7fefffffffffffff))) == 0xbfefffe62ecfab75) && good
    good = (mem.f64_bits(ffi.lml_tan(mem.f64_from_bits(0x7fefffffffffffff))) == 0xbf74530cfe729484) && good
    return good
}

fn wavelength_and_scattering() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_sinhf(mem.f32_from_bits(0x3e000000))) == 0x3e005566) && good
    good = (mem.f32_bits(ffi.lml_coshf(mem.f32_from_bits(0x3e000000))) == 0x3f810055) && good
    good = (mem.f32_bits(ffi.lml_tanhf(mem.f32_from_bits(0x3e000000))) == 0x3dfeacc9) && good
    good = (mem.f32_bits(ffi.lml_atanhf(mem.f32_from_bits(0x3e000000))) == 0x3e00ac49) && good
    good = (mem.f32_bits(ffi.lml_erff(mem.f32_from_bits(0x3e000000))) == 0x3e0faf0d) && good
    good = (mem.f32_bits(ffi.lml_erfcf(mem.f32_from_bits(0x3e000000))) == 0x3f5c143d) && good
    good = (mem.f64_bits(ffi.lml_sinh(mem.f64_from_bits(0x3fc0000000000000))) == 0x3fc00aaccd00d2f1) && good
    good = (mem.f64_bits(ffi.lml_cosh(mem.f64_from_bits(0x3fc0000000000000))) == 0x3ff0200aac16db6f) && good
    good = (mem.f64_bits(ffi.lml_cosh(mem.f64_from_bits(0x3e4fffffffffffff))) == 0x3ff0000000000000) && good
    good = (mem.f64_bits(ffi.lml_cosh(mem.f64_from_bits(0x3e50000000000000))) == 0x3ff0000000000001) && good
    good = (mem.f64_bits(ffi.lml_cosh(mem.f64_from_bits(0xbe50000000000000))) == 0x3ff0000000000001) && good
    good = (mem.f64_bits(ffi.lml_cosh(mem.f64_from_bits(0x3e50000000000001))) == 0x3ff0000000000001) && good
    good = (mem.f64_bits(ffi.lml_tanh(mem.f64_from_bits(0x3fc0000000000000))) == 0x3fbfd5992bc4b835) && good
    good = (mem.f64_bits(ffi.lml_atanh(mem.f64_from_bits(0x3fc0000000000000))) == 0x3fc015891c9eaef7) && good
    good = (mem.f64_bits(ffi.lml_erf(mem.f64_from_bits(0x3fc0000000000000))) == 0x3fc1f5e1a35c3b89) && good
    good = (mem.f64_bits(ffi.lml_erfc(mem.f64_from_bits(0x3fc0000000000000))) == 0x3feb82879728f11e) && good
    good = (mem.f32_bits(ffi.lml_atanhf(mem.f32_from_bits(0x3f7fffff))) == 0x410aa123) && good
    good = (mem.f64_bits(ffi.lml_atanh(mem.f64_from_bits(0x3fefffffffffffff))) == 0x4032b708872320e2) && good
    good = (mem.f32_bits(ffi.lml_erfcf(mem.f32_from_bits(0x41180000))) == 0x00006912) && good
    good = (mem.f64_bits(ffi.lml_erfc(mem.f64_from_bits(0x403a000000000000))) == 0x02a284bfe1cdea24) && good
    return good
}

fn scaling_and_remainders() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_ldexpf(mem.f32_from_bits(0x3fc00000), -149)) == 0x00000002) && good
    good = (mem.f64_bits(ffi.lml_ldexp(mem.f64_from_bits(0xbff8000000000000), -1074)) == 0x8000000000000002) && good
    good = (mem.f32_bits(ffi.lml_fmodf(mem.f32_from_bits(0x7b800000), mem.f32_from_bits(0x40400000))) == 0x3f800000) && good
    good = (mem.f64_bits(ffi.lml_fmod(mem.f64_from_bits(0xffe0000000000000), mem.f64_from_bits(0x4008000000000000))) == 0xc000000000000000) && good
    return good
}

fn fused_rounding() -> bool {
    var good = true
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x3ff0000000000001), mem.f64_from_bits(0x3feffffffffffffe), mem.f64_from_bits(0xbff0000000000000))) == 0xb970000000000000) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x7fefffffffffffff), mem.f64_from_bits(0x4000000000000000), mem.f64_from_bits(0xffefffffffffffff))) == 0x7fefffffffffffff) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x0000000000000001), mem.f64_from_bits(0x7fe0000000000000), mem.f64_from_bits(0xbcb0000000000000))) == 0x3cb0000000000000) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x3ff0000000000001), mem.f64_from_bits(0x3ff8000000000000), mem.f64_from_bits(0x8000000000000001))) == 0x3ff8000000000001) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x3ff0000000000001), mem.f64_from_bits(0x3ff8000000000000), mem.f64_from_bits(0x0000000000000001))) == 0x3ff8000000000002) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x0010000000000000), mem.f64_from_bits(0x3ca0000000000000), mem.f64_from_bits(0x0000000000000001))) == 0x0000000000000002) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x0010000000000000), mem.f64_from_bits(0x3ca0000000000000), mem.f64_from_bits(0x0000000000000002))) == 0x0000000000000002) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x8010000000000000), mem.f64_from_bits(0x3ca0000000000000), mem.f64_from_bits(0x8000000000000000))) == 0x8000000000000000) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0x8000000000000000), mem.f64_from_bits(0x3ff0000000000000), mem.f64_from_bits(0x8000000000000000))) == 0x8000000000000000) && good
    good = (mem.f64_bits(ffi.fma_f64(mem.f64_from_bits(0xbff0000000000000), mem.f64_from_bits(0x3ff0000000000000), mem.f64_from_bits(0x3ff0000000000000))) == 0x0000000000000000) && good
    good = (mem.f32_bits(ffi.fma_f32(mem.f32_from_bits(0x3f800001), mem.f32_from_bits(0x3f7ffffe), mem.f32_from_bits(0xbf800000))) == 0xa8800000) && good
    good = (mem.f32_bits(ffi.fma_f32(mem.f32_from_bits(0x3f800001), mem.f32_from_bits(0x3fc00000), mem.f32_from_bits(0x80000001))) == 0x3fc00001) && good
    good = (mem.f32_bits(ffi.fma_f32(mem.f32_from_bits(0x3f800001), mem.f32_from_bits(0x3fc00000), mem.f32_from_bits(0x00000001))) == 0x3fc00002) && good
    return good
}

fn inverse_error() -> bool {
    var good = true
    good = (mem.f64_bits(ffi.lml_erfinv(mem.f64_from_bits(0x3fed70a3d70a3d71))) == 0x3ff3ce874a9b1a69) && good
    good = (mem.f64_bits(ffi.lml_erfinv(mem.f64_from_bits(0xbfed70a3d70a3d71))) == 0xbff3ce874a9b1a69) && good
    good = (mem.f64_bits(ffi.lml_erfinv(mem.f64_from_bits(0x3ff0000000000000))) == 0x4017744f8f74e94a) && good
    good = (mem.f64_bits(ffi.lml_erfinv(mem.f64_from_bits(0x8000000000000000))) == 0x8000000000000000) && good
    return good
}

fn signed_zero_and_domains() -> bool {
    var good = true
    good = (mem.f32_bits(ffi.lml_sinf(mem.f32_from_bits(0x80000000))) == 0x80000000) && good
    good = (mem.f64_bits(ffi.lml_log1p(mem.f64_from_bits(0x8000000000000000))) == 0x8000000000000000) && good
    good = (mem.f32_bits(ffi.lml_fmodf(mem.f32_from_bits(0xc0000000), mem.f32_from_bits(0x3f800000))) == 0x80000000) && good
    good = (mem.f64_bits(ffi.lml_ldexp(mem.f64_from_bits(0xbff0000000000000), -1075)) == 0x8000000000000000) && good
    good = (mem.f64_bits(ffi.lml_atan2(mem.f64_from_bits(0x8000000000000000), mem.f64_from_bits(0x8000000000000000))) == 0xc00921fb54442d18) && good
    good = (mem.f32_bits(ffi.lml_atan2f(mem.f32_from_bits(0x00000000), mem.f32_from_bits(0x80000000))) == 0x40490fdb) && good
    good = (mem.f64_bits(ffi.lml_pow(mem.f64_from_bits(0x8000000000000000), mem.f64_from_bits(0xc008000000000000))) == 0xfff0000000000000) && good
    good = (mem.f32_bits(ffi.lml_expf(mem.f32_from_bits(0xff800000))) == 0x00000000) && good
    good = (mem.f64_bits(ffi.lml_log(mem.f64_from_bits(0x0000000000000000))) == 0xfff0000000000000) && good
    let domain_pow = ffi.lml_pow(mem.f64_from_bits(0xc000000000000000), mem.f64_from_bits(0x3fe0000000000000))
    good = (domain_pow != domain_pow) && good
    let domain_sin = ffi.lml_sin(mem.f64_from_bits(0x7ff0000000000000))
    good = (domain_sin != domain_sin) && good
    let domain_atanh = ffi.lml_atanhf(mem.f32_from_bits(0x3fc00000))
    good = (domain_atanh != domain_atanh) && good
    return good
}

pub fn run() {
    ffi.lml_test_record(mem.literal("math/cpu_exponential_rounding"), exponential_rounding() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_logarithm_rounding"), logarithm_rounding() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_power_rounding"), power_rounding() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_inverse_angles"), inverse_angles() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_large_angles"), large_angles() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_wavelength_and_scattering"), wavelength_and_scattering() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_scaling_and_remainders"), scaling_and_remainders() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_fused_rounding"), fused_rounding() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_inverse_error"), inverse_error() as i32)
    ffi.lml_test_record(mem.literal("math/cpu_signed_zero_and_domains"), signed_zero_and_domains() as i32)
}
