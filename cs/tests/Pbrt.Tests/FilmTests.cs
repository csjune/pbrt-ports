// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/film_test.cpp

namespace Pbrt.Tests;

[Collection("Options")]
public class RGBFilmOutputTests
{
    [Theory]
    [InlineData(null, "pfm", false)]
    [InlineData(true, "PfM", true)]
    [InlineData(false, "PFM", false)]
    public void PfmPreservesFloatSamplesAndBrightSplats(bool? saveFp16, string extension, bool useOutfile)
    {
        string filename = ImageTests.InTestDir($"film-{Guid.NewGuid():N}.{extension}");
        string sceneFile = useOutfile ? "scene.exr" : filename;
        string option = saveFp16 is bool half ? $"\"bool savefp16\" {(half ? "true" : "false")}" : "";
        ParameterDictionary parameters = ParamDictTests.Dict($"""
            "integer xresolution" 2 "integer yresolution" 1 "string filename" "{sceneFile}" {option}
            """);
        string saved = Options.imageFile;
        RGBFilm film;
        try
        {
            Options.imageFile = useOutfile ? filename : "";
            film = RGBFilm.Create(parameters, 1, new BoxFilter(new Vector2f(0.5f, 0.5f)), RGBColorSpace.sRGB, null);
        }
        finally
        {
            Options.imageFile = saved;
        }
        Assert.Equal(filename, film.GetFilename());

        const int nSamples = 8;
        const Float splatScale = 1f / nSamples;
        for (int i = 0; i < nSamples; ++i)
        {
            SampledWavelengths lambda = film.SampleWavelengths((i + 0.5f) / nSamples);
            film.AddSample(new Point2i(0, 0), new SampledSpectrum(0.00987123f), lambda, default, 1);
            film.AddSplat(new Point2f(1.5f, 0.5f), new SampledSpectrum(100000), lambda);
        }

        // Check both the intermediate image and the decoded PFM against the
        // film's unquantized response, including values outside the half range.
        Image intermediate = film.GetImage(new ImageMetadata(), splatScale);
        Image decoded;
        try
        {
            film.WriteImage(new ImageMetadata(), splatScale);
            decoded = Image.Read(filename).image;
        }
        finally
        {
            File.Delete(filename);
        }
        Assert.Equal(PixelFormat.Float, intermediate.Format());
        Assert.True(film.GetPixelRGB(new Point2i(1, 0), splatScale).g > 65504);
        for (int x = 0; x < 2; ++x)
        {
            Point2i p = new(x, 0);
            RGB rgb = film.GetPixelRGB(p, splatScale);
            for (int c = 0; c < 3; ++c)
            {
                Float expected = (float)rgb[c];
                Assert.Equal(expected, intermediate.GetChannel(p, c));
                Assert.Equal(expected, decoded.GetChannel(p, c));
            }
        }

        // BDPT creates separate EXR strategy films from the main film.
        RGBFilm strategy = RGBFilm.CreateMatching(film, "strategy.exr");
        Assert.Equal(saveFp16 == false ? PixelFormat.Float : PixelFormat.Half, strategy.GetImage(new()).Format());
    }
}

