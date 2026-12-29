// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>
#include <sys/math.h>

#include <cmath>
#include <limits>

TEST(InverseAngles, Binary32Reduction) {
    // The CPU reference rounds both the quotient and the quadrant correction
    // in binary32. A single rounding after a binary64 evaluation differs here.
    EXPECT_EQ(c_atanf(0x1.505984p+1f), 0x1.3508a8p+0f);
    EXPECT_EQ(c_atan2f(-0x1.3fcff6p-4f, -0x1.1f8b6ap-2f), -0x1.6f68e8p+1f);
    EXPECT_EQ(c_atan2f(-0x1.79c308p-1f, 0x1.630ad8p-3f), -0x1.570b6ep+0f);
    EXPECT_EQ(c_asinf(0x1.10c046p-1f), 0x1.1fa544p-1f);
    EXPECT_EQ(c_acosf(0x1.3f2ce6p-2f), 0x1.40fa5cp+0f);
}

TEST(InverseAngles, Binary64Reduction) {
    // These angles require the low parts of the quotient, quadrant, or root.
    EXPECT_EQ(c_atan(0x1.2f3395201ddedp-1), 0x1.11be9c6acd8f7p-1);
    EXPECT_EQ(c_atan2(-0x1.04b0039436db0p-2, -0x1.53d5f59afed3ap-1),
              -0x1.633e9929b82a8p+1);
    EXPECT_EQ(c_atan2(-0x1.a20356fb08dd4p-1, 0x1.8f2c4b2941a4ep-1),
              -0x1.9ded01708ac90p-1);
    EXPECT_EQ(c_acos(0x1.d297a16082eecp-1), 0x1.b284a2fa9ccbep-2);
    EXPECT_EQ(c_acos(0x1.43cb47ad42cd2p-1), 0x1.c5b38ee19bb29p-1);

    // Small half-chord angles on both sides of rounding boundaries.
    // A one-ULP change can move a sampled point across a triangle edge.
    EXPECT_EQ(c_asin(0x1.e3f7e2ff5115fp-6), 0x1.e409e957e1366p-6);
    EXPECT_EQ(c_asin(0x1.1d16a7d672da4p-4), 0x1.1d51b5e82a64ap-4);
    EXPECT_EQ(c_asin(-0x1.389da01425332p-4), -0x1.38eb86b1aa049p-4);
    EXPECT_EQ(c_asin(0x1.f6dac57a0d493p-4), 0x1.f8205a0932912p-4);

    // Half-angle reduction near both endpoints, rounded as on the CPU.
    EXPECT_EQ(c_asin(0x1.fa8204c02d372p-1), 0x1.6c9805fdf4f45p+0);
    EXPECT_EQ(c_acos(0x1.f8f3481a61c6ap-1), 0x1.543f3a1e677cfp-3);
    EXPECT_EQ(c_acos(-0x1.fb9e050c0b894p-1), 0x1.815d28b8090cep+1);
}

#ifdef PBRT_FLOAT_AS_DOUBLE
TEST(InverseAngles, SamplingHalfChords) {
    // Angles near rounding boundaries on either side of a segment
    // center. One bit changes the sampled direction for a coated path.
    EXPECT_EQ(c_asin(0x1.67ed360e2efcdp-1), 0x1.8f254591948a9p-1);
    EXPECT_EQ(c_asin(0x1.6fc5128552e8dp-2), 0x1.782c7bc43f393p-2);
    EXPECT_EQ(c_asin(-0x1.801d98621d14bp-2), -0x1.89bf3bdb8459cp-2);
    EXPECT_EQ(c_asin(-0x1.8076d489fb27fp-2), -0x1.8a1f8158a2f86p-2);
    EXPECT_EQ(c_asin(-0x1.e1a2daba8b07ap-1), -0x1.39844bb197bf5p+0);
    EXPECT_EQ(c_acos(0x1.e680ed25580eap-1), 0x1.44847d1ac9ac9p-2);
    EXPECT_EQ(c_acos(-0x1.edddee0149a0dp-1), 0x1.6ff4c576e72ffp+1);
}

TEST(InverseAngles, SamplingQuadrants) {
    // The first three pairs changed visibility or sampling in environment-lit
    // paths. Check both orders of the arguments and all quadrant corrections.
    EXPECT_EQ(c_atan2(0x1.1c2bf05ee396bp-1, 0x1.a0c9e23ddfdd3p-3),
              0x1.38273df7e02bdp+0);
    EXPECT_EQ(c_atan2(-0x1.250aa097ffc55p-4, 0x1.226241255641ep-1),
              -0x1.00fc54cedc13ep-3);
    EXPECT_EQ(c_atan2(-0x1.475514baf1397p-1, -0x1.47e4525873854p-2),
              -0x1.047f0e6d4c264p+1);
    EXPECT_EQ(c_atan2(0x1.254144d907886p+0, -0x1.08768987892a5p-1),
              0x1.fe916d531950cp+0);
    EXPECT_EQ(c_atan2(0x1.2fccf71fdafecp-5, 0x1.af7228fe56fc9p+0),
              0x1.6876d889e948bp-6);

    // On both sides of the first interval, and for two subnormal coordinates.
    EXPECT_EQ(c_atan2(0x1.fffffffffffffp-5, 1), 0x1.ff55bb72cfde9p-5);
    EXPECT_EQ(c_atan2(0x1p-4, 1), 0x1.ff55bb72cfdeap-5);
    EXPECT_EQ(c_atan2(0x1.0000000000001p-4, 1), 0x1.ff55bb72cfdecp-5);
    EXPECT_EQ(c_atan2(0x0.2faa26eb426c2p-1022, 0x0.fbdf91426aabdp-1022),
              0x1.7f090287d320ep-3);
}
#endif

TEST(InverseAngles, SignedAxesAndDomain) {
    float infinity = std::numeric_limits<float>::infinity();
    EXPECT_EQ(f32_to_u32(c_atan2f(-0.f, 1.f)), 0x80000000u);
    EXPECT_EQ(f32_to_u32(c_asinf(-0.f)), 0x80000000u);
    EXPECT_EQ(c_atan2f(-0.f, -0.f), -0x1.921fb6p+1f);
    EXPECT_EQ(c_atan2f(infinity, -infinity), 0x1.2d97c8p+1f);
    EXPECT_EQ(c_acosf(1.f), 0.f);
    EXPECT_EQ(c_acosf(-1.f), 0x1.921fb6p+1f);
    EXPECT_TRUE(std::isnan(c_acosf(0x1.000002p+0f)));
    EXPECT_TRUE(std::isnan(c_asinf(-0x1.000002p+0f)));

    double inf = std::numeric_limits<double>::infinity();
    double tiny = u64_to_f64(1);
    EXPECT_EQ(f64_to_u64(c_atan2(-0., 1.)), 0x8000000000000000ull);
    EXPECT_EQ(f64_to_u64(c_asin(-0.)), 0x8000000000000000ull);
    EXPECT_EQ(c_atan2(-0., -0.), -0x1.921fb54442d18p+1);
    EXPECT_EQ(c_atan2(inf, -inf), 0x1.2d97c7f3321d2p+1);
    EXPECT_EQ(c_atan2(tiny, tiny), 0x1.921fb54442d18p-1);
    EXPECT_EQ(c_acos(1.), 0.);
    EXPECT_EQ(c_acos(-1.), 0x1.921fb54442d18p+1);
    EXPECT_TRUE(std::isnan(c_acos(0x1.0000000000001p+0)));
    EXPECT_TRUE(std::isnan(c_asin(-0x1.0000000000001p+0)));
}
