// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/testparams.h>
#include <pbrt/pbrt.h>

#include <pbrt/lights.h>
#include <pbrt/media.h>
#include <pbrt/shapes.h>
#include <pbrt/util/file.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/sampling.h>

#include <nanovdb/util/GridBuilder.h>
#define NANOVDB_USE_ZIP 1
#include <nanovdb/util/IO.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <random>
#include <vector>

using namespace pbrt;

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(Majorant, ScatterPosition) {
    // Real primary rays from fog_neutral. The shadow RNG hashes all three
    // components, so even a one-bit change must be detected here.
    ConstantSpectrum absorption(.1f), scattering(.15f), black(0);
    HomogeneousMedium fog(&absorption, &scattering, 1, &black, 0, 0, Allocator());
    RNG rng;
    auto check = [&](Vector3f d, Float u, Point3f expected) {
        bool hit = false;
        SampleT_maj(Ray(Point3f(0, 0, 0), d, 0, &fog), Infinity, u, rng,
                    SampledWavelengths::SampleVisible(.5f),
                    [&](Point3f p, MediumProperties, SampledSpectrum, SampledSpectrum) {
                        hit = true;
                        EXPECT_EQ(expected, p);
                        return false;
                    });
        EXPECT_TRUE(hit);
    };
    check({-.17148483f, -.4331907f, .8848382f}, .89239603f,
          {-1.5291632f, -3.8628447f, 7.8902726f});
    check({-.4130139f, -.38155666f, .82694256f}, .90060216f,
          {-3.81397676468f, -3.5234849453f, 7.63640117645f});
    check({-.35857248f, -.36075738f, .8609761f}, .8189316f,
          {-2.45103001595f, -2.46596503258f, 5.88522100449f});
}

TEST(Majorant, GridBoundaryAndRayInverse) {
    // Camera ray starting at render-space origin under Translate(0,-1.6,5)^-1
    // gets conservative translation rounding error (+|mInv[i][3]|, ISS-49),
    // advancing rayMed.o strictly into voxel (7, 6, 1) with no zero-length segment.
    Transform renderFromMedium = Translate(Vector3f(0.f, -1.6f, 5.f));
    Vector3f rd(-0.421390265f, 0.343649507f, 0.839246869f);
    Float tMax = 100.f;
    Ray rayMed = renderFromMedium.ApplyInverse(Ray(Point3f(0, 0, 0), rd), &tMax);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR(rayMed.o.x, -5.57689305e-7f, 1e-12f);
    EXPECT_NEAR(rayMed.o.y, 1.60000050f, 1e-7f);
    EXPECT_NEAR(rayMed.o.z, -4.99999905f, 1e-6f);
    EXPECT_EQ(tMax, 100.f);
#else
    EXPECT_NEAR(rayMed.o.x, 0.0, 1e-12);
    EXPECT_NEAR(rayMed.o.y, 1.6, 1e-12);
    EXPECT_NEAR(rayMed.o.z, -5.0, 1e-12);
    EXPECT_NEAR(tMax, 100.0, 1e-12);
#endif

    ConstantSpectrum absorption(.1f), scattering(.15f), black(0);
    Float dens[8] = {1, 1, 1, 1, 1, 1, 1, 1};
    SampledGrid<Float> dGrid(dens, 2, 2, 2, Allocator());
    SampledGrid<Float> leGrid({1.f}, 1, 1, 1, Allocator());
    GridMedium grid(Bounds3f(Point3f(-5, -1, -6), Point3f(5, 5, 3)), renderFromMedium,
                    &absorption, &scattering, 1.f, 0.f, std::move(dGrid), {}, 1.f, 0.f,
                    &black, std::move(leGrid), Allocator());

    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.5f);
    DDAMajorantIterator iter = grid.SampleRay(Ray(Point3f(0, 0, 0), rd), 100.f, lambda);
    auto s0 = iter.Next();
    auto s1 = iter.Next();
    auto s2 = iter.Next();
    ASSERT_TRUE(s0 && s1 && s2);
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(s0->tMin, 0.f);
    EXPECT_EQ(s0->tMax, 0.0727474317f);
    EXPECT_EQ(s1->tMin, 0.0727474317f);
    EXPECT_EQ(s1->tMax, 0.148941949f);
    EXPECT_EQ(s2->tMin, 0.148941949f);
    EXPECT_EQ(s2->tMax, 0.819185734f);
#else
    EXPECT_EQ(s0->tMin, 0.0);
    EXPECT_NEAR(s0->tMax, 0.0727489889, 1e-5);
    EXPECT_EQ(s1->tMin, s0->tMax);
    EXPECT_NEAR(s1->tMax, 0.148943067, 1e-5);
    EXPECT_EQ(s2->tMin, s1->tMax);
    EXPECT_NEAR(s2->tMax, 0.819187, 1e-4);
#endif

    // Without the spurious zero-length boundary segment, the first collision
    // uses u=0.01f directly in segment 0 (-ln(0.99)/0.25 ~ 0.040201f).
    RNG rng(0, 1);
    Float hitT = -1.f;
    SampleT_maj(Ray(Point3f(0, 0, 0), rd, 0, &grid), 100.f, 0.01f, rng, lambda,
                [&](Point3f p, MediumProperties, SampledSpectrum, SampledSpectrum) {
                    hitT = Length(Vector3f(p));
                    return false;
                });
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_GT(hitT, 0.039f);
    EXPECT_LT(hitT, 0.042f);
#else
    EXPECT_GT(hitT, 0.0);
    EXPECT_LT(hitT, 100.0);
#endif
}

TEST(Majorant, DiskEqualAreaAndNanoVDBParity) {
    // 1. v4 rounds the product before adding the disk ray origin.
    Transform id;
    Disk disk(&id, &id, false, 0.f, 1000.f, 0.f, 360.f);
    Ray diskRay(Point3f(0.f, 170.f, 50.f),
                Vector3f(BitsToFloat(0x3e54e296u), BitsToFloat(0xbf63e0b8u),
                         BitsToFloat(0xbecf9b7cu)));
    auto di = disk.BasicIntersect(diskRay, Infinity);
    ASSERT_TRUE(di.has_value());
    EXPECT_EQ(FloatToBits(di->tHit), 0x42f69e90u);
    EXPECT_EQ(FloatToBits(di->pObj.y), 0x4270f1d4u);
    SurfaceInteraction dsi = disk.InteractionFromIntersection(*di, -diskRay.d, 0.f);
    EXPECT_EQ(FloatToBits(dsi.dpdu.x), 0xc3bd3cccu);

    // 2. v4 rounds the square before subtracting it from 1 or 2.
    Vector3f ea0 = EqualAreaSquareToSphere(
        Point2f(BitsToFloat(0x3b808000u), BitsToFloat(0x3f101000u)));
    EXPECT_EQ(FloatToBits(ea0.x), 0xbf799e9fu);
    EXPECT_EQ(FloatToBits(ea0.y), 0x3c5f1292u);
    EXPECT_EQ(FloatToBits(ea0.z), 0xbe62c3d0u);
    Vector3f ea1 = EqualAreaSquareToSphere(
        Point2f(BitsToFloat(0x3effb535u), BitsToFloat(0x3f0faf57u)));
    EXPECT_EQ(FloatToBits(ea1.z), 0x3f7c1584u);

    // 3. NanoVDBMedium::SampleT_maj must compute exact FastExp T_maj rather
    //    than passing T_maj == 1 from an achromatic shortcut.
    nanovdb::GridBuilder<float> builder(0.f);
    builder.setGridClass(nanovdb::GridClass::FogVolume);
    auto acc = builder.getAccessor();
    for (int z = 0; z < 4; ++z)
        for (int y = 0; y < 4; ++y)
            for (int x = 0; x < 4; ++x)
                acc.setValue(nanovdb::Coord(x, y, z), 2.f);
    auto handle = builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
        1.0, nanovdb::Vec3d(0, 0, 0), "density");
    ConstantSpectrum sa(1.f), ss(1.f);
    NanoVDBMedium nvdb(Transform(), &sa, &ss, 1.f, 0.f, std::move(handle), {},
                       0.f, 0.f, 1.f, Allocator());
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.5f);
    RNG rng(1, 2);
    Float seenTmaj = 1.f;
    bool hit = false;
    SampleT_maj(Ray(Point3f(-1.f, 1.5f, 1.5f), Vector3f(1.f, 0.f, 0.f), 0.f, &nvdb),
                10.f, 0.5f, rng, lambda,
                [&](Point3f, MediumProperties, SampledSpectrum, SampledSpectrum T_maj) {
                    hit = true;
                    seenTmaj = T_maj[0];
                    return false;
                });
    ASSERT_TRUE(hit);
    EXPECT_LT(seenTmaj, 0.99f);

    // 4. Match the rounded endpoint used for transmittance in v4.
    ConstantSpectrum white(1.f);
    UniformInfiniteLight uinf(Transform(), &white, 1.f);
    uinf.Preprocess(Bounds3f(Point3f(-1000.5f, 0.f, 0.f), Point3f(1000.5f, 0.f, 0.f)));
    auto uls = uinf.SampleLi(LightSampleContext(Point3fi(Point3f(3.f / 16384.f, 0.f, 0.f)),
                                                Normal3f(), Normal3f()),
                             Point2f(0.25f, 0.125f), lambda, false);
    ASSERT_TRUE(uls.has_value());
    EXPECT_EQ(FloatToBits(uls->pLight.p().x), 0x44992b70u);
}
#endif

