// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/image.h>

#include <pbrt/util/bluenoise.h>
#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/error.h>
#include <pbrt/util/file.h>
#include <pbrt/util/math.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/string.h>

// No need, since we need to do our own file i/o to support UTF-8 filenames.
#define LODEPNG_NO_COMPILE_DISK
#include <lodepng/lodepng.h>

#ifndef PBRT_IS_GPU_CODE
#include <libdeflate.h>
#if defined(__SSSE3__)
#include <tmmintrin.h>
#endif
#endif

#ifndef PBRT_IS_GPU_CODE
// Work around conflict with "half".
#include <ImfChannelList.h>
#include <ImfChromaticitiesAttribute.h>
#include <ImfFloatAttribute.h>
#include <ImfFrameBuffer.h>
#include <ImfHeader.h>
#include <ImfInputFile.h>
#include <ImfIntAttribute.h>
#include <ImfMatrixAttribute.h>
#include <ImfOutputFile.h>
#include <ImfStdIO.h>
#include <ImfStringAttribute.h>
#include <ImfStringVectorAttribute.h>
#endif

#include <algorithm>
#include <cmath>
#include <fstream>
#include <numeric>

// use lodepng and get 16-bit.
#define STBI_NO_PNG
// too old school
#define STBI_NO_PIC
#define STBI_ASSERT CHECK
#define STBI_WINDOWS_UTF8
#include <stb/stb_image.h>

#define QOI_NO_STDIO
#define QOI_IMPLEMENTATION
#include <qoi/qoi.h>

