// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// PNG reading and writing for ImageIO.cs, in place of the lodepng library
// (src/ext/lodepng) that pbrt uses. Provides the parts of lodepng's API that
// pbrt calls: lodepng_inspect(), lodepng::decode() to grey, RGB or RGBA at 8
// or 16 bits (16-bit samples are big-endian, as lodepng returns them), and
// lodepng_encode_memory() for 8-bit images.
//
// Decoding supports all PNG color types and bit depths, tRNS transparency
// and Adam7 interlacing; ancillary chunks other than tRNS are ignored.
// zlib (de)compression comes from System.IO.Compression.

using System.Buffers;
using System.Buffers.Binary;
using System.IO.Compression;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

// LodePNGColorType
internal enum PngColorType
{
    Grey = 0,
    RGB = 2,
    Palette = 3,
    GreyAlpha = 4,
    RGBA = 6,
}

internal sealed class PngException(string message) : Exception(message);

internal static class Png
{
    private static ReadOnlySpan<byte> Signature => [137, 80, 78, 71, 13, 10, 26, 10];

    // The header fields that pbrt looks at after lodepng_inspect().
    public readonly record struct Info(int Width, int Height, PngColorType ColorType, int BitDepth, bool Interlaced);

    public static Info Inspect(ReadOnlySpan<byte> data)
    {
        if (data.Length < 33 || !data[..8].SequenceEqual(Signature))
            throw new PngException("not a PNG file");
        if (BinaryPrimitives.ReadUInt32BigEndian(data[8..]) != 13 || !data.Slice(12, 4).SequenceEqual("IHDR"u8))
            throw new PngException("missing IHDR chunk");
        ReadOnlySpan<byte> ihdr = data.Slice(16, 13);
        int width = (int)BinaryPrimitives.ReadUInt32BigEndian(ihdr);
        int height = (int)BinaryPrimitives.ReadUInt32BigEndian(ihdr[4..]);
        int bitDepth = ihdr[8];
        PngColorType colorType = (PngColorType)ihdr[9];
        if (width <= 0 || height <= 0)
            throw new PngException("invalid image size");
        if (ihdr[10] != 0 || ihdr[11] != 0)
            throw new PngException("unsupported compression or filter method");
        if (ihdr[12] > 1)
            throw new PngException("invalid interlace method");
        bool valid = colorType switch
        {
            PngColorType.Grey => bitDepth is 1 or 2 or 4 or 8 or 16,
            PngColorType.Palette => bitDepth is 1 or 2 or 4 or 8,
            PngColorType.RGB or PngColorType.GreyAlpha or PngColorType.RGBA => bitDepth is 8 or 16,
            _ => false,
        };
        if (!valid)
            throw new PngException($"invalid color type {(int)colorType} / bit depth {bitDepth} combination");
        return new Info(width, height, colorType, bitDepth, ihdr[12] == 1);
    }

    private static int SamplesPerPixel(PngColorType t) => t switch
    {
        PngColorType.Grey or PngColorType.Palette => 1,
        PngColorType.GreyAlpha => 2,
        PngColorType.RGB => 3,
        _ => 4,
    };

    // lodepng::decode(): decodes to _outType_ (Grey, RGB or RGBA) with
    // _outBits_ (8 or 16) bits per sample.
    public static byte[] Decode(ReadOnlySpan<byte> data, PngColorType outType, int outBits) =>
        DecodeCore(data, Inspect(data), outType, outBits, texture: false, rentOutput: false, out _);

    // The 16-bit buffer is rented until the samples are converted to half.
    // Eight-bit storage is transferred directly to the image.
    internal static byte[] DecodeImage(ReadOnlySpan<byte> data, Info info, bool texture, out int channels)
    {
        PngColorType output = info.ColorType switch
        {
            PngColorType.Grey or PngColorType.GreyAlpha => PngColorType.Grey,
            PngColorType.RGBA => PngColorType.RGBA,
            _ => PngColorType.RGB
        };
        return DecodeCore(data, info, output, Math.Max(8, info.BitDepth), texture,
                          rentOutput: info.BitDepth == 16, out channels);
    }

