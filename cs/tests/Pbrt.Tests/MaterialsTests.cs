// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Checks of the materials and SurfaceInteraction.GetBSDF() (pbrt has no
// material tests; the materials were compared with pbrt's in a separate
// harness).

namespace Pbrt.Tests;

[Collection("Options")]
public class MaterialsTests
{
    private static ParsedParameter P(string type, string name, params Float[] v)
    {
        ParsedParameter p = new(new FileLoc()) { type = type, name = name };
        p.floats.AddRange(v);
        return p;
    }

    private static ParsedParameter S(string type, string name, params string[] v)
    {
        ParsedParameter p = new(new FileLoc()) { type = type, name = name };
        p.strings.AddRange(v);
        return p;
    }

    private static Material? Create(string name, Dictionary<string, Material?>? named = null,
                                    params ParsedParameter[] ps) =>
        Material.Create(name, new TextureParameterDictionary(new ParameterDictionary(ps, RGBColorSpace.sRGB),
                                                             new NamedTextures()),
                        null, named ?? [], null);

    // A surface interaction on the z = 0 plane, seen from above.
    private static SurfaceInteraction Si(Material? m)
    {
        SurfaceInteraction si = new(new Point3fi(new Point3f(0.2f, 0.3f, 0)), new Point2f(0.2f, 0.3f),
                                    new Vector3f(0.3f, 0.1f, 1), new Vector3f(1, 0, 0), new Vector3f(0, 1, 0),
                                    new Normal3f(0, 0, 0), new Normal3f(0, 0, 0), 0, false);
        si.material = m;
        return si;
    }

    private static RayDifferential Ray()
    {
        RayDifferential r = new(new Point3f(0.2f, 0.3f, 1), new Vector3f(0, 0, -1))
        {
            hasDifferentials = true,
            rxOrigin = new Point3f(0.21f, 0.3f, 1),
            ryOrigin = new Point3f(0.2f, 0.31f, 1),
            rxDirection = new Vector3f(0, 0, -1),
            ryDirection = new Vector3f(0, 0, -1)
        };
        return r;
    }

    private static BSDF GetBSDF(Material? m, ref SampledWavelengths lambda)
    {
        SurfaceInteraction si = Si(m);
        return si.GetBSDF(Ray(), ref lambda, null, new IndependentSampler(1));
    }

    [Fact]
    public void NormalMapRepeat()
    {
        // Reference CPU NormalMap, including the uncontracted interpolation.
        float[] rgb = [0.31f, 0.41f, 0.97f, 0.57f, 0.29f, 0.81f,
                       0.38f, 0.22f, 0.71f, 0.12f, 0.80f, 0.98f];
        Image image = new(rgb, new Point2i(2, 2), ["R", "G", "B"]);
        NormalBumpEvalContext ctx = new();
        ctx.uv = new Point2f(-0.127f, 1.107f);
        ctx.shading.n = new Normal3f(0, 0.6f, 0.8f);
        ctx.shading.dpdu = new Vector3f(2, 0, 0);
        ctx.shading.dpdv = new Vector3f(0, 4, -3);
        NormalMap(image, ctx, out Vector3f u, out Vector3f v);
#if PBRT_FLOAT_AS_DOUBLE
        Assert.Equal(0.69824568560290523, u.y);
        Assert.Equal(0.68370308232511801, u.z);
        Assert.Equal(3.4981348863145527, v.y);
#else
        Assert.Equal(0.6982455254f, u.y);
        Assert.Equal(0.6837029457f, u.z);
        Assert.Equal(3.498134613f, v.y);
#endif
    }