TEST(NanoVDBMedium, NamedGridsAndOptionalTemperature) {
    std::string path = StringPrintf("medium-named-grids-%d.nvdb", std::random_device{}());
    ASSERT_FALSE(FileExists(path));
    auto grid = [](const char *name, float first, float second) {
        nanovdb::GridBuilder<float> builder(0.f);
        builder.setGridClass(nanovdb::GridClass::FogVolume);
        auto edit = builder.getAccessor();
        edit.setValue(nanovdb::Coord(0, 0, 0), first);
        edit.setValue(nanovdb::Coord(1, 0, 0), second);
        return builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
            1, nanovdb::Vec3d(0, 0, 0), name);
    };
    std::vector<nanovdb::GridHandle<NanoVDBBuffer>> grids;
    grids.push_back(grid("heat", 50, 2050));
    grids.push_back(grid("mist", 1, 3));
    nanovdb::io::writeGrids<NanoVDBBuffer, std::vector>(path, grids,
                                                        nanovdb::io::Codec::ZIP);

    auto check = [&](bool useHeat, Float emissionScale) {
        pstd::pmr::monotonic_buffer_resource arena;
        SceneParameters p;
        p.Add("string", "filename").AddString(path);
        p.Add("string", "gridname").AddString("mist");
        if (useHeat)
            p.Add("string", "temperaturename").AddString("heat");
        p.Floats("float", "scale", {2});
        p.Floats("float", "Lescale", {emissionScale});
        p.Floats("float", "temperatureoffset", {50});
        p.Floats("float", "temperaturescale", {2});
        Medium medium = Medium::Create("nanovdb", p.Dict(), Translate({4, 0, 0}),
                                       nullptr, Allocator(&arena));
        EXPECT_EQ(useHeat && emissionScale > 0, medium.IsEmissive());
        auto lambda = SampledWavelengths::SampleVisible(.5f);
        MediumProperties start = medium.SamplePoint({4, 0, 0}, lambda);
        EXPECT_EQ(SampledSpectrum(2), start.sigma_a);
        EXPECT_EQ(SampledSpectrum(0), start.Le);
        MediumProperties mid = medium.SamplePoint({4.5f, 0, 0}, lambda);
        EXPECT_EQ(SampledSpectrum(4), mid.sigma_a);
        EXPECT_EQ(SampledSpectrum(4), mid.sigma_s);
        SampledSpectrum thermal = BlackbodySpectrum(2000).Sample(lambda);
        EXPECT_EQ(useHeat ? emissionScale * thermal : SampledSpectrum(0), mid.Le);
        Allocator(&arena).delete_object(medium.Cast<NanoVDBMedium>());
    };
    check(false, 1);
    check(true, 0);
    check(true, .5f);
    EXPECT_TRUE(RemoveFile(path));
}

TEST(NanoVDBMedium, TranslatedDensityAndTemperature) {
    // In FP64 even the map translation is between consecutive floats.
    const Float offset = sizeof(Float) == 8 ? Float(100000004.) : Float(4);
    auto grid = [&](const char *name, float scale) {
        nanovdb::GridBuilder<float> builder(0.f);
        builder.setGridClass(nanovdb::GridClass::FogVolume);
        auto edit = builder.getAccessor();
        for (int z = 0; z < 6; ++z)
            for (int y = 0; y < 6; ++y)
                for (int x = 0; x < 10; ++x)
                    edit.setValue(nanovdb::Coord(x, y, z), scale * (1 + x));
        return builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
            .5, nanovdb::Vec3d(offset, 0, 0), name);
    };
    ConstantSpectrum one(1);
    NanoVDBMedium volume(Transform(), &one, &one, 1, 0, grid("density", 1),
                         grid("temperature", 2), 1, 0, 512, Allocator());
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    auto check = [&](Point3f p, const MediumProperties &mp) {
        Float d = 1 + 2 * (p.x - offset);
        EXPECT_EQ(mp.sigma_a, SampledSpectrum(d));
        EXPECT_EQ(mp.sigma_s, SampledSpectrum(d));
        EXPECT_EQ(mp.Le, BlackbodySpectrum(1024 * d).Sample(lambda));
    };
    // Interior, sub-float interpolation weights, then a cell spanning two leaves.
    Float x0 = offset + 1.125f;
    for (Float x : {x0, NextFloatUp(x0), offset + 1.375f, offset + 3.625f}) {
        Point3f p(x, 1, 1);
        check(p, volume.SamplePoint(p, lambda));
        Ray ray(p, Vector3f(0, 1, 0), 0, &volume);
        RNG rng(1, 2);
        bool sampled = false;
        SampleT_maj(ray, 1, .001f, rng, lambda,
                    [&](Point3f q, MediumProperties mp, SampledSpectrum maj,
                        SampledSpectrum) {
                        check(q, mp);
                        EXPECT_GE(maj[0], mp.sigma_a[0] + mp.sigma_s[0]);
                        sampled = true;
                        return false;
                    });
        EXPECT_TRUE(sampled);
    }
}

TEST(NanoVDBMedium, MajorantIncludesRoundedCellBoundary) {
    // The upper y face of cell 12 maps just above index 13 in both
    // precisions. With one voxel of filter padding, the upper bound rounds up to 15.
    // Missing that voxel would skip a distance draw, even in empty space.
    constexpr double spacing = .31;
    nanovdb::GridBuilder<float> builder(0.f);
    builder.setGridClass(nanovdb::GridClass::FogVolume);
    auto edit = builder.getAccessor();
    edit.setValue(nanovdb::Coord(0, 0, 0), 1.f);
    edit.setValue(nanovdb::Coord(32, 15, 32), 1.f);
    edit.setValue(nanovdb::Coord(63, 63, 63), 1.f);
    auto grid = builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
        spacing, nanovdb::Vec3d(0, 0, 0), "density");
    ConstantSpectrum one(1);
    NanoVDBMedium volume(Transform(), &one, &one, 1, 0, std::move(grid), {}, 0, 0, 1,
                         Allocator());

    // Stay inside one cell so an adjacent majorant cannot mask a miss.
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    auto check = [&](int y, Float expected) {
        Point3f p(Float(32.5 * spacing), Float((y + .5) * spacing), Float(32.5 * spacing));
        Ray ray(p, Vector3f(1, 0, 0), 0, &volume);
        EXPECT_EQ(volume.SamplePoint(p, lambda).sigma_a, SampledSpectrum(0.f));
        Float tMax = Float(spacing / 4);
        auto iter = volume.SampleRay(ray, tMax, lambda);
        auto seg = iter.Next();
        // An empty cell may be skipped or returned with a zero majorant.
        EXPECT_EQ(seg ? seg->sigma_maj : SampledSpectrum(0.f), SampledSpectrum(expected));
        EXPECT_FALSE(iter.Next().has_value());

        RNG rng(1, 2), reference = rng;
        if (expected > 0)
            reference.Uniform<Float>();
        bool sampled = false;
        SampleT_maj(ray, tMax, .001f, rng, lambda,
                    [&](Point3f, MediumProperties, SampledSpectrum maj, SampledSpectrum) {
                        sampled = true;
                        EXPECT_EQ(maj, SampledSpectrum(expected));
                        return false;
                    });
        EXPECT_EQ(sampled, expected > 0);
        EXPECT_EQ(rng - reference, 0);
    };
    check(11, 0);
    check(12, 2);
}

TEST(NanoVDBMedium, MajorantIncludesInactiveValuesAndMissingTiles) {
    nanovdb::GridBuilder<float> builder(.125f);
    builder.setGridClass(nanovdb::GridClass::FogVolume);
    auto edit = builder.getAccessor();
    edit.setValue(nanovdb::Coord(-4096, 0, 0), 1.f);
    edit.setValue(nanovdb::Coord(-2048, 32, 32), 1.f);
    edit.setValue(nanovdb::Coord(8191, 63, 63), 1.f);
    auto handle = builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
        1, nanovdb::Vec3d(0, 0, 0), "density");

    // The sampler reads stored values regardless of the active mask. This
    // voxel is outside the leaf's active bounds but inside the grid bounds.
    auto &tree = handle.grid<float>()->tree();
    nanovdb::Coord ijk(-2044, 32, 32);
    auto *leaves = tree.getFirstNode<0>();
    for (uint32_t i = 0; i < tree.nodeCount(0); ++i)
        if (leaves[i].origin() == nanovdb::Coord(-2048, 32, 32))
            leaves[i].setValueOnly(ijk, 7.f);
    ASSERT_EQ(tree.getValue(ijk), 7.f);
    EXPECT_FALSE(tree.isActive(ijk));

    ConstantSpectrum one(1);
    NanoVDBMedium volume(Transform(), &one, &one, 1, 0, std::move(handle), {}, 0, 0, 1,
                         Allocator());
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    auto check = [&](Float x, Float expected) {
        Point3f p(x, 32, 32);
        EXPECT_EQ(volume.SamplePoint(p, lambda).sigma_a, SampledSpectrum(expected));
        Ray ray(p, Vector3f(1, 0, 0), 0, &volume);
        auto iter = volume.SampleRay(ray, 1, lambda);
        auto seg = iter.Next();
        ASSERT_TRUE(seg.has_value());
        EXPECT_EQ(seg->sigma_maj[0], 2 * expected);
    };
    check(-2044, 7);
    check(-512, .125f);  // Constant tile within a stored root child.
    check(1024, .125f);  // Missing root tile between the two stored tiles.
}

