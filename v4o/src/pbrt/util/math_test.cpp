// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <gtest/gtest.h>
#include <pbrt/util/cpumath.h>
#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>

#include <pbrt/pbrt.h>
#include <pbrt/util/float.h>
#include <pbrt/util/math.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/spectrum.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/vecmath.h>

#include <vector>

using namespace pbrt;

TEST(Pow2, Basics) {
    for (int i = 0; i < 32; ++i) {
        uint32_t ui = 1u << i;
        EXPECT_EQ(true, IsPowerOf2(ui));
        if (ui > 1) {
            EXPECT_EQ(false, IsPowerOf2(ui + 1));
        }
        if (ui > 2) {
            EXPECT_EQ(false, IsPowerOf2(ui - 1));
        }
    }
}

TEST(RoundUpPow2, Basics) {
    EXPECT_EQ(RoundUpPow2(7), 8);
    for (int i = 1; i < (1 << 24); ++i)
        if (IsPowerOf2(i))
            EXPECT_EQ(RoundUpPow2(i), i);
        else
            EXPECT_EQ(RoundUpPow2(i), 1 << (Log2Int(i) + 1));

    for (int64_t i = 1; i < (1 << 24); ++i)
        if (IsPowerOf2(i))
            EXPECT_EQ(RoundUpPow2(i), i);
        else
            EXPECT_EQ(RoundUpPow2(i), 1 << (Log2Int(i) + 1));

    for (int i = 0; i < 30; ++i) {
        int v = 1 << i;
        EXPECT_EQ(RoundUpPow2(v), v);
        if (v > 2) {
            EXPECT_EQ(RoundUpPow2(v - 1), v);
        }
        EXPECT_EQ(RoundUpPow2(v + 1), 2 * v);
    }

    for (int i = 0; i < 62; ++i) {
        int64_t v = 1ll << i;
        EXPECT_EQ(RoundUpPow2(v), v);
        if (v > 2) {
            EXPECT_EQ(RoundUpPow2(v - 1), v);
        }
        EXPECT_EQ(RoundUpPow2(v + 1), 2 * v);
    }
}

TEST(Morton2, Basics) {
    uint16_t x = 0b01010111, y = 0b11000101;
    uint32_t m = EncodeMorton2(x, y);
    EXPECT_EQ(m, 0b1011000100110111);

#if 0
    for (int x = 0; x <= 65535; ++x)
        for (int y = 0; y <= 65535; ++y) {
            uint32_t m = EncodeMorton2(x, y);
            uint16_t xp, yp;
            DecodeMorton2(m, &xp, &yp);

            EXPECT_EQ(x, xp);
            EXPECT_EQ(y, yp);
        }
#endif

    RNG rng(12351);
    for (int i = 0; i < 100000; ++i) {
        uint32_t x = rng.Uniform<uint32_t>();
        uint32_t y = rng.Uniform<uint32_t>();
        uint64_t m = EncodeMorton2(x, y);

        uint32_t xp, yp;
        DecodeMorton2(m, &xp, &yp);
        EXPECT_EQ(x, xp);
        EXPECT_EQ(y, yp);
    }
}

TEST(Math, Pow) {
    EXPECT_EQ(Pow<0>(2.f), 1 << 0);
    EXPECT_EQ(Pow<1>(2.f), 1 << 1);
    EXPECT_EQ(Pow<2>(2.f), 1 << 2);
    // Test remainder of pow template powers to 29
    EXPECT_EQ(Pow<3>(2.f), 1 << 3);
    EXPECT_EQ(Pow<4>(2.f), 1 << 4);
    EXPECT_EQ(Pow<5>(2.f), 1 << 5);
    EXPECT_EQ(Pow<6>(2.f), 1 << 6);
    EXPECT_EQ(Pow<7>(2.f), 1 << 7);
    EXPECT_EQ(Pow<8>(2.f), 1 << 8);
    EXPECT_EQ(Pow<9>(2.f), 1 << 9);
    EXPECT_EQ(Pow<10>(2.f), 1 << 10);
    EXPECT_EQ(Pow<11>(2.f), 1 << 11);
    EXPECT_EQ(Pow<12>(2.f), 1 << 12);
    EXPECT_EQ(Pow<13>(2.f), 1 << 13);
    EXPECT_EQ(Pow<14>(2.f), 1 << 14);
    EXPECT_EQ(Pow<15>(2.f), 1 << 15);
    EXPECT_EQ(Pow<16>(2.f), 1 << 16);
    EXPECT_EQ(Pow<17>(2.f), 1 << 17);
    EXPECT_EQ(Pow<18>(2.f), 1 << 18);
    EXPECT_EQ(Pow<19>(2.f), 1 << 19);
    EXPECT_EQ(Pow<20>(2.f), 1 << 20);
    EXPECT_EQ(Pow<21>(2.f), 1 << 21);
    EXPECT_EQ(Pow<22>(2.f), 1 << 22);
    EXPECT_EQ(Pow<23>(2.f), 1 << 23);
    EXPECT_EQ(Pow<24>(2.f), 1 << 24);
    EXPECT_EQ(Pow<25>(2.f), 1 << 25);
    EXPECT_EQ(Pow<26>(2.f), 1 << 26);
    EXPECT_EQ(Pow<27>(2.f), 1 << 27);
    EXPECT_EQ(Pow<28>(2.f), 1 << 28);
    EXPECT_EQ(Pow<29>(2.f), 1 << 29);
}

TEST(Math, NewtonBisection) {
    EXPECT_FLOAT_EQ(1, NewtonBisection(0, 10, [](Float x) -> std::pair<Float, Float> {
                        return {Float(-1 + x), Float(1)};
                    }));
    EXPECT_FLOAT_EQ(Pi / 2, NewtonBisection(0, 2, [](Float x) -> std::pair<Float, Float> {
                        return {std::cos(x), -std::sin(x)};
                    }));

    // The derivative is a lie--pointing in the wrong direction, even--but
    // it should still work.
    Float bad = NewtonBisection(0, 2, [](Float x) -> std::pair<Float, Float> {
        return {std::cos(x), 10 * std::sin(x)};
    });
    EXPECT_LT(std::abs(Pi / 2 - bad), 1e-5);

    // Multiple zeros in the domain; make sure we find one.
    Float zero = NewtonBisection(.1, 10.1, [](Float x) -> std::pair<Float, Float> {
        return {std::sin(x), std::cos(x)};
    });
    EXPECT_LT(std::abs(std::sin(zero)), 1e-6);

    // Ill-behaved function with derivatives that go to infinity (and also
    // multiple zeros).
    auto f = [](Float x) -> std::pair<Float, Float> {
        return {std::pow(Sqr(std::sin(x)), .05) - 0.3,
                0.1 * std::cos(x) * std::sin(x) / std::pow(Sqr(std::sin(x)), 0.95)};
    };
    zero = NewtonBisection(.01, 9.42477798, f);
    // Extra slop for a messy function.
    EXPECT_LT(std::abs(f(zero).first), 1e-2);
}

TEST(Math, EvaluatePolynomial) {
    EXPECT_EQ(4, EvaluatePolynomial(100, 4));
    EXPECT_EQ(10, EvaluatePolynomial(2, 4, 3));

    EXPECT_EQ(1.5 + 2.75 * .5 - 4.25 * Pow<2>(.5) + 15.125 * Pow<3>(.5),
              EvaluatePolynomial(.5, 1.5, 2.75, -4.25, 15.125));
}

TEST(Math, CompensatedSum) {
    // In order of decreasing accuracy...
    CompensatedSum<double> kahanSumD;
    long double ldSum = 0;  // note: is plain old double with MSVC
    double doubleSum = 0;
    CompensatedSum<float> kahanSumF;
    float floatSum = 0;

    RNG rng;
    for (int i = 0; i < 16 * 1024 * 1024; ++i) {
        // Hard to sum accurately since the values span many magnitudes.
        float v = std::exp(Lerp(rng.Uniform<Float>(), -5, 20));
        ldSum += v;
        kahanSumD += v;
        doubleSum += v;
        kahanSumF += v;
        floatSum += v;
    }

    int64_t kahanDBits = FloatToBits(double(kahanSumD));
    int64_t ldBits = FloatToBits(double(ldSum));
    int64_t doubleBits = FloatToBits(doubleSum);
    int64_t kahanFBits = FloatToBits(double(float(kahanSumF)));
    int64_t floatBits = FloatToBits(double(floatSum));

    int64_t ldErrorUlps = std::abs(ldBits - kahanDBits);
    int64_t doubleErrorUlps = std::abs(doubleBits - kahanDBits);
    int64_t kahanFErrorUlps = std::abs(kahanFBits - kahanDBits);
    int64_t floatErrorUlps = std::abs(floatBits - kahanDBits);

    // Expect each to be much more accurate than the one before it.
    if (sizeof(long double) > sizeof(double)) {
        EXPECT_LT(ldErrorUlps * 10000, doubleErrorUlps);
    }
    // Less slop between double and Kahan with floats.
    EXPECT_LT(doubleErrorUlps * 1000, kahanFErrorUlps);
    EXPECT_LT(kahanFErrorUlps * 10000, floatErrorUlps);
}

