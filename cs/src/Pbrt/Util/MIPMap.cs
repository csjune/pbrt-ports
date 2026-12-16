// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/mipmap.h and mipmap.cpp
//
// pbrt's Filter<T>() is defined for T = Float and RGB; here the shared code
// is generic over a struct that provides the per-type texel lookups (so the
// JIT specializes it like the C++ templates), and Filter<T>() picks it.

using System.Numerics;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

// FilterFunction Definition
// (The enum names are what pbrt's ToString(FilterFunction) returns.)
public enum FilterFunction { Point, Bilinear, Trilinear, EWA }

// MIPMapFilterOptions Definition
public record struct MIPMapFilterOptions : IComparable<MIPMapFilterOptions>
{
    public FilterFunction filter = FilterFunction.EWA;
    public Float maxAnisotropy = 8f;

    public MIPMapFilterOptions() { }

    public readonly int CompareTo(MIPMapFilterOptions o)
    {
        int c = filter.CompareTo(o.filter);
        return c != 0 ? c : maxAnisotropy.CompareTo(o.maxAnisotropy);
    }

    public static bool operator <(MIPMapFilterOptions a, MIPMapFilterOptions b) => a.CompareTo(b) < 0;
    public static bool operator >(MIPMapFilterOptions a, MIPMapFilterOptions b) => a.CompareTo(b) > 0;

    public override readonly string ToString() =>
        FormattableString.Invariant($"[ MIPMapFilterOptions filter: {filter} maxAnisotropy: {maxAnisotropy} ]");
}

// MIPMap Definition
public sealed class MIPMap
{
    // MIPMap Private Members
    private static readonly StatMemoryCounter imageMapBytes = new("Memory/Image maps");

    private readonly Image[] pyramid;
    private readonly RGBColorSpace colorSpace;
    private readonly WrapMode wrapMode;
    private readonly MIPMapFilterOptions options;

    // MIPMap Method Definitions
    public MIPMap(Image image, RGBColorSpace colorSpace, WrapMode wrapMode, MIPMapFilterOptions options)
        : this(image, colorSpace, wrapMode, options, takeOwnership: false) { }

    internal MIPMap(Image image, RGBColorSpace colorSpace, WrapMode wrapMode, MIPMapFilterOptions options,
                    bool takeOwnership)
    {
        CHECK(colorSpace != null);
        this.colorSpace = colorSpace;
        this.wrapMode = wrapMode;
        this.options = options;
        List<Image> levels = Image.GeneratePyramid(image, wrapMode, takeOwnership);
        pyramid = Options.disableImageTextures ? [levels[^1]] : [.. levels];
        foreach (Image im in pyramid)
            imageMapBytes.Add(im.BytesUsed());
    }

    public static MIPMap CreateFromFile(string filename, MIPMapFilterOptions options, WrapMode wrapMode,
                                        ColorEncoding? encoding)
    {
        ImageAndMetadata imageAndMetadata = Image.Read(filename, encoding);

        Image image = imageAndMetadata.image;
        if (image.NChannels() != 1)
        {
            // Get the channels in a canonical order..
            ImageChannelDesc rgbaDesc = image.GetChannelDesc(["R", "G", "B", "A"]);
            ImageChannelDesc rgbDesc = image.GetChannelDesc(["R", "G", "B"]);
            if (rgbaDesc)
            {
                // Is alpha all ones? Fast Span-based check with early exit.
                bool allOne = true;
                int alphaCh = rgbaDesc.offset[3];
                int nc = image.NChannels();
                int nPixels = image.Resolution().x * image.Resolution().y;
                switch (image.Format())
                {
                    case PixelFormat.U256:
                    {
                        ref byte p8Ref = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                        for (int p = 0, idx = alphaCh; p < nPixels; ++p, idx += nc)
                        {
                            if (Unsafe.Add(ref p8Ref, idx) != 255)
                            {
                                allOne = false;
                                break;
                            }
                        }
                        break;
                    }
                    case PixelFormat.Half:
                    {
                        ref Half p16Ref = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                        for (int p = 0, idx = alphaCh; p < nPixels; ++p, idx += nc)
                        {
                            if ((float)Unsafe.Add(ref p16Ref, idx) != 1f)
                            {
                                allOne = false;
                                break;
                            }
                        }
                        break;
                    }
                    case PixelFormat.Float:
                    {
                        ref float p32Ref = ref MemoryMarshal.GetArrayDataReference(image.P32Array);
                        for (int p = 0, idx = alphaCh; p < nPixels; ++p, idx += nc)
                        {
                            if (Unsafe.Add(ref p32Ref, idx) != 1f)
                            {
                                allOne = false;
                                break;
                            }
                        }
                        break;
                    }
                    default:
                        for (int y = 0; y < image.Resolution().y && allOne; ++y)
                            for (int x = 0; x < image.Resolution().x; ++x)
                                if (image.GetChannel(new Point2i(x, y), alphaCh) != 1)
                                {
                                    allOne = false;
                                    break;
                                }
                        break;
                }
                if (allOne)
                    image = image.SelectChannels(rgbDesc);
                else if (!rgbaDesc.IsIdentity() || nc != 4)
                    image = image.SelectChannels(rgbaDesc);
            }
            else
            {
                if (rgbDesc)
                {
                    if (!rgbDesc.IsIdentity() || image.NChannels() != 3)
                        image = image.SelectChannels(rgbDesc);
                }
                else
                    ErrorExit($"{filename}: image doesn't have R, G, and B channels");
            }
        }

        RGBColorSpace colorSpace = imageAndMetadata.metadata.GetColorSpace();
        return new MIPMap(image, colorSpace, wrapMode, options, takeOwnership: true);
    }

