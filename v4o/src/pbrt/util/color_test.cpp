// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>

#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>

using namespace pbrt;

#ifndef PBRT_FLOAT_AS_DOUBLE
// CPU fog_point: exercise the exact dense coefficients that seed shadow rays.
TEST(RGBColorSpace, FogSpectra) {
    const RGB colors[] = {{.15f, .10f, .05f}, {.10f, .15f, .20f}};
    const int wavelength[] = {365, 410, 608, 710};
    const float expected[][4] = {
        {0.0278721489f, 0.03983360529f, 0.1331357062f, 0.1658870727f},
        {0.2294083089f, 0.2127260417f, 0.1170311496f, 0.073500745f},
    };
    for (int j = 0; j < 2; ++j) {
        RGBUnboundedSpectrum spec(*RGBColorSpace::sRGB, colors[j]);
        DenselySampledSpectrum dense(&spec);
        for (int i = 0; i < 4; ++i) {
            EXPECT_EQ(expected[j][i], dense(wavelength[i]));
            EXPECT_EQ(expected[j][i], spec(wavelength[i]));
        }
    }
}

// Three recorded glass paths cross the roulette threshold at these wavelengths.
TEST(RGBColorSpace, FloorReflectance) {
    SampledWavelengths w = SampledWavelengths::SampleUniform(.5f);
    w[0] = 443.08682f;
    w[1] = 469.13367f;
    w[2] = 464.40857f;
    w[3] = 500.f;
    RGBAlbedoSpectrum floor(*RGBColorSpace::sRGB, RGB(.6f, .65f, .7f));
    SampledSpectrum sampled = floor.Sample(w);
    for (int i = 0; i < 4; ++i)
        EXPECT_EQ(sampled[i], floor(w[i]));
    EXPECT_EQ(sampled[0], .69918745756f);
    EXPECT_EQ(sampled[1], .68665987253f);
    EXPECT_EQ(sampled[2], .68894785643f);
}

TEST(RGBColorSpace, RGBTableInterpolation) {
    // CPU reference: three unequal components, equal G/B maxima, and offsets
    // where multiplying by a precomputed reciprocal changes the lookup.
    auto check = [](RGB rgb, float c0, float c1, float c2) {
        auto p = RGBColorSpace::sRGB->ToRGBCoeffs(rgb);
        EXPECT_EQ(p.C0(), c0);
        EXPECT_EQ(p.C1(), c1);
        EXPECT_EQ(p.C2(), c2);
    };
    check({.6f, .65f, .7f}, 4.067419468e-7f, -.001596300979f, 1.0617733f);
    check({.8f, .2f, .1f}, 6.999916513e-5f, -.06491583586f, 13.85800648f);
    check({.2f, .65f, .65f}, -6.198007031e-5f, .06150522083f, -14.8211689f);
    check({.93f, .51f, .47f}, 6.548712554e-5f, -.06423287839f, 15.60063934f);
}
#else
TEST(RGBColorSpace, RGBTableCoordinates) {
    // Float coefficients, but float coordinates and scale differences in v4.
    auto p = RGBColorSpace::sRGB->ToRGBCoeffs(RGB(.6f, .65f, .7f));
    EXPECT_EQ(p.C0(), 4.0673048030033817e-07);
    EXPECT_EQ(p.C1(), -0.0015962886834243685);
    EXPECT_EQ(p.C2(), 1.061770000109487);
}
#endif

TEST(RGBColorSpace, RGBXYZ) {
    for (const RGBColorSpace &cs :
         {*RGBColorSpace::ACES2065_1, *RGBColorSpace::Rec2020, *RGBColorSpace::sRGB}) {
        XYZ xyz = cs.ToXYZ({1, 1, 1});
        RGB rgb = cs.ToRGB(xyz);
        EXPECT_LT(std::abs(1 - rgb[0]), 1e-4);
        EXPECT_LT(std::abs(1 - rgb[1]), 1e-4);
        EXPECT_LT(std::abs(1 - rgb[2]), 1e-4);
    }
}