TEST(Log2Int, Basics) {
    for (int i = 0; i < 32; ++i) {
        uint32_t ui = 1u << i;
        EXPECT_EQ(i, Log2Int(ui));
        EXPECT_EQ(i, Log2Int((uint64_t)ui));
    }

    for (int i = 1; i < 31; ++i) {
        uint32_t ui = 1u << i;
        EXPECT_EQ(i, Log2Int(ui + 1));
        EXPECT_EQ(i, Log2Int((uint64_t)(ui + 1)));
    }

    for (int i = 0; i < 64; ++i) {
        uint64_t ui = 1ull << i;
        EXPECT_EQ(i, Log2Int(ui));
    }

    for (int i = 1; i < 64; ++i) {
        uint64_t ui = 1ull << i;
        EXPECT_EQ(i, Log2Int(ui + 1));
    }

    // Exact powers of two
    for (int i = 120; i >= -120; --i)
        EXPECT_EQ(i, Log2Int(float(std::pow(2.f, i))));
    for (int i = 120; i >= -120; --i)
        EXPECT_EQ(i, Log2Int(double(std::pow(2., i))));

    // Specifically exercise round to nearest even stuff for the Float version
    for (int i = -31; i < 31; ++i) {
        float vlow = std::pow(2, i + 0.499f);
        EXPECT_EQ(i, Log2Int(vlow));
        float vhigh = std::pow(2, i + 0.501f);
        EXPECT_EQ(i + 1, Log2Int(vhigh));
    }
    for (int i = -31; i < 31; ++i) {
        double vlow = pow(2., i + 0.4999999);
        EXPECT_EQ(i, Log2Int(vlow));
        double vhigh = pow(2., i + 0.5000001);
        EXPECT_EQ(i + 1, Log2Int(vhigh));
    }
}

TEST(Log4Int, Basics) {
    EXPECT_EQ(0, Log4Int(1));
    EXPECT_EQ(1, Log4Int(4));
    EXPECT_EQ(2, Log4Int(16));
    EXPECT_EQ(3, Log4Int(64));

    int log4 = 0, next = 4;
    for (int v = 1; v < 16385; ++v) {
        if (v == next) {
            ++log4;
            next *= 4;
        }
        EXPECT_EQ(log4, Log4Int(v));
    }
}

TEST(Pow4, Basics) {
    for (int i = 0; i < 12; ++i) {
        int p4 = 1 << (2 * i);
        EXPECT_TRUE(IsPowerOf4(p4));
        EXPECT_EQ(p4, RoundUpPow4(p4));
        if (i > 0) {
            EXPECT_EQ(p4, RoundUpPow4(p4 - 1));
        }
        EXPECT_EQ(p4 * 4, RoundUpPow4(p4 + 1));
    }
}

template <typename T>
static void CheckPow4Boundaries() {
    constexpr int last = (std::numeric_limits<T>::digits - 1) / 2;
    volatile T zero = 0;
    EXPECT_FALSE(IsPowerOf4(zero));
    if constexpr (std::numeric_limits<T>::is_signed) {
        volatile T negative = -4;
        EXPECT_FALSE(IsPowerOf4(negative));
    }
    T power = 1;
    for (int exponent = 0; exponent <= last; ++exponent) {
        // Force runtime inputs, independent of constant folding of shifts.
        volatile T source = power;
        T value = source;
        EXPECT_EQ(2 * exponent, Log2Int(value));
        EXPECT_EQ(exponent, Log4Int(value));
        EXPECT_TRUE(IsPowerOf4(value));
        EXPECT_EQ(power, RoundUpPow4(value));

        if (exponent > 0) {
            T below = value - 1;
            EXPECT_FALSE(IsPowerOf4(below));
            EXPECT_EQ(exponent - 1, Log4Int(below));
            EXPECT_EQ(power, RoundUpPow4(below));
        }
        T above = value + 1;
        EXPECT_FALSE(IsPowerOf4(above));
        EXPECT_EQ(exponent, Log4Int(above));
        if (exponent < last) {
            power *= 4;
            EXPECT_EQ(power, RoundUpPow4(above));
        }
    }
}

TEST(Pow4, SignedAndUnsignedBoundaries) {
    CheckPow4Boundaries<int32_t>();
    CheckPow4Boundaries<uint32_t>();
    CheckPow4Boundaries<int64_t>();
    CheckPow4Boundaries<uint64_t>();
}

TEST(NextPrime, Basics) {
    EXPECT_EQ(3, NextPrime(2));
    EXPECT_EQ(11, NextPrime(10));
    EXPECT_EQ(37, NextPrime(32));
    EXPECT_EQ(37, NextPrime(37));

    auto isPrime = [](int x) {
        if ((x & 1) == 0)
            return false;
        for (int i = 3; i < std::sqrt(x) + 1; i += 3) {
            if ((x % i) == 0)
                return false;
        }
        return true;
    };

    for (int n = 3; n < 8000; n += 3) {
        if (isPrime(n)) {
            EXPECT_EQ(n, NextPrime(n));
        } else {
            int np = NextPrime(n);
            EXPECT_TRUE(isPrime(np));
        }
    }
}

TEST(Math, ErfInv) {
    float xvl[] = {0., 0.1125, 0.25, .753, 1.521, 2.5115};
    for (float x : xvl) {
        Float e = std::erf(x);
        if (e < 1) {
            Float ei = ErfInv(e);
            if (x == 0)
                EXPECT_EQ(0, ei);
            else {
                Float err = std::abs(ei - x) / x;
                EXPECT_LT(err, 1e-4) << x << " erf " << e << " inv " << ei;
            }
        }
    }
}

#ifndef PBRT_FLOAT_AS_DOUBLE
// The next two expect a higher-precision option to verify with.
TEST(Math, DifferenceOfProducts) {
    for (int i = 0; i < 100000; ++i) {
        RNG rng(i);
        auto r = [&rng]() {
            Float logu = Lerp(rng.Uniform<Float>(), -8, 8);
            return std::pow(10, logu);
        };
        Float a = r(), b = r(), c = r(), d = r();
        Float sign = rng.Uniform<Float>() < 0.5 ? -1 : 1;
        b *= sign;
        c *= sign;
        Float dp = DifferenceOfProducts(a, b, c, d);
        Float dp2 = FMA(double(a), double(b), -double(c) * double(d));
        Float err = std::abs(dp - dp2);
        Float ulp = NextFloatUp(std::abs(dp2)) - std::abs(dp2);
        EXPECT_LT(err, 2 * ulp);
    }
}

TEST(Math, SumOfProducts) {
    for (int i = 0; i < 100000; ++i) {
        RNG rng(i);
        auto r = [&rng]() {
            Float logu = Lerp(rng.Uniform<Float>(), -8, 8);
            return std::pow(10, logu);
        };
        // Make sure mixed signs...
        Float a = r(), b = r(), c = r(), d = -r();
        Float sign = rng.Uniform<Float>() < 0.5 ? -1 : 1;
        b *= sign;
        c *= sign;
        Float sp = SumOfProducts(a, b, c, d);
        Float sp2 = FMA(double(a), double(b), double(c) * double(d));
        Float err = std::abs(sp - sp2);
        Float ulp = NextFloatUp(std::abs(sp2)) - std::abs(sp2);
        EXPECT_LT(err, 2 * ulp);
    }
}
#endif  // !PBRT_FLOAT_AS_DOUBLE

namespace tested_math = pbrt::math;
#include "../../../../data/math/cpu/cpu_math_tests.inc"

