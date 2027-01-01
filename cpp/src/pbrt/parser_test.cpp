// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/print.h>
#include <pbrt/util/file.h>
#include <pbrt/options.h>
#include <pbrt/cameras.h>
#include <pbrt/paramdict.h>
#include <pbrt/parser.h>
#include <pbrt/samplers.h>
#include <pbrt/scene.h>
#include <pbrt/textures.h>
#include <pbrt/pbrt.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/mesh.h>
#include <pbrt/util/pstd.h>

#include <fstream>
#include <initializer_list>
#include <limits>
#include <string>
#include <vector>

#include <cstdlib>

#include <iostream>

#include <sys/syscall.h>

#include <unistd.h>

using namespace pbrt;

static std::string inTestDir(const std::string &path) {
    return path;
}

static std::vector<std::string> extract(Tokenizer *t) {
    std::vector<std::string> tokens;
    while (true) {
        pstd::optional<Token> tok = t->Next();
        if (!tok)
            return tokens;
        tokens.push_back(std::string(tok->token.begin(), tok->token.end()));
    }
}

static void checkTokens(Tokenizer *t, std::initializer_list<std::string> expected) {
    std::vector<std::string> tokens = extract(t);
    auto iter = expected.begin();
    for (const std::string &s : tokens) {
        EXPECT_TRUE(iter != expected.end());
        EXPECT_EQ(*iter, s);
        ++iter;
    }
    EXPECT_TRUE(iter == expected.end());
}

TEST(TextureParameters, DotsDefaultToWhiteInside) {
    Allocator alloc;
    ParameterDictionary dict;
    NamedTextures textures;
    TextureParameterDictionary params(&dict, &textures);
    auto scalar = FloatDotsTexture::Create(Transform(), params, nullptr, alloc);
    auto spectrum = SpectrumDotsTexture::Create(Transform(), params, SpectrumType::Albedo,
                                                nullptr, alloc);
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.5f);
    int inside = 0, outside = 0;
    for (int y = -4; y <= 4; ++y)
        for (int x = -4; x <= 4; ++x) {
            TextureEvalContext ctx;
            ctx.uv = Point2f(.5f * x, .5f * y);
            bool dot = InsidePolkaDot(ctx.uv);
            dot ? ++inside : ++outside;
            Float expected = dot ? 1 : 0;
            EXPECT_EQ(expected, scalar->Evaluate(ctx));
            SampledSpectrum s = spectrum->Evaluate(ctx, lambda);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_EQ(expected, s[i]);
        }
    EXPECT_GT(inside, 0);
    EXPECT_GT(outside, 0);
}

TEST(Parser, TokenizerBasics) {
    std::vector<std::string> errors;
    auto err = [&](const char *err, const FileLoc *) { errors.push_back(err); };

    {
        auto t =
            Tokenizer::CreateFromString("Shape \"sphere\" \"float radius\" [1]", err);
        ASSERT_TRUE(t.get() != nullptr);
        checkTokens(t.get(), {"Shape", "\"sphere\"", "\"float radius\"", "[", "1", "]"});
    }

    {
        auto t =
            Tokenizer::CreateFromString("Shape \"sphere\"\n\"float radius\" [1]", err);
        ASSERT_TRUE(t.get() != nullptr);
        checkTokens(t.get(), {"Shape", "\"sphere\"", "\"float radius\"", "[", "1", "]"});
    }

    {
        auto t = Tokenizer::CreateFromString(R"(
Shape"sphere" # foo bar [
"float radius\"" 1)",
                                             err);
        ASSERT_TRUE(t.get() != nullptr);
        checkTokens(t.get(),
                    {"Shape", "\"sphere\"", "# foo bar [", R"("float radius"")", "1"});
    }
}

