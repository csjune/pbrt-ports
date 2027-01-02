// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>
#include <pbrt/paramdict.h>
#include <pbrt/textures.h>

#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/file.h>
#include <pbrt/util/float.h>
#include <pbrt/util/image.h>
#include <pbrt/util/mipmap.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/sampling.h>

#define LODEPNG_NO_COMPILE_DISK
#include <lodepng/lodepng.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <cstdlib>

using namespace pbrt;

// TODO:
// for png i/o: test mono and rgb; make sure mono is smaller
// pixel bounds stuff... (including i/o paths...)
// basic lookups, bilerps, etc
//   also clamp, repeat, etc...
// resize?
// round trip: init, write, read, check
// FlipY()

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(Image, EWAObliqueFootprint) {
    // v4 Float: reassociating the quadratic moves taps across LUT boundaries.
    constexpr int n = 256;
    Image image(PixelFormat::Float, {n, n}, {"R", "G", "B"});
    for (int y = 0; y < n; ++y)
        image.SetChannels({128, y}, {1.f, 0.5f, 0.f});
    MIPMapFilterOptions options;
    options.maxAnisotropy = 128;
    MIPMap mip(std::move(image), RGBColorSpace::sRGB, WrapMode::Repeat, Allocator(),
               options);
    const Point2f st(128.5f / n, 128.5f / n);
    const Vector2f dx(60.f / n, 60.f / n), dy(0, 1.f / n);
    const RGB rgb = mip.Filter<RGB>(st, dx, dy);
    EXPECT_NEAR(rgb.r, 0.016479373f, 2e-7f);
    EXPECT_NEAR(rgb.g, 0.0082396865f, 1e-7f);
    EXPECT_EQ(rgb.b, 0.f);
    // Each nonzero RGB texel has mean (1 + 0.5 + 0) / 3 = 0.5.
    EXPECT_NEAR(mip.Filter<Float>(st, dx, dy), 0.0082396865f, 1e-7f);
}
#endif

TEST(Image, Basics) {
    const ColorEncoding encoding = ColorEncoding::Linear;
    Image y8(PixelFormat::U256, {4, 8}, {"Y"}, encoding);
    EXPECT_EQ(y8.NChannels(), 1);
    EXPECT_EQ(y8.BytesUsed(), y8.Resolution()[0] * y8.Resolution()[1]);

    Image y16(PixelFormat::Half, {4, 8}, {"Y"});
    EXPECT_EQ(y16.NChannels(), 1);
    EXPECT_EQ(y16.BytesUsed(), 2 * y16.Resolution()[0] * y16.Resolution()[1]);

    Image y32(PixelFormat::Float, {4, 8}, {"Y"});
    EXPECT_EQ(y32.NChannels(), 1);
    EXPECT_EQ(y32.BytesUsed(), 4 * y32.Resolution()[0] * y32.Resolution()[1]);

    Image rgb8(PixelFormat::U256, {4, 8}, {"R", "G", "B"}, encoding);
    EXPECT_EQ(rgb8.NChannels(), 3);
    EXPECT_EQ(rgb8.BytesUsed(), 3 * rgb8.Resolution()[0] * rgb8.Resolution()[1]);

    Image rgb16(PixelFormat::Half, {4, 16}, {"R", "G", "B"});
    EXPECT_EQ(rgb16.NChannels(), 3);
    EXPECT_EQ(rgb16.BytesUsed(), 2 * 3 * rgb16.Resolution()[0] * rgb16.Resolution()[1]);

    Image rgb32(PixelFormat::Float, {4, 32}, {"R", "G", "B"});
    EXPECT_EQ(rgb32.NChannels(), 3);
    EXPECT_EQ(rgb32.BytesUsed(), 4 * 3 * rgb32.Resolution()[0] * rgb32.Resolution()[1]);

    // U256 Linear GetChannel / GetRGB must divide by Float(255), preserving FP64 precision
    Image lin1(PixelFormat::U256, {1, 1}, {"R", "G", "B"}, ColorEncoding::Linear);
    static_cast<uint8_t *>(lin1.RawPointer({0, 0}))[0] = 1;
    static_cast<uint8_t *>(lin1.RawPointer({0, 0}))[1] = 17;
    static_cast<uint8_t *>(lin1.RawPointer({0, 0}))[2] = 128;
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_NEAR(lin1.GetChannel({0, 0}, 0), 1.0 / 255.0, 1e-15);
    EXPECT_NEAR(lin1.GetRGB({0, 0}).b, 128.0 / 255.0, 1e-15);
#else
    EXPECT_FLOAT_EQ(lin1.GetChannel({0, 0}, 0), 1.f / 255.f);
    EXPECT_FLOAT_EQ(lin1.GetRGB({0, 0}).b, 128.f / 255.f);
#endif
}

static Float sRGBRoundTrip(Float v, Float dither = 0) {
    if (v < 0)
        return 0;
    else if (v > 1)
        return 1;
    uint8_t encoded = LinearToSRGB8(v, dither);
    return SRGB8ToLinear(encoded);
}

static pstd::vector<float> GetFloatPixels(Point2i res, int nc) {
    pstd::vector<float> p;
    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            for (int c = 0; c < nc; ++c)
                if (c == 0)
                    p.push_back(std::sin(x / 4.) * std::cos(y / 8.));
                else
                    p.push_back(-.25 +
                                2. * (c + 3 * x + 3 * y * res[0]) / (res[0] * res[1]));
    return p;
}

static pstd::vector<uint8_t> GetU8Pixels(Point2i res, int nc) {
    pstd::vector<uint8_t> p;
    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            for (int c = 0; c < nc; ++c)
                if (c == 0)
                    p.push_back(x + res[0] * y);
                else
                    p.push_back(x * y + c * (x - y));
    return p;
}

static Float modelQuantization(Float value, PixelFormat format) {
    switch (format) {
    case PixelFormat::U256:
        return Clamp((value * 255.f) + 0.5f, 0, 255) * (1.f / 255.f);
    case PixelFormat::Half:
        return Float(Half(value));
    case PixelFormat::Float:
        return value;
    default:
        LOG_FATAL("Unhandled pixel format");
    }
}

TEST(Image, GetSetY) {
    Point2i res(9, 3);
    pstd::vector<float> yPixels = GetFloatPixels(res, 1);

    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        Image image(format, res, {"Y"}, ColorEncoding::Linear);
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x) {
                image.SetChannel({x, y}, 0, yPixels[y * res[0] + x]);
            }

        ImageChannelDesc yDesc = image.GetChannelDesc({"Y"});
        EXPECT_TRUE(bool(yDesc));
        EXPECT_FALSE(bool(image.GetChannelDesc({"Y0L0"})));

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x) {
                Float v = image.GetChannel({x, y}, 0);
                ImageChannelValues cv = image.GetChannels({x, y});
                EXPECT_EQ(1, cv.size());
                EXPECT_EQ(v, cv[0]);

                cv = image.GetChannels({x, y}, yDesc);
                EXPECT_EQ(1, cv.size());
                EXPECT_EQ(v, cv[0]);

                if (format == PixelFormat::U256)
                    EXPECT_LT(std::abs(v - Clamp(yPixels[y * res[0] + x], 0, 1)),
                              0.501f / 255.f)
                        << v << " vs " << Clamp(yPixels[y * res[0] + x], 0, 1);
                else
                    EXPECT_EQ(v, modelQuantization(yPixels[y * res[0] + x], format));
            }
    }
}

TEST(Image, GetSetRGB) {
    Point2i res(7, 32);
    pstd::vector<float> rgbPixels = GetFloatPixels(res, 3);

    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        Image image(format, res, {"R", "G", "B"}, ColorEncoding::Linear);
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                for (int c = 0; c < 3; ++c)
                    image.SetChannel({x, y}, c, rgbPixels[3 * y * res[0] + 3 * x + c]);

        ImageChannelDesc rgbDesc = image.GetChannelDesc({"R", "G", "B"});
        EXPECT_TRUE(bool(rgbDesc));
        EXPECT_FALSE(bool(image.GetChannelDesc({"R", "Gxxx", "B"})));

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x) {
                ImageChannelValues rgb = image.GetChannels({x, y});
                EXPECT_EQ(3, rgb.size());

                ImageChannelValues rgb2 = image.GetChannels({x, y}, rgbDesc);
                EXPECT_EQ(rgb[0], rgb2[0]);
                EXPECT_EQ(rgb[1], rgb2[1]);
                EXPECT_EQ(rgb[2], rgb2[2]);

                for (int c = 0; c < 3; ++c) {
                    EXPECT_EQ(rgb[c], image.GetChannel({x, y}, c));
                    int offset = 3 * y * res[0] + 3 * x + c;
                    if (format == PixelFormat::U256)
                        EXPECT_LT(std::abs(rgb[c] - Clamp(rgbPixels[offset], 0, 1)),
                                  0.501f / 255.f);
                    else {
                        Float qv = modelQuantization(rgbPixels[offset], format);
                        EXPECT_EQ(rgb[c], qv);
                    }
                }
            }
    }
}

TEST(Image, GetSetBGR) {
    Point2i res(7, 32);
    pstd::vector<float> rgbPixels = GetFloatPixels(res, 3);

    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        Image image(format, res, {"R", "G", "B"}, ColorEncoding::Linear);
        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x)
                for (int c = 0; c < 3; ++c)
                    image.SetChannel({x, y}, c, rgbPixels[3 * y * res[0] + 3 * x + c]);

        ImageChannelDesc bgrDesc = image.GetChannelDesc({"B", "G", "R"});
        EXPECT_TRUE(bool(bgrDesc));

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x) {
                ImageChannelValues rgb = image.GetChannels({x, y});
                EXPECT_EQ(3, rgb.size());

                ImageChannelValues bgr = image.GetChannels({x, y}, bgrDesc);
                EXPECT_EQ(rgb[0], bgr[2]);
                EXPECT_EQ(rgb[1], bgr[1]);
                EXPECT_EQ(rgb[2], bgr[0]);

                for (int c = 0; c < 3; ++c) {
                    EXPECT_EQ(rgb[c], image.GetChannel({x, y}, c));
                    int offset = 3 * y * res[0] + 3 * x + c;
                    if (format == PixelFormat::U256)
                        EXPECT_LT(std::abs(rgb[c] - Clamp(rgbPixels[offset], 0, 1)),
                                  0.501f / 255.f);
                    else {
                        Float qv = modelQuantization(rgbPixels[offset], format);
                        EXPECT_EQ(rgb[c], qv);
                    }
                }
            }
    }
}

TEST(Image, CopyRectOutBlackBorders) {
    Point2i res(3, 2);
    Bounds2i extent({-2, -1}, {5, 4});
    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        Image image(format, res, {"R", "G", "B", "A"}, ColorEncoding::sRGB);
        for (int y = 0; y < res.y; ++y)
            for (int x = 0; x < res.x; ++x)
                for (int c = 0; c < 4; ++c)
                    image.SetChannel({x, y}, c, Float(1 + 12 * y + 4 * x + c) / 32);

        for (WrapMode2D wrap : {WrapMode2D(WrapMode::Black),
                                WrapMode2D(WrapMode::Black, WrapMode::Repeat),
                                WrapMode2D(WrapMode::Clamp, WrapMode::Black)}) {
            // Include a guard beyond the requested rectangle. Check the next
            // scanline as well as leading, trailing and fully black pixels.
            std::vector<float> pixels(extent.Area() * 4 + 1, -1.f);
            image.CopyRectOut(extent, pstd::MakeSpan(pixels), wrap);
            int i = 0;
            for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                for (int x = extent.pMin.x; x < extent.pMax.x; ++x)
                    for (int c = 0; c < 4; ++c)
                        EXPECT_EQ(pixels[i++], float(image.GetChannel({x, y}, c, wrap)));
            EXPECT_EQ(pixels[i], -1.f);
        }
    }
}