TEST(Math, GaussianIntegral) {
    Float muSigma[][2] = {{0, 1}, {0, 2}, {0, .1}, {1, 2}, {-2, 1}};
    for (int i = 0; i < sizeof(muSigma) / sizeof(muSigma[0]); ++i) {
        RNG rng;
        for (int j = 0; j < 5; ++j) {
            Float x0 = -5 + 10 * rng.Uniform<Float>();
            Float x1 = -5 + 10 * rng.Uniform<Float>();
            if (x0 > x1)
                pstd::swap(x0, x1);

            Float mu = muSigma[i][0], sigma = muSigma[i][1];
            Float sum = 0;
            int n = 8192;
            for (int k = 0; k < n; ++k) {
                Float u = (k + rng.Uniform<Float>()) / n;
                Float x = Lerp(u, x0, x1);
                sum += Gaussian(x, mu, sigma);
            }
            Float est = (x1 - x0) * sum / n;

            auto compareFloats = [](Float ref, Float v) {
                if (std::abs(ref) < 1e-4)
                    return std::abs(ref - v) < 1e-5;
                return std::abs((ref - v) / ref) < 1e-3;
            };
            Float in = GaussianIntegral(x0, x1, mu, sigma);
            EXPECT_TRUE(compareFloats(est, in)) << est << " vs " << in;
        }
    }
}

TEST(SquareMatrix, Basics2) {
    SquareMatrix<2> m2;

    EXPECT_TRUE(m2.IsIdentity());

    EXPECT_EQ(m2, SquareMatrix<2>(1, 0, 0, 1));
    EXPECT_NE(m2, SquareMatrix<2>(0, 1, 1, 0));

    EXPECT_EQ(SquareMatrix<2>(2, 0, 0, -1), SquareMatrix<2>::Diag(2, -1));

    SquareMatrix<2> m(1, 2, 3, 4);
    EXPECT_FALSE(m.IsIdentity());
    SquareMatrix<2> mt(1, 3, 2, 4);
    EXPECT_EQ(Transpose(m), mt);

    pstd::array<Float, 2> v{1, -2};
    pstd::array<Float, 2> vt = m * v;
    EXPECT_EQ(1 - 2 * 2, vt[0]);
    EXPECT_EQ(3 - 4 * 2, vt[1]);

    Vector2f v2(1, -2);
    Vector2f v2t = m * v2;
    EXPECT_EQ(1 - 2 * 2, v2t[0]);
    EXPECT_EQ(3 - 4 * 2, v2t[1]);

    pstd::optional<SquareMatrix<2>> inv = Inverse(m2);
    EXPECT_TRUE(inv.has_value());
    EXPECT_EQ(m2, *inv);

    SquareMatrix<2> ms(2, 4, -4, 8);
    inv = Inverse(ms);
    EXPECT_TRUE(inv.has_value());
    EXPECT_EQ(SquareMatrix<2>(1. / 4., -1. / 8., 1. / 8., 1. / 16.), *inv);

    SquareMatrix<2> degen(0, 0, 2, 0);
    inv = Inverse(degen);
    EXPECT_FALSE(inv.has_value());
}

TEST(SquareMatrix, Basics3) {
    SquareMatrix<3> m3;
    EXPECT_TRUE(m3.IsIdentity());

    EXPECT_EQ(m3, SquareMatrix<3>(1, 0, 0, 0, 1, 0, 0, 0, 1));
    EXPECT_NE(m3, SquareMatrix<3>(0, 1, 0, 0, 1, 0, 0, 0, 1));

    EXPECT_EQ(SquareMatrix<3>(2, 0, 0, 0, -1, 0, 0, 0, 3),
              SquareMatrix<3>::Diag(2, -1, 3));

    SquareMatrix<3> m(1, 2, 3, 4, 5, 6, 7, 8, 9);
    EXPECT_FALSE(m.IsIdentity());
    SquareMatrix<3> mt(1, 4, 7, 2, 5, 8, 3, 6, 9);
    EXPECT_EQ(Transpose(m), mt);

    pstd::array<Float, 3> v{1, -2, 4};
    pstd::array<Float, 3> vt = m * v;
    EXPECT_EQ(1 - 4 + 12, vt[0]);
    EXPECT_EQ(4 - 10 + 24, vt[1]);
    EXPECT_EQ(7 - 16 + 36, vt[2]);

    Vector3f v3(1, -2, 4);
    Vector3f v3t = m * v3;
    EXPECT_EQ(1 - 4 + 12, v3t[0]);
    EXPECT_EQ(4 - 10 + 24, v3t[1]);
    EXPECT_EQ(7 - 16 + 36, v3t[2]);

    pstd::optional<SquareMatrix<3>> inv = Inverse(m3);
    EXPECT_TRUE(inv.has_value());
    EXPECT_EQ(m3, *inv);

    SquareMatrix<3> ms(2, 0, 0, 0, 4, 0, 0, 0, -1);
    inv = Inverse(ms);
    EXPECT_TRUE(inv.has_value());
    EXPECT_EQ(SquareMatrix<3>(0.5, 0, 0, 0, .25, 0, 0, 0, -1), *inv);

    SquareMatrix<3> degen(0, 0, 2, 0, 0, 0, 1, 1, 1);
    inv = Inverse(degen);
    EXPECT_FALSE(inv.has_value());
}

TEST(SquareMatrix, Basics4) {
    SquareMatrix<4> m4;
    EXPECT_TRUE(m4.IsIdentity());

    EXPECT_EQ(m4, SquareMatrix<4>(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1));
    EXPECT_NE(m4, SquareMatrix<4>(0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0));

    SquareMatrix<4> diag(8, 0, 0, 0, 0, 2, 0, 0, 0, 0, 1, 0, 0, 0, 0, .5);
    EXPECT_EQ(diag, SquareMatrix<4>::Diag(8, 2, 1, .5));

    SquareMatrix<4> m(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16);
    EXPECT_FALSE(m.IsIdentity());
    SquareMatrix<4> mt(1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15, 4, 8, 12, 16);
    EXPECT_EQ(Transpose(m), mt);

    pstd::optional<SquareMatrix<4>> inv = Inverse(m4);
    EXPECT_TRUE(inv.has_value());
    EXPECT_EQ(m4, *inv);

    inv = Inverse(diag);
    EXPECT_TRUE(inv.has_value());
    EXPECT_EQ(SquareMatrix<4>::Diag(.125, .5, 1, 2), *inv);

    SquareMatrix<4> degen(2, 0, 0, 0, 0, 4, 0, 0, 0, -3, 0, 1, 0, 0, 0, 0);
    inv = Inverse(degen);
    EXPECT_FALSE(inv.has_value());
}

template <int N>
static SquareMatrix<N> randomMatrix(RNG &rng) {
    SquareMatrix<N> m;
    for (int i = 0; i < N; ++i)
        for (int j = 0; j < N; ++j)
            m[i][j] = -10 + 20 * rng.Uniform<Float>();
    return m;
}

TEST(SquareMatrix, Inverse) {
    auto equal = [](Float a, Float b, Float tol = 1e-4) {
        if (std::abs(a) < 1e-5 || std::abs(b) < 1e-5)
            return std::abs(a) - std::abs(b) < tol;
        return (std::abs(a) - std::abs(b)) / ((std::abs(a) + std::abs(b)) / 2) < tol;
    };

    int nFail = 0;
    int nIters = 1000;
    {
        constexpr int N = 2;
        for (int i = 0; i < nIters; ++i) {
            RNG rng(i);
            SquareMatrix<N> m = randomMatrix<N>(rng);
            pstd::optional<SquareMatrix<N>> inv = Inverse(m);
            if (!inv) {
                ++nFail;
                continue;
            }
            SquareMatrix<N> id = m * *inv;

            for (int j = 0; j < N; ++j)
                for (int k = 0; k < N; ++k) {
                    if (j == k)
                        EXPECT_TRUE(equal(id[j][k], 1))
                            << m << ", inv " << *inv << " prod " << id;
                    else
                        EXPECT_LT(std::abs(id[j][k]), 1e-4)
                            << m << ", inv " << *inv << " prod " << id;
                }
        }
    }
    {
        constexpr int N = 3;
        for (int i = 0; i < nIters; ++i) {
            RNG rng(i);
            SquareMatrix<N> m = randomMatrix<N>(rng);
            pstd::optional<SquareMatrix<N>> inv = Inverse(m);
            if (!inv) {
                ++nFail;
                continue;
            }
            SquareMatrix<N> id = m * *inv;

            for (int j = 0; j < N; ++j)
                for (int k = 0; k < N; ++k) {
                    if (j == k)
                        EXPECT_TRUE(equal(id[j][k], 1))
                            << m << ", inv " << *inv << " prod " << id;
                    else
                        EXPECT_LT(std::abs(id[j][k]), 1e-4)
                            << m << ", inv " << *inv << " prod " << id;
                }
        }
    }
    {
        constexpr int N = 4;
        for (int i = 0; i < nIters; ++i) {
            RNG rng(i);
            SquareMatrix<N> m = randomMatrix<N>(rng);
            pstd::optional<SquareMatrix<N>> inv = Inverse(m);
            if (!inv) {
                ++nFail;
                continue;
            }
            SquareMatrix<N> id = m * *inv;

            for (int j = 0; j < N; ++j)
                for (int k = 0; k < N; ++k) {
                    if (j == k)
                        EXPECT_TRUE(equal(id[j][k], 1))
                            << m << ", inv " << *inv << " prod " << id;
                    else
                        EXPECT_LT(std::abs(id[j][k]), 1e-4)
                            << m << ", inv " << *inv << " prod " << id;
                }
        }
    }

    EXPECT_LT(nFail, 3);
}

