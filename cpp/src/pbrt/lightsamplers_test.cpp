// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/memory.h>
#include <pbrt/interaction.h>
#include <pbrt/lights.h>
#include <pbrt/lightsamplers.h>
#include <pbrt/shapes.h>
#include <pbrt/util/math.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/transform.h>
#include <pbrt/util/vecmath.h>

#include <cmath>
#include <limits>
#include <memory>
#include <tuple>
#include <unordered_map>
#include <vector>

using namespace pbrt;

static void CheckDeepBitTrail(int count, int exponent) {
    // With a factor of eight between centroids, all but the last light land
    // in buckets 0 and 1 on both axes. Each split peels off one right leaf,
    // leaving the two innermost lights at depth count - 1.
    ConstantSpectrum one(1);
    std::vector<std::unique_ptr<PointLight>> points;
    std::vector<Light> lights;
    for (int i = 0; i < count; ++i) {
        Float x = std::ldexp(Float(1), 3 * i - exponent);
        points.push_back(std::make_unique<PointLight>(
            Translate(Vector3f(x, x, 0)), MediumInterface(), &one, i == 1 ? 2 : 1));
        lights.push_back(points.back().get());
    }
    BVHLightSampler sampler(lights, Allocator());
    Interaction ctx(Point3f(0, 0, std::ldexp(Float(1), exponent)), 0, Medium(nullptr));
    Float sum = 0;
    for (Light light : lights) {
        Float pmf = sampler.PMF(ctx, light);
        ASSERT_GT(pmf, 0);
        auto sample = sampler.Sample(ctx, sum + pmf / 2);
        ASSERT_TRUE(bool(sample));
        EXPECT_EQ(light, sample->light);
        EXPECT_NEAR(pmf, sample->p, 1e-6);
        sum += pmf;
    }
    EXPECT_NEAR(1, sum, 1e-5);
}

TEST(BVHLightSampling, DeepBitTrail) {
    // The right turn at bit 33 requires more than a 32-bit trail.
    CheckDeepBitTrail(35, 51);
#ifdef PBRT_FLOAT_AS_DOUBLE
    // Double precision also permits a finite squared distance at depth 64.
    CheckDeepBitTrail(65, 96);
#endif
}

TEST(BVHLightSampling, TiedChildrenAfterPartition) {
    // Separate right points give the root split positive cost. The two
    // coincident left points split at the midpoint in their new order.
    ConstantSpectrum one(1);
    PointLight rightA(Translate(Vector3f(2, 2, 0)), MediumInterface(), &one, 1);
    PointLight rightB(Translate(Vector3f(2.125, 2.125, 0)), MediumInterface(), &one, 1);
    PointLight leftA(Translate(Vector3f(-2, -2, 0)), MediumInterface(), &one, 1);
    PointLight leftB(Translate(Vector3f(-2, -2, 0)), MediumInterface(), &one, 1);
    std::vector<Light> lights{&rightA, &rightB, &leftA, &leftB};
    BVHLightSampler sampler(lights, Allocator());
    Interaction ctx(Point3f(0, 0, 4), 0, Medium(nullptr));
    Float cdf = 0;
    for (Light light : {Light(&leftB), Light(&leftA), Light(&rightB), Light(&rightA)}) {
        Float pmf = sampler.PMF(ctx, light);
        ASSERT_GT(pmf, 0);
        auto sample = sampler.Sample(ctx, cdf + pmf / 2);
        ASSERT_TRUE(bool(sample));
        EXPECT_EQ(light, sample->light);
        EXPECT_NEAR(pmf, sample->p, 1e-6);
        cdf += pmf;
    }
    EXPECT_NEAR(cdf, 1, 1e-6);
}

