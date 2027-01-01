// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/filters.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/paramdict.h>
#include <pbrt/options.h>
#include <pbrt/pbrt.h>

#include <pbrt/bssrdf.h>
#include <pbrt/samplers.h>
#include <pbrt/wavefront/integrator.h>
#include <pbrt/util/scattering.h>

#include <set>

using namespace pbrt;

TEST(Sampler, FixedRayMediumSamples) {
    // With pixel jitter disabled the same point and direction recur at
    // every sample. The free-flight distribution must still converge.
    Ray ray(Point3f(0, 0, 0), Vector3f(0, 0, 1));
    auto draw = [&](Point2i pixel, int index, int depth, int seed) {
        RNG rng = WavefrontMediumRNG(ray, 4, pixel, index, depth, seed);
        return rng.Uniform<Float>();
    };
    Point2i p(0, 0);
    Float first = draw(p, 0, 0, 11);
    EXPECT_EQ(first, draw(p, 0, 0, 11));
    EXPECT_NE(first, draw(Point2i(1, 0), 0, 0, 11));
    EXPECT_NE(first, draw(p, 0, 1, 11));
    EXPECT_NE(first, draw(p, 0, 0, 12));
    int transmitted = 0;
    constexpr int count = 16384;
    for (int i = 0; i < count; ++i)
        transmitted += draw(p, i, 0, 11) >= 1 - std::exp(Float(-1));
    EXPECT_NEAR(Float(transmitted) / count, std::exp(Float(-1)), Float(.02));
}

TEST(Sampler, FixedRayShadowSamples) {
    Ray ray(Point3f(0, 0, 4), Vector3f(3, 0, -4));
    Point2i p(-17, 9);
    auto draw = [&](Point2i pixel, int index, int depth, int seed) {
        RNG rng = WavefrontShadowRNG(ray, pixel, index, depth, seed);
        return rng.Uniform<Float>();
    };
    Float first = draw(p, 117, 3, -7);
    EXPECT_EQ(first, draw(p, 117, 3, -7));
    EXPECT_NE(first, draw(Point2i(17, 9), 117, 3, -7));
    EXPECT_NE(first, draw(p, 118, 3, -7));
    EXPECT_NE(first, draw(p, 117, 4, -7));
    EXPECT_NE(first, draw(p, 117, 3, 7));
    RNG camera = WavefrontMediumRNG(ray, 1, p, 117, 3, -7);
    EXPECT_NE(first, camera.Uniform<Float>());
    int transmitted = 0;
    constexpr int count = 16384;
    for (int i = 0; i < count; ++i)
        transmitted += draw(p, i, 3, -7) >= 1 - std::exp(Float(-1));
    EXPECT_NEAR(Float(transmitted) / count, std::exp(Float(-1)), Float(.02));
}

TEST(Sampler, RNGDimensionRestart) {
    const Point2i pixel(13, 9);
    constexpr int seed = 37;
    for (int index : {0, 1, 11}) {
        // Starting at dimension zero must retain the original sample stride.
        IndependentSampler independent(16, seed);
        independent.StartPixelSample(pixel, index, 0);
        RNG rng(Hash(pixel, seed));
        rng.Advance(int64_t(index) * 65536);
        EXPECT_EQ(independent.Get1D(), rng.Uniform<Float>());

        auto check = [&](auto sampler) {
            // Wavefront starts transport at 6 and advances by 7 or 10 per bounce.
            for (int dim : {1, 5, 6, 13, 16, 20, 26}) {
                sampler.StartPixelSample(pixel, index, 0);
                for (int i = 0; i < dim; ++i)
                    (void)sampler.Get1D();
                Float uc = sampler.Get1D();
                Point2f u = sampler.Get2D();
                sampler.StartPixelSample(pixel, index, dim);
                EXPECT_EQ(sampler.Get1D(), uc);
                EXPECT_EQ(sampler.Get2D(), u);
            }
        };
        check(independent);
        check(StratifiedSampler(4, 4, true, seed));
        check(StratifiedSampler(4, 4, false, seed));
    }
}