TEST(FindInterval, Basics) {
    std::vector<float> a{0, 1, 2, 3, 4, 5, 6, 7, 8, 9};

    // Check clamping for out of range
    EXPECT_EQ(0, FindInterval(a.size(), [&](int index) { return a[index] <= -1; }));
    EXPECT_EQ(a.size() - 2,
              FindInterval(a.size(), [&](int index) { return a[index] <= 100; }));

    for (size_t i = 0; i < a.size() - 1; ++i) {
        EXPECT_EQ(i, FindInterval(a.size(), [&](int index) { return a[index] <= i; }));
        EXPECT_EQ(i,
                  FindInterval(a.size(), [&](int index) { return a[index] <= i + 0.5; }));
        if (i > 0)
            EXPECT_EQ(i - 1, FindInterval(a.size(), [&](int index) {
                          return a[index] <= i - 0.5;
                      }));
    }
}

///////////////////////////////////////////////////////////////////////////
// Interval tests

// Return an exponentially-distributed floating-point value.
static Interval getFloat(RNG &rng, Float minExp = -6., Float maxExp = 6.) {
    Float logu = Lerp(rng.Uniform<Float>(), minExp, maxExp);
    Float val = std::pow(10, logu);

    // Choose a random error bound.
    Float err = 0;
    switch (rng.Uniform<uint32_t>(4)) {
    case 0:
        // no error
        break;
    case 1: {
        // small typical/reasonable error
        uint32_t ulpError = rng.Uniform<uint32_t>(1024);
        Float offset = BitsToFloat(FloatToBits(val) + ulpError);
        err = std::abs(offset - val);
        break;
    }
    case 2: {
        // bigger ~reasonable error
        uint32_t ulpError = rng.Uniform<uint32_t>(1024 * 1024);
        Float offset = BitsToFloat(FloatToBits(val) + ulpError);
        err = std::abs(offset - val);
        break;
    }
    case 3: {
        err = (4 * rng.Uniform<Float>()) * std::abs(val);
    }
    }
    Float sign = rng.Uniform<Float>() < .5 ? -1. : 1.;
    return Interval::FromValueAndError(sign * val, err);
}

// Given an Interval covering some range, choose a double-precision
// "precise" value that is in the Interval's range.
static double getPrecise(const Interval &ef, RNG &rng) {
    switch (rng.Uniform<uint32_t>(3)) {
    // 2/3 of the time, pick a value that is right at the end of the range;
    // this is a maximally difficult / adversarial choice, so should help
    // ferret out any bugs.
    case 0:
        return ef.LowerBound();
    case 1:
        return ef.UpperBound();
    case 2: {
        // Otherwise choose a value uniformly inside the Interval's range.
        Float t = rng.Uniform<Float>();
        double p = (1 - t) * ef.LowerBound() + t * ef.UpperBound();
        if (p > ef.UpperBound())
            p = ef.UpperBound();
        if (p < ef.LowerBound())
            p = ef.LowerBound();
        return p;
    }
    }
    return (Float)ef;  // NOTREACHED
}

static const int kFloatIntervalIters = 1000000;

TEST(FloatInterval, Abs) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        Interval ef = getFloat(rng);
        double precise = getPrecise(ef, rng);

        Interval efResult = Abs(ef);
        double preciseResult = std::abs(precise);

        EXPECT_GE(preciseResult, efResult.LowerBound());
        EXPECT_LE(preciseResult, efResult.UpperBound());
    }
}

TEST(FloatInterval, Sqrt) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        Interval ef = getFloat(rng);
        double precise = getPrecise(ef, rng);

        Interval efResult = Sqrt(Abs(ef));
        double preciseResult = std::sqrt(std::abs(precise));

        EXPECT_GE(preciseResult, efResult.LowerBound());
        EXPECT_LE(preciseResult, efResult.UpperBound());
    }
}

TEST(FloatInterval, Add) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        Interval ef[2] = {getFloat(rng), getFloat(rng)};
        double precise[2] = {getPrecise(ef[0], rng), getPrecise(ef[1], rng)};

        Interval efResult = ef[0] + ef[1];
        double preciseResult = precise[0] + precise[1];

        EXPECT_GE(preciseResult, efResult.LowerBound());
        EXPECT_LE(preciseResult, efResult.UpperBound());
    }
}

TEST(FloatInterval, Sub) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        Interval ef[2] = {getFloat(rng), getFloat(rng)};
        double precise[2] = {getPrecise(ef[0], rng), getPrecise(ef[1], rng)};

        Interval efResult = ef[0] - ef[1];
        double preciseResult = precise[0] - precise[1];

        EXPECT_GE(preciseResult, efResult.LowerBound());
        EXPECT_LE(preciseResult, efResult.UpperBound());
    }
}

TEST(FloatInterval, Mul) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        Interval ef[2] = {getFloat(rng), getFloat(rng)};
        double precise[2] = {getPrecise(ef[0], rng), getPrecise(ef[1], rng)};

        Interval efResult = ef[0] * ef[1];
        double preciseResult = precise[0] * precise[1];

        EXPECT_GE(preciseResult, efResult.LowerBound());
        EXPECT_LE(preciseResult, efResult.UpperBound());
    }
}

TEST(FloatInterval, Div) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        Interval ef[2] = {getFloat(rng), getFloat(rng)};
        double precise[2] = {getPrecise(ef[0], rng), getPrecise(ef[1], rng)};

        // Things get messy if the denominator's interval straddles zero...
        if (ef[1].LowerBound() * ef[1].UpperBound() < 0.)
            continue;

        Interval efResult = ef[0] / ef[1];
        double preciseResult = precise[0] / precise[1];

        EXPECT_GE(preciseResult, efResult.LowerBound());
        EXPECT_LE(preciseResult, efResult.UpperBound());
    }
}

TEST(FloatInterval, FMA) {
    int nTrials = 10000, nIters = 400;
    int ratioCount = 0;
    int nBetter = 0;
    for (int i = 0; i < nTrials; ++i) {
        RNG rng(i);
        Interval v = Abs(getFloat(rng));
        for (int j = 0; j < nIters; ++j) {
            Interval a = v;
            Interval b = getFloat(rng);
            Interval c = getFloat(rng);

            v = FMA(a, b, c);

            if (std::isinf(v.LowerBound()) || std::isinf(v.UpperBound()))
                break;

            double pa = getPrecise(a, rng);
            double pb = getPrecise(b, rng);
            double pc = getPrecise(c, rng);
            double preciseResult = FMA(pa, pb, pc);
            EXPECT_GE(preciseResult, v.LowerBound()) << v;
            EXPECT_LE(preciseResult, v.UpperBound()) << v;

            Interval vp = a * b + c;
            EXPECT_GE(v.LowerBound(), vp.LowerBound()) << v << " vs " << vp;
            EXPECT_LE(v.UpperBound(), vp.UpperBound()) << v << " vs " << vp;

            ++ratioCount;
            nBetter +=
                (v.LowerBound() > vp.LowerBound() || v.UpperBound() < vp.UpperBound());
        }
    }

    EXPECT_GT(nBetter, .85 * ratioCount);
}

