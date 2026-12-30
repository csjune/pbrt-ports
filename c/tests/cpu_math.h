// SPDX-License-Identifier: Apache-2.0
// MPFR reference cases from data/math/cpu/cpu_math_tests.inc. Compare
// binary encodings so a wrong sign of zero fails as well.
#pragma once

#include "sys/test_harness.h"

#define CHECK32(actual, expected) EXPECT_EQ_I64(f32_to_u32(actual), f32_to_u32(expected))
#define CHECK64(actual, expected) EXPECT_EQ_I64(f64_to_u64(actual), f64_to_u64(expected))

static void test_cpu_math(void) {
    // Exponential Rounding
    CHECK32(c_expf(-0x1.94588p-9f), 0x1.fe6c46p-1f);
    CHECK32(c_exp2f(0x1.853a6ep-9f), 0x1.00870ap+0f);
    CHECK32(c_expm1f(0x1.000002p-1f), 0x1.4c2536p-1f);
    CHECK64(c_exp(-0x1.d53c7ea069a48p-10), 0x1.ff159779e61efp-1);
    CHECK64(c_exp2(0.5), 0x1.6a09e667f3bcdp+0);
    CHECK64(c_expm1(0x1p-52), 0x1.0000000000001p-52);
    CHECK64(c_exp2(-1075.), 0.);
    CHECK64(c_exp2(-1074.), 0x1p-1074);

    // Logarithm Rounding
    CHECK32(c_logf(0x1.827a74p-7f), -0x1.1c2b1ep+2f);
    CHECK32(c_log2f(0x1.01c74ep+0f), 0x1.474c1ap-7f);
    CHECK32(c_log10f(0x1.01e376p+0f), 0x1.a26332p-9f);
    CHECK32(c_log1pf(0x1.800006p-21f), 0x1.7ffffep-21f);
    CHECK64(c_log(0x1.1000000000001p+0), 0x1.f0a30c01162c4p-5);
    CHECK64(c_log2(0x1p-1074), -1074.);
    CHECK64(c_log10(0x1.8cdaadf755596p-1), -0x1.c52d5c11a8b91p-4);
    CHECK64(c_log1p(2.), 0x1.193ea7aad030bp+0);

    // Power Rounding
    CHECK32(c_powf(11.f, 7.f), 19487172.f);
    CHECK64(c_pow(5., 23.), 0x1.52d02c7e14af6p+53);
    CHECK64(c_pow(0x1.8p-214, 5.), 0x1.e8p-1068);
    CHECK64(c_pow(0x1.fffffffffffffp-1, 1.5), 0x1.fffffffffffffp-1);
    CHECK64(c_pow(0x1.0000000000001p+618, 1.5), 0x1.0000000000002p+927);
    CHECK64(c_cbrt(-0x1p-1074), -0x1p-358);

    // Inverse Angles
    CHECK32(c_asinf(0x1.107434p-1f), 0x1.1f4b64p-1f);
    CHECK32(c_acosf(0x1.110b46p-26f), 0x1.921fb6p+0f);
    CHECK32(c_acosf(0x1.04c444p-12f), 0x1.920f6ap+0f);
    CHECK32(c_atanf(0x1.1ad646p-4f), 0x1.1a6386p-4f);
    CHECK32(c_atan2f(0x1.09582ap+27f, -0x1.949654p+23f), 0x1.aa7256p+0f);
    CHECK32(c_atan2f(0x1.8p-148f, 2.f), 0x1p-149f);
    CHECK64(c_asin(0x1.e3f7e2ff5115fp-6), 0x1.e409e957e1366p-6);
    CHECK64(c_asin(0x1.f6dac57a0d493p-4), 0x1.f8205a0932912p-4);
    CHECK64(c_acos(0x1.fffffffffffffp-1), 0x1p-26);
    CHECK64(c_acos(-0x1.fffffffffffffp-1), 0x1.921fb52442d18p+1);
    CHECK64(c_atan(0x1.fffffffffffffp-1), 0x1.921fb54442d18p-1);
    CHECK64(c_atan2(0x1.8f830d8fb5b0ep+51, 0x1.9e784f740b792p+51), 0x1.88b759d2fd1e3p-1);
    CHECK64(c_atan2(0x1.d3f11d261a742p+42, 0x1.8632bb130799cp+52), 0x1.3301752ab8d17p-10);
    CHECK64(c_atan2(0x1.8p-1073, 2.), 0x0.0000000000001p-1022);
    CHECK64(c_atan2(-0x1.8p-1073, 2.), -0x0.0000000000001p-1022);

    // Large Angles
    CHECK32(c_cosf(0x1.921fb6p+0f), -0x1.777a5cp-25f);
    CHECK32(c_tanf(0x1.921fb6p+0f), -0x1.5d1494p+24f);
    CHECK64(c_cos(0x1.921fb54442d18p+0), 0x1.1a62633145c07p-54);
    CHECK64(c_tan(0x1.921fb54442d18p+0), 0x1.d02967c31cdb5p+53);
    CHECK32(c_sinf(0x1.fffffep+127f), -0x1.0b3366p-1f);
    CHECK32(c_cosf(0x1.fffffep+127f), 0x1.b4bf2cp-1f);
    CHECK32(c_tanf(0x1.fffffep+127f), -0x1.393d94p-1f);
    CHECK64(c_sin(0x1.fffffffffffffp+1023), 0x1.452fc98b34e97p-8);
    CHECK64(c_cos(0x1.fffffffffffffp+1023), -0x1.fffe62ecfab75p-1);
    CHECK64(c_tan(0x1.fffffffffffffp+1023), -0x1.4530cfe729484p-8);

    // Wavelength And Scattering
    CHECK32(c_sinhf(0x1p-3f), 0x1.00aaccp-3f);
    CHECK32(c_coshf(0x1p-3f), 0x1.0200aap+0f);
    CHECK32(c_tanhf(0x1p-3f), 0x1.fd5992p-4f);
    CHECK32(c_atanhf(0x1p-3f), 0x1.015892p-3f);
    CHECK32(c_erff(0x1p-3f), 0x1.1f5e1ap-3f);
    CHECK32(c_erfcf(0x1p-3f), 0x1.b8287ap-1f);
    CHECK64(c_sinh(0x1p-3), 0x1.00aaccd00d2f1p-3);
    CHECK64(c_cosh(0x1p-3), 0x1.0200aac16db6fp+0);
    CHECK64(c_cosh(0x1.fffffffffffffp-27), 1.);
    CHECK64(c_cosh(0x1p-26), 0x1.0000000000001p+0);
    CHECK64(c_cosh(-0x1p-26), 0x1.0000000000001p+0);
    CHECK64(c_cosh(0x1.0000000000001p-26), 0x1.0000000000001p+0);
    CHECK64(c_tanh(0x1p-3), 0x1.fd5992bc4b835p-4);
    CHECK64(c_atanh(0x1p-3), 0x1.015891c9eaef7p-3);
    CHECK64(c_erf(0x1p-3), 0x1.1f5e1a35c3b89p-3);
    CHECK64(c_erfc(0x1p-3), 0x1.b82879728f11ep-1);
    CHECK32(c_atanhf(0x1.fffffep-1f), 0x1.154246p+3f);
    CHECK64(c_atanh(0x1.fffffffffffffp-1), 0x1.2b708872320e2p+4);
    CHECK32(c_erfcf(0x1.3p+3f), 0x1.a448p-135f);
    CHECK64(c_erfc(0x1.ap+4), 0x1.284bfe1cdea24p-981);

    // Scaling And Remainders
    CHECK32(c_ldexpf(1.5f, -149), 0x1p-148f);
    CHECK64(c_ldexp(-1.5, -1074), -0x1p-1073);
    CHECK32(c_fmodf(0x1p+120f, 3.f), 1.f);
    CHECK64(c_fmod(-0x1p+1023, 3.), -2.);

    // Fused Rounding
    CHECK64(c_fma(0x1.0000000000001p+0, 0x1.ffffffffffffep-1, -1.), -0x1p-104);
    CHECK64(c_fma(0x1.fffffffffffffp+1023, 2., -0x1.fffffffffffffp+1023), 0x1.fffffffffffffp+1023);
    CHECK64(c_fma(0x1p-1074, 0x1p+1023, -0x1p-52), 0x1p-52);
    CHECK64(c_fma(0x1.0000000000001p+0, 1.5, -0x1p-1074), 0x1.8000000000001p+0);
    CHECK64(c_fma(0x1.0000000000001p+0, 1.5, 0x1p-1074), 0x1.8000000000002p+0);
    CHECK64(c_fma(0x1p-1022, 0x1p-53, 0x1p-1074), 0x1p-1073);
    CHECK64(c_fma(0x1p-1022, 0x1p-53, 0x1p-1073), 0x1p-1073);
    CHECK64(c_fma(-0x1p-1022, 0x1p-53, -0.), -0.);
    CHECK64(c_fma(-0., 1., -0.), -0.);
    CHECK64(c_fma(-1., 1., 1.), 0.);
    CHECK32(c_fmaf(0x1.000002p+0f, 0x1.fffffcp-1f, -1.f), -0x1p-46f);
    CHECK32(c_fmaf(0x1.000002p+0f, 1.5f, -0x1p-149f), 0x1.800002p+0f);
    CHECK32(c_fmaf(0x1.000002p+0f, 1.5f, 0x1p-149f), 0x1.800004p+0f);

    // The FP64 MLT quantile uses the renderer's two correction steps.
    CHECK64(c_erfinv(0.92), 0x1.3ce874a9b1a69p+0);
    CHECK64(c_erfinv(-0.92), -0x1.3ce874a9b1a69p+0);
    CHECK64(c_erfinv(1.0), c_erfinv(0x1.fffffffffffffp-1));
    CHECK64(c_erfinv(-0.), -0.);

    // Signed zeros, infinities and domain errors
    CHECK32(c_sinf(-0.f), -0.f);
    CHECK64(c_log1p(-0.), -0.);
    CHECK32(c_fmodf(-2.f, 1.f), -0.f);
    CHECK64(c_ldexp(-1., -1075), -0.);
    CHECK64(c_atan2(-0., -0.), -0x1.921fb54442d18p+1);
    CHECK32(c_atan2f(0.f, -0.f), 0x1.921fb6p+1f);
    CHECK64(c_pow(-0., -3.), -PBRT_INF_D);
    CHECK32(c_expf(-PBRT_INF), 0.f);
    CHECK64(c_log(0.), -PBRT_INF_D);
    EXPECT_TRUE(c_isnan(c_pow(-2., 0.5)));
    EXPECT_TRUE(c_isnan(c_sin(PBRT_INF_D)));
    EXPECT_TRUE(c_isnanf(c_atanhf(1.5f)));

    // The Float aliases and vector paths must not use shorter approximations.
    const Float tiny = sizeof(Float) == 4 ? 0x1p-26f : 0x1p-55;
    EXPECT_TRUE(cf_log1p(tiny) == tiny && cf_expm1(tiny) == tiny);
    EXPECT_TRUE(cf_erfc(0) == 1);
    const Float4 args = {0x1.827a74p-7f, 0x1p-149f, 0x1.01c74ep+0f, 0x1.fffffep+127f};
    Float4 logarithms = cf_fast_log4(args);
    for (int i = 0; i < 4; ++i) {
        Float x = args[i], s, c;
        cf_fast_sincos(x, &s, &c);
        EXPECT_TRUE(s == cf_sin(x) && c == cf_cos(x));
        EXPECT_TRUE(logarithms[i] == cf_log(x) && cf_fast_log(x) == cf_log(x));
        EXPECT_TRUE(cf_fast_log2(x) == cf_log2(x));
    }
}

#undef CHECK32
#undef CHECK64
