// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>

#include <pbrt/cameras.h>
#include <pbrt/filters.h>
#include <pbrt/media.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/file.h>
#include <pbrt/util/memory.h>
#include <pbrt/wavefront/intersect.h>
#include <pbrt/wavefront/interface_cycle.h>
#include <pbrt/wavefront/workitems.h>

using namespace pbrt;

TEST(Wavefront, InterfaceCycleRequiresRepeatedRayState) {
    RayWorkItem paths[2]{};
    paths[0].ray = Ray(Point3f(0, 0, 1), Vector3f(0, 0, 1));
    paths[1].ray = paths[0].ray;
    paths[1].pixelIndex = 1;
    InterfaceCycleDetector detector;
    EXPECT_FALSE(detector.Repeated(paths, 0));
    EXPECT_FALSE(detector.Repeated(paths, 2));
    // The same origin at a later scattering event is a different state.
    paths[0].depth = 1;
    EXPECT_FALSE(detector.Repeated(paths, 2));
    RayWorkItem tmp = paths[0];
    paths[0] = paths[1];
    paths[1] = tmp;
    paths[1].ray.o.z = 2;
    EXPECT_FALSE(detector.Repeated(paths, 2));
    paths[1].ray.o.z = 1;
    EXPECT_TRUE(detector.Repeated(paths, 2));

    InterfaceCycleDetector advancing;
    int pass = 0;
    for (int i = 0; i < 10000; ++i) {
        paths[0].ray.o.z = i;
        ASSERT_FALSE(advancing.Repeated(paths, 1));
        ASSERT_EQ(i & 1, pass & 1);
        ASSERT_EQ(i <= 3, pass <= 3);
        ASSERT_EQ((i > 3 && (i - 3) % 8 == 1), pass == 4);
        pass = NextWavefrontPass(pass, 3);
    }
}

TEST(MaterialEvalWorkItem, CarriesPositionDifferentialsAndGeometricNormal) {
    MaterialEvalWorkItem<DiffuseMaterial> w{};
    w.n = Normal3f(0, 0, 1);
    w.ns = Normal3f(0, 1, 0);
    w.faceIndex = 7;
    Vector3f dx(1, 2, 3), dy(-4, 5, 6);
    auto bump = w.GetNormalBumpEvalContext(dx, dy, 1, 2, 3, 4);
    auto material = w.GetMaterialEvalContext(dx, dy, 1, 2, 3, 4, w.ns, w.dpdus);
    EXPECT_EQ(w.ns, bump.shading.n);
    EXPECT_EQ(w.ns, material.ns);
    auto check = [&](TextureEvalContext ctx) {
        EXPECT_EQ(dx, ctx.dpdx);
        EXPECT_EQ(dy, ctx.dpdy);
        EXPECT_EQ(w.n, ctx.n);
        EXPECT_EQ(7, ctx.faceIndex);
        EXPECT_EQ(1, ctx.dudx);
        EXPECT_EQ(2, ctx.dudy);
        EXPECT_EQ(3, ctx.dvdx);
        EXPECT_EQ(4, ctx.dvdy);
    };
    check(bump);
    check(material);
}

TEST(WavefrontMixFilter, NestedImageAmountUsesGeometricFootprint) {
    BoxFilter filter(Vector2f(.5f, .5f));
    PixelSensor sensor(RGBColorSpace::sRGB, nullptr, 1, {});
    Point2i res(8, 8);
    RGBFilm film(FilmBaseParameters(res, Bounds2i(Point2i(0, 0), res), &filter, 35,
                                    &sensor, "test.exr"), RGBColorSpace::sRGB);
    CameraBaseParameters base;
    base.film = &film;
    base.cameraTransform = CameraTransform(AnimatedTransform(Transform()));
    OrthographicCamera camera(base, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0, 4);

    // At this UV the base texel is black, while the coarsest mip is almost
    // white. Scaling by two makes the filtered choice independent of the hash.
    Image image(PixelFormat::Float, Point2i(4, 4), {"R", "G", "B"});
    for (int y = 0; y < 4; ++y)
        for (int x = 0; x < 4; ++x)
            for (int c = 0; c < 3; ++c)
                image.SetChannel(Point2i(x, y), c, (x || y) ? 1 : 0);
    const char *path = "wavefront-mix.pfm";
    ASSERT_TRUE(image.Write(path));
    UVMapping mapping;
    FloatImageTexture amount(&mapping, path, {FilterFunction::Trilinear},
                             WrapMode::Repeat, 2, false, ColorEncoding::Linear, {});
    EXPECT_TRUE(RemoveFile(path));

    DiffuseMaterial diffuse(nullptr, nullptr, nullptr);
    Material leaves[2] = {nullptr, &diffuse};
    MixMaterial inner(leaves, &amount, 1, 2);
    FloatConstantTexture one(1);
    Material branches[2] = {nullptr, &inner};
    MixMaterial outer(branches, &one, 3, 4);

    SurfaceInteraction si;
    si.material = &outer;
    si.pi = Point3fi(Point3f(0, 0, 2));
    si.uv = Point2f(.125f, .875f);
    si.wo = Vector3f(0, 0, -1);
    si.n = Normal3f(0, 0, 1);
    si.dpdu = Vector3f(.125f, 0, 0);
    si.dpdv = Vector3f(0, .125f, 0);
    si.shading.n = Normal3f(1, 0, 0);
    si.shading.dpdu = Vector3f(0, 128, 0);
    si.shading.dpdv = Vector3f(0, 0, 128);
    si.time = .25f;
    MediumSampleWorkItem w{};
    w.material = si.material;
    w.pi = si.pi;
    w.n = si.n;
    w.dpdu = si.dpdu;
    w.dpdv = si.dpdv;
    w.ns = si.shading.n;
    w.dpdus = si.shading.dpdu;
    w.dpdvs = si.shading.dpdv;
    w.wo = si.wo;
    w.uv = si.uv;
    w.ray.time = si.time;

    bool saved = Options->disableTextureFiltering;
    for (bool disabled : {false, true}) {
        Options->disableTextureFiltering = disabled;
        WavefrontMixFilter mixFilter(&camera, 4);
        si.ComputeDifferentials(RayDifferential(), &camera, 4);
        Material reference = inner.ChooseMaterial(UniversalTextureEvaluator(), si);
        EXPECT_EQ(!disabled, reference.Is<DiffuseMaterial>());
        // Only the geometric data should reach the mix, not stale derivatives.
        si.dudx = si.dvdy = disabled ? 1 : 0;
        EXPECT_EQ(reference, mixFilter.Resolve(si));
        EXPECT_EQ(reference, mixFilter.Resolve(w));
    }
    Options->disableTextureFiltering = saved;
}

