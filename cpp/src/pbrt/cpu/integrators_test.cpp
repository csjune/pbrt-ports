// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <pbrt/cameras.h>
#include <pbrt/cmd/tooltest.h>
#include <pbrt/cpu/aggregates.h>
#include <pbrt/cpu/integrators.h>
#include <pbrt/cpu/render.h>
#include <pbrt/filters.h>
#include <pbrt/lights.h>
#include <pbrt/materials.h>
#include <pbrt/media.h>
#include <pbrt/options.h>
#include <pbrt/parser.h>
#include <pbrt/pbrt.h>
#include <pbrt/samplers.h>
#include <pbrt/scene.h>
#include <pbrt/shapes.h>
#include <pbrt/textures.h>
#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/file.h>
#include <pbrt/util/image.h>
#include <pbrt/util/mesh.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/vecmath.h>
#include <pbrt/wavefront/wavefront.h>

#include <memory>
#include <sys/syscall.h>
#include <unistd.h>

using namespace pbrt;

static std::string inTestDir(const std::string &path) {
    return path;
}

struct TestScene {
    Primitive aggregate;
    std::vector<Light> lights;
    std::string description;
    float expected;
};

struct TestIntegrator {
    Integrator *integrator;
    const Film film;
    std::string description;
    TestScene scene;
};

void PrintTo(const TestIntegrator &tr, ::std::ostream *os) {
    *os << tr.description;
}

void CheckSceneAverage(const std::string &filename, float expected) {
    pstd::optional<ImageAndMetadata> im = Image::Read(filename);
    ASSERT_TRUE((bool)im);
    ASSERT_EQ(im->image.NChannels(), 3);

    float delta = .025;
    float sum = 0;

    Image &image = im->image;
    for (int t = 0; t < image.Resolution()[1]; ++t)
        for (int s = 0; s < image.Resolution()[0]; ++s)
            for (int c = 0; c < 3; ++c)
                sum += image.GetChannel(Point2i(s, t), c);
    int nPixels = image.Resolution().x * image.Resolution().y * 3;
    EXPECT_NEAR(expected, sum / nPixels, delta);
}

static TestScene DiffuseSphere() {
    Allocator alloc;
    static Transform identity;
    // Unit sphere, Kd = 0.5, point light I = 3.1415 at center
    // -> With GI, should have radiance of 1.
    Shape sphere = new Sphere(&identity, &identity, true /* reverse orientation */, 1,
                              -1, 1, 360);

    static ConstantSpectrum cs(0.5);
    SpectrumTexture Kd = alloc.new_object<SpectrumConstantTexture>(&cs);
    // FIXME: here and below, Materials leak...
    Material material = new DiffuseMaterial(Kd, nullptr, nullptr);

    MediumInterface mediumInterface;
    std::vector<Primitive> prims;
    prims.push_back(Primitive(
        new GeometricPrimitive(sphere, material, nullptr, mediumInterface)));
    Primitive bvh(new BVHAggregate(std::move(prims)));

    // We have to do this little dance here to make sure the spectrum is
    // properly normalized (this is usually all handled inside *Light::Create())
    ConstantSpectrum I(1);
    Float scale = Pi / SpectrumToPhotometric(&I);
    std::vector<Light> lights;
    lights.push_back(new PointLight(identity, MediumInterface(), &I, scale));

    return {bvh, lights, "Sphere, 1 light, Kd = 0.5", 1.0};
}

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(SPPM, PhotonBounceDimensions) {
    // CPU v4 (explicit left-to-right order): the first bounce draws the
    // component selector before the direction pair. Depth one has only direct
    // lighting; depth three observes which visible points receive returning photons.
    const TestScene scene = DiffuseSphere();
    const Point2i res(2, 2);
    BoxFilter filter(Vector2f(.5, .5));
    const std::string path = inTestDir("sppm-stream.exr");
    FilmBaseParameters fp(res, Bounds2i(Point2i(0, 0), res), &filter, 1.,
                          PixelSensor::CreateDefault(), path);
    RGBFilm film(fp, RGBColorSpace::sRGB);
    Transform identity;
    AnimatedTransform t(identity, 0, identity, 1);
    CameraBaseParameters cbp(CameraTransform(t), &film, nullptr, {}, nullptr);
    PerspectiveCamera camera(cbp, 45, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0., 10.);
    IndependentSampler sampler(4);
    const float reference[] = {.82760310f, .86336732f, .77829450f, .86583704f};
    for (int depth : {1, 3}) {
        SPPMIntegrator integrator(&camera, &sampler, scene.aggregate, scene.lights,
                                  256, depth, .8, 0, RGBColorSpace::sRGB);
        integrator.Render();
        auto im = Image::Read(path);
        EXPECT_EQ(0, remove(path.c_str()));
        for (int y = 0; y < 2; ++y)
            for (int x = 0; x < 2; ++x)
                EXPECT_NEAR(depth == 1 ? .47400096f : reference[2 * y + x],
                            im.image.GetChannel({x, y}, 1), 2e-5f) << depth << ": " << x << "," << y;
    }
}
#endif  // !PBRT_FLOAT_AS_DOUBLE

std::vector<TestScene> GetScenes() {
    std::vector<TestScene> scenes;
    Allocator alloc;
    static Transform identity;
    scenes.push_back(DiffuseSphere());
    {
        // Unit sphere, Kd = 0.5, 4 point lights I = 3.1415/4 at center
        // -> With GI, should have radiance of 1.
        Shape sphere = new Sphere(&identity, &identity, true /* reverse orientation */, 1,
                                  -1, 1, 360);

        static ConstantSpectrum cs(0.5);
        SpectrumTexture Kd = alloc.new_object<SpectrumConstantTexture>(&cs);
        const Material material = new DiffuseMaterial(Kd, nullptr, nullptr);

        MediumInterface mediumInterface;
        std::vector<Primitive> prims;
        prims.push_back(Primitive(
            new GeometricPrimitive(sphere, material, nullptr, mediumInterface)));
        Primitive bvh(new BVHAggregate(std::move(prims)));

        // We have to do this little dance here to make sure the spectrum is
        // properly normalized (this is usually all handled inside *Light::Create())
        ConstantSpectrum I(1);
        Float scale = Pi / (4 * SpectrumToPhotometric(&I));
        std::vector<Light> lights;
        lights.push_back(new PointLight(identity, MediumInterface(), &I, scale));
        lights.push_back(new PointLight(identity, MediumInterface(), &I, scale));
        lights.push_back(new PointLight(identity, MediumInterface(), &I, scale));
        lights.push_back(new PointLight(identity, MediumInterface(), &I, scale));

        scenes.push_back({bvh, lights, "Sphere, 1 light, Kd = 0.5", 1.0});
    }

    {
        // Unit sphere, Kd = 0.5, Le = 0.5
        // -> With GI, should have radiance of 1.
        Shape sphere = new Sphere(&identity, &identity, true /* reverse orientation */, 1,
                                  -1, 1, 360);

        static ConstantSpectrum cs(0.5);
        SpectrumTexture Kd = alloc.new_object<SpectrumConstantTexture>(&cs);
        const Material material = new DiffuseMaterial(Kd, nullptr, nullptr);

        // We have to do this little dance here to make sure the spectrum is
        // properly normalized (this is usually all handled inside *Light::Create())
        ConstantSpectrum Le(1);
        Float scale = 0.5 / SpectrumToPhotometric(&Le);
        Light areaLight = new DiffuseAreaLight(identity, MediumInterface(), &Le, scale,
                                               sphere, nullptr, Image(), nullptr, false);

        std::vector<Light> lights;
        lights.push_back(areaLight);

        MediumInterface mediumInterface;
        std::vector<Primitive> prims;
        prims.push_back(Primitive(
            new GeometricPrimitive(sphere, material, lights.back(), mediumInterface)));
        Primitive bvh(new BVHAggregate(std::move(prims)));

        scenes.push_back({bvh, lights, "Sphere, Kd = 0.5, Le = 0.5", 1.0});
    }

#if 0
    {
        // Unit sphere, Kd = 0.25, Kr = .5, point light I = 7.4 at center
        // -> With GI, should have radiance of ~1.
        Shape sphere = new Sphere(
            &identity, &identity, true /* reverse orientation */, 1, -1, 1, 360);

        static ConstantSpectrum cs5(0.5), cs25(0.25);
        SpectrumTexture Kd =
            alloc.new_object<SpectrumConstantTexture>(&cs25);
        SpectrumTexture Kr =
            alloc.new_object<SpectrumConstantTexture>(&cs5);
        SpectrumTexture black =
            alloc.new_object<SpectrumConstantTexture>(Spectra::Zero());
        SpectrumTexture white =
            alloc.new_object<SpectrumConstantTexture>(Spectra::One());
        FloatTexture zero =
            alloc.new_object<FloatConstantTexture>(0.);
        FloatTexture one =
            alloc.new_object<FloatConstantTexture>(1.);
        const Material material = new UberMaterial(
            Kd, black, Kr, black, zero, zero, one, nullptr, false, nullptr);

        MediumInterface mediumInterface;
        std::vector<Primitive> prims;
        prims.push_back(Primitive(new GeometricPrimitive(
            sphere, material, nullptr, mediumInterface)));
        Primitive bvh(new BVHAggregate(std::move(prims)));

        static ConstantSpectrum I(3. * Pi);
        std::vector<Light> lights;
        lights.push_back(std::make_unique<PointLight>(identity,
                                                      nullptr, &I, Allocator()));

        scenes.push_back({bvh, lights, "Sphere, 1 light, Kd = 0.25 Kr = 0.5", 1.0});
    }
#endif

#if 0
  {
    // Unit sphere, Kd = 0.25, Kr = .5, Le .587
    // -> With GI, should have radiance of ~1.
    Shape sphere = new Sphere(
        &identity, &identity, true /* reverse orientation */, 1, -1, 1, 360);

    static ConstantSpectrum cs5(0.5), cs25(0.25);
    SpectrumTexture Kd =
        alloc.new_object<SpectrumConstantTexture>(&cs25);
    SpectrumTexture Kr =
        alloc.new_object<SpectrumConstantTexture>(&cs5);
    SpectrumTexture black =
        alloc.new_object<SpectrumConstantTexture>(Spectra::Zero());
    SpectrumTexture white =
        alloc.new_object<SpectrumConstantTexture>(Spectra::One());
    FloatTexture zero =
        alloc.new_object<FloatConstantTexture>(0.);
    FloatTexture one =
        alloc.new_object<FloatConstantTexture>(1.);
    std::shared_ptr<Material> material = std::make_shared<UberMaterial>(
        Kd, black, Kr, black, zero, zero, zero, white, one, nullptr, false, nullptr);

    static ConstantSpectrum Le(0.587);
    std::shared_ptr<AreaLight> areaLight = std::make_shared<DiffuseAreaLight>(
        identity, nullptr, &Le, 8, sphere, nullptr, true, false,
        std::make_shared<ParameterDictionary>(std::initializer_list<const NamedValues *>{}, nullptr));

    MediumInterface mediumInterface;
    std::vector<std::shared_ptr<Primitive>> prims;
    prims.push_back(Primitive(new GeometricPrimitive(
        sphere, material, areaLight, mediumInterface)));
    Primitive bvh(new BVHAggregate(std::move(prims)));

    std::vector<std::shared_ptr<Light>> lights;
    lights.push_back(std::move(areaLight));

    scenes.push_back({bvh, lights, "Sphere, Kd = 0.25 Kr = 0.5, Le = 0.587", 1.0});
  }
#endif

    return scenes;
}

