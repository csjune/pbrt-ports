// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0
//
// C# port of src/pbrt/util/lowdiscrepancy.h and lowdiscrepancy.cpp.
//
// pbrt's randomizer functors (NoRandomizer, FastOwenScrambler, ...) are
// structs implementing ISobolRandomizer; SobolSample() is generic over them
// so the JIT specializes it per randomizer, like the C++ template.

using System.Numerics;
using System.Runtime.InteropServices;

using System.Runtime.Intrinsics;
using System.Runtime.Intrinsics.X86;

namespace Pbrt;

// DigitPermutation Definition
public readonly struct DigitPermutation
{
    // DigitPermutation Private Members
    private readonly int @base, nDigits;
    private readonly int divShift;
    private readonly bool tailSafe;
    private readonly ulong divMult;
    private readonly ulong limit;
    private readonly Float invBase, invBaseN;
    private readonly ushort[] permutations;
    private readonly ulong[]? basePowRem;
    private readonly ulong[]? zeroTail;

    // DigitPermutation Public Methods
    public DigitPermutation(int @base, uint seed)
    {
        this.@base = @base;
        CHECK_LT(@base, 65536); // uint16_t
        CHECK_GE(@base, 2);
        // Compute number of digits needed for _base_
        nDigits = 0;
        invBase = (Float)1 / (Float)@base;
        Float invBaseM = 1;
        while (1 - (@base - 1) * invBaseM < 1)
        {
            ++nDigits;
            invBaseM *= invBase;
        }
        invBaseN = invBaseM;
        limit = ~0ul / (ulong)@base - (ulong)@base;

        // Precompute division-free magic multiplier for unsigned 63-bit division by _base_
        // For any non-power-of-2 base >= 3 and 0 <= a < 2^63:
        //   MulHi64(a, ceil(2^(64 + floor(log2(base))) / base)) >> floor(log2(base)) == a / base
        if ((@base & (@base - 1)) == 0)
        {
            divMult = 0;
            divShift = Log2Int((uint)@base);
        }
        else
        {
            divShift = Log2Int((uint)@base);
            UInt128 hi = (UInt128)1 << (64 + divShift);
            divMult = (ulong)((hi + (uint)(@base - 1)) / (uint)@base);
        }

        permutations = new ushort[nDigits * @base];
        // Compute random permutations for all digits
        for (int digitIndex = 0; digitIndex < nDigits; ++digitIndex)
        {
            ulong dseed = Hash(@base, digitIndex, seed);
            for (int digitValue = 0; digitValue < @base; ++digitValue)
            {
                int index = digitIndex * @base + digitValue;
                permutations[index] = (ushort)PermutationElement((uint)digitValue, (uint)@base, (uint)dseed);
            }
        }

        // Precompute zero-tail completion tables when base^(nDigits - 1) <= limit
        // (guarantees the original reversedDigits < limit check never triggers early).
        bool safe = true;
        ulong maxBeforeLast = 1;
        for (int i = 0; i < nDigits - 1; ++i)
        {
            if (maxBeforeLast > limit / (ulong)@base)
            {
                safe = false;
                break;
            }
            maxBeforeLast *= (ulong)@base;
        }
        if (safe && maxBeforeLast > limit)
            safe = false;
        tailSafe = safe;

        if (tailSafe)
        {
            basePowRem = new ulong[nDigits + 1];
            zeroTail = new ulong[nDigits + 1];
            basePowRem[nDigits] = 1;
            zeroTail[nDigits] = 0;
            for (int k = nDigits - 1; k >= 0; --k)
            {
                basePowRem[k] = basePowRem[k + 1] * (ulong)@base;
                zeroTail[k] = (ulong)permutations[k * @base] * basePowRem[k + 1] + zeroTail[k + 1];
            }
        }
        else
        {
            basePowRem = null;
            zeroTail = null;
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public int Permute(int digitIndex, int digitValue)
    {
        DCHECK_LT(digitIndex, nDigits);
        DCHECK_LT(digitValue, @base);
        return Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(permutations), digitIndex * @base + digitValue);
    }

    internal int Base => @base;
    internal int NDigits => nDigits;
    internal ulong DivMult => divMult;
    internal int DivShift => divShift;
    internal ulong Limit => limit;
    internal Float InvBase => invBase;
    internal Float InvBaseN => invBaseN;
    internal bool TailSafe => tailSafe;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal ulong BasePowRem(int k) => Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(basePowRem!), k);

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal ulong ZeroTail(int k) => Unsafe.Add(ref MemoryMarshal.GetArrayDataReference(zeroTail!), k);

    public override string ToString()
    {
        var s = new System.Text.StringBuilder(
            $"[ DigitPermitation base: {@base} nDigits: {nDigits} permutations: ");
        for (int digitIndex = 0; digitIndex < nDigits; ++digitIndex)
        {
            s.Append($"[{digitIndex}] ( ");
            for (int digitValue = 0; digitValue < @base; ++digitValue)
            {
                s.Append(permutations[digitIndex * @base + digitValue]);
                if (digitValue != @base - 1)
                    s.Append(", ");
            }
            s.Append(") ");
        }
        return s.Append(" ]").ToString();
    }
}

