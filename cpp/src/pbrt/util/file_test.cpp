// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>
#include <pbrt/cmd/tooltest.h>
#include <pbrt/parser.h>
#include <codec/codec.h>
#include <sys/mem.h>

#include <pbrt/util/spectrum.h>
#include <pbrt/pbrt.h>
#include <pbrt/util/file.h>

using namespace pbrt;

static std::string inTestDir(const std::string &path) {
    return path;
}

TEST(File, HasExtension) {
    EXPECT_TRUE(HasExtension("foo.exr", "exr"));
    EXPECT_TRUE(HasExtension("foo.Exr", "exr"));
    EXPECT_TRUE(HasExtension("foo.Exr", "exR"));
    EXPECT_TRUE(HasExtension("foo.EXR", "exr"));
    EXPECT_FALSE(HasExtension("foo.xr", "exr"));
    EXPECT_FALSE(HasExtension("/foo/png", "ppm"));
}

TEST(File, RemoveExtension) {
    EXPECT_EQ(RemoveExtension("foo.exr"), "foo");
    EXPECT_EQ(RemoveExtension("fooexr"), "fooexr");
    EXPECT_EQ(RemoveExtension("foo.exr.png"), "foo.exr");
}

TEST(File, ReadWriteFile) {
    std::string fn = inTestDir("readwrite.txt");
    std::string str = "this is a test.";
    EXPECT_TRUE(WriteFileContents(fn, str));
    std::string contents = ReadFileContents(fn);
    EXPECT_FALSE(contents.empty());
    EXPECT_EQ(str, contents);
    EXPECT_EQ(0, remove(fn.c_str()));
}

