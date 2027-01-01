// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>

#include <limits>
#include <vector>

#include <pbrt/util/memory.h>
#include <pbrt/interaction.h>
#include <pbrt/testparams.h>
#include <pbrt/cameras.h>
#include <pbrt/filters.h>
#include <pbrt/util/colorspace.h>

using namespace pbrt;

namespace {

const Bounds2f screen(Point2f(-1, -2), Point2f(3, 1));
const Point2i resolution(80, 40);
constexpr Float tolerance = 512 * MachineEpsilon;

struct CameraTestFilm {
    BoxFilter filter;
    PixelSensor sensor;
    RGBFilm film;
    CameraBaseParameters base;
    SampledWavelengths lambda = SampledWavelengths::SampleVisible(0.5f);

    CameraTestFilm(Bounds2i crop = Bounds2i(Point2i(0, 0), resolution),
                   Float radius = 0.5f, Point2i res = resolution)
        : filter(Vector2f(radius, radius)),
          sensor(RGBColorSpace::sRGB, nullptr, 1, {}),
          film(FilmBaseParameters(res, crop, &filter, 35, &sensor, "test.exr"),
               RGBColorSpace::sRGB) {
        base.film = &film;
        base.cameraTransform = CameraTransform(AnimatedTransform(Transform()));
    }

    void CheckUnsupported(Camera camera, Ray ray) {
        Float pos = -1, dir = -1;
        camera.PDF_We(ray, &pos, &dir);
        EXPECT_EQ(pos, 0);
        EXPECT_EQ(dir, 0);
        EXPECT_EQ(camera.We(ray, lambda)[0], 0);
    }

    void CheckRoundTrip(Camera camera, CameraSample sample, Float pPos, Float pDir,
                        Float importance, Float pdfPerDistanceSquared) {
        auto cr = camera.GenerateRay(sample, lambda);
        ASSERT_TRUE(cr.has_value());
        const Ray &ray = cr->ray;
        EXPECT_EQ(ray.time, camera.SampleTime(sample.time));

        Point2f raster;
        Float pos, dir;
        camera.PDF_We(ray, &pos, &dir);
        EXPECT_NEAR(pos, pPos, tolerance * pPos);
        EXPECT_NEAR(dir, pDir, tolerance * pDir);
        EXPECT_NEAR(camera.We(ray, lambda, &raster)[0], importance,
                    tolerance * importance);
        EXPECT_LT(Distance(raster, sample.pFilm), tolerance * resolution.x);
        for (Float depth : {2.f, 11.f}) {
            Interaction ref(ray(depth), ray.time, Medium());
            auto cs = camera.SampleWi(ref, sample.pLens, lambda);
            ASSERT_TRUE(cs.has_value());
            EXPECT_EQ(cs->pLens.time, ray.time);
            EXPECT_EQ(cs->pRef.time, ray.time);
            EXPECT_LT(Length(cs->wi + ray.d), tolerance);
            EXPECT_LT(Distance(cs->pRaster, sample.pFilm), tolerance * resolution.x);
            EXPECT_NEAR(cs->Wi[0], importance, tolerance * importance);
            EXPECT_NEAR(cs->pdfDir, pDir, tolerance * pDir);
            Float pdf =
                pdfPerDistanceSquared == 0 ? 1 : pdfPerDistanceSquared * Sqr(depth);
            EXPECT_NEAR(cs->pdf, pdf, tolerance * pdf);
        }
    }
};

}  // namespace

TEST(CameraTransform, ValidateEndpoints) {
    auto valid = [](Transform first, Transform last) {
        return bool(CameraTransform::TryCreate(first, 0, last, 1));
    };
    Transform identity, singular(SquareMatrix<4>::Zero(), SquareMatrix<4>::Zero());
    EXPECT_FALSE(valid(singular, singular));
    EXPECT_FALSE(valid(identity, singular));
    EXPECT_FALSE(valid(singular, identity));
    SquareMatrix<4> m;
    m[0][3] = std::numeric_limits<Float>::infinity();
    EXPECT_FALSE(valid(Transform(m, SquareMatrix<4>()), identity));
    EXPECT_FALSE(valid(identity, Transform(SquareMatrix<4>(), m)));

    // Invertibility of a projective matrix doesn't guarantee a finite origin.
    SquareMatrix<4> projection(0, 0, 0, 1,  0, 1, 0, 0,
                               0, 0, 1, 0,  1, 0, 0, 0);
    Transform atInfinity(projection);
    EXPECT_FALSE(valid(atInfinity, atInfinity));
    // Its linear block can also fail polar decomposition even with finite w.
    projection[3][3] = 1;
    Transform noRotation(projection);
    EXPECT_FALSE(valid(noRotation, identity));
    EXPECT_FALSE(valid(identity, noRotation));

    Transform reflected = Scale(-1, 1, 1);
    EXPECT_TRUE(valid(reflected, reflected));
    Transform largest = Inverse(Scale(std::numeric_limits<Float>::max(), 1, 1));
    EXPECT_TRUE(valid(largest, largest));
    EXPECT_TRUE(valid(identity, Translate(Vector3f(1, 2, 3))));
}

TEST(CameraTransform, DegenerateLookAt) {
    Point3f eye(0, 0, 0), forward(0, 0, 1);
    Vector3f up(0, 1, 0);
    EXPECT_FALSE(TryLookAt(eye, eye, up));
    EXPECT_FALSE(TryLookAt(eye, forward, Vector3f(0, 0, 0)));
    EXPECT_FALSE(TryLookAt(eye, forward, Vector3f(0, 0, -1)));
    EXPECT_TRUE(bool(TryLookAt(eye, forward, up)));
}

