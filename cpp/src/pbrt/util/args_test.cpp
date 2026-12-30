// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>
#include <pbrt/util/args.h>
#include <pbrt/util/string.h>

#include <algorithm>
#include <cmath>
#include <memory>

using namespace pbrt;

TEST(Args, HexadecimalFloat) {
    float f = 0;
    double d = 0;
    ASSERT_TRUE(initArg(" \t+0X.8P+1", &f));
    EXPECT_EQ(f, 1.f);
    ASSERT_TRUE(initArg("-0x0p99999999999999999999", &d));
    EXPECT_TRUE(std::signbit(d));
    ASSERT_TRUE(initArg("0x1.000001p0", &f));
    EXPECT_EQ(f, 1.f);
    ASSERT_TRUE(initArg("0x1.00000100000000000001p0", &f));
    EXPECT_EQ(f, 0x1.000002p0f);
    ASSERT_TRUE(initArg("0x1.00000000000008000001p0", &d));
    EXPECT_EQ(d, 0x1.0000000000001p0);

    // The extra bit is a quarter of the spacing between subnormals.
    ASSERT_TRUE(initArg("0x1p-149", &f));
    EXPECT_EQ(f, 0x1p-149f);
    EXPECT_FALSE(initArg("0x1.000001p-127", &f));
    EXPECT_EQ(f, 0x1p-149f);
    ASSERT_TRUE(initArg("0x1p-1074", &d));
    EXPECT_EQ(d, 0x1p-1074);
    EXPECT_FALSE(initArg("0x1.00000000000008p-1023", &d));
    EXPECT_EQ(d, 0x1p-1074);
    // Just below the smallest normal, round first with unbounded exponent.
    ASSERT_TRUE(initArg("0x1.ffffffp-127", &f));
    EXPECT_EQ(f, 0x1p-126f);
    EXPECT_FALSE(initArg("0x1.fffffep-127", &f));
    ASSERT_TRUE(initArg("0x1.fffffffffffff8p-1023", &d));
    EXPECT_EQ(d, 0x1p-1022);
    EXPECT_FALSE(initArg("0x1.fffffffffffffp-1023", &d));
    EXPECT_FALSE(initArg("0x1p128", &f));
    EXPECT_FALSE(initArg("0x1p1024", &d));

    Float pair[2] = {0, 0};
    ASSERT_TRUE(initArg("0x1p-2,0.75", pstd::span<Float>(pair)));
    EXPECT_EQ(pair[0], Float(0.25));
    EXPECT_EQ(pair[1], Float(0.75));
    EXPECT_FALSE(initArg("1,0x1p-2000", pstd::span<Float>(pair)));
    EXPECT_EQ(pair[0], Float(0.25));
    EXPECT_EQ(pair[1], Float(0.75));
}

TEST(Args, Simple) {
    auto expectNoError = [](const std::string &s) { ASSERT_FALSE(true); };

    {
        int nthreads = 0;
        std::vector<std::string> args = SplitStringsFromWhitespace("--nthreads 4");
        auto iter = args.begin();
        EXPECT_TRUE(ParseArg(&iter, args.end(), "nthreads", &nthreads, expectNoError));
        EXPECT_EQ(nthreads, 4);
        EXPECT_TRUE(++iter == args.end());
    }
    {
        int nthreads = 0;
        std::vector<std::string> args = SplitStringsFromWhitespace("--nthreads=4");
        auto iter = args.begin();
        EXPECT_TRUE(ParseArg(&iter, args.end(), "nthreads", &nthreads, expectNoError));
        EXPECT_EQ(nthreads, 4);
        EXPECT_TRUE(++iter == args.end());
    }
}

TEST(Args, Multiple) {
    auto expectNoError = [](const std::string &s) { ASSERT_FALSE(true); };

    {
        int nthreads = 0;
        bool log = false;
        std::vector<std::string> args =
            SplitStringsFromWhitespace("--log --nthreads 4 yolo");
        auto iter = args.begin();
        EXPECT_TRUE(ParseArg(&iter, args.end(), "log", &log, expectNoError));
        ++iter;
        EXPECT_TRUE(ParseArg(&iter, args.end(), "nthreads", &nthreads, expectNoError));
        EXPECT_EQ(nthreads, 4);
        EXPECT_TRUE(log);
        EXPECT_FALSE(++iter == args.end());
        EXPECT_EQ(*iter, "yolo");
    }
    {
        int nthreads = 0;
        std::vector<std::string> args = SplitStringsFromWhitespace("yolo --nthreads=4");
        auto iter = args.begin();
        EXPECT_FALSE(ParseArg(&iter, args.end(), "nthreads", &nthreads, expectNoError));
        EXPECT_EQ(*iter, "yolo");
        ++iter;
        EXPECT_TRUE(ParseArg(&iter, args.end(), "nthreads", &nthreads, expectNoError));
        EXPECT_EQ(nthreads, 4);
        EXPECT_TRUE(++iter == args.end());
    }
}