    // MIPMap Public Methods
    // T must be Float or RGB.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public T Filter<T>(Point2f st, Vector2f dst0, Vector2f dst1) where T : struct
    {
        if (typeof(T) == typeof(Float))
        {
            Float r = Filter<Float, FloatTexels>(st, dst0, dst1);
            return Unsafe.As<Float, T>(ref r);
        }
        if (typeof(T) == typeof(RGB))
        {
            RGB r = Filter<RGB, RGBTexels>(st, dst0, dst1);
            return Unsafe.As<RGB, T>(ref r);
        }
        throw new NotSupportedException($"MIPMap.Filter<{typeof(T).Name}>() is not supported");
    }

    public override string ToString() =>
        $"[ MIPMap pyramid: [ {string.Join(", ", (IEnumerable<Image>)pyramid)} ] colorSpace: {colorSpace} wrapMode: {Util.ToString(wrapMode)} options: {options} ]";

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Point2i LevelResolution(int level)
    {
        CHECK(level >= 0 && level < pyramid.Length);
        return pyramid[level].Resolution();
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public int Levels() => pyramid.Length;
    public RGBColorSpace GetRGBColorSpace() => colorSpace;
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Image GetLevel(int level) => pyramid[level];

    // The operations Filter() needs on T: texel lookups and arithmetic.
    private interface ITexels<T>
    {
        static abstract T Texel(MIPMap m, int level, Point2i st);
        static abstract T Bilerp(MIPMap m, int level, Point2f st);
        static abstract T EWA(MIPMap m, int level, Point2f st, Vector2f dst0, Vector2f dst1);
        static abstract T Lerp(Float t, T a, T b);
    }

    private readonly struct FloatTexels : ITexels<Float>
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float Texel(MIPMap m, int level, Point2i st)
        {
            DCHECK(level >= 0 && level < m.pyramid.Length);
            return m.pyramid[level].GetChannel(st, 0, m.wrapMode);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float Bilerp(MIPMap m, int level, Point2f st)
        {
            CHECK(level >= 0 && level < m.pyramid.Length);
            Image image = m.pyramid[level];
            switch (image.NChannels())
            {
                case 1:
                    return image.BilerpChannel(st, 0, m.wrapMode);
                case 3:
                    return image.BilerpRGB(st, m.wrapMode).Average();
                case 4:
                    // Return alpha
                    return image.BilerpChannel(st, 3, m.wrapMode);
                default:
                    LOG_FATAL($"Unexpected number of image channels: {image.NChannels()}");
                    return 0;
            }
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float EWA(MIPMap m, int level, Point2f st, Vector2f dst0, Vector2f dst1) =>
            m.EWAFloat(level, st, dst0, dst1);

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float Lerp(Float t, Float a, Float b) => Util.Lerp(t, a, b);
    }

    private readonly struct RGBTexels : ITexels<RGB>
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static RGB Texel(MIPMap m, int level, Point2i st)
        {
            DCHECK(level >= 0 && level < m.pyramid.Length);
            Image image = m.pyramid[level];
            if (image.NChannels() is 3 or 4)
                return image.GetRGB(st, m.wrapMode);
            else
            {
                CHECK_EQ(1, image.NChannels());
                Float v = image.GetChannel(st, 0, m.wrapMode);
                return new RGB(v, v, v);
            }
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static RGB Bilerp(MIPMap m, int level, Point2f st)
        {
            DCHECK(level >= 0 && level < m.pyramid.Length);
            Image image = m.pyramid[level];
            if (image.NChannels() is 3 or 4)
                return image.BilerpRGB(st, m.wrapMode);
            else
            {
                DCHECK_EQ(1, image.NChannels());
                Float v = image.BilerpChannel(st, 0, m.wrapMode);
                return new RGB(v, v, v);
            }
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static RGB EWA(MIPMap m, int level, Point2f st, Vector2f dst0, Vector2f dst1) =>
            m.EWARGB(level, st, dst0, dst1);

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static RGB Lerp(Float t, RGB a, RGB b) => Util.Lerp(t, a, b);
    }

    private T Filter<T, O>(Point2f st, Vector2f dst0, Vector2f dst1) where O : struct, ITexels<T>
    {
        if (options.filter != FilterFunction.EWA)
        {
            // Handle non-EWA MIP Map filter
            Float width = 2 * Max(Max(FMath.Abs(dst0.x), FMath.Abs(dst0.y)),
                                  Max(FMath.Abs(dst1.x), FMath.Abs(dst1.y)));
            // Compute MIP Map level for _width_ and handle very wide filter
            int nLevels = pyramid.Length;
            Float level = nLevels - 1 + Log2(Max<Float>(width, (Float)1e-8));
            if (level >= nLevels - 1)
                return O.Texel(this, nLevels - 1, new Point2i(0, 0));
            int iLevel = Math.Max(0, (int)FMath.Floor(level));

            if (options.filter == FilterFunction.Point)
            {
                // Return point-sampled value at selected MIP level
                Point2i resolution = pyramid[iLevel].Resolution();
                Point2i sti = new((int)FMath.Round(st.x * resolution.x - (Float)0.5, MidpointRounding.AwayFromZero),
                                  (int)FMath.Round(st.y * resolution.y - (Float)0.5, MidpointRounding.AwayFromZero));
                return O.Texel(this, iLevel, sti);
            }
            else if (options.filter == FilterFunction.Bilinear)
            {
                // Return bilinear-filtered value at selected MIP level
                return O.Bilerp(this, iLevel, st);
            }
            else
            {
                // Return trilinear-filtered value at selected MIP level
                DCHECK(options.filter == FilterFunction.Trilinear);
                if (iLevel == 0)
                    return O.Bilerp(this, 0, st);
                else
                {
                    DCHECK_LE(level - iLevel, 1);
                    return O.Lerp(level - iLevel, O.Bilerp(this, iLevel, st),
                                  O.Bilerp(this, iLevel + 1, st));
                }
            }
        }
        // Compute EWA ellipse axes
        Float len20 = dst0.x * dst0.x + dst0.y * dst0.y;
        Float len21 = dst1.x * dst1.x + dst1.y * dst1.y;
        if (len20 < len21)
        {
            (dst0, dst1) = (dst1, dst0);
            (len20, len21) = (len21, len20);
        }
        Float longerVecLength = FMath.Sqrt(len20), shorterVecLength = FMath.Sqrt(len21);

        // Clamp ellipse vector ratio if too large
        if (shorterVecLength * options.maxAnisotropy < longerVecLength && shorterVecLength > 0)
        {
            Float scale = longerVecLength / (shorterVecLength * options.maxAnisotropy);
            dst1 *= scale;
            shorterVecLength *= scale;
        }
        if (shorterVecLength == 0)
            return O.Bilerp(this, 0, st);

        // Choose level of detail for EWA lookup and perform EWA filtering
        Float lod = Max<Float>(0, pyramid.Length - 1 + Log2(shorterVecLength));
        int ilod = (int)FMath.Floor(lod);
        if (ilod >= pyramid.Length)
            return O.Texel(this, pyramid.Length - 1, new Point2i(0, 0));
        Float frac = lod - ilod;
        if (frac == 0)
            return O.EWA(this, ilod, st, dst0, dst1);
        return O.Lerp(frac, O.EWA(this, ilod, st, dst0, dst1), O.EWA(this, ilod + 1, st, dst0, dst1));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void ComputeRowSpan(Float stx, Float btt, Float tt2, Float fourA, Float det, Float halfInvA,
                                       int s0, int s1, out int rowS0, out int rowS1)
    {
        Float disc = fourA - det * tt2;
        Float halfWidth = disc > 0 ? FMath.Sqrt(disc) * halfInvA : 0;
        Float sCenter = stx - btt * halfInvA;
        rowS0 = Math.Max(s0, (int)FMath.Floor(sCenter - halfWidth) - 1);
        rowS1 = Math.Min(s1, (int)FMath.Ceiling(sCenter + halfWidth) + 1);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private RGB EWARGB(int level, Point2f st, Vector2f dst0, Vector2f dst1)
    {
        if (level >= pyramid.Length)
            return RGBTexels.Texel(this, pyramid.Length - 1, new Point2i(0, 0));

        Image image = pyramid[level];
        int nc = image.NChannels();
        if (nc == 1)
        {
            Float v = EWAFloat(level, st, dst0, dst1);
            return new RGB(v, v, v);
        }
        DCHECK(nc is 3 or 4);

        // Convert EWA coordinates to appropriate scale for level
        Point2i levelRes = image.Resolution();
        int rx = levelRes.x, ry = levelRes.y;
        Float stx = st.x * rx - (Float)0.5;
        Float sty = st.y * ry - (Float)0.5;
        Float d0x = dst0.x * rx, d0y = dst0.y * ry;
        Float d1x = dst1.x * rx, d1y = dst1.y * ry;

        // Find ellipse coefficients that bound EWA filter region
        Float A = d0y * d0y + d1y * d1y + 1;
        Float B = -2 * (d0x * d0y + d1x * d1y);
        Float C = d0x * d0x + d1x * d1x + 1;
        Float invF = 1 / (A * C - B * B * (Float)0.25);
        A *= invF;
        B *= invF;
        C *= invF;

        // Compute the ellipse's $(s,t)$ bounding box in texture space
        Float det = -B * B + 4 * A * C;
        Float invDet = 1 / det;
        Float uSqrt = SafeSqrt(det * C), vSqrt = SafeSqrt(A * det);
        int s0 = (int)FMath.Ceiling(stx - 2 * invDet * uSqrt);
        int s1 = (int)FMath.Floor(stx + 2 * invDet * uSqrt);
        int t0 = (int)FMath.Ceiling(sty - 2 * invDet * vSqrt);
        int t1 = (int)FMath.Floor(sty + 2 * invDet * vSqrt);
        Float fourA = 4 * A;
        Float halfInvA = (Float)0.5 / A;
        bool tightenRow = (s1 - s0) > 4;

        ref Float wLut = ref MemoryMarshal.GetArrayDataReference(MIPFilterLUT);
        PixelFormat fmt = image.Format();

#if !PBRT_FLOAT_AS_DOUBLE
        // Vector128<float> EWA: 4-pixel-at-a-time ellipse evaluation + (R, G, B, W) FMA accumulation
        Vector128<float> vA = Vector128.Create(A);
        Vector128<float> vOne = Vector128.Create(1f);
        Vector128<float> vLutScale = Vector128.Create((float)MIPFilterLUTSize);
        Vector128<float> vRamp0123 = Vector128.Create(0f, 1f, 2f, 3f);
        Vector128<float> vStep4 = Vector128.Create(4f);
        Vector128<int> vZeroI = Vector128<int>.Zero;
        Vector128<int> vMaxIdx = Vector128.Create(MIPFilterLUTSize - 1);
        Vector128<float> acc = Vector128<float>.Zero;

        if (wrapMode == WrapMode.Repeat && image.IsPow2)
        {
            int maskX = rx - 1, maskY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int idx = rowBase + ((@is + lane) & maskX) * nc;
                            Vector128<float> tex = Vector128.Create(
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 1)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 2)),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            Vector128<float> tex = Vector128.Create(
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 1)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 2)),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                }
                float invW = 1f / acc.GetElement(3);
                return new RGB(acc.GetElement(0) * invW, acc.GetElement(1) * invW, acc.GetElement(2) * invW);
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int idx = rowBase + ((@is + lane) & maskX) * nc;
                            Vector128<float> tex = Vector128.Create(
                                (float)Unsafe.Add(ref p16, idx),
                                (float)Unsafe.Add(ref p16, idx + 1),
                                (float)Unsafe.Add(ref p16, idx + 2),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            Vector128<float> tex = Vector128.Create(
                                (float)Unsafe.Add(ref p16, idx),
                                (float)Unsafe.Add(ref p16, idx + 1),
                                (float)Unsafe.Add(ref p16, idx + 2),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                }
                float invW = 1f / acc.GetElement(3);
                return new RGB(acc.GetElement(0) * invW, acc.GetElement(1) * invW, acc.GetElement(2) * invW);
            }
            if (fmt == PixelFormat.Float)
            {
                float[] p32Arr = image.P32Array;
                int safeLimit = p32Arr.Length - 3;
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(p32Arr);
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int idx = rowBase + ((@is + lane) & maskX) * nc;
                            Vector128<float> tex = idx < safeLimit
                                ? (Sse41.IsSupported
                                    ? Sse41.Blend(Vector128.LoadUnsafe(ref p32, (nuint)idx), vOne, 0b1000)
                                    : Vector128.LoadUnsafe(ref p32, (nuint)idx).WithElement(3, 1f))
                                : Vector128.Create(Unsafe.Add(ref p32, idx), Unsafe.Add(ref p32, idx + 1),
                                                   Unsafe.Add(ref p32, idx + 2), 1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            Vector128<float> tex = idx < safeLimit
                                ? (Sse41.IsSupported
                                    ? Sse41.Blend(Vector128.LoadUnsafe(ref p32, (nuint)idx), vOne, 0b1000)
                                    : Vector128.LoadUnsafe(ref p32, (nuint)idx).WithElement(3, 1f))
                                : Vector128.Create(Unsafe.Add(ref p32, idx), Unsafe.Add(ref p32, idx + 1),
                                                   Unsafe.Add(ref p32, idx + 2), 1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                }
                float invW = 1f / acc.GetElement(3);
                return new RGB(acc.GetElement(0) * invW, acc.GetElement(1) * invW, acc.GetElement(2) * invW);
            }
        }
        else if (wrapMode == WrapMode.Clamp)
        {
            int maxX = rx - 1, maxY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int sx = @is + lane;
                            int px = sx < 0 ? 0 : (sx > maxX ? maxX : sx);
                            int idx = rowBase + px * nc;
                            Vector128<float> tex = Vector128.Create(
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 1)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 2)),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            Vector128<float> tex = Vector128.Create(
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 1)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 2)),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                }
                float invW = 1f / acc.GetElement(3);
                return new RGB(acc.GetElement(0) * invW, acc.GetElement(1) * invW, acc.GetElement(2) * invW);
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int sx = @is + lane;
                            int px = sx < 0 ? 0 : (sx > maxX ? maxX : sx);
                            int idx = rowBase + px * nc;
                            Vector128<float> tex = Vector128.Create(
                                (float)Unsafe.Add(ref p16, idx),
                                (float)Unsafe.Add(ref p16, idx + 1),
                                (float)Unsafe.Add(ref p16, idx + 2),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            Vector128<float> tex = Vector128.Create(
                                (float)Unsafe.Add(ref p16, idx),
                                (float)Unsafe.Add(ref p16, idx + 1),
                                (float)Unsafe.Add(ref p16, idx + 2),
                                1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                }
                float invW = 1f / acc.GetElement(3);
                return new RGB(acc.GetElement(0) * invW, acc.GetElement(1) * invW, acc.GetElement(2) * invW);
            }
            if (fmt == PixelFormat.Float)
            {
                float[] p32Arr = image.P32Array;
                int safeLimit = p32Arr.Length - 3;
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(p32Arr);
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int sx = @is + lane;
                            int px = sx < 0 ? 0 : (sx > maxX ? maxX : sx);
                            int idx = rowBase + px * nc;
                            Vector128<float> tex = idx < safeLimit
                                ? (Sse41.IsSupported
                                    ? Sse41.Blend(Vector128.LoadUnsafe(ref p32, (nuint)idx), vOne, 0b1000)
                                    : Vector128.LoadUnsafe(ref p32, (nuint)idx).WithElement(3, 1f))
                                : Vector128.Create(Unsafe.Add(ref p32, idx), Unsafe.Add(ref p32, idx + 1),
                                                   Unsafe.Add(ref p32, idx + 2), 1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            Vector128<float> tex = idx < safeLimit
                                ? (Sse41.IsSupported
                                    ? Sse41.Blend(Vector128.LoadUnsafe(ref p32, (nuint)idx), vOne, 0b1000)
                                    : Vector128.LoadUnsafe(ref p32, (nuint)idx).WithElement(3, 1f))
                                : Vector128.Create(Unsafe.Add(ref p32, idx), Unsafe.Add(ref p32, idx + 1),
                                                   Unsafe.Add(ref p32, idx + 2), 1f);
                            acc = SimdFma(Vector128.Create(weight), tex, acc);
                        }
                    }
                }
                float invW = 1f / acc.GetElement(3);
                return new RGB(acc.GetElement(0) * invW, acc.GetElement(1) * invW, acc.GetElement(2) * invW);
            }
        }
