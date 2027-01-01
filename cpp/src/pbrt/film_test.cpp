// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/memory.h>
#include <pbrt/testparams.h>
#include <pbrt/cameras.h>
#include <pbrt/film.h>
#include <pbrt/filters.h>
#include <pbrt/paramdict.h>
#include <pbrt/pbrt.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/image.h>
#include <pbrt/util/spectrum.h>

using namespace pbrt;

TEST(Camera, SecondaryRayDifferentials) {
    struct TestCamera : CameraBase {
        TestCamera(Vector3f dx, Vector3f dy) {
            minPosDifferentialX = minPosDifferentialY = Vector3f(0, 0, 0);
            minDirDifferentialX = dx;
            minDirDifferentialY = dy;
        }
    };
    Vector3f dx(0.0002f, 0, 0), dy(0, -0.0002f, 0);
    TestCamera camera(dx, dy);
    Normal3f n(0, 1, 0);
    for (Point3f p : {Point3f(-210.625f, -157, -305), Point3f(363, -157, -224)}) {
        // The rotated point can have small nonzero x and y components.
        // Keep them when subtracting the two tangent-plane intersections.
        Transform down = RotateFromTo(Normalize(Vector3f(p)), Vector3f(0, 0, 1));
        Normal3f nd = down(n);
        Point3f pd = down(p);
        auto expected = [&](Vector3f diff) {
            Ray ray(Point3f(0, 0, 0), Vector3f(0, 0, 1) + diff);
            Float t = nd.z * pd.z / Dot(nd, ray.d);
            return 0.5f * down.ApplyInverse(ray(t) - pd);
        };
        Vector3f x, y;
        camera.Approximate_dp_dxy_Scaled(p, n, 0, 0.5f, &x, &y);
        EXPECT_EQ(x, expected(dx));
        EXPECT_EQ(y, expected(dy));
    }
}

// Radiance arriving at a SpectralFilm pixel may be provided via AddSample()
// (camera paths), AddSplat() (light paths, as in the LightPathIntegrator),
// or a mix of the two (BDPT). Check that the final RGB and spectral bucket
// values are the same regardless of how the radiance is split between them.
// (https://github.com/mmp/pbrt-v4/issues/558)
TEST(SpectralFilm, SplatMatchesSample) {
    const Float lambdaMin = 400, lambdaMax = 700;
    // Radiance that varies linearly with wavelength, so that its average
    // over a bucket is its value at the bucket's center.
    auto Lfunc = [&](Float lambda) {
        return 1 + (lambda - lambdaMin) / (lambdaMax - lambdaMin);
    };

    BoxFilter boxFilter(Vector2f(0.5, 0.5));
    Point2i resolution(1, 1);
    FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), &boxFilter,
                          1., PixelSensor::CreateDefault(), "test.exr");

    // Returns the final image for a single-pixel film where
    // |sampleFraction| of the radiance is provided via AddSample() and the
    // rest via AddSplat().
    auto render = [&](int nBuckets, Float sampleFraction) {
        SpectralFilm film(fp, lambdaMin, lambdaMax, nBuckets, RGBColorSpace::sRGB,
                          Infinity, false /* writeFP16 */);

        // Stratify the wavelength samples so that every bucket receives the
        // same number of them, evenly spaced over the bucket. Both estimates
        // are then exact (up to floating-point error) for the linear Lfunc.
        int nSamples = 64 * nBuckets * NSpectrumSamples;
        for (int i = 0; i < nSamples; ++i) {
            SampledWavelengths lambda = film.SampleWavelengths((i + 0.5f) / nSamples);
            SampledSpectrum L;
            for (int j = 0; j < NSpectrumSamples; ++j)
                L[j] = Lfunc(lambda[j]);

            if (sampleFraction > 0)
                film.AddSample(Point2i(0, 0), sampleFraction * L, lambda, nullptr, 1);
            if (sampleFraction < 1)
                film.AddSplat(Point2f(0.5, 0.5), (1 - sampleFraction) * L, lambda);
        }

        ImageMetadata metadata;
        return film.GetImage(&metadata, 1.f / nSamples);
    };

    for (int nBuckets : {1, 15, 30, 64}) {
        Image ref = render(nBuckets, 1);

        for (Float sampleFraction : {1.f, 0.5f, 0.f}) {
            Image image = render(nBuckets, sampleFraction);
            ASSERT_EQ(3 + nBuckets, image.NChannels());

            // RGB should match the AddSample()-only film.
            for (int c = 0; c < 3; ++c) {
                Float v = image.GetChannel(Point2i(0, 0), c);
                Float vRef = ref.GetChannel(Point2i(0, 0), c);
                EXPECT_NEAR(vRef, v, 1e-3f * vRef)
                    << "nBuckets " << nBuckets << ", sampleFraction " << sampleFraction
                    << ", RGB channel " << c;
            }

            // Spectral buckets store the bucket's average radiance, scaled
            // by CIE_Y_integral (see SpectralFilm::AddSample()).
            for (int b = 0; b < nBuckets; ++b) {
                Float lambdaCenter = Lerp((b + 0.5f) / nBuckets, lambdaMin, lambdaMax);
                Float expected = CIE_Y_integral * Lfunc(lambdaCenter);
                Float v = image.GetChannel(Point2i(0, 0), 3 + b);
                EXPECT_NEAR(expected, v, 1e-3f * expected)
                    << "nBuckets " << nBuckets << ", sampleFraction " << sampleFraction
                    << ", bucket " << b;
            }
        }
    }
}

