// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>
#include <pbrt/interaction.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/transform.h>

using namespace pbrt;

static Transform RandomTransform(RNG &rng) {
    Transform t;
    auto r = [&rng]() { return -10. + 20. * rng.Uniform<Float>(); };
    for (int i = 0; i < 10; ++i) {
        switch (rng.Uniform<uint32_t>(3)) {
        case 0:
            t = t * Scale(std::abs(r()), std::abs(r()), std::abs(r()));
            break;
        case 1:
            t = t * Translate(Vector3f(r(), r(), r()));
            break;
        case 2:
            t = t * Rotate(r() * 20., SampleUniformSphere(Point2f(rng.Uniform<Float>(),
                                                                  rng.Uniform<Float>())));
            break;
        }
    }
    return t;
}

TEST(AnimatedTransform, Randoms) {
    RNG rng;
    auto r = [&rng]() { return -10. + 20. * rng.Uniform<Float>(); };

    for (int i = 0; i < 200; ++i) {
        // Generate a pair of random transformation matrices.
        auto t0 = RandomTransform(rng);
        auto t1 = RandomTransform(rng);
        AnimatedTransform at(t0, 0., t1, 1.);

        for (int j = 0; j < 5; ++j) {
            // Generate a random bounding box and find the bounds of its motion.
            Bounds3f bounds(Point3f(r(), r(), r()), Point3f(r(), r(), r()));
            Bounds3f motionBounds = at.MotionBounds(bounds);

            for (Float t = 0.; t <= 1.; t += 1e-2 * rng.Uniform<Float>()) {
                // Now, interpolate the transformations at a bunch of times
                // along the time range and then transform the bounding box
                // with the result.
                Transform tr = at.Interpolate(t);
                Bounds3f tb = tr(bounds);

                // Add a little slop to allow for floating-point round-off
                // error in computing the motion extrema times.
                tb.pMin += (Float)1e-4 * tb.Diagonal();
                tb.pMax -= (Float)1e-4 * tb.Diagonal();

                // Now, the transformed bounds should be inside the motion
                // bounds.
                EXPECT_GE(tb.pMin.x, motionBounds.pMin.x);
                EXPECT_LE(tb.pMax.x, motionBounds.pMax.x);
                EXPECT_GE(tb.pMin.y, motionBounds.pMin.y);
                EXPECT_LE(tb.pMax.y, motionBounds.pMax.y);
                EXPECT_GE(tb.pMin.z, motionBounds.pMin.z);
                EXPECT_LE(tb.pMax.z, motionBounds.pMax.z);
            }
        }
    }
}

TEST(RotateFromTo, Simple) {
    {
        // Same directions...
        Vector3f from(0, 0, 1), to(0, 0, 1);
        Transform r = RotateFromTo(from, to);
        Vector3f toNew = r(from);
        EXPECT_EQ(to, toNew);
    }

    {
        Vector3f from(0, 0, 1), to(1, 0, 0);
        Transform r = RotateFromTo(from, to);
        Vector3f toNew = r(from);
        EXPECT_EQ(to, toNew);
    }

    {
        Vector3f from(0, 0, 1), to(0, 1, 0);
        Transform r = RotateFromTo(from, to);
        Vector3f toNew = r(from);
        EXPECT_EQ(to, toNew);
    }
}

TEST(RotateFromTo, Randoms) {
    RNG rng;
    for (int i = 0; i < 100; ++i) {
        Vector3f from = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
        Vector3f to = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});

        Transform r = RotateFromTo(from, to);
        Vector3f toNew = r(from);
        EXPECT_LT(std::abs(Length(toNew) - 1), 1e-3f);
        EXPECT_GT(Dot(to, toNew), .999f);
    }
}

#if 0
TEST(Quaternion, RoundTripBug) {
    Transform rot(SquareMatrix<4>(0.683930874, -0.150930509, -0.713763654, 0,
                                  0.729445815, 0.157755896, 0.665598929, 0,
                                  -0.0121412454, 0.975875556, -0.217989743, 0,
                                  0, 0, 0, 1));
    Quaternion qrot = Quaternion(rot);
    Transform qrott = Transform(qrot);
    for (int i = 0; i < 4; ++i)
        for (int j = 0; j < 4; ++j)
            EXPECT_LT(std::abs(rot.GetMatrix()[i][j] - qrott.GetMatrix()[i][j]), 1e-3f);
}
#endif