#else
        Float sumR = 0, sumG = 0, sumB = 0, sumWts = 0;

        // Fast hoisted paths for Repeat (power-of-2 bitmask) and Clamp
        if (wrapMode == WrapMode.Repeat && image.IsPow2)
        {
            int maskX = rx - 1, maskY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref Float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sumR += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                            sumG += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 1));
                            sumB += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 2));
                            sumWts += weight;
                        }
                    }
                }
                return new RGB(sumR / sumWts, sumG / sumWts, sumB / sumWts);
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sumR += weight * (Float)Unsafe.Add(ref p16, idx);
                            sumG += weight * (Float)Unsafe.Add(ref p16, idx + 1);
                            sumB += weight * (Float)Unsafe.Add(ref p16, idx + 2);
                            sumWts += weight;
                        }
                    }
                }
                return new RGB(sumR / sumWts, sumG / sumWts, sumB / sumWts);
            }
            if (fmt == PixelFormat.Float)
            {
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(image.P32Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sumR += weight * Unsafe.Add(ref p32, idx);
                            sumG += weight * Unsafe.Add(ref p32, idx + 1);
                            sumB += weight * Unsafe.Add(ref p32, idx + 2);
                            sumWts += weight;
                        }
                    }
                }
                return new RGB(sumR / sumWts, sumG / sumWts, sumB / sumWts);
            }
        }
        else if (wrapMode == WrapMode.Clamp)
        {
            int maxX = rx - 1, maxY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref Float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sumR += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                            sumG += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 1));
                            sumB += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx + 2));
                            sumWts += weight;
                        }
                    }
                }
                return new RGB(sumR / sumWts, sumG / sumWts, sumB / sumWts);
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sumR += weight * (Float)Unsafe.Add(ref p16, idx);
                            sumG += weight * (Float)Unsafe.Add(ref p16, idx + 1);
                            sumB += weight * (Float)Unsafe.Add(ref p16, idx + 2);
                            sumWts += weight;
                        }
                    }
                }
                return new RGB(sumR / sumWts, sumG / sumWts, sumB / sumWts);
            }
            if (fmt == PixelFormat.Float)
            {
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(image.P32Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sumR += weight * Unsafe.Add(ref p32, idx);
                            sumG += weight * Unsafe.Add(ref p32, idx + 1);
                            sumB += weight * Unsafe.Add(ref p32, idx + 2);
                            sumWts += weight;
                        }
                    }
                }
                return new RGB(sumR / sumWts, sumG / sumWts, sumB / sumWts);
            }
        }