TEST(PerspectiveCamera, OffAxisFilmAndWideLens) {
    CameraTestFilm f;
    for (Float radius : {0.f, 1.f}) {
        Bounds2f window(Point2f(radius == 0 ? 0 : -1, -1),
                        Point2f(radius == 0 ? 2 : 1, 1));
        PerspectiveCamera camera(f.base, radius == 0 ? 90 : 30, window, radius, 1);
        CameraSample sample{Point2f(76, 19), Point2f(0.125f, 0.5f), 0.5f};
        auto cr = camera.GenerateRay(sample, f.lambda);
        ASSERT_TRUE(cr.has_value());
        Point2f raster;
        EXPECT_GT(camera.We(cr->ray, f.lambda, &raster)[0], 0);
        EXPECT_LT(Distance(raster, sample.pFilm), tolerance * resolution.x);
        Float pos, dir;
        camera.PDF_We(cr->ray, &pos, &dir);
        EXPECT_GT(pos, 0);
        EXPECT_GT(dir, 0);
        auto cs = camera.SampleWi(Interaction(cr->ray(2), cr->ray.time, Medium()),
                                  sample.pLens, f.lambda);
        ASSERT_TRUE(cs.has_value());
        EXPECT_LT(Distance(cs->pRaster, sample.pFilm), tolerance * resolution.x);
        EXPECT_NEAR(cs->pdfDir, dir, tolerance * dir);
        f.CheckUnsupported(&camera, Ray(Point3f(), Vector3f(0, 0, -1)));
        f.CheckUnsupported(&camera, Ray(Point3f(), Normalize(Vector3f(4, 0, 1))));
        Float grazing = std::numeric_limits<Float>::denorm_min();
        f.CheckUnsupported(&camera, Ray(Point3f(), Vector3f(1, 0, grazing)));
    }
}

TEST(OrthographicCamera, ParallelProjection) {
    CameraTestFilm f;
    OrthographicCamera camera(f.base, screen, 0, 4);
    EXPECT_TRUE(camera.HasDeltaDirection());
    EXPECT_EQ(camera.ImageArea(), 12);
    CameraSample sample{Point2f(16, 10), Point2f(0.1f, 0.9f), 0.25f};
    f.CheckRoundTrip(&camera, sample, Float(1) / 12, 1, Float(1) / 12, 0);
    f.CheckUnsupported(&camera, Ray(Point3f(), Vector3f(0, 0, -1)));
    f.CheckUnsupported(&camera, Ray(Point3f(), Normalize(Vector3f(0.01f, 0, 1))));
    EXPECT_FALSE(camera.SampleWi(Interaction(Point3f(0, 0, -1), 0, Medium()),
                                 sample.pLens, f.lambda));
}

TEST(OrthographicCamera, FiniteAperture) {
    CameraTestFilm f;
    Float radius = 0.25f, focus = 4;
    OrthographicCamera camera(f.base, screen, radius, focus);
    EXPECT_FALSE(camera.HasDeltaDirection());
    CameraSample sample{Point2f(60, 20), Point2f(0.75f, 0.5f), 0.25f};
    // This sample goes from the disk at (1/8, 0, 0) to (2, -1/2, 4).
    Float c = Normalize(Vector3f(2 - 0.125f, -0.5f, 4)).z;
    Float pPos = 1 / (Pi * Sqr(radius)), pDir = Sqr(focus) / (12 * Pow<3>(c));
    f.CheckRoundTrip(&camera, sample, pPos, pDir, pPos * pDir / c, pPos / c);

    // Both neighboring rays must focus at the same depth as the center ray.
    auto rd = camera.GenerateRayDifferential(sample, f.lambda);
    ASSERT_TRUE(rd.has_value());
    ASSERT_TRUE(rd->ray.hasDifferentials);
    for (int axis = 0; axis < 2; ++axis) {
        CameraSample neighbor = sample;
        neighbor.pFilm[axis] += 1;
        auto cr = camera.GenerateRay(neighbor, f.lambda);
        ASSERT_TRUE(cr.has_value());
        EXPECT_LT(Distance(axis == 0 ? rd->ray.rxOrigin : rd->ray.ryOrigin, cr->ray.o),
                  tolerance);
        EXPECT_LT(
            Length((axis == 0 ? rd->ray.rxDirection : rd->ray.ryDirection) - cr->ray.d),
            tolerance);
    }

    // Fallback footprints without a ray differential must also diverge
    // from the common lens point as the distance to the surface increases.
    Vector3f dx1, dy1, dx2, dy2;
    camera.Approximate_dp_dxy(Point3f(0, 0, 2), Normal3f(0, 0, 1), 0, 1, &dx1, &dy1);
    camera.Approximate_dp_dxy(Point3f(0, 0, 4), Normal3f(0, 0, 1), 0, 1, &dx2, &dy2);
    EXPECT_GT(Length(dx1), 0);
    EXPECT_GT(Length(dy1), 0);
    EXPECT_LT(Length(dx2 - 2 * dx1), tolerance);
    EXPECT_LT(Length(dy2 - 2 * dy1), tolerance);

    f.CheckUnsupported(&camera, Ray(Point3f(0.5f, 0, 0), Vector3f(0, 0, 1)));
    f.CheckUnsupported(&camera, Ray(Point3f(), Vector3f(0, 0, -1)));
    EXPECT_FALSE(camera.SampleWi(Interaction(Point3f(), 0, Medium()), Point2f(0.5f, 0.5f),
                                 f.lambda));
}

