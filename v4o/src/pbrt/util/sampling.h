// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_UTIL_SAMPLING_H
#define PBRT_UTIL_SAMPLING_H

#include <pbrt/pbrt.h>

#include <pbrt/util/check.h>
#include <pbrt/util/containers.h>
#include <pbrt/util/cpumath.h>
#include <pbrt/util/lowdiscrepancy.h>  // yuck: for Hammersley generator...
#include <pbrt/util/math.h>
#include <pbrt/util/memory.h>
#include <pbrt/util/parallel.h>
#include <pbrt/util/print.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/rng.h>
#include <pbrt/util/vecmath.h>

#include <algorithm>
#include <cmath>
#include <functional>
#include <ostream>
#include <string>
#include <type_traits>
#include <vector>
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__AVX__)
#include <immintrin.h>
#endif

namespace pbrt {

// Sampling Function Declarations
PBRT_CPU_GPU inline int SampleDiscrete(pstd::span<const Float> weights, Float u,
                                       Float *pmf = nullptr, Float *uRemapped = nullptr);

PBRT_CPU_GPU inline Float SampleLinear(Float u, Float a, Float b);
PBRT_CPU_GPU inline Float InvertLinearSample(Float x, Float a, Float b);

// Preserve separate product and sum rounding for
// projected triangle sampling: the endpoint seeds the shadow-ray RNG.
PBRT_CPU_GPU inline Float TriangleDot(Vector3f a, Vector3f b) {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

PBRT_CPU_GPU inline Vector3f TriangleUnit(Vector3f v) {
    return v / std::sqrt(TriangleDot(v, v));
}

// Sample or evaluate the cosine warp of a projected triangle's unit square.
PBRT_CPU_GPU
Float TriangleCosineWarp(const pstd::array<Point3f, 3> &v, Point3f p, Normal3f ns,
                         Point2f *u, bool sample);

PBRT_CPU_GPU
pstd::array<Float, 3> SampleSphericalTriangle(const pstd::array<Point3f, 3> &v, Point3f p,
                                              Point2f u, Float *pdf = nullptr);

PBRT_CPU_GPU
Point2f InvertSphericalTriangleSample(const pstd::array<Point3f, 3> &v, Point3f p,
                                      Vector3f w);

PBRT_CPU_GPU
Point3f SampleSphericalRectangle(Point3f p, Point3f v00, Vector3f eu, Vector3f ev,
                                 Point2f u, Float *pdf = nullptr);

PBRT_CPU_GPU
Point2f InvertSphericalRectangleSample(Point3f pRef, Point3f v00, Vector3f eu,
                                       Vector3f ev, Point3f pRect);

PBRT_CPU_GPU inline Float HenyeyGreenstein(Float cosTheta, Float g) {
    g = Clamp(g, -.99, .99);
    Float denom = 1 + Sqr(g) + 2 * g * cosTheta;
    return Inv4Pi * (1 - Sqr(g)) / (denom * SafeSqrt(denom));
}

PBRT_CPU_GPU inline Vector3f SampleHenyeyGreenstein(Vector3f wo, Float g, Point2f u,
                                                     Float *pdf = nullptr) {
#if defined(__clang__) && !defined(PBRT_IS_GPU_CODE)
#pragma clang fp contract(off)
#endif
    g = Clamp(g, -.99, .99);
    Float cosTheta;
    if (std::abs(g) < 1e-3f)
        cosTheta = 1 - 2 * u[0];
    else {
        Float q = (1 - Sqr(g)) / (1 + g - 2 * g * u[0]);
        cosTheta = (-1 / (2 * g)) * (1 + Sqr(g) - Sqr(q));
    }
    if (pdf)
        *pdf = HenyeyGreenstein(cosTheta, g);

    Float sinTheta = SafeSqrt(1 - Sqr(cosTheta));
    Vector3f v = SphericalDirection(sinTheta, cosTheta, 2 * Pi * u[1]);
    // Frame::FromZ followed by FromLocal. These rounded directions feed both
    // the medium's next collision point and the layered random walk.
    Float sign = pstd::copysign(Float(1), wo.z);
    Float a = -1 / (sign + wo.z), b = wo.x * wo.y * a;
    Vector3f x(1 + sign * Sqr(wo.x) * a, sign * b, -sign * wo.x);
    Vector3f y(b, sign + Sqr(wo.y) * a, -wo.y);
    return v.x * x + v.y * y + v.z * wo;
}

PBRT_CPU_GPU
Float SampleCatmullRom(pstd::span<const Float> nodes, pstd::span<const Float> f,
                       pstd::span<const Float> cdf, Float sample, Float *fval = nullptr,
                       Float *pdf = nullptr);

PBRT_CPU_GPU
Float SampleCatmullRom2D(pstd::span<const Float> nodes1, pstd::span<const Float> nodes2,
                         pstd::span<const Float> values, pstd::span<const Float> cdf,
                         Float alpha, Float sample, Float *fval = nullptr,
                         Float *pdf = nullptr);

// Sampling Inline Functions
PBRT_CPU_GPU inline Float BalanceHeuristic(int nf, Float fPdf, int ng, Float gPdf) {
    return (nf * fPdf) / (nf * fPdf + ng * gPdf);
}

PBRT_CPU_GPU inline Float PowerHeuristic(int nf, Float fPdf, int ng, Float gPdf) {
    Float f = nf * fPdf, g = ng * gPdf;
    if (IsInf(Sqr(f)))
        return 1;
    return Sqr(f) / (Sqr(f) + Sqr(g));
}

PBRT_CPU_GPU inline int SampleDiscrete(pstd::span<const Float> weights, Float u,
                                       Float *pmf, Float *uRemapped) {
    // Handle empty _weights_ for discrete sampling
    if (weights.empty()) {
        if (pmf)
            *pmf = 0;
        return -1;
    }

    // Compute sum of _weights_
    Float sumWeights = 0;
    for (Float w : weights)
        sumWeights += w;

    // Compute rescaled $u'$ sample
    Float up = u * sumWeights;
    if (up == sumWeights)
        up = NextFloatDown(up);

    // Find offset in _weights_ corresponding to $u'$
    int offset = 0;
    Float sum = 0;
    while (sum + weights[offset] <= up) {
        sum += weights[offset++];
        DCHECK_LT(offset, weights.size());
    }

    // Compute PMF and remapped _u_ value, if necessary
    if (pmf)
        *pmf = weights[offset] / sumWeights;
    if (uRemapped)
        *uRemapped = std::min((up - sum) / weights[offset], OneMinusEpsilon);

    return offset;
}

PBRT_CPU_GPU inline Float LinearPDF(Float x, Float a, Float b) {
    DCHECK(a >= 0 && b >= 0);
    if (x < 0 || x > 1)
        return 0;
    if (a + b == 0)
        return 1;
    return 2 * Lerp(x, a, b) / (a + b);
}

PBRT_CPU_GPU inline Float SampleLinear(Float u, Float a, Float b) {
    DCHECK(a >= 0 && b >= 0);
    if (a + b == 0)
        return std::min(u, OneMinusEpsilon);
    if (u == 0 && a == 0)
        return 0;
    Float x = u * (a + b) / (a + std::sqrt(Lerp(u, Sqr(a), Sqr(b))));
    return std::min(x, OneMinusEpsilon);
}

PBRT_CPU_GPU inline Float InvertLinearSample(Float x, Float a, Float b) {
    DCHECK(a >= 0 && b >= 0);
    if (a + b == 0)
        return x;
    return x * (a * (2 - x) + b * x) / (a + b);
}

PBRT_CPU_GPU inline Float BilinearPDF(Point2f p, pstd::span<const Float> w) {
    DCHECK_EQ(4, w.size());
    if (p.x < 0 || p.x > 1 || p.y < 0 || p.y > 1)
        return 0;
    if (w[0] + w[1] + w[2] + w[3] == 0)
        return 1;
    return 4 *
           ((1 - p[0]) * (1 - p[1]) * w[0] + p[0] * (1 - p[1]) * w[1] +
            (1 - p[0]) * p[1] * w[2] + p[0] * p[1] * w[3]) /
           (w[0] + w[1] + w[2] + w[3]);
}

PBRT_CPU_GPU inline Point2f SampleBilinear(Point2f u, pstd::span<const Float> w) {
    DCHECK_EQ(4, w.size());
    if (w[0] + w[1] + w[2] + w[3] == 0)
        return {std::min(u.x, OneMinusEpsilon), std::min(u.y, OneMinusEpsilon)};
    Point2f p;
    // Sample $y$ for bilinear marginal distribution
    p.y = SampleLinear(u[1], w[0] + w[1], w[2] + w[3]);

    // Sample $x$ for bilinear conditional distribution
    p.x = SampleLinear(u[0], Lerp(p.y, w[0], w[2]), Lerp(p.y, w[1], w[3]));

    return p;
}

PBRT_CPU_GPU inline Point2f InvertBilinearSample(Point2f p, pstd::span<const Float> w) {
    DCHECK_EQ(4, w.size());
    if (w[0] + w[1] + w[2] + w[3] == 0)
        return p;
    return {InvertLinearSample(p.x, Lerp(p.y, w[0], w[2]), Lerp(p.y, w[1], w[3])),
            InvertLinearSample(p.y, w[0] + w[1], w[2] + w[3])};
}

PBRT_CPU_GPU inline Float VisibleWavelengthsPDF(Float lambda) {
    if (lambda < 360 || lambda > 830)
        return 0;
    return 0.0039398042f / Sqr(math::cosh(0.0072f * (lambda - 538)));
}

PBRT_CPU_GPU inline Float SampleVisibleWavelengths(Float u) {
    // Separate both products as in the CPU reference. At u == 1 the
    // FP32 result is exactly 830 nm and has nonzero density.
    return 538 - 138.888889f * math::atanh(0.85691062f - 1.82750197f * u);
}

PBRT_CPU_GPU inline pstd::array<Float, 3> SampleUniformTriangle(Point2f u) {
    Float b0, b1;
    if (u[0] < u[1]) {
        b0 = u[0] / 2;
        b1 = u[1] - b0;
    } else {
        b1 = u[1] / 2;
        b0 = u[0] - b1;
    }
    return {b0, b1, 1 - b0 - b1};
}

PBRT_CPU_GPU
inline Point2f InvertUniformTriangleSample(const pstd::array<Float, 3> &b) {
    if (b[0] > b[1]) {
        // b0 = u[0] - u[1] / 2, b1 = u[1] / 2
        return {b[0] + b[1], 2 * b[1]};
    } else {
        // b1 = u[1] - u[0] / 2, b0 = u[0] / 2
        return {2 * b[0], b[1] + b[0]};
    }
}

PBRT_CPU_GPU inline Float SampleTent(Float u, Float r) {
    if (SampleDiscrete({0.5f, 0.5f}, u, nullptr, &u) == 0)
        return -r + r * SampleLinear(u, 0, 1);
    else
        return r * SampleLinear(u, 1, 0);
}

PBRT_CPU_GPU inline Float TentPDF(Float x, Float r) {
    if (std::abs(x) >= r)
        return 0;
    return 1 / r - std::abs(x) / Sqr(r);
}

PBRT_CPU_GPU
inline Float InvertTentSample(Float x, Float r) {
    if (x <= 0)
        return (1 - InvertLinearSample(-x / r, 1, 0)) / 2;
    else
        return 0.5f + InvertLinearSample(x / r, 1, 0) / 2;
}

PBRT_CPU_GPU inline Float ExponentialPDF(Float x, Float a) {
    DCHECK_GT(a, 0);
    return a * math::exp(-a * x);
}

PBRT_CPU_GPU inline Float SampleExponential(Float u, Float a) {
    DCHECK_GT(a, 0);
    return -math::log1p(-u) / a;
}

PBRT_CPU_GPU inline Float InvertExponentialSample(Float x, Float a) {
    DCHECK_GT(a, 0);
    return -math::expm1(-a * x);
}

PBRT_CPU_GPU inline Float NormalPDF(Float x, Float mu = 0, Float sigma = 1) {
    return Gaussian(x, mu, sigma);
}

PBRT_CPU_GPU inline Float SampleNormal(Float u, Float mu = 0, Float sigma = 1) {
    return mu + Sqrt2 * sigma * ErfInv(2 * u - 1);
}

PBRT_CPU_GPU
inline Float InvertNormalSample(Float x, Float mu = 0, Float sigma = 1) {
    return 0.5f * (1 + math::erf((x - mu) / (sigma * Sqrt2)));
}

PBRT_CPU_GPU inline Point2f SampleTwoNormal(Point2f u, Float mu = 0, Float sigma = 1) {
    Float r2 = -2 * math::log1p(-u[0]); // log(1-u[0]), robustly.
    return {mu + sigma * std::sqrt(r2) * math::cos(2 * Pi * u[1]),
            mu + sigma * std::sqrt(r2) * math::sin(2 * Pi * u[1])};
}

PBRT_CPU_GPU inline Float LogisticPDF(Float x, Float s) {
    x = std::abs(x);
    return math::exp(-x / s) / (s * Sqr(1 + math::exp(-x / s)));
}

PBRT_CPU_GPU inline Float SampleLogistic(Float u, Float s) {
    return -s * math::log(1 / u - 1);
}

PBRT_CPU_GPU inline Float InvertLogisticSample(Float x, Float s) {
    return 1 / (1 + math::exp(-x / s));
}

PBRT_CPU_GPU inline Float TrimmedLogisticPDF(Float x, Float s, Float a, Float b) {
    if (x < a || x > b)
        return 0;
    auto P = [&](Float x) { return InvertLogisticSample(x, s); };
    return Logistic(x, s) / (P(b) - P(a));
}

PBRT_CPU_GPU inline Float SampleTrimmedLogistic(Float u, Float s, Float a, Float b) {
    DCHECK_LT(a, b);
    auto P = [&](Float x) { return InvertLogisticSample(x, s); };
    u = Lerp(u, P(a), P(b));
    Float x = SampleLogistic(u, s);
    DCHECK(!IsNaN(x));
    return Clamp(x, a, b);
}

PBRT_CPU_GPU inline Float InvertTrimmedLogisticSample(Float x, Float s, Float a,
                                                      Float b) {
    DCHECK(a <= x && x <= b);
    auto P = [&](Float x) { return InvertLogisticSample(x, s); };
    return (P(x) - P(a)) / (P(b) - P(a));
}

PBRT_CPU_GPU inline Float SmoothStepPDF(Float x, Float a, Float b) {
    if (x < a || x > b)
        return 0;
    DCHECK_LT(a, b);
    return (2 / (b - a)) * SmoothStep(x, a, b);
}

PBRT_CPU_GPU inline Float SampleSmoothStep(Float u, Float a, Float b) {
    DCHECK_LT(a, b);
    auto cdfMinusU = [=](Float x) -> std::pair<Float, Float> {
        Float t = (x - a) / (b - a);
        Float P = 2 * Pow<3>(t) - Pow<4>(t);
        Float PDeriv = SmoothStepPDF(x, a, b);
        return {P - u, PDeriv};
    };
    return NewtonBisection(a, b, cdfMinusU);
}

PBRT_CPU_GPU inline Float InvertSmoothStepSample(Float x, Float a, Float b) {
    Float t = (x - a) / (b - a);
    auto P = [&](Float x) { return 2 * Pow<3>(t) - Pow<4>(t); };
    return (P(x) - P(a)) / (P(b) - P(a));
}

PBRT_CPU_GPU inline Point2f SampleUniformDiskPolar(Point2f u) {
    Float r = std::sqrt(u[0]);
    Float theta = 2 * Pi * u[1];
    return {r * math::cos(theta), r * math::sin(theta)};
}

PBRT_CPU_GPU
inline Point2f InvertUniformDiskPolarSample(Point2f p) {
    Float phi = math::atan2(p.y, p.x);
    if (phi < 0)
        phi += 2 * Pi;
    return Point2f(Sqr(p.x) + Sqr(p.y), phi / (2 * Pi));
}

PBRT_CPU_GPU inline Point2f SampleUniformDiskConcentric(Point2f u) {
    // Map _u_ to $[-1,1]^2$ and handle degeneracy at the origin
    Point2f uOffset = 2 * u - Vector2f(1, 1);
    if (uOffset.x == 0 && uOffset.y == 0)
        return {0, 0};

    // Apply concentric mapping to point
    Float theta, r;
    if (std::abs(uOffset.x) > std::abs(uOffset.y)) {
        r = uOffset.x;
        theta = PiOver4 * (uOffset.y / uOffset.x);
    } else {
        r = uOffset.y;
        theta = PiOver2 - PiOver4 * (uOffset.x / uOffset.y);
    }
    return r * Point2f(math::cos(theta), math::sin(theta));
}

PBRT_CPU_GPU
inline Point2f InvertUniformDiskConcentricSample(Point2f p) {
    Float theta = math::atan2(p.y, p.x);  // -pi -> pi
    Float r = std::sqrt(Sqr(p.x) + Sqr(p.y));

    Point2f uo;
    // TODO: can we make this less branchy?
    if (std::abs(theta) < PiOver4 || std::abs(theta) > 3 * PiOver4) {
        uo.x = r = pstd::copysign(r, p.x);
        if (p.x < 0) {
            if (p.y < 0) {
                uo.y = (Pi + theta) * r / PiOver4;
            } else {
                uo.y = (theta - Pi) * r / PiOver4;
            }
        } else {
            uo.y = (theta * r) / PiOver4;
        }
    } else {
        uo.y = r = pstd::copysign(r, p.y);
        if (p.y < 0) {
            uo.x = -(PiOver2 + theta) * r / PiOver4;
        } else {
            uo.x = (PiOver2 - theta) * r / PiOver4;
        }
    }

    return {(uo.x + 1) / 2, (uo.y + 1) / 2};
}

PBRT_CPU_GPU inline Vector3f SampleUniformHemisphere(Point2f u) {
    Float z = u[0];
    Float r = SafeSqrt(1 - Sqr(z));
    Float phi = 2 * Pi * u[1];
    return {r * math::cos(phi), r * math::sin(phi), z};
}

PBRT_CPU_GPU inline Float UniformHemispherePDF() {
    return Inv2Pi;
}

PBRT_CPU_GPU inline Point2f InvertUniformHemisphereSample(Vector3f w) {
    Float phi = math::atan2(w.y, w.x);
    if (phi < 0)
        phi += 2 * Pi;
    return Point2f(w.z, phi / (2 * Pi));
}

PBRT_CPU_GPU inline Vector3f SampleUniformSphere(Point2f u) {
    Float z = 1 - 2 * u[0];
    Float r = SafeSqrt(1 - Sqr(z));
    Float phi = 2 * Pi * u[1];
    return {r * math::cos(phi), r * math::sin(phi), z};
}

PBRT_CPU_GPU inline Float UniformSpherePDF() {
    return Inv4Pi;
}

PBRT_CPU_GPU inline Point2f InvertUniformSphereSample(Vector3f w) {
    Float phi = math::atan2(w.y, w.x);
    if (phi < 0)
        phi += 2 * Pi;
    return Point2f((1 - w.z) / 2, phi / (2 * Pi));
}

PBRT_CPU_GPU inline Vector3f SampleCosineHemisphere(Point2f u) {
    Point2f d = SampleUniformDiskConcentric(u);
    // Round both squares separately; contraction can flip PDF == 0 at the rim.
    Float z = SafeSqrt((Float(1) - d.x * d.x) - d.y * d.y);
    return Vector3f(d.x, d.y, z);
}

PBRT_CPU_GPU inline Float CosineHemispherePDF(Float cosTheta) {
    return cosTheta * InvPi;
}

PBRT_CPU_GPU inline Point2f InvertCosineHemisphereSample(Vector3f w) {
    return InvertUniformDiskConcentricSample({w.x, w.y});
}

PBRT_CPU_GPU inline Float UniformConePDF(Float cosThetaMax) {
    return 1 / (2 * Pi * (1 - cosThetaMax));
}

PBRT_CPU_GPU inline Vector3f SampleUniformCone(Point2f u, Float cosThetaMax) {
    Float cosTheta = (1 - u[0]) + u[0] * cosThetaMax;
    Float sinTheta = SafeSqrt(1 - Sqr(cosTheta));
    Float phi = u[1] * 2 * Pi;
    return SphericalDirection(sinTheta, cosTheta, phi);
}

PBRT_CPU_GPU inline Point2f InvertUniformConeSample(Vector3f w, Float cosThetaMax) {
    Float cosTheta = w.z;
    Float phi = SphericalPhi(w);
    return {(cosTheta - 1) / (cosThetaMax - 1), phi / (2 * Pi)};
}

// Sample from e^(-c x), x from 0 to xMax
PBRT_CPU_GPU
inline Float SampleTrimmedExponential(Float u, Float c, Float xMax) {
    return -math::log1p(u * math::expm1(-c * xMax)) / c;
}

PBRT_CPU_GPU
inline Float TrimmedExponentialPDF(Float x, Float c, Float xMax) {
    if (x < 0 || x > xMax)
        return 0;
    return c / -math::expm1(-c * xMax) * math::exp(-c * x);
}

PBRT_CPU_GPU
inline Float InvertTrimmedExponentialSample(Float x, Float c, Float xMax) {
    DCHECK(x >= 0 && x <= xMax);
    return math::expm1(-c * x) / math::expm1(-c * xMax);
}

PBRT_CPU_GPU
inline Vector3f SampleUniformHemisphereConcentric(Point2f u) {
    // Map uniform random numbers to $[-1,1]^2$
    Point2f uOffset = 2.f * u - Vector2f(1, 1);

    // Handle degeneracy at the origin
    if (uOffset.x == 0 && uOffset.y == 0)
        return Vector3f(0, 0, 1);

    // Apply concentric mapping to point
    Float theta, r;
    if (std::abs(uOffset.x) > std::abs(uOffset.y)) {
        r = uOffset.x;
        theta = PiOver4 * (uOffset.y / uOffset.x);
    } else {
        r = uOffset.y;
        theta = PiOver2 - PiOver4 * (uOffset.x / uOffset.y);
    }

    return Vector3f(math::cos(theta) * r * std::sqrt(2 - r * r),
                    math::sin(theta) * r * std::sqrt(2 - r * r), 1 - r * r);
}

// VarianceEstimator Definition
template <typename Float = Float>
class VarianceEstimator {
  public:
    // VarianceEstimator Public Methods
    PBRT_CPU_GPU
    void Add(Float x) {
        ++n;
        Float delta = x - mean;
        mean += delta / n;
        Float delta2 = x - mean;
        S += delta * delta2;
    }

    PBRT_CPU_GPU
    Float Mean() const { return mean; }
    PBRT_CPU_GPU
    Float Variance() const { return (n > 1) ? S / (n - 1) : 0; }
    PBRT_CPU_GPU
    int64_t Count() const { return n; }
    PBRT_CPU_GPU
    Float RelativeVariance() const {
        return (n < 1 || mean == 0) ? 0 : Variance() / Mean();
    }

    PBRT_CPU_GPU
    void Merge(const VarianceEstimator &ve) {
        if (ve.n == 0)
            return;
        S = S + ve.S + Sqr(ve.mean - mean) * n * ve.n / (n + ve.n);
        mean = (n * mean + ve.n * ve.mean) / (n + ve.n);
        n += ve.n;
    }

  private:
    // VarianceEstimator Private Members
    Float mean = 0, S = 0;
    int64_t n = 0;
};

// WeightedReservoirSampler Definition
template <typename T>
class WeightedReservoirSampler {
  public:
    // WeightedReservoirSampler Public Methods
    WeightedReservoirSampler() = default;
    PBRT_CPU_GPU
    WeightedReservoirSampler(uint64_t rngSeed) : rng(rngSeed) {}

    PBRT_CPU_GPU
    void Seed(uint64_t seed) { rng.SetSequence(seed); }

    PBRT_CPU_GPU
    bool Add(const T &sample, Float weight) {
        weightSum += weight;
        // Randomly add _sample_ to reservoir
        Float p = weight / weightSum;
        if (rng.Uniform<Float>() < p) {
            reservoir = sample;
            reservoirWeight = weight;
            return true;
        }
        DCHECK_LT(weightSum, 1e80);
        return false;
    }

    template <typename F>
    PBRT_CPU_GPU bool Add(F func, Float weight) {
        // Process weighted reservoir sample via callback
        weightSum += weight;
        Float p = weight / weightSum;
        if (rng.Uniform<Float>() < p) {
            reservoir = func();
            reservoirWeight = weight;
            return true;
        }
        DCHECK_LT(weightSum, 1e80);
        return false;
    }

    PBRT_CPU_GPU
    void Copy(const WeightedReservoirSampler &wrs) {
        weightSum = wrs.weightSum;
        reservoir = wrs.reservoir;
        reservoirWeight = wrs.reservoirWeight;
    }

    PBRT_CPU_GPU
    int HasSample() const { return weightSum > 0; }
    PBRT_CPU_GPU
    const T &GetSample() const { return reservoir; }
    PBRT_CPU_GPU
    Float SampleProbability() const { return reservoirWeight / weightSum; }
    PBRT_CPU_GPU
    Float WeightSum() const { return weightSum; }

    PBRT_CPU_GPU
    void Reset() { reservoirWeight = weightSum = 0; }

    PBRT_CPU_GPU
    void Merge(const WeightedReservoirSampler &wrs) {
        DCHECK_LE(weightSum + wrs.WeightSum(), 1e80);
        if (wrs.HasSample() && Add(wrs.reservoir, wrs.weightSum))
            reservoirWeight = wrs.reservoirWeight;
    }

    std::string ToString() const {
        return StringPrintf("[ WeightedReservoirSampler rng: %s "
                            "weightSum: %f reservoir: %s reservoirWeight: %f ]",
                            rng, weightSum, reservoir, reservoirWeight);
    }

  private:
    // WeightedReservoirSampler Private Members
    RNG rng;
    Float weightSum = 0;
    Float reservoirWeight = 0;
    T reservoir{};
};

// Branchless binary search matching pbrt::FindInterval(sz, pred) bit-for-bit
template <typename Predicate>
PBRT_CPU_GPU inline size_t FindIntervalBranchless(size_t sz, const Predicate &pred) {
    if (sz < 2)
        return 0;
    size_t base = 0;
    size_t len = sz - 1;
    while (len > 1) {
        size_t half = len >> 1;
        base = pred(base + half) ? (base + half) : base;
        len -= half;
    }
    return base;
}

template <typename Predicate>
PBRT_CPU_GPU inline size_t FindIntervalBranchlessRange(size_t lo, size_t hi,
                                                       const Predicate &pred) {
    size_t base = lo;
    size_t len = hi - lo + 1;
    while (len > 1) {
        size_t half = len >> 1;
        base = pred(base + half) ? (base + half) : base;
        len -= half;
    }
    return base;
}

// Last entry <= x in sorted array v[0..sz-1], matching FindIntervalBranchlessRange(lo, hi, v[i] <= x).
template <typename T>
PBRT_CPU_GPU inline size_t FindIntervalSortedFloatLE(const T *v, size_t sz, Float x,
                                                     size_t lo, size_t hi) {
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__AVX__)
    if constexpr (std::is_same_v<T, float>) {
        if (sz >= 17) {
            size_t nCand = sz - 1;
            if (hi >= nCand)
                hi = nCand - 1;
            if (lo >= hi)
                return lo;
            for (size_t span = hi - lo; span >= 16; span >>= 1) {
                size_t mid = lo + (span + 1) / 2;
                lo = (v[mid] <= x) ? mid : lo;
            }
            size_t start = std::min(lo, nCand - 16);
            __m256 vx = _mm256_set1_ps(x);
            __m256 a = _mm256_loadu_ps(v + start);
            __m256 b = _mm256_loadu_ps(v + start + 8);
            uint32_t m0 = uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(a, vx, _CMP_LE_OQ)));
            uint32_t m1 = uint32_t(_mm256_movemask_ps(_mm256_cmp_ps(b, vx, _CMP_LE_OQ)));
#ifdef _MSC_VER
            int count = int(__popcnt(m0 | (m1 << 8)));
#else
            int count = __builtin_popcount(m0 | (m1 << 8));
#endif
            int idx = std::max(int(lo), int(start) + count - 1);
            return std::min(hi, size_t(idx));
        }
    }
