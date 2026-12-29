// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

namespace Pbrt.Tests;

[Collection("Options")]
public class SceneAssemblyTests
{
    private static MixMaterial MakeMix(string first, string second, bool textured)
    {
        BasicScene scene = new();
        string amount = textured ? """ "texture amount" "half" """ : "";
        ParseString(new BasicSceneBuilder(scene), $$"""
            WorldBegin
            Texture "half" "float" "checkerboard" "float tex1" 0.5 "float tex2" 0.5
            MakeNamedMaterial "{{first}}" "string type" "diffuse"
            MakeNamedMaterial "{{second}}" "string type" "conductor"
            Material "mix" "string materials" ["{{first}}" "{{second}}"] {{amount}}
            """);
        List<Material?> materials = [];
        scene.CreateMaterials(scene.CreateTextures(), [], materials);
        return Assert.IsType<MixMaterial>(materials[^1]);
    }

    // Independent reference: MurmurHash64A on each UTF-8 name and then on
    // the six little-endian coordinates followed by both 64-bit keys.
    // Check the first 64 selections as well as the full sequence's population.
    [Theory]
#if PBRT_FLOAT_AS_DOUBLE
    [InlineData("ab", "c", 0xd80737c7354d5152UL, 2036)]
    [InlineData("a", "bc", 0x801dd101d9544e96UL, 2009)]
    [InlineData("c", "ab", 0x2110de690c1d9571UL, 2013)]
    [InlineData("빨강", "흰색", 0x0c93629d25733642UL, 2037)]
#else
    [InlineData("ab", "c", 0xc928081a0bcaf5e6UL, 2034)]
    [InlineData("a", "bc", 0xbe1f88b9d218f1e3UL, 2042)]
    [InlineData("c", "ab", 0x253c58856749bc9fUL, 2041)]
    [InlineData("빨강", "흰색", 0x79e53f94141e943aUL, 2002)]
#endif
    public void StableNamedPairSampling(string first, string second, ulong expectedMask, int expectedCount)
    {
        MixMaterial a = MakeMix(first, second, false), b = MakeMix(first, second, true);
        Assert.NotSame(a.GetMaterial(0), b.GetMaterial(0));
        Assert.True(a.HasConstAmount);
        Assert.False(b.HasConstAmount);
        MaterialEvalContext ctx = new() { wo = new Vector3f(0, 0, 1) };
        ulong mask = 0;
        int count = 0;
        for (int i = 0; i < 4096; ++i)
        {
            ctx.tex.p = new Point3f(i, 0, 0);
            Material chosen = a.ChooseMaterialConst(ctx.p, ctx.wo);
            Assert.Same(chosen, a.ChooseMaterial(new UniversalTextureEvaluator(), ctx));
            bool firstChosen = ReferenceEquals(chosen, a.GetMaterial(0));
            Assert.Same(b.GetMaterial(firstChosen ? 0 : 1), b.ChooseMaterial(new UniversalTextureEvaluator(), ctx));
            if (firstChosen)
            {
                ++count;
                if (i < 64) mask |= 1UL << i;
            }
        }
        Assert.Equal(expectedMask, mask);
        Assert.Equal(expectedCount, count);
    }
}