TEST(MediumSampleQueue, PushRayWorkItemPreservesDepth) {
    Allocator alloc;
    MediumSampleQueue queue(4, alloc);

    MediumSampleWorkItem sentinel{};
    sentinel.depth = 999;
    sentinel.pixelIndex = 12345;
    sentinel.tMax = 42.f;
    queue.Push(sentinel);
    queue.Reset();

    RayWorkItem r{};
    r.ray = Ray(Point3f(1, 2, 3), Vector3f(0, 0, 1));
    r.depth = 3;
    r.lambda = SampledWavelengths::SampleUniform(0.5f);
    r.pixelIndex = 7;
    r.beta = SampledSpectrum(0.5f);
    r.r_u = SampledSpectrum(1.f);
    r.r_l = SampledSpectrum(0.25f);
    r.specularBounce = 1;
    r.anyNonSpecularBounces = 1;
    r.etaScale = 1.5f;

    int idx = queue.Push(r, Infinity);
    ASSERT_EQ(0, idx);
    MediumSampleWorkItem out = queue[idx];
    EXPECT_EQ(3, out.depth);
    EXPECT_EQ(7, out.pixelIndex);
    EXPECT_EQ(Infinity, out.tMax);
    EXPECT_EQ(1, out.specularBounce);
    EXPECT_EQ(1, out.anyNonSpecularBounces);
    EXPECT_EQ(1.5f, out.etaScale);
}

TEST(ShadowRay, ExtremeMediumBoundaryDistances) {
    const Float step = sizeof(Float) == 4 ? Float(0x1p-80) : Float(0x1p-560);
    ConstantSpectrum zero(0), one(1);
    SOA<PixelSampleState> pixels(1, Allocator());
    pixels.pPixel[0] = Point2i(0, 0);
    pixels.sampleIndex[0] = 0;
    pixels.depth[0] = 0;
    for (Float distance : {step, Float(1), 1 / step}) {
        // A transparent boundary halfway to the light ends the medium.
        // The first segment's optical depth is 64, so its absorption event
        // precedes the boundary for every representable sampler output.
        HomogeneousMedium medium(&one, &zero, 128 / distance, &zero, 0, 0, Allocator());
        ShadowRayWorkItem sr{};
        sr.ray = Ray(Point3f(0, 0, 0), Vector3f(0, distance, 0), 0, &medium);
        EXPECT_EQ(.5f, ShadowBoundaryParameter(sr.ray, sr.ray(.5f)));
        EXPECT_EQ(0, ShadowBoundaryParameter(sr.ray, sr.ray.o));
        sr.tMax = 1;
        sr.Ld = sr.r_u = SampledSpectrum(1);
        sr.lambda = SampledWavelengths::SampleUniform(.5f);
        pixels.L[0] = SampledSpectrum(0.f);
        int escaped = 0;
        TraceTransmittance(
            sr, &pixels,
            [](Ray ray, Float) { return TransmittanceTraceResult{true, ray(.5f), nullptr}; },
            [&](Point3f p) {
                ++escaped;
                return Ray(p, Vector3f(0, 0, 0));
            });
        SampledSpectrum L = pixels.L[0];
        EXPECT_EQ(0, escaped);
        EXPECT_EQ(0, L[0]);
    }
}
