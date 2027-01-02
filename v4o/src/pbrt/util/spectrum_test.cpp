// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>

#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>

#include <array>
#include <cmath>
#include <limits>

using namespace pbrt;

TEST(Spectrum, DenseWavelengthBounds) {
    auto spectrum = DenselySampledSpectrum::SampleFunction(
        [](Float lambda) { return lambda; }, 360, 830);
    auto check = [&](Float lambda, Float expected) {
        EXPECT_EQ(spectrum(lambda), expected);
        auto wavelengths = SampledWavelengths::SampleUniform(0, lambda, 2 * lambda);
        EXPECT_EQ(spectrum.Sample(wavelengths)[0], expected);
    };
    check(NextFloatDown(Float(359.5)), 0);
    check(359.5, 360);
    check(NextFloatDown(Float(830.5)), 830);
    check(830.5, 0);
    check(0x1.000002p+32, 0);  // 2^32 + 512
    check(0x1p+63, 0);
}

TEST(Spectrum, Blackbody) {
    // Relative error.
    auto err = [](Float val, Float ref) { return std::abs(val - ref) / ref; };

    // Planck's law.
    // A few values via
    // http://www.spectralcalc.com/blackbody_calculator/blackbody.php
    // lambda, T, expected radiance
    Float v[][3] = {
        {483, 6000, 3.1849e13},
        {600, 6000, 2.86772e13},
        {500, 3700, 1.59845e12},
        {600, 4500, 7.46497e12},
    };
    int n = PBRT_ARRAYSIZE(v);
    for (int i = 0; i < n; ++i) {
        Float lambda = v[i][0], T = v[i][1], LeExpected = v[i][2];
        EXPECT_LT(err(Blackbody(lambda, T), LeExpected), .001);
    }

    // Use Wien's displacement law to compute maximum wavelength for a few
    // temperatures, then confirm that the value returned by Blackbody() is
    // consistent with this.
    for (Float T : {2700, 3000, 4500, 5600, 6000}) {
        Float lambdaMax = 2.8977721e-3 / T * 1e9;
        Float lambda[3] = {Float(.99 * lambdaMax), lambdaMax, Float(1.01 * lambdaMax)};
        EXPECT_LT(Blackbody(lambda[0], T), Blackbody(lambda[1], T));
        EXPECT_GT(Blackbody(lambda[1], T), Blackbody(lambda[2], T));
    }
}

TEST(Spectrum, DaylightWhitePointsAndLowTemperatureFallback) {
    auto warm = Spectra::D(3200, {});
    BlackbodySpectrum blackbody(Float(3200) * 1.4388f / 1.4380f);
    for (Float wavelength : {400, 500, 650, 750})
        EXPECT_NEAR(blackbody(wavelength), warm(wavelength), 1e-6);

    auto daylight = Spectra::D(6500, {});
    auto cool = Spectra::D(10000, {});
    // Both daylight fits normalize the spectrum at 560 nm.
    EXPECT_NEAR(1, daylight(560), 1e-6);
    EXPECT_NEAR(1, cool(560), 1e-6);
    EXPECT_GT(cool(450), daylight(450));
    EXPECT_LT(cool(650), daylight(650));
    Point2f d65 = SpectrumToXYZ(&daylight).xy(), d100 = SpectrumToXYZ(&cool).xy();
    EXPECT_NEAR(.3127, d65.x, .001);
    EXPECT_NEAR(.3290, d65.y, .001);
    EXPECT_NEAR(.2788, d100.x, .001);
    EXPECT_NEAR(.2920, d100.y, .001);
}

