// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/cameras.h>
#include <pbrt/cpu/integrators.h>
#include <pbrt/cpu/primitive.h>
#include <pbrt/filters.h>
#include <pbrt/lights.h>
#include <pbrt/materials.h>
#include <pbrt/media.h>
#include <pbrt/paramdict.h>
#include <pbrt/samplers.h>
#include <pbrt/shapes.h>
#include <pbrt/textures.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/file.h>
#include <pbrt/util/image.h>

#include <initializer_list>
#include <random>

using namespace pbrt;

namespace {

// Keep the parsed values alive until the scene object has been created.
struct SceneParameters {
    std::vector<ParsedParameter> values;

    ParsedParameter &Add(const char *type, const char *name) {
        values.emplace_back(FileLoc{});
        values.back().type = type;
        values.back().name = name;
        return values.back();
    }

    void Floats(const char *type, const char *name, std::initializer_list<Float> v) {
        ParsedParameter &p = Add(type, name);
        for (Float f : v)
            p.AddFloat(f);
    }

    ParameterDictionary Dict() {
        ParsedParameterVector params;
        for (auto &p : values)
            params.push_back(&p);
        return ParameterDictionary(params, RGBColorSpace::sRGB);
    }
};

std::string TestPath(const char *name) {
    return StringPrintf("pbrt-scene-%d-%s", std::random_device{}(), name);
}

struct CroppedFilm {
    BoxFilter filter{Vector2f(.5f, .5f)};
    PixelSensor sensor{RGBColorSpace::sRGB, nullptr, 1, {}};
    RGBFilm film{FilmBaseParameters({16, 8}, Bounds2i({6, 3}, {10, 5}), &filter, 35,
                                    &sensor, "unused.exr"),
                 RGBColorSpace::sRGB};
    CameraTransform transform{AnimatedTransform(Transform())};
};

TEST(RealisticCamera, LensFileAndSquareAperture) {
    CroppedFilm f;
    std::string path = TestPath("lens.dat");
    ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(WriteFileContents(path, "# Biconvex lens and stop (mm)\n"
                                       "50 5 1.5 20\n-50 2 1 20\n0 45 0 16\n"));
    SceneParameters params;
    params.Add("string", "lensfile").AddString(path);
    params.Add("string", "aperture").AddString("square");
    params.Add("float", "focusdistance").AddFloat(2);
    params.Add("float", "aperturediameter").AddFloat(16);
    params.Add("float", "shutteropen").AddFloat(.125f);
    params.Add("float", "shutterclose").AddFloat(.625f);
    auto camera = RealisticCamera::Create(params.Dict(), f.transform, &f.film, nullptr,
                                          nullptr, {});
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_NE(nullptr, camera);

    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.5f);
    CameraSample sample{{8, 4}, {.5f, .5f}, .25f};
    auto cr = camera->GenerateRay(sample, lambda);
    ASSERT_TRUE(cr.has_value());
    EXPECT_EQ(.25f, cr->ray.time);
    // The central square covers 1/4 of the mask and integrates to pi/4.
    // Importance is normalized by the full film area, even with a crop.
    Float filmArea = Sqr(f.film.Diagonal()) * 2 / 5;
    Point2f raster;
    Float we = camera->We(cr->ray, lambda, &raster)[0];
    // Aperture masks use float texels in both builds.
    EXPECT_NEAR(float(Pi), we * filmArea, 64 * MachineEpsilon);
    EXPECT_LT(Distance(sample.pFilm, raster), 8192 * MachineEpsilon);
    Interaction ref(Point3f(0, 0, 2), cr->ray.time, Medium());
    EXPECT_TRUE(camera->SampleWi(ref, {.5f, .5f}, lambda).has_value());
    EXPECT_FALSE(camera->SampleWi(ref, {.9f, .5f}, lambda));
}

