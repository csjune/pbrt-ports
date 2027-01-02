// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/textures.h>
#include <pbrt/samplers.h>
#include <pbrt/cameras.h>
#include <pbrt/bssrdf.h>
#include <pbrt/testparams.h>
#include <pbrt/pbrt.h>

#include <pbrt/bsdf.h>
#include <pbrt/interaction.h>
#include <pbrt/materials.h>
#include <pbrt/options.h>
#include <pbrt/paramdict.h>
#include <pbrt/shapes.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/image.h>
#include <pbrt/util/log.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/spectrum.h>

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <functional>
#include <iostream>

using namespace pbrt;

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(BSDF, GlassTransmissionProbability) {
    // v4 CPU Path, both interfaces. One ULP in T can move beta across 1.
    EXPECT_EQ(0.9519403577f, 1 - FrDielectric(0.546302021f, 1.33f));
    EXPECT_EQ(0.8862789273f, 1 - FrDielectric(-0.715714335f, 1.33f));
    EXPECT_EQ(0.9034377337f, 1 - FrDielectric(0.401260883f, 1.33f));
    EXPECT_EQ(0.8202488422f, 1 - FrDielectric(-0.693808079f, 1.33f));
}

TEST(BSDF, TransmittedDirection) {
    // Second interface of a glass sphere, from the CPU Path trace.
    Normal3f n(0.0299567487f, -0.487955332f, 0.872354448f);
    Vector3f du(2.45273113f, 0.15057905f, 0);
    BSDF bsdf(n, du, BxDF());
    Vector3f wi = bsdf.LocalToRender(Vector3f(0.233173952f, 0.967709959f, 0.0957479477f));
    EXPECT_EQ(Vector3f(0.183874846f, 0.8101670742f, 0.556614399f), wi);
    EXPECT_EQ(0.095748f, AbsDot(wi, n));
}

TEST(BSDF, LayeredSeedDirection) {
    // FP32 direction recorded at the v4 CPU LayeredBxDF::Sample_f seed.
    Normal3f n(.743116915f, -.394654036f, -.540393829f);
    Vector3f du(1.98374748f, 3.73531294f, 0), wo(-.214084089f, .21823664f, -.952124357f);
    BSDF bsdf(n, du, BxDF());
    EXPECT_EQ(Vector3f(0.09232832491f, -0.9586190581f, 0.2693046629f), bsdf.RenderToLocal(wo));
}
#endif

TEST(BSDF, HairConstantReflectance) {
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    FloatConstantTexture eta(1.55f), roughness(.5f), alpha(2);
    for (Float c : {.5f, .125f}) {
        // Compare two otherwise identical constant materials. One is given
        // a color and the other the corresponding absorption from v4.
        auto sigma = HairBxDF::SigmaAFromReflectance(SampledSpectrum(c), .5f, lambda);
        ConstantSpectrum reflectance(c), absorption(sigma[0]);
        SpectrumConstantTexture color(&reflectance), sigmaA(&absorption);
        HairMaterial fromColor(nullptr, &color, nullptr, nullptr, &eta, &roughness,
                               &roughness, &alpha);
        HairMaterial fromSigma(&sigmaA, nullptr, nullptr, nullptr, &eta, &roughness,
                               &roughness, &alpha);
        ASSERT_TRUE(fromColor.HasConstantBxDF() && fromSigma.HasConstantBxDF());
        for (Float v : {.25f, .5f}) {
            auto sample = [&](const HairMaterial &material, Float uc) {
                auto bxdf = material.GetBxDFConstant(Point2f(0, v), lambda);
                return bxdf.Sample_f(Vector3f(.6f, 0, .8f), uc, Point2f(.375f, .625f),
                                     TransportMode::Radiance, BxDFReflTransFlags::All);
            };
            for (Float uc : {.5f, .95f}) {
                auto a = sample(fromColor, uc), b = sample(fromSigma, uc);
                ASSERT_TRUE(a.has_value() && b.has_value());
                EXPECT_EQ(a->wi, b->wi);
                EXPECT_EQ(a->pdf, b->pdf);
                EXPECT_EQ(a->f[0], b->f[0]);
            }
        }
    }
}

TEST(BSDF, HairResidualLobe) {
    // v4 CPU, p >= 3. A one-ulp change in the preceding CDF is amplified
    // when the sample is remapped into the small residual probability.
    HairBxDF hair(0, 1.55f, SampledSpectrum(.2f), .25f, .3f, 2);
    Vector3f wo(.6f, 0, .8f);
    auto mode = TransportMode::Radiance;
    auto flags = BxDFReflTransFlags::All;
    auto sample = hair.Sample_f(wo, .999f, Point2f(.375f, .625f), mode, flags);
    ASSERT_TRUE(sample.has_value());
#ifdef PBRT_FLOAT_AS_DOUBLE
    const Float z = .275721101047, f = .000682247732, pdf = .000287403765;
#else
    const Float z = .275287867f, f = .000680743775f, pdf = .000286320021f;
#endif
    EXPECT_NEAR(sample->wi.z, z, 3e-6f);
    EXPECT_NEAR(sample->f[0], f, 1e-4f * f);
    EXPECT_NEAR(sample->pdf, pdf, 1e-4f * pdf);
    Float combinedPDF;
    auto combined = hair.f_and_PDF(wo, sample->wi, &combinedPDF, mode);
    EXPECT_EQ(combined[0], sample->f[0]);
    EXPECT_EQ(combined[0], hair.f(wo, sample->wi, mode)[0]);
    EXPECT_EQ(combinedPDF, hair.PDF(wo, sample->wi, mode, flags));
}

TEST(BSDF, LinearByteNormalMap) {
    // A coated material seeds its random walk with the resulting local direction.
    // Reconstruct the tangent frame from the individual linear codes in Float.
    pstd::vector<uint8_t> bytes = {99, 121, 241, 143, 81, 216,
                                   107, 94, 182, 111, 176, 252};
    Image image(bytes, {2, 2}, {"R", "G", "B"}, ColorEncoding::Linear);
    NormalBumpEvalContext ctx;
    ctx.shading.n = Normal3f(0, 0, 1);
    ctx.shading.dpdu = Vector3f(1, 0, 0);
    ctx.shading.dpdv = Vector3f(0, 1, 0);
    for (Point2f uv : {Point2f(.25f, .75f), Point2f(-.127f, 1.107f)}) {
        ctx.uv = uv;
        Point2f p(uv.x, 1 - uv.y);
        Float x = 2 * p.x - .5f, y = 2 * p.y - .5f;
        int xi = pstd::floor(x), yi = pstd::floor(y);
        Float dx = x - xi, dy = y - yi;
        auto sample = [&](int c) {
            auto value = [&](int i, int j) {
                return Float(bytes[3 * ((i & 1) + 2 * (j & 1)) + c]) / 255;
            };
            Float v = (1 - dx) * (1 - dy) * value(xi, yi) +
                      dx * (1 - dy) * value(xi + 1, yi) +
                      (1 - dx) * dy * value(xi, yi + 1) + dx * dy * value(xi + 1, yi + 1);
            return 2 * v - 1;
        };
        Vector3f n = Normalize(Vector3f(sample(0), sample(1), sample(2)));
        Vector3f expected = Normalize(GramSchmidt(ctx.shading.dpdu, n));
        Vector3f u, v;
        NormalMap(image, ctx, &u, &v);
        EXPECT_EQ(expected, u);
        EXPECT_EQ(Normalize(Cross(n, expected)), v);
    }
}

TEST(BSDF, NormalMapRepeat) {
    // Reference CPU NormalMap. A single ULP can change a coated material's seed.
    pstd::vector<float> rgb = {.31f, .41f, .97f, .57f, .29f, .81f,
                               .38f, .22f, .71f, .12f, .80f, .98f};
    Image image(rgb, {2, 2}, {"R", "G", "B"});
    NormalBumpEvalContext ctx;
    ctx.uv = Point2f(-.127f, 1.107f);
    ctx.shading.n = Normal3f(0, .6f, .8f);
    ctx.shading.dpdu = Vector3f(2, 0, 0);
    ctx.shading.dpdv = Vector3f(0, 4, -3);
    Vector3f u, v;
    NormalMap(image, ctx, &u, &v);
#ifdef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(0.69824568560290523, u.y);
    EXPECT_EQ(0.68370308232511801, u.z);
    EXPECT_EQ(3.4981348863145527, v.y);
#else
    EXPECT_EQ(0.6982455254f, u.y);
    EXPECT_EQ(0.6837029457f, u.z);
    EXPECT_EQ(3.498134613f, v.y);
#endif
}

TEST(GGX, VisibleNormalsAndTransmission) {
    // Back-facing anisotropic interface. Check the actual mapping of u,
    // not just the histogram of the sampled visible normals.
    Vector3f wo(.36f, .48f, -.8f);
    Point2f u(4629.f / 65536, 26775.f / 65536);
    TrowbridgeReitzDistribution d(.27f, .54f);
    Vector3f m = d.Sample_wm(wo, u);
    EXPECT_NEAR(m.x, -.07372541f, 1e-6f);
    EXPECT_NEAR(m.y, -.03786539f, 1e-6f);
    EXPECT_NEAR(m.z, .9965595f, 1e-6f);
    EXPECT_NEAR(d.PDF(wo, m), 1.9407133f, 2e-5f);

    DielectricBxDF glass(1.33f, d);
    auto mode = TransportMode::Radiance;
    auto bs = glass.Sample_f(wo, .85f, u, mode);
    ASSERT_TRUE(bool(bs));
    EXPECT_NEAR(bs->wi.z, .6421208f, 1e-6f);
    EXPECT_NEAR(bs->f[0], 18.866604f, 2e-4f);
    EXPECT_NEAR(bs->pdf, 7.328756f, 1e-4f);
    Float pdf;
    auto f = glass.f_and_PDF(wo, bs->wi, &pdf, mode);
    EXPECT_EQ(f[0], glass.f(wo, bs->wi, mode)[0]);
    EXPECT_EQ(pdf, glass.PDF(wo, bs->wi, mode));
    auto t = glass.SampleTransmission(wo, u, mode);
    auto only = glass.Sample_f(wo, .85f, u, mode, BxDFReflTransFlags::Transmission);
    ASSERT_TRUE(bool(only));
    EXPECT_EQ(t.wi, only->wi);
    EXPECT_EQ(t.pdf, only->pdf);
}

TEST(Fresnel, ComplexSpectrumUsesScalarArithmetic) {
    // Very weak absorption: the equivalent real formula can round the
    // reflectance up to one or lose the entire near-index-matched result.
    SampledSpectrum eta(1), k(0x1p-12f);
    eta[1] = .25f;
    k[1] = 0x1p-14f;
    eta[2] = .125f;
    k[2] = 4;
    eta[3] = 1.5f;
    k[3] = 0;
    for (Float c : {Float(15097.f / 16384), Float(.5), Float(1)}) {
        SampledSpectrum r = FrComplex(c, eta, k);
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_NEAR(r[i], FrComplex(c, pstd::complex<Float>(eta[i], k[i])),
                        2e-6f * r[i]);
    }
}

