// SPDX-License-Identifier: Apache-2.0

using Pbrt.Ptex;

namespace Pbrt.Tests;

public class PtexParityTests
{
    private static string Fixture(string name) => Path.Combine(AppContext.BaseDirectory, "Data", name);

    // The C and Zig tests use these same reference samples from the v4
    // B-spline filter. Ptex stores its filter inputs and results in float.
    private static void Check(FloatPtexTexture texture, int face, float u, float v,
                              float dudx, float dvdx, float dudy, float dvdy, float expected)
    {
        TextureEvalContext ctx = new()
        {
            faceIndex = face, uv = new Point2f(u, v),
            dudx = dudx, dvdx = dvdx, dudy = dudy, dvdy = dvdy
        };
        Float actual = texture.Evaluate(ctx);
        Assert.True(Math.Abs(actual - expected) <= 2e-7,
                    $"face {face}, uv ({u}, {v}), dx ({dudx}, {dvdx}), dy ({dudy}, {dvdy}): {actual} vs {expected}");
    }

    [Fact]
    public void TrianglesBlendAcrossASlopingEdge()
    {
        FloatPtexTexture texture = new(Fixture("triangle-filter.ptx"), ColorEncoding.Linear, 1);
        Check(texture, 0, .375f, .375f, 0, 0, 0, 0, .3948425651f);
        Check(texture, 0, .375f, .375f, 1, 0, 0, 1, .5765912533f);
        Check(texture, 0, .625f, .25f, .7f, .2f, -.25f, .15f, .5567013025f);
        Check(texture, 0, .625f, .25f, .7f, -.2f, .25f, .15f, .5260953307f);
        Check(texture, 0, .1875f, .1875f, 0, 0, 0, 0, .4043916464f);
        Check(texture, 1, .125f, .25f, 0, 0, 0, 0, .8173469901f);
        Check(texture, 1, .75f, .125f, 0, 0, 0, 0, 231f / 255);
    }

    [Fact]
    public void QuadReductionsSplitEdgesAndExtraordinaryCorner()
    {
        FloatPtexTexture texture = new(Fixture("quad-filter.ptx"), ColorEncoding.Linear, 1);
        // Anisotropic reductions of a clamped ramp.
        Check(texture, 0, 0, 0, 0, 0, 0, 0, .0029632931f);
        Check(texture, 0, 1, 1, 0, 0, 0, 0, .8730614781f);
        Check(texture, 0, .375f, .375f, .5f, 0, 0, .5f, .2069716752f);
        Check(texture, 0, .375f, .375f, .7f, 0, 0, .85f, .2370379716f);
        Check(texture, 0, .875f, .375f, .5f, 0, 0, 0, .4385620356f);
        Check(texture, 0, .875f, .375f, 0, 0, 0, .5f, .5048097968f);
        // Stored mip levels and the three faces along a split edge.
        Check(texture, 1, .375f, .375f, .125f, 0, 0, .125f, .1903611869f);
        Check(texture, 1, .375f, .375f, .25f, 0, 0, .25f, .1882352978f);
        Check(texture, 1, 1, .25f, 0, 0, 0, 0, .3548611403f);
        Check(texture, 1, 1, .75f, 0, 0, 0, 0, .5589376092f);
        Check(texture, 1, 1, .5f, 1, 0, 0, 1, .4333333671f);
        Check(texture, 1, 1, .5f, .125f, 0, 0, .125f, .4567368329f);
        Check(texture, 2, 0, 1, 0, 0, 0, 0, .4567368329f);
        Check(texture, 3, 0, 0, 0, 0, 0, 0, .4567368329f);
        Check(texture, 3, 0, .75f, 2, 0, 0, 2, .5265318751f);
        // A corner shared by five quads.
        Check(texture, 4, 1, 0, 0, 0, 0, 0, .3962418139f);
        Check(texture, 4, .9375f, .09375f, .25f, 0, 0, .5f, .3100119531f);
    }