TEST(FunctionIntegrator, HaltonErrorCurves) {
    CroppedFilm f;
    PerspectiveCamera camera(CameraBaseParameters(f.transform, &f.film, nullptr, {}, nullptr),
                             45, Bounds2f({-1, -1}, {1, 1}), 0, 10);
    HaltonSampler sampler(6, f.film.FullResolution(), RandomizeStrategy::None);
    const std::string path = TestPath("mse.txt");
    const std::string preview = TestPath("step.exr");
    ASSERT_FALSE(FileExists(preview));
    // Unscrambled Halton points: (0,0), (1/2,1/3), (1/4,2/3),
    // (3/4,1/9), (1/8,4/9), (5/8,7/9). The Gaussian is the product of
    // two N(1/2, 1/4^2) densities conditioned on the unit square.
    const double d = 4 / Pi, r = 2 / 1.00006866455078125;
    const struct {
        const char *name;
        double samples[6];
    } cases[] = {{"step", {2, 0, 2, 0, 2, 0}},
                 {"diagonal", {2, 2, 2, 2, 2, 0}},
                 {"disk", {0, d, d, d, d, d}},
                 {"checkerboard", {0, 0, 0, 0, 2, 2}},
                 {"rotatedcheckerboard", {0, 0, r, 0, r, r}},
                 {"gaussian", {.051192997719288, 2.23809544893805, 1.35747350914424,
                               .505590076865581, .88528657076984, 1.33051159983164}}};
    for (const auto &test : cases) {
        SceneParameters params;
        params.Add("string", "function").AddString(test.name);
        params.Add("string", "filename").AddString(path);
        params.Add("bool", "skipbad").AddBool(false);
        if (test.name == std::string("step"))
            params.Add("string", "imagefilename").AddString(preview);
        ASSERT_FALSE(FileExists(path));
        FunctionIntegrator::Create(params.Dict(), &camera, &sampler, nullptr)->Render();
        auto curve = ReadFloatFile(path);
        EXPECT_TRUE(RemoveFile(path));
        ASSERT_EQ(12u, curve.size());
        double sum = 0;
        for (int i = 0; i < 6; ++i) {
            sum += test.samples[i];
            EXPECT_EQ(i + 1, curve[2 * i]);
            EXPECT_NEAR(Sqr(sum / (i + 1) - 1), curve[2 * i + 1], 2e-6) << test.name;
        }
    }
    ASSERT_TRUE(FileExists(preview));
    auto image = Image::Read(preview);
    EXPECT_TRUE(RemoveFile(preview));
    ASSERT_EQ(Point2i(4, 2), image.image.Resolution());
    ASSERT_EQ(1, image.image.NChannels());
    for (int y = 0; y < 2; ++y)
        for (int x = 0; x < 4; ++x)
            EXPECT_EQ(x < 2 ? 2 : 0, image.image.GetChannel({x, y}, 0));
}

TEST(FunctionIntegrator, SampleCountSchedules) {
    CroppedFilm f;
    PerspectiveCamera camera(CameraBaseParameters(f.transform, &f.film, nullptr, {}, nullptr),
                             45, Bounds2f({-1, -1}, {1, 1}), 0, 10);
    const std::string path = TestPath("step.txt");
    auto check = [&](Sampler sampler, std::initializer_list<int> counts) {
        SceneParameters params;
        params.Add("string", "filename").AddString(path);
        ASSERT_FALSE(FileExists(path));
        FunctionIntegrator::Create(params.Dict(), &camera, sampler, nullptr)->Render();
        auto curve = ReadFloatFile(path);
        EXPECT_TRUE(RemoveFile(path));
        ASSERT_EQ(2 * counts.size(), curve.size());
        // Each first estimate of a step has squared error one. All later
        // reported counts here divide the samples equally between halves.
        int i = 0;
        for (int n : counts) {
            EXPECT_EQ(n, curve[2 * i]);
            EXPECT_EQ(n == 1 ? 1 : 0, curve[2 * i + 1]);
            ++i;
        }
    };
    HaltonSampler halton(8, f.film.FullResolution(), RandomizeStrategy::None);
    PaddedSobolSampler sobol(8, RandomizeStrategy::None);
    StratifiedSampler stratified(2, 2, true);
    check(&halton, {1, 6});
    check(&sobol, {1, 2, 4, 8});
    check(&stratified, {1, 4});
}

