// SPDX-License-Identifier: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class WavefrontTraversalTests
{
    private static readonly SampledWavelengths Lambda = SampledWavelengths.SampleUniform(.25f);
    private static readonly Vector3f Forward = new(0, 0, 1);
    private const string Panel = """
        NamedMaterial "panel"
        Shape "trianglemesh" "point3 P" [-1 -1 2 1 -1 2 0 1 2] "integer indices" [0 1 2]
        """;
    private const string Boundary = """
        Material "interface"
        Shape "trianglemesh" "point3 P" [-1 -1 1 1 -1 1 0 1 1] "integer indices" [0 1 2]
        """;

    private static WavefrontAggregate Build(bool tiled, string geometry, out Material panel)
    {
        BasicScene scene = new();
        ParseString(new BasicSceneBuilder(scene), $$"""
            WorldBegin
            MakeNamedMaterial "panel" "string type" "diffuse"
            {{geometry}}
            """);
        NamedTextures textures = scene.CreateTextures();
        Dictionary<string, Material?> named = [];
        List<Material?> materials = [];
        scene.CreateMaterials(textures, named, materials);
        panel = named["panel"]!;
        return tiled ? new DirectCPUAggregate(scene, textures, [], [], named, materials)
                     : new CPUAggregate(scene, textures, [], [], named, materials);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ClosestHitRoutesSurfaceVolumeAndEscapeSeparately(bool tiled)
    {
        WavefrontAggregate tree = Build(tiled, Panel, out var material);
        Assert.Equal(2, tree.Bounds().pMin.z);
        ConstantSpectrum zero = new(0);
        HomogeneousMedium medium = new(zero, zero, 1, zero, 0, 0);
        RayQueue rays = new(4), next = new(4);
        EscapedRayQueue escaped = new(4);
        HitAreaLightQueue lights = new(4);
        MaterialEvalQueue basic = new(4), universal = new(4);
        MediumSampleQueue volume = new(4);
        for (int i = 0; i < 4; ++i)
        {
            Ray ray = new(new Point3f(i % 2 == 0 ? 0 : 4, 0, 0), Forward, .625f, i < 2 ? null : medium);
            rays.PushCameraRay(ray, Lambda, i);
        }
        tree.IntersectClosest(rays, escaped, lights, basic, universal, volume, next);
        Assert.Equal(1, basic.Size());
        Assert.Same(material, basic[0].material);
        Assert.Equal(0, basic[0].pixelIndex);
        Assert.Equal(.625f, basic[0].time);
        Assert.Equal(new Point3f(0, 0, 2), new Point3f(basic[0].pi));
        Assert.Equal(1, escaped.Size());
        Assert.Equal(1, escaped[0].pixelIndex);
        Assert.Equal(2, volume.Size());
        // Parallel queue insertion may reorder the two rays.
        int hit = volume[0].pixelIndex == 2 ? 0 : 1;
        Assert.Equal(2, volume[hit].pixelIndex);
        Assert.Equal(2, volume[hit].tMax);
        Assert.Same(material, volume[hit].material);
        Assert.Equal(3, volume[1 - hit].pixelIndex);
        Assert.Equal(Infinity, volume[1 - hit].tMax);
        Assert.Same(medium, volume[1 - hit].ray.medium);
        Assert.Equal(0, lights.Size());
        Assert.Equal(0, universal.Size());
        Assert.Equal(0, next.Size());
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void BoundaryPreservesShutterDepthAndPixelOnRequeue(bool tiled)
    {
        WavefrontAggregate tree = Build(tiled, Boundary + "\n" + Panel, out var material);
        RayQueue rays = new(1), next = new(1);
        rays.PushCameraRay(new Ray(default, Forward, .75f), Lambda, 7);
        rays[0].depth = 3;
        rays[0].etaScale = 2;
        rays[0].beta = new SampledSpectrum(.25f);
        MaterialEvalQueue basic = new(1);
        tree.IntersectClosest(rays, null, new(1), basic, new(1), null, next);
        Assert.Equal(0, basic.Size());
        Assert.Equal(1, next.Size());
        Assert.Equal(3, next[0].depth);
        Assert.Equal(7, next[0].pixelIndex);
        Assert.Equal(2, next[0].etaScale);
        Assert.Equal(rays[0].beta, next[0].beta);
        Assert.Equal(.75f, next[0].ray.time);
        Assert.Equal(Forward, next[0].ray.d);
        Assert.True(next[0].ray.o.z > 1 && next[0].ray.o.z < 2);

        rays.Reset();
        tree.IntersectClosest(next, null, new(1), basic, new(1), null, rays);
        Assert.Equal(0, rays.Size());
        Assert.Equal(1, basic.Size());
        Assert.Same(material, basic[0].material);
        Assert.Equal(3, basic[0].depth);
        Assert.Equal(7, basic[0].pixelIndex);
        Assert.Equal(new SampledSpectrum(.25f), basic[0].beta);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void ShadowSegmentsRespectTheirEndpointAndPreviousContributions(bool tiled)
    {
        WavefrontAggregate tree = Build(tiled, Panel, out _);
        ShadowRayQueue shadows = new(3);
        for (int i = 0; i < 3; ++i)
            shadows.Push(new ShadowRayWorkItem
            {
                ray = new Ray(new Point3f(i == 2 ? 4 : 0, 0, 0), Forward, .5f),
                tMax = i == 0 ? 1.5f : 3, pixelIndex = i, lambda = Lambda,
                Ld = new SampledSpectrum(6), r_u = new SampledSpectrum(2), r_l = new SampledSpectrum(1)
            });
        PixelSampleState pixels = new(3);
        Array.Fill(pixels.L, new SampledSpectrum(.25f));
        tree.IntersectShadow(shadows, pixels);
        Assert.Equal(new SampledSpectrum(2.25f), pixels.L[0]);
        Assert.Equal(new SampledSpectrum(.25f), pixels.L[1]);
        Assert.Equal(new SampledSpectrum(2.25f), pixels.L[2]);

        // With no medium, transmittance is 1 or 0 just like visibility.
        tree.IntersectShadowTr(shadows, pixels);
        Assert.Equal(new SampledSpectrum(4.25f), pixels.L[0]);
        Assert.Equal(new SampledSpectrum(.25f), pixels.L[1]);
        Assert.Equal(new SampledSpectrum(4.25f), pixels.L[2]);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void SubsurfaceProbeRejectsHitsOutsideItsSegment(bool tiled)
    {
        WavefrontAggregate tree = Build(tiled, Boundary + "\n" + Panel, out var panel);
        SubsurfaceScatterQueue probes = new(3);
        foreach (int end in new[] { 3, 1, 0 })
            probes.Push(new SubsurfaceScatterWorkItem
            {
                p0 = default, p1 = new Point3f(0, 0, end), material = panel,
                reservoirPDF = -1, time = .125f
            });
        tree.IntersectOneRandom(probes);
        Assert.Equal(1, probes[0].reservoirPDF);
        Assert.Equal(new Point3f(0, 0, 2), new Point3f(probes[0].ssi.pi));
        Assert.Equal(0, probes[1].reservoirPDF);
        Assert.Equal(0, probes[2].reservoirPDF);
    }
}
