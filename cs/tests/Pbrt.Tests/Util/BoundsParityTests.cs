// SPDX-License-Identifier: Apache-2.0

using System.Runtime.Intrinsics;
#if PBRT_FLOAT_AS_DOUBLE
using Lanes = System.Runtime.Intrinsics.Vector256;
#else
using Lanes = System.Runtime.Intrinsics.Vector128;
#endif

namespace Pbrt.Tests;

// The BVH treats coincident faces differently from an inverted box.
public class BoundsParityTests
{
    private static void EqualBounds<T>(T a, T b) where T : struct, IEquatable<T>
    {
        Assert.True(a.Equals(b));
        Assert.True(a.Equals((object)b));
        Assert.Equal(a.GetHashCode(), b.GetHashCode());
    }

    [Fact]
    public void RasterBoundsShareAnEdgeButNoPixels()
    {
        Bounds2i left = new(new Point2i(2, 6), new Point2i(-4, -2));
        Bounds2i right = new(left.Corner(1), new Point2i(7, 6));
        Assert.Equal(1, left.MaxDimension());
        Assert.True(Overlaps(left, right));
        Bounds2i edge = Intersect(left, right);
        Assert.True(edge.IsEmpty());
        Assert.False(edge.IsDegenerate());
        Assert.True(Inside(edge, left));
        Assert.False(InsideExclusive(edge[0], left));
        Assert.True(InsideExclusive(edge[0], right));
        Assert.Equal(new Point2i(2, 6), edge[1]);
        right[0] = new Point2i(3, -2);
        Assert.False(Overlaps(left, right));
        Assert.True(Intersect(left, right).IsDegenerate());
        EqualBounds(Expand(left, 1), new Bounds2i(new Point2i(-5, -3), new Point2i(3, 7)));
        EqualBounds(Union(left, new Point2i(7, 6)), Union(left, right));
        EqualBounds(left, new Bounds2i(new Bounds2f(left)));
        Assert.True(new Bounds2i(new Point2i(3, 4)).IsEmpty());
    }

    [Fact]
    public void FloatingBoundsEncloseAllFourCorners()
    {
        Bounds2f rect = new(new Point2f(-3, -4), new Point2f(3, 4));
        rect.BoundingSphere(out Point2f center, out Float radius);
        Assert.Equal(new Point2f(0, 0), center);
        Assert.Equal(5, radius);
        Assert.Equal(1, rect.MaxDimension());
        for (int i = 0; i < 4; ++i)
        {
            Point2f p = rect.Corner(i);
            Assert.Equal(25, DistanceSquared(center, p));
            Assert.True(Inside(p, rect));
            Assert.Equal(i == 0, InsideExclusive(p, rect));
        }
        Bounds2f inner = Expand(rect, -1);
        Assert.True(rect != inner);
        Assert.True(Inside(inner, rect));
        Assert.True(Overlaps(rect, inner));
        EqualBounds(inner, Intersect(rect, inner));
        EqualBounds(rect, Union(inner, rect));
        Bounds2f rebuilt = new(rect[0]);
        rebuilt[1] = rect[1];
        EqualBounds(rect, rebuilt);
        EqualBounds(rect, Union(new Bounds2f(rect[0]), rect[1]));
        new Bounds2f().BoundingSphere(out _, out Float emptyRadius);
        Assert.Equal(0, emptyRadius);
    }

    [Fact]
    public void VoxelCornersUseXThenYThenZ()
    {
        Point3i lo = new(-1, 2, 3), hi = new(1, 5, 7);
        Bounds3i box = new(hi, lo);
        Assert.Equal(new Vector3i(2, 3, 4), box.Diagonal());
        Assert.Equal(24, box.Volume());
        Assert.Equal(52, box.SurfaceArea());
        Assert.Equal(2, box.MaxDimension());
        Assert.Equal($"[ {lo} - {hi} ]", box.ToString());
        for (int i = 0; i < 8; ++i)
        {
            Point3i corner = box.Corner(i);
            Assert.Equal(new Point3i((i & 1) == 0 ? -1 : 1, (i & 2) == 0 ? 2 : 5,
                                     (i & 4) == 0 ? 3 : 7), corner);
            Assert.True(Inside(corner, box));
            Assert.Equal(i == 0, InsideExclusive(corner, box));
        }
        Bounds3i rebuilt = new(lo);
        Assert.True(rebuilt != box);
        rebuilt[1] = box[1];
        EqualBounds(box, rebuilt);
        EqualBounds(box, new Bounds3i(new Bounds3f(box)));
        EqualBounds(box, Union(new Bounds3i(lo), hi));
        EqualBounds(box, Union(new Bounds3i(lo), new Bounds3i(hi)));
        Bounds3i touching = new(box.Corner(1), new Point3i(4, 5, 7));
        Assert.True(Overlaps(box, touching));
        Assert.True(Intersect(box, touching).IsEmpty());
        Assert.False(Intersect(box, touching).IsDegenerate());
        Assert.True(Intersect(box, Expand(touching, -1)).IsDegenerate());
        Assert.True(new Bounds3i().IsDegenerate());
    }

    [Fact]
    public void BoundsVolumeAndTouchingPlanes()
    {
        Bounds3f box = new(new Point3f(-1, 2, 3), new Point3f(1, 5, 7));
        Assert.Equal(24, box.Volume());
        Bounds3f neighbor = box;
        neighbor[0] = box.Corner(1);
        neighbor[1] = new Point3f(4, 5, 7);
        Assert.True(box != neighbor);
        Assert.True(Overlaps(box, neighbor));
        Assert.True(Intersect(box, neighbor).IsEmpty());
        Assert.False(Intersect(box, neighbor).IsDegenerate());
        Assert.True(Intersect(box, Expand(neighbor, -1)).IsDegenerate());
        EqualBounds(box, Intersect(box, Union(box, neighbor)));
    }

    [Fact]
    public void SimdSlabsUseTheSameOpenRayIntervalForAllOctants()
    {
        Bounds3f box = new(new Point3f(-1, -1, -1), new Point3f(1, 1, 1));
        for (int i = 0; i < 8; ++i)
        {
            Vector3f d = new((i & 1) == 0 ? 1 : -1, (i & 2) == 0 ? 1 : -1, (i & 4) == 0 ? 1 : -1);
            int[] neg = [i & 1, (i >> 1) & 1, (i >> 2) & 1];
            var inv = Lanes.Create(d.x, d.y, d.z, (Float)0);
            var mask = Lanes.LessThan(inv, Lanes.Create((Float)0));
            var expand = Lanes.Create(1 + 2 * Gamma(3));
            foreach (var (offset, limit, hit) in new (Vector3f, Float, bool)[]
            {
                (new(0, 0, 0), 3, false), (new(0, 0, 0), 4, true),
                (new(0, 4, 0), 10, false), (new(0, 0, 4), 10, false),
            })
            {
                Point3f o = new Point3f(-4 * d) + offset;
                var origin = Lanes.Create(o.x, o.y, o.z, (Float)0);
                Assert.Equal(hit, box.IntersectP(o, d, limit, d, neg));
                Assert.Equal(hit, box.IntersectPSimd(origin, inv, mask, expand, limit));
            }
        }
    }
}