TEST(SphericalCamera, DirectionalDensitiesAndPoles) {
    CameraTestFilm f;
    SphericalCamera latlong(f.base, SphericalCamera::EquiRectangular);
    SphericalCamera equalArea(f.base, SphericalCamera::EqualArea);
    for (Point2f p : {Point2f(7.25f, 13.75f), Point2f(50.125f, 33.25f),
                      Point2f(15.5f, 0.0001f), Point2f(40, 20)}) {
        CameraSample sample{p, Point2f(0.5f, 0.5f), 0.75f};
        Float pdf = 1 / (2 * Sqr(Pi) * std::sin(Pi * (p.y / resolution.y)));
        f.CheckRoundTrip(&latlong, sample, 1, pdf, pdf, 1);
        f.CheckRoundTrip(&equalArea, sample, 1, Inv4Pi, Inv4Pi, 1);
    }
    for (Float y : {-1.f, 1.f}) {
        Ray pole(Point3f(), Vector3f(0, y, 0));
        f.CheckUnsupported(&latlong, pole);
        EXPECT_EQ(equalArea.We(pole, f.lambda)[0], Inv4Pi);
    }
    EXPECT_FALSE(
        equalArea.SampleWi(Interaction(Point3f(), 0, Medium()), Point2f(), f.lambda));
    f.CheckUnsupported(&equalArea, Ray(Point3f(1, 0, 0), Vector3f(0, 1, 0)));
}

TEST(SphericalCamera, FilterAcrossSeams) {
    CameraTestFilm f(Bounds2i(Point2i(0, 0), resolution), 2);
    for (auto mapping : {SphericalCamera::EqualArea, SphericalCamera::EquiRectangular}) {
        SphericalCamera camera(f.base, mapping);
        for (Point2f p : {Point2f(0.25f, 18), Point2f(14, 0.25f)}) {
            CameraSample sample{p, Point2f(), 0.5f};
            auto cr = camera.GenerateRay(sample, f.lambda);
            ASSERT_TRUE(cr.has_value());
            Interaction ref(cr->ray(3), cr->ray.time, Medium());
            Float pos, dir;
            camera.PDF_We(cr->ray, &pos, &dir);
            Float pdf = mapping == SphericalCamera::EqualArea
                            ? Inv4Pi
                            : 1 / (2 * Sqr(Pi) * std::sin(Pi * (p.y / resolution.y)));
            EXPECT_EQ(pos, 1);
            EXPECT_NEAR(dir, 2 * pdf, tolerance * pdf);
            int outside = 0;
            for (Float u : {0.25f, 0.75f}) {
                auto cs = camera.SampleWi(ref, Point2f(u, 0), f.lambda);
                ASSERT_TRUE(cs.has_value());
                EXPECT_TRUE(Inside(cs->pRaster, f.film.SampleBounds()));
                if (cs->pRaster.x < 0 || cs->pRaster.x > resolution.x ||
                    cs->pRaster.y < 0 || cs->pRaster.y > resolution.y)
                    ++outside;
                EXPECT_NEAR(cs->pdf, 9, tolerance * 9);
                EXPECT_NEAR(cs->Wi[0], 2 * pdf, tolerance * pdf);
                sample.pFilm = cs->pRaster;
                auto again = camera.GenerateRay(sample, f.lambda);
                ASSERT_TRUE(again.has_value());
                EXPECT_LT(Length(again->ray.d - cr->ray.d), tolerance);
            }
            EXPECT_EQ(outside, 1);
        }
    }
}

TEST(SphericalCamera, WideFilterOnSinglePixel) {
    CameraTestFilm f(Bounds2i(Point2i(0, 0), Point2i(1, 1)), 2, Point2i(1, 1));
    SphericalCamera camera(f.base, SphericalCamera::EqualArea);
    CameraSample sample{Point2f(-1.25f, -1.125f), Point2f(), 0.5f};
    auto cr = camera.GenerateRay(sample, f.lambda);
    ASSERT_TRUE(cr.has_value());
    EXPECT_EQ(camera.We(cr->ray, f.lambda)[0], 16 * Inv4Pi);
    Interaction ref(cr->ray(3), cr->ray.time, Medium());
    for (int i = 0; i < 16; ++i) {
        auto cs = camera.SampleWi(ref, Point2f((i + 0.5f) / 16, 0), f.lambda);
        ASSERT_TRUE(cs.has_value());
        EXPECT_TRUE(Inside(cs->pRaster, f.film.SampleBounds()));
        sample.pFilm = cs->pRaster;
        auto again = camera.GenerateRay(sample, f.lambda);
        ASSERT_TRUE(again.has_value());
        EXPECT_LT(Length(again->ray.d - cr->ray.d), tolerance);
    }
}

TEST(Camera, ReverseProjectionWithCropAndMotion) {
    CameraTestFilm f(Bounds2i(Point2i(20, 10), Point2i(60, 30)), 2);
    f.base.cameraTransform = CameraTransform(
        AnimatedTransform(Translate(Vector3f(-1, 2, 3)) * RotateY(15), 0,
                          Translate(Vector3f(3, 1, -1)) * RotateY(-35), 1));
    f.base.shutterOpen = 0.125f;
    f.base.shutterClose = 0.625f;
    OrthographicCamera parallel(f.base, screen, 0, 4), disk(f.base, screen, 0.5f, 4);
    SphericalCamera latlong(f.base, SphericalCamera::EquiRectangular);
    SphericalCamera equalArea(f.base, SphericalCamera::EqualArea);
    for (Camera camera :
         {Camera(&parallel), Camera(&disk), Camera(&latlong), Camera(&equalArea)}) {
        CameraSample sample{Point2f(19, 9), Point2f(0.25f, 0.75f), 0.25f};
        auto cr = camera.GenerateRay(sample, f.lambda);
        ASSERT_TRUE(cr.has_value());
        EXPECT_EQ(cr->ray.time, 0.25f);
        Interaction ref(cr->ray(5), cr->ray.time, Medium());
        auto cs = camera.SampleWi(ref, sample.pLens, f.lambda);
        ASSERT_TRUE(cs.has_value());
        EXPECT_EQ(cs->pLens.time, cr->ray.time);
        EXPECT_LT(Distance(cs->pRaster, sample.pFilm), tolerance * resolution.x);
        Point2f raster;
        EXPECT_GT(camera.We(cr->ray, f.lambda, &raster)[0], 0);
        EXPECT_LT(Distance(raster, sample.pFilm), tolerance * resolution.x);

        sample.pFilm = Point2f(17, 7);
        auto outside = camera.GenerateRay(sample, f.lambda);
        ASSERT_TRUE(outside.has_value());
        f.CheckUnsupported(camera, outside->ray);
        Interaction outsideRef(outside->ray(5), outside->ray.time, Medium());
        EXPECT_FALSE(camera.SampleWi(outsideRef, sample.pLens, f.lambda));
    }
}