std::vector<std::pair<Sampler, std::string>> GetSamplers(const Point2i &resolution) {
    static std::vector<std::pair<Sampler, std::string>> samplers;
    if (!samplers.empty())
        return samplers;

    int sqrtSpp = 16;
    if (NSpectrumSamples < 4)
        sqrtSpp *= 2;
    int spp = sqrtSpp * sqrtSpp;

    samplers.push_back(std::make_pair(new HaltonSampler(spp, resolution), "Halton"));
    samplers.push_back(
        std::make_pair(new PaddedSobolSampler(spp, RandomizeStrategy::PermuteDigits),
                       "Padded Sobolspp"));
    samplers.push_back(std::make_pair(
        new ZSobolSampler(spp, Point2i(16, 16), RandomizeStrategy::PermuteDigits),
        "Z Sobol"));
    samplers.push_back(
        std::make_pair(new SobolSampler(spp, resolution, RandomizeStrategy::None),
                       "Sobol Not Randomized"));
    samplers.push_back(std::make_pair(
        new SobolSampler(spp, resolution, RandomizeStrategy::PermuteDigits),
        "Sobol XOR Scramble"));
    samplers.push_back(
        std::make_pair(new SobolSampler(spp, resolution, RandomizeStrategy::Owen),
                       "Sobol Owen Scramble"));
    samplers.push_back(std::make_pair(new IndependentSampler(spp), "Independent"));
    samplers.push_back(
        std::make_pair(new StratifiedSampler(sqrtSpp,sqrtSpp, true), "Stratified"));
    samplers.push_back(std::make_pair(new PMJ02BNSampler(spp), "PMJ02bn"));

    return samplers;
}

std::vector<TestIntegrator> GetIntegrators() {
    std::vector<TestIntegrator> integrators;

    Point2i resolution(10, 10);
    static Transform id;
    AnimatedTransform identity(id, 0, id, 1);
    for (const auto &scene : GetScenes()) {
        // Path tracing integrators
        for (auto &sampler : GetSamplers(resolution)) {
            Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
            FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), filter,
                                  1., PixelSensor::CreateDefault(),
                                  inTestDir("test.exr"));
            RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
            CameraBaseParameters cbp(CameraTransform(identity), film, nullptr, {},
                                     nullptr);
            PerspectiveCamera *camera = new PerspectiveCamera(
                cbp, 45, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0., 10.);

            const Film filmp = camera->GetFilm();
            Integrator *integrator = new PathIntegrator(8, camera, sampler.first,
                                                        scene.aggregate, scene.lights);
            integrators.push_back({integrator, filmp,
                                   "Path, depth 8, Perspective, " + sampler.second +
                                       ", " + scene.description,
                                   scene});
        }

        for (auto &sampler : GetSamplers(resolution)) {
            Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
            FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), filter,
                                  1., PixelSensor::CreateDefault(),
                                  inTestDir("test.exr"));
            RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
            CameraBaseParameters cbp(CameraTransform(identity), film, nullptr, {},
                                     nullptr);
            OrthographicCamera *camera = new OrthographicCamera(
                cbp, Bounds2f(Point2f(-.1, -.1), Point2f(.1, .1)), 0., 10.);
            const Film filmp = camera->GetFilm();

            Integrator *integrator = new PathIntegrator(8, camera, sampler.first,
                                                        scene.aggregate, scene.lights);
            integrators.push_back(
                {integrator, filmp,
                 "Path, depth 8, Ortho, " + sampler.second + ", " + scene.description,
                 scene});
        }

        // Volume path tracing integrators
        for (auto &sampler : GetSamplers(resolution)) {
            Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
            FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), filter,
                                  1., PixelSensor::CreateDefault(),
                                  inTestDir("test.exr"));
            RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
            CameraBaseParameters cbp(CameraTransform(identity), film, nullptr, {},
                                     nullptr);
            PerspectiveCamera *camera = new PerspectiveCamera(
                cbp, 45, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0., 10.);
            const Film filmp = camera->GetFilm();

            Integrator *integrator = new VolPathIntegrator(8, camera, sampler.first,
                                                           scene.aggregate, scene.lights);
            integrators.push_back({integrator, filmp,
                                   "VolPath, depth 8, Perspective, " + sampler.second +
                                       ", " + scene.description,
                                   scene});
        }
        for (auto &sampler : GetSamplers(resolution)) {
            Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
            FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), filter,
                                  1., PixelSensor::CreateDefault(),
                                  inTestDir("test.exr"));
            RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
            CameraBaseParameters cbp(CameraTransform(identity), film, nullptr, {},
                                     nullptr);
            OrthographicCamera *camera = new OrthographicCamera(
                cbp, Bounds2f(Point2f(-.1, -.1), Point2f(.1, .1)), 0., 10.);
            const Film filmp = camera->GetFilm();

            Integrator *integrator = new VolPathIntegrator(8, camera, sampler.first,
                                                           scene.aggregate, scene.lights);
            integrators.push_back(
                {integrator, filmp,
                 "VolPath, depth 8, Ortho, " + sampler.second + ", " + scene.description,
                 scene});
        }

        // Simple path (perspective only, still sample light and BSDFs). Yolo
        for (auto &sampler : GetSamplers(resolution)) {
            Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
            FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), filter,
                                  1., PixelSensor::CreateDefault(),
                                  inTestDir("test.exr"));
            RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
            CameraBaseParameters cbp(CameraTransform(identity), film, nullptr, {},
                                     nullptr);
            PerspectiveCamera *camera = new PerspectiveCamera(
                cbp, 45, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0., 10.);

            const Film filmp = camera->GetFilm();
            Integrator *integrator = new SimplePathIntegrator(
                8, true, true, camera, sampler.first, scene.aggregate, scene.lights);
            integrators.push_back({integrator, filmp,
                                   "SimplePath, depth 8, Perspective, " + sampler.second +
                                       ", " + scene.description,
                                   scene});
        }

        // BDPT
        for (auto &sampler : GetSamplers(resolution)) {
            Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
            FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), filter,
                                  1., PixelSensor::CreateDefault(),
                                  inTestDir("test.exr"));
            RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
            CameraBaseParameters cbp(CameraTransform(identity), film, nullptr, {},
                                     nullptr);
            PerspectiveCamera *camera = new PerspectiveCamera(
                cbp, 45, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0., 10.);
            const Film filmp = camera->GetFilm();

            Integrator *integrator =
                new BDPTIntegrator(camera, sampler.first, scene.aggregate, scene.lights,
                                   6, false, false, false);
            integrators.push_back({integrator, filmp,
                                   "BDPT, depth 8, Perspective, " + sampler.second +
                                       ", " + scene.description,
                                   scene});
        }

        // MLT
        {
            Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
            FilmBaseParameters fp(resolution, Bounds2i(Point2i(0, 0), resolution), filter,
                                  1., PixelSensor::CreateDefault(),
                                  inTestDir("test.exr"));
            RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
            CameraBaseParameters cbp(CameraTransform(identity), film, nullptr, {},
                                     nullptr);
            PerspectiveCamera *camera = new PerspectiveCamera(
                cbp, 45, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0., 10.);
            const Film filmp = camera->GetFilm();

            Integrator *integrator =
                new MLTIntegrator(camera, scene.aggregate, scene.lights, 8 /* depth */,
                                  100000 /* n bootstrap */, 1000 /* nchains */,
                                  1024 /* mutations per pixel */, 0.01 /* sigma */,
                                  0.3 /* large step prob */, false /* regularize */);
            integrators.push_back({integrator, filmp,
                                   "MLT, depth 8, Perspective, " + scene.description,
                                   scene});
        }
    }

    return integrators;
}

struct RenderTest : public testing::TestWithParam<TestIntegrator> {};

TEST_P(RenderTest, RadianceMatches) {
    const TestIntegrator &tr = GetParam();
    tr.integrator->Render();
    CheckSceneAverage(inTestDir("test.exr"), tr.scene.expected);
    // The SpatialLightSampler class keeps a per-thread cache that
    // must be cleared out between test runs. In turn, this means that we
    // must delete the Integrator here in order to make sure that its
    // destructor runs. (This is ugly and should be fixed in a better way.)
    delete tr.integrator;

    EXPECT_EQ(0, remove(inTestDir("test.exr").c_str()));
}

INSTANTIATE_TEST_CASE_P(AnalyticTestScenes, RenderTest,
                        testing::ValuesIn(GetIntegrators()));

namespace {

Float RenderAndAverage(Integrator *integrator, const std::string &filename) {
    integrator->Render();
    pstd::optional<ImageAndMetadata> im = Image::Read(filename);
    EXPECT_TRUE((bool)im);
    EXPECT_EQ(0, remove(filename.c_str()));
    delete integrator;
    if (!im)
        return 0;
    const Image &image = im->image;
    double sum = 0;
    int n = image.Resolution().x * image.Resolution().y * 3;
    for (int y = 0; y < image.Resolution().y; ++y)
        for (int x = 0; x < image.Resolution().x; ++x)
            for (int c = 0; c < 3; ++c)
                sum += image.GetChannel(Point2i(x, y), c);
    return Float(sum / n);
}

PerspectiveCamera *MakeTestCamera(const CameraTransform &camTransform,
                                  const std::string &filename, Point2i res, Float fov) {
    Filter filter = new BoxFilter(Vector2f(0.5, 0.5));
    FilmBaseParameters fp(res, Bounds2i(Point2i(0, 0), res), filter, 1.,
                          PixelSensor::CreateDefault(), filename);
    RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
    CameraBaseParameters cbp(camTransform, film, nullptr, {}, nullptr);
    return new PerspectiveCamera(cbp, fov, Bounds2f(Point2f(-1, -1), Point2f(1, 1)), 0.,
                                 10.);
}

}  // namespace

