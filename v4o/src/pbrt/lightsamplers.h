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
#include <pbrt/util/cpumath.h>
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
        return Decode(allb).Importance(p, n);
    }

    // Cache the rounded values used by v4. The bounding sphere radius used for
    // the cone and half of the diagonal used for distance clamping can differ.
    struct Decoded {
        Point3f center;
        Vector3f axis;
        Float radius2, minDistance, cosO, sinO, cosE, phi;
        bool twoSided;

        PBRT_CPU_GPU
        Float Importance(Point3f p, Normal3f n) const {
            Vector3f diff = p - center;
            Float rawD2 = LengthSquared(diff);
            Vector3f wi = (rawD2 > 0) ? diff / std::sqrt(rawD2) : Vector3f(0, 0, 0);
            Float cosW = Dot(axis, wi);
            if (twoSided)
                cosW = std::abs(cosW);
            Float sinW = SafeSqrt(1 - Sqr(cosW));

            // BoundSubtendedDirections returns the full sphere for an interior
            // point and a zero-width cone for a coincident point light.
            Float cosB = rawD2 < radius2 ? -1 :
                         rawD2 > 0 ? SafeSqrt(1 - radius2 / rawD2) : 1;
            Float sinB = SafeSqrt(1 - Sqr(cosB));
            Float cosX = cosW > cosO ? 1 : cosW * cosO + sinW * sinO;
            Float sinX = cosW > cosO ? 0 : sinW * cosO - cosW * sinO;
            Float cosP = cosX > cosB ? 1 : cosX * cosB + sinX * sinB;
            if (cosP <= cosE)
                return 0;

            Float d2 = ImportanceDenominator(rawD2, minDistance);
            Float importance = std::min(phi * cosP / d2, std::numeric_limits<Float>::max());
            if (n != Normal3f(0, 0, 0)) {
                Float cosI = AbsDot(wi, n);
                Float sinI = SafeSqrt(1 - Sqr(cosI));
                importance *= cosI > cosB ? 1 : cosI * cosB + sinI * sinB;
            }
            return std::max<Float>(importance, 0);
        }
    };
    struct Siblings {
        Decoded child[2];
    };
    PBRT_CPU_GPU
    Decoded Decode(const Bounds3f &allb) const {
        Bounds3f b = Bounds(allb);
        Float radius;
        Decoded d;
        b.BoundingSphere(&d.center, &radius);
        d.radius2 = Sqr(radius);
        d.minDistance = Length(b.Diagonal()) / 2;
        d.axis = Vector3f(w);
        d.cosO = CosTheta_o();
        d.cosE = CosTheta_e();
        d.sinO = SafeSqrt(1 - Sqr(d.cosO));
        d.phi = phi;
        d.twoSided = twoSided;
        return d;
    }

    // Sample and PMF must evaluate the same weights. Inlining this kernel
    // separately can change FMA contraction between the two paths under PGO.
    PBRT_NOINLINE
    static void Importance2(const Siblings &siblings, Point3f p, Normal3f n, bool hasNormal,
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

        Vector3f diff0 = p - b0.center, diff1 = p - b1.center;
        float rawD2_0 = LengthSquared(diff0), rawD2_1 = LengthSquared(diff1);
        float rad2_0 = b0.radius2, rad2_1 = b1.radius2;
        float cosO0 = b0.cosO, cosO1 = b1.cosO;
        float sinO0 = b0.sinO, sinO1 = b1.sinO;
        float cosE0 = b0.cosE, cosE1 = b1.cosE;

        __m128 vRawD2 = _mm_setr_ps(rawD2_0, rawD2_1, 1.f, 1.f);
        __m128 positive = _mm_cmpgt_ps(vRawD2, _mm_setzero_ps());
        __m128 safe = _mm_or_ps(_mm_and_ps(positive, vRawD2),
                                _mm_andnot_ps(positive, _mm_set1_ps(1.f)));
        __m128 distances = _mm_sqrt_ps(safe);
        Vector3f wi0 = rawD2_0 > 0 ? diff0 / _mm_cvtss_f32(distances) : Vector3f(0, 0, 0);
        Vector3f wi1 = rawD2_1 > 0 ? diff1 / lane1(distances) : Vector3f(0, 0, 0);

        float cosW0 = Dot(b0.axis, wi0);
        if (b0.twoSided)
            cosW0 = std::abs(cosW0);
        float cosW1 = Dot(b1.axis, wi1);
        if (b1.twoSided)
            cosW1 = std::abs(cosW1);

        bool in0 = rawD2_0 < rad2_0;
        bool in1 = rawD2_1 < rad2_1;
        float sin2Max0 = in0 || rawD2_0 == 0 ? 0.f : rad2_0 / rawD2_0;
        float sin2Max1 = in1 || rawD2_1 == 0 ? 0.f : rad2_1 / rawD2_1;

        // 4-wide sqrt #2: [sinTheta_w0, sinTheta_w1, cosTheta_b0, cosTheta_b1]
        __m128 sq2 = _mm_max_ps(
            _mm_setzero_ps(),
            _mm_setr_ps(1.f - cosW0 * cosW0, 1.f - cosW1 * cosW1, 1.f - sin2Max0,
                        1.f - sin2Max1));
        __m128 rt2 = _mm_sqrt_ps(sq2);
        float sinW0 = _mm_cvtss_f32(rt2), sinW1 = lane1(rt2);
        float cosB0 = in0 ? -1.f : lane2(rt2);
        float cosB1 = in1 ? -1.f : lane3(rt2);
        float sinB0 = SafeSqrt(1 - Sqr(cosB0));
        float sinB1 = SafeSqrt(1 - Sqr(cosB1));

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

        float num0 = (cosP0 > cosE0 && cosP0 > 0.f) ? (b0.phi * cosP0) : 0.f;
        float num1 = (cosP1 > cosE1 && cosP1 > 0.f) ? (b1.phi * cosP1) : 0.f;
        float d2_0 = ImportanceDenominator(rawD2_0, b0.minDistance);
        float d2_1 = ImportanceDenominator(rawD2_1, b1.minDistance);
        __m128 vImp = _mm_div_ps(_mm_setr_ps(num0, num1, 0.f, 0.f),
                                 _mm_setr_ps(num0 > 0.f ? d2_0 : 1.f,
                                             num1 > 0.f ? d2_1 : 1.f, 1.f, 1.f));
        vImp = _mm_max_ps(vImp, _mm_setzero_ps());
        vImp = _mm_min_ps(vImp, _mm_set1_ps(std::numeric_limits<float>::max()));
        *imp0 = _mm_cvtss_f32(vImp) * cosPi0;
        *imp1 = lane1(vImp) * cosPi1;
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
            // v4 normalizes the infinite-light branch in two steps. A
            // single reciprocal rounds differently for five distant lights.
            Float pmf = pInfinite / infiniteLights.size();
            return SampledLight{infiniteLights[index], pmf};

        } else {
            // Traverse light BVH to sample light
            if (nodes.empty())
                return {};
            // Declare common variables for light BVH traversal
            Point3f p = ctx.p();
            Normal3f n = ctx.ns;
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
                    ChildImportances(nodeIndex, p, n, hasNormal, &c0, &c1);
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
        // Distant and infinite lights have no bounds. A bounded light
        // omitted for zero power has no bit trail and no probability mass.
        LightType type = light.Type();
        if (IsInfiniteLight(type) || type == LightType::DeltaDirection)
            return infiniteLightPMF;

        const uint64_t *bitTrailPtr = lightToBitTrail.Lookup(light);
        if (!bitTrailPtr)
            return 0;

        // Initialize local variables for BVH traversal for PMF computation
        uint64_t bitTrail = *bitTrailPtr;
        Point3f p = ctx.p();
        Normal3f n = ctx.ns;
        bool hasNormal = (n != Normal3f(0, 0, 0));

        Float pmf = 1 - pInfinite;
        int nodeIndex = 0;

        // Compute light's PMF by walking down tree nodes to the light
        while (true) {
            const LightBVHNode *node = &nodes[nodeIndex];
            if (node->isLeaf) {
                DCHECK_EQ(light, lights[node->childOrLightIndex]);
                // A single leaf has no parent to reject a zero-importance sample.
                if (nodeIndex == 0 &&
                    !(node->lightBounds.Importance(p, n, allLightBounds) > 0))
                    return 0;
                return pmf;
            }
            // Compute child importances and update PMF for current node
            Float ci[2];
            ChildImportances(nodeIndex, p, n, hasNormal, &ci[0], &ci[1]);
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
    void ChildImportances(int index, Point3f p, Normal3f n,
                          bool hasNormal, Float *c0, Float *c1) const {
        const auto &node = nodes[index];
#if !defined(PBRT_CONSERVATIVE_FP) && !defined(PBRT_FLOAT_AS_DOUBLE) && \
    !defined(PBRT_IS_GPU_CODE) && defined(__SSE2__)
        CompactLightBounds::Importance2(siblings[node.siblingIndex], p, n, hasNormal,
                                        c0, c1);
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
        Float theta_o = math::acos(b.cosTheta_o), theta_e = math::acos(b.cosTheta_e);
        Float theta_w = std::min(theta_o + theta_e, Pi);
        Float sinTheta_o = SafeSqrt(1 - Sqr(b.cosTheta_o));
        Float M_omega = 2 * Pi * (1 - b.cosTheta_o) +
                        Pi / 2 *
                            (2 * theta_w * sinTheta_o - math::cos(theta_o - 2 * theta_w) -
                             2 * theta_o * sinTheta_o + b.cosTheta_o);

        // Return complete cost estimate for _LightBounds_
        Float Kr = MaxComponentValue(bounds.Diagonal()) / bounds.Diagonal()[dim];
        return b.phi * M_omega * Kr * b.bounds.SurfaceArea();
    }

    // BVHLightSampler Private Members
    pstd::vector<Light> lights;
    pstd::vector<Light> infiniteLights;
    Bounds3f allLightBounds;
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
