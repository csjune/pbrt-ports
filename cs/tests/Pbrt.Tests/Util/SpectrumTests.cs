// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/spectrum_test.cpp

using System.Runtime.Intrinsics;

namespace Pbrt.Tests;

public class SpectrumTests
{
    [Fact]
    public void Blackbody()
    {
        // Relative error.
        static Float err(Float val, Float @ref) => FMath.Abs(val - @ref) / @ref;

        // Planck's law.
        // A few values via
        // http://www.spectralcalc.com/blackbody_calculator/blackbody.php
        // lambda, T, expected radiance
        Float[,] v = {
            {483, 6000, 3.1849e13f},
            {600, 6000, 2.86772e13f},
            {500, 3700, 1.59845e12f},
            {600, 4500, 7.46497e12f},
        };
        int n = v.GetLength(0);
        for (int i = 0; i < n; ++i)
        {
            Float lambda = v[i, 0], T = v[i, 1], LeExpected = v[i, 2];
            Assert.True(err(Util.Blackbody(lambda, T), LeExpected) < .001);
        }

        // Use Wien's displacement law to compute maximum wavelength for a few
        // temperatures, then confirm that the value returned by Blackbody() is
        // consistent with this.
        foreach (Float T in (Float[])[2700, 3000, 4500, 5600, 6000])
        {
            Float lambdaMax = (Float)(2.8977721e-3 / T * 1e9);
            Float[] lambda = [(Float)(.99 * lambdaMax), lambdaMax, (Float)(1.01 * lambdaMax)];
            Assert.True(Util.Blackbody(lambda[0], T) < Util.Blackbody(lambda[1], T));
            Assert.True(Util.Blackbody(lambda[1], T) > Util.Blackbody(lambda[2], T));
        }
    }

    [Fact]
    public void XYZ()
    {
        {
            // Make sure the integral of all matching function sample values is
            // basically one in x, y, and z.
            Float xx = 0, yy = 0, zz = 0;
            for (Float lambda = 360; lambda < 831; ++lambda)
            {
                xx += Spectra.X().Evaluate(lambda);
                yy += Spectra.Y().Evaluate(lambda);
                zz += Spectra.Z().Evaluate(lambda);
            }
            const Float CIE_Y_integral = 106.856895f;
            xx /= CIE_Y_integral;
            yy /= CIE_Y_integral;
            zz /= CIE_Y_integral;
            Assert.True(FMath.Abs(1 - xx) < .005, $"{xx}");
            Assert.True(FMath.Abs(1 - yy) < .005, $"{yy}");
            Assert.True(FMath.Abs(1 - zz) < .005, $"{zz}");
        }
        {
            // Make sure the xyz of a constant spectrum are basically one.
            Float[] xyzSum = [0, 0, 0];
            int n = 100;
            foreach (Float u in Stratified1D(n))
            {
                SampledWavelengths lambda = SampledWavelengths.SampleUniform(u, 360, 830);
                XYZ xyz = new SampledSpectrum(1f).ToXYZ(lambda);
                for (int c = 0; c < 3; ++c)
                    xyzSum[c] += xyz[c];
            }
            for (int c = 0; c < 3; ++c)
                xyzSum[c] /= n;

            Assert.True(FMath.Abs(1 - xyzSum[0]) < .035, $"{xyzSum[0]}");
            Assert.True(FMath.Abs(1 - xyzSum[1]) < .035, $"{xyzSum[1]}");
            Assert.True(FMath.Abs(1 - xyzSum[2]) < .035, $"{xyzSum[2]}");
        }
    }