#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(PerspectiveCamera, ObliquePrimaryDirection) {
    // A recorded v4 CPU raster sample. Its first normalization changes the
    // bit pattern of the direction used to seed a layered material.
    Point2i res(24, 16);
    BoxFilter filter;
    FilmBaseParameters fp(res, Bounds2i(Point2i(0, 0), res), &filter, 1,
                          PixelSensor::CreateDefault(), "test.exr");
    RGBFilm film(fp, RGBColorSpace::sRGB);
    CameraTransform ct(AnimatedTransform(Transform(), 0, Transform(), 1));
    CameraBaseParameters base(ct, &film, nullptr, {}, nullptr);
    PerspectiveCamera camera(base, 36, Bounds2f(Point2f(-1.5f, -1), Point2f(1.5f, 1)),
                             0, 10);
    CameraSample sample{};
    sample.pFilm = Point2f(16.2428112f, 0.0662857294f);
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(.5f);
    auto primary = camera.GenerateRay(sample, lambda);
    auto ray = camera.GenerateRayDifferential(sample, lambda);
    ASSERT_TRUE(bool(primary) && bool(ray));
    EXPECT_EQ(Vector3f(0.161854267f, 0.302654386f, 0.939256847f), ray->ray.d);
    EXPECT_EQ(primary->ray.d, ray->ray.d);
}
#endif

// Regression test for mmp/pbrt-v4#385: BDPT and LightPath must apply Veach's
// adjoint shading-normal correction so they match PathIntegrator on both
// 1-bounce (t == 1) and 2-bounce (RandomWalk + s >= 2, t >= 2) tilted normals.
TEST(ShadingNormalAdjoint, BDPTAndLightPathMatchPath) {
    Allocator alloc;
    Point2i res(16, 16);
    int spp = 256;

    static ConstantSpectrum refl(0.8f);
    SpectrumTexture kd = alloc.new_object<SpectrumConstantTexture>(&refl);
    Material diffuseMat = new DiffuseMaterial(kd, nullptr, nullptr);

    // 1. Grazing tilted-normal floor (tests t == 1 camera connection)
    {
        Transform worldFromCam =
            Inverse(LookAt(Point3f(0, 0.5f, -3.f), Point3f(0, 0, 0), Vector3f(0, 1, 0)));
        CameraTransform camTransform(AnimatedTransform(worldFromCam, 0, worldFromCam, 1));
        Transform renderFromWorld = camTransform.RenderFromWorld();

        Normal3f ns = Normalize(Normal3f(0, 0.5f, -0.8660254f));
        TriangleMesh *floorMesh = new TriangleMesh(
            renderFromWorld, false, {0, 1, 2, 0, 2, 3},
            {Point3f(-4, 0, -4), Point3f(-4, 0, 4), Point3f(4, 0, 4), Point3f(4, 0, -4)},
            {}, {ns, ns, ns, ns}, {}, {}, alloc);
        pstd::vector<Shape> floorTris = Triangle::CreateTriangles(floorMesh, alloc);
        std::vector<Primitive> prims;
        for (Shape s : floorTris)
            prims.push_back(Primitive(
                new GeometricPrimitive(s, diffuseMat, nullptr, MediumInterface())));
        Primitive bvh(new BVHAggregate(std::move(prims)));

        static ConstantSpectrum I(1.f);
        Float scale = 40.f / SpectrumToPhotometric(&I);
        std::vector<Light> lights;
        lights.push_back(new PointLight(
            renderFromWorld * Translate(Vector3f(0, 4.f, 0.5f)), MediumInterface(), &I,
            scale));

        std::string fn = inTestDir("shading_normal_1b.exr");
        Camera camPath = MakeTestCamera(camTransform, fn, res, 35.f);
        Float pathAvg = RenderAndAverage(
            new PathIntegrator(2, camPath, new IndependentSampler(spp), bvh, lights), fn);

        Camera camBdpt = MakeTestCamera(camTransform, fn, res, 35.f);
        Float bdptAvg = RenderAndAverage(
            new BDPTIntegrator(camBdpt, new IndependentSampler(spp), bvh, lights, 2,
                               false, false, false),
            fn);

        Camera camLp = MakeTestCamera(camTransform, fn, res, 35.f);
        Float lpAvg = RenderAndAverage(
            new LightPathIntegrator(2, camLp, new IndependentSampler(spp), bvh, lights),
            fn);

        ASSERT_GT(pathAvg, 0.01f);
        EXPECT_NEAR(bdptAvg / pathAvg, 1.f, 0.03f)
            << "1-bounce tilted floor: path=" << pathAvg << " bdpt=" << bdptAvg;
        EXPECT_NEAR(lpAvg / pathAvg, 1.f, 0.05f)
            << "1-bounce tilted floor: path=" << pathAvg << " lightpath=" << lpAvg;
    }

    // 2. Pure 2-bounce indirect lighting via tilted-normal wall onto flat floor
    //    (tests RandomWalk Importance bounce and ConnectBDPT s >= 2, t >= 2)
    {
        Transform worldFromCam = Inverse(
            LookAt(Point3f(0, 1.6f, -2.2f), Point3f(0, 0, -0.8f), Vector3f(0, 1, 0)));
        CameraTransform camTransform(AnimatedTransform(worldFromCam, 0, worldFromCam, 1));
        Transform renderFromWorld = camTransform.RenderFromWorld();

        std::vector<Primitive> prims;
        std::vector<Light> lights;

        // Flat diffuse floor behind the one-sided area light (z < 0 -> zero direct light)
        TriangleMesh *floorMesh = new TriangleMesh(
            renderFromWorld, false, {0, 1, 2, 0, 2, 3},
            {Point3f(-1.5f, 0, -1.5f), Point3f(-1.5f, 0, -0.05f),
             Point3f(1.5f, 0, -0.05f), Point3f(1.5f, 0, -1.5f)},
            {}, {}, {}, {}, alloc);
        for (Shape s : Triangle::CreateTriangles(floorMesh, alloc))
            prims.push_back(Primitive(
                new GeometricPrimitive(s, diffuseMat, nullptr, MediumInterface())));

        // Tilted-normal reflector wall at z = 1 (ng = (0, 0, -1), ns tilted 40 deg +x)
        Normal3f wallNs = Normalize(Normal3f(0.642788f, 0, -0.766044f));
        TriangleMesh *wallMesh = new TriangleMesh(
            renderFromWorld, false, {0, 1, 2, 0, 2, 3},
            {Point3f(-1.5f, 0, 1), Point3f(-1.5f, 2.5f, 1), Point3f(2.5f, 2.5f, 1),
             Point3f(2.5f, 0, 1)},
            {}, {wallNs, wallNs, wallNs, wallNs}, {}, {}, alloc);
        for (Shape s : Triangle::CreateTriangles(wallMesh, alloc))
            prims.push_back(Primitive(
                new GeometricPrimitive(s, diffuseMat, nullptr, MediumInterface())));

        // One-sided diffuse area light at z = 0 emitting strictly into +z (toward wall)
        static ConstantSpectrum black(0.f);
        SpectrumTexture kdBlack = alloc.new_object<SpectrumConstantTexture>(&black);
        Material blackMat = new DiffuseMaterial(kdBlack, nullptr, nullptr);
        TriangleMesh *lightMesh = new TriangleMesh(
            renderFromWorld, false, {0, 1, 2, 0, 2, 3},
            {Point3f(0.5f, 0.5f, 0), Point3f(2.f, 0.5f, 0), Point3f(2.f, 2.f, 0),
             Point3f(0.5f, 2.f, 0)},
            {}, {}, {}, {}, alloc);
        static ConstantSpectrum Le(1.f);
        Float lScale = 20.f / SpectrumToPhotometric(&Le);
        for (Shape s : Triangle::CreateTriangles(lightMesh, alloc)) {
            Light areaLight = new DiffuseAreaLight(renderFromWorld, MediumInterface(),
                                                   &Le, lScale, s, nullptr, Image(),
                                                   nullptr, false);
            lights.push_back(areaLight);
            prims.push_back(Primitive(
                new GeometricPrimitive(s, blackMat, areaLight, MediumInterface())));
        }

        Primitive bvh(new BVHAggregate(std::move(prims)));

        std::string fn = inTestDir("shading_normal_2b.exr");
        Camera camPath = MakeTestCamera(camTransform, fn, res, 35.f);
        Float pathAvg = RenderAndAverage(
            new PathIntegrator(2, camPath, new IndependentSampler(spp), bvh, lights), fn);

        Camera camBdpt = MakeTestCamera(camTransform, fn, res, 35.f);
        Float bdptAvg = RenderAndAverage(
            new BDPTIntegrator(camBdpt, new IndependentSampler(spp), bvh, lights, 2,
                               false, false, false),
            fn);

        Camera camLp = MakeTestCamera(camTransform, fn, res, 35.f);
        Float lpAvg = RenderAndAverage(
            new LightPathIntegrator(2, camLp, new IndependentSampler(spp), bvh, lights),
            fn);

        ASSERT_GT(pathAvg, 0.01f);
        EXPECT_NEAR(bdptAvg / pathAvg, 1.f, 0.04f)
            << "2-bounce tilted wall: path=" << pathAvg << " bdpt=" << bdptAvg;
        EXPECT_NEAR(lpAvg / pathAvg, 1.f, 0.06f)
            << "2-bounce tilted wall: path=" << pathAvg << " lightpath=" << lpAvg;
    }
}

namespace {

Image RenderTestScene(const std::string &sceneTemplate, const std::string &filename,
                      bool wavefront, bool forceNonTiled = false) {
    std::string text = sceneTemplate;
    std::string key = "$OUT$";
    size_t pos = text.find(key);
    while (pos != std::string::npos) {
        text.replace(pos, key.size(), filename);
        pos = text.find(key, pos + filename.size());
    }
    BasicScene scene;
    BasicSceneBuilder builder(&scene);
    ParseString(&builder, text);
    if (wavefront)
        RenderWavefront(scene, forceNonTiled);
    else
        RenderCPU(scene);
    pstd::optional<ImageAndMetadata> im = Image::Read(filename);
    EXPECT_TRUE((bool)im);
    EXPECT_EQ(0, remove(filename.c_str()));
    if (!im)
        return Image();
    const Image &img = im->image;
    for (int y = 0; y < img.Resolution().y; ++y)
        for (int x = 0; x < img.Resolution().x; ++x)
            for (int c = 0; c < img.NChannels(); ++c) {
                float v = img.GetChannel(Point2i(x, y), c);
                EXPECT_FALSE(IsNaN(v)) << "NaN at (" << x << "," << y << ") ch " << c;
                EXPECT_FALSE(IsInf(v)) << "Inf at (" << x << "," << y << ") ch " << c;
            }
    return img;
}

Float AvgAll(const Image &img) {
    double sum = 0;
    int n = img.Resolution().x * img.Resolution().y * 3;
    for (int y = 0; y < img.Resolution().y; ++y)
        for (int x = 0; x < img.Resolution().x; ++x)
            for (int c = 0; c < 3; ++c)
                sum += img.GetChannel(Point2i(x, y), c);
    return n > 0 ? Float(sum / n) : Float(0);
}

Float CenterAvgG(const Image &img, int r = 2) {
    double sum = 0;
    int n = 0;
    int cx = img.Resolution().x / 2, cy = img.Resolution().y / 2;
    for (int y = cy - r; y < cy + r; ++y)
        for (int x = cx - r; x < cx + r; ++x) {
            sum += img.GetChannel(Point2i(x, y), 1);
            ++n;
        }
    return n > 0 ? Float(sum / n) : Float(0);
}

}  // namespace

