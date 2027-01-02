// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Checks of the tabulated BSSRDF (pbrt has no bssrdf tests).

namespace Pbrt.Tests;

public class BssrdfTests
{
    private static readonly BSSRDFTable table = MakeTable();

    private static BSSRDFTable MakeTable()
    {
        BSSRDFTable t = new(100, 64);
        Util.ComputeBeamDiffusionBSSRDF(0, 1.33f, t);
        return t;
    }

    [Fact]
    public void Table_RhoEffMonotonic()
    {
        for (int i = 1; i < table.rhoEff.Length; ++i)
            Assert.True(table.rhoEff[i] >= table.rhoEff[i - 1]);
        Assert.True(table.rhoEff[0] >= 0 && table.rhoEff[0] < 0.01f);
        Assert.True(table.rhoEff[^1] > 0.5f);
    }

    [Fact]
    public void SubsurfaceFromDiffuse_MeanFreePath()
    {
        SampledSpectrum rhoEff = new(0.5f), mfp = new(2);
        Util.SubsurfaceFromDiffuse(table, rhoEff, mfp, out SampledSpectrum sigma_a, out SampledSpectrum sigma_s);
        for (int c = 0; c < Util.NSpectrumSamples; ++c)
        {
            Assert.Equal(0.5f, sigma_a[c] + sigma_s[c], 1e-5f);
            Assert.True(sigma_s[c] > sigma_a[c]);
        }
    }

    [Fact]
    public void SampleSr_PositivePdf()
    {
        SampledSpectrum sigma_a = new(0.2f), sigma_s = new(1.5f);
        TabulatedBSSRDF bssrdf = new(new Point3f(0, 0, 0), new Normal3f(0, 0, 1), new Vector3f(0, 0, 1),
                                     1.33f, sigma_a, sigma_s, table);
        RNG rng = new();
        int nValid = 0;
        for (int i = 0; i < 1000; ++i)
        {
            Float? r = bssrdf.SampleSr(rng.Uniform<Float>());
            if (r is not Float rr)
                continue;
            ++nValid;
            Assert.True(rr >= 0);
            Assert.True(bssrdf.PDF_Sr(rr)[0] > 0);
            Assert.True(bssrdf.Sr(rr)[0] >= 0);
        }
        Assert.True(nValid > 900);
    }

    [Fact]
    public void ExitProbeUsesGeometricProjectionAndShadingFrame()
    {
        SampledSpectrum a = new([.2f, .25f, .5f, 0]), s = new([.8f, 1.75f, .25f, 0]);
        TabulatedBSSRDF b = new(default, new Normal3f(0, 0, 1), new Vector3f(0, 0, 1),
                                1.33f, a, s, table);
        Point3f p = new(.125f, .25f, .5f);
        // The squared projected distances in units of 1/64 are 20, 17 and 5.
        foreach (var (n, radius2, weight) in new[]
        {
            (new Normal3f(-1, 0, 0), 20, .25f),
            (new Normal3f(0, 1, 0), 17, .25f),
            (new Normal3f(0, 0, 1), 5, .5f),
        })
        {
            SubsurfaceInteraction si = new()
            {
                pi = p, n = n, ns = new(0, 1, 0), dpdus = new(1, 0, 0)
            };
            BSSRDFSample sample = b.ProbeIntersectionToSample(si);
            Assert.Equal(b.Sr(FMath.Sqrt((Float)21) / 8), b.Sp(p));
            Assert.Equal(b.Sp(p), sample.Sp);
            Assert.Equal(b.PDF_Sr(FMath.Sqrt((Float)radius2) / 8) * weight, b.PDF_Sp(p, n));
            Assert.Equal(b.PDF_Sp(p, n), sample.pdf);
            for (int i = 0; i < 3; ++i)
            {
                Assert.True(sample.Sp[i] > 0 && Float.IsFinite(sample.Sp[i]));
                Assert.True(sample.pdf[i] > 0 && Float.IsFinite(sample.pdf[i]));
            }
            Assert.Equal(0, sample.Sp[3]);
            Assert.Equal(0, sample.pdf[3]);
            Assert.Equal(new Vector3f(0, 1, 0), sample.wo);
            Assert.Equal(BxDFFlags.DiffuseReflection, sample.Sw.Flags());
            Assert.Equal(InvPi, sample.Sw.PDF(sample.wo, sample.wo));
            Assert.Equal(0, sample.Sw.PDF(sample.wo, -sample.wo));
        }
        Assert.False(b.Sp(new Point3f(1e6f, 0, 0)).IsNonZero());
        Assert.False(b.PDF_Sp(new Point3f(1e6f, 0, 0), new Normal3f(0, 0, 1)).IsNonZero());
    }

    [Fact]
    public void DirectRadiusAndReflectance()
    {
        Float rho = 4870f / 65536;
        TabulatedBSSRDF b = new(new Point3f(0, 0, 0), new Normal3f(0, 0, 1), new Vector3f(0, 0, 1),
                                1.33f, new SampledSpectrum(1 - rho), new SampledSpectrum(rho), table);
        var probe = b.SampleSp(0.75f, new Point2f(0.25f, 0));
        Assert.True(probe.HasValue);
        Float r = b.SampleSr(0.25f)!.Value, max = b.SampleSr(0.999f)!.Value;
        Assert.Equal(2 * FMath.Sqrt(max * max - r * r), probe.Value.p1.z - probe.Value.p0.z, 1e-5f);
        for (int i = 1; i < 256; ++i)
        {
            Float u = (Float)i / 256;
            Util.SubsurfaceFromDiffuse(table, new SampledSpectrum(u), new SampledSpectrum(1), out _, out var s);
            Assert.Equal(Util.InvertCatmullRom(table.rhoSamples, table.rhoEff, u), s[0]);
        }
    }
}
