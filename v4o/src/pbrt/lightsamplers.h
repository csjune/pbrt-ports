// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#ifndef PBRT_LIGHTSAMPLERS_H
#define PBRT_LIGHTSAMPLERS_H

#include <pbrt/pbrt.h>

#include <pbrt/base/light.h>
#include <pbrt/base/lightsampler.h>
#include <pbrt/lights.h>  // LightBounds. Should that live elsewhere?
#include <pbrt/util/containers.h>
#include <pbrt/util/hash.h>
#include <pbrt/util/pstd.h>
#include <pbrt/util/sampling.h>
#include <pbrt/util/vecmath.h>

#include <algorithm>
#include <cstdint>
#include <limits>
#include <string>

#if !defined(PBRT_FLOAT_AS_DOUBLE) && !defined(PBRT_IS_GPU_CODE) && defined(__SSE2__)
#include <immintrin.h>
#endif

namespace pbrt {

// UniformLightSampler Definition
class UniformLightSampler {
  public:
    // UniformLightSampler Public Methods
    UniformLightSampler(pstd::span<const Light> lights, Allocator alloc)
        : lights(lights.begin(), lights.end(), alloc) {}

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(Float u) const {
        if (lights.empty())
            return {};
        int lightIndex = std::min<int>(u * lights.size(), lights.size() - 1);
        return SampledLight{lights[lightIndex], 1.f / lights.size()};
    }

    PBRT_CPU_GPU
    Float PMF(Light light) const {
        if (lights.empty())
            return 0;
        return 1.f / lights.size();
    }

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(const LightSampleContext &ctx, Float u) const {
        return Sample(u);
    }

    PBRT_CPU_GPU
    Float PMF(const LightSampleContext &ctx, Light light) const { return PMF(light); }

    std::string ToString() const { return "UniformLightSampler"; }

  private:
    // UniformLightSampler Private Members
    pstd::vector<Light> lights;
};

// PowerLightSampler Definition
class PowerLightSampler {
  public:
    // PowerLightSampler Public Methods
    PowerLightSampler(pstd::span<const Light> lights, Allocator alloc);

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(Float u) const {
        if (!aliasTable.size())
            return {};
        Float pmf;
        int lightIndex = aliasTable.Sample(u, &pmf);
        return SampledLight{lights[lightIndex], pmf};
    }

    PBRT_CPU_GPU
    Float PMF(Light light) const {
        if (!aliasTable.size())
            return 0;
        return aliasTable.PMF(lightToIndex[light]);
    }

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(const LightSampleContext &ctx, Float u) const {
        return Sample(u);
    }

    PBRT_CPU_GPU
    Float PMF(const LightSampleContext &ctx, Light light) const { return PMF(light); }

    std::string ToString() const;

  private:
    // PowerLightSampler Private Members
    pstd::vector<Light> lights;
    HashMap<Light, size_t> lightToIndex;
    AliasTable aliasTable;
};

// CompactLightBounds Definition
class CompactLightBounds {
  public:
    // CompactLightBounds Public Methods
    CompactLightBounds() = default;

    PBRT_CPU_GPU
    CompactLightBounds(const LightBounds &lb, const Bounds3f &allb)
        : w(Normalize(lb.w)),
          phi(lb.phi),
          qCosTheta_o(QuantizeCos(lb.cosTheta_o)),
          qCosTheta_e(QuantizeCos(lb.cosTheta_e)),
          twoSided(lb.twoSided) {
        // Quantize bounding box into _qb_
        for (int c = 0; c < 3; ++c) {
            qb[0][c] =
                pstd::floor(QuantizeBounds(lb.bounds[0][c], allb.pMin[c], allb.pMax[c]));
            qb[1][c] =
                pstd::ceil(QuantizeBounds(lb.bounds[1][c], allb.pMin[c], allb.pMax[c]));
        }
    }

    std::string ToString() const;
    std::string ToString(const Bounds3f &allBounds) const;