namespace {
struct DifferentialProbes {
    std::vector<RayDifferential> complete;
    int incomplete = 0, xOnly = 0, yOnly = 0;
    Vector3f dx, dy;
};

DifferentialProbes ProbeLens(RealisticCamera &camera, CameraTestFilm &f) {
    DifferentialProbes result;
    Point2i res = f.film.FullResolution();
    for (int i = 0; i < 512; ++i) {
        Float t = Float(i) / 511;
        CameraSample s{{t * res.x, t * res.y}, {.5f, .5f}, .5f};
        auto r = camera.GenerateRayDifferential(s, f.lambda);
        if (!r)
            continue;
        if (r->ray.hasDifferentials) {
            result.complete.push_back(r->ray);
            continue;
        }
        ++result.incomplete;
        // Trace the offsets separately. A rejected differential need not
        // initialize the direction of the missing axis.
        auto passes = [&](int axis) {
            for (Float step : {.05f, -.05f}) {
                CameraSample shifted = s;
                shifted.pFilm[axis] += step;
                if (camera.GenerateRay(shifted, f.lambda))
                    return true;
            }
            return false;
        };
        bool x = passes(0), y = passes(1);
        result.xOnly += x && !y;
        result.yOnly += y && !x;
    }
    camera.Approximate_dp_dxy({0, 0, 2}, {0, 0, 1}, .5f, 1, &result.dx, &result.dy);
    return result;
}

// For a front-facing plane, minimize the origin displacement and the
// angle between directions independently. The closest direction has the
// largest cosine. Project it onto the tangent basis without forming a Frame.
double AxialFootprint(const std::vector<RayDifferential> &pairs, int axis) {
    double minOffset2 = Infinity, maxCos = -1, slope = 0;
    Vector3<double> offset;
    for (const RayDifferential &r : pairs) {
        Vector3<double> delta((axis == 0 ? r.rxOrigin : r.ryOrigin) - r.o);
        if (LengthSquared(delta) < minOffset2) {
            minOffset2 = LengthSquared(delta);
            offset = delta;
        }
        Vector3<double> d = Normalize(Vector3<double>(r.d));
        Vector3<double> v(axis == 0 ? r.rxDirection : r.ryDirection);
        double z = Dot(d, v), cosTheta = z / Length(v);
        if (cosTheta > maxCos) {
            maxCos = cosTheta;
            slope = (v[axis] - d[axis] * (z + v.z) / (1 + d.z)) / z;
        }
    }
    return offset[axis] + (2 - offset.z) * slope;
}

DifferentialProbes NarrowStopProbes(Point2i res) {
    CameraTestFilm f(Bounds2i({0, 0}, res), .5f, res);
    std::vector<Float> lens = {50, 5, 1.5f, 20, -50, 2, 1, 20, 0, 45, 0, 16};
    Image mask(PixelFormat::Float, {512, 1}, {"Y"});
    mask.SetChannel({257, 0}, 0, 1);
    RealisticCamera camera(f.base, lens, 2, 16, std::move(mask), {});
    // The lens still admits a primary ray outside the diagonal pupil probes.
    CameraSample s{{.5f * res.x, .5f * res.y}, {257.f / 512, .5f}, .5f};
    auto r = camera.GenerateRayDifferential(s, f.lambda);
    EXPECT_TRUE(r && !r->ray.hasDifferentials);
    return ProbeLens(camera, f);
}
}  // namespace

TEST(RealisticCamera, IncompleteDifferentialPairs) {
    auto probes = NarrowStopProbes({1, 1});
    EXPECT_EQ(probes.complete.size(), 0u);
    EXPECT_EQ(probes.incomplete, 16);
    EXPECT_EQ(probes.yOnly, 15);
    EXPECT_EQ(probes.xOnly, 0);
    EXPECT_EQ(probes.dx, Vector3f(0, 0, 0));
    EXPECT_EQ(probes.dy, Vector3f(0, 0, 0));
}

TEST(RealisticCamera, BlockedDifferentialProbes) {
    auto probes = NarrowStopProbes({1, 128});
    EXPECT_EQ(probes.complete.size(), 0u);
    EXPECT_EQ(probes.incomplete, 0);
    EXPECT_EQ(probes.dx, Vector3f(0, 0, 0));
    EXPECT_EQ(probes.dy, Vector3f(0, 0, 0));
}

