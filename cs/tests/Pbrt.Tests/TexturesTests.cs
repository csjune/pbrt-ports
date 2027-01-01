// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// Checks of the textures (pbrt has no texture tests; the textures were
// compared with pbrt's in a separate harness).

namespace Pbrt.Tests;

[Collection("Options")]
public class TexturesTests
{
    private static TextureParameterDictionary Dict(NamedTextures textures, params ParsedParameter[] ps) =>
        new(new ParameterDictionary(ps, RGBColorSpace.sRGB), textures);

    private static ParsedParameter P(string type, string name, params Float[] v)
    {
        ParsedParameter p = new(new FileLoc()) { type = type, name = name };
        p.floats.AddRange(v);
        return p;
    }

    private static ParsedParameter S(string type, string name, string v)
    {
        ParsedParameter p = new(new FileLoc()) { type = type, name = name };
        p.strings.Add(v);
        return p;
    }

    private static TextureEvalContext Ctx(Float u, Float v) =>
        new() { uv = new Point2f(u, v), p = new Point3f(u, v, 0), n = new Normal3f(0, 0, 1) };

    [Fact]
    public void DotsDefaultToWhiteInside()
    {
        NamedTextures named = new();
        FloatTexture scalar = FloatTexture.Create("dots", new Transform(), Dict(named), null);
        FloatTexture custom = FloatTexture.Create("dots", new Transform(),
            Dict(named, P("float", "inside", .25f), P("float", "outside", .75f)), null);
        SpectrumTexture spectrum = SpectrumTexture.Create("dots", new Transform(), Dict(named),
                                                          SpectrumType.Albedo, null);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.5f);
        int inside = 0, outside = 0;
        for (int y = -4; y <= 4; ++y)
            for (int x = -4; x <= 4; ++x)
            {
                TextureEvalContext ctx = Ctx(x * .5f, y * .5f);
                bool dot = InsidePolkaDot(ctx.uv);
                if (dot) ++inside;
                else ++outside;
                Float expected = dot ? 1 : 0;
                Assert.Equal(expected, scalar.Evaluate(ctx));
                Assert.Equal(dot ? .25f : .75f, custom.Evaluate(ctx));
                SampledSpectrum s = spectrum.Evaluate(ctx, lambda);
                for (int i = 0; i < NSpectrumSamples; ++i)
                    Assert.Equal(expected, s[i]);
            }
        Assert.True(inside > 0 && outside > 0);
    }

    [Fact]
    public void UVMapping()
    {
        UVMapping m = new(2, 3, 0.5f, -1);
        TextureEvalContext ctx = Ctx(0.25f, 0.5f);
        ctx.dudx = 1;
        ctx.dvdy = 2;
        TexCoord2D c = m.Map(ctx);
        Assert.Equal(new Point2f(1, 0.5f), c.st);
        Assert.Equal(2, c.dsdx);
        Assert.Equal(6, c.dtdy);
        Assert.Equal(0, c.dsdy);
    }

    [Fact]
    public void SphericalMapping()
    {
        SphericalMapping m = new(new Transform());
        // s is theta / pi (from +z) and t is phi / 2pi (from +x).
        TexCoord2D c = m.Map(new TextureEvalContext { p = new Point3f(1, 0, 0) });
        Assert.Equal(0.5f, c.st.x, 1e-6f);
        Assert.Equal(0, c.st.y, 1e-6f);
        c = m.Map(new TextureEvalContext { p = new Point3f(0, 2, 2) });
        Assert.Equal(0.25f, c.st.x, 1e-6f);
        Assert.Equal(0.25f, c.st.y, 1e-6f);
    }

    [Fact]
    public void Checkerboard()
    {
        NamedTextures named = new();
        FloatTexture tex = FloatTexture.Create("checkerboard", new Transform(),
                                               Dict(named, P("float", "tex1", 2), P("float", "tex2", 5)), null);
        // Without filtering, the checks alternate.
        Assert.Equal(2, tex.Evaluate(Ctx(0.5f, 0.5f)));
        Assert.Equal(5, tex.Evaluate(Ctx(1.5f, 0.5f)));
        Assert.Equal(2, tex.Evaluate(Ctx(1.5f, 1.5f)));
        // With a wide filter, it's close to the average.
        TextureEvalContext ctx = Ctx(0.3f, 0.7f);
        ctx.dudx = ctx.dvdy = 10;
        Assert.Equal(3.5f, tex.Evaluate(ctx), 0.1f);
    }

    [Fact]
    public void ScaledTextureSimplifies()
    {
        NamedTextures named = new();
        named.floatTextures["c"] = new FloatConstantTexture(3);
        // A constant scale of one returns the texture itself.
        FloatTexture t = FloatScaledTexture.Create(new Transform(),
                                                   Dict(named, S("texture", "tex", "c"), P("float", "scale", 1)), null);
        Assert.Same(named.floatTextures["c"], t);
        // ...and the operands are swapped if "tex" is the constant one.
        t = FloatScaledTexture.Create(new Transform(), Dict(named, P("float", "tex", 1), S("texture", "scale", "c")),
                                      null);
        Assert.Same(named.floatTextures["c"], t);
        t = FloatScaledTexture.Create(new Transform(), Dict(named, P("float", "tex", 2), S("texture", "scale", "c")),
                                      null);
        Assert.IsType<FloatScaledTexture>(t);
        Assert.Equal(6, t.Evaluate(new TextureEvalContext()));
    }

    [Fact]
    public void ScaleAfterImageEvaluation()
    {
        string file = ImageTests.InTestDir("scale-after-image.exr");
        Image source = new(PixelFormat.Float, new Point2i(1, 1), ["R", "G", "B"]);
        source.SetChannel(default, 0, 1);
        UVMapping uv = new();
        MIPMapFilterOptions options = new() { filter = FilterFunction.Point };
        TextureEvalContext ctx = new() { uv = new Point2f(.5f, .5f) };
        SampledWavelengths lambda = SampledWavelengths.SampleUniform(.25f);
        Transform transform = new();
        NamedTextures named = new();
        BasicTextureEvaluator basic = new();
        TextureParameterDictionary Parameters() =>
            Dict(named, S("texture", "tex", "base"), S("texture", "scale", "factor"));
        FloatTexture Product(FloatTexture a, FloatTexture b)
        {
            named.floatTextures["base"] = a;
            named.floatTextures["factor"] = b;
            return FloatScaledTexture.Create(transform, Parameters(), null);
        }

        try
        {
            Assert.True(source.Write(file));
            FloatImageTexture image = new(uv, file, options, WrapMode.Clamp, 1.5f, true, ColorEncoding.Linear);
            Float original = image.Evaluate(ctx);
            Assert.Equal(.5f, original);
            foreach (Float k in new Float[] { 0, 2, -.5f })
            {
                FloatConstantTexture factor = new(k);
                FloatBilerpTexture varying = new(uv, k, k, k, k);
                FloatTexture result = Product(image, factor);
                FloatTexture reversed = Product(factor, image);
                Assert.Equal(original * k, result.Evaluate(ctx));
                Assert.Equal(original * k, reversed.Evaluate(ctx));
                Assert.Equal(original * k, Product(image, varying).Evaluate(ctx));
                Assert.Equal(original * k, Product(varying, image).Evaluate(ctx));
                Assert.True(basic.CanEvaluate([result, reversed], []));
                Assert.Equal(original * k, basic.Evaluate(result, ctx));
                Assert.Equal(original * k, basic.Evaluate(reversed, ctx));

                foreach (SpectrumType type in new[] { SpectrumType.Albedo, SpectrumType.Unbounded, SpectrumType.Illuminant })
                {
                    SpectrumImageTexture color = new(uv, file, options, WrapMode.Clamp, 1.5f,
                                                      type != SpectrumType.Albedo, ColorEncoding.Linear, type);
                    named.albedoSpectrumTextures["base"] = color;
                    named.unboundedSpectrumTextures["base"] = color;
                    named.illuminantSpectrumTextures["base"] = color;
                    named.floatTextures["factor"] = factor;
                    SpectrumTexture constant = SpectrumScaledTexture.Create(transform, Parameters(), type, null);
                    named.floatTextures["factor"] = varying;
                    SpectrumTexture variable = SpectrumScaledTexture.Create(transform, Parameters(), type, null);
                    SampledSpectrum expected = color.Evaluate(ctx, lambda) * k;
                    Assert.True(basic.CanEvaluate([], [constant]));
                    Assert.False(basic.CanEvaluate([], [variable]));
                    Assert.Equal(expected, constant.Evaluate(ctx, lambda));
                    Assert.Equal(expected, variable.Evaluate(ctx, lambda));
                    Assert.Equal(expected, basic.Evaluate(constant, ctx, lambda));
                }
            }

            FloatTexture nested = Product(new FloatConstantTexture(.7f),
                Product(Product(image, new FloatConstantTexture(.1f)), new FloatConstantTexture(3)));
            Assert.True(basic.CanEvaluate([nested], []));
            Assert.Equal(original * .1f * 3 * .7f, basic.Evaluate(nested, ctx));
            Assert.Equal(nested.Evaluate(ctx), basic.Evaluate(nested, ctx));
            Assert.Equal(original, image.Evaluate(ctx));
        }
        finally
        {
            File.Delete(file);
        }
    }

    [Fact]
    public void MixAndDirectionMix()
    {
        NamedTextures named = new();
        named.floatTextures["a"] = new FloatConstantTexture(1);
        named.floatTextures["b"] = new FloatConstantTexture(3);
        FloatTexture mix = FloatTexture.Create("mix", new Transform(),
                                               Dict(named, S("texture", "tex1", "a"), S("texture", "tex2", "b"),
                                                    P("float", "amount", 0.25f)), null);
        Assert.Equal(1.5f, mix.Evaluate(new TextureEvalContext()));

        FloatTexture dmix = FloatTexture.Create("directionmix", new Transform(),
                                                Dict(named, S("texture", "tex1", "a"), S("texture", "tex2", "b"),
                                                     P("vector3", "dir", 0, 0, 1)), null);
        Assert.Equal(1, dmix.Evaluate(new TextureEvalContext { n = new Normal3f(0, 0, 1) }));
        Assert.Equal(3, dmix.Evaluate(new TextureEvalContext { n = new Normal3f(1, 0, 0) }));
    }

    [Fact]
    public void SpectrumTextureLookups()
    {
        NamedTextures named = new();
        named.albedoSpectrumTextures["s"] = new SpectrumConstantTexture(new ConstantSpectrum(0.5f));
        TextureParameterDictionary d = Dict(named, S("texture", "reflectance", "s"), P("rgb", "k", 0.2f, 0.4f, 0.6f),
                                            P("float", "rough", 0.1f));
        Assert.Same(named.albedoSpectrumTextures["s"], d.GetSpectrumTextureOrNull("reflectance", SpectrumType.Albedo));
        Assert.IsType<SpectrumConstantTexture>(d.GetSpectrumTextureOrNull("k", SpectrumType.Unbounded));
        Assert.Null(d.GetSpectrumTextureOrNull("eta", SpectrumType.Unbounded));
        Assert.IsType<FloatConstantTexture>(d.GetFloatTextureOrNull("rough"));
        Assert.Null(d.GetFloatTextureOrNull("other"));
        Assert.Equal(7, d.GetFloatTexture("other", 7).Evaluate(new TextureEvalContext()));
        // A texture that isn't of the requested spectrum type isn't found.
        Assert.Throws<FatalErrorException>(() => d.GetSpectrumTextureOrNull("reflectance", SpectrumType.Unbounded));
    }

    [Fact]
    public void NoiseTexturesAreBounded()
    {
        NamedTextures named = new();
        FloatTexture fbm = FloatTexture.Create("fbm", new Transform(), Dict(named), null);
        FloatTexture wrinkled = FloatTexture.Create("wrinkled", new Transform(), Dict(named), null);
        SpectrumTexture marble = SpectrumTexture.Create("marble", new Transform(), Dict(named), SpectrumType.Albedo,
                                                        null);
        RNG rng = new();
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(0.5f);
        for (int i = 0; i < 100; ++i)
        {
            TextureEvalContext ctx = new()
            {
                p = new Point3f(10 * rng.Uniform<Float>(), 10 * rng.Uniform<Float>(), 10 * rng.Uniform<Float>())
            };
            Assert.InRange(fbm.Evaluate(ctx), -2, 2);
            Assert.InRange(wrinkled.Evaluate(ctx), 0, 2);
            SampledSpectrum s = marble.Evaluate(ctx, lambda);
            for (int c = 0; c < Util.NSpectrumSamples; ++c)
                Assert.InRange(s[c], 0, 1);
        }
    }

    [Fact]
    public void PlanarMappingSeparatesPointTranslationFromPositionDerivatives()
    {
        Transform renderFromTexture = Translate(new Vector3f(5, 7, 11)) * Scale(2, 4, 8);
        TextureMapping2D map = TextureMapping2D.Create(Dict(new NamedTextures(),
            S("string", "mapping", "planar"), P("vector3", "v1", 2, 0, -1),
            P("vector3", "v2", 0, 1, 3), P("float", "udelta", .25f),
            P("float", "vdelta", -.5f)), renderFromTexture, null);
        TextureEvalContext ctx = new()
        {
            p = new Point3f(7, 15, 35),
            dpdx = new Vector3f(2, 8, -8),
            dpdy = new Vector3f(4, -4, 24),
        };
        TexCoord2D result = map.Map(ctx);
        Assert.Equal(new Point2f(-.75f, 10.5f), result.st);
        Assert.Equal(3, result.dsdx);
        Assert.Equal(-1, result.dtdx);
        Assert.Equal(1, result.dsdy);
        Assert.Equal(8, result.dtdy);
    }

    [Fact]
    public void ScalarAndSpectralBilinearTexturesUseTheSameCorners()
    {
        Transform t = new();
        NamedTextures named = new();
        UniversalTextureEvaluator evaluator = new();
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.3f);
        FloatTexture scalar = FloatTexture.Create("bilerp", t, Dict(named), null);
        SpectrumTexture spectral = SpectrumTexture.Create("bilerp", t, Dict(named), SpectrumType.Albedo, null);
        SpectrumTexture constant = SpectrumTexture.Create("constant", t, Dict(named), SpectrumType.Albedo, null);
        Assert.True(evaluator.CanEvaluate([scalar], [spectral, constant]));
        SpectrumBilerpTexture asymmetric = new(new UVMapping(1, 1, 0, 0),
            new ConstantSpectrum(0), new ConstantSpectrum(1), new ConstantSpectrum(2), new ConstantSpectrum(4));
        foreach (Float u in new Float[] { 0, .25f, .75f, 1 })
            foreach (Float v in new Float[] { 0, .5f, 1 })
            {
                TextureEvalContext ctx = Ctx(u, v);
                Assert.Equal(v, evaluator.Evaluate(scalar, ctx));
                Assert.Equal(new SampledSpectrum(v), evaluator.Evaluate(spectral, ctx, lambda));
                Assert.Equal(new SampledSpectrum(1), evaluator.Evaluate(constant, ctx, lambda));
                Assert.Equal(new SampledSpectrum(2 * u + v + u * v), asymmetric.Evaluate(ctx, lambda));
            }
    }

    [Theory]
    [InlineData(2)]
    [InlineData(3)]
    public void SpectralCheckerboardIncludesTheThirdAxisOnlyInThreeDimensions(int dimension)
    {
        ParsedParameter dim = new(new()) { type = "integer", name = "dimension", ints = [dimension] };
        SpectrumTexture tex = SpectrumTexture.Create("checkerboard", new Transform(),
            Dict(new NamedTextures(), dim), SpectrumType.Albedo, null);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.25f);
        TextureEvalContext ctx = Ctx(.5f, .5f);
        ctx.p.z = .5f;
        Assert.Equal(new SampledSpectrum(1), tex.Evaluate(ctx, lambda));
        ctx.p.z = 1.5f;
        Assert.Equal(new SampledSpectrum(dimension == 3 ? 0 : 1), tex.Evaluate(ctx, lambda));
        ctx.uv.x += 1;
        ctx.p.x += 1;
        Assert.Equal(new SampledSpectrum(dimension == 3 ? 1 : 0), tex.Evaluate(ctx, lambda));
        ctx.dudx = ctx.dvdy = 16;
        ctx.dpdx = new Vector3f(16, 0, 0);
        ctx.dpdy = new Vector3f(0, 16, 0);
        Assert.Equal(new SampledSpectrum(.5f), tex.Evaluate(ctx, lambda));
    }

    [Fact]
    public void SpectrumMixUsesTheNormalInRenderSpaceAndTreatsBothSidesEqually()
    {
        NamedTextures named = new();
        named.albedoSpectrumTextures["a"] = new SpectrumConstantTexture(new ConstantSpectrum(.25f));
        named.albedoSpectrumTextures["b"] = new SpectrumConstantTexture(new ConstantSpectrum(.75f));
        TextureParameterDictionary Pair(ParsedParameter last) => Dict(named,
            S("texture", "tex1", "a"), S("texture", "tex2", "b"), last);
        SpectrumTexture mix = SpectrumTexture.Create("mix", new Transform(), Pair(P("float", "amount", .25f)),
                                                     SpectrumType.Albedo, null);
        SpectrumTexture direction = SpectrumTexture.Create("directionmix", Scale(1, 1, 3),
            Pair(P("vector3", "dir", 0, 0, 1)), SpectrumType.Albedo, null);
        SampledWavelengths lambda = SampledWavelengths.SampleVisible(.25f);
        TextureEvalContext ctx = Ctx(0, 0);
        Assert.Equal(new SampledSpectrum(.375f), mix.Evaluate(ctx, lambda));
        foreach (Float z in new Float[] { 1, .5f, 0, -.5f, -1 })
        {
            ctx.n = new Normal3f(SafeSqrt(1 - z * z), 0, z);
            Assert.Equal(new SampledSpectrum(.75f - .5f * FMath.Abs(z)), direction.Evaluate(ctx, lambda));
        }
    }

    [Fact]
    public void WindyUsesTheTextureSpaceFootprint()
    {
        Transform renderFromTexture = Scale(2, 4, 8);
        FloatTexture tex = FloatTexture.Create("windy", renderFromTexture, Dict(new NamedTextures()), null);
        FloatTexture plain = FloatTexture.Create("windy", new Transform(), Dict(new NamedTextures()), null);
        TextureEvalContext local = new()
        {
            p = new Point3f(.75f, .375f, -.25f),
            dpdx = new Vector3f(.0625f, 0, 0),
            dpdy = new Vector3f(0, .125f, 0),
        };
        TextureEvalContext render = local;
        render.p = renderFromTexture.Apply(local.p);
        render.dpdx = renderFromTexture.Apply(local.dpdx);
        render.dpdy = renderFromTexture.Apply(local.dpdy);
        Float expected = plain.Evaluate(local);
        Assert.True(Float.IsFinite(expected) && expected != 0);
        Assert.Equal(expected, tex.Evaluate(render));
    }

    [Fact]
    public void UnknownTexture()
    {
        Assert.Throws<FatalErrorException>(() =>
            FloatTexture.Create("marble", new Transform(), Dict(new NamedTextures()), null));
    }
}