// Make sure all samplers give the same sample values if we go back to the
// same pixel / sample index.
TEST(Sampler, ConsistentValues) {
    constexpr int rootSpp = 4;
    constexpr int spp = rootSpp * rootSpp;
    Point2i resolution(100, 101);

    std::vector<Sampler> samplers;
    samplers.push_back(new HaltonSampler(spp, resolution));
    samplers.push_back(new IndependentSampler(spp));
    samplers.push_back(new PaddedSobolSampler(spp, RandomizeStrategy::None));
    samplers.push_back(new PaddedSobolSampler(spp, RandomizeStrategy::PermuteDigits));
    samplers.push_back(new PaddedSobolSampler(spp, RandomizeStrategy::FastOwen));
    samplers.push_back(new PaddedSobolSampler(spp, RandomizeStrategy::Owen));
    samplers.push_back(new ZSobolSampler(spp, resolution, RandomizeStrategy::None));
    samplers.push_back(
        new ZSobolSampler(spp, resolution, RandomizeStrategy::PermuteDigits));
    samplers.push_back(new ZSobolSampler(spp, resolution, RandomizeStrategy::FastOwen));
    samplers.push_back(new ZSobolSampler(spp, resolution, RandomizeStrategy::Owen));
    samplers.push_back(new PMJ02BNSampler(spp));
    samplers.push_back(new StratifiedSampler(rootSpp, rootSpp, true));
    samplers.push_back(new SobolSampler(spp, resolution, RandomizeStrategy::None));
    samplers.push_back(
        new SobolSampler(spp, resolution, RandomizeStrategy::PermuteDigits));
    samplers.push_back(new SobolSampler(spp, resolution, RandomizeStrategy::Owen));
    samplers.push_back(new SobolSampler(spp, resolution, RandomizeStrategy::FastOwen));

    for (auto &sampler : samplers) {
        std::vector<Float> s1d[spp];
        std::vector<Point2f> s2d[spp];

        for (int s = 0; s < spp; ++s) {
            sampler.StartPixelSample({1, 5}, s);
            for (int i = 0; i < 10; ++i) {
                s2d[s].push_back(sampler.Get2D());
                s1d[s].push_back(sampler.Get1D());
            }
        }

        // Go somewhere else and generate some samples, just to make sure
        // things are shaken up.
        sampler.StartPixelSample({0, 6}, 10);
        sampler.Get2D();
        sampler.Get2D();
        sampler.Get1D();

        // Now go back and generate samples again, but enumerate them in a
        // different order to make sure the sampler is doing the right
        // thing.
        for (int s = spp - 1; s >= 0; --s) {
            sampler.StartPixelSample({1, 5}, s);
            for (int i = 0; i < s2d[s].size(); ++i) {
                EXPECT_EQ(s2d[s][i], sampler.Get2D());
                EXPECT_EQ(s1d[s][i], sampler.Get1D());
            }
        }
    }
}

static void checkElementary(const char *name, std::vector<Point2f> samples,
                            int logSamples) {
    for (int i = 0; i <= logSamples; ++i) {
        // Check one set of elementary intervals: number of intervals
        // in each dimension.
        int nx = 1 << i, ny = 1 << (logSamples - i);

        std::vector<int> count(size_t(1 << logSamples), 0);
        for (const Point2f &s : samples) {
            // Map the sample to an interval
            Float x = nx * s.x, y = ny * s.y;
            EXPECT_GE(x, 0);
            EXPECT_LT(x, nx);
            EXPECT_GE(y, 0);
            EXPECT_LT(y, ny);
            int index = (int)std::floor(y) * nx + (int)std::floor(x);
            EXPECT_GE(index, 0);
            EXPECT_LT(index, count.size());

            // This should be the first time a sample has landed in its
            // interval.
            EXPECT_EQ(0, count[index])
                << "Sampler " << name << " with interval " << nx << " x " << ny;
            ++count[index];
        }
    }
}