// pbrt's randomizer functor concept: uint32_t operator()(uint32_t v) const
public interface ISobolRandomizer
{
    uint Randomize(uint v);
}

// NoRandomizer Definition
public readonly struct NoRandomizer : ISobolRandomizer
{
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public uint Randomize(uint v) => v;
}

// BinaryPermuteScrambler Definition
public readonly struct BinaryPermuteScrambler(uint perm) : ISobolRandomizer
{
    public readonly uint permutation = perm;

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public uint Randomize(uint v) => permutation ^ v;
}

// FastOwenScrambler Definition
public readonly struct FastOwenScrambler(uint seed) : ISobolRandomizer
{
    public readonly uint seed = seed;

    // FastOwenScrambler Public Methods
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public uint ApplyToReversed(uint v)
    {
        v ^= v * 0x3d20adea;
        v += seed;
        v *= (seed >> 16) | 1;
        v ^= v * 0x05526c56;
        v ^= v * 0x53a22864;
        return ReverseBits32(v);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public uint Randomize(uint v) => ApplyToReversed(ReverseBits32(v));
}

// OwenScrambler Definition
public readonly struct OwenScrambler(uint seed) : ISobolRandomizer
{
    public readonly uint seed = seed;

    // OwenScrambler Public Methods
    public uint Randomize(uint v)
    {
        if ((seed & 1) != 0)
            v ^= 1u << 31;
        for (int b = 1; b < 32; ++b)
        {
            // Apply Owen scrambling to binary digit _b_ in _v_
            uint mask = (~0u) << (32 - b);
            if (((uint)MixBits((v & mask) ^ seed) & (1u << b)) != 0)
                v ^= 1u << (31 - b);
        }
        return v;
    }
}

// RandomizeStrategy Definition
public enum RandomizeStrategy { None, PermuteDigits, FastOwen, Owen }

public static partial class Util
{
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    internal static ulong MulHi64(ulong a, ulong b) => Math.BigMul(a, b, out _);

    public static string ToString(RandomizeStrategy r) => r switch
    {
        RandomizeStrategy.None => "None",
        RandomizeStrategy.PermuteDigits => "PermuteDigits",
        RandomizeStrategy.FastOwen => "FastOwen",
        RandomizeStrategy.Owen => "Owen",
        _ => throw new FatalErrorException("Unhandled RandomizeStrategy"),
    };

    // Low Discrepancy Inline Functions
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Float RadicalInverse(int baseIndex, ulong a)
    {
        if (baseIndex == 0)
        {
            const ulong limit2 = ~0ul / 2 - 2;
            Float invBaseM2 = 1;
            ulong reversedDigits2 = 0;
            while (a != 0 && reversedDigits2 < limit2)
            {
                reversedDigits2 = (reversedDigits2 << 1) | (a & 1);
                invBaseM2 *= (Float)0.5;
                a >>= 1;
            }
            return Min(reversedDigits2 * invBaseM2, OneMinusEpsilon);
        }
        if (baseIndex == 1 && (a >> 63) == 0)
        {
            const ulong limit3 = ~0ul / 3 - 3;
            const Float invBase3 = (Float)1 / (Float)3;
            Float invBaseM3 = 1;
            ulong reversedDigits3 = 0;
            while (a != 0 && reversedDigits3 < limit3)
            {
                ulong next = MulHi64(a, 0xaaaaaaaaaaaaaaabul) >> 1;
                ulong digit = a - next * 3;
                reversedDigits3 = reversedDigits3 * 3 + digit;
                invBaseM3 *= invBase3;
                a = next;
            }
            return Min(reversedDigits3 * invBaseM3, OneMinusEpsilon);
        }
        uint @base = (uint)Primes[baseIndex];
        // We have to stop once reversedDigits is >= limit since otherwise the
        // next digit of |a| may cause reversedDigits to overflow.
        ulong limit = ~0ul / @base - @base;
        Float invBase = (Float)1 / (Float)@base, invBaseM = 1;
        ulong reversedDigits = 0;
        while (a != 0 && reversedDigits < limit)
        {
            // Extract least significant digit from _a_ and update _reversedDigits_
            ulong next = a / @base;
            ulong digit = a - next * @base;
            reversedDigits = reversedDigits * @base + digit;
            invBaseM *= invBase;
            a = next;
        }
        return Min(reversedDigits * invBaseM, OneMinusEpsilon);
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static ulong InverseRadicalInverse(ulong inverse, int @base, int nDigits)
    {
        ulong index = 0;
        for (int i = 0; i < nDigits; ++i)
        {
            ulong digit = inverse % (ulong)@base;
            inverse /= (ulong)@base;
            index = index * (ulong)@base + digit;
        }
        return index;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Float ScrambledRadicalInverse(int baseIndex, ulong a, in DigitPermutation perm)
    {
        uint @base = (uint)Primes[baseIndex];
        DCHECK_EQ((int)@base, perm.Base);
        if (perm.TailSafe && (a >> 63) == 0)
        {
            if (a == 0)
                return Min(perm.InvBaseN * perm.ZeroTail(0), OneMinusEpsilon);
            ulong reversedDigitsFast = 0;
            int digitIndexFast = 0;
            int nDigits = perm.NDigits;
            ulong mult = perm.DivMult;
            int shift = perm.DivShift;
            if (mult == 0)
            {
                ulong mask = (1ul << shift) - 1;
                while (a != 0 && digitIndexFast < nDigits)
                {
                    int digitValue = (int)(a & mask);
                    reversedDigitsFast = (reversedDigitsFast << shift) + (ulong)perm.Permute(digitIndexFast, digitValue);
                    a >>= shift;
                    ++digitIndexFast;
                }
            }
            else
            {
                while (a != 0 && digitIndexFast < nDigits)
                {
                    ulong next = MulHi64(a, mult) >> shift;
                    int digitValue = (int)(a - next * @base);
                    reversedDigitsFast = reversedDigitsFast * @base + (ulong)perm.Permute(digitIndexFast, digitValue);
                    a = next;
                    ++digitIndexFast;
                }
            }
            if (digitIndexFast < nDigits)
                reversedDigitsFast = reversedDigitsFast * perm.BasePowRem(digitIndexFast) + perm.ZeroTail(digitIndexFast);
            return Min(perm.InvBaseN * reversedDigitsFast, OneMinusEpsilon);
        }

        // We have to stop once reversedDigits is >= limit since otherwise the
        // next digit of |a| may cause reversedDigits to overflow.
        ulong limit = ~0ul / @base - @base;
        Float invBase = (Float)1 / (Float)@base, invBaseM = 1;
        ulong reversedDigits = 0;
        int digitIndex = 0;
        while (1 - (@base - 1) * invBaseM < 1 && reversedDigits < limit)
        {
            // Permute least significant digit from _a_ and update _reversedDigits_
            ulong next = a / @base;
            int digitValue = (int)(a - next * @base);
            reversedDigits = reversedDigits * @base + (ulong)perm.Permute(digitIndex, digitValue);
            invBaseM *= invBase;
            ++digitIndex;
            a = next;
        }
        return Min(invBaseM * reversedDigits, OneMinusEpsilon);
    }

    public static Float OwenScrambledRadicalInverse(int baseIndex, ulong a, uint hash)
    {
        uint @base = (uint)Primes[baseIndex];
        // We have to stop once reversedDigits is >= limit since otherwise the
        // next digit of |a| may cause reversedDigits to overflow.
        ulong limit = ~0ul / @base - @base;
        Float invBase = (Float)1 / (Float)@base, invBaseM = 1;
        ulong reversedDigits = 0;
        int digitIndex = 0;
        while (1 - invBaseM < 1 && reversedDigits < limit)
        {
            // Compute Owen-scrambled digit for _digitIndex_
            ulong next = a / @base;
            int digitValue = (int)(a - next * @base);
            uint digitHash = (uint)MixBits(hash ^ reversedDigits);
            digitValue = PermutationElement((uint)digitValue, @base, digitHash);
            reversedDigits = reversedDigits * @base + (ulong)digitValue;
            invBaseM *= invBase;
            ++digitIndex;
            a = next;
        }
        return Min(invBaseM * reversedDigits, OneMinusEpsilon);
    }

    public static uint MultiplyGenerator(ReadOnlySpan<uint> C, uint a)
    {
        uint v = 0;
        while (a != 0)
        {
            v ^= C[BitOperations.TrailingZeroCount(a)];
            a &= a - 1;
        }
        return v;
    }

    // Bit-exact O(1) reversed-bit Sobol dim 1 transform (period-32 Sierpinski/SOS mod 2)
    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static uint SobolDim1Reversed(ulong a)
    {
        uint u = (uint)a ^ (uint)(a >> 32);
        u ^= (u >> 1) & 0x55555555u;
        u ^= (u >> 2) & 0x33333333u;
        u ^= (u >> 4) & 0x0f0f0f0fu;
        u ^= (u >> 8) & 0x00ff00ffu;
        u ^= u >> 16;
        return u;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static Float SobolSample<R>(long a, int dimension, R randomizer) where R : struct, ISobolRandomizer
    {
        DCHECK_LT(dimension, NSobolDimensions);
        DCHECK(a >= 0 && (ulong)a < (1ul << SobolMatrixSize));
        // Compute initial Sobol\+$'$ sample _v_ using O(1) bit-twiddle for dims 0/1
        // and sparse trailing-zero-count loop for higher dimensions.
        uint v;
        if (dimension == 0)
        {
            if (typeof(R) == typeof(FastOwenScrambler))
                v = Unsafe.As<R, FastOwenScrambler>(ref randomizer).ApplyToReversed((uint)a);
            else
                v = randomizer.Randomize(ReverseBits32((uint)a));
        }
        else if (dimension == 1)
        {
            if (typeof(R) == typeof(FastOwenScrambler))
                v = Unsafe.As<R, FastOwenScrambler>(ref randomizer).ApplyToReversed(SobolDim1Reversed((ulong)a));
            else
                v = randomizer.Randomize(ReverseBits32(SobolDim1Reversed((ulong)a)));
        }
        else
        {
            ref uint m = ref Unsafe.Add(ref MemoryMarshal.GetReference(SobolMatrices32), dimension * SobolMatrixSize);
            ulong ua = (ulong)a;
            v = 0;
            while (ua != 0)
            {
                v ^= Unsafe.Add(ref m, BitOperations.TrailingZeroCount(ua));
                ua &= ua - 1;
            }
            v = randomizer.Randomize(v);
        }
        return Min(v * OneOver2Pow32Float, OneMinusEpsilon);
    }

    // Transpose once, lazily. Bit reversal is linear over XOR, so store
    // reversed directions and pay only the final reversal in FastOwen8.
    private static class SobolBlocks
    {
        internal static readonly Vector256<uint>[] Directions = Transpose();

        private static Vector256<uint>[] Transpose()
        {
            Vector256<uint>[] table = new Vector256<uint>[NSobolDimensions / 8 * SobolMatrixSize];
            Span<uint> values = MemoryMarshal.Cast<Vector256<uint>, uint>(table);
            ReadOnlySpan<uint> source = SobolMatrices32;
            for (int d = 0; d < NSobolDimensions; ++d)
                for (int b = 0; b < SobolMatrixSize; ++b)
                    values[((d / 8) * SobolMatrixSize + b) * 8 + d % 8] = ReverseBits32(source[d * SobolMatrixSize + b]);
            return table;
        }
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    private static Vector256<uint> FastOwen8(Vector256<uint> v, Vector256<uint> seed)
    {
        v ^= v * 0x3d20adeau;
        v += seed;
        v *= (seed >> 16) | Vector256.Create(1u);
        v ^= v * 0x05526c56u;
        v ^= v * 0x53a22864u;

        // Reverse the nibbles independently, then reverse byte order per lane.
        var reverse = Vector256.Create(Vector128.Create((byte)0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15));
        var order = Vector256.Create(Vector128.Create((byte)3, 2, 1, 0, 7, 6, 5, 4, 11, 10, 9, 8, 15, 14, 13, 12));
        var mask = Vector256.Create((byte)15);
        var hi = Avx2.Shuffle(reverse, v.AsByte() & mask).AsUInt32() << 4;
        var lo = Avx2.Shuffle(reverse, (v >> 4).AsByte() & mask);
        return Avx2.Shuffle(hi.AsByte() | lo, order).AsUInt32();
    }

    // The caller checks AVX2. Keep the result as integers until consumption
    // so both Float builds use precisely the same conversion as SobolSample.
    internal static Vector256<uint> SobolFastOwen8(ulong index, int block, Vector256<uint> seeds)
    {
        DCHECK(index < (1ul << SobolMatrixSize));
        var table = SobolBlocks.Directions;
        int start = block * SobolMatrixSize;
        var v = Vector256<uint>.Zero;
        while (index != 0)
        {
            v = Avx2.Xor(v, table[start + BitOperations.TrailingZeroCount(index)]);
            index &= index - 1;
        }
        return FastOwen8(v, seeds);
    }

    // Compact 24-byte packed 4-way permutations (2 bits per entry: d0 | (d1<<2) | (d2<<4) | (d3<<6)),
    // exact pbrt-v4 order, shared by BlueNoiseSample and ZSobolSampler.
    internal static readonly byte[] Base4PermPacked =
    [
        0xE4, 0xB4, 0xD8, 0x78, 0x6C, 0x9C,
        0xE1, 0xB1, 0xC9, 0x39, 0x2D, 0x8D,
        0xC6, 0x36, 0xD2, 0x72, 0x4E, 0x1E,
        0x27, 0x87, 0x1B, 0x4B, 0x63, 0x93,
    ];

    public static Float BlueNoiseSample(Point2i p, int instance)
    {
        ulong salt = (ulong)(long)(0x55555555 * instance);
        const int nBase4Digits = 8; // Log2Int(256)
        p.x &= 255;
        p.y &= 255;
        ulong mortonIndex = EncodeMorton2((uint)p.x, (uint)p.y);

        ref byte permRef = ref MemoryMarshal.GetArrayDataReference(Base4PermPacked);
        uint sampleIndex = 0;
        for (int i = nBase4Digits - 1; i >= 0; --i)
        {
            int digitShift = 2 * i;
            int digit = (int)((mortonIndex >> digitShift) & 3);
            int pi = (int)((uint)(MixBits((mortonIndex >> (digitShift + 2)) ^ salt) >> 24) % 24);
            digit = (Unsafe.Add(ref permRef, pi) >> (2 * digit)) & 3;
            sampleIndex |= (uint)(digit << digitShift);
        }

        return ReverseBits32(sampleIndex) * OneOver2Pow32Float;
    }

    [MethodImpl(MethodImplOptions.AggressiveInlining)]
    public static ulong SobolIntervalToIndex(uint m, ulong frame, Point2i p)
    {
        if (m == 0)
            return frame;

        uint m2 = m << 1;
        ulong index = frame << (int)m2;

        // VdCSobolMatrices[m - 1][c]
        int rowOffset = (int)(m - 1) * SobolMatrixSize;
        ref ulong vdc = ref Unsafe.Add(ref MemoryMarshal.GetReference(VdCSobolMatrices), rowOffset);
        ref ulong vdcInv = ref Unsafe.Add(ref MemoryMarshal.GetReference(VdCSobolMatricesInv), rowOffset);

        ulong delta = 0;
        while (frame != 0)
        {
            delta ^= Unsafe.Add(ref vdc, BitOperations.TrailingZeroCount(frame));
            frame &= frame - 1;
        }

        // flipped b
        ulong b = (((ulong)(uint)p.x << (int)m) | (uint)p.y) ^ delta;

        while (b != 0)
        {
            index ^= Unsafe.Add(ref vdcInv, BitOperations.TrailingZeroCount(b));
            b &= b - 1;
        }

        return index;
    }

    // Low Discrepancy Function Definitions
    public static DigitPermutation[] ComputeRadicalInversePermutations(uint seed)
    {
        var perms = new DigitPermutation[PrimeTableSize];
        for (int i = 0; i < PrimeTableSize; ++i)
            perms[i] = new DigitPermutation(Primes[i], seed);
        return perms;
    }
}
