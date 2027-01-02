// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>
#include <sys/math.h>

#include <pbrt/pbrt.h>

#include <pbrt/bxdfs.h>
#include <pbrt/measured.h>
#include <pbrt/util/float.h>
#include <pbrt/util/image.h>
#include <pbrt/util/lowdiscrepancy.h>
#include <pbrt/util/math.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>

#include <algorithm>
#include <array>
#include <cstdint>
#include <iterator>
#include <numeric>

using namespace pbrt;

#ifdef PBRT_FLOAT_AS_DOUBLE
// CPU reference: azimuth, spherical chord, exponential distance and mirrored disk rims.
TEST(Sampling, Binary64Kernels) {
    // Direct, reflected and multiply reduced phases. The pi/2 reduction
    // keeps the derivative term that shifts a shadow sample across a cell.
    EXPECT_EQ(c_sin(0x1.1bb09f82ea109p-2), 0x1.18132bdc44795p-2);
    EXPECT_EQ(c_cos(0x1.0947875c56bfdp+0), 0x1.04d6fbb67101fp-1);
    EXPECT_EQ(c_sin(0x1.7de9402361bbap+2), -0x1.3e0dd5fffb2cbp-2);
    EXPECT_EQ(c_sin(-0x1.53b982c4c4b9fp-4), -0x1.5355d51fa9bb1p-4);
    EXPECT_EQ(c_log(0x1.d9d97cd4af501p-1), -0x1.3d2c348b9dba6p-4);
    EXPECT_EQ(c_log(0x1.a394034e8c57ep-2), -0x1.c8d150854c2ddp-1);
    EXPECT_EQ(c_sin(0x1.1b22994847fe3p+1), 0x1.9a4e85446047bp-1);
    EXPECT_EQ(c_cos(0x1.29654fa672456p+1), -0x1.5df9903f65303p-1);
    EXPECT_EQ(c_asin(0x1.f8dfec576e73cp-3), 0x1.fe22323e08c9fp-3);
    EXPECT_EQ(c_asin(0x1.a43d5bbb253cfp-1), 0x1.ecf101328de24p-1);
    EXPECT_EQ(c_log(0x1.43372d4a350ccp-3), -0x1.d8a7171b3629cp+0);
}
#endif

TEST(PiecewiseLinear2D, MeasuredSpectrumPrecision) {
    // The midpoint between adjacent floats is representable in a double.
    // Exercise single-entry angular axes and clamped wavelength endpoints.
    const float phi[] = {0}, theta[] = {0}, lambda[] = {400, 600};
    constexpr float lo = 0.5f, hi = 0x1.000002p-1f;
    const float data[] = {lo, lo, lo, lo, hi, hi, hi, hi};
    PiecewiseLinear2D<3, Float> table({}, data, 2, 2, {{1, 1, 2}},
                                      {{phi, theta, lambda}}, false, false);
    const Float mid = (Float(lo) + Float(hi)) * Float(0.5);
    const pstd::array<Float, 4> wavelengths = {380, 500, 600, 830};
    const Float expected[] = {lo, mid, hi, hi};
    Point2f p(0.25, 0.75);
    for (int i = 0; i < 4; ++i)
        EXPECT_EQ(expected[i], table.Evaluate(p, Float(0), Float(0), wavelengths[i]));
    auto batch = table.Evaluate4(p, Float(0), Float(0), wavelengths);
    for (int i = 0; i < 4; ++i)
        EXPECT_EQ(expected[i], batch[i]);
}

TEST(PiecewiseLinear2D, MeasuredAngularWeights) {
    // Rounding the width to float before division changes this midpoint
    // from 0.5 to the preceding float in a double build.
    const float phi[] = {0}, theta[] = {0.2f, 0.8f}, lambda[] = {500};
    const float data[] = {0, 0, 0, 0, 1, 1, 1, 1};
    PiecewiseLinear2D<3, Float> table({}, data, 2, 2, {{1, 2, 1}},
                                      {{phi, theta, lambda}}, false, false);
    Point2f p(0.25, 0.75);
    EXPECT_EQ(0.5, table.Evaluate(p, Float(0), Float(0.5), Float(500)));
    const pstd::array<Float, 4> wavelengths = {360, 500, 640, 830};
    auto params = table.LookupParams2(0, 0.5);
    EXPECT_EQ(0.5, params.weight[3]);
    auto batch = table.Evaluate4(p, params, wavelengths);
    for (int i = 0; i < 4; ++i)
        EXPECT_EQ(0.5, batch[i]);
}

TEST(PiecewiseLinear2D, UpperTailStaysInSupportedCells) {
    // A rounded CDF may end just below the largest variate. Selecting a
    // trailing empty cell or extrapolating its density can yield NaN.
    auto check = [](const float *data, int nx, int ny) {
        PiecewiseLinear2D<0> table({}, data, nx, ny);
        for (Point2f u : {Point2f(OneMinusEpsilon, OneMinusEpsilon),
                          Point2f(.5f, OneMinusEpsilon), Point2f(OneMinusEpsilon, .5f)}) {
            auto s = table.Sample(u);
            EXPECT_TRUE(s.p.x >= 0 && s.p.x < 1);
            EXPECT_TRUE(s.p.y >= 0 && s.p.y < 1);
            EXPECT_TRUE(s.pdf > 0 && std::isfinite(s.pdf));
        }
    };
    const float positive[] = {1, .5f, 1, 1.f / 32768};
    const float thin[] = {3, 3, 1.f / 16384, 1.f / 16384};
    const float emptyRow[] = {1, 40, 0, 0};
    const float rows[] = {40, 1, 0, 0, 0, 0};
    const float cols[] = {40, 0, 0, 1, 0, 0};
    check(positive, 2, 2);
    check(thin, 2, 2);
    check(emptyRow, 2, 2);
    check(rows, 2, 3);
    check(cols, 3, 2);
    // The reciprocal of the number of patches is stored at table precision.
    float uniform[26];
    for (float &v : uniform)
        v = 1;
    check(uniform, 13, 2);
    check(uniform, 2, 13);
}

TEST(PiecewiseLinear2D, ReturnedCoordinateRetainsDensity) {
    // Converting a local coordinate to the unit square and back can put
    // it exactly on a zero-density knot, even in a double build.
    auto check = [](const float *data, int nx, int ny, Point2f u) {
        PiecewiseLinear2D<0> table({}, data, nx, ny);
        auto s = table.Sample(u);
        auto back = table.Invert(s.p);
        EXPECT_GT(s.pdf, 0);
        EXPECT_EQ(back.pdf, s.pdf);
        EXPECT_EQ(table.Evaluate(s.p), float(s.pdf));
    };
    for (float b : {11.f, 89.f}) {
        const float cols[] = {1, b, 0, 0, 1, b, 0, 0};
        const float rows[] = {1, 1, b, b, 0, 0, 0, 0};
        check(cols, 4, 2, {OneMinusEpsilon, .5f});
        check(rows, 2, 4, {.5f, OneMinusEpsilon});
    }

    // A binary32 reciprocal of 31 moves this FP64 sample below 14/31.
    float cols[64] = {}, rows[64] = {};
    cols[15] = cols[16] = cols[47] = cols[48] = 1;
    rows[30] = rows[31] = rows[32] = rows[33] = 1;
    check(cols, 32, 2, {1 - OneMinusEpsilon, .5f});
    check(rows, 2, 32, {.5f, 1 - OneMinusEpsilon});
}

TEST(PiecewiseLinear2D, MeasuredDirectionsAtPoleAndSeam) {
    // The rows of the angular tables deliberately differ on opposite sides
    // of the azimuth seam. Test the direction a caller actually receives.
    const float phi[] = {0}, theta[] = {.2f, 1.57f}, wavelengths[] = {362.7f, 828.125f};
    const float ndf[] = {.625f, 1, .375f, .8125f}, sigma[] = {.5f, .3125f, .625f, .8125f};
    const float lum[] = {1, 1, 2, 2, 2, 1, 3, 1}, vndf[] = {1, 2, 1, 2, 2, 3, 1, 2};
    float spectra[16];
    for (int i = 0; i < 16; ++i)
        spectra[i] = float(7 + i * 5 % 13) / 32;
    MeasuredBxDFData data{Allocator()};
    data.isotropic = true;
    data.ndf = PiecewiseLinear2D<0>({}, ndf, 2, 2, {}, {}, false, false);
    data.sigma = PiecewiseLinear2D<0>({}, sigma, 2, 2, {}, {}, false, false);
    data.luminance = PiecewiseLinear2D<2>({}, lum, 2, 2, {{1, 2}}, {{phi, theta}});
    data.vndf = PiecewiseLinear2D<2>({}, vndf, 2, 2, {{1, 2}}, {{phi, theta}});
    data.spectra = PiecewiseLinear2D<3, Float>(
        {}, spectra, 2, 2, {{1, 2, 2}}, {{phi, theta, wavelengths}}, false, false);
    MeasuredBxDF bxdf(&data, SampledWavelengths::SampleVisible(.5f));
    auto check = [&](Vector3f wo, Point2f u) {
        for (Vector3f w : {wo, -wo}) {
            auto mode = TransportMode::Radiance;
            auto flags = BxDFReflTransFlags::Reflection;
            auto s = bxdf.Sample_f(w, .5f, u, mode, flags);
            ASSERT_TRUE(bool(s));
            EXPECT_TRUE(s->pdf > 0 && std::isfinite(s->pdf));
            EXPECT_EQ(s->pdf, bxdf.PDF(w, s->wi, mode, flags));
            auto value = bxdf.f(w, s->wi, mode);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_EQ(s->f[i], value[i]);
        }
    };
    Float z = .734375f;
    for (int k : {856, 7136}) {
        Vector3f wo = SphericalDirection(SafeSqrt(1 - z * z), z, 2 * Pi * k / 8192);
        check(wo, {.25f, k == 856 ? 1 - OneMinusEpsilon : OneMinusEpsilon});
    }
    check({0, 0, 1}, {sizeof(Float) == 4 ? 1.f / 128 : 1.f / 32768, .25f});
}

TEST(PiecewiseLinear2D, MeasuredAzimuthDoesNotWrapAtUpperBound) {
    // Luminance and visible normals use consecutive warps of the same sample.
    const float phi[] = {0}, theta[] = {.2f, 1.57f};
    const float lum[] = {1, 1, 2, 2, 2, 1, 3, 1};
    const float ndf[] = {1, 2, 1, 2, 2, 3, 1, 2};
    PiecewiseLinear2D<2> luminance({}, lum, 2, 2, {{1, 2}}, {{phi, theta}});
    PiecewiseLinear2D<2> vndf({}, ndf, 2, 2, {{1, 2}}, {{phi, theta}});
    Float angle = SphericalTheta(Vector3f(std::sqrt(1 - Sqr(Float(.734375))), 0,
                                         Float(.734375)));
    auto l = luminance.Sample({.25f, OneMinusEpsilon}, Float(0), angle);
    auto n = vndf.Sample(l.p, Float(0), angle);
    EXPECT_TRUE(l.p.y > .999f && l.p.y < 1);
    EXPECT_TRUE(n.p.y > .999f && n.p.y < 1);
    EXPECT_GT(n.pdf, 0);
    EXPECT_NEAR(n.pdf, vndf.Evaluate(n.p, Float(0), angle), 2e-6f);
    auto back = vndf.Invert(n.p, Float(0), angle);
    EXPECT_NEAR(l.p.x, back.p.x, 2e-6f);
    EXPECT_NEAR(l.p.y, back.p.y, 2e-6f);
}

TEST(PiecewiseLinear2D, EmptyCellsAndInteriorKnots) {
    const float empty[] = {0, 0, 0, 0};
    PiecewiseLinear2D<0> zero({}, empty, 2, 2);
    auto s = zero.Sample({.25f, .75f});
    EXPECT_EQ(s.pdf, 0);
    EXPECT_EQ(s.p, Point2f(0, 0));
    EXPECT_EQ(zero.Evaluate({.25f, .75f}), 0);
    const float data[] = {2, 1, 0, 0, 1, 2};
    PiecewiseLinear2D<0> split({}, data, 2, 3);
    auto back = split.Invert({.25f, .5f});
    EXPECT_EQ(back.pdf, 0);
    EXPECT_EQ(back.p, Point2f(0, 0));

    // On a nonempty interior knot both adjacent cells share the same density.
    const float symmetric[] = {49, 21, 49, 21, 9, 21, 49, 21, 49};
    PiecewiseLinear2D<0> table({}, symmetric, 3, 3);
    auto row = table.Sample({.25f, .5f});
    auto col = table.Sample({.5f, .875f});
    EXPECT_EQ(row.p.y, .5f);
    EXPECT_EQ(col.p.x, .5f);
    EXPECT_NEAR(row.pdf, table.Evaluate(row.p), 1e-7f);
    EXPECT_NEAR(col.pdf, table.Evaluate(col.p), 1e-7f);
}

