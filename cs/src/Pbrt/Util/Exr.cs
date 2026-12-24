// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// OpenEXR reading and writing for ImageIO.cs, in place of the OpenEXR
// library (src/ext/openexr) that pbrt uses.
//
// Reading supports scanline and tiled images (level 0 of mipmapped/ripmapped
// ones) with NONE, RLE, ZIPS, ZIP, PIZ, PXR24, B44, B44A, DWAA and DWAB
// compression; the decompressors are ports of OpenEXR's
// (src/lib/OpenEXRCore/internal_{rle,zip,piz,huf,pxr24,b44,dwa*}.c, OpenEXR
// 3.3.1, BSD-3-Clause, Copyright Contributors to the OpenEXR Project; DWA is
// in ExrDwa.cs). Of a multi-part file, the first part is read, as pbrt's
// Imf::InputFile does. Deep images and subsampled channels are not
// supported (pbrt's Imf::InputFile can't read subsampled channels into its
// frame buffer either). Writing produces
// scanline files with ZIP compression, which is what pbrt's
// Imf::OutputFile writes by default.

using System.Buffers;
using System.Buffers.Binary;
using System.IO.Compression;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;
using System.Text;

namespace Pbrt;

internal static partial class Exr
{
    public sealed class ExrException(string message) : Exception(message);

    public enum PixelType { UInt = 0, Half = 1, Float = 2 }

    public enum Compression
    {
        None = 0, RLE = 1, ZIPS = 2, ZIP = 3, PIZ = 4, PXR24 = 5, B44 = 6, B44A = 7, DWAA = 8, DWAB = 9,
    }

    public readonly record struct Channel(string name, PixelType type, bool pLinear, int xSampling, int ySampling)
    {
        public int BytesPerSample => type == PixelType.Half ? 2 : 4;
    }

    public sealed record Attribute(string name, string type, byte[] value);

    private const int Magic = 20000630;
    private const int TiledFlag = 0x200, LongNamesFlag = 0x400, NonImageFlag = 0x800, MultipartFlag = 0x1000;

    private static int LinesPerBlock(Compression c) => c switch
    {
        Compression.None or Compression.RLE or Compression.ZIPS => 1,
        Compression.ZIP or Compression.PXR24 => 16,
        Compression.DWAB => 256,
        _ => 32,  // PIZ, B44, B44A, DWAA
    };

    ///////////////////////////////////////////////////////////////////////////
    // Reading

    public sealed class File
    {
        private readonly byte[] data;
        private readonly int chunkTableStart;

        public readonly List<Attribute> attributes = [];
        public readonly List<Channel> channels = [];
        public readonly Compression compression;
        // Non-inclusive bounds (pbrt's convention); OpenEXR's are inclusive.
        public readonly Bounds2i dataWindow, displayWindow;
        private readonly bool tiled, multipart;
        private readonly int tileXSize, tileYSize;

        internal File(byte[] data)
        {
            this.data = data;
            if (data.Length < 8 || BinaryPrimitives.ReadInt32LittleEndian(data) != Magic)
                throw new ExrException("not an OpenEXR file");
            int version = BinaryPrimitives.ReadInt32LittleEndian(data.AsSpan(4));
            if ((version & 0xff) != 2)
                throw new ExrException($"unsupported OpenEXR version {version & 0xff}");
            multipart = (version & MultipartFlag) != 0;
            if (!multipart && (version & NonImageFlag) != 0)
                throw new ExrException("deep OpenEXR files are not supported");
            tiled = (version & TiledFlag) != 0;

            // Read the header attributes. A multi-part file has a header for
            // each part, followed by an empty one; only the first part is
            // read.
            int pos = 8;
            for (int part = 0; ; ++part)
            {
                if (multipart && part > 0 && pos < data.Length && data[pos] == 0)
                {
                    ++pos;
                    break;
                }
                while (true)
                {
                    string name = ReadNullTerminated(data, ref pos);
                    if (name.Length == 0)
                        break;
                    string type = ReadNullTerminated(data, ref pos);
                    int size = ReadInt(data, ref pos);
                    if (size < 0 || size > data.Length - pos)
                        throw new ExrException($"attribute \"{name}\" extends past the end of the file");
                    if (part == 0)
                        attributes.Add(new Attribute(name, type, data.AsSpan(pos, size).ToArray()));
                    pos += size;
                }
                if (!multipart)
                    break;
            }
            // The first part's chunk offset table comes first.
            chunkTableStart = pos;

            if (Find("type", "string") is byte[] partType)
            {
                string t = DecodeString(partType);
                if (t is "deepscanline" or "deeptile")
                    throw new ExrException("deep OpenEXR files are not supported");
                if (multipart)
                    tiled = t == "tiledimage";
            }
            else if (multipart)
                throw new ExrException("missing type attribute in multi-part file");

            byte[] value = Find("channels", "chlist") ?? throw new ExrException("missing channels attribute");
            int vpos = 0;
            while (true)
            {
                string name = ReadNullTerminated(value, ref vpos);
                if (name.Length == 0)
                    break;
                PixelType type = (PixelType)ReadInt(value, ref vpos);
                if (vpos > value.Length - 4)
                    throw new ExrException("truncated channels attribute");
                bool pLinear = value[vpos] != 0;
                vpos += 4;
                int xSampling = ReadInt(value, ref vpos), ySampling = ReadInt(value, ref vpos);
                if (type is not (PixelType.UInt or PixelType.Half or PixelType.Float))
                    throw new ExrException($"channel \"{name}\" has invalid pixel type {(int)type}");
                if (xSampling != 1 || ySampling != 1)
                    throw new ExrException($"channel \"{name}\" is subsampled, which is not supported");
                channels.Add(new Channel(name, type, pLinear, xSampling, ySampling));
            }
            if (channels.Count == 0)
                throw new ExrException("empty channels attribute");

            value = Find("compression", "compression") ?? throw new ExrException("missing compression attribute");
            if (value.Length < 1)
                throw new ExrException("invalid compression attribute");
            compression = (Compression)value[0];
            if (compression > Compression.DWAB)
                throw new ExrException($"unknown compression type {(int)compression}");

            dataWindow = ReadBox2i(Find("dataWindow", "box2i") ?? throw new ExrException("missing dataWindow attribute"));
            displayWindow = ReadBox2i(Find("displayWindow", "box2i") ?? throw new ExrException("missing displayWindow attribute"));
            long dwWidth = (long)dataWindow.pMax.x - dataWindow.pMin.x;
            long dwHeight = (long)dataWindow.pMax.y - dataWindow.pMin.y;
            if (dataWindow.IsEmpty() || dwWidth <= 0 || dwHeight <= 0 || dwWidth > int.MaxValue || dwHeight > int.MaxValue)
                throw new ExrException("empty data window");
            long dispWidth = (long)displayWindow.pMax.x - displayWindow.pMin.x;
            long dispHeight = (long)displayWindow.pMax.y - displayWindow.pMin.y;
            if (displayWindow.IsEmpty() || dispWidth <= 0 || dispHeight <= 0 || dispWidth > int.MaxValue || dispHeight > int.MaxValue)
                throw new ExrException("empty display window");

            if (tiled)
            {
                value = Find("tiles", "tiledesc") ?? throw new ExrException("missing tiles attribute");
                if (value.Length < 8)
                    throw new ExrException("invalid tiles attribute");
                tileXSize = BinaryPrimitives.ReadInt32LittleEndian(value);
                tileYSize = BinaryPrimitives.ReadInt32LittleEndian(value.AsSpan(4));
                if (tileXSize <= 0 || tileYSize <= 0)
                    throw new ExrException("invalid tile size");
            }
        }

        public byte[]? Find(string name, string type)
        {
            foreach (Attribute a in attributes)
                if (a.name == name && a.type == type)
                    return a.value;
            return null;
        }

        public float? FindFloat(string name)
        {
            if (Find(name, "float") is not byte[] v)
                return null;
            if (v.Length != 4)
                throw new ExrException($"float attribute \"{name}\" has invalid size {v.Length}");
            return BinaryPrimitives.ReadSingleLittleEndian(v);
        }

        public int? FindInt(string name)
        {
            if (Find(name, "int") is not byte[] v)
                return null;
            if (v.Length != 4)
                throw new ExrException($"int attribute \"{name}\" has invalid size {v.Length}");
            return BinaryPrimitives.ReadInt32LittleEndian(v);
        }

        public float[]? FindM44f(string name) => Find(name, "m44f") is byte[] v ? ReadFloats(v, 16) : null;

        // red, green, blue and white xy.
        public float[]? FindChromaticities() =>
            Find("chromaticities", "chromaticities") is byte[] v ? ReadFloats(v, 8) : null;

        internal (int blockW, int blockH, int nx, int ny, int nChunks) ValidateChunkTable()
        {
            int w = dataWindow.pMax.x - dataWindow.pMin.x, h = dataWindow.pMax.y - dataWindow.pMin.y;
            int blockW, blockH, nx = 1, ny;
            long nChunksLong;
            if (tiled)
            {
                blockW = tileXSize;
                blockH = tileYSize;
                nx = (int)(((long)w + blockW - 1) / blockW);
                ny = (int)(((long)h + blockH - 1) / blockH);
                nChunksLong = (long)nx * ny;
            }
            else
            {
                blockW = w;
                blockH = LinesPerBlock(compression);
                ny = (int)(((long)h + blockH - 1) / blockH);
                nChunksLong = ny;
            }
            if (chunkTableStart > data.Length || nChunksLong > (data.Length - chunkTableStart) / 8)
                throw new ExrException("truncated chunk offset table");
            return (blockW, blockH, nx, ny, (int)nChunksLong);
        }

        private readonly struct ChunkInfo(int dataPos, int size, int x0, int y0, int bw, int bh)
        {
            public readonly int dataPos = dataPos, size = size, x0 = x0, y0 = y0, bw = bw, bh = bh;
        }

