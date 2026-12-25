// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>

#include <pbrt/util/memory.h>
#include <pbrt/wavefront/workitems.h>

using namespace pbrt;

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