#endif
    return FindIntervalBranchlessRange(lo, hi, [&](size_t i) { return v[i] <= x; });
}

// PiecewiseConstant1D Definition
class PiecewiseConstant1D {
  public:
    static constexpr int GuideSize = 128;

    // PiecewiseConstant1D Public Methods
    PBRT_CPU_GPU
    size_t BytesUsed() const {
        return (func.capacity() + cdf.capacity()) * sizeof(Float) +
               guide.capacity() * sizeof(uint16_t);
    }

    static void TestCompareDistributions(const PiecewiseConstant1D &da,
                                         const PiecewiseConstant1D &db, Float eps = 1e-5);

    std::string ToString() const {
        return StringPrintf("[ PiecewiseConstant1D func: %s cdf: %s "
                            "min: %f max: %f funcInt: %f ]",
                            func, cdf, min, max, funcInt);
    }

    PiecewiseConstant1D() = default;
    PiecewiseConstant1D(Allocator alloc) : func(alloc), cdf(alloc), guide(alloc) {}
    PiecewiseConstant1D(pstd::span<const Float> f, Allocator alloc = {})
        : PiecewiseConstant1D(f, 0., 1., alloc) {}

    PiecewiseConstant1D(pstd::span<const Float> f, Float min, Float max,
                        Allocator alloc = {})
        : func(f.begin(), f.end(), alloc),
          cdf(f.size() + 1, alloc),
          guide(alloc),
          min(min),
          max(max) {
        CHECK_GT(max, min);
        // Take absolute value of _func_
        for (Float &f : func)
            f = std::abs(f);

        // Compute integral of step function at $x_i$
        cdf[0] = 0;
        size_t n = f.size();
        for (size_t i = 1; i < n + 1; ++i) {
            CHECK_GE(func[i - 1], 0);
            cdf[i] = cdf[i - 1] + func[i - 1] * (max - min) / n;
        }

        // Transform step function integral into CDF
        funcInt = cdf[n];
        if (funcInt == 0)
            for (size_t i = 1; i < n + 1; ++i)
                cdf[i] = Float(i) / Float(n);
        else
            for (size_t i = 1; i < n + 1; ++i)
                cdf[i] /= funcInt;

        // Build compact 128-entry inverse-CDF guide table for exact bracketed lookup
        if (n > 16 && n <= 65535) {
            guide.resize(GuideSize + 1);
            guide[0] = 0;
            size_t k = 0;
            for (int b = 1; b < GuideSize; ++b) {
                Float tb = Float(b) / Float(GuideSize);
                while (k + 1 < n && cdf[k + 1] <= tb)
                    ++k;
                guide[b] = uint16_t(k);
            }
            guide[GuideSize] = uint16_t(n - 1);
        }
    }