TEST(BVHLightSampling, CoincidentPointLights) {
    ConstantSpectrum one(1);
    PointLight a(Transform(), MediumInterface(), &one, 1);
    PointLight b(Transform(), MediumInterface(), &one, 3);
    std::vector<Light> lights{&a, &b};
    BVHLightSampler sampler(lights, Allocator());
    Interaction ctx(Point3f(0, 0, 0), 0, Medium(nullptr));

    LightBounds bounds = *a.Bounds();
    CompactLightBounds compact(bounds, bounds.bounds);
    Float importance = compact.Importance(ctx.p(), Normal3f(), bounds.bounds);
    EXPECT_TRUE(IsFinite(importance));
    EXPECT_GT(importance, 0);
    EXPECT_NEAR(0.25, sampler.PMF(ctx, &a), 1e-6);
    EXPECT_NEAR(0.75, sampler.PMF(ctx, &b), 1e-6);
    for (Float u : {Float(0), Float(0.5), OneMinusEpsilon}) {
        auto sample = sampler.Sample(ctx, u);
        ASSERT_TRUE(bool(sample));
        EXPECT_EQ(u < 0.25 ? &a : &b, sample->light.Cast<PointLight>());
        EXPECT_EQ(sampler.PMF(ctx, sample->light), sample->p);
    }

    // A surface normal suppresses both zero-direction contributions.
    Normal3f n(0, 0, 1);
    LightSampleContext surface(ctx.pi, n, n);
    EXPECT_EQ(0, compact.Importance(ctx.p(), n, bounds.bounds));
    EXPECT_FALSE(bool(sampler.Sample(surface, 0)));
    EXPECT_EQ(0, sampler.PMF(surface, &a));
    EXPECT_EQ(0, sampler.PMF(surface, &b));
}

TEST(BVHLightSampling, OverflowingImportanceSum) {
    ConstantSpectrum one(1);
    // Keep each flux and importance finite, but overflow the sum at d^2 = 1/4.
    Float scale = std::numeric_limits<Float>::max() / 64;
    PointLight a(Transform(), MediumInterface(), &one, scale);
    PointLight b(Transform(), MediumInterface(), &one, scale / 2);
    std::vector<Light> lights{&a, &b};
    BVHLightSampler sampler(lights, Allocator());
    Interaction ctx(Point3f(0, 0, 0.5), 0, Medium(nullptr));
    EXPECT_NEAR(2. / 3, sampler.PMF(ctx, &a), 1e-6);
    EXPECT_NEAR(1. / 3, sampler.PMF(ctx, &b), 1e-6);
    for (Float u : {Float(0.5), Float(0.75)}) {
        auto sample = sampler.Sample(ctx, u);
        ASSERT_TRUE(bool(sample));
        EXPECT_EQ(u < 2. / 3 ? &a : &b, sample->light.Cast<PointLight>());
        EXPECT_EQ(sampler.PMF(ctx, sample->light), sample->p);
    }
}

TEST(BVHLightSampling, ZeroPowerIsNotInfinite) {
    ConstantSpectrum white(1);
    PointLight active(Transform(), MediumInterface(), &white, 1);
    PointLight black(Transform(), MediumInterface(), &white, 0);
    DistantLight sun(Transform(), &white, 1);
    LightSampleContext ctx(Point3fi(Point3f(0, 0, 2)), Normal3f(), Normal3f());

    std::vector<Light> lights{&active, &black};
    BVHLightSampler sampler(lights, Allocator());
    auto sample = sampler.Sample(ctx, Float(0.5));
    ASSERT_TRUE(bool(sample));
    EXPECT_EQ(&active, sample->light.Cast<PointLight>());
    EXPECT_EQ(Float(1), sample->p);
    EXPECT_EQ(sample->p, sampler.PMF(ctx, &active));
    EXPECT_EQ(Float(0), sampler.PMF(ctx, &black));

    // Distant lights also have no bit trail, but keep their unbounded share.
    lights.push_back(&sun);
    BVHLightSampler mixed(lights, Allocator());
    EXPECT_EQ(Float(0.5), mixed.PMF(ctx, &active));
    EXPECT_EQ(Float(0), mixed.PMF(ctx, &black));
    EXPECT_EQ(Float(0.5), mixed.PMF(ctx, &sun));
}