TEST(RealisticCamera, MixedDifferentialProbes) {
    auto probes = NarrowStopProbes({8, 8});
    EXPECT_EQ(probes.complete.size(), 14u);
    EXPECT_EQ(probes.incomplete, 2);
    EXPECT_EQ(probes.xOnly, 2);
    EXPECT_EQ(probes.yOnly, 0);
    EXPECT_LT(Length(probes.dx - Vector3f(.118355f, .000178f, 0)), 2e-5f);
    EXPECT_LT(Length(probes.dy - Vector3f(-.000140f, -.118402f, 0)), 2e-5f);

    // Here the isolated x differential would lower dx.x to about .059247.
    auto mixed = NarrowStopProbes({16, 16});
    ASSERT_EQ(mixed.complete.size(), 15u);
    EXPECT_EQ(mixed.incomplete, 1);
    EXPECT_EQ(mixed.xOnly, 1);
    EXPECT_NEAR(mixed.dx.x, .0592553, 2e-6);
    EXPECT_NEAR(mixed.dy.y, -.0592368, 2e-6);
    constexpr double eps = sizeof(Float) == 4 ? 2e-7 : 2e-14;
    EXPECT_NEAR(mixed.dx.x, AxialFootprint(mixed.complete, 0), eps);
    EXPECT_NEAR(mixed.dy.y, AxialFootprint(mixed.complete, 1), eps);
}

TEST(RealisticCamera, CurvedLensAndMaskedStop) {
    CameraTestFilm f(Bounds2i(Point2i(16, 8), Point2i(64, 32)));
    f.base.shutterOpen = 0.125f;
    f.base.shutterClose = 0.625f;
    // A biconvex singlet followed by a square stop. Transmission greater
    // than one is possible when an aperture image is normalized.
    std::vector<Float> lens = {50, 5, 1.5f, 20, -50, 2, 1, 20, 0, 45, 0, 16};
    Image mask(PixelFormat::Float, {32, 32}, {"Y"});
    for (int y = 8; y < 24; ++y)
        for (int x = 8; x < 24; ++x)
            mask.SetChannel({x, y}, 0, y < 16 ? 0.5f : 2.f);
    RealisticCamera camera(f.base, lens, 2, 16, std::move(mask), {});

    auto probes = ProbeLens(camera, f);
    EXPECT_EQ(probes.complete.size(), 512u);
    EXPECT_EQ(probes.incomplete, 0);
    EXPECT_LT(Length(probes.dx - Vector3f(.013121f, .000453f, 0)), 2e-5f);
    EXPECT_LT(Length(probes.dy - Vector3f(-.000452f, -.013802f, 0)), 2e-5f);

    // The full film has aspect ratio 2:1, even with a crop.
    Float filmArea = Sqr(f.film.Diagonal()) * 2 / 5;
    Float radius = Float(50) / 1000, aperture = Float(10) / 1000;
    Float height = radius - std::sqrt(Sqr(radius) - Sqr(aperture));
    Float area = 2 * Pi * radius * height;
    for (CameraSample sample :
         {CameraSample{Point2f(32, 28), Point2f(0.9f, 0.5f), 0.25f},
          CameraSample{Point2f(53, 13), Point2f(0.52f, 0.68f), 0.75f}}) {
        auto cr = camera.GenerateRay(sample, f.lambda);
        ASSERT_TRUE(cr.has_value());
        const Ray &ray = cr->ray;
        EXPECT_EQ(ray.time, camera.SampleTime(sample.time));

        // Reconstruct the outward normal from the center of curvature.
        Float z = std::sqrt(Sqr(radius) - Sqr(ray.o.x) - Sqr(ray.o.y));
        Normal3f n(ray.o.x / radius, ray.o.y / radius, z / radius);
        Float cosScene = Dot(n, ray.d);
        ASSERT_GT(cosScene, 0);
        Point2f raster;
        Float we = camera.We(ray, f.lambda, &raster)[0];
        EXPECT_LT(Distance(raster, sample.pFilm), tolerance * resolution.x);
        Float expected = (sample.pFilm.y < 20 ? 0.5f : 2.f) / filmArea;
        EXPECT_NEAR(we, expected, tolerance * expected);
        Float pos, dir;
        camera.PDF_We(ray, &pos, &dir);
        EXPECT_NEAR(pos, 1 / area, tolerance / area);
        ASSERT_GT(dir, 0);
        EXPECT_NEAR(cr->pdfDir, dir, tolerance * dir);
        EXPECT_NEAR(we * cosScene / (pos * dir), cr->weight[0],
                    tolerance * cr->weight[0]);

        // SampleWi chooses a point on the front cap. Invert its equal-area
        // parameterization, independently of the rear pupil sample.
        Float scale = std::sqrt(height * (radius + z));
        Point2f u =
            InvertUniformDiskConcentricSample(Point2f(ray.o.x / scale, ray.o.y / scale));
        Interaction ref(ray(2), ray.time, Medium());
        auto cs = camera.SampleWi(ref, u, f.lambda);
        ASSERT_TRUE(cs.has_value());
        EXPECT_EQ(cs->pLens.time, ray.time);
        EXPECT_LT(Distance(cs->pLens.p(), ray.o), tolerance * radius);
        EXPECT_LT(Length(cs->pLens.n - n), tolerance);
        EXPECT_LT(Length(cs->wi + ray.d), tolerance);
        EXPECT_LT(Distance(cs->pRaster, sample.pFilm), tolerance * resolution.x);
        EXPECT_NEAR(cs->Wi[0], we, tolerance * we);
        EXPECT_NEAR(cs->pdfDir, dir, tolerance * dir);
        Float pdf = 4 / (area * cosScene);
        EXPECT_NEAR(cs->pdf, pdf, tolerance * pdf);

        f.CheckUnsupported(&camera, Ray(ray.o, -ray.d, ray.time));
        f.CheckUnsupported(&camera, Ray(ray(1), ray.d, ray.time));
    }

    // With a diagonal field angle this ray goes through a corner of the
    // square. A pupil box built from the unrotated square misses it.
    Interaction ref(Point3f(-0.12f, -0.12f, 2), 0.25f, Medium());
    auto corner = camera.SampleWi(ref, Point2f(0.75f, 0.75f), f.lambda);
    ASSERT_TRUE(corner.has_value());
    EXPECT_NEAR(corner->Wi[0], 2 / filmArea, tolerance * 2 / filmArea);
    EXPECT_FALSE(camera.SampleWi(ref, Point2f(0.85f, 0.85f), f.lambda));
    EXPECT_FALSE(camera.SampleWi(Interaction(Point3f(), ref.time, Medium()),
                                 Point2f(0.5f, 0.5f), f.lambda));

    CameraSample outside{Point2f(10, 20), Point2f(0.5f, 0.5f), 0.25f};
    auto cr = camera.GenerateRay(outside, f.lambda);
    ASSERT_TRUE(cr.has_value());
    f.CheckUnsupported(&camera, cr->ray);
}