    PBRT_CPU_GPU
    Float Integral() const { return funcInt; }
    PBRT_CPU_GPU
    size_t size() const { return func.size(); }

    PBRT_CPU_GPU
    Float Sample(Float u, Float *pdf = nullptr, int *offset = nullptr) const {
        return Lerp(SampleUnit(u, pdf, offset), min, max);
    }

    // Return the normalized coordinate before mapping it to the domain.
    // The PDF and offset still refer to the original distribution.
    PBRT_CPU_GPU
    Float SampleUnit(Float u, Float *pdf, int *offset) const {
        // Find surrounding CDF segments and _offset_
        int o;
        if (!guide.empty()) {
            int b = (u > 0) ? std::min<int>(int(u * GuideSize), GuideSize - 1) : 0;
            o = (int)FindIntervalSortedFloatLE(cdf.data(), cdf.size(), u, guide[b],
                                               guide[b + 1]);
        } else {
            o = (int)FindIntervalSortedFloatLE(cdf.data(), cdf.size(), u, 0,
                                               cdf.size() > 1 ? cdf.size() - 2 : 0);
        }
        if (offset)
            *offset = o;

        // Compute offset along CDF segment
        Float du = u - cdf[o];
        Float dcdf = cdf[o + 1] - cdf[o];
        if (dcdf > 0)
            du /= dcdf;
        DCHECK(!IsNaN(du));

        // Compute PDF for sampled offset
        if (pdf) {
            *pdf = (funcInt > 0) ? func[o] / funcInt : Float(0);
        }

        // Divide as in v4: a rounded reciprocal can change the texel at a boundary.
        return (o + du) / size();
    }

    PBRT_CPU_GPU
    pstd::optional<Float> Invert(Float x) const {
        // Compute offset to CDF values that bracket $x$
        if (x < min || x > max)
            return {};
        Float c = (x - min) / (max - min) * func.size();
        int offset = Clamp(int(c), 0, func.size() - 1);
        DCHECK(offset >= 0 && offset + 1 < cdf.size());

        // Linearly interpolate between adjacent CDF values to find sample value
        Float delta = c - offset;
        return Lerp(delta, cdf[offset], cdf[offset + 1]);
    }

    // PiecewiseConstant1D Public Members
    pstd::vector<Float> func, cdf;
    pstd::vector<uint16_t> guide;
    Float min, max;
    Float funcInt = 0;
};

// PiecewiseConstant2D Definition
class PiecewiseConstant2D {
  public:
    static constexpr int GuideSize = 128;

    // PiecewiseConstant2D Public Methods
    PiecewiseConstant2D() = default;
    PiecewiseConstant2D(Allocator alloc)
        : condFunc(alloc),
          condCDF(alloc),
          condGuide(alloc),
          pMarginal(alloc) {}
    PiecewiseConstant2D(pstd::span<const Float> data, int nx, int ny,
                        Allocator alloc = {})
        : PiecewiseConstant2D(data, nx, ny, Bounds2f(Point2f(0, 0), Point2f(1, 1)),
                              alloc) {}
    explicit PiecewiseConstant2D(const Array2D<Float> &data, Allocator alloc = {})
        : PiecewiseConstant2D(pstd::span<const Float>(data), data.XSize(), data.YSize(),
                              alloc) {}
    PiecewiseConstant2D(const Array2D<Float> &data, Bounds2f domain, Allocator alloc = {})
        : PiecewiseConstant2D(pstd::span<const Float>(data), data.XSize(), data.YSize(),
                              domain, alloc) {}

