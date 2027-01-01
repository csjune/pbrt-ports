// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/pbrt.h>
#include <pbrt/util/string.h>

#include <string>

using namespace pbrt;

TEST(Unicode, BasicNormalization) {
    // "Amélie" two ways, via https://en.wikipedia.org/wiki/Unicode_equivalence
    std::u16string nfc16(u"\u0041\u006d\u00e9\u006c\u0069\u0065");
    std::u16string nfd16(u"\u0041\u006d\u0065\u0301\u006c\u0069\u0065");
    EXPECT_NE(nfc16, nfd16);

    std::string nfc8 = UTF8FromUTF16(nfc16);
    std::string nfd8 = UTF8FromUTF16(nfd16);
    EXPECT_NE(nfc8, nfd8);

    EXPECT_EQ(nfc8, NormalizeUTF8(nfc8));  // nfc is already normalized
    EXPECT_EQ(nfc8, NormalizeUTF8(nfd8));  // normalizing nfd should make it equal nfc
}

TEST(String, TypedNumericFieldsAndInternedKeys) {
    auto ints = SplitStringToInts("1,-2,3", ',');
    ASSERT_EQ(3u, ints.size());
    EXPECT_EQ(1, ints[0]);
    EXPECT_EQ(-2, ints[1]);
    EXPECT_EQ(3, ints[2]);
    EXPECT_TRUE(SplitStringToInts("1,x,3", ',').empty());
    EXPECT_TRUE(SplitStringToInts("2147483648", ',').empty());
    auto longs = SplitStringToInt64s("10000000000,-9000000000", ',');
    ASSERT_EQ(2u, longs.size());
    EXPECT_EQ(10000000000LL, longs[0]);
    EXPECT_EQ(-9000000000LL, longs[1]);
    EXPECT_TRUE(SplitStringToInt64s("1,,3", ',').empty());
    auto floats = SplitStringToFloats("1.5,-2,3e2", ',');
    ASSERT_EQ(3u, floats.size());
    EXPECT_EQ(1.5, floats[0]);
    EXPECT_EQ(-2, floats[1]);
    EXPECT_EQ(300, floats[2]);
    EXPECT_TRUE(SplitStringToFloats("bad,1", ',').empty());
    auto doubles = SplitStringToDoubles("1.00000000001|-2.5", '|');
    ASSERT_EQ(2u, doubles.size());
    EXPECT_EQ(1.00000000001, doubles[0]);
    EXPECT_EQ(-2.5, doubles[1]);
    EXPECT_TRUE(SplitStringToDoubles("1,bad", ',').empty());

    std::string key("albedo"), copy(key), later("normal");
    InternedString s(&key), t(&copy);
    EXPECT_TRUE(s == "albedo" && s == copy);
    EXPECT_TRUE(s != "normal" && s != later);
    EXPECT_TRUE(s < "normal" && s < later);
    EXPECT_EQ(InternedStringHash()(s), InternedStringHash()(t));
    EXPECT_EQ(key, s.ToString());
}