TEST(RealisticCamera, MovingFrontStop) {
    CameraTestFilm f;
    f.base.cameraTransform = CameraTransform(
        AnimatedTransform(Translate(Vector3f(-1, 2, 3)) * RotateY(15), 0,
                          Translate(Vector3f(3, 1, -1)) * RotateY(-35), 1));
    f.base.shutterOpen = 0.125f;
    f.base.shutterClose = 0.625f;
    std::vector<Float> lens = {0, 2, 0, 16, 50, 5, 1.5f, 24, -50, 45, 1, 24};
    Image mask(PixelFormat::Float, {256, 256}, {"Y"});
    for (int y = 0; y < 256; ++y)
        for (int x = 0; x < 256; ++x)
            mask.SetChannel({x, y}, 0, x < 128 ? 0.5f : 2.f);
    RealisticCamera camera(f.base, lens, 2, 16, std::move(mask), {});

    // The last texel contributes up to half a texel beyond the nominal
    // square. Keep the reference point fixed in camera space throughout.
    Float edge = 0.5f + 0.5f / std::sqrt(Float(2)) - Float(2e-6);
    Point2f u(edge, 0.5f), raster;
    Float importance = 0;
    for (Float time : {0.5f, 0.125f, 0.1875f, 0.25f, 0.375f, 0.625f}) {
        Point3f p = f.base.cameraTransform.RenderFromCamera(Point3f(0, 0, 2), time);
        Interaction ref(p, time, Medium());
        auto cs = camera.SampleWi(ref, u, f.lambda);
        ASSERT_TRUE(cs.has_value());
        EXPECT_EQ(cs->pLens.time, time);
        EXPECT_GT(cs->pdfDir, 0);
        if (time == 0.5f) {
            importance = cs->Wi[0];
            raster = cs->pRaster;
            EXPECT_GT(importance, 0);
        }
        EXPECT_NEAR(cs->Wi[0], importance, tolerance * importance);
        EXPECT_LT(Distance(cs->pRaster, raster), tolerance * resolution.x);
        EXPECT_FALSE(camera.SampleWi(ref, Point2f(0.95f, 0.5f), f.lambda));
    }

    // Round trip points exactly on radial exit-pupil boundaries. The
    // off-center lens sample lies inside a constant part of the mask.
    Float diagonal = std::sqrt(Float(Sqr(resolution.x) + Sqr(resolution.y)));
    for (int i = 1; i <= 57; ++i) {
        Point2f pixel(resolution.x / 2 + diagonal * i / 128, resolution.y / 2);
        CameraSample sample{pixel, Point2f(0.6f, 0.5f), 0.25f};
        auto cr = camera.GenerateRay(sample, f.lambda);
        ASSERT_TRUE(cr.has_value()) << i;
        const Ray &ray = cr->ray;
        Vector3f w = f.base.cameraTransform.CameraFromRender(ray.d, ray.time);
        Float pos, dir;
        camera.PDF_We(ray, &pos, &dir);
        ASSERT_GT(pos * dir, 0);
        Float weight = camera.We(ray, f.lambda)[0] * w.z / (pos * dir);
        EXPECT_NEAR(weight, cr->weight[0], tolerance * cr->weight[0]) << i;
    }
}

TEST(RealisticCamera, MovingConcaveFront) {
    CameraTestFilm f;
    f.base.cameraTransform = CameraTransform(
        AnimatedTransform(Translate(Vector3f(-1, 2, 3)) * RotateY(15), 0,
                          Translate(Vector3f(3, 1, -1)) * RotateY(-35), 1));
    f.base.shutterOpen = 0.125f;
    f.base.shutterClose = 0.625f;
    std::vector<Float> lens = {-100, 5, 1.5f, 24, -35, 2, 1, 24, 0, 45, 0, 16};
    RealisticCamera camera(f.base, lens, 2, 16, Image(), {});
    Float r = Float(0.1), a = Float(0.012);
    Float area = 2 * Pi * r * (r - std::sqrt(Sqr(r) - Sqr(a)));
    for (Float time : {0.125f, 0.375f, 0.625f}) {
        const CameraTransform &ct = f.base.cameraTransform;
        Interaction ref(ct.RenderFromCamera(Point3f(0, 0, 2), time), time, Medium());
        auto cs = camera.SampleWi(ref, Point2f(0.75f, 0.5f), f.lambda);
        ASSERT_TRUE(cs.has_value());
        Point3f p = ct.CameraFromRender(cs->pLens.p(), time);
        Normal3f n = ct.CameraFromRender(cs->pLens.n, time);
        EXPECT_GT(p.x, 0);
        EXPECT_NEAR(n.x, -p.x / r, tolerance);
        EXPECT_GT(n.z, 0);
        Float cosScene = Dot(cs->pLens.n, -cs->wi);
        ASSERT_GT(cosScene, 0);
        Float pdf = DistanceSquared(ref.p(), cs->pLens.p()) / (area * cosScene);
        EXPECT_NEAR(cs->pdf, pdf, tolerance * pdf);
        Float pos, dir;
        camera.PDF_We(cs->pLens.SpawnRay(-cs->wi), &pos, &dir);
        EXPECT_NEAR(pos, 1 / area, tolerance / area);
        EXPECT_GT(dir, 0);
    }

    // Select the last passing sample along the rear stop, then vary only
    // the shutter time. Transforming its origin to render space and back
    // can otherwise move this ray outside the stop.
    CameraSample edge{Point2f(40, 20), Point2f(0.5f, 0.5f), 0};
    Float lo = 0.5f, hi = 1;
    while (true) {
        Float u = (lo + hi) / 2;
        if (u == lo || u == hi)
            break;
        edge.pLens.x = u;
        if (camera.GenerateRay(edge, f.lambda))
            lo = u;
        else
            hi = u;
    }
    ASSERT_GT(lo, 0.5f);
    ASSERT_LT(hi, 1);
    edge.pLens.x = lo;
    Float diagonal = f.film.Diagonal();
    Float filmArea = Sqr(diagonal) * 2 / 5;
    for (Float time : {0.f, 0.125f, 0.25f, 0.5f, 0.75f, 0.875f, 1.f}) {
        edge.time = time;
        auto crd = camera.GenerateRayDifferential(edge, f.lambda);
        ASSERT_TRUE(crd.has_value());
        const auto &ray = crd->ray;
        auto ct = f.base.cameraTransform.CameraFromRender(ray.time);
        Point3f p = ct(ray.o);
        Normal3f n(-p.x / r, -p.y / r, SafeSqrt(1 - (Sqr(p.x) + Sqr(p.y)) / Sqr(r)));
        Float cosScene = Dot(n, Normalize(ct(ray.d)));
        Float expected = area * cosScene / (filmArea * crd->weight[0]);
        ASSERT_GT(expected, 0);
        EXPECT_NEAR(crd->pdfDir, expected, tolerance * expected);
    }
}