TEST(MeasuredMaterial, TensorSpectrumAndSampling) {
    // Small anisotropic tensor with three azimuths and two wavelengths.
    // The uniform sampling tables are independent of its linear spectrum.
    std::string header("tensor_file\0\1\0", 14), data;
    auto bytes = [](auto value) {
        return std::string(reinterpret_cast<const char *>(&value), sizeof(value));
    };
    header += bytes(uint32_t(10));
    constexpr size_t dataStart = 512;
    auto field = [&](const std::string &name, std::initializer_list<int> shape,
                     uint8_t type = 10 /* float32 */) {
        header += bytes(uint16_t(name.size())) + name + bytes(uint16_t(shape.size()));
        header += bytes(type) + bytes(uint64_t(dataStart + data.size()));
        for (int n : shape)
            header += bytes(uint64_t(n));
    };
    field("description", {4}, 1);
    data += "test";
    field("jacobian", {1}, 1);
    data.push_back(1);
    field("phi_i", {3});
    data += bytes(float(-Pi)) + bytes(0.f) + bytes(float(Pi));
    field("theta_i", {1});
    data += bytes(0.f);
    field("wavelengths", {2});
    data += bytes(400.f) + bytes(800.f);
    for (const char *name : {"ndf", "sigma"}) {
        field(name, {2, 2});
        for (int i = 0; i < 4; ++i)
            data += bytes(name[0] == 'n' ? 1.f : 2.f);
    }
    for (const char *name : {"vndf", "luminance"}) {
        field(name, {3, 1, 2, 2});
        for (int i = 0; i < 12; ++i)
            data += bytes(1.f);
    }
    field("spectra", {3, 1, 2, 2, 2});
    for (int phi = 0; phi < 3; ++phi)
        for (float base : {2.f, 6.f})
            for (int i = 0; i < 4; ++i)
                data += bytes(base + phi);
    ASSERT_LE(header.size(), dataStart);
    std::string path = TestPath("measured.bsdf");
    ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(WriteFileContents(path, header + std::string(dataStart - header.size(), 0) +
                                        data));
    SceneParameters params;
    params.Add("string", "filename").AddString(path);
    ParameterDictionary dict = params.Dict();
    NamedTextures textures;
    TextureParameterDictionary tpd(&dict, &textures);
    auto material = MeasuredMaterial::Create(tpd, nullptr, nullptr, {});
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_NE(nullptr, material);
    auto lambda = SampledWavelengths::SampleUniform(0, 400, 800);
    auto bxdf = material->GetBxDF(UniversalTextureEvaluator(), {}, lambda);
    Vector3f n(0, 0, 1);
    auto mode = TransportMode::Radiance;
    auto flags = BxDFReflTransFlags::Reflection;
    // At normal incidence the table multiplier is NDF / (4 sigma) = 1/8.
    auto normal = bxdf.f(n, n, mode);
    auto oblique = bxdf.f(Vector3f(0, .6f, .8f), n, mode);
    for (int i = 0; i < NSpectrumSamples; ++i) {
        Float value = 3 + (lambda[i] - 400) / 100;
        EXPECT_NEAR(value / 8, normal[i], 1e-6);
        EXPECT_NEAR((value + .5f) / 8, oblique[i], 1e-6);
    }
    // A uniform warp maps the central sample to theta_m = pi/8.
    auto s = bxdf.Sample_f(n, .5f, {.5f, .5f}, mode, flags);
    ASSERT_TRUE(s.has_value());
    EXPECT_NEAR(std::sqrt(.5), s->wi.z, 1e-6);
    EXPECT_NEAR(1 / (std::sqrt(2.) * Sqr(Pi)), s->pdf, 1e-6);
    EXPECT_NEAR(s->pdf, bxdf.PDF(n, s->wi, mode, flags), 1e-6);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_NEAR(normal[i], s->f[i] * s->wi.z, 1e-6);
}