TEST(PiecewiseLinear2D, TinyMassDoesNotOverflowOrDivideByZero) {
    const float tiny[] = {0x1p-128f, 0x1p-128f, 0x1p-128f, 0x1p-128f};
    PiecewiseLinear2D<0> uniform({}, tiny, 2, 2);
    auto s = uniform.Sample({.25f, .75f});
    EXPECT_EQ(s.p, Point2f(.25f, .75f));
    EXPECT_EQ(s.pdf, 1);

    // The interpolation weight makes the relative tolerance round to zero
    // in binary32, even though the interpolated slice has positive mass.
    const float data[] = {0, 0, 0, 0, 1, 1, 1, 1}, axis[] = {0, 1};
    PiecewiseLinear2D<1> slices({}, data, 2, 2, {2}, {axis});
    Float weight = BitsToFloat(2u);
    auto mixed = slices.Sample({.5f, .375f}, weight);
    EXPECT_EQ(mixed.p.x, .5f);
    EXPECT_TRUE(mixed.p.y >= 0 && mixed.p.y < 1);
    EXPECT_EQ(mixed.pdf, weight);
}

TEST(SampleDiscrete, Basics) {
    Float pdf;

    EXPECT_EQ(0, SampleDiscrete({Float(5)}, 0.251, &pdf));
    EXPECT_EQ(1, pdf);

    EXPECT_EQ(0, SampleDiscrete({Float(0.5), Float(0.5)}, 0., &pdf));
    EXPECT_EQ(0.5f, pdf);

    EXPECT_EQ(0, SampleDiscrete({Float(0.5), Float(0.5)}, 0.499, &pdf));
    EXPECT_EQ(0.5f, pdf);

    Float uRemapped;
    EXPECT_EQ(1, SampleDiscrete({Float(0.5), Float(0.5)}, 0.5f, &pdf, &uRemapped));
    EXPECT_EQ(0.5f, pdf);
    EXPECT_EQ(0, uRemapped);
}

TEST(SampleDiscrete, VsPiecewiseConstant1D) {
    std::vector<Float> values;
    RNG rng;
    for (int i = 0; i < 15; ++i)
        values.push_back(std::max<Float>(0, rng.Uniform<Float>() - .2f));

    PiecewiseConstant1D dist(values);

    for (int i = 0; i < 100; ++i) {
        Float u = rng.Uniform<Float>();
        Float sdPDF;
        int sdIndex = SampleDiscrete(values, u, &sdPDF);

        Float pcPDF;
        Float pcOffset = dist.Sample(u, &pcPDF);
        int pcIndex = int(pcOffset * values.size());
        pcPDF /= values.size();

        EXPECT_EQ(sdIndex, pcIndex) << u;
        EXPECT_LT(std::abs(sdPDF - pcPDF), 1e-3) << u;
    }
}

TEST(Sampling, InvertUniformHemisphere) {
    for (Point2f u : Uniform2D(1000)) {
        Vector3f v = SampleUniformHemisphere(u);
        Point2f up = InvertUniformHemisphereSample(v);

        EXPECT_LT(std::abs(u.x - up.x), 1e-3) << "u " << u << " -> " << v << " -> " << up;
        EXPECT_LT(std::abs(u.y - up.y), 1e-3) << "u " << u << " -> " << v << " -> " << up;
    }
}

TEST(Sampling, CosineFloorDirections) {
    // Evaluate sin and cos with MPFR, rounding each arithmetic step to the
    // working precision. Exercise both branches of the concentric disk map.
    const Point2f inputs[] = {
        {0x1.ce18b6p-1f, 0x1.9080fp-2f}, {0x1.2d9346p-3f, 0x1.80e6f8p-2f},
        {0x1.3c3978p-2f, 0x1.c024d4p-1f}, {0x1.3f6916p-1f, 0x1.07616cp-2f}};
    const Vector3f expected[] = {
#ifdef PBRT_FLOAT_AS_DOUBLE
        {0x1.92ed15f5bea4bp-1, -0x1.5ba5ab792da8fp-3, 0x1.2fb63b9c95821p-1},
        {-0x1.5b81bc3e3e1bep-1, -0x1.8a39f7f23f15bp-3, 0x1.6adcf47e6877ap-1},
        {-0x1.2b621f2f3e46ap-2, 0x1.61ef2bec1b8e9p-1, 0x1.52546397f39c8p-1},
        {0x1.83d8d0da53794p-3, -0x1.c9dd659512fa7p-2, 0x1.bf95c56942578p-1}
#else
        {0x1.92ed16p-1f, -0x1.5ba5acp-3f, 0x1.2fb63cp-1f},
        {-0x1.5b81bcp-1f, -0x1.8a39f8p-3f, 0x1.6adcf4p-1f},
        {-0x1.2b621ep-2f, 0x1.61ef2cp-1f, 0x1.525464p-1f},
        {0x1.83d8d6p-3f, -0x1.c9dd64p-2f, 0x1.bf95c6p-1f}
#endif
    };
    for (int i = 0; i < 4; ++i) {
        Vector3f w = SampleCosineHemisphere(inputs[i]);
        EXPECT_EQ(expected[i], w);
        EXPECT_GE(w.z, 0);
        EXPECT_NEAR(LengthSquared(w), 1, 1e-6);
    }
}

TEST(Sampling, CosineRimSupport) {
    // At the rim, one last bit of a trigonometric result can change PDF > 0.
    const Point2f inputs[] = {{7.f / 1024, 0}, {57.f / 1024, 0}, {169.f / 1024, 0},
                              {433.f / 512, 0}, {79.f / 512, 1}};
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float expected[] = {0x1.6a09e667f3bcdp-27, 0x1p-26, 0,
                              0x1.6a09e667f3bcdp-27, 0x1.6a09e667f3bcdp-27};
#else
    const Float expected[] = {0x1p-12f, 0x1p-12f, 0, 0x1p-12f, 0x1p-12f};
#endif
    for (int i = 0; i < 5; ++i) {
        Vector3f w = SampleCosineHemisphere(inputs[i]);
        EXPECT_EQ(expected[i], w.z);
        EXPECT_EQ(expected[i] > 0, CosineHemispherePDF(w.z) > 0);
        Point2f d = SampleUniformDiskConcentric(inputs[i]);
        EXPECT_EQ(w.z, SafeSqrt((Float(1) - d.x * d.x) - d.y * d.y));
    }
}

TEST(Sampling, InvertCosineHemisphere) {
    for (Point2f u : Uniform2D(1000)) {
        Vector3f v = SampleCosineHemisphere(u);
        Point2f up = InvertCosineHemisphereSample(v);

        EXPECT_LT(std::abs(u.x - up.x), 1e-3) << "u " << u << " -> " << v << " -> " << up;
        EXPECT_LT(std::abs(u.y - up.y), 1e-3) << "u " << u << " -> " << v << " -> " << up;
    }
}

TEST(Sampling, InvertUniformSphere) {
    for (Point2f u : Uniform2D(1000)) {
        Vector3f v = SampleUniformSphere(u);
        Point2f up = InvertUniformSphereSample(v);

        EXPECT_LT(std::abs(u.x - up.x), 1e-3) << "u " << u << " -> " << v << " -> " << up;
        EXPECT_LT(std::abs(u.y - up.y), 1e-3) << "u " << u << " -> " << v << " -> " << up;
    }
}

TEST(Sampling, InvertUniformTriangle) {
    for (Point2f u : Uniform2D(1000)) {
        pstd::array<Float, 3> b = SampleUniformTriangle(u);
        Point2f up = InvertUniformTriangleSample(b);

        EXPECT_LT(std::abs(u.x - up.x), 1e-3) << "u " << u << " -> " << b[0] << ", "
                                              << b[1] << ", " << b[2] << " -> " << up;
        EXPECT_LT(std::abs(u.y - up.y), 1e-3) << "u " << u << " -> " << b[0] << ", "
                                              << b[1] << ", " << b[2] << " -> " << up;
    }
}

TEST(Sampling, InvertUniformCone) {
    RNG rng;
    for (Point2f u : Uniform2D(1000)) {
        Float cosThetaMax = rng.Uniform<Float>();
        Vector3f v = SampleUniformCone(u, cosThetaMax);
        Point2f up = InvertUniformConeSample(v, cosThetaMax);

        EXPECT_LT(std::abs(u.x - up.x), 1e-3) << "u " << u << " -> " << v << " -> " << up;
        EXPECT_LT(std::abs(u.y - up.y), 1e-3) << "u " << u << " -> " << v << " -> " << up;
    }
}

TEST(Sampling, InvertUniformDiskPolar) {
    for (Point2f u : Uniform2D(1000)) {
        Point2f p = SampleUniformDiskPolar(u);
        Point2f up = InvertUniformDiskPolarSample(p);

        EXPECT_LT(std::abs(u.x - up.x), 1e-3) << "u " << u << " -> " << p << " -> " << up;
        EXPECT_LT(std::abs(u.y - up.y), 1e-3) << "u " << u << " -> " << p << " -> " << up;
    }
}

TEST(Sampling, InvertUniformDiskConcentric) {
    for (Point2f u : Uniform2D(1000)) {
        Point2f p = SampleUniformDiskConcentric(u);
        Point2f up = InvertUniformDiskConcentricSample(p);

        EXPECT_LT(std::abs(u.x - up.x), 1e-3) << "u " << u << " -> " << p << " -> " << up;
        EXPECT_LT(std::abs(u.y - up.y), 1e-3) << "u " << u << " -> " << p << " -> " << up;
    }
}

TEST(Sampling, LinearAndBilinearZeroWeights) {
    // Zero-weight linear sampling falls back to uniform [0, 1).
    EXPECT_EQ(1.f, LinearPDF(0.25f, 0.f, 0.f));
    EXPECT_FLOAT_EQ(0.25f, SampleLinear(0.25f, 0.f, 0.f));
    EXPECT_FLOAT_EQ(0.25f, InvertLinearSample(0.25f, 0.f, 0.f));
    EXPECT_FALSE(IsNaN(SampleLinear(0.f, 0.f, 0.f)));
    EXPECT_FALSE(IsNaN(SampleLinear(1.f, 0.f, 0.f)));

    // All-zero bilinear weights fall back to uniform [0, 1)^2.
    Float zeros[4] = {0.f, 0.f, 0.f, 0.f};
    for (Point2f u : {Point2f(0.f, 0.f), Point2f(0.3f, 0.7f), Point2f(0.99f, 0.01f)}) {
        Point2f p = SampleBilinear(u, zeros);
        EXPECT_FALSE(IsNaN(p.x));
        EXPECT_FALSE(IsNaN(p.y));
        EXPECT_FLOAT_EQ(u.x, p.x);
        EXPECT_FLOAT_EQ(u.y, p.y);
        EXPECT_EQ(1.f, BilinearPDF(p, zeros));

        Point2f up = InvertBilinearSample(p, zeros);
        EXPECT_FALSE(IsNaN(up.x));
        EXPECT_FALSE(IsNaN(up.y));
        EXPECT_FLOAT_EQ(u.x, up.x);
        EXPECT_FLOAT_EQ(u.y, up.y);
    }

    // Degenerate zero-weight edge: w = {0, 0, 1, 1} at u.y = 0 yields p.y = 0,
    // making the conditional x-weights (0, 0).
    Float edgeZero[4] = {0.f, 0.f, 1.f, 1.f};
    Point2f pe = SampleBilinear(Point2f(0.4f, 0.f), edgeZero);
    EXPECT_FALSE(IsNaN(pe.x));
    EXPECT_FALSE(IsNaN(pe.y));
    EXPECT_FLOAT_EQ(0.4f, pe.x);
    EXPECT_FLOAT_EQ(0.f, pe.y);

    Point2f upe = InvertBilinearSample(pe, edgeZero);
    EXPECT_FALSE(IsNaN(upe.x));
    EXPECT_FALSE(IsNaN(upe.y));
    EXPECT_FLOAT_EQ(0.4f, upe.x);
    EXPECT_FLOAT_EQ(0.f, upe.y);
}