TEST(Image, CopyRectOut) {
    Point2i res(29, 14);

    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        // for (int nc : { 1, 3 }) {
        for (int nc = 1; nc < 4; ++nc) {
            pstd::vector<float> orig = GetFloatPixels(res, nc);

            std::vector<std::string> channelNames = {"A"};
            for (int i = 1; i < nc; ++i)
                channelNames.push_back(std::string(1, 'A' + 1));

            Image image(format, res, channelNames, ColorEncoding::Linear);

            auto origIter = orig.begin();
            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                    for (int c = 0; c < nc; ++c, ++origIter)
                        image.SetChannel({x, y}, c, *origIter);

            Bounds2i extent(Point2i(2, 3), Point2i(5, 10));
            std::vector<float> buf(extent.Area() * nc);

            image.CopyRectOut(extent, pstd::MakeSpan(buf));

            // Iterate through the points in the extent and the buffer
            // together.
            auto bufIter = buf.begin();
            for (auto pIter = begin(extent); pIter != end(extent); ++pIter) {
                for (int c = 0; c < nc; ++c) {
                    ASSERT_FALSE(bufIter == buf.end());
                    EXPECT_EQ(*bufIter, float(image.GetChannel(*pIter, c)));
                    ++bufIter;
                }
            }
        }
    }
}

TEST(Image, CopyRectIn) {
    Point2i res(17, 32);
    RNG rng;

    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        for (int nc = 1; nc < 4; ++nc) {
            pstd::vector<float> orig = GetFloatPixels(res, nc);

            std::vector<std::string> channelNames = {"A"};
            for (int i = 1; i < nc; ++i)
                channelNames.push_back(std::string(1, 'A' + 1));

            Image image(format, res, channelNames, ColorEncoding::Linear);
            auto origIter = orig.begin();
            for (int y = 0; y < res[1]; ++y)
                for (int x = 0; x < res[0]; ++x)
                    for (int c = 0; c < nc; ++c, ++origIter)
                        image.SetChannel({x, y}, c, *origIter);

            Bounds2i extent(Point2i(10, 23), Point2i(17, 28));
            std::vector<float> buf(extent.Area() * nc);
            std::generate(buf.begin(), buf.end(),
                          [&rng]() { return rng.Uniform<Float>(); });

            image.CopyRectIn(extent, buf);

            // Iterate through the points in the extent and the buffer
            // together.
            auto bufIter = buf.begin();
            for (auto pIter = begin(extent); pIter != end(extent); ++pIter) {
                for (int c = 0; c < nc; ++c) {
                    ASSERT_FALSE(bufIter == buf.end());
                    if (format == PixelFormat::U256) {
                        Float err =
                            std::abs(image.GetChannel(*pIter, c) - Clamp(*bufIter, 0, 1));
                        EXPECT_LT(err, 0.501f / 255.f);
                    } else {
                        Float qv = modelQuantization(*bufIter, format);
                        EXPECT_EQ(qv, image.GetChannel(*pIter, c));
                    }
                    ++bufIter;
                }
            }
        }
    }
}

TEST(Image, PfmIO) {
    Point2i res(16, 49);
    pstd::vector<float> rgbPixels = GetFloatPixels(res, 3);

    Image image(rgbPixels, res, {"R", "G", "B"});
    EXPECT_TRUE(image.Write("test.pfm"));
    ImageAndMetadata read = Image::Read("test.pfm");
    EXPECT_EQ(*RGBColorSpace::sRGB, *read.metadata.GetColorSpace());

    EXPECT_EQ(image.Resolution(), read.image.Resolution());
    EXPECT_EQ(PixelFormat::Float, read.image.Format());
    EXPECT_EQ(3, read.image.NChannels());

    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(image.GetChannel({x, y}, c), read.image.GetChannel({x, y}, c));

    EXPECT_TRUE(RemoveFile("test.pfm"));
}

TEST(Image, ExrIO) {
    Point2i res(16, 49);
    pstd::vector<float> rgbPixels = GetFloatPixels(res, 3);

    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        Image image(format, res, {"R", "G", "B"}, ColorEncoding::Linear);
        image.CopyRectIn({{0, 0}, res}, rgbPixels);

        // Check CopyRectIn()
        int offset = 0;
        for (int y = 0; y < res.y; ++y)
            for (int x = 0; x < res.x; ++x)
                for (int c = 0; c < 3; ++c, ++offset) {
                    if (format == PixelFormat::U256)
                        ;
                    else if (format == PixelFormat::Half) {
                        ASSERT_EQ(Float(Half(rgbPixels[offset])),
                                  image.GetChannel({x, y}, c));
                    } else if (format == PixelFormat::Float) {
                        ASSERT_EQ(rgbPixels[offset], image.GetChannel({x, y}, c));
                    }
                }

        ImageMetadata metadata;
        metadata.colorSpace = RGBColorSpace::ACES2065_1;
        EXPECT_TRUE(image.Write("test.exr", metadata));

        ImageAndMetadata read = Image::Read("test.exr");

        EXPECT_EQ(image.Resolution(), read.image.Resolution());
        EXPECT_EQ(*RGBColorSpace::ACES2065_1, *read.metadata.GetColorSpace());
        if (!Is8Bit(format))
            EXPECT_EQ(read.image.Format(), format);

        ImageChannelDesc rgbDesc = read.image.GetChannelDesc({"R", "G", "B"});
        ASSERT_TRUE(bool(rgbDesc));

        for (int y = 0; y < res[1]; ++y)
            for (int x = 0; x < res[0]; ++x) {
                ImageChannelValues v = read.image.GetChannels({x, y}, rgbDesc);
                for (int c = 0; c < 3; ++c)
                    if (Is8Bit(format))
                        EXPECT_EQ(Float(Half(image.GetChannel({x, y}, c))), v[c]);
                    else if (Is16Bit(format))
                        EXPECT_EQ(Float(Half(image.GetChannel({x, y}, c))), v[c]);
                    else
                        EXPECT_EQ(image.GetChannel({x, y}, c), v[c])
                            << " @ (" << x << ", " << y << ", ch " << c << ")";
            }

        EXPECT_TRUE(RemoveFile("test.exr"));
    }
}

TEST(Image, ExrNoMetadata) {
    Point2i res(16, 32);
    pstd::vector<float> rgbPixels = GetFloatPixels(res, 3);
    Image image(rgbPixels, res, {"R", "G", "B"});

    std::string filename = "nometadata.exr";
    ImageMetadata writeMetadata;
    writeMetadata.colorSpace = RGBColorSpace::ACES2065_1;
    EXPECT_TRUE(image.Write(filename, writeMetadata));

    ImageAndMetadata read = Image::Read(filename);
    ImageMetadata &metadata = read.metadata;
    EXPECT_EQ(*RGBColorSpace::ACES2065_1, *metadata.GetColorSpace());

    // All of the metadata should be unset
    EXPECT_FALSE((bool)metadata.renderTimeSeconds);
    EXPECT_FALSE((bool)metadata.cameraFromWorld);
    EXPECT_FALSE((bool)metadata.NDCFromWorld);
    EXPECT_TRUE((bool)metadata.pixelBounds);
    EXPECT_EQ(*metadata.pixelBounds, Bounds2i({0, 0}, res));
    EXPECT_TRUE((bool)metadata.fullResolution);
    EXPECT_EQ(*metadata.fullResolution, res);
    EXPECT_EQ(0, metadata.strings.size());
    EXPECT_EQ(0, metadata.stringVectors.size());

    EXPECT_TRUE(RemoveFile(filename.c_str()));
}

TEST(Image, ExrMetadata) {
    Point2i res(16, 32);
    pstd::vector<float> rgbPixels = GetFloatPixels(res, 3);
    Image image(rgbPixels, res, {"R", "G", "B"});

    std::string filename = "metadata.exr";
    ImageMetadata outMetadata;
    outMetadata.colorSpace = RGBColorSpace::Rec2020;
    outMetadata.renderTimeSeconds = 1234;
    SquareMatrix<4> w2c(3, 1, 4, 1, 5, 9, 2, Pi, 2, 7, 1, 8, 2, 8, 1, std::exp(1.f));
    SquareMatrix<4> w2n(1.5, 2.5, 3.5, 4.75, 5.333, 6.2135, -351.2, -552., 63.2, 47.2, Pi,
                        std::cos(1.f), 0, -14, 6, 1e-10f);
    // Must be the same area as image resolution.
    Bounds2i pb(Point2i(2, 10), Point2i(18, 42));
    Point2i fullRes(1000, 200);
    std::map<std::string, std::vector<std::string>> stringVectors;
    stringVectors["yolo"] = {"foo", "bar"};

    outMetadata.cameraFromWorld = w2c;
    outMetadata.NDCFromWorld = w2n;
    outMetadata.pixelBounds = pb;
    outMetadata.fullResolution = fullRes;
    outMetadata.strings["pbrt"] = "v4";
    outMetadata.stringVectors = stringVectors;
    EXPECT_TRUE(image.Write(filename, outMetadata));

    ImageAndMetadata read = Image::Read(filename);
    ImageMetadata &inMetadata = read.metadata;

    EXPECT_EQ(*RGBColorSpace::Rec2020, *inMetadata.GetColorSpace());

    EXPECT_TRUE((bool)inMetadata.renderTimeSeconds);
    EXPECT_EQ(1234, *inMetadata.renderTimeSeconds);

    EXPECT_TRUE((bool)inMetadata.cameraFromWorld);
    // OpenEXR stores both transforms as M44f even in a double build.
    for (int i = 0; i < 4; ++i)
        for (int j = 0; j < 4; ++j) {
            w2c[i][j] = float(w2c[i][j]);
            w2n[i][j] = float(w2n[i][j]);
        }
    EXPECT_EQ(*inMetadata.cameraFromWorld, w2c);

    EXPECT_TRUE((bool)inMetadata.NDCFromWorld);
    EXPECT_EQ(*inMetadata.NDCFromWorld, w2n);

    EXPECT_TRUE((bool)inMetadata.pixelBounds);
    EXPECT_EQ(*inMetadata.pixelBounds, pb);

    EXPECT_TRUE((bool)inMetadata.fullResolution);
    EXPECT_EQ(*inMetadata.fullResolution, fullRes);

    EXPECT_EQ(1, inMetadata.strings.size());
    EXPECT_EQ("v4", inMetadata.strings["pbrt"]);

    EXPECT_EQ(1, inMetadata.stringVectors.size());
    auto iter = stringVectors.find("yolo");
    EXPECT_TRUE(iter != stringVectors.end());
    EXPECT_EQ("foo", iter->second[0]);
    EXPECT_EQ("bar", iter->second[1]);

    EXPECT_TRUE(RemoveFile(filename.c_str()));
}

TEST(Image, PngYIO) {
    Point2i res(11, 50);
    pstd::vector<uint8_t> rgbPixels = GetU8Pixels(res, 1);

    Image image(rgbPixels, res, {"Y"}, ColorEncoding::sRGB);
    EXPECT_TRUE(image.Write("test.png"));
    ImageAndMetadata read = Image::Read("test.png");

    EXPECT_EQ(image.Resolution(), read.image.Resolution());
    EXPECT_EQ(read.image.Format(), PixelFormat::U256);
    ASSERT_TRUE(read.image.Encoding() != nullptr);

    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            EXPECT_EQ(SRGB8ToLinear(rgbPixels[y * res[0] + x]),
                      read.image.GetChannel({x, y}, 0))
                << " x " << x << ", y " << y << ", orig " << rgbPixels[y * res[0] + x];

    EXPECT_TRUE(RemoveFile("test.png"));
}

