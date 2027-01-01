// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

// Exercise the command handlers with the test runner's PBRT instance.
#define main PBRTImageToolMain
#include <pbrt/cmd/imgtool.cpp>
#undef main

#include <pbrt/cmd/tooltest.h>

namespace {
Image ChannelRamp() {
    Image image(PixelFormat::Float, {4, 3}, {"R", "G", "B"});
    for (int y = 0; y < 3; ++y)
        for (int x = 0; x < 4; ++x)
            for (int c = 0; c < 3; ++c)
                image.SetChannel({x, y}, c, Float(1 + x + 4 * y + 16 * c) / 64);
    return image;
}

TEST(ImgTool, CropAndAssembleAtAbsoluteOffsets) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    Image input = ChannelRamp();
    std::string src = files.Path("source.exr"), left = files.Path("left.exr"),
                right = files.Path("right.exr"), dst = files.Path("joined.exr");
    ASSERT_TRUE(input.Write(src, {}));
    ASSERT_EQ(0, convert({src, "--crop", "0,1,0,3", "--outfile", left}));
    ASSERT_EQ(0, convert({src, "--crop", "1,-3,0,-3", "--outfile", right}));
    auto part = Image::Read(right);
    ASSERT_EQ(part.image.Resolution(), Point2i(3, 3));
    ASSERT_TRUE(part.metadata.pixelBounds && part.metadata.fullResolution);
    EXPECT_EQ(*part.metadata.pixelBounds, Bounds2i({1, 0}, {4, 3}));
    EXPECT_EQ(*part.metadata.fullResolution, Point2i(4, 3));
    ASSERT_EQ(0, assemble({"--outfile", dst, right, left}));
    auto output = Image::Read(dst);
    ASSERT_EQ(output.image.Resolution(), input.Resolution());
    auto rgb = output.image.GetChannelDesc({"R", "G", "B"});
    ASSERT_EQ(rgb.size(), 3u);
    for (int y = 0; y < 3; ++y)
        for (int x = 0; x < 4; ++x)
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(output.image.GetChannel({x, y}, rgb.offset[c]), input.GetChannel({x, y}, c));
}

TEST(ImgTool, ScaleFlipAndRepeatCrop) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    Image input = ChannelRamp();
    std::string src = files.Path("input.exr"), dst = files.Path("converted.exr");
    ASSERT_TRUE(input.Write(src, {}));
    ASSERT_EQ(0, convert({src, "--crop", "1,3,0,2", "--scale", "2", "--repeatpix",
                          "2", "--flipy", "--fp16", "--outfile", dst}));
    auto out = Image::Read(dst);
    ASSERT_EQ(out.image.Resolution(), Point2i(4, 4));
    auto rgb = out.image.GetChannelDesc({"R", "G", "B"});
    ASSERT_EQ(rgb.size(), 3u);
    EXPECT_EQ(out.image.Format(), PixelFormat::Half);
    ASSERT_TRUE(out.metadata.pixelBounds && out.metadata.fullResolution);
    EXPECT_EQ(*out.metadata.fullResolution, Point2i(8, 6));
    EXPECT_EQ(*out.metadata.pixelBounds, Bounds2i({2, 2}, {6, 6}));
    for (int y = 0; y < 4; ++y)
        for (int x = 0; x < 4; ++x)
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(out.image.GetChannel({x, y}, rgb.offset[c]),
                          2 * input.GetChannel({1 + x / 2, 1 - y / 2}, c));
}

// MatchingFilenames is not implemented on Windows.
#ifndef PBRT_IS_WINDOWS
TEST(ImgTool, AverageMatchingImages) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    Image input = ChannelRamp();
    std::string a = files.Path("part-a.exr"), b = files.Path("part-b.exr"),
                dst = files.Path("average.exr");
    ASSERT_TRUE(input.Write(a, {}));
    ASSERT_EQ(0, convert({a, "--scale", "3", "--outfile", b}));
    ASSERT_EQ(0, average({files.Path("part-"), "--outfile", dst}));
    auto out = Image::Read(dst);
    ASSERT_EQ(out.image.Resolution(), Point2i(4, 3));
    auto rgb = out.image.GetChannelDesc({"R", "G", "B"});
    ASSERT_EQ(rgb.size(), 3u);
    for (int y = 0; y < 3; ++y)
        for (int x = 0; x < 4; ++x)
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(out.image.GetChannel({x, y}, rgb.offset[c]), 2 * input.GetChannel({x, y}, c));
}
#endif