    PBRT_CPU_GPU
    bool TwoSided() const { return twoSided; }
    PBRT_CPU_GPU
    Float CosTheta_o() const { return 2 * (qCosTheta_o / 32767.f) - 1; }
    PBRT_CPU_GPU
    Float CosTheta_e() const { return 2 * (qCosTheta_e / 32767.f) - 1; }

    PBRT_CPU_GPU
    Bounds3f Bounds(const Bounds3f &allb) const {
        return {Point3f(Lerp(qb[0][0] / 65535.f, allb.pMin.x, allb.pMax.x),
                        Lerp(qb[0][1] / 65535.f, allb.pMin.y, allb.pMax.y),
                        Lerp(qb[0][2] / 65535.f, allb.pMin.z, allb.pMax.z)),
                Point3f(Lerp(qb[1][0] / 65535.f, allb.pMin.x, allb.pMax.x),
                        Lerp(qb[1][1] / 65535.f, allb.pMin.y, allb.pMax.y),
                        Lerp(qb[1][2] / 65535.f, allb.pMin.z, allb.pMax.z))};
    }

    PBRT_CPU_GPU
    Float Importance(Point3f p, Normal3f n, const Bounds3f &allb) const {
#ifndef PBRT_CONSERVATIVE_FP
        Vector3f pRel = p - allb.pMin;
        Vector3f halfDiagScale = (allb.pMax - allb.pMin) * (Float(0.5) / Float(65535));
        Vector3f diff(pRel.x - Float(int(qb[0][0]) + int(qb[1][0])) * halfDiagScale.x,
                      pRel.y - Float(int(qb[0][1]) + int(qb[1][1])) * halfDiagScale.y,
                      pRel.z - Float(int(qb[0][2]) + int(qb[1][2])) * halfDiagScale.z);
        Vector3f halfDiag(Float(int(qb[1][0]) - int(qb[0][0])) * halfDiagScale.x,
                          Float(int(qb[1][1]) - int(qb[0][1])) * halfDiagScale.y,
                          Float(int(qb[1][2]) - int(qb[0][2])) * halfDiagScale.z);
        Float rawD2 = LengthSquared(diff);
        Float radius2 = LengthSquared(halfDiag);
        Float radius = std::sqrt(radius2);
        Float d2 = ImportanceDenominator(rawD2, radius);

        Float cosTheta_o = Float(qCosTheta_o) * (Float(2) / Float(32767)) - Float(1);
        Float cosTheta_e = Float(qCosTheta_e) * (Float(2) / Float(32767)) - Float(1);

        Float invD = (rawD2 > 0) ? FastRsqrtNR(rawD2) : Float(0);
        Vector3f wi = diff * invD;
        Float cosTheta_w = Dot(Vector3f(w), wi);
        if (twoSided)
            cosTheta_w = std::abs(cosTheta_w);
        Float sinTheta_w = SafeSqrt(1 - Sqr(cosTheta_w));

        bool inside = rawD2 < radius2;
        Float sin2ThetaMax = inside ? Float(0) : std::min<Float>(1, radius2 * Sqr(invD));
        Float cosTheta_b = inside ? Float(-1) : std::sqrt(std::max<Float>(0, 1 - sin2ThetaMax));
        Float sinTheta_b = inside ? Float(0) : std::min<Float>(1, radius * invD);

        Float sinTheta_o = SafeSqrt(1 - Sqr(cosTheta_o));
        Float cosTheta_x = (cosTheta_w > cosTheta_o)
                               ? Float(1)
                               : (cosTheta_w * cosTheta_o + sinTheta_w * sinTheta_o);
        Float sinTheta_x = (cosTheta_w > cosTheta_o)
                               ? Float(0)
                               : (sinTheta_w * cosTheta_o - cosTheta_w * sinTheta_o);
        Float cosThetap = (cosTheta_x > cosTheta_b)
                              ? Float(1)
                              : (cosTheta_x * cosTheta_b + sinTheta_x * sinTheta_b);
        if (cosThetap <= cosTheta_e)
            return 0;

        Float importance = std::min(phi * cosThetap / d2, std::numeric_limits<Float>::max());
        DCHECK_GE(importance, -1e-3);
        if (n != Normal3f(0, 0, 0)) {
            Float cosTheta_i = AbsDot(wi, n);
            Float sinTheta_i = SafeSqrt(1 - Sqr(cosTheta_i));
            Float cosThetap_i = (cosTheta_i > cosTheta_b)
                                    ? Float(1)
                                    : (cosTheta_i * cosTheta_b + sinTheta_i * sinTheta_b);
            importance *= cosThetap_i;
        }
        return std::max<Float>(importance, 0);
#else
        Bounds3f bounds = Bounds(allb);
        Float cosTheta_o = CosTheta_o(), cosTheta_e = CosTheta_e();
        // Return importance for light bounds at reference point
        Point3f pc = (bounds.pMin + bounds.pMax) * Float(0.5);
        Vector3f diff = p - pc;
        Float rawD2 = LengthSquared(diff);
        Vector3f halfDiag = bounds.pMax - pc;
        Float radius2 = LengthSquared(halfDiag);
        Float radius = std::sqrt(radius2);
        Float d2 = ImportanceDenominator(rawD2, radius);

        // Define cosine and sine clamped subtraction lambdas
        auto cosSubClamped = [](Float sinTheta_a, Float cosTheta_a, Float sinTheta_b,
                                Float cosTheta_b) -> Float {
            if (cosTheta_a > cosTheta_b)
                return 1;
            return cosTheta_a * cosTheta_b + sinTheta_a * sinTheta_b;
        };

        auto sinSubClamped = [](Float sinTheta_a, Float cosTheta_a, Float sinTheta_b,
                                Float cosTheta_b) -> Float {
            if (cosTheta_a > cosTheta_b)
                return 0;
            return sinTheta_a * cosTheta_b - cosTheta_a * sinTheta_b;
        };

        // Compute sine and cosine of angle to vector _w_, $\theta_\roman{w}$
        Vector3f wi = (rawD2 > 0) ? (diff / std::sqrt(rawD2)) : Vector3f(0, 0, 0);
        Float cosTheta_w = Dot(Vector3f(w), wi);
        if (twoSided)
            cosTheta_w = std::abs(cosTheta_w);
        Float sinTheta_w = SafeSqrt(1 - Sqr(cosTheta_w));

        // Compute $\cos\,\theta_\roman{b}$ and $\sin\,\theta_\roman{b}$ directly without
        // BoundSubtendedDirections' redundant BoundingSphere + Normalize + sqrt
        Float cosTheta_b, sinTheta_b;
        if (rawD2 < radius2) {
            cosTheta_b = -1;
            sinTheta_b = 0;
        } else {
            Float sin2ThetaMax = rawD2 > 0 ? radius2 / rawD2 : 0;
            cosTheta_b = SafeSqrt(1 - sin2ThetaMax);
            sinTheta_b = SafeSqrt(sin2ThetaMax);
        }

        // Compute $\cos\,\theta'$ and test against $\cos\,\theta_\roman{e}$
        Float sinTheta_o = SafeSqrt(1 - Sqr(cosTheta_o));
        Float cosTheta_x = cosSubClamped(sinTheta_w, cosTheta_w, sinTheta_o, cosTheta_o);
        Float sinTheta_x = sinSubClamped(sinTheta_w, cosTheta_w, sinTheta_o, cosTheta_o);
        Float cosThetap = cosSubClamped(sinTheta_x, cosTheta_x, sinTheta_b, cosTheta_b);
        if (cosThetap <= cosTheta_e)
            return 0;

        // Return final importance at reference point
        Float importance = std::min(phi * cosThetap / d2, std::numeric_limits<Float>::max());
        DCHECK_GE(importance, -1e-3);
        // Account for $\cos\theta_\roman{i}$ in importance at surfaces
        if (n != Normal3f(0, 0, 0)) {
            Float cosTheta_i = AbsDot(wi, n);
            Float sinTheta_i = SafeSqrt(1 - Sqr(cosTheta_i));
            Float cosThetap_i =
                cosSubClamped(sinTheta_i, cosTheta_i, sinTheta_b, cosTheta_b);
            importance *= cosThetap_i;
        }

        importance = std::max<Float>(importance, 0);
        return importance;
#endif
    }