// In a one-bucket film the surviving wavelength estimates the whole bucket.
// Inactive values must not affect clamping of that wavelength.
TEST(SpectralFilm, TerminatedSplatClamping) {
    BoxFilter filter;
    Point2i res(3, 1);
    FilmBaseParameters fp(res, Bounds2i(Point2i(0, 0), res), &filter, 35,
                          PixelSensor::CreateDefault(), "test.exr");
    SpectralFilm film(fp, 400, 700, 1, RGBColorSpace::sRGB, 4, false);
    auto lambda = film.SampleWavelengths(0.125f);

    // Before termination the largest secondary value halves every component.
    SampledSpectrum full(8);
    full[0] = 2;
    film.AddSplat(Point2f(0.5f, 0.5f), full, lambda);

    lambda.TerminateSecondary();
    for (int i = 0; i < 2; ++i) {
        SampledSpectrum L(1024);
        L[0] = i == 0 ? 2 : 8;
        film.AddSplat(Point2f(i + 1.5f, 0.5f), L, lambda);
    }

    ImageMetadata metadata;
    Image image = film.GetImage(&metadata);
    ASSERT_EQ(image.NChannels(), 4);
    Float radiance[] = {4 - Float(3) / NSpectrumSamples, 2, 4};
    for (int i = 0; i < 3; ++i) {
        Float expected = radiance[i] * CIE_Y_integral;
        EXPECT_NEAR(image.GetChannel(Point2i(i, 0), 3), expected, 1e-6f * expected);
    }
}