namespace pbrt {

std::string ToString(PixelFormat format) {
    switch (format) {
    case PixelFormat::U256:
        return "U256";
    case PixelFormat::Half:
        return "Half";
    case PixelFormat::Float:
        return "Float";
    default:
        LOG_FATAL("Unhandled PixelFormat in FormatName()");
        return "";
    }
}

PBRT_CPU_GPU int TexelBytes(PixelFormat format) {
    switch (format) {
    case PixelFormat::U256:
        return 1;
    case PixelFormat::Half:
        return 2;
    case PixelFormat::Float:
        return 4;
    default:
        LOG_FATAL("Unhandled PixelFormat in TexelBytes()");
        return 0;
    }
}

std::string ImageChannelValues::ToString() const {
    return StringPrintf("[ ImageChannelValues %s ]", ((InlinedVector<Float, 4> &)*this));
}

std::string ImageChannelDesc::ToString() const {
    return StringPrintf("[ ImageChannelDesc offset: %s ]", offset);
}

std::string ImageMetadata::ToString() const {
    return StringPrintf("[ ImageMetadata renderTimeSeconds: %s cameraFromWorld: %s "
                        "NDCFromWorld: %s pixelBounds: %s fullResolution: %s "
                        "samplesPerPixel: %s MSE: %s colorSpace: %s ]",
                        renderTimeSeconds, cameraFromWorld, NDCFromWorld, pixelBounds,
                        fullResolution, samplesPerPixel, MSE, colorSpace);
}

const RGBColorSpace *ImageMetadata::GetColorSpace() const {
    if (colorSpace && *colorSpace)
        return *colorSpace;
    return RGBColorSpace::sRGB;
}

template <typename Black, typename F>
void ForExtent(const Bounds2i &extent, WrapMode2D wrapMode, const Image &image,
               Black black, F op) {
    CHECK_LT(extent.pMin.x, extent.pMax.x);
    CHECK_LT(extent.pMin.y, extent.pMax.y);

    int nx = extent.pMax[0] - extent.pMin[0];
    int nc = image.NChannels();
    if (Intersect(extent, Bounds2i({0, 0}, image.Resolution())) == extent) {
        // All in bounds
        for (int y = extent.pMin[1]; y < extent.pMax[1]; ++y) {
            int offset = image.PixelOffset({extent.pMin[0], y});
            for (int x = 0; x < nx; ++x)
                for (int c = 0; c < nc; ++c)
                    op(offset++);
        }
    } else {
        for (int y = extent.pMin[1]; y < extent.pMax[1]; ++y) {
            for (int x = 0; x < nx; ++x) {
                Point2i p(extent.pMin[0] + x, y);
                if (!RemapPixelCoords(&p, image.Resolution(), wrapMode)) {
                    // A resampling footprint can extend beyond a black border.
                    black(nc);
                    continue;
                }
                int offset = image.PixelOffset(p);
                for (int c = 0; c < nc; ++c)
                    op(offset++);
            }
        }
    }
}

// Image Method Definitions
bool Image::HasAnyInfinitePixels() const {
    if (format == PixelFormat::U256)
        return false;

    for (int y = 0; y < resolution.y; ++y)
        for (int x = 0; x < resolution.x; ++x)
            for (int c = 0; c < NChannels(); ++c)
                if (IsInf(GetChannel({x, y}, c)))
                    return true;
    return false;
}

bool Image::HasAnyNaNPixels() const {
    if (format == PixelFormat::U256)
        return false;

    for (int y = 0; y < resolution.y; ++y)
        for (int x = 0; x < resolution.x; ++x)
            for (int c = 0; c < NChannels(); ++c)
                if (IsNaN(GetChannel({x, y}, c)))
                    return true;
    return false;
}

Image Image::GaussianFilter(const ImageChannelDesc &desc, int halfWidth,
                            Float sigma) const {
    // Compute filter weights
    std::vector<Float> wts(2 * halfWidth + 1, Float(0));
    for (int d = 0; d < 2 * halfWidth + 1; ++d)
        wts[d] = Gaussian(d - halfWidth, 0, sigma);

    // Normalize weights
    Float wtSum = std::accumulate(wts.begin(), wts.end(), Float(0));
    for (Float &w : wts)
        w /= wtSum;

    // Separable blur; first blur in x into blurx, selecting out the
    // desired channels along the way.
    Image blurx(PixelFormat::Float, resolution, ChannelNames(desc));
    int nc = desc.size();
    ParallelFor(0, resolution.y, [&](int64_t y0, int64_t y1) {
        for (int y = y0; y < y1; ++y) {
            for (int x = 0; x < resolution.x; ++x) {
                ImageChannelValues result(desc.size());
                for (int r = -halfWidth; r <= halfWidth; ++r) {
                    ImageChannelValues cv = GetChannels({x + r, y}, desc);
                    for (int c = 0; c < nc; ++c)
                        result[c] += wts[r + halfWidth] * cv[c];
                }
                blurx.SetChannels({x, y}, result);
            }
        }
    });

    // Now blur in y from blur x to the result; blurx has just the
    // channels we want already.
    Image blury(PixelFormat::Float, resolution, ChannelNames(desc));
    ParallelFor(0, resolution.y, [&](int64_t y0, int64_t y1) {
        for (int y = y0; y < y1; ++y) {
            for (int x = 0; x < resolution.x; ++x) {
                ImageChannelValues result(desc.size());
                for (int r = -halfWidth; r <= halfWidth; ++r) {
                    ImageChannelValues cv = blurx.GetChannels({x, y + r});
                    for (int c = 0; c < nc; ++c)
                        result[c] += wts[r + halfWidth] * cv[c];
                }
                blury.SetChannels({x, y}, result);
            }
        }
    });
    return blury;
}

std::vector<ResampleWeight> Image::ResampleWeights(int oldRes, int newRes) {
    CHECK_GE(newRes, oldRes);
    std::vector<ResampleWeight> wt(newRes);
    Float filterRadius = 2, tau = 2;
    for (int i = 0; i < newRes; ++i) {
        // Compute image resampling weights for _i_th pixel
        Float center = (i + .5f) * oldRes / newRes;
        wt[i].firstPixel = pstd::floor((center - filterRadius) + 0.5f);
        for (int j = 0; j < 4; ++j) {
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

Image Image::FloatResizeUp(Point2i newRes, WrapMode2D wrapMode) const {
    CHECK_GE(newRes.x, resolution.x);
    CHECK_GE(newRes.y, resolution.y);
    Image resampledImage(PixelFormat::Float, newRes, channelNames);
    // Compute $x$ and $y$ resampling weights for image resizing
    std::vector<ResampleWeight> xWeights, yWeights;
    xWeights = ResampleWeights(resolution[0], newRes[0]);
    yWeights = ResampleWeights(resolution[1], newRes[1]);

    // Resize image in parallel, working by tiles
    ParallelFor2D(Bounds2i({0, 0}, newRes), [&](Bounds2i outExtent) {
        // Determine extent in source image and copy pixel values to _inBuf_
        Bounds2i inExtent(Point2i(xWeights[outExtent.pMin.x].firstPixel,
                                  yWeights[outExtent.pMin.y].firstPixel),
                          Point2i(xWeights[outExtent.pMax.x - 1].firstPixel + 4,
                                  yWeights[outExtent.pMax.y - 1].firstPixel + 4));
        std::vector<float> inBuf(NChannels() * inExtent.Area());
        CopyRectOut(inExtent, pstd::span<float>(inBuf), wrapMode);

        // Resize image in the $x$ dimension
        // Compute image extents and allocate _xBuf_
        int nxOut = outExtent.pMax.x - outExtent.pMin.x;
        int nyOut = outExtent.pMax.y - outExtent.pMin.y;
        int nxIn = inExtent.pMax.x - inExtent.pMin.x;
        int nyIn = inExtent.pMax.y - inExtent.pMin.y;
        std::vector<float> xBuf(NChannels() * nyIn * nxOut);

        int xBufOffset = 0;
        for (int yOut = inExtent.pMin.y; yOut < inExtent.pMax.y; ++yOut) {
            for (int xOut = outExtent.pMin.x; xOut < outExtent.pMax.x; ++xOut) {
                // Resample image pixel _(xOut, yOut)_
                DCHECK(xOut >= 0 && xOut < xWeights.size());
                const ResampleWeight &rsw = xWeights[xOut];
                // Compute _inOffset_ into _inBuf_ for _(xOut, yOut)_
                // w.r.t. inBuf
                int xIn = rsw.firstPixel - inExtent.pMin.x;
                DCHECK_GE(xIn, 0);
                DCHECK_LT(xIn + 3, nxIn);
                int yIn = yOut - inExtent.pMin.y;
                int inOffset = NChannels() * (xIn + yIn * nxIn);
                DCHECK_GE(inOffset, 0);
                DCHECK_LT(inOffset + 3 * NChannels(), inBuf.size());

                for (int c = 0; c < NChannels(); ++c, ++xBufOffset, ++inOffset)
                    xBuf[xBufOffset] = rsw.weight[0] * inBuf[inOffset] +
                                       rsw.weight[1] * inBuf[inOffset + NChannels()] +
                                       rsw.weight[2] * inBuf[inOffset + 2 * NChannels()] +
                                       rsw.weight[3] * inBuf[inOffset + 3 * NChannels()];
            }
        }

        // Resize image in the $y$ dimension
        std::vector<float> outBuf(NChannels() * nxOut * nyOut);
        for (int x = 0; x < nxOut; ++x) {
            for (int y = 0; y < nyOut; ++y) {
                int yOut = y + outExtent[0][1];
                DCHECK(yOut >= 0 && yOut < yWeights.size());
                const ResampleWeight &rsw = yWeights[yOut];

                DCHECK_GE(rsw.firstPixel - inExtent[0][1], 0);
                int xBufOffset =
                    NChannels() * (x + nxOut * (rsw.firstPixel - inExtent[0][1]));
                DCHECK_GE(xBufOffset, 0);
                int step = NChannels() * nxOut;
                DCHECK_LT(xBufOffset + 3 * step, xBuf.size());

                int outOffset = NChannels() * (x + y * nxOut);
                for (int c = 0; c < NChannels(); ++c, ++outOffset, ++xBufOffset)
                    outBuf[outOffset] =
                        std::max<Float>(0, (rsw.weight[0] * xBuf[xBufOffset] +
                                            rsw.weight[1] * xBuf[xBufOffset + step] +
                                            rsw.weight[2] * xBuf[xBufOffset + 2 * step] +
                                            rsw.weight[3] * xBuf[xBufOffset + 3 * step]));
            }
        }

        // Copy resampled image pixels out into _resampledImage_
        resampledImage.CopyRectIn(outExtent, outBuf);
    });

    return resampledImage;
}

pstd::vector<Image> Image::GeneratePyramid(Image image, WrapMode2D wrapMode,
                                           Allocator alloc) {
    PixelFormat origFormat = image.format;
    int nChannels = image.NChannels();
    ColorEncoding origEncoding = image.encoding;

    int nLevels = 1 + Log2Int(std::max(RoundUpPow2(image.resolution[0]),
                                       RoundUpPow2(image.resolution[1])));
    pstd::vector<Image> pyramid(alloc);
    pyramid.reserve(nLevels);

    bool isPow2 =
        IsPowerOf2(image.resolution[0]) && IsPowerOf2(image.resolution[1]);

    int startLevel = 0;
    if (isPow2) {
        // Keep the original level in all modes, including custom gamma
        // encodings whose inverse lookup table loses dark color codes.
        if ((origFormat == PixelFormat::U256 && image.p8.get_allocator() == alloc) ||
            (origFormat == PixelFormat::Half && image.p16.get_allocator() == alloc) ||
            (origFormat == PixelFormat::Float && image.p32.get_allocator() == alloc)) {
            pyramid.push_back(std::move(image));
        } else {
            Image dst(origFormat, image.resolution, image.channelNames, origEncoding,
                      alloc);
            if (origFormat == PixelFormat::U256)
                std::memcpy(dst.p8.data(), image.p8.data(), image.p8.size());
            else if (origFormat == PixelFormat::Half)
                std::memcpy(dst.p16.data(), image.p16.data(),
                            image.p16.size() * sizeof(Half));
            else
                std::memcpy(dst.p32.data(), image.p32.data(),
                            image.p32.size() * sizeof(float));
            pyramid.push_back(std::move(dst));
        }

        if (nLevels == 1)
            return pyramid;

        // Directly downsample level 0 (U256/Half/Float) into level 1 Float in parallel
        const Image &lvl0 = pyramid[0];
        Point2i res0 = lvl0.resolution;
        Point2i nextResolution(std::max(1, res0[0] / 2), std::max(1, res0[1] / 2));
        Image nextImage(PixelFormat::Float, nextResolution, lvl0.channelNames,
                        origEncoding);

        int srcDeltas[4] = {0, nChannels, nChannels * res0[0],
                            nChannels * (res0[0] + 1)};
        if (res0[0] == 1) {
            srcDeltas[1] = 0;
            srcDeltas[3] -= nChannels;
        }
        if (res0[1] == 1) {
            srcDeltas[2] = 0;
            srcDeltas[3] -= nChannels * res0[0];
        }
        int d1 = srcDeltas[1], d2 = srcDeltas[2], d3 = srcDeltas[3];

        auto runRows = [](int width, int height, auto &&fn) {
            if (size_t(width) * size_t(height) >= 16384 && height >= 4)
                ParallelFor(0, height, fn);
            else
                for (int64_t y = 0; y < height; ++y)
                    fn(y);
        };

        if (origFormat == PixelFormat::U256) {
            // The unfused path first decodes *each* channel into a float image.
            // Adding alpha bytes before normalization or summing in double can
            // change the rounded texel, even several levels further down.
            uint8_t index[256];
            Float decoded[256];
            float color[256], alpha[256];
            for (int i = 0; i < 256; ++i)
                index[i] = uint8_t(i);
            origEncoding.ToLinear({index, 256}, {decoded, 256});
            for (int i = 0; i < 256; ++i) {
                color[i] = float(decoded[i]);
                alpha[i] = i / 255.f;
            }
            const uint8_t *src = lvl0.p8.data();
            float *dst = nextImage.p32.data();
            int alphaCh = lvl0.alphaChannel;
            runRows(nextResolution[0], nextResolution[1], [&](int64_t y) {
                size_t srcOffset = lvl0.PixelOffset(Point2i(0, 2 * int(y)));
                size_t nextOffset = nextImage.PixelOffset(Point2i(0, int(y)));
                for (int x = 0; x < nextResolution[0]; ++x, srcOffset += nChannels)
                    for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset) {
                        const float *lut = c == alphaCh ? alpha : color;
                        dst[nextOffset] =
                            (lut[src[srcOffset]] + lut[src[srcOffset + d1]] +
                             lut[src[srcOffset + d2]] + lut[src[srcOffset + d3]]) /
                            4;
                    }
            });
        } else if (origFormat == PixelFormat::Half) {
            const Half *src = lvl0.p16.data();
            float *dst = nextImage.p32.data();
            runRows(nextResolution[0], nextResolution[1], [&](int64_t y) {
                size_t srcOffset = lvl0.PixelOffset(Point2i(0, 2 * int(y)));
                size_t nextOffset = nextImage.PixelOffset(Point2i(0, int(y)));
                for (int x = 0; x < nextResolution[0]; ++x, srcOffset += nChannels)
                    for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset)
                        dst[nextOffset] =
                            (float(src[srcOffset]) + float(src[srcOffset + d1]) +
                             float(src[srcOffset + d2]) + float(src[srcOffset + d3])) /
                            4;
            });
        } else {
            const float *src = lvl0.p32.data();
            float *dst = nextImage.p32.data();
            runRows(nextResolution[0], nextResolution[1], [&](int64_t y) {
                size_t srcOffset = lvl0.PixelOffset(Point2i(0, 2 * int(y)));
                size_t nextOffset = nextImage.PixelOffset(Point2i(0, int(y)));
                for (int x = 0; x < nextResolution[0]; ++x, srcOffset += nChannels)
                    for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset)
                        dst[nextOffset] =
                            (src[srcOffset] + src[srcOffset + d1] + src[srcOffset + d2] +
                             src[srcOffset + d3]) /
                            4;
            });
        }

        image = std::move(nextImage);
        startLevel = 1;
    } else {
        // Prepare _image_ for building pyramid
        image = image.FloatResizeUp(
            Point2i(RoundUpPow2(image.resolution[0]), RoundUpPow2(image.resolution[1])),
            wrapMode);
    }
    CHECK(Is32Bit(image.format));

    // Initialize remaining levels of pyramid from _image_
    for (int i = startLevel; i < nLevels - 1; ++i) {
        // Initialize $i+1$st level from $i$th level and copy $i$th into pyramid
        pyramid.push_back(
            Image(origFormat, image.resolution, image.channelNames, origEncoding, alloc));
        // Initialize _nextImage_ for $i+1$st level
        Point2i nextResolution(std::max(1, image.resolution[0] / 2),
                               std::max(1, image.resolution[1] / 2));
        Image nextImage(image.format, nextResolution, image.channelNames, origEncoding);

        // Compute offsets from pixels to the 4 pixels used for downsampling
        int srcDeltas[4] = {0, nChannels, nChannels * image.resolution[0],
                            nChannels * (image.resolution[0] + 1)};
        if (image.resolution[0] == 1) {
            srcDeltas[1] = 0;
            srcDeltas[3] -= nChannels;
        }
        if (image.resolution[1] == 1) {
            srcDeltas[2] = 0;
            srcDeltas[3] -= nChannels * image.resolution[0];
        }

        // Downsample _image_ to create next level and update _pyramid_
        auto downsampleRow = [&](int64_t y) {
            // Loop over pixels in scanline $y$ and downsample for the next pyramid level
            int srcOffset = image.PixelOffset(Point2i(0, 2 * int(y)));
            int nextOffset = nextImage.PixelOffset(Point2i(0, int(y)));
            for (int x = 0; x < nextResolution[0]; ++x, srcOffset += nChannels)
                for (int c = 0; c < nChannels; ++c, ++srcOffset, ++nextOffset)
                    nextImage.p32[nextOffset] =
                        (image.p32[srcOffset] + image.p32[srcOffset + srcDeltas[1]] +
                         image.p32[srcOffset + srcDeltas[2]] +
                         image.p32[srcOffset + srcDeltas[3]]) /
                        4;

            // Copy two scanlines from _image_ out to its pyramid level
            int yStart = 2 * y;
            int yEnd = std::min(2 * int(y) + 2, image.resolution[1]);
            int offset = image.PixelOffset({0, yStart});
            size_t count = (yEnd - yStart) * nChannels * image.resolution[0];
            pyramid[i].CopyRectIn(
                Bounds2i({0, yStart}, {image.resolution[0], yEnd}),
                pstd::span<const float>(image.p32.data() + offset, count));
        };
        if (size_t(nextResolution[0]) * size_t(nextResolution[1]) >= 16384 &&
            nextResolution[1] >= 4)
            ParallelFor(0, nextResolution[1], downsampleRow);
        else
            for (int64_t y = 0; y < nextResolution[1]; ++y)
                downsampleRow(y);
        image = std::move(nextImage);
    }

    // Initialize top level of pyramid and return it
    CHECK(image.resolution[0] == 1 && image.resolution[1] == 1);
    pyramid.push_back(Image(origFormat, {1, 1}, image.channelNames, origEncoding, alloc));
    pyramid[nLevels - 1].CopyRectIn(Bounds2i({0, 0}, {1, 1}),
                                    pstd::span<const float>(image.p32.data(), nChannels));
    return pyramid;
}

Image::Image(PixelFormat format, Point2i resolution,
             pstd::span<const std::string> channels, ColorEncoding encoding,
             Allocator alloc)
    : format(format),
      resolution(resolution),
      channelNames(channels.begin(), channels.end()),
      encoding(encoding),
      p8(alloc),
      p16(alloc),
      p32(alloc) {
    if (Is8Bit(format)) {
        p8.resize(NChannels() * size_t(resolution[0]) * size_t(resolution[1]));
        CHECK(encoding);
    } else if (Is16Bit(format))
        p16.resize(NChannels() * size_t(resolution[0]) * size_t(resolution[1]));
    else if (Is32Bit(format))
        p32.resize(NChannels() * size_t(resolution[0]) * size_t(resolution[1]));
    else
        LOG_FATAL("Unhandled format in Image::Image()");
    initAlphaChannel();
}

bool Image::HasNonOpaqueAlpha() const {
    if (alphaChannel < 0)
        return false;
    int nc = NChannels();
    // Decide once for the source, before resampling or reducing the pyramid.
    size_t count = size_t(resolution.x) * resolution.y * nc;
    auto hasTransparency = [&](const auto &pixels, Float opaque) {
        for (size_t i = alphaChannel; i < count; i += nc)
            if (Float(pixels[i]) != opaque)
                return true;
        return false;
    };
    if (format == PixelFormat::U256)
        return hasTransparency(p8, 255);
    if (format == PixelFormat::Half)
        return hasTransparency(p16, 1);
    return hasTransparency(p32, 1);
}

ImageChannelDesc Image::GetChannelDesc(
    pstd::span<const std::string> requestedChannels) const {
    ImageChannelDesc desc;
    desc.offset.resize(requestedChannels.size());
    for (size_t i = 0; i < requestedChannels.size(); ++i) {
        size_t j;
        for (j = 0; j < channelNames.size(); ++j)
            if (requestedChannels[i] == channelNames[j]) {
                desc.offset[i] = j;
                break;
            }
        if (j == channelNames.size())
            return {};
    }

    return desc;
}

ImageChannelValues Image::GetChannels(Point2i p, const ImageChannelDesc &desc,
                                      WrapMode2D wrapMode) const {
    ImageChannelValues cv(desc.offset.size(), Float(0));
    if (!RemapPixelCoords(&p, resolution, wrapMode))
        return cv;

    size_t pixelOffset = PixelOffset(p);
    switch (format) {
    case PixelFormat::U256: {
        for (int i = 0; i < desc.offset.size(); ++i) {
            if (desc.offset[i] == alphaChannel)
                cv[i] = p8[pixelOffset + desc.offset[i]] / Float(255);
            else
                encoding.ToLinear({&p8[pixelOffset + desc.offset[i]], 1}, {&cv[i], 1});
        }
        break;
    }
    case PixelFormat::Half: {
        for (int i = 0; i < desc.offset.size(); ++i)
            cv[i] = Float(p16[pixelOffset + desc.offset[i]]);
        break;
    }
    case PixelFormat::Float: {
        for (int i = 0; i < desc.offset.size(); ++i)
            cv[i] = p32[pixelOffset + desc.offset[i]];
        break;
    }
    default:
        LOG_FATAL("Unhandled PixelFormat");
    }

    return cv;
}

void Image::SetChannels(Point2i p, const ImageChannelDesc &desc,
                        pstd::span<const Float> values) {
    CHECK_LE(values.size(), NChannels());
    for (size_t i = 0; i < values.size(); ++i)
        SetChannel(p, desc.offset[i], values[i]);
}

Image::Image(pstd::vector<uint8_t> p8c, Point2i resolution,
             pstd::span<const std::string> channels, ColorEncoding encoding)
    : format(PixelFormat::U256),
      resolution(resolution),
      channelNames(channels.begin(), channels.end()),
      encoding(encoding),
      p8(std::move(p8c)) {
    CHECK_EQ(p8.size(), NChannels() * resolution[0] * resolution[1]);
    initAlphaChannel();
}

Image::Image(pstd::vector<Half> p16c, Point2i resolution,
             pstd::span<const std::string> channels)
    : format(PixelFormat::Half),
      resolution(resolution),
      channelNames(channels.begin(), channels.end()),
      p16(std::move(p16c)) {
    CHECK_EQ(p16.size(), NChannels() * resolution[0] * resolution[1]);
    CHECK(Is16Bit(format));
    initAlphaChannel();
}

Image::Image(pstd::vector<float> p32c, Point2i resolution,
             pstd::span<const std::string> channels)
    : format(PixelFormat::Float),
      resolution(resolution),
      channelNames(channels.begin(), channels.end()),
      p32(std::move(p32c)) {
    CHECK_EQ(p32.size(), NChannels() * resolution[0] * resolution[1]);
    CHECK(Is32Bit(format));
    initAlphaChannel();
}

Image Image::ConvertToFormat(PixelFormat newFormat, ColorEncoding newEncoding) const {
    if (newFormat == format)
        return *this;

    Image newImage(newFormat, resolution, channelNames, newEncoding);
    size_t rowValues = size_t(resolution.x) * size_t(NChannels());
    size_t totalValues = rowValues * size_t(resolution.y);
    if (totalValues == 0)
        return newImage;

    auto runRows = [&](auto fn) {
        if (totalValues >= 4096 && resolution.y > 1) {
            ParallelFor(0, resolution.y, [&](int64_t y0, int64_t y1) {
                fn(size_t(y0) * rowValues, size_t(y1) * rowValues);
            });
        } else {
            fn(size_t(0), totalValues);
        }
    };

    if (format == PixelFormat::U256 && newFormat == PixelFormat::Float) {
        const uint8_t *src = p8.data();
        float *dst = newImage.p32.data();
        if (this->encoding.Is<sRGBColorEncoding>()) {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i)
                    dst[i] = SRGB8ToLinear(src[i]);
            });
        } else if (this->encoding.Is<LinearColorEncoding>()) {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i)
                    dst[i] = src[i] / 255.f;
            });
        } else {
            Float lut[256];
            uint8_t idx[256];
            for (int v = 0; v < 256; ++v)
                idx[v] = uint8_t(v);
            this->encoding.ToLinear({idx, 256}, {lut, 256});
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i)
                    dst[i] = float(lut[src[i]]);
            });
        }
        if (alphaChannel >= 0) {
            int nc = NChannels();
            int ac = alphaChannel;
            runRows([&](size_t b, size_t e) {
                for (size_t i = b + ac; i < e; i += nc)
                    dst[i] = src[i] / 255.f;
            });
        }
        return newImage;
    }

    if (format == PixelFormat::U256 && newFormat == PixelFormat::Half) {
        const uint8_t *src = p8.data();
        Half *dst = newImage.p16.data();
        Half lut[256];
        if (this->encoding.Is<sRGBColorEncoding>()) {
            for (int v = 0; v < 256; ++v)
                lut[v] = Half(SRGB8ToLinear(uint8_t(v)));
        } else if (this->encoding.Is<LinearColorEncoding>()) {
            for (int v = 0; v < 256; ++v)
                lut[v] = Half(v / 255.f);
        } else {
            Float flt[256];
            uint8_t idx[256];
            for (int v = 0; v < 256; ++v)
                idx[v] = uint8_t(v);
            this->encoding.ToLinear({idx, 256}, {flt, 256});
            for (int v = 0; v < 256; ++v)
                lut[v] = Half(flt[v]);
        }
        runRows([&](size_t b, size_t e) {
            for (size_t i = b; i < e; ++i)
                dst[i] = lut[src[i]];
        });
        if (alphaChannel >= 0) {
            int nc = NChannels();
            int ac = alphaChannel;
            runRows([&](size_t b, size_t e) {
                for (size_t i = b + ac; i < e; i += nc)
                    dst[i] = Half(src[i] / 255.f);
            });
        }
        return newImage;
    }

    if (format == PixelFormat::Half && newFormat == PixelFormat::Float) {
        const Half *src = p16.data();
        float *dst = newImage.p32.data();
        runRows([&](size_t b, size_t e) {
            for (size_t i = b; i < e; ++i)
                dst[i] = IsNaN(Float(src[i])) ? 0.f : float(src[i]);
        });
        return newImage;
    }

    if (format == PixelFormat::Float && newFormat == PixelFormat::Half) {
        const float *src = p32.data();
        Half *dst = newImage.p16.data();
        runRows([&](size_t b, size_t e) {
            for (size_t i = b; i < e; ++i)
                dst[i] = Half(IsNaN(src[i]) ? 0.f : src[i]);
        });
        return newImage;
    }

    if (format == PixelFormat::Float && newFormat == PixelFormat::U256) {
        const float *src = p32.data();
        uint8_t *dst = newImage.p8.data();
        if (newEncoding.Is<sRGBColorEncoding>()) {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i) {
                    Float v = IsNaN(src[i]) ? Float(0) : Float(src[i]);
                    dst[i] = LinearToSRGB8(v);
                }
            });
        } else if (newEncoding.Is<LinearColorEncoding>()) {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i) {
                    Float v = IsNaN(src[i]) ? Float(0) : Float(src[i]);
                    dst[i] = uint8_t(Clamp(v * 255.f + 0.5f, 0, 255));
                }
            });
        } else {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i) {
                    Float v = IsNaN(src[i]) ? Float(0) : Float(src[i]);
                    newEncoding.FromLinear({&v, 1}, {&dst[i], 1});
                }
            });
        }
        if (alphaChannel >= 0) {
            int nc = NChannels();
            int ac = alphaChannel;
            runRows([&](size_t b, size_t e) {
                for (size_t i = b + ac; i < e; i += nc) {
                    Float v = IsNaN(src[i]) ? Float(0) : Float(src[i]);
                    dst[i] = uint8_t(Clamp(v * 255.f + 0.5f, 0, 255));
                }
            });
        }
        return newImage;
    }

    if (format == PixelFormat::Half && newFormat == PixelFormat::U256) {
        const Half *src = p16.data();
        uint8_t *dst = newImage.p8.data();
        if (newEncoding.Is<sRGBColorEncoding>()) {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i) {
                    Float v = Float(src[i]);
                    if (IsNaN(v))
                        v = 0;
                    dst[i] = LinearToSRGB8(v);
                }
            });
        } else if (newEncoding.Is<LinearColorEncoding>()) {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i) {
                    Float v = Float(src[i]);
                    if (IsNaN(v))
                        v = 0;
                    dst[i] = uint8_t(Clamp(v * 255.f + 0.5f, 0, 255));
                }
            });
        } else {
            runRows([&](size_t b, size_t e) {
                for (size_t i = b; i < e; ++i) {
                    Float v = Float(src[i]);
                    if (IsNaN(v))
                        v = 0;
                    newEncoding.FromLinear({&v, 1}, {&dst[i], 1});
                }
            });
        }
        if (alphaChannel >= 0) {
            int nc = NChannels();
            int ac = alphaChannel;
            runRows([&](size_t b, size_t e) {
                for (size_t i = b + ac; i < e; i += nc) {
                    Float v = Float(src[i]);
                    if (IsNaN(v))
                        v = 0;
                    dst[i] = uint8_t(Clamp(v * 255.f + 0.5f, 0, 255));
                }
            });
        }
        return newImage;
    }

    for (int y = 0; y < resolution.y; ++y)
        for (int x = 0; x < resolution.x; ++x)
            for (int c = 0; c < NChannels(); ++c)
                newImage.SetChannel({x, y}, c, GetChannel({x, y}, c));
    return newImage;
}