    // Decode both children together. Centers are in half-quantization units:
    // the final scale must stay in the fused subtraction from pRel. Rounding
    // a render-space center to float here would change the sampling PMF.
    struct Decoded {
        Vector3f center, axis;
        Float radius2, radius, cosO, sinO, cosE, phi;
        bool twoSided;
    };
    struct Siblings {
        Decoded child[2];
    };
    Decoded Decode(Vector3f scale) const;

    static void Importance2(const Siblings &siblings, Vector3f pRel,
                            Vector3f halfDiagScale, Normal3f n, bool hasNormal,
                            Float *imp0, Float *imp1) {
#if !defined(PBRT_CONSERVATIVE_FP) && !defined(PBRT_FLOAT_AS_DOUBLE) && \
    !defined(PBRT_IS_GPU_CODE) && defined(__SSE2__)
        const auto &b0 = siblings.child[0], &b1 = siblings.child[1];
        auto lane1 = [](__m128 v) -> float {
            return _mm_cvtss_f32(_mm_shuffle_ps(v, v, _MM_SHUFFLE(1, 1, 1, 1)));
        };
        auto lane2 = [](__m128 v) -> float {
            return _mm_cvtss_f32(_mm_movehl_ps(v, v));
        };
        auto lane3 = [](__m128 v) -> float {
            return _mm_cvtss_f32(_mm_shuffle_ps(v, v, _MM_SHUFFLE(3, 3, 3, 3)));
        };

        auto offset = [&](Vector3f center) {
            return Vector3f(pRel.x - center.x * halfDiagScale.x,
                            pRel.y - center.y * halfDiagScale.y,
                            pRel.z - center.z * halfDiagScale.z);
        };
        Vector3f diff0 = offset(b0.center), diff1 = offset(b1.center);
        float rawD2_0 = LengthSquared(diff0), rawD2_1 = LengthSquared(diff1);
        float rad2_0 = b0.radius2, rad2_1 = b1.radius2;
        float rad0 = b0.radius, rad1 = b1.radius;
        float cosO0 = b0.cosO, cosO1 = b1.cosO;
        float sinO0 = b0.sinO, sinO1 = b1.sinO;
        float cosE0 = b0.cosE, cosE1 = b1.cosE;

        // 2-wide rsqrt + 1 NR step for [invD0, invD1]
        __m128 vRawD2 = _mm_setr_ps(rawD2_0, rawD2_1, 1.f, 1.f);
        __m128 vSafeD2 = _mm_max_ps(vRawD2, _mm_set1_ps(1e-30f));
        __m128 r = _mm_rsqrt_ps(vSafeD2);
        r = _mm_mul_ps(r, _mm_sub_ps(_mm_set1_ps(1.5f),
                                     _mm_mul_ps(_mm_mul_ps(_mm_set1_ps(0.5f), vSafeD2),
                                                _mm_mul_ps(r, r))));
        r = _mm_and_ps(_mm_cmpgt_ps(vRawD2, _mm_setzero_ps()), r);
        float invD0 = _mm_cvtss_f32(r), invD1 = lane1(r);

        Vector3f wi0 = diff0 * invD0;
        Vector3f wi1 = diff1 * invD1;

        float cosW0 = Dot(b0.axis, wi0);
        if (b0.twoSided)
            cosW0 = std::abs(cosW0);
        float cosW1 = Dot(b1.axis, wi1);
        if (b1.twoSided)
            cosW1 = std::abs(cosW1);

        bool in0 = rawD2_0 < rad2_0;
        bool in1 = rawD2_1 < rad2_1;
        float sin2Max0 = in0 ? 0.f : std::min(1.f, rad2_0 * invD0 * invD0);
        float sin2Max1 = in1 ? 0.f : std::min(1.f, rad2_1 * invD1 * invD1);

        // 4-wide sqrt #2: [sinTheta_w0, sinTheta_w1, cosTheta_b0, cosTheta_b1]
        __m128 sq2 = _mm_max_ps(
            _mm_setzero_ps(),
            _mm_setr_ps(1.f - cosW0 * cosW0, 1.f - cosW1 * cosW1, 1.f - sin2Max0,
                        1.f - sin2Max1));
        __m128 rt2 = _mm_sqrt_ps(sq2);
        float sinW0 = _mm_cvtss_f32(rt2), sinW1 = lane1(rt2);
        float cosB0 = in0 ? -1.f : lane2(rt2);
        float cosB1 = in1 ? -1.f : lane3(rt2);
        float sinB0 = in0 ? 0.f : std::min(1.f, rad0 * invD0);
        float sinB1 = in1 ? 0.f : std::min(1.f, rad1 * invD1);

        float cosX0 = (cosW0 > cosO0) ? 1.f : (cosW0 * cosO0 + sinW0 * sinO0);
        float sinX0 = (cosW0 > cosO0) ? 0.f : (sinW0 * cosO0 - cosW0 * sinO0);
        float cosP0 = (cosX0 > cosB0) ? 1.f : (cosX0 * cosB0 + sinX0 * sinB0);

        float cosX1 = (cosW1 > cosO1) ? 1.f : (cosW1 * cosO1 + sinW1 * sinO1);
        float sinX1 = (cosW1 > cosO1) ? 0.f : (sinW1 * cosO1 - cosW1 * sinO1);
        float cosP1 = (cosX1 > cosB1) ? 1.f : (cosX1 * cosB1 + sinX1 * sinB1);

        float cosPi0 = 1.f, cosPi1 = 1.f;
        if (hasNormal) {
            float cosI0 = AbsDot(wi0, n);
            float cosI1 = AbsDot(wi1, n);
            __m128 sq3 = _mm_max_ps(
                _mm_setzero_ps(),
                _mm_setr_ps(1.f - cosI0 * cosI0, 1.f - cosI1 * cosI1, 0.f, 0.f));
            __m128 rt3 = _mm_sqrt_ps(sq3);
            cosPi0 =
                (cosI0 > cosB0) ? 1.f : (cosI0 * cosB0 + _mm_cvtss_f32(rt3) * sinB0);
            cosPi1 = (cosI1 > cosB1) ? 1.f : (cosI1 * cosB1 + lane1(rt3) * sinB1);
        }

        float num0 = (cosP0 > cosE0 && cosP0 > 0.f) ? (b0.phi * cosP0 * cosPi0) : 0.f;
        float num1 = (cosP1 > cosE1 && cosP1 > 0.f) ? (b1.phi * cosP1 * cosPi1) : 0.f;
        float d2_0 = ImportanceDenominator(rawD2_0, rad0);
        float d2_1 = ImportanceDenominator(rawD2_1, rad1);
        __m128 vImp = _mm_div_ps(_mm_setr_ps(num0, num1, 0.f, 0.f),
                                 _mm_setr_ps(num0 > 0.f ? d2_0 : 1.f,
                                             num1 > 0.f ? d2_1 : 1.f, 1.f, 1.f));
        vImp = _mm_max_ps(vImp, _mm_setzero_ps());
        vImp = _mm_min_ps(vImp, _mm_set1_ps(std::numeric_limits<float>::max()));
        *imp0 = _mm_cvtss_f32(vImp);
        *imp1 = lane1(vImp);
#endif
    }

