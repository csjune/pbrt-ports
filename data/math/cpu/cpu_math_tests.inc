// SPDX-License-Identifier: Apache-2.0
// Exercise the public entry points in both precisions, regardless of Float.
// Expected values use round-to-nearest, ties-to-even (independent MPFR results).

#include "base.h"
#include "soft_fma.h"

TEST(CPUMath, ExponentialRounding) {
    // Reference values rounded by MPFR. Computing in double then casting
    // to float loses the direction of rounding at some exact midpoints.
    EXPECT_EQ(tested_math::exp(-0x1.94588p-9f), 0x1.fe6c46p-1f);
    EXPECT_EQ(tested_math::exp2(0x1.853a6ep-9f), 0x1.00870ap+0f);
    EXPECT_EQ(tested_math::expm1(0x1.000002p-1f), 0x1.4c2536p-1f);
    EXPECT_EQ(tested_math::exp(-0x1.d53c7ea069a48p-10), 0x1.ff159779e61efp-1);
    EXPECT_EQ(tested_math::exp2(0.5), 0x1.6a09e667f3bcdp+0);
    // x + x^2/2 is exactly halfway. The positive cubic term breaks the tie.
    EXPECT_EQ(tested_math::expm1(0x1p-52), 0x1.0000000000001p-52);
    EXPECT_EQ(tested_math::exp2(-1075.), 0.);
    EXPECT_EQ(tested_math::exp2(-1074.), 0x1p-1074);
}

TEST(CPUMath, LogarithmRounding) {
    EXPECT_EQ(tested_math::log(0x1.827a74p-7f), -0x1.1c2b1ep+2f);
    EXPECT_EQ(tested_math::log2(0x1.01c74ep+0f), 0x1.474c1ap-7f);
    EXPECT_EQ(tested_math::log10(0x1.01e376p+0f), 0x1.a26332p-9f);
    EXPECT_EQ(tested_math::log1p(0x1.800006p-21f), 0x1.7ffffep-21f);
    EXPECT_EQ(tested_math::log(0x1.1000000000001p+0), 0x1.f0a30c01162c4p-5);
    EXPECT_EQ(tested_math::log2(0x1p-1074), -1074.);
    EXPECT_EQ(tested_math::log10(0x1.8cdaadf755596p-1), -0x1.c52d5c11a8b91p-4);
    EXPECT_EQ(tested_math::log1p(2.), 0x1.193ea7aad030bp+0);
}

TEST(CPUMath, PowerRounding) {
    // Exact midpoint ties with an even neighbor on opposite sides.
    EXPECT_EQ(tested_math::pow(11.f, 7.f), 19487172.f);
    EXPECT_EQ(tested_math::pow(5., 23.), 0x1.52d02c7e14af6p+53);
    EXPECT_EQ(tested_math::pow(0x1.8p-214, 5.), 0x1.e8p-1068);
    EXPECT_EQ(tested_math::pow(0x1.fffffffffffffp-1, 1.5), 0x1.fffffffffffffp-1);
    EXPECT_EQ(tested_math::pow(0x1.0000000000001p+618, 1.5), 0x1.0000000000002p+927);
    EXPECT_EQ(tested_math::cbrt(-0x1p-1074), -0x1p-358);
}