TEST(RGBColorSpace, sRGB) {
    const RGBColorSpace &sRGB = *RGBColorSpace::sRGB;

    // Make sure the matrix values are sensible by throwing the x, y, and z
    // basis vectors at it to pull out columns.
    RGB rgb = sRGB.ToRGB({1, 0, 0});
    EXPECT_LT(std::abs(3.2406 - rgb[0]), 1e-3);
    EXPECT_LT(std::abs(-.9689 - rgb[1]), 1e-3);
    EXPECT_LT(std::abs(.0557 - rgb[2]), 1e-3);

    rgb = sRGB.ToRGB({0, 1, 0});
    EXPECT_LT(std::abs(-1.5372 - rgb[0]), 1e-3);
    EXPECT_LT(std::abs(1.8758 - rgb[1]), 1e-3);
    EXPECT_LT(std::abs(-.2040 - rgb[2]), 1e-3);

    rgb = sRGB.ToRGB({0, 0, 1});
    EXPECT_LT(std::abs(-.4986 - rgb[0]), 1e-3);
    EXPECT_LT(std::abs(.0415 - rgb[1]), 1e-3);
    EXPECT_LT(std::abs(1.0570 - rgb[2]), 1e-3);
}

TEST(RGBColorSpace, StdIllumWhitesRGB) {
    XYZ xyz = SpectrumToXYZ(&RGBColorSpace::sRGB->illuminant);
    RGB rgb = RGBColorSpace::sRGB->ToRGB(xyz);
    EXPECT_GE(rgb.r, .99);
    EXPECT_LE(rgb.r, 1.01);
    EXPECT_GE(rgb.g, .99);
    EXPECT_LE(rgb.g, 1.01);
    EXPECT_GE(rgb.b, .99);
    EXPECT_LE(rgb.b, 1.01);
}

TEST(RGBColorSpace, StdIllumWhiteRec2020) {
    XYZ xyz = SpectrumToXYZ(&RGBColorSpace::Rec2020->illuminant);
    RGB rgb = RGBColorSpace::Rec2020->ToRGB(xyz);
    EXPECT_GE(rgb.r, .99);
    EXPECT_LE(rgb.r, 1.01);
    EXPECT_GE(rgb.g, .99);
    EXPECT_LE(rgb.g, 1.01);
    EXPECT_GE(rgb.b, .99);
    EXPECT_LE(rgb.b, 1.01);
}

TEST(RGBColorSpace, StdIllumWhiteACES2065_1) {
    XYZ xyz = SpectrumToXYZ(&RGBColorSpace::ACES2065_1->illuminant);
    RGB rgb = RGBColorSpace::ACES2065_1->ToRGB(xyz);
    EXPECT_GE(rgb.r, .99);
    EXPECT_LE(rgb.r, 1.01);
    EXPECT_GE(rgb.g, .99);
    EXPECT_LE(rgb.g, 1.01);
    EXPECT_GE(rgb.b, .99);
    EXPECT_LE(rgb.b, 1.01);
}

#if 0
TEST(RGBUnboundedSpectrum, SmallValues) {
    RGB rgb(0.00010678071, 0, 0.000010491596);
    RGBUnboundedSpectrum rs(*RGBColorSpace::sRGB, rgb);

    for (int lambda = 360; lambda < 840; ++lambda)
        EXPECT_LT(rs(lambda), 0.05f) << ", lambda = " << lambda;
}
#endif

TEST(RGBUnboundedSpectrum, MaxValue) {
    RNG rng;
    for (const auto &cs :
         {*RGBColorSpace::sRGB, *RGBColorSpace::Rec2020, *RGBColorSpace::ACES2065_1}) {
        for (int i = 0; i < 100; ++i) {
            RGB rgb(rng.Uniform<Float>(), rng.Uniform<Float>(), rng.Uniform<Float>());
            rgb *= 10.f;
            RGBUnboundedSpectrum rs(cs, rgb);

            Float m = rs.MaxValue();
            Float sm = 0;
            for (Float lambda = 360; lambda <= 830; lambda += 1. / 16.)
                sm = std::max(sm, rs(lambda));
            EXPECT_LT(std::abs((sm - m) / sm), 1e-4)
                << "sampled " << sm << " MaxValue " << m << " for " << rs;
        }
    }
}