TEST(Image, PngRgbIO) {
    Point2i res(11, 50);
    pstd::vector<uint8_t> rgbPixels = GetU8Pixels(res, 3);

    Image image(rgbPixels, res, {"R", "G", "B"}, ColorEncoding::sRGB);
    EXPECT_TRUE(image.Write("test.png"));
    ImageAndMetadata read = Image::Read("test.png");

    EXPECT_EQ(image.Resolution(), read.image.Resolution());
    EXPECT_EQ(read.image.Format(), PixelFormat::U256);
    ASSERT_TRUE(read.image.Encoding() != nullptr);
    // EXPECT_EQ(*read.image.Encoding(), *ColorEncoding::sRGB);
    ASSERT_TRUE((bool)read.metadata.colorSpace);
    ASSERT_TRUE(*read.metadata.colorSpace != nullptr);
    EXPECT_EQ(*RGBColorSpace::sRGB, *read.metadata.GetColorSpace());

    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            for (int c = 0; c < 3; ++c) {
                EXPECT_EQ(SRGB8ToLinear(rgbPixels[c + 3 * (y * res[0] + x)]),
                          image.GetChannel({x, y}, c))
                    << " x " << x << ", y " << y << ", c " << c << ", orig "
                    << rgbPixels[3 * y * res[0] + 3 * x + c];
            }

    EXPECT_TRUE(RemoveFile("test.png"));
}

TEST(Image, PngEmojiIO) {
    Point2i res(11, 50);
    pstd::vector<uint8_t> rgbPixels = GetU8Pixels(res, 3);

    Image image(rgbPixels, res, {"R", "G", "B"}, ColorEncoding::sRGB);
    // trex.png
    const uint8_t fn[] = {0xF0, 0x9F, 0xA6, 0x96, '.', 'p', 'n', 'g', '\0'};
    std::string filename((char *)fn, strlen((char *)fn));
    EXPECT_TRUE(image.Write(filename));
    ImageAndMetadata read = Image::Read(filename);

    EXPECT_EQ(image.Resolution(), read.image.Resolution());
    EXPECT_EQ(read.image.Format(), PixelFormat::U256);
    ASSERT_TRUE(read.image.Encoding() != nullptr);
    // EXPECT_EQ(*read.image.Encoding(), *ColorEncoding::sRGB);
    ASSERT_TRUE((bool)read.metadata.colorSpace);
    ASSERT_TRUE(*read.metadata.colorSpace != nullptr);
    EXPECT_EQ(*RGBColorSpace::sRGB, *read.metadata.GetColorSpace());

    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            for (int c = 0; c < 3; ++c) {
                EXPECT_EQ(SRGB8ToLinear(rgbPixels[c + 3 * (y * res[0] + x)]),
                          image.GetChannel({x, y}, c))
                    << " x " << x << ", y " << y << ", c " << c << ", orig "
                    << rgbPixels[3 * y * res[0] + 3 * x + c];
            }

    EXPECT_TRUE(RemoveFile(filename.c_str()));
}

TEST(Image, QoiRgbIO) {
    Point2i res(11, 50);
    pstd::vector<uint8_t> rgbPixels = GetU8Pixels(res, 3);

    Image image(rgbPixels, res, {"R", "G", "B"}, ColorEncoding::sRGB);
    EXPECT_TRUE(image.Write("test.qoi"));
    ImageAndMetadata read = Image::Read("test.qoi");

    EXPECT_EQ(image.Resolution(), read.image.Resolution());
    EXPECT_EQ(read.image.Format(), PixelFormat::U256);
    ASSERT_TRUE(read.image.Encoding() != nullptr);
    // EXPECT_EQ(*read.image.Encoding(), *ColorEncoding::sRGB);
    ASSERT_TRUE((bool)read.metadata.colorSpace);
    ASSERT_TRUE(*read.metadata.colorSpace != nullptr);
    EXPECT_EQ(*RGBColorSpace::sRGB, *read.metadata.GetColorSpace());

    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            for (int c = 0; c < 3; ++c) {
                EXPECT_EQ(SRGB8ToLinear(rgbPixels[c + 3 * (y * res[0] + x)]),
                          image.GetChannel({x, y}, c))
                    << " x " << x << ", y " << y << ", c " << c << ", orig "
                    << rgbPixels[3 * y * res[0] + 3 * x + c];
            }

    EXPECT_TRUE(RemoveFile("test.qoi"));
}

TEST(Image, QoiRgbaIO) {
    Point2i res(11, 50);
    pstd::vector<uint8_t> rgbPixels = GetU8Pixels(res, 4);

    // Intentionally out of normal order...
    Image image(rgbPixels, res, {"A", "R", "G", "B"}, ColorEncoding::sRGB);
    EXPECT_TRUE(image.Write("test-rgba.qoi"));
    ImageAndMetadata read = Image::Read("test-rgba.qoi");

    EXPECT_EQ(image.Resolution(), read.image.Resolution());
    EXPECT_EQ(read.image.Format(), PixelFormat::U256);
    ASSERT_TRUE(read.image.Encoding() != nullptr);
    // EXPECT_EQ(*read.image.Encoding(), *ColorEncoding::sRGB);
    ASSERT_TRUE((bool)read.metadata.colorSpace);
    ASSERT_TRUE(*read.metadata.colorSpace != nullptr);
    EXPECT_EQ(*RGBColorSpace::sRGB, *read.metadata.GetColorSpace());

    ImageChannelDesc desc = image.GetChannelDesc({"A", "R", "G", "B"});
    ASSERT_TRUE((bool)desc);

    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x) {
            ImageChannelValues v = image.GetChannels({x, y}, desc);
            for (int c = 0; c < 4; ++c) {
                uint8_t raw = rgbPixels[c + 4 * (y * res[0] + x)];
                Float expected = (c == 0) ? (raw / Float(255)) : SRGB8ToLinear(raw);
                EXPECT_EQ(expected, v[c])
                    << " x " << x << ", y " << y << ", c " << c << ", orig " << int(raw);
            }
        }

    EXPECT_TRUE(RemoveFile("test-rgba.qoi"));
}

TEST(Image, SampleSimple) {
    pstd::vector<float> texels = {Float(0), Float(1), Float(0), Float(0)};
    Image zeroOne(texels, {2, 2}, {"Y"});
    PiecewiseConstant2D distrib(zeroOne.GetSamplingDistribution());
    RNG rng;
    for (int i = 0; i < 1000; ++i) {
        Point2f u(rng.Uniform<Float>(), rng.Uniform<Float>());
        Float pdf;
        Point2f p = distrib.Sample(u, &pdf);
        // Due to bilerp on lookup, the non-zero range goes out a bit.
        EXPECT_GE(p.x, 0.5);
        EXPECT_LE(p.y, 0.5);
    }
}

TEST(Image, SampleLinear) {
    int w = 500, h = 500;
    pstd::vector<float> v;
    for (int y = 0; y < h; ++y) {
        Float fy = (y + .5) / h;
        for (int x = 0; x < w; ++x) {
            Float fx = (x + .5) / w;
            // This integrates to 1 over [0,1]^2
            Float f = fx + fy;
            v.push_back(f);
        }
    }

    Image image(v, {w, h}, {"Y"});
    PiecewiseConstant2D distrib(image.GetSamplingDistribution());
    RNG rng;
    for (int i = 0; i < 1000; ++i) {
        Point2f u(rng.Uniform<Float>(), rng.Uniform<Float>());
        Float pdf;
        Point2f p = distrib.Sample(u, &pdf);
        Float f = p.x + p.y;
        // Allow some error since PiecewiseConstant2D uses a piecewise constant
        // sampling distribution.
        EXPECT_LE(std::abs(f - pdf), 3e-3) << u << ", f: " << f << ", pdf: " << pdf;
    }
}

TEST(Image, SampleSinCos) {
    int w = 500, h = 500;
    auto f = [](Point2f p) {
        return std::abs(std::sin(3. * p.x) * Sqr(std::cos(4. * p.y)));
    };
    // Integral of f over [0,1]^2
    Float integral = 1. / 24. * Sqr(std::sin(1.5)) * (8 + std::sin(8.));

    pstd::vector<float> v;
    for (int y = 0; y < h; ++y) {
        Float fy = (y + .5) / h;
        for (int x = 0; x < w; ++x) {
            Float fx = (x + .5) / w;
            v.push_back(f({fx, fy}));
        }
    }

    Image image(v, {w, h}, {"Y"});
    PiecewiseConstant2D distrib(image.GetSamplingDistribution());
    RNG rng;
    for (int i = 0; i < 1000; ++i) {
        Point2f u(rng.Uniform<Float>(), rng.Uniform<Float>());
        Float pdf;
        Point2f p = distrib.Sample(u, &pdf);
        Float fp = f(p);
        // Allow some error since PiecewiseConstant2D uses a piecewise constant
        // sampling distribution.
        EXPECT_LE(std::abs(fp - pdf * integral), .02f)
            << u << ", fp: " << fp << ", pdf: " << pdf;
    }
}

TEST(Image, Wrap2D) {
    pstd::vector<float> texels = {Float(0), Float(1), Float(0), Float(0), Float(0),
                                  Float(0), Float(0), Float(0), Float(0)};
    Image zeroOne(texels, {3, 3}, {"Y"});

    EXPECT_EQ(1, zeroOne.GetChannel({1, -1}, 0, {WrapMode::Clamp, WrapMode::Clamp}));
    EXPECT_EQ(1, zeroOne.GetChannel({1, -1}, 0, {WrapMode::Black, WrapMode::Clamp}));
    EXPECT_EQ(0, zeroOne.GetChannel({1, -1}, 0, {WrapMode::Black, WrapMode::Repeat}));
    EXPECT_EQ(0, zeroOne.GetChannel({1, -1}, 0, {WrapMode::Clamp, WrapMode::Black}));

    EXPECT_EQ(0, zeroOne.GetChannel({1, 3}, 0, {WrapMode::Clamp, WrapMode::Clamp}));
    EXPECT_EQ(0, zeroOne.GetChannel({1, 3}, 0, {WrapMode::Repeat, WrapMode::Clamp}));
    EXPECT_EQ(1, zeroOne.GetChannel({1, 3}, 0, {WrapMode::Black, WrapMode::Repeat}));
    EXPECT_EQ(0, zeroOne.GetChannel({1, 3}, 0, {WrapMode::Clamp, WrapMode::Black}));

    EXPECT_EQ(0.5, zeroOne.BilerpChannel(Point2f(0.5, 0.), 0, WrapMode::Repeat));
    EXPECT_EQ(0.5, zeroOne.BilerpChannel(Point2f(0.5, 0.), 0, WrapMode::Black));
    EXPECT_EQ(1, zeroOne.BilerpChannel(Point2f(0.5, 0.), 0, WrapMode::Clamp));
}

TEST(Image, Select) {
    Point2i res(4, 9);
    pstd::vector<float> pix = GetFloatPixels(res, 4);
    Image image(pix, res, {"A", "B", "G", "R"});

    auto aDesc = image.GetChannelDesc({"A"});
    EXPECT_TRUE(bool(aDesc));
    Image aImage = image.SelectChannels(aDesc);

    EXPECT_EQ(aImage.Resolution(), image.Resolution());
    EXPECT_EQ(1, aImage.NChannels());
    EXPECT_EQ(1, aImage.ChannelNames().size());
    EXPECT_EQ("A", aImage.ChannelNames()[0]);
    for (int y = 0; y < res.y; ++y)
        for (int x = 0; x < res.x; ++x)
            EXPECT_EQ(aImage.GetChannel({x, y}, 0), image.GetChannel({x, y}, 0));

    auto rgDesc = image.GetChannelDesc({"R", "G"});
    EXPECT_TRUE(bool(rgDesc));
    Image rgImage = image.SelectChannels(rgDesc);
    EXPECT_EQ(rgImage.Resolution(), image.Resolution());
    EXPECT_EQ(2, rgImage.NChannels());
    EXPECT_EQ(2, rgImage.ChannelNames().size());
    EXPECT_EQ("R", rgImage.ChannelNames()[0]);
    EXPECT_EQ("G", rgImage.ChannelNames()[1]);
    for (int y = 0; y < res.y; ++y)
        for (int x = 0; x < res.x; ++x) {
            EXPECT_EQ(rgImage.GetChannel({x, y}, 0), image.GetChannel({x, y}, 3));
            EXPECT_EQ(rgImage.GetChannel({x, y}, 1), image.GetChannel({x, y}, 2));
        }
}

///////////////////////////////////////////////////////////////////////////