TEST(BVHLightSampling, InfiniteGroupPMFMatchesSample) {
    // Five distant lights and one finite group expose both FP32 rounding
    // and an accidental single-precision reciprocal in FP64.
    ConstantSpectrum white(1);
    PointLight point(Transform(), MediumInterface(), &white, 1);
    DistantLight a(Transform(), &white, 1), b(Transform(), &white, 1);
    DistantLight c(Transform(), &white, 1), d(Transform(), &white, 1);
    DistantLight e(Transform(), &white, 1);
    std::vector<Light> lights{&point, &a, &b, &c, &d, &e};
    LightSampleContext ctx(Point3fi(Point3f(0, 0, 2)), Normal3f(), Normal3f());
    BVHLightSampler bvh(lights, Allocator());
    ExhaustiveLightSampler exhaustive(lights, Allocator());
    auto sample = bvh.Sample(ctx, Float(0.25));
    ASSERT_TRUE(bool(sample));
    EXPECT_EQ(&b, sample->light.Cast<DistantLight>());
    EXPECT_EQ((Float(5) / 6) / 5, sample->p);
    EXPECT_EQ(sample->p, bvh.PMF(ctx, sample->light));
    auto other = exhaustive.Sample(ctx, Float(0.25));
    ASSERT_TRUE(bool(other));
    EXPECT_EQ(&b, other->light.Cast<DistantLight>());
    EXPECT_EQ(sample->p, other->p);
    EXPECT_EQ(other->p, exhaustive.PMF(ctx, other->light));
}

TEST(ExhaustiveLightSampling, ZeroImportanceHasZeroPMF) {
    ConstantSpectrum white(1);
    PointLight black(Transform(), MediumInterface(), &white, 0);
    DistantLight sun(Transform(), &white, 1);
    LightSampleContext ctx(Point3fi(Point3f(0, 0, 2)), Normal3f(), Normal3f());
    std::vector<Light> lights;
    ExhaustiveLightSampler empty(lights, Allocator());
    EXPECT_FALSE(bool(empty.Sample(ctx, 0)));
    lights.push_back(&black);
    ExhaustiveLightSampler dark(lights, Allocator());
    EXPECT_FALSE(bool(dark.Sample(ctx, 0)));
    EXPECT_EQ(Float(0), dark.PMF(ctx, &black));

    // The unbounded group can still be sampled when the finite group is dark.
    lights.push_back(&sun);
    ExhaustiveLightSampler mixed(lights, Allocator());
    EXPECT_FALSE(bool(mixed.Sample(ctx, Float(0.75))));
    EXPECT_EQ(Float(0), mixed.PMF(ctx, &black));
    auto sample = mixed.Sample(ctx, Float(0.25));
    ASSERT_TRUE(bool(sample));
    EXPECT_EQ(Float(0.5), sample->p);
    EXPECT_EQ(sample->p, mixed.PMF(ctx, &sun));
}

TEST(BVHLightSampling, RejectedRootHasZeroPMF) {
    ConstantSpectrum white(1);
    PointLight point(Transform(), MediumInterface(), &white, 1);
    std::vector<Light> lights{&point};
    BVHLightSampler sampler(lights, Allocator());
    Normal3f n(0, 0, 1);
    LightSampleContext ctx(Point3fi(Point3f(0, 0, 0)), n, n);
    EXPECT_FALSE(bool(sampler.Sample(ctx, 0)));
    EXPECT_EQ(Float(0), sampler.PMF(ctx, &point));
}

