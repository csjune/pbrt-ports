// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/textures.h>

using namespace pbrt;

TEST(TextureMapping, SphericalDerivativesFollowCoordinateOrder) {
    TextureEvalContext ctx;
    ctx.p = {0, 1, 0};
    ctx.dpdx = {0, 0, 1};
    ctx.dpdy = {-1, 0, 0};
    auto uv = SphericalMapping(Transform()).Map(ctx);
    EXPECT_NEAR(.5, uv.st.x, 1e-6);
    EXPECT_NEAR(.25, uv.st.y, 1e-6);
    // Motion along +z lowers theta. Motion along -x increases phi.
    EXPECT_NEAR(-InvPi, uv.dsdx, 1e-6);
    EXPECT_EQ(0, uv.dsdy);
    EXPECT_EQ(0, uv.dtdx);
    EXPECT_NEAR(Inv2Pi, uv.dtdy, 1e-6);
}

TEST(TextureMapping, SphericalDerivativesAfterNonuniformTransform) {
    Transform transform = Translate({1, 2, 4}) * Scale(2, .5f, 4);
    SphericalMapping mapping(transform);
    TextureEvalContext ctx;
    ctx.p = {1, 4, 2};
    ctx.dpdx = {.25f, 3, -1};
    ctx.dpdy = {-1, 1, .25f};
    auto uv = mapping.Map(ctx);
    // Texture coordinates are (3,4,12), with transverse radius 5 and
    // length 13. Translation affects the point but neither tangent.
    EXPECT_NEAR(190 * InvPi / 845, uv.dsdx, 1e-6);
    EXPECT_NEAR(-73 * InvPi / 845, uv.dsdy, 1e-6);
    EXPECT_NEAR(2.5 * InvPi / 50, uv.dtdx, 1e-6);
    EXPECT_NEAR(9.5 * InvPi / 50, uv.dtdy, 1e-6);
    // Independently differentiate the actual mapped coordinates.
    auto difference = [&](Vector3f direction) {
        Float h = sizeof(Float) == 4 ? 0x1p-9f : 0x1p-16f;
        TextureEvalContext a = ctx, b = ctx;
        a.p -= h * direction;
        b.p += h * direction;
        return (mapping.Map(b).st - mapping.Map(a).st) / (2 * h);
    };
    Vector2f dx = difference(ctx.dpdx), dy = difference(ctx.dpdy);
    Float tolerance = sizeof(Float) == 4 ? 4e-5f : 1e-9f;
    EXPECT_NEAR(dx.x, uv.dsdx, tolerance);
    EXPECT_NEAR(dx.y, uv.dtdx, tolerance);
    EXPECT_NEAR(dy.x, uv.dsdy, tolerance);
    EXPECT_NEAR(dy.y, uv.dtdy, tolerance);
}

TEST(TextureMapping, AxisAndOriginHaveFiniteDifferentials) {
    Transform transform = Translate({1, -2, 0}) * Scale(1, 1, 4);
    SphericalMapping sphere(transform);
    CylindricalMapping cylinder(transform);
    TextureEvalContext ctx;
    ctx.dpdx = {0, 2, 3};
    ctx.dpdy = {1, -1, -2};
    for (Float z : {-1.f, 0.f, 1.f}) {
        ctx.p = {-1, 2, z};
        auto s = sphere.Map(ctx);
        EXPECT_EQ(Point2f((1 - z) / 2, 0), s.st);
        EXPECT_EQ(0, s.dsdx);
        EXPECT_EQ(0, s.dsdy);
        EXPECT_EQ(0, s.dtdx);
        EXPECT_EQ(0, s.dtdy);
        auto c = cylinder.Map(ctx);
        EXPECT_EQ(4 * z, c.st.y);
        EXPECT_EQ(0, c.dsdx);
        EXPECT_EQ(0, c.dsdy);
        EXPECT_EQ(12, c.dtdx);
        EXPECT_EQ(-8, c.dtdy);
    }
}
