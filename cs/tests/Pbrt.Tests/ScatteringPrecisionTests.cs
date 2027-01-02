// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class ScatteringPrecisionTests
{
    [Fact]
    public void CoatedMediaPreservePhaseWeightRounding()
    {
        // The phase value equals its PDF, but multiplying the spectral
        // albedo before dividing changes the final bit of both walks.
        Vector3f wo = SampleUniformHemisphere(new((Float)8 / 10, .25f));
        Vector3f wi = SampleUniformHemisphere(new(.5f, .25f));
        DielectricBxDF coat = new(1.5f, new TrowbridgeReitzDistribution(.4f, .4f));
        ConductorBxDF metal = new(new TrowbridgeReitzDistribution(.49f, .49f),
                                  new SampledSpectrum(.13f), new SampledSpectrum(3));
        DiffuseBxDF matte = new(new SampledSpectrum(.6f));
        SampledSpectrum albedo = new(.86f);
        CoatedConductorBxDF cc = new(coat, metal, .6f, albedo, .23f, 10, 1);
        CoatedDiffuseBxDF cd = new(coat, matte, .6f, albedo, .23f, 10, 1);
#if PBRT_FLOAT_AS_DOUBLE
        Float expectedCC = BitsToFloat(0x3fad4a5d57052ba9UL);
        Float expectedCD = BitsToFloat(0x3fa37a47cff0a330UL);
#else
        Float expectedCC = BitsToFloat(0x3d0d97adu);
        Float expectedCD = BitsToFloat(0x3d0eaa23u);
#endif
        const TransportMode mode = TransportMode.Radiance;
        Assert.Equal(expectedCC, cc.f(wo, wi, mode)[0]);
        Assert.Equal(expectedCD, cd.f(wo, wi, mode)[0]);
        Assert.Equal(expectedCC, cc.f_and_pdf(wo, wi, mode, out _)[0]);
        Assert.Equal(expectedCD, cd.f_and_pdf(wo, wi, mode, out _)[0]);
    }

    [Fact]
    public void ReflectionOnlyDoesNotSelectTransmissionAtTheLastVariate()
    {
        // With this albedo pr * (1 / pr) rounds down to OneMinusEpsilon.
        DiffuseTransmissionBxDF bxdf = new(new SampledSpectrum(.0845f), new SampledSpectrum(.25f));
        BSDF bsdf = new(new Normal3f(0, 0, 1), new Vector3f(1, 0, 0), bxdf);
        Vector3f wo = new(0, 0, 1);
        var sample = bsdf.Sample_f(wo, OneMinusEpsilon, new Point2f(.5f, .5f),
                                   TransportMode.Radiance, BxDFReflTransFlags.Reflection);
        Assert.True(sample.HasValue);
        Assert.True(sample.Value.IsReflection());
        Float pr = .0845f;
        Assert.Equal(CosineHemispherePDF(1) * pr / pr, sample.Value.pdf);
    }

    [Fact]
    public void SubsurfaceExitDividesByTheFresnelNormalization()
    {
        Float eta = 1.33f;
        Vector3f wo = new(0, 0, 1);
        NormalizedFresnelBxDF bxdf = new(eta);
        BSDF inline = new(new Normal3f(0, 0, 1), new Vector3f(1, 0, 0), InlineBxDF.CreateNormalizedFresnel(eta));
        Float normalization = (1 - 2 * FresnelMoment1(1 / eta)) * Pi;
        foreach (TransportMode mode in new[] { TransportMode.Importance, TransportMode.Radiance })
        for (int i = 1; i < 32; ++i)
        {
            var sample = bxdf.Sample_f(wo, .5f, new Point2f((Float)i / 32, .37f), mode)!.Value;
            Float expected = (1 - FrDielectric(sample.wi.z, eta)) / normalization;
            if (mode == TransportMode.Radiance)
                expected *= Sqr(eta);
            Assert.Equal(expected, sample.f[0]);
            Assert.Equal(sample.f, bxdf.f(wo, sample.wi, mode));
            Assert.Equal(sample.f, inline.f_and_pdf(wo, sample.wi, out Float pdf, mode));
            Assert.Equal(sample.pdf, pdf);
        }
    }

    [Fact]
    public void SubsurfaceExitRejectsTheOppositeHemisphereAndTransmission()
    {
        NormalizedFresnelBxDF bxdf = new(1.33f);
        Assert.Equal(BxDFFlags.DiffuseReflection, bxdf.Flags());
        foreach (TransportMode mode in new[] { TransportMode.Radiance, TransportMode.Importance })
        {
            Vector3f wo = new(0, 0, -1);
            Point2f u = new(.125f, .375f);
            BSDFSample bs = bxdf.Sample_f(wo, .5f, u, mode)!.Value;
            Assert.True(bs.wi.z < 0);
            Assert.Equal(-bs.wi.z * InvPi, bs.pdf);
            Assert.Equal(bs.f, bxdf.f_and_pdf(wo, bs.wi, mode, out Float pdf));
            Assert.Equal(bs.pdf, pdf);
            Assert.False(bxdf.f_and_pdf(wo, -bs.wi, mode, out pdf).IsNonZero());
            Assert.Equal(0, pdf);
            Assert.Equal(0, bxdf.PDF(wo, -bs.wi, mode));
            Assert.False(bxdf.f(wo, -bs.wi, mode).IsNonZero());
            const BxDFReflTransFlags transmission = BxDFReflTransFlags.Transmission;
            Assert.Equal(0, bxdf.PDF(wo, bs.wi, mode, transmission));
            Assert.Equal(bs.f, bxdf.f_and_pdf(wo, bs.wi, mode, out pdf, transmission));
            Assert.Equal(0, pdf);
            Assert.Equal(0, bxdf.Sample_f(wo, .5f, u, mode, transmission)!.Value.pdf);
        }
    }

    [Fact]
    public void DiffuseReflectanceIntegratesInTheShadingFrame()
    {
        SampledSpectrum r = new([.125f, .5f, .875f, 0]);
        DiffuseBxDF diffuse = new(r);
        BSDF bsdf = new(new Normal3f(0, 1, 0), new Vector3f(1, 0, 0), InlineBxDF.CreateDiffuse(r));
        Float[] uc = [.25f, .75f];
        // Paired elevations integrate the cosine term exactly.
        Point2f[] incoming = [new(.25f, .125f), new(.75f, .375f)];
        Point2f[] outgoing = [new(.625f, .375f), new(.25f, .875f)];
        foreach (SampledSpectrum value in new[]
        {
            bsdf.rho(new Vector3f(0, 1, 0), uc, outgoing),
            bsdf.rho(incoming, uc, outgoing),
            diffuse.rho(new Vector3f(0, 0, 1), uc, outgoing),
            diffuse.rho(incoming, uc, outgoing)
        })
            for (int c = 0; c < NSpectrumSamples; ++c)
                Assert.Equal(r[c], value[c], 1e-6f);
        Assert.False(bsdf.rho(new Vector3f(1, 0, 0), uc, outgoing).IsNonZero());
    }

    [Fact]
    public void CoatedConductorUsesTheRelativeComplexIndex()
    {
        static SpectrumTexture Spectrum(Float x) => new SpectrumConstantTexture(new ConstantSpectrum(x));
        FloatConstantTexture zero = new(0);
        Vector3f wo = new(0, 0, 1);
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(.5f);
        foreach (Float coating in new Float[] { 1.33f, 1.5f, 1.7f })
        {
            CoatedConductorMaterial m = new(zero, zero, new FloatConstantTexture(.02f), new ConstantSpectrum(coating),
                zero, Spectrum(0), zero, zero, Spectrum(.42f), Spectrum(2.7f), null, null, null, false, 8, 1);
            var actual = m.GetBxDF(new UniversalTextureEvaluator(), default, ref lambda);
            var top = new DielectricBxDF(coating, new TrowbridgeReitzDistribution(0, 0));
            var bottom = new ConductorBxDF(new TrowbridgeReitzDistribution(0, 0),
                new SampledSpectrum(.42f / coating), new SampledSpectrum(2.7f / coating));
            CoatedConductorBxDF reference = new(top, bottom, .02f, default, 0, 8, 1);
            bool contributed = false;
            for (int i = 1; i < 8; ++i)
            {
                Point2f u = new((Float)i / 8, .25f);
                var expected = reference.Sample_f(wo, .95f, u);
                contributed |= expected is { } sample && sample.f.IsNonZero();
                Assert.Equal(expected, actual.Sample_f(wo, .95f, u));
            }
            Assert.True(contributed);
        }
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(2)]
    [InlineData(3)]
    public void PiecewiseLinearSamplingStaysInTheSelectedCell(int dimension)
    {
        int[] sizes = Enumerable.Repeat(1, dimension).ToArray();
        float[][] knots = Enumerable.Repeat(new float[] { 0 }, dimension).ToArray();
        Float[] parameters = new Float[dimension];
        Point2f hi = new(OneMinusEpsilon, OneMinusEpsilon);

        Point2f Check(float[] data, int width, int height)
        {
            PiecewiseLinear2D table = new(data, width, height, sizes, knots);
            PLSample s = table.Sample(hi, parameters);
            Assert.InRange(s.p.x, 0, OneMinusEpsilon);
            Assert.InRange(s.p.y, 0, OneMinusEpsilon);
            Assert.True(Float.IsFinite(s.pdf) && s.pdf > 0);
            return s.p;
        }

        // Positive knots can still round the root of the local CDF beyond one.
        Check([1, .5f, 1, 1f / 32768], 2, 2);
        Check([3, 3, 1f / 16384, 1f / 16384], 2, 2);
        Check([3, 3, 1f / 131072, 1f / 131072], 2, 2);
        Check([1, 40, 0, 0], 2, 2);
        // The stored final CDF can round below the requested variate.
        Assert.True(Check([40, 1, 0, 0, 0, 0], 2, 3).y < .5f);
        Assert.True(Check([40, 0, 0, 1, 0, 0], 3, 2).x < .5f);
        Check(Enumerable.Repeat(1f, 26).ToArray(), 13, 2);

        // A shared boundary with positive density remains closed.
        PiecewiseLinear2D uniform = new(Enumerable.Repeat(1f, 9).ToArray(), 3, 3, sizes, knots);
        Point2f mid = new(.5f, .5f);
        Assert.Equal(mid, uniform.Sample(mid, parameters).p);
        Assert.Equal(mid, uniform.Invert(mid, parameters).p);

        PiecewiseLinear2D empty = new([0, 0, 0, 0], 2, 2, sizes, knots);
        Assert.Equal(0, empty.Evaluate(mid, parameters));
        Assert.Equal(default(PLSample), empty.Sample(hi, parameters));
        Assert.Equal(default(PLSample), empty.Invert(mid, parameters));
        PiecewiseLinear2D tail = new([1, 1, 0, 0, 0, 0], 2, 3, sizes, knots);
        Assert.Equal(default(PLSample), tail.Invert(mid, parameters));
    }

    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    [InlineData(2)]
    [InlineData(3)]
    public void PiecewiseLinearReturnedCoordinateRetainsDensity(int dimension)
    {
        int[] sizes = Enumerable.Repeat(1, dimension).ToArray();
        float[][] knots = Enumerable.Repeat(new float[] { 0 }, dimension).ToArray();
        Float[] parameters = new Float[dimension];

        void Check(float[] data, int width, int height, Point2f u)
        {
            PiecewiseLinear2D table = new(data, width, height, sizes, knots);
            PLSample sample = table.Sample(u, parameters);
            Assert.True(sample.pdf > 0);
            Assert.Equal(sample.pdf, table.Invert(sample.p, parameters).pdf);
            Assert.Equal((float)sample.pdf, table.Evaluate(sample.p, parameters));
        }

        // A local coordinate just below one can round onto the next empty cell.
        foreach (float b in new[] { 11f, 89f })
        {
            Check([1, b, 0, 0, 1, b, 0, 0], 4, 2, new Point2f(OneMinusEpsilon, .5f));
            Check([1, 1, b, b, 0, 0, 0, 0], 2, 4, new Point2f(.5f, OneMinusEpsilon));
        }

        // A single-precision reciprocal can put the double sample below 14/31.
        float[] cols = new float[64], rows = new float[64];
        cols[15] = cols[16] = cols[47] = cols[48] = 1;
        rows[30] = rows[31] = rows[32] = rows[33] = 1;
        Check(cols, 32, 2, new Point2f(1 - OneMinusEpsilon, .5f));
        Check(rows, 2, 32, new Point2f(.5f, 1 - OneMinusEpsilon));
    }

    [Fact]
    public void PiecewiseLinearNormalizesATinyPositiveTableWithoutOverflow()
    {
        // Both render precisions store CDFs in float. At 2^-128 the float
        // reciprocal overflows, though every normalized entry is finite.
        float a = BitsToFloat(0x00200000u);
        PiecewiseLinear2D table = new([a, a, a, a], 2, 2);
        Point2f u = new(.25f, .75f);
        PLSample sample = table.Sample(u);
        Assert.Equal(u, sample.p);
        Assert.Equal(1, sample.pdf);
        Assert.Equal(1, table.Evaluate(u));
        Assert.Equal(u, table.Invert(u).p);
    }

    [Fact]
    public void PiecewiseLinearConstantCellSurvivesAnUnderflowedThreshold()
    {
        // Interpolate the empty slice with a small positive weight. In FP32
        // both endpoint densities are positive but 1e-4f * their sum is zero.
        PiecewiseLinear2D table = new([0, 0, 0, 0, 1, 1, 1, 1], 2, 2, [2], [[0, 1]]);
        const float weight = 2 * float.Epsilon;
        PLSample sample = table.Sample(new Point2f(.5f, .5f), weight);
        Assert.Equal(new Point2f(.5f, OneMinusEpsilon), sample.p);
        Assert.Equal(weight, sample.pdf);
    }

    private static MeasuredBxDFData MeasuredAngularFixture()
    {
        // The two angular slices of the measured.bsdf fixture.
        float[][] angles = [[0], [.2f, 1.57f]];
        return new MeasuredBxDFData()
        {
            isotropic = true,
            ndf = new([.625f, 1, .375f, .8125f], 2, 2, normalize: false, buildCdf: false),
            sigma = new([.5f, .3125f, .625f, .8125f], 2, 2, normalize: false, buildCdf: false),
            vndf = new([1, 2, 1, 2, 2, 3, 1, 2], 2, 2, [1, 2], angles),
            luminance = new([1, 1, 2, 2, 2, 1, 3, 1], 2, 2, [1, 2], angles),
            spectra = new([.21875f, .375f, .53125f, .28125f, .4375f, .59375f, .34375f, .5f,
                           .25f, .40625f, .5625f, .3125f, .46875f, .21875f, .375f, .53125f],
                          2, 2, [1, 2, 2], [angles[0], angles[1], [362.7f, 828.125f]], false, false)
        };
    }

    [Fact]
    public void MeasuredSamplingDoesNotWrapAcrossTheAzimuthSeam()
    {
        MeasuredBxDFData data = MeasuredAngularFixture();
        const Float z = .734375f;
        Vector3f wo = new(FMath.Sqrt(1 - z * z), 0, z);
        Point2f u = new(.25f, OneMinusEpsilon);
        Float theta = SphericalTheta(wo);
        PLSample lum = data.luminance.Sample(u, 0, theta);
        Assert.Equal(OneMinusEpsilon, data.vndf.Sample(lum.p, 0, theta).p.y);
        MeasuredBxDF bxdf = new(data, SampledWavelengths.SampleVisible(.5f));
        var sample = bxdf.Sample_f(wo, .5f, u);
        Assert.True(sample.HasValue);
        Assert.True(sample.Value.wi.y > 0);
#if PBRT_FLOAT_AS_DOUBLE
        Float expected = BitsToFloat(0x3fe23dee28fb17f3UL);
#else
        Float expected = BitsToFloat(0x3f11ef76u);
#endif
        Assert.Equal(expected, sample.Value.pdf);
        CheckMeasuredSample(bxdf, wo, sample.Value);
    }

    [Theory]
    [InlineData(856, false)]
    [InlineData(856, true)]
    [InlineData(7136, false)]
    [InlineData(7136, true)]
    public void MeasuredSamplingPreservesTheRotatedAzimuthEdge(int k, bool flip)
    {
        const Float z = .734375f;
        Vector3f wo = SphericalDirection(SafeSqrt(1 - z * z), z, 2 * Pi * k / 8192);
        if (flip)
            wo = -wo;
        bool upper = k == 7136;
        Point2f u = new(.25f, upper ? OneMinusEpsilon : 1 - OneMinusEpsilon);
        MeasuredBxDF bxdf = new(MeasuredAngularFixture(), SampledWavelengths.SampleVisible(.5f));
        var sample = bxdf.Sample_f(wo, .5f, u);
        Assert.True(sample.HasValue);
        Vector3f wi = sample.Value.wi;
        Assert.True(SameHemisphere(wo, wi));
        // The two sides of the seam have distinct densities in this table.
        Assert.Equal(upper, sample.Value.pdf > .5f);
        CheckMeasuredSample(bxdf, wo, sample.Value);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void MeasuredSamplingRetainsThePolarAngleWhenZRoundsToOne(bool flip)
    {
        Vector3f wo = new(0, 0, 1);
        if (flip)
            wo = -wo;
#if PBRT_FLOAT_AS_DOUBLE
        const Float x = 1f / 32768;
        Float expected = BitsToFloat(0x4101f1875b54f8b8UL);
#else
        const Float x = 1f / 128;
        Float expected = BitsToFloat(0x453d85b6u);
#endif
        MeasuredBxDF bxdf = new(MeasuredAngularFixture(), SampledWavelengths.SampleVisible(.5f));
        var sample = bxdf.Sample_f(wo, .5f, new Point2f(x, .25f));
        Assert.True(sample.HasValue);
        Vector3f wm = Normalize(wo + sample.Value.wi);
        Assert.Equal(1, FMath.Abs(wm.z));
        Assert.True(Sqr(wm.x) + Sqr(wm.y) > 0);
        Assert.Equal(expected, sample.Value.pdf);
        CheckMeasuredSample(bxdf, wo, sample.Value);
    }

    private static void CheckMeasuredSample(MeasuredBxDF bxdf, Vector3f wo, BSDFSample sample)
    {
        const TransportMode mode = TransportMode.Radiance;
        Assert.Equal(sample.pdf, bxdf.PDF(wo, sample.wi, mode));
        Assert.Equal(sample.f, bxdf.f(wo, sample.wi, mode));
        Assert.Equal(sample.f, bxdf.f_and_pdf(wo, sample.wi, mode, out Float pdf));
        Assert.Equal(sample.pdf, pdf);
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void MeasuredSamplingRejectsZeroProbability(bool emptyVndf)
    {
        PiecewiseLinear2D empty = new([0, 0, 0, 0], 2, 2, [1, 1], [[0], [0]]);
        PiecewiseLinear2D uniform = new([1, 1, 1, 1], 2, 2, [1, 1], [[0], [0]]);
        MeasuredBxDFData data = new()
        {
            isotropic = true,
            ndf = uniform,
            sigma = uniform,
            spectra = new([1, 1, 1, 1], 2, 2, [1, 1, 1], [[0], [0], [500]], false, false),
            luminance = emptyVndf ? uniform : empty,
            vndf = emptyVndf ? empty : uniform
        };
        MeasuredBxDF bxdf = new(data, SampledWavelengths.SampleVisible(.5f));
        Assert.Null(bxdf.Sample_f(new Vector3f(0, 0, 1), .5f, new Point2f(.25f, .5f)));
    }

    [Fact]
    public void MeasuredSpectraRetainMidpointsAndClampEndpoints()
    {
        // Adjacent file samples have a midpoint representable only in double.
        const float lo = .5f;
        float hi = MathF.BitIncrement(lo);
        PiecewiseLinear2D table = new([lo, lo, lo, lo, hi, hi, hi, hi], 2, 2,
            [1, 1, 2], [[0], [0], [400, 600]], normalize: false, buildCdf: false);
        SampledSpectrum wavelengths = new([380, 500, 600, 830]);
        Point2f p = new(.25f, .75f);
        SampledSpectrum expected = new([lo, ((Float)lo + hi) / 2, hi, hi]);
        var angles = table.LookupParams2(0, 0);
        Assert.Equal(expected, table.Evaluate4NonNegative(p, angles, wavelengths));
        for (int i = 0; i < NSpectrumSamples; ++i)
            Assert.Equal(expected[i], table.EvaluateSpectrum(p, 0, 0, wavelengths[i]));
    }

    [Fact]
    public void ParameterWidthsUseRenderPrecisionBeforeWeightRounding()
    {
        // Forming the width in float would give the preceding weight in a double build.
        float[] data = [0, 0, 0, 0, 1, 1, 1, 1];
        float[] knots = [.2f, .8f];
        Point2f p = new(.25f, .75f);
        PiecewiseLinear2D spectra = new(data, 2, 2, [1, 2, 1], [[0], knots, [500]], false, false);
        var angles = spectra.LookupParams2(0, .5f);
        Assert.Equal(.5f, angles.W11);
        Assert.Equal((Float).5f, spectra.EvaluateSpectrum(p, 0, .5f, 500));
        Assert.Equal(new SampledSpectrum(.5f), spectra.Evaluate4NonNegative(p, angles, new([360, 500, 640, 830])));
        PiecewiseLinear2D one = new(data, 2, 2, [2], [knots], false, false);
        PiecewiseLinear2D many = new(data, 2, 2, [1, 1, 2, 1], [[0], [0], knots, [0]], false, false);
        Assert.Equal(.5f, one.Evaluate(p, .5f));
        Assert.Equal(.5f, many.Evaluate(p, 0, 0, .5f, 0));
    }

    [Fact]
    public void MeasuredPatchUsesBothAnglesAndClampsAfterInterpolation()
    {
        float[] values = new float[32];
        // A linear field with a distinct slope per axis, crossing zero between wavelengths.
        int offset = 0;
        for (int phi = 0; phi < 2; ++phi)
        for (int theta = 0; theta < 2; ++theta)
        for (int wavelength = 0; wavelength < 2; ++wavelength)
        for (int corner = 0; corner < 4; ++corner)
            values[offset++] = 1000 * phi + 100 * theta + 10 * wavelength + corner - 305;
        PiecewiseLinear2D table = new(values, 2, 2, [2, 2, 2], [[0, 1], [.2f, .8f], [400, 600]], false, false);
        Point2f p = new(.25f, .75f);
        SampledSpectrum lambda = new([380, 450, 500, 620]);
        var angles = table.LookupParams2(.25f, .5f);
        var batch = table.Evaluate4NonNegative(p, angles, lambda);
        for (int i = 0; i < NSpectrumSamples; ++i)
        {
            Float expected = 250 + 50 + 10 * Clamp((lambda[i] - 400) / 200, 0, 1) + 1.75f - 305;
            Assert.Equal(expected, table.EvaluateSpectrum(p, .25f, .5f, lambda[i]));
            Assert.Equal(FMath.Max(0, expected), batch[i]);
        }
    }

    [Fact]
    public void MeasuredReflectanceAppliesTheNdfBeforeDivision()
    {
        static float[] Constant(float x) => [x, x, x, x];
        MeasuredBxDFData data = new()
        {
            isotropic = true,
            ndf = new(Constant(1.53f), 2, 2, normalize: false, buildCdf: false),
            sigma = new(Constant(.7f), 2, 2, normalize: false, buildCdf: false),
            vndf = new(Constant(1), 2, 2, [1, 1], [[0], [0]]),
            luminance = new(Constant(1), 2, 2, [1, 1], [[0], [0]]),
            spectra = new(Constant(.013f), 2, 2, [1, 1, 1], [[0], [0], [500]], false, false)
        };
        MeasuredBxDF bxdf = new(data, SampledWavelengths.SampleUniform(.5f));
        Vector3f w = new(0, 0, 1);
        SampledSpectrum expected = new((Float).013f * 1.53f / (4 * .7f));
        Assert.Equal(expected, bxdf.f(w, w, TransportMode.Radiance));
        Assert.Equal(expected, bxdf.f_and_pdf(w, w, TransportMode.Radiance, out Float pdf));
        Assert.Equal(bxdf.PDF(w, w, TransportMode.Radiance), pdf);
    }

    [Fact]
    public void TabulatedProfileAndPdfUseTheirOwnStencilOrder()
    {
        BSSRDFTable table = new(16, 12);
        ComputeBeamDiffusionBSSRDF(0, 1.33f, table);
        SampledSpectrum rho = new([.115f, .627f, .89f, .999f]);
        TabulatedBSSRDF b = new(default, new Normal3f(0, 0, 1), new Vector3f(0, 0, 1), 1.33f,
                                new SampledSpectrum(1) - rho, rho, table);
        Span<Float> a = stackalloc Float[4], d = stackalloc Float[4];
        foreach (Float r in new[] { (Float).001f, .00437f, .009713f, table.radiusSamples[^1] })
        {
            Assert.True(CatmullRomWeights(table.radiusSamples, r, out int x, d));
            var sr = b.Sr(r);
            var pdf = b.PDF_Sr(r);
            for (int lane = 0; lane < NSpectrumSamples; ++lane)
            {
                Assert.True(CatmullRomWeights(table.rhoSamples, rho[lane], out int y, a));
                Float f = 0, p = 0, eff = 0;
                for (int i = 0; i < 4; ++i)
                {
                    if (a[i] == 0)
                        continue;
                    eff += table.rhoEff[y + i] * a[i];
                    for (int j = 0; j < 4; ++j)
                    {
                        if (d[j] == 0)
                            continue;
                        Float entry = table.EvalProfile(y + i, x + j);
                        f += (a[i] * d[j]) * entry;
                        p += entry * a[i] * d[j];
                    }
                }
                Assert.Equal(FMath.Max(0, f / (2 * Pi * r)), sr[lane]);
                Assert.Equal(FMath.Max(0, p / (2 * Pi * r) / eff), pdf[lane]);
            }
        }
    }
}
