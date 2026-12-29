// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#if !PBRT_FLOAT_AS_DOUBLE
using System.Numerics;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

internal sealed unsafe partial class MBVH8Tree
{
    // All four paths use the same projected edges, depth and error bounds.
    // A mask texture is evaluated only after a lane survives geometry tests.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private bool IntersectTri8Closest(Tri8Verts* blk, int count, in Ray ray, in RayTriPrecomp rp,
                                      float* buf, ref float tMax, ref TriangleIntersection bestTi, ref int bestLane) =>
        IntersectPacket(blk, null, count, ray, rp, buf, ref tMax, ref bestTi, ref bestLane, false);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private bool IntersectTri8AlphaClosest(Tri8Verts* blk, Tri8AlphaLane* lanes, int count, in Ray ray,
                                           in RayTriPrecomp rp, float* buf, ref float tMax,
                                           ref TriangleIntersection bestTi, ref int bestLane) =>
        IntersectPacket(blk, lanes, count, ray, rp, buf, ref tMax, ref bestTi, ref bestLane, false);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private bool IntersectTri8Any(Tri8Verts* blk, int count, in Ray ray, in RayTriPrecomp rp, float tMax) =>
        IntersectTri8AlphaAny(blk, null, count, ray, rp, tMax);

    [SkipLocalsInit]
    private bool IntersectTri8AlphaAny(Tri8Verts* blk, Tri8AlphaLane* lanes, int count, in Ray ray,
                                       in RayTriPrecomp rp, float tMax)
    {
        float* buf = stackalloc float[5 * 8];
        Unsafe.SkipInit(out TriangleIntersection ti);
        int lane = -1;
        return IntersectPacket(blk, lanes, count, ray, rp, buf, ref tMax, ref ti, ref lane, true);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private bool IntersectPacket(Tri8Verts* blk, Tri8AlphaLane* lanes, int count, in Ray ray,
                                 in RayTriPrecomp rp, float* buf, ref float tMax,
                                 ref TriangleIntersection bestTi, ref int bestLane, bool any)
    {
        uint validMask = (1u << count) - 1u;
        int offX = rp.Kx << 3, offY = rp.Ky << 3, offZ = rp.Kz << 3;
        float* p0Base = blk->P0X, p1Base = blk->P1X, p2Base = blk->P2X;

        Vector256<float> p0tx = Avx.Subtract(Avx.LoadVector256(p0Base + offX), rp.VOx);
        Vector256<float> p0ty = Avx.Subtract(Avx.LoadVector256(p0Base + offY), rp.VOy);
        Vector256<float> p0tz = Avx.Subtract(Avx.LoadVector256(p0Base + offZ), rp.VOz);

        Vector256<float> p1tx = Avx.Subtract(Avx.LoadVector256(p1Base + offX), rp.VOx);
        Vector256<float> p1ty = Avx.Subtract(Avx.LoadVector256(p1Base + offY), rp.VOy);
        Vector256<float> p1tz = Avx.Subtract(Avx.LoadVector256(p1Base + offZ), rp.VOz);

        Vector256<float> p2tx = Avx.Subtract(Avx.LoadVector256(p2Base + offX), rp.VOx);
        Vector256<float> p2ty = Avx.Subtract(Avx.LoadVector256(p2Base + offY), rp.VOy);
        Vector256<float> p2tz = Avx.Subtract(Avx.LoadVector256(p2Base + offZ), rp.VOz);

        p0tx = Avx.Add(p0tx, Avx.Multiply(rp.VSx, p0tz));
        p0ty = Avx.Add(p0ty, Avx.Multiply(rp.VSy, p0tz));
        p1tx = Avx.Add(p1tx, Avx.Multiply(rp.VSx, p1tz));
        p1ty = Avx.Add(p1ty, Avx.Multiply(rp.VSy, p1tz));
        p2tx = Avx.Add(p2tx, Avx.Multiply(rp.VSx, p2tz));
        p2ty = Avx.Add(p2ty, Avx.Multiply(rp.VSy, p2tz));

        Vector256<float> e0 = DiffOfProd8(p1tx, p2ty, p1ty, p2tx);
        Vector256<float> e1 = DiffOfProd8(p2tx, p0ty, p2ty, p0tx);
        Vector256<float> e2 = DiffOfProd8(p0tx, p1ty, p0ty, p1tx);

        Vector256<float> signBit = Vector256.Create(-0.0f);
        Vector256<float> maxXt = Avx.Max(Avx.AndNot(signBit, p0tx),
                                 Avx.Max(Avx.AndNot(signBit, p1tx), Avx.AndNot(signBit, p2tx)));
        Vector256<float> maxYt = Avx.Max(Avx.AndNot(signBit, p0ty),
                                 Avx.Max(Avx.AndNot(signBit, p1ty), Avx.AndNot(signBit, p2ty)));
        // The scalar kernel rescales very large and very small transverse
        // axes and recovers offsets erased by translation before the shear.
        Vector256<float> rescale = Avx.Or(
            Avx.Compare(Avx.Min(maxXt, maxYt), Vector256.Create(1f / GeometryScaleLimit),
                        FloatComparisonMode.OrderedLessThanNonSignaling),
            Avx.Compare(Avx.Max(maxXt, maxYt), Vector256.Create(GeometryScaleLimit),
                        FloatComparisonMode.OrderedGreaterThanNonSignaling));
        Vector256<float> zeroEdge = Avx.Or(
            Avx.Compare(e0, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
            Avx.Or(Avx.Compare(e1, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling),
                   Avx.Compare(e2, rp.VZero, FloatComparisonMode.OrderedEqualNonSignaling)));
        uint fallback = (uint)Avx.MoveMask(Avx.Or(zeroEdge, rescale));
        uint diffSign = (uint)Avx.MoveMask(Avx.Or(Avx.Xor(e0, e1), Avx.Xor(e1, e2)));
        uint candMask = (~diffSign | fallback) & validMask;
        if (candMask == 0)
            return false;

        uint code = lanes == null ? tri8Trees[blk - tri8Verts] : tri8AlphaTrees[blk - tri8AlphaVerts];
        // Do not test edge lanes ahead of the regular ones. Either may be
        // first in the original traversal, affecting the next distance test.
        if ((fallback & candMask) != 0 || (code & HasDegenerate) != 0)
            return TestCandidates(blk, lanes, ray, candMask, code, null, ref tMax, ref bestTi, ref bestLane, any);

        Vector256<float> det = Avx.Add(Avx.Add(e0, e1), e2);

        p0tz = Avx.Multiply(p0tz, rp.VSz);
        p1tz = Avx.Multiply(p1tz, rp.VSz);
        p2tz = Avx.Multiply(p2tz, rp.VSz);
        Vector256<float> tScaled = e0 * p0tz + e1 * p1tz + e2 * p2tz;

        Vector256<float> detSign = Avx.And(det, signBit);
        Vector256<float> tScaledS = Avx.Xor(tScaled, detSign);
        Vector256<float> tMaxDetS = Avx.Xor(Avx.Multiply(Vector256.Create(tMax), det), detSign);
        Vector256<float> okT = Avx.And(
            Avx.Compare(tScaledS, rp.VZero, FloatComparisonMode.OrderedGreaterThanNonSignaling),
            Avx.Compare(tScaledS, tMaxDetS, FloatComparisonMode.OrderedLessThanOrEqualNonSignaling));
        if ((candMask & (uint)Avx.MoveMask(okT)) == 0)
            return false;

        Vector256<float> vg2 = Vector256.Create(Gamma(2));
        Vector256<float> vg3 = Vector256.Create(Gamma(3));
        Vector256<float> vg5 = Vector256.Create(Gamma(5));
        Vector256<float> maxZt = Avx.Max(Avx.AndNot(signBit, p0tz),
                                 Avx.Max(Avx.AndNot(signBit, p1tz), Avx.AndNot(signBit, p2tz)));
        Vector256<float> deltaZ = Avx.Multiply(vg3, maxZt);
        Vector256<float> deltaX = Avx.Multiply(vg5, Avx.Add(maxXt, maxZt));
        Vector256<float> deltaY = Avx.Multiply(vg5, Avx.Add(maxYt, maxZt));
        Vector256<float> deltaE = Avx.Multiply(Vector256.Create(2f),
            Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg2, maxXt), maxYt),
                            Avx.Multiply(deltaY, maxXt)),
                    Avx.Multiply(deltaX, maxYt)));
        Vector256<float> maxE = Avx.Max(Avx.AndNot(signBit, e0),
                                Avx.Max(Avx.AndNot(signBit, e1), Avx.AndNot(signBit, e2)));
        Vector256<float> invDetV = Avx.Divide(Vector256.Create(1f), det);
        Vector256<float> tV = Avx.Multiply(tScaled, invDetV);
        Vector256<float> deltaT = Avx.Multiply(
            Avx.Multiply(Vector256.Create(3f),
                Avx.Add(Avx.Add(Avx.Multiply(Avx.Multiply(vg3, maxE), maxZt),
                                Avx.Multiply(deltaE, maxZt)),
                        Avx.Multiply(deltaZ, maxE))),
            Avx.AndNot(signBit, invDetV));
        // The coarse transverse error alone can reject a small distant
        // triangle. All three vertices may be strictly in front of the ray.
        Vector256<float> minZt = Avx.Min(p0tz, Avx.Min(p1tz, p2tz));
        Vector256<float> valid = Avx.Or(
            Avx.Compare(tV, deltaT, FloatComparisonMode.OrderedGreaterThanNonSignaling),
            Avx.And(Avx.Compare(tV, rp.VZero, FloatComparisonMode.OrderedGreaterThanNonSignaling),
                    Avx.Compare(minZt, deltaZ, FloatComparisonMode.OrderedGreaterThanNonSignaling)));
        candMask &= (uint)Avx.MoveMask(valid);
        if (candMask == 0)
            return false;

        Avx.Store(buf, e0);
        Avx.Store(buf + 8, e1);
        Avx.Store(buf + 16, e2);
        Avx.Store(buf + 24, det);
        Avx.Store(buf + 32, tScaled);

        return TestCandidates(blk, lanes, ray, candMask, code, buf, ref tMax, ref bestTi, ref bestLane, any);
    }

    private bool TestCandidates(Tri8Verts* blk, Tri8AlphaLane* lanes, in Ray ray,
                                uint mask, uint code, float* buf, ref float limit,
                                ref TriangleIntersection bestTi, ref int bestLane, bool any)
    {
        uint order = 0;
        if (!any && (mask & (mask - 1)) != 0 && (code & MultiBlock) == 0)
        {
            uint bits = code;
            int index = 0;
            order = DecodeLanes(ref bits, Octant(ray), ref index);
        }
        bool found = false;
        while (mask != 0)
        {
            int lane;
            if (order == 0)
                lane = BitOperations.TrailingZeroCount(mask);
            else
            {
                lane = (int)order & 7;
                order >>= 4;
                if ((mask & (1u << lane)) == 0)
                    continue;
            }
            mask &= ~(1u << lane);

            TriangleIntersection ti;
            if (buf == null)
            {
                Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
                Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
                Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
                if (Triangle.IntersectTriangle(ray, limit, p0, p1, p2) is not { } exact)
                    continue;
                ti = exact;
            }
            else
            {
                // A previous lane may have shortened the open ray interval.
                float det = buf[24 + lane], scaled = buf[32 + lane];
                if (det < 0 ? scaled >= 0 || scaled < limit * det : scaled <= 0 || scaled > limit * det)
                    continue;
                float invDet = 1f / det;
                ti = new TriangleIntersection(buf[lane] * invDet, buf[8 + lane] * invDet,
                                              buf[16 + lane] * invDet, scaled * invDet);
            }
            if (!TriangleLeafHit(blk, lane, ray, limit, code, bestLane))
                continue;
            if (lanes != null && !PassTriAlpha(blk, lanes + lane, lane, ti.b0, ti.b1, ti.b2, ti.t, ray))
                continue;
            if (any)
                return true;
            limit = ti.t;
            bestLane = lane;
            bestTi = ti;
            found = true;
        }
        return found;
    }

    private bool IntersectTri8MultiClosest(Tri8Verts* verts, Tri8MultiLeaf ml, in Ray ray, in RayTriPrecomp rp,
                                                  float* buf, ref float tMax, ref TriangleIntersection bestTi,
                                                  ref int bestBlockIdx, ref int bestLane)
    {
        bool hitAny = false;
        for (int b = 0; b < ml.NumBlocks; ++b)
        {
            int blkIdx = ml.FirstBlock + b;
            int cnt = (b + 1 == ml.NumBlocks) ? ml.LastBlockCount : 8;
            int lane = -1;
            if (IntersectTri8Closest(verts + (nint)blkIdx, cnt, in ray, in rp, buf, ref tMax, ref bestTi, ref lane))
            {
                bestBlockIdx = blkIdx;
                bestLane = lane;
                hitAny = true;
            }
        }
        return hitAny;
    }

    private bool IntersectTri8MultiAny(Tri8Verts* verts, Tri8MultiLeaf ml, in Ray ray, in RayTriPrecomp rp,
                                              float tMax)
    {
        for (int b = 0; b < ml.NumBlocks; ++b)
        {
            int blkIdx = ml.FirstBlock + b;
            int cnt = (b + 1 == ml.NumBlocks) ? ml.LastBlockCount : 8;
            if (IntersectTri8Any(verts + (nint)blkIdx, cnt, in ray, in rp, tMax))
                return true;
        }
        return false;
    }

    // ---- Alpha-Tested AVX2 8-Triangle Intersection (Zero SurfaceInteraction on Reject) ----

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveInlining | MethodImplOptions.AggressiveOptimization)]
    private bool PassTriAlpha(Tri8Verts* blk, Tri8AlphaLane* laneMeta, int lane,
                              float b0, float b1, float b2, float t, in Ray ray)
    {
        int batchIdx = laneMeta->BatchIdx;
        if (batchIdx < 0)
            return true; // opaque triangle packed in mixed Tri8Alpha block
        TriMeshBatch batch = alphaTriBatches[batchIdx];
        FloatTexture? alphaTex = batch.Alpha;
        if (alphaTex == null)
            return true;

        Point2f uvHit = new(
            b0 * laneMeta->U0 + b1 * laneMeta->U1 + b2 * laneMeta->U2,
            b0 * laneMeta->V0 + b1 * laneMeta->V1 + b2 * laneMeta->V2);
        Point3f pHit = new(
            b0 * blk->P0X[lane] + b1 * blk->P1X[lane] + b2 * blk->P2X[lane],
            b0 * blk->P0Y[lane] + b1 * blk->P1Y[lane] + b2 * blk->P2Y[lane],
            b0 * blk->P0Z[lane] + b1 * blk->P1Z[lane] + b2 * blk->P2Z[lane]);
        TextureEvalContext ctx = new() { p = pHit, uv = uvHit };
        if (batch.Mesh.faceIndices != null)
            ctx.faceIndex = batch.Mesh.faceIndices[batch.GetTriIndex(laneMeta->ElemIndex)];

        float a;
        if (alphaTex is FloatImageTexture fit)
            a = fit.Evaluate(in ctx);
        else if (alphaTex is FloatConstantTexture fct)
            a = fct.Evaluate(in ctx);
        else
        {
            Point3f p0 = new(blk->P0X[lane], blk->P0Y[lane], blk->P0Z[lane]);
            Point3f p1 = new(blk->P1X[lane], blk->P1Y[lane], blk->P1Z[lane]);
            Point3f p2 = new(blk->P2X[lane], blk->P2Y[lane], blk->P2Z[lane]);
            Normal3f gn = new(SurfaceInteraction.NormalizeSurfaceVector(CrossForDirection(p0 - p2, p1 - p2)));
            if (batch.Mesh.reverseOrientation ^ batch.Mesh.transformSwapsHandedness)
                gn = -gn;
            ctx.n = gn;
            a = alphaTex.Evaluate(in ctx);
        }

        if (a < 1f)
        {
            Float u = (a <= 0f) ? (Float)1 : HashFloat(ray.o, ray.d, t);
            if (u > a)
                return false;
        }
        return true;
    }

}
#endif