ImageChannelValues Image::GetChannels(Point2i p, WrapMode2D wrapMode) const {
    ImageChannelValues cv(NChannels(), Float(0));
    if (!RemapPixelCoords(&p, resolution, wrapMode))
        return cv;

    size_t pixelOffset = PixelOffset(p);
    switch (format) {
    case PixelFormat::U256: {
        encoding.ToLinear({&p8[pixelOffset], size_t(NChannels())},
                          {&cv[0], size_t(NChannels())});
        if (alphaChannel >= 0)
            cv[alphaChannel] = p8[pixelOffset + alphaChannel] / Float(255);
        break;
    }
    case PixelFormat::Half: {
        for (int i = 0; i < NChannels(); ++i)
            cv[i] = Float(p16[pixelOffset + i]);
        break;
    }
    case PixelFormat::Float: {
        for (int i = 0; i < NChannels(); ++i)
            cv[i] = p32[pixelOffset + i];
        break;
    }
    default:
        LOG_FATAL("Unhandled PixelFormat");
    }

    return cv;
}

std::vector<std::string> Image::ChannelNames() const {
    return {channelNames.begin(), channelNames.end()};
}

std::vector<std::string> Image::ChannelNames(const ImageChannelDesc &desc) const {
    std::vector<std::string> names;
    for (int i = 0; i < desc.size(); ++i)
        names.push_back(channelNames[desc.offset[i]]);
    return names;
}

ImageChannelValues Image::MAE(const ImageChannelDesc &desc, const Image &ref,
                              Image *errorImage) const {
    std::vector<double> sumError(desc.size(), 0.);

    ImageChannelDesc refDesc = ref.GetChannelDesc(ChannelNames(desc));
    CHECK((bool)refDesc);
    CHECK_EQ(Resolution(), ref.Resolution());

    if (errorImage)
        *errorImage = Image(PixelFormat::Float, Resolution(), ChannelNames());

    for (int y = 0; y < Resolution().y; ++y)
        for (int x = 0; x < Resolution().x; ++x) {
            ImageChannelValues v = GetChannels({x, y}, desc);
            ImageChannelValues vref = ref.GetChannels({x, y}, refDesc);

            for (int c = 0; c < desc.size(); ++c) {
                double error = std::abs(double(v[c]) - double(vref[c]));
                if (IsInf(error))
                    continue;
                sumError[c] += error;
                if (errorImage)
                    errorImage->SetChannel({x, y}, c, error);
            }
        }

    ImageChannelValues error(desc.size());
    for (int c = 0; c < desc.size(); ++c)
        error[c] = sumError[c] / (Float(Resolution().x) * Float(Resolution().y));
    return error;
}

ImageChannelValues Image::MSE(const ImageChannelDesc &desc, const Image &ref,
                              Image *mseImage) const {
    std::vector<double> sumSE(desc.size(), 0.);

    ImageChannelDesc refDesc = ref.GetChannelDesc(ChannelNames(desc));
    if (!refDesc)
        ErrorExit("Channels not found in image: %s", ChannelNames(desc));

    CHECK_EQ(Resolution(), ref.Resolution());

    if (mseImage)
        *mseImage = Image(PixelFormat::Float, Resolution(), ChannelNames());

    for (int y = 0; y < Resolution().y; ++y)
        for (int x = 0; x < Resolution().x; ++x) {
            ImageChannelValues v = GetChannels({x, y}, desc);
            ImageChannelValues vref = ref.GetChannels({x, y}, refDesc);

            for (int c = 0; c < desc.size(); ++c) {
                double se = Sqr(double(v[c]) - double(vref[c]));
                if (IsInf(se))
                    continue;
                sumSE[c] += se;
                if (mseImage)
                    mseImage->SetChannel({x, y}, c, se);
            }
        }

    ImageChannelValues mse(desc.size());
    for (int c = 0; c < desc.size(); ++c)
        mse[c] = sumSE[c] / (Float(Resolution().x) * Float(Resolution().y));
    return mse;
}

ImageChannelValues Image::MRSE(const ImageChannelDesc &desc, const Image &ref,
                               Image *mrseImage) const {
    std::vector<double> sumRSE(desc.size(), 0.);

    ImageChannelDesc refDesc = ref.GetChannelDesc(ChannelNames(desc));
    CHECK((bool)refDesc);
    CHECK_EQ(Resolution(), ref.Resolution());

    if (mrseImage)
        *mrseImage = Image(PixelFormat::Float, Resolution(), ChannelNames());

    for (int y = 0; y < Resolution().y; ++y)
        for (int x = 0; x < Resolution().x; ++x) {
            ImageChannelValues v = GetChannels({x, y}, desc);
            ImageChannelValues vref = ref.GetChannels({x, y}, refDesc);

            for (int c = 0; c < desc.size(); ++c) {
                double rse = Sqr(double(v[c]) - double(vref[c])) / Sqr(vref[c] + 0.01);
                if (IsInf(rse))
                    continue;
                sumRSE[c] += rse;
                if (mrseImage)
                    mrseImage->SetChannel({x, y}, c, rse);
            }
        }

    ImageChannelValues mrse(desc.size());
    for (int c = 0; c < desc.size(); ++c)
        mrse[c] = sumRSE[c] / (Float(Resolution().x) * Float(Resolution().y));
    return mrse;
}

ImageChannelValues Image::Average(const ImageChannelDesc &desc) const {
    std::vector<double> sum(desc.size(), 0.);

    for (int y = 0; y < Resolution().y; ++y)
        for (int x = 0; x < Resolution().x; ++x) {
            ImageChannelValues v = GetChannels({x, y}, desc);
            for (int c = 0; c < desc.size(); ++c)
                sum[c] += v[c];
        }

    ImageChannelValues average(desc.size());
    for (int c = 0; c < desc.size(); ++c)
        average[c] = sum[c] / (Float(Resolution().x) * Float(Resolution().y));
    return average;
}