static void checkElementarySampler(const char *name, Sampler sampler, int logSamples,
                                   int res = 1) {
    // Get all of the samples for a pixel.
    int spp = sampler.SamplesPerPixel();
    std::vector<Point2f> samples;
    for (Point2i p : Bounds2i(Point2i(0, 0), Point2i(res, res))) {
        samples.clear();
        for (int i = 0; i < spp; ++i) {
            sampler.StartPixelSample(p, i);
            samples.push_back(sampler.GetPixel2D());
        }

        checkElementary(name, samples, logSamples);
    }
}

// TODO: check Halton (where the elementary intervals are (2^i, 3^j)).

TEST(PaddedSobolSampler, ElementaryIntervals) {
    for (auto rand : {RandomizeStrategy::None, RandomizeStrategy::PermuteDigits})
        for (int logSamples = 2; logSamples <= 10; ++logSamples)
            checkElementarySampler("PaddedSobolSampler",
                                   new PaddedSobolSampler(1 << logSamples, rand),
                                   logSamples);
}

TEST(ZSobolSampler, ElementaryIntervals) {
    for (int seed : {0, 1, 5, 6, 10, 15})
        for (auto rand : {RandomizeStrategy::None, RandomizeStrategy::PermuteDigits})
            for (int logSamples = 2; logSamples <= 8; ++logSamples)
                checkElementarySampler(
                    StringPrintf("ZSobolSampler - %s - %d", rand, seed).c_str(),
                    new ZSobolSampler(1 << logSamples, Point2i(10, 10), rand, seed),
                    logSamples, 10);
}

TEST(SobolUnscrambledSampler, ElementaryIntervals) {
    for (int logSamples = 2; logSamples <= 10; ++logSamples)
        checkElementarySampler(
            "Sobol Unscrambled",
            new SobolSampler(1 << logSamples, Point2i(1, 1), RandomizeStrategy::None),
            logSamples);
}

TEST(SobolXORScrambledSampler, ElementaryIntervals) {
    for (int logSamples = 2; logSamples <= 10; ++logSamples)
        checkElementarySampler("Sobol XOR Scrambled",
                               new SobolSampler(1 << logSamples, Point2i(1, 1),
                                                RandomizeStrategy::PermuteDigits),
                               logSamples);
}

TEST(SobolOwenScrambledSampler, ElementaryIntervals) {
    for (int logSamples = 2; logSamples <= 10; ++logSamples)
        checkElementarySampler(
            "Sobol Owen Scrambled",
            new SobolSampler(1 << logSamples, Point2i(1, 1), RandomizeStrategy::Owen),
            logSamples);
}

TEST(PMJ02BNSampler, ElementaryIntervals) {
    for (int logSamples = 2; logSamples <= 10; logSamples += 2)
        checkElementarySampler("PMJ02BNSampler", new PMJ02BNSampler(1 << logSamples),
                               logSamples);
}

TEST(ZSobolSampler, ValidIndices) {
    Point2i res(16, 9);
    for (int logSamples = 0; logSamples <= 10; ++logSamples) {
        int spp = 1 << logSamples;
        ZSobolSampler sampler(spp, res, RandomizeStrategy::PermuteDigits);

        for (int dim = 0; dim < 7; dim += 3) {
            std::set<uint64_t> returnedIndices;
            for (Point2i p : Bounds2i(Point2i(0, 0), res)) {
                uint64_t pow2Base;
                for (int i = 0; i < spp; ++i) {
                    sampler.StartPixelSample(p, i, dim);
                    uint64_t index = sampler.GetSampleIndex();

                    // Make sure no index is repeated across multiple pixels
                    EXPECT_TRUE(returnedIndices.find(index) == returnedIndices.end());
                    returnedIndices.insert(index);

                    // Make sure that all samples for this pixel are within the
                    // same pow2 aligned and sized range of the sample indices.
                    if (i == 0)
                        pow2Base = index / spp;
                    else
                        EXPECT_EQ(index / spp, pow2Base);
                }
            }
        }
    }
}

