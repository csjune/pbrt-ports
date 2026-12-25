// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/image.h and image.cpp (the parts other than file
// I/O, which is in ImageIO.cs).
//
// Image is a class. pbrt copies Image values (e.g. `Image outImage = *this`);
// here that is Clone(). C# default arguments must be constants, so the
// `WrapMode2D wrapMode = WrapMode::Clamp` defaults become overloads.

using System.Buffers;
using System.Buffers.Binary;
using System.Numerics;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;
using System.Text;

namespace Pbrt;

// PixelFormat Definition
// (The enum names are what pbrt's ToString(PixelFormat) returns.)
public enum PixelFormat { U256, Half, Float }

// ResampleWeight Definition
public struct ResampleWeight
{
    public int firstPixel;
    public Array4<Float> weight;
}

// WrapMode Definitions
public enum WrapMode { Black, Clamp, Repeat, OctahedralSphere }

public struct WrapMode2D
{
    public Array2<WrapMode> wrap;

    public WrapMode2D(WrapMode w)
    {
        wrap = new Array2<WrapMode>(w, w);
    }

    public WrapMode2D(WrapMode x, WrapMode y)
    {
        wrap = new Array2<WrapMode>(x, y);
    }

    public static implicit operator WrapMode2D(WrapMode w) => new(w);

    public override readonly string ToString() =>
        $"[ WrapMode2D {Util.ToString(wrap[0])} {Util.ToString(wrap[1])} ]";
}

// ImageMetadata Definition
public sealed class ImageMetadata
{
    // ImageMetadata Public Members
    public float? renderTimeSeconds;
    public SquareMatrix4? cameraFromWorld, NDCFromWorld;
    public Bounds2i? pixelBounds;
    public Point2i? fullResolution;
    public int? samplesPerPixel;
    public float? MSE;
    // pstd::optional<const RGBColorSpace *>: null is both "unset" and nullptr.
    public RGBColorSpace? colorSpace;
    public SortedDictionary<string, string> strings = new(StringComparer.Ordinal);
    public SortedDictionary<string, List<string>> stringVectors = new(StringComparer.Ordinal);

    // ImageMetadata Public Methods
    public RGBColorSpace GetColorSpace() => colorSpace ?? RGBColorSpace.sRGB;

    // pbrt copies ImageMetadata by value.
    public ImageMetadata Clone()
    {
        ImageMetadata m = (ImageMetadata)MemberwiseClone();
        m.strings = new SortedDictionary<string, string>(strings, StringComparer.Ordinal);
        m.stringVectors = new SortedDictionary<string, List<string>>(StringComparer.Ordinal);
        foreach (var (k, v) in stringVectors)
            m.stringVectors[k] = [.. v];
        return m;
    }

    private static string Opt<T>(T? v) where T : struct => v.HasValue ? $"{v.Value}" : "(unset)";

    public override string ToString() =>
        FormattableString.Invariant(
            $"[ ImageMetadata renderTimeSeconds: {Opt(renderTimeSeconds)} cameraFromWorld: {Opt(cameraFromWorld)} NDCFromWorld: {Opt(NDCFromWorld)} pixelBounds: {Opt(pixelBounds)} fullResolution: {Opt(fullResolution)} samplesPerPixel: {Opt(samplesPerPixel)} MSE: {Opt(MSE)} colorSpace: {colorSpace?.ToString() ?? "(unset)"} ]");
}

// ImageChannelDesc Definition
//
// pbrt's operator bool (true if any channels were found) is operator
// true/false, so `if (desc)` and `!desc` work as in C++.
public readonly struct ImageChannelDesc
{
    private readonly int[]? offsets;

    public ImageChannelDesc(int[] offset)
    {
        offsets = offset;
    }

    public ReadOnlySpan<int> offset => offsets;

    public int Size => offsets?.Length ?? 0;

    public static explicit operator bool(ImageChannelDesc d) => d.Size > 0;
    public static bool operator true(ImageChannelDesc d) => d.Size > 0;
    public static bool operator false(ImageChannelDesc d) => d.Size == 0;
    public static bool operator !(ImageChannelDesc d) => d.Size == 0;

    public bool IsIdentity()
    {
        for (int i = 0; i < Size; ++i)
            if (offset[i] != i)
                return false;
        return true;
    }

    public override string ToString() => $"[ ImageChannelDesc offset: [ {string.Join(", ", offsets ?? [])} ] ]";
}

// ImageChannelValues Definition
//
// pbrt's InlinedVector<Float, 4>: up to four values are stored inline, so
// the common 1-4 channel lookups don't allocate.
public struct ImageChannelValues
{
    private Array4<Float> inline;
    private readonly Float[]? heap;
    private readonly int size;

    public ImageChannelValues(int sz, Float v = 0)
    {
        size = sz;
        if (sz > 4)
        {
            heap = new Float[sz];
            Array.Fill(heap, v);
        }
        else
            for (int i = 0; i < sz; ++i)
                inline[i] = v;
    }

    public readonly int Size => size;

    public Float this[int i]
    {
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        readonly get
        {
            DCHECK(i >= 0 && i < size);
            return heap != null ? heap[i] : inline[i];
        }
        [MethodImpl(MethodImplOptions.AggressiveInlining)]
        set
        {
            DCHECK(i >= 0 && i < size);
            if (heap != null)
                heap[i] = value;
            else
                inline[i] = value;
        }
    }

    public static implicit operator Float(in ImageChannelValues v)
    {
        CHECK_EQ(1, v.Size);
        return v[0];
    }

    public static implicit operator Array3<Float>(in ImageChannelValues v)
    {
        CHECK_EQ(3, v.Size);
        return new Array3<Float>(v[0], v[1], v[2]);
    }

    public readonly Float MaxValue()
    {
        Float m = this[0];
        for (int i = 1; i < Size; ++i)
        {
            if (Float.IsNaN(this[i]))
                return this[i];
            m = Max(m, this[i]);
        }
        return m;
    }

    public readonly Float Average()
    {
        Float sum = 0;
        for (int i = 0; i < Size; ++i)
            sum += this[i];
        return sum / Size;
    }

    public override readonly string ToString()
    {
        var s = new StringBuilder("[ ImageChannelValues [ ");
        for (int i = 0; i < Size; ++i)
            s.Append(FormattableString.Invariant($"{this[i]}")).Append(i + 1 < Size ? ", " : " ");
        return s.Append("] ]").ToString();
    }
}

// Image Definition
public sealed partial class Image
{
    // Image Private Members
    private PixelFormat format;
    private Point2i resolution;
    private string[] channelNames;
    private ColorEncoding? encoding = null;
    private Float[]? u256Lut;
    private int alphaChannel = -1;
    private bool isPow2;
    private byte[] p8;
    private Half[] p16;
    private float[] p32;

    private void InitAlphaChannel()
    {
        isPow2 = BitOperations.IsPow2((uint)resolution.x) && BitOperations.IsPow2((uint)resolution.y);
        alphaChannel = -1;
        for (int i = 0; i < channelNames.Length; ++i)
        {
            if (channelNames[i] == "A")
            {
                alphaChannel = i;
                break;
            }
        }
    }

    internal byte[] P8Array => p8;
    internal Half[] P16Array => p16;
    internal float[] P32Array => p32;
    internal Float[]? U256Lut => u256Lut;
    internal int AlphaChannel => alphaChannel;
    internal bool IsPow2 => isPow2;

    // Image Public Methods
    public Image()
    {
        format = PixelFormat.U256;
        resolution = new Point2i(0, 0);
        channelNames = [];
        p8 = [];
        p16 = [];
        p32 = [];
    }

    public Image(byte[] p8c, Point2i resolution, ReadOnlySpan<string> channels, ColorEncoding encoding)
    {
        format = PixelFormat.U256;
        this.resolution = resolution;
        channelNames = channels.ToArray();
        this.encoding = encoding;
        u256Lut = encoding?.LookupTable;
        p8 = p8c;
        p16 = [];
        p32 = [];
        CHECK_EQ(p8.Length, NChannels() * resolution[0] * resolution[1]);
        InitAlphaChannel();
    }

    public Image(Half[] p16c, Point2i resolution, ReadOnlySpan<string> channels)
    {
        format = PixelFormat.Half;
        this.resolution = resolution;
        channelNames = channels.ToArray();
        p8 = [];
        p16 = p16c;
        p32 = [];
        CHECK_EQ(p16.Length, NChannels() * resolution[0] * resolution[1]);
        CHECK(Is16Bit(format));
        InitAlphaChannel();
    }

    public Image(float[] p32c, Point2i resolution, ReadOnlySpan<string> channels)
    {
        format = PixelFormat.Float;
        this.resolution = resolution;
        channelNames = channels.ToArray();
        p8 = [];
        p16 = [];
        p32 = p32c;
        CHECK_EQ(p32.Length, NChannels() * resolution[0] * resolution[1]);
        CHECK(Is32Bit(format));
        InitAlphaChannel();
    }

    public Image(PixelFormat format, Point2i resolution, ReadOnlySpan<string> channels,
                 ColorEncoding? encoding = null)
    {
        this.format = format;
        this.resolution = resolution;
        channelNames = channels.ToArray();
        this.encoding = encoding;
        u256Lut = encoding?.LookupTable;
        p8 = [];
        p16 = [];
        p32 = [];
        if (Is8Bit(format))
        {
            p8 = new byte[NChannels() * resolution[0] * resolution[1]];
            CHECK(encoding != null);
        }
        else if (Is16Bit(format))
            p16 = new Half[NChannels() * resolution[0] * resolution[1]];
        else if (Is32Bit(format))
            p32 = new float[NChannels() * resolution[0] * resolution[1]];
        else
            LOG_FATAL("Unhandled format in Image::Image()");
        InitAlphaChannel();
    }

    // pbrt's copy constructor.
    public Image Clone()
    {
        Image image = (Image)MemberwiseClone();
        image.channelNames = (string[])channelNames.Clone();
        image.p8 = (byte[])p8.Clone();
        image.p16 = (Half[])p16.Clone();
        image.p32 = (float[])p32.Clone();
        return image;
    }

    public PixelFormat Format() => format;
    public Point2i Resolution() => resolution;
    public int NChannels() => channelNames.Length;
    public List<string> ChannelNames() => [.. channelNames];
    public ColorEncoding? Encoding() => encoding;

