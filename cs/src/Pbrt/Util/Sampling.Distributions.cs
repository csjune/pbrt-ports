// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of the sampling distribution classes in src/pbrt/util/sampling.h
// and sampling.cpp: VarianceEstimator, WeightedReservoirSampler,
// PiecewiseConstant1D/2D, AliasTable, SummedAreaTable and
// WindowedPiecewiseConstant2D.

using System.Numerics;
using System.Runtime.InteropServices;
using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

// VarianceEstimator Definition
public struct VarianceEstimator<T> where T : struct, IFloatingPoint<T>
{
    // VarianceEstimator Private Members
    private T mean, S;
    private long n;

    // VarianceEstimator Public Methods
    public void Add(T x)
    {
        ++n;
        T delta = x - mean;
        mean += delta / T.CreateTruncating(n);
        T delta2 = x - mean;
        S += delta * delta2;
    }

    public readonly T Mean() => mean;
    public readonly T Variance() => (n > 1) ? S / T.CreateTruncating(n - 1) : T.Zero;
    public readonly long Count() => n;
    public readonly T RelativeVariance() => (n < 1 || mean == T.Zero) ? T.Zero : Variance() / Mean();

    public void Merge(in VarianceEstimator<T> ve)
    {
        if (ve.n == 0)
            return;
        S = S + ve.S + Util.Sqr(ve.mean - mean) * T.CreateTruncating(n) * T.CreateTruncating(ve.n) /
                           T.CreateTruncating(n + ve.n);
        mean = (T.CreateTruncating(n) * mean + T.CreateTruncating(ve.n) * ve.mean) / T.CreateTruncating(n + ve.n);
        n += ve.n;
    }
}

// WeightedReservoirSampler Definition
public struct WeightedReservoirSampler<T>
{
    // WeightedReservoirSampler Private Members
    private RNG rng;
    private Float weightSum;
    private Float reservoirWeight;
    private T reservoir;

    // WeightedReservoirSampler Public Methods
    public WeightedReservoirSampler()
    {
        rng = new RNG();
        weightSum = reservoirWeight = 0;
        reservoir = default!;
    }

    public WeightedReservoirSampler(ulong rngSeed)
    {
        rng = new RNG(rngSeed);
        weightSum = reservoirWeight = 0;
        reservoir = default!;
    }

    public void Seed(ulong seed) => rng.SetSequence(seed);

    public bool Add(T sample, Float weight)
    {
        weightSum += weight;
        // Randomly add _sample_ to reservoir
        Float p = weight / weightSum;
        if (rng.Uniform<Float>() < p)
        {
            reservoir = sample;
            reservoirWeight = weight;
            return true;
        }
        DCHECK_LT((double)weightSum, 1e80);
        return false;
    }

    public bool Add(Func<T> func, Float weight)
    {
        // Process weighted reservoir sample via callback
        weightSum += weight;
        Float p = weight / weightSum;
        if (rng.Uniform<Float>() < p)
        {
            reservoir = func();
            reservoirWeight = weight;
            return true;
        }
        DCHECK_LT((double)weightSum, 1e80);
        return false;
    }

    public void Copy(in WeightedReservoirSampler<T> wrs)
    {
        weightSum = wrs.weightSum;
        reservoir = wrs.reservoir;
        reservoirWeight = wrs.reservoirWeight;
    }

    public readonly bool HasSample() => weightSum > 0;
    public readonly T GetSample() => reservoir;
    public readonly Float SampleProbability() => reservoirWeight / weightSum;
    public readonly Float WeightSum() => weightSum;

    public void Reset() => reservoirWeight = weightSum = 0;

    public void Merge(in WeightedReservoirSampler<T> wrs)
    {
        DCHECK_LE((double)(weightSum + wrs.WeightSum()), 1e80);
        if (wrs.HasSample() && Add(wrs.reservoir, wrs.weightSum))
            reservoirWeight = wrs.reservoirWeight;
    }

