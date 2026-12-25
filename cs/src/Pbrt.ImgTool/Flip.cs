// Derived from FLIP reference implementation: https://research.nvidia.com/sites/default/files/pubs/2020-07_FLIP/flip-cpp.zip

/***************************************************************************
# Copyright (c) 2020, NVIDIA CORPORATION. All rights reserved.
#
# Redistribution and use in source and binary forms, with or without
# modification, are permitted provided that the following conditions
# are met:
#  * Redistributions of source code must retain the above copyright
#    notice, this list of conditions and the following disclaimer.
#  * Redistributions in binary form must reproduce the above copyright
#    notice, this list of conditions and the following disclaimer in the
#    documentation and/or other materials provided with the distribution.
#  * Neither the name of NVIDIA CORPORATION nor the names of its
#    contributors may be used to endorse or promote products derived
#    from this software without specific prior written permission.
#
# THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS ``AS IS'' AND ANY
# EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
# IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
# PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL THE COPYRIGHT OWNER OR
# CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL,
# EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO,
# PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
# PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY
# OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
# (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
# OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
***************************************************************************/

// FLIP: A Difference Evaluator for Alternating Images
// High Performance Graphics, 2020.
// by Pontus Andersson, Jim Nilsson, Tomas Akenine-Moller, Magnus Oskarsson, Kalle Astrom, and Mark D. Fairchild
//
// Pointer to our paper: https://research.nvidia.com/publication/2020-07_FLIP
// code by Pontus Andersson, Jim Nilsson, and Tomas Akenine-Moller
//
// C# port of pbrt-v4's src/ext/flip/flip.cpp, limited to what
// ComputeFLIPError() uses (the histogram/pooling code and the magma color
// map aren't used by imgtool).

using System.Buffers;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt.ImgTool;

public struct FLIPOptions
{
    public float ppd = 0;
    public float monitorDistance = 0.7f;
    public float monitorWidth = 0.7f;
    public float monitorResolutionX = 3840.0f;

    public FLIPOptions() { }
}

public static class Flip
{
    private const float gqc = 0.7f;
    private const float gpc = 0.4f;
    private const float gpt = 0.95f;
    private const float gw = 0.082f;
    private const float gqf = 0.5f;

    private const double M_PI = 3.14159265358979323846;

    //  Pixels per degree (PPD)
    private static float calculatePPD(float dist, float resolutionX, float monitorWidth) =>
        dist * (resolutionX / monitorWidth) * ((float)M_PI / 180.0f);

    private struct color3
    {
        public float x, y, z;

        public color3(float _x, float _y, float _z) { x = _x; y = _y; z = _z; }

        public static readonly color3 D65 = new(0.950428545377181f, 1.0f, 1.088900370798128f);

        public color3 abs() { x = MathF.Abs(x); y = MathF.Abs(y); z = MathF.Abs(z); return this; }
        // std::max(x, value) returns x unless x < value; std::min(x, value)
        // returns x unless value < x.
        public color3 max(float value)
        {
            x = (x < value) ? value : x; y = (y < value) ? value : y; z = (z < value) ? value : z;
            return this;
        }
        public color3 min(float value)
        {
            x = (value < x) ? value : x; y = (value < y) ? value : y; z = (value < z) ? value : z;
            return this;
        }

        public color3 sRGB2LinearRGB()
        {
            x = sRGB2Linear(x);
            y = sRGB2Linear(y);
            z = sRGB2Linear(z);
            return this;
        }

        public color3 LinearRGB2XYZ()    // Source: https://www.image-engineering.de/library/technotes/958-how-to-convert-between-srgb-and-ciexyz
        {                                // Assumes D65 standard illuminant
            const float a11 = 10135552.0f / 24577794.0f;
            const float a12 = 8788810.0f / 24577794.0f;
            const float a13 = 4435075.0f / 24577794.0f;
            const float a21 = 2613072.0f / 12288897.0f;
            const float a22 = 8788810.0f / 12288897.0f;
            const float a23 = 887015.0f / 12288897.0f;
            const float a31 = 1425312.0f / 73733382.0f;
            const float a32 = 8788810.0f / 73733382.0f;
            const float a33 = 70074185.0f / 73733382.0f;
            color3 v = this;
            x = a11 * v.x + a12 * v.y + a13 * v.z;
            y = a21 * v.x + a22 * v.y + a23 * v.z;
            z = a31 * v.x + a32 * v.y + a33 * v.z;
            return this;
        }

        public color3 XYZ2LinearRGB()    // Return values in linear RGB, assuming D65 standard illuminant
        {
            const float a11 = 3.241003232976358f;
            const float a12 = -1.537398969488785f;
            const float a13 = -0.498615881996363f;
            const float a21 = -0.969224252202516f;
            const float a22 = 1.875929983695176f;
            const float a23 = 0.041554226340085f;
            const float a31 = 0.055639419851975f;
            const float a32 = -0.204011206123910f;
            const float a33 = 1.057148977187533f;
            color3 v = this;
            x = a11 * v.x + a12 * v.y + a13 * v.z;
            y = a21 * v.x + a22 * v.y + a23 * v.z;
            z = a31 * v.x + a32 * v.y + a33 * v.z;
            return this;
        }

        public color3 XYZ2YCxCz() => XYZ2YCxCz(D65);

        public color3 XYZ2YCxCz(color3 reference_illuminant)     // the default illuminant is D65
        {
            color3 xyz = this;
            xyz.x /= reference_illuminant.x;
            xyz.y /= reference_illuminant.y;
            xyz.z /= reference_illuminant.z;
            float Y = 116.0f * xyz.y - 16.0f;
            float Cx = 500.0f * (xyz.x - xyz.y);
            float Cz = 200.0f * (xyz.y - xyz.z);
            x = Y;
            y = Cx;
            z = Cz;
            return this;
        }

        public color3 YCxCz2XYZ() => YCxCz2XYZ(D65);

        public color3 YCxCz2XYZ(color3 reference_illuminant)     // the default illuminant is D65
        {
            color3 YCxCz = this;
            float Yy = (YCxCz.x + 16.0f) / 116.0f;
            float Cx = YCxCz.y / 500.0f;
            float Cz = YCxCz.z / 200.0f;
            x = Yy + Cx;
            y = Yy;
            z = Yy - Cz;
            x *= reference_illuminant.x;
            y *= reference_illuminant.y;
            z *= reference_illuminant.z;
            return this;
        }

        public color3 XYZ2CIELab() => XYZ2CIELab(D65);

        public color3 XYZ2CIELab(color3 reference_illuminant)     // the default illuminant is D65
        {
            color3 xyz = this;
            xyz.abs();
            xyz.x /= reference_illuminant.x;
            xyz.y /= reference_illuminant.y;
            xyz.z /= reference_illuminant.z;
            // (The comparisons are done in double precision.)
            xyz.x = xyz.x > 0.008856 ? MathF.Pow(xyz.x, 1.0f / 3.0f) : 7.787f * xyz.x + 16.0f / 116.0f;
            xyz.y = xyz.y > 0.008856 ? MathF.Pow(xyz.y, 1.0f / 3.0f) : 7.787f * xyz.y + 16.0f / 116.0f;
            xyz.z = xyz.z > 0.008856 ? MathF.Pow(xyz.z, 1.0f / 3.0f) : 7.787f * xyz.z + 16.0f / 116.0f;
            x = 116.0f * xyz.y - 16.0f;
            y = 500.0f * (xyz.x - xyz.y);
            z = 200.0f * (xyz.y - xyz.z);
            return this;
        }
    }

    // C++'s color3 methods modify the object in place and return a reference
    // to it so that calls can be chained; these do the same for an element
    // of a color3 array.
    private static void Preprocess(ref color3 pixel)
    {
        pixel = pixel.YCxCz2XYZ();
        pixel = pixel.XYZ2LinearRGB();
        pixel = pixel.min(1.0f);
        pixel = pixel.max(0.0f);
        pixel = pixel.LinearRGB2XYZ();
        pixel = pixel.XYZ2CIELab();
    }

    private static float sRGB2Linear(float sRGBColor)
    {
        if (sRGBColor <= 0.04045f)
            return sRGBColor / 12.92f;
        else
            return MathF.Pow((sRGBColor + 0.055f) / 1.055f, 2.4f);
    }

    private static float HyAB(in color3 refPixel, in color3 testPixel)
    {
        float cityBlockDistanceL = MathF.Abs(refPixel.x - testPixel.x);
        float euclideanDistanceAB = MathF.Sqrt((refPixel.y - testPixel.y) * (refPixel.y - testPixel.y) +
                                               (refPixel.z - testPixel.z) * (refPixel.z - testPixel.z));
        return cityBlockDistanceL + euclideanDistanceAB;
    }

    private static float Gaussian(float x, float y, float sigma) =>
        MathF.Exp(-(x * x + y * y) / (2.0f * sigma * sigma));

    private sealed class FlipImage
    {
        public int mWidth = 0;
        public int mHeight = 0;
        public color3[] mPixels = [];

        public FlipImage() { }
        public FlipImage(int width, int height) => allocate(width, height);