void Image::CopyRectOut(const Bounds2i &extent, pstd::span<float> buf,
                        WrapMode2D wrapMode) const {
    CHECK_GE(buf.size(), extent.Area() * NChannels());

    auto bufIter = buf.begin();
    auto black = [&bufIter](int nc) {
        for (int c = 0; c < nc; ++c)
            *bufIter++ = 0.f;
    };
    switch (format) {
    case PixelFormat::U256:
        if (Intersect(extent, Bounds2i({0, 0}, resolution)) == extent) {
            // All in bounds
            int nc = NChannels();
            size_t count = nc * (extent.pMax.x - extent.pMin.x);
            for (int y = extent.pMin.y; y < extent.pMax.y; ++y) {
                // Convert scanlines all at once.
                size_t offset = PixelOffset({extent.pMin.x, y});
#ifdef PBRT_FLOAT_AS_DOUBLE
                for (size_t i = 0; i < count; ++i) {
                    if (alphaChannel >= 0 && int(i % nc) == alphaChannel)
                        *bufIter++ = float(p8[offset + i] / Float(255));
                    else {
                        Float v;
                        encoding.ToLinear({&p8[offset + i], 1}, {&v, 1});
                        *bufIter++ = v;
                    }
                }
#else
                encoding.ToLinear({&p8[offset], count}, {&*bufIter, count});
                if (alphaChannel >= 0)
                    for (size_t i = alphaChannel; i < count; i += nc)
                        bufIter[i] = float(p8[offset + i] / Float(255));
                bufIter += count;
#endif
            }
        } else {
            int nc = NChannels();
            ForExtent(extent, wrapMode, *this, black, [&bufIter, nc, this](int offset) {
                if (alphaChannel >= 0 && (offset % nc) == alphaChannel) {
                    *bufIter = float(p8[offset] / Float(255));
                } else {
#ifdef PBRT_FLOAT_AS_DOUBLE
                    Float v;
                    encoding.ToLinear({&p8[offset], 1}, {&v, 1});
                    *bufIter = v;
#else
                    encoding.ToLinear({&p8[offset], 1}, {&*bufIter, 1});
#endif
                }
                ++bufIter;
            });
        }
        break;

    case PixelFormat::Half:
        ForExtent(extent, wrapMode, *this, black,
                  [&bufIter, this](int offset) { *bufIter++ = Float(p16[offset]); });
        break;

    case PixelFormat::Float:
        ForExtent(extent, wrapMode, *this, black,
                  [&bufIter, this](int offset) { *bufIter++ = Float(p32[offset]); });
        break;

    default:
        LOG_FATAL("Unhandled PixelFormat");
    }
}

void Image::CopyRectIn(const Bounds2i &extent, pstd::span<const float> buf) {
    CHECK_GE(buf.size(), extent.Area() * NChannels());

    auto bufIter = buf.begin();
    auto black = [](int) { LOG_FATAL("Clamped writes must map to an image pixel"); };
    switch (format) {
    case PixelFormat::U256:
        if (Intersect(extent, Bounds2i({0, 0}, resolution)) == extent) {
            // All in bounds
            int nc = NChannels();
            size_t count = nc * (extent.pMax.x - extent.pMin.x);
            for (int y = extent.pMin.y; y < extent.pMax.y; ++y) {
                // Convert scanlines all at once.
                size_t offset = PixelOffset({extent.pMin.x, y});
#ifdef PBRT_FLOAT_AS_DOUBLE
                for (size_t i = 0; i < count; ++i) {
                    Float v = *bufIter++;
                    if (alphaChannel >= 0 && int(i % nc) == alphaChannel)
                        p8[offset + i] = uint8_t(Clamp(v * 255.f + 0.5f, 0, 255));
                    else
                        encoding.FromLinear({&v, 1}, {&p8[offset + i], 1});
                }
#else
                encoding.FromLinear({&*bufIter, count}, {&p8[offset], count});
                if (alphaChannel >= 0)
                    for (size_t i = alphaChannel; i < count; i += nc)
                        p8[offset + i] = uint8_t(Clamp(bufIter[i] * 255.f + 0.5f, 0, 255));
                bufIter += count;
#endif
            }
        } else {
            int nc = NChannels();
            ForExtent(extent, WrapMode::Clamp, *this, black, [&bufIter, nc, this](int offset) {
                Float v = *bufIter++;
                if (alphaChannel >= 0 && (offset % nc) == alphaChannel)
                    p8[offset] = uint8_t(Clamp(v * 255.f + 0.5f, 0, 255));
                else
                    encoding.FromLinear({&v, 1}, {&p8[offset], 1});
            });
        }
        break;

    case PixelFormat::Half:
        ForExtent(extent, WrapMode::Clamp, *this, black,
                  [&bufIter, this](int offset) { p16[offset] = Half(*bufIter++); });
        break;

    case PixelFormat::Float:
        ForExtent(extent, WrapMode::Clamp, *this, black,
                  [&bufIter, this](int offset) { p32[offset] = *bufIter++; });
        break;

    default:
        LOG_FATAL("Unhandled PixelFormat");
    }
}

ImageChannelValues Image::LookupNearest(Point2f p, WrapMode2D wrapMode) const {
    ImageChannelValues cv(NChannels(), Float(0));
    for (int c = 0; c < NChannels(); ++c)
        cv[c] = LookupNearestChannel(p, c, wrapMode);
    return cv;
}

ImageChannelValues Image::LookupNearest(Point2f p, const ImageChannelDesc &desc,
                                        WrapMode2D wrapMode) const {
    ImageChannelValues cv(desc.offset.size(), Float(0));
    for (int i = 0; i < desc.offset.size(); ++i)
        cv[i] = LookupNearestChannel(p, desc.offset[i], wrapMode);
    return cv;
}

ImageChannelValues Image::Bilerp(Point2f p, WrapMode2D wrapMode) const {
    ImageChannelValues cv(NChannels(), Float(0));
    for (int c = 0; c < NChannels(); ++c)
        cv[c] = BilerpChannel(p, c, wrapMode);
    return cv;
}

ImageChannelValues Image::Bilerp(Point2f p, const ImageChannelDesc &desc,
                                 WrapMode2D wrapMode) const {
    ImageChannelValues cv(desc.offset.size(), Float(0));
    for (int i = 0; i < desc.offset.size(); ++i)
        cv[i] = BilerpChannel(p, desc.offset[i], wrapMode);
    return cv;
}

void Image::SetChannels(Point2i p, const ImageChannelValues &values) {
    CHECK_LE(values.size(), NChannels());
    int i = 0;
    for (auto iter = values.begin(); iter != values.end(); ++iter, ++i)
        SetChannel(p, i, *iter);
}

void Image::SetChannels(Point2i p, pstd::span<const Float> values) {
    CHECK_LE(values.size(), NChannels());
    for (size_t i = 0; i < values.size(); ++i)
        SetChannel(p, i, values[i]);
}

void Image::FlipY() {
    for (int y = 0; y < resolution.y / 2; ++y) {
        for (int x = 0; x < resolution.x; ++x) {
            size_t o1 = PixelOffset({x, y}), o2 = PixelOffset({x, resolution.y - 1 - y});
            for (int c = 0; c < NChannels(); ++c) {
                if (Is8Bit(format))
                    pstd::swap(p8[o1 + c], p8[o2 + c]);
                else if (Is16Bit(format))
                    pstd::swap(p16[o1 + c], p16[o2 + c]);
                else if (Is32Bit(format))
                    pstd::swap(p32[o1 + c], p32[o2 + c]);
                else
                    LOG_FATAL("unexpected format");
            }
        }
    }
}

Image Image::JointBilateralFilter(const ImageChannelDesc &toFilterDesc, int halfWidth,
                                  const Float xySigma[2],
                                  const ImageChannelDesc &jointDesc,
                                  const ImageChannelValues &jointSigma) const {
    CHECK_EQ(jointDesc.size(), jointSigma.size());
    Image result(PixelFormat::Float, resolution, ChannelNames(toFilterDesc));

    std::vector<Float> fx, fy;
    for (int i = 0; i <= halfWidth; ++i) {
        fx.push_back(Gaussian(i, 0, xySigma[0]));
        fy.push_back(Gaussian(i, 0, xySigma[1]));
    }

    ParallelFor(0, resolution.y, [&](int64_t y0, int64_t y1) {
        for (int y = y0; y < y1; ++y) {
            for (int x = 0; x < resolution.x; ++x) {
                ImageChannelValues jointPixelChannels = GetChannels({x, y}, jointDesc);
                ImageChannelValues filteredSum(toFilterDesc.size(), Float(0));
                Float weightSum = 0;

                for (int dy = -halfWidth + 1; dy < halfWidth; ++dy) {
                    if (y + dy < 0 || y + dy >= resolution.y)
                        continue;
                    for (int dx = -halfWidth + 1; dx < halfWidth; ++dx) {
                        if (x + dx < 0 || x + dx >= resolution.x)
                            continue;
                        ImageChannelValues jointOtherChannels =
                            GetChannels({x + dx, y + dy}, jointDesc);
                        Float weight = fx[std::abs(dx)] * fy[std::abs(dy)];
                        for (int c = 0; c < jointDesc.size(); ++c)
                            weight *= Gaussian(jointPixelChannels[c],
                                               jointOtherChannels[c], jointSigma[c]);
                        weightSum += weight;

                        ImageChannelValues filterChannels =
                            GetChannels({x + dx, y + dy}, toFilterDesc);
                        for (int c = 0; c < filterChannels.size(); ++c)
                            filteredSum[c] += weight * filterChannels[c];
                    }
                }
                if (weightSum > 0)
                    for (int c = 0; c < filteredSum.size(); ++c)
                        filteredSum[c] /= weightSum;
                result.SetChannels({x, y}, filteredSum);
            }
        }
    });

    return result;
}

// ImageIO Local Declarations
static ImageAndMetadata ReadEXR(const std::string &name, Allocator alloc);
static ImageAndMetadata ReadPNG(const std::string &name, Allocator alloc,
                                ColorEncoding encoding, bool *sourceAlpha);
static ImageAndMetadata ReadPFM(const std::string &filename, Allocator alloc);
static ImageAndMetadata ReadHDR(const std::string &filename, Allocator alloc);
static ImageAndMetadata ReadQOI(const std::string &filename, Allocator alloc);

// ImageIO Function Definitions
static ImageAndMetadata ReadImage(const std::string &name, Allocator alloc,
                                  ColorEncoding encoding, bool *sourceAlpha) {
    if (HasExtension(name, "exr"))
        return ReadEXR(name, alloc);
    else if (HasExtension(name, "png"))
        return ReadPNG(name, alloc, encoding, sourceAlpha);
    else if (HasExtension(name, "pfm"))
        return ReadPFM(name, alloc);
    else if (HasExtension(name, "hdr"))
        return ReadHDR(name, alloc);
    else if (HasExtension(name, "qoi"))
        return ReadQOI(name, alloc);
    else {
        int x, y, n;
        unsigned char *data = stbi_load(name.c_str(), &x, &y, &n, 0);
        if (data) {
            pstd::vector<uint8_t> pixels(data, data + x * y * n, alloc);
            stbi_image_free(data);
            switch (n) {
            case 1:
                return ImageAndMetadata{
                    Image(std::move(pixels), {x, y}, {"Y"}, ColorEncoding::sRGB),
                    ImageMetadata()};
            case 2: {
                Image image(std::move(pixels), {x, y}, {"Y", "A"}, ColorEncoding::sRGB);
                if (sourceAlpha)
                    return ImageAndMetadata{std::move(image), ImageMetadata()};
                return ImageAndMetadata{
                    image.SelectChannels(image.GetChannelDesc({"Y"}), alloc),
                    ImageMetadata()};
            }
            case 3:
                return ImageAndMetadata{Image(std::move(pixels), {x, y}, {"R", "G", "B"},
                                              ColorEncoding::sRGB),
                                        ImageMetadata()};
            case 4: {
                Image image(std::move(pixels), {x, y}, {"R", "G", "B", "A"},
                            ColorEncoding::sRGB);
                if (sourceAlpha)
                    return ImageAndMetadata{std::move(image), ImageMetadata()};
                return ImageAndMetadata{
                    image.SelectChannels(image.GetChannelDesc({"R", "G", "B"}), alloc),
                    ImageMetadata()};
            }
            default:
                ErrorExit("%s: %d channel image unsupported.", name, n);
            }
        } else
            ErrorExit("%s: no support for reading images with this extension", name);
    }
}

ImageAndMetadata Image::Read(std::string name, Allocator alloc, ColorEncoding encoding) {
    return ReadImage(name, alloc, encoding, nullptr);
}

ImageAndMetadata Image::ReadTexture(const std::string &filename, Allocator alloc,
                                    ColorEncoding encoding) {
    bool sourceAlpha = false;
    ImageAndMetadata result = ReadImage(filename, alloc, encoding, &sourceAlpha);
    Image &image = result.image;
    if (image.NChannels() == 1)
        return result;

    // Choose once for the entire source. Neither the footprint nor rounding
    // a nearly opaque PNG sample to half precision should change the channel.
    bool alpha = sourceAlpha || image.HasNonOpaqueAlpha();
    ImageChannelDesc desc = image.GetChannelDesc({"R", "G", "B"});
    if (desc) {
        if (alpha)
            desc = image.GetChannelDesc({"R", "G", "B", "A"});
    } else if (image.GetChannelDesc({"Y", "A"})) {
        desc = alpha ? image.GetChannelDesc({"Y", "A"}) : image.GetChannelDesc({"Y"});
    } else
        ErrorExit("%s: image doesn't have RGB or luminance and alpha channels", filename);
    if (!desc.IsIdentity() || int(desc.size()) != image.NChannels())
        image = image.SelectChannels(desc, alloc);
    return result;
}