TEST(RGBColorSpace, ConversionPreservesUnclippedRadiance) {
    const RGBColorSpace *spaces[] = {RGBColorSpace::sRGB, RGBColorSpace::DCI_P3,
                                     RGBColorSpace::Rec2020, RGBColorSpace::ACES2065_1};
    for (auto from : spaces)
        for (auto to : spaces) {
            auto forward = ConvertRGBColorSpace(*from, *to);
            auto reverse = ConvertRGBColorSpace(*to, *from);
            EXPECT_EQ(from == to, forward.IsIdentity());
            for (RGB rgb : {RGB(1, 0, 0), RGB(-.25f, 2, .375f), RGB(.5f, 0, 1)}) {
                RGB expected = to->ToRGB(from->ToXYZ(rgb));
                RGB converted = Mul<RGB>(forward, rgb);
                RGB restored = Mul<RGB>(reverse, converted);
                for (int c = 0; c < 3; ++c) {
                    EXPECT_NEAR(expected[c], converted[c], 64 * MachineEpsilon);
                    EXPECT_NEAR(rgb[c], restored[c], 64 * MachineEpsilon);
                }
            }
        }
    auto toSRGB = ConvertRGBColorSpace(*RGBColorSpace::Rec2020, *RGBColorSpace::sRGB);
    RGB red = Mul<RGB>(toSRGB, RGB(1, 0, 0));
    EXPECT_GT(red.r, 1);
    EXPECT_LT(red.g, 0);
    EXPECT_LT(red.b, 0);
}

TEST(Spectrum, XYZ) {
    {
        // Make sure the integral of all matching function sample values is
        // basically one in x, y, and z.
        Float xx = 0, yy = 0, zz = 0;
        for (Float lambda = 360; lambda < 831; ++lambda) {
            xx += Spectra::X()(lambda);
            yy += Spectra::Y()(lambda);
            zz += Spectra::Z()(lambda);
        }
        static constexpr Float CIE_Y_integral = 106.856895;
        xx /= CIE_Y_integral;
        yy /= CIE_Y_integral;
        zz /= CIE_Y_integral;
        EXPECT_LT(std::abs(1 - xx), .005) << xx;
        EXPECT_LT(std::abs(1 - yy), .005) << yy;
        EXPECT_LT(std::abs(1 - zz), .005) << zz;
    }
    {
        // Make sure the xyz of a constant spectrum are basically one.
        std::array<Float, 3> xyzSum = {0};
        int n = 100;
        for (Float u : Stratified1D(n)) {
            SampledWavelengths lambda = SampledWavelengths::SampleUniform(u, 360, 830);
            XYZ xyz = SampledSpectrum(1.).ToXYZ(lambda);
            for (int c = 0; c < 3; ++c)
                xyzSum[c] += xyz[c];
        }
        for (int c = 0; c < 3; ++c)
            xyzSum[c] /= n;

        EXPECT_LT(std::abs(1 - xyzSum[0]), .035) << xyzSum[0];
        EXPECT_LT(std::abs(1 - xyzSum[1]), .035) << xyzSum[1];
        EXPECT_LT(std::abs(1 - xyzSum[2]), .035) << xyzSum[2];
    }
}