    // pbrt's operator bool: true if the image is non-empty.
    public static explicit operator bool(Image image) => image.resolution.x > 0 && image.resolution.y > 0;
    public static bool operator true(Image image) => (bool)image;
    public static bool operator false(Image image) => !(bool)image;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public int PixelOffset(Point2i p)
    {
        DCHECK(InsideExclusive(p, new Bounds2i(new Point2i(0, 0), resolution)));
        return NChannels() * (p.y * resolution.x + p.x);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float GetChannel(Point2i p, int c) => GetChannel(p, c, WrapMode.Clamp);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float GetChannel(Point2i p, int c, WrapMode2D wrapMode)
    {
        // Remap provided pixel coordinates before reading channel
        if (!RemapPixelCoords(ref p, resolution, wrapMode))
            return 0;

        int offset = PixelOffset(p) + c;
        switch (format)
        {
            case PixelFormat.U256:
                byte b = Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p8), offset);
                if (c == alphaChannel)
                    return b / 255f;
                return u256Lut != null
                    ? Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(u256Lut), b)
                    : encoding!.ToLinear(b);
            case PixelFormat.Half:
                return (Float)Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p16), offset);
            case PixelFormat.Float:
                return Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p32), offset);
            default:
                LOG_FATAL("Unhandled PixelFormat");
                return 0;
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RGB GetRGBAtOffset(int offset)
    {
        switch (format)
        {
            case PixelFormat.Float:
            {
                ref float pf = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p32), offset);
                return new RGB(pf, Unsafe.Add(ref pf, 1), Unsafe.Add(ref pf, 2));
            }
            case PixelFormat.Half:
            {
                ref Half ph = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p16), offset);
                return new RGB((Float)ph, (Float)Unsafe.Add(ref ph, 1), (Float)Unsafe.Add(ref ph, 2));
            }
            case PixelFormat.U256:
            {
                ref byte pb = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p8), offset);
                if (u256Lut != null)
                {
                    ref Float lut = ref MemoryMarshal.GetArrayDataReference(u256Lut);
                    return new RGB(Unsafe.Add(ref lut, pb),
                                   Unsafe.Add(ref lut, Unsafe.Add(ref pb, 1)),
                                   Unsafe.Add(ref lut, Unsafe.Add(ref pb, 2)));
                }
                ColorEncoding enc = encoding!;
                return new RGB(enc.ToLinear(pb), enc.ToLinear(Unsafe.Add(ref pb, 1)),
                               enc.ToLinear(Unsafe.Add(ref pb, 2)));
            }
            default:
                LOG_FATAL("Unhandled PixelFormat");
                return default;
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RGB GetRGB(Point2i p) => GetRGB(p, WrapMode.Clamp);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RGB GetRGB(Point2i p, WrapMode2D wrapMode)
    {
        DCHECK_GE(NChannels(), 3);
        if (!RemapPixelCoords(ref p, resolution, wrapMode))
            return default;
        return GetRGBAtOffset(PixelOffset(p));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float BilerpScalar(Float w00, Float v0, Float w10, Float v1,
                                      Float w01, Float v2, Float w11, Float v3) =>
        FMA(w11, v3, FMA(w01, v2, FMA(w00, v0, w10 * v1)));

#if !PBRT_FLOAT_AS_DOUBLE
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<float> BilerpVec128(float w00, Vector128<float> v0,
                                                 float w10, Vector128<float> v1,
                                                 float w01, Vector128<float> v2,
                                                 float w11, Vector128<float> v3)
    {
        if (Fma.IsSupported)
        {
            Vector128<float> acc = Vector128.Create(w10) * v1;
            acc = Fma.MultiplyAdd(Vector128.Create(w00), v0, acc);
            acc = Fma.MultiplyAdd(Vector128.Create(w01), v2, acc);
            return Fma.MultiplyAdd(Vector128.Create(w11), v3, acc);
        }
        return Vector128.Create(
            BilerpScalar(w00, v0.GetElement(0), w10, v1.GetElement(0), w01, v2.GetElement(0), w11, v3.GetElement(0)),
            BilerpScalar(w00, v0.GetElement(1), w10, v1.GetElement(1), w01, v2.GetElement(1), w11, v3.GetElement(1)),
            BilerpScalar(w00, v0.GetElement(2), w10, v1.GetElement(2), w01, v2.GetElement(2), w11, v3.GetElement(2)),
            BilerpScalar(w00, v0.GetElement(3), w10, v1.GetElement(3), w01, v2.GetElement(3), w11, v3.GetElement(3)));
    }
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RGB BilerpRGB(Point2f p) => BilerpRGB(p, WrapMode.Clamp);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RGB BilerpRGB(Point2f p, WrapMode2D wrapMode)
    {
        DCHECK_GE(NChannels(), 3);
        int rx = resolution.x, ry = resolution.y;
        Float x = p.x * rx - 0.5f, y = p.y * ry - 0.5f;
        int xi = (int)FMath.Floor(x), yi = (int)FMath.Floor(y);
        Float dx = x - xi, dy = y - yi;
        Float omx = 1 - dx, omy = 1 - dy;
        Float w00 = omx * omy;
        Float w10 = dx * omy;
        Float w01 = omx * dy;
        Float w11 = dx * dy;

        bool fastRepeat = wrapMode.wrap[0] == WrapMode.Repeat && wrapMode.wrap[1] == WrapMode.Repeat && isPow2;
        bool fastClamp = wrapMode.wrap[0] == WrapMode.Clamp && wrapMode.wrap[1] == WrapMode.Clamp;
        if (fastRepeat || fastClamp)
        {
            int mx = rx - 1, my = ry - 1;
            int x0, x1, y0, y1;
            if (fastRepeat)
            {
                x0 = xi & mx; x1 = (xi + 1) & mx;
                y0 = yi & my; y1 = (yi + 1) & my;
            }
            else
            {
                x0 = Math.Clamp(xi, 0, mx); x1 = Math.Clamp(xi + 1, 0, mx);
                y0 = Math.Clamp(yi, 0, my); y1 = Math.Clamp(yi + 1, 0, my);
            }
            int nc = channelNames.Length;
            int row0 = y0 * rx, row1 = y1 * rx;
            int o00 = nc * (row0 + x0), o10 = nc * (row0 + x1);
            int o01 = nc * (row1 + x0), o11 = nc * (row1 + x1);
            switch (format)
            {
                case PixelFormat.Float:
                {
                    ref float b = ref MemoryMarshal.GetArrayDataReference(p32);
#if !PBRT_FLOAT_AS_DOUBLE
                    int maxOff = Math.Max(Math.Max(o00, o10), Math.Max(o01, o11));
                    if (maxOff + 3 < p32.Length)
                    {
                        Vector128<float> acc = BilerpVec128(
                            w00, Vector128.LoadUnsafe(ref b, (nuint)o00),
                            w10, Vector128.LoadUnsafe(ref b, (nuint)o10),
                            w01, Vector128.LoadUnsafe(ref b, (nuint)o01),
                            w11, Vector128.LoadUnsafe(ref b, (nuint)o11));
                        return new RGB(acc.GetElement(0), acc.GetElement(1), acc.GetElement(2));
                    }
#endif
                    ref float p00 = ref Unsafe.Add(ref b, o00);
                    ref float p10 = ref Unsafe.Add(ref b, o10);
                    ref float p01 = ref Unsafe.Add(ref b, o01);
                    ref float p11 = ref Unsafe.Add(ref b, o11);
                    return new RGB(
                        BilerpScalar(w00, p00, w10, p10, w01, p01, w11, p11),
                        BilerpScalar(w00, Unsafe.Add(ref p00, 1), w10, Unsafe.Add(ref p10, 1), w01, Unsafe.Add(ref p01, 1), w11, Unsafe.Add(ref p11, 1)),
                        BilerpScalar(w00, Unsafe.Add(ref p00, 2), w10, Unsafe.Add(ref p10, 2), w01, Unsafe.Add(ref p01, 2), w11, Unsafe.Add(ref p11, 2)));
                }
                case PixelFormat.Half:
                {
                    ref Half b = ref MemoryMarshal.GetArrayDataReference(p16);
                    ref Half p00 = ref Unsafe.Add(ref b, o00);
                    ref Half p10 = ref Unsafe.Add(ref b, o10);
                    ref Half p01 = ref Unsafe.Add(ref b, o01);
                    ref Half p11 = ref Unsafe.Add(ref b, o11);
#if !PBRT_FLOAT_AS_DOUBLE
                    Vector128<float> acc = BilerpVec128(
                        w00, Vector128.Create((float)p00, (float)Unsafe.Add(ref p00, 1), (float)Unsafe.Add(ref p00, 2), 0f),
                        w10, Vector128.Create((float)p10, (float)Unsafe.Add(ref p10, 1), (float)Unsafe.Add(ref p10, 2), 0f),
                        w01, Vector128.Create((float)p01, (float)Unsafe.Add(ref p01, 1), (float)Unsafe.Add(ref p01, 2), 0f),
                        w11, Vector128.Create((float)p11, (float)Unsafe.Add(ref p11, 1), (float)Unsafe.Add(ref p11, 2), 0f));
                    return new RGB(acc.GetElement(0), acc.GetElement(1), acc.GetElement(2));
#else
                    return new RGB(
                        BilerpScalar(w00, (Float)p00, w10, (Float)p10, w01, (Float)p01, w11, (Float)p11),
                        BilerpScalar(w00, (Float)Unsafe.Add(ref p00, 1), w10, (Float)Unsafe.Add(ref p10, 1), w01, (Float)Unsafe.Add(ref p01, 1), w11, (Float)Unsafe.Add(ref p11, 1)),
                        BilerpScalar(w00, (Float)Unsafe.Add(ref p00, 2), w10, (Float)Unsafe.Add(ref p10, 2), w01, (Float)Unsafe.Add(ref p01, 2), w11, (Float)Unsafe.Add(ref p11, 2)));
#endif
                }
                case PixelFormat.U256:
                {
                    if (u256Lut != null)
                    {
                        ref byte b = ref MemoryMarshal.GetArrayDataReference(p8);
                        ref Float lut = ref MemoryMarshal.GetArrayDataReference(u256Lut);
                        ref byte p00 = ref Unsafe.Add(ref b, o00);
                        ref byte p10 = ref Unsafe.Add(ref b, o10);
                        ref byte p01 = ref Unsafe.Add(ref b, o01);
                        ref byte p11 = ref Unsafe.Add(ref b, o11);
#if !PBRT_FLOAT_AS_DOUBLE
                        Vector128<float> acc = BilerpVec128(
                            w00, Vector128.Create(Unsafe.Add(ref lut, p00), Unsafe.Add(ref lut, Unsafe.Add(ref p00, 1)), Unsafe.Add(ref lut, Unsafe.Add(ref p00, 2)), 0f),
                            w10, Vector128.Create(Unsafe.Add(ref lut, p10), Unsafe.Add(ref lut, Unsafe.Add(ref p10, 1)), Unsafe.Add(ref lut, Unsafe.Add(ref p10, 2)), 0f),
                            w01, Vector128.Create(Unsafe.Add(ref lut, p01), Unsafe.Add(ref lut, Unsafe.Add(ref p01, 1)), Unsafe.Add(ref lut, Unsafe.Add(ref p01, 2)), 0f),
                            w11, Vector128.Create(Unsafe.Add(ref lut, p11), Unsafe.Add(ref lut, Unsafe.Add(ref p11, 1)), Unsafe.Add(ref lut, Unsafe.Add(ref p11, 2)), 0f));
                        return new RGB(acc.GetElement(0), acc.GetElement(1), acc.GetElement(2));
#else
                        return new RGB(
                            BilerpScalar(w00, Unsafe.Add(ref lut, p00), w10, Unsafe.Add(ref lut, p10),
                                         w01, Unsafe.Add(ref lut, p01), w11, Unsafe.Add(ref lut, p11)),
                            BilerpScalar(w00, Unsafe.Add(ref lut, Unsafe.Add(ref p00, 1)), w10, Unsafe.Add(ref lut, Unsafe.Add(ref p10, 1)),
                                         w01, Unsafe.Add(ref lut, Unsafe.Add(ref p01, 1)), w11, Unsafe.Add(ref lut, Unsafe.Add(ref p11, 1))),
                            BilerpScalar(w00, Unsafe.Add(ref lut, Unsafe.Add(ref p00, 2)), w10, Unsafe.Add(ref lut, Unsafe.Add(ref p10, 2)),
                                         w01, Unsafe.Add(ref lut, Unsafe.Add(ref p01, 2)), w11, Unsafe.Add(ref lut, Unsafe.Add(ref p11, 2))));
#endif
                    }
                    RGB c00 = GetRGBAtOffset(o00);
                    RGB c10 = GetRGBAtOffset(o10);
                    RGB c01 = GetRGBAtOffset(o01);
                    RGB c11 = GetRGBAtOffset(o11);
                    return new RGB(BilerpScalar(w00, c00.r, w10, c10.r, w01, c01.r, w11, c11.r),
                                   BilerpScalar(w00, c00.g, w10, c10.g, w01, c01.g, w11, c11.g),
                                   BilerpScalar(w00, c00.b, w10, c10.b, w01, c01.b, w11, c11.b));
                }
                default:
                    LOG_FATAL("Unhandled PixelFormat");
                    return default;
            }
        }

        RGB v0 = GetRGB(new Point2i(xi, yi), wrapMode);
        RGB v1 = GetRGB(new Point2i(xi + 1, yi), wrapMode);
        RGB v2 = GetRGB(new Point2i(xi, yi + 1), wrapMode);
        RGB v3 = GetRGB(new Point2i(xi + 1, yi + 1), wrapMode);
        return new RGB(BilerpScalar(w00, v0.r, w10, v1.r, w01, v2.r, w11, v3.r),
                       BilerpScalar(w00, v0.g, w10, v1.g, w01, v2.g, w11, v3.g),
                       BilerpScalar(w00, v0.b, w10, v1.b, w01, v2.b, w11, v3.b));
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RGB LookupNearestRGB(Point2f p) => LookupNearestRGB(p, WrapMode.Clamp);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public RGB LookupNearestRGB(Point2f p, WrapMode2D wrapMode)
    {
        DCHECK_GE(NChannels(), 3);
        int rx = resolution.x, ry = resolution.y;
        int px = (int)(p.x * rx), py = (int)(p.y * ry);
        if ((uint)px < (uint)rx && (uint)py < (uint)ry &&
            (wrapMode.wrap[0] != WrapMode.OctahedralSphere || wrapMode.wrap[1] == WrapMode.OctahedralSphere))
            return GetRGBAtOffset(channelNames.Length * (py * rx + px));
        return GetRGB(new Point2i(px, py), wrapMode);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float BilerpChannel(Point2f p, int c) => BilerpChannel(p, c, WrapMode.Clamp);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float BilerpChannel(Point2f p, int c, WrapMode2D wrapMode)
    {
        // Compute discrete pixel coordinates and offsets for _p_
        int rx = resolution.x, ry = resolution.y;
        Float x = p.x * rx - 0.5f, y = p.y * ry - 0.5f;
        int xi = (int)FMath.Floor(x), yi = (int)FMath.Floor(y);
        Float dx = x - xi, dy = y - yi;
        Float omx = 1 - dx, omy = 1 - dy;
        Float w00 = omx * omy, w10 = dx * omy, w01 = omx * dy, w11 = dx * dy;

        bool fastRepeat = wrapMode.wrap[0] == WrapMode.Repeat && wrapMode.wrap[1] == WrapMode.Repeat && isPow2;
        bool fastClamp = wrapMode.wrap[0] == WrapMode.Clamp && wrapMode.wrap[1] == WrapMode.Clamp;
        if (fastRepeat || fastClamp)
        {
            int mx = rx - 1, my = ry - 1;
            int x0, x1, y0, y1;
            if (fastRepeat)
            {
                x0 = xi & mx; x1 = (xi + 1) & mx;
                y0 = yi & my; y1 = (yi + 1) & my;
            }
            else
            {
                x0 = Math.Clamp(xi, 0, mx); x1 = Math.Clamp(xi + 1, 0, mx);
                y0 = Math.Clamp(yi, 0, my); y1 = Math.Clamp(yi + 1, 0, my);
            }
            int nc = channelNames.Length;
            int row0 = y0 * rx, row1 = y1 * rx;
            int o00 = nc * (row0 + x0) + c, o10 = nc * (row0 + x1) + c;
            int o01 = nc * (row1 + x0) + c, o11 = nc * (row1 + x1) + c;
            Float v0, v1, v2, v3;
            switch (format)
            {
                case PixelFormat.Float:
                {
                    ref float b = ref MemoryMarshal.GetArrayDataReference(p32);
                    v0 = Unsafe.Add(ref b, o00);
                    v1 = Unsafe.Add(ref b, o10);
                    v2 = Unsafe.Add(ref b, o01);
                    v3 = Unsafe.Add(ref b, o11);
                    break;
                }
                case PixelFormat.Half:
                {
                    ref Half b = ref MemoryMarshal.GetArrayDataReference(p16);
                    v0 = (Float)Unsafe.Add(ref b, o00);
                    v1 = (Float)Unsafe.Add(ref b, o10);
                    v2 = (Float)Unsafe.Add(ref b, o01);
                    v3 = (Float)Unsafe.Add(ref b, o11);
                    break;
                }
                case PixelFormat.U256:
                {
                    ref byte b = ref MemoryMarshal.GetArrayDataReference(p8);
                    if (c == alphaChannel)
                    {
                        v0 = Unsafe.Add(ref b, o00) / 255f;
                        v1 = Unsafe.Add(ref b, o10) / 255f;
                        v2 = Unsafe.Add(ref b, o01) / 255f;
                        v3 = Unsafe.Add(ref b, o11) / 255f;
                    }
                    else if (u256Lut != null)
                    {
                        ref Float lut = ref MemoryMarshal.GetArrayDataReference(u256Lut);
                        v0 = Unsafe.Add(ref lut, Unsafe.Add(ref b, o00));
                        v1 = Unsafe.Add(ref lut, Unsafe.Add(ref b, o10));
                        v2 = Unsafe.Add(ref lut, Unsafe.Add(ref b, o01));
                        v3 = Unsafe.Add(ref lut, Unsafe.Add(ref b, o11));
                    }
                    else
                    {
                        ColorEncoding enc = encoding!;
                        v0 = enc.ToLinear(Unsafe.Add(ref b, o00));
                        v1 = enc.ToLinear(Unsafe.Add(ref b, o10));
                        v2 = enc.ToLinear(Unsafe.Add(ref b, o01));
                        v3 = enc.ToLinear(Unsafe.Add(ref b, o11));
                    }
                    break;
                }
                default:
                    LOG_FATAL("Unhandled PixelFormat");
                    return 0;
            }
            return BilerpScalar(w00, v0, w10, v1, w01, v2, w11, v3);
        }

        // Load pixel channel values and return bilinearly interpolated value
        Float cv0 = GetChannel(new Point2i(xi, yi), c, wrapMode);
        Float cv1 = GetChannel(new Point2i(xi + 1, yi), c, wrapMode);
        Float cv2 = GetChannel(new Point2i(xi, yi + 1), c, wrapMode);
        Float cv3 = GetChannel(new Point2i(xi + 1, yi + 1), c, wrapMode);
        return BilerpScalar(w00, cv0, w10, cv1, w01, cv2, w11, cv3);
    }

    // Image Inline Method Definitions
    public void SetChannel(Point2i p, int c, Float value)
    {
        // CHECK(!IsNaN(value));
        if (IsNaN(value))
        {
            LOG_ERROR($"NaN at pixel {p.x},{p.y} comp {c}");
            value = 0;
        }

        switch (format)
        {
            case PixelFormat.U256:
                if (c == alphaChannel)
                    p8[PixelOffset(p) + c] = (byte)Clamp((int)(value * 255f + 0.5f), 0, 255);
                else
                    encoding!.FromLinear(new ReadOnlySpan<Float>(in value), p8.AsSpan(PixelOffset(p) + c, 1));
                break;
            case PixelFormat.Half:
                // (Through float, as pbrt converts Float to half.)
                p16[PixelOffset(p) + c] = (Half)(float)value;
                break;
            case PixelFormat.Float:
                p32[PixelOffset(p) + c] = (float)value;
                break;
            default:
                LOG_FATAL("Unhandled PixelFormat in Image::SetChannel()");
                break;
        }
    }

    public ImageChannelDesc AllChannelsDesc()
    {
        int[] offset = new int[NChannels()];
        for (int i = 0; i < NChannels(); ++i)
            offset[i] = i;
        return new ImageChannelDesc(offset);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float LookupNearestChannel(Point2f p, int c) => LookupNearestChannel(p, c, WrapMode.Clamp);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float LookupNearestChannel(Point2f p, int c, WrapMode2D wrapMode)
    {
        Point2i pi = new((int)(p.x * resolution.x), (int)(p.y * resolution.y));
        return GetChannel(pi, c, wrapMode);
    }

    public int BytesUsed() => p8.Length + 2 * p16.Length + 4 * p32.Length;

    // pbrt's RawPointer(): the pixel storage of the image's format and the
    // offset of _p_ in it.
    public Span<byte> RawU256() => p8;
    public Span<Half> RawHalf() => p16;
    public Span<float> RawFloat() => p32;

    public Array2D<Float> GetSamplingDistribution() =>
        GetSamplingDistribution(_ => 1, new Bounds2f(new Point2f(0, 0), new Point2f(1, 1)));

    public Array2D<Float> GetSamplingDistribution(Func<Point2f, Float> dxdA) =>
        GetSamplingDistribution(dxdA, new Bounds2f(new Point2f(0, 0), new Point2f(1, 1)));

    public Array2D<Float> GetSamplingDistribution(Func<Point2f, Float> dxdA, Bounds2f domain)
    {
        int rx = resolution[0], ry = resolution[1];
        int nc = channelNames.Length;
        Array2D<Float> dist = new(rx, ry);
        Float invRx = (Float)1 / rx, invRy = (Float)1 / ry;
        ParallelFor(0, ry, (long y0, long y1) =>
        {
            for (int y = (int)y0; y < y1; ++y)
            {
                Float py = (y + 0.5f) * invRy;
                int rowOffset = y * rx * nc;
                for (int x = 0; x < rx; ++x)
                {
                    int off = rowOffset + x * nc;
                    Float sum = 0;
                    switch (format)
                    {
                        case PixelFormat.Float:
                        {
                            ref float pf = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p32), off);
                            for (int c = 0; c < nc; ++c)
                                sum += Unsafe.Add(ref pf, c);
                            break;
                        }
                        case PixelFormat.Half:
                        {
                            ref Half ph = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p16), off);
                            for (int c = 0; c < nc; ++c)
                                sum += (Float)Unsafe.Add(ref ph, c);
                            break;
                        }
                        case PixelFormat.U256:
                        {
                            ref byte pb = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p8), off);
                            if (u256Lut != null)
                            {
                                ref Float lut = ref MemoryMarshal.GetArrayDataReference(u256Lut);
                                for (int c = 0; c < nc; ++c)
                                    sum += (c == alphaChannel)
                                        ? Unsafe.Add(ref pb, c) / 255f
                                        : Unsafe.Add(ref lut, Unsafe.Add(ref pb, c));
                            }
                            else
                            {
                                ColorEncoding enc = encoding!;
                                for (int c = 0; c < nc; ++c)
                                    sum += (c == alphaChannel)
                                        ? Unsafe.Add(ref pb, c) / 255f
                                        : enc.ToLinear(Unsafe.Add(ref pb, c));
                            }
                            break;
                        }
                        default:
                            LOG_FATAL("Unhandled PixelFormat");
                            break;
                    }
                    Float value = sum / nc;

                    // Assume Jacobian term is basically constant over the region.
                    Point2f p = domain.Lerp(new Point2f((x + 0.5f) * invRx, py));
                    dist[x, y] = value * dxdA(p);
                }
            }
        });
        return dist;
    }

    // Image Method Definitions
    public bool HasAnyInfinitePixels()
    {
        if (format == PixelFormat.U256)
            return false;
        if (format == PixelFormat.Float)
        {
            int len = p32.Length;
            int i = 0;
            if (Vector256.IsHardwareAccelerated && len >= 8)
            {
                ref float r = ref MemoryMarshal.GetArrayDataReference(p32);
                Vector256<uint> absMask = Vector256.Create(0x7FFFFFFFu);
                Vector256<uint> infBits = Vector256.Create(0x7F800000u);
                for (; i <= len - 8; i += 8)
                {
                    Vector256<uint> v = Vector256.LoadUnsafe(ref r, (nuint)i).AsUInt32() & absMask;
                    if (Vector256.EqualsAny(v, infBits))
                        return true;
                }
            }
            for (; i < len; ++i)
                if (float.IsInfinity(p32[i]))
                    return true;
            return false;
        }
        if (format == PixelFormat.Half)
        {
            for (int i = 0; i < p16.Length; ++i)
                if (Half.IsInfinity(p16[i]))
                    return true;
            return false;
        }
        LOG_FATAL("Unhandled PixelFormat");
        return false;
    }

    public bool HasAnyNaNPixels()
    {
        if (format == PixelFormat.U256)
            return false;
        if (format == PixelFormat.Float)
        {
            int len = p32.Length;
            int i = 0;
            if (Vector256.IsHardwareAccelerated && len >= 8)
            {
                ref float r = ref MemoryMarshal.GetArrayDataReference(p32);
                Vector256<uint> absMask = Vector256.Create(0x7FFFFFFFu);
                Vector256<uint> infBits = Vector256.Create(0x7F800000u);
                for (; i <= len - 8; i += 8)
                {
                    Vector256<uint> v = Vector256.LoadUnsafe(ref r, (nuint)i).AsUInt32() & absMask;
                    if (Vector256.GreaterThanAny(v, infBits))
                        return true;
                }
            }
            for (; i < len; ++i)
                if (float.IsNaN(p32[i]))
                    return true;
            return false;
        }
        if (format == PixelFormat.Half)
        {
            for (int i = 0; i < p16.Length; ++i)
                if (Half.IsNaN(p16[i]))
                    return true;
            return false;
        }
        LOG_FATAL("Unhandled PixelFormat");
        return false;
    }

    public Image GaussianFilter(ImageChannelDesc desc, int halfWidth, Float sigma)
    {
        // Compute filter weights
        Float[] wts = new Float[2 * halfWidth + 1];
        for (int d = 0; d < 2 * halfWidth + 1; ++d)
            wts[d] = Gaussian(d - halfWidth, 0, sigma);

        // Normalize weights
        Float wtSum = 0;
        foreach (Float w in wts)
            wtSum += w;
        for (int i = 0; i < wts.Length; ++i)
            wts[i] /= wtSum;

        // Separable blur; first blur in x into blurx, selecting out the
        // desired channels along the way.
        Image blurx = new(PixelFormat.Float, resolution, ChannelNames(desc).ToArray());
        int nc = desc.Size;
        ParallelFor(0, resolution.y, (long y0, long y1) =>
        {
            for (int y = (int)y0; y < y1; ++y)
            {
                for (int x = 0; x < resolution.x; ++x)
                {
                    ImageChannelValues result = new(desc.Size);
                    for (int r = -halfWidth; r <= halfWidth; ++r)
                    {
                        ImageChannelValues cv = GetChannels(new Point2i(x + r, y), desc);
                        for (int c = 0; c < nc; ++c)
                            result[c] += wts[r + halfWidth] * cv[c];
                    }
                    blurx.SetChannels(new Point2i(x, y), result);
                }
            }
        });

        // Now blur in y from blur x to the result; blurx has just the
        // channels we want already.
        Image blury = new(PixelFormat.Float, resolution, ChannelNames(desc).ToArray());
        ParallelFor(0, resolution.y, (long y0, long y1) =>
        {
            for (int y = (int)y0; y < y1; ++y)
            {
                for (int x = 0; x < resolution.x; ++x)
                {
                    ImageChannelValues result = new(desc.Size);
                    for (int r = -halfWidth; r <= halfWidth; ++r)
                    {
                        ImageChannelValues cv = blurx.GetChannels(new Point2i(x, y + r));
                        for (int c = 0; c < nc; ++c)
                            result[c] += wts[r + halfWidth] * cv[c];
                    }
                    blury.SetChannels(new Point2i(x, y), result);
                }
            }
        });
        return blury;
    }

    private static ResampleWeight[] ResampleWeights(int oldRes, int newRes)
    {
        CHECK_GE(newRes, oldRes);
        ResampleWeight[] wt = new ResampleWeight[newRes];
        Float filterRadius = 2, tau = 2;
        for (int i = 0; i < newRes; ++i)
        {
            // Compute image resampling weights for _i_th pixel
            Float center = (i + .5f) * oldRes / newRes;
            wt[i].firstPixel = (int)FMath.Floor((center - filterRadius) + 0.5f);
            for (int j = 0; j < 4; ++j)
            {
                Float pos = wt[i].firstPixel + j + .5f;
                wt[i].weight[j] = WindowedSinc(pos - center, filterRadius, tau);
            }

            // Normalize filter weights for pixel resampling
            Float invSumWts =
                1 / (wt[i].weight[0] + wt[i].weight[1] + wt[i].weight[2] + wt[i].weight[3]);
            for (int j = 0; j < 4; ++j)
                wt[i].weight[j] *= invSumWts;
        }
        return wt;
    }

    public Image FloatResizeUp(Point2i newRes, WrapMode2D wrapMode)
    {
        CHECK_GE(newRes.x, resolution.x);
        CHECK_GE(newRes.y, resolution.y);
        Image resampledImage = new(PixelFormat.Float, newRes, channelNames);
        // Compute $x$ and $y$ resampling weights for image resizing
        ResampleWeight[] xWeights, yWeights;
        xWeights = ResampleWeights(resolution[0], newRes[0]);
        yWeights = ResampleWeights(resolution[1], newRes[1]);

        // Resize image in parallel, working by tiles
        int nCh = NChannels();
        ParallelFor2D(new Bounds2i(new Point2i(0, 0), newRes), (Bounds2i outExtent) =>
        {
            // Determine extent in source image and copy pixel values to _inBuf_
            Bounds2i inExtent = new(new Point2i(xWeights[outExtent.pMin.x].firstPixel,
                                                yWeights[outExtent.pMin.y].firstPixel),
                                    new Point2i(xWeights[outExtent.pMax.x - 1].firstPixel + 4,
                                                yWeights[outExtent.pMax.y - 1].firstPixel + 4));
            int inLen = nCh * inExtent.Area();
            int nxOut = outExtent.pMax.x - outExtent.pMin.x;
            int nyOut = outExtent.pMax.y - outExtent.pMin.y;
            int nxIn = inExtent.pMax.x - inExtent.pMin.x;
            int nyIn = inExtent.pMax.y - inExtent.pMin.y;
            int xLen = nCh * nyIn * nxOut;
            int outLen = nCh * nxOut * nyOut;

            float[] inBuf = ArrayPool<float>.Shared.Rent(inLen);
            float[] xBuf = ArrayPool<float>.Shared.Rent(xLen);
            float[] outBuf = ArrayPool<float>.Shared.Rent(outLen);
            try
            {
                CopyRectOut(inExtent, inBuf.AsSpan(0, inLen), wrapMode);

                // Resize image in the $x$ dimension
                int xBufOffset = 0;
                for (int yOut = inExtent.pMin.y; yOut < inExtent.pMax.y; ++yOut)
                {
                    int yIn = yOut - inExtent.pMin.y;
                    int rowBase = yIn * nxIn;
                    for (int xOut = outExtent.pMin.x; xOut < outExtent.pMax.x; ++xOut)
                    {
                        DCHECK(xOut >= 0 && xOut < xWeights.Length);
                        ref ResampleWeight rsw = ref xWeights[xOut];
                        int xIn = rsw.firstPixel - inExtent.pMin.x;
                        DCHECK_GE(xIn, 0);
                        DCHECK_LT(xIn + 3, nxIn);
                        int inOffset = nCh * (xIn + rowBase);
                        DCHECK_GE(inOffset, 0);
                        DCHECK_LT(inOffset + 3 * nCh, inLen);

                        Float w0 = rsw.weight[0], w1 = rsw.weight[1], w2 = rsw.weight[2], w3 = rsw.weight[3];
#if !PBRT_FLOAT_AS_DOUBLE
                        if (nCh == 4)
                        {
                            ref float inRef = ref MemoryMarshal.GetArrayDataReference(inBuf);
                            ref float xRef = ref MemoryMarshal.GetArrayDataReference(xBuf);
                            Vector128<float> s =
                                ((Vector128.Create(w0) * Vector128.LoadUnsafe(ref inRef, (nuint)inOffset) +
                                  Vector128.Create(w1) * Vector128.LoadUnsafe(ref inRef, (nuint)(inOffset + 4))) +
                                 Vector128.Create(w2) * Vector128.LoadUnsafe(ref inRef, (nuint)(inOffset + 8))) +
                                Vector128.Create(w3) * Vector128.LoadUnsafe(ref inRef, (nuint)(inOffset + 12));
                            s.StoreUnsafe(ref xRef, (nuint)xBufOffset);
                            xBufOffset += 4;
                        }
                        else
#endif
                        {
                            for (int c = 0; c < nCh; ++c, ++xBufOffset, ++inOffset)
                                xBuf[xBufOffset] = (float)(w0 * inBuf[inOffset] +
                                                           w1 * inBuf[inOffset + nCh] +
                                                           w2 * inBuf[inOffset + 2 * nCh] +
                                                           w3 * inBuf[inOffset + 3 * nCh]);
                        }
                    }
                }

                // Resize image in the $y$ dimension
                int step = nCh * nxOut;
                for (int x = 0; x < nxOut; ++x)
                {
                    for (int y = 0; y < nyOut; ++y)
                    {
                        int yOut = y + outExtent.pMin.y;
                        DCHECK(yOut >= 0 && yOut < yWeights.Length);
                        ref ResampleWeight rsw = ref yWeights[yOut];

                        DCHECK_GE(rsw.firstPixel - inExtent.pMin.y, 0);
                        int xBufOffset2 = nCh * (x + nxOut * (rsw.firstPixel - inExtent.pMin.y));
                        DCHECK_GE(xBufOffset2, 0);
                        DCHECK_LT(xBufOffset2 + 3 * step, xLen);

                        int outOffset = nCh * (x + y * nxOut);
                        Float w0 = rsw.weight[0], w1 = rsw.weight[1], w2 = rsw.weight[2], w3 = rsw.weight[3];
#if !PBRT_FLOAT_AS_DOUBLE
                        if (nCh == 4)
                        {
                            ref float xRef = ref MemoryMarshal.GetArrayDataReference(xBuf);
                            ref float outRef = ref MemoryMarshal.GetArrayDataReference(outBuf);
                            Vector128<float> s =
                                ((Vector128.Create(w0) * Vector128.LoadUnsafe(ref xRef, (nuint)xBufOffset2) +
                                  Vector128.Create(w1) * Vector128.LoadUnsafe(ref xRef, (nuint)(xBufOffset2 + step))) +
                                 Vector128.Create(w2) * Vector128.LoadUnsafe(ref xRef, (nuint)(xBufOffset2 + 2 * step))) +
                                Vector128.Create(w3) * Vector128.LoadUnsafe(ref xRef, (nuint)(xBufOffset2 + 3 * step));
                            SimdMax(Vector128<float>.Zero, s).StoreUnsafe(ref outRef, (nuint)outOffset);
                        }
                        else
#endif
                        {
                            for (int c = 0; c < nCh; ++c, ++outOffset, ++xBufOffset2)
                                outBuf[outOffset] =
                                    (float)Max<Float>(0, (w0 * xBuf[xBufOffset2] +
                                                          w1 * xBuf[xBufOffset2 + step] +
                                                          w2 * xBuf[xBufOffset2 + 2 * step] +
                                                          w3 * xBuf[xBufOffset2 + 3 * step]));
                        }
                    }
                }

                // Copy resampled image pixels out into _resampledImage_
                resampledImage.CopyRectIn(outExtent, outBuf.AsSpan(0, outLen));
            }
            finally
            {
                ArrayPool<float>.Shared.Return(inBuf);
                ArrayPool<float>.Shared.Return(xBuf);
                ArrayPool<float>.Shared.Return(outBuf);
            }
        });

        return resampledImage;
    }

    // Estimate live decode, resize and float pyramid scratch before queuing.
    // Other formats and oversized PNGs get the entire budget to themselves.
    internal static long TextureScratchBytes(string filename, long budget)
    {
        if (!HasExtension(filename, ".png"))
            return budget;
        Span<byte> header = stackalloc byte[24];
        try
        {
            using FileStream file = File.OpenRead(filename);
            file.ReadExactly(header);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            return budget; // Let the decoder report the original error.
        }
        if (!header[12..16].SequenceEqual("IHDR"u8))
            return budget;
        int w = BinaryPrimitives.ReadInt32BigEndian(header[16..]);
        int h = BinaryPrimitives.ReadInt32BigEndian(header[20..]);
        if (w is < 1 or > 65536 || h is < 1 or > 65536)
            return budget;
        long pixels = (long)RoundUpPow2(w) * RoundUpPow2(h);
        return Math.Clamp(pixels * 32, 1024 * 1024, budget);
    }

    public static List<Image> GeneratePyramid(Image image, WrapMode2D wrapMode) =>
        GeneratePyramid(image, wrapMode, takeOwnership: false);

    internal static List<Image> GeneratePyramid(Image image, WrapMode2D wrapMode, bool takeOwnership)
    {
        PixelFormat origFormat = image.format;
        int nChannels = image.NChannels();
        ColorEncoding? origEncoding = image.encoding;
        bool isPow2 = IsPowerOf2(image.resolution[0]) && IsPowerOf2(image.resolution[1]);
        bool ownsImage = takeOwnership;

        // Prepare _image_ for building pyramid
        if (!isPow2)
        {
            image = image.FloatResizeUp(
                new Point2i(RoundUpPow2(image.resolution[0]), RoundUpPow2(image.resolution[1])),
                wrapMode);
            ownsImage = true;
        }

        int nLevels = 1 + Log2Int(Math.Max(image.resolution[0], image.resolution[1]));
        List<Image> pyramid = new(nLevels);

        // When origFormat != Float (U256 / Half — e.g. PNG/JPG/EXR-Half textures), intermediate
        // Float mip levels are temporary scratch only. Ping-pong two ArrayPool<float>.Shared buffers
        // across all levels to eliminate transient LOH float[] allocations.
        if (origFormat != PixelFormat.Float)
        {
            string[] chNames = image.channelNames;
            float[]? rentedA = null, rentedB = null;
            try
            {
                float[] curBuf;
                Point2i curRes;
                int startLevel = 0;

                if (isPow2 && (image.format == PixelFormat.Half || (image.format == PixelFormat.U256 && image.u256Lut != null)))
                {
                    pyramid.Add(ownsImage ? image : image.Clone());
                    if (nLevels == 1)
                        return pyramid;

                    curRes = new Point2i(Math.Max(1, image.resolution[0] / 2),
                                         Math.Max(1, image.resolution[1] / 2));
                    rentedA = ArrayPool<float>.Shared.Rent(curRes[0] * curRes[1] * nChannels);
                    curBuf = rentedA;

                    int d1 = nChannels;
                    int d2 = nChannels * image.resolution[0];
                    int d3 = nChannels * (image.resolution[0] + 1);
                    if (image.resolution[0] == 1)
                    {
                        d1 = 0;
                        d3 -= nChannels;
                    }
                    if (image.resolution[1] == 1)
                    {
                        d2 = 0;
                        d3 -= nChannels * image.resolution[0];
                    }

                    Image src = image;
                    float[] dstArr = curBuf;
                    int nx = curRes[0];
                    Action<long> downsampleLevel0 = (long y) =>
                    {
                        int srcOffset = src.PixelOffset(new Point2i(0, 2 * (int)y));
                        int nextOffset = nChannels * ((int)y * nx);
                        ref float dstRef = ref MemoryMarshal.GetArrayDataReference(dstArr);
                        if (src.format == PixelFormat.U256)
                        {
                            ref byte srcRef = ref MemoryMarshal.GetArrayDataReference(src.p8);
                            ref Float lutRef = ref MemoryMarshal.GetArrayDataReference(src.u256Lut!);
                            int alphaCh = src.alphaChannel;
                            if (nChannels == 4 && (alphaCh < 0 || alphaCh == 3))
                            {
                                if (alphaCh == 3)
                                {
                                    const float inv4x255 = 1f / (4f * 255f);
                                    for (int x = 0; x < nx; ++x, srcOffset += 8, nextOffset += 4)
                                    {
                                        Unsafe.Add(ref dstRef, nextOffset) = (float)((
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d3))) * (Float)0.25);
                                        Unsafe.Add(ref dstRef, nextOffset + 1) = (float)((
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d3))) * (Float)0.25);
                                        Unsafe.Add(ref dstRef, nextOffset + 2) = (float)((
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d3))) * (Float)0.25);
                                        Unsafe.Add(ref dstRef, nextOffset + 3) = (
                                            Unsafe.Add(ref srcRef, srcOffset + 3) +
                                            Unsafe.Add(ref srcRef, srcOffset + 3 + d1) +
                                            Unsafe.Add(ref srcRef, srcOffset + 3 + d2) +
                                            Unsafe.Add(ref srcRef, srcOffset + 3 + d3)) * inv4x255;
                                    }
                                }
                                else
                                {
                                    for (int x = 0; x < nx; ++x, srcOffset += 8, nextOffset += 4)
                                    {
                                        Unsafe.Add(ref dstRef, nextOffset) = (float)((
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d3))) * (Float)0.25);
                                        Unsafe.Add(ref dstRef, nextOffset + 1) = (float)((
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d3))) * (Float)0.25);
                                        Unsafe.Add(ref dstRef, nextOffset + 2) = (float)((
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d3))) * (Float)0.25);
                                        Unsafe.Add(ref dstRef, nextOffset + 3) = (float)((
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 3)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 3 + d1)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 3 + d2)) +
                                            Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 3 + d3))) * (Float)0.25);
                                    }
                                }
                            }
                            else if (nChannels == 3 && alphaCh < 0)
                            {
                                for (int x = 0; x < nx; ++x, srcOffset += 6, nextOffset += 3)
                                {
                                    Unsafe.Add(ref dstRef, nextOffset) = (float)((
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d1)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d2)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d3))) * (Float)0.25);
                                    Unsafe.Add(ref dstRef, nextOffset + 1) = (float)((
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d1)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d2)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 1 + d3))) * (Float)0.25);
                                    Unsafe.Add(ref dstRef, nextOffset + 2) = (float)((
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d1)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d2)) +
                                        Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + 2 + d3))) * (Float)0.25);
                                }
                            }
                            else
                            {
                                const float inv4x255 = 1f / (4f * 255f);
                                for (int x = 0; x < nx; ++x, srcOffset += nChannels)
                                    for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset)
                                        Unsafe.Add(ref dstRef, nextOffset) = (c == alphaCh)
                                            ? (Unsafe.Add(ref srcRef, srcOffset) +
                                               Unsafe.Add(ref srcRef, srcOffset + d1) +
                                               Unsafe.Add(ref srcRef, srcOffset + d2) +
                                               Unsafe.Add(ref srcRef, srcOffset + d3)) * inv4x255
                                            : (float)((
                                                Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset)) +
                                                Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d1)) +
                                                Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d2)) +
                                                Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, srcOffset + d3))) * (Float)0.25);
                            }
                        }
                        else
                        {
                            ref Half srcRef = ref MemoryMarshal.GetArrayDataReference(src.p16);
                            if (nChannels == 4)
                            {
                                for (int x = 0; x < nx; ++x, srcOffset += 8, nextOffset += 4)
                                {
                                    Unsafe.Add(ref dstRef, nextOffset) =
                                        ((float)Unsafe.Add(ref srcRef, srcOffset) + (float)Unsafe.Add(ref srcRef, srcOffset + d1) +
                                         (float)Unsafe.Add(ref srcRef, srcOffset + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + d3)) * 0.25f;
                                    Unsafe.Add(ref dstRef, nextOffset + 1) =
                                        ((float)Unsafe.Add(ref srcRef, srcOffset + 1) + (float)Unsafe.Add(ref srcRef, srcOffset + 1 + d1) +
                                         (float)Unsafe.Add(ref srcRef, srcOffset + 1 + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + 1 + d3)) * 0.25f;
                                    Unsafe.Add(ref dstRef, nextOffset + 2) =
                                        ((float)Unsafe.Add(ref srcRef, srcOffset + 2) + (float)Unsafe.Add(ref srcRef, srcOffset + 2 + d1) +
                                         (float)Unsafe.Add(ref srcRef, srcOffset + 2 + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + 2 + d3)) * 0.25f;
                                    Unsafe.Add(ref dstRef, nextOffset + 3) =
                                        ((float)Unsafe.Add(ref srcRef, srcOffset + 3) + (float)Unsafe.Add(ref srcRef, srcOffset + 3 + d1) +
                                         (float)Unsafe.Add(ref srcRef, srcOffset + 3 + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + 3 + d3)) * 0.25f;
                                }
                            }
                            else if (nChannels == 3)
                            {
                                for (int x = 0; x < nx; ++x, srcOffset += 6, nextOffset += 3)
                                {
                                    Unsafe.Add(ref dstRef, nextOffset) =
                                        ((float)Unsafe.Add(ref srcRef, srcOffset) + (float)Unsafe.Add(ref srcRef, srcOffset + d1) +
                                         (float)Unsafe.Add(ref srcRef, srcOffset + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + d3)) * 0.25f;
                                    Unsafe.Add(ref dstRef, nextOffset + 1) =
                                        ((float)Unsafe.Add(ref srcRef, srcOffset + 1) + (float)Unsafe.Add(ref srcRef, srcOffset + 1 + d1) +
                                         (float)Unsafe.Add(ref srcRef, srcOffset + 1 + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + 1 + d3)) * 0.25f;
                                    Unsafe.Add(ref dstRef, nextOffset + 2) =
                                        ((float)Unsafe.Add(ref srcRef, srcOffset + 2) + (float)Unsafe.Add(ref srcRef, srcOffset + 2 + d1) +
                                         (float)Unsafe.Add(ref srcRef, srcOffset + 2 + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + 2 + d3)) * 0.25f;
                                }
                            }
                            else
                            {
                                for (int x = 0; x < nx; ++x, srcOffset += nChannels)
                                    for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset)
                                        Unsafe.Add(ref dstRef, nextOffset) =
                                            ((float)Unsafe.Add(ref srcRef, srcOffset) + (float)Unsafe.Add(ref srcRef, srcOffset + d1) +
                                             (float)Unsafe.Add(ref srcRef, srcOffset + d2) + (float)Unsafe.Add(ref srcRef, srcOffset + d3)) * 0.25f;
                            }
                        }
                    };

                    if ((long)curRes[0] * curRes[1] >= 1024 && curRes[1] > 1)
                        ParallelFor(0, curRes[1], downsampleLevel0);
                    else
                        for (int y = 0; y < curRes[1]; ++y)
                            downsampleLevel0(y);

                    startLevel = 1;
                }
                else
                {
                    if (!Is32Bit(image.format))
                        image = image.ConvertToFormat(PixelFormat.Float);
                    curBuf = image.p32;
                    curRes = image.resolution;
                }

                float[]? nextBuf = null;
                for (int i = startLevel; i < nLevels - 1; ++i)
                {
                    Image level = new(origFormat, curRes, chNames, origEncoding);
                    pyramid.Add(level);

                    Point2i nextRes = new(Math.Max(1, curRes[0] / 2), Math.Max(1, curRes[1] / 2));
                    int nextCount = nextRes[0] * nextRes[1] * nChannels;
                    if (nextBuf == null || nextBuf.Length < nextCount)
                    {
                        rentedB = ArrayPool<float>.Shared.Rent(nextCount);
                        nextBuf = rentedB;
                    }

                    int curResX = curRes[0], curResY = curRes[1];
                    int nextResX = nextRes[0];
                    int d1 = nChannels;
                    int d2 = nChannels * curResX;
                    int d3 = nChannels * (curResX + 1);
                    if (curResX == 1)
                    {
                        d1 = 0;
                        d3 -= nChannels;
                    }
                    if (curResY == 1)
                    {
                        d2 = 0;
                        d3 -= nChannels * curResX;
                    }

                    float[] srcArr = curBuf;
                    float[] dstArr = nextBuf;
                    Action<long> downsampleRow = (long y) =>
                    {
                        int srcOffset = nChannels * (2 * (int)y * curResX);
                        int nextOffset = nChannels * ((int)y * nextResX);
                        ref float srcRef = ref MemoryMarshal.GetArrayDataReference(srcArr);
                        ref float dstRef = ref MemoryMarshal.GetArrayDataReference(dstArr);
                        if (nChannels == 4)
                        {
                            Vector128<float> quarter = Vector128.Create(0.25f);
                            for (int x = 0; x < nextResX; ++x, srcOffset += 8, nextOffset += 4)
                            {
                                Vector128<float> v0 = Vector128.LoadUnsafe(ref srcRef, (nuint)srcOffset);
                                Vector128<float> v1 = Vector128.LoadUnsafe(ref srcRef, (nuint)(srcOffset + d1));
                                Vector128<float> v2 = Vector128.LoadUnsafe(ref srcRef, (nuint)(srcOffset + d2));
                                Vector128<float> v3 = Vector128.LoadUnsafe(ref srcRef, (nuint)(srcOffset + d3));
                                ((((v0 + v1) + v2) + v3) * quarter).StoreUnsafe(ref dstRef, (nuint)nextOffset);
                            }
                        }
                        else if (nChannels == 3)
                        {
                            for (int x = 0; x < nextResX; ++x, srcOffset += 6, nextOffset += 3)
                            {
                                Unsafe.Add(ref dstRef, nextOffset) =
                                    (Unsafe.Add(ref srcRef, srcOffset) + Unsafe.Add(ref srcRef, srcOffset + d1) +
                                     Unsafe.Add(ref srcRef, srcOffset + d2) + Unsafe.Add(ref srcRef, srcOffset + d3)) * 0.25f;
                                Unsafe.Add(ref dstRef, nextOffset + 1) =
                                    (Unsafe.Add(ref srcRef, srcOffset + 1) + Unsafe.Add(ref srcRef, srcOffset + 1 + d1) +
                                     Unsafe.Add(ref srcRef, srcOffset + 1 + d2) + Unsafe.Add(ref srcRef, srcOffset + 1 + d3)) * 0.25f;
                                Unsafe.Add(ref dstRef, nextOffset + 2) =
                                    (Unsafe.Add(ref srcRef, srcOffset + 2) + Unsafe.Add(ref srcRef, srcOffset + 2 + d1) +
                                     Unsafe.Add(ref srcRef, srcOffset + 2 + d2) + Unsafe.Add(ref srcRef, srcOffset + 2 + d3)) * 0.25f;
                            }
                        }
                        else
                        {
                            for (int x = 0; x < nextResX; ++x, srcOffset += nChannels)
                                for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset)
                                    Unsafe.Add(ref dstRef, nextOffset) =
                                        (Unsafe.Add(ref srcRef, srcOffset) + Unsafe.Add(ref srcRef, srcOffset + d1) +
                                         Unsafe.Add(ref srcRef, srcOffset + d2) + Unsafe.Add(ref srcRef, srcOffset + d3)) * 0.25f;
                        }

                        int yStart = 2 * (int)y;
                        int yEnd = Math.Min(2 * (int)y + 2, curResY);
                        int offset = nChannels * (yStart * curResX);
                        int count = (yEnd - yStart) * nChannels * curResX;
                        level.CopyRectIn(
                            new Bounds2i(new Point2i(0, yStart), new Point2i(curResX, yEnd)),
                            srcArr.AsSpan(offset, count));
                    };

                    if ((long)nextRes[0] * nextRes[1] >= 1024 && nextRes[1] > 1)
                        ParallelFor(0, nextRes[1], downsampleRow);
                    else
                        for (int y = 0; y < nextRes[1]; ++y)
                            downsampleRow(y);

                    (curBuf, nextBuf) = (nextBuf, curBuf);
                    curRes = nextRes;
                }

                CHECK(curRes[0] == 1 && curRes[1] == 1);
                Image topLevel = new(origFormat, new Point2i(1, 1), chNames, origEncoding);
                topLevel.CopyRectIn(new Bounds2i(new Point2i(0, 0), new Point2i(1, 1)), curBuf.AsSpan(0, nChannels));
                pyramid.Add(topLevel);
                return pyramid;
            }
            finally
            {
                if (rentedA != null)
                    ArrayPool<float>.Shared.Return(rentedA);
                if (rentedB != null)
                    ArrayPool<float>.Shared.Return(rentedB);
            }
        }

        CHECK(Is32Bit(image.format));

        // Float-format pyramid: each level is stored directly in _pyramid_ (no conversion copy).
        for (int i = 0; i < nLevels - 1; ++i)
        {
            Image level = ownsImage ? image : image.Clone();
            pyramid.Add(level);

            Point2i nextResolution = new(Math.Max(1, image.resolution[0] / 2),
                                         Math.Max(1, image.resolution[1] / 2));
            Image nextImage = new(PixelFormat.Float, nextResolution, image.channelNames, origEncoding);

            int d1 = nChannels;
            int d2 = nChannels * image.resolution[0];
            int d3 = nChannels * (image.resolution[0] + 1);
            if (image.resolution[0] == 1)
            {
                d1 = 0;
                d3 -= nChannels;
            }
            if (image.resolution[1] == 1)
            {
                d2 = 0;
                d3 -= nChannels * image.resolution[0];
            }

            Image src = image;
            Action<long> downsampleRow = (long y) =>
            {
                int srcOffset = src.PixelOffset(new Point2i(0, 2 * (int)y));
                int nextOffset = nextImage.PixelOffset(new Point2i(0, (int)y));
                ref float srcRef = ref MemoryMarshal.GetArrayDataReference(src.p32);
                ref float dstRef = ref MemoryMarshal.GetArrayDataReference(nextImage.p32);
                int nx = nextResolution[0];
                if (nChannels == 4)
                {
                    Vector128<float> quarter = Vector128.Create(0.25f);
                    for (int x = 0; x < nx; ++x, srcOffset += 8, nextOffset += 4)
                    {
                        Vector128<float> v0 = Vector128.LoadUnsafe(ref srcRef, (nuint)srcOffset);
                        Vector128<float> v1 = Vector128.LoadUnsafe(ref srcRef, (nuint)(srcOffset + d1));
                        Vector128<float> v2 = Vector128.LoadUnsafe(ref srcRef, (nuint)(srcOffset + d2));
                        Vector128<float> v3 = Vector128.LoadUnsafe(ref srcRef, (nuint)(srcOffset + d3));
                        ((((v0 + v1) + v2) + v3) * quarter).StoreUnsafe(ref dstRef, (nuint)nextOffset);
                    }
                }
                else if (nChannels == 3)
                {
                    for (int x = 0; x < nx; ++x, srcOffset += 6, nextOffset += 3)
                    {
                        Unsafe.Add(ref dstRef, nextOffset) =
                            (Unsafe.Add(ref srcRef, srcOffset) + Unsafe.Add(ref srcRef, srcOffset + d1) +
                             Unsafe.Add(ref srcRef, srcOffset + d2) + Unsafe.Add(ref srcRef, srcOffset + d3)) * 0.25f;
                        Unsafe.Add(ref dstRef, nextOffset + 1) =
                            (Unsafe.Add(ref srcRef, srcOffset + 1) + Unsafe.Add(ref srcRef, srcOffset + 1 + d1) +
                             Unsafe.Add(ref srcRef, srcOffset + 1 + d2) + Unsafe.Add(ref srcRef, srcOffset + 1 + d3)) * 0.25f;
                        Unsafe.Add(ref dstRef, nextOffset + 2) =
                            (Unsafe.Add(ref srcRef, srcOffset + 2) + Unsafe.Add(ref srcRef, srcOffset + 2 + d1) +
                             Unsafe.Add(ref srcRef, srcOffset + 2 + d2) + Unsafe.Add(ref srcRef, srcOffset + 2 + d3)) * 0.25f;
                    }
                }
                else
                {
                    for (int x = 0; x < nx; ++x, srcOffset += nChannels)
                        for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset)
                            Unsafe.Add(ref dstRef, nextOffset) =
                                (Unsafe.Add(ref srcRef, srcOffset) + Unsafe.Add(ref srcRef, srcOffset + d1) +
                                 Unsafe.Add(ref srcRef, srcOffset + d2) + Unsafe.Add(ref srcRef, srcOffset + d3)) * 0.25f;
                }
            };

            if ((long)nextResolution[0] * nextResolution[1] >= 1024 && nextResolution[1] > 1)
                ParallelFor(0, nextResolution[1], downsampleRow);
            else
                for (int y = 0; y < nextResolution[1]; ++y)
                    downsampleRow(y);

            image = nextImage;
            ownsImage = true;
        }

        CHECK(image.resolution[0] == 1 && image.resolution[1] == 1);
        pyramid.Add(ownsImage ? image : image.Clone());
        return pyramid;
    }

    public ImageChannelDesc GetChannelDesc(ReadOnlySpan<string> requestedChannels)
    {
        int[] offset = new int[requestedChannels.Length];
        for (int i = 0; i < requestedChannels.Length; ++i)
        {
            int j;
            for (j = 0; j < channelNames.Length; ++j)
                if (requestedChannels[i] == channelNames[j])
                {
                    offset[i] = j;
                    break;
                }
            if (j == channelNames.Length)
                return default;
        }

        return new ImageChannelDesc(offset);
    }

    public ImageChannelValues GetChannels(Point2i p, ImageChannelDesc desc) =>
        GetChannels(p, desc, WrapMode.Clamp);

    public ImageChannelValues GetChannels(Point2i p, ImageChannelDesc desc, WrapMode2D wrapMode)
    {
        ImageChannelValues cv = new(desc.Size, 0);
        if (!RemapPixelCoords(ref p, resolution, wrapMode))
            return cv;

        int pixelOffset = PixelOffset(p);
        ReadOnlySpan<int> offset = desc.offset;
        switch (format)
        {
            case PixelFormat.U256:
            {
                for (int i = 0; i < offset.Length; ++i)
                {
                    if (offset[i] == alphaChannel)
                    {
                        cv[i] = p8[pixelOffset + offset[i]] / 255f;
                    }
                    else
                    {
                        Float v = 0;
                        encoding!.ToLinear(p8.AsSpan(pixelOffset + offset[i], 1), new Span<Float>(ref v));
                        cv[i] = v;
                    }
                }
                break;
            }
            case PixelFormat.Half:
            {
                for (int i = 0; i < offset.Length; ++i)
                    cv[i] = (Float)p16[pixelOffset + offset[i]];
                break;
            }
            case PixelFormat.Float:
            {
                for (int i = 0; i < offset.Length; ++i)
                    cv[i] = p32[pixelOffset + offset[i]];
                break;
            }
            default:
                LOG_FATAL("Unhandled PixelFormat");
                break;
        }

        return cv;
    }

    public void SetChannels(Point2i p, ImageChannelDesc desc, ReadOnlySpan<Float> values)
    {
        CHECK_LE(values.Length, NChannels());
        for (int i = 0; i < values.Length; ++i)
            SetChannel(p, desc.offset[i], values[i]);
    }

    public Image ConvertToFormat(PixelFormat newFormat, ColorEncoding? encoding = null)
    {
        if (newFormat == format)
            return Clone();

        Image newImage = new(newFormat, resolution, channelNames, encoding);
        int rowLen = resolution.x * NChannels();
        long totalValues = (long)rowLen * resolution.y;
        if (totalValues == 0)
            return newImage;

        Action<long> convertRow = (long y) =>
        {
            int rowOffset = (int)y * rowLen;
            if (newFormat == PixelFormat.Float)
            {
                ref float dstRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(newImage.p32), rowOffset);
                if (format == PixelFormat.U256)
                {
                    if (u256Lut != null)
                    {
                        ref byte srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p8), rowOffset);
                        ref Float lutRef = ref MemoryMarshal.GetArrayDataReference(u256Lut);
                        for (int i = 0; i < rowLen; ++i)
                            Unsafe.Add(ref dstRef, i) = (float)Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, i));
                    }
                    else
                    {
                        for (int i = 0; i < rowLen; ++i)
                            Unsafe.Add(ref dstRef, i) = (float)this.encoding!.ToLinear(p8[rowOffset + i]);
                    }
                    if (alphaChannel >= 0)
                    {
                        int nc = NChannels();
                        ref byte srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p8), rowOffset);
                        for (int i = alphaChannel; i < rowLen; i += nc)
                            Unsafe.Add(ref dstRef, i) = Unsafe.Add(ref srcRef, i) / 255f;
                    }
                }
                else
                {
                    ref Half srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p16), rowOffset);
                    for (int i = 0; i < rowLen; ++i)
                    {
                        float v = (float)Unsafe.Add(ref srcRef, i);
                        Unsafe.Add(ref dstRef, i) = float.IsNaN(v) ? 0f : v;
                    }
                }
            }
            else if (newFormat == PixelFormat.Half)
            {
                ref Half dstRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(newImage.p16), rowOffset);
                if (format == PixelFormat.Float)
                {
                    ref float srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p32), rowOffset);
                    for (int i = 0; i < rowLen; ++i)
                    {
                        float v = Unsafe.Add(ref srcRef, i);
                        Unsafe.Add(ref dstRef, i) = (Half)(float.IsNaN(v) ? 0f : v);
                    }
                }
                else
                {
                    if (u256Lut != null)
                    {
                        ref byte srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p8), rowOffset);
                        ref Float lutRef = ref MemoryMarshal.GetArrayDataReference(u256Lut);
                        for (int i = 0; i < rowLen; ++i)
                            Unsafe.Add(ref dstRef, i) = (Half)(float)Unsafe.Add(ref lutRef, Unsafe.Add(ref srcRef, i));
                    }
                    else
                    {
                        for (int i = 0; i < rowLen; ++i)
                            Unsafe.Add(ref dstRef, i) = (Half)(float)this.encoding!.ToLinear(p8[rowOffset + i]);
                    }
                    if (alphaChannel >= 0)
                    {
                        int nc = NChannels();
                        ref byte srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p8), rowOffset);
                        for (int i = alphaChannel; i < rowLen; i += nc)
                            Unsafe.Add(ref dstRef, i) = (Half)(Unsafe.Add(ref srcRef, i) / 255f);
                    }
                }
            }
            else
            {
                // newFormat == PixelFormat.U256
                Float[]? rented = rowLen > 512 ? ArrayPool<Float>.Shared.Rent(rowLen) : null;
                Span<Float> tmp = rented != null ? rented.AsSpan(0, rowLen) : stackalloc Float[rowLen];
                try
                {
                    ref Float tmpRef = ref MemoryMarshal.GetReference(tmp);
                    if (format == PixelFormat.Float)
                    {
                        ref float srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p32), rowOffset);
                        for (int i = 0; i < rowLen; ++i)
                        {
                            float v = Unsafe.Add(ref srcRef, i);
                            Unsafe.Add(ref tmpRef, i) = float.IsNaN(v) ? 0 : v;
                        }
                    }
                    else
                    {
                        ref Half srcRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(p16), rowOffset);
                        for (int i = 0; i < rowLen; ++i)
                        {
                            float v = (float)Unsafe.Add(ref srcRef, i);
                            Unsafe.Add(ref tmpRef, i) = float.IsNaN(v) ? 0 : v;
                        }
                    }
                    newImage.encoding!.FromLinear(tmp, newImage.p8.AsSpan(rowOffset, rowLen));
                    if (alphaChannel >= 0)
                    {
                        int nc = NChannels();
                        for (int i = alphaChannel; i < rowLen; i += nc)
                            newImage.p8[rowOffset + i] =
                                (byte)Clamp((int)(Unsafe.Add(ref tmpRef, i) * 255f + 0.5f), 0, 255);
                    }
                }
                finally
                {
                    if (rented != null)
                        ArrayPool<Float>.Shared.Return(rented);
                }
            }
        };

        if (totalValues >= 4096 && resolution.y > 1)
            ParallelFor(0, resolution.y, convertRow);
        else
            for (int y = 0; y < resolution.y; ++y)
                convertRow(y);

        return newImage;
    }

    public ImageChannelValues GetChannels(Point2i p) => GetChannels(p, WrapMode.Clamp);

    public ImageChannelValues GetChannels(Point2i p, WrapMode2D wrapMode)
    {
        ImageChannelValues cv = new(NChannels(), 0);
        if (!RemapPixelCoords(ref p, resolution, wrapMode))
            return cv;

        int pixelOffset = PixelOffset(p);
        switch (format)
        {
            case PixelFormat.U256:
            {
                int nChannels = NChannels();
                Span<Float> v = nChannels <= 16 ? stackalloc Float[nChannels] : new Float[nChannels];
                encoding!.ToLinear(p8.AsSpan(pixelOffset, nChannels), v);
                for (int i = 0; i < nChannels; ++i)
                    cv[i] = v[i];
                if (alphaChannel >= 0)
                    cv[alphaChannel] = p8[pixelOffset + alphaChannel] / 255f;
                break;
            }
            case PixelFormat.Half:
            {
                for (int i = 0; i < NChannels(); ++i)
                    cv[i] = (Float)p16[pixelOffset + i];
                break;
            }
            case PixelFormat.Float:
            {
                for (int i = 0; i < NChannels(); ++i)
                    cv[i] = p32[pixelOffset + i];
                break;
            }
            default:
                LOG_FATAL("Unhandled PixelFormat");
                break;
        }

        return cv;
    }

    public List<string> ChannelNames(ImageChannelDesc desc)
    {
        List<string> names = [];
        for (int i = 0; i < desc.Size; ++i)
            names.Add(channelNames[desc.offset[i]]);
        return names;
    }

    // pbrt's optional Image* output parameter is an `out Image?` overload.
    public ImageChannelValues MAE(ImageChannelDesc desc, Image @ref) => MAE(desc, @ref, false, out _);

    public ImageChannelValues MAE(ImageChannelDesc desc, Image @ref, out Image errorImage)
    {
        ImageChannelValues r = MAE(desc, @ref, true, out Image? e);
        errorImage = e!;
        return r;
    }

    private ImageChannelValues MAE(ImageChannelDesc desc, Image @ref, bool wantImage, out Image? errorImage)
    {
        double[] sumError = new double[desc.Size];

        ImageChannelDesc refDesc = @ref.GetChannelDesc(ChannelNames(desc).ToArray());
        CHECK((bool)refDesc);
        CHECK(Resolution() == @ref.Resolution());

        errorImage = wantImage ? new Image(PixelFormat.Float, Resolution(), channelNames) : null;

        for (int y = 0; y < Resolution().y; ++y)
            for (int x = 0; x < Resolution().x; ++x)
            {
                ImageChannelValues v = GetChannels(new Point2i(x, y), desc);
                ImageChannelValues vref = @ref.GetChannels(new Point2i(x, y), refDesc);

                for (int c = 0; c < desc.Size; ++c)
                {
                    double error = Math.Abs((double)v[c] - (double)vref[c]);
                    if (double.IsInfinity(error))
                        continue;
                    sumError[c] += error;
                    errorImage?.SetChannel(new Point2i(x, y), c, (Float)error);
                }
            }

        ImageChannelValues result = new(desc.Size);
        for (int c = 0; c < desc.Size; ++c)
            result[c] = (Float)(sumError[c] / ((Float)Resolution().x * (Float)Resolution().y));
        return result;
    }

    public ImageChannelValues MSE(ImageChannelDesc desc, Image @ref) => MSE(desc, @ref, false, out _);

    public ImageChannelValues MSE(ImageChannelDesc desc, Image @ref, out Image mseImage)
    {
        ImageChannelValues r = MSE(desc, @ref, true, out Image? e);
        mseImage = e!;
        return r;
    }

    private ImageChannelValues MSE(ImageChannelDesc desc, Image @ref, bool wantImage, out Image? mseImage)
    {
        double[] sumSE = new double[desc.Size];

        ImageChannelDesc refDesc = @ref.GetChannelDesc(ChannelNames(desc).ToArray());
        if (!refDesc)
            ErrorExit($"Channels not found in image: [ {string.Join(", ", ChannelNames(desc))} ]");

        CHECK(Resolution() == @ref.Resolution());

        mseImage = wantImage ? new Image(PixelFormat.Float, Resolution(), channelNames) : null;

        for (int y = 0; y < Resolution().y; ++y)
            for (int x = 0; x < Resolution().x; ++x)
            {
                ImageChannelValues v = GetChannels(new Point2i(x, y), desc);
                ImageChannelValues vref = @ref.GetChannels(new Point2i(x, y), refDesc);

                for (int c = 0; c < desc.Size; ++c)
                {
                    double se = Sqr((double)v[c] - (double)vref[c]);
                    if (double.IsInfinity(se))
                        continue;
                    sumSE[c] += se;
                    mseImage?.SetChannel(new Point2i(x, y), c, (Float)se);
                }
            }

        ImageChannelValues mse = new(desc.Size);
        for (int c = 0; c < desc.Size; ++c)
            mse[c] = (Float)(sumSE[c] / ((Float)Resolution().x * (Float)Resolution().y));
        return mse;
    }

    public ImageChannelValues MRSE(ImageChannelDesc desc, Image @ref) => MRSE(desc, @ref, false, out _);

    public ImageChannelValues MRSE(ImageChannelDesc desc, Image @ref, out Image mrseImage)
    {
        ImageChannelValues r = MRSE(desc, @ref, true, out Image? e);
        mrseImage = e!;
        return r;
    }

    private ImageChannelValues MRSE(ImageChannelDesc desc, Image @ref, bool wantImage, out Image? mrseImage)
    {
        double[] sumRSE = new double[desc.Size];

        ImageChannelDesc refDesc = @ref.GetChannelDesc(ChannelNames(desc).ToArray());
        CHECK((bool)refDesc);
        CHECK(Resolution() == @ref.Resolution());

        mrseImage = wantImage ? new Image(PixelFormat.Float, Resolution(), channelNames) : null;

        for (int y = 0; y < Resolution().y; ++y)
            for (int x = 0; x < Resolution().x; ++x)
            {
                ImageChannelValues v = GetChannels(new Point2i(x, y), desc);
                ImageChannelValues vref = @ref.GetChannels(new Point2i(x, y), refDesc);

                for (int c = 0; c < desc.Size; ++c)
                {
                    double rse = Sqr((double)v[c] - (double)vref[c]) / Sqr(vref[c] + 0.01);
                    if (double.IsInfinity(rse))
                        continue;
                    sumRSE[c] += rse;
                    mrseImage?.SetChannel(new Point2i(x, y), c, (Float)rse);
                }
            }

        ImageChannelValues mrse = new(desc.Size);
        for (int c = 0; c < desc.Size; ++c)
            mrse[c] = (Float)(sumRSE[c] / ((Float)Resolution().x * (Float)Resolution().y));
        return mrse;
    }

    public ImageChannelValues Average(ImageChannelDesc desc)
    {
        double[] sum = new double[desc.Size];

        for (int y = 0; y < Resolution().y; ++y)
            for (int x = 0; x < Resolution().x; ++x)
            {
                ImageChannelValues v = GetChannels(new Point2i(x, y), desc);
                for (int c = 0; c < desc.Size; ++c)
                    sum[c] += v[c];
            }

        ImageChannelValues average = new(desc.Size);
        for (int c = 0; c < desc.Size; ++c)
            average[c] = (Float)(sum[c] / ((Float)Resolution().x * (Float)Resolution().y));
        return average;
    }

    // pbrt's ForExtent(): calls op with the offset of each channel of each
    // pixel in _extent_, in order.
    private void ForExtent<F>(Bounds2i extent, WrapMode2D wrapMode, ref F op) where F : struct, IOffsetOp
    {
        CHECK_LT(extent.pMin.x, extent.pMax.x);
        CHECK_LT(extent.pMin.y, extent.pMax.y);

        int nx = extent.pMax[0] - extent.pMin[0];
        int nc = NChannels();
        if (Intersect(extent, new Bounds2i(new Point2i(0, 0), Resolution())) == extent)
        {
            // All in bounds
            for (int y = extent.pMin[1]; y < extent.pMax[1]; ++y)
            {
                int offset = PixelOffset(new Point2i(extent.pMin[0], y));
                for (int x = 0; x < nx; ++x)
                    for (int c = 0; c < nc; ++c)
                        op.Apply(offset++);
            }
        }
        else
        {
            for (int y = extent.pMin[1]; y < extent.pMax[1]; ++y)
            {
                for (int x = 0; x < nx; ++x)
                {
                    Point2i p = new(extent.pMin[0] + x, y);
                    // FIXME: this will return false on Black wrap mode
                    CHECK(RemapPixelCoords(ref p, Resolution(), wrapMode));
                    int offset = PixelOffset(p);
                    for (int c = 0; c < nc; ++c)
                        op.Apply(offset++);
                }
            }
        }
    }

    private interface IOffsetOp
    {
        void Apply(int offset);
    }

    // The ForExtent() lambdas of CopyRectOut()/CopyRectIn(), as structs
    // holding the buffer position (lambdas can't capture spans).
    private unsafe struct ReadU256(Image image, float* buf) : IOffsetOp
    {
        private float* buf = buf;
        private readonly int nc = image.NChannels();
        private readonly int alphaCh = image.alphaChannel;
        public void Apply(int offset)
        {
            byte b = Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(image.p8), offset);
            if (alphaCh >= 0 && (offset % nc) == alphaCh)
            {
                *buf++ = b / 255f;
                return;
            }
            Float[]? lut = image.u256Lut;
            *buf++ = lut != null
                ? (float)Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(lut), b)
                : (float)image.encoding!.ToLinear(b);
        }
    }

    private unsafe struct ReadHalf(Image image, float* buf) : IOffsetOp
    {
        private float* buf = buf;
        public void Apply(int offset) => *buf++ = (float)Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(image.p16), offset);
    }

    private unsafe struct ReadFloat(Image image, float* buf) : IOffsetOp
    {
        private float* buf = buf;
        public void Apply(int offset) => *buf++ = Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(image.p32), offset);
    }

    private unsafe struct WriteU256(Image image, float* buf) : IOffsetOp
    {
        private float* buf = buf;
        private readonly int nc = image.NChannels();
        private readonly int alphaCh = image.alphaChannel;
        public void Apply(int offset)
        {
            Float v = *buf++;
            if (alphaCh >= 0 && (offset % nc) == alphaCh)
                image.p8[offset] = (byte)Clamp((int)(v * 255f + 0.5f), 0, 255);
            else
                image.encoding!.FromLinear(new ReadOnlySpan<Float>(in v), image.p8.AsSpan(offset, 1));
        }
    }

    private unsafe struct WriteHalf(Image image, float* buf) : IOffsetOp
    {
        private float* buf = buf;
        public void Apply(int offset) => Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(image.p16), offset) = (Half)(*buf++);
    }

    private unsafe struct WriteFloat(Image image, float* buf) : IOffsetOp
    {
        private float* buf = buf;
        public void Apply(int offset) => Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(image.p32), offset) = *buf++;
    }

    public void CopyRectOut(Bounds2i extent, Span<float> buf) => CopyRectOut(extent, buf, WrapMode.Clamp);

    public unsafe void CopyRectOut(Bounds2i extent, Span<float> buf, WrapMode2D wrapMode)
    {
        CHECK_GE(buf.Length, extent.Area() * NChannels());

        bool allInBounds = Intersect(extent, new Bounds2i(new Point2i(0, 0), resolution)) == extent;
        fixed (float* bufPtr = buf)
        {
            switch (format)
            {
                case PixelFormat.U256:
                    if (allInBounds)
                    {
                        int nc = NChannels();
                        int count = nc * (extent.pMax.x - extent.pMin.x);
                        int bufIter = 0;
                        if (u256Lut != null)
                        {
                            ref byte p8Ref = ref MemoryMarshal.GetArrayDataReference(p8);
                            ref Float lutRef = ref MemoryMarshal.GetArrayDataReference(u256Lut);
                            ref float dstBase = ref MemoryMarshal.GetReference(buf);
                            for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                            {
                                int offset = PixelOffset(new Point2i(extent.pMin.x, y));
                                for (int i = 0; i < count; ++i)
                                    Unsafe.Add(ref dstBase, bufIter + i) =
                                        (float)Unsafe.Add(ref lutRef, Unsafe.Add(ref p8Ref, offset + i));
                                if (alphaChannel >= 0)
                                    for (int i = alphaChannel; i < count; i += nc)
                                        Unsafe.Add(ref dstBase, bufIter + i) =
                                            Unsafe.Add(ref p8Ref, offset + i) / 255f;
                                bufIter += count;
                            }
                        }
                        else
                        {
                            for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                            {
                                int offset = PixelOffset(new Point2i(extent.pMin.x, y));
#if PBRT_FLOAT_AS_DOUBLE
                                for (int i = 0; i < count; ++i)
                                    buf[bufIter + i] = (alphaChannel >= 0 && (i % nc) == alphaChannel)
                                        ? p8[offset + i] / 255f
                                        : (float)encoding!.ToLinear(p8[offset + i]);
                                bufIter += count;
#else
                                encoding!.ToLinear(p8.AsSpan(offset, count), buf.Slice(bufIter, count));
                                if (alphaChannel >= 0)
                                    for (int i = alphaChannel; i < count; i += nc)
                                        buf[bufIter + i] = p8[offset + i] / 255f;
                                bufIter += count;
#endif
                            }
                        }
                    }
                    else
                    {
                        ReadU256 op = new(this, bufPtr);
                        ForExtent(extent, wrapMode, ref op);
                    }
                    break;

                case PixelFormat.Half:
                    if (allInBounds)
                    {
                        int count = NChannels() * (extent.pMax.x - extent.pMin.x);
                        int bufIter = 0;
                        ref Half p16Ref = ref MemoryMarshal.GetArrayDataReference(p16);
                        ref float dstBase = ref MemoryMarshal.GetReference(buf);
                        for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                        {
                            int offset = PixelOffset(new Point2i(extent.pMin.x, y));
                            for (int i = 0; i < count; ++i)
                                Unsafe.Add(ref dstBase, bufIter + i) = (float)Unsafe.Add(ref p16Ref, offset + i);
                            bufIter += count;
                        }
                    }
                    else
                    {
                        ReadHalf op = new(this, bufPtr);
                        ForExtent(extent, wrapMode, ref op);
                    }
                    break;

                case PixelFormat.Float:
                    if (allInBounds)
                    {
                        int count = NChannels() * (extent.pMax.x - extent.pMin.x);
                        int bufIter = 0;
                        for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                        {
                            int offset = PixelOffset(new Point2i(extent.pMin.x, y));
                            p32.AsSpan(offset, count).CopyTo(buf.Slice(bufIter, count));
                            bufIter += count;
                        }
                    }
                    else
                    {
                        ReadFloat op = new(this, bufPtr);
                        ForExtent(extent, wrapMode, ref op);
                    }
                    break;

                default:
                    LOG_FATAL("Unhandled PixelFormat");
                    break;
            }
        }
    }

    public unsafe void CopyRectIn(Bounds2i extent, ReadOnlySpan<float> buf)
    {
        CHECK_GE(buf.Length, extent.Area() * NChannels());

        bool allInBounds = Intersect(extent, new Bounds2i(new Point2i(0, 0), resolution)) == extent;
        fixed (float* bufPtr = buf)
        {
            switch (format)
            {
                case PixelFormat.U256:
                    if (allInBounds)
                    {
                        int nc = NChannels();
                        int count = nc * (extent.pMax.x - extent.pMin.x);
                        int bufIter = 0;
#if PBRT_FLOAT_AS_DOUBLE
                        Float[]? rented = count > 1024 ? ArrayPool<Float>.Shared.Rent(count) : null;
                        Span<Float> tmp = rented != null ? rented.AsSpan(0, count) : stackalloc Float[count];
                        try
                        {
                            ref Float tmpRef = ref MemoryMarshal.GetReference(tmp);
                            ref float srcBase = ref MemoryMarshal.GetReference(buf);
                            for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                            {
                                int offset = PixelOffset(new Point2i(extent.pMin.x, y));
                                for (int i = 0; i < count; ++i)
                                    Unsafe.Add(ref tmpRef, i) = Unsafe.Add(ref srcBase, bufIter + i);
                                encoding!.FromLinear(tmp, p8.AsSpan(offset, count));
                                if (alphaChannel >= 0)
                                    for (int i = alphaChannel; i < count; i += nc)
                                        p8[offset + i] = (byte)Clamp((int)(Unsafe.Add(ref srcBase, bufIter + i) * 255f + 0.5f), 0, 255);
                                bufIter += count;
                            }
                        }
                        finally
                        {
                            if (rented != null)
                                ArrayPool<Float>.Shared.Return(rented);
                        }
#else
                        for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                        {
                            int offset = PixelOffset(new Point2i(extent.pMin.x, y));
                            encoding!.FromLinear(buf.Slice(bufIter, count), p8.AsSpan(offset, count));
                            if (alphaChannel >= 0)
                                for (int i = alphaChannel; i < count; i += nc)
                                    p8[offset + i] = (byte)Clamp((int)(buf[bufIter + i] * 255f + 0.5f), 0, 255);
                            bufIter += count;
                        }
#endif
                    }
                    else
                    {
                        WriteU256 op = new(this, bufPtr);
                        ForExtent(extent, WrapMode.Clamp, ref op);
                    }
                    break;

                case PixelFormat.Half:
                    if (allInBounds)
                    {
                        int count = NChannels() * (extent.pMax.x - extent.pMin.x);
                        int bufIter = 0;
                        ref Half p16Ref = ref MemoryMarshal.GetArrayDataReference(p16);
                        ref float srcBase = ref MemoryMarshal.GetReference(buf);
                        for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                        {
                            int offset = PixelOffset(new Point2i(extent.pMin.x, y));
                            for (int i = 0; i < count; ++i)
                                Unsafe.Add(ref p16Ref, offset + i) = (Half)Unsafe.Add(ref srcBase, bufIter + i);
                            bufIter += count;
                        }
                    }
                    else
                    {
                        WriteHalf op = new(this, bufPtr);
                        ForExtent(extent, WrapMode.Clamp, ref op);
                    }
                    break;

                case PixelFormat.Float:
                    if (allInBounds)
                    {
                        int count = NChannels() * (extent.pMax.x - extent.pMin.x);
                        int bufIter = 0;
                        for (int y = extent.pMin.y; y < extent.pMax.y; ++y)
                        {
                            int offset = PixelOffset(new Point2i(extent.pMin.x, y));
                            buf.Slice(bufIter, count).CopyTo(p32.AsSpan(offset, count));
                            bufIter += count;
                        }
                    }
                    else
                    {
                        WriteFloat op = new(this, bufPtr);
                        ForExtent(extent, WrapMode.Clamp, ref op);
                    }
                    break;

                default:
                    LOG_FATAL("Unhandled PixelFormat");
                    break;
            }
        }
    }

    public ImageChannelValues LookupNearest(Point2f p) => LookupNearest(p, WrapMode.Clamp);

    public ImageChannelValues LookupNearest(Point2f p, WrapMode2D wrapMode)
    {
        ImageChannelValues cv = new(NChannels(), 0);
        for (int c = 0; c < NChannels(); ++c)
            cv[c] = LookupNearestChannel(p, c, wrapMode);
        return cv;
    }

    public ImageChannelValues LookupNearest(Point2f p, ImageChannelDesc desc) =>
        LookupNearest(p, desc, WrapMode.Clamp);

    public ImageChannelValues LookupNearest(Point2f p, ImageChannelDesc desc, WrapMode2D wrapMode)
    {
        ImageChannelValues cv = new(desc.Size, 0);
        for (int i = 0; i < desc.Size; ++i)
            cv[i] = LookupNearestChannel(p, desc.offset[i], wrapMode);
        return cv;
    }

    public ImageChannelValues Bilerp(Point2f p) => Bilerp(p, WrapMode.Clamp);

    public ImageChannelValues Bilerp(Point2f p, WrapMode2D wrapMode)
    {
        ImageChannelValues cv = new(NChannels(), 0);
        for (int c = 0; c < NChannels(); ++c)
            cv[c] = BilerpChannel(p, c, wrapMode);
        return cv;
    }

    public ImageChannelValues Bilerp(Point2f p, ImageChannelDesc desc) => Bilerp(p, desc, WrapMode.Clamp);

    public ImageChannelValues Bilerp(Point2f p, ImageChannelDesc desc, WrapMode2D wrapMode)
    {
        ImageChannelValues cv = new(desc.Size, 0);
        for (int i = 0; i < desc.Size; ++i)
            cv[i] = BilerpChannel(p, desc.offset[i], wrapMode);
        return cv;
    }

    public void SetChannels(Point2i p, in ImageChannelValues values)
    {
        CHECK_LE(values.Size, NChannels());
        for (int i = 0; i < values.Size; ++i)
            SetChannel(p, i, values[i]);
    }

    public void SetChannels(Point2i p, ReadOnlySpan<Float> values)
    {
        CHECK_LE(values.Length, NChannels());
        for (int i = 0; i < values.Length; ++i)
            SetChannel(p, i, values[i]);
    }

    public void FlipY()
    {
        int rowLen = resolution.x * NChannels();
        int halfY = resolution.y / 2;
        if (rowLen == 0 || halfY == 0)
            return;

        if (Is8Bit(format))
        {
            byte[] tmp = ArrayPool<byte>.Shared.Rent(rowLen);
            try
            {
                Span<byte> tmpSpan = tmp.AsSpan(0, rowLen);
                for (int y = 0; y < halfY; ++y)
                {
                    Span<byte> r1 = p8.AsSpan(y * rowLen, rowLen);
                    Span<byte> r2 = p8.AsSpan((resolution.y - 1 - y) * rowLen, rowLen);
                    r1.CopyTo(tmpSpan);
                    r2.CopyTo(r1);
                    tmpSpan.CopyTo(r2);
                }
            }
            finally { ArrayPool<byte>.Shared.Return(tmp); }
        }
        else if (Is16Bit(format))
        {
            Half[] tmp = ArrayPool<Half>.Shared.Rent(rowLen);
            try
            {
                Span<Half> tmpSpan = tmp.AsSpan(0, rowLen);
                for (int y = 0; y < halfY; ++y)
                {
                    Span<Half> r1 = p16.AsSpan(y * rowLen, rowLen);
                    Span<Half> r2 = p16.AsSpan((resolution.y - 1 - y) * rowLen, rowLen);
                    r1.CopyTo(tmpSpan);
                    r2.CopyTo(r1);
                    tmpSpan.CopyTo(r2);
                }
            }
            finally { ArrayPool<Half>.Shared.Return(tmp); }
        }
        else if (Is32Bit(format))
        {
            float[] tmp = ArrayPool<float>.Shared.Rent(rowLen);
            try
            {
                Span<float> tmpSpan = tmp.AsSpan(0, rowLen);
                for (int y = 0; y < halfY; ++y)
                {
                    Span<float> r1 = p32.AsSpan(y * rowLen, rowLen);
                    Span<float> r2 = p32.AsSpan((resolution.y - 1 - y) * rowLen, rowLen);
                    r1.CopyTo(tmpSpan);
                    r2.CopyTo(r1);
                    tmpSpan.CopyTo(r2);
                }
            }
            finally { ArrayPool<float>.Shared.Return(tmp); }
        }
        else
            LOG_FATAL("unexpected format");
    }

    public Image JointBilateralFilter(ImageChannelDesc toFilterDesc, int halfWidth,
                                      ReadOnlySpan<Float> xySigma, ImageChannelDesc jointDesc,
                                      ImageChannelValues jointSigma)
    {
        CHECK_EQ(jointDesc.Size, jointSigma.Size);
        Image result = new(PixelFormat.Float, resolution, ChannelNames(toFilterDesc).ToArray());

        List<Float> fx = [], fy = [];
        for (int i = 0; i <= halfWidth; ++i)
        {
            fx.Add(Gaussian(i, 0, xySigma[0]));
            fy.Add(Gaussian(i, 0, xySigma[1]));
        }

        ParallelFor(0, resolution.y, (long y0, long y1) =>
        {
            for (int y = (int)y0; y < y1; ++y)
            {
                for (int x = 0; x < resolution.x; ++x)
                {
                    ImageChannelValues jointPixelChannels = GetChannels(new Point2i(x, y), jointDesc);
                    ImageChannelValues filteredSum = new(toFilterDesc.Size, 0);
                    Float weightSum = 0;

                    for (int dy = -halfWidth + 1; dy < halfWidth; ++dy)
                    {
                        if (y + dy < 0 || y + dy >= resolution.y)
                            continue;
                        for (int dx = -halfWidth + 1; dx < halfWidth; ++dx)
                        {
                            if (x + dx < 0 || x + dx >= resolution.x)
                                continue;
                            ImageChannelValues jointOtherChannels =
                                GetChannels(new Point2i(x + dx, y + dy), jointDesc);
                            Float weight = fx[Math.Abs(dx)] * fy[Math.Abs(dy)];
                            for (int c = 0; c < jointDesc.Size; ++c)
                                weight *= Gaussian(jointPixelChannels[c],
                                                   jointOtherChannels[c], jointSigma[c]);
                            weightSum += weight;

                            ImageChannelValues filterChannels =
                                GetChannels(new Point2i(x + dx, y + dy), toFilterDesc);
                            for (int c = 0; c < filterChannels.Size; ++c)
                                filteredSum[c] += weight * filterChannels[c];
                        }
                    }
                    if (weightSum > 0)
                        for (int c = 0; c < filteredSum.Size; ++c)
                            filteredSum[c] /= weightSum;
                    result.SetChannels(new Point2i(x, y), filteredSum);
                }
            }
        });

        return result;
    }

    public Image SelectChannels(ImageChannelDesc desc)
    {
        int nc = NChannels(), nd = desc.Size;
        if (desc.IsIdentity() && nd == nc)
            return Clone();

        string[] descChannelNames = new string[nd];
        for (int i = 0; i < nd; ++i)
            descChannelNames[i] = channelNames[desc.offset[i]];

        Image image = new(format, resolution, descChannelNames, encoding);
        long nPixels = (long)resolution.x * resolution.y;
        ReadOnlySpan<int> offset = desc.offset;
        switch (format)
        {
            case PixelFormat.U256:
            {
                ref byte srcRef = ref MemoryMarshal.GetArrayDataReference(p8);
                ref byte dstRef = ref MemoryMarshal.GetArrayDataReference(image.p8);
                if (nd == 3)
                {
                    nint o0 = offset[0], o1 = offset[1], o2 = offset[2];
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * 3);
                        Unsafe.Add(ref dstRef, dst) = Unsafe.Add(ref srcRef, src + o0);
                        Unsafe.Add(ref dstRef, dst + 1) = Unsafe.Add(ref srcRef, src + o1);
                        Unsafe.Add(ref dstRef, dst + 2) = Unsafe.Add(ref srcRef, src + o2);
                    }
                }
                else if (nd == 4)
                {
                    nint o0 = offset[0], o1 = offset[1], o2 = offset[2], o3 = offset[3];
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * 4);
                        Unsafe.Add(ref dstRef, dst) = Unsafe.Add(ref srcRef, src + o0);
                        Unsafe.Add(ref dstRef, dst + 1) = Unsafe.Add(ref srcRef, src + o1);
                        Unsafe.Add(ref dstRef, dst + 2) = Unsafe.Add(ref srcRef, src + o2);
                        Unsafe.Add(ref dstRef, dst + 3) = Unsafe.Add(ref srcRef, src + o3);
                    }
                }
                else
                {
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * nd);
                        for (int i = 0; i < nd; ++i)
                            Unsafe.Add(ref dstRef, dst + i) = Unsafe.Add(ref srcRef, src + offset[i]);
                    }
                }
                break;
            }
            case PixelFormat.Half:
            {
                ref Half srcRef = ref MemoryMarshal.GetArrayDataReference(p16);
                ref Half dstRef = ref MemoryMarshal.GetArrayDataReference(image.p16);
                if (nd == 3)
                {
                    nint o0 = offset[0], o1 = offset[1], o2 = offset[2];
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * 3);
                        Unsafe.Add(ref dstRef, dst) = Unsafe.Add(ref srcRef, src + o0);
                        Unsafe.Add(ref dstRef, dst + 1) = Unsafe.Add(ref srcRef, src + o1);
                        Unsafe.Add(ref dstRef, dst + 2) = Unsafe.Add(ref srcRef, src + o2);
                    }
                }
                else if (nd == 4)
                {
                    nint o0 = offset[0], o1 = offset[1], o2 = offset[2], o3 = offset[3];
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * 4);
                        Unsafe.Add(ref dstRef, dst) = Unsafe.Add(ref srcRef, src + o0);
                        Unsafe.Add(ref dstRef, dst + 1) = Unsafe.Add(ref srcRef, src + o1);
                        Unsafe.Add(ref dstRef, dst + 2) = Unsafe.Add(ref srcRef, src + o2);
                        Unsafe.Add(ref dstRef, dst + 3) = Unsafe.Add(ref srcRef, src + o3);
                    }
                }
                else
                {
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * nd);
                        for (int i = 0; i < nd; ++i)
                            Unsafe.Add(ref dstRef, dst + i) = Unsafe.Add(ref srcRef, src + offset[i]);
                    }
                }
                break;
            }
            case PixelFormat.Float:
            {
                ref float srcRef = ref MemoryMarshal.GetArrayDataReference(p32);
                ref float dstRef = ref MemoryMarshal.GetArrayDataReference(image.p32);
                if (nd == 3)
                {
                    nint o0 = offset[0], o1 = offset[1], o2 = offset[2];
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * 3);
                        Unsafe.Add(ref dstRef, dst) = Unsafe.Add(ref srcRef, src + o0);
                        Unsafe.Add(ref dstRef, dst + 1) = Unsafe.Add(ref srcRef, src + o1);
                        Unsafe.Add(ref dstRef, dst + 2) = Unsafe.Add(ref srcRef, src + o2);
                    }
                }
                else if (nd == 4)
                {
                    nint o0 = offset[0], o1 = offset[1], o2 = offset[2], o3 = offset[3];
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * 4);
                        Unsafe.Add(ref dstRef, dst) = Unsafe.Add(ref srcRef, src + o0);
                        Unsafe.Add(ref dstRef, dst + 1) = Unsafe.Add(ref srcRef, src + o1);
                        Unsafe.Add(ref dstRef, dst + 2) = Unsafe.Add(ref srcRef, src + o2);
                        Unsafe.Add(ref dstRef, dst + 3) = Unsafe.Add(ref srcRef, src + o3);
                    }
                }
                else
                {
                    for (long p = 0; p < nPixels; ++p)
                    {
                        nint src = (nint)(p * nc), dst = (nint)(p * nd);
                        for (int i = 0; i < nd; ++i)
                            Unsafe.Add(ref dstRef, dst + i) = Unsafe.Add(ref srcRef, src + offset[i]);
                    }
                }
                break;
            }
            default:
                LOG_FATAL("Unhandled PixelFormat");
                break;
        }

        return image;
    }

    public Image Crop(Bounds2i bounds)
    {
        CHECK_GT(bounds.Area(), 0);
        CHECK(bounds.pMin.x >= 0 && bounds.pMin.y >= 0);
        Image image = new(format, new Point2i(bounds.pMax - bounds.pMin), channelNames, encoding);
        foreach (Point2i p in bounds)
            for (int c = 0; c < NChannels(); ++c)
                image.SetChannel(new Point2i(p - bounds.pMin), c, GetChannel(p, c));
        return image;
    }

    public override string ToString() =>
        $"[ Image format: {format} resolution: {resolution} channelNames: [ {string.Join(", ", channelNames)} ] encoding: {encoding?.ToString() ?? "(nullptr)"} ]";
}