TEST(NanoVDBMedium, TrilinearPrecisionAtLeafBoundaries) {
    // Differences across adjacent z samples require promotion before
    // subtracting the two float voxels in a double-precision build.
    auto value = [](int x, int y, int z) -> Float {
        if (x < 0 || y < 0 || z < 0)
            return 0;
        return z & 1 ? (1 + x * .25f + y * .125f) : 0x1p-26f;
    };
    nanovdb::GridBuilder<float> builder(0.f);
    builder.setGridClass(nanovdb::GridClass::FogVolume);
    auto edit = builder.getAccessor();
    for (int z = 0; z < 10; ++z)
        for (int y = 0; y < 10; ++y)
            for (int x = 0; x < 10; ++x)
                edit.setValue(nanovdb::Coord(x, y, z), float(value(x, y, z)));
    auto grid = builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
        1, nanovdb::Vec3d(0, 0, 0), "density");
    ConstantSpectrum one(1);
    NanoVDBMedium volume(Transform(), &one, &one, 1, 0, std::move(grid), {}, 0, 0, 1,
                         Allocator());
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    // Interior, every face, every edge and the corner, including background.
    for (int edge : {-1, 7})
        for (int mask = 0; mask < 8; ++mask) {
            int x = (mask & 1) ? edge : 2;
            int y = (mask & 2) ? edge : 3;
            int z = (mask & 4) ? edge : 4;
            Point3f p(x + Float(.3187), y + Float(.4639), z + Float(.6191));
            auto blend = [](Float a, Float b, Float w) { return a + w * (b - a); };
            auto Z = [&](int i, int j) {
                return blend(value(i, j, z), value(i, j, z + 1), p.z - z);
            };
            auto Y = [&](int i) { return blend(Z(i, y), Z(i, y + 1), p.y - y); };
            Float expected = blend(Y(x), Y(x + 1), p.x - x);
            EXPECT_EQ(expected, volume.SamplePoint(p, lambda).sigma_a[0]);
        }
}

TEST(NanoVDBMedium, SignedVoxelLimits) {
    constexpr int lo = std::numeric_limits<int32_t>::min();
    constexpr int hi = std::numeric_limits<int32_t>::max();
    for (int axis = 0; axis < 3; ++axis) {
        nanovdb::Vec3<Float> p(0, 0, 0);
        p[axis] = Float(lo);
        EXPECT_TRUE(detail::ValidNanoVDBStencil(p));
        p[axis] = NextFloatDown(Float(lo));
        EXPECT_FALSE(detail::ValidNanoVDBStencil(p));
        p[axis] = Float(hi);
        EXPECT_FALSE(detail::ValidNanoVDBStencil(p));
        p[axis] = NextFloatDown(Float(hi));
        EXPECT_TRUE(detail::ValidNanoVDBStencil(p));
        p[axis] = std::numeric_limits<Float>::quiet_NaN();
        EXPECT_FALSE(detail::ValidNanoVDBStencil(p));
    }

    for (int first : {lo, hi - 7}) {
        nanovdb::GridBuilder<float> builder(.125f);
        builder.setGridClass(nanovdb::GridClass::FogVolume);
        auto edit = builder.getAccessor();
        edit.setValue(nanovdb::Coord(first, 0, 0), 3.f);
        auto handle = builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
            1, nanovdb::Vec3d(-double(first), 0, 0), "density");

        // Add the last voxel after building. GridBuilder tries to form
        // the exclusive end as a signed Coord, which cannot hold INT_MAX + 1.
        auto *grid = handle.grid<float>();
        auto *leaf = grid->tree().getFirstNode<0>();
        leaf->setValue(nanovdb::Coord(first + 7, 0, 0), 3.f);
        leaf->updateBBox();
        grid->tree().root().data()->mBBox.max()[0] = first + 7;
        grid->data()->mWorldBBox.max()[0] = 8;

        ConstantSpectrum one(1);
        NanoVDBMedium volume(Transform(), &one, &one, 1, 0, std::move(handle), {}, 0,
                             0, 1, Allocator());
        auto lambda = SampledWavelengths::SampleVisible(.5f);
        auto density = [&](Float x) {
            return volume.SamplePoint(Point3f(x, 0, 0), lambda).sigma_a[0];
        };
        if (first == lo || sizeof(Float) == 8)
            EXPECT_EQ(density(0), 3);
        EXPECT_EQ(density(0x1p40f), .125f);
        EXPECT_EQ(density(-0x1p40f), .125f);
        if (sizeof(Float) == 8) {
            EXPECT_EQ(density(6.5f), 1.5625f);
            if (first != lo)
                EXPECT_EQ(density(7), .125f);
        }

        Ray ray(Point3f(6.5f, .25f, .25f), Vector3f(1, 0, 0), 0, &volume);
        auto iter = volume.SampleRay(ray, 1, lambda);
        auto segment = iter.Next();
        ASSERT_TRUE(bool(segment));
        EXPECT_EQ(segment->sigma_maj[0], 6);
    }
}

TEST(Majorant, TransparentFirstWavelength) {
    // The first wavelength cannot trigger a collision, but the others still
    // attenuate. With both coefficients linear from 0 to 1 over 400-800 nm,
    // the i-th sampled wavelength has extinction 2*i/NSpectrumSamples.
    SampledWavelengths lambda = SampledWavelengths::SampleUniform(0, 400, 800);
    const Float nm[] = {400, 800}, values[] = {0, 1};
    PiecewiseLinearSpectrum coefficient(nm, values);
    ConstantSpectrum black(0);
    Float density[8] = {1, 1, 1, 1, 1, 1, 1, 1};
    SampledGrid<Float> grid(density, 2, 2, 2, Allocator());
    SampledGrid<Float> le({1.f}, 1, 1, 1, Allocator());
    Transform transform = Translate(Vector3f(3, 0, 0)) * Scale(-2, 1, 1);
    GridMedium medium(Bounds3f(Point3f(0, 0, 0), Point3f(1, 1, 1)), transform,
                      &coefficient, &coefficient, 1, 0, std::move(grid), {}, 1, 0,
                      &black, std::move(le), Allocator());

    // The transformed grid occupies x in [1, 3]. Trace from both sides with
    // non-unit directions, stopping before, inside and beyond the grid.
    for (int sign : {-1, 1}) {
        Ray ray(Point3f(2 - 2 * sign, .5f, .5f), Vector3f(4 * sign, 0, 0), 0, &medium);
        auto check = [&](Float tMax, Float distance) {
            RNG rng, initial = rng;
            auto collision = [](Point3f, MediumProperties, SampledSpectrum, SampledSpectrum) {
                ADD_FAILURE() << "Unexpected collision at a transparent wavelength";
                return false;
            };
            SampledSpectrum tr = SampleT_maj(ray, tMax, .25f, rng, lambda, collision);
            EXPECT_EQ(rng - initial, 0);
            EXPECT_EQ(tr[0], 1);
            for (int i = 1; i < NSpectrumSamples; ++i) {
                Float expected = std::exp(-distance * (2 * i) / NSpectrumSamples);
                // Allow the FastExp approximation in each of 16 grid cells.
                EXPECT_NEAR(tr[i], expected, expected * .005f)
                    << "direction=" << sign << " tMax=" << tMax << " wavelength=" << i;
            }
        };
        check(.125f, 0);
        check(.6f, 1.4f);
        check(1, 2);
    }
}

TEST(HenyeyGreenstein, SamplingMatch) {
    RNG rng;
    for (float g = -.75; g <= 0.75; g += 0.25) {
        HGPhaseFunction hg(g);
        for (int i = 0; i < 100; ++i) {
            Vector3f wo =
                SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
            Point2f u{rng.Uniform<Float>(), rng.Uniform<Float>()};
            auto ps = hg.Sample_p(wo, u);
            EXPECT_TRUE(ps.has_value());
            // Phase function is normalized, and the sampling method should be
            // exact.
            EXPECT_EQ(ps->p, ps->pdf);
            EXPECT_NEAR(ps->p, hg.p(wo, ps->wi), 1e-4f) << "Failure with g = " << g;
        }
    }
}

TEST(HenyeyGreenstein, SamplingOrientationForward) {
    HGPhaseFunction hg(0.95);
    Vector3f wo(-1, 0, 0);
    int nForward = 0, nBackward = 0;
    for (Point2f u : Uniform2D(100)) {
        auto ps = hg.Sample_p(wo, u);
        EXPECT_TRUE(ps.has_value());
        if (ps->wi.x > 0)
            ++nForward;
        else
            ++nBackward;
    }
    // With g = 0.95, almost all of the samples should have wi.x > 0.
    EXPECT_GE(nForward, 10 * nBackward);
}

TEST(HenyeyGreenstein, SamplingOrientationBackward) {
    HGPhaseFunction hg(-0.95);
    Vector3f wo(-1, 0, 0);
    int nForward = 0, nBackward = 0;
    for (Point2f u : Uniform2D(100)) {
        auto ps = hg.Sample_p(wo, u);
        EXPECT_TRUE(ps.has_value());
        if (ps->wi.x > 0)
            ++nForward;
        else
            ++nBackward;
    }
    // With g = -0.95, almost all of the samples should have wi.x < 0.
    EXPECT_GE(nBackward, 10 * nForward);
}

TEST(HenyeyGreenstein, Normalized) {
    RNG rng;
    for (float g = -.75; g <= 0.75; g += 0.25) {
        HGPhaseFunction hg(g);
        Vector3f wo = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
        Float sum = 0;
        int sqrtSamples = 64;
        int nSamples = sqrtSamples * sqrtSamples;
        for (Point2f u : Stratified2D(sqrtSamples, sqrtSamples)) {
            Vector3f wi = SampleUniformSphere(u);
            sum += hg.p(wo, wi);
        }
        // Phase function should integrate to 1/4pi.
        EXPECT_NEAR(sum / nSamples, 1. / (4. * Pi), 1e-3f);
    }
}

TEST(HenyeyGreenstein, g) {
    RNG rng;
    for (float g = -.75; g <= 0.75; g += 0.25) {
        HGPhaseFunction hg(g);
        Vector3f wo = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
        Float sum = 0;
        int sqrtSamples = 64;
        int nSamples = sqrtSamples * sqrtSamples;
        for (Point2f u : Stratified2D(sqrtSamples, sqrtSamples)) {
            Vector3f wi = SampleUniformSphere(u);
            // Negate dot to match direction convention
            sum += hg.p(wo, wi) * -Dot(wo, wi);
        }
        Float gEst = sum / (nSamples * UniformSpherePDF());
        EXPECT_NEAR(g, gEst, .01);
    }
}

