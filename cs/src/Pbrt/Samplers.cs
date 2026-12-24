// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/samplers.h and samplers.cpp
//
// pbrt prints the HaltonSampler's and PMJ02BNSampler's table pointers with
// %p in ToString(); here they are printed as "(table)". GetCameraSample()
// is a template in pbrt and takes a Sampler here.

using System.Runtime.InteropServices;

using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

// HaltonSampler Definition
public sealed class HaltonSampler : Sampler
{
    // HaltonSampler Private Members
    private readonly int samplesPerPixel;
    private readonly RandomizeStrategy randomize;
    private readonly DigitPermutation[]? digitPermutations;
    private const int MaxHaltonResolution = 128;
    private Point2i baseScales = default, baseExponents = default;
    private readonly int multInverse0, multInverse1;
    private readonly int sampleStride;
    private readonly ulong strideMulInv0, strideMulInv1;
    private long haltonIndex = 0;
    private int dimension = 0;
    private Point2i lastPixel = new(int.MinValue, int.MinValue);
    private int lastSampleIndex = int.MinValue;
    private long lastPixelHaltonBase = 0;

    // HaltonSampler Method Definitions
    public HaltonSampler(int samplesPerPixel, Point2i fullRes,
                         RandomizeStrategy randomize = RandomizeStrategy.PermuteDigits, int seed = 0)
    {
        this.samplesPerPixel = samplesPerPixel;
        this.randomize = randomize;
        if (randomize == RandomizeStrategy.PermuteDigits)
            digitPermutations = ComputeRadicalInversePermutations((uint)seed);
        // Find radical inverse base scales and exponents that cover sampling area
        for (int i = 0; i < 2; ++i)
        {
            int @base = (i == 0) ? 2 : 3;
            int scale = 1, exp = 0;
            while (scale < Math.Min(fullRes[i], MaxHaltonResolution))
            {
                scale *= @base;
                ++exp;
            }
            baseScales[i] = scale;
            baseExponents[i] = exp;
        }

        // Compute multiplicative inverses for _baseScales_
        multInverse0 = (int)MultiplicativeInverse(baseScales[1], baseScales[0]);
        multInverse1 = (int)MultiplicativeInverse(baseScales[0], baseScales[1]);
        sampleStride = baseScales.x * baseScales.y;
        strideMulInv0 = (ulong)(long)(sampleStride / baseScales.x) * (ulong)(long)multInverse0;
        strideMulInv1 = (ulong)(long)(sampleStride / baseScales.y) * (ulong)(long)multInverse1;
    }

    // HaltonSampler Public Methods
    public override int SamplesPerPixel() => samplesPerPixel;

    public RandomizeStrategy GetRandomizeStrategy() => randomize;

    public override void StartPixelSample(Point2i p, int sampleIndex, int dim = 0)
    {
        dimension = Math.Max(2, dim);
        if (p.x == lastPixel.x && p.y == lastPixel.y)
        {
            if (sampleIndex == lastSampleIndex)
                return;
            lastSampleIndex = sampleIndex;
            haltonIndex = lastPixelHaltonBase + sampleIndex * sampleStride;
            return;
        }
        lastPixel = p;
        lastSampleIndex = sampleIndex;
        long baseIndex = 0;
        // Compute Halton sample index for first sample in pixel _p_
        if (sampleStride > 1)
        {
            int pmx = p.x & (MaxHaltonResolution - 1);
            int pmy = p.y & (MaxHaltonResolution - 1);
            ulong dimOffset0 = InverseRadicalInverse((ulong)pmx, 2, baseExponents.x);
            ulong dimOffset1 = InverseRadicalInverse((ulong)pmy, 3, baseExponents.y);
            ulong idx = dimOffset0 * strideMulInv0 + dimOffset1 * strideMulInv1;
            baseIndex = (long)idx % sampleStride;
        }
        lastPixelHaltonBase = baseIndex;
        haltonIndex = baseIndex + sampleIndex * sampleStride;
    }

    public override void SetDimension(int dim) => dimension = Math.Max(2, dim);

    public override Float Get1D()
    {
        if (dimension >= PrimeTableSize)
            dimension = 2;
        return SampleDimension(dimension++);
    }

    public override Point2f Get2D()
    {
        if (dimension + 1 >= PrimeTableSize)
            dimension = 2;
        int dim = dimension;
        dimension += 2;
        return new Point2f(SampleDimension(dim), SampleDimension(dim + 1));
    }

    public override Point2f GetPixel2D() =>
        new(RadicalInverse(0, (ulong)(haltonIndex >> baseExponents.x)),
            RadicalInverse(1, (ulong)(haltonIndex / baseScales.y)));

    // HaltonSampler Private Methods
    private static ulong MultiplicativeInverse(long a, long n)
    {
        ExtendedGCD((ulong)a, (ulong)n, out long x, out _);
        return (ulong)Mod(x, n);
    }

    private static void ExtendedGCD(ulong a, ulong b, out long x, out long y)
    {
        if (b == 0)
        {
            x = 1;
            y = 0;
            return;
        }
        long d = (long)(a / b);
        ExtendedGCD(b, a % b, out long xp, out long yp);
        x = yp;
        y = xp - (d * yp);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float SampleDimension(int dimension)
    {
        if (randomize == RandomizeStrategy.PermuteDigits)
            return ScrambledRadicalInverse(
                dimension, (ulong)haltonIndex,
                in Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(digitPermutations!), dimension));
        else if (randomize == RandomizeStrategy.None)
            return RadicalInverse(dimension, (ulong)haltonIndex);
        else
        {
            DCHECK(randomize == RandomizeStrategy.Owen);
            return OwenScrambledRadicalInverse(dimension, (ulong)haltonIndex, (uint)MixBits((ulong)(1 + (dimension << 4))));
        }
    }

    public override string ToString() =>
        $"[ HaltonSampler randomize: {Util.ToString(randomize)} digitPermutations: " +
        $"{(digitPermutations != null ? "(table)" : "(nil)")} haltonIndex: {haltonIndex} dimension: {dimension} " +
        $"samplesPerPixel: {samplesPerPixel} baseScales: {baseScales} baseExponents: {baseExponents} " +
        $"multInverse: [ {multInverse0} {multInverse1} ] ]";

