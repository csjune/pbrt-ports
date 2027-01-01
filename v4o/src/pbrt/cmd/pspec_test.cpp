// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

// Generate the same point sets without running pspec's command-line driver.
#define main PBRTPowerSpectrumMain
#include <pbrt/cmd/pspec.cpp>
#undef main

TEST(PSpec, GridHaltonAndLatinHypercube) {
    auto grid = GenerateSamples("grid", 19, 0);
    ASSERT_TRUE(grid.has_value());
    ASSERT_EQ(grid->size(), 16u);
    for (int i = 0; i < 16; ++i)
        EXPECT_EQ((*grid)[i], Point2f((i / 4) * .25f, (i % 4) * .25f));

    auto halton = GenerateSamples("halton", 4, 0);
    ASSERT_TRUE(halton.has_value());
    ASSERT_EQ(halton->size(), 4u);
    Float x[] = {0, .5f, .25f, .75f}, y[] = {0, Float(1) / 3, Float(2) / 3, Float(1) / 9};
    for (int i = 0; i < 4; ++i) {
        EXPECT_EQ((*halton)[i].x, x[i]);
        EXPECT_NEAR((*halton)[i].y, y[i], 1e-7);
    }

    auto lhs = GenerateSamples("lhs", 64, 1);
    ASSERT_TRUE(lhs.has_value());
    ASSERT_EQ(lhs->size(), 64u);
    int counts[2][64] = {};
    for (Point2f p : *lhs)
        for (int axis = 0; axis < 2; ++axis) {
            ASSERT_GE(p[axis], 0);
            ASSERT_LT(p[axis], 1);
            ++counts[axis][int(64 * p[axis])];
        }
    for (const auto &axis : counts)
        for (int count : axis)
            EXPECT_EQ(count, 1);
}

TEST(PSpec, ZSobolRestartsAtEverySample) {
    // At 32 points there are two samples per pixel. Both must be started.
    for (int n : {32, 64}) {
        auto points = GenerateSamples("sobol.z", n, 0);
        ASSERT_TRUE(points.has_value());
        ASSERT_EQ(points->size(), size_t(n));
        int side = n == 32 ? 4 : 8, spp = n / (side * side);
        ZSobolSampler sampler(spp, Point2i(side, side), RandomizeStrategy::Owen,
                              Options->seed);
        for (int i = 0; i < n; ++i) {
            int x = i / spp % side, y = i / spp / side;
            sampler.StartPixelSample({x, y}, i % spp, 0);
            Point2f u = sampler.Get2D();
            EXPECT_EQ((*points)[i], Point2f((x + u.x) / side, (y + u.y) / side));
            if (i % spp)
                EXPECT_NE((*points)[i], (*points)[i - 1]);
        }
    }
}

TEST(PSpec, RepeatableScramblingAndStrata) {
    for (const char *name : {"halton.owen", "halton.permutedigits", "pmj02bn",
                             "sobol", "sobol.fastowen", "stratified"}) {
        auto points = GenerateSamples(name, 64, 0), same = GenerateSamples(name, 64, 0);
        ASSERT_TRUE(points && same);
        ASSERT_EQ(points->size(), 64u);
        ASSERT_EQ(same->size(), 64u);
        int bins[8][8] = {};
        for (int i = 0; i < 64; ++i) {
            Point2f p = (*points)[i];
            EXPECT_EQ(p, (*same)[i]);
            ASSERT_GE(p.x, 0);
            ASSERT_GE(p.y, 0);
            ASSERT_LT(p.x, 1);
            ASSERT_LT(p.y, 1);
            if (std::string(name) == "pmj02bn") {
                // PMJ uses a toroidal shift. Check strata in the unshifted frame.
                Point2f original = GetPMJ02BNSample(1, i);
                for (int axis = 0; axis < 2; ++axis) {
                    Float q = original[axis] + BlueNoise(2 + axis, {0, 0});
                    if (q >= 1)
                        q -= 1;
                    EXPECT_EQ(p[axis], std::min(q, OneMinusEpsilon));
                }
                p = original;
            }
            ++bins[int(8 * p.y)][int(8 * p.x)];
        }
        if (std::string(name) == "stratified" || std::string(name) == "pmj02bn" ||
            std::string(name) == "sobol")
            for (const auto &row : bins)
                for (int count : row)
                    EXPECT_EQ(count, 1);
    }
}