TEST(Parser, TokenizerErrors) {
    {
        bool gotError = false;
        auto err = [&](const char *err, const FileLoc *) {
            gotError = !strcmp(err, "premature EOF");
        };
        auto t = Tokenizer::CreateFromString(
            "Shape\"sphere\"\t\t # foo bar\n\"float radius", err);
        ASSERT_TRUE(t.get() != nullptr);
        extract(t.get());
        EXPECT_TRUE(gotError);
    }

    {
        bool gotError = false;
        auto err = [&](const char *err, const FileLoc *) {
            gotError = !strcmp(err, "premature EOF");
        };
        auto t = Tokenizer::CreateFromString(
            "Shape\"sphere\"\t\t # foo bar\n\"float radius", err);
        ASSERT_TRUE(t.get() != nullptr);
        extract(t.get());
        EXPECT_TRUE(gotError);
    }

    {
        bool gotError = false;
        auto err = [&](const char *err, const FileLoc *) {
            gotError = !strcmp(err, "premature EOF");
        };
        auto t = Tokenizer::CreateFromString(
            "Shape\"sphere\"\t\t # foo bar\n\"float radius\\", err);
        ASSERT_TRUE(t.get() != nullptr);
        extract(t.get());
        EXPECT_TRUE(gotError);
    }

    {
        bool gotError = false;
        auto err = [&](const char *err, const FileLoc *) {
            gotError = !strcmp(err, "unterminated string");
        };
        auto t = Tokenizer::CreateFromString(
            "Shape\"sphere\"\t\t # foo bar\n\"float radius\n\" 5", err);
        ASSERT_TRUE(t.get() != nullptr);
        extract(t.get());
        EXPECT_TRUE(gotError);
    }
}

TEST(Parser, TokenizeFile) {
    std::string filename = inTestDir("test.tok");
    std::ofstream out(filename);
    out << R"(
WorldBegin # hello
Integrator "deep" "float density" [ 2 2.66612 -5e-51]
)";
    out.close();
    ASSERT_TRUE(out.good());

    auto err = [](const char *err, const FileLoc *) {
        EXPECT_TRUE(false) << "Unexpected error: " << err;
    };
    // Windows won't let us remove the file on disk if we hold on to a mapping
    // view. So enclose the tokenizer in a scope so that it releases any file
    // mapping view before the remove.
    {
        auto t = Tokenizer::CreateFromFile(filename, err);
        ASSERT_TRUE(t.get() != nullptr);
        checkTokens(t.get(), {"WorldBegin", "# hello", "Integrator", "\"deep\"",
                              "\"float density\"", "[", "2", "2.66612", "-5e-51", "]"});
    }

    EXPECT_EQ(0, remove(filename.c_str()));
}

TEST(Parser, EmptyFile) {
    std::string filename = inTestDir("test_empty.tok");
    {
        std::ofstream out(filename);
        ASSERT_TRUE(out.good());
    }

    auto err = [](const char *err, const FileLoc *) {
        EXPECT_TRUE(false) << "Unexpected error: " << err;
    };
    {
        auto t = Tokenizer::CreateFromFile(filename, err);
        ASSERT_TRUE(t.get() != nullptr);
        checkTokens(t.get(), {});
    }

    EXPECT_EQ(0, remove(filename.c_str()));
}