TEST(RGBAlbedoSpectrum, MaxValue) {
    RNG rng;
    for (const auto &cs :
         {*RGBColorSpace::sRGB, *RGBColorSpace::Rec2020, *RGBColorSpace::ACES2065_1}) {
        for (int i = 0; i < 100; ++i) {
            RGB rgb(rng.Uniform<Float>(), rng.Uniform<Float>(), rng.Uniform<Float>());
            RGBAlbedoSpectrum rs(cs, rgb);

            Float m = rs.MaxValue();
            Float sm = 0;
            for (Float lambda = 360; lambda <= 830; lambda += 1. / 16.)
                sm = std::max(sm, rs(lambda));
            EXPECT_LT(std::abs((sm - m) / sm), 1e-4)
                << "sampled " << sm << " MaxValue " << m << " for " << rs;
        }
    }
}

TEST(RGBAlbedoSpectrum, RoundTripsRGB) {
    RNG rng;
    const RGBColorSpace &cs = *RGBColorSpace::sRGB;

    for (int i = 0; i < 100; ++i) {
        RGB rgb(rng.Uniform<Float>(), rng.Uniform<Float>(), rng.Uniform<Float>());
        RGBAlbedoSpectrum rs(cs, rgb);

        DenselySampledSpectrum rsIllum = DenselySampledSpectrum::SampleFunction(
            [&](Float lambda) { return rs(lambda) * cs.illuminant(lambda); });
        XYZ xyz = SpectrumToXYZ(&rsIllum);
        RGB rgb2 = cs.ToRGB(xyz);

        // Some error comes from the fact that piecewise linear (at 5nm)
        // CIE curves were used for the optimization while we use piecewise
        // linear at 1nm spacing converted to 1nm constant / densely
        // sampled.
        Float eps = .01;
        EXPECT_LT(std::abs(rgb.r - rgb2.r), eps) << rgb << " vs " << rgb2;
        EXPECT_LT(std::abs(rgb.g - rgb2.g), eps) << rgb << " vs " << rgb2;
        EXPECT_LT(std::abs(rgb.b - rgb2.b), eps) << rgb << " vs " << rgb2;
    }
}

TEST(RGBAlbedoSpectrum, RoundTripRec2020) {
    RNG rng;
    const RGBColorSpace &cs = *RGBColorSpace::Rec2020;

    for (int i = 0; i < 100; ++i) {
        RGB rgb(.1 + .7 * rng.Uniform<Float>(), .1 + .7 * rng.Uniform<Float>(),
                .1 + .7 * rng.Uniform<Float>());
        RGBAlbedoSpectrum rs(cs, rgb);

        DenselySampledSpectrum rsIllum = DenselySampledSpectrum::SampleFunction(
            [&](Float lambda) { return rs(lambda) * cs.illuminant(lambda); });
        XYZ xyz = SpectrumToXYZ(&rsIllum);
        RGB rgb2 = cs.ToRGB(xyz);

        Float eps = .01;
        EXPECT_LT(std::abs(rgb.r - rgb2.r), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.g - rgb2.g), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.b - rgb2.b), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
    }
}

TEST(RGBAlbedoSpectrum, RoundTripACES) {
    RNG rng;
    const RGBColorSpace &cs = *RGBColorSpace::ACES2065_1;

    for (int i = 0; i < 100; ++i) {
        RGB rgb(.3 + .4 * rng.Uniform<Float>(), .3 + .4 * rng.Uniform<Float>(),
                .3 + .4 * rng.Uniform<Float>());
        RGBAlbedoSpectrum rs(cs, rgb);

        DenselySampledSpectrum rsIllum = DenselySampledSpectrum::SampleFunction(
            [&](Float lambda) { return rs(lambda) * cs.illuminant(lambda); });
        XYZ xyz = SpectrumToXYZ(&rsIllum);
        RGB rgb2 = cs.ToRGB(xyz);

        Float eps = .01;
        EXPECT_LT(std::abs(rgb.r - rgb2.r), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.g - rgb2.g), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.b - rgb2.b), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
    }
}