namespace {

void ApplyAffineMapToGrid(nanovdb::GridHandle<NanoVDBBuffer> &handle,
                          const double mat[9], const double invMat[9],
                          const double vec[3]) {
    auto *grid = handle.grid<float>();
    ASSERT_NE(grid, nullptr);
    auto *gd = reinterpret_cast<nanovdb::GridData *>(grid);
    for (int i = 0; i < 9; ++i) {
        gd->mMap.mMatD[i] = mat[i];
        gd->mMap.mMatF[i] = float(mat[i]);
        gd->mMap.mInvMatD[i] = invMat[i];
        gd->mMap.mInvMatF[i] = float(invMat[i]);
    }
    for (int i = 0; i < 3; ++i) {
        gd->mMap.mVecD[i] = vec[i];
        gd->mMap.mVecF[i] = float(vec[i]);
    }
    gd->mMap.mTaperD = 1.0;
    gd->mMap.mTaperF = 1.0f;

    auto ibox = grid->indexBBox();
    const double ix[2] = {double(ibox.min()[0]), double(ibox.max()[0])};
    const double iy[2] = {double(ibox.min()[1]), double(ibox.max()[1])};
    const double iz[2] = {double(ibox.min()[2]), double(ibox.max()[2])};
    nanovdb::Vec3R wMin(std::numeric_limits<double>::infinity());
    nanovdb::Vec3R wMax(-std::numeric_limits<double>::infinity());
    for (int corner = 0; corner < 8; ++corner) {
        nanovdb::Vec3R wp = grid->indexToWorld(
            nanovdb::Vec3R(ix[corner & 1], iy[(corner >> 1) & 1], iz[(corner >> 2) & 1]));
        for (int k = 0; k < 3; ++k) {
            wMin[k] = std::min(wMin[k], wp[k]);
            wMax[k] = std::max(wMax[k], wp[k]);
        }
    }
    gd->mWorldBBox = nanovdb::BBox<nanovdb::Vec3R>(wMin, wMax);
}

void CheckNanoVDBMajorant(const char *label, nanovdb::GridHandle<NanoVDBBuffer> handle,
                          const double mat[9], const double invMat[9],
                          const double vec[3]) {
    ApplyAffineMapToGrid(handle, mat, invMat, vec);
    ConstantSpectrum sa(1.f), ss(1.f);
    NanoVDBMedium nvdb(Transform(), &sa, &ss, 1.f, 0.f, std::move(handle), {}, 0.f, 0.f,
                       1.f, Allocator());
    Bounds3f b;
    for (int corner = 0; corner < 8; ++corner) {
        double ix = (corner & 1) ? 7.0 : 0.0;
        double iy = (corner & 2) ? 7.0 : 0.0;
        double iz = (corner & 4) ? 7.0 : 0.0;
        b = Union(b, Point3f(mat[0] * ix + mat[1] * iy + mat[2] * iz + vec[0],
                             mat[3] * ix + mat[4] * iy + mat[5] * iz + vec[1],
                             mat[6] * ix + mat[7] * iy + mat[8] * iz + vec[2]));
    }
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.5f);

    Float maxMaj = 0;
    const int nGrid = 7;
    auto checkRay = [&](Point3f o, Vector3f d) {
        Ray ray(o, Normalize(d), 0.f, &nvdb);
        DDAMajorantIterator iter = nvdb.SampleRay(ray, 100.f, lambda);
        while (auto seg = iter.Next()) {
            maxMaj = std::max(maxMaj, seg->sigma_maj[0]);
            for (int s = 0; s <= 12; ++s) {
                Float t = Lerp(Float(s) / 12.f, seg->tMin, seg->tMax);
                Point3f p = ray(t);
                MediumProperties mp = nvdb.SamplePoint(p, lambda);
                Float sigma_t = mp.sigma_a[0] + mp.sigma_s[0];
                EXPECT_LE(sigma_t, seg->sigma_maj[0] * (1.f + 1e-5f) + 1e-6f)
                    << label << " at p=" << p << " sigma_t=" << sigma_t
                    << " sigma_maj=" << seg->sigma_maj[0];
            }
        }
    };

    for (int i = 0; i < nGrid; ++i) {
        Float u = (Float(i) + 0.5f) / nGrid;
        for (int j = 0; j < nGrid; ++j) {
            Float v = (Float(j) + 0.5f) / nGrid;
            checkRay(Point3f(b.pMin.x - 1, Lerp(u, b.pMin.y, b.pMax.y),
                             Lerp(v, b.pMin.z, b.pMax.z)),
                     Vector3f(1, 0, 0));
            checkRay(Point3f(Lerp(u, b.pMin.x, b.pMax.x), b.pMin.y - 1,
                             Lerp(v, b.pMin.z, b.pMax.z)),
                     Vector3f(0, 1, 0));
            checkRay(Point3f(Lerp(u, b.pMin.x, b.pMax.x), Lerp(v, b.pMin.y, b.pMax.y),
                             b.pMin.z - 1),
                     Vector3f(0, 0, 1));
        }
    }
    const nanovdb::Coord peaks[4] = {{1, 2, 3}, {6, 1, 5}, {0, 7, 0}, {7, 7, 7}};
    for (auto c : peaks) {
        Point3f wp(mat[0] * c[0] + mat[1] * c[1] + mat[2] * c[2] + vec[0],
                   mat[3] * c[0] + mat[4] * c[1] + mat[5] * c[2] + vec[1],
                   mat[6] * c[0] + mat[7] * c[1] + mat[8] * c[2] + vec[2]);
        checkRay(wp - Vector3f(5, 3, 2), Vector3f(5, 3, 2));
        checkRay(wp - Vector3f(1, 0, 0), Vector3f(1, 0, 0));
    }
    EXPECT_GE(maxMaj, 15.9f) << label;
}

nanovdb::GridHandle<NanoVDBBuffer> MakeSequentialTestGrid() {
    nanovdb::GridBuilder<float> builder(0.f);
    builder.setGridClass(nanovdb::GridClass::FogVolume);
    auto acc = builder.getAccessor();
    acc.setValue(nanovdb::Coord(0, 0, 0), 0.5f);
    acc.setValue(nanovdb::Coord(1, 2, 3), 5.0f);
    acc.setValue(nanovdb::Coord(6, 1, 5), 7.0f);
    acc.setValue(nanovdb::Coord(0, 7, 0), 3.0f);
    acc.setValue(nanovdb::Coord(7, 7, 7), 8.0f);
    return builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
        1.0, nanovdb::Vec3d(0, 0, 0), "density");
}

nanovdb::GridHandle<NanoVDBBuffer> MakeFallbackTestGridWithActiveTile() {
    auto handle = MakeSequentialTestGrid();
    // Clear the IsBreadthFirst/sequential flag on TreeData via a synthetic active tile count
    // so NanoVDBMedium takes the `else` fallback path cleanly.
    auto *grid = handle.grid<float>();
    auto *td = const_cast<nanovdb::FloatGrid::TreeType::DataType *>(grid->tree().data());
    td->mTileCount[2] = 1;  // Forces hasConstantTiles == true -> fallback path
    return handle;
}

}  // namespace

TEST(Majorant, NanoVDBRotatedAndNegativeScale) {
    const double negMat[9] = {-0.5, 0.0, 0.0, 0.0, -0.5, 0.0, 0.0, 0.0, -0.5};
    const double negInv[9] = {-2.0, 0.0, 0.0, 0.0, -2.0, 0.0, 0.0, 0.0, -2.0};
    const double negVec[3] = {4.0, 4.0, 4.0};
    CheckNanoVDBMajorant("leaf-negative-scale", MakeSequentialTestGrid(), negMat, negInv,
                         negVec);
    CheckNanoVDBMajorant("fallback-negative-scale", MakeFallbackTestGridWithActiveTile(),
                         negMat, negInv, negVec);

    const double c = std::sqrt(0.5);
    const double s = c;
    const double rotMat[9] = {0.5 * c, -0.5 * s, 0.0, 0.5 * s, 0.5 * c, 0.0, 0.0, 0.0,
                              -0.5};
    const double rotInv[9] = {2.0 * c, 2.0 * s, 0.0, -2.0 * s, 2.0 * c, 0.0, 0.0, 0.0,
                              -2.0};
    const double rotVec[3] = {1.0, -2.0, 5.0};
    CheckNanoVDBMajorant("leaf-rotated-neg-z", MakeSequentialTestGrid(), rotMat, rotInv,
                         rotVec);
    CheckNanoVDBMajorant("fallback-rotated-neg-z", MakeFallbackTestGridWithActiveTile(),
                         rotMat, rotInv, rotVec);
}

namespace {

template <typename F>
nanovdb::GridHandle<NanoVDBBuffer> MakeDenseTestGrid(int n, double spacing, F density) {
    nanovdb::GridBuilder<float> builder(0.f);
    builder.setGridClass(nanovdb::GridClass::FogVolume);
    auto edit = builder.getAccessor();
    for (int z = 0; z < n; ++z)
        for (int y = 0; y < n; ++y)
            for (int x = 0; x < n; ++x)
                edit.setValue(nanovdb::Coord(x, y, z), density(x, y, z));
    return builder.getHandle<nanovdb::AbsDiff, NanoVDBBuffer>(
        spacing, nanovdb::Vec3d(0, 0, 0), "density");
}

}  // namespace