TEST(LowDiscrepancy, RadicalInverse) {
    for (int a = 0; a < 1024; ++a) {
        EXPECT_EQ(ReverseBits32(a) * 2.3283064365386963e-10f, RadicalInverse(0, a));
    }
}

TEST(LowDiscrepancy, ScrambledRadicalInverseAtLargeIndices) {
    pstd::pmr::monotonic_buffer_resource arena;
    constexpr uint64_t highBit = uint64_t(1) << 63;
    for (int baseIndex : {0, 1, 2, 6, 20, 127}) {
        int base = Primes[baseIndex];
        DigitPermutation permutation(base, 17, Allocator(&arena));
        uint64_t indices[] = {0, 1, uint64_t(base), highBit - 1, highBit, highBit + 1,
                              UINT64_MAX};
        for (uint64_t index : indices) {
            // Sum each digit's fractional contribution independently. Leading
            // zeros in the index can become nonzero trailing digits.
            double expected = 0, weight = 1;
            uint64_t remaining = index;
            for (int digit = 0; weight > MachineEpsilon; ++digit) {
                weight /= base;
                expected += weight * permutation.Permute(digit, remaining % base);
                remaining /= base;
            }
            Float sample = ScrambledRadicalInverse(baseIndex, index, permutation);
            EXPECT_GE(sample, 0);
            EXPECT_LT(sample, 1);
            EXPECT_NEAR(expected, sample, 32 * MachineEpsilon);
        }
    }
}

TEST(LowDiscrepancy, BlueNoiseTileStratification) {
    for (int instance : {0, 1}) {
        // Each aligned 4x4 block covers 16 strata. Over the complete tile
        // every 16-bit fraction must occur exactly once.
        std::array<bool, 65536> seen{};
        for (int y = 0; y < 256; y += 4)
            for (int x = 0; x < 256; x += 4) {
                unsigned int strata = 0;
                for (int j = 0; j < 4; ++j)
                    for (int i = 0; i < 4; ++i) {
                        Float u = BlueNoiseSample({x + i, y + j}, instance);
                        ASSERT_GE(u, 0);
                        ASSERT_LT(u, 1);
                        int bin = int(65536 * u);
                        ASSERT_EQ(bin, 65536 * u);
                        ASSERT_FALSE(seen[bin]);
                        seen[bin] = true;
                        strata |= 1u << (bin >> 12);
                    }
                ASSERT_EQ(0xffffu, strata);
            }
        EXPECT_EQ(BlueNoiseSample({255, 0}, instance),
                  BlueNoiseSample({-1, 256}, instance));
    }
    EXPECT_NE(BlueNoiseSample({17, 23}, 0), BlueNoiseSample({17, 23}, 1));
}

TEST(Sobol, GeneratorCoversAllIndexBits) {
    for (int dimension : {0, 1, 17, NSobolDimensions - 1}) {
        pstd::span<const uint32_t> columns(SobolMatrices32 + dimension * SobolMatrixSize,
                                           32);
        for (uint32_t index : {0u, 1u, 0x80000000u, 0x92492492u, 0xffffffffu}) {
            uint32_t result = MultiplyGenerator(columns, index);
            if (dimension == 0)
                EXPECT_EQ(ReverseBits32(index), result);
            EXPECT_EQ(std::min<Float>(result * Float(0x1p-32), OneMinusEpsilon),
                      SobolSample(index, dimension, NoRandomizer()));
        }
    }
}

TEST(LowDiscrepancy, SobolFirstDimension) {
    // Make sure first dimension is the regular base 2 radical inverse
    for (int i = 0; i < 8192; ++i) {
        EXPECT_EQ(SobolSample(i, 0, NoRandomizer()),
                  ReverseBits32(i) * 2.3283064365386963e-10f);
    }
}

TEST(Sobol, IntervalToIndex) {
    for (int logRes = 0; logRes < 8; ++logRes) {
        int res = 1 << logRes;
        for (int y = 0; y < res; ++y) {
            for (int x = 0; x < res; ++x) {
                // For each pixel sample.
                bool sawCorner = false;
                for (int s = 0; s < 16; ++s) {
                    uint64_t seqIndex = SobolIntervalToIndex(logRes, s, {x, y});
                    Point2f samp(SobolSample(seqIndex, 0, NoRandomizer()),
                                 SobolSample(seqIndex, 1, NoRandomizer()));
                    Point2f ss(samp[0] * res, samp[1] * res);
                    // Make sure all samples aren't landing at the
                    // lower-left corner.
                    if (ss == Point2f(x, y)) {
                        EXPECT_FALSE(sawCorner)
                            << "Multi corner " << Point2i(x, y) << ", res " << res
                            << ", samp " << s << ", seq index " << seqIndex << ", got "
                            << ss << ", from samp " << samp;
                        sawCorner = true;
                    }
                    // Most of the time, the Sobol sample should be within the
                    // pixel's extent. Due to rounding, it may rarely be at the
                    // upper end of the extent; the check here is written
                    // carefully to only accept points just at the upper limit
                    // but not into the next pixel.
                    EXPECT_TRUE(Point2i(x, y) == Point2i(ss) ||
                                (x == int(ss.x) && Float(y + 1) == ss.y) ||
                                (Float(x + 1) == ss.x && y == int(ss.y)))
                        << "Pixel " << Point2i(x, y) << ", sample " << s << ", got "
                        << ss;
                }
            }
        }
    }
}

TEST(Sobol, IntervalToIndexRandoms) {
    RNG rng;
    for (int i = 0; i < 100000; ++i) {
        int logRes = rng.Uniform<int>(16);
        int res = 1 << logRes;
        int x = rng.Uniform<int>(res), y = rng.Uniform<int>(res);
        int s = rng.Uniform<int>(8192);

        uint64_t seqIndex = SobolIntervalToIndex(logRes, s, {x, y});
        Point2f samp(SobolSample(seqIndex, 0, NoRandomizer()),
                     SobolSample(seqIndex, 1, NoRandomizer()));
        Point2f ss(int(samp[0] * res), int(samp[1] * res));
        // Most of the time, the Sobol sample should be within the
        // pixel's extent. Due to rounding, it may rarely be at the
        // upper end of the extent; the check here is written carefully
        // to only accept points just at the upper limit but not into
        // the next pixel.
        EXPECT_TRUE(Point2i(x, y) == Point2i(ss) ||
                    (x == int(ss.x) && Float(y + 1) == ss.y) ||
                    (Float(x + 1) == ss.x && y == int(ss.y)))
            << "Pixel " << Point2i(x, y) << ", sample " << s << ", got " << ss;
    }
}

TEST(PiecewiseConstant1D, Continuous) {
    PiecewiseConstant1D dist({1.f, 1.f, 2.f, 4.f, 8.f});
    EXPECT_EQ(5, dist.size());

    Float pdf;
    int offset;
    EXPECT_EQ(0., dist.Sample(0., &pdf, &offset));
    EXPECT_FLOAT_EQ(dist.size() * 1. / 16., pdf);
    EXPECT_EQ(0, offset);

    // Right at the boundary between the 4 and the 8 segments.
    EXPECT_FLOAT_EQ(.8, dist.Sample(0.5, &pdf, &offset));

    // Middle of the 8 segment
    EXPECT_FLOAT_EQ(.9, dist.Sample(0.75, &pdf, &offset));
    EXPECT_FLOAT_EQ(dist.size() * 8. / 16., pdf);
    EXPECT_EQ(4, offset);

    EXPECT_FLOAT_EQ(0., dist.Sample(0., &pdf));
    EXPECT_FLOAT_EQ(1., dist.Sample(1., &pdf));
}

TEST(PiecewiseConstant1D, Range) {
    // Sample1DFunction returns upper bounds. For a linear density subtract
    // half a cell's rise to integrate each bin exactly. This removes the
    // first-order shift of the inverse CDF near x=0 while keeping the PDF comparison.
    constexpr int steps = 65536;
    auto values = Sample1DFunction([](Float x) { return 1 + x; }, steps, 4, -1.f, 3.f);
    for (int i = 0; i < steps; ++i) {
        ASSERT_EQ(Float(4 * (i + 1)) / steps, values[i]);
        values[i] -= Float(2) / steps;
    }
    PiecewiseConstant1D dist(values, -1.f, 3.f);
    // p(x) = (1+x) / 8
    // xi = int_{-1}^x p(x) ->
    // xi = 1/16 x^2 + x/8 + 1/16 ->
    // Solve 0 = 1/16 x^2 + x/8 + 1/16 - xi to sample

    for (Float u : Uniform1D(100)) {
        Float pd;
        Float xd = dist.Sample(u, &pd);

        Float t0, t1;
        ASSERT_TRUE(Quadratic(1. / 16., 1. / 8., 1. / 16 - u, &t0, &t1));
        Float xa = (t0 >= -1 && t0 <= 3) ? t0 : t1;
        Float pa = (1 + xa) / 8;

        EXPECT_LT(std::abs(xd - xa) / std::abs(xa), 2e-3) << xd << " vs " << xa;
        EXPECT_LT(std::abs(pd - pa) / pa, 2e-3) << pd << " vs " << pa;
    }
}

TEST(PiecewiseConstant1D, InverseUniform) {
    std::vector<Float> values = {Float(1), Float(1), Float(1)};

    PiecewiseConstant1D dist(values);
    EXPECT_EQ(0, *dist.Invert(0));
    EXPECT_EQ(0.5, *dist.Invert(0.5));
    EXPECT_EQ(0.75, *dist.Invert(0.75));

    PiecewiseConstant1D dist2(values, -1, 3);
    EXPECT_EQ(0, *dist2.Invert(-1));
    EXPECT_EQ(0.25, *dist2.Invert(0));
    EXPECT_EQ(0.5, *dist2.Invert(1));
    EXPECT_EQ(0.75, *dist2.Invert(2));
    EXPECT_EQ(1, *dist2.Invert(3));
}

TEST(PiecewiseConstant1D, InverseGeneral) {
    std::vector<Float> values = {Float(0), Float(0.25), Float(0.5), Float(0.25)};

    PiecewiseConstant1D dist(values);
    EXPECT_EQ(0, *dist.Invert(0));
    EXPECT_EQ(1, *dist.Invert(1));
    EXPECT_EQ(0.25, *dist.Invert(0.5));
    EXPECT_EQ(0.5, *dist.Invert(0.625));
    EXPECT_EQ(0.75, *dist.Invert(0.75));
    EXPECT_FLOAT_EQ(0.825, *dist.Invert(0.825));

    PiecewiseConstant1D dist2(values, -1, 3);
    EXPECT_EQ(0, *dist2.Invert(-1));
    EXPECT_EQ(1, *dist2.Invert(3));
    EXPECT_EQ(0.25, *dist2.Invert(Lerp(0.5, -1, 3)));
    EXPECT_EQ(0.5, *dist2.Invert(Lerp(0.625, -1, 3)));
    EXPECT_EQ(0.75, *dist2.Invert(Lerp(0.75, -1, 3)));
    EXPECT_FLOAT_EQ(0.825, *dist2.Invert(Lerp(0.825, -1, 3)));
}

TEST(PiecewiseConstant1D, InverseRandoms) {
    std::vector<Float> values = {Float(0), Float(1.25), Float(0.5), Float(0.25),
                                 Float(3.7)};

    PiecewiseConstant1D dist(values);
    for (Float u : Uniform1D(100)) {
        Float v = dist.Sample(u);
        auto inv = dist.Invert(v);
        ASSERT_TRUE(inv.has_value());
        Float err = std::min(std::abs(*inv - u), std::abs(*inv - u) / u);
        EXPECT_LT(err, 1e-4) << "u " << u << " vs inv " << *inv;
    }

    PiecewiseConstant1D dist2(values, -1, 3);
    for (Float u : Uniform1D(100)) {
        Float v = dist.Sample(u);
        auto inv = dist.Invert(v);
        ASSERT_TRUE(inv.has_value());
        Float err = std::min(std::abs(*inv - u), std::abs(*inv - u) / u);
        EXPECT_LT(err, 1e-4) << "u " << u << " vs inv " << *inv;
    }
}

TEST(PiecewiseConstant1D, Integral) {
    std::vector<Float> values{Float(1), Float(0.5), Float(0), Float(0.25)};

    PiecewiseConstant1D dist(values);
    EXPECT_EQ(0.4375f, dist.Integral());

    PiecewiseConstant1D dist2(values, 0, 4);
    EXPECT_EQ(1.75f, dist2.Integral());

    PiecewiseConstant1D dist3(values, -3, 5);
    EXPECT_EQ(3.5f, dist3.Integral());
}

