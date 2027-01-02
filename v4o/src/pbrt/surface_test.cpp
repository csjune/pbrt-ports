// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/bsdf.h>
#include <pbrt/bssrdf.h>
#include <pbrt/testparams.h>
#include <pbrt/textures.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/file.h>
#include <pbrt/util/image.h>

#include <ImfChannelList.h>
#include <ImfFrameBuffer.h>
#include <ImfHeader.h>
#include <ImfInputPart.h>
#include <ImfMultiPartInputFile.h>
#include <ImfRgbaFile.h>
#include <ImfTiledInputPart.h>

#include <vector>

namespace {
using namespace pbrt;

TEST(Hair, AbsorptionCoefficients) {
    auto lambda = SampledWavelengths::SampleVisible(.25f);
    // One part pheomelanin and half a part eumelanin, in linear RGB.
    auto fromPigment = HairBxDF::SigmaAFromConcentration(.5f, 1).Sample(lambda);
    RGBUnboundedSpectrum reference(*RGBColorSpace::sRGB, RGB(.3965f, .7485f, 1.735f));
    auto expected = reference.Sample(lambda);
    // At beta_n = 1/2 the effective path length is 5.50928125. A
    // reflectance of 2^-k therefore gives k^2 (log 2 / 5.50928125)^2.
    SampledSpectrum r;
    for (int i = 0; i < NSpectrumSamples; ++i)
        r[i] = Float(1) / (1 << (i % 4));
    auto fromColor = HairBxDF::SigmaAFromReflectance(r, .5f, lambda);
    for (int i = 0; i < NSpectrumSamples; ++i) {
        EXPECT_NEAR(expected[i], fromPigment[i], 2e-6);
        EXPECT_NEAR(Sqr(i % 4) * .015829275381012833, fromColor[i], 1e-7);
    }
}

TEST(Hair, TiltedScaleDensity) {
    auto mode = TransportMode::Radiance;
    auto flags = BxDFReflTransFlags::All;
    for (Float h : {-.625f, .375f}) {
        Vector3f wo(.6f, 0, .8f);
        HairBxDF hair(h, 1.55f, SampledSpectrum(0), .35f, .4f, 3);
        for (Float uc : {.003f, .5f, .985f, .9999f}) {
            auto s = hair.Sample_f(wo, uc, {.375f, .625f}, mode, flags);
            ASSERT_TRUE(s.has_value());
            Float pdf = hair.PDF(wo, s->wi, mode, flags);
            EXPECT_GT(pdf, 0);
            EXPECT_NEAR(1, LengthSquared(s->wi), 1e-6);
            EXPECT_NEAR(s->pdf, pdf, 5e-6 * pdf);
            // Without absorption the lobe weights sum to one, so the PDF
            // also equals the projected scattering function in each channel.
            auto f = hair.f(wo, s->wi, mode);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_NEAR(pdf, f[i] * AbsCosTheta(s->wi), 3e-5 * pdf);
        }
    }
}

TEST(BxDF, DirectionalAndHemisphericalAlbedo) {
    // Equal peak reflectance and transmittance give a 50/50 split.
    // For each lobe the two outgoing cosines sum to one.
    SampledSpectrum r(.25f), t(.25f);
    r[0] = .125f;
    t[1] = .0625f;
    DiffuseTransmissionBxDF diffuse(r, t);
    BxDF bxdf = &diffuse;
    const Float uc[] = {.25f, .75f, .75f, .25f};
    const Point2f wo[] = {{.125f, 0}, {.375f, .5f}, {.625f, .5f}, {.875f, 0}};
    const Point2f wi[] = {{.5f, .5f}, {.25f, .75f}, {.5f, .25f}, {.75f, .25f}};
    EXPECT_EQ(SampledSpectrum(0), bxdf.rho(Vector3f(1, 0, 0), uc, wi));
    for (SampledSpectrum a : {bxdf.rho(Vector3f(.6f, 0, .8f), uc, wi),
                              bxdf.rho(Vector3f(.6f, 0, -.8f), uc, wi),
                              bxdf.rho(wo, uc, wi)})
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_NEAR(r[i] + t[i], a[i], 1e-6);
}

TEST(ThinDielectric, MultipleInternalReflections) {
    ThinDielectricBxDF sheet(1.5f);
    Vector3f n(0, 0, 1);
    auto mode = TransportMode::Radiance;
    auto all = BxDFReflTransFlags::All;
    // Each interface reflects 1/25 at normal incidence. Summing all
    // internal round trips gives reflectance 2*(1/25)/(1+1/25) = 1/13.
    for (bool reflect : {true, false}) {
        Vector3f wi = reflect ? n : -n;
        Float expected = reflect ? Float(1) / 13 : Float(12) / 13;
        auto flags = reflect ? BxDFReflTransFlags::Reflection
                             : BxDFReflTransFlags::Transmission;
        for (auto allowed : {all, flags}) {
            auto s = sheet.Sample_f(n, reflect ? .06f : .08f, {}, mode, allowed);
            ASSERT_TRUE(s.has_value());
            EXPECT_EQ(wi, s->wi);
            EXPECT_EQ(reflect, s->IsReflection());
            EXPECT_TRUE(s->IsSpecular());
            EXPECT_NEAR(allowed == all ? expected : 1, s->pdf, 1e-6);
            EXPECT_NEAR(expected, s->f[0], 1e-6);
            EXPECT_EQ(0, sheet.PDF(n, wi, mode, allowed));
            EXPECT_EQ(SampledSpectrum(0), sheet.f(n, wi, mode));
        }
    }
}

TEST(BSSRDF, UniformDiskProfileAndProbe) {
    // A uniform disk of unit optical radius has radial marginal 2*r*rho,
    // cumulative mass rho*r^2 and effective albedo rho. Linear samples
    // allow the Catmull-Rom interpolant to reproduce it exactly.
    BSSRDFTable table(5, 5, {});
    for (int i = 0; i < 5; ++i) {
        Float rho = i * .25f;
        table.rhoEff[i] = table.rhoSamples[i] = rho;
        for (int j = 0; j < 5; ++j) {
            Float r = table.radiusSamples[j] = j * .25f;
            table.profile[5 * i + j] = 2 * r * rho;
            table.profileCDF[5 * i + j] = rho * r * r;
        }
    }
    SampledSpectrum a, s, rho(.375f), mfp(.5f);
    mfp[1] = 1;
    rho[1] = .625f;
    SubsurfaceFromDiffuse(table, rho, mfp, &a, &s);
    Point3f po(1, 2, 3);
    Normal3f n(0, 0, 1);
    TabulatedBSSRDF disk(po, n, Vector3f(n), 1.3f, a, s, &table);
    BSSRDF model = &disk;
    auto profile = disk.Sr(.1875f);
    auto density = disk.PDF_Sr(.1875f);
    for (int i = 0; i < NSpectrumSamples; ++i) {
        EXPECT_NEAR(rho[i] / mfp[i], s[i], 1e-6);
        EXPECT_NEAR((1 - rho[i]) / mfp[i], a[i], 1e-6);
        EXPECT_NEAR(rho[i] / (Pi * Sqr(mfp[i])), profile[i], 2e-6);
        EXPECT_NEAR(1 / (Pi * Sqr(mfp[i])), density[i], 2e-6);
    }
    EXPECT_EQ(SampledSpectrum(0), disk.Sr(2));
    EXPECT_EQ(SampledSpectrum(0), disk.PDF_Sr(2));
    // At this distance only the longer mean free path still contributes to
    // Sp. Projection along x removes the large offset, so the x strategy
    // contributes to every channel even where the z strategy has no support.
    Point3f far = po + Vector3f(.625f, .125f, .125f);
    auto value = disk.Sp(far);
    Normal3f tilted(.6f, 0, -.8f);
    auto projected = disk.PDF_Sp(far, tilted);
    EXPECT_EQ(projected, disk.PDF_Sp(far, -tilted));
    for (int i = 0; i < NSpectrumSamples; ++i) {
        EXPECT_NEAR(i == 1 ? profile[i] : 0, value[i], 2e-6);
        EXPECT_NEAR((i == 1 ? .55f : .15f) * density[i], projected[i], 2e-6);
    }
    // Radius and segment endpoints are sampled from wavelength zero.
    Vector3f firstAxis;
    for (Float u : {.125f, .375f, .75f}) {
        auto seg = model.SampleSp(u, {.25f, 0});
        ASSERT_TRUE(seg.has_value());
        auto middle = Lerp(.5f, seg->p0, seg->p1);
        EXPECT_NEAR(.25f, Distance(po, middle), 2e-6);
        EXPECT_NEAR(.5f * std::sqrt(.999), Distance(po, seg->p0), 3e-6);
        EXPECT_NEAR(.5f * std::sqrt(.999), Distance(po, seg->p1), 3e-6);
        Vector3f axis = Normalize(seg->p1 - seg->p0);
        EXPECT_NEAR(u >= .5f ? 1 : 0, AbsDot(n, axis), 1e-6);
        if (u < .25f)
            firstAxis = axis;
        else
            EXPECT_NEAR(0, Dot(axis, firstAxis), 1e-6);
    }
    EXPECT_FALSE(model.SampleSp(.5f, {.9999f, 0}));
    TabulatedBSSRDF empty(po, n, Vector3f(n), 1.3f, SampledSpectrum(0),
                          SampledSpectrum(0), &table);
    EXPECT_FALSE(empty.SampleSr(.25f));
    // Distinct geometric and shading normals separate the PDF projection
    // weights (0.25 * 0.6 + 0.5 * 0.8) from the exit direction.
    SubsurfaceInteraction si;
    si.pi = Point3fi(po + Vector3f(.125f, .125f, .125f));
    si.n = Normal3f(.6f, 0, .8f);
    si.ns = n;
    si.dpdus = Vector3f(1, 0, 0);
    ScratchBuffer scratch;
    auto sample = model.ProbeIntersectionToSample(si, scratch);
    EXPECT_EQ(Vector3f(n), sample.wo);
    sample.Sw.Regularize();
    EXPECT_FALSE(sample.Sw.Sample_f(sample.wo, .5f, {.5f, .5f}, TransportMode::Radiance,
                                    BxDFReflTransFlags::Transmission));
    auto exit = sample.Sw.Sample_f(sample.wo, .5f, {.5f, .5f});
    ASSERT_TRUE(exit.has_value());
    EXPECT_EQ(sample.wo, exit->wi);
    EXPECT_NEAR(InvPi, exit->pdf, 1e-6);
    EXPECT_EQ(0, sample.Sw.PDF(sample.wo, -sample.wo));
    auto importance = sample.Sw.f(sample.wo, exit->wi, TransportMode::Importance);
    EXPECT_GT(importance[0], 0);
    EXPECT_NEAR(Sqr(1.3f) * importance[0], exit->f[0], 1e-6);
    for (int i = 0; i < NSpectrumSamples; ++i) {
        EXPECT_NEAR(profile[i], sample.Sp[i], 2e-6);
        EXPECT_NEAR(.55f * density[i], sample.pdf[i], 2e-6);
    }
}

TEST(Marble, TransformedSplineEndpoints) {
    PointTransformMapping mapping(Translate({0, -1, 0}));
    MarbleTexture marble(&mapping, 4, .5f, 2, 0);
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    // Zero variation isolates sin(2(y-1)). At -1, 0 and +1 the spline
    // selects the first, fourth and last Bezier control colors.
    auto check = [&](Float y, RGB c) {
        TextureEvalContext ctx;
        ctx.p = Point3f(0, y, 0);
        auto ref = RGBAlbedoSpectrum(*RGBColorSpace::sRGB, 1.5f * c).Sample(lambda);
        auto s = marble.Evaluate(ctx, lambda);
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_NEAR(ref[i], s[i], 3e-6);
    };
    check(1 - Pi / 4, RGB(.58f, .58f, .6f));
    check(1, RGB(.5f, .5f, .5f));
    check(1 + Pi / 4, RGB(.58f, .58f, .6f));
    // At phase pi/6 the fifth segment is evaluated with weights (1,3,3,1)/8.
    check(1 + Pi / 12, RGB(.535f, .53375f, .56375f));
}

// Use immutable fixtures because the Ptex cache can keep its files open.
std::string PtexPath(const char *name) {
    std::string source(__FILE__);
    return source.substr(0, source.find_last_of("/\\") + 1) + "../../../ll/tests/data/" + name;
}

TEST(Ptex, MissingFileReturnsBlackWithoutAffectingValidFaces) {
    auto path = PtexPath("quad-filter.ptx");
    auto missing = PtexPath("missing-filter.ptx");
    ASSERT_TRUE(FileExists(path));
    ASSERT_FALSE(FileExists(missing));
    TextureEvalContext ctx;
    ctx.faceIndex = 1;
    ctx.uv = Point2f(1, .25f);
    FloatPtexTexture good(path, ColorEncoding::Linear, 1);
    Float value = good.Evaluate(ctx);
    EXPECT_NEAR(.3548611403f, value, 3e-7);
    FloatPtexTexture scalar(missing, ColorEncoding::Linear, 4);
    SpectrumPtexTexture color(missing, ColorEncoding::sRGB, 4, SpectrumType::Albedo);
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    EXPECT_EQ(0, scalar.Evaluate(ctx));
    EXPECT_EQ(SampledSpectrum(0), color.Evaluate(ctx, lambda));
    EXPECT_EQ(value, good.Evaluate(ctx));
}

TEST(Ptex, SharedEdgesAndAnisotropicFootprints) {
    auto triangles = PtexPath("triangle-filter.ptx");
    auto quads = PtexPath("quad-filter.ptx");
    ASSERT_TRUE(FileExists(triangles));
    ASSERT_TRUE(FileExists(quads));
    FloatPtexTexture tri(triangles, ColorEncoding::Linear, 1);
    FloatPtexTexture quad(quads, ColorEncoding::Linear, 1);
    SpectrumPtexTexture mono(quads, ColorEncoding::Linear, 2, SpectrumType::Albedo);
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    // Reference values from PtexFilter::f_bspline with the given face,
    // (u,v), and two screen derivative vectors.
    auto check = [&](const FloatPtexTexture &texture, int face, Point2f uv,
                     Vector2f dx, Vector2f dy, Float expected) {
        TextureEvalContext ctx;
        ctx.faceIndex = face;
        ctx.uv = uv;
        ctx.dudx = dx.x;
        ctx.dvdx = dx.y;
        ctx.dudy = dy.x;
        ctx.dvdy = dy.y;
        EXPECT_NEAR(expected, texture.Evaluate(ctx), 3e-7) << face;
        if (&texture == &quad) {
            auto s = mono.Evaluate(ctx, lambda);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_NEAR(2 * expected, s[i], 6e-7) << face;
        }
    };
    // Rotating a sheared footprint changes the neighboring triangle's weight.
    check(tri, 0, {.625f, .25f}, {.7f, .2f}, {-.25f, .15f}, .5567013025f);
    check(tri, 0, {.625f, .25f}, {.7f, -.2f}, {.25f, .15f}, .5260953307f);
    check(tri, 1, {.125f, .25f}, {}, {}, .8173469901f);
    // The right edge of face 1 meets two smaller subfaces.
    check(quad, 1, {1, .25f}, {}, {}, .3548611403f);
    check(quad, 1, {1, .75f}, {}, {}, .5589376092f);
    check(quad, 2, {0, .5f}, {}, {}, .3529786468f);
    check(quad, 3, {0, .5f}, {}, {}, .5577223301f);
    check(quad, 3, {0, .75f}, {2, 0}, {0, 2}, .5265318751f);
    // Five faces share this vertex.
    check(quad, 4, {1, 0}, {}, {}, .3962418139f);
    check(quad, 4, {.9375f, .09375f}, {.25f, 0}, {0, .5f}, .3100119531f);
}

TEST(Ptex, TextureFactoriesShareLinearScaling) {
    std::string path = PtexPath("quad-filter.ptx");
    ASSERT_TRUE(FileExists(path));
    SceneParameters source;
    source.Add("string", "filename").AddString(path);
    source.Add("string", "encoding").AddString("linear");
    source.Floats("float", "scale", {.5f});
    auto dict = source.Dict();
    NamedTextures named;
    TextureParameterDictionary params(&dict, &named);
    Allocator alloc;
    auto f = FloatTexture::Create("ptex", Transform(), params, nullptr, alloc, false);
    auto s = SpectrumTexture::Create("ptex", Transform(), params, SpectrumType::Albedo,
                                     nullptr, alloc, false);
    ASSERT_TRUE(f.Is<FloatPtexTexture>());
    ASSERT_TRUE(s.Is<SpectrumPtexTexture>());
    TextureEvalContext ctx;
    ctx.faceIndex = 4;
    ctx.uv = {.9375f, .09375f};
    ctx.dudx = .25f;
    ctx.dvdy = .5f;
    // Reference B-spline footprint from SharedEdgesAndAnisotropicFootprints.
    constexpr Float expected = .5f * .3100119531f;
    EXPECT_NEAR(expected, f.Evaluate(ctx), 2e-7);
    auto spectrum = s.Evaluate(ctx, SampledWavelengths::SampleVisible(.375f));
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_NEAR(expected, spectrum[i], 2e-7);
    alloc.delete_object(f.Cast<FloatPtexTexture>());
    alloc.delete_object(s.Cast<SpectrumPtexTexture>());
}

TEST(Ptex, ColorEncodingAndScale) {
    // Two 4x4 quad faces. First face: R = 16 + 48*x, G = 32 + 64*y,
    // B = 128. Second face: constant (255,128,32).
    std::string rgb = PtexPath("rgb-filter.ptx");
    ASSERT_TRUE(FileExists(rgb));
    FloatPtexTexture c(rgb, ColorEncoding::Linear, 2);
    TextureEvalContext ctx;
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    // A cubic B-spline reproduces a linear ramp at an interior texel.
    ctx.faceIndex = 0;
    ctx.uv = Point2f(.375f, .625f);
    EXPECT_NEAR(2 * (64 + 160 + 128) / (3 * 255.f), c.Evaluate(ctx), 1e-6);
    // A one-face footprint averages all 16 texels.
    ctx.dudx = ctx.dvdy = 1;
    EXPECT_NEAR(2 * (88 + 128 + 128) / (3 * 255.f), c.Evaluate(ctx), 1e-6);
    // Decode the constant face to linear sRGB before scaling.
    ctx.faceIndex = 1;
    FloatPtexTexture srgb(rgb, ColorEncoding::sRGB, 2);
    float values[3];
    ASSERT_EQ(3, srgb.SampleTexture(ctx, values));
    EXPECT_NEAR(2, values[0], 1e-6);
    EXPECT_NEAR(.431721, values[1], 2e-7);
    EXPECT_NEAR(.02888769, values[2], 1e-7);
    RGB linear(values[0], values[1], values[2]);
    const auto &cs = *RGBColorSpace::sRGB;
    for (auto type : {SpectrumType::Albedo, SpectrumType::Unbounded,
                      SpectrumType::Illuminant}) {
        SpectrumPtexTexture texture(rgb, ColorEncoding::sRGB, 2, type);
        auto s = texture.Evaluate(ctx, lambda);
        SampledSpectrum ref;
        if (type == SpectrumType::Albedo)
            ref = RGBAlbedoSpectrum(cs, Clamp(linear, 0, 1)).Sample(lambda);
        else if (type == SpectrumType::Unbounded)
            ref = RGBUnboundedSpectrum(cs, linear).Sample(lambda);
        else
            ref = RGBIlluminantSpectrum(cs, linear).Sample(lambda);
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_NEAR(ref[i], s[i], 2e-6);
    }
}

std::string OpenEXRPath(const char *name) {
    std::string source(__FILE__);
    return source.substr(0, source.find_last_of("/\\") + 1) +
           "../../../ll/tests/data/" + name;
}

std::string CodecPath(const char *name) {
    std::string source(__FILE__);
    return source.substr(0, source.find_last_of("/\\") + 1) +
           "../../../cs/tests/Pbrt.Tests/Data/" + name;
}

// CRC32 of the interleaved little-endian binary32 samples, in the
// requested channel order, independent of the host byte order.
uint32_t ChannelCRC(const Image &image, const ImageChannelDesc &desc) {
    uint32_t crc = 0xffffffffu;
    for (int y = 0; y < image.Resolution().y; ++y)
        for (int x = 0; x < image.Resolution().x; ++x)
            for (int c : desc.offset) {
                crc ^= FloatToBits(float(image.GetChannel({x, y}, c)));
                for (int bit = 0; bit < 32; ++bit)
                    crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320u : 0u);
            }
    return ~crc;
}