TEST(Majorant, NanoVDBLeafInterpolation) {
    auto handle = MakeDenseTestGrid(16, 1, [](int x, int y, int z) {
        return ((13 * x + 7 * y + z) % 37 + 1) / 37.f;
    });
    const auto &tree = handle.grid<float>()->tree();
    NanoVDBMedium::FastNanoVDBAccessor cache(tree);
    // Interior, each face, edge and corner, then a leaf next to background.
    for (int mask = 0; mask < 8; ++mask) {
        for (int i = 0; i < 8; ++i) {
            nanovdb::Vec3<Float> p((mask & 1 ? 7 : i) + .3187f,
                                   (mask & 2 ? 7 : i + 1) + .4639f,
                                   (mask & 4 ? 7 : 15 - i) + .6191f);
            EXPECT_EQ(detail::SampleNanoVDB(tree, p),
                      NanoVDBMedium::SampleNanoVDBTrilinear(cache, p));
        }
    }
}

TEST(NanoVDBMedium, LeafCrossingPreservesSpectrum) {
    auto handle = MakeDenseTestGrid(16, 1, [](int x, int, int) {
        return x < 8 ? .1f : .4f;
    });
    ConstantSpectrum sa(.2f), ss(.6f);
    NanoVDBMedium volume(Transform(), &sa, &ss, 1, 0, std::move(handle), {}, 0, 0, 1,
                         Allocator());
    ASSERT_TRUE(volume.IsAchromatic());
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    Ray ray(Point3f(4, 4.5f, 4.5f), Vector3f(1, 0, 0), 0, &volume);

    // Compare all four lanes to scalar tracking on both sides of x = 8 and
    // where the interpolation stencil straddles the leaf boundary.
    bool left = false, face = false, right = false;
    for (int i = 0; i < 128; ++i) {
        RNG rng(100, i), fast = rng;
        SampledSpectrum tr(1.f), rl(1.f), ru(1.f);
        Float u = rng.Uniform<Float>();
        SampledSpectrum tail = SampleT_maj<false>(
            ray, 20, u, rng, lambda,
            [&](Point3f p, MediumProperties mp, SampledSpectrum maj, SampledSpectrum tm) {
                left |= p.x < 7;
                face |= p.x >= 7 && p.x < 8;
                right |= p.x >= 8;
                SampledSpectrum sigmaNull = ClampZero(maj - mp.sigma_a - mp.sigma_s);
                Float pdf = tm[0] * maj[0];
                tr *= tm * sigmaNull / pdf;
                rl *= tm * maj / pdf;
                ru *= tm * sigmaNull / pdf;
                if ((tr / (rl + ru).Average()).MaxComponentValue() < .05f) {
                    if (rng.Uniform<Float>() < .75f)
                        tr = SampledSpectrum(0.f);
                    else
                        tr /= .25f;
                }
                return bool(tr);
            });
        if (tail[0] == 0)
            tr = SampledSpectrum(0.f);
        else
            tr *= tail / tail[0];

        SampledSpectrum fastTr(1.f), fastRl(1.f), fastRu(1.f);
        volume.RatioTrackAchromatic(ray, 20, fast, fastTr, fastRl, fastRu);
        EXPECT_EQ(tr, fastTr);
        EXPECT_EQ(rl, fastRl);
        EXPECT_EQ(ru, fastRu);
        EXPECT_EQ(0, rng - fast);
    }
    EXPECT_TRUE(left && face && right);
}

TEST(Majorant, NanoVDBOptimizedTracking) {
    auto handle = MakeDenseTestGrid(8, .7, [](int, int, int) { return 1.f; });
    ConstantSpectrum sa(0.f), ss(2.f);
    NanoVDBMedium volume(Transform(), &sa, &ss, 1, 0, std::move(handle), {}, 0, 0, 1,
                         Allocator());
    ASSERT_TRUE(volume.IsAchromatic());
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.3f);
    Ray ray(Point3f(.75f, 1.1f, 2.3f), Vector3f(.73f, .47f, -.27f), 0, &volume);
    // Compare every crossing, including zero-length segments at a corner.
    for (Ray r : {ray, Ray(Point3f(-1, -1, -1), Vector3f(1, 1, 1))}) {
        NanoVDBMedium::AchromDDA dda;
        Float tMax = 4;
        Ray fast = r;
        ASSERT_TRUE(volume.InitAchromaticDDA(fast, tMax, dda));
        Float limit = 4;
        NormalizeMajorantRay(r, limit);
        auto iter = volume.SampleRay(r, limit, lambda);
        bool done = false;
        while (auto segment = iter.Next()) {
            ASSERT_FALSE(done);
            Float exit;
            done = volume.AdvanceAchromaticDDA(dda, &exit);
            ASSERT_EQ(segment->tMax, exit);
        }
        EXPECT_TRUE(done);
    }

    for (bool wavefront : {false, true}) {
        RNG rng(11, 19), expected = rng;
        Float u = .95f;
        // The first event is real scattering in this constant medium. Only
        // wavefront fetches its mode sample before traversing the grid.
        if (wavefront)
            expected.Uniform<Float>();
        Point3f point;
        bool hit = false;
        SampleT_maj(ray, 4, u, expected, lambda,
                    [&](Point3f p, MediumProperties, SampledSpectrum, SampledSpectrum) {
                        point = p;
                        hit = true;
                        return false;
                    });
        ASSERT_TRUE(hit);
        if (!wavefront)
            expected.Uniform<Float>();

        SampledSpectrum L(0.f), beta(1.f), ru(1.f), rl(1.f);
        Point3f scatter;
        PhaseFunction phase;
        int depth = 0;
        int64_t events = 0;
        int mode = wavefront ? volume.DeltaTrackAchromatic<true>(
                                   ray, 4, u, rng, lambda, depth, 5, L, beta, ru, rl,
                                   &scatter, &phase, &events)
                             : volume.DeltaTrackAchromatic(ray, 4, u, rng, lambda, depth,
                                                           5, L, beta, ru, rl, &scatter,
                                                           &phase, &events);
        ASSERT_EQ(1, mode);
        EXPECT_EQ(1, events);
        EXPECT_EQ(point, scatter);
        EXPECT_EQ(0, rng - expected);
    }

    // A segment that misses the grid must still consume its initial distance.
    RNG rng(42, 7), expected = rng;
    expected.Uniform<Float>();
    SampledSpectrum tr(1.f), ru(1.f), rl(1.f);
    Ray miss(Point3f(-2, -2, -2), Vector3f(-1, 0, 0), 0, &volume);
    volume.RatioTrackAchromatic(miss, 1, rng, tr, rl, ru);
    EXPECT_EQ(SampledSpectrum(1.f), tr);
    EXPECT_EQ(0, rng - expected);
}

TEST(NanoVDBMedium, Iss75NoPhantomNullScatterAtMajorant) {
    // For these densities the rounded reciprocal yields one ULP below
    // unity. Direct division must select a real scatter even at the last u.
    constexpr Float d = sizeof(Float) == 4 ? 41 : 49;
    ASSERT_EQ(OneMinusEpsilon, d * (Float(1) / d));
    auto handle = MakeDenseTestGrid(8, 1, [](int, int, int) { return float(d); });
    ConstantSpectrum sa(0), ss(1);
    NanoVDBMedium volume(Transform(), &sa, &ss, 1, 0, std::move(handle), {}, 0, 0, 1,
                         Allocator());
    ASSERT_TRUE(volume.IsAchromatic());
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    Ray ray(Point3f(1.5f, 3.5f, 3.5f), Vector3f(1, 0, 0), 0, &volume);
    for (bool wavefront : {false, true}) {
        RNG rng(0, 0xadf2bdec1e6a2b31ULL), check = rng;
        ASSERT_EQ(OneMinusEpsilon, check.Uniform<Float>());
        // Volpath consumes the next distance variate before the event.
        constexpr int draws = sizeof(Float) / sizeof(uint32_t);
        if (!wavefront)
            rng.Advance(-draws);
        RNG start = rng;
        SampledSpectrum L(0.f), beta(1.f), ru(1.f), rl(1.f);
        Point3f p;
        PhaseFunction phase;
        int depth = 0;
        int64_t events = 0;
        int mode = wavefront ? volume.DeltaTrackAchromatic<true>(
                                   ray, 5, .5f, rng, lambda, depth, 5, L, beta, ru, rl, &p,
                                   &phase, &events)
                             : volume.DeltaTrackAchromatic(ray, 5, .5f, rng, lambda, depth,
                                                           5, L, beta, ru, rl, &p, &phase,
                                                           &events);
        ASSERT_EQ(1, mode);
        EXPECT_EQ(1, depth);
        EXPECT_EQ(1, events);
        EXPECT_EQ(2 * draws, rng - start);
        EXPECT_EQ(SampledSpectrum(1.f), beta);
        EXPECT_EQ(SampledSpectrum(1.f), rl);
        EXPECT_EQ(ray(SampleExponential(.5f, d)), p);
    }
}

TEST(Majorant, ExtremeDirectionLengths) {
    const Float step = sizeof(Float) == 4 ? Float(0x1p-80) : Float(0x1p-560);
    ConstantSpectrum zero(0), one(1);
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    // Fix the optical depth at one while the squared length underflows or
    // overflows. The ray length, extinction and collision point stay finite.
    for (Float distance : {step, 1 / step}) {
        HomogeneousMedium medium(&one, &zero, 1 / distance, &zero, 0, 0, Allocator());
        Ray ray(Point3f(0, 0, 0), Vector3f(0, distance, 0), 0, &medium);
        RNG rng(1);
        int samples = 0;
        auto visit = [&](Point3f p, MediumProperties, SampledSpectrum, SampledSpectrum) {
            ++samples;
            EXPECT_EQ(SampleExponential(.5f, Float(1)), p.y / distance);
            return false;
        };
        SampledSpectrum tr = SampleT_maj(ray, 1, .875f, rng, lambda, visit);
        EXPECT_EQ(0, samples);
        EXPECT_EQ(FastExp(Float(-1)), tr[0]);
        SampleT_maj(ray, 1, .5f, rng, lambda, visit);
        EXPECT_EQ(1, samples);
    }
}