TEST(PiecewiseConstant2D, RoundedCellBoundaries) {
    // As in v4 the sampled offset and the rounded UV need not name the same cell.
    for (int n : {3, 4, 65}) {
        std::vector<Float> weights(n, 0);
        weights[1] = 1;
        Float u = n == 3 ? Float(0.25) : OneMinusEpsilon;
        for (int axis : {0, 1}) {
            PiecewiseConstant2D d(weights, axis == 0 ? n : 1, axis == 1 ? n : 1);
            Float pdf;
            Point2i cell;
            Point2f uv = d.Sample({u, u}, &pdf, &cell);
            EXPECT_EQ(1, cell[axis]);
            EXPECT_EQ((1 + u) / n, uv[axis]);
            EXPECT_EQ(1 / (Float(1) / n), pdf);
            EXPECT_EQ(n == 3 ? pdf : Float(0), d.PDF(uv));
        }
    }
    std::vector<Float> values = {3, 4, 6, 0};
    PiecewiseConstant2D grid(values, 2, 2);
    Float pdf;
    Point2f p = grid.Sample({0.125f, 0.125f}, &pdf);
    EXPECT_EQ((Float(3) / 3.5f) * (Float(3.5f) / 3.25f), pdf);
    EXPECT_EQ(Float(3) / 3.25f, grid.PDF(p));
}

TEST(PiecewiseConstant2D, InverseUniform) {
    std::vector<Float> values = {Float(1), Float(1), Float(1),
                                 Float(1), Float(1), Float(1)};

    PiecewiseConstant2D dist(values, 3, 2);
    EXPECT_EQ(Point2f(0, 0), *dist.Invert(Point2f(0, 0)));
    EXPECT_EQ(Point2f(1, 1), *dist.Invert(Point2f(1, 1)));
    EXPECT_EQ(Point2f(0.5, 0.5), *dist.Invert(Point2f(0.5, 0.5)));
    EXPECT_EQ(Point2f(0.25, 0.75), *dist.Invert(Point2f(0.25, 0.75)));

    Bounds2f domain(Point2f(-1, -0.5), Point2f(3, 1.5));
    PiecewiseConstant2D dist2(values, 3, 2, domain);
    EXPECT_EQ(Point2f(0, 0), *dist2.Invert(domain.Lerp(Point2f(0, 0))));
    EXPECT_EQ(Point2f(1, 1), *dist2.Invert(domain.Lerp(Point2f(1, 1))));
    EXPECT_EQ(Point2f(0.5, 0.5), *dist2.Invert(domain.Lerp(Point2f(0.5, 0.5))));
    EXPECT_EQ(Point2f(0.25, 0.75), *dist2.Invert(domain.Lerp(Point2f(0.25, 0.75))));
}

TEST(PiecewiseConstant2D, InverseRandoms) {
    int nx = 4, ny = 5;
    std::vector<Float> values;
    RNG rng;
    for (int i = 0; i < nx * ny; ++i)
        values.push_back(rng.Uniform<Float>());

    PiecewiseConstant2D dist(values, nx, ny);
    for (Point2f u : Uniform2D(100)) {
        Point2f v = dist.Sample(u);
        auto inv = dist.Invert(v);
        ASSERT_TRUE(inv.has_value());
        Point2f err(
            std::min(std::abs((*inv)[0] - u[0]), std::abs((*inv)[0] - u[0]) / u[0]),
            std::min(std::abs((*inv)[1] - u[1]), std::abs((*inv)[1] - u[1]) / u[1]));
        EXPECT_LT(err.x, 1e-4) << "u.x " << u.x << " vs inv " << inv->x << " at " << v.x;
        EXPECT_LT(err.y, 1e-4) << "u.y " << u.y << " vs inv " << inv->y << " at " << v.y;
    }

    Bounds2f domain(Point2f(-1, -0.5), Point2f(3, 1.5));
    PiecewiseConstant2D dist2(values, nx, ny, domain);
    for (Point2f u : Uniform2D(100, 235351)) {
        Point2f v = dist2.Sample(u);
        auto inv = dist2.Invert(v);
        ASSERT_TRUE(inv.has_value());
        Point2f err(
            std::min(std::abs((*inv)[0] - u[0]), std::abs((*inv)[0] - u[0]) / u[0]),
            std::min(std::abs((*inv)[1] - u[1]), std::abs((*inv)[1] - u[1]) / u[1]));
        EXPECT_LT(err.x, 1e-4) << "u.x " << u.x << " vs inv " << inv->x << " at " << v.x;
        EXPECT_LT(err.y, 1e-4) << "u.y " << u.y << " vs inv " << inv->y << " at " << v.y;
    }
}

TEST(PiecewiseConstant2D, FromFuncLInfinity) {
    auto f = [](Float x, Float y) { return x * x * y; };
    auto values = Sample2DFunction(f, 4, 2, 1, Bounds2f(Point2f(0, 0), Point2f(1, 1)));
    PiecewiseConstant2D dSampled(values, 4, 2);

    std::vector<Float> exact = {
        Float(Sqr(0.25) * Float(0.5)), Float(Sqr(0.5) * Float(0.5)),
        Float(Sqr(0.75) * Float(0.5)), Float(Sqr(1) * Float(0.5)),
        Float(Sqr(0.25) * Float(1)),   Float(Sqr(0.5) * Float(1)),
        Float(Sqr(0.75) * Float(1)),   Float(Sqr(1) * Float(1))};
    PiecewiseConstant2D dExact(exact, 4, 2);
    PiecewiseConstant2D::TestCompareDistributions(dSampled, dExact);
}

TEST(PiecewiseConstant2D, Integral) {
    std::vector<Float> values{Float(1), Float(2), Float(0), Float(7),
                              Float(3), Float(1), Float(2), Float(0)};

    PiecewiseConstant2D dist(values, 4, 2);
    EXPECT_EQ(2, dist.Integral());

    PiecewiseConstant2D dist2(values, 2, 4);
    EXPECT_EQ(2, dist2.Integral());

    PiecewiseConstant2D dist3(values, 4, 2, Bounds2f(Point2f(0, 0), Point2f(4, 2)));
    EXPECT_EQ(16, dist3.Integral());

    PiecewiseConstant2D dist4(values, 4, 2, Bounds2f(Point2f(-1, 0), Point2f(0, 4)));
    EXPECT_EQ(8, dist4.Integral());
}

#ifndef PBRT_FLOAT_AS_DOUBLE
// First medium vertex in fog_tri_single, v4 CPU. The shadow RNG hashes
// the ray direction, so an approximate barycentric comparison is not enough.
TEST(Sampling, TriangleMediumVertex) {
    pstd::array<Point3f, 3> v = {{-2, 2.4f, 4}, {1, 2.4f, 4}, {1, 2.4f, 6}};
    Float pdf;
    auto b = SampleSphericalTriangle(v, {-.533063114f, .232054368f, 1.30021596f},
                                     {.360257745f, .658791959f}, &pdf);
    EXPECT_EQ(0.579846144f, b[0]);
    EXPECT_EQ(0.20503065f, b[1]);
    EXPECT_EQ(0.215123191f, b[2]);
    EXPECT_EQ(10.0406332f, pdf);
}

// MPFR references round each operation to binary32, including asin of
// each half-chord. The obtuse angle is at vertex 1, then at vertex 2.
TEST(Sampling, TriangleHalfChordRounding) {
    pstd::array<Point3f, 3> v = {{-2, 2.4f, 4}, {1, 2.4f, 4}, {1, 2.4f, 6}};
    Float pdf;
    auto b = SampleSphericalTriangle(v, {-.996663392f, -.305417091f, 6.63747692f},
                                     {.512646735f, .173174515f}, &pdf);
    EXPECT_EQ(0x1.d0788cp-3f, b[0]);
    EXPECT_EQ(0x1.063a2ap-1f, b[1]);
    EXPECT_EQ(0x1.0b4f66p-2f, b[2]);
    EXPECT_EQ(0x1.638016p+2f, pdf);
    b = SampleSphericalTriangle(v, {-.782828867f, -.317724258f, 2.02891541f},
                                {.791018128f, .267517418f}, &pdf);
    EXPECT_EQ(0x1.24b898p-3f, b[0]);
    EXPECT_EQ(0x1.0bbc30p-1f, b[1]);
    EXPECT_EQ(0x1.562b54p-2f, b[2]);
    EXPECT_EQ(0x1.c74c44p+2f, pdf);
}
#endif

TEST(Sampling, SphericalTriangle) {
    int count = 1024 * 1024;
    pstd::array<Point3f, 3> v = {Point3f(4, 1, 1), Point3f(-10, 3, 3),
                                 Point3f(-2, -8, 10)};
    Float A = 0.5 * Length(Cross(v[1] - v[0], v[2] - v[0]));
    Vector3f N = Normalize(Cross(v[1] - v[0], v[2] - v[0]));
    Point3f p(.5, -.4, .7);

    // Integrate this function over the projection of the triangle given by
    // |v| at the unit sphere surrounding |p|.
    auto f = [](Point3f p) { return p.x * p.y * p.z; };

    Float sphSum = 0, areaSum = 0;
    for (int i = 0; i < count; ++i) {
        Point2f u(RadicalInverse(0, i), RadicalInverse(1, i));

        Float pdf;
        pstd::array<Float, 3> bs = SampleSphericalTriangle(v, p, u, &pdf);
        Point3f pTri = bs[0] * v[0] + bs[1] * v[1] + bs[2] * v[2];
        sphSum += f(pTri) / pdf;

        pstd::array<Float, 3> ba = SampleUniformTriangle(u);
        pdf = 1 / A;
        pTri = ba[0] * v[0] + ba[1] * v[1] + (1 - ba[0] - ba[1]) * v[2];
        areaSum +=
            f(pTri) * AbsDot(N, Normalize(pTri - p)) / (pdf * DistanceSquared(p, pTri));
    }
    Float sphInt = sphSum / count;
    Float areaInt = areaSum / count;

    EXPECT_LT(std::abs(areaInt - sphInt), 1e-3);
}

TEST(Sampling, SphericalTriangleInverse) {
    RNG rng;
    auto rp = [&rng](Float low = -10, Float high = 10) {
        return Point3f(Lerp(rng.Uniform<Float>(), low, high),
                       Lerp(rng.Uniform<Float>(), low, high),
                       Lerp(rng.Uniform<Float>(), low, high));
    };

    for (int i = 0; i < 100; ++i) {
        pstd::array<Point3f, 3> v = {rp(), rp(), rp()};
        Point3f p = rp(-1, 1);
        if (SphericalTriangleArea(Normalize(v[0] - p), Normalize(v[1] - p),
                                  Normalize(v[2] - p)) < 5e-3)
            continue;

        for (int j = 0; j < 100; ++j) {
            Float pdf;
            Point2f u(rng.Uniform<Float>(), rng.Uniform<Float>());
            pstd::array<Float, 3> bs = SampleSphericalTriangle(v, p, u, &pdf);

            Point3f pTri = bs[0] * v[0] + bs[1] * v[1] + bs[2] * v[2];

            Point2f ui = InvertSphericalTriangleSample(v, p, Normalize(pTri - p));

            auto err = [](Float a, Float ref) {
                if (ref < 0.05f)
                    return std::abs(a - ref);
                else
                    return std::abs((a - ref) / ref);
            };
            // The tolerance has to be fairly high, unfortunately...
            EXPECT_LT(std::abs(ui[0] - u[0]), 0.025f) << u << " vs inverse " << ui;
            EXPECT_LT(err(ui[1], u[1]), 0.005f) << u << " vs inverse " << ui;
        }
    }
}