TEST(PerspectiveCamera, FocusPlaneAndDensitiesUnderMotion) {
    CameraTestFilm f(Bounds2i(Point2i(20, 10), Point2i(60, 30)), 1.5f);
    f.base.cameraTransform = CameraTransform(
        AnimatedTransform(Translate(Vector3f(-1, 2, 3)) * RotateY(15), 0,
                          Translate(Vector3f(3, 1, -1)) * RotateY(-35), 1));
    f.base.shutterOpen = 0.125f;
    f.base.shutterClose = 0.625f;

    // At 90 degrees the 4 by 3 screen window is the image plane at z=1.
    // The crop changes support, but must not change the projection or PDF.
    for (Float radius : {0.f, 0.5f}) {
        PerspectiveCamera camera(f.base, 90, screen, radius, 4);
        CameraSample sample{Point2f(40, 20), Point2f(0.75f, 0.5f), 0.25f};
        Point3f lens(radius / 2, 0, 0), focus(4, -2, 4);
        Float c = Normalize(focus - lens).z;
        Float pPos = radius == 0 ? 1 : 1 / (Pi * Sqr(radius));
        Float pDir = 1 / (12 * Pow<3>(c));
        f.CheckRoundTrip(&camera, sample, pPos, pDir, pPos * pDir / c, pPos / c);

        // The three rays start at the same lens point and land one raster
        // step apart on the focus plane. Check in camera space at shutter time.
        auto rd = camera.GenerateRayDifferential(sample, f.lambda);
        ASSERT_TRUE(rd.has_value());
        const auto &ray = rd->ray;
        ASSERT_TRUE(ray.hasDifferentials);
        EXPECT_EQ(ray.time, 0.25f);
        Transform toCamera = f.base.cameraTransform.CameraFromRender(ray.time);
        auto checkFocus = [&](Point3f origin, Vector3f direction, Point3f target) {
            Point3f o = toCamera(origin);
            Vector3f d = toCamera(direction);
            EXPECT_LT(Distance(o, lens), tolerance);
            ASSERT_GT(d.z, 0);
            EXPECT_LT(Distance(o + d * ((4 - o.z) / d.z), target), tolerance * 4);
        };
        checkFocus(ray.o, ray.d, focus);
        checkFocus(ray.rxOrigin, ray.rxDirection,
                   focus + Vector3f(Float(16) / resolution.x, 0, 0));
        checkFocus(ray.ryOrigin, ray.ryDirection,
                   focus - Vector3f(0, Float(12) / resolution.y, 0));

        // A filter with radius 1.5 extends the crop by one raster unit.
        for (Float offset : {0.5f, 1.5f}) {
            sample.pFilm = Point2f(20 - offset, 10 - offset);
            auto cr = camera.GenerateRay(sample, f.lambda);
            ASSERT_TRUE(cr.has_value());
            if (offset < 1)
                EXPECT_GT(camera.We(cr->ray, f.lambda)[0], 0);
            else
                f.CheckUnsupported(&camera, cr->ray);
        }
    }
}

