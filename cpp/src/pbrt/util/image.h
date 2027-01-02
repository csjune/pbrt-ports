// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_IMAGE_H
#define PBRT_UTIL_IMAGE_H

#include <pbrt/pbrt.h>

#include <pbrt/util/check.h>
#include <pbrt/util/color.h>
#include <pbrt/util/containers.h>
#include <pbrt/util/float.h>
#include <pbrt/util/math.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/vecmath.h>

#include <cstdint>
#include <cstring>
#include <map>
#include <memory>
#include <vector>

namespace pbrt {

// PixelFormat Definition
enum class PixelFormat { U256, Half, Float };

// PixelFormat Inline Functions
PBRT_CPU_GPU inline bool Is8Bit(PixelFormat format) {
    return format == PixelFormat::U256;
}
PBRT_CPU_GPU inline bool Is16Bit(PixelFormat format) {
    return format == PixelFormat::Half;
}
PBRT_CPU_GPU inline bool Is32Bit(PixelFormat format) {
    return format == PixelFormat::Float;
}

std::string ToString(PixelFormat format);

PBRT_CPU_GPU
int TexelBytes(PixelFormat format);

// ResampleWeight Definition
struct ResampleWeight {
    int firstPixel;
    Float weight[4];
};

// WrapMode Definitions
enum class WrapMode { Black, Clamp, Repeat, OctahedralSphere };
struct WrapMode2D {
    PBRT_CPU_GPU
    WrapMode2D(WrapMode w) : wrap{w, w} {}
    PBRT_CPU_GPU
    WrapMode2D(WrapMode x, WrapMode y) : wrap{x, y} {}

    pstd::array<WrapMode, 2> wrap;
};

inline pstd::optional<WrapMode> ParseWrapMode(const char *w) {
    if (!strcmp(w, "clamp"))
        return WrapMode::Clamp;
    else if (!strcmp(w, "repeat"))
        return WrapMode::Repeat;
    else if (!strcmp(w, "black"))
        return WrapMode::Black;
    else if (!strcmp(w, "octahedralsphere"))
        return WrapMode::OctahedralSphere;
    else
        return {};
}

inline std::string ToString(WrapMode mode) {
    switch (mode) {
    case WrapMode::Clamp:
        return "clamp";
    case WrapMode::Repeat:
        return "repeat";
    case WrapMode::Black:
        return "black";
    case WrapMode::OctahedralSphere:
        return "octahedralsphere";
    default:
        LOG_FATAL("Unhandled wrap mode");
        return nullptr;
    }
}

// Image Wrapping Inline Functions
PBRT_CPU_GPU inline bool RemapPixelCoords(Point2i *pp, Point2i resolution,
                                          WrapMode2D wrapMode);

PBRT_CPU_GPU inline bool RemapPixelCoords(Point2i *pp, Point2i resolution,
                                          WrapMode2D wrapMode) {
    Point2i &p = *pp;

    if (wrapMode.wrap[0] == WrapMode::OctahedralSphere) {
        CHECK(wrapMode.wrap[1] == WrapMode::OctahedralSphere);
        if (p[0] < 0) {
            p[0] = -p[0];                     // mirror across u = 0
            p[1] = resolution[1] - 1 - p[1];  // mirror across v = 0.5
        } else if (p[0] >= resolution[0]) {
            p[0] = 2 * resolution[0] - 1 - p[0];  // mirror across u = 1
            p[1] = resolution[1] - 1 - p[1];      // mirror across v = 0.5
        }

        if (p[1] < 0) {
            p[0] = resolution[0] - 1 - p[0];  // mirror across u = 0.5
            p[1] = -p[1];                     // mirror across v = 0;
        } else if (p[1] >= resolution[1]) {
            p[0] = resolution[0] - 1 - p[0];      // mirror across u = 0.5
            p[1] = 2 * resolution[1] - 1 - p[1];  // mirror across v = 1
        }

        // Bleh: things don't go as expected for 1x1 images.
        if (resolution[0] == 1)
            p[0] = 0;
        if (resolution[1] == 1)
            p[1] = 0;

        return true;
    }

    for (int c = 0; c < 2; ++c) {
        if (p[c] >= 0 && p[c] < resolution[c])
            // in bounds
            continue;

        switch (wrapMode.wrap[c]) {
        case WrapMode::Repeat:
            if ((resolution[c] & (resolution[c] - 1)) == 0)
                p[c] &= (resolution[c] - 1);
            else
                p[c] = Mod(p[c], resolution[c]);
            break;
        case WrapMode::Clamp:
            p[c] = Clamp(p[c], 0, resolution[c] - 1);
            break;
        case WrapMode::Black:
            return false;
        default:
            LOG_FATAL("Unhandled WrapMode mode");
        }
    }
    return true;
}

// ImageMetadata Definition
struct ImageMetadata {
    // ImageMetadata Public Methods
    const RGBColorSpace *GetColorSpace() const;
    std::string ToString() const;