TEST(Sampling, SphericalQuad) {
    int count = 1024 * 1024;
    pstd::array<Point3f, 4> v = {Point3f(4, 1, 1), Point3f(6, 1, -2), Point3f(4, 4, 1),
                                 Point3f(6, 4, -2)};
    Float A = Length(v[0] - v[1]) * Length(v[0] - v[2]);
    Vector3f N = Normalize(Cross(v[1] - v[0], v[2] - v[0]));
    Point3f p(.5, -.4, .7);

    // Integrate this function over the projection of the quad given by
    // |v| at the unit sphere surrounding |p|.
    auto f = [](Point3f p) { return p.x * p.y * p.z; };

    Float sphSum = 0, areaSum = 0;
    for (Point2f u : Hammersley2D(count)) {
        Float pdf;
        Point3f pq = SampleSphericalRectangle(p, v[0], v[1] - v[0], v[2] - v[0], u, &pdf);
        sphSum += f(pq) / pdf;

        pq = Lerp(u[1], Lerp(u[0], v[0], v[1]), Lerp(u[0], v[2], v[3]));
        pdf = 1 / A;
        areaSum += f(pq) * AbsDot(N, Normalize(pq - p)) / (pdf * DistanceSquared(p, pq));
    }
    Float sphInt = sphSum / count;
    Float areaInt = areaSum / count;

    EXPECT_LT(std::abs(areaInt - sphInt), 1e-3)
        << "area " << areaInt << " sph " << sphInt;
}

TEST(Sampling, SphericalQuadInverse) {
#if 0
    LOG(WARNING) << "bits " << int(FloatToBits(0.00026721583f) - FloatToBits(0.00026713056f));
    {
    Point3f p( 5.5154743, -6.8645816, -1.2982006), s(6, 1, -2);
    Vector3f ex( 0, 3, 0), ey( -2, 0, 3);
    Point2f u(0.031906128, 0.82836914);

    Point3f pq = SampleSphericalRectangle(p, s, ex, ey, u);
    Point2f ui = InvertSphericalRectangleSample(p, s, ex, ey, pq);
    EXPECT_EQ(u, ui);
    }

    {
        Point3f p(-1.8413692, 3.8777208, 9.158957), s( 6, 4, -2);
        Vector3f ex(0, -3, 0), ey( -2, 0, 3);
        Point2f u (0.11288452, 0.40319824 );
        Point3f pq = SampleSphericalRectangle(p, s, ex, ey, u);
        Point2f ui = InvertSphericalRectangleSample(p, s, ex, ey, pq);
        EXPECT_EQ(u, ui);
    }
//CO    return;
#endif

    int count = 64 * 1024;
    Point3f v[2][2] = {{Point3f(4, 1, 1), Point3f(6, 1, -2)},
                       {Point3f(4, 4, 1), Point3f(6, 4, -2)}};

    RNG rng;
    int nTested = 0;
    for (Point2f u : Hammersley2D(count)) {
        int a = rng.Uniform<int>() & 1, b = rng.Uniform<int>() & 1;

        Point3f p(Lerp(rng.Uniform<Float>(), -10, 10),
                  Lerp(rng.Uniform<Float>(), -10, 10),
                  Lerp(rng.Uniform<Float>(), -10, 10));
        Float pdf;
        Point3f pq = SampleSphericalRectangle(p, v[a][b], v[!a][b] - v[a][b],
                                              v[a][!b] - v[a][b], u, &pdf);

        Float solidAngle = 1 / pdf;
        if (solidAngle < .01)
            continue;
        ++nTested;
        Point2f ui = InvertSphericalRectangleSample(p, v[a][b], v[!a][b] - v[a][b],
                                                    v[a][!b] - v[a][b], pq);

        auto err = [](Float a, Float ref) {
            if (ref < 1e-2)
                return std::abs(a - ref);
            else
                return std::abs((a - ref) / ref);
        };
        // The tolerance has to be fairly high, unfortunately...
        // FIXME: super high for now to find the really bad cases...
        EXPECT_LT(err(ui[0], u[0]), 0.01)
            << u << " vs inverse " << ui << ", solid angle " << 1 / pdf;
        EXPECT_LT(err(ui[1], u[1]), 0.01)
            << u << " vs inverse " << ui << ", solid angle " << 1 / pdf;
    }
    EXPECT_GT(nTested, count / 2);
}

TEST(Sampling, SmoothStep) {
    Float start = SampleSmoothStep(0, 10, 20);
    // Fairly high slop since lots of values close to the start are close
    // to zero.
    EXPECT_LT(std::abs(start - 10), .1) << start;

    Float end = SampleSmoothStep(1, -10, -5);
    EXPECT_LT(std::abs(end - -5), 1e-5) << end;

    Float mid = SampleSmoothStep(0.5, 0, 1);
    // Solved this numericalla in Mathematica.
    EXPECT_LT(std::abs(mid - 0.733615), 1e-5) << mid;

    for (Float u : Uniform1D(1000)) {
        Float x = SampleSmoothStep(u, -3, 5);
        Float ratio = SmoothStep(x, -3, 5) / SmoothStepPDF(x, -3, 5);
        // SmoothStep over [-3,5] integrates to 4.
        EXPECT_LT(std::abs(ratio - 4), 1e-5) << ratio;

        auto checkErr = [](Float a, Float b) {
            Float err;
            if (std::min(std::abs(a), std::abs(b)) < 1e-2)
                err = std::abs(a - b);
            else
                err = std::abs(2 * (a - b) / (a + b));
            return err > 1e-2;
        };
        EXPECT_FALSE(checkErr(u, InvertSmoothStepSample(x, -3, 5)));
    }

    auto ss = [](Float v) { return SmoothStep(v, 0, 1); };
    auto values = Sample1DFunction(ss, 1024, 64 * 1024, 0.f, 1.f);
    PiecewiseConstant1D distrib(values);
    for (Float u : Uniform1D(100, 62351)) {
        Float cx = SampleSmoothStep(u, 0, 1);
        Float cp = SmoothStepPDF(cx, 0, 1);

        Float dp;
        Float dx = distrib.Sample(u, &dp);
        EXPECT_LT(std::abs(cx - dx), 3e-3)
            << "Closed form = " << cx << ", distrib = " << dx;
        EXPECT_LT(std::abs(cp - dp), 3e-3)
            << "Closed form PDF = " << cp << ", distrib PDF = " << dp;
    }
}

TEST(Sampling, Linear) {
    int nBuckets = 32;
    std::vector<int> buckets(nBuckets, 0);

    int ranges[][2] = {{0, 1}, {1, 2}, {5, 50}, {100, 0}, {75, 50}};
    for (const auto r : ranges) {
        Float f0 = r[0], f1 = r[1];
        int nSamples = 1000000;
        for (int i = 0; i < nSamples; ++i) {
            Float u = (i + .5) / nSamples;
            Float t = SampleLinear(u, f0, f1);
            ++buckets[std::min<int>(t * nBuckets, nBuckets - 1)];
        }

        for (int i = 0; i < nBuckets; ++i) {
            int expected =
                Lerp(Float(i) / (nBuckets - 1), buckets[0], buckets[nBuckets - 1]);
            EXPECT_GE(buckets[i], .99 * expected);
            EXPECT_LE(buckets[i], 1.01 * expected);
        }
    }

    auto lin = [](Float v) { return 1 + 3 * v; };
    auto values = Sample1DFunction(lin, 1024, 64 * 1024, 0.f, 1.f);
    PiecewiseConstant1D distrib(values);
    for (Float u : Uniform1D(100)) {
        Float cx = SampleLinear(u, 1, 4);
        Float cp = LinearPDF(cx, 1, 4);

        Float dp;
        Float dx = distrib.Sample(u, &dp);
        EXPECT_LT(std::abs(cx - dx), 3e-3)
            << "Closed form = " << cx << ", distrib = " << dx;
        EXPECT_LT(std::abs(cp - dp), 3e-3)
            << "Closed form PDF = " << cp << ", distrib PDF = " << dp;
    }

    RNG rng;
    for (Float u : Uniform1D(100)) {
        Float low = rng.Uniform<Float>() * 10;
        Float high = rng.Uniform<Float>() * 10;
        if (low < high)
            pstd::swap(low, high);
        Float x = SampleLinear(u, low, high);

        auto checkErr = [](Float a, Float b) {
            Float err;
            if (std::min(std::abs(a), std::abs(b)) < 1e-2)
                err = std::abs(a - b);
            else
                err = std::abs(2 * (a - b) / (a + b));
            return err > 1e-2;
        };

        EXPECT_FALSE(checkErr(u, InvertLinearSample(x, low, high)))
            << " u = " << u << " -> x " << x << " -> " << InvertLinearSample(x, low, high)
            << " (over " << low << " - " << high;
    }
}

TEST(Sampling, Tent) {
    // Make sure stratification is preserved at the midpoint of the
    // sampling domain.
    Float dist = std::abs(SampleTent(.501, 1) - SampleTent(.499, 1));
    EXPECT_LT(dist, .01);

    Float rad[] = {Float(1), Float(2.5), Float(.125)};
    RNG rng;
    for (Float radius : rad) {
        auto tent = [&](Float x) { return std::max<Float>(0, 1 - std::abs(x) / radius); };

        auto values = Sample1DFunction(tent, 8192, 64, -radius, radius);
        PiecewiseConstant1D distrib(values, -radius, radius);
        for (int i = 0; i < 100; ++i) {
            Float u = rng.Uniform<Float>();
            Float tx = SampleTent(u, radius);
            Float tp = TentPDF(tx, radius);

            Float dp;
            Float dx = distrib.Sample(u, &dp);
            EXPECT_LT(std::abs(tx - dx), 3e-3)
                << "Closed form = " << tx << ", distrib = " << dx;
            EXPECT_LT(std::abs(tp - dp), 3e-3)
                << "Closed form PDF = " << tp << ", distrib PDF = " << dp;

            auto checkErr = [](Float a, Float b) {
                Float err;
                if (std::min(std::abs(a), std::abs(b)) < 1e-2)
                    err = std::abs(a - b);
                else
                    err = std::abs(2 * (a - b) / (a + b));
                return err > 1e-2;
            };
            EXPECT_FALSE(checkErr(u, InvertTentSample(tx, radius)))
                << "u " << u << " radius " << radius << " x " << tx << " inverse "
                << InvertTentSample(tx, radius);
        }
    }
}

TEST(Sampling, CatmullRom) {
    std::vector<Float> nodes = {Float(0), Float(.1), Float(.4), Float(.88), Float(1)};
    std::vector<Float> values = {Float(0), Float(5), Float(2), Float(10), Float(5)};
    std::vector<Float> cdf(values.size());

    IntegrateCatmullRom(nodes, values, pstd::span<Float>(cdf));

    auto cr = [&](Float v) { return CatmullRom(nodes, values, v); };
    PiecewiseConstant1D distrib(Sample1DFunction(cr, 8192, 1024, 0.f, 1.f));
    for (Float u : Uniform1D(100)) {
        Float cp;
        Float cx = SampleCatmullRom(nodes, values, cdf, u, nullptr, &cp);

        Float dp;
        Float dx = distrib.Sample(u, &dp);
        EXPECT_LT(std::abs(cx - dx), 3e-3)
            << "Closed form = " << cx << ", distrib = " << dx;
        EXPECT_LT(std::abs(cp - dp), 3e-3)
            << "Closed form PDF = " << cp << ", distrib PDF = " << dp;
    }
}

TEST(Sampling, Bilinear) {
    RNG rng;
    Float quads[][4] = {{0, .5, 1.3, 4.7}, {1, 1, 1, 1}, {11, .25, 1, 20}};
    for (const auto v : quads) {
        auto bilerp = [&](Float x, Float y) {
            return ((1 - x) * (1 - y) * v[0] + x * (1 - y) * v[1] + (1 - x) * y * v[2] +
                    x * y * v[3]);
        };

        // Bound the cell-maximum discretization error for the FP64 sample set.
        int res = sizeof(Float) == sizeof(double) ? 2048 : 1024;
        auto values = Sample2DFunction(bilerp, res, res, 16,
                                       Bounds2f(Point2f(0, 0), Point2f(1, 1)));
        PiecewiseConstant2D distrib(values, res, res);
        for (Point2f u : Uniform2D(100)) {
            Point2f pb = SampleBilinear(u, {v, 4});
            Float bp = BilinearPDF(pb, {v, 4});

            Float dp;
            Point2f pd = distrib.Sample(u, &dp);
            EXPECT_LT(std::abs(pb[0] - pd[0]), 3e-3)
                << "X: Closed form = " << pb[0] << ", distrib = " << pd[0];
            EXPECT_LT(std::abs(pb[1] - pd[1]), 3e-3)
                << "Y: Closed form = " << pb[1] << ", distrib = " << pd[1];
            EXPECT_LT(std::abs(bp - dp), 3e-3)
                << "Closed form PDF = " << bp << ", distrib PDF = " << dp;

            // Check InvertBilinear...
            Point2f up = InvertBilinearSample(pb, {v, 4});
            EXPECT_LT(std::abs(up[0] - u[0]), 3e-3)
                << "Invert failure: u[0] = " << u[0] << ", p = " << pb[0]
                << ", up = " << up[0];
            EXPECT_LT(std::abs(up[1] - u[1]), 3e-3)
                << "Invert failure: u[1] = " << u[1] << ", p = " << pb[1]
                << ", up = " << up[1];
        }
    }
}