TEST(BVHLightSampling, OneSpot) {
    Transform id;
    std::vector<Light> lights;
    ConstantSpectrum one(1.f);
    lights.push_back(new SpotLight(id, MediumInterface(), &one, 1.f /* scale */,
                                   45.f /* total width */, 44.f /* falloff start */));
    BVHLightSampler distrib(lights, Allocator());

    RNG rng;
    for (int i = 0; i < 100; ++i) {
        // Random point in [-5, 5]
        Point3f p{Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                  Lerp(rng.Uniform<Float>(), -5, 5)};

        // Avoid possibly ambiguous cases right at the edge.
        Float angle = Degrees(std::acos(Normalize(Vector3f(p)).z));
        if (44.75f < angle && angle < 45.25f) {
            --i;
            continue;
        }

        Interaction in(p, 0., (Medium) nullptr);
        Point2f u{rng.Uniform<Float>(), rng.Uniform<Float>()};
        SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
        pstd::optional<LightLiSample> ls = lights[0].SampleLi(in, u, lambda);

        pstd::optional<SampledLight> sampledLight =
            distrib.Sample(in, rng.Uniform<Float>());

        if (!sampledLight) {
            EXPECT_FALSE((bool)ls);
            continue;
        } else
            EXPECT_TRUE((bool)ls);

        EXPECT_EQ(1, sampledLight->p);
        EXPECT_TRUE(sampledLight->light == lights[0]);
        EXPECT_TRUE((bool)ls->L) << ls->L << " @ " << p;
    }
}

// For a random collection of point lights, make sure that they're all sampled
// with an appropriate ratio of frequency to pdf.
TEST(BVHLightSampling, Point) {
    RNG rng;
    std::vector<Light> lights;
    std::unordered_map<Light, int> lightToIndex;
    ConstantSpectrum one(1.f);
    for (int i = 0; i < 33; ++i) {
        // Random point in [-5, 5]
        Vector3f p{Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                   Lerp(rng.Uniform<Float>(), -5, 5)};
        lights.push_back(new PointLight(Translate(p), MediumInterface(), &one, 1.f));
        lightToIndex[lights.back()] = i;
    }
    BVHLightSampler distrib(lights, Allocator());

    for (int i = 0; i < 10; ++i) {
        // Don't get too close to the light bbox
        auto r = [&rng]() {
            return rng.Uniform<Float>() < .5 ? Lerp(rng.Uniform<Float>(), -15, -7)
                                             : Lerp(rng.Uniform<Float>(), 7, 16);
        };
        Point3f p{r(), r(), r()};

        std::vector<Float> sumWt(lights.size(), 0.f);
        const int nSamples = 10000;
        for (Float u : Stratified1D(nSamples)) {
            Interaction intr(p, 0, (Medium) nullptr);
            pstd::optional<SampledLight> sampledLight = distrib.Sample(intr, u);
            // Can assume this because it's all point lights
            ASSERT_TRUE((bool)sampledLight);

            EXPECT_GT(sampledLight->p, 0);
            sumWt[lightToIndex[sampledLight->light]] += 1 / (sampledLight->p * nSamples);

            EXPECT_EQ(sampledLight->p, distrib.PMF(intr, sampledLight->light));
        }

        for (int i = 0; i < lights.size(); ++i) {
            EXPECT_GE(sumWt[i], .98);
            EXPECT_LT(sumWt[i], 1.02);
        }
    }
}