        // Reads all pixels into _dst_: channel-interleaved, channels in file
        // order, rows from dataWindow.pMin.y, samples little-endian.
        public void ReadPixels(Span<byte> dst)
        {
            int w = dataWindow.pMax.x - dataWindow.pMin.x, h = dataWindow.pMax.y - dataWindow.pMin.y;
            long pixelBytesL = 0;
            int[] channelOffset = new int[channels.Count];
            bool uniformHalf = true, uniformFour = true;
            for (int c = 0; c < channels.Count; ++c)
            {
                channelOffset[c] = (int)pixelBytesL;
                int bps = channels[c].BytesPerSample;
                if (bps != 2) uniformHalf = false;
                if (bps != 4) uniformFour = false;
                pixelBytesL += bps;
                if (pixelBytesL > int.MaxValue)
                    throw new ExrException("pixel size is too large");
            }
            int pixelBytes = (int)pixelBytesL;
            if ((long)w * h > int.MaxValue / pixelBytes || dst.Length != (long)w * h * pixelBytes)
                throw new ExrException("pixel buffer size doesn't match the image");

            var (blockW, blockH, nx, ny, nChunks) = ValidateChunkTable();

            // Pre-parse and validate all chunk headers deterministically before
            // dispatching parallel decompression and scatter.
            ChunkInfo[] chunks = new ChunkInfo[nChunks];
            bool[] seen = new bool[nChunks];
            bool allDisjoint = true;
            for (int i = 0; i < nChunks; ++i)
            {
                long offset = BinaryPrimitives.ReadInt64LittleEndian(data.AsSpan(chunkTableStart + 8 * i));
                if (offset <= 0 || offset > data.Length - 8)
                    throw new ExrException($"invalid offset for chunk {i}");
                int pos = (int)offset;
                // Chunks of multi-part files start with the part number.
                if (multipart && ReadInt(data, ref pos) != 0)
                    throw new ExrException($"chunk {i} belongs to another part");
                int x0, y0, slot;
                if (tiled)
                {
                    int tx = ReadInt(data, ref pos), ty = ReadInt(data, ref pos);
                    int lx = ReadInt(data, ref pos), ly = ReadInt(data, ref pos);
                    // Level 0 tiles come first in the offset table.
                    if (lx != 0 || ly != 0 || tx < 0 || ty < 0 || tx >= nx || ty >= ny)
                        throw new ExrException($"unexpected tile ({tx}, {ty}, {lx}, {ly})");
                    long x0L = (long)tx * blockW;
                    long y0L = (long)ty * blockH;
                    if (x0L >= w || y0L >= h)
                        throw new ExrException($"unexpected tile ({tx}, {ty}, {lx}, {ly})");
                    x0 = (int)x0L;
                    y0 = (int)y0L;
                    slot = ty * nx + tx;
                }
                else
                {
                    x0 = 0;
                    int chunkY = ReadInt(data, ref pos);
                    long y0L = (long)chunkY - dataWindow.pMin.y;
                    if (y0L < 0 || y0L >= h || y0L % blockH != 0)
                        throw new ExrException($"invalid scanline chunk y {chunkY}");
                    y0 = (int)y0L;
                    slot = y0 / blockH;
                }
                int size = ReadInt(data, ref pos);
                if (size < 0 || size > data.Length - pos)
                    throw new ExrException($"chunk {i} extends past the end of the file");

                int bw = Math.Min(blockW, w - x0), bh = Math.Min(blockH, h - y0);
                if (bw <= 0 || bh <= 0)
                    throw new ExrException($"chunk {i} is outside the data window");
                if (seen[slot])
                    allDisjoint = false;
                else
                    seen[slot] = true;
                chunks[i] = new ChunkInfo(pos, size, x0, y0, bw, bh);
            }

            if (ParallelJob.threadPool != null && RunningThreads() > 1 && nChunks >= 2 &&
                (long)w * h >= 4096 && allDisjoint)
            {
                using FastThreadLocal<DecompressScratch> threadScratch = new(() => new DecompressScratch());
                try
                {
                    unsafe
                    {
                        fixed (byte* dstPtr = dst)
                        {
                            nint dstAddr = (nint)dstPtr;
                            int dstLen = dst.Length;
                            ParallelFor(0, nChunks, (long start, long end) =>
                            {
                                DecompressScratch scratch = threadScratch.Value;
                                Span<byte> dstSpan = new((byte*)dstAddr, dstLen);
                                for (long ci = start; ci < end; ++ci)
                                {
                                    ChunkInfo ch = chunks[(int)ci];
                                    ReadOnlySpan<byte> block = DecompressInto(
                                        data.AsSpan(ch.dataPos, ch.size), compression, channels,
                                        ch.bw, ch.bh, ch.y0 + dataWindow.pMin.y, scratch);
                                    ScatterBlock(block, dstSpan, w, pixelBytes, channelOffset, channels,
                                                 uniformHalf, uniformFour, ch.x0, ch.y0, ch.bw, ch.bh);
                                }
                            });
                        }
                    }
                }
                finally
                {
                    threadScratch.ForAll(s => s.ReturnToPool());
                }
            }
            else
            {
                DecompressScratch scratch = new();
                try
                {
                    for (int i = 0; i < nChunks; ++i)
                    {
                        ChunkInfo ch = chunks[i];
                        ReadOnlySpan<byte> block = DecompressInto(
                            data.AsSpan(ch.dataPos, ch.size), compression, channels,
                            ch.bw, ch.bh, ch.y0 + dataWindow.pMin.y, scratch);
                        ScatterBlock(block, dst, w, pixelBytes, channelOffset, channels,
                                     uniformHalf, uniformFour, ch.x0, ch.y0, ch.bw, ch.bh);
                    }
                }
                finally
                {
                    scratch.ReturnToPool();
                }
            }
        }