TEST(MixMaterial, StableNamedPairSampling) {
    pstd::pmr::monotonic_buffer_resource arena;
    Allocator alloc(&arena);
    auto makeMix = [&](const char *first, const char *second) {
        ParsedParameter names(FileLoc{});
        names.type = "string";
        names.name = "materials";
        names.AddString(first);
        names.AddString(second);
        ParsedParameterVector params;
        params.push_back(&names);
        ParameterDictionary dict(params, RGBColorSpace::sRGB);
        NamedTextures textures;
        TextureParameterDictionary tpd(&dict, &textures);
        std::map<std::string, Material> materials;
        for (auto name : {first, second})
            materials[name] = alloc.new_object<DiffuseMaterial>(nullptr, nullptr, nullptr);
        return Material::Create("mix", tpd, nullptr, materials, nullptr, alloc)
            .Cast<MixMaterial>();
    };

    auto a = makeMix("ab", "c"), b = makeMix("ab", "c"), c = makeMix("a", "bc");
    ASSERT_NE(a->GetMaterial(0), b->GetMaterial(0));
    MaterialEvalContext ctx;
    ctx.wo = Vector3f(0, 0, 1);
    auto first = [&](const MixMaterial *mix) {
        return mix->ChooseMaterial(UniversalTextureEvaluator(), ctx) == mix->GetMaterial(0);
    };
    const uint64_t ab = HashBuffer("ab", 2), cKey = HashBuffer("c", 1);
    int selected = 0, different = 0;
    for (int i = 0; i < 4096; ++i) {
        ctx.p = Point3f(i, 0, 0);
        ASSERT_EQ(first(a), first(b));
        ASSERT_EQ(first(a), 0.5f < HashFloat(ctx.p, ctx.wo, ab, cKey));
        selected += first(a);
        different += first(a) != first(c);
    }
    // The default 50:50 mix retains both outcomes and distinct pairs do not
    // reuse the same random dimension (even if concatenated names coincide).
    EXPECT_NEAR(selected, 2048, 192);
    EXPECT_NEAR(different, 2048, 192);
}

/* The null hypothesis will be rejected when the associated
   p-value is below the significance level specified here. */
#define CHI2_SLEVEL 0.01

/* Resolution of the frequency table discretization. The azimuthal
   resolution is twice this value. */
#define CHI2_THETA_RES 80
#define CHI2_PHI_RES (2 * CHI2_THETA_RES)

/* Number of MC samples to compute the observed frequency table */
#define CHI2_SAMPLECOUNT 1000000

/* Minimum expected bin frequency. The chi^2 test does not
   work reliably when the expected frequency in a cell is
   low (e.g. less than 5), because normality assumptions
   break down in this case. Therefore, the implementation
   will merge such low-frequency cells when they fall below
   the threshold specified here. */
#define CHI2_MINFREQ 5

/* Each provided BSDF will be tested for a few different
   incident directions. The value specified here determines
   how many tests will be executed per BSDF */
#define CHI2_RUNS 5

/// Regularized lower incomplete gamma function (based on code from Cephes)
double RLGamma(double a, double x) {
    const double epsilon = 0.000000000000001;
    const double big = 4503599627370496.0;
    const double bigInv = 2.22044604925031308085e-16;
    if (a < 0 || x < 0) {
        fprintf(stderr, "LLGamma: invalid arguments range!\n");
        abort();
    }

    if (x == 0)
        return 0.0f;

    double ax = (a * std::log(x)) - x - [](double z) {
        static constexpr double c[9] = {
            0.99999999999980993, 676.5203681218851, -1259.1392167224028,
            771.32342877765313, -176.61502916214059, 12.507343278686905,
            -0.13857109526572012, 9.9843695780195716e-6, 1.5056327351493116e-7
        };
        if (z < 0.5)
            return std::log(3.14159265358979323846 / std::sin(3.14159265358979323846 * z)) -
                   [&](double w) {
                       double x = c[0];
                       for (int i = 1; i < 9; ++i) x += c[i] / (w + i - 1);
                       double t = w + 6.5;
                       return 0.5 * std::log(2.0 * 3.14159265358979323846) + (w - 0.5) * std::log(t) - t + std::log(x);
                   }(1.0 - z);
        double zm = z - 1.0;
        double acc = c[0];
        for (int i = 1; i < 9; ++i) acc += c[i] / (zm + i);
        double t = zm + 7.5;
        return 0.5 * std::log(2.0 * 3.14159265358979323846) + (zm + 0.5) * std::log(t) - t + std::log(acc);
    }(a);
    if (ax < -709.78271289338399)
        return a < x ? 1.0 : 0.0;

    if (x <= 1 || x <= a) {
        double r2 = a;
        double c2 = 1;
        double ans2 = 1;

        do {
            r2 = r2 + 1;
            c2 = c2 * x / r2;
            ans2 += c2;
        } while ((c2 / ans2) > epsilon);

        return std::exp(ax) * ans2 / a;
    }

    int c = 0;
    double y = 1 - a;
    double z = x + y + 1;
    double p3 = 1;
    double q3 = x;
    double p2 = x + 1;
    double q2 = z * x;
    double ans = p2 / q2;
    double error;

    do {
        c++;
        y += 1;
        z += 2;
        double yc = y * c;
        double p = (p2 * z) - (p3 * yc);
        double q = (q2 * z) - (q3 * yc);

        if (q != 0) {
            double nextans = p / q;
            error = std::abs((ans - nextans) / nextans);
            ans = nextans;
        } else {
            // zero div, skip
            error = 1;
        }

        // shift
        p3 = p2;
        p2 = p;
        q3 = q2;
        q2 = q;

        // normalize fraction when the numerator becomes large
        if (std::abs(p) > big) {
            p3 *= bigInv;
            p2 *= bigInv;
            q3 *= bigInv;
            q2 *= bigInv;
        }
    } while (error > epsilon);

    return 1.0 - (std::exp(ax) * ans);
}

/// Chi^2 distribution cumulative distribution function
double Chi2CDF(double x, int dof) {
    if (dof < 1 || x < 0) {
        return 0.0;
    } else if (dof == 2) {
        return 1.0 - std::exp(-0.5 * x);
    } else {
        return (Float)RLGamma(0.5 * dof, 0.5 * x);
    }
}

/// Adaptive Simpson integration over an 1D interval
Float AdaptiveSimpson(const std::function<Float(Float)>& f, Float x0, Float x1,
                      Float eps = 1e-6f, int depth = 6) {
    int count = 0;
    /* Define an recursive lambda function for integration over subintervals */
    std::function<Float(Float, Float, Float, Float, Float, Float, Float, Float, int)>
        integrate = [&](Float a, Float b, Float c, Float fa, Float fb, Float fc, Float I,
                        Float eps, int depth) {
            /* Evaluate the function at two intermediate points */
            Float d = 0.5f * (a + b), e = 0.5f * (b + c), fd = f(d), fe = f(e);

            /* Simpson integration over each subinterval */
            Float h = c - a, I0 = (Float)(1.0 / 12.0) * h * (fa + 4 * fd + fb),
                  I1 = (Float)(1.0 / 12.0) * h * (fb + 4 * fe + fc), Ip = I0 + I1;
            ++count;

            /* Stopping criterion from J.N. Lyness (1969)
              "Notes on the adaptive Simpson quadrature routine" */
            if (depth <= 0 || std::abs(Ip - I) < 15 * eps) {
                // Richardson extrapolation
                return Ip + (Float)(1.0 / 15.0) * (Ip - I);
            }

            return integrate(a, d, b, fa, fd, fb, I0, .5f * eps, depth - 1) +
                   integrate(b, e, c, fb, fe, fc, I1, .5f * eps, depth - 1);
        };
    Float a = x0, b = 0.5f * (x0 + x1), c = x1;
    Float fa = f(a), fb = f(b), fc = f(c);
    Float I = (c - a) * (Float)(1.0 / 6.0) * (fa + 4 * fb + fc);
    return integrate(a, b, c, fa, fb, fc, I, eps, depth);
}

/// Nested adaptive Simpson integration over a 2D rectangle
Float AdaptiveSimpson2D(const std::function<Float(Float, Float)>& f, Float x0, Float y0,
                        Float x1, Float y1, Float eps = 1e-6f, int depth = 6) {
    /* Lambda function that integrates over the X axis */
    auto integrate = [&](Float y) {
        return AdaptiveSimpson([&](Float x) { return f(x, y); }, x0, x1, eps, depth);
    };
    Float value = AdaptiveSimpson(integrate, y0, y1, eps, depth);
    return value;
}

/// Generate a histogram of the BSDF density function via MC sampling
void FrequencyTable(const BSDF* bsdf, const Vector3f& wo, RNG& rng, int sampleCount,
                    int thetaRes, int phiRes, Float* target) {
    memset(target, 0, thetaRes * phiRes * sizeof(Float));

    Float factorTheta = thetaRes / Pi, factorPhi = phiRes / (2 * Pi);

    Vector3f wi;
    for (int i = 0; i < sampleCount; ++i) {
        Float u = rng.Uniform<Float>();
        Point2f sample{rng.Uniform<Float>(), rng.Uniform<Float>()};
        pstd::optional<BSDFSample> bs = bsdf->Sample_f(wo, u, sample);

        if (!bs || bs->IsSpecular())
            continue;

        Vector3f wiL = bsdf->RenderToLocal(bs->wi);

        Point2f coords(SafeACos(wiL.z) * factorTheta,
                       std::atan2(wiL.y, wiL.x) * factorPhi);

        if (coords.y < 0)
            coords.y += 2 * Pi * factorPhi;

        int thetaBin = std::min(std::max(0, (int)std::floor(coords.x)), thetaRes - 1);
        int phiBin = std::min(std::max(0, (int)std::floor(coords.y)), phiRes - 1);

        target[thetaBin * phiRes + phiBin] += 1;
    }
}

// Numerically integrate the probability density function over rectangles in
// spherical coordinates.
void IntegrateFrequencyTable(const BSDF* bsdf, const Vector3f& wo, int sampleCount,
                             int thetaRes, int phiRes, Float* target) {
    memset(target, 0, thetaRes * phiRes * sizeof(Float));

    Float factorTheta = Pi / thetaRes, factorPhi = (2 * Pi) / phiRes;

    for (int i = 0; i < thetaRes; ++i) {
        for (int j = 0; j < phiRes; ++j) {
            *target++ =
                sampleCount *
                AdaptiveSimpson2D(
                    [&](Float theta, Float phi) -> Float {
                        Float cosTheta = std::cos(theta), sinTheta = std::sin(theta);
                        Float cosPhi = std::cos(phi), sinPhi = std::sin(phi);
                        Vector3f wiL(sinTheta * cosPhi, sinTheta * sinPhi, cosTheta);
                        return bsdf->PDF(wo, bsdf->LocalToRender(wiL)) * sinTheta;
                    },
                    i* factorTheta, j* factorPhi, (i + 1) * factorTheta,
                    (j + 1) * factorPhi);
        }
    }
}

/// Write the frequency tables to disk in a format that is nicely plottable by
/// Octave and MATLAB
void DumpTables(const Float* frequencies, const Float* expFrequencies, int thetaRes,
                int phiRes, const char* filename) {
    std::ofstream f(filename);

    f << "frequencies = [ ";
    for (int i = 0; i < thetaRes; ++i) {
        for (int j = 0; j < phiRes; ++j) {
            f << frequencies[i * phiRes + j];
            if (j + 1 < phiRes)
                f << ", ";
        }
        if (i + 1 < thetaRes)
            f << "; ";
    }
    f << " ];" << std::endl << "expFrequencies = [ ";
    for (int i = 0; i < thetaRes; ++i) {
        for (int j = 0; j < phiRes; ++j) {
            f << expFrequencies[i * phiRes + j];
            if (j + 1 < phiRes)
                f << ", ";
        }
        if (i + 1 < thetaRes)
            f << "; ";
    }
    f << " ];" << std::endl
      << "colormap(jet);" << std::endl
      << "clf; subplot(2,1,1);" << std::endl
      << "imagesc(frequencies);" << std::endl
      << "title('Observed frequencies');" << std::endl
      << "axis equal;" << std::endl
      << "subplot(2,1,2);" << std::endl
      << "imagesc(expFrequencies);" << std::endl
      << "axis equal;" << std::endl
      << "title('Expected frequencies');" << std::endl;
    f.close();
}