TEST(Sampling, Logistic) {
    Float params[][3] = {{1., -Pi, Pi}, {5, 0, 3}, {.25, -5, -3}};
    for (const auto p : params) {
        Float s = p[0], a = p[1], b = p[2];
        auto logistic = [&](Float v) { return TrimmedLogistic(v, s, a, b); };

        auto values = Sample1DFunction(logistic, 8192, 16, a, b);
        PiecewiseConstant1D distrib(values, a, b);
        for (Float u : Uniform1D(100)) {
            Float cx = SampleTrimmedLogistic(u, s, a, b);
            Float cp = TrimmedLogisticPDF(cx, s, a, b);

            Float dp;
            Float dx = distrib.Sample(u, &dp);
            EXPECT_LT(std::abs(cx - dx), 3e-3)
                << "Closed form = " << cx << ", distrib = " << dx;
            EXPECT_LT(std::abs(cp - dp), 3e-3)
                << "Closed form PDF = " << cp << ", distrib PDF = " << dp;

            auto checkErr = [](Float a, Float b) {
                Float err;
                if (std::min(std::abs(a), std::abs(b)) < 1e-2)
                    err = std::abs(a - b);
                else
                    err = std::abs(2 * (a - b) / (a + b));
                return err > 1e-2;
            };
            EXPECT_FALSE(checkErr(u, InvertTrimmedLogisticSample(cx, s, a, b)))
                << "u = " << u << " -> x = " << cx << " -> ... "
                << InvertTrimmedLogisticSample(cx, s, a, b);
        }
    }
}

TEST(Sampling, TrimmedExponential) {
    Float params[][3] = {{1., 2.}, {5, 10}, {.25, 20}};
    for (const auto p : params) {
        Float c = p[0], xMax = p[1];
        auto exp = [&](Float x) { return std::exp(-c * x); };

        auto values = Sample1DFunction(exp, 32768, 16, 0, xMax);
        PiecewiseConstant1D distrib(values, 0, xMax);
        for (Float u : Uniform1D(100)) {
            Float cx = SampleTrimmedExponential(u, c, xMax);
            Float cp = TrimmedExponentialPDF(cx, c, xMax);

            Float dp;
            Float dx = distrib.Sample(u, &dp);
            EXPECT_LT(std::abs(cx - dx), 1e-2)
                << "Closed form = " << cx << ", distrib = " << dx;
            EXPECT_LT(std::abs(cp - dp), 1e-2)
                << "Closed form PDF = " << cp << ", distrib PDF = " << dp;

            auto checkErr = [](Float a, Float b) {
                Float err;
                if (std::min(std::abs(a), std::abs(b)) < 1e-2)
                    err = std::abs(a - b);
                else
                    err = std::abs(2 * (a - b) / (a + b));
                return err > 1e-2;
            };
            EXPECT_FALSE(checkErr(u, InvertTrimmedExponentialSample(cx, c, xMax)))
                << "u = " << u << " -> x = " << cx << " -> ... "
                << InvertTrimmedExponentialSample(cx, c, xMax);
        }
    }
}

TEST(Sampling, Normal) {
    Float params[][2] = {{0., 1.}, {-.5, .8}, {.25, .005}, {3.6, 1.6}};
    for (const auto p : params) {
        Float mu = p[0], sigma = p[1];
        auto normal = [&](Float x) {
            return 1 / std::sqrt(2 * Pi * sigma * sigma) *
                   std::exp(-Sqr(x - mu) / (2 * sigma * sigma));
        };
        auto values = Sample1DFunction(normal, 8192, 16, mu - 7 * sigma, mu + 7 * sigma);
        PiecewiseConstant1D distrib(values, mu - 7 * sigma, mu + 7 * sigma);

        for (Float u : Uniform1D(100)) {
            Float cx = SampleNormal(u, mu, sigma);
            Float cp = NormalPDF(cx, mu, sigma);

            Float dp;
            Float dx = distrib.Sample(u, &dp);
            EXPECT_LT(std::abs(cx - dx), 3e-3)
                << "Closed form = " << cx << ", distrib = " << dx;
            EXPECT_LT(std::abs(cp - dp) / dp, .025)
                << "Closed form PDF = " << cp << ", distrib PDF = " << dp;

            auto checkErr = [](Float a, Float b) {
                Float err;
                if (std::min(std::abs(a), std::abs(b)) < 1e-2)
                    err = std::abs(a - b);
                else
                    err = std::abs(2 * (a - b) / (a + b));
                return err > 1e-2;
            };
            EXPECT_FALSE(checkErr(u, InvertNormalSample(cx, mu, sigma)))
                << " u " << u << " -> x = " << cx << " -> "
                << InvertNormalSample(cx, mu, sigma) << " with mu " << mu << " and sigma "
                << sigma;
        }
    }
}

TEST(VarianceEstimator, Zero) {
    VarianceEstimator<Float> ve;
    for (int i = 0; i < 100; ++i)
        ve.Add(10.);
    EXPECT_EQ(ve.Variance(), 0);
}

TEST(VarianceEstimator, VsClosedForm) {
    VarianceEstimator<double> ve;
    int count = 10000;
    double sum = 0;
    for (Float u : Stratified1D(count)) {
        Float v = Lerp(u, -1, 1);
        ve.Add(v);
        sum += v;
    }

    // f(x) = 0, random variables x_i uniform in [-1,1] ->
    // variance is E[x^2] on [-1,1] == 1/3
    Float err = std::abs(ve.Variance() - 1. / 3.);
    EXPECT_LT(err, 1e-3) << ve.Variance();

    err = std::abs((sum / count - ve.Mean()) / (sum / count));
    EXPECT_LT(err, 1e-5);
}

TEST(VarianceEstimator, Merge) {
    int n = 16;
    std::vector<VarianceEstimator<double>> ve(n);

    RNG rng;
    int count = 10000;
    double sum = 0;
    for (Float u : Stratified1D(count)) {
        Float v = Lerp(u, -1, 1);
        int index = rng.Uniform<int>(ve.size());
        ve[index].Add(v);
        sum += v;
    }

    VarianceEstimator<double> veFinal;
    for (const auto &v : ve)
        veFinal.Merge(v);

    // f(x) = 0, random variables x_i uniform in [-1,1] ->
    // variance is E[x^2] on [-1,1] == 1/3
    Float err = std::abs(veFinal.Variance() - 1. / 3.);
    EXPECT_LT(err, 1e-3) << veFinal.Variance();

    err = std::abs((sum / count - veFinal.Mean()) / (sum / count));
    EXPECT_LT(err, 1e-5);
}

TEST(VarianceEstimator, MergeTwo) {
    VarianceEstimator<double> ve[2], veBoth;

    int index = 0;
    for (Float u : Stratified1D(1000)) {
        if (index++ < 400)
            ve[0].Add(u * u * u);
        else
            ve[1].Add(u * u * u);
        veBoth.Add(u * u * u);
    }

    ve[0].Merge(ve[1]);

    Float meanErr = std::abs(ve[0].Mean() - veBoth.Mean()) / veBoth.Mean();
    EXPECT_LT(meanErr, 1e-5);

    Float varError = std::abs(ve[0].Variance() - veBoth.Variance()) / veBoth.Variance();
    EXPECT_LT(varError, 1e-5);
}

TEST(WeightedReservoir, Basic) {
    RNG rng;
    constexpr int n = 16;
    float weights[n];
    for (int i = 0; i < n; ++i)
        weights[i] = .05 + Sqr(rng.Uniform<Float>());

    std::atomic<int> count[n] = {};
    int64_t nTrials = 1000000;
    ParallelFor(0, nTrials, [&](int64_t start, int64_t end) {
#ifdef PBRT_IS_MSVC
        // MSVC2019 doesn't seem to capture this as constexpr...
        constexpr int n = 16;
#endif
        RNG rng(3 * start);
        int localCount[n] = {};

        for (int64_t i = start; i < end; ++i) {
            WeightedReservoirSampler<int> wrs(i);
            int perm[n];
            for (int j = 0; j < n; ++j)
                perm[j] = j;

            for (int j = 0; j < n; ++j) {
                int index = perm[j];
                wrs.Add(index, weights[index]);
            }

            int index = wrs.GetSample();
            ASSERT_TRUE(index >= 0 && index < n);
            ++localCount[index];
        }

        for (int i = 0; i < n; ++i)
            count[i] += localCount[i];
    });

    Float sumW = std::accumulate(std::begin(weights), std::end(weights), Float(0));
    for (int i = 0; i < n; ++i) {
        EXPECT_LE(.97 * count[i] / double(nTrials), weights[i] / sumW);
        EXPECT_GE(1.03 * count[i] / double(nTrials), weights[i] / sumW);
    }
}

TEST(WeightedReservoir, MergeReservoirs) {
    RNG rng(6502);
    constexpr int n = 8;
    float weights[n];
    for (int i = 0; i < n; ++i)
        weights[i] = .01 + rng.Uniform<Float>();

    std::atomic<int> count[n] = {};
    int64_t nTrials = 1000000;
    ParallelFor(0, nTrials, [&](int64_t start, int64_t end) {
#ifdef PBRT_IS_MSVC
        // MSVC2019 doesn't seem to capture this as constexpr...
        constexpr int n = 8;
#endif
        int localCount[n] = {};

        for (int64_t i = start; i < end; ++i) {
            WeightedReservoirSampler<int> wrs0(i);
            WeightedReservoirSampler<int> wrs1(i + 1);

            for (int j = 0; j < n; ++j) {
                if (j & 1)
                    wrs0.Add(j, weights[j]);
                else
                    wrs1.Add(j, weights[j]);
            }

            wrs0.Merge(wrs1);
            ++localCount[wrs0.GetSample()];
        }

        for (int i = 0; i < n; ++i)
            count[i] += localCount[i];
    });

    Float sumW = std::accumulate(std::begin(weights), std::end(weights), Float(0));
    for (int i = 0; i < n; ++i) {
        EXPECT_LE(.98 * count[i] / double(nTrials), weights[i] / sumW);
        EXPECT_GE(1.02 * count[i] / double(nTrials), weights[i] / sumW);
    }
}

TEST(Generators, Uniform1D) {
    int count = 0;
    for (Float u : Uniform1D(120)) {
        EXPECT_TRUE(u >= 0 && u < 1);
        ++count;
    }
    EXPECT_EQ(120, count);
}

TEST(Generators, Uniform1DSeed) {
    std::vector<Float> samples;
    for (Float u : Uniform1D(1250))
        samples.push_back(u);

    // Different seed
    int i = 0;
    for (Float u : Uniform1D(samples.size(), 1)) {
        EXPECT_NE(u, samples[i]);
        ++i;
    }
}

TEST(Generators, Uniform2D) {
    int count = 0;
    for (Point2f u : Uniform2D(32)) {
        EXPECT_TRUE(u[0] >= 0 && u[0] < 1 && u[1] >= 0 && u[1] < 1);
        ++count;
    }
    EXPECT_EQ(32, count);
}

TEST(Generators, Uniform2DSeed) {
    std::vector<Point2f> samples;
    for (Point2f u : Uniform2D(83))
        samples.push_back(u);

    // Different seed
    int i = 0;
    for (Point2f u : Uniform2D(samples.size(), 1)) {
        EXPECT_NE(u, samples[i]);
        ++i;
    }
}

TEST(Generators, Uniform3D) {
    int count = 0;
    for (Point3f u : Uniform3D(32)) {
        EXPECT_TRUE(u[0] >= 0 && u[0] < 1 && u[1] >= 0 && u[1] < 1 && u[2] >= 0 &&
                    u[2] < 1);
        ++count;
    }
    EXPECT_EQ(32, count);
}

TEST(Generators, Stratified1D) {
    int count = 0, n = 128;  // power of 2
    for (Float u : Stratified1D(n)) {
        EXPECT_TRUE(u >= Float(count) / Float(n) && u < Float(count + 1) / Float(n));
        ++count;
    }
    EXPECT_EQ(n, count);
}

