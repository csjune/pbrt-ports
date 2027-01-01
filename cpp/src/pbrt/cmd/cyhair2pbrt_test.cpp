// SPDX-License-Identifier: Apache-2.0

#include <pbrt/cmd/tooltest.h>

// Use the converter itself, leaving process and output setup to the test runner.
#define main PBRTConvertHairMain
#include <pbrt/cmd/cyhair2pbrt.cpp>
#undef main

TEST(CyHair, StrandOffsetsAxisOrderAndThickness) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    std::string src = files.Path("strands.hair");
    cyhair::CyHairHeader header = {};
    std::memcpy(header.magic, "HAIR", 4);
    header.flags = 3;
    header.num_strands = 2;
    header.total_points = 6;
    header.default_thickness = .125f;
    const unsigned short segments[] = {1, 3};
    const float points[][3] = {{1, 2, 3}, {4, 5, 6}, {0, 1, 2},
                               {2, 3, 4}, {4, 5, 6}, {6, 7, 8}};
    std::string data(reinterpret_cast<const char *>(&header), sizeof(header));
    data.append(reinterpret_cast<const char *>(segments), sizeof(segments));
    data.append(reinterpret_cast<const char *>(points), sizeof(points));
    ASSERT_TRUE(pbrt::WriteFileContents(src, data));
    cyhair::CyHair hair;
    bool loaded = false;
    std::string log = files.Capture([&] { loaded = hair.Load(src.c_str()); });
    ASSERT_TRUE(loaded);
    EXPECT_NE(log.find("Has points."), std::string::npos);
    const float scale[] = {2, 3, 4}, translate[] = {10, 20, 30};
    for (bool limit : {false, true}) {
        std::vector<float> vertices, widths;
        bool converted = false;
        files.Capture([&] {
            converted = hair.ToCubicBezierCurves(&vertices, &widths, scale, translate,
                                                  limit ? 1 : -1, limit ? .25f : -1);
        });
        ASSERT_TRUE(converted);
        ASSERT_EQ(vertices.size(), limit ? 12u : 48u);
        ASSERT_EQ(widths.size(), limit ? 4u : 16u);
        for (float w : widths)
            EXPECT_EQ(w, limit ? .25f : .125f);
        // A single segment is elevated to a straight cubic and rotated (x,z,-y).
        for (int i = 0; i < 4; ++i) {
            EXPECT_NEAR(vertices[3 * i], 12 + 2 * i, 1e-6);
            EXPECT_NEAR(vertices[3 * i + 1], 29 + 3 * i, 2e-6);
            EXPECT_NEAR(vertices[3 * i + 2], 22 - 4 * i, 2e-6);
        }
        if (!limit)
            for (int i = 0; i < 3; ++i)
                for (int j = 0; j < 4; ++j) {
                    int offset = 12 + 12 * i + 3 * j;
                    float t = 2 * (i + j / 3.f);
                    EXPECT_NEAR(vertices[offset], 10 + 2 * t, 4e-6);
                    EXPECT_NEAR(vertices[offset + 1], 26 + 3 * t, 4e-6);
                    EXPECT_NEAR(vertices[offset + 2], 26 - 4 * t, 4e-6);
                }
    }
    ASSERT_TRUE(pbrt::WriteFileContents(src, data.substr(0, data.size() - 1)));
    cyhair::CyHair truncated;
    files.Capture([&] { loaded = truncated.Load(src.c_str()); });
    EXPECT_FALSE(loaded);
}