    public override readonly string ToString() =>
        FormattableString.Invariant(
            $"[ WeightedReservoirSampler rng: {rng} weightSum: {weightSum} reservoir: {reservoir} reservoirWeight: {reservoirWeight} ]");
}

// PiecewiseConstant1D Definition
public sealed class PiecewiseConstant1D
{
    // PiecewiseConstant1D Public Members
    public readonly Float[] func, cdf;
    public readonly Float min, max;
    public readonly Float funcInt = 0;

    // PiecewiseConstant1D Public Methods
    public PiecewiseConstant1D(ReadOnlySpan<Float> f) : this(f, 0, 1) { }

    public PiecewiseConstant1D(ReadOnlySpan<Float> f, Float min, Float max)
    {
        func = f.ToArray();
        cdf = new Float[f.Length + 1];
        this.min = min;
        this.max = max;
        CHECK_GT(max, min);
        // Take absolute value of _func_
        for (int i = 0; i < func.Length; ++i)
            func[i] = FMath.Abs(func[i]);

        // Compute integral of step function at $x_i$
        cdf[0] = 0;
        int n = f.Length;
        for (int i = 1; i < n + 1; ++i)
        {
            CHECK_GE(func[i - 1], 0);
            cdf[i] = cdf[i - 1] + func[i - 1] * (max - min) / n;
        }

        // Transform step function integral into CDF
        funcInt = cdf[n];
        if (funcInt == 0)
            for (int i = 1; i < n + 1; ++i)
                cdf[i] = (Float)i / (Float)n;
        else
            for (int i = 1; i < n + 1; ++i)
                cdf[i] /= funcInt;
    }

    public long BytesUsed() => (func.Length + cdf.Length) * sizeof(Float);

    public Float Integral() => funcInt;
    public int Size() => func.Length;

    public Float Sample(Float u) => Sample(u, out _, out _);

    public Float Sample(Float u, out Float pdf, out int offset) =>
        Lerp(SampleUnit(u, out pdf, out offset), min, max);

    // Only the coordinate is normalized. The PDF and cell refer to the original domain.
    internal Float SampleUnit(Float u, out Float pdf, out int offset)
    {
        // Find surrounding CDF segments and _offset_
        int o = FindInterval(cdf, u);
        offset = o;

        // Compute offset along CDF segment
        Float du = u - cdf[o];
        if (cdf[o + 1] - cdf[o] > 0)
            du /= cdf[o + 1] - cdf[o];
        DCHECK(!IsNaN(du));

        // Compute PDF for sampled offset
        pdf = (funcInt > 0) ? func[o] / funcInt : 0;

        // Return $x$ corresponding to sample
        return (o + du) / Size();
    }

    public Float? Invert(Float x)
    {
        // Compute offset to CDF values that bracket $x$
        if (x < min || x > max)
            return null;
        Float c = (x - min) / (max - min) * func.Length;
        int offset = Clamp((int)c, 0, func.Length - 1);
        DCHECK(offset >= 0 && offset + 1 < cdf.Length);

        // Linearly interpolate between adjacent CDF values to find sample value
        Float delta = c - offset;
        return Lerp(delta, cdf[offset], cdf[offset + 1]);
    }

    public override string ToString() =>
        FormattableString.Invariant(
            $"[ PiecewiseConstant1D func: [ {string.Join(", ", func)} ] cdf: [ {string.Join(", ", cdf)} ] min: {min} max: {max} funcInt: {funcInt} ]");
}

// PiecewiseConstant2D Definition
public sealed class PiecewiseConstant2D
{
    // PiecewiseConstant2D Private Members
    private readonly Bounds2f domain;
    private readonly int nu, nv;
    private readonly Float[] funcFlat;
    private readonly Float[] cdfFlat;
    private readonly PiecewiseConstant1D pMarginal;
    private PiecewiseConstant1D[]? conditionalsCache;

    // PiecewiseConstant2D Public Methods
    public PiecewiseConstant2D(ReadOnlySpan<Float> data, int nx, int ny)
        : this(data, nx, ny, new Bounds2f(new Point2f(0, 0), new Point2f(1, 1))) { }