#endif

        // General fallback (Black, OctahedralSphere, non-pow2, or custom U256 encoding)
#if !PBRT_FLOAT_AS_DOUBLE
        Float sumR = 0, sumG = 0, sumB = 0, sumWts = 0;
#endif
        for (int it = t0; it <= t1; ++it)
        {
            Float tt = it - sty;
            Float tt2 = tt * tt;
            Float ctt2 = C * tt2;
            Float btt = B * tt;
            int rowS0 = s0, rowS1 = s1;
            if (tightenRow)
                ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
            for (int @is = rowS0; @is <= rowS1; ++@is)
            {
                Float ss = @is - stx;
                Float r2 = A * (ss * ss) + btt * ss + ctt2;
                if (r2 < 1)
                {
                    int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                    Float weight = Unsafe.Add(ref wLut, index);
                    RGB v = image.GetRGB(new Point2i(@is, it), wrapMode);
                    sumR += weight * v.r;
                    sumG += weight * v.g;
                    sumB += weight * v.b;
                    sumWts += weight;
                }
            }
        }
        return new RGB(sumR / sumWts, sumG / sumWts, sumB / sumWts);
    }

    [SkipLocalsInit, MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private Float EWAFloat(int level, Point2f st, Vector2f dst0, Vector2f dst1)
    {
        if (level >= pyramid.Length)
            return FloatTexels.Texel(this, pyramid.Length - 1, new Point2i(0, 0));

        Image image = pyramid[level];
        Point2i levelRes = image.Resolution();
        int rx = levelRes.x, ry = levelRes.y;
        Float stx = st.x * rx - (Float)0.5;
        Float sty = st.y * ry - (Float)0.5;
        Float d0x = dst0.x * rx, d0y = dst0.y * ry;
        Float d1x = dst1.x * rx, d1y = dst1.y * ry;

        // Find ellipse coefficients that bound EWA filter region
        Float A = d0y * d0y + d1y * d1y + 1;
        Float B = -2 * (d0x * d0y + d1x * d1y);
        Float C = d0x * d0x + d1x * d1x + 1;
        Float invF = 1 / (A * C - B * B * (Float)0.25);
        A *= invF;
        B *= invF;
        C *= invF;

        // Compute the ellipse's $(s,t)$ bounding box in texture space
        Float det = -B * B + 4 * A * C;
        Float invDet = 1 / det;
        Float uSqrt = SafeSqrt(det * C), vSqrt = SafeSqrt(A * det);
        int s0 = (int)FMath.Ceiling(stx - 2 * invDet * uSqrt);
        int s1 = (int)FMath.Floor(stx + 2 * invDet * uSqrt);
        int t0 = (int)FMath.Ceiling(sty - 2 * invDet * vSqrt);
        int t1 = (int)FMath.Floor(sty + 2 * invDet * vSqrt);
        Float fourA = 4 * A;
        Float halfInvA = (Float)0.5 / A;
        bool tightenRow = (s1 - s0) > 4;

        ref Float wLut = ref MemoryMarshal.GetArrayDataReference(MIPFilterLUT);
        Float sum = 0, sumWts = 0;
        int nc = image.NChannels();
        PixelFormat fmt = image.Format();

#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> vA = Vector128.Create(A);
        Vector128<float> vOne = Vector128.Create(1f);
        Vector128<float> vLutScale = Vector128.Create((float)MIPFilterLUTSize);
        Vector128<float> vRamp0123 = Vector128.Create(0f, 1f, 2f, 3f);
        Vector128<float> vStep4 = Vector128.Create(4f);
        Vector128<int> vZeroI = Vector128<int>.Zero;
        Vector128<int> vMaxIdx = Vector128.Create(MIPFilterLUTSize - 1);

        if (wrapMode == WrapMode.Repeat && image.IsPow2)
        {
            int maskX = rx - 1, maskY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                Vector128<float> sumVec = Vector128<float>.Zero, wtsVec = Vector128<float>.Zero;
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        if (mask == 0xFu)
                        {
                            Vector128<float> wVec = Vector128.Create(
                                Unsafe.Add(ref wLut, idxVec.GetElement(0)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(1)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(2)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(3)));
                            Vector128<float> tVec = Vector128.Create(
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, rowBase + (@is & maskX) * nc)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, rowBase + ((@is + 1) & maskX) * nc)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, rowBase + ((@is + 2) & maskX) * nc)),
                                Unsafe.Add(ref cLut, Unsafe.Add(ref p8, rowBase + ((@is + 3) & maskX) * nc)));
                            sumVec = SimdFma(wVec, tVec, sumVec);
                            wtsVec += wVec;
                        }
                        else
                        {
                            while (mask != 0)
                            {
                                int lane = BitOperations.TrailingZeroCount(mask);
                                mask &= mask - 1;
                                float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                                int idx = rowBase + ((@is + lane) & maskX) * nc;
                                sum += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                                sumWts += weight;
                            }
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sum += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                            sumWts += weight;
                        }
                    }
                }
                return (sum + Vector128.Sum(sumVec)) / (sumWts + Vector128.Sum(wtsVec));
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                Vector128<float> sumVec = Vector128<float>.Zero, wtsVec = Vector128<float>.Zero;
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        if (mask == 0xFu)
                        {
                            Vector128<float> wVec = Vector128.Create(
                                Unsafe.Add(ref wLut, idxVec.GetElement(0)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(1)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(2)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(3)));
                            Vector128<float> tVec = Vector128.Create(
                                (float)Unsafe.Add(ref p16, rowBase + (@is & maskX) * nc),
                                (float)Unsafe.Add(ref p16, rowBase + ((@is + 1) & maskX) * nc),
                                (float)Unsafe.Add(ref p16, rowBase + ((@is + 2) & maskX) * nc),
                                (float)Unsafe.Add(ref p16, rowBase + ((@is + 3) & maskX) * nc));
                            sumVec = SimdFma(wVec, tVec, sumVec);
                            wtsVec += wVec;
                        }
                        else
                        {
                            while (mask != 0)
                            {
                                int lane = BitOperations.TrailingZeroCount(mask);
                                mask &= mask - 1;
                                float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                                int idx = rowBase + ((@is + lane) & maskX) * nc;
                                sum += weight * (float)Unsafe.Add(ref p16, idx);
                                sumWts += weight;
                            }
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sum += weight * (float)Unsafe.Add(ref p16, idx);
                            sumWts += weight;
                        }
                    }
                }
                return (sum + Vector128.Sum(sumVec)) / (sumWts + Vector128.Sum(wtsVec));
            }
            if (fmt == PixelFormat.Float)
            {
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(image.P32Array);
                Vector128<float> sumVec = Vector128<float>.Zero, wtsVec = Vector128<float>.Zero;
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        if (mask == 0xFu)
                        {
                            Vector128<float> wVec = Vector128.Create(
                                Unsafe.Add(ref wLut, idxVec.GetElement(0)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(1)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(2)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(3)));
                            int x0 = @is & maskX;
                            Vector128<float> tVec = (nc == 1 && x0 + 3 <= maskX)
                                ? Vector128.LoadUnsafe(ref p32, (nuint)(rowBase + x0))
                                : Vector128.Create(
                                    Unsafe.Add(ref p32, rowBase + x0 * nc),
                                    Unsafe.Add(ref p32, rowBase + ((@is + 1) & maskX) * nc),
                                    Unsafe.Add(ref p32, rowBase + ((@is + 2) & maskX) * nc),
                                    Unsafe.Add(ref p32, rowBase + ((@is + 3) & maskX) * nc));
                            sumVec = SimdFma(wVec, tVec, sumVec);
                            wtsVec += wVec;
                        }
                        else
                        {
                            while (mask != 0)
                            {
                                int lane = BitOperations.TrailingZeroCount(mask);
                                mask &= mask - 1;
                                float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                                int idx = rowBase + ((@is + lane) & maskX) * nc;
                                sum += weight * Unsafe.Add(ref p32, idx);
                                sumWts += weight;
                            }
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sum += weight * Unsafe.Add(ref p32, idx);
                            sumWts += weight;
                        }
                    }
                }
                return (sum + Vector128.Sum(sumVec)) / (sumWts + Vector128.Sum(wtsVec));
            }
        }
        else if (wrapMode == WrapMode.Clamp)
        {
            int maxX = rx - 1, maxY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                Vector128<float> sumVec = Vector128<float>.Zero, wtsVec = Vector128<float>.Zero;
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int sx = @is + lane;
                            int px = sx < 0 ? 0 : (sx > maxX ? maxX : sx);
                            int idx = rowBase + px * nc;
                            sum += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                            sumWts += weight;
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sum += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                            sumWts += weight;
                        }
                    }
                }
                return (sum + Vector128.Sum(sumVec)) / (sumWts + Vector128.Sum(wtsVec));
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        while (mask != 0)
                        {
                            int lane = BitOperations.TrailingZeroCount(mask);
                            mask &= mask - 1;
                            float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                            int sx = @is + lane;
                            int px = sx < 0 ? 0 : (sx > maxX ? maxX : sx);
                            int idx = rowBase + px * nc;
                            sum += weight * (float)Unsafe.Add(ref p16, idx);
                            sumWts += weight;
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sum += weight * (float)Unsafe.Add(ref p16, idx);
                            sumWts += weight;
                        }
                    }
                }
                return sum / sumWts;
            }
            if (fmt == PixelFormat.Float)
            {
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(image.P32Array);
                Vector128<float> sumVec = Vector128<float>.Zero, wtsVec = Vector128<float>.Zero;
                for (int it = t0; it <= t1; ++it)
                {
                    float tt = it - sty;
                    float tt2 = tt * tt;
                    float ctt2 = C * tt2;
                    float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    Vector128<float> vBtt = Vector128.Create(btt);
                    Vector128<float> vCtt2 = Vector128.Create(ctt2);
                    int @is = rowS0;
                    Vector128<float> ssVec = Vector128.Create(@is - stx) + vRamp0123;
                    for (; @is + 3 <= rowS1; @is += 4, ssVec += vStep4)
                    {
                        Vector128<float> r2Vec = SimdFma(SimdFma(vA, ssVec, vBtt), ssVec, vCtt2);
                        uint mask = Vector128.ExtractMostSignificantBits(Vector128.LessThan(r2Vec, vOne));
                        if (mask == 0)
                            continue;
                        Vector128<float> scaled = r2Vec * vLutScale;
                        Vector128<int> idxVec = Vector128.Max(vZeroI, Vector128.Min(vMaxIdx,
                            Sse2.IsSupported ? Sse2.ConvertToVector128Int32WithTruncation(scaled)
                                             : Vector128.ConvertToInt32(scaled)));
                        if (mask == 0xFu && nc == 1 && @is >= 0 && @is + 3 <= maxX)
                        {
                            Vector128<float> wVec = Vector128.Create(
                                Unsafe.Add(ref wLut, idxVec.GetElement(0)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(1)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(2)),
                                Unsafe.Add(ref wLut, idxVec.GetElement(3)));
                            Vector128<float> tVec = Vector128.LoadUnsafe(ref p32, (nuint)(rowBase + @is));
                            sumVec = SimdFma(wVec, tVec, sumVec);
                            wtsVec += wVec;
                        }
                        else
                        {
                            while (mask != 0)
                            {
                                int lane = BitOperations.TrailingZeroCount(mask);
                                mask &= mask - 1;
                                float weight = Unsafe.Add(ref wLut, idxVec.GetElement(lane));
                                int sx = @is + lane;
                                int px = sx < 0 ? 0 : (sx > maxX ? maxX : sx);
                                int idx = rowBase + px * nc;
                                sum += weight * Unsafe.Add(ref p32, idx);
                                sumWts += weight;
                            }
                        }
                    }
                    for (; @is <= rowS1; ++@is)
                    {
                        float ss = @is - stx;
                        float r2 = FMA(FMA(A, ss, btt), ss, ctt2);
                        if (r2 < 1f)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sum += weight * Unsafe.Add(ref p32, idx);
                            sumWts += weight;
                        }
                    }
                }
                return (sum + Vector128.Sum(sumVec)) / (sumWts + Vector128.Sum(wtsVec));
            }
        }