    [Fact]
    public void MaxValue()
    {
        Assert.Equal(2.5f, new ConstantSpectrum(2.5f).MaxValue());

        Assert.Equal((Float)10.1,
                     new PiecewiseLinearSpectrum(
                         [(Float)300, (Float)380, (Float)510, (Float)662, (Float)700],
                         [(Float)1.5, (Float)2.6, (Float)10.1, (Float)5.3, (Float)7.7])
                         .MaxValue());

        Assert.True(new BlackbodySpectrum(5000).MaxValue() > .9999);
        Assert.True(new BlackbodySpectrum(5000).MaxValue() < 1.0001);

        BlackbodySpectrum bb = new(5000);
        Assert.True(new DenselySampledSpectrum(bb).MaxValue() > .9999);
        Assert.True(new DenselySampledSpectrum(bb).MaxValue() < 1.0001);

        RNG rng = new();
        for (int i = 0; i < 20; ++i)
        {
            RGB rgb = new(rng.Uniform<Float>(), rng.Uniform<Float>(), rng.Uniform<Float>());
            RGBAlbedoSpectrum sr = new(RGBColorSpace.sRGB, rgb);
            Float m = sr.MaxValue() * 1.00001f;
            for (Float lambda = 360; lambda < 830; lambda += .92f)
                Assert.True(sr.Evaluate(lambda) <= m);

            RGBUnboundedSpectrum su = new(RGBColorSpace.sRGB, 10 * rgb);
            m = su.MaxValue() * 1.00001f;
            for (Float lambda = 360; lambda < 830; lambda += .92f)
                Assert.True(su.Evaluate(lambda) <= m);

            RGBIlluminantSpectrum si = new(RGBColorSpace.sRGB, rgb);
            m = si.MaxValue() * 1.00001f;
            for (Float lambda = 360; lambda < 830; lambda += .92f)
                Assert.True(si.Evaluate(lambda) <= m);
        }
    }

    [Fact]
    public void VisiblePdfUsesRoundedWavelength()
    {
        foreach (Float u in new Float[] { 0, 0.013f, 0.25f, 0.5f, 0.75f, 0.9375f })
        {
            var swl = SampledWavelengths.SampleVisible(u);
            for (int i = 0; i < NSpectrumSamples; ++i)
            {
                Float up = u + (Float)i / NSpectrumSamples;
                if (up > 1) up -= 1;
                Assert.Equal(SampleVisibleWavelengths(up), swl[i]);
                Assert.Equal(VisibleWavelengthsPDF(swl[i]), swl.PDF()[i]);
            }
        }
    }

    [Fact]
    public void PowerWavelengthEndpoint()
    {
        // The third PowerLightSampler lane samples up == 1, not 0.
        var swl = SampledWavelengths.SampleVisible(0.5f);
#if PBRT_FLOAT_AS_DOUBLE
        Assert.InRange(FMath.Abs(swl[2] - 830.00003924720409), 0, 1e-12);
        Assert.Equal(0d, swl.PDF()[2]);
        Assert.True(SampleVisibleWavelengths(0) < 360);
#else
        Assert.Equal(830f, swl[2]);
        Assert.True(swl.PDF()[2] > 0);
        Assert.Equal(360.5194091796875f, SampleVisibleWavelengths(143f / 262144));
#endif
        Assert.Equal(VisibleWavelengthsPDF(swl[2]), swl.PDF()[2]);
    }

    [Fact]
    public void AverageAccumulatesInWavelengthOrder()
    {
        Float big = Float.ScaleB(1, sizeof(Float) == 4 ? 24 : 53);
        SampledSpectrum s = new([big, 1, 1, 1]);
        Assert.Equal(big / 4, s.Average());
    }