TEST(FloatInterval, Sqr) {
    Interval a = Interval(1.75, 2.25);
    Interval as = Sqr(a), at = a * a;
    EXPECT_EQ(as.UpperBound(), at.UpperBound());
    EXPECT_EQ(as.LowerBound(), at.LowerBound());

    // Straddle 0
    Interval b = Interval(-.75, 1.25);
    Interval bs = Sqr(b), b2 = b * b;
    EXPECT_EQ(bs.UpperBound(), b2.UpperBound());
    EXPECT_EQ(0, bs.LowerBound());
    EXPECT_LT(b2.LowerBound(), 0);
}

TEST(FloatInterval, SumSquares) {
    {
        Interval a(1), b(2), c(3);
        EXPECT_EQ(1, Float(SumSquares(a)));
        EXPECT_EQ(4, Float(SumSquares(b)));
        EXPECT_EQ(5, Float(SumSquares(a, b)));
        EXPECT_EQ(14, Float(SumSquares(a, b, c)));
    }
}

TEST(FloatInterval, DifferenceOfProducts) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        Interval a = Abs(getFloat(rng));
        Interval b = Abs(getFloat(rng));
        Interval c = Abs(getFloat(rng));
        Interval d = Abs(getFloat(rng));

        Float sign = rng.Uniform<Float>() < 0.5 ? -1 : 1;
        b *= sign;
        c *= sign;

        double pa = getPrecise(a, rng);
        double pb = getPrecise(b, rng);
        double pc = getPrecise(c, rng);
        double pd = getPrecise(d, rng);

        Interval r = DifferenceOfProducts(a, b, c, d);
        double pr = DifferenceOfProducts(pa, pb, pc, pd);

        EXPECT_GE(pr, r.LowerBound()) << trial;
        EXPECT_LE(pr, r.UpperBound()) << trial;
    }
}

TEST(FloatInterval, SumOfProducts) {
    for (int trial = 0; trial < kFloatIntervalIters; ++trial) {
        RNG rng(trial);

        // Make sure signs are mixed
        Interval a = Abs(getFloat(rng));
        Interval b = Abs(getFloat(rng));
        Interval c = Abs(getFloat(rng));
        Interval d = -Abs(getFloat(rng));

        Float sign = rng.Uniform<Float>() < 0.5 ? -1 : 1;
        b *= sign;
        c *= sign;

        double pa = getPrecise(a, rng);
        double pb = getPrecise(b, rng);
        double pc = getPrecise(c, rng);
        double pd = getPrecise(d, rng);

        Interval r = SumOfProducts(a, b, c, d);
        double pr = SumOfProducts(pa, pb, pc, pd);

        EXPECT_GE(pr, r.LowerBound()) << trial;
        EXPECT_LE(pr, r.UpperBound()) << trial;
    }
}

TEST(Math, TwoProd) {
    for (int i = 0; i < 100000; ++i) {
        RNG rng(i);
        auto r = [&rng](int minExp = -10, int maxExp = 10) {
            Float logu = Lerp(rng.Uniform<Float>(), minExp, maxExp);
            Float val = std::pow(10, logu);
            Float sign = rng.Uniform<Float>() < .5 ? -1. : 1.;
            return val * sign;
        };

        Float a = r(), b = r();
        CompensatedFloat tp = TwoProd(a, b);
        EXPECT_EQ((Float)tp, a * b);
        EXPECT_EQ((double)tp, (double)a * (double)b);
    }
}

TEST(Math, TwoSum) {
    for (int i = 0; i < 100000; ++i) {
        RNG rng(i);
        auto r = [&rng](int minExp = -10, int maxExp = 10) {
            Float logu = Lerp(rng.Uniform<Float>(), minExp, maxExp);
            Float val = std::pow(10, logu);
            Float sign = rng.Uniform<Float>() < .5 ? -1. : 1.;
            return val * sign;
        };

        Float a = r(), b = r();
        CompensatedFloat tp = TwoSum(a, b);
        EXPECT_EQ((Float)tp, a + b);
        EXPECT_EQ((double)tp, (double)a + (double)b);
    }
}

// This depends on having a higher precision option to compare to.
#ifndef PBRT_FLOAT_AS_DOUBLE
TEST(Math, InnerProduct) {
    for (int i = 0; i < 100000; ++i) {
        RNG rng(i);
        auto r = [&rng](int minExp = -10, int maxExp = 10) {
            Float logu = Lerp(rng.Uniform<Float>(), minExp, maxExp);
            Float val = std::pow(10, logu);
            Float sign = rng.Uniform<Float>() < .5 ? -1. : 1.;
            return val * sign;
        };

        Float a[4] = {r(), r(), r(), r()};
        Float b[4] = {r(), r(), r(), r()};
        Float ab = (Float)InnerProduct(a[0], b[0], a[1], b[1], a[2], b[2], a[3], b[3]);
        Float dab = double(a[0]) * double(b[0]) + double(a[1]) * double(b[1]) +
                    double(a[2]) * double(b[2]) + double(a[3]) * double(b[3]);
        EXPECT_EQ(ab, dab);
    }
}
#endif  // !PBRT_FLOAT_AS_DOUBLE

// Make sure that the permute function is in fact a valid permutation.
TEST(PermutationElement, Valid) {
    for (int len = 2; len < 1024; ++len) {
        for (int iter = 0; iter < 10; ++iter) {
            std::vector<bool> seen(len, false);

            for (int i = 0; i < len; ++i) {
                int offset = PermutationElement(i, len, MixBits(1 + iter));
                ASSERT_TRUE(offset >= 0 && offset < seen.size()) << offset;
                EXPECT_FALSE(seen[offset]) << StringPrintf("len %d index %d", len, i);
                seen[offset] = true;
            }
        }
    }
}

TEST(PermutationElement, Uniform) {
    for (int n : {2, 3, 4, 5, 9, 14, 16, 22, 27, 36}) {
        std::vector<int> count(n * n);

        int numIters = 60000 * n;
        for (int seed = 0; seed < numIters; ++seed) {
            for (int i = 0; i < n; ++i) {
                int ip = PermutationElement(i, n, MixBits(seed));
                int offset = ip * n + i;
                ++count[offset];
            }
        }

        for (int i = 0; i < n; ++i) {
            for (int j = 0; j < n; ++j) {
                Float tol = 0.03f;
                int offset = j * n + i;
                EXPECT_TRUE(count[offset] >= (1 - tol) * numIters / n &&
                            count[offset] <= (1 + tol) * numIters / n)
                    << StringPrintf(
                           "Got count %d for %d -> %d (perm size %d). Expected +/- %d.\n",
                           count[offset], i, j, n, numIters / n);
            }
        }
    }
}

TEST(PermutationElement, UniformDelta) {
    for (int n : {2, 3, 4, 5, 9, 14, 16, 22, 27, 36}) {
        std::vector<int> count(n * n);

        int numIters = 60000 * n;
        for (int seed = 0; seed < numIters; ++seed) {
            for (int i = 0; i < n; ++i) {
                int ip = PermutationElement(i, n, MixBits(seed));
                int delta = ip - i;
                if (delta < 0)
                    delta += n;
                CHECK_LT(delta, n);
                int offset = delta * n + i;
                ++count[offset];
            }
        }

        for (int i = 0; i < n; ++i) {
            for (int j = 0; j < n; ++j) {
                Float tol = 0.03f;
                int offset = j * n + i;
                EXPECT_TRUE(count[offset] >= (1 - tol) * numIters / n &&
                            count[offset] <= (1 + tol) * numIters / n)
                    << StringPrintf(
                           "Got count %d for %d -> %d (perm size %d). Expected +/- %d.\n",
                           count[offset], i, j, n, numIters / n);
            }
        }
    }
}


TEST(Math, BesselSeriesOrder) {
#ifndef PBRT_FLOAT_AS_DOUBLE
    EXPECT_EQ(I0(4.0594482421875f), 11.898054122924805f);
#endif
    EXPECT_EQ(I0(0), 1);
}

