// SPDX-License-Identifier: Apache-2.0

namespace Pbrt.Tests;

public class MappingDifferentialTests
{
    [Fact]
    public void SphericalFollowsThetaThenPhi()
    {
        SphericalMapping sphere = new(new Transform());
        TextureEvalContext ctx = new() { p = new(0, 1, 0), dpdx = new(0, 0, 1), dpdy = new(-1, 0, 0) };
        TexCoord2D c = sphere.Map(ctx);
        Assert.Equal(.5f, c.st.x, 1e-6f);
        Assert.Equal(.25f, c.st.y, 1e-6f);
        Assert.Equal(-InvPi, c.dsdx, 1e-6f);
        Assert.Equal(0, c.dsdy);
        Assert.Equal(0, c.dtdx);
        Assert.Equal(Inv2Pi, c.dtdy, 1e-6f);
    }

    [Fact]
    public void AngularMappingsFollowTheTransformedCoordinates()
    {
        Transform transform = Translate(new Vector3f(2, -1, 3)) * Scale(3, 2, .5f);
        TextureEvalContext ctx = new()
        {
            p = new(1, 2, -4), dpdx = new(1, -.25f, .5f), dpdy = new(.25f, 1, -2)
        };
        TextureMapping2D[] mappings = [new SphericalMapping(transform), new CylindricalMapping(transform)];
        foreach (var mapping in mappings)
        {
            // Differentiate the coordinates independently, away from the seam.
            Vector2f Slope(Vector3f d)
            {
                const Float h = 1f / 256;
                Point2f At(Float step) =>
                    mapping.Map(new TextureEvalContext { p = ctx.p + step * d }).st;
                return (At(h) - At(-h)) / (2 * h);
            }

            TexCoord2D c = mapping.Map(ctx);
            Vector2f x = Slope(ctx.dpdx), y = Slope(ctx.dpdy);
            Assert.Equal(x.x, c.dsdx, 3e-5f);
            Assert.Equal(x.y, c.dtdx, 3e-5f);
            Assert.Equal(y.x, c.dsdy, 3e-5f);
            Assert.Equal(y.y, c.dtdy, 3e-5f);
        }
    }

    [Fact]
    public void AngularMappingsStayFiniteOnAxisAndPreserveHeight()
    {
        Transform transform = Translate(new Vector3f(-1, 2, 0)) * Scale(1, 1, 2);
        SphericalMapping sphere = new(transform);
        CylindricalMapping cylinder = new(transform);
        foreach (int z in new[] { -1, 0, 1 })
        {
            TextureEvalContext ctx = new()
            {
                p = new(1, -2, z), dpdx = new(0, 2, 3), dpdy = new(1, -1, -2)
            };
            TexCoord2D s = sphere.Map(ctx), c = cylinder.Map(ctx);
            Assert.Equal((1 - z) * .5f, s.st.x, 1e-6f);
            Assert.Equal(0, s.st.y);
            Assert.Equal(0, s.dsdx);
            Assert.Equal(0, s.dsdy);
            Assert.Equal(0, s.dtdx);
            Assert.Equal(0, s.dtdy);
            Assert.Equal(2 * z, c.st.y);
            Assert.Equal(0, c.dsdx);
            Assert.Equal(0, c.dsdy);
            Assert.Equal(6, c.dtdx);
            Assert.Equal(-4, c.dtdy);
        }
    }

    [Fact]
    public void CrossingTheSeamKeepsTheLocalAngularSlope()
    {
        foreach (Float y in new Float[] { -1e-5f, 0, 1e-5f })
        {
            TextureEvalContext ctx = new() { p = new(1, y, 0), dpdx = new(0, 1, 0) };
            TexCoord2D s = new SphericalMapping(new Transform()).Map(ctx);
            Assert.Equal(Inv2Pi, s.dtdx, 1e-6f);
            ctx.p.x = -1;
            TexCoord2D c = new CylindricalMapping(new Transform()).Map(ctx);
            Assert.Equal(-Inv2Pi, c.dsdx, 1e-6f);
        }
    }
}