TEST(CPUMath, InverseAngles) {
    EXPECT_EQ(tested_math::asin(0x1.107434p-1f), 0x1.1f4b64p-1f);
    EXPECT_EQ(tested_math::acos(0x1.110b46p-26f), 0x1.921fb6p+0f);
    EXPECT_EQ(tested_math::acos(0x1.04c444p-12f), 0x1.920f6ap+0f);
    EXPECT_EQ(tested_math::atan(0x1.1ad646p-4f), 0x1.1a6386p-4f);
    EXPECT_EQ(tested_math::atan2(0x1.09582ap+27f, -0x1.949654p+23f), 0x1.aa7256p+0f);
    EXPECT_EQ(tested_math::atan2(0x1.8p-148f, 2.f), 0x1p-149f);
    EXPECT_EQ(tested_math::asin(0x1.e3f7e2ff5115fp-6), 0x1.e409e957e1366p-6);
    EXPECT_EQ(tested_math::asin(0x1.f6dac57a0d493p-4), 0x1.f8205a0932912p-4);
    EXPECT_EQ(tested_math::acos(0x1.fffffffffffffp-1), 0x1p-26);
    EXPECT_EQ(tested_math::acos(-0x1.fffffffffffffp-1), 0x1.921fb52442d18p+1);
    EXPECT_EQ(tested_math::atan(0x1.fffffffffffffp-1), 0x1.921fb54442d18p-1);
    EXPECT_EQ(tested_math::atan2(0x1.8f830d8fb5b0ep+51, 0x1.9e784f740b792p+51), 0x1.88b759d2fd1e3p-1);
    EXPECT_EQ(tested_math::atan2(0x1.d3f11d261a742p+42, 0x1.8632bb130799cp+52), 0x1.3301752ab8d17p-10);
    EXPECT_EQ(tested_math::atan2(0x1.8p-1073, 2.), 0x0.0000000000001p-1022);
    EXPECT_EQ(tested_math::atan2(-0x1.8p-1073, 2.), -0x0.0000000000001p-1022);
}

TEST(CPUMath, LargeAngles) {
    EXPECT_EQ(tested_math::cos(0x1.921fb6p+0f), -0x1.777a5cp-25f);
    EXPECT_EQ(tested_math::tan(0x1.921fb6p+0f), -0x1.5d1494p+24f);
    EXPECT_EQ(tested_math::cos(0x1.921fb54442d18p+0), 0x1.1a62633145c07p-54);
    EXPECT_EQ(tested_math::tan(0x1.921fb54442d18p+0), 0x1.d02967c31cdb5p+53);
    EXPECT_EQ(tested_math::sin(0x1.fffffep+127f), -0x1.0b3366p-1f);
    EXPECT_EQ(tested_math::cos(0x1.fffffep+127f), 0x1.b4bf2cp-1f);
    EXPECT_EQ(tested_math::tan(0x1.fffffep+127f), -0x1.393d94p-1f);
    EXPECT_EQ(tested_math::sin(0x1.fffffffffffffp+1023), 0x1.452fc98b34e97p-8);
    EXPECT_EQ(tested_math::cos(0x1.fffffffffffffp+1023), -0x1.fffe62ecfab75p-1);
    EXPECT_EQ(tested_math::tan(0x1.fffffffffffffp+1023), -0x1.4530cfe729484p-8);
}

TEST(CPUMath, WavelengthAndScattering) {
    EXPECT_EQ(tested_math::sinh(0x1p-3f), 0x1.00aaccp-3f);
    EXPECT_EQ(tested_math::cosh(0x1p-3f), 0x1.0200aap+0f);
    EXPECT_EQ(tested_math::tanh(0x1p-3f), 0x1.fd5992p-4f);
    EXPECT_EQ(tested_math::atanh(0x1p-3f), 0x1.015892p-3f);
    EXPECT_EQ(tested_math::erf(0x1p-3f), 0x1.1f5e1ap-3f);
    EXPECT_EQ(tested_math::erfc(0x1p-3f), 0x1.b8287ap-1f);
    EXPECT_EQ(tested_math::sinh(0x1p-3), 0x1.00aaccd00d2f1p-3);
    EXPECT_EQ(tested_math::cosh(0x1p-3), 0x1.0200aac16db6fp+0);
    EXPECT_EQ(tested_math::cosh(0x1.fffffffffffffp-27), 1.);
    EXPECT_EQ(tested_math::cosh(0x1p-26), 0x1.0000000000001p+0);
    EXPECT_EQ(tested_math::cosh(-0x1p-26), 0x1.0000000000001p+0);
    EXPECT_EQ(tested_math::cosh(0x1.0000000000001p-26), 0x1.0000000000001p+0);
    EXPECT_EQ(tested_math::tanh(0x1p-3), 0x1.fd5992bc4b835p-4);
    EXPECT_EQ(tested_math::atanh(0x1p-3), 0x1.015891c9eaef7p-3);
    EXPECT_EQ(tested_math::erf(0x1p-3), 0x1.1f5e1a35c3b89p-3);
    EXPECT_EQ(tested_math::erfc(0x1p-3), 0x1.b82879728f11ep-1);
    EXPECT_EQ(tested_math::atanh(0x1.fffffep-1f), 0x1.154246p+3f);
    EXPECT_EQ(tested_math::atanh(0x1.fffffffffffffp-1), 0x1.2b708872320e2p+4);
    EXPECT_EQ(tested_math::erfc(0x1.3p+3f), 0x1.a448p-135f);
    EXPECT_EQ(tested_math::erfc(0x1.ap+4), 0x1.284bfe1cdea24p-981);
}