    PBRT_CPU_GPU
    size_t BytesUsed() const {
        return (condFunc.capacity() + condCDF.capacity()) * sizeof(Float) +
               condGuide.capacity() * sizeof(uint16_t) + pMarginal.BytesUsed();
    }

    PBRT_CPU_GPU
    Bounds2f Domain() const { return domain; }

    PBRT_CPU_GPU
    Point2i Resolution() const { return {nu, nv}; }

    std::string ToString() const {
        return StringPrintf("[ PiecewiseConstant2D domain: %s nu: %d nv: %d "
                            "pMarginal: %s ]",
                            domain, nu, nv, pMarginal);
    }
    static void TestCompareDistributions(const PiecewiseConstant2D &da,
                                         const PiecewiseConstant2D &db, Float eps = 1e-5);

    PiecewiseConstant2D(pstd::span<const Float> func, int nu, int nv, Bounds2f domain,
                        Allocator alloc = {})
        : domain(domain),
          nu(nu),
          nv(nv),
          condFunc(size_t(nu) * size_t(nv), alloc),
          condCDF(size_t(nu + 1) * size_t(nv), alloc),
          condGuide(alloc),
          pMarginal(alloc) {
        CHECK_EQ(func.size(), (size_t)nu * (size_t)nv);
        CHECK_GT(domain.pMax[0], domain.pMin[0]);

        bool useGuide = (nu > 16 && nu <= 65535);
        if (useGuide)
            condGuide.resize(size_t(nv) * (GuideSize + 1));

        pstd::vector<Float> marginalFunc(nv);
        Float minU = domain.pMin[0], maxU = domain.pMax[0];
        Float spanU = maxU - minU;
        auto buildRow = [&](int v) {
            Float *rowFunc = condFunc.data() + size_t(v) * nu;
            Float *rowCdf = condCDF.data() + size_t(v) * (nu + 1);
            const Float *src = func.data() + size_t(v) * nu;

            rowCdf[0] = 0;
            for (int u = 0; u < nu; ++u) {
                Float val = std::abs(src[u]);
                CHECK_GE(val, 0);
                rowFunc[u] = val;
                rowCdf[u + 1] = rowCdf[u] + val * spanU / nu;
            }

            Float rowInt = rowCdf[nu];
            marginalFunc[v] = rowInt;
            if (rowInt == 0)
                for (int i = 1; i <= nu; ++i)
                    rowCdf[i] = Float(i) / Float(nu);
            else
                for (int i = 1; i <= nu; ++i)
                    rowCdf[i] /= rowInt;

            if (useGuide) {
                uint16_t *rowGuide = condGuide.data() + size_t(v) * (GuideSize + 1);
                rowGuide[0] = 0;
                int k = 0;
                for (int b = 1; b < GuideSize; ++b) {
                    Float tb = Float(b) / Float(GuideSize);
                    while (k + 1 < nu && rowCdf[k + 1] <= tb)
                        ++k;
                    rowGuide[b] = uint16_t(k);
                }
                rowGuide[GuideSize] = uint16_t(nu - 1);
            }
        };
#ifndef PBRT_IS_GPU_CODE
        if (nv >= 64) {
            ParallelFor(0, nv, [&](int64_t v) { buildRow(int(v)); });
        } else
#endif
        {
            for (int v = 0; v < nv; ++v)
                buildRow(v);
        }

        // Compute marginal sampling distribution $p[\tilde{v}]$
        pMarginal =
            PiecewiseConstant1D(marginalFunc, domain.pMin[1], domain.pMax[1], alloc);
    }

    PBRT_CPU_GPU
    Float Integral() const { return pMarginal.Integral(); }

    PBRT_CPU_GPU
    Point2f Sample(Point2f u, Float *pdf = nullptr, Point2i *offset = nullptr) const {
        return domain.Lerp(SampleUnit(u, pdf, offset));
    }

    // As in PiecewiseConstant1D, only the returned coordinates are normalized.
    PBRT_CPU_GPU
    Point2f SampleUnit(Point2f u, Float *pdf, Point2i *offset) const {
        Float pdfs[2];
        Point2i uv;
        Float d1 = pMarginal.SampleUnit(u[1], pdf ? &pdfs[1] : nullptr, &uv[1]);

        const Float *rowCdf = condCDF.data() + size_t(uv[1]) * (nu + 1);
        int o;
        if (!condGuide.empty()) {
            const uint16_t *g = condGuide.data() + size_t(uv[1]) * (GuideSize + 1);
            int b = (u[0] > 0) ? std::min<int>(int(u[0] * GuideSize), GuideSize - 1) : 0;
            o = (int)FindIntervalSortedFloatLE(rowCdf, size_t(nu + 1), u[0], g[b],
                                               g[b + 1]);
        } else {
            o = (int)FindIntervalSortedFloatLE(rowCdf, size_t(nu + 1), u[0], 0,
                                               nu > 0 ? size_t(nu - 1) : 0);
        }
        uv[0] = o;

        Float du = u[0] - rowCdf[o];
        Float dcdf = rowCdf[o + 1] - rowCdf[o];
        if (dcdf > 0)
            du /= dcdf;
        DCHECK(!IsNaN(du));

        if (pdf) {
            Float f = condFunc[size_t(uv[1]) * nu + o];
            Float rowInt = pMarginal.func[uv[1]];
            pdfs[0] = (rowInt > 0) ? f / rowInt : Float(0);
            *pdf = pdfs[0] * pdfs[1];
        }
        if (offset)
            *offset = uv;
        Float d0 = (o + du) / nu;
        return Point2f(d0, d1);
    }

    PBRT_CPU_GPU
    Float PDF(Point2f pr) const {
        Point2f p = Point2f(domain.Offset(pr));
        int iu = Clamp(int(p[0] * nu), 0, nu - 1);
        int iv = Clamp(int(p[1] * nv), 0, nv - 1);
        return condFunc[size_t(iv) * nu + iu] / pMarginal.Integral();
    }

    PBRT_CPU_GPU
    pstd::optional<Point2f> Invert(Point2f p) const {
        pstd::optional<Float> mInv = pMarginal.Invert(p[1]);
        if (!mInv)
            return {};
        Float p1o = (p[1] - domain.pMin[1]) / (domain.pMax[1] - domain.pMin[1]);
        if (p1o < 0 || p1o > 1)
            return {};
        int vOffset = Clamp(p1o * nv, 0, nv - 1);
        if (p[0] < domain.pMin[0] || p[0] > domain.pMax[0])
            return {};
        Float c = (p[0] - domain.pMin[0]) / (domain.pMax[0] - domain.pMin[0]) * nu;
        int uOffset = Clamp(int(c), 0, nu - 1);
        const Float *rowCdf = condCDF.data() + size_t(vOffset) * (nu + 1);
        Float delta = c - uOffset;
        return Point2f(Lerp(delta, rowCdf[uOffset], rowCdf[uOffset + 1]), *mInv);
    }

  private:
    // PiecewiseConstant2D Private Members
    Bounds2f domain;
    int nu = 0, nv = 0;
    pstd::vector<Float> condFunc, condCDF;
    pstd::vector<uint16_t> condGuide;
    PiecewiseConstant1D pMarginal;
};

// AliasTable Definition
class AliasTable {
  public:
    // AliasTable Public Methods
    AliasTable() = default;
    AliasTable(Allocator alloc = {}) : bins(alloc) {}
    AliasTable(pstd::span<const Float> weights, Allocator alloc = {});

    PBRT_CPU_GPU
    int Sample(Float u, Float *pmf = nullptr, Float *uRemapped = nullptr) const;
    std::string ToString() const;

    PBRT_CPU_GPU
    size_t size() const { return bins.size(); }
    PBRT_CPU_GPU
    Float PMF(int index) const { return bins[index].p; }

  private:
    // AliasTable Private Members
    struct Bin {
        Float q, p;
        int alias;
    };
    pstd::vector<Bin> bins;
};

// SummedAreaTable Definition
class SummedAreaTable {
  public:
    // SummedAreaTable Public Methods
    SummedAreaTable(Allocator alloc) : sum(alloc) {}
    SummedAreaTable(const Array2D<Float> &values, Allocator alloc = {})
        : sum(values.XSize(), values.YSize(), alloc) {
        sum(0, 0) = values(0, 0);
        // Compute sums along first row and column
        for (int x = 1; x < sum.XSize(); ++x)
            sum(x, 0) = values(x, 0) + sum(x - 1, 0);
        for (int y = 1; y < sum.YSize(); ++y)
            sum(0, y) = values(0, y) + sum(0, y - 1);

        // Compute sums for the remainder of the entries
        for (int y = 1; y < sum.YSize(); ++y)
            for (int x = 1; x < sum.XSize(); ++x)
                sum(x, y) =
                    (values(x, y) + sum(x - 1, y) + sum(x, y - 1) - sum(x - 1, y - 1));
    }

    // A partial cell can be lost if a large prefix is interpolated first.
    // Subtract the integer prefixes before weighting the clipped strips.
    PBRT_CPU_GPU
    Float Integral(Bounds2f extent) const {
        Point2f lo = extent.pMin, hi = extent.pMax;
        if (!(lo.x < hi.x && lo.y < hi.y))
            return 0;
        int nx = sum.XSize(), ny = sum.YSize();
        double x0 = GridCoordinate(lo.x, nx), x1 = GridCoordinate(hi.x, nx);
        double y0 = GridCoordinate(lo.y, ny), y1 = GridCoordinate(hi.y, ny);
        double s;
        if (Thin(lo.x, hi.x, nx, x0, x1) || Thin(lo.y, hi.y, ny, y0, y1)) {
            CellSpan x = Cells(lo.x, hi.x, nx, x0, x1);
            CellSpan y = Cells(lo.y, hi.y, ny, y0, y1);
            s = x.first * Strip(x.a, x.a + 1, y);
            if (x.b > x.a + 1)
                s += Strip(x.a + 1, x.b, y);
            if (x.b > x.a)
                s += x.last * Strip(x.b, x.b + 1, y);
        } else {
            s = (Lookup(x1, y1) - Lookup(x0, y1)) + (Lookup(x0, y0) - Lookup(x1, y0));
        }
        return std::max<Float>(s / (double(nx) * ny), 0);
    }

    std::string ToString() const;

  private:
    friend class WindowedPiecewiseConstant2D;

    PBRT_CPU_GPU
    double ColumnInterval(int x, Float lo, Float hi, double a, double bottom) const {
        if (!(lo < hi))
            return 0;
        int n = sum.YSize();
        double b = GridCoordinate(hi, n);
        if (Thin(lo, hi, n, a, b))
            return Strip(x, x + 1, Cells(lo, hi, n, a, b));
        return ColumnPrefix(x, b) - bottom;
    }

    // Inclusive occupied cell indices and the two fractional widths.
    struct CellSpan {
        int a, b;
        double first, last;
    };