    public PiecewiseConstant2D(Array2D<Float> data)
        : this(data.AsSpan(), data.XSize(), data.YSize()) { }

    public PiecewiseConstant2D(Array2D<Float> data, Bounds2f domain)
        : this(data.AsSpan(), data.XSize(), data.YSize(), domain) { }

    public PiecewiseConstant2D(ReadOnlySpan<Float> func, int nu, int nv, Bounds2f domain)
    {
        this.domain = domain;
        this.nu = nu;
        this.nv = nv;
        CHECK_EQ(func.Length, nu * nv);
        CHECK_GT(domain.pMax[0], domain.pMin[0]);

        funcFlat = new Float[nu * nv];
        cdfFlat = new Float[(nu + 1) * nv];
        Float[] condFuncInt = new Float[nv];
        Float domainWidthU = domain.pMax[0] - domain.pMin[0];

        for (int v = 0; v < nv; ++v)
        {
            // Compute conditional sampling distribution for $\tilde{v}$ into contiguous flat buffers
            int fBase = v * nu;
            int cBase = v * (nu + 1);
            cdfFlat[cBase] = 0;
            for (int u = 0; u < nu; ++u)
            {
                Float fv = FMath.Abs(func[fBase + u]);
                funcFlat[fBase + u] = fv;
                CHECK_GE(fv, 0);
                cdfFlat[cBase + u + 1] = cdfFlat[cBase + u] + fv * domainWidthU / nu;
            }
            Float rowInt = cdfFlat[cBase + nu];
            condFuncInt[v] = rowInt;
            if (rowInt == 0)
            {
                for (int u = 1; u <= nu; ++u)
                    cdfFlat[cBase + u] = (Float)u / (Float)nu;
            }
            else
            {
                for (int u = 1; u <= nu; ++u)
                    cdfFlat[cBase + u] /= rowInt;
            }
        }

        // Compute marginal sampling distribution $p[\tilde{v}]$
        pMarginal = new PiecewiseConstant1D(condFuncInt, domain.pMin[1], domain.pMax[1]);
    }

    public long BytesUsed() =>
        (long)nv * (nu + nu + 1) * sizeof(Float) + pMarginal.BytesUsed();

    public Bounds2f Domain() => domain;

    public Point2i Resolution() => new(nu, nv);

    public Float Integral() => pMarginal.Integral();

    public Point2f Sample(Point2f u) => Sample(u, out _, out _);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static int FindIntervalRaw(ref Float aRef, int sz, Float x)
    {
#if !PBRT_FLOAT_AS_DOUBLE
        if (Avx.IsSupported && sz >= 17)
        {
            int nCand = sz - 1;
            int lo = 0, hi = nCand - 1;
            for (int span = hi - lo; span >= 16; span >>= 1)
            {
                int mid = lo + ((span + 1) >> 1);
                lo = Unsafe.Add(ref aRef, mid) <= x ? mid : lo;
            }
            int start = Math.Min(lo, nCand - 16);
            Vector256<float> vx = Vector256.Create(x);
            Vector256<float> va = Vector256.LoadUnsafe(ref aRef, (nuint)start);
            Vector256<float> vb = Vector256.LoadUnsafe(ref aRef, (nuint)(start + 8));
            uint m0 = Vector256.ExtractMostSignificantBits(Vector256.LessThanOrEqual(va, vx));
            uint m1 = Vector256.ExtractMostSignificantBits(Vector256.LessThanOrEqual(vb, vx));
            int count = BitOperations.PopCount(m0 | (m1 << 8));
            int idx = Math.Max(lo, start + count - 1);
            return Math.Min(hi, idx);
        }
#endif
        int size = sz - 2, first = 1;
        while (size > 0)
        {
            int half = size >> 1, middle = first + half;
            bool predResult = Unsafe.Add(ref aRef, middle) <= x;
            first = predResult ? middle + 1 : first;
            size = predResult ? size - (half + 1) : half;
        }
        return sz < 2 ? 0 : Clamp(first - 1, 0, sz - 2);
    }