TEST(Transform, ApplyInverseExactPointTranslationError) {
    Transform t = Translate(Vector3f(Float(1e6), Float(-2e6), Float(3e6)));
    Point3fi p(Point3f(Float(1), Float(2), Float(3)));
    Point3fi inv = t.ApplyInverse(p);
    EXPECT_GT(inv.x.Width(), Float(0));
    EXPECT_GT(inv.y.Width(), Float(0));
    EXPECT_GT(inv.z.Width(), Float(0));
    Float expected = Float(1) - Float(1e6);
    Float err = gamma(3) * (Float(1) + Float(1e6));
    EXPECT_LE(inv.x.LowerBound(), expected - err);
    EXPECT_GE(inv.x.UpperBound(), expected + err);
    EXPECT_GE(inv.x.Width(), Float(2) * err);
    EXPECT_LE(inv.x.Width(), Float(4) * err);
}

TEST(Transform, InteractionDirectionsAtExtremeScales) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float large = 0x1p538;
#else
    const Float large = 0x1p75f;
#endif
    // Anisotropic scaling transforms wo and the normal in opposite directions.
    // Both squared lengths can leave the normal range in the same transform.
    SurfaceInteraction si{};
    si.n = si.shading.n = Normal3f(0, 1, 0);
    si.wo = Vector3f(0, -1, 0);
    Transform t = Scale(1, large, 1);
    for (auto hit : {t(si), t.ApplyInverse(si)}) {
        EXPECT_TRUE(hit.n == si.n);
        EXPECT_TRUE(hit.shading.n == si.n);
        EXPECT_TRUE(hit.wo == si.wo);
    }

    Interaction in{};
    in.wo = si.wo;
    EXPECT_TRUE(t(in).n == Normal3f(0, 0, 0));
    EXPECT_TRUE(t.ApplyInverse(in).wo == si.wo);
    // A subnormal squared length can round to the wrong nonzero value.
    Float small = Float(1.5) / (large / 2);
    Interaction angled(Point3fi(), si.n, Point2f(), Vector3f(small, -small, 0), 0);
    EXPECT_TRUE(angled.wo == Normalize(Vector3f(1, -1, 0)));
}

TEST(Transform, ExtremeRayOriginOffset) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float large = 0x1p560;
#else
    const Float large = 0x1p80f;
#endif
    for (int a = 0; a < 3; ++a) {
        Point3f o(0, 0, 0);
        Vector3f d(0, 0, 0), scale(1, 1, 1);
        o[a] = 4;
        d[a] = -4;
        scale[a] = large;
        Transform tr = Scale(scale.x, scale.y, scale.z);
        for (bool inverse : {false, true}) {
            Float limit = 1;
            Ray r(o, d);
            Ray shifted = inverse ? tr.ApplyInverse(r, &limit) : tr(r, &limit);
            EXPECT_GT(limit, 0);
            EXPECT_LT(limit, 1);
            EXPECT_GT(shifted.o[a], 0);
            EXPECT_LT(shifted.o[a], -shifted.d[a]);
            EXPECT_NEAR(shifted.o[a] / -shifted.d[a], limit, 4 * MachineEpsilon);
        }
    }
    // Only the numerator overflows here.
    Vector3f d(std::sqrt(large), 0, 0);
    EXPECT_EQ(TransformedRayOffset(d, Vector3f(large * std::sqrt(large), 0, 0)), large);
}

TEST(Transform, ReconstructExtremeAffine) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float large = 0x1p560;
#else
    const Float large = 0x1p80f;
#endif
    Transform mix(SquareMatrix<4>(1, 1, 0, 0, 1, -1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1));
    Transform offset = Translate(Vector3f(3, -2, 4));
    for (Float s : {large, 1 / large}) {
        Transform unequal = Scale(s, 1 / s, 1 / s);
        for (const Transform &t :
             {Scale(s, s, s), Scale(-s, s, s), unequal, unequal * mix, mix * unequal}) {
            Transform original = offset * t;
            Transform rebuilt(original.GetMatrix());
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    EXPECT_EQ(original.GetInverseMatrix()[i][j], rebuilt.GetInverseMatrix()[i][j])
                        << "row " << i << " column " << j;
        }
        EXPECT_TRUE(Scale(-s, s, s).SwapsHandedness());
        EXPECT_FALSE(Scale(s, s, s).SwapsHandedness());
        SquareMatrix<4> singular = Scale(s, s, s).GetMatrix();
        singular[1][1] = 0;
        EXPECT_FALSE(Inverse(singular).has_value());
    }
}

