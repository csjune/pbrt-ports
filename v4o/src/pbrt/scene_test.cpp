// SPDX-License-Identifier: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/util/memory.h>
#include <pbrt/options.h>
#include <pbrt/scene.h>
#include <pbrt/parser.h>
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
#include <pbrt/testparams.h>
#include <pbrt/textures.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/file.h>
#include <pbrt/util/image.h>

#include <initializer_list>
#include <random>

using namespace pbrt;

namespace {

std::string TestPath(const char *name) {
    return StringPrintf("pbrt-scene-%d-%s", std::random_device{}(), name);
}

struct RestoreOptions {
    PBRTOptions saved = *Options;
    ~RestoreOptions() { *Options = saved; }
};

struct CroppedFilm {
    BoxFilter filter{Vector2f(.5f, .5f)};
    PixelSensor sensor{RGBColorSpace::sRGB, nullptr, 1, {}};
    RGBFilm film{FilmBaseParameters({16, 8}, Bounds2i({6, 3}, {10, 5}), &filter, 35,
                                    &sensor, "unused.exr"),
                 RGBColorSpace::sRGB};
    CameraTransform transform{AnimatedTransform(Transform())};
};

TEST(RealisticCamera, RejectsMissingAndIncompleteLensData) {
    CroppedFilm f;
    SceneParameters params;
    auto create = [&]() {
        return RealisticCamera::Create(params.Dict(), f.transform, &f.film, nullptr,
                                       nullptr, {});
    };
    EXPECT_EQ(nullptr, create());
    std::string path = TestPath("incomplete-lens.dat");
    ASSERT_FALSE(FileExists(path));
    params.Add("string", "lensfile").AddString(path);
    EXPECT_EQ(nullptr, create());
    for (const char *contents : {"# No elements\n", "50 5 1.5 20\n-50 2 1\n"}) {
        ASSERT_TRUE(WriteFileContents(path, contents));
        EXPECT_EQ(nullptr, create());
        EXPECT_TRUE(RemoveFile(path));
    }
}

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

TEST(ImageTileIntegrator, DebugStartReplaysOneSample) {
    CroppedFilm f;
    const std::string path = TestPath("debug-start.exr");
    ASSERT_FALSE(FileExists(path));
    auto film = RGBFilm::CreateMatching(&f.film, path);
    CameraBaseParameters base(f.transform, film.get(), nullptr, {}, nullptr);
    PerspectiveCamera camera(base, 45, Bounds2f({-1, -1}, {1, 1}), 0, 10);
    IndependentSampler sampler(8, 7), reference(8, 7);
    ConstantSpectrum one(1);
    UniformInfiniteLight sky(Transform(), &one, 3);
    RandomWalkIntegrator integrator(0, &camera, &sampler, nullptr, {&sky});

    // The first draw selects the wavelengths for this particular pixel and sample.
    Point2i target(8, 4);
    reference.StartPixelSample(target, 5, 0);
    auto lambda = film->SampleWavelengths(reference.Get1D());
    for (Point2i p : film->PixelBounds())
        film->AddSample(p, SampledSpectrum(1), lambda, nullptr, 1);
    RGB initial = film->GetPixelRGB(target);
    ASSERT_GT(initial.Average(), 0);

    RestoreOptions restore;
    Options->disableWavelengthJitter = false;
    Options->debugStart = "8,4,5";
    integrator.Render();
    bool wroteFile = FileExists(path);
    EXPECT_FALSE(wroteFile);
    if (wroteFile)
        EXPECT_TRUE(RemoveFile(path));

    // One unit-weight sample of the sky raises the mean from 1 to 2.
    // Seeding the film makes a second replay of the same sample observable.
    for (Point2i p : film->PixelBounds()) {
        RGB rgb = film->GetPixelRGB(p);
        if (p != target) {
            EXPECT_EQ(initial, rgb);
            continue;
        }
        for (int c = 0; c < 3; ++c)
            EXPECT_NEAR(2 * initial[c], rgb[c],
                        2e-5 * std::max<Float>(1, std::abs(initial[c])));
    }
}

TEST(FunctionIntegrator, IndependentErrorCurve) {
    CroppedFilm f;
    CameraBaseParameters base(f.transform, &f.film, nullptr, {}, nullptr);
    PerspectiveCamera camera(base, 45, Bounds2f({-1, -1}, {1, 1}), 0, 10);
    IndependentSampler sampler(5, 7);
    const std::string path = TestPath("independent-mse.txt");
    ASSERT_FALSE(FileExists(path));
    SceneParameters params;
    params.Add("string", "filename").AddString(path);
    FunctionIntegrator::Create(params.Dict(), &camera, &sampler, nullptr)->Render();
    ASSERT_TRUE(FileExists(path));
    auto curve = ReadFloatFile(path);
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_EQ(10u, curve.size());

    // For the step, the error at a pixel is (left - right) / n. With seed 7
    // these are the sums of squared count differences over the eight pixels
    // at absolute coordinates [6,10) x [3,5). Every prefix should be reported.
    const int squaredDifferences[] = {8, 20, 40, 56, 72};
    for (int i = 0; i < 5; ++i) {
        int n = i + 1;
        EXPECT_EQ(n, curve[2 * i]);
        EXPECT_NEAR(squaredDifferences[i] / (8.0 * n * n), curve[2 * i + 1], 1e-6);
    }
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
    EXPECT_TRUE(material->CanEvaluateTextures(BasicTextureEvaluator{}));
    EXPECT_FALSE(material->HasSubsurfaceScattering());
    EXPECT_FALSE(material->GetDisplacement());
    EXPECT_EQ(nullptr, material->GetNormalMap());
    EXPECT_EQ(BxDFFlags::GlossyReflection, bxdf.Flags());
    bxdf.Regularize();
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
    auto transmit = BxDFReflTransFlags::Transmission;
    EXPECT_FALSE(bxdf.Sample_f(n, .5f, {.5f, .5f}, mode, transmit));
    EXPECT_EQ(0, bxdf.PDF(n, s->wi, mode, transmit));
    EXPECT_EQ(0, bxdf.PDF(n, -s->wi, mode, flags));
    EXPECT_EQ(SampledSpectrum(0), bxdf.f(n, -s->wi, mode));
    auto back = bxdf.Sample_f(-n, .5f, {.5f, .5f}, mode, flags);
    ASSERT_TRUE(back.has_value());
    EXPECT_EQ(-s->wi, back->wi);
    EXPECT_EQ(s->pdf, back->pdf);
    EXPECT_EQ(s->f, back->f);
    ASSERT_TRUE(material->HasConstantBxDF());
    EXPECT_FALSE(material->NeedsDifferentials());
    auto cached = material->GetBxDFConstant({}, lambda);
    Float pdf = -1;
    EXPECT_EQ(bxdf.f(n, s->wi, mode), cached.f_and_PDF(n, s->wi, &pdf, mode));
    EXPECT_NEAR(s->pdf, pdf, 1e-6);
    EXPECT_EQ(SampledSpectrum(0), cached.f_and_PDF(n, -s->wi, &pdf, mode));
    EXPECT_EQ(0, pdf);
}

TEST(PlyMesh, FactoryDisplacesFromInterpolatedCoordinates) {
    std::string path = TestPath("displaced.ply");
    ASSERT_FALSE(FileExists(path));
    // z = u / 2 before the render-space transform. The long edges require
    // subdivision, so the midpoint UVs must be interpolated before evaluation.
    ASSERT_TRUE(WritePLY(path, {0, 1, 2}, {}, {{0, 0, 0}, {1, 0, 0}, {0, 1, 0}},
                         {{0, 0, 1}, {0, 0, 1}, {0, 0, 1}},
                         {{0, 0}, {1, 0}, {0, 1}}, {17}));
    SceneParameters params;
    params.Add("string", "filename").AddString(path);
    params.Add("texture", "displacement").AddString("ramp");
    params.Floats("float", "edgelength", {.75f});
    UVMapping uv;
    FloatBilerpTexture ramp(&uv, 0, 0, .5f, .5f);
    Transform render = Translate({1, 0, 2}) * Scale(2, 1, 4), object = Inverse(render);
    auto shapes = Shape::Create("plymesh", &render, &object, false, params.Dict(),
                                {{"ramp", &ramp}}, nullptr, {});
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_GT(shapes.size(), 1u);
    Float area = 0;
    for (Shape shape : shapes)
        area += shape.Area();
    EXPECT_NEAR(std::sqrt(2.), area, 2e-6);
    for (Float u : {.125f, .375f, .6875f}) {
        Ray ray({1 + 2 * u, .15625f, 0}, {0, 0, 1});
        bool found = false;
        for (Shape shape : shapes) {
            auto hit = shape.Intersect(ray);
            if (!hit)
                continue;
            found = true;
            EXPECT_EQ(17, hit->intr.faceIndex);
            EXPECT_NEAR(u, hit->intr.uv.x, 1e-6);
            EXPECT_NEAR(.15625f, hit->intr.uv.y, 1e-6);
            EXPECT_NEAR(2 + 2 * u, hit->tHit, 2e-6);
            EXPECT_FALSE(shape.IntersectP(ray, 2));
        }
        EXPECT_TRUE(found);
    }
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

namespace {

TEST(SceneParameters, TypedLookupsAndRemoval) {
    SceneParameters p;
    p.Add("float", "f").AddFloat(1.5);
    p.Add("integer", "i").AddInt(3);
    p.Add("bool", "b").AddBool(true);
    p.Add("string", "s").AddString("value");
    p.Floats("point2", "p2", {1, 2});
    p.Floats("vector2", "v2", {3, 4});
    p.Floats("point3", "p3", {1, 2, 3});
    p.Floats("vector3", "v3", {4, 5, 6});
    p.Floats("normal", "n", {0, 0, 1});
    p.Add("texture", "t").AddString("tex");
    p.Floats("float", "fa", {1, 2, 3});
    auto &ints = p.Add("integer", "ia");
    ints.AddInt(4);
    ints.AddInt(5);
    auto &strings = p.Add("string", "sa");
    strings.AddString("a");
    strings.AddString("b");
    auto &flags = p.Add("bool", "ba");
    flags.AddBool(false);
    flags.AddBool(true);
    p.Floats("point2", "pa", {1, 2, 3, 4});
    p.Floats("vector2", "va", {5, 6, 7, 8});
    p.Floats("point3", "pb", {1, 2, 3, 4, 5, 6});
    p.Floats("vector3", "vb", {3, 2, 1, 6, 5, 4});
    p.Floats("normal", "na", {0, 0, 1, 0, 1, 0});
    auto dict = p.Dict();
    NamedTextures textures;
    TextureParameterDictionary params(&dict, &textures);
    EXPECT_EQ(1.5, params.GetOneFloat("f", 0));
    EXPECT_EQ(3, params.GetOneInt("i", 0));
    EXPECT_TRUE(params.GetOneBool("b", false));
    EXPECT_EQ("value", params.GetOneString("s", ""));
    EXPECT_EQ(Point2f(1, 2), params.GetOnePoint2f("p2", {}));
    EXPECT_EQ(Vector2f(3, 4), params.GetOneVector2f("v2", {}));
    EXPECT_EQ(Point3f(1, 2, 3), params.GetOnePoint3f("p3", {}));
    EXPECT_EQ(Vector3f(4, 5, 6), params.GetOneVector3f("v3", {}));
    EXPECT_EQ(Normal3f(0, 0, 1), params.GetOneNormal3f("n", {}));
    EXPECT_EQ("tex", dict.GetTexture("t"));
    EXPECT_EQ(7, params.GetOneFloat("i", 7));
    EXPECT_TRUE(params.GetFloatArray("i").empty());
    EXPECT_TRUE(dict.GetTexture("s").empty());
    EXPECT_EQ("\"float f\" [ 1.5 ]", dict.ToParameterDefinition("f"));
    EXPECT_NE(nullptr, dict.loc("f"));
    EXPECT_EQ(nullptr, dict.loc("absent"));

    auto checkPair = [](const auto &values, const auto &a, const auto &b) {
        ASSERT_EQ(2u, values.size());
        EXPECT_EQ(a, values[0]);
        EXPECT_EQ(b, values[1]);
    };
    auto floats = params.GetFloatArray("fa");
    ASSERT_EQ(3u, floats.size());
    EXPECT_EQ(1, floats[0]);
    EXPECT_EQ(2, floats[1]);
    EXPECT_EQ(3, floats[2]);
    checkPair(params.GetIntArray("ia"), 4, 5);
    checkPair(params.GetBoolArray("ba"), 0, 1);
    checkPair(params.GetStringArray("sa"), "a", "b");
    checkPair(params.GetPoint2fArray("pa"), Point2f(1, 2), Point2f(3, 4));
    checkPair(params.GetVector2fArray("va"), Vector2f(5, 6), Vector2f(7, 8));
    checkPair(params.GetPoint3fArray("pb"), Point3f(1, 2, 3), Point3f(4, 5, 6));
    checkPair(params.GetVector3fArray("vb"), Vector3f(3, 2, 1), Vector3f(6, 5, 4));
    checkPair(params.GetNormal3fArray("na"), Normal3f(0, 0, 1), Normal3f(0, 1, 0));
    for (auto *param : dict.GetParameterVector())
        EXPECT_TRUE(param->lookedUp) << param->name;

    auto copy = dict;
    copy.RemoveFloat("f");
    copy.RemoveInt("i");
    copy.RemoveBool("b");
    copy.RemoveString("s");
    copy.RemovePoint2f("p2");
    copy.RemoveVector2f("v2");
    copy.RemovePoint3f("p3");
    copy.RemoveVector3f("v3");
    copy.RemoveNormal3f("n");
    copy.RemoveTexture("t");
    for (auto key : {"f", "i", "b", "s", "p2", "v2", "p3", "v3", "n", "t"}) {
        EXPECT_EQ(nullptr, copy.loc(key));
        EXPECT_NE(nullptr, dict.loc(key));
    }
    EXPECT_EQ(9u, copy.GetParameterVector().size());
    EXPECT_EQ(1.5, dict.GetOneFloat("f", 0));
}

TEST(SceneParameters, ShadowingAndLegacyUpgrade) {
    SceneParameters explicitValues, attributes;
    explicitValues.Add("float", "a").AddFloat(2);
    explicitValues.Add("float", "a").AddFloat(3);
    attributes.Add("float", "a").AddFloat(1);
    attributes.Add("float", "b").AddFloat(10);
    ParsedParameterVector overrides, inherited;
    for (auto &p : explicitValues.values)
        overrides.push_back(&p);
    for (auto &p : attributes.values) {
        p.mayBeUnused = true;
        inherited.push_back(&p);
    }
    ParameterDictionary dict(overrides, inherited, RGBColorSpace::sRGB);
    EXPECT_EQ(3, dict.GetOneFloat("a", 0));
    EXPECT_EQ(10, dict.GetOneFloat("b", 0));
    EXPECT_EQ("    \"float a\" [ 3 ]\n    \"float a\" [ 2 ]\n"
              "    \"float b\" [ 10 ]\n    \"float a\" [ 1 ]\n",
              dict.ToParameterList());
    dict.RemoveFloat("a");
    EXPECT_EQ(2, dict.GetOneFloat("a", 0));
    dict.RemoveFloat("a");
    EXPECT_EQ(1, dict.GetOneFloat("a", 0));

    SceneParameters legacy;
    legacy.Floats("blackbody", "L", {5500, 3});
    legacy.Floats("rgb", "Kd", {.25, .5, .75});
    legacy.Add("texture", "t").AddString("a");
    legacy.Add("texture", "u").AddString("b");
    auto upgraded = legacy.Dict();
    EXPECT_EQ(3, upgraded.UpgradeBlackbody("L"));
    EXPECT_EQ("\"blackbody L\" [ 5500 ]", upgraded.ToParameterDefinition("L"));
    upgraded.RenameParameter("Kd", "reflectance");
    EXPECT_FALSE(bool(upgraded.GetOneRGB("Kd")));
    auto color = upgraded.GetOneRGB("reflectance");
    ASSERT_TRUE(bool(color));
    EXPECT_EQ(RGB(.25, .5, .75), *color);
    std::map<std::string, std::string> names;
    names["a"] = "a2";
    upgraded.RenameUsedTextures(names);
    EXPECT_EQ("a2", upgraded.GetTexture("t"));
    EXPECT_EQ("b", upgraded.GetTexture("u"));
    upgraded.RemoveSpectrum("L");
    upgraded.RemoveSpectrum("reflectance");
    EXPECT_EQ(nullptr, upgraded.loc("L"));
    EXPECT_EQ(nullptr, upgraded.loc("reflectance"));
}

TEST(SceneParameters, SpectrumRepresentationsAndFileLookup) {
    std::string file = TestPath("table.spd");
    ASSERT_FALSE(FileExists(file));
    ASSERT_TRUE(WriteFileContents(file, "400 1\n700 2\n"));
    SceneParameters p;
    p.Floats("rgb", "c", {.25, .5, .75});
    p.Floats("rgb", "palette", {.25, .5, .75, .5, .25, 1});
    p.Floats("blackbody", "bb", {3000});
    p.Add("spectrum", "named").AddString("metal-Cu-eta");
    p.Add("spectrum", "file").AddString(file);
    p.Floats("spectrum", "pl", {400, 1, 500, 2, 600, 3});
    auto dict = p.Dict();
    NamedTextures named;
    TextureParameterDictionary params(&dict, &named);
    auto get = [&](const char *key, SpectrumType type) {
        return params.GetOneSpectrum(key, nullptr, type, {});
    };
    auto fromFile = get("file", SpectrumType::Unbounded);
    EXPECT_TRUE(RemoveFile(file));
    ASSERT_TRUE(bool(fromFile));
    EXPECT_NEAR(1.5, fromFile(550), 1e-6);
    EXPECT_TRUE(get("c", SpectrumType::Albedo).Is<RGBAlbedoSpectrum>());
    EXPECT_TRUE(get("c", SpectrumType::Unbounded).Is<RGBUnboundedSpectrum>());
    EXPECT_TRUE(get("c", SpectrumType::Illuminant).Is<RGBIlluminantSpectrum>());
    EXPECT_TRUE(get("bb", SpectrumType::Illuminant).Is<BlackbodySpectrum>());
    EXPECT_EQ(GetNamedSpectrum("metal-Cu-eta"), get("named", SpectrumType::Unbounded));
    EXPECT_FALSE(bool(get("absent", SpectrumType::Albedo)));
    auto piecewise = get("pl", SpectrumType::Unbounded);
    ASSERT_TRUE(bool(piecewise));
    EXPECT_NEAR(1.5, piecewise(450), 1e-6);
    auto rgb = dict.GetRGBArray("palette");
    ASSERT_EQ(2u, rgb.size());
    EXPECT_EQ(RGB(.25, .5, .75), rgb[0]);
    EXPECT_EQ(RGB(.5, .25, 1), rgb[1]);
    auto spectra = params.GetSpectrumArray("palette", SpectrumType::Albedo, {});
    ASSERT_EQ(2u, spectra.size());
    for (int i = 0; i < 2; ++i) {
        RGBAlbedoSpectrum expected(*RGBColorSpace::sRGB, rgb[i]);
        for (int wavelength : {420, 550, 690})
            EXPECT_EQ(expected(wavelength), spectra[i](wavelength));
    }
}

// Static shapes and instances borrow transforms from the builder's cache.
// Keep that cache alive for every access to the parsed scene, as pbrt does.
struct ParsedTestScene {
    BasicScene scene;
    BasicSceneBuilder builder{&scene};

    explicit ParsedTestScene(const std::string &source) {
        ParseString(&builder, source);
        scene.GetCamera();
        scene.GetSampler();
    }
};

TEST(SceneBuilder, DefaultsAndOptionDirectives) {
    RestoreOptions restore;
    ParsedTestScene parsed(R"(
        Option "seed" 7
        Option "disablepixeljitter" true
        Option "disable-wavelength-jitter" true
        Option "disabletexturefiltering" true
        Option "displacementedgescale" .5
        Option "forcediffuse" true
        Option "rendercoordsys" "world"
        Film "rgb" "integer xresolution" 3 "integer yresolution" 2
        WorldBegin
    )");
    BasicScene &scene = parsed.scene;
    EXPECT_EQ(7, Options->seed);
    EXPECT_TRUE(Options->disablePixelJitter);
    EXPECT_TRUE(Options->disableWavelengthJitter);
    EXPECT_TRUE(Options->disableTextureFiltering);
    EXPECT_EQ(.5, Options->displacementEdgeScale);
    EXPECT_TRUE(Options->forceDiffuse);
    EXPECT_EQ(RenderingCoordinateSystem::World, Options->renderingSpace);
    EXPECT_TRUE(scene.integrator.name == "volpath");
    EXPECT_TRUE(scene.accelerator.name == "bvh");
    EXPECT_TRUE(scene.GetCamera().Is<PerspectiveCamera>());
    EXPECT_TRUE(scene.GetSampler().Is<ZSobolSampler>());
    auto film = scene.GetCamera().GetFilm();
    EXPECT_TRUE(film.Is<RGBFilm>());
    EXPECT_TRUE(film.GetFilter().Is<GaussianFilter>());
    EXPECT_EQ(Point2i(3, 2), film.FullResolution());
    EXPECT_EQ(RGBColorSpace::sRGB, scene.filmColorSpace);
    EXPECT_TRUE(scene.shapes.empty());
}

TEST(SceneBuilder, ReplacementCameraClearsInvalidTransforms) {
    for (const char *invalid : {"Scale 1 0 1", "Rotate 45 0 0 0",
                                "LookAt 0 0 0 1 2 3 2 4 6"}) {
        // Only the last camera is used. A discarded camera's singular
        // transform must not leak into a fresh coordinate system.
        ParsedTestScene parsed(StringPrintf(R"(
            Film "rgb" "integer xresolution" 2 "integer yresolution" 2
            Accelerator "bvh" "string splitmethod" "middle" "integer maxnodeprims" 3
            %s
            Camera "perspective"
            Identity
            LookAt 1 2 3 1 2 4 0 1 0
            Camera "orthographic"
            WorldBegin
        )", invalid));
        auto camera = parsed.scene.GetCamera();
        ASSERT_TRUE(camera.Is<OrthographicCamera>());
        for (Float t : {0, 1}) {
            Transform view = camera.GetCameraTransform().CameraFromWorld(t);
            EXPECT_EQ(Point3f(0, 0, 0), view(Point3f(1, 2, 3)));
            EXPECT_EQ(Point3f(0, 0, 1), view(Point3f(1, 2, 4)));
        }
        const auto &params = parsed.scene.accelerator.parameters;
        EXPECT_EQ("middle", params.GetOneString("splitmethod", ""));
        EXPECT_EQ(3, params.GetOneInt("maxnodeprims", 0));
    }
}

TEST(SceneBuilder, ScopedTransformsAndAttributes) {
    ParsedTestScene parsed(R"(
        Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        WorldBegin
        Translate 1 2 3
        CoordinateSystem "origin"
        AttributeBegin
            Material "conductor"
            MediumInterface "fog" "air"
            ReverseOrientation
            Attribute "shape" "float radius" 2
            Shape "sphere"
            AttributeBegin
                Scale 2 3 4
                NamedMaterial "paint"
                Shape "sphere" "float radius" 5
            AttributeEnd
        AttributeEnd
        Identity
        Shape "disk"
        CoordSysTransform "origin"
        Shape "sphere"
        Transform [1 0 0 0  0 1 0 0  0 0 1 0  2 3 4 1]
        ConcatTransform [2 0 0 0  0 3 0 0  0 0 4 0  0 0 0 1]
        Rotate 90 0 0 1
        Shape "cylinder"
    )");
    BasicScene &scene = parsed.scene;
    ASSERT_EQ(5u, scene.shapes.size());
    const auto &a = scene.shapes[0], &b = scene.shapes[1], &c = scene.shapes[2];
    EXPECT_TRUE(a.reverseOrientation && b.reverseOrientation);
    EXPECT_EQ("fog", a.insideMedium);
    EXPECT_EQ("air", b.outsideMedium);
    EXPECT_GT(a.materialIndex, 0);
    EXPECT_EQ(-1, b.materialIndex);
    EXPECT_EQ("paint", b.materialName);
    EXPECT_EQ(2, a.parameters.GetOneFloat("radius", 0));
    EXPECT_EQ(5, b.parameters.GetOneFloat("radius", 0));
    EXPECT_EQ(Point3f(2, 3, 4), (*a.renderFromObject)(Point3f(1, 1, 1)));
    EXPECT_EQ(Point3f(3, 5, 7), (*b.renderFromObject)(Point3f(1, 1, 1)));
    EXPECT_FALSE(c.reverseOrientation);
    EXPECT_TRUE(c.insideMedium.empty() && c.outsideMedium.empty());
    EXPECT_TRUE(c.renderFromObject->IsIdentity());
    EXPECT_EQ(0, c.materialIndex);
    EXPECT_EQ(-1, c.parameters.GetOneFloat("radius", -1));
    EXPECT_EQ(*a.renderFromObject, *scene.shapes[3].renderFromObject);
    EXPECT_LT(Distance(Point3f(2, 6, 4),
                       (*scene.shapes[4].renderFromObject)(Point3f(1, 0, 0))), 1e-5);
}

TEST(SceneBuilder, AnimatedShapesAndInstanceTransforms) {
    ParsedTestScene parsed(R"(
        Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        TransformTimes 0 2
        WorldBegin
        ActiveTransform EndTime
        Translate 1 0 0
        ActiveTransform All
        Shape "sphere"
        ObjectBegin "obj"
            Shape "disk"
        ObjectEnd
        ObjectInstance "obj"
        ActiveTransform StartTime
        Translate 1 0 0
        ObjectInstance "obj"
    )");
    BasicScene &scene = parsed.scene;
    ASSERT_EQ(1u, scene.animatedShapes.size());
    Point3f origin(0, 0, 0);
    const auto &motion = scene.animatedShapes.front().renderFromObject;
    EXPECT_TRUE(motion.IsAnimated());
    EXPECT_EQ(origin, motion(origin, 0));
    EXPECT_EQ(Point3f(.5, 0, 0), motion(origin, 1));
    EXPECT_EQ(Point3f(1, 0, 0), motion(origin, 2));
    ASSERT_EQ(1u, scene.instanceDefinitions.size());
    auto *def = scene.instanceDefinitions.begin()->second;
    ASSERT_EQ(1u, def->animatedShapes.size());
    EXPECT_TRUE(def->animatedShapes[0].name == "disk");
    ASSERT_EQ(2u, scene.instances.size());
    auto &animated = scene.instances[0];
    auto &fixed = scene.instances[1];
    ASSERT_NE(nullptr, animated.renderFromInstanceAnim);
    ASSERT_NE(nullptr, fixed.renderFromInstance);
    EXPECT_EQ(Point3f(.5, 0, 0), (*animated.renderFromInstanceAnim)(origin, 1));
    EXPECT_EQ(Point3f(1, 0, 0), (*fixed.renderFromInstance)(origin));
}

TEST(SceneBuilder, IncludesAndImportedObjectDefinitions) {
    std::string file = TestPath("main.pbrt"), include = TestPath("include.pbrt"),
                imported = TestPath("import.pbrt"), object = TestPath("object.pbrt");
    for (auto &path : {file, include, imported, object})
        ASSERT_FALSE(FileExists(path));
    ASSERT_TRUE(WriteFileContents(include, "Shape \"disk\"\n"));
    ASSERT_TRUE(WriteFileContents(imported,
                                  "MakeNamedMaterial \"paint\" \"string type\" \"diffuse\"\n"
                                  "NamedMaterial \"paint\"\nShape \"sphere\"\n"));
    ASSERT_TRUE(WriteFileContents(object, "Shape \"disk\"\nShape \"cylinder\"\n"));
    std::string source =
        "Film \"rgb\" \"integer xresolution\" 2 \"integer yresolution\" 2\n"
        "WorldBegin\nTranslate 1 0 0\nInclude \"" + include + "\"\nImport \"" +
        imported + "\"\nObjectBegin \"obj\"\nImport \"" + object +
        "\"\nObjectEnd\nShape \"cylinder\"\n";
    ASSERT_TRUE(WriteFileContents(file, source));
    BasicScene scene;
    BasicSceneBuilder builder(&scene);
    std::string files[] = {file};
    ParseFiles(&builder, files);
    scene.GetCamera();
    scene.GetSampler();
    for (auto &path : {file, include, imported, object})
        EXPECT_TRUE(RemoveFile(path));
    ASSERT_EQ(3u, scene.shapes.size());
    int nIncluded = 0, nImported = 0, nMain = 0;
    for (auto &shape : scene.shapes) {
        EXPECT_EQ(Point3f(1, 0, 0), (*shape.renderFromObject)(Point3f(0, 0, 0)));
        if (shape.name == "disk") {
            ++nIncluded;
            EXPECT_TRUE(shape.materialName.empty());
        } else if (shape.name == "sphere") {
            ++nImported;
            EXPECT_EQ("paint", shape.materialName);
        } else if (shape.name == "cylinder") {
            ++nMain;
            EXPECT_TRUE(shape.materialName.empty());
        }
    }
    EXPECT_EQ(1, nIncluded);
    EXPECT_EQ(1, nImported);
    EXPECT_EQ(1, nMain);
    ASSERT_EQ(1u, scene.instanceDefinitions.size());
    auto *def = scene.instanceDefinitions.begin()->second;
    ASSERT_EQ(2u, def->shapes.size());
    EXPECT_TRUE(def->shapes[0].name == "disk");
    EXPECT_TRUE(def->shapes[1].name == "cylinder");
    std::map<std::string, Material> named;
    std::vector<Material> materials;
    scene.CreateMaterials(scene.CreateTextures(), &named, &materials);
    ASSERT_EQ(1u, named.size());
    EXPECT_TRUE(named["paint"].Is<DiffuseMaterial>());
}

}  // namespace

namespace {
Light CreateTestPortal(const RGBColorSpace *space, const char *spectrum,
                       const char *filename, Allocator alloc) {
    SceneParameters p;
    p.Floats("point3", "portal", {-1, -1, 1, -1, 1, 1, 1, 1, 1, 1, -1, 1});
    p.Floats("float", "scale", {2});
    if (spectrum)
        p.Add("spectrum", "L").AddString(spectrum);
    if (filename)
        p.Add("string", "filename").AddString(filename);
    ParsedParameterVector params;
    for (auto &v : p.values)
        params.push_back(&v);
    CameraTransform camera{AnimatedTransform(Transform())};
    return Light::Create("infinite", ParameterDictionary(params, space), Transform(),
                         camera, nullptr, nullptr, alloc);
}

TEST(Light, FilePortalUsesImageRadiance) {
    const std::string file = TestPath("portal-input.exr");
    Image map(PixelFormat::Float, {1, 1}, {"R", "G", "B"});
    RGB rgb(.25f, .5f, .75f);
    for (int c = 0; c < 3; ++c)
        map.SetChannel({0, 0}, c, rgb[c]);
    ImageMetadata metadata;
    metadata.colorSpace = RGBColorSpace::sRGB;
    ASSERT_TRUE(map.Write(file, metadata));
    pstd::pmr::monotonic_buffer_resource arena;
    auto light = CreateTestPortal(RGBColorSpace::ACES2065_1, nullptr, file.c_str(),
                                  Allocator(&arena));
    EXPECT_TRUE(RemoveFile(file));
    ASSERT_TRUE(light.Is<PortalImageInfiniteLight>());
    EXPECT_EQ(LightType::Infinite, light.Type());
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    Float scale = 2 / SpectrumToPhotometric(&RGBColorSpace::sRGB->illuminant);
    auto radiance = scale * RGBIlluminantSpectrum(*RGBColorSpace::sRGB, rgb).Sample(lambda);
    EXPECT_EQ(radiance, light.Le(Ray(Point3f(), Vector3f(0, 0, 1)), lambda));
    EXPECT_EQ(SampledSpectrum(0), light.Le(Ray(Point3f(), Vector3f(0, 0, -1)), lambda));
    // The only texel is at normal incidence and the aperture has area four.
    auto flux = light.Phi(lambda);
    for (int i = 0; i < NSpectrumSamples; ++i)
        EXPECT_NEAR(4 * radiance[i] / Sqr(Pi), flux[i], 16 * MachineEpsilon * flux[i]);
}

TEST(Light, PortalWithDefaultEmission) {
    for (auto space : {RGBColorSpace::sRGB, RGBColorSpace::ACES2065_1}) {
        pstd::pmr::monotonic_buffer_resource arena;
        Allocator alloc(&arena);
        const char *name = space == RGBColorSpace::sRGB ? "stdillum-D65" : "illum-acesD60";
        Light explicitLight = CreateTestPortal(space, name, nullptr, alloc);
        Light implicitLight = CreateTestPortal(space, nullptr, nullptr, alloc);
        ASSERT_TRUE(implicitLight.Is<PortalImageInfiniteLight>());
        ASSERT_TRUE(explicitLight.Is<PortalImageInfiniteLight>());
        EXPECT_EQ(LightType::Infinite, implicitLight.Type());
        auto lambda = SampledWavelengths::SampleUniform(.5f);
        auto radiance = explicitLight.Le(Ray(Point3f(), Vector3f(0, 0, 1)), lambda);
        EXPECT_GT(radiance[0], 0);
        EXPECT_EQ(radiance, implicitLight.Le(Ray(Point3f(), Vector3f(0, 0, 1)), lambda));
        EXPECT_EQ(explicitLight.Phi(lambda), implicitLight.Phi(lambda));
        LightSampleContext ctx(Point3f(), {}, {});
        for (Point2f u : {Point2f(.25f, .75f), Point2f(.5f, .5f)}) {
            auto a = explicitLight.SampleLi(ctx, u, lambda);
            auto b = implicitLight.SampleLi(ctx, u, lambda);
            ASSERT_TRUE(a.has_value());
            ASSERT_TRUE(b.has_value());
            EXPECT_EQ(a->wi, b->wi);
            EXPECT_GT(a->pdf, 0);
            EXPECT_EQ(a->pdf, b->pdf);
            EXPECT_EQ(a->L, b->L);
        }
    }
}

}  // namespace

TEST(SceneBuilder, BuildTexturesAndMaterials) {
    const std::string path = TestPath("constant.pfm");
    ASSERT_FALSE(FileExists(path));
    Image source(PixelFormat::Float, {4, 4}, {"R", "G", "B"});
    for (int y = 0; y < 4; ++y)
        for (int x = 0; x < 4; ++x)
            source.SetChannels({x, y}, {.25f, .5f, .75f});
    ASSERT_TRUE(source.Write(path));
    const std::string mask = TestPath("mask.pfm");
    ASSERT_FALSE(FileExists(mask));
    Image grayscale(PixelFormat::Float, {2, 2}, {"R", "G", "B"});
    for (Point2i p : Bounds2i({0, 0}, {2, 2}))
        grayscale.SetChannels(p, {.25f, .25f, .25f});
    ASSERT_TRUE(grayscale.Write(mask));
    struct ClearImages {
        ~ClearImages() { ImageTextureBase::ClearCache(); }
    } clearImages;
    ParsedTestScene parsed(StringPrintf(R"(
        Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        WorldBegin
        Texture "checks" "float" "checkerboard" "float tex1" .25 "float tex2" .75
        Texture "img" "spectrum" "imagemap" "string filename" "%s"
        Texture "imgf" "float" "imagemap" "string filename" "%s"
        Texture "mask" "float" "imagemap" "string filename" "%s"
            "float scale" .5 "bool invert" true
        Texture "mixed" "spectrum" "mix" "texture tex1" "img" "rgb tex2" [1 0 0]
            "texture amount" "checks"
        MakeNamedMaterial "red" "string type" "diffuse" "rgb reflectance" [1 0 0]
        MakeNamedMaterial "glass" "string type" "dielectric"
        Material "conductor" "texture roughness" "imgf"
        Material "diffuse" "texture reflectance" "mixed"
        Material "mix" "string materials" ["red" "glass"] "texture amount" "checks"
        Material "interface"
    )", path, path, mask));
    NamedTextures textures = parsed.scene.CreateTextures();
    EXPECT_TRUE(RemoveFile(path));
    EXPECT_TRUE(RemoveFile(mask));
    ASSERT_EQ(3u, textures.floatTextures.size());
    ASSERT_TRUE(textures.floatTextures["checks"].Is<FloatCheckerboardTexture>());
    ASSERT_TRUE(textures.floatTextures["imgf"].Is<FloatImageTexture>());
    EXPECT_NEAR(textures.floatTextures["imgf"].Evaluate({}), .5f, 1e-6);
    // The independent float image may load asynchronously. The same file
    // used for both spectrum and float textures goes through the shared cache.
    ASSERT_TRUE(textures.floatTextures["mask"].Is<FloatImageTexture>());
    EXPECT_NEAR(textures.floatTextures["mask"].Evaluate({}), .875f, 1e-6);
    for (auto *table : {&textures.albedoSpectrumTextures,
                        &textures.unboundedSpectrumTextures,
                        &textures.illuminantSpectrumTextures}) {
        ASSERT_EQ(2u, table->size());
        EXPECT_TRUE((*table)["img"].Is<SpectrumImageTexture>());
        EXPECT_TRUE((*table)["mixed"].Is<SpectrumMixTexture>());
    }
    std::map<std::string, Material> named;
    std::vector<Material> materials;
    parsed.scene.CreateMaterials(textures, &named, &materials);
    ASSERT_EQ(named.size(), 2u);
    EXPECT_TRUE(named["red"].Is<DiffuseMaterial>());
    EXPECT_TRUE(named["glass"].Is<DielectricMaterial>());
    ASSERT_EQ(materials.size(), 5u);
    EXPECT_TRUE(materials[0].Is<DiffuseMaterial>());
    EXPECT_TRUE(materials[1].Is<ConductorMaterial>());
    EXPECT_TRUE(materials[2].Is<DiffuseMaterial>());
    ASSERT_TRUE(materials[3].Is<MixMaterial>());
    auto mix = materials[3].Cast<MixMaterial>();
    EXPECT_EQ(mix->GetMaterial(0), named["red"]);
    EXPECT_EQ(mix->GetMaterial(1), named["glass"]);
    EXPECT_FALSE(materials[4]);
}

TEST(SceneBuilder, SharedLinearNormalMap) {
    const std::string path = TestPath("normalmap.png");
    ASSERT_FALSE(FileExists(path));
    Image source(PixelFormat::U256, {2, 2}, {"R", "G", "B"}, ColorEncoding::Linear);
    source.SetChannels({1, 1}, {1, .5f, 0});
    ASSERT_TRUE(source.Write(path));
    ParsedTestScene parsed(StringPrintf(R"(
        Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        WorldBegin
        Material "diffuse" "string normalmap" "%s"
        MakeNamedMaterial "second" "string type" "diffuse" "string normalmap" "%s"
    )", path, path));
    std::map<std::string, Material> named;
    std::vector<Material> materials;
    parsed.scene.CreateMaterials(parsed.scene.CreateTextures(), &named, &materials);
    EXPECT_TRUE(RemoveFile(path));
    ASSERT_EQ(materials.size(), 2u);
    ASSERT_TRUE(materials[1].Is<DiffuseMaterial>());
    ASSERT_TRUE(named["second"].Is<DiffuseMaterial>());
    const Image *normal = materials[1].GetNormalMap();
    ASSERT_NE(normal, nullptr);
    EXPECT_EQ(normal, named["second"].GetNormalMap());
    ASSERT_EQ(normal->NChannels(), 3);
    EXPECT_EQ(normal->GetChannel({1, 1}, 0), 1);
    EXPECT_NEAR(normal->GetChannel({1, 1}, 1), Float(128) / 255, 1e-6);
    EXPECT_EQ(normal->GetChannel({1, 1}, 2), 0);
}

TEST(SceneBuilder, LightsAndMediumInterfacesReachTheAggregate) {
    ParsedTestScene parsed(R"(
        Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        WorldBegin
        MakeNamedMedium "fog" "string type" "homogeneous"
        LightSource "point" "rgb I" [1 1 1]
        LightSource "infinite"
        AttributeBegin
            MediumInterface "fog" ""
            Translate 0 0 3
            AreaLightSource "diffuse" "rgb L" [1 2 3]
            Shape "sphere"
            Material "interface"
            Translate 3 0 0
            Shape "disk"
        AttributeEnd
        AttributeBegin
            Translate 6 0 3
            AreaLightSource "diffuse" "blackbody L" 5000
            Shape "trianglemesh" "point3 P" [0 0 0 1 0 0 1 1 0 0 1 0]
                "integer indices" [0 1 2 0 2 3] "float alpha" 0
        AttributeEnd
    )");
    BasicScene &scene = parsed.scene;
    auto media = scene.CreateMedia();
    ASSERT_EQ(media.size(), 1u);
    ASSERT_TRUE(media["fog"].Is<HomogeneousMedium>());
    auto textures = scene.CreateTextures();
    struct ShapeLights {
        std::map<int, pstd::vector<Light> *> byShape;
        ~ShapeLights() {
            for (auto &entry : byShape)
                delete entry.second;
        }
    } area;
    auto lights = scene.CreateLights(textures, &area.byShape);
    ASSERT_EQ(lights.size(), 5u);
    ASSERT_EQ(area.byShape.size(), 2u);
    ASSERT_TRUE(area.byShape[0] && area.byShape[2]);
    ASSERT_EQ(area.byShape[0]->size(), 1u);
    ASSERT_EQ(area.byShape[2]->size(), 2u);
    EXPECT_EQ((*area.byShape[0])[0], lights[0]);
    EXPECT_EQ(lights[0].Type(), LightType::Area);
    for (int i = 0; i < 2; ++i) {
        EXPECT_EQ((*area.byShape[2])[i], lights[1 + i]);
        EXPECT_TRUE(lights[1 + i].Is<DiffuseAreaLight>());
        EXPECT_EQ(lights[1 + i].Type(), LightType::DeltaPosition);
    }
    EXPECT_TRUE(lights[3].Is<PointLight>());
    EXPECT_TRUE(lights[4].Is<UniformInfiniteLight>());
    std::map<std::string, Material> named;
    std::vector<Material> materials;
    scene.CreateMaterials(textures, &named, &materials);
    Primitive aggregate = scene.CreateAggregate(textures, area.byShape, media, named,
                                                materials);
    ASSERT_TRUE(bool(aggregate));
    Vector3f w(0, 0, 1);
    auto sphere = aggregate.Intersect(Ray({.5f, 0, 0}, w, .25f), 5);
    ASSERT_TRUE(sphere.has_value());
    EXPECT_NEAR(sphere->tHit, 3 - std::sqrt(Float(.75)), 2e-6);
    EXPECT_EQ(sphere->intr.areaLight, lights[0]);
    EXPECT_TRUE(sphere->intr.material.Is<DiffuseMaterial>());
    EXPECT_EQ(sphere->intr.SpawnRay(w).medium, media["fog"]);
    EXPECT_FALSE(sphere->intr.SpawnRay(-w).medium);
    EXPECT_EQ(sphere->intr.SpawnRay(w).time, .25f);
    auto disk = aggregate.Intersect(Ray({3, 0, 0}, w), 4);
    ASSERT_TRUE(disk.has_value());
    EXPECT_EQ(disk->tHit, 3);
    EXPECT_FALSE(disk->intr.areaLight);
    EXPECT_FALSE(disk->intr.material);
    Ray masked({6.75f, .25f, 0}, w);
    EXPECT_FALSE(aggregate.IntersectP(masked, 4));
    EXPECT_FALSE(aggregate.Intersect(masked, 4));
}

TEST(SceneBuilder, AnimatedInstanceIntersectsAtShutterTime) {
    ParsedTestScene parsed(R"(
        Film "rgb" "integer xresolution" 2 "integer yresolution" 2
        TransformTimes 0 2
        WorldBegin
        MakeNamedMaterial "glass" "string type" "dielectric"
        ObjectBegin "pair"
            NamedMaterial "glass"
            Translate 0 0 4
            Shape "sphere" "float radius" .5
            Translate 3 0 0
            Shape "sphere" "float radius" .5
        ObjectEnd
        ActiveTransform EndTime
        Translate 2 0 0
        ActiveTransform All
        ObjectInstance "pair"
    )");
    BasicScene &scene = parsed.scene;
    auto media = scene.CreateMedia();
    auto textures = scene.CreateTextures();
    std::map<int, pstd::vector<Light> *> area;
    EXPECT_TRUE(scene.CreateLights(textures, &area).empty());
    std::map<std::string, Material> named;
    std::vector<Material> materials;
    scene.CreateMaterials(textures, &named, &materials);
    ASSERT_TRUE(named["glass"].Is<DielectricMaterial>());
    Primitive aggregate = scene.CreateAggregate(textures, area, media, named, materials);
    ASSERT_TRUE(bool(aggregate));
    for (Float time : {0.f, .5f, 1.f, 2.f}) {
        for (Float dx : {0.f, 3.f}) {
            Ray ray({dx + time, 0, 0}, {0, 0, 1}, time);
            auto hit = aggregate.Intersect(ray, 5);
            ASSERT_TRUE(hit.has_value());
            EXPECT_NEAR(hit->tHit, 3.5f, 2e-6);
            EXPECT_EQ(hit->intr.time, time);
            EXPECT_EQ(hit->intr.material, named["glass"]);
            EXPECT_FALSE(aggregate.IntersectP(ray, 3));
            EXPECT_TRUE(aggregate.IntersectP(ray, 4));
        }
        EXPECT_FALSE(aggregate.IntersectP(Ray({time + 1, 0, 0}, {0, 0, 1}, time), 5));
    }
}