TEST(BilinearPatch, AreaAndSolidAngleDensities) {
    // A 2x2 square and a trapezoid of height 2 and widths 2 and 1.
    // The trapezoid has a nonconstant Jacobian but uniform area density.
    Transform id;
    for (bool square : {true, false}) {
        SceneParameters params;
        Float x = square ? 1 : 0;
        params.Floats("point3", "P", {-1, -1, 1, 1, -1, 1, -1, 1, 1, x, 1, 1});
        params.Floats("point2", "uv", {2, 3, 4, 3, 2, 6, 4, 6});
        auto shapes = Shape::Create("bilinearmesh", &id, &id, true, params.Dict(), {},
                                    nullptr, {});
        ASSERT_EQ(1u, shapes.size());
        Shape patch = shapes[0];
        Float area = square ? 4 : 3;
        EXPECT_NEAR(area, patch.Area(), 2e-6);
        EXPECT_EQ(Vector3f(0, 0, -1), patch.NormalBounds().w);
        EXPECT_EQ(Point3f(-1, -1, 1), patch.Bounds().pMin);
        EXPECT_EQ(Point3f(1, 1, 1), patch.Bounds().pMax);

        ShapeSampleContext ctx(Point3fi(Point3f(0, 0, 0)), {}, {}, .25f);
        EXPECT_EQ(0, patch.PDF(ctx, Vector3f(0, 0, -1)));
        for (Point2f u : {Point2f(.25f, .375f), Point2f(.75f, .875f)}) {
            auto a = patch.Sample(u);
            ASSERT_TRUE(a.has_value());
            EXPECT_NEAR(1 / area, a->pdf, 2e-6);
            EXPECT_NEAR(a->pdf, patch.PDF(a->intr), 2e-6);
            EXPECT_EQ(Normal3f(0, 0, -1), a->intr.n);
            EXPECT_NEAR(2 + 2 * u.x, a->intr.uv.x, 2e-6);
            EXPECT_NEAR(3 + 1.5f * (a->intr.p().y + 1), a->intr.uv.y, 2e-6);
            auto s = patch.Sample(ctx, u);
            ASSERT_TRUE(s.has_value());
            EXPECT_EQ(.25f, s->intr.time);
            Vector3f wi = Normalize(s->intr.p() - ctx.p());
            // A cube face subtends 4 pi / 6. For a trapezoid the area
            // sample is converted to solid angle by distance^2 / cos.
            Float density = square ? 6 / (4 * Pi) : 1 / (area * Pow<3>(wi.z));
            EXPECT_NEAR(density, s->pdf, 5e-6);
            EXPECT_NEAR(density, patch.PDF(ctx, wi), 5e-6);
            Ray ray(ctx.p(), wi);
            EXPECT_FALSE(patch.IntersectP(ray, .5f));
            EXPECT_TRUE(patch.IntersectP(ray, 2));
            auto hit = patch.Intersect(ray, 2);
            ASSERT_TRUE(hit.has_value());
            EXPECT_LT(Distance(s->intr.p(), hit->intr.p()), 5e-6);
            EXPECT_LT(Distance(s->intr.uv, hit->intr.uv), 5e-6);
        }
    }
}

TEST(SimpleVolPath, EmissionAndDepthLimit) {
    ConstantSpectrum zero(0), one(1), two(2);
    HomogeneousMedium absorber(&one, &zero, 1, &two, 3, 0, {});
    HomogeneousMedium scatterer(&zero, &one, 1, &two, 3, 0, {});
    UniformInfiniteLight sky(Transform(), &one, 4);
    IndependentSampler sampler(1);
    auto check = [&](Medium medium, int depth, Float expected) {
        SceneParameters params;
        params.Add("integer", "maxdepth").AddInt(depth);
        auto integrator = SimpleVolPathIntegrator::Create(params.Dict(), nullptr,
                                                          &sampler, nullptr, {&sky},
                                                          nullptr);
        auto lambda = SampledWavelengths::SampleVisible(.5f);
        Float primaryPDF = lambda.PDF()[0];
        ScratchBuffer scratch;
        sampler.StartPixelSample({0, 0}, 0, 0);
        RayDifferential ray({0, 0, 0}, {0, 0, 1}, 0, medium);
        auto L = integrator->Li(ray, lambda, &sampler, scratch, nullptr);
        EXPECT_TRUE(lambda.SecondaryTerminated());
        EXPECT_EQ(primaryPDF / NSpectrumSamples, lambda.PDF()[0]);
        EXPECT_EQ(SampledSpectrum(expected), L);
    };
    // A ray in vacuum sees the sky. In an infinite absorber it sees only
    // medium emission. A pure scatterer reaches the depth limit instead.
    check(nullptr, 0, 4);
    check(&absorber, 0, 6);
    check(&scatterer, 0, 0);
    check(&scatterer, 2, 0);
}

