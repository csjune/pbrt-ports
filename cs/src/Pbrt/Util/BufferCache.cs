// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/buffercache.h and buffercache.cpp
//
// LookupOrAdd() returns a shared array with the buffer's contents (pbrt
// returns a pointer to its copy). The global caches are created on first
// use instead of by InitBufferCaches().

using System.Runtime.InteropServices;

namespace Pbrt;

// BufferCache Definition
public sealed class BufferCache<T> where T : unmanaged
{
    private static readonly StatMemoryCounter redundantBufferBytes = new("Memory/Redundant vertex and index buffers");
    private static readonly StatPercent nBufferCacheHits = new("Geometry/Buffer cache hits");

    // BufferCache::Buffer Definition
    private readonly struct Buffer(T[] data, ulong hash) : IEquatable<Buffer>
    {
        public readonly T[] data = data;
        public readonly ulong hash = hash;

        public bool Equals(Buffer b) =>
            data.Length == b.data.Length && hash == b.hash &&
            MemoryMarshal.AsBytes(data.AsSpan()).SequenceEqual(MemoryMarshal.AsBytes(b.data.AsSpan()));

        public override bool Equals(object? obj) => obj is Buffer b && Equals(b);
        public override int GetHashCode() => (int)hash;
    }

    private readonly ref struct BufferLookup(ReadOnlySpan<T> data, ulong hash)
    {
        public readonly ReadOnlySpan<T> data = data;
        public readonly ulong hash = hash;
    }

    private sealed class BufferComparer : IEqualityComparer<Buffer>, IAlternateEqualityComparer<BufferLookup, Buffer>
    {
        public static readonly BufferComparer Instance = new();

        public bool Equals(Buffer x, Buffer y) => x.Equals(y);
        public int GetHashCode(Buffer obj) => (int)obj.hash;

        public bool Equals(BufferLookup alternate, Buffer other) =>
            alternate.data.Length == other.data.Length && alternate.hash == other.hash &&
            MemoryMarshal.AsBytes(alternate.data).SequenceEqual(MemoryMarshal.AsBytes(other.data.AsSpan()));

        public int GetHashCode(BufferLookup alternate) => (int)alternate.hash;

        public Buffer Create(BufferLookup alternate)
        {
            T[] copy = GC.AllocateUninitializedArray<T>(alternate.data.Length);
            alternate.data.CopyTo(copy);
            return new Buffer(copy, alternate.hash);
        }
    }

    // BufferCache Private Members
    private const int logShards = 6;
    private const int nShards = 1 << logShards;
    private readonly ReaderWriterLockSlim[] mutex = new ReaderWriterLockSlim[nShards];
    private readonly HashSet<Buffer>[] cache = new HashSet<Buffer>[nShards];
    private long bytesUsed;

    public BufferCache()
    {
        for (int i = 0; i < nShards; ++i)
        {
            mutex[i] = new ReaderWriterLockSlim();
            cache[i] = new HashSet<Buffer>(BufferComparer.Instance);
        }
    }