  private:
    // CompactLightBounds Private Methods
    PBRT_CPU_GPU
    static Float ImportanceDenominator(Float rawD2, Float radius) {
        // Only regularize a coincident, zero-extent bound. Preserve all positive
        // distances, including those smaller than the fallback.
        Float d2 = std::max(rawD2, radius);
        return d2 > 0 ? d2 : Float(1e-12);
    }

    PBRT_CPU_GPU
    static Float FastRsqrtNR(Float x) {
#if !defined(PBRT_CONSERVATIVE_FP) && !defined(PBRT_FLOAT_AS_DOUBLE) && \
    !defined(PBRT_IS_GPU_CODE) && defined(__SSE__)
        __m128 vx = _mm_set_ss(x);
        __m128 r = _mm_rsqrt_ss(vx);
        __m128 halfx = _mm_mul_ss(_mm_set_ss(0.5f), vx);
        __m128 nr =
            _mm_mul_ss(r, _mm_sub_ss(_mm_set_ss(1.5f), _mm_mul_ss(halfx, _mm_mul_ss(r, r))));
        return _mm_cvtss_f32(nr);
#else
        return Float(1) / std::sqrt(x);
#endif
    }
    PBRT_CPU_GPU
    static unsigned int QuantizeCos(Float c) {
        CHECK(c >= -1 && c <= 1);
        return pstd::floor(32767.f * ((c + 1) / 2));
    }