namespace {

// A convex sphere under a constant environment receives the same incident
// radiance over its entire upper hemisphere. The central 4x4 pixels lie
// within the silhouette. The corners sample the environment directly.
const char *diffuseSphereMaterial =
    R"(Material "diffuse" "spectrum reflectance" [300 .5 800 .5])";

Image RenderFurnace(const char *integrator, const char *material,
                    bool wavefront = false, bool centerOnly = false) {
    std::string scene = R"(
        LookAt 0 0 -3  0 0 0  0 1 0
        Camera "perspective" "float fov" 90
        Sampler "independent" "integer pixelsamples" )";
    scene += centerOnly ? "16384" : "512";
    scene += R"(
        Film "rgb" "integer xresolution" 16 "integer yresolution" 16
             "string filename" "$OUT$" "bool savefp16" false "string sensor" "cie1931")";
    if (centerOnly)
        scene += R"( "integer pixelbounds" [7 9 7 9])";
    scene += R"(
        PixelFilter "box"
        Integrator )";
    scene += integrator;
    scene += R"(
        WorldBegin
        LightSource "infinite" "spectrum L" [300 1 800 1]
    )";
    scene += material;
    scene += R"(
        Shape "sphere" "float radius" 1
    )";
    return RenderTestScene(scene, inTestDir("sphere-furnace.exr"), wavefront);
}

TEST(Integrator, DiffuseFurnace) {
    for (const char *integrator : {
             R"("randomwalk")", R"("simplepath")",
             R"("simplepath" "bool samplelights" false)",
             R"("simplepath" "bool samplebsdf" false)",
             R"("simplepath" "bool samplelights" false "bool samplebsdf" false)",
             R"("path" "integer maxdepth" 5)", R"("path" "string lightsampler" "uniform")",
             R"("volpath")", R"("volpath" "bool regularize" true)",
             R"("bdpt")", R"("bdpt" "integer maxdepth" 2)"}) {
        Image image = RenderFurnace(integrator, diffuseSphereMaterial);
        ASSERT_EQ(Point2i(16, 16), image.Resolution());
        Float sky = image.GetChannel({0, 0}, 1);
        ASSERT_GT(sky, 0);
        EXPECT_NEAR(.5, CenterAvgG(image) / sky, .04) << integrator;
    }
}

TEST(Integrator, LightPathDirectEnvironmentAndReflectedRadiance) {
    Image reference = RenderFurnace(R"("path")", diffuseSphereMaterial);
    Image image = RenderFurnace(R"("lightpath")", diffuseSphereMaterial);
    ASSERT_GT(CenterAvgG(reference), 0);
    EXPECT_NEAR(1, CenterAvgG(image) / CenterAvgG(reference), .1);
    for (int y : {0, 15})
        for (int x : {0, 15}) {
            EXPECT_GT(reference.GetChannel({x, y}, 1), 0);
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(reference.GetChannel({x, y}, c), image.GetChannel({x, y}, c));
        }
}

TEST(Integrator, UnoccludedAmbientOcclusion) {
    Image image = RenderFurnace(R"("ambientocclusion")", R"(Material "diffuse")");
    EXPECT_NEAR(1, CenterAvgG(image), .05);
    EXPECT_EQ(0, image.GetChannel({0, 0}, 1));
}

TEST(Integrator, ScatteringFurnace) {
    // A nonabsorbing volume in an isotropic light field preserves radiance.
    const char *homogeneous = R"(
        MakeNamedMedium "m" "string type" "homogeneous"
            "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 2 800 2]
        MediumInterface "m" "" Material "interface")";
    const char *cloud = R"(
        MakeNamedMedium "m" "string type" "cloud"
            "point3 p0" [-1 -1 -1] "point3 p1" [1 1 1] "float g" .5
            "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 2 800 2]
        MediumInterface "m" "" Material "interface")";
    const char *grid = R"(
        MakeNamedMedium "m" "string type" "uniformgrid"
            "float density" [.2 1 .5 .8] "integer nx" 2 "integer ny" 2 "integer nz" 1
            "point3 p0" [-1 -1 -1] "point3 p1" [1 1 1] "float g" -.3
            "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 2 800 2]
        MediumInterface "m" "" Material "interface")";
    for (bool simple : {false, true}) {
        const char *integrator = simple ? R"("simplevolpath" "integer maxdepth" 100)"
                                        : R"("volpath" "integer maxdepth" 100)";
        Image reference = RenderFurnace(integrator, R"(Material "interface")");
        ASSERT_GT(CenterAvgG(reference), 0);
        for (const char *medium : {homogeneous, simple ? grid : cloud}) {
            Image image = RenderFurnace(integrator, medium);
            EXPECT_NEAR(1, CenterAvgG(image) / CenterAvgG(reference), .04)
                << integrator << " " << medium;
        }
    }
}

TEST(Integrator, BDPTSingleScatteringInFogSphere) {
    ToolTestFiles files;
    ASSERT_TRUE(files.created);
    auto render = [&](bool scatter) {
        std::string scene = R"(
            LookAt 0 0 -3  0 0 0  0 1 0
            Camera "perspective" "float fov" 90
            Sampler "independent" "integer pixelsamples" 128
            Film "rgb" "integer xresolution" 16 "integer yresolution" 16
                "string filename" "$OUT$" "bool savefp16" false "string sensor" "cie1931"
            PixelFilter "box"
            Integrator "bdpt" "integer maxdepth" 1
            WorldBegin
            LightSource "point" "point3 from" [0 3 0] "spectrum I" [360 16 830 16]
            MakeNamedMedium "fog" "string type" "homogeneous"
        )";
        scene += scatter
                     ? R"("spectrum sigma_a" [360 .2 830 .2] "spectrum sigma_s" [360 .8 830 .8])"
                     : R"("spectrum sigma_a" [360 1 830 1] "spectrum sigma_s" [360 0 830 0])";
        scene += R"(
            MediumInterface "fog" ""
            Material "interface"
            Shape "sphere" "float radius" 1
        )";
        return RenderTestScene(scene, files.Path("single-scattering.exr"), false);
    };

    // Only a medium vertex can connect the camera to this point source.
    // With the same extinction but zero scattering all paths are black.
    Image black = render(false);
    ASSERT_EQ(black.Resolution(), Point2i(16, 16));
    ASSERT_EQ(black.NChannels(), 3);
    for (Point2i p : Bounds2i({0, 0}, black.Resolution()))
        for (int c = 0; c < 3; ++c)
            EXPECT_EQ(black.GetChannel(p, c), 0);

    Image fog = render(true);
    ASSERT_EQ(fog.Resolution(), Point2i(16, 16));
    ASSERT_EQ(fog.NChannels(), 3);
    EXPECT_GT(CenterAvgG(fog), 0);
    for (int y : {0, 15})
        for (int x : {0, 15})
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(fog.GetChannel({x, y}, c), 0);

    // For unit extinction, integrate exp(-s-t)/r^2 over each camera chord:
    // s and t are the in-medium camera and light distances, r the distance
    // to the point light. The upper/lower ratio is 3.81 (1.64 without Tr).
    double upper = 0, lower = 0;
    for (int y = 5; y < 8; ++y)
        for (int x = 5; x < 11; ++x) {
            upper += fog.GetChannel({x, y}, 1);
            lower += fog.GetChannel({x, 15 - y}, 1);
        }
    ASSERT_GT(lower, 0);
    EXPECT_GT(upper, 2.2 * lower);
}

TEST(Integrator, AbsorbingSphereChordTransmittance) {
    const char *medium = R"(
        MakeNamedMedium "m" "string type" "homogeneous"
            "spectrum sigma_a" [300 .5 800 .5] "spectrum sigma_s" [300 0 800 0]
        MediumInterface "m" "" Material "interface")";
    // Keep the same field of view, but spend the samples on the four
    // pixels used in the estimate. Absorption is a binary event per path.
    Image image = RenderFurnace(R"("volpath")", medium, false, true);
    Image reference = RenderFurnace(R"("volpath")", R"(Material "interface")", false, true);
    ASSERT_EQ(Point2i(2, 2), image.Resolution());
    ASSERT_EQ(Point2i(2, 2), reference.Resolution());

    // Independently integrate exp(-sigma_a * chord length) over the
    // central 2x2 film pixels. The camera is three radii from the origin.
    constexpr int n = 200;
    double expected = 0;
    for (int y = 0; y < n; ++y)
        for (int x = 0; x < n; ++x) {
            double sx = -.125 + .25 * (x + .5) / n, sy = -.125 + .25 * (y + .5) / n;
            double r2 = sx * sx + sy * sy;
            double distance2 = 9 * r2 / (1 + r2);
            expected += std::exp(-std::sqrt(1 - distance2));
        }
    ASSERT_GT(CenterAvgG(reference, 1), 0);
    EXPECT_NEAR(expected / (n * n), CenterAvgG(image, 1) / CenterAvgG(reference, 1), .02);
}