    public static HaltonSampler Create(ParameterDictionary parameters, Point2i fullResolution, FileLoc? loc)
    {
        int nsamp = parameters.GetOneInt("pixelsamples", 16);
        if (Options.pixelSamples is { } ps)
            nsamp = ps;
        int seed = parameters.GetOneInt("seed", Options.seed);
        if (Options.quickRender)
            nsamp = 1;

        RandomizeStrategy randomizer = RandomizeStrategy.None;
        string s = parameters.GetOneString("randomization", "permutedigits");
        if (s == "none")
            randomizer = RandomizeStrategy.None;
        else if (s == "permutedigits")
            randomizer = RandomizeStrategy.PermuteDigits;
        else if (s == "fastowen")
            ErrorExit("\"fastowen\" randomization not supported by Halton sampler.");
        else if (s == "owen")
            randomizer = RandomizeStrategy.Owen;
        else
            ErrorExit(loc, $"{s}: unknown randomization strategy given to HaltonSampler");

        return new HaltonSampler(nsamp, fullResolution, randomizer, seed);
    }
}

// PaddedSobolSampler Definition
public sealed class PaddedSobolSampler : Sampler
{
    // PaddedSobolSampler Private Members
    private readonly int samplesPerPixel, seed;
    private readonly RandomizeStrategy randomize;
    private Point2i pixel;
    private int sampleIndex, dimension;

    // PaddedSobolSampler Public Methods
    public PaddedSobolSampler(int samplesPerPixel, RandomizeStrategy randomizer, int seed = 0)
    {
        this.samplesPerPixel = samplesPerPixel;
        randomize = randomizer;
        this.seed = seed;
        if (!IsPowerOf2(samplesPerPixel))
            Warning($"Sobol samplers with non power-of-two sample counts ({samplesPerPixel}) are suboptimal.");
    }

    public override int SamplesPerPixel() => samplesPerPixel;

    public override void StartPixelSample(Point2i p, int index, int dim = 0)
    {
        pixel = p;
        sampleIndex = index;
        dimension = dim;
    }

    public override void SetDimension(int dim) => dimension = dim;

    public override Float Get1D()
    {
        // Get permuted index for current pixel sample
        ulong hash = HashPoint2iInt2(pixel, dimension, seed);
        int index = PermutationElement((uint)sampleIndex, (uint)samplesPerPixel, (uint)hash);

        ++dimension;
        uint sampleHash = (uint)(hash >> 32);
        if (randomize == RandomizeStrategy.FastOwen)
        {
            uint v = new FastOwenScrambler(sampleHash).ApplyToReversed((uint)index);
            return Min(v * OneOver2Pow32, FloatOneMinusEpsilon);
        }
        // Return randomized 1D van der Corput sample for dimension _dim_
        return SampleDimension(0, (uint)index, sampleHash);
    }

    public override Point2f Get2D()
    {
        // Get permuted index for current pixel sample
        ulong hash = HashPoint2iInt2(pixel, dimension, seed);
        int index = PermutationElement((uint)sampleIndex, (uint)samplesPerPixel, (uint)hash);

        dimension += 2;
        uint h0 = (uint)hash, h1 = (uint)(hash >> 32);
        if (randomize == RandomizeStrategy.FastOwen)
        {
            uint v0 = new FastOwenScrambler(h0).ApplyToReversed((uint)index);
            uint v1 = new FastOwenScrambler(h1).ApplyToReversed(SobolDim1Reversed((uint)index));
            return new Point2f(Min(v0 * OneOver2Pow32, FloatOneMinusEpsilon),
                               Min(v1 * OneOver2Pow32, FloatOneMinusEpsilon));
        }
        // Return randomized 2D Sobol\+$'$ sample
        return new Point2f(SampleDimension(0, (uint)index, h0), SampleDimension(1, (uint)index, h1));
    }

    public override Point2f GetPixel2D() => Get2D();

    public RandomizeStrategy GetRandomizeStrategy() => randomize;

    // PaddedSobolSampler Private Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float SampleDimension(int dimension, uint a, uint hash)
    {
        if (randomize == RandomizeStrategy.FastOwen)
            return SobolSample(a, dimension, new FastOwenScrambler(hash));
        else if (randomize == RandomizeStrategy.None)
            return SobolSample(a, dimension, new NoRandomizer());
        else if (randomize == RandomizeStrategy.PermuteDigits)
            return SobolSample(a, dimension, new BinaryPermuteScrambler(hash));
        else
            return SobolSample(a, dimension, new OwenScrambler(hash));
    }

    public override string ToString() =>
        $"[ PaddedSobolSampler pixel: {pixel} sampleIndex: {sampleIndex} dimension: {dimension} " +
        $"samplesPerPixel: {samplesPerPixel} seed: {seed} randomize: {Util.ToString(randomize)} ]";

    public static PaddedSobolSampler Create(ParameterDictionary parameters, FileLoc? loc)
    {
        int nsamp = parameters.GetOneInt("pixelsamples", 16);
        if (Options.pixelSamples is { } ps)
            nsamp = ps;
        if (Options.quickRender)
            nsamp = 1;
        int seed = parameters.GetOneInt("seed", Options.seed);

        RandomizeStrategy randomizer = ParseRandomization(parameters, loc, "PaddedSobolSampler");
        return new PaddedSobolSampler(nsamp, randomizer, seed);
    }

    // The "randomization" parameter of the Sobol samplers.
    internal static RandomizeStrategy ParseRandomization(ParameterDictionary parameters, FileLoc? loc, string sampler)
    {
        string s = parameters.GetOneString("randomization", "fastowen");
        if (s == "none")
            return RandomizeStrategy.None;
        else if (s == "permutedigits")
            return RandomizeStrategy.PermuteDigits;
        else if (s == "fastowen")
            return RandomizeStrategy.FastOwen;
        else if (s == "owen")
            return RandomizeStrategy.Owen;
        else
            ErrorExit(loc, $"{s}: unknown randomization strategy given to {sampler}");
        return RandomizeStrategy.None;
    }
}

// ZSobolSampler Definition
public sealed class ZSobolSampler : Sampler
{
    // ZSobolSampler Private Members
    private readonly RandomizeStrategy randomize;
    private readonly int seed, log2SamplesPerPixel, nBase4Digits;
    private ulong mortonIndex;
    private int dimension;
    private Point2i lastPixel = new(int.MinValue, int.MinValue);
    private int lastSampleIndex = int.MinValue;
    private ulong lastPixelMorton;
    // Cached per-pixel-sample metadata from StartPixelSample
    private int nActiveDigits;
    private int firstZeroShift;
    private bool hasZeroTopDigit;
    private ulong zeroFillMask;

