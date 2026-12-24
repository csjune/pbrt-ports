// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/hash_test.cpp

namespace Pbrt.Tests;

public class HashTests
{
#if !PBRT_FLOAT_AS_DOUBLE
    [Fact]
    public void MixMaterialKeyOrderAndSelection()
    {
        // v4 HashFloat(p, wo, uint64_t(0), uint64_t(1)) with fixed handles.
        Point3f p = new(0.25f, 0.5f, 2);
        Vector3f wo = new(0, 0, -1);
        Assert.Equal(0.930916369f, HashFloat(p, wo, 0L, 1L));
        Assert.Equal(0.4157850444f, HashFloat(p, wo, 1L, 0L));
        Assert.Equal(0.7869525552f, HashFloat(p, new Vector3f(-0f, 0, -1), 0L, 1L));
        int count = 0;
        ulong first = 0;
        for (int i = 0; i < 65536; ++i)
        {
            if (HashFloat(new Point3f(i, 0.5f, 2), wo, 0L, 1L) > 0.375f)
                continue;
            ++count;
            if (i < 64) first |= 1UL << i;
        }
        Assert.Equal(0xa810d019101dc562UL, first);
        Assert.Equal(24464, count);
    }
#endif

    [Fact]
    public void VarArgs()
    {
        long[] buf = [1, -12511, 31415821, 37];
        for (int i = 0; i < 4; ++i)
            Assert.Equal(HashBuffer<long>(buf.AsSpan(i, 1)), Hash(buf[i]));
    }

    [Fact]
    public void Collisions()
    {
        // (As in pbrt's test, nothing is ever inserted into the sets, so
        // this only checks that no hash equals its input.)
        HashSet<uint> low = [], high = [];
        HashSet<ulong> full = [];

        int lowCollisions = 0, highCollisions = 0;
        int fullCollisions = 0;
        int same = 0;
        for (int i = 0; i < 10000000; ++i)
        {
            ulong h = Hash(i);

            if (h == (ulong)i)
                ++same;

            if (low.Contains((uint)h))
                ++lowCollisions;
            if (high.Contains((uint)(h >> 32)))
                ++highCollisions;
            if (full.Contains(h >> 32))
                ++fullCollisions;
        }

        // It's actually potentially legit if any of these hit; it should
        // shouldn't happen a lot.
        Assert.Equal(0, same);
        Assert.Equal(0, lowCollisions);
        Assert.Equal(0, highCollisions);
        Assert.Equal(0, fullCollisions);
    }

    [Fact]
    public void Unaligned()
    {
        ulong[] buf = [0xfacebeef, 0x65028088, 0x13372048];
        byte[] cbuf = new byte[sizeof(ulong) * 3 + 8];
        for (int delta = 0; delta < 8; ++delta)
        {
            System.Runtime.InteropServices.MemoryMarshal.AsBytes(buf.AsSpan()).CopyTo(cbuf.AsSpan(delta));
            Assert.Equal(HashBuffer<ulong>(buf), HashBuffer<byte>(cbuf.AsSpan(delta, sizeof(ulong) * 3)));
        }
    }
}