TEST(AmbientOcclusion, VisibilityDistanceAndSamplingWeights) {
    Transform id;
    Sphere sphere(&id, &id, false, 1, -1, 1, 360);
    ConstantSpectrum white(1);
    SpectrumConstantTexture kd(&white);
    DiffuseMaterial material(&kd, nullptr, nullptr);
    SimplePrimitive primitive(&sphere, &material);
    CroppedFilm f;
    PerspectiveCamera camera(CameraBaseParameters(f.transform, &f.film, nullptr, {}, nullptr),
                             45, Bounds2f({-1, -1}, {1, 1}), 0, 10);
    StratifiedSampler sampler(2, 1, false);
    for (bool cosine : {true, false}) {
        for (Float limit : {.25f, 3.f}) {
            SceneParameters params;
            params.Add("float", "maxdistance").AddFloat(limit);
            params.Add("bool", "cossample").AddBool(cosine);
            auto ao = AOIntegrator::Create(params.Dict(), &white, &camera, &sampler,
                                           &primitive, {}, nullptr);
            // A ray from the center hits the inside of the sphere. The distance
            // to the opposite wall is 2 cos(theta), between .5 and 2 here.
            RayDifferential ray({0, 0, 0}, {1, 0, 0});
            for (int i = 0; i < 2; ++i) {
                ScratchBuffer scratch;
                auto lambda = SampledWavelengths::SampleVisible(.5f);
                sampler.StartPixelSample({0, 0}, i, 0);
                Float weight = cosine ? 1 : 2 * sampler.Get2D().x;
                sampler.StartPixelSample({0, 0}, i, 0);
                auto L = ao->Li(ray, lambda, &sampler, scratch, nullptr);
                for (int c = 0; c < NSpectrumSamples; ++c)
                    EXPECT_NEAR(limit < 1 ? weight : 0,
                                L[c] * SpectrumToPhotometric(&white), 2e-6);
            }
        }
    }
}

TEST(RGBGridMedium, SpectralInterpolationAndMajorant) {
    // Convert each voxel to a spectrum before interpolation. Interpolating
    // red and blue as RGB and then converting gives a different midpoint.
    SceneParameters params;
    params.Add("integer", "nx").AddInt(2);
    params.Add("float", "scale").AddFloat(2);
    params.Add("float", "Lescale").AddFloat(3);
    params.Floats("rgb", "sigma_a", {1, 0, 0, 0, 0, 1});
    params.Floats("rgb", "sigma_s", {0, 0, 1, 1, 0, 0});
    params.Floats("rgb", "Le", {1, 0, 0, 0, 0, 1});
    Transform t = Translate({3, -1, 2});
    auto grid = RGBGridMedium::Create(params.Dict(), t, nullptr, {});
    ASSERT_NE(nullptr, grid);
    EXPECT_TRUE(grid->IsEmissive());
    auto lambda = SampledWavelengths::SampleUniform(.125f);
    auto &cs = *RGBColorSpace::sRGB;
    auto r = RGBUnboundedSpectrum(cs, RGB(1, 0, 0)).Sample(lambda);
    auto b = RGBUnboundedSpectrum(cs, RGB(0, 0, 1)).Sample(lambda);
    auto lr = RGBIlluminantSpectrum(cs, RGB(1, 0, 0)).Sample(lambda);
    auto lb = RGBIlluminantSpectrum(cs, RGB(0, 0, 1)).Sample(lambda);
    for (Float w : {0.f, .25f, .5f, 1.f}) {
        auto mp = grid->SamplePoint(t(Point3f(.25f + .5f * w, .5f, .5f)), lambda);
        for (int c = 0; c < NSpectrumSamples; ++c) {
            EXPECT_NEAR(2 * Lerp(w, r[c], b[c]), mp.sigma_a[c], 2e-6);
            EXPECT_NEAR(2 * Lerp(w, b[c], r[c]), mp.sigma_s[c], 2e-6);
            EXPECT_NEAR(3 * Lerp(w, lr[c], lb[c]), mp.Le[c], 2e-6);
        }
    }
    Ray ray(t(Point3f(-1, .5f, .5f)), Vector3f(1, 0, 0));
    auto segments = grid->SampleRay(ray, 3, lambda);
    Float length = 0;
    while (auto segment = segments.Next()) {
        auto p = ray((segment->tMin + segment->tMax) / 2);
        auto mp = grid->SamplePoint(p, lambda);
        for (int c = 0; c < NSpectrumSamples; ++c)
            EXPECT_GE(segment->sigma_maj[c], mp.sigma_a[c] + mp.sigma_s[c]);
        length += segment->tMax - segment->tMin;
    }
    EXPECT_NEAR(1, length, 5e-6);
}