TEST(ImgTool, ExactMetrics) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    std::string a = files.Path("input.exr");
    ASSERT_TRUE(ChannelRamp().Write(a, {}));
    for (const char *metric : {"MAE", "MSE", "MRSE", "FLIP"})
        EXPECT_EQ(0, diff({a, "--reference", a, "--metric", metric}));
}

TEST(ImgTool, ScaleNormalMapRebuildsPositiveZ) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    std::string src = files.Path("normal.exr"), dst = files.Path("scaled.exr");
    Image image(PixelFormat::Float, {3, 1}, {"R", "G", "B", "A"});
    image.SetChannels({0, 0}, {.5f, .5f, 0, .25f});
    image.SetChannels({1, 0}, {.625f, .375f, 0, .5f});
    image.SetChannels({2, 0}, {1, .5f, 0, .75f});
    ASSERT_TRUE(image.Write(src, {}));
    ASSERT_EQ(0, scalenormalmap({"--scale", "2", "--outfile", dst, src}));
    auto output = Image::Read(dst);
    auto desc = output.image.GetChannelDesc({"R", "G", "B", "A"});
    ASSERT_EQ(desc.size(), 4u);
    Float expected[][4] = {{.5f, .5f, 1, .25f},
                           {.75f, .25f, (1 + std::sqrt(Float(.5))) / 2, .5f},
                           {1.5f, .5f, .5f, .75f}};
    for (int x = 0; x < 3; ++x)
        for (int c = 0; c < 4; ++c)
            EXPECT_NEAR(output.image.GetChannel({x, 0}, desc.offset[c]), expected[x][c],
                        1e-6);
}

TEST(ImgTool, SignedFalseColor) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    std::string src = files.Path("values.exr"), dst = files.Path("signed.exr");
    Image image(PixelFormat::Float, {3, 1}, {"Y"});
    for (int i = 0; i < 3; ++i)
        image.SetChannel({i, 0}, 0, 2 * (i - 1));
    ASSERT_TRUE(image.Write(src, {}));
    ASSERT_EQ(0, falsecolor({src, "--plusminus", "--outfile", dst}));
    auto output = Image::Read(dst);
    auto rgb = output.image.GetChannelDesc({"R", "G", "B"});
    ASSERT_EQ(rgb.size(), 3u);
    for (int i = 0; i < 3; ++i) {
        auto value = output.image.GetChannels({i, 0}, rgb);
        EXPECT_EQ(value[0], i == 0 ? 1 : 0);
        EXPECT_EQ(value[1], i == 2 ? 1 : 0);
        EXPECT_EQ(value[2], 0);
    }
}

TEST(ImgTool, BloomAddsOnlyBlurredBrightPixels) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    std::string src = files.Path("bright.exr"), dst = files.Path("bloom.exr");
    Image image(PixelFormat::Float, {9, 9}, {"Y"});
    for (int y = 0; y < 9; ++y)
        for (int x = 0; x < 9; ++x)
            image.SetChannel({x, y}, 0, x == 4 && y == 4 ? 4 : .25f);
    ASSERT_TRUE(image.Write(src, {}));
    ASSERT_EQ(0, bloom({src, "--level", "1", "--width", "3", "--iterations", "1",
                        "--scale", "0.5", "--outfile", dst}));
    auto out = Image::Read(dst);
    ASSERT_EQ(out.image.Resolution(), Point2i(9, 9));
    Float total = 0;
    for (int y = 0; y < 9; ++y)
        for (int x = 0; x < 9; ++x) {
            Float v = out.image.GetChannel({x, y}, 0);
            Float delta = v - image.GetChannel({x, y}, 0);
            EXPECT_GE(delta, 0);
            EXPECT_NEAR(v, out.image.GetChannel({8 - x, 8 - y}, 0), 1e-6);
            total += delta;
        }
    EXPECT_EQ(out.image.GetChannel({0, 0}, 0), .25f);
    EXPECT_GT(out.image.GetChannel({4, 4}, 0), 4);
    EXPECT_GT(out.image.GetChannel({4, 3}, 0), .25f);
    EXPECT_NEAR(total, 2, 5e-6);
}