/// Run A Chi^2 test based on the given frequency tables
std::pair<bool, std::string> Chi2Test(const Float* frequencies,
                                      const Float* expFrequencies, int thetaRes,
                                      int phiRes, int sampleCount, Float minExpFrequency,
                                      Float significanceLevel, int numTests) {
    struct Cell {
        Float expFrequency;
        size_t index;
    };

    /* Sort all cells by their expected frequencies */
    std::vector<Cell> cells(thetaRes * phiRes);
    for (size_t i = 0; i < cells.size(); ++i) {
        cells[i].expFrequency = expFrequencies[i];
        cells[i].index = i;
    }
    std::sort(cells.begin(), cells.end(), [](const Cell& a, const Cell& b) {
        return a.expFrequency < b.expFrequency;
    });

    /* Compute the Chi^2 statistic and pool cells as necessary */
    Float pooledFrequencies = 0, pooledExpFrequencies = 0, chsq = 0;
    int pooledCells = 0, dof = 0;

    for (const Cell& c : cells) {
        if (expFrequencies[c.index] == 0) {
            if (frequencies[c.index] > sampleCount * 1e-5f) {
                /* Uh oh: samples in a c that should be completely empty
                   according to the probability density function. Ordinarily,
                   even a single sample requires immediate rejection of the null
                   hypothesis. But due to finite-precision computations and
                   rounding
                   errors, this can occasionally happen without there being an
                   actual bug. Therefore, the criterion here is a bit more
                   lenient. */

                std::string result =
                    StringPrintf("Encountered %f samples in a c with expected "
                                 "frequency 0. Rejecting the null hypothesis!",
                                 frequencies[c.index]);
                return std::make_pair(false, result);
            }
        } else if (expFrequencies[c.index] < minExpFrequency) {
            /* Pool cells with low expected frequencies */
            pooledFrequencies += frequencies[c.index];
            pooledExpFrequencies += expFrequencies[c.index];
            pooledCells++;
        } else if (pooledExpFrequencies > 0 && pooledExpFrequencies < minExpFrequency) {
            /* Keep on pooling cells until a sufficiently high
               expected frequency is achieved. */
            pooledFrequencies += frequencies[c.index];
            pooledExpFrequencies += expFrequencies[c.index];
            pooledCells++;
        } else {
            Float diff = frequencies[c.index] - expFrequencies[c.index];
            chsq += (diff * diff) / expFrequencies[c.index];
            ++dof;
        }
    }

    if (pooledExpFrequencies > 0 || pooledFrequencies > 0) {
        Float diff = pooledFrequencies - pooledExpFrequencies;
        chsq += (diff * diff) / pooledExpFrequencies;
        ++dof;
    }

    /* All parameters are assumed to be known, so there is no
       additional DF reduction due to model parameters */
    dof -= 1;

    if (dof <= 0) {
        std::string result =
            StringPrintf("The number of degrees of freedom %d is too low!", dof);
        return std::make_pair(false, result);
    }

    /* Probability of obtaining a test statistic at least
       as extreme as the one observed under the assumption
       that the distributions match */
    Float pval = 1 - (Float)Chi2CDF(chsq, dof);

    /* Apply the Sidak correction term, since we'll be conducting multiple
       independent
       hypothesis tests. This accounts for the fact that the probability of a
       failure
       increases quickly when several hypothesis tests are run in sequence. */
    Float alpha = 1.0f - std::pow(1.0f - significanceLevel, 1.0f / numTests);

    if (pval < alpha || !std::isfinite(pval)) {
        std::string result = StringPrintf("Rejected the null hypothesis (p-value = %f, "
                                          "significance level = %f",
                                          pval, alpha);
        return std::make_pair(false, result);
    } else {
        return std::make_pair(true, std::string(""));
    }
}

void TestBSDF(std::function<BSDF*(const SurfaceInteraction&, Allocator)> createBSDF,
              const char* description) {
    const int thetaRes = CHI2_THETA_RES;
    const int phiRes = CHI2_PHI_RES;
    const int sampleCount = CHI2_SAMPLECOUNT;
    Float* frequencies = new Float[thetaRes * phiRes];
    Float* expFrequencies = new Float[thetaRes * phiRes];
    RNG rng;

    int index = 0;
    std::cout.precision(3);

    // Create BSDF, which requires creating a Shape, casting a Ray that
    // hits the shape to get a SurfaceInteraction object.
    BSDF* bsdf = nullptr;
    auto t = std::make_shared<const Transform>(RotateX(-90));
    auto tInv = std::make_shared<const Transform>(Inverse(*t));
    {
        bool reverseOrientation = false;

        std::shared_ptr<Disk> disk = std::make_shared<Disk>(
            t.get(), tInv.get(), reverseOrientation, 0., 1., 0, 360.);
        Point3f origin(0.1, 1,
                       0);  // offset slightly so we don't hit center of disk
        Vector3f direction(0, -1, 0);
        Ray r(origin, direction);
        auto si = disk->Intersect(r);
        ASSERT_TRUE(si.has_value());
        bsdf = createBSDF(si->intr, Allocator());
    }

    for (int k = 0; k < CHI2_RUNS; ++k) {
        /* Randomly pick an outgoing direction on the hemisphere */
        Point2f sample{rng.Uniform<Float>(), rng.Uniform<Float>()};
        Vector3f woL = SampleCosineHemisphere(sample);
        Vector3f wo = bsdf->LocalToRender(woL);

        FrequencyTable(bsdf, wo, rng, sampleCount, thetaRes, phiRes, frequencies);

        IntegrateFrequencyTable(bsdf, wo, sampleCount, thetaRes, phiRes, expFrequencies);

        std::string filename =
            StringPrintf("/tmp/chi2test_%s_%03i.m", description, ++index);
        DumpTables(frequencies, expFrequencies, thetaRes, phiRes, filename.c_str());

        auto result = Chi2Test(frequencies, expFrequencies, thetaRes, phiRes, sampleCount,
                               CHI2_MINFREQ, CHI2_SLEVEL, CHI2_RUNS);
        EXPECT_TRUE(result.first) << result.second << ", iteration " << k;
    }

    delete[] frequencies;
    delete[] expFrequencies;
}

BSDF* createLambertian(const SurfaceInteraction& si, Allocator alloc) {
    SampledSpectrum Kd(1.);
    return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                                  alloc.new_object<DiffuseBxDF>(Kd));
}

TEST(BSDFSampling, Lambertian) {
    TestBSDF(createLambertian, "Lambertian");
}

#if 1
BSDF* createConductorMicrofacet(const SurfaceInteraction& si, Allocator alloc, float eta,
                                float k, float roughx, float roughy) {
    Float alphax = TrowbridgeReitzDistribution::RoughnessToAlpha(roughx);
    Float alphay = TrowbridgeReitzDistribution::RoughnessToAlpha(roughy);
    TrowbridgeReitzDistribution distrib(alphax, alphay);
    return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                                  alloc.new_object<ConductorBxDF>(
                                      distrib, SampledSpectrum(eta), SampledSpectrum(k)));
}

BSDF* createDielectricMicrofacet(const SurfaceInteraction& si, Allocator alloc, float ior,
                                 float roughx, float roughy) {
    Float alphax = TrowbridgeReitzDistribution::RoughnessToAlpha(roughx);
    Float alphay = TrowbridgeReitzDistribution::RoughnessToAlpha(roughy);
    TrowbridgeReitzDistribution distrib(alphax, alphay);
    return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                                  alloc.new_object<DielectricBxDF>(ior, distrib));
}

TEST(BSDFSampling, TRCondIso) {
    TestBSDF(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            return createConductorMicrofacet(si, alloc, 2.f, 4.f, 0.5, 0.5);
        },
        "TRCondIso");
}

TEST(BSDFSampling, TRCondAniso) {
    TestBSDF(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            return createConductorMicrofacet(si, alloc, 2.f, 4.f, 0.3, 0.15);
        },
        "TRCondAniso");
}

TEST(BSDFSampling, TRDielIso) {
    TestBSDF(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            return createDielectricMicrofacet(si, alloc, 1.5f, 0.5, 0.5);
        },
        "TRDielIso");
}

TEST(BSDFSampling, TRDielAniso) {
    TestBSDF(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            return createDielectricMicrofacet(si, alloc, 1.5f, 0.3, 0.15);
        },
        "TRDielAniso");
}

TEST(BSDFSampling, TRDielIsoInv) {
    TestBSDF(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            return createDielectricMicrofacet(si, alloc, 1 / 1.5f, 0.5, 0.5);
        },
        "TRDielIsoInv");
}

TEST(BSDFSampling, TRDielAnisoInv) {
    TestBSDF(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            return createDielectricMicrofacet(si, alloc, 1 / 1.5f, 0.3, 0.15);
        },
        "TRDielAnisoInv");
}
#endif

///////////////////////////////////////////////////////////////////////////
// Energy Conservation Tests

static void TestEnergyConservation(
    std::function<BSDF*(const SurfaceInteraction&, Allocator)> createBSDF,
    const char* description) {
    RNG rng;

    // Create BSDF, which requires creating a Shape, casting a Ray that
    // hits the shape to get a SurfaceInteraction object.
    auto t = std::make_shared<const Transform>(RotateX(-90));
    auto tInv = std::make_shared<const Transform>(Inverse(*t));

    bool reverseOrientation = false;
    std::shared_ptr<Disk> disk =
        std::make_shared<Disk>(t.get(), tInv.get(), reverseOrientation, 0., 1., 0, 360.);
    Point3f origin(0.1, 1,
                   0);  // offset slightly so we don't hit center of disk
    Vector3f direction(0, -1, 0);
    Ray r(origin, direction);
    auto si = disk->Intersect(r);
    ASSERT_TRUE(si.has_value());
    BSDF* bsdf = createBSDF(si->intr, Allocator());

    for (int i = 0; i < 10; ++i) {
        Point2f uo{rng.Uniform<Float>(), rng.Uniform<Float>()};
        Vector3f woL = SampleUniformHemisphere(uo);
        Vector3f wo = bsdf->LocalToRender(woL);

        const int nSamples = 16384;
        SampledSpectrum Lo(0.f);
        for (int j = 0; j < nSamples; ++j) {
            Float u = rng.Uniform<Float>();
            Point2f ui{rng.Uniform<Float>(), rng.Uniform<Float>()};
            pstd::optional<BSDFSample> bs = bsdf->Sample_f(wo, u, ui);
            if (bs)
                Lo += bs->f * AbsDot(bs->wi, si->intr.n) / bs->pdf;
        }
        Lo /= nSamples;

        EXPECT_LT(Lo.MaxComponentValue(), 1.01)
            << description << ": Lo = " << Lo << ", wo = " << wo;
    }
}

TEST(BSDFEnergyConservation, LambertianReflection) {
    TestEnergyConservation(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            return alloc.new_object<BSDF>(
                si.shading.n, si.shading.dpdu,
                alloc.new_object<DiffuseBxDF>(SampledSpectrum(1.f)));
        },
        "LambertianReflection");
}