// When a path's secondary wavelengths have been terminated (e.g., due to
// dispersion), only lambda[0] carries a valid radiance estimate. Check that
// SpectralFilm ignores the radiance values at the terminated wavelengths,
// including when clamping, and that it weights lambda[0]'s value correctly
// relative to non-terminated samples in the spectral bucket averages.
// (https://github.com/mmp/pbrt-v4/pull/550)
TEST(SpectralFilm, TerminatedSecondaryWavelengths) {
    const Float lambdaMin = 400, lambdaMax = 700;
    // Radiance for samples with and without terminated secondary
    // wavelengths, respectively. Both are linear in wavelength, so that
    // their averages over a bucket are their values at the bucket's center.
    auto t = [&](Float lambda) { return (lambda - lambdaMin) / (lambdaMax - lambdaMin); };
    auto LTerminated = [&](Float lambda) { return 2 + 2 * t(lambda); };
    auto LFull = [&](Float lambda) { return 1 - 0.5f * t(lambda); };
    // Radiance at terminated wavelengths; it should have no effect.
    const Float LIgnored = 1000;

    BoxFilter boxFilter(Vector2f(0.5, 0.5));
    Point2i resolution(1, 1);
    FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), &boxFilter,
                          1., PixelSensor::CreateDefault(), "test.exr");

    // A finite maxComponentValue that is larger than all of the valid
    // radiance values should not cause any clamping.
    for (Float maxComponentValue : {Float(Infinity), Float(100)}) {
        for (int nBuckets : {1, 15, 30, 64}) {
            SpectralFilm film(fp, lambdaMin, lambdaMax, nBuckets, RGBColorSpace::sRGB,
                              maxComponentValue, false /* writeFP16 */);

            // Provide pairs of samples, one with terminated secondary
            // wavelengths and one without, so that the pixel's radiance is
            // the average of LTerminated and LFull. As in the
            // SplatMatchesSample test, stratify the wavelengths so that each
            // bucket's estimate is exact for linear radiance functions.
            int nSamples = 64 * nBuckets * NSpectrumSamples;
            for (int i = 0; i < nSamples; ++i) {
                SampledWavelengths lambda = film.SampleWavelengths((i + 0.5f) / nSamples);
                SampledSpectrum L;
                for (int j = 0; j < NSpectrumSamples; ++j)
                    L[j] = LFull(lambda[j]);
                film.AddSample(Point2i(0, 0), L, lambda, nullptr, 1);

                lambda.TerminateSecondary();
                L = SampledSpectrum(LIgnored);
                L[0] = LTerminated(lambda[0]);
                film.AddSample(Point2i(0, 0), L, lambda, nullptr, 1);
            }

            ImageMetadata metadata;
            Image image = film.GetImage(&metadata);
            ASSERT_EQ(3 + nBuckets, image.NChannels());

            for (int b = 0; b < nBuckets; ++b) {
                Float lambdaCenter = Lerp((b + 0.5f) / nBuckets, lambdaMin, lambdaMax);
                Float expected = CIE_Y_integral *
                                 (LTerminated(lambdaCenter) + LFull(lambdaCenter)) / 2;
                Float v = image.GetChannel(Point2i(0, 0), 3 + b);
                EXPECT_NEAR(expected, v, 1e-3f * expected)
                    << "nBuckets " << nBuckets << ", maxComponentValue "
                    << maxComponentValue << ", bucket " << b;
            }
        }
    }
}

