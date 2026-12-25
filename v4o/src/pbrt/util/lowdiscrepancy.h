// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_LOWDISCREPANCY_H
#define PBRT_UTIL_LOWDISCREPANCY_H

#include <pbrt/pbrt.h>

#include <pbrt/util/check.h>
#include <pbrt/util/float.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/math.h>
#include <pbrt/util/primes.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/sobolmatrices.h>
#include <pbrt/util/vecmath.h>

#include <algorithm>
#if defined(__AVX2__) && !defined(PBRT_BUILD_GPU_RENDERER) && !defined(__CUDACC__)
#define PBRT_SIMD_SOBOL
#include <immintrin.h>
#endif
#if (__cplusplus >= 202002L || (defined(_MSVC_LANG) && _MSVC_LANG >= 202002L)) && \
    !defined(PBRT_IS_GPU_CODE)
#include <bit>
#endif
#if defined(_MSC_VER) && !defined(PBRT_IS_GPU_CODE)
#include <intrin.h>
#endif
#include <memory>
#include <string>

namespace pbrt {

PBRT_CPU_GPU inline int CountTrailingZeros64(uint64_t x) {
    DCHECK_NE(x, 0);
#ifdef PBRT_IS_GPU_CODE
    return __ffsll(static_cast<long long>(x)) - 1;
#elif defined(__cpp_lib_bitops) && __cpp_lib_bitops >= 201907L
    return std::countr_zero(x);
#elif defined(__GNUC__) || defined(__clang__)
    return __builtin_ctzll(x);
#elif defined(_MSC_VER)
    unsigned long idx;
    _BitScanForward64(&idx, x);
    return int(idx);
#else
    int c = 0;
    while ((x & 1) == 0) {
        x >>= 1;
        ++c;
    }
    return c;
#endif
}

PBRT_CPU_GPU inline uint64_t MulHi64(uint64_t a, uint64_t b) {
#ifdef PBRT_IS_GPU_CODE
    return __umul64hi(a, b);
#elif defined(_MSC_VER)
    return __umulh(a, b);
#else
    return (uint64_t)(((__uint128_t)a * b) >> 64);
#endif
}

// DigitPermutation Definition
class DigitPermutation {
  public:
    // DigitPermutation Public Methods
    DigitPermutation() = default;
    DigitPermutation(int base, uint32_t seed, Allocator alloc) : base(base) {
        CHECK_LT(base, 65536);  // uint16_t
        CHECK_GE(base, 2);
        // Compute number of digits needed for _base_
        nDigits = 0;
        invBase = (Float)1 / (Float)base;
        Float invBaseM = 1;
        while (1 - (base - 1) * invBaseM < 1) {
            ++nDigits;
            invBaseM *= invBase;
        }
        invBaseN = invBaseM;
        limit = ~0ull / (uint64_t)base - (uint64_t)base;

        // Precompute division-free magic multiplier for unsigned 63-bit division by _base_
        // For any non-power-of-2 base >= 3 and 0 <= a < 2^63:
        //   MulHi64(a, ceil(2^(64 + floor(log2(base))) / base)) >> floor(log2(base)) == a / base
        if ((base & (base - 1)) == 0) {
            divMult = 0;
            divShift = Log2Int((uint32_t)base);
        } else {
            divShift = Log2Int((uint32_t)base);
            uint64_t hi = uint64_t(1) << divShift;
#if defined(__SIZEOF_INT128__)
            divMult = (uint64_t)((((__uint128_t)hi << 64) + (uint64_t)(base - 1)) /
                                 (uint64_t)base);
#else
            uint64_t rem = hi, q = 0;
            for (int bit = 63; bit >= 0; --bit) {
                rem = (rem << 1) | ((uint64_t(base - 1) >> bit) & 1);
                if (rem >= (uint64_t)base) {
                    rem -= (uint64_t)base;
                    q |= uint64_t(1) << bit;
                }
            }
            divMult = q;
#endif
        }

        permutations = alloc.allocate_object<uint16_t>(nDigits * base);
        // Compute random permutations for all digits
        for (int digitIndex = 0; digitIndex < nDigits; ++digitIndex) {
            uint64_t dseed = Hash(base, digitIndex, seed);
            for (int digitValue = 0; digitValue < base; ++digitValue) {
                int index = digitIndex * base + digitValue;
                permutations[index] = PermutationElement(digitValue, base, dseed);
            }
        }

        // Precompute zero-tail completion tables when base^(nDigits - 1) <= limit
        // (guarantees the original reversedDigits < limit check never triggers early).
        tailSafe = true;
        uint64_t maxBeforeLast = 1;
        for (int i = 0; i < nDigits - 1; ++i) {
            if (maxBeforeLast > limit / (uint64_t)base) {
                tailSafe = false;
                break;
            }
            maxBeforeLast *= (uint64_t)base;
        }
        if (tailSafe && maxBeforeLast > limit)
            tailSafe = false;

        if (tailSafe) {
            basePowRem = alloc.allocate_object<uint64_t>(nDigits + 1);
            zeroTail = alloc.allocate_object<uint64_t>(nDigits + 1);
            basePowRem[nDigits] = 1;
            zeroTail[nDigits] = 0;
            for (int k = nDigits - 1; k >= 0; --k) {
                basePowRem[k] = basePowRem[k + 1] * (uint64_t)base;
                zeroTail[k] = uint64_t(permutations[k * base]) * basePowRem[k + 1] +
                              zeroTail[k + 1];
            }
        } else {
            basePowRem = nullptr;
            zeroTail = nullptr;
        }
    }