TEST(Parser, ParseIntMinValue) {
    struct IntCaptureTarget : public ParserTarget {
        std::vector<int> capturedInts;
        std::vector<Float> capturedFloats;
        void Scale(Float, Float, Float, FileLoc) override {}
        void Shape(const std::string &, ParsedParameterVector, FileLoc) override {}
        void Option(const std::string &, const std::string &, FileLoc) override {}
        void Identity(FileLoc) override {}
        void Translate(Float, Float, Float, FileLoc) override {}
        void Rotate(Float, Float, Float, Float, FileLoc) override {}
        void LookAt(Float, Float, Float, Float, Float, Float, Float, Float, Float,
                    FileLoc) override {}
        void ConcatTransform(Float[16], FileLoc) override {}
        void Transform(Float[16], FileLoc) override {}
        void CoordinateSystem(const std::string &, FileLoc) override {}
        void CoordSysTransform(const std::string &, FileLoc) override {}
        void ActiveTransformAll(FileLoc) override {}
        void ActiveTransformEndTime(FileLoc) override {}
        void ActiveTransformStartTime(FileLoc) override {}
        void TransformTimes(Float, Float, FileLoc) override {}
        void ColorSpace(const std::string &, FileLoc) override {}
        void PixelFilter(const std::string &, ParsedParameterVector, FileLoc) override {}
        void Film(const std::string &, ParsedParameterVector, FileLoc) override {}
        void Accelerator(const std::string &, ParsedParameterVector, FileLoc) override {}
        void Integrator(const std::string &, ParsedParameterVector params,
                        FileLoc) override {
            for (const ParsedParameter *p : params) {
                if (p->name == "vals")
                    capturedInts.assign(p->ints.begin(), p->ints.end());
                else if (p->name == "fvals")
                    capturedFloats.assign(p->floats.begin(), p->floats.end());
            }
        }
        void Camera(const std::string &, ParsedParameterVector, FileLoc) override {}
        void MakeNamedMedium(const std::string &, ParsedParameterVector,
                             FileLoc) override {}
        void MediumInterface(const std::string &, const std::string &,
                             FileLoc) override {}
        void Sampler(const std::string &, ParsedParameterVector, FileLoc) override {}
        void WorldBegin(FileLoc) override {}
        void AttributeBegin(FileLoc) override {}
        void AttributeEnd(FileLoc) override {}
        void Attribute(const std::string &, ParsedParameterVector, FileLoc) override {}
        void Texture(const std::string &, const std::string &, const std::string &,
                     ParsedParameterVector, FileLoc) override {}
        void Material(const std::string &, ParsedParameterVector, FileLoc) override {}
        void MakeNamedMaterial(const std::string &, ParsedParameterVector,
                               FileLoc) override {}
        void NamedMaterial(const std::string &, FileLoc) override {}
        void LightSource(const std::string &, ParsedParameterVector, FileLoc) override {}
        void AreaLightSource(const std::string &, ParsedParameterVector,
                             FileLoc) override {}
        void ReverseOrientation(FileLoc) override {}
        void ObjectBegin(const std::string &, FileLoc) override {}
        void ObjectEnd(FileLoc) override {}
        void ObjectInstance(const std::string &, FileLoc) override {}
        void EndOfFiles() override {}
    };

    IntCaptureTarget target;
    ParseString(
        &target,
        "Integrator \"path\" \"integer vals\" [ -2147483648 2147483647 0 -1 ] "
        "\"float fvals\" [ 10000000000 ]");

    ASSERT_EQ(4, target.capturedInts.size());
    EXPECT_EQ(std::numeric_limits<int>::lowest(), target.capturedInts[0]);
    EXPECT_EQ(std::numeric_limits<int>::max(), target.capturedInts[1]);
    EXPECT_EQ(0, target.capturedInts[2]);
    EXPECT_EQ(-1, target.capturedInts[3]);

    ASSERT_EQ(1, target.capturedFloats.size());
    EXPECT_FLOAT_EQ(1e10f, target.capturedFloats[0]);
}