bool Image::Write(std::string name, const ImageMetadata &metadata) const {
    std::string reason = WriteFile(name, metadata);
    if (!reason.empty())
        Error("%s: unable to write image: %s", name, reason);
    return reason.empty();
}

void Image::WriteOrExit(const std::string &name, const ImageMetadata &metadata) const {
    std::string reason = WriteFile(name, metadata);
    if (!reason.empty())
        ErrorExit("%s: unable to write image: %s", name, reason);
}

std::string Image::WriteFile(const std::string &name,
                             const ImageMetadata &metadata) const {
    if (metadata.pixelBounds)
        CHECK_EQ(metadata.pixelBounds->Area(), size_t(resolution.x) * size_t(resolution.y));

    if (HasExtension(name, "exr"))
        return WriteEXR(name, metadata);

    // This copy will sometimes be wasteful but simplifies logic below...
    Image outImage = *this;

    switch (NChannels()) {
    case 1:
        // all good; onward
        break;
    case 2:
        return "this format does not support two-channel images.";
    case 3: {
        ImageChannelDesc desc = outImage.GetChannelDesc({"R", "G", "B"});
        if (!desc)
            // Still go for it with 3 channels.
            Warning("%s: image has 3 channels but they are not R, G, and B. Image may be "
                    "garbled.",
                    name);
        else
            // Reorder them as RGB.
            outImage = outImage.SelectChannels(desc);
        break;
    }
    case 4: {
        ImageChannelDesc desc = outImage.GetChannelDesc({"R", "G", "B", "A"});
        if (!desc)
            // Still go for it.
            Warning(
                "%s: image has 4 channels but they are not R, G, B, and A. Image may be "
                "garbled.",
                name);
        else
            // Reorder them as RGBA.
            outImage = outImage.SelectChannels(desc);
        break;
    }
    default: {
        ImageChannelDesc desc = outImage.GetChannelDesc({"R", "G", "B"});
        if (!desc) {
            return "this format requires R, G, and B channels.";
        } else {
            std::string err = StringPrintf("%s: ignoring additional channels for this "
                                           "image format: ",
                                           name);
            for (const auto &ch : outImage.ChannelNames())
                if (ch != "R" && ch != "G" && ch != "B")
                    err += StringPrintf("\"%s\" ", ch);
            Error("%s", err);
        }

        outImage = outImage.SelectChannels(desc);
        break;
    }
    }
    CHECK(outImage.NChannels() == 1 || outImage.NChannels() == 3 ||
          outImage.NChannels() == 4);

    ImageMetadata outMetadata = metadata;
    if (outImage.NChannels() != 1 && *metadata.GetColorSpace() != *RGBColorSpace::sRGB) {
        Warning("%s: converting pixel colors to sRGB to match output image format.",
                name);
        SquareMatrix<3> m =
            ConvertRGBColorSpace(*metadata.GetColorSpace(), *RGBColorSpace::sRGB);
        ImageChannelDesc rgbDesc = outImage.GetChannelDesc({"R", "G", "B"});
        // May not have RGB for weird non-RGB 3 channel images...
        if (rgbDesc) {
            for (int y = 0; y < outImage.Resolution().y; ++y)
                for (int x = 0; x < outImage.Resolution().x; ++x) {
                    ImageChannelValues channels = outImage.GetChannels({x, y}, rgbDesc);
                    RGB rgb = Mul<RGB>(m, channels);
                    outImage.SetChannels({x, y}, rgbDesc, {rgb.r, rgb.g, rgb.b});
                }
            outMetadata.colorSpace = RGBColorSpace::sRGB;
        }
    }

    if (HasExtension(name, "pfm"))
        return outImage.WritePFM(name, outMetadata);
    else if (HasExtension(name, "png"))
        return outImage.WritePNG(name, outMetadata);
    else if (HasExtension(name, "qoi"))
        return outImage.WriteQOI(name, outMetadata);
    return "unsupported image file extension.";
}

static std::string ImageFileError(const char *operation) {
    int code = LastError();
    return code ? StringPrintf("%s: %s", operation, ErrorString(code))
                : std::string(operation);
}

///////////////////////////////////////////////////////////////////////////
// OpenEXR
#ifndef PBRT_IS_GPU_CODE
static Imf::FrameBuffer imageToFrameBuffer(const Image &image,
                                           const ImageChannelDesc &desc,
                                           const Imath::Box2i &dataWindow) {
    size_t xStride = image.NChannels() * TexelBytes(image.Format());
    size_t yStride = image.Resolution().x * xStride;
    // Would be nice to use PixelOffset(-dw.min.x, -dw.min.y) but
    // it checks to make sure the coordinates are >= 0 (which
    // usually makes sense...)
    char *originPtr = (((char *)image.RawPointer({0, 0})) - dataWindow.min.x * xStride -
                       dataWindow.min.y * yStride);

    Imf::FrameBuffer fb;
    std::vector<std::string> channelNames = image.ChannelNames();
    switch (image.Format()) {
    case PixelFormat::Half:
        for (int channelIndex : desc.offset)
            fb.insert(channelNames[channelIndex],
                      Imf::Slice(Imf::HALF, originPtr + channelIndex * sizeof(Half),
                                 xStride, yStride));
        break;
    case PixelFormat::Float:
        for (int channelIndex : desc.offset)
            fb.insert(channelNames[channelIndex],
                      Imf::Slice(Imf::FLOAT, originPtr + channelIndex * sizeof(float),
                                 xStride, yStride));
        break;
    default:
        LOG_FATAL("Unexpected image format");
    }
    return fb;
}

static ImageAndMetadata ReadEXR(const std::string &name, Allocator alloc) {
    try {
        Imf::InputFile file(name.c_str());
        Imath::Box2i dw = file.header().dataWindow();

        ImageMetadata metadata;
        const Imf::FloatAttribute *renderTimeAttrib =
            file.header().findTypedAttribute<Imf::FloatAttribute>("renderTimeSeconds");
        if (renderTimeAttrib)
            metadata.renderTimeSeconds = renderTimeAttrib->value();

        const Imf::M44fAttribute *worldToCameraAttrib =
            file.header().findTypedAttribute<Imf::M44fAttribute>("worldToCamera");
        if (worldToCameraAttrib) {
            SquareMatrix<4> m;
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    // Can't memcpy since Float may be a double...
                    m[i][j] = worldToCameraAttrib->value().getValue()[4 * i + j];
            metadata.cameraFromWorld = m;
        }

        const Imf::M44fAttribute *worldToNDCAttrib =
            file.header().findTypedAttribute<Imf::M44fAttribute>("worldToNDC");
        if (worldToNDCAttrib) {
            SquareMatrix<4> m;
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    m[i][j] = worldToNDCAttrib->value().getValue()[4 * i + j];
            metadata.NDCFromWorld = m;
        }

        // OpenEXR uses inclusive pixel bounds; adjust to non-inclusive
        // (the convention pbrt uses) in the values returned.
        metadata.pixelBounds = {{dw.min.x, dw.min.y}, {dw.max.x + 1, dw.max.y + 1}};

        Imath::Box2i dispw = file.header().displayWindow();
        metadata.fullResolution =
            Point2i(dispw.max.x - dispw.min.x + 1, dispw.max.y - dispw.min.y + 1);

        const Imf::IntAttribute *sppAttrib =
            file.header().findTypedAttribute<Imf::IntAttribute>("samplesPerPixel");
        if (sppAttrib)
            metadata.samplesPerPixel = sppAttrib->value();

        const Imf::FloatAttribute *mseAttrib =
            file.header().findTypedAttribute<Imf::FloatAttribute>("MSE");
        if (mseAttrib)
            metadata.MSE = mseAttrib->value();

        // Find any string or string vector attributes
        for (auto iter = file.header().begin(); iter != file.header().end(); ++iter) {
            if (strcmp(iter.attribute().typeName(), "string") == 0) {
                Imf::StringAttribute &sv = (Imf::StringAttribute &)iter.attribute();
                metadata.strings[iter.name()] = sv.value();
            }
            if (strcmp(iter.attribute().typeName(), "stringvector") == 0) {
                Imf::StringVectorAttribute &sv =
                    (Imf::StringVectorAttribute &)iter.attribute();
                metadata.stringVectors[iter.name()] = sv.value();
            }
        }

        // Figure out the color space
        const Imf::ChromaticitiesAttribute *chromaticitiesAttrib =
            file.header().findTypedAttribute<Imf::ChromaticitiesAttribute>(
                "chromaticities");
        if (chromaticitiesAttrib) {
            Imf::Chromaticities c = chromaticitiesAttrib->value();
            const RGBColorSpace *cs = RGBColorSpace::Lookup(
                Point2f(c.red.x, c.red.y), Point2f(c.green.x, c.green.y),
                Point2f(c.blue.x, c.blue.y), Point2f(c.white.x, c.white.y));
            if (!cs) {
                Warning("Couldn't find supported color space that matches "
                        "chromaticities: "
                        "r (%f, %f) g (%f, %f) b (%f, %f), w (%f, %f). Using sRGB.",
                        c.red.x, c.red.y, c.green.x, c.green.y, c.blue.x, c.blue.y,
                        c.white.x, c.white.y);
                metadata.colorSpace = RGBColorSpace::sRGB;
            } else
                metadata.colorSpace = cs;
        }

        int width = dw.max.x - dw.min.x + 1;
        int height = dw.max.y - dw.min.y + 1;

        std::vector<std::string> channelNames;
        int nChannels = 0;
        Imf::PixelType pixelType;
        const Imf::ChannelList &channels = file.header().channels();
        for (auto iter = channels.begin(); iter != channels.end(); ++iter) {
            if (nChannels++ == 0)
                pixelType = iter.channel().type;
            else {
                // TODO: someday handle mixed types but seems like a
                // bother...
                if (pixelType != iter.channel().type)
                    LOG_FATAL("ReadEXR() doesn't currently support images with "
                              "multiple channel types.");
            }
            channelNames.push_back(iter.name());
        }

        if (channelNames.size() == 3 && channelNames[0] == "B" &&
            channelNames[1] == "G" && channelNames[2] == "R") {
            channelNames = {"R", "G", "B"};
        } else if (channelNames.size() == 4 && channelNames[0] == "A" &&
                   channelNames[1] == "B" && channelNames[2] == "G" &&
                   channelNames[3] == "R") {
            channelNames = {"R", "G", "B", "A"};
        }

        CHECK(pixelType == Imf::HALF || pixelType == Imf::FLOAT);
        Image image(pixelType == Imf::HALF ? PixelFormat::Half : PixelFormat::Float,
                    {width, height}, channelNames, nullptr, alloc);
        file.setFrameBuffer(imageToFrameBuffer(image, image.AllChannelsDesc(), dw));
        file.readPixels(dw.min.y, dw.max.y);

        LOG_VERBOSE("Read EXR image %s (%d x %d)", name, width, height);
        return ImageAndMetadata{std::move(image), metadata};
    } catch (const std::exception &e) {
        ErrorExit("Unable to read image file \"%s\": %s", name, e.what());
    }

    return {};
}