    // ZSobolSampler Public Methods
    public ZSobolSampler(int samplesPerPixel, Point2i fullResolution, RandomizeStrategy randomize, int seed = 0)
    {
        this.randomize = randomize;
        this.seed = seed;
        if (!IsPowerOf2(samplesPerPixel))
            Warning($"Sobol samplers with non power-of-two sample counts ({samplesPerPixel}) are suboptimal.");
        log2SamplesPerPixel = Log2Int(samplesPerPixel);
        int res = RoundUpPow2(Math.Max(fullResolution.x, fullResolution.y));
        int log4SamplesPerPixel = (log2SamplesPerPixel + 1) / 2;
        nBase4Digits = Log2Int(res) + log4SamplesPerPixel;
        UpdateMortonCache();
    }

    public override int SamplesPerPixel() => 1 << log2SamplesPerPixel;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private void UpdateMortonCache()
    {
        int pow2 = log2SamplesPerPixel & 1;
        int nFullDigits = nBase4Digits - pow2;
        if (nFullDigits <= 0)
        {
            nActiveDigits = 0;
            firstZeroShift = 0;
            hasZeroTopDigit = false;
            zeroFillMask = 0;
            return;
        }
        int minShift = pow2;
        int maxShift = minShift + 2 * (nFullDigits - 1);
        ulong shifted = mortonIndex >> (minShift + 2);
        if (shifted == 0)
        {
            nActiveDigits = 0;
            hasZeroTopDigit = true;
            firstZeroShift = minShift;
        }
        else
        {
            int active = (Log2Int(shifted) >> 1) + 1;
            if (active >= nFullDigits)
            {
                nActiveDigits = nFullDigits;
                hasZeroTopDigit = false;
                firstZeroShift = maxShift + 2;
            }
            else
            {
                nActiveDigits = active;
                hasZeroTopDigit = true;
                firstZeroShift = minShift + 2 * active;
            }
        }
        if (hasZeroTopDigit && firstZeroShift + 2 <= maxShift)
        {
            int nZeroAbove = (maxShift - firstZeroShift) >> 1;
            ulong pattern = ((1ul << (2 * nZeroAbove)) - 1) / 3;
            zeroFillMask = pattern << (firstZeroShift + 2);
        }
        else
        {
            zeroFillMask = 0;
        }
    }

    public override void StartPixelSample(Point2i p, int index, int dim = 0)
    {
        dimension = dim;
        if (p.x == lastPixel.x && p.y == lastPixel.y)
        {
            if (index == lastSampleIndex)
                return;
            lastSampleIndex = index;
            mortonIndex = lastPixelMorton | (ulong)(long)index;
            UpdateMortonCache();
            return;
        }
        lastPixel = p;
        lastSampleIndex = index;
        lastPixelMorton = EncodeMorton2((uint)p.x, (uint)p.y) << log2SamplesPerPixel;
        mortonIndex = lastPixelMorton | (ulong)(long)index;
        UpdateMortonCache();
    }

    public override void SetDimension(int dim) => dimension = dim;

    public override Float Get1D()
    {
        ulong sampleIndex = GetSampleIndex();
        ++dimension;
        // Generate 1D Sobol\+$'$ sample at _sampleIndex_
        uint sampleHash = (uint)HashInt2(dimension, seed);
        if (randomize == RandomizeStrategy.FastOwen)
        {
            uint v = new FastOwenScrambler(sampleHash).ApplyToReversed((uint)sampleIndex);
            return Min(v * OneOver2Pow32, FloatOneMinusEpsilon);
        }
        else if (randomize == RandomizeStrategy.None)
            return SobolSample((long)sampleIndex, 0, new NoRandomizer());
        else if (randomize == RandomizeStrategy.PermuteDigits)
            return SobolSample((long)sampleIndex, 0, new BinaryPermuteScrambler(sampleHash));
        else
            return SobolSample((long)sampleIndex, 0, new OwenScrambler(sampleHash));
    }

    public override Point2f Get2D()
    {
        ulong sampleIndex = GetSampleIndex();
        dimension += 2;
        // Generate 2D Sobol\+$'$ sample at _sampleIndex_
        ulong bits = HashInt2(dimension, seed);
        uint sampleHash0 = (uint)bits, sampleHash1 = (uint)(bits >> 32);
        if (randomize == RandomizeStrategy.FastOwen)
        {
            uint v0 = new FastOwenScrambler(sampleHash0).ApplyToReversed((uint)sampleIndex);
            uint v1 = new FastOwenScrambler(sampleHash1).ApplyToReversed(SobolDim1Reversed(sampleIndex));
            return new Point2f(Min(v0 * OneOver2Pow32, FloatOneMinusEpsilon),
                               Min(v1 * OneOver2Pow32, FloatOneMinusEpsilon));
        }
        else if (randomize == RandomizeStrategy.None)
            return new Point2f(SobolSample((long)sampleIndex, 0, new NoRandomizer()),
                               SobolSample((long)sampleIndex, 1, new NoRandomizer()));
        else if (randomize == RandomizeStrategy.PermuteDigits)
            return new Point2f(SobolSample((long)sampleIndex, 0, new BinaryPermuteScrambler(sampleHash0)),
                               SobolSample((long)sampleIndex, 1, new BinaryPermuteScrambler(sampleHash1)));
        else
            return new Point2f(SobolSample((long)sampleIndex, 0, new OwenScrambler(sampleHash0)),
                               SobolSample((long)sampleIndex, 1, new OwenScrambler(sampleHash1)));
    }

