// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#if !PBRT_FLOAT_AS_DOUBLE
using System.Numerics;

namespace Pbrt;

internal sealed unsafe partial class MBVH8Tree
{
    // Binary nodes store -1 for a leaf here. A top-level task reference
    // inherits its root's axis, including for a one-task hierarchy.
    private static int SplitAxis(TopNode[] topNodes, TaskTree[] trees, NodeRef node)
    {
        if (node.TaskIdx < 0)
        {
            ref readonly TopNode top = ref topNodes[node.NodeIdx];
            if (top.Left >= 0)
                return top.Axis;
            node = new NodeRef(-top.Left - 1, 0);
        }
        uint meta = trees[node.TaskIdx].Nodes[node.NodeIdx].Meta;
        return (meta & FLAT_LEAF_BIT) != 0 ? -1 : (int)(meta >> 20) & 3;
    }

    // Expanding a binary split replaces one rank by two adjacent ranks.
    // Reversing every direction reverses the complete depth-first order,
    // so four permutations suffice and fit in the node's former padding.
    private struct ChildOrder
    {
        private fixed byte rank[4 * 8];

        public void Split(int slot, int count, int axis)
        {
            for (int octant = 0; octant < 4; ++octant)
            {
                int start = octant * 8;
                int prev = rank[start + slot];
                for (int i = start; i < start + count; ++i)
                    if (rank[i] > prev)
                        ++rank[i];
                int reverse = (octant >> axis) & 1;
                rank[start + slot] = (byte)(prev + reverse);
                rank[start + count] = (byte)(prev + 1 - reverse);
            }
        }

        public void Pack(MBVH8Node* node, int count)
        {
            for (int octant = 0; octant < 4; ++octant)
            {
                uint code = 0;
                for (int i = 0; i < count; ++i)
                    code |= (uint)rank[8 * octant + i] << (3 * i);
                node->Ranks[3 * octant] = (byte)code;
                node->Ranks[3 * octant + 1] = (byte)(code >> 8);
                node->Ranks[3 * octant + 2] = (byte)(code >> 16);
            }
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static int Octant(in Ray ray) =>
        (float.IsNegative(ray.d.x) ? 1 : 0) |
        (float.IsNegative(ray.d.y) ? 2 : 0) |
        (float.IsNegative(ray.d.z) ? 4 : 0);

    // A nonzero nibble holds a live child at its original visit rank.
    private static uint OrderedChildren(MBVH8Node* node, uint mask, int octant)
    {
        int pos = 3 * (octant >= 4 ? octant ^ 7 : octant);
        uint ranks = (uint)(node->Ranks[pos] | node->Ranks[pos + 1] << 8 | node->Ranks[pos + 2] << 16);
        if (octant >= 4)
            ranks = ~ranks;
        uint ordered = 0;
        while (mask != 0)
        {
            int lane = BitOperations.TrailingZeroCount(mask);
            mask &= mask - 1;
            int rank = (int)(ranks >> (3 * lane)) & 7;
            ordered |= (uint)(8 | lane) << (4 * rank);
        }
        return ordered;
    }

    private const uint HasDegenerate = 1u << 31;
    private const uint MultiBlock = 1u << 30;

    // Preorder packet code. A lane takes one zero bit, a split takes a
    // one and two axis bits. Axis 3 joins lanes in the same binary leaf.
    // Eight lanes and seven splits need at most 29 bits.
    private static uint EncodePacket(TopNode[] tops, TaskTree[] trees, NodeRef node)
    {
        int axis = SplitAxis(tops, trees, node);
        if (axis < 0)
        {
            uint code = 0;
            int count = GetSubtreePrims(tops, trees, node);
            for (int i = 1; i < count; ++i)
                code = (code << 3) | 7;
            return code;
        }
        GetBinaryChildren(tops, trees, node, out var left, out var right);
        int rightShift = 4 * GetSubtreePrims(tops, trees, left);
        return 1u | ((uint)axis << 1) | (EncodePacket(tops, trees, left) << 3) |
               (EncodePacket(tops, trees, right) << rightShift);
    }

    private static uint DecodeLanes(ref uint code, int octant, ref int index)
    {
        if ((code & 1) == 0)
        {
            code >>= 1;
            return (uint)(8 | index++);
        }
        int axis = (int)(code >> 1) & 3;
        code >>= 3;
        int begin = index;
        uint left = DecodeLanes(ref code, octant, ref index);
        int mid = index;
        uint right = DecodeLanes(ref code, octant, ref index);
        return (octant & (1 << axis)) != 0 ? right | left << (4 * (index - mid))
                                            : left | right << (4 * (mid - begin));
    }

    private static uint GroupMask(ref uint code, ref int index, uint target)
    {
        if ((code & 1) == 0)
        {
            code >>= 1;
            return 1u << index++;
        }
        int axis = (int)(code >> 1) & 3;
        code >>= 3;
        uint left = GroupMask(ref code, ref index, target);
        uint right = GroupMask(ref code, ref index, target);
        return axis == 3 ? left | right : (left & target) != 0 ? left : right;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Bounds3f TriangleBounds(Tri8Verts* block, int lane) =>
        Union(new Bounds3f(new Point3f(block->P0X[lane], block->P0Y[lane], block->P0Z[lane]),
                           new Point3f(block->P1X[lane], block->P1Y[lane], block->P1Z[lane])),
              new Point3f(block->P2X[lane], block->P2Y[lane], block->P2Z[lane]));

    // The quantized bounds are conservative. Recheck the original leaf
    // after a projected hit. All its lanes share one bounds test, even
    // after a previous hit in this leaf shortened the ray.
    private static bool TriangleLeafHit(Tri8Verts* block, int lane, in Ray ray,
                                        float limit, uint code, int previous)
    {
        if ((code & MultiBlock) != 0)
            return true;
        if (previous == -1)
            limit = NextFloatUp(limit);
        Bounds3f bounds = TriangleBounds(block, lane);
        if (BVHAggregate.IntersectSlabs(bounds, ray, limit))
            return true;
        int index = 0;
        uint group = GroupMask(ref code, ref index, 1u << lane);
        if (previous >= 0 && (group & (1u << previous)) != 0)
            return true;
        group &= ~(1u << lane);
        if (group == 0)
            return false;
        for (; group != 0; group &= group - 1)
            bounds = Union(bounds, TriangleBounds(block, BitOperations.TrailingZeroCount(group)));
        return BVHAggregate.IntersectSlabs(bounds, ray, limit);
    }
}
#endif