    public Point2f Sample(Point2f u, out Float pdf, out Point2i offset) =>
        domain.Lerp(SampleUnit(u, out pdf, out offset));

    // As in PiecewiseConstant1D, don't remap the selected cell or the PDF.
    internal Point2f SampleUnit(Point2f u, out Float pdf, out Point2i offset)
    {
        // Use the selected row even if rounding d1 places the UV in its neighbor.
        Float d1 = pMarginal.SampleUnit(u[1], out Float pdf1, out int iv);

        ref Float condCdfRef = ref Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(cdfFlat), iv * (nu + 1));
        int iu = FindIntervalRaw(ref condCdfRef, nu + 1, u[0]);
        Float c0 = Unsafe.Add(ref condCdfRef, iu);
        Float c1 = Unsafe.Add(ref condCdfRef, iu + 1);
        Float du = u[0] - c0;
        Float cDiff = c1 - c0;
        if (cDiff > 0)
            du /= cDiff;
        DCHECK(!IsNaN(du));
        Float rowInt = pMarginal.func[iv];
        Float pdf0 = rowInt > 0 ? funcFlat[iv * nu + iu] / rowInt : 0;
        Float d0 = (iu + du) / nu;

        pdf = pdf0 * pdf1;
        offset = new Point2i(iu, iv);
        return new Point2f(d0, d1);
    }

    public Float PDF(Point2f pr)
    {
        Point2f p = new(domain.Offset(pr));
        int iu = Clamp((int)(p[0] * nu), 0, nu - 1);
        int iv = Clamp((int)(p[1] * nv), 0, nv - 1);
        return funcFlat[iv * nu + iu] / pMarginal.Integral();
    }

    public Point2f? Invert(Point2f p)
    {
        Float? mInv = pMarginal.Invert(p[1]);
        if (!mInv.HasValue)
            return null;
        Float p1o = (p[1] - domain.pMin[1]) / (domain.pMax[1] - domain.pMin[1]);
        if (p1o < 0 || p1o > 1)
            return null;
        int iv = (int)Clamp(p1o * nv, 0, nv - 1);
        if (p[0] < domain.pMin[0] || p[0] > domain.pMax[0])
            return null;
        Float c = (p[0] - domain.pMin[0]) / (domain.pMax[0] - domain.pMin[0]) * nu;
        int iu = Clamp((int)c, 0, nu - 1);
        Float delta = c - iu;
        int cBase = iv * (nu + 1);
        Float cInv = Lerp(delta, cdfFlat[cBase + iu], cdfFlat[cBase + iu + 1]);
        return new Point2f(cInv, mInv.Value);
    }

    private PiecewiseConstant1D[] GetConditionals()
    {
        if (conditionalsCache is null)
        {
            var arr = new PiecewiseConstant1D[nv];
            for (int v = 0; v < nv; ++v)
                arr[v] = new PiecewiseConstant1D(funcFlat.AsSpan(v * nu, nu), domain.pMin[0], domain.pMax[0]);
            conditionalsCache = arr;
        }
        return conditionalsCache;
    }

    // For tests (pbrt's TestCompareDistributions() accesses these directly).
    internal PiecewiseConstant1D Marginal => pMarginal;
    internal IReadOnlyList<PiecewiseConstant1D> Conditionals => GetConditionals();

    public override string ToString() =>
        $"[ PiecewiseConstant2D domain: {domain} pConditionalV: [ {string.Join(", ", (object[])GetConditionals())} ] pMarginal: {pMarginal} ]";
}

// AliasTable Definition
public sealed class AliasTable
{
    // AliasTable Private Members
    private struct Bin
    {
        public Float q, p;
        public int alias;
    }

    private readonly Bin[] bins;