TEST(PixelSensor, NamedSensorMonotonicAllocator) {
    ParsedParameter sensorParam(FileLoc{});
    sensorParam.type = "string";
    sensorParam.name = "sensor";
    sensorParam.AddString("nikon_d850");
    ParsedParameterVector vec;
    vec.push_back(&sensorParam);
    ParameterDictionary params(vec, RGBColorSpace::sRGB);

    PixelSensor *refSensor =
        PixelSensor::Create(params, RGBColorSpace::sRGB, 1.f, nullptr, Allocator());
    ASSERT_NE(refSensor, nullptr);

    pstd::pmr::monotonic_buffer_resource mb;
    Allocator alloc(&mb);
    // Offset the monotonic buffer before allocating over-aligned PixelSensor.
    (void)alloc.allocate_bytes(8, 8);
    PixelSensor *mbSensor =
        PixelSensor::Create(params, RGBColorSpace::sRGB, 1.f, nullptr, alloc);
    ASSERT_NE(mbSensor, nullptr);
    EXPECT_EQ(0u, reinterpret_cast<uintptr_t>(mbSensor) % alignof(PixelSensor));

    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j)
            EXPECT_NEAR(refSensor->XYZFromSensorRGB[i][j],
                        mbSensor->XYZFromSensorRGB[i][j], 1e-5f);

    SampledWavelengths lambda = SampledWavelengths::SampleVisible(0.37f);
    SampledSpectrum L(1.f);
    RGB rgbRef = refSensor->ToSensorRGB(L, lambda);
    RGB rgbMb = mbSensor->ToSensorRGB(L, lambda);
    EXPECT_NEAR(rgbRef.r, rgbMb.r, 1e-5f);
    EXPECT_NEAR(rgbRef.g, rgbMb.g, 1e-5f);
    EXPECT_NEAR(rgbRef.b, rgbMb.b, 1e-5f);
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(PixelSensor, ToSensorRGBExactBits) {
    auto fb = [](float f) {
        uint32_t h;
        std::memcpy(&h, &f, sizeof(h));
        return h;
    };
    PixelSensor *ps = PixelSensor::CreateDefault();
    SampledWavelengths swl = SampledWavelengths::SampleVisible(0.37f);
    float Lv[4] = {0.13f, 0.71f, 1.37f, 0.43f};
    SampledSpectrum L(pstd::span<const float>(Lv, 4));
    RGB sr = ps->ToSensorRGB(L, swl);
    EXPECT_EQ(fb(sr.r), 0x4297cfd3u);
    EXPECT_EQ(fb(sr.g), 0x4260b5a3u);
    EXPECT_EQ(fb(sr.b), 0x42902eb0u);
}
#endif

TEST(RGBFilm, PFMKeepsUnclampedFloatChannels) {
    BoxFilter filter;
    Point2i p(0, 0), q(1, 0), res(2, 1);
    FilmBaseParameters fp(res, Bounds2i(p, res), &filter, 35, PixelSensor::CreateDefault(),
                          "frame.PfM");
    for (bool saveFP16 : {false, true}) {
        RGBFilm film(fp, RGBColorSpace::sRGB, Infinity, saveFP16);
        auto lambda = film.SampleWavelengths(0.5f);
        film.AddSample(p, SampledSpectrum(0.12345f), lambda, nullptr, 1);
        film.AddSample(q, SampledSpectrum(1e6f), lambda, nullptr, 1);

        ImageMetadata metadata;
        Image image = film.GetImage(&metadata);
        EXPECT_EQ(image.Format(), PixelFormat::Float);
        EXPECT_GT(film.GetPixelRGB(q).g, 65504);
        for (Point2i pixel : {p, q}) {
            RGB rgb = film.GetPixelRGB(pixel);
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(image.GetChannel(pixel, c), float(rgb[c]));
        }

        // BDPT debug images inherit the requested precision, even from a PFM film.
        for (const char *name : {"debug.exr", "preview.png", "preview.qoi"}) {
            auto matching = RGBFilm::CreateMatching(&film, name);
            EXPECT_EQ(matching->GetImage(&metadata).Format(),
                      saveFP16 ? PixelFormat::Half : PixelFormat::Float);
        }
    }
}