TEST(PlyMesh, MixedFaceIndicesConvertAndDisplace) {
    std::string filename = inTestDir("test_mixed_face_indices.ply");
    {
        std::ofstream out(filename);
        out << R"(ply
format ascii 1.0
element vertex 5
property float x
property float y
property float z
property float u
property float v
element face 3
property list uchar int vertex_indices
property int face_indices
end_header
0 0 0 0 0
1 0 0 1 0
0 1 0 0 1
1 1 0 1 1
2 0.5 0 1 0.5
3 0 1 2 10
5 0 1 4 3 2 20
4 0 1 3 2 30
)";
        ASSERT_TRUE(out.good());
    }

    TriQuadMesh mesh = TriQuadMesh::ReadPLY(filename);
    EXPECT_EQ(0, remove(filename.c_str()));

    ASSERT_EQ(3, mesh.triIndices.size());
    ASSERT_EQ(4, mesh.quadIndices.size());
    ASSERT_EQ(1, mesh.triFaceIndices.size());
    ASSERT_EQ(1, mesh.quadFaceIndices.size());
    EXPECT_EQ(10, mesh.triFaceIndices[0]);
    EXPECT_EQ(30, mesh.quadFaceIndices[0]);

    TriQuadMesh triOnly = mesh;
    triOnly.ConvertToOnlyTriangles();
    EXPECT_TRUE(triOnly.quadIndices.empty());
    EXPECT_TRUE(triOnly.quadFaceIndices.empty());
    ASSERT_EQ(9, triOnly.triIndices.size());
    ASSERT_EQ(3, triOnly.triFaceIndices.size());
    EXPECT_EQ(10, triOnly.triFaceIndices[0]);
    EXPECT_EQ(30, triOnly.triFaceIndices[1]);
    EXPECT_EQ(30, triOnly.triFaceIndices[2]);

    // Serial DFS displacement path (small mesh).
    TriQuadMesh displaced = mesh.Displace(
        [](Point3f p0, Point3f p1) { return Distance(p0, p1); }, 0.6f,
        [](Point3f *, const Normal3f *, const Point2f *, int) {});
    EXPECT_TRUE(displaced.quadIndices.empty());
    EXPECT_TRUE(displaced.quadFaceIndices.empty());
    size_t nTris = displaced.triIndices.size() / 3;
    EXPECT_GT(nTris, 3u);
    ASSERT_EQ(nTris, displaced.triFaceIndices.size());
    int count10 = 0, count30 = 0;
    for (int fi : displaced.triFaceIndices) {
        EXPECT_TRUE(fi == 10 || fi == 30) << "Unexpected face index " << fi;
        if (fi == 10)
            ++count10;
        else if (fi == 30)
            ++count30;
    }
    EXPECT_GT(count10, 1);
    EXPECT_GT(count30, 2);

    // Parallel level-synchronous displacement path (estTris >= 8192).
    TriQuadMesh displacedPar = mesh.Displace(
        [](Point3f p0, Point3f p1) { return Distance(p0, p1); }, 0.02f,
        [](Point3f *, const Normal3f *, const Point2f *, int) {});
    EXPECT_TRUE(displacedPar.quadIndices.empty());
    EXPECT_TRUE(displacedPar.quadFaceIndices.empty());
    size_t nTrisPar = displacedPar.triIndices.size() / 3;
    EXPECT_GT(nTrisPar, 8192u);
    ASSERT_EQ(nTrisPar, displacedPar.triFaceIndices.size());
    int parCount10 = 0, parCount30 = 0;
    for (int fi : displacedPar.triFaceIndices) {
        EXPECT_TRUE(fi == 10 || fi == 30) << "Unexpected face index " << fi;
        if (fi == 10)
            ++parCount10;
        else if (fi == 30)
            ++parCount30;
    }
    EXPECT_GT(parCount10, 1000);
    EXPECT_GT(parCount30, 2000);

    // Binary little-endian fast-path PLY reader (TryReadPLYBinaryLE) with mixed faces.
    std::string binFilename = inTestDir("test_mixed_face_indices_bin.ply");
    {
        std::ofstream out(binFilename, std::ios::binary);
        out << "ply\n"
               "format binary_little_endian 1.0\n"
               "element vertex 5\n"
               "property float x\n"
               "property float y\n"
               "property float z\n"
               "property float u\n"
               "property float v\n"
               "element face 3\n"
               "property list uchar int vertex_indices\n"
               "property int face_indices\n"
               "end_header\n";
        float verts[5][5] = {
            {0.f, 0.f, 0.f, 0.f, 0.f}, {1.f, 0.f, 0.f, 1.f, 0.f},
            {0.f, 1.f, 0.f, 0.f, 1.f}, {1.f, 1.f, 0.f, 1.f, 1.f},
            {2.f, 0.5f, 0.f, 1.f, 0.5f},
        };
        out.write(reinterpret_cast<const char *>(verts), sizeof(verts));
        auto writeFace = [&](std::initializer_list<int32_t> idx, int32_t fi) {
            uint8_t n = uint8_t(idx.size());
            out.write(reinterpret_cast<const char *>(&n), 1);
            for (int32_t v : idx)
                out.write(reinterpret_cast<const char *>(&v), 4);
            out.write(reinterpret_cast<const char *>(&fi), 4);
        };
        writeFace({0, 1, 2}, 10);
        writeFace({0, 1, 4, 3, 2}, 20);
        writeFace({0, 1, 3, 2}, 30);
        ASSERT_TRUE(out.good());
    }
    TriQuadMesh binMesh = TriQuadMesh::ReadPLY(binFilename);
    EXPECT_EQ(0, remove(binFilename.c_str()));
    ASSERT_EQ(3, binMesh.triIndices.size());
    ASSERT_EQ(4, binMesh.quadIndices.size());
    ASSERT_EQ(1, binMesh.triFaceIndices.size());
    ASSERT_EQ(1, binMesh.quadFaceIndices.size());
    EXPECT_EQ(10, binMesh.triFaceIndices[0]);
    EXPECT_EQ(30, binMesh.quadFaceIndices[0]);
}