#ifdef PBRT_SIMD_SOBOL
TEST(Sobol, FastOwen8Exact) {
    for (int seed : {0, 12345, -17}) {
        for (int b = 0; b < NSobolDimensions / 8; ++b) {
            for (int k = -2; k < SobolMatrixSize; ++k) {
                uint64_t index = k == -2 ? 0 : k == -1 ? (1ull << SobolMatrixSize) - 1
                                                        : 1ull << k;
                uint32_t values[8];
                SobolSample8(index, b, seed, values);
                for (int i = 0; i < 8; ++i) {
                    int dim = 8 * b + i;
                    uint32_t v = 0;
                    for (uint64_t a = index; a; a &= a - 1)
                        v ^= SobolMatrices32[dim * SobolMatrixSize + CountTrailingZeros64(a)];
                    EXPECT_EQ(FastOwenScrambler(Hash(dim, seed))(v), values[i]);
                }
            }
        }
    }
}
#endif

TEST(Sobol, DimensionCache) {
    for (int seed : {0, -88}) {
        SobolSampler sampler(64, {128, 128}, RandomizeStrategy::FastOwen, seed);
        for (int sample = 0; sample < 64; ++sample) {
            Point2i pixel(40, 35);
            int dim = 2 + sample % 8;
            sampler.StartPixelSample(pixel, sample, dim);
            int64_t idx = SobolIntervalToIndex(7, sample, pixel);
            auto scalar = [&](int d) {
                return SobolSample(idx, d, FastOwenScrambler(Hash(d, seed)));
            };
            for (int i = 0; i < 710; ++i) {
                if (i % 3 == 0) {
                    if (dim >= NSobolDimensions)
                        dim = 2;
                    EXPECT_EQ(scalar(dim++), sampler.Get1D());
                } else {
                    if (dim + 1 >= NSobolDimensions)
                        dim = 2;
                    Point2f u = sampler.Get2D();
                    EXPECT_EQ(scalar(dim++), u.x);
                    EXPECT_EQ(scalar(dim++), u.y);
                }
            }
        }
    }
}

TEST(MLTSampler, WrapClampsToOneMinusEpsilon) {
    MLTSampler sampler(64, 0, Float(1e-10), Float(0), 2);
    for (int iter = 0; iter < 512; ++iter) {
        sampler.StartIteration();
        sampler.StartStream(0);
        for (int i = 0; i < 8; ++i) {
            Float u = sampler.Get1D();
            EXPECT_FALSE(IsNaN(u) || IsInf(u));
            EXPECT_GE(u, Float(0));
            EXPECT_LE(u, OneMinusEpsilon);
        }
        sampler.Accept();
    }
}