TEST(Wavefront, FurnaceMaterialAndMedium) {
    const char *coated =
        R"(Material "coateddiffuse" "spectrum reflectance" [300 .5 800 .5] "float roughness" .3)";
    const char *subsurface =
        R"(Material "subsurface" "spectrum reflectance" [300 .5 800 .5] "float eta" 1)";
    const char *scattering = R"(
        MakeNamedMedium "m" "string type" "homogeneous" "float g" .5
            "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 2 800 2]
        MediumInterface "m" "" Material "interface")";
    const char *integrator = R"("volpath" "integer maxdepth" 100)";
    for (const char *material : {diffuseSphereMaterial, coated, scattering, subsurface}) {
        Image image = RenderFurnace(integrator, material, true);
        Float sky = image.GetChannel({0, 0}, 1);
        ASSERT_GT(sky, 0);
        Float ratio = CenterAvgG(image) / sky;
        if (material == diffuseSphereMaterial || material == scattering)
            EXPECT_NEAR(material == scattering ? 1 : .5, ratio, .04);
        else {
            EXPECT_GT(ratio, .1);
            EXPECT_LT(ratio, 1.04);
        }
        if (material != subsurface) {
            Image reference = RenderFurnace(integrator, material);
            EXPECT_NEAR(CenterAvgG(reference), CenterAvgG(image), .02);
        }
    }
}

}  // namespace

TEST(SPPM, ReflectedSpotFlux) {
    const std::string path = inTestDir("sppm-reflected-spot.exr");
    ASSERT_FALSE(FileExists(path));
    struct RestoreJitter {
        bool pixel = Options->disablePixelJitter;
        bool wavelength = Options->disableWavelengthJitter;
        ~RestoreJitter() {
            Options->disablePixelJitter = pixel;
            Options->disableWavelengthJitter = wavelength;
        }
    } restore;
    Options->disablePixelJitter = Options->disableWavelengthJitter = true;

    // Aim straight down for a direct reference, or up at a perfect mirror.
    // The mirror covers the beam throughout the shutter, but misses it at
    // time zero if photon emission uses an unmapped shutter sample.
    auto render = [&](int passes, int photons, int depth, Float radius, int targetZ) {
        std::string scene = StringPrintf(R"(
Film "rgb" "string filename" "$OUT$" "bool savefp16" false
    "integer xresolution" 1 "integer yresolution" 1
PixelFilter "box"
LookAt 0 0 1  0 0 0  0 1 0
Camera "perspective" "float fov" 15 "float shutteropen" 0.75 "float shutterclose" 1
Sampler "halton" "integer pixelsamples" %d
Integrator "sppm" "integer photonsperiteration" %d "integer maxdepth" %d "float radius" %f
WorldBegin
LightSource "spot" "point3 from" [0 0 1] "point3 to" [0 0 %d]
    "rgb I" [200 150 100] "float coneangle" 5 "float conedeltaangle" 1
Material "diffuse" "rgb reflectance" [0.5 0.6 0.7]
Shape "trianglemesh" "point3 P" [-5 -5 0  5 -5 0  0 5 0] "integer indices" [0 1 2]
AttributeBegin
    ActiveTransform StartTime
    Translate 8 0 0
    ActiveTransform All
    Material "conductor" "rgb eta" [0 0 0] "rgb k" [3 3 3] "float roughness" 0
    Shape "trianglemesh" "point3 P" [-6 -6 2  6 -6 2  0 6 2] "integer indices" [0 2 1]
AttributeEnd
)", passes, photons, depth, radius, targetZ);
        return RenderTestScene(scene, path, false);
    };

    Image direct = render(1, 1, 1, 1, 0);
    ASSERT_EQ(direct.Resolution(), Point2i(1, 1));
    ASSERT_EQ(direct.NChannels(), 3);
    // Unit distance gives direct irradiance I. The smooth falloff averages
    // 1/2 in cos(theta), so total flux is pi * I * cone. Every photon lands
    // within 3*tan(5 degrees) of the center, inside even the smallest disk.
    // A single pixel makes all grid cells collide, yet each hit counts once.
    Float cone = 2 - std::cos(Radians(4)) - std::cos(Radians(5));
    auto check = [&](int passes, int photons, int depth, Float radius, Float weight) {
        Image image = render(passes, photons, depth, radius, 2);
        ASSERT_EQ(image.Resolution(), Point2i(1, 1));
        ASSERT_EQ(image.NChannels(), 3);
        for (int c = 0; c < 3; ++c) {
            Float reference = direct.GetChannel({0, 0}, c);
            ASSERT_GT(reference, 0);
            Float expected = reference * cone * weight / (radius * radius);
            EXPECT_NEAR(image.GetChannel({0, 0}, c), expected, expected * 5e-5f)
                << "passes=" << passes << " photons=" << photons << " channel=" << c;
        }
    };
    check(1, 1, 1, 1, 0);
    check(1, 1, 2, 1, 1);
    check(1, 257, 2, .5f, 1);
    // For equal hit counts and gamma = 2/3, the four incoming disks have
    // inverse areas proportional to 1, 3/2, 15/8 and 35/16. Average them.
    check(4, 257, 2, .5f, 105.f / 64);
}

TEST(MLT, ZeroWeightDepthsAndChainRemainders) {
    const std::string path = inTestDir("mlt-depths.exr");
    ASSERT_FALSE(FileExists(path));
    struct RestoreWavelengthJitter {
        bool disabled = Options->disableWavelengthJitter;
        ~RestoreWavelengthJitter() { Options->disableWavelengthJitter = disabled; }
    } restore;
    Options->disableWavelengthJitter = true;

    // The emitter covers the whole pixel and reflects no light. At fixed
    // wavelengths all depth-zero paths have the same radiance, and all
    // deeper bootstrap entries have zero weight.
    auto render = [&](const std::string &integrator) {
        std::string scene = StringPrintf(R"(
Film "rgb" "integer xresolution" 5 "integer yresolution" 3
    "integer pixelbounds" [3 4 1 2] "string filename" "$OUT$" "bool savefp16" false
PixelFilter "box"
Camera "perspective" "float fov" 30
Sampler "independent" "integer pixelsamples" 1
Integrator %s
WorldBegin
AreaLightSource "diffuse" "rgb L" [3 2 1]
Material "diffuse" "spectrum reflectance" [360 0 830 0]
Shape "trianglemesh" "point3 P" [-5 -5 1  5 -5 1  0 5 1] "integer indices" [0 2 1]
)", integrator);
        return RenderTestScene(scene, path, false);
    };
    Image direct = render(R"("path" "integer maxdepth" 0)");
    ASSERT_EQ(direct.Resolution(), Point2i(1, 1));
    ASSERT_EQ(direct.NChannels(), 3);
    // Five mutations leave a remainder on three chains and idle chains on
    // eight. Both must deposit the full radiance, regardless of maxdepth.
    for (int depth : {0, 4})
        for (int chains : {3, 8}) {
            Image image = render(StringPrintf(
                R"("mlt" "integer maxdepth" %d "integer chains" %d )"
                R"("integer bootstrapsamples" 7 "integer mutationsperpixel" 5)",
                depth, chains));
            ASSERT_EQ(image.Resolution(), Point2i(1, 1));
            ASSERT_EQ(image.NChannels(), 3);
            for (int c = 0; c < 3; ++c) {
                Float expected = direct.GetChannel({0, 0}, c);
                ASSERT_GT(expected, 0);
                EXPECT_NEAR(image.GetChannel({0, 0}, c), expected, expected * 1e-5f)
                    << "depth=" << depth << " chains=" << chains << " channel=" << c;
            }
        }
}

TEST(BDPT, VisualizationMatchesFilm) {
    // BDPT writes a fixed filename in the working directory.
    std::string dir = StringPrintf("pbrt-bdpt-%d", getpid());
    if (sys_mkdir(dir.c_str()) != 0)
        FAIL();
    if (chdir(dir.c_str()) != 0) {
        rmdir(dir.c_str());
        FAIL();
    }
    struct Cleanup {
        std::string dir;
        ~Cleanup() {
            for (const char *name : {"bdpt_d00_s00_t02.exr", "bdpt_d01_s00_t03.exr",
                                     "bdpt_d01_s01_t02.exr", "bdpt_d01_s02_t01.exr"})
                if (FileExists(name))
                    EXPECT_TRUE(RemoveFile(name));
            EXPECT_EQ(0, chdir(".."));
            EXPECT_EQ(0, rmdir(dir.c_str()));
        }
    } cleanup{dir};

    // At depth zero only (s=0, t=2) contributes, with unit MIS weight.
    // The half-covered emitter also tests that misses count in the denominator.
    for (bool half : {false, true}) {
        const char *option = half ? "visualizestrategies" : "visualizeweights";
        int edge = half ? 0 : 10;
        std::string source = StringPrintf(R"(
Film "rgb" "integer xresolution" 6 "integer yresolution" 6
    "integer pixelbounds" [1 5 2 3] "string filename" "$OUT$"
PixelFilter "%s" "float xradius" 1.25 "float yradius" 1.25
Camera "orthographic"
Sampler "sobol" "integer pixelsamples" 128
Integrator "bdpt" "integer maxdepth" 0 "bool %s" true
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1] "bool twosided" true
Shape "trianglemesh" "point3 P" [-10 -10 2  %d -10 2  %d 10 2  -10 10 2]
    "integer indices" [0 2 1 0 3 2]
)", half ? "gaussian" : "box", option, edge, edge);
        Image main = RenderTestScene(source, "main.exr", false);
        const char *name = "bdpt_d00_s00_t02.exr";
        if (!FileExists(name))
            FAIL();
        auto viz = Image::Read(name);
        EXPECT_TRUE(RemoveFile(name));
        ASSERT_EQ(main.Resolution(), Point2i(4, 1));
        ASSERT_EQ(viz.image.Resolution(), main.Resolution());
        if (!viz.metadata.pixelBounds)
            FAIL();
        EXPECT_EQ(*viz.metadata.pixelBounds, Bounds2i({1, 2}, {5, 3}));
        EXPECT_GT(main.GetChannel({0, 0}, 1), 0);
        if (half) {
            EXPECT_GT(main.GetChannel({2, 0}, 1), 0);
            EXPECT_LT(main.GetChannel({2, 0}, 1), main.GetChannel({0, 0}, 1));
            EXPECT_EQ(main.GetChannel({3, 0}, 1), 0);
        }
        for (int x = 0; x < 4; ++x)
            for (int c = 0; c < 3; ++c)
                EXPECT_EQ(main.GetChannel({x, 0}, c), viz.image.GetChannel({x, 0}, c));
    }

    // A diffuse receiver lit by a point source has two contributing
    // strategies. Their weighted camera samples and splats must add up.
    const std::string scene = R"(
ColorSpace "rec2020"
Film "rgb" "integer xresolution" 6 "integer yresolution" 6
    "integer pixelbounds" [1 5 2 3] "string filename" "$OUT$"
    "bool savefp16" false "float iso" 240