TEST(ImageIO, Piz14ColorAndAlpha) {
    auto path = OpenEXRPath("comp_piz.exr");
    ASSERT_TRUE(FileExists(path));
    Image image = Image::Read(path).image;
    ASSERT_EQ(Point2i(587, 675), image.Resolution());
    auto desc = image.GetChannelDesc({"R", "G", "B", "A"});
    ASSERT_EQ(4u, desc.size());
    // OpenEXR reference in interleaved RGBA order. The final PIZ block
    // contains just three scanlines.
    EXPECT_EQ(.0650634765625f, image.GetChannel({0, 0}, desc.offset[0]));
    EXPECT_EQ(.0101165771484375f, image.GetChannel({586, 674}, desc.offset[2]));
    EXPECT_EQ(1, image.GetChannel({586, 674}, desc.offset[3]));
    EXPECT_EQ(0x3026f5e9u, ChannelCRC(image, desc));
}

TEST(ImageIO, Piz16FullRange) {
    // More than 2^14 distinct half codes select the 16-bit wavelet.
    auto path = CodecPath("piz16.exr");
    ASSERT_TRUE(FileExists(path));
    Image image = Image::Read(path).image;
    ASSERT_EQ(Point2i(1024, 32), image.Resolution());
    ASSERT_EQ(1, image.NChannels());
    auto desc = image.GetChannelDesc({"Y"});
    ASSERT_EQ(1u, desc.size());
    for (int i = 0; i < 1024 * 32; ++i) {
        Float value = image.GetChannel({i % 1024, i / 1024}, 0);
        ASSERT_EQ(float(Half::FromBits(i % 18000)), value) << i;
    }
    EXPECT_EQ(0xac20d95au, ChannelCRC(image, desc));
}