#ifndef PBRT_IS_GPU_CODE
TEST(NanoVDBMedium, AchromaticRatioAndDeltaMatchSampleTMaj) {
    auto handle = MakeDenseTestGrid(8, 1, [](int x, int, int) {
        return x < 2 ? 0.f : 0.4f;
    });
    ConstantSpectrum sa(0.2f), ss(0.6f);
    NanoVDBMedium nvdb(Transform(), &sa, &ss, 1.f, 0.f, std::move(handle), {}, 0.f, 0.f,
                       1.f, Allocator());
    ASSERT_TRUE(nvdb.IsAchromatic());

    SampledWavelengths lambda = SampledWavelengths::SampleVisible(0.5f);
    Ray ray(Point3f(-1.f, 4.5f, 4.5f), Vector3f(1.f, 0.f, 0.f), 0.f, &nvdb);
    // Exact optical depth: 6 voxels * 0.4 * (0.2 + 0.6) = 1.92 -> exp(-1.92)
    Float expectedTr = std::exp(-6.f * 0.4f * 0.8f);
    constexpr int N = 4096;
    double sumRef = 0, sumFast = 0;
    int scatRef = 0, scatFast = 0;
    for (int i = 0; i < N; ++i) {
        // Ratio tracking reference vs fast
        RNG r1(100, i), r2(100, i);
        SampledSpectrum tr1(1.f), rl1(1.f), ru1(1.f);
        Float u1 = r1.Uniform<Float>();
        SampledSpectrum tm1 = SampleT_maj<false>(
            ray, 20.f, u1, r1, lambda,
            [&](Point3f, MediumProperties mp, SampledSpectrum sm, SampledSpectrum tm) {
                SampledSpectrum sn = ClampZero(sm - mp.sigma_a - mp.sigma_s);
                Float pdf = tm[0] * sm[0];
                tr1 *= tm * sn / pdf;
                rl1 *= tm * sm / pdf;
                ru1 *= tm * sn / pdf;
                SampledSpectrum Tr = tr1 / (rl1 + ru1).Average();
                if (Tr.MaxComponentValue() < 0.05f) {
                    if (r1.Uniform<Float>() < 0.75f)
                        tr1 = SampledSpectrum(0.f);
                    else
                        tr1 /= 0.25f;
                }
                return bool(tr1);
            });
        if (tm1[0] == 0) tr1 = SampledSpectrum(0.f);
        else tr1 *= tm1 / tm1[0];

        SampledSpectrum tr2(1.f), rl2(1.f), ru2(1.f);
        nvdb.RatioTrackAchromatic(ray, 20.f, r2, tr2, rl2, ru2);
        EXPECT_FALSE(tr2.HasNaNs());
        EXPECT_TRUE(IsFinite(tr2[0]));
        EXPECT_EQ(tr1, tr2);
        EXPECT_EQ(rl1, rl2);
        EXPECT_EQ(ru1, ru2);
        EXPECT_EQ(0, r1 - r2);
        sumRef += tr1[0];
        sumFast += tr2[0];

        // Delta tracking fast path validity
        RNG r3(200, i);
        Float u3 = r3.Uniform<Float>();
        SampledSpectrum L3(0.f), beta3(1.f), ru3(1.f), rl3(1.f);
        Point3f sp;
        PhaseFunction pf;
        int depth = 0;
        int64_t inter = 0;
        int rc = nvdb.DeltaTrackAchromatic(ray, 20.f, u3, r3, lambda, depth, 5, L3, beta3,
                                           ru3, rl3, &sp, &pf, &inter);
        EXPECT_FALSE(beta3.HasNaNs());
        EXPECT_FALSE(rl3.HasNaNs());
        if (rc == 1) ++scatFast;

        RNG r4(200, i);
        Float u4 = r4.Uniform<Float>();
        SampledSpectrum beta4(1.f), ru4(1.f), rl4(1.f);
        int d4 = 0;
        bool s4 = false;
        SampleT_maj(ray, 20.f, u4, r4, lambda,
                    [&](Point3f, MediumProperties mp, SampledSpectrum sm,
                        SampledSpectrum tm) {
                        Float pA = mp.sigma_a[0] / sm[0];
                        Float pS = mp.sigma_s[0] / sm[0];
                        Float pN = std::max<Float>(0, 1 - pA - pS);
                        Float um = r4.Uniform<Float>() * (pA + pS + pN);
                        if (um < pA) return false;
                        if (um < pA + pS) {
                            if (d4++ < 5) s4 = true;
                            return false;
                        }
                        SampledSpectrum sn = ClampZero(sm - mp.sigma_a - mp.sigma_s);
                        Float pdf = tm[0] * sn[0];
                        if (pdf == 0) { beta4 = SampledSpectrum(0.f); return false; }
                        beta4 *= tm * sn / pdf;
                        ru4 *= tm * sn / pdf;
                        rl4 *= tm * sm / pdf;
                        return bool(beta4 && ru4);
                    });
        EXPECT_EQ(s4, rc == 1);
        EXPECT_EQ(beta4, beta3);
        EXPECT_EQ(rl4, rl3);
        EXPECT_EQ(ru4, ru3);
        EXPECT_EQ(0, r4 - r3);
        if (s4) ++scatRef;
    }
    EXPECT_NEAR(sumRef / N, expectedTr, 0.03);
    EXPECT_NEAR(sumFast / N, expectedTr, 0.03);
    EXPECT_NEAR(double(scatFast) / N, double(scatRef) / N, 0.03);
}
#endif

TEST(Medium, HomogeneousPropertiesAndSingleSegment) {
    pstd::pmr::monotonic_buffer_resource arena;
    SceneParameters params;
    params.Floats("spectrum", "sigma_a", {360, .5f, 830, .5f});
    params.Floats("spectrum", "sigma_s", {360, 2, 830, 2});
    params.Floats("float", "scale", {2});
    Medium medium = Medium::Create("homogeneous", params.Dict(), Transform(), nullptr,
                                   Allocator(&arena));
    ASSERT_TRUE(medium.Is<HomogeneousMedium>());
    EXPECT_FALSE(medium.IsEmissive());
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    auto mp = medium.SamplePoint({1, 2, 3}, lambda);
    EXPECT_NEAR(Inv4Pi, mp.phase.p({1, 0, 0}, {0, 0, 1}), 1e-7);
    ScratchBuffer scratch;
    auto it = medium.SampleRay(Ray({0, 0, 0}, {1, 0, 0}), 3, lambda, scratch);
    auto seg = it.Next();
    ASSERT_TRUE(seg.has_value());
    EXPECT_EQ(0, seg->tMin);
    EXPECT_EQ(3, seg->tMax);
    EXPECT_FALSE(it.Next().has_value());
    for (int i = 0; i < NSpectrumSamples; ++i) {
        EXPECT_EQ(1, mp.sigma_a[i]);
        EXPECT_EQ(4, mp.sigma_s[i]);
        EXPECT_EQ(0, mp.Le[i]);
        EXPECT_EQ(5, seg->sigma_maj[i]);
    }
}

TEST(Medium, PresetScatteringAndInterfaceSelection) {
    pstd::pmr::monotonic_buffer_resource arena;
    Allocator alloc(&arena);
    Spectrum a = nullptr, s = nullptr;
    EXPECT_FALSE(GetMediumScatteringProperties("not a preset", &a, &s, alloc));
    ASSERT_TRUE(GetMediumScatteringProperties("Skin1", &a, &s, alloc));
    RGBUnboundedSpectrum absorption(*RGBColorSpace::sRGB, RGB(.032, .17, .48));
    RGBUnboundedSpectrum scattering(*RGBColorSpace::sRGB, RGB(.74, .88, 1.01));
    SceneParameters params;
    params.Add("string", "preset").AddString("Skin1");
    params.Floats("float", "scale", {2});
    Medium inside = Medium::Create("homogeneous", params.Dict(), Transform(), nullptr, alloc);
    Medium outside = Medium::Create("cloud", {}, Transform(), nullptr, alloc);
    auto lambda = SampledWavelengths::SampleUniform(0, 400, 800);
    auto props = inside.SamplePoint({}, lambda);
    for (int i = 0; i < NSpectrumSamples; ++i) {
        EXPECT_EQ(absorption(lambda[i]), a(lambda[i]));
        EXPECT_EQ(scattering(lambda[i]), s(lambda[i]));
        EXPECT_EQ(2 * a(lambda[i]), props.sigma_a[i]);
        EXPECT_EQ(2 * s(lambda[i]), props.sigma_s[i]);
    }
    MediumInterface boundary(inside, outside);
    ASSERT_TRUE(boundary.IsMediumTransition());
    SurfaceInteraction surf;
    surf.n = {0, 1, 0};
    surf.mediumInterface = &boundary;
    Interaction &crossing = surf;
    EXPECT_EQ(&surf, &crossing.AsSurface());
    EXPECT_EQ(inside, crossing.GetMedium({0, -1, 0}));
    EXPECT_EQ(inside, crossing.GetMedium({1, 0, 0}));
    EXPECT_EQ(outside, crossing.SpawnRay({0, 1, 0}).medium);
    MediumInteraction collision({1, 2, 3}, {0, 0, 1}, .5f, inside, props.phase);
    const Interaction &scatter = collision;
    EXPECT_EQ(&collision, &scatter.AsMedium());
    EXPECT_EQ(inside, scatter.GetMedium());
    auto ray = scatter.SpawnRay({1, 0, 0});
    EXPECT_EQ(inside, ray.medium);
    EXPECT_EQ(.5f, ray.time);
    EXPECT_EQ(Point3f(1, 2, 3), ray.o);
}

