// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/bssrdf.h and bssrdf.cpp

using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;

namespace Pbrt;

// BSSRDFSample Definition
public struct BSSRDFSample
{
    public SampledSpectrum Sp, pdf;
    public BSDF Sw;
    public Vector3f wo;

    public BSSRDFSample(in SampledSpectrum Sp, in SampledSpectrum pdf, in BSDF Sw, Vector3f wo)
    {
        this.Sp = Sp;
        this.pdf = pdf;
        this.Sw = Sw;
        this.wo = wo;
    }
}

// SubsurfaceInteraction Definition
public struct SubsurfaceInteraction
{
    // SubsurfaceInteraction Public Members
    public Point3fi pi;
    public Normal3f n, ns;
    public Vector3f dpdu, dpdv, dpdus, dpdvs;

    // SubsurfaceInteraction Public Methods
    public SubsurfaceInteraction(in SurfaceInteraction si)
    {
        pi = si.pi;
        n = si.n;
        dpdu = si.dpdu;
        dpdv = si.dpdv;
        ns = si.shading.n;
        dpdus = si.shading.dpdu;
        dpdvs = si.shading.dpdv;
    }

    public static explicit operator SurfaceInteraction(in SubsurfaceInteraction ssi)
    {
        SurfaceInteraction si = new()
        {
            pi = ssi.pi,
            n = ssi.n,
            dpdu = ssi.dpdu,
            dpdv = ssi.dpdv,
        };
        si.shading.n = ssi.ns;
        si.shading.dpdu = ssi.dpdus;
        si.shading.dpdv = ssi.dpdvs;
        return si;
    }

    public readonly Point3f p() => new(pi);
}

// BSSRDFTable Definition
public sealed class BSSRDFTable
{
    internal const int GuideSize = 256;
    internal const int RMaxSubdiv = 4;

    internal struct SplineIntervalData
    {
        public Float x0, x1;
        public Float invWidth;
        public Float scale0;
        public Float scale1;
    }

    internal struct CubicSegment
    {
        public Float x0, width, invWidth;
        public Float f0, c1, c2, c3;
    }

    // BSSRDFTable Public Members
    public readonly Float[] rhoSamples, radiusSamples;
    public readonly Float[] profile;
    public readonly Float[] rhoEff;
    public readonly Float[] profileCDF;

    // Precomputed acceleration tables (populated by ComputeBeamDiffusionBSSRDF)
    internal bool accelBuilt;
    internal uint rhoMinKey, radiusMinKey;
    internal readonly byte[] rhoGuideLo = new byte[GuideSize];
    internal readonly byte[] rhoGuideHi = new byte[GuideSize];
    internal readonly byte[] radiusGuideLo = new byte[GuideSize];
    internal readonly byte[] radiusGuideHi = new byte[GuideSize];
    internal readonly byte[] rhoEffGuideLo = new byte[GuideSize];
    internal readonly byte[] rhoEffGuideHi = new byte[GuideSize];
    internal readonly Float[] rhoEffInvLUT = new Float[GuideSize + 1];
    internal SplineIntervalData[] rhoSpline = [];
    internal SplineIntervalData[] radiusSpline = [];
    internal Float[] rMaxTable = [];
    internal CubicSegment[] rhoEffCubics = [];

    // BSSRDFTable Method Definitions
    public BSSRDFTable(int nRhoSamples, int nRadiusSamples)
    {
        rhoSamples = new Float[nRhoSamples];
        radiusSamples = new Float[nRadiusSamples];
        profile = new Float[nRadiusSamples * nRhoSamples];
        rhoEff = new Float[nRhoSamples];
        profileCDF = new Float[nRadiusSamples * nRhoSamples];
    }

    private static string Vec(Float[] v) => v.Length == 0 ? "[  ]" : $"[ {string.Join(", ", v.Select(FloatToString))} ]";

    public override string ToString() =>
        $"[ BSSRDFTable rhoSamples: {Vec(rhoSamples)} radiusSamples: {Vec(radiusSamples)} profile: {Vec(profile)} " +
        $"rhoEff: {Vec(rhoEff)} profileCDF: {Vec(profileCDF)} ]";