    public override Point2f GetPixel2D() => Get2D();

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public ulong GetSampleIndex()
    {
        ref byte permPacked = ref MemoryMarshal.GetArrayDataReference(Base4PermPacked);
        ulong sampleIndex = 0;
        // Apply random permutations to full base-4 digits
        int pow2 = log2SamplesPerPixel & 1;
        ulong dimSalt = (ulong)(0x55555555u * (uint)dimension);

        // Handle all leading digits where higherDigits == 0 using a single MixBits(dimSalt)
        if (hasZeroTopDigit)
        {
            int p0 = (int)((MixBits(dimSalt) >> 24) % 24ul);
            byte pack0 = Unsafe.Add(ref permPacked, p0);
            int topDigit = (int)((mortonIndex >> firstZeroShift) & 3);
            sampleIndex |= (ulong)((pack0 >> (2 * topDigit)) & 3) << firstZeroShift;
            if (zeroFillMask != 0)
                sampleIndex |= (ulong)(pack0 & 3) * zeroFillMask;
        }

        // Process active base-4 digits 4 at a time (interleaved scalar 64-bit MixBits)
        int s = pow2;
        int endShift = pow2 + 2 * nActiveDigits;
        for (; s + 6 < endShift; s += 8)
        {
            ulong v0 = (mortonIndex >> (s + 2)) ^ dimSalt;
            ulong v1 = (mortonIndex >> (s + 4)) ^ dimSalt;
            ulong v2 = (mortonIndex >> (s + 6)) ^ dimSalt;
            ulong v3 = (mortonIndex >> (s + 8)) ^ dimSalt;

            v0 ^= v0 >> 31;
            v1 ^= v1 >> 31;
            v2 ^= v2 >> 31;
            v3 ^= v3 >> 31;
            v0 *= 0x7fb5d329728ea185ul;
            v1 *= 0x7fb5d329728ea185ul;
            v2 *= 0x7fb5d329728ea185ul;
            v3 *= 0x7fb5d329728ea185ul;
            v0 ^= v0 >> 27;
            v1 ^= v1 >> 27;
            v2 ^= v2 >> 27;
            v3 ^= v3 >> 27;
            v0 *= 0x81dadef4bc2dd44dul;
            v1 *= 0x81dadef4bc2dd44dul;
            v2 *= 0x81dadef4bc2dd44dul;
            v3 *= 0x81dadef4bc2dd44dul;
            v0 ^= v0 >> 33;
            v1 ^= v1 >> 33;
            v2 ^= v2 >> 33;
            v3 ^= v3 >> 33;

            int p0 = (int)((v0 >> 24) % 24ul);
            int p1 = (int)((v1 >> 24) % 24ul);
            int p2 = (int)((v2 >> 24) % 24ul);
            int p3 = (int)((v3 >> 24) % 24ul);

            ulong d0 = (ulong)((Unsafe.Add(ref permPacked, p0) >> (2 * (int)((mortonIndex >> s) & 3))) & 3);
            ulong d1 = (ulong)((Unsafe.Add(ref permPacked, p1) >> (2 * (int)((mortonIndex >> (s + 2)) & 3))) & 3);
            ulong d2 = (ulong)((Unsafe.Add(ref permPacked, p2) >> (2 * (int)((mortonIndex >> (s + 4)) & 3))) & 3);
            ulong d3 = (ulong)((Unsafe.Add(ref permPacked, p3) >> (2 * (int)((mortonIndex >> (s + 6)) & 3))) & 3);
            sampleIndex |= (d0 | (d1 << 2) | (d2 << 4) | (d3 << 6)) << s;
        }
        for (; s < endShift; s += 2)
        {
            int digit = (int)((mortonIndex >> s) & 3);
            ulong higherDigits = mortonIndex >> (s + 2);
            int p = (int)((MixBits(higherDigits ^ dimSalt) >> 24) % 24ul);
            digit = (Unsafe.Add(ref permPacked, p) >> (2 * digit)) & 3;
            sampleIndex |= (ulong)digit << s;
        }

        // Handle power-of-2 (but not 4) sample count
        if (pow2 != 0)
        {
            int digit = (int)(mortonIndex & 1);
            sampleIndex |= (ulong)digit ^ (MixBits((mortonIndex >> 1) ^ dimSalt) & 1);
        }

        return sampleIndex;
    }

    // ZSobolSampler Method Definitions
    public override string ToString() =>
        $"[ ZSobolSampler randomize: {Util.ToString(randomize)} log2SamplesPerPixel: {log2SamplesPerPixel} " +
        $" seed: {seed} nBase4Digits: {nBase4Digits} mortonIndex: {(long)mortonIndex} dimension: {dimension} ]";

    public static ZSobolSampler Create(ParameterDictionary parameters, Point2i fullResolution, FileLoc? loc)
    {
        int nsamp = parameters.GetOneInt("pixelsamples", 16);
        if (Options.pixelSamples is { } ps)
            nsamp = ps;
        if (Options.quickRender)
            nsamp = 1;
        int seed = parameters.GetOneInt("seed", Options.seed);

        RandomizeStrategy randomizer = PaddedSobolSampler.ParseRandomization(parameters, loc, "ZSobolSampler");
        return new ZSobolSampler(nsamp, fullResolution, randomizer, seed);
    }
}

// PMJ02BNSampler Definition
public sealed class PMJ02BNSampler : Sampler
{
    // PMJ02BNSampler Private Members
    private readonly int samplesPerPixel, seed;
    private readonly int pixelTileSize, pixelTileMask;
    private readonly Point2f[] pixelSamples;
    private Point2i pixel;
    private int sampleIndex, dimension;

    // PMJ02BNSampler Method Definitions
    public PMJ02BNSampler(int samplesPerPixel, int seed = 0)
    {
        this.samplesPerPixel = samplesPerPixel;
        this.seed = seed;
        if (!IsPowerOf4(samplesPerPixel))
            Warning("PMJ02BNSampler results are best with power-of-4 samples per pixel (1, 4, 16, 64, ...)");
        // Get sorted pmj02bn samples for pixel samples
        if (samplesPerPixel > nPMJ02bnSamples)
            Error($"PMJ02BNSampler only supports up to {nPMJ02bnSamples} samples per pixel");
        // Compute _pixelTileSize_ for pmj02bn pixel samples and allocate _pixelSamples_
        pixelTileSize = 1 << (Log4Int(nPMJ02bnSamples) - Log4Int(RoundUpPow4(samplesPerPixel)));
        pixelTileMask = pixelTileSize - 1;
        int nPixelSamples = pixelTileSize * pixelTileSize * samplesPerPixel;
        pixelSamples = new Point2f[nPixelSamples];

        // Loop over pmj02bn samples and associate them with their pixels
        int[] nStored = new int[pixelTileSize * pixelTileSize];
        for (int i = 0; i < nPMJ02bnSamples; ++i)
        {
            Point2f p = GetPMJ02BNSample(0, i);
            p *= pixelTileSize;
            int pixelOffset = (int)p.x + (int)p.y * pixelTileSize;
            if (nStored[pixelOffset] == samplesPerPixel)
            {
                CHECK(!IsPowerOf4(samplesPerPixel));
                continue;
            }
            int sampleOffset = pixelOffset * samplesPerPixel + nStored[pixelOffset];
            CHECK(pixelSamples[sampleOffset] == new Point2f(0, 0));
            pixelSamples[sampleOffset] = new Point2f(p - Floor(p));
            ++nStored[pixelOffset];
        }

        for (int i = 0; i < nStored.Length; ++i)
            CHECK_EQ(nStored[i], samplesPerPixel);
        foreach (int c in nStored)
            DCHECK_EQ(c, samplesPerPixel);
    }