TEST(Transform, DirectionCrossAtExtremeScales) {
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float large = 0x1p560;
#else
    const Float large = 0x1p80f;
#endif
    Float q = 1 / large, r = std::sqrt(large);
    auto check = [](Vector3f a, Vector3f b, Vector3f expected) {
        EXPECT_TRUE(NormalizeInteractionDirection(CrossForDirection(a, b)) ==
                    NormalizeInteractionDirection(expected));
    };
    check({large, large, q}, {large, large, 2 * q}, {1, -1, 0});
    check({r, r, 0}, {q / r, 0, q / r}, {1, -1, -1});
    check({large, large, q}, {large, large, q}, {0, 0, 0});
    check({0, 0, 0}, {large, q, 0}, {0, 0, 0});
    check({0x1p-20f, 0x1p-20f, 0x1p-20f},
          {0, std::numeric_limits<Float>::denorm_min(), 0}, {-1, 0, 1});
}

TEST(Transform, PerspectiveScreenEdge) {
    // MPFR references round Radians(fov) / 2, its tangent, and the
    // reciprocal separately in Float. Adjacent slopes straddle the edge.
#ifdef PBRT_FLOAT_AS_DOUBLE
    constexpr Float fov = 144, slope = 0x1.89f188bdcd7adp+1,
                    invSlope = 0x1.4cb7bfb4961b0p-2, inside = 0x1.fffffffffffffp-1;
#else
    constexpr Float fov = 90.012f, slope = 0x1.000dbcp+0f,
                    invSlope = 0x1.ffe48ap-1f, inside = 0x1.fffffcp-1f;
#endif
    // These clip distances make the depth block and its inverse exact.
    Transform screenFromCamera = Perspective(fov, 1, 2);
    EXPECT_EQ(screenFromCamera.GetMatrix()[0][0], invSlope);
    EXPECT_EQ(screenFromCamera.GetInverseMatrix()[1][1], slope);
    Point3f edge = screenFromCamera(Point3f(-slope, slope, 1));
    EXPECT_EQ(edge.x, -1);
    EXPECT_EQ(edge.y, 1);
    Point3f adjacent =
        screenFromCamera(Point3f(NextFloatDown(slope), NextFloatUp(slope), 1));
    EXPECT_EQ(adjacent.x, inside);
    EXPECT_EQ(adjacent.y, NextFloatUp(Float(1)));
}

TEST(Transform, ReconstructExtremeInverse) {
    Float a = sizeof(Float) == 4 ? Float(0x1p80) : Float(0x1p560);
    Transform t = Translate({3, -2, 4});
    Transform r(SquareMatrix<4>(1, 1, 0, 0, 1, -1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1));
    for (Float s : {Float(1), a, 1 / a}) {
        for (Transform d : {Scale(s, s, s), Scale(-s, s, s), Scale(s, 1 / s, 1 / s)}) {
            for (Transform composed : {t * d, t * d * r, t * r * d}) {
                // Scene parsing reconstructs a transform from its forward matrix.
                Transform reconstructed(composed.GetMatrix());
                EXPECT_EQ(composed.GetInverseMatrix(), reconstructed.GetInverseMatrix());
            }
        }
    }
}

TEST(Transform, ReflectedExtremeScale) {
    Float a = sizeof(Float) == 4 ? Float(0x1p80) : Float(0x1p560);
    for (Float s : {Float(1), a, 1 / a}) {
        EXPECT_FALSE(Scale(s, s, s).SwapsHandedness());
        EXPECT_TRUE(Scale(-s, s, s).SwapsHandedness());
        SquareMatrix<4> singular = Scale(s, s, s).GetMatrix();
        singular[1][1] = 0;
        EXPECT_FALSE(Inverse(singular).has_value());
    }
}