    // ImageMetadata Public Members
    pstd::optional<float> renderTimeSeconds;
    pstd::optional<SquareMatrix<4>> cameraFromWorld, NDCFromWorld;
    pstd::optional<Bounds2i> pixelBounds;
    pstd::optional<Point2i> fullResolution;
    pstd::optional<int> samplesPerPixel;
    pstd::optional<float> MSE;
    pstd::optional<const RGBColorSpace *> colorSpace;
    std::map<std::string, std::string> strings;
    std::map<std::string, std::vector<std::string>> stringVectors;
};

struct ImageAndMetadata;

// ImageChannelDesc Definition
struct ImageChannelDesc {
    operator bool() const { return size() > 0; }

    size_t size() const { return offset.size(); }
    bool IsIdentity() const {
        for (size_t i = 0; i < offset.size(); ++i)
            if (offset[i] != i)
                return false;
        return true;
    }
    std::string ToString() const;

    InlinedVector<int, 4> offset;
};

// ImageChannelValues Definition
struct ImageChannelValues : public InlinedVector<Float, 4> {
    // ImageChannelValues() = default;
    explicit ImageChannelValues(size_t sz, Float v = {})
        : InlinedVector<Float, 4>(sz, v) {}

    operator Float() const {
        CHECK_EQ(1, size());
        return (*this)[0];
    }
    operator pstd::array<Float, 3>() const {
        CHECK_EQ(3, size());
        return {(*this)[0], (*this)[1], (*this)[2]};
    }

    Float MaxValue() const {
        Float m = (*this)[0];
        for (int i = 1; i < size(); ++i) {
            if (std::isnan((*this)[i]))
                return (*this)[i];
            m = std::max(m, (*this)[i]);
        }
        return m;
    }
    Float Average() const {
        Float sum = 0;
        for (int i = 0; i < size(); ++i)
            sum += (*this)[i];
        return sum / size();
    }

    std::string ToString() const;
};

// Image Definition
class Image {
  public:
    // Image Public Methods
    Image(Allocator alloc = {})
        : p8(alloc),
          p16(alloc),
          p32(alloc),
          format(PixelFormat::U256),
          resolution(0, 0) {}
    Image(pstd::vector<uint8_t> p8, Point2i resolution,
          pstd::span<const std::string> channels, ColorEncoding encoding);
    Image(pstd::vector<Half> p16, Point2i resolution,
          pstd::span<const std::string> channels);
    Image(pstd::vector<float> p32, Point2i resolution,
          pstd::span<const std::string> channels);

    Image(PixelFormat format, Point2i resolution,
          pstd::span<const std::string> channelNames, ColorEncoding encoding = nullptr,
          Allocator alloc = {});

    PBRT_CPU_GPU
    PixelFormat Format() const { return format; }
    PBRT_CPU_GPU
    Point2i Resolution() const { return resolution; }
    PBRT_CPU_GPU
    int NChannels() const { return channelNames.size(); }
    std::vector<std::string> ChannelNames() const;
    const ColorEncoding Encoding() const { return encoding; }
    PBRT_CPU_GPU
    int AlphaChannel() const { return alphaChannel; }