TEST(Sampler, FP64SobolHashAndBSSRDFPrecision) {
    // ISS-79: FP64 preserves full 32-bit Sobol/HashFloat samples and double BSSRDF constants.
    int64_t a = (int64_t(1) << 31) | 1;  // bit-reversed dim 0 = 0x80000001u
    Float s = SobolSample(a, 0, NoRandomizer());
    Float sMax = SobolSample(0xFFFFFFFFLL, 0, NoRandomizer());
    Float eta = Float(1) / Float(1.5);
    Float fm1 = FresnelMoment1(eta);
    Float fm2 = FresnelMoment2(Float(1.5));
    BSSRDFTable tbl(100, 64, Allocator());
    ComputeBeamDiffusionBSSRDF(Float(0), Float(1.5), &tbl);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_DOUBLE_EQ(s, double(0x80000001u) * 0x1p-32);
    EXPECT_NE(s, 0.5);
    EXPECT_DOUBLE_EQ(sMax, double(0xFFFFFFFFu) * 0x1p-32);
    EXPECT_GT(sMax, double(FloatOneMinusEpsilon));
    EXPECT_LE(sMax, DoubleOneMinusEpsilon);
    double e = 1.0 / 1.5, e2 = e * e, e3 = e2 * e, e4 = e3 * e, e5 = e4 * e;
    double fm1Ref = 0.45966 - 1.73965 * e + 3.37668 * e2 - 3.904945 * e3 +
                    2.49277 * e4 - 0.68441 * e5;
    EXPECT_NEAR(fm1, fm1Ref, 1e-14);
    double g = 1.5, g2 = g * g, g3 = g2 * g, g4 = g3 * g, g5 = g4 * g;
    double rg = 1.0 / g, rg2 = rg * rg, rg3 = rg2 * rg;
    double fm2Ref = -547.033 + 45.3087 * rg3 - 218.725 * rg2 + 458.843 * rg +
                    404.557 * g - 189.519 * g2 + 54.9327 * g3 - 9.00603 * g4 +
                    0.63942 * g5;
    EXPECT_NEAR(fm2, fm2Ref, 1e-11);
    EXPECT_DOUBLE_EQ(tbl.radiusSamples[1], 2.5e-3);
    EXPECT_DOUBLE_EQ(tbl.radiusSamples[2], 2.5e-3 * 1.2);
#else
    EXPECT_FLOAT_EQ(s, 0.5f);
    EXPECT_EQ(sMax, FloatOneMinusEpsilon);
    EXPECT_FLOAT_EQ(tbl.radiusSamples[1], 2.5e-3f);
    EXPECT_FLOAT_EQ(tbl.radiusSamples[2], 2.5e-3f * 1.2f);
    EXPECT_GT(fm1, 0.f);
    EXPECT_GT(fm2, 0.f);
#endif
}

TEST(ZSobolSampler, PrefixCacheExactMatch) {
    // Brute-force reference matching original v4 ZSobolSampler::GetSampleIndex().
    auto refIndex = [](uint64_t morton, int nBase4Digits, int log2Spp, int dim) {
        static constexpr uint8_t perms[24][4] = {
            {0, 1, 2, 3}, {0, 1, 3, 2}, {0, 2, 1, 3}, {0, 2, 3, 1}, {0, 3, 2, 1},
            {0, 3, 1, 2}, {1, 0, 2, 3}, {1, 0, 3, 2}, {1, 2, 0, 3}, {1, 2, 3, 0},
            {1, 3, 2, 0}, {1, 3, 0, 2}, {2, 1, 0, 3}, {2, 1, 3, 0}, {2, 0, 1, 3},
            {2, 0, 3, 1}, {2, 3, 0, 1}, {2, 3, 1, 0}, {3, 1, 2, 0}, {3, 1, 0, 2},
            {3, 2, 1, 0}, {3, 2, 0, 1}, {3, 0, 2, 1}, {3, 0, 1, 2},
        };
        uint64_t sampleIndex = 0;
        bool pow2Samples = (log2Spp & 1) != 0;
        int lastDigit = pow2Samples ? 1 : 0;
        uint64_t dimSalt = uint64_t(0x55555555u * uint32_t(dim));
        for (int i = nBase4Digits - 1; i >= lastDigit; --i) {
            int digitShift = 2 * i - lastDigit;
            int digit = int((morton >> digitShift) & 3);
            uint64_t higherDigits = morton >> (digitShift + 2);
            int p = int((MixBits(higherDigits ^ dimSalt) >> 24) % 24);
            digit = perms[p][digit];
            sampleIndex |= uint64_t(digit) << digitShift;
        }
        if (pow2Samples) {
            int digit = int(morton & 1);
            sampleIndex |= uint64_t(digit) ^ (MixBits((morton >> 1) ^ dimSalt) & 1);
        }
        return sampleIndex;
    };

    const int spps[] = {1, 2, 3, 4, 8, 12, 16, 32, 64};
    const int ress[] = {1, 10, 64, 1024};
    for (int res : ress) {
        for (int spp : spps) {
            ZSobolSampler sampler(spp, Point2i(res, res), RandomizeStrategy::FastOwen);
            int log2Spp = Log2Int(spp);
            int rpow = RoundUpPow2(res);
            int nBase4 = Log2Int(rpow) + (log2Spp + 1) / 2;
            const Point2i pixels[] = {{0, 0}, {0, 1}, {res - 1, res - 1}};
            for (Point2i p : pixels) {
                for (int s = 0; s < std::min(spp, 8); ++s) {
                    uint64_t morton = (EncodeMorton2(p.x, p.y) << log2Spp) | uint64_t(s);
                    for (int dim = 0; dim <= 100; ++dim) {
                        sampler.StartPixelSample(p, s, dim);
                        EXPECT_EQ(sampler.GetSampleIndex(),
                                  refIndex(morton, nBase4, log2Spp, dim));
                    }
                }
            }
        }
    }
}