PixelFilter "gaussian"
Camera "orthographic"
Sampler "sobol" "integer pixelsamples" 256
Integrator "bdpt" "integer maxdepth" 1 "bool visualizeweights" true
WorldBegin
LightSource "point" "point3 from" [0 0 0.5] "rgb I" [1 0.7 0.4]
Material "diffuse"
Shape "trianglemesh" "point3 P" [-1 -1 1  1 -1 1  1 1 1  -1 1 1]
    "integer indices" [0 2 1 0 3 2]
)";
    Image main = RenderTestScene(scene, "weighted.exr", false);
    auto direct = Image::Read("bdpt_d01_s01_t02.exr");
    auto splats = Image::Read("bdpt_d01_s02_t01.exr");
    ASSERT_EQ(direct.image.Resolution(), main.Resolution());
    ASSERT_EQ(splats.image.Resolution(), main.Resolution());
    EXPECT_GT(direct.image.GetChannel({1, 0}, 1), 0);
    EXPECT_GT(splats.image.GetChannel({1, 0}, 1), 0);
    for (int x = 0; x < 4; ++x)
        for (int c = 0; c < 3; ++c) {
            Float sum = direct.image.GetChannel({x, 0}, c) +
                        splats.image.GetChannel({x, 0}, c);
            Float value = main.GetChannel({x, 0}, c);
            EXPECT_NEAR(sum, value, 1e-6f * std::max<Float>(1, std::abs(value)));
        }
}

TEST(Wavefront, Skin1ProbeAndExit) {
    // The key light is behind the principal part of the visible hemisphere.
    // The CPU reference includes the BSSRDF probe, the randomly selected
    // exit point and the direct and indirect contributions at that point.
    const std::string scene = R"(
Integrator "volpath" "integer maxdepth" 5
Sampler "zsobol" "integer pixelsamples" 128
PixelFilter "box" "float xradius" 0.5 "float yradius" 0.5
Film "rgb" "integer xresolution" 64 "integer yresolution" 64 "string filename" "$OUT$"
LookAt 0 0 -3.0  0 0 0  0 1 0
Camera "perspective" "float fov" 45
WorldBegin
LightSource "infinite" "rgb L" [ 0.15 0.15 0.18 ]
AttributeBegin
  AreaLightSource "diffuse" "rgb L" [ 25 23 20 ]
  Material "diffuse" "rgb reflectance" [ 0 0 0 ]
  Shape "trianglemesh"
    "point3 P" [ 1.6 1.5 -1.5  2.6 1.5 -1.5  2.6 2.5 -0.5  1.6 2.5 -0.5 ]
    "integer indices" [ 0 1 2  0 2 3 ]
AttributeEnd
AttributeBegin
  Material "subsurface" "string name" "Skin1" "float scale" 1.0 "float eta" 1.33 "float roughness" 0.05
  Shape "sphere" "float radius" 1.0
AttributeEnd
)";
    for (bool nonTiled : {false, true}) {
        Image image = RenderTestScene(scene, inTestDir("skin1-probe.exr"), true, nonTiled);
        ASSERT_EQ(Point2i(64, 64), image.Resolution());
        auto rgb = image.GetChannelDesc({"R", "G", "B"});
        ASSERT_EQ(3, rgb.size());
        auto mean = image.Average(rgb);
        const double expected[] = {.114796, .103854, .105334};
        for (int c = 0; c < 3; ++c)
            EXPECT_NEAR(expected[c], mean[c], .01 * expected[c]);
    }
}

TEST(Wavefront, MultipleInfiniteLightsAndGBuffer) {
    const std::string scene = R"(
Integrator "volpath" "integer maxdepth" 4 "bool regularize" true
Sampler "zsobol" "integer pixelsamples" 128
PixelFilter "box" "float xradius" 0.5 "float yradius" 0.5
Film "gbuffer" "integer xresolution" 64 "integer yresolution" 64 "string filename" "$OUT$"
LookAt 0 0 -3.5  0 0 0  0 1 0
Camera "perspective" "float fov" 45
WorldBegin
LightSource "infinite" "rgb L" [ 0.8 0.3 0.2 ]
LightSource "infinite" "rgb L" [ 0.2 0.6 0.9 ]
AttributeBegin
  Material "diffuse" "rgb reflectance" [ 0.65 0.65 0.65 ]
  Shape "sphere" "float radius" 0.9
AttributeEnd
)";
    for (bool nonTiled : {false, true}) {
        Image image = RenderTestScene(scene, inTestDir("multi-env-gbuffer.exr"), true, nonTiled);
        ASSERT_EQ(Point2i(64, 64), image.Resolution());
        auto rgb = image.GetChannelDesc({"R", "G", "B"});
        auto albedo = image.GetChannelDesc({"Albedo.R", "Albedo.G", "Albedo.B"});
        ASSERT_EQ(3, rgb.size());
        ASSERT_EQ(3, albedo.size());
        auto radiance = image.Average(rgb);
        auto reflectance = image.Average(albedo);
        const double expected[] = {.885984, .797305, .975047};
        const double surface[] = {.210685, .210693, .210762};
        for (int c = 0; c < 3; ++c) {
            EXPECT_NEAR(expected[c], radiance[c], .01 * expected[c]);
            EXPECT_NEAR(surface[c], reflectance[c], .01 * surface[c]);
        }
        // The background contributes radiance, but no surface reflectance.
        EXPECT_EQ(0, image.GetChannels({0, 0}, albedo).MaxValue());
        EXPECT_GT(image.GetChannels({0, 0}, rgb).Average(), 0);
        EXPECT_GT(image.GetChannels({32, 32}, albedo).Average(), .5f);
    }
}

TEST(VolPath, Skin1ScaleAffectsOnlySubsurfaceTransport) {
    auto render = [](const char *integrator, int scale) {
        std::string scene = StringPrintf(R"(
Integrator "%s" "integer maxdepth" 5
Sampler "zsobol" "integer pixelsamples" 128
PixelFilter "box" "float xradius" 0.5 "float yradius" 0.5
Film "rgb" "integer xresolution" 40 "integer yresolution" 40 "string filename" "$OUT$"
LookAt 0 0 -3.2   0 0 0   0 1 0
Camera "perspective" "float fov" 42
WorldBegin
  AttributeBegin
    AreaLightSource "diffuse" "rgb L" [ 18 18 18 ] "bool twosided" true
    Material "diffuse" "rgb reflectance" [ 0 0 0 ]
    Translate 2.2 1.2 1.0
    Shape "sphere" "float radius" 0.6
  AttributeEnd
  LightSource "distant" "point3 from" [ -2 1 -1 ] "point3 to" [ 0 0 0 ] "rgb L" [ 1.6 1.6 1.6 ]
  AttributeBegin
    Material "subsurface" "string name" "Skin1" "float scale" %d "float eta" 1.33 "float roughness" 0.05
    Shape "sphere" "float radius" 1.0
  AttributeEnd
)", integrator, scale);
        return RenderTestScene(scene, inTestDir("skin1-scale.exr"), false);
    };
    // A surface-only path sees the identical dielectric interface.
    Image thin = render("path", 1), thick = render("path", 10);
    ASSERT_EQ(Point2i(40, 40), thin.Resolution());
    ASSERT_EQ(thin.Resolution(), thick.Resolution());
    auto rgb = thin.GetChannelDesc({"R", "G", "B"});
    ASSERT_EQ(3, rgb.size());
    EXPECT_EQ(0, thin.MSE(rgb, thick).MaxValue());
    Image a = render("volpath", 1), b = render("volpath", 10);
    ASSERT_EQ(thin.Resolution(), a.Resolution());
    ASSERT_EQ(thin.Resolution(), b.Resolution());
    auto x = a.Average(rgb), y = b.Average(rgb);
    EXPECT_GT(y[0], y[1]);
    EXPECT_GT(y[1], y[2]);
    EXPECT_GT(y[2], .01f);
    Float delta = 0;
    for (int c = 0; c < 3; ++c)
        delta += std::abs(x[c] - y[c]);
    EXPECT_GT(delta, .01f * (y[0] + y[1] + y[2]));
}

TEST(Wavefront, ShadowWithoutSurfaces) {
    // Scattering generates shadow rays even when there is no aggregate.
    const std::string source = R"(
Film "rgb" "integer xresolution" 4 "integer yresolution" 4 "string filename" "$OUT$"
Sampler "independent" "integer pixelsamples" 64
Integrator "volpath" "integer maxdepth" 1
MakeNamedMedium "fog" "string type" "homogeneous"
    "spectrum sigma_s" [360 0.2 830 0.2] "spectrum sigma_a" [360 0.1 830 0.1]
MediumInterface "fog" "fog"
Camera "perspective" "float fov" 20
WorldBegin
LightSource "point" "point3 from" [3 0 0] "rgb I" [75 75 75]
)";
    for (bool nonTiled : {false, true})
        EXPECT_GT(AvgAll(RenderTestScene(source, inTestDir("empty_fog.exr"), true,
                                         nonTiled)), 0);
}

TEST(Wavefront, FixedPointLightTransmittance) {
    // Only the segment from the disk to the point light is in the medium.
    // Its length is five, so a pure absorber with sigma_a = .2 transmits 1/e.
    const std::string source = R"(
Film "rgb" "integer xresolution" 1 "integer yresolution" 1 "string filename" "$OUT$"
    "bool savefp16" false
PixelFilter "box"
Sampler "independent" "integer pixelsamples" 2048
Integrator "volpath" "integer maxdepth" 2
MakeNamedMedium "fog" "string type" "homogeneous"
    "spectrum sigma_s" [360 0 830 0] "spectrum sigma_a" [360 0.2 830 0.2]
Camera "perspective" "float fov" 20
WorldBegin
LightSource "point" "point3 from" [3 0 0] "rgb I" [75 75 75]
Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
$BOUNDARY$
Translate 1 0 0
ReverseOrientation
Shape "disk" "float height" 4 "float radius" 6
)";
    bool jitter = Options->disablePixelJitter;
    Options->disablePixelJitter = true;
    auto check = [&](bool wavefront, bool nonTiled = false) {
        auto render = [&](const char *boundary) {
            std::string text = source;
            text.replace(text.find("$BOUNDARY$"), 10, boundary);
            return AvgAll(RenderTestScene(text, inTestDir("point_fog.exr"), wavefront, nonTiled));
        };
        Float vacuum = render("");
        Float fog = render("MediumInterface \"\" \"fog\"");
        EXPECT_GT(vacuum, 0);
        EXPECT_NEAR(fog / vacuum, std::exp(Float(-1)), Float(.04));
    };
    check(false);
    check(true);
    check(true, true);
    Options->disablePixelJitter = jitter;
}