    // PMJ02BNSampler Public Methods
    public override int SamplesPerPixel() => samplesPerPixel;

    public override void StartPixelSample(Point2i p, int index, int dim = 0)
    {
        pixel = p;
        sampleIndex = index;
        dimension = Math.Max(2, dim);
    }

    public override void SetDimension(int dim) => dimension = Math.Max(2, dim);

    public override Float Get1D()
    {
        // Find permuted sample index for 1D PMJ02BNSampler sample
        ulong hash = HashPoint2iInt2(pixel, dimension, seed);
        int index = PermutationElement((uint)sampleIndex, (uint)samplesPerPixel, (uint)hash);

        Float delta = BlueNoise(dimension, pixel);
        ++dimension;
        return FMath.Min((index + delta) / samplesPerPixel, OneMinusEpsilon);
    }

    public override Point2f GetPixel2D()
    {
        int px, py;
        if ((pixel.x | pixel.y) >= 0)
        {
            px = pixel.x & pixelTileMask;
            py = pixel.y & pixelTileMask;
        }
        else
        {
            px = pixel.x % pixelTileSize;
            py = pixel.y % pixelTileSize;
        }
        int offset = (px + py * pixelTileSize) * samplesPerPixel;
        return Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(pixelSamples), offset + sampleIndex);
    }

    public override Point2f Get2D()
    {
        // Compute index for 2D pmj02bn sample
        int index = sampleIndex;
        int pmjInstance = dimension >> 1;
        if (pmjInstance >= nPMJ02bnSets)
        {
            // Permute index to be used for pmj02bn sample array
            ulong hash = HashPoint2iInt2(pixel, dimension, seed);
            index = PermutationElement((uint)sampleIndex, (uint)samplesPerPixel, (uint)hash);
        }

        // Return randomized pmj02bn sample for current dimension
        Point2f u = GetPMJ02BNSample(pmjInstance, index);
        // Apply Cranley-Patterson rotation to pmj02bn sample _u_
        Float ux = u.x + BlueNoise(dimension, pixel);
        Float uy = u.y + BlueNoise(dimension + 1, pixel);
        if (ux >= 1)
            ux -= 1;
        if (uy >= 1)
            uy -= 1;

        dimension += 2;
        return new Point2f(FMath.Min(ux, OneMinusEpsilon), FMath.Min(uy, OneMinusEpsilon));
    }

    public override string ToString() =>
        $"[ PMJ02BNSampler pixel: {pixel} sampleIndex: {sampleIndex} dimension: {dimension} " +
        $"samplesPerPixel: {samplesPerPixel} pixelTileSize: {pixelTileSize} pixelSamples: (table) ]";

    public static PMJ02BNSampler Create(ParameterDictionary parameters, FileLoc? loc)
    {
        int nsamp = parameters.GetOneInt("pixelsamples", 16);
        if (Options.pixelSamples is { } ps)
            nsamp = ps;
        if (Options.quickRender)
            nsamp = 1;
        int seed = parameters.GetOneInt("seed", Options.seed);
        return new PMJ02BNSampler(nsamp, seed);
    }
}

// IndependentSampler Definition
public sealed class IndependentSampler : Sampler
{
    // IndependentSampler Private Members
    private readonly int samplesPerPixel, seed;
    private RNG rng = new();
    private RNG baseRng = new();
    private Point2i lastPixel = new(int.MinValue, int.MinValue);
    private int lastSampleIndex = int.MinValue;

    // IndependentSampler Public Methods
    public IndependentSampler(int samplesPerPixel, int seed = 0)
    {
        this.samplesPerPixel = samplesPerPixel;
        this.seed = seed;
    }

    public override int SamplesPerPixel() => samplesPerPixel;

    public override void StartPixelSample(Point2i p, int sampleIndex, int dimension = 0)
    {
        if (p.x != lastPixel.x || p.y != lastPixel.y || sampleIndex != lastSampleIndex)
        {
            lastPixel = p;
            lastSampleIndex = sampleIndex;
            baseRng.SetSequence(HashPoint2iInt(p, seed));
            baseRng.Advance(unchecked((long)((ulong)(long)sampleIndex * 65536ul)));
        }
        rng = baseRng;
        if (dimension != 0)
            rng.Advance(dimension);
    }

    public override void SetDimension(int dim)
    {
        rng = baseRng;
        if (dim != 0)
            rng.Advance(dim);
    }

    public override Float Get1D() => rng.Uniform<Float>();

    public override Point2f Get2D()
    {
        Float x = rng.Uniform<Float>();
        Float y = rng.Uniform<Float>();
        return new Point2f(x, y);
    }

    public override Point2f GetPixel2D() => Get2D();

    public override string ToString() =>
        $"[ IndependentSampler samplesPerPixel: {samplesPerPixel} seed: {seed} rng: {rng} ]";

    public static IndependentSampler Create(ParameterDictionary parameters, FileLoc? loc)
    {
        int ns = parameters.GetOneInt("pixelsamples", 4);
        if (Options.pixelSamples is { } ps)
            ns = ps;
        int seed = parameters.GetOneInt("seed", Options.seed);
        return new IndependentSampler(ns, seed);
    }
}

// SobolSampler Definition
public sealed class SobolSampler : Sampler
{
    // SobolSampler Private Members
    private readonly int samplesPerPixel, scale, seed;
    private readonly uint log2Scale;
    private readonly RandomizeStrategy randomize;
    private Point2i pixel;
    private int dimension;
    private long sobolIndex;
    // Immutable seed vectors are shared by sampler clones. Cache values by
    // value so a clone can independently seek to any dimension.
    private readonly Vector256<uint>[]? blockSeeds;
    private Vector256<uint> cachedValues;
    private int cachedBlock = -1;
    private Point2i lastPixel = new(int.MinValue, int.MinValue);
    private int lastSampleIndex = int.MinValue;