TEST(RayDifferential, NaNDetectionOnlyUsesActiveRays) {
    RayDifferential ray({1, 2, 3}, {0, 0, -1});
    ray.rxOrigin = ray.ryOrigin = ray.o;
    ray.rxDirection = ray.ryDirection = ray.d;
    auto check = [&](Float &component, bool primary) {
        Float saved = component;
        component = std::numeric_limits<Float>::quiet_NaN();
        ray.hasDifferentials = false;
        EXPECT_EQ(primary, ray.HasNaN());
        ray.hasDifferentials = true;
        EXPECT_TRUE(ray.HasNaN());
        component = saved;
        EXPECT_FALSE(ray.HasNaN());
    };
    for (int axis = 0; axis < 3; ++axis) {
        check(ray.o[axis], true);
        check(ray.d[axis], true);
        check(ray.rxOrigin[axis], false);
        check(ray.ryOrigin[axis], false);
        check(ray.rxDirection[axis], false);
        check(ray.ryDirection[axis], false);
    }
}

TEST(RayDifferential, InverseTransformAndFootprintScaling) {
    ConstantSpectrum zero(0), one(1);
    HomogeneousMedium fog(&zero, &one, 1, &zero, 0, 0, {});
    RayDifferential ray({6, 2, 12}, {0, 0, 4}, .375f, &fog);
    ray.hasDifferentials = true;
    ray.rxOrigin = Point3f(10, 2, 12);
    ray.ryOrigin = Point3f(6, 3, 12);
    ray.rxDirection = Vector3f(-2, 0, 4);
    ray.ryDirection = Vector3f(0, 1, 4);
    ray.ScaleDifferentials(.5f);
    Transform tr = Translate({4, 1, 8}) * Scale(-2, .5f, 4);
    Float limit = 2;
    auto local = tr.ApplyInverse(ray, &limit);
    EXPECT_TRUE(local.hasDifferentials);
    EXPECT_FALSE(local.HasNaN());
    EXPECT_EQ(ray.medium, local.medium);
    EXPECT_EQ(ray.time, local.time);
    EXPECT_EQ(Vector3f(0, 0, 1), local.d);
    EXPECT_EQ(Point3f(-2, 2, 1), local.rxOrigin);
    EXPECT_EQ(Point3f(-1, 3, 1), local.ryOrigin);
    EXPECT_EQ(Vector3f(.5f, 0, 1), local.rxDirection);
    EXPECT_EQ(Vector3f(0, 1, 1), local.ryDirection);
    // Only the primary ray advances to escape its origin error interval.
    EXPECT_GT(local.o.z, 1);
    EXPECT_LT(limit, 2);
    EXPECT_NEAR(0, Distance(Point3f(-1, 2, 3), local(limit)), 8 * MachineEpsilon);
    local.ScaleDifferentials(0);
    EXPECT_EQ(local.o, local.rxOrigin);
    EXPECT_EQ(local.o, local.ryOrigin);
    EXPECT_EQ(local.d, local.rxDirection);
    EXPECT_EQ(local.d, local.ryDirection);
}

TEST(Interaction, ShadowEndpointsClearBothErrorBounds) {
    ConstantSpectrum zero(0), one(1);
    HomogeneousMedium fog(&zero, &one, 1, &zero, 0, 0, {});
    MediumInterface boundary(&fog, nullptr);
    Normal3f normal(0, 0, 1);
    Interaction from(Point3fi({1, 2, 0}, {.25f, .5f, .125f}), normal, .375f);
    from.mediumInterface = &boundary;
    for (Float sign : {-1.f, 1.f}) {
        Interaction to(Point3fi({3, 4, sign * 2}, {.5f, .25f, .25f}), normal);
        auto connection = from.SpawnRayTo(to);
        Point3f start = from.OffsetRayOrigin(to.p());
        Point3f end = to.OffsetRayOrigin(from.p());
        EXPECT_EQ(start, connection.o);
        EXPECT_EQ(end - start, connection.d);
        EXPECT_EQ(from.time, connection.time);
        EXPECT_EQ(sign < 0 ? Medium(&fog) : Medium(), connection.medium);
        EXPECT_EQ(1, start.x);
        EXPECT_EQ(2, start.y);
        EXPECT_EQ(3, end.x);
        EXPECT_EQ(4, end.y);
        EXPECT_GT(sign * start.z, .125f);
        EXPECT_LT(sign * end.z, 1.75f);
        EXPECT_NEAR(.125f, sign * start.z, 4 * MachineEpsilon);
        EXPECT_NEAR(1.75f, sign * end.z, 8 * MachineEpsilon);
    }
    // A collision inside the medium has no surface normal to offset.
    MediumInteraction collision;
    Interaction &intr = collision;
    intr.AsMedium() = MediumInteraction({2, 3, 4}, {0, 0, 1}, .75f, &fog, nullptr);
    Ray shadow = intr.SpawnRayTo(from);
    EXPECT_EQ(Point3f(2, 3, 4), shadow.o);
    EXPECT_EQ(Medium(&fog), shadow.medium);
    EXPECT_EQ(.75f, shadow.time);
}

TEST(Medium, CloudAltitudeAndTransformedBounds) {
    // With procedural density zero the residual cloud is max(0, 1-2*y).
    SceneParameters params;
    params.Floats("float", "density", {0});
    params.Floats("spectrum", "sigma_a", {360, .25f, 830, .25f});
    params.Floats("spectrum", "sigma_s", {360, .5f, 830, .5f});
    Transform xf = Translate({1, 2, 4}) * Scale(-2, 4, 2);
    pstd::pmr::monotonic_buffer_resource arena;
    Medium cloud = Medium::Create("cloud", params.Dict(), xf, nullptr, Allocator(&arena));
    ASSERT_TRUE(cloud.Is<CloudMedium>());
    EXPECT_FALSE(cloud.IsEmissive());
    auto lambda = SampledWavelengths::SampleVisible(.25f);
    for (Float y : {0.f, .125f, .25f, .5f, .875f}) {
        Float d = std::max<Float>(0, 1 - 2 * y);
        auto mp = cloud.SamplePoint(xf(Point3f(.25f, y, .5f)), lambda);
        for (int i = 0; i < NSpectrumSamples; ++i) {
            EXPECT_EQ(d * .25f, mp.sigma_a[i]);
            EXPECT_EQ(d * .5f, mp.sigma_s[i]);
            EXPECT_EQ(0, mp.Le[i]);
        }
    }
    ScratchBuffer scratch;
    for (int sign : {-1, 1}) {
        Ray ray({Float(-3 * sign), 3, 5}, {Float(sign), 0, 0});
        for (Float limit : {1.f, 3.f, 8.f}) {
            auto it = cloud.SampleRay(ray, limit, lambda, scratch);
            auto segment = it.Next();
            ASSERT_EQ(limit > 2, segment.has_value());
            if (segment) {
                EXPECT_NEAR(2, segment->tMin, 4e-6);
                EXPECT_NEAR(std::min<Float>(4, limit), segment->tMax, 4e-6);
                for (int i = 0; i < NSpectrumSamples; ++i)
                    EXPECT_EQ(.75f, segment->sigma_maj[i]);
            }
            EXPECT_FALSE(it.Next().has_value());
        }
    }
}

TEST(Medium, GridMajorantSegmentsBoundEveryMidpoint) {
    SceneParameters params;
    params.Add("integer", "nx").AddInt(5);
    params.Add("integer", "ny").AddInt(4);
    params.Add("integer", "nz").AddInt(3);
    params.Floats("point3", "p0", {-1, -1, -1});
    params.Floats("point3", "p1", {1, 1, 1});
    auto &density = params.Add("float", "density");
    for (int i = 0; i < 60; ++i)
        density.AddFloat(((i * 17 + 3) % 61) / 64.f);
    pstd::pmr::monotonic_buffer_resource arena;
    Medium grid = Medium::Create("uniformgrid", params.Dict(), Transform(), nullptr,
                                 Allocator(&arena));
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    RNG rng(7);
    ScratchBuffer scratch;
    for (int i = 0; i < 100; ++i) {
        Float x = 1 + rng.Uniform<Float>(), y = 1 + rng.Uniform<Float>();
        Ray ray({-2, -2, -2}, Normalize(Vector3f(x, y, 1.5f)));
        auto it = grid.SampleRay(ray, 10, lambda, scratch);
        int count = 0;
        Float end = 0;
        while (auto seg = it.Next()) {
            if (count > 0)
                EXPECT_EQ(end, seg->tMin);
            EXPECT_GE(seg->tMax, seg->tMin);
            auto point = grid.SamplePoint(ray((seg->tMin + seg->tMax) / 2), lambda);
            for (int j = 0; j < NSpectrumSamples; ++j)
                EXPECT_LE(point.sigma_a[j] + point.sigma_s[j], seg->sigma_maj[j] + 1e-5f);
            end = seg->tMax;
            ASSERT_LT(++count, 64);
        }
        EXPECT_GT(count, 0);
        scratch.Reset();
    }
    auto miss = grid.SampleRay(Ray({5, 5, 5}, {1, 0, 0}), 10, lambda, scratch);
    EXPECT_FALSE(miss.Next().has_value());
}