    private static unsafe byte[] DecodeCore(ReadOnlySpan<byte> data, Info info, PngColorType outType,
                                             int outBits, bool texture, bool rentOutput, out int channels)
    {
        CHECK(outType is PngColorType.Grey or PngColorType.RGB or PngColorType.RGBA);
        CHECK(outBits is 8 or 16);

        // Scan and validate chunks; avoid copying IDAT bytes when there is a
        // single IDAT chunk, and pre-size exactly when there are multiple.
        byte[]? palette = null, trns = null;
        int idatCount = 0, firstIdatPos = 0, firstIdatLen = 0;
        long totalIdatLen = 0;
        int pos = 8;
        bool sawEnd = false;
        while (pos <= data.Length - 12)
        {
            uint rawLength = BinaryPrimitives.ReadUInt32BigEndian(data[pos..]);
            if (rawLength > (uint)(data.Length - pos - 12))
                throw new PngException("chunk extends past the end of the file");
            int length = (int)rawLength;
            ReadOnlySpan<byte> type = data.Slice(pos + 4, 4);
            ReadOnlySpan<byte> body = data.Slice(pos + 8, length);
            uint crc = BinaryPrimitives.ReadUInt32BigEndian(data[(pos + 8 + length)..]);
            if (Crc32(data.Slice(pos + 4, 4 + length)) != crc)
                throw new PngException($"CRC mismatch in {System.Text.Encoding.ASCII.GetString(type)} chunk");

            if (type.SequenceEqual("IDAT"u8))
            {
                if (idatCount == 0)
                {
                    firstIdatPos = pos + 8;
                    firstIdatLen = length;
                }
                ++idatCount;
                totalIdatLen += length;
            }
            else if (type.SequenceEqual("PLTE"u8))
                palette = body.ToArray();
            else if (type.SequenceEqual("tRNS"u8))
                trns = body.ToArray();
            else if (type.SequenceEqual("IEND"u8))
            {
                sawEnd = true;
                break;
            }
            else if ((type[0] & 0x20) == 0 && !type.SequenceEqual("IHDR"u8))
                throw new PngException($"unknown critical chunk {System.Text.Encoding.ASCII.GetString(type)}");
            pos += 12 + length;
        }
        if (!sawEnd)
            throw new PngException("missing IEND chunk");
        if (info.ColorType == PngColorType.Palette && palette == null)
            throw new PngException("missing PLTE chunk");

        // Keep transparency for texture lookup. The generic decoder compares
        // tRNS keys to the original samples before expanding their bit depth.
        if (texture && (info.ColorType == PngColorType.GreyAlpha || trns != null))
            outType = outType == PngColorType.Grey ? PngColorType.GreyAlpha : PngColorType.RGBA;

        // Validate dimensions and expected uncompressed scanline size before inflating IDAT
        // (avoids unbounded allocation on zlib bombs and huge buffers on truncated streams).
        int w = info.Width, h = info.Height;
        int nOut = channels = SamplesPerPixel(outType);
        int outBytesPerPixel = nOut * (outBits / 8);
        long nPixels = (long)w * h;
        if (nPixels > Array.MaxLength / Math.Max(4, outBytesPerPixel))
            throw new PngException("image is too large");

        int bpp = SamplesPerPixel(info.ColorType) * info.BitDepth;  // bits per pixel
        ReadOnlySpan<int> xStart = [0, 4, 0, 2, 0, 1, 0], yStart = [0, 0, 4, 0, 2, 0, 1];
        ReadOnlySpan<int> xStep = [8, 8, 4, 4, 2, 2, 1], yStep = [8, 8, 8, 4, 4, 2, 2];

        long requiredRaw = 0;
        if (!info.Interlaced)
        {
            long stride = ((long)w * bpp + 7) / 8;
            if (stride > Array.MaxLength)
                throw new PngException("image is too large");
            requiredRaw = (stride + 1) * h;
        }
        else
        {
            for (int pass = 0; pass < 7; ++pass)
            {
                long pw = ((long)w - xStart[pass] + xStep[pass] - 1) / xStep[pass];
                long ph = ((long)h - yStart[pass] + yStep[pass] - 1) / yStep[pass];
                if (pw <= 0 || ph <= 0)
                    continue;
                long stride = (pw * bpp + 7) / 8;
                if (stride > Array.MaxLength)
                    throw new PngException("image is too large");
                requiredRaw += (stride + 1) * ph;
            }
        }
        if (requiredRaw > Array.MaxLength)
            throw new PngException("image is too large");

        // Max theoretical RFC 1951 deflate expansion is 1032:1.
        bool plausibleSize = requiredRaw <= 1024 * 1024 || requiredRaw <= totalIdatLen * 1032L + 65536;
        int outLen = (int)nPixels * outBytesPerPixel;

        // Streaming non-interlaced fast paths: inflate row-by-row with a small pooled buffer
        // directly into the output array (eliminates the full-image inflated LOH buffer!).
        if (!info.Interlaced && plausibleSize)
        {
            int stride = (int)(((long)w * bpp + 7) / 8);
            int filterBpp = Math.Max(1, bpp / 8);
            bool exactMatch = trns == null && info.ColorType == outType && info.BitDepth == outBits;
            bool conv8 = !exactMatch && info.BitDepth == 8 && outBits == 8 &&
                         (trns == null || info.ColorType == PngColorType.Palette);
            bool grey16ToRgb16 = !exactMatch && !conv8 && info.BitDepth == 16 && outBits == 16 &&
                                 outType == PngColorType.RGB && trns == null &&
                                 info.ColorType is PngColorType.Grey or PngColorType.GreyAlpha;

            if (exactMatch || conv8 || grey16ToRgb16)
            {
                byte[] directArr = rentOutput
                    ? ArrayPool<byte>.Shared.Rent(outLen)
                    : GC.AllocateUninitializedArray<byte>(outLen);
                try
                {
                    StreamDecodeNonInterlaced(data, idatCount, firstIdatPos, firstIdatLen, totalIdatLen,
                                              info, w, h, stride, filterBpp, outType, outBytesPerPixel,
                                              palette, trns, exactMatch, conv8, directArr.AsSpan(0, outLen));
                    return directArr;
                }
                catch
                {
                    if (rentOutput)
                        ArrayPool<byte>.Shared.Return(directArr);
                    throw;
                }
            }
        }

        // General / interlaced / implausible-header path: inflate into pooled (or chunked) buffer.
        byte[]? rentedRaw = null;
        byte[] raw = InflateIdat(data, idatCount, firstIdatPos, firstIdatLen, totalIdatLen, requiredRaw,
                                 plausibleSize, out rentedRaw);
        ushort[]? rentedRgba = null;
        try
        {
            // Fast non-interlaced paths if implausibleSize fell through (valid tiny-IDAT edge case)
            if (!info.Interlaced)
            {
                int stride = (int)(((long)w * bpp + 7) / 8);
                int filterBpp = Math.Max(1, bpp / 8);
                if (trns == null && info.ColorType == outType && info.BitDepth == outBits)
                {
                    byte[] directArr = rentOutput
                        ? ArrayPool<byte>.Shared.Rent(outLen)
                        : GC.AllocateUninitializedArray<byte>(outLen);
                    try
                    {
                        Span<byte> dst = directArr.AsSpan(0, outLen);
                        int rPos = 0;
                        for (int y = 0; y < h; ++y)
                        {
                            byte filter = raw[rPos++];
                            ReadOnlySpan<byte> srcRow = raw.AsSpan(rPos, stride);
                            Span<byte> dstRow = dst.Slice(y * stride, stride);
                            ReadOnlySpan<byte> prevRow = y > 0 ? dst.Slice((y - 1) * stride, stride) : ReadOnlySpan<byte>.Empty;
                            Unfilter(filter, srcRow, dstRow, prevRow, filterBpp);
                            rPos += stride;
                        }
                        return directArr;
                    }
                    catch
                    {
                        if (rentOutput)
                            ArrayPool<byte>.Shared.Return(directArr);
                        throw;
                    }
                }
            }

            // General path: unfilter (and de-interlace) into pooled 16-bit RGBA, then convert.
            int rgbaLen = 4 * (int)nPixels;
            rentedRgba = ArrayPool<ushort>.Shared.Rent(rgbaLen);
            ushort[] rgba = rentedRgba;
            int rawPos = 0;
            if (!info.Interlaced)
                rawPos = DecodePass(raw, rawPos, info, palette, trns, rgba, w, h, 0, 0, 1, 1, bpp);
            else
            {
                // Adam7
                for (int pass = 0; pass < 7; ++pass)
                {
                    int pw = (int)(((long)w - xStart[pass] + xStep[pass] - 1) / xStep[pass]);
                    int ph = (int)(((long)h - yStart[pass] + yStep[pass] - 1) / yStep[pass]);
                    if (pw <= 0 || ph <= 0)
                        continue;
                    rawPos = DecodePass(raw, rawPos, info, palette, trns, rgba, pw, ph,
                                        xStart[pass], yStart[pass], xStep[pass], yStep[pass], bpp);
                }
            }

            byte[] resultArr = rentOutput
                ? ArrayPool<byte>.Shared.Rent(outLen)
                : GC.AllocateUninitializedArray<byte>(outLen);
            Span<byte> result = resultArr.AsSpan(0, outLen);
            Span<ushort> v = stackalloc ushort[4];
            for (int i = 0; i < (int)nPixels; ++i)
            {
                if (outType == PngColorType.GreyAlpha)
                {
                    v[0] = rgba[4 * i];
                    v[1] = rgba[4 * i + 3];
                }
                else
                    for (int c = 0; c < nOut; ++c)
                        v[c] = rgba[4 * i + c];
                for (int c = 0; c < nOut; ++c)
                {
                    if (outBits == 16)
                        BinaryPrimitives.WriteUInt16BigEndian(result.Slice(2 * (nOut * i + c)), v[c]);
                    else
                        result[nOut * i + c] = (byte)(v[c] >> 8);
                }
            }
            return resultArr;
        }
        finally
        {
            if (rentedRaw != null)
                ArrayPool<byte>.Shared.Return(rentedRaw);
            if (rentedRgba != null)
                ArrayPool<ushort>.Shared.Return(rentedRgba);
        }
    }