    // Use the four-corner formula when both axes contain a whole cell.
    // A span longer than two cells always contains at least one full cell.
    PBRT_CPU_GPU
    static bool Thin(Float lo, Float hi, int n, double a, double b) {
        if (b - a > 2)
            return false;
        // k is the first grid boundary at or above the clipped low end.
        int k = int(a);
        if (lo > Float(k) / n)
            ++k;
        return k >= n || hi < Float(k + 1) / n;
    }

    PBRT_CPU_GPU
    static CellSpan Cells(Float lo, Float hi, int n, double a, double b) {
        int i = std::min(int(a), n - 1), j = std::min(int(b), n - 1);
        if (i > 0 && lo < Float(i) / n)
            --i;
        else if (i < n - 1 && lo >= Float(i + 1) / n)
            ++i;
        if (j > 0 && hi <= Float(j) / n)
            --j;
        else if (j < n - 1 && hi > Float(j + 1) / n)
            ++j;
        bool cutLeft = lo > Float(i) / n, cutRight = hi < Float(j + 1) / n;
        if (i == j) {
            bool thin = cutLeft || cutRight;
            return {i, j, thin ? (double(hi) - lo) * n : 1, 0};
        }
        double first = cutLeft ? (double(Float(i + 1) / n) - lo) * n : 1;
        double last = cutRight ? (double(hi) - Float(j) / n) * n : 1;
        return {i, j, first, last};
    }

    PBRT_CPU_GPU
    double Strip(int x0, int x1, CellSpan y) const {
        auto prefix = [&](int j) { return LookupInt(x1, j) - LookupInt(x0, j); };
        double a = prefix(y.a), b = prefix(y.a + 1);
        double s = y.first * (b - a);
        if (y.b > y.a) {
            double c = b;
            if (y.b > y.a + 1) {
                c = prefix(y.b);
                s += c - b;
            }
            s += y.last * (prefix(y.b + 1) - c);
        }
        return s;
    }

    // Take the difference at integer column boundaries before interpolating
    // in y. Reconstructing x via k / width can include a bright neighbor.
    PBRT_CPU_GPU
    double ColumnPrefix(int column, double row) const {
        int i = int(row);
        double dy = row - i;
        double a = LookupInt(column + 1, i) - LookupInt(column, i);
        double b = LookupInt(column + 1, i + 1) - LookupInt(column, i + 1);
        return (1 - dy) * a + dy * b;
    }

    // A window edge represented by Float(k) / n belongs exactly on k.
    // Keep neighboring representable coordinates at their fractional positions.
    PBRT_CPU_GPU
    static double GridCoordinate(double p, int n) {
        double q = p * n;
        if ((n & (n - 1)) != 0) {
            int k = int(q + .5);
            if (p == Float(k) / n)
                return k;
        }
        return q;
    }

    PBRT_CPU_GPU
    double Lookup(double x, double y) const {
        int x0 = (int)x, y0 = (int)y;

        // Bilinearly interpolate between surrounding table values
        double v00 = LookupInt(x0, y0), v10 = LookupInt(x0 + 1, y0);
        double v01 = LookupInt(x0, y0 + 1), v11 = LookupInt(x0 + 1, y0 + 1);
        double dx = x - int(x), dy = y - int(y);
        return (1 - dx) * (1 - dy) * v00 + (1 - dx) * dy * v01 + dx * (1 - dy) * v10 +
               dx * dy * v11;
    }

    PBRT_CPU_GPU
    double LookupInt(int x, int y) const {
        // Return zero at lower boundaries
        if (x == 0 || y == 0)
            return 0;

        // Reindex $(x,y)$ and return actual stored value
        x = std::min(x - 1, sum.XSize() - 1);
        y = std::min(y - 1, sum.YSize() - 1);
        return sum(x, y);
    }

    // SummedAreaTable Private Members
    Array2D<double> sum;
};

// WindowedPiecewiseConstant2D Definition
class WindowedPiecewiseConstant2D {
  public:
    // WindowedPiecewiseConstant2D Public Methods
    WindowedPiecewiseConstant2D(Allocator alloc) : sat(alloc), func(alloc) {}
    WindowedPiecewiseConstant2D(Array2D<Float> f, Allocator alloc = {})
        : sat(f, alloc), func(f, alloc) {}

    PBRT_CPU_GPU
    pstd::optional<Point2f> Sample(Point2f u, Bounds2f b, Float *pdf) const {
        // Handle zero-valued function for windowed sampling
        Float bInt = sat.Integral(b);
        if (bInt == 0)
            return {};

        // Define lambda function _Px_ for marginal cumulative distribution
        auto Px = [&, this](Float x) -> Float {
            Bounds2f bx = b;
            bx.pMax.x = x;
            return sat.Integral(bx) / bInt;
        };

        // Sample marginal windowed function in $x$
        Point2f p;
        if (!SampleBisection(Px, u[0], b.pMin.x, b.pMax.x, func.XSize(), &p.x))
            return {};

        // Sample conditional windowed function in $y$
        int nx = func.XSize(), column = std::min(int(p.x * nx), nx - 1);
        double base = sat.GridCoordinate(b.pMin.y, func.YSize());
        double bottom = sat.ColumnPrefix(column, base);
        double area = double(nx) * func.YSize();
        auto columnIntegral = [&](Float y) -> Float {
            double mass = sat.ColumnInterval(column, b.pMin.y, y, base, bottom);
            return std::max<Float>(mass / area, 0);
        };
        Float condIntegral = columnIntegral(b.pMax.y);
        if (condIntegral == 0)
            return {};

        auto Py = [&](Float y) -> Float { return columnIntegral(y) / condIntegral; };
        if (!SampleBisection(Py, u[1], b.pMin.y, b.pMax.y, func.YSize(), &p.y))
            return {};

        // Compute PDF and return point sampled from windowed function
        *pdf = Eval(p) / bInt;
        return p;
    }

    PBRT_CPU_GPU
    Float PDF(Point2f p, const Bounds2f &b) const {
        if (!Inside(p, b))
            return 0;
        Float funcInt = sat.Integral(b);
        if (funcInt == 0)
            return 0;
        return Eval(p) / funcInt;
    }

  private:
    // WindowedPiecewiseConstant2D Private Methods
    template <typename CDF>
    PBRT_CPU_GPU static bool SampleBisection(CDF P, Float u, Float min, Float max,
                                            int n, Float *sample) {
        // Bisect at cell boundaries, not at floating-point midpoints. This
        // brackets a single nonempty cell even at the ends of a CDF plateau.
        int first = 0, end = n;
        Float pMin = 0, pMax = 1;
        while (end - first > 1) {
            int mid = first + (end - first) / 2;
            Float edge = Float(mid) / n;
            if (edge <= min) {
                first = mid;
                continue;
            }
            if (edge >= max) {
                end = mid;
                continue;
            }
            Float f = P(edge);
            if (u == 1 ? f < 1 : f <= u) {
                first = mid;
                min = edge;
                pMin = f;
            } else {
                end = mid;
                max = edge;
                pMax = f;
            }
        }

        // Rounding the interpolant or multiplying it by n can change cells.
        // Stay in the clipped cell, including for a one-ULP window.
        Float t = (u - pMin) / (pMax - pMin);
        Float p = Clamp(Lerp(t, min, max), min, max);
        while (p > min && first < n - 1 && int(p * n) > first)
            p = NextFloatDown(p);
        while (p < max && int(p * n) < first)
            p = NextFloatUp(p);
        *sample = p;
        return std::min(int(p * n), n - 1) == first;
    }

    PBRT_CPU_GPU
    Float Eval(Point2f p) const {
        Point2i pi(std::min<int>(p[0] * func.XSize(), func.XSize() - 1),
                   std::min<int>(p[1] * func.YSize(), func.YSize() - 1));
        return func[pi];
    }

    // WindowedPiecewiseConstant2D Private Members
    SummedAreaTable sat;
    Array2D<Float> func;
};

pstd::vector<Float> Sample1DFunction(std::function<Float(Float)> f, int nSteps,
                                     int nSamples, Float min = 0, Float max = 1,
                                     Allocator alloc = {});

Array2D<Float> Sample2DFunction(std::function<Float(Float, Float)> f, int nu, int nv,
                                int nSamples,
                                Bounds2f domain = {Point2f(0, 0), Point2f(1, 1)},
                                Allocator alloc = {});

namespace detail {

template <typename Iterator>
class IndexingIterator {
  public:
    template <typename Generator>
    PBRT_CPU_GPU IndexingIterator(int i, int n, const Generator *) : i(i), n(n) {}

    PBRT_CPU_GPU
    bool operator==(const Iterator &it) const { return i == it.i; }
    PBRT_CPU_GPU
    bool operator!=(const Iterator &it) const { return !(*this == it); }
    PBRT_CPU_GPU
    Iterator &operator++() {
        ++i;
        return (Iterator &)*this;
    }
    PBRT_CPU_GPU
    Iterator operator++(int) const {
        Iterator it = *this;
        return ++it;
    }

  protected:
    int i, n;
};

template <typename Generator, typename Iterator>
class IndexingGenerator {
  public:
    PBRT_CPU_GPU
    IndexingGenerator(int n) : n(n) {}
    PBRT_CPU_GPU
    Iterator begin() const { return Iterator(0, n, (const Generator *)this); }
    PBRT_CPU_GPU
    Iterator end() const { return Iterator(n, n, (const Generator *)this); }

  protected:
    int n;
};

class Uniform1DIter;
class Uniform2DIter;
class Uniform3DIter;
class Hammersley2DIter;
class Hammersley3DIter;
class Stratified1DIter;
class Stratified2DIter;
class Stratified3DIter;
template <typename Iterator>
class RNGIterator;

template <typename Generator, typename Iterator>
class RNGGenerator : public IndexingGenerator<Generator, Iterator> {
  public:
    PBRT_CPU_GPU
    RNGGenerator(int n, uint64_t sequenceIndex = 0, uint64_t seed = PCG32_DEFAULT_STATE)
        : IndexingGenerator<Generator, Iterator>(n),
          sequenceIndex(sequenceIndex),
          seed(seed) {}

  protected:
    friend RNGIterator<Iterator>;
    uint64_t sequenceIndex, seed;
};

template <typename Iterator>
class RNGIterator : public IndexingIterator<Iterator> {
  public:
    template <typename Generator>
    PBRT_CPU_GPU RNGIterator(int i, int n,
                             const RNGGenerator<Generator, Iterator> *generator)
        : IndexingIterator<Iterator>(i, n, generator), rng(generator->sequenceIndex) {}

  protected:
    RNG rng;
};

}  // namespace detail

class Uniform1D : public detail::RNGGenerator<Uniform1D, detail::Uniform1DIter> {
  public:
    using detail::RNGGenerator<Uniform1D, detail::Uniform1DIter>::RNGGenerator;
};

class Uniform2D : public detail::RNGGenerator<Uniform2D, detail::Uniform2DIter> {
  public:
    using detail::RNGGenerator<Uniform2D, detail::Uniform2DIter>::RNGGenerator;
};

class Uniform3D : public detail::RNGGenerator<Uniform3D, detail::Uniform3DIter> {
  public:
    using detail::RNGGenerator<Uniform3D, detail::Uniform3DIter>::RNGGenerator;
};

class Hammersley2D
    : public detail::IndexingGenerator<Hammersley2D, detail::Hammersley2DIter> {
  public:
    using detail::IndexingGenerator<Hammersley2D,
                                    detail::Hammersley2DIter>::IndexingGenerator;
};