    [Fact]
    public void DenseWavelengthBounds()
    {
        var spectrum = DenselySampledSpectrum.SampleFunction(w => w, 360, 830);
        void Check(Float wavelength, Float expected)
        {
            var packet = SampledWavelengths.SampleUniform(0);
            packet[0] = wavelength;
            Assert.Equal(expected, spectrum.Evaluate(wavelength));
            SampledSpectrum values = spectrum.Sample(packet);
            Assert.Equal(expected, values[0]);
            for (int i = 1; i < NSpectrumSamples; ++i)
                Assert.Equal(spectrum.Evaluate(packet[i]), values[i]);
        }
        Check(NextFloatDown((Float)359.5), 0);
        Check(359.5f, 360);
        Check(NextFloatDown((Float)830.5), 830);
        Check(830.5f, 0);
        Check(Float.ScaleB(1, 32) + 512, 0);
        Check(Float.ScaleB(1, 63), 0);
        Check(Float.PositiveInfinity, 0);
        Check(Float.NaN, 0);

        // A mixed packet uses the same ties-away rounding as scalar lookup.
        var aroundZero = DenselySampledSpectrum.SampleFunction(w => 3 + w, -2, 2);
        SampledWavelengths signed = default;
        signed[0] = -1.5f;
        signed[1] = -.5f;
        signed[2] = .5f;
        signed[3] = 1.5f;
        Assert.Equal(new SampledSpectrum([1, 2, 4, 5]), aroundZero.Sample(signed));
        Assert.Equal(0, aroundZero.Evaluate(Float.NaN));
    }

    [Fact]
    public void SampledXYZAndSensorUseTheirReferenceProductOrder()
    {
        SampledSpectrum s = new([.011f, .337f, 1.4f, .072f]);
        const Float ratio = 1.125f;
        PixelSensor sensor = new(RGBColorSpace.sRGB, null, ratio);
        foreach (Float u in new Float[] { .109f, .35f, .819f })
        {
            var lambda = SampledWavelengths.SampleVisible(u);
            foreach (bool terminate in new[] { false, true })
            {
                if (terminate)
                    lambda.TerminateSecondary();
                XYZ xyz = s.ToXYZ(lambda);
                RGB rgb = sensor.ToSensorRGB(s, lambda);
                Assert.Equal(xyz.Y, s.y(lambda));
                int c = 0;
                foreach (var curve in new[] { Spectra.X(), Spectra.Y(), Spectra.Z() })
                {
                    Float sum = 0, response = 0;
                    for (int i = 0; i < NSpectrumSamples; ++i)
                    {
                        Float pdf = lambda.PDF()[i];
                        if (pdf == 0)
                            continue;
                        Float weight = curve.Evaluate(lambda[i]);
                        sum += weight * s[i] / pdf;
                        response += weight * (s[i] / pdf);
                    }
                    Assert.Equal(sum / NSpectrumSamples / CIE_Y_integral, xyz[c]);
                    Assert.Equal(ratio * (response / NSpectrumSamples), rgb[c]);
                    ++c;
                }
            }
        }
    }

    [Fact]
    public void SamplingPdfY()
    {
        // Make sure we can integrate the y matching curve correctly
        Float ysum = 0;
        int n = 1000;
        foreach (Float u in Stratified1D(n))
        {
            Float lambda = SampleVisibleWavelengths(u);
            Float pdf = VisibleWavelengthsPDF(lambda);
            if (pdf > 0)
                ysum += Spectra.Y().Evaluate(lambda) / pdf;
        }
        Float yint = ysum / n;

        Assert.True(FMath.Abs((yint - CIE_Y_integral) / CIE_Y_integral) < 1e-3,
                    $"{yint} vs. {CIE_Y_integral}");
    }

    [Fact]
    public void SamplingPdfXYZ()
    {
        // Make sure we can integrate the sum of the x+y+z matching curves correctly
        Float impSum = 0, unifSum = 0;
        int n = 10000;
        foreach (Float u in Stratified1D(n))
        {
            {
                // Uniform
                Float lambda = Lerp(u, Lambda_min, Lambda_max);
                Float pdf = 1f / (Lambda_max - Lambda_min);
                unifSum +=
                    (Spectra.X().Evaluate(lambda) + Spectra.Y().Evaluate(lambda) + Spectra.Z().Evaluate(lambda)) /
                    pdf;
            }

            {
                Float lambda = SampleVisibleWavelengths(u);
                Float pdf = VisibleWavelengthsPDF(lambda);
                if (pdf > 0)
                    impSum +=
                        (Spectra.X().Evaluate(lambda) + Spectra.Y().Evaluate(lambda) + Spectra.Z().Evaluate(lambda)) /
                        pdf;
            }
        }
        Float impInt = impSum / n, unifInt = unifSum / n;

        Assert.True(FMath.Abs((impInt - unifInt) / unifInt) < 1e-3, $"{impInt} vs. {unifInt}");
    }