    // SobolSampler Public Methods
    public SobolSampler(int samplesPerPixel, Point2i fullResolution, RandomizeStrategy randomize, int seed = 0)
    {
        this.samplesPerPixel = samplesPerPixel;
        this.seed = seed;
        this.randomize = randomize;
        if (!IsPowerOf2(samplesPerPixel))
            Warning($"Non power-of-two sample count {samplesPerPixel} will perform suboptimally with the SobolSampler.");
        scale = RoundUpPow2(Math.Max(fullResolution.x, fullResolution.y));
        log2Scale = (uint)Log2Int(scale);
        if (Avx2.IsSupported && randomize == RandomizeStrategy.FastOwen)
        {
            blockSeeds = new Vector256<uint>[NSobolDimensions / 8];
            Span<uint> hashes = MemoryMarshal.Cast<Vector256<uint>, uint>(blockSeeds);
            for (int d = 0; d < hashes.Length; ++d)
                hashes[d] = (uint)HashInt2(d, seed);
        }
    }

    public override int SamplesPerPixel() => samplesPerPixel;

    public override void StartPixelSample(Point2i p, int sampleIndex, int dim = 0)
    {
        dimension = Math.Max(2, dim);
        if (p.x == lastPixel.x && p.y == lastPixel.y && sampleIndex == lastSampleIndex)
            return;
        lastPixel = p;
        lastSampleIndex = sampleIndex;
        pixel = p;
        cachedBlock = -1;
        sobolIndex = (long)SobolIntervalToIndex(log2Scale, (ulong)(long)sampleIndex, pixel);
    }

    public override void SetDimension(int dim) => dimension = Math.Max(2, dim);

    public override Float Get1D()
    {
        if (dimension >= NSobolDimensions)
            dimension = 2;
        return SampleDimension(dimension++);
    }

    public override Point2f Get2D()
    {
        if (dimension + 1 >= NSobolDimensions)
            dimension = 2;
        int dim = dimension;
        dimension += 2;
        return new Point2f(SampleDimension(dim), SampleDimension(dim + 1));
    }

    public override Point2f GetPixel2D()
    {
        Float ux = SobolSample(sobolIndex, 0, new NoRandomizer());
        Float uy = SobolSample(sobolIndex, 1, new NoRandomizer());
        // Remap Sobol\+$'$ dimensions used for pixel samples
        return new Point2f(Clamp(ux * scale - pixel.x, 0, OneMinusEpsilon),
                           Clamp(uy * scale - pixel.y, 0, OneMinusEpsilon));
    }

    // SobolSampler Private Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private Float SampleDimension(int dimension)
    {
        if (Avx2.IsSupported && blockSeeds != null)
        {
            int block = dimension >> 3;
            if (block != cachedBlock)
            {
                cachedValues = SobolFastOwen8((ulong)sobolIndex, block, blockSeeds[block]);
                cachedBlock = block;
            }
            return Min(cachedValues.GetElement(dimension & 7) * OneOver2Pow32, FloatOneMinusEpsilon);
        }

        // Return un-randomized Sobol\+$'$ sample if appropriate
        if (randomize == RandomizeStrategy.None)
            return SobolSample(sobolIndex, dimension, new NoRandomizer());

        // Return randomized Sobol\+$'$ sample using _randomize_
        uint hash = (uint)HashInt2(dimension, seed);
        if (randomize == RandomizeStrategy.FastOwen)
            return SobolSample(sobolIndex, dimension, new FastOwenScrambler(hash));
        else if (randomize == RandomizeStrategy.PermuteDigits)
            return SobolSample(sobolIndex, dimension, new BinaryPermuteScrambler(hash));
        else
            return SobolSample(sobolIndex, dimension, new OwenScrambler(hash));
    }

    // SobolSampler Method Definitions
    public override string ToString() =>
        $"[ SobolSampler pixel: {pixel} dimension: {dimension} samplesPerPixel: {samplesPerPixel} " +
        $"scale: {scale} sobolIndex: {sobolIndex} seed: {seed} randomize: {Util.ToString(randomize)} ]";

    public static SobolSampler Create(ParameterDictionary parameters, Point2i fullResolution, FileLoc? loc)
    {
        int nsamp = parameters.GetOneInt("pixelsamples", 16);
        if (Options.pixelSamples is { } ps)
            nsamp = ps;
        if (Options.quickRender)
            nsamp = 1;

        RandomizeStrategy randomizer = PaddedSobolSampler.ParseRandomization(parameters, loc, "SobolSampler");

        int seed = parameters.GetOneInt("seed", Options.seed);

        return new SobolSampler(nsamp, fullResolution, randomizer, seed);
    }
}

// StratifiedSampler Definition
public sealed class StratifiedSampler : Sampler
{
    // StratifiedSampler Private Members
    private readonly int xPixelSamples, yPixelSamples, samplesPerPixel, seed;
    private readonly bool jitter;
    private RNG rng = new();
    private RNG baseRng = new();
    private Point2i pixel;
    private int sampleIndex = 0, dimension = 0;
    private bool baseRngInit = false;

    // StratifiedSampler Public Methods
    public StratifiedSampler(int xPixelSamples, int yPixelSamples, bool jitter, int seed = 0)
    {
        this.xPixelSamples = xPixelSamples;
        this.yPixelSamples = yPixelSamples;
        samplesPerPixel = xPixelSamples * yPixelSamples;
        this.seed = seed;
        this.jitter = jitter;
    }

    public override int SamplesPerPixel() => samplesPerPixel;

    public override void StartPixelSample(Point2i p, int index, int dim = 0)
    {
        if (!baseRngInit || p.x != pixel.x || p.y != pixel.y || index != sampleIndex)
        {
            pixel = p;
            sampleIndex = index;
            baseRngInit = true;
            baseRng.SetSequence(HashPoint2iInt(p, seed));
            baseRng.Advance(unchecked((long)((ulong)(long)sampleIndex * 65536ul)));
        }
        dimension = dim;
        rng = baseRng;
        if (dim != 0)
            rng.Advance(dim);
    }

    public override void SetDimension(int dim)
    {
        dimension = dim;
        rng = baseRng;
        if (dim != 0)
            rng.Advance(dim);
    }

    public override Float Get1D()
    {
        // Compute _stratum_ index for current pixel and dimension
        ulong hash = HashPoint2iInt2(pixel, dimension, seed);
        int stratum = PermutationElement((uint)sampleIndex, (uint)samplesPerPixel, (uint)hash);

        ++dimension;
        Float delta = jitter ? rng.Uniform<Float>() : 0.5f;
        return (stratum + delta) / samplesPerPixel;
    }