std::string Image::WriteEXR(const std::string &name,
                            const ImageMetadata &metadata) const {
    if (Is8Bit(format))
        return ConvertToFormat(PixelFormat::Half).WriteEXR(name, metadata);
    CHECK(Is16Bit(format) || Is32Bit(format));

    try {
        Imath::Box2i displayWindow, dataWindow;
        if (metadata.fullResolution)
            // Agan, -1 offsets to handle inclusive indexing in OpenEXR...
            displayWindow = {Imath::V2i(0, 0),
                             Imath::V2i(metadata.fullResolution->x - 1,
                                        metadata.fullResolution->y - 1)};
        else
            displayWindow = {Imath::V2i(0, 0),
                             Imath::V2i(resolution.x - 1, resolution.y - 1)};

        if (metadata.pixelBounds)
            dataWindow = {
                Imath::V2i(metadata.pixelBounds->pMin.x, metadata.pixelBounds->pMin.y),
                Imath::V2i(metadata.pixelBounds->pMax.x - 1,
                           metadata.pixelBounds->pMax.y - 1)};
        else
            dataWindow = {Imath::V2i(0, 0),
                          Imath::V2i(resolution.x - 1, resolution.y - 1)};

        Imf::FrameBuffer fb = imageToFrameBuffer(*this, AllChannelsDesc(), dataWindow);

        Imf::Header header(displayWindow, dataWindow);
        for (auto iter = fb.begin(); iter != fb.end(); ++iter)
            header.channels().insert(iter.name(), iter.slice().type);

        if (metadata.renderTimeSeconds)
            header.insert("renderTimeSeconds",
                          Imf::FloatAttribute(*metadata.renderTimeSeconds));
        if (metadata.cameraFromWorld) {
            float m[4][4];
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    m[i][j] = (*metadata.cameraFromWorld)[i][j];
            header.insert("worldToCamera", Imf::M44fAttribute(m));
        }
        if (metadata.NDCFromWorld) {
            float m[4][4];
            for (int i = 0; i < 4; ++i)
                for (int j = 0; j < 4; ++j)
                    m[i][j] = (*metadata.NDCFromWorld)[i][j];
            header.insert("worldToNDC", Imf::M44fAttribute(m));
        }
        if (metadata.samplesPerPixel)
            header.insert("samplesPerPixel",
                          Imf::IntAttribute(*metadata.samplesPerPixel));
        if (metadata.MSE)
            header.insert("MSE", Imf::FloatAttribute(*metadata.MSE));
        for (const auto &iter : metadata.strings)
            header.insert(iter.first, Imf::StringAttribute(iter.second));
        for (const auto &iter : metadata.stringVectors)
            header.insert(iter.first, Imf::StringVectorAttribute(iter.second));

        // The OpenEXR spec says that the default is sRGB if no
        // chromaticities are provided.  It should be innocuous to write
        // the sRGB primaries anyway, but for completely indecipherable
        // reasons, OSX's Preview.app decides to gamma correct the pixels
        // in EXR files if it finds primaries.  So, we don't write them in
        // that case in the interests of nicer looking images on the
        // screen.
        if (*metadata.GetColorSpace() != *RGBColorSpace::sRGB) {
            const RGBColorSpace &cs = *metadata.GetColorSpace();
            Imf::Chromaticities chromaticities(
                Imath::V2f(cs.r.x, cs.r.y), Imath::V2f(cs.g.x, cs.g.y),
                Imath::V2f(cs.b.x, cs.b.y), Imath::V2f(cs.w.x, cs.w.y));
            header.insert("chromaticities", Imf::ChromaticitiesAttribute(chromaticities));
        }

        // OutputFile rewrites the scanline offsets in its destructor, which
        // cannot propagate exceptions. Keep the stream alive to check both
        // that final write and the close.
#ifdef PBRT_IS_WINDOWS
        std::ofstream output(WStringFromUTF8(name).c_str(), std::ios::binary);
#else
        std::ofstream output(name, std::ios::binary);
#endif
        if (!output)
            return ImageFileError("cannot open EXR file");
        {
            struct CheckedEXRStream final : Imf::StdOFStream {
                CheckedEXRStream(std::ofstream &out, const char *path)
                    : Imf::StdOFStream(out, path), out(out) {}
                uint64_t tellp() override {
                    // A failed position query can return -1 without setting
                    // failbit, leaving an invalid scanline offset in the file.
                    uint64_t pos = Imf::StdOFStream::tellp();
                    if (pos == uint64_t(-1))
                        out.setstate(std::ios::badbit);
                    return pos;
                }
                std::ofstream &out;
            } stream(output, name.c_str());
            Imf::OutputFile file(stream, header);
            file.setFrameBuffer(fb);
            file.writePixels(resolution.y);
        }
        if (!output.good())
            return ImageFileError("error finalizing EXR file");
        output.close();
        if (!output.good())
            return ImageFileError("error closing EXR file");
    } catch (const std::exception &exc) {
        return StringPrintf("error writing EXR: %s", exc.what());
    }
    return {};
}

///////////////////////////////////////////////////////////////////////////
// PNG Function Definitions

#ifndef PBRT_IS_GPU_CODE
namespace {
struct ThreadLocalLibdeflateDecompressor {
    libdeflate_decompressor *d = nullptr;
    ThreadLocalLibdeflateDecompressor() { d = libdeflate_alloc_decompressor(); }
    ~ThreadLocalLibdeflateDecompressor() {
        if (d)
            libdeflate_free_decompressor(d);
    }
};

unsigned LibdeflateCustomZlib(unsigned char **out, size_t *outsize,
                              const unsigned char *in, size_t insize,
                              const LodePNGDecompressSettings *settings) {
    if (settings->ignore_adler32) {
        LodePNGDecompressSettings fallback = *settings;
        fallback.custom_zlib = nullptr;
        return lodepng_zlib_decompress(out, outsize, in, insize, &fallback);
    }
    thread_local ThreadLocalLibdeflateDecompressor tlDecomp;
    if (!tlDecomp.d) {
        LodePNGDecompressSettings fallback = *settings;
        fallback.custom_zlib = nullptr;
        return lodepng_zlib_decompress(out, outsize, in, insize, &fallback);
    }

    size_t maxOut = settings->max_output_size;
    size_t cap = 0;
    if (maxOut == 0 && settings->custom_context)
        cap = *static_cast<const size_t *>(settings->custom_context);
    if (cap == 0)
        cap = std::max<size_t>(insize * 4, 4096);
    if (maxOut != 0 && cap > maxOut)
        cap = maxOut;

    unsigned char *buf = static_cast<unsigned char *>(malloc(cap));
    if (!buf)
        return 83;  // alloc fail

    while (true) {
        size_t actualOut = 0;
        enum libdeflate_result res =
            libdeflate_zlib_decompress(tlDecomp.d, in, insize, buf, cap, &actualOut);
        if (res == LIBDEFLATE_SUCCESS) {
            *out = buf;
            *outsize = actualOut;
            return 0;
        }
        if (res == LIBDEFLATE_INSUFFICIENT_SPACE) {
            if (maxOut != 0 && cap >= maxOut) {
                free(buf);
                *out = nullptr;
                *outsize = maxOut + 1;
                return 109;
            }
            size_t nextCap = cap * 2;
            if (nextCap <= cap) {
                free(buf);
                return 83;
            }
            if (maxOut != 0 && nextCap > maxOut)
                nextCap = maxOut;
            unsigned char *newBuf = static_cast<unsigned char *>(realloc(buf, nextCap));
            if (!newBuf) {
                free(buf);
                return 83;
            }
            buf = newBuf;
            cap = nextCap;
            continue;
        }
        // Fallback to lodepng for any non-standard/corrupt error reporting parity
        free(buf);
        LodePNGDecompressSettings fallback = *settings;
        fallback.custom_zlib = nullptr;
        return lodepng_zlib_decompress(out, outsize, in, insize, &fallback);
    }
}
}  // namespace
#endif

// Test raw big-endian alpha before conversion to the internal half format.
static bool PNG16HasTransparency(const unsigned char *data, size_t count, int nc) {
    for (size_t i = nc - 1; i < count * nc; i += nc)
        if (data[2 * i] != 255 || data[2 * i + 1] != 255)
            return true;
    return false;
}

static ImageAndMetadata ReadPNG(const std::string &name, Allocator alloc,
                                ColorEncoding encoding, bool *sourceAlpha) {
    std::string contents = ReadFileContents(name);

    if (!encoding)
        encoding = ColorEncoding::sRGB;

    unsigned width, height;
    LodePNGState state;
    lodepng_state_init(&state);
    struct StateCleanup {
        LodePNGState *s;
        ~StateCleanup() { lodepng_state_cleanup(s); }
    } stateGuard{&state};

    unsigned int error = lodepng_inspect(
        &width, &height, &state, (const unsigned char *)contents.data(), contents.size());
    if (error != 0)
        ErrorExit("%s: %s", name, lodepng_error_text(error));

    size_t expectedIdatSize = 0;
    if (state.info_png.interlace_method == 0) {
        unsigned srcBpp = lodepng_get_bpp(&state.info_png.color);
        if (srcBpp > 0) {
            size_t rowBytes = (size_t(width) * srcBpp + 7) / 8;
            expectedIdatSize = size_t(height) * (rowBytes + 1);
        }
    }
#ifdef LODEPNG_COMPILE_ANCILLARY_CHUNKS
    state.decoder.read_text_chunks = 0;
    state.decoder.remember_unknown_chunks = 0;
#endif
#ifndef PBRT_IS_GPU_CODE
    state.decoder.zlibsettings.custom_zlib = LibdeflateCustomZlib;
    state.decoder.zlibsettings.custom_context = &expectedIdatSize;
#endif

    const auto type = state.info_png.color.colortype;
    const auto *data = reinterpret_cast<const unsigned char *>(contents.data());
    // Inspecting IHDR alone cannot tell whether a palette or color key has alpha.
    bool key = type != LCT_RGBA && type != LCT_GREY_ALPHA &&
               lodepng_chunk_find_const(data + 8, data + contents.size(), "tRNS");
    bool transparency = sourceAlpha && key;
    bool grayAlpha = sourceAlpha && (type == LCT_GREY_ALPHA || (type == LCT_GREY && key));
    Image image(alloc);
    // Unfilter native byte formats into allocator-owned storage. Grey+alpha,
    // palettes, sub-byte grey and 16-bit channels still need conversion.
    if (!transparency && state.info_png.color.bitdepth == 8 &&
        (type == LCT_GREY || type == LCT_RGB || type == LCT_RGBA)) {
        ImageMetadata metadata;
        Point2i res(width, height);
        if (type == LCT_GREY)
            image = Image(PixelFormat::U256, res, {"Y"}, encoding, alloc);
        else {
            metadata.colorSpace = RGBColorSpace::sRGB;
            if (type == LCT_RGBA)
                image = Image(PixelFormat::U256, res, {"R", "G", "B", "A"}, encoding, alloc);
            else
                image = Image(PixelFormat::U256, res, {"R", "G", "B"}, encoding, alloc);
        }
        error = lodepng_decode_raw_into(
            static_cast<unsigned char *>(image.RawPointer({0, 0})),
            size_t(width) * height * image.NChannels(), &width, &height, &state,
            reinterpret_cast<const unsigned char *>(contents.data()), contents.size());
        if (error)
            ErrorExit("%s: %s", name, lodepng_error_text(error));
        return ImageAndMetadata{std::move(image), metadata};
    }
    switch (type) {
    case LCT_GREY:
    case LCT_GREY_ALPHA: {
        int nc = grayAlpha ? 2 : 1;
        std::vector<std::string> names{"Y"};
        if (grayAlpha)
            names.push_back("A");
        int bpp = state.info_png.color.bitdepth == 16 ? 16 : 8;
        // LodePNG requires RGB(A) output for 16-bit color conversion. With
        // a transparency key it must expand the key in the source precision.
        int rawChannels = bpp == 16 && key ? 4 :
                          bpp == 16 && type == LCT_GREY_ALPHA ? 2 : nc;
        auto rawType = rawChannels == 4 ? LCT_RGBA :
                       rawChannels == 2 ? LCT_GREY_ALPHA : LCT_GREY;
        state.info_raw.colortype = rawType;
        state.info_raw.bitdepth = bpp;
        unsigned char *decoded = nullptr;
        error = lodepng_decode(&decoded, &width, &height, &state,
                               (const unsigned char *)contents.data(), contents.size());
        std::string().swap(contents);
        if (error != 0) {
            free(decoded);
            ErrorExit("%s: %s", name, lodepng_error_text(error));
        }

        if (bpp == 16) {
            if (grayAlpha)
                *sourceAlpha = PNG16HasTransparency(decoded, size_t(width) * height,
                                                    rawChannels);
            image = Image(PixelFormat::Half, Point2i(width, height), names, nullptr,
                          alloc);
            Half *dst = static_cast<Half *>(image.RawPointer({0, 0}));
            auto convRow = [&](int64_t y) {
                const unsigned char *src = decoded + size_t(y) * width * rawChannels * 2;
                Half *out = dst + size_t(y) * width * nc;
                for (unsigned int x = 0; x < width; ++x, src += 2 * rawChannels, out += nc) {
                    Float v = (((int)src[0] << 8) + (int)src[1]) / Float(65535);
                    out[0] = Half(encoding.ToFloatLinear(v));
                    if (grayAlpha) {
                        const auto *a = src + 2 * (rawChannels - 1);
                        out[1] = Half(((int(a[0]) << 8) + a[1]) / Float(65535));
                    }
                }
            };
            if (size_t(width) * size_t(height) >= 65536 && height >= 4)
                ParallelFor(0, height, convRow);
            else
                for (unsigned int y = 0; y < height; ++y)
                    convRow(y);
        } else {
            image = Image(PixelFormat::U256, Point2i(width, height), names, encoding,
                          alloc);
            std::memcpy(image.RawPointer({0, 0}), decoded,
                        size_t(width) * height * nc);
        }
        free(decoded);
        return ImageAndMetadata{std::move(image), ImageMetadata()};
    }
    default: {
        int bpp = state.info_png.color.bitdepth == 16 ? 16 : 8;
        bool hasAlpha = type == LCT_RGBA || transparency;
        // Force RGB if it's paletted or whatever.
        state.info_raw.colortype = hasAlpha ? LCT_RGBA : LCT_RGB;
        state.info_raw.bitdepth = bpp;
        unsigned char *decoded = nullptr;
        error = lodepng_decode(&decoded, &width, &height, &state,
                               (const unsigned char *)contents.data(), contents.size());
        std::string().swap(contents);
        if (error != 0) {
            free(decoded);
            ErrorExit("%s: %s", name, lodepng_error_text(error));
        }

        ImageMetadata metadata;
        metadata.colorSpace = RGBColorSpace::sRGB;
        if (state.info_png.color.bitdepth == 16) {
            if (hasAlpha) {
                if (sourceAlpha)
                    *sourceAlpha = PNG16HasTransparency(decoded, size_t(width) * height, 4);
                image = Image(PixelFormat::Half, Point2i(width, height),
                              {"R", "G", "B", "A"}, nullptr, alloc);
                Half *dst = static_cast<Half *>(image.RawPointer({0, 0}));
                auto convRow = [&](int64_t y) {
                    const unsigned char *src = decoded + size_t(y) * size_t(width) * 8;
                    Half *out = dst + size_t(y) * size_t(width) * 4;
                    for (unsigned int x = 0; x < width; ++x, src += 8, out += 4) {
                        out[0] = Half(encoding.ToFloatLinear(
                            (((int)src[0] << 8) + (int)src[1]) / Float(65535)));
                        out[1] = Half(encoding.ToFloatLinear(
                            (((int)src[2] << 8) + (int)src[3]) / Float(65535)));
                        out[2] = Half(encoding.ToFloatLinear(
                            (((int)src[4] << 8) + (int)src[5]) / Float(65535)));
                        out[3] = Half(
                            (((int)src[6] << 8) + (int)src[7]) / Float(65535));
                    }
                };
                if (size_t(width) * size_t(height) >= 65536 && height >= 4)
                    ParallelFor(0, height, convRow);
                else
                    for (unsigned int y = 0; y < height; ++y)
                        convRow(y);
            } else {
                image = Image(PixelFormat::Half, Point2i(width, height), {"R", "G", "B"},
                              nullptr, alloc);
                Half *dst = static_cast<Half *>(image.RawPointer({0, 0}));
                auto convRow = [&](int64_t y) {
                    const unsigned char *src = decoded + size_t(y) * size_t(width) * 6;
                    Half *out = dst + size_t(y) * size_t(width) * 3;
                    for (unsigned int x = 0; x < width; ++x, src += 6, out += 3) {
                        out[0] = Half(encoding.ToFloatLinear(
                            (((int)src[0] << 8) + (int)src[1]) / Float(65535)));
                        out[1] = Half(encoding.ToFloatLinear(
                            (((int)src[2] << 8) + (int)src[3]) / Float(65535)));
                        out[2] = Half(encoding.ToFloatLinear(
                            (((int)src[4] << 8) + (int)src[5]) / Float(65535)));
                    }
                };
                if (size_t(width) * size_t(height) >= 65536 && height >= 4)
                    ParallelFor(0, height, convRow);
                else
                    for (unsigned int y = 0; y < height; ++y)
                        convRow(y);
            }
        } else if (hasAlpha) {
            image = Image(PixelFormat::U256, Point2i(width, height), {"R", "G", "B", "A"},
                          encoding, alloc);
            std::memcpy(image.RawPointer({0, 0}), decoded,
                        size_t(width) * size_t(height) * 4);
        } else {
            image = Image(PixelFormat::U256, Point2i(width, height), {"R", "G", "B"},
                          encoding, alloc);
            std::memcpy(image.RawPointer({0, 0}), decoded,
                        size_t(width) * size_t(height) * 3);
        }
        free(decoded);
        return ImageAndMetadata{std::move(image), metadata};
    }
    }
}