    // Not in spectrum_test.cpp: checks for the port.

    [Fact]
    public void NamedSpectra()
    {
        Assert.NotNull(GetNamedSpectrum("stdillum-D65"));
        Assert.NotNull(GetNamedSpectrum("metal-Cu-eta"));
        Assert.NotNull(GetNamedSpectrum("sony_ilce_9_b"));
        Assert.Null(GetNamedSpectrum("no-such-spectrum"));

        // Normalized illuminants have unit luminance.
        Spectrum d65 = GetNamedSpectrum("stdillum-D65")!;
        Assert.True(FMath.Abs(SpectrumToXYZ(d65).Y - 1) < 1e-3, $"{SpectrumToXYZ(d65)}");

        Assert.Equal("metal-Au-k", FindMatchingNamedSpectrum(GetNamedSpectrum("metal-Au-k")!));
        Assert.Equal("", FindMatchingNamedSpectrum(new ConstantSpectrum(1)));
        Assert.Equal("\"glass-BK7\"", GetNamedSpectrum("glass-BK7")!.ToString());
    }

    [Fact]
    public void DIlluminant()
    {
        // The CIE D spectrum for 6504K is D65.
        DenselySampledSpectrum d = Spectra.D(6504);
        Spectrum d65 = GetNamedSpectrum("stdillum-D65")!;
        Float scale = d65.Evaluate(560) / d.Evaluate(560);
        for (Float lambda = 400; lambda <= 700; lambda += 10)
            Assert.True(FMath.Abs(scale * d.Evaluate(lambda) - d65.Evaluate(lambda)) < .02f * d65.Evaluate(lambda),
                        $"lambda {lambda}: {scale * d.Evaluate(lambda)} vs {d65.Evaluate(lambda)}");

        // Below 4000K, D() falls back to a (normalized) blackbody.
        DenselySampledSpectrum bb = Spectra.D(3000);
        BlackbodySpectrum bbRef = new((Float)3000 * 1.4388f / 1.4380f);
        for (int lambda = 360; lambda <= 830; lambda += 10)
            Assert.Equal(bbRef.Evaluate(lambda), bb.Evaluate(lambda));
    }

    [Fact]
    public void SampledSpectrumOps()
    {
        SampledSpectrum a = new([1, 2, 3, 4]), b = new(2);
        Assert.Equal(new SampledSpectrum([3, 4, 5, 6]), a + b);
        Assert.Equal(new SampledSpectrum([.5f, 1, 1.5f, 2]), a / b);
        Assert.Equal(new SampledSpectrum([0, -1, -2, -3]), 1 - a);
        Assert.Equal(2.5f, a.Average());
        Assert.Equal(1, a.MinComponentValue());
        Assert.Equal(4, a.MaxComponentValue());

        Assert.True((bool)a);
        Assert.False((bool)new SampledSpectrum(0));
        bool taken = false;
        if (new SampledSpectrum([0, 0, 0, 1e-20f]))
            taken = true;
        Assert.True(taken);

        Assert.Equal(new SampledSpectrum([1, 0, 1.5f, 0]),
                     SafeDiv(new SampledSpectrum([2, 1, 3, 0]), new SampledSpectrum([2, 0, 2, 0])));

        SampledWavelengths swl = SampledWavelengths.SampleUniform(0.5f);
        Assert.False(swl.SecondaryTerminated());
        swl.TerminateSecondary();
        Assert.True(swl.SecondaryTerminated());
        Assert.Equal(1 / (Lambda_max - Lambda_min) / NSpectrumSamples, swl.PDF()[0]);
        Assert.Equal(0, swl.PDF()[3]);
    }

