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

TEST(Wavefront, PixelUpdatesPreserveNeighboringWavelengthsAndSamples) {
    pstd::pmr::monotonic_buffer_resource arena;
    SOA<PixelSampleState> pixels(3, Allocator(&arena));
    PixelSampleState state{};
    state.lambda = SampledWavelengths::SampleUniform(.125f);
    state.cameraRayWeight = SampledSpectrum({1, 2, 3, 4});
    state.samples.direct = {Point2f(.25f, .5f), .75f};
    state.samples.indirect = {.125f, .375f, Point2f(.625f, .875f)};
    state.samples.haveSubsurface = true;
    state.samples.subsurface = {.875f, Point2f(.375f, .625f)};
    for (int i = 0; i < 3; ++i) {
        state.pPixel = Point2i(i, 7);
        state.L = SampledSpectrum(i + 1);
        pixels[i] = state;
    }

    auto hero = SampledWavelengths::SampleVisible(.25f);
    hero.TerminateSecondary();
    SampledSpectrum radiance({.5f, 1, 2, 4});
    pixels.lambda.Store(1, hero);
    pixels.L.Store(1, radiance);
    for (int i = 0; i < 3; ++i) {
        PixelSampleState saved = pixels[i];
        EXPECT_EQ(Point2i(i, 7), saved.pPixel);
        EXPECT_EQ(i == 1 ? hero : state.lambda, saved.lambda);
        EXPECT_EQ(i == 1 ? radiance : SampledSpectrum(i + 1), saved.L);
        EXPECT_EQ(state.cameraRayWeight, saved.cameraRayWeight);
        EXPECT_EQ(state.samples.direct.u, saved.samples.direct.u);
        EXPECT_EQ(state.samples.direct.uc, saved.samples.direct.uc);
        EXPECT_EQ(state.samples.indirect.u, saved.samples.indirect.u);
        EXPECT_EQ(state.samples.indirect.rr, saved.samples.indirect.rr);
        EXPECT_EQ(state.samples.indirect.uc, saved.samples.indirect.uc);
        ASSERT_TRUE(saved.samples.haveSubsurface);
        EXPECT_EQ(state.samples.subsurface.u, saved.samples.subsurface.u);
        EXPECT_EQ(state.samples.subsurface.uc, saved.samples.subsurface.uc);
    }
    PixelSampleState updated = pixels[1];
    // The discarded wavelengths must contribute nothing to film luminance.
    EXPECT_EQ(SampledSpectrum(.5f).y(hero),
              (updated.L * updated.cameraRayWeight).y(updated.lambda));
}

TEST(Wavefront, EscapedRayRetainsWeightsAcrossQueueReuse) {
    pstd::pmr::monotonic_buffer_resource arena;
    RayQueue rays(1, Allocator(&arena));
    EscapedRayQueue escaped(1, Allocator(&arena));
    Ray indirect(Point3f(1, 2, 3), Vector3f(0, -1, 0), .25f);
    LightSampleContext previous(Point3fi(Point3f(1, 3, 3)), Normal3f(0, -1, 0),
                                Normal3f(0, 0, 1));
    auto wavelengths = SampledWavelengths::SampleVisible(.375f);
    SampledSpectrum beta({.5f, .125f, .25f, 1}), ru = 2 * beta, rl = 3 * beta;
    ASSERT_EQ(0, rays.PushIndirectRay(indirect, 4, previous, beta, ru, rl, wavelengths,
                                      2.25f, true, true, 17));
    RayWorkItem bounce = rays[0];
    EXPECT_EQ(2.25f, bounce.etaScale);
    EXPECT_EQ(1, bounce.anyNonSpecularBounces);
    EXPECT_EQ(indirect.time, bounce.ray.time);
    ASSERT_EQ(0, escaped.Push(bounce));

    rays.Reset();
    Ray camera(Point3f(1, 0, 4), Vector3f(0, 0, -1), .75f);
    auto fresh = SampledWavelengths::SampleUniform(.5f);
    ASSERT_EQ(0, rays.PushCameraRay(camera, fresh, 9));
    RayWorkItem primary = rays[0];
    EXPECT_EQ(camera.o, primary.ray.o);
    EXPECT_EQ(camera.d, primary.ray.d);
    EXPECT_EQ(camera.time, primary.ray.time);
    EXPECT_EQ(9, primary.pixelIndex);
    EXPECT_EQ(fresh, primary.lambda);
    EXPECT_EQ(0, primary.depth);
    EXPECT_EQ(0, primary.specularBounce);
    EXPECT_EQ(0, primary.anyNonSpecularBounces);
    EXPECT_EQ(1, primary.etaScale);
    EXPECT_EQ(SampledSpectrum(1), primary.beta);
    EXPECT_EQ(SampledSpectrum(1), primary.r_u);
    EXPECT_EQ(SampledSpectrum(1), primary.r_l);

    EscapedRayWorkItem sky = escaped[0];
    EXPECT_EQ(indirect.o, sky.rayo);
    EXPECT_EQ(indirect.d, sky.rayd);
    EXPECT_EQ(17, sky.pixelIndex);
    EXPECT_EQ(wavelengths, sky.lambda);
    EXPECT_EQ(4, sky.depth);
    EXPECT_EQ(1, sky.specularBounce);
    EXPECT_EQ(beta, sky.beta);
    EXPECT_EQ(ru, sky.r_u);
    EXPECT_EQ(rl, sky.r_l);
    EXPECT_EQ(previous.p(), sky.prevIntrCtx.p());
    EXPECT_EQ(previous.n, sky.prevIntrCtx.n);
    EXPECT_EQ(previous.ns, sky.prevIntrCtx.ns);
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