Image Image::SelectChannels(const ImageChannelDesc &desc, Allocator alloc) const {
    std::vector<std::string> descChannelNames;
    descChannelNames.reserve(desc.offset.size());
    for (size_t i = 0; i < desc.offset.size(); ++i)
        descChannelNames.push_back(channelNames[desc.offset[i]]);

    Image image(format, resolution, descChannelNames, encoding, alloc);
    size_t srcNC = NChannels();
    size_t dstNC = desc.offset.size();
    size_t nPixels = size_t(resolution.x) * size_t(resolution.y);
    if (nPixels == 0 || dstNC == 0)
        return image;

    if (desc.IsIdentity() && dstNC == srcNC) {
        if (format == PixelFormat::U256)
            std::memcpy(image.p8.data(), p8.data(), p8.size());
        else if (format == PixelFormat::Half)
            std::memcpy(image.p16.data(), p16.data(), p16.size() * sizeof(Half));
        else if (format == PixelFormat::Float)
            std::memcpy(image.p32.data(), p32.data(), p32.size() * sizeof(float));
        return image;
    }

    auto runPixels = [&](auto fn) {
        if (nPixels >= 4096 && resolution.y > 1) {
            ParallelFor(0, resolution.y, [&](int64_t y0, int64_t y1) {
                fn(size_t(y0) * size_t(resolution.x), size_t(y1) * size_t(resolution.x));
            });
        } else {
            fn(size_t(0), nPixels);
        }
    };

    switch (format) {
    case PixelFormat::U256: {
        const uint8_t *srcBase = p8.data();
        uint8_t *dstBase = image.p8.data();
        if (srcNC == 4 && dstNC == 3 && desc.offset[0] == 0 && desc.offset[1] == 1 &&
            desc.offset[2] == 2) {
            runPixels([&](size_t p0, size_t p1) {
                const uint8_t *src = srcBase + p0 * 4;
                uint8_t *dst = dstBase + p0 * 3;
                size_t count = p1 - p0;
                size_t i = 0;
#if !defined(PBRT_IS_GPU_CODE) && defined(__SSSE3__)
                const __m128i shuf = _mm_setr_epi8(0, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14,
                                                   -1, -1, -1, -1);
                for (; i + 4 <= count; i += 4, src += 16, dst += 12) {
                    __m128i v = _mm_loadu_si128(reinterpret_cast<const __m128i *>(src));
                    __m128i packed = _mm_shuffle_epi8(v, shuf);
                    _mm_storel_epi64(reinterpret_cast<__m128i *>(dst), packed);
                    uint32_t hi4 =
                        (uint32_t)_mm_cvtsi128_si32(_mm_srli_si128(packed, 8));
                    std::memcpy(dst + 8, &hi4, 4);
                }
#endif
                for (; i < count; ++i, src += 4, dst += 3) {
                    dst[0] = src[0];
                    dst[1] = src[1];
                    dst[2] = src[2];
                }
            });
        } else if (dstNC == 3) {
            int o0 = desc.offset[0], o1 = desc.offset[1], o2 = desc.offset[2];
            runPixels([&](size_t p0, size_t p1) {
                const uint8_t *src = srcBase + p0 * srcNC;
                uint8_t *dst = dstBase + p0 * 3;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += 3) {
                    dst[0] = src[o0];
                    dst[1] = src[o1];
                    dst[2] = src[o2];
                }
            });
        } else if (dstNC == 4) {
            int o0 = desc.offset[0], o1 = desc.offset[1], o2 = desc.offset[2],
                o3 = desc.offset[3];
            runPixels([&](size_t p0, size_t p1) {
                const uint8_t *src = srcBase + p0 * srcNC;
                uint8_t *dst = dstBase + p0 * 4;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += 4) {
                    dst[0] = src[o0];
                    dst[1] = src[o1];
                    dst[2] = src[o2];
                    dst[3] = src[o3];
                }
            });
        } else if (dstNC == 1) {
            int o0 = desc.offset[0];
            runPixels([&](size_t p0, size_t p1) {
                const uint8_t *src = srcBase + p0 * srcNC;
                uint8_t *dst = dstBase + p0;
                for (size_t i = p0; i < p1; ++i, src += srcNC, ++dst)
                    *dst = src[o0];
            });
        } else {
            runPixels([&](size_t p0, size_t p1) {
                const uint8_t *src = srcBase + p0 * srcNC;
                uint8_t *dst = dstBase + p0 * dstNC;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += dstNC)
                    for (size_t c = 0; c < dstNC; ++c)
                        dst[c] = src[desc.offset[c]];
            });
        }
        break;
    }
    case PixelFormat::Half: {
        const Half *srcBase = p16.data();
        Half *dstBase = image.p16.data();
        if (dstNC == 3) {
            int o0 = desc.offset[0], o1 = desc.offset[1], o2 = desc.offset[2];
            runPixels([&](size_t p0, size_t p1) {
                const Half *src = srcBase + p0 * srcNC;
                Half *dst = dstBase + p0 * 3;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += 3) {
                    dst[0] = src[o0];
                    dst[1] = src[o1];
                    dst[2] = src[o2];
                }
            });
        } else if (dstNC == 4) {
            int o0 = desc.offset[0], o1 = desc.offset[1], o2 = desc.offset[2],
                o3 = desc.offset[3];
            runPixels([&](size_t p0, size_t p1) {
                const Half *src = srcBase + p0 * srcNC;
                Half *dst = dstBase + p0 * 4;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += 4) {
                    dst[0] = src[o0];
                    dst[1] = src[o1];
                    dst[2] = src[o2];
                    dst[3] = src[o3];
                }
            });
        } else if (dstNC == 1) {
            int o0 = desc.offset[0];
            runPixels([&](size_t p0, size_t p1) {
                const Half *src = srcBase + p0 * srcNC;
                Half *dst = dstBase + p0;
                for (size_t i = p0; i < p1; ++i, src += srcNC, ++dst)
                    *dst = src[o0];
            });
        } else {
            runPixels([&](size_t p0, size_t p1) {
                const Half *src = srcBase + p0 * srcNC;
                Half *dst = dstBase + p0 * dstNC;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += dstNC)
                    for (size_t c = 0; c < dstNC; ++c)
                        dst[c] = src[desc.offset[c]];
            });
        }
        break;
    }
    case PixelFormat::Float: {
        const float *srcBase = p32.data();
        float *dstBase = image.p32.data();
        if (dstNC == 3) {
            int o0 = desc.offset[0], o1 = desc.offset[1], o2 = desc.offset[2];
            runPixels([&](size_t p0, size_t p1) {
                const float *src = srcBase + p0 * srcNC;
                float *dst = dstBase + p0 * 3;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += 3) {
                    dst[0] = src[o0];
                    dst[1] = src[o1];
                    dst[2] = src[o2];
                }
            });
        } else if (dstNC == 4) {
            int o0 = desc.offset[0], o1 = desc.offset[1], o2 = desc.offset[2],
                o3 = desc.offset[3];
            runPixels([&](size_t p0, size_t p1) {
                const float *src = srcBase + p0 * srcNC;
                float *dst = dstBase + p0 * 4;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += 4) {
                    dst[0] = src[o0];
                    dst[1] = src[o1];
                    dst[2] = src[o2];
                    dst[3] = src[o3];
                }
            });
        } else if (dstNC == 1) {
            int o0 = desc.offset[0];
            runPixels([&](size_t p0, size_t p1) {
                const float *src = srcBase + p0 * srcNC;
                float *dst = dstBase + p0;
                for (size_t i = p0; i < p1; ++i, src += srcNC, ++dst)
                    *dst = src[o0];
            });
        } else {
            runPixels([&](size_t p0, size_t p1) {
                const float *src = srcBase + p0 * srcNC;
                float *dst = dstBase + p0 * dstNC;
                for (size_t i = p0; i < p1; ++i, src += srcNC, dst += dstNC)
                    for (size_t c = 0; c < dstNC; ++c)
                        dst[c] = src[desc.offset[c]];
            });
        }
        break;
    }
    default:
        LOG_FATAL("Unhandled PixelFormat");
    }

    return image;
}

Image Image::Crop(const Bounds2i &bounds, Allocator alloc) const {
    CHECK_GT(bounds.Area(), 0);
    CHECK(bounds.pMin.x >= 0 && bounds.pMin.y >= 0);
    Image image(format, Point2i(bounds.pMax - bounds.pMin), channelNames, encoding,
                alloc);
    for (Point2i p : bounds)
        for (int c = 0; c < NChannels(); ++c)
            image.SetChannel(Point2i(p - bounds.pMin), c, GetChannel(p, c));
    return image;
}

std::string Image::ToString() const {
    return StringPrintf("[ Image format: %s resolution: %s channelNames: %s "
                        "encoding: %s ]",
                        format, resolution, channelNames,
                        encoding ? encoding.ToString().c_str() : "(nullptr)");
}

std::unique_ptr<uint8_t[]> Image::QuantizePixelsToU256(int *nOutOfGamut) const {
    std::unique_ptr<uint8_t[]> u256 =
        std::make_unique<uint8_t[]>(NChannels() * size_t(resolution.x) * size_t(resolution.y));
    for (int y = 0; y < resolution.y; ++y)
        for (int x = 0; x < resolution.x; ++x)
            for (int c = 0; c < NChannels(); ++c) {
                Float dither = -.5f + BlueNoise(c, {x, y});
                Float v = GetChannel({x, y}, c);
                if (v < 0 || v > 1)
                    ++(*nOutOfGamut);
                if (c == alphaChannel)
                    u256[NChannels() * (y * resolution.x + x) + c] =
                        uint8_t(Clamp(pstd::round(255.f * v + dither), 0, 255));
                else
                    u256[NChannels() * (y * resolution.x + x) + c] =
                        LinearToSRGB8(v, dither);
            }
    return u256;
}

