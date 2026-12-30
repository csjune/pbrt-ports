// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>

#include <pbrt/media.h>
#include <pbrt/util/memory.h>
#include <pbrt/wavefront/intersect.h>
#include <pbrt/wavefront/workitems.h>

using namespace pbrt;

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