TEST(ZSobolSampler, EffectiveSampleCountAndOverrides) {
    struct RestoreOptions {
        PBRTOptions saved = *Options;
        ~RestoreOptions() { *Options = saved; }
    } restore;
    auto check = [](int sceneSPP, int overrideSPP, bool quick, int expected) {
        ParsedParameter spp(FileLoc{});
        spp.type = "integer";
        spp.name = "pixelsamples";
        spp.AddInt(sceneSPP);
        ParsedParameterVector params;
        params.push_back(&spp);
        ParameterDictionary dict(params, RGBColorSpace::sRGB);
        Options->pixelSamples.reset();
        if (overrideSPP)
            Options->pixelSamples = overrideSPP;
        Options->quickRender = quick;
        Point2i res(17, 9), pixel(12, 5);
        pstd::pmr::monotonic_buffer_resource arena;
        Sampler actual = Sampler::Create("zsobol", dict, res, nullptr, Allocator(&arena));
        ASSERT_TRUE(actual.Is<ZSobolSampler>());
        ASSERT_EQ(expected, actual.SamplesPerPixel());
        // The rounded budget must also determine the Morton and base-4 digits.
        ZSobolSampler reference(expected, res, RandomizeStrategy::FastOwen, Options->seed);
        for (int i = 0; i < expected; ++i) {
            actual.StartPixelSample(pixel, i);
            reference.StartPixelSample(pixel, i, 0);
            EXPECT_EQ(reference.GetPixel2D(), actual.GetPixel2D());
            EXPECT_EQ(reference.Get1D(), actual.Get1D());
            EXPECT_EQ(reference.Get2D(), actual.Get2D());
        }
    };
    check(16, 0, false, 16);
    check(17, 0, false, 16);
    check(33, 0, false, 32);
    check(17, 33, false, 32);
    check(33, 8, false, 8);
    check(33, 0, true, 1);
    check(17, 33, true, 1);
}

TEST(Sampler, FactoryDefaultsAndIndependentClones) {
    pstd::pmr::monotonic_buffer_resource arena;
    for (std::string name : {"halton", "independent", "pmj02bn", "paddedsobol", "sobol",
                             "stratified", "zsobol"}) {
        Sampler sampler = Sampler::Create(name, {}, {64, 32}, nullptr, Allocator(&arena));
        EXPECT_EQ(name == "independent" ? 4 : 16, sampler.SamplesPerPixel()) << name;
        sampler.StartPixelSample({7, 12}, 3);
        Point2f pixel = sampler.GetPixel2D();
        EXPECT_TRUE(pixel.x >= 0 && pixel.x < 1 && pixel.y >= 0 && pixel.y < 1);
        Float time = sampler.Get1D();
        EXPECT_TRUE(time >= 0 && time < 1);
        Sampler clone = sampler.Clone(Allocator(&arena));
        auto pair = sampler.Get2D();
        auto one = sampler.Get1D();
        sampler.StartPixelSample({11, 5}, 1);
        EXPECT_EQ(pair, clone.Get2D()) << name;
        EXPECT_EQ(one, clone.Get1D()) << name;
        clone.StartPixelSample({7, 12}, 3);
        EXPECT_EQ(pixel, clone.GetPixel2D()) << name;
        EXPECT_EQ(time, clone.Get1D()) << name;
    }
}