TEST(PLY, WriteReadMixedTriQuadFaceIndices) {
    std::vector<Point3f> p = {{0, 0, 0}, {1, 0, 0}, {1, 1, 0}, {0, 1, 0}, {.5f, .5f, 1}};
    std::vector<Normal3f> n = {{0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 0, 1}, {0, 1, 0}};
    std::vector<Point2f> uv = {{0, 0}, {1, 0}, {1, 1}, {0, 1}, {.5f, .5f}};
    std::vector<int> tri = {0, 1, 4, 1, 2, 4};
    std::vector<int> quad = {0, 1, 3, 2};
    std::vector<int> faceIndices = {7, 8, 9};

    std::string filename = inTestDir("test_write_read_mixed.ply");
    ASSERT_TRUE(WritePLY(filename, tri, quad, p, n, uv, faceIndices));

    TriQuadMesh mesh = TriQuadMesh::ReadPLY(filename);
    EXPECT_EQ(0, remove(filename.c_str()));

    EXPECT_EQ(tri, mesh.triIndices);
    EXPECT_EQ(quad, mesh.quadIndices);
    EXPECT_EQ((std::vector<int>{7, 8}), mesh.triFaceIndices);
    EXPECT_EQ((std::vector<int>{9}), mesh.quadFaceIndices);

    mesh.ConvertToOnlyTriangles();
    EXPECT_TRUE(mesh.quadIndices.empty());
    ASSERT_EQ(12u, mesh.triIndices.size());
    EXPECT_EQ((std::vector<int>{0, 1, 4, 1, 2, 4, 0, 1, 2, 0, 2, 3}), mesh.triIndices);
    EXPECT_EQ((std::vector<int>{7, 8, 9, 9}), mesh.triFaceIndices);
}


TEST(Parser, UnknownColorSpaceKeepsTheActiveSpace) {
    BasicScene scene;
    BasicSceneBuilder builder(&scene);
    ParseString(&builder, R"(
        ColorSpace "unknown-before-film"
        Film "rgb" "integer xresolution" 1 "integer yresolution" 1
        WorldBegin
        ColorSpace "ReC2020"
        Attribute "shape" "rgb Kd" [.5 .5 .5]
        ColorSpace "unknown-after-rec2020"
        Shape "sphere"
        AttributeBegin
            ColorSpace "dci-p3"
            ColorSpace "unknown-after-dci-p3"
            Shape "sphere"
        AttributeEnd
        Shape "sphere"
        ColorSpace "srgb"
        Shape "sphere" "rgb c" [.5 .5 .5]
    )");
    scene.GetCamera();
    scene.GetSampler();
    EXPECT_EQ(RGBColorSpace::sRGB, scene.filmColorSpace);
    ASSERT_EQ(4u, scene.shapes.size());
    const RGBColorSpace *expected[] = {RGBColorSpace::Rec2020, RGBColorSpace::DCI_P3,
                                       RGBColorSpace::Rec2020, RGBColorSpace::sRGB};
    for (int i = 0; i < 4; ++i) {
        const auto &dict = scene.shapes[i].parameters;
        EXPECT_EQ(expected[i], dict.ColorSpace());
        // The inherited attribute keeps its own color space even when a
        // later directive changes the space for explicit shape parameters.
        int inherited = 0, local = 0;
        for (const ParsedParameter *p : dict.GetParameterVector()) {
            if (p->name == "Kd") {
                ++inherited;
                EXPECT_TRUE(p->mayBeUnused);
                EXPECT_EQ(RGBColorSpace::Rec2020, p->colorSpace);
            } else if (p->name == "c") {
                ++local;
                EXPECT_FALSE(p->mayBeUnused);
                EXPECT_EQ(nullptr, p->colorSpace);
            }
        }
        EXPECT_EQ(1, inherited);
        EXPECT_EQ(i == 3 ? 1 : 0, local);
    }
}