TEST(RGBFilm, WeightedSamplesAndFilteredSplatsAtCropEdge) {
    Point2i res(8, 6), p(3, 2), q(4, 2);
    Bounds2i crop(p, Point2i(6, 4));
    TriangleFilter filter(Vector2f(2, 1));
    FilmBaseParameters fp(res, crop, &filter, 35, PixelSensor::CreateDefault(),
                          "test.exr");
    RGBFilm film(fp, RGBColorSpace::sRGB, Infinity, false);
    auto lambda = film.SampleWavelengths(0.5f);
    RGB unit = film.ToOutputRGB(SampledSpectrum(1), lambda);

    film.AddSample(p, SampledSpectrum(1), lambda, nullptr, 1);
    film.AddSample(p, SampledSpectrum(3), lambda, nullptr, 3);
    // The splat is outside the crop, but its tent reaches p and q with
    // weights 15/16 and 3/16. Its integral is 4 even at the crop edge.
    film.AddSplat(Point2f(2.75f, 2.25f), SampledSpectrum(8), lambda);
    auto check = [&](Point2i pixel, Float scale, Float radiance) {
        RGB rgb = film.GetPixelRGB(pixel, scale);
        for (int c = 0; c < 3; ++c)
            EXPECT_NEAR(rgb[c], radiance * unit[c],
                        1e-5f * std::max<Float>(1, std::abs(unit[c])));
    };
    check(p, 0, 2.5f);
    check(p, 0.5f, 2.5f + 15.f / 16);
    check(q, 0.5f, 3.f / 16);
    check(Point2i(5, 2), 0.5f, 0);
    check(Point2i(3, 3), 0.5f, 0);
    film.ResetPixel(p);
    check(p, 1, 0);
    check(q, 1, 3.f / 8);

    ImageMetadata metadata;
    Image image = film.GetImage(&metadata, 0.5f);
    ASSERT_TRUE(metadata.pixelBounds.has_value());
    ASSERT_TRUE(metadata.fullResolution.has_value());
    EXPECT_EQ(*metadata.pixelBounds, crop);
    EXPECT_EQ(*metadata.fullResolution, res);
    EXPECT_EQ(image.Resolution(), Point2i(3, 2));
    for (int c = 0; c < 3; ++c)
        EXPECT_NEAR(image.GetChannel(Point2i(1, 0), c), 3.f / 16 * unit[c],
                    1e-5f * std::max<Float>(1, std::abs(unit[c])));
}

TEST(GBufferFilm, MovingSurfaceAndBackgroundWeights) {
    BoxFilter filter;
    Point2i p(0, 0), res(1, 1);
    FilmBaseParameters fp(res, Bounds2i(p, res), &filter, 35,
                          PixelSensor::CreateDefault(), "test.exr");
    Transform rotation = RotateY(90);
    AnimatedTransform motion(rotation, 0, Translate(Vector3f(4, -4, 8)) * rotation, 1);
    VisibleSurface a;
    a.set = true;
    a.albedo = SampledSpectrum(0.5f);
    a.time = 0.25f;
    a.p = Point3f(2, 4, 6);
    a.n = Normal3f(1, 0, 0);
    a.ns = Normal3f(0, 1, 0);
    a.dpdx = Vector3f(1, 2, 3);
    a.dpdy = Vector3f(-2, 4, 6);
    a.uv = Point2f(0, 1);
    VisibleSurface b = a;
    b.time = 0.75f;
    b.p = Point3f(6, 8, 10);
    b.n = Normal3f(0, 0, 1);
    b.uv = Point2f(1, 0);
    for (bool inverse : {false, true}) {
        GBufferFilm film(fp, motion, inverse, RGBColorSpace::sRGB, Infinity, false);
        auto lambda = film.SampleWavelengths(0.5f);
        film.AddSample(p, SampledSpectrum(1), lambda, &a, 1);
        film.AddSample(p, SampledSpectrum(1), lambda, &b, 3);
        film.AddSample(p, SampledSpectrum(3), lambda, nullptr, 4);

        // The background contributes to radiance but not surface attributes.
        // The two hits average to (5,7,9) at t=5/8. The transform maps
        // (x,y,z) to (z+4t, y-4t, -x+8t). Normals receive no translation.
        ImageMetadata metadata;
        Image image = film.GetImage(&metadata);
        auto desc =
            image.GetChannelDesc({"P.X", "P.Y", "P.Z", "dzdx", "dzdy", "N.X", "N.Y",
                                  "N.Z", "Ns.X", "Ns.Y", "Ns.Z", "u", "v"});
        ASSERT_TRUE(bool(desc));
        auto values = image.GetChannels(p, desc);
        Point3f pt = inverse ? Point3f(-4, 9.5f, 2.5f) : Point3f(11.5f, 4.5f, 0);
        Float n = (inverse ? -1 : 1) / std::sqrt(Float(10));
        Float expected[] = {pt.x, pt.y, pt.z, 1, 2, 3 * n, 0, -n, 0, 1, 0, 0.75f, 0.25f};
        for (int i = 0; i < 13; ++i)
            EXPECT_NEAR(values[i], expected[i], 1e-5f) << i;
        RGB rgb = film.ToOutputRGB(SampledSpectrum(2), lambda);
        for (int c = 0; c < 3; ++c)
            EXPECT_NEAR(image.GetChannel(p, c), rgb[c],
                        1e-5f * std::max<Float>(1, std::abs(rgb[c])));
    }
}