// Report a single failure after closing the file, even when the first
// error occurs while flushing a small image in fclose().
static std::string WriteImageBytes(const std::string &filename, const void *data,
                                   size_t size) {
    FILE *fp = FOpenWrite(filename);
    if (!fp)
        return ImageFileError("cannot open output file");
    std::string reason;
    if (fwrite(data, 1, size, fp) != size || ferror(fp))
        reason = ImageFileError("error writing output file");
    if (fclose(fp) != 0 && reason.empty())
        reason = ImageFileError("error closing output file");
    return reason;
}

std::string Image::WritePNG(const std::string &filename,
                            const ImageMetadata &metadata) const {
    unsigned int error = 0;
    int nOutOfGamut = 0;

    unsigned char *png = nullptr;
    size_t pngSize;

    LodePNGColorType pngColor;
    switch (NChannels()) {
    case 1:
        pngColor = LCT_GREY;
        break;
    case 3:
        // TODO: it would be nice to store the color encoding used in the PNG metadata...
        pngColor = LCT_RGB;
        break;
    case 4:
        pngColor = LCT_RGBA;
        break;
    default:
        LOG_FATAL("Unexpected number of channels in WritePNG()");
    }

    if (format == PixelFormat::U256) {
        error = lodepng_encode_memory(&png, &pngSize, p8.data(), resolution.x,
                                      resolution.y, pngColor, 8 /* bitdepth */);
    } else {
        std::unique_ptr<uint8_t[]> pix8 = QuantizePixelsToU256(&nOutOfGamut);
        error = lodepng_encode_memory(&png, &pngSize, pix8.get(), resolution.x,
                                      resolution.y, pngColor, 8 /* bitdepth */);
    }

    if (nOutOfGamut > 0)
        Warning("%s: %d out of gamut pixel channels clamped to [0,1].", filename,
                nOutOfGamut);

    if (error != 0) {
        free(png);
        return StringPrintf("error encoding PNG: %s", lodepng_error_text(error));
    }

    std::string reason = WriteImageBytes(filename, png, pngSize);
    free(png);
    return reason;
}

std::string Image::WriteQOI(const std::string &filename,
                            const ImageMetadata &metadata) const {
    Image image = *this;
    void *qoiPixels = nullptr;
    int qoiSize = 0;

    qoi_desc desc;
    desc.width = resolution.x;
    desc.height = resolution.y;
    desc.channels = NChannels();
    if (Encoding() && !Encoding().Is<LinearColorEncoding>() &&
        !Encoding().Is<sRGBColorEncoding>()) {
        return "only linear and sRGB encodings are supported by QOI.";
    }
    desc.colorspace = Encoding().Is<LinearColorEncoding>() ? QOI_LINEAR : QOI_SRGB;

    if (NChannels() == 4) {
        // Try to order it as QOI expects. Though continue on if we don't
        // find these particular channel names.a
        ImageChannelDesc desc = GetChannelDesc({"R", "G", "B", "A"});
        if (desc)
            image = SelectChannels(desc);
    } else if (NChannels() == 3) {
        // Similarly try to get the channels in order..
        ImageChannelDesc desc = GetChannelDesc({"R", "G", "B"});
        if (desc)
            image = SelectChannels(desc);
    } else {
        return "only 3 and 4 channel images are supported for QOI.";
    }

    if (format == PixelFormat::U256)
        qoiPixels = qoi_encode(image.RawPointer({0, 0}), &desc, &qoiSize);
    else {
        int nOutOfGamut = 0;
        std::unique_ptr<uint8_t[]> rgba8 = QuantizePixelsToU256(&nOutOfGamut);
        if (nOutOfGamut > 0)
            Warning("%s: %d out of gamut pixel channels clamped to [0,1].", filename,
                    nOutOfGamut);

        qoiPixels = qoi_encode(rgba8.get(), &desc, &qoiSize);
    }

    if (!qoiPixels)
        return "error encoding QOI file.";
    std::string reason = WriteImageBytes(filename, qoiPixels, qoiSize);
    free(qoiPixels);
    return reason;
}

///////////////////////////////////////////////////////////////////////////
// PFM Function Definitions

/*
 * PFM reader/writer code courtesy Jiawen "Kevin" Chen
 * (http://people.csail.mit.edu/jiawen/)
 */

static constexpr bool hostLittleEndian =
#if defined(__BYTE_ORDER__)
#if __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__
    true
#elif __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__
    false
#else
#error "__BYTE_ORDER__ defined but has unexpected value"
#endif
#else
#if defined(__LITTLE_ENDIAN__) || defined(__i386__) || defined(__x86_64__) || \
    defined(_WIN32) || defined(WIN32)
    true
#elif defined(__BIG_ENDIAN__)
    false
#elif defined(__sparc) || defined(__sparc__)
    false
#else
#error "Can't detect machine endian-ness at compile-time."
#endif
#endif
    ;

#define BUFFER_SIZE 80

static inline int isWhitespace(char c) {
    return static_cast<int>(c == ' ' || c == '\n' || c == '\t');
}

// Reads a "word" from the fp and puts it into buffer and adds a null
// terminator.  i.e. it keeps reading until whitespace is reached.  Returns
// the number of characters read *not* including the whitespace, and
// returns -1 on an error.
static int readWord(FILE *fp, char *buffer, int bufferLength) {
    int n;
    int c;

    if (bufferLength < 1)
        return -1;

    n = 0;
    c = fgetc(fp);
    while (c != EOF && (isWhitespace(c) == 0) && n < bufferLength) {
        buffer[n] = c;
        ++n;
        c = fgetc(fp);
    }

    if (n < bufferLength) {
        buffer[n] = '\0';
        return n;
    }

    return -1;
}

static ImageAndMetadata ReadPFM(const std::string &filename, Allocator alloc) {
    pstd::vector<float> rgb32(alloc);
    char buffer[BUFFER_SIZE];
    size_t nFloats;
    int nChannels, width, height;
    float scale;
    bool fileLittleEndian;
    ImageMetadata metadata;

    FILE *fp = FOpenRead(filename);
    if (!fp)
        ErrorExit("%s: unable to open PFM file", filename);

    // read either "Pf" or "PF"
    if (readWord(fp, buffer, BUFFER_SIZE) == -1)
        ErrorExit("%s: unable to read PFM file", filename);

    if (strcmp(buffer, "Pf") == 0)
        nChannels = 1;
    else if (strcmp(buffer, "PF") == 0)
        nChannels = 3;
    else
        ErrorExit("%s: unable to decode PFM file type \"%c%c\"", filename, buffer[0],
                  buffer[1]);

    // read the rest of the header
    // read width
    if (readWord(fp, buffer, BUFFER_SIZE) == -1)
        goto fail;
    if (!Atoi(buffer, &width))
        ErrorExit("%s: unable to decode width \"%s\"", filename, buffer);

    // read height
    if (readWord(fp, buffer, BUFFER_SIZE) == -1)
        goto fail;
    if (!Atoi(buffer, &height))
        ErrorExit("%s: unable to decode height \"%s\"", filename, buffer);

    // read scale
    if (readWord(fp, buffer, BUFFER_SIZE) == -1)
        goto fail;
    if (!Atof(buffer, &scale))
        ErrorExit("%s: unable to decode scale \"%s\"", filename, buffer);

    // read the data
    nFloats = nChannels * size_t(width) * size_t(height);
    rgb32.resize(nFloats);
    for (int y = height - 1; y >= 0; --y)
        if (fread(&rgb32[nChannels * y * width], sizeof(float), nChannels * width, fp) !=
            nChannels * width)
            goto fail;

    // apply endian conversian and scale if appropriate
    fileLittleEndian = (scale < 0.f);
    if (hostLittleEndian ^ fileLittleEndian) {
        uint8_t bytes[4];
        for (unsigned int i = 0; i < nFloats; ++i) {
            memcpy(bytes, &rgb32[i], 4);
            pstd::swap(bytes[0], bytes[3]);
            pstd::swap(bytes[1], bytes[2]);
            memcpy(&rgb32[i], bytes, 4);
        }
    }
    if (std::abs(scale) != 1.f)
        for (unsigned int i = 0; i < nFloats; ++i)
            rgb32[i] *= std::abs(scale);

    fclose(fp);
    LOG_VERBOSE("Read PFM image %s (%d x %d)", filename, width, height);
    metadata.colorSpace = RGBColorSpace::sRGB;
    if (nChannels == 1)
        return ImageAndMetadata{Image(std::move(rgb32), {width, height}, {"Y"}),
                                metadata};
    else
        return ImageAndMetadata{Image(std::move(rgb32), {width, height}, {"R", "G", "B"}),
                                metadata};

fail:
    if (fp)
        fclose(fp);
    ErrorExit("%s: premature end of file in PFM file", filename);
}

static ImageAndMetadata ReadHDR(const std::string &filename, Allocator alloc) {
    int x, y, n;
    float *data = stbi_loadf(filename.c_str(), &x, &y, &n, 0);
    if (!data)
        ErrorExit("%s: %s", filename, stbi_failure_reason());

    pstd::vector<float> pixels(data, data + size_t(x) * size_t(y) * size_t(n), alloc);
    stbi_image_free(data);

    switch (n) {
    case 1:
        return ImageAndMetadata{Image(std::move(pixels), {x, y}, {"Y"}), ImageMetadata()};
    case 2: {
        Image image(std::move(pixels), {x, y}, {"Y", "A"});
        return ImageAndMetadata{image.SelectChannels(image.GetChannelDesc({"Y"}), alloc),
                                ImageMetadata()};
    }
    case 3:
        return ImageAndMetadata{Image(std::move(pixels), {x, y}, {"R", "G", "B"}),
                                ImageMetadata()};
    case 4: {
        Image image(std::move(pixels), {x, y}, {"R", "G", "B", "A"});
        return ImageAndMetadata{
            image.SelectChannels(image.GetChannelDesc({"R", "G", "B"}), alloc),
            ImageMetadata()};
    }
    default:
        ErrorExit("%s: %d channel image unsupported.", filename, n);
    }
}

static ImageAndMetadata ReadQOI(const std::string &filename, Allocator alloc) {
    std::string contents = ReadFileContents(filename);
    qoi_desc desc;
    void *pixels = qoi_decode(contents.data(), contents.size(), &desc, 0 /* channels */);
    CHECK(pixels != nullptr);  // qoi failure

    ImageMetadata metadata;
    metadata.colorSpace = RGBColorSpace::sRGB;

    std::vector<std::string> channelNames{"R", "G", "B"};
    if (desc.channels == 4)
        channelNames.push_back("A");
    else
        CHECK_EQ(3, desc.channels);

    CHECK(desc.colorspace == QOI_SRGB || desc.colorspace == QOI_LINEAR);
    ColorEncoding encoding =
        (desc.colorspace == QOI_SRGB) ? ColorEncoding::sRGB : ColorEncoding::Linear;

    Image image(PixelFormat::U256, Point2i(desc.width, desc.height), channelNames,
                encoding, alloc);
    std::memcpy(image.RawPointer({0, 0}), pixels,
                size_t(desc.width) * size_t(desc.height) * desc.channels);

    free(pixels);

    return ImageAndMetadata{image, metadata};
}

std::string Image::WritePFM(const std::string &filename,
                            const ImageMetadata &metadata) const {
    if (NChannels() != 3)
        return "only 3-channel images are supported for PFM.";

    FILE *fp = FOpenWrite(filename);
    if (!fp)
        return ImageFileError("cannot open PFM file");

    std::unique_ptr<float[]> scanline = std::make_unique<float[]>(3 * resolution.x);
    float scale;

    // only write 3 channel PFMs here...
    if (fprintf(fp, "PF\n") < 0)
        goto fail;

    // write the width and height, which must be positive
    if (fprintf(fp, "%d %d\n", resolution.x, resolution.y) < 0)
        goto fail;

    // write the scale, which encodes endianness
    scale = hostLittleEndian ? -1.f : 1.f;
    if (fprintf(fp, "%f\n", scale) < 0)
        goto fail;

    // write the data from bottom left to upper right as specified by
    // http://netpbm.sourceforge.net/doc/pfm.html
    // The raster is a sequence of pixels, packed one after another, with no
    // delimiters of any kind. They are grouped by row, with the pixels in each
    // row ordered left to right and the rows ordered bottom to top.
    for (int y = resolution.y - 1; y >= 0; y--) {
        for (int x = 0; x < resolution.x; ++x) {
            if (NChannels() == 1) {
                Float v = GetChannel({x, y}, 0);
                scanline[3 * x] = scanline[3 * x + 1] = scanline[3 * x + 2] = v;
            } else {
                CHECK_EQ(3, NChannels());
                for (int c = 0; c < 3; ++c)
                    // Assign element-wise in case Float is typedefed as
                    // 'double'.
                    scanline[3 * x + c] = GetChannel({x, y}, c);
            }
        }
        if (fwrite(&scanline[0], sizeof(float), 3 * resolution.x, fp) <
            (3 * resolution.x))
            goto fail;
    }

    if (ferror(fp))
        goto fail;
    if (fclose(fp) != 0)
        return ImageFileError("error closing PFM file");
    return {};

fail:
    std::string reason = ImageFileError("error writing PFM file");
    fclose(fp);
    return reason;
}
#endif

}  // namespace pbrt