    // AliasTable Method Definitions
    public AliasTable(ReadOnlySpan<Float> weights)
    {
        bins = new Bin[weights.Length];
        // Normalize _weights_ to compute alias table PDF
        double sumD = 0;
        foreach (Float w in weights)
            sumD += w;
        Float sum = (Float)sumD;
        CHECK_GT(sum, 0);
        for (int i = 0; i < weights.Length; ++i)
            bins[i].p = weights[i] / sum;

        // Create alias table work lists
        var under = new List<(Float pHat, int index)>();
        var over = new List<(Float pHat, int index)>();
        for (int i = 0; i < bins.Length; ++i)
        {
            // Add outcome _i_ to an alias table work list
            Float pHat = bins[i].p * bins.Length;
            if (pHat < 1)
                under.Add((pHat, i));
            else
                over.Add((pHat, i));
        }

        // Process under and over work item together
        while (under.Count > 0 && over.Count > 0)
        {
            // Remove items _un_ and _ov_ from the alias table work lists
            var un = under[^1];
            var ov = over[^1];
            under.RemoveAt(under.Count - 1);
            over.RemoveAt(over.Count - 1);

            // Initialize probability and alias for _un_
            bins[un.index].q = un.pHat;
            bins[un.index].alias = ov.index;

            // Push excess probability on to work list
            Float pExcess = un.pHat + ov.pHat - 1;
            if (pExcess < 1)
                under.Add((pExcess, ov.index));
            else
                over.Add((pExcess, ov.index));
        }

        // Handle remaining alias table work items
        while (over.Count > 0)
        {
            var ov = over[^1];
            over.RemoveAt(over.Count - 1);
            bins[ov.index].q = 1;
            bins[ov.index].alias = -1;
        }
        while (under.Count > 0)
        {
            var un = under[^1];
            under.RemoveAt(under.Count - 1);
            bins[un.index].q = 1;
            bins[un.index].alias = -1;
        }
    }

    public int Sample(Float u) => Sample(u, out _, out _);

    public int Sample(Float u, out Float pmf, out Float uRemapped)
    {
        // Compute alias table _offset_ and remapped random sample _up_
        int offset = Min((int)(u * bins.Length), bins.Length - 1);
        Float up = Min(u * bins.Length - offset, OneMinusEpsilon);

        if (up < bins[offset].q)
        {
            // Return sample for alias table at _offset_
            DCHECK_GT(bins[offset].p, 0);
            pmf = bins[offset].p;
            uRemapped = Min(up / bins[offset].q, OneMinusEpsilon);
            return offset;
        }
        else
        {
            // Return sample for alias table at _alias[offset]_
            int alias = bins[offset].alias;
            DCHECK_GE(alias, 0);
            DCHECK_GT(bins[alias].p, 0);
            pmf = bins[alias].p;
            uRemapped = Min((up - bins[offset].q) / (1 - bins[offset].q), OneMinusEpsilon);
            return alias;
        }
    }

    public int Size() => bins.Length;
    public Float PMF(int index) => bins[index].p;

    public override string ToString()
    {
        var s = new System.Text.StringBuilder("[ AliasTable bins: [ ");
        foreach (Bin b in bins)
            s.Append(FormattableString.Invariant($"[ Bin q: {b.q} p: {b.p} alias: {b.alias} ] "));
        return s.Append("] ]").ToString();
    }
}

// SummedAreaTable Definition
public sealed class SummedAreaTable
{
    // SummedAreaTable Private Members
    private readonly Array2D<double> sum;
    internal readonly double area;

    // SummedAreaTable Public Methods
    public SummedAreaTable(Array2D<Float> values)
    {
        sum = new Array2D<double>(values.XSize(), values.YSize());
        area = (double)sum.XSize() * sum.YSize();
        sum[0, 0] = values[0, 0];
        // Compute sums along first row and column
        for (int x = 1; x < sum.XSize(); ++x)
            sum[x, 0] = values[x, 0] + sum[x - 1, 0];
        for (int y = 1; y < sum.YSize(); ++y)
            sum[0, y] = values[0, y] + sum[0, y - 1];

        // Compute sums for the remainder of the entries
        for (int y = 1; y < sum.YSize(); ++y)
            for (int x = 1; x < sum.XSize(); ++x)
                sum[x, y] = (values[x, y] + sum[x - 1, y] + sum[x, y - 1] - sum[x - 1, y - 1]);
    }