TEST(DistantLight, ProjectedDiskAndDeltaDirection) {
    ConstantSpectrum one(1);
    DistantLight light(Transform(), &one, 2);
    // Bounds centered at (2,4,6) with circumradius 3.
    light.Preprocess(Bounds3f({1, 2, 4}, {3, 6, 8}));
    auto lambda = SampledWavelengths::SampleVisible(.5f);
    auto le = light.SampleLe({.5f, .5f}, {}, lambda, .75f);
    ASSERT_TRUE(le.has_value());
    EXPECT_EQ(Point3f(2, 4, 9), le->ray.o);
    EXPECT_EQ(Vector3f(0, 0, -1), le->ray.d);
    EXPECT_EQ(.75f, le->ray.time);
    EXPECT_EQ(1, le->pdfDir);
    EXPECT_NEAR(1 / (9 * Pi), le->pdfPos, 32 * MachineEpsilon);
    Float pos, dir;
    light.PDF_Le(le->ray, &pos, &dir);
    EXPECT_NEAR(le->pdfPos, pos, 32 * MachineEpsilon);
    EXPECT_EQ(0, dir);
    auto phi = light.Phi(lambda);
    for (int c = 0; c < NSpectrumSamples; ++c) {
        EXPECT_EQ(2, le->L[c]);
        EXPECT_NEAR(18 * Pi, phi[c], 2e-5);
    }
}

TEST(GridMedium, TemperatureCutoffAndEmissionScale) {
    SceneParameters params;
    params.Add("integer", "nx").AddInt(2);
    params.Add("float", "scale").AddFloat(2);
    params.Floats("float", "density", {1, 3});
    params.Floats("float", "temperature", {150, 2150});
    params.Floats("float", "Lescale", {1, 3});
    params.Add("float", "temperatureoffset").AddFloat(100);
    params.Add("float", "temperaturescale").AddFloat(2);
    auto grid = GridMedium::Create(params.Dict(), Transform(), nullptr, {});
    ASSERT_NE(nullptr, grid);
    EXPECT_TRUE(grid->IsEmissive());
    auto lambda = SampledWavelengths::SampleVisible(.25f);
    // Offset then scale the temperature before evaluating the blackbody.
    // At the first cell center this lands exactly on the 100 K cutoff.
    auto cold = grid->SamplePoint({.25f, .5f, .5f}, lambda);
    auto middle = grid->SamplePoint({.5f, .5f, .5f}, lambda);
    auto hot = grid->SamplePoint({.75f, .5f, .5f}, lambda);
    EXPECT_EQ(SampledSpectrum(2), cold.sigma_a);
    EXPECT_EQ(SampledSpectrum(4), middle.sigma_s);
    EXPECT_EQ(SampledSpectrum(6), hot.sigma_a);
    EXPECT_EQ(SampledSpectrum(0), cold.Le);
    EXPECT_EQ(2 * BlackbodySpectrum(2100).Sample(lambda), middle.Le);
    EXPECT_EQ(3 * BlackbodySpectrum(4100).Sample(lambda), hot.Le);
}