TEST(Sampler, StratifiedFactoryCentersEveryCell) {
    struct RestoreOptions {
        PBRTOptions saved = *Options;
        ~RestoreOptions() { *Options = saved; }
    } restore;
    pstd::pmr::monotonic_buffer_resource arena;
    ParsedParameter jitter(FileLoc{});
    jitter.name = "jitter";
    jitter.type = "bool";
    jitter.AddBool(false);
    ParsedParameterVector params;
    params.push_back(&jitter);
    ParameterDictionary dict(params, RGBColorSpace::sRGB);
    // The sample-count override is factored starting at floor(sqrt(n)).
    for (Point2i size : {Point2i(5, 3), Point2i(7, 1), Point2i(4, 4)}) {
        int count = size.x * size.y;
        Options->pixelSamples = count;
        Sampler sampler = Sampler::Create("stratified", dict, {64, 32}, nullptr,
                                          Allocator(&arena));
        ASSERT_EQ(count, sampler.SamplesPerPixel());
        std::vector<int> histogram(count);
        for (int i = 0; i < count; ++i) {
            sampler.StartPixelSample({7, 9}, i);
            Point2f p = sampler.GetPixel2D();
            int x = int(p.x * size.x), y = int(p.y * size.y);
            ASSERT_TRUE(x >= 0 && x < size.x && y >= 0 && y < size.y);
            EXPECT_EQ(Point2f((x + Float(.5)) / size.x, (y + Float(.5)) / size.y), p);
            ++histogram[y * size.x + x];
        }
        for (int hits : histogram)
            EXPECT_EQ(1, hits);
    }
}

TEST(Sampler, PaddedSobolFactoryRandomizers) {
    pstd::pmr::monotonic_buffer_resource arena;
    struct Mode {
        const char *name;
        RandomizeStrategy strategy;
    };
    for (Mode mode : {Mode{"none", RandomizeStrategy::None},
                      Mode{"permutedigits", RandomizeStrategy::PermuteDigits},
                      Mode{"fastowen", RandomizeStrategy::FastOwen},
                      Mode{"owen", RandomizeStrategy::Owen}}) {
        ParsedParameter randomizer(FileLoc{}), seed(FileLoc{});
        randomizer.type = "string";
        randomizer.name = "randomization";
        randomizer.AddString(mode.name);
        seed.type = "integer";
        seed.name = "seed";
        seed.AddInt(71);
        ParsedParameterVector params;
        params.push_back(&randomizer);
        params.push_back(&seed);
        ParameterDictionary dict(params, RGBColorSpace::sRGB);
        Sampler sampler = Sampler::Create("paddedsobol", dict, {16, 16}, nullptr,
                                          Allocator(&arena));
        PaddedSobolSampler reference(16, mode.strategy, 71);
        for (int i = 0; i < 16; ++i) {
            sampler.StartPixelSample({4, 9}, i, 3);
            reference.StartPixelSample({4, 9}, i, 3);
            EXPECT_EQ(reference.Get1D(), sampler.Get1D());
            EXPECT_EQ(reference.Get2D(), sampler.Get2D());
        }
    }
}