// Similar to BVHLightSampling.Point, but vary light power
TEST(BVHLightSampling, PointVaryPower) {
    RNG rng(53251);
    std::vector<Light> lights;
    std::vector<Float> lightPower;
    std::vector<std::unique_ptr<ConstantSpectrum>> lightSpectra;
    Float sumPower = 0;
    std::unordered_map<Light, int> lightToIndex;
    for (int i = 0; i < 82; ++i) {
        // Random point in [-5, 5]
        Vector3f p{Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                   Lerp(rng.Uniform<Float>(), -5, 5)};
        lightPower.push_back(rng.Uniform<Float>());
        lightSpectra.push_back(std::make_unique<ConstantSpectrum>(lightPower.back()));
        sumPower += lightPower.back();
        lights.push_back(new PointLight(Translate(p), MediumInterface(),
                                        lightSpectra.back().get(), 1.f));
        lightToIndex[lights.back()] = i;
    }
    BVHLightSampler distrib(lights, Allocator());

    for (int i = 0; i < 10; ++i) {
        // Don't get too close to the light bbox
        auto r = [&rng]() {
            return rng.Uniform<Float>() < .5 ? Lerp(rng.Uniform<Float>(), -15, -7)
                                             : Lerp(rng.Uniform<Float>(), 7, 16);
        };
        Point3f p{r(), r(), r()};

        std::vector<Float> sumWt(lights.size(), 0.f);
        // Double precision draws different powers; resolve even the least likely bins.
        const int nSamples = sizeof(Float) == sizeof(double) ? 400000 : 100000;
        for (Float u : Stratified1D(nSamples)) {
            Interaction intr(Point3fi(p), Normal3f(0, 0, 0), Point2f(0, 0));
            pstd::optional<SampledLight> sampledLight = distrib.Sample(intr, u);
            // Again because it's all point lights...
            ASSERT_TRUE((bool)sampledLight);

            Light light = sampledLight->light;
            Float pdf = sampledLight->p;
            EXPECT_GT(pdf, 0);
            sumWt[lightToIndex[light]] += 1 / (pdf * nSamples);

            EXPECT_EQ(pdf, distrib.PMF(intr, light));
        }

        for (int i = 0; i < lights.size(); ++i) {
            EXPECT_GE(sumWt[i], .95);
            EXPECT_LT(sumWt[i], 1.05);
        }
    }

    // Now, for very far away points (so d^2 is about the same for all
    // lights), make sure that sampling frequencies for each light are
    // basically proportional to their power
    for (int i = 0; i < 10; ++i) {
        // Don't get too close to the light bbox
        auto r = [&rng]() {
            return rng.Uniform<Float>() < .5 ? Lerp(rng.Uniform<Float>(), -15, -7)
                                             : Lerp(rng.Uniform<Float>(), 7, 16);
        };
        Point3f p{10000 * r(), 10000 * r(), 10000 * r()};
        Interaction intr(Point3fi(p), Normal3f(0, 0, 0), Point2f(0, 0));

        std::vector<int> counts(lights.size(), 0);
        const int nSamples = 100000;
        for (Float u : Stratified1D(nSamples)) {
            pstd::optional<SampledLight> sampledLight = distrib.Sample(intr, u);
            ASSERT_TRUE((bool)sampledLight);
            Light light = sampledLight->light;
            Float pdf = sampledLight->p;
            EXPECT_GT(pdf, 0);
            ++counts[lightToIndex[light]];

            EXPECT_EQ(pdf, distrib.PMF(intr, light));
        }

        for (int i = 0; i < lights.size(); ++i) {
            Float expected = nSamples * lightPower[i] / sumPower;
            EXPECT_GE(counts[i], .97 * expected);
            EXPECT_LT(counts[i], 1.03 * expected);
        }
    }
}

TEST(BVHLightSampling, PairedAreaLightsRespectBackFacesAndShadingNormals) {
    Transform id;
    TriangleMesh mesh(id, false, {0, 1, 2, 3, 4, 5},
                      {{-4, -1, 0}, {-2, -1, 0}, {-3, 1, 0},
                       {2, -1, 0}, {4, -1, 0}, {3, 1, 0}},
                      {}, {}, {}, {}, {});
    auto faces = Triangle::CreateTriangles(&mesh, {});
    ConstantSpectrum white(1);
    DiffuseAreaLight left(id, {}, &white, 1, faces[0], nullptr, {}, nullptr, false);
    DiffuseAreaLight right(id, {}, &white, 3, faces[1], nullptr, {}, nullptr, true);
    std::vector<Light> lights{&left, &right};
    BVHLightSampler sampler(lights, {});
    Bounds3f bounds = Union(left.Bounds()->bounds, right.Bounds()->bounds);
    CompactLightBounds a(*left.Bounds(), bounds), b(*right.Bounds(), bounds);
    EXPECT_FALSE(a.TwoSided());
    EXPECT_TRUE(b.TwoSided());

    for (Point3f p : {Point3f(0, 0, 4), Point3f(1, 0, 4), Point3f(0, 0, -4)})
        for (Normal3f ns : {Normal3f(), Normal3f(1, 0, 0), Normal3f(0, 0, 1)}) {
            LightSampleContext ctx(Point3fi(p), Normal3f(0, 1, 0), ns);
            Float ia = a.Importance(p, ns, bounds), ib = b.Importance(p, ns, bounds);
            ASSERT_GT(ib, 0);
            EXPECT_EQ(p.z > 0, ia > 0);
            // Compare the paired BVH evaluation with each compact bound in isolation.
            EXPECT_NEAR(ia / (ia + ib), sampler.PMF(ctx, &left), 1e-5);
            EXPECT_NEAR(ib / (ia + ib), sampler.PMF(ctx, &right), 1e-5);
            if (p.x == 0 && p.z > 0)
                EXPECT_NEAR(.25f, sampler.PMF(ctx, &left), .001f);
            bool sawLeft = false, sawRight = false;
            for (Float u : {.001f, .999f}) {
                auto sample = sampler.Sample(ctx, u);
                ASSERT_TRUE(bool(sample));
                EXPECT_EQ(sampler.PMF(ctx, sample->light), sample->p);
                sawLeft |= sample->light == Light(&left);
                sawRight |= sample->light == Light(&right);
            }
            EXPECT_EQ(p.z > 0, sawLeft);
            EXPECT_TRUE(sawRight);
        }
}