TEST(Generators, Stratified2D) {
    int count = 0, nx = 16, ny = 4;  // power of 2
    for (Point2f u : Stratified2D(nx, ny)) {
        int ix = count % nx;
        int iy = count / nx;
        EXPECT_TRUE(u[0] >= Float(ix) / Float(nx) && u[0] < Float(ix + 1) / Float(nx));
        EXPECT_TRUE(u[1] >= Float(iy) / Float(ny) && u[1] < Float(iy + 1) / Float(ny));
        ++count;
    }
    EXPECT_EQ(nx * ny, count);
}

TEST(Generators, Stratified3D) {
    int count = 0, nx = 4, ny = 32, nz = 8;  // power of 2
    for (Point3f u : Stratified3D(nx, ny, nz)) {
        int ix = count % nx;
        int iy = (count / nx) % ny;
        int iz = count / (nx * ny);
        EXPECT_TRUE(u[0] >= Float(ix) / Float(nx) && u[0] < Float(ix + 1) / Float(nx));
        EXPECT_TRUE(u[1] >= Float(iy) / Float(ny) && u[1] < Float(iy + 1) / Float(ny));
        EXPECT_TRUE(u[2] >= Float(iz) / Float(nz) && u[2] < Float(iz + 1) / Float(nz));
        ++count;
    }
    EXPECT_EQ(nx * ny * nz, count);
}

TEST(Generators, Hammersley2D) {
    int count = 0;
    for (Point2f u : Hammersley2D(32)) {
        EXPECT_EQ((Float)count / 32.f, u[0]);
        EXPECT_EQ(RadicalInverse(0, count), u[1]);
        ++count;
    }
    EXPECT_EQ(32, count);
}

TEST(Generators, Hammersley3D) {
    int count = 0;
    for (Point3f u : Hammersley3D(128)) {
        EXPECT_EQ((Float)count / 128.f, u[0]);
        EXPECT_EQ(RadicalInverse(0, count), u[1]);
        EXPECT_EQ(RadicalInverse(1, count), u[2]);
        ++count;
    }
    EXPECT_EQ(128, count);
}

TEST(AliasTable, Uniform) {
    Float values[5] = {2.f, 2.f, 2.f, 2.f, 2.f};

    AliasTable table(values);
    EXPECT_EQ(5, table.size());

    int count[5] = {0};
    int iters = 10000;
    for (Float u : Stratified1D(iters)) {
        Float pdf;
        int offset = table.Sample(u, &pdf);
        ASSERT_TRUE(offset >= 0 && offset < 5);
        ++count[offset];
        EXPECT_GT(pdf, .99 * 1.f / 5.f);
        EXPECT_LT(pdf, 1.01 * 1.f / 5.f);
    }

    for (int i = 0; i < 5; ++i) {
        EXPECT_GT(Float(count[i]) / iters, .99f * 1.f / 5.f);
        EXPECT_LT(Float(count[i]) / iters, 1.01f * 1.f / 5.f);
    }
}

TEST(AliasTable, Varying) {
    RNG rng;
    std::vector<Float> values;
    int n = 103;
    for (int i = 0; i < n; ++i)
        values.push_back(.25f * 2 * rng.Uniform<Float>());

    Float sum = std::accumulate(values.begin(), values.end(), Float(0));

    AliasTable table(values);
    EXPECT_EQ(n, values.size());

    std::vector<int> count(n, 0);
    int iters = 1000000;
    for (Float u : Stratified1D(iters)) {
        Float pdf;
        int offset = table.Sample(u, &pdf);
        ASSERT_TRUE(offset >= 0 && offset < n);
        ++count[offset];

        Float refPdf = values[offset] / sum;
        EXPECT_GT(pdf, .99 * refPdf);
        EXPECT_LT(pdf, 1.01 * refPdf);
    }

    for (int i = 0; i < n; ++i) {
        Float pdf = values[i] / sum;
        EXPECT_GT(Float(count[i]) / iters, .99f * pdf);
        EXPECT_LT(Float(count[i]) / iters, 1.01f * pdf);
    }
}

TEST(SummedArea, OneUlpWindowRetainsItsMass) {
    for (int n : {2, 3, 10})
        for (bool vertical : {false, true}) {
            int k = n == 10 ? 9 : 1;
            Array2D<Float> values(vertical ? 1 : n, vertical ? n : 1);
            for (int i = 0; i < n; ++i)
                values(vertical ? 0 : i, vertical ? i : 0) =
                    i == k ? 1 : i == k - 1 ? 2 : 0;
            SummedAreaTable sat(values);
            WindowedPiecewiseConstant2D dist(values);
            auto window = [vertical](Float lo, Float hi) {
                return Bounds2f(Point2f(vertical ? 0 : lo, vertical ? lo : 0),
                                Point2f(vertical ? 1 : hi, vertical ? hi : 1));
            };
            Float edge = Float(k) / n, hi = NextFloatUp(edge);
            Bounds2f b = window(edge, hi);
            EXPECT_EQ(sat.Integral(b), hi - edge);
            EXPECT_EQ(sat.Integral(window(1, 1)), 0);
            for (Float u : {Float(0), Float(.5), OneMinusEpsilon}) {
                Float pdf = 0;
                auto p = dist.Sample({u, u}, b, &pdf);
                ASSERT_TRUE(bool(p));
                EXPECT_TRUE(Inside(*p, b));
                EXPECT_EQ(pdf, 1 / (hi - edge));
                EXPECT_EQ(dist.PDF(*p, b), pdf);
            }
            // A window split at a non-binary grid line must retain both sides.
            Float left = NextFloatDown(edge), right = NextFloatUp(hi);
            EXPECT_EQ(sat.Integral(window(left, right)), 2 * (edge - left) + (right - edge));
        }
}

TEST(SummedArea, SparseWindowEndpoints) {
    Bounds2f b(Point2f(0, 0), Point2f(1, 1));
    for (int n : {3, 6, 22, 25})
        for (bool vertical : {false, true})
            for (int k = 0; k < n; ++k) {
                Array2D<Float> values(vertical ? 1 : n, vertical ? n : 1);
                for (int i = 0; i < n; ++i)
                    values(vertical ? 0 : i, vertical ? i : 0) = i == k ? 1 : 0;
                WindowedPiecewiseConstant2D dist(values);
                for (Float u : {Float(0), OneMinusEpsilon, Float(1)}) {
                    Float pdf = 0;
                    auto p = dist.Sample({u, u}, b, &pdf);
                    ASSERT_TRUE(bool(p));
                    Float x = vertical ? p->y : p->x;
                    EXPECT_EQ(std::min(int(x * n), n - 1), k);
                    EXPECT_NEAR(pdf, n, 2e-6);
                    EXPECT_EQ(dist.PDF(*p, b), pdf);
                }
            }

    // The CDF can also select the wrong nonzero neighbor after rounding.
    Array2D<Float> weights(4, 1);
    for (int i = 0; i < 4; ++i)
        weights(i, 0) = 2 - i % 2;
    WindowedPiecewiseConstant2D dist(weights);
    Float pdf;
    auto p = dist.Sample({NextFloatDown(Float(5) / 6), .5f}, b, &pdf);
    ASSERT_TRUE(bool(p));
    EXPECT_EQ(int(p->x * 4), 2);
    EXPECT_EQ(pdf, Float(4) / 3);
}

TEST(SummedArea, NonBinaryWindowEdgesExcludeBrightNeighbors) {
    for (int n : {3, 25})
        for (bool vertical : {false, true}) {
            int k = n == 3 ? 1 : 7;
            Array2D<Float> values(vertical ? 1 : n, vertical ? n : 1);
            for (int i = 0; i < n; ++i)
                values(vertical ? 0 : i, vertical ? i : 0) =
                    i == k - 1 ? 1 : i == k ? (n == 3 ? 0x1p26f : 0x1p52f) : 0;
            SummedAreaTable sat(values);
            WindowedPiecewiseConstant2D dist(values);
            Float lo = Float(k - 1) / n, hi = Float(k) / n;
            Bounds2f b(Point2f(vertical ? 0 : lo, vertical ? lo : 0),
                       Point2f(vertical ? 1 : hi, vertical ? hi : 1));
            EXPECT_EQ(sat.Integral(b), Float(1) / n);
            for (Float u : {.125f, .5f, .875f}) {
                Float pdf = 0;
                auto p = dist.Sample({u, u}, b, &pdf);
                ASSERT_TRUE(bool(p));
                EXPECT_NEAR(((vertical ? p->y : p->x) - lo) / (hi - lo), u, 2e-6);
                EXPECT_NEAR(pdf, n, 2e-6);
                EXPECT_EQ(dist.PDF(*p, b), pdf);
            }
            if (n == 25) {
                b.pMax[vertical ? 1 : 0] = NextFloatUp(hi);
                EXPECT_GT(sat.Integral(b), Float(1) / n);
            }
        }
}

TEST(SummedArea, ConditionalColumnExcludesBrightNeighbor) {
    Array2D<Float> values(3, 2);
    for (int y = 0; y < 2; ++y)
        for (int x = 0; x < 3; ++x)
            values(x, y) = 0;
    values(0, 0) = 1;
    values(1, 1) = 1 << 26;
    WindowedPiecewiseConstant2D dist(values);
    for (Float u : {Float(0), Float(0x1p-28f)})
        for (Float lower : {Float(0), Float(.25)}) {
            Bounds2f window(Point2f(0, lower), Point2f(1, 1));
            Float pdf = 0;
            auto p = dist.Sample({u, .5f}, window, &pdf);
            ASSERT_TRUE(bool(p));
            EXPECT_EQ(int(p->x * 3), 0);
            EXPECT_EQ(p->y, (lower + .5f) / 2);
            EXPECT_GT(pdf, 0);
            EXPECT_EQ(dist.PDF(*p, window), pdf);
        }
}

TEST(SummedArea, WindowEndpointsStayInTheSelectedTexel) {
    // k/n can round to either side of the integer boundary after scaling.
    for (int n : {11, 23})
        for (int k : {5, 9, 15}) {
            if (k >= n)
                continue;
            Array2D<Float> values(n, 1);
            for (int i = 0; i < n; ++i)
                values(i, 0) = i < k ? 1 : 0;
            Bounds2f b(Point2f((Float(k) - .25f) / n, 0), Point2f(Float(k) / n, 1));
            WindowedPiecewiseConstant2D dist(values);
            Float pdf = 0;
            auto p = dist.Sample(Point2f(OneMinusEpsilon, .5f), b, &pdf);
            ASSERT_TRUE(bool(p));
            EXPECT_EQ(int(p->x * n), k - 1);
            EXPECT_GT(pdf, 0);
            EXPECT_EQ(pdf, dist.PDF(*p, b));
        }
}

TEST(SummedArea, DimPortalBesideBrightColumn) {
    Array2D<Float> values(2, 2);
    values(0, 0) = values(0, 1) = 1 << 26;
    values(1, 0) = values(1, 1) = 1;
    Bounds2f right(Point2f(.5f, 0), Point2f(1, 1));
    Bounds2f inner(Point2f(.625f, .25f), Point2f(.875f, .75f));
    SummedAreaTable sat(values);
    EXPECT_EQ(.5f, sat.Integral(right));
    EXPECT_EQ(.125f, sat.Integral(inner));

    WindowedPiecewiseConstant2D dist(values);
    Float pdf = 0;
    auto sample = dist.Sample(Point2f(.25f, .25f), right, &pdf);
    ASSERT_TRUE(bool(sample));
    EXPECT_EQ(.625f, sample->x);
    EXPECT_EQ(.25f, sample->y);
    EXPECT_EQ(2.f, pdf);
    EXPECT_EQ(pdf, dist.PDF(*sample, right));
}

TEST(SummedArea, Constant) {
    Array2D<Float> v(4, 4);

    for (int y = 0; y < v.YSize(); ++y)
        for (int x = 0; x < v.XSize(); ++x)
            v(x, y) = 1;

    SummedAreaTable sat(v);

    EXPECT_EQ(1, sat.Integral(Bounds2f(Point2f(0, 0), Point2f(1, 1))));
    EXPECT_EQ(0.5, sat.Integral(Bounds2f(Point2f(0, 0), Point2f(1, 0.5))));
    EXPECT_EQ(0.5, sat.Integral(Bounds2f(Point2f(0, 0), Point2f(0.5, 1))));
    EXPECT_EQ(3. / 16., sat.Integral(Bounds2f(Point2f(0, 0), Point2f(.25, .75))));
    EXPECT_EQ(3. / 16., sat.Integral(Bounds2f(Point2f(0.5, 0.25), Point2f(0.75, 1))));
}