TEST(CPUMath, ScalingAndRemainders) {
    int e = 0;
    EXPECT_EQ(tested_math::frexp(-0x1p-149f, &e), -.5f);
    EXPECT_EQ(e, -148);
    EXPECT_EQ(tested_math::frexp(0x1p-1074, &e), .5);
    EXPECT_EQ(e, -1073);
    EXPECT_EQ(tested_math::ldexp(1.5f, -149), 0x1p-148f);
    EXPECT_EQ(tested_math::ldexp(-1.5, -1074), -0x1p-1073);
    EXPECT_EQ(tested_math::fmod(0x1p+120f, 3.f), 1.f);
    EXPECT_EQ(tested_math::fmod(-0x1p+1023, 3.), -2.);
    EXPECT_EQ(tested_math::round(-1.5), -2.);
    EXPECT_EQ(tested_math::lround(2.5f), 3L);
}

TEST(CPUMath, FusedRounding) {
    // Run the fallback even on machines where the public API uses hardware FMA.
    const auto check = [](double x, double y, double z, double expected) {
        EXPECT_EQ(pm_bits(pm_soft_fma(x, y, z)), pm_bits(expected));
        EXPECT_EQ(pm_bits(tested_math::fma(x, y, z)), pm_bits(expected));
    };
    check(0x1.0000000000001p+0, 0x1.ffffffffffffep-1, -1., -0x1p-104);
    check(0x1.fffffffffffffp+1023, 2., -0x1.fffffffffffffp+1023, 0x1.fffffffffffffp+1023);
    check(0x1p-1074, 0x1p+1023, -0x1p-52, 0x1p-52);
    // A product at an exact midpoint needs the sign of even the tiniest addend.
    check(0x1.0000000000001p+0, 1.5, -0x1p-1074, 0x1.8000000000001p+0);
    check(0x1.0000000000001p+0, 1.5, 0x1p-1074, 0x1.8000000000002p+0);
    check(0x1p-1022, 0x1p-53, 0x1p-1074, 0x1p-1073);
    check(0x1p-1022, 0x1p-53, 0x1p-1073, 0x1p-1073);
    check(-0x1p-1022, 0x1p-53, -0., -0.);
    check(-0., 1., -0., -0.);
    check(-1., 1., 1., 0.);
    EXPECT_EQ(tested_math::fma(0x1.000002p+0f, 0x1.fffffcp-1f, -1.f), -0x1p-46f);
    EXPECT_EQ(tested_math::fma(0x1.000002p+0f, 1.5f, -0x1p-149f), 0x1.800002p+0f);
    EXPECT_EQ(tested_math::fma(0x1.000002p+0f, 1.5f, 0x1p-149f), 0x1.800004p+0f);
}

