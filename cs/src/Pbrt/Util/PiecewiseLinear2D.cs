// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of PLSample and PiecewiseLinear2D<Dimension> from
// src/pbrt/util/sampling.h. C# has no integer template parameters, so the
// number of additional parameters (Dimension) is a runtime value given by
// the length of paramRes, and the parameters are passed as a span.

using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;

namespace Pbrt;

public struct PLSample
{
    public Point2f p;
    public Float pdf;

    public PLSample(Point2f p, Float pdf)
    {
        this.p = p;
        this.pdf = pdf;
    }
}

public readonly struct PiecewiseLinear2DParam2
{
    public readonly int Idx0, Idx1;
    public readonly float W00, W01, W10, W11;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public PiecewiseLinear2DParam2(int idx0, int idx1, float w00, float w01, float w10, float w11)
    {
        Idx0 = idx0;
        Idx1 = idx1;
        W00 = w00;
        W01 = w01;
        W10 = w10;
        W11 = w11;
    }
}

// PiecewiseLinear2D Implementation
// *****************************************************************************
// Marginal-conditional warp
// *****************************************************************************

/// <summary>
/// Implements a marginal sample warping scheme for 2D distributions
/// with linear interpolation and an optional dependence on additional parameters
///
/// This class takes a rectangular floating point array as input and constructs
/// internal data structures to efficiently map uniform variates from the unit
/// square [0, 1]^2 to a function on [0, 1]^2 that linearly
/// interpolates the input array.
///
/// The mapping is constructed via the inversion method, which is applied to
/// a marginal distribution over rows, followed by a conditional distribution
/// over columns.
///
/// The implementation also supports conditional distributions, i.e. 2D
/// distributions that depend on an arbitrary number of parameters (indicated
/// via the Dimension template parameter in pbrt).
///
/// In this case, the input array should have dimensions N0 x N1 x ... x Nn
/// x res[1] x res[0] (where the last dimension is contiguous in memory),
/// and the param_res should be set to { N0, N1, ..., Nn },
/// and param_values should contain the parameter values where the
/// distribution is discretized. Linear interpolation is used when sampling or
/// evaluating the distribution for in-between parameter values.
/// </summary>
public sealed class PiecewiseLinear2D
{
    /// Number of additional parameters
    private readonly int Dimension;

    /// Resolution of the discretized density function
    private readonly Vector2i m_size;
    private readonly int m_sizeX, m_sizeY, m_sliceSize;
    private readonly int m_maxPosX, m_maxPosY;

    /// Size of a bilinear patch in the unit square
    private readonly Vector2f m_patch_size, m_inv_patch_size;
    private readonly Float m_patchSizeX, m_patchSizeY;
    private readonly Float m_invPatchSizeX, m_invPatchSizeY;
    private readonly Float m_invPatchArea;

    /// Resolution of each parameter (optional)
    private readonly int[] m_param_size;

    /// Stride per parameter in units of sizeof(float)
    private readonly int[] m_param_strides;

    /// Discretization of each parameter domain
    private readonly float[][] m_param_values;

    /// Precomputed flat parameter metadata for dims 0..2 (avoids jagged indirections & bounds checks)
    private readonly int m_paramSize0, m_paramSize1, m_paramSize2;
    private readonly int m_paramStride0, m_paramStride1, m_paramStride2;
    private readonly int m_stride0Marg, m_stride1Marg;
    private readonly int m_stride0Slice, m_stride1Slice, m_stride2Slice;
    private readonly bool m_dim0Unit, m_dim1Unit, m_dim2Unit;
    private readonly float[]? m_paramVals0, m_paramVals1, m_paramVals2;

    /// Density values
    private readonly float[] m_data;

    /// Marginal and conditional PDFs
    private readonly float[] m_marginal_cdf;
    private readonly float[] m_conditional_cdf;

