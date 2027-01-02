// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/testparams.h>
#include <pbrt/textures.h>
#include <pbrt/util/file.h>
#include <pbrt/util/image.h>
#include <pbrt/util/noise.h>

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

namespace {

struct TextureInputs : SceneParameters {
    NamedTextures named;
    pstd::pmr::monotonic_buffer_resource arena;

    FloatTexture Scalar(const char *name, const Transform &transform = Transform()) {
        auto dict = Dict();
        TextureParameterDictionary params(&dict, &named);
        return FloatTexture::Create(name, transform, params, nullptr, Allocator(&arena),
                                    false);
    }

    SpectrumTexture Albedo(const char *name, const Transform &transform = Transform()) {
        auto dict = Dict();
        TextureParameterDictionary params(&dict, &named);
        return SpectrumTexture::Create(name, transform, params, SpectrumType::Albedo,
                                       nullptr, Allocator(&arena), false);
    }
};

TEST(TextureMapping, UVAndVolumeDifferentials) {
    TextureEvalContext ctx({5, 0, 15}, {2, 6, 8}, {4, -2, -4}, {0, 0, 1},
                           {.25f, .5f}, 1, -.25f, .5f, 2, 7);
    TextureInputs input;
    input.Floats("float", "uscale", {2});
    input.Floats("float", "vscale", {3});
    input.Floats("float", "udelta", {.5f});
    input.Floats("float", "vdelta", {-1});
    Transform transform = Translate({3, -2, 3}) * Scale(2, 2, 4);
    auto uv = TextureMapping2D::Create(input.Dict(), transform, nullptr,
                                       Allocator(&input.arena)).Map(ctx);
    EXPECT_EQ(Point2f(1, .5f), uv.st);
    EXPECT_EQ(2, uv.dsdx);
    EXPECT_EQ(-.5f, uv.dsdy);
    EXPECT_EQ(1.5f, uv.dtdx);
    EXPECT_EQ(6, uv.dtdy);
    auto vol = TextureMapping3D::Create({}, transform, nullptr, Allocator(&input.arena))
                   .Map(ctx);
    EXPECT_EQ(Point3f(1, 1, 3), vol.p);
    EXPECT_EQ(Vector3f(1, 3, 2), vol.dpdx);
    EXPECT_EQ(Vector3f(2, -1, -1), vol.dpdy);
}

TEST(TextureMapping, PlanarAndCylindricalDerivatives) {
    Transform renderFromTexture = Translate({-1, 0, 0});
    TextureEvalContext ctx;
    ctx.dpdx = {0, 2, 3};
    ctx.dpdy = {1, -1, -2};
    TextureInputs plane;
    plane.Add("string", "mapping").AddString("planar");
    plane.Floats("vector3", "v1", {2, 3, -1});
    plane.Floats("vector3", "v2", {3, 0, 2});
    plane.Floats("float", "udelta", {.25f});
    plane.Floats("float", "vdelta", {-.5f});
    auto map = TextureMapping2D::Create(plane.Dict(), renderFromTexture, nullptr,
                                        Allocator(&plane.arena));
    auto p = map.Map(ctx);
    EXPECT_EQ(Point2f(2.25f, 2.5f), p.st);
    EXPECT_EQ(3, p.dsdx);
    EXPECT_EQ(6, p.dtdx);
    EXPECT_EQ(1, p.dsdy);
    EXPECT_EQ(-1, p.dtdy);

    TextureInputs cylinder;
    cylinder.Add("string", "mapping").AddString("cylindrical");
    map = TextureMapping2D::Create(cylinder.Dict(), renderFromTexture, nullptr,
                                   Allocator(&cylinder.arena));
    auto c = map.Map(ctx);
    EXPECT_NEAR(.5, c.st.x, 1e-6);
    EXPECT_EQ(0, c.st.y);
    EXPECT_NEAR(InvPi, c.dsdx, 1e-6);
    EXPECT_EQ(3, c.dtdx);
    EXPECT_NEAR(-Inv2Pi, c.dsdy, 1e-6);
    EXPECT_EQ(-2, c.dtdy);
}

TEST(TextureMapping, SphericalCoordinates) {
    TextureInputs input;
    input.Add("string", "mapping").AddString("spherical");
    auto map = TextureMapping2D::Create(input.Dict(), Translate({-1, 0, 0}), nullptr,
                                        Allocator(&input.arena));
    TextureEvalContext ctx;
    auto equator = map.Map(ctx);
    EXPECT_NEAR(.5, equator.st.x, 1e-6);
    EXPECT_NEAR(0, equator.st.y, 1e-6);
    ctx.p = {-1, 2, 2};
    auto north = map.Map(ctx);
    EXPECT_NEAR(.25, north.st.x, 1e-6);
    EXPECT_NEAR(.25, north.st.y, 1e-6);
    ctx.p = {-1, -2, -2};
    auto south = map.Map(ctx);
    EXPECT_NEAR(.75, south.st.x, 1e-6);
    EXPECT_NEAR(.75, south.st.y, 1e-6);
}

TEST(Texture, ScalarAndSpectralBilinearCorners) {
    TextureInputs scalar, color;
    const char *corners[] = {"v00", "v01", "v10", "v11"};
    for (int i = 0; i < 4; ++i) {
        Float value = (i + 1) * .125f;
        scalar.Floats("float", corners[i], {value});
        color.Floats("spectrum", corners[i], {360, value, 830, value});
    }
    auto f = scalar.Scalar("bilerp");
    auto s = color.Albedo("bilerp");
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    TextureEvalContext ctx;
    for (Float u : {0.f, .25f, 1.f})
        for (Float v : {0.f, .75f, 1.f}) {
            ctx.uv = {u, v};
            Float expected = (1 + 2 * u + v) / 8;
            EXPECT_EQ(expected, f.Evaluate(ctx));
            auto spectrum = s.Evaluate(ctx, lambda);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_NEAR(expected, spectrum[i], 1e-7);
        }
}

TEST(Texture, ConstantScaleAndTypedLookups) {
    TextureInputs constants;
    constants.Floats("float", "value", {3});
    auto scalar = constants.Scalar("constant");
    TextureInputs colors;
    colors.Floats("spectrum", "value", {360, .5f, 830, .5f});
    auto albedo = colors.Albedo("constant");
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    TextureInputs refs;
    refs.named.floatTextures["c"] = scalar;
    refs.named.albedoSpectrumTextures["c"] = albedo;
    refs.Add("texture", "tex").AddString("c");
    refs.Floats("float", "scale", {1});
    EXPECT_EQ(scalar, refs.Scalar("scale"));
    EXPECT_EQ(albedo, refs.Albedo("scale"));
    auto dict = refs.Dict();
    TextureParameterDictionary lookup(&dict, &refs.named);
    Allocator alloc(&refs.arena);
    EXPECT_EQ(scalar, lookup.GetFloatTextureOrNull("tex", alloc));
    EXPECT_EQ(albedo, lookup.GetSpectrumTextureOrNull("tex", SpectrumType::Albedo, alloc));
    EXPECT_FALSE(lookup.GetFloatTextureOrNull("missing", alloc));
    EXPECT_FALSE(lookup.GetSpectrumTextureOrNull("missing", SpectrumType::Unbounded, alloc));
    EXPECT_EQ(7, lookup.GetFloatTexture("missing", 7, alloc).Evaluate({}));

    for (Float v : {1.f, 2.f}) {
        TextureInputs reversed;
        reversed.named.floatTextures["factor"] = scalar;
        reversed.Floats("float", "tex", {v});
        reversed.Add("texture", "scale").AddString("factor");
        auto product = reversed.Scalar("scale");
        EXPECT_EQ(v == 1, product == scalar);
        EXPECT_EQ(3 * v, product.Evaluate({}));
    }
    auto spectrum = albedo.Evaluate({}, lambda);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_EQ(.5f, spectrum[i]);
}

TEST(Texture, MixAndDirectionMix) {
    FloatConstantTexture f1(1), f2(3);
    ConstantSpectrum c1(.25f), c2(.75f);
    SpectrumConstantTexture s1(&c1), s2(&c2);
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    for (bool byNormal : {false, true}) {
        TextureInputs input;
        input.named.floatTextures["a"] = &f1;
        input.named.floatTextures["b"] = &f2;
        input.named.albedoSpectrumTextures["a"] = &s1;
        input.named.albedoSpectrumTextures["b"] = &s2;
        input.Add("texture", "tex1").AddString("a");
        input.Add("texture", "tex2").AddString("b");
        if (byNormal)
            input.Floats("vector3", "dir", {0, 0, 2});
        else
            input.Floats("float", "amount", {.25f});
        const char *name = byNormal ? "directionmix" : "mix";
        auto f = input.Scalar(name);
        auto s = input.Albedo(name);
        for (Float z : {-1.f, -.6f, 0.f, .6f, 1.f}) {
            TextureEvalContext ctx;
            ctx.n = {SafeSqrt(1 - z * z), 0, z};
            Float weight = byNormal ? std::abs(z) : Float(.75);
            EXPECT_NEAR(3 - 2 * weight, f.Evaluate(ctx), 3e-7);
            auto spectrum = s.Evaluate(ctx, lambda);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_NEAR(.75f - .5f * weight, spectrum[i], 1e-7);
        }
    }
}

TEST(Texture, CheckerboardRejectsBadDimensionsAndFallsBackToUV) {
    pstd::pmr::monotonic_buffer_resource arena;
    Allocator alloc(&arena);
    NamedTextures named;
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    for (int dimension : {1, 4, 2, 3}) {
        SceneParameters input;
        input.Add("integer", "dimension").AddInt(dimension);
        input.Add("string", "mapping").AddString("unrecognized");
        auto dict = input.Dict();
        TextureParameterDictionary params(&dict, &named);
        auto scalar = FloatCheckerboardTexture::Create(Transform(), params, nullptr, alloc);
        auto spectrum = SpectrumCheckerboardTexture::Create(
            Transform(), params, SpectrumType::Albedo, nullptr, alloc);
        if (dimension != 2 && dimension != 3) {
            EXPECT_EQ(nullptr, scalar);
            EXPECT_EQ(nullptr, spectrum);
            continue;
        }
        ASSERT_NE(nullptr, scalar);
        ASSERT_NE(nullptr, spectrum);
        for (Float u : {-.25f, .25f, 1.25f}) {
            // The UV and position cells have opposite parity.
            Interaction point(Point3f(u, .25f, 1.25f), Point2f(u, .25f));
            TextureEvalContext ctx(point);
            Float expected = (u == .25f) == (dimension == 2) ? 1 : 0;
            EXPECT_EQ(expected, scalar->Evaluate(ctx));
            EXPECT_EQ(SampledSpectrum(expected), spectrum->Evaluate(ctx, lambda));
        }
    }
}

TEST(Texture, FilteredCheckerboardsAndCustomDots) {
    TextureInputs checker, volume, dots;
    checker.Floats("float", "tex1", {2});
    checker.Floats("float", "tex2", {5});
    auto checks = checker.Scalar("checkerboard");
    volume.Add("integer", "dimension").AddInt(3);
    auto checks3D = volume.Albedo("checkerboard");
    dots.Floats("float", "inside", {.25f});
    dots.Floats("float", "outside", {.75f});
    auto spots = dots.Scalar("dots");
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    TextureEvalContext ctx;
    int inside = 0;
    for (int y = -4; y <= 4; ++y)
        for (int x = -4; x <= 4; ++x) {
            ctx.uv = {x * .5f, y * .5f};
            bool dot = InsidePolkaDot(ctx.uv);
            inside += dot;
            EXPECT_EQ(dot ? .25f : .75f, spots.Evaluate(ctx));
            ctx.uv = {x + .5f, y + .5f};
            bool even = (x + y) % 2 == 0;
            EXPECT_EQ(even ? 2 : 5, checks.Evaluate(ctx));
            for (Float z : {.5f, 1.5f}) {
                ctx.p = {ctx.uv.x, ctx.uv.y, z};
                auto s = checks3D.Evaluate(ctx, lambda);
                for (int i = 0; i < NSpectrumSamples; ++i)
                    EXPECT_EQ(even == (z < 1) ? 1 : 0, s[i]);
            }
        }
    EXPECT_TRUE(inside > 0 && inside < 81);
    ctx.uv = {.3f, .7f};
    ctx.dudx = ctx.dvdy = 10;
    EXPECT_NEAR(3.5f, checks.Evaluate(ctx), .001f);
    ctx.dpdx = {4, 0, 0};
    auto s = checks3D.Evaluate(ctx, lambda);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_EQ(.5f, s[i]);
}

TEST(Texture, NoiseFootprintsAndProceduralBounds) {
    TextureInputs input;
    auto fbm = input.Scalar("fbm");
    auto wrinkled = input.Scalar("wrinkled");
    auto windy = input.Scalar("windy");
    auto marble = input.Albedo("marble");
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    RNG rng(15);
    for (int i = 0; i < 100; ++i) {
        TextureEvalContext ctx;
        ctx.p = Point3f(10 * rng.Uniform<Float>(), 10 * rng.Uniform<Float>(),
                        10 * rng.Uniform<Float>());
        EXPECT_LE(std::abs(fbm.Evaluate(ctx)), 2);
        Float wrinkles = wrinkled.Evaluate(ctx);
        EXPECT_TRUE(wrinkles >= 0 && wrinkles <= 2);
        EXPECT_LE(std::abs(windy.Evaluate(ctx)), 4);
        auto s = marble.Evaluate(ctx, lambda);
        for (int j = 0; j < NSpectrumSamples; ++j)
            EXPECT_TRUE(s[j] >= 0 && s[j] <= 1);
        // A quarter-unit footprint retains exactly the first octave.
        ctx.dpdx = {.25f, 0, 0};
        EXPECT_EQ(Noise(ctx.p), fbm.Evaluate(ctx));
        ctx.dpdx = {.5f, 0, 0};
        EXPECT_EQ(0, fbm.Evaluate(ctx));
        EXPECT_EQ(0, windy.Evaluate(ctx));
    }
    Point3f p(-.125f, .375f, .625f);
    EXPECT_EQ(Noise(p), Noise(p + Vector3f(256, -256, 512)));
    EXPECT_EQ(0, Noise({-12, 4, 15}));
    auto dn = DNoise(p);
    for (int i = 0; i < 3; ++i) {
        Vector3f delta;
        delta[i] = .01f;
        EXPECT_NEAR(Noise(p + delta), Noise(p) + dn[i] * .01f, 1e-6);
    }
}

TEST(Texture, ImageFactoryUsesFlippedRowsAndInversion) {
    const std::string path = "texture-factory-rows.exr";
    ASSERT_FALSE(FileExists(path));
    Image source(PixelFormat::Float, {2, 2}, {"Y"});
    for (int i = 0; i < 4; ++i)
        source.SetChannel({i % 2, i / 2}, 0, (i + 1) * .125f);
    ASSERT_TRUE(source.Write(path));
    TextureInputs input;
    input.Add("string", "filename").AddString(path);
    input.Add("string", "filter").AddString("point");
    input.Add("string", "wrap").AddString("clamp");
    input.Add("bool", "invert").AddBool(true);
    input.Floats("float", "scale", {2});
    auto f = input.Scalar("imagemap");
    auto s = input.Albedo("imagemap");
    EXPECT_TRUE(RemoveFile(path));
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    for (int i = 0; i < 4; ++i) {
        TextureEvalContext ctx;
        ctx.uv = {.25f + (i % 2) * .5f, .75f - (i / 2) * .5f};
        Float expected = 1 - (i + 1) * .25f;
        EXPECT_EQ(expected, f.Evaluate(ctx));
        auto spectrum = s.Evaluate(ctx, lambda);
        for (int j = 0; j < NSpectrumSamples; ++j)
            EXPECT_EQ(expected, spectrum[j]);
    }
    Allocator(&input.arena).delete_object(f.Cast<FloatImageTexture>());
    Allocator(&input.arena).delete_object(s.Cast<SpectrumImageTexture>());
    ImageTextureBase::ClearCache();
}

}  // namespace