    PBRT_CPU_GPU
    operator bool() const { return resolution.x > 0 && resolution.y > 0; }

    PBRT_CPU_GPU
    size_t PixelOffset(Point2i p) const {
        DCHECK(InsideExclusive(p, Bounds2i({0, 0}, resolution)));
        return NChannels() * (p.y * resolution.x + p.x);
    }

    PBRT_CPU_GPU
    Float GetChannel(Point2i p, int c, WrapMode2D wrapMode = WrapMode::Clamp) const {
        // Remap provided pixel coordinates before reading channel
        if (!RemapPixelCoords(&p, resolution, wrapMode))
            return 0;

        switch (format) {
        case PixelFormat::U256: {  // Return _U256_-encoded pixel channel value
            uint8_t v = p8[PixelOffset(p) + c];
            if (c == alphaChannel)
                return v / Float(255);
            if (encoding.Is<sRGBColorEncoding>())
                return SRGB8ToLinear(v);
            if (encoding.Is<LinearColorEncoding>())
                return v / Float(255);
            Float r;
            encoding.ToLinear({&v, 1}, {&r, 1});
            return r;
        }
        case PixelFormat::Half: {  // Return _Half_-encoded pixel channel value
            return Float(p16[PixelOffset(p) + c]);
        }
        case PixelFormat::Float: {  // Return _Float_-encoded pixel channel value
            return p32[PixelOffset(p) + c];
        }
        default:
            LOG_FATAL("Unhandled PixelFormat");
            return 0;
        }
    }

    PBRT_CPU_GPU
    RGB GetRGBAtOffset(size_t offset) const {
        switch (format) {
        case PixelFormat::Float:
            return RGB(p32[offset], p32[offset + 1], p32[offset + 2]);
        case PixelFormat::Half:
            return RGB(Float(p16[offset]), Float(p16[offset + 1]),
                       Float(p16[offset + 2]));
        case PixelFormat::U256: {
            const uint8_t *px = &p8[offset];
            if (encoding.Is<sRGBColorEncoding>())
                return RGB(SRGB8ToLinear(px[0]), SRGB8ToLinear(px[1]),
                           SRGB8ToLinear(px[2]));
            if (encoding.Is<LinearColorEncoding>())
                return RGB(px[0] / Float(255), px[1] / Float(255), px[2] / Float(255));
            Float r[3];
            encoding.ToLinear({px, 3}, {r, 3});
            return RGB(r[0], r[1], r[2]);
        }
        default:
            LOG_FATAL("Unhandled PixelFormat");
            return RGB(0, 0, 0);
        }
    }

    PBRT_CPU_GPU
    RGB GetRGB(Point2i p, WrapMode2D wrapMode = WrapMode::Clamp) const {
        DCHECK_GE(NChannels(), 3);
        if (!RemapPixelCoords(&p, resolution, wrapMode))
            return RGB(0, 0, 0);
        return GetRGBAtOffset(PixelOffset(p));
    }