TEST(Spectrum, MaxValue) {
    EXPECT_EQ(2.5, ConstantSpectrum(2.5).MaxValue());

    EXPECT_EQ(Float(10.1),
              PiecewiseLinearSpectrum(
                  {Float(300), Float(380), Float(510), Float(662), Float(700)},
                  {Float(1.5), Float(2.6), Float(10.1), Float(5.3), Float(7.7)})
                  .MaxValue());

    EXPECT_GT(BlackbodySpectrum(5000).MaxValue(), .9999);
    EXPECT_LT(BlackbodySpectrum(5000).MaxValue(), 1.0001);

    BlackbodySpectrum bb(5000);
    EXPECT_GT(DenselySampledSpectrum(&bb).MaxValue(), .9999);
    EXPECT_LT(DenselySampledSpectrum(&bb).MaxValue(), 1.0001);

    // v4 specifies Wien's constant as a float in meters even in FP64.
    // Converting to nanometers before the division gives a different peak.
    const Float lamMaxNm = (2.8977721e-3f / Float(5000)) * 1e9f;
    EXPECT_EQ(bb(lamMaxNm), Float(1));
    for (int j = 0; j < 20; ++j) {
        SampledWavelengths wl = SampledWavelengths::SampleUniform((j + 0.5f) / 20.f);
        SampledSpectrum s = bb.Sample(wl);
        SampledSpectrum sStatic = BlackbodySpectrum::Sample(Float(5000), wl);
        for (int k = 0; k < NSpectrumSamples; ++k) {
            EXPECT_EQ(s[k], bb(wl[k]));
            EXPECT_EQ(sStatic[k], s[k]);
        }
    }
    EXPECT_EQ(BlackbodySpectrum::Sample(0, SampledWavelengths::SampleUniform(0.5f))[0], 0);

    RNG rng;
    for (int i = 0; i < 20; ++i) {
        RGB rgb(rng.Uniform<Float>(), rng.Uniform<Float>(), rng.Uniform<Float>());
        RGBAlbedoSpectrum sr(*RGBColorSpace::sRGB, rgb);
        Float m = sr.MaxValue() * 1.00001f;
        for (Float lambda = 360; lambda < 830; lambda += .92)
            EXPECT_LE(sr(lambda), m);

        RGBUnboundedSpectrum su(*RGBColorSpace::sRGB, 10 * rgb);
        m = su.MaxValue() * 1.00001f;
        for (Float lambda = 360; lambda < 830; lambda += .92)
            EXPECT_LE(su(lambda), m);

        RGBIlluminantSpectrum si(*RGBColorSpace::sRGB, rgb);
        m = si.MaxValue() * 1.00001f;
        for (Float lambda = 360; lambda < 830; lambda += .92)
            EXPECT_LE(si(lambda), m);
    }
}

TEST(Spectrum, VisiblePdfUsesRoundedWavelength) {
    for (Float u : {0.f, .013f, .25f, .5f, .75f, .9375f}) {
        SampledWavelengths swl = SampledWavelengths::SampleVisible(u);
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_EQ(VisibleWavelengthsPDF(swl[i]), swl.PDF()[i]);
    }
}

TEST(Spectrum, AverageAccumulatesInWavelengthOrder) {
    SampledSpectrum s(1);
    s[0] = std::ldexp(Float(1), std::numeric_limits<Float>::digits);
    EXPECT_EQ(s[0] / 4, s.Average());
}

TEST(Spectrum, SamplingPdfY) {
    // Make sure we can integrate the y matching curve correctly
    Float ysum = 0;
    int n = 1000;
    for (Float u : Stratified1D(n)) {
        Float lambda = SampleVisibleWavelengths(u);
        Float pdf = VisibleWavelengthsPDF(lambda);
        if (pdf > 0)
            ysum += Spectra::Y()(lambda) / pdf;
    }
    Float yint = ysum / n;

    EXPECT_LT(std::abs((yint - CIE_Y_integral) / CIE_Y_integral), 1e-3)
        << yint << " vs. " << CIE_Y_integral;
}

TEST(Spectrum, SamplingPdfXYZ) {
    // Make sure we can integrate the sum of the x+y+z matching curves correctly
    Float impSum = 0, unifSum = 0;
    int n = 10000;
    for (Float u : Stratified1D(n)) {
        {
            // Uniform
            Float lambda = Lerp(u, Lambda_min, Lambda_max);
            Float pdf = 1. / (Lambda_max - Lambda_min);
            unifSum +=
                (Spectra::X()(lambda) + Spectra::Y()(lambda) + Spectra::Z()(lambda)) /
                pdf;
        }

        Float lambda = SampleVisibleWavelengths(u);
        Float pdf = VisibleWavelengthsPDF(lambda);
        if (pdf > 0)
            impSum +=
                (Spectra::X()(lambda) + Spectra::Y()(lambda) + Spectra::Z()(lambda)) /
                pdf;
    }
    Float impInt = impSum / n, unifInt = unifSum / n;

    EXPECT_LT(std::abs((impInt - unifInt) / unifInt), 1e-3)
        << impInt << " vs. " << unifInt;
}