TEST(BVHLightSampling, OneTri) {
    RNG rng(5251);
    Transform id;
    std::vector<int> indices{0, 1, 2};
    // Light is illuminating points with z > 0
    std::vector<Point3f> p{Point3f(-1, -1, 0), Point3f(1, -1, 0), Point3f(0, 1, 0)};
    TriangleMesh mesh(id, false /* rev orientation */, indices, p, {}, {}, {}, {},
                      Allocator());
    auto tris = Triangle::CreateTriangles(&mesh, Allocator());

    ASSERT_EQ(1, tris.size());
    std::vector<Light> lights;
    ConstantSpectrum one(1.f);
    lights.push_back(new DiffuseAreaLight(id, MediumInterface(), &one, 1.f, tris[0],
                                          nullptr, Image(), nullptr,
                                          false /* two sided */));

    BVHLightSampler distrib(lights, Allocator());

    for (int i = 0; i < 10; ++i) {
        // Random point in [-5, 5]
        Point3f p{Lerp(rng.Uniform<Float>(), -5, 5), Lerp(rng.Uniform<Float>(), -5, 5),
                  Lerp(rng.Uniform<Float>(), -5, 5)};

        Interaction in(p, 0., (Medium) nullptr);
        Point2f u{rng.Uniform<Float>(), rng.Uniform<Float>()};
        SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
        pstd::optional<LightLiSample> ls = lights[0].SampleLi(in, u, lambda);

        pstd::optional<SampledLight> sampledLight =
            distrib.Sample(in, rng.Uniform<Float>());

        // Note that the converse (sampledLight ->
        // ls) isn't always true since the light importance
        // metric is conservative.
        if (!sampledLight) {
            EXPECT_FALSE((bool)ls);
        }
    }
}

static std::tuple<std::vector<Light>, std::vector<Shape>> randomLights(int n,
                                                                       Allocator alloc) {
    std::vector<Light> lights;
    std::vector<Shape> allTris;
    RNG rng(6502);
    auto r = [&rng]() { return rng.Uniform<Float>(); };

    Transform id;
    for (int i = 0; i < n; ++i) {
        // Triangle
        {
            std::vector<int> indices{0, 1, 2};
            std::vector<Point3f> p{Point3f{r(), r(), r()}, Point3f{r(), r(), r()},
                                   Point3f{r(), r(), r()}};
            // leaks...
            TriangleMesh *mesh = new TriangleMesh(
                id, false /* rev orientation */, indices, p, {}, {}, {}, {}, Allocator());
            auto tris = Triangle::CreateTriangles(mesh, Allocator());
            CHECK_EQ(1, tris.size());  // EXPECT doesn't work since this is in a
                                       // function :-p
            static Transform id;
            lights.push_back(alloc.new_object<DiffuseAreaLight>(
                id, MediumInterface(), alloc.new_object<ConstantSpectrum>(r()), 1.f,
                tris[0], nullptr, Image(), nullptr, false /* two sided */));
            allTris.push_back(tris[0]);
        }

        // Random point light
        {
            Vector3f p{Lerp(rng.Uniform<Float>(), -5, 5),
                       Lerp(rng.Uniform<Float>(), -5, 5),
                       Lerp(rng.Uniform<Float>(), -5, 5)};
            lights.push_back(new PointLight(Translate(p), MediumInterface(),
                                            alloc.new_object<ConstantSpectrum>(r()),
                                            1.f));
        }
    }

    return {std::move(lights), std::move(allTris)};
}