namespace {
std::string FormatTestScene(const std::string &scene, bool upgrade = false,
                            bool toPly = false) {
    struct RestoreUpgrade {
        bool saved = Options->upgrade;
        ~RestoreUpgrade() { Options->upgrade = saved; }
    } restore;
    Options->upgrade = upgrade;
    // The zero-CRT runtime writes through both stdout and its own ostream.
    // Redirect both to the same stream, restoring them before any assertions.
    std::string path = StringPrintf("pbrt-format-%d.txt", getpid());
    if (FileExists(path))
        return {};
    FILE *file = fopen(path.c_str(), "wb");
    if (!file)
        return {};
    {
        struct RestoreStreams {
            FILE *savedOut = stdout;
            std::ostream savedCout = std::cout;
            ~RestoreStreams() {
                std::cout.flush();
                std::cout = savedCout;
                stdout = savedOut;
            }
        } streams;
        std::cout.flush();
        stdout = file;
        std::cout = std::ostream(file);
        FormattingParserTarget target(toPly, upgrade);
        ParseString(&target, scene);
    }
    EXPECT_EQ(0, fclose(file));
    std::string output = ReadFileContents(path);
    EXPECT_TRUE(RemoveFile(path));
    return output;
}

TEST(Parser, FormatScene) {
    const char *scene = R"(LookAt 0 0 5 0 0 0 0 1 0
Camera "perspective" "float fov" 45
Film "rgb" "string filename" "out.exr"
WorldBegin
# a comment
AttributeBegin
  Material "diffuse" "rgb reflectance" [ .5 .5 .5 ]
  Shape "sphere" "float radius" 2 "bool flag" true "string s" ["a" "b"]
AttributeEnd
TransformBegin
Translate 1 2 3
TransformEnd
Attribute "shape" "integer n" [1 2 3]
Shape "trianglemesh" "point3 P" [0 0 0 1 0 0 0 1 0 0.123456 0.234567 0.345678 0.456789 0.567891 0.678912 0.789123 0.891234 0.912345 1.5 2.5 3.5 4.5 5.5 6.5] "integer indices" [0 1 2])";
    const char *expected = R"(LookAt 0 0 5
    0 0 0
    0 1 0
Camera "perspective"
    "float fov" [ 45 ]
Film "rgb"
    "string filename" [ "out.exr" ]


WorldBegin

# a comment

AttributeBegin
    Material "diffuse"
        "rgb reflectance" [ 0.5 0.5 0.5 ]
    Shape "sphere"
        "string s" [ "a" "b" ]
        "bool flag" [ true ]
        "float radius" [ 2 ]
AttributeEnd
AttributeBegin
    Translate 1 2 3
AttributeEnd
Attribute "shape"     "integer n" [ 1 2 3 ]

Shape "trianglemesh"
    "integer indices" [ 0 1 2 ]
    "point3 P" [ 0 0 0 1 0 0 0 1 0 0.123456 0.234567 0.345678 0.456789 0.567891 0.678912 )"
                          R"(
                 0.789123 0.891234 0.912345 1.5 2.5 3.5 4.5 5.5 6.5 ]
)";
    EXPECT_EQ(expected, FormatTestScene(scene));
}

TEST(Parser, UpgradeScene) {
    const char *scene = R"(Sampler "lowdiscrepancy"
PixelFilter "gaussian" "float xwidth" 2 "float alpha" 2
Film "image" "float scale" 2
WorldBegin
Texture "t" "color" "imagemap" "string filename" "a.png" "bool trilinear" true
Material "plastic" "color Kd" [0.1 0.2 0.3] "color Ks" [0 0 0] "float roughness" 0.1
Material "uber" "texture Kd" "t" "float index" 1.33
LightSource "point" "blackbody I" [5500 2] "integer samples" 4
AreaLightSource "area" "color L" [1 1 1]
Shape "loopsubdiv" "integer nlevels" 2 "point P" [0 0 0 1 0 0 0 1 0] "integer indices" [0 1 2])";
    const char *expected = R"(Sampler "paddedsobol"
PixelFilter "gaussian"
    "float xradius" [ 2 ]
    "float sigma" [ 0.5 ]