public class FilmTests
{
    // Radiance arriving at a SpectralFilm pixel may be provided via AddSample()
    // (camera paths), AddSplat() (light paths, as in the LightPathIntegrator),
    // or a mix of the two (BDPT). Check that the final RGB and spectral bucket
    // values are the same regardless of how the radiance is split between them.
    // (https://github.com/mmp/pbrt-v4/issues/558)
    [Fact]
    public void SpectralFilm_SplatMatchesSample()
    {
        const Float lambdaMin = 400, lambdaMax = 700;
        // Radiance that varies linearly with wavelength, so that its average
        // over a bucket is its value at the bucket's center.
        static Float Lfunc(Float lambda) => 1 + (lambda - lambdaMin) / (lambdaMax - lambdaMin);

        BoxFilter boxFilter = new(new Vector2f(0.5f, 0.5f));
        Point2i resolution = new(1, 1);
        FilmBaseParameters fp = new(resolution, new Bounds2i(new Point2i(0, 0), resolution), boxFilter,
                                    1f, PixelSensor.CreateDefault(), "test.exr");

        // Returns the final image for a single-pixel film where
        // |sampleFraction| of the radiance is provided via AddSample() and the
        // rest via AddSplat().
        Image Render(int nBuckets, Float sampleFraction)
        {
            SpectralFilm film = new(fp, lambdaMin, lambdaMax, nBuckets, RGBColorSpace.sRGB,
                                    Infinity, writeFP16: false);

            // Stratify the wavelength samples so that every bucket receives the
            // same number of them, evenly spaced over the bucket. Both estimates
            // are then exact (up to floating-point error) for the linear Lfunc.
            int nSamples = 64 * nBuckets * NSpectrumSamples;
            for (int i = 0; i < nSamples; ++i)
            {
                SampledWavelengths lambda = film.SampleWavelengths((i + 0.5f) / nSamples);
                SampledSpectrum L = default;
                for (int j = 0; j < NSpectrumSamples; ++j)
                    L[j] = Lfunc(lambda[j]);

                if (sampleFraction > 0)
                    film.AddSample(new Point2i(0, 0), sampleFraction * L, lambda, new VisibleSurface(), 1);
                if (sampleFraction < 1)
                    film.AddSplat(new Point2f(0.5f, 0.5f), (1 - sampleFraction) * L, lambda);
            }

            ImageMetadata metadata = new();
            return film.GetImage(metadata, 1f / nSamples);
        }

        foreach (int nBuckets in (int[])[1, 15, 30, 64])
        {
            Image @ref = Render(nBuckets, 1);

            foreach (Float sampleFraction in (Float[])[1f, 0.5f, 0f])
            {
                Image image = Render(nBuckets, sampleFraction);
                Assert.Equal(3 + nBuckets, image.NChannels());

                // RGB should match the AddSample()-only film.
                for (int c = 0; c < 3; ++c)
                {
                    Float v = image.GetChannel(new Point2i(0, 0), c);
                    Float vRef = @ref.GetChannel(new Point2i(0, 0), c);
                    Assert.True(FMath.Abs(vRef - v) <= 1e-3f * vRef,
                                $"nBuckets {nBuckets}, sampleFraction {sampleFraction}, RGB channel {c}: {v} vs {vRef}");
                }

                // Spectral buckets store the bucket's average radiance, scaled
                // by CIE_Y_integral (see SpectralFilm::AddSample()).
                for (int b = 0; b < nBuckets; ++b)
                {
                    Float lambdaCenter = Lerp((b + 0.5f) / nBuckets, lambdaMin, lambdaMax);
                    Float expected = CIE_Y_integral * Lfunc(lambdaCenter);
                    Float v = image.GetChannel(new Point2i(0, 0), 3 + b);
                    Assert.True(FMath.Abs(expected - v) <= 1e-3f * expected,
                                $"nBuckets {nBuckets}, sampleFraction {sampleFraction}, bucket {b}: {v} vs {expected}");
                }
            }
        }
    }

    [Fact]
    public void SpectralFilm_TerminatedSplatClamping()
    {
        Point2i resolution = new(3, 1);
        FilmBaseParameters fp = new(resolution, new Bounds2i(new Point2i(0, 0), resolution),
                                    new BoxFilter(new Vector2f(0.5f, 0.5f)), 35,
                                    PixelSensor.CreateDefault(), "test.exr");
        SpectralFilm film = new(fp, 400, 700, 1, RGBColorSpace.sRGB, 4, false);
        SampledWavelengths lambda = film.SampleWavelengths(0.125f);
        SampledSpectrum full = new(8);
        full[0] = 2;
        film.AddSplat(new Point2f(0.5f, 0.5f), full, lambda);

        // The active wavelength is below the limit in one pixel and above
        // it in the other. The inactive 1024 entries must affect neither.
        lambda.TerminateSecondary();
        for (int i = 0; i < 2; i++)
        {
            SampledSpectrum L = new(1024);
            L[0] = i == 0 ? 2 : 8;
            film.AddSplat(new Point2f(i + 1.5f, 0.5f), L, lambda);
        }

        Image image = film.GetImage(new ImageMetadata());
        Assert.Equal(4, image.NChannels());
        Float[] radiance = [4 - (Float)3 / NSpectrumSamples, 2, 4];
        for (int i = 0; i < radiance.Length; i++)
        {
            Float expected = radiance[i] * CIE_Y_integral;
            Float value = image.GetChannel(new Point2i(i, 0), 3);
            Assert.InRange(FMath.Abs(value - expected), 0, 1e-6f * expected);
        }
    }