TEST(Film, FactoryCropAndFilterSupport) {
    BoxFilter filter(Vector2f(1, 2));
    CameraTransform transform{AnimatedTransform(Transform())};
    for (std::string type : {"rgb", "gbuffer", "spectral"}) {
        pstd::pmr::monotonic_buffer_resource arena;
        SceneParameters p;
        p.Add("integer", "xresolution").AddInt(13);
        p.Add("integer", "yresolution").AddInt(9);
        auto &bounds = p.Add("integer", "pixelbounds");
        for (int edge : {1, 11, 0, 7})
            bounds.AddInt(edge);
        // The film crop supersedes pixel bounds, orders the endpoints, clamps
        // to [0,1] and rounds each edge toward the next integer pixel.
        p.Floats("float", "cropwindow", {.75f, .25f, 1.125f, .375f});
        p.Floats("float", "diagonal", {42});
        Film film = Film::Create(type, p.Dict(), 1, transform, &filter, nullptr,
                                 Allocator(&arena));
        EXPECT_EQ(Point2i(13, 9), film.FullResolution());
        EXPECT_EQ(Bounds2i({4, 4}, {10, 9}), film.PixelBounds());
        EXPECT_EQ(Bounds2f({3.5f, 2.5f}, {10.5f, 10.5f}), film.SampleBounds());
        EXPECT_NEAR(.042, film.Diagonal(), 1e-8);
        EXPECT_EQ(type == "gbuffer", film.UsesVisibleSurface());
        EXPECT_EQ(type == "spectral", film.Is<SpectralFilm>());
        EXPECT_EQ(type == "rgb", film.Is<RGBFilm>());
    }
}

TEST(Film, ResetOnlyTheSelectedPixel) {
    BoxFilter filter(Vector2f(.5f, .5f));
    PixelSensor sensor(RGBColorSpace::sRGB, nullptr, 1, {});
    FilmBaseParameters fp({6, 4}, Bounds2i({2, 1}, {4, 2}), &filter, 35, &sensor,
                          "unused.exr");
    RGBFilm rgb(fp, RGBColorSpace::sRGB, Infinity, false);
    GBufferFilm gbuffer(fp, AnimatedTransform(Transform()), false, RGBColorSpace::sRGB,
                        Infinity, false);
    SpectralFilm spectral(fp, 400, 700, 4, RGBColorSpace::sRGB, Infinity, false);
    VisibleSurface surface;
    surface.set = true;
    surface.albedo = SampledSpectrum(.5f);
    surface.p = Point3f(1, 2, 3);
    surface.uv = Point2f(.125f, .75f);
    surface.n = Normal3f(0, 0, 1);
    surface.ns = Normal3f(0, 1, 0);
    surface.dpdx = Vector3f(2, 0, 1);
    surface.dpdy = Vector3f(0, 2, -2);
    for (Film film : {Film(&rgb), Film(&gbuffer), Film(&spectral)}) {
        ImageMetadata metadata;
        auto lambda = film.SampleWavelengths(.125f);
        auto fill = [&](Point2i p) {
            film.AddSample(p, SampledSpectrum(1), lambda, &surface, 1);
            film.AddSample(p, SampledSpectrum(3), lambda, &surface, 2);
            film.AddSplat(Point2f(p) + Vector2f(.5f, .5f), SampledSpectrum(.25f), lambda);
        };
        Point2i p(2, 1), neighbor(3, 1);
        fill(p);
        fill(neighbor);
        Image original = film.GetImage(&metadata);
        ASSERT_EQ(Point2i(2, 1), original.Resolution());
        ASSERT_GT(original.GetChannel({0, 0}, 1), 0);
        if (film.Is<SpectralFilm>()) {
            ASSERT_EQ(7, original.NChannels());
            for (int c = 3; c < 7; ++c)
                EXPECT_NEAR((Float(7) / 3 + .25f) * CIE_Y_integral,
                            original.GetChannel({0, 0}, c), 1e-4);
        }
        if (film.Is<GBufferFilm>()) {
            auto desc = original.GetChannelDesc({"P.Z", "dzdy", "v", "Variance.G"});
            ASSERT_TRUE(bool(desc));
            auto values = original.GetChannels({0, 0}, desc);
            EXPECT_EQ(3, values[0]);
            EXPECT_EQ(2, values[1]);
            EXPECT_EQ(.75f, values[2]);
            EXPECT_GT(values[3], 0);
        }
        film.ResetPixel(p);
        Image cleared = film.GetImage(&metadata);
        for (int c = 0; c < original.NChannels(); ++c) {
            EXPECT_EQ(0, cleared.GetChannel({0, 0}, c));
            EXPECT_EQ(original.GetChannel({1, 0}, c), cleared.GetChannel({1, 0}, c));
        }
        fill(p);
        Image restored = film.GetImage(&metadata);
        for (int c = 0; c < original.NChannels(); ++c)
            EXPECT_EQ(original.GetChannel({0, 0}, c), restored.GetChannel({0, 0}, c));
    }
}