TEST(ImgTool, DifferenceReportsAndPixelErrors) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    Image input = ChannelRamp();
    std::string src = files.Path("source.exr"), ref = files.Path("ref.exr"),
                dst = files.Path("errors.exr");
    ASSERT_TRUE(input.Write(ref, {}));
    input.SetChannel({2, 1}, 0, input.GetChannel({2, 1}, 0) + .25f);
    ASSERT_TRUE(input.Write(src, {}));
    for (const char *metric : {"MAE", "MSE", "MRSE", "FLIP"}) {
        int status = 0;
        std::string report = files.Capture([&] {
            status = diff({src, "--reference", ref, "--metric", metric, "--outfile", dst});
        });
        ASSERT_EQ(status, 1);
        EXPECT_NE(report.find("Images differ:"), std::string::npos);
        EXPECT_NE(report.find(std::string(metric) + " = "), std::string::npos);
        ASSERT_TRUE(FileExists(dst));
        auto out = Image::Read(dst);
        ASSERT_EQ(out.image.Resolution(), input.Resolution());
        if (std::string(metric) == "FLIP") {
            ASSERT_EQ(out.image.NChannels(), 1);
            Float center = out.image.GetChannel({2, 1}, 0);
            EXPECT_GT(center, 0);
            EXPECT_LE(center, 1);
        } else {
            Float v = std::string(metric) == "MAE" ? .25f : .0625f;
            if (std::string(metric) == "MRSE")
                v /= Sqr(Float(7) / 64 + Float(.01));
            auto rgb = out.image.GetChannelDesc({"R", "G", "B"});
            ASSERT_EQ(rgb.size(), 3u);
            for (int y = 0; y < 3; ++y)
                for (int x = 0; x < 4; ++x)
                    for (int c = 0; c < 3; ++c) {
                        Float expected = x == 2 && y == 1 && c == 0 ? v : 0;
                        EXPECT_NEAR(out.image.GetChannel({x, y}, rgb.offset[c]), expected,
                                    1e-6);
                    }
        }
        EXPECT_TRUE(RemoveFile(dst));
    }
}

TEST(ImgTool, InfoAndSortedPixelsUseAbsoluteCoordinates) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    std::string src = files.Path("window.exr");
    Image image(PixelFormat::Float, {2, 1}, {"Y"});
    image.SetChannel({0, 0}, 0, .75f);
    image.SetChannel({1, 0}, 0, .25f);
    ImageMetadata metadata;
    metadata.pixelBounds = Bounds2i({3, 1}, {5, 2});
    metadata.fullResolution = Point2i(7, 3);
    ASSERT_TRUE(image.Write(src, metadata));
    int status = -1;
    std::string report = files.Capture([&] { status = info({src}); });
    EXPECT_EQ(status, 0);
    EXPECT_NE(report.find("resolution (2, 1)"), std::string::npos);
    EXPECT_NE(report.find("full resolution (7, 3)"), std::string::npos);
    std::string sorted = files.Capture([&] { status = cat({"--sort", src}); });
    EXPECT_EQ(status, 0);
    EXPECT_EQ(sorted, "(4, 1): 0.25\n(3, 1): 0.75\n");
    std::string csv = files.Capture([&] { status = cat({"--csv", src}); });
    EXPECT_EQ(status, 0);
    EXPECT_EQ(csv, "0.75\n0.25\n");
}

TEST(ImgTool, WhiteBalancePreservesTheSourceWhitePoint) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    Image input = ChannelRamp();
    std::string src = files.Path("input.exr"), dst = files.Path("balanced.exr");
    ImageMetadata metadata;
    metadata.colorSpace = RGBColorSpace::sRGB;
    ASSERT_TRUE(input.Write(src, metadata));
    ASSERT_EQ(0, whitebalance({src, "--illuminant", "D65", "--outfile", dst}));
    auto output = Image::Read(dst);
    auto rgb = output.image.GetChannelDesc({"R", "G", "B"});
    ASSERT_EQ(rgb.size(), 3u);
    EXPECT_EQ(output.metadata.GetColorSpace(), RGBColorSpace::sRGB);
    for (int y = 0; y < 3; ++y)
        for (int x = 0; x < 4; ++x)
            for (int c = 0; c < 3; ++c)
                EXPECT_NEAR(output.image.GetChannel({x, y}, rgb.offset[c]),
                            input.GetChannel({x, y}, c), 2e-6);
}
}  // namespace