#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__SSE2__)
TEST(Math, SimdSpecialValues) {
    float qnan = std::numeric_limits<float>::quiet_NaN();
    float inf = std::numeric_limits<float>::infinity();

    alignas(16) float out[4];
    __m128 vNan = _mm_set_ps(qnan, -1.f, 0.f, inf);
    _mm_store_ps(out, FastExp4(vNan));
    EXPECT_TRUE(std::isnan(out[3]));
    EXPECT_TRUE(std::isinf(out[0]) && out[0] > 0.f);
    EXPECT_EQ(out[1], 1.f);

    EXPECT_EQ(out[2], FastExp(-1.f));

    _mm_store_ps(out, Exp4(vNan));
    EXPECT_TRUE(std::isnan(out[3]));

    alignas(16) float logIn[4] = {1e-42f, 0.f, -1.f, qnan};
    _mm_store_ps(out, Log4(_mm_load_ps(logIn)));
    EXPECT_NEAR(out[0], std::log(1e-42f), 1e-4f);
    EXPECT_TRUE(std::isinf(out[1]) && out[1] < 0.f);
    EXPECT_TRUE(std::isnan(out[2]));
    EXPECT_TRUE(std::isnan(out[3]));

    alignas(16) float logIn2[4] = {-0.f, inf, -inf, 3.25f};
    _mm_store_ps(out, Log4(_mm_load_ps(logIn2)));
    EXPECT_TRUE(std::isinf(out[0]) && out[0] < 0.f);
    EXPECT_TRUE(std::isinf(out[1]) && out[1] > 0.f);
    EXPECT_TRUE(std::isnan(out[2]));
    EXPECT_NEAR(out[3], std::log(3.25f), 1e-6f);

    alignas(16) float i0In[4] = {qnan, 0.f, 5.f, 20.f};
    _mm_store_ps(out, LogI0_4(_mm_load_ps(i0In)));
    EXPECT_TRUE(std::isnan(out[0]));
    EXPECT_NEAR(out[1], LogI0(0.f), 1e-5f);
    EXPECT_NEAR(out[2], LogI0(5.f), 1e-4f);
    EXPECT_NEAR(out[3], LogI0(20.f), 1e-4f);
}
#endif

TEST(Math, ErfInvTailsAndClamp) {
    EXPECT_EQ(ErfInv(Float(0)), Float(0));
    EXPECT_GT(ErfInv(Float(1)), Float(0));
    EXPECT_LT(ErfInv(Float(-1)), Float(0));
    EXPECT_FALSE(IsNaN(ErfInv(Float(1))) || IsInf(ErfInv(Float(1))));
    EXPECT_FALSE(IsNaN(ErfInv(Float(-1))) || IsInf(ErfInv(Float(-1))));
#ifdef PBRT_FLOAT_AS_DOUBLE
    for (double x : {0.5, 0.99, 1.0 - 1e-12, DoubleOneMinusEpsilon}) {
        double y = ErfInv(x);
        EXPECT_TRUE(std::isfinite(y));
        EXPECT_NEAR(std::erf(y), x, 1e-12);
        EXPECT_NEAR(ErfInv(-x), -y, 1e-12);
    }
#endif
}

TEST(Math, FastExpEdgeCases) {
    float qnan = std::numeric_limits<float>::quiet_NaN();
    EXPECT_TRUE(IsNaN(FastExp(qnan)));
    EXPECT_EQ(FastExp(-std::numeric_limits<float>::infinity()), 0.f);
    EXPECT_EQ(FastExp(-1.49e9f), 0.f);
    EXPECT_TRUE(IsInf(FastExp(std::numeric_limits<float>::infinity())) &&
                FastExp(std::numeric_limits<float>::infinity()) > 0.f);
    EXPECT_TRUE(IsInf(FastExp(1.49e9f)) && FastExp(1.49e9f) > 0.f);
    EXPECT_NEAR(FastExp(0.f), 1.f, 1e-5f);
}

TEST(Math, QuadraticDegenerateAndNaN) {
    float qnanf = std::numeric_limits<float>::quiet_NaN();
    double qnand = std::numeric_limits<double>::quiet_NaN();
    float f0 = 0, f1 = 0;
    double d0 = 0, d1 = 0;

    EXPECT_FALSE(Quadratic(0.f, 0.f, 1.f, &f0, &f1));
    EXPECT_FALSE(Quadratic(0.0, 0.0, 1.0, &d0, &d1));
    EXPECT_TRUE(Quadratic(0.f, 2.f, -4.f, &f0, &f1));
    EXPECT_EQ(f0, 2.f);
    EXPECT_EQ(f1, 2.f);
    EXPECT_TRUE(Quadratic(0.0, 2.0, -4.0, &d0, &d1));
    EXPECT_EQ(d0, 2.0);
    EXPECT_EQ(d1, 2.0);

    EXPECT_TRUE(Quadratic(1.f, 0.f, 0.f, &f0, &f1));
    EXPECT_EQ(f0, 0.f);
    EXPECT_EQ(f1, 0.f);
    EXPECT_FALSE(IsNaN(f0) || IsNaN(f1));
    EXPECT_TRUE(Quadratic(1.0, 0.0, 0.0, &d0, &d1));
    EXPECT_EQ(d0, 0.0);
    EXPECT_EQ(d1, 0.0);
    EXPECT_FALSE(IsNaN(d0) || IsNaN(d1));

    EXPECT_FALSE(Quadratic(qnanf, 1.f, 1.f, &f0, &f1));
    EXPECT_FALSE(Quadratic(1.f, qnanf, 1.f, &f0, &f1));
    EXPECT_FALSE(Quadratic(1.f, 1.f, qnanf, &f0, &f1));
    EXPECT_FALSE(Quadratic(qnand, 1.0, 1.0, &d0, &d1));
    EXPECT_FALSE(Quadratic(1.0, qnand, 1.0, &d0, &d1));
    EXPECT_FALSE(Quadratic(1.0, 1.0, qnand, &d0, &d1));
}

TEST(InverseAngles, Binary32Reduction) {
    // MPFR references include the low terms of the quotient and quadrant
    // correction before the final binary32 rounding.
    EXPECT_EQ(math::atan(0x1.505984p+1f), 0x1.3508a6p+0f);
    EXPECT_EQ(math::atan2(-0x1.3fcff6p-4f, -0x1.1f8b6ap-2f), -0x1.6f68e6p+1f);
    EXPECT_EQ(math::atan2(-0x1.79c308p-1f, 0x1.630ad8p-3f), -0x1.570b6cp+0f);
    EXPECT_EQ(math::asin(0x1.10c046p-1f), 0x1.1fa542p-1f);
    EXPECT_EQ(math::acos(0x1.3f2ce6p-2f), 0x1.40fa5ep+0f);
}

TEST(InverseAngles, Binary64Reduction) {
    // These angles require the low parts of the quotient, quadrant, or root.
    EXPECT_EQ(math::atan(0x1.2f3395201ddedp-1), 0x1.11be9c6acd8f7p-1);
    EXPECT_EQ(math::atan2(-0x1.04b0039436db0p-2, -0x1.53d5f59afed3ap-1),
              -0x1.633e9929b82a8p+1);
    EXPECT_EQ(math::atan2(-0x1.a20356fb08dd4p-1, 0x1.8f2c4b2941a4ep-1),
              -0x1.9ded01708ac90p-1);
    EXPECT_EQ(math::acos(0x1.d297a16082eecp-1), 0x1.b284a2fa9ccbep-2);
    EXPECT_EQ(math::acos(0x1.43cb47ad42cd2p-1), 0x1.c5b38ee19bb29p-1);

    // Small half-chord angles on both sides of rounding boundaries.
    // A one-ULP change can move a sampled point across a triangle edge.
    EXPECT_EQ(math::asin(0x1.e3f7e2ff5115fp-6), 0x1.e409e957e1366p-6);
    EXPECT_EQ(math::asin(0x1.1d16a7d672da4p-4), 0x1.1d51b5e82a64bp-4);
    EXPECT_EQ(math::asin(-0x1.389da01425332p-4), -0x1.38eb86b1aa04ap-4);
    EXPECT_EQ(math::asin(0x1.f6dac57a0d493p-4), 0x1.f8205a0932912p-4);

    // Half-angle reduction near both endpoints, rounded once.
    EXPECT_EQ(math::asin(0x1.fa8204c02d372p-1), 0x1.6c9805fdf4f44p+0);
    EXPECT_EQ(math::acos(0x1.f8f3481a61c6ap-1), 0x1.543f3a1e677dp-3);
    EXPECT_EQ(math::acos(-0x1.fb9e050c0b894p-1), 0x1.815d28b8090cdp+1);
}