    PBRT_CPU_GPU
    RGB BilerpRGB(Point2f p, WrapMode2D wrapMode = WrapMode::Clamp) const {
        // Keep all four paths in the same non-fused order as v4's BilerpChannel.
        DCHECK_GE(NChannels(), 3);
        Float x = p[0] * resolution.x - 0.5f, y = p[1] * resolution.y - 0.5f;
        int xi = pstd::floor(x), yi = pstd::floor(y);
        Float dx = x - xi, dy = y - yi;
        Float omx = 1 - dx, omy = 1 - dy;
        Float w00 = omx * omy;
        Float w10 = dx * omy;
        Float w01 = omx * dy;
        Float w11 = dx * dy;

        if (wrapMode.wrap[0] == WrapMode::Repeat &&
            wrapMode.wrap[1] == WrapMode::Repeat &&
            (resolution.x & (resolution.x - 1)) == 0 &&
            (resolution.y & (resolution.y - 1)) == 0) {
            int mx = resolution.x - 1, my = resolution.y - 1;
            int x0 = xi & mx, x1 = (xi + 1) & mx;
            int y0 = yi & my, y1 = (yi + 1) & my;
            size_t nc = NChannels();
            size_t row0 = size_t(y0) * resolution.x;
            size_t row1 = size_t(y1) * resolution.x;
            size_t o00 = nc * (row0 + x0);
            size_t o10 = nc * (row0 + x1);
            size_t o01 = nc * (row1 + x0);
            size_t o11 = nc * (row1 + x1);
            RGB c00, c10, c01, c11;
            switch (format) {
            case PixelFormat::Float:
                c00 = RGB(p32[o00], p32[o00 + 1], p32[o00 + 2]);
                c10 = RGB(p32[o10], p32[o10 + 1], p32[o10 + 2]);
                c01 = RGB(p32[o01], p32[o01 + 1], p32[o01 + 2]);
                c11 = RGB(p32[o11], p32[o11 + 1], p32[o11 + 2]);
                break;
            case PixelFormat::Half:
                c00 = RGB(Float(p16[o00]), Float(p16[o00 + 1]), Float(p16[o00 + 2]));
                c10 = RGB(Float(p16[o10]), Float(p16[o10 + 1]), Float(p16[o10 + 2]));
                c01 = RGB(Float(p16[o01]), Float(p16[o01 + 1]), Float(p16[o01 + 2]));
                c11 = RGB(Float(p16[o11]), Float(p16[o11 + 1]), Float(p16[o11 + 2]));
                break;
            case PixelFormat::U256:
                if (encoding.Is<sRGBColorEncoding>()) {
                    c00 = RGB(SRGB8ToLinear(p8[o00]), SRGB8ToLinear(p8[o00 + 1]),
                              SRGB8ToLinear(p8[o00 + 2]));
                    c10 = RGB(SRGB8ToLinear(p8[o10]), SRGB8ToLinear(p8[o10 + 1]),
                              SRGB8ToLinear(p8[o10 + 2]));
                    c01 = RGB(SRGB8ToLinear(p8[o01]), SRGB8ToLinear(p8[o01 + 1]),
                              SRGB8ToLinear(p8[o01 + 2]));
                    c11 = RGB(SRGB8ToLinear(p8[o11]), SRGB8ToLinear(p8[o11 + 1]),
                              SRGB8ToLinear(p8[o11 + 2]));
                } else if (encoding.Is<LinearColorEncoding>()) {
                    c00 = RGB(p8[o00] / Float(255), p8[o00 + 1] / Float(255), p8[o00 + 2] / Float(255));
                    c10 = RGB(p8[o10] / Float(255), p8[o10 + 1] / Float(255), p8[o10 + 2] / Float(255));
                    c01 = RGB(p8[o01] / Float(255), p8[o01 + 1] / Float(255), p8[o01 + 2] / Float(255));
                    c11 = RGB(p8[o11] / Float(255), p8[o11 + 1] / Float(255), p8[o11 + 2] / Float(255));
                } else {
                    c00 = GetRGBAtOffset(o00);
                    c10 = GetRGBAtOffset(o10);
                    c01 = GetRGBAtOffset(o01);
                    c11 = GetRGBAtOffset(o11);
                }
                break;
            default:
                LOG_FATAL("Unhandled PixelFormat");
                return RGB(0, 0, 0);
            }
            return w00 * c00 + w10 * c10 + w01 * c01 + w11 * c11;
        }
        RGB c00 = GetRGB({xi, yi}, wrapMode);
        RGB c10 = GetRGB({xi + 1, yi}, wrapMode);
        RGB c01 = GetRGB({xi, yi + 1}, wrapMode);
        RGB c11 = GetRGB({xi + 1, yi + 1}, wrapMode);
        return w00 * c00 + w10 * c10 + w01 * c01 + w11 * c11;
    }

    PBRT_CPU_GPU
    RGB LookupNearestRGB(Point2f p, WrapMode2D wrapMode = WrapMode::Clamp) const {
        Point2i pi(p.x * resolution.x, p.y * resolution.y);
        return GetRGB(pi, wrapMode);
    }