TEST(Checkerboard, TransformedFootprint) {
    auto lambda = SampledWavelengths::SampleVisible(.25f);
    Transform t = Translate({2, 0, 0}) * Scale(3, 1, 1);
    for (int dimension : {2, 3}) {
        SceneParameters params;
        params.Add("integer", "dimension").AddInt(dimension);
        auto dict = params.Dict();
        NamedTextures textures;
        TextureParameterDictionary tp(&dict, &textures);
        auto scalar = FloatCheckerboardTexture::Create(t, tp, nullptr, {});
        auto spectrum = SpectrumCheckerboardTexture::Create(t, tp, SpectrumType::Albedo,
                                                            nullptr, {});
        ASSERT_NE(nullptr, scalar);
        ASSERT_NE(nullptr, spectrum);
        auto check = [&](Float x, Float width, Float expected) {
            TextureEvalContext ctx;
            ctx.uv = Point2f(x, .5f);
            ctx.dudy = width;
            ctx.p = t(Point3f(x, .5f, .5f));
            ctx.dpdy = t(Vector3f(width, 0, 0));
            EXPECT_NEAR(expected, scalar->Evaluate(ctx), 1e-6);
            auto s = spectrum->Evaluate(ctx, lambda);
            for (int i = 0; i < NSpectrumSamples; ++i)
                EXPECT_NEAR(expected, s[i], 1e-6);
        };
        check(-.25f, 0, 0);
        check(.75f, 0, 1);
        // The triangular filter has radius 1/2, so its tail past x=1
        // weighs 1/8 at x=.75 and 1/2 at the boundary.
        check(.75f, Float(1) / 3, .875f);
        check(1, Float(1) / 3, .5f);
    }
}

TEST(ImageLights, EmissionAndIllumination) {
    // All four texels have the same luminance and, for the projection,
    // the same foreshortening factor at their centers.
    Image im(PixelFormat::Float, {2, 2}, {"R", "G", "B"});
    for (int y = 0; y < 2; ++y)
        for (int x = 0; x < 2; ++x)
            for (int c = 0; c < 3; ++c)
                im.SetChannel({x, y}, c, .25f * (c + 1));
    ImageMetadata md;
    md.colorSpace = RGBColorSpace::sRGB;
    auto path = TestPath("light.exr");
    ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(im.Write(path, md));
    SceneParameters params;
    params.Add("string", "filename").AddString(path);
    params.Add("float", "power").AddFloat(10);
    Transform t = Translate({1, 2, 3});
    Light projector = ProjectionLight::Create(t, nullptr, params.Dict(), nullptr, {});
    Light gonio = GoniometricLight::Create(t, nullptr, params.Dict(), RGBColorSpace::sRGB,
                                           nullptr, {});
    EXPECT_TRUE(RemoveFile(path));
    auto lambda = SampledWavelengths::SampleVisible(.25f);
    for (Light light : {projector, gonio}) {
        auto bounds = light.Bounds();
        ASSERT_TRUE(bounds.has_value());
        EXPECT_EQ(Point3f(1, 2, 3), bounds->bounds.pMin);
        EXPECT_EQ(Point3f(1, 2, 3), bounds->bounds.pMax);
        auto le = light.SampleLe({.3f, .7f}, {.125f, .625f}, lambda, .25f);
        ASSERT_TRUE(le.has_value());
        // Transforming a ray offsets its origin by the projected position error.
        Point3f origin(1, 2, 3);
        EXPECT_LT(Distance(origin, le->ray.o), 32 * MachineEpsilon);
        EXPECT_EQ(.25f, le->ray.time);
        EXPECT_EQ(1, le->pdfPos);
        Float pos, dir;
        light.PDF_Le(le->ray, &pos, &dir);
        EXPECT_EQ(0, pos);
        // 90 degree projection covers a square of area 4 at unit depth.
        // The goniometer uses an equal-area map over the sphere.
        Float pdf = light.Is<ProjectionLight>() ? 1 / (4 * Pow<3>(le->ray.d.z))
                                                : 1 / (4 * Pi);
        EXPECT_NEAR(pdf, le->pdfDir, 1e-6);
        EXPECT_NEAR(pdf, dir, 1e-6);
        ASSERT_GT(le->L.MaxComponentValue(), 0);
        for (Float distance : {2.f, 4.f}) {
            LightSampleContext ctx(Point3fi(origin + distance * le->ray.d), {}, {});
            auto li = light.SampleLi(ctx, {}, lambda);
            ASSERT_TRUE(li.has_value());
            EXPECT_LT(Length(li->wi + le->ray.d), 1e-6);
            EXPECT_EQ(1, li->pdf);
            EXPECT_EQ(0, light.PDF_Li(ctx, li->wi));
            for (int c = 0; c < NSpectrumSamples; ++c)
                EXPECT_NEAR(le->L[c], li->L[c] * Sqr(distance), 1e-5 * le->L[c]);
        }
    }
    for (Vector3f d : {Vector3f(0, 0, -1), Normalize(Vector3f(2, 0, 1))}) {
        Ray ray({1, 2, 3}, d);
        Float pos, dir;
        projector.PDF_Le(ray, &pos, &dir);
        EXPECT_EQ(0, dir);
        EXPECT_FALSE(projector.SampleLi(LightSampleContext(Point3fi(ray(2)), {}, {}),
                                        {}, lambda));
    }
}