TEST(Args, Bool) {
    auto expectNoError = [](const std::string &s) { ASSERT_FALSE(true); };

    bool log = true;
    bool benchmark = false;
    bool debug = false;
    std::vector<std::string> args =
        SplitStringsFromWhitespace("--log=false --benchmark --debug=true");
    auto iter = args.begin();
    EXPECT_TRUE(ParseArg(&iter, args.end(), "log", &log, expectNoError));
    EXPECT_FALSE(log);
    ++iter;
    EXPECT_TRUE(ParseArg(&iter, args.end(), "benchmark", &benchmark, expectNoError));
    EXPECT_TRUE(benchmark);
    ++iter;
    EXPECT_TRUE(ParseArg(&iter, args.end(), "debug", &debug, expectNoError));
    EXPECT_TRUE(debug);
    EXPECT_TRUE(++iter == args.end());
}

TEST(Args, ErrorMissingValue) {
    bool errCalled = false;
    auto callback = [&errCalled](const std::string &s) { errCalled = true; };

    int nthreads = 2;
    std::vector<std::string> args = SplitStringsFromWhitespace("--nthreads");
    auto iter = args.begin();
    EXPECT_FALSE(ParseArg(&iter, args.end(), "nthreads", &nthreads, callback));
    EXPECT_EQ(nthreads, 2);
    EXPECT_TRUE(errCalled);
}

TEST(Args, ErrorMissingValueEqual) {
    bool errCalled = false;
    auto callback = [&errCalled](const std::string &s) { errCalled = true; };

    int nthreads = 2;
    std::vector<std::string> args = SplitStringsFromWhitespace("--nthreads=");
    auto iter = args.begin();
    EXPECT_FALSE(ParseArg(&iter, args.end(), "nthreads", &nthreads, callback));
    EXPECT_EQ(nthreads, 2);
    EXPECT_TRUE(errCalled);
}

TEST(Args, ErrorBogusBool) {
    bool errCalled = false;
    auto callback = [&errCalled](const std::string &s) { errCalled = true; };

    bool log = false;
    std::vector<std::string> args = SplitStringsFromWhitespace("--log=tru3");
    auto iter = args.begin();
    EXPECT_FALSE(ParseArg(&iter, args.end(), "log", &log, callback));
    EXPECT_FALSE(log);
    EXPECT_TRUE(errCalled);
}

TEST(Args, NormalizedInlineValues) {
    std::vector<std::string> args{"-N_Threads=4", "--RenderCoordSys=Camera-World_A",
                                  "--out_file=Photo-A_B=2.exr", "--out-file==raw.exr"};
    auto iter = args.begin();
    bool failed = false;
    auto onError = [&](const std::string &) { failed = true; };
    int nthreads = 0;
    std::string value;
    EXPECT_FALSE(ParseArg(&iter, args.end(), "nthread", &nthreads, onError));
    EXPECT_TRUE(ParseArg(&iter, args.end(), "nthreads", &nthreads, onError));
    EXPECT_EQ(4, nthreads);
    ++iter;
    EXPECT_TRUE(ParseArg(&iter, args.end(), "render-coord-sys", &value, onError));
    EXPECT_EQ("Camera-World_A", value);
    ++iter;
    EXPECT_TRUE(ParseArg(&iter, args.end(), "outfile", &value, onError));
    EXPECT_EQ("Photo-A_B=2.exr", value);
    ++iter;
    EXPECT_TRUE(ParseArg(&iter, args.end(), "outfile", &value, onError));
    EXPECT_EQ("=raw.exr", value);
    EXPECT_FALSE(failed);
    EXPECT_TRUE(++iter == args.end());
}

TEST(Args, Normalization) {
    auto expectNoError = [](const std::string &s) { ASSERT_FALSE(true); };

    {
        int nthreads = 0;
        std::vector<std::string> args = SplitStringsFromWhitespace("--n_threads 4");
        auto iter = args.begin();
        EXPECT_TRUE(ParseArg(&iter, args.end(), "nthreads", &nthreads, expectNoError));
        EXPECT_EQ(nthreads, 4);
        EXPECT_TRUE(++iter == args.end());
    }
    {
        int nthreads = 0;
        std::vector<std::string> args = SplitStringsFromWhitespace("--nThreads=4");
        auto iter = args.begin();
        EXPECT_TRUE(ParseArg(&iter, args.end(), "nthreads", &nthreads, expectNoError));
        EXPECT_EQ(nthreads, 4);
        EXPECT_TRUE(++iter == args.end());
    }
}