static std::string inTestDir(const std::string &path) {
    return path;
}

enum class PtexTestFile { Triangle, Quad, TiledHalf };

static std::string MakePtexTestFile(PtexTestFile kind) {
    // Build a Ptex v1 file from its little-endian fields (PtexIO.h).
    // Omit stored MIPs to exercise the reader's dynamic reduction.
    auto le = [](uint64_t value, int bytes = 4) {
        std::string s;
        for (int i = 0; i < bytes; ++i)
            s.push_back(char((value >> (8 * i)) & 255));
        return s;
    };
    auto zip = [](const std::string &raw) {
        std::vector<unsigned char> compressed;
        auto bytes = reinterpret_cast<const unsigned char *>(raw.data());
        EXPECT_EQ(0, lodepng::compress(compressed, bytes, raw.size()));
        return std::string(compressed.begin(), compressed.end());
    };
    // FaceInfo stores log2 dimensions, packed adjacent edges, flags and face IDs.
    const std::string none = le(0xffffffffu);
    bool triangle = kind == PtexTestFile::Triangle;
    bool tiled = kind == PtexTestFile::TiledHalf;
    int count = triangle ? 2 : 1;
    std::string faces;
    if (triangle) {
        // Two triangles share edge 1 of face 0 and edge 2 of face 1.
        std::string face0 = std::string{2, 2, 2 << 2, 0} + none + le(1) + none + none;
        std::string face1 = std::string{2, 2, 1 << 4, 1} + none + none + le(0) + none;
        faces = zip(face0 + face1);
    } else
        faces = zip(std::string{2, 2, 0, 0} + none + none + none + none);

    // FaceDataHeader uses the high two bits for the encoding.
    std::string averages, blocks, data;
    if (tiled) {
        // Four 2x2 tiles. Two are constant, the others contain pairs that
        // average to exactly halfway between consecutive binary16 values.
        std::string constant = le(0x3a00, 2);
        std::string row = le(0x3800, 2) + le(0x3801, 2);
        std::string tile = zip(row + row);
        std::string code = le((1u << 30) | tile.size());
        std::string tiles = zip(le(2) + le(2) + code + code);
        data = le(1, 1) + le(1, 1) + le(tiles.size()) + tiles +
               constant + constant + tile + tile;
        blocks = zip(le((3u << 30) | data.size()));
        averages = zip(le(0x3900, 2));
    } else {
        std::string pixels;
        int sum = 0;
        for (int y = 0; y < 4; ++y)
            for (int x = 0; x < 4; ++x) {
                int value = 29 * x + 7 * y + 13 * x * y;
                sum += value;
                pixels.push_back(char(value));
            }
        std::string constant = triangle ? le(231, 1) : "";
        averages = zip(le(sum / 16, 1) + constant);
        data = zip(pixels);
        blocks = zip(le((1u << 30) | data.size()) + (triangle ? le(1) : ""));
        data += constant;
    }
    std::string level = blocks + data;
    std::string info = le(level.size(), 8) + le(blocks.size()) + le(count);
    // Version, mesh type, data type, no alpha, then the counts and block sizes.
    std::string header = "Ptex" + le(1) + le(triangle ? 0 : 1) + le(tiled ? 2 : 0) + none +
                         le(1, 2) + le(1, 2) + le(count) + le(0) +
                         le(faces.size()) + le(averages.size()) + le(info.size()) +
                         le(0) + le(level.size(), 8) + le(0, 8);
    return header + faces + averages + info + level + le(0, 8);
}

TEST(ImageIO, QuadPtex) {
    for (PtexTestFile kind : {PtexTestFile::Quad, PtexTestFile::TiledHalf}) {
        bool tiled = kind == PtexTestFile::TiledHalf;
        std::string path = inTestDir(tiled ? "quad-tiled.ptx" : "quad-filter.ptx");
        ASSERT_FALSE(FileExists(path));
        ASSERT_TRUE(WriteFileContents(path, MakePtexTestFile(kind)));
        FloatPtexTexture texture(path, ColorEncoding::Linear, 1);
        auto sample = [&](float u, float v, float du, float dv) {
            TextureEvalContext ctx;
            ctx.faceIndex = 0;
            ctx.uv = Point2f(u, v);
            ctx.dudx = du;
            ctx.dvdy = dv;
            ctx.dvdx = ctx.dudy = 0;
            return texture.Evaluate(ctx);
        };
        // Regenerate with the bundled PtexFilter::f_bspline using
        // filter->eval(&value, 0, 1, 0, u, v, du, 0, 0, dv).
        if (tiled) {
            EXPECT_EQ(sample(.25f, .25f, 0, 0), 0x1.7d55fcp-1f);
            EXPECT_EQ(sample(.75f, .75f, .5f, 0), 0x1.02e954p-1f);
            EXPECT_EQ(sample(.75f, .625f, 0, .5f), 0x1.243232p-1f);
        } else {
            EXPECT_EQ(sample(0, 0, 0, 0), 0x1.84679ep-9f);
            EXPECT_EQ(sample(.375f, .375f, .5f, .5f), 0x1.a7e0c4p-3f);
            EXPECT_EQ(sample(.375f, .375f, .7f, .85f), 0x1.e5742ap-3f);
        }
        EXPECT_TRUE(RemoveFile(path));
    }
}

TEST(ImageIO, TrianglePtex) {
    const std::string path = inTestDir("triangle-filter.ptx");
    ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(WriteFileContents(path, MakePtexTestFile(PtexTestFile::Triangle)));
    FloatPtexTexture texture(path, ColorEncoding::Linear, 1);
    auto sample = [&](int face, float u, float v, float ux, float vx, float uy, float vy) {
        TextureEvalContext ctx;
        ctx.faceIndex = face;
        ctx.uv = Point2f(u, v);
        ctx.dudx = ux;
        ctx.dvdx = vx;
        ctx.dudy = uy;
        ctx.dvdy = vy;
        return texture.Evaluate(ctx);
    };
    // Regenerate the values with the bundled PtexFilter::f_bspline by calling
    // filter->eval(&value, 0, 1, face, u, v, ux, vx, uy, vy) on this file.
    EXPECT_NEAR(sample(0, .375f, .375f, 0, 0, 0, 0), .3948425651f, 2e-7f);
    EXPECT_NEAR(sample(0, .375f, .375f, 1, 0, 0, 1), .5765912533f, 2e-7f);
    EXPECT_NEAR(sample(0, .625f, .25f, .7f, .2f, -.25f, .15f), .5567013025f, 2e-7f);
    EXPECT_NEAR(sample(0, .625f, .25f, .7f, -.2f, .25f, .15f), .5260953307f, 2e-7f);
    EXPECT_NEAR(sample(1, .125f, .25f, 0, 0, 0, 0), .8173469901f, 2e-7f);
    EXPECT_NEAR(sample(1, .75f, .125f, 0, 0, 0, 0), 231.f / 255.f, 2e-7f);
    EXPECT_TRUE(RemoveFile(path));
}

TEST(ImageIO, RawDwaChunk) {
    const std::string path = inTestDir("raw-dwa.exr");
    ASSERT_FALSE(FileExists(path));
    for (auto format : {PixelFormat::Half, PixelFormat::Float}) {
        Image image(format, {1, 1}, {"Y"});
        image.SetChannel({0, 0}, 0, .625f);
        ASSERT_TRUE(image.Write(path));
        std::string data = ReadFileContents(path);
        // A single texel cannot shrink, so the one scanline chunk is raw.
        // Change only the header attribute (name, type, 32-bit length, value).
        size_t attr = data.find("compression");
        ASSERT_NE(std::string::npos, attr);
        size_t value = attr + 2 * sizeof("compression") + sizeof(uint32_t);
        ASSERT_LT(value, data.size());
        for (int mode : {8, 9}) {  // DWAA, DWAB
            data[value] = char(mode);
            ASSERT_TRUE(WriteFileContents(path, data));
            auto read = Image::Read(path);
            EXPECT_EQ(.625f, read.image.GetChannel({0, 0}, 0));
        }
        EXPECT_TRUE(RemoveFile(path));
    }
}

TEST(ImageIO, DwaIdctOrder) {
    // OpenEXR 3.1.5, DWAA, a single 8x8 tile, FLOAT Y channel (nonlinear).
    // Y(x, y) = (155 + 10*x + 8*y + 6*x*y) / 512. Both inverse DCT
    // passes affect rounding to half at (5, 6) before conversion to linear.
    static constexpr char bytes[] =
        "v/1\001\002\002\0\0channels\0chlist\0\023\0\0\0Y\0\002\0\0\0\0\0\0\0\001\0\0\0"
        "\001\0\0\0\0compression\0compression\0\001\0\0\0\010dataWindow\0box2i\0\020\0"
        "\0\0\0\0\0\0\0\0\0\0\007\0\0\0\007\0\0\0displayWindow\0box2i\0\020\0\0\0\0\0\0"
        "\0\0\0\0\0\007\0\0\0\007\0\0\0lineOrder\0lineOrder\0\001\0\0\0\0pixelAspectRat"
        "io\0float\0\004\0\0\0\0\0\200?screenWindowCenter\0v2f\0\010\0\0\0\0\0\0\0\0\0"
        "\0\0screenWindowWidth\0float\0\004\0\0\0\0\0\200?tiles\0tiledesc\0\011\0\0\0"
        "\010\0\0\0\010\0\0\0\0\09\001\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\250"
        "\0\0\0\002\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0@\0\0\0\0\0\0\0\012\0"
        "\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\037\0\0\0\0\0\0\0"
        "\001\0\0\0\0\0\0\0\001\0\0\0\0\0\0\0\006\0Y\0\004\002x\332\213\330\371cG\303"
        "\212\004c\207\225\007\3264\250:\250&\254aX\300\240\316\300\0\304\013\031\2261"
        "\3101H\0\241,\303R\206\031\014\012@Q\011 V\0\262\027\260\375\007\252\373\017\0"
        "t\316\020\371x^\223^\015\0\0\343\0\307";
    const std::string path = inTestDir("dwa-idct.exr");
    ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(WriteFileContents(path, std::string(bytes, sizeof(bytes) - 1)));
    auto read = Image::Read(path);
    EXPECT_TRUE(RemoveFile(path));
    EXPECT_EQ(0x1.b1p-1f, read.image.GetChannel({5, 6}, 0));
}

static void TestRoundTrip(const char *fn) {
    Point2i res(16, 29);
    Image image(PixelFormat::Float, res, {"R", "G", "B"});
    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x)
            image.SetChannels({x, y}, {Float(x) / Float(res[0] - 1),
                                       Float(y) / Float(res[1] - 1), Float(-1.5)});

    std::string filename = inTestDir(fn);
    ASSERT_TRUE(image.Write(filename));

    ImageAndMetadata readImage = Image::Read(filename);
    ASSERT_EQ(readImage.image.Resolution(), res);

    ImageChannelDesc rgbDesc = readImage.image.GetChannelDesc({"R", "G", "B"});
    ASSERT_TRUE((bool)rgbDesc);

    for (int y = 0; y < res[1]; ++y)
        for (int x = 0; x < res[0]; ++x) {
            ImageChannelValues rgb = readImage.image.GetChannels({x, y}, rgbDesc);

            for (int c = 0; c < 3; ++c) {
                float wrote = image.GetChannel({x, y}, c);
                float delta = wrote - rgb[c];
                if (HasExtension(filename, "pfm")) {
                    // Everything should come out exact.
                    EXPECT_EQ(0, delta) << filename << ":(" << x << ", " << y
                                        << ") c = " << c << " wrote " << wrote
                                        << ", read " << rgb[c] << ", delta = " << delta;
                } else if (HasExtension(filename, "exr")) {
                    if (c == 2)
                        // -1.5 is exactly representable as a float.
                        EXPECT_EQ(0, delta)
                            << "(" << x << ", " << y << ") c = " << c << " wrote "
                            << wrote << ", read " << rgb[c] << ", delta = " << delta;
                    else
                        EXPECT_LT(std::abs(delta), .001)
                            << filename << ":(" << x << ", " << y << ") c = " << c
                            << " wrote " << wrote << ", read " << rgb[c]
                            << ", delta = " << delta;
                } else {
                    // 8 bit format...
                    if (c == 2)
                        // -1.5 should be clamped to zero.
                        EXPECT_EQ(0, rgb[c])
                            << "(" << x << ", " << y << ") c = " << c << " wrote "
                            << wrote << ", read " << rgb[c] << " (expected 0 back)";
                    else
                        // Allow a fair amount of slop, since there's an sRGB
                        // conversion before quantization to 8-bits...
                        EXPECT_LT(std::abs(delta), .02)
                            << filename << ":(" << x << ", " << y << ") c = " << c
                            << " wrote " << wrote << ", read " << rgb[c]
                            << ", delta = " << delta;
                }
            }
        }

    // Clean up
    EXPECT_TRUE(RemoveFile(filename.c_str()));
}