TEST(Spectrum, SampledXYZAndLuminance) {
    // The luminance used for MLT acceptance must follow the same arithmetic
    // as the film, including a zero PDF after secondary wavelengths terminate.
    const SampledSpectrum s({.011f, .337f, 1.4f, .072f});
    for (Float u : {.109f, .35f, .819f}) {
        SampledWavelengths lambda = SampledWavelengths::SampleVisible(u);
        for (bool terminate : {false, true}) {
            if (terminate)
                lambda.TerminateSecondary();
            auto channel = [&](const DenselySampledSpectrum &curve) {
                Float sum = 0;
                for (int i = 0; i < NSpectrumSamples; ++i)
                    if (Float pdf = lambda.PDF()[i])
                        sum += curve(lambda[i]) * s[i] / pdf;
                return sum / NSpectrumSamples / CIE_Y_integral;
            };
            XYZ xyz = s.ToXYZ(lambda);
            EXPECT_EQ(channel(Spectra::X()), xyz.X);
            EXPECT_EQ(channel(Spectra::Y()), xyz.Y);
            EXPECT_EQ(channel(Spectra::Z()), xyz.Z);
            EXPECT_EQ(xyz.Y, s.y(lambda));
        }
    }
}

TEST(Spectrum, SampleArithmeticAndWavelengthIdentity) {
    SampledSpectrum values;
    for (int i = 0; i < NSpectrumSamples; ++i)
        values[i] = i + 1;
    EXPECT_EQ(1, values.MinComponentValue());
    EXPECT_TRUE(values != SampledSpectrum(1));
    auto squared = Pow(values, 2);
    EXPECT_EQ(values, Sqrt(squared));
    squared[0] = -1e-6f;
    EXPECT_EQ(0, SafeSqrt(squared)[0]);
    SampledSpectrum corners[] = {values, values * 2, values * 3, values * 4};
    EXPECT_EQ(values * 2.75f, Bilerp({.25, .75}, corners));
    ConstantSpectrum constant(3);
    Spectrum tagged = &constant;
    EXPECT_EQ(3, tagged.MaxValue());
    auto wavelengths = SampledWavelengths::SampleVisible(.375f);
    auto hero = wavelengths;
    EXPECT_TRUE(hero == wavelengths);
    hero.TerminateSecondary();
    EXPECT_TRUE(hero != wavelengths);
    EXPECT_EQ(wavelengths[0], hero[0]);
    EXPECT_EQ(wavelengths.PDF()[0] / NSpectrumSamples, hero.PDF()[0]);
    for (int i = 1; i < NSpectrumSamples; ++i)
        EXPECT_EQ(0, hero.PDF()[i]);
}

TEST(Spectrum, DiagnosticsTrackWavelengthSelection) {
    auto wavelengths = SampledWavelengths::SampleUniform(.375f, 400, 416);
    std::string before = wavelengths.ToString();
    EXPECT_NE(before.find("lambda: [ 406, 410, 414, 402 ]"), std::string::npos);
    EXPECT_NE(before.find("pdf: [ 0.0625, 0.0625, 0.0625, 0.0625 ]"), std::string::npos);
    wavelengths.TerminateSecondary();
    EXPECT_NE(wavelengths.ToString().find("pdf: [ 0.015625, 0, 0, 0 ]"),
              std::string::npos);
    EXPECT_EQ(wavelengths.PDF()[0], .015625f);

    auto dense = DenselySampledSpectrum::SampleFunction(
        [](Float lambda) { return (lambda - 405) / 4; }, 406, 408);
    std::string range = Spectrum(&dense).ToString();
    EXPECT_NE(range.find("lambda_min: 406 lambda_max: 408"), std::string::npos);
    EXPECT_NE(range.find("values: [ 0.25 0.5 0.75 ]"), std::string::npos);
    EXPECT_EQ(dense.Sample(wavelengths)[0], .25f);
    EXPECT_EQ(dense.Sample(wavelengths)[1], 0);
    BlackbodySpectrum hot(6500);
    ConstantSpectrum flat(.625f);
    EXPECT_NE(Spectrum(&hot).ToString().find("BlackbodySpectrum T: 6500"),
              std::string::npos);
    EXPECT_NE(Spectrum(&flat).ToString().find("ConstantSpectrum c: 0.625"),
              std::string::npos);
}