Film "rgb"
    "float iso" [ 200 ]


WorldBegin

Texture "t" "spectrum" "imagemap"
    "string filter" "trilinear"
    "string filename" [ "a.png" ]
Material "diffuse"
    "rgb reflectance" [ 0.1 0.2 0.3 ]
Material "coateddiffuse"
    "texture reflectance" [ "t" ]
LightSource "point"
    "float scale" [2]
    "blackbody I" [ 5500 ]
AreaLightSource "diffuse"
    "rgb L" [ 1 1 1 ]
Shape "loopsubdiv"
    "integer levels" [ 2 ]
    "integer indices" [ 0 1 2 ]
    "point3 P" [ 0 0 0 1 0 0 0 1 0 ]
)";
    EXPECT_EQ(expected, FormatTestScene(scene, true));
}

TEST(Parser, FormatTransformsMediaAndInstances) {
    const char *scene = R"(Option "bool disablepixeljitter" true
Identity TransformTimes 0 1 ActiveTransform StartTime
Translate 1 2 3 ActiveTransform EndTime Rotate 90 0 1 0 ActiveTransform All
Scale 2 3 4
Transform [1 0 0 0 0 1 0 0 0 0 1 0 2 3 4 1]
ConcatTransform [1 0 0 0 0 1 0 0 0 0 1 0 0 1 0 1]
CoordinateSystem "stage" CoordSysTransform "stage"
ColorSpace "rec2020" Accelerator "bvh" Integrator "path"
MakeNamedMedium "fog" "string type" "homogeneous"
WorldBegin
MediumInterface "fog" ""
ObjectBegin "unit"
AttributeBegin ReverseOrientation
MakeNamedMaterial "mat" "string type" "diffuse" NamedMaterial "mat"
Include "short.pbrt" Import "parts.pbrt"
AttributeEnd ObjectEnd ObjectInstance "unit")";
    const char *expected = R"(Option "bool disablepixeljitter" true
Identity
TransformTimes 0 1
ActiveTransform StartTime
Translate 1 2 3
ActiveTransform EndTime
Rotate 90 0 1 0
ActiveTransform All
Scale 2 3 4
Transform [ 1 0 0 0 0 1 0 0 0 0 1 0 2 3 4 1  ]
ConcatTransform [ 1 0 0 0 0 1 0 0 0 0 1 0 0 1 0 1  ]
CoordinateSystem "stage"
CoordSysTransform "stage"
ColorSpace "rec2020"
Accelerator "bvh"
Integrator "path"
MakeNamedMedium "fog"
    "string type" [ "homogeneous" ]



WorldBegin

MediumInterface "fog" ""
ObjectBegin "unit"

AttributeBegin
    ReverseOrientation
    MakeNamedMaterial "mat"
        "string type" [ "diffuse" ]
    NamedMaterial "mat"
    Include "short.pbrt"
    Import "parts.pbrt"
AttributeEnd
ObjectEnd
ObjectInstance "unit"
)";
    EXPECT_EQ(expected, FormatTestScene(scene));
}

TEST(Parser, UpgradeProjectionAndSampleStrategy) {
    const char *scene = R"(Camera "environment"
Sampler "random" "integer pixelsamples" 8
Integrator "directlighting" "float rrthreshold" 1 "string lightsamplestrategy" "spatial"
WorldBegin
Texture "factor" "float" "scale" "float tex1" 2 "float tex2" 3
LightSource "infinite" "string mapname" "sky.exr" "color L" [2 2 2]
Shape "trianglemesh" "point P" [0 0 0 1 0 0 0 1 0] "integer indices" [0 1 2]
WorldEnd)";
    const char *expected = R"(Camera "spherical" "string mapping" "equirectangular"
Sampler "independent"
    "integer pixelsamples" [ 8 ]
Integrator "path"
    "string lightsamplestrategy" "bvh"
    "integer maxdepth" [ 1 ]


WorldBegin

Texture "factor" "float" "scale"
    "float scale" [ 3 ]
    "float tex" [ 2 ]
LightSource "infinite"
    "float scale" [2]
    "string filename" "sky.exr"
Shape "trianglemesh"
    "point3 P" [ 0 0 0 1 0 0 0 1 0 ]
)";
    EXPECT_EQ(expected, FormatTestScene(scene, true));
}