class Hammersley3D
    : public detail::IndexingGenerator<Hammersley3D, detail::Hammersley3DIter> {
  public:
    using detail::IndexingGenerator<Hammersley3D,
                                    detail::Hammersley3DIter>::IndexingGenerator;
};

class Stratified1D : public detail::RNGGenerator<Stratified1D, detail::Stratified1DIter> {
  public:
    using detail::RNGGenerator<Stratified1D, detail::Stratified1DIter>::RNGGenerator;
};

class Stratified2D : public detail::RNGGenerator<Stratified2D, detail::Stratified2DIter> {
  public:
    PBRT_CPU_GPU
    Stratified2D(int nx, int ny, uint64_t sequenceIndex = 0,
                 uint64_t seed = PCG32_DEFAULT_STATE)
        : detail::RNGGenerator<Stratified2D, detail::Stratified2DIter>(
              nx * ny, sequenceIndex, seed),
          nx(nx),
          ny(ny) {}

  private:
    friend detail::Stratified2DIter;
    int nx, ny;
};

class Stratified3D : public detail::RNGGenerator<Stratified3D, detail::Stratified3DIter> {
  public:
    PBRT_CPU_GPU
    Stratified3D(int nx, int ny, int nz, uint64_t sequenceIndex = 0,
                 uint64_t seed = PCG32_DEFAULT_STATE)
        : detail::RNGGenerator<Stratified3D, detail::Stratified3DIter>(
              nx * ny * nz, sequenceIndex, seed),
          nx(nx),
          ny(ny),
          nz(nz) {}

  private:
    friend detail::Stratified3DIter;
    int nx, ny, nz;
};

namespace detail {

class Uniform1DIter : public RNGIterator<Uniform1DIter> {
  public:
    using RNGIterator<Uniform1DIter>::RNGIterator;
    PBRT_CPU_GPU
    Float operator*() { return rng.Uniform<Float>(); }
};

class Uniform2DIter : public RNGIterator<Uniform2DIter> {
  public:
    using RNGIterator<Uniform2DIter>::RNGIterator;
    PBRT_CPU_GPU
    Point2f operator*() { return {rng.Uniform<Float>(), rng.Uniform<Float>()}; }
};

class Uniform3DIter : public RNGIterator<Uniform3DIter> {
  public:
    using RNGIterator<Uniform3DIter>::RNGIterator;
    PBRT_CPU_GPU
    Point3f operator*() {
        return {rng.Uniform<Float>(), rng.Uniform<Float>(), rng.Uniform<Float>()};
    }
};

class Stratified1DIter : public RNGIterator<Stratified1DIter> {
  public:
    using RNGIterator<Stratified1DIter>::RNGIterator;
    PBRT_CPU_GPU
    Float operator*() { return (i + rng.Uniform<Float>()) / n; }
};

class Stratified2DIter : public RNGIterator<Stratified2DIter> {
  public:
    PBRT_CPU_GPU
    Stratified2DIter(int i, int n, const Stratified2D *generator)
        : RNGIterator<Stratified2DIter>(i, n, generator),
          nx(generator->nx),
          ny(generator->ny) {}

    PBRT_CPU_GPU
    Point2f operator*() {
        int ix = i % nx, iy = i / nx;
        return {(ix + rng.Uniform<Float>()) / nx, (iy + rng.Uniform<Float>()) / ny};
    }

  private:
    int nx, ny;
};

class Stratified3DIter : public RNGIterator<Stratified3DIter> {
  public:
    PBRT_CPU_GPU
    Stratified3DIter(int i, int n, const Stratified3D *generator)
        : RNGIterator<Stratified3DIter>(i, n, generator),
          nx(generator->nx),
          ny(generator->ny),
          nz(generator->nz) {}

    PBRT_CPU_GPU
    Point3f operator*() {
        int ix = i % nx;
        int iy = (i / nx) % ny;
        int iz = i / (nx * ny);
        return {(ix + rng.Uniform<Float>()) / nx, (iy + rng.Uniform<Float>()) / ny,
                (iz + rng.Uniform<Float>()) / nz};
    }

  private:
    int nx, ny, nz;
};

class Hammersley2DIter : public IndexingIterator<Hammersley2DIter> {
  public:
    using IndexingIterator<Hammersley2DIter>::IndexingIterator;
    PBRT_CPU_GPU
    Point2f operator*() { return {Float(i) / Float(n), RadicalInverse(0, i)}; }
};

class Hammersley3DIter : public IndexingIterator<Hammersley3DIter> {
  public:
    using IndexingIterator<Hammersley3DIter>::IndexingIterator;
    PBRT_CPU_GPU
    Point3f operator*() {
        return {Float(i) / Float(n), RadicalInverse(0, i), RadicalInverse(1, i)};
    }
};

}  // namespace detail

// Both PiecewiseConstant2D and Hierarchical2DWarp work for the warp here
#if 0
template <typename W>
Image WarpedStrataVisualization(const W &warp, int xs = 16, int ys = 16) {
    Image im(PixelFormat::Half, {warp.Resolution().x / 2, warp.Resolution().y / 2}, { "R", "G", "B" });
    for (int y = 0; y < im.Resolution().y; ++y) {
        for (int x = 0; x < im.Resolution().x; ++x) {
            Point2f target = warp.Domain().Lerp({(x + .5f) / im.Resolution().x,
                                                 (y + .5f) / im.Resolution().y});
            if (warp.PDF(target) == 0) continue;

            pstd::optional<Point2f> u = warp.Invert(target);
            if (!u.has_value()) {
#if 0
                LOG(WARNING) << "No value at target " << target << ", though cont pdf = " <<
                    tabdist.PDF(target);
#endif
                continue;
            }

#if 1
            int tile = int(u->x * xs) + xs * int(u->y * ys);
            Float rgb[3] = { RadicalInverse(0, tile), RadicalInverse(1, tile),
                             RadicalInverse(2, tile) };
            im.SetChannels({x, int(y)}, {rgb[0], rgb[1], rgb[2]});
#else
            Float gray = ((int(u->x * xs) + int(u->y * ys)) & 1) ? 0.8 : 0.2;
            im.SetChannel({x, int(y)}, 0, gray);
#endif
        }
    }
    return im;
}
#endif

// PiecewiseLinear2D Implementation
// *****************************************************************************
// Marginal-conditional warp
// *****************************************************************************

/**
 * \brief Implements a marginal sample warping scheme for 2D distributions
 * with linear interpolation and an optional dependence on additional parameters
 *
 * This class takes a rectangular floating point array as input and constructs
 * internal data structures to efficiently map uniform variates from the unit
 * square <tt>[0, 1]^2</tt> to a function on <tt>[0, 1]^2</tt> that linearly
 * interpolates the input array.
 *
 * The mapping is constructed via the inversion method, which is applied to
 * a marginal distribution over rows, followed by a conditional distribution
 * over columns.
 *
 * The implementation also supports <em>conditional distributions</em>, i.e. 2D
 * distributions that depend on an arbitrary number of parameters (indicated
 * via the \c Dimension template parameter).
 *
 * In this case, the input array should have dimensions <tt>N0 x N1 x ... x Nn
 * x res[1] x res[0]</tt> (where the last dimension is contiguous in memory),
 * and the <tt>param_res</tt> should be set to <tt>{ N0, N1, ..., Nn }</tt>,
 * and <tt>param_values</tt> should contain the parameter values where the
 * distribution is discretized. Linear interpolation is used when sampling or
 * evaluating the distribution for in-between parameter values.
 */
struct PLSample {
    Point2f p;
    Float pdf;
};

struct PiecewiseLinear2DParam2 {
    uint32_t idx[2];
    float weight[4];
};

// Stored samples and CDFs are floats. A spectral table can retain the
// interpolated Float value without changing the rounding of density lookups.
template <size_t Dimension = 0, typename Evaluation = float>
class PiecewiseLinear2D {
  private:
    using FloatStorage = pstd::vector<float>;

#if !defined(_MSC_VER) && !defined(__CUDACC__)
    static constexpr size_t ArraySize = Dimension;
#else
    static constexpr size_t ArraySize = (Dimension != 0) ? Dimension : 1;
#endif

  public:
    PiecewiseLinear2D(Allocator alloc)
        : m_param_values(alloc),
          m_data(alloc),
          m_marginal_cdf(alloc),
          m_conditional_cdf(alloc) {
        for (int i = 0; i < ArraySize; ++i)
            m_param_values.emplace_back(alloc);
    }

    /**
     * Construct a marginal sample warping scheme for floating point
     * data of resolution \c size.
     *
     * \c param_res and \c param_values are only needed for conditional
     * distributions (see the text describing the PiecewiseLinear2D class).
     *
     * If \c normalize is set to \c false, the implementation will not
     * re-scale the distribution so that it integrates to \c 1. It can
     * still be sampled (proportionally), but returned density values
     * will reflect the unnormalized values.
     *
     * If \c build_cdf is set to \c false, the implementation will not
     * construct the cdf needed for sample warping, which saves memory in case
     * this functionality is not needed (e.g. if only the interpolation in \c
     * eval() is used).
     */
    PiecewiseLinear2D(Allocator alloc, const float *data, int xSize, int ySize,
                      pstd::array<int, Dimension> param_res = {},
                      pstd::array<const float *, Dimension> param_values = {},
                      bool normalize = true, bool build_cdf = true)
        : m_size(xSize, ySize),
          m_patch_size(1.f / (xSize - 1), 1.f / (ySize - 1)),
          m_inv_patch_size(m_size - Vector2i(1, 1)),
          m_param_values(alloc),
          m_data(alloc),
          m_marginal_cdf(alloc),
          m_conditional_cdf(alloc) {
        if (build_cdf && !normalize)
            LOG_FATAL("PiecewiseLinear2D: build_cdf implies normalize=true");

        /* Keep track of the dependence on additional parameters (optional) */
        uint32_t slices = 1;
        for (int i = 0; i < ArraySize; ++i)
            m_param_values.emplace_back(alloc);
        for (int i = (int)Dimension - 1; i >= 0; --i) {
            if (param_res[i] < 1)
                LOG_FATAL("PiecewiseLinear2D(): parameter resolution must be >= 1!");

            m_param_size[i] = param_res[i];
            m_param_values[i] = FloatStorage(param_res[i]);
            memcpy(m_param_values[i].data(), param_values[i],
                   sizeof(float) * param_res[i]);
            m_param_strides[i] = param_res[i] > 1 ? slices : 0;
            slices *= m_param_size[i];
        }

        uint32_t n_values = xSize * ySize;

        m_data = FloatStorage(slices * n_values);

        if (build_cdf) {
            m_marginal_cdf = FloatStorage(slices * m_size.y);
            m_conditional_cdf = FloatStorage(slices * n_values);

            float *marginal_cdf = m_marginal_cdf.data(),
                  *conditional_cdf = m_conditional_cdf.data(), *data_out = m_data.data();

            for (uint32_t slice = 0; slice < slices; ++slice) {
                /* Construct conditional CDF */
                for (int y = 0; y < m_size.y; ++y) {
                    double sum = 0.0;
                    size_t i = y * xSize;
                    conditional_cdf[i] = 0.f;
                    for (int x = 0; x < m_size.x - 1; ++x, ++i) {
                        sum += .5 * ((double)data[i] + (double)data[i + 1]);
                        conditional_cdf[i + 1] = (float)sum;
                    }
                }

                /* Construct marginal CDF */
                marginal_cdf[0] = 0.f;
                double sum = 0.0;
                for (int y = 0; y < m_size.y - 1; ++y) {
                    sum += .5 * ((double)conditional_cdf[(y + 1) * xSize - 1] +
                                 (double)conditional_cdf[(y + 2) * xSize - 1]);
                    marginal_cdf[y + 1] = (float)sum;
                }

                /* Normalize CDFs and PDF (if requested) */
                float total = marginal_cdf[m_size.y - 1];
                if (!(total > 0) || !IsFinite(total)) {
                    std::fill(conditional_cdf, conditional_cdf + n_values, 0.f);
                    std::fill(marginal_cdf, marginal_cdf + m_size.y, 0.f);
                    std::fill(data_out, data_out + n_values, 0.f);
                } else if (total <= 0x1p-128f) {
                    // Only divide directly when the float reciprocal would overflow.
                    for (size_t i = 0; i < n_values; ++i)
                        conditional_cdf[i] /= total;
                    for (size_t i = 0; i < m_size.y; ++i)
                        marginal_cdf[i] /= total;
                    for (size_t i = 0; i < n_values; ++i)
                        data_out[i] = data[i] / total;
                } else {
                    float normalization = 1.f / total;
                    for (size_t i = 0; i < n_values; ++i)
                        conditional_cdf[i] *= normalization;
                    for (size_t i = 0; i < m_size.y; ++i)
                        marginal_cdf[i] *= normalization;
                    for (size_t i = 0; i < n_values; ++i)
                        data_out[i] = data[i] * normalization;
                }

                marginal_cdf += m_size.y;
                conditional_cdf += n_values;
                data_out += n_values;
                data += n_values;
            }
        } else {
            float *data_out = m_data.data();

            for (uint32_t slice = 0; slice < slices; ++slice) {
                float normalization = 1.f / HProd(m_inv_patch_size);
                if (normalize) {
                    double sum = 0.0;
                    for (int y = 0; y < m_size.y - 1; ++y) {
                        size_t i = y * xSize;
                        for (int x = 0; x < m_size.x - 1; ++x, ++i) {
                            float v00 = data[i], v10 = data[i + 1], v01 = data[i + xSize],
                                  v11 = data[i + 1 + xSize],
                                  avg = .25f * (v00 + v10 + v01 + v11);
                            sum += (double)avg;
                        }
                    }
                    normalization = float(1.0 / sum);
                }

                for (uint32_t k = 0; k < n_values; ++k)
                    data_out[k] = data[k] * normalization;

                data += n_values;
                data_out += n_values;
            }
        }
    }