TEST(SphericalCamera, FactoryMappingsAndShutter) {
    CameraTestFilm film;
    for (std::string name : {"", "equalarea", "equirectangular"}) {
        pstd::pmr::monotonic_buffer_resource arena;
        SceneParameters p;
        if (!name.empty())
            p.Add("string", "mapping").AddString(name);
        p.Floats("float", "shutteropen", {.75f});
        p.Floats("float", "shutterclose", {.25f});
        Camera camera = Camera::Create("spherical", p.Dict(), nullptr,
                                       film.base.cameraTransform, &film.film, nullptr,
                                       Allocator(&arena));
        ASSERT_TRUE(camera.Is<SphericalCamera>());
        EXPECT_EQ(.25f, camera.SampleTime(0));
        EXPECT_EQ(.75f, camera.SampleTime(1));
        bool latlong = name == "equirectangular";
        // At the film center the two mappings look along -X and +Y respectively.
        CameraSample center{{40, 20}, {.5f, .5f}, .25f};
        auto axis = camera.GenerateRay(center, film.lambda);
        ASSERT_TRUE(axis.has_value());
        Vector3f expected = latlong ? Vector3f(-1, 0, 0) : Vector3f(0, 1, 0);
        EXPECT_NEAR(0, Length(axis->ray.d - expected), 1e-6);
        Vector3f average;
        for (int y = 0; y < 16; ++y)
            for (int x = 0; x < 32; ++x) {
                CameraSample sample{{(x + .5f) * 2.5f, (y + .5f) * 2.5f},
                                    {.5f, .5f}, .25f};
                auto cr = camera.GenerateRay(sample, film.lambda);
                auto rd = camera.GenerateRayDifferential(sample, film.lambda);
                ASSERT_TRUE(cr.has_value());
                ASSERT_TRUE(rd.has_value());
                EXPECT_EQ(.375f, cr->ray.time);
                EXPECT_EQ(SampledSpectrum(1), cr->weight);
                EXPECT_EQ(cr->ray.d, rd->ray.d);
                EXPECT_TRUE(rd->ray.hasDifferentials);
                EXPECT_NEAR(1, Length(cr->ray.d), 1e-5);
                if (latlong)
                    EXPECT_NEAR(std::cos(Pi * (y + .5f) / 16), cr->ray.d.y, 1e-6);
                average += cr->ray.d;
            }
        EXPECT_NEAR(0, Length(average / (32 * 16)), 1e-5);
    }
}

TEST(PerspectiveCamera, PixelFootprintAndMissingDifferentials) {
    Point2i res(100, 100);
    CameraTestFilm film(Bounds2i({0, 0}, res), .5f, res);
    pstd::pmr::monotonic_buffer_resource arena;
    SceneParameters p;
    p.Floats("float", "fov", {10});
    Camera camera = Camera::Create("perspective", p.Dict(), nullptr,
                                   film.base.cameraTransform, &film.film, nullptr,
                                   Allocator(&arena));
    ASSERT_TRUE(camera.Is<PerspectiveCamera>());
    Point3f point(0, 0, 5);
    Float size = 2 * std::tan(Radians(5)) * point.z / res.x;
    Vector3f firstX, firstY;
    for (int spp : {1, 16, 64, 256}) {
        Vector3f dx, dy;
        camera.Approximate_dp_dxy(point, Normal3f(0, 0, -1), .5f, spp, &dx, &dy);
        if (spp == 1) {
            firstX = dx;
            firstY = dy;
            // The camera uses its smallest footprint, slightly below the center size.
            EXPECT_NEAR(size, Length(dx), .03f * size);
            EXPECT_NEAR(size, Length(dy), .03f * size);
        }
        Float scale = spp == 1 ? 1 : (spp == 16 ? .25f : .125f);
        EXPECT_EQ(firstX * scale, dx);
        EXPECT_EQ(firstY * scale, dy);
        SurfaceInteraction si(Point3fi(point), {.5f, .5f}, {0, 0, -1}, {1, 0, 0},
                              {0, 1, 0}, {}, {}, .5f, false);
        si.ComputeDifferentials(RayDifferential(Point3f(), Vector3f(0, 0, 1)), camera,
                                spp);
        EXPECT_EQ(dx, si.dpdx);
        EXPECT_EQ(dy, si.dpdy);
        EXPECT_EQ(dx.x, si.dudx);
        EXPECT_EQ(dx.y, si.dvdx);
        EXPECT_EQ(dy.x, si.dudy);
        EXPECT_EQ(dy.y, si.dvdy);
    }
}

TEST(OrthographicCamera, ScreenWindowInWorldCoordinates) {
    CameraTestFilm film;
    pstd::pmr::monotonic_buffer_resource arena;
    SceneParameters p;
    p.Floats("float", "screenwindow", {-1, 3, -2, 1});
    Transform rotation = RotateY(90);
    Transform begin = Translate(Vector3f(1, 2, 3)) * rotation;
    Transform end = Translate(Vector3f(5, 4, 1)) * rotation;
    CameraTransform transform(AnimatedTransform(begin, 0, end, 1));
    Camera camera = Camera::Create("orthographic", p.Dict(), nullptr, transform,
                                   &film.film, nullptr, Allocator(&arena));
    ASSERT_TRUE(camera.Is<OrthographicCamera>());
    const auto &mapping = camera.GetCameraTransform();
    for (Float t : {0.f, .25f, .5f, 1.f}) {
        CameraSample sample{{20, 30}, {.5f, .5f}, t};
        auto ray = camera.GenerateRayDifferential(sample, film.lambda);
        ASSERT_TRUE(ray.has_value());
        ASSERT_TRUE(ray->ray.hasDifferentials);
        // The selected pixel lies at (0, -1.25) in the given screen window.
        Point3f world(1 + 4 * t, 2 + 2 * t - 1.25f, 3 - 2 * t);
        EXPECT_NEAR(0, Distance(world, mapping.WorldFromRender()(ray->ray.o)), 1e-6);
        EXPECT_NEAR(0, Distance(ray->ray.o, mapping.RenderFromWorld(world)), 1e-6);
        EXPECT_NEAR(0, Distance(ray->ray.o, mapping.RenderFromWorld()(world)), 1e-6);
        EXPECT_NEAR(0, Distance(Point3f(0, -1.25f, 0), mapping.CameraFromWorld(t)(world)),
                    1e-6);
        auto dir = mapping.WorldFromRender()(ray->ray.d);
        EXPECT_NEAR(0, Length(dir - Vector3f(1, 0, 0)), 1e-6);
        EXPECT_NEAR(.05f, Distance(ray->ray.o, ray->ray.rxOrigin), 1e-6);
        EXPECT_NEAR(.075f, Distance(ray->ray.o, ray->ray.ryOrigin), 1e-6);
    }
}