    [Fact]
    public void HalfTilesRoundAtTheReductionBoundary()
    {
        FloatPtexTexture texture = new(Fixture("quad-tiled.ptx"), ColorEncoding.Linear, 1);
        Check(texture, 0, .25f, .25f, 0, 0, 0, 0, 0.7447966337f);
        Check(texture, 0, .75f, .75f, .5f, 0, 0, 0, 0.5056864023f);
        Check(texture, 0, .75f, .625f, 0, 0, 0, .5f, 0.5706954598f);
        Check(texture, 0, .75f, .75f, .5f, 0, 0, .5f, 0.5219693780f);
        Check(texture, 0, .75f, .625f, .5f, 0, 0, 1, 0.6254882813f);
        Check(texture, 0, .75f, .625f, 1, 0, 0, .5f, 0.5708633661f);
    }

    [Fact]
    public void TileAddressingMatchesPackedAndConstantTexels()
    {
        PtexReader reader = PtexReader.Open(Fixture("quad-tiled.ptx"), out string error)!;
        Assert.Equal("", error);
        Assert.Equal(-1, reader.alphaChannel());
        Assert.False(reader.HasEdits());
        Assert.False(reader.hasMipMaps());
        PtexFaceData face = reader.getData(0);
        Assert.True(face.IsTiled());
        Assert.Null(face.Data());
        Res full = face.ResVal(), tile = face.TileRes();
        Assert.Equal(new Res(2, 2), full);
        Assert.Equal(new Res(1, 1), tile);
        Assert.Equal(4, full.ntiles(tile));
        byte[] fromFace = new byte[2], fromTile = new byte[2];
        for (int i = 0; i < full.ntiles(tile); ++i)
        {
            var block = face.GetTile(i)!;
            Assert.Equal(i < 2, block.IsConstant());
            Assert.False(block.IsTiled());
            Assert.NotNull(block.Data());
            for (int v = 0; v < tile.v(); ++v)
                for (int u = 0; u < tile.u(); ++u)
                {
                    int x = (i % full.ntilesu(tile)) * tile.u() + u;
                    int y = (i / full.ntilesu(tile)) * tile.v() + v;
                    block.GetPixel(u, v, fromTile);
                    face.GetPixel(x, y, fromFace);
                    Assert.Equal(fromTile, fromFace);
                    Assert.Equal(i < 2 ? 0x3a00 : 0x3800 + u, BitConverter.ToUInt16(fromFace));
                }
        }
    }

    [Fact]
    public void RgbPtexFiltersBeforeColorDecodingAndScaling()
    {
        string file = Fixture("rgb-filter.ptx");
        FloatPtexTexture scalar = new(file, ColorEncoding.Linear, 2);
        TextureEvalContext ctx = new() { uv = new Point2f(0.375f, 0.625f), faceIndex = 0 };
        Assert.Equal(2 * (64 + 160 + 128) / (3 * 255f), scalar.Evaluate(ctx), (Float)1e-6);
        ctx.dudx = ctx.dvdy = 1;
        Assert.Equal(2 * (88 + 128 + 128) / (3 * 255f), scalar.Evaluate(ctx), (Float)1e-6);
        ctx.faceIndex = 1;
        PtexTextureBase decoded = new(file, ColorEncoding.sRGB, 2);
        Span<float> rgb = stackalloc float[3];
        Assert.Equal(3, decoded.SampleTexture(ctx, rgb));
        Assert.Equal(2, rgb[0], 1e-6f);
        Assert.Equal(0.431721f, rgb[1], 2e-7f);
        Assert.Equal(0.02888769f, rgb[2], 1e-7f);

        var lambda = SampledWavelengths.SampleVisible(0.375f);
        var linear = new RGB(rgb[0], rgb[1], rgb[2]);
        var cs = RGBColorSpace.sRGB;
        foreach (var type in new[] { SpectrumType.Albedo, SpectrumType.Unbounded, SpectrumType.Illuminant })
        {
            SpectrumPtexTexture texture = new(file, ColorEncoding.sRGB, 2, type);
            SampledSpectrum value = texture.Evaluate(ctx, lambda);
            Spectrum reference = type switch
            {
                SpectrumType.Albedo => new RGBAlbedoSpectrum(cs, Clamp(linear, 0, 1)),
                SpectrumType.Unbounded => new RGBUnboundedSpectrum(cs, linear),
                _ => new RGBIlluminantSpectrum(cs, linear)
            };
            var expected = reference.Sample(lambda);
            for (int i = 0; i < NSpectrumSamples; ++i)
                Assert.Equal(expected[i], value[i], (Float)2e-6);
        }
    }
}