#if 0
TEST(BSDFEnergyConservation,
     MicrofacetReflectionBxDFTrowbridgeReitz_alpha0_1_dielectric1_5) {
    TestEnergyConservation(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            FresnelHandle fresnel = alloc.new_object<FresnelDielectric>(1.f, 1.5f);
            TrowbridgeReitzDistribution distrib(0.1, 0.1);
            return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                alloc.new_object<MicrofacetReflectionBxDF>(distrib, fresnel));
        },
        "MicrofacetReflectionBxDF, Fresnel dielectric, TrowbridgeReitz alpha "
        "0.1");
}

TEST(BSDFEnergyConservation,
     MicrofacetReflectionBxDFTrowbridgeReitz_alpha1_5_dielectric1_5) {
    TestEnergyConservation(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            FresnelHandle fresnel = alloc.new_object<FresnelDielectric>(1.f, 1.5f);
            TrowbridgeReitzDistribution distrib(1.5, 1.5);
            return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                alloc.new_object<MicrofacetReflectionBxDF>(distrib, fresnel));
        },
        "MicrofacetReflectionBxDF, Fresnel dielectric, TrowbridgeReitz alpha "
        "1.5");
}

TEST(BSDFEnergyConservation,
     MicrofacetReflectionBxDFTrowbridgeReitz_alpha0_01_dielectric1_5) {
    TestEnergyConservation(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            FresnelHandle fresnel = alloc.new_object<FresnelDielectric>(1.f, 1.5f);
            TrowbridgeReitzDistribution distrib(0.01, 0.01);
            return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                alloc.new_object<MicrofacetReflectionBxDF>(distrib, fresnel));
        },
        "MicrofacetReflectionBxDF, Fresnel dielectric, TrowbridgeReitz alpha "
        "0.01");
}

TEST(BSDFEnergyConservation, MicrofacetReflectionBxDFTrowbridgeReitz_alpha0_1_conductor) {
    TestEnergyConservation(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
            SampledSpectrum etaT = GetNamedSpectrum("metal-Al-eta").Sample(lambda);
            SampledSpectrum K = GetNamedSpectrum("metal-Al-k").Sample(lambda);
            FresnelHandle fresnel = alloc.new_object<FresnelConductor>(etaT, K);
            TrowbridgeReitzDistribution distrib(0.1, 0.1);
            return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                alloc.new_object<MicrofacetReflectionBxDF>(distrib, fresnel));
        },
        "MicrofacetReflectionBxDF, Fresnel conductor, TrowbridgeReitz alpha "
        "0.1");
}

TEST(BSDFEnergyConservation, MicrofacetReflectionBxDFTrowbridgeReitz_alpha1_5_conductor) {
    TestEnergyConservation(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
            SampledSpectrum etaT = GetNamedSpectrum("metal-Al-eta").Sample(lambda);
            SampledSpectrum K = GetNamedSpectrum("metal-Al-k").Sample(lambda);
            FresnelHandle fresnel = alloc.new_object<FresnelConductor>(etaT, K);
            TrowbridgeReitzDistribution distrib(1.5, 1.5);
            return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                alloc.new_object<MicrofacetReflectionBxDF>(distrib, fresnel));
        },
        "MicrofacetReflectionBxDF, Fresnel conductor, TrowbridgeReitz alpha "
        "1.5");
}

TEST(BSDFEnergyConservation,
     MicrofacetReflectionBxDFTrowbridgeReitz_alpha0_01_conductor) {
    TestEnergyConservation(
        [](const SurfaceInteraction& si, Allocator alloc) -> BSDF* {
            SampledWavelengths lambda = SampledWavelengths::SampleUniform(0.5);
            SampledSpectrum etaT = GetNamedSpectrum("metal-Al-eta").Sample(lambda);
            SampledSpectrum K = GetNamedSpectrum("metal-Al-k").Sample(lambda);
            FresnelHandle fresnel = alloc.new_object<FresnelConductor>(etaT, K);

            TrowbridgeReitzDistribution distrib(0.01, 0.01);
            return alloc.new_object<BSDF>(si.shading.n, si.shading.dpdu,
                alloc.new_object<MicrofacetReflectionBxDF>(distrib, fresnel));
        },
        "MicrofacetReflectionBxDF, Fresnel conductor, TrowbridgeReitz alpha "
        "0.01");
}
#endif

// Hair Tests
#if 0
TEST(Hair, Reciprocity) {
  RNG rng;
  for (int i = 0; i < 10; ++i) {
    Hair h(-1 + 2 * rng.Uniform<Float>(), 1.55,
           HairBSDF::SigmaAFromConcentration(.3 + 7.7 * rng.Uniform<Float>()),
           .1 + .9 * rng.Uniform<Float>(),
           .1 + .9 * rng.Uniform<Float>());
    Vector3f wi = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
    Vector3f wo = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
    Spectrum a = h.f(wi, wo) * AbsCosTheta(wo);
    Spectrum b = h.f(wo, wi) * AbsCosTheta(wi);
    EXPECT_EQ(a.y(), b.y()) << h << ", a = " << a << ", b = " << b << ", wi = " << wi
                    << ", wo = " << wo;
  }
}

#endif

TEST(Hair, WhiteFurnace) {
    RNG rng;
    Vector3f wo = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
    for (Float beta_m = .1; beta_m < 1; beta_m += .2) {
        for (Float beta_n = .1; beta_n < 1; beta_n += .2) {
            // Estimate reflected uniform incident radiance from hair
            Float ySum = 0;

            // More samples for the smooth case, since we're sampling blindly.
            int count = (beta_m < .5 || beta_n < .5) ? 100000 : 20000;

            if (NSpectrumSamples < 4) count *= 4;

            for (int i = 0; i < count; ++i) {
                SampledWavelengths lambda =
                    SampledWavelengths::SampleVisible(RadicalInverse(0, i));

                Float h = Clamp(-1 + 2. * RadicalInverse(1, i), -.999999, .999999);
                SampledSpectrum sigma_a(0.f);
                HairBxDF hair(h, 1.55, sigma_a, beta_m, beta_n, 0.f);
                Vector3f wi =
                    SampleUniformSphere({RadicalInverse(2, i), RadicalInverse(3, i)});

                SampledSpectrum f =
                    hair.f(wo, wi, TransportMode::Radiance) * AbsCosTheta(wi);
                ySum += f.y(lambda);
            }

            Float avg = ySum / (count * UniformSpherePDF());
            EXPECT_TRUE(avg >= .95 && avg <= 1.05) << avg;
        }
    }
}

TEST(Hair, HOnTheEdge) {
    Vector3f wo(0.54986966, 0.03359017, 0.83457476),
        wi(-0.37383357, -0.91920084, 0.12376696);
    Float h = -1, beta_m = .1, beta_n = .1;
    SampledSpectrum sigma_a(0.f);
    HairBxDF hair(h, 1.55, sigma_a, beta_m, beta_n, 0.f);

    SampledSpectrum f = hair.f(wo, wi, TransportMode::Radiance);
}

TEST(Hair, WhiteFurnaceSampled) {
    RNG rng;
    Vector3f wo = SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
    for (Float beta_m = .1; beta_m < 1; beta_m += .2) {
        for (Float beta_n = .1; beta_n < 1; beta_n += .2) {
            Float ySum = 0;

            int count = 10000;
            for (int i = 0; i < count; ++i) {
                SampledWavelengths lambda =
                    SampledWavelengths::SampleVisible(RadicalInverse(0, i));
                Float h = Clamp(-1 + 2. * RadicalInverse(1, i), -.999999, .999999);

                SampledSpectrum sigma_a(0.f);
                HairBxDF hair(h, 1.55, sigma_a, beta_m, beta_n, 0.f);

                Float uc = RadicalInverse(2, i);
                Point2f u(RadicalInverse(3, i), RadicalInverse(4, i));

                pstd::optional<BSDFSample> bs = hair.Sample_f(
                    wo, uc, u, TransportMode::Radiance, BxDFReflTransFlags::All);
                if (bs) {
                    SampledSpectrum f = bs->f * AbsCosTheta(bs->wi) / bs->pdf;
                    ySum += f.y(lambda);
                }
            }

            Float avg = ySum / count;
            EXPECT_TRUE(avg >= .99 && avg <= 1.01) << avg;
        }
    }
}

TEST(Hair, SamplingWeights) {
    RNG rng;
    for (Float beta_m = .1; beta_m < 1; beta_m += .2)
        for (Float beta_n = .4; beta_n < 1; beta_n += .2) {
            int count = 10000;
            for (int i = 0; i < count; ++i) {
                Float h = Clamp(-1 + 2. * RadicalInverse(0, i), -.999999, .999999);

                // Check _HairBxDF::Sample\_f()_ sample weight
                SampledSpectrum sigma_a(0.);
                HairBxDF hair(h, 1.55, sigma_a, beta_m, beta_n, 0.f);

                Vector3f wo =
                    SampleUniformSphere({RadicalInverse(1, i), RadicalInverse(2, i)});
                Float uc = RadicalInverse(3, i);
                Point2f u = {RadicalInverse(4, i), RadicalInverse(5, i)};
                pstd::optional<BSDFSample> bs = hair.Sample_f(
                    wo, uc, u, TransportMode::Radiance, BxDFReflTransFlags::All);
                if (bs) {
                    Float sum = 0;
                    int ny = 20;
                    for (Float u : Stratified1D(ny)) {
                        SampledWavelengths lambda = SampledWavelengths::SampleVisible(u);
                        sum += bs->f.y(lambda) * AbsCosTheta(bs->wi) / bs->pdf;
                    }

                    // Verify that hair BSDF sample weight is close to 1 for
                    // _wi_
                    Float avg = sum / ny;
                    EXPECT_GT(avg, 0.99);
                    EXPECT_LT(avg, 1.01);
                }
            }
        }
}