    private ref struct BufferedZLibReader
    {
        private readonly ZLibStream z;
        private readonly byte[] buf;
        private int pos;
        private int end;

        public BufferedZLibReader(ZLibStream z, byte[] buf)
        {
            this.z = z;
            this.buf = buf;
            pos = 0;
            end = 0;
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public bool ReadRow(int count, Span<byte> fallbackBuf, out ReadOnlySpan<byte> row)
        {
            int avail = end - pos;
            if (avail >= count)
            {
                row = buf.AsSpan(pos, count);
                pos += count;
                return true;
            }
            return ReadRowSlow(count, fallbackBuf, out row);
        }

        private bool ReadRowSlow(int count, Span<byte> fallbackBuf, out ReadOnlySpan<byte> row)
        {
            int copied = 0;
            int avail = end - pos;
            if (avail > 0)
            {
                buf.AsSpan(pos, avail).CopyTo(fallbackBuf);
                copied = avail;
                pos = end;
            }
            while (copied < count)
            {
                int rem = count - copied;
                if (rem >= buf.Length)
                {
                    int n = z.Read(fallbackBuf.Slice(copied, rem));
                    if (n == 0)
                    {
                        row = default;
                        return false;
                    }
                    copied += n;
                }
                else
                {
                    pos = 0;
                    end = z.Read(buf, 0, buf.Length);
                    if (end == 0)
                    {
                        row = default;
                        return false;
                    }
                    int take = Math.Min(end, rem);
                    buf.AsSpan(0, take).CopyTo(fallbackBuf.Slice(copied, take));
                    pos = take;
                    copied += take;
                }
            }
            row = fallbackBuf.Slice(0, count);
            return true;
        }

        public void VerifyEnd()
        {
            if (pos < end)
                throw new PngException("decompressed image data is too large");
            Span<byte> extra = stackalloc byte[1];
            if (z.Read(extra) > 0)
                throw new PngException("decompressed image data is too large");
        }
    }

    private static unsafe void StreamDecodeNonInterlaced(
        ReadOnlySpan<byte> data, int idatCount, int firstIdatPos, int firstIdatLen, long totalIdatLen,
        Info info, int w, int h, int stride, int filterBpp, PngColorType outType, int outBytesPerPixel,
        byte[]? palette, byte[]? trns, bool exactMatch, bool conv8, Span<byte> dst)
    {
        if (idatCount == 1)
        {
            ReadOnlySpan<byte> idatSpan = data.Slice(firstIdatPos, firstIdatLen);
            byte dummy = 0;
            fixed (byte* ptr = idatSpan)
            {
                using UnmanagedMemoryStream ums = new(idatSpan.IsEmpty ? &dummy : ptr, idatSpan.Length);
                StreamDecodeFromIdatStream(ums, info, w, h, stride, filterBpp, outType, outBytesPerPixel,
                                           palette, trns, exactMatch, conv8, dst);
            }
            return;
        }
        if (idatCount == 0)
        {
            using MemoryStream empty = new([], writable: false);
            StreamDecodeFromIdatStream(empty, info, w, h, stride, filterBpp, outType, outBytesPerPixel,
                                       palette, trns, exactMatch, conv8, dst);
            return;
        }
        if (totalIdatLen > Array.MaxLength)
            throw new PngException("image is too large");
        byte[] idatBuf = ArrayPool<byte>.Shared.Rent((int)totalIdatLen);
        try
        {
            CopyIdatChunks(data, idatBuf);
            using MemoryStream ms = new(idatBuf, 0, (int)totalIdatLen, writable: false);
            StreamDecodeFromIdatStream(ms, info, w, h, stride, filterBpp, outType, outBytesPerPixel,
                                       palette, trns, exactMatch, conv8, dst);
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(idatBuf);
        }
    }

    private static void StreamDecodeFromIdatStream(
        Stream idatStream, Info info, int w, int h, int stride, int filterBpp,
        PngColorType outType, int outBytesPerPixel, byte[]? palette, byte[]? trns,
        bool exactMatch, bool conv8, Span<byte> dst)
    {
        int rowBytes = 1 + stride;
        byte[] readBuf = ArrayPool<byte>.Shared.Rent(Math.Max(65536, rowBytes));
        byte[] rowFallback = ArrayPool<byte>.Shared.Rent(rowBytes);
        byte[]? prevArr = exactMatch ? null : ArrayPool<byte>.Shared.Rent(stride);
        byte[]? curArr = exactMatch ? null : ArrayPool<byte>.Shared.Rent(stride);
        try
        {
            using ZLibStream z = new(idatStream, CompressionMode.Decompress);
            BufferedZLibReader reader = new(z, readBuf);

            if (exactMatch)
            {
                for (int y = 0; y < h; ++y)
                {
                    if (!reader.ReadRow(rowBytes, rowFallback, out ReadOnlySpan<byte> row))
                        throw new PngException("image data is truncated");
                    Span<byte> dstRow = dst.Slice(y * stride, stride);
                    ReadOnlySpan<byte> prevRow = y > 0 ? dst.Slice((y - 1) * stride, stride) : ReadOnlySpan<byte>.Empty;
                    Unfilter(row[0], row.Slice(1, stride), dstRow, prevRow, filterBpp);
                }
            }
            else if (conv8)
            {
                int outRowBytes = w * outBytesPerPixel;
                byte[] prev = prevArr!, cur = curArr!;
                for (int y = 0; y < h; ++y)
                {
                    if (!reader.ReadRow(rowBytes, rowFallback, out ReadOnlySpan<byte> row))
                        throw new PngException("image data is truncated");
                    Unfilter(row[0], row.Slice(1, stride), cur.AsSpan(0, stride),
                             y > 0 ? prev.AsSpan(0, stride) : ReadOnlySpan<byte>.Empty, filterBpp);
                    UnpackRow8(cur.AsSpan(0, stride), dst.Slice(y * outRowBytes, outRowBytes),
                               w, info.ColorType, outType, palette, trns);
                    (prev, cur) = (cur, prev);
                }
            }
            else
            {
                // 16-bit Grey / GreyAlpha -> 16-bit RGB
                int step = info.ColorType == PngColorType.Grey ? 2 : 4;
                byte[] prev = prevArr!, cur = curArr!;
                for (int y = 0; y < h; ++y)
                {
                    if (!reader.ReadRow(rowBytes, rowFallback, out ReadOnlySpan<byte> row))
                        throw new PngException("image data is truncated");
                    Unfilter(row[0], row.Slice(1, stride), cur.AsSpan(0, stride),
                             y > 0 ? prev.AsSpan(0, stride) : ReadOnlySpan<byte>.Empty, filterBpp);
                    Span<byte> dstRow = dst.Slice(y * w * 6, w * 6);
                    for (int x = 0, si = 0, di = 0; x < w; ++x, si += step, di += 6)
                    {
                        byte hi = cur[si], lo = cur[si + 1];
                        dstRow[di] = hi;
                        dstRow[di + 1] = lo;
                        dstRow[di + 2] = hi;
                        dstRow[di + 3] = lo;
                        dstRow[di + 4] = hi;
                        dstRow[di + 5] = lo;
                    }
                    (prev, cur) = (cur, prev);
                }
            }

            reader.VerifyEnd();
        }
        catch (Exception e) when (e is InvalidDataException or IOException)
        {
            throw new PngException(e.Message);
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(readBuf);
            ArrayPool<byte>.Shared.Return(rowFallback);
            if (prevArr != null)
                ArrayPool<byte>.Shared.Return(prevArr);
            if (curArr != null)
                ArrayPool<byte>.Shared.Return(curArr);
        }
    }

    private static void CopyIdatChunks(ReadOnlySpan<byte> data, byte[] idatBuf)
    {
        int dstPos = 0, p = 8;
        while (p <= data.Length - 12)
        {
            int len = (int)BinaryPrimitives.ReadUInt32BigEndian(data[p..]);
            ReadOnlySpan<byte> type = data.Slice(p + 4, 4);
            if (type.SequenceEqual("IDAT"u8))
            {
                data.Slice(p + 8, len).CopyTo(idatBuf.AsSpan(dstPos));
                dstPos += len;
            }
            else if (type.SequenceEqual("IEND"u8))
                break;
            p += 12 + len;
        }
    }

    private static unsafe byte[] InflateIdat(ReadOnlySpan<byte> data, int idatCount, int firstIdatPos,
                                             int firstIdatLen, long totalIdatLen, long requiredRaw,
                                             bool plausibleSize, out byte[]? rentedRaw)
    {
        if (idatCount == 1)
        {
            ReadOnlySpan<byte> idatSpan = data.Slice(firstIdatPos, firstIdatLen);
            byte dummy = 0;
            fixed (byte* ptr = idatSpan)
            {
                using UnmanagedMemoryStream ums = new(idatSpan.IsEmpty ? &dummy : ptr, idatSpan.Length);
                return InflateStream(ums, requiredRaw, plausibleSize, out rentedRaw);
            }
        }

        if (idatCount == 0)
        {
            using MemoryStream empty = new([], writable: false);
            return InflateStream(empty, requiredRaw, plausibleSize, out rentedRaw);
        }

        if (totalIdatLen > Array.MaxLength)
            throw new PngException("image is too large");
        byte[] idatBuf = ArrayPool<byte>.Shared.Rent((int)totalIdatLen);
        try
        {
            CopyIdatChunks(data, idatBuf);
            using MemoryStream ms = new(idatBuf, 0, (int)totalIdatLen, writable: false);
            return InflateStream(ms, requiredRaw, plausibleSize, out rentedRaw);
        }
        finally
        {
            ArrayPool<byte>.Shared.Return(idatBuf);
        }
    }

    private static byte[] InflateStream(Stream idatStream, long requiredRaw, bool plausibleSize, out byte[]? rentedRaw)
    {
        rentedRaw = null;
        try
        {
            using ZLibStream z = new(idatStream, CompressionMode.Decompress);
            byte[] raw;
            if (plausibleSize)
            {
                raw = ArrayPool<byte>.Shared.Rent((int)requiredRaw);
                rentedRaw = raw;
                int offset = 0, remaining = (int)requiredRaw;
                while (remaining > 0)
                {
                    int n = z.Read(raw, offset, remaining);
                    if (n == 0)
                        break;
                    offset += n;
                    remaining -= n;
                }
                if (remaining > 0)
                    throw new PngException("image data is truncated");
            }
            else
            {
                using MemoryStream rawStream = new();
                byte[] chunk = ArrayPool<byte>.Shared.Rent(65536);
                try
                {
                    long remaining = requiredRaw;
                    while (remaining > 0)
                    {
                        int toRead = (int)Math.Min(chunk.Length, remaining);
                        int n = z.Read(chunk, 0, toRead);
                        if (n == 0)
                            break;
                        rawStream.Write(chunk, 0, n);
                        remaining -= n;
                    }
                    if (remaining > 0)
                        throw new PngException("image data is truncated");
                    raw = rawStream.ToArray();
                }
                finally
                {
                    ArrayPool<byte>.Shared.Return(chunk);
                }
            }
            // Read one more byte to verify the zlib Adler-32 trailer and reject
            // excess decompressed data (matching lodepng's expected_size check).
            Span<byte> extra = stackalloc byte[1];
            if (z.Read(extra) > 0)
                throw new PngException("decompressed image data is too large");
            return raw;
        }
        catch (Exception e)
        {
            if (rentedRaw != null)
            {
                ArrayPool<byte>.Shared.Return(rentedRaw);
                rentedRaw = null;
            }
            if (e is InvalidDataException or IOException)
                throw new PngException(e.Message);
            throw;
        }
    }

    private static void UnpackRow8(ReadOnlySpan<byte> src, Span<byte> dst, int w,
                                   PngColorType inType, PngColorType outType, byte[]? palette, byte[]? trns)
    {
        ref byte sRef = ref MemoryMarshal.GetReference(src);
        ref byte dRef = ref MemoryMarshal.GetReference(dst);
        switch (inType)
        {
            case PngColorType.Grey:
                if (outType == PngColorType.RGB)
                {
                    for (int x = 0, di = 0; x < w; ++x, di += 3)
                    {
                        byte g = Unsafe.Add(ref sRef, x);
                        Unsafe.Add(ref dRef, di) = g;
                        Unsafe.Add(ref dRef, di + 1) = g;
                        Unsafe.Add(ref dRef, di + 2) = g;
                    }
                }
                else // RGBA
                {
                    for (int x = 0, di = 0; x < w; ++x, di += 4)
                    {
                        byte g = Unsafe.Add(ref sRef, x);
                        Unsafe.Add(ref dRef, di) = g;
                        Unsafe.Add(ref dRef, di + 1) = g;
                        Unsafe.Add(ref dRef, di + 2) = g;
                        Unsafe.Add(ref dRef, di + 3) = 255;
                    }
                }
                break;

            case PngColorType.GreyAlpha:
                if (outType == PngColorType.Grey)
                {
                    for (int x = 0; x < w; ++x)
                        Unsafe.Add(ref dRef, x) = Unsafe.Add(ref sRef, 2 * x);
                }
                else if (outType == PngColorType.RGB)
                {
                    for (int x = 0, si = 0, di = 0; x < w; ++x, si += 2, di += 3)
                    {
                        byte g = Unsafe.Add(ref sRef, si);
                        Unsafe.Add(ref dRef, di) = g;
                        Unsafe.Add(ref dRef, di + 1) = g;
                        Unsafe.Add(ref dRef, di + 2) = g;
                    }
                }
                else // RGBA
                {
                    for (int x = 0, si = 0, di = 0; x < w; ++x, si += 2, di += 4)
                    {
                        byte g = Unsafe.Add(ref sRef, si);
                        Unsafe.Add(ref dRef, di) = g;
                        Unsafe.Add(ref dRef, di + 1) = g;
                        Unsafe.Add(ref dRef, di + 2) = g;
                        Unsafe.Add(ref dRef, di + 3) = Unsafe.Add(ref sRef, si + 1);
                    }
                }
                break;

            case PngColorType.RGB:
                if (outType == PngColorType.RGBA)
                {
                    for (int x = 0, si = 0, di = 0; x < w; ++x, si += 3, di += 4)
                    {
                        Unsafe.Add(ref dRef, di) = Unsafe.Add(ref sRef, si);
                        Unsafe.Add(ref dRef, di + 1) = Unsafe.Add(ref sRef, si + 1);
                        Unsafe.Add(ref dRef, di + 2) = Unsafe.Add(ref sRef, si + 2);
                        Unsafe.Add(ref dRef, di + 3) = 255;
                    }
                }
                else // Grey
                {
                    for (int x = 0, si = 0; x < w; ++x, si += 3)
                        Unsafe.Add(ref dRef, x) = Unsafe.Add(ref sRef, si);
                }
                break;

            case PngColorType.RGBA:
                if (outType == PngColorType.RGB)
                {
                    for (int x = 0, si = 0, di = 0; x < w; ++x, si += 4, di += 3)
                    {
                        Unsafe.Add(ref dRef, di) = Unsafe.Add(ref sRef, si);
                        Unsafe.Add(ref dRef, di + 1) = Unsafe.Add(ref sRef, si + 1);
                        Unsafe.Add(ref dRef, di + 2) = Unsafe.Add(ref sRef, si + 2);
                    }
                }
                else // Grey
                {
                    for (int x = 0, si = 0; x < w; ++x, si += 4)
                        Unsafe.Add(ref dRef, x) = Unsafe.Add(ref sRef, si);
                }
                break;

            case PngColorType.Palette:
            {
                int palLen = palette!.Length;
                ref byte pRef = ref MemoryMarshal.GetArrayDataReference(palette);
                if (outType == PngColorType.RGB)
                {
                    for (int x = 0, di = 0; x < w; ++x, di += 3)
                    {
                        int idx = Unsafe.Add(ref sRef, x);
                        int po = 3 * idx;
                        if (po + 2 >= palLen)
                            throw new PngException("palette index out of range");
                        Unsafe.Add(ref dRef, di) = Unsafe.Add(ref pRef, po);
                        Unsafe.Add(ref dRef, di + 1) = Unsafe.Add(ref pRef, po + 1);
                        Unsafe.Add(ref dRef, di + 2) = Unsafe.Add(ref pRef, po + 2);
                    }
                }
                else if (outType == PngColorType.RGBA)
                {
                    int trnsLen = trns?.Length ?? 0;
                    for (int x = 0, di = 0; x < w; ++x, di += 4)
                    {
                        int idx = Unsafe.Add(ref sRef, x);
                        int po = 3 * idx;
                        if (po + 2 >= palLen)
                            throw new PngException("palette index out of range");
                        Unsafe.Add(ref dRef, di) = Unsafe.Add(ref pRef, po);
                        Unsafe.Add(ref dRef, di + 1) = Unsafe.Add(ref pRef, po + 1);
                        Unsafe.Add(ref dRef, di + 2) = Unsafe.Add(ref pRef, po + 2);
                        Unsafe.Add(ref dRef, di + 3) = idx < trnsLen ? trns![idx] : (byte)255;
                    }
                }
                else // Grey
                {
                    for (int x = 0; x < w; ++x)
                    {
                        int idx = Unsafe.Add(ref sRef, x);
                        int po = 3 * idx;
                        if (po + 2 >= palLen)
                            throw new PngException("palette index out of range");
                        Unsafe.Add(ref dRef, x) = Unsafe.Add(ref pRef, po);
                    }
                }
                break;
            }
        }
    }

    // Unfilters one (sub)image of _pw_ x _ph_ pixels starting at raw[pos]
    // and stores its pixels, as 16-bit RGBA, at (x0 + x * dx, y0 + y * dy).
    private static int DecodePass(byte[] raw, int pos, Info info, byte[]? palette, byte[]? trns,
                                  ushort[] rgba, int pw, int ph, int x0, int y0, int dx, int dy, int bpp)
    {
        long strideL = ((long)pw * bpp + 7) / 8;
        if (strideL > Array.MaxLength)
            throw new PngException("image is too large");
        int stride = (int)strideL;
        int filterBpp = Math.Max(1, bpp / 8);  // bytes per complete pixel, rounded up to 1
        byte[] prev = new byte[stride], cur = new byte[stride];
        for (int y = 0; y < ph; ++y)
        {
            if ((long)pos + 1 + stride > raw.Length)
                throw new PngException("image data is truncated");
            byte filter = raw[pos++];
            Unfilter(filter, raw.AsSpan(pos, stride), cur, y > 0 ? prev : ReadOnlySpan<byte>.Empty, filterBpp);
            pos += stride;

            for (int x = 0; x < pw; ++x)
            {
                int o = 4 * ((y0 + y * dy) * info.Width + x0 + x * dx);
                ReadPixel(cur, x, info, palette, trns, rgba.AsSpan(o, 4));
            }
            (prev, cur) = (cur, prev);
        }
        return pos;
    }

    private static void Unfilter(byte filter, ReadOnlySpan<byte> src, Span<byte> dst, ReadOnlySpan<byte> prev, int bpp)
    {
        switch (filter)
        {
            case 0:  // None
                if (!Unsafe.AreSame(ref MemoryMarshal.GetReference(src), ref MemoryMarshal.GetReference(dst)))
                    src.CopyTo(dst);
                break;
            case 1:  // Sub
                UnfilterSub(src, dst, bpp);
                break;
            case 2:  // Up
                UnfilterUp(src, dst, prev);
                break;
            case 3:  // Average
                UnfilterAverage(src, dst, prev, bpp);
                break;
            case 4:  // Paeth
                UnfilterPaeth(src, dst, prev, bpp);
                break;
            default:
                throw new PngException($"invalid filter type {filter}");
        }
    }

    private static void UnfilterUp(ReadOnlySpan<byte> src, Span<byte> dst, ReadOnlySpan<byte> prev)
    {
        int len = dst.Length;
        if (len == 0)
            return;
        if (prev.IsEmpty)
        {
            if (!Unsafe.AreSame(ref MemoryMarshal.GetReference(src), ref MemoryMarshal.GetReference(dst)))
                src.CopyTo(dst);
            return;
        }

        ref byte sRef = ref MemoryMarshal.GetReference(src);
        ref byte pRef = ref MemoryMarshal.GetReference(prev);
        ref byte dRef = ref MemoryMarshal.GetReference(dst);
        int i = 0;

        if (Avx2.IsSupported && len >= 32)
        {
            for (; i + 32 <= len; i += 32)
            {
                Vector256<byte> sv = Vector256.LoadUnsafe(ref sRef, (nuint)i);
                Vector256<byte> pv = Vector256.LoadUnsafe(ref pRef, (nuint)i);
                Avx2.Add(sv, pv).StoreUnsafe(ref dRef, (nuint)i);
            }
        }
        if (Sse2.IsSupported && i + 16 <= len)
        {
            for (; i + 16 <= len; i += 16)
            {
                Vector128<byte> sv = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                Vector128<byte> pv = Vector128.LoadUnsafe(ref pRef, (nuint)i);
                Sse2.Add(sv, pv).StoreUnsafe(ref dRef, (nuint)i);
            }
        }
        for (; i < len; ++i)
            Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Unsafe.Add(ref pRef, i));
    }