TEST(Wavefront, CameraOnlyMedium) {
    // Four units of pure absorption. No shape names a medium, but primary
    // rays must still be queued for tracking before adding area emission.
    const std::string source = R"(
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
PixelFilter "box"
Sampler "independent" "integer pixelsamples" 64
Integrator "volpath" "integer maxdepth" 2
MakeNamedMedium "fog" "string type" "homogeneous"
    "spectrum sigma_s" [360 0 830 0] "spectrum sigma_a" [360 0.25 830 0.25]
MediumInterface "" "fog"
Camera "perspective" "float fov" 1
MediumInterface "" ""
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1]
Translate 1 0 0
ReverseOrientation
Shape "disk" "float height" 4 "float radius" 6
)";
    for (bool nonTiled : {false, true}) {
        Float mean = AvgAll(
            RenderTestScene(source, inTestDir("camera_fog.exr"), true, nonTiled));
        EXPECT_NEAR(mean, std::exp(Float(-1)), Float(.04));
    }
}

TEST(Wavefront, LongInterfaceChainKeepsEnvironment) {
    const std::string environment = R"(
Camera "perspective" "float fov" 0.1
Sampler "independent" "integer pixelsamples" 1
Film "rgb" "integer xresolution" 1 "integer yresolution" 1 "string filename" "$OUT$"
PixelFilter "box"
Integrator "volpath" "integer maxdepth" 1
WorldBegin
LightSource "infinite" "spectrum L" [300 1 800 1]
Material "interface"
)";
    // One path through 4098 distinct planes, one more than the old last pass.
    std::string planes = "Shape \"trianglemesh\" \"integer indices\" [";
    for (int i = 0; i < 3 * 4098; ++i)
        planes += StringPrintf(" %d", i);
    planes += "] \"point3 P\" [";
    for (int z = 1; z <= 4098; ++z)
        planes += StringPrintf(" -20 -16 %d 20 -16 %d 0 32 %d", z, z, z);
    planes += "]\n";

    const std::string file = inTestDir("long-interfaces.pfm");
    Image reference = RenderTestScene(environment, file, true);
    ASSERT_GT(AvgAll(reference), 0);
    for (bool forceNonTiled : {false, true}) {
        Image actual = RenderTestScene(environment + planes, file, true, forceNonTiled);
        for (int c = 0; c < 3; ++c)
            EXPECT_EQ(reference.GetChannel({0, 0}, c), actual.GetChannel({0, 0}, c));
    }
}

TEST(Wavefront, NullBoundaryPreservesBounces) {
    const std::string wallScene = R"(
LookAt 0 0 -6  0 0 0  0 1 0
Camera "perspective" "float fov" 30
Sampler "independent" "integer pixelsamples" 64
Integrator "volpath" "integer maxdepth" 2
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
LightSource "infinite" "spectrum L" [300 1 800 1]
Material "interface"
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -4  10 -10 -4  10 10 -4  -10 10 -4]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -3  10 -10 -3  10 10 -3  -10 10 -3]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -2  10 -10 -2  10 10 -2  -10 10 -2]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -1  10 -10 -1  10 10 -1  -10 10 -1]
Material "diffuse" "spectrum reflectance" [300 0.8 800 0.8]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 0  10 -10 0  10 10 0  -10 10 0]
)";
    const std::string mediaScene = R"(
LookAt 0 0 -8  0 0 0  0 1 0
Camera "perspective" "float fov" 20
Sampler "independent" "integer pixelsamples" 64
Integrator "volpath" "integer maxdepth" 2
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
LightSource "infinite" "spectrum L" [300 1 800 1]
Material "interface"
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -6  10 -10 -6  10 10 -6  -10 10 -6]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -5  10 -10 -5  10 10 -5  -10 10 -5]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -4  10 -10 -4  10 10 -4  -10 10 -4]
MakeNamedMedium "m" "string type" "homogeneous" "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 1 800 1]
MediumInterface "m" ""
Shape "sphere" "float radius" 1.5
)";
    const std::string depth1Scene = R"(
LookAt 0 0 -5  0 0 0  0 1 0
Camera "perspective" "float fov" 30
Sampler "independent" "integer pixelsamples" 64
Integrator "volpath" "integer maxdepth" 1
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
LightSource "infinite" "spectrum L" [300 1 800 1]
Material "interface"
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -3  10 -10 -3  10 10 -3  -10 10 -3]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 -2  10 -10 -2  10 10 -2  -10 10 -2]
Material "diffuse" "spectrum reflectance" [300 0.8 800 0.8]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-10 -10 0  10 -10 0  10 10 0  -10 10 0]
)";
    std::string planes70 = R"(
LookAt 0 0 -80  0 0 0  0 1 0
Camera "perspective" "float fov" 20
Sampler "independent" "integer pixelsamples" 16
Integrator "volpath" "integer maxdepth" 2
Film "rgb" "integer xresolution" 4 "integer yresolution" 4 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
LightSource "infinite" "spectrum L" [300 1 800 1]
Material "interface"
)";
    for (int i = 0; i < 70; ++i) {
        Float z = -71.f + float(i);
        planes70 += StringPrintf(
            "Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] "
            "\"point3 P\" [-50 -50 %.1f  50 -50 %.1f  50 50 %.1f  -50 50 %.1f]\n",
            z, z, z, z);
    }
    planes70 += R"(
Material "diffuse" "spectrum reflectance" [300 0.8 800 0.8]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-50 -50 0  50 -50 0  50 50 0  -50 50 0]
)";
    Float refAvg = AvgAll(RenderTestScene(wallScene, inTestDir("iss39_wall.exr"), false));
    Float refMed = AvgAll(RenderTestScene(mediaScene, inTestDir("iss39_med.exr"), false));
    Float refD1 = AvgAll(RenderTestScene(depth1Scene, inTestDir("iss39_d1.exr"), false));
    Float ref70 = AvgAll(RenderTestScene(planes70, inTestDir("iss39_p70.exr"), false));
    ASSERT_GT(refAvg, 0.1f);
    ASSERT_GT(refMed, 0.2f);
    ASSERT_GT(refD1, 0.1f);
    ASSERT_GT(ref70, 0.1f);

    auto avgCh = [](const Image &im, int ch) {
        double s = 0;
        int n = im.Resolution().x * im.Resolution().y;
        for (int y = 0; y < im.Resolution().y; ++y)
            for (int x = 0; x < im.Resolution().x; ++x)
                s += im.GetChannel(Point2i(x, y), ch);
        return n > 0 ? Float(s / n) : Float(0);
    };

    for (bool nonTiled : {false, true}) {
        Float wfAvg =
            AvgAll(RenderTestScene(wallScene, inTestDir("iss39_wall.exr"), true, nonTiled));
        EXPECT_NEAR(wfAvg / refAvg, 1.f, 0.05f) << "nonTiled=" << nonTiled;
        Float wfMed =
            AvgAll(RenderTestScene(mediaScene, inTestDir("iss39_med.exr"), true, nonTiled));
        EXPECT_NEAR(wfMed / refMed, 1.f, 0.05f) << "nonTiled=" << nonTiled;
        Float wfD1 =
            AvgAll(RenderTestScene(depth1Scene, inTestDir("iss39_d1.exr"), true, nonTiled));
        EXPECT_NEAR(wfD1 / refD1, 1.f, 0.05f) << "nonTiled=" << nonTiled;
        Float wf70 =
            AvgAll(RenderTestScene(planes70, inTestDir("iss39_p70.exr"), true, nonTiled));
        EXPECT_NEAR(wf70 / ref70, 1.f, 0.05f) << "nonTiled=" << nonTiled;

        for (int spp : {1, 2}) {
            std::string leakScene = StringPrintf(R"(
LookAt 0 0 -75  0 0 0  0 1 0
Camera "perspective" "float fov" 1.5
Sampler "independent" "integer pixelsamples" %d
Integrator "volpath" "integer maxdepth" 1
Film "rgb" "integer xresolution" 16 "integer yresolution" 16 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
LightSource "point" "point3 from" [0 0 -2] "rgb I" [50 0 0]
Material "interface"
)",
                                                 spp);
            for (int i = 0; i < 64; ++i) {
                Float z = -66.f + float(i);
                leakScene += StringPrintf(
                    "Shape \"trianglemesh\" \"integer indices\" [0 1 2 0 2 3] "
                    "\"point3 P\" [-50 -50 %.1f  50 -50 %.1f  50 50 %.1f  -50 50 %.1f]\n",
                    z, z, z, z);
            }
            leakScene += R"(
MakeNamedMedium "m" "string type" "homogeneous" "spectrum sigma_a" [300 0 800 0] "spectrum sigma_s" [300 0.5 800 0.5]
MediumInterface "m" ""
Shape "sphere" "float radius" 1.5
)";
            Image refImg = RenderTestScene(leakScene, inTestDir("iss39_leak.exr"), false);
            Image wfImg =
                RenderTestScene(leakScene, inTestDir("iss39_leak.exr"), true, nonTiled);
            refImg = refImg.SelectChannels(refImg.GetChannelDesc({"R", "G", "B"}));
            wfImg = wfImg.SelectChannels(wfImg.GetChannelDesc({"R", "G", "B"}));
            Float refR = avgCh(refImg, 0), wfR = avgCh(wfImg, 0);
            Float wfG = avgCh(wfImg, 1), wfB = avgCh(wfImg, 2);
            EXPECT_GT(refR, 0.3f) << "nonTiled=" << nonTiled << " spp=" << spp;
            EXPECT_GT(wfR, 0.3f) << "nonTiled=" << nonTiled << " spp=" << spp;
            EXPECT_LT(std::abs(wfG), 0.05f * wfR)
                << "nonTiled=" << nonTiled << " spp=" << spp;
            EXPECT_LT(std::abs(wfB), 0.05f * wfR)
                << "nonTiled=" << nonTiled << " spp=" << spp;
        }
    }
}

TEST(Wavefront, DiffuseTransmissionMatchesVolPath) {
    const std::string pureTrans = R"(
LookAt 0 0 -3  0 0 0  0 1 0
Camera "perspective" "float fov" 40
Sampler "independent" "integer pixelsamples" 64
Integrator "volpath" "string lightsampler" "bvh" "integer maxdepth" 3
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
AttributeBegin
  Material "diffuse" "rgb reflectance" [0 0 0]
  AreaLightSource "diffuse" "spectrum L" [300 10 800 10] "bool twosided" true
  Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-2 -2 2  2 -2 2  2 2 2  -2 2 2]
AttributeEnd
Material "diffusetransmission" "spectrum reflectance" [300 0 800 0] "spectrum transmittance" [300 0.8 800 0.8]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-4 -4 0  4 -4 0  4 4 0  -4 4 0]
)";
    const std::string bothRT = R"(