        public FlipImage Clone() => new() { mWidth = mWidth, mHeight = mHeight, mPixels = (color3[])mPixels.Clone() };

        public void allocate(int width, int height)
        {
            mWidth = width;
            mHeight = height;
            // (std::vector::resize() keeps the existing values.)
            color3[] pixels = new color3[mWidth * mHeight];
            Array.Copy(mPixels, pixels, Math.Min(mPixels.Length, pixels.Length));
            mPixels = pixels;
        }

        public color3 get(int x, int y) => mPixels[y * mWidth + x];
        public void set(int x, int y, color3 color) => mPixels[y * mWidth + x] = color;

        private static float GaussSum(float x2, float a1, float b1, float a2, float b2)
        {
            const float pi = (float)M_PI;
            const float pi_sq = (float)(M_PI * M_PI);
            return a1 * MathF.Sqrt(pi / b1) * MathF.Exp(-pi_sq * x2 / b1) +
                   a2 * MathF.Sqrt(pi / b2) * MathF.Exp(-pi_sq * x2 / b2);
        }

        public void generateSpatialFilter(float ppd)
        {
            float deltaX = 1.0f / ppd;
            const float pi_sq = (float)(M_PI * M_PI);
            // constants for Gaussians -- see paper for details.
            color3 a1 = new(1.0f, 1.0f, 34.1f);
            color3 b1 = new(0.0047f, 0.0053f, 0.04f);
            color3 a2 = new(0.0f, 0.0f, 13.5f);
            color3 b2 = new(1.0e-5f, 1.0e-5f, 0.025f);

            float maxScaleParameter = Math.Max(Math.Max(Math.Max(b1.x, b1.y), Math.Max(b1.z, b2.x)), Math.Max(b2.y, b2.z));
            int radius = (int)MathF.Ceiling(3.0f * MathF.Sqrt(maxScaleParameter / (2.0f * pi_sq)) * ppd); // Set radius based on largest scale parameter

            int width = 2 * radius + 1;
            allocate(width, width);

            color3 filterSum = new(0.0f, 0.0f, 0.0f);
            for (int y = 0; y < width; y++)
            {
                float iy = (y - radius) * deltaX;
                for (int x = 0; x < width; x++)
                {
                    float ix = (x - radius) * deltaX;

                    float dist2 = ix * ix + iy * iy;
                    color3 value = new(GaussSum(dist2, a1.x, b1.x, a2.x, b2.x), GaussSum(dist2, a1.y, b1.y, a2.y, b2.y),
                                       GaussSum(dist2, a1.z, b1.z, a2.z, b2.z));
                    set(x, y, value);
                    filterSum = new color3(filterSum.x + value.x, filterSum.y + value.y, filterSum.z + value.z);
                }
            }

            // normalize weights
            for (int y = 0; y < width; y++)
            {
                for (int x = 0; x < width; x++)
                {
                    color3 value = get(x, y);
                    set(x, y, new color3(value.x / filterSum.x, value.y / filterSum.y, value.z / filterSum.z));
                }
            }
        }

        // assumes a filter whose weights sum to one, and we use "replicate"
        // for borders, i.e., clamp to borders
        public void convolve(FlipImage unfilteredImage, FlipImage filter)
        {
            int w = mWidth, h = mHeight;
            int fw = filter.mWidth, fh = filter.mHeight;
            int halfFilterWidth = fw / 2;
            int halfFilterHeight = fh / 2;
            color3[] srcPixels = unfilteredImage.mPixels;
            color3[] filterPixels = filter.mPixels;
            color3[] dstPixels = mPixels;
            int innerStart = Math.Min(halfFilterWidth, w);
            int innerEnd = Math.Max(innerStart, w - halfFilterWidth);

            // apply filter in parallel across rows
            System.Threading.Tasks.Parallel.For(0, h, y =>
            {
                int dstRow = y * w;
                // Left border (clamped x)
                for (int x = 0; x < innerStart; x++)
                {
                    float sx = 0.0f, sy = 0.0f, sz = 0.0f;
                    for (int iy = -halfFilterHeight; iy <= halfFilterHeight; iy++)
                    {
                        int yy = Math.Min(Math.Max(0, y + iy), h - 1);
                        int srcRow = yy * w;
                        int fRow = (iy + halfFilterHeight) * fw;
                        for (int ix = -halfFilterWidth; ix <= halfFilterWidth; ix++)
                        {
                            int xx = Math.Min(Math.Max(0, x + ix), w - 1);
                            color3 weights = filterPixels[fRow + ix + halfFilterWidth];
                            color3 srcColor = srcPixels[srcRow + xx];
                            sx += weights.x * srcColor.x;
                            sy += weights.y * srcColor.y;
                            sz += weights.z * srcColor.z;
                        }
                    }
                    dstPixels[dstRow + x] = new color3(sx, sy, sz);
                }

                // Interior (no x clamp needed)
                for (int x = innerStart; x < innerEnd; x++)
                {
                    float sx = 0.0f, sy = 0.0f, sz = 0.0f;
                    int xBase = x - halfFilterWidth;
                    for (int iy = -halfFilterHeight; iy <= halfFilterHeight; iy++)
                    {
                        int yy = Math.Min(Math.Max(0, y + iy), h - 1);
                        int srcIdx = yy * w + xBase;
                        int fIdx = (iy + halfFilterHeight) * fw;
                        for (int k = 0; k < fw; k++)
                        {
                            color3 weights = filterPixels[fIdx + k];
                            color3 srcColor = srcPixels[srcIdx + k];
                            sx += weights.x * srcColor.x;
                            sy += weights.y * srcColor.y;
                            sz += weights.z * srcColor.z;
                        }
                    }
                    dstPixels[dstRow + x] = new color3(sx, sy, sz);
                }

                // Right border (clamped x)
                for (int x = innerEnd; x < w; x++)
                {
                    float sx = 0.0f, sy = 0.0f, sz = 0.0f;
                    for (int iy = -halfFilterHeight; iy <= halfFilterHeight; iy++)
                    {
                        int yy = Math.Min(Math.Max(0, y + iy), h - 1);
                        int srcRow = yy * w;
                        int fRow = (iy + halfFilterHeight) * fw;
                        for (int ix = -halfFilterWidth; ix <= halfFilterWidth; ix++)
                        {
                            int xx = Math.Min(Math.Max(0, x + ix), w - 1);
                            color3 weights = filterPixels[fRow + ix + halfFilterWidth];
                            color3 srcColor = srcPixels[srcRow + xx];
                            sx += weights.x * srcColor.x;
                            sy += weights.y * srcColor.y;
                            sz += weights.z * srcColor.z;
                        }
                    }
                    dstPixels[dstRow + x] = new color3(sx, sy, sz);
                }
            });
        }

        public void huntAdjustment()
        {
            for (int i = 0; i < mPixels.Length; ++i)
            {
                ref color3 pixel = ref mPixels[i];
                pixel.y = Hunt(pixel.x, pixel.y);
                pixel.z = Hunt(pixel.x, pixel.z);
            }
        }

        // implements spatial filter and Hunt adjustment
        public void preprocess(FlipImage filter)
        {
            // convolve with CSF filters
            FlipImage inputImage = Clone();              // copy the input image
            convolve(inputImage, filter);

            // the result after the spatial filter is in YCxCz. Clamp and
            // transform this->mPixels to L*a*b
            for (int i = 0; i < mPixels.Length; ++i)
                Preprocess(ref mPixels[i]);

            huntAdjustment();
        }

        public void computeColorDifference(FlipImage preprocessedReference, FlipImage preprocessedTest)
        {
            allocate(preprocessedReference.mWidth, preprocessedReference.mHeight);

            float cmax = computeMaxDistance();
            float pccmax = gpc * cmax;

            // compute difference in HyAB and redistribute errors
            for (int y = 0; y < mHeight; y++)
            {
                for (int x = 0; x < mWidth; x++)
                {
                    // compute difference in HyAB
                    color3 refPixel = preprocessedReference.get(x, y);
                    color3 testPixel = preprocessedTest.get(x, y);
                    float error = HyAB(refPixel, testPixel);

                    error = MathF.Pow(error, gqc);

                    // Re-map error to the [0, 1] range. Values between 0 and
                    // pccmax are mapped to the range [0, gpt], while the rest
                    // are mapped to the range (gpt, 1]
                    if (error < pccmax)
                        error *= gpt / pccmax;
                    else
                        error = gpt + ((error - pccmax) / (cmax - pccmax)) * (1.0f - gpt);

                    set(x, y, new color3(error, 0.0f, 0.0f));
                }
            }
        }