    public Float Integral(Bounds2f extent)
    {
        // Subtract the interpolated prefixes before rounding to Float. A bright
        // texel outside the window can otherwise erase a dim texel inside it.
        double s = (Lookup(extent.pMax.x, extent.pMax.y) -
                    Lookup(extent.pMin.x, extent.pMax.y)) +
                   (Lookup(extent.pMin.x, extent.pMin.y) -
                    Lookup(extent.pMax.x, extent.pMin.y));
        return Max((Float)(s / area), 0);
    }

    // SummedAreaTable Internal/Private Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal double Lookup(double x, double y)
    {
        // Rescale $(x,y)$ to table resolution and compute integer coordinates
        x *= sum.XSize();
        y *= sum.YSize();
        int x0 = (int)x, y0 = (int)y;

        // Bilinearly interpolate between surrounding table values
        double v00 = LookupInt(x0, y0), v10 = LookupInt(x0 + 1, y0);
        double v01 = LookupInt(x0, y0 + 1), v11 = LookupInt(x0 + 1, y0 + 1);
        double dx = x - x0, dy = y - y0;
        return (1 - dx) * (1 - dy) * v00 + (1 - dx) * dy * v01 + dx * (1 - dy) * v10 +
               dx * dy * v11;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private double LookupInt(int x, int y)
    {
        // Return zero at lower boundaries
        if (x == 0 || y == 0)
            return 0;

        // Reindex $(x,y)$ and return actual stored value
        x = Min(x - 1, sum.XSize() - 1);
        y = Min(y - 1, sum.YSize() - 1);
        return sum[x, y];
    }

    public override string ToString() => $"[ SummedAreaTable sum: {sum} ]";
}

// WindowedPiecewiseConstant2D Definition
public sealed class WindowedPiecewiseConstant2D
{
    // WindowedPiecewiseConstant2D Private Members
    private readonly SummedAreaTable sat;
    private readonly Array2D<Float> func;

    // WindowedPiecewiseConstant2D Public Methods
    public WindowedPiecewiseConstant2D(Array2D<Float> f)
    {
        sat = new SummedAreaTable(f);
        func = new Array2D<Float>(f);
    }

    public Point2f? Sample(Point2f u, Bounds2f b, out Float pdf)
    {
        pdf = 0;
        double area = sat.area;
        // Hoist invariant left-edge SAT corners once for both bInt and marginal bisection
        double lMinMax = sat.Lookup(b.pMin.x, b.pMax.y);
        double lMinMin = sat.Lookup(b.pMin.x, b.pMin.y);
        double lMaxMax = sat.Lookup(b.pMax.x, b.pMax.y);
        double lMaxMin = sat.Lookup(b.pMax.x, b.pMin.y);
        Float bInt = Max((Float)(((lMaxMax - lMinMax) + (lMinMin - lMaxMin)) / area), 0);
        if (bInt == 0)
            return null;

        // Sample marginal windowed function in $x$ (zero-alloc inline bisection)
        Point2f p;
        int nx = func.XSize();
        p.x = SampleMarginal(u[0], b.pMin.x, b.pMax.x, b.pMin.y, b.pMax.y, lMinMin, lMinMax, bInt, area, nx);

        // Compute 2D bounds _bCond_ for conditional sampling
        Float x0 = Min(FMath.Floor(p.x * nx), nx - 1) / nx;
        Bounds2f bCond = new(new Point2f(x0, b.pMin.y),
                             new Point2f(FMath.Ceiling(p.x * nx) / nx, b.pMax.y));
        if (bCond.pMin.x == bCond.pMax.x)
            bCond.pMax.x += 1f / nx;

        // Hoist invariant bottom-edge SAT corners once for both condIntegral and conditional bisection
        double cMinMin = sat.Lookup(bCond.pMin.x, bCond.pMin.y);
        double cMaxMin = sat.Lookup(bCond.pMax.x, bCond.pMin.y);
        double cMinMax = sat.Lookup(bCond.pMin.x, bCond.pMax.y);
        double cMaxMax = sat.Lookup(bCond.pMax.x, bCond.pMax.y);
        double cBottomDiff = cMinMin - cMaxMin;
        Float condIntegral = Max((Float)(((cMaxMax - cMinMax) + cBottomDiff) / area), 0);
        if (condIntegral == 0)
            return null;

        // Sample conditional windowed function in $y$ (zero-alloc inline bisection)
        p.y = SampleConditional(u[1], bCond.pMin.y, bCond.pMax.y, bCond.pMin.x, bCond.pMax.x,
                                cBottomDiff, condIntegral, area, func.YSize());

        // Compute PDF and return point sampled from windowed function
        pdf = Eval(p) / bInt;
        return p;
    }