    template <size_t D = Dimension, std::enable_if_t<(D >= 2), int> = 0>
    PBRT_CPU_GPU PiecewiseLinear2DParam2 LookupParams2(Float p0, Float p1) const {
        PiecewiseLinear2DParam2 res;
        res.idx[0] = LookupParameter(0, p0, res.weight);
        res.idx[1] = LookupParameter(1, p1, res.weight + 2);
        return res;
    }

    /**
     * \brief Given a uniformly distributed 2D sample, draw a sample from the
     * distribution (parameterized by \c param if applicable)
     *
     * Returns the warped sample and associated probability density.
     */
    template <typename... Ts>
    PBRT_CPU_GPU PLSample Sample(Point2f sample, Ts... params) const {
        static_assert((std::is_arithmetic_v<Ts> && ...),
                      "Additional parameters must be numeric values");
        static_assert(sizeof...(Ts) == Dimension,
                      "Incorrect number of additional parameters passed");
        pstd::array<Float, Dimension> param = {params...};

        /* Look up parameter-related indices and weights (if Dimension != 0) */
        float param_weight[2 * ArraySize];
        uint32_t slice_offset = LookupParameters(param, param_weight);

        return SampleImpl(sample, slice_offset, param_weight);
    }

    template <size_t D = Dimension, std::enable_if_t<D == 2, int> = 0>
    PBRT_CPU_GPU PLSample SampleWithParams(Point2f sample,
                                           const PiecewiseLinear2DParam2 &p) const {
        uint32_t slice_offset =
            m_param_strides[0] * p.idx[0] + m_param_strides[1] * p.idx[1];
        return SampleImpl(sample, slice_offset, p.weight);
    }

    /// Inverse of the mapping implemented in \c Sample()
    template <typename... Ts>
    PBRT_CPU_GPU PLSample Invert(Point2f sample, Ts... params) const {
        static_assert((std::is_arithmetic_v<Ts> && ...),
                      "Additional parameters must be numeric values");
        static_assert(sizeof...(Ts) == Dimension,
                      "Incorrect number of additional parameters passed");
        pstd::array<Float, Dimension> param = {params...};

        /* Look up parameter-related indices and weights (if Dimension != 0) */
        float param_weight[2 * ArraySize];
        uint32_t slice_offset = LookupParameters(param, param_weight);

        return InvertImpl(sample, slice_offset, param_weight);
    }

    template <size_t D = Dimension, std::enable_if_t<D == 2, int> = 0>
    PBRT_CPU_GPU PLSample InvertWithParams(Point2f sample,
                                           const PiecewiseLinear2DParam2 &p) const {
        uint32_t slice_offset =
            m_param_strides[0] * p.idx[0] + m_param_strides[1] * p.idx[1];
        return InvertImpl(sample, slice_offset, p.weight);
    }

    /**
     * \brief Evaluate the density at position \c pos. The distribution is
     * parameterized by \c param if applicable.
     */
    template <typename... Ts>
    PBRT_CPU_GPU Evaluation Evaluate(Point2f pos, Ts... params) const {
        static_assert((std::is_arithmetic_v<Ts> && ...),
                      "Additional parameters must be numeric values");
        static_assert(sizeof...(Ts) == Dimension,
                      "Incorrect number of additional parameters passed");
        pstd::array<Float, Dimension> param = {params...};

        /* Look up parameter-related indices and weights (if Dimension != 0) */
        float param_weight[2 * ArraySize];
        uint32_t slice_offset = LookupParameters(param, param_weight);

        return EvaluateImpl(pos, slice_offset, param_weight);
    }

    template <size_t D = Dimension, std::enable_if_t<D == 2, int> = 0>
    PBRT_CPU_GPU Evaluation EvaluateWithParams(
        Point2f pos, const PiecewiseLinear2DParam2 &p) const {
        uint32_t slice_offset =
            m_param_strides[0] * p.idx[0] + m_param_strides[1] * p.idx[1];
        return EvaluateImpl(pos, slice_offset, p.weight);
    }

    template <typename Wavelengths, size_t D = Dimension,
              std::enable_if_t<D == 3, int> = 0>
    PBRT_CPU_GPU pstd::array<Float, 4> Evaluate4(Point2f pos,
                                                 const PiecewiseLinear2DParam2 &p2,
                                                 const Wavelengths &lambda) const {
        pos.x *= m_inv_patch_size.x;
        pos.y *= m_inv_patch_size.y;
        Vector2i offset = Min(Vector2i(pos), m_size - Vector2i(2, 2));
        Vector2f w1 = Vector2f(pos) - Vector2f(Vector2i(offset)),
                 w0 = Vector2f(1, 1) - w1;

        uint32_t size = HProd(m_size);
        uint32_t slice2 =
            m_param_strides[0] * p2.idx[0] + m_param_strides[1] * p2.idx[1];
        uint32_t baseIndex = offset.x + offset.y * m_size.x + slice2 * size;
        Float scale = HProd(m_inv_patch_size);

        float param_weight[6] = {p2.weight[0], p2.weight[1], p2.weight[2],
                                 p2.weight[3], 1.f,          0.f};
        const float *data = m_data.data();
        const float *lamVals = m_param_values[2].data();
        uint32_t lamSize = m_param_size[2];
        uint32_t lamStride = m_param_strides[2] * size;

        pstd::array<Float, 4> result;
        for (int i = 0; i < 4; ++i) {
            uint32_t lam_index = 0;
            if (lamSize == 1) {
                param_weight[4] = 1.f;
                param_weight[5] = 0.f;
            } else {
                Float lam = lambda[i];
                lam_index = (uint32_t)FindIntervalSortedFloatLE(
                    lamVals, size_t(lamSize), lam, 0,
                    lamSize > 1 ? size_t(lamSize - 2) : 0);
                ParameterWeights(lam, lamVals[lam_index], lamVals[lam_index + 1],
                                 param_weight + 4);
            }
            uint32_t index = baseIndex + lam_index * lamStride;
#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__FMA__)
            __m128 v = lookup4<3>(data, index, size, param_weight);
            alignas(16) float corners[4];
            _mm_store_ps(corners, v);
            result[i] = FMA(w0.y, FMA(w0.x, corners[0], w1.x * corners[1]),
                            w1.y * FMA(w0.x, corners[2], w1.x * corners[3])) *
                        scale;
#else
            Float v00 = lookup<3>(data, index, size, param_weight),
                  v10 = lookup<3>(data + 1, index, size, param_weight),
                  v01 = lookup<3>(data + m_size.x, index, size, param_weight),
                  v11 = lookup<3>(data + m_size.x + 1, index, size, param_weight);
            result[i] = FMA(w0.y, FMA(w0.x, v00, w1.x * v10),
                            w1.y * FMA(w0.x, v01, w1.x * v11)) *
                        scale;
#endif
        }
        return result;
    }

    template <typename Wavelengths, size_t D = Dimension,
              std::enable_if_t<D == 3, int> = 0>
    PBRT_CPU_GPU pstd::array<Float, 4> Evaluate4(Point2f pos, Float phi, Float theta,
                                                 const Wavelengths &lambda) const {
        return Evaluate4(pos, LookupParams2(phi, theta), lambda);
    }

    PBRT_CPU_GPU
    size_t BytesUsed() const {
        size_t sum = 4 * (m_data.capacity() + m_marginal_cdf.capacity() +
                          m_conditional_cdf.capacity());
        for (int i = 0; i < ArraySize; ++i)
            sum += m_param_values[i].capacity();
        return sum;
    }

  private:
    // Use the same weights for sampling, inversion and evaluation. Subtract
    // the knots in Float before rounding the weight to the table precision.
    PBRT_CPU_GPU static void ParameterWeights(Float x, Float lo, Float hi, float *w) {
        w[1] = Clamp((x - lo) / (hi - lo), 0.f, 1.f);
        w[0] = 1.f - w[1];
    }

    PBRT_CPU_GPU uint32_t LookupParameter(size_t dim, Float x, float *w) const {
        if (m_param_size[dim] == 1) {
            w[0] = 1.f;
            w[1] = 0.f;
            return 0;
        }
        const float *values = m_param_values[dim].data();
        auto before = [&](size_t j) { return values[j] <= x; };
        uint32_t i = FindIntervalBranchless(m_param_size[dim], before);
        ParameterWeights(x, values[i], values[i + 1], w);
        return i;
    }

    PBRT_CPU_GPU uint32_t LookupParameters(const pstd::array<Float, Dimension> &param,
                                           float *weights) const {
        uint32_t slice = 0;
        if constexpr (Dimension > 0) {
            for (size_t dim = 0; dim < Dimension; ++dim)
                slice += m_param_strides[dim] *
                         LookupParameter(dim, param[dim], weights + 2 * dim);
        }
        return slice;
    }