TEST(ImageIO, QuadPtex) {
    for (bool tiled : {false, true}) {
        std::string path = PtexPath(tiled ? "quad-tiled.ptx" : "quad-filter.ptx");
        ASSERT_TRUE(FileExists(path));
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
    }
}

TEST(ImageIO, TrianglePtex) {
    auto path = PtexPath("triangle-filter.ptx");
    ASSERT_TRUE(FileExists(path));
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
}

TEST(ImageIO, DwaaVersionedColorAndAlpha) {
    // The two bitstream versions encode the same image. SIMD and scalar
    // OpenEXR builds can round a few lossy samples differently. Read v1
    // through OpenEXR's packed RGBA interface, independently of Image's
    // channel slices, and require bit-for-bit agreement for both versions.
    auto v1 = OpenEXRPath("comp_dwaa_v1.exr");
    ASSERT_TRUE(FileExists(v1));
    Imf::RgbaInputFile input(v1.c_str());
    const auto &window = input.dataWindow();
    ASSERT_EQ(0, window.min.x);
    ASSERT_EQ(0, window.min.y);
    ASSERT_EQ(586, window.max.x);
    ASSERT_EQ(674, window.max.y);
    constexpr int width = 587, height = 675;
    std::vector<Imf::Rgba> reference(width * height);
    input.setFrameBuffer(reference.data(), 1, width);
    input.readPixels(0, height - 1);
    for (auto name : {"comp_dwaa_v1.exr", "comp_dwaa_v2.exr"}) {
        auto path = OpenEXRPath(name);
        ASSERT_TRUE(FileExists(path));
        auto image = Image::Read(path).image;
        ASSERT_EQ(Point2i(width, height), image.Resolution());
        ASSERT_EQ(PixelFormat::Half, image.Format());
        ASSERT_EQ(4, image.NChannels());
        auto desc = image.GetChannelDesc({"R", "G", "B", "A"});
        ASSERT_EQ(4u, desc.size());
        // The two OpenEXR inverse DCT orders give distinct half values for
        // this sample. Both must match the packed reference exactly below.
        auto highlight = image.GetChannels({107, 89}, desc);
        EXPECT_EQ(105.875, highlight[0]);
        EXPECT_EQ(209.625, highlight[1]);
        EXPECT_TRUE(highlight[2] == 348 || highlight[2] == 346.5f) << highlight[2];
        EXPECT_EQ(1, highlight[3]);
        for (int y = 0; y < height; ++y)
            for (int x = 0; x < width; ++x) {
                const auto &p = reference[y * width + x];
                const uint16_t expected[] = {p.r.bits(), p.g.bits(), p.b.bits(), p.a.bits()};
                for (int c = 0; c < 4; ++c) {
                    Half sample(float(image.GetChannel({x, y}, desc.offset[c])));
                    ASSERT_EQ(expected[c], sample.Bits())
                        << name << " at " << x << "," << y << " channel " << c;
                }
            }
    }
}