TEST(Hair, SamplingConsistency) {
    RNG rng;
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(0.5);
    for (Float beta_m = .2; beta_m < 1; beta_m += .2)
        for (Float beta_n = .4; beta_n < 1; beta_n += .2) {
            // Declare variables for hair sampling test
            const int count = 64 * 1024;
            SampledSpectrum sigma_a(.25);
            Vector3f wo =
                SampleUniformSphere({rng.Uniform<Float>(), rng.Uniform<Float>()});
            auto Li = [](const Vector3f& w) { return SampledSpectrum(w.z * w.z); };
            SampledSpectrum fImportance(0.), fUniform(0.);
            for (int i = 0; i < count; ++i) {
                // Compute estimates of scattered radiance for hair sampling
                // test
                Float h = -1 + 2 * rng.Uniform<Float>();
                HairBxDF hair(h, 1.55, sigma_a, beta_m, beta_n, 0.f);
                Vector3f wi;
                Float uc = rng.Uniform<Float>();
                Point2f u = {rng.Uniform<Float>(), rng.Uniform<Float>()};
                pstd::optional<BSDFSample> bs = hair.Sample_f(
                    wo, uc, u, TransportMode::Radiance, BxDFReflTransFlags::All);
                if (bs)
                    fImportance +=
                        bs->f * Li(bs->wi) * AbsCosTheta(bs->wi) / (count * bs->pdf);
                wi = SampleUniformSphere(u);
                fUniform += hair.f(wo, wi, TransportMode::Radiance) * Li(wi) *
                            AbsCosTheta(wi) / (count * UniformSpherePDF());
            }
            // Verify consistency of estimated hair reflected radiance values
            Float err =
                std::abs(fImportance.y(lambda) - fUniform.y(lambda)) / fUniform.y(lambda);
            EXPECT_LT(err, 0.05);
        }
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(LayeredBxDF, ReferenceRandomWalk) {
    // v4 CPU reference with MPFR-rounded transmittance, seed 0 and left-to-right RNG draws.
    CoatedDiffuseBxDF coat(DielectricBxDF(1.5f, TrowbridgeReitzDistribution(.27f, .54f)),
                           DiffuseBxDF(SampledSpectrum(.7f)), .3f,
                           SampledSpectrum(.65f), .25f, 10, 3);
    Vector3f wo(.36f, .48f, .8f), wi(-.48f, .36f, .8f);
    auto mode = TransportMode::Radiance;
    EXPECT_NEAR(coat.f(wo, wi, mode)[0], .0908382013f, 2e-6f);
    EXPECT_NEAR(coat.PDF(wo, wi, mode), .47917953f, 2e-6f);
    Point2f u(.0625f, .875f);
    auto bs = coat.Sample_f(wo, .825f, u, mode);
    ASSERT_TRUE(bool(bs));
    EXPECT_NEAR(bs->wi.x, -.73519409f, 2e-5f);
    EXPECT_NEAR(bs->wi.y, -.14317164f, 2e-5f);
    EXPECT_NEAR(bs->wi.z, .66256452f, 2e-5f);
}
#endif  // !PBRT_FLOAT_AS_DOUBLE

TEST(LayeredBxDF, CoatedConductorWalk) {
    if (sizeof(Float) != sizeof(float)) return;
    // Explicit left-to-right CPU stream. This sample needs more than one internal bounce.
    Vector3f wo(.36f, .48f, .8f), wi(-.48f, .36f, .8f);
    auto mode = TransportMode::Radiance;
    for (int depth : {1, 10}) {
        CoatedConductorBxDF coat(
            DielectricBxDF(1.5f, TrowbridgeReitzDistribution(.27f, .54f)),
            ConductorBxDF(TrowbridgeReitzDistribution(.32f, .48f),
                          SampledSpectrum(.2f), SampledSpectrum(3.f)),
            .3f, SampledSpectrum(.65f), .25f, depth, 3);
        EXPECT_NEAR(coat.f(wo, wi, mode)[0], depth == 1 ? .0699736401f : .0802446231f, 2e-6f);
        EXPECT_NEAR(coat.PDF(wo, wi, mode), .314245194f, 2e-6f);
        auto bs = coat.Sample_f(wo, .825f, Point2f(.25f, .5f), mode);
        ASSERT_EQ(depth == 10, bool(bs));
        if (!bs) continue;
        EXPECT_TRUE(bs->pdfIsProportional);
        EXPECT_NEAR(bs->wi.x, .713370562f, 2e-5f);
        EXPECT_NEAR(bs->wi.y, -.222642660f, 2e-5f);
        EXPECT_NEAR(bs->wi.z, .664478719f, 2e-5f);
        EXPECT_NEAR(bs->f[0], 3.40434813f, 2e-5f);
        EXPECT_NEAR(bs->pdf, 2.57429481f, 2e-5f);
    }
}

TEST(LayeredBxDF, CoatedDiffuseMISConsistency) {
    RNG rng(1337);
    TrowbridgeReitzDistribution distrib(0.25f, 0.25f);
    CoatedDiffuseBxDF bxdf(DielectricBxDF(2.0f, distrib),
                           DiffuseBxDF(SampledSpectrum(0.8f)), 0.01f,
                           SampledSpectrum(0.f), 0.f, 10, 1);

    Vector3f wo = Normalize(Vector3f(0.3f, 0.2f, 0.9f));
    const int nSamples = 100000;
    double estSample = 0.0;
    double estEval = 0.0;
    for (int i = 0; i < nSamples; ++i) {
        Float uc = rng.Uniform<Float>();
        Point2f u(rng.Uniform<Float>(), rng.Uniform<Float>());
        pstd::optional<BSDFSample> bs = bxdf.Sample_f(
            wo, uc, u, TransportMode::Radiance, BxDFReflTransFlags::All);
        if (bs && bs->pdf > 0)
            estSample += bs->f[0] * AbsCosTheta(bs->wi) / bs->pdf;

        Vector3f wi = SampleCosineHemisphere(
            Point2f(rng.Uniform<Float>(), rng.Uniform<Float>()));
        Float pdf = CosineHemispherePDF(AbsCosTheta(wi));
        estEval += bxdf.f(wo, wi, TransportMode::Radiance)[0] * AbsCosTheta(wi) / pdf;
    }
    estSample /= nSamples;
    estEval /= nSamples;
    EXPECT_NEAR(estEval, estSample, 0.02 * estSample);
}

#ifndef PBRT_FLOAT_AS_DOUBLE
// First rough-conductor sphere hits from fog_surface and smooth sphere wo
// normalization from homogeneous. A one-ULP change in the outgoing ray
// direction reseeds downstream medium transmittance.
TEST(TrowbridgeReitz, RoughConductorBounce) {
    const Float alpha = TrowbridgeReitzDistribution::RoughnessToAlpha(0.004f);
    const TrowbridgeReitzDistribution tr(alpha, alpha);
    const struct {
        Vector3f wo;
        Point2f u;
        Vector3f wm;
        Vector3f wi;
    } cases[] = {
        {{0.0748259351f, -0.539746225f, 0.838495791f},
         {0.536929667f, 0.768321812f},
         {0.0181211028f, -0.07131203264f, 0.997289479f},
         {-0.04307525232f, 0.414797664f, 0.9088936448f}},
        {{0.154942557f, -0.385954171f, 0.909413159f},
         {0.703384399f, 0.435094833f},
         {-0.094617486f, 0.0008144681924f, 0.99551332f},
         {-0.3234294951f, 0.387404501f, 0.8633139729f}},
        {{-0.169227242f, -0.979860902f, 0.105994344f},
         {0.220560879f, 0.349122852f},
         {-0.01868326217f, -0.001992953941f, 0.999823511f},
         {0.1650761962f, 0.979418099f, 0.1161467731f}},
        {{-0.0236604866f, -0.710722804f, 0.703074217f},
         {0.306129426f, 0.700215697f},
         {-0.01497731265f, -0.04516741633f, 0.998867095f},
         {0.001651817933f, 0.644350767f, 0.764728189f}},
    };
    for (const auto &c : cases) {
        Vector3f wm = tr.Sample_wm(c.wo, c.u);
        EXPECT_EQ(wm.x, c.wm.x);
        EXPECT_EQ(wm.y, c.wm.y);
        EXPECT_EQ(wm.z, c.wm.z);
        Vector3f wi = Reflect(c.wo, wm);
        EXPECT_EQ(wi.x, c.wi.x);
        EXPECT_EQ(wi.y, c.wi.y);
        EXPECT_EQ(wi.z, c.wi.z);
    }

    Transform xf = Translate(Vector3f(0.5f, 0.8f, 0.3f));
    const struct {
        Vector3f in, out;
    } woCases[] = {
        {{-0.155754045f, 0.189785764f, -0.969392538f},
         {-0.15575406f, 0.189785793f, -0.969392657f}},
        {{-0.928766847f, 0.235937655f, 0.285876602f},
         {-0.928766966f, 0.235937685f, 0.285876632f}},
    };
    for (const auto &c : woCases) {
        SurfaceInteraction si(Point3fi(Point3f(0, 0, 1)), Point2f(0, 0), c.in,
                              Vector3f(1, 0, 0), Vector3f(0, 1, 0), Normal3f(0, 0, 0),
                              Normal3f(0, 0, 0), 0.f, false);
        SurfaceInteraction world = xf(si);
        EXPECT_EQ(world.wo.x, c.out.x);
        EXPECT_EQ(world.wo.y, c.out.y);
        EXPECT_EQ(world.wo.z, c.out.z);
    }
}

TEST(BSDFParity, CoatingDielectricConductorExactBits) {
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

    // 1. CoatedDiffuseBxDF BSDF::f / BSDF::PDF / BSDF::f_and_PDF with identical local directions
    Vector3f ns(bf(0x3f3e3ce9u), bf(0xbeca1018u), bf(0xbf0a5740u));
    Vector3f dpdu(bf(0x3ffdeb70u), bf(0x406f0f5eu), 0.f);
    Vector3f wo(bf(0x3f206ad1u), bf(0xbe5de59du), bf(0xbf3fa330u));
    Vector3f wi(bf(0x3f2e692bu), bf(0x3d06cba9u), bf(0xbf3b349au));
    float cdAlpha = TrowbridgeReitzDistribution::RoughnessToAlpha(0.16f);
    TrowbridgeReitzDistribution cdTr(cdAlpha, cdAlpha);
    CoatedDiffuseBxDF cd(DielectricBxDF(1.5f, cdTr), DiffuseBxDF(SampledSpectrum(0.5f)),
                         0.6f, SampledSpectrum(0.8f), 0.f, 10, 1);
    BSDF bsdf(Normal3f(ns), dpdu, &cd);
    EXPECT_EQ(fb(bsdf.f(wo, wi)[0]), 0x3d4bcaa7u);
    EXPECT_EQ(fb(bsdf.PDF(wo, wi)), 0x3edfb099u);
    Float fpPdf = 0.f;
    SampledSpectrum fp = bsdf.f_and_PDF(wo, wi, &fpPdf);
    EXPECT_EQ(fb(fp[0]), 0x3d4bcaa7u);
    EXPECT_EQ(fb(fpPdf), 0x3edfb099u);

    // 2. Rough DielectricBxDF::Sample_f CPU dotWoWm (transmission & reflection)
    TrowbridgeReitzDistribution dTr(0.1f, 0.1f);
    DielectricBxDF diel(1.5f, dTr);
    Vector3f dwo(bf(0xbf3c6bbeu), bf(0xbe206654u), bf(0x3f28994eu));
    Point2f du(bf(0x3dd5a1a4u), bf(0x3f525fedu));
    auto bsT = diel.Sample_f(dwo, bf(0x3e6ade90u), du, TransportMode::Radiance,
                             BxDFReflTransFlags::All);
    ASSERT_TRUE(bsT.has_value());
    EXPECT_EQ(fb(bsT->f[0]), 0x4263c1ebu);
    EXPECT_EQ(fb(bsT->pdf), 0x42db1ea5u);
    EXPECT_EQ(fb(bsT->wi.x), 0x3f01c24bu);
    EXPECT_EQ(fb(bsT->wi.y), 0x3dea6406u);
    EXPECT_EQ(fb(bsT->wi.z), 0xbf5ab959u);

    auto bsR = diel.Sample_f(dwo, 0.01f, du, TransportMode::Radiance,
                             BxDFReflTransFlags::All);
    ASSERT_TRUE(bsR.has_value());
    EXPECT_EQ(fb(bsR->f[0]), 0x3f17df7fu);
    EXPECT_EQ(fb(bsR->pdf), 0x3edb64e6u);
    EXPECT_EQ(fb(bsR->wi.x), 0x3f2ea7f6u);
    EXPECT_EQ(fb(bsR->wi.y), 0x3dfca468u);
    EXPECT_EQ(fb(bsR->wi.z), 0x3f387b9cu);

    // 3. ConductorBxDF::PDF exact order
    TrowbridgeReitzDistribution cTr(0.004f, 0.004f);
    ConductorBxDF cond(cTr, SampledSpectrum(1.f), SampledSpectrum(1.f));
    Vector3f cwo(-0.119135745f, -0.950510204f, 0.28694433f);
    Vector3f cwi(0.296195149f, -0.338735878f, 0.893043399f);
    EXPECT_EQ(fb(cond.PDF(cwo, cwi, TransportMode::Radiance, BxDFReflTransFlags::All)),
              0x377729fdu);
    Float cfpPdf = 0.f;
    (void)cond.f_and_PDF(cwo, cwi, &cfpPdf, TransportMode::Radiance);
    EXPECT_EQ(fb(cfpPdf), 0x377729fdu);
}
#endif

TEST(DielectricBxDF, UnitEtaFlagsAndEtapPrecision) {
    TrowbridgeReitzDistribution rough(0.2f, 0.2f);
    DielectricBxDF unitEta(Float(1.0), rough);
    EXPECT_EQ(unitEta.Flags(), BxDFFlags::SpecularTransmission);

    Float eta = Float(1.5000001234567);
    DielectricBxDF bxdf(eta, rough);
    Vector3f wo = Normalize(Vector3f(0.2f, 0.3f, 0.9f));
    Vector3f wi = Normalize(Vector3f(-0.1f, -0.2f, -0.95f));
    SampledSpectrum f = bxdf.f(wo, wi, TransportMode::Radiance);
    Float pdf = bxdf.PDF(wo, wi, TransportMode::Radiance);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_TRUE(std::isfinite(f[i]));
    EXPECT_TRUE(std::isfinite(pdf));
    EXPECT_GT(pdf, Float(0));
}

TEST(TrowbridgeReitz, VisibleNormalFrameNearPole) {
    TrowbridgeReitzDistribution unit(1, 1);
    // In this meridian, the tangent is +X on the axis, turns with the
    // meridian near it and is +Y on the other side of the basis switch.
    for (Float x : {Float(0), Float(0.004), Float(0.005)}) {
        Vector3f w = Normalize(Vector3f(x, 0, 1));
        for (Vector3f wo : {w, -w}) {
            Vector3f wm = unit.Sample_wm(wo, Point2f(0.25f, 0));
            EXPECT_NEAR(Length(wm), 1, 1e-6f);
            EXPECT_NEAR(Dot(wm, w), std::sqrt(Float(0.75)), 1e-6f);
            if (x < Float(0.005))
                EXPECT_NEAR(wm.x * w.z - wm.z * w.x, 0.5f, 1e-6f);
            else
                EXPECT_NEAR(wm.y, 0.5f, 1e-6f);
        }
    }
}

TEST(DielectricBxDF, VisibleNormalsOnBothSidesOfCoating) {
    // Two samples from inside coatings. An oblique basis can place a
    // facet on the wrong side of wo and produce a spurious transmission.
    auto check = [](Float alpha, Vector3f wo, Float uc, Point2f u) {
        TrowbridgeReitzDistribution distrib(alpha, alpha);
        DielectricBxDF glass(1.5f, distrib);
        for (Vector3f w : {wo, -wo}) {
            Vector3f wm = distrib.Sample_wm(w, u);
            EXPECT_GT(w.z * Dot(w, wm), 0);
            // Away from the rim, the returned and evaluated densities
            // must still agree on valid samples from either side.
            auto sample = glass.Sample_f(w, 0.8f, Point2f(0.3f, 0.7f),
                                         TransportMode::Radiance);
            ASSERT_TRUE(sample.has_value());
            Float pdf = glass.PDF(w, sample->wi, TransportMode::Radiance);
            EXPECT_GT(pdf, 0);
            EXPECT_NEAR(pdf, sample->pdf, 5e-5f * pdf);
        }
        EXPECT_FALSE(glass.Sample_f(wo, uc, u, TransportMode::Radiance).has_value());
    };
    check(BitsToFloat(0x3d0186e3u),
          Vector3f(BitsToFloat(0xbdee8023u), BitsToFloat(0xbcbaceffu),
                   BitsToFloat(0xbf7e30eeu)),
          BitsToFloat(0x3f7a7a4cu),
          Point2f(BitsToFloat(0x3f7fffa2u), BitsToFloat(0x3f0c1d61u)));
    check(BitsToFloat(0x3c23d70au),
          Vector3f(BitsToFloat(0x3eb8d17bu), BitsToFloat(0xbc0d79efu),
                   BitsToFloat(0xbf6ebab1u)),
          BitsToFloat(0x3f215cdfu),
          Point2f(BitsToFloat(0x3f7fffacu), BitsToFloat(0x3f7d3539u)));
}

namespace {
struct MaterialInputs : SceneParameters {
    pstd::pmr::monotonic_buffer_resource arena;
    NamedTextures textures;
    std::map<std::string, Material> named;
    ScratchBuffer scratch;
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.375f);
    SurfaceInteraction si{Point3fi(Point3f(.25f, .375f, 0)), Point2f(.25f, .375f),
                          Vector3f(0, 0, 1), Vector3f(1, 0, 0), Vector3f(0, 1, 0),
                          Normal3f(), Normal3f(), 0, false};
    RayDifferential ray{Point3f(.25f, .375f, 1), Vector3f(0, 0, -1)};

    MaterialInputs() {
        ray.hasDifferentials = true;
        ray.rxOrigin = ray.o + Vector3f(.125f, 0, 0);
        ray.ryOrigin = ray.o + Vector3f(0, .25f, 0);
        ray.rxDirection = ray.ryDirection = ray.d;
    }

    Material Create(const char *name) {
        auto dict = Dict();
        TextureParameterDictionary params(&dict, &textures);
        return Material::Create(name, params, nullptr, named, nullptr, Allocator(&arena));
    }

    BSDF Evaluate(Material material) {
        IndependentSampler sampler(1);
        si.material = material;
        // The supplied ray has differentials and this test needs no G-buffer.
        return si.GetBSDF(ray, lambda, nullptr, scratch, &sampler, false);
    }
};

TEST(Material, DiffuseBSDFAndAlbedo) {
    MaterialInputs in;
    in.Floats("rgb", "reflectance", {.5f, .5f, .5f});
    Material material = in.Create("diffuse");
    ASSERT_TRUE(material.Is<DiffuseMaterial>());
    EXPECT_FALSE(material.HasSubsurfaceScattering());
    BSDF bsdf = in.Evaluate(material);
    ASSERT_TRUE(bool(bsdf));
    EXPECT_EQ(BxDFFlags::DiffuseReflection, bsdf.Flags());
    EXPECT_FALSE(bool(material.GetBSSRDF(UniversalTextureEvaluator{}, in.si, in.lambda,
                                         in.scratch)));
    // The outgoing cosines of the four uniform hemisphere samples average 1/2.
    const Float uc[] = {.25f, .75f, .75f, .25f};
    const Point2f wo[] = {{.125f, 0}, {.375f, .5f}, {.625f, .5f}, {.875f, 0}};
    const Point2f wi[] = {{.5f, .5f}, {.25f, .75f}, {.5f, .25f}, {.75f, .25f}};
    for (SampledSpectrum rho : {bsdf.rho(in.si.wo, uc, wi), bsdf.rho(wo, uc, wi)})
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_NEAR(.5f, rho[i], 1e-6);
    for (Vector3f n : {in.si.wo, -in.si.wo}) {
        auto sample = bsdf.Sample_f(n, .5f, wi[0]);
        ASSERT_TRUE(sample.has_value());
        EXPECT_TRUE(sample->IsDiffuse());
        EXPECT_EQ(n, sample->wi);
        EXPECT_EQ(InvPi, sample->pdf);
        EXPECT_EQ(sample->f, bsdf.f(n, n));
        EXPECT_EQ(SampledSpectrum(0), bsdf.f(n, -n));
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_NEAR(.5f * InvPi, sample->f[i], 1e-6);
    }
}

TEST(Material, DispersiveGlassAndRegularization) {
    for (bool thin : {false, true})
        for (bool dispersive : {false, true}) {
            MaterialInputs in;
            if (dispersive)
                in.Add("spectrum", "eta").AddString("glass-BK7");
            else
                in.Floats("float", "eta", {1.5f});
            BSDF bsdf = in.Evaluate(in.Create(thin ? "thindielectric" : "dielectric"));
            ASSERT_TRUE(bool(bsdf));
            EXPECT_EQ(dispersive, in.lambda.SecondaryTerminated());
            EXPECT_TRUE(IsSpecular(bsdf.Flags()));
            EXPECT_TRUE(IsReflective(bsdf.Flags()));
            EXPECT_TRUE(IsTransmissive(bsdf.Flags()));
            bsdf.Regularize();
            EXPECT_EQ(thin, IsSpecular(bsdf.Flags()));
            EXPECT_EQ(!thin, IsGlossy(bsdf.Flags()));
            auto reflected = bsdf.Sample_f(in.si.wo, 0, {.25f, .5f});
            ASSERT_TRUE(reflected.has_value());
            EXPECT_TRUE(reflected->IsReflection());
            EXPECT_EQ(!thin, reflected->IsGlossy());
            EXPECT_EQ(thin, reflected->IsSpecular());
        }
}

TEST(Material, ThinGlassOnBothSides) {
    MaterialInputs in;
    in.Floats("float", "eta", {1.5f});
    BSDF bsdf = in.Evaluate(in.Create("thindielectric"));
    ASSERT_TRUE(bool(bsdf));
    for (Vector3f wo : {in.si.wo, -in.si.wo})
        for (bool reflect : {false, true}) {
            // Multiple reflections give R_sheet = 2 R / (1 + R) for R = 1/25.
            Float u = reflect ? .0625f : .125f;
            Float weight = Float(reflect ? 1 : 12) / 13;
            auto s = bsdf.Sample_f(wo, u, {});
            ASSERT_TRUE(s.has_value());
            EXPECT_EQ(reflect ? wo : -wo, s->wi);
            EXPECT_NEAR(weight, s->pdf, 8 * MachineEpsilon);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_NEAR(weight, s->f[i], 8 * MachineEpsilon);
            auto mask = reflect ? BxDFReflTransFlags::Reflection
                                : BxDFReflTransFlags::Transmission;
            auto forced = bsdf.Sample_f(wo, 1 - u, {}, TransportMode::Radiance, mask);
            ASSERT_TRUE(forced.has_value());
            EXPECT_EQ(s->wi, forced->wi);
            EXPECT_EQ(s->f, forced->f);
            EXPECT_EQ(1, forced->pdf);
            EXPECT_EQ(SampledSpectrum(0), bsdf.f(wo, s->wi));
            EXPECT_EQ(0, bsdf.PDF(wo, s->wi));
        }
}

TEST(DiffuseTransmission, SpectralPeakWeights) {
    // The maxima occur in different lanes. Their ratio places the split at 1/4.
    SampledSpectrum r(0), t(0);
    r[0] = .125f;
    r[1] = .25f;
    t[0] = .5f;
    t[2] = .75f;
    t[3] = .25f;
    DiffuseTransmissionBxDF bxdf(r, t);
    auto mode = TransportMode::Radiance;
    for (Vector3f wo : {Vector3f(0, 0, 1), Vector3f(0, 0, -1)})
        for (bool reflect : {false, true}) {
            Float u = reflect ? NextFloatDown(Float(.25f)) : .25f;
            auto s = bxdf.Sample_f(wo, u, {.5f, .5f}, mode, BxDFReflTransFlags::All);
            ASSERT_TRUE(s.has_value());
            EXPECT_EQ(reflect ? wo : -wo, s->wi);
            EXPECT_EQ((reflect ? r : t) * InvPi, s->f);
            EXPECT_EQ((reflect ? .25f : .75f) * InvPi, s->pdf);
            EXPECT_EQ(s->f, bxdf.f(wo, s->wi, mode));
            EXPECT_EQ(s->pdf, bxdf.PDF(wo, s->wi, mode, BxDFReflTransFlags::All));
            auto opposite = reflect ? BxDFReflTransFlags::Transmission
                                    : BxDFReflTransFlags::Reflection;
            EXPECT_EQ(0, bxdf.PDF(wo, s->wi, mode, opposite));
        }
}

TEST(DiffuseTransmission, SamplingRespectsEnabledLobes) {
    using Mask = BxDFReflTransFlags;
    Vector3f n(0, 0, 1);
    auto mode = TransportMode::Radiance;
    for (Float r : {0.f, .25f})
        for (Float t : {0.f, .5f}) {
            DiffuseTransmissionBxDF sheet{SampledSpectrum(r), SampledSpectrum(t)};
            sheet.Regularize();
            for (bool reflect : {true, false}) {
                Mask mask = Mask::Unset;
                EXPECT_FALSE(sheet.Sample_f(n, .5f, {.5f, .5f}, mode, mask));
                mask |= reflect ? Mask::Reflection : Mask::Transmission;
                auto sample = sheet.Sample_f(n, .5f, {.5f, .5f}, mode, mask);
                Float value = reflect ? r : t;
                Vector3f wi = reflect ? n : -n;
                ASSERT_EQ(value > 0, bool(sample));
                EXPECT_EQ(0, sheet.PDF(n, -wi, mode, mask));
                EXPECT_EQ(value ? InvPi : 0, sheet.PDF(n, wi, mode, mask));
                if (sample) {
                    EXPECT_EQ(wi, sample->wi);
                    EXPECT_EQ(InvPi, sample->pdf);
                    EXPECT_EQ(SampledSpectrum(value * InvPi), sample->f);
                }
            }
        }
}

TEST(Material, InterfaceAndMixEndpoints) {
    for (int i : {0, 1}) {
        MaterialInputs in;
        Material boundary = in.Create("interface");
        EXPECT_FALSE(bool(boundary));
        EXPECT_FALSE(bool(in.Evaluate(boundary)));
        in.named["a"] = in.Create("diffuse");
        in.named["b"] = in.Create("conductor");
        auto &names = in.Add("string", "materials");
        names.AddString("a");
        names.AddString("b");
        in.Floats("float", "amount", {Float(i)});
        Material mix = in.Create("mix");
        ASSERT_TRUE(mix.Is<MixMaterial>());
        EXPECT_FALSE(mix.Cast<MixMaterial>()->AmountNeedsDifferentials());
        BSDF bsdf = in.Evaluate(mix);
        ASSERT_TRUE(bool(bsdf));
        EXPECT_EQ(in.named[i ? "b" : "a"], in.si.material);
        EXPECT_EQ(i ? BxDFFlags::SpecularReflection : BxDFFlags::DiffuseReflection,
                  bsdf.Flags());
    }
}

TEST(Material, HairPigmentsAndStrandPosition) {
    for (Float v : {.125f, .75f}) {
        MaterialInputs in;
        in.Floats("float", "eumelanin", {.75f});
        in.Floats("float", "pheomelanin", {.25f});
        in.Floats("float", "beta_m", {.25f});
        in.Floats("float", "beta_n", {.375f});
        in.si.uv.y = v;
        BSDF bsdf = in.Evaluate(in.Create("hair"));
        ASSERT_TRUE(bool(bsdf));
        auto absorption = HairBxDF::SigmaAFromConcentration(.75f, .25f).Sample(in.lambda);
        HairBxDF expected(2 * v - 1, 1.55f, absorption, .25f, .375f, 2);
        Point2f u(.375f, .625f);
        auto ref = expected.Sample_f(in.si.wo, .5f, u, TransportMode::Radiance,
                                     BxDFReflTransFlags::All);
        auto sample = bsdf.Sample_f(in.si.wo, .5f, u);
        ASSERT_TRUE(ref.has_value());
        ASSERT_TRUE(sample.has_value());
        EXPECT_EQ(ref->wi, sample->wi);
        EXPECT_EQ(ref->f, sample->f);
        EXPECT_EQ(ref->pdf, sample->pdf);
    }
}

TEST(Material, TexturedRoughnessMatchesAnisotropicConstants) {
    UVMapping uv;
    FloatBilerpTexture u(&uv, 0, 0, 1, 1), v(&uv, 0, 1, 0, 1);
    FloatConstantTexture fixedU(.25f), fixedV(.5625f);
    ConstantSpectrum eta(1.5f), reflectance(.5f);
    SpectrumConstantTexture r(&reflectance);
    DielectricMaterial glass(&u, &v, &eta, nullptr, nullptr, true);
    DielectricMaterial uniformGlass(&fixedU, &fixedV, &eta, nullptr, nullptr, true);
    ConductorMaterial metal(nullptr, nullptr, &r, &u, &v, nullptr, nullptr, true);
    ConductorMaterial uniformMetal(nullptr, nullptr, &r, &fixedU, &fixedV, nullptr,
                                   nullptr, true);
    BasicTextureEvaluator basic;
    UniversalTextureEvaluator full;
    MaterialEvalContext ctx;
    ctx.uv = Point2f(.25f, .5625f);
    auto lambda = SampledWavelengths::SampleVisible(.25f);
    auto check = [&](const auto &varying, const auto &fixed, Float fresnel) {
        EXPECT_FALSE(varying.CanEvaluateTextures(basic));
        ASSERT_TRUE(varying.CanEvaluateTextures(full));
        ASSERT_TRUE(fixed.CanEvaluateTextures(basic));
        EXPECT_FALSE(varying.HasSubsurfaceScattering());
        auto a = varying.GetBxDF(full, ctx, lambda);
        auto b = fixed.GetBxDF(basic, ctx, lambda);
        // At normal incidence, G = 1 and D = 1 / (pi * alphaU * alphaV).
        Vector3f n(0, 0, 1);
        auto mode = TransportMode::Radiance;
        Float expected = fresnel / (4 * Pi * .5f * .75f);
        for (int i = 0; i < NSpectrumSamples; ++i)
            EXPECT_NEAR(expected, a.f(n, n, mode)[i], 2e-6 * expected);
        // Swapping the axes would preserve D(n), but change these two densities.
        Vector3f x(.6f, 0, .8f), y(0, .6f, .8f);
        auto mask = BxDFReflTransFlags::All;
        EXPECT_LT(a.PDF(n, x, mode, mask), a.PDF(n, y, mode, mask));
        for (Vector3f wi : {x, y}) {
            EXPECT_EQ(b.f(n, wi, mode), a.f(n, wi, mode));
            EXPECT_EQ(b.PDF(n, wi, mode, mask), a.PDF(n, wi, mode, mask));
        }
    };
    check(glass, uniformGlass, Float(1) / 25);
    check(metal, uniformMetal, .5f);
    EXPECT_FALSE(lambda.SecondaryTerminated());
}

TEST(Material, OutOfBandGlassTransmitsAtUnitIndex) {
    ConstantSpectrum eta(1.5f);
    DenselySampledSpectrum narrow(&eta, 500, 600);
    FloatConstantTexture smooth(0);
    DielectricMaterial glass(&smooth, &smooth, &narrow, nullptr, nullptr, false);
    ThinDielectricMaterial thin(&narrow, nullptr, nullptr);
    auto check = [](const auto &material) {
        auto lambda = SampledWavelengths::SampleUniform(0, 400, 800);
        auto pdf = lambda.PDF();
        ASSERT_TRUE(material.CanEvaluateTextures(BasicTextureEvaluator{}));
        EXPECT_FALSE(material.HasSubsurfaceScattering());
        auto bxdf = material.GetBxDF(UniversalTextureEvaluator{}, {}, lambda);
        EXPECT_TRUE(lambda.SecondaryTerminated());
        EXPECT_EQ(pdf[0] / NSpectrumSamples, lambda.PDF()[0]);
        Vector3f n(0, 0, 1);
        auto mode = TransportMode::Radiance;
        auto reflect = BxDFReflTransFlags::Reflection;
        EXPECT_FALSE(bxdf.Sample_f(n, 0, {}, mode, reflect));
        auto s = bxdf.Sample_f(n, 0, {}, mode, reflect | BxDFReflTransFlags::Transmission);
        ASSERT_TRUE(s.has_value());
        EXPECT_TRUE(s->IsTransmission());
        EXPECT_EQ(-n, s->wi);
        EXPECT_EQ(1, s->eta);
        EXPECT_EQ(1, s->pdf);
        EXPECT_EQ(SampledSpectrum(1), s->f);
    };
    check(glass);
    check(thin);
}

TEST(Material, ScaledMixAndVaryingHairColor) {
    UVMapping uv;
    FloatBilerpTexture ramp(&uv, 0, 0, 1, 1);
    FloatConstantTexture half(.5f), twice(2), eta(1.55f), alpha(2);
    FloatScaledTexture variable(&twice, &ramp), constant(&half, &twice);
    ConstantSpectrum gray(.5f);
    SpectrumConstantTexture color(&gray);
    SpectrumScaledTexture tinted(&color, &ramp);
    HairMaterial hair(nullptr, &tinted, nullptr, nullptr, &eta, &half, &half, &alpha);
    DiffuseMaterial diffuse(&color, nullptr, nullptr);
    Material pair[] = {&diffuse, &hair};
    MixMaterial mix(pair, &variable, 1, 2), fixed(pair, &constant, 1, 2);
    BasicTextureEvaluator basic;
    UniversalTextureEvaluator full;
    EXPECT_FALSE(hair.CanEvaluateTextures(basic));
    ASSERT_TRUE(hair.CanEvaluateTextures(full));
    EXPECT_FALSE(mix.CanEvaluateTextures(basic));
    ASSERT_TRUE(fixed.CanEvaluateTextures(basic));
    EXPECT_TRUE(mix.AmountNeedsDifferentials());
    EXPECT_FALSE(mix.HasSubsurfaceScattering());
    EXPECT_FALSE(hair.HasSubsurfaceScattering());
    MaterialEvalContext ctx;
    ctx.uv = Point2f(0, .75f);
    EXPECT_EQ(pair[0], mix.ChooseMaterial(full, ctx));
    EXPECT_EQ(pair[1], fixed.ChooseMaterial(basic, ctx));
    ctx.uv.x = .5f;
    EXPECT_EQ(pair[1], mix.ChooseMaterial(full, ctx));
    // At u = 1/2 the scaled gray has reflectance 1/4. At v = 3/4, h = 1/2.
    auto lambda = SampledWavelengths::SampleVisible(.375f);
    auto bxdf = hair.GetBxDF(full, ctx, lambda);
    auto sigma = HairBxDF::SigmaAFromReflectance(SampledSpectrum(.25f), .5f, lambda);
    HairBxDF expected(.5f, 1.55f, sigma, .5f, .5f, 2);
    bxdf.Regularize();
    auto mode = TransportMode::Radiance;
    Vector3f wo(.6f, 0, .8f);
    for (Float u : {.25f, .875f}) {
        auto flags = BxDFReflTransFlags::All;
        auto s = bxdf.Sample_f(wo, u, {.375f, .625f}, mode, flags);
        auto ref = expected.Sample_f(wo, u, {.375f, .625f}, mode, flags);
        ASSERT_TRUE(s && ref);
        EXPECT_GT(s->pdf, 0);
        EXPECT_EQ(ref->wi, s->wi);
        EXPECT_EQ(ref->pdf, s->pdf);
        EXPECT_EQ(ref->f, s->f);
    }
}

TEST(BxDF, CombinedEvaluationRespectsScatteringSupport) {
    TrowbridgeReitzDistribution rough(.25f, .5f), smooth(0, 0);
    SampledSpectrum eta(.25f), k(3);
    eta[1] = 1.5f;
    k[2] = .5f;
    ConductorBxDF metal(rough, eta, k), mirror(smooth, eta, k);
    CoatedDiffuseBxDF paint(DielectricBxDF(1.5f, rough), DiffuseBxDF(SampledSpectrum(.5f)),
                             .25f, SampledSpectrum(.25f), .5f, 8, 4);
    ThinDielectricBxDF sheet(1.5f);
    NormalizedFresnelBxDF exit(1.5f);
    auto check = [](BxDF bxdf, bool delta) {
        Vector3f a(.36f, .48f, .8f), b(-.48f, .36f, .8f);
        for (auto mode : {TransportMode::Radiance, TransportMode::Importance})
            for (Vector3f wo : {a, -a})
                for (Vector3f wi : {b, -b}) {
                    Float pdf = -1;
                    auto f = bxdf.f_and_PDF(wo, wi, &pdf, mode);
                    if (delta || !SameHemisphere(wo, wi)) {
                        EXPECT_EQ(SampledSpectrum(0), f);
                        EXPECT_EQ(0, pdf);
                        continue;
                    }
                    EXPECT_GT(pdf, 0);
                    EXPECT_EQ(bxdf.f(wo, wi, mode), f);
                    EXPECT_EQ(bxdf.PDF(wo, wi, mode), pdf);
                    for (int i = 0; i < NSpectrumSamples; ++i)
                        EXPECT_GT(f[i], 0);
                }
    };
    check(&metal, false);
    check(&paint, false);
    check(&exit, false);
    check(&sheet, true);
    check(&mirror, true);
}

TEST(Material, LinearBumpDisplacement) {
    UVMapping uv;
    FloatBilerpTexture displacement(&uv, 0, 0, .5f, .5f);
    MaterialInputs in;
    in.textures.floatTextures["d"] = &displacement;
    in.Add("texture", "displacement").AddString("d");
    Material material = in.Create("diffuse");
    EXPECT_EQ(FloatTexture(&displacement), material.GetDisplacement());
    EXPECT_EQ(nullptr, material.GetNormalMap());
    BSDF bsdf = in.Evaluate(material);
    ASSERT_TRUE(bool(bsdf));
    EXPECT_EQ(.125f, in.si.dudx);
    EXPECT_EQ(.25f, in.si.dvdy);
    EXPECT_EQ(Vector3f(1, 0, .5f), in.si.shading.dpdu);
    EXPECT_EQ(Vector3f(0, 1, 0), in.si.shading.dpdv);
    Vector3f expected = Normalize(Vector3f(-.5f, 0, 1));
    EXPECT_NEAR(0, Length(Vector3f(in.si.shading.n) - expected), 1e-6);
    EXPECT_EQ(Normal3f(0, 0, 1), in.si.n);
    EXPECT_NEAR(0, Length(bsdf.LocalToRender(Vector3f(0, 0, 1)) - expected), 1e-6);

    // With no footprint, BumpMap falls back to a small finite difference.
    MaterialInputs flat;
    Vector3f du, dv;
    BumpMap(UniversalTextureEvaluator{}, &displacement, flat.si, &du, &dv);
    EXPECT_NEAR(0, Length(du - Vector3f(1, 0, .5f)), 1e-4);
    EXPECT_NEAR(0, Length(dv - Vector3f(0, 1, 0)), 1e-4);
}

TEST(Material, SubsurfaceDistanceAndAreaScaling) {
    MaterialInputs input[2];
    Float radius[2];
    SampledSpectrum sr[2], pdf[2];
    BSSRDFProbeSegment ray[2];
    for (int i : {0, 1}) {
        auto &in = input[i];
        in.Add("string", "name").AddString("Ketchup");
        in.Floats("float", "scale", {Float(i + 1)});
        Material material = in.Create("subsurface");
        EXPECT_TRUE(material.HasSubsurfaceScattering());
        BSDF bsdf = in.Evaluate(material);
        ASSERT_TRUE(bool(bsdf));
        EXPECT_TRUE(IsTransmissive(bsdf.Flags()));
        BSSRDF bssrdf = in.si.GetBSSRDF(in.ray, in.lambda, nullptr, in.scratch);
        ASSERT_TRUE(bssrdf.Is<TabulatedBSSRDF>());
        auto table = bssrdf.Cast<TabulatedBSSRDF>();
        auto sample = table->SampleSr(.375f);
        ASSERT_TRUE(sample.has_value());
        radius[i] = *sample;
        EXPECT_GT(radius[i], 0);
        auto segment = bssrdf.SampleSp(.625f, {.375f, .25f});
        ASSERT_TRUE(segment.has_value());
        ray[i] = *segment;
        EXPECT_LT(ray[i].p0.z, 0);
        EXPECT_GT(ray[i].p1.z, 0);

        // Project onto the tangent plane. The normal axis has probability 1/2.
        Float r = .125f / (i + 1);
        sr[i] = table->Sr(r);
        pdf[i] = table->PDF_Sr(r);
        EXPECT_GT(sr[i][0], 0);
        EXPECT_GT(pdf[i][0], 0);
        SubsurfaceInteraction exit(in.si);
        exit.pi = Point3fi(in.si.p() + Vector3f(r, 0, 0));
        SurfaceInteraction surface = exit;
        EXPECT_EQ(exit.p(), surface.p());
        EXPECT_EQ(in.si.shading.n, surface.shading.n);
        EXPECT_EQ(in.si.shading.dpdu, surface.shading.dpdu);
        EXPECT_EQ(in.si.shading.dpdv, surface.shading.dpdv);
        auto s = bssrdf.ProbeIntersectionToSample(exit, in.scratch);
        EXPECT_EQ(sr[i], s.Sp);
        EXPECT_EQ(.5f * pdf[i], s.pdf);
        EXPECT_EQ(Vector3f(0, 0, 1), s.wo);
        ASSERT_TRUE(bool(s.Sw));
        EXPECT_EQ(BxDFFlags::DiffuseReflection, s.Sw.Flags());
        EXPECT_EQ(InvPi, s.Sw.PDF(s.wo, s.wo));
    }
    // Twice the extinction halves all distances and quadruples area densities.
    EXPECT_EQ(radius[0], 2 * radius[1]);
    EXPECT_EQ(sr[0] * 4, sr[1]);
    EXPECT_EQ(pdf[0] * 4, pdf[1]);
    Point3f origin = input[0].si.p();
    EXPECT_NEAR(0, Length((ray[0].p0 - origin) - 2 * (ray[1].p0 - origin)), 1e-6);
    EXPECT_NEAR(0, Length((ray[0].p1 - origin) - 2 * (ray[1].p1 - origin)), 1e-6);
}

TEST(Material, CoatingFresnelAndRegularization) {
    for (bool conductor : {false, true}) {
        MaterialInputs in;
        Material material = in.Create(conductor ? "coatedconductor" : "coateddiffuse");
        EXPECT_TRUE(material.CanEvaluateTextures(BasicTextureEvaluator{}));
        BSDF basic = material.GetBSDF(BasicTextureEvaluator{}, in.si, in.lambda,
                                      in.scratch);
        BSDF full = in.Evaluate(material);
        ASSERT_TRUE(bool(basic));
        ASSERT_TRUE(bool(full));
        Vector3f n = in.si.wo;
        for (BSDF *bsdf : {&basic, &full}) {
            EXPECT_TRUE(IsSpecular(bsdf->Flags()));
            EXPECT_EQ(!conductor, IsDiffuse(bsdf->Flags()));
            EXPECT_FALSE(IsTransmissive(bsdf->Flags()));
            // Both default coatings have index 1.5. Select the top reflection.
            auto reflected = bsdf->Sample_f(n, 0, {.375f, .25f});
            ASSERT_TRUE(reflected.has_value());
            EXPECT_TRUE(reflected->IsSpecular());
            EXPECT_TRUE(reflected->pdfIsProportional);
            EXPECT_EQ(n, reflected->wi);
            EXPECT_NEAR(Float(1) / 25, reflected->pdf, 8 * MachineEpsilon);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_NEAR(Float(1) / 25, reflected->f[i], 8 * MachineEpsilon);
            bsdf->Regularize();
            EXPECT_FALSE(IsSpecular(bsdf->Flags()));
            EXPECT_EQ(conductor, IsGlossy(bsdf->Flags()));
        }
        EXPECT_GT(basic.PDF(n, n), 0);
        EXPECT_EQ(basic.PDF(n, n), full.PDF(n, n));
        EXPECT_EQ(basic.f(n, n), full.f(n, n));
    }
}

}  // namespace