    [Fact]
    public void DenselySampledEquality()
    {
        BlackbodySpectrum bb = new(5000);
        DenselySampledSpectrum a = new(bb), b = new(bb), c = new(new BlackbodySpectrum(6000));
        Assert.True(a == b);
        Assert.Equal(a.GetHashCode(), b.GetHashCode());
        Assert.True(a != c);
        Assert.True(new DenselySampledSpectrum(a) == a);
    }

    [Fact]
    public void ReadSpectrumFile()
    {
        string fn = Path.GetTempFileName();
        try
        {
            File.WriteAllText(fn, "# lambda value\n400 1.5\n500 2.5 # comment\n600 0.5\n");
            Spectrum? s = PiecewiseLinearSpectrum.Read(fn);
            Assert.NotNull(s);
            Assert.Equal(2.5f, s!.MaxValue());
            Assert.Equal(2f, s.Evaluate(450));

            File.WriteAllText(fn, "400 1.5\n300 2.5\n");
            Assert.Null(PiecewiseLinearSpectrum.Read(fn));
        }
        finally
        {
            File.Delete(fn);
        }
    }

    [Fact]
    public void FastExpParityAndEdgeCases()
    {
        // Bit-exact parity with scalar Util.FastExp across normal, subnormal, boundary, and extreme negative inputs.
        List<float> inputs =
        [
            0f, -0f, float.Epsilon, -float.Epsilon, 1e-40f, -1e-40f,
            -1e-30f, -1e-20f, -1e-7f, 1e-7f, -1f, 1f, -10f, 10f, -50f, 50f,
            -87.33654f, -87.33655f, -88f, -100f, -1000f, -1e10f, -1e20f,
            MathF.BitIncrement(-2.35865764e38f), -2.35865764e38f, MathF.BitDecrement(-2.35865764e38f),
            -3e38f, -float.MaxValue, float.NegativeInfinity,
        ];
        // Dense ULP sweeps around the underflow boundary (-126 / log2(e)) and overflow boundary (128 / log2(e)).
        float underBoundary = -126f / 1.442695041f;
        float cur = underBoundary;
        for (int i = 0; i < 64; ++i) { inputs.Add(cur); cur = MathF.BitDecrement(cur); }
        cur = MathF.BitIncrement(underBoundary);
        for (int i = 0; i < 64; ++i) { inputs.Add(cur); cur = MathF.BitIncrement(cur); }

        float overBoundary = 128f / 1.442695041f;
        cur = overBoundary;
        for (int i = 0; i < 64; ++i) { inputs.Add(cur); cur = MathF.BitDecrement(cur); }
        cur = MathF.BitIncrement(overBoundary);
        for (int i = 0; i < 64; ++i) { inputs.Add(cur); cur = MathF.BitIncrement(cur); }

        // Evenly spaced sweep across [-95, 95]
        for (int i = -190; i <= 190; ++i)
            inputs.Add(i * 0.5f);

        for (int idx = 0; idx < inputs.Count; idx += 4)
        {
            float x0 = inputs[idx];
            float x1 = idx + 1 < inputs.Count ? inputs[idx + 1] : 0f;
            float x2 = idx + 2 < inputs.Count ? inputs[idx + 2] : 0f;
            float x3 = idx + 3 < inputs.Count ? inputs[idx + 3] : 0f;
            Vector128<float> simd = SimdFastExp4(Vector128.Create(x0, x1, x2, x3));
            SampledSpectrum spec = FastExp(new SampledSpectrum([x0, x1, x2, x3]));
            float[] xs = [x0, x1, x2, x3];
            for (int lane = 0; lane < 4; ++lane)
            {
                float expected = FastExp(xs[lane]);
                Assert.Equal(BitConverter.SingleToInt32Bits(expected),
                             BitConverter.SingleToInt32Bits(simd.GetElement(lane)));
                Assert.Equal(CpuMath.Exp((Float)xs[lane]), spec[lane]);
            }
        }

        // Extreme negative values (where x * log2(e) overflows to -Inf) must return exact +0.0f.
        Vector128<float> extremeNeg = SimdFastExp4(Vector128.Create(
            -2.35865764e38f, -3e38f, -float.MaxValue, float.NegativeInfinity));
        for (int lane = 0; lane < 4; ++lane)
            Assert.Equal(0, BitConverter.SingleToInt32Bits(extremeNeg.GetElement(lane)));

        // Extreme positive values (just below and at the x * log2(e) -> +Inf threshold, MaxValue, +Inf)
        // must return +Infinity (never wrap to 0 or finite garbage).
        float posJustBelowInfMul = MathF.BitDecrement(2.35865764e38f);
        Assert.True(float.IsFinite(posJustBelowInfMul * 1.442695041f));
        Assert.True(float.IsPositiveInfinity(2.35865764e38f * 1.442695041f));
        Vector128<float> extremePos = SimdFastExp4(Vector128.Create(
            posJustBelowInfMul, 2.35865764e38f, float.MaxValue, float.PositiveInfinity));
        for (int lane = 0; lane < 4; ++lane)
            Assert.True(float.IsPositiveInfinity(extremePos.GetElement(lane)));

        // NaN inputs (quiet, negative quiet, custom payload, signaling) must propagate NaN without affecting other lanes.
        float negNaN = BitConverter.Int32BitsToSingle(unchecked((int)0xFFC00000u));
        float payloadNaN = BitConverter.Int32BitsToSingle(0x7FC12345);
        float sNaN = BitConverter.Int32BitsToSingle(0x7F800001);
        Vector128<float> nanVec = SimdFastExp4(Vector128.Create(float.NaN, negNaN, payloadNaN, sNaN));
        for (int lane = 0; lane < 4; ++lane)
            Assert.True(float.IsNaN(nanVec.GetElement(lane)));

        Vector128<float> mixed = SimdFastExp4(Vector128.Create(
            float.NegativeInfinity, float.NaN, 0f, float.PositiveInfinity));
        Assert.Equal(0, BitConverter.SingleToInt32Bits(mixed.GetElement(0)));
        Assert.True(float.IsNaN(mixed.GetElement(1)));
        Assert.Equal(1f, mixed.GetElement(2));
        Assert.True(float.IsPositiveInfinity(mixed.GetElement(3)));

#if DEBUG
        Assert.Throws<CheckFailedException>(() => FastExp(new SampledSpectrum([0, Float.NaN, -1, 1])));
#else
        SampledSpectrum nanSpec = FastExp(new SampledSpectrum([0, Float.NaN, -1, 1]));
        Assert.Equal((Float)1, nanSpec[0]);
        Assert.True(IsNaN(nanSpec[1]));
        Assert.Equal(CpuMath.Exp((Float)(-1)), nanSpec[2]);
        Assert.Equal(CpuMath.Exp((Float)1), nanSpec[3]);
#endif

        // Infinite-distance transmittance case (especially critical in PBRT_FLOAT_AS_DOUBLE where
        // -double.MaxValue * 1e-10 casts to -Infinity in float).
        SampledSpectrum sigma = new([0, (Float)1e-10, (Float)1e-5, (Float)1.0]);
        SampledSpectrum tr = FastExp(-Float.MaxValue * sigma);
        Assert.Equal((Float)1, tr[0]);
        for (int lane = 1; lane < 4; ++lane)
        {
            Assert.Equal((Float)0, tr[lane]);
            Assert.False(Float.IsNegative(tr[lane]));
        }

#if PBRT_FLOAT_AS_DOUBLE
        // Double-specific edge cases (subnormal/tiny doubles that underflow to -0f, huge doubles that cast to ±Inf).
        SampledSpectrum tinyNeg = FastExp(new SampledSpectrum([-double.Epsilon, -1e-300, -1e-45, -1e-40]));
        Assert.Equal(1.0, tinyNeg[0]);
        Assert.Equal(1.0, tinyNeg[1]);
        Assert.Equal((double)CpuMath.Exp(-1e-45), tinyNeg[2]);
        Assert.Equal((double)CpuMath.Exp(-1e-40), tinyNeg[3]);

        SampledSpectrum hugeNeg = FastExp(new SampledSpectrum(
            [-1e40, -double.MaxValue * 1e-300, -double.MaxValue * 1e-10, double.NegativeInfinity]));
        for (int lane = 0; lane < 4; ++lane)
            Assert.Equal(0L, BitConverter.DoubleToInt64Bits(hugeNeg[lane]));

        SampledSpectrum hugePos = FastExp(new SampledSpectrum(
            [1e40, 1e100, double.MaxValue, double.PositiveInfinity]));
        for (int lane = 0; lane < 4; ++lane)
            Assert.True(double.IsPositiveInfinity(hugePos[lane]));
#endif

        // SimdFastExp4 must allocate zero bytes in both Debug and Release (including non-FMA paths).
        Vector128<float> allocIn = Vector128.Create(-0.5f, -1.5f, -10f, -100f);
        Vector128<float> allocSum = SimdFastExp4(allocIn);
        GC.Collect(0, GCCollectionMode.Forced, blocking: true);
        long allocBefore = GC.GetAllocatedBytesForCurrentThread();
        for (int i = 0; i < 1000; ++i)
            allocSum += SimdFastExp4(allocIn);
        Assert.Equal(0L, GC.GetAllocatedBytesForCurrentThread() - allocBefore);
        Assert.True(allocSum.GetElement(0) > 0f);
    }