TEST(RGBIlluminantSpectrum, RoundTripsRGB) {
    RNG rng;
    const RGBColorSpace &cs = *RGBColorSpace::sRGB;

    for (int i = 0; i < 100; ++i) {
        RGB rgb(rng.Uniform<Float>(), rng.Uniform<Float>(), rng.Uniform<Float>());
        RGBIlluminantSpectrum rs(cs, rgb);

        DenselySampledSpectrum rsIllum = DenselySampledSpectrum::SampleFunction(
            [&](Float lambda) { return rs(lambda); });
        XYZ xyz = SpectrumToXYZ(&rsIllum);
        RGB rgb2 = cs.ToRGB(xyz);

        // Some error comes from the fact that piecewise linear (at 5nm)
        // CIE curves were used for the optimization while we use piecewise
        // linear at 1nm spacing converted to 1nm constant / densely
        // sampled.
        Float eps = .01;
        EXPECT_LT(std::abs(rgb.r - rgb2.r), eps) << rgb << " vs " << rgb2;
        EXPECT_LT(std::abs(rgb.g - rgb2.g), eps) << rgb << " vs " << rgb2;
        EXPECT_LT(std::abs(rgb.b - rgb2.b), eps) << rgb << " vs " << rgb2;
    }
}

TEST(RGBIlluminantSpectrum, RoundTripRec2020) {
    RNG rng;
    const RGBColorSpace &cs = *RGBColorSpace::Rec2020;

    for (int i = 0; i < 100; ++i) {
        RGB rgb(.1 + .7 * rng.Uniform<Float>(), .1 + .7 * rng.Uniform<Float>(),
                .1 + .7 * rng.Uniform<Float>());
        RGBIlluminantSpectrum rs(cs, rgb);

        DenselySampledSpectrum rsIllum = DenselySampledSpectrum::SampleFunction(
            [&](Float lambda) { return rs(lambda); });
        XYZ xyz = SpectrumToXYZ(&rsIllum);
        RGB rgb2 = cs.ToRGB(xyz);

        Float eps = .01;
        EXPECT_LT(std::abs(rgb.r - rgb2.r), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.g - rgb2.g), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.b - rgb2.b), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
    }
}

TEST(RGBIlluminantSpectrum, RoundTripACES) {
    RNG rng;
    const RGBColorSpace &cs = *RGBColorSpace::ACES2065_1;

    for (int i = 0; i < 100; ++i) {
        RGB rgb(.3 + .4 * rng.Uniform<Float>(), .3 + .4 * rng.Uniform<Float>(),
                .3 + .4 * rng.Uniform<Float>());
        RGBIlluminantSpectrum rs(cs, rgb);

        DenselySampledSpectrum rsIllum = DenselySampledSpectrum::SampleFunction(
            [&](Float lambda) { return rs(lambda); });
        XYZ xyz = SpectrumToXYZ(&rsIllum);
        RGB rgb2 = cs.ToRGB(xyz);

        Float eps = .01;
        EXPECT_LT(std::abs(rgb.r - rgb2.r), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.g - rgb2.g), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
        EXPECT_LT(std::abs(rgb.b - rgb2.b), eps)
            << rgb << " vs " << rgb2 << " xyz " << xyz;
    }
}

