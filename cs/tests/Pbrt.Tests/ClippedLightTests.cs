// SPDX-License-Identifier: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class ClippedLightTests
{
    private static readonly Transform Id = new();

    private static void Near(double expected, Float actual, double tolerance = 2e-6) =>
        Assert.InRange(Math.Abs(expected - actual), 0, tolerance);

    private static IEnumerable<Point2f> Grid(int n)
    {
        for (int y = 0; y < n; ++y)
            for (int x = 0; x < n; ++x)
                yield return new Point2f((x + .5f) / n, (y + .5f) / n);
    }

    [Fact]
    public void AnnularSectorUsesSquaredRadiusAndAzimuth()
    {
        Disk disk = new(Id, Id, true, 2, 3, 1, 180);
        ShapeSampleContext ctx = new(new Point3f(0, 0, -2), default, default, .25f);
        Near(4 * Math.PI, disk.Area());
        foreach (Point2f u in Grid(8))
        {
            Assert.True(disk.TrySample(u, out ShapeSample area));
            Assert.True(disk.TrySample(ctx, u, out ShapeSample solid));
            double r2 = 1 + 8 * u.x, r = Math.Sqrt(r2);
            Point3f p = area.intr.p();
            Near(r * Math.Cos(Math.PI * u.y), p.x);
            Near(r * Math.Sin(Math.PI * u.y), p.y);
            Assert.Equal(2, p.z);
            Assert.Equal(new Normal3f(0, 0, -1), area.intr.n);
            Assert.Equal(p, solid.intr.p());
            Assert.Equal(ctx.time, solid.intr.time);
            Near(u.y, area.intr.uv.x);
            Near((3 - r) / 2, area.intr.uv.y);
            Near(1 / (4 * Math.PI), area.pdf, 1e-7);
            Assert.Equal(area.pdf, disk.PDF(area.intr));
            double pdf = Math.Pow(16 + r2, 1.5) / (16 * Math.PI);
            Near(pdf, solid.pdf, 5e-6);
            Near(pdf, disk.PDF(ctx, Normalize(p - ctx.p())), 5e-6);
        }
        Assert.Equal(0, disk.PDF(ctx, new Vector3f(0, 0, 1)));
        Assert.Equal(0, disk.PDF(ctx, Normalize(new Vector3f(0, -2, 4))));

        Disk ring = new(Id, Id, false, 0, 3, 1, 360);
        Disk quarter = new(Id, Id, false, 0, 3, 0, 90);
        Assert.Equal(new Point3f(1, 0, 0), ring.Sample(new Point2f(0, 0))!.Value.intr.p());
        Assert.Equal(new Point3f(3, 0, 0), ring.Sample(new Point2f(1, 0))!.Value.intr.p());
        Assert.Equal(new Point2f(0, 1), quarter.Sample(new Point2f(0, .75f))!.Value.intr.uv);
        Assert.Equal(new Point2f(1, 0), quarter.Sample(new Point2f(1, 1))!.Value.intr.uv);
    }

    [Fact]
    public void ClippedSphereAreaAndInteriorDensity()
    {
        Sphere sphere = new(Id, Id, true, 2, -1, .5f, 180);
        ShapeSampleContext ctx = new(new Point3f(), default, default, .75f);
        Near(3 * Math.PI, sphere.Area());
        foreach (Point2f u in Grid(8))
        {
            Assert.True(sphere.TrySample(u, out ShapeSample area));
            Assert.True(sphere.TrySample(ctx, u, out ShapeSample solid));
            double z = .5 - 1.5 * u.x, r = Math.Sqrt(4 - z * z);
            Point3f p = area.intr.p();
            Near(r * Math.Cos(Math.PI * u.y), p.x);
            Near(r * Math.Sin(Math.PI * u.y), p.y);
            Near(z, p.z);
            Assert.Equal(p, solid.intr.p());
            Assert.Equal(ctx.time, solid.intr.time);
            Vector3f wi = Normalize(p - ctx.p());
            Near(-1, Dot(solid.intr.n, wi));
            Near(u.y, area.intr.uv.x);
            Near((Math.Acos(z / 2) - Math.Acos(-.5)) / (Math.Acos(.25) - Math.Acos(-.5)), area.intr.uv.y);
            Near(1 / (3 * Math.PI), area.pdf, 1e-7);
            Assert.Equal(area.pdf, sphere.PDF(area.intr));
            Near(4 / (3 * Math.PI), solid.pdf);
            Near(4 / (3 * Math.PI), sphere.PDF(ctx, wi));
        }
        Assert.Equal(0, sphere.PDF(ctx, new Vector3f(0, -1, 0)));
        Assert.Equal(0, sphere.PDF(ctx, new Vector3f(0, 0, 1)));
        Near(1, sphere.Sample(new Point2f(0, 1))!.Value.intr.uv.y);
        Near(0, sphere.Sample(new Point2f(1, 0))!.Value.intr.uv.y);
        Sphere cap = new(Id, Id, false, 2, 0, 2, 90);
        ShapeSample pole = cap.Sample(new Point2f(0, .75f))!.Value;
        Assert.Equal(new Point3f(0, 0, 2), pole.intr.p());
        Assert.Equal(new Point2f(0, 1), pole.intr.uv);
    }

    [Fact]
    public void SurfaceAndOffsetOriginsSelectTheActualHit()
    {
        Sphere sphere = new(Id, Id, false, 1, -.5f, .5f, 180);
        ShapeSampleContext surface = new(new Point3f(1, 0, 0), default, default, .5f);
        Assert.Null(sphere.Sample(surface, new Point2f(.5f, 0)));
        Assert.Equal(0, sphere.PDF(surface, new Vector3f(1, 0, 0)));
        Assert.True(sphere.TrySample(surface, new Point2f(.5f, .5f), out ShapeSample across));
        Near(2 * Math.Sqrt(2) / Math.PI, across.pdf);
        Near(across.pdf, sphere.PDF(surface, Normalize(new Vector3f(-1, 1, 0))));

        ShapeSampleContext displaced = new(new Point3fi(new Point3f(0, -3, 0), new Vector3f(.125f, 0, 0)),
                                           new Normal3f(1, 0, 0), default, .375f);
        Assert.True(sphere.TrySample(displaced, new Point2f(0, .25f), out ShapeSample sampled));
        Near(.125, sampled.intr.p().x);
        Near(Math.Sqrt(1 - .125 * .125), sampled.intr.p().y);
        Near(sampled.pdf, sphere.PDF(displaced, new Vector3f(0, 1, 0)));
        Assert.Equal(displaced.time, sampled.intr.time);
    }

    [Fact]
    public void ExteriorConeKeepsFirstSurvivingRootWithoutResampling()
    {
        Transform shift = Translate(new Vector3f(2, -3, 4)), inv = Inverse(shift);
        Sphere band = new(shift, inv, true, 1, -.5f, .5f, 180);
        Sphere full = new(shift, inv, true, 1, -1, 1, 360);
        ShapeSampleContext below = new(new Point3f(2, -6, 4), default, default, .625f);
        Assert.True(band.TrySample(below, new Point2f(0, .125f), out ShapeSample far));
        Near(0, Distance(far.intr.p(), new Point3f(2, -2, 4)), 3e-6);
        Near(-1, far.intr.n.y);
        Near(.5, far.intr.uv.x);
        Near(.5, far.intr.uv.y);
        Near(1 / (2 * Math.PI * (1 - Math.Sqrt(8.0 / 9))), far.pdf, 4e-6);

        ShapeSampleContext pole = new(new Point3f(2, -3, 7), default, default, .625f);
        Assert.Null(band.Sample(pole, new Point2f(0, .75f)));
        Assert.Equal(0, band.PDF(pole, new Vector3f(0, 0, -1)));
        int accepted = 0;
        foreach (Point2f u in Grid(16))
        {
            Assert.True(full.TrySample(below, u, out ShapeSample proposal));
            Vector3f wi = Normalize(proposal.intr.p() - below.p());
            bool hit = band.TryIntersect(below.SpawnRay(wi), Infinity, out ShapeIntersection intersection);
            Assert.Equal(hit, band.TrySample(below, u, out ShapeSample sample));
            if (!hit)
            {
                Assert.Equal(0, band.PDF(below, wi));
                continue;
            }
            ++accepted;
            Near(0, Distance(sample.intr.p(), intersection.intr.p()), 2e-5);
            Assert.Equal(below.time, sample.intr.time);
            Assert.Equal(proposal.pdf, sample.pdf);
            Near(sample.pdf, band.PDF(below, wi), 5e-6);
        }
        Assert.InRange(accepted, 1, 255);
    }

    [Fact]
    public void ZeroAreaHasNoPositionDensity()
    {
        Shape[] shapes = [new Disk(Id, Id, false, 0, 2, 2, 180), new Disk(Id, Id, false, 0, 2, 1, 0),
                          new Sphere(Id, Id, false, 1, 0, 0, 360), new Sphere(Id, Id, false, 1, -1, 1, 0)];
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.5f);
        Interaction intr = new(new Point3fi(new Point3f(1, 0, 0)), new Normal3f(1, 0, 0));
        Point2f u = new(.5f, .5f);
        foreach (Shape shape in shapes)
        {
            Assert.Equal(0, shape.Area());
            Assert.Null(shape.Sample(u));
            Assert.Equal(0, shape.PDF(intr));
            DiffuseAreaLight light = new(Id, default, new ConstantSpectrum(1), 1, shape, null, new Image(), null, false);
            Assert.Null(light.SampleLe(u, u, ref lambda, 0));
            light.PDF_Le(intr, new Vector3f(1, 0, 0), out Float pos, out _);
            Assert.Equal(0, pos);
            foreach (int z in new[] { 0, 3 })
            {
                ShapeSampleContext ctx = new(new Point3f(0, 0, z), default, default, 0);
                Vector3f wi = new(0, 0, -1);
                Assert.Null(shape.Sample(ctx, u));
                Assert.Equal(0, shape.PDF(ctx, wi));
                LightSampleContext receiver = new(ctx.pi, default, default);
                Assert.Null(light.SampleLi(receiver, u, lambda, false));
                Assert.Equal(0, light.PDF_Li(receiver, wi));
            }
        }
    }

    [Fact]
    public void CompleteShapesKeepOriginalSampleSequence()
    {
        Disk disk = new(Id, Id, false, 1, 3, 0, 360);
        Sphere sphere = new(Id, Id, false, 3, -3, 3, 360);
        foreach (Point2f u in new Point2f[] { new(0, 0), new(.25f, .75f), new(.5f, .5f),
                                               new(.625f, .5f), new(.75f, .875f) })
        {
            Assert.True(disk.TrySample(u, out ShapeSample d));
            Assert.True(sphere.TrySample(u, out ShapeSample s));
            Point2f pd = SampleUniformDiskConcentric(u);
            Assert.Equal(new Point3f(3 * pd.x, 3 * pd.y, 1), d.intr.p());
            Point3f p = new Point3f() + 3 * SampleUniformSphere(u);
            p *= 3 / Distance(p, new Point3f());
            Point3fi expected = Id.Apply(new Point3fi(p, Gamma(5) * Abs(new Vector3f(p))));
            Assert.Equal(new Point3f(expected), s.intr.p());
            Assert.Equal(expected.Error(), s.intr.pi.Error());
            Assert.Equal(Normalize(new Normal3f(p.x, p.y, p.z)), s.intr.n);
            Assert.Equal(1 / (9 * Pi), d.pdf);
            Assert.Equal(1 / (36 * Pi), s.pdf);
        }
    }

    [Fact]
    public void ClippedAreaLightsEmitOnlyFromTheirSurface()
    {
        Shape[] shapes = [new Disk(Id, Id, false, 0, 3, 1, 180), new Sphere(Id, Id, true, 1, -.5f, .5f, 180)];
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (Shape shape in shapes)
        {
            DiffuseAreaLight light = new(Id, default, new ConstantSpectrum(1), 2, shape, null, new Image(), null, false);
            foreach (Point2f u in new Point2f[] { new(.125f, .875f), new(.5f, .5f) })
            {
                LightLeSample? le = light.SampleLe(u, new Point2f(.5f, .5f), ref lambda, .625f);
                Assert.True(le.HasValue && le.Value.intr.HasValue);
                Interaction intr = le.Value.intr.Value;
                Point3f p = intr.p();
                Assert.True(p.y > 0);
                Near(u.y, intr.uv.x);
                if (shape is Disk)
                {
                    Assert.Equal(0, p.z);
                    Near(1 + 8 * u.x, p.x * p.x + p.y * p.y);
                }
                else
                {
                    Near(.5 - u.x, p.z);
                    Near(1, Distance(p, new Point3f()));
                }
                Assert.Equal(.625f, le.Value.ray.time);
                Near(1, Dot(intr.n, le.Value.ray.d));
                Assert.Equal(1 / shape.Area(), le.Value.pdfPos);
                light.PDF_Le(intr, le.Value.ray.d, out Float pos, out Float dir);
                Assert.Equal(pos, le.Value.pdfPos);
                Near(InvPi, dir);
                Near(dir, le.Value.pdfDir);
                Assert.Equal(2, le.Value.L[0]);
            }
            LightSampleContext ctx = new(shape is Disk ? new Point3f(0, 0, 3) : new Point3f(0, -3, 0),
                                         default, default);
            Point2f sample = shape is Disk ? new Point2f(.5f, .5f) : new Point2f(0, .25f);
            Assert.True(light.TrySampleLi(ctx, sample, lambda, false, out LightLiSample li));
            Near(shape is Disk ? Math.Sqrt(5) : 1, li.pLight.p().y);
            Assert.Equal(2, li.L[0]);
            Near(light.PDF_Li(ctx, li.wi), li.pdf, 5e-6);
            LightSampleContext above = new(new Point3f(0, 0, 3), default, default);
            Assert.Equal(0, light.PDF_Li(above, new Vector3f(0, 0, -1)));
        }
    }
}