    PBRT_CPU_GPU
    Float BilerpChannel(Point2f p, int c, WrapMode2D wrapMode = WrapMode::Clamp) const {
        // Compute discrete pixel coordinates and offsets for _p_
        Float x = p[0] * resolution.x - 0.5f, y = p[1] * resolution.y - 0.5f;
        int xi = pstd::floor(x), yi = pstd::floor(y);
        Float dx = x - xi, dy = y - yi;

        if (wrapMode.wrap[0] == WrapMode::Repeat &&
            wrapMode.wrap[1] == WrapMode::Repeat &&
            (resolution.x & (resolution.x - 1)) == 0 &&
            (resolution.y & (resolution.y - 1)) == 0) {
            int mx = resolution.x - 1, my = resolution.y - 1;
            int x0 = xi & mx, x1 = (xi + 1) & mx;
            int y0 = yi & my, y1 = (yi + 1) & my;
            size_t nc = NChannels();
            size_t row0 = size_t(y0) * resolution.x;
            size_t row1 = size_t(y1) * resolution.x;
            size_t o00 = nc * (row0 + x0) + c;
            size_t o10 = nc * (row0 + x1) + c;
            size_t o01 = nc * (row1 + x0) + c;
            size_t o11 = nc * (row1 + x1) + c;
            Float v0, v1, v2, v3;
            switch (format) {
            case PixelFormat::Float:
                v0 = p32[o00];
                v1 = p32[o10];
                v2 = p32[o01];
                v3 = p32[o11];
                break;
            case PixelFormat::Half:
                v0 = Float(p16[o00]);
                v1 = Float(p16[o10]);
                v2 = Float(p16[o01]);
                v3 = Float(p16[o11]);
                break;
            case PixelFormat::U256:
                if (c == alphaChannel || encoding.Is<LinearColorEncoding>()) {
                    v0 = p8[o00] / Float(255);
                    v1 = p8[o10] / Float(255);
                    v2 = p8[o01] / Float(255);
                    v3 = p8[o11] / Float(255);
                } else if (encoding.Is<sRGBColorEncoding>()) {
                    v0 = SRGB8ToLinear(p8[o00]);
                    v1 = SRGB8ToLinear(p8[o10]);
                    v2 = SRGB8ToLinear(p8[o01]);
                    v3 = SRGB8ToLinear(p8[o11]);
                } else {
                    uint8_t raw[4] = {p8[o00], p8[o10], p8[o01], p8[o11]};
                    Float lin[4];
                    encoding.ToLinear({raw, 4}, {lin, 4});
                    v0 = lin[0];
                    v1 = lin[1];
                    v2 = lin[2];
                    v3 = lin[3];
                }
                break;
            default:
                LOG_FATAL("Unhandled PixelFormat");
                return 0;
            }
            Float omx = 1 - dx, omy = 1 - dy;
            Float w00 = omx * omy, w10 = dx * omy, w01 = omx * dy, w11 = dx * dy;
            return w00 * v0 + w10 * v1 + w01 * v2 + w11 * v3;
        }

        // Load pixel channel values and return bilinearly interpolated value
        pstd::array<Float, 4> v = {GetChannel({xi, yi}, c, wrapMode),
                                   GetChannel({xi + 1, yi}, c, wrapMode),
                                   GetChannel({xi, yi + 1}, c, wrapMode),
                                   GetChannel({xi + 1, yi + 1}, c, wrapMode)};
        Float omx = 1 - dx, omy = 1 - dy;
        Float w00 = omx * omy, w10 = dx * omy, w01 = omx * dy, w11 = dx * dy;
        return w00 * v[0] + w10 * v[1] + w01 * v[2] + w11 * v[3];
    }

    PBRT_CPU_GPU
    void SetChannel(Point2i p, int c, Float value);

    ImageChannelValues GetChannels(Point2i p,
                                   WrapMode2D wrapMode = WrapMode::Clamp) const;

    ImageChannelDesc GetChannelDesc(pstd::span<const std::string> channels) const;

    ImageChannelDesc AllChannelsDesc() const {
        ImageChannelDesc desc;
        desc.offset.resize(NChannels());
        for (int i = 0; i < NChannels(); ++i)
            desc.offset[i] = i;
        return desc;
    }