#ifdef PBRT_FLOAT_AS_DOUBLE
TEST(InverseAngles, SamplingHalfChords) {
    // Angles near rounding boundaries on either side of a segment
    // center. One bit changes the sampled direction for a coated path.
    EXPECT_EQ(math::asin(0x1.67ed360e2efcdp-1), 0x1.8f254591948a9p-1);
    EXPECT_EQ(math::asin(0x1.6fc5128552e8dp-2), 0x1.782c7bc43f393p-2);
    EXPECT_EQ(math::asin(-0x1.801d98621d14bp-2), -0x1.89bf3bdb8459bp-2);
    EXPECT_EQ(math::asin(-0x1.8076d489fb27fp-2), -0x1.8a1f8158a2f85p-2);
    EXPECT_EQ(math::asin(-0x1.e1a2daba8b07ap-1), -0x1.39844bb197bf5p+0);
    EXPECT_EQ(math::acos(0x1.e680ed25580eap-1), 0x1.44847d1ac9ac9p-2);
    EXPECT_EQ(math::acos(-0x1.edddee0149a0dp-1), 0x1.6ff4c576e72fep+1);
}

TEST(InverseAngles, SamplingQuadrants) {
    // The first three pairs changed visibility or sampling in environment-lit
    // paths. Check both orders of the arguments and all quadrant corrections.
    EXPECT_EQ(math::atan2(0x1.1c2bf05ee396bp-1, 0x1.a0c9e23ddfdd3p-3),
              0x1.38273df7e02bep+0);
    EXPECT_EQ(math::atan2(-0x1.250aa097ffc55p-4, 0x1.226241255641ep-1),
              -0x1.00fc54cedc13dp-3);
    EXPECT_EQ(math::atan2(-0x1.475514baf1397p-1, -0x1.47e4525873854p-2),
              -0x1.047f0e6d4c263p+1);
    EXPECT_EQ(math::atan2(0x1.254144d907886p+0, -0x1.08768987892a5p-1),
              0x1.fe916d531950bp+0);
    EXPECT_EQ(math::atan2(0x1.2fccf71fdafecp-5, 0x1.af7228fe56fc9p+0),
              0x1.6876d889e948ap-6);

    // On both sides of the first interval, and for two subnormal coordinates.
    EXPECT_EQ(math::atan2(0x1.fffffffffffffp-5, 1.), 0x1.ff55bb72cfde9p-5);
    EXPECT_EQ(math::atan2(0x1p-4, 1), 0x1.ff55bb72cfdeap-5);
    EXPECT_EQ(math::atan2(0x1.0000000000001p-4, 1), 0x1.ff55bb72cfdecp-5);
    EXPECT_EQ(math::atan2(0x0.2faa26eb426c2p-1022, 0x0.fbdf91426aabdp-1022),
              0x1.7f090287d320fp-3);
}
#endif

TEST(InverseAngles, SignedAxesAndDomain) {
    float infinity = std::numeric_limits<float>::infinity();
    EXPECT_EQ(FloatToBits(math::atan2(-0.f, 1.f)), 0x80000000u);
    EXPECT_EQ(FloatToBits(math::asin(-0.f)), 0x80000000u);
    EXPECT_EQ(math::atan2(-0.f, -0.f), -0x1.921fb6p+1f);
    EXPECT_EQ(math::atan2(infinity, -infinity), 0x1.2d97c8p+1f);
    EXPECT_EQ(math::acos(1.f), 0.f);
    EXPECT_EQ(math::acos(-1.f), 0x1.921fb6p+1f);
    EXPECT_TRUE(std::isnan(math::acos(0x1.000002p+0f)));
    EXPECT_TRUE(std::isnan(math::asin(-0x1.000002p+0f)));

    double inf = std::numeric_limits<double>::infinity();
    double tiny = BitsToFloat(uint64_t(1));
    EXPECT_EQ(FloatToBits(math::atan2(-0., 1.)), 0x8000000000000000ull);
    EXPECT_EQ(FloatToBits(math::asin(-0.)), 0x8000000000000000ull);
    EXPECT_EQ(math::atan2(-0., -0.), -0x1.921fb54442d18p+1);
    EXPECT_EQ(math::atan2(inf, -inf), 0x1.2d97c7f3321d2p+1);
    EXPECT_EQ(math::atan2(tiny, tiny), 0x1.921fb54442d18p-1);
    EXPECT_EQ(math::acos(1.), 0.);
    EXPECT_EQ(math::acos(-1.), 0x1.921fb54442d18p+1);
    EXPECT_TRUE(std::isnan(math::acos(0x1.0000000000001p+0)));
    EXPECT_TRUE(std::isnan(math::asin(-0x1.0000000000001p+0)));
}

TEST(Math, ErrorFunctionRounding) {
    // A one-ulp difference can change an inverse-CDF mutation and the
    // subsequent MLT path. Check the reference results in each interval.
    // Force a runtime call even when the compiler can fold a constant.
    auto erf = [](auto value) {
        volatile auto x = value;
        return math::erf(x);
    };
    auto erfc = [](auto value) {
        volatile auto x = value;
        return math::erfc(x);
    };
    EXPECT_EQ(erf(0.171875), 0x1.895010fdbdbfdp-3);
    EXPECT_EQ(erf(0.171875f), 0x1.89501p-3f);
    EXPECT_EQ(erf(-1.125), -0x1.c6dad2829ec62p-1);
    EXPECT_EQ(erfc(0.84375), 0x1.dcb8cae2d747fp-3);
    EXPECT_EQ(erfc(0.84375f), 0x1.dcb8cap-3f);
    EXPECT_EQ(erfc(1.25), 0x1.3bcd133aa0ffcp-4);
    EXPECT_EQ(erfc(1.5f), 0x1.15aaa8p-5f);
    EXPECT_EQ(erfc(3.0), 0x1.729df6503422ap-16);
    EXPECT_EQ(erfc(3.f), 0x1.729df6p-16f);
    EXPECT_EQ(FloatToBits(erf(-0.0)), FloatToBits(-0.0));
    EXPECT_EQ(FloatToBits(erf(-0.f)), FloatToBits(-0.f));
    EXPECT_EQ(erfc(-std::numeric_limits<double>::infinity()), 2.0);
    EXPECT_EQ(erfc(std::numeric_limits<float>::infinity()), 0.f);
    EXPECT_TRUE(IsNaN(erf(std::numeric_limits<float>::quiet_NaN())));
    EXPECT_TRUE(IsNaN(erfc(std::numeric_limits<double>::quiet_NaN())));
}

TEST(Math, DoubleExponentialRounding) {
    // Include a subnormal result and the transition to overflow. Use
    // runtime inputs to exercise the portable math implementation.
    auto exp = [](double value) {
        volatile double x = value;
        return math::exp(x);
    };
    EXPECT_EQ(exp(-746.), 0.);
    EXPECT_EQ(FloatToBits(exp(-710.)), FloatToBits(0x0.33802fd28b3c3p-1022));
    EXPECT_EQ(exp(-708.), 0x1.7c8ab2288c9abp-1022);
    EXPECT_EQ(exp(-10.), 0x1.7cd79b5647c9bp-15);
    EXPECT_EQ(exp(0.), 1.);
    EXPECT_EQ(exp(709.), 0x1.d422d2be5dc9bp+1022);
    EXPECT_TRUE(IsInf(exp(710.)));
    EXPECT_TRUE(IsNaN(exp(std::numeric_limits<double>::quiet_NaN())));
}

TEST(FindInterval, SortedFloatLEAndSampleExponential) {
    RNG rng(123, 456);
    for (size_t n : {size_t(17), size_t(18), size_t(64), size_t(257), size_t(513)}) {
        std::vector<Float> v(n);
        Float cur = 0;
        for (size_t i = 0; i < n; ++i) {
            if (i % 7 != 0 && i % 7 != 1)
                cur += Float(0.25) + rng.Uniform<Float>();
            v[i] = cur;
        }
        v[0] = 0;
        for (size_t q = 0; q < 64; ++q) {
            Float x = q == 0 ? Float(-1)
                      : q == 1 ? v.back() + Float(1)
                               : v[(q * 13) % n];
            size_t ref = std::clamp<int>(std::upper_bound(v.begin(), v.end(), x) -
                                         v.begin() - 1, 0, int(n) - 2);
            size_t got = FindInterval(n, [&](size_t i) { return v[i] <= x; });
            EXPECT_EQ(got, ref);
        }
        // Restrict the search to a subrange with repeated boundary values.
        size_t lo = n / 4, hi = 3 * n / 4;
        for (size_t q = lo; q <= hi; ++q) {
            Float x = v[q];
            auto end = std::upper_bound(v.begin() + lo, v.begin() + hi + 1, x);
            size_t ref = end - v.begin() - 1;
            size_t got = lo + FindInterval(hi - lo + 2,
                                           [&](size_t i) { return v[lo + i] <= x; });
            EXPECT_EQ(got, ref);
        }
    }

    // Verify SampleExponential accuracy vs -log(1-u)/rate
    for (int i = 0; i < 4096; ++i) {
        Float u = (i == 0) ? Float(0)
                  : (i == 1) ? OneMinusEpsilon
                             : rng.Uniform<Float>();
        Float rate = Float(0.1) + Float(10) * rng.Uniform<Float>();
        Float got = SampleExponential(u, rate);
        // Form 1-u in binary64 so the reference retains small FP32 inputs.
        Float ref = Float(-std::log(1.0 - double(u)) / double(rate));
        EXPECT_TRUE(IsFinite(got));
        if (ref == 0)
            EXPECT_EQ(got, Float(0));
        else
            EXPECT_LE(std::abs(got - ref) / ref, Float(1e-6));
    }
}

