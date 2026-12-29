// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/mipmap.h and mipmap.cpp
//
// pbrt's Filter<T>() is defined for T = Float and RGB; here the shared code
// is generic over a struct that provides the per-type texel lookups (so the
// JIT specializes it like the C++ templates), and Filter<T>() picks it.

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
        ImageAndMetadata imageAndMetadata = Image.ReadTexture(filename, encoding);
        Image image = imageAndMetadata.image;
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
        static abstract T AddWeighted(T sum, Float weight, T texel);
        static abstract T Divide(T sum, Float weight);
        static abstract T Lerp(Float t, T a, T b);
    }

    private readonly struct FloatTexels : ITexels<Float>
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float Texel(MIPMap m, int level, Point2i st)
        {
            DCHECK(level >= 0 && level < m.pyramid.Length);
            // Use the same scalar channel for point samples, EWA taps and
            // the coarsest level. A retained alpha is always the last channel.
            Image image = m.pyramid[level];
            return image.NChannels() == 3 ? image.GetRGB(st, m.wrapMode).Average()
                                          : image.GetChannel(st, image.NChannels() - 1, m.wrapMode);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float Bilerp(MIPMap m, int level, Point2f st)
        {
            CHECK(level >= 0 && level < m.pyramid.Length);
            Image image = m.pyramid[level];
            // Interpolate each color channel before averaging.
            if (image.NChannels() == 3)
                return image.BilerpRGB(st, m.wrapMode).Average();
            return image.BilerpChannel(st, image.NChannels() - 1, m.wrapMode);
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float AddWeighted(Float sum, Float weight, Float texel) => sum + weight * texel;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static Float Divide(Float sum, Float weight) => sum / weight;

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
                CHECK(image.NChannels() is 1 or 2);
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
                DCHECK(image.NChannels() is 1 or 2);
                Float v = image.BilerpChannel(st, 0, m.wrapMode);
                return new RGB(v, v, v);
            }
        }

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static RGB AddWeighted(RGB sum, Float weight, RGB texel) => sum + weight * texel;

        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        public static RGB Divide(RGB sum, Float weight) => sum / weight;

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
                if (!(level > 0))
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
        return O.Lerp(lod - ilod, EWA<T, O>(ilod, st, dst0, dst1),
                      EWA<T, O>(ilod + 1, st, dst0, dst1));
    }

    private T EWA<T, O>(int level, Point2f st, Vector2f dst0, Vector2f dst1) where O : struct, ITexels<T>
    {
        if (level >= pyramid.Length)
            return O.Texel(this, pyramid.Length - 1, new Point2i(0, 0));

        // Convert EWA coordinates to appropriate scale for level
        Point2i levelRes = pyramid[level].Resolution();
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

        // Match v4's operation order. Reassociating the quadratic can change
        // both membership in the ellipse and the index into the weight LUT.
        T sum = default!;
        Float sumWts = 0;
        for (int it = t0; it <= t1; ++it)
        {
            Float tt = it - sty;
            for (int ix = s0; ix <= s1; ++ix)
            {
                Float ss = ix - stx;
                Float r2 = A * (ss * ss) + B * ss * tt + C * (tt * tt);
                if (r2 < 1)
                {
                    int index = Math.Clamp((int)(r2 * MIPFilterLUTSize), 0, MIPFilterLUTSize - 1);
                    Float weight = MIPFilterLUT[index];
                    sum = O.AddWeighted(sum, weight, O.Texel(this, level, new Point2i(ix, it)));
                    sumWts += weight;
                }
            }
        }
        return O.Divide(sum, sumWts);
    }

    // Tabulate in the renderer precision, including the small weights at the ellipse edge.
    private const int MIPFilterLUTSize = 128;
    private static readonly Float[] MIPFilterLUT = MakeFilterLUT();

    private static Float[] MakeFilterLUT()
    {
        Float[] weights = new Float[MIPFilterLUTSize];
        Float edge = FMath.Exp((Float)(-2));
        for (int i = 0; i < weights.Length; ++i)
        {
            Float r2 = (Float)i / (weights.Length - 1);
            weights[i] = FMath.Exp(-2 * r2) - edge;
        }
        return weights;
    }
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
