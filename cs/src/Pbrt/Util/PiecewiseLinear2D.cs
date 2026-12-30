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

    /// Number of bilinear patches along each axis
    private readonly Vector2f m_inv_patch_size;
    private readonly Float m_invPatchSizeX, m_invPatchSizeY;
    private readonly Float m_invPatchArea;

    /// Resolution of each parameter (optional)
    private readonly int[] m_param_size;

    /// Stride per parameter in units of sizeof(float)
    private readonly int[] m_param_strides;

    /// Discretization of each parameter domain
    private readonly float[][] m_param_values;

    /// Precomputed flat parameter metadata for dims 0..2 (avoids jagged indirections & bounds checks)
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
        m_inv_patch_size = new Vector2f(m_size - new Vector2i(1, 1));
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
            m_paramStride0 = m_param_strides[0];
            m_dim0Unit = m_param_size[0] == 1;
            m_paramVals0 = m_param_values[0];
            m_stride0Marg = m_paramStride0 * m_sizeY;
            m_stride0Slice = m_paramStride0 * m_sliceSize;
        }
        else
        {
            m_dim0Unit = true;
        }
        if (Dimension >= 2)
        {
            m_paramStride1 = m_param_strides[1];
            m_dim1Unit = m_param_size[1] == 1;
            m_paramVals1 = m_param_values[1];
            m_stride1Marg = m_paramStride1 * m_sizeY;
            m_stride1Slice = m_paramStride1 * m_sliceSize;
        }
        else
        {
            m_dim1Unit = true;
        }
        if (Dimension >= 3)
        {
            m_paramStride2 = m_param_strides[2];
            m_dim2Unit = m_param_size[2] == 1;
            m_paramVals2 = m_param_values[2];
            m_stride2Slice = m_paramStride2 * m_sliceSize;
        }
        else
        {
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
                float total = marginal_cdf[m_size.y - 1];
                if (!(total > 0) || !float.IsFinite(total))
                {
                    conditional_cdf.Slice(0, n_values).Clear();
                    marginal_cdf.Slice(0, m_size.y).Clear();
                    data_out.Slice(0, n_values).Clear();
                }
                else if (total <= BitsToFloat(0x00200000u))
                {
                    // The reciprocal would overflow at or below 2^-128.
                    for (int i = 0; i < n_values; ++i)
                        conditional_cdf[i] /= total;
                    for (int i = 0; i < m_size.y; ++i)
                        marginal_cdf[i] /= total;
                    for (int i = 0; i < n_values; ++i)
                        data_out[i] = data[dataIn + i] / total;
                }
                else
                {
                    float normalization = 1f / total;
                    for (int i = 0; i < n_values; ++i)
                        conditional_cdf[i] *= normalization;
                    for (int i = 0; i < m_size.y; ++i)
                        marginal_cdf[i] *= normalization;
                    for (int i = 0; i < n_values; ++i)
                        data_out[i] = data[dataIn + i] * normalization;
                }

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
    private static int LookupParameter(float[] values, Float x, out float w0, out float w1)
    {
        if (values.Length == 1)
        {
            w0 = 1;
            w1 = 0;
            return 0;
        }
        int size = values.Length - 2, first = 1;
        while (size > 0)
        {
            int half = size >> 1;
            int middle = first + half;
            bool pred = values[middle] <= x;
            first = pred ? middle + 1 : first;
            size = pred ? size - (half + 1) : half;
        }
        // Form the interval width in render precision before rounding the
        // weight to the precision of the file samples.
        int index = first - 1;
        Float lo = values[index], hi = values[index + 1];
        w1 = (float)Clamp((x - lo) / (hi - lo), (Float)0, (Float)1);
        w0 = 1f - w1;
        return index;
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
        int idx0 = LookupParameter(m_paramVals0!, p0, out float w00, out float w01);
        int idx1 = LookupParameter(m_paramVals1!, p1, out float w10, out float w11);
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

    // Invert a linear density. Return both the unit coordinate p and the
    // local coordinate t that Invert and Evaluate recover from it.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool TrySampleCell(Float target, Float a, Float b, Float i, Float n,
                                      out Float t, out Float p)
    {
        Float sum = a + b;
        if (!(sum > 0))
        {
            t = p = 0;
            return false;
        }
        // The relative threshold can underflow for an equal, subnormal pair.
        bool constant = a == b || FMath.Abs(a - b) < 1e-4f * sum;
        Float twice = 2 * target;
        t = constant ? twice / sum : (a - SafeSqrt(a * a - twice * (a - b))) / (a - b);
        t = Clamp(t, a == 0 ? 1 - OneMinusEpsilon : 0,
                  i + 1 == n || b == 0 ? OneMinusEpsilon : 1);

        // Addition or division can round an interior sample onto an empty knot.
        // The first step can still round back to that knot on multiplication.
        p = (i + t) / n;
        for (int step = 0; step < 2; ++step)
        {
            Float q = p * n;
            if (q > i + 1 || (q == i + 1 && t < 1))
                p = NextFloatDown(p);
            else if (q < i || (q == i && t > 0))
                p = NextFloatUp(p);
            else
                break;
        }
        t = p * n - i;
        return true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Float ConditionalTarget(Float sx, Float sy, Float r0, Float r1)
    {
        Float target = sx * ((1f - sy) * r0 + sy * r1);
        // The CDF search reads single-precision knots even in a double build.
        float end = (float)((1f - sy) * (float)r0 + sy * (float)r1);
        return FMath.Min(target, end);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private PLSample SampleColumn(int col, Float sx, Float y, Float c0, Float c1)
    {
        if (!TrySampleCell(sx, c0, c1, col, m_invPatchSizeX, out sx, out Float x))
            return default;
        Float pdf = FMA(1 - sx, c0, sx * c1);
        return new PLSample(new Point2f(x, y), pdf * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample SampleDim0(Point2f sample)
    {
        Float sx = Clamp(sample.x, 1 - OneMinusEpsilon, OneMinusEpsilon);
        Float sy = Clamp(sample.y, 1 - OneMinusEpsilon, OneMinusEpsilon);

        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);
        int sizeY = m_sizeY;
        sy = FMath.Min(sy, Unsafe.Add(ref margRef, sizeY - 1));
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

        if (!TrySampleCell(sy, r0, r1, row, m_invPatchSizeY, out sy, out Float y))
            return default;

        Float sy0 = 1f - sy;
        sx = ConditionalTarget(sx, sy, r0, r1);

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

        return SampleColumn(col, sx, y, c0, c1);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample SampleDim1(Point2f sample, Float param0)
    {
        Float sx = Clamp(sample.x, 1 - OneMinusEpsilon, OneMinusEpsilon);
        Float sy = Clamp(sample.y, 1 - OneMinusEpsilon, OneMinusEpsilon);

        int idx0 = LookupParameter(m_paramVals0!, param0, out float w00, out float w01);

        int sliceOffset = m_paramStride0 * idx0;
        int sizeY = m_sizeY, sizeX = m_sizeX;
        int s0M = m_stride0Marg, s0S = m_stride0Slice;
        int margOff = sliceOffset * sizeY;
        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);

        sy = FMath.Min(sy, (float)LookupDim1Scalar(ref margRef, margOff + sizeY - 1, s0M, w00, w01));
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

        if (!TrySampleCell(sy, r0, r1, row, m_invPatchSizeY, out sy, out Float y))
            return default;

        Float sy0 = 1f - sy;
        sx = ConditionalTarget(sx, sy, r0, r1);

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

        return SampleColumn(col, sx, y, c0, c1);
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
        sy = FMath.Min(sy, (float)LookupDim2Scalar(ref margRef, margOff + sizeY - 1, s0M, s1M,
                                                   w00, w01, w10, w11));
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

        if (!TrySampleCell(sy, r0, r1, row, m_invPatchSizeY, out sy, out Float y))
            return default;

        /* Sample the column next (branchless specialized binary search) */
        Float sy0 = 1f - sy;
        sx = ConditionalTarget(sx, sy, r0, r1);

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

        return SampleColumn(col, sx, y, c0, c1);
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
        Float rowMass = w0y * r0 + w1y * r1;
        if (!(rowMass > 0))
            return default;
        sample.x /= rowMass;

        sample.y *= r0 + .5f * sample.y * (r1 - r0);

        ref float margRef = ref MemoryMarshal.GetArrayDataReference(m_marginal_cdf);
        sample.y += Unsafe.Add(ref margRef, posY);

        return new PLSample(sample, pdf * m_invPatchArea);
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    private PLSample InvertDim1(Point2f sample, Float param0)
    {
        int idx0 = LookupParameter(m_paramVals0!, param0, out float w00, out float w01);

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
        Float rowMass = w0y * r0 + w1y * r1;
        if (!(rowMass > 0))
            return default;
        sample.x /= rowMass;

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
        Float rowMass = w0y * r0 + w1y * r1;
        if (!(rowMass > 0))
            return default;
        sample.x /= rowMass;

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
            return (float)EvaluateSpectrum(pos, param[0], param[1], param[2]);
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
        int idx0 = LookupParameter(m_paramVals0!, param0, out float w00, out float w01);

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
    internal Float EvaluateSpectrum(Point2f pos, Float phi, Float theta, Float wavelength)
    {
        PiecewiseLinear2DParam2 angles = LookupParams2(phi, theta);
        int index = SpectralPatch(pos, angles, out Float x, out Float y);
        return EvaluateWavelength(index, x, y, angles, wavelength);
    }

    // Densities and CDFs use the precision of the file. Keep the interpolated
    // spectrum in Float through both the scalar and the four-wavelength path.
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private int SpectralPatch(Point2f pos, in PiecewiseLinear2DParam2 angles, out Float x, out Float y)
    {
        DCHECK_EQ(Dimension, 3);
        Float px = pos.x * m_invPatchSizeX, py = pos.y * m_invPatchSizeY;
        int ox = Min((int)px, m_maxPosX), oy = Min((int)py, m_maxPosY);
        x = px - ox;
        y = py - oy;
        return ox + oy * m_sizeX + angles.Idx0 * m_stride0Slice + angles.Idx1 * m_stride1Slice;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float EvaluateWavelength(int index, Float x, Float y, in PiecewiseLinear2DParam2 p, Float wavelength)
    {
        int i = LookupParameter(m_paramVals2!, wavelength, out float w20, out float w21);
        index += i * m_stride2Slice;
        ref float data = ref MemoryMarshal.GetArrayDataReference(m_data);
#if !PBRT_FLOAT_AS_DOUBLE
        Vector128<float> patch = Lookup4Dim2(ref data, index, p.W00, p.W01, p.W10, p.W11);
        if (!m_dim2Unit)
        {
            Vector128<float> next = Lookup4Dim2(ref data, index + m_stride2Slice, p.W00, p.W01, p.W10, p.W11);
            patch = SimdFma(patch, Vector128.Create(w20), next * Vector128.Create(w21));
        }
        Float v00 = patch[0], v10 = patch[1], v01 = patch[2], v11 = patch[3];
#else
        Float v00 = LookupDim3Scalar(ref data, index, p.W00, p.W01, p.W10, p.W11, w20, w21);
        Float v10 = LookupDim3Scalar(ref data, index + 1, p.W00, p.W01, p.W10, p.W11, w20, w21);
        Float v01 = LookupDim3Scalar(ref data, index + m_sizeX, p.W00, p.W01, p.W10, p.W11, w20, w21);
        Float v11 = LookupDim3Scalar(ref data, index + m_sizeX + 1, p.W00, p.W01, p.W10, p.W11, w20, w21);
#endif
        return FMA(1 - y, FMA(1 - x, v00, x * v10), y * FMA(1 - x, v01, x * v11)) * m_invPatchArea;
    }

    [SkipLocalsInit]
    [MethodImpl(MethodImplOptions.AggressiveOptimization)]
    internal SampledSpectrum Evaluate4NonNegative(Point2f pos, in PiecewiseLinear2DParam2 angles,
                                                  in SampledSpectrum lambdaVals)
    {
        int index = SpectralPatch(pos, angles, out Float x, out Float y);
        SampledSpectrum result = default;
        for (int i = 0; i < NSpectrumSamples; ++i)
        {
            Float value = EvaluateWavelength(index, x, y, angles, lambdaVals[i]);
            result[i] = value > 0 ? value : 0;
        }
        return result;
    }

    // ---- Generic fallbacks for Dimension >= 3 (Sample/Invert) or Dimension >= 4 (Evaluate) ----

    private int ParamWeights(ReadOnlySpan<Float> param, Span<float> param_weight)
    {
        CHECK_EQ(param.Length, Dimension);
        int slice_offset = 0;
        for (int dim = 0; dim < Dimension; ++dim)
        {
            int param_index = LookupParameter(m_param_values[dim], param[dim],
                                              out param_weight[2 * dim], out param_weight[2 * dim + 1]);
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
        sample.y = FMath.Min(sample.y, (float)LookupFlat(Dimension, ref margRef, offset + m_sizeY - 1,
                                                         m_sizeY, param_weight));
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

        if (!TrySampleCell(sample.y, r0, r1, row, m_invPatchSizeY, out sample.y, out Float y))
            return default;

        sample.x = ConditionalTarget(sample.x, sample.y, r0, r1);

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

        return SampleColumn(col, sample.x, y, c0, c1);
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

        Float rowMass = w0y * r0 + w1y * r1;
        if (!(rowMass > 0))
            return default;
        sample.x /= rowMass;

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