    ImageChannelValues GetChannels(Point2i p, const ImageChannelDesc &desc,
                                   WrapMode2D wrapMode = WrapMode::Clamp) const;

    Image SelectChannels(const ImageChannelDesc &desc, Allocator alloc = {}) const;
    Image Crop(const Bounds2i &bounds, Allocator alloc = {}) const;

    void CopyRectOut(const Bounds2i &extent, pstd::span<float> buf,
                     WrapMode2D wrapMode = WrapMode::Clamp) const;
    void CopyRectIn(const Bounds2i &extent, pstd::span<const float> buf);

    ImageChannelValues Average(const ImageChannelDesc &desc) const;

    bool HasAnyInfinitePixels() const;
    bool HasAnyNaNPixels() const;

    ImageChannelValues MAE(const ImageChannelDesc &desc, const Image &ref,
                           Image *errorImage = nullptr) const;
    ImageChannelValues MSE(const ImageChannelDesc &desc, const Image &ref,
                           Image *mseImage = nullptr) const;
    ImageChannelValues MRSE(const ImageChannelDesc &desc, const Image &ref,
                            Image *mrseImage = nullptr) const;

    Image GaussianFilter(const ImageChannelDesc &desc, int halfWidth, Float sigma) const;

    template <typename F>
    Array2D<Float> GetSamplingDistribution(
        F dxdA, const Bounds2f &domain = Bounds2f(Point2f(0, 0), Point2f(1, 1)),
        Allocator alloc = {});
    Array2D<Float> GetSamplingDistribution() {
        return GetSamplingDistribution([](Point2f) { return Float(1); });
    }

    bool HasNonOpaqueAlpha() const;

    static ImageAndMetadata Read(std::string filename, Allocator alloc = {},
                                 ColorEncoding encoding = nullptr);
    // Canonical Y, YA, RGB or RGBA. Keep A only for non-opaque sources.
    static ImageAndMetadata ReadTexture(const std::string &filename, Allocator alloc,
                                        ColorEncoding encoding);

    bool Write(std::string name, const ImageMetadata &metadata = {}) const;
    void WriteOrExit(const std::string &name, const ImageMetadata &metadata = {}) const;

    Image ConvertToFormat(PixelFormat format, ColorEncoding encoding = nullptr) const;

    // TODO? provide an iterator to iterate over all pixels and channels?

    PBRT_CPU_GPU
    Float LookupNearestChannel(Point2f p, int c,
                               WrapMode2D wrapMode = WrapMode::Clamp) const {
        Point2i pi(p.x * resolution.x, p.y * resolution.y);
        return GetChannel(pi, c, wrapMode);
    }

    ImageChannelValues LookupNearest(Point2f p,
                                     WrapMode2D wrapMode = WrapMode::Clamp) const;
    ImageChannelValues LookupNearest(Point2f p, const ImageChannelDesc &desc,
                                     WrapMode2D wrapMode = WrapMode::Clamp) const;

    ImageChannelValues Bilerp(Point2f p, WrapMode2D wrapMode = WrapMode::Clamp) const;
    ImageChannelValues Bilerp(Point2f p, const ImageChannelDesc &desc,
                              WrapMode2D wrapMode = WrapMode::Clamp) const;

    void SetChannels(Point2i p, const ImageChannelValues &values);
    void SetChannels(Point2i p, pstd::span<const Float> values);
    void SetChannels(Point2i p, const ImageChannelDesc &desc,
                     pstd::span<const Float> values);

    Image FloatResizeUp(Point2i newResolution, WrapMode2D wrap) const;
    void FlipY();
    static pstd::vector<Image> GeneratePyramid(Image image, WrapMode2D wrapMode,
                                               Allocator alloc = {});

    std::vector<std::string> ChannelNames(const ImageChannelDesc &) const;

    PBRT_CPU_GPU
    size_t BytesUsed() const { return p8.size() + 2 * p16.size() + 4 * p32.size(); }