TEST(ImageIO, RoundTripEXR) {
    TestRoundTrip("out.exr");
}

TEST(ImageIO, RoundTripPFM) {
    TestRoundTrip("out.pfm");
}

TEST(ImageIO, RoundTripPNG) {
    TestRoundTrip("out.png");
}

TEST(ImageIO, RoundTripQOI) {
    TestRoundTrip("out.qoi");
}

TEST(ImageIO, MipBasePreservesByteCodes) {
    for (const char *name : {"linear", "sRGB", "gamma 1.8", "gamma 2.2"}) {
        ColorEncoding enc = ColorEncoding::Get(name, Allocator());
        for (Point2i res : {Point2i(1, 1), Point2i(16, 16), Point2i(1, 256)}) {
            pstd::vector<uint8_t> pixels(res.x * res.y);
            for (int i = 0; i < int(pixels.size()); ++i)
                pixels[i] = uint8_t(i + 1);
            Image img(pixels, res, {"Y"}, enc);
            pstd::pmr::monotonic_buffer_resource storage;
            Allocator alloc = res.x == 1 ? Allocator(&storage) : Allocator();
            auto levels = Image::GeneratePyramid(std::move(img), WrapMode::Repeat, alloc);
            ASSERT_FALSE(levels.empty());
            ASSERT_EQ(res, levels[0].Resolution());
            for (int i = 0; i < int(pixels.size()); ++i) {
                Point2i p(i % res.x, i / res.x);
                EXPECT_EQ(pixels[i], *static_cast<const uint8_t *>(levels[0].RawPointer(p)))
                    << name << " byte " << i;
                if (enc.Is<LinearColorEncoding>())
                    EXPECT_EQ(Float(pixels[i]) / Float(255), levels[0].GetChannel(p, 0));
            }
        }
    }
}

TEST(ImageIO, MipAlphaNormalizationOrder) {
    // The mean is halfway between two alpha codes. Normalizing after
    // summing four bytes at level one changes the level-two code to 122.
    constexpr uint8_t alpha[] = {115, 232, 120, 37, 126, 178, 49, 133,
                                57, 115, 7, 201, 91, 236, 175, 72};
    pstd::vector<uint8_t> pixels(4 * 4 * 4, uint8_t(0));
    for (int i = 0; i < 16; ++i)
        pixels[4 * i + 3] = alpha[i];
    Image img(std::move(pixels), {4, 4}, {"R", "G", "B", "A"}, ColorEncoding::sRGB);
    auto mip = Image::GeneratePyramid(std::move(img), WrapMode::Repeat);
    ASSERT_EQ(3, mip.size());
    EXPECT_EQ(Float(121) / 255, mip[2].GetChannel({0, 0}, 3));
}

TEST(ImageIO, MipHalfFloatAccumulation) {
    // Two consecutive ties in the float image round down. A single
    // rounding after summation in double would increase the final half.
    Image img(PixelFormat::Half, {2, 2}, {"Y"});
    img.SetChannel({0, 0}, 0, 1);
    img.SetChannel({1, 0}, 0, 0x1p-11f);
    img.SetChannel({0, 1}, 0, 0x1p-24f);
    img.SetChannel({1, 1}, 0, 0x1p-24f);
    auto mip = Image::GeneratePyramid(std::move(img), WrapMode::Repeat);
    ASSERT_EQ(2, mip.size());
    EXPECT_EQ(.25f, mip[1].GetChannel({0, 0}, 0));
}