    [Fact]
    public void Diffuse()
    {
        Material m = Create("diffuse", null, P("rgb", "reflectance", 0.5f, 0.5f, 0.5f))!;
        Assert.IsType<DiffuseMaterial>(m);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.3f);
        BSDF bsdf = GetBSDF(m, ref lambda);
        Assert.True(!!bsdf);
        Assert.Equal(BxDFFlags.DiffuseReflection, bsdf.Flags());
        SampledSpectrum f = bsdf.f(new Vector3f(0, 0, 1), new Vector3f(0.5f, 0, 0.8f));
        for (int i = 0; i < Util.NSpectrumSamples; ++i)
            Assert.Equal(0.5f * Util.InvPi, f[i], 2e-3f);
    }

    [Fact]
    public void DispersiveDielectricTerminatesSecondary()
    {
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.3f);
        BSDF bsdf = GetBSDF(Create("dielectric", null, S("spectrum", "eta", "glass-BK7")), ref lambda);
        Assert.True(!!bsdf);
        Assert.True(lambda.SecondaryTerminated());

        lambda = SampledWavelengths.SampleVisible(0.3f);
        GetBSDF(Create("dielectric", null, P("float", "eta", 1.5f)), ref lambda);
        Assert.False(lambda.SecondaryTerminated());
    }

    [Theory]
    [InlineData(1)]
    [InlineData(-1)]
    public void ThinGlassSumsInternalReflections(int side)
    {
        // One air/glass interface reflects 1/25 at normal incidence.
        // Summing internal reflections gives 2R/(1+R) = 1/13 for the sheet.
        var material = Assert.IsType<ThinDielectricMaterial>(Create("thindielectric", null, P("float", "eta", 1.5f)));
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(.5f);
        MaterialEvalContext ctx = new(Si(material));
        var evaluator = new UniversalTextureEvaluator();
        BSDF bsdf = material.GetBSDF(evaluator, ctx, ref lambda);
        ThinDielectricBxDF bxdf = material.GetBxDF(evaluator, ctx, ref lambda);
        Vector3f wo = new(0, 0, side);
        foreach (bool reflect in new[] { false, true })
        {
            Float u = reflect ? .0625f : .125f;
            Float weight = (Float)(reflect ? 1 : 12) / 13;
            Assert.True(bsdf.TrySample_f(wo, u, default, out var s));
            Assert.Equal(reflect ? wo : -wo, s.wi);
            Assert.InRange(FMath.Abs(s.pdf - weight), 0, 8 * MachineEpsilon);
            Assert.InRange(FMath.Abs(s.f[0] - weight), 0, 8 * MachineEpsilon);
            BxDFReflTransFlags mask = reflect ? BxDFReflTransFlags.Reflection : BxDFReflTransFlags.Transmission;
            var forced = bxdf.Sample_f(wo, 1 - u, default, sampleFlags: mask)!.Value;
            Assert.Equal(s.wi, forced.wi);
            Assert.Equal(s.f, forced.f);
            Assert.Equal(1, forced.pdf);
            Assert.Equal(default, bxdf.f_and_pdf(wo, s.wi, TransportMode.Radiance, out Float pdf));
            Assert.Equal(0, pdf);
        }
    }

    [Theory]
    [InlineData(1)]
    [InlineData(-1)]
    public void DiffuseTransmissionUsesSpectralPeakWeights(int side)
    {
        SampledSpectrum r = new([.125f, .25f, 0, 0]), t = new([.5f, 0, .75f, .25f]);
        DiffuseTransmissionBxDF bxdf = new(r, t);
        Vector3f wo = new(0, 0, side);
        const TransportMode mode = TransportMode.Radiance;
        foreach (bool reflect in new[] { false, true })
        {
            // Maxima in different lanes give a split at exactly 1/4.
            Float u = reflect ? NextFloatDown((Float).25f) : .25f;
            var s = bxdf.Sample_f(wo, u, new(.5f, .5f))!.Value;
            Assert.Equal(reflect ? wo : -wo, s.wi);
            Assert.Equal((reflect ? r : t) * InvPi, s.f);
            Assert.Equal((reflect ? .25f : .75f) * InvPi, s.pdf);
            Assert.Equal(s.f, bxdf.f(wo, s.wi, mode));
            Assert.Equal(s.f, bxdf.f_and_pdf(wo, s.wi, mode, out Float pdf));
            Assert.Equal(s.pdf, pdf);
            Assert.Equal(s.pdf, bxdf.PDF(wo, s.wi, mode));
            Assert.Equal(0, bxdf.PDF(wo, s.wi, mode, reflect ? BxDFReflTransFlags.Transmission : BxDFReflTransFlags.Reflection));
        }
    }

    [Fact]
    public void InterfaceAndMix()
    {
        Assert.Null(Create("interface"));
        Dictionary<string, Material?> named = new()
        {
            ["a"] = Create("diffuse"),
            ["b"] = Create("conductor"),
            ["none"] = null,
        };
        Material mix0 = Create("mix", named, S("string", "materials", "a", "b"), P("float", "amount", 0))!;
        Material mix1 = Create("mix", named, S("string", "materials", "a", "b"), P("float", "amount", 1))!;
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.3f);
        Assert.Equal(BxDFFlags.DiffuseReflection, GetBSDF(mix0, ref lambda).Flags());
        Assert.Equal(BxDFFlags.SpecularReflection, GetBSDF(mix1, ref lambda).Flags());
        // An interface material can't be mixed.
        Assert.Throws<FatalErrorException>(() =>
            Create("mix", named, S("string", "materials", "a", "none")));
        // No BSDF for a surface without a material.
        Assert.False(!!GetBSDF(null, ref lambda));
    }

    [Fact]
    public void MeasuredFileNormalIncidenceAndWavelengths()
    {
        string filename = Path.Combine(AppContext.BaseDirectory, "Data", "measured.bsdf");
        Material m = Create("measured", null, S("string", "filename", filename))!;
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(.5f);
        lambda[0] = 360;
        lambda[1] = 362.7f;
        lambda[2] = (lambda[1] + 828.125f) / 2;
        lambda[3] = 830;
        BSDF bsdf = GetBSDF(m, ref lambda);
        Vector3f n = new(0, 0, 1);
        // At normal incidence the table evaluates at (0, .5), where the
        // two spectral slices give 3/8 and 25/64, NDF=1/2 and sigma=9/16.
        SampledSpectrum f = bsdf.f(n, n);
        SampledSpectrum expected = new SampledSpectrum([.375f, .375f, .3828125f, .390625f]) * 2 / 9;
        for (int i = 0; i < NSpectrumSamples; ++i)
            Assert.InRange(FMath.Abs(f[i] - expected[i]), 0, 8 * MachineEpsilon);
        Assert.True(bsdf.TrySample_f(n, .5f, new Point2f(.328125f, .453125f), out var sample));
        Assert.True(sample.pdf > 0);
        // Re-evaluation inverts a CDF whose entries are binary32 in both builds.
        Float tolerance = FMath.Max(32 * MachineEpsilon, Float.ScaleB(1, -22));
        Assert.InRange(FMath.Abs(bsdf.PDF(n, sample.wi) / sample.pdf - 1), 0, tolerance);
        SampledSpectrum eval = bsdf.f(n, sample.wi);
        for (int i = 0; i < NSpectrumSamples; ++i)
            Assert.InRange(FMath.Abs(eval[i] / sample.f[i] - 1), 0, tolerance);
    }

    [Theory]
    [InlineData(.125f)]
    [InlineData(.75f)]
    public void HairPigmentAndStrandPosition(float v)
    {
        Material hair = Create("hair", null, P("float", "eumelanin", .75f), P("float", "pheomelanin", .25f),
            P("float", "beta_m", .25f), P("float", "beta_n", .375f))!;
        SurfaceInteraction si = Si(hair);
        si.uv = new Point2f(.2f, v);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.375f);
        BSDF bsdf = si.GetBSDF(Ray(), ref lambda, null, new IndependentSampler(1));
        SampledSpectrum absorption = HairBxDF.SampleSigmaAFromConcentration(.75f, .25f, lambda);
        HairBxDF expected = new(2 * v - 1, 1.55f, absorption, .25f, .375f, 2);
        Vector3f wo = new(0, 0, 1);
        Point2f u = new(.375f, .625f);
        var reference = expected.Sample_f(wo, .5f, u)!.Value;
        Assert.True(bsdf.TrySample_f(wo, .5f, u, out var sample));
        Assert.Equal(reference.wi, sample.wi);
        Assert.Equal(reference.f, sample.f);
        Assert.Equal(reference.pdf, sample.pdf);
    }

    [Fact]
    public void Subsurface()
    {
        Material m = Create("subsurface", null, S("string", "name", "Ketchup"))!;
        Assert.True(m.HasSubsurfaceScattering());
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.3f);
        SurfaceInteraction si = Si(m);
        BSDF bsdf = si.GetBSDF(Ray(), ref lambda, null, new IndependentSampler(1));
        Assert.True(!!bsdf);
        BSSRDF? bssrdf = si.GetBSSRDF(Ray(), ref lambda, null);
        Assert.IsType<TabulatedBSSRDF>(bssrdf);
        Assert.Throws<FatalErrorException>(() => Create("subsurface", null, S("string", "name", "Mud")));
    }

    [Fact]
    public void BumpMapping()
    {
        // A displacement that's linear in u tilts the shading normal.
        NamedTextures textures = new();
        textures.floatTextures["d"] = new FloatBilerpTexture(new UVMapping(), 0, 0, 0.5f, 0.5f);
        ParsedParameter disp = S("texture", "displacement", "d");
        Material m = Material.Create("diffuse",
                                     new TextureParameterDictionary(new ParameterDictionary([disp], RGBColorSpace.sRGB),
                                                                    textures),
                                     null, [], null)!;
        SurfaceInteraction si = Si(m);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.3f);
        si.GetBSDF(Ray(), ref lambda, null, new IndependentSampler(1));
        Vector3f expected = Util.Normalize(new Vector3f(-0.5f, 0, 1));
        Assert.Equal(expected.x, si.shading.n.x, 1e-3f);
        Assert.Equal(expected.z, si.shading.n.z, 1e-3f);
    }

    [Theory]
    [InlineData("diffuse")]
    [InlineData("diffusetransmission")]
    [InlineData("dielectric")]
    [InlineData("thindielectric")]
    [InlineData("conductor")]
    [InlineData("coateddiffuse")]
    [InlineData("coatedconductor")]
    [InlineData("hair")]
    [InlineData("measured")]
    [InlineData("subsurface")]
    public void MaterialScatteringAgreesAcrossRepresentations(string name)
    {
        Material material = name switch
        {
            "measured" => Create(name, null, S("string", "filename",
                Path.Combine(AppContext.BaseDirectory, "Data", "measured.bsdf")))!,
            "subsurface" => Create(name, null, S("string", "name", "Ketchup"))!,
            "dielectric" or "conductor" => Create(name, null, P("float", "roughness", .08f))!,
            _ => Create(name)!,
        };
        UniversalTextureEvaluator eval = new();
        Assert.True(material.CanEvaluateTextures(eval));
        Assert.Null(material.GetNormalMap());
        Assert.Null(material.GetDisplacement());
        Assert.False(material.NeedsDifferentials);
        Assert.False(material.NeedsTextureEvalContext);
        Assert.Equal(name == "subsurface", material.HasSubsurfaceScattering());

        MaterialEvalContext ctx = new(Si(material));
        SampledWavelengths a = SampledWavelengths.SampleUniform(.375f), b = a, c = a;
        BxDF boxed = material.GetBxDF(eval, ctx, ref a)!;
        BSDF bsdf = material.GetBSDF(eval, ctx, ref b);
        Assert.True(material.TryGetInlineBxDF(eval, ctx, ref c, out var inline));
        Assert.Equal(boxed.GetType(), bsdf.GetBxDF()!.GetType());
        Assert.Equal(boxed.GetType(), inline.ToBxDF()!.GetType());
        Assert.Equal(boxed.Flags(), bsdf.Flags());
        Assert.Equal(boxed.Flags(), inline.Flags());
        Assert.True(boxed.Flags() != 0);
        Assert.Equal(a.PDF(), b.PDF());
        Assert.Equal(a.PDF(), c.PDF());

        // The test surface uses the identity shading frame. Compare local
        // and render-space values on both sides before and after regularizing.
        Vector3f wo = Normalize(new Vector3f(.21f, .13f, 1));
        Point2f u = new(.375f, .6875f);
        for (int pass = 0; pass < 2; ++pass)
        {
            if (pass == 1)
            {
                boxed.Regularize();
                inline.Regularize();
                bsdf.Regularize();
            }
            foreach (int side in new[] { 1, -1 })
            {
                Vector3f wi = Normalize(new Vector3f(-.35f, .08f, side));
                const TransportMode mode = TransportMode.Radiance;
                SampledSpectrum value = boxed.f_and_pdf(wo, wi, mode, out Float pdf);
                Assert.True(Float.IsFinite(pdf) && pdf >= 0);
                Assert.Equal(value, inline.f_and_pdf(wo, wi, mode, out Float inlinePdf));
                Assert.Equal(pdf, inlinePdf);
                Assert.Equal(value, bsdf.f_and_pdf(wo, wi, out Float bsdfPdf));
                Assert.Equal(pdf, bsdfPdf);
                Assert.Equal(boxed.f(wo, wi, mode), inline.f(wo, wi, mode));
                Assert.Equal(boxed.PDF(wo, wi, mode), inline.PDF(wo, wi, mode));
                for (int i = 0; i < NSpectrumSamples; ++i)
                    Assert.True(Float.IsFinite(value[i]) && value[i] >= 0);
            }
            BSDFSample? expected = boxed.Sample_f(wo, .375f, u);
            Assert.Equal(expected.HasValue, inline.TrySample_f(wo, .375f, u, out var sample));
            if (expected is { } actual)
            {
                Assert.Equal(actual.wi, sample.wi);
                Assert.Equal(actual.pdf, sample.pdf);
                Assert.Equal(actual.flags, sample.flags);
                Assert.Equal(actual.f, sample.f);
            }
        }
    }

    [Fact]
    public void UnknownMaterial()
    {
        Assert.Throws<FatalErrorException>(() => Create("plastic"));
    }
}