        private static void ScatterBlock(ReadOnlySpan<byte> block, Span<byte> dst, int w, int pixelBytes, int[] channelOffset,
                                         List<Channel> channels, bool uniformHalf, bool uniformFour,
                                         int x0, int y0, int bw, int bh)
        {
            int nc = channels.Count;
            ref byte srcRef = ref MemoryMarshal.GetReference(block);
            ref byte dstRef = ref MemoryMarshal.GetReference(dst);

            if (nc == 1)
            {
                if (x0 == 0 && bw == w)
                {
                    int totalBytes = bh * w * pixelBytes;
                    Unsafe.CopyBlockUnaligned(ref Unsafe.Add(ref dstRef, y0 * w * pixelBytes), ref srcRef, (uint)totalBytes);
                }
                else
                {
                    int rowBytes = bw * pixelBytes;
                    for (int y = 0; y < bh; ++y)
                        Unsafe.CopyBlockUnaligned(
                            ref Unsafe.Add(ref dstRef, ((y0 + y) * w + x0) * pixelBytes),
                            ref Unsafe.Add(ref srcRef, y * rowBytes), (uint)rowBytes);
                }
                return;
            }

            if (uniformHalf && nc == 3)
            {
                int planeBytes = 2 * bw;
                int lineBytes = 6 * bw;
                if (Ssse3.IsSupported && bw >= 8)
                {
                    Vector128<byte> m0R128 = Vector128.Create((byte)0, 1, 0x80, 0x80, 0x80, 0x80, 2, 3, 0x80, 0x80, 0x80, 0x80, 4, 5, 0x80, 0x80);
                    Vector128<byte> m0G128 = Vector128.Create((byte)0x80, 0x80, 0, 1, 0x80, 0x80, 0x80, 0x80, 2, 3, 0x80, 0x80, 0x80, 0x80, 4, 5);
                    Vector128<byte> m0B128 = Vector128.Create((byte)0x80, 0x80, 0x80, 0x80, 0, 1, 0x80, 0x80, 0x80, 0x80, 2, 3, 0x80, 0x80, 0x80, 0x80);
                    Vector128<byte> m1R128 = Vector128.Create((byte)0x80, 0x80, 6, 7, 0x80, 0x80, 0x80, 0x80, 8, 9, 0x80, 0x80, 0x80, 0x80, 10, 11);
                    Vector128<byte> m1G128 = Vector128.Create((byte)0x80, 0x80, 0x80, 0x80, 6, 7, 0x80, 0x80, 0x80, 0x80, 8, 9, 0x80, 0x80, 0x80, 0x80);
                    Vector128<byte> m1B128 = Vector128.Create((byte)4, 5, 0x80, 0x80, 0x80, 0x80, 6, 7, 0x80, 0x80, 0x80, 0x80, 8, 9, 0x80, 0x80);
                    Vector128<byte> m2R128 = Vector128.Create((byte)0x80, 0x80, 0x80, 0x80, 12, 13, 0x80, 0x80, 0x80, 0x80, 14, 15, 0x80, 0x80, 0x80, 0x80);
                    Vector128<byte> m2G128 = Vector128.Create((byte)10, 11, 0x80, 0x80, 0x80, 0x80, 12, 13, 0x80, 0x80, 0x80, 0x80, 14, 15, 0x80, 0x80);
                    Vector128<byte> m2B128 = Vector128.Create((byte)0x80, 0x80, 10, 11, 0x80, 0x80, 0x80, 0x80, 12, 13, 0x80, 0x80, 0x80, 0x80, 14, 15);
                    if (Avx2.IsSupported && bw >= 16)
                    {
                        Vector256<byte> m0R = Vector256.Create(m0R128, m0R128);
                        Vector256<byte> m0G = Vector256.Create(m0G128, m0G128);
                        Vector256<byte> m0B = Vector256.Create(m0B128, m0B128);
                        Vector256<byte> m1R = Vector256.Create(m1R128, m1R128);
                        Vector256<byte> m1G = Vector256.Create(m1G128, m1G128);
                        Vector256<byte> m1B = Vector256.Create(m1B128, m1B128);
                        Vector256<byte> m2R = Vector256.Create(m2R128, m2R128);
                        Vector256<byte> m2G = Vector256.Create(m2G128, m2G128);
                        Vector256<byte> m2B = Vector256.Create(m2B128, m2B128);
                        for (int y = 0; y < bh; ++y)
                        {
                            ref byte r0 = ref Unsafe.Add(ref srcRef, y * lineBytes);
                            ref byte r1 = ref Unsafe.Add(ref r0, planeBytes);
                            ref byte r2 = ref Unsafe.Add(ref r1, planeBytes);
                            ref byte d = ref Unsafe.Add(ref dstRef, ((y0 + y) * w + x0) * 6);
                            int x = 0;
                            for (; x + 16 <= bw; x += 16)
                            {
                                nuint so = (nuint)(2 * x);
                                Vector256<byte> c0 = Vector256.LoadUnsafe(ref r0, so);
                                Vector256<byte> c1 = Vector256.LoadUnsafe(ref r1, so);
                                Vector256<byte> c2 = Vector256.LoadUnsafe(ref r2, so);
                                Vector256<byte> o0 = Avx2.Or(Avx2.Or(Avx2.Shuffle(c0, m0R), Avx2.Shuffle(c1, m0G)), Avx2.Shuffle(c2, m0B));
                                Vector256<byte> o1 = Avx2.Or(Avx2.Or(Avx2.Shuffle(c0, m1R), Avx2.Shuffle(c1, m1G)), Avx2.Shuffle(c2, m1B));
                                Vector256<byte> o2 = Avx2.Or(Avx2.Or(Avx2.Shuffle(c0, m2R), Avx2.Shuffle(c1, m2G)), Avx2.Shuffle(c2, m2B));
                                nuint doff = (nuint)(6 * x);
                                Avx2.Permute2x128(o0, o1, 0x20).StoreUnsafe(ref d, doff);
                                Avx2.Permute2x128(o2, o0, 0x30).StoreUnsafe(ref d, doff + 32);
                                Avx2.Permute2x128(o1, o2, 0x31).StoreUnsafe(ref d, doff + 64);
                            }
                            if (x + 8 <= bw)
                            {
                                nuint so = (nuint)(2 * x);
                                Vector128<byte> c0 = Vector128.LoadUnsafe(ref r0, so);
                                Vector128<byte> c1 = Vector128.LoadUnsafe(ref r1, so);
                                Vector128<byte> c2 = Vector128.LoadUnsafe(ref r2, so);
                                nuint doff = (nuint)(6 * x);
                                Sse2.Or(Sse2.Or(Ssse3.Shuffle(c0, m0R128), Ssse3.Shuffle(c1, m0G128)), Ssse3.Shuffle(c2, m0B128)).StoreUnsafe(ref d, doff);
                                Sse2.Or(Sse2.Or(Ssse3.Shuffle(c0, m1R128), Ssse3.Shuffle(c1, m1G128)), Ssse3.Shuffle(c2, m1B128)).StoreUnsafe(ref d, doff + 16);
                                Sse2.Or(Sse2.Or(Ssse3.Shuffle(c0, m2R128), Ssse3.Shuffle(c1, m2G128)), Ssse3.Shuffle(c2, m2B128)).StoreUnsafe(ref d, doff + 32);
                                x += 8;
                            }
                            for (; x < bw; ++x)
                            {
                                int so = 2 * x, doff = 6 * x;
                                Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r0, so)));
                                Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 2), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r1, so)));
                                Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 4), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r2, so)));
                            }
                        }
                        return;
                    }

                    for (int y = 0; y < bh; ++y)
                    {
                        ref byte r0 = ref Unsafe.Add(ref srcRef, y * lineBytes);
                        ref byte r1 = ref Unsafe.Add(ref r0, planeBytes);
                        ref byte r2 = ref Unsafe.Add(ref r1, planeBytes);
                        ref byte d = ref Unsafe.Add(ref dstRef, ((y0 + y) * w + x0) * 6);
                        int x = 0;
                        for (; x + 8 <= bw; x += 8)
                        {
                            nuint so = (nuint)(2 * x);
                            Vector128<byte> c0 = Vector128.LoadUnsafe(ref r0, so);
                            Vector128<byte> c1 = Vector128.LoadUnsafe(ref r1, so);
                            Vector128<byte> c2 = Vector128.LoadUnsafe(ref r2, so);
                            nuint doff = (nuint)(6 * x);
                            Sse2.Or(Sse2.Or(Ssse3.Shuffle(c0, m0R128), Ssse3.Shuffle(c1, m0G128)), Ssse3.Shuffle(c2, m0B128)).StoreUnsafe(ref d, doff);
                            Sse2.Or(Sse2.Or(Ssse3.Shuffle(c0, m1R128), Ssse3.Shuffle(c1, m1G128)), Ssse3.Shuffle(c2, m1B128)).StoreUnsafe(ref d, doff + 16);
                            Sse2.Or(Sse2.Or(Ssse3.Shuffle(c0, m2R128), Ssse3.Shuffle(c1, m2G128)), Ssse3.Shuffle(c2, m2B128)).StoreUnsafe(ref d, doff + 32);
                        }
                        for (; x < bw; ++x)
                        {
                            int so = 2 * x, doff = 6 * x;
                            Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r0, so)));
                            Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 2), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r1, so)));
                            Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 4), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r2, so)));
                        }
                    }
                    return;
                }

                for (int y = 0; y < bh; ++y)
                {
                    ref byte r0 = ref Unsafe.Add(ref srcRef, y * lineBytes);
                    ref byte r1 = ref Unsafe.Add(ref r0, planeBytes);
                    ref byte r2 = ref Unsafe.Add(ref r1, planeBytes);
                    ref byte d = ref Unsafe.Add(ref dstRef, ((y0 + y) * w + x0) * 6);
                    for (int x = 0, so = 0, doff = 0; x < bw; ++x, so += 2, doff += 6)
                    {
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r0, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 2), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r1, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 4), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r2, so)));
                    }
                }
                return;
            }

            if (uniformHalf && nc == 4)
            {
                int planeBytes = 2 * bw;
                int lineBytes = 8 * bw;
                for (int y = 0; y < bh; ++y)
                {
                    ref byte r0 = ref Unsafe.Add(ref srcRef, y * lineBytes);
                    ref byte r1 = ref Unsafe.Add(ref r0, planeBytes);
                    ref byte r2 = ref Unsafe.Add(ref r1, planeBytes);
                    ref byte r3 = ref Unsafe.Add(ref r2, planeBytes);
                    ref byte d = ref Unsafe.Add(ref dstRef, ((y0 + y) * w + x0) * 8);
                    int x = 0;
                    if (Sse2.IsSupported && bw >= 8)
                    {
                        for (; x + 8 <= bw; x += 8)
                        {
                            nuint so = (nuint)(2 * x);
                            Vector128<ushort> c0 = Vector128.LoadUnsafe(ref r0, so).AsUInt16();
                            Vector128<ushort> c1 = Vector128.LoadUnsafe(ref r1, so).AsUInt16();
                            Vector128<ushort> c2 = Vector128.LoadUnsafe(ref r2, so).AsUInt16();
                            Vector128<ushort> c3 = Vector128.LoadUnsafe(ref r3, so).AsUInt16();
                            Vector128<ushort> rgLo = Sse2.UnpackLow(c0, c1);
                            Vector128<ushort> rgHi = Sse2.UnpackHigh(c0, c1);
                            Vector128<ushort> baLo = Sse2.UnpackLow(c2, c3);
                            Vector128<ushort> baHi = Sse2.UnpackHigh(c2, c3);
                            nuint doff = (nuint)(8 * x);
                            Sse2.UnpackLow(rgLo.AsUInt32(), baLo.AsUInt32()).AsByte().StoreUnsafe(ref d, doff);
                            Sse2.UnpackHigh(rgLo.AsUInt32(), baLo.AsUInt32()).AsByte().StoreUnsafe(ref d, doff + 16);
                            Sse2.UnpackLow(rgHi.AsUInt32(), baHi.AsUInt32()).AsByte().StoreUnsafe(ref d, doff + 32);
                            Sse2.UnpackHigh(rgHi.AsUInt32(), baHi.AsUInt32()).AsByte().StoreUnsafe(ref d, doff + 48);
                        }
                    }
                    for (; x < bw; ++x)
                    {
                        int so = 2 * x, doff = 8 * x;
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r0, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 2), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r1, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 4), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r2, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 6), Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref r3, so)));
                    }
                }
                return;
            }

            if (uniformFour && nc == 3)
            {
                int planeBytes = 4 * bw;
                int lineBytes = 12 * bw;
                for (int y = 0; y < bh; ++y)
                {
                    ref byte r0 = ref Unsafe.Add(ref srcRef, y * lineBytes);
                    ref byte r1 = ref Unsafe.Add(ref r0, planeBytes);
                    ref byte r2 = ref Unsafe.Add(ref r1, planeBytes);
                    ref byte d = ref Unsafe.Add(ref dstRef, ((y0 + y) * w + x0) * 12);
                    int x = 0;
                    if (Avx.IsSupported && bw >= 8)
                    {
                        for (; x + 8 <= bw; x += 8)
                        {
                            nuint so = (nuint)(4 * x);
                            Vector256<float> c0 = Vector256.LoadUnsafe(ref r0, so).AsSingle();
                            Vector256<float> c1 = Vector256.LoadUnsafe(ref r1, so).AsSingle();
                            Vector256<float> c2 = Vector256.LoadUnsafe(ref r2, so).AsSingle();
                            Vector256<float> rgLo = Avx.UnpackLow(c0, c1);
                            Vector256<float> rgHi = Avx.UnpackHigh(c0, c1);
                            Vector256<float> brLo = Avx.UnpackLow(c2, c0);
                            Vector256<float> brHi = Avx.UnpackHigh(c2, c0);
                            Vector256<float> gbLo = Avx.UnpackLow(c1, c2);
                            Vector256<float> gbHi = Avx.UnpackHigh(c1, c2);
                            Vector256<float> o0 = Avx.Shuffle(rgLo, brLo, 0xC4);
                            Vector256<float> o1 = Avx.Shuffle(gbLo, rgHi, 0x4E);
                            Vector256<float> o2 = Avx.Shuffle(brHi, gbHi, 0xEC);
                            nuint doff = (nuint)(12 * x);
                            Avx.Permute2x128(o0, o1, 0x20).AsByte().StoreUnsafe(ref d, doff);
                            Avx.Permute2x128(o2, o0, 0x30).AsByte().StoreUnsafe(ref d, doff + 32);
                            Avx.Permute2x128(o1, o2, 0x31).AsByte().StoreUnsafe(ref d, doff + 64);
                        }
                    }
                    if (Sse.IsSupported && x + 4 <= bw)
                    {
                        for (; x + 4 <= bw; x += 4)
                        {
                            nuint so = (nuint)(4 * x);
                            Vector128<float> c0 = Vector128.LoadUnsafe(ref r0, so).AsSingle();
                            Vector128<float> c1 = Vector128.LoadUnsafe(ref r1, so).AsSingle();
                            Vector128<float> c2 = Vector128.LoadUnsafe(ref r2, so).AsSingle();
                            Vector128<float> rgLo = Sse.UnpackLow(c0, c1);
                            Vector128<float> rgHi = Sse.UnpackHigh(c0, c1);
                            Vector128<float> brLo = Sse.UnpackLow(c2, c0);
                            Vector128<float> brHi = Sse.UnpackHigh(c2, c0);
                            Vector128<float> gbLo = Sse.UnpackLow(c1, c2);
                            Vector128<float> gbHi = Sse.UnpackHigh(c1, c2);
                            nuint doff = (nuint)(12 * x);
                            Sse.Shuffle(rgLo, brLo, 0xC4).AsByte().StoreUnsafe(ref d, doff);
                            Sse.Shuffle(gbLo, rgHi, 0x4E).AsByte().StoreUnsafe(ref d, doff + 16);
                            Sse.Shuffle(brHi, gbHi, 0xEC).AsByte().StoreUnsafe(ref d, doff + 32);
                        }
                    }
                    for (; x < bw; ++x)
                    {
                        int so = 4 * x, doff = 12 * x;
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff), Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref r0, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 4), Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref r1, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 8), Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref r2, so)));
                    }
                }
                return;
            }

            if (uniformFour && nc == 4)
            {
                int planeBytes = 4 * bw;
                int lineBytes = 16 * bw;
                for (int y = 0; y < bh; ++y)
                {
                    ref byte r0 = ref Unsafe.Add(ref srcRef, y * lineBytes);
                    ref byte r1 = ref Unsafe.Add(ref r0, planeBytes);
                    ref byte r2 = ref Unsafe.Add(ref r1, planeBytes);
                    ref byte r3 = ref Unsafe.Add(ref r2, planeBytes);
                    ref byte d = ref Unsafe.Add(ref dstRef, ((y0 + y) * w + x0) * 16);
                    int x = 0;
                    if (Sse2.IsSupported && bw >= 4)
                    {
                        for (; x + 4 <= bw; x += 4)
                        {
                            nuint so = (nuint)(4 * x);
                            Vector128<uint> c0 = Vector128.LoadUnsafe(ref r0, so).AsUInt32();
                            Vector128<uint> c1 = Vector128.LoadUnsafe(ref r1, so).AsUInt32();
                            Vector128<uint> c2 = Vector128.LoadUnsafe(ref r2, so).AsUInt32();
                            Vector128<uint> c3 = Vector128.LoadUnsafe(ref r3, so).AsUInt32();
                            Vector128<uint> rgLo = Sse2.UnpackLow(c0, c1);
                            Vector128<uint> rgHi = Sse2.UnpackHigh(c0, c1);
                            Vector128<uint> baLo = Sse2.UnpackLow(c2, c3);
                            Vector128<uint> baHi = Sse2.UnpackHigh(c2, c3);
                            nuint doff = (nuint)(16 * x);
                            Sse2.UnpackLow(rgLo.AsUInt64(), baLo.AsUInt64()).AsByte().StoreUnsafe(ref d, doff);
                            Sse2.UnpackHigh(rgLo.AsUInt64(), baLo.AsUInt64()).AsByte().StoreUnsafe(ref d, doff + 16);
                            Sse2.UnpackLow(rgHi.AsUInt64(), baHi.AsUInt64()).AsByte().StoreUnsafe(ref d, doff + 32);
                            Sse2.UnpackHigh(rgHi.AsUInt64(), baHi.AsUInt64()).AsByte().StoreUnsafe(ref d, doff + 48);
                        }
                    }
                    for (; x < bw; ++x)
                    {
                        int so = 4 * x, doff = 16 * x;
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff), Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref r0, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 4), Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref r1, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 8), Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref r2, so)));
                        Unsafe.WriteUnaligned(ref Unsafe.Add(ref d, doff + 12), Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref r3, so)));
                    }
                }
                return;
            }

            // General multi-channel scatter.
            int bpos = 0;
            for (int y = 0; y < bh; ++y)
            {
                int rowBase = ((y0 + y) * w + x0) * pixelBytes;
                for (int c = 0; c < nc; ++c)
                {
                    int bps = channels[c].BytesPerSample;
                    int o = rowBase + channelOffset[c];
                    if (bps == 2)
                    {
                        for (int x = 0; x < bw; ++x, bpos += 2, o += pixelBytes)
                            Unsafe.WriteUnaligned(ref Unsafe.Add(ref dstRef, o),
                                                  Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref srcRef, bpos)));
                    }
                    else
                    {
                        for (int x = 0; x < bw; ++x, bpos += 4, o += pixelBytes)
                            Unsafe.WriteUnaligned(ref Unsafe.Add(ref dstRef, o),
                                                  Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref srcRef, bpos)));
                    }
                }
            }
        }
    }

    public static File Read(byte[] data)
    {
        try
        {
            return new File(data);
        }
        catch (Exception e) when (e is IndexOutOfRangeException or ArgumentOutOfRangeException)
        {
            throw new ExrException("truncated or corrupt header");
        }
    }

    public static string DecodeString(byte[] v) => Encoding.UTF8.GetString(v);

    public static List<string> DecodeStringVector(byte[] v)
    {
        List<string> result = [];
        int pos = 0;
        while (pos <= v.Length - 4)
        {
            int n = ReadInt(v, ref pos);
            if (n < 0 || n > v.Length - pos)
                throw new ExrException("invalid string vector attribute");
            result.Add(Encoding.UTF8.GetString(v, pos, n));
            pos += n;
        }
        return result;
    }

    private static string ReadNullTerminated(byte[] data, ref int pos)
    {
        int start = pos;
        while (pos < data.Length && data[pos] != 0)
            ++pos;
        if (pos >= data.Length)
            throw new ExrException("truncated header");
        string s = Encoding.UTF8.GetString(data, start, pos - start);
        ++pos;
        return s;
    }

    private static int ReadInt(byte[] data, ref int pos)
    {
        if (pos < 0 || pos > data.Length - 4)
            throw new ExrException("truncated file");
        int v = BinaryPrimitives.ReadInt32LittleEndian(data.AsSpan(pos));
        pos += 4;
        return v;
    }

    private static float[] ReadFloats(byte[] v, int n)
    {
        if (v.Length != 4 * n)
            throw new ExrException("attribute has invalid size");
        float[] f = new float[n];
        for (int i = 0; i < n; ++i)
            f[i] = BinaryPrimitives.ReadSingleLittleEndian(v.AsSpan(4 * i));
        return f;
    }

    private static Bounds2i ReadBox2i(byte[] v)
    {
        if (v.Length != 16)
            throw new ExrException("box2i attribute has invalid size");
        int xMin = BinaryPrimitives.ReadInt32LittleEndian(v), yMin = BinaryPrimitives.ReadInt32LittleEndian(v.AsSpan(4));
        int xMax = BinaryPrimitives.ReadInt32LittleEndian(v.AsSpan(8)), yMax = BinaryPrimitives.ReadInt32LittleEndian(v.AsSpan(12));
        if (xMin > xMax || yMin > yMax)
            return new Bounds2i();
        if (xMax == int.MaxValue || yMax == int.MaxValue)
            throw new ExrException("box2i attribute overflows");
        return new Bounds2i(new Point2i(xMin, yMin), new Point2i(xMax + 1, yMax + 1));
    }

    ///////////////////////////////////////////////////////////////////////////
    // Decompression

    private sealed class DecompressScratch
    {
        public byte[]? BufA;
        public byte[]? BufB;
        public byte[]? PizBitmap;
        public ushort[]? PizLut;
        public ushort[]? PizWavBuf;
        public ulong[]? HufFreq;
        public Huffman.HufDec[]? HufDec;

        public byte[] EnsureBufA(int size)
        {
            if (BufA == null || BufA.Length < size)
            {
                if (BufA != null)
                    ArrayPool<byte>.Shared.Return(BufA);
                BufA = ArrayPool<byte>.Shared.Rent(size);
            }
            return BufA;
        }

        public byte[] EnsureBufB(int size)
        {
            if (BufB == null || BufB.Length < size)
            {
                if (BufB != null)
                    ArrayPool<byte>.Shared.Return(BufB);
                BufB = ArrayPool<byte>.Shared.Rent(size);
            }
            return BufB;
        }

        public void EnsurePiz(int wavLen, out byte[] bitmap, out ushort[] lut, out ushort[] wavbuf,
                              out ulong[] hufFreq, out Huffman.HufDec[] hufDec)
        {
            PizBitmap ??= ArrayPool<byte>.Shared.Rent(BITMAP_SIZE);
            PizLut ??= ArrayPool<ushort>.Shared.Rent(USHORT_RANGE);
            HufFreq ??= ArrayPool<ulong>.Shared.Rent(Huffman.HUF_ENCSIZE);
            HufDec ??= ArrayPool<Huffman.HufDec>.Shared.Rent(Huffman.HUF_DECSIZE);
            if (PizWavBuf == null || PizWavBuf.Length < wavLen)
            {
                if (PizWavBuf != null)
                    ArrayPool<ushort>.Shared.Return(PizWavBuf);
                PizWavBuf = ArrayPool<ushort>.Shared.Rent(wavLen);
            }
            bitmap = PizBitmap;
            lut = PizLut;
            wavbuf = PizWavBuf;
            hufFreq = HufFreq;
            hufDec = HufDec;
        }

        public void ReturnToPool()
        {
            if (BufA != null) { ArrayPool<byte>.Shared.Return(BufA); BufA = null; }
            if (BufB != null) { ArrayPool<byte>.Shared.Return(BufB); BufB = null; }
            if (PizBitmap != null) { ArrayPool<byte>.Shared.Return(PizBitmap); PizBitmap = null; }
            if (PizLut != null) { ArrayPool<ushort>.Shared.Return(PizLut); PizLut = null; }
            if (PizWavBuf != null) { ArrayPool<ushort>.Shared.Return(PizWavBuf); PizWavBuf = null; }
            if (HufFreq != null) { ArrayPool<ulong>.Shared.Return(HufFreq); HufFreq = null; }
            if (HufDec != null) { ArrayPool<Huffman.HufDec>.Shared.Return(HufDec, clearArray: true); HufDec = null; }
        }
    }

    // Returns the uncompressed block: for each of the _height_ lines, for
    // each channel, _width_ little-endian samples. Returned span points into
    // either _src_ or _scratch_.
    private static ReadOnlySpan<byte> DecompressInto(ReadOnlySpan<byte> src, Compression compression,
                                                     List<Channel> channels, int width, int height, int startY,
                                                     DecompressScratch scratch)
    {
        long lineBytes = 0;
        foreach (Channel c in channels)
        {
            lineBytes += (long)width * c.BytesPerSample;
            if (lineBytes > int.MaxValue)
                throw new ExrException("decompressed chunk size is too large");
        }
        long outSizeL = lineBytes * height;
        if (outSizeL < 0 || outSizeL > int.MaxValue)
            throw new ExrException("decompressed chunk size is too large");
        int outSize = (int)outSizeL;

        // Chunks that don't compress are stored as is (zero-copy).
        if (compression == Compression.None || src.Length == outSize)
        {
            if (src.Length != outSize)
                throw new ExrException("uncompressed chunk has the wrong size");
            return src;
        }

        switch (compression)
        {
            case Compression.RLE:
            {
                Span<byte> bufA = scratch.EnsureBufA(outSize).AsSpan(0, outSize);
                Span<byte> bufB = scratch.EnsureBufB(outSize).AsSpan(0, outSize);
                RleDecompressInto(src, bufA);
                UnpredictAndReorderInto(bufA, bufB);
                return bufB;
            }
            case Compression.ZIPS:
            case Compression.ZIP:
            {
                Span<byte> bufA = scratch.EnsureBufA(outSize).AsSpan(0, outSize);
                Span<byte> bufB = scratch.EnsureBufB(outSize).AsSpan(0, outSize);
                InflateInto(src, bufA);
                UnpredictAndReorderInto(bufA, bufB);
                return bufB;
            }
            case Compression.PIZ:
            {
                Span<byte> bufB = scratch.EnsureBufB(outSize).AsSpan(0, outSize);
                UndoPizInto(src, bufB, channels, width, height, scratch);
                return bufB;
            }
            case Compression.PXR24:
            {
                Span<byte> bufB = scratch.EnsureBufB(outSize).AsSpan(0, outSize);
                UndoPxr24Into(src, bufB, channels, width, height, scratch);
                return bufB;
            }
            case Compression.B44:
            case Compression.B44A:
            {
                Span<byte> bufB = scratch.EnsureBufB(outSize).AsSpan(0, outSize);
                UndoB44Into(src, bufB, channels, width, height, scratch);
                return bufB;
            }
            case Compression.DWAA:
            case Compression.DWAB:
            {
                byte[] dwa = UndoDwa(src, outSize, channels, width, height);
                if (dwa.Length != outSize)
                    throw new ExrException("corrupt chunk");
                return dwa;
            }
            default:
                throw new ExrException($"{compression} compression is not supported");
        }
    }

    private static unsafe void InflateInto(ReadOnlySpan<byte> src, Span<byte> dst)
    {
        int expectedSize = dst.Length;
        try
        {
            byte dummy = 0;
            fixed (byte* ptr = src)
            {
                byte* p = src.IsEmpty ? &dummy : ptr;
                using UnmanagedMemoryStream input = new(p, src.Length);
                using ZLibStream z = new(input, CompressionMode.Decompress);
                int n = 0;
                while (n < expectedSize)
                {
                    int r = z.Read(dst[n..]);
                    if (r == 0)
                        break;
                    n += r;
                }
                if (n != expectedSize)
                    throw new ExrException("corrupt chunk: zlib data is too short");
            }
        }
        catch (Exception e) when (e is InvalidDataException or IOException)
        {
            throw new ExrException($"corrupt chunk: {e.Message}");
        }
    }

    private static byte[] Inflate(ReadOnlySpan<byte> src, int expectedSize)
    {
        byte[] result = new byte[expectedSize];
        InflateInto(src, result);
        return result;
    }

    // internal_rle_decompress()
    private static void RleDecompressInto(ReadOnlySpan<byte> src, Span<byte> dst)
    {
        int outsz = dst.Length;
        int @in = 0, outbytes = 0;
        while (@in < src.Length)
        {
            sbyte n = (sbyte)src[@in];
            if (n < 0)
            {
                int count = -n;
                ++@in;
                if (count > src.Length - @in || count > outsz - outbytes)
                    throw new ExrException("corrupt RLE chunk");
                src.Slice(@in, count).CopyTo(dst[outbytes..]);
                @in += count;
                outbytes += count;
            }
            else
            {
                int count = n + 1;
                if (2 > src.Length - @in || count > outsz - outbytes)
                    throw new ExrException("corrupt RLE chunk");
                dst.Slice(outbytes, count).Fill(src[@in + 1]);
                outbytes += count;
                @in += 2;
            }
        }
        if (outbytes != outsz)
            throw new ExrException("corrupt RLE chunk");
    }

    private static byte[] RleDecompress(ReadOnlySpan<byte> src, int outsz)
    {
        byte[] dst = new byte[outsz];
        RleDecompressInto(src, dst);
        return dst;
    }

    // unpredict_and_reorder() / reconstruct() + interleave(): undoes the
    // byte predictor and the split into even and odd bytes.
    private static void UnpredictAndReorderInto(Span<byte> t, Span<byte> @out)
    {
        int len = t.Length;
        DCHECK_EQ(len, @out.Length);
        ref byte srcRef = ref MemoryMarshal.GetReference(t);
        if (len > 1)
        {
            int i = 1;
            if (Sse2.IsSupported && len >= 17)
            {
                Vector128<byte> v80 = Vector128.Create((byte)0x80);
                Vector128<byte> carry = Vector128.Create(srcRef);
                if (Ssse3.IsSupported)
                {
                    Vector128<byte> shuf15 = Vector128.Create((byte)15);
                    for (; i + 16 <= len; i += 16)
                    {
                        Vector128<byte> v = Sse2.Add(Vector128.LoadUnsafe(ref srcRef, (nuint)i), v80);
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 1));
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 2));
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 4));
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 8));
                        v = Sse2.Add(v, carry);
                        v.StoreUnsafe(ref srcRef, (nuint)i);
                        carry = Ssse3.Shuffle(v, shuf15);
                    }
                }
                else
                {
                    for (; i + 16 <= len; i += 16)
                    {
                        Vector128<byte> v = Sse2.Add(Vector128.LoadUnsafe(ref srcRef, (nuint)i), v80);
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 1));
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 2));
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 4));
                        v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 8));
                        v = Sse2.Add(v, carry);
                        v.StoreUnsafe(ref srcRef, (nuint)i);
                        carry = Vector128.Create(v.GetElement(15));
                    }
                }
            }
            byte prev = Unsafe.Add(ref srcRef, i - 1);
            for (; i < len; ++i)
            {
                prev = (byte)(prev + Unsafe.Add(ref srcRef, i) - 128);
                Unsafe.Add(ref srcRef, i) = prev;
            }
        }

        ref byte dstRef = ref MemoryMarshal.GetReference(@out);
        int t1 = 0, t2 = (len + 1) / 2, s = 0;
        if (Avx2.IsSupported && len >= 64)
        {
            while (t2 + 32 <= len)
            {
                Vector256<byte> v1 = Vector256.LoadUnsafe(ref srcRef, (nuint)t1);
                Vector256<byte> v2 = Vector256.LoadUnsafe(ref srcRef, (nuint)t2);
                Vector256<byte> lo = Avx2.UnpackLow(v1, v2);
                Vector256<byte> hi = Avx2.UnpackHigh(v1, v2);
                Avx2.Permute2x128(lo, hi, 0x20).StoreUnsafe(ref dstRef, (nuint)s);
                Avx2.Permute2x128(lo, hi, 0x31).StoreUnsafe(ref dstRef, (nuint)(s + 32));
                t1 += 32;
                t2 += 32;
                s += 64;
            }
        }
        if (Sse2.IsSupported)
        {
            while (t2 + 16 <= len)
            {
                Vector128<byte> v1 = Vector128.LoadUnsafe(ref srcRef, (nuint)t1);
                Vector128<byte> v2 = Vector128.LoadUnsafe(ref srcRef, (nuint)t2);
                Sse2.UnpackLow(v1, v2).StoreUnsafe(ref dstRef, (nuint)s);
                Sse2.UnpackHigh(v1, v2).StoreUnsafe(ref dstRef, (nuint)(s + 16));
                t1 += 16;
                t2 += 16;
                s += 32;
            }
        }
        while (s < len)
        {
            Unsafe.Add(ref dstRef, s++) = Unsafe.Add(ref srcRef, t1++);
            if (s < len)
                Unsafe.Add(ref dstRef, s++) = Unsafe.Add(ref srcRef, t2++);
        }
    }

    private static byte[] UnpredictAndReorder(byte[] t)
    {
        byte[] @out = new byte[t.Length];
        UnpredictAndReorderInto(t, @out);
        return @out;
    }

    // PIZ: wavelet transform + Huffman coding (internal_piz.c)
    private const int USHORT_RANGE = 1 << 16;
    private const int BITMAP_SIZE = USHORT_RANGE >> 3;

    private static ushort ReverseLutFromBitmap(ReadOnlySpan<byte> bitmap, Span<ushort> lut)
    {
        ref ushort lutRef = ref MemoryMarshal.GetReference(lut);
        int k = 0;
        // Entry 0 is always present regardless of bitmap[0] bit 0.
        lutRef = 0;
        k = 1;
        uint b0 = (uint)(bitmap[0] & ~1);
        while (b0 != 0)
        {
            int bit = BitOperations.TrailingZeroCount(b0);
            Unsafe.Add(ref lutRef, k++) = (ushort)bit;
            b0 &= b0 - 1;
        }
        for (int byteIdx = 1; byteIdx < BITMAP_SIZE; ++byteIdx)
        {
            uint b = bitmap[byteIdx];
            if (b == 0)
                continue;
            int baseVal = byteIdx << 3;
            while (b != 0)
            {
                int bit = BitOperations.TrailingZeroCount(b);
                Unsafe.Add(ref lutRef, k++) = (ushort)(baseVal + bit);
                b &= b - 1;
            }
        }
        int n = k - 1;
        if (k < USHORT_RANGE)
            lut[k..USHORT_RANGE].Clear();
        return (ushort)n;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void wdec14(ushort l, ushort h, out ushort a, out ushort b)
    {
        int hi = (short)h;
        int li = (short)l;
        int ai = li + (hi & 1) + (hi >> 1);
        a = (ushort)(short)ai;
        b = (ushort)(short)(ai - hi);
    }

    private const int A_OFFSET = 1 << 15;
    private const int MOD_MASK = (1 << 16) - 1;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void wdec16(ushort l, ushort h, out ushort a, out ushort b)
    {
        int m = l;
        int d = h;
        int bb = (m - (d >> 1)) & MOD_MASK;
        int aa = (d + bb - A_OFFSET) & MOD_MASK;
        b = (ushort)bb;
        a = (ushort)aa;
    }

    // wav_2D_decode(): _in_ is indexed from _i0_ with strides _ox_ and _oy_.
    private static void Wav2DDecode(ushort[] @in, int i0, int nx, int ox, int ny, int oy, ushort mx)
    {
        bool w14 = mx < (1 << 14);
        int n = (nx > ny) ? ny : nx;
        int p = 1;
        int p2;

        // Search max level
        while (p <= n)
            p <<= 1;
        p >>= 1;
        p2 = p;
        p >>= 1;

        ref ushort data = ref MemoryMarshal.GetArrayDataReference(@in);

        // Hierarchical loop on smaller dimension n
        while (p >= 1)
        {
            int py = i0;
            int ey = i0 + oy * (ny - p2);
            int oy1 = oy * p;
            int oy2 = oy * p2;
            int ox1 = ox * p;
            int ox2 = ox * p2;
            ushort i00, i01, i10, i11;

            if (w14)
            {
                // Y loop (14-bit wavelet)
                for (; py <= ey; py += oy2)
                {
                    int px = py;
                    int ex = py + ox * (nx - p2);

                    for (; px <= ex; px += ox2)
                    {
                        int p01 = px + ox1;
                        int p10 = px + oy1;
                        int p11 = p10 + ox1;

                        int a = (short)Unsafe.Add(ref data, px);
                        int b = (short)Unsafe.Add(ref data, p10);
                        int c = (short)Unsafe.Add(ref data, p01);
                        int d = (short)Unsafe.Add(ref data, p11);
                        int ii00 = (short)(a + (b & 1) + (b >> 1));
                        int ii10 = (short)(ii00 - b);
                        int ii01 = (short)(c + (d & 1) + (d >> 1));
                        int ii11 = (short)(ii01 - d);
                        a = ii00 + (ii01 & 1) + (ii01 >> 1);
                        b = a - ii01;
                        c = ii10 + (ii11 & 1) + (ii11 >> 1);
                        d = c - ii11;
                        Unsafe.Add(ref data, px) = (ushort)a;
                        Unsafe.Add(ref data, p01) = (ushort)b;
                        Unsafe.Add(ref data, p10) = (ushort)c;
                        Unsafe.Add(ref data, p11) = (ushort)d;
                    }

                    // Decode (1D) odd column (still in Y loop)
                    if ((nx & p) != 0)
                    {
                        int p10 = px + oy1;
                        wdec14(Unsafe.Add(ref data, px), Unsafe.Add(ref data, p10), out i00, out Unsafe.Add(ref data, p10));
                        Unsafe.Add(ref data, px) = i00;
                    }
                }

                // Decode (1D) odd line (must loop in X)
                if ((ny & p) != 0)
                {
                    int px = py;
                    int ex = py + ox * (nx - p2);

                    for (; px <= ex; px += ox2)
                    {
                        int p01 = px + ox1;
                        wdec14(Unsafe.Add(ref data, px), Unsafe.Add(ref data, p01), out i00, out Unsafe.Add(ref data, p01));
                        Unsafe.Add(ref data, px) = i00;
                    }
                }
            }
            else
            {
                // Y loop (16-bit wavelet)
                for (; py <= ey; py += oy2)
                {
                    int px = py;
                    int ex = py + ox * (nx - p2);

                    for (; px <= ex; px += ox2)
                    {
                        int p01 = px + ox1;
                        int p10 = px + oy1;
                        int p11 = p10 + ox1;

                        wdec16(Unsafe.Add(ref data, px), Unsafe.Add(ref data, p10), out i00, out i10);
                        wdec16(Unsafe.Add(ref data, p01), Unsafe.Add(ref data, p11), out i01, out i11);
                        wdec16(i00, i01, out Unsafe.Add(ref data, px), out Unsafe.Add(ref data, p01));
                        wdec16(i10, i11, out Unsafe.Add(ref data, p10), out Unsafe.Add(ref data, p11));
                    }

                    // Decode (1D) odd column (still in Y loop)
                    if ((nx & p) != 0)
                    {
                        int p10 = px + oy1;
                        wdec16(Unsafe.Add(ref data, px), Unsafe.Add(ref data, p10), out i00, out Unsafe.Add(ref data, p10));
                        Unsafe.Add(ref data, px) = i00;
                    }
                }

                // Decode (1D) odd line (must loop in X)
                if ((ny & p) != 0)
                {
                    int px = py;
                    int ex = py + ox * (nx - p2);

                    for (; px <= ex; px += ox2)
                    {
                        int p01 = px + ox1;
                        wdec16(Unsafe.Add(ref data, px), Unsafe.Add(ref data, p01), out i00, out Unsafe.Add(ref data, p01));
                        Unsafe.Add(ref data, px) = i00;
                    }
                }
            }

            // Next level
            p2 = p;
            p >>= 1;
        }
    }

    private static void UndoPizInto(ReadOnlySpan<byte> packed, Span<byte> @out, List<Channel> channels,
                                    int width, int height, DecompressScratch scratch)
    {
        // Validate header before renting/touching scratch buffers.
        int nBytes = 0;
        if (4 > packed.Length)
            throw new ExrException("corrupt PIZ chunk");
        ushort minNonZero = BinaryPrimitives.ReadUInt16LittleEndian(packed);
        ushort maxNonZero = BinaryPrimitives.ReadUInt16LittleEndian(packed[2..]);
        nBytes += 4;
        if (maxNonZero >= BITMAP_SIZE)
            throw new ExrException("corrupt PIZ chunk");
        int bitmapSrcPos = nBytes;
        int bitmapBytesToRead = 0;
        if (minNonZero <= maxNonZero)
        {
            bitmapBytesToRead = maxNonZero - minNonZero + 1;
            if (bitmapBytesToRead > packed.Length - nBytes)
                throw new ExrException("corrupt PIZ chunk");
            nBytes += bitmapBytesToRead;
        }

        if (4 > packed.Length - nBytes)
            throw new ExrException("corrupt PIZ chunk");
        int hufbytes = BinaryPrimitives.ReadInt32LittleEndian(packed[nBytes..]);
        nBytes += 4;
        if (hufbytes < 0 || hufbytes > packed.Length - nBytes)
            throw new ExrException("corrupt PIZ chunk");

        int nUshorts = @out.Length / 2;
        scratch.EnsurePiz(nUshorts, out byte[] bitmap, out ushort[] lut, out ushort[] wavbuf,
                          out ulong[] hufFreq, out Huffman.HufDec[] hufDec);

        Span<byte> bitmapSpan = bitmap.AsSpan(0, BITMAP_SIZE);
        bitmapSpan.Clear();
        if (bitmapBytesToRead > 0)
            packed.Slice(bitmapSrcPos, bitmapBytesToRead).CopyTo(bitmapSpan[minNonZero..]);

        ushort maxValue = ReverseLutFromBitmap(bitmapSpan, lut.AsSpan(0, USHORT_RANGE));

        // Huffman decoding
        Huffman.Decompress(packed.Slice(nBytes, hufbytes), wavbuf.AsSpan(0, nUshorts), hufFreq, hufDec);

        // Wavelet decoding
        int wpos = 0;
        foreach (Channel c in channels)
        {
            int wcount = c.BytesPerSample / 2;
            for (int j = 0; j < wcount; ++j)
                Wav2DDecode(wavbuf, wpos + j, width, wcount, height, wcount * width, maxValue);
            wpos += width * height * wcount;
        }

        // Expand the pixel data to their original range
        ref ushort wRef = ref MemoryMarshal.GetArrayDataReference(wavbuf);
        ref ushort lRef = ref MemoryMarshal.GetArrayDataReference(lut);
        for (int i = 0; i < nUshorts; ++i)
            Unsafe.Add(ref wRef, i) = Unsafe.Add(ref lRef, Unsafe.Add(ref wRef, i));

        // Rearrange the pixel data into the format expected by the caller:
        // wavbuf has each channel's full block in turn.
        int o = 0;
        for (int y = 0; y < height; ++y)
        {
            int chBase = 0;
            foreach (Channel c in channels)
            {
                int n = width * (c.BytesPerSample / 2);  // ushorts per line
                int tmp = chBase + y * n;
                if (BitConverter.IsLittleEndian)
                {
                    MemoryMarshal.AsBytes(wavbuf.AsSpan(tmp, n)).CopyTo(@out[o..]);
                    o += 2 * n;
                }
                else
                {
                    for (int i = 0; i < n; ++i, o += 2)
                        BinaryPrimitives.WriteUInt16LittleEndian(@out[o..], wavbuf[tmp + i]);
                }
                chBase += height * n;
            }
        }
    }

    // The classic OpenEXR Huffman decoder (internal_huf.c).
    private static class Huffman
    {
        private const int HUF_ENCBITS = 16;
        private const int HUF_DECBITS = 14;

        public const int HUF_ENCSIZE = (1 << HUF_ENCBITS) + 1;
        public const int HUF_DECSIZE = 1 << HUF_DECBITS;
        private const int HUF_DECMASK = HUF_DECSIZE - 1;

        private const int SHORT_ZEROCODE_RUN = 59;
        private const int LONG_ZEROCODE_RUN = 63;
        private const int SHORTEST_LONG_RUN = 2 + LONG_ZEROCODE_RUN - SHORT_ZEROCODE_RUN;

        public struct HufDec
        {
            public int len;
            public uint lit;
            public List<uint>? p;
        }

        private static int hufLength(ulong code) => (int)(code & 63);

        private static ulong hufCode(ulong code) => code >> 6;

        private ref struct BitReader
        {
            public ReadOnlySpan<byte> data;
            public int pos;
            public ulong c;
            public int lc;
        }

        private static ulong getBits(int nBits, ref BitReader r)
        {
            while (r.lc < nBits)
            {
                if (r.pos >= r.data.Length)
                    throw new ExrException("corrupt Huffman table");
                r.c = (r.c << 8) | r.data[r.pos++];
                r.lc += 8;
            }
            r.lc -= nBits;
            return (r.c >> r.lc) & ((1UL << nBits) - 1);
        }

        // Build a "canonical" Huffman code table:
        //	- for each (uncompressed) symbol, hcode contains the length
        //	  of the corresponding code (in the compressed data)
        //	- canonical codes are computed and stored in hcode
        //	- the rules for constructing canonical codes are as follows:
        //	  * shorter codes (if filled with zeroes to the right)
        //	    have a numerically higher value than longer codes
        //	  * for codes with the same length, numerical values
        //	    increase with numerical symbol values
        //	- because the canonical code table can be constructed from
        //	  symbol lengths alone, the code table can be transmitted
        //	  without sending the actual code values
        //	- see http://www.compressconsult.com/huffman/
        private static void hufCanonicalCodeTable(ulong[] hcode, uint im, uint iM)
        {
            Span<ulong> n = stackalloc ulong[59];
            n.Clear();

            // For each i from 0 through 58, count the
            // number of different codes of length i, and
            // store the count in n[i].
            for (uint i = im; i <= iM; ++i)
                n[(int)hcode[i]] += 1;

            // For each i from 58 through 1, compute the
            // numerically lowest code with length i, and
            // store that code in n[i].
            ulong c = 0;
            for (int i = 58; i > 0; --i)
            {
                ulong nc = ((c + n[i]) >> 1);
                n[i] = c;
                c = nc;
            }

            // hcode[i] contains the length, l, of the
            // code for symbol i.  Assign the next available
            // code of length l to the symbol and store both
            // l and the code in hcode[i].
            for (uint i = im; i <= iM; ++i)
            {
                ulong l = hcode[i];
                if (l > 0)
                    hcode[i] = l | (n[(int)l]++ << 6);
            }
        }

        private static void hufUnpackEncTable(ref BitReader r, uint im, uint iM, ulong[] hcode)
        {
            uint startIm = im;
            for (; im <= iM; im++)
            {
                ulong l = hcode[im] = getBits(6, ref r);  // code length

                if (l == LONG_ZEROCODE_RUN)
                {
                    ulong zerun = getBits(8, ref r) + SHORTEST_LONG_RUN;

                    if (im + zerun > iM + 1)
                        throw new ExrException("corrupt Huffman table");

                    while (zerun-- > 0)
                        hcode[im++] = 0;

                    im--;
                }
                else if (l >= SHORT_ZEROCODE_RUN)
                {
                    ulong zerun = l - SHORT_ZEROCODE_RUN + 2;

                    if (im + zerun > iM + 1)
                        throw new ExrException("corrupt Huffman table");

                    while (zerun-- > 0)
                        hcode[im++] = 0;

                    im--;
                }
            }

            hufCanonicalCodeTable(hcode, startIm, iM);
        }

        // Build a decoding hash table based on the encoding table hcode:
        //	- short codes (<= HUF_DECBITS) are resolved with a single table access;
        //	- long code entry allocations are not optimized, because long codes are
        //	  unfrequent;
        //	- decoding tables are used by hufDecode();
        private static void hufBuildDecTable(ulong[] hcode, uint im, uint iM, HufDec[] hdecod)
        {
            for (; im <= iM; im++)
            {
                ulong c = hufCode(hcode[im]);
                int l = hufLength(hcode[im]);

                if ((c >> l) != 0)
                    // Error: c is supposed to be an l-bit code,
                    // but c contains a value that is greater
                    // than the largest l-bit number.
                    throw new ExrException("corrupt Huffman table");

                if (l > HUF_DECBITS)
                {
                    // Long code: add a secondary entry
                    ref HufDec pl = ref hdecod[c >> (l - HUF_DECBITS)];

                    if (pl.len != 0)
                        // Error: a short code has already
                        // been stored in table entry *pl.
                        throw new ExrException("corrupt Huffman table");

                    pl.lit++;
                    pl.p ??= [];
                    pl.p.Add(im);
                }
                else if (l != 0)
                {
                    // Short code: init all primary entries
                    int pl = (int)(c << (HUF_DECBITS - l));

                    for (ulong i = 1UL << (HUF_DECBITS - l); i > 0; i--, pl++)
                    {
                        if (hdecod[pl].len != 0 || hdecod[pl].p != null)
                            // Error: a short code or a long code has
                            // already been stored in table entry *pl.
                            throw new ExrException("corrupt Huffman table");

                        hdecod[pl].len = l;
                        hdecod[pl].lit = im;
                    }
                }
            }
        }

        // getCode(): outputs symbol _po_, or a run of the previous symbol if
        // _po_ is the run-length code.
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        private static void getCode(uint po, uint rlc, ref BitReader r, ReadOnlySpan<byte> @in, int ie,
                                    Span<ushort> @out, ref int o)
        {
            if (po == rlc)
            {
                if (r.lc < 8)
                {
                    if (r.pos >= ie)
                        throw new ExrException("corrupt Huffman data");
                    r.c = (r.c << 8) | @in[r.pos++];
                    r.lc += 8;
                }

                r.lc -= 8;

                byte cs = (byte)(r.c >> r.lc);

                if (cs > @out.Length - o)
                    throw new ExrException("corrupt Huffman data");
                else if (o - 1 < 0)
                    throw new ExrException("corrupt Huffman data");

                ushort s = @out[o - 1];

                while (cs-- > 0)
                    @out[o++] = s;
            }
            else if (o < @out.Length)
                @out[o++] = (ushort)po;
            else
                throw new ExrException("corrupt Huffman data");
        }

        // Decode (uncompress) ni bits based on encoding & decoding tables:
        private static void hufDecode(ulong[] hcode, HufDec[] hdecod, ReadOnlySpan<byte> @in, ulong ni,
                                      uint rlc, Span<ushort> @out)
        {
            BitReader r = new() { data = @in, pos = 0, c = 0, lc = 0 };
            int o = 0;
            int ie = (int)((ni + 7) / 8);  // input byte size

            // Loop on input bytes
            while (r.pos < ie)
            {
                r.c = (r.c << 8) | @in[r.pos++];
                r.lc += 8;

                // Access decoding table
                while (r.lc >= HUF_DECBITS)
                {
                    ulong decoffset = (r.c >> (r.lc - HUF_DECBITS)) & HUF_DECMASK;
                    ref HufDec pl = ref hdecod[decoffset];

                    if (pl.len != 0)
                    {
                        // Get short code
                        if (pl.len > r.lc)
                            throw new ExrException("corrupt Huffman data");

                        r.lc -= pl.len;
                        getCode(pl.lit, rlc, ref r, @in, ie, @out, ref o);
                    }
                    else
                    {
                        if (pl.p == null)
                            throw new ExrException("corrupt Huffman data");  // wrong code
                        List<uint> decbuf = pl.p;

                        // Search long code
                        int j;
                        for (j = 0; j < pl.lit; j++)
                        {
                            int l = hufLength(hcode[decbuf[j]]);

                            while (r.lc < l && r.pos < ie)  // get more bits
                            {
                                r.c = (r.c << 8) | @in[r.pos++];
                                r.lc += 8;
                            }

                            if (r.lc >= l)
                            {
                                if (hufCode(hcode[decbuf[j]]) == ((r.c >> (r.lc - l)) & ((1UL << l) - 1)))
                                {
                                    // Found : get long code
                                    r.lc -= l;
                                    getCode(decbuf[j], rlc, ref r, @in, ie, @out, ref o);
                                    break;
                                }
                            }
                        }

                        if (j == pl.lit)
                            throw new ExrException("corrupt Huffman data");
                    }
                }
            }

            // Get remaining (short) codes
            int i = (int)((8 - ni) & 7);
            r.c >>= i;
            r.lc -= i;

            while (r.lc > 0)
            {
                ulong decoffset = (r.c << (HUF_DECBITS - r.lc)) & HUF_DECMASK;
                ref HufDec pl = ref hdecod[decoffset];

                if (pl.len != 0)
                {
                    if (pl.len > r.lc)
                        throw new ExrException("corrupt Huffman data");
                    r.lc -= pl.len;
                    getCode(pl.lit, rlc, ref r, @in, ie, @out, ref o);
                }
                else
                    throw new ExrException("corrupt Huffman data");
            }

            if (o != @out.Length)
                throw new ExrException("corrupt Huffman data");
        }

        // internal_huf_decompress()
        public static void Decompress(ReadOnlySpan<byte> compressed, ushort[] raw)
        {
            ulong[] freq = ArrayPool<ulong>.Shared.Rent(HUF_ENCSIZE);
            HufDec[] hdec = ArrayPool<HufDec>.Shared.Rent(HUF_DECSIZE);
            try
            {
                Decompress(compressed, raw.AsSpan(), freq, hdec);
            }
            finally
            {
                ArrayPool<ulong>.Shared.Return(freq);
                ArrayPool<HufDec>.Shared.Return(hdec, clearArray: true);
            }
        }

        public static void Decompress(ReadOnlySpan<byte> compressed, Span<ushort> raw, ulong[] freq, HufDec[] hdec)
        {
            // need at least 20 bytes for header
            if (compressed.Length < 20)
            {
                if (raw.Length != 0)
                    throw new ExrException("corrupt Huffman data");
                return;
            }

            uint im = BinaryPrimitives.ReadUInt32LittleEndian(compressed);
            uint iM = BinaryPrimitives.ReadUInt32LittleEndian(compressed[4..]);
            // uint tableLength = readUInt (compressed + 8);
            uint nBits = BinaryPrimitives.ReadUInt32LittleEndian(compressed[12..]);
            // uint future = readUInt (compressed + 16);

            if (im >= HUF_ENCSIZE || iM >= HUF_ENCSIZE)
                throw new ExrException("corrupt Huffman data");

            const int hufInfoBlockSize = 20;
            ulong nBytes = (nBits + 7UL) / 8;

            // must be nBytes remaining in buffer
            if (hufInfoBlockSize + nBytes > (ulong)compressed.Length)
                throw new ExrException("corrupt Huffman data");

            BitReader r = new() { data = compressed[hufInfoBlockSize..], pos = 0, c = 0, lc = 0 };
            hufUnpackEncTable(ref r, im, iM, freq);
            int tableBytes = r.pos;
            ulong nLeft = (ulong)(compressed.Length - hufInfoBlockSize - tableBytes);

            if (nBits > 8 * nLeft)
                throw new ExrException("corrupt Huffman data");

            hdec.AsSpan(0, HUF_DECSIZE).Clear();
            hufBuildDecTable(freq, im, iM, hdec);
            hufDecode(freq, hdec, compressed[(hufInfoBlockSize + tableBytes)..], nBits, iM, raw);
        }
    }

    // PXR24 (internal_pxr24.c)
    private static void UndoPxr24Into(ReadOnlySpan<byte> src, Span<byte> @out, List<Channel> channels,
                                      int width, int height, DecompressScratch scratch)
    {
        // The compressed data is smaller than outSize for FLOAT channels.
        int decSize = 0;
        foreach (Channel c in channels)
            decSize += width * height * (c.type == PixelType.Float ? 3 : c.BytesPerSample);
        Span<byte> infBuf = scratch.EnsureBufA(decSize).AsSpan(0, decSize);
        InflateInto(src, infBuf);

        int o = 0, lastIn = 0;
        for (int y = 0; y < height; ++y)
        {
            foreach (Channel c in channels)
            {
                int w = width;
                switch (c.type)
                {
                    case PixelType.UInt:
                    {
                        int p0 = lastIn, p1 = p0 + w, p2 = p1 + w, p3 = p2 + w;
                        lastIn += 4 * w;
                        uint pixel = 0;
                        for (int x = 0; x < w; ++x, o += 4)
                        {
                            uint diff = ((uint)infBuf[p0++] << 24) | ((uint)infBuf[p1++] << 16) |
                                        ((uint)infBuf[p2++] << 8) | infBuf[p3++];
                            pixel += diff;
                            BinaryPrimitives.WriteUInt32LittleEndian(@out[o..], pixel);
                        }
                        break;
                    }
                    case PixelType.Half:
                    {
                        int p0 = lastIn, p1 = p0 + w;
                        lastIn += 2 * w;
                        uint pixel = 0;
                        for (int x = 0; x < w; ++x, o += 2)
                        {
                            uint diff = ((uint)infBuf[p0++] << 8) | infBuf[p1++];
                            pixel += diff;
                            BinaryPrimitives.WriteUInt16LittleEndian(@out[o..], (ushort)pixel);
                        }
                        break;
                    }
                    case PixelType.Float:
                    {
                        int p0 = lastIn, p1 = p0 + w, p2 = p1 + w;
                        lastIn += 3 * w;
                        uint pixel = 0;
                        for (int x = 0; x < w; ++x, o += 4)
                        {
                            uint diff = ((uint)infBuf[p0++] << 24) | ((uint)infBuf[p1++] << 16) |
                                        ((uint)infBuf[p2++] << 8);
                            pixel += diff;
                            BinaryPrimitives.WriteUInt32LittleEndian(@out[o..], pixel);
                        }
                        break;
                    }
                }
            }
        }
    }

    // B44 and B44A (internal_b44.c)
    private static void unpack14(ReadOnlySpan<byte> b, Span<ushort> s)
    {
        s[0] = (ushort)((b[0] << 8) | b[1]);

        int shift = (b[2] >> 2);
        uint bias = (uint)(0x20u << shift);

        s[4] = (ushort)(s[0] + (((((uint)b[2] << 4) | ((uint)b[3] >> 4)) & 0x3fu) << shift) - bias);
        s[8] = (ushort)(s[4] + (((((uint)b[3] << 2) | ((uint)b[4] >> 6)) & 0x3fu) << shift) - bias);
        s[12] = (ushort)(s[8] + (((uint)b[4] & 0x3fu) << shift) - bias);

        s[1] = (ushort)(s[0] + (((uint)b[5] >> 2) << shift) - bias);
        s[5] = (ushort)(s[4] + (((((uint)b[5] << 4) | ((uint)b[6] >> 4)) & 0x3fu) << shift) - bias);
        s[9] = (ushort)(s[8] + (((((uint)b[6] << 2) | ((uint)b[7] >> 6)) & 0x3fu) << shift) - bias);
        s[13] = (ushort)(s[12] + (((uint)b[7] & 0x3fu) << shift) - bias);

        s[2] = (ushort)(s[1] + (((uint)b[8] >> 2) << shift) - bias);
        s[6] = (ushort)(s[5] + (((((uint)b[8] << 4) | ((uint)b[9] >> 4)) & 0x3fu) << shift) - bias);
        s[10] = (ushort)(s[9] + (((((uint)b[9] << 2) | ((uint)b[10] >> 6)) & 0x3fu) << shift) - bias);
        s[14] = (ushort)(s[13] + (((uint)b[10] & 0x3fu) << shift) - bias);

        s[3] = (ushort)(s[2] + (((uint)b[11] >> 2) << shift) - bias);
        s[7] = (ushort)(s[6] + (((((uint)b[11] << 4) | ((uint)b[12] >> 4)) & 0x3fu) << shift) - bias);
        s[11] = (ushort)(s[10] + (((((uint)b[12] << 2) | ((uint)b[13] >> 6)) & 0x3fu) << shift) - bias);
        s[15] = (ushort)(s[14] + (((uint)b[13] & 0x3fu) << shift) - bias);

        for (int i = 0; i < 16; ++i)
        {
            if ((s[i] & 0x8000) != 0)
                s[i] &= 0x7fff;
            else
                s[i] = (ushort)~s[i];
        }
    }

    private static void unpack3(ReadOnlySpan<byte> b, Span<ushort> s)
    {
        s[0] = (ushort)((b[0] << 8) | b[1]);

        if ((s[0] & 0x8000) != 0)
            s[0] &= 0x7fff;
        else
            s[0] = (ushort)~s[0];

        for (int i = 1; i < 16; ++i)
            s[i] = s[0];
    }

    // The logTable that undoes B44's encoding of perceptually linear
    // channels, x -> 8 log(x) (written by tools/gen-b44-table.py from
    // internal_b44_table.c)
    private static readonly Lazy<ushort[]> b44LogTable = new(() =>
    {
        const string name = "Pbrt.Data.B44LogTable.bin";
        using Stream stream = typeof(Exr).Assembly.GetManifestResourceStream(name) ??
                              throw new InvalidOperationException($"missing resource {name}");
        byte[] bytes = new byte[65536 * 2];
        stream.ReadExactly(bytes);
        ushort[] table = new ushort[65536];
        if (BitConverter.IsLittleEndian)
            MemoryMarshal.Cast<byte, ushort>(bytes).CopyTo(table);
        else
            for (int i = 0; i < 65536; ++i)
                table[i] = BinaryPrimitives.ReadUInt16LittleEndian(bytes.AsSpan(2 * i));
        return table;
    });

    private static void convertToLinear(Span<ushort> s)
    {
        ushort[] logTable = b44LogTable.Value;
        for (int i = 0; i < 16; ++i)
            s[i] = logTable[s[i]];
    }

    private static void UndoB44Into(ReadOnlySpan<byte> @in, Span<byte> @out, List<Channel> channels,
                                    int width, int height, DecompressScratch scratch)
    {
        // Decode each channel's block into _planeScratch_ (channel after channel).
        Span<byte> planeScratch = scratch.EnsureBufA(@out.Length).AsSpan(0, @out.Length);
        int sc = 0, bIn = 0;
        Span<ushort> s = stackalloc ushort[16];
        foreach (Channel c in channels)
        {
            int nx = width, ny = height;
            int nBytes = ny * nx * c.BytesPerSample;

            if (c.type != PixelType.Half)
            {
                if (nBytes > @in.Length - bIn)
                    throw new ExrException("corrupt B44 chunk");
                @in.Slice(bIn, nBytes).CopyTo(planeScratch[sc..]);
                bIn += nBytes;
                sc += nBytes;
                continue;
            }

            for (int y = 0; y < ny; y += 4)
            {
                for (int x = 0; x < nx; x += 4)
                {
                    if (3 > @in.Length - bIn)
                        throw new ExrException("corrupt B44 chunk");

                    // check if 3-byte encoded flat field
                    if (@in[bIn + 2] >= (13 << 2))
                    {
                        unpack3(@in.Slice(bIn, 3), s);
                        bIn += 3;
                    }
                    else
                    {
                        if (14 > @in.Length - bIn)
                            throw new ExrException("corrupt B44 chunk");
                        unpack14(@in.Slice(bIn, 14), s);
                        bIn += 14;
                    }

                    if (c.pLinear)
                        convertToLinear(s);

                    int n = (x + 3 < nx) ? 4 : nx - x;
                    for (int row = 0; row < 4 && y + row < ny; ++row)
                        for (int i = 0; i < n; ++i)
                            BinaryPrimitives.WriteUInt16LittleEndian(
                                planeScratch[(sc + 2 * ((y + row) * nx + x + i))..], s[4 * row + i]);
                }
            }
            sc += nBytes;
        }

        // now put it back so each scanline has channel data
        int o = 0;
        for (int y = 0; y < height; ++y)
        {
            int scr = 0;
            foreach (Channel c in channels)
            {
                int bpl = width * c.BytesPerSample;
                planeScratch.Slice(scr + y * bpl, bpl).CopyTo(@out[o..]);
                o += bpl;
                scr += height * bpl;
            }
        }
    }

    ///////////////////////////////////////////////////////////////////////////
    // Writing

    public sealed class Writer
    {
        private readonly Bounds2i displayWindow, dataWindow;
        private readonly PixelType type;
        private readonly string[] channelNames;
        private readonly List<Attribute> attributes = [];

        // _channelNames_ is the order of the channels in the pixels passed
        // to Write().
        public Writer(Bounds2i displayWindow, Bounds2i dataWindow, PixelType type, string[] channelNames)
        {
            CHECK(type == PixelType.Half || type == PixelType.Float);
            this.displayWindow = displayWindow;
            this.dataWindow = dataWindow;
            this.type = type;
            this.channelNames = channelNames;
        }

        private void Insert(string name, string type, byte[] value)
        {
            attributes.RemoveAll(a => a.name == name);
            attributes.Add(new Attribute(name, type, value));
        }

        private static byte[] Floats(ReadOnlySpan<float> f)
        {
            byte[] v = new byte[4 * f.Length];
            for (int i = 0; i < f.Length; ++i)
                BinaryPrimitives.WriteSingleLittleEndian(v.AsSpan(4 * i), f[i]);
            return v;
        }

        private static byte[] Int(int i)
        {
            byte[] v = new byte[4];
            BinaryPrimitives.WriteInt32LittleEndian(v, i);
            return v;
        }

        private static byte[] Box2i(Bounds2i b)
        {
            // OpenEXR's bounds are inclusive.
            byte[] v = new byte[16];
            BinaryPrimitives.WriteInt32LittleEndian(v, b.pMin.x);
            BinaryPrimitives.WriteInt32LittleEndian(v.AsSpan(4), b.pMin.y);
            BinaryPrimitives.WriteInt32LittleEndian(v.AsSpan(8), b.pMax.x - 1);
            BinaryPrimitives.WriteInt32LittleEndian(v.AsSpan(12), b.pMax.y - 1);
            return v;
        }

        public void InsertFloat(string name, float v) => Insert(name, "float", Floats([v]));

        public void InsertInt(string name, int v) => Insert(name, "int", Int(v));

        public void InsertM44f(string name, SquareMatrix4 m)
        {
            float[] f = new float[16];
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    f[4 * i + j] = (float)m[i, j];
            Insert(name, "m44f", Floats(f));
        }

        public void InsertString(string name, string s) => Insert(name, "string", Encoding.UTF8.GetBytes(s));

        public void InsertStringVector(string name, List<string> sv)
        {
            using MemoryStream m = new();
            foreach (string s in sv)
            {
                byte[] b = Encoding.UTF8.GetBytes(s);
                m.Write(Int(b.Length));
                m.Write(b);
            }
            Insert(name, "stringvector", m.ToArray());
        }

        public void InsertChromaticities(Point2f r, Point2f g, Point2f b, Point2f w) =>
            Insert("chromaticities", "chromaticities", Floats([(float)r.x, (float)r.y, (float)g.x, (float)g.y, (float)b.x, (float)b.y, (float)w.x,
                                                       (float)w.y]));

        // Writes the file; _pixels_ are channel-interleaved little-endian
        // samples in the order of the _channelNames_ given to the constructor.
        public byte[] Write(ReadOnlySpan<byte> pixels)
        {
            int w = dataWindow.pMax.x - dataWindow.pMin.x, h = dataWindow.pMax.y - dataWindow.pMin.y;
            int nc = channelNames.Length;
            int bps = type == PixelType.Half ? 2 : 4;
            CHECK_EQ(w * h * nc * bps, pixels.Length);

            // OpenEXR stores channels sorted by name.
            int[] order = Enumerable.Range(0, nc).ToArray();
            Array.Sort(order, (a, b) => string.CompareOrdinal(channelNames[a], channelNames[b]));

            List<Attribute> all = [.. attributes];
            static void SetAttribute(List<Attribute> list, string name, string type, byte[] value)
            {
                list.RemoveAll(a => a.name == name);
                list.Add(new Attribute(name, type, value));
            }
            using (MemoryStream chlist = new())
            {
                foreach (int c in order)
                {
                    chlist.Write(Encoding.UTF8.GetBytes(channelNames[c]));
                    chlist.WriteByte(0);
                    chlist.Write(Int((int)type));
                    chlist.Write([0, 0, 0, 0]);  // pLinear, reserved
                    chlist.Write(Int(1));        // xSampling
                    chlist.Write(Int(1));        // ySampling
                }
                chlist.WriteByte(0);
                SetAttribute(all, "channels", "chlist", chlist.ToArray());
            }
            SetAttribute(all, "compression", "compression", [(byte)Compression.ZIP]);
            SetAttribute(all, "dataWindow", "box2i", Box2i(dataWindow));
            SetAttribute(all, "displayWindow", "box2i", Box2i(displayWindow));
            SetAttribute(all, "lineOrder", "lineOrder", [0]);  // INCREASING_Y
            SetAttribute(all, "pixelAspectRatio", "float", Floats([1f]));
            SetAttribute(all, "screenWindowCenter", "v2f", Floats([0f, 0f]));
            SetAttribute(all, "screenWindowWidth", "float", Floats([1f]));
            // Like OpenEXR's Header, which is a std::map.
            all.Sort((a, b) => string.CompareOrdinal(a.name, b.name));

            bool longNames = false;
            foreach (Attribute a in all)
                longNames |= Encoding.UTF8.GetByteCount(a.name) > 31 || Encoding.UTF8.GetByteCount(a.type) > 31;
            foreach (string name in channelNames)
                longNames |= Encoding.UTF8.GetByteCount(name) > 31;

            using MemoryStream headerStream = new();
            headerStream.Write(Int(Magic));
            headerStream.Write(Int(2 | (longNames ? LongNamesFlag : 0)));
            foreach (Attribute a in all)
            {
                headerStream.Write(Encoding.UTF8.GetBytes(a.name));
                headerStream.WriteByte(0);
                headerStream.Write(Encoding.UTF8.GetBytes(a.type));
                headerStream.WriteByte(0);
                headerStream.Write(Int(a.value.Length));
                headerStream.Write(a.value);
            }
            headerStream.WriteByte(0);

            int linesPerBlock = LinesPerBlock(Compression.ZIP);
            int nChunks = (h + linesPerBlock - 1) / linesPerBlock;
            int maxBlockBytes = Math.Min(linesPerBlock, h) * w * nc * bps;
            byte[][] compressedChunks = new byte[nChunks][];

            if (ParallelJob.threadPool != null && RunningThreads() > 1 && nChunks >= 2 && (long)w * h >= 4096)
            {
                using FastThreadLocal<WriteScratch> threadScratch = new(() => new WriteScratch(maxBlockBytes));
                try
                {
                    unsafe
                    {
                        fixed (byte* pixPtr = pixels)
                        {
                            nint pixAddr = (nint)pixPtr;
                            int pixLen = pixels.Length;
                            ParallelFor(0, nChunks, (long start, long end) =>
                            {
                                WriteScratch scratch = threadScratch.Value;
                                ReadOnlySpan<byte> pixSpan = new((byte*)pixAddr, pixLen);
                                for (long ci = start; ci < end; ++ci)
                                {
                                    int i = (int)ci;
                                    int y0 = i * linesPerBlock, lines = Math.Min(linesPerBlock, h - y0);
                                    int blockBytes = lines * w * nc * bps;
                                    Span<byte> block = scratch.BlockBuf!.AsSpan(0, blockBytes);
                                    Span<byte> zipTmp = scratch.ZipBuf!.AsSpan(0, blockBytes);
                                    GatherBlock(pixSpan, block, w, y0, lines, nc, bps, order);
                                    compressedChunks[i] = ApplyZip(block, zipTmp, scratch.CompressedStream);
                                }
                            });
                        }
                    }
                }
                finally
                {
                    threadScratch.ForAll(s => s.ReturnToPool());
                }
            }
            else
            {
                WriteScratch scratch = new(maxBlockBytes);
                try
                {
                    for (int i = 0; i < nChunks; ++i)
                    {
                        int y0 = i * linesPerBlock, lines = Math.Min(linesPerBlock, h - y0);
                        int blockBytes = lines * w * nc * bps;
                        Span<byte> block = scratch.BlockBuf!.AsSpan(0, blockBytes);
                        Span<byte> zipTmp = scratch.ZipBuf!.AsSpan(0, blockBytes);
                        GatherBlock(pixels, block, w, y0, lines, nc, bps, order);
                        compressedChunks[i] = ApplyZip(block, zipTmp, scratch.CompressedStream);
                    }
                }
                finally
                {
                    scratch.ReturnToPool();
                }
            }

            int headerLen = (int)headerStream.Length;
            long totalLen = headerLen + 8L * nChunks;
            for (int i = 0; i < nChunks; ++i)
                totalLen += 8L + compressedChunks[i].Length;
            if (totalLen > Array.MaxLength)
                throw new ExrException("EXR file is too large");

            byte[] result = new byte[(int)totalLen];
            headerStream.GetBuffer().AsSpan(0, headerLen).CopyTo(result);
            int tableStart = headerLen;
            int writePos = headerLen + 8 * nChunks;
            for (int i = 0; i < nChunks; ++i)
            {
                BinaryPrimitives.WriteInt64LittleEndian(result.AsSpan(tableStart + 8 * i), writePos);
                int y0 = i * linesPerBlock;
                byte[] chunk = compressedChunks[i];
                BinaryPrimitives.WriteInt32LittleEndian(result.AsSpan(writePos), dataWindow.pMin.y + y0);
                BinaryPrimitives.WriteInt32LittleEndian(result.AsSpan(writePos + 4), chunk.Length);
                chunk.AsSpan().CopyTo(result.AsSpan(writePos + 8));
                writePos += 8 + chunk.Length;
            }
            return result;
        }

        private sealed class WriteScratch(int maxBlockBytes)
        {
            public byte[]? BlockBuf = ArrayPool<byte>.Shared.Rent(maxBlockBytes);
            public byte[]? ZipBuf = ArrayPool<byte>.Shared.Rent(maxBlockBytes);
            public readonly MemoryStream CompressedStream = new(maxBlockBytes);

            public void ReturnToPool()
            {
                if (BlockBuf != null) { ArrayPool<byte>.Shared.Return(BlockBuf); BlockBuf = null; }
                if (ZipBuf != null) { ArrayPool<byte>.Shared.Return(ZipBuf); ZipBuf = null; }
                CompressedStream.Dispose();
            }
        }

        private static void GatherBlock(ReadOnlySpan<byte> pixels, Span<byte> block, int w, int y0, int lines,
                                        int nc, int bps, int[] order)
        {
            ref byte srcRef = ref MemoryMarshal.GetReference(pixels);
            ref byte dstRef = ref MemoryMarshal.GetReference(block);
            if (nc == 1)
            {
                int totalBytes = lines * w * bps;
                Unsafe.CopyBlockUnaligned(ref dstRef, ref Unsafe.Add(ref srcRef, y0 * w * bps), (uint)totalBytes);
                return;
            }
            int pixelBytes = nc * bps;
            int bpos = 0;
            if (bps == 2)
            {
                for (int y = y0; y < y0 + lines; ++y)
                {
                    int rowBase = y * w * pixelBytes;
                    for (int ci = 0; ci < nc; ++ci)
                    {
                        int o = rowBase + order[ci] * 2;
                        for (int x = 0; x < w; ++x, bpos += 2, o += pixelBytes)
                            Unsafe.WriteUnaligned(ref Unsafe.Add(ref dstRef, bpos),
                                                  Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref srcRef, o)));
                    }
                }
            }
            else
            {
                for (int y = y0; y < y0 + lines; ++y)
                {
                    int rowBase = y * w * pixelBytes;
                    for (int ci = 0; ci < nc; ++ci)
                    {
                        int o = rowBase + order[ci] * 4;
                        for (int x = 0; x < w; ++x, bpos += 4, o += pixelBytes)
                            Unsafe.WriteUnaligned(ref Unsafe.Add(ref dstRef, bpos),
                                                  Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref srcRef, o)));
                    }
                }
            }
        }
    }

    // Bulk Half <-> Float conversion helpers (JIT-intrinsified via System.Half / BitConverter).
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static void ConvertHalfToFloat(ReadOnlySpan<ushort> src, Span<float> dst)
    {
        int n = Math.Min(src.Length, dst.Length);
        ref ushort sRef = ref MemoryMarshal.GetReference(src);
        ref float dRef = ref MemoryMarshal.GetReference(dst);
        for (int i = 0; i < n; ++i)
            Unsafe.Add(ref dRef, i) = (float)BitConverter.UInt16BitsToHalf(Unsafe.Add(ref sRef, i));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static void ConvertFloatToHalf(ReadOnlySpan<float> src, Span<ushort> dst)
    {
        int n = Math.Min(src.Length, dst.Length);
        ref float sRef = ref MemoryMarshal.GetReference(src);
        ref ushort dRef = ref MemoryMarshal.GetReference(dst);
        for (int i = 0; i < n; ++i)
            Unsafe.Add(ref dRef, i) = BitConverter.HalfToUInt16Bits((Half)Unsafe.Add(ref sRef, i));
    }

    // internal_exr_apply_zip(): split into even and odd bytes, apply the
    // byte predictor and deflate; stores the block as is if that doesn't
    // make it smaller.
    private static byte[] ApplyZip(ReadOnlySpan<byte> packed, Span<byte> t, MemoryStream compressed)
    {
        int len = packed.Length;
        DCHECK_EQ(len, t.Length);
        ref byte srcRef = ref MemoryMarshal.GetReference(packed);
        ref byte dstRef = ref MemoryMarshal.GetReference(t);

        int t1 = 0, t2 = (len + 1) / 2, s = 0;
        if (Ssse3.IsSupported && len >= 32)
        {
            Vector128<byte> mask = Vector128.Create((byte)0, 2, 4, 6, 8, 10, 12, 14, 1, 3, 5, 7, 9, 11, 13, 15);
            while (s + 32 <= len)
            {
                Vector128<byte> sa = Ssse3.Shuffle(Vector128.LoadUnsafe(ref srcRef, (nuint)s), mask);
                Vector128<byte> sb = Ssse3.Shuffle(Vector128.LoadUnsafe(ref srcRef, (nuint)(s + 16)), mask);
                Sse2.UnpackLow(sa.AsUInt64(), sb.AsUInt64()).AsByte().StoreUnsafe(ref dstRef, (nuint)t1);
                Sse2.UnpackHigh(sa.AsUInt64(), sb.AsUInt64()).AsByte().StoreUnsafe(ref dstRef, (nuint)t2);
                s += 32;
                t1 += 16;
                t2 += 16;
            }
        }
        while (s < len)
        {
            Unsafe.Add(ref dstRef, t1++) = Unsafe.Add(ref srcRef, s++);
            if (s < len)
                Unsafe.Add(ref dstRef, t2++) = Unsafe.Add(ref srcRef, s++);
        }

        if (len > 1)
        {
            int remEnd = len;
            if (Avx2.IsSupported && len >= 33)
            {
                Vector256<byte> v80 = Vector256.Create((byte)0x80);
                int i = len - 32;
                for (; i >= 1; i -= 32)
                {
                    Vector256<byte> cur = Vector256.LoadUnsafe(ref dstRef, (nuint)i);
                    Vector256<byte> prev = Vector256.LoadUnsafe(ref dstRef, (nuint)(i - 1));
                    Avx2.Add(Avx2.Subtract(cur, prev), v80).StoreUnsafe(ref dstRef, (nuint)i);
                }
                remEnd = i + 32;
            }
            else if (Sse2.IsSupported && len >= 17)
            {
                Vector128<byte> v80 = Vector128.Create((byte)0x80);
                int i = len - 16;
                for (; i >= 1; i -= 16)
                {
                    Vector128<byte> cur = Vector128.LoadUnsafe(ref dstRef, (nuint)i);
                    Vector128<byte> prev = Vector128.LoadUnsafe(ref dstRef, (nuint)(i - 1));
                    Sse2.Add(Sse2.Subtract(cur, prev), v80).StoreUnsafe(ref dstRef, (nuint)i);
                }
                remEnd = i + 16;
            }
            for (int j = remEnd - 1; j >= 1; --j)
                Unsafe.Add(ref dstRef, j) = (byte)(Unsafe.Add(ref dstRef, j) - Unsafe.Add(ref dstRef, j - 1) + 128);
        }

        compressed.Position = 0;
        compressed.SetLength(0);
        using (ZLibStream z = new(compressed, CompressionLevel.Optimal, leaveOpen: true))
            z.Write(t);
        return compressed.Length < len ? compressed.ToArray() : packed.ToArray();
    }
}