    // BufferCache Public Methods
    public unsafe T[] LookupOrAdd(ReadOnlySpan<T> buf)
    {
        nBufferCacheHits.Denom();
        long byteCount = (long)buf.Length * sizeof(T);
        // MemoryMarshal.AsBytes throws OverflowException when byteCount > int.MaxValue.
        // Bypass cache cleanly for >2 GiB buffers using 64-bit MemoryCopy.
        if (byteCount > int.MaxValue)
        {
            T[] largeCopy = GC.AllocateUninitializedArray<T>(buf.Length);
            fixed (T* pSrc = buf)
            fixed (T* pDst = largeCopy)
                System.Buffer.MemoryCopy(pSrc, pDst, byteCount, byteCount);
            Interlocked.Add(ref bytesUsed, byteCount);
            return largeCopy;
        }

        // Return the cached array if _buf_ contents are already in the cache
        ulong hash = HashBuffer(buf);
        BufferLookup lookupKey = new(buf, hash);
        int shardIndex = (int)((uint)hash >> (32 - logShards));
        DCHECK(shardIndex >= 0 && shardIndex < nShards);
        mutex[shardIndex].EnterReadLock();
        try
        {
            if (cache[shardIndex].GetAlternateLookup<BufferLookup>().TryGetValue(lookupKey, out Buffer found))
            {
                nBufferCacheHits.Num();
                redundantBufferBytes.Add(byteCount);
                return found.data;
            }
        }
        finally
        {
            mutex[shardIndex].ExitReadLock();
        }

        // Add _buf_ contents to cache and return the cached copy
        mutex[shardIndex].EnterWriteLock();
        try
        {
            var lookup = cache[shardIndex].GetAlternateLookup<BufferLookup>();
            // Handle the case of another thread adding the buffer first
            if (lookup.TryGetValue(lookupKey, out Buffer found))
            {
                nBufferCacheHits.Num();
                redundantBufferBytes.Add(byteCount);
                return found.data;
            }

            T[] copy = GC.AllocateUninitializedArray<T>(buf.Length);
            buf.CopyTo(copy);
            cache[shardIndex].Add(new Buffer(copy, hash));
            Interlocked.Add(ref bytesUsed, byteCount);
            return copy;
        }
        finally
        {
            mutex[shardIndex].ExitWriteLock();
        }
    }

    // Zero-copy variant for caller-owned arrays: adopts ownedBuf directly on cache miss instead of allocating a second copy.
    internal unsafe T[] LookupOrAdopt(T[] ownedBuf)
    {
        nBufferCacheHits.Denom();
        long byteCount = (long)ownedBuf.Length * sizeof(T);
        if (byteCount > int.MaxValue)
        {
            Interlocked.Add(ref bytesUsed, byteCount);
            return ownedBuf;
        }

        ReadOnlySpan<T> buf = ownedBuf;
        ulong hash = HashBuffer(buf);
        BufferLookup lookupKey = new(buf, hash);
        int shardIndex = (int)((uint)hash >> (32 - logShards));
        DCHECK(shardIndex >= 0 && shardIndex < nShards);
        mutex[shardIndex].EnterReadLock();
        try
        {
            if (cache[shardIndex].GetAlternateLookup<BufferLookup>().TryGetValue(lookupKey, out Buffer found))
            {
                nBufferCacheHits.Num();
                redundantBufferBytes.Add(byteCount);
                return found.data;
            }
        }
        finally
        {
            mutex[shardIndex].ExitReadLock();
        }

        mutex[shardIndex].EnterWriteLock();
        try
        {
            var lookup = cache[shardIndex].GetAlternateLookup<BufferLookup>();
            if (lookup.TryGetValue(lookupKey, out Buffer found))
            {
                nBufferCacheHits.Num();
                redundantBufferBytes.Add(byteCount);
                return found.data;
            }

            cache[shardIndex].Add(new Buffer(ownedBuf, hash));
            Interlocked.Add(ref bytesUsed, byteCount);
            return ownedBuf;
        }
        finally
        {
            mutex[shardIndex].ExitWriteLock();
        }
    }

    internal void Clear()
    {
        for (int i = 0; i < nShards; ++i)
        {
            mutex[i].EnterWriteLock();
            try
            {
                cache[i].Clear();
                cache[i].TrimExcess();
            }
            finally
            {
                mutex[i].ExitWriteLock();
            }
        }
        Interlocked.Exchange(ref bytesUsed, 0);
    }

    public long BytesUsed() => Interlocked.Read(ref bytesUsed);
}

// BufferCache Global Definitions
public static class BufferCaches
{
    public static readonly BufferCache<int> intBufferCache = new();
    public static readonly BufferCache<Point2f> point2BufferCache = new();
    public static readonly BufferCache<Point3f> point3BufferCache = new();
    public static readonly BufferCache<Vector3f> vector3BufferCache = new();
    public static readonly BufferCache<Normal3f> normal3BufferCache = new();

    internal static void Clear()
    {
        intBufferCache.Clear();
        point2BufferCache.Clear();
        point3BufferCache.Clear();
        vector3BufferCache.Clear();
        normal3BufferCache.Clear();
    }
}