    [Fact]
    public void SimdFmaParityAndZeroAlloc()
    {
        // Include catastrophic-cancellation lanes where true FMA differs from rounded a * b + c,
        // plus signed zeros, infinities, and NaN.
        float fA = 1f + MathF.Pow(2f, -13);
        float fB = 1f - MathF.Pow(2f, -13);
        Assert.Equal(0f, fA * fB - 1f);
        Assert.NotEqual(0f, MathF.FusedMultiplyAdd(fA, fB, -1f));

        Vector128<float>[] casesF =
        [
            Vector128.Create(fA, -0f, 3.5f, float.NaN),
            Vector128.Create(fB, 0f, -2.25f, 1f),
            Vector128.Create(-1f, -0f, 1.125f, 0f),

            Vector128.Create(float.PositiveInfinity, float.NegativeInfinity, 1e20f, 1e-20f),
            Vector128.Create(2f, -3f, 1e20f, 1e-20f),
            Vector128.Create(-1f, 5f, -1e38f, 1e-38f),
        ];
        for (int i = 0; i < casesF.Length; i += 3)
        {
            Vector128<float> a = casesF[i], b = casesF[i + 1], c = casesF[i + 2];
            Vector128<float> r = SimdFma(a, b, c);
            for (int lane = 0; lane < 4; ++lane)
            {
                float expected = MathF.FusedMultiplyAdd(a.GetElement(lane), b.GetElement(lane), c.GetElement(lane));
                float actual = r.GetElement(lane);
                if (float.IsNaN(expected))
                    Assert.True(float.IsNaN(actual));
                else
                    Assert.Equal(BitConverter.SingleToInt32Bits(expected), BitConverter.SingleToInt32Bits(actual));
            }
        }

        Vector128<float> accF = SimdFma(casesF[0], casesF[1], casesF[2]);
        GC.Collect(0, GCCollectionMode.Forced, blocking: true);
        long beforeF = GC.GetAllocatedBytesForCurrentThread();
        for (int i = 0; i < 1000; ++i)
            accF = SimdFma(Vector128.Create(fA), Vector128.Create(fB), accF);
        Assert.Equal(0L, GC.GetAllocatedBytesForCurrentThread() - beforeF);
        Assert.True(float.IsFinite(accF.GetElement(0)));

#if PBRT_FLOAT_AS_DOUBLE
        double dA = 1.0 + Math.Pow(2.0, -27);
        double dB = 1.0 - Math.Pow(2.0, -27);
        Assert.Equal(0.0, dA * dB - 1.0);
        Assert.NotEqual(0.0, Math.FusedMultiplyAdd(dA, dB, -1.0));

        Vector256<double> da = Vector256.Create(dA, -0.0, double.PositiveInfinity, double.NaN);
        Vector256<double> db = Vector256.Create(dB, 0.0, 2.0, 1.0);
        Vector256<double> dc = Vector256.Create(-1.0, -0.0, -1.0, 0.0);
        Vector256<double> dr = SimdFma(da, db, dc);
        for (int lane = 0; lane < 4; ++lane)
        {
            double expected = Math.FusedMultiplyAdd(da.GetElement(lane), db.GetElement(lane), dc.GetElement(lane));
            double actual = dr.GetElement(lane);
            if (double.IsNaN(expected))
                Assert.True(double.IsNaN(actual));
            else
                Assert.Equal(BitConverter.DoubleToInt64Bits(expected), BitConverter.DoubleToInt64Bits(actual));
        }

        Vector256<double> accD = SimdFma(da, db, dc);
        GC.Collect(0, GCCollectionMode.Forced, blocking: true);
        long beforeD = GC.GetAllocatedBytesForCurrentThread();
        for (int i = 0; i < 1000; ++i)
            accD = SimdFma(Vector256.Create(dA), Vector256.Create(dB), accD);
        Assert.Equal(0L, GC.GetAllocatedBytesForCurrentThread() - beforeD);
        Assert.True(double.IsFinite(accD.GetElement(0)));
#endif
    }