    private static void UnfilterSub(ReadOnlySpan<byte> src, Span<byte> dst, int bpp)
    {
        int len = dst.Length;
        if (len == 0)
            return;

        ref byte sRef = ref MemoryMarshal.GetReference(src);
        ref byte dRef = ref MemoryMarshal.GetReference(dst);
        int i = 0;

        if (Sse2.IsSupported)
        {
            if (bpp == 4 && len >= 16)
            {
                Vector128<byte> carry = Vector128<byte>.Zero;
                for (; i + 16 <= len; i += 16)
                {
                    Vector128<byte> v = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 4));
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 8));
                    v = Sse2.Add(v, carry);
                    v.StoreUnsafe(ref dRef, (nuint)i);
                    carry = Sse2.Shuffle(v.AsInt32(), 0xFF).AsByte();
                }
            }
            else if (bpp == 3 && Ssse3.IsSupported && len >= 16)
            {
                Vector128<byte> carryMask = Vector128.Create(
                    (byte)9, 10, 11, 9, 10, 11, 9, 10, 11, 9, 10, 11, 0x80, 0x80, 0x80, 0x80);
                Vector128<byte> carry = Vector128<byte>.Zero;
                for (; i + 16 <= len; i += 12)
                {
                    Vector128<byte> v = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 3));
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 6));
                    v = Sse2.Add(v, carry);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i), v.AsUInt64().GetElement(0));
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i + 8), v.AsUInt32().GetElement(2));
                    carry = Ssse3.Shuffle(v, carryMask);
                }
            }
            else if (bpp == 1 && Ssse3.IsSupported && len >= 16)
            {
                Vector128<byte> carryMask = Vector128.Create((byte)15);
                Vector128<byte> carry = Vector128<byte>.Zero;
                for (; i + 16 <= len; i += 16)
                {
                    Vector128<byte> v = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 1));
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 2));
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 4));
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 8));
                    v = Sse2.Add(v, carry);
                    v.StoreUnsafe(ref dRef, (nuint)i);
                    carry = Ssse3.Shuffle(v, carryMask);
                }
            }
            else if (bpp == 8 && len >= 16)
            {
                Vector128<byte> carry = Vector128<byte>.Zero;
                for (; i + 16 <= len; i += 16)
                {
                    Vector128<byte> v = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                    v = Sse2.Add(v, Sse2.ShiftLeftLogical128BitLane(v, 8));
                    v = Sse2.Add(v, carry);
                    v.StoreUnsafe(ref dRef, (nuint)i);
                    carry = Sse2.Shuffle(v.AsInt32(), 0xEE).AsByte();
                }
            }
        }

        if (i == 0)
        {
            int first = Math.Min(bpp, len);
            for (; i < first; ++i)
                Unsafe.Add(ref dRef, i) = Unsafe.Add(ref sRef, i);
        }
        for (; i < len; ++i)
            Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Unsafe.Add(ref dRef, i - bpp));
    }

    private static void UnfilterAverage(ReadOnlySpan<byte> src, Span<byte> dst, ReadOnlySpan<byte> prev, int bpp)
    {
        int len = dst.Length;
        if (len == 0)
            return;

        ref byte sRef = ref MemoryMarshal.GetReference(src);
        ref byte dRef = ref MemoryMarshal.GetReference(dst);

        if (prev.IsEmpty)
        {
            int first = Math.Min(bpp, len);
            for (int k = 0; k < first; ++k)
                Unsafe.Add(ref dRef, k) = Unsafe.Add(ref sRef, k);
            for (int k = first; k < len; ++k)
                Unsafe.Add(ref dRef, k) = (byte)(Unsafe.Add(ref sRef, k) + (Unsafe.Add(ref dRef, k - bpp) >> 1));
            return;
        }

        ref byte pRef = ref MemoryMarshal.GetReference(prev);
        int i = 0;

        // Complement-domain SIMD Average:
        // floor((a + b) / 2) = ~pavgb(~a, ~b)  =>  ~dst = pavgb(~a, ~b) - src (mod 256).
        if (Sse2.IsSupported)
        {
            if (bpp == 4 && len >= 20)
            {
                for (; i < 4; ++i)
                    Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + (Unsafe.Add(ref pRef, i) >> 1));
                Vector128<byte> allFF = Vector128.Create((byte)0xFF);
                Vector128<byte> na = Sse2.Xor(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<uint>(ref dRef)).AsByte(), allFF);
                for (; i + 16 <= len; i += 16)
                {
                    Vector128<byte> sv = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                    Vector128<byte> nb = Sse2.Xor(Vector128.LoadUnsafe(ref pRef, (nuint)i), allFF);

                    Vector128<byte> n0 = Sse2.Subtract(Sse2.Average(na, nb), sv);
                    Vector128<byte> n1 = Sse2.Subtract(Sse2.Average(n0, Sse2.ShiftRightLogical128BitLane(nb, 4)),
                                                       Sse2.ShiftRightLogical128BitLane(sv, 4));
                    Vector128<byte> n2 = Sse2.Subtract(Sse2.Average(n1, Sse2.ShiftRightLogical128BitLane(nb, 8)),
                                                       Sse2.ShiftRightLogical128BitLane(sv, 8));
                    Vector128<byte> n3 = Sse2.Subtract(Sse2.Average(n2, Sse2.ShiftRightLogical128BitLane(nb, 12)),
                                                       Sse2.ShiftRightLogical128BitLane(sv, 12));
                    na = n3;

                    Vector128<uint> p01 = Sse2.UnpackLow(n0.AsUInt32(), n1.AsUInt32());
                    Vector128<uint> p23 = Sse2.UnpackLow(n2.AsUInt32(), n3.AsUInt32());
                    Vector128<byte> packed = Sse2.UnpackLow(p01.AsUInt64(), p23.AsUInt64()).AsByte();
                    Sse2.Xor(packed, allFF).StoreUnsafe(ref dRef, (nuint)i);
                }
            }
            else if (bpp == 3 && len >= 19)
            {
                for (; i < 3; ++i)
                    Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + (Unsafe.Add(ref pRef, i) >> 1));
                uint d0 = (uint)(dRef | (Unsafe.Add(ref dRef, 1) << 8) | (Unsafe.Add(ref dRef, 2) << 16));
                Vector128<byte> allFF = Vector128.Create((byte)0xFF);
                Vector128<byte> na = Vector128.CreateScalarUnsafe(~d0).AsByte();
                for (; i + 16 <= len; i += 12)
                {
                    Vector128<byte> sv = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                    Vector128<byte> nb = Sse2.Xor(Vector128.LoadUnsafe(ref pRef, (nuint)i), allFF);

                    Vector128<byte> n0 = Sse2.Subtract(Sse2.Average(na, nb), sv);
                    Vector128<byte> n1 = Sse2.Subtract(Sse2.Average(n0, Sse2.ShiftRightLogical128BitLane(nb, 3)),
                                                       Sse2.ShiftRightLogical128BitLane(sv, 3));
                    Vector128<byte> n2 = Sse2.Subtract(Sse2.Average(n1, Sse2.ShiftRightLogical128BitLane(nb, 6)),
                                                       Sse2.ShiftRightLogical128BitLane(sv, 6));
                    Vector128<byte> n3 = Sse2.Subtract(Sse2.Average(n2, Sse2.ShiftRightLogical128BitLane(nb, 9)),
                                                       Sse2.ShiftRightLogical128BitLane(sv, 9));
                    na = n3;

                    uint r0 = (~n0.AsUInt32().GetElement(0)) & 0x00FFFFFFu;
                    uint r1 = (~n1.AsUInt32().GetElement(0)) & 0x00FFFFFFu;
                    uint r2 = (~n2.AsUInt32().GetElement(0)) & 0x00FFFFFFu;
                    uint r3 = (~n3.AsUInt32().GetElement(0)) & 0x00FFFFFFu;
                    ulong lo8 = (ulong)r0 | ((ulong)r1 << 24) | ((ulong)r2 << 48);
                    uint hi4 = (r2 >> 16) | (r3 << 8);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i), lo8);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i + 8), hi4);
                }
            }
            else if (bpp == 8 && len >= 24)
            {
                for (; i < 8; ++i)
                    Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + (Unsafe.Add(ref pRef, i) >> 1));
                Vector128<byte> allFF = Vector128.Create((byte)0xFF);
                Vector128<byte> na = Sse2.Xor(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref dRef)).AsByte(), allFF);
                for (; i + 16 <= len; i += 16)
                {
                    Vector128<byte> sv = Vector128.LoadUnsafe(ref sRef, (nuint)i);
                    Vector128<byte> nb = Sse2.Xor(Vector128.LoadUnsafe(ref pRef, (nuint)i), allFF);

                    Vector128<byte> n0 = Sse2.Subtract(Sse2.Average(na, nb), sv);
                    Vector128<byte> n1 = Sse2.Subtract(Sse2.Average(n0, Sse2.ShiftRightLogical128BitLane(nb, 8)),
                                                       Sse2.ShiftRightLogical128BitLane(sv, 8));
                    na = n1;
                    Vector128<byte> packed = Sse2.UnpackLow(n0.AsUInt64(), n1.AsUInt64()).AsByte();
                    Sse2.Xor(packed, allFF).StoreUnsafe(ref dRef, (nuint)i);
                }
            }
        }

        if (i == 0)
        {
            int first = Math.Min(bpp, len);
            for (; i < first; ++i)
                Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + (Unsafe.Add(ref pRef, i) >> 1));
        }
        for (; i < len; ++i)
            Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) +
                                             ((Unsafe.Add(ref dRef, i - bpp) + Unsafe.Add(ref pRef, i)) >> 1));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<short> Abs16(Vector128<short> v) =>
        Ssse3.IsSupported ? Ssse3.Abs(v).AsInt16()
                          : Sse2.Max(v, Sse2.Subtract(Vector128<short>.Zero, v));

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<short> Blend16(Vector128<short> a, Vector128<short> b, Vector128<short> mask) =>
        Sse41.IsSupported ? Sse41.BlendVariable(a, b, mask)
                          : Sse2.Or(Sse2.And(mask, b), Sse2.AndNot(mask, a));

    // Exact 16-bit SIMD PNG Paeth step (ties: a < b < c) with b/c/s terms precomputed off the a-chain.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<short> PaethStep(Vector128<short> a, Vector128<short> c, Vector128<short> s,
                                              Vector128<short> d1, Vector128<short> pa,
                                              Vector128<short> bs, Vector128<short> cs)
    {
        Vector128<short> d2 = Sse2.Subtract(a, c);
        Vector128<short> d3 = Sse2.Add(d1, d2);
        Vector128<short> pb = Abs16(d2);
        Vector128<short> pc = Abs16(d3);
        Vector128<short> aPlusS = Sse2.And(Sse2.Add(a, s), Vector128.Create((short)0xFF));
        Vector128<short> pickB = Sse2.CompareGreaterThan(pa, pb);
        Vector128<short> minAB = Sse2.Min(pa, pb);
        Vector128<short> ab = Blend16(aPlusS, bs, pickB);
        Vector128<short> pickC = Sse2.CompareGreaterThan(minAB, pc);
        return Blend16(ab, cs, pickC);
    }

    private static void UnfilterPaeth(ReadOnlySpan<byte> src, Span<byte> dst, ReadOnlySpan<byte> prev, int bpp)
    {
        int len = dst.Length;
        if (len == 0)
            return;
        // Row 0: Paeth(a, 0, 0) == a, identical to Sub.
        if (prev.IsEmpty)
        {
            UnfilterSub(src, dst, bpp);
            return;
        }

        ref byte sRef = ref MemoryMarshal.GetReference(src);
        ref byte pRef = ref MemoryMarshal.GetReference(prev);
        ref byte dRef = ref MemoryMarshal.GetReference(dst);
        int i = 0;

        if (Sse2.IsSupported)
        {
            Vector128<byte> zeroB = Vector128<byte>.Zero;
            Vector128<short> maskFF = Vector128.Create((short)0xFF);

            if (bpp == 4 && len >= 12)
            {
                // First pixel: Paeth(0, b, 0) == b.
                for (; i < 4; ++i)
                    Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Unsafe.Add(ref pRef, i));
                Vector128<short> aPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<uint>(ref dRef)).AsByte(), zeroB).AsInt16();
                Vector128<short> cPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<uint>(ref pRef)).AsByte(), zeroB).AsInt16();
                for (; i + 8 <= len; i += 8)
                {
                    Vector128<short> vS = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref sRef, i))).AsByte(), zeroB).AsInt16();
                    Vector128<short> vB = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref pRef, i))).AsByte(), zeroB).AsInt16();
                    Vector128<short> vC = Sse2.UnpackLow(cPrev.AsInt64(), vB.AsInt64()).AsInt16();

                    Vector128<short> d1 = Sse2.Subtract(vB, vC);
                    Vector128<short> pa = Abs16(d1);
                    Vector128<short> bs = Sse2.And(Sse2.Add(vB, vS), maskFF);
                    Vector128<short> cs = Sse2.And(Sse2.Add(vC, vS), maskFF);

                    Vector128<short> a0 = PaethStep(aPrev, vC, vS, d1, pa, bs, cs);
                    Vector128<short> a1 = PaethStep(
                        a0, vB,
                        Sse2.ShiftRightLogical128BitLane(vS, 8),
                        Sse2.ShiftRightLogical128BitLane(d1, 8),
                        Sse2.ShiftRightLogical128BitLane(pa, 8),
                        Sse2.ShiftRightLogical128BitLane(bs, 8),
                        Sse2.ShiftRightLogical128BitLane(cs, 8));

                    Vector128<short> a01 = Sse2.UnpackLow(a0.AsInt64(), a1.AsInt64()).AsInt16();
                    Vector128<byte> packed8 = Sse2.PackUnsignedSaturate(a01, a01);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i), packed8.AsUInt64().GetElement(0));

                    aPrev = a1;
                    cPrev = Sse2.ShiftRightLogical128BitLane(vB, 8);
                }
            }
            else if (bpp == 3 && len >= 10)
            {
                for (; i < 3; ++i)
                    Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Unsafe.Add(ref pRef, i));
                uint d0 = (uint)(dRef | (Unsafe.Add(ref dRef, 1) << 8) | (Unsafe.Add(ref dRef, 2) << 16));
                uint p0 = (uint)(pRef | (Unsafe.Add(ref pRef, 1) << 8) | (Unsafe.Add(ref pRef, 2) << 16));
                Vector128<short> aPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(d0).AsByte(), zeroB).AsInt16();
                Vector128<short> cPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(p0).AsByte(), zeroB).AsInt16();
                for (; i + 7 <= len; i += 6)
                {
                    ulong s01 = (ulong)Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref sRef, i)) |
                                ((ulong)Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref sRef, i + 3)) << 32);
                    ulong b01 = (ulong)Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref pRef, i)) |
                                ((ulong)Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref pRef, i + 3)) << 32);
                    Vector128<short> vS = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(s01).AsByte(), zeroB).AsInt16();
                    Vector128<short> vB = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(b01).AsByte(), zeroB).AsInt16();
                    Vector128<short> vC = Sse2.UnpackLow(cPrev.AsInt64(), vB.AsInt64()).AsInt16();

                    Vector128<short> d1 = Sse2.Subtract(vB, vC);
                    Vector128<short> pa = Abs16(d1);
                    Vector128<short> bs = Sse2.And(Sse2.Add(vB, vS), maskFF);
                    Vector128<short> cs = Sse2.And(Sse2.Add(vC, vS), maskFF);

                    Vector128<short> a0 = PaethStep(aPrev, vC, vS, d1, pa, bs, cs);
                    Vector128<short> a1 = PaethStep(
                        a0, vB,
                        Sse2.ShiftRightLogical128BitLane(vS, 8),
                        Sse2.ShiftRightLogical128BitLane(d1, 8),
                        Sse2.ShiftRightLogical128BitLane(pa, 8),
                        Sse2.ShiftRightLogical128BitLane(bs, 8),
                        Sse2.ShiftRightLogical128BitLane(cs, 8));

                    Vector128<short> a01 = Sse2.UnpackLow(a0.AsInt64(), a1.AsInt64()).AsInt16();
                    ulong u = Sse2.PackUnsignedSaturate(a01, a01).AsUInt64().GetElement(0);
                    ulong packed6 = (u & 0x00FFFFFFUL) | ((u >> 32) << 24);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i), (uint)packed6);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i + 4), (ushort)(packed6 >> 32));

                    aPrev = a1;
                    cPrev = Sse2.ShiftRightLogical128BitLane(vB, 8);
                }
            }
            else if (bpp == 8 && len >= 16)
            {
                for (; i < 8; ++i)
                    Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Unsafe.Add(ref pRef, i));
                Vector128<short> aPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref dRef)).AsByte(), zeroB).AsInt16();
                Vector128<short> cPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref pRef)).AsByte(), zeroB).AsInt16();
                for (; i + 8 <= len; i += 8)
                {
                    Vector128<short> vS = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref sRef, i))).AsByte(), zeroB).AsInt16();
                    Vector128<short> vB = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref pRef, i))).AsByte(), zeroB).AsInt16();
                    Vector128<short> d1 = Sse2.Subtract(vB, cPrev);
                    Vector128<short> pa = Abs16(d1);
                    Vector128<short> bs = Sse2.And(Sse2.Add(vB, vS), maskFF);
                    Vector128<short> cs = Sse2.And(Sse2.Add(cPrev, vS), maskFF);
                    aPrev = PaethStep(aPrev, cPrev, vS, d1, pa, bs, cs);
                    cPrev = vB;
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i), Sse2.PackUnsignedSaturate(aPrev, aPrev).AsUInt64().GetElement(0));
                }
            }
            else if (bpp == 6 && len >= 14)
            {
                for (; i < 6; ++i)
                    Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Unsafe.Add(ref pRef, i));
                ulong d0 = Unsafe.ReadUnaligned<uint>(ref dRef) | ((ulong)Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref dRef, 4)) << 32);
                ulong p0 = Unsafe.ReadUnaligned<uint>(ref pRef) | ((ulong)Unsafe.ReadUnaligned<ushort>(ref Unsafe.Add(ref pRef, 4)) << 32);
                Vector128<short> aPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(d0).AsByte(), zeroB).AsInt16();
                Vector128<short> cPrev = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(p0).AsByte(), zeroB).AsInt16();
                for (; i + 8 <= len; i += 6)
                {
                    Vector128<short> vS = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref sRef, i))).AsByte(), zeroB).AsInt16();
                    Vector128<short> vB = Sse2.UnpackLow(Vector128.CreateScalarUnsafe(Unsafe.ReadUnaligned<ulong>(ref Unsafe.Add(ref pRef, i))).AsByte(), zeroB).AsInt16();
                    Vector128<short> d1 = Sse2.Subtract(vB, cPrev);
                    Vector128<short> pa = Abs16(d1);
                    Vector128<short> bs = Sse2.And(Sse2.Add(vB, vS), maskFF);
                    Vector128<short> cs = Sse2.And(Sse2.Add(cPrev, vS), maskFF);
                    aPrev = PaethStep(aPrev, cPrev, vS, d1, pa, bs, cs);
                    cPrev = vB;
                    ulong u = Sse2.PackUnsignedSaturate(aPrev, aPrev).AsUInt64().GetElement(0);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i), (uint)u);
                    Unsafe.WriteUnaligned(ref Unsafe.Add(ref dRef, i + 4), (ushort)(u >> 32));
                }
            }
        }

        if (i == 0)
        {
            int first = Math.Min(bpp, len);
            for (; i < first; ++i)
                Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Unsafe.Add(ref pRef, i));
        }
        for (; i < len; ++i)
        {
            int a = Unsafe.Add(ref dRef, i - bpp), b = Unsafe.Add(ref pRef, i), c = Unsafe.Add(ref pRef, i - bpp);
            Unsafe.Add(ref dRef, i) = (byte)(Unsafe.Add(ref sRef, i) + Paeth(a, b, c));
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static int Paeth(int a, int b, int c)
    {
        int d1 = b - c, d2 = a - c, d3 = d1 + d2;
        int pa = Math.Abs(d1), pb = Math.Abs(d2), pc = Math.Abs(d3);
        if (pa <= pb && pa <= pc)
            return a;
        return pb <= pc ? b : c;
    }

    // Reads pixel _x_ of an unfiltered scanline as 16-bit RGBA.
    private static void ReadPixel(byte[] line, int x, Info info, byte[]? palette, byte[]? trns, Span<ushort> rgba)
    {
        int bits = info.BitDepth;
        // Sample _i_ of this pixel, as stored (not rescaled).
        int sample(int i)
        {
            int n = SamplesPerPixel(info.ColorType);
            if (bits == 16)
                return BinaryPrimitives.ReadUInt16BigEndian(line.AsSpan(2 * (n * x + i)));
            if (bits == 8)
                return line[n * x + i];
            // 1, 2 or 4 bits: only grey and palette images, so n == 1
            int bitPos = x * bits;
            return (line[bitPos >> 3] >> (8 - bits - (bitPos & 7))) & ((1 << bits) - 1);
        }
        // Rescale a sample to 16 bits like lodepng (replicating the bits).
        ushort scale(int v) => bits switch
        {
            16 => (ushort)v,
            8 => (ushort)(v * 257),
            _ => (ushort)(v * 65535 / ((1 << bits) - 1)),
        };

        switch (info.ColorType)
        {
            case PngColorType.Grey:
            {
                int g = sample(0);
                ushort v = scale(g);
                bool transparent = trns != null && trns.Length >= 2 &&
                                   BinaryPrimitives.ReadUInt16BigEndian(trns) == g;
                rgba[0] = rgba[1] = rgba[2] = v;
                rgba[3] = transparent ? (ushort)0 : (ushort)65535;
                break;
            }
            case PngColorType.GreyAlpha:
                rgba[0] = rgba[1] = rgba[2] = scale(sample(0));
                rgba[3] = scale(sample(1));
                break;
            case PngColorType.RGB:
            {
                int r = sample(0), g = sample(1), b = sample(2);
                bool transparent = trns != null && trns.Length >= 6 &&
                                   BinaryPrimitives.ReadUInt16BigEndian(trns) == r &&
                                   BinaryPrimitives.ReadUInt16BigEndian(trns.AsSpan(2)) == g &&
                                   BinaryPrimitives.ReadUInt16BigEndian(trns.AsSpan(4)) == b;
                rgba[0] = scale(r);
                rgba[1] = scale(g);
                rgba[2] = scale(b);
                rgba[3] = transparent ? (ushort)0 : (ushort)65535;
                break;
            }
            case PngColorType.RGBA:
                for (int c = 0; c < 4; ++c)
                    rgba[c] = scale(sample(c));
                break;
            case PngColorType.Palette:
            {
                int index = sample(0);
                if (3 * index + 2 >= palette!.Length)
                    throw new PngException("palette index out of range");
                for (int c = 0; c < 3; ++c)
                    rgba[c] = (ushort)(palette[3 * index + c] * 257);
                rgba[3] = (ushort)((trns != null && index < trns.Length ? trns[index] : 255) * 257);
                break;
            }
        }
    }

    // lodepng_encode_memory() for 8-bit grey, RGB and RGBA pixels.
    public static byte[] Encode(ReadOnlySpan<byte> pixels, int width, int height, PngColorType colorType)
    {
        CHECK(colorType is PngColorType.Grey or PngColorType.RGB or PngColorType.RGBA);
        int n = SamplesPerPixel(colorType);
        int stride = width * n;
        CHECK_EQ(stride * height, pixels.Length);

        // Filter each scanline with the filter that minimizes the sum of
        // absolute values (lodepng's default heuristic).
        byte[] filtered = new byte[(stride + 1) * height];
        if (height >= 128 && ParallelJob.threadPool != null && RunningThreads() > 1)
        {
            unsafe
            {
                fixed (byte* pixPtr = pixels)
                {
                    nint pixAddr = (nint)pixPtr;
                    int pixLen = pixels.Length;
                    ParallelFor(0, height, (long y0, long y1) =>
                    {
                        ReadOnlySpan<byte> pixSpan = new((byte*)pixAddr, pixLen);
                        byte[] best = ArrayPool<byte>.Shared.Rent(stride);
                        byte[] trial = ArrayPool<byte>.Shared.Rent(stride);
                        try
                        {
                            Span<byte> bestSpan = best.AsSpan(0, stride);
                            Span<byte> trialSpan = trial.AsSpan(0, stride);
                            for (int y = (int)y0; y < (int)y1; ++y)
                            {
                                ReadOnlySpan<byte> cur = pixSpan.Slice(y * stride, stride);
                                ReadOnlySpan<byte> prev = y > 0 ? pixSpan.Slice((y - 1) * stride, stride) : ReadOnlySpan<byte>.Empty;
                                FilterEncodeRow(cur, prev, n, bestSpan, trialSpan,
                                                filtered.AsSpan(y * (stride + 1), stride + 1));
                            }
                        }
                        finally
                        {
                            ArrayPool<byte>.Shared.Return(best);
                            ArrayPool<byte>.Shared.Return(trial);
                        }
                    });
                }
            }
        }
        else
        {
            byte[] best = ArrayPool<byte>.Shared.Rent(stride);
            byte[] trial = ArrayPool<byte>.Shared.Rent(stride);
            try
            {
                Span<byte> bestSpan = best.AsSpan(0, stride);
                Span<byte> trialSpan = trial.AsSpan(0, stride);
                for (int y = 0; y < height; ++y)
                {
                    ReadOnlySpan<byte> cur = pixels.Slice(y * stride, stride);
                    ReadOnlySpan<byte> prev = y > 0 ? pixels.Slice((y - 1) * stride, stride) : ReadOnlySpan<byte>.Empty;
                    FilterEncodeRow(cur, prev, n, bestSpan, trialSpan,
                                    filtered.AsSpan(y * (stride + 1), stride + 1));
                }
            }
            finally
            {
                ArrayPool<byte>.Shared.Return(best);
                ArrayPool<byte>.Shared.Return(trial);
            }
        }

        using MemoryStream compressed = new();
        using (ZLibStream z = new(compressed, CompressionLevel.SmallestSize, leaveOpen: true))
            z.Write(filtered);

        using MemoryStream png = new(64 + (int)compressed.Length);
        png.Write(Signature);
        Span<byte> ihdr = stackalloc byte[13];
        BinaryPrimitives.WriteUInt32BigEndian(ihdr, (uint)width);
        BinaryPrimitives.WriteUInt32BigEndian(ihdr[4..], (uint)height);
        ihdr[8] = 8;
        ihdr[9] = (byte)colorType;
        ihdr[10] = ihdr[11] = ihdr[12] = 0;
        WriteChunk(png, "IHDR"u8, ihdr);
        WriteChunk(png, "IDAT"u8, compressed.GetBuffer().AsSpan(0, (int)compressed.Length));
        WriteChunk(png, "IEND"u8, []);
        return png.ToArray();
    }

    private static void FilterEncodeRow(ReadOnlySpan<byte> cur, ReadOnlySpan<byte> prev, int n,
                                        Span<byte> best, Span<byte> trial, Span<byte> dst)
    {
        int stride = cur.Length;
        int first = Math.Min(n, stride);
        bool hasPrev = !prev.IsEmpty;
        ref byte cRef = ref MemoryMarshal.GetReference(cur);
        ref byte pRef = ref MemoryMarshal.GetReference(prev);

        // Filter 0: None (unsigned sum, matching lodepng's heuristic).
        long bestSum = 0;
        for (int i = 0; i < stride; ++i)
            bestSum += Unsafe.Add(ref cRef, i);
        byte bestFilter = 0;

        // Filter 1: Sub.
        ref byte tRef = ref MemoryMarshal.GetReference(trial);
        long sum = 0;
        for (int i = 0; i < first; ++i)
        {
            byte v = Unsafe.Add(ref cRef, i);
            Unsafe.Add(ref tRef, i) = v;
            sum += Math.Abs((int)(sbyte)v);
        }
        for (int i = first; i < stride; ++i)
        {
            byte v = (byte)(Unsafe.Add(ref cRef, i) - Unsafe.Add(ref cRef, i - n));
            Unsafe.Add(ref tRef, i) = v;
            sum += Math.Abs((int)(sbyte)v);
        }
        if (sum < bestSum)
        {
            bestSum = sum;
            bestFilter = 1;
            Span<byte> tmp = best; best = trial; trial = tmp;
        }

        // Filter 2: Up.
        tRef = ref MemoryMarshal.GetReference(trial);
        sum = 0;
        if (hasPrev)
        {
            for (int i = 0; i < stride; ++i)
            {
                byte v = (byte)(Unsafe.Add(ref cRef, i) - Unsafe.Add(ref pRef, i));
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
        }
        else
        {
            for (int i = 0; i < stride; ++i)
            {
                byte v = Unsafe.Add(ref cRef, i);
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
        }
        if (sum < bestSum)
        {
            bestSum = sum;
            bestFilter = 2;
            Span<byte> tmp = best; best = trial; trial = tmp;
        }

        // Filter 3: Average.
        tRef = ref MemoryMarshal.GetReference(trial);
        sum = 0;
        if (hasPrev)
        {
            for (int i = 0; i < first; ++i)
            {
                byte v = (byte)(Unsafe.Add(ref cRef, i) - (Unsafe.Add(ref pRef, i) >> 1));
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
            for (int i = first; i < stride; ++i)
            {
                byte v = (byte)(Unsafe.Add(ref cRef, i) - ((Unsafe.Add(ref cRef, i - n) + Unsafe.Add(ref pRef, i)) >> 1));
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
        }
        else
        {
            for (int i = 0; i < first; ++i)
            {
                byte v = Unsafe.Add(ref cRef, i);
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
            for (int i = first; i < stride; ++i)
            {
                byte v = (byte)(Unsafe.Add(ref cRef, i) - (Unsafe.Add(ref cRef, i - n) >> 1));
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
        }
        if (sum < bestSum)
        {
            bestSum = sum;
            bestFilter = 3;
            Span<byte> tmp = best; best = trial; trial = tmp;
        }

        // Filter 4: Paeth (for row 0, Paeth(a, 0, 0) == a == Sub, so it cannot beat bestSum).
        if (hasPrev)
        {
            tRef = ref MemoryMarshal.GetReference(trial);
            sum = 0;
            for (int i = 0; i < first; ++i)
            {
                byte v = (byte)(Unsafe.Add(ref cRef, i) - Unsafe.Add(ref pRef, i));
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
            for (int i = first; i < stride; ++i)
            {
                byte v = (byte)(Unsafe.Add(ref cRef, i) - Paeth(Unsafe.Add(ref cRef, i - n),
                                                                Unsafe.Add(ref pRef, i),
                                                                Unsafe.Add(ref pRef, i - n)));
                Unsafe.Add(ref tRef, i) = v;
                sum += Math.Abs((int)(sbyte)v);
            }
            if (sum < bestSum)
            {
                bestFilter = 4;
                Span<byte> tmp = best; best = trial; trial = tmp;
            }
        }

        dst[0] = bestFilter;
        if (bestFilter == 0)
            cur.CopyTo(dst[1..]);
        else
            best.CopyTo(dst[1..]);
    }

    private static void WriteChunk(Stream s, ReadOnlySpan<byte> type, ReadOnlySpan<byte> body)
    {
        Span<byte> word = stackalloc byte[4];
        BinaryPrimitives.WriteUInt32BigEndian(word, (uint)body.Length);
        s.Write(word);
        s.Write(type);
        s.Write(body);
        uint crc = Crc32Update(Crc32Update(0xffffffffu, type), body) ^ 0xffffffffu;
        BinaryPrimitives.WriteUInt32BigEndian(word, crc);
        s.Write(word);
    }

    // Slicing-by-8 IEEE CRC-32 lookup table (8 x 256 entries = 8 KiB).
    private static readonly uint[] crcTables = MakeCrcTables();

    private static uint[] MakeCrcTables()
    {
        uint[] tables = new uint[8 * 256];
        for (uint n = 0; n < 256; ++n)
        {
            uint c = n;
            for (int k = 0; k < 8; ++k)
                c = (c & 1) != 0 ? 0xedb88320u ^ (c >> 1) : c >> 1;
            tables[n] = c;
        }
        for (int t = 1; t < 8; ++t)
        {
            int prevOff = (t - 1) * 256;
            int curOff = t * 256;
            for (int n = 0; n < 256; ++n)
            {
                uint c = tables[prevOff + n];
                tables[curOff + n] = (c >> 8) ^ tables[c & 0xff];
            }
        }
        return tables;
    }

    private static uint Crc32(ReadOnlySpan<byte> data) => Crc32Update(0xffffffffu, data) ^ 0xffffffffu;

    private static uint Crc32Update(uint c, ReadOnlySpan<byte> data)
    {
        ref uint tRef = ref MemoryMarshal.GetArrayDataReference(crcTables);
        ref byte dRef = ref MemoryMarshal.GetReference(data);
        int len = data.Length;
        int i = 0;

        if (BitConverter.IsLittleEndian)
        {
            for (; i + 8 <= len; i += 8)
            {
                uint lo = Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref dRef, i)) ^ c;
                uint hi = Unsafe.ReadUnaligned<uint>(ref Unsafe.Add(ref dRef, i + 4));
                c = Unsafe.Add(ref tRef, 7 * 256 + (int)(lo & 0xff)) ^
                    Unsafe.Add(ref tRef, 6 * 256 + (int)((lo >> 8) & 0xff)) ^
                    Unsafe.Add(ref tRef, 5 * 256 + (int)((lo >> 16) & 0xff)) ^
                    Unsafe.Add(ref tRef, 4 * 256 + (int)(lo >> 24)) ^
                    Unsafe.Add(ref tRef, 3 * 256 + (int)(hi & 0xff)) ^
                    Unsafe.Add(ref tRef, 2 * 256 + (int)((hi >> 8) & 0xff)) ^
                    Unsafe.Add(ref tRef, 1 * 256 + (int)((hi >> 16) & 0xff)) ^
                    Unsafe.Add(ref tRef, (int)(hi >> 24));
            }
        }

        for (; i < len; ++i)
            c = Unsafe.Add(ref tRef, (int)((c ^ Unsafe.Add(ref dRef, i)) & 0xff)) ^ (c >> 8);
        return c;
    }
}