TEST(Texture, DiagnosticsRetainMappedCornerAndMixOrder) {
    UVMapping uv(2, -3, .125f, .75f);
    FloatBilerpTexture corners(&uv, 1, 3, 5, 7);
    FloatConstantTexture other(9), fraction(.25f);
    FloatMixTexture mix(&corners, &other, &fraction);
    FloatScaledTexture scaled(&mix, &fraction);
    FloatTexture tree = &scaled;
    TextureEvalContext ctx;
    ctx.uv = {.4375f, .25f};  // (s,t) = (1,0) selects v10.
    ctx.dudx = .125f;
    ctx.dvdy = -.25f;
    EXPECT_EQ(tree.Evaluate(ctx), 1.5f);
    auto coord = uv.Map(ctx);
    EXPECT_NE(coord.ToString().find("dsdx: 0.25"), std::string::npos);
    EXPECT_NE(coord.ToString().find("dtdy: 0.75"), std::string::npos);
    std::string description = tree.ToString();
    EXPECT_NE(description.find("tex: [ FloatMixTexture"), std::string::npos);
    EXPECT_NE(description.find("tex1: [ FloatBilerpTexture"), std::string::npos);
    EXPECT_NE(uv.ToString().find("su: 2 sv: -3 du: 0.125 dv: 0.75"), std::string::npos);
    EXPECT_NE(description.find("v00: 1 v01: 3 v10: 5 v11: 7"), std::string::npos);
    EXPECT_NE(description.find("tex2: [ FloatConstantTexture value: 9"), std::string::npos);
    EXPECT_NE(description.find("amount: [ FloatConstantTexture value: 0.25"),
              std::string::npos);
}