    PBRT_CPU_GPU
    static Float QuantizeBounds(Float c, Float min, Float max) {
        CHECK(c >= min && c <= max);
        if (min == max)
            return 0;
        return 65535.f * Clamp((c - min) / (max - min), 0, 1);
    }

    // CompactLightBounds Private Members
    OctahedralVector w;
    Float phi = 0;
    struct {
        unsigned int qCosTheta_o : 15;
        unsigned int qCosTheta_e : 15;
        unsigned int twoSided : 1;
    };
    uint16_t qb[2][3];
};

// LightBVHNode Definition
struct alignas(32) LightBVHNode {
    // LightBVHNode Public Methods
    LightBVHNode() = default;

    PBRT_CPU_GPU
    static LightBVHNode MakeLeaf(unsigned int lightIndex, const CompactLightBounds &cb) {
        LightBVHNode n;
        n.lightBounds = cb;
        n.childOrLightIndex = lightIndex;
        n.isLeaf = 1;
        return n;
    }

    PBRT_CPU_GPU
    static LightBVHNode MakeInterior(unsigned int child1Index,
                                     const CompactLightBounds &cb) {
        LightBVHNode n;
        n.lightBounds = cb;
        n.childOrLightIndex = child1Index;
        n.isLeaf = 0;
        return n;
    }

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(const LightSampleContext &ctx, Float u) const;