    public override Point2f Get2D()
    {
        // Compute _stratum_ index for current pixel and dimension
        ulong hash = HashPoint2iInt2(pixel, dimension, seed);
        int stratum = PermutationElement((uint)sampleIndex, (uint)samplesPerPixel, (uint)hash);

        dimension += 2;
        int x = stratum % xPixelSamples, y = stratum / xPixelSamples;
        Float dx = jitter ? rng.Uniform<Float>() : 0.5f;
        Float dy = jitter ? rng.Uniform<Float>() : 0.5f;
        return new Point2f((x + dx) / xPixelSamples, (y + dy) / yPixelSamples);
    }

    public override Point2f GetPixel2D() => Get2D();

    // StratifiedSampler Method Definitions
    public override string ToString() =>
        $"[ StratifiedSampler pixel: {pixel} sampleIndex: {sampleIndex} dimension: {dimension} " +
        $"xPixelSamples: {xPixelSamples} yPixelSamples: {yPixelSamples} jitter: {(jitter ? "true" : "false")} " +
        $"seed: {seed} rng: {rng} ]";

    public static StratifiedSampler Create(ParameterDictionary parameters, FileLoc? loc)
    {
        bool jitter = parameters.GetOneBool("jitter", true);
        int xSamples = parameters.GetOneInt("xsamples", 4);
        int ySamples = parameters.GetOneInt("ysamples", 4);
        if (Options.pixelSamples is { } nSamples)
        {
            int div = (int)Math.Sqrt(nSamples);
            while (nSamples % div != 0)
            {
                CHECK_GT(div, 0);
                --div;
            }
            xSamples = nSamples / div;
            ySamples = nSamples / xSamples;
            CHECK_EQ(nSamples, xSamples * ySamples);
            LOG_VERBOSE($"xSamples {xSamples} ySamples {ySamples}");
        }
        if (Options.quickRender)
            xSamples = ySamples = 1;
        int seed = parameters.GetOneInt("seed", Options.seed);

        return new StratifiedSampler(xSamples, ySamples, jitter, seed);
    }
}

// MLTSampler Definition
public class MLTSampler : Sampler
{
    // MLTSampler Private Declarations
    protected struct PrimarySample
    {
        public Float value = 0;

        public PrimarySample() { }

        // PrimarySample Public Methods
        public void Backup()
        {
            valueBackup = value;
            modifyBackup = lastModificationIteration;
        }

        public void Restore()
        {
            value = valueBackup;
            lastModificationIteration = modifyBackup;
        }

        public override readonly string ToString() =>
            $"[ PrimarySample lastModificationIteration: {lastModificationIteration} " +
            $"valueBackup: {FloatToString(valueBackup)} modifyBackup: {modifyBackup} ]";

        // PrimarySample Public Members
        public long lastModificationIteration = 0;
        public Float valueBackup = 0;
        public long modifyBackup = 0;
    }

    // MLTSampler Private Members
    protected int mutationsPerPixel;
    protected RNG rng;
    protected Float sigma, largeStepProbability;
    protected int streamCount;
    protected List<PrimarySample> X = [];
    protected long currentIteration = 0;
    protected bool largeStep = true;
    protected long lastLargeStepIteration = 0;
    protected int streamIndex, sampleIndex;

    // MLTSampler Public Methods
    public MLTSampler(int mutationsPerPixel, int rngSequenceIndex, Float sigma, Float largeStepProbability,
                      int streamCount)
    {
        this.mutationsPerPixel = mutationsPerPixel;
        rng = new RNG(MixBits((ulong)(long)rngSequenceIndex) ^ MixBits((ulong)(long)Options.seed));
        this.sigma = sigma;
        this.largeStepProbability = largeStepProbability;
        this.streamCount = streamCount;
    }

    public int GetNextIndex() => streamIndex + streamCount * sampleIndex++;

    public override int SamplesPerPixel() => mutationsPerPixel;

    public override void StartPixelSample(Point2i p, int sampleIndex, int dim = 0)
    {
        rng.SetSequence(Hash(p));
        rng.Advance(sampleIndex * 65536 + dim * 8192);
    }

    // MLTSampler Method Definitions
    public override Float Get1D()
    {
        int index = GetNextIndex();
        EnsureReady(index);
        return X[index].value;
    }

    public override Point2f Get2D()
    {
        Float x = Get1D();
        Float y = Get1D();
        return new Point2f(x, y);
    }

    public override Point2f GetPixel2D() => Get2D();

    public override Sampler Clone()
    {
        LOG_FATAL("MLTSampler::Clone() is not implemented");
        return null!;
    }

    public void StartIteration()
    {
        currentIteration++;
        largeStep = rng.Uniform<Float>() < largeStepProbability;
    }

    public void Accept()
    {
        if (largeStep)
            lastLargeStepIteration = currentIteration;
    }

    private void EnsureReady(int index)
    {
        // Enlarge _MLTSampler::X_ if necessary and get current $\VEC{X}_i$
        while (index >= X.Count)
            X.Add(new PrimarySample());
        Span<PrimarySample> xs = System.Runtime.InteropServices.CollectionsMarshal.AsSpan(X);
        ref PrimarySample X_i = ref xs[index];

        // Reset $\VEC{X}_i$ if a large step took place in the meantime
        if (X_i.lastModificationIteration < lastLargeStepIteration)
        {
            X_i.value = rng.Uniform<Float>();
            X_i.lastModificationIteration = lastLargeStepIteration;
        }

        // Apply remaining sequence of mutations to _sample_
        X_i.Backup();
        if (largeStep)
            X_i.value = rng.Uniform<Float>();
        else
        {
            long nSmall = currentIteration - X_i.lastModificationIteration;
            // Apply _nSmall_ small step mutations to $\VEC{X}_i$
            Float effSigma = sigma * FMath.Sqrt((Float)nSmall);
            Float delta = SampleNormal(rng.Uniform<Float>(), 0, effSigma);
            Float prev = X_i.value;
            X_i.value += delta;
            X_i.value -= FMath.Floor(X_i.value);
            if (IsNaN(X_i.value) || IsInf(X_i.value))
                X_i.value = prev;
            X_i.value = Clamp(X_i.value, (Float)0, OneMinusEpsilon);
        }
        X_i.lastModificationIteration = currentIteration;
    }

    public void Reject()
    {
        Span<PrimarySample> xs = System.Runtime.InteropServices.CollectionsMarshal.AsSpan(X);
        for (int i = 0; i < xs.Length; ++i)
            if (xs[i].lastModificationIteration == currentIteration)
                xs[i].Restore();
        --currentIteration;
    }