public static partial class Util
{
    // PixelFormat Inline Functions
    public static bool Is8Bit(PixelFormat format) => format == PixelFormat.U256;
    public static bool Is16Bit(PixelFormat format) => format == PixelFormat.Half;
    public static bool Is32Bit(PixelFormat format) => format == PixelFormat.Float;

    public static int TexelBytes(PixelFormat format)
    {
        switch (format)
        {
            case PixelFormat.U256:
                return 1;
            case PixelFormat.Half:
                return 2;
            case PixelFormat.Float:
                return 4;
            default:
                LOG_FATAL("Unhandled PixelFormat in TexelBytes()");
                return 0;
        }
    }

    public static WrapMode? ParseWrapMode(string w)
    {
        if (w == "clamp")
            return WrapMode.Clamp;
        else if (w == "repeat")
            return WrapMode.Repeat;
        else if (w == "black")
            return WrapMode.Black;
        else if (w == "octahedralsphere")
            return WrapMode.OctahedralSphere;
        else
            return null;
    }

    // Inside types with their own ToString(), call this as Util.ToString().
    public static string ToString(WrapMode mode)
    {
        switch (mode)
        {
            case WrapMode.Clamp:
                return "clamp";
            case WrapMode.Repeat:
                return "repeat";
            case WrapMode.Black:
                return "black";
            case WrapMode.OctahedralSphere:
                return "octahedralsphere";
            default:
                LOG_FATAL("Unhandled wrap mode");
                return "";
        }
    }