    std::string ToString() const;

    // LightBVHNode Public Members
    CompactLightBounds lightBounds;
    uint32_t siblingIndex = 0;
    struct {
        unsigned int childOrLightIndex : 31;
        unsigned int isLeaf : 1;
    };
};

// BVHLightSampler Definition
class BVHLightSampler {
  public:
    // BVHLightSampler Public Methods
    BVHLightSampler(pstd::span<const Light> lights, Allocator alloc);

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(const LightSampleContext &ctx, Float u) const {
        if (u < pInfinite) {
            // Sample infinite lights with uniform probability
            u /= pInfinite;
            int index =
                std::min<int>(u * infiniteLights.size(), infiniteLights.size() - 1);
            return SampledLight{infiniteLights[index], infiniteLightPMF};

        } else {
            // Traverse light BVH to sample light
            if (nodes.empty())
                return {};
            // Declare common variables for light BVH traversal
            Point3f p = ctx.p();
            Normal3f n = ctx.ns;
            Vector3f pRel = p - allLightBounds.pMin;
            bool hasNormal = (n != Normal3f(0, 0, 0));
            u = std::min<Float>((u - pInfinite) / (1 - pInfinite), OneMinusEpsilon);
            int nodeIndex = 0;
            Float pmf = 1 - pInfinite;

            while (true) {
                // Process light BVH node for light sampling
                const LightBVHNode &node = nodes[nodeIndex];
                if (!node.isLeaf) {
                    // Compute light BVH child node importances in 2-wide pair
                    Float c0, c1;
                    ChildImportances(nodeIndex, p, pRel, n, hasNormal, &c0, &c1);
                    Float sum = ImportanceSum(c0, c1);
                    if (!(sum > 0))
                        return {};

                    // Inline 2-way discrete sample matching SampleDiscrete({c0, c1}, u)
                    Float up = u * sum;
                    if (up == sum)
                        up = NextFloatDown(up);
                    if (up < c0) {
                        pmf *= c0 / sum;
                        u = std::min(up / c0, OneMinusEpsilon);
                        nodeIndex = nodeIndex + 1;
                    } else {
                        pmf *= c1 / sum;
                        u = std::min((up - c0) / c1, OneMinusEpsilon);
                        nodeIndex = node.childOrLightIndex;
                    }

                } else {
                    // Confirm light has nonzero importance before returning light sample
                    if (nodeIndex > 0)
                        DCHECK_GT(node.lightBounds.Importance(p, n, allLightBounds), 0);
                    if (nodeIndex > 0 ||
                        node.lightBounds.Importance(p, n, allLightBounds) > 0)
                        return SampledLight{lights[node.childOrLightIndex], pmf};
                    return {};
                }
            }
        }
    }