LookAt 0 0 -3  0 0 0  0 1 0
Camera "perspective" "float fov" 40
Sampler "independent" "integer pixelsamples" 64
Integrator "volpath" "string lightsampler" "bvh" "integer maxdepth" 3
Film "rgb" "integer xresolution" 8 "integer yresolution" 8 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
AttributeBegin
  Material "diffuse" "rgb reflectance" [0 0 0]
  AreaLightSource "diffuse" "spectrum L" [300 8 800 8] "bool twosided" true
  Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-1.5 -1.5 2  1.5 -1.5 2  1.5 1.5 2  -1.5 1.5 2]
  Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-1.5 -1.5 -1.5  1.5 -1.5 -1.5  1.5 1.5 -1.5  -1.5 1.5 -1.5]
AttributeEnd
Material "diffusetransmission" "spectrum reflectance" [300 0.4 800 0.4] "spectrum transmittance" [300 0.4 800 0.4]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3] "point3 P" [-4 -4 0  4 -4 0  4 4 0  -4 4 0]
)";
    Float d = gamma(7) * Float(100);
    Float zLight = Float(100) + Float(0.5) * d;
    Float emitI = Float(2) / d;
    auto makeOffsetScene = [&](const char *refl, const char *trans) {
        return StringPrintf(R"(
LookAt 0 0 0  0 0 100  0 1 0
Camera "perspective" "float fov" 0.2
Sampler "independent" "integer pixelsamples" 16
Integrator "volpath" "string lightsampler" "uniform" "integer maxdepth" 1
Film "rgb" "integer xresolution" 4 "integer yresolution" 4 "string filename" "$OUT$"
  "string sensor" "cie1931"
PixelFilter "box"
WorldBegin
LightSource "point" "point3 from" [0.5 0 %.17g] "spectrum I" [300 1 800 1] "float scale" %.17g
Material "diffusetransmission" "spectrum reflectance" [300 %s 800 %s] "spectrum transmittance" [300 %s 800 %s]
Shape "trianglemesh" "integer indices" [0 1 2 0 2 3]
  "point3 P" [-0.2 -0.2 100  0.2 -0.2 100  0.2 0.2 100  -0.2 0.2 100]
)",
                            double(zLight), double(emitI), refl, refl, trans, trans);
    };
    std::string offPure = makeOffsetScene("0", "0.8");
    std::string offBoth = makeOffsetScene("0.05", "0.8");

    Float refT = AvgAll(RenderTestScene(pureTrans, inTestDir("iss39_dt.exr"), false));
    Float refB = AvgAll(RenderTestScene(bothRT, inTestDir("iss39_dtb.exr"), false));
    Float refOP = AvgAll(RenderTestScene(offPure, inTestDir("iss39_op.exr"), false));
    Float refOB = AvgAll(RenderTestScene(offBoth, inTestDir("iss39_ob.exr"), false));
    ASSERT_GT(refT, 0.1f);
    ASSERT_GT(refB, 0.1f);
    EXPECT_LT(refOP, 1e-6f);
    ASSERT_GT(refOB, 0.2f);

    for (bool nonTiled : {false, true}) {
        Float wfT =
            AvgAll(RenderTestScene(pureTrans, inTestDir("iss39_dt.exr"), true, nonTiled));
        EXPECT_NEAR(wfT / refT, 1.f, 0.05f) << "nonTiled=" << nonTiled;
        Float wfB =
            AvgAll(RenderTestScene(bothRT, inTestDir("iss39_dtb.exr"), true, nonTiled));
        EXPECT_NEAR(wfB / refB, 1.f, 0.05f) << "nonTiled=" << nonTiled;
        Float wfOP =
            AvgAll(RenderTestScene(offPure, inTestDir("iss39_op.exr"), true, nonTiled));
        EXPECT_LT(wfOP, 1e-6f) << "nonTiled=" << nonTiled;
        Float wfOB =
            AvgAll(RenderTestScene(offBoth, inTestDir("iss39_ob.exr"), true, nonTiled));
        EXPECT_NEAR(wfOB / refOB, 1.f, 0.05f) << "nonTiled=" << nonTiled;
    }
}

TEST(VolPath, TransparentAreaLightMIS) {
    // ISS-40: Transparent emitting sphere around a diffuse disk, with a bright
    // opaque sphere light behind it. With the in-place `r_l *= p_l` bug,
    // evaluating the transparent emitter corrupts `r_l` for the second light
    // and inflates the disk radiance from ~1.00x to ~1.61x of the reference.
    auto renderCase = [](bool withMedium, bool transEmits) -> Float {
        Allocator alloc;
        Transform identity;
        Transform outerXf = Translate(Vector3f(0, 0, 0.5));
        Transform outerInv = Inverse(outerXf);
        Transform light2Xf = Translate(Vector3f(0, 0, -2.3));
        Transform light2Inv = Inverse(light2Xf);

        static ConstantSpectrum zeroSpec(0.f);
        static ConstantSpectrum halfSpec(0.5f);
        static ConstantSpectrum oneSpec(1.f);
        static ConstantSpectrum sigSSpec(0.05f);
        Float photoInv = Float(1) / SpectrumToPhotometric(&oneSpec);

        Medium med = nullptr;
        if (withMedium)
            med = alloc.new_object<HomogeneousMedium>(&zeroSpec, &sigSSpec, Float(1),
                                                      &zeroSpec, Float(0), Float(0),
                                                      alloc);

        MediumInterface diskMI(med, med);
        MediumInterface outerMI(med, nullptr);
        MediumInterface vacMI(nullptr, nullptr);

        Shape disk = new Disk(&identity, &identity, true, Float(0.5), Float(0.5),
                              Float(0), Float(360));
        Shape outerSphere = new Sphere(&outerXf, &outerInv, false, Float(2), Float(-2),
                                       Float(2), Float(360));
        Shape light2Sphere = new Sphere(&light2Xf, &light2Inv, false, Float(0.6),
                                        Float(-0.6), Float(0.6), Float(360));

        Material diffuseMat = new DiffuseMaterial(
            new SpectrumConstantTexture(&halfSpec), nullptr, nullptr);
        Material blackMat = new DiffuseMaterial(
            new SpectrumConstantTexture(&zeroSpec), nullptr, nullptr);

        std::vector<Light> lights;
        Light transLight = nullptr;
        if (transEmits) {
            transLight = new DiffuseAreaLight(outerXf, outerMI, &oneSpec,
                                              Float(0.01) * photoInv, outerSphere,
                                              nullptr, Image(), nullptr, true);
            lights.push_back(transLight);
        }
        Light brightLight = new DiffuseAreaLight(light2Xf, vacMI, &oneSpec,
                                                 Float(100) * photoInv, light2Sphere,
                                                 nullptr, Image(), nullptr, true);
        lights.push_back(brightLight);

        std::vector<Primitive> prims;
        prims.push_back(new GeometricPrimitive(disk, diffuseMat, nullptr, diskMI));
        prims.push_back(new GeometricPrimitive(outerSphere, Material(), transLight,
                                               outerMI));
        prims.push_back(
            new GeometricPrimitive(light2Sphere, blackMat, brightLight, vacMI));
        Primitive bvh = new BVHAggregate(std::move(prims));

        Point2i res(4, 4);
        Filter filter = new BoxFilter(Vector2f(0.5f, 0.5f));
        FilmBaseParameters fp(res, Bounds2i(Point2i(0, 0), res), filter, Float(1),
                              PixelSensor::CreateDefault(), inTestDir("iss40_mis.pfm"));
        RGBFilm *film = new RGBFilm(fp, RGBColorSpace::sRGB);
        CameraBaseParameters cbp(CameraTransform(AnimatedTransform(identity)), film, med,
                                 {}, nullptr);
        PerspectiveCamera *camera = new PerspectiveCamera(
            cbp, Float(40), Bounds2f(Point2f(-1, -1), Point2f(1, 1)), Float(0),
            Float(1e6));
        IndependentSampler sampler(64);
        VolPathIntegrator integrator(2, camera, &sampler, bvh, lights, "uniform");
        integrator.Render();

        ImageMetadata meta;
        Image img = film->GetImage(&meta, Float(1));
        for (int y = 0; y < res.y; ++y)
            for (int x = 0; x < res.x; ++x)
                for (int c = 0; c < 3; ++c) {
                    Float v = img.GetChannel(Point2i(x, y), c);
                    EXPECT_TRUE(std::isfinite(v))
                        << "withMedium=" << withMedium << " transEmits=" << transEmits;
                }
        return AvgAll(img);
    };

    for (bool withMedium : {false, true}) {
        Float meanRef = renderCase(withMedium, false);
        Float meanTrans = renderCase(withMedium, true);
        ASSERT_GT(meanRef, 0.5f) << "withMedium=" << withMedium;
        EXPECT_NEAR(meanTrans / meanRef, 1.f, 0.08f)
            << "withMedium=" << withMedium << " meanRef=" << meanRef
            << " meanTrans=" << meanTrans;
    }
}

TEST(Integrator, ShortOpaqueSegment) {
    // A representable direction whose squared length rounds to zero.
    const Float step = sizeof(Float) == 4 ? Float(0x1p-80) : Float(0x1p-560);
    TriangleMesh mesh(Transform(), false, {0, 1, 2},
                      {{-1, 2 * step, -1}, {1, 2 * step, -1}, {0, 2 * step, 1}}, {}, {},
                      {}, {}, Allocator());
    auto shapes = Triangle::CreateTriangles(&mesh, Allocator());
    DiffuseMaterial opaque(nullptr, nullptr, nullptr);
    SimplePrimitive face(shapes[0], &opaque);
    BVHAggregate bvh({&face}, 1);
    RandomWalkIntegrator integrator(1, Camera(), Sampler(), &bvh, {});
    Ray ray(Point3f(0, 0, 0), Vector3f(0, step, 0));
    EXPECT_TRUE(face.IntersectP(ray, 4));
    auto hit = integrator.Intersect(ray, 4);
    EXPECT_TRUE(hit.has_value());
    if (hit) {
        EXPECT_EQ(2, hit->tHit);
        EXPECT_EQ(2 * step, hit->intr.p().y);
    }
    Interaction a(ray.o, Point2f()), b(ray(4), Point2f());
    auto lambda = SampledWavelengths::SampleUniform(.5f);
    EXPECT_FALSE(integrator.Unoccluded(a, b));
    EXPECT_EQ(0, integrator.Tr(a, b, lambda, Sampler())[0]);
    EXPECT_EQ(1, integrator.Tr(a, a, lambda, Sampler())[0]);
    EXPECT_EQ(1, integrator.Tr(a, Interaction(ray(1), Point2f()), lambda, Sampler())[0]);
}