TEST(ColorEncoding, GammaCachePrecision) {
    // Each pair rounds to one binary32 value. Request the pairs in opposite
    // orders so neither the smaller nor the larger exponent can win by default.
    auto check = [](const char *name, Float gamma) {
        ColorEncoding cached = ColorEncoding::Get(name, Allocator());
        GammaColorEncoding direct(gamma);
        EXPECT_EQ(direct.ToFloatLinear(.5f), cached.ToFloatLinear(.5f));
        const uint8_t code[] = {128};
        Float expected[1], actual[1];
        direct.ToLinear(code, expected);
        cached.ToLinear(code, actual);
        EXPECT_EQ(expected[0], actual[0]);
        return cached;
    };
    ColorEncoding a = check("gamma 2", 2);
    ColorEncoding b = check("gamma 2.0000001", Float(2.0000001));
    EXPECT_EQ(sizeof(Float) == sizeof(float), a == b);
    EXPECT_TRUE(a == ColorEncoding::Get("gamma 2.0", Allocator()));
    check("gamma 3.0000001", Float(3.0000001));
    check("gamma 3", 3);
}

TEST(sRGB, Conversion) {
    // Check the basic 8 bit values
    for (int i = 0; i < 256; ++i) {
        Float x = SRGBToLinear(i * (1.f / 255.f));
        Float y = SRGB8ToLinear(i);
        EXPECT_LT(std::abs(x - y), 1e-5);
    }

    // Round trip to linear and back
    for (int i = 0; i < 256; ++i) {
        Float x = SRGBToLinear(i * (1.f / 255.f));
        Float y = LinearToSRGB(x) * 255.f;
        EXPECT_LT(std::abs(i - y), 1e-4);
    }

    // Round trip the other way
    for (int i = 0; i < 256; ++i) {
        Float x = LinearToSRGB(i * (1.f / 255.f));
        Float y = SRGBToLinear(x) * 255.f;
        EXPECT_LT(std::abs(i - y), 3e-4)
            << StringPrintf("i = %d -> linear %f -> srgb %f", i, x, y);
    }
}

TEST(Color, ChannelArithmeticAndChromaticAdaptation) {
    RGB a(1, 2, 4), b(2, 4, 8);
    EXPECT_EQ(RGB(1, 0, -2), 2 - a);
    EXPECT_EQ(RGB(2, 8, 32), a * b);
    EXPECT_EQ(RGB(.5, .5, .5), a / b);
    EXPECT_EQ(RGB(-1, -2, -4), -a);
    EXPECT_TRUE(a != b);
    EXPECT_EQ(RGB(3, 4, 8), max(RGB(3, 3, 3), b));
    a *= b;
    a /= b;
    EXPECT_TRUE(a == RGB(1, 2, 4));

    XYZ x(1, 2, 3), y(4, 2, 1);
    EXPECT_EQ(2, x.Average());
    EXPECT_EQ(XYZ(5, 4, 4), x + y);
    EXPECT_EQ(XYZ(-3, 0, 2), x - y);
    EXPECT_EQ(XYZ(1, 0, -1), 2 - x);
    EXPECT_EQ(XYZ(4, 4, 3), x * y);
    EXPECT_EQ(XYZ(.25, 1, 3), x / y);
    EXPECT_EQ(XYZ(-1, -2, -3), -x);
    EXPECT_EQ(XYZ(2.5, 2, 2), Lerp(.5, x, y));
    EXPECT_EQ(XYZ(0, 0, 2), ClampZero(x - y));
    EXPECT_TRUE(x != y);
    x += y;
    x -= y;
    x *= y;
    x /= y;
    x *= 2;
    x /= 2;
    EXPECT_TRUE(x == XYZ(1, 2, 3));

    Point2f source(.3127f, .329f), target(.32168f, .33767f);
    XYZ white = XYZ::FromxyY(source);
    XYZ converted = WhiteBalance(source, target) * white;
    EXPECT_NEAR(1, converted.Y, 2e-6);
    EXPECT_LT(Distance(target, converted.xy()), 2e-6);
    EXPECT_EQ(XYZ(0, 0, 0), XYZ::FromxyY({1, 0}));
    for (Float v : {Float(0), Float(.025), Float(.5), Float(1)}) {
        EXPECT_EQ(v, ColorEncoding::Linear.ToFloatLinear(v));
        double expected = v <= .04045 ? v / 12.92 : std::pow((v + .055) / 1.055, 2.4);
        EXPECT_NEAR(expected, ColorEncoding::sRGB.ToFloatLinear(v), 2e-6);
    }
}