TEST(MLTSampler, RejectRestoresEveryStream) {
    MLTSampler sampler(16, 3, Float(.01), Float(.3), 2);
    sampler.StartPixelSample({7, 9}, 2, 5);
    for (int iteration = 0; iteration < 100; ++iteration) {
        auto before = sampler.DumpState();
        sampler.StartIteration();
        for (int stream : {0, 1}) {
            sampler.StartStream(stream);
            auto p = sampler.GetPixel2D();
            Float v = sampler.Get1D();
            auto u = sampler.Get2D();
            for (Float x : {p.x, p.y, v, u.x, u.y})
                ASSERT_TRUE(x >= 0 && x < 1);
        }
        EXPECT_NE(before, sampler.DumpState());
        if (iteration > 0 && iteration % 3 == 0) {
            sampler.Reject();
            EXPECT_EQ(before, sampler.DumpState());
        } else
            sampler.Accept();
    }
}

TEST(MLTSampler, DebugReplayAndCameraDimensionOrder) {
    struct RestoreOptions {
        PBRTOptions saved = *Options;
        ~RestoreOptions() { *Options = saved; }
    } restore;
    const std::string state[] = {".125", ".5", ".75", ".25", ".625",
                                 ".25", ".375", ".875", ".5", ".125"};
    DebugMLTSampler replay = DebugMLTSampler::Create({state, 10}, 2);
    Sampler sampler = &replay;
    BoxFilter filter;
    Options->disablePixelJitter = false;
    replay.StartStream(0);
    auto a = GetCameraSample(sampler, {7, 9}, &filter);
    EXPECT_EQ(Point2f(7.125, 9.75), a.pFilm);
    EXPECT_EQ(.625, a.time);
    EXPECT_EQ(Point2f(.375, .5), a.pLens);
    EXPECT_EQ(1, a.filterWeight);
    replay.StartStream(1);
    EXPECT_EQ(Point2f(.5, .25), sampler.GetPixel2D());
    EXPECT_EQ(.25, sampler.Get1D());
    EXPECT_EQ(Point2f(.875, .125), sampler.Get2D());
    Options->disablePixelJitter = true;
    replay.StartStream(0);
    auto b = GetCameraSample(sampler, {7, 9}, &filter);
    EXPECT_EQ(Point2f(7.5, 9.5), b.pFilm);
    EXPECT_EQ(.5, b.time);
    EXPECT_EQ(Point2f(.5, .5), b.pLens);
    EXPECT_EQ(1, b.filterWeight);
    EXPECT_EQ(10, replay.GetNextIndex());
}

TEST(Sampler, DiagnosticsFollowSampleAndDimension) {
    StratifiedSampler stratified(2, 4, false, 17);
    PaddedSobolSampler padded(8, RandomizeStrategy::FastOwen, 17);
    PMJ02BNSampler pmj(16, 17);
    for (Sampler sampler : {Sampler(&stratified), Sampler(&padded), Sampler(&pmj)}) {
        sampler.StartPixelSample({7, 11}, 5, 4);
        auto before = sampler.ToString();
        EXPECT_NE(before.find("pixel: [ 7, 11 ]"), std::string::npos);
        EXPECT_NE(before.find("sampleIndex: 5 dimension: 4"), std::string::npos);
        auto xy = sampler.Get2D();
        EXPECT_NE(sampler.ToString().find("dimension: 6"), std::string::npos);
        sampler.StartPixelSample({7, 11}, 5, 4);
        EXPECT_EQ(sampler.Get2D(), xy);
    }
    EXPECT_NE(stratified.ToString().find("xPixelSamples: 2 yPixelSamples: 4 jitter: false"),
              std::string::npos);
    EXPECT_NE(padded.ToString().find("samplesPerPixel: 8 seed: 17"), std::string::npos);
    EXPECT_NE(pmj.ToString().find("samplesPerPixel: 16"), std::string::npos);

    IndependentSampler random(8, 17);
    random.StartPixelSample({7, 11}, 5, 4);
    std::string initial = random.ToString();
    Float first = random.Get1D();
    EXPECT_NE(initial, random.ToString());
    random.StartPixelSample({7, 11}, 5, 4);
    EXPECT_EQ(initial, random.ToString());
    EXPECT_EQ(first, random.Get1D());
}