    // When a path's secondary wavelengths have been terminated (e.g., due to
    // dispersion), only lambda[0] carries a valid radiance estimate. Check that
    // SpectralFilm ignores the radiance values at the terminated wavelengths,
    // including when clamping, and that it weights lambda[0]'s value correctly
    // relative to non-terminated samples in the spectral bucket averages.
    // (https://github.com/mmp/pbrt-v4/pull/550)
    [Fact]
    public void SpectralFilm_TerminatedSecondaryWavelengths()
    {
        const Float lambdaMin = 400, lambdaMax = 700;
        // Radiance for samples with and without terminated secondary
        // wavelengths, respectively. Both are linear in wavelength, so that
        // their averages over a bucket are their values at the bucket's center.
        static Float t(Float lambda) => (lambda - lambdaMin) / (lambdaMax - lambdaMin);
        static Float LTerminated(Float lambda) => 2 + 2 * t(lambda);
        static Float LFull(Float lambda) => 1 - 0.5f * t(lambda);
        // Radiance at terminated wavelengths; it should have no effect.
        const Float LIgnored = 1000;

        BoxFilter boxFilter = new(new Vector2f(0.5f, 0.5f));
        Point2i resolution = new(1, 1);
        FilmBaseParameters fp = new(resolution, new Bounds2i(new Point2i(0, 0), resolution), boxFilter,
                                    1f, PixelSensor.CreateDefault(), "test.exr");

        // A finite maxComponentValue that is larger than all of the valid
        // radiance values should not cause any clamping.
        foreach (Float maxComponentValue in (Float[])[Infinity, 100])
        {
            foreach (int nBuckets in (int[])[1, 15, 30, 64])
            {
                SpectralFilm film = new(fp, lambdaMin, lambdaMax, nBuckets, RGBColorSpace.sRGB,
                                        maxComponentValue, writeFP16: false);

                // Provide pairs of samples, one with terminated secondary
                // wavelengths and one without, so that the pixel's radiance is
                // the average of LTerminated and LFull. As in the
                // SplatMatchesSample test, stratify the wavelengths so that each
                // bucket's estimate is exact for linear radiance functions.
                int nSamples = 64 * nBuckets * NSpectrumSamples;
                for (int i = 0; i < nSamples; ++i)
                {
                    SampledWavelengths lambda = film.SampleWavelengths((i + 0.5f) / nSamples);
                    SampledSpectrum L = default;
                    for (int j = 0; j < NSpectrumSamples; ++j)
                        L[j] = LFull(lambda[j]);
                    film.AddSample(new Point2i(0, 0), L, lambda, new VisibleSurface(), 1);

                    lambda.TerminateSecondary();
                    L = new SampledSpectrum(LIgnored);
                    L[0] = LTerminated(lambda[0]);
                    film.AddSample(new Point2i(0, 0), L, lambda, new VisibleSurface(), 1);
                }

                ImageMetadata metadata = new();
                Image image = film.GetImage(metadata);
                Assert.Equal(3 + nBuckets, image.NChannels());

                for (int b = 0; b < nBuckets; ++b)
                {
                    Float lambdaCenter = Lerp((b + 0.5f) / nBuckets, lambdaMin, lambdaMax);
                    Float expected = CIE_Y_integral *
                                     (LTerminated(lambdaCenter) + LFull(lambdaCenter)) / 2;
                    Float v = image.GetChannel(new Point2i(0, 0), 3 + b);
                    Assert.True(FMath.Abs(expected - v) <= 1e-3f * expected,
                                $"nBuckets {nBuckets}, maxComponentValue {maxComponentValue}, bucket {b}: {v} vs {expected}");
                }
            }
        }
    }
}