TEST(File, Success) {
    std::string fn = inTestDir("floatfile_good.txt");
    EXPECT_TRUE(WriteFileContents(fn, R"(1
# comment 6632
-2.5
#6502
3e2       -4.75E-1       5.25




6
)"));

    std::vector<Float> floats = ReadFloatFile(fn);
    EXPECT_EQ(6, floats.size());
    const Float expected[] = {1.f, -2.5f, 300.f, Float(-.475), 5.25f, 6.f};
    for (int i = 0; i < PBRT_ARRAYSIZE(expected); ++i)
        EXPECT_EQ(expected[i], floats[i])
            << StringPrintf("%f %f", expected[i], floats[i]);

    EXPECT_EQ(0, remove(fn.c_str()));
}

TEST(File, Failures) {
    std::vector<Float> floats = ReadFloatFile("NO_SUCH_FILE_64622");
    EXPECT_EQ(0, floats.size());

    std::string fn = inTestDir("malformed.txt");
    EXPECT_TRUE(WriteFileContents(fn, R"(1
2 3 4
l5l
6


)"));
    floats = ReadFloatFile(fn);
    EXPECT_TRUE(floats.empty());

    remove(fn.c_str());
}

TEST(Spectrum, PiecewiseLinearFileAndInvalidKnots) {
    const std::string path = "piecewise-spectrum.spd";
    ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(WriteFileContents(path, "# wavelength value\n400 .25\n500 1\n750 .5\n"));
    pstd::pmr::monotonic_buffer_resource pool;
    auto spectrum = PiecewiseLinearSpectrum::Read(path, &pool);
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_TRUE(bool(spectrum));
    EXPECT_EQ(0, (*spectrum)(399));
    EXPECT_EQ(.25, (*spectrum)(400));
    EXPECT_EQ(.625, (*spectrum)(450));
    EXPECT_EQ(.75, (*spectrum)(625));
    EXPECT_EQ(.5, (*spectrum)(750));
    EXPECT_EQ(0, (*spectrum)(751));
    EXPECT_EQ(1, spectrum->MaxValue());
    for (auto data : {"# no knots\n", "400 1 500\n", "400 1 400 2\n", "500 1 400 2\n"}) {
        ASSERT_TRUE(WriteFileContents(path, data));
        auto invalid = PiecewiseLinearSpectrum::Read(path, &pool);
        EXPECT_TRUE(RemoveFile(path));
        EXPECT_FALSE(bool(invalid));
    }
}

namespace {
// Independently compressed members, including a DEFLATE stream that expands
// past the initial output allocation and one with a zero-length payload.
template <size_t N>
std::string GzipBytes(const char (&data)[N]) {
    return std::string(data, N - 1);
}

struct GzipMembers {
    std::string world = GzipBytes(
        "\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff\x0b\xcf\x2f\xca\x49\x01"
        "\x00\x47\x3e\xb6\xfb\x05\x00\x00\x00");
    std::string begin = GzipBytes(
        "\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff\x73\x4a\x4d\xcf\xcc\x03"
        "\x00\x11\xba\x44\xbb\x05\x00\x00\x00");
    std::string empty = GzipBytes(
        "\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff\x03\x00\x00\x00\x00\x00"
        "\x00\x00\x00\x00");
    std::string tail = GzipBytes(
        "\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff\x4b\x52\x28\x49\xcc\xcc"
        "\x01\x00\xb7\x4b\x4c\x68\x06\x00\x00\x00");
    std::string large = GzipBytes(
        "\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff\xed\xc1\x81\x00\x00\x00"
        "\x00\xc3\x20\xd6\xf9\x4b\x1c\xe0\x0a\x55\x01\x00\x00\x00\x00\x00"
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
        "\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
        "\x00\x00\x00\x00\x00\x00\x00\xc0\x1b\x9f\xa0\x43\x20\x80\x38\x01"
        "\x00");
};

TEST(File, ConcatenatedGzipMembers) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    const std::string path = files.Path("members.pbrt.gz");
    GzipMembers gzip;
    ASSERT_TRUE(WriteFileContents(path, gzip.world));
    EXPECT_EQ(ReadDecompressedFileContents(path), "World");
    ASSERT_TRUE(WriteFileContents(path, gzip.empty));
    EXPECT_TRUE(ReadDecompressedFileContents(path).empty());
    // Equal ISIZE values must not hide a second member.
    ASSERT_TRUE(WriteFileContents(path, gzip.world + gzip.begin));
    EXPECT_EQ(ReadDecompressedFileContents(path), "WorldBegin");
    ASSERT_TRUE(WriteFileContents(path, gzip.empty + gzip.world + gzip.empty +
                                        gzip.begin + gzip.empty));
    EXPECT_EQ(ReadDecompressedFileContents(path), "WorldBegin");
}

TEST(File, GzipGrowthPreservesThePrefixAndTokenBoundaries) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    const std::string path = files.Path("tokens.pbrt.gz");
    GzipMembers gzip;
    std::string large(80000, 'a');
    ASSERT_TRUE(WriteFileContents(path, gzip.world + gzip.large + gzip.empty + gzip.tail));
    EXPECT_EQ(ReadDecompressedFileContents(path), "World" + large + "b tail");
    auto tokens = Tokenizer::CreateFromFile(
        path, [](const char *, const FileLoc *) { ADD_FAILURE(); });
    ASSERT_NE(tokens.get(), nullptr);
    auto first = tokens->Next();
    ASSERT_TRUE(first.has_value());
    EXPECT_TRUE(first->token == "World" + large + "b");
    auto second = tokens->Next();
    ASSERT_TRUE(second.has_value());
    EXPECT_TRUE(second->token == "tail");
    EXPECT_FALSE(tokens->Next().has_value());

    // In the opposite order the initial size hint is larger than the first member.
    ASSERT_TRUE(WriteFileContents(path, gzip.tail + gzip.large));
    EXPECT_EQ(ReadDecompressedFileContents(path), "b tail" + large);
}

void ExpectInvalidGzip(const std::string &data) {
    usize size = 1;
    u8 *out = c_gzip_decompress(reinterpret_cast<const u8 *>(data.data()),
                                data.size(), &size);
    EXPECT_EQ(out, nullptr);
    EXPECT_EQ(size, 0u);
    if (out)
        sys_free(out);
}

TEST(File, GzipRejectsDamagedMembersAndTrailingData) {
    GzipMembers gzip;
    ExpectInvalidGzip("");
    ExpectInvalidGzip(gzip.world + gzip.begin.substr(0, gzip.begin.size() - 1));
    ExpectInvalidGzip(gzip.world + "not gzip");
    ExpectInvalidGzip(gzip.world + std::string(4, char(0xff)));
    // Damage the second member's CRC or ISIZE, both at EOF and before another member.
    for (size_t offset : {8u, 4u}) {
        std::string broken = gzip.begin;
        broken[broken.size() - offset] ^= 1;
        ExpectInvalidGzip(gzip.world + broken);
        ExpectInvalidGzip(gzip.world + broken + gzip.empty);
    }
}

TEST(File, GzipOptionalHeaderAndIndependentHistory) {
    // FEXTRA, FNAME and FCOMMENT precede the header CRC (0xf00a). The
    // uncompressed block stores "pbrt-zig" with a data CRC of 0xf3344780.
    const std::string member = GzipBytes(
        "\x1f\x8b\x08\x1e\x00\x00\x00\x00\x00\xff\x02\x00XYtest.bin\0comment\0"
        "\x0a\xf0\x01\x08\x00\xf7\xffpbrt-zig\x80\x47\x34\xf3\x08\x00\x00\x00");
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    const std::string path = files.Path("optional.pbrt.gz");
    GzipMembers gzip;
    ASSERT_TRUE(WriteFileContents(path, gzip.empty + member + gzip.empty));
    EXPECT_EQ(ReadDecompressedFileContents(path), "pbrt-zig");
    ASSERT_TRUE(WriteFileContents(path, member + member));
    EXPECT_EQ(ReadDecompressedFileContents(path), "pbrt-zigpbrt-zig");
    for (size_t offset : {0u, 2u, 12u, 14u, 23u, 31u, 32u}) {
        std::string broken = member;
        broken[offset] ^= 1;
        ExpectInvalidGzip(gzip.empty + broken + gzip.empty);
    }
    for (size_t cut = 1; cut < member.size(); ++cut)
        ExpectInvalidGzip(gzip.empty + member.substr(0, cut));

    // This DEFLATE stream would decode only with "pbrt-zig" as a preset
    // dictionary. A new gzip member must start with an empty history.
    const std::string dependent = GzipBytes(
        "\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff\x2b\x80\xd2\x00"
        "\x80\x47\x34\xf3\x08\x00\x00\x00");
    ExpectInvalidGzip(member + dependent);
    ExpectInvalidGzip(member + dependent + gzip.empty);
}
}  // namespace