    // Image Wrapping Inline Functions
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static bool RemapPixelCoords(ref Point2i p, Point2i resolution, WrapMode2D wrapMode)
    {
        if (wrapMode.wrap[0] == WrapMode.OctahedralSphere)
        {
            CHECK(wrapMode.wrap[1] == WrapMode.OctahedralSphere);
            if (p.x < 0)
            {
                p.x = -p.x;                     // mirror across u = 0
                p.y = resolution.y - 1 - p.y;  // mirror across v = 0.5
            }
            else if (p.x >= resolution.x)
            {
                p.x = 2 * resolution.x - 1 - p.x;  // mirror across u = 1
                p.y = resolution.y - 1 - p.y;      // mirror across v = 0.5
            }

            if (p.y < 0)
            {
                p.x = resolution.x - 1 - p.x;  // mirror across u = 0.5
                p.y = -p.y;                     // mirror across v = 0;
            }
            else if (p.y >= resolution.y)
            {
                p.x = resolution.x - 1 - p.x;      // mirror across u = 0.5
                p.y = 2 * resolution.y - 1 - p.y;  // mirror across v = 1
            }

            // Bleh: things don't go as expected for 1x1 images.
            if (resolution.x == 1)
                p.x = 0;
            if (resolution.y == 1)
                p.y = 0;

            return true;
        }

        if ((uint)p.x < (uint)resolution.x && (uint)p.y < (uint)resolution.y)
            return true;

        if ((uint)p.x >= (uint)resolution.x)
        {
            switch (wrapMode.wrap[0])
            {
                case WrapMode.Repeat:
                    p.x = BitOperations.IsPow2((uint)resolution.x)
                        ? (p.x & (resolution.x - 1))
                        : Mod(p.x, resolution.x);
                    break;
                case WrapMode.Clamp:
                    p.x = p.x < 0 ? 0 : resolution.x - 1;
                    break;
                case WrapMode.Black:
                    return false;
                default:
                    LOG_FATAL("Unhandled WrapMode mode");
                    break;
            }
        }

        if ((uint)p.y >= (uint)resolution.y)
        {
            switch (wrapMode.wrap[1])
            {
                case WrapMode.Repeat:
                    p.y = BitOperations.IsPow2((uint)resolution.y)
                        ? (p.y & (resolution.y - 1))
                        : Mod(p.y, resolution.y);
                    break;
                case WrapMode.Clamp:
                    p.y = p.y < 0 ? 0 : resolution.y - 1;
                    break;
                case WrapMode.Black:
                    return false;
                default:
                    LOG_FATAL("Unhandled WrapMode mode");
                    break;
            }
        }

        return true;
    }
}