TEST(ImageIO, RGBAAlphaLinear) {
    Point2i res(4, 4);
    pstd::vector<uint8_t> raw(size_t(4 * res.x * res.y), uint8_t(128));
    Image img(raw, res, {"R", "G", "B", "A"}, ColorEncoding::sRGB);

    // R, G, B use sRGB decoding; alpha channel "A" remains linear.
    Float expectedRGB = SRGB8ToLinear(128);
    Float expectedA = 128.f / 255.f;
    EXPECT_NEAR(img.GetChannel({0, 0}, 0), expectedRGB, 1e-5f);
    EXPECT_NEAR(img.GetChannel({0, 0}, 3), expectedA, 1e-5f);
    EXPECT_NEAR(img.BilerpChannel({0.5f, 0.5f}, 0, WrapMode::Repeat), expectedRGB, 1e-5f);
    EXPECT_NEAR(img.BilerpChannel({0.5f, 0.5f}, 3, WrapMode::Repeat), expectedA, 1e-5f);

    ImageChannelValues all = img.GetChannels({1, 2});
    EXPECT_NEAR(all[0], expectedRGB, 1e-5f);
    EXPECT_NEAR(all[3], expectedA, 1e-5f);

    ImageChannelDesc aDesc = img.GetChannelDesc({"A"});
    ASSERT_TRUE((bool)aDesc);
    EXPECT_NEAR(img.GetChannels({1, 2}, aDesc)[0], expectedA, 1e-5f);

    Image aOnly = img.SelectChannels(aDesc);
    EXPECT_NEAR(aOnly.GetChannel({1, 2}, 0), expectedA, 1e-5f);

    Image flt = img.ConvertToFormat(PixelFormat::Float);
    EXPECT_NEAR(flt.GetChannel({1, 2}, 0), expectedRGB, 1e-5f);
    EXPECT_NEAR(flt.GetChannel({1, 2}, 3), expectedA, 1e-5f);

    Image rt8 = flt.ConvertToFormat(PixelFormat::U256, ColorEncoding::sRGB);
    EXPECT_NEAR(rt8.GetChannel({1, 2}, 0), expectedRGB, 1e-2f);
    EXPECT_NEAR(rt8.GetChannel({1, 2}, 3), expectedA, 1e-2f);

    std::vector<float> rect(4 * res.x * res.y);
    img.CopyRectOut({{0, 0}, res}, rect);
    EXPECT_NEAR(rect[0], expectedRGB, 1e-5f);
    EXPECT_NEAR(rect[3], expectedA, 1e-5f);

    pstd::vector<Image> pyr = Image::GeneratePyramid(img, WrapMode::Repeat);
    ASSERT_GE(pyr.size(), 2u);
    EXPECT_NEAR(pyr.back().GetChannel({0, 0}, 0), expectedRGB, 1e-2f);
    EXPECT_NEAR(pyr.back().GetChannel({0, 0}, 3), expectedA, 1e-2f);

    // Float RGBA round-trip through PNG and QOI preserves linear alpha.
    // Use >256 unique colors so lodepng writes LCT_RGBA rather than LCT_PALETTE.
    Point2i rtRes(20, 20);
    Image fimg(PixelFormat::Float, rtRes, {"R", "G", "B", "A"});
    for (int y = 0; y < rtRes.y; ++y)
        for (int x = 0; x < rtRes.x; ++x)
            fimg.SetChannels({x, y}, {Float(x) / (rtRes.x - 1),
                                      Float(y) / (rtRes.y - 1), 0.75f, 0.5f});

    for (const char *fn : {"rgba_alpha_linear.png", "rgba_alpha_linear.qoi"}) {
        std::string path = inTestDir(fn);
        ASSERT_TRUE(fimg.Write(path));
        ImageAndMetadata rd = Image::Read(path);
        ASSERT_EQ(rd.image.NChannels(), 4);
        EXPECT_NEAR(rd.image.GetChannel({10, 10}, 0), 10.f / 19.f, 0.02f);
        EXPECT_NEAR(rd.image.GetChannel({10, 10}, 3), 0.5f, 0.01f);
        EXPECT_TRUE(RemoveFile(path.c_str()));
    }
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(Image, BilerpV4Order) {
    auto bf = [](uint32_t h) {
        float f;
        std::memcpy(&f, &h, sizeof(f));
        return f;
    };
    auto fb = [](float f) {
        uint32_t h;
        std::memcpy(&h, &f, sizeof(h));
        return h;
    };
    Point2f uv(bf(0x3f1c84a8u), bf(0x3ef70e00u));
    pstd::vector<float> px = {bf(0x3f7b74c6u), bf(0x3f7b74c6u), bf(0x3f3ce7b5u),
                              bf(0x3f391a26u)};
    Image im(px, {2, 2}, {"Y"});
    EXPECT_EQ(fb(im.BilerpChannel(uv, 0, WrapMode::Clamp)), 0x3f5d1686u);

    pstd::vector<float> px3 = {
        bf(0x3f7b74c6u), bf(0x3f3ce7b5u), bf(0x3f391a26u),
        bf(0x3f7b74c6u), bf(0x3f391a26u), bf(0x3f7b74c6u),
        bf(0x3f3ce7b5u), bf(0x3f7b74c6u), bf(0x3f391a26u),
        bf(0x3f391a26u), bf(0x3f3ce7b5u), bf(0x3f7b74c6u),
    };
    Image im3(px3, {2, 2}, {"R", "G", "B"});
    ImageChannelValues rgb = im3.Bilerp(uv, WrapMode::Clamp);
    EXPECT_EQ(fb(rgb[0]), 0x3f5d1686u);
    EXPECT_EQ(fb(rgb[1]), 0x3f437f98u);
    EXPECT_EQ(fb(rgb[2]), 0x3f69100eu);
    RGB rgbFast = im3.BilerpRGB(uv, WrapMode::Clamp);
    EXPECT_EQ(fb(rgbFast.r), 0x3f5d1686u);
    EXPECT_EQ(fb(rgbFast.g), 0x3f437f98u);
    EXPECT_EQ(fb(rgbFast.b), 0x3f69100eu);
}
#endif

TEST(MIPMap, DisplacementBilinearOrder) {
    // Geometry uses v4 BilerpChannel order even for an EWA texture with
    // zero derivatives. Rounding a displacement changes adjacent normals.
    for (auto filter : {FilterFunction::EWA, FilterFunction::Bilinear,
                        FilterFunction::Trilinear, FilterFunction::Point}) {
        pstd::vector<uint8_t> pixels = {21, 141, 202, 106};
        Image image(pixels, {2, 2}, {"Y"}, ColorEncoding::sRGB);
        MIPMapFilterOptions opts;
        opts.filter = filter;
        MIPMap mip(std::move(image), RGBColorSpace::sRGB, WrapMode::Repeat, Allocator(),
                   opts);
        Point2f st(0.5f, 0.453125f);
        Vector2f zero(0, 0), dx(2, 0), dy(0, 2);
        const Image &level = mip.GetLevel(0);
        Float expected = 0.296875f * level.GetChannel({0, 0}, 0) +
                         0.296875f * level.GetChannel({1, 0}, 0) +
                         0.203125f * level.GetChannel({0, 1}, 0) +
                         0.203125f * level.GetChannel({1, 1}, 0);
        if (filter == FilterFunction::Point)
            expected = level.GetChannel({1, 0}, 0);
        EXPECT_EQ(mip.Filter<Float>(st, zero, zero), expected);
        EXPECT_EQ(mip.Filter<Float>(st, dx, dy), mip.GetLevel(1).GetChannel({0, 0}, 0));
    }
}

TEST(MIPMap, ScalarTextureBilinearOrder) {
    pstd::vector<uint8_t> pixels;
    for (int i = 0; i < 48; ++i)
        pixels.push_back(uint8_t((i * 37 + 11) % 256));
    Image image(pixels, {4, 4}, {"R", "G", "B"}, ColorEncoding::sRGB);
    MIPMapFilterOptions opts;
    opts.filter = FilterFunction::Bilinear;
    MIPMap mip(std::move(image), RGBColorSpace::sRGB, WrapMode::Repeat, Allocator(),
               opts);
    // A bump map has nonzero derivatives. Width 0.625 selects level 1.
    const Image &im = mip.GetLevel(1);
    for (int i = 1; i < 16; ++i) {
        Float u = Float(i) / 16, v = Float(7) / 16;
        Point2f st((u + 0.5f) / 2, (v + 0.5f) / 2);
        Float sum = 0;
        for (int c = 0; c < 3; ++c)
            sum += (1 - u) * (1 - v) * im.GetChannel({0, 0}, c) +
                   u * (1 - v) * im.GetChannel({1, 0}, c) +
                   (1 - u) * v * im.GetChannel({0, 1}, c) +
                   u * v * im.GetChannel({1, 1}, c);
        EXPECT_EQ(mip.Filter<Float>(st, {0.3125f, 0}, {0, 0.1f}), sum / 3);
    }
}

TEST(ImageIO, TexturePNGSourceAlpha) {
    const std::string path = inTestDir("texture-source-alpha.png");
    ASSERT_FALSE(FileExists(path));
    for (auto type : {LCT_GREY, LCT_RGB, LCT_GREY_ALPHA, LCT_RGBA}) {
        // A 16-bit key can distinguish two values that round to the same half.
        // Likewise alpha 65534 rounds to opaque but still selects the scalar channel.
        LodePNGState state;
        lodepng_state_init(&state);
        state.encoder.auto_convert = 0;
        auto &color = state.info_png.color;
        color = lodepng_color_mode_make(type, 16);
        bool keyed = !lodepng_is_alpha_type(&color);
        color.key_defined = keyed;
        color.key_r = color.key_g = color.key_b = 65535;
        state.info_raw = color;
        int nc = lodepng_get_channels(&color);
        unsigned char pixels[16];
        std::fill_n(pixels, 4 * nc, 255);
        pixels[4 * nc - 1] = 254;
        unsigned char *png = nullptr;
        size_t size = 0;
        unsigned error = lodepng_encode(&png, &size, pixels, 2, 1, &state);
        lodepng_state_cleanup(&state);
        ASSERT_EQ(0, error);
        std::string contents(png, png + size);
        free(png);
        ASSERT_TRUE(WriteFileContents(path, contents));
        Image image = Image::ReadTexture(path, Allocator(), ColorEncoding::Linear).image;
        EXPECT_TRUE(RemoveFile(path));
        int alpha = type == LCT_GREY || type == LCT_GREY_ALPHA ? 1 : 3;
        ASSERT_EQ(alpha + 1, image.NChannels());
        EXPECT_EQ(image.GetChannel({0, 0}, alpha), keyed ? 0 : 1);
        EXPECT_EQ(image.GetChannel({1, 0}, alpha), 1);
    }
}

TEST(ImageTexture, ScaleAfterImageEvaluation) {
    std::string path = inTestDir("scale-after-image.exr");
    ASSERT_FALSE(FileExists(path));
    Image source(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
    source.SetChannels({0, 0}, {1, 0, 0});
    ASSERT_TRUE(source.Write(path));

    Allocator alloc;
    UVMapping uv;
    TextureMapping2D map(&uv);
    MIPMapFilterOptions opts;
    opts.filter = FilterFunction::Point;
    FloatImageTexture image(map, path, opts, WrapMode::Clamp, 1.5f, true,
                            ColorEncoding::Linear, alloc);
    EXPECT_TRUE(RemoveFile(path));

    ParsedParameter tex(FileLoc{}), scale(FileLoc{});
    tex.type = scale.type = "texture";
    tex.name = "tex";
    scale.name = "scale";
    tex.AddString("base");
    scale.AddString("factor");
    ParameterDictionary dict({&tex, &scale}, RGBColorSpace::sRGB);
    NamedTextures named;
    TextureParameterDictionary params(&dict, &named);
    Transform identity;
    auto product = [&](FloatTexture a, FloatTexture b) {
        named.floatTextures["base"] = a;
        named.floatTextures["factor"] = b;
        return FloatScaledTexture::Create(identity, params, nullptr, alloc);
    };
    BasicTextureEvaluator basic;
    TextureEvalContext ctx{};
    ctx.uv = Point2f(.5f, .5f);
    auto lambda = SampledWavelengths::SampleUniform(.25f);
    Float original = image.Evaluate(ctx);
    EXPECT_EQ(original, .5f);

    for (Float k : {Float(0), Float(2), Float(-.5f)}) {
        FloatConstantTexture factor(k);
        FloatBilerpTexture varying(map, k, k, k, k);
        FloatTexture result = product(&image, &factor);
        FloatTexture reversed = product(&factor, &image);
        EXPECT_EQ(result.Evaluate(ctx), original * k);
        EXPECT_EQ(reversed.Evaluate(ctx), original * k);
        EXPECT_EQ(product(&image, &varying).Evaluate(ctx), original * k);
        EXPECT_EQ(product(&varying, &image).Evaluate(ctx), original * k);
        ASSERT_TRUE(basic.CanEvaluate({result, reversed}, {}));
        EXPECT_EQ(basic(result, ctx), original * k);
        EXPECT_EQ(basic(reversed, ctx), original * k);

        for (auto type : {SpectrumType::Albedo, SpectrumType::Unbounded,
                          SpectrumType::Illuminant}) {
            // All views share one MIPMap, including the inverted scalar above.
            SpectrumImageTexture color(map, path, opts, WrapMode::Clamp, 1.5f,
                                       type != SpectrumType::Albedo,
                                       ColorEncoding::Linear, type, alloc);
            named.albedoSpectrumTextures["base"] = &color;
            named.unboundedSpectrumTextures["base"] = &color;
            named.illuminantSpectrumTextures["base"] = &color;
            named.floatTextures["factor"] = &factor;
            auto fixed = SpectrumScaledTexture::Create(identity, params, type, nullptr, alloc);
            named.floatTextures["factor"] = &varying;
            auto dynamic = SpectrumScaledTexture::Create(identity, params, type, nullptr, alloc);
            auto expected = color.Evaluate(ctx, lambda) * k;
            ASSERT_TRUE(basic.CanEvaluate({}, {fixed}));
            EXPECT_FALSE(basic.CanEvaluate({}, {dynamic}));
            auto a = fixed.Evaluate(ctx, lambda);
            auto b = dynamic.Evaluate(ctx, lambda);
            auto c = basic(fixed, ctx, lambda);
            for (int i = 0; i < NSpectrumSamples; ++i) {
                EXPECT_EQ(a[i], expected[i]);
                EXPECT_EQ(b[i], expected[i]);
                EXPECT_EQ(c[i], expected[i]);
            }
        }
    }

    FloatConstantTexture a(.1f), b(3.f), c(.7f), one(1);
    FloatTexture nested = product(&c, product(product(&image, &a), &b));
    ASSERT_TRUE(basic.CanEvaluate({nested}, {}));
    EXPECT_EQ(basic(nested, ctx), original * Float(.1f) * 3 * Float(.7f));
    EXPECT_EQ(nested.Evaluate(ctx), basic(nested, ctx));
    EXPECT_TRUE(product(&one, &image) == FloatTexture(&image));
    EXPECT_TRUE(product(&image, &one) == FloatTexture(&image));
    EXPECT_EQ(image.Evaluate(ctx), original);
}

TEST(ImageIO, TextureAlphaAndExplicitChannels) {
    const std::string path = inTestDir("texture-channels.exr");
    ASSERT_FALSE(FileExists(path));
    for (PixelFormat format : {PixelFormat::Half, PixelFormat::Float})
        for (bool rgb : {false, true})
            for (bool opaque : {false, true}) {
                // Alpha leads the source channels. Only the final texel
                // distinguishes the two images.
                std::vector<std::string> names = rgb
                    ? std::vector<std::string>{"A", "B", "G", "R"}
                    : std::vector<std::string>{"A", "Y"};
                Image source(format, {2, 1}, names);
                for (int x = 0; x < 2; ++x) {
                    source.SetChannel({x, 0}, 0, x == 0 || opaque ? 1 : 0.75f);
                    source.SetChannel({x, 0}, 1, rgb ? 0.625f : 0.125f);
                    if (rgb) {
                        source.SetChannel({x, 0}, 2, 0.375f);
                        source.SetChannel({x, 0}, 3, 0.125f);
                    }
                }
                ASSERT_TRUE(source.Write(path));
                Image original = Image::Read(path).image;
                Image image = Image::ReadTexture(path, Allocator(), nullptr).image;
                EXPECT_TRUE(RemoveFile(path));

                // Ordinary reads must keep explicitly requested channels,
                // even if the texture loader can discard a constant alpha.
                ASSERT_EQ(original.NChannels(), int(names.size()));
                ImageChannelDesc alpha = original.GetChannelDesc({"A"});
                ASSERT_TRUE(bool(alpha));
                EXPECT_EQ(original.GetChannels({1, 0}, alpha)[0], opaque ? 1 : 0.75f);
                ASSERT_EQ(image.NChannels(), int(names.size()) - int(opaque));
                EXPECT_EQ(image.GetChannel({0, 0}, 0), 0.125f);
                if (!opaque)
                    EXPECT_EQ(image.GetChannel({0, 0}, image.NChannels() - 1), 1);

                MIPMapFilterOptions opts;
                opts.filter = FilterFunction::Point;
                MIPMap mip(std::move(image), RGBColorSpace::sRGB, WrapMode::Clamp,
                           Allocator(), opts);
                Float base = rgb ? 0.375f : 0.125f;
                EXPECT_EQ(mip.Filter<Float>({0.25f, 0.5f}, {}, {}), opaque ? base : 1);
                EXPECT_EQ(mip.Filter<Float>({0.75f, 0.5f}, {}, {}), opaque ? base : 0.75f);
                EXPECT_EQ(mip.Filter<Float>({0.5f, 0.5f}, {2, 0}, {0, 2}),
                          opaque ? base : 0.875f);
            }
}

TEST(MIPMap, EWALookupPrecision) {
    pstd::vector<uint8_t> pixels = {0, 255, 0, 0};
    Image image(pixels, {2, 2}, {"Y"}, ColorEncoding::Linear);
    MIPMap mip(std::move(image), RGBColorSpace::sRGB, WrapMode::Repeat, Allocator(),
               MIPMapFilterOptions{});
    auto sample = [&](Float s) {
        return mip.Filter<Float>({s, .25f}, {1.f / 128, 0}, {0, 1.f / 256});
    };

    // Only two taps contribute, with indices (0, 124) and (21, 43).
    // MPFR rounded each step of w[i] = exp(-2 * (i / 127)) - exp(-2)
    // and w[right] / (w[left] + w[right]) at the renderer precision.
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(sample(33.f / 128), 0.0075150877293976076);
    EXPECT_EQ(sample(117.f / 256), 0.38995629063229104);
#else
    EXPECT_EQ(sample(33.f / 128), 0.00751507981f);
    EXPECT_EQ(sample(117.f / 256), 0.389956325f);
#endif
}

TEST(MIPMap, ScalarChannelsAcrossFilters) {
    for (const auto &names : {std::vector<std::string>{"Y"},
                              std::vector<std::string>{"Y", "A"},
                              std::vector<std::string>{"R", "G", "B"},
                              std::vector<std::string>{"R", "G", "B", "A"}}) {
        bool rgb = names.size() >= 3, alpha = names.back() == "A";
        Image image(PixelFormat::Float, {8, 8}, names);
        Image scalar(PixelFormat::Float, {8, 8}, {"Y"});
        for (int y = 0; y < 8; ++y)
            for (int x = 0; x < 8; ++x) {
                Point2i p(x, y);
                Float a = (x + 2 * y) % 3 == 0 ? 1 : 0.75f;
                Float r = (x + 3 * y) % 5 * 0.0625f;
                image.SetChannel(p, 0, r);
                if (rgb) {
                    image.SetChannel(p, 1, r + 0.25f);
                    image.SetChannel(p, 2, r + 0.5f);
                }
                if (alpha)
                    image.SetChannel(p, int(names.size()) - 1, a);
                scalar.SetChannel(p, 0, alpha ? a : (rgb ? r + 0.25f : r));
            }
        EXPECT_EQ(image.HasNonOpaqueAlpha(), alpha);
        for (FilterFunction filter : {FilterFunction::Point, FilterFunction::Bilinear,
                                      FilterFunction::Trilinear, FilterFunction::EWA}) {
            MIPMapFilterOptions opts;
            opts.filter = filter;
            MIPMap mip(image, RGBColorSpace::sRGB, WrapMode::Repeat, Allocator(), opts);
            MIPMap mono(scalar, RGBColorSpace::sRGB, WrapMode::Repeat, Allocator(), opts);
            for (Float d : {0.f, 0.0625f, 0.1875f, 0.75f, 2.f}) {
                Vector2f dx(d, 0), dy(0, d * 0.5f);
                Point2f st(0.3125f, 0.6875f);
                EXPECT_NEAR(mip.Filter<Float>(st, dx, dy), mono.Filter<Float>(st, dx, dy),
                            2e-6);
                RGB c = mip.Filter<RGB>(st, dx, dy);
                EXPECT_NEAR(c.g - c.r, rgb ? 0.25f : 0.f, 2e-6);
                EXPECT_NEAR(c.b - c.r, rgb ? 0.5f : 0.f, 2e-6);
            }
        }
    }
}

TEST(MIPMap, TrilinearBetweenLevelsZeroAndOne) {
    Image image(PixelFormat::Float, Point2i(4, 1), {"Y"});
    for (int x = 0; x < 4; ++x)
        image.SetChannel({x, 0}, 0, Float(x * x));
    MIPMapFilterOptions opts;
    opts.filter = FilterFunction::Trilinear;
    MIPMap mip(image, RGBColorSpace::sRGB, WrapMode::Clamp, Allocator(), opts);
    ASSERT_EQ(mip.Levels(), 3);
    Point2f st(0.3f, 0.5f);
    auto bilerp = [&](int lvl) {
        return mip.GetLevel(lvl).BilerpChannel(st, 0, WrapMode::Clamp);
    };
    auto dAt = [](Float level) {
        return Vector2f(std::pow(Float(2), level - Float(2)) / Float(2), Float(0));
    };
    EXPECT_NEAR(mip.Filter<Float>(st, dAt(1.5f), dAt(1.5f)),
                Lerp(0.5f, bilerp(1), bilerp(2)), 1e-5f);
    EXPECT_NEAR(mip.Filter<Float>(st, dAt(0.5f), dAt(0.5f)),
                Lerp(0.5f, bilerp(0), bilerp(1)), 1e-5f);
    EXPECT_EQ(mip.Filter<Float>(st, dAt(0.f), dAt(0.f)), bilerp(0));
    EXPECT_EQ(mip.Filter<Float>(st, dAt(-0.5f), dAt(-0.5f)), bilerp(0));
}

TEST(ImageIO, WriteFailureAndRetry) {
    auto id = std::chrono::steady_clock::now().time_since_epoch().count();
    Image image(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
    image.SetChannels({0, 0}, {1, 0, 0});
    for (const char *ext : {"pfm", "png", "qoi", "exr"}) {
        std::string path = inTestDir(StringPrintf("image-retry-%d.%s", id, ext));
        ASSERT_FALSE(FileExists(path));
        struct Cleanup {
            const std::string &path;
            ~Cleanup() { RemoveFile(path); }
        } cleanup{path};

        // A regular file cannot be the parent directory of the output.
        ASSERT_TRUE(WriteFileContents(path, "keep"));
        std::string child = path + "/child." + ext;
        EXPECT_FALSE(image.Write(child));
        if (HasExtension(path, "qoi")) {
            // The encoder rejects empty images before opening the output.
            Image empty(PixelFormat::Float, {1, 0}, {"R", "G", "B"});
            EXPECT_FALSE(empty.Write(path));
        }
        EXPECT_EQ("keep", ReadFileContents(path));
        ASSERT_TRUE(RemoveFile(path));

        // Every encoder must preserve the cause of a missing parent directory.
        errno = 0;
        bool saved = image.Write(child);
        int error = errno;
        EXPECT_FALSE(saved);
        EXPECT_EQ(ENOENT, error);

        // A failed preview must not poison later previews or the final output.
        ASSERT_TRUE(image.Write(path));
        ASSERT_TRUE(RemoveFile(path));
        image.WriteOrExit(path);
        ASSERT_TRUE(FileExists(path));
        auto read = Image::Read(path);
        ASSERT_EQ(Point2i(1, 1), read.image.Resolution());
        auto desc = read.image.GetChannelDesc({"R", "G", "B"});
        ASSERT_TRUE(bool(desc));
        auto rgb = read.image.GetChannels({0, 0}, desc);
        EXPECT_EQ(1, rgb[0]);
        EXPECT_EQ(0, rgb[1]);
        EXPECT_EQ(0, rgb[2]);
    }
}

TEST(Image, WritePFMNonRGBFailsCleanly) {
    for (auto channels : {std::vector<std::string>{"Y"},
                          std::vector<std::string>{"R", "G", "B", "A"}}) {
        std::string path =
            inTestDir(channels.size() == 1 ? "nonrgb_1ch.pfm" : "nonrgb_4ch.pfm");
        RemoveFile(path.c_str());
        Image img(PixelFormat::Float, Point2i(2, 2), channels);
        EXPECT_FALSE(img.Write(path));
        EXPECT_FALSE(FileExists(path));
    }
}

TEST(Image, JointBilateralFilterExact) {
    Image img(PixelFormat::Float, Point2i(5, 1), {"Y", "G"});
    const Float gVals[5] = {0, 0, 0, 10, 10};
    for (int x = 0; x < 5; ++x) {
        Float vals[2] = {Float(x), gVals[x]};
        img.SetChannels({x, 0}, vals);
    }
    ImageChannelDesc toFilter = img.GetChannelDesc({"Y"});
    ImageChannelDesc joint = img.GetChannelDesc({"G"});
    Float xySigma[2] = {1.f, 1.f};
    ImageChannelValues jointSigma(1, Float(1));
    Image filtered = img.JointBilateralFilter(toFilter, 2, xySigma, joint, jointSigma);
    ASSERT_EQ(filtered.Resolution(), Point2i(5, 1));
    ASSERT_EQ(filtered.NChannels(), 1);
    double wSum = 0, vSum = 0;
    for (int dx = -1; dx < 2; ++dx) {
        int xx = 2 + dx;
        double w = double(Gaussian(std::abs(dx), 0, 1)) * double(Gaussian(0, 0, 1)) *
                   double(Gaussian(gVals[xx], 0, 1));
        wSum += w;
        vSum += w * xx;
    }
    EXPECT_NEAR(filtered.GetChannel({2, 0}, 0), Float(vSum / wSum), 1e-5f);

    Image constImg(PixelFormat::Float, Point2i(5, 3), {"Y", "G"});
    for (int y = 0; y < 3; ++y)
        for (int x = 0; x < 5; ++x) {
            Float vals[2] = {Float(3.5), Float(x * 2 + y)};
            constImg.SetChannels({x, y}, vals);
        }
    Image constFiltered =
        constImg.JointBilateralFilter(toFilter, 2, xySigma, joint, jointSigma);
    for (int y = 0; y < 3; ++y)
        for (int x = 0; x < 5; ++x)
            EXPECT_NEAR(constFiltered.GetChannel({x, y}, 0), Float(3.5), 1e-5f);
}

TEST(MIPMap, ResizeOneAxisKeepsBothFilterPasses) {
    // The unchanged axis still goes through the four-tap float filter.
    // Skipping either pass changes the following point lookup by one ULP.
    float data[] = {.25f, .75f, .5f, 1.f, 0.f, .125f};
#ifdef PBRT_FLOAT_AS_DOUBLE
    const uint64_t expected[] = {0x3fcf0f76c0000000ULL, 0x3fcac6e960000000ULL};
#else
    const uint32_t expected[] = {0x3e787bb3u, 0x3e563749u};
#endif
    for (int vertical = 0; vertical < 2; ++vertical) {
        Point2i resolution = vertical ? Point2i(2, 3) : Point2i(3, 2);
        Image image(PixelFormat::Float, resolution, {"Y"});
        image.CopyRectIn(Bounds2i({0, 0}, resolution), data);
        MIPMapFilterOptions options;
        options.filter = FilterFunction::Point;
        MIPMap mip(std::move(image), RGBColorSpace::sRGB, WrapMode::Repeat, {}, options);
        EXPECT_EQ(vertical ? Point2i(2, 4) : Point2i(4, 2), mip.LevelResolution(0));
        Float value = mip.Filter<Float>({.125, .125}, {}, {});
        EXPECT_EQ(expected[vertical], FloatToBits(value));
    }
}

TEST(Image, NonPowerOfTwoPyramidAveragesChildren) {
    Image image(PixelFormat::Float, {5, 3}, {"Y"});
    for (int y = 0; y < 3; ++y)
        for (int x = 0; x < 5; ++x)
            image.SetChannel({x, y}, 0, (x * x + 2 * y + 1) / 16.f);
    auto pyramid = Image::GeneratePyramid(std::move(image), WrapMode::Clamp);
    ASSERT_EQ(4u, pyramid.size());
    EXPECT_EQ(Point2i(8, 4), pyramid[0].Resolution());
    EXPECT_EQ(Point2i(1, 1), pyramid[3].Resolution());
    for (int level = 1; level < 4; ++level) {
        const auto &parent = pyramid[level], &child = pyramid[level - 1];
        for (Point2i pixel : Bounds2i({0, 0}, parent.Resolution())) {
            double sum = 0;
            for (int dy = 0; dy < 2; ++dy)
                for (int dx = 0; dx < 2; ++dx) {
                    int x = std::min(2 * pixel.x + dx, child.Resolution().x - 1);
                    int y = std::min(2 * pixel.y + dy, child.Resolution().y - 1);
                    sum += child.GetChannel({x, y}, 0);
                }
            EXPECT_NEAR(sum / 4, parent.GetChannel(pixel, 0), 1e-6);
        }
    }
}

TEST(Image, ChannelErrorsMatchReorderedReference) {
    Image image(PixelFormat::Float, {2, 1}, {"R", "G", "B"});
    Image reference(PixelFormat::Float, {2, 1}, {"G", "B", "R"});
    float rgb[] = {2, 1, 0, 3, 2, 5};
    float gbr[] = {1, 1, 4, 4, 2, 2};
    image.CopyRectIn(Bounds2i({0, 0}, {2, 1}), rgb);
    reference.CopyRectIn(Bounds2i({0, 0}, {2, 1}), gbr);
    auto desc = image.AllChannelsDesc();
    EXPECT_TRUE(desc.IsIdentity());
    Image absolute, squared, relative;
    auto mae = image.MAE(desc, reference, &absolute);
    auto mse = image.MSE(desc, reference, &squared);
    auto mrse = image.MRSE(desc, reference, &relative);
    for (int c = 0; c < 3; ++c) {
        double a = 0, b = 0, r = 0;
        for (int x = 0; x < 2; ++x) {
            double ref = gbr[x * 3 + (c + 2) % 3];
            double error = std::abs(rgb[x * 3 + c] - ref);
            a += error;
            b += error * error;
            double relativeError = error * error / ((ref + .01) * (ref + .01));
            r += relativeError;
            EXPECT_EQ(error, absolute.GetChannel({x, 0}, c));
            EXPECT_EQ(error * error, squared.GetChannel({x, 0}, c));
            EXPECT_NEAR(relativeError, relative.GetChannel({x, 0}, c), 1e-6);
        }
        EXPECT_EQ(a / 2, mae[c]);
        EXPECT_EQ(b / 2, mse[c]);
        EXPECT_NEAR(r / 2, mrse[c], 1e-6);
    }
    auto selection = image.GetChannelDesc({"B", "G", "R"});
    auto subset = image.Average(selection);
    auto errors = image.MSE(selection, reference);
    EXPECT_EQ(2.5, subset[0]);
    EXPECT_EQ(1.5, subset[1]);
    EXPECT_EQ(2.5, subset[2]);
    EXPECT_EQ(5, errors[0]);
    EXPECT_EQ(2, errors[1]);
    EXPECT_EQ(2.5, errors[2]);
}

TEST(Image, GaussianBlurSelectedChannels) {
    Image image(PixelFormat::Float, {5, 5}, {"R", "G", "B"});
    for (Point2i p : Bounds2i({0, 0}, {5, 5})) {
        image.SetChannel(p, 0, p == Point2i(2, 2) ? 1 : 0);
        image.SetChannel(p, 1, 17);
        image.SetChannel(p, 2, 3);
    }
    auto blurred = image.GaussianFilter(image.GetChannelDesc({"B", "R"}), 1, 1);
    ASSERT_EQ(2, blurred.NChannels());
    EXPECT_TRUE(blurred.GetChannelDesc({"B", "R"}).IsIdentity());
    double weight = std::exp(-.5), sum = 1 + 2 * weight;
    for (Point2i p : Bounds2i({0, 0}, {5, 5})) {
        int x = std::abs(p.x - 2), y = std::abs(p.y - 2);
        double expected = x > 1 || y > 1
                              ? 0
                              : (x ? weight : 1) * (y ? weight : 1) / (sum * sum);
        EXPECT_NEAR(3, blurred.GetChannel(p, 0), 1e-6);
        EXPECT_NEAR(expected, blurred.GetChannel(p, 1), 1e-6);
    }
}

TEST(Image, OddRowsKeepEncodingAndReorderedAlpha) {
    // More than 4096 pixels with an odd stride exercise row splitting and
    // the tail of packed RGBA-to-RGB copies. Each channel spans all byte codes.
    Point2i res(67, 63);
    auto code = [&](Point2i p, int c) {
        return uint8_t(p.x + res.x * p.y + 53 * c);
    };
    pstd::vector<uint8_t> bytes;
    for (Point2i p : Bounds2i({0, 0}, res))
        for (int c = 0; c < 4; ++c)
            bytes.push_back(code(p, c));
    Image source(std::move(bytes), res, {"R", "G", "B", "A"}, ColorEncoding::sRGB);
    for (auto format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        Image image = source.ConvertToFormat(format, ColorEncoding::sRGB);
        Image rgb = image.SelectChannels(image.GetChannelDesc({"R", "G", "B"}));
        Image alpha = image.SelectChannels(image.GetChannelDesc({"A", "G"}));
        Image bgra = image.SelectChannels(image.GetChannelDesc({"B", "G", "R", "A"}));
        Image red = image.SelectChannels(image.GetChannelDesc({"R"}));
        ASSERT_EQ(size_t(res.x * res.y * TexelBytes(format)), red.BytesUsed());
        ASSERT_EQ(3 * red.BytesUsed(), rgb.BytesUsed());
        ASSERT_EQ(2 * red.BytesUsed(), alpha.BytesUsed());
        ASSERT_EQ(4 * red.BytesUsed(), bgra.BytesUsed());
        EXPECT_EQ(3, image.AlphaChannel());
        EXPECT_EQ(0, alpha.AlphaChannel());
        EXPECT_EQ(-1, rgb.AlphaChannel());
        for (Point2i p : Bounds2i({0, 0}, res)) {
            for (int c = 0; c < 4; ++c) {
                Float value = c == 3 ? code(p, c) / Float(255) : SRGB8ToLinear(code(p, c));
                if (format == PixelFormat::Half)
                    value = Float(Half(value));
                if (format == PixelFormat::Float)
                    value = float(value);
                if (c < 3)
                    ASSERT_EQ(value, rgb.GetChannel(p, c));
                ASSERT_EQ(value, bgra.GetChannel(p, c == 3 ? 3 : 2 - c));
            }
            ASSERT_EQ(image.GetChannel(p, 0), red.GetChannel(p, 0));
            ASSERT_EQ(image.GetChannel(p, 3), alpha.GetChannel(p, 0));
            ASSERT_EQ(image.GetChannel(p, 1), alpha.GetChannel(p, 1));
        }
    }
}

TEST(Image, HalfAndFloatEncodingSanitizeInvalidTexels) {
    float nan = std::numeric_limits<float>::quiet_NaN();
    pstd::vector<Half> half{Half(nan), Half(.5f), Half(.25f), Half(nan),
                            Half(-1.f), Half(2.f), Half(2.f), Half(-1.f)};
    pstd::vector<float> values{nan, .5f, .25f, nan, -1, 2, 2, -1};
    Image h(std::move(half), {4, 1}, {"Y", "A"});
    Image f(std::move(values), {4, 1}, {"Y", "A"});
    for (const Image *src : {&h, &f}) {
        auto format = src->Format() == PixelFormat::Half ? PixelFormat::Float
                                                         : PixelFormat::Half;
        Image linear = src->ConvertToFormat(format);
        float expected[] = {0, .5f, .25f, 0, -1, 2, 2, -1};
        for (int i = 0; i < 8; ++i)
            EXPECT_EQ(expected[i], linear.GetChannel({i / 2, 0}, i % 2));
        for (ColorEncoding encoding : {ColorEncoding::Linear, ColorEncoding::sRGB,
                                       ColorEncoding::Get("gamma 2", {})}) {
            Image encoded = src->ConvertToFormat(PixelFormat::U256, encoding);
            auto raw = static_cast<const uint8_t *>(encoded.RawPointer({0, 0}));
            EXPECT_EQ(0, raw[0]);
            EXPECT_EQ(128, raw[1]);
            EXPECT_EQ(0, raw[3]);
            EXPECT_EQ(0, raw[4]);
            EXPECT_EQ(255, raw[5]);
            EXPECT_EQ(255, raw[6]);
            EXPECT_EQ(0, raw[7]);
            // Gamma encoding uses a quantized inverse table.
            int y = encoding == ColorEncoding::Linear ? 64 :
                    encoding == ColorEncoding::sRGB ? 137 : 127;
            EXPECT_EQ(y, raw[2]);
            auto restored = encoded.ConvertToFormat(format);
            EXPECT_NEAR(.25f, restored.GetChannel({1, 0}, 0), .005f);
            EXPECT_NEAR(128.f / 255, restored.GetChannel({0, 0}, 1), .00025f);
        }
    }
}

TEST(Image, RectangleCopiesAlphaAndCrop) {
    for (PixelFormat format : {PixelFormat::U256, PixelFormat::Half, PixelFormat::Float}) {
        ColorEncoding encoding = format == PixelFormat::U256 ? ColorEncoding::sRGB : nullptr;
        Image image(format, {3, 2}, {"Y", "A"}, encoding);
        float values[] = {.25f, .5f, 1.f, .125f, 0.f, 1.f, .5f, .25f};
        Bounds2i bounds({1, 0}, {3, 2});
        image.CopyRectIn(bounds, values);
        Image crop = image.Crop(bounds);
        EXPECT_EQ(format, crop.Format());
        EXPECT_EQ(Point2i(2, 2), crop.Resolution());
        auto desc = crop.GetChannelDesc({"A", "Y"});
        ASSERT_EQ(2u, desc.size());
        float copied[8];
        crop.CopyRectOut(Bounds2i({0, 0}, {2, 2}), copied);
        for (int i = 0; i < 4; ++i) {
            auto pixel = crop.GetChannels({i % 2, i / 2}, desc);
            double alpha = values[2 * i + 1];
            if (format == PixelFormat::U256)
                alpha = int(alpha * 255 + .5) / 255.;
            EXPECT_NEAR(alpha, pixel[0], 1e-7);
            EXPECT_NEAR(values[2 * i], pixel[1], format == PixelFormat::U256 ? .004 : 0);
            EXPECT_EQ(float(pixel[0]), copied[2 * i + 1]);
            EXPECT_EQ(float(pixel[1]), copied[2 * i]);
        }
        // A clamped out-of-bounds rectangle writes the leftmost pixel
        // twice. The later sample wins, independently in both channels.
        float edge[] = {1, 1, 0, .5};
        image.CopyRectIn(Bounds2i({-1, 0}, {1, 1}), edge);
        EXPECT_EQ(0, image.GetChannel({0, 0}, 0));
        EXPECT_NEAR(format == PixelFormat::U256 ? 128. / 255 : .5,
                    image.GetChannel({0, 0}, 1), 1e-7);
    }
}

TEST(Image, NearestAndBilinearChannelOrderAndWrap) {
    Image image(PixelFormat::Float, {2, 1}, {"R", "G", "B"});
    float values[] = {1, 2, 3, 4, 5, 6};
    image.CopyRectIn(Bounds2i({0, 0}, {2, 1}), values);
    auto br = image.GetChannelDesc({"B", "R"});
    auto y = image.GetChannelDesc({"G"});
    float x = 1.125f;
    EXPECT_EQ(1, image.LookupNearest({x, .5}, WrapMode::Repeat)[0]);
    EXPECT_EQ(6, image.LookupNearest({x, .5}, br, WrapMode::Clamp)[0]);
    EXPECT_EQ(0, image.LookupNearest({x, .5}, br, WrapMode::Black).MaxValue());
    EXPECT_EQ(5, Float(image.LookupNearest({.75, .5}, y)));
    auto rgb = pstd::array<Float, 3>(image.Bilerp({.5, .5}));
    EXPECT_EQ(2.5, rgb[0]);
    EXPECT_EQ(3.5, rgb[1]);
    EXPECT_EQ(4.5, rgb[2]);
    auto reordered = image.Bilerp({.5, .5}, br);
    EXPECT_EQ(4.5, reordered[0]);
    EXPECT_EQ(2.5, reordered[1]);
    for (auto name : {"black", "clamp", "repeat", "octahedralsphere"}) {
        auto wrap = ParseWrapMode(name);
        ASSERT_TRUE(bool(wrap));
        EXPECT_EQ(name, ToString(*wrap));
    }
    EXPECT_FALSE(bool(ParseWrapMode("invalid")));
}

TEST(ImageIO, RadianceRGBELiteralAndRLE) {
    const std::string path = inTestDir("radiance-scanline.hdr");
    ASSERT_FALSE(FileExists(path));
    for (bool rle : {false, true}) {
        std::string contents = "#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n";
        if (rle) {
            contents += "-Y 1 +X 8\n";
            // A single run per channel. RGBE(128,64,32,130) = (2,1,.5).
            for (int byte : {2, 2, 0, 8, 136, 128, 136, 64, 136, 32, 136, 130})
                contents.push_back(char(byte));
        } else {
            contents += "-Y 2 +X 3\n";
            for (int y = 0; y < 2; ++y)
                for (int x = 0; x < 3; ++x)
                    for (int byte : {64 * (x + 1), 64 * (y + 1), 32, 129})
                        contents.push_back(char(byte));
        }
        ASSERT_TRUE(WriteFileContents(path, contents));
        Image image = Image::Read(path).image;
        EXPECT_TRUE(RemoveFile(path));
        ASSERT_EQ(rle ? Point2i(8, 1) : Point2i(3, 2), image.Resolution());
        ASSERT_EQ(PixelFormat::Float, image.Format());
        ASSERT_EQ(3, image.NChannels());
        for (Point2i p : Bounds2i({0, 0}, image.Resolution())) {
            auto pixel = image.GetChannels(p);
            EXPECT_EQ(rle ? 2 : .5 * (p.x + 1), pixel[0]);
            EXPECT_EQ(rle ? 1 : .5 * (p.y + 1), pixel[1]);
            EXPECT_EQ(rle ? .5 : .25, pixel[2]);
        }
    }
}