TEST(BVHLightSampling, PdfMethod) {
    RNG rng(5251);
    auto r = [&rng]() { return rng.Uniform<Float>(); };

    std::vector<Light> lights;
    std::vector<Shape> tris;
    std::tie(lights, tris) = randomLights(20, Allocator());

    BVHLightSampler distrib(lights, Allocator());
    for (int i = 0; i < 100; ++i) {
        Point3f p{-1 + 3 * r(), -1 + 3 * r(), -1 + 3 * r()};
        Float u = rng.Uniform<Float>();
        Interaction intr(Point3fi(p), Normal3f(0, 0, 0), Point2f(0, 0));
        pstd::optional<SampledLight> sampledLight = distrib.Sample(intr, u);
        if (sampledLight)
            // It's actually legit to sometimes get no lights; as the bounds
            // tighten up as we get deeper in the tree, it may turn out that
            // the path we followed didn't have any lights after all.
            EXPECT_EQ(sampledLight->p, distrib.PMF(intr, sampledLight->light));
    }
}

TEST(ExhaustiveLightSampling, PdfMethod) {
    RNG rng(5251);
    auto r = [&rng]() { return rng.Uniform<Float>(); };

    std::vector<Light> lights;
    std::vector<Shape> tris;
    std::tie(lights, tris) = randomLights(20, Allocator());

    ExhaustiveLightSampler distrib(lights, Allocator());
    for (int i = 0; i < 100; ++i) {
        Point3f p{-1 + 3 * r(), -1 + 3 * r(), -1 + 3 * r()};
        Interaction intr(Point3fi(p), Normal3f(0, 0, 0), Point2f(0, 0));
        pstd::optional<SampledLight> sampledLight =
            distrib.Sample(intr, rng.Uniform<Float>());
        ASSERT_TRUE((bool)sampledLight) << i << " - " << p;
        EXPECT_FLOAT_EQ(sampledLight->p, distrib.PMF(intr, sampledLight->light));
    }
}

TEST(UniformLightSampling, PdfMethod) {
    RNG rng(5251);
    auto r = [&rng]() { return rng.Uniform<Float>(); };

    std::vector<Light> lights;
    std::vector<Shape> tris;
    std::tie(lights, tris) = randomLights(20, Allocator());

    UniformLightSampler distrib(lights, Allocator());
    for (int i = 0; i < 100; ++i) {
        Point3f p{-1 + 3 * r(), -1 + 3 * r(), -1 + 3 * r()};
        Interaction intr(Point3fi(p), Normal3f(0, 0, 0), Point2f(0, 0));
        pstd::optional<SampledLight> sampledLight =
            distrib.Sample(intr, rng.Uniform<Float>());
        ASSERT_TRUE((bool)sampledLight) << i << " - " << p;
        EXPECT_FLOAT_EQ(sampledLight->p, distrib.PMF(intr, sampledLight->light));
    }
}

TEST(PowerLightSampling, PdfMethod) {
    RNG rng(5251);
    auto r = [&rng]() { return rng.Uniform<Float>(); };

    std::vector<Light> lights;
    std::vector<Shape> tris;
    std::tie(lights, tris) = randomLights(20, Allocator());

    PowerLightSampler distrib(lights, Allocator());
    for (int i = 0; i < 100; ++i) {
        Point3f p{-1 + 3 * r(), -1 + 3 * r(), -1 + 3 * r()};
        Interaction intr(Point3fi(p), Normal3f(0, 0, 0), Point2f(0, 0));
        pstd::optional<SampledLight> sampledLight =
            distrib.Sample(intr, rng.Uniform<Float>());
        ASSERT_TRUE((bool)sampledLight) << i << " - " << p;
        EXPECT_FLOAT_EQ(sampledLight->p, distrib.PMF(intr, sampledLight->light));
    }
}