    public void StartStream(int index)
    {
        DCHECK_LT(index, streamCount);
        streamIndex = index;
        sampleIndex = 0;
    }

    public string DumpState()
    {
        System.Text.StringBuilder state = new();
        foreach (PrimarySample Xi in X)
            state.Append(FloatToString(Xi.value)).Append(',');
        state.Append('0');
        return state.ToString();
    }

    public override string ToString() =>
        $"[ MLTSampler rng: {rng} sigma: {FloatToString(sigma)} largeStepProbability: " +
        $"{FloatToString(largeStepProbability)} streamCount: {streamCount} X: [ {string.Join(", ", X)} ] " +
        $"currentIteration: {currentIteration} largeStep: {(largeStep ? "true" : "false")} " +
        $"lastLargeStepIteration: {lastLargeStepIteration} streamIndex: {streamIndex} sampleIndex: {sampleIndex} ] ";
}

public sealed class DebugMLTSampler : MLTSampler
{
    private readonly List<Float> u = [];

    private DebugMLTSampler(int nSampleStreams) : base(1, 0, 0.5f, 0.5f, nSampleStreams) { }

    public static DebugMLTSampler Create(IReadOnlyList<string> state, int nSampleStreams)
    {
        DebugMLTSampler ds = new(nSampleStreams);
        for (int i = 0; i < state.Count; ++i)
        {
            if (!Atof(state[i], out Float v))
                ErrorExit($"Invalid value in --debugstate: {state[i]}");
            ds.u.Add(v);
        }
        return ds;
    }

    public override Float Get1D()
    {
        int index = GetNextIndex();
        DCHECK_LT(index, u.Count);
        return u[index];
    }

    public override Point2f Get2D()
    {
        Float x = Get1D();
        Float y = Get1D();
        return new Point2f(x, y);
    }

    public override Point2f GetPixel2D() => Get2D();

    public override string ToString() =>
        $"[ DebugMLTSampler {base.ToString()} u: [ {string.Join(", ", u.Select(FloatToString))} ] ]";
}

public abstract partial class Sampler
{
    public virtual void SetDimension(int dim) =>
        LOG_FATAL("Sampler::SetDimension() is not implemented for this sampler.");

    // Sampler Method Definitions
    public static Sampler Create(string name, ParameterDictionary parameters, Point2i fullRes, FileLoc? loc)
    {
        Sampler? sampler = null;
        if (name == "zsobol")
            sampler = ZSobolSampler.Create(parameters, fullRes, loc);
        // Create remainder of _Sampler_ types
        else if (name == "paddedsobol")
            sampler = PaddedSobolSampler.Create(parameters, loc);
        else if (name == "halton")
            sampler = HaltonSampler.Create(parameters, fullRes, loc);
        else if (name == "sobol")
            sampler = SobolSampler.Create(parameters, fullRes, loc);
        else if (name == "pmj02bn")
            sampler = PMJ02BNSampler.Create(parameters, loc);
        else if (name == "independent")
            sampler = IndependentSampler.Create(parameters, loc);
        else if (name == "stratified")
            sampler = StratifiedSampler.Create(parameters, loc);
        else
            ErrorExit(loc, $"{name}: sampler type unknown.");
        if (sampler == null)
            ErrorExit(loc, $"{name}: unable to create sampler.");
        parameters.ReportUnused();

        return sampler!;
    }
}

public static partial class Util
{
    // Specialized inline MurmurHash64A overloads for sampler hot paths (bit-identical to Hash(...)).
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static ulong HashInt2(int a, int b)
    {
        if (!BitConverter.IsLittleEndian)
            return Hash(a, b);
        const ulong m = 0xc6a4a7935bd1e995ul;
        const int r = 47;
        ulong h = unchecked(8ul * m);
        ulong k = (ulong)(uint)a | ((ulong)(uint)b << 32);
        k *= m;
        k ^= k >> r;
        k *= m;
        h ^= k;
        h *= m;
        h ^= h >> r;
        h *= m;
        h ^= h >> r;
        return h;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static ulong HashPoint2iInt(Point2i p, int c)
    {
        if (!BitConverter.IsLittleEndian)
            return Hash(p, c);
        const ulong m = 0xc6a4a7935bd1e995ul;
        const int r = 47;
        ulong h = unchecked(12ul * m);
        ulong k0 = (ulong)(uint)p.x | ((ulong)(uint)p.y << 32);
        k0 *= m;
        k0 ^= k0 >> r;
        k0 *= m;
        h ^= k0;
        h *= m;
        h ^= (ulong)(uint)c;
        h *= m;
        h ^= h >> r;
        h *= m;
        h ^= h >> r;
        return h;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static ulong HashPoint2iInt2(Point2i p, int c, int d)
    {
        if (!BitConverter.IsLittleEndian)
            return Hash(p, c, d);
        const ulong m = 0xc6a4a7935bd1e995ul;
        const int r = 47;
        ulong h = unchecked(16ul * m);
        ulong k0 = (ulong)(uint)p.x | ((ulong)(uint)p.y << 32);
        k0 *= m;
        k0 ^= k0 >> r;
        k0 *= m;
        h ^= k0;
        h *= m;
        ulong k1 = (ulong)(uint)c | ((ulong)(uint)d << 32);
        k1 *= m;
        k1 ^= k1 >> r;
        k1 *= m;
        h ^= k1;
        h *= m;
        h ^= h >> r;
        h *= m;
        h ^= h >> r;
        return h;
    }

    // Sampler Inline Functions
    public static CameraSample GetCameraSample(Sampler sampler, Point2i pPixel, Filter filter)
    {
        FilterSample fs = filter.Sample(sampler.GetPixel2D());
        CameraSample cs = new();
        // Initialize _CameraSample_ member variables
        cs.pFilm = new Point2f(pPixel) + fs.p + new Vector2f(0.5f, 0.5f);
        cs.time = sampler.Get1D();
        cs.pLens = sampler.Get2D();
        cs.filterWeight = fs.weight;

        if (GetOptions().disablePixelJitter)
        {
            cs.pFilm = new Point2f(pPixel) + new Vector2f(0.5f, 0.5f);
            cs.time = 0.5f;
            cs.pLens = new Point2f(0.5f, 0.5f);
            cs.filterWeight = 1;
        }
        return cs;
    }
}