TEST(Math, MortonThreeAxesAndReversal) {
    // Build each code independently, including the upper quantization edge.
    for (uint32_t i = 0; i <= 1024; ++i) {
        uint32_t x = i == 1024 ? 1023 : i, y = i * 37 % 1024, z = 1023 - x;
        uint32_t expected = 0;
        for (int bit = 0; bit < 10; ++bit) {
            uint32_t mask = 1u << bit;
            expected |= ((x & mask) | ((y & mask) << 1) | ((z & mask) << 2)) << (2 * bit);
        }
        uint32_t code = EncodeMorton3(i, y, z);
        EXPECT_EQ(expected, code);
        EXPECT_EQ(x, Compact1By2(code));
        EXPECT_EQ(y, Compact1By2(code >> 1));
        EXPECT_EQ(z, Compact1By2(code >> 2));
    }
    for (int bit = 0; bit < 64; ++bit)
        EXPECT_EQ(uint64_t(1) << (63 - bit), ReverseBits64(uint64_t(1) << bit));
    EXPECT_EQ(0xf7b3d591e6a2c480ULL, ReverseBits64(0x0123456789abcdefULL));
}

TEST(Float, SignedZerosRoundingAndFusedResiduals) {
    EXPECT_EQ(0x80000000u, SignBit(-0.f));
    EXPECT_EQ(0x8000000000000000ULL, SignBit(-0.));
    EXPECT_EQ(0u, SignBit(0.f));
    EXPECT_EQ(0u, SignBit(0.));
    EXPECT_EQ(FloatToBits(-0.), FloatToBits(FlipSign(0., -1.)));
    EXPECT_EQ(2., FlipSign(-2., -0.));
    EXPECT_EQ(-2., FlipSign(-2., 0.));
    EXPECT_EQ(-0x1p-26f, FMA(1 + 0x1p-13f, 1 - 0x1p-13f, -1.f));
    EXPECT_EQ(-0x1p-54, FMA(1 + 0x1p-27, 1 - 0x1p-27, -1.));
    EXPECT_EQ(1., double(Half(1. + 0x1p-11)));
    EXPECT_EQ(1. + 0x1p-9, double(Half(1. + 3 * 0x1p-11)));
    EXPECT_EQ(float(0), SafeSqrt(-1e-6f));
    EXPECT_EQ(double(0), SafeSqrt(-1e-6));
    EXPECT_EQ(Float(0), SafeACos(NextFloatUp(Float(1))));
    EXPECT_NEAR(-PiOver2, SafeASin(NextFloatDown(Float(-1))), 1e-6);
    // Floating remainders retain the sign of the dividend, while the\n    // integer overload wraps into the nonnegative index range.\n    EXPECT_EQ(Float(-.75), Mod(Float(-1.75), Float(1)));\n    EXPECT_EQ(1, Mod(-7, 4));
}

TEST(Matrix, DeterminantsAndOverdeterminedFit) {
    EXPECT_EQ(-7, Determinant(SquareMatrix<1>(-7)));
    SquareMatrix<2> a(1, 2, 3, 4), b(1, 2, 3, 5);
    EXPECT_EQ(-2, Determinant(a));
    EXPECT_TRUE(a < b);
    EXPECT_FALSE(b < a);
    EXPECT_FALSE(a < a);
    Float rows[4][4] = {{0, 2, 1, 3}, {1, 0, -1, 2}, {0, 0, 3, 7}, {0, 0, 0, 5}};
    SquareMatrix<4> m(rows);
    EXPECT_EQ(-30, Determinant(m));
    EXPECT_EQ(SquareMatrix<4>::Diag(2, 4, 6, 8),
              SquareMatrix<4>::Diag(1, 2, 3, 4) * SquareMatrix<4>::Diag(2, 2, 2, 2));

    // The fourth equation is the sum of the first three. A transposed
    // solution would still pass a diagonal-only test.
    const Float x[][3] = {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}, {1, 1, 1}};
    const Float y[][3] = {{2, 4, -1}, {1, -3, 0}, {5, 0, 3}, {8, 1, 2}};
    auto result = LinearLeastSquares<3>(x, y, 4);
    ASSERT_TRUE(bool(result));
    EXPECT_EQ(SquareMatrix<3>(2, 1, 5, 4, -3, 0, -1, 0, 3), *result);
    EXPECT_FALSE(bool(LinearLeastSquares<3>(x, y, 2)));
}

static void CheckRange(Interval range, Float low, Float high) {
    EXPECT_TRUE(InRange(low, range));
    EXPECT_TRUE(InRange(high, range));
    EXPECT_NEAR(low, range.LowerBound(), 2e-5);
    EXPECT_NEAR(high, range.UpperBound(), 2e-5);
}

TEST(Interval, SignedScalarOperationsAndBounds) {
    Interval a(-2.25, 1.5), b(2, 4);
    EXPECT_EQ(-3, Floor(a));
    EXPECT_EQ(-3, floor(a));
    EXPECT_EQ(2, Ceil(a));
    EXPECT_EQ(2, ceil(a));
    EXPECT_EQ(-2.25, Min(a, b));
    EXPECT_EQ(-2.25, min(a, b));
    EXPECT_EQ(4, Max(a, b));
    EXPECT_EQ(4, max(a, b));
    EXPECT_TRUE(abs(a) == Interval(0, 2.25));
    EXPECT_TRUE(MulPow2(-2, a) == Interval(-3, 4.5));
    EXPECT_TRUE(MulPow2(a, .5) == Interval(-1.125, .75));
    EXPECT_TRUE(InRange(a, Interval(1.5, 7)));
    EXPECT_FALSE(InRange(a, b));
    EXPECT_TRUE(a != 2);
    EXPECT_FALSE(a != 0);
    CheckRange(2 + a, -.25, 3.5);
    CheckRange(a + 2, -.25, 3.5);
    CheckRange(2 - a, .5, 4.25);
    CheckRange(a - 2, -4.25, -.5);
    CheckRange(-2 * b, -8, -4);
    CheckRange(b * -2, -8, -4);
    CheckRange(-8 / b, -4, -2);
    CheckRange(b / -2, -2, -1);
    EXPECT_TRUE((8 / a) == Interval(-Infinity, Infinity));
    EXPECT_TRUE((b / Float(0)) == Interval(-Infinity, Infinity));

    Interval c;
    c = 6;
    EXPECT_TRUE(c.Exactly(6));
    EXPECT_TRUE(c == 6);
    c -= b;
    CheckRange(c, 2, 4);
    c -= Float(1);
    c *= Interval(2, 3);
    c /= Interval(2, 4);
    CheckRange(c, .5, 4.5);
    c *= Float(-2);
    c /= Float(-4);
    CheckRange(c, .25, 2.25);
}

TEST(Interval, ClampedAnglesAndQuadraticRoots) {
    auto angle = ACos(Interval(NextFloatDown(Float(-1)), NextFloatUp(Float(1))));
    CheckRange(angle, 0, Pi);
    CheckRange(ACos(Interval(0, .5)), Pi / 3, PiOver2);
    for (Float s : {Float(-1), Float(1)}) {
        Interval near, far;
        ASSERT_TRUE(Quadratic(Interval(1), Interval(-5 * s), Interval(6), &near, &far));
        Float first = s > 0 ? 2 : -3, last = s > 0 ? 3 : -2;
        CheckRange(near, first, first);
        CheckRange(far, last, last);
    }
    Interval near, far;
    EXPECT_FALSE(Quadratic(Interval(1), Interval(0), Interval(1), &near, &far));
}