TEST(BxDF, DiagnosticsSeparateLobesAndTransport) {
    EXPECT_EQ(ToString(TransportMode::Radiance), "Radiance");
    EXPECT_EQ(ToString(!TransportMode::Radiance), "Importance");
    EXPECT_EQ(ToString(BxDFReflTransFlags::Unset), "Unset");
    EXPECT_EQ(ToString(BxDFFlags::Unset), "Unset");
    std::string both = ToString(BxDFReflTransFlags::All);
    EXPECT_NE(both.find("Reflection"), std::string::npos);
    EXPECT_NE(both.find("Transmission"), std::string::npos);

    DiffuseTransmissionBxDF sheet(SampledSpectrum(.25f), SampledSpectrum(.5f));
    BxDF diffuse = &sheet;
    std::string flags = ToString(diffuse.Flags());
    EXPECT_NE(flags.find("Reflection"), std::string::npos);
    EXPECT_NE(flags.find("Transmission"), std::string::npos);
    EXPECT_NE(flags.find("Diffuse"), std::string::npos);
    EXPECT_EQ(flags.find("Specular"), std::string::npos);
    std::string rt = diffuse.ToString();
    EXPECT_NE(rt.find("DiffuseTransmissionBxDF R: [ 0.25"), std::string::npos);
    EXPECT_NE(rt.find("T: [ 0.5"), std::string::npos);

    TrowbridgeReitzDistribution roughness(.125f, .375f);
    DielectricBxDF glass(1.5f, roughness);
    ThinDielectricBxDF thin(1.5f);
    EXPECT_NE(ToString(glass.Flags()).find("Glossy"), std::string::npos);
    EXPECT_NE(ToString(thin.Flags()).find("Specular"), std::string::npos);
    EXPECT_NE(BxDF(&glass).ToString().find("alpha_x: 0.125 alpha_y: 0.375"),
              std::string::npos);
    EXPECT_NE(BxDF(&thin).ToString().find("ThinDielectricBxDF eta: 1.5"),
              std::string::npos);
    ConductorBxDF metal(roughness, SampledSpectrum(.75f), SampledSpectrum(2.5f));
    std::string conductor = BxDF(&metal).ToString();
    EXPECT_NE(conductor.find("eta: [ 0.75"), std::string::npos);
    EXPECT_NE(conductor.find("k: [ 2.5"), std::string::npos);
    EXPECT_EQ(ToString(metal.Flags()).find("Transmission"), std::string::npos);
}
