// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class WavefrontMixTests
{
    [Fact]
    public void NestedImageAmountUsesGeometricFootprint()
    {
        Point2i res = new(8, 8);
        FilmBaseParameters film = new(res, new Bounds2i(default, res), new BoxFilter(new Vector2f(.5f, .5f)),
                                      35, PixelSensor.CreateDefault(), "test.exr");
        CameraBaseParameters settings = new()
        {
            film = new RGBFilm(film, RGBColorSpace.sRGB, writeFP16: false),
            cameraTransform = new CameraTransform()
        };
        OrthographicCamera camera = new(settings, new Bounds2f(new Point2f(-1, -1), new Point2f(1, 1)), 0, 4);

        // Match the v4 test: a black texel in a white image, behind a constant mix.
        Image image = new(PixelFormat.Float, new Point2i(4, 4), ["R", "G", "B"]);
        for (int y = 0; y < 4; ++y)
            for (int x = 0; x < 4; ++x)
                for (int c = 0; c < 3; ++c)
                    image.SetChannel(new Point2i(x, y), c, (x == 0 && y == 0) ? 0 : 1);
        string filename = Path.Combine(Path.GetTempPath(), Guid.NewGuid() + ".pfm");
        bool saved = Util.Options.disableTextureFiltering;
        try
        {
            Assert.True(image.Write(filename));
            FloatImageTexture amount = new(new UVMapping(), filename, new() { filter = FilterFunction.Trilinear },
                                           WrapMode.Repeat, 2, false, ColorEncoding.Linear);
            DiffuseMaterial diffuse = new(new SpectrumConstantTexture(new ConstantSpectrum(1)), null, null);
            MixMaterial inner = new([null!, diffuse], amount, 1, 2);
            MixMaterial outer = new([null!, inner], new FloatConstantTexture(1), 3, 4);
            SurfaceInteraction si = new()
            {
                material = outer, pi = new Point3fi(new Point3f(0, 0, 2)), time = .25f,
                wo = new Vector3f(0, 0, -1), n = new Normal3f(0, 0, 1), uv = new Point2f(.125f, .875f),
                dpdu = new Vector3f(.125f, 0, 0), dpdv = new Vector3f(0, .125f, 0),
                shading = new() { n = new Normal3f(1, 0, 0), dpdu = new Vector3f(0, 128, 0), dpdv = new Vector3f(0, 0, 128) }
            };
            MediumSampleWorkItem w = new()
            {
                material = si.material, pi = si.pi, wo = si.wo, n = si.n, uv = si.uv,
                dpdu = si.dpdu, dpdv = si.dpdv, ns = si.shading.n, dpdus = si.shading.dpdu,
                dpdvs = si.shading.dpdv
            };
            w.ray.time = si.time;
            foreach (bool disabled in new[] { false, true })
            {
                Util.Options.disableTextureFiltering = disabled;
                WavefrontMixFilter mix = new(camera, 4);
                si.ComputeDifferentials(default, camera, 4);
                Material? reference = inner.ChooseMaterial(new UniversalTextureEvaluator(), si);
                Assert.Same(disabled ? null : diffuse, reference);
                si.dudx = si.dvdy = disabled ? 1 : 0;
                Assert.Same(reference, mix.Resolve(in si));
                Assert.Same(reference, mix.Resolve(in w));
            }
        }
        finally
        {
            Util.Options.disableTextureFiltering = saved;
            File.Delete(filename);
        }
    }
}