TEST(Transform, DecompositionAndQuaternionRoundTrip) {
    EXPECT_TRUE(Transform().IsIdentity());
    Transform t = Translate(Vector3f(1, -2, 3)) * Rotate(40, Vector3f(1, 1, 0)) *
                  Scale(2, 3, .5);
    Vector3f translation;
    SquareMatrix<4> rotation, scale;
    t.Decompose(&translation, &rotation, &scale);
    EXPECT_EQ(Vector3f(1, -2, 3), translation);
    EXPECT_NEAR(2, scale[0][0], 1e-4);
    EXPECT_NEAR(3, scale[1][1], 1e-4);
    EXPECT_NEAR(.5, scale[2][2], 1e-4);
    Transform restored = Translate(translation) * Transform(rotation) * Transform(scale);
    for (int row = 0; row < 4; ++row)
        for (int col = 0; col < 4; ++col)
            EXPECT_NEAR(t.GetMatrix()[row][col], restored.GetMatrix()[row][col], 1e-4);
    EXPECT_EQ(t, Transpose(Transpose(t)));
    EXPECT_LT(Length(RotateZ(90)(Vector3f(1, 0, 0)) - Vector3f(0, 1, 0)), 1e-6);

    RNG rng(11);
    for (int i = 0; i < 1000; ++i) {
        Float angle = 360 * rng.Uniform<Float>();
        Point2f u;
        u.x = rng.Uniform<Float>();
        u.y = rng.Uniform<Float>();
        Transform r = Rotate(angle, SampleUniformSphere(u));
        Quaternion q = Quaternion(r);
        EXPECT_NEAR(1, Length(q), 1e-4);
        Transform qt(q);
        for (int row = 0; row < 4; ++row)
            for (int col = 0; col < 4; ++col)
                EXPECT_NEAR(r.GetMatrix()[row][col], qt.GetMatrix()[row][col], 1e-3);
    }
}

TEST(Quaternion, ComponentOperationsAndAngularDistance) {
    Quaternion a = Quaternion(RotateZ(90)), b;
    EXPECT_NEAR(PiOver4, AngleBetween(a, b), 1e-6);
    EXPECT_NEAR(3 * PiOver4, AngleBetween(-a, b), 1e-6);
    Quaternion c = 2 * a;
    c += b;
    c -= b;
    c *= 2;
    c /= 4;
    EXPECT_NEAR(a.w, c.w, 1e-6);
    EXPECT_LT(Length(a.v - c.v), 1e-6);
}

TEST(Frame, AxisConstructorsForVectorsAndNormals) {
    Vector3f axis = Normalize(Vector3f(1, -2, 3));
    Normal3f n(axis);
    for (bool x : {false, true}) {
        auto vectorFrame = x ? Frame::FromX(axis) : Frame::FromY(axis);
        auto normalFrame = x ? Frame::FromX(n) : Frame::FromY(n);
        for (Frame frame : {vectorFrame, normalFrame}) {
            EXPECT_EQ(axis, x ? frame.x : frame.y);
            EXPECT_LT(Length(Cross(frame.x, frame.y) - frame.z), 1e-6);
            Normal3f recovered = frame.FromLocal(frame.ToLocal(n));
            EXPECT_LT(Length(recovered - n), 1e-6);
        }
    }
}

TEST(AnimatedTransform, InverseAtAndBeyondShutterEndpoints) {
    Transform a = Translate({1, -3, 2}), b = Translate({9, 1, -2});
    AnimatedTransform moving(a, 2, b, 6);
    EXPECT_TRUE(moving.IsAnimated());
    EXPECT_FALSE(moving.HasScale());
    Normal3f n(0, 0, 1);
    Vector3f outgoing(0, 0, 1);
    Point3f p(1, 2, 3);
    for (Float time : {1, 2, 3, 4, 5, 6, 7}) {
        Float dt = Clamp(time, Float(2), Float(6)) - 2;
        Vector3f offset(1 + 2 * dt, -3 + dt, 2 - dt);
        EXPECT_EQ(p + offset, moving(p, time));
        EXPECT_EQ(p, moving.ApplyInverse(p + offset, time));
        EXPECT_EQ(n, moving(n, time));
        EXPECT_EQ(n, moving.ApplyInverse(n, time));
        EXPECT_EQ(outgoing, moving(outgoing, time));
        EXPECT_EQ(outgoing, moving.ApplyInverse(outgoing, time));
        Interaction hit(Point3fi(p), n, Point2f(.25, .5), outgoing, time);
        auto moved = moving(hit);
        EXPECT_EQ(p + offset, moved.p());
        EXPECT_EQ(hit.uv, moved.uv);
        EXPECT_EQ(time, moved.time);
        EXPECT_EQ(p, moving.ApplyInverse(moved).p());
        auto r = moving.ApplyInverse(Ray(p + offset, outgoing, time));
        EXPECT_LT(Distance(p, r.o), 1e-5);
        EXPECT_EQ(outgoing, r.d);
        EXPECT_EQ(time, r.time);
    }
}