    /// <summary>
    /// Construct a marginal sample warping scheme for floating point
    /// data of resolution xSize x ySize.
    ///
    /// paramRes and paramValues are only needed for conditional
    /// distributions (see the text describing the PiecewiseLinear2D class).
    ///
    /// If normalize is set to false, the implementation will not
    /// re-scale the distribution so that it integrates to 1. It can
    /// still be sampled (proportionally), but returned density values
    /// will reflect the unnormalized values.
    ///
    /// If buildCdf is set to false, the implementation will not
    /// construct the cdf needed for sample warping, which saves memory in case
    /// this functionality is not needed (e.g. if only the interpolation in
    /// Evaluate() is used).
    /// </summary>
    public PiecewiseLinear2D(ReadOnlySpan<float> data, int xSize, int ySize,
                             ReadOnlySpan<int> paramRes = default, float[][]? paramValues = null,
                             bool normalize = true, bool buildCdf = true)
    {
        Dimension = paramRes.Length;
        m_size = new Vector2i(xSize, ySize);
        m_sizeX = xSize;
        m_sizeY = ySize;
        m_sliceSize = xSize * ySize;
        m_maxPosX = xSize - 2;
        m_maxPosY = ySize - 2;
        m_patch_size = new Vector2f(1f / (xSize - 1), 1f / (ySize - 1));
        m_inv_patch_size = new Vector2f(m_size - new Vector2i(1, 1));
        m_patchSizeX = m_patch_size.x;
        m_patchSizeY = m_patch_size.y;
        m_invPatchSizeX = m_inv_patch_size.x;
        m_invPatchSizeY = m_inv_patch_size.y;
        m_invPatchArea = m_invPatchSizeX * m_invPatchSizeY;

        if (buildCdf && !normalize)
            LOG_FATAL("PiecewiseLinear2D: build_cdf implies normalize=true");

        /* Keep track of the dependence on additional parameters (optional) */
        int arraySize = Max(Dimension, 1);
        m_param_size = new int[arraySize];
        m_param_strides = new int[arraySize];
        m_param_values = new float[arraySize][];
        for (int i = 0; i < arraySize; ++i)
            m_param_values[i] = [];
        int slices = 1;
        for (int i = Dimension - 1; i >= 0; --i)
        {
            if (paramRes[i] < 1)
                LOG_FATAL("PiecewiseLinear2D(): parameter resolution must be >= 1!");

            m_param_size[i] = paramRes[i];
            m_param_values[i] = paramValues![i].AsSpan(0, paramRes[i]).ToArray();
            m_param_strides[i] = paramRes[i] > 1 ? slices : 0;
            slices *= m_param_size[i];
        }

        // Cache flattened metadata for common dimensions 0..3
        if (Dimension >= 1)
        {
            m_paramSize0 = m_param_size[0];
            m_paramStride0 = m_param_strides[0];
            m_dim0Unit = m_paramSize0 == 1;
            m_paramVals0 = m_param_values[0];
            m_stride0Marg = m_paramStride0 * m_sizeY;
            m_stride0Slice = m_paramStride0 * m_sliceSize;
        }
        else
        {
            m_paramSize0 = 1;
            m_dim0Unit = true;
        }
        if (Dimension >= 2)
        {
            m_paramSize1 = m_param_size[1];
            m_paramStride1 = m_param_strides[1];
            m_dim1Unit = m_paramSize1 == 1;
            m_paramVals1 = m_param_values[1];
            m_stride1Marg = m_paramStride1 * m_sizeY;
            m_stride1Slice = m_paramStride1 * m_sliceSize;
        }
        else
        {
            m_paramSize1 = 1;
            m_dim1Unit = true;
        }
        if (Dimension >= 3)
        {
            m_paramSize2 = m_param_size[2];
            m_paramStride2 = m_param_strides[2];
            m_dim2Unit = m_paramSize2 == 1;
            m_paramVals2 = m_param_values[2];
            m_stride2Slice = m_paramStride2 * m_sliceSize;
        }
        else
        {
            m_paramSize2 = 1;
            m_dim2Unit = true;
        }

        int n_values = xSize * ySize;

        m_data = GC.AllocateUninitializedArray<float>(checked(slices * n_values));
        m_marginal_cdf = m_conditional_cdf = [];
        if (!buildCdf && !normalize)
        {
            // Spectral tables need only one uniform scaling pass.
            float scale = (float)(1f / HProd(m_inv_patch_size));
            for (int i = 0; i < m_data.Length; ++i)
                m_data[i] = data[i] * scale;
            return;
        }

        int dataIn = 0;
        if (buildCdf)
        {
            m_marginal_cdf = GC.AllocateUninitializedArray<float>(slices * m_size.y);
            m_conditional_cdf = GC.AllocateUninitializedArray<float>(m_data.Length);

            Span<float> marginal_cdf = m_marginal_cdf, conditional_cdf = m_conditional_cdf,
                        data_out = m_data;

            for (int slice = 0; slice < slices; ++slice)
            {
                /* Construct conditional CDF */
                for (int y = 0; y < m_size.y; ++y)
                {
                    double sum = 0.0;
                    int i = y * xSize;
                    conditional_cdf[i] = 0f;
                    for (int x = 0; x < m_size.x - 1; ++x, ++i)
                    {
                        sum += .5 * ((double)data[dataIn + i] + (double)data[dataIn + i + 1]);
                        conditional_cdf[i + 1] = (float)sum;
                    }
                }

                /* Construct marginal CDF */
                marginal_cdf[0] = 0f;
                {
                    double sum = 0.0;
                    for (int y = 0; y < m_size.y - 1; ++y)
                    {
                        sum += .5 * ((double)conditional_cdf[(y + 1) * xSize - 1] +
                                     (double)conditional_cdf[(y + 2) * xSize - 1]);
                        marginal_cdf[y + 1] = (float)sum;
                    }
                }

                /* Normalize CDFs and PDF (if requested) */
                float normalization = 1f / marginal_cdf[m_size.y - 1];
                for (int i = 0; i < n_values; ++i)
                    conditional_cdf[i] *= normalization;
                for (int i = 0; i < m_size.y; ++i)
                    marginal_cdf[i] *= normalization;
                for (int i = 0; i < n_values; ++i)
                    data_out[i] = data[dataIn + i] * normalization;

                marginal_cdf = marginal_cdf.Slice(m_size.y);
                conditional_cdf = conditional_cdf.Slice(n_values);
                data_out = data_out.Slice(n_values);
                dataIn += n_values;
            }
        }
        else
        {
            Span<float> data_out = m_data;

            for (int slice = 0; slice < slices; ++slice)
            {
                double sum = 0.0;
                for (int y = 0; y < m_size.y - 1; ++y)
                {
                    int i = y * xSize;
                    for (int x = 0; x < m_size.x - 1; ++x, ++i)
                    {
                        float v00 = data[dataIn + i], v10 = data[dataIn + i + 1],
                              v01 = data[dataIn + i + xSize], v11 = data[dataIn + i + 1 + xSize],
                              avg = .25f * (v00 + v10 + v01 + v11);
                        sum += (double)avg;
                    }
                }
                float normalization = (float)(1.0 / sum);
                for (int k = 0; k < n_values; ++k)
                    data_out[k] = data[dataIn + k] * normalization;

                dataIn += n_values;
                data_out = data_out.Slice(n_values);
            }
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static int FindIntervalFloat(float[] arr, int sz, Float x)
    {
        ref float baseRef = ref MemoryMarshal.GetArrayDataReference(arr);
        int size = sz - 2, first = 1;
        while (size > 0)
        {
            int half = size >> 1;
            int middle = first + half;
            bool pred = Unsafe.Add(ref baseRef, middle) <= x;
            first = pred ? middle + 1 : first;
            size = pred ? size - (half + 1) : half;
        }
        return sz < 2 ? 0 : Clamp(first - 1, 0, sz - 2);
    }

#if !PBRT_FLOAT_AS_DOUBLE
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector128<float> LoadPatch4(ref float baseRef, int idx, int sizeX)
    {
        Vector64<float> r0 = Vector64.LoadUnsafe(ref baseRef, (nuint)idx);
        Vector64<float> r1 = Vector64.LoadUnsafe(ref baseRef, (nuint)(idx + sizeX));
        return Vector128.Create(r0, r1);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Vector128<float> Lookup4Dim2(ref float dataRef, int idx, float w00, float w01, float w10, float w11)
    {
        int sx = m_sizeX;
        if (m_dim0Unit)
        {
            Vector128<float> v0 = LoadPatch4(ref dataRef, idx, sx);
            if (m_dim1Unit)
                return v0;
            Vector128<float> v1 = LoadPatch4(ref dataRef, idx + m_stride1Slice, sx);
            return SimdFma(v0, Vector128.Create(w10), v1 * Vector128.Create(w11));
        }
        else
        {
            Vector128<float> vw00 = Vector128.Create(w00);
            Vector128<float> vw01 = Vector128.Create(w01);
            int s0 = m_stride0Slice;
            Vector128<float> v0 = SimdFma(LoadPatch4(ref dataRef, idx, sx), vw00,
                                          LoadPatch4(ref dataRef, idx + s0, sx) * vw01);
            if (m_dim1Unit)
                return v0;
            int idx1 = idx + m_stride1Slice;
            Vector128<float> v1 = SimdFma(LoadPatch4(ref dataRef, idx1, sx), vw00,
                                          LoadPatch4(ref dataRef, idx1 + s0, sx) * vw01);
            return SimdFma(v0, Vector128.Create(w10), v1 * Vector128.Create(w11));
        }
    }
#endif

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float LookupDim1Scalar(ref float baseRef, int idx, int s0, float w00, float w01)
    {
        Float v0 = Unsafe.Add(ref baseRef, idx);
        if (m_dim0Unit)
            return v0;
        Float v1 = Unsafe.Add(ref baseRef, idx + s0);
        return FMA(v0, (Float)w00, v1 * (Float)w01);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float LookupDim2Scalar(ref float baseRef, int idx, int s0, int s1, float w00, float w01, float w10, float w11)
    {
        if (m_dim0Unit)
        {
            Float v0 = Unsafe.Add(ref baseRef, idx);
            if (m_dim1Unit)
                return v0;
            Float v1 = Unsafe.Add(ref baseRef, idx + s1);
            return FMA(v0, (Float)w10, v1 * (Float)w11);
        }
        else
        {
            Float v0 = FMA((Float)Unsafe.Add(ref baseRef, idx), (Float)w00,
                           (Float)Unsafe.Add(ref baseRef, idx + s0) * (Float)w01);
            if (m_dim1Unit)
                return v0;
            int idx1 = idx + s1;
            Float v1 = FMA((Float)Unsafe.Add(ref baseRef, idx1), (Float)w00,
                           (Float)Unsafe.Add(ref baseRef, idx1 + s0) * (Float)w01);
            return FMA(v0, (Float)w10, v1 * (Float)w11);
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float LookupDim3Scalar(ref float baseRef, int idx, float w00, float w01, float w10, float w11, float w20, float w21)
    {
        Float v0 = LookupDim2Scalar(ref baseRef, idx, m_stride0Slice, m_stride1Slice, w00, w01, w10, w11);
        if (m_dim2Unit)
            return v0;
        Float v1 = LookupDim2Scalar(ref baseRef, idx + m_stride2Slice, m_stride0Slice, m_stride1Slice, w00, w01, w10, w11);
        return FMA(v0, (Float)w20, v1 * (Float)w21);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal PiecewiseLinear2DParam2 LookupParams2(Float p0, Float p1)
    {
        DCHECK_GE(Dimension, 2);
        int idx0;
        float w00, w01;
        if (m_dim0Unit)
        {
            idx0 = 0;
            w00 = 1f;
            w01 = 0f;
        }
        else
        {
            float[] vals0 = m_paramVals0!;
            idx0 = FindIntervalFloat(vals0, m_paramSize0, p0);
            ref float r0 = ref MemoryMarshal.GetArrayDataReference(vals0);
            float v0 = Unsafe.Add(ref r0, idx0);
            float v1 = Unsafe.Add(ref r0, idx0 + 1);
            w01 = (float)Clamp((p0 - v0) / (v1 - v0), (Float)0, (Float)1);
            w00 = 1f - w01;
        }

        int idx1;
        float w10, w11;
        if (m_dim1Unit)
        {
            idx1 = 0;
            w10 = 1f;
            w11 = 0f;
        }
        else
        {
            float[] vals1 = m_paramVals1!;
            idx1 = FindIntervalFloat(vals1, m_paramSize1, p1);
            ref float r1 = ref MemoryMarshal.GetArrayDataReference(vals1);
            float v0 = Unsafe.Add(ref r1, idx1);
            float v1 = Unsafe.Add(ref r1, idx1 + 1);
            w11 = (float)Clamp((p1 - v0) / (v1 - v0), (Float)0, (Float)1);
            w10 = 1f - w11;
        }

        return new PiecewiseLinear2DParam2(idx0, idx1, w00, w01, w10, w11);
    }

    /// <summary>
    /// Given a uniformly distributed 2D sample, draw a sample from the
    /// distribution (parameterized by param if applicable)
    ///
    /// Returns the warped sample and associated probability density.
    /// </summary>
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public PLSample Sample(Point2f sample, params ReadOnlySpan<Float> param)
    {
        CHECK_EQ(param.Length, Dimension);
        if (Dimension == 0)
            return SampleDim0(sample);
        if (Dimension == 2)
        {
            PiecewiseLinear2DParam2 p2 = LookupParams2(param[0], param[1]);
            return SampleWithParams(sample, in p2);
        }
        if (Dimension == 1)
            return SampleDim1(sample, param[0]);
        return SampleGeneric(sample, param);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal PLSample SampleWithParams(Point2f sample, in PiecewiseLinear2DParam2 p)
    {
        DCHECK_EQ(Dimension, 2);
        int sliceOffset = m_paramStride0 * p.Idx0 + m_paramStride1 * p.Idx1;
        return SampleImpl2(sample, sliceOffset, p.W00, p.W01, p.W10, p.W11);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample SampleDim0(Point2f sample)
    {
        Float sx = Clamp(sample.x, 1 - OneMinusEpsilon, OneMinusEpsilon);
        Float sy = Clamp(sample.y, 1 - OneMinusEpsilon, OneMinusEpsilon);

        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);
        int sizeY = m_sizeY;
        int sz = sizeY - 2, first = 1;
        while (sz > 0)
        {
            int half = sz >> 1;
            int mid = first + half;
            bool pred = Unsafe.Add(ref margRef, mid) < sy;
            first = pred ? mid + 1 : first;
            sz = pred ? sz - (half + 1) : half;
        }
        int row = sizeY < 2 ? 0 : Clamp(first - 1, 0, sizeY - 2);
        sy -= Unsafe.Add(ref margRef, row);

        int sizeX = m_sizeX;
        int offset = row * sizeX;
        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);
        Float r0 = Unsafe.Add(ref condRef, offset + sizeX - 1);
        Float r1 = Unsafe.Add(ref condRef, offset + (sizeX * 2 - 1));

        bool is_const = FMath.Abs(r0 - r1) < 1e-4f * (r0 + r1);
        sy = is_const ? (2f * sy) : (r0 - SafeSqrt(r0 * r0 - 2f * sy * (r0 - r1)));
        sy /= is_const ? (r0 + r1) : (r0 - r1);

        Float sy0 = 1f - sy;
        sx *= sy0 * r0 + sy * r1;

        sz = sizeX - 2;
        first = 1;
        int rowOff1 = offset + sizeX;
        while (sz > 0)
        {
            int half = sz >> 1;
            int mid = first + half;
            float v0 = Unsafe.Add(ref condRef, offset + mid);
            float v1 = Unsafe.Add(ref condRef, rowOff1 + mid);
            bool pred = (float)(sy0 * v0 + sy * v1) < sx;
            first = pred ? mid + 1 : first;
            sz = pred ? sz - (half + 1) : half;
        }
        int col = sizeX < 2 ? 0 : Clamp(first - 1, 0, sizeX - 2);
        {
            float v0 = Unsafe.Add(ref condRef, offset + col);
            float v1 = Unsafe.Add(ref condRef, rowOff1 + col);
            sx -= (float)(sy0 * v0 + sy * v1);
        }

        offset += col;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        Float v00 = Unsafe.Add(ref dataRef, offset);
        Float v10 = Unsafe.Add(ref dataRef, offset + 1);
        Float v01 = Unsafe.Add(ref dataRef, offset + sizeX);
        Float v11 = Unsafe.Add(ref dataRef, offset + sizeX + 1);
        Float c0 = FMA(sy0, v00, sy * v01);
        Float c1 = FMA(sy0, v10, sy * v11);

        is_const = FMath.Abs(c0 - c1) < 1e-4f * (c0 + c1);
        sx = is_const ? (2f * sx) : (c0 - SafeSqrt(c0 * c0 - 2f * sx * (c0 - c1)));
        sx /= is_const ? (c0 + c1) : (c0 - c1);

        return new PLSample(
            new Point2f((col + sx) * m_patchSizeX, (row + sy) * m_patchSizeY),
            ((1f - sx) * c0 + sx * c1) * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample SampleDim1(Point2f sample, Float param0)
    {
        Float sx = Clamp(sample.x, 1 - OneMinusEpsilon, OneMinusEpsilon);
        Float sy = Clamp(sample.y, 1 - OneMinusEpsilon, OneMinusEpsilon);

        int idx0;
        float w00, w01;
        if (m_dim0Unit)
        {
            idx0 = 0;
            w00 = 1f;
            w01 = 0f;
        }
        else
        {
            float[] vals0 = m_paramVals0!;
            idx0 = FindIntervalFloat(vals0, m_paramSize0, param0);
            ref float r0Ref = ref MemoryMarshal.GetArrayDataReference(vals0);
            float p0 = Unsafe.Add(ref r0Ref, idx0);
            float p1 = Unsafe.Add(ref r0Ref, idx0 + 1);
            w01 = (float)Clamp((param0 - p0) / (p1 - p0), (Float)0, (Float)1);
            w00 = 1f - w01;
        }

        int sliceOffset = m_paramStride0 * idx0;
        int sizeY = m_sizeY, sizeX = m_sizeX;
        int s0M = m_stride0Marg, s0S = m_stride0Slice;
        int margOff = sliceOffset * sizeY;
        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);

        int sz = sizeY - 2, first = 1;
        while (sz > 0)
        {
            int half = sz >> 1;
            int mid = first + half;
            bool pred = (float)LookupDim1Scalar(ref margRef, margOff + mid, s0M, w00, w01) < sy;
            first = pred ? mid + 1 : first;
            sz = pred ? sz - (half + 1) : half;
        }
        int row = sizeY < 2 ? 0 : Clamp(first - 1, 0, sizeY - 2);
        sy -= (float)LookupDim1Scalar(ref margRef, margOff + row, s0M, w00, w01);

        int offset = row * sizeX + sliceOffset * m_sliceSize;
        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);
        Float r0 = LookupDim1Scalar(ref condRef, offset + sizeX - 1, s0S, w00, w01);
        Float r1 = LookupDim1Scalar(ref condRef, offset + (sizeX * 2 - 1), s0S, w00, w01);

        bool is_const = FMath.Abs(r0 - r1) < 1e-4f * (r0 + r1);
        sy = is_const ? (2f * sy) : (r0 - SafeSqrt(r0 * r0 - 2f * sy * (r0 - r1)));
        sy /= is_const ? (r0 + r1) : (r0 - r1);

        Float sy0 = 1f - sy;
        sx *= sy0 * r0 + sy * r1;

        sz = sizeX - 2;
        first = 1;
        int rowOff1 = offset + sizeX;
        while (sz > 0)
        {
            int half = sz >> 1;
            int mid = first + half;
            float v0 = (float)LookupDim1Scalar(ref condRef, offset + mid, s0S, w00, w01);
            float v1 = (float)LookupDim1Scalar(ref condRef, rowOff1 + mid, s0S, w00, w01);
            bool pred = (float)(sy0 * v0 + sy * v1) < sx;
            first = pred ? mid + 1 : first;
            sz = pred ? sz - (half + 1) : half;
        }
        int col = sizeX < 2 ? 0 : Clamp(first - 1, 0, sizeX - 2);
        {
            float v0 = (float)LookupDim1Scalar(ref condRef, offset + col, s0S, w00, w01);
            float v1 = (float)LookupDim1Scalar(ref condRef, rowOff1 + col, s0S, w00, w01);
            sx -= (float)(sy0 * v0 + sy * v1);
        }

        offset += col;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        Float v00 = LookupDim1Scalar(ref dataRef, offset, s0S, w00, w01);
        Float v10 = LookupDim1Scalar(ref dataRef, offset + 1, s0S, w00, w01);
        Float v01 = LookupDim1Scalar(ref dataRef, offset + sizeX, s0S, w00, w01);
        Float v11 = LookupDim1Scalar(ref dataRef, offset + sizeX + 1, s0S, w00, w01);
        Float c0 = FMA(sy0, v00, sy * v01);
        Float c1 = FMA(sy0, v10, sy * v11);

        is_const = FMath.Abs(c0 - c1) < 1e-4f * (c0 + c1);
        sx = is_const ? (2f * sx) : (c0 - SafeSqrt(c0 * c0 - 2f * sx * (c0 - c1)));
        sx /= is_const ? (c0 + c1) : (c0 - c1);

        return new PLSample(
            new Point2f((col + sx) * m_patchSizeX, (row + sy) * m_patchSizeY),
            ((1f - sx) * c0 + sx * c1) * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample SampleImpl2(Point2f sample, int sliceOffset, float w00, float w01, float w10, float w11)
    {
        Float sx = Clamp(sample.x, 1 - OneMinusEpsilon, OneMinusEpsilon);
        Float sy = Clamp(sample.y, 1 - OneMinusEpsilon, OneMinusEpsilon);

        int sizeY = m_sizeY, sizeX = m_sizeX;
        int s0M = m_stride0Marg, s1M = m_stride1Marg;
        int s0S = m_stride0Slice, s1S = m_stride1Slice;
        int margOff = sliceOffset * sizeY;
        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);

        /* Sample the row first (branchless specialized binary search) */
        int sz = sizeY - 2, first = 1;
        if (m_dim0Unit && !m_dim1Unit)
        {
            int m0 = margOff, m1 = margOff + s1M;
            while (sz > 0)
            {
                int half = sz >> 1;
                int mid = first + half;
                Float mv = FMA((Float)Unsafe.Add(ref margRef, m0 + mid), (Float)w10,
                               (Float)Unsafe.Add(ref margRef, m1 + mid) * (Float)w11);
                bool pred = (float)mv < sy;
                first = pred ? mid + 1 : first;
                sz = pred ? sz - (half + 1) : half;
            }
        }
        else if (!m_dim0Unit && !m_dim1Unit)
        {
            int m00 = margOff, m10 = margOff + s0M;
            int m01 = margOff + s1M, m11 = m01 + s0M;
            while (sz > 0)
            {
                int half = sz >> 1;
                int mid = first + half;
                Float a0 = FMA((Float)Unsafe.Add(ref margRef, m00 + mid), (Float)w00,
                               (Float)Unsafe.Add(ref margRef, m10 + mid) * (Float)w01);
                Float a1 = FMA((Float)Unsafe.Add(ref margRef, m01 + mid), (Float)w00,
                               (Float)Unsafe.Add(ref margRef, m11 + mid) * (Float)w01);
                Float mv = FMA(a0, (Float)w10, a1 * (Float)w11);
                bool pred = (float)mv < sy;
                first = pred ? mid + 1 : first;
                sz = pred ? sz - (half + 1) : half;
            }
        }
        else
        {
            while (sz > 0)
            {
                int half = sz >> 1;
                int mid = first + half;
                bool pred = (float)LookupDim2Scalar(ref margRef, margOff + mid, s0M, s1M, w00, w01, w10, w11) < sy;
                first = pred ? mid + 1 : first;
                sz = pred ? sz - (half + 1) : half;
            }
        }
        int row = sizeY < 2 ? 0 : Clamp(first - 1, 0, sizeY - 2);
        sy -= (float)LookupDim2Scalar(ref margRef, margOff + row, s0M, s1M, w00, w01, w10, w11);

        int offset = row * sizeX + sliceOffset * m_sliceSize;
        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);
        Float r0 = LookupDim2Scalar(ref condRef, offset + sizeX - 1, s0S, s1S, w00, w01, w10, w11);
        Float r1 = LookupDim2Scalar(ref condRef, offset + (sizeX * 2 - 1), s0S, s1S, w00, w01, w10, w11);

        bool is_const = FMath.Abs(r0 - r1) < 1e-4f * (r0 + r1);
        sy = is_const ? (2f * sy) : (r0 - SafeSqrt(r0 * r0 - 2f * sy * (r0 - r1)));
        sy /= is_const ? (r0 + r1) : (r0 - r1);

        /* Sample the column next (branchless specialized binary search) */
        Float sy0 = 1f - sy;
        sx *= sy0 * r0 + sy * r1;

        sz = sizeX - 2;
        first = 1;
        if (m_dim0Unit && !m_dim1Unit)
        {
            int c00 = offset, c01 = offset + s1S;
            int r00 = c00 + sizeX, r01 = c01 + sizeX;
            while (sz > 0)
            {
                int half = sz >> 1;
                int mid = first + half;
                float v0 = (float)FMA((Float)Unsafe.Add(ref condRef, c00 + mid), (Float)w10,
                                      (Float)Unsafe.Add(ref condRef, c01 + mid) * (Float)w11);
                float v1 = (float)FMA((Float)Unsafe.Add(ref condRef, r00 + mid), (Float)w10,
                                      (Float)Unsafe.Add(ref condRef, r01 + mid) * (Float)w11);
                bool pred = (float)(sy0 * v0 + sy * v1) < sx;
                first = pred ? mid + 1 : first;
                sz = pred ? sz - (half + 1) : half;
            }
        }
        else if (!m_dim0Unit && !m_dim1Unit)
        {
            int c00 = offset, c10 = offset + s0S;
            int c01 = offset + s1S, c11 = c01 + s0S;
            int r00 = c00 + sizeX, r10 = c10 + sizeX;
            int r01 = c01 + sizeX, r11 = c11 + sizeX;
            while (sz > 0)
            {
                int half = sz >> 1;
                int mid = first + half;
                Float a0 = FMA((Float)Unsafe.Add(ref condRef, c00 + mid), (Float)w00,
                               (Float)Unsafe.Add(ref condRef, c10 + mid) * (Float)w01);
                Float a1 = FMA((Float)Unsafe.Add(ref condRef, c01 + mid), (Float)w00,
                               (Float)Unsafe.Add(ref condRef, c11 + mid) * (Float)w01);
                float v0 = (float)FMA(a0, (Float)w10, a1 * (Float)w11);

                Float b0 = FMA((Float)Unsafe.Add(ref condRef, r00 + mid), (Float)w00,
                               (Float)Unsafe.Add(ref condRef, r10 + mid) * (Float)w01);
                Float b1 = FMA((Float)Unsafe.Add(ref condRef, r01 + mid), (Float)w00,
                               (Float)Unsafe.Add(ref condRef, r11 + mid) * (Float)w01);
                float v1 = (float)FMA(b0, (Float)w10, b1 * (Float)w11);

                bool pred = (float)(sy0 * v0 + sy * v1) < sx;
                first = pred ? mid + 1 : first;
                sz = pred ? sz - (half + 1) : half;
            }
        }
        else
        {
            int rowOff1 = offset + sizeX;
            while (sz > 0)
            {
                int half = sz >> 1;
                int mid = first + half;
                float v0 = (float)LookupDim2Scalar(ref condRef, offset + mid, s0S, s1S, w00, w01, w10, w11);
                float v1 = (float)LookupDim2Scalar(ref condRef, rowOff1 + mid, s0S, s1S, w00, w01, w10, w11);
                bool pred = (float)(sy0 * v0 + sy * v1) < sx;
                first = pred ? mid + 1 : first;
                sz = pred ? sz - (half + 1) : half;
            }
        }
        int col = sizeX < 2 ? 0 : Clamp(first - 1, 0, sizeX - 2);
        {
            float v0 = (float)LookupDim2Scalar(ref condRef, offset + col, s0S, s1S, w00, w01, w10, w11);
            float v1 = (float)LookupDim2Scalar(ref condRef, offset + sizeX + col, s0S, s1S, w00, w01, w10, w11);
            sx -= (float)(sy0 * v0 + sy * v1);
        }

        offset += col;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        Float v00, v10, v01, v11;
#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> patch = Lookup4Dim2(ref dataRef, offset, w00, w01, w10, w11);
        v00 = patch.GetElement(0);
        v10 = patch.GetElement(1);
        v01 = patch.GetElement(2);
        v11 = patch.GetElement(3);
#else
        v00 = LookupDim2Scalar(ref dataRef, offset, s0S, s1S, w00, w01, w10, w11);
        v10 = LookupDim2Scalar(ref dataRef, offset + 1, s0S, s1S, w00, w01, w10, w11);
        v01 = LookupDim2Scalar(ref dataRef, offset + sizeX, s0S, s1S, w00, w01, w10, w11);
        v11 = LookupDim2Scalar(ref dataRef, offset + sizeX + 1, s0S, s1S, w00, w01, w10, w11);
#endif
        Float c0 = FMA(sy0, v00, sy * v01);
        Float c1 = FMA(sy0, v10, sy * v11);

        is_const = FMath.Abs(c0 - c1) < 1e-4f * (c0 + c1);
        sx = is_const ? (2f * sx) : (c0 - SafeSqrt(c0 * c0 - 2f * sx * (c0 - c1)));
        sx /= is_const ? (c0 + c1) : (c0 - c1);

        return new PLSample(
            new Point2f((col + sx) * m_patchSizeX, (row + sy) * m_patchSizeY),
            ((1f - sx) * c0 + sx * c1) * m_invPatchArea);
    }

    /// Inverse of the mapping implemented in Sample()
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public PLSample Invert(Point2f sample, params ReadOnlySpan<Float> param)
    {
        CHECK_EQ(param.Length, Dimension);
        if (Dimension == 0)
            return InvertDim0(sample);
        if (Dimension == 2)
        {
            PiecewiseLinear2DParam2 p2 = LookupParams2(param[0], param[1]);
            return InvertWithParams(sample, in p2);
        }
        if (Dimension == 1)
            return InvertDim1(sample, param[0]);
        return InvertGeneric(sample, param);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal PLSample InvertWithParams(Point2f sample, in PiecewiseLinear2DParam2 p)
    {
        DCHECK_EQ(Dimension, 2);
        int sliceOffset = m_paramStride0 * p.Idx0 + m_paramStride1 * p.Idx1;
        return InvertImpl2(sample, sliceOffset, p.W00, p.W01, p.W10, p.W11);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample InvertDim0(Point2f sample)
    {
        sample.x *= m_invPatchSizeX;
        sample.y *= m_invPatchSizeY;
        int posX = Min((int)sample.x, m_maxPosX);
        int posY = Min((int)sample.y, m_maxPosY);
        sample.x -= posX;
        sample.y -= posY;

        int sizeX = m_sizeX;
        int rowBase = posY * sizeX;
        int offset = rowBase + posX;

        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        Float v00 = Unsafe.Add(ref dataRef, offset);
        Float v10 = Unsafe.Add(ref dataRef, offset + 1);
        Float v01 = Unsafe.Add(ref dataRef, offset + sizeX);
        Float v11 = Unsafe.Add(ref dataRef, offset + sizeX + 1);

        Float w1x = sample.x, w1y = sample.y;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        Float c0 = FMA(w0y, v00, w1y * v01);
        Float c1 = FMA(w0y, v10, w1y * v11);
        Float pdf = FMA(w0x, c0, w1x * c1);

        sample.x *= c0 + .5f * sample.x * (c1 - c0);

        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);
        Float v0 = Unsafe.Add(ref condRef, offset);
        Float v1 = Unsafe.Add(ref condRef, offset + sizeX);
        sample.x += w0y * v0 + w1y * v1;

        Float r0 = Unsafe.Add(ref condRef, rowBase + sizeX - 1);
        Float r1 = Unsafe.Add(ref condRef, rowBase + (sizeX * 2 - 1));
        sample.x /= w0y * r0 + w1y * r1;

        sample.y *= r0 + .5f * sample.y * (r1 - r0);

        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);
        sample.y += Unsafe.Add(ref margRef, posY);

        return new PLSample(sample, pdf * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample InvertDim1(Point2f sample, Float param0)
    {
        int idx0;
        float w00, w01;
        if (m_dim0Unit)
        {
            idx0 = 0;
            w00 = 1f;
            w01 = 0f;
        }
        else
        {
            float[] vals0 = m_paramVals0!;
            idx0 = FindIntervalFloat(vals0, m_paramSize0, param0);
            ref float r0Ref = ref MemoryMarshal.GetArrayDataReference(vals0);
            float p0 = Unsafe.Add(ref r0Ref, idx0);
            float p1 = Unsafe.Add(ref r0Ref, idx0 + 1);
            w01 = (float)Clamp((param0 - p0) / (p1 - p0), (Float)0, (Float)1);
            w00 = 1f - w01;
        }

        int sliceOffset = m_paramStride0 * idx0;
        sample.x *= m_invPatchSizeX;
        sample.y *= m_invPatchSizeY;
        int posX = Min((int)sample.x, m_maxPosX);
        int posY = Min((int)sample.y, m_maxPosY);
        sample.x -= posX;
        sample.y -= posY;

        int sizeX = m_sizeX;
        int s0S = m_stride0Slice, s0M = m_stride0Marg;
        int rowBase = posY * sizeX + sliceOffset * m_sliceSize;
        int offset = rowBase + posX;

        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        Float v00 = LookupDim1Scalar(ref dataRef, offset, s0S, w00, w01);
        Float v10 = LookupDim1Scalar(ref dataRef, offset + 1, s0S, w00, w01);
        Float v01 = LookupDim1Scalar(ref dataRef, offset + sizeX, s0S, w00, w01);
        Float v11 = LookupDim1Scalar(ref dataRef, offset + sizeX + 1, s0S, w00, w01);

        Float w1x = sample.x, w1y = sample.y;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        Float c0 = FMA(w0y, v00, w1y * v01);
        Float c1 = FMA(w0y, v10, w1y * v11);
        Float pdf = FMA(w0x, c0, w1x * c1);

        sample.x *= c0 + .5f * sample.x * (c1 - c0);

        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);
        Float v0 = LookupDim1Scalar(ref condRef, offset, s0S, w00, w01);
        Float v1 = LookupDim1Scalar(ref condRef, offset + sizeX, s0S, w00, w01);
        sample.x += w0y * v0 + w1y * v1;

        Float r0 = LookupDim1Scalar(ref condRef, rowBase + sizeX - 1, s0S, w00, w01);
        Float r1 = LookupDim1Scalar(ref condRef, rowBase + (sizeX * 2 - 1), s0S, w00, w01);
        sample.x /= w0y * r0 + w1y * r1;

        sample.y *= r0 + .5f * sample.y * (r1 - r0);

        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);
        sample.y += LookupDim1Scalar(ref margRef, sliceOffset * m_sizeY + posY, s0M, w00, w01);

        return new PLSample(sample, pdf * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample InvertImpl2(Point2f sample, int sliceOffset, float w00, float w01, float w10, float w11)
    {
        sample.x *= m_invPatchSizeX;
        sample.y *= m_invPatchSizeY;
        int posX = Min((int)sample.x, m_maxPosX);
        int posY = Min((int)sample.y, m_maxPosY);
        sample.x -= posX;
        sample.y -= posY;

        int sizeX = m_sizeX;
        int s0S = m_stride0Slice, s1S = m_stride1Slice;
        int rowBase = posY * sizeX + sliceOffset * m_sliceSize;
        int offset = rowBase + posX;

        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);
        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);

        Float w1x = sample.x, w1y = sample.y;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        Float v00, v10, v01, v11, v0, v1, r0, r1, margVal;
        if (m_dim0Unit && !m_dim1Unit)
        {
#if !PBRT_FLOAT_AS_DOUBLE
            Vector128<float> patch = SimdFma(LoadPatch4(ref dataRef, offset, sizeX), Vector128.Create(w10),
                                             LoadPatch4(ref dataRef, offset + s1S, sizeX) * Vector128.Create(w11));
            v00 = patch.GetElement(0);
            v10 = patch.GetElement(1);
            v01 = patch.GetElement(2);
            v11 = patch.GetElement(3);
#else
            v00 = FMA((Float)Unsafe.Add(ref dataRef, offset), (Float)w10,
                      (Float)Unsafe.Add(ref dataRef, offset + s1S) * (Float)w11);
            v10 = FMA((Float)Unsafe.Add(ref dataRef, offset + 1), (Float)w10,
                      (Float)Unsafe.Add(ref dataRef, offset + 1 + s1S) * (Float)w11);
            v01 = FMA((Float)Unsafe.Add(ref dataRef, offset + sizeX), (Float)w10,
                      (Float)Unsafe.Add(ref dataRef, offset + sizeX + s1S) * (Float)w11);
            v11 = FMA((Float)Unsafe.Add(ref dataRef, offset + sizeX + 1), (Float)w10,
                      (Float)Unsafe.Add(ref dataRef, offset + sizeX + 1 + s1S) * (Float)w11);
#endif
            int off1 = offset + sizeX;
            v0 = FMA((Float)Unsafe.Add(ref condRef, offset), (Float)w10,
                     (Float)Unsafe.Add(ref condRef, offset + s1S) * (Float)w11);
            v1 = FMA((Float)Unsafe.Add(ref condRef, off1), (Float)w10,
                     (Float)Unsafe.Add(ref condRef, off1 + s1S) * (Float)w11);

            int rIdx0 = rowBase + sizeX - 1;
            int rIdx1 = rowBase + (sizeX * 2 - 1);
            r0 = FMA((Float)Unsafe.Add(ref condRef, rIdx0), (Float)w10,
                     (Float)Unsafe.Add(ref condRef, rIdx0 + s1S) * (Float)w11);
            r1 = FMA((Float)Unsafe.Add(ref condRef, rIdx1), (Float)w10,
                     (Float)Unsafe.Add(ref condRef, rIdx1 + s1S) * (Float)w11);

            int mIdx = sliceOffset * m_sizeY + posY;
            margVal = FMA((Float)Unsafe.Add(ref margRef, mIdx), (Float)w10,
                          (Float)Unsafe.Add(ref margRef, mIdx + m_stride1Marg) * (Float)w11);
        }
        else
        {
#if !PBRT_FLOAT_AS_DOUBLE
            Vector128<float> patch = Lookup4Dim2(ref dataRef, offset, w00, w01, w10, w11);
            v00 = patch.GetElement(0);
            v10 = patch.GetElement(1);
            v01 = patch.GetElement(2);
            v11 = patch.GetElement(3);
#else
            v00 = LookupDim2Scalar(ref dataRef, offset, s0S, s1S, w00, w01, w10, w11);
            v10 = LookupDim2Scalar(ref dataRef, offset + 1, s0S, s1S, w00, w01, w10, w11);
            v01 = LookupDim2Scalar(ref dataRef, offset + sizeX, s0S, s1S, w00, w01, w10, w11);
            v11 = LookupDim2Scalar(ref dataRef, offset + sizeX + 1, s0S, s1S, w00, w01, w10, w11);
#endif
            v0 = LookupDim2Scalar(ref condRef, offset, s0S, s1S, w00, w01, w10, w11);
            v1 = LookupDim2Scalar(ref condRef, offset + sizeX, s0S, s1S, w00, w01, w10, w11);
            r0 = LookupDim2Scalar(ref condRef, rowBase + sizeX - 1, s0S, s1S, w00, w01, w10, w11);
            r1 = LookupDim2Scalar(ref condRef, rowBase + (sizeX * 2 - 1), s0S, s1S, w00, w01, w10, w11);
            margVal = LookupDim2Scalar(ref margRef, sliceOffset * m_sizeY + posY, m_stride0Marg, m_stride1Marg,
                                       w00, w01, w10, w11);
        }

        Float c0 = FMA(w0y, v00, w1y * v01);
        Float c1 = FMA(w0y, v10, w1y * v11);
        Float pdf = FMA(w0x, c0, w1x * c1);

        sample.x *= c0 + .5f * sample.x * (c1 - c0);
        sample.x += w0y * v0 + w1y * v1;
        sample.x /= w0y * r0 + w1y * r1;

        sample.y *= r0 + .5f * sample.y * (r1 - r0);
        sample.y += margVal;

        return new PLSample(sample, pdf * m_invPatchArea);
    }

    /// Evaluate the density at position pos. The distribution is
    /// parameterized by param if applicable.
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    public float Evaluate(Point2f pos, params ReadOnlySpan<Float> param)
    {
        CHECK_EQ(param.Length, Dimension);
        if (Dimension == 0)
            return Evaluate0(pos);
        if (Dimension == 2)
        {
            PiecewiseLinear2DParam2 p2 = LookupParams2(param[0], param[1]);
            return EvaluateWithParams(pos, in p2);
        }
        if (Dimension == 3)
            return Evaluate3(pos, param[0], param[1], param[2]);
        if (Dimension == 1)
            return Evaluate1(pos, param[0]);
        return EvaluateGeneric(pos, param);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal float Evaluate0(Point2f pos)
    {
        DCHECK_EQ(Dimension, 0);
        Float px = pos.x * m_invPatchSizeX;
        Float py = pos.y * m_invPatchSizeY;
        int ox = Min((int)px, m_maxPosX);
        int oy = Min((int)py, m_maxPosY);
        Float w1x = px - ox, w1y = py - oy;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        int idx = ox + oy * m_sizeX;
        Float v00 = Unsafe.Add(ref dataRef, idx);
        Float v10 = Unsafe.Add(ref dataRef, idx + 1);
        Float v01 = Unsafe.Add(ref dataRef, idx + m_sizeX);
        Float v11 = Unsafe.Add(ref dataRef, idx + m_sizeX + 1);
        return (float)(FMA(w0y, FMA(w0x, v00, w1x * v10), w1y * FMA(w0x, v01, w1x * v11)) * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private float Evaluate1(Point2f pos, Float param0)
    {
        int idx0;
        float w00, w01;
        if (m_dim0Unit)
        {
            idx0 = 0;
            w00 = 1f;
            w01 = 0f;
        }
        else
        {
            float[] vals0 = m_paramVals0!;
            idx0 = FindIntervalFloat(vals0, m_paramSize0, param0);
            ref float r0 = ref MemoryMarshal.GetArrayDataReference(vals0);
            float p0 = Unsafe.Add(ref r0, idx0);
            float p1 = Unsafe.Add(ref r0, idx0 + 1);
            w01 = (float)Clamp((param0 - p0) / (p1 - p0), (Float)0, (Float)1);
            w00 = 1f - w01;
        }

        Float px = pos.x * m_invPatchSizeX;
        Float py = pos.y * m_invPatchSizeY;
        int ox = Min((int)px, m_maxPosX);
        int oy = Min((int)py, m_maxPosY);
        Float w1x = px - ox, w1y = py - oy;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        int index = ox + oy * m_sizeX + (m_paramStride0 * idx0) * m_sliceSize;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        int s0S = m_stride0Slice;
        Float v00 = LookupDim1Scalar(ref dataRef, index, s0S, w00, w01);
        Float v10 = LookupDim1Scalar(ref dataRef, index + 1, s0S, w00, w01);
        Float v01 = LookupDim1Scalar(ref dataRef, index + m_sizeX, s0S, w00, w01);
        Float v11 = LookupDim1Scalar(ref dataRef, index + m_sizeX + 1, s0S, w00, w01);

        return (float)(FMA(w0y, FMA(w0x, v00, w1x * v10), w1y * FMA(w0x, v01, w1x * v11)) * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal float EvaluateWithParams(Point2f pos, in PiecewiseLinear2DParam2 p)
    {
        DCHECK_EQ(Dimension, 2);
        Float px = pos.x * m_invPatchSizeX;
        Float py = pos.y * m_invPatchSizeY;
        int ox = Min((int)px, m_maxPosX);
        int oy = Min((int)py, m_maxPosY);
        Float w1x = px - ox, w1y = py - oy;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        int sliceOffset = m_paramStride0 * p.Idx0 + m_paramStride1 * p.Idx1;
        int index = ox + oy * m_sizeX + sliceOffset * m_sliceSize;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);

#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> patch = Lookup4Dim2(ref dataRef, index, p.W00, p.W01, p.W10, p.W11);
        return FMA(w0y, FMA(w0x, patch.GetElement(0), w1x * patch.GetElement(1)),
                   w1y * FMA(w0x, patch.GetElement(2), w1x * patch.GetElement(3))) * m_invPatchArea;
#else
        int s0S = m_stride0Slice, s1S = m_stride1Slice;
        Float v00 = LookupDim2Scalar(ref dataRef, index, s0S, s1S, p.W00, p.W01, p.W10, p.W11);
        Float v10 = LookupDim2Scalar(ref dataRef, index + 1, s0S, s1S, p.W00, p.W01, p.W10, p.W11);
        Float v01 = LookupDim2Scalar(ref dataRef, index + m_sizeX, s0S, s1S, p.W00, p.W01, p.W10, p.W11);
        Float v11 = LookupDim2Scalar(ref dataRef, index + m_sizeX + 1, s0S, s1S, p.W00, p.W01, p.W10, p.W11);
        return (float)(FMA(w0y, FMA(w0x, v00, w1x * v10), w1y * FMA(w0x, v01, w1x * v11)) * m_invPatchArea);
#endif
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private float Evaluate3(Point2f pos, Float param0, Float param1, Float param2)
    {
        PiecewiseLinear2DParam2 p2 = LookupParams2(param0, param1);
        int idx2;
        float w20, w21;
        if (m_dim2Unit)
        {
            idx2 = 0;
            w20 = 1f;
            w21 = 0f;
        }
        else
        {
            float[] vals2 = m_paramVals2!;
            idx2 = FindIntervalFloat(vals2, m_paramSize2, param2);
            ref float r2 = ref MemoryMarshal.GetArrayDataReference(vals2);
            float v0 = Unsafe.Add(ref r2, idx2);
            float v1 = Unsafe.Add(ref r2, idx2 + 1);
            w21 = (float)Clamp((param2 - v0) / (v1 - v0), (Float)0, (Float)1);
            w20 = 1f - w21;
        }

        Float px = pos.x * m_invPatchSizeX;
        Float py = pos.y * m_invPatchSizeY;
        int ox = Min((int)px, m_maxPosX);
        int oy = Min((int)py, m_maxPosY);
        Float w1x = px - ox, w1y = py - oy;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        int sliceOffset = m_paramStride0 * p2.Idx0 + m_paramStride1 * p2.Idx1 + m_paramStride2 * idx2;
        int index = ox + oy * m_sizeX + sliceOffset * m_sliceSize;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);

#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> patch = Lookup4Dim2(ref dataRef, index, p2.W00, p2.W01, p2.W10, p2.W11);
        if (!m_dim2Unit)
        {
            Vector128<float> patch1 = Lookup4Dim2(ref dataRef, index + m_stride2Slice, p2.W00, p2.W01, p2.W10, p2.W11);
            patch = SimdFma(patch, Vector128.Create(w20), patch1 * Vector128.Create(w21));
        }
        return FMA(w0y, FMA(w0x, patch.GetElement(0), w1x * patch.GetElement(1)),
                   w1y * FMA(w0x, patch.GetElement(2), w1x * patch.GetElement(3))) * m_invPatchArea;
#else
        Float v00 = LookupDim3Scalar(ref dataRef, index, p2.W00, p2.W01, p2.W10, p2.W11, w20, w21);
        Float v10 = LookupDim3Scalar(ref dataRef, index + 1, p2.W00, p2.W01, p2.W10, p2.W11, w20, w21);
        Float v01 = LookupDim3Scalar(ref dataRef, index + m_sizeX, p2.W00, p2.W01, p2.W10, p2.W11, w20, w21);
        Float v11 = LookupDim3Scalar(ref dataRef, index + m_sizeX + 1, p2.W00, p2.W01, p2.W10, p2.W11, w20, w21);
        return (float)(FMA(w0y, FMA(w0x, v00, w1x * v10), w1y * FMA(w0x, v01, w1x * v11)) * m_invPatchArea);
#endif
    }

    // Batched 4-wavelength spectral evaluation sharing (pos, phi, theta) lookup and 4-wide corner interpolation.
    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal SampledSpectrum Evaluate4NonNegative(Point2f pos, in PiecewiseLinear2DParam2 p2,
                                                  in SampledSpectrum lambdaVals)
    {
        DCHECK_EQ(Dimension, 3);
        Float px = pos.x * m_invPatchSizeX;
        Float py = pos.y * m_invPatchSizeY;
        int ox = Min((int)px, m_maxPosX);
        int oy = Min((int)py, m_maxPosY);
        Float w1x = px - ox, w1y = py - oy;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        int slice2 = m_paramStride0 * p2.Idx0 + m_paramStride1 * p2.Idx1;
        int baseIndex = ox + oy * m_sizeX + slice2 * m_sliceSize;
        Float scale = m_invPatchArea;

        float w00 = p2.W00, w01 = p2.W01, w10 = p2.W10, w11 = p2.W11;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        ref float lamRef = ref MemoryMarshal.GetArrayDataReference(m_paramVals2!);
        int lamSize = m_paramSize2;
        int lamStride = m_stride2Slice;
        bool lamUnit = m_dim2Unit;

        Float lam0 = lambdaVals.v.GetElement(0);
        Float lam1 = lambdaVals.v.GetElement(1);
        Float lam2 = lambdaVals.v.GetElement(2);
        Float lam3 = lambdaVals.v.GetElement(3);

        Float r0 = 0, r1 = 0, r2 = 0, r3 = 0;
#if !PBRT_FLOAT_AS_DOUBLE
        int sx = m_sizeX;
        if (m_dim0Unit && !m_dim1Unit && !lamUnit)
        {
            Vector128<float> vw10 = Vector128.Create(w10);
            Vector128<float> vw11 = Vector128.Create(w11);
            int s1 = m_stride1Slice;
            for (int i = 0; i < 4; ++i)
            {
                Float lam = i switch { 0 => lam0, 1 => lam1, 2 => lam2, _ => lam3 };
                int sz = lamSize - 2, first = 1;
                while (sz > 0)
                {
                    int half = sz >> 1;
                    int mid = first + half;
                    bool pred = Unsafe.Add(ref lamRef, mid) <= lam;
                    first = pred ? mid + 1 : first;
                    sz = pred ? sz - (half + 1) : half;
                }
                int lamIdx = lamSize < 2 ? 0 : Clamp(first - 1, 0, lamSize - 2);
                float lp0 = Unsafe.Add(ref lamRef, lamIdx);
                float lp1 = Unsafe.Add(ref lamRef, lamIdx + 1);
                float w21 = Clamp((lam - lp0) / (lp1 - lp0), 0f, 1f);
                float w20 = 1f - w21;

                int idx = baseIndex + lamIdx * lamStride;
                int idxL = idx + lamStride;
                Vector128<float> v0 = SimdFma(LoadPatch4(ref dataRef, idx, sx), vw10,
                                              LoadPatch4(ref dataRef, idx + s1, sx) * vw11);
                Vector128<float> v1 = SimdFma(LoadPatch4(ref dataRef, idxL, sx), vw10,
                                              LoadPatch4(ref dataRef, idxL + s1, sx) * vw11);
                v0 = SimdFma(v0, Vector128.Create(w20), v1 * Vector128.Create(w21));
                float val = FMA(w0y, FMA(w0x, v0.GetElement(0), w1x * v0.GetElement(1)),
                                w1y * FMA(w0x, v0.GetElement(2), w1x * v0.GetElement(3))) * scale;
                float res = val > 0f ? val : 0f;
                switch (i)
                {
                    case 0: r0 = res; break;
                    case 1: r1 = res; break;
                    case 2: r2 = res; break;
                    default: r3 = res; break;
                }
            }
            return new SampledSpectrum(Vector128.Create(r0, r1, r2, r3));
        }

        Vector128<float> vw00G = Vector128.Create(w00);
        Vector128<float> vw01G = Vector128.Create(w01);
        Vector128<float> vw10G = Vector128.Create(w10);
        Vector128<float> vw11G = Vector128.Create(w11);
        bool dim0Unit = m_dim0Unit;
        bool dim1Unit = m_dim1Unit;
        int s0 = m_stride0Slice, s1G = m_stride1Slice;
#endif

        for (int i = 0; i < 4; ++i)
        {
            int lamIdx;
            float w20, w21;
            if (lamUnit)
            {
                lamIdx = 0;
                w20 = 1f;
                w21 = 0f;
            }
            else
            {
                Float lam = i switch { 0 => lam0, 1 => lam1, 2 => lam2, _ => lam3 };
                int sz = lamSize - 2, first = 1;
                while (sz > 0)
                {
                    int half = sz >> 1;
                    int mid = first + half;
                    bool pred = Unsafe.Add(ref lamRef, mid) <= lam;
                    first = pred ? mid + 1 : first;
                    sz = pred ? sz - (half + 1) : half;
                }
                lamIdx = lamSize < 2 ? 0 : Clamp(first - 1, 0, lamSize - 2);
                float lp0 = Unsafe.Add(ref lamRef, lamIdx);
                float lp1 = Unsafe.Add(ref lamRef, lamIdx + 1);
                w21 = (float)Clamp((lam - lp0) / (lp1 - lp0), (Float)0, (Float)1);
                w20 = 1f - w21;
            }

            int idx = baseIndex + lamIdx * lamStride;
            Float val;
#if !PBRT_FLOAT_AS_DOUBLE
            Vector128<float> v0;
            if (dim0Unit)
            {
                v0 = LoadPatch4(ref dataRef, idx, sx);
                if (!dim1Unit)
                    v0 = SimdFma(v0, vw10G, LoadPatch4(ref dataRef, idx + s1G, sx) * vw11G);
            }
            else
            {
                v0 = SimdFma(LoadPatch4(ref dataRef, idx, sx), vw00G,
                             LoadPatch4(ref dataRef, idx + s0, sx) * vw01G);
                if (!dim1Unit)
                {
                    int idx1 = idx + s1G;
                    Vector128<float> t1 = SimdFma(LoadPatch4(ref dataRef, idx1, sx), vw00G,
                                                  LoadPatch4(ref dataRef, idx1 + s0, sx) * vw01G);
                    v0 = SimdFma(v0, vw10G, t1 * vw11G);
                }
            }
            if (!lamUnit)
            {
                int idxL = idx + lamStride;
                Vector128<float> v1;
                if (dim0Unit)
                {
                    v1 = LoadPatch4(ref dataRef, idxL, sx);
                    if (!dim1Unit)
                        v1 = SimdFma(v1, vw10G, LoadPatch4(ref dataRef, idxL + s1G, sx) * vw11G);
                }
                else
                {
                    v1 = SimdFma(LoadPatch4(ref dataRef, idxL, sx), vw00G,
                                 LoadPatch4(ref dataRef, idxL + s0, sx) * vw01G);
                    if (!dim1Unit)
                    {
                        int idx1 = idxL + s1G;
                        Vector128<float> t1 = SimdFma(LoadPatch4(ref dataRef, idx1, sx), vw00G,
                                                      LoadPatch4(ref dataRef, idx1 + s0, sx) * vw01G);
                        v1 = SimdFma(v1, vw10G, t1 * vw11G);
                    }
                }
                v0 = SimdFma(v0, Vector128.Create(w20), v1 * Vector128.Create(w21));
            }
            val = FMA(w0y, FMA(w0x, v0.GetElement(0), w1x * v0.GetElement(1)),
                      w1y * FMA(w0x, v0.GetElement(2), w1x * v0.GetElement(3))) * scale;
#else
            Float c00 = LookupDim3Scalar(ref dataRef, idx, w00, w01, w10, w11, w20, w21);
            Float c10 = LookupDim3Scalar(ref dataRef, idx + 1, w00, w01, w10, w11, w20, w21);
            Float c01 = LookupDim3Scalar(ref dataRef, idx + m_sizeX, w00, w01, w10, w11, w20, w21);
            Float c11 = LookupDim3Scalar(ref dataRef, idx + m_sizeX + 1, w00, w01, w10, w11, w20, w21);
            val = (Float)(float)(FMA(w0y, FMA(w0x, c00, w1x * c10), w1y * FMA(w0x, c01, w1x * c11)) * scale);
#endif
            Float res = val > 0 ? val : 0;
            switch (i)
            {
                case 0: r0 = res; break;
                case 1: r1 = res; break;
                case 2: r2 = res; break;
                default: r3 = res; break;
            }
        }
#if !PBRT_FLOAT_AS_DOUBLE
        return new SampledSpectrum(Vector128.Create(r0, r1, r2, r3));
#else
        return new SampledSpectrum(Vector256.Create(r0, r1, r2, r3));
#endif
    }

    // ---- Generic fallbacks for Dimension >= 3 (Sample/Invert) or Dimension >= 4 (Evaluate) ----

    private int ParamWeights(ReadOnlySpan<Float> param, Span<float> param_weight)
    {
        CHECK_EQ(param.Length, Dimension);
        int slice_offset = 0;
        for (int dim = 0; dim < Dimension; ++dim)
        {
            if (m_param_size[dim] == 1)
            {
                param_weight[2 * dim] = 1f;
                param_weight[2 * dim + 1] = 0f;
                continue;
            }

            int param_index = FindIntervalFloat(m_param_values[dim], m_param_size[dim], param[dim]);
            float p0 = m_param_values[dim][param_index], p1 = m_param_values[dim][param_index + 1];

            param_weight[2 * dim + 1] = (float)Clamp((param[dim] - p0) / (p1 - p0), (Float)0, (Float)1);
            param_weight[2 * dim] = 1f - param_weight[2 * dim + 1];
            slice_offset += m_param_strides[dim] * param_index;
        }
        return slice_offset;
    }

    private PLSample SampleGeneric(Point2f sample, ReadOnlySpan<Float> param)
    {
        sample[0] = Clamp(sample[0], 1 - OneMinusEpsilon, OneMinusEpsilon);
        sample[1] = Clamp(sample[1], 1 - OneMinusEpsilon, OneMinusEpsilon);

        Span<float> param_weight = stackalloc float[2 * Max(Dimension, 1)];
        int slice_offset = ParamWeights(param, param_weight);

        int offset = slice_offset * m_sizeY;
        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);
        int sz = m_sizeY - 2, first = 1;
        while (sz > 0)
        {
            int half = sz >> 1;
            int mid = first + half;
            bool pred = (float)LookupFlat(Dimension, ref margRef, offset + mid, m_sizeY, param_weight) < sample.y;
            first = pred ? mid + 1 : first;
            sz = pred ? sz - (half + 1) : half;
        }
        int row = m_sizeY < 2 ? 0 : Clamp(first - 1, 0, m_sizeY - 2);
        sample.y -= (float)LookupFlat(Dimension, ref margRef, offset + row, m_sizeY, param_weight);

        int slice_size = m_sliceSize;
        offset = row * m_sizeX + slice_offset * slice_size;
        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);

        Float r0 = LookupFlat(Dimension, ref condRef, offset + m_sizeX - 1, slice_size, param_weight),
              r1 = LookupFlat(Dimension, ref condRef, offset + (m_sizeX * 2 - 1), slice_size, param_weight);

        bool is_const = FMath.Abs(r0 - r1) < 1e-4f * (r0 + r1);
        sample.y = is_const ? (2f * sample.y) : (r0 - SafeSqrt(r0 * r0 - 2f * sample.y * (r0 - r1)));
        sample.y /= is_const ? (r0 + r1) : (r0 - r1);

        sample.x *= (1f - sample.y) * r0 + sample.y * r1;

        sz = m_sizeX - 2;
        first = 1;
        while (sz > 0)
        {
            int half = sz >> 1;
            int mid = first + half;
            float v0 = (float)LookupFlat(Dimension, ref condRef, offset + mid, slice_size, param_weight);
            float v1 = (float)LookupFlat(Dimension, ref condRef, offset + m_sizeX + mid, slice_size, param_weight);
            bool pred = (float)((1f - sample.y) * v0 + sample.y * v1) < sample.x;
            first = pred ? mid + 1 : first;
            sz = pred ? sz - (half + 1) : half;
        }
        int col = m_sizeX < 2 ? 0 : Clamp(first - 1, 0, m_sizeX - 2);
        {
            float v0 = (float)LookupFlat(Dimension, ref condRef, offset + col, slice_size, param_weight);
            float v1 = (float)LookupFlat(Dimension, ref condRef, offset + m_sizeX + col, slice_size, param_weight);
            sample.x -= (float)((1f - sample.y) * v0 + sample.y * v1);
        }

        offset += col;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        Float v00 = LookupFlat(Dimension, ref dataRef, offset, slice_size, param_weight),
              v10 = LookupFlat(Dimension, ref dataRef, offset + 1, slice_size, param_weight),
              v01 = LookupFlat(Dimension, ref dataRef, offset + m_sizeX, slice_size, param_weight),
              v11 = LookupFlat(Dimension, ref dataRef, offset + m_sizeX + 1, slice_size, param_weight),
              c0 = FMA((1f - sample.y), v00, sample.y * v01),
              c1 = FMA((1f - sample.y), v10, sample.y * v11);

        is_const = FMath.Abs(c0 - c1) < 1e-4f * (c0 + c1);
        sample.x = is_const ? (2f * sample.x) : (c0 - SafeSqrt(c0 * c0 - 2f * sample.x * (c0 - c1)));
        sample.x /= is_const ? (c0 + c1) : (c0 - c1);

        return new PLSample(
            new Point2f((col + sample.x) * m_patchSizeX, (row + sample.y) * m_patchSizeY),
            ((1f - sample.x) * c0 + sample.x * c1) * m_invPatchArea);
    }

    private PLSample InvertGeneric(Point2f sample, ReadOnlySpan<Float> param)
    {
        Span<float> param_weight = stackalloc float[2 * Max(Dimension, 1)];
        int slice_offset = ParamWeights(param, param_weight);

        sample.x *= m_invPatchSizeX;
        sample.y *= m_invPatchSizeY;
        int posX = Min((int)sample.x, m_maxPosX);
        int posY = Min((int)sample.y, m_maxPosY);
        sample.x -= posX;
        sample.y -= posY;

        int slice_size = m_sliceSize;
        int rowBase = posY * m_sizeX + slice_offset * slice_size;
        int offset = rowBase + posX;

        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);
        Float v00 = LookupFlat(Dimension, ref dataRef, offset, slice_size, param_weight),
              v10 = LookupFlat(Dimension, ref dataRef, offset + 1, slice_size, param_weight),
              v01 = LookupFlat(Dimension, ref dataRef, offset + m_sizeX, slice_size, param_weight),
              v11 = LookupFlat(Dimension, ref dataRef, offset + m_sizeX + 1, slice_size, param_weight);

        Float w1x = sample.x, w1y = sample.y;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        Float c0 = FMA(w0y, v00, w1y * v01), c1 = FMA(w0y, v10, w1y * v11),
              pdf = FMA(w0x, c0, w1x * c1);

        sample.x *= c0 + .5f * sample.x * (c1 - c0);

        ref float condRef = ref MemoryMarshal.GetArrayDataReference(m_conditional_cdf);
        Float v0 = LookupFlat(Dimension, ref condRef, offset, slice_size, param_weight),
              v1 = LookupFlat(Dimension, ref condRef, offset + m_sizeX, slice_size, param_weight);

        sample.x += w0y * v0 + w1y * v1;

        Float r0 = LookupFlat(Dimension, ref condRef, rowBase + m_sizeX - 1, slice_size, param_weight),
              r1 = LookupFlat(Dimension, ref condRef, rowBase + (m_sizeX * 2 - 1), slice_size, param_weight);

        sample.x /= w0y * r0 + w1y * r1;

        sample.y *= r0 + .5f * sample.y * (r1 - r0);

        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);
        sample.y += LookupFlat(Dimension, ref margRef, posY + slice_offset * m_sizeY, m_sizeY, param_weight);

        return new PLSample(sample, pdf * m_invPatchArea);
    }

    private float EvaluateGeneric(Point2f pos, ReadOnlySpan<Float> param)
    {
        Span<float> param_weight = stackalloc float[2 * Max(Dimension, 1)];
        int slice_offset = ParamWeights(param, param_weight);

        pos.x *= m_invPatchSizeX;
        pos.y *= m_invPatchSizeY;
        int ox = Min((int)pos.x, m_maxPosX);
        int oy = Min((int)pos.y, m_maxPosY);

        Float w1x = pos.x - ox, w1y = pos.y - oy;
        Float w0x = 1 - w1x, w0y = 1 - w1y;

        int size = m_sliceSize;
        int index = ox + oy * m_sizeX + slice_offset * size;
        ref float dataRef = ref MemoryMarshal.GetArrayDataReference(m_data);

        Float v00 = LookupFlat(Dimension, ref dataRef, index, size, param_weight),
              v10 = LookupFlat(Dimension, ref dataRef, index + 1, size, param_weight),
              v01 = LookupFlat(Dimension, ref dataRef, index + m_sizeX, size, param_weight),
              v11 = LookupFlat(Dimension, ref dataRef, index + m_sizeX + 1, size, param_weight);

        return (float)(FMA(w0y, FMA(w0x, v00, w1x * v10), w1y * FMA(w0x, v01, w1x * v11)) * m_invPatchArea);
    }

    public long BytesUsed()
    {
        long sum = 4L * (m_data.Length + m_marginal_cdf.Length + m_conditional_cdf.Length);
        foreach (float[] v in m_param_values)
            sum += v.Length;
        return sum;
    }

    private Float LookupFlat(int dim, ref float dataRef, int i0, int size, ReadOnlySpan<float> param_weight)
    {
        if (dim == 0)
            return Unsafe.Add(ref dataRef, i0);
        if (m_param_size[dim - 1] == 1)
            return LookupFlat(dim - 1, ref dataRef, i0, size, param_weight);

        int i1 = i0 + m_param_strides[dim - 1] * size;

        Float w0 = param_weight[2 * dim - 2], w1 = param_weight[2 * dim - 1],
              v0 = LookupFlat(dim - 1, ref dataRef, i0, size, param_weight),
              v1 = LookupFlat(dim - 1, ref dataRef, i1, size, param_weight);

        return FMA(v0, w0, v1 * w1);
    }
}