    PBRT_CPU_GPU PLSample SampleImpl(Point2f sample, uint32_t slice_offset,
                                     const float *param_weight) const {
        /* Avoid degeneracies at the extrema */
        sample[0] = Clamp(sample[0], 1 - OneMinusEpsilon, OneMinusEpsilon);
        sample[1] = Clamp(sample[1], 1 - OneMinusEpsilon, OneMinusEpsilon);

        /* Sample the row first */
        uint32_t offset = 0;
        if (Dimension != 0)
            offset = slice_offset * m_size.y;

        auto fetch_marginal = [&](uint32_t idx) -> float {
            return lookup<Dimension>(m_marginal_cdf.data(), offset + idx, m_size.y,
                                     param_weight);
        };

        // A normalized float CDF can end just below the largest variate.
        // Use its own endpoint so a trailing plateau is never selected.
        sample.y = std::min<Float>(sample.y, fetch_marginal(m_size.y - 1));
        uint32_t row = (uint32_t)FindIntervalBranchless(
            m_size.y, [&](size_t idx) { return fetch_marginal((uint32_t)idx) < sample.y; });

        sample.y -= fetch_marginal(row);

        uint32_t slice_size = HProd(m_size);
        offset = row * m_size.x;
        if (Dimension != 0)
            offset += slice_offset * slice_size;

        Float r0 = lookup<Dimension>(m_conditional_cdf.data(), offset + m_size.x - 1,
                                     slice_size, param_weight),
              r1 = lookup<Dimension>(m_conditional_cdf.data(), offset + (m_size.x * 2 - 1),
                                     slice_size, param_weight);

        if (!(r0 + r1 > 0))
            return {Point2f(0, 0), 0};
        // The tolerance can round to zero for equal subnormal densities.
        bool is_const = r0 == r1 || std::abs(r0 - r1) < 1e-4f * (r0 + r1);
        sample.y = is_const ? (2.f * sample.y)
                            : (r0 - SafeSqrt(r0 * r0 - 2.f * sample.y * (r0 - r1)));
        sample.y /= is_const ? (r0 + r1) : (r0 - r1);
        // Roundoff in the inverse can cross a knot. Keep interior knots
        // exact, but never interpolate at an empty row or wrap the azimuth.
        Float yMax = (row + 2 == m_size.y || r1 == 0) ? OneMinusEpsilon : Float(1);
        sample.y = Clamp(sample.y, Float(0), yMax);

        /* Sample the column next */
        sample.x *= (1.f - sample.y) * r0 + sample.y * r1;

        auto fetch_conditional = [&](uint32_t idx) -> float {
            float v0 = lookup<Dimension>(m_conditional_cdf.data(), offset + idx,
                                         slice_size, param_weight),
                  v1 = lookup<Dimension>(m_conditional_cdf.data() + m_size.x,
                                         offset + idx, slice_size, param_weight);

            return (1.f - sample.y) * v0 + sample.y * v1;
        };

        sample.x = std::min<Float>(sample.x, fetch_conditional(m_size.x - 1));
        uint32_t col = (uint32_t)FindIntervalBranchless(
            m_size.x,
            [&](size_t idx) { return fetch_conditional((uint32_t)idx) < sample.x; });

        sample.x -= fetch_conditional(col);

        offset += col;

        Float v00 = lookup<Dimension>(m_data.data(), offset, slice_size, param_weight),
              v10 =
                  lookup<Dimension>(m_data.data() + 1, offset, slice_size, param_weight),
              v01 = lookup<Dimension>(m_data.data() + m_size.x, offset, slice_size,
                                      param_weight),
              v11 = lookup<Dimension>(m_data.data() + m_size.x + 1, offset, slice_size,
                                      param_weight),
              c0 = FMA((1.f - sample.y), v00, sample.y * v01),
              c1 = FMA((1.f - sample.y), v10, sample.y * v11);

        if (!(c0 + c1 > 0))
            return {Point2f(0, 0), 0};
        is_const = c0 == c1 || std::abs(c0 - c1) < 1e-4f * (c0 + c1);
        sample.x = is_const ? (2.f * sample.x)
                            : (c0 - SafeSqrt(c0 * c0 - 2.f * sample.x * (c0 - c1)));
        sample.x /= is_const ? (c0 + c1) : (c0 - c1);
        Float xMax = (col + 2 == m_size.x || c1 == 0) ? OneMinusEpsilon : Float(1);
        sample.x = Clamp(sample.x, Float(0), xMax);

        // The patch size itself is rounded to float, even in a double build.
        return {
            Point2f(std::min((col + sample.x) * m_patch_size.x, OneMinusEpsilon),
                    std::min((row + sample.y) * m_patch_size.y, OneMinusEpsilon)),
            ((1.f - sample.x) * c0 + sample.x * c1) * HProd(m_inv_patch_size)};
    }

    PBRT_CPU_GPU PLSample InvertImpl(Point2f sample, uint32_t slice_offset,
                                     const float *param_weight) const {
        /* Fetch values at corners of bilinear patch */
        sample.x *= m_inv_patch_size.x;
        sample.y *= m_inv_patch_size.y;
        Vector2i pos = Min(Vector2i(sample), m_size - Vector2i(2, 2));
        sample -= Vector2f(pos);

        uint32_t offset = pos.x + pos.y * m_size.x;
        uint32_t slice_size = HProd(m_size);
        if (Dimension != 0)
            offset += slice_offset * slice_size;

        /* Invert the X component */
        Float v00 = lookup<Dimension>(m_data.data(), offset, slice_size, param_weight),
              v10 =
                  lookup<Dimension>(m_data.data() + 1, offset, slice_size, param_weight),
              v01 = lookup<Dimension>(m_data.data() + m_size.x, offset, slice_size,
                                      param_weight),
              v11 = lookup<Dimension>(m_data.data() + m_size.x + 1, offset, slice_size,
                                      param_weight);

        Vector2f w1 = Vector2f(sample), w0 = Vector2f(1, 1) - w1;

        Float c0 = FMA(w0.y, v00, w1.y * v01), c1 = FMA(w0.y, v10, w1.y * v11),
              pdf = FMA(w0.x, c0, w1.x * c1);

        sample.x *= c0 + .5f * sample.x * (c1 - c0);

        Float v0 = lookup<Dimension>(m_conditional_cdf.data(), offset, slice_size,
                                     param_weight),
              v1 = lookup<Dimension>(m_conditional_cdf.data() + m_size.x, offset,
                                     slice_size, param_weight);

        sample.x += (1.f - sample.y) * v0 + sample.y * v1;

        offset = pos.y * m_size.x;
        if (Dimension != 0)
            offset += slice_offset * slice_size;

        Float r0 = lookup<Dimension>(m_conditional_cdf.data(), offset + m_size.x - 1,
                                     slice_size, param_weight),
              r1 = lookup<Dimension>(m_conditional_cdf.data(), offset + (m_size.x * 2 - 1),
                                     slice_size, param_weight);

        Float mass = (1.f - sample.y) * r0 + sample.y * r1;
        if (!(mass > 0))
            return {Point2f(0, 0), 0};
        sample.x /= mass;

        /* Invert the Y component */
        sample.y *= r0 + .5f * sample.y * (r1 - r0);

        offset = pos.y;
        if (Dimension != 0)
            offset += slice_offset * m_size.y;

        sample.y +=
            lookup<Dimension>(m_marginal_cdf.data(), offset, m_size.y, param_weight);

        return {sample, pdf * HProd(m_inv_patch_size)};
    }

    PBRT_CPU_GPU Evaluation EvaluateImpl(Point2f pos, uint32_t slice_offset,
                                         const float *param_weight) const {
        /* Compute linear interpolation weights */
        pos.x *= m_inv_patch_size.x;
        pos.y *= m_inv_patch_size.y;
        Vector2i offset = Min(Vector2i(pos), m_size - Vector2i(2, 2));

        Vector2f w1 = Vector2f(pos) - Vector2f(Vector2i(offset)),
                 w0 = Vector2f(1, 1) - w1;

        uint32_t index = offset.x + offset.y * m_size.x;

        uint32_t size = HProd(m_size);
        if (Dimension != 0)
            index += slice_offset * size;

        Float v00 = lookup<Dimension>(m_data.data(), index, size, param_weight),
              v10 = lookup<Dimension>(m_data.data() + 1, index, size, param_weight),
              v01 =
                  lookup<Dimension>(m_data.data() + m_size.x, index, size, param_weight),
              v11 = lookup<Dimension>(m_data.data() + m_size.x + 1, index, size,
                                      param_weight);

        return FMA(w0.y, FMA(w0.x, v00, w1.x * v10), w1.y * FMA(w0.x, v01, w1.x * v11)) *
               HProd(m_inv_patch_size);
    }

    template <size_t Dim, std::enable_if_t<Dim != 0, int> = 0>
    PBRT_CPU_GPU Float lookup(const float *data, uint32_t i0, uint32_t size,
                              const float *param_weight) const {
        if (m_param_size[Dim - 1] == 1)
            return lookup<Dim - 1>(data, i0, size, param_weight);
        uint32_t i1 = i0 + m_param_strides[Dim - 1] * size;

        Float w0 = param_weight[2 * Dim - 2], w1 = param_weight[2 * Dim - 1],
              v0 = lookup<Dim - 1>(data, i0, size, param_weight),
              v1 = lookup<Dim - 1>(data, i1, size, param_weight);

        return FMA(v0, w0, v1 * w1);
    }

    template <size_t Dim, std::enable_if_t<Dim == 0, int> = 0>
    PBRT_CPU_GPU Float lookup(const float *data, uint32_t index, uint32_t,
                              const float *) const {
        return data[index];
    }

#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__FMA__)
    template <size_t Dim, std::enable_if_t<Dim != 0, int> = 0>
    __m128 lookup4(const float *data, uint32_t i0, uint32_t size,
                   const float *param_weight) const {
        if (m_param_size[Dim - 1] == 1)
            return lookup4<Dim - 1>(data, i0, size, param_weight);
        uint32_t i1 = i0 + m_param_strides[Dim - 1] * size;
        __m128 w0 = _mm_set1_ps(param_weight[2 * Dim - 2]);
        __m128 w1 = _mm_set1_ps(param_weight[2 * Dim - 1]);
        __m128 v0 = lookup4<Dim - 1>(data, i0, size, param_weight);
        __m128 v1 = lookup4<Dim - 1>(data, i1, size, param_weight);
        return _mm_fmadd_ps(v0, w0, _mm_mul_ps(v1, w1));
    }

    template <size_t Dim, std::enable_if_t<Dim == 0, int> = 0>
    __m128 lookup4(const float *data, uint32_t index, uint32_t, const float *) const {
        const float *r0 = data + index;
        const float *r1 = r0 + m_size.x;
        return _mm_setr_ps(r0[0], r0[1], r1[0], r1[1]);
    }
#endif

    /// Resolution of the discretized density function
    Vector2i m_size;

    /// Size of a bilinear patch in the unit square
    Vector2f m_patch_size, m_inv_patch_size;

    /// Resolution of each parameter (optional)
    uint32_t m_param_size[ArraySize];

    /// Stride per parameter in units of sizeof(float)
    uint32_t m_param_strides[ArraySize];

    /// Discretization of each parameter domain
    pstd::vector<FloatStorage> m_param_values;

    /// Density values
    FloatStorage m_data;

    /// Marginal and conditional PDFs
    FloatStorage m_marginal_cdf;
    FloatStorage m_conditional_cdf;
};

}  // namespace pbrt

#endif  // PBRT_UTIL_SAMPLING_H