    PBRT_CPU_GPU
    int Permute(int digitIndex, int digitValue) const {
        DCHECK_LT(digitIndex, nDigits);
        DCHECK_LT(digitValue, base);
        return permutations[digitIndex * base + digitValue];
    }

    PBRT_CPU_GPU int Base() const { return base; }
    PBRT_CPU_GPU int NDigits() const { return nDigits; }
    PBRT_CPU_GPU uint64_t DivMult() const { return divMult; }
    PBRT_CPU_GPU int DivShift() const { return divShift; }
    PBRT_CPU_GPU uint64_t Limit() const { return limit; }
    PBRT_CPU_GPU Float InvBase() const { return invBase; }
    PBRT_CPU_GPU Float InvBaseN() const { return invBaseN; }
    PBRT_CPU_GPU bool TailSafe() const { return tailSafe; }
    PBRT_CPU_GPU uint64_t BasePowRem(int k) const { return basePowRem[k]; }
    PBRT_CPU_GPU uint64_t ZeroTail(int k) const { return zeroTail[k]; }

    std::string ToString() const;

  private:
    // DigitPermutation Private Members
    int base = 0, nDigits = 0;
    int divShift = 0;
    bool tailSafe = false;
    uint64_t divMult = 0;
    uint64_t limit = 0;
    Float invBase = 0, invBaseN = 0;
    uint16_t *permutations = nullptr;
    uint64_t *basePowRem = nullptr;
    uint64_t *zeroTail = nullptr;
};

// Low Discrepancy Declarations
inline PBRT_CPU_GPU uint64_t SobolIntervalToIndex(uint32_t log2Scale,
                                                  uint64_t sampleIndex, Point2i p);

PBRT_CPU_GPU inline Float BlueNoiseSample(Point2i p, int instance);

PBRT_CPU_GPU
Float RadicalInverse(int baseIndex, uint64_t a);
pstd::vector<DigitPermutation> *ComputeRadicalInversePermutations(uint32_t seed,
                                                                  Allocator alloc = {});
PBRT_CPU_GPU
Float ScrambledRadicalInverse(int baseIndex, uint64_t a, const DigitPermutation &perm);

// NoRandomizer Definition
struct NoRandomizer {
    PBRT_CPU_GPU
    uint32_t operator()(uint32_t v) const { return v; }
};

// Low Discrepancy Inline Functions
PBRT_CPU_GPU inline Float RadicalInverse(int baseIndex, uint64_t a) {
    if (baseIndex == 0) {
        constexpr uint64_t limit = ~0ull / 2 - 2;
        Float invBaseM = 1;
        uint64_t reversedDigits = 0;
        while (a && reversedDigits < limit) {
            reversedDigits = (reversedDigits << 1) | (a & 1);
            invBaseM *= Float(0.5);
            a >>= 1;
        }
        return std::min(reversedDigits * invBaseM, OneMinusEpsilon);
    }
    if (baseIndex == 1 && (a >> 63) == 0) {
        constexpr uint64_t limit = ~0ull / 3 - 3;
        constexpr Float invBase = Float(1) / Float(3);
        Float invBaseM = 1;
        uint64_t reversedDigits = 0;
        while (a && reversedDigits < limit) {
            uint64_t next = MulHi64(a, 0xaaaaaaaaaaaaaaabull) >> 1;
            uint64_t digit = a - next * 3;
            reversedDigits = reversedDigits * 3 + digit;
            invBaseM *= invBase;
            a = next;
        }
        return std::min(reversedDigits * invBaseM, OneMinusEpsilon);
    }
    unsigned int base = Primes[baseIndex];
    // We have to stop once reversedDigits is >= limit since otherwise the
    // next digit of |a| may cause reversedDigits to overflow.
    uint64_t limit = ~0ull / base - base;
    Float invBase = (Float)1 / (Float)base, invBaseM = 1;
    uint64_t reversedDigits = 0;
    while (a && reversedDigits < limit) {
        // Extract least significant digit from _a_ and update _reversedDigits_
        uint64_t next = a / base;
        uint64_t digit = a - next * base;
        reversedDigits = reversedDigits * base + digit;
        invBaseM *= invBase;
        a = next;
    }
    return std::min(reversedDigits * invBaseM, OneMinusEpsilon);
}

PBRT_CPU_GPU inline uint64_t InverseRadicalInverse(uint64_t inverse, int base,
                                                   int nDigits) {
    uint64_t index = 0;
    for (int i = 0; i < nDigits; ++i) {
        uint64_t digit = inverse % base;
        inverse /= base;
        index = index * base + digit;
    }
    return index;
}

PBRT_CPU_GPU inline Float ScrambledRadicalInverse(int baseIndex, uint64_t a,
                                                  const DigitPermutation &perm) {
    unsigned int base = Primes[baseIndex];
    DCHECK_EQ((int)base, perm.Base());
    if (perm.TailSafe() && (a >> 63) == 0) {
        if (a == 0)
            return std::min(perm.InvBaseN() * perm.ZeroTail(0), OneMinusEpsilon);
        uint64_t reversedDigits = 0;
        int digitIndex = 0;
        int nDigits = perm.NDigits();
        uint64_t mult = perm.DivMult();
        int shift = perm.DivShift();
        if (mult == 0) {
            uint64_t mask = (uint64_t(1) << shift) - 1;
            while (a && digitIndex < nDigits) {
                int digitValue = int(a & mask);
                reversedDigits =
                    (reversedDigits << shift) + perm.Permute(digitIndex, digitValue);
                a >>= shift;
                ++digitIndex;
            }
        } else {
            while (a && digitIndex < nDigits) {
                uint64_t next = MulHi64(a, mult) >> shift;
                int digitValue = int(a - next * base);
                reversedDigits =
                    reversedDigits * base + perm.Permute(digitIndex, digitValue);
                a = next;
                ++digitIndex;
            }
        }
        if (digitIndex < nDigits)
            reversedDigits =
                reversedDigits * perm.BasePowRem(digitIndex) + perm.ZeroTail(digitIndex);
        return std::min(perm.InvBaseN() * reversedDigits, OneMinusEpsilon);
    }

    // We have to stop once reversedDigits is >= limit since otherwise the
    // next digit of |a| may cause reversedDigits to overflow.
    uint64_t limit = ~0ull / base - base;
    Float invBase = (Float)1 / (Float)base, invBaseM = 1;
    uint64_t reversedDigits = 0;
    int digitIndex = 0;
    while (1 - (base - 1) * invBaseM < 1 && reversedDigits < limit) {
        // Permute least significant digit from _a_ and update _reversedDigits_
        uint64_t next = a / base;
        int digitValue = a - next * base;
        reversedDigits = reversedDigits * base + perm.Permute(digitIndex, digitValue);
        invBaseM *= invBase;
        ++digitIndex;
        a = next;
    }
    return std::min(invBaseM * reversedDigits, OneMinusEpsilon);
}

PBRT_CPU_GPU inline Float OwenScrambledRadicalInverse(int baseIndex, uint64_t a,
                                                      uint32_t hash) {
    unsigned int base = Primes[baseIndex];
    // We have to stop once reversedDigits is >= limit since otherwise the
    // next digit of |a| may cause reversedDigits to overflow.
    uint64_t limit = ~0ull / base - base;
    Float invBase = (Float)1 / (Float)base, invBaseM = 1;
    uint64_t reversedDigits = 0;
    int digitIndex = 0;
    while (1 - invBaseM < 1 && reversedDigits < limit) {
        // Compute Owen-scrambled digit for _digitIndex_
        uint64_t next = a / base;
        int digitValue = a - next * base;
        uint32_t digitHash = MixBits(hash ^ reversedDigits);
        digitValue = PermutationElement(digitValue, base, digitHash);
        reversedDigits = reversedDigits * base + digitValue;
        invBaseM *= invBase;
        ++digitIndex;
        a = next;
    }
    return std::min(invBaseM * reversedDigits, OneMinusEpsilon);
}

PBRT_CPU_GPU inline uint32_t MultiplyGenerator(pstd::span<const uint32_t> C, uint32_t a) {
    uint32_t v = 0;
    for (int i = 0; a != 0; ++i, a >>= 1)
        if (a & 1)
            v ^= C[i];
    return v;
}

// Bit-exact O(1) reversed-bit Sobol dim 1 transform (period-32 Sierpinski/SOS mod 2)
PBRT_CPU_GPU inline uint32_t SobolDim1Reversed(uint64_t a) {
    uint32_t u = uint32_t(a) ^ uint32_t(a >> 32);
    u ^= (u >> 1) & 0x55555555u;
    u ^= (u >> 2) & 0x33333333u;
    u ^= (u >> 4) & 0x0f0f0f0fu;
    u ^= (u >> 8) & 0x00ff00ffu;
    u ^= (u >> 16);
    return u;
}

template <typename R>
PBRT_CPU_GPU inline Float SobolSample(int64_t a, int dimension, R randomizer) {
    DCHECK_LT(dimension, NSobolDimensions);
    DCHECK(a >= 0 && a < (1ull << SobolMatrixSize));
    // Compute initial Sobol\+$'$ sample _v_ using generator matrices
    uint32_t v = 0;
#ifndef PBRT_IS_GPU_CODE
    if (dimension == 0) {
        v = ReverseBits32(uint32_t(a));
    } else if (dimension == 1) {
        v = ReverseBits32(SobolDim1Reversed(uint64_t(a)));
    } else {
        const uint32_t *m = &SobolMatrices32[dimension * SobolMatrixSize];
        uint64_t ua = uint64_t(a);
        while (ua != 0) {
            v ^= m[CountTrailingZeros64(ua)];
            ua &= ua - 1;
        }
    }
#else
    for (int i = dimension * SobolMatrixSize; a != 0; a >>= 1, i++)
        if (a & 1)
            v ^= SobolMatrices32[i];
#endif

    // Randomize Sobol\+$'$ sample and return floating-point value
    v = randomizer(v);
    return std::min<Float>(v * Float(0x1p-32), OneMinusEpsilon);
}

PBRT_CPU_GPU inline Float BlueNoiseSample(Point2i p, int instance) {
    auto HashPerm = [&](uint64_t index) -> int {
        return uint32_t(MixBits(index ^ (0x55555555 * instance)) >> 24) % 24;
    };

    int nBase4Digits = 8;  // Log2Int(256)
    p.x &= 255;
    p.y &= 255;
    uint64_t mortonIndex = EncodeMorton2(p.x, p.y);

    static const uint8_t permutations[24][4] = {
        {0, 1, 2, 3}, {0, 1, 3, 2}, {0, 2, 1, 3}, {0, 2, 3, 1}, {0, 3, 2, 1},
        {0, 3, 1, 2}, {1, 0, 2, 3}, {1, 0, 3, 2}, {1, 2, 0, 3}, {1, 2, 3, 0},
        {1, 3, 2, 0}, {1, 3, 0, 2}, {2, 1, 0, 3}, {2, 1, 3, 0}, {2, 0, 1, 3},
        {2, 0, 3, 1}, {2, 3, 0, 1}, {2, 3, 1, 0}, {3, 1, 2, 0}, {3, 1, 0, 2},
        {3, 2, 1, 0}, {3, 2, 0, 1}, {3, 0, 2, 1}, {3, 0, 1, 2}};

    uint32_t sampleIndex = 0;
    for (int i = nBase4Digits - 1; i >= 0; --i) {
        int digitShift = 2 * i;
        int digit = (mortonIndex >> digitShift) & 3;
        int p = HashPerm(mortonIndex >> (digitShift + 2));
        digit = permutations[p][digit];
        sampleIndex |= digit << digitShift;
    }

    return ReverseBits32(sampleIndex) * Float(0x1p-32);
}

// BinaryPermuteScrambler Definition
struct BinaryPermuteScrambler {
    PBRT_CPU_GPU
    BinaryPermuteScrambler(uint32_t perm) : permutation(perm) {}
    PBRT_CPU_GPU
    uint32_t operator()(uint32_t v) const { return permutation ^ v; }
    uint32_t permutation;
};

// FastOwenScrambler Definition
struct FastOwenScrambler {
    PBRT_CPU_GPU
    FastOwenScrambler(uint32_t seed) : seed(seed) {}
    // FastOwenScrambler Public Methods
    PBRT_CPU_GPU
    uint32_t ApplyToReversed(uint32_t v) const {
        v ^= v * 0x3d20adea;
        v += seed;
        v *= (seed >> 16) | 1;
        v ^= v * 0x05526c56;
        v ^= v * 0x53a22864;
        return ReverseBits32(v);
    }
    PBRT_CPU_GPU
    uint32_t operator()(uint32_t v) const {
        return ApplyToReversed(ReverseBits32(v));
    }