TEST(PixelSensor, PermutedMatchingFunctionsRecoverXYZ) {
    // With equal sensor and output illuminants and unchanged green response,
    // calibration should undo the red/blue permutation of the CIE functions.
    auto space = RGBColorSpace::sRGB;
    PixelSensor permuted(&Spectra::Z(), &Spectra::Y(), &Spectra::X(), space,
                         &space->illuminant, 1, {});
    PixelSensor standard(space, nullptr, 1, {});
    for (int i = 0; i < 3; ++i)
        for (int j = 0; j < 3; ++j)
            EXPECT_NEAR(i + j == 2 ? 1 : 0, permuted.XYZFromSensorRGB[i][j], 1e-4);
    for (Float u : {.125f, .375f, .75f}) {
        auto lambda = SampledWavelengths::SampleVisible(u);
        auto L = space->illuminant.Sample(lambda);
        RGB expected = standard.ToSensorRGB(L, lambda);
        RGB measured = permuted.ToSensorRGB(L, lambda);
        for (int c = 0; c < 3; ++c)
            EXPECT_EQ(expected[c], measured[2 - c]);
    }
}

TEST(PixelSensor, WhiteBalanceAndExposure) {
    auto space = RGBColorSpace::sRGB;
    pstd::pmr::monotonic_buffer_resource arena;
    Allocator alloc(&arena);
    SceneParameters p;
    p.Floats("float", "iso", {400});
    p.Floats("float", "whitebalance", {5000});
    auto sensor = PixelSensor::Create(p.Dict(), space, .5f, nullptr, alloc);
    auto reference = PixelSensor::CreateDefault(alloc);
    auto lambda = SampledWavelengths::SampleVisible(.25f);
    auto L = space->illuminant.Sample(lambda);
    EXPECT_EQ(2 * reference->ToSensorRGB(L, lambda), sensor->ToSensorRGB(L, lambda));
    auto daylight = Spectra::D(5000, alloc);
    auto source = XYZ::FromxyY(SpectrumToXYZ(&daylight).xy());
    auto target = XYZ::FromxyY(space->w);
    auto corrected = sensor->XYZFromSensorRGB * source;
    for (int c = 0; c < 3; ++c)
        EXPECT_NEAR(target[c], corrected[c], 2e-6);
}
