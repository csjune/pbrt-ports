// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/memory.h>
#include <pbrt/textures.h>
#include <pbrt/testparams.h>
#include <pbrt/pbrt.h>

#include <pbrt/cpu/integrators.h>
#include <pbrt/lights.h>
#include <pbrt/lightsamplers.h>
#include <pbrt/cameras.h>
#include <pbrt/paramdict.h>
#include <pbrt/scene.h>
#include <pbrt/shapes.h>
#include <pbrt/util/mesh.h>
#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/file.h>
#include <pbrt/util/image.h>
#include <pbrt/util/lowdiscrepancy.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/transform.h>

#include <cmath>
#include <memory>

using namespace pbrt;

TEST(DiffuseAreaLight, EmissionDensityMatchesSupportedHemisphere) {
    Transform identity;
    TriangleMesh mesh(identity, false, {0, 1, 2},
                      {{0, 0, 0}, {2, 0, 0}, {0, 2, 0}}, {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    ASSERT_EQ(tris.size(), 1u);
    ConstantSpectrum one(1);
    Interaction intr(Point3f(.5f, .5f, 0), Normal3f(0, 0, 1), 0, nullptr);
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    for (bool twoSided : {false, true}) {
        DiffuseAreaLight light(identity, {}, &one, 1, tris[0], nullptr, {}, nullptr,
                               twoSided);
        // The reverse connection in BDPT may be just behind a one-sided emitter.
        for (Float z : {1.f, .5f, 0.f, -1.f / 1024, -1.f}) {
            Vector3f w(std::sqrt(1 - z * z), 0, z);
            Float pos, dir;
            light.PDF_Le(intr, w, &pos, &dir);
            EXPECT_EQ(pos, .5f);
            Float expected = twoSided ? std::abs(z) * InvPi / 2 : (z > 0 ? z * InvPi : 0);
            EXPECT_EQ(dir, expected);
        }
        for (Float u : {.25f, .75f}) {
            auto le = light.SampleLe({.25f, .5f}, {u, .625f}, lambda, 0);
            ASSERT_TRUE(le && le->intr);
            Float pos, dir;
            light.PDF_Le(*le->intr, le->ray.d, &pos, &dir);
            EXPECT_EQ(pos, le->pdfPos);
            EXPECT_EQ(dir, le->pdfDir);
        }
    }
}

TEST(DiffuseAreaLight, AlphaRejectionKeepsUnconditionalEmissionDensity) {
    Transform identity;
    TriangleMesh mesh(identity, false, {0, 1, 2}, {{0, 0, 2}, {2, 0, 2}, {0, 2, 2}},
                      {}, {}, {}, {}, {});
    auto triangles = Triangle::CreateTriangles(&mesh, {});
    ASSERT_EQ(1u, triangles.size());
    ConstantSpectrum one(1);
    FloatConstantTexture hidden(0), half(.5f), opaque(1);
    UVMapping uv;
    FloatBilerpTexture clear(&uv, 0, 0, 0, 0);
    auto lambda = SampledWavelengths::SampleUniform(.25f);
    auto check = [&](FloatTexture alpha, bool first, bool second, LightType type) {
        DiffuseAreaLight light(identity, {}, &one, 3, triangles[0], alpha, {}, nullptr,
                               false);
        EXPECT_EQ(type, light.Type());
        for (int i = 0; i < 2; ++i) {
            Point2f u = i ? Point2f(.5f, .875f) : Point2f(.375f, .375f);
            Point3f p = i ? Point3f(1.25f, .25f, 2) : Point3f(.375f, 1.25f, 2);
            bool emitted = i ? second : first;
            auto ss = triangles[0].Sample(u);
            ASSERT_TRUE(ss.has_value());
            EXPECT_EQ(p, ss->intr.p());
            Vector3f w(0, 0, 1);
            EXPECT_EQ(SampledSpectrum(emitted ? 3 : 0),
                      light.L(p, ss->intr.n, ss->intr.uv, w, lambda));
            auto sample = light.SampleLe(u, {.5f, .5f}, lambda, .25f);
            ASSERT_EQ(emitted, bool(sample));
            // The mask rejects draws without resampling or renormalizing
            // the area density, including at points that fail the test.
            Float pdfPos, pdfDir;
            light.PDF_Le(ss->intr, w, &pdfPos, &pdfDir);
            EXPECT_EQ(.5f, pdfPos);
            EXPECT_EQ(InvPi, pdfDir);
            if (!sample)
                continue;
            ASSERT_TRUE(sample->intr.has_value());
            EXPECT_EQ(p, sample->intr->p());
            EXPECT_EQ(.25f, sample->ray.time);
            EXPECT_EQ(w, sample->ray.d);
            EXPECT_EQ(pdfPos, sample->pdfPos);
            EXPECT_EQ(pdfDir, sample->pdfDir);
            EXPECT_EQ(SampledSpectrum(3), sample->L);
        }
    };
    check(&half, true, false, LightType::Area);
    check(&opaque, true, true, LightType::Area);
    check(&clear, false, false, LightType::Area);
    // A constant zero marks an invisible emitter that is still sampled.
    check(&hidden, true, true, LightType::DeltaPosition);
}

TEST(DiffuseAreaLight, OffsetCannotExposeBackOfEmitter) {
    Transform identity;
    TriangleMesh mesh(identity, false, {0, 1, 2},
                      {{0, 0, 0}, {2, 0, 0}, {0, 2, 0}}, {}, {}, {}, {}, Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    ASSERT_EQ(tris.size(), 1u);
    ConstantSpectrum one(1);
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    Point3f receiver(3, 1, -1.f / 1024), offset(3, 1, 1.f / 1024);
    for (bool twoSided : {false, true}) {
        DiffuseAreaLight light(identity, {}, &one, 1, tris[0], nullptr, {}, nullptr,
                               twoSided);
        auto ls = light.SampleLi(LightSampleContext(offset, {}, {}), {.25f, .5f},
                                 lambda, false);
        ASSERT_TRUE(ls && ls->L && ls->pdf > 0);
        const Interaction &p = ls->pLight;
        EXPECT_FALSE(light.IsBackfacing(p.n, -ls->wi));
        EXPECT_EQ(light.IsBackfacing(p.n, receiver - p.p()), !twoSided);
        EXPECT_FALSE(light.IsBackfacing(p.n, Vector3f(1, 0, 0)));
    }
}

TEST(PortalLight, SampledEdgesKeepTheirSupport) {
    Image image(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
    for (int c = 0; c < 3; ++c)
        image.SetChannel({0, 0}, c, 1);
    PortalImageInfiniteLight portal(
        Transform(), std::move(image), RGBColorSpace::sRGB, 1, "unit",
        {{-1, -1, 1}, {-1, 1, 1}, {1, 1, 1}, {1, -1, 1}}, {});
    Bounds3f scene({-2, -2, -2}, {2, 2, 2});
    portal.Preprocess(scene);
    auto lambda = SampledWavelengths::SampleUniform(.25f);
    LightSampleContext ctx(Point3f(0, -1, -.5f), {}, {});
    auto li = portal.SampleLi(ctx, Point2f(0, 5.f / 16), lambda, false);
    ASSERT_TRUE(bool(li));
    EXPECT_GT(li->pdf, 0);
    EXPECT_NEAR(li->pdf, portal.PDF_Li(ctx, li->wi, false), 1e-5f * li->pdf);
    EXPECT_GT(portal.Le(Ray(ctx.p(), li->wi), lambda)[0], 0);

    // A rounded unit x component must not zero the solid-angle Jacobian.
    Float z = sizeof(Float) == 4 ? Float(1) / (1 << 15) : Float(1) / (1 << 30);
    Vector3f grazing = Normalize(Vector3f(1, 0, z));
    Float pdfPos, pdfDir;
    portal.PDF_Le(Ray(Point3f(0, 0, 0), -grazing), &pdfPos, &pdfDir);
    EXPECT_NEAR(pdfDir * Sqr(Pi) * grazing.z, 1, 1e-5f);

    for (Point2f u : {Point2f(0, 0), Point2f(0, 1), Point2f(1, 0),
                      Point2f(0, .5f), Point2f(OneMinusEpsilon, .5f)}) {
        auto le = portal.SampleLe(u, Point2f(.5f, .5f), lambda, 0);
        ASSERT_TRUE(bool(le));
        EXPECT_GT(le->ray.d.x * (u.x == 0 ? 1 : -1), 0);
        if (u.y != .5f)
            EXPECT_EQ(std::abs(le->ray.d.x), std::abs(le->ray.d.y));
        EXPECT_GT(le->pdfDir, 0);
        portal.PDF_Le(le->ray, &pdfPos, &pdfDir);
        EXPECT_NEAR(le->pdfDir, pdfDir, 1e-5f * le->pdfDir);
    }
}

TEST(PortalLight, EmissionCrossesApertureBeforeScattering) {
    // A near portal is between the disk and the receiver. A far portal is
    // behind the disk, so testing only the forward half-ray would lose it.
    auto lambda = SampledWavelengths::SampleUniform(.25f);
    for (Float z : {Float(1), Float(5)}) {
        Image image(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
        for (int c = 0; c < 3; ++c)
            image.SetChannel({0, 0}, c, 1);
        PortalImageInfiniteLight portal(
            Transform(), std::move(image), RGBColorSpace::sRGB, 1, "unit",
            {{-1, -1, z}, {-1, 1, z}, {1, 1, z}, {1, -1, z}}, {});
        portal.Preprocess(Bounds3f({-2, -2, -2}, {2, 2, 2}));
        Point2f center(.5f, .5f);
        auto hit = portal.SampleLe(center, center, lambda, 0);
        ASSERT_TRUE(bool(hit));
        EXPECT_GT(hit->L[0], 0);
        EXPECT_GT(hit->pdfDir, 0);
        EXPECT_GT(hit->pdfPos, 0);
        EXPECT_EQ(portal.OnReceiverSide(hit->ray.o), z == 5);
        EXPECT_TRUE(portal.OnReceiverSide(Point3f()));
        EXPECT_FALSE(portal.OnReceiverSide(Point3f(0, 0, z)));
        EXPECT_FALSE(portal.OnReceiverSide(Point3f(0, 0, z + 1)));
        EXPECT_GT(portal.Le(Ray(Point3f(), -hit->ray.d), lambda)[0], 0);

        // Moving the point on the disk can miss either side of either axis.
        for (Point2f disk : {Point2f(.125f, .5f), Point2f(.875f, .5f),
                             Point2f(.5f, .125f), Point2f(.5f, .875f)}) {
            auto miss = portal.SampleLe(center, disk, lambda, 0);
            ASSERT_TRUE(bool(miss));
            EXPECT_EQ(miss->L[0], 0);
            EXPECT_EQ(miss->pdfPos, hit->pdfPos);
            EXPECT_EQ(miss->pdfDir, hit->pdfDir);
            Float pos, dir;
            portal.PDF_Le(miss->ray, &pos, &dir);
            EXPECT_EQ(miss->pdfPos, pos);
            EXPECT_EQ(miss->pdfDir, dir);
        }

        auto tilted = portal.SampleLe({.625f, .5f}, center, lambda, 0);
        ASSERT_TRUE(bool(tilted));
        EXPECT_EQ(tilted->L[0] > 0, z == 1);
        EXPECT_EQ(tilted->L[0], portal.Le(Ray(Point3f(), -tilted->ray.d), lambda)[0]);
    }
}

TEST(PortalLight, ResolvesDistantApertureEdges) {
    // At the centre of the sampling disk, o = -radius * d. For a power
    // of two the line crosses the origin exactly. Both corner offsets
    // can nevertheless round to -o, even on a line missing by a full width.
    Float large = sizeof(Float) == 4 ? 0x1p30 : 0x1p59;
    auto lambda = SampledWavelengths::SampleUniform(.25f);
    for (Float radius : {Float(1), large}) {
        Float h = radius / large;
        for (bool rotated : {false, true}) {
            auto corner = [=](Float x, Float y) {
                return rotated ? Point3f(3 * x, 4 * x, y) : Point3f(x, y, 0);
            };
            for (int side : {-2, -1, 0, 1}) {
                Float lo = side * h, hi = (side + 1) * h;
                Image image(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
                for (int c = 0; c < 3; ++c)
                    image.SetChannel({0, 0}, c, 1);
                PortalImageInfiniteLight portal(
                    Transform(), std::move(image), RGBColorSpace::sRGB, 1, "unit",
                    {corner(lo, -h), corner(lo, h), corner(hi, h), corner(hi, -h)}, {});
                portal.Preprocess(Bounds3f({0, 0, -radius}, {0, 0, radius}));
                auto sample = portal.SampleLe({.625f, .5f}, {.5f, .5f}, lambda, 0);
                ASSERT_TRUE(bool(sample));
                EXPECT_EQ(sample->ray(radius), Point3f());
                EXPECT_GT(sample->pdfPos, 0);
                EXPECT_GT(sample->pdfDir, 0);
                EXPECT_EQ(sample->L[0] > 0, lo <= 0 && hi >= 0);
            }
        }
    }
}

TEST(PortalLight, DirectAndEmissionDensitiesUseDifferentWindows) {
    Image image(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
    for (int c = 0; c < 3; ++c)
        image.SetChannel({0, 0}, c, 1);
    PortalImageInfiniteLight portal(
        Transform(), std::move(image), RGBColorSpace::sRGB, 1, "unit",
        {{-1, -1, 1}, {-1, 1, 1}, {1, 1, 1}, {1, -1, 1}}, {});
    Bounds3f scene({-2, -2, -2}, {2, 2, 2});
    portal.Preprocess(scene);
    LightSampleContext origin(Point3f(0, 0, 0), {}, {}), shifted(Point3f(-2, 0, 0), {}, {});
    Vector3f axis(0, 0, 1), outside = Normalize(Vector3f(2, 0, 1));

    // Only one quarter of the map is visible from the origin.
    EXPECT_NEAR(portal.PDF_Li(origin, axis, false), 4 / Sqr(Pi), 1e-7);
    EXPECT_EQ(portal.PDF_Li(origin, outside, false), 0);
    EXPECT_EQ(portal.PDF_Li(origin, outside, true), 0);
    EXPECT_GT(portal.PDF_Li(shifted, outside, false), 0);
    EXPECT_EQ(portal.PDF_Li(shifted, axis, false), 0);

    // The light subpath samples the entire map independently of the receiver.
    auto lambda = SampledWavelengths::SampleUniform(.25f);
    auto le = portal.SampleLe({.5f, .5f}, {.5f, .5f}, lambda, 0);
    ASSERT_TRUE(bool(le));
    EXPECT_NEAR(le->pdfDir, 1 / Sqr(Pi), 1e-7);
    std::vector<Light> lights{&portal};
    UniformLightSampler single(lights, Allocator());
    EXPECT_EQ(InfiniteLightDensity(lights, &single, le->ray.d), le->pdfDir);

    ConstantSpectrum white(1);
    UniformInfiniteLight sky(Transform(), &white, 1);
    sky.Preprocess(scene);
    lights.push_back(&sky);
    UniformLightSampler both(lights, Allocator());
    Float pdfPos, pdfDir;
    portal.PDF_Le(Ray(Point3f(0, 0, 0), -outside), &pdfPos, &pdfDir);
    EXPECT_GT(pdfDir, 0);
    EXPECT_EQ(InfiniteLightDensity(lights, &both, -outside),
              (pdfDir + UniformSpherePDF()) / 2);
    EXPECT_EQ(InfiniteLightIncidentDensity(lights, &both, origin, outside),
              UniformSpherePDF() / 2);
    Float shiftedPDF = portal.PDF_Li(shifted, outside, false);
    EXPECT_EQ(InfiniteLightIncidentDensity(lights, &both, shifted, outside),
              (shiftedPDF + UniformSpherePDF()) / 2);
    // A selected direction may round outside its original window.
    EXPECT_EQ(InfiniteLightIncidentDensity(lights, &both, origin, outside, &portal,
                                          shiftedPDF),
              (shiftedPDF + UniformSpherePDF()) / 2);
}

TEST(Scene, LightSetupDoesNotWaitForCamera) {
    // Only one thread may take jobs from the queue. The others wait at
    // ForEachThread's exit barrier until it has finished assembling the scene.
    Barrier ready(RunningThreads());
    ForEachThread([&] {
        if (!ready.Block())
            return;
        BasicScene scene;
        BasicSceneBuilder builder(&scene);
        ParsedParameter type(FileLoc{}), fov(FileLoc{});
        type.type = "string";
        type.name = "type";
        type.AddString("homogeneous");
        builder.MakeNamedMedium("fog", {&type}, {});
        builder.MediumInterface("fog", "fog", {});
        fov.type = "float";
        fov.name = "fov";
        fov.AddFloat(36);
        builder.Camera("perspective", {&fov}, {});
        builder.WorldBegin({});
        builder.MediumInterface("", "", {});
        builder.LightSource("distant", {}, {});
        builder.LightSource("infinite", {}, {});
        builder.EndOfFiles();

        // The newest jobs (lights) can finish without running the camera job.
        // With a single thread RunAsync executes everything immediately.
        std::map<int, pstd::vector<Light> *> areaLights;
        auto lights = scene.CreateLights({}, &areaLights);
        EXPECT_EQ(lights.size(), 2);
        if (RunningThreads() > 1)
            EXPECT_FALSE(fov.lookedUp);
        EXPECT_TRUE(bool(scene.GetCamera()));
        EXPECT_TRUE(fov.lookedUp);
        EXPECT_TRUE(bool(scene.GetSampler()));
        EXPECT_EQ(scene.CreateMedia().size(), 1);
    });
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(DiffuseAreaLight, TriangleIncidentDirectionAndAreaFallback) {
    Transform identity;
    TriangleMesh mesh(identity, false, {0, 1, 2},
                      {{-2, 2.4f, 4}, {1, 2.4f, 4}, {1, 2.4f, 6}}, {}, {}, {}, {},
                      Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());
    ConstantSpectrum one(1);
    DiffuseAreaLight light(identity, {}, &one, 1, tris[0], nullptr, {}, nullptr, true);
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    // The shading direction is normalized before applying the shadow offset.
    Point3f p(-1.99531925f, .763685286f, 4.49036169f);
    auto ls = light.SampleLi(LightSampleContext(p, {}, {}), {.830098391f, .356813461f},
                             lambda, true);
    ASSERT_TRUE(ls.has_value());
    EXPECT_EQ(ls->wi, Vector3f(.806542516f, .578554571f, .121506713f));

    // Below the spherical-area threshold, the same distance enters the PDF.
    Point3f far(2.11287785f, 2.38192511f, 16.9384594f);
    auto area = light.SampleLi(LightSampleContext(far, {}, {}), {.832102418f, .547049284f},
                               lambda, true);
    ASSERT_TRUE(area.has_value());
    EXPECT_EQ(area->pdf, 39657.75f);
}
#endif

TEST(ImageInfiniteLight, ByteRadiancePreservesDecodedPrecision) {
    for (auto encoding : {ColorEncoding::Linear, ColorEncoding::sRGB}) {
        Image image(PixelFormat::U256, {1, 1}, {"R", "G", "B"}, encoding);
        auto bytes = static_cast<uint8_t *>(image.RawPointer({0, 0}));
        bytes[0] = 17;
        bytes[1] = 98;
        bytes[2] = 143;
        RGB rgb(image.GetChannel({0, 0}, 0), image.GetChannel({0, 0}, 1),
                image.GetChannel({0, 0}, 2));
        auto lambda = SampledWavelengths::SampleUniform(.25f);
        auto cs = RGBColorSpace::sRGB;
        SampledSpectrum expected = RGBIlluminantSpectrum(*cs, rgb).Sample(lambda);

        ImageInfiniteLight light(Transform(), std::move(image), cs, 1, "unit", {});
        light.Preprocess(Bounds3f({-1, 0, 0}, {1, 0, 0}));
        LightSampleContext ctx(Point3fi(Point3f(0, 0, 0)), {}, {});
        auto li = light.SampleLi(ctx, {.23f, .35f}, lambda, false);
        auto le = light.SampleLe({.23f, .35f}, {.5f, .5f}, lambda, .375f);
        ASSERT_TRUE(bool(li));
        ASSERT_TRUE(bool(le));
        auto env = light.Le(Ray({0, 0, 0}, {0, 0, 1}), lambda);
        auto power = light.Phi(lambda);
        for (int i = 0; i < NSpectrumSamples; ++i) {
            EXPECT_EQ(expected[i], li->L[i]);
            EXPECT_EQ(expected[i], le->L[i]);
            EXPECT_EQ(expected[i], env[i]);
            EXPECT_EQ(4 * Pi * Pi * expected[i], power[i]);
        }
    }
}

TEST(ImageInfiniteLight, HalfRadianceKeepsFullCompensatedDensity) {
    Image image(PixelFormat::Half, {8, 8}, {"R", "G", "B"});
    for (int y = 0; y < 8; ++y)
        for (int x = 0; x < 8; ++x)
            for (int c = 0; c < 3; ++c)
                image.SetChannel({x, y}, c, 1);
    ImageInfiniteLight light(Transform(), std::move(image), RGBColorSpace::sRGB, 1,
                             "unit", {});
    LightSampleContext ctx(Point3fi(Point3f(0, 0, 0)), Normal3f(0, 0, 1), Normal3f(0, 0, 1));
    auto lambda = SampledWavelengths::SampleUniform(0.25f);
    for (bool compensated : {false, true}) {
        auto sample = light.SampleLi(ctx, {.23f, .35f}, lambda, compensated);
        ASSERT_TRUE(bool(sample));
        EXPECT_EQ(1 / (4 * Pi), sample->pdf);
        EXPECT_EQ(sample->pdf, light.PDF_Li(ctx, sample->wi, compensated));
    }
}

TEST(RGBAlbedoSpectrum, NeutralSampleMatchesScalarSigmoid) {
    auto lambda = SampledWavelengths::SampleUniform(0.25f);
    RGBAlbedoSpectrum spec(*RGBColorSpace::sRGB, RGB(.25f, .25f, .25f));
    auto sample = spec.Sample(lambda);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_EQ(spec(lambda[i]), sample[i]);
}

TEST(SpotLight, Power) {
    static ConstantSpectrum I(10.);
    Transform id;
    SpotLight light(id, MediumInterface(), &I, 1.f /* scale */, 60 /* total width */,
                    40 /* falloff start */);

    SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
    SampledSpectrum phi = light.Phi(lambda);

    int nSamples = 1024 * 1024;
    double phiSampled = 0;
    for (int i = 0; i < nSamples; ++i) {
        Vector3f w = SampleUniformSphere({RadicalInverse(0, i), RadicalInverse(1, i)});
        phiSampled += light.I(w, lambda)[0];
    }
    phiSampled /= (nSamples * UniformSpherePDF());

    EXPECT_LT(std::abs(phiSampled - phi[0]), 1e-3)
        << " qmc: " << phiSampled << ", closed-form: " << phi[0];
}

TEST(SpotLight, Sampling) {
    static ConstantSpectrum I(10.);
    SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);

    int widthStart[][2] = {{50, 0}, {40, 10}, {60, 5}, {70, 70}};
    Transform id;
    for (auto ws : widthStart) {
        SpotLight light(id, MediumInterface(), &I, 1.f /* scale */,
                        ws[0] /* total width */, ws[1] /* falloff start */);

        RNG rng;
        for (int i = 0; i < 100; ++i) {
            Point2f u1{rng.Uniform<Float>(), rng.Uniform<Float>()};
            Point2f u2{rng.Uniform<Float>(), rng.Uniform<Float>()};
            pstd::optional<LightLeSample> ls =
                light.SampleLe(u1, u2, lambda, 0 /* time */);
            EXPECT_TRUE(ls.has_value());
            EXPECT_TRUE(ls->ray.o == Point3f(0, 0, 0));
            EXPECT_EQ(1, ls->pdfPos);
            // Importance should be perfect, so a single sample should
            // compute power with zero variance.
            EXPECT_LT(std::abs(light.Phi(lambda)[0] - (ls->L / ls->pdfDir)[0]), 1e-3);
        }
    }
}

static Image MakeLightImage(Point2i res) {
    Image image(PixelFormat::Float, res, {"R", "G", "B"});
    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x) {
            Float val = 0;
            if (((x >= 30 && x <= 200) || x > 400) && y >= 40 && y <= 220) {
                val = .2 + std::sin(100 * x * y / Float(res[0] * res[1]));
                val = std::max(Float(0), val);
            }
            image.SetChannels({x, y}, {val, val, val});
        }
    return image;
}

TEST(GoniometricLight, Power) {
    Image image = MakeLightImage({256, 256});
    image = image.SelectChannels(image.GetChannelDesc({"R"}));

    SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
    static ConstantSpectrum I(10.);
    Transform id;
    GoniometricLight light(id, MediumInterface(), &I, 1.f, std::move(image), Allocator());

    SampledSpectrum phi = light.Phi(lambda);

    int sqrtSamples = 1024;
    int nSamples = sqrtSamples * sqrtSamples;
    double phiSampled = 0;
    for (Point2f u : Hammersley2D(nSamples)) {
        Vector3f w = SampleUniformSphere(u);
        phiSampled += light.I(w, lambda).Average();
    }
    phiSampled /= (nSamples * UniformSpherePDF());

    EXPECT_LT(std::abs(phiSampled - phi[0]), 3e-3)
        << " qmc: " << phiSampled << ", closed-form: " << phi[0];
}

static void testPhiVsSampled(Light light, SampledWavelengths &lambda) {
    double sum = 0;
    int count = 100000;
    for (int i = 0; i < count; ++i) {
        Point2f u1{RadicalInverse(0, i), RadicalInverse(1, i)};
        Point2f u2{RadicalInverse(2, i), RadicalInverse(3, i)};
        pstd::optional<LightLeSample> ls = light.SampleLe(u1, u2, lambda, 0 /* time */);
        if (!ls)
            continue;

        EXPECT_TRUE(ls->ray.o == Point3f(0, 0, 0));
        EXPECT_EQ(1, ls->pdfPos);
        sum += ls->L[0] / ls->pdfDir;
    }
    SampledSpectrum Phi = light.Phi(lambda);
    EXPECT_LT(std::abs(sum / count - Phi[0]) / Phi[0], 1e-2)
        << Phi[0] << ", sampled " << sum / count;
}

TEST(GoniometricLight, Sampling) {
    Image image = MakeLightImage({256, 256});
    image = image.SelectChannels(image.GetChannelDesc({"R"}));

    static ConstantSpectrum I(10.);
    static Transform id;
    GoniometricLight light(id, MediumInterface(), &I, 1.f, std::move(image), Allocator());
    SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
    testPhiVsSampled(Light(&light), lambda);
}

TEST(ProjectionLight, Power) {
    SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
    for (Point2i res : {Point2i(512, 256), Point2i(300, 900)}) {
        Image image = MakeLightImage(res);

        ProjectionLight light(Transform(), MediumInterface(), std::move(image),
                              RGBColorSpace::sRGB, 10 /* scale */, 30 /* fov */,
                              Allocator());

        SampledSpectrum phi = light.Phi(lambda);

        int nSamples = 1024 * 1024;
        double phiSampled = 0;
        for (Point2f u : Hammersley2D(nSamples)) {
            Vector3f w = SampleUniformSphere(u);
            phiSampled += light.I(w, lambda)[0];
        }
        phiSampled /= (nSamples * UniformSpherePDF());

        EXPECT_LT(std::abs(phiSampled - phi[0]), 1e-3)
            << "res: " << res << " qmc: " << phiSampled << ", closed-form: " << phi[0];
    }
}

TEST(ProjectionLight, Sampling) {
    for (Point2i res : {Point2i(512, 256), Point2i(300, 900)}) {
        Image image = MakeLightImage(res);

        SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
        ProjectionLight light(Transform(), MediumInterface(), std::move(image),
                              RGBColorSpace::sRGB, 10 /* scale */, 30 /* fov */,
                              Allocator());

        testPhiVsSampled(Light(&light), lambda);
    }
}

TEST(LightBounds, Basics) {
    LightBounds bounds(Bounds3f(Point3f(0, 0, 0), Point3f(.1, .1, .01)),
                       Vector3f(0, 0, 1), 1.f /* phi */,
                       std::cos(0.f) /* theta_o: normal spread */,
                       std::cos(Pi / 2) /* theta_e: falloff given visible normal */,
                       false /* two-sided */);

    // Positive importance for point on the emissive side
    {
        Interaction intr(Point3f(1, 1, 1), 0.f /* time */, (MediumInterface *)nullptr);
        EXPECT_GT(bounds.Importance(intr.p(), intr.n), 0);
    }

    // Zero importance for point on the non-emissive side
    {
        Interaction intr(Point3f(1, 1, -1), 0.f /* time */, (MediumInterface *)nullptr);
        EXPECT_EQ(bounds.Importance(intr.p(), intr.n), 0);
    }

    // Low importance when close to the emitter's plane (since cos theta)
    {
        Interaction intrHigh(Point3f(1, 1, 1), 0.f /* time */,
                             (MediumInterface *)nullptr);
        Float impHigh = bounds.Importance(intrHigh.p(), intrHigh.n);

        Interaction intrLow(Point3f(1, 1, .02), 0.f /* time */,
                            (MediumInterface *)nullptr);
        Float impLow = bounds.Importance(intrLow.p(), intrLow.n);

        EXPECT_LT(impLow / impHigh, .2);
    }
}

TEST(ImageInfiniteLight, IlluminanceChannelOrderAndAreaIlluminant) {
    auto makeParamF = [](const char *type, const char *name, Float v) {
        auto *p = new ParsedParameter(FileLoc());
        p->type = type;
        p->name = name;
        p->AddFloat(v);
        return p;
    };
    auto makeParamS = [](const char *name, const std::string &v) {
        auto *p = new ParsedParameter(FileLoc());
        p->type = "string";
        p->name = name;
        p->AddString(v);
        return p;
    };
    auto writeExr = [](const std::string &path, int w, int h,
                       const std::vector<std::string> &ch,
                       const std::vector<float> &vals,
                       const RGBColorSpace *cs = RGBColorSpace::sRGB) {
        Image img(PixelFormat::Float, {w, h}, ch);
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x)
                for (size_t c = 0; c < ch.size(); ++c)
                    img.SetChannel({x, y}, int(c), vals[c]);
        ImageMetadata md;
        md.colorSpace = cs;
        ASSERT_TRUE(img.Write(path, md));
    };

    const std::string pUnif = "iss37_v4o_unif.exr";
    const std::string pBgr = "iss37_v4o_bgr.exr";
    const std::string pAbgr = "iss37_v4o_abgr.exr";
    const std::string pBgrz = "iss37_v4o_bgrz.exr";
    const std::string pZero = "iss37_v4o_zero.exr";
    const std::string pAces = "iss37_v4o_aces.exr";

    writeExr(pUnif, 64, 64, {"R", "G", "B"}, {1.f, 1.f, 1.f});
    writeExr(pBgr, 16, 16, {"B", "G", "R"}, {0.f, 0.f, 10.f});
    writeExr(pAbgr, 16, 16, {"A", "B", "G", "R"}, {0.f, 0.f, 0.f, 10.f});
    writeExr(pBgrz, 16, 16, {"B", "G", "R", "Z"}, {0.f, 0.f, 10.f, 0.f});
    writeExr(pZero, 16, 16, {"R", "G", "B"}, {0.f, 0.f, 0.f});
    writeExr(pAces, 4, 4, {"R", "G", "B"}, {1.f, 1.f, 1.f}, RGBColorSpace::ACES2065_1);

    CameraTransform camT((AnimatedTransform(Transform())));
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(0.5f);
    Ray upRay(Point3f(0, 0, 0), Vector3f(0, 0, 1));

    ParsedParameterVector pvRef{makeParamF("float", "illuminance", 10.f)};
    ParameterDictionary dRef(pvRef, RGBColorSpace::sRGB);
    Light lRef = Light::Create("infinite", dRef, Transform(), camT, nullptr, nullptr,
                               Allocator());
    Float leRef = lRef.Le(upRay, lambda)[0];
    for (auto *p : pvRef)
        delete p;

    auto createInf = [&](const std::string &fn, Float target) {
        ParsedParameterVector pv{makeParamS("filename", fn),
                                 makeParamF("float", "illuminance", target)};
        ParameterDictionary d(pv, RGBColorSpace::sRGB);
        Light l = Light::Create("infinite", d, Transform(), camT, nullptr, nullptr,
                                Allocator());
        for (auto *p : pv)
            delete p;
        return l;
    };
    auto evalInf = [&](const std::string &fn) {
        return createInf(fn, 10).Le(upRay, lambda)[0];
    };

    // RGB sums rounded once per pixel change the 23 lux scale in both precisions.
    Image map(PixelFormat::Float, {7, 7}, {"R", "G", "B"});
    for (int y = 0; y < 7; ++y)
        for (int x = 0; x < 7; ++x)
            for (int c = 0; c < 3; ++c)
                map.SetChannel({x, y}, c, (1 + (1 + 3 * x + 5 * y + 11 * c) % 32) / 32.f);
    const std::string path = "infinite_illuminance_v4o.pfm";
    ASSERT_TRUE(map.Write(path));
    Light actual = createInf(path, 23);
    RemoveFile(path);
    constexpr Float scale = sizeof(Float) == 4 ? .1247376874089241f : .12473756609268845;
    ImageInfiniteLight expected(Transform(), std::move(map), RGBColorSpace::sRGB, scale,
                                path, Allocator());
    SampledSpectrum got = actual.Le(upRay, lambda), ref = expected.Le(upRay, lambda);
    for (int c = 0; c < NSpectrumSamples; ++c)
        EXPECT_EQ(got[c], ref[c]);

    Float leImg = evalInf(pUnif);
    EXPECT_NEAR(leImg, leRef, leRef * 0.01f);

    Float leBgr = evalInf(pBgr);
    Float leAbgr = evalInf(pAbgr);
    Float leBgrz = evalInf(pBgrz);
    EXPECT_TRUE(std::isfinite(leBgr) && leBgr > 0);
    EXPECT_NEAR(leAbgr, leBgr, leBgr * 1e-4f);
    EXPECT_NEAR(leBgrz, leBgr, leBgr * 1e-4f);

    Float leZero = evalInf(pZero);
    EXPECT_TRUE(std::isfinite(leZero));
    EXPECT_EQ(leZero, 0.f);

    // Textured DiffuseAreaLight uses imageColorSpace->illuminant (ACES2065-1),
    // not the scene colorSpace->illuminant (5x scaled here to catch mismatch strictly).
    ConstantSpectrum scaledSceneIllum(5.f);
    RGBColorSpace sceneCS(RGBColorSpace::sRGB->r, RGBColorSpace::sRGB->g,
                          RGBColorSpace::sRGB->b, &scaledSceneIllum,
                          RGBToSpectrumTable::sRGB, Allocator());
    TriangleMesh mesh(Transform(), false, {0, 1, 2},
                      {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}}, {}, {}, {}, {}, Allocator());
    pstd::vector<Shape> tris = Triangle::CreateTriangles(&mesh, Allocator());
    ASSERT_EQ(tris.size(), 1u);
    ParsedParameterVector pvAces{makeParamS("filename", pAces)};
    ParameterDictionary dAces(pvAces, &sceneCS);
    DiffuseAreaLight *alAces = DiffuseAreaLight::Create(
        Transform(), nullptr, dAces, &sceneCS, nullptr, Allocator(), tris[0],
        nullptr);
    for (auto *p : pvAces)
        delete p;
    SampledSpectrum expectedAces =
        RGBColorSpace::ACES2065_1->illuminant.Sample(lambda) /
        SpectrumToPhotometric(&RGBColorSpace::ACES2065_1->illuminant);
    SampledSpectrum gotAces =
        alAces->L(Point3f(0.1f, 0.1f, 0), Normal3f(0, 0, 1), Point2f(0.5f, 0.5f),
                  Vector3f(0, 0, 1), lambda);
    EXPECT_NEAR(gotAces[0], expectedAces[0], expectedAces[0] * 1e-4f);

    ParsedParameterVector pvAZero{makeParamS("filename", pZero),
                                  makeParamF("float", "power", 10.f)};
    ParameterDictionary dAZero(pvAZero, RGBColorSpace::sRGB);
    DiffuseAreaLight *alZero = DiffuseAreaLight::Create(
        Transform(), nullptr, dAZero, RGBColorSpace::sRGB, nullptr, Allocator(), tris[0],
        nullptr);
    for (auto *p : pvAZero)
        delete p;
    SampledSpectrum gotAZero =
        alZero->L(Point3f(0.1f, 0.1f, 0), Normal3f(0, 0, 1), Point2f(0.5f, 0.5f),
                  Vector3f(0, 0, 1), lambda);
    EXPECT_TRUE(std::isfinite(gotAZero[0]));
    EXPECT_EQ(gotAZero[0], 0.f);

    for (const auto &fn : {pUnif, pBgr, pAbgr, pBgrz, pZero, pAces})
        RemoveFile(fn);
}

TEST(PortalImageInfiniteLight, ProjectedSlopesAndDensity) {
    // A single texel makes SampleLe pass its random coordinates through
    // unchanged. The portal's local frame agrees with the world axes.
    Image image(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
    for (int c = 0; c < 3; ++c)
        image.SetChannel({0, 0}, c, 1);
    PortalImageInfiniteLight light(Transform(), std::move(image), RGBColorSpace::sRGB,
                                   1, "unit",
                                   {{-2, -2, 1}, {-2, 2, 1}, {2, 2, 1}, {2, -2, 1}}, {});
    light.Preprocess(Bounds3f({-2, -2, -2}, {2, 2, 2}));
    auto lambda = SampledWavelengths::SampleUniform(.25f);
    LightSampleContext ctx(Point3f(0, 0, 0), {}, {});

    // Round u * Pi and the subtraction in Float before evaluating tan.
    // The slopes below use MPFR round-to-nearest at the target precision.
    struct Case {
        Float u, slope;
    };
#ifdef PBRT_FLOAT_AS_DOUBLE
    // Dyadic samples across the center and both edges.
    const Case cases[] = {{.5, 0},
                          {0x1.ec378p-2, -0x1.f1d14b73a8d00p-5},
                          {0x1.05f22p-1, 0x1.2b004f9401cd1p-5},
                          {0x1.a351cp-2, -0x1.2b462bb88a5efp-2},
                          {0x1.70a4p-1, 0x1.a7910900a991ep-1},
                          {0x1.542ep-3, -0x1.bd39045d90a3ep+0},
                          {0x1.f1c4cp-1, 0x1.6d85ff12d7175p+3},
                          {0x1.1bb4p-6, -0x1.25d4ab831bca9p+4},
                          {0x1.f7226p-1, 0x1.25d4ab831bca9p+4},
                          {0x1p-12, -0x1.45f302ac47b51p+10},
                          {1 - 0x1p-12, 0x1.45f302ac47b51p+10}};
#else
    // The rounded angles at u = 1/4 and 3/4 differ in magnitude.
    const Case cases[] = {{.5f, 0},
                          {.75f, 0x1.fffffep-1f},
                          {.25f, -1.f},
                          {0x1.ffedfcp-3f, -0x1.000e28p+0f},
                          {0x1.800516p-1f, 0x1.001000p+0f},
                          {0x1.ffeba4p-3f, -0x1.001000p+0f},
                          {0x1.ffeba2p-3f, -0x1.001002p+0f},
                          {0x1p-5f, -0x1.44e6c6p+3f},
                          {1 - 0x1p-5f, 0x1.44e6c6p+3f}};
#endif
    for (auto [u, slope] : cases) {
        EXPECT_EQ(math::tan(-PiOver2 + u * Pi), slope);
        for (bool vertical : {false, true}) {
            Point2f uv = vertical ? Point2f(.5f, u) : Point2f(u, .5f);
            auto le = light.SampleLe(uv, {.5f, .5f}, lambda, .375f);
            if (!le)
                FAIL();
            Vector3f dir = vertical ? Vector3f(0, slope, 1) : Vector3f(slope, 0, 1);
            EXPECT_EQ(le->ray.d, -Normalize(dir));
            Float pos, pdf;
            light.PDF_Le(le->ray, &pos, &pdf);
            EXPECT_EQ(pos, le->pdfPos);
            EXPECT_NEAR(pdf, le->pdfDir, 1e-6f);
            EXPECT_GT(pdf, 0);

            auto li = light.SampleLi(ctx, uv, lambda, true);
            if (!li)
                FAIL();
            EXPECT_GT(li->pdf, 0);
            EXPECT_NEAR(li->pdf, light.PDF_Li(ctx, li->wi, true), 1e-6f);
        }
    }
#ifdef PBRT_FLOAT_AS_DOUBLE
    // A single horizon axis rounds its squared direction cosine to one.
    // Use a corner so the Jacobian stays nonzero at the exact endpoints.
    for (Float v : {0., 1.}) {
        auto le = light.SampleLe({0, v}, {.5f, .5f}, lambda, .375f);
        ASSERT_TRUE(bool(le));
        constexpr Float slope = 0x1.d02967c31cdb5p+53;
        EXPECT_EQ(le->ray.d, -Normalize(Vector3f(-slope, v ? slope : -slope, 1)));
        EXPECT_TRUE(IsFinite(le->pdfDir));
        EXPECT_GT(le->pdfDir, 0);
        Float pos, pdf;
        light.PDF_Le(le->ray, &pos, &pdf);
        EXPECT_EQ(pos, le->pdfPos);
        EXPECT_NEAR(pdf / le->pdfDir, 1., 1e-12);
    }
#endif
}

TEST(ProjectionLight, ProjectedAreaAndDensity) {
    // For one white texel sampled on axis, the directional PDF is 1 / A.
    // Compute 4 tan^2(Radians(fov) / 2) with MPFR, rounding each step in
    // Float. In the first case, two adjacent slopes have the same reciprocal.
    // Recovering the slope from the projection matrix would change the area.
    struct Case {
        Float fov, area;
    };
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Case cases[] = {{87.05493421739538, 0x1.cdf59f24fffc6p+1},
                          {144, 0x1.2f1bbcdcbfa51p+5}};
#else
    const Case cases[] = {{144, 0x1.2f1bc2p+5f}, {90.012f, 0x1.001b78p+2f}};
#endif
    for (auto [fov, area] : cases) {
        Image image(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
        for (int c = 0; c < 3; ++c)
            image.SetChannel({0, 0}, c, 1);
        ProjectionLight light(Transform(), {}, std::move(image), RGBColorSpace::sRGB,
                              1, fov, {});
        auto lambda = SampledWavelengths::SampleVisible(.5f);
        auto le = light.SampleLe({.5f, .5f}, {.5f, .5f}, lambda, 0);
        ASSERT_TRUE(le.has_value());
        EXPECT_EQ(le->ray.d, Vector3f(0, 0, 1));
        EXPECT_EQ(le->pdfDir, 1 / area);
        Float pos, dir;
        light.PDF_Le(le->ray, &pos, &dir);
        EXPECT_EQ(dir, 1 / area);
        EXPECT_EQ(light.Phi(lambda)[0], area * le->L[0]);
    }
}

namespace {
struct LightInputs : SceneParameters {
    pstd::pmr::monotonic_buffer_resource arena;
    Light Create(const char *name) {
        CameraTransform camera{AnimatedTransform(Transform())};
        return Light::Create(name, Dict(), Transform(), camera, nullptr, nullptr,
                             Allocator(&arena));
    }
};

TEST(Light, PointAndSpotDeltaDensities) {
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    for (bool spot : {false, true}) {
        LightInputs in;
        in.Floats("spectrum", "I", {300, 1, 830, 1});
        in.Floats("point3", "from", {1, 2, 3});
        in.Floats("float", "power", {10});
        if (spot) {
            in.Floats("point3", "to", {1, 2, 4});
            in.Floats("float", "coneangle", {60});
            in.Floats("float", "conedeltaangle", {30});
        }
        Light light = in.Create(spot ? "spot" : "point");
        EXPECT_EQ(LightType::DeltaPosition, light.Type());
        ConstantSpectrum one(1);
        Float power = light.Phi(lambda)[0] * SpectrumToPhotometric(&one);
        EXPECT_NEAR(10, power, 320 * MachineEpsilon);
        LightSampleContext nearCtx(Point3f(1, 2, 5), {}, {}), farCtx(Point3f(1, 2, 7), {}, {});
        auto a = light.SampleLi(nearCtx, {}, lambda), b = light.SampleLi(farCtx, {}, lambda);
        ASSERT_TRUE(a.has_value());
        ASSERT_TRUE(b.has_value());
        EXPECT_EQ(Point3f(1, 2, 3), a->pLight.p());
        EXPECT_EQ(Vector3f(0, 0, -1), a->wi);
        EXPECT_EQ(1, a->pdf);
        EXPECT_EQ(0, light.PDF_Li(nearCtx, a->wi));
        EXPECT_EQ(a->L, b->L * 4);
        if (spot)
            EXPECT_FALSE(light.SampleLi(LightSampleContext(Point3f(), {}, {}), {}, lambda)
                             .has_value());
        // Select both the inner cone and its smooth falloff.
        for (Float region : {.125f, .875f}) {
            auto s = light.SampleLe({.375f, .625f}, {region, .5f}, lambda, .25f);
            ASSERT_TRUE(s.has_value());
            EXPECT_EQ(.25f, s->ray.time);
            EXPECT_EQ(1, s->pdfPos);
            EXPECT_GT(s->pdfDir, 0);
            Float pos, dir;
            light.PDF_Le(s->ray, &pos, &dir);
            EXPECT_EQ(0, pos);
            EXPECT_NEAR(s->pdfDir, dir, 32 * MachineEpsilon * dir);
            EXPECT_NEAR(light.Phi(lambda)[0], s->L[0] / dir, 1e-5 * light.Phi(lambda)[0]);
        }
    }
}

TEST(Light, DistantAndUniformEmissionDisks) {
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    ConstantSpectrum two(2);
    UniformInfiniteLight uniform({}, &two, 1.5f);
    DistantLight distant({}, &two, 1.5f);
    LightSampleContext ctx(Point3f(1, 0, 0), {}, {});
    for (bool delta : {false, true}) {
        Light light = delta ? Light(&distant) : Light(&uniform);
        EXPECT_FALSE(light.Bounds().has_value());
        auto type = delta ? LightType::DeltaDirection : LightType::Infinite;
        EXPECT_EQ(type, light.Type());
        for (Float r : {Float(0x1.04p-15), Float(4)}) {
            light.Preprocess(Bounds3f({-r, 0, 0}, {r, 0, 0}));
            auto li = light.SampleLi(ctx, {.25f, .75f}, lambda);
            ASSERT_TRUE(li.has_value());
            EXPECT_EQ(SampledSpectrum(3), li->L);
            EXPECT_EQ(delta ? 1 : Inv4Pi, li->pdf);
            EXPECT_EQ(delta ? 0 : Inv4Pi, light.PDF_Li(ctx, li->wi));
            EXPECT_EQ(delta, light.SampleLi(ctx, {}, lambda, true).has_value());
            EXPECT_EQ(0, light.PDF_Li(ctx, li->wi, true));
            if (delta) {
                EXPECT_EQ(Vector3f(0, 0, 1), li->wi);
                EXPECT_EQ(ctx.p() + Vector3f(0, 0, 2 * r), li->pLight.p());
            } else
                EXPECT_EQ(li->L, light.Le(Ray(ctx.p(), li->wi), lambda));

            auto le = light.SampleLe({.5f, .5f}, {.5f, .5f}, lambda, .375f);
            ASSERT_TRUE(le.has_value());
            EXPECT_EQ(.375f, le->ray.time);
            EXPECT_EQ(SampledSpectrum(3), le->L);
            EXPECT_NEAR(0, Distance(Point3f(), le->ray(r)), 1e-6 * r);
            EXPECT_EQ(1 / (Pi * (r * r)), le->pdfPos);
            EXPECT_EQ(delta ? 1 : Inv4Pi, le->pdfDir);
            Float pos, dir;
            light.PDF_Le(le->ray, &pos, &dir);
            EXPECT_EQ(delta ? 1 / (Pi * r * r) : le->pdfPos, pos);
            EXPECT_EQ(delta ? 0 : Inv4Pi, dir);
            Float flux = 3 * Pi * (r * r) * (delta ? 1 : 4 * Pi);
            EXPECT_NEAR(flux, light.Phi(lambda)[0], 8 * MachineEpsilon * flux);
        }
    }
}

TEST(Light, InfiniteImageCellDensities) {
    // Each equal-area cell covers pi steradians. The compensated weights are
    // max(value - 2.5, 0), so only the second row contributes.
    Image image(PixelFormat::Float, {2, 2}, {"R", "G", "B"});
    for (int i = 0; i < 4; ++i)
        for (int c = 0; c < 3; ++c)
            image.SetChannel({i % 2, i / 2}, c, i + 1);
    Transform rotation = RotateY(37);
    ImageInfiniteLight env(rotation, std::move(image), RGBColorSpace::sRGB, 2, "", {});
    Light light = &env;
    light.Preprocess(Bounds3f({-2, 0, 0}, {2, 0, 0}));
    EXPECT_FALSE(light.Bounds().has_value());
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    LightSampleContext ctx(Point3f(), {}, {});
    SampledSpectrum sum(0);
    for (int i = 0; i < 4; ++i) {
        Vector3f wi = rotation(EqualAreaSquareToSphere(
            Point2f((i % 2 + .5f) / 2, (i / 2 + .5f) / 2)));
        Float pdf = Float(i + 1) / (10 * Pi);
        Float compensated = i < 2 ? 0 : (i == 2 ? .25f : .75f) / Pi;
        EXPECT_NEAR(pdf, light.PDF_Li(ctx, wi), 8 * MachineEpsilon * pdf);
        EXPECT_NEAR(compensated, light.PDF_Li(ctx, wi, true),
                    8 * MachineEpsilon * compensated);
        RGB rgb(i + 1, i + 1, i + 1);
        auto L = 2 * RGBIlluminantSpectrum(*RGBColorSpace::sRGB, rgb).Sample(lambda);
        EXPECT_EQ(L, light.Le(Ray(ctx.p(), wi), lambda));
        sum += L;
        Float pos, dir;
        light.PDF_Le(Ray(Point3f(wi * 2), -wi), &pos, &dir);
        EXPECT_EQ(Inv4Pi, pos);
        EXPECT_NEAR(pdf, dir, 8 * MachineEpsilon * pdf);
    }
    auto flux = light.Phi(lambda);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_NEAR(4 * Sqr(Pi) * sum[i], flux[i], 16 * MachineEpsilon * flux[i]);

    for (Point2f u : {Point2f(.125f, .125f), Point2f(.625f, .875f)}) {
        auto le = light.SampleLe(u, {.5f, .5f}, lambda, .5f);
        ASSERT_TRUE(le.has_value());
        EXPECT_EQ(.5f, le->ray.time);
        EXPECT_NEAR(0, Distance(Point3f(), le->ray(2)), 1e-6);
        for (bool partial : {false, true}) {
            auto li = light.SampleLi(ctx, u, lambda, partial);
            ASSERT_TRUE(li.has_value());
            EXPECT_GT(li->pdf, 0);
            EXPECT_EQ(li->pdf, light.PDF_Li(ctx, li->wi, partial));
            EXPECT_EQ(li->L, light.Le(Ray(ctx.p(), li->wi), lambda));
            if (!partial) {
                EXPECT_EQ(-li->wi, le->ray.d);
                EXPECT_EQ(li->pdf, le->pdfDir);
                EXPECT_EQ(li->L, le->L);
            }
        }
    }
}

TEST(Light, InfiniteImagePDFPreservesDirection) {
    Image image(PixelFormat::Float, {2, 2}, {"R", "G", "B"});
    for (int c = 0; c < 3; ++c)
        image.SetChannel({1, 1}, c, 1);
    ImageInfiniteLight light({}, std::move(image), RGBColorSpace::sRGB, 1, "", {});
    light.Preprocess(Bounds3f({-1, -1, -1}, {1, 1, 1}));
    LightSampleContext ctx(Point3f(), {}, {});
    // Renormalizing this direction moves it into a different texel.
    Vector3f wi(-0x1p-11, 0, 1);
    for (bool partial : {false, true})
        EXPECT_EQ(1 / Pi, light.PDF_Li(ctx, wi, partial));
    Float pos, dir;
    light.PDF_Le(Ray(ctx.p(), -wi), &pos, &dir);
    EXPECT_EQ(1 / Pi, dir);
}

TEST(Light, GoniometricFilePowerAndRelativeIntensity) {
    for (bool rgb : {false, true}) {
        const char *file = rgb ? "gonio-rgb.exr" : "gonio-y.exr";
        Image map = rgb ? Image(PixelFormat::Float, {2, 2}, {"R", "G", "B"})
                        : Image(PixelFormat::Float, {2, 2}, {"Y"});
        for (int i = 0; i < 4; ++i)
            for (int c = 0; c < map.NChannels(); ++c) {
                // Each RGB cell has the same average as its Y counterpart.
                Float value = rgb && i < 3 ? (i == c ? 3 * (i + 1) : 0) : i + 1;
                map.SetChannel({i % 2, i / 2}, c, value);
            }
        ASSERT_TRUE(map.Write(file));
        LightInputs in;
        in.Add("string", "filename").AddString(file);
        in.Floats("spectrum", "I", {300, 1, 830, 1});
        in.Floats("float", "power", {10});
        Light light = in.Create("goniometric");
        EXPECT_TRUE(RemoveFile(file));
        ASSERT_TRUE(light.Is<GoniometricLight>());
        auto lambda = SampledWavelengths::SampleUniform(.5f);
        Float phi = light.Phi(lambda)[0];
        ConstantSpectrum one(1);
        EXPECT_NEAR(10, phi * SpectrumToPhotometric(&one), 320 * MachineEpsilon);
        for (int i = 0; i < 4; ++i) {
            Point2f uv((i % 2 + .5f) / 2, (i / 2 + .5f) / 2);
            auto w = EqualAreaSquareToSphere(uv);
            auto I = light.Cast<GoniometricLight>()->I(w, lambda);
            EXPECT_NEAR(Float(i + 1) / 10, I[0] * Pi / phi, 32 * MachineEpsilon);
        }
    }
}

TEST(Light, InvisibleEmitterKeepsLightSampling) {
    Transform identity;
    TriangleMesh mesh(identity, false, {0, 1, 2}, {{-1, -1, 0}, {1, -1, 0}, {0, 1, 0}},
                      {}, {}, {}, {}, Allocator());
    auto tri = Triangle::CreateTriangles(&mesh, Allocator());
    ASSERT_EQ(1u, tri.size());
    FloatConstantTexture alpha(0);
    LightInputs in;
    in.Floats("rgb", "L", {1, 1, 1});
    auto make = [&](FloatTexture mask) {
        return Light::CreateArea("diffuse", in.Dict(), identity, {}, tri[0], mask,
                                 nullptr, Allocator(&in.arena));
    };
    auto visible = make(nullptr), hidden = make(&alpha);
    EXPECT_EQ(LightType::Area, visible.Type());
    EXPECT_EQ(LightType::DeltaPosition, hidden.Type());
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    Point3f p;
    Vector3f w(0, 0, 1);
    auto front = visible.L(p, Normal3f(w), {}, w, lambda);
    EXPECT_GT(front[0], 0);
    EXPECT_EQ(SampledSpectrum(0), visible.L(p, Normal3f(w), {}, -w, lambda));
    LightSampleContext ctx(Point3f(0, 0, 1), {}, {});
    auto a = visible.SampleLi(ctx, {.25f, .625f}, lambda);
    auto b = hidden.SampleLi(ctx, {.25f, .625f}, lambda);
    ASSERT_TRUE(a.has_value());
    ASSERT_TRUE(b.has_value());
    EXPECT_EQ(front, b->L);
    EXPECT_EQ(a->wi, b->wi);
    EXPECT_EQ(a->pdf, b->pdf);
    EXPECT_EQ(visible.Phi(lambda), hidden.Phi(lambda));
}
}  // namespace

TEST(Light, DiagnosticsDistinguishEmitterAndCone) {
    ConstantSpectrum one(1);
    Transform identity;
    PointLight point(identity, {}, &one, 1.25f);
    DistantLight sun(identity, &one, 2.5f);
    UniformInfiniteLight sky(identity, &one, 1);
    SpotLight spot(identity, {}, &one, 1, 45, 30);
    std::string pointInfo = Light(&point).ToString();
    std::string sunInfo = Light(&sun).ToString();
    EXPECT_NE(pointInfo.find("PointLight type: DeltaPosition"), std::string::npos);
    EXPECT_NE(pointInfo.find("scale: 1.25"), std::string::npos);
    EXPECT_NE(sunInfo.find("DistantLight type: DeltaDirection"), std::string::npos);
    EXPECT_NE(sunInfo.find("scale: 2.5"), std::string::npos);
    EXPECT_NE(Light(&sky).ToString().find("UniformInfiniteLight type: Infinite"),
              std::string::npos);

    // The 30-degree inner cone and 45-degree outer cone are distinct from
    // the 15-degree transition used by the light hierarchy.
    std::string cone = Light(&spot).ToString();
    EXPECT_NE(cone.find("cosFalloffStart: 0.8660"), std::string::npos);
    EXPECT_NE(cone.find("cosFalloffEnd: 0.7071"), std::string::npos);
    auto bound = spot.Bounds();
    ASSERT_TRUE(bound.has_value());
    EXPECT_NE(bound->ToString().find("cosTheta_o: 0.8660"), std::string::npos);
    EXPECT_NE(bound->ToString().find("cosTheta_e: 0.9659"), std::string::npos);
}