TEST(BVHLightSampling, CoincidentAndOverflowFinite) {
    Allocator alloc;
    static ConstantSpectrum white(1.f);
    std::vector<Light> lights;
    // Scale by max / 1e4 so 4 * Pi * scale and BVH union phi stay finite while phi / d2 overflows.
    Float huge = std::numeric_limits<Float>::max() / Float(1e4);
    lights.push_back(alloc.new_object<PointLight>(Translate(Vector3f(0, 0, 0)),
                                                  MediumInterface(), &white, huge));
    lights.push_back(alloc.new_object<PointLight>(Translate(Vector3f(0, 0, 0)),
                                                  MediumInterface(), &white, huge));
    lights.push_back(alloc.new_object<PointLight>(Translate(Vector3f(0, 0, 1e-3f)),
                                                  MediumInterface(), &white, huge));

    // Direct LightBounds::Importance at coincident zero-extent point (exercises BoundSubtendedDirections).
    LightBounds lb(Bounds3f(Point3f(0, 0, 0), Point3f(0, 0, 0)), Vector3f(0, 0, 1), huge,
                   Float(-1), Float(0), false);
    EXPECT_TRUE(std::isfinite(lb.Importance(Point3f(0, 0, 0), Normal3f(0, 0, 0))));
    EXPECT_TRUE(std::isfinite(lb.Importance(Point3f(0, 0, 0), Normal3f(0, 0, 1))));

    BVHLightSampler distrib(lights, alloc);
    RNG rng(1337);
    for (Normal3f n : {Normal3f(0, 0, 0), Normal3f(0, 0, 1)}) {
        Interaction intr(Point3fi(Point3f(0, 0, 0)), n, Point2f(0, 0));
        for (int i = 0; i < 64; ++i) {
            pstd::optional<SampledLight> sl = distrib.Sample(intr, rng.Uniform<Float>());
            ASSERT_TRUE((bool)sl);
            EXPECT_TRUE(std::isfinite(sl->p));
            EXPECT_GT(sl->p, Float(0));
            Float pmf = distrib.PMF(intr, sl->light);
            EXPECT_TRUE(std::isfinite(pmf));
            EXPECT_FLOAT_EQ(sl->p, pmf);
        }
    }
}

TEST(LightSampler, ContextFreeSamplingAndPower) {
    ConstantSpectrum one(1);
    PointLight a({}, {}, &one, 1), b({}, {}, &one, 2), c({}, {}, &one, 5);
    const Light lights[] = {&a, &b, &c};
    for (std::string name : {"uniform", "power", "bvh", "exhaustive"}) {
        pstd::pmr::monotonic_buffer_resource arena;
        Allocator alloc(&arena);
        auto sampler = LightSampler::Create(name, lights, alloc);
        auto empty = LightSampler::Create(name, {}, alloc);
        EXPECT_FALSE(empty.Sample(.25f).has_value());
        EXPECT_EQ(0, empty.PMF(lights[0]));
        int counts[3] = {};
        for (int i = 0; i < 24; ++i) {
            auto s = sampler.Sample((i + .5f) / 24);
            ASSERT_TRUE(s.has_value());
            int j = s->light == lights[0] ? 0 : (s->light == lights[1] ? 1 : 2);
            EXPECT_EQ(lights[j], s->light);
            EXPECT_EQ(s->p, sampler.PMF(s->light));
            ++counts[j];
        }
        const int expected[] = {3, 6, 15};
        for (int i = 0; i < 3; ++i) {
            if (name == "power") {
                EXPECT_EQ(expected[i], counts[i]);
                EXPECT_NEAR(Float(expected[i]) / 24, sampler.PMF(lights[i]), 1e-6);
            } else {
                EXPECT_EQ(8, counts[i]);
                EXPECT_EQ(Float(1.f / 3), sampler.PMF(lights[i]));
            }
        }
    }
}
