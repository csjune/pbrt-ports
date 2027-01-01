// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/pstd.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/splines.h>
#include <pbrt/util/vecmath.h>

#include <array>

using namespace pbrt;

TEST(Spline, BezierBounds) {
    // Simple
    std::array<Point3f, 4> cp;
    Bounds3f b = BoundCubicBezier(pstd::MakeConstSpan(cp), 0.f, 1.f);
    b = Expand(b, 1e-3 * Length(b.Diagonal()));
    for (Float u = 0; u <= 1.f; u += 1.f / 1024.f) {
        Point3f p = EvaluateCubicBezier(pstd::MakeConstSpan(cp), u);
        EXPECT_TRUE(Inside(p, b)) << p << " @ u = " << u << " not in " << b;
    }

    // Randoms...
    RNG rng;
    for (int i = 0; i < 1000; ++i) {
        for (int j = 0; j < 4; ++j)
            for (int c = 0; c < 3; ++c)
                cp[j][c] = -5.f + 10.f * rng.Uniform<Float>();

        Bounds3f b = BoundCubicBezier(pstd::MakeConstSpan(cp), 0.f, 1.f);
        b = Expand(b, 1e-3 * Length(b.Diagonal()));
        for (Float u = 0; u <= 1.f; u += 1.f / 1024.f) {
            Point3f p = EvaluateCubicBezier(pstd::MakeConstSpan(cp), u);
            EXPECT_TRUE(Inside(p, b)) << p << " @ u = " << u << " not in " << b;
        }
    }
}

TEST(Spline, BSplineBasisAndDegreeElevation) {
    Point3f cp[] = {{-2, 1, 0}, {3, 4, 5}, {7, -1, 2}, {0, 2, 8}};
    auto quadratic = QuadraticBSplineToBezier(pstd::MakeConstSpan(cp, 3));
    auto elevated = ElevateQuadraticBezierToCubic(quadratic);
    auto cubic = CubicBSplineToBezier(cp);
    for (int i = 0; i <= 16; ++i) {
        Float u = Float(i) / 16, v = 1 - u;
        // Evaluate the uniform B-spline bases directly, independently of
        // the conversion to Bezier control points.
        Point3f q = (.5f * v * v) * cp[0] + (.5f + u * v) * cp[1] +
                    (.5f * u * u) * cp[2];
        Point3f c = (v * v * v * cp[0] + (4 - 6 * u * u + 3 * u * u * u) * cp[1] +
                     (4 - 6 * v * v + 3 * v * v * v) * cp[2] + u * u * u * cp[3]) / 6;
        EXPECT_LT(Distance(q, EvaluateCubicBezier<Point3f>(elevated, u)), 2e-6);
        EXPECT_LT(Distance(c, EvaluateCubicBezier<Point3f>(cubic, u)), 2e-6);
    }
}