TEST(SummedArea, Rect) {
    Array2D<Float> v(8, 4);

    for (int y = 0; y < v.YSize(); ++y)
        for (int x = 0; x < v.XSize(); ++x)
            v(x, y) = x + y;

    SummedAreaTable sat(v);

    // All boxes that line up with boundaries exactly
    for (int y0 = 0; y0 < v.YSize(); ++y0)
        for (int x0 = 0; x0 < v.XSize(); ++x0)
            for (int y1 = y0; y1 < v.YSize(); ++y1)
                for (int x1 = x0; x1 < v.XSize(); ++x1) {
                    Float mySum = 0;
                    for (int y = y0; y < y1; ++y)
                        for (int x = x0; x < x1; ++x)
                            mySum += v(x, y);

                    Bounds2f b(Point2f(Float(x0) / v.XSize(), Float(y0) / v.YSize()),
                               Point2f(Float(x1) / v.XSize(), Float(y1) / v.YSize()));
                    EXPECT_EQ(mySum / (v.XSize() * v.YSize()), sat.Integral(b));
                }
}

TEST(SummedArea, Randoms) {
    std::array<int, 2> dims[] = {{1, 6}, {6, 1}, {12, 19}, {16, 16}, {100, 300}, {49, 2}};
    RNG rng;
    for (const auto d : dims) {
        Array2D<Float> v(d[0], d[1]);

        for (int y = 0; y < v.YSize(); ++y)
            for (int x = 0; x < v.XSize(); ++x)
                v(x, y) = rng.Uniform<int>(32);

        SummedAreaTable sat(v);

        for (int i = 0; i < 100; ++i) {
            Bounds2i bi({rng.Uniform<int>(v.XSize()), rng.Uniform<int>(v.YSize())},
                        {rng.Uniform<int>(v.XSize()), rng.Uniform<int>(v.YSize())});
            Bounds2f bf(Point2f(Float(bi.pMin.x) / Float(v.XSize()),
                                Float(bi.pMin.y) / Float(v.YSize())),
                        Point2f(Float(bi.pMax.x) / Float(v.XSize()),
                                Float(bi.pMax.y) / Float(v.YSize())));
            double ref = 0;

            for (Point2i p : bi)
                ref += v[p];
            ref /= v.XSize() * v.YSize();

            double s = sat.Integral(bf);
            if (ref != s) {
                EXPECT_LT(std::abs((ref - s) / ref), 1e-3f)
                    << StringPrintf("ref %f s %f", ref, s);
            }
        }
    }
}

TEST(SummedArea, NonCellAligned) {
    std::array<int, 2> dims[] = {{1, 6}, {6, 1}, {12, 19}, {16, 16}, {100, 300}, {49, 2}};
    RNG rng;
    for (const auto d : dims) {
        Array2D<Float> v(d[0], d[1]);

        for (int y = 0; y < v.YSize(); ++y)
            for (int x = 0; x < v.XSize(); ++x)
                v(x, y) = rng.Uniform<int>(32);

        SummedAreaTable sat(v);

        Bounds2f b({rng.Uniform<Float>(), rng.Uniform<Float>()},
                   {rng.Uniform<Float>(), rng.Uniform<Float>()});

        Float sampledSum = 0;
        int nSamples = 100000;
        for (Point2f u : Hammersley2D(nSamples)) {
            Point2f p = b.Lerp(u);
            Point2i pi(p.x * v.XSize(), p.y * v.YSize());
            sampledSum += v[pi];
        }
        Float sampledResult = sampledSum * b.Area() / nSamples;

        double s = sat.Integral(b);
        if (sampledResult != s) {
            EXPECT_LT(std::abs((sampledResult - s) / sampledResult), 1e-3f)
                << StringPrintf("sampled %f s %f", sampledResult, s);
        }
    }
}

#ifndef PBRT_FLOAT_AS_DOUBLE
// CPU HG angles, frame reduction, and the sampled (not re-evaluated) PDF.
TEST(Sampling, PhaseSamples) {
    const Vector3f wo(.36f, .48f, .8f);
    const struct { float g, u, v, x, y, z, pdf; } cases[] = {
        {0.0f, 0.934499979f, 0.3199999928f, -0.5513328314f, -0.006483316422f, -0.8342601657f, 0.07957746834f},
        {0.0f, 0.125f, 0.5625f, -0.2727907598f, 0.1979427636f, 0.9414902329f, 0.07957746834f},
        {0.001000000047f, 0.0f, 0.1000000015f, -0.3600000143f, -0.4799999893f, -0.8000000119f, 0.07981660217f},
        {0.6499999762f, 0.934499979f, 0.3199999928f, -0.371520102f, 0.926295042f, -0.06285208464f, 0.01966088638f},
        {-0.6999999881f, 0.125f, 0.5625f, -0.7097543478f, -0.1221822724f, 0.6937723756f, 0.03278919309f},
        {0.9900000095f, 1.0f, 0.1000000015f, 0.3617928326f, 0.4811220169f, 0.7985158563f, 0.0002009482705f},
        {-0.9900000095f, 0.0f, 0.1000000015f, -0.3582048118f, -0.478874743f, -0.8014788032f, 0.0002009482705f},
    };
    for (auto c : cases) {
        Float pdf;
        Vector3f wi = SampleHenyeyGreenstein(wo, c.g, Point2f(c.u, c.v), &pdf);
        EXPECT_EQ(wi.x, c.x);
        EXPECT_EQ(wi.y, c.y);
        EXPECT_EQ(wi.z, c.z);
        EXPECT_EQ(pdf, c.pdf);
    }
}
#endif

TEST(Sampling, HGExtremes) {
    for (Float g : { -.999f, .999f, -1.f, 1.f }) {
        for (Float u : { Float(0), OneMinusEpsilon }) {
            Float pdf;
            Vector3f w = SampleHenyeyGreenstein(Vector3f(0,0,-1),  g, Point2f(u, 0.5), &pdf);
            EXPECT_FALSE(w.HasNaN());
        }
    }
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(Sampling, VisibleWavelengthRouletteBoundary) {
    // The third wavelength on the glass path changes the floor throughput
    // and whether the post-refraction roulette test consumes a draw.
    EXPECT_EQ(SampleVisibleWavelengths(0x1.64da4p-4f), 0x1.a22adep+8f);
    EXPECT_EQ(SampleVisibleWavelengths(0x1.2p-20f), 0x1.680042p+8f);
}
#endif

TEST(Sampling, VisibleWavelengthDensity) {
    // The density is used to weight every camera path. Exercise both
    // signs of the cosh argument, including a mirrored pair around 538 nm.
    // Keep the compiler from replacing a runtime call with its own cosh.
    volatile Float center = 538;
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(SampleVisibleWavelengths(0x1.4p-4), 0x1.9d9d49e1937afp+8);
    EXPECT_EQ(VisibleWavelengthsPDF(center - 152), 0x1.765188f566cddp-10);
    EXPECT_EQ(VisibleWavelengthsPDF(center + 138), 0x1.b5fd4344d743fp-10);
#else
    EXPECT_EQ(VisibleWavelengthsPDF(center - 175), 0x1.1cbb3cp-10f);
    EXPECT_EQ(VisibleWavelengthsPDF(center + 166), 0x1.3d8d72p-10f);
#endif
    EXPECT_EQ(VisibleWavelengthsPDF(538), 0.0039398042f);
    for (int offset : {1, 25, 80, 152, 175})
        EXPECT_EQ(VisibleWavelengthsPDF(center - offset), VisibleWavelengthsPDF(center + offset));
}

TEST(Sampling, SampleVisibleWavelengthsUpperBound) {
    // PowerLightSampler samples u + 2/4 == 1. The CPU inverse retains
    // the f-suffixed constants even in double mode; don't clamp either end.
    SampledWavelengths swl = SampledWavelengths::SampleVisible(Float(0.5));
    EXPECT_EQ(swl[2], SampleVisibleWavelengths(Float(1)));
    EXPECT_EQ(swl.PDF()[2], VisibleWavelengthsPDF(swl[2]));
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR(swl[2], 830.00003924720409, 1e-12);
    EXPECT_EQ(swl.PDF()[2], Float(0));
    EXPECT_LT(SampleVisibleWavelengths(Float(0)), Lambda_min);
#else
    EXPECT_EQ(swl[2], Float(830));
    EXPECT_GT(swl.PDF()[2], Float(0));
    EXPECT_EQ(SampleVisibleWavelengths(143.f / 262144), 360.5194091796875f);
#endif
}

namespace pbrt {
// The reference rejection sampler lives in sampling.cpp.
Point2f RejectionSampleDisk(RNG &rng);
}  // namespace pbrt

TEST(Sampling, WeightsAndAnalyticDensities) {
    EXPECT_EQ(.25, BalanceHeuristic(2, .25, 3, .5));
    EXPECT_EQ(0, BalanceHeuristic(1, 0, 1, 1));
    EXPECT_EQ(1, BalanceHeuristic(1, 1, 1, 0));
    EXPECT_NEAR(.1, PowerHeuristic(2, .25, 3, .5), 1e-7);
    for (Float s : {Float(.25), Float(1), Float(3)}) {
        for (Float u : {Float(.125), Float(.25), Float(.5), Float(.875)}) {
            Float x = SampleExponential(u, s);
            EXPECT_NEAR(s * (1 - u), ExponentialPDF(x, s), 1e-6);
            x = SampleLogistic(u, s);
            EXPECT_NEAR(u * (1 - u) / s, LogisticPDF(x, s), 1e-6);
            EXPECT_EQ(LogisticPDF(-x, s), LogisticPDF(x, s));
        }
    }
    EXPECT_EQ(Point2f(3, 3), SampleTwoNormal({0, .25}, 3, 2));
    auto point = SampleTwoNormal({.5, .25}, 3, 2);
    EXPECT_NEAR(3, point.x, 1e-6);
    EXPECT_NEAR(3 + 2 * std::sqrt(2 * std::log(2.)), point.y, 1e-6);
}

TEST(Sampling, DiskRejectionAndConcentricHemisphere) {
    RNG rng(42), replay = rng;
    int rejected = 0;
    for (int i = 0; i < 128; ++i) {
        Point2f expected;
        for (;;) {
            expected.x = 1 - 2 * replay.Uniform<Float>();
            expected.y = 1 - 2 * replay.Uniform<Float>();
            if (DistanceSquared(Point2f(0, 0), expected) <= 1)
                break;
            ++rejected;
        }
        EXPECT_EQ(expected, RejectionSampleDisk(rng));
    }
    EXPECT_GT(rejected, 0);
    EXPECT_EQ(Vector3f(0, 0, 1), SampleUniformHemisphereConcentric({.5, .5}));
    for (int i = 0; i <= 8; ++i)
        for (int j = 0; j <= 8; ++j) {
            Float x = Float(i) / 8, y = Float(j) / 8;
            Vector3f d = SampleUniformHemisphereConcentric({x, y});
            EXPECT_NEAR(1, LengthSquared(d), 5e-7);
            EXPECT_EQ(1 - std::max(Sqr(2 * x - 1), Sqr(2 * y - 1)), d.z);
            EXPECT_GE(d.x * (2 * x - 1), 0);
            EXPECT_GE(d.y * (2 * y - 1), 0);
        }
}

TEST(PiecewiseConstant2D, RectangularDomainSampling) {
    Float weights[] = {0, 2, 0, 0, 0, 4};
    Bounds2f bounds({-2, 1}, {4, 5});
    PiecewiseConstant2D d(weights, 3, 2, bounds);
    EXPECT_EQ(bounds, d.Domain());
    EXPECT_EQ(Point2i(3, 2), d.Resolution());
    EXPECT_EQ(0, d.PDF({-1, 2}));
    EXPECT_NEAR(1. / 12, d.PDF({1, 2}), 1e-7);
    EXPECT_NEAR(1. / 6, d.PDF({3, 4}), 1e-7);
    for (Point2f u : {Point2f(.25, .125), Point2f(.75, .875)}) {
        Float pdf;
        Point2i offset;
        Point2f p = d.Sample(u, &pdf, &offset);
        EXPECT_EQ(u.y < .5 ? Point2i(1, 0) : Point2i(2, 1), offset);
        EXPECT_NEAR(d.PDF(p), pdf, 1e-7);
        auto inverted = d.Invert(p);
        ASSERT_TRUE(bool(inverted));
        EXPECT_LT(Distance(*inverted, u), 1e-6);
    }
}