        public void generateDetectionFilters(float ppd, bool pointDetector)
        {
            float stdDev = 0.5f * gw * ppd;
            int radius = (int)MathF.Ceiling(3.0f * stdDev);
            int width = 2 * radius + 1;

            allocate(width, width);

            float weightX, weightY;
            float negativeWeightsSumX = 0.0f;
            float positiveWeightsSumX = 0.0f;
            float negativeWeightsSumY = 0.0f;
            float positiveWeightsSumY = 0.0f;

            for (int y = 0; y < width; y++)
            {
                int yy = y - radius;
                for (int x = 0; x < width; x++)
                {
                    int xx = x - radius;
                    float G = Gaussian((float)xx, (float)yy, stdDev);
                    if (pointDetector)
                    {
                        weightX = ((float)xx * (float)xx / (stdDev * stdDev) - 1.0f) * G;
                        weightY = ((float)yy * (float)yy / (stdDev * stdDev) - 1.0f) * G;
                    }
                    else
                    {
                        weightX = -(float)xx * G;
                        weightY = -(float)yy * G;
                    }
                    set(x, y, new color3(weightX, weightY, 0.0f));

                    if (weightX > 0.0f)
                        positiveWeightsSumX += weightX;
                    else
                        negativeWeightsSumX += -weightX;

                    if (weightY > 0.0f)
                        positiveWeightsSumY += weightY;
                    else
                        negativeWeightsSumY += -weightY;
                }
            }

            // Normalize positive weights to sum to 1 and negative weights to sum to -1
            for (int y = 0; y < width; y++)
            {
                for (int x = 0; x < width; x++)
                {
                    color3 p = get(x, y);

                    set(x, y, new color3(p.x / (p.x > 0.0f ? positiveWeightsSumX : negativeWeightsSumX),
                                         p.y / (p.y > 0.0f ? positiveWeightsSumY : negativeWeightsSumY), 0.0f));
                }
            }
        }

        public void computeFeatureDifference(FlipImage refImage, FlipImage testImage, float ppd)
        {
            allocate(refImage.mWidth, testImage.mHeight);

            // make copy of ref and test images and extract and normalize achromatic component
            FlipImage refGray = refImage.Clone();
            FlipImage testGray = testImage.Clone();
            for (int i = 0; i < refGray.mPixels.Length; ++i)
            {
                float c = (refGray.mPixels[i].x + 16.0f) / 116.0f;   // make it [0,1]
                refGray.mPixels[i] = new color3(c, c, 0.0f);         // luminance [0,1] stored in both x and y since we apply both horizontal and verticals filters at the same time
            }

            for (int i = 0; i < testGray.mPixels.Length; ++i)
            {
                float c = (testGray.mPixels[i].x + 16.0f) / 116.0f;  // make it [0,1]
                testGray.mPixels[i] = new color3(c, c, 0.0f);        // luminance [0,1] stored in both x and y since we apply both horizontal and verticals filters at the same time
            }

            FlipImage edgesReference = new(mWidth, mHeight);
            FlipImage pointsReference = new(mWidth, mHeight);
            FlipImage edgesTest = new(mWidth, mHeight);
            FlipImage pointsTest = new(mWidth, mHeight);

            FlipImage edgeFilters = new();
            FlipImage pointFilters = new();
            edgeFilters.generateDetectionFilters(ppd, false); // contains both horiontal and vertical filter
            pointFilters.generateDetectionFilters(ppd, true); // contains both horiontal and vertical filter

            edgesReference.convolve(refGray, edgeFilters);
            edgesTest.convolve(testGray, edgeFilters);
            pointsReference.convolve(refGray, pointFilters);
            pointsTest.convolve(testGray, pointFilters);

            float normalizationFactor = 1.0f / MathF.Sqrt(2.0f);
            color3 p;
            for (int y = 0; y < mHeight; y++)
            {
                for (int x = 0; x < mWidth; x++)
                {
                    p = edgesReference.get(x, y);
                    float edgeValueRef = MathF.Sqrt(p.x * p.x + p.y * p.y);
                    p = edgesTest.get(x, y);
                    float edgeValueTest = MathF.Sqrt(p.x * p.x + p.y * p.y);
                    p = pointsReference.get(x, y);
                    float pointValueRef = MathF.Sqrt(p.x * p.x + p.y * p.y);
                    p = pointsTest.get(x, y);
                    float pointValueTest = MathF.Sqrt(p.x * p.x + p.y * p.y);

                    float edgeDifference = MathF.Abs(edgeValueRef - edgeValueTest);
                    float pointDifference = MathF.Abs(pointValueRef - pointValueTest);

                    // (std::max(a, b) is b only if a < b.)
                    float featureDifference = MathF.Pow(
                        normalizationFactor * (edgeDifference < pointDifference ? pointDifference : edgeDifference), gqf);

                    set(x, y, new color3(featureDifference, 0.0f, 0.0f));
                }
            }
        }

        public void computeFLIPError(FlipImage refImage, FlipImage testImage, float ppd)
        {
            // Transform refImage and testImage to YCxCz opponent space
            for (int i = 0; i < refImage.mPixels.Length; ++i)
                refImage.mPixels[i] = refImage.mPixels[i].sRGB2LinearRGB().LinearRGB2XYZ().XYZ2YCxCz();
            for (int i = 0; i < testImage.mPixels.Length; ++i)
                testImage.mPixels[i] = testImage.mPixels[i].sRGB2LinearRGB().LinearRGB2XYZ().XYZ2YCxCz();

            // Color pipeline
            // Preprocess images
            FlipImage preprocessedReference = refImage.Clone();
            FlipImage preprocessedTest = testImage.Clone();
            FlipImage filter = new();
            filter.generateSpatialFilter(ppd);
            preprocessedReference.preprocess(filter);
            preprocessedTest.preprocess(filter);
            // Compute color difference
            FlipImage colorDifference = new();
            colorDifference.computeColorDifference(preprocessedReference, preprocessedTest);

            // Feature pipeline
            FlipImage featureDifference = new();
            featureDifference.computeFeatureDifference(refImage, testImage, ppd);

            // Final error
            allocate(colorDifference.mWidth, colorDifference.mHeight);
            for (int y = 0; y < mHeight; y++)
            {
                for (int x = 0; x < mWidth; x++)
                {
                    float cdiff = colorDifference.get(x, y).x;
                    float fdiff = featureDifference.get(x, y).x;
                    float errorFLIP = MathF.Pow(cdiff, 1.0f - fdiff);
                    set(x, y, new color3(errorFLIP, errorFLIP, errorFLIP));
                }
            }
        }
    }

    private static float Hunt(float luminance, float chrominance) => 0.01f * luminance * chrominance;

    private static float computeMaxDistance()
    {
        color3 greenLab = new(0.0f, 1.0f, 0.0f);     // in RGB to start with
        color3 blueLab = new(0.0f, 0.0f, 1.0f);
        greenLab = greenLab.LinearRGB2XYZ().XYZ2CIELab();          // now in Lab
        blueLab = blueLab.LinearRGB2XYZ().XYZ2CIELab();
        color3 greenLabHunt = new(greenLab.x, Hunt(greenLab.x, greenLab.y), Hunt(greenLab.x, greenLab.z));
        color3 blueLabHunt = new(blueLab.x, Hunt(blueLab.x, blueLab.y), Hunt(blueLab.x, blueLab.z));

        return MathF.Pow(HyAB(greenLabHunt, blueLabHunt), gqc);
    }

    // -------------------------------------------------------------------------
    // Fast Separable 1D+1D Even/Odd Symmetric AVX2 FMA FLIP Implementation
    // -------------------------------------------------------------------------