    PBRT_CPU_GPU
    const void *RawPointer(Point2i p) const {
        if (Is8Bit(format))
            return p8.data() + PixelOffset(p);
        if (Is16Bit(format))
            return p16.data() + PixelOffset(p);
        else {
            CHECK(Is32Bit(format));
            return p32.data() + PixelOffset(p);
        }
    }
    PBRT_CPU_GPU
    void *RawPointer(Point2i p) {
        return const_cast<void *>(((const Image *)this)->RawPointer(p));
    }

    Image JointBilateralFilter(const ImageChannelDesc &toFilter, int halfWidth,
                               const Float xySigma[2], const ImageChannelDesc &joint,
                               const ImageChannelValues &jointSigma) const;

    std::string ToString() const;

  private:
    // Image Private Methods
    static std::vector<ResampleWeight> ResampleWeights(int oldRes, int newRes);
    // Return an empty string on success, otherwise the reason for failure.
    // Let the caller decide whether a failed write is fatal.
    std::string WriteFile(const std::string &name, const ImageMetadata &metadata) const;
    std::string WriteEXR(const std::string &name, const ImageMetadata &metadata) const;
    std::string WritePFM(const std::string &name, const ImageMetadata &metadata) const;
    std::string WritePNG(const std::string &name, const ImageMetadata &metadata) const;
    std::string WriteQOI(const std::string &name, const ImageMetadata &metadata) const;

    std::unique_ptr<uint8_t[]> QuantizePixelsToU256(int *nOutOfGamut) const;
    void initAlphaChannel() {
        alphaChannel = -1;
        for (int i = 0; i < int(channelNames.size()); ++i) {
            if (channelNames[i] == "A") {
                alphaChannel = i;
                break;
            }
        }
    }

    // Image Private Members
    PixelFormat format;
    Point2i resolution;
    pstd::vector<std::string> channelNames;
    ColorEncoding encoding = nullptr;
    int alphaChannel = -1;
    pstd::vector<uint8_t> p8;
    pstd::vector<Half> p16;
    pstd::vector<float> p32;
};

// Image Inline Method Definitions
inline void Image::SetChannel(Point2i p, int c, Float value) {
    // CHECK(!IsNaN(value));
    if (IsNaN(value)) {
#ifndef PBRT_IS_GPU_CODE
        LOG_ERROR("NaN at pixel %d,%d comp %d", p.x, p.y, c);
#endif
        value = 0;
    }

    switch (format) {
    case PixelFormat::U256:
        if (c == alphaChannel)
            p8[PixelOffset(p) + c] = uint8_t(Clamp(value * 255.f + 0.5f, 0, 255));
        else
            encoding.FromLinear({&value, 1}, {&p8[PixelOffset(p) + c], 1});
        break;
    case PixelFormat::Half:
        p16[PixelOffset(p) + c] = Half(value);
        break;
    case PixelFormat::Float:
        p32[PixelOffset(p) + c] = value;
        break;
    default:
        LOG_FATAL("Unhandled PixelFormat in Image::SetChannel()");
    }
}

template <typename F>
inline Array2D<Float> Image::GetSamplingDistribution(F dxdA, const Bounds2f &domain,
                                                     Allocator alloc) {
    Array2D<Float> dist(resolution[0], resolution[1], alloc);
    ParallelFor(0, resolution[1], [&](int64_t y0, int64_t y1) {
        for (int y = y0; y < y1; ++y) {
            for (int x = 0; x < resolution[0]; ++x) {
                // This is noticeably better than MaxValue: discuss / show
                // example..
                Float value = GetChannels({x, y}).Average();

                // Assume Jacobian term is basically constant over the
                // region.
                Point2f p = domain.Lerp(
                    Point2f((x + .5f) / resolution[0], (y + .5f) / resolution[1]));
                dist(x, y) = value * dxdA(p);
            }
        }
    });
    return dist;
}

// ImageAndMetadata Definition
struct ImageAndMetadata {
    Image image;
    ImageMetadata metadata;
};

}  // namespace pbrt

#endif  // PBRT_UTIL_IMAGE_H