TEST(CPUMath, IntegerRoundingBounds) {
    // Check the native width of long, including LLP64 on Windows.
    constexpr long low = std::numeric_limits<long>::lowest();
    constexpr double upper = -double(low);
    EXPECT_EQ(tested_math::lround(-2.5), -3L);
    EXPECT_EQ(tested_math::lround(-upper), low);
    EXPECT_EQ(tested_math::lround(upper), low);
    EXPECT_EQ(tested_math::lround(float(upper)), low);
    EXPECT_EQ(tested_math::lround(std::numeric_limits<float>::quiet_NaN()), low);
    EXPECT_EQ(tested_math::lround(std::numeric_limits<double>::infinity()), low);
    if (sizeof(long) == 4) {
        EXPECT_EQ(tested_math::lround(2147483647.25), 2147483647L);
        EXPECT_EQ(tested_math::lround(2147483647.5), low);
    } else
        EXPECT_EQ(tested_math::lround(0x1.fffffffffffffp+62), 9223372036854774784LL);
#ifdef CPP_ZERO_CRT
    constexpr long long low64 = std::numeric_limits<long long>::lowest();
    EXPECT_EQ(tested_math::llround(0x1.fffffffffffffp+62), 9223372036854774784LL);
    EXPECT_EQ(tested_math::llround(0x1p+63), low64);
    EXPECT_EQ(tested_math::llround(-0x1p+64f), low64);
    EXPECT_EQ(tested_math::llround(std::numeric_limits<double>::quiet_NaN()), low64);
#endif
}

TEST(CPUMath, SignedZeroAndDomains) {
    EXPECT_EQ(FloatToBits(tested_math::sin(-0.f)), FloatToBits(-0.f));
    EXPECT_EQ(FloatToBits(tested_math::log1p(-0.)), FloatToBits(-0.));
    EXPECT_EQ(FloatToBits(tested_math::fmod(-2.f, 1.f)), FloatToBits(-0.f));
    EXPECT_EQ(FloatToBits(tested_math::ldexp(-1., -1075)), FloatToBits(-0.));
    EXPECT_EQ(tested_math::atan2(-0., -0.), -0x1.921fb54442d18p+1);
    EXPECT_EQ(tested_math::atan2(0.f, -0.f), 0x1.921fb6p+1f);
    EXPECT_EQ(tested_math::pow(-0., -3.), -std::numeric_limits<double>::infinity());
    EXPECT_EQ(tested_math::exp(-std::numeric_limits<float>::infinity()), 0.f);
    EXPECT_EQ(tested_math::log(0.), -std::numeric_limits<double>::infinity());
    EXPECT_TRUE(IsNaN(tested_math::pow(-2., 0.5)));
    EXPECT_TRUE(IsNaN(tested_math::sin(std::numeric_limits<double>::infinity())));
    EXPECT_TRUE(IsNaN(tested_math::atanh(1.5f)));
}

TEST(FastExp, Accuracy) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float segment = 0x1.c3d6a24ed8222p-1, whole = 0x1.152aaa3bf81ccp-3;
    EXPECT_EQ(FastExp(-90), 0x1.1d8508fa8246ap-130);
#else
    const Float segment = 0x1.c3d6a2p-1f, whole = 0x1.152aaap-3f;
    EXPECT_EQ(FastExp(-90), 0x1.1d85p-130f);
#endif
    EXPECT_EQ(FastExp(0), 1);
    EXPECT_EQ(FastExp(-.125), segment);
    EXPECT_EQ(FastExp(-2), whole);
    // Splitting a homogeneous medium into cells must preserve transmittance.
    SampledSpectrum t(1);
    for (int i = 0; i < 16; ++i)
        t *= FastExp(SampledSpectrum(-.125));
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_LE(std::abs(t[i] / whole - 1), 16 * std::numeric_limits<Float>::epsilon());
}

TEST(CPUMath, ExponentialSampling) {
    // Subtracting from one first would round both inputs away.
    Float u = std::numeric_limits<Float>::epsilon() / 8;
    EXPECT_EQ(SampleExponential(u, 1), u);
    EXPECT_EQ(InvertExponentialSample(u, 1), u);
    EXPECT_EQ(SampleTrimmedExponential(.25, u, 1), .25);
    EXPECT_EQ(TrimmedExponentialPDF(.25, u, 1), 1);
    EXPECT_EQ(InvertTrimmedExponentialSample(.25, u, 1), .25);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(SampleExponential(0x1p-23, 1), 0x1.0000010000015p-23);
#else
    EXPECT_EQ(SampleExponential(0x1p-23f, 1), 0x1.000002p-23f);
#endif
}
