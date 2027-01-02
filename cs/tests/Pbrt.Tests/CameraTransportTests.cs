// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class CameraTransportTests
{
    private const Float Tolerance = 512 * MachineEpsilon;
    private static readonly Point2i Resolution = new(80, 40);
    private static readonly Bounds2f Screen = new(new Point2f(-1, -2), new Point2f(3, 1));

    private static CameraBaseParameters Settings(Bounds2i? crop = null, Float radius = .5f,
                                                  bool moving = false, Point2i? size = null)
    {
        Point2i res = size ?? Resolution;
        FilmBaseParameters p = new(res, crop ?? new Bounds2i(default, res),
                                   new BoxFilter(new Vector2f(radius, radius)), 35,
                                   PixelSensor.CreateDefault(), "test.exr");
        return new CameraBaseParameters
        {
            film = new RGBFilm(p, RGBColorSpace.sRGB, writeFP16: false),
            cameraTransform = moving
                ? new CameraTransform(new AnimatedTransform(Translate(new Vector3f(-1, 2, 3)) * RotateY(15), 0,
                                                            Translate(new Vector3f(3, 1, -1)) * RotateY(-35), 1))
                : new CameraTransform(),
            shutterOpen = .125f, shutterClose = .625f
        };
    }

    private static CameraSample Sample(Point2f film, Point2f lens, Float time = .25f) =>
        new() { pFilm = film, pLens = lens, time = time };

    private static Interaction Reference(in Ray ray, Float depth) => new(ray.At(depth), ray.time, (Medium?)null);

    private static void Near(Float expected, Float actual) =>
        Assert.InRange(FMath.Abs(actual - expected), 0, Tolerance * FMath.Abs(expected));

    private static void Unsupported(Camera camera, Ray ray)
    {
        var lambda = SampledWavelengths.SampleVisible(.5f);
        camera.PDF_We(ray, out Float pos, out Float dir);
        Assert.Equal(0, pos);
        Assert.Equal(0, dir);
        Assert.Equal(0, camera.We(ray, ref lambda)[0]);
    }

    private static void RoundTrip(Camera camera, CameraSample sample, Float pos, Float dir, Float we, Float pdfScale)
    {
        var lambda = SampledWavelengths.SampleVisible(.5f);
        Ray ray = camera.GenerateRay(sample, ref lambda)!.Value.ray;
        Assert.Equal(camera.SampleTime(sample.time), ray.time);
        camera.PDF_We(ray, out Float pPos, out Float pDir);
        Near(pos, pPos);
        Near(dir, pDir);
        Near(we, camera.We(ray, ref lambda, out Point2f raster)[0]);
        Assert.True(Distance(raster, sample.pFilm) < Tolerance * Resolution.x);
        foreach (Float depth in new Float[] { 2, 11 })
        {
            var cs = camera.SampleWi(Reference(ray, depth), sample.pLens, ref lambda)!.Value;
            Assert.Equal(ray.time, cs.pLens.time);
            Assert.Equal(ray.time, cs.pRef.time);
            Assert.True(Length(cs.wi + ray.d) < Tolerance);
            Assert.True(Distance(cs.pRaster, sample.pFilm) < Tolerance * Resolution.x);
            Near(we, cs.Wi[0]);
            Near(dir, cs.pdfDir);
            Near(pdfScale == 0 ? 1 : pdfScale * Sqr(depth), cs.pdf);
        }
    }

    [Fact]
    public void IdentityCameraStillOffsetsOriginByThePointError()
    {
        CameraTransform camera = new();
        Ray ray = new(new Point3f(1, 2, 3), new Vector3f(0, 0, 1), .625f);
        Ray result = camera.RenderFromCamera(ray);
        Assert.True(result.o.z > ray.o.z);
        Assert.Equal(ray.d, result.d);
        Assert.Equal(ray.time, result.time);
        RayDifferential differential = camera.RenderFromCamera(new RayDifferential(ray));
        Assert.Equal(result.o, differential.o);
        Assert.Equal(result.d, differential.d);
    }

    [Fact]
    public void OffAxisWindowAndWideApertureKeepValidPerspectiveRays()
    {
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (Float radius in new Float[] { 0, 1 })
        {
            Bounds2f window = new(new Point2f(radius == 0 ? 0 : -1, -1), new Point2f(radius == 0 ? 2 : 1, 1));
            var camera = new PerspectiveCamera(Settings(), radius == 0 ? 90 : 30, window, radius, 1);
            CameraSample sample = Sample(new Point2f(76, 19), new Point2f(.125f, .5f));
            Ray ray = camera.GenerateRay(sample, ref lambda)!.Value.ray;
            Float area = radius == 0 ? 4 : 4 * Sqr(FMath.Tan(Radians(15)));
            Float pos = radius == 0 ? 1 : 1 / Pi;
            Float dir = 1 / (area * Pow(ray.d.z, 3));
            RoundTrip(camera, sample, pos, dir, pos * dir / ray.d.z, pos / ray.d.z);
            Unsupported(camera, new Ray(default, new Vector3f(0, 0, -1)));
            Unsupported(camera, new Ray(default, Normalize(new Vector3f(4, 0, 1))));
            Unsupported(camera, new Ray(default, new Vector3f(1, 0, Float.Epsilon)));
        }
    }

    [Fact]
    public void OrthographicAreaDensityIsIndependentOfDepth()
    {
        var camera = new OrthographicCamera(Settings(), Screen, 0, 4);
        CameraSample sample = Sample(new Point2f(16, 10), new Point2f(.1f, .9f));
        RoundTrip(camera, sample, (Float)1 / 12, 1, (Float)1 / 12, 0);
        Unsupported(camera, new Ray(default, Normalize(new Vector3f(.01f, 0, 1))));
        var lambda = SampledWavelengths.SampleVisible(.5f);
        Ray ray = camera.GenerateRay(sample, ref lambda)!.Value.ray;
        Assert.Null(camera.SampleWi(Reference(ray, -1), sample.pLens, ref lambda));
        Vertex lens = Vertex.CreateCamera(camera, ray, new SampledSpectrum(1));
        foreach (int depth in new[] { 2, 11 })
        {
            SurfaceInteraction si = new() { pi = ray.At(depth), n = new Normal3f(.6f, 0, .8f) };
            Vertex surface = new(si, default, new SampledSpectrum(1));
            Near((Float).8f / 12, lens.ConvertDensity(1, surface));
        }
    }

    [Fact]
    public void FiniteOrthographicDifferentialsHaveOneFocusPlane()
    {
        var camera = new OrthographicCamera(Settings(), Screen, .25f, 4);
        CameraSample sample = Sample(new Point2f(60, 20), new Point2f(.75f, .5f));
        Float c = Normalize(new Vector3f(2 - .125f, -.5f, 4)).z;
        Float pos = 16 / Pi, dir = 16 / (12 * Pow(c, 3));
        RoundTrip(camera, sample, pos, dir, pos * dir / c, pos / c);

        var lambda = SampledWavelengths.SampleVisible(.5f);
        var rd = camera.GenerateRayDifferential(sample, ref lambda)!.Value.ray;
        Assert.True(rd.hasDifferentials);
        for (int axis = 0; axis < 2; ++axis)
        {
            CameraSample neighbor = sample;
            neighbor.pFilm[axis] += 1;
            Ray ray = camera.GenerateRay(neighbor, ref lambda)!.Value.ray;
            Assert.True(Distance(axis == 0 ? rd.rxOrigin : rd.ryOrigin, ray.o) < Tolerance);
            Assert.True(Length((axis == 0 ? rd.rxDirection : rd.ryDirection) - ray.d) < Tolerance);
        }
        camera.Approximate_dp_dxy(new Point3f(0, 0, 2), new Normal3f(0, 0, 1), 0, 1, out var dx, out var dy);
        camera.Approximate_dp_dxy(new Point3f(0, 0, 4), new Normal3f(0, 0, 1), 0, 1, out var dx2, out var dy2);
        Assert.True(Length(dx) > 0 && Length(dy) > 0);
        Assert.True(Length(dx2 - 2 * dx) < Tolerance && Length(dy2 - 2 * dy) < Tolerance);
        Unsupported(camera, new Ray(new Point3f(.5f, 0, 0), new Vector3f(0, 0, 1)));
    }

    [Fact]
    public void SphericalDensitiesAndPoles()
    {
        var latlong = new SphericalCamera(Settings(), SphericalCamera.Mapping.EquiRectangular);
        var equal = new SphericalCamera(Settings(), SphericalCamera.Mapping.EqualArea);
        foreach (Point2f p in new Point2f[] { new(7.25f, 13.75f), new(50.125f, 33.25f), new(15.5f, .0001f), new(40, 20) })
        {
            CameraSample sample = Sample(p, new Point2f(.5f, .5f));
            Float pdf = 1 / (2 * Sqr(Pi) * FMath.Sin(Pi * (p.y / Resolution.y)));
            RoundTrip(latlong, sample, 1, pdf, pdf, 1);
            RoundTrip(equal, sample, 1, Inv4Pi, Inv4Pi, 1);
        }
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (int y in new[] { -1, 1 })
        {
            Ray pole = new(default, new Vector3f(0, y, 0));
            Unsupported(latlong, pole);
            Assert.Equal(Inv4Pi, equal.We(pole, ref lambda)[0]);
        }
        Unsupported(equal, new Ray(new Point3f(1, 0, 0), new Vector3f(0, 1, 0)));
    }

    [Fact]
    public void FilterSupportFoldsAcrossSphericalSeams()
    {
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (var mapping in Enum.GetValues<SphericalCamera.Mapping>())
        {
            var camera = new SphericalCamera(Settings(radius: 2), mapping);
            foreach (var p in new Point2f[] { new(.25f, 18), new(14, .25f) })
            {
                Ray ray = camera.GenerateRay(Sample(p, default), ref lambda)!.Value.ray;
                Float pdf = mapping == SphericalCamera.Mapping.EqualArea
                    ? Inv4Pi : 1 / (2 * Sqr(Pi) * FMath.Sin(Pi * (p.y / Resolution.y)));
                camera.PDF_We(ray, out Float pos, out Float dir);
                Assert.Equal(1, pos);
                Near(2 * pdf, dir);
                int outside = 0;
                foreach (Float u in new Float[] { .25f, .75f })
                {
                    var cs = camera.SampleWi(Reference(ray, 3), new Point2f(u, 0), ref lambda)!.Value;
                    Assert.True(Inside(cs.pRaster, camera.GetFilm().SampleBounds()));
                    if (cs.pRaster.x < 0 || cs.pRaster.x > Resolution.x || cs.pRaster.y < 0 || cs.pRaster.y > Resolution.y)
                        ++outside;
                    Near(9, cs.pdf);
                    Near(2 * pdf, cs.Wi[0]);
                    Ray again = camera.GenerateRay(Sample(cs.pRaster, default), ref lambda)!.Value.ray;
                    Assert.True(Length(again.d - ray.d) < Tolerance);
                }
                Assert.Equal(1, outside);
            }
        }

        // All sixteen preimages of this direction are inside one wide filter.
        var single = new SphericalCamera(Settings(radius: 2, size: new Point2i(1, 1)), SphericalCamera.Mapping.EqualArea);
        CameraSample sample = Sample(new Point2f(-1.25f, -1.125f), default);
        Ray primary = single.GenerateRay(sample, ref lambda)!.Value.ray;
        Assert.Equal(16 * Inv4Pi, single.We(primary, ref lambda)[0]);
        HashSet<Point2f> seen = [];
        for (int i = 0; i < 16; ++i)
        {
            var cs = single.SampleWi(Reference(primary, 3), new Point2f((i + .5f) / 16, 0), ref lambda)!.Value;
            Assert.True(seen.Add(cs.pRaster));
            Ray other = single.GenerateRay(Sample(cs.pRaster, default), ref lambda)!.Value.ray;
            Assert.True(Length(other.d - primary.d) < Tolerance);
        }
    }

    [Fact]
    public void CropSupportTracksTheShutterTransform()
    {
        var settings = Settings(new Bounds2i(new Point2i(20, 10), new Point2i(60, 30)), 2, moving: true);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (Camera camera in new Camera[] {
            new PerspectiveCamera(settings, 90, Screen, .5f, 4),
            new OrthographicCamera(settings, Screen, 0, 4),
            new OrthographicCamera(settings, Screen, .5f, 4),
            new SphericalCamera(settings, SphericalCamera.Mapping.EquiRectangular),
            new SphericalCamera(settings, SphericalCamera.Mapping.EqualArea) })
        {
            CameraSample sample = Sample(new Point2f(19, 9), new Point2f(.25f, .75f));
            Ray ray = camera.GenerateRay(sample, ref lambda)!.Value.ray;
            Assert.Equal(.25f, ray.time);
            var cs = camera.SampleWi(Reference(ray, 5), sample.pLens, ref lambda)!.Value;
            Assert.Equal(ray.time, cs.pLens.time);
            Assert.True(Distance(cs.pRaster, sample.pFilm) < Tolerance * Resolution.x);
            Assert.True(camera.We(ray, ref lambda, out Point2f raster)[0] > 0);
            Assert.True(Distance(raster, sample.pFilm) < Tolerance * Resolution.x);
            sample.pFilm = new Point2f(17, 7);
            Ray outside = camera.GenerateRay(sample, ref lambda)!.Value.ray;
            Unsupported(camera, outside);
            Assert.Null(camera.SampleWi(Reference(outside, 5), sample.pLens, ref lambda));
        }
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void AnimatedPerspectiveRasterMatchesInterpolatedInverse(bool lens)
    {
        var settings = Settings(size: new Point2i(24, 16));
        var ct = new CameraTransform(new AnimatedTransform(
            Inverse(LookAt(new(0, 1.6f, -5), new(0, .95f, .5f), new(0, 1, 0))), 1,
            Inverse(LookAt(new(-1, 2.1f, -4.3f), new(.1f, .95f, .6f), new(0, 1, 0))), 3));
        settings.cameraTransform = ct;
        settings.shutterOpen = 1.2f;
        settings.shutterClose = 2.75f;
        Bounds2f window = new(new(-1.5f, -1), new(1.5f, 1));
        var camera = new PerspectiveCamera(settings, 36, window, lens ? .2f : 0, 5.1f);
        Transform rasterFromScreen = Scale(8, -8, 1) * Translate(new Vector3f(1.5f, -1, 0));
        Transform cameraFromRaster = Inverse(Perspective(36, 1e-2f, 1000)) * Inverse(rasterFromScreen);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (Float time in new Float[] { 1.2f, 1.75f, 2.25f, 2.75f })
        {
            Interaction target = new(new Point3f(-1, -.75f, 5), time, (Medium?)null);
            var cs = camera.SampleWi(target, new Point2f(.25f, .625f), ref lambda)!.Value;
            Ray ray = cs.pLens.SpawnRay(-cs.wi);
            // v4 first interpolates, then applies the inverse point transform.
            // A single bit of the raster location can change a BDPT splat.
            Transform transform = ct.RenderFromCamera().Interpolate(time);
            Float t = (lens ? 5.1f : 1) / Dot(ray.d, transform.Apply(new Vector3f(0, 0, 1)));
            Point3f p = transform.ApplyInverse(ray.At(t));
            Assert.Equal(p, ct.CameraFromRender(ray.At(t), time));
            Point3f raster = cameraFromRaster.ApplyInverse(p);
            Assert.Equal(new Point2f(raster.x, raster.y), cs.pRaster);
        }
    }

    [Fact]
    public void PerspectiveFocusAndDensitiesFollowTheCamera()
    {
        var settings = Settings(new Bounds2i(new Point2i(20, 10), new Point2i(60, 30)), 1.5f, moving: true);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (Float radius in new Float[] { 0, .5f })
        {
            var camera = new PerspectiveCamera(settings, 90, Screen, radius, 4);
            CameraSample sample = Sample(new Point2f(40, 20), new Point2f(.75f, .5f));
            Point3f lens = new(radius / 2, 0, 0), focus = new(4, -2, 4);
            Float c = Normalize(focus - lens).z;
            Float pos = radius == 0 ? 1 : 1 / (Pi * Sqr(radius));
            Float dir = 1 / (12 * Pow(c, 3));
            RoundTrip(camera, sample, pos, dir, pos * dir / c, pos / c);

            var ray = camera.GenerateRayDifferential(sample, ref lambda)!.Value.ray;
            Assert.True(ray.hasDifferentials);
            Transform toCamera = settings.cameraTransform.CameraFromRender(ray.time);
            void Check(Point3f origin, Vector3f direction, Point3f target)
            {
                Point3f o = toCamera.Apply(origin);
                Vector3f d = toCamera.Apply(direction);
                Assert.True(Distance(o, lens) < Tolerance);
                Assert.True(d.z > 0 && Distance(o + d * ((4 - o.z) / d.z), target) < Tolerance * 4);
            }
            Check(ray.o, ray.d, focus);
            Check(ray.rxOrigin, ray.rxDirection, focus + new Vector3f((Float)16 / Resolution.x, 0, 0));
            Check(ray.ryOrigin, ray.ryDirection, focus - new Vector3f(0, (Float)12 / Resolution.y, 0));
        }
    }

    [Theory]
    [InlineData(1, 1)]
    [InlineData(1, 128)]
    [InlineData(16, 16)]
    public void MinimumFootprintRequiresACompleteLensProbe(int width, int height)
    {
        var settings = Settings(size: new Point2i(width, height));
        Image mask = new(PixelFormat.Float, new Point2i(512, 1), ["Y"]);
        mask.SetChannel(new Point2i(257, 0), 0, 1);
        var camera = new RealisticCamera(settings, [50, 5, 1.5f, 20, -50, 2, 1, 20, 0, 45, 0, 16], 2, 16, mask);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        int complete = 0, partial = 0;
        for (int i = 0; i < 512; ++i)
        {
            Float t = (Float)i / 511;
            var probe = Sample(new Point2f(t * width, t * height), new Point2f(.5f, .5f), .5f);
            var expected = camera.GenerateRayDifferential(probe, ref lambda);
            Assert.Equal(expected.HasValue, camera.TryGenerateRayDifferential(probe, ref lambda, out var ray));
            if (!expected.HasValue)
            {
                Assert.False(ray.weight.IsNonZero());
                continue;
            }
            Assert.Equal(expected.Value.ray.d, ray.ray.d);
            Assert.Equal(expected.Value.ray.hasDifferentials, ray.ray.hasDifferentials);
            Assert.False(ray.ray.HasNaN());
            if (ray.ray.hasDifferentials)
                ++complete;
            else
                ++partial;
        }

        camera.Approximate_dp_dxy(new Point3f(0, 0, 2), new Normal3f(0, 0, 1), .5f, 1,
                                  out Vector3f dx, out Vector3f dy);
        if (width == 1)
        {
            Assert.Equal(0, complete);
            Assert.Equal(height == 1 ? 16 : 0, partial);
            // A primary ray can still reach the film through this off-center opening.
            var center = Sample(new Point2f(.5f, .5f * height), new Point2f(257f / 512, .5f), .5f);
            var primary = camera.GenerateRayDifferential(center, ref lambda);
            Assert.True(primary.HasValue && !primary.Value.ray.hasDifferentials);
            Assert.Equal(default(Vector3f), dx);
            Assert.Equal(default(Vector3f), dy);
        }
        else
        {
            // The one incomplete probe has a smaller x value than any of the 15 pairs.
            Assert.Equal(15, complete);
            Assert.Equal(1, partial);
            Assert.InRange(FMath.Abs(dx.x - .059255f), 0, 4e-6f);
            Assert.InRange(FMath.Abs(dy.y + .059237f), 0, 4e-6f);
            Assert.True(Float.IsFinite(Length(dx)) && Float.IsFinite(Length(dy)));
        }
    }

    [Fact]
    public void CurvedLensAndMaskedStop()
    {
        var settings = Settings(new Bounds2i(new Point2i(16, 8), new Point2i(64, 32)));
        Image mask = new(PixelFormat.Float, new Point2i(32, 32), ["Y"]);
        for (int y = 8; y < 24; ++y)
            for (int x = 8; x < 24; ++x)
                mask.SetChannel(new Point2i(x, y), 0, y < 16 ? .5f : 2);
        var camera = new RealisticCamera(settings, [50, 5, 1.5f, 20, -50, 2, 1, 20, 0, 45, 0, 16], 2, 16, mask);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        camera.Approximate_dp_dxy(new Point3f(0, 0, 2), new Normal3f(0, 0, 1), .5f, 1,
                                  out Vector3f dx, out Vector3f dy);
        Assert.True(Float.IsFinite(Length(dx)) && Length(dx) > 0);
        Assert.True(Float.IsFinite(Length(dy)) && Length(dy) > 0);
        Float filmArea = Sqr(settings.film.Diagonal()) * 2 / 5;
        Float radius = (Float)50 / 1000, aperture = (Float)10 / 1000;
        Float h = radius - FMath.Sqrt(Sqr(radius) - Sqr(aperture));
        Float area = 2 * Pi * radius * h;
        foreach (CameraSample sample in new[] { Sample(new Point2f(32, 28), new Point2f(.9f, .5f)),
                                                Sample(new Point2f(53, 13), new Point2f(.52f, .68f), .75f) })
        {
            var cr = camera.GenerateRay(sample, ref lambda)!.Value;
            Ray ray = cr.ray;
            Assert.Equal(camera.SampleTime(sample.time), ray.time);
            Float z = FMath.Sqrt(Sqr(radius) - Sqr(ray.o.x) - Sqr(ray.o.y));
            Normal3f n = new(ray.o.x / radius, ray.o.y / radius, z / radius);
            Float cosine = Dot(n, ray.d);
            Assert.True(cosine > 0);
            Float we = camera.We(ray, ref lambda, out var raster)[0];
            Assert.True(Distance(sample.pFilm, raster) < Tolerance * Resolution.x);
            Near((sample.pFilm.y < 20 ? .5f : 2) / filmArea, we);
            camera.PDF_We(ray, out Float pos, out Float dir);
            Near(1 / area, pos);
            Assert.True(dir > 0);
            Near(dir, cr.pdfDir);
            Near(cr.weight[0], we * cosine / (pos * dir));

            // Invert the front cap's area sample independently of the rear pupil.
            Float scale = FMath.Sqrt(h * (radius + z));
            Point2f u = InvertUniformDiskConcentricSample(new Point2f(ray.o.x / scale, ray.o.y / scale));
            var cs = camera.SampleWi(Reference(ray, 2), u, ref lambda)!.Value;
            Assert.Equal(ray.time, cs.pLens.time);
            Assert.True(Distance(cs.pLens.p(), ray.o) < Tolerance * radius);
            Assert.True(Length(cs.pLens.n - n) < Tolerance);
            Assert.True(Length(cs.wi + ray.d) < Tolerance);
            Assert.True(Distance(cs.pRaster, sample.pFilm) < Tolerance * Resolution.x);
            Near(we, cs.Wi[0]);
            Near(dir, cs.pdfDir);
            Near(4 / (area * cosine), cs.pdf);
            Unsupported(camera, new Ray(ray.o, -ray.d, ray.time));
            Unsupported(camera, new Ray(ray.At(1), ray.d, ray.time));
        }

        // The diagonal ray goes through a corner of the square aperture.
        Interaction target = new(new Point3f(-.12f, -.12f, 2), .25f, (Medium?)null);
        var corner = camera.SampleWi(target, new Point2f(.75f, .75f), ref lambda)!.Value;
        Near(2 / filmArea, corner.Wi[0]);
        Assert.Null(camera.SampleWi(target, new Point2f(.85f, .85f), ref lambda));
        var outside = camera.GenerateRay(Sample(new Point2f(10, 20), new Point2f(.5f, .5f)), ref lambda)!.Value;
        Unsupported(camera, outside.ray);
    }

    [Fact]
    public void MovingFrontStopIncludesFilterFootprint()
    {
        var settings = Settings(moving: true);
        Image mask = new(PixelFormat.Float, new Point2i(256, 256), ["Y"]);
        for (int y = 0; y < 256; ++y)
            for (int x = 0; x < 256; ++x)
                mask.SetChannel(new Point2i(x, y), 0, x < 128 ? .5f : 2);
        var camera = new RealisticCamera(settings, [0, 2, 0, 16, 50, 5, 1.5f, 24, -50, 45, 1, 24], 2, 16, mask);
        var lambda = SampledWavelengths.SampleVisible(.5f);
        Float edge = .5f + .5f / FMath.Sqrt((Float)2) - (Float)2e-6;
        Point2f raster = default;
        Float importance = 0;
        foreach (Float time in new Float[] { .5f, .125f, .1875f, .25f, .375f, .625f })
        {
            Interaction target = new(settings.cameraTransform.RenderFromCamera(new Point3f(0, 0, 2), time), time, (Medium?)null);
            var cs = camera.SampleWi(target, new Point2f(edge, .5f), ref lambda)!.Value;
            Assert.Equal(time, cs.pLens.time);
            Assert.True(cs.pdfDir > 0);
            if (time == .5f)
            {
                importance = cs.Wi[0];
                raster = cs.pRaster;
                Assert.True(importance > 0);
            }
            Near(importance, cs.Wi[0]);
            Assert.True(Distance(cs.pRaster, raster) < Tolerance * Resolution.x);
            Assert.Null(camera.SampleWi(target, new Point2f(.95f, .5f), ref lambda));
        }

        // The radial exit pupil interpolation must agree on bin boundaries.
        Float diagonal = FMath.Sqrt((Float)(Resolution.x * Resolution.x + Resolution.y * Resolution.y));
        for (int i = 1; i <= 57; ++i)
        {
            Point2f pixel = new(Resolution.x / 2 + diagonal * i / 128, Resolution.y / 2);
            var cr = camera.GenerateRay(Sample(pixel, new Point2f(.6f, .5f)), ref lambda)!.Value;
            Ray ray = cr.ray;
            Vector3f w = settings.cameraTransform.CameraFromRender(ray.d, ray.time);
            camera.PDF_We(ray, out Float pos, out Float dir);
            Assert.True(pos * dir > 0);
            Near(cr.weight[0], camera.We(ray, ref lambda)[0] * w.z / (pos * dir));
        }
    }

    [Fact]
    public void MovingConcaveFrontCachesEdgeRayDensity()
    {
        var settings = Settings(moving: true);
        var camera = new RealisticCamera(settings, [-100, 5, 1.5f, 24, -35, 2, 1, 24, 0, 45, 0, 16], 2, 16, new Image());
        var lambda = SampledWavelengths.SampleVisible(.5f);
        Float r = (Float).1, aperture = (Float).012;
        Float area = 2 * Pi * r * (r - FMath.Sqrt(Sqr(r) - Sqr(aperture)));
        var ct = settings.cameraTransform;
        foreach (Float time in new Float[] { .125f, .375f, .625f })
        {
            Interaction target = new(ct.RenderFromCamera(new Point3f(0, 0, 2), time), time, (Medium?)null);
            var cs = camera.SampleWi(target, new Point2f(.75f, .5f), ref lambda)!.Value;
            Point3f p = ct.CameraFromRender(cs.pLens.p(), time);
            Normal3f n = ct.CameraFromRender(cs.pLens.n, time);
            Assert.True(p.x > 0 && n.z > 0);
            Assert.True(FMath.Abs(n.x + p.x / r) < Tolerance);
            Float cosine = Dot(cs.pLens.n, -cs.wi);
            Assert.True(cosine > 0);
            Near(DistanceSquared(target.p(), cs.pLens.p()) / (area * cosine), cs.pdf);
            camera.PDF_We(cs.pLens.SpawnRay(-cs.wi), out Float pos, out Float dir);
            Near(1 / area, pos);
            Assert.True(dir > 0);
        }

        // The last transmitted ray must retain its density across a moving
        // camera's round trip to render space, even right at the rear stop.
        CameraSample edge = Sample(new Point2f(40, 20), new Point2f(.5f, .5f), 0);
        Float lo = .5f, hi = 1;
        while (true)
        {
            Float u = (lo + hi) / 2;
            if (u == lo || u == hi)
                break;
            edge.pLens.x = u;
            if (camera.GenerateRay(edge, ref lambda).HasValue)
                lo = u;
            else
                hi = u;
        }
        Assert.True(lo > .5f && hi < 1);
        edge.pLens.x = lo;
        Float filmArea = Sqr(settings.film.Diagonal()) * 2 / 5;
        foreach (Float time in new Float[] { 0, .125f, .25f, .5f, .75f, .875f, 1 })
        {
            edge.time = time;
            var cr = camera.GenerateRayDifferential(edge, ref lambda)!.Value;
            var ray = cr.ray;
            Point3f p = ct.CameraFromRender(ray.o, ray.time);
            Normal3f n = new(-p.x / r, -p.y / r, SafeSqrt(1 - (Sqr(p.x) + Sqr(p.y)) / Sqr(r)));
            Float cosine = Dot(n, Normalize(ct.CameraFromRender(ray.d, ray.time)));
            Assert.True(cosine > 0 && cr.weight[0] > 0);
            Near(area * cosine / (filmArea * cr.weight[0]), cr.pdfDir);
        }
    }

    [Fact]
    public void SplatScaleAndStrategyFilmUseTheOriginalCropAndFilter()
    {
        Film source = Settings(new Bounds2i(new Point2i(20, 10), new Point2i(60, 30)), 2).film;
        Film copy = RGBFilm.CreateMatching(source, "strategy.exr");
        Assert.Equal(source.FullResolution(), copy.FullResolution());
        Assert.Equal(source.PixelBounds(), copy.PixelBounds());
        Assert.Same(source.GetFilter(), copy.GetFilter());
        Assert.Same(source.GetPixelSensor(), copy.GetPixelSensor());
        Assert.Equal(4, Bdpt.CameraSplatScale(copy, copy.PixelBounds().Area()));
        Assert.Equal((Float)3200 / (43 * 23), Bdpt.CameraSplatScale(copy, copy.SampleBounds().Area()));
    }

    [Fact]
    public void MltRoundsOneContinuousBudgetAndSplitsItWithoutOverflow()
    {
        foreach (var (area, count, total) in new[] { ((Float).375, 1, 1), ((Float)1.875, 1, 2), ((Float)1.875, 8, 15) })
        {
            Assert.Equal(total, MLTIntegrator.MutationBudget(area, count, out Float density));
            Assert.Equal(total / area, density);
        }
        foreach (Float area in new Float[] { 0, Float.NaN, Float.PositiveInfinity, Float.MaxValue })
            Assert.Throws<FatalErrorException>(() => MLTIntegrator.MutationBudget(area, 1, out _));
        foreach (long total in new[] { 2, 15, long.MaxValue - 4095 })
            foreach (int chains in new[] { 1, 7, int.MaxValue })
                foreach (int i in new[] { 0, chains / 2, chains - 1 })
                {
                    long count = (long)(((Int128)i + 1) * total / chains - (Int128)i * total / chains);
                    Assert.Equal(count, MLTIntegrator.ChainMutations(total, chains, i));
                }
    }

    [Theory]
    [InlineData("maxdepth", -1)]
    [InlineData("bootstrapsamples", 0)]
    [InlineData("chains", 0)]
    [InlineData("mutationsperpixel", 0)]
    public void MltRejectsInvalidSettingsAtTheirSource(string name, int value)
    {
        FileLoc loc = new("scene.pbrt") { line = 17, column = 5 };
        ParsedParameter p = new(loc) { type = "integer", name = name, ints = [value] };
        var parameters = new ParameterDictionary([p], RGBColorSpace.sRGB);
        var camera = new OrthographicCamera(Settings(), Screen, 0, 4);
        var error = Assert.Throws<FatalErrorException>(() => MLTIntegrator.Create(parameters, camera, null, [], loc));
        Assert.Contains("scene.pbrt:17:5", error.Message);
        Assert.Contains($"MLT {name} must be", error.Message);
    }
}