TEST(Film, AuxiliaryChannelsOnDisk) {
    BoxFilter filter(Vector2f(.5f, .5f));
    CameraTransform camera{AnimatedTransform(Transform())};
    for (bool spectral : {false, true}) {
        const std::string path = TestPath(spectral ? "spectral.exr" : "gbuffer.exr");
        ASSERT_FALSE(FileExists(path));
        SceneParameters params;
        params.Add("integer", "xresolution").AddInt(1);
        params.Add("integer", "yresolution").AddInt(1);
        params.Add("bool", "savefp16").AddBool(false);
        params.Add("string", "filename").AddString(path);
        if (spectral) {
            params.Add("integer", "nbuckets").AddInt(2);
            params.Add("float", "lambdamin").AddFloat(400);
            params.Add("float", "lambdamax").AddFloat(800);
        }
        Film film = Film::Create(spectral ? "spectral" : "gbuffer", params.Dict(), 1,
                                 camera, &filter, nullptr, {});
        EXPECT_EQ(!spectral, film.UsesVisibleSurface());
        auto lambda = film.SampleWavelengths(.125f);
        SurfaceInteraction si(Point3fi(Point3f(1, 2, 3)), {.25f, .75f}, {0, 0, -1},
                              {1, 0, 0}, {0, 1, 0}, {}, {}, 0, false);
        si.dpdx = Vector3f(0, 0, -2);
        si.dpdy = Vector3f(0, 0, 3);
        VisibleSurface surface(si, SampledSpectrum(.5f), lambda);
        SampledSpectrum L;
        for (int c = 0; c < NSpectrumSamples; ++c)
            L[c] = lambda[c] < 600 ? 1 : 2;
        film.AddSample({0, 0}, L, lambda, spectral ? nullptr : &surface, 3);
        RGB cameraRGB = film.GetPixelRGB({0, 0});
        // The splat doubles the camera contribution and leaves surface
        // attributes unchanged, regardless of the camera sample weight.
        film.AddSplat({.5f, .5f}, 2 * L, lambda);
        ImageMetadata md;
        Image memory = film.GetImage(&md, .5f);
        film.WriteImage({}, .5f);
        ASSERT_TRUE(FileExists(path));
        auto disk = Image::Read(path);
        EXPECT_TRUE(RemoveFile(path));
        for (const Image *image : {&memory, &disk.image}) {
            ASSERT_EQ(spectral ? 5 : 25, image->NChannels());
            auto rgb = image->GetChannelDesc({"R", "G", "B"});
            ASSERT_EQ(3u, rgb.size());
            auto color = image->GetChannels({0, 0}, rgb);
            for (int c = 0; c < 3; ++c)
                EXPECT_NEAR(2 * cameraRGB[c], color[c],
                            2e-5 * std::max<Float>(1, std::abs(cameraRGB[c])));
            if (spectral) {
                auto desc = image->GetChannelDesc({"S0.500,000nm", "S0.700,000nm"});
                ASSERT_EQ(2u, desc.size());
                auto values = image->GetChannels({0, 0}, desc);
                EXPECT_NEAR(2 * CIE_Y_integral, values[0], 1e-4);
                EXPECT_NEAR(4 * CIE_Y_integral, values[1], 1e-4);
            } else {
                auto desc = image->GetChannelDesc({"P.X", "P.Y", "P.Z", "N.Z", "Ns.Z",
                                                   "dzdx", "dzdy", "u", "v"});
                ASSERT_EQ(9u, desc.size());
                auto values = image->GetChannels({0, 0}, desc);
                Float expected[] = {1, 2, 3, -1, -1, 2, 3, .25f, .75f};
                for (int i = 0; i < 9; ++i)
                    EXPECT_EQ(expected[i], values[i]);
            }
        }
    }
}

}  // namespace