TEST(Medium, ThermalGridEmissionAndColorInterpolation) {
    pstd::pmr::monotonic_buffer_resource arena;
    SceneParameters params;
    params.Add("integer", "nx").AddInt(2);
    params.Floats("float", "density", {1, 1});
    params.Floats("float", "temperature", {250, 1250});
    params.Floats("float", "temperatureoffset", {250});
    params.Floats("float", "temperaturescale", {3});
    params.Floats("float", "Lescale", {1, 2});
    auto grid = Medium::Create("uniformgrid", params.Dict(), Transform(), nullptr,
                               Allocator(&arena));
    ASSERT_TRUE(grid.IsEmissive());
    auto lambda = SampledWavelengths::SampleUniform(0, 400, 800);
    auto cold = grid.SamplePoint({.25f, .5f, .5f}, lambda);
    auto warm = grid.SamplePoint({.5f, .5f, .5f}, lambda);
    auto hot = grid.SamplePoint({.75f, .5f, .5f}, lambda);
    EXPECT_FALSE(bool(cold.Le));
    EXPECT_EQ(1.5f * BlackbodySpectrum(1500).Sample(lambda), warm.Le);
    EXPECT_EQ(2 * BlackbodySpectrum(3000).Sample(lambda), hot.Le);

    SceneParameters rgb;
    rgb.Add("integer", "nx").AddInt(2);
    rgb.Floats("rgb", "sigma_a", {1, 0, 0, 0, 0, 1});
    rgb.Floats("rgb", "sigma_s", {.25f, .25f, .25f, .75f, .75f, .75f});
    rgb.Floats("rgb", "Le", {0, 0, 0, 1, 1, 1});
    rgb.Floats("float", "Lescale", {2});
    auto colored = Medium::Create("rgbgrid", rgb.Dict(), Transform(), nullptr,
                                  Allocator(&arena));
    ASSERT_TRUE(colored.Is<RGBGridMedium>());
    ASSERT_TRUE(colored.IsEmissive());
    auto mid = colored.SamplePoint({.5f, .5f, .5f}, lambda);
    auto red = RGBUnboundedSpectrum(*RGBColorSpace::sRGB, RGB(1, 0, 0)).Sample(lambda);
    auto blue = RGBUnboundedSpectrum(*RGBColorSpace::sRGB, RGB(0, 0, 1)).Sample(lambda);
    auto white = RGBIlluminantSpectrum(*RGBColorSpace::sRGB, RGB(1, 1, 1)).Sample(lambda);
    EXPECT_EQ((red + blue) / 2, mid.sigma_a);
    EXPECT_EQ(white, mid.Le);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_NEAR(.5f, mid.sigma_s[i], 1e-6);
}

TEST(Majorant, InfiniteDistanceWithTransparentFirstWavelength) {
    SceneParameters params;
    params.Floats("spectrum", "sigma_a", {400, 0, 500, 1e-10f, 600, 1e-5f, 700, 1});
    params.Floats("spectrum", "sigma_s", {400, 0, 800, 0});
    pstd::pmr::monotonic_buffer_resource arena;
    Medium m = Medium::Create("homogeneous", params.Dict(), Transform(), nullptr,
                              Allocator(&arena));
    auto lambda = SampledWavelengths::SampleUniform(0, 400, 800);
    Ray ray({0, 0, 0}, {1, 0, 0}, 0, m);
    RNG rng(42), initial = rng;
    auto tr = SampleT_maj(ray, Infinity, .5f, rng, lambda,
                          [](Point3f, MediumProperties, SampledSpectrum, SampledSpectrum) {
                              ADD_FAILURE() << "Zero extinction cannot cause a collision";
                              return false;
                          });
    EXPECT_EQ(0, rng - initial);
    EXPECT_EQ(1, tr[0]);
    for (int i = 1; i < NSpectrumSamples; ++i)
        EXPECT_EQ(0, tr[i]);
}

TEST(Medium, RatioTrackingAgainstIntegratedExtinction) {
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    Transform xf = Translate({.1f, .2f, .3f}) * RotateY(30);
    Bounds3f bounds({-1, -1, -1}, {1, 1, 1});
    for (std::string type : {"homogeneous", "uniformgrid", "rgbgrid", "cloud"}) {
        SceneParameters params;
        if (type != "homogeneous") {
            params.Floats("point3", "p0", {-1, -1, -1});
            params.Floats("point3", "p1", {1, 1, 1});
        }
        if (type == "homogeneous") {
            params.Floats("rgb", "sigma_a", {.2f, .2f, .2f});
            params.Floats("rgb", "sigma_s", {.5f, .5f, .5f});
        } else if (type == "uniformgrid") {
            params.Floats("float", "density", {.1f, .9f, .4f, .3f, .7f, .2f, 1, .5f});
            for (const char *axis : {"nx", "ny", "nz"})
                params.Add("integer", axis).AddInt(2);
        } else if (type == "rgbgrid") {
            params.Floats("rgb", "sigma_a", {.1f, .2f, .3f, .5f, .5f, .5f});
            params.Floats("rgb", "sigma_s", {1, .5f, .2f, .1f, .1f, .1f});
            params.Add("integer", "nx").AddInt(2);
        } else
            params.Floats("float", "density", {2});
        pstd::pmr::monotonic_buffer_resource arena;
        Medium medium = Medium::Create(type, params.Dict(), xf, nullptr, Allocator(&arena));
        Point3f start(-2, .2f, .4f), end(2, .4f, .1f);
        Ray ray(start, end - start, 0, medium);

        // Midpoint quadrature uses only point samples and physical distance.
        constexpr int steps = 16384;
        double tau = 0;
        for (int i = 0; i < steps; ++i) {
            Point3f p = ray((i + .5f) / steps);
            if (type != "homogeneous" && !Inside(xf.ApplyInverse(p), bounds))
                continue;
            auto props = medium.SamplePoint(p, lambda);
            tau += props.sigma_a[0] + props.sigma_s[0];
        }
        double expected = std::exp(-tau * Length(ray.d) / steps);
        EXPECT_LT(expected, .95);
        // Condition on the first flight with a stratified CDF, then keep
        // the product of the null-scattering probabilities along the ray.
        constexpr int samples = 32768;
        RNG rng(1234);
        double sum = 0;
        Float maxExcess = 0;
        for (int i = 0; i < samples; ++i) {
            Float tr = 1;
            SampleT_maj(ray, 1, (i + .5f) / samples, rng, lambda,
                        [&](Point3f, MediumProperties mp, SampledSpectrum maj,
                            SampledSpectrum) {
                            Float sigmaN = maj[0] - mp.sigma_a[0] - mp.sigma_s[0];
                            maxExcess = std::max(maxExcess, -sigmaN);
                            tr *= std::max<Float>(0, sigmaN) / maj[0];
                            return tr > 0;
                        });
            sum += tr;
        }
        EXPECT_LE(maxExcess, 1e-5f) << type;
        EXPECT_NEAR(expected, sum / samples, .01) << type;
    }
}

TEST(Majorant, DiagnosticsTrackSegmentAndVoxelState) {
    HomogeneousMajorantIterator homogeneous(.25f, 2.5f, SampledSpectrum(.75f));
    RayMajorantIterator iter = &homogeneous;
    std::string initial = iter.ToString();
    EXPECT_NE(initial.find("HomogeneousMajorantIterator"), std::string::npos);
    EXPECT_NE(initial.find("tMin: 0.25 tMax: 2.5"), std::string::npos);
    EXPECT_NE(initial.find("sigma_maj: [ 0.75"), std::string::npos);
    EXPECT_NE(initial.find("called: false"), std::string::npos);
    auto segment = iter.Next();
    ASSERT_TRUE(segment.has_value());
    EXPECT_EQ(segment->sigma_maj[0], .75f);
    EXPECT_NE(iter.ToString().find("called: true"), std::string::npos);
    EXPECT_FALSE(iter.Next().has_value());

    MajorantGrid grid(Bounds3f({0, 0, 0}, {1, 1, 1}), {2, 1, 1}, {});
    grid.Set(0, 0, 0, 2);
    grid.Set(1, 0, 0, 3);
    Ray ray({.75f, .25f, .25f}, {-1, .125f, .125f});
    DDAMajorantIterator dda(ray, 0, .75f, &grid, SampledSpectrum(.5f));
    RayMajorantIterator cells = &dda;
    std::string description = cells.ToString();
    EXPECT_NE(description.find("step: [ -1 1 1 ]"), std::string::npos);
    EXPECT_NE(description.find("voxel: [ 1 0 0 ]"), std::string::npos);
    auto first = cells.Next();
    ASSERT_TRUE(first.has_value());
    EXPECT_EQ(first->tMax, .25f);
    EXPECT_EQ(first->sigma_maj[0], 1.5f);
    EXPECT_NE(cells.ToString().find("voxel: [ 0 0 0 ]"), std::string::npos);
    auto next = cells.Next();
    ASSERT_TRUE(next.has_value());
    EXPECT_EQ(next->tMin, first->tMax);
    EXPECT_EQ(next->sigma_maj[0], 1);
}

TEST(Medium, DiagnosticsIdentifyBoundaryAndPhase) {
    ConstantSpectrum absorption(.25f), scattering(.75f), zero(0);
    HomogeneousMedium fog(&absorption, &scattering, 2, &zero, 0, -.375f, {});
    MediumInterface boundary(&fog, nullptr);
    std::string description = boundary.ToString();
    EXPECT_NE(description.find("inside: [ Homogeneous medium"), std::string::npos);
    EXPECT_NE(description.find("outside: (nullptr)"), std::string::npos);
    auto mp = boundary.inside.SamplePoint({}, SampledWavelengths::SampleVisible(.5f));
    EXPECT_EQ(mp.sigma_a[0], .5f);
    EXPECT_EQ(mp.sigma_s[0], 1.5f);
    EXPECT_NE(mp.phase.ToString().find("HGPhaseFunction g: -0.375"), std::string::npos);
    EXPECT_NE(description.find(mp.phase.ToString()), std::string::npos);
}