    // BSSRDFTable Public Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public Float EvalProfile(int rhoIndex, int radiusIndex)
    {
        DCHECK(rhoIndex >= 0 && rhoIndex < rhoSamples.Length);
        DCHECK(radiusIndex >= 0 && radiusIndex < radiusSamples.Length);
        return profile[rhoIndex * radiusSamples.Length + radiusIndex];
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static int FindIntervalRange(Float[] arr, int lo, int hi, Float x)
    {
        int size = hi - lo + 1;
        int first = lo;
        while (size > 1)
        {
            int half = size >> 1;
            int mid = first + half;
            if (arr[mid] <= x)
            {
                first = mid;
                size -= half;
            }
            else
                size = half;
        }
        return Clamp(first, 0, arr.Length - 2);
    }

    internal void BuildAccelTables()
    {
        int nRho = rhoSamples.Length;
        int nRadius = radiusSamples.Length;
        if (nRho < 2 || nRadius < 2 || nRho > 256 || nRadius > 256)
        {
            accelBuilt = false;
            return;
        }

        // 1. Precompute spline interval divisors
        static SplineIntervalData[] BuildSplineData(Float[] nodes)
        {
            int n = nodes.Length;
            SplineIntervalData[] result = new SplineIntervalData[n - 1];
            for (int idx = 0; idx < n - 1; ++idx)
            {
                Float x0 = nodes[idx], x1 = nodes[idx + 1];
                Float w = x1 - x0;
                result[idx] = new SplineIntervalData
                {
                    x0 = x0,
                    x1 = x1,
                    invWidth = (Float)1 / w,
                    scale0 = (idx > 0) ? (w / (x1 - nodes[idx - 1])) : (Float)1,
                    scale1 = (idx + 2 < n) ? (w / (nodes[idx + 2] - x0)) : (Float)1,
                };
            }
            return result;
        }
        rhoSpline = BuildSplineData(rhoSamples);
        radiusSpline = BuildSplineData(radiusSamples);

        // 2. Build bit-exact log-bucket guide LUT for radiusSamples (for x >= radiusSamples[1])
        uint rMinKey = FloatToBits((float)radiusSamples[1]) >> 20;
        uint rMaxKey = FloatToBits((float)radiusSamples[^1]) >> 20;
        radiusMinKey = rMinKey;
        for (int b = 0; b < GuideSize; ++b)
        {
            uint key = rMinKey + (uint)b;
            Float xLo = (b == 0) ? radiusSamples[1] : (Float)NextFloatDown(BitsToFloat(key << 20));
            Float xHi = (b == GuideSize - 1 || key >= rMaxKey)
                ? radiusSamples[^1]
                : (Float)NextFloatUp(BitsToFloat(((key + 1) << 20) - 1));
            int lo = FindIntervalRange(radiusSamples, 0, nRadius - 2, xLo);
            int hi = FindIntervalRange(radiusSamples, 0, nRadius - 2, xHi);
            radiusGuideLo[b] = (byte)lo;
            radiusGuideHi[b] = (byte)hi;
        }

        // 3. Build bit-exact log-bucket guide LUT for rhoSamples using y = 1 - rho + 1e-4
        uint minYKey = FloatToBits(1e-4f) >> 19;
        rhoMinKey = minYKey;
        for (int b = 0; b < GuideSize; ++b)
        {
            uint key = minYKey + (uint)b;
            float yLo = BitsToFloat(key << 19);
            float yHi = BitsToFloat(((key + 1) << 19) - 1);
            Float xLo = (b == GuideSize - 1) ? rhoSamples[0] : (Float)(1f + 1e-4f - yHi) - (Float)2e-5f;
            Float xHi = (b == 0) ? rhoSamples[^1] : (Float)(1f + 1e-4f - yLo) + (Float)2e-5f;
            int lo = FindIntervalRange(rhoSamples, 0, nRho - 2, xLo);
            int hi = FindIntervalRange(rhoSamples, 0, nRho - 2, xHi);
            rhoGuideLo[b] = (byte)Math.Max(0, lo - 1);
            rhoGuideHi[b] = (byte)Math.Min(nRho - 2, hi + 1);
        }

        // 4. Precompute 4x-subdivided rMaxTable(rho) = SampleCatmullRom2D(..., rho, 0.999f)
        int nRMax = (nRho - 1) * RMaxSubdiv + 1;
        rMaxTable = new Float[nRMax];
        for (int k = 0; k < nRMax; ++k)
        {
            int seg = Math.Min(k / RMaxSubdiv, nRho - 2);
            Float t = (Float)(k - seg * RMaxSubdiv) / (Float)RMaxSubdiv;
            Float rhoVal = Lerp(t, rhoSamples[seg], rhoSamples[seg + 1]);
            if (k == 0 && profileCDF[nRadius - 1] == 0)
                rhoVal = rhoSamples[0] + (Float)1e-6 * (rhoSamples[1] - rhoSamples[0]);
            rMaxTable[k] = SampleCatmullRom2D(rhoSamples, radiusSamples, profile, profileCDF, rhoVal, 0.999f);
        }

        // 5. Precompute InvertCatmullRom(rhoSamples, rhoEff, u) cubic segments & 256-entry seed LUT
        rhoEffCubics = new CubicSegment[nRho - 1];
        for (int i = 0; i < nRho - 1; ++i)
        {
            Float x0 = rhoSamples[i], x1 = rhoSamples[i + 1];
            Float f0 = rhoEff[i], f1 = rhoEff[i + 1];
            Float width = x1 - x0;
            Float d0 = (i > 0) ? width * (f1 - rhoEff[i - 1]) / (x1 - rhoSamples[i - 1]) : (f1 - f0);
            Float d1 = (i + 2 < nRho) ? width * (rhoEff[i + 2] - f0) / (rhoSamples[i + 2] - x0) : (f1 - f0);
            rhoEffCubics[i] = new CubicSegment
            {
                x0 = x0,
                width = width,
                invWidth = (Float)1 / width,
                f0 = f0,
                c1 = d0,
                c2 = 3 * (f1 - f0) - 2 * d0 - d1,
                c3 = 2 * (f0 - f1) + d0 + d1,
            };
        }

        for (int b = 0; b <= GuideSize; ++b)
        {
            Float u = (Float)b / (Float)GuideSize;
            rhoEffInvLUT[b] = InvertCatmullRom(rhoSamples, rhoEff, u);
        }
        for (int b = 0; b < GuideSize; ++b)
        {
            Float uLo = (Float)b / (Float)GuideSize;
            Float uHi = (Float)(b + 1) / (Float)GuideSize;
            int lo = FindIntervalRange(rhoEff, 0, nRho - 2, uLo);
            int hi = FindIntervalRange(rhoEff, 0, nRho - 2, uHi);
            rhoEffGuideLo[b] = (byte)lo;
            rhoEffGuideHi[b] = (byte)hi;
        }

        accelBuilt = true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal int FindRhoInterval(Float x)
    {
        if (accelBuilt)
        {
            float y = 1f - (float)x + 1e-4f;
            uint key = FloatToBits(y) >> 19;
            int b = Clamp((int)key - (int)rhoMinKey, 0, GuideSize - 1);
            int lo = rhoGuideLo[b], hi = rhoGuideHi[b];
            if (lo == hi)
                return lo;
            return FindIntervalRange(rhoSamples, lo, hi, x);
        }
        return FindIntervalRange(rhoSamples, 0, rhoSamples.Length - 2, x);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal int FindRadiusInterval(Float x)
    {
        if (accelBuilt)
        {
            if (x < radiusSamples[1])
                return 0;
            uint key = FloatToBits((float)x) >> 20;
            int b = Clamp((int)key - (int)radiusMinKey, 0, GuideSize - 1);
            int lo = radiusGuideLo[b], hi = radiusGuideHi[b];
            if (lo == hi)
                return lo;
            if (hi == lo + 1)
                return (radiusSamples[hi] <= x) ? hi : lo;
            return FindIntervalRange(radiusSamples, lo, hi, x);
        }
        return FindIntervalRange(radiusSamples, 0, radiusSamples.Length - 2, x);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static bool CatmullRomWeightsFromIdx(Float[] nodes, SplineIntervalData[]? splineData,
                                                 int idx, Float x, out int offset, Span<Float> weights)
    {
        offset = idx - 1;
        if (splineData != null && splineData.Length > 0)
        {
            ref readonly SplineIntervalData sd = ref splineData[idx];
            Float t = (x - sd.x0) * sd.invWidth;
            Float t2 = t * t, t3 = t2 * t;
            weights[1] = 2 * t3 - 3 * t2 + 1;
            weights[2] = -2 * t3 + 3 * t2;
            if (idx > 0)
            {
                Float w0 = (t3 - 2 * t2 + t) * sd.scale0;
                weights[0] = -w0;
                weights[2] += w0;
            }
            else
            {
                Float w0 = t3 - 2 * t2 + t;
                weights[0] = 0;
                weights[1] -= w0;
                weights[2] += w0;
            }
            if (idx + 2 < nodes.Length)
            {
                Float w3 = (t3 - t2) * sd.scale1;
                weights[1] -= w3;
                weights[3] = w3;
            }
            else
            {
                Float w3 = t3 - t2;
                weights[1] -= w3;
                weights[2] += w3;
                weights[3] = 0;
            }
            return true;
        }

        Float x0 = nodes[idx], x1 = nodes[idx + 1];
        Float tf = (x - x0) / (x1 - x0), tf2 = tf * tf, tf3 = tf2 * tf;
        weights[1] = 2 * tf3 - 3 * tf2 + 1;
        weights[2] = -2 * tf3 + 3 * tf2;
        if (idx > 0)
        {
            Float w0 = (tf3 - 2 * tf2 + tf) * (x1 - x0) / (x1 - nodes[idx - 1]);
            weights[0] = -w0;
            weights[2] += w0;
        }
        else
        {
            Float w0 = tf3 - 2 * tf2 + tf;
            weights[0] = 0;
            weights[1] -= w0;
            weights[2] += w0;
        }
        if (idx + 2 < nodes.Length)
        {
            Float w3 = (tf3 - tf2) * (x1 - x0) / (nodes[idx + 2] - x0);
            weights[1] -= w3;
            weights[3] = w3;
        }
        else
        {
            Float w3 = tf3 - tf2;
            weights[1] -= w3;
            weights[2] += w3;
            weights[3] = 0;
        }
        return true;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal bool CatmullRomWeightsRho(Float x, out int offset, Span<Float> weights)
    {
        if (!(x >= rhoSamples[0] && x <= rhoSamples[^1]))
        {
            offset = 0;
            return false;
        }
        int idx = FindRhoInterval(x);
        return CatmullRomWeightsFromIdx(rhoSamples, accelBuilt ? rhoSpline : null, idx, x, out offset, weights);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal bool CatmullRomWeightsRadius(Float x, out int offset, Span<Float> weights)
    {
        if (!(x >= radiusSamples[0] && x <= radiusSamples[^1]))
        {
            offset = 0;
            return false;
        }
        int idx = FindRadiusInterval(x);
        return CatmullRomWeightsFromIdx(radiusSamples, accelBuilt ? radiusSpline : null, idx, x, out offset, weights);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal Float EvalTensorProfile(int rhoOffset, in Array4<Float> rhoWeights,
                                     int radiusOffset, ReadOnlySpan<Float> radiusWeights)
    {
        int nRadius = radiusSamples.Length;
        if (radiusOffset >= 0 && radiusOffset + 3 < nRadius)
        {
            ref Float profBase = ref MemoryMarshal.GetArrayDataReference(profile);
#if PBRT_FLOAT_AS_DOUBLE
            Vector256<double> acc = Vector256<double>.Zero;
            for (int j = 0; j < 4; ++j)
            {
                double rw = rhoWeights[j];
                if (rw != 0)
                {
                    Vector256<double> row = Vector256.LoadUnsafe(ref Unsafe.Add(ref profBase, (rhoOffset + j) * nRadius + radiusOffset));
                    acc += Vector256.Create(rw) * row;
                }
            }
            Vector256<double> prod = acc * Vector256.Create(radiusWeights[0], radiusWeights[1], radiusWeights[2], radiusWeights[3]);
            return Vector256.Sum(prod);
#else
            Vector128<float> acc = Vector128<float>.Zero;
            for (int j = 0; j < 4; ++j)
            {
                float rw = rhoWeights[j];
                if (rw != 0)
                {
                    Vector128<float> row = Vector128.LoadUnsafe(ref Unsafe.Add(ref profBase, (rhoOffset + j) * nRadius + radiusOffset));
                    acc += Vector128.Create(rw) * row;
                }
            }
            Vector128<float> prod = acc * Vector128.Create(radiusWeights[0], radiusWeights[1], radiusWeights[2], radiusWeights[3]);
            return Vector128.Sum(prod);
#endif
        }

        Float sr = 0;
        for (int j = 0; j < 4; ++j)
        {
            Float rw = rhoWeights[j];
            if (rw != 0)
            {
                int rowBase = (rhoOffset + j) * nRadius;
                for (int k = 0; k < 4; ++k)
                    if (radiusWeights[k] != 0)
                        sr += profile[rowBase + radiusOffset + k] * rw * radiusWeights[k];
            }
        }
        return sr;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal Float EvalRMax(Float rho)
    {
        if (!(rho >= rhoSamples[0] && rho <= rhoSamples[^1]))
            return 0;
        int nRho = rhoSamples.Length;
        int idx = FindRhoInterval(rho);
        ref readonly SplineIntervalData sd = ref rhoSpline[idx];
        Float t = Clamp((rho - sd.x0) * sd.invWidth, (Float)0, (Float)1);
        Float u = ((Float)idx + t) * (Float)RMaxSubdiv;
        int maxK = (nRho - 1) * RMaxSubdiv - 1;
        int k = Math.Min((int)u, maxK);
        Float frac = u - k;
        return Lerp(frac, rMaxTable[k], rMaxTable[k + 1]);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal Float InvertRhoEffFast(Float u)
    {
        if (!(u > rhoEff[0]))
            return rhoSamples[0];
        if (!(u < rhoEff[^1]))
            return rhoSamples[^1];
        if (!accelBuilt)
            return InvertCatmullRom(rhoSamples, rhoEff, u);

        Float scaled = u * GuideSize;
        int b = Clamp((int)scaled, 0, GuideSize - 1);
        Float frac = scaled - b;
        Float rhoGuess = Lerp(frac, rhoEffInvLUT[b], rhoEffInvLUT[b + 1]);

        int lo = rhoEffGuideLo[b], hi = rhoEffGuideHi[b];
        int i = (lo == hi) ? lo : FindIntervalRange(rhoEff, lo, hi, u);

        ref readonly CubicSegment seg = ref rhoEffCubics[i];
        Float t = Clamp((rhoGuess - seg.x0) * seg.invWidth, (Float)0, (Float)1);
        Float fVal = ((seg.c3 * t + seg.c2) * t + seg.c1) * t + seg.f0 - u;
        for (int iter = 0; iter < 4 && FMath.Abs(fVal) >= 1e-7f; ++iter)
        {
            Float df = (3 * seg.c3 * t + 2 * seg.c2) * t + seg.c1;
            if (df == 0)
                break;
            Float dt = fVal / df;
            t = Clamp(t - dt, (Float)0, (Float)1);
            fVal = ((seg.c3 * t + seg.c2) * t + seg.c1) * t + seg.f0 - u;
            if (FMath.Abs(dt) < 1e-6f && FMath.Abs(fVal) < 1e-6f)
                break;
        }
        if (FMath.Abs(fVal) < 1e-6f)
            return seg.x0 + t * seg.width;
        return InvertCatmullRom(rhoSamples, rhoEff, u);
    }
}

// BSSRDFProbeSegment Definition
public struct BSSRDFProbeSegment
{
    public Point3f p0, p1;

    // BSSRDFProbeSegment Public Methods
    public BSSRDFProbeSegment(Point3f p0, Point3f p1)
    {
        this.p0 = p0;
        this.p1 = p1;
    }
}

// Zero-allocation stack-only TabulatedBSSRDF value core.
internal readonly struct TabulatedBSSRDFCore
{
    private readonly Point3f po;
    private readonly Vector3f wo;
    private readonly Normal3f ns;
    private readonly Float eta;
    private readonly SampledSpectrum sigma_t, rho;
    private readonly BSSRDFTable? table;

    public bool IsValid => table != null;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public TabulatedBSSRDFCore(Point3f po, Normal3f ns, Vector3f wo, Float eta,
                               in SampledSpectrum sigma_a, in SampledSpectrum sigma_s, BSSRDFTable table)
    {
        this.po = po;
        this.wo = wo;
        this.eta = eta;
        this.ns = ns;
        this.table = table;
        sigma_t = sigma_a + sigma_s;
        rho = SafeDiv(sigma_s, sigma_t);
    }

    private struct RhoCache
    {
        public Array4<int> offset;
        public Array4<Float> w0, w1, w2, w3;
        public Array4<Float> rhoEff;
        public int validMask;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private RhoCache ComputeRhoCache(bool computeRhoEff)
    {
        RhoCache rc = default;
        BSSRDFTable tbl = table!;
        Span<Float> w = stackalloc Float[4];
        for (int i = 0; i < NSpectrumSamples; ++i)
        {
            if (tbl.CatmullRomWeightsRho(rho[i], out int off, w))
            {
                rc.validMask |= 1 << i;
                rc.offset[i] = off;
                switch (i)
                {
                    case 0: rc.w0[0] = w[0]; rc.w0[1] = w[1]; rc.w0[2] = w[2]; rc.w0[3] = w[3]; break;
                    case 1: rc.w1[0] = w[0]; rc.w1[1] = w[1]; rc.w1[2] = w[2]; rc.w1[3] = w[3]; break;
                    case 2: rc.w2[0] = w[0]; rc.w2[1] = w[1]; rc.w2[2] = w[2]; rc.w2[3] = w[3]; break;
                    case 3: rc.w3[0] = w[0]; rc.w3[1] = w[1]; rc.w3[2] = w[2]; rc.w3[3] = w[3]; break;
                }
                if (computeRhoEff)
                {
                    Float re = 0;
                    for (int j = 0; j < 4; ++j)
                        if (w[j] != 0)
                            re += tbl.rhoEff[off + j] * w[j];
                    rc.rhoEff[i] = re;
                }
            }
        }
        return rc;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static ref readonly Array4<Float> GetRhoWeightsRef(in RhoCache rc, int i)
    {
        switch (i)
        {
            case 0: return ref rc.w0;
            case 1: return ref rc.w1;
            case 2: return ref rc.w2;
            default: return ref rc.w3;
        }
    }

    public SampledSpectrum Sp(Point3f pi) => Sr(Distance(po, pi));

    public SampledSpectrum Sr(Float r)
    {
        RhoCache rc = ComputeRhoCache(false);
        return Sr(r, in rc);
    }

    private SampledSpectrum Sr(Float r, in RhoCache rc)
    {
        SampledSpectrum srSpec = new(0f);
        BSSRDFTable tbl = table!;
        Span<Float> radiusWeights = stackalloc Float[4];
        for (int i = 0; i < NSpectrumSamples; ++i)
        {
            if ((rc.validMask & (1 << i)) == 0)
                continue;
            Float rOptical = r * sigma_t[i];
            if (!tbl.CatmullRomWeightsRadius(rOptical, out int radiusOffset, radiusWeights))
                continue;

            ref readonly Array4<Float> rw = ref GetRhoWeightsRef(in rc, i);
            Float sr = tbl.EvalTensorProfile(rc.offset[i], in rw, radiusOffset, radiusWeights);
            if (rOptical != 0)
                sr /= 2 * Pi * rOptical;
            srSpec[i] = sr;
        }
        srSpec *= sigma_t * sigma_t;
        return ClampZero(srSpec);
    }

    public Float? SampleSr(Float u)
    {
        if (sigma_t[0] == 0)
            return null;
        BSSRDFTable tbl = table!;
        return SampleCatmullRom2D(tbl.rhoSamples, tbl.radiusSamples, tbl.profile, tbl.profileCDF, rho[0], u) /
               sigma_t[0];
    }

    public SampledSpectrum PDF_Sr(Float r)
    {
        RhoCache rc = ComputeRhoCache(true);
        return PDF_Sr(r, in rc);
    }

    private SampledSpectrum PDF_Sr(Float r, in RhoCache rc)
    {
        SampledSpectrum pdf = new(0f);
        BSSRDFTable tbl = table!;
        Span<Float> radiusWeights = stackalloc Float[4];
        for (int i = 0; i < NSpectrumSamples; ++i)
        {
            if ((rc.validMask & (1 << i)) == 0)
                continue;
            Float rOptical = r * sigma_t[i];
            if (!tbl.CatmullRomWeightsRadius(rOptical, out int radiusOffset, radiusWeights))
                continue;

            ref readonly Array4<Float> rw = ref GetRhoWeightsRef(in rc, i);
            Float sr = tbl.EvalTensorProfile(rc.offset[i], in rw, radiusOffset, radiusWeights);
            if (rOptical != 0)
                sr /= 2 * Pi * rOptical;
            pdf[i] = sr * Sqr(sigma_t[i]) / rc.rhoEff[i];
        }
        return ClampZero(pdf);
    }

    public BSSRDFProbeSegment? SampleSp(Float u1, Point2f u2)
    {
        Frame f;
        if (u1 < 0.25f)
            f = Frame.FromX(ns);
        else if (u1 < 0.5f)
            f = Frame.FromY(ns);
        else
            f = Frame.FromZ(ns);

        Float? or = SampleSr(u2[0]);
        if (or is not { } r)
            return null;
        Float phi = 2 * Pi * u2[1];

        Float? or_max = null;
        if (sigma_t[0] != 0)
        {
            if (table!.accelBuilt)
                or_max = table.EvalRMax(rho[0]) / sigma_t[0];
            else
                or_max = SampleSr(0.999f);
        }
        if (or_max is not { } r_max || r >= r_max)
            return null;
        Float l = 2 * FMath.Sqrt(Sqr(r_max) - Sqr(r));

        (Float sinPhi, Float cosPhi) = BxdfMath.SinCos(phi);
        Point3f pStart = po + r * (f.x * cosPhi + f.y * sinPhi) - l * f.z / 2;
        Point3f pTarget = pStart + l * f.z;
        return new BSSRDFProbeSegment(pStart, pTarget);
    }

    public SampledSpectrum PDF_Sp(Point3f pi, Normal3f ni)
    {
        RhoCache rc = ComputeRhoCache(true);
        return PDF_Sp(pi, ni, in rc);
    }

    private SampledSpectrum PDF_Sp(Point3f pi, Normal3f ni, in RhoCache rc)
    {
        Vector3f d = pi - po;
        Frame f = Frame.FromZ(ns);
        Vector3f dLocal = f.ToLocal(d);
        Normal3f nLocal = f.ToLocal(ni);

        Float rProj0 = FMath.Sqrt(Sqr(dLocal.y) + Sqr(dLocal.z));
        Float rProj1 = FMath.Sqrt(Sqr(dLocal.z) + Sqr(dLocal.x));
        Float rProj2 = FMath.Sqrt(Sqr(dLocal.x) + Sqr(dLocal.y));

        SampledSpectrum pdf = PDF_Sr(rProj0, in rc) * (FMath.Abs(nLocal.x) * 0.25f) +
                              PDF_Sr(rProj1, in rc) * (FMath.Abs(nLocal.y) * 0.25f) +
                              PDF_Sr(rProj2, in rc) * (FMath.Abs(nLocal.z) * 0.5f);
        return pdf;
    }

    // Zero-allocation probe intersection conversion: uses stack-only NormalizedFresnel InlineBxDF
    // and computes RhoCache ONCE across Sr and all 3 axis projections of PDF_Sp.
    public BSSRDFSample ProbeIntersectionToSample(in SubsurfaceInteraction si)
    {
        Vector3f woOut = new(si.ns);
        BSDF bsdf = new(si.ns, si.dpdus, InlineBxDF.CreateNormalizedFresnel(eta));
        RhoCache rc = ComputeRhoCache(true);
        Point3f pi = si.p();
        return new BSSRDFSample(Sr(Distance(po, pi), in rc), PDF_Sp(pi, si.n, in rc), bsdf, woOut);
    }

    public override string ToString() =>
        $"[ TabulatedBSSRDF po: {po} eta: {FloatToString(eta)} ns: {ns} sigma_t: {sigma_t} rho: {rho} table: {table} ]";
}

// TabulatedBSSRDF Definition
public sealed class TabulatedBSSRDF : BSSRDF
{
    internal readonly TabulatedBSSRDFCore core;

    // TabulatedBSSRDF Public Methods
    public TabulatedBSSRDF(Point3f po, Normal3f ns, Vector3f wo, Float eta, in SampledSpectrum sigma_a,
                           in SampledSpectrum sigma_s, BSSRDFTable table) =>
        core = new TabulatedBSSRDFCore(po, ns, wo, eta, in sigma_a, in sigma_s, table);

    public SampledSpectrum Sp(Point3f pi) => core.Sp(pi);

    public SampledSpectrum Sr(Float r) => core.Sr(r);

    public Float? SampleSr(Float u) => core.SampleSr(u);

    public SampledSpectrum PDF_Sr(Float r) => core.PDF_Sr(r);

    public override BSSRDFProbeSegment? SampleSp(Float u1, Point2f u2) => core.SampleSp(u1, u2);

    public SampledSpectrum PDF_Sp(Point3f pi, Normal3f ni) => core.PDF_Sp(pi, ni);

    public override BSSRDFSample ProbeIntersectionToSample(in SubsurfaceInteraction si) =>
        core.ProbeIntersectionToSample(in si);

    public override string ToString() => core.ToString();
}

public static partial class Util
{
    // BSSRDF Function Definitions
    public static Float BeamDiffusionMS(Float sigma_s, Float sigma_a, Float g, Float eta, Float r)
    {
        const int nSamples = 100;
        Float Ed = 0;
        // Precompute information for dipole integrand
        // Compute reduced scattering coefficients $\sigmaps, \sigmapt$ and albedo $\rhop$
        Float sigmap_s = sigma_s * (1 - g);
        Float sigmap_t = sigma_a + sigmap_s;
        Float rhop = sigmap_s / sigmap_t;

        // Compute non-classical diffusion coefficient $D_\roman{G}$ using Equation
        // $(\ref{eq:diffusion-coefficient-grosjean})$
        Float D_g = (2 * sigma_a + sigmap_s) / (3 * sigmap_t * sigmap_t);

        // Compute effective transport coefficient $\sigmatr$ based on $D_\roman{G}$
        Float sigma_tr = SafeSqrt(sigma_a / D_g);

        // Determine linear extrapolation distance $\depthextrapolation$ using Equation
        // $(\ref{eq:dipole-boundary-condition})$
        Float fm1 = FresnelMoment1(eta), fm2 = FresnelMoment2(eta);
        Float ze = -2 * D_g * (1 + 3 * fm2) / (1 - 2 * fm1);

        // Determine exitance scale factors using Equations $(\ref{eq:kp-exitance-phi})$ and
        // $(\ref{eq:kp-exitance-e})$
        Float cPhi = 0.25f * (1 - 2 * fm1), cE = 0.5f * (1 - 3 * fm2);

        for (int i = 0; i < nSamples; ++i)
        {
            // Sample real point source depth $\depthreal$
            Float zr = SampleExponential((i + 0.5f) / nSamples, sigmap_t);

            // Evaluate dipole integrand $E_{\roman{d}}$ at $\depthreal$ and add to _Ed_
            Float zv = -zr + 2 * ze;
            Float dr = FMath.Sqrt(Sqr(r) + Sqr(zr)), dv = FMath.Sqrt(Sqr(r) + Sqr(zv));
            // Compute dipole fluence rate $\dipole(r)$ using Equation
            // $(\ref{eq:diffusion-dipole})$
            Float phiD = Inv4Pi / D_g * (FastExp((float)(-sigma_tr * dr)) / dr - FastExp((float)(-sigma_tr * dv)) / dv);

            // Compute dipole vector irradiance $-\N{}\cdot\dipoleE(r)$ using Equation
            // $(\ref{eq:diffusion-dipole-vector-irradiance-normal})$
            Float EDn = Inv4Pi * (zr * (1 + sigma_tr * dr) * FastExp((float)(-sigma_tr * dr)) / (Pow(dr, 3)) -
                                  zv * (1 + sigma_tr * dv) * FastExp((float)(-sigma_tr * dv)) / (Pow(dv, 3)));

            // Add contribution from dipole for depth $\depthreal$ to _Ed_
            Float E = phiD * cPhi + EDn * cE;
            Float kappa = 1 - FastExp((float)(-2 * sigmap_t * (dr + zr)));
            Ed += kappa * rhop * rhop * E;
        }
        return Ed / nSamples;
    }

    public static Float BeamDiffusionSS(Float sigma_s, Float sigma_a, Float g, Float eta, Float r)
    {
        // Compute material parameters and minimum $t$ below the critical angle
        Float sigma_t = sigma_a + sigma_s, rho = sigma_s / sigma_t;
        Float tCrit = r * SafeSqrt(Sqr(eta) - 1);

        Float Ess = 0;
        const int nSamples = 100;
        for (int i = 0; i < nSamples; ++i)
        {
            // Evaluate single-scattering integrand and add to _Ess_
            Float ti = tCrit + SampleExponential((i + 0.5f) / nSamples, sigma_t);
            // Determine length $d$ of connecting segment and $\cos\theta_\roman{o}$
            Float d = FMath.Sqrt(Sqr(r) + Sqr(ti));
            Float cosTheta_o = ti / d;

            // Add contribution of single scattering at depth $t$
            Ess += rho * FastExp((float)(-sigma_t * (d + tCrit))) / Sqr(d) * HenyeyGreenstein(cosTheta_o, g) *
                   (1 - FrDielectric(-cosTheta_o, eta)) * FMath.Abs(cosTheta_o);
        }
        return Ess / nSamples;
    }

    public static void ComputeBeamDiffusionBSSRDF(Float g, Float eta, BSSRDFTable t)
    {
        // Choose radius values of the diffusion profile discretization
        t.radiusSamples[0] = 0;
        t.radiusSamples[1] = 2.5e-3f;
        for (int i = 2; i < t.radiusSamples.Length; ++i)
            t.radiusSamples[i] = t.radiusSamples[i - 1] * 1.2f;

        // Choose albedo values of the diffusion profile discretization
        for (int i = 0; i < t.rhoSamples.Length; ++i)
            t.rhoSamples[i] = (1 - FastExp((float)(-8 * i / (Float)(t.rhoSamples.Length - 1)))) / (1 - FastExp(-8));

        ParallelFor(0, t.rhoSamples.Length, (long li) =>
        {
            int i = (int)li;
            // Compute the diffusion profile for the _i_th albedo sample
            // Compute scattering profile for chosen albedo $\rho$
            int nSamples = t.radiusSamples.Length;
            for (int j = 0; j < nSamples; ++j)
            {
                Float rho = t.rhoSamples[i], r = t.radiusSamples[j];
                t.profile[i * nSamples + j] = 2 * Pi * r * (BeamDiffusionSS(rho, 1 - rho, g, eta, r) +
                                                            BeamDiffusionMS(rho, 1 - rho, g, eta, r));
            }

            // Compute effective albedo $\rho_{\roman{eff}}$ and CDF for importance sampling
            t.rhoEff[i] = IntegrateCatmullRom(t.radiusSamples, t.profile.AsSpan(i * nSamples, nSamples),
                                              t.profileCDF.AsSpan(i * nSamples, nSamples));
        });

        t.BuildAccelTables();
    }

    // BSSRDF Inline Functions
    public static void SubsurfaceFromDiffuse(BSSRDFTable t, in SampledSpectrum rhoEff, in SampledSpectrum mfp,
                                             out SampledSpectrum sigma_a, out SampledSpectrum sigma_s)
    {
        sigma_a = default;
        sigma_s = default;
        for (int c = 0; c < NSpectrumSamples; ++c)
        {
            Float rho = t.InvertRhoEffFast(rhoEff[c]);
            sigma_s[c] = rho / mfp[c];
            sigma_a[c] = (1 - rho) / mfp[c];
        }
    }
}