TEST(Parser, UpgradeNamedGlassMixAndUVs) {
    const char *scene = R"(WorldBegin
MakeNamedMaterial "glass" "string type" "glass" "float index" 1.5
MakeNamedMaterial "chalk" "string type" "matte" "color Kd" [.25 .5 .75]
Material "mix" "string namedmaterial1" "glass" "string namedmaterial2" "chalk"
    "color amount" [0 .5 1]
Shape "trianglemesh" "point P" [0 0 0 1 0 0 0 1 0] "float st" [0 0 1 0 0 1]
    "texture shadowalpha" "mask" "bool discarddegenerateUVs" false)";
    // The old mix weighted the first named material, so its operands swap.
    const char *expected = R"(

WorldBegin

MakeNamedMaterial "glass"
    "string type" [ "dielectric" ]
    "float eta" [ 1.5 ]
MakeNamedMaterial "chalk"
    "string type" [ "diffuse" ]
    "rgb reflectance" [ 0.25 0.5 0.75 ]
Material "mix"
    "float amount" [ 0.5 ]
    "string materials" [ "chalk" "glass" ]
Shape "trianglemesh"
    "point2 uv" [ 0 0 1 0 0 1 ]
    "point3 P" [ 0 0 0 1 0 0 0 1 0 ]
)";
    EXPECT_EQ(expected, FormatTestScene(scene, true));
}

TEST(Parser, FormatLargeMeshesAsPly) {
    std::string small = R"(Shape "trianglemesh" "point3 P" [0 0 0 1 0 0 0 1 0])";
    std::string inlineMesh = "Shape \"trianglemesh\"\n"
                             "    \"point3 P\" [ 0 0 0 1 0 0 0 1 0 ]\n";
    EXPECT_EQ(inlineMesh, FormatTestScene(small, false, true));
    // An external prefix can direct the formatter outside the test directory.
    if (const char *prefix = std::getenv("PLY_PREFIX"))
        if (std::string(prefix).find_first_of("/\\:\"") != std::string::npos)
            return;

    std::string dir = StringPrintf("pbrt-ply-%d", getpid());
    ASSERT_EQ(0, sys_mkdir(dir.c_str()));
    if (chdir(dir.c_str()) != 0) {
        rmdir(dir.c_str());
        FAIL();
    }
    struct Cleanup {
        std::string dir;
        ~Cleanup() {
            EXPECT_EQ(0, chdir(".."));
            EXPECT_EQ(0, rmdir(dir.c_str()));
        }
    } cleanup{dir};

    std::string indices, positions;
    for (int i = 0; i < 200; ++i)
        indices += StringPrintf("%d %d %d ", i % 7, (i + 1) % 7, (i + 2) % 7);
    for (int i = 0; i < 7; ++i)
        positions += StringPrintf("%d %d 1 ", i, i * i);
    std::string scene = StringPrintf(
        "WorldBegin Shape \"trianglemesh\" \"integer indices\" [%s] \"point3 P\" [%s] "
        "\"float alpha\" 1\n%s", indices, positions, small);
    std::string output = FormatTestScene(scene, false, true);
    std::string start = "\n\nWorldBegin\n\nShape \"plymesh\" \"string filename\" \"";
    ASSERT_EQ(0u, output.find(start));
    auto end = output.find('"', start.size());
    ASSERT_NE(std::string::npos, end);
    std::string path = output.substr(start.size(), end - start.size());
    ASSERT_TRUE(HasExtension(path, "ply"));
    ASSERT_TRUE(FileExists(path));
    EXPECT_EQ(start + path + "\"\n    \"float alpha\" [ 1 ]\n" + inlineMesh, output);
    TriQuadMesh mesh = TriQuadMesh::ReadPLY(path);
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_EQ(600u, mesh.triIndices.size());
    ASSERT_EQ(7u, mesh.p.size());
    for (int i = 0; i < 600; ++i)
        EXPECT_EQ((i / 3 + i % 3) % 7, mesh.triIndices[i]);
    for (int i = 0; i < 7; ++i)
        EXPECT_EQ(Point3f(i, i * i, 1), mesh.p[i]);
}

}  // namespace