    PBRT_CPU_GPU
    Float PMF(const LightSampleContext &ctx, Light light) const {
        // Fast path for infinite lights (avoids hash table probe)
        if (IsInfiniteLight(light.Type()))
            return infiniteLightPMF;

        // Single hash lookup for bounded lights (also catches DistantLight / zero-phi)
        const uint64_t *bitTrailPtr = lightToBitTrail.Lookup(light);
        if (!bitTrailPtr)
            return infiniteLightPMF;

        // Initialize local variables for BVH traversal for PMF computation
        uint64_t bitTrail = *bitTrailPtr;
        Point3f p = ctx.p();
        Normal3f n = ctx.ns;
        Vector3f pRel = p - allLightBounds.pMin;
        bool hasNormal = (n != Normal3f(0, 0, 0));

        Float pmf = 1 - pInfinite;
        int nodeIndex = 0;

        // Compute light's PMF by walking down tree nodes to the light
        while (true) {
            const LightBVHNode *node = &nodes[nodeIndex];
            if (node->isLeaf) {
                DCHECK_EQ(light, lights[node->childOrLightIndex]);
                return pmf;
            }
            // Compute child importances and update PMF for current node
            Float ci[2];
            ChildImportances(nodeIndex, p, pRel, n, hasNormal, &ci[0], &ci[1]);
            Float sum = ImportanceSum(ci[0], ci[1]);
            if (!(sum > 0) || !(ci[bitTrail & 1] > 0))
                return 0;
            pmf *= ci[bitTrail & 1] / sum;

            // Use _bitTrail_ to find next node index and update its value
            nodeIndex = (bitTrail & 1) ? node->childOrLightIndex : (nodeIndex + 1);
            bitTrail >>= 1;
        }
    }

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(Float u) const {
        if (lights.empty())
            return {};
        int lightIndex = std::min<int>(u * lights.size(), lights.size() - 1);
        return SampledLight{lights[lightIndex], 1.f / lights.size()};
    }

    PBRT_CPU_GPU
    Float PMF(Light light) const {
        if (lights.empty())
            return 0;
        return 1.f / lights.size();
    }

    std::string ToString() const;

  private:
    // BVHLightSampler Private Methods
    PBRT_CPU_GPU
    static Float ImportanceSum(Float &c0, Float &c1) {
        Float sum = c0 + c1;
        if (IsInf(sum)) [[unlikely]] {
            // Two finite weights can overflow their sum. Rescale both so that
            // sampling and PMF evaluation keep the same relative probabilities.
            c0 *= Float(0.5);
            c1 *= Float(0.5);
            sum = c0 + c1;
        }
        return sum;
    }

    PBRT_CPU_GPU
    void ChildImportances(int index, Point3f p, Vector3f pRel, Normal3f n,
                          bool hasNormal, Float *c0, Float *c1) const {
        const auto &node = nodes[index];
#if !defined(PBRT_CONSERVATIVE_FP) && !defined(PBRT_FLOAT_AS_DOUBLE) && \
    !defined(PBRT_IS_GPU_CODE) && defined(__SSE2__)
        CompactLightBounds::Importance2(siblings[node.siblingIndex], pRel,
                                        halfDiagScale, n, hasNormal, c0, c1);
#else
        *c0 = nodes[index + 1].lightBounds.Importance(p, n, allLightBounds);
        *c1 = nodes[node.childOrLightIndex].lightBounds.Importance(p, n, allLightBounds);
#endif
    }