#else
        if (wrapMode == WrapMode.Repeat && image.IsPow2)
        {
            int maskX = rx - 1, maskY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref Float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sum += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                            sumWts += weight;
                        }
                    }
                }
                return sum / sumWts;
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sum += weight * (Float)Unsafe.Add(ref p16, idx);
                            sumWts += weight;
                        }
                    }
                }
                return sum / sumWts;
            }
            if (fmt == PixelFormat.Float)
            {
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(image.P32Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int rowBase = (it & maskY) * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int idx = rowBase + (@is & maskX) * nc;
                            sum += weight * Unsafe.Add(ref p32, idx);
                            sumWts += weight;
                        }
                    }
                }
                return sum / sumWts;
            }
        }
        else if (wrapMode == WrapMode.Clamp)
        {
            int maxX = rx - 1, maxY = ry - 1;
            int rowStride = rx * nc;
            if (fmt == PixelFormat.U256 && image.U256Lut != null && image.AlphaChannel != 0)
            {
                ref byte p8 = ref MemoryMarshal.GetArrayDataReference(image.P8Array);
                ref Float cLut = ref MemoryMarshal.GetArrayDataReference(image.U256Lut);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sum += weight * Unsafe.Add(ref cLut, Unsafe.Add(ref p8, idx));
                            sumWts += weight;
                        }
                    }
                }
                return sum / sumWts;
            }
            if (fmt == PixelFormat.Half)
            {
                ref Half p16 = ref MemoryMarshal.GetArrayDataReference(image.P16Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sum += weight * (Float)Unsafe.Add(ref p16, idx);
                            sumWts += weight;
                        }
                    }
                }
                return sum / sumWts;
            }
            if (fmt == PixelFormat.Float)
            {
                ref float p32 = ref MemoryMarshal.GetArrayDataReference(image.P32Array);
                for (int it = t0; it <= t1; ++it)
                {
                    Float tt = it - sty;
                    Float tt2 = tt * tt;
                    Float ctt2 = C * tt2;
                    Float btt = B * tt;
                    int rowS0 = s0, rowS1 = s1;
                    if (tightenRow)
                        ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
                    int py = it < 0 ? 0 : (it > maxY ? maxY : it);
                    int rowBase = py * rowStride;
                    for (int @is = rowS0; @is <= rowS1; ++@is)
                    {
                        Float ss = @is - stx;
                        Float r2 = A * (ss * ss) + btt * ss + ctt2;
                        if (r2 < 1)
                        {
                            int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                            Float weight = Unsafe.Add(ref wLut, index);
                            int px = @is < 0 ? 0 : (@is > maxX ? maxX : @is);
                            int idx = rowBase + px * nc;
                            sum += weight * Unsafe.Add(ref p32, idx);
                            sumWts += weight;
                        }
                    }
                }
                return sum / sumWts;
            }
        }
