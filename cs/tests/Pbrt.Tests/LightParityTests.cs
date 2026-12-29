// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class LightParityTests
{
    private static Image White(PixelFormat format = PixelFormat.Float, int size = 1)
    {
        Image image = new(format, new Point2i(size, size), ["R", "G", "B"]);
        for (int y = 0; y < size; ++y)
            for (int x = 0; x < size; ++x)
                for (int c = 0; c < 3; ++c)
                    image.SetChannel(new Point2i(x, y), c, 1);
        return image;
    }

    [Fact]
    public void PointSourcesScaleIntensityBeforeInverseSquareFalloff()
    {
        ConstantSpectrum intensity = new(1.237f);
        Float scale = 1.357f;
        Image map = new(PixelFormat.Float, new Point2i(1, 1), ["Y"]);
        map.SetChannel(default, 0, .713f);
        PointLight point = new(new Transform(), default, intensity, scale);
        SpotLight spot = new(new Transform(), default, intensity, scale, 45, 30);
        GoniometricLight gonio = new(new Transform(), default, intensity, scale, map);
        var lambda = SampledWavelengths.SampleUniform(.25f);
        Float emitted = scale * intensity.Sample(lambda)[0];
        Float measured = emitted * map.GetChannel(default, 0);
        for (int i = 1; i < 16; ++i)
        {
            Point3f p = new(.125f, .25f, .65f + i * .17f);
            LightSampleContext ctx = new(new Point3fi(p), default, default);
            Float d2 = DistanceSquared(p, default);
            foreach (Light light in new Light[] { point, spot, gonio })
            {
                Assert.True(light.TrySampleLi(ctx, default, lambda, false, out LightLiSample li));
                Assert.Equal((light == gonio ? measured : emitted) / d2, li.L[0]);
            }
        }
        var le = gonio.SampleLe(new Point2f(.23f, .35f), default, ref lambda, 0);
        Assert.True(le.HasValue);
        Assert.Equal(measured, le.Value.L[0]);
    }

    [Fact]
    public void InfiniteLightEndpointsUseRoundedOffset()
    {
        Transform t = RotateX(6.125f) * RotateY(13.5f);
        Light[] lights = [new DistantLight(t, new ConstantSpectrum(1), 1),
                          new UniformInfiniteLight(t, new ConstantSpectrum(1), 1),
                          new ImageInfiniteLight(t, White(), RGBColorSpace.sRGB, 1, "unit"),
                          new PortalImageInfiniteLight(t, White(), RGBColorSpace.sRGB, 1, "unit",
                              [new(-2, -2, 3), new(-2, 2, 3), new(2, 2, 3), new(2, -2, 3)])];
        Bounds3f bounds = new(new Point3f(-3.21f, -4.62f, -5.06f), new Point3f(2.91f, 3.12f, 4.87f));
        bounds.BoundingSphere(out _, out Float radius);
        var lambda = SampledWavelengths.SampleUniform(.25f);
        foreach (Light light in lights)
        {
            light.Preprocess(bounds);
            for (int i = 1; i < 16; ++i)
            {
                Point3f p = new(.131f * i, .147f, .053f * i);
                LightSampleContext ctx = new(new Point3fi(p), default, default);
                Assert.True(light.TrySampleLi(ctx, new Point2f(i / 16f, .43f), lambda, false, out LightLiSample li));
                Vector3f offset = li.wi * (2 * radius);
                Assert.Equal(p + offset, li.pLight.p());
            }
        }
    }

    [Fact]
    public void ImageLightKeepsDecodedBytePrecisionAndSpectralScale()
    {
        foreach (ColorEncoding encoding in new[] { ColorEncoding.Linear, ColorEncoding.sRGB })
        {
            Image image = new(new byte[] { 17, 98, 143 }, new Point2i(1, 1), ["R", "G", "B"], encoding);
            RGB rgb = new(image.GetChannel(default, 0), image.GetChannel(default, 1), image.GetChannel(default, 2));
            var lambda = SampledWavelengths.SampleUniform(.25f);
            var spectrum = new RGBIlluminantSpectrum(RGBColorSpace.sRGB, rgb).Sample(lambda);
            foreach (Float scale in new Float[] { 1, 1.357f })
            {
                ImageInfiniteLight light = new(new Transform(), image, RGBColorSpace.sRGB, scale, "unit");
                light.Preprocess(new Bounds3f(new Point3f(-1, 0, 0), new Point3f(1, 0, 0)));
                Point2f uv = new(.23f, .35f);
                Assert.True(light.TrySampleLi(default, uv, lambda, false, out LightLiSample li));
                var le = light.SampleLe(uv, new Point2f(.5f, .5f), ref lambda, .375f);
                Assert.True(le.HasValue);
                SampledSpectrum expected = scale * spectrum;
                Assert.Equal(expected, li.L);
                Assert.Equal(expected, le.Value.L);
                Assert.Equal(expected, light.Le(new Ray(default, new Vector3f(0, 0, 1)), lambda));
                Assert.Equal(4 * Pi * Pi * scale * spectrum, light.Phi(lambda));
            }
        }
    }

    [Fact]
    public void ConstantHalfImageKeepsUniformCompensatedDensity()
    {
        ImageInfiniteLight light = new(new Transform(), White(PixelFormat.Half, 8), RGBColorSpace.sRGB, 1, "unit");
        var lambda = SampledWavelengths.SampleUniform(.25f);
        foreach (bool compensated in new[] { false, true })
        {
            Assert.True(light.TrySampleLi(default, new Point2f(.23f, .35f), lambda, compensated, out LightLiSample li));
            Assert.Equal(1 / (4 * Pi), li.pdf);
            Assert.Equal(li.pdf, light.PDF_Li(default, li.wi, compensated));
        }
    }

    [Fact]
    public void ProjectionAreaAndDensity()
    {
        // MPFR reference for 4 tan^2(Radians(fov) / 2), rounded after each Float operation.
        (Float fov, Float area)[] cases =
#if PBRT_FLOAT_AS_DOUBLE
            [(87.05493421739538, 3.6090582781471054), (144, 37.8885438199983)];
#else
            [(144, 37.888553619384766f), (90.012f, 4.001676559448242f)];
#endif
        var lambda = SampledWavelengths.SampleVisible(.5f);
        foreach (var (fov, area) in cases)
        {
            ProjectionLight light = new(new Transform(), default, White(), RGBColorSpace.sRGB, 1, fov);
            var le = light.SampleLe(new Point2f(.5f, .5f), default, ref lambda, 0);
            Assert.True(le.HasValue);
            Assert.Equal(new Vector3f(0, 0, 1), le.Value.ray.d);
            Assert.Equal(1 / area, le.Value.pdfDir);
            light.PDF_Le(le.Value.ray, out _, out Float density);
            Assert.Equal(1 / area, density);
            Assert.Equal(area * le.Value.L[0], light.Phi(lambda)[0]);
        }
    }

    [Fact]
    public void PortalSlopesAndDensity()
    {
        PortalImageInfiniteLight light = new(new Transform(), White(), RGBColorSpace.sRGB, 1, "unit",
            [new(-2, -2, 1), new(-2, 2, 1), new(2, 2, 1), new(2, -2, 1)]);
        light.Preprocess(new Bounds3f(new Point3f(-2, -2, -2), new Point3f(2, 2, 2)));
        var lambda = SampledWavelengths.SampleUniform(.25f);
        // MPFR slopes after rounding u * Pi and the subtraction in Float.
        (Float u, Float slope)[] cases =
#if PBRT_FLOAT_AS_DOUBLE
            [(.5, 0), (.4806804656982422, -.06076874481848371), (.720001220703125, .8272784055050442),
             (1.0 / 4096, -1303.7970381450907), (1 - 1.0 / 4096, 1303.7970381450907)];
#else
            [(.5f, 0), (.25f, -1), (.75f, .99999994f), (.249965637922287f, -1.000216007232666f),
             (.7500388026237488f, 1.000244140625f), (1f / 32, -10.153170585632324f),
             (1 - 1f / 32, 10.153170585632324f)];
#endif
        foreach (var (u, slope) in cases)
            foreach (bool vertical in new[] { false, true })
            {
                Point2f uv = vertical ? new(.5f, u) : new(u, .5f);
                var le = light.SampleLe(uv, new Point2f(.5f, .5f), ref lambda, .375f);
                Assert.True(le.HasValue);
                Vector3f dir = vertical ? new(0, slope, 1) : new(slope, 0, 1);
                Assert.Equal(-Normalize(dir), le.Value.ray.d);
                light.PDF_Le(le.Value.ray, out Float pos, out Float pdf);
                Assert.Equal(le.Value.pdfPos, pos);
                Assert.True(pdf > 0 && FMath.Abs(pdf - le.Value.pdfDir) < 1e-6f);
                Assert.True(light.TrySampleLi(default, uv, lambda, true, out LightLiSample li));
                Assert.True(li.pdf > 0 && FMath.Abs(li.pdf - light.PDF_Li(default, li.wi, true)) < 1e-6f);
            }
    }
}
