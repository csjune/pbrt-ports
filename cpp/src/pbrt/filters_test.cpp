// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/colorspace.h>
#include <pbrt/filters.h>
#include <pbrt/paramdict.h>
#include <pbrt/pbrt.h>
#include <pbrt/util/math.h>
#include <pbrt/util/sampling.h>

#include <algorithm>
#include <vector>

using namespace pbrt;

TEST(Filter, GaussianRasterSample) {
    // v4 CPU with MPFR-rounded exponentials and contraction disabled.
    // Both the 48 x 48 grid and the inverse CDF affect this sample.
    GaussianFilter g(Vector2f(1.5f, 1.5f));
    auto s = g.Sample(Point2f(75.5f / 256, 218.5f / 256));
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(s.p.x, -0.26444871402216175);
    EXPECT_EQ(s.p.y, 0.51370370302134916);
    EXPECT_EQ(s.weight, 0.94230969887518512);
#else
    EXPECT_EQ(s.p.x, -0.264448643f);
    EXPECT_EQ(s.p.y, 0.513703585f);
    EXPECT_EQ(s.weight, 0.942309797f);
#endif
}

TEST(Sinc, ZeroHandling) {
    Float x = 0;
    Float prev = 1;
    for (int i = 0; i < 10000; ++i) {
        Float cur = Sinc(x);
        EXPECT_LE(cur, prev);
        x = NextFloatUp(x);
        prev = cur;
    }

    x = -0;
    prev = 1;
    for (int i = 0; i < 10000; ++i) {
        Float cur = Sinc(x);
        EXPECT_LE(cur, prev);
        x = NextFloatDown(x);
        prev = cur;
    }
}

TEST(Filter, MitchellPrecision) {
    // Catmull-Rom has unit gain at the origin and an exact negative lobe at 1.5.
    MitchellFilter interpolating({2, 2}, 0, .5f);
    EXPECT_EQ(interpolating.Evaluate({0, 0}), 1);
    EXPECT_EQ(interpolating.Evaluate({1.5f, 0}), -.0625f);

    // Both construction paths should use B = C = 1/3 at the renderer precision.
    constexpr Float third = Float(1) / 3;
    MitchellFilter reference({2, 2}, third, third);
    MitchellFilter defaults({2, 2});
    Allocator alloc;
    auto parsed = MitchellFilter::Create(ParameterDictionary(), nullptr, alloc);
    for (Point2f p : {Point2f(0, 0), Point2f(.5f, 0), Point2f(1.5f, 0)}) {
        EXPECT_EQ(defaults.Evaluate(p), reference.Evaluate(p));
        EXPECT_EQ(parsed->Evaluate(p), reference.Evaluate(p));
    }
    alloc.delete_object(parsed);
}

TEST(Filter, ZeroPastRadius) {
    auto makeFilters = [](const Vector2f &radius) -> std::vector<Filter> {
        return {new BoxFilter(radius), new GaussianFilter(radius),
                new MitchellFilter(radius), new LanczosSincFilter(radius),
                new TriangleFilter(radius)};
    };

    for (Vector2f r : {Vector2f(1, 1), Vector2f(1.5, .25), Vector2f(.33, 5.2),
                       Vector2f(.1, .1), Vector2f(3, 3)}) {
        for (Filter f : makeFilters(r)) {
            EXPECT_EQ(0, f.Evaluate(Point2f(0, r.y + 1e-3)));
            EXPECT_EQ(0, f.Evaluate(Point2f(r.x, r.y + 1e-3)));
            EXPECT_EQ(0, f.Evaluate(Point2f(-r.x, r.y + 1e-3)));
            EXPECT_EQ(0, f.Evaluate(Point2f(0, -r.y - 1e-3)));
            EXPECT_EQ(0, f.Evaluate(Point2f(r.x, -r.y - 1e-3)));
            EXPECT_EQ(0, f.Evaluate(Point2f(-r.x, -r.y - 1e-3)));
            EXPECT_EQ(0, f.Evaluate(Point2f(r.x + 1e-3, 0)));
            EXPECT_EQ(0, f.Evaluate(Point2f(r.x + 1e-3, r.y)));
            EXPECT_EQ(0, f.Evaluate(Point2f(r.x + 1e-3, -r.y)));
            EXPECT_EQ(0, f.Evaluate(Point2f(-r.x - 1e-3, 0)));
            EXPECT_EQ(0, f.Evaluate(Point2f(-r.x - 1e-3, r.y)));
            EXPECT_EQ(0, f.Evaluate(Point2f(-r.x - 1e-3, -r.y)));
        }
    }
}

static Float integrateFilter(Filter f) {
    Float sum = 0;
    int sqrtSamples = 256;
    int nSamples = sqrtSamples * sqrtSamples;
    Float area = 2 * f.Radius().x * 2 * f.Radius().y;
    for (Point2f u : Stratified2D(sqrtSamples, sqrtSamples)) {
        Point2f p(Lerp(u.x, -f.Radius().x, f.Radius().x),
                  Lerp(u.y, -f.Radius().y, f.Radius().y));
        sum += f.Evaluate(p);
    }
    return sum / nSamples * area;
}