#endif

        // General fallback (Black, OctahedralSphere, non-pow2, or custom U256 encoding)
        for (int it = t0; it <= t1; ++it)
        {
            Float tt = it - sty;
            Float tt2 = tt * tt;
            Float ctt2 = C * tt2;
            Float btt = B * tt;
            int rowS0 = s0, rowS1 = s1;
            if (tightenRow)
                ComputeRowSpan(stx, btt, tt2, fourA, det, halfInvA, s0, s1, out rowS0, out rowS1);
            for (int @is = rowS0; @is <= rowS1; ++@is)
            {
                Float ss = @is - stx;
                Float r2 = A * (ss * ss) + btt * ss + ctt2;
                if (r2 < 1)
                {
                    int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                    Float weight = Unsafe.Add(ref wLut, index);
                    sum += weight * image.GetChannel(new Point2i(@is, it), 0, wrapMode);
                    sumWts += weight;
                }
            }
        }
        return sum / sumWts;
    }

    /*
            for (int i = 0; i < WeightLUTSize; ++i) {
                Float alpha = 2;
                Float r2 = Float(i) / Float(WeightLUTSize - 1);
                weightLut[i] = std::exp(-alpha * r2) - std::exp(-alpha);
            }
    */
    // MIPMap EWA Lookup Table Definition
    private const int MIPFilterLUTSize = 128;
    private static readonly Float[] MIPFilterLUT =
    [
        // MIPMap EWA Lookup Table Values
        0.864664733f, 0.849040031f, 0.83365953f, 0.818519294f, 0.80361563f, 0.788944781f,
        0.774503231f, 0.760287285f, 0.746293485f, 0.732518315f, 0.718958378f, 0.705610275f,
        0.692470789f, 0.679536581f, 0.666804492f, 0.654271305f, 0.641933978f, 0.629789352f,
        0.617834508f, 0.606066525f, 0.594482362f, 0.583079159f, 0.571854174f, 0.560804546f,
        0.549927592f, 0.539220572f, 0.528680861f, 0.518305838f, 0.50809288f, 0.498039544f,
        0.488143265f, 0.478401601f, 0.468812168f, 0.45937258f, 0.450080454f, 0.440933526f,
        0.431929469f, 0.423066139f, 0.414341331f, 0.405752778f, 0.397298455f, 0.388976216f,
        0.380784035f, 0.372719884f, 0.364781618f, 0.356967449f, 0.34927541f, 0.341703475f,
        0.334249914f, 0.32691282f, 0.319690347f, 0.312580705f, 0.305582166f, 0.298692942f,
        0.291911423f, 0.285235822f, 0.278664529f, 0.272195935f, 0.265828371f, 0.259560347f,
        0.253390193f, 0.247316495f, 0.241337672f, 0.235452279f, 0.229658857f, 0.223955944f,
        0.21834214f, 0.212816045f, 0.207376286f, 0.202021524f, 0.196750447f, 0.191561714f,
        0.186454013f, 0.181426153f, 0.176476851f, 0.171604887f, 0.166809067f, 0.162088141f,
        0.157441005f, 0.152866468f, 0.148363426f, 0.143930718f, 0.139567271f, 0.135272011f,
        0.131043866f, 0.126881793f, 0.122784719f, 0.11875169f, 0.114781633f, 0.11087364f,
        0.107026696f, 0.103239879f, 0.0995122194f, 0.0958427936f, 0.0922307223f, 0.0886750817f,
        0.0851749927f, 0.0817295909f, 0.0783380121f, 0.0749994367f, 0.0717130303f, 0.0684779733f,
        0.0652934611f, 0.0621587038f, 0.0590728968f, 0.0560353249f, 0.0530452281f, 0.0501018465f,
        0.0472044498f, 0.0443523228f, 0.0415447652f, 0.0387810767f, 0.0360605568f, 0.0333825648f,
        0.0307464004f, 0.0281514227f, 0.0255970061f, 0.0230824798f, 0.0206072628f, 0.0181707144f,
        0.0157722086f, 0.013411209f, 0.0110870898f, 0.0087992847f, 0.0065472275f, 0.00433036685f,
        0.0021481365f, 0f,
    ];
}

public static partial class Util
{
    public static FilterFunction? ParseFilter(string f)
    {
        if (f == "ewa" || f == "EWA")
            return FilterFunction.EWA;
        else if (f == "trilinear")
            return FilterFunction.Trilinear;
        else if (f == "bilinear")
            return FilterFunction.Bilinear;
        else if (f == "point")
            return FilterFunction.Point;
        else
            return null;
    }
}