    public Float PDF(Point2f p, Bounds2f b)
    {
        if (!Inside(p, b))
            return 0;
        Float funcInt = sat.Integral(b);
        if (funcInt == 0)
            return 0;
        return Eval(p) / funcInt;
    }

    // WindowedPiecewiseConstant2D Private Methods
    // Scaling a rounded k/n can select a texel that does not overlap the window.
    private static Float InWindow(Float p, Float lo, Float hi, int n)
    {
        while (p > lo && hi < 1 && FMath.Floor(p * n) / n >= hi)
            p = NextFloatDown(p);
        while (p < hi && (FMath.Floor(p * n) + 1) / n <= lo)
            p = NextFloatUp(p);
        return p;
    }

    private Float SampleMarginal(Float u, Float min, Float max, Float yMin, Float yMax,
                                 double lMinMin, double lMinMax, Float bInt, double area, int n)
    {
        Float lo = min, hi = max;
        Float pMin = 0, pMax = 1;
        while (FMath.Ceiling(n * max) - FMath.Floor(n * min) > 1)
        {
            DCHECK_LE(pMin, u);
            DCHECK_GE(pMax, u);
            Float mid = (min + max) / 2;
            if (mid == min || mid == max)
                break;
            double s = (sat.Lookup(mid, yMax) - lMinMax) + (lMinMin - sat.Lookup(mid, yMin));
            Float pMid = Max((Float)(s / area), 0) / bInt;
            if (pMid > u)
            {
                max = mid;
                pMax = pMid;
            }
            else
            {
                min = mid;
                pMin = pMid;
            }
        }
        Float t = (u - pMin) / (pMax - pMin);
        return InWindow(Clamp(Lerp(t, min, max), min, max), lo, hi, n);
    }

    private Float SampleConditional(Float u, Float min, Float max, Float xMin, Float xMax,
                                    double cBottomDiff, Float condIntegral, double area, int n)
    {
        Float lo = min, hi = max;
        Float pMin = 0, pMax = 1;
        while (FMath.Ceiling(n * max) - FMath.Floor(n * min) > 1)
        {
            DCHECK_LE(pMin, u);
            DCHECK_GE(pMax, u);
            Float mid = (min + max) / 2;
            if (mid == min || mid == max)
                break;
            double s = (sat.Lookup(xMax, mid) - sat.Lookup(xMin, mid)) + cBottomDiff;
            Float pMid = Max((Float)(s / area), 0) / condIntegral;
            if (pMid > u)
            {
                max = mid;
                pMax = pMid;
            }
            else
            {
                min = mid;
                pMin = pMid;
            }
        }
        Float t = (u - pMin) / (pMax - pMin);
        return InWindow(Clamp(Lerp(t, min, max), min, max), lo, hi, n);
    }

    private Float Eval(Point2f p)
    {
        Point2i pi = new(Min((int)(p[0] * func.XSize()), func.XSize() - 1),
                         Min((int)(p[1] * func.YSize()), func.YSize() - 1));
        return func[pi];
    }
}