TEST(Filter, Integral) {
    auto approxEqual = [](Float a, Float b) {
        if (std::max(std::abs(a), std::abs(b)) < 1e-3)
            return std::abs(a - b) < 1e-5;
        else
            return 2 * std::abs(a - b) / std::abs(a + b) < 1e-2;
    };
    auto makeFilters = [](const Vector2f &radius) -> std::vector<Filter> {
        return {new BoxFilter(radius), new GaussianFilter(radius),
                new MitchellFilter(radius), new LanczosSincFilter(radius),
                new TriangleFilter(radius)};
    };

    for (Filter f : makeFilters(Vector2f(1, 1)))
        EXPECT_TRUE(approxEqual(f.Integral(), integrateFilter(f))) << f;

    for (Filter f : makeFilters(Vector2f(2.5, 1)))
        EXPECT_TRUE(approxEqual(f.Integral(), integrateFilter(f))) << f;

    for (Filter f : makeFilters(Vector2f(1, 2.5)))
        EXPECT_TRUE(approxEqual(f.Integral(), integrateFilter(f))) << f;

    for (Filter f : makeFilters(Vector2f(3.4, 2.5)))
        EXPECT_TRUE(approxEqual(f.Integral(), integrateFilter(f))) << f;
}

TEST(Filter, FactorySupportAndTentQuantiles) {
    pstd::pmr::monotonic_buffer_resource arena;
    auto create = [&](const char *name) {
        return Filter::Create(name, {}, nullptr, Allocator(&arena));
    };
    EXPECT_EQ(Vector2f(.5f, .5f), create("box").Radius());
    EXPECT_EQ(Vector2f(1.5f, 1.5f), create("gaussian").Radius());
    EXPECT_EQ(Vector2f(2, 2), create("mitchell").Radius());
    EXPECT_EQ(Vector2f(4, 4), create("sinc").Radius());
    EXPECT_EQ(Vector2f(2, 2), create("triangle").Radius());

    ParsedParameter x(FileLoc{}), y(FileLoc{});
    x.type = y.type = "float";
    x.name = "xradius";
    x.AddFloat(1.5f);
    y.name = "yradius";
    y.AddFloat(2);
    ParsedParameterVector params;
    params.push_back(&x);
    params.push_back(&y);
    ParameterDictionary dict(params, RGBColorSpace::sRGB);
    Filter tent = Filter::Create("triangle", dict, nullptr, Allocator(&arena));
    EXPECT_EQ(Vector2f(1.5f, 2), tent.Radius());
    EXPECT_EQ(9, tent.Integral());
    EXPECT_EQ(.75f, tent.Evaluate({.75f, -1}));
    // Each tail beyond half of the radius has mass 1/8.
    auto sample = tent.Sample({.125f, .875f});
    EXPECT_EQ(Point2f(-.75f, 1), sample.p);
    EXPECT_EQ(1, sample.weight);
    EXPECT_EQ(Point2f(0, 0), tent.Sample({.5f, .5f}).p);
}

TEST(Filter, TabulatedWeightsRetainNegativeLobes) {
    // The proposal density is proportional to the magnitude at each cell
    // center. Accordingly f / pdf is the signed integral of that magnitude.
    Vector2f radius(1.5f, 2);
    MitchellFilter mitchell(radius);
    LanczosSincFilter sinc(radius);
    GaussianFilter gaussian(radius);
    for (Filter filter : {Filter(&mitchell), Filter(&sinc), Filter(&gaussian)}) {
        auto center = [&](int x, int y) {
            return Point2f((x + .5f) / 16 - radius.x, (y + .5f) / 16 - radius.y);
        };
        double magnitude = 0;
        for (int y = 0; y < 64; ++y)
            for (int x = 0; x < 48; ++x)
                magnitude += std::abs(filter.Evaluate(center(x, y))) / 256.;
        int negative = 0;
        for (int i = 0; i < 256; ++i) {
            Point2f u((i + .375f) / 256, ((73 * i) % 256 + .625f) / 256);
            FilterSample s = filter.Sample(u);
            ASSERT_LT(std::abs(s.p.x), radius.x);
            ASSERT_LT(std::abs(s.p.y), radius.y);
            int x = int((s.p.x + radius.x) * 16);
            int y = int((s.p.y + radius.y) * 16);
            Float f = filter.Evaluate(center(x, y));
            EXPECT_NEAR(f < 0 ? -magnitude : magnitude, s.weight, 3e-6);
            if (s.weight < 0)
                ++negative;
        }
        EXPECT_EQ(!filter.Is<GaussianFilter>(), negative > 0);
    }
}

TEST(Filter, DiagnosticsRetainSupportAndKernelParameters) {
    Vector2f radius(.75f, 1.25f);
    BoxFilter box(radius);
    TriangleFilter tent(radius);
    GaussianFilter gaussian(radius, .375f);
    MitchellFilter mitchell(radius, .125f, .25f);
    LanczosSincFilter sinc(radius, 2.5f);
    // Equal support is not enough to identify the reconstruction kernel.
    for (Filter f : {Filter(&box), Filter(&tent), Filter(&gaussian), Filter(&mitchell),
                     Filter(&sinc)}) {
        EXPECT_NE(f.ToString().find("radius: [ 0.75, 1.25 ]"), std::string::npos);
        EXPECT_EQ(f.Radius(), radius);
    }
    EXPECT_NE(Filter(&box).ToString().find("BoxFilter"), std::string::npos);
    EXPECT_NE(Filter(&tent).ToString().find("TriangleFilter"), std::string::npos);
    EXPECT_NE(Filter(&gaussian).ToString().find("sigma: 0.375"), std::string::npos);
    EXPECT_NE(Filter(&mitchell).ToString().find("b: 0.125 c: 0.25"), std::string::npos);
    EXPECT_NE(Filter(&sinc).ToString().find("tau: 2.5"), std::string::npos);
}