    std::pair<int, LightBounds> buildBVH(
        std::vector<std::pair<int, LightBounds>> &bvhLights, int start, int end,
        uint64_t bitTrail, int depth);

    Float EvaluateCost(const LightBounds &b, const Bounds3f &bounds, int dim) const {
        // Evaluate direction bounds measure for _LightBounds_
        Float theta_o = std::acos(b.cosTheta_o), theta_e = std::acos(b.cosTheta_e);
        Float theta_w = std::min(theta_o + theta_e, Pi);
        Float sinTheta_o = SafeSqrt(1 - Sqr(b.cosTheta_o));
        Float M_omega = 2 * Pi * (1 - b.cosTheta_o) +
                        Pi / 2 *
                            (2 * theta_w * sinTheta_o - std::cos(theta_o - 2 * theta_w) -
                             2 * theta_o * sinTheta_o + b.cosTheta_o);

        // Return complete cost estimate for _LightBounds_
        Float Kr = MaxComponentValue(bounds.Diagonal()) / bounds.Diagonal()[dim];
        return b.phi * M_omega * Kr * b.bounds.SurfaceArea();
    }

    // BVHLightSampler Private Members
    pstd::vector<Light> lights;
    pstd::vector<Light> infiniteLights;
    Bounds3f allLightBounds;
    Vector3f halfDiagScale;
    Float pInfinite = 0;
    Float infiniteLightPMF = 0;
    pstd::vector<LightBVHNode> nodes;
    pstd::vector<CompactLightBounds::Siblings> siblings;
    HashMap<Light, uint64_t> lightToBitTrail;
};

// ExhaustiveLightSampler Definition
class ExhaustiveLightSampler {
  public:
    ExhaustiveLightSampler(pstd::span<const Light> lights, Allocator alloc);

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(const LightSampleContext &ctx, Float u) const;

    PBRT_CPU_GPU
    Float PMF(const LightSampleContext &ctx, Light light) const;

    PBRT_CPU_GPU
    pstd::optional<SampledLight> Sample(Float u) const {
        if (lights.empty())
            return {};

        int lightIndex = std::min<int>(u * lights.size(), lights.size() - 1);
        return SampledLight{lights[lightIndex], 1.f / lights.size()};
    }

    PBRT_CPU_GPU
    Float PMF(Light light) const {
        if (lights.empty())
            return 0;
        return 1.f / lights.size();
    }

    std::string ToString() const;

  private:
    pstd::vector<Light> lights, boundedLights, infiniteLights;
    pstd::vector<LightBounds> lightBounds;
    HashMap<Light, size_t> lightToBoundedIndex;
};

PBRT_CPU_GPU inline pstd::optional<SampledLight> LightSampler::Sample(const LightSampleContext &ctx,
                                                         Float u) const {
    auto s = [&](auto ptr) { return ptr->Sample(ctx, u); };
    return Dispatch(s);
}

PBRT_CPU_GPU inline Float LightSampler::PMF(const LightSampleContext &ctx, Light light) const {
    auto pdf = [&](auto ptr) { return ptr->PMF(ctx, light); };
    return Dispatch(pdf);
}

PBRT_CPU_GPU inline pstd::optional<SampledLight> LightSampler::Sample(Float u) const {
    auto sample = [&](auto ptr) { return ptr->Sample(u); };
    return Dispatch(sample);
}

PBRT_CPU_GPU inline Float LightSampler::PMF(Light light) const {
    auto pdf = [&](auto ptr) { return ptr->PMF(light); };
    return Dispatch(pdf);
}

}  // namespace pbrt

#endif  // PBRT_LIGHTSAMPLERS_H