    uint32_t seed;
};

#ifdef PBRT_SIMD_SOBOL
// Bit reversal distributes over XOR. Store the transposed directions already
// reversed, so the first reversal of the Owen permutation costs nothing.
struct alignas(32) SobolDirections8 {
    uint32_t matrix[NSobolDimensions / 8][SobolMatrixSize][8];
    uint32_t zeroSeeds[NSobolDimensions];
    SobolDirections8() {
        for (int d = 0; d < NSobolDimensions; ++d) {
            zeroSeeds[d] = Hash(d, 0);
            for (int b = 0; b < SobolMatrixSize; ++b)
                matrix[d / 8][b][d % 8] =
                    ReverseBits32(SobolMatrices32[d * SobolMatrixSize + b]);
        }
    }
};

inline __m256i FastOwen8(__m256i v, __m256i seed) {
    auto mix = [](__m256i x, int k) {
        return _mm256_xor_si256(x, _mm256_mullo_epi32(x, _mm256_set1_epi32(k)));
    };
    v = _mm256_add_epi32(mix(v, 0x3d20adea), seed);
    v = _mm256_mullo_epi32(v, _mm256_or_si256(_mm256_srli_epi32(seed, 16),
                                               _mm256_set1_epi32(1)));
    v = mix(mix(v, 0x05526c56), 0x53a22864);

    // Reverse nibbles with a pair of lookups, then reverse bytes per lane.
    const __m256i rev = _mm256_broadcastsi128_si256(
        _mm_setr_epi8(0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15));
    const __m256i mask = _mm256_set1_epi8(15);
    __m256i lo = _mm256_shuffle_epi8(rev, _mm256_and_si256(v, mask));
    __m256i hi = _mm256_shuffle_epi8(rev, _mm256_and_si256(_mm256_srli_epi16(v, 4), mask));
    return _mm256_shuffle_epi8(_mm256_or_si256(_mm256_slli_epi16(lo, 4), hi),
                               _mm256_setr_epi32(0x00010203, 0x04050607, 0x08090a0b,
                                                 0x0c0d0e0f, 0x00010203, 0x04050607,
                                                 0x08090a0b, 0x0c0d0e0f));
}

inline void SobolSample8(uint64_t index, int block, int seed, uint32_t result[8]) {
    static const SobolDirections8 dirs;
    DCHECK_LT(index, 1ull << SobolMatrixSize);
    DCHECK_LT(block, NSobolDimensions / 8);
    __m256i v = _mm256_setzero_si256();
    for (; index; index &= index - 1) {
        const auto *row = dirs.matrix[block][CountTrailingZeros64(index)];
        v = _mm256_xor_si256(v, _mm256_load_si256((const __m256i *)row));
    }
    alignas(32) uint32_t hashes[8];
    const uint32_t *seeds = dirs.zeroSeeds + 8 * block;
    if (seed != 0) {
        for (int i = 0; i < 8; ++i)
            hashes[i] = Hash(8 * block + i, seed);
        seeds = hashes;
    }
    _mm256_storeu_si256((__m256i *)result, FastOwen8(v, _mm256_load_si256((const __m256i *)seeds)));
}
#endif

// OwenScrambler Definition
struct OwenScrambler {
    PBRT_CPU_GPU
    OwenScrambler(uint32_t seed) : seed(seed) {}
    // OwenScrambler Public Methods
    PBRT_CPU_GPU
    uint32_t operator()(uint32_t v) const {
        if (seed & 1)
            v ^= 1u << 31;
        for (int b = 1; b < 32; ++b) {
            // Apply Owen scrambling to binary digit _b_ in _v_
            uint32_t mask = (~0u) << (32 - b);
            if ((uint32_t)MixBits((v & mask) ^ seed) & (1u << b))
                v ^= 1u << (31 - b);
        }
        return v;
    }

    uint32_t seed;
};

// RandomizeStrategy Definition
enum class RandomizeStrategy { None, PermuteDigits, FastOwen, Owen };

std::string ToString(RandomizeStrategy r);

PBRT_CPU_GPU
inline uint64_t SobolIntervalToIndex(uint32_t m, uint64_t frame, Point2i p) {
    if (m == 0)
        return frame;

    const uint32_t m2 = m << 1;
    uint64_t index = uint64_t(frame) << m2;

    uint64_t delta = 0;
    while (frame != 0) {
        int c = CountTrailingZeros64(frame);
        delta ^= VdCSobolMatrices[m - 1][c];
        frame &= frame - 1;
    }

    // flipped b
    uint64_t b = (((uint64_t)((uint32_t)p.x) << m) | ((uint32_t)p.y)) ^ delta;

    while (b != 0) {
        int c = CountTrailingZeros64(b);
        index ^= VdCSobolMatricesInv[m - 1][c];
        b &= b - 1;
    }

    return index;
}

}  // namespace pbrt

#endif  // PBRT_UTIL_LOWDISCREPANCY_H