// Read the first part directly into planar binary32 buffers. This exercises
// a different OpenEXR interface and layout than Image's interleaved slices.
// DWA inverse-transform rounding can vary between OpenEXR builds. Compare
// every sample bitwise, including values close to a half rounding boundary.
void CheckDwaPixels(const std::string &path, const Image &image,
                    const std::vector<std::string> &channels) {
    Imf::MultiPartInputFile file(path.c_str());
    const auto &header = file.header(0);
    const auto &window = header.dataWindow();
    int width = window.max.x - window.min.x + 1;
    int height = window.max.y - window.min.y + 1;
    ASSERT_EQ(Point2i(width, height), image.Resolution());
    ASSERT_EQ(int(channels.size()), image.NChannels());
    auto desc = image.GetChannelDesc(channels);
    ASSERT_EQ(channels.size(), desc.size());
    std::vector<std::vector<float>> planes(channels.size());
    Imf::FrameBuffer buffer;
    for (size_t c = 0; c < channels.size(); ++c) {
        const auto *channel = header.channels().findChannel(channels[c]);
        ASSERT_NE(nullptr, channel);
        EXPECT_EQ(channel->type == Imf::HALF ? PixelFormat::Half : PixelFormat::Float,
                  image.Format());
        planes[c].resize(width * height);
        buffer.insert(channels[c], Imf::Slice::Make(Imf::FLOAT, planes[c].data(), window));
    }
    if (header.hasTileDescription()) {
        Imf::TiledInputPart part(file, 0);
        part.setFrameBuffer(buffer);
        part.readTiles(0, part.numXTiles() - 1, 0, part.numYTiles() - 1);
    } else {
        Imf::InputPart part(file, 0);
        part.setFrameBuffer(buffer);
        part.readPixels(window.min.y, window.max.y);
    }
    for (size_t c = 0; c < channels.size(); ++c)
        for (int y = 0; y < height; ++y)
            for (int x = 0; x < width; ++x) {
                float value = image.GetChannel({x, y}, desc.offset[c]);
                ASSERT_EQ(FloatToBits(planes[c][y * width + x]), FloatToBits(value))
                    << channels[c] << " at " << x << "," << y;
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
    const std::string path = "dwa-idct.exr";
    ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(WriteFileContents(path, std::string(bytes, sizeof(bytes) - 1)));
    auto read = Image::Read(path);
    CheckDwaPixels(path, read.image, {"Y"});
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_EQ(Point2i(8, 8), read.image.Resolution());
    ASSERT_EQ(PixelFormat::Float, read.image.Format());
    // Also check the decoded tile against the source polynomial before
    // lossy compression. The reference comparison above includes (5, 6).
    for (int y = 0; y < 8; ++y)
        for (int x = 0; x < 8; ++x)
            EXPECT_NEAR((155 + 10 * x + 8 * y + 6 * x * y) / 512.f,
                        read.image.GetChannel({x, y}, 0), .005f);
}

TEST(ImageIO, DwaaColorAlphaAndAuxiliaryChannel) {
    auto path = CodecPath("dwaa-rgba.exr");
    ASSERT_TRUE(FileExists(path));
    auto image = Image::Read(path).image;
    ASSERT_EQ(Point2i(37, 29), image.Resolution());
    ASSERT_EQ(PixelFormat::Half, image.Format());
    auto desc = image.GetChannelDesc({"A", "B", "G", "N.X", "R"});
    ASSERT_EQ(5u, desc.size());
    // RLE alpha and ZIP normal data alongside the three color channels.
    auto values = image.GetChannels({25, 2}, desc);
    EXPECT_EQ(.25f, values[0]);
    EXPECT_EQ(.7348633f, values[3]);
    EXPECT_EQ(.123168945f, values[4]);
    CheckDwaPixels(path, image, {"A", "B", "G", "N.X", "R"});
}

TEST(ImageIO, DwaaTiledLayers) {
    auto path = CodecPath("dwaa-tiled-layers.exr");
    ASSERT_TRUE(FileExists(path));
    auto result = Image::Read(path);
    const Image &image = result.image;
    ASSERT_EQ(Point2i(45, 33), image.Resolution());
    ASSERT_TRUE(result.metadata.pixelBounds.has_value());
    EXPECT_EQ(Bounds2i({-5, 7}, {40, 40}), *result.metadata.pixelBounds);
    auto desc = image.GetChannelDesc({"diffuse.B", "diffuse.G", "diffuse.R",
                                      "specular.B", "specular.G", "specular.R"});
    ASSERT_EQ(6u, desc.size());
    auto values = image.GetChannels({9, 2}, desc);
    EXPECT_EQ(.548828125f, values[0]);
    EXPECT_EQ(4.5390625f, values[5]);
    CheckDwaPixels(path, image, {"diffuse.B", "diffuse.G", "diffuse.R",
                                 "specular.B", "specular.G", "specular.R"});
}

TEST(ImageIO, DwabFloatLuminance) {
    auto path = CodecPath("dwab-y.exr");
    ASSERT_TRUE(FileExists(path));
    auto image = Image::Read(path).image;
    ASSERT_EQ(Point2i(70, 40), image.Resolution());
    ASSERT_EQ(PixelFormat::Float, image.Format());
    auto desc = image.GetChannelDesc({"Y"});
    ASSERT_EQ(1u, desc.size());
    EXPECT_EQ(.75f, image.GetChannel({0, 0}, 0));
    EXPECT_EQ(44.25f, image.GetChannel({29, 1}, 0));
    EXPECT_EQ(0x595554d7u, ChannelCRC(image, desc));
}

TEST(ImageIO, MultipartFirstImage) {
    auto path = CodecPath("multipart.exr");
    ASSERT_TRUE(FileExists(path));
    auto result = Image::Read(path);
    const Image &image = result.image;
    ASSERT_EQ(Point2i(300, 20), image.Resolution());
    EXPECT_EQ("beauty", result.metadata.strings["name"]);
    auto desc = image.GetChannelDesc({"B", "G", "R"});
    ASSERT_EQ(3u, desc.size());
    EXPECT_EQ(.65966797f, image.GetChannel({99, 0}, desc.offset[0]));
    CheckDwaPixels(path, image, {"B", "G", "R"});
}

TEST(ImageIO, B44PerceptuallyLinear) {
    // Only red and blue have the pLinear flag set.
    auto path = CodecPath("b44-plinear.exr");
    ASSERT_TRUE(FileExists(path));
    auto image = Image::Read(path).image;
    ASSERT_EQ(Point2i(17, 9), image.Resolution());
    ASSERT_EQ(PixelFormat::Half, image.Format());
    auto desc = image.GetChannelDesc({"B", "G", "R"});
    ASSERT_EQ(3u, desc.size());
    auto values = image.GetChannels({5, 2}, desc);
    EXPECT_EQ(6.0390625f, values[0]);
    EXPECT_EQ(27.828125f, values[1]);
    EXPECT_EQ(7.734375f, values[2]);
    EXPECT_EQ(0xa734855du, ChannelCRC(image, desc));
}

}  // namespace