    private static void ParallelRows(int height, Action<int, int> fn)
    {
        if (height < 32)
        {
            fn(0, height);
            return;
        }
        if (ParallelJob.threadPool != null)
        {
            if (RunningThreads() <= 1)
            {
                fn(0, height);
                return;
            }
            ParallelFor(0, height, (long y0, long y1) => fn((int)y0, (int)y1));
            return;
        }
        int nThreads = Math.Min(height, Math.Max(1, Environment.ProcessorCount));
        int chunk = Math.Max(4, height / (nThreads * 4));
        int nChunks = (height + chunk - 1) / chunk;
        System.Threading.Tasks.Parallel.For(0, nChunks, c =>
        {
            int y0 = c * chunk;
            int y1 = Math.Min(y0 + chunk, height);
            fn(y0, y1);
        });
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float FastSRGB2Linear(float v)
    {
        if (v <= 0.04045f)
            return v * (1.0f / 12.92f);
        if (v <= 1.0f)
        {
            // Enoki minimax rational approximation (max err < 1e-6 on [0.04045, 1])
            float p = (((-36.04572663838034f * v - 47.46726633009393f) * v -
                        11.199318357635072f) * v -
                       0.7386328024653209f) * v -
                      0.0163933279112946f;
            float q = (((v - 18.225745396846637f) * v - 59.096406619244426f) * v -
                       19.140923959601675f) * v -
                      0.004261480793199332f;
            return (p / q) * v;
        }
        return MathF.Pow((v + 0.055f) / 1.055f, 2.4f);
    }

    // Fast exact-precision float cube root for x > 0.008856f (2 Halley steps -> < 1 ULP)
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static float FastCbrtPos(float x)
    {
        uint bits = BitConverter.SingleToUInt32Bits(x);
        bits = (uint)(((ulong)bits * 0x55555556UL) >> 32) + 0x2a517d47u;
        float y = BitConverter.UInt32BitsToSingle(bits);
        float y3 = y * y * y;
        y = y * (y3 + 2.0f * x) / (2.0f * y3 + x);
        y3 = y * y * y;
        y = y * (y3 + 2.0f * x) / (2.0f * y3 + x);
        return y;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector256<float> FastCbrt8Pos(Vector256<float> x)
    {
        Vector256<uint> xi = x.AsUInt32();
        Vector256<uint> mult = Vector256.Create(0x55555556u);
        Vector256<uint> bias = Vector256.Create(0x2a517d47u);
        Vector256<ulong> even = Avx2.ShiftRightLogical(Avx2.Multiply(xi, mult), 32);
        Vector256<ulong> odd = Avx2.Multiply(Avx2.ShiftRightLogical(xi.AsUInt64(), 32).AsUInt32(), mult);
        Vector256<uint> yi = Avx2.Add(Avx2.Blend(even.AsUInt32(), odd.AsUInt32(), 0xAA), bias);
        Vector256<float> y = yi.AsSingle();
        Vector256<float> twoX = Avx.Add(x, x);
        for (int iter = 0; iter < 2; ++iter)
        {
            Vector256<float> y3 = Avx.Multiply(Avx.Multiply(y, y), y);
            Vector256<float> num = Avx.Add(y3, twoX);
            Vector256<float> den = Avx.Add(Avx.Add(y3, y3), x);
            y = Avx.Multiply(y, Avx.Divide(num, den));
        }
        return y;
    }

    private static int TrimKernelRadius(float[] kHalf, int r)
    {
        while (r > 0 && MathF.Abs(kHalf[r]) < 1e-9f)
            --r;
        return r;
    }

    // Symmetric (even) 1D horizontal convolution: kHalf[0] = center, kHalf[1..r] = symmetric taps
    private static unsafe void Convolve1DH_Even(float[] src, float[] dst, int w, int h, float[] kHalf, int r)
    {
        ParallelRows(h, (y0, y1) =>
        {
            int padLen = w + 2 * r + 16;
            float[] padArr = ArrayPool<float>.Shared.Rent(padLen);
            try
            {
                fixed (float* pSrc = src)
                fixed (float* pDst = dst)
                fixed (float* pK = kHalf)
                fixed (float* pPad = padArr)
                {
                    float k0 = pK[0];
                    float* pCenter = pPad + r;
                    long rowBytes = (long)w * sizeof(float);

                    for (int y = y0; y < y1; ++y)
                    {
                        float* sRow = pSrc + (nint)y * w;
                        float* dRow = pDst + (nint)y * w;
                        float leftVal = sRow[0];
                        float rightVal = sRow[w - 1];
                        for (int i = 0; i < r; ++i)
                            pPad[i] = leftVal;
                        Buffer.MemoryCopy(sRow, pCenter, rowBytes, rowBytes);
                        float* pRight = pCenter + w;
                        for (int i = 0; i < r + 16; ++i)
                            pRight[i] = rightVal;

                        int x = 0;
                        if (Avx2.IsSupported && Fma.IsSupported)
                        {
                            Vector256<float> vk0 = Vector256.Create(k0);
                            for (; x + 16 <= w; x += 16)
                            {
                                Vector256<float> acc0 = Avx.Multiply(Avx.LoadVector256(pCenter + x), vk0);
                                Vector256<float> acc1 = Avx.Multiply(Avx.LoadVector256(pCenter + x + 8), vk0);
                                for (int d = 1; d <= r; ++d)
                                {
                                    Vector256<float> vk = Vector256.Create(pK[d]);
                                    Vector256<float> s0 = Avx.Add(Avx.LoadVector256(pCenter + x - d),
                                                                  Avx.LoadVector256(pCenter + x + d));
                                    Vector256<float> s1 = Avx.Add(Avx.LoadVector256(pCenter + x + 8 - d),
                                                                  Avx.LoadVector256(pCenter + x + 8 + d));
                                    acc0 = Fma.MultiplyAdd(s0, vk, acc0);
                                    acc1 = Fma.MultiplyAdd(s1, vk, acc1);
                                }
                                Avx.Store(dRow + x, acc0);
                                Avx.Store(dRow + x + 8, acc1);
                            }
                            for (; x + 8 <= w; x += 8)
                            {
                                Vector256<float> acc0 = Avx.Multiply(Avx.LoadVector256(pCenter + x), vk0);
                                for (int d = 1; d <= r; ++d)
                                {
                                    Vector256<float> vk = Vector256.Create(pK[d]);
                                    Vector256<float> s0 = Avx.Add(Avx.LoadVector256(pCenter + x - d),
                                                                  Avx.LoadVector256(pCenter + x + d));
                                    acc0 = Fma.MultiplyAdd(s0, vk, acc0);
                                }
                                Avx.Store(dRow + x, acc0);
                            }
                        }
                        for (; x < w; ++x)
                        {
                            float acc = pCenter[x] * k0;
                            for (int d = 1; d <= r; ++d)
                                acc += (pCenter[x - d] + pCenter[x + d]) * pK[d];
                            dRow[x] = acc;
                        }
                    }
                }
            }
            finally
            {
                ArrayPool<float>.Shared.Return(padArr);
            }
        });
    }

    // Symmetric (even) 1D vertical convolution
    private static unsafe void Convolve1DV_Even(float[] src, float[] dst, int w, int h, float[] kHalf, int r)
    {
        ParallelRows(h, (y0, y1) =>
        {
            fixed (float* pSrc = src)
            fixed (float* pDst = dst)
            fixed (float* pK = kHalf)
            {
                float k0 = pK[0];
                for (int y = y0; y < y1; ++y)
                {
                    float* rowC = pSrc + (nint)y * w;
                    float* dRow = pDst + (nint)y * w;
                    int x = 0;
                    if (Avx2.IsSupported && Fma.IsSupported)
                    {
                        Vector256<float> vk0 = Vector256.Create(k0);
                        for (; x + 16 <= w; x += 16)
                        {
                            Vector256<float> acc0 = Avx.Multiply(Avx.LoadVector256(rowC + x), vk0);
                            Vector256<float> acc1 = Avx.Multiply(Avx.LoadVector256(rowC + x + 8), vk0);
                            for (int d = 1; d <= r; ++d)
                            {
                                int yLo = y - d < 0 ? 0 : y - d;
                                int yHi = y + d >= h ? h - 1 : y + d;
                                float* rLo = pSrc + (nint)yLo * w + x;
                                float* rHi = pSrc + (nint)yHi * w + x;
                                Vector256<float> vk = Vector256.Create(pK[d]);
                                acc0 = Fma.MultiplyAdd(Avx.Add(Avx.LoadVector256(rLo), Avx.LoadVector256(rHi)), vk, acc0);
                                acc1 = Fma.MultiplyAdd(Avx.Add(Avx.LoadVector256(rLo + 8), Avx.LoadVector256(rHi + 8)), vk, acc1);
                            }
                            Avx.Store(dRow + x, acc0);
                            Avx.Store(dRow + x + 8, acc1);
                        }
                        for (; x + 8 <= w; x += 8)
                        {
                            Vector256<float> acc0 = Avx.Multiply(Avx.LoadVector256(rowC + x), vk0);
                            for (int d = 1; d <= r; ++d)
                            {
                                int yLo = y - d < 0 ? 0 : y - d;
                                int yHi = y + d >= h ? h - 1 : y + d;
                                float* rLo = pSrc + (nint)yLo * w + x;
                                float* rHi = pSrc + (nint)yHi * w + x;
                                Vector256<float> vk = Vector256.Create(pK[d]);
                                acc0 = Fma.MultiplyAdd(Avx.Add(Avx.LoadVector256(rLo), Avx.LoadVector256(rHi)), vk, acc0);
                            }
                            Avx.Store(dRow + x, acc0);
                        }
                    }
                    for (; x < w; ++x)
                    {
                        float acc = rowC[x] * k0;
                        for (int d = 1; d <= r; ++d)
                        {
                            int yLo = y - d < 0 ? 0 : y - d;
                            int yHi = y + d >= h ? h - 1 : y + d;
                            acc += (pSrc[(nint)yLo * w + x] + pSrc[(nint)yHi * w + x]) * pK[d];
                        }
                        dRow[x] = acc;
                    }
                }
            }
        });
    }

    // Fused dual vertical even convolution: dst = w1 * V(src1, k1) + w2 * V(src2, k2)
    private static unsafe void Convolve1DV_DualEven(float[] src1, float[] src2, float[] dst, int w, int h,
                                                    float[] k1, int r1, float w1, float[] k2, int r2, float w2)
    {
        ParallelRows(h, (y0, y1) =>
        {
            fixed (float* pSrc1 = src1)
            fixed (float* pSrc2 = src2)
            fixed (float* pDst = dst)
            fixed (float* pK1 = k1)
            fixed (float* pK2 = k2)
            {
                float k1_0 = pK1[0], k2_0 = pK2[0];
                for (int y = y0; y < y1; ++y)
                {
                    float* c1 = pSrc1 + (nint)y * w;
                    float* c2 = pSrc2 + (nint)y * w;
                    float* dRow = pDst + (nint)y * w;
                    int x = 0;
                    if (Avx2.IsSupported && Fma.IsSupported)
                    {
                        Vector256<float> vk10 = Vector256.Create(k1_0);
                        Vector256<float> vk20 = Vector256.Create(k2_0);
                        Vector256<float> vw1 = Vector256.Create(w1);
                        Vector256<float> vw2 = Vector256.Create(w2);
                        for (; x + 8 <= w; x += 8)
                        {
                            Vector256<float> a1 = Avx.Multiply(Avx.LoadVector256(c1 + x), vk10);
                            for (int d = 1; d <= r1; ++d)
                            {
                                int yLo = y - d < 0 ? 0 : y - d;
                                int yHi = y + d >= h ? h - 1 : y + d;
                                Vector256<float> s = Avx.Add(Avx.LoadVector256(pSrc1 + (nint)yLo * w + x),
                                                             Avx.LoadVector256(pSrc1 + (nint)yHi * w + x));
                                a1 = Fma.MultiplyAdd(s, Vector256.Create(pK1[d]), a1);
                            }
                            Vector256<float> a2 = Avx.Multiply(Avx.LoadVector256(c2 + x), vk20);
                            for (int d = 1; d <= r2; ++d)
                            {
                                int yLo = y - d < 0 ? 0 : y - d;
                                int yHi = y + d >= h ? h - 1 : y + d;
                                Vector256<float> s = Avx.Add(Avx.LoadVector256(pSrc2 + (nint)yLo * w + x),
                                                             Avx.LoadVector256(pSrc2 + (nint)yHi * w + x));
                                a2 = Fma.MultiplyAdd(s, Vector256.Create(pK2[d]), a2);
                            }
                            Avx.Store(dRow + x, Fma.MultiplyAdd(a1, vw1, Avx.Multiply(a2, vw2)));
                        }
                    }
                    for (; x < w; ++x)
                    {
                        float a1 = c1[x] * k1_0;
                        for (int d = 1; d <= r1; ++d)
                        {
                            int yLo = y - d < 0 ? 0 : y - d;
                            int yHi = y + d >= h ? h - 1 : y + d;
                            a1 += (pSrc1[(nint)yLo * w + x] + pSrc1[(nint)yHi * w + x]) * pK1[d];
                        }
                        float a2 = c2[x] * k2_0;
                        for (int d = 1; d <= r2; ++d)
                        {
                            int yLo = y - d < 0 ? 0 : y - d;
                            int yHi = y + d >= h ? h - 1 : y + d;
                            a2 += (pSrc2[(nint)yLo * w + x] + pSrc2[(nint)yHi * w + x]) * pK2[d];
                        }
                        dRow[x] = w1 * a1 + w2 * a2;
                    }
                }
            }
        });
    }

    // Fused horizontal pass for feature detection: outputs both edgeX (odd kernel) & pointX (even kernel)
    private static unsafe void Convolve1DH_EdgePoint(float[] src, float[] dstEdge, float[] dstPoint, int w, int h,
                                                     float[] kEdgePos, float[] kPointHalf, int r)
    {
        ParallelRows(h, (y0, y1) =>
        {
            int padLen = w + 2 * r + 16;
            float[] padArr = ArrayPool<float>.Shared.Rent(padLen);
            try
            {
                fixed (float* pSrc = src)
                fixed (float* pDstE = dstEdge)
                fixed (float* pDstP = dstPoint)
                fixed (float* pKE = kEdgePos)
                fixed (float* pKP = kPointHalf)
                fixed (float* pPad = padArr)
                {
                    float kp0 = pKP[0];
                    float* pC = pPad + r;
                    long rowBytes = (long)w * sizeof(float);

                    for (int y = y0; y < y1; ++y)
                    {
                        float* sRow = pSrc + (nint)y * w;
                        float* eRow = pDstE + (nint)y * w;
                        float* pRow = pDstP + (nint)y * w;
                        float leftVal = sRow[0], rightVal = sRow[w - 1];
                        for (int i = 0; i < r; ++i)
                            pPad[i] = leftVal;
                        Buffer.MemoryCopy(sRow, pC, rowBytes, rowBytes);
                        float* pRight = pC + w;
                        for (int i = 0; i < r + 16; ++i)
                            pRight[i] = rightVal;

                        int x = 0;
                        if (Avx2.IsSupported && Fma.IsSupported)
                        {
                            Vector256<float> vkp0 = Vector256.Create(kp0);
                            for (; x + 8 <= w; x += 8)
                            {
                                Vector256<float> accE = Vector256<float>.Zero;
                                Vector256<float> accP = Avx.Multiply(Avx.LoadVector256(pC + x), vkp0);
                                for (int d = 1; d <= r; ++d)
                                {
                                    Vector256<float> vLo = Avx.LoadVector256(pC + x - d);
                                    Vector256<float> vHi = Avx.LoadVector256(pC + x + d);
                                    accE = Fma.MultiplyAdd(Avx.Subtract(vHi, vLo), Vector256.Create(pKE[d]), accE);
                                    accP = Fma.MultiplyAdd(Avx.Add(vHi, vLo), Vector256.Create(pKP[d]), accP);
                                }
                                Avx.Store(eRow + x, accE);
                                Avx.Store(pRow + x, accP);
                            }
                        }
                        for (; x < w; ++x)
                        {
                            float accE = 0.0f;
                            float accP = pC[x] * kp0;
                            for (int d = 1; d <= r; ++d)
                            {
                                float vLo = pC[x - d], vHi = pC[x + d];
                                accE += (vHi - vLo) * pKE[d];
                                accP += (vHi + vLo) * pKP[d];
                            }
                            eRow[x] = accE;
                            pRow[x] = accP;
                        }
                    }
                }
            }
            finally
            {
                ArrayPool<float>.Shared.Return(padArr);
            }
        });
    }

    // Fused vertical edge/point pass combining with edgeX/pointX to produce sqrt(ex^2+ey^2), sqrt(px^2+py^2)
    private static unsafe void Convolve1DV_EdgePointMag(float[] src, float[] edgeX, float[] pointX,
                                                        float[] edgeMag, float[] pointMag, int w, int h,
                                                        float[] kEdgePos, float[] kPointHalf, int r)
    {
        ParallelRows(h, (y0, y1) =>
        {
            fixed (float* pSrc = src)
            fixed (float* pEX = edgeX)
            fixed (float* pPX = pointX)
            fixed (float* pEM = edgeMag)
            fixed (float* pPM = pointMag)
            fixed (float* pKE = kEdgePos)
            fixed (float* pKP = kPointHalf)
            {
                float kp0 = pKP[0];
                for (int y = y0; y < y1; ++y)
                {
                    float* rowC = pSrc + (nint)y * w;
                    float* exRow = pEX + (nint)y * w;
                    float* pxRow = pPX + (nint)y * w;
                    float* emRow = pEM + (nint)y * w;
                    float* pmRow = pPM + (nint)y * w;
                    int x = 0;
                    if (Avx2.IsSupported && Fma.IsSupported)
                    {
                        Vector256<float> vkp0 = Vector256.Create(kp0);
                        for (; x + 8 <= w; x += 8)
                        {
                            Vector256<float> ey = Vector256<float>.Zero;
                            Vector256<float> py = Avx.Multiply(Avx.LoadVector256(rowC + x), vkp0);
                            for (int d = 1; d <= r; ++d)
                            {
                                int yLo = y - d < 0 ? 0 : y - d;
                                int yHi = y + d >= h ? h - 1 : y + d;
                                Vector256<float> vLo = Avx.LoadVector256(pSrc + (nint)yLo * w + x);
                                Vector256<float> vHi = Avx.LoadVector256(pSrc + (nint)yHi * w + x);
                                ey = Fma.MultiplyAdd(Avx.Subtract(vHi, vLo), Vector256.Create(pKE[d]), ey);
                                py = Fma.MultiplyAdd(Avx.Add(vHi, vLo), Vector256.Create(pKP[d]), py);
                            }
                            Vector256<float> ex = Avx.LoadVector256(exRow + x);
                            Vector256<float> px = Avx.LoadVector256(pxRow + x);
                            Avx.Store(emRow + x, Avx.Sqrt(Fma.MultiplyAdd(ex, ex, Avx.Multiply(ey, ey))));
                            Avx.Store(pmRow + x, Avx.Sqrt(Fma.MultiplyAdd(px, px, Avx.Multiply(py, py))));
                        }
                    }
                    for (; x < w; ++x)
                    {
                        float ey = 0.0f;
                        float py = rowC[x] * kp0;
                        for (int d = 1; d <= r; ++d)
                        {
                            int yLo = y - d < 0 ? 0 : y - d;
                            int yHi = y + d >= h ? h - 1 : y + d;
                            float vLo = pSrc[(nint)yLo * w + x];
                            float vHi = pSrc[(nint)yHi * w + x];
                            ey += (vHi - vLo) * pKE[d];
                            py += (vHi + vLo) * pKP[d];
                        }
                        float ex = exRow[x], px = pxRow[x];
                        emRow[x] = MathF.Sqrt(ex * ex + ey * ey);
                        pmRow[x] = MathF.Sqrt(px * px + py * py);
                    }
                }
            }
        });
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void YCxCzToHuntLabScalar(float Yc, float Cx, float Cz, out float oL, out float oa, out float ob)
    {
        const float d65X = 0.950428545377181f;
        const float d65Z = 1.088900370798128f;
        const float invD65X = 1.0f / d65X;
        const float invD65Z = 1.0f / d65Z;
        const float inv116 = 1.0f / 116.0f;
        const float inv500 = 1.0f / 500.0f;
        const float inv200 = 1.0f / 200.0f;
        const float k16_116 = 16.0f / 116.0f;
        const float m11 = 10135552.0f / 24577794.0f;
        const float m12 = 8788810.0f / 24577794.0f;
        const float m13 = 4435075.0f / 24577794.0f;
        const float m21 = 2613072.0f / 12288897.0f;
        const float m22 = 8788810.0f / 12288897.0f;
        const float m23 = 887015.0f / 12288897.0f;
        const float m31 = 1425312.0f / 73733382.0f;
        const float m32 = 8788810.0f / 73733382.0f;
        const float m33 = 70074185.0f / 73733382.0f;
        const float xyz2rgb11 = 3.241003232976358f, xyz2rgb12 = -1.537398969488785f, xyz2rgb13 = -0.498615881996363f;
        const float xyz2rgb21 = -0.969224252202516f, xyz2rgb22 = 1.875929983695176f, xyz2rgb23 = 0.041554226340085f;
        const float xyz2rgb31 = 0.055639419851975f, xyz2rgb32 = -0.204011206123910f, xyz2rgb33 = 1.057148977187533f;

        float Yy = (Yc + 16.0f) * inv116;
        float X = (Yy + Cx * inv500) * d65X;
        float Y = Yy;
        float Z = (Yy - Cz * inv200) * d65Z;
        float r = Math.Min(1.0f, Math.Max(0.0f, xyz2rgb11 * X + xyz2rgb12 * Y + xyz2rgb13 * Z));
        float g = Math.Min(1.0f, Math.Max(0.0f, xyz2rgb21 * X + xyz2rgb22 * Y + xyz2rgb23 * Z));
        float b = Math.Min(1.0f, Math.Max(0.0f, xyz2rgb31 * X + xyz2rgb32 * Y + xyz2rgb33 * Z));
        float xn = MathF.Abs(m11 * r + m12 * g + m13 * b) * invD65X;
        float yn = MathF.Abs(m21 * r + m22 * g + m23 * b);
        float zn = MathF.Abs(m31 * r + m32 * g + m33 * b) * invD65Z;
        float fx = xn > 0.008856f ? FastCbrtPos(xn) : 7.787f * xn + k16_116;
        float fy = yn > 0.008856f ? FastCbrtPos(yn) : 7.787f * yn + k16_116;
        float fz = zn > 0.008856f ? FastCbrtPos(zn) : 7.787f * zn + k16_116;
        oL = 116.0f * fy - 16.0f;
        float h = 0.01f * oL;
        oa = h * 500.0f * (fx - fy);
        ob = h * 200.0f * (fy - fz);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static void YCxCzToHuntLab8(
        Vector256<float> vYc, Vector256<float> vCx, Vector256<float> vCz,
        out Vector256<float> oL, out Vector256<float> oa, out Vector256<float> ob)
    {
        const float d65X = 0.950428545377181f;
        const float d65Z = 1.088900370798128f;
        const float invD65X = 1.0f / d65X;
        const float invD65Z = 1.0f / d65Z;
        const float inv116 = 1.0f / 116.0f;
        const float inv500 = 1.0f / 500.0f;
        const float inv200 = 1.0f / 200.0f;
        const float k16_116 = 16.0f / 116.0f;
        const float m11 = 10135552.0f / 24577794.0f;
        const float m12 = 8788810.0f / 24577794.0f;
        const float m13 = 4435075.0f / 24577794.0f;
        const float m21 = 2613072.0f / 12288897.0f;
        const float m22 = 8788810.0f / 12288897.0f;
        const float m23 = 887015.0f / 12288897.0f;
        const float m31 = 1425312.0f / 73733382.0f;
        const float m32 = 8788810.0f / 73733382.0f;
        const float m33 = 70074185.0f / 73733382.0f;
        const float xyz2rgb11 = 3.241003232976358f, xyz2rgb12 = -1.537398969488785f, xyz2rgb13 = -0.498615881996363f;
        const float xyz2rgb21 = -0.969224252202516f, xyz2rgb22 = 1.875929983695176f, xyz2rgb23 = 0.041554226340085f;
        const float xyz2rgb31 = 0.055639419851975f, xyz2rgb32 = -0.204011206123910f, xyz2rgb33 = 1.057148977187533f;

        Vector256<float> v16 = Vector256.Create(16.0f);
        Vector256<float> Yy = Avx.Multiply(Avx.Add(vYc, v16), Vector256.Create(inv116));
        Vector256<float> X = Avx.Multiply(Fma.MultiplyAdd(vCx, Vector256.Create(inv500), Yy), Vector256.Create(d65X));
        Vector256<float> Y = Yy;
        Vector256<float> Z = Avx.Multiply(Fma.MultiplyAddNegated(vCz, Vector256.Create(inv200), Yy), Vector256.Create(d65Z));

        Vector256<float> vZero = Vector256<float>.Zero;
        Vector256<float> vOne = Vector256.Create(1.0f);
        Vector256<float> r = Fma.MultiplyAdd(
            Vector256.Create(xyz2rgb11), X,
            Fma.MultiplyAdd(Vector256.Create(xyz2rgb12), Y, Avx.Multiply(Vector256.Create(xyz2rgb13), Z)));
        Vector256<float> g = Fma.MultiplyAdd(
            Vector256.Create(xyz2rgb21), X,
            Fma.MultiplyAdd(Vector256.Create(xyz2rgb22), Y, Avx.Multiply(Vector256.Create(xyz2rgb23), Z)));
        Vector256<float> b = Fma.MultiplyAdd(
            Vector256.Create(xyz2rgb31), X,
            Fma.MultiplyAdd(Vector256.Create(xyz2rgb32), Y, Avx.Multiply(Vector256.Create(xyz2rgb33), Z)));
        r = Avx.Min(vOne, Avx.Max(vZero, r));
        g = Avx.Min(vOne, Avx.Max(vZero, g));
        b = Avx.Min(vOne, Avx.Max(vZero, b));

        Vector256<float> xn = Avx.Multiply(
            Fma.MultiplyAdd(Vector256.Create(m11), r,
                Fma.MultiplyAdd(Vector256.Create(m12), g, Avx.Multiply(Vector256.Create(m13), b))),
            Vector256.Create(invD65X));
        Vector256<float> yn = Fma.MultiplyAdd(
            Vector256.Create(m21), r,
            Fma.MultiplyAdd(Vector256.Create(m22), g, Avx.Multiply(Vector256.Create(m23), b)));
        Vector256<float> zn = Avx.Multiply(
            Fma.MultiplyAdd(Vector256.Create(m31), r,
                Fma.MultiplyAdd(Vector256.Create(m32), g, Avx.Multiply(Vector256.Create(m33), b))),
            Vector256.Create(invD65Z));

        Vector256<float> absMask = Vector256.Create(0x7fffffffu).AsSingle();
        xn = Avx.And(xn, absMask);
        yn = Avx.And(yn, absMask);
        zn = Avx.And(zn, absMask);

        Vector256<float> vThr = Vector256.Create(0.008856f);
        Vector256<float> v7787 = Vector256.Create(7.787f);
        Vector256<float> v16_116 = Vector256.Create(k16_116);
        Vector256<float> fx = Avx.BlendVariable(
            Fma.MultiplyAdd(v7787, xn, v16_116),
            FastCbrt8Pos(Avx.Max(xn, vThr)),
            Avx.Compare(xn, vThr, FloatComparisonMode.OrderedGreaterThanNonSignaling));
        Vector256<float> fy = Avx.BlendVariable(
            Fma.MultiplyAdd(v7787, yn, v16_116),
            FastCbrt8Pos(Avx.Max(yn, vThr)),
            Avx.Compare(yn, vThr, FloatComparisonMode.OrderedGreaterThanNonSignaling));
        Vector256<float> fz = Avx.BlendVariable(
            Fma.MultiplyAdd(v7787, zn, v16_116),
            FastCbrt8Pos(Avx.Max(zn, vThr)),
            Avx.Compare(zn, vThr, FloatComparisonMode.OrderedGreaterThanNonSignaling));

        oL = Fma.MultiplySubtract(Vector256.Create(116.0f), fy, v16);
        Vector256<float> vh = Avx.Multiply(Vector256.Create(0.01f), oL);
        oa = Avx.Multiply(vh, Avx.Multiply(Vector256.Create(500.0f), Avx.Subtract(fx, fy)));
        ob = Avx.Multiply(vh, Avx.Multiply(Vector256.Create(200.0f), Avx.Subtract(fy, fz)));
    }

    private static unsafe void ComputeFLIPErrorFast(ReadOnlySpan<float> testRGB, ReadOnlySpan<float> referenceRGB,
                                                    Span<float> flipError, int w, int h, float ppd)
    {
        long nPixL = (long)w * h;
        if (w <= 0 || h <= 0 || nPixL > int.MaxValue ||
            testRGB.Length < nPixL * 3 || referenceRGB.Length < nPixL * 3 || flipError.Length < nPixL)
            throw new ArgumentException("Invalid image dimensions or undersized FLIP buffers.");
        int nPix = (int)nPixL;

        // Planar buffers (10 planes total, reused across stages)
        float[] refY = GC.AllocateUninitializedArray<float>(nPix);
        float[] refCx = GC.AllocateUninitializedArray<float>(nPix);
        float[] refCz = GC.AllocateUninitializedArray<float>(nPix);
        float[] tstY = GC.AllocateUninitializedArray<float>(nPix);
        float[] tstCx = GC.AllocateUninitializedArray<float>(nPix);
        float[] tstCz = GC.AllocateUninitializedArray<float>(nPix);
        float[] refGray = GC.AllocateUninitializedArray<float>(nPix);
        float[] tstGray = GC.AllocateUninitializedArray<float>(nPix);
        float[] tmp0 = GC.AllocateUninitializedArray<float>(nPix);
        float[] tmp1 = GC.AllocateUninitializedArray<float>(nPix);

        // Stage 1: sRGB -> LinearRGB -> XYZ -> YCxCz + achromatic gray [0,1]
        const float m11 = 10135552.0f / 24577794.0f;
        const float m12 = 8788810.0f / 24577794.0f;
        const float m13 = 4435075.0f / 24577794.0f;
        const float m21 = 2613072.0f / 12288897.0f;
        const float m22 = 8788810.0f / 12288897.0f;
        const float m23 = 887015.0f / 12288897.0f;
        const float m31 = 1425312.0f / 73733382.0f;
        const float m32 = 8788810.0f / 73733382.0f;
        const float m33 = 70074185.0f / 73733382.0f;
        const float invD65X = 1.0f / 0.950428545377181f;
        const float invD65Z = 1.0f / 1.088900370798128f;

        fixed (float* pTestRGB = testRGB)
        fixed (float* pRefRGB = referenceRGB)
        {
            nint testAddr = (nint)pTestRGB;
            nint refAddr = (nint)pRefRGB;
            ParallelRows(h, (y0, y1) =>
            {
                float* rBase = (float*)refAddr;
                float* tBase = (float*)testAddr;
                fixed (float* pRY = refY)
                fixed (float* pRCx = refCx)
                fixed (float* pRCz = refCz)
                fixed (float* pTY = tstY)
                fixed (float* pTCx = tstCx)
                fixed (float* pTCz = tstCz)
                fixed (float* pRG = refGray)
                fixed (float* pTG = tstGray)
                {
                    for (int y = y0; y < y1; ++y)
                    {
                        nint rowBase = (nint)y * w;
                        float* rIn = rBase + rowBase * 3;
                        float* tIn = tBase + rowBase * 3;
                        for (int x = 0; x < w; ++x)
                        {
                            nint idx = rowBase + x;
                            nint x3 = (nint)x * 3;

                            float rr = FastSRGB2Linear(rIn[x3]);
                            float rg = FastSRGB2Linear(rIn[x3 + 1]);
                            float rb = FastSRGB2Linear(rIn[x3 + 2]);
                            float rx = (m11 * rr + m12 * rg + m13 * rb) * invD65X;
                            float ry = m21 * rr + m22 * rg + m23 * rb;
                            float rz = (m31 * rr + m32 * rg + m33 * rb) * invD65Z;
                            pRY[idx] = 116.0f * ry - 16.0f;
                            pRCx[idx] = 500.0f * (rx - ry);
                            pRCz[idx] = 200.0f * (ry - rz);
                            pRG[idx] = ry;  // (rY + 16) / 116 == ry

                            float tr = FastSRGB2Linear(tIn[x3]);
                            float tg = FastSRGB2Linear(tIn[x3 + 1]);
                            float tb = FastSRGB2Linear(tIn[x3 + 2]);
                            float tx = (m11 * tr + m12 * tg + m13 * tb) * invD65X;
                            float ty = m21 * tr + m22 * tg + m23 * tb;
                            float tz = (m31 * tr + m32 * tg + m33 * tb) * invD65Z;
                            pTY[idx] = 116.0f * ty - 16.0f;
                            pTCx[idx] = 500.0f * (tx - ty);
                            pTCz[idx] = 200.0f * (ty - tz);
                            pTG[idx] = ty;
                        }
                    }
                }
            });
        }

        // Stage 2: Build 1D separable CSF spatial filter kernels
        float deltaX = 1.0f / ppd;
        const float pi = (float)M_PI;
        const float pi_sq = (float)(M_PI * M_PI);
        const float b1x = 0.0047f, b1y = 0.0053f, b1z = 0.04f, b2z = 0.025f;
        const float a1z = 34.1f, a2z = 13.5f;
        int csfRadius = (int)MathF.Ceiling(3.0f * MathF.Sqrt(b1z / (2.0f * pi_sq)) * ppd);

        float[] kY = new float[csfRadius + 1];
        float[] kCx = new float[csfRadius + 1];
        float[] kCz1 = new float[csfRadius + 1];
        float[] kCz2 = new float[csfRadius + 1];
        float sY = 0, sCx = 0, sCz1 = 0, sCz2 = 0;
        for (int d = 0; d <= csfRadius; ++d)
        {
            float x2 = (d * deltaX) * (d * deltaX);
            float vy = MathF.Exp(-pi_sq * x2 / b1x);
            float vcx = MathF.Exp(-pi_sq * x2 / b1y);
            float vz1 = MathF.Exp(-pi_sq * x2 / b1z);
            float vz2 = MathF.Exp(-pi_sq * x2 / b2z);
            kY[d] = vy;
            kCx[d] = vcx;
            kCz1[d] = vz1;
            kCz2[d] = vz2;
            float mult = d == 0 ? 1.0f : 2.0f;
            sY += mult * vy;
            sCx += mult * vcx;
            sCz1 += mult * vz1;
            sCz2 += mult * vz2;
        }
        for (int d = 0; d <= csfRadius; ++d)
        {
            kY[d] /= sY;
            kCx[d] /= sCx;
            kCz1[d] /= sCz1;
            kCz2[d] /= sCz2;
        }
        float c1z = a1z * MathF.Sqrt(pi / b1z) * sCz1 * sCz1;
        float c2z = a2z * MathF.Sqrt(pi / b2z) * sCz2 * sCz2;
        float wCz1 = c1z / (c1z + c2z);
        float wCz2 = c2z / (c1z + c2z);

        int rY = TrimKernelRadius(kY, csfRadius);
        int rCx = TrimKernelRadius(kCx, csfRadius);
        int rCz1 = TrimKernelRadius(kCz1, csfRadius);
        int rCz2 = TrimKernelRadius(kCz2, csfRadius);

        // Convolve ref Y, Cx, Cz in-place using tmp0/tmp1
        Convolve1DH_Even(refY, tmp0, w, h, kY, rY);
        Convolve1DV_Even(tmp0, refY, w, h, kY, rY);
        Convolve1DH_Even(refCx, tmp0, w, h, kCx, rCx);
        Convolve1DV_Even(tmp0, refCx, w, h, kCx, rCx);
        Convolve1DH_Even(refCz, tmp0, w, h, kCz1, rCz1);
        Convolve1DH_Even(refCz, tmp1, w, h, kCz2, rCz2);
        Convolve1DV_DualEven(tmp0, tmp1, refCz, w, h, kCz1, rCz1, wCz1, kCz2, rCz2, wCz2);

        // Convolve test Y, Cx, Cz
        Convolve1DH_Even(tstY, tmp0, w, h, kY, rY);
        Convolve1DV_Even(tmp0, tstY, w, h, kY, rY);
        Convolve1DH_Even(tstCx, tmp0, w, h, kCx, rCx);
        Convolve1DV_Even(tmp0, tstCx, w, h, kCx, rCx);
        Convolve1DH_Even(tstCz, tmp0, w, h, kCz1, rCz1);
        Convolve1DH_Even(tstCz, tmp1, w, h, kCz2, rCz2);
        Convolve1DV_DualEven(tmp0, tmp1, tstCz, w, h, kCz1, rCz1, wCz1, kCz2, rCz2, wCz2);

        // Stage 3: Fused YCxCz -> clamp LinearRGB -> Lab + Hunt + HyAB + remap -> colorDiff (reuses refY)
        float[] colorDiff = refY;
        float cmax = computeMaxDistance();
        float pccmax = gpc * cmax;
        float scaleLow = gpt / pccmax;
        float scaleHigh = (1.0f - gpt) / (cmax - pccmax);

        ParallelRows(h, (y0, y1) =>
        {
            fixed (float* pRY = refY)
            fixed (float* pRCx = refCx)
            fixed (float* pRCz = refCz)
            fixed (float* pTY = tstY)
            fixed (float* pTCx = tstCx)
            fixed (float* pTCz = tstCz)
            {
                float* pCD = pRY;
                float* hyabBuf = stackalloc float[8];
                for (int y = y0; y < y1; ++y)
                {
                    nint rowBase = (nint)y * w;
                    int x = 0;
                    if (Avx2.IsSupported && Fma.IsSupported)
                    {
                        Vector256<float> absMask = Vector256.Create(0x7fffffffu).AsSingle();
                        for (; x + 8 <= w; x += 8)
                        {
                            nint idx = rowBase + x;
                            YCxCzToHuntLab8(
                                Avx.LoadVector256(pRY + idx),
                                Avx.LoadVector256(pRCx + idx),
                                Avx.LoadVector256(pRCz + idx),
                                out Vector256<float> rL, out Vector256<float> ra, out Vector256<float> rb);
                            YCxCzToHuntLab8(
                                Avx.LoadVector256(pTY + idx),
                                Avx.LoadVector256(pTCx + idx),
                                Avx.LoadVector256(pTCz + idx),
                                out Vector256<float> tL, out Vector256<float> ta, out Vector256<float> tb);

                            Vector256<float> dL = Avx.And(Avx.Subtract(rL, tL), absMask);
                            Vector256<float> da = Avx.Subtract(ra, ta);
                            Vector256<float> db = Avx.Subtract(rb, tb);
                            Vector256<float> dAB = Avx.Sqrt(Fma.MultiplyAdd(da, da, Avx.Multiply(db, db)));
                            Avx.Store(hyabBuf, Avx.Add(dL, dAB));
                            for (int k = 0; k < 8; ++k)
                            {
                                float hy = hyabBuf[k];
                                float err = float.IsNaN(hy) ? float.NaN : (hy > 0.0f ? MathF.Pow(hy, gqc) : 0.0f);
                                if (float.IsNaN(err))
                                    pCD[idx + k] = err;
                                else if (err < pccmax)
                                    pCD[idx + k] = err * scaleLow;
                                else
                                    pCD[idx + k] = gpt + (err - pccmax) * scaleHigh;
                            }
                        }
                    }
                    for (; x < w; ++x)
                    {
                        nint idx = rowBase + x;
                        YCxCzToHuntLabScalar(pRY[idx], pRCx[idx], pRCz[idx], out float rL, out float ra, out float rb);
                        YCxCzToHuntLabScalar(pTY[idx], pTCx[idx], pTCz[idx], out float tL, out float ta, out float tb);
                        float da = ra - ta, db = rb - tb;
                        float hyab = MathF.Abs(rL - tL) + MathF.Sqrt(da * da + db * db);
                        float err = float.IsNaN(hyab) ? float.NaN : (hyab > 0.0f ? MathF.Pow(hyab, gqc) : 0.0f);
                        if (float.IsNaN(err))
                            pCD[idx] = err;
                        else if (err < pccmax)
                            pCD[idx] = err * scaleLow;
                        else
                            pCD[idx] = gpt + (err - pccmax) * scaleHigh;
                    }
                }
            }
        });

        // Stage 4: Separable feature detection filters (shared 1D Gaussian + fused edge/point)
        float stdDev = 0.5f * gw * ppd;
        float inv2Var = 1.0f / (2.0f * stdDev * stdDev);
        float invVar = 1.0f / (stdDev * stdDev);
        int featR = (int)MathF.Ceiling(3.0f * stdDev);

        float[] kGauss = new float[featR + 1];
        float[] kEdgePos = new float[featR + 1];
        float[] kPointHalf = new float[featR + 1];
        float sumG = 0.0f;
        float sumEdgePos = 0.0f;
        float sumPtPos = 0.0f, sumPtNeg = 0.0f;
        for (int d = 0; d <= featR; ++d)
        {
            float g = MathF.Exp(-(float)(d * d) * inv2Var);
            kGauss[d] = g;
            sumG += d == 0 ? g : 2.0f * g;
            if (d > 0)
                sumEdgePos += d * g;
            float pt = ((float)(d * d) * invVar - 1.0f) * g;
            float mult = d == 0 ? 1.0f : 2.0f;
            if (pt > 0.0f)
                sumPtPos += mult * pt;
            else
                sumPtNeg += mult * (-pt);
            kPointHalf[d] = pt;
        }
        for (int d = 0; d <= featR; ++d)
        {
            float gRaw = kGauss[d];
            kGauss[d] = gRaw / sumG;
            if (d > 0)
                kEdgePos[d] = sumEdgePos > 0.0f ? (-d * gRaw / sumEdgePos) : 0.0f;
            if (kPointHalf[d] > 0.0f)
                kPointHalf[d] = sumPtPos > 0.0f ? (kPointHalf[d] / sumPtPos) : 0.0f;
            else
                kPointHalf[d] = sumPtNeg > 0.0f ? (kPointHalf[d] / sumPtNeg) : 0.0f;
        }

        // Reuse refCx, refCz, tstCx, tstCz for feature maps (zero extra allocation)
        float[] refEdgeMag = refCx;
        float[] refPointMag = refCz;
        float[] tmpEdgeX = tstCx;
        float[] tmpPointX = tstCz;

        // Reference features
        Convolve1DV_Even(refGray, tmp0, w, h, kGauss, featR);
        Convolve1DH_EdgePoint(tmp0, tmpEdgeX, tmpPointX, w, h, kEdgePos, kPointHalf, featR);
        Convolve1DH_Even(refGray, tmp0, w, h, kGauss, featR);
        Convolve1DV_EdgePointMag(tmp0, tmpEdgeX, tmpPointX, refEdgeMag, refPointMag, w, h, kEdgePos, kPointHalf, featR);

        // Test features (reuse refGray/tmp1 for tstEdgeMag/tstPointMag)
        float[] tstEdgeMag = refGray;
        float[] tstPointMag = tmp1;
        Convolve1DV_Even(tstGray, tmp0, w, h, kGauss, featR);
        Convolve1DH_EdgePoint(tmp0, tmpEdgeX, tmpPointX, w, h, kEdgePos, kPointHalf, featR);
        Convolve1DH_Even(tstGray, tmp0, w, h, kGauss, featR);
        Convolve1DV_EdgePointMag(tmp0, tmpEdgeX, tmpPointX, tstEdgeMag, tstPointMag, w, h, kEdgePos, kPointHalf, featR);

        // Stage 5: Combine color difference and feature difference into final FLIP error
        float invSqrt2 = 1.0f / MathF.Sqrt(2.0f);
        fixed (float* pFlipErr = flipError)
        {
            nint errAddr = (nint)pFlipErr;
            ParallelRows(h, (y0, y1) =>
            {
                float* dst = (float*)errAddr;
                fixed (float* pREM = refEdgeMag)
                fixed (float* pTEM = tstEdgeMag)
                fixed (float* pRPM = refPointMag)
                fixed (float* pTPM = tstPointMag)
                fixed (float* pCD = colorDiff)
                {
                    for (int y = y0; y < y1; ++y)
                    {
                        nint rowBase = (nint)y * w;
                        for (int x = 0; x < w; ++x)
                        {
                            nint idx = rowBase + x;
                            float edgeDiff = MathF.Abs(pREM[idx] - pTEM[idx]);
                            float pointDiff = MathF.Abs(pRPM[idx] - pTPM[idx]);
                            // gqf == 0.5f -> pow(x, 0.5f) == sqrt(x)
                            float fdiff = MathF.Sqrt(invSqrt2 * (edgeDiff < pointDiff ? pointDiff : edgeDiff));
                            float cdiff = pCD[idx];
                            dst[idx] = (float.IsNaN(cdiff) || float.IsNaN(fdiff))
                                ? float.NaN
                                : (cdiff <= 0.0f ? (fdiff == 1.0f ? 1.0f : 0.0f) : (fdiff == 0.0f ? cdiff : MathF.Pow(cdiff, 1.0f - fdiff)));
                        }
                    }
                }
            });
        }
    }

    public static void ComputeFLIPError(ReadOnlySpan<float> testRGB, ReadOnlySpan<float> referenceRGB,
                                        Span<float> flipError, int xRes, int yRes, in FLIPOptions options)
    {
        if (xRes <= 0 || yRes <= 0)
            return;

        float ppd = options.ppd > 0
            ? options.ppd
            : calculatePPD(options.monitorDistance, options.monitorResolutionX, options.monitorWidth);

        // Fast separable 1D+1D AVX2 FMA path for all non-tiny images; exact 2D reference path
        // for tiny images (<= 1024 px) to preserve bit-exact SHA-256 parity on ToolsTests (24x16).
        if ((long)xRes * yRes > 1024)
        {
            ComputeFLIPErrorFast(testRGB, referenceRGB, flipError, xRes, yRes, ppd);
            return;
        }

        FlipImage testImage = new(xRes, yRes), referenceImage = new(xRes, yRes), flipImage = new(xRes, yRes);
        for (int y = 0; y < yRes; ++y)
            for (int x = 0; x < xRes; ++x)
            {
                int offset = 3 * (x + y * xRes);
                testImage.set(x, y, new color3(testRGB[offset], testRGB[offset + 1], testRGB[offset + 2]));
                referenceImage.set(x, y, new color3(referenceRGB[offset], referenceRGB[offset + 1], referenceRGB[offset + 2]));
            }

        // (As in the C++, the test FlipImage is passed as computeFLIPError()'s
        // refImage parameter and vice versa.)
        flipImage.computeFLIPError(testImage, referenceImage, ppd);

        for (int y = 0; y < yRes; ++y)
            for (int x = 0; x < xRes; ++x)
                flipError[x + y * xRes] = flipImage.get(x, y).x;
    }
}