    [Fact]
    public void SimdLog4AndExp4SpecialValues()
    {
        Vector128<float> in1 = Vector128.Create(1e-42f, 0f, -1f, float.NaN);
        Vector128<float> l1 = SimdLog4(in1);
        Assert.Equal(MathF.Log(1e-42f), l1.GetElement(0), 1e-4f);
        Assert.True(float.IsNegativeInfinity(l1.GetElement(1)));
        Assert.True(float.IsNaN(l1.GetElement(2)));
        Assert.True(float.IsNaN(l1.GetElement(3)));

        Vector128<float> in2 = Vector128.Create(-0f, float.PositiveInfinity, float.NegativeInfinity, 3.25f);
        Vector128<float> l2 = SimdLog4(in2);
        Assert.True(float.IsNegativeInfinity(l2.GetElement(0)));
        Assert.True(float.IsPositiveInfinity(l2.GetElement(1)));
        Assert.True(float.IsNaN(l2.GetElement(2)));
        Assert.Equal(MathF.Log(3.25f), l2.GetElement(3), 1e-6f);

        Vector128<float> eIn = Vector128.Create(float.NaN, 0f, -200f, 200f);
        Vector128<float> e1 = SimdExp4(eIn);
        Assert.True(float.IsNaN(e1.GetElement(0)));
        Assert.Equal(1f, e1.GetElement(1));
        Assert.Equal(0f, e1.GetElement(2));
        Assert.True(float.IsPositiveInfinity(e1.GetElement(3)));

        Vector128<float> e2 = SimdFastExp4(eIn);
        Assert.True(float.IsNaN(e2.GetElement(0)));
        Assert.Equal(1f, e2.GetElement(1));
        Assert.Equal(0f, e2.GetElement(2));
        Assert.True(float.IsPositiveInfinity(e2.GetElement(3)));

        // Verify HairPrecomputedParams.SigmaAFromReflectance propagates NaN instead of producing finite garbage.
        HairPrecomputedParams hair = new(0.3f, 0.3f, 2f);
        SampledSpectrum refl = new(0.5f);
        refl[2] = float.NaN;
        SampledSpectrum sig = hair.SigmaAFromReflectance(in refl);
        Assert.True(float.IsNaN((float)sig[2]));
        Assert.True(float.IsFinite((float)sig[0]));
    }
}
